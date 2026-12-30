import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/models/user_context.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/services/permission_service.dart';
import 'package:prohelpers_mobile/core/widgets/industrial_card.dart';
import 'package:prohelpers_mobile/core/widgets/pro_metric_tile.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/schedule/data/schedule_model.dart';
import 'package:prohelpers_mobile/features/schedule/data/schedule_repository.dart';
import 'package:prohelpers_mobile/features/schedule/domain/schedule_provider.dart';
import 'package:prohelpers_mobile/features/schedule/presentation/schedule_screen.dart';
import 'package:prohelpers_mobile/features/site_requests/calendar/work_calendar_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/calendar/work_calendar_screen.dart';

class _FakeProjectsRepository extends ProjectsRepository {
  _FakeProjectsRepository() : super(Dio());

  @override
  Future<List<Project>> fetchProjects() async => const [];
}

class _FakeProjectsNotifier extends ProjectsNotifier {
  _FakeProjectsNotifier(Project project) : super(_FakeProjectsRepository()) {
    state = ProjectsState(
      isLoading: false,
      projects: [project],
      selectedProject: project,
      error: null,
    );
  }
}

class _FakeScheduleRepository extends ScheduleRepository {
  _FakeScheduleRepository(this.overview) : super(Dio());

  final ScheduleOverviewModel overview;

  @override
  Future<ScheduleOverviewModel> fetchSchedules({required int projectId}) async {
    return overview;
  }
}

class _FakeScheduleNotifier extends ScheduleNotifier {
  _FakeScheduleNotifier(ScheduleOverviewModel overview)
    : super(_FakeScheduleRepository(overview)) {
    state = ScheduleState(
      isLoading: false,
      overview: overview,
      error: null,
      projectId: 15,
    );
  }

  @override
  Future<void> load({int? projectId}) async {}
}

const _overview = ScheduleOverviewModel(
  project: ScheduleProjectModel(id: 15, name: 'Дом 300м Царево'),
  summary: ScheduleOverviewSummaryModel(
    totalSchedules: 3,
    activeSchedules: 1,
    completedSchedules: 1,
    averageProgressPercent: 66.67,
  ),
  schedules: [
    ScheduleItemModel(
      id: 1,
      projectId: 15,
      name: 'Фундамент',
      description: 'Ключевой этап по основанию здания.',
      status: 'draft',
      statusLabel: 'Черновик',
      statusColor: '#6B7280',
      overallProgressPercent: 12,
      progressColor: '#FF9500',
      healthStatus: 'at_risk',
      plannedStartDate: '2026-03-01',
      plannedEndDate: '2026-03-20',
      plannedDurationDays: 20,
      actualStartDate: '2026-03-03',
      actualEndDate: null,
      criticalPathCalculated: false,
      criticalPathDurationDays: null,
      tasksCount: 10,
      completedTasksCount: 1,
      overdueTasksCount: 2,
      createdAt: null,
      updatedAt: null,
    ),
    ScheduleItemModel(
      id: 2,
      projectId: 15,
      name: 'Монтаж кровли',
      description: 'Работы по устройству кровли.',
      status: 'active',
      statusLabel: 'В работе',
      statusColor: '#34C759',
      overallProgressPercent: 99.99,
      progressMethod: ScheduleProgressMethod.hours,
      readyForCompletion: false,
      completionBlockers: ['Подтвердите оставшиеся работы.'],
      progressColor: '#34C759',
      healthStatus: 'healthy',
      plannedStartDate: '2026-03-05',
      plannedEndDate: '2026-03-28',
      plannedDurationDays: 24,
      actualStartDate: '2026-03-06',
      actualEndDate: null,
      criticalPathCalculated: true,
      criticalPathDurationDays: 12,
      tasksCount: 14,
      completedTasksCount: 8,
      overdueTasksCount: 0,
      createdAt: null,
      updatedAt: null,
    ),
    ScheduleItemModel(
      id: 3,
      projectId: 15,
      name: 'Отделка секции А',
      description: 'Финальная чистовая отделка.',
      status: 'completed',
      statusLabel: 'Завершено',
      statusColor: '#007AFF',
      overallProgressPercent: 100,
      progressColor: '#007AFF',
      healthStatus: 'healthy',
      plannedStartDate: '2026-02-01',
      plannedEndDate: '2026-02-18',
      plannedDurationDays: 18,
      actualStartDate: '2026-02-01',
      actualEndDate: '2026-02-17',
      criticalPathCalculated: true,
      criticalPathDurationDays: 8,
      tasksCount: 8,
      completedTasksCount: 8,
      overdueTasksCount: 0,
      createdAt: null,
      updatedAt: null,
    ),
  ],
);

void main() {
  Project buildProject() {
    return Project()
      ..serverId = 15
      ..name = 'Дом 300м Царево'
      ..address = 'Лесная улица, 15'
      ..myRole = 'Прораб';
  }

  Widget createWidget({
    ScheduleOverviewModel overview = _overview,
    double textScaleFactor = 1,
  }) {
    final project = buildProject();

    return ProviderScope(
      overrides: [
        projectsProvider.overrideWith((ref) => _FakeProjectsNotifier(project)),
        scheduleProvider.overrideWith((ref) => _FakeScheduleNotifier(overview)),
      ],
      child: MaterialApp(
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScaleFactor)),
              child: child!,
            ),
        home: const ScheduleScreen(),
      ),
    );
  }

  for (final (status, label, health) in [
    ('completed', 'Завершён', 'completed'),
    ('cancelled', 'Отменён', 'cancelled'),
    ('active', 'Активный', null),
  ]) {
    testWidgets('карточка и поиск по графику «$label» с оценкой $health', (
      tester,
    ) async {
      final completed = status == 'completed';
      final active = status == 'active';
      final overview = ScheduleOverviewModel(
        project: _overview.project,
        summary: ScheduleOverviewSummaryModel(
          totalSchedules: 1,
          activeSchedules: active ? 1 : 0,
          completedSchedules: completed ? 1 : 0,
          averageProgressPercent: completed ? 100 : 75,
        ),
        schedules: [
          ScheduleItemModel(
            id: 4,
            projectId: 15,
            name: 'План объекта',
            description: null,
            status: status,
            statusLabel: label,
            statusColor: '#007AFF',
            overallProgressPercent: completed ? 100 : 75,
            progressColor: '#007AFF',
            healthStatus: health,
            plannedStartDate: '2026-03-01',
            plannedEndDate: '2026-03-31',
            plannedDurationDays: 31,
            actualStartDate: '2026-03-01',
            actualEndDate: completed ? '2026-03-29' : null,
            criticalPathCalculated: false,
            criticalPathDurationDays: null,
            tasksCount: 4,
            completedTasksCount: completed ? 4 : 3,
            overdueTasksCount: 0,
            createdAt: null,
            updatedAt: null,
            readyForCompletion: false,
            completionBlockers: const ['Обновите подтверждение работ.'],
          ),
        ],
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 1800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(createWidget(overview: overview));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(label), findsOneWidget);
      expect(find.text('По плану'), findsNothing);
      expect(
        find.text('Не готов к завершению'),
        active ? findsOneWidget : findsNothing,
      );
      expect(
        find.text('Обновите подтверждение работ.'),
        active ? findsOneWidget : findsNothing,
      );
      expect(
        find.textContaining('Фактическое завершение'),
        completed ? findsOneWidget : findsNothing,
      );
      await tester.enterText(find.byType(TextField).first, label);
      await tester.pumpAndSettle();
      expect(find.text('План объекта'), findsOneWidget);
      await tester.ensureVisible(find.text('Активные').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Активные').last);
      await tester.pumpAndSettle();
      expect(find.text('План объекта'), active ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('показывает графики и фильтрует их по риску и поиску', (
    tester,
  ) async {
    await tester.pumpWidget(createWidget());
    await tester.pumpAndSettle();

    expect(find.text('Ситуация под контролем'), findsNothing);
    expect(find.text('Нужны действия'), findsOneWidget);
    expect(find.text('Найдено: 3 из 3'), findsOneWidget);
    expect(find.text('В риске'), findsOneWidget);

    await tester.ensureVisible(find.text('В риске'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('В риске'));
    await tester.pumpAndSettle();

    expect(find.text('Найдено: 1 из 3'), findsOneWidget);

    await _scrollToText(tester, 'Фундамент');

    expect(find.text('Фундамент'), findsOneWidget);
    expect(find.text('Монтаж кровли'), findsNothing);
    expect(find.text('Отделка секции А'), findsNothing);

    await _scrollToTop(tester);
    await tester.ensureVisible(find.text('Все'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Все'));
    await tester.pumpAndSettle();

    expect(find.text('Найдено: 3 из 3'), findsOneWidget);

    await _scrollToSearch(tester);
    await tester.ensureVisible(find.byType(TextField));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'Отделка');
    await tester.pumpAndSettle();

    await _scrollToText(tester, 'Отделка секции А');

    expect(find.text('Отделка секции А'), findsOneWidget);
    expect(find.text('Фактическое завершение: 17.02.2026'), findsOneWidget);
    expect(find.text('Фундамент'), findsNothing);
    expect(find.text('Монтаж кровли'), findsNothing);
    expect(find.text('Найдено: 1 из 3'), findsOneWidget);
  });

  testWidgets('длинное имя и даты не ломают карточку при крупном шрифте', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const longName =
        'График работ по смете: 02_01_02_Архитектурно_строительные_решения_1_ЛСР_по_проекту';
    const readableName = 'Архитектурно строительные решения 1 ЛСР по проекту';
    const overview = ScheduleOverviewModel(
      project: ScheduleProjectModel(id: 15, name: 'Тестовый'),
      summary: ScheduleOverviewSummaryModel(
        totalSchedules: 1,
        activeSchedules: 0,
        completedSchedules: 0,
        averageProgressPercent: 0,
      ),
      schedules: [
        ScheduleItemModel(
          id: 1,
          projectId: 15,
          name: longName,
          status: 'draft',
          statusLabel: 'Черновик',
          statusColor: '#6B7280',
          overallProgressPercent: 0,
          progressColor: '#FF9500',
          healthStatus: 'at_risk',
          plannedStartDate: '2026-09-18',
          plannedEndDate: '2026-09-18',
          plannedDurationDays: 1,
          actualStartDate: null,
          actualEndDate: null,
          criticalPathCalculated: false,
          criticalPathDurationDays: null,
          tasksCount: 0,
          completedTasksCount: 0,
          overdueTasksCount: 0,
          createdAt: null,
          updatedAt: null,
        ),
      ],
    );

    await tester.pumpWidget(
      createWidget(overview: overview, textScaleFactor: 1.3),
    );
    await tester.pumpAndSettle();
    await _scrollToText(tester, readableName);

    expect(tester.takeException(), isNull);
    expect(find.text('02.01.02'), findsOneWidget);
    expect(tester.widget<Text>(find.text(readableName)).maxLines, 2);
    final dateFinder = find.text('18.09.2026 - 18.09.2026');
    await tester.ensureVisible(dateFinder);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.widget<Text>(dateFinder).maxLines, 2);
  });

  testWidgets('показывает сотые доли прогресса активного графика', (
    tester,
  ) async {
    await tester.pumpWidget(createWidget());
    await tester.pumpAndSettle();
    expect(find.text('66,67%'), findsOneWidget);
    await _scrollToText(tester, 'Монтаж кровли');

    final card = find.ancestor(
      of: find.text('Монтаж кровли'),
      matching: find.byType(IndustrialCard),
    );
    expect(find.text('Прогресс 99,99%'), findsOneWidget);
    final indicator = tester.widget<LinearProgressIndicator>(
      find.descendant(of: card, matching: find.byType(LinearProgressIndicator)),
    );
    expect(indicator.semanticsValue, '99.99%');
    expect(
      find.descendant(of: card, matching: find.text('Прогресс 100%')),
      findsNothing,
    );
    expect(find.text('Расчёт прогресса: по трудозатратам'), findsOneWidget);
    expect(find.text('Не готов к завершению'), findsOneWidget);
    expect(find.text('Подтвердите оставшиеся работы.'), findsOneWidget);
    expect(
      find.descendant(
        of: card,
        matching: find.textContaining('Фактическое завершение'),
      ),
      findsNothing,
    );
  });

  testWidgets('календарь сохраняет сотые доли прогресса графика', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          projectsProvider.overrideWith(
            (ref) => _FakeProjectsNotifier(buildProject()),
          ),
          permissionServiceProvider.overrideWithValue(
            PermissionService(
              context: UserContext.office,
              activeModules: const {AppModule.scheduleManagement},
              grantedPermissions: const {'schedule.view'},
            ),
          ),
          workCalendarDayProvider.overrideWith(
            (ref, query) => WorkCalendarDay(
              requests: const [],
              schedules: [_overview.schedules[1]],
            ),
          ),
        ],
        child: const MaterialApp(home: WorkCalendarScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('В работе · Прогресс 99,99%'), findsOneWidget);
  });

  testWidgets(
    'сводка адаптируется к узкому экрану и сохраняет короткую метку',
    (tester) async {
      tester.view.physicalSize = const Size(240, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(createWidget(textScaleFactor: 1.3));
      await tester.pumpAndSettle();

      final completedLabel = find.text('Завершено').first;
      await tester.ensureVisible(completedLabel);
      await tester.pumpAndSettle();

      final paragraph = tester.renderObject<RenderParagraph>(completedLabel);
      expect(paragraph.size.height, lessThan(25));
      expect(
        tester.getSize(find.byType(ProMetricTile).first).width,
        greaterThan(180),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('сводка остаётся двухколоночной на ширине 360dp', (tester) async {
    tester.view.physicalSize = const Size(360, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(createWidget());
    await tester.pumpAndSettle();

    final tiles = find.byType(ProMetricTile);
    expect(tiles, findsNWidgets(4));
    final first = tester.getTopLeft(tiles.at(0));
    final second = tester.getTopLeft(tiles.at(1));
    final third = tester.getTopLeft(tiles.at(2));
    expect(second.dx, greaterThan(first.dx));
    expect(third.dx, first.dx);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _scrollToText(WidgetTester tester, String text) async {
  await tester.scrollUntilVisible(
    find.text(text),
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

Future<void> _scrollToSearch(WidgetTester tester) async {
  await _scrollToTop(tester);
  await tester.pumpAndSettle();
}

Future<void> _scrollToTop(WidgetTester tester) async {
  await tester.drag(find.byType(Scrollable).first, const Offset(0, 1200));
  await tester.pumpAndSettle();
}
