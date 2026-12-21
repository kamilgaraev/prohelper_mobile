import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/main.dart';
import 'package:integration_test/integration_test.dart';
import 'package:prohelpers_mobile/features/ai_assistant/presentation/ai_assistant_home_screen.dart';
import 'package:prohelpers_mobile/features/field_catalog/presentation/brigades_screen.dart';
import 'package:prohelpers_mobile/features/budget_estimates/presentation/budget_estimates_screen.dart';
import 'package:prohelpers_mobile/features/catalog_management/presentation/catalog_management_screen.dart';
import 'package:prohelpers_mobile/features/change_management/presentation/change_management_screen.dart';
import 'package:prohelpers_mobile/features/construction_journal/presentation/construction_journal_screen.dart';
import 'package:prohelpers_mobile/features/contract_management/presentation/contract_management_screen.dart';
import 'package:prohelpers_mobile/features/dashboard/presentation/dashboard_screen.dart';
import 'package:prohelpers_mobile/features/executive_documentation/presentation/executive_documentation_screen.dart';
import 'package:prohelpers_mobile/features/handover_acceptance/presentation/handover_acceptance_screen.dart';
import 'package:prohelpers_mobile/features/machinery_operations/presentation/machinery_operations_screen.dart';
import 'package:prohelpers_mobile/features/procurement/presentation/procurement_screen.dart';
import 'package:prohelpers_mobile/features/production_labor/presentation/production_labor_screen.dart';
import 'package:prohelpers_mobile/features/project_management/presentation/project_management_screen.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/features/navigation/presentation/mobile_work_hub_screen.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_requests_scope.dart';
import 'package:prohelpers_mobile/features/dashboard/data/dashboard_widget_model.dart';
import 'package:prohelpers_mobile/features/quality_control/presentation/quality_control_screen.dart';
import 'package:prohelpers_mobile/features/safety/presentation/safety_screen.dart';
import 'package:prohelpers_mobile/features/schedule/presentation/schedule_screen.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_requests_screen.dart';
import 'package:prohelpers_mobile/features/time_tracking/presentation/time_tracking_screen.dart';
import 'package:prohelpers_mobile/features/video_monitoring/presentation/video_monitoring_screen.dart';
import 'package:prohelpers_mobile/features/warehouse/presentation/warehouse_screen.dart';
import 'package:prohelpers_mobile/features/workflow_management/presentation/workflow_management_screen.dart';
import 'package:prohelpers_mobile/features/workforce/presentation/workforce_attendance_screen.dart';

import '../test/helpers/mobile_integration_test_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  configureMostIntegrationTestEnvironment();
  registerModuleNavigationTests();
}

void registerModuleNavigationTests() {
  testWidgets('active shell opens each supported work module and returns', (
    tester,
  ) async {
    final responses =
        TestDioResponseQueue()
          ..respond('GET', '/ai-assistant/usage', {
            'success': true,
            'data': {'used': 0},
          })
          ..respond('GET', '/ai-assistant/conversations', {
            'success': false,
            'message': _retiredHistoryMessage,
          }, statusCode: 410)
          ..respond('GET', '/ai-assistant/credits/balance', {
            'success': true,
            'data': {
              'included_minor': 0,
              'purchased_minor': 0,
              'reserved_minor': 0,
              'available_minor': 0,
              'total_minor': 0,
              'packs': [],
              'charging_enabled': true,
            },
          });
    await tester.pumpWidget(
      ProviderScope(
        overrides: mostCoreOverrides(
          selectedProject: MostTestData.project(),
          modulePermissions: {
            AppModule.siteRequests: {'site_requests.approve'},
            AppModule.brigades: {'brigades.catalog.view'},
          },
          dio: responses.buildDio(),
          isolateLocalStorage: true,
        ),
        child: const MostApp(),
      ),
    );
    final sectionsTab = find.text('Разделы');
    await _waitUntil(
      tester,
      () => sectionsTab.hitTestable().evaluate().isNotEmpty,
      'Sections tab must be tappable',
    );
    await tester.tap(sectionsTab);
    final hub = find.byType(MobileWorkHubScreen);
    final search = find.descendant(of: hub, matching: find.byType(TextField));
    await _waitUntil(
      tester,
      () => search.hitTestable().evaluate().isNotEmpty,
      'Section search must be tappable',
    );
    expect(hub, findsOneWidget);

    for (final (query, label, screen) in _navigationTargets) {
      final useSearch = query == 'AI-ассистент' || query == 'Заявки объекта';
      if (useSearch) {
        await _searchFor(tester, hub, search, query);
      }
      final row = find.descendant(
        of: hub,
        matching: find.byWidgetPredicate(
          (widget) => widget is Text && widget.data == label,
        ),
      );
      await _waitUntil(
        tester,
        () => row.evaluate().length == 1,
        'Visible module $query',
        failureDetails: () => _sectionState(tester, hub, search),
      );
      expect(row, findsOneWidget, reason: 'Visible module $query');
      await tester.ensureVisible(row);
      await _waitUntil(
        tester,
        () => row.hitTestable().evaluate().isNotEmpty,
        'Module $query must be tappable',
      );
      await tester.tap(row);
      await _waitUntil(
        tester,
        () =>
            find.byType(screen).evaluate().isNotEmpty &&
            search.evaluate().isEmpty,
        'Module $query must open',
      );
      expect(find.byType(screen), findsOneWidget, reason: 'Module $query');
      if (query == 'Согласование заявок') {
        expect(
          tester
              .widget<SiteRequestsScreen>(find.byType(SiteRequestsScreen))
              .scope,
          SiteRequestsScope.approvals,
        );
      }
      if (query == 'AI-ассистент') {
        expect(find.text('Помощник МОСТ'), findsOneWidget);
        await _waitUntil(
          tester,
          () => find.text(_retiredHistoryMessage).evaluate().isNotEmpty,
          'Retired history explanation must load',
        );
        expect(find.text(_retiredHistoryMessage), findsOneWidget);
        final assistantRequests =
            responses.requests
                .where((r) => r.path.startsWith('/ai-assistant/'))
                .toList();
        expect(
          assistantRequests.map((r) => '${r.method} ${r.path}'),
          unorderedEquals([
            'GET /ai-assistant/usage',
            'GET /ai-assistant/conversations',
            'GET /ai-assistant/credits/balance',
          ]),
        );
      }
      await tester.binding.handlePopRoute();
      await _waitUntil(
        tester,
        () =>
            find.byType(screen).evaluate().isEmpty &&
            hub.evaluate().length == 1,
        'Return from $query',
        failureDetails: () => _sectionState(tester, hub, search),
      );
      expect(hub, findsOneWidget, reason: 'Return from $query');
      expect(find.byType(screen), findsNothing);
      if (useSearch) {
        final clear = find.byTooltip('Очистить поиск');
        await tester.ensureVisible(clear);
        await _waitUntil(
          tester,
          () => clear.hitTestable().evaluate().isNotEmpty,
          'Clear search after $query',
        );
        await tester.tap(clear);
        FocusManager.instance.primaryFocus?.unfocus();
        await _waitUntil(
          tester,
          () =>
              tester.widget<TextField>(search).controller!.text.isEmpty &&
              find.textContaining('Доступно разделов:').evaluate().isNotEmpty &&
              tester.view.viewInsets.bottom == 0,
          'Search must reset after $query',
          failureDetails: () => _sectionState(tester, hub, search),
        );
      }
    }
    expect(
      responses.requests.where(
        (r) =>
            r.path.startsWith('/most-assistant/') ||
            (r.path.startsWith('/ai-assistant/') && r.method != 'GET'),
      ),
      isEmpty,
    );
  });

  testWidgets('dashboard project aliases open project management', (
    tester,
  ) async {
    final widgets = [
      for (final route in ['project_selection', 'project-management'])
        DashboardWidgetModel(
          slug: route,
          title: 'Module $route',
          status: DashboardWidgetStatus.ok,
          primaryMetric: const DashboardMetric(label: 'Разделов', value: 1),
          secondaryMetric: const DashboardMetric(label: 'Ролей', value: 1),
          route: route,
          updatedAt: DateTime.utc(2026, 12, 20),
        ),
    ];
    await pumpMostWidget(
      tester,
      const DashboardScreen(),
      overrides: mostCoreOverrides(
        selectedProject: MostTestData.project(),
        dashboardWidgets: widgets,
        isolateLocalStorage: true,
      ),
    );
    for (final route in ['project_selection', 'project-management']) {
      final card = find.text('Module $route');
      await tester.ensureVisible(card);
      await tester.tap(card);
      await _pumpFrames(tester);
      expect(find.byType(ProjectManagementScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _pumpFrames(tester);
      expect(find.byType(DashboardScreen), findsOneWidget);
    }
  });
}

const _retiredHistoryMessage =
    'Обновите приложение МОСТ, чтобы открыть новый помощник.';

const _navigationTargets = <(String, String, Type)>[
  ('AI-ассистент', 'Ассистент', AiAssistantHomeScreen),
  ('Заявки объекта', 'Заявки', SiteRequestsScreen),
  ('Проект', 'Проект', ProjectManagementScreen),
  ('Согласование заявок', 'Согласовать', SiteRequestsScreen),
  ('Склад', 'Склад', WarehouseScreen),
  ('График работ', 'График', ScheduleScreen),
  ('Журнал работ', 'Журнал', ConstructionJournalScreen),
  ('Контроль качества', 'Качество', QualityControlScreen),
  ('Охрана труда', 'Безопасность', SafetyScreen),
  ('Техника и оборудование', 'Техника', MachineryOperationsScreen),
  ('Выработка', 'Выработка', ProductionLaborScreen),
  ('Явка сотрудников', 'Явка', WorkforceAttendanceScreen),
  ('Сдача-приемка', 'Приемка', HandoverAcceptanceScreen),
  ('Рабочие процессы', 'Процессы', WorkflowManagementScreen),
  ('Учет времени', 'Время', TimeTrackingScreen),
  ('Сметы', 'Сметы', BudgetEstimatesScreen),
  ('Снабжение', 'Снабжение', ProcurementScreen),
  ('Договоры', 'Договоры', ContractManagementScreen),
  ('Изменения', 'Изменения', ChangeManagementScreen),
  ('Исполнительная документация', 'Документы', ExecutiveDocumentationScreen),
  ('Справочники', 'Справочники', CatalogManagementScreen),
  ('Бригады', 'Бригады', BrigadesScreen),
  ('Видеонаблюдение', 'Видео', VideoMonitoringScreen),
];

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var frame = 0; frame < 8; frame += 1) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition,
  String reason, {
  String Function()? failureDetails,
}) async {
  for (var frame = 0; frame < 100; frame += 1) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) return;
  }
  expect(
    condition(),
    isTrue,
    reason: failureDetails == null ? reason : '$reason. ${failureDetails()}',
  );
}

Future<void> _searchFor(
  WidgetTester tester,
  Finder hub,
  Finder search,
  String query,
) async {
  await tester.ensureVisible(search);
  await _waitUntil(
    tester,
    () => search.hitTestable().evaluate().isNotEmpty,
    'Search must be tappable for $query',
  );
  await tester.tap(search);
  await _waitUntil(
    tester,
    () => tester.widget<TextField>(search).focusNode?.hasFocus == true,
    'Field must receive focus',
  );
  await tester.enterText(search, query);
  await _waitUntil(
    tester,
    () => tester.widget<TextField>(search).controller?.text == query,
    'Search must contain $query',
    failureDetails: () => _sectionState(tester, hub, search),
  );
  FocusManager.instance.primaryFocus?.unfocus();
  await _waitUntil(
    tester,
    () =>
        tester.view.viewInsets.bottom == 0 &&
        tester.widget<TextField>(search).controller?.text == query,
    'Keyboard must close without losing $query',
    failureDetails: () => _sectionState(tester, hub, search),
  );
}

String _sectionState(WidgetTester tester, Finder hub, Finder search) {
  final fields = search.evaluate();
  final text =
      fields.length == 1
          ? tester.widget<TextField>(search).controller?.text
          : null;
  final labels =
      find
          .descendant(of: hub, matching: find.byType(Text))
          .evaluate()
          .map((element) => (element.widget as Text).data)
          .whereType<String>();
  return 'search=$text; labels=${labels.join(' | ')}';
}
