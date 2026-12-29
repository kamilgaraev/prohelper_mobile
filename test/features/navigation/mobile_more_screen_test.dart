import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/storage/secure_storage_service.dart';
import 'package:prohelpers_mobile/core/theme/pro_theme.dart';
import 'package:prohelpers_mobile/core/widgets/pro_surface.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_repository.dart';
import 'package:prohelpers_mobile/features/auth/data/user_model.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/design_management/offline/bim_offline_provider.dart';
import 'package:prohelpers_mobile/features/design_management/offline/bim_offline_service.dart';
import 'package:prohelpers_mobile/features/modules/data/mobile_module_model.dart';
import 'package:prohelpers_mobile/features/modules/data/modules_repository.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_hub_repository.dart';
import 'package:prohelpers_mobile/features/organization_services/data/document_processing_models.dart';
import 'package:prohelpers_mobile/features/organization_services/data/organization_services_repository.dart';
import 'package:prohelpers_mobile/features/organization_services/data/service_credit_models.dart';
import 'package:prohelpers_mobile/features/organization_services/presentation/document_processing_screen.dart';
import 'package:prohelpers_mobile/features/organization_services/presentation/service_credit_balance_screen.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/navigation/presentation/mobile_more_screen.dart';

import '../../helpers/mobile_integration_test_helpers.dart';

class _TestSecureStorageService extends SecureStorageService {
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
  _TestAuthNotifier(this._user)
    : super(_TestAuthRepository(), _TestSecureStorageService()) {
    state = AuthAuthenticated(_user);
  }

  final User _user;
  int logoutCalls = 0;

  @override
  Future<void> checkAuth() async {
    state = AuthAuthenticated(_user);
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
  _TestProjectsRepository() : super(Dio());

  @override
  Future<List<Project>> fetchProjects() async => const [];
}

class _TestProjectsNotifier extends ProjectsNotifier {
  _TestProjectsNotifier(Project project) : super(_TestProjectsRepository()) {
    initialProject = project;
    state = ProjectsState(
      isLoading: false,
      projects: [project],
      selectedProject: project,
      error: null,
    );
  }

  late final Project initialProject;
  int clearSelectionCalls = 0;

  @override
  void clearSelection() {
    clearSelectionCalls += 1;
    super.clearSelection();
  }
}

class _TestModulesRepository extends ModulesRepository {
  _TestModulesRepository() : super(Dio());

  @override
  Future<List<MobileModuleModel>> fetchModules({int? projectId}) async =>
      const [];
}

class _TestModulesNotifier extends ModulesNotifier {
  _TestModulesNotifier([List<MobileModuleModel> modules = const []])
    : super(_TestModulesRepository(), canLoad: false) {
    state = ModulesState(isLoading: false, modules: modules, error: null);
  }
}

class _TestOrganizationServices extends OrganizationServicesRepository {
  _TestOrganizationServices() : super(Dio());
  int statusCalls = 0;
  int balanceCalls = 0;
  int historyCalls = 0;

  @override
  Future<DocumentProcessingStatus> fetchDocumentProcessing({
    CancelToken? cancelToken,
  }) async {
    statusCalls++;
    return const DocumentProcessingStatus(
      statusAvailable: true,
      documentCoverage: {'total': 4, 'ready': 2},
      archiveScan: DocumentArchiveScan(
        expected: 4,
        scanned: 4,
        processing: false,
      ),
      canManageSettings: false,
      coverageComplete: true,
      processing: false,
    );
  }

  @override
  Future<ServiceCreditsBalance> fetchCreditsBalance() async {
    balanceCalls++;
    return const ServiceCreditsBalance(
      organizationName: 'Тест Строй',
      unit: 'ед. МОСТ',
      base: '20.00',
      purchased: '10.00',
      reserved: '1.00',
      available: '29.00',
    );
  }

  @override
  Future<ServiceCreditsPage<Map<String, dynamic>>> fetchCreditHistory({
    int page = 1,
  }) async {
    historyCalls++;
    return const ServiceCreditsPage(
      items: [
        {
          'operation': 'charge',
          'amount_minor': 100,
          'created_at': '2026-12-20',
        },
      ],
    );
  }
}

void main() {
  late _TestAuthNotifier authNotifier;
  late _TestProjectsNotifier projectsNotifier;

  void usePhoneViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget buildScreen({
    String? avatarUrl,
    List<MobileModuleModel> modules = const [],
    OrganizationServicesRepository? organizationServices,
    KnowledgeHubRepository? knowledgeRepository,
  }) {
    final user =
        User()
          ..serverId = 1
          ..email = 'foreman@test.local'
          ..name = 'Иван Иванов'
          ..currentOrganizationId = 10
          ..organizationName = 'Тест Строй'
          ..organizationsJson = '[{"id":10,"name":"Тест Строй"}]'
          ..roles = ['foreman']
          ..permissionsJson = '{}'
          ..avatarUrl = avatarUrl;

    final project =
        Project()
          ..serverId = 15
          ..name = 'Строительство склада Литер А'
          ..address = '420054, Респ Татарстан, г Казань'
          ..myRole = 'Прораб';

    authNotifier = _TestAuthNotifier(user);
    projectsNotifier = _TestProjectsNotifier(project);

    return ProviderScope(
      overrides: [
        authProvider.overrideWith((ref) => authNotifier),
        bimOfflineServiceProvider.overrideWith(
          (ref) async => _TestBimOfflineService(),
        ),
        projectsProvider.overrideWith((ref) => projectsNotifier),
        modulesProvider.overrideWith((ref) => _TestModulesNotifier(modules)),
        if (knowledgeRepository != null)
          knowledgeHubRepositoryProvider.overrideWithValue(knowledgeRepository),
        if (organizationServices != null)
          organizationServicesRepositoryProvider.overrideWithValue(
            organizationServices,
          ),
      ],
      child: MaterialApp(
        theme: MostTheme.lightTheme,
        home: const MobileMoreScreen(),
      ),
    );
  }

  testWidgets('карточка объекта во вкладке еще остается компактной', (
    tester,
  ) async {
    usePhoneViewport(tester);
    final semantics = tester.ensureSemantics();

    try {
      await tester.pumpWidget(buildScreen());
      await tester.pumpAndSettle();

      const semanticLabel =
          'Сменить текущий объект: Строительство склада Литер А. '
          'Адрес: 420054, Респ Татарстан, г Казань';
      final projectSurface = find.byKey(
        const ValueKey('more_project_context_surface'),
      );
      final projectInkWell =
          find
              .descendant(of: projectSurface, matching: find.byType(InkWell))
              .first;

      expect(find.text('Сменить'), findsOneWidget);
      expect(find.text('Сменить объект'), findsNothing);
      expect(find.bySemanticsLabel(semanticLabel), findsOneWidget);
      expect(tester.getSize(projectInkWell).height, lessThanOrEqualTo(132));

      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await tester.tap(find.text('Сменить'));
      await tester.pumpAndSettle();

      expect(find.text('Выберите объект для работы'), findsOneWidget);
      expect(projectsNotifier.clearSelectionCalls, 0);
      expect(
        projectsNotifier.state.selectedProject,
        projectsNotifier.initialProject,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('карточка объекта читается на узком экране с крупным шрифтом', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(274, 488);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
        child: buildScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.text('Строительство склада Литер А')).width,
      greaterThan(120),
    );
    expect(find.text('Сменить'), findsOneWidget);
  });

  testWidgets('вкладка Я содержит профиль и настройки', (tester) async {
    usePhoneViewport(tester);
    await tester.pumpWidget(
      buildScreen(
        modules: const [
          MobileModuleModel(
            slug: 'contract-management',
            title: 'Договоры',
            description: 'Договоры и контрагенты',
            icon: 'contract',
            supportedOnMobile: true,
            order: 1,
            route: 'contract_management',
          ),
          MobileModuleModel(
            slug: 'catalog-management',
            title: 'Справочники',
            description: 'Данные компании',
            icon: 'catalog',
            supportedOnMobile: true,
            order: 2,
            route: 'catalog_management',
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.ancestor(of: find.text('Помощь'), matching: find.byType(ProSurface)),
      findsOneWidget,
    );
    expect(find.text('Управление'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Аккаунт'),
      300,
      scrollable: find.byType(Scrollable).first,
    );

    expect(
      find.ancestor(
        of: find.text('Аккаунт'),
        matching: find.byType(ProSurface),
      ),
      findsOneWidget,
    );
    expect(find.text('Тема'), findsOneWidget);
    expect(find.text('Операции'), findsOneWidget);
  });

  testWidgets(
    'сервисы организации доступны из оболочки по существующему модулю',
    (tester) async {
      usePhoneViewport(tester);
      final services = _TestOrganizationServices();
      await tester.pumpWidget(buildScreen(organizationServices: services));
      await tester.pumpAndSettle();
      expect(find.text('Сервисы организации'), findsNothing);
      expect(services.statusCalls, 0);
      expect(services.balanceCalls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        buildScreen(
          organizationServices: services,
          modules: const [
            MobileModuleModel(
              slug: 'ai-assistant',
              title: 'Помощник МОСТ',
              description: '',
              icon: 'grid',
              supportedOnMobile: true,
              order: 0,
              route: 'ai_assistant',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Сервисы организации'), findsOneWidget);
      expect(find.text('База знаний'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Обработка документов'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Обработка документов'));
      await tester.pumpAndSettle();
      expect(find.byType(DocumentProcessingScreen), findsOneWidget);
      expect(find.text('Документы: готовы 2 из 4'), findsOneWidget);
      expect(find.text('Сохранить лимит'), findsNothing);
      expect(services.statusCalls, 1);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Баланс сервисов'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Баланс сервисов'));
      await tester.pumpAndSettle();
      expect(find.byType(ServiceCreditBalanceScreen), findsOneWidget);
      expect(
        find.text('Единицы сервисов организации и история операций.'),
        findsOneWidget,
      );
      expect(find.text('Доступно: 29.00 ед. МОСТ'), findsOneWidget);
      expect(services.balanceCalls, 1);
      await tester.ensureVisible(find.text('Журнал операций'));
      await tester.tap(find.text('Журнал операций'));
      await tester.pumpAndSettle();
      expect(find.text('Списание'), findsOneWidget);
      expect(services.historyCalls, 1);
    },
  );

  testWidgets('обычная База знаний открывается из вкладки Я без генерации', (
    tester,
  ) async {
    usePhoneViewport(tester);
    final queue =
        TestDioResponseQueue()..respond('GET', '/knowledge-hub/articles', {
          'success': true,
          'data': [
            {'id': 1, 'slug': 'fixture', 'title': 'Инструкция МОСТ'},
          ],
        });
    await tester.pumpWidget(
      buildScreen(
        knowledgeRepository: KnowledgeHubRepository(queue.buildDio()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('База знаний'));
    await tester.tap(find.text('База знаний'));
    await tester.pumpAndSettle();
    expect(find.text('Инструкция МОСТ'), findsOneWidget);
    expect(find.text('Поиск статей'), findsOneWidget);
    expect(queue.requests, hasLength(1));
    expect(queue.requests.single.method, 'GET');
    expect(queue.requests.single.path, '/knowledge-hub/articles');
  });

  testWidgets('подтверждает выход перед завершением сессии', (tester) async {
    usePhoneViewport(tester);
    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.text('Выйти'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await Scrollable.ensureVisible(
      tester.element(find.text('Выйти')),
      alignment: 0.2,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выйти'));
    await tester.pumpAndSettle();

    expect(authNotifier.logoutCalls, 0);
    expect(find.text('Выйти из аккаунта?'), findsOneWidget);
    expect(
      find.textContaining('фото с неподтверждённым результатом будут удалены'),
      findsOneWidget,
    );
    expect(find.text('Остаться'), findsOneWidget);
    expect(find.text('Выйти и удалить'), findsOneWidget);

    await tester.tap(find.text('Остаться'));
    await tester.pumpAndSettle();

    expect(authNotifier.logoutCalls, 0);
    expect(find.text('Выйти из аккаунта?'), findsNothing);

    await tester.tap(find.text('Выйти'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выйти и удалить'));
    await tester.pumpAndSettle();

    expect(authNotifier.logoutCalls, 1);
  });

  testWidgets('профиль не показывает пустую кнопку настроек', (tester) async {
    usePhoneViewport(tester);
    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Иван Иванов').first);
    await tester.pumpAndSettle();

    expect(find.text('Настройки'), findsNothing);
  });

  testWidgets('профильный лист озвучивает затемнение как закрытие профиля', (
    tester,
  ) async {
    usePhoneViewport(tester);
    final semantics = tester.ensureSemantics();

    try {
      await tester.pumpWidget(buildScreen());
      await tester.pumpAndSettle();

      await tester.tap(find.text('Иван Иванов').first);
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Закрыть профиль'), findsOneWidget);
      expect(find.bySemanticsLabel('Маска'), findsNothing);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets(
    'профиль показывает инициалы вместо серверного аватара-заглушки',
    (tester) async {
      usePhoneViewport(tester);
      await tester.pumpWidget(
        buildScreen(
          avatarUrl: 'https://api.1мост.рф/images/default-avatar.png',
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Иван Иванов').first);
      await tester.pumpAndSettle();

      final profileAvatar = tester
          .widgetList<CircleAvatar>(find.byType(CircleAvatar))
          .singleWhere((avatar) => avatar.radius == 32);

      expect(profileAvatar.backgroundImage, isNull);
      expect(
        profileAvatar.child,
        isA<Text>().having((text) => text.data, 'data', 'ИИ'),
      );
    },
  );

  testWidgets('смена объекта из профиля открывает выбор без сброса текущего', (
    tester,
  ) async {
    usePhoneViewport(tester);
    await tester.pumpWidget(buildScreen());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Иван Иванов').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сменить объект').last);
    await tester.pumpAndSettle();

    expect(find.text('Выберите объект для работы'), findsOneWidget);
    expect(projectsNotifier.clearSelectionCalls, 0);
    expect(
      projectsNotifier.state.selectedProject,
      projectsNotifier.initialProject,
    );
  });

  testWidgets(
    'профильная карточка озвучивает действие без аватарных инициалов',
    (tester) async {
      usePhoneViewport(tester);
      final semantics = tester.ensureSemantics();

      try {
        await tester.pumpWidget(buildScreen());
        await tester.pumpAndSettle();

        expect(
          find.bySemanticsLabel(
            'Открыть профиль: Иван Иванов, foreman@test.local',
          ),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('ИИ'), findsNothing);
      } finally {
        semantics.dispose();
      }
    },
  );
}
