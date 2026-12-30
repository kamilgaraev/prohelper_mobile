import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/site_request_creation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_provider.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_session_identity.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_detail_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_detail_screen.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_outbox_screen.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_service.dart';
import 'package:prohelpers_mobile/core/storage/entity_snapshot_store.dart';
import 'package:prohelpers_mobile/core/widgets/pro_card.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_hub_repository.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/domain/knowledge_hub_provider.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_requests_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_requests_scope.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_form_screen.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_requests_screen.dart';

import 'package:prohelpers_mobile/features/site_requests/data/site_requests_snapshot_adapter.dart';
import '../../../helpers/memory_entity_snapshot_store.dart';
import '../../../helpers/mobile_integration_test_helpers.dart';

class _CachedSearchRepository extends SiteRequestsRepository {
  _CachedSearchRepository() : super(Dio());

  final reply = Completer<List<Map<String, dynamic>>>();
  bool waitForNetwork = false;

  Map<String, dynamic> row(int id, String surname) => {
    'id': id,
    'project_id': 15,
    'title': 'Заявка на щебень №$id',
    'assigned_to': id + 20,
    'assigned_user': {'id': id + 20, 'name': surname},
    'status': 'pending',
    'status_label': 'На согласовании',
    'priority': 'medium',
    'priority_label': 'Средний',
    'request_type': 'material_request',
    'request_type_label': 'Материалы',
    'created_at': '2026-03-14T10:00:00Z',
  };

  @override
  Future<List<Map<String, dynamic>>> fetchSiteRequestPayloads({
    int page = 1,
    int perPage = 20,
    String? status,
    int? projectId,
    String? search,
    bool urgentOnly = false,
    int? assignedUserId,
    String? requestType,
    DateTime? requiredFrom,
    DateTime? requiredTo,
    SiteRequestsScope scope = SiteRequestsScope.own,
  }) async {
    if (waitForNetwork) return reply.future;
    return [
      row(1, 'Лосев Андрей'),
      row(2, 'Вадим Лосев'),
      row(3, 'Олег Берестов'),
    ];
  }
}

class _FakeProjectsRepository extends ProjectsRepository {
  _FakeProjectsRepository() : super(Dio());

  @override
  Future<List<Project>> fetchProjects() async => const [];
}

class _FakeProjectsNotifier extends ProjectsNotifier {
  _FakeProjectsNotifier(Project? project) : super(_FakeProjectsRepository()) {
    state = ProjectsState(
      isLoading: false,
      projects: project == null ? const [] : [project],
      selectedProject: project,
      error: null,
    );
  }

  @override
  void selectProject(Project? project) {
    state = ProjectsState(
      isLoading: false,
      projects: project == null ? const [] : [project],
      selectedProject: project,
      error: null,
    );
  }
}

class _FakeSiteRequestsRepository extends SiteRequestsRepository {
  _FakeSiteRequestsRepository() : super(Dio());

  @override
  Future<List<SiteRequestModel>> fetchSiteRequests({
    int page = 1,
    int perPage = 20,
    String? status,
    int? projectId,
    String? search,
    bool urgentOnly = false,
    int? assignedUserId,
    String? requestType,
    DateTime? requiredFrom,
    DateTime? requiredTo,
    SiteRequestsScope scope = SiteRequestsScope.own,
  }) async {
    return _requests;
  }
}

class _SearchFlowSiteRequestsRepository extends SiteRequestsRepository {
  _SearchFlowSiteRequestsRepository(
    this.requests, {
    this.offlineSearch = false,
    this.delaySearch = false,
  }) : super(Dio());

  final List<SiteRequestModel> requests;
  final bool offlineSearch;
  final bool delaySearch;
  final searches = <String?>[];
  final firstPageQueries = <String?>[];
  final delayedSearch = Completer<List<SiteRequestModel>>();

  @override
  Future<List<SiteRequestModel>> fetchSiteRequests({
    int page = 1,
    int perPage = 20,
    String? status,
    int? projectId,
    String? search,
    bool urgentOnly = false,
    int? assignedUserId,
    String? requestType,
    DateTime? requiredFrom,
    DateTime? requiredTo,
    SiteRequestsScope scope = SiteRequestsScope.own,
  }) {
    searches.add(search);
    if (page == 1) firstPageQueries.add(search);
    if (search == null) {
      return Future.value(requests);
    }
    if (offlineSearch) {
      return Future.error(const ApiException('Нет связи.'));
    }
    if (delaySearch) {
      return delayedSearch.future;
    }
    return Future.value(
      requests
          .where(
            (request) =>
                request.title.toLowerCase().contains(search.toLowerCase()),
          )
          .toList(),
    );
  }
}

class _FakeSiteRequestsNotifier extends SiteRequestsNotifier {
  _FakeSiteRequestsNotifier({
    required List<SiteRequestModel> requests,
    required SiteRequestsScope scope,
    bool permissionDenied = false,
    String? error,
    bool isLoading = false,
    bool fromCache = false,
    bool hasDirtyLocal = false,
  }) : super(
         _FakeSiteRequestsRepository(),
         initialProjectId: 15,
         initialScope: scope,
       ) {
    state = SiteRequestsState(
      isLoading: isLoading,
      requests: requests,
      currentPage: 2,
      hasMore: false,
      permissionDenied: permissionDenied,
      error: error,
      fromCache: fromCache,
      hasDirtyLocal: hasDirtyLocal,
      statusFilter: null,
      projectFilter: 15,
      scope: scope,
    );
  }

  void publishRequests(List<SiteRequestModel> requests) {
    state = state.copyWith(
      requests: requests,
      isLoading: false,
      fromCache: false,
    );
  }

  final statusChanges = <(int, String, String?)>[];
  bool failNextStatusChange = false;
  Completer<void>? pendingStatusChange;

  void markRefreshing() {
    state = state.copyWith(isLoading: true);
  }

  @override
  Future<void> loadRequests({bool refresh = false}) async {}

  @override
  Future<void> changeStatus(
    int requestId,
    String status, {
    String? notes,
  }) async {
    statusChanges.add((requestId, status, notes));
    final pending = pendingStatusChange;
    pendingStatusChange = null;
    if (pending != null) await pending.future;
    if (failNextStatusChange) {
      failNextStatusChange = false;
      throw const ApiException('Нет подключения. Повторите попытку.');
    }
  }
}

final _requests = [
  _buildRequest(
    serverId: 1001,
    title: 'Срочно нужен бетон',
    status: 'pending',
    statusLabel: 'На согласовании',
    priority: 'urgent',
    priorityLabel: 'Срочно',
    requestType: 'material_request',
    requestTypeLabel: 'Материалы',
    materialName: 'Бетон М300',
    materialQuantity: 12,
    materialUnit: 'м3',
    createdAt: DateTime(2026, 3, 14),
  ),
  _buildRequest(
    serverId: 1002,
    title: 'Вывод бригады каменщиков',
    status: 'in_progress',
    statusLabel: 'В работе',
    priority: 'medium',
    priorityLabel: 'Средний',
    requestType: 'personnel_request',
    requestTypeLabel: 'Персонал',
    personnelTypeLabel: 'Каменщики',
    personnelCount: 6,
    createdAt: DateTime(2026, 3, 13),
  ),
  _buildRequest(
    serverId: 1003,
    title: 'Автокран на разгрузку',
    status: 'completed',
    statusLabel: 'Закрыта',
    priority: 'low',
    priorityLabel: 'Низкий',
    requestType: 'equipment_request',
    requestTypeLabel: 'Техника',
    equipmentTypeLabel: 'Автокран 25 т',
    createdAt: DateTime(2026, 3, 12),
  ),
];

void main() {
  Project buildProject() {
    return Project()
      ..serverId = 15
      ..name = 'Дом 300м Царево'
      ..address = 'Лесная улица, 15'
      ..myRole = 'Прораб';
  }

  Widget createWidget({
    SiteRequestsScope scope = SiteRequestsScope.own,
    List<SiteRequestModel>? requests,
    bool permissionDenied = false,
    String? error,
    bool isLoading = false,
    bool fromCache = false,
    bool hasDirtyLocal = false,
    bool hasProject = true,
    _FakeProjectsNotifier? projectsNotifier,
    _FakeSiteRequestsNotifier? requestsNotifier,
  }) {
    final project = hasProject ? buildProject() : null;
    final resolvedRequests = requests ?? _requests;
    final resolvedProjectsNotifier =
        projectsNotifier ?? _FakeProjectsNotifier(project);
    final resolvedRequestsNotifier =
        requestsNotifier ??
        _FakeSiteRequestsNotifier(
          requests: resolvedRequests,
          scope: scope,
          permissionDenied: permissionDenied,
          error: error,
          isLoading: isLoading,
          fromCache: fromCache,
          hasDirtyLocal: hasDirtyLocal,
        );

    return ProviderScope(
      overrides: [
        projectsProvider.overrideWith((ref) => resolvedProjectsNotifier),
        knowledgeContextHelpProvider.overrideWith(
          (ref, params) async => const KnowledgeContextHelpModel(
            primary: null,
            suggested: [],
            context: {},
          ),
        ),
        siteRequestsProvider.overrideWith((ref) => resolvedRequestsNotifier),
      ],
      child: TickerMode(
        enabled: false,
        child: MaterialApp(home: SiteRequestsScreen(scope: scope)),
      ),
    );
  }

  Widget createSearchFlowWidget(
    SiteRequestsRepository repository, {
    SiteRequestsSnapshotAdapter? adapter,
    bool tickersEnabled = false,
  }) {
    return ProviderScope(
      overrides: [
        projectsProvider.overrideWith(
          (ref) => _FakeProjectsNotifier(buildProject()),
        ),
        knowledgeContextHelpProvider.overrideWith(
          (ref, params) async => const KnowledgeContextHelpModel(
            primary: null,
            suggested: [],
            context: {},
          ),
        ),
        siteRequestsProvider.overrideWith(
          (ref) => SiteRequestsNotifier(
            repository,
            initialProjectId: 15,
            snapshotAdapter: adapter,
          ),
        ),
      ],
      child: TickerMode(
        enabled: tickersEnabled,
        child: MaterialApp(
          home: SiteRequestsScreen(scope: SiteRequestsScope.all),
        ),
      ),
    );
  }

  testWidgets(
    'outbox follows one request from offline creation to server detail',
    (tester) async {
      const owner = AuthSessionIdentity(
        userId: 7,
        organizationId: 10,
        sessionId: 'session-a',
      );
      final auth = _OutboxAuthNotifier(owner);
      final project = buildProject();
      final projects = _FakeProjectsNotifier(project);
      final requests = _FakeSiteRequestsNotifier(
        requests: const [],
        scope: SiteRequestsScope.all,
      );
      final store = _OutboxStore();
      var offline = true;
      final httpRequests = <RequestOptions>[];
      final serverRequest = {
        'id': 101,
        'project_id': 15,
        'title': 'Подтверждённый черновик',
        'status': 'draft',
        'priority': 'medium',
        'request_type': 'material_request',
        'created_at': '2026-03-14T10:00:00Z',
      };
      final dio = Dio(BaseOptions(baseUrl: 'https://mobile-api.test'))
        ..interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              httpRequests.add(options);
              if (offline) {
                handler.reject(
                  DioException(
                    requestOptions: options,
                    type: DioExceptionType.connectionError,
                  ),
                );
                return;
              }
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: options.method == 'POST' ? 201 : 200,
                  data: {
                    'success': true,
                    'data':
                        options.path.endsWith('/files')
                            ? const []
                            : serverRequest,
                  },
                ),
              );
            },
          ),
        );
      String? scope() => attachmentScopeForAuth(auth.auth);
      final queue = SyncQueueService(
        store: store,
        dio: dio,
        currentScope: scope,
      );
      final repository = SiteRequestsRepository(
        dio,
        syncQueueServiceFuture: Future.value(queue),
        currentAttachmentScope: scope,
      );
      await tester.runAsync(() async {
        await expectLater(
          repository.createSiteRequest({
            'project_id': 15,
            'title': 'Материалы без связи',
            'request_type': 'material_request',
          }),
          throwsA(isA<SyncQueuedException>()),
        );
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => auth),
            projectsProvider.overrideWith((ref) => projects),
            knowledgeContextHelpProvider.overrideWith(
              (ref, params) async => const KnowledgeContextHelpModel(
                primary: null,
                suggested: [],
                context: {},
              ),
            ),
            siteRequestsProvider.overrideWith((ref) => requests),
            siteRequestsRepositoryProvider.overrideWithValue(repository),
            siteRequestDetailProvider.overrideWith(
              (ref, id) => SiteRequestDetailNotifier(repository, ref, id),
            ),
            syncQueueServiceProvider.overrideWith((ref) async => queue),
          ],
          child: const TickerMode(
            enabled: false,
            child: MaterialApp(home: SiteRequestsScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Finder inOutbox(String label) => find.descendant(
        of: find.byType(SiteRequestOutboxScreen),
        matching: find.text(label),
      );
      await tester.tap(find.text('Материалы без связи'));
      await tester.pumpAndSettle();
      expect(find.text('Сохранение заявки'), findsOneWidget);
      expect(inOutbox('На устройстве'), findsOneWidget);
      expect(inOutbox('Ещё не отправлена на согласование'), findsOneWidget);
      expect(find.text('Открыть заявку'), findsNothing);
      expect(
        find.text(httpRequests.first.headers['Idempotency-Key'] as String),
        findsNothing,
      );

      auth.setIdentity(
        const AuthSessionIdentity(
          userId: 8,
          organizationId: 10,
          sessionId: 'session-a',
        ),
      );
      await tester.pumpAndSettle();
      expect(inOutbox('Материалы без связи'), findsNothing);
      auth.setIdentity(
        const AuthSessionIdentity(
          userId: 7,
          organizationId: 11,
          sessionId: 'session-a',
        ),
      );
      await tester.pumpAndSettle();
      expect(inOutbox('Материалы без связи'), findsNothing);
      auth.setIdentity(owner);
      projects.selectProject(
        (Project()
          ..serverId = 16
          ..name = 'Другой объект'),
      );
      await tester.pumpAndSettle();
      expect(inOutbox('Материалы без связи'), findsNothing);
      projects.selectProject(project);
      await tester.pumpAndSettle();
      expect(inOutbox('Материалы без связи'), findsOneWidget);

      offline = false;
      final syncing = tester.runAsync(queue.retryQueuedOperations);
      requests.publishRequests([SiteRequestModel.fromJson(serverRequest)]);
      expect((await syncing)?.successCount, 1);
      await tester.pumpAndSettle();
      expect(inOutbox('На устройстве'), findsNothing);
      expect(inOutbox('Черновик на сервере'), findsOneWidget);
      expect(find.text('На согласовании'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, 'Открыть заявку'));
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(Duration.zero);
      });
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SiteRequestDetailScreen>(
              find.byType(SiteRequestDetailScreen),
            )
            .id,
        101,
      );
      expect(
        httpRequests.where((request) => request.path == '/site-requests/101'),
        hasLength(1),
      );
      expect(
        httpRequests.where((request) => request.method == 'POST'),
        hasLength(2),
      );
      expect(
        httpRequests[0].headers['Idempotency-Key'],
        httpRequests[1].headers['Idempotency-Key'],
      );

      Navigator.of(tester.element(find.byType(SiteRequestDetailScreen))).pop();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Черновик на сервере'), findsNothing);
      expect(find.text('Подтверждённый черновик'), findsOneWidget);
    },
  );

  testWidgets(
    'request details area and create action have separate hit targets',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(createWidget());
      await tester.pumpAndSettle();

      expect(find.byType(FloatingActionButton), findsNothing);
      final createAction = find.byTooltip('Новая заявка');
      expect(createAction, findsOneWidget);
      final card =
          find
              .ancestor(
                of: find.text('Срочно нужен бетон'),
                matching: find.byType(ProCard),
              )
              .first;
      final cardRect = tester.getRect(card);
      expect(cardRect.overlaps(tester.getRect(createAction)), isFalse);
      final formerlyCoveredPoint = const Offset(316, 756);
      expect(cardRect.contains(formerlyCoveredPoint), isTrue);

      await tester.tapAt(formerlyCoveredPoint);
      await tester.pump();
      expect(find.byType(SiteRequestFormScreen), findsNothing);
    },
  );

  testWidgets('показывает заявки и фильтрует их по срочности и поиску', (
    tester,
  ) async {
    await tester.pumpWidget(createWidget());
    await tester.pump();

    expect(find.text('Ждут решения'), findsOneWidget);
    expect(find.text('Найдено: 3 из 3'), findsOneWidget);
    expect(find.text('Срочные'), findsOneWidget);

    await tester.ensureVisible(find.text('Срочные'));
    await tester.pump();
    await tester.tap(find.text('Срочные'));
    await tester.pump();

    expect(find.text('Найдено: 1 из 3'), findsOneWidget);
    expect(find.text('Срочно нужен бетон'), findsOneWidget);
    expect(find.text('Вывод бригады каменщиков'), findsNothing);
    expect(find.text('Автокран на разгрузку'), findsNothing);

    await tester.ensureVisible(find.text('Все'));
    await tester.pump();
    await tester.tap(find.text('Все'));
    await tester.pump();

    expect(find.text('Найдено: 3 из 3'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Бетон');
    await tester.pump();

    expect(find.text('Найдено: 1 из 3'), findsOneWidget);
    expect(find.text('Срочно нужен бетон'), findsOneWidget);
    expect(find.text('Вывод бригады каменщиков'), findsNothing);
    expect(find.text('Автокран на разгрузку'), findsNothing);
  });

  testWidgets('до загрузки не показывает нулевой счётчик заявок', (
    tester,
  ) async {
    await tester.pumpWidget(createWidget(requests: const [], isLoading: true));
    await tester.pump();

    expect(find.text('Загружаем заявки'), findsOneWidget);
    expect(find.textContaining('Всего заявок: 0'), findsNothing);
    expect(find.text('Найдено: 0 из 0'), findsNothing);
  });

  testWidgets('при смене объекта скрывает строки предыдущего объекта', (
    tester,
  ) async {
    final previousRequest = _buildRequest(
      serverId: 1501,
      title: 'Заявка прежнего объекта',
      status: 'pending',
      statusLabel: 'На согласовании',
      priority: 'medium',
      priorityLabel: 'Средний',
      requestType: 'material_request',
      requestTypeLabel: 'Материалы',
      createdAt: DateTime(2026, 3, 14),
    );
    final nextProject =
        Project()
          ..serverId = 16
          ..name = 'Новый объект'
          ..myRole = 'Прораб';
    final projectsNotifier = _FakeProjectsNotifier(buildProject());
    final requestsNotifier = _FakeSiteRequestsNotifier(
      requests: [previousRequest],
      scope: SiteRequestsScope.all,
    );

    await tester.pumpWidget(
      createWidget(
        scope: SiteRequestsScope.all,
        projectsNotifier: projectsNotifier,
        requestsNotifier: requestsNotifier,
      ),
    );
    await tester.pump();
    expect(find.text('Заявка прежнего объекта'), findsOneWidget);

    requestsNotifier.markRefreshing();
    await tester.pump();
    projectsNotifier.selectProject(nextProject);
    await tester.pump();
    await tester.pump();

    expect(find.text('Новый объект'), findsOneWidget);
    expect(find.text('Заявка прежнего объекта'), findsNothing);
  });

  testWidgets('сохранённый пустой реестр остаётся доступен без сети', (
    tester,
  ) async {
    await tester.pumpWidget(
      createWidget(
        requests: const [],
        fromCache: true,
        error: 'Нет соединения с сервером. Проверьте интернет.',
      ),
    );
    await tester.pump();

    expect(find.text('Сохранённые данные'), findsOneWidget);
    expect(find.text('Заявок пока нет'), findsOneWidget);
    expect(find.text('Не удалось загрузить заявки'), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsOneWidget);
  });

  testWidgets('без сохранённого снимка пустой реестр показывает ошибку сети', (
    tester,
  ) async {
    await tester.pumpWidget(
      createWidget(
        requests: const [],
        error: 'Нет соединения с сервером. Проверьте интернет.',
      ),
    );
    await tester.pump();

    expect(find.text('Не удалось загрузить заявки'), findsOneWidget);
    expect(find.text('Сохранённые данные'), findsNothing);
    expect(find.text('Заявок пока нет'), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsNothing);
  });

  testWidgets('отозванный доступ не подменяется пустым снимком', (
    tester,
  ) async {
    await tester.pumpWidget(
      createWidget(
        requests: const [],
        fromCache: true,
        permissionDenied: true,
        error: 'Недостаточно прав для просмотра заявок.',
      ),
    );
    await tester.pump();

    expect(find.text('Нет доступа к заявкам объекта'), findsOneWidget);
    expect(find.text('Сохранённые данные'), findsNothing);
    expect(find.text('Заявок пока нет'), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsNothing);
  });

  testWidgets('конфликт локальных изменений не скрывается пустым снимком', (
    tester,
  ) async {
    await tester.pumpWidget(
      createWidget(
        requests: const [],
        fromCache: true,
        hasDirtyLocal: true,
        error: 'Локальные изменения требуют проверки.',
      ),
    );
    await tester.pump();

    expect(find.text('Не удалось загрузить заявки'), findsOneWidget);
    expect(find.text('Заявок пока нет'), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsNothing);
  });

  testWidgets(
    'при ожидании сети видны дата кеша и оба однофамильца, затем актуальное назначение',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 1800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _CachedSearchRepository();
      final adapter = SiteRequestsSnapshotAdapter(
        repository: repository,
        snapshots: Future.value(
          EntitySnapshotService(
            store: MemoryEntitySnapshotStore(),
            resolveOwner: () => const EntitySnapshotOwner(userId: 7, orgId: 10),
          ),
        ),
      );
      await adapter.load(online: true, projectId: 15);
      repository.waitForNetwork = true;
      await tester.pumpWidget(
        createSearchFlowWidget(repository, adapter: adapter),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Сохранённые данные'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}')),
        findsWidgets,
      );
      await tester.enterText(find.byType(TextField).first, 'лОсЕв');
      await tester.pump();
      expect(find.text('Найдено: 2 из 3'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 355));
      await tester.pump();
      expect(find.text('Заявка на щебень №1'), findsOneWidget);
      expect(find.text('Заявка на щебень №2'), findsOneWidget);
      expect(find.text('Заявка на щебень №3'), findsNothing);
      repository.reply.complete([repository.row(2, 'Вадим Лосев')]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Сохранённые данные'), findsNothing);
      expect(find.text('Заявка на щебень №1'), findsNothing);
      expect(find.text('Заявка на щебень №2'), findsOneWidget);
      expect(find.text('Найдено: 1 из 1'), findsOneWidget);
      expect(find.textContaining('С сервера ·'), findsOneWidget);
    },
  );

  testWidgets(
    'при возврате поиск и срочность соответствуют запросу текущего объекта',
    (tester) async {
      final notifier = _FakeSiteRequestsNotifier(
        requests: _requests,
        scope: SiteRequestsScope.all,
      );
      notifier.setSearchFilter('бетон');
      notifier.setUrgentFilter(true);
      await tester.pumpWidget(
        createWidget(scope: SiteRequestsScope.all, requestsNotifier: notifier),
      );
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'бетон',
      );
      expect(find.byTooltip('Очистить поиск'), findsOneWidget);
      await tester.tap(find.byTooltip('Очистить поиск'));
      await tester.pump(const Duration(milliseconds: 355));
      expect(find.text('Найдено: 1 из 3'), findsOneWidget);
    },
  );

  testWidgets('возврат из заявки перечитывает текущий запрос', (tester) async {
    final repository = _SearchFlowSiteRequestsRepository(_requests);
    await tester.pumpWidget(createSearchFlowWidget(repository));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(find.byType(TextField).first, 'бетон');
    await tester.pump(const Duration(milliseconds: 355));
    await tester.pump();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    await tester.ensureVisible(find.text('Срочно нужен бетон'));
    await tester.tap(find.text('Срочно нужен бетон'));
    expect(navigator.canPop(), isTrue);
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(repository.firstPageQueries, [null, 'бетон', 'бетон']);
  });

  testWidgets('поле поиска и клавиатура остаются при медленном пустом ответе', (
    tester,
  ) async {
    final repository = _SearchFlowSiteRequestsRepository(
      _requests,
      delaySearch: true,
    );
    await tester.pumpWidget(createSearchFlowWidget(repository));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final searchField = find.byType(TextField).first;
    await tester.enterText(searchField, 'нет совпадений');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    expect(repository.searches, [null, 'нет совпадений']);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode?.hasFocus,
      isTrue,
    );

    repository.delayedSearch.complete(const []);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(TextField), findsOneWidget);
    expect(find.byTooltip('Очистить поиск'), findsOneWidget);
    expect(find.text('По фильтру ничего не найдено'), findsOneWidget);
    expect(find.text('Заявок пока нет'), findsNothing);
  });

  testWidgets('поиск и создание остаются доступны над клавиатурой', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);

    final repository = _SearchFlowSiteRequestsRepository(_requests);
    await tester.pumpWidget(
      createSearchFlowWidget(repository, tickersEnabled: true),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(find.byType(TextField).first, 'бетон');
    tester.view.viewInsets = FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(
      MediaQuery.viewInsetsOf(
        tester.element(find.byType(SiteRequestsScreen)),
      ).bottom,
      300,
    );
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsOneWidget);
    expect(find.byTooltip('Очистить поиск'), findsOneWidget);
    expect(
      tester
          .getRect(find.byTooltip('Новая заявка'))
          .overlaps(tester.getRect(find.byTooltip('Очистить поиск'))),
      isFalse,
    );

    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pump();

    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    expect(find.text('Новая заявка'), findsNothing);
    expect(find.text('Заявки'), findsOneWidget);
    expect(find.byTooltip('Очистить поиск'), findsNothing);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(repository.searches, [null, null]);

    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Новая заявка'), findsOneWidget);
  });

  testWidgets('без сети поиск и очистка сохраняют строки текущего объекта', (
    tester,
  ) async {
    final repository = _SearchFlowSiteRequestsRepository(
      _requests,
      offlineSearch: true,
    );
    await tester.pumpWidget(createSearchFlowWidget(repository));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.enterText(find.byType(TextField).first, 'бетон');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Найдено: 1 из 3'), findsOneWidget);
    expect(find.text('Срочно нужен бетон'), findsOneWidget);
    expect(find.text('Вывод бригады каменщиков'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);

    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Найдено: 3 из 3'), findsOneWidget);
    expect(find.text('Срочно нужен бетон'), findsOneWidget);
  });

  testWidgets('одобренная заявка ещё не считается работой', (tester) async {
    final approvedRequest = _buildRequest(
      serverId: 3001,
      title: 'Одобрена закупка',
      status: 'approved',
      statusLabel: 'Одобрена',
      priority: 'medium',
      priorityLabel: 'Средний',
      requestType: 'material_request',
      requestTypeLabel: 'Материалы',
      createdAt: DateTime(2026, 3, 12),
    );
    await tester.pumpWidget(createWidget(requests: [approvedRequest]));
    await tester.pump();

    expect(find.text('Всего заявок: 1. Активных в работе: 0.'), findsOneWidget);
  });

  testWidgets('в режиме согласования показывает быстрые действия по workflow', (
    tester,
  ) async {
    final approvalRequests = [
      _buildRequest(
        serverId: 2001,
        title: 'Арматура на плиту',
        status: 'pending',
        statusLabel: 'На согласовании',
        priority: 'high',
        priorityLabel: 'Высокий',
        requestType: 'material_request',
        requestTypeLabel: 'Материалы',
        materialName: 'Арматура А500',
        materialQuantity: 3,
        materialUnit: 'т',
        createdAt: DateTime(2026, 3, 14),
        transitions: const [SiteRequestTransition(status: 'in_review')],
      ),
      _buildRequest(
        serverId: 2002,
        title: 'Кран на монтаж',
        status: 'in_review',
        statusLabel: 'На рассмотрении',
        priority: 'medium',
        priorityLabel: 'Средний',
        requestType: 'equipment_request',
        requestTypeLabel: 'Техника',
        equipmentTypeLabel: 'Автокран 25 т',
        createdAt: DateTime(2026, 3, 13),
        transitions: const [
          SiteRequestTransition(status: 'approved'),
          SiteRequestTransition(status: 'rejected'),
        ],
      ),
    ];

    await tester.pumpWidget(
      createWidget(
        scope: SiteRequestsScope.approvals,
        requests: approvalRequests,
      ),
    );
    await tester.pump();

    expect(find.text('Согласование'), findsOneWidget);
    expect(find.text('Взять в рассмотрение'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Кран на монтаж'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pump();
    expect(find.text('Согласовать'), findsOneWidget);
    expect(find.text('Отклонить'), findsOneWidget);
  });

  testWidgets(
    'для черновика показывает рабочие действия из available transitions',
    (tester) async {
      final draftRequests = [
        _buildRequest(
            serverId: 3001,
            title: 'Материалы на плиту',
            status: 'draft',
            statusLabel: 'Черновик',
            priority: 'medium',
            priorityLabel: 'Средний',
            requestType: 'material_request',
            requestTypeLabel: 'Материалы',
            materialName: 'Щебень 20-40',
            materialQuantity: 8,
            materialUnit: 'м3',
            createdAt: DateTime(2026, 3, 14),
          )
          ..availableTransitions = const [
            SiteRequestTransition(status: 'pending'),
            SiteRequestTransition(status: 'cancelled'),
          ],
      ];

      await tester.pumpWidget(
        createWidget(scope: SiteRequestsScope.own, requests: draftRequests),
      );
      await tester.pump();

      expect(find.text('Отправить'), findsOneWidget);
      expect(find.text('Отменить'), findsOneWidget);
    },
  );

  testWidgets('закрытие диалога отмены не отправляет переход', (tester) async {
    final request = _buildRequest(
      serverId: 3101,
      title: 'Материалы на плиту',
      status: 'draft',
      statusLabel: 'Черновик',
      priority: 'medium',
      priorityLabel: 'Средний',
      requestType: 'material_request',
      requestTypeLabel: 'Материалы',
      createdAt: DateTime(2026, 3, 14),
      transitions: const [SiteRequestTransition(status: 'cancelled')],
    );
    final notifier = _FakeSiteRequestsNotifier(
      requests: [request],
      scope: SiteRequestsScope.own,
    );
    await tester.pumpWidget(
      createWidget(scope: SiteRequestsScope.own, requestsNotifier: notifier),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Отменить'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Отменить'));
    await tester.pump();

    await tester.tap(find.text('Отменить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Назад'));
    await tester.pumpAndSettle();
    expect(notifier.statusChanges, isEmpty);

    await tester.tap(find.text('Отменить'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();
    expect(notifier.statusChanges, isEmpty);
  });

  testWidgets('ошибка отмены сохраняет комментарий для явного повтора', (
    tester,
  ) async {
    final request = _buildRequest(
      serverId: 3102,
      title: 'Материалы на плиту',
      status: 'draft',
      statusLabel: 'Черновик',
      priority: 'medium',
      priorityLabel: 'Средний',
      requestType: 'material_request',
      requestTypeLabel: 'Материалы',
      createdAt: DateTime(2026, 3, 14),
      transitions: const [SiteRequestTransition(status: 'cancelled')],
    );
    final notifier = _FakeSiteRequestsNotifier(
      requests: [request],
      scope: SiteRequestsScope.own,
    )..failNextStatusChange = true;
    await tester.pumpWidget(
      createWidget(scope: SiteRequestsScope.own, requestsNotifier: notifier),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Отменить'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Отменить'));
    await tester.pump();

    await tester.tap(find.text('Отменить'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('site-request-inline-transition-comment')),
      'Не удалось договориться',
    );
    await tester.tap(find.text('Подтвердить'));
    await tester.pumpAndSettle();

    expect(find.text('Нет подключения. Повторите попытку.'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(
              const ValueKey('site-request-inline-transition-comment'),
            ),
          )
          .controller!
          .text,
      'Не удалось договориться',
    );
    expect(notifier.statusChanges, [
      (3102, 'cancelled', 'Не удалось договориться'),
    ]);

    await tester.tap(find.text('Подтвердить'));
    await tester.pumpAndSettle();
    expect(find.text('Комментарий к отмене'), findsNothing);
    expect(notifier.statusChanges, [
      (3102, 'cancelled', 'Не удалось договориться'),
      (3102, 'cancelled', 'Не удалось договориться'),
    ]);
  });

  testWidgets('действие заявки и отправка комментария блокируют повторы', (
    tester,
  ) async {
    final request = _buildRequest(
      serverId: 3103,
      title: 'Материалы на плиту',
      status: 'draft',
      statusLabel: 'Черновик',
      priority: 'medium',
      priorityLabel: 'Средний',
      requestType: 'material_request',
      requestTypeLabel: 'Материалы',
      createdAt: DateTime(2026, 3, 14),
      transitions: const [
        SiteRequestTransition(status: 'pending'),
        SiteRequestTransition(status: 'cancelled'),
      ],
    );
    final notifier = _FakeSiteRequestsNotifier(
      requests: [request],
      scope: SiteRequestsScope.own,
    );
    await tester.pumpWidget(
      createWidget(scope: SiteRequestsScope.own, requestsNotifier: notifier),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Отправить'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Отправить'));
    await tester.pump();

    final directAction = Completer<void>();
    notifier.pendingStatusChange = directAction;
    await tester.tap(find.text('Отправить'));
    await tester.pump();
    await tester.tap(find.text('Отправить'), warnIfMissed: false);
    await tester.pump();
    expect(notifier.statusChanges, [(3103, 'pending', null)]);
    directAction.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('отправка комментария блокирует повтор и закрытие до ACK', (
    tester,
  ) async {
    final request = _buildRequest(
      serverId: 3104,
      title: 'Материалы на плиту',
      status: 'draft',
      statusLabel: 'Черновик',
      priority: 'medium',
      priorityLabel: 'Средний',
      requestType: 'material_request',
      requestTypeLabel: 'Материалы',
      createdAt: DateTime(2026, 3, 14),
      transitions: const [SiteRequestTransition(status: 'cancelled')],
    );
    final notifier = _FakeSiteRequestsNotifier(
      requests: [request],
      scope: SiteRequestsScope.own,
    );
    await tester.pumpWidget(
      createWidget(scope: SiteRequestsScope.own, requestsNotifier: notifier),
    );
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Отменить'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.text('Отменить'));
    await tester.pump();
    await tester.tap(find.text('Отменить'));
    await tester.pumpAndSettle();
    final cancelAction = Completer<void>();
    notifier.pendingStatusChange = cancelAction;
    await tester.enterText(
      find.byKey(const ValueKey('site-request-inline-transition-comment')),
      'Повтор не нужен',
    );
    await tester.tap(find.text('Подтвердить'));
    await tester.pump();
    expect(find.text('Сохраняем…'), findsOneWidget);
    await tester.tap(find.text('Сохраняем…'), warnIfMissed: false);
    await tester.tap(find.text('Назад'), warnIfMissed: false);
    await tester.pump();
    expect(notifier.statusChanges, [(3104, 'cancelled', 'Повтор не нужен')]);
    expect(find.text('Комментарий к отмене'), findsOneWidget);

    cancelAction.complete();
    await tester.pumpAndSettle();
    expect(find.text('Комментарий к отмене'), findsNothing);
  });

  testWidgets('не придумывает быстрые действия без available transitions', (
    tester,
  ) async {
    final requests = [
      _buildRequest(
        serverId: 4001,
        title: 'Арматура на плиту',
        status: 'pending',
        statusLabel: 'На согласовании',
        priority: 'high',
        priorityLabel: 'Высокий',
        requestType: 'material_request',
        requestTypeLabel: 'Материалы',
        materialName: 'Арматура А500',
        materialQuantity: 3,
        materialUnit: 'т',
        createdAt: DateTime(2026, 3, 14),
      ),
    ];

    await tester.pumpWidget(
      createWidget(scope: SiteRequestsScope.approvals, requests: requests),
    );
    await tester.pump();

    expect(find.text('Арматура на плиту'), findsOneWidget);
    expect(find.text('Взять в рассмотрение'), findsNothing);
  });

  testWidgets('показывает состояние недостаточных прав отдельным экраном', (
    tester,
  ) async {
    await tester.pumpWidget(
      createWidget(
        requests: const [],
        permissionDenied: true,
        error: 'Недостаточно прав для просмотра заявок.',
      ),
    );
    await tester.pump();

    expect(find.text('Нет доступа к заявкам объекта'), findsOneWidget);
    expect(
      find.text('Недостаточно прав для просмотра заявок.'),
      findsOneWidget,
    );
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsNothing);
  });

  testWidgets('не показывает создание заявки, пока объект не выбран', (
    tester,
  ) async {
    await tester.pumpWidget(
      createWidget(requests: const [], hasProject: false),
    );
    await tester.pump();

    expect(find.text('Объект не выбран'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.byTooltip('Новая заявка'), findsNothing);
  });
}

SiteRequestModel _buildRequest({
  required int serverId,
  required String title,
  required String status,
  required String statusLabel,
  required String priority,
  required String priorityLabel,
  required String requestType,
  required String requestTypeLabel,
  String? materialName,
  double? materialQuantity,
  String? materialUnit,
  String? personnelTypeLabel,
  int? personnelCount,
  String? equipmentTypeLabel,
  required DateTime createdAt,
  List<SiteRequestTransition> transitions = const [],
}) {
  return SiteRequestModel()
    ..serverId = serverId
    ..title = title
    ..status = status
    ..statusLabel = statusLabel
    ..priority = priority
    ..priorityLabel = priorityLabel
    ..requestType = requestType
    ..requestTypeLabel = requestTypeLabel
    ..materialName = materialName
    ..materialQuantity = materialQuantity
    ..materialUnit = materialUnit
    ..personnelTypeLabel = personnelTypeLabel
    ..personnelCount = personnelCount
    ..equipmentTypeLabel = equipmentTypeLabel
    ..projectId = 15
    ..projectName = 'Дом 300м Царево'
    ..availableTransitions = transitions
    ..createdAt = createdAt;
}

class _OutboxAuthNotifier extends TestAuthNotifier {
  _OutboxAuthNotifier(AuthSessionIdentity owner)
    : super(
        user: MostTestData.user(),
        storage: MemorySecureStorageService(),
        authenticated: true,
        sessionIdentity: owner,
      );

  AuthState get auth => state;

  void setIdentity(AuthSessionIdentity owner) {
    state = AuthAuthenticated(state.user!, sessionIdentity: owner);
  }
}

class _OutboxStore implements SiteRequestReceiptStore {
  final _operations = <int, QueuedSyncOperation>{};
  final _receipts =
      <SiteRequestOutboxScope, List<SiteRequestCreationReceipt>>{};
  var _nextId = 1;

  @override
  Future<void> acknowledgeSiteRequest(
    SiteRequestOutboxScope scope,
    SiteRequestCreationReceipt receipt,
  ) async {
    _operations.remove(receipt.operationId);
    (_receipts[scope] ??= []).add(receipt);
  }

  @override
  Future<void> clearSiteRequestReceipts(String owner) async {
    _receipts.removeWhere((scope, _) => scope.owner == owner);
  }

  @override
  Future<List<SiteRequestCreationReceipt>> siteRequestReceipts(
    SiteRequestOutboxScope scope,
    DateTime now,
  ) async => _receipts[scope] ?? const [];

  @override
  Future<List<QueuedSyncOperation>> all() async => _operations.values.toList();

  @override
  Future<void> delete(int id) async {
    _operations.remove(id);
  }

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) async =>
      _operations.values
          .where((op) => op.status == SyncOperationStatuses.queued)
          .toList();

  @override
  Future<QueuedSyncOperation?> get(int id) async => _operations[id];

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    if (operation.id == Isar.autoIncrement) operation.id = _nextId++;
    return _operations[operation.id] = operation;
  }
}
