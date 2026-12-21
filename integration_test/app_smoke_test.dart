import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:integration_test/integration_test.dart';
import 'package:prohelpers_mobile/features/auth/presentation/login_screen.dart';
import 'package:prohelpers_mobile/core/widgets/mobile_app_shell.dart';
import 'package:prohelpers_mobile/features/home/presentation/mobile_now_screen.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/presentation/knowledge_article_screen.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/presentation/knowledge_hub_screen.dart';
import 'package:prohelpers_mobile/features/navigation/presentation/mobile_more_screen.dart';
import 'package:prohelpers_mobile/features/notifications/presentation/notification_detail_screen.dart';
import 'package:prohelpers_mobile/features/notifications/presentation/notifications_screen.dart';
import 'package:prohelpers_mobile/features/projects/presentation/project_selection_screen.dart';
import 'package:prohelpers_mobile/features/projects/presentation/widgets/project_card.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_detail_screen.dart';
import 'package:prohelpers_mobile/main.dart';

import '../test/helpers/mobile_integration_test_helpers.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  configureMostIntegrationTestEnvironment();
  registerAppSmokeTests();
}

void registerAppSmokeTests() {
  testWidgets('login and project selection reach the active shell', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: mostCoreOverrides(
          storage: _LoginSmokeStorage(),
          authenticated: false,
          selectedProject: null,
          isolateLocalStorage: true,
        ),
        child: const MostApp(),
      ),
    );

    await tester.pump();

    expect(find.byType(LoginScreen), findsOneWidget);
    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), 'foreman@test.local');
    await tester.ensureVisible(fields.at(1));
    await tester.enterText(fields.at(1), 'fixture-password');
    FocusManager.instance.primaryFocus?.unfocus();
    await _waitUntil(
      tester,
      () => tester.view.viewInsets.bottom == 0,
      'Keyboard must close before submitting credentials',
    );
    await tester.pumpAndSettle();
    final login = find.text('Войти');
    await tester.ensureVisible(login);
    await _waitUntil(
      tester,
      () => login.hitTestable().evaluate().isNotEmpty,
      'Login button must be tappable',
    );
    await tester.tap(login);
    await _waitUntil(
      tester,
      () => find.byType(ProjectSelectionScreen).evaluate().isNotEmpty,
      'Successful login must open project selection',
    );

    final skipPin = find.text('Не сейчас');
    await _waitUntil(
      tester,
      () => skipPin.hitTestable().evaluate().isNotEmpty,
      'First login must offer offline access setup',
    );
    expect(find.text('Вход без связи'), findsOneWidget);
    await tester.tap(skipPin);
    await _waitUntil(
      tester,
      () => find.byType(AlertDialog).evaluate().isEmpty,
      'Offline access offer must close',
    );
    await tester.pumpAndSettle();

    final project = find.widgetWithText(
      ProjectCard,
      MostTestData.project().name,
    );
    await tester.ensureVisible(project);
    await _waitUntil(
      tester,
      () => project.hitTestable().evaluate().isNotEmpty,
      'Project card must be tappable',
    );
    await tester.tap(project);
    await _waitUntil(
      tester,
      () => find.byType(MobileAppShell).evaluate().isNotEmpty,
      'Selecting a project must open the shell',
    );
    expect(find.byType(MobileAppShell), findsOneWidget);
    expect(find.byType(MobileNowScreen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  testWidgets('authenticated user without project reaches project selection', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: mostCoreOverrides(
          selectedProject: null,
          isolateLocalStorage: true,
        ),
        child: const MostApp(),
      ),
    );

    await tester.pump();

    expect(find.byType(ProjectSelectionScreen), findsOneWidget);
  });

  testWidgets('selected project reaches active shell', (tester) async {
    final project = MostTestData.project();

    await tester.pumpWidget(
      ProviderScope(
        overrides: mostCoreOverrides(
          selectedProject: project,
          isolateLocalStorage: true,
        ),
        child: const MostApp(),
      ),
    );

    await tester.pump();

    expect(find.byType(MobileAppShell), findsOneWidget);
    expect(find.byType(MobileNowScreen), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Разделы'), findsOneWidget);
    expect(find.text('Я'), findsOneWidget);
  });

  testWidgets('notifications open linked site request detail', (tester) async {
    final project = MostTestData.project();

    final queue =
        TestDioResponseQueue()..respond('GET', '/site-requests/1001', {
          'success': true,
          'data': {
            'id': 1001,
            'project_id': 15,
            'title': 'Concrete delivery',
            'description': 'Concrete delivery for foundation works',
            'status': 'draft',
            'status_label': 'Draft',
            'priority': 'medium',
            'request_type': 'material_request',
          },
        });
    await pumpMostWidget(
      tester,
      const NotificationsScreen(),
      overrides: mostCoreOverrides(
        selectedProject: project,
        dio: queue.buildDio(),
        isolateLocalStorage: true,
      ),
    );
    await _pumpFrames(tester);

    expect(find.byType(NotificationsScreen), findsOneWidget);
    expect(find.text('Site request needs attention'), findsOneWidget);
    await tester.ensureVisible(find.text('Открыть'));
    await tester.tap(find.text('Открыть'));
    await _pumpFrames(tester);

    expect(find.byType(NotificationDetailScreen), findsOneWidget);
    await tester.ensureVisible(find.text('Открыть связанный раздел'));
    await tester.tap(find.text('Открыть связанный раздел'));
    await _pumpFrames(tester);

    expect(find.byType(SiteRequestDetailScreen), findsOneWidget);
    expect(find.text('Concrete delivery'), findsWidgets);
    expect(
      tester
          .widget<SiteRequestDetailScreen>(find.byType(SiteRequestDetailScreen))
          .id,
      1001,
    );
    expect(
      queue.requests.where(
        (r) => r.method == 'GET' && r.path == '/site-requests/1001',
      ),
      hasLength(1),
    );
  });

  testWidgets('ordinary help opens from profile, searches and returns', (
    tester,
  ) async {
    final queue =
        TestDioResponseQueue()
          ..respond('GET', '/knowledge-hub/articles', {
            'success': true,
            'data': [
              {'id': 12, 'slug': 'request', 'title': 'Инструкция МОСТ'},
            ],
          })
          ..respond('GET', '/knowledge-hub/search', {
            'success': true,
            'data': [
              {'id': 12, 'slug': 'request', 'title': 'Найденная инструкция'},
            ],
          })
          ..respond('GET', '/knowledge-hub/articles/request', {
            'success': true,
            'data': {
              'id': 12,
              'slug': 'request',
              'title': 'Найденная инструкция',
              'plain_text': 'Порядок работы с заявкой',
            },
          });
    await tester.pumpWidget(
      ProviderScope(
        overrides: mostCoreOverrides(
          selectedProject: MostTestData.project(),
          dio: queue.buildDio(),
          isolateLocalStorage: true,
        ),
        child: const MostApp(),
      ),
    );
    await _pumpFrames(tester);
    await tester.tap(find.text('Я'));
    await _pumpFrames(tester);
    expect(find.byType(MobileMoreScreen), findsOneWidget);
    await tester.ensureVisible(find.text('База знаний'));
    await tester.tap(find.text('База знаний'));
    await _pumpFrames(tester);
    expect(find.byType(KnowledgeHubScreen), findsOneWidget);
    expect(find.text('Инструкция МОСТ'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'заявка');
    await tester.tap(find.byTooltip('Найти'));
    FocusManager.instance.primaryFocus?.unfocus();
    await _pumpFrames(tester);
    expect(find.text('Найденная инструкция'), findsOneWidget);
    await tester.tap(find.text('Найденная инструкция'));
    await _pumpFrames(tester);
    expect(find.byType(KnowledgeArticleScreen), findsOneWidget);
    expect(find.text('Порядок работы с заявкой'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _pumpFrames(tester);
    expect(find.byType(KnowledgeHubScreen), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _pumpFrames(tester);
    expect(find.byType(MobileMoreScreen), findsOneWidget);
    final requests =
        queue.requests
            .where((r) => r.path.startsWith('/knowledge-hub/'))
            .toList();
    expect(requests.map((r) => '${r.method} ${r.path}'), [
      'GET /knowledge-hub/articles',
      'GET /knowledge-hub/search',
      'GET /knowledge-hub/articles/request',
    ]);
    expect(requests[1].queryParameters['q'], 'заявка');
    expect(
      queue.requests.where(
        (r) =>
            r.path.startsWith('/ai-assistant/') ||
            r.path.startsWith('/most-assistant/'),
      ),
      isEmpty,
    );
  });
}

Future<void> _pumpFrames(WidgetTester tester) async {
  for (var frame = 0; frame < 8; frame += 1) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition,
  String reason,
) async {
  for (var frame = 0; frame < 60; frame += 1) {
    await tester.pump(const Duration(milliseconds: 100));
    if (condition()) return;
  }
  expect(condition(), isTrue, reason: reason);
}

class _LoginSmokeStorage extends MemorySecureStorageService {
  bool _offered = false;

  @override
  Future<Map<String, dynamic>?> getQuickUnlock() async => null;

  @override
  Future<bool> wasQuickUnlockOffered(int userId) async => _offered;

  @override
  Future<void> markQuickUnlockOffered(int userId) async {
    _offered = true;
  }
}
