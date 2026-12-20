import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/models/user_context.dart';
import 'package:prohelpers_mobile/core/services/permission_service.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_article_model.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_hub_repository.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/domain/knowledge_hub_provider.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/presentation/knowledge_hub_screen.dart';

class _Repository extends KnowledgeHubRepository {
  _Repository() : super(Dio());
  final queries = <(String?, String?)>[];
  @override
  Future<List<KnowledgeArticleModel>> fetchTree({
    String? moduleSlug,
    String? contextKey,
  }) async => [];
  @override
  Future<KnowledgeArticlePage> fetchArticles({
    int page = 1,
    int perPage = 20,
    String? query,
    String? moduleSlug,
    String? contextKey,
    String? permissionKey,
  }) async {
    queries.add((query, contextKey));
    final article = KnowledgeArticleModel(
      id: 1,
      title: query?.isNotEmpty == true ? 'Найденная статья' : 'Инструкция',
      slug: 'help',
    );
    return KnowledgeArticlePage(
      items: [article],
      currentPage: 1,
      lastPage: 1,
      perPage: perPage,
      total: 1,
    );
  }
}

void main() {
  testWidgets(
    'ищет обычные статьи с контекстом без вызовов старого помощника',
    (tester) async {
      final repository = _Repository();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            knowledgeHubProvider('site-requests').overrideWith(
              (ref) => KnowledgeHubNotifier(repository, 'site-requests'),
            ),
            permissionServiceProvider.overrideWithValue(
              PermissionService(
                context: UserContext.office,
                activeModules: {AppModule.aiAssistant},
              ),
            ),
          ],
          child: const MaterialApp(
            home: KnowledgeHubScreen(contextKey: 'site-requests'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Инструкция'), findsOneWidget);
      expect(repository.queries, [('', 'site-requests')]);
      expect(find.text('Открыть помощника МОСТ'), findsNothing);
      await tester.enterText(find.byType(TextField), 'заявка');
      await tester.tap(find.byTooltip('Найти'));
      await tester.pumpAndSettle();
      expect(repository.queries.last, ('заявка', 'site-requests'));
      expect(find.text('Найденная статья'), findsOneWidget);
    },
  );
  testWidgets(
    'shows the new assistant link only when chat permission is present',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            knowledgeHubProvider(
              null,
            ).overrideWith((ref) => KnowledgeHubNotifier(_Repository())),
            permissionServiceProvider.overrideWithValue(
              PermissionService(
                context: UserContext.office,
                activeModules: {AppModule.aiAssistant},
                grantedPermissions: {'ai_assistant.chat'},
              ),
            ),
          ],
          child: const MaterialApp(home: KnowledgeHubScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Открыть помощника МОСТ'), findsOneWidget);
    },
  );
}
