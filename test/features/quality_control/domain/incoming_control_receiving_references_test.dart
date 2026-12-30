import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/storage/cached_entity_codec.dart';
import 'package:prohelpers_mobile/core/storage/encrypted_local_file_cache.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_provider.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_service.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_store.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_repository.dart';
import 'package:prohelpers_mobile/features/quality_control/domain/incoming_control_provider.dart';

import '../../../helpers/memory_entity_snapshot_store.dart';

const _type = 'incoming_control_receiving_references';
const _owner = EntitySnapshotOwner(userId: 7, orgId: 4);
const _projectId = 15;

void main() {
  test(
    'кеш готовности сохраняет дату загрузки, даже если правила старше',
    () async {
      final fixture = await _Fixture.create(required: false);
      final references = await fixture.container.read(fixture.provider.future);
      expect(references.data['cached_at'], fixture.pulledAt.toIso8601String());
      expect(references.canSubmitReceiving, isFalse);
    },
  );

  test(
    'кеш обязательного контроля разрешает подготовить данные к отправке',
    () async {
      final fixture = await _Fixture.create(required: true);
      final references = await fixture.container.read(fixture.provider.future);
      expect(references.enabled, isTrue);
      expect(references.canSubmitReceiving, isTrue);
      expect(references.cachedAt, fixture.pulledAt);
    },
  );

  test('готовность обязательного контроля не подменяется кешем', () async {
    final fixture = await _Fixture.create(required: false);
    fixture.readiness = {
      'required': true,
      'ready': false,
      'issues': ['Настройте входной контроль для объекта.'],
    };
    await expectLater(
      fixture.container.read(fixture.provider.future),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          'Настройте входной контроль для объекта.',
        ),
      ),
    );
    fixture.readiness = null;
    fixture.container.invalidate(fixture.provider);
    await expectLater(
      fixture.container.read(fixture.provider.future),
      throwsA(isA<ApiException>()),
    );
  });

  for (final deniedBy in ['readiness', 'references']) {
    test(
      'HTTP 200 от $deniedBy с правом просмотра отзывает допуск и кеш',
      () async {
        final fixture = await _Fixture.create(required: true);
        fixture.readiness = {
          'required': true,
          'ready': true,
          'permissions': {'view': true, 'create': true},
        };
        fixture.references = {
          'policy': {'enabled': true},
          'permissions': {'view': true, 'create': true},
        };
        fixture.container.invalidate(fixture.provider);
        final online = await fixture.container.read(fixture.provider.future);
        expect(online.canSubmitReceiving, isTrue);
        expect(online.cachedAt, isNull);

        fixture.readiness = null;
        fixture.references = null;
        fixture.container.invalidate(fixture.provider);
        final cached = await fixture.container.read(fixture.provider.future);
        expect(cached.canSubmitReceiving, isTrue);
      expect(cached.cachedAt, allOf(isNotNull, isNot(fixture.pulledAt)));

        fixture.readiness = {
          'required': true,
          'ready': true,
          'permissions': {'view': true, 'create': deniedBy != 'readiness'},
        };
        fixture.references = {
          'policy': {'enabled': true},
          'permissions': {'view': true, 'create': deniedBy != 'references'},
        };
        fixture.container.invalidate(fixture.provider);
        await expectLater(
          fixture.container.read(fixture.provider.future),
          throwsA(
            isA<ApiException>().having(
              (error) => error.message,
              'message',
              contains('прав на создание входного контроля'),
            ),
          ),
        );

        fixture.readiness = null;
        fixture.references = null;
        fixture.container.invalidate(fixture.provider);
        await expectLater(
          fixture.container.read(fixture.provider.future),
          throwsA(isA<ApiException>()),
        );
      },
    );
  }

  test(
    'сохранённое право просмотра не разрешает создание контроля офлайн',
    () async {
      final fixture = await _Fixture.create(
        required: true,
        cachedCanCreate: false,
      );
      await expectLater(
        fixture.container.read(fixture.provider.future),
        throwsA(isA<ApiException>()),
      );
    },
  );

  test(
    'отключённый контроль разрешает обычную приёмку без права создания контроля',
    () async {
      final fixture = await _Fixture.create(required: true);
      fixture.readiness = {
        'required': false,
        'ready': true,
        'permissions': {'view': true, 'create': false},
      };
      fixture.container.invalidate(fixture.provider);
      final references = await fixture.container.read(fixture.provider.future);
      expect(references.enabled, isFalse);
      expect(references.canSubmitReceiving, isTrue);
    },
  );

  test(
    'полный справочник сохраняет разрешённые действия при отзыве создания',
    () async {
      final fixture = await _Fixture.create(required: true);
      fixture.container.listen(fixture.fullProvider, (_, _) {});
      expect(
        (await fixture.container.read(
          fixture.fullProvider.future,
        )).can('create'),
        isTrue,
      );
      fixture.references = {
        'policy': {'enabled': true},
        'permissions': {'view': true, 'create': false, 'inspect': true},
      };
      fixture.container.invalidate(fixture.fullProvider);
      final readonly = await fixture.container.read(
        fixture.fullProvider.future,
      );
      expect(readonly.can('inspect'), isTrue);
      expect(readonly.can('create'), isFalse);

      fixture.references = null;
      fixture.container.invalidate(fixture.fullProvider);
      final cached = await fixture.container.read(fixture.fullProvider.future);
      expect(cached.can('inspect'), isTrue);
      expect(cached.can('create'), isFalse);
      expect(cached.cachedAt, isNotNull);
      fixture.container.invalidate(fixture.provider);
      await expectLater(
        fixture.container.read(fixture.provider.future),
        throwsA(isA<ApiException>()),
      );
    },
  );

  for (final status in [401, 403]) {
    test('HTTP $status исключает повторное использование кеша', () async {
      final fixture = await _Fixture.create(required: true)
        ..responseStatus = status;
      await expectLater(
        fixture.container.read(fixture.provider.future),
        throwsA(
          isA<ApiException>().having(
            (error) => error.statusCode,
            'status',
            status,
          ),
        ),
      );
      fixture.responseStatus = null;
      fixture.container.invalidate(fixture.provider);
      await expectLater(
        fixture.container.read(fixture.provider.future),
        throwsA(isA<ApiException>()),
      );
    });
  }

  for (final deniedBy in ['receiving', 'full']) {
    test('403 от $deniedBy сбрасывает оба сохранённых справочника', () async {
      final fixture = await _Fixture.create(required: true);
      fixture.container.listen(fixture.fullProvider, (_, _) {});
      final primary =
          deniedBy == 'full' ? fixture.fullProvider : fixture.provider;
      final related =
          deniedBy == 'full' ? fixture.provider : fixture.fullProvider;
      expect(
        (await fixture.container.read(primary.future)).can('create'),
        isTrue,
      );
      expect(
        (await fixture.container.read(related.future)).can('create'),
        isTrue,
      );

      fixture.responseStatus = 403;
      fixture.container.invalidate(primary);
      await expectLater(
        fixture.container.read(primary.future),
        throwsA(isA<ApiException>()),
      );

      fixture.responseStatus = null;
      fixture.container.invalidate(related);
      await expectLater(
        fixture.container.read(related.future),
        throwsA(isA<ApiException>()),
      );
    });
  }
}

class _Fixture {
  _Fixture(this.pulledAt);

  final DateTime pulledAt;
  late final ProviderContainer container;
  final provider = incomingControlReceivingReferencesProvider(_projectId);
  final fullProvider = incomingControlReferencesProvider(_projectId);
  Map<String, Object?>? readiness;
  Map<String, Object?>? references;
  int? responseStatus;

  static Future<_Fixture> create({
    required bool required,
    bool cachedCanCreate = true,
  }) async {
    final fixture = _Fixture(DateTime.utc(2026, 12, 21, 12, 34));
    final directory = await Directory.systemTemp.createTemp(
      'most-receiving-readiness-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final service = EntitySnapshotService(
      store: MemoryEntitySnapshotStore(),
      resolveOwner: () => _owner,
    );
    await service.putSnapshot(
      cachedEntityFromPayload(
        type: _type,
        remoteId: 'references',
        projectId: _projectId,
        payload: {
          'policy': {'enabled': required},
          'permissions': {'view': true, 'create': cachedCanCreate},
          'readiness': {'required': required, 'ready': true},
          'updated_at': '2026-10-04T11:00:00Z',
        },
        pulledAt: fixture.pulledAt,
      ),
    );
    await service.putSnapshot(
      cachedEntityFromPayload(
        type: 'incoming_control_references',
        remoteId: 'references',
        projectId: _projectId,
        payload: {
          'policy': {'enabled': required},
          'permissions': {'view': true, 'create': cachedCanCreate},
        },
        pulledAt: fixture.pulledAt,
      ),
    );
    final dio = Dio(BaseOptions(baseUrl: 'https://mobile-api.test'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final status = fixture.responseStatus;
          final data =
              options.path.endsWith('/readiness')
                  ? fixture.readiness
                  : fixture.references;
          if (data != null) {
            handler.resolve(
              Response(requestOptions: options, data: {'data': data}),
            );
          } else {
            handler.reject(
              DioException(
                requestOptions: options,
                type:
                    status == null
                        ? DioExceptionType.connectionError
                        : DioExceptionType.badResponse,
                response:
                    status == null
                        ? null
                        : Response(requestOptions: options, statusCode: status),
              ),
            );
          }
        },
      ),
    );
    fixture.container = ProviderContainer(
      overrides: [
        incomingControlOwnerScopeProvider.overrideWithValue('7:4:old'),
        incomingControlRepositoryProvider.overrideWithValue(
          IncomingControlRepository(dio),
        ),
        entitySnapshotServiceProvider.overrideWith((ref) async => service),
        encryptedLocalFileCacheProvider.overrideWithValue(
          EncryptedLocalFileCache(
            keyStore: _Keys(),
            directoryProvider: () async => directory,
          ),
        ),
      ],
    );
    addTearDown(fixture.container.dispose);
    fixture.container.listen(fixture.provider, (_, _) {});
    return fixture;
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
