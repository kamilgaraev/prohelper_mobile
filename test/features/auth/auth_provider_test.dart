import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_session_provider.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/domain/knowledge_hub_provider.dart';
import 'package:prohelpers_mobile/features/most_assistant/domain/most_chat_provider.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/models/user_context.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/services/permission_service.dart';
import 'package:prohelpers_mobile/core/storage/secure_storage_service.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_repository.dart';
import 'package:prohelpers_mobile/features/auth/data/user_model.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';

class _FakeAuthRepository extends AuthRepository {
  _FakeAuthRepository({this.getMeError, this.loginError})
    : super(Dio(), _MemoryStorage());

  final Object? getMeError;
  final Object? loginError;
  int getMeCalls = 0;

  @override
  Future<User> getMe({String? token}) async {
    getMeCalls++;
    final error = getMeError;
    if (error != null) {
      throw error;
    }

    return User()
      ..serverId = 7
      ..email = 'foreman@example.test'
      ..name = 'Иван Прораб'
      ..roles = <String>[]
      ..organizationsJson = '[]'
      ..permissionsJson = '{}';
  }

  @override
  Future<User> login(String email, String password) async {
    final error = loginError;
    if (error != null) {
      throw error;
    }

    return User()
      ..serverId = 7
      ..email = email
      ..name = 'Иван Прораб'
      ..roles = <String>[]
      ..organizationsJson = '[]'
      ..permissionsJson = '{}';
  }
}

class _DifferentQueueOwnerRepository extends _FakeAuthRepository {
  @override
  Future<User> getMe({String? token}) async =>
      (await super.getMe(token: token))..currentOrganizationId = 99;
}

class _SwitchingRepository extends _FakeAuthRepository {
  final started = Completer<void>();
  final finish = Completer<void>();

  @override
  Future<User> getMe({String? token}) async =>
      (await super.getMe(token: token))..currentOrganizationId = 2;

  @override
  Future<User> switchOrganization(
    int organizationId, {
    bool Function()? canCommit,
  }) async {
    started.complete();
    await finish.future;
    return (await super.getMe())..currentOrganizationId = organizationId;
  }
}

class _DelayedOrganizationTransport {
  final started = Completer<void>();
  final finish = Completer<void>();

  Dio build() {
    final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid/api/v1/mobile'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          Map<String, dynamic> data;
          if (options.path == '/auth/switch-organization') {
            final organization = (options.data as Map)['organization_id'];
            data = {'token': 'token-$organization'};
          } else if (options.path == '/auth/me') {
            final authorization = options.headers['Authorization'];
            final organization =
                authorization == 'Bearer token-3'
                    ? 3
                    : authorization == 'Bearer token-4'
                    ? 4
                    : 2;
            if (organization == 3) {
              started.complete();
              await finish.future;
            }
            data = {
              'id': 7,
              'email': 'fixture@example.test',
              'name': 'Fixture',
              'current_organization_id': organization,
            };
          } else if (options.path == '/auth/logout') {
            data = {};
          } else {
            handler.reject(DioException(requestOptions: options));
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {'success': true, 'data': data},
            ),
          );
        },
      ),
    );
    return dio;
  }
}

class _BlockingOfflineSaveStorage extends _MemoryStorage {
  final saveStarted = Completer<void>();
  final allowSave = Completer<void>();
  bool _blockNextSave = true;

  @override
  Future<void> saveOfflineAuth(Map<String, dynamic> value) async {
    if (_blockNextSave) {
      _blockNextSave = false;
      saveStarted.complete();
      await allowSave.future;
    }
    await super.saveOfflineAuth(value);
  }
}

class _LogoutCheckingRepository extends _FakeAuthRepository {
  _LogoutCheckingRepository(this.storage) : super();

  final _MemoryStorage storage;
  String? tokenAtLogout;
  String? installationIdAtLogout;

  @override
  Future<void> logout({String? installationId}) async {
    tokenAtLogout = await storage.getToken();
    installationIdAtLogout = installationId;
    await storage.clearToken();
  }
}

class _MemoryStorage extends SecureStorageService {
  _MemoryStorage();

  String? token = 'token-1';
  int getTokenCalls = 0;
  int clearCalls = 0;
  String? sessionId;
  String? pushInstallationId;
  Map<String, dynamic>? offlineAuth;

  @override
  Future<void> saveToken(String value) async => token = value;

  @override
  Future<String?> getToken() async {
    getTokenCalls += 1;
    return token;
  }

  @override
  Future<String?> getPushInstallationId() async => pushInstallationId;

  @override
  Future<void> clearToken() async {
    clearCalls += 1;
    token = null;
    await clearOfflineAuth();
  }

  int accessTokenClearCalls = 0;
  Map<String, dynamic>? quickUnlock;
  final offeredUsers = <int>{};

  @override
  Future<void> clearAccessToken() async {
    accessTokenClearCalls += 1;
    token = null;
  }

  @override
  Future<Map<String, dynamic>?> getQuickUnlock() async =>
      quickUnlock == null ? null : Map<String, dynamic>.from(quickUnlock!);

  @override
  Future<void> saveQuickUnlock(Map<String, dynamic> value) async {
    quickUnlock = Map<String, dynamic>.from(value);
  }

  @override
  Future<void> clearQuickUnlock() async {
    quickUnlock = null;
  }

  @override
  Future<bool> wasQuickUnlockOffered(int userId) async =>
      offeredUsers.contains(userId);

  @override
  Future<void> markQuickUnlockOffered(int userId) async {
    offeredUsers.add(userId);
  }

  @override
  Future<String> ensureSessionId() async => sessionId ??= 'session-1';

  @override
  Future<void> saveOfflineAuth(Map<String, dynamic> value) async {
    offlineAuth = Map<String, dynamic>.from(value);
  }

  @override
  Future<Map<String, dynamic>?> getOfflineAuth() async => offlineAuth;

  @override
  Future<void> clearOfflineAuth() async {
    offlineAuth = null;
    sessionId = null;
  }

  @override
  Future<void> rebindOfflineAuthToken(String token) async {
    if (offlineAuth != null) offlineAuth!['token'] = token;
  }
}

class _BlockingVerificationRepository extends _FakeAuthRepository {
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<User> getMe({String? token}) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    return super.getMe(token: token);
  }
}

class _RefreshingAuthRepository extends _FakeAuthRepository {
  _RefreshingAuthRepository(this.storage);

  final _MemoryStorage storage;

  @override
  Future<User> getMe({String? token}) async {
    storage.token = 'refreshed-token';
    await storage.rebindOfflineAuthToken('refreshed-token');
    return super.getMe(token: token);
  }
}

class _BackgroundFailureRepository extends _FakeAuthRepository {
  @override
  Future<User> getMe({String? token}) async {
    if (getMeCalls > 0) {
      throw const ApiException('Нет сети.');
    }
    return super.getMe(token: token);
  }
}

class _BlockingClearStorage extends _MemoryStorage {
  final clearStarted = Completer<void>();
  final allowClear = Completer<void>();

  @override
  Future<void> clearToken() async {
    clearCalls += 1;
    if (!clearStarted.isCompleted) {
      clearStarted.complete();
    }

    await allowClear.future;
    token = null;
  }

  void finishClear() {
    if (!allowClear.isCompleted) {
      allowClear.complete();
    }
  }
}

void main() {
  test(
    'фоновая проверка другой организации сохраняет исходную заблокированную сессию',
    () async {
      final storage = _MemoryStorage();
      final notifier = AuthNotifier(
        _DifferentQueueOwnerRepository(),
        storage,
        autoCheckAuth: false,
      );
      addTearDown(notifier.dispose);
      await notifier.login('foreman@example.test', 'password');
      final original = (notifier.state as AuthAuthenticated).sessionIdentity;

      expect(await notifier.verifyOnlineForQueue(), isFalse);

      expect(notifier.state, isA<AuthLocked>());
      expect(retainedSessionIdentity(notifier.state), original);
      expect(storage.token, isNull);
      expect(storage.clearCalls, 0);
    },
  );

  test(
    'chat and knowledge scopes are absent throughout organization token transition',
    () async {
      final repository = _SwitchingRepository();
      final storage = _MemoryStorage();
      final grants = StateProvider<Set<String>>((ref) => {'ai_assistant.chat'});
      final container = ProviderContainer(
        overrides: [
          permissionServiceProvider.overrideWith(
            (ref) => PermissionService(
              context: UserContext.office,
              activeModules: {AppModule.aiAssistant},
              grantedPermissions: ref.watch(grants),
            ),
          ),
          authProvider.overrideWith(
            (ref) => AuthNotifier(
              repository,
              storage,
              autoCheckAuth: false,
              isDefinitelyOffline: () async => false,
              onOrganizationSwitching: (switching) {
                ref
                    .read(authOrganizationSwitchCountProvider.notifier)
                    .update((count) => switching ? count + 1 : count - 1);
              },
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      final auth = container.read(authProvider.notifier);
      await auth.checkAuth();
      expect(container.read(knowledgeAccessScopeProvider)?.organizationId, 2);
      expect(container.read(mostChatScopeProvider)?.organization, 2);
      final operation = auth.switchOrganization(3);
      await repository.started.future;
      expect(container.read(authProvider).user?.currentOrganizationId, 2);
      expect(container.read(knowledgeAccessScopeProvider), isNull);
      expect(container.read(mostChatScopeProvider), isNull);
      repository.finish.complete();
      await operation;
      expect(container.read(knowledgeAccessScopeProvider)?.organizationId, 3);
      expect(container.read(mostChatScopeProvider)?.organization, 3);
      container.read(grants.notifier).state = {};
      expect(container.read(mostChatScopeProvider), isNull);
      expect(container.read(knowledgeAccessScopeProvider)?.organizationId, 3);
    },
  );

  test(
    'late organization switch cannot overwrite a newer organization token',
    () async {
      final storage = _MemoryStorage();
      final transport = _DelayedOrganizationTransport();
      final auth = AuthNotifier(
        AuthRepository(transport.build(), storage),
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () async => false,
      );
      addTearDown(auth.dispose);
      await auth.checkAuth();
      expect(auth.state.user?.currentOrganizationId, 2);
      final oldSwitch = auth.switchOrganization(3);
      await transport.started.future;
      await auth.switchOrganization(4);
      expect(auth.state.user?.currentOrganizationId, 4);
      expect(storage.token, 'token-4');
      transport.finish.complete();
      await oldSwitch;
      expect(auth.state.user?.currentOrganizationId, 4);
      expect(storage.token, 'token-4');
    },
  );

  test(
    'late organization switch cannot restore a token after logout',
    () async {
      final storage = _MemoryStorage();
      final transport = _DelayedOrganizationTransport();
      final auth = AuthNotifier(
        AuthRepository(transport.build(), storage),
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () async => false,
      );
      addTearDown(auth.dispose);
      await auth.checkAuth();
      final oldSwitch = auth.switchOrganization(3);
      await transport.started.future;
      await auth.logout();
      expect(auth.state, isA<AuthUnauthenticated>());
      expect(storage.token, isNull);
      transport.finish.complete();
      await oldSwitch;
      expect(auth.state, isA<AuthUnauthenticated>());
      expect(storage.token, isNull);
    },
  );

  test('refreshed startup session restores after an offline restart', () async {
    final storage = _MemoryStorage();
    final notifier = AuthNotifier(
      _RefreshingAuthRepository(storage),
      storage,
      autoCheckAuth: false,
      isDefinitelyOffline: () async => false,
    );
    addTearDown(notifier.dispose);

    await notifier.checkAuth();

    expect(storage.offlineAuth?['token'], 'refreshed-token');
    final restored = AuthNotifier(
      _FakeAuthRepository(),
      storage,
      autoCheckAuth: false,
      isDefinitelyOffline: () async => true,
    );
    addTearDown(restored.dispose);
    await restored.checkAuth();

    expect(restored.state, isA<AuthAuthenticated>());
    expect(restored.state.user?.email, 'foreman@example.test');
    expect((restored.state as AuthAuthenticated).isOnlineVerified, false);
  });

  test(
    'background verification cannot cancel the startup offline save',
    () async {
      final storage = _MemoryStorage();
      final notifier = AuthNotifier(
        _BackgroundFailureRepository(),
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () async => false,
      );
      addTearDown(notifier.dispose);
      Future<bool>? verification;
      notifier.addListener((state) {
        if (state is AuthAuthenticated && verification == null) {
          verification = notifier.verifyOnlineForQueue();
        }
      });

      await notifier.checkAuth();
      expect(await verification, false);

      expect(storage.offlineAuth?['user']['email'], 'foreman@example.test');
      final restored = AuthNotifier(
        _FakeAuthRepository(),
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () async => true,
      );
      addTearDown(restored.dispose);
      await restored.checkAuth();
      expect(restored.state, isA<AuthAuthenticated>());
    },
  );

  test(
    'same-session parallel online verification shares one request and accepts both callers',
    () async {
      final storage = _MemoryStorage();
      final repository = _BlockingVerificationRepository();
      final notifier = AuthNotifier(repository, storage, autoCheckAuth: false);
      addTearDown(notifier.dispose);
      await notifier.login('foreman@example.test', 'password');
      final first = notifier.verifyOnlineForQueue();
      await repository.started.future;
      final second = notifier.verifyOnlineForQueue();
      expect(identical(first, second), true);
      repository.release.complete();
      expect(await Future.wait([first, second]), [true, true]);
      expect(repository.getMeCalls, 1);
    },
  );
  Map<String, dynamic> offlineAuthRecord(DateTime confirmedAt) => {
    'token': 'token-1',
    'session_id': 'session-1',
    'user_id': 7,
    'organization_id': 12,
    'confirmed_at': confirmedAt.toIso8601String(),
    'user': {
      'server_id': 7,
      'email': 'offline@example.test',
      'name': 'Офлайн',
      'organization_id': 12,
      'organization_name': 'МОСТ',
      'organizations_json': '[]',
      'roles': <String>['foreman'],
      'permissions_json': '{}',
    },
  };

  test('checkAuth can be delayed until after the first app frame', () async {
    final storage = _MemoryStorage();
    final notifier = AuthNotifier(
      _FakeAuthRepository(),
      storage,
      autoCheckAuth: false,
    );
    addTearDown(notifier.dispose);

    expect(notifier.state, isA<AuthInitial>());
    expect(storage.getTokenCalls, 0);

    await notifier.checkAuth();
    await pumpEventQueue();

    expect(storage.getTokenCalls, 2);
    expect(notifier.state, isA<AuthAuthenticated>());
  });

  test('checkAuth preserves token on recoverable profile errors', () async {
    final storage = _MemoryStorage();
    final notifier = AuthNotifier(
      _FakeAuthRepository(
        getMeError: const ApiException(
          'Проверьте дату и время на устройстве, затем повторите вход.',
        ),
      ),
      storage,
    );
    addTearDown(notifier.dispose);

    await pumpEventQueue();

    expect(
      notifier.state,
      isA<AuthError>().having(
        (state) => state.message,
        'message',
        'Проверьте дату и время на устройстве, затем повторите вход.',
      ),
    );
    expect(storage.clearCalls, 0);
    expect(await storage.getToken(), 'token-1');
  });

  test('checkAuth clears token only when session is rejected', () async {
    final storage = _MemoryStorage();
    final notifier = AuthNotifier(
      _FakeAuthRepository(
        getMeError: const ApiException('Сессия истекла.', statusCode: 401),
      ),
      storage,
    );
    addTearDown(notifier.dispose);

    await pumpEventQueue();

    expect(notifier.state, isA<AuthUnauthenticated>());
    expect(storage.clearCalls, 1);
    expect(await storage.getToken(), isNull);
  });

  test('checkAuth opens login before expired token cleanup finishes', () async {
    final storage = _BlockingClearStorage();
    final notifier = AuthNotifier(
      _FakeAuthRepository(
        getMeError: const ApiException('Сессия истекла.', statusCode: 401),
      ),
      storage,
    );
    addTearDown(() {
      storage.finishClear();
      notifier.dispose();
    });

    await pumpEventQueue();

    expect(storage.clearStarted.isCompleted, isTrue);
    expect(notifier.state, isA<AuthUnauthenticated>());
    expect(await storage.getToken(), 'token-1');

    storage.finishClear();
    await pumpEventQueue();

    expect(await storage.getToken(), isNull);
  });

  test('clearError returns login screen to editable state', () async {
    final storage = _MemoryStorage()..token = null;
    final notifier = AuthNotifier(
      _FakeAuthRepository(
        loginError: const ApiException('Email или пароль не подошли.'),
      ),
      storage,
    );
    addTearDown(notifier.dispose);

    await pumpEventQueue();

    await notifier.login('foreman@example.test', 'wrong');

    expect(notifier.state, isA<AuthError>());

    notifier.clearError();

    expect(notifier.state, isA<AuthUnauthenticated>());
    expect(storage.clearCalls, 0);
  });

  test('offline restore is bound to token and is unverified', () async {
    final storage = _MemoryStorage();
    final confirmedAt = DateTime.now().toUtc();
    storage.offlineAuth = offlineAuthRecord(confirmedAt);
    final repository = _FakeAuthRepository();
    final notifier = AuthNotifier(
      repository,
      storage,
      autoCheckAuth: false,
      isDefinitelyOffline: () async => true,
    );
    addTearDown(notifier.dispose);

    await notifier.checkAuth();

    final auth = notifier.state as AuthAuthenticated;
    expect(auth.user.email, 'offline@example.test');
    expect(auth.isOnlineVerified, isFalse);
    expect(auth.sessionIdentity?.userId, 7);
    expect(auth.sessionIdentity?.organizationId, 12);
    expect(auth.sessionIdentity?.sessionId, 'session-1');
    expect(repository.getMeCalls, 0);
  });

  test(
    'known offline without a valid cached user remains unauthenticated',
    () async {
      final storage = _MemoryStorage();
      final repository = _FakeAuthRepository();
      final notifier = AuthNotifier(
        repository,
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () async => true,
      );
      addTearDown(notifier.dispose);

      await notifier.checkAuth();

      expect(notifier.state, isA<AuthUnauthenticated>());
      expect(storage.token, 'token-1');
      expect(storage.clearCalls, 0);
      expect(repository.getMeCalls, 0);
    },
  );

  test(
    'missing token stays unauthenticated without checking network',
    () async {
      final storage = _MemoryStorage()..token = null;
      final repository = _FakeAuthRepository();
      var connectivityChecks = 0;
      final notifier = AuthNotifier(
        repository,
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () async {
          connectivityChecks++;
          return true;
        },
      );
      addTearDown(notifier.dispose);

      await notifier.checkAuth();

      expect(notifier.state, isA<AuthUnauthenticated>());
      expect(connectivityChecks, 0);
      expect(repository.getMeCalls, 0);
    },
  );

  for (final statusCode in [401, 403]) {
    test(
      'online $statusCode rejection locks session instead of cached login',
      () async {
        final storage =
            _MemoryStorage()
              ..offlineAuth = offlineAuthRecord(DateTime.now().toUtc());
        final repository = _FakeAuthRepository(
          getMeError: ApiException('Доступ отклонён.', statusCode: statusCode),
        );
        final notifier = AuthNotifier(
          repository,
          storage,
          autoCheckAuth: false,
          isDefinitelyOffline: () async => false,
        );
        addTearDown(notifier.dispose);

        await notifier.checkAuth();

        expect(notifier.state, isA<AuthLocked>());
        expect(repository.getMeCalls, 1);
        expect(storage.token, isNull);
        expect(storage.offlineAuth, isNotNull);
        expect(storage.clearCalls, 0);
      },
    );
  }

  test('connectivity check error preserves online server rejection', () async {
    final storage =
        _MemoryStorage()
          ..offlineAuth = offlineAuthRecord(DateTime.now().toUtc());
    final repository = _FakeAuthRepository(
      getMeError: const ApiException('Сессия отклонена.', statusCode: 401),
    );
    final notifier = AuthNotifier(
      repository,
      storage,
      autoCheckAuth: false,
      isDefinitelyOffline: () async => throw StateError('unknown'),
    );
    addTearDown(notifier.dispose);

    await notifier.checkAuth();

    expect(notifier.state, isA<AuthLocked>());
    expect(repository.getMeCalls, 1);
    expect(storage.token, isNull);
    expect(storage.offlineAuth, isNotNull);
  });

  test(
    'pending connectivity check falls back to server after timeout',
    () async {
      final storage =
          _MemoryStorage()
            ..offlineAuth = offlineAuthRecord(DateTime.now().toUtc());
      final repository = _FakeAuthRepository(
        getMeError: const ApiException('Сессия отклонена.', statusCode: 401),
      );
      final notifier = AuthNotifier(
        repository,
        storage,
        autoCheckAuth: false,
        isDefinitelyOffline: () => Completer<bool>().future,
      );
      addTearDown(notifier.dispose);

      await notifier.checkAuth();

      expect(notifier.state, isA<AuthLocked>());
      expect(repository.getMeCalls, 1);
      expect(storage.token, isNull);
      expect(storage.offlineAuth, isNotNull);
    },
  );

  for (final failChecker in [false, true]) {
    test(
      'stale connectivity ${failChecker ? 'error' : 'result'} after logout does not call server',
      () async {
        final storage = _MemoryStorage();
        final repository = _LogoutCheckingRepository(storage);
        final checker = Completer<bool>();
        final checkerStarted = Completer<void>();
        final notifier = AuthNotifier(
          repository,
          storage,
          autoCheckAuth: false,
          isDefinitelyOffline: () {
            checkerStarted.complete();
            return checker.future;
          },
        );
        addTearDown(notifier.dispose);

        final checkAuth = notifier.checkAuth();
        await checkerStarted.future;
        await notifier.logout();
        if (failChecker) {
          checker.completeError(StateError('unknown'));
        } else {
          checker.complete(false);
        }
        await checkAuth;

        expect(repository.getMeCalls, 0);
        expect(notifier.state, isA<AuthUnauthenticated>());
      },
    );
  }

  for (final scenario in [
    (
      name: 'offline restore rejects another token with a recent profile',
      token: 'different-token',
      age: const Duration(days: 1),
    ),
    (
      name: 'offline restore rejects an expired profile with the same token',
      token: 'token-1',
      age: const Duration(days: 15),
    ),
  ]) {
    test(scenario.name, () async {
      final storage = _MemoryStorage()..token = scenario.token;
      storage.offlineAuth = {
        'token': 'token-1',
        'session_id': 'session-1',
        'user_id': 7,
        'organization_id': 12,
        'confirmed_at':
            DateTime.now().toUtc().subtract(scenario.age).toIso8601String(),
        'user': {
          'server_id': 7,
          'email': 'stale@example.test',
          'name': 'Старый профиль',
          'organization_id': 12,
          'organizations_json': '[]',
          'roles': <String>[],
          'permissions_json': '{}',
        },
      };
      final notifier = AuthNotifier(
        _FakeAuthRepository(getMeError: const ApiException('Нет сети.')),
        storage,
      );
      addTearDown(notifier.dispose);

      await pumpEventQueue();

      expect(notifier.state, isA<AuthError>());
    });
  }

  test(
    'logout sends the saved bearer before cleaning local auth cache',
    () async {
      final storage =
          _MemoryStorage()
            ..token = 'saved-bearer'
            ..pushInstallationId = 'install-1';
      storage.offlineAuth = {'session_id': 'session-1'};
      final repository = _LogoutCheckingRepository(storage);
      var invalidationCount = 0;
      final notifier = AuthNotifier(
        repository,
        storage,
        autoCheckAuth: false,
        onSessionInvalidated: () => invalidationCount++,
      );
      addTearDown(notifier.dispose);

      await notifier.logout();

      expect(repository.tokenAtLogout, 'saved-bearer');
      expect(repository.installationIdAtLogout, 'install-1');
      expect(storage.token, isNull);
      expect(storage.offlineAuth, isNull);
      expect(invalidationCount, 1);
      expect(notifier.state, isA<AuthUnauthenticated>());
    },
  );

  test('stale profile write cannot replace a later login bundle', () async {
    final storage = _BlockingOfflineSaveStorage();
    final notifier = AuthNotifier(
      _FakeAuthRepository(),
      storage,
      autoCheckAuth: false,
    );
    addTearDown(() {
      if (!storage.allowSave.isCompleted) storage.allowSave.complete();
      notifier.dispose();
    });

    final profileCheck = notifier.checkAuth();
    await storage.saveStarted.future;
    final newLogin = notifier.login('new@example.test', 'password');
    storage.allowSave.complete();
    await Future.wait([profileCheck, newLogin]);

    expect(notifier.state.user?.email, 'new@example.test');
    expect(storage.offlineAuth?['user']['email'], 'new@example.test');
  });
}
