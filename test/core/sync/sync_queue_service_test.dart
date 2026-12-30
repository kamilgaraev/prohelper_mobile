import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/storage/cached_entity.dart';
import 'package:prohelpers_mobile/core/storage/encrypted_local_file_cache.dart';
import 'package:prohelpers_mobile/core/sync/isar_sync_queue_store.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/field_attachment_contract.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_repository.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/core/sync/sync_retry_schedule.dart';
import 'package:prohelpers_mobile/features/construction_journal/data/construction_journal_repository.dart';
import 'package:prohelpers_mobile/features/procurement/data/procurement_model.dart';
import 'package:prohelpers_mobile/features/procurement/data/procurement_repository.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_model.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_repository.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_upload.dart';
import 'package:prohelpers_mobile/features/quality_control/data/quality_control_repository.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_repository.dart';

void main() {
  _testFieldAttachmentOwnershipAfterRestart();

  test('изменение команды с тем же ключом сохраняет исходные данные', () async {
    final service = SyncQueueService(
      store: _MemorySyncQueueStore(),
      dio: Dio(),
      currentScope: () => '7:9:session-a',
      onlineVerified: () => false,
    );
    Future<Response<dynamic>> issue(int materialId) => service.sendCommandDraft(
      SyncQueueDraft(
        moduleSlug: 'warehouse',
        operationType: 'write_off',
        method: 'POST',
        endpoint: '/warehouse/operations/write-off',
        payload: {'idempotency_key': 'request-1', 'material_id': materialId},
      ),
    );
    await expectLater(issue(3), throwsA(isA<SyncQueuedException>()));
    await expectLater(issue(3), throwsA(isA<SyncQueuedException>()));
    await expectLater(
      issue(4),
      throwsA(
        isA<ApiException>().having((error) => error.statusCode, 'код', 409),
      ),
    );
    expect((await service.all()).single.payload['material_id'], 3);
  });

  test(
    'недоступный безопасный маршрут остатка не вызывает legacy POST',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-balance-photo-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsString('photo');
      final store = _MemorySyncQueueStore();
      final cache = EncryptedLocalFileCache(
        keyStore: _MemoryFileKeyStore(),
        directoryProvider: () async => directory,
        temporaryDirectoryProvider: () async => directory,
      );
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 200,
                body: '{"success":true,"data":[]}',
              ),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '7:9:session-a',
        stageQueuedAttachment:
            (file, owner, context) => cache.stageQueuedAttachment(
              ownerIdentity: owner,
              context: context,
              sourcePath: file.path,
            ),
        materializeAttachment:
            (file, owner) => cache.materialize(
              ownerIdentity: owner,
              encryptedPath: file.path,
              context: file.context!,
              fileName: file.filename,
            ),
        deleteMaterializedAttachment: cache.deleteStagedUpload,
      );
      await expectLater(
        service.sendAttachmentDraft(
          SyncQueueDraft(
            moduleSlug: 'warehouse',
            operationType: 'upload_photos',
            method: 'POST',
            endpoint: '/warehouse/balances/3/7/photos',
            payload: const {
              'idempotency_key': '16536ea1-b22c-4c00-9793-91e78ebd7863',
            },
            attachments: [
              SyncAttachmentRef(field: 'photos[]', path: photo.path),
            ],
          ),
        ),
        throwsA(isA<SyncQueuedException>()),
      );
      expect(adapter.requests.single.method, 'GET');
      final saved = (await service.all()).single;
      expect(saved.status, SyncOperationStatuses.attachmentRouteUnavailable);
      expect(saved.attemptCount, 0);
      expect(saved.attachments.single.encrypted, isTrue);
      expect(await File(saved.attachments.single.path).exists(), isTrue);
    },
  );

  for (final (status, expected, isQueued) in [
    (401, SyncOperationStatuses.queued, true),
    (403, SyncOperationStatuses.permissionDenied, false),
    (409, SyncOperationStatuses.conflict, false),
    (422, null, false),
  ]) {
    test('первый http $status сохраняет семантику очереди', () async {
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              _AdapterResponse(statusCode: status, body: '{"message":"Отказ"}'),
            );
      final service = SyncQueueService(
        store: _MemorySyncQueueStore(),
        dio: _dio(adapter),
        currentScope: () => '7:9:session-a',
      );
      final repository = _QueueAwareHarness(Future.value(service));
      await expectLater(
        repository.executeDurableCommand(
          draft: const SyncQueueDraft(
            moduleSlug: 'warehouse',
            operationType: 'write_off',
            method: 'POST',
            endpoint: '/warehouse/operations/write-off',
            payload: {'idempotency_key': 'request-1', 'material_id': 3},
          ),
          request: () => throw StateError('Отправку выполняет очередь'),
          businessMessage: 'Списание',
        ),
        throwsA(
          isQueued
              ? isA<SyncQueuedException>()
              : isA<ApiException>().having(
                (error) => error.statusCode,
                'код',
                status,
              ),
        ),
      );
      expect((await service.all()).singleOrNull?.status, expected);
    });
  }

  test('пустой multipart прихода остаётся FormData', () async {
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            const _AdapterResponse(
              statusCode: 200,
              body: '{"success":true,"data":{"movement_id":63}}',
            ),
          );
    final service = SyncQueueService(
      store: _MemorySyncQueueStore(),
      dio: _dio(adapter),
      currentScope: () => '7:9:session-a',
    );
    final response = await service.sendCommandDraft(
      const SyncQueueDraft(
        moduleSlug: 'warehouse',
        operationType: 'create_receipt',
        method: 'POST',
        endpoint: '/warehouse/operations/receipt',
        payload: {'idempotency_key': 'receipt-1', 'quantity': '2'},
        multipart: true,
      ),
    );
    expect(response.data['data']['movement_id'], 63);
    expect(Map.fromEntries((adapter.requests.single.data as FormData).fields), {
      'idempotency_key': 'receipt-1',
      'quantity': '2',
    });
    expect(await service.all(), isEmpty);
  });

  test('ошибка маршрута прихода с фото сохраняет ту же копию и ключ', () async {
    final directory = await Directory.systemTemp.createTemp(
      'most-receipt-photo-',
    );
    addTearDown(() => directory.delete(recursive: true));
    const bytes = [18, 19, 20, 200];
    final input = await File('${directory.path}/photo.jpg').writeAsBytes(bytes);
    final store = _MemorySyncQueueStore();
    final cache = EncryptedLocalFileCache(
      keyStore: _MemoryFileKeyStore(),
      directoryProvider: () async => directory,
      temporaryDirectoryProvider: () async => directory,
    );
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse(statusCode: 404, body: '{}'));
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      currentScope: () => '7:9:session-a',
      stageQueuedAttachment:
          (file, owner, context) => cache.stageQueuedAttachment(
            ownerIdentity: owner,
            context: context,
            sourcePath: file.path,
          ),
      materializeAttachment:
          (file, owner) => cache.materialize(
            ownerIdentity: owner,
            encryptedPath: file.path,
            context: file.context!,
            fileName: file.filename,
          ),
      deleteQueuedAttachment: (file) => cache.deleteStagedUpload(file.path),
      deleteMaterializedAttachment: cache.deleteStagedUpload,
    );
    const key = '16536ea1-b22c-4c00-9793-91e78ebd7863';
    await expectLater(
      service.sendCommandDraft(
        SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'create_receipt',
          method: 'POST',
          endpoint: '/warehouse/operations/receipt',
          payload: {'idempotency_key': key, 'quantity': '2'},
          attachments: [SyncAttachmentRef(field: 'photos[]', path: input.path)],
          multipart: true,
        ),
      ),
      throwsA(isA<SyncQueuedException>()),
    );
    final saved = (await service.all()).single;
    expect(saved.status, SyncOperationStatuses.attachmentRouteUnavailable);
    final encrypted = File(saved.attachments.single.path);
    expect(saved.attachments.single.encrypted, isTrue);
    expect(await encrypted.readAsBytes(), isNot(bytes));
    await input.delete();
    expect(
      adapter.requests.single.path,
      '/warehouse/operations/receipt/idempotent',
    );
    final hash = sha256.convert(bytes).toString();
    adapter.responses.add(
      _AdapterResponse(
        statusCode: 200,
        body: jsonEncode({
          'success': true,
          'data': {
            'movement_id': 63,
            'photo_gallery': [
              {'id': 42, 'movement_id': 63, 'url': 'photo', 'sha256': hash},
            ],
          },
        }),
      ),
    );
    expect(
      (await service.retrySelectedQueuedOperation(saved.id)).successCount,
      1,
    );
    expect(adapter.requests.last.headers['Idempotency-Key'], key);
    expect(
      adapter.requests.last.path,
      '/warehouse/operations/receipt/idempotent',
    );
    expect(await encrypted.exists(), isFalse);
    expect(await service.all(), isEmpty);
  });

  for (final (kind, scenario) in [
    for (final kind in ['прихода', 'поставки', 'закупки'])
      for (final scenario in [
        'correction',
        'lost_response',
        'business_error',
        'closed_form',
        'restart',
      ])
        (kind, scenario),
  ]) {
    test('первый 422 $kind с файлами: $scenario', () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-receipt-correction-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final first = await File(
        '${directory.path}/first.jpg',
      ).writeAsString('first photo');
      final second = await File(
        '${directory.path}/second.jpg',
      ).writeAsString('second photo');
      final (
        module,
        action,
        endpoint,
        subject,
        fileFields,
        editField,
        errorField,
      ) = switch (kind) {
        'поставки' => (
          'warehouse',
          'receive_project_delivery',
          '/warehouse/project-material-deliveries/63/receive',
          {'project_warehouse_id': '3', 'project_id': '6', 'quantity': '2'},
          [
            'incoming_control[files][0][file]',
            'incoming_control[files][1][file]',
          ],
          'incoming_control[files][0][document_date]',
          'incoming_control.files.0.document_date',
        ),
        'закупки' => (
          'procurement',
          'receive_materials',
          '/procurement/purchase-orders/63/receive-materials',
          {
            'warehouse_id': '3',
            'project_id': '6',
            'receipt_date': '2026-12-29',
            'items[0][item_id]': '11',
            'items[0][quantity_received]': '2',
            'items[0][price]': '10',
            'items[1][item_id]': '12',
            'items[1][quantity_received]': '3',
            'items[1][price]': '5',
          },
          [
            'items[0][incoming_control][files][0][file]',
            'items[0][incoming_control][files][1][file]',
          ],
          'notes',
          'notes',
        ),
        _ => (
          'warehouse',
          'create_receipt',
          '/warehouse/operations/receipt',
          {
            'warehouse_id': '3',
            'material_id': '5',
            'project_id': '6',
            'quantity': '2',
          },
          ['photos[]', 'photos[]'],
          'reason',
          'reason',
        ),
      };
      final attachments = [
        SyncAttachmentRef(field: fileFields[0], path: first.path),
        SyncAttachmentRef(field: fileFields[1], path: second.path),
      ];
      final store = _MemorySyncQueueStore();
      final cache = EncryptedLocalFileCache(
        keyStore: _MemoryFileKeyStore(),
        directoryProvider: () async => directory,
        temporaryDirectoryProvider: () async => directory,
      );
      final adapter = _QueueHttpAdapter();
      final validation = _AdapterResponse(
        statusCode: 422,
        body: jsonEncode({
          'success': false,
          'data': null,
          'code': 'http_422',
          'message': 'Проверьте поле',
          'errors': {
            errorField: ['Поле заполнено неверно'],
          },
        }),
      );
      if (scenario == 'lost_response') {
        adapter.responses.add(
          const _AdapterResponse(
            statusCode: 0,
            body: '',
            errorType: DioExceptionType.receiveTimeout,
          ),
        );
      }
      adapter.responses.add(
        scenario == 'business_error'
            ? const _AdapterResponse(
              statusCode: 422,
              body:
                  '{"success":false,"data":null,"code":"http_422","message":"Партия закрыта"}',
            )
            : validation,
      );
      const owner = '7:9:session-a';
      var currentOwner = owner;
      SyncQueueService worker() => SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => currentOwner,
        stageQueuedAttachment:
            (file, owner, context) => cache.stageQueuedAttachment(
              ownerIdentity: owner,
              context: context,
              sourcePath: file.path,
            ),
        materializeAttachment:
            (file, owner) => cache.materialize(
              ownerIdentity: owner,
              encryptedPath: file.path,
              context: file.context!,
              fileName: file.filename,
            ),
        deleteQueuedAttachment: (file) => cache.deleteStagedUpload(file.path),
        deleteMaterializedAttachment: cache.deleteStagedUpload,
      );
      var service = worker();
      var repository = _QueueAwareHarness(Future.value(service));
      const key = '16536ea1-b22c-4c00-9793-91e78ebd7863';
      final invalidValue = 'а' * 2001;
      final revisedInvalidValue = 'б' * 2001;
      final validValue = kind == 'поставки' ? '2026-12-29' : 'Исправлено';
      Future<Response<dynamic>> issue(
        String value, {
        List<SyncAttachmentRef>? files,
        Map<String, String?> resource = const {},
        String? otherEndpoint,
      }) => repository.executeDurableCommand(
        request: () => throw StateError('Отправку выполняет очередь'),
        draft: SyncQueueDraft(
          moduleSlug: module,
          operationType: action,
          method: 'POST',
          endpoint: otherEndpoint ?? endpoint,
          payload: {
            'idempotency_key': key,
            ...subject,
            editField: value,
            ...resource,
          },
          attachments: files ?? attachments,
          multipart: true,
        ),
        businessMessage: 'Приход',
        expectedScope: owner,
      );
      Matcher apiStatus(int status) => isA<ApiException>().having(
        (error) => error.statusCode,
        'код ответа',
        status,
      );
      await expectLater(
        issue(invalidValue),
        throwsA(
          scenario == 'lost_response'
              ? isA<SyncQueuedException>()
              : apiStatus(422),
        ),
      );
      if (scenario == 'lost_response') {
        await expectLater(issue(validValue), throwsA(apiStatus(409)));
        if (kind != 'прихода') {
          await expectLater(
            issue(
              validValue,
              otherEndpoint: endpoint.replaceFirst('/63/', '/64/'),
            ),
            throwsA(apiStatus(409)),
          );
        }
        expect((await service.retryQueuedOperations()).blockedCount, 1);
      }
      final saved = (await service.all()).single;
      final copies = saved.attachments.map((file) => File(file.path)).toList();
      expect(saved.status, SyncOperationStatuses.needsEdit);
      expect(saved.attachments.every((file) => file.encrypted), isTrue);
      if (scenario == 'closed_form') {
        await first.delete();
        await second.delete();
        await expectLater(
          issue(validValue),
          throwsA(
            isA<ApiException>().having(
              (error) => error.message,
              'сообщение',
              SyncQueueMessages.attachmentUnavailable,
            ),
          ),
        );
        expect((await service.retryQueuedOperations()).blockedCount, 1);
        expect(adapter.requests, hasLength(1));
      } else if (scenario != 'correction') {
        if (scenario == 'restart') {
          service = worker();
          repository = _QueueAwareHarness(Future.value(service));
        }
        await expectLater(issue(validValue), throwsA(apiStatus(409)));
        expect(
          adapter.requests,
          hasLength(scenario == 'lost_response' ? 2 : 1),
        );
      } else {
        await expectLater(
          issue(validValue, files: [attachments.first]),
          throwsA(apiStatus(409)),
        );
        await expectLater(
          issue(validValue, files: attachments.reversed.toList()),
          throwsA(apiStatus(409)),
        );
        for (final field in subject.keys.where(
          (field) => field.endsWith('_id') || field.endsWith('[item_id]'),
        )) {
          await expectLater(
            issue(validValue, resource: {field: '44'}),
            throwsA(apiStatus(409)),
          );
        }
        if (kind == 'закупки') {
          for (final items in <Map<String, String?>>[
            {'items[1][item_id]': null},
            {'items[2][item_id]': '13'},
            {'items[0][item_id]': '12', 'items[1][item_id]': '11'},
          ]) {
            await expectLater(
              issue(validValue, resource: items),
              throwsA(apiStatus(409)),
            );
          }
        }
        currentOwner = '7:9:session-b';
        await expectLater(
          issue(validValue),
          throwsA(
            isA<ApiException>().having(
              (error) => error.message,
              'сообщение',
              SyncQueueMessages.permissionDenied,
            ),
          ),
        );
        currentOwner = owner;
        await second.writeAsString('different photo');
        await expectLater(issue(validValue), throwsA(apiStatus(409)));
        await second.writeAsString('second photo');
        expect(adapter.requests, hasLength(1));
        expect((await service.all()).single.payload[editField], invalidValue);

        adapter.responses.add(validation);
        await expectLater(issue(revisedInvalidValue), throwsA(apiStatus(422)));
        final stillSaved = (await service.all()).single;
        expect(stillSaved.id, saved.id);
        expect(
          stillSaved.localAttachments,
          copies.map((file) => file.path).toList(),
        );
        expect(stillSaved.payload[editField], revisedInvalidValue);
        if (kind != 'прихода') {
          await expectLater(
            issue(
              validValue,
              otherEndpoint: endpoint.replaceFirst('/63/', '/64/'),
            ),
            throwsA(apiStatus(409)),
          );
        }

        adapter.responses.add(
          _AdapterResponse(
            statusCode: 200,
            body: jsonEncode({
              'success': true,
              'data':
                  kind != 'прихода'
                      ? {'id': 63}
                      : {
                        'movement_id': 63,
                        'photo_gallery': [
                          {
                            'id': 42,
                            'movement_id': 63,
                            'url': 'first',
                            'sha256':
                                sha256
                                    .convert(utf8.encode('first photo'))
                                    .toString(),
                          },
                          {
                            'id': 43,
                            'movement_id': 63,
                            'url': 'second',
                            'sha256':
                                sha256
                                    .convert(utf8.encode('second photo'))
                                    .toString(),
                          },
                        ],
                      },
            }),
          ),
        );
        final reply = await issue(validValue);
        expect(
          reply.data['data'][kind == 'прихода' ? 'movement_id' : 'id'],
          63,
        );
        expect(
          adapter.requests.map((request) => request.headers['Idempotency-Key']),
          [key, key, key],
        );
        final fields = Map.fromEntries(
          (adapter.requests.last.data as FormData).fields,
        );
        expect(fields[editField], validValue);
        expect(await service.all(), isEmpty);
      }
      for (final copy in copies) {
        expect(await copy.exists(), scenario != 'correction');
      }
    });
  }

  for (final (label, type, route, status, action) in [
    ('создание', 'before', '/quality-control/defects', 201, 'create_defect'),
    (
      'закрытие',
      'after',
      '/quality-control/defects/7/resolve',
      200,
      'resolve_defect',
    ),
  ]) {
    test('$label дефекта подтверждает SHA-256 и состав текущей партии', () {
      final operation = QueuedSyncOperation.fromDraft(
        SyncQueueDraft(
          moduleSlug: 'quality_control',
          operationType: action,
          method: 'POST',
          endpoint: route,
          payload: {
            'project_id': 7,
            'queue_scope': '7:9:session-a',
            'photos[0][type]': type,
            'photos[1][type]': type,
          },
          attachments: const [
            SyncAttachmentRef(field: 'photos[0][file]', path: 'first.jpg'),
            SyncAttachmentRef(field: 'photos[1][file]', path: 'second.jpg'),
          ],
        ),
        createdAt: DateTime.utc(2026, 12, 29),
      );
      final digest = sha256.convert([1, 2, 3]).toString();
      final differentDigest = sha256.convert([4, 5, 6]).toString();
      Map<String, Object?> photo(int id, {String? hash, int userId = 7}) => {
        'id': id,
        'type': type,
        'url': 'proof',
        'uploaded_by_id': userId,
        'sha256': hash,
      };
      final historical = photo(8, hash: digest);
      final first = photo(9, hash: digest);
      final second = photo(10, hash: digest);
      bool confirms(List<Map<String, Object?>> photos, [List<int>? ids]) =>
          confirmsFieldAttachment(
            operation,
            status,
            {
              'success': true,
              'data': {
                'id': 7,
                'project_id': 7,
                'photos': photos,
                if (ids != null) 'uploaded_photo_ids': ids,
              },
            },
            sentAttachmentHashes: [digest, digest],
          );

      expect(confirms([historical, first, second]), isFalse);
      expect(confirms([historical, first, second], [9]), isFalse);
      expect(confirms([historical, first, second], [8, 9, 10]), isFalse);
      expect(confirms([historical, first, second], [9, 9]), isFalse);
      expect(confirms([historical, first, photo(10)], [9, 10]), isFalse);
      expect(
        confirms(
          [
            historical,
            first,
            {...second, 'type': 'other'},
          ],
          [9, 10],
        ),
        isFalse,
      );
      expect(
        confirms(
          [historical, first, photo(10, hash: differentDigest)],
          [9, 10],
        ),
        isFalse,
      );
      expect(
        confirms(
          [historical, first, photo(10, hash: digest, userId: 8)],
          [9, 10],
        ),
        isFalse,
      );
      expect(confirms([historical, first, second], [9, 10]), isTrue);
    });
  }

  test('перезапуск до ответа повторяет первый POST из Isar', () async {
    final directory = await Directory.systemTemp.createTemp('most-first-post-');
    var isar = await _openPhotoQueueIsar(directory);
    addTearDown(() async {
      if (isar.isOpen) await isar.close(deleteFromDisk: true);
      await directory.delete(recursive: true);
    });
    const owner = '7:9:session-a';
    var scope = owner;
    final sent = Completer<RequestOptions>();
    final dio =
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, _) => sent.complete(options),
            ),
          );
    final service = SyncQueueService(
      store: IsarSyncQueueStore(isar),
      dio: dio,
      currentScope: () => scope,
    );
    unawaited(
      service.sendCommandDraft(
        const SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'write_off',
          method: 'POST',
          endpoint: '/warehouse/operations/write-off',
          payload: {'idempotency_key': 'request-1', 'material_id': 3},
        ),
        expectedScope: owner,
      ),
    );
    final first = await sent.future;
    await isar.close();
    isar = await _openPhotoQueueIsar(directory);

    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse.commandAccepted());
    final restarted = SyncQueueService(
      store: IsarSyncQueueStore(isar),
      dio: _dio(adapter),
      currentScope: () => scope,
    );
    final saved = (await restarted.all()).single;
    expect(saved.status, SyncOperationStatuses.sending);
    expect(saved.payload['queue_scope'], owner);
    expect(first.data, {'idempotency_key': 'request-1', 'material_id': 3});

    scope = '8:9:session-b';
    await restarted.retryQueuedOperations();
    expect(adapter.requests, isEmpty);
    scope = owner;
    expect((await restarted.retryQueuedOperations()).successCount, 1);
    final retry = adapter.requests.single;
    expect(retry.data, first.data);
    expect(retry.headers['Idempotency-Key'], first.headers['Idempotency-Key']);
    expect(await restarted.all(), isEmpty);
  });

  group('порядок до первого сетевого запроса', () {
    SyncQueueDraft issue(int material, String key) => SyncQueueDraft(
      moduleSlug: 'warehouse',
      operationType: 'write_off',
      method: 'POST',
      endpoint: '/warehouse/operations/write-off',
      payload: {
        'project_id': 7,
        'warehouse_id': 11,
        'material_id': material,
        'idempotency_key': key,
      },
    );

    test('форма не обгоняет конфликт и не дублирует ожидающий ключ', () async {
      final store = _MemorySyncQueueStore();
      var owner = 'first';
      final service = SyncQueueService(
        store: store,
        dio: Dio(),
        currentScope: () => owner,
      );
      final repository = _QueueAwareHarness(Future.value(service));
      final first = await service.enqueue(issue(3, 'a'));
      first.status = SyncOperationStatuses.conflict;
      await service.update(first);
      var sent = 0;
      Future<void> start(int material) => repository.executeOrQueue<void>(
        draft: issue(material, 'b'),
        request: () async {
          sent++;
        },
        businessMessage: 'Списание',
      );

      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          start(3),
          throwsA(
            isA<SyncQueuedException>().having(
              (error) => error.message,
              'причина',
              SyncQueueMessages.waitingForPredecessor,
            ),
          ),
        );
      }
      expect(sent, 0);
      final operations = await service.all();
      expect(operations, hasLength(2));
      expect(operations.last.attemptCount, 0);
      expect(operations.last.payload['idempotency_key'], 'b');
      expect(
        operations.last.lastBusinessError,
        SyncQueueMessages.waitingForPredecessor,
      );
      await repository.executeOrQueue<void>(
        draft: issue(4, 'c'),
        request: () async {
          sent++;
        },
        businessMessage: 'Списание',
      );
      expect(sent, 1);
      owner = 'second';
      await start(3);
      expect(sent, 2);
      expect(await service.all(), hasLength(2));
    });

    test(
      'подготовленная команда ждёт до первой отправки без расхода попытки',
      () async {
        final service = SyncQueueService(
          store: _MemorySyncQueueStore(),
          dio: Dio(),
        );
        final first = await service.enqueue(issue(3, 'a'));
        final second = await service.enqueue(issue(3, 'b'));
        await expectLater(
          service.markOperationSending(second.id),
          throwsA(isA<SyncQueuedException>()),
        );
        final saved = await service.get(second.id);
        expect(saved?.status, SyncOperationStatuses.queued);
        expect(saved?.attemptCount, 0);
        expect(
          saved?.lastBusinessError,
          SyncQueueMessages.waitingForPredecessor,
        );
        await service.delete(first.id);
        final ready = await service.markOperationSending(second.id);
        expect(ready?.status, SyncOperationStatuses.sending);
        expect(ready?.attemptCount, 1);
        expect(ready?.lastBusinessError, isNull);
      },
    );
  });

  test(
    'история доставки фото заявки хранит только доказанные исходы',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-request-delivery-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final photo = await File(
        '${directory.path}/plan.jpg',
      ).writeAsString('file');
      final adapter =
          _QueueHttpAdapter()
            ..responses.addAll(const [
              _AdapterResponse(
                statusCode: 201,
                body: '{"success":true,"data":{"id":41}}',
              ),
              _AdapterResponse(
                statusCode: 201,
                body: '{"success":true,"data":{"id":42}}',
              ),
              _AdapterResponse(
                statusCode: 201,
                body: '{"success":true,"data":{}}',
              ),
            ]);
      const owner = '7:10:session-a';
      var scope = owner;
      final service = SyncQueueService(
        store: _MemorySyncQueueStore(),
        dio: _dio(adapter),
        currentScope: () => scope,
      );
      final repository = SiteRequestsRepository(
        _dio(adapter),
        syncQueueServiceFuture: Future.value(service),
        currentAttachmentScope: () => scope,
      );
      List<SiteRequestAttachmentDelivery> history({
        int request = 84,
        int project = 15,
      }) => service.siteRequestAttachmentDeliveries(
        scope: owner,
        requestId: request,
        projectId: project,
      );
      Future<QueuedSyncOperation> stage(String key) => service.enqueue(
        SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'upload_site_request_file',
          method: 'POST',
          endpoint: '/site-requests/84/files',
          payload: {'idempotency_key': key, 'queue_project_id': 15},
          attachments: [
            SyncAttachmentRef(
              field: 'file',
              path: photo.path,
              filename: 'plan.jpg',
            ),
          ],
        ),
      );

      await repository.uploadFile(84, photo.path, projectId: 15);
      expect(history().map((entry) => entry.fileId), [41]);
      expect(history().single.name, 'plan.jpg');
      final queued = await stage('queued-photo-replayed');
      await service.retrySelectedQueuedOperation(queued.id);
      expect(history().last.operationId, queued.id);
      expect(history().last.fileId, 42);
      expect(await service.get(queued.id), isNull);

      final unconfirmed = await stage('queued-photo-no-id');
      await service.retrySelectedQueuedOperation(unconfirmed.id);
      expect(history().map((entry) => entry.fileId), [41, 42]);
      expect(await service.discardForCurrentOwner(unconfirmed.id), isTrue);
      expect(history().last.operationId, unconfirmed.id);
      expect(history().last.fileId, isNull);
      expect(history(project: 16), isEmpty);
      expect(history(request: 85), isEmpty);
      scope = '8:10:session-b';
      expect(history(), isEmpty);
      scope = owner;
      service.forgetSiteRequestAttachment(
        scope: owner,
        requestId: 84,
        fileId: 41,
      );
      expect(history().map((entry) => entry.fileId), [42, null]);
      await service.clearScope(owner);
      expect(history(), isEmpty);
    },
  );

  test('входной контроль подтверждает то же вложение, хеш и рост версии', () {
    final operation = QueuedSyncOperation.fromDraft(
      const SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: 'attach_incoming_control',
        method: 'POST',
        endpoint: '/quality-control/incoming-controls/11/attachments',
        payload: {
          'project_id': 4,
          'idempotency_key': 'attachment-test',
          'queue_scope': '7:4:old',
          queuedAttachmentVersionField: 2,
        },
        attachments: [SyncAttachmentRef(field: 'file', path: 'photo.jpg')],
      ),
      createdAt: DateTime.utc(2026, 12, 29),
    );
    final id = sha256.convert(utf8.encode('7:attachment-test')).toString();
    final hash = sha256.convert(utf8.encode('photo bytes')).toString();
    bool confirms(String returnedId, String returnedHash, int version) =>
        confirmsFieldAttachment(operation, 200, {
          'success': true,
          'data': {
            'id': 11,
            'project_id': 4,
            'version': version,
            'attachments': [
              {'id': returnedId, 'content_hash': returnedHash},
            ],
          },
        }, sentAttachmentHash: hash);

    expect(confirms(id, hash, 3), isTrue);
    expect(confirms('unrelated attachment', hash, 3), isFalse);
    expect(confirms(id, 'other hash', 3), isFalse);
    expect(confirms(id, hash, 2), isFalse);
  });

  test(
    'отпечаток фото соответствует сохранённым байтам при изменении исходника',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-photo-snapshot-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsString('old bytes');
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 200,
                body: '{"success":false}',
              ),
            );
      final dio = _dio(adapter);
      var copies = 0;
      final service = SyncQueueService(
        store: store,
        dio: dio,
        currentScope: () => '7:4:old',
        stageQueuedAttachment: (attachment, owner, context) async {
          if (copies == 0) await photo.writeAsString('new bytes');
          return (await File(
            attachment.path,
          ).copy('${directory.path}/snapshot-${++copies}.jpg')).path;
        },
        materializeAttachment: (attachment, owner) async => attachment.path,
        deleteQueuedAttachment:
            (attachment) async => File(attachment.path).delete(),
      );
      final repository = SiteRequestsRepository(
        dio,
        syncQueueServiceFuture: Future.value(service),
      );

      await expectLater(
        repository.uploadFile(84, photo.path),
        throwsA(isA<SyncQueuedException>()),
      );
      final original = (await store.all()).single;
      expect(
        await File(original.attachments.single.path).readAsString(),
        'new bytes',
      );
      final renamed = await File(
        '${directory.path}/renamed.jpg',
      ).writeAsString('new bytes');
      await expectLater(
        repository.uploadFile(84, renamed.path),
        throwsA(
          isA<SyncQueuedException>().having(
            (error) => error.queueId,
            'queueId',
            original.id,
          ),
        ),
      );
      expect((await store.all()).single.id, original.id);
      expect(adapter.requests, hasLength(1));
    },
  );

  test('снимок входного контроля без вложения не подтверждает загрузку', () {
    final operation = QueuedSyncOperation.fromDraft(
      const SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: 'attach_incoming_control',
        method: 'POST',
        endpoint: '/quality-control/incoming-controls/11/attachments',
        payload: {
          'project_id': 4,
          'idempotency_key': 'attachment-test',
          'queue_scope': '7:4:old',
        },
        attachments: [SyncAttachmentRef(field: 'file', path: 'photo.jpg')],
      ),
      createdAt: DateTime.utc(2026, 12, 29),
    );
    expect(
      confirmsFieldAttachment(operation, 200, {
        'success': true,
        'data': {'id': 11, 'project_id': 4, 'version': 2, 'attachments': []},
      }),
      isFalse,
    );
  });

  test(
    'служебные ссылки ВК не создают повтор вложения старой команды',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-control-photo-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsString('same photo');
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 200,
                body: '{"success":false}',
              ),
            );
      var copies = 0;
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '7:4:old',
        stageQueuedAttachment:
            (attachment, owner, context) async =>
                (await File(
                  attachment.path,
                ).copy('${directory.path}/copy-${++copies}.jpg')).path,
        materializeAttachment: (attachment, owner) async => attachment.path,
        deleteQueuedAttachment:
            (attachment) async => File(attachment.path).delete(),
      );
      SyncQueueDraft decide(String key, {bool withOrderMetadata = false}) =>
          SyncQueueDraft(
            moduleSlug: 'quality_control',
            operationType: 'decide_incoming_control',
            method: 'POST',
            endpoint: '/quality-control/incoming-controls/18/decision',
            payload: {
              'project_id': 15,
              'expected_version': 2,
              'idempotency_key': key,
              if (withOrderMetadata) ...{
                'queue_material_id': 9,
                'queue_warehouse_id': 6,
              },
            },
            attachments: [SyncAttachmentRef(field: 'file', path: photo.path)],
          );

      await expectLater(
        service.sendAttachmentDraft(decide('first-key')),
        throwsA(isA<SyncQueuedException>()),
      );
      final original = (await store.all()).single;
      await expectLater(
        service.sendAttachmentDraft(
          decide('second-key', withOrderMetadata: true),
        ),
        throwsA(
          isA<SyncQueuedException>().having(
            (error) => error.queueId,
            'queueId',
            original.id,
          ),
        ),
      );
      expect(await store.all(), hasLength(1));
      expect(adapter.requests, hasLength(1));
    },
  );

  test('подтверждение фото не разбирает необязательное сообщение', () {
    final operation = QueuedSyncOperation.fromDraft(
      const SyncQueueDraft(
        moduleSlug: 'site_requests',
        operationType: 'upload_site_request_file',
        method: 'POST',
        endpoint: '/site-requests/84/files',
        payload: {},
        attachments: [SyncAttachmentRef(field: 'file', path: 'photo.jpg')],
      ),
      createdAt: DateTime.utc(2026, 12, 29),
    );
    expect(
      confirmsFieldAttachment(operation, 201, {
        'success': true,
        'data': {'id': 12},
        'message': ['changed format'],
      }),
      isTrue,
    );
  });

  test(
    'конфликт фото входного контроля задерживает своё решение и пропускает заявку',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 201,
                body:
                    '{"success":true,"data":{"id":12,"project_id":15,"status":"draft"}}',
              ),
            );
      final service = SyncQueueService(store: store, dio: _dio(adapter));
      final blocked = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'quality_control',
          operationType: 'attach_incoming_control',
          method: 'POST',
          endpoint: '/quality-control/incoming-controls/11/attachments',
          payload: {'idempotency_key': 'attachment-test'},
          attachments: [SyncAttachmentRef(field: 'file', path: 'unneeded.jpg')],
        ),
      );
      blocked.status = SyncOperationStatuses.conflict;
      await service.update(blocked);
      final decision = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'quality_control',
          operationType: 'decide_incoming_control',
          method: 'POST',
          endpoint: '/quality-control/incoming-controls/11/decision',
          payload: {'expected_version': 2, 'idempotency_key': 'decision-test'},
        ),
      );
      await service.enqueue(_siteRequestDraft(idempotencyKey: 'request-15'));

      expect((await service.retryDueOperations()).successCount, 1);
      expect(adapter.requests.single.path, '/site-requests');
      expect((await service.get(decision.id))?.attemptCount, 0);
    },
  );

  for (final (label, route, upload) in <
    (String, String, Future<void> Function(Dio, SyncQueueService, String))
  >[
    (
      'заявки',
      '/site-requests/84/files',
      (dio, queue, path) => SiteRequestsRepository(
        dio,
        syncQueueServiceFuture: Future.value(queue),
      ).uploadFile(84, path),
    ),
    (
      'журнала',
      '/journal-entries/84/attachments',
      (dio, queue, path) => ConstructionJournalRepository(
        dio,
        syncQueueServiceFuture: Future.value(queue),
      ).uploadAttachment(84, path),
    ),
  ]) {
    test(
      'фото $label сохраняется до отправки и ждёт сверки при потере ответа',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'most-photo-before-send-',
        );
        final photo = File('${directory.path}/photo.jpg');
        final copy = File('${directory.path}/queued.jpg');
        addTearDown(() async {
          if (await photo.exists()) await photo.delete();
          if (await copy.exists()) await copy.delete();
          await directory.delete();
        });
        await photo.writeAsString('photo bytes');
        final store = _MemorySyncQueueStore();
        var scope = '7:9:session-a';
        var now = DateTime.utc(2026, 12, 29);
        final requests = <RequestOptions>[];
        final dio =
            Dio()
              ..interceptors.add(
                InterceptorsWrapper(
                  onRequest: (options, handler) async {
                    requests.add(options);
                    final saved = (await store.all()).singleOrNull;
                    if (saved == null) {
                      handler.reject(
                        DioException(
                          requestOptions: options,
                          error: 'photo was not staged',
                        ),
                      );
                      return;
                    }
                    if (await photo.exists()) await photo.delete();
                    handler.reject(
                      DioException(
                        requestOptions: options,
                        type:
                            requests.length == 1
                                ? DioExceptionType.connectionTimeout
                                : DioExceptionType.receiveTimeout,
                      ),
                    );
                  },
                ),
              );
        SyncQueueService worker() => SyncQueueService(
          store: store,
          dio: dio,
          currentScope: () => scope,
          now: () => now,
          stageQueuedAttachment:
              (attachment, owner, context) async =>
                  (await File(attachment.path).copy(copy.path)).path,
          materializeAttachment: (attachment, owner) async => attachment.path,
        );

        await expectLater(
          upload(dio, worker(), photo.path),
          throwsA(
            isA<SyncQueuedException>().having(
              (error) => error.requiresReview,
              'requiresReview',
              false,
            ),
          ),
        );

        final saved = (await store.all()).single;
        final key = saved.payload['idempotency_key'];
        expect(saved.endpoint, route);
        expect(saved.status, SyncOperationStatuses.queued);
        expect(key, isA<String>());
        expect(requests.single.headers['Idempotency-Key'], key);
        expect((requests.single.data as FormData).fields, isEmpty);
        expect(await copy.readAsString(), 'photo bytes');
        scope = '8:9:session-b';
        expect((await worker().retryQueuedOperations()).successCount, 0);
        expect(requests, hasLength(1));
        scope = '7:9:session-a';
        now = now.add(const Duration(minutes: 2));
        expect((await worker().retryDueOperations()).blockedCount, 1);
        expect(
          (await store.all()).single.status,
          SyncOperationStatuses.conflict,
        );
        expect((await worker().retryQueuedOperations()).blockedCount, 1);
        expect(requests, hasLength(2));
        expect(requests.last.path, route);
        expect(requests.last.headers['Idempotency-Key'], key);
        expect(
          (requests.last.data as FormData).files.single.value.filename,
          'photo.jpg',
        );
        expect((await store.all()).single.payload['idempotency_key'], key);
      },
    );
  }

  for (final body in <Object?>[
    null,
    '<html>gateway</html>',
    {
      'success': false,
      'data': {'id': 42},
    },
  ]) {
    test(
      'ответ без подтверждения вложения оставляет файл на сверку: $body',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'most-photo-ack-',
        );
        final photo = await File(
          '${directory.path}/photo.jpg',
        ).writeAsString('photo for review');
        addTearDown(() => directory.delete(recursive: true));
        final store = _MemorySyncQueueStore();
        var requests = 0;
        final dio =
            Dio()
              ..interceptors.add(
                InterceptorsWrapper(
                  onRequest: (options, handler) {
                    requests++;
                    handler.resolve(
                      Response(
                        requestOptions: options,
                        statusCode: 200,
                        data: body,
                      ),
                    );
                  },
                ),
              );
        final repository = SiteRequestsRepository(
          dio,
          syncQueueServiceFuture: Future.value(
            SyncQueueService(store: store, dio: dio),
          ),
        );
        await expectLater(
          repository.uploadFile(84, photo.path),
          throwsA(
            isA<SyncQueuedException>().having(
              (error) => error.requiresReview,
              'requiresReview',
              true,
            ),
          ),
        );
        final saved = (await store.all()).single;
        final identical = await File(
          '${directory.path}/renamed.jpg',
        ).writeAsString('photo for review');
        await expectLater(
          repository.uploadFile(84, identical.path),
          throwsA(
            isA<SyncQueuedException>().having(
              (error) => error.queueId,
              'queueId',
              saved.id,
            ),
          ),
        );
        expect((await store.all()).single.id, saved.id);
        expect(requests, 1);
        expect(await photo.exists(), isTrue);
      },
    );
  }

  test(
    'снимок владельца проверяется после ожидания и до записи фото',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-photo-owner-',
      );
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsString('old owner');
      addTearDown(() => directory.delete(recursive: true));
      final queue = Completer<SyncQueueService>();
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final dio = _dio(adapter);
      var scope = '7:9:session-a';
      final repo = SiteRequestsRepository(
        dio,
        syncQueueServiceFuture: queue.future,
        currentAttachmentScope: () => scope,
      );

      final send = repo.uploadFile(84, photo.path);
      final checked = expectLater(send, throwsA(isA<ApiException>()));
      scope = '8:10:session-b';
      queue.complete(
        SyncQueueService(store: store, dio: dio, currentScope: () => scope),
      );
      await checked;
      expect(await store.all(), isEmpty);
      expect(adapter.requests, isEmpty);
    },
  );

  test('сверка файла не задерживает фото другой заявки', () async {
    final directory = await Directory.systemTemp.createTemp(
      'most-independent-photo-',
    );
    final photo = await File(
      '${directory.path}/photo.jpg',
    ).writeAsString('separate parent');
    addTearDown(() => directory.delete(recursive: true));
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            const _AdapterResponse(
              statusCode: 201,
              body: '{"success":true,"data":{"id":12}}',
            ),
          );
    final service = SyncQueueService(store: store, dio: _dio(adapter));
    SyncQueueDraft upload(int id) => SyncQueueDraft(
      moduleSlug: 'site_requests',
      operationType: 'upload_site_request_file',
      method: 'POST',
      endpoint: '/site-requests/$id/files',
      payload: {'idempotency_key': 'test-attachment-$id'},
      attachments: [SyncAttachmentRef(field: 'file', path: photo.path)],
    );
    final blocked = await service.enqueue(upload(84));
    blocked.status = SyncOperationStatuses.conflict;
    await service.update(blocked);
    final independent = await service.enqueue(upload(85));

    final result = await service.retryDueOperations();

    expect(result.blockedCount, 1);
    expect(result.successCount, 1);
    expect(adapter.requests.single.path, '/site-requests/85/files');
    expect(await service.get(independent.id), isNull);
    expect(await service.get(blocked.id), isNotNull);
  });

  for (final (label, module, path, resultId) in [
    ('заявки', 'site_requests', '/site-requests/84/files', 42),
    (
      'журнала',
      'construction_journal',
      '/journal-entries/84/attachments',
      '47f3a5db-393e-4e8d-a55a-30bf7454c032',
    ),
  ]) {
    for (final (failure, labelFailure, retryStatus) in [
      (DioExceptionType.connectionTimeout, 'таймаут до отправки', null),
      (DioExceptionType.receiveTimeout, 'потерянный ответ', null),
      (DioExceptionType.receiveTimeout, 'откат API с 404', 404),
      (DioExceptionType.receiveTimeout, 'откат API с 405', 405),
      (DioExceptionType.receiveTimeout, 'конфликт 409', 409),
      (DioExceptionType.receiveTimeout, 'неподтверждённый 200', 200),
      (DioExceptionType.receiveTimeout, 'некорректный ID в 201', 201),
    ]) {
      test(
        'ERP-063: фото $label повторяется после перезапуска ($labelFailure)',
        () async {
          final directory = await Directory.systemTemp.createTemp(
            'most-photo-replay-',
          );
          var isar = await _openPhotoQueueIsar(directory);
          addTearDown(() async {
            if (isar.isOpen) await isar.close(deleteFromDisk: true);
            await directory.delete(recursive: true);
          });
          var store = IsarSyncQueueStore(isar);
          final keyStore = _MemoryFileKeyStore();
          EncryptedLocalFileCache openCache() => EncryptedLocalFileCache(
            keyStore: keyStore,
            directoryProvider: () async => directory,
            temporaryDirectoryProvider: () async => directory,
          );
          var cache = openCache();
          final photo = await File(
            '${directory.path}/photo.jpg',
          ).writeAsBytes([0, 1, 200, 255]);
          var scope = '7:9:session-a';
          var now = DateTime.utc(2026, 12, 29);
          final uploadedIds = <String, Object>{};
          final multipartBodies = <String>[];
          final forms = <FormData>[];
          final returnedIds = <Object>[];
          final requests = <RequestOptions>[];
          final independentProjects = <Object?>[];
          final dio = Dio(
              BaseOptions(baseUrl: 'https://api.prohelper.test/api/v1/mobile'),
            )
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) async {
                  if (options.path == '/site-requests') {
                    independentProjects.add(
                      (options.data as Map)['project_id'],
                    );
                    handler.resolve(
                      Response(
                        requestOptions: options,
                        statusCode: 201,
                        data: {
                          'success': true,
                          'data': {
                            'id': 67,
                            'project_id': (options.data as Map)['project_id'],
                            'status': 'draft',
                          },
                        },
                      ),
                    );
                    return;
                  }
                  requests.add(options);
                  final form = options.data as FormData;
                  forms.add(form);
                  final multipartBody = latin1
                      .decode(
                        await form.finalize().expand((part) => part).toList(),
                      )
                      .replaceAll(form.boundary, '<boundary>');
                  multipartBodies.add(multipartBody);
                  final requestKey =
                      options.headers['Idempotency-Key'] as String;
                  if (multipartBodies.length == 1) {
                    if (failure == DioExceptionType.receiveTimeout) {
                      uploadedIds[requestKey] = resultId;
                    }
                    await photo.delete();
                    handler.reject(
                      DioException(requestOptions: options, type: failure),
                    );
                    return;
                  }
                  if ((retryStatus == 200 || retryStatus == 201) &&
                      requests.length == 2) {
                    handler.resolve(
                      Response(
                        requestOptions: options,
                        statusCode: retryStatus,
                        data: {
                          'success': true,
                          'data': {
                            'id': retryStatus == 200 ? resultId : 'invalid',
                          },
                        },
                      ),
                    );
                    return;
                  }
                  if (retryStatus != null && requests.length == 2) {
                    handler.reject(
                      DioException.badResponse(
                        statusCode: retryStatus,
                        requestOptions: options,
                        response: Response(
                          requestOptions: options,
                          statusCode: retryStatus,
                        ),
                      ),
                    );
                    return;
                  }
                  final id = uploadedIds.putIfAbsent(
                    requestKey,
                    () => resultId,
                  );
                  returnedIds.add(id);
                  handler.resolve(
                    Response(
                      requestOptions: options,
                      statusCode: 201,
                      data: {
                        'success': true,
                        'data': {'id': id},
                      },
                    ),
                  );
                },
              ),
            );
          SyncQueueService worker() => SyncQueueService(
            store: store,
            dio: dio,
            now: () => now,
            currentScope: () => scope,
            standaloneAttachmentReplayEnabled: true,
            stageQueuedAttachment:
                (attachment, owner, context) => cache.stageQueuedAttachment(
                  ownerIdentity: owner,
                  context: context,
                  sourcePath: attachment.path,
                ),
            materializeAttachment:
                (attachment, owner) => cache.materialize(
                  ownerIdentity: owner,
                  encryptedPath: attachment.path,
                  context: attachment.context!,
                  fileName: attachment.filename,
                ),
            deleteMaterializedAttachment: cache.deleteStagedUpload,
            deleteQueuedAttachment:
                (attachment) => cache.deleteStagedUpload(attachment.path),
          );
          final queue = Future.value(worker());
          final projects = _fieldAttachmentProjects(dio);
          final picker = projects.read(projectsProvider.notifier);
          picker.selectProject(Project.fromJson({'id': 9, 'name': 'Объект А'}));
          final originalProject =
              projects.read(projectsProvider).selectedProject!.serverId;
          final upload =
              module == 'site_requests'
                  ? SiteRequestsRepository(
                    dio,
                    syncQueueServiceFuture: queue,
                  ).uploadFile(84, photo.path)
                  : ConstructionJournalRepository(
                    dio,
                    syncQueueServiceFuture: queue,
                  ).uploadAttachment(
                    84,
                    photo.path,
                    journalId: 3,
                    projectId: originalProject,
                  );
          await expectLater(
            upload,
            throwsA(
              isA<SyncQueuedException>().having(
                (error) => error.requiresReview,
                'requiresReview',
                false,
              ),
            ),
          );
          final saved = (await store.all()).single;
          final key = saved.payload['idempotency_key'] as String;
          expect(key, matches(r'^[A-Za-z0-9_-]{16,128}$'));
          expect(saved.endpoint, path);
          if (module == 'construction_journal') {
            expect(saved.payload['queue_journal_id'], 3);
            expect(saved.payload['queue_project_id'], originalProject);
          }
          expect(saved.status, SyncOperationStatuses.queued);
          expect(
            saved.payload[queuedAttachmentReplayField],
            standaloneAttachmentReplayContract,
          );
          expect(saved.attachments.single.encrypted, isTrue);
          expect(await File(saved.attachments.single.path).exists(), isTrue);
          expect(uploadedIds, {
            if (failure == DioExceptionType.receiveTimeout) key: resultId,
          });
          expect(
            nextSyncRetryDelay([saved], scope: scope, now: now),
            isNotNull,
          );

          if (failure == DioExceptionType.receiveTimeout) {
            saved.status = SyncOperationStatuses.sending;
            await store.put(saved);
          }
          await isar.close();
          isar = await _openPhotoQueueIsar(directory);
          store = IsarSyncQueueStore(isar);
          cache = openCache();
          final restarted = worker();
          now = now.add(const Duration(minutes: 2));
          expect((await store.all()).single.payloadJson, saved.payloadJson);
          for (final otherScope in ['8:9:session-b', '7:10:session-c']) {
            scope = otherScope;
            expect(await restarted.forCurrentOwner(), isEmpty);
            expect((await restarted.retryDueOperations()).successCount, 0);
            expect(multipartBodies, hasLength(1));
          }

          scope = '7:9:session-a';
          picker.selectProject(
            Project.fromJson({'id': 16, 'name': 'Объект Б'}),
          );
          final retry = await restarted.retryDueOperations();
          final manualRetry = retryStatus == 404 || retryStatus == 405;
          final confirmed = retryStatus == null || manualRetry;
          if (retryStatus == null) {
            expect(retry.successCount, 1);
          } else {
            expect(retry.blockedCount, 1);
            final held = (await store.all()).single;
            expect(
              held.status,
              manualRetry
                  ? SyncOperationStatuses.attachmentRouteUnavailable
                  : SyncOperationStatuses.conflict,
            );
            expect(await File(held.attachments.single.path).exists(), isTrue);
            expect(nextSyncRetryDelay([held], scope: scope, now: now), isNull);
            await restarted.enqueue(
              _siteRequestDraft(
                idempotencyKey: 'request-project-16',
                projectId: 16,
              ),
            );
            expect((await restarted.retryQueuedOperations()).successCount, 1);
            expect(independentProjects, [16]);
            expect(requests, hasLength(2));
            expect(
              (await restarted.retrySelectedQueuedOperation(
                held.id,
              )).successCount,
              manualRetry ? 1 : 0,
            );
          }
          final attempts = manualRetry ? 3 : 2;
          expect(multipartBodies, List.filled(attempts, multipartBodies.first));
          expect(
            requests.map((request) => request.uri.path),
            List.filled(attempts, '/api/v1/mobile$path/idempotent'),
          );
          expect(
            multipartBodies.first,
            contains(latin1.decode([0, 1, 200, 255])),
          );
          for (final form in forms) {
            expect(form.fields, isEmpty);
            expect(form.files.single.key, 'file');
            expect(form.files.single.value.filename, 'photo.jpg');
          }
          expect(
            requests.map((request) => request.headers['Idempotency-Key']),
            List.filled(attempts, key),
          );
          expect(uploadedIds, {key: resultId});
          expect(returnedIds, [if (confirmed) resultId]);
          expect(await store.all(), hasLength(confirmed ? 0 : 1));
          expect(
            await File(saved.attachments.single.path).exists(),
            !confirmed,
          );
        },
      );
    }
  }

  test(
    'ERP-063: прежние ожидающие фото сохраняют состояние и контракт',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-photo-history-',
      );
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsString('legacy photo bytes');
      addTearDown(() async {
        await photo.delete();
        await directory.delete();
      });
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 201,
                body: '{"success":true,"data":{"id":42}}',
              ),
            );
      final store = _MemorySyncQueueStore();
      const scope = '7:9:session-a';
      final now = DateTime.utc(2026, 12, 29);
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => scope,
        standaloneAttachmentReplayEnabled: true,
        now: () => now,
      );
      Future<QueuedSyncOperation> legacy(int request, String status) async {
        final operation = await service.enqueue(
          SyncQueueDraft(
            moduleSlug: 'site_requests',
            operationType: 'upload_site_request_file',
            method: 'POST',
            endpoint: '/site-requests/$request/files',
            payload: {'idempotency_key': 'legacy-photo-$request'},
            attachments: [SyncAttachmentRef(field: 'file', path: photo.path)],
          ),
        );
        operation.status = status;
        await service.update(operation);
        return operation;
      }

      final sending = await legacy(84, SyncOperationStatuses.sending);
      final stillUnknown = await legacy(85, SyncOperationStatuses.conflict);
      final queued = await legacy(86, SyncOperationStatuses.queued);
      final result = await service.retryDueOperations();

      expect(result.blockedCount, 2);
      expect(result.successCount, 1);
      expect(adapter.requests.single.path, queued.endpoint);
      expect(
        adapter.requests.single.headers['Idempotency-Key'],
        'legacy-photo-86',
      );
      final remaining = await store.all();
      expect(remaining.map((row) => row.id), [sending.id, stillUnknown.id]);
      expect(
        remaining.map((row) => row.status),
        List.filled(2, SyncOperationStatuses.conflict),
      );
      expect(
        remaining.first.lastBusinessError,
        SyncQueueMessages.unknownOutcome,
      );
      expect(remaining.map((row) => row.payload[queuedAttachmentReplayField]), [
        null,
        null,
      ]);
      expect(nextSyncRetryDelay(remaining, scope: scope, now: now), isNull);
    },
  );
  test(
    'ERP-063: неверный ключ сохраняет фото без перехода на старый маршрут',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-invalid-photo-key-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsString('photo bytes');
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '7:9:session-a',
        standaloneAttachmentReplayEnabled: true,
        stageQueuedAttachment:
            (attachment, owner, context) async => attachment.path,
        materializeAttachment: (attachment, owner) async => attachment.path,
      );
      await expectLater(
        service.sendAttachmentDraft(
          SyncQueueDraft(
            moduleSlug: 'site_requests',
            operationType: 'upload_site_request_file',
            method: 'POST',
            endpoint: '/site-requests/84/files',
            payload: const {'idempotency_key': 'ключ длиной больше 16'},
            attachments: [
              SyncAttachmentRef(
                field: 'file',
                path: photo.path,
                filename: 'photo.jpg',
              ),
            ],
          ),
        ),
        throwsA(
          isA<SyncQueuedException>().having(
            (error) => error.requiresReview,
            'requiresReview',
            true,
          ),
        ),
      );
      final held = (await store.all()).single;
      expect(held.status, SyncOperationStatuses.conflict);
      expect(await File(held.attachments.single.path).exists(), isTrue);
      expect((await service.retryQueuedOperations()).successCount, 0);
      expect(adapter.requests, isEmpty);
    },
  );

  Future<void> replayDefectPhotos({required bool hasBatchProof}) async {
    final directory = await Directory.systemTemp.createTemp(
      'most-defect-photos-',
    );
    var isar = await _openPhotoQueueIsar(directory);
    addTearDown(() async {
      if (isar.isOpen) await isar.close(deleteFromDisk: true);
      await directory.delete(recursive: true);
    });
    final photos = [
      await File(
        '${directory.path}/first.jpg',
      ).writeAsString('first photo body'),
      await File(
        '${directory.path}/second.jpg',
      ).writeAsString('second photo body'),
    ];
    final hashes = [
      for (final photo in photos)
        sha256.convert(await photo.readAsBytes()).toString(),
    ];
    final cache = EncryptedLocalFileCache(
      keyStore: _MemoryFileKeyStore(),
      directoryProvider: () async => directory,
      temporaryDirectoryProvider: () async => directory,
    );
    var store = IsarSyncQueueStore(isar);
    final requests = <RequestOptions>[];
    final bodies = <String>[];
    final committed = <String>{};
    var scope = '7:9:session-a';
    var now = DateTime.utc(2026, 12, 29);
    final dio =
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) async {
                requests.add(options);
                final pending = (await store.all()).singleOrNull;
                if (pending == null || pending.attachments.length != 2) {
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      error: 'photos were not persisted',
                    ),
                  );
                  return;
                }
                bodies.add(
                  utf8.decode(
                    await (options.data as FormData)
                        .finalize()
                        .expand((part) => part)
                        .toList(),
                  ),
                );
                if (requests.length == 1) {
                  committed.add(options.headers['Idempotency-Key'] as String);
                  for (final photo in photos) {
                    await photo.delete();
                  }
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      type: DioExceptionType.receiveTimeout,
                    ),
                  );
                } else if (requests.length == 2) {
                  handler.reject(
                    DioException(
                      requestOptions: options,
                      type: DioExceptionType.badResponse,
                      response: Response(
                        requestOptions: options,
                        statusCode: 503,
                      ),
                    ),
                  );
                } else {
                  committed.add(options.headers['Idempotency-Key'] as String);
                  handler.resolve(
                    Response(
                      requestOptions: options,
                      statusCode: 201,
                      data: {
                        'success': true,
                        'data': {
                          'id': 42,
                          'project_id': 15,
                          if (hasBatchProof) 'uploaded_photo_ids': [1, 2],
                          'photos': [
                            {
                              'id': 1,
                              'type': 'before',
                              'url': 'first',
                              'uploaded_by_id': 7,
                              'sha256': hashes[0],
                            },
                            {
                              'id': 2,
                              'type': 'before',
                              'url': 'second',
                              'uploaded_by_id': 7,
                              'sha256': hashes[1],
                            },
                          ],
                        },
                      },
                    ),
                  );
                }
              },
            ),
          );
    SyncQueueService worker() => SyncQueueService(
      store: store,
      dio: dio,
      now: () => now,
      currentScope: () => scope,
      stageQueuedAttachment:
          (attachment, owner, context) => cache.stageQueuedAttachment(
            ownerIdentity: owner,
            context: context,
            sourcePath: attachment.path,
          ),
      materializeAttachment:
          (attachment, owner) => cache.materialize(
            ownerIdentity: owner,
            encryptedPath: attachment.path,
            context: attachment.context!,
            fileName: attachment.filename,
          ),
      deleteMaterializedAttachment: cache.deleteStagedUpload,
      deleteQueuedAttachment:
          (attachment) => cache.deleteStagedUpload(attachment.path),
    );
    final repository = QualityControlRepository(
      dio,
      syncQueueServiceFuture: Future.value(worker()),
    );

    await expectLater(
      repository.createDefect({
        'project_id': 15,
        'title': 'Трещина',
        'inspection_required': true,
      }, photoPaths: photos.map((file) => file.path).toList()),
      throwsA(isA<SyncQueuedException>()),
    );
    final saved = (await store.all()).single;
    final key = saved.payload['idempotency_key'];
    expect(saved.status, SyncOperationStatuses.queued);
    expect(saved.attachments.map((file) => file.encrypted), [true, true]);
    expect(requests, hasLength(1));
    expect(bodies, hasLength(1));
    expect(committed, {key});

    await isar.close();
    isar = await _openPhotoQueueIsar(directory);
    store = IsarSyncQueueStore(isar);
    final restarted = worker();
    now = now.add(const Duration(minutes: 2));
    scope = '8:10:session-b';
    expect((await restarted.retryQueuedOperations()).successCount, 0);
    expect(requests, hasLength(1));
    scope = '7:9:session-a';
    expect((await restarted.retryDueOperations()).retryCount, 1);
    expect((await store.all()).single.attachments, hasLength(2));
    now = now.add(const Duration(minutes: 4));
    final result = await restarted.retryDueOperations();
    expect(result.successCount, hasBatchProof ? 1 : 0);
    expect(result.blockedCount, hasBatchProof ? 0 : 1);

    expect(committed, {key});
    expect(requests.map((request) => request.headers['Idempotency-Key']), [
      key,
      key,
      key,
    ]);
    expect(
      requests.map((request) => request.path),
      List.filled(3, '/quality-control/defects'),
    );
    for (final request in requests) {
      final form = request.data as FormData;
      expect(
        Map<String, String>.fromEntries(form.fields),
        containsPair('inspection_required', '1'),
      );
      expect(
        Map<String, String>.fromEntries(form.fields),
        containsPair('project_id', '15'),
      );
      expect(form.files.map((file) => file.value.filename), [
        'first.jpg',
        'second.jpg',
      ]);
    }
    for (final body in bodies) {
      expect(body, contains('first photo body'));
      expect(body, contains('second photo body'));
    }
    if (hasBatchProof) {
      expect(await store.all(), isEmpty);
    } else {
      final retained = (await store.all()).single;
      expect(retained.status, SyncOperationStatuses.conflict);
      expect(retained.id, saved.id);
      expect(retained.localAttachments, saved.localAttachments);
      expect((await restarted.retryQueuedOperations()).successCount, 0);
      expect(requests, hasLength(3));
    }
    for (final attachment in saved.attachments) {
      expect(await File(attachment.path).exists(), !hasBatchProof);
    }
  }

  test(
    'два фото дефекта сохраняются до POST и переживают два сбоя',
    () => replayDefectPhotos(hasBatchProof: true),
  );
  test(
    'ответ дефекта без состава текущей партии сохраняет зашифрованные фото',
    () => replayDefectPhotos(hasBatchProof: false),
  );

  test('new queued actions require the authenticated session', () async {
    final store = _MemorySyncQueueStore();
    String? scope;
    final service = SyncQueueService(
      store: store,
      dio: _dio(_QueueHttpAdapter()),
      currentScope: () => scope,
    );

    await expectLater(
      service.enqueue(_siteRequestDraft()),
      throwsA(isA<ApiException>()),
    );

    scope = '27:4:session-a';
    await expectLater(
      service.enqueue(
        SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'create_request',
          method: 'POST',
          endpoint: '/site-requests',
          payload: {'queue_scope': '28:4:session-b'},
        ),
      ),
      throwsA(isA<ApiException>()),
    );
    expect(await store.all(), isEmpty);
  });

  test('ordinary queued action stays in its original session', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse.commandAccepted());
    var scope = '27:4:session-a';
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      currentScope: () => scope,
      onlineVerified: () => true,
      verifyOnline: () async => true,
    );

    final operation = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'queued-site-request'),
    );
    expect(operation.payload['queue_scope'], scope);

    for (final otherScope in [
      '28:4:session-a',
      '27:5:session-a',
      '27:4:session-b',
    ]) {
      scope = otherScope;
      final result = await service.retryQueuedOperations();
      expect(result.successCount, 0);
      expect(result.blockedCount, 1);
      expect(adapter.requests, isEmpty);
    }

    await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'current-owner', projectId: 16),
    );
    final result = await service.retryDueOperations();
    expect(result.successCount, 1);
    expect(adapter.requests.single.headers['Idempotency-Key'], 'current-owner');
    expect(adapter.requests.single.data, containsPair('project_id', 16));
    expect((await store.get(operation.id))?.attemptCount, 0);
  });

  test(
    'site request retry rechecks its context after connection verification',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final started = Completer<void>();
      final verified = Completer<bool>();
      var contextIsCurrent = true;
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '27:4:session-a',
        verifyOnline: () {
          started.complete();
          return verified.future;
        },
      );
      final operation = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'guarded-retry'),
      );

      final result = service.retrySelectedQueuedOperation(
        operation.id,
        canRetry: () => contextIsCurrent,
      );
      await started.future;
      contextIsCurrent = false;
      verified.complete(true);

      expect((await result).successCount, 0);
      expect(adapter.requests, isEmpty);
      expect((await store.get(operation.id))?.attemptCount, 0);
    },
  );

  test(
    'site request retry rechecks its context after waiting for the queue',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final verification = Completer<bool>();
      var verifications = 0;
      var contextIsCurrent = true;
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '27:4:session-a',
        verifyOnline: () {
          verifications++;
          return verification.future;
        },
      );
      final operation = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'waiting-retry'),
      );
      final background = service.retryDueOperations();
      final retry = service.retrySelectedQueuedOperation(
        operation.id,
        canRetry: () => contextIsCurrent,
      );
      contextIsCurrent = false;
      verification.complete(false);

      await Future.wait([background, retry]);
      expect(verifications, 1);
      expect(adapter.requests, isEmpty);
      expect((await store.get(operation.id))?.attemptCount, 0);
    },
  );

  test(
    'site request retry restores the previous attempt when context changes before HTTP',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      var contextIsCurrent = true;
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
        currentScope: () => '27:4:session-a',
      );
      final operation = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'permission-retry'),
      );
      operation
        ..status = SyncOperationStatuses.permissionDenied
        ..lastBusinessError = SyncQueueMessages.permissionDenied;
      await store.put(operation);
      store.onPut = (saved) {
        if (saved.status == SyncOperationStatuses.sending) {
          contextIsCurrent = false;
        }
      };

      final result = await service.retryPermissionDenied(
        operation.id,
        canRetry: () => contextIsCurrent,
      );

      expect(result.successCount, 0);
      expect(adapter.requests, isEmpty);
      final retained = await store.get(operation.id);
      expect(retained?.status, SyncOperationStatuses.permissionDenied);
      expect(retained?.lastBusinessError, SyncQueueMessages.permissionDenied);
      expect(retained?.attemptCount, 0);
      expect(retained?.lastAttemptAt, isNull);
    },
  );

  test(
    'site request retry processes the acknowledgement after its screen closes',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..requestStarted = Completer<void>()
            ..responseGate = Completer<void>()
            ..responses.add(const _AdapterResponse.commandAccepted());
      var contextIsCurrent = true;
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '27:4:session-a',
      );
      final operation = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'confirmed-retry'),
      );
      final retry = service.retrySelectedQueuedOperation(
        operation.id,
        canRetry: () => contextIsCurrent,
      );
      await adapter.requestStarted!.future;
      contextIsCurrent = false;
      adapter.responseGate!.complete();

      expect((await retry).successCount, 1);
      expect(await store.get(operation.id), isNull);
      expect(adapter.requests, hasLength(1));
    },
  );

  test('manual retry bypasses backoff for a queued operation', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse.commandAccepted());
    final now = DateTime(2026, 9, 28, 10);
    var verificationCount = 0;
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      now: () => now,
      currentScope: () => '27:4:session-a',
      onlineVerified: () => true,
      verifyOnline: () async {
        verificationCount++;
        return true;
      },
    );
    final operation = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'manual-retry-42'),
    );
    operation.nextAttemptAt = now.add(const Duration(hours: 1));
    await service.update(operation);

    final automatic = await service.retryDueOperations();

    expect(automatic.retryCount, 1);
    expect(adapter.requests, isEmpty);
    expect(
      (await store.get(operation.id))?.status,
      SyncOperationStatuses.queued,
    );

    final manual = await service.retryQueuedOperations();

    expect(manual.successCount, 1);
    expect(adapter.requests, hasLength(1));
    expect(
      adapter.requests.single.headers['Idempotency-Key'],
      'manual-retry-42',
    );
    expect(verificationCount, 2);
    expect(await store.all(), isEmpty);
  });

  test(
    'permission denied operation retries only after explicit request',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 403,
                body: '{"message":"denied"}',
              ),
            )
            ..responses.add(const _AdapterResponse.commandAccepted());
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '27:4:session-a',
        onlineVerified: () => true,
        verifyOnline: () async => true,
      );
      final operation = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'permission-retry-42'),
      );
      final originalPayload = Map<String, dynamic>.from(operation.payload);

      final denied = await service.retryQueuedOperations();

      expect(denied.blockedCount, 1);
      expect(adapter.requests, hasLength(1));
      final deniedOperation = await store.get(operation.id);
      expect(deniedOperation?.status, SyncOperationStatuses.permissionDenied);
      expect(deniedOperation?.payload, originalPayload);

      final automatic = await service.retryDueOperations();

      expect(automatic.blockedCount, 1);
      expect(adapter.requests, hasLength(1));

      final manual = await service.retryPermissionDenied(operation.id);

      expect(manual.successCount, 1);
      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests[1].headers['Idempotency-Key'],
        'permission-retry-42',
      );
      expect(adapter.requests[1].data, {
        'project_id': 15,
        'request_type': 'material_request',
        'title': 'Материалы',
        'idempotency_key': 'permission-retry-42',
      });
      expect((await store.get(operation.id)), isNull);
    },
  );

  test(
    'permission denied operation can be discarded by its current owner',
    () async {
      final store = _MemorySyncQueueStore();
      var scope = '27:4:session-a';
      final service = SyncQueueService(
        store: store,
        dio: _dio(_QueueHttpAdapter()),
        currentScope: () => scope,
      );
      final operation = await service.enqueue(_siteRequestDraft());
      operation.status = SyncOperationStatuses.permissionDenied;
      await service.update(operation);

      scope = '28:4:session-b';
      await expectLater(
        service.discardForCurrentOwner(operation.id),
        throwsA(isA<ApiException>()),
      );
      expect(await store.get(operation.id), isNotNull);

      scope = '27:4:session-a';
      expect(await service.discardForCurrentOwner(operation.id), isTrue);
      expect(await store.get(operation.id), isNull);
    },
  );

  test('ordinary queued action does not send session scope to API', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse.commandAccepted());
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      currentScope: () => '27:4:session-a',
      onlineVerified: () => true,
      verifyOnline: () async => true,
    );

    await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'queued-site-request'),
    );
    expect((await service.retryDueOperations()).successCount, 1);
    expect(
      adapter.requests.single.data.toString(),
      isNot(contains('queue_scope')),
    );
  });

  test('resumes interrupted idempotent action after app restart', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            const _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
          );
    const scope = '27:4:session-a';
    final firstService = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      currentScope: () => scope,
    );
    final operation = await firstService.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'machinery_operations',
        operationType: 'finish_shift',
        method: 'POST',
        endpoint: '/machinery-operations/shift-reports/42/finish',
        payload: {'idempotency_key': 'finish-shift-42'},
      ),
    );
    operation.status = SyncOperationStatuses.sending;
    await store.put(operation);

    final restartedService = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      currentScope: () => scope,
      onlineVerified: () => true,
      verifyOnline: () async => true,
    );
    final result = await restartedService.retryDueOperations();

    expect(result.successCount, 1);
    expect(
      adapter.requests.single.headers['Idempotency-Key'],
      'finish-shift-42',
    );
    expect(await store.all(), isEmpty);
  });

  test(
    'does not replay interrupted action with unknown server outcome',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      const scope = '27:4:session-a';
      final firstService = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => scope,
      );
      final operation = await firstService.enqueue(_siteRequestDraft());
      operation.status = SyncOperationStatuses.sending;
      await store.put(operation);

      final restartedService = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => scope,
        onlineVerified: () => true,
        verifyOnline: () async => true,
      );
      final result = await restartedService.retryQueuedOperations();
      final recovered = await store.get(operation.id);

      expect(result.blockedCount, 1);
      expect(recovered?.status, SyncOperationStatuses.conflict);
      expect(
        recovered?.lastBusinessError,
        'Неизвестно, выполнено ли действие на сервере. Проверьте его перед повторной отправкой.',
      );
      expect(adapter.requests, isEmpty);
    },
  );

  test('current owner sees only its own queued operations', () async {
    final store = _MemorySyncQueueStore();
    var scope = '27:4:session-a';
    final service = SyncQueueService(
      store: store,
      dio: _dio(_QueueHttpAdapter()),
      currentScope: () => scope,
    );
    final own = await service.enqueue(_siteRequestDraft());
    await store.put(
      QueuedSyncOperation.fromDraft(
        const SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'create_receipt',
          method: 'POST',
          endpoint: '/warehouse/operations/receipt',
          payload: {'queue_scope': '28:4:session-b'},
        ),
        createdAt: DateTime(2026, 8, 23, 11),
      ),
    );
    await store.put(
      QueuedSyncOperation.fromDraft(
        _siteRequestDraft(),
        createdAt: DateTime(2026, 8, 23, 12),
      ),
    );

    expect((await service.forCurrentOwner()).map((item) => item.id), [own.id]);

    scope = '28:4:session-b';
    expect((await service.forCurrentOwner()).single.moduleSlug, 'warehouse');
    scope = '';
    expect(await service.forCurrentOwner(), isEmpty);
  });

  test('reviewed action can only be discarded by its owner', () async {
    final store = _MemorySyncQueueStore();
    var scope = '27:4:session-a';
    final service = SyncQueueService(
      store: store,
      dio: _dio(_QueueHttpAdapter()),
      currentScope: () => scope,
    );
    final operation = await service.enqueue(_siteRequestDraft());

    expect(await service.discardReviewedForCurrentOwner(operation.id), isFalse);
    expect(await store.get(operation.id), isNotNull);

    operation.status = SyncOperationStatuses.conflict;
    await store.put(operation);
    scope = '28:4:session-b';
    await expectLater(
      service.discardReviewedForCurrentOwner(operation.id),
      throwsA(isA<ApiException>()),
    );
    expect(await store.get(operation.id), isNotNull);

    scope = '27:4:session-a';
    expect(await service.discardReviewedForCurrentOwner(operation.id), isTrue);
    expect(await store.get(operation.id), isNull);
    expect(await service.discardReviewedForCurrentOwner(operation.id), isFalse);
  });

  test(
    'publishes enqueue, delete, and flush changes to queue observers',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(const _AdapterResponse.commandAccepted());
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '27:4:session-a',
        onlineVerified: () => true,
        verifyOnline: () async => true,
      );
      final changes = StreamIterator<int>(service.changes);
      Future<void> expectChange(String action) async {
        final changed = await changes.moveNext().timeout(
          const Duration(seconds: 2),
          onTimeout: () => false,
        );
        expect(changed, isTrue, reason: 'Missing queue change after $action.');
      }

      final enqueueChange = expectChange('enqueue');
      final deleted = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'queued-site-request'),
      );
      await enqueueChange;
      final deleteChange = expectChange('delete');
      await service.delete(deleted.id);
      await deleteChange;

      final secondEnqueueChange = expectChange('second enqueue');
      await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'queued-site-request'),
      );
      await secondEnqueueChange;
      final result = await service.retryDueOperations();
      await expectChange('mark sending');
      await expectChange('successful removal');
      expect(result.successCount, 1);
      expect(await store.all(), isEmpty);
      await changes.cancel();
    },
  );

  test('coalesces simultaneous flush requests into one network send', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse.commandAccepted());
    final verification = Completer<bool>();
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      verifyOnline: () => verification.future,
    );
    await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'queued-site-request'),
    );

    final first = service.retryDueOperations();
    final second = service.retryDueOperations();
    verification.complete(true);
    final results = await Future.wait([first, second]);

    expect(identical(first, second), isTrue);
    expect(results.map((result) => result.successCount), everyElement(1));
    expect(adapter.requests, hasLength(1));
  });

  test(
    'clearing an owner waits for an in-flight request before deleting it',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
            );
      final requestStarted = Completer<void>();
      final responseGate = Completer<void>();
      adapter.requestStarted = requestStarted;
      adapter.responseGate = responseGate;
      var scope = '27:4:session-a';
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => scope,
        onlineVerified: () => true,
        verifyOnline: () async => true,
      );
      await service.enqueue(_startShiftDraft);
      await service.enqueue(_siteRequestDraft(idempotencyKey: 'old-owner'));

      final flush = service.retryDueOperations();
      await requestStarted.future;
      scope = '28:4:session-b';
      final clear = service.clearScope('27:4:session-a');
      await Future<void>.delayed(Duration.zero);
      expect(await store.all(), hasLength(2));

      responseGate.complete();
      await Future.wait([flush, clear]);

      expect(
        adapter.requests.single.headers['Idempotency-Key'],
        'offline-start',
      );
      expect(await store.all(), isEmpty);
    },
  );

  test('editing a queued action preserves its original session', () async {
    final store = _MemorySyncQueueStore();
    var scope = '27:4:session-a';
    final service = SyncQueueService(
      store: store,
      dio: _dio(_QueueHttpAdapter()),
      currentScope: () => scope,
    );
    final operation = await service.enqueue(_siteRequestDraft());

    await service.replaceDraftPayload(
      operation.id,
      payload: {'project_id': 15, 'title': 'Исправлено'},
      attachments: const [],
    );
    expect((await store.get(operation.id))?.payload['queue_scope'], scope);

    scope = '28:4:session-b';
    await expectLater(
      service.replaceDraftPayload(
        operation.id,
        payload: {'project_id': 15, 'title': 'Чужое изменение'},
        attachments: const [],
      ),
      throwsA(isA<ApiException>()),
    );
    expect((await store.get(operation.id))?.payload['title'], 'Исправлено');
  });

  test(
    'legacy action without session scope does not block new actions',
    () async {
      final store = _MemorySyncQueueStore();
      await store.put(
        QueuedSyncOperation.fromDraft(
          _siteRequestDraft(idempotencyKey: 'queued-site-request'),
          createdAt: DateTime(2026, 9, 20),
        ),
      );
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(const _AdapterResponse.commandAccepted());
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '27:4:session-a',
        onlineVerified: () => true,
        verifyOnline: () async => true,
      );

      await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'queued-site-request'),
      );
      final result = await service.retryDueOperations();
      expect(result.successCount, 1);
      expect(result.blockedCount, 1);
      expect(adapter.requests, hasLength(1));
      expect(
        (await store.all()).single.status,
        SyncOperationStatuses.permissionDenied,
      );
    },
  );

  test('legal archive queue waits for online identity verification', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            const _AdapterResponse(statusCode: 200, body: '{"data":{}}'),
          );
    var verified = false;
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      currentScope: () => '27:4:session-a',
      onlineVerified: () => verified,
      verifyOnline: () async => verified,
    );
    await service.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'legal_archive',
        operationType: 'approve',
        method: 'POST',
        endpoint: '/legal-archive/documents/8/actions/approve',
        payload: {
          'idempotency_key': 'action-key',
          'instance_lock_version': 4,
          'step_lock_version': 7,
          'queue_scope': '27:4:session-a',
          'queue_owner_identity': '27:4:session-a',
          'queue_user_id': 27,
          'queue_organization_id': 4,
          'queue_session_id': 'session-a',
        },
      ),
    );

    expect((await service.retryQueuedOperations()).successCount, 0);
    expect(adapter.requests, isEmpty);
    expect((await store.all()).single.status, SyncOperationStatuses.queued);

    verified = true;
    expect((await service.retryQueuedOperations()).successCount, 1);
    expect(adapter.requests, hasLength(1));
    expect(adapter.requests.single.headers['Idempotency-Key'], 'action-key');
    expect(
      adapter.requests.single.data.toString(),
      isNot(contains('queue_scope')),
    );
    expect(await store.all(), isEmpty);
  });

  test(
    'journal worker pauses for review after ambiguous submit result',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 200,
                body: '{"data":{"id":42,"journal_id":7,"status":"draft"}}',
              ),
            )
            ..responses.add(_AdapterResponse.networkError());
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 9, 20, 10),
        currentScope: () => '9:3',
      );
      await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'construction_journal',
          operationType: 'create_entry',
          method: 'POST',
          endpoint: '/construction-journals/7/entries',
          payload: {
            'idempotency_key': 'journal-1',
            'queue_scope': '9:3',
            'journal_id': 7,
            'submit_intent': true,
            'submit_after_create': false,
            'work_description': 'Монтаж',
          },
        ),
      );
      final first = await service.retryDueOperations();
      expect(first.blockedCount, 1);
      expect(first.retryCount, 0);
      final saved = (await store.all()).single;
      expect(saved.payload['created_entry_id'], 42);
      expect(saved.endpoint, '/journal-entries/42/submit');
      expect(saved.status, SyncOperationStatuses.conflict);
      expect(saved.lastBusinessError, SyncQueueMessages.unknownOutcome);
      expect(adapter.requests.map((r) => r.path), [
        '/construction-journals/7/entries',
        '/journal-entries/42/submit',
      ]);
      final restarted = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 9, 20, 11),
        currentScope: () => '9:3',
      );
      expect((await restarted.retryDueOperations()).blockedCount, 1);
      expect(adapter.requests, hasLength(2));
      expect((await store.all()).single.status, SyncOperationStatuses.conflict);
    },
  );

  test(
    'journal worker recovers interrupted sending with known ID without create',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 200,
                body: '{"data":{"id":42,"status":"submitted"}}',
              ),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => '9:3',
      );
      final operation = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'construction_journal',
          operationType: 'create_entry',
          method: 'POST',
          endpoint: '/construction-journals/7/entries',
          payload: {
            'idempotency_key': 'journal-1',
            'queue_scope': '9:3',
            'journal_id': 7,
            'submit_intent': true,
            'created_entry_id': 42,
            'stage': 'created',
          },
        ),
      );
      operation.status = SyncOperationStatuses.sending;
      await store.put(operation);
      expect((await service.retryDueOperations()).successCount, 1);
      expect(adapter.requests.single.path, '/journal-entries/42/submit');
      expect(await store.all(), isEmpty);
    },
  );

  test(
    'journal worker does not send scoped operation while logged out',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => null,
      );
      await store.put(
        QueuedSyncOperation.fromDraft(
          const SyncQueueDraft(
            moduleSlug: 'construction_journal',
            operationType: 'submit_entry',
            method: 'POST',
            endpoint: '/journal-entries/42/submit',
            payload: {'queue_scope': '9:3', 'idempotency_key': 'j'},
          ),
          createdAt: DateTime(2026, 9, 20),
        ),
      );
      expect((await service.retryDueOperations()).blockedCount, 1);
      expect(adapter.requests, isEmpty);
      expect(await store.all(), hasLength(1));
    },
  );

  test('keeps an ambiguous initial send for review', () async {
    final store = _MemorySyncQueueStore();
    final service = SyncQueueService(
      store: store,
      dio: Dio(),
      now: () => DateTime(2026, 5, 22, 10),
    );
    final repository = _QueueAwareHarness(Future.value(service));

    await expectLater(
      repository.submitWithNetworkError(_siteRequestDraft()),
      throwsA(
        predicate<SyncQueuedException>(
          (error) =>
              error.requiresReview &&
              error.message == SyncQueueMessages.unknownOutcome,
        ),
      ),
    );

    final operations = await store.all();
    expect(operations, hasLength(1));
    expect(operations.single.moduleSlug, 'site_requests');
    expect(operations.single.operationType, 'create_site_request');
    expect(operations.single.status, SyncOperationStatuses.conflict);
    expect(
      operations.single.lastBusinessError,
      SyncQueueMessages.unknownOutcome,
    );
    expect(operations.single.attemptCount, 1);
    expect(operations.single.nextAttemptAt, isNull);
  });

  test('keeps a verified connect timeout queued for its first send', () async {
    final store = _MemorySyncQueueStore();
    final service = SyncQueueService(
      store: store,
      dio: Dio(),
      now: () => DateTime(2026, 9, 20, 10),
    );
    final repository = _QueueAwareHarness(Future.value(service));

    await expectLater(
      repository.submitWithNetworkError(
        _siteRequestDraft(),
        type: DioExceptionType.connectionTimeout,
      ),
      throwsA(
        predicate<SyncQueuedException>(
          (error) =>
              !error.requiresReview &&
              error.message == SyncQueueMessages.queuedForNetwork,
        ),
      ),
    );

    final operation = (await store.all()).single;
    expect(operation.status, SyncOperationStatuses.queued);
    expect(operation.attemptCount, 1);
    expect(operation.lastBusinessError, SyncQueueMessages.queuedForNetwork);
    expect(operation.nextAttemptAt, DateTime(2026, 9, 20, 10, 1));
  });

  test(
    'queueAndThrow reports review after an ambiguous initial failure',
    () async {
      final store = _MemorySyncQueueStore();
      final service = SyncQueueService(store: store, dio: Dio());
      final repository = _QueueAwareHarness(Future.value(service));

      await expectLater(
        repository.queueAfterFailure(
          _siteRequestDraft(),
          DioException(
            requestOptions: RequestOptions(path: '/site-requests'),
            type: DioExceptionType.receiveTimeout,
          ),
        ),
        throwsA(
          predicate<SyncQueuedException>(
            (error) =>
                error.requiresReview &&
                error.message == SyncQueueMessages.unknownOutcome,
          ),
        ),
      );
      expect((await store.all()).single.status, SyncOperationStatuses.conflict);
    },
  );

  test(
    'recordInitialFailure distinguishes journal create from submit',
    () async {
      final store = _MemorySyncQueueStore();
      final service = SyncQueueService(store: store, dio: Dio());
      final error = DioException(
        requestOptions: RequestOptions(path: '/journal-entries/42/submit'),
        type: DioExceptionType.receiveTimeout,
      );
      final create = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'construction_journal',
          operationType: 'create_entry',
          method: 'POST',
          endpoint: '/construction-journals/7/entries',
          payload: {'idempotency_key': 'journal-create-key'},
        ),
      );
      final submit = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'construction_journal',
          operationType: 'submit_entry',
          method: 'POST',
          endpoint: '/journal-entries/42/submit',
          payload: {'idempotency_key': 'journal-submit-key'},
        ),
      );

      final sendingCreate = await service.markOperationSending(create.id);
      expect(sendingCreate?.status, SyncOperationStatuses.sending);
      await expectLater(
        service.markOperationSending(submit.id),
        throwsA(isA<SyncQueuedException>()),
      );

      final createAfterFailure = await service.recordInitialFailure(
        create.id,
        error,
      );
      expect(createAfterFailure?.status, SyncOperationStatuses.queued);
      expect(createAfterFailure?.attemptCount, 1);
      await service.delete(create.id);
      final sendingSubmit = await service.markOperationSending(submit.id);
      expect(sendingSubmit?.status, SyncOperationStatuses.sending);
      final submitAfterFailure = await service.recordInitialFailure(
        submit.id,
        error,
      );

      expect(submitAfterFailure?.status, SyncOperationStatuses.conflict);
      expect(submitAfterFailure?.attemptCount, 1);
      expect(
        submitAfterFailure?.lastBusinessError,
        SyncQueueMessages.unknownOutcome,
      );
    },
  );

  test('retries queued draft after network returns', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()..responses.add(_AdapterResponse.commandAccepted());
    final dio = _dio(adapter);
    final service = SyncQueueService(
      store: store,
      dio: dio,
      now: () => DateTime(2026, 5, 22, 10),
    );

    await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'queued-site-request'),
    );
    final result = await service.retryDueOperations();

    expect(result.successCount, 1);
    expect(result.retryCount, 0);
    expect(await store.all(), isEmpty);
    expect(adapter.requests.single.path, '/site-requests');
    expect(adapter.requests.single.method, 'POST');
  });

  test(
    'keeps an unkeyed action for review after receive timeout and restart',
    () async {
      final store = _MemorySyncQueueStore();
      final firstAdapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 0,
                body: '',
                errorType: DioExceptionType.receiveTimeout,
              ),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(firstAdapter),
        now: () => DateTime(2026, 9, 20, 10),
        verifyOnline: () async => true,
      );
      final operation = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'quality_control',
          operationType: 'create_defect',
          method: 'POST',
          endpoint: '/quality-control/defects',
          payload: {'project_id': 7, 'description': 'Трещина'},
        ),
      );

      final firstResult = await service.retryDueOperations();
      final saved = await store.get(operation.id);

      expect(firstResult.blockedCount, 1);
      expect(firstResult.retryCount, 0);
      expect(firstAdapter.requests, hasLength(1));
      expect(saved?.status, SyncOperationStatuses.conflict);
      expect(saved?.nextAttemptAt, isNull);
      expect(saved?.lastBusinessError, SyncQueueMessages.unknownOutcome);

      final retryAdapter = _QueueHttpAdapter();
      final restartedService = SyncQueueService(
        store: store,
        dio: _dio(retryAdapter),
        now: () => DateTime(2026, 9, 20, 10, 5),
        verifyOnline: () async => true,
      );
      final retryResult = await restartedService.retryDueOperations();

      expect(retryResult.blockedCount, 1);
      expect(retryAdapter.requests, isEmpty);
      expect(
        (await store.get(operation.id))?.status,
        SyncOperationStatuses.conflict,
      );
    },
  );

  test('keeps an unkeyed action for review after a server 5xx', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            const _AdapterResponse(statusCode: 503, body: '{"message":"busy"}'),
          );
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      verifyOnline: () async => true,
    );
    final operation = await service.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: 'create_defect',
        method: 'POST',
        endpoint: '/quality-control/defects',
        payload: {'project_id': 7},
      ),
    );

    final result = await service.retryDueOperations();

    expect(result.blockedCount, 1);
    expect(result.retryCount, 0);
    expect(
      (await store.get(operation.id))?.status,
      SyncOperationStatuses.conflict,
    );
    expect(
      (await store.get(operation.id))?.lastBusinessError,
      SyncQueueMessages.unknownOutcome,
    );
  });

  test(
    'keeps a keyed action retryable and reports server failure after 5xx',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 503,
                body: '{"message":"busy"}',
              ),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 9, 28, 10),
        verifyOnline: () async => true,
      );
      final operation = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'construction_journal',
          operationType: 'create_entry',
          method: 'POST',
          endpoint: '/construction-journals/7/entries',
          payload: {'idempotency_key': 'journal-create-key', 'journal_id': 7},
        ),
      );

      final result = await service.retryDueOperations();
      final saved = await store.get(operation.id);

      expect(result.retryCount, 1);
      expect(result.blockedCount, 0);
      expect(saved?.status, SyncOperationStatuses.queued);
      expect(saved?.lastBusinessError, SyncQueueMessages.serverFailure);
      expect(saved?.nextAttemptAt, DateTime(2026, 9, 28, 10, 1));
    },
  );

  test(
    'a client key alone does not authorize retry for an unknown contract',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 0,
                body: '',
                errorType: DioExceptionType.receiveTimeout,
              ),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        verifyOnline: () async => true,
      );
      await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'quality_control',
          operationType: 'verify_defect',
          method: 'POST',
          endpoint: '/quality-control/defects/7/verify',
          payload: {'idempotency_key': 'unconfirmed-key'},
        ),
      );

      await service.retryDueOperations();

      expect((await store.all()).single.status, SyncOperationStatuses.conflict);
      expect(
        (await store.all()).single.lastBusinessError,
        SyncQueueMessages.unknownOutcome,
      );
    },
  );

  test(
    'retries a verified idempotent action with the same key after timeout',
    () async {
      final store = _MemorySyncQueueStore();
      final firstAdapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 0,
                body: '',
                errorType: DioExceptionType.receiveTimeout,
              ),
            );
      var now = DateTime(2026, 9, 20, 10);
      final firstService = SyncQueueService(
        store: store,
        dio: _dio(firstAdapter),
        now: () => now,
        verifyOnline: () async => true,
      );
      await firstService.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'create_site_request',
          method: 'POST',
          endpoint: '/site-requests',
          payload: {'idempotency_key': 'site-request-42', 'project_id': 15},
        ),
      );

      final firstResult = await firstService.retryDueOperations();
      expect(firstResult.retryCount, 1);
      expect((await store.all()).single.status, SyncOperationStatuses.queued);

      now = now.add(const Duration(minutes: 2));
      final retryAdapter =
          _QueueHttpAdapter()
            ..responses.add(const _AdapterResponse.commandAccepted());
      final restartedService = SyncQueueService(
        store: store,
        dio: _dio(retryAdapter),
        now: () => now,
        verifyOnline: () async => true,
      );
      final retryResult = await restartedService.retryDueOperations();

      expect(retryResult.successCount, 1);
      expect(
        firstAdapter.requests.single.headers['Idempotency-Key'],
        'site-request-42',
      );
      expect(
        retryAdapter.requests.single.headers['Idempotency-Key'],
        'site-request-42',
      );
      expect(await store.all(), isEmpty);
    },
  );

  test(
    'connect timeout stays queued so an unkeyed action can make its first send',
    () async {
      final store = _MemorySyncQueueStore();
      final firstAdapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 0,
                body: '',
                errorType: DioExceptionType.connectionTimeout,
              ),
            );
      var now = DateTime(2026, 9, 20, 10);
      final service = SyncQueueService(
        store: store,
        dio: _dio(firstAdapter),
        now: () => now,
        verifyOnline: () async => true,
      );
      final operation = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'quality_control',
          operationType: 'create_defect',
          method: 'POST',
          endpoint: '/quality-control/defects',
          payload: {'project_id': 7},
        ),
      );

      final firstResult = await service.retryDueOperations();
      expect(firstResult.retryCount, 1);
      expect(
        (await store.get(operation.id))?.status,
        SyncOperationStatuses.queued,
      );

      now = now.add(const Duration(minutes: 2));
      final retryAdapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
            );
      final restartedService = SyncQueueService(
        store: store,
        dio: _dio(retryAdapter),
        now: () => now,
        verifyOnline: () async => true,
      );
      expect((await restartedService.retryDueOperations()).successCount, 1);
      expect(retryAdapter.requests, hasLength(1));
      expect(await store.all(), isEmpty);
    },
  );

  test(
    'stops after an earlier operation retries to preserve dependency order',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(_AdapterResponse.networkError())
            ..responses.add(
              _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
      );
      await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'site-request-before-dependent'),
      );
      await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'receive_project_delivery',
          method: 'POST',
          endpoint: '/warehouse/project-material-deliveries/10/receive',
          payload: <String, dynamic>{
            'quantity': 1,
            'idempotency_key': 'dependent-operation',
          },
        ),
      );

      final result = await service.retryDueOperations();

      expect(result.retryCount, 1);
      expect(result.successCount, 0);
      expect(adapter.requests, hasLength(1));
      expect(await store.all(), hasLength(2));
    },
  );

  test('reuses queued machinery idempotency key as request header', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
          );
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      now: () => DateTime(2026, 8, 11, 10),
    );
    await service.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'machinery_operations',
        operationType: 'finish_shift',
        method: 'POST',
        endpoint: '/machinery-operations/shift-reports/42/finish',
        payload: <String, dynamic>{
          'meter_end': 108,
          'idempotency_key': 'offline-shift-42',
        },
      ),
    );

    await service.retryDueOperations();

    expect(
      adapter.requests.single.headers['Idempotency-Key'],
      'offline-shift-42',
    );
  });

  test('does not retry validation error until user edits draft', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(
            _AdapterResponse(
              statusCode: 422,
              body: '{"message":"Проверьте количество"}',
            ),
          )
          ..responses.add(_AdapterResponse.commandAccepted());
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      now: () => DateTime(2026, 5, 22, 10),
    );

    final queued = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'queued-site-request'),
    );
    final blockedResult = await service.retryDueOperations();

    expect(blockedResult.blockedCount, 1);
    final blocked = await store.get(queued.id);
    expect(blocked?.status, SyncOperationStatuses.needsEdit);
    expect(blocked?.lastBusinessError, 'Проверьте количество');

    final skippedResult = await service.retryDueOperations();
    expect(skippedResult.successCount, 0);
    expect(adapter.requests, hasLength(1));

    await service.replaceDraftPayload(
      queued.id,
      payload: <String, dynamic>{
        'project_id': 15,
        'request_type': 'material_request',
        'title': 'Материалы',
        'quantity': 12,
        'idempotency_key': 'queued-site-request',
      },
      attachments: const <SyncAttachmentRef>[],
    );
    final successResult = await service.retryDueOperations();

    expect(successResult.successCount, 1);
    expect(await store.all(), isEmpty);
    expect(adapter.requests, hasLength(2));
  });

  test(
    'marks conflict for editing and preserves dependent operation order',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              _AdapterResponse(
                statusCode: 409,
                body: '{"message":"Операция конфликтует с текущими данными"}',
              ),
            )
            ..responses.add(_AdapterResponse.commandAccepted());
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
      );
      final conflicted = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'queued-site-request'),
      );
      await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'receive_project_delivery',
          method: 'POST',
          endpoint: '/warehouse/project-material-deliveries/10/receive',
          payload: <String, dynamic>{
            'quantity': 1,
            'idempotency_key': 'dependent-operation',
          },
        ),
      );

      final result = await service.retryDueOperations();

      expect(result.blockedCount, 1);
      expect(result.successCount, 0);
      expect(adapter.requests, hasLength(1));
      final blocked = await store.get(conflicted.id);
      expect(blocked?.status, SyncOperationStatuses.conflict);
      expect(
        blocked?.lastBusinessError,
        'Операция конфликтует с текущими данными',
      );
      expect(await store.all(), hasLength(2));
    },
  );

  test(
    'blocked predecessor fences later operations across retry runs',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              _AdapterResponse(
                statusCode: 409,
                body: '{"message":"Смена уже открыта на другом устройстве"}',
              ),
            )
            ..responses.add(
              _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
      );
      final start = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'machinery_operations',
          operationType: 'start_shift',
          method: 'POST',
          endpoint: '/machinery-operations/shift-reports',
          payload: <String, dynamic>{'idempotency_key': 'offline-start'},
        ),
      );
      await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'machinery_operations',
          operationType: 'finish_shift',
          method: 'POST',
          endpoint: '/machinery-operations/shift-reports/42/finish',
          payload: <String, dynamic>{'idempotency_key': 'offline-finish'},
        ),
      );

      await service.retryDueOperations();
      final secondRun = await service.retryDueOperations();

      expect(secondRun.blockedCount, 1);
      expect(secondRun.successCount, 0);
      expect(adapter.requests, hasLength(1));
      expect(
        (await store.get(start.id))?.status,
        SyncOperationStatuses.conflict,
      );
      expect(await store.all(), hasLength(2));
    },
  );

  test(
    'shift conflict leaves its dependent commands queued but sends requests',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 409,
                body: '{"message":"Смена уже открыта"}',
              ),
            )
            ..responses.add(
              const _AdapterResponse.commandAccepted(statusCode: 201),
            )
            ..responses.add(
              const _AdapterResponse.commandAccepted(statusCode: 201),
            );
      SyncQueueService createService() => SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
        currentScope: () => '27:4:session-a',
      );
      final service = createService();
      final start = await service.enqueue(_startShiftDraft);
      final fuel = await service.enqueue(_recordFuelDraft);
      final finish = await service.enqueue(_finishShiftDraft);
      final request = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-15'),
      );

      final firstRun = await service.retryDueOperations();

      expect(firstRun.blockedCount, 1);
      expect(firstRun.successCount, 1);
      expect(await store.get(request.id), isNull);
      expect(
        (await store.get(start.id))?.status,
        SyncOperationStatuses.conflict,
      );
      expect(
        (await store.get(start.id))?.lastBusinessError,
        'Смена уже открыта',
      );
      expect((await store.get(fuel.id))?.attemptCount, 0);
      expect((await store.get(finish.id))?.attemptCount, 0);

      final restarted = createService();
      await restarted.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-16', projectId: 16),
      );
      final secondRun = await restarted.retryQueuedOperations();

      expect(secondRun.blockedCount, 1);
      expect(secondRun.successCount, 1);
      expect(
        adapter.requests.map((request) => request.headers['Idempotency-Key']),
        ['offline-start', 'request-15', 'request-16'],
      );
      expect(adapter.requests.last.data, containsPair('project_id', 16));
      expect(await store.get(finish.id), isNotNull);
    },
  );

  test(
    'shift replays a lost response in insertion order after clock rollback and restart',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'sync-queue-restart-',
      );
      var isar = await _openPhotoQueueIsar(directory);
      addTearDown(() async {
        if (isar.isOpen) await isar.close(deleteFromDisk: true);
        final lockFile = File('${directory.path}/queue-restart.isar-lck');
        if (await lockFile.exists()) await lockFile.delete();
        await directory.delete();
      });
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse(
                statusCode: 0,
                body: '',
                errorType: DioExceptionType.receiveTimeout,
              ),
            )
            ..responses.addAll(
              List.filled(5, const _AdapterResponse.commandAccepted()),
            );
      var now = DateTime(2026, 8, 23, 10);
      SyncQueueService createService() => SyncQueueService(
        store: IsarSyncQueueStore(isar),
        dio: _dio(adapter),
        now: () => now,
        currentScope: () => '27:4:session-a',
      );
      final service = createService();
      final start = await service.enqueue(_startShiftDraft);
      final fuel = await service.enqueue(_recordFuelDraft);
      now = now.subtract(const Duration(hours: 1));
      final finish = await service.enqueue(_finishShiftDraft);
      await service.replaceDraftPayload(
        fuel.id,
        payload: {...fuel.payload, 'quantity': 20},
        attachments: const [],
      );
      await service.enqueue(_siteRequestDraft(idempotencyKey: 'request-15'));

      expect(fuel.createdAt, start.createdAt);
      expect(finish.createdAt.isBefore(fuel.createdAt), isTrue);
      expect(finish.id, greaterThan(fuel.id));

      final firstRun = await service.retryDueOperations();
      expect(
        adapter.requests.map((request) => request.headers['Idempotency-Key']),
        ['offline-start', 'request-15'],
      );
      final saved = (await service.get(start.id))!;

      expect(firstRun.retryCount, 1);
      expect(firstRun.successCount, 1);
      expect(saved.status, SyncOperationStatuses.queued);
      expect(saved.payload['idempotency_key'], 'offline-start');
      expect(saved.lastBusinessError, SyncQueueMessages.queuedForNetwork);
      expect((await IsarSyncQueueStore(isar).get(finish.id))?.attemptCount, 0);

      await isar.close();
      isar = await _openPhotoQueueIsar(directory);
      final restarted = createService();
      final persisted = await restarted.all();
      expect(persisted.map((operation) => operation.id), [
        start.id,
        fuel.id,
        finish.id,
      ]);
      expect(persisted[0].createdAt, persisted[1].createdAt);
      expect(persisted[2].createdAt.isBefore(persisted[1].createdAt), isTrue);
      expect(persisted[1].payload['quantity'], 20);
      await restarted.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-16', projectId: 16),
      );
      final duringBackoff = await restarted.retryDueOperations();

      expect(duringBackoff.retryCount, 1);
      expect(duringBackoff.successCount, 1);
      expect((await IsarSyncQueueStore(isar).get(finish.id))?.attemptCount, 0);

      now = saved.nextAttemptAt!;
      final recovered = await restarted.retryDueOperations();

      expect(recovered.successCount, 3);
      expect(
        adapter.requests.map((request) => request.headers['Idempotency-Key']),
        [
          'offline-start',
          'request-15',
          'request-16',
          'offline-start',
          'offline-fuel',
          'offline-finish',
        ],
      );
      expect(adapter.requests[3].data, adapter.requests[0].data);
      expect(await restarted.all(), isEmpty);
    },
  );

  test(
    'unknown command is a barrier between otherwise independent operations',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final service = SyncQueueService(store: store, dio: _dio(adapter));
      final start = await service.enqueue(_startShiftDraft);
      start.status = SyncOperationStatuses.conflict;
      await service.update(start);
      final unknown = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'create_site_request',
          method: 'POST',
          endpoint: '/legacy/site-requests/convert',
          payload: {'idempotency_key': 'legacy-operation'},
        ),
      );
      await service.enqueue(_siteRequestDraft(idempotencyKey: 'request-15'));

      final result = await service.retryQueuedOperations();

      expect(result.successCount, 0);
      expect(adapter.requests, isEmpty);
      expect((await store.get(unknown.id))?.attemptCount, 0);
      expect(await store.all(), hasLength(3));
    },
  );

  test(
    'explicit permission retry respects predecessors in its own queue',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.addAll(
              List.filled(2, const _AdapterResponse.commandAccepted()),
            );
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
        currentScope: () => '27:4:session-a',
      );
      final start = await service.enqueue(_startShiftDraft);
      final finish = await service.enqueue(_finishShiftDraft);
      final request = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-15'),
      );
      for (final operation in [start, finish, request]) {
        operation.status = SyncOperationStatuses.permissionDenied;
        await service.update(operation);
      }

      expect((await service.retryPermissionDenied(finish.id)).blockedCount, 1);
      expect(adapter.requests, isEmpty);
      expect((await service.retryPermissionDenied(request.id)).successCount, 1);
      expect((await service.retryPermissionDenied(start.id)).successCount, 1);
      expect(
        adapter.requests.map((request) => request.headers['Idempotency-Key']),
        ['request-15', 'offline-start'],
      );
      expect((await store.get(finish.id))?.attemptCount, 0);
    },
  );

  test('linked quality defect waits for its journal entry', () async {
    final store = _MemorySyncQueueStore();
    final adapter = _QueueHttpAdapter();
    final service = SyncQueueService(store: store, dio: _dio(adapter));
    final journal = await service.enqueue(_journalEntryDraft);
    journal.status = SyncOperationStatuses.conflict;
    await service.update(journal);
    final linked = await service.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: 'create_defect',
        method: 'POST',
        endpoint: '/quality-control/defects',
        payload: {'construction_journal_entry_id': 42, 'project_id': 15},
      ),
    );

    final result = await service.retryDueOperations();

    expect(result.successCount, 0);
    expect(adapter.requests, isEmpty);
    expect((await store.get(linked.id))?.attemptCount, 0);
  });

  test('сбой заявки сохраняет порядок только в её проекте', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.addAll([
            const _AdapterResponse.commandAccepted(),
            _AdapterResponse.networkError(),
            const _AdapterResponse.commandAccepted(),
          ]);
    final service = SyncQueueService(store: store, dio: _dio(adapter));
    await service.enqueue(_siteRequestDraft(idempotencyKey: 'earlier-15'));
    final sameProject = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'later-15'),
    );
    final otherProject = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'request-16', projectId: 16),
    );
    final thirdProject = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'request-17', projectId: 17),
    );

    expect(
      (await service.retrySelectedQueuedOperation(sameProject.id)).blockedCount,
      1,
    );
    expect(
      (await service.retrySelectedQueuedOperation(
        otherProject.id,
      )).successCount,
      1,
    );
    final result = await service.retryDueOperations();
    expect(result.retryCount, 1);
    expect(result.successCount, 1);
    expect(await store.get(thirdProject.id), isNull);
    expect((await store.get(sameProject.id))?.attemptCount, 0);
    expect(
      adapter.requests.map((request) => request.headers['Idempotency-Key']),
      ['request-16', 'earlier-15', 'request-17'],
    );
  });

  test(
    'старая команда с известным проектом пропускает другой проект',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(const _AdapterResponse.commandAccepted());
      final service = SyncQueueService(store: store, dio: _dio(adapter));
      final legacy = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'legacy',
          operationType: 'unknown',
          method: 'POST',
          endpoint: '/legacy',
          payload: {'project_id': '15', 'idempotency_key': 'legacy-key'},
        ),
      );
      legacy.status = SyncOperationStatuses.sending;
      await service.update(legacy);
      final dependent = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-15'),
      );
      final independent = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-16', projectId: 16),
      );

      final result = await service.retryDueOperations();
      expect(result.blockedCount, 1);
      expect(result.successCount, 1);
      expect(await store.get(independent.id), isNull);
      expect((await store.get(dependent.id))?.attemptCount, 0);
      expect(
        (await store.get(legacy.id))?.lastBusinessError,
        SyncQueueMessages.unknownOutcome,
      );
      expect(adapter.requests.single.headers['Idempotency-Key'], 'request-16');
    },
  );

  test('вложение блокирует отправку записи и зависимую смену', () async {
    final store = _MemorySyncQueueStore();
    final adapter =
        _QueueHttpAdapter()
          ..responses.add(const _AdapterResponse.commandAccepted());
    final service = SyncQueueService(store: store, dio: _dio(adapter));
    final attachment = await service.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'construction_journal',
        operationType: 'upload_journal_attachment',
        method: 'POST',
        endpoint: '/journal-entries/42/attachments',
        payload: {},
      ),
    );
    attachment.status = SyncOperationStatuses.conflict;
    await service.update(attachment);
    final submit = await service.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'construction_journal',
        operationType: 'submit_entry',
        method: 'POST',
        endpoint: '/journal-entries/42/submit',
        payload: {},
      ),
    );
    final shift = await service.enqueue(_startShiftDraft);
    await service.enqueue(_siteRequestDraft(idempotencyKey: 'request-15'));

    final result = await service.retryDueOperations();
    expect(result.successCount, 1);
    expect((await store.get(shift.id))?.attemptCount, 0);
    expect((await store.get(submit.id))?.attemptCount, 0);
    expect(
      (await service.retrySelectedQueuedOperation(shift.id)).blockedCount,
      1,
    );
    expect(adapter.requests.single.path, '/site-requests');
  });

  test(
    'journal predecessor delays a shift while a material request can proceed',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse.commandAccepted(statusCode: 201),
            );
      final service = SyncQueueService(store: store, dio: _dio(adapter));
      final journal = await service.enqueue(_journalEntryDraft);
      journal.status = SyncOperationStatuses.conflict;
      await service.update(journal);
      final shift = await service.enqueue(_startShiftDraft);
      await service.enqueue(_siteRequestDraft(idempotencyKey: 'request-15'));

      final result = await service.retryDueOperations();

      expect(result.blockedCount, 1);
      expect(result.successCount, 1);
      expect(adapter.requests.single.path, '/site-requests');
      expect((await store.get(shift.id))?.attemptCount, 0);
    },
  );

  test(
    'конфликт выдачи топлива задерживает завершение той же смены, а заявка повторяется по таймеру',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.addAll([
              const _AdapterResponse(
                statusCode: 409,
                body: '{"message":"Смена изменилась"}',
              ),
              const _AdapterResponse(
                statusCode: 503,
                body: '{"message":"Повторите позже"}',
              ),
              const _AdapterResponse.commandAccepted(statusCode: 201),
            ]);
      var now = DateTime(2026, 8, 23, 10);
      const scope = '27:4:session-a';
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => now,
        currentScope: () => scope,
      );
      final fuel = await service.enqueue(_recordFuelDraft);
      final finish = await service.enqueue(_finishShiftDraft);
      final request = await service.enqueue(
        _siteRequestDraft(idempotencyKey: 'request-15'),
      );

      final first = await service.retryDueOperations();

      expect(first.blockedCount, 1);
      expect(first.retryCount, 1);
      expect(
        (await service.get(fuel.id))?.status,
        SyncOperationStatuses.conflict,
      );
      expect((await service.get(finish.id))?.attemptCount, 0);
      expect(adapter.requests.map((request) => request.path), [
        '/machinery-operations/fuel-issues',
        '/site-requests',
      ]);
      final savedRequest = (await service.get(request.id))!;
      final delay = nextSyncRetryDelay(
        await service.all(),
        scope: scope,
        now: now,
      );
      expect(delay, savedRequest.nextAttemptAt!.difference(now));

      now = now.add(delay!);
      expect((await service.retryDueOperations()).successCount, 1);
      expect(adapter.requests.last.headers['Idempotency-Key'], 'request-15');
      expect((await service.get(finish.id))?.attemptCount, 0);
      expect(await service.get(request.id), isNull);
      expect(
        nextSyncRetryDelay(await service.all(), scope: scope, now: now),
        isNull,
      );
    },
  );

  test(
    'старая отправленная смена требует проверки, независимая заявка отправляется',
    () async {
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              const _AdapterResponse.commandAccepted(statusCode: 201),
            );
      final service = SyncQueueService(store: store, dio: _dio(adapter));
      final legacy = await service.enqueue(
        const SyncQueueDraft(
          moduleSlug: 'machinery_operations',
          operationType: 'create_shift_report',
          method: 'POST',
          endpoint: '/machinery-operations/shift-reports',
          payload: {'project_id': 15},
        ),
      );
      legacy.status = SyncOperationStatuses.sending;
      await service.update(legacy);
      final fuel = await service.enqueue(_recordFuelDraft);
      await service.enqueue(_siteRequestDraft(idempotencyKey: 'request-15'));

      final result = await service.retryDueOperations();

      expect(result.blockedCount, 1);
      expect(result.successCount, 1);
      expect(adapter.requests.single.path, '/site-requests');
      expect(
        (await service.get(legacy.id))?.lastBusinessError,
        SyncQueueMessages.unknownOutcome,
      );
      expect((await service.get(fuel.id))?.attemptCount, 0);
    },
  );

  test('removes queued item after successful submit', () async {
    final store = _MemorySyncQueueStore();
    final service = SyncQueueService(
      store: store,
      dio: _dio(
        _QueueHttpAdapter()
          ..responses.add(_AdapterResponse.commandAccepted(statusCode: 201)),
      ),
      now: () => DateTime(2026, 5, 22, 10),
    );

    final queued = await service.enqueue(
      _siteRequestDraft(idempotencyKey: 'queued-site-request'),
    );
    await service.retryDueOperations();

    expect(await store.get(queued.id), isNull);
  });

  test('старый уже отправленный приход с фото требует сверки', () async {
    final tempDir = await Directory.systemTemp.createTemp('sync-queue-test-');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final photo = File('${tempDir.path}${Platform.pathSeparator}receipt.jpg');
    await photo.writeAsBytes(<int>[1, 2, 3, 4]);

    final store = _MemorySyncQueueStore();
    final adapter = _QueueHttpAdapter();
    final service = SyncQueueService(
      store: store,
      dio: _dio(adapter),
      now: () => DateTime(2026, 5, 22, 10),
    );

    final queued = await service.enqueue(
      SyncQueueDraft(
        moduleSlug: 'warehouse',
        operationType: 'create_receipt',
        method: 'POST',
        endpoint: '/warehouse/operations/receipt',
        payload: const <String, dynamic>{
          'warehouse_id': '1',
          'material_id': '5',
          'quantity': '2',
          'price': '100',
          'idempotency_key': 'receipt-attachment-retry',
        },
        attachments: <SyncAttachmentRef>[
          SyncAttachmentRef(
            field: 'photos[]',
            path: photo.path,
            filename: 'receipt.jpg',
          ),
        ],
      ),
      initialFailure: DioException(
        requestOptions: RequestOptions(path: '/warehouse/operations/receipt'),
        type: DioExceptionType.sendTimeout,
      ),
    );

    final retryResult = await service.retryDueOperations();
    final retained = await store.get(queued.id);

    expect(retryResult.blockedCount, 1);
    expect(retained?.localAttachments, <String>[photo.path]);
    expect(retained?.status, SyncOperationStatuses.conflict);
    expect(adapter.requests, isEmpty);
  });

  test(
    'replays encrypted attachment after picker file is removed and service restarts',
    () async {
      final supportDirectory = await Directory.systemTemp.createTemp(
        'sync-queue-support-',
      );
      final temporaryDirectory = await Directory.systemTemp.createTemp(
        'sync-queue-temporary-',
      );
      addTearDown(() async {
        if (await supportDirectory.exists()) {
          await supportDirectory.delete(recursive: true);
        }
        if (await temporaryDirectory.exists()) {
          await temporaryDirectory.delete(recursive: true);
        }
      });
      final fileCache = EncryptedLocalFileCache(
        keyStore: _MemoryFileKeyStore(),
        directoryProvider: () async => supportDirectory,
        temporaryDirectoryProvider: () async => temporaryDirectory,
      );
      final pickerFile = File(
        '${temporaryDirectory.path}${Platform.pathSeparator}picked.jpg',
      );
      final imageBytes = <int>[1, 2, 3, 4, 5, 6];
      final hash = sha256.convert(imageBytes).toString();
      await pickerFile.writeAsBytes(imageBytes);
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(
              _AdapterResponse(
                statusCode: 200,
                body:
                    '{"success":true,"data":{"movement_id":3,"photo_gallery":[{"id":2,"movement_id":3,"url":"photo","sha256":"$hash"}]}}',
              ),
            );
      const scope = '27:4:session-a';
      List<int>? materializedBytes;

      SyncQueueService createService() => SyncQueueService(
        store: store,
        dio: _dio(adapter),
        currentScope: () => scope,
        onlineVerified: () => true,
        verifyOnline: () async => true,
        stageQueuedAttachment:
            (attachment, ownerIdentity, context) =>
                fileCache.stageQueuedAttachment(
                  ownerIdentity: ownerIdentity,
                  context: context,
                  sourcePath: attachment.path,
                ),
        materializeAttachment: (attachment, ownerIdentity) async {
          final path = await fileCache.materialize(
            ownerIdentity: ownerIdentity,
            encryptedPath: attachment.path,
            context: attachment.context!,
            fileName: attachment.filename,
          );
          materializedBytes = await File(path).readAsBytes();
          return path;
        },
        deleteMaterializedAttachment: fileCache.deleteStagedUpload,
        deleteQueuedAttachment:
            (attachment) => fileCache.deleteStagedUpload(attachment.path),
      );

      final queued = await createService().enqueue(
        SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'create_receipt',
          method: 'POST',
          endpoint: '/warehouse/operations/receipt',
          payload: const {
            'idempotency_key': '16536ea1-b22c-4c00-9793-91e78ebd7863',
          },
          attachments: [
            SyncAttachmentRef(
              field: 'photos[]',
              path: pickerFile.path,
              filename: 'picked.jpg',
            ),
          ],
        ),
      );
      final stagedPath = queued.attachments.single.path;
      expect(queued.attachments.single.encrypted, isTrue);
      expect(await File(stagedPath).readAsBytes(), isNot(equals(imageBytes)));

      await pickerFile.delete();
      final result = await createService().retryDueOperations();

      expect(result.successCount, 1);
      expect(materializedBytes, imageBytes);
      expect(
        adapter.requests.single.path,
        '/warehouse/operations/receipt/idempotent',
      );
      expect(
        adapter.requests.single.headers['Idempotency-Key'],
        '16536ea1-b22c-4c00-9793-91e78ebd7863',
      );
      expect(
        (adapter.requests.single.data as FormData).fields.map(
          (field) => field.key,
        ),
        isNot(contains('queue_scope')),
      );
      expect(await File(stagedPath).exists(), isFalse);
      expect(await store.all(), isEmpty);
    },
  );

  test(
    'marks missing queued attachment for repair instead of hanging',
    () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'sync-queue-missing-',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      final store = _MemorySyncQueueStore();
      final adapter = _QueueHttpAdapter();
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => DateTime(2026, 8, 23, 10),
      );
      final queued = await service.enqueue(
        SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'create_receipt',
          method: 'POST',
          endpoint: '/warehouse/operations/receipt',
          payload: const <String, dynamic>{'idempotency_key': 'receipt-42'},
          attachments: <SyncAttachmentRef>[
            SyncAttachmentRef(
              field: 'photos[]',
              path: '${tempDir.path}${Platform.pathSeparator}missing.jpg',
              filename: 'missing.jpg',
            ),
          ],
        ),
      );

      final result = await service.retryDueOperations();
      final recovered = await store.get(queued.id);

      expect(result.blockedCount, 1);
      expect(recovered?.status, SyncOperationStatuses.needsEdit);
      expect(recovered?.lastBusinessError, isNotEmpty);
      expect(adapter.requests, isEmpty);
    },
  );

  test(
    'encrypted legal upload keeps owner and idempotency across retry',
    () async {
      final directory = await Directory.systemTemp.createTemp('legal-queue-');
      final materialized = File('${directory.path}/materialized.pdf');
      await materialized.writeAsBytes(<int>[1, 2, 3]);
      final store = _MemorySyncQueueStore();
      final adapter =
          _QueueHttpAdapter()
            ..responses.add(_AdapterResponse.networkError())
            ..responses.add(
              const _AdapterResponse(statusCode: 200, body: '{"ok":true}'),
            );
      var now = DateTime(2026, 8, 23, 10);
      final owners = <String>[];
      final service = SyncQueueService(
        store: store,
        dio: _dio(adapter),
        now: () => now,
        currentScope: () => '27:4:session-a',
        onlineVerified: () => true,
        verifyOnline: () async => true,
        materializeAttachment: (attachment, ownerIdentity) async {
          owners.add(ownerIdentity);
          return materialized.path;
        },
      );
      final queued = await service.enqueue(
        SyncQueueDraft(
          moduleSlug: 'legal_archive',
          operationType: 'upload_paper_original',
          method: 'POST',
          endpoint: '/legal-archive/signature-requests/31/upload-original',
          payload: const {
            'idempotency_key': 'immutable-key',
            'queue_scope': '27:4:session-a',
            'queue_owner_identity': '27:4:session-a',
            'signed_at': '2026-08-23T07:00:00.000Z',
            'lock_version': 5,
          },
          attachments: [
            SyncAttachmentRef(
              field: 'file',
              path: '/protected/upload.enc',
              filename: 'signed.pdf',
              encrypted: true,
              context: 'upload:31:immutable-key',
            ),
          ],
        ),
      );

      final first = await service.retryDueOperations();
      expect(first.retryCount, 1);
      final retained = await store.get(queued.id);
      expect(retained?.payload['queue_owner_identity'], '27:4:session-a');
      expect(
        adapter.requests.single.headers['Idempotency-Key'],
        'immutable-key',
      );

      now = now.add(const Duration(minutes: 2));
      final second = await service.retryDueOperations();
      expect(second.successCount, 1);
      expect(owners, ['27:4:session-a', '27:4:session-a']);
      expect(adapter.requests[1].headers['Idempotency-Key'], 'immutable-key');
      expect(await store.get(queued.id), isNull);
      await directory.delete(recursive: true);
    },
  );
}

const _journalEntryDraft = SyncQueueDraft(
  moduleSlug: 'construction_journal',
  operationType: 'create_and_submit_entry',
  method: 'POST',
  endpoint: '/construction-journals/7/entries',
  payload: {
    'journal_id': 7,
    'schedule_task_id': 11,
    'idempotency_key': 'journal-42',
  },
);

const _startShiftDraft = SyncQueueDraft(
  moduleSlug: 'machinery_operations',
  operationType: 'start_shift',
  method: 'POST',
  endpoint: '/machinery-operations/shift-reports',
  payload: {'project_id': 15, 'idempotency_key': 'offline-start'},
);

const _recordFuelDraft = SyncQueueDraft(
  moduleSlug: 'machinery_operations',
  operationType: 'record_fuel',
  method: 'POST',
  endpoint: '/machinery-operations/fuel-issues',
  payload: {
    'shift_report_id': 42,
    'project_id': 15,
    'idempotency_key': 'offline-fuel',
  },
);

const _finishShiftDraft = SyncQueueDraft(
  moduleSlug: 'machinery_operations',
  operationType: 'finish_shift',
  method: 'POST',
  endpoint: '/machinery-operations/shift-reports/42/finish',
  payload: {'idempotency_key': 'offline-finish'},
);

SyncQueueDraft _siteRequestDraft({String? idempotencyKey, int projectId = 15}) {
  return SyncQueueDraft(
    moduleSlug: 'site_requests',
    operationType: 'create_site_request',
    method: 'POST',
    endpoint: '/site-requests',
    payload: {
      'project_id': projectId,
      'request_type': 'material_request',
      'title': 'Материалы',
      if (idempotencyKey != null) 'idempotency_key': idempotencyKey,
    },
  );
}

void _testFieldAttachmentOwnershipAfterRestart() {
  for (final scenario in _AttachmentScenario.values) {
    test('ERP-020: ${scenario.name} keeps its owner after restart', () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-field-file-',
      );
      var isar = await _openPhotoQueueIsar(directory);
      addTearDown(() async {
        if (isar.isOpen) await isar.close(deleteFromDisk: true);
        await directory.delete(recursive: true);
      });
      var store = IsarSyncQueueStore(isar);
      final keyStore = _MemoryFileKeyStore();
      EncryptedLocalFileCache openCache() => EncryptedLocalFileCache(
        keyStore: keyStore,
        directoryProvider: () async => directory,
        temporaryDirectoryProvider: () async => directory,
      );
      var cache = openCache();
      const owner = '7:9:session-a';
      const otherScopes = ['8:9:session-b', '7:10:session-c', '7:9:session-d'];
      String? scope = owner;
      String? readScope() => scope;
      var now = DateTime.utc(2026, 12, 29);
      const bytes = [0, 180, 34, 255];
      final photo = await File(
        '${directory.path}/photo.jpg',
      ).writeAsBytes(bytes);
      final hash = sha256.convert(bytes).toString();
      final requests = <RequestOptions>[];
      final uploads = <RequestOptions>[];
      final uploadedBytes = <List<int>>[];
      QueuedSyncOperation? beforeFirstResponse;
      final dio =
          Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) async {
                  requests.add(options);
                  if (options.method == 'GET') {
                    handler.resolve(
                      Response(
                        requestOptions: options,
                        statusCode: 200,
                        data: {'success': true, 'data': []},
                        headers: Headers.fromMap({
                          warehouseBalancePhotoCapabilityHeader: ['v1'],
                        }),
                      ),
                    );
                    return;
                  }
                  uploads.add(options);
                  final file = (options.data as FormData).files.single.value;
                  uploadedBytes.add(
                    await file.finalize().expand((part) => part).toList(),
                  );
                  if (uploads.length == 1) {
                    beforeFirstResponse = (await store.all()).singleOrNull;
                    handler.reject(
                      DioException(
                        requestOptions: options,
                        type: DioExceptionType.receiveTimeout,
                      ),
                    );
                    return;
                  }
                  handler.resolve(
                    Response(
                      requestOptions: options,
                      statusCode: scenario.successStatus,
                      data: {
                        'success': true,
                        'data': scenario.confirmation(
                          hash,
                          uploads.first.headers['Idempotency-Key'] as String,
                        ),
                      },
                    ),
                  );
                },
              ),
            );
      SyncQueueService worker() => SyncQueueService(
        store: store,
        dio: dio,
        currentScope: readScope,
        onlineVerified: () => true,
        now: () => now,
        stageQueuedAttachment:
            (file, identity, context) => cache.stageQueuedAttachment(
              ownerIdentity: identity,
              context: context,
              sourcePath: file.path,
            ),
        materializeAttachment:
            (file, identity) => cache.materialize(
              ownerIdentity: identity,
              encryptedPath: file.path,
              context: file.context!,
              fileName: file.filename,
            ),
        deleteQueuedAttachment: (file) => cache.deleteStagedUpload(file.path),
        deleteMaterializedAttachment: cache.deleteStagedUpload,
      );

      final projects = _fieldAttachmentProjects(dio);
      final picker = projects.read(projectsProvider.notifier);
      picker.selectProject(Project.fromJson({'id': 15, 'name': 'Объект А'}));
      final initialProject =
          projects.read(projectsProvider).selectedProject!.serverId;
      final service = worker();
      await expectLater(
        scenario.submit(
          dio,
          Future.value(service),
          readScope,
          photo.path,
          initialProject,
        ),
        throwsA(
          isA<SyncQueuedException>().having(
            (error) => error.requiresReview,
            'requiresReview',
            false,
          ),
        ),
      );
      final saved = (await store.all()).single;
      final key = saved.payload['idempotency_key'];
      final staged = saved.attachments.single;
      expect(beforeFirstResponse?.id, saved.id);
      expect(beforeFirstResponse?.status, SyncOperationStatuses.sending);
      expect(saved.status, SyncOperationStatuses.queued);
      expect(saved.payload['queue_scope'], owner);
      expect(
        key,
        isA<String>().having((key) => key.isNotEmpty, 'isNotEmpty', true),
      );
      expect(staged.encrypted, isTrue);
      expect(staged.path, isNot(photo.path));
      final encrypted = File(staged.path);
      final encryptedBytes = await encrypted.readAsBytes();
      expect(encryptedBytes, isNot(bytes));
      await photo.delete();

      final initialRequestCount = requests.length;
      for (final otherScope in otherScopes) {
        scope = otherScope;
        await expectLater(
          service.retrySelectedQueuedOperation(saved.id),
          throwsA(
            isA<ApiException>().having(
              (error) => error.message,
              'message',
              SyncQueueMessages.permissionDenied,
            ),
          ),
        );
        expect(requests, hasLength(initialRequestCount));
      }

      saved.status = SyncOperationStatuses.sending;
      await store.put(saved);
      await isar.close();
      isar = await _openPhotoQueueIsar(directory);
      store = IsarSyncQueueStore(isar);
      cache = openCache();
      final restarted = worker();
      now = now.add(const Duration(minutes: 2));
      for (final otherScope in [...otherScopes, null]) {
        scope = otherScope;
        expect(await restarted.forCurrentOwner(), isEmpty);
        expect((await restarted.retryDueOperations()).successCount, 0);
        expect(requests, hasLength(initialRequestCount));
        final held = (await store.all()).single;
        expect(held.status, SyncOperationStatuses.sending);
        expect(held.attemptCount, 1);
        expect(held.payloadJson, saved.payloadJson);
        expect(held.attachmentsJson, saved.attachmentsJson);
        expect(await encrypted.readAsBytes(), encryptedBytes);
      }

      scope = owner;
      picker.selectProject(Project.fromJson({'id': 16, 'name': 'Объект Б'}));
      expect(projects.read(projectsProvider).selectedProject?.serverId, 16);
      expect((await restarted.forCurrentOwner()).single.id, saved.id);
      expect((await restarted.retryDueOperations()).successCount, 1);
      expect(uploads, hasLength(2));
      expect(uploadedBytes, [bytes, bytes]);
      expect(await store.all(), isEmpty);
      expect(await encrypted.exists(), isFalse);
      final fields = Map.fromEntries((uploads.first.data as FormData).fields);
      for (final upload in uploads) {
        final form = upload.data as FormData;
        expect(upload.headers['Idempotency-Key'], key);
        expect(upload.path, scenario.uploadPath);
        expect(upload.extra[scenario.scopeExtra], owner);
        expect(upload.followRedirects, isFalse);
        final wireFields = Map.fromEntries(form.fields);
        expect(wireFields, fields);
        expect(wireFields, isNot(contains('queue_scope')));
        if (scenario.sendsProject) {
          expect(wireFields['project_id'], initialProject.toString());
        }
        expect(form.files.single.key, scenario.fileField);
        expect(form.files.single.value.filename, 'photo.jpg');
      }
    });
  }
}

ProviderContainer _fieldAttachmentProjects(Dio dio) {
  final projects = ProviderContainer(
    overrides: [
      projectsProvider.overrideWith(
        (ref) => ProjectsNotifier(ProjectsRepository(dio)),
      ),
    ],
  );
  addTearDown(projects.dispose);
  return projects;
}

enum _AttachmentScenario {
  incomingCreate(
    '/quality-control/incoming-controls',
    'files[0][file]',
    201,
    true,
  ),
  incomingDecision(
    '/quality-control/incoming-controls/42/decision',
    'files[0][file]',
    200,
    true,
  ),
  incomingRevision(
    '/quality-control/incoming-controls/42/revise',
    'files[0][file]',
    200,
    true,
  ),
  incomingAttachment(
    '/quality-control/incoming-controls/42/attachments',
    'file',
    200,
    true,
  ),
  defectResolution(
    '/quality-control/defects/42/resolve',
    'photos[0][file]',
    200,
    false,
  ),
  balanceGallery(
    '/warehouse/balances/3/8/photos/idempotent',
    'photos[]',
    200,
    false,
  ),
  projectDelivery(
    '/warehouse/project-material-deliveries/42/receive',
    'incoming_control[files][0][file]',
    200,
    true,
  ),
  purchaseOrder(
    '/procurement/purchase-orders/42/receive-materials',
    'items[0][incoming_control][files][0][file]',
    200,
    true,
  );

  const _AttachmentScenario(
    this.uploadPath,
    this.fileField,
    this.successStatus,
    this.sendsProject,
  );

  final String uploadPath;
  final String fileField;
  final int successStatus;
  final bool sendsProject;

  String get scopeExtra => switch (this) {
    projectDelivery || purchaseOrder => durableCommandScopeExtra,
    _ => attachmentScopeExtra,
  };

  Future<void> submit(
    Dio dio,
    Future<SyncQueueService> queue,
    String? Function() readScope,
    String path,
    int projectId,
  ) async {
    const key = '16536ea1-b22c-4c00-9793-91e78ebd7863';
    final incoming = IncomingControlRepository(
      dio,
      syncQueueServiceFuture: queue,
      currentAttachmentScope: readScope,
    );
    final record = IncomingControlModel.fromJson({
      'id': 42,
      'project_id': projectId,
      'version': 3,
    });
    final files = [IncomingControlUpload(path: path, kind: 'inspection_photo')];
    final warehouse = WarehouseRepository(
      dio,
      syncQueueServiceFuture: queue,
      currentAttachmentScope: readScope,
    );
    await switch (this) {
      incomingCreate => incoming.create(
        {'project_id': projectId},
        files: files,
        idempotencyKey: key,
      ),
      incomingDecision => incoming.decide(
        record,
        {'status': 'accepted'},
        files: files,
        idempotencyKey: key,
      ),
      incomingRevision => incoming.revise(
        record,
        {},
        files: files,
        idempotencyKey: key,
      ),
      incomingAttachment => incoming.attach(record, path, idempotencyKey: key),
      defectResolution => QualityControlRepository(
        dio,
        syncQueueServiceFuture: queue,
        currentAttachmentScope: readScope,
      ).resolveDefect(42, photoPaths: [path]),
      balanceGallery => warehouse.uploadBalancePhotos(3, 8, [path]),
      projectDelivery => warehouse.receiveProjectMaterialDelivery(
        deliveryId: 42,
        projectId: projectId,
        projectWarehouseId: 3,
        quantity: 2,
        operationKey: key,
        incomingControlFiles: files,
      ),
      purchaseOrder => ProcurementRepository(
        dio,
        syncQueueServiceFuture: queue,
        currentAttachmentScope: readScope,
      ).receiveMaterials(
        orderId: 42,
        warehouseId: 3,
        projectId: projectId,
        receiptDate: '2026-12-29',
        operationKey: key,
        items: [
          ProcurementReceiveItemPayload(
            itemId: 11,
            quantityReceived: 2,
            price: 10,
            incomingControlFiles: files,
          ),
        ],
      ),
    };
  }

  Object confirmation(String hash, String key) => switch (this) {
    incomingCreate ||
    incomingDecision ||
    incomingRevision ||
    incomingAttachment => {
      'id': 42,
      'project_id': 15,
      'version': 4,
      'attachments': [
        {
          'id': sha256.convert(utf8.encode('7:$key')).toString(),
          'content_hash': hash,
        },
      ],
    },
    defectResolution => {
      'id': 42,
      'uploaded_photo_ids': [1],
      'photos': [
        {
          'id': 1,
          'type': 'after',
          'url': 'photo',
          'uploaded_by_id': 7,
          'sha256': hash,
        },
      ],
    },
    balanceGallery => [
      {
        'id': 1,
        'warehouse_id': 3,
        'material_id': 8,
        'url': 'photo',
        'sha256': hash,
      },
    ],
    projectDelivery || purchaseOrder => {'id': 42, 'project_id': 15},
  };
}

Future<Isar> _openPhotoQueueIsar(Directory directory) async {
  final nativeLibrary = switch (Platform.operatingSystem) {
    'windows' => 'windows/isar.dll',
    'linux' => 'linux/libisar.so',
    'macos' => 'macos/libisar.dylib',
    _ => null,
  };
  if (nativeLibrary != null) {
    final config = File('.dart_tool/package_config.json').absolute;
    final json =
        jsonDecode(await config.readAsString()) as Map<String, dynamic>;
    final packages = json['packages'] as List<dynamic>;
    final plugin = packages.cast<Map<String, dynamic>>().firstWhere(
      (entry) => entry['name'] == 'isar_flutter_libs',
    );
    final pluginDirectory = Directory.fromUri(
      config.uri.resolve(plugin['rootUri'] as String),
    );
    final library = pluginDirectory.uri.resolve(nativeLibrary);
    await Isar.initializeIsarCore(
      libraries: {Abi.current(): library.toFilePath()},
    );
  }
  return Isar.open(
    [QueuedSyncOperationSchema, CachedEntitySchema],
    directory: directory.path,
    name: 'queue-restart',
  );
}

Dio _dio(_QueueHttpAdapter adapter) {
  return Dio(
    BaseOptions(
      baseUrl: 'https://api.prohelper.test',
      headers: const <String, dynamic>{'Content-Type': 'application/json'},
    ),
  )..httpClientAdapter = adapter;
}

class _QueueAwareHarness extends SyncQueueAwareRepository {
  const _QueueAwareHarness(super.syncQueueServiceFuture);

  Future<void> submitWithNetworkError(
    SyncQueueDraft draft, {
    DioExceptionType type = DioExceptionType.connectionError,
  }) {
    return executeOrQueue(
      request: () async {
        throw DioException(
          requestOptions: RequestOptions(path: draft.endpoint),
          type: type,
        );
      },
      draft: draft,
      businessMessage: 'Не удалось отправить.',
    );
  }

  Future<Never> queueAfterFailure(SyncQueueDraft draft, DioException error) {
    return queueAndThrow(draft, cause: error);
  }
}

class _MemorySyncQueueStore implements SyncQueueStore {
  final _operations = <int, QueuedSyncOperation>{};
  void Function(QueuedSyncOperation)? onPut;
  var _nextId = 1;

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    if (operation.id == Isar.autoIncrement) {
      operation.id = _nextId++;
    }
    _operations[operation.id] = operation;
    onPut?.call(operation);

    return operation;
  }

  @override
  Future<List<QueuedSyncOperation>> all() async {
    final operations = _operations.values.toList();
    operations.sort((left, right) => left.id.compareTo(right.id));

    return operations;
  }

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) async {
    final operations = await all();

    return operations.where((operation) {
      if (operation.status != SyncOperationStatuses.queued) {
        return false;
      }

      final nextAttemptAt = operation.nextAttemptAt;
      return nextAttemptAt == null || !nextAttemptAt.isAfter(now);
    }).toList();
  }

  @override
  Future<QueuedSyncOperation?> get(int id) async => _operations[id];

  @override
  Future<void> delete(int id) async {
    _operations.remove(id);
  }
}

class _MemoryFileKeyStore implements SecureFileKeyStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _QueueHttpAdapter implements HttpClientAdapter {
  final responses = Queue<_AdapterResponse>();
  final requests = <RequestOptions>[];
  Completer<void>? requestStarted;
  Completer<void>? responseGate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      await requestStream.drain<void>();
    }
    final started = requestStarted;
    if (started != null && !started.isCompleted) started.complete();
    await responseGate?.future;
    final response = responses.removeFirst();
    if (response.errorType != null) {
      throw DioException(requestOptions: options, type: response.errorType!);
    }

    final body =
        response.commandAccepted && options.path == '/site-requests'
            ? jsonEncode({
              'success': true,
              'data': {
                'id': 101,
                'project_id': (options.data as Map)['project_id'],
                'status': 'draft',
              },
            })
            : response.body;
    return ResponseBody.fromString(
      body,
      response.statusCode,
      headers: <String, List<String>>{
        Headers.contentTypeHeader: <String>['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _AdapterResponse {
  const _AdapterResponse({
    required this.statusCode,
    required this.body,
    this.errorType,
  }) : commandAccepted = false;

  const _AdapterResponse.commandAccepted({this.statusCode = 200})
    : body = '{"ok":true}',
      errorType = null,
      commandAccepted = true;

  factory _AdapterResponse.networkError() {
    return const _AdapterResponse(
      statusCode: 0,
      body: '',
      errorType: DioExceptionType.connectionError,
    );
  }

  final int statusCode;
  final String body;
  final DioExceptionType? errorType;
  final bool commandAccepted;
}
