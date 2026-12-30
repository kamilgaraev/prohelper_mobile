import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/storage/cached_entity.dart';
import 'package:prohelpers_mobile/core/sync/isar_sync_queue_store.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/site_request_creation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';

const _scope = '6:10:session-a';
const _title = 'Материалы на фундамент';

void main() {
  test(
    'keeps the original operation and persists a cold creation receipt',
    () async {
      await _initializeIsarCore();
      final directory = await Directory.systemTemp.createTemp(
        'site-request-outbox-',
      );
      Future<Isar> open() => Isar.open(
        [QueuedSyncOperationSchema, CachedEntitySchema],
        directory: directory.path,
        name: 'site-request-outbox-test',
      );

      var isar = await open();
      addTearDown(() async {
        if (isar.isOpen) await isar.close(deleteFromDisk: true);
        final lockFile = File(
          '${directory.path}/site-request-outbox-test.isar-lck',
        );
        if (await lockFile.exists()) await lockFile.delete();
        await directory.delete();
      });

      var now = DateTime(2026, 9, 27, 12);
      String? scope = _scope;
      final requests = <RequestOptions>[];
      final savedAtFirstSend = <QueuedSyncOperation>[];
      Map<String, Object?>? response;
      var switchOrganizationAfterSend = false;
      final dio = Dio(BaseOptions(baseUrl: 'https://mobile-api.test'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            requests.add(options);
            if (requests.length == 1) {
              savedAtFirstSend.addAll(await IsarSyncQueueStore(isar).all());
            }
            if (response == null) {
              if (switchOrganizationAfterSend) scope = '6:11:session-new';
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.connectionError,
                ),
              );
            } else {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 201,
                  data: response,
                ),
              );
            }
          },
        ),
      );

      SyncQueueService queue() => SyncQueueService(
        store: IsarSyncQueueStore(isar),
        dio: dio,
        now: () => now,
        currentScope: () => scope,
      );

      await expectLater(
        SiteRequestsRepository(
          dio,
          syncQueueServiceFuture: Future.value(queue()),
          currentAttachmentScope: () => scope,
        ).createSiteRequest({
          'project_id': 15,
          'title': _title,
          'request_type': 'material_request',
          'material_name': 'Бетон М300',
          'material_quantity': 12,
          'material_unit': 'м3',
        }),
        throwsA(isA<SyncQueuedException>()),
      );

      final initial = (await queue().forCurrentOwner()).single;
      final id = initial.id;
      final key = initial.payload['idempotency_key'];
      expect(savedAtFirstSend.single.id, id);
      expect(savedAtFirstSend.single.payload['queue_scope'], _scope);
      expect(savedAtFirstSend.single.payload['idempotency_key'], key);
      expect(requests.single.headers['Idempotency-Key'], key);

      await isar.close();
      isar = await open();
      expect((await queue().forCurrentOwner()).single.payload['title'], _title);
      scope = '7:10:session-a';
      expect(await queue().forCurrentOwner(), isEmpty);
      scope = '6:11:session-a';
      expect(await queue().forCurrentOwner(), isEmpty);
      scope = _scope;
      now = now.add(const Duration(minutes: 1));
      response = {
        'success': true,
        'data': {
          'primary_request': {'id': 101, 'project_id': 15, 'status': 'draft'},
          'group_id': 47,
        },
      };
      await expectLater(
        SiteRequestsRepository(
          dio,
          syncQueueServiceFuture: Future.value(queue()),
          currentAttachmentScope: () => scope,
        ).createSiteRequest({
          'project_id': 15,
          'title': 'Арматура для фундамента',
          'request_type': 'material_request',
          'material_name': 'Арматура',
          'material_quantity': 10,
          'material_unit': 'шт',
          'idempotency_key': 'next-material-request',
        }),
        throwsA(
          isA<SyncQueuedException>().having(
            (error) => error.message,
            'message',
            SyncQueueMessages.waitingForPredecessor,
          ),
        ),
      );
      expect(requests, hasLength(1));
      final next = (await queue().forCurrentOwner()).singleWhere(
        (operation) => operation.id != id,
      );
      expect(next.endpoint, '/site-requests');
      expect(next.attemptCount, 0);
      final expectedDraft = {
        'project_id': 15,
        'title': 'Арматура для фундамента',
        'request_type': 'material_request',
        'material_name': 'Арматура',
        'material_quantity': 10,
        'material_unit': 'шт',
        'idempotency_key': 'next-material-request',
        'queue_scope': _scope,
      };
      for (final entry in expectedDraft.entries) {
        expect(next.payload, containsPair(entry.key, entry.value));
      }
      await queue().delete(next.id);

      expect((await queue().retryDueOperations()).successCount, 1);
      expect(requests.last.headers['Idempotency-Key'], key);
      expect(requests.last.data, containsPair('idempotency_key', key));
      expect(requests.last.data, isNot(contains('queue_scope')));
      expect(await queue().all(), isEmpty);

      await isar.close();
      isar = await open();
      expect((await queue().retryDueOperations()).successCount, 0);
      expect(requests, hasLength(2));
      final saved = (await isar.cachedEntities.where().findAll()).single;
      expect(saved.remoteId, '$id');
      expect(saved.projectId, 15);
      expect(saved.userId, 6);
      expect(saved.orgId, 10);
      expect(saved.payloadJson, contains('101'));
      expect(saved.payloadJson, isNot(contains(_title)));
      expect(saved.payloadJson, isNot(contains(key)));

      final active = siteRequestOutboxScope(_scope, 15)!;
      final receipt =
          (await queue().siteRequestCreationReceipts(active)).single;
      expect(
        (receipt.operationId, receipt.serverId, receipt.serverStatus),
        (id, 101, 'draft'),
      );
      expect(
        await queue().siteRequestCreationReceipts(
          siteRequestOutboxScope(_scope, 16)!,
        ),
        isEmpty,
      );
      scope = '7:10:session-a';
      expect(
        await queue().siteRequestCreationReceipts(
          siteRequestOutboxScope(scope, 15)!,
        ),
        isEmpty,
      );
      scope = '6:11:session-a';
      expect(
        await queue().siteRequestCreationReceipts(
          siteRequestOutboxScope(scope, 15)!,
        ),
        isEmpty,
      );
      scope = '6:10:session-b';
      expect(
        await queue().siteRequestCreationReceipts(
          siteRequestOutboxScope(scope, 15)!,
        ),
        isEmpty,
      );
      scope = _scope;
      final invalid = await queue().enqueue(
        SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'create_site_request',
          method: 'POST',
          endpoint: '/site-requests',
          payload: {
            ...initial.payload,
            'idempotency_key': 'test-second-create',
          },
        ),
      );
      response = {
        'success': true,
        'data': {'id': 0, 'project_id': 15, 'status': 'draft'},
      };
      final unconfirmed = await queue().retryDueOperations();
      expect(unconfirmed.blockedCount, 1);
      expect(unconfirmed.successCount, 0);
      expect(
        (await queue().get(invalid.id))!.status,
        SyncOperationStatuses.conflict,
      );
      expect(await queue().siteRequestCreationReceipts(active), hasLength(1));

      await isar.close();
      isar = await open();
      expect((await queue().retryQueuedOperations()).successCount, 0);
      expect(requests, hasLength(3));
      now = now.add(SiteRequestCreationReceipt.retention);
      expect(await queue().siteRequestCreationReceipts(active), isEmpty);
      expect(await isar.cachedEntities.where().count(), 0);
      expect(
        await queue().discardForCurrentOwner(
          invalid.id,
          siteRequestScope: active,
        ),
        isTrue,
      );
      expect(await queue().all(), isEmpty);

      await queue().enqueue(
        SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'create_site_request',
          method: 'POST',
          endpoint: '/site-requests',
          payload: {
            ...initial.payload,
            'idempotency_key': 'test-acknowledged-create',
          },
        ),
      );
      response = {
        'data': {'id': 102, 'project_id': 15, 'status': 'draft'},
      };
      expect((await queue().retryDueOperations()).successCount, 1);
      expect(await queue().siteRequestCreationReceipts(active), hasLength(1));

      response = {
        'data': {
          'id': 103,
          'project_id': 15,
          'title': _title,
          'status': 'draft',
          'priority': 'medium',
          'request_type': 'material_request',
        },
      };
      final direct = await SiteRequestsRepository(
        dio,
        syncQueueServiceFuture: Future.value(queue()),
        currentAttachmentScope: () => scope,
      ).createSiteRequest({
        'project_id': 15,
        'title': _title,
        'request_type': 'material_request',
      });
      expect(direct.serverId, 103);
      expect(await queue().forCurrentOwner(), isEmpty);
      expect(
        (await queue().siteRequestCreationReceipts(
          active,
        )).map((receipt) => receipt.serverId),
        unorderedEquals([102, 103]),
      );

      response = null;
      switchOrganizationAfterSend = true;
      await expectLater(
        SiteRequestsRepository(
          dio,
          syncQueueServiceFuture: Future.value(queue()),
          currentAttachmentScope: () => scope,
        ).createSiteRequest({'project_id': 15, 'title': _title}),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            SyncQueueMessages.permissionDenied,
          ),
        ),
      );
      expect(await queue().forCurrentOwner(), isEmpty);
      expect(await queue().siteRequestCreationReceipts(active), isEmpty);
      await queue().clearScope(_scope);
      expect(await queue().all(), isEmpty);
      expect(await isar.cachedEntities.where().count(), 0);
    },
  );
  test(
    'validates creation acknowledgement without assuming workflow status',
    () {
      ({int id, String? status})? parse(
        Object payload, {
        int statusCode = 201,
      }) => confirmedSiteRequestCreation(
        statusCode,
        payload,
        expectedProjectId: 15,
        expectedScope: siteRequestOutboxScope(_scope, 15),
      );
      expect(parse({'id': 458, 'project_id': 15}), (id: 458, status: null));
      expect(parse({'id': 458, 'project_id': 15, 'user_id': 7}), isNull);
      expect(
        parse({'id': 458, 'project_id': 15, 'organization_id': 11}),
        isNull,
      );
      expect(
        parse({
          'success': false,
          'data': {'id': 458, 'project_id': 15},
        }),
        isNull,
      );
      expect(parse({'id': 458, 'project_id': 16}), isNull);
      expect(parse({'id': 458}), isNull);
      expect(
        parse({'id': 458, 'project_id': 15, 'primary_request': null}),
        isNull,
      );
      expect(parse({'id': 458, 'project_id': 15}, statusCode: 302), isNull);
      expect(parse({'id': -4, 'project_id': 15}), isNull);
    },
  );
}

Future<void> _initializeIsarCore() async {
  final packageConfigFile = File('.dart_tool/package_config.json');
  final packageConfig =
      jsonDecode(await packageConfigFile.readAsString())
          as Map<String, dynamic>;
  final packages = packageConfig['packages'] as List<dynamic>;
  final package = packages.cast<Map<String, dynamic>>().firstWhere(
    (entry) => entry['name'] == 'isar_flutter_libs',
  );
  final packageDirectory = Directory.fromUri(
    packageConfigFile.absolute.uri.resolve(package['rootUri'] as String),
  );
  final libraryPath = switch (Platform.operatingSystem) {
    'windows' => '${packageDirectory.path}/windows/isar.dll',
    'linux' => '${packageDirectory.path}/linux/libisar.so',
    'macos' => '${packageDirectory.path}/macos/libisar.dylib',
    _ => throw UnsupportedError(Platform.operatingSystem),
  };
  await Isar.initializeIsarCore(libraries: {Abi.current(): libraryPath});
}
