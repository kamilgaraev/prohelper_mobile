import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/storage/encrypted_local_file_cache.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_service.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_store.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_model.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_offline_store.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_repository.dart';

import '../../../helpers/memory_entity_snapshot_store.dart';

void main() {
  test(
    'сохранённые страницы учитывают все фильтры, даты и область доступа',
    () async {
      final fixture = await _Fixture.create();
      final repository = fixture.openRepository();
      Future<IncomingControlPage> page({
        int projectId = 15,
        int number = 1,
        String status = 'pending',
        String search = 'партия-5',
        String source = 'warehouse_receipt',
        String from = '2026-12-01',
        String to = '2026-12-20',
        IncomingControlRepository? reopened,
      }) => (reopened ?? repository).fetchPage(
        projectId: projectId,
        page: number,
        status: status,
        search: search,
        sourceType: source,
        dateFrom: from,
        dateTo: to,
      );

      expect((await page()).cachedAt, isNull);
      expect((await page(number: 2)).items.single.id, 102);
      final manifests = await fixture.snapshots.getList(
        'incoming_control_list',
        15,
      );
      expect(manifests, hasLength(2));
      for (final entity in manifests) {
        expect(entity.payloadJson, isNot(contains('Партия 5')));
        expect(entity.payloadJson, isNot(contains('личный комментарий')));
        expect(entity.remoteId, isNot(contains('партия-5')));
      }
      fixture.offline = true;
      final restored = await page(
        reopened: fixture.openRepository(),
        search: ' партия-5 ',
      );
      expect(restored.items.single.id, 101);
      expect(restored.items.single.materialName, 'Партия 5');
      expect(restored.items.single.data, isNot(contains('comment')));
      expect(restored.lastPage, 2);
      expect(restored.cachedAt, isNotNull);
      expect((await page(number: 2)).items.single.id, 102);

      for (final different in [
        () => page(projectId: 16),
        () => page(number: 3),
        () => page(status: 'accepted'),
        () => page(search: 'другая партия'),
        () => page(source: 'purchase_receipt'),
        () => page(from: '2026-12-02'),
        () => page(to: '2026-12-22'),
      ]) {
        await expectLater(different(), throwsA(isA<ApiException>()));
      }
      fixture.scope = '7:4:new-session';
      await expectLater(page(), throwsA(isA<ApiException>()));
      fixture.scope = '7:8:new-org';
      fixture.owner = const EntitySnapshotOwner(userId: 7, orgId: 8);
      await expectLater(page(), throwsA(isA<ApiException>()));
    },
  );

  test(
    'отказ в доступе удаляет снимки проекта и новое подтверждение восстанавливает кеш',
    () async {
      final fixture = await _Fixture.create();
      final repository = fixture.openRepository();
      await repository.fetchPage(projectId: 15);
      await repository.fetchPage(projectId: 15, page: 2);
      await repository.fetchPage(projectId: 16);
      fixture.status = 403;
      await expectLater(
        repository.fetchPage(projectId: 15),
        throwsA(isA<ApiException>()),
      );
      fixture.status = null;
      fixture.offline = true;
      await expectLater(
        repository.fetchPage(projectId: 15, page: 2),
        throwsA(isA<ApiException>()),
      );
      expect((await repository.fetchPage(projectId: 16)).cachedAt, isNotNull);
      fixture.offline = false;
      await repository.fetchPage(projectId: 15);
      fixture.offline = true;
      expect((await repository.fetchPage(projectId: 15)).cachedAt, isNotNull);
      await expectLater(
        repository.fetchPage(projectId: 15, page: 2),
        throwsA(isA<ApiException>()),
      );
    },
  );

  test('поздний ответ старого сеанса не перезаписывает новый снимок', () async {
    final fixture = await _Fixture.create();
    final repository = fixture.openRepository();
    fixture.suspend = true;
    final stale = repository.fetchPage(projectId: 15);
    final rejected = expectLater(
      stale,
      throwsA(isA<SnapshotOwnerChangedException>()),
    );
    await fixture.started.future;
    fixture.scope = '7:4:new';
    fixture.suspend = false;
    fixture.itemId = 300;
    expect((await repository.fetchPage(projectId: 15)).items.single.id, 301);
    fixture.itemId = 700;
    fixture.resume.complete();
    await rejected;
    fixture.offline = true;
    expect((await repository.fetchPage(projectId: 15)).items.single.id, 301);
  });

  test(
    'ответ до отказа в доступе не возвращает старую страницу после обновления',
    () async {
      final fixture = await _Fixture.create();
      final repository = fixture.openRepository();
      fixture.suspend = true;
      final stale = repository.fetchPage(projectId: 15, page: 2);
      final rejected = expectLater(
        stale,
        throwsA(
          isA<ApiException>().having(
            (error) => error.statusCode,
            'status',
            403,
          ),
        ),
      );
      await fixture.started.future;
      fixture.suspend = false;
      fixture.status = 403;
      await expectLater(
        repository.fetchPage(projectId: 15),
        throwsA(isA<ApiException>()),
      );
      fixture.status = null;
      await repository.fetchPage(projectId: 15);
      fixture.resume.complete();
      await rejected;
      fixture.offline = true;
      expect((await repository.fetchPage(projectId: 15)).cachedAt, isNotNull);
      await expectLater(
        repository.fetchPage(projectId: 15, page: 2),
        throwsA(isA<ApiException>()),
      );
    },
  );
}

class _Fixture {
  _Fixture(this.directory);

  final Directory directory;
  final keys = _Keys();
  String scope = '7:4:old';
  EntitySnapshotOwner owner = const EntitySnapshotOwner(userId: 7, orgId: 4);
  late final snapshots = EntitySnapshotService(
    store: MemoryEntitySnapshotStore(),
    resolveOwner: () => owner,
  );
  bool offline = false;
  int? status;
  bool suspend = false;
  int itemId = 100;
  final started = Completer<void>();
  final resume = Completer<void>();

  static Future<_Fixture> create() async {
    final directory = await Directory.systemTemp.createTemp(
      'most-incoming-list-',
    );
    addTearDown(() => directory.delete(recursive: true));
    return _Fixture(directory);
  }

  IncomingControlRepository openRepository() {
    final dio = Dio(BaseOptions(baseUrl: 'https://mobile-api.test'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (suspend) {
            started.complete();
            await resume.future;
          }
          final responseStatus = status;
          if (offline || responseStatus != null) {
            handler.reject(
              DioException(
                requestOptions: options,
                type:
                    offline
                        ? DioExceptionType.connectionError
                        : DioExceptionType.badResponse,
                response:
                    responseStatus == null
                        ? null
                        : Response(
                          requestOptions: options,
                          statusCode: responseStatus,
                        ),
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              data: {
                'data': [
                  {
                    'id': itemId + (options.queryParameters['page'] as int),
                    'project_id': options.queryParameters['project_id'],
                    'version': 2,
                    'material': {'name': 'Партия 5'},
                    'comment': 'личный комментарий',
                  },
                ],
                'meta': {'last_page': 2},
              },
            ),
          );
        },
      ),
    );
    return IncomingControlRepository(
      dio,
      offlineStore: IncomingControlOfflineStore(
        snapshots: () async => snapshots,
        files: EncryptedLocalFileCache(
          keyStore: keys,
          directoryProvider: () async => directory,
        ),
        currentScope: () => scope,
      ),
    );
  }
}

class _Keys implements SecureFileKeyStore {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}
