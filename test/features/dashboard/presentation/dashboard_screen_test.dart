import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/models/user_context.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/services/permission_service.dart';
import 'package:prohelpers_mobile/core/storage/secure_storage_service.dart';
import 'package:prohelpers_mobile/core/widgets/industrial_card.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_repository.dart';
import 'package:prohelpers_mobile/features/auth/data/user_model.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/dashboard/data/dashboard_repository.dart';
import 'package:prohelpers_mobile/features/dashboard/data/dashboard_widget_model.dart';
import 'package:prohelpers_mobile/features/dashboard/presentation/controllers/dashboard_controller.dart';
import 'package:prohelpers_mobile/features/dashboard/presentation/dashboard_screen.dart';
import 'package:prohelpers_mobile/features/most_assistant/presentation/most_assistant_home_screen.dart';
import 'package:prohelpers_mobile/features/notifications/data/notification_model.dart';
import 'package:prohelpers_mobile/features/notifications/data/notifications_repository.dart';
import 'package:prohelpers_mobile/features/modules/data/mobile_module_model.dart';
import 'package:prohelpers_mobile/features/modules/data/modules_repository.dart';
import 'package:prohelpers_mobile/features/project_management/presentation/project_management_screen.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';

import '../../../helpers/mobile_integration_test_helpers.dart';

class _NavigatorPushObserver extends NavigatorObserver {
  int pushCount = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushCount += 1;
    super.didPush(route, previousRoute);
  }
}

class _TestSecureStorageService extends SecureStorageService {
  @override
  Future<String?> getToken() async => null;

  @override
  Future<void> saveToken(String token) async {}

  @override
  Future<void> clearToken() async {}
}

class _TestAuthRepository extends AuthRepository {
  _TestAuthRepository() : super(Dio(), _TestSecureStorageService());
}

class _TestAuthNotifier extends AuthNotifier {
  _TestAuthNotifier(User user)
    : super(_TestAuthRepository(), _TestSecureStorageService()) {
    state = AuthAuthenticated(user);
  }

  @override
  Future<void> checkAuth() async {}
}

class _TestProjectsRepository extends ProjectsRepository {
  _TestProjectsRepository() : super(Dio());

  @override
  Future<List<Project>> fetchProjects() async => const [];
}

class _TestProjectsNotifier extends ProjectsNotifier {
  _TestProjectsNotifier(Project project) : super(_TestProjectsRepository()) {
    state = ProjectsState(
      isLoading: false,
      projects: [project],
      selectedProject: project,
      error: null,
    );
  }
}

class _TestDashboardRepository extends DashboardRepository {
  _TestDashboardRepository(this._widgets) : super(Dio());

  final List<DashboardWidgetModel> _widgets;

  @override
  Future<List<DashboardWidgetModel>> fetchWidgets() async => _widgets;
}

class _TestDashboardController extends DashboardController {
  _TestDashboardController(List<DashboardWidgetModel> widgets)
    : super(_TestDashboardRepository(widgets), canLoad: false) {
    state = DashboardState(isLoading: false, widgets: widgets, error: null);
  }
}

class _TestModulesNotifier extends ModulesNotifier {
  _TestModulesNotifier() : super(ModulesRepository(Dio()), canLoad: false) {
    state = ModulesState(
      isLoading: false,
      modules: const [
        MobileModuleModel(
          slug: 'project-management',
          title: 'Управление проектом',
          description: '',
          icon: 'project',
          supportedOnMobile: true,
          order: 1,
          route: 'project-management',
        ),
      ],
      error: null,
    );
  }
}

class _TestNotificationsRepository extends NotificationsRepository {
  _TestNotificationsRepository({this.unreadCount = 0}) : super(Dio());

  final int unreadCount;

  @override
  Future<NotificationsPageResult> fetchNotifications({
    int page = 1,
    int perPage = 20,
    NotificationFilter filter = NotificationFilter.all,
  }) async {
    return NotificationsPageResult(
      items: const [],
      currentPage: page,
      lastPage: page,
      perPage: perPage,
      total: 0,
    );
  }

  @override
  Future<int> fetchUnreadCount() async => unreadCount;
}

void main() {
  User buildUser() {
    final user =
        User()
          ..serverId = 1
          ..email = 'foreman@test.local'
          ..name = 'Иван Прораб'
          ..currentOrganizationId = 10
          ..organizationName = 'Тест Строй'
          ..organizationsJson = '[]'
          ..roles = ['foreman']
          ..permissionsJson = '{}';

    return user;
  }

  Project buildProject() {
    return Project()
      ..serverId = 15
      ..name = 'Дом 300м Царево'
      ..address = 'Лесная улица, 15'
      ..myRole = 'Прораб';
  }

  List<DashboardWidgetModel> buildWidgets() {
    final updatedAt = DateTime.parse('2026-05-21T10:00:00+03:00');

    return [
      DashboardWidgetModel(
        slug: 'project_overview',
        title: 'Обзор объекта',
        status: DashboardWidgetStatus.active,
        primaryMetric: const DashboardMetric(label: 'Разделов', value: 12),
        secondaryMetric: const DashboardMetric(label: 'Ролей', value: 1),
        route: 'project_selection',
        updatedAt: updatedAt,
      ),
      DashboardWidgetModel(
        slug: 'quality_control',
        title: 'Контроль качества',
        status: DashboardWidgetStatus.attention,
        primaryMetric: const DashboardMetric(label: 'Открыто', value: 4),
        secondaryMetric: const DashboardMetric(label: 'Просрочено', value: 1),
        route: 'quality-control',
        updatedAt: updatedAt,
      ),
      DashboardWidgetModel(
        slug: 'warehouse',
        title: 'Склад',
        status: DashboardWidgetStatus.ok,
        primaryMetric: const DashboardMetric(label: 'Складов', value: 2),
        secondaryMetric: const DashboardMetric(
          label: 'Низкий остаток',
          value: 0,
        ),
        route: 'warehouse',
        updatedAt: updatedAt,
      ),
    ];
  }

  Widget createWidget({
    NavigatorObserver? navigatorObserver,
    int unreadCount = 0,
  }) {
    final user = buildUser();
    final project = buildProject();
    final widgets = buildWidgets();

    return ProviderScope(
      overrides: [
        authProvider.overrideWith((ref) => _TestAuthNotifier(user)),
        projectsProvider.overrideWith((ref) => _TestProjectsNotifier(project)),
        dashboardControllerProvider.overrideWith(
          (ref) => _TestDashboardController(widgets),
        ),
        modulesProvider.overrideWith((ref) => _TestModulesNotifier()),
        notificationsRepositoryProvider.overrideWith(
          (ref) => _TestNotificationsRepository(unreadCount: unreadCount),
        ),
        activeModulesProvider.overrideWith((ref) {
          return {
            AppModule.basicWarehouse,
            AppModule.qualityControl,
            AppModule.aiAssistant,
          };
        }),
        permissionServiceProvider.overrideWith((ref) {
          return PermissionService(
            context: UserContext.field,
            activeModules: {
              AppModule.basicWarehouse,
              AppModule.qualityControl,
              AppModule.aiAssistant,
            },
          );
        }),
      ],
      child: MaterialApp(
        navigatorObservers: [if (navigatorObserver != null) navigatorObserver],
        home: const DashboardScreen(),
      ),
    );
  }

  testWidgets('показывает карточки из backend-контракта', (tester) async {
    await tester.pumpWidget(createWidget());
    await tester.pump();

    expect(find.text('Текущий объект'), findsOneWidget);
    expect(find.text('ДОМ 300М ЦАРЕВО'), findsOneWidget);
    expect(find.text('Обзор объекта'), findsOneWidget);
    expect(find.text('Контроль качества'), findsOneWidget);
    expect(find.text('Склад'), findsOneWidget);
    expect(find.text('Открыто'), findsOneWidget);
    expect(find.text('Просрочено'), findsOneWidget);
    expect(find.text('Складов'), findsOneWidget);
    expect(find.text('Низкий остаток'), findsOneWidget);
    expect(find.text('Помощник МОСТ'), findsNothing);
  });

  testWidgets('карточка обзора объекта открывает управление проектом', (
    tester,
  ) async {
    final observer = _NavigatorPushObserver();

    await tester.pumpWidget(createWidget(navigatorObserver: observer));
    await tester.pump();

    final overviewCard = find.ancestor(
      of: find.text('Обзор объекта'),
      matching: find.byType(IndustrialCard),
    );

    expect(overviewCard, findsOneWidget);

    observer.pushCount = 0;
    await tester.tap(overviewCard);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(observer.pushCount, 1);
    expect(find.byType(ProjectManagementScreen), findsOneWidget);
  });

  testWidgets(
    'карточка МОСТ открывает новый список диалогов через реестр маршрутов',
    (tester) async {
      final responses =
          TestDioResponseQueue()..respond(
            'GET',
            '/most-assistant/conversations',
            {'success': true, 'data': []},
          );
      final widgets = [
        DashboardWidgetModel.fromJson({
          'slug': 'ai_assistant',
          'title': 'Ассистент',
          'status': 'active',
          'primary_metric': {'label': 'Диалогов', 'value': 7},
          'secondary_metric': {'label': 'За 7 дней', 'value': 2},
          'route': 'ai_assistant',
          'updated_at': '2026-12-20T22:00:00Z',
        }),
      ];
      await pumpMostWidget(
        tester,
        const DashboardScreen(),
        overrides: mostCoreOverrides(
          selectedProject: MostTestData.project(),
          dashboardWidgets: widgets,
          dio: responses.buildDio(),
          modulePermissions: {
            AppModule.aiAssistant: {'ai_assistant.chat'},
          },
        ),
      );
      final card = find.text('Ассистент');
      expect(card, findsOneWidget);
      expect(find.text('Диалогов'), findsOneWidget);
      expect(find.text('За 7 дней'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      await tester.ensureVisible(card);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.byType(MostAssistantHomeScreen), findsOneWidget);
      expect(find.text('Здесь появятся ваши диалоги.'), findsOneWidget);
      expect(find.text('Баланс сервисов'), findsNothing);
      expect(
        responses.requests.where(
          (request) =>
              request.method == 'GET' &&
              request.path == '/most-assistant/conversations',
        ),
        hasLength(1),
      );
      expect(
        responses.requests.where(
          (request) => request.path.startsWith('/ai-assistant/'),
        ),
        isEmpty,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(DashboardScreen), findsOneWidget);
    },
  );

  testWidgets('кнопка уведомлений сообщает действие и количество', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();

    try {
      await tester.pumpWidget(createWidget(unreadCount: 3));
      await tester.pumpAndSettle();

      expect(
        find.bySemanticsLabel('Открыть уведомления, непрочитанных: 3'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('3'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });
}
