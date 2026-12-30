import 'dart:convert';
import 'package:dio/dio.dart';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/storage/encrypted_local_file_cache.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_model.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_repository.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_upload.dart';
import 'package:prohelpers_mobile/features/procurement/data/procurement_model.dart';
import 'package:prohelpers_mobile/features/procurement/data/procurement_repository.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_repository.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_summary_model.dart';
import '../../procurement/procurement_test_data.dart';

const _row = {
  'id': 11,
  'project_id': 4,
  'version': 2,
  'status': 'pending',
  'material': {'id': 1, 'name': 'Гвозди'},
  'presented_quantity': '1000.000',
  'accepted_quantity': '900.000',
  'pending_quantity': '100.000',
};

void main() {
  for (final mismatch in [null, 'id', 'content_hash']) {
    test(
      'фото входного контроля восстанавливается после потери ответа ($mismatch)',
      () async {
        const owner = '7:4:session';
        const key = 'incoming-photo-replay-1';
        const bytes = [0, 1, 200, 255];
        final expectedId = sha256.convert(utf8.encode('7:$key')).toString();
        final expectedHash = sha256.convert(bytes).toString();
        final directory = await Directory.systemTemp.createTemp(
          'most-incoming-photo-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final photo = await File(
          '${directory.path}/photo.jpg',
        ).writeAsBytes(bytes);
        final store = _Store();
        final keys = _PhotoKeys();
        final requests =
            <
              ({
                String key,
                String filename,
                List<int> bytes,
                Map<String, String> fields,
              })
            >[];
        final stored = <String, Map<String, Object>>{};
        var version = 2;
        final dio = _dio((options, handler) async {
          expect(
            options.path,
            '${IncomingControlRepository.endpoint}/11/attachments',
          );
          final form = options.data as FormData;
          final upload = form.files.single;
          expect(upload.key, 'file');
          final contents =
              await upload.value.finalize().expand((part) => part).toList();
          final wireKey = options.headers['Idempotency-Key'] as String;
          final fields = Map<String, String>.fromEntries(form.fields);
          expect(fields['idempotency_key'], wireKey);
          requests.add((
            key: wireKey,
            filename: upload.value.filename!,
            bytes: contents,
            fields: fields,
          ));
          final hash = sha256.convert(contents).toString();
          final saved = stored[wireKey];
          if (saved == null) {
            stored[wireKey] = {'id': expectedId, 'content_hash': hash};
            version++;
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.receiveTimeout,
              ),
            );
          } else if (saved['content_hash'] != hash) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response(
                  requestOptions: options,
                  statusCode: 409,
                  data: {'message': 'Фото для этой операции уже сохранено.'},
                ),
              ),
            );
          } else {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'success': true,
                  'data': {
                    ..._row,
                    'version': version,
                    'attachments': [
                      {...saved, if (mismatch != null) mismatch: 'other'},
                    ],
                  },
                },
              ),
            );
          }
        });
        SyncQueueService openQueue() {
          final files = EncryptedLocalFileCache(
            keyStore: keys,
            directoryProvider: () async => directory,
            temporaryDirectoryProvider: () async => directory,
          );
          return SyncQueueService(
            store: store,
            dio: dio,
            currentScope: () => owner,
            stageQueuedAttachment:
                (attachment, scope, context) => files.stageQueuedAttachment(
                  ownerIdentity: scope,
                  context: context,
                  sourcePath: attachment.path,
                ),
            materializeAttachment:
                (attachment, scope) => files.materialize(
                  ownerIdentity: scope,
                  encryptedPath: attachment.path,
                  context: attachment.context!,
                  fileName: attachment.filename,
                ),
            deleteMaterializedAttachment: files.deleteStagedUpload,
            deleteQueuedAttachment:
                (attachment) => files.deleteStagedUpload(attachment.path),
          );
        }

        Future<void> attach(SyncQueueService service) =>
            IncomingControlRepository(
              dio,
              syncQueueServiceFuture: Future.value(service),
              currentAttachmentScope: () => owner,
            ).attach(
              IncomingControlModel.fromJson(_row),
              photo.path,
              idempotencyKey: key,
            );

        await expectLater(
          attach(openQueue()),
          throwsA(isA<SyncQueuedException>()),
        );
        final queued = (await store.all()).single;
        expect(queued.attachments.single.encrypted, isTrue);
        expect(stored[key], {'id': expectedId, 'content_hash': expectedHash});
        expect(requests.single.fields, containsPair('project_id', '4'));
        expect(
          requests.single.fields,
          containsPair('kind', 'inspection_photo'),
        );
        await photo.delete();
        expect(await photo.exists(), isFalse);

        final restarted = openQueue();
        await restarted.retryQueuedOperations();
        expect(requests, hasLength(2));
        expect(requests.map((request) => request.key), [key, key]);
        expect(requests.map((request) => request.filename), [
          'photo.jpg',
          'photo.jpg',
        ]);
        expect(requests.map((request) => request.bytes), [bytes, bytes]);
        expect(requests.last.fields, requests.first.fields);
        expect(version, 3);

        if (mismatch != null) {
          expect(
            (await store.all()).single.status,
            SyncOperationStatuses.conflict,
          );
          expect(await File(queued.attachments.single.path).exists(), isTrue);
          return;
        }
        expect(await store.all(), isEmpty);
        expect(await File(queued.attachments.single.path).exists(), isFalse);

        await photo.writeAsBytes([9, 8, 7]);
        await expectLater(
          attach(restarted),
          throwsA(
            isA<SyncQueuedException>().having(
              (error) => error.requiresReview,
              'requiresReview',
              isTrue,
            ),
          ),
        );
        expect(requests, hasLength(3));
        expect(requests.last.key, key);
        expect(requests.last.bytes, [9, 8, 7]);
        expect(
          (await store.all()).single.status,
          SyncOperationStatuses.conflict,
        );
        expect(stored[key], {'id': expectedId, 'content_hash': expectedHash});
        expect(version, 3);
      },
    );
  }

  for (final moduleActive in [false, true]) {
    test(
      'приёмка без обязательного контроля не требует QC view, module_active=$moduleActive',
      () async {
        final requests = <String>[];
        final dio = _dio((options, handler) {
          requests.add(options.path);
          handler.resolve(
            Response(
              requestOptions: options,
              data: {
                'success': true,
                'data': {
                  'required': false,
                  'module_active': moduleActive,
                  'ready': false,
                  'policy': {'enabled': false},
                  'issues': [],
                },
              },
            ),
          );
        });
        final references = await IncomingControlRepository(
          dio,
        ).fetchReceivingReferences(4);
        expect(references.enabled, false);
        expect(requests, ['${IncomingControlRepository.endpoint}/readiness']);
      },
    );
  }
  test(
    'обязательный неготовый контроль блокирует обычную приёмку явной причиной',
    () async {
      final dio = _dio(
        (options, handler) => handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'success': true,
              'data': {
                'required': true,
                'module_active': false,
                'ready': false,
                'issues': ['Подключите контроль качества на объекте.'],
              },
            },
          ),
        ),
      );
      await expectLater(
        IncomingControlRepository(dio).fetchReceivingReferences(4),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'Подключите контроль качества на объекте.',
          ),
        ),
      );
    },
  );
  for (final type in [
    DioExceptionType.badResponse,
    DioExceptionType.connectionError,
  ]) {
    test(
      'ошибка readiness $type не превращается в отключённый контроль',
      () async {
        final dio = _dio(
          (options, handler) => handler.reject(
            DioException(
              requestOptions: options,
              type: type,
              response:
                  type == DioExceptionType.badResponse
                      ? Response(
                        requestOptions: options,
                        statusCode: 403,
                        data: {'message': 'Нет доступа.'},
                      )
                      : null,
            ),
          ),
        );
        await expectLater(
          IncomingControlRepository(dio).fetchReceivingReferences(4),
          throwsA(isA<ApiException>()),
        );
      },
    );
  }
  Future<void> replayPassport({required bool confirmed}) async {
    final directory = await Directory.systemTemp.createTemp(
      'most-incoming-test-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = await File(
      '${directory.path}/passport.pdf',
    ).writeAsString('passport-test');
    final hash = sha256.convert(await file.readAsBytes()).toString();
    final upload = IncomingControlUpload(
      path: file.path,
      kind: 'quality_document',
      metadata: const {
        'document_number': '12',
        'document_date': '2026-11-03',
        'issuer': 'Завод',
        'coverage_batch_number': 'П-1',
      },
    );
    final store = _Store();
    var fail = true;
    final requests = <RequestOptions>[];
    final dio = _dio((options, handler) {
      requests.add(options);
      if (fail) {
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.receiveTimeout,
          ),
        );
      } else {
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 201,
            data: {
              'success': true,
              'data': {
                ..._row,
                'version': 1,
                if (confirmed)
                  'attachments': [
                    {
                      'id': '5db2ada6-133f-44f4-8e92-d2b79d6783e7',
                      'kind': 'quality_document',
                      'name': 'passport.pdf',
                      'content_hash': hash,
                      'url':
                          '/api/v1/mobile/quality-control/incoming-controls/11/attachments/5db2ada6-133f-44f4-8e92-d2b79d6783e7',
                    },
                  ],
              },
            },
          ),
        );
      }
    });
    final service = SyncQueueService(store: store, dio: dio);
    final repository = IncomingControlRepository(
      dio,
      syncQueueServiceFuture: Future.value(service),
    );
    await expectLater(
      repository.create(
        {
          'project_id': 4,
          'material_id': 1,
          'source_type': 'direct',
          'complete': true,
          'document_quantity': 1000,
          'presented_quantity': 1000,
          'accepted_quantity': 900,
          'pending_quantity': 100,
          'quality_document_versions': [
            {'document_id': 5, 'version_id': 6, 'coverage_confirmed': true},
          ],
          'permitted_work_type_ids': [7],
        },
        idempotencyKey: 'passport-one',
        files: [upload],
      ),
      throwsA(isA<SyncQueuedException>()),
    );
    final queued = (await store.all()).single;
    expect(queued.attachments.single.field, 'files[0][file]');
    expect(queued.payload['files[0][kind]'], 'quality_document');
    expect(queued.payload['files[0][coverage_batch_number]'], 'П-1');
    expect(queued.payload['quality_document_versions[0][version_id]'], '6');
    expect(queued.payload['permitted_work_type_ids[0]'], '7');
    expect(queued.payload['complete'], '1');
    fail = false;
    final result = await service.retryQueuedOperations();
    expect(requests, hasLength(2));
    final replay = requests.last.data as FormData;
    expect(replay.files.single.key, 'files[0][file]');
    final first = requests.first.data as FormData;
    final fields = Map.fromEntries(replay.fields);
    expect(fields, Map.fromEntries(first.fields));
    expect(fields, hasLength(replay.fields.length));
    expect(fields, containsPair('presented_quantity', '1000'));
    expect(fields, containsPair('accepted_quantity', '900'));
    expect(fields, containsPair('pending_quantity', '100'));
    expect(
      fields,
      containsPair('quality_document_versions[0][version_id]', '6'),
    );
    expect(fields, isNot(contains('quality_document_versions')));
    expect(fields, isNot(contains('files')));
    expect(requests.last.headers['Idempotency-Key'], 'passport-one');
    if (confirmed) {
      expect(result.successCount, 1);
      expect(await store.all(), isEmpty);
    } else {
      expect(result.blockedCount, 1);
      final retained = (await store.all()).single;
      expect(retained.id, queued.id);
      expect(retained.status, SyncOperationStatuses.conflict);
      expect(retained.payload['idempotency_key'], 'passport-one');
      expect(retained.attachments.single.path, file.path);
      expect(await file.exists(), isTrue);
    }
  }

  test(
    'новый паспорт и количества переживают неизвестный исход без JSON/bracket коллизии',
    () => replayPassport(confirmed: true),
  );
  test(
    'повтор создания ВК без подтверждения паспорта сохраняет операцию для сверки',
    () => replayPassport(confirmed: false),
  );

  test(
    'приёмка заказа передаёт новый паспорт и принятое количество одной операцией',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'most-incoming-po-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = await File(
        '${directory.path}/passport.pdf',
      ).writeAsString('passport-test');
      late RequestOptions request;
      final dio = _dio((options, handler) {
        request = options;
        handler.resolve(
          Response(
            requestOptions: options,
            data: {'success': true, 'data': procurementPurchaseOrderJson()},
          ),
        );
      });
      await ProcurementRepository(dio).receiveMaterials(
        orderId: 61,
        warehouseId: 3,
        projectId: 4,
        receiptDate: '2026-11-03',
        operationKey: 'po-one',
        items: [
          ProcurementReceiveItemPayload(
            itemId: 701,
            quantityReceived: 900,
            price: 5,
            incomingControl: const {
              'presented_quantity': 1000,
              'accepted_quantity': 900,
              'pending_quantity': 100,
            },
            incomingControlFiles: [
              IncomingControlUpload(
                path: file.path,
                kind: 'quality_document',
                metadata: const {
                  'document_number': '12',
                  'document_date': '2026-11-03',
                  'issuer': 'Завод',
                  'coverage_batch_number': 'П-1',
                },
              ),
            ],
          ),
        ],
      );
      final form = request.data as FormData;
      final fields = Map.fromEntries(form.fields);
      expect(fields.containsKey('items'), isFalse);
      expect(fields['items[0][quantity_received]'], '900.0');
      expect(fields['items[0][incoming_control][presented_quantity]'], '1000');
      expect(
        fields['items[0][incoming_control][files][0][kind]'],
        'quality_document',
      );
      expect(
        form.files.single.key,
        'items[0][incoming_control][files][0][file]',
      );
      expect(request.headers['Idempotency-Key'], 'po-one');
    },
  );
  test(
    'журнал читает MobileResponse и сохраняет серверную пагинацию',
    () async {
      late RequestOptions request;
      final dio = _dio((options, handler) {
        request = options;
        handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'success': true,
              'data': [_row],
              'meta': {'current_page': 2, 'last_page': 3},
            },
          ),
        );
      });
      final result = await IncomingControlRepository(dio).fetchPage(
        projectId: 4,
        page: 2,
        status: 'pending',
        search: ' гвозди ',
        sourceType: 'direct',
        dateFrom: '2026-11-01',
      );
      expect(result.items.single.materialName, 'Гвозди');
      expect(result.items.single.quantity('accepted_quantity'), 900);
      expect(result.lastPage, 3);
      expect(request.queryParameters, containsPair('search', 'гвозди'));
      expect(request.queryParameters, containsPair('project_id', 4));
      expect(request.queryParameters, containsPair('page', 2));
      expect(request.queryParameters, containsPair('date_from', '2026-11-01'));
    },
  );

  test(
    'неизвестный исход решения повторяется тем же ключом и expected_version',
    () async {
      final store = _Store();
      var fail = true;
      final requests = <RequestOptions>[];
      final dio = _dio((options, handler) {
        requests.add(options);
        if (fail) {
          handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.receiveTimeout,
            ),
          );
        } else {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': true, 'data': _row},
            ),
          );
        }
      });
      final service = SyncQueueService(store: store, dio: dio);
      final repository = IncomingControlRepository(
        dio,
        syncQueueServiceFuture: Future.value(service),
      );
      await expectLater(
        repository.decide(IncomingControlModel.fromJson(_row), {
          'accepted_quantity': 900,
          'pending_quantity': 100,
        }, idempotencyKey: 'one-operation'),
        throwsA(isA<SyncQueuedException>()),
      );
      final queued = (await store.all()).single;
      expect(queued.status, SyncOperationStatuses.queued);
      expect(queued.payload['project_id'], 4);
      expect(queued.payload['expected_version'], 2);
      fail = false;
      final replay = await service.retryQueuedOperations();
      expect(replay, isNotNull);
      expect(await store.all(), isEmpty);
      expect(
        requests.map((request) => request.headers['Idempotency-Key']),
        everyElement('one-operation'),
      );
      expect((requests.last.data as Map)['expected_version'], 2);
    },
  );

  test(
    '403 не попадает в очередь и не превращается в локальный допуск',
    () async {
      final store = _Store();
      final dio = _dio(
        (options, handler) => handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: options,
              statusCode: 403,
              data: {'message': 'Нет полномочий.'},
            ),
          ),
        ),
      );
      final repository = IncomingControlRepository(
        dio,
        syncQueueServiceFuture: Future.value(
          SyncQueueService(store: store, dio: dio),
        ),
      );
      await expectLater(
        repository.create({
          'project_id': 4,
        }, idempotencyKey: 'denied-operation'),
        throwsA(
          isA<ApiException>().having(
            (error) => error.statusCode,
            'statusCode',
            403,
          ),
        ),
      );
      expect(await store.all(), isEmpty);
    },
  );

  group('локальные метаданные складских действий входного контроля', () {
    late _Store store;
    late SyncQueueService service;
    late IncomingControlRepository repository;
    late List<RequestOptions> requests;
    late bool offline;

    setUp(() {
      store = _Store();
      requests = [];
      offline = true;
      final dio = _dio((options, handler) {
        requests.add(options);
        if (offline) {
          handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.receiveTimeout,
            ),
          );
        } else {
          handler.resolve(
            Response(
              requestOptions: options,
              data: {'success': true, 'data': _row},
            ),
          );
        }
      });
      service = SyncQueueService(store: store, dio: dio);
      repository = IncomingControlRepository(
        dio,
        syncQueueServiceFuture: Future.value(service),
      );
    });

    for (final (operation, route) in [
      ('decide', 'decision'),
      ('revise', 'revise'),
      ('return', 'return'),
      ('revoke', 'revoke'),
    ]) {
      test('$operation сохраняет материал и склад только в очереди', () async {
        const key = 'incoming-control-operation';
        final record = IncomingControlModel.fromJson({
          ..._row,
          'material': null,
          'material_id': '13',
          'warehouse_id': 8,
        });
        final request = switch (operation) {
          'decide' => repository.decide(record, {
            'accepted_quantity': 900,
          }, idempotencyKey: key),
          'revise' => repository.revise(record, {
            'reason': 'Причина',
          }, idempotencyKey: key),
          'return' => repository.returnMaterials(
            record,
            quantity: 5,
            reason: ' Причина ',
            idempotencyKey: key,
          ),
          _ => repository.revoke(
            record,
            reason: ' Причина ',
            idempotencyKey: key,
          ),
        };
        await expectLater(request, throwsA(isA<SyncQueuedException>()));

        final queued = (await store.all()).single;
        expect(queued.operationType, '${operation}_incoming_control');
        expect(queued.payload, containsPair('queue_material_id', 13));
        expect(queued.payload, containsPair('queue_warehouse_id', 8));

        offline = false;
        await service.retryQueuedOperations();

        expect(await store.all(), isEmpty);
        expect(requests, hasLength(2));
        for (final request in requests) {
          expect(
            request.path,
            '${IncomingControlRepository.endpoint}/11/$route',
          );
          expect(request.headers['Idempotency-Key'], key);
          expect(request.data, {
            'project_id': 4,
            'expected_version': 2,
            'idempotency_key': key,
            if (operation == 'decide') 'accepted_quantity': 900,
            if (operation == 'return') 'quantity': 5,
            if (operation != 'decide') 'reason': 'Причина',
          });
        }
      });
    }

    test('берёт материал из связи, если отдельное поле отсутствует', () async {
      await expectLater(
        repository.revoke(
          IncomingControlModel.fromJson(_row),
          reason: 'Причина',
          idempotencyKey: 'legacy-incoming-control',
        ),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      expect(queued.payload, containsPair('queue_material_id', 1));
      expect(queued.payload, isNot(contains('queue_warehouse_id')));
    });

    test('не добавляет недостоверные идентификаторы', () async {
      await expectLater(
        repository.revoke(
          IncomingControlModel.fromJson({
            ..._row,
            'material_id': 0,
            'warehouse_id': 'склад',
          }),
          reason: 'Причина',
          idempotencyKey: 'unknown-warehouse-and-material',
        ),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      expect(queued.payload, isNot(contains('queue_material_id')));
      expect(queued.payload, isNot(contains('queue_warehouse_id')));
    });
  });

  test(
    'смена владельца во время запроса не переносит приёмку в новую очередь',
    () async {
      final store = _Store();
      var scope = '1:4:session';
      final dio = _dio((options, handler) {
        scope = '2:5:session';
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          ),
        );
      });
      final service = SyncQueueService(
        store: store,
        dio: dio,
        currentScope: () => scope,
      );
      final repository = IncomingControlRepository(
        dio,
        syncQueueServiceFuture: Future.value(service),
      );
      await expectLater(
        repository.create({'project_id': 4}, idempotencyKey: 'old-owner'),
        throwsA(isA<ApiException>()),
      );
      expect(await store.all(), isEmpty);
    },
  );

  test(
    'ручной приход отправляет только принятое количество и отдельный контроль',
    () async {
      late RequestOptions request;
      final dio = _dio((options, handler) {
        request = options;
        handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'success': true,
              'data': {'movement_id': 42},
            },
          ),
        );
      });
      await WarehouseRepository(dio).createReceipt(
        const WarehouseReceiptPayload(
          warehouseId: 3,
          materialId: 1,
          projectId: 4,
          quantity: 900,
          price: 5,
          photos: [],
          idempotencyKey: 'receipt-one',
          incomingControl: {
            'presented_quantity': 1000,
            'accepted_quantity': 900,
            'rejected_quantity': 100,
          },
        ),
      );
      final fields = Map.fromEntries((request.data as FormData).fields);
      expect(fields['quantity'], '900.0');
      expect(fields['incoming_control'], contains('"presented_quantity":1000'));
      expect(request.headers['Idempotency-Key'], 'receipt-one');
    },
  );

  test(
    'полный отказ без прихода сохраняет запись контроля без movement_id',
    () async {
      final dio = _dio(
        (options, handler) => handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'success': true,
              'data': {'movement_id': null, 'incoming_control': _row},
            },
          ),
        ),
      );
      await WarehouseRepository(dio).createReceipt(
        const WarehouseReceiptPayload(
          warehouseId: 3,
          materialId: 1,
          projectId: 4,
          quantity: 0,
          price: 5,
          photos: [],
          idempotencyKey: 'rejection-one',
          incomingControl: {
            'presented_quantity': 1000,
            'accepted_quantity': 0,
            'rejected_quantity': 1000,
          },
        ),
      );
    },
  );

  test('недопоставка не становится отклонением качества', () {
    const quantities = IncomingControlQuantities(
      document: 1000,
      presented: 900,
      accepted: 900,
      pending: 0,
      rejected: 0,
    );
    expect(quantities.validationError, isNull);
    expect(quantities.toJson()['rejected_quantity'], 0);
    expect(
      const IncomingControlQuantities(
        document: 1000,
        presented: 1000,
        accepted: 900,
        pending: 0,
        rejected: 50,
      ).validationError,
      isNotNull,
    );
  });
}

Dio _dio(void Function(RequestOptions, RequestInterceptorHandler) onRequest) =>
    Dio(BaseOptions(baseUrl: 'https://mobile-api.test'))
      ..interceptors.add(InterceptorsWrapper(onRequest: onRequest));

class _Store implements SyncQueueStore {
  final _items = <int, QueuedSyncOperation>{};
  int _next = 1;
  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    if (!_items.containsKey(operation.id)) operation.id = _next++;
    _items[operation.id] = operation;
    return operation;
  }

  @override
  Future<List<QueuedSyncOperation>> all() async => _items.values.toList();
  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) async =>
      _items.values
          .where(
            (item) =>
                item.nextAttemptAt == null || !item.nextAttemptAt!.isAfter(now),
          )
          .toList();
  @override
  Future<QueuedSyncOperation?> get(int id) async => _items[id];
  @override
  Future<void> delete(int id) async {
    _items.remove(id);
  }
}

class _PhotoKeys implements SecureFileKeyStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}
