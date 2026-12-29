import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/models/user_context.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/services/permission_service.dart';
import 'package:prohelpers_mobile/core/storage/secure_storage_service.dart';
import 'package:prohelpers_mobile/core/theme/pro_theme.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_repository.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_session_identity.dart';
import 'package:prohelpers_mobile/features/auth/data/user_model.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/design_management/offline/bim_offline_provider.dart';
import 'package:prohelpers_mobile/features/design_management/offline/bim_offline_service.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/projects/presentation/project_selection_screen.dart';

class _TestSecureStorageService extends SecureStorageService {
  @override
  Future<int?> getSelectedProjectId() async => null;

  @override
  Future<Map<String, dynamic>?> getOfflineProjects() async => null;

  @override
  Future<void> saveOfflineProjects(Map<String, dynamic> value) async {}

  @override
  Future<String?> getToken() async => 'token';

  @override
  Future<void> saveToken(String token) async {}

  @override
  Future<void> clearToken() async {}
}

class _TestAuthRepository extends AuthRepository {
  _TestAuthRepository() : super(Dio(), _TestSecureStorageService());
}

class _TestAuthNotifier extends AuthNotifier {
  _TestAuthNotifier(
    User user, {
    AuthSessionIdentity? sessionIdentity,
    bool isOnlineVerified = false,
  }) : super(
         _TestAuthRepository(),
         _TestSecureStorageService(),
         autoCheckAuth: false,
       ) {
    state = AuthAuthenticated(
      user,
      sessionIdentity: sessionIdentity,
      isOnlineVerified: isOnlineVerified,
    );
  }

  int logoutCalls = 0;

  void updateAuthState(AuthAuthenticated next) {
    state = next;
  }

  @override
  Future<void> logout() async {
    logoutCalls += 1;
    state = AuthUnauthenticated();
  }
}

class _TestBimOfflineService implements BimOfflineService {
  @override
  Future<bool> hasPending() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestProjectsRepository extends ProjectsRepository {
  _TestProjectsRepository({this.projects = const [], this.failure})
    : super(Dio());

  final List<Project> projects;
  final Object? failure;
  int fetchCalls = 0;

  @override
  Future<List<Project>> fetchProjects() async {
    fetchCalls += 1;
    final failure = this.failure;
    if (failure != null) {
      throw failure;
    }

    return projects;
  }
}

class _OfflineThenEmptyProjectsRepository extends ProjectsRepository {
  _OfflineThenEmptyProjectsRepository() : super(Dio());

  int fetchCalls = 0;

  @override
  Future<List<Project>> fetchProjects() async {
    fetchCalls += 1;
    if (fetchCalls == 1) {
      throw Exception('offline');
    }

    return const [];
  }
}

class _OrganizationSwitchProjectsRepository extends ProjectsRepository {
  _OrganizationSwitchProjectsRepository() : super(Dio());

  int fetchCalls = 0;

  @override
  Future<List<Project>> fetchProjects() async {
    fetchCalls += 1;
    return [fetchCalls == 1 ? _project() : _otherProject()];
  }
}

class _TestProjectsNotifier extends ProjectsNotifier {
  _TestProjectsNotifier._(this.repository, {ProjectsState? initialState})
    : super(repository) {
    if (initialState != null) {
      state = initialState;
    }
  }

  factory _TestProjectsNotifier.loaded(Project project) {
    return _TestProjectsNotifier._(
      _TestProjectsRepository(projects: [project]),
      initialState: ProjectsState(
        hasLoaded: true,
        projects: [project],
        selectedProject: project,
      ),
    );
  }

  factory _TestProjectsNotifier.pending({
    List<Project> projects = const [],
    Object? failure,
  }) {
    return _TestProjectsNotifier._(
      _TestProjectsRepository(projects: projects, failure: failure),
    );
  }

  final _TestProjectsRepository repository;
  int loadCalls = 0;

  @override
  Future<void> loadProjects() async {
    loadCalls += 1;
    await super.loadProjects();
  }
}

void main() {
  late _TestAuthNotifier authNotifier;
  late _TestProjectsNotifier projectsNotifier;

  ProviderScope buildScope({
    required Widget child,
    _TestProjectsNotifier? projectState,
    User? user,
    bool canTimekeeping = false,
  }) {
    authNotifier = _TestAuthNotifier(user ?? _user());
    projectsNotifier = projectState ?? _TestProjectsNotifier.loaded(_project());

    return ProviderScope(
      overrides: [
        authProvider.overrideWith((ref) => authNotifier),
        bimOfflineServiceProvider.overrideWith(
          (ref) async => _TestBimOfflineService(),
        ),
        projectsProvider.overrideWith((ref) => projectsNotifier),
        permissionServiceProvider.overrideWithValue(
          PermissionService(
            context: UserContext.field,
            activeModules: {AppModule.workforceManagement},
            grantedPermissions: {
              if (canTimekeeping) 'workforce.timekeeping.view',
            },
          ),
        ),
      ],
      child: child,
    );
  }

  Widget buildScreen({
    _TestProjectsNotifier? projectState,
    User? user,
    bool canTimekeeping = false,
  }) {
    return buildScope(
      projectState: projectState,
      user: user,
      canTimekeeping: canTimekeeping,
      child: MaterialApp(
        theme: MostTheme.lightTheme,
        home: const ProjectSelectionScreen(),
      ),
    );
  }

  Widget buildRoutedScreen() {
    return buildScope(
      child: MaterialApp(
        theme: MostTheme.lightTheme,
        home: Builder(
          builder:
              (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const ProjectSelectionScreen(),
                        ),
                      );
                    },
                    child: const Text('Открыть выбор объекта'),
                  ),
                ),
              ),
        ),
      ),
    );
  }

  for (final allowed in [true, false]) {
    testWidgets('табели без выбранного объекта: доступ $allowed', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildScreen(
          projectState: _TestProjectsNotifier.pending(),
          canTimekeeping: allowed,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Нет доступных объектов'), findsOneWidget);
      expect(
        find.text('Месячные табели'),
        allowed ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('кнопка выхода на выборе объекта имеет понятную подпись', (
    tester,
  ) async {
    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    final logoutIcon = tester.widget<Icon>(find.byIcon(Icons.logout_rounded));
    final logoutButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.logout_rounded),
        matching: find.byType(IconButton),
      ),
    );

    expect(logoutIcon.semanticLabel, 'Выйти из аккаунта');
    expect(logoutButton.tooltip, 'Выйти из аккаунта');
  });

  testWidgets('кнопка обновления объектов имеет понятную подпись', (
    tester,
  ) async {
    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    final refreshIcon = tester.widget<Icon>(find.byIcon(Icons.refresh_rounded));
    final refreshButton = tester.widget<IconButton>(
      find.ancestor(
        of: find.byIcon(Icons.refresh_rounded),
        matching: find.byType(IconButton),
      ),
    );

    expect(refreshIcon.semanticLabel, 'Обновить список объектов');
    expect(refreshButton.tooltip, 'Обновить список объектов');
  });

  testWidgets('профиль и организации доступны при пустом списке объектов', (
    tester,
  ) async {
    final notifier = _TestProjectsNotifier.pending();
    final user =
        _user()
          ..organizationsJson =
              '[{"id":10,"name":"СТРОЙ-ТУР"},'
              '{"id":11,"name":"Вторая организация"}]';

    await tester.pumpWidget(buildScreen(projectState: notifier, user: user));
    await tester.pumpAndSettle();

    expect(find.text('Нет доступных объектов'), findsOneWidget);
    expect(find.byTooltip('Профиль и организации'), findsOneWidget);

    await tester.tap(find.byTooltip('Профиль и организации'));
    await tester.pumpAndSettle();

    expect(find.text('Организация'), findsOneWidget);
    expect(find.text('СТРОЙ-ТУР'), findsNWidgets(2));
    expect(find.text('Вторая организация'), findsOneWidget);
  });

  testWidgets('выбор объекта помещается на компактном экране', (tester) async {
    tester.view.physicalSize = const Size(270, 460);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      buildScreen(projectState: _TestProjectsNotifier.pending()),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('Профиль и организации'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Нет доступных объектов'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.text('Нет доступных объектов'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('выход с выбора объекта требует подтверждения', (tester) async {
    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.logout_rounded));
    await tester.pumpAndSettle();

    expect(authNotifier.logoutCalls, 0);
    expect(find.text('Выйти из аккаунта?'), findsOneWidget);
    expect(
      find.textContaining('фото с неподтверждённым результатом будут удалены'),
      findsOneWidget,
    );
    expect(find.text('Остаться'), findsOneWidget);

    await tester.tap(find.text('Остаться'));
    await tester.pumpAndSettle();

    expect(authNotifier.logoutCalls, 0);
    expect(find.text('Выйти из аккаунта?'), findsNothing);

    await tester.tap(find.byIcon(Icons.logout_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выйти и удалить'));
    await tester.pumpAndSettle();

    expect(authNotifier.logoutCalls, 1);
  });

  testWidgets('выбор объекта из отдельного маршрута возвращает назад', (
    tester,
  ) async {
    await tester.pumpWidget(buildRoutedScreen());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Открыть выбор объекта'));
    await tester.pumpAndSettle();

    expect(find.text('Выберите объект для работы'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(find.byIcon(Icons.logout_rounded), findsNothing);

    await tester.tap(find.text('Строительство склада Литер А'));
    await tester.pumpAndSettle();

    expect(projectsNotifier.state.selectedProject?.serverId, 15);
    expect(find.text('Открыть выбор объекта'), findsOneWidget);
    expect(find.text('Выберите объект для работы'), findsNothing);
  });

  testWidgets('пустой список загружается один раз и дает ручное обновление', (
    tester,
  ) async {
    final notifier = _TestProjectsNotifier.pending();

    await tester.pumpWidget(buildScreen(projectState: notifier));
    await tester.pumpAndSettle();

    expect(notifier.loadCalls, 1);
    expect(notifier.repository.fetchCalls, 1);
    expect(find.text('Нет доступных объектов'), findsOneWidget);
    expect(find.text('Обновить список'), findsOneWidget);

    await tester.pump();

    expect(notifier.loadCalls, 1);
    expect(notifier.repository.fetchCalls, 1);

    await tester.tap(find.text('Обновить список'));
    await tester.pumpAndSettle();

    expect(notifier.loadCalls, 2);
    expect(notifier.repository.fetchCalls, 2);
  });

  testWidgets('ошибка загрузки проекта не показывает технический текст', (
    tester,
  ) async {
    final notifier = _TestProjectsNotifier.pending(
      failure: Exception('DioException payload constraint'),
    );

    await tester.pumpWidget(buildScreen(projectState: notifier));
    await tester.pumpAndSettle();

    expect(find.text('Не удалось загрузить объекты'), findsOneWidget);
    expect(
      find.text('Не удалось выполнить действие. Попробуйте еще раз.'),
      findsOneWidget,
    );
    final headerBottom = tester.getBottomLeft(find.text('Объект не выбран')).dy;
    final errorTop =
        tester.getTopLeft(find.text('Не удалось загрузить объекты')).dy;
    expect(errorTop - headerBottom, lessThan(140));
    expect(find.textContaining('DioException'), findsNothing);
    expect(find.textContaining('payload'), findsNothing);
  });

  testWidgets(
    'ошибка и повтор остаются после потери online-подтверждения сессии',
    (tester) async {
      final user = _user();
      const identity = AuthSessionIdentity(
        userId: 1,
        organizationId: 10,
        sessionId: 'session-1',
      );
      final auth = _TestAuthNotifier(
        user,
        sessionIdentity: identity,
        isOnlineVerified: true,
      );
      final repository = _OfflineThenEmptyProjectsRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => auth),
            bimOfflineServiceProvider.overrideWith(
              (ref) async => _TestBimOfflineService(),
            ),
            projectsRepositoryProvider.overrideWithValue(repository),
            secureStorageProvider.overrideWith(
              (ref) => _TestSecureStorageService(),
            ),
          ],
          child: MaterialApp(
            theme: MostTheme.lightTheme,
            home: const ProjectSelectionScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(repository.fetchCalls, 1);
      expect(find.text('Не удалось загрузить объекты'), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);

      auth.updateAuthState(
        AuthAuthenticated(
          user,
          sessionIdentity: const AuthSessionIdentity(
            userId: 1,
            organizationId: 10,
            sessionId: 'session-1',
          ),
          isOnlineVerified: false,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Не удалось загрузить объекты'), findsOneWidget);
      expect(find.text('Повторить'), findsOneWidget);
      expect(repository.fetchCalls, 1);

      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();

      expect(repository.fetchCalls, 2);
      expect(find.text('Нет доступных объектов'), findsOneWidget);
    },
  );

  testWidgets('список объектов обновляется после смены организации', (
    tester,
  ) async {
    final user = _user();
    const identity = AuthSessionIdentity(
      userId: 1,
      organizationId: 10,
      sessionId: 'session-1',
    );
    final auth = _TestAuthNotifier(user, sessionIdentity: identity);
    final repository = _OrganizationSwitchProjectsRepository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => auth),
          bimOfflineServiceProvider.overrideWith(
            (ref) async => _TestBimOfflineService(),
          ),
          projectsRepositoryProvider.overrideWithValue(repository),
          secureStorageProvider.overrideWith(
            (ref) => _TestSecureStorageService(),
          ),
        ],
        child: MaterialApp(
          theme: MostTheme.lightTheme,
          home: const ProjectSelectionScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(repository.fetchCalls, 1);
    expect(find.text('Строительство склада Литер А'), findsOneWidget);

    final nextUser = _user()..currentOrganizationId = 11;
    auth.updateAuthState(
      AuthAuthenticated(
        nextUser,
        sessionIdentity: const AuthSessionIdentity(
          userId: 1,
          organizationId: 11,
          sessionId: 'session-1',
        ),
        isOnlineVerified: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(repository.fetchCalls, 2);
    expect(find.text('Объект второй организации'), findsOneWidget);
    expect(find.text('Строительство склада Литер А'), findsNothing);
  });

  testWidgets('карточка объекта имеет единое доступное действие', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    const expectedLabel =
        'Выбранный объект. Строительство склада Литер А. '
        'Адрес: 420054, Респ Татарстан, г Казань. Роль: Владелец';

    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    final node = tester.getSemantics(find.bySemanticsLabel(expectedLabel));
    expect(
      node,
      matchesSemantics(
        label: expectedLabel,
        hasEnabledState: true,
        isEnabled: true,
        hasSelectedState: true,
        isSelected: true,
        isButton: true,
        hasTapAction: true,
      ),
    );

    semantics.dispose();
  });
}

User _user() {
  return User()
    ..serverId = 1
    ..email = 'foreman@test.local'
    ..name = 'Иван Иванов'
    ..currentOrganizationId = 10
    ..organizationName = 'СТРОЙ-ТУР'
    ..organizationsJson = '[{"id":10,"name":"СТРОЙ-ТУР"}]'
    ..roles = ['owner']
    ..permissionsJson = '{}';
}

Project _project() {
  return Project()
    ..serverId = 15
    ..name = 'Строительство склада Литер А'
    ..address = '420054, Респ Татарстан, г Казань'
    ..myRole = 'Владелец';
}

Project _otherProject() {
  return Project()
    ..serverId = 16
    ..name = 'Объект второй организации'
    ..address = '420000, Казань'
    ..myRole = 'Владелец';
}
