import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/network/auth_interceptor.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/network/dio_client.dart';
import 'package:prohelpers_mobile/core/storage/secure_storage_service.dart';
import 'package:prohelpers_mobile/core/sync/field_attachment_contract.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_repository.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_session_identity.dart';
import 'package:prohelpers_mobile/features/auth/data/user_model.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_session_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_repository.dart';

void main() {
  for (final (label, path) in [
    ('движения', '/warehouse/movements/15/photos'),
    ('остатка', '/warehouse/balances/3/8/photos'),
  ]) {
    test('галерея $label обновляет токен и повторяет только GET', () async {
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final auth = _ScopedAuthNotifier(storage);
      final calls = <(String, String, Object?)>[];
      final adapter =
          _AuthHttpAdapter()
            ..respond = (options) async {
              final token = options.headers['Authorization'];
              calls.add((options.method, options.path, token));
              if (options.path == '/auth/refresh') {
                return const _AdapterResponse(
                  statusCode: 200,
                  body: '{"data":{"token":"fresh-token"}}',
                );
              }
              return token == 'Bearer expired-token'
                  ? const _AdapterResponse(statusCode: 401, body: '{}')
                  : const _AdapterResponse(
                    statusCode: 200,
                    body: '{"data":[{"id":4,"url":"https://photo.test/4"}]}',
                  );
            };
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      final repo = _warehouse(container, adapter);
      final session = (owner: auth.scope!, sessionVersion: 0);
      final photos =
          await (label == 'движения'
              ? repo.getMovementPhotos(15, scopedSession: session)
              : repo.getBalancePhotos(3, 8, scopedSession: session));

      expect(photos.single.id, 4);
      expect(calls, [
        ('GET', path, 'Bearer expired-token'),
        ('POST', '/auth/refresh', 'Bearer expired-token'),
        ('GET', path, 'Bearer fresh-token'),
      ]);
      expect(storage.token, 'fresh-token');
      expect(container.read(authSessionVersionProvider), 0);
    });
  }

  for (final change in [
    'организации',
    'пользователя',
    'сессии',
    'версии сессии',
  ]) {
    test('галерея не повторяет GET после смены $change при refresh', () async {
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final auth = _ScopedAuthNotifier(storage);
      final adapter = _AuthHttpAdapter();
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      adapter.respond = (options) async {
        if (options.path != '/auth/refresh') {
          return const _AdapterResponse(statusCode: 401, body: '{}');
        }
        switch (change) {
          case 'организации':
            auth.useOrganization(44);
          case 'пользователя':
            auth.useOrganization(12, userId: 8);
          case 'сессии':
            auth.useOrganization(12, sessionId: 'session-2');
          case 'версии сессии':
            container.read(authSessionVersionProvider.notifier).state++;
        }
        return const _AdapterResponse(
          statusCode: 200,
          body: '{"data":{"token":"stale-refresh-token"}}',
        );
      };

      final repo = _warehouse(container, adapter);
      await expectLater(
        repo.getMovementPhotos(
          15,
          scopedSession: (owner: auth.scope!, sessionVersion: 0),
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'Запрос был отменен.',
          ),
        ),
      );
      expect(
        adapter.requests.map((options) => (options.method, options.path)),
        [('GET', '/warehouse/movements/15/photos'), ('POST', '/auth/refresh')],
      );
      expect(storage.token, 'expired-token');
    });
  }

  test(
    'отмена просмотра сохраняет обновлённый токен без повтора GET',
    () async {
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final auth = _ScopedAuthNotifier(storage);
      final cancel = CancelToken();
      final adapter =
          _AuthHttpAdapter()
            ..respond = (options) async {
              if (options.path == '/auth/refresh') {
                cancel.cancel();
                return const _AdapterResponse(
                  statusCode: 200,
                  body: '{"data":{"token":"fresh-token"}}',
                );
              }
              return const _AdapterResponse(statusCode: 401, body: '{}');
            };
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      await expectLater(
        _warehouse(container, adapter).getMovementPhotos(
          15,
          scopedSession: (owner: auth.scope!, sessionVersion: 0),
          cancelToken: cancel,
        ),
        throwsA(isA<ApiException>()),
      );
      await pumpEventQueue();

      expect(
        adapter.requests.map((options) => (options.method, options.path)),
        [('GET', '/warehouse/movements/15/photos'), ('POST', '/auth/refresh')],
      );
      expect(storage.token, 'fresh-token');
      expect(container.read(authSessionVersionProvider), 0);
    },
  );

  test('маркер чтения отклоняет чужой GET и любой POST до отправки', () async {
    final storage = _MemorySecureStorage()..token = 'token';
    final auth = _ScopedAuthNotifier(storage);
    final adapter = _AuthHttpAdapter();
    final container = _container(adapter, storage, auth: auth);
    addTearDown(container.dispose);
    final dio =
        container.read(dioProvider)
          ..options.baseUrl = 'https://mobile-api.test'
          ..httpClientAdapter = adapter;

    for (final (method, owner) in [
      ('GET', '7:44:session-1'),
      ('POST', auth.scope!),
    ]) {
      await expectLater(
        dio.request<dynamic>(
          '/warehouse/movements/15/photos',
          options: Options(
            method: method,
            extra: {scopedReadSessionExtra: (owner: owner, sessionVersion: 0)},
          ),
        ),
        throwsA(
          isA<DioException>().having(
            (error) => error.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
    }

    expect(adapter.requests, isEmpty);
    expect(storage.token, 'token');
  });

  test('ответ галереи прежней организации отклоняется', () async {
    final storage = _MemorySecureStorage()..token = 'token';
    final auth = _ScopedAuthNotifier(storage);
    final adapter =
        _AuthHttpAdapter()
          ..respond = (_) async {
            auth.useOrganization(44);
            return const _AdapterResponse(
              statusCode: 200,
              body: '{"data":[{"id":4,"url":"https://photo.test/4"}]}',
            );
          };
    final container = _container(adapter, storage, auth: auth);
    addTearDown(container.dispose);
    await expectLater(
      _warehouse(container, adapter).getMovementPhotos(
        15,
        scopedSession: (owner: auth.scope!, sessionVersion: 0),
      ),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          'Запрос был отменен.',
        ),
      ),
    );
    expect(adapter.requests.single.method, 'GET');
    expect(storage.token, 'token');
  });

  test('durable multipart is sent again with the same key after 401', () async {
    final storage = _MemorySecureStorage()..token = 'expired-token';
    final auth = _ScopedAuthNotifier(storage);
    final adapter = _AuthHttpAdapter();
    final forms = <FormData>[];
    adapter.respond = (options) async {
      if (options.path == '/auth/refresh') {
        return const _AdapterResponse(
          statusCode: 200,
          body: '{"data":{"token":"fresh-token"}}',
        );
      }
      expect(options.headers['Idempotency-Key'], _siteRequestKey);
      final form = options.data as FormData;
      expect(Map.fromEntries(form.fields), {'name': 'receipt'});
      expect(form.files.single.value.filename, 'photo.jpg');
      forms.add(form);
      return _AdapterResponse(
        statusCode: forms.length == 1 ? 401 : 200,
        body: '{}',
      );
    };
    final container = _container(adapter, storage, auth: auth);
    addTearDown(container.dispose);
    final dio =
        container.read(dioProvider)
          ..options.baseUrl = 'https://mobile-api.test'
          ..httpClientAdapter = adapter;
    final result = await dio.post<dynamic>(
      '/scoped-command',
      data: FormData.fromMap({
        'name': 'receipt',
        'photos[]': MultipartFile.fromBytes([2, 5], filename: 'photo.jpg'),
      }),
      options: Options(
        extra: {durableCommandScopeExtra: auth.scope},
        headers: {'Idempotency-Key': _siteRequestKey},
      ),
    );
    expect(result.statusCode, 200);
    expect(forms, hasLength(2));
    expect(identical(forms.first, forms.last), isFalse);
    expect(storage.token, 'fresh-token');
  });

  test(
    'durable command suppresses a late 200 after organization switch',
    () async {
      final storage = _MemorySecureStorage()..token = 'token';
      final auth = _ScopedAuthNotifier(storage);
      final adapter =
          _AuthHttpAdapter()
            ..respond = (_) async {
              auth.useOrganization(44);
              return const _AdapterResponse(statusCode: 200, body: '{}');
            };
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      final dio =
          container.read(dioProvider)
            ..options.baseUrl = 'https://mobile-api.test'
            ..httpClientAdapter = adapter;
      await expectLater(
        dio.post<dynamic>(
          '/scoped-command',
          data: const {'asset_id': 3},
          options: Options(
            extra: {durableCommandScopeExtra: auth.scope},
            headers: {'Idempotency-Key': _siteRequestKey},
          ),
        ),
        throwsA(
          isA<DioException>().having(
            (error) => error.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(adapter.requests, hasLength(1));
      expect(storage.token, 'token');
    },
  );

  for (final queued in [false, true]) {
    test(
      'site request ${queued ? 'replay' : 'creation'} refreshes once with the same key',
      () async {
        final storage = _MemorySecureStorage()..token = 'expired-token';
        final auth = _ScopedAuthNotifier(storage);
        final adapter = _AuthHttpAdapter();
        final authorizations = <Object?>[];
        final keys = <Object?>[];
        adapter.respond = (options) async {
          if (options.path == '/auth/refresh') {
            return const _AdapterResponse(
              statusCode: 200,
              body: '{"data":{"token":"fresh-token"}}',
            );
          }
          authorizations.add(options.headers['Authorization']);
          keys.add(options.headers['Idempotency-Key']);
          expect(
            options.data,
            containsPair('idempotency_key', _siteRequestKey),
          );
          return authorizations.length == 1
              ? const _AdapterResponse(statusCode: 401, body: '{}')
              : const _AdapterResponse(
                statusCode: 201,
                body: _createdSiteRequestReply,
              );
        };
        final container = _container(adapter, storage, auth: auth);
        addTearDown(container.dispose);
        final dio =
            container.read(dioProvider)
              ..options.baseUrl = 'https://mobile-api.test'
              ..httpClientAdapter = adapter;

        if (queued) {
          final queue = SyncQueueService(
            store: _MemoryQueueStore(),
            dio: dio,
            currentScope: () => auth.scope,
          );
          await queue.enqueue(
            const SyncQueueDraft(
              moduleSlug: 'site_requests',
              operationType: 'create_site_request',
              method: 'POST',
              endpoint: '/site-requests',
              payload: _siteRequestPayload,
            ),
          );
          expect((await queue.retryDueOperations()).successCount, 1);
          expect(await queue.all(), isEmpty);
        } else {
          final created = await _siteRequests(
            dio,
            auth,
          ).createSiteRequest(_siteRequestPayload);
          expect(created.serverId, 21);
        }

        expect(adapter.requests.map((options) => options.path), [
          '/site-requests',
          '/auth/refresh',
          '/site-requests',
        ]);
        expect(authorizations, ['Bearer expired-token', 'Bearer fresh-token']);
        expect(keys, [_siteRequestKey, _siteRequestKey]);
        expect(storage.token, 'fresh-token');
        expect(container.read(authSessionVersionProvider), 0);
      },
    );
  }

  for (final phase in ['original', 'refresh', 'retry']) {
    for (final responseStatus in [200, 403]) {
      test(
        'site request ignores stale $phase response $responseStatus after organization changes',
        () async {
          final storage = _MemorySecureStorage()..token = 'expired-token';
          final auth = _ScopedAuthNotifier(storage);
          final adapter = _AuthHttpAdapter();
          adapter.respond = (options) async {
            final currentPhase =
                options.path == '/auth/refresh'
                    ? 'refresh'
                    : (options.headers['Authorization'] == 'Bearer fresh-token'
                        ? 'retry'
                        : 'original');
            if (currentPhase == phase) {
              auth.useOrganization(44);
              return _AdapterResponse(
                statusCode: responseStatus,
                body:
                    responseStatus == 403
                        ? '{"code":"organization_membership_inactive"}'
                        : '{"data":{"id":21,"project_id":15,"status":"draft","token":"stale-token"}}',
              );
            }
            return currentPhase == 'refresh'
                ? const _AdapterResponse(
                  statusCode: 200,
                  body: '{"data":{"token":"fresh-token"}}',
                )
                : const _AdapterResponse(statusCode: 401, body: '{}');
          };
          final container = _container(adapter, storage, auth: auth);
          addTearDown(container.dispose);
          final dio =
              container.read(dioProvider)
                ..options.baseUrl = 'https://mobile-api.test'
                ..httpClientAdapter = adapter;

          await expectLater(
            _siteRequests(dio, auth).createSiteRequest(_siteRequestPayload),
            throwsA(isA<Exception>()),
          );

          final expectedCalls = switch (phase) {
            'original' => 1,
            'refresh' => 2,
            _ => 3,
          };
          expect(adapter.requests, hasLength(expectedCalls));
          expect(auth.scope, '7:44:session-1');
          expect(container.read(authSessionVersionProvider), 0);
          expect(
            storage.token,
            phase == 'retry' ? 'fresh-token' : 'expired-token',
          );
        },
      );
    }
  }

  test(
    'site request in a new organization does not join the previous refresh',
    () async {
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final auth = _ScopedAuthNotifier(storage);
      final oldRefreshStarted = Completer<void>();
      final releaseOldRefresh = Completer<void>();
      addTearDown(() {
        if (!releaseOldRefresh.isCompleted) releaseOldRefresh.complete();
      });
      final adapter = _AuthHttpAdapter();
      adapter.respond = (options) async {
        final token = options.headers['Authorization'];
        if (options.path == '/auth/refresh') {
          if (token == 'Bearer expired-token') {
            oldRefreshStarted.complete();
            await releaseOldRefresh.future;
            return const _AdapterResponse(
              statusCode: 403,
              body: '{"code":"organization_membership_inactive"}',
            );
          }
          expect(token, 'Bearer next-expired-token');
          return const _AdapterResponse(
            statusCode: 200,
            body: '{"data":{"token":"next-fresh-token"}}',
          );
        }
        return token == 'Bearer next-fresh-token'
            ? const _AdapterResponse(
              statusCode: 201,
              body: _createdSiteRequestReply,
            )
            : const _AdapterResponse(statusCode: 401, body: '{}');
      };
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      final dio =
          container.read(dioProvider)
            ..options.baseUrl = 'https://mobile-api.test'
            ..httpClientAdapter = adapter;

      final previous = expectLater(
        _siteRequests(dio, auth).createSiteRequest(_siteRequestPayload),
        throwsA(isA<Exception>()),
      );
      await oldRefreshStarted.future;
      auth.useOrganization(44);
      await storage.saveToken('next-expired-token');
      final created = await _siteRequests(
        dio,
        auth,
      ).createSiteRequest(_siteRequestPayload);
      expect(created.serverId, 21);
      releaseOldRefresh.complete();
      await previous;

      expect(adapter.requests.map((options) => options.path), [
        '/site-requests',
        '/auth/refresh',
        '/site-requests',
        '/auth/refresh',
        '/site-requests',
      ]);
      expect(storage.token, 'next-fresh-token');
      expect(container.read(authSessionVersionProvider), 0);
    },
  );

  for (final (method, path) in [
    ('GET', '/warehouse/movements/15/photos'),
    ('POST', '/site-requests/21/files'),
    ('DELETE', '/warehouse/movements/15/photos/42'),
  ]) {
    test('scoped photo $method refreshes without replaying writes', () async {
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final auth = _ScopedAuthNotifier(storage);
      final adapter =
          _AuthHttpAdapter()
            ..responses.addAll([
              const _AdapterResponse(statusCode: 401, body: '{}'),
              const _AdapterResponse(
                statusCode: 200,
                body: '{"data":{"token":"fresh-token"}}',
              ),
              if (method == 'GET')
                const _AdapterResponse(statusCode: 200, body: '{}'),
            ]);
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      final dio =
          container.read(dioProvider)
            ..options.baseUrl = 'https://mobile-api.test'
            ..httpClientAdapter = adapter;
      final request = dio.request<dynamic>(
        path,
        data: method == 'POST' ? FormData.fromMap({'label': 'photo'}) : null,
        options: Options(
          method: method,
          extra: {attachmentScopeExtra: auth.scope},
        ),
      );
      if (method == 'GET') {
        expect((await request).statusCode, 200);
      } else {
        await expectLater(
          request,
          throwsA(
            isA<DioException>().having(
              (error) => ApiException.fromDio(error).message,
              'message',
              'Не удалось подтвердить результат. Проверьте вложения перед повтором.',
            ),
          ),
        );
      }
      expect(
        adapter.requests.map((options) => (options.method, options.path)),
        [
          (method, path),
          ('POST', '/auth/refresh'),
          if (method == 'GET') ('GET', path),
        ],
      );
      expect(storage.token, 'fresh-token');
      expect(container.read(authSessionVersionProvider), 0);
    });
  }

  for (final (label, response) in [
    ('refresh rejected', const _AdapterResponse(statusCode: 401, body: '{}')),
    (
      'membership inactive',
      const _AdapterResponse(
        statusCode: 403,
        body: '{"code":"organization_membership_inactive"}',
      ),
    ),
  ]) {
    test('scoped photo $label still invalidates without replay', () async {
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final auth = _ScopedAuthNotifier(storage);
      final adapter =
          _AuthHttpAdapter()
            ..responses.addAll([
              const _AdapterResponse(statusCode: 401, body: '{}'),
              response,
            ]);
      final container = _container(adapter, storage, auth: auth);
      addTearDown(container.dispose);
      final dio =
          container.read(dioProvider)
            ..options.baseUrl = 'https://mobile-api.test'
            ..httpClientAdapter = adapter;
      const path = '/site-requests/21/files';
      await expectLater(
        dio.post<dynamic>(
          path,
          data: FormData.fromMap({'label': 'photo'}),
          options: Options(extra: {attachmentScopeExtra: auth.scope}),
        ),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests.map((options) => options.path), [
        path,
        '/auth/refresh',
      ]);
      expect(storage.token, isNull);
      expect(container.read(authSessionVersionProvider), 1);
    });
  }

  test('scoped attachment GET cannot retry across a session change', () async {
    final storage = _MemorySecureStorage()..token = 'expired-token';
    final auth = _ScopedAuthNotifier(storage);
    final adapter = _AuthHttpAdapter();
    final container = _container(adapter, storage, auth: auth);
    addTearDown(container.dispose);
    adapter.respond = (options) async {
      if (options.path == '/auth/refresh') {
        container.read(authSessionVersionProvider.notifier).state++;
        return const _AdapterResponse(
          statusCode: 200,
          body: '{"data":{"token":"stale-token"}}',
        );
      }
      return const _AdapterResponse(statusCode: 401, body: '{}');
    };
    final dio =
        container.read(dioProvider)
          ..options.baseUrl = 'https://mobile-api.test'
          ..httpClientAdapter = adapter;
    const path = '/warehouse/movements/15/photos';
    await expectLater(
      dio.get<dynamic>(
        path,
        options: Options(extra: {attachmentScopeExtra: auth.scope}),
      ),
      throwsA(
        isA<DioException>().having(
          (error) => error.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    expect(adapter.requests.map((options) => options.path), [
      path,
      '/auth/refresh',
    ]);
    expect(storage.token, 'expired-token');
  });

  test(
    'refresh waits for a pending offline save and keeps its new token',
    () async {
      final storage = _BlockingOfflineStorage()..token = 'expired-token';
      final refreshReturned = Completer<void>();
      final adapter = _AuthHttpAdapter();
      adapter.respond = (options) async {
        if (options.path == '/auth/refresh') {
          refreshReturned.complete();
          return _AdapterResponse(
            statusCode: 200,
            body: '{"data":{"token":"fresh-token"}}',
          );
        }
        return _AdapterResponse(
          statusCode:
              options.headers['Authorization'] == 'Bearer expired-token'
                  ? 401
                  : 200,
          body: '{}',
        );
      };
      final container = _container(adapter, storage);
      addTearDown(container.dispose);
      addTearDown(() {
        if (!storage.allowSave.isCompleted) storage.allowSave.complete();
      });
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;
      final save = storage.mutateAuth(
        () => storage.saveOfflineAuth({'token': 'expired-token'}),
      );
      await storage.saveStarted.future;
      final request = dio.get<dynamic>('/protected');
      await refreshReturned.future;
      await pumpEventQueue();

      expect(storage.token, 'expired-token');
      storage.allowSave.complete();
      await save;
      expect((await request).statusCode, 200);
      expect(storage.offlineAuth?['token'], 'fresh-token');
    },
  );

  for (final refreshStatus in [200, 503]) {
    test(
      'concurrent unauthorized requests share refresh with status $refreshStatus',
      () async {
        final bothStarted = Completer<void>();
        var unauthorizedCount = 0;
        var refreshCount = 0;
        final adapter = _AuthHttpAdapter();
        adapter.respond = (options) async {
          if (options.path == '/auth/refresh') {
            refreshCount++;
            await bothStarted.future;
            await Future<void>.delayed(Duration.zero);
            return _AdapterResponse(
              statusCode: refreshStatus,
              body: '{"data":{"token":"fresh-token"}}',
            );
          }
          if (options.headers['Authorization'] == 'Bearer expired-token') {
            if (++unauthorizedCount == 2) {
              bothStarted.complete();
            }
            return _AdapterResponse(statusCode: 401, body: '{}');
          }
          return _AdapterResponse(statusCode: 200, body: '{}');
        };
        final storage = _MemorySecureStorage()..token = 'expired-token';
        final container = _container(adapter, storage);
        addTearDown(container.dispose);
        final dio = container.read(dioProvider)..httpClientAdapter = adapter;

        Future<void> request(String path) async {
          if (refreshStatus == 200) {
            expect((await dio.post<dynamic>(path)).statusCode, 200);
          } else {
            await expectLater(
              dio.post<dynamic>(path),
              throwsA(
                isA<DioException>().having(
                  (error) => error.response?.statusCode,
                  'status',
                  refreshStatus,
                ),
              ),
            );
          }
        }

        await Future.wait([request('/first'), request('/second')]);
        expect(refreshCount, 1);
        expect(
          storage.token,
          refreshStatus == 200 ? 'fresh-token' : 'expired-token',
        );
        expect(container.read(authSessionVersionProvider), 0);
      },
    );
  }

  test(
    'late 401 uses already refreshed token without another refresh',
    () async {
      final firstRetried = Completer<void>();
      var refreshCount = 0;
      final adapter = _AuthHttpAdapter();
      adapter.respond = (options) async {
        if (options.path == '/auth/refresh') {
          refreshCount++;
          return _AdapterResponse(
            statusCode: 200,
            body: '{"data":{"token":"fresh-token"}}',
          );
        }
        if (options.headers['Authorization'] == 'Bearer expired-token') {
          if (options.path == '/slow') {
            await firstRetried.future;
          }
          return _AdapterResponse(statusCode: 401, body: '{}');
        }
        if (options.path == '/fast') {
          firstRetried.complete();
        }
        return _AdapterResponse(statusCode: 200, body: '{}');
      };
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final container = _container(adapter, storage);
      addTearDown(container.dispose);
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;
      final responses = await Future.wait([
        dio.post<dynamic>('/slow'),
        dio.post<dynamic>('/fast'),
      ]);
      expect(responses.map((response) => response.statusCode), [200, 200]);
      expect(refreshCount, 1);
      expect(storage.token, 'fresh-token');
    },
  );

  test('refresh result cannot restore session after logout', () async {
    final storage = _MemorySecureStorage()..token = 'expired-token';
    final adapter = _AuthHttpAdapter();
    adapter.respond = (options) async {
      if (options.path == '/auth/refresh') {
        await storage.clearToken();
        return _AdapterResponse(
          statusCode: 200,
          body: '{"data":{"token":"fresh-token"}}',
        );
      }
      return _AdapterResponse(statusCode: 401, body: '{}');
    };
    final container = _container(adapter, storage);
    addTearDown(container.dispose);
    final dio = container.read(dioProvider)..httpClientAdapter = adapter;
    await expectLater(
      dio.post<dynamic>('/protected'),
      throwsA(
        isA<DioException>().having(
          (error) => error.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    expect(storage.token, isNull);
    expect(adapter.requests.length, 2);
  });

  for (final duringRefresh in [true, false]) {
    for (final status in [401, 403]) {
      test(
        'confirmed session rejection $status during ${duringRefresh ? 'refresh' : 'retry'} logs out',
        () async {
          final adapter =
              _AuthHttpAdapter()
                ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'));
          if (!duringRefresh) {
            adapter.responses.add(
              _AdapterResponse(
                statusCode: 200,
                body: '{"data":{"token":"fresh-token"}}',
              ),
            );
          }
          adapter.responses.add(
            _AdapterResponse(
              statusCode: status,
              body: '{"code":"organization_membership_inactive"}',
            ),
          );
          final storage = _MemorySecureStorage()..token = 'expired-token';
          final container = _container(adapter, storage);
          addTearDown(container.dispose);
          final dio = container.read(dioProvider)..httpClientAdapter = adapter;
          await expectLater(
            dio.post<dynamic>('/protected'),
            throwsA(isA<DioException>()),
          );
          expect(storage.token, isNull);
          expect(container.read(authSessionVersionProvider), 1);
        },
      );
    }
  }

  for (final status in [403, 429, 500, 503]) {
    test(
      'refresh failure $status preserves token and reports real error',
      () async {
        final adapter =
            _AuthHttpAdapter()
              ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'))
              ..responses.add(_AdapterResponse(statusCode: status, body: '{}'));
        final storage = _MemorySecureStorage()..token = 'expired-token';
        final container = _container(adapter, storage);
        addTearDown(container.dispose);
        final dio = container.read(dioProvider)..httpClientAdapter = adapter;

        await expectLater(
          dio.post<dynamic>('/protected'),
          throwsA(
            isA<DioException>().having(
              (error) => error.response?.statusCode,
              'status',
              status,
            ),
          ),
        );

        expect(storage.token, 'expired-token');
        expect(container.read(authSessionVersionProvider), 0);
      },
    );
  }

  for (final status in [403, 422, 429, 500, 503]) {
    test('retry failure $status preserves refreshed token', () async {
      final adapter =
          _AuthHttpAdapter()
            ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'))
            ..responses.add(
              _AdapterResponse(
                statusCode: 200,
                body: '{"data":{"token":"fresh-token"}}',
              ),
            )
            ..responses.add(_AdapterResponse(statusCode: status, body: '{}'));
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final container = _container(adapter, storage);
      addTearDown(container.dispose);
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;

      await expectLater(
        dio.post<dynamic>('/protected'),
        throwsA(isA<DioException>()),
      );

      expect(storage.token, 'fresh-token');
      expect(container.read(authSessionVersionProvider), 0);
    });
  }

  for (final duringRefresh in [true, false]) {
    test(
      'timeout during ${duringRefresh ? 'refresh' : 'retry'} preserves session',
      () async {
        final adapter =
            _AuthHttpAdapter()
              ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'));
        if (!duringRefresh) {
          adapter.responses.add(
            _AdapterResponse(
              statusCode: 200,
              body: '{"data":{"token":"fresh-token"}}',
            ),
          );
        }
        adapter.responses.add(
          _AdapterResponse(
            statusCode: 0,
            body: '',
            errorType: DioExceptionType.receiveTimeout,
          ),
        );
        final storage = _MemorySecureStorage()..token = 'expired-token';
        final container = _container(adapter, storage);
        addTearDown(container.dispose);
        final dio = container.read(dioProvider)..httpClientAdapter = adapter;

        await expectLater(
          dio.post<dynamic>('/protected'),
          throwsA(
            isA<DioException>().having(
              (error) => error.type,
              'type',
              DioExceptionType.receiveTimeout,
            ),
          ),
        );

        expect(storage.token, duringRefresh ? 'expired-token' : 'fresh-token');
        expect(container.read(authSessionVersionProvider), 0);
      },
    );
  }

  test(
    'malformed refresh response preserves session without exposing original 401',
    () async {
      final adapter =
          _AuthHttpAdapter()
            ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'))
            ..responses.add(_AdapterResponse(statusCode: 200, body: '{}'));
      final storage = _MemorySecureStorage()..token = 'expired-token';
      final container = _container(adapter, storage);
      addTearDown(container.dispose);
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;

      await expectLater(
        dio.post<dynamic>('/protected'),
        throwsA(
          isA<DioException>().having(
            (error) => error.response?.statusCode,
            'status',
            isNot(401),
          ),
        ),
      );
      expect(storage.token, 'expired-token');
      expect(container.read(authSessionVersionProvider), 0);
    },
  );

  test('token refresh saves new token and retries original request', () async {
    final adapter =
        _AuthHttpAdapter()
          ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'))
          ..responses.add(
            _AdapterResponse(
              statusCode: 200,
              body: '{"data":{"token":"fresh-token"}}',
            ),
          )
          ..responses.add(
            _AdapterResponse(statusCode: 200, body: '{"data":{"ok":true}}'),
          );
    final storage = _MemorySecureStorage()..token = 'expired-token';
    final container = _container(adapter, storage);
    addTearDown(container.dispose);
    final dio = container.read(dioProvider)..httpClientAdapter = adapter;

    final response = await dio.get<dynamic>('/protected');

    expect(response.statusCode, 200);
    expect(await storage.getToken(), 'fresh-token');
    expect(adapter.requests.map((request) => request.path), [
      '/protected',
      '/auth/refresh',
      '/protected',
    ]);
    expect(
      adapter.requests.last.headers['Authorization'],
      'Bearer fresh-token',
    );
  });

  test(
    'offline unlocked mode does not send requests without a token',
    () async {
      final adapter = _AuthHttpAdapter();
      final storage = _MemorySecureStorage();
      final container = ProviderContainer(
        overrides: [
          secureStorageProvider.overrideWithValue(storage),
          authProvider.overrideWith((ref) => _OfflineUnlockedNotifier(storage)),
        ],
      );
      addTearDown(container.dispose);
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;

      await expectLater(
        dio.get<dynamic>('/legal-archive/documents'),
        throwsA(
          isA<DioException>().having(
            (error) => error.type,
            'type',
            DioExceptionType.connectionError,
          ),
        ),
      );

      expect(adapter.requests, isEmpty);
      expect(container.read(authSessionVersionProvider), 0);
    },
  );

  test('expired session clears token and increments session version', () async {
    final adapter =
        _AuthHttpAdapter()
          ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'))
          ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'));
    final storage = _MemorySecureStorage()..token = 'expired-token';
    final container = _container(adapter, storage);
    addTearDown(container.dispose);
    final dio = container.read(dioProvider)..httpClientAdapter = adapter;

    await expectLater(
      dio.get<dynamic>('/protected'),
      throwsA(isA<DioException>()),
    );

    expect(await storage.getToken(), isNull);
    expect(container.read(authSessionVersionProvider), 1);
  });

  test('inactive organization membership clears the local session', () async {
    final adapter =
        _AuthHttpAdapter()
          ..responses.add(
            _AdapterResponse(
              statusCode: 403,
              body:
                  '{"success":false,"code":"organization_membership_inactive"}',
            ),
          );
    final storage = _MemorySecureStorage()..token = 'member-token';
    final container = _container(adapter, storage);
    addTearDown(container.dispose);
    final dio = container.read(dioProvider)..httpClientAdapter = adapter;

    await expectLater(
      dio.get<dynamic>('/protected'),
      throwsA(isA<DioException>()),
    );

    expect(await storage.getToken(), isNull);
    expect(container.read(authSessionVersionProvider), 1);
    expect(adapter.requests.map((request) => request.path), ['/protected']);
  });

  test(
    'ordinary forbidden response preserves the authenticated session',
    () async {
      final adapter =
          _AuthHttpAdapter()
            ..responses.add(
              _AdapterResponse(
                statusCode: 403,
                body: '{"success":false,"code":"http_403"}',
              ),
            );
      final storage = _MemorySecureStorage()..token = 'member-token';
      final container = _container(adapter, storage);
      addTearDown(container.dispose);
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;

      await expectLater(
        dio.get<dynamic>('/protected'),
        throwsA(isA<DioException>()),
      );

      expect(await storage.getToken(), 'member-token');
      expect(container.read(authSessionVersionProvider), 0);
    },
  );

  test('does not replace explicit authorization header', () async {
    final adapter =
        _AuthHttpAdapter()
          ..responses.add(_AdapterResponse(statusCode: 200, body: '{}'));
    final storage = _MemorySecureStorage()..token = 'current-token';
    final container = _container(adapter, storage);
    addTearDown(container.dispose);
    final dio = container.read(dioProvider)..httpClientAdapter = adapter;

    await dio.post<dynamic>(
      '/auth/logout',
      options: Options(headers: {'Authorization': 'Bearer snapshot-token'}),
    );

    expect(
      adapter.requests.single.headers['Authorization'],
      'Bearer snapshot-token',
    );
  });

  test('does not attach token when auth is explicitly skipped', () async {
    final adapter =
        _AuthHttpAdapter()
          ..responses.add(_AdapterResponse(statusCode: 200, body: '{}'));
    final storage = _MemorySecureStorage()..token = 'current-token';
    final container = _container(adapter, storage);
    addTearDown(container.dispose);
    final dio = container.read(dioProvider)..httpClientAdapter = adapter;

    await dio.post<dynamic>(
      '/auth/logout',
      options: Options(extra: {'skip_auth': true}),
    );

    expect(adapter.requests.single.headers.containsKey('Authorization'), false);
  });

  test(
    'does not refresh skipped auth requests after unauthorized response',
    () async {
      final adapter =
          _AuthHttpAdapter()
            ..responses.add(_AdapterResponse(statusCode: 401, body: '{}'))
            ..responses.add(
              _AdapterResponse(
                statusCode: 200,
                body: '{"data":{"token":"fresh-token"}}',
              ),
            );
      final storage = _MemorySecureStorage()..token = 'current-token';
      final container = _container(adapter, storage);
      addTearDown(container.dispose);
      final dio = container.read(dioProvider)..httpClientAdapter = adapter;

      await expectLater(
        dio.post<dynamic>(
          '/auth/logout',
          options: Options(
            headers: {'Authorization': 'Bearer snapshot-token'},
            extra: {'skip_auth': true},
          ),
        ),
        throwsA(isA<DioException>()),
      );

      expect(adapter.requests.map((request) => request.path), ['/auth/logout']);
      expect(await storage.getToken(), 'current-token');
      expect(container.read(authSessionVersionProvider), 0);
    },
  );
}

class _OfflineUnlockedNotifier extends AuthNotifier {
  _OfflineUnlockedNotifier(SecureStorageService storage)
    : super(AuthRepository(Dio(), storage), storage, autoCheckAuth: false) {
    state = AuthAuthenticated(
      User()
        ..serverId = 7
        ..email = 'foreman@example.test'
        ..name = 'Прораб'
        ..roles = <String>[]
        ..organizationsJson = '[]'
        ..permissionsJson = '{}',
      sessionIdentity: const AuthSessionIdentity(
        userId: 7,
        organizationId: 12,
        sessionId: 'session-1',
      ),
      needsReauthentication: true,
    );
  }
}

ProviderContainer _container(
  _AuthHttpAdapter adapter,
  _MemorySecureStorage storage, {
  AuthNotifier? auth,
}) {
  return ProviderContainer(
    overrides: [
      if (auth != null) authProvider.overrideWith((ref) => auth),
      secureStorageProvider.overrideWithValue(storage),
      authRefreshClientFactoryProvider.overrideWithValue(
        (options) => Dio(options)..httpClientAdapter = adapter,
      ),
      authRetryClientFactoryProvider.overrideWithValue(
        () => Dio()..httpClientAdapter = adapter,
      ),
    ],
  );
}

const _createdSiteRequestReply =
    '{"data":{"id":21,"project_id":15,'
    '"title":"Материалы для объекта","status":"draft","priority":"medium",'
    '"request_type":"material_request"}}';
const _siteRequestKey = 'site-create-key';
const _siteRequestPayload = {
  'project_id': 15,
  'title': 'Материалы для объекта',
  'request_type': 'material_request',
  'idempotency_key': _siteRequestKey,
};

SiteRequestsRepository _siteRequests(Dio dio, _ScopedAuthNotifier auth) =>
    SiteRequestsRepository(dio, currentAttachmentScope: () => auth.scope);

WarehouseRepository _warehouse(
  ProviderContainer container,
  _AuthHttpAdapter adapter,
) => WarehouseRepository(
  container.read(dioProvider)
    ..options.baseUrl = 'https://mobile-api.test'
    ..httpClientAdapter = adapter,
);

class _ScopedAuthNotifier extends AuthNotifier {
  _ScopedAuthNotifier(_MemorySecureStorage storage)
    : super(AuthRepository(Dio(), storage), storage, autoCheckAuth: false) {
    useOrganization(12);
  }

  String? get scope => attachmentScopeForAuth(state);

  void useOrganization(
    int organizationId, {
    int userId = 7,
    String sessionId = 'session-1',
  }) {
    state = AuthAuthenticated(
      User()..serverId = userId,
      sessionIdentity: AuthSessionIdentity(
        userId: userId,
        organizationId: organizationId,
        sessionId: sessionId,
      ),
    );
  }
}

class _MemoryQueueStore implements SyncQueueStore {
  QueuedSyncOperation? operation;

  @override
  Future<List<QueuedSyncOperation>> all() async => [
    if (operation case final queued?) queued,
  ];

  @override
  Future<void> delete(int id) async {
    operation = null;
  }

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) => all();

  @override
  Future<QueuedSyncOperation?> get(int id) async => operation;

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation queued) async {
    queued.id = 1;
    return operation = queued;
  }
}

class _MemorySecureStorage extends SecureStorageService {
  String? token;
  Map<String, dynamic>? offlineAuth;

  @override
  Future<void> saveToken(String token) async {
    this.token = token;
  }

  @override
  Future<String?> getToken() async => token;

  @override
  Future<void> clearToken() async {
    token = null;
    offlineAuth = null;
  }

  @override
  Future<void> clearAccessToken() async {
    token = null;
  }

  @override
  Future<void> saveOfflineAuth(Map<String, dynamic> value) async {
    offlineAuth = Map<String, dynamic>.from(value);
  }

  @override
  Future<Map<String, dynamic>?> getOfflineAuth() async => offlineAuth;
}

class _BlockingOfflineStorage extends _MemorySecureStorage {
  final saveStarted = Completer<void>();
  final allowSave = Completer<void>();

  @override
  Future<void> saveOfflineAuth(Map<String, dynamic> value) async {
    if (!saveStarted.isCompleted) {
      saveStarted.complete();
      await allowSave.future;
    }
    await super.saveOfflineAuth(value);
  }
}

class _AuthHttpAdapter implements HttpClientAdapter {
  final responses = Queue<_AdapterResponse>();
  final requests = <RequestOptions>[];
  Future<_AdapterResponse> Function(RequestOptions)? respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    await requestStream?.drain<void>();
    final response =
        respond == null ? responses.removeFirst() : await respond!(options);

    if (response.errorType != null) {
      throw DioException(requestOptions: options, type: response.errorType!);
    }

    return ResponseBody.fromString(
      response.body,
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
  });

  final int statusCode;
  final String body;
  final DioExceptionType? errorType;
}
