import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/storage/secure_storage_service.dart';
import 'package:prohelpers_mobile/core/models/user_context.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/services/permission_service.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_repository.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_session_identity.dart';
import 'package:prohelpers_mobile/features/auth/data/user_model.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_session_provider.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_article_model.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_hub_repository.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/domain/knowledge_hub_provider.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/presentation/knowledge_hub_screen.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/presentation/widgets/knowledge_context_help_button.dart';

import 'package:prohelpers_mobile/features/most_assistant/data/most_chat_repository.dart';
import 'package:prohelpers_mobile/features/most_assistant/presentation/most_assistant_home_screen.dart';

import '../../../helpers/mobile_integration_test_helpers.dart';

class _Auth extends AuthNotifier {
  _Auth()
    : super(
        AuthRepository(Dio(), SecureStorageService()),
        SecureStorageService(),
        autoCheckAuth: false,
      ) {
    setScope(1, 10, 'first');
  }
  void setScope(int userId, int organization, String session) {
    final user =
        User()
          ..serverId = userId
          ..currentOrganizationId = organization
          ..email = 'fixture@example.test'
          ..name = 'Fixture'
          ..roles = []
          ..organizationsJson = '[]'
          ..permissionsJson = '{}';
    state = AuthAuthenticated(
      user,
      sessionIdentity: AuthSessionIdentity(
        userId: userId,
        organizationId: organization,
        sessionId: session,
      ),
    );
  }
}

class _DelayedRepository extends KnowledgeHubRepository {
  _DelayedRepository() : super(Dio());
  final pages = <Completer<KnowledgeArticlePage>>[];
  final tokens = <CancelToken?>[];
  @override
  Future<KnowledgeArticlePage> fetchArticles({
    int page = 1,
    int perPage = 20,
    String? query,
    String? moduleSlug,
    String? contextKey,
    String? permissionKey,
    CancelToken? cancelToken,
  }) {
    final pending = Completer<KnowledgeArticlePage>();
    pages.add(pending);
    tokens.add(cancelToken);
    return pending.future;
  }
}

KnowledgeArticlePage _page(String title) => KnowledgeArticlePage(
  items: [KnowledgeArticleModel(id: 1, title: title, slug: 'fixture')],
  currentPage: 1,
  lastPage: 1,
  perPage: 20,
  total: 1,
);
Map<String, dynamic> _article(String title, String slug) => {
  'id': 12,
  'title': title,
  'slug': slug,
  'plain_text': 'Обычная инструкция',
};
Map<String, dynamic> _payload(Object value) => {'success': true, 'data': value};

ProviderContainer _container(
  KnowledgeHubRepository repository, {
  Set<AppModule> modules = const {},
  Set<String> grants = const {},
  MostChatRepository? chatRepository,
}) => ProviderContainer(
  overrides: [
    authProvider.overrideWith((ref) => _Auth()),
    permissionServiceProvider.overrideWithValue(
      PermissionService(
        context: UserContext.office,
        activeModules: modules,
        grantedPermissions: grants,
      ),
    ),
    if (chatRepository != null)
      mostChatRepositoryProvider.overrideWithValue(chatRepository),
    knowledgeHubRepositoryProvider.overrideWithValue(repository),
  ],
);

void main() {
  testWidgets('ссылка на МОСТ требует активный модуль и право чата', (
    tester,
  ) async {
    for (final (modules, grants) in [
      (<AppModule>{AppModule.aiAssistant}, <String>{}),
      (<AppModule>{}, <String>{'ai_assistant.chat'}),
      (<AppModule>{AppModule.aiAssistant}, <String>{'ai_assistant.chat'}),
    ]) {
      final queue =
          TestDioResponseQueue()
            ..respond(
              'GET',
              '/knowledge-hub/articles',
              _payload([_article('Инструкция', 'request')]),
            )
            ..respond('GET', '/most-assistant/conversations', _payload([]));
      final dio = queue.buildDio();
      final container = _container(
        KnowledgeHubRepository(dio),
        modules: modules,
        grants: grants,
        chatRepository: MostChatRepository(dio),
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: KnowledgeHubScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Инструкция'), findsOneWidget);
      final canChat = modules.isNotEmpty && grants.isNotEmpty;
      expect(
        find.text('Открыть помощника МОСТ'),
        canChat ? findsOneWidget : findsNothing,
      );
      if (canChat) {
        await tester.tap(find.text('Открыть помощника МОСТ'));
        await tester.pumpAndSettle();
        expect(find.byType(MostAssistantHomeScreen), findsOneWidget);
        expect(find.text('Здесь появятся ваши диалоги.'), findsOneWidget);
      }
      expect(queue.requests.map((r) => r.path), [
        '/knowledge-hub/articles',
        if (canChat) '/most-assistant/conversations',
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets(
    'контекстная справка открывает список, поиск и обычную статью через штатные GET',
    (tester) async {
      final queue =
          TestDioResponseQueue()
            ..respond(
              'GET',
              '/knowledge-hub/articles',
              _payload([_article('Инструкция', 'request')]),
            )
            ..respond(
              'GET',
              '/knowledge-hub/search',
              _payload([_article('Найденная статья', 'request')]),
            )
            ..respond(
              'GET',
              '/knowledge-hub/articles/request',
              _payload(_article('Найденная статья', 'request')),
            );
      final container = _container(KnowledgeHubRepository(queue.buildDio()));
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: KnowledgeContextHelpButton(
                contextKey: 'site_requests.index',
                moduleSlug: 'site-requests',
                permissionKey: 'site_requests.view',
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Нужна помощь?'));
      await tester.pumpAndSettle();
      expect(find.text('База знаний'), findsOneWidget);
      expect(find.text('Инструкция'), findsOneWidget);
      expect(queue.requests.single.path, '/knowledge-hub/articles');
      expect(
        queue.requests.single.queryParameters,
        containsPair('context_key', 'site_requests.index'),
      );
      expect(
        queue.requests.single.queryParameters,
        containsPair('module_slug', 'site-requests'),
      );
      expect(
        queue.requests.single.queryParameters,
        containsPair('permission_key', 'site_requests.view'),
      );
      await tester.enterText(find.byType(TextField), 'заявка');
      await tester.tap(find.byTooltip('Найти'));
      await tester.pumpAndSettle();
      expect(find.text('Найденная статья'), findsOneWidget);
      expect(queue.requests.last.path, '/knowledge-hub/search');
      expect(queue.requests.last.queryParameters, containsPair('q', 'заявка'));
      expect(
        queue.requests.last.queryParameters,
        containsPair('context_key', 'site_requests.index'),
      );
      await tester.tap(find.text('Найденная статья'));
      await tester.pumpAndSettle();
      expect(find.text('Обычная инструкция'), findsOneWidget);
      expect(queue.requests.last.path, '/knowledge-hub/articles/request');
      expect(
        queue.requests.every(
          (request) =>
              request.method == 'GET' &&
              request.path.startsWith('/knowledge-hub/'),
        ),
        isTrue,
      );
      expect(find.text('Спросить'), findsNothing);
      expect(find.text('Открыть помощника МОСТ'), findsNothing);
      (container.read(authProvider.notifier) as _Auth).setScope(
        1,
        20,
        'second',
      );
      await tester.pumpAndSettle();
      expect(find.text('Обычная инструкция'), findsNothing);
      expect(find.text('Статья недоступна.'), findsOneWidget);
      expect(
        queue.requests.where(
          (request) => request.path == '/knowledge-hub/articles/request',
        ),
        hasLength(1),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('отмена старого запроса при смене организации и пользователя', (
    tester,
  ) async {
    final repository = _DelayedRepository();
    final container = _container(repository);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: KnowledgeHubScreen()),
      ),
    );
    await tester.pump();
    expect(repository.pages, hasLength(1));
    container.read(authOrganizationSwitchCountProvider.notifier).state = 1;
    await tester.pump();
    await tester.pump();
    expect(repository.tokens.first?.isCancelled, isTrue);
    expect(find.textContaining('База знаний недоступна'), findsOneWidget);
    expect(repository.pages, hasLength(1));
    (container.read(authProvider.notifier) as _Auth).setScope(2, 20, 'second');
    container.read(authOrganizationSwitchCountProvider.notifier).state = 0;
    await tester.pump();
    expect(repository.pages, hasLength(2));
    repository.pages.first.complete(_page('Старая статья'));
    repository.pages.last.complete(_page('Новая статья'));
    await tester.pumpAndSettle();
    expect(find.text('Старая статья'), findsNothing);
    expect(find.text('Новая статья'), findsOneWidget);
    (container.read(authProvider.notifier) as _Auth).setScope(3, 20, 'third');
    await tester.pump();
    expect(repository.pages, hasLength(3));
    expect(find.text('Новая статья'), findsNothing);
    repository.pages.last.complete(_page('Статья другого пользователя'));
    await tester.pumpAndSettle();
    expect(find.text('Статья другого пользователя'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '403 при загрузке статей показывает запрет и допускает обычный повтор',
    (tester) async {
      final paths = <String>[];
      var denied = true;
      final dio = Dio(
        BaseOptions(baseUrl: 'https://test.invalid/api/v1/mobile'),
      );
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            paths.add('${options.method} ${options.path}');
            if (denied) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response(
                    requestOptions: options,
                    statusCode: 403,
                    data: {'message': 'Доступ запрещён'},
                  ),
                  type: DioExceptionType.badResponse,
                ),
              );
            } else {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: _payload([_article('Доступная статья', 'request')]),
                ),
              );
            }
          },
        ),
      );
      final container = _container(KnowledgeHubRepository(dio));
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: KnowledgeHubScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('База знаний недоступна.'), findsOneWidget);
      denied = false;
      await tester.tap(find.text('Повторить'));
      await tester.pumpAndSettle();
      expect(find.text('Доступная статья'), findsOneWidget);
      expect(paths, [
        'GET /knowledge-hub/articles',
        'GET /knowledge-hub/articles',
      ]);
    },
  );
  testWidgets('при 403 обновления статьи старое содержимое скрывается', (
    tester,
  ) async {
    var denied = false;
    final paths = <String>[];
    final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid/api/v1/mobile'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          paths.add('${options.method} ${options.path}');
          if (options.path == '/knowledge-hub/articles') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: _payload([_article('Закрытая статья', 'request')]),
              ),
            );
          } else if (denied) {
            handler.reject(
              DioException(
                requestOptions: options,
                response: Response(
                  requestOptions: options,
                  statusCode: 403,
                  data: {'message': 'Доступ запрещён'},
                ),
                type: DioExceptionType.badResponse,
              ),
            );
          } else {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: _payload(_article('Закрытая статья', 'request')),
              ),
            );
          }
        },
      ),
    );
    final container = _container(KnowledgeHubRepository(dio));
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: KnowledgeHubScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Закрытая статья'));
    await tester.pumpAndSettle();
    expect(find.text('Обычная инструкция'), findsOneWidget);
    denied = true;
    final scope = container.read(knowledgeAccessScopeProvider)!;
    final refresh =
        container
            .read(
              knowledgeArticleDetailProvider((
                slug: 'request',
                scope: scope,
              )).notifier,
            )
            .load();
    await tester.pumpAndSettle();
    await refresh;
    expect(find.text('Обычная инструкция'), findsNothing);
    expect(find.text('Статья недоступна.'), findsOneWidget);
    expect(paths, [
      'GET /knowledge-hub/articles',
      'GET /knowledge-hub/articles/request',
      'GET /knowledge-hub/articles/request',
    ]);
  });
}
