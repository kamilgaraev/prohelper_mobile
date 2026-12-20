import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/providers/module_provider.dart';
import '../../../core/services/permission_service.dart';
import '../../most_assistant/presentation/most_assistant_home_screen.dart';
import '../domain/knowledge_hub_provider.dart';
import 'knowledge_article_screen.dart';

class KnowledgeHubScreen extends ConsumerStatefulWidget {
  const KnowledgeHubScreen({
    super.key,
    this.contextKey,
    this.moduleSlug,
    this.permissionKey,
  });
  final String? contextKey;
  final String? moduleSlug;
  final String? permissionKey;
  @override
  ConsumerState<KnowledgeHubScreen> createState() => _KnowledgeHubScreenState();
}

class _KnowledgeHubScreenState extends ConsumerState<KnowledgeHubScreen> {
  final _query = TextEditingController();
  @override
  void initState() {
    super.initState();
    ref.listenManual(knowledgeAccessScopeProvider, (previous, next) {
      if (previous != next) _query.clear();
    });
  }

  @override
  void didUpdateWidget(covariant KnowledgeHubScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.contextKey != widget.contextKey ||
        oldWidget.moduleSlug != widget.moduleSlug ||
        oldWidget.permissionKey != widget.permissionKey) {
      _query.clear();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scope = ref.watch(knowledgeAccessScopeProvider);
    if (scope == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('База знаний')),
        body: const Center(
          child: Text(
            'База знаний недоступна. Войдите в систему и выберите организацию.',
          ),
        ),
      );
    }
    final provider = knowledgeHubProvider((
      contextKey: widget.contextKey,
      moduleSlug: widget.moduleSlug,
      permissionKey: widget.permissionKey,
    ));
    final state = ref.watch(provider);
    final notifier = ref.read(provider.notifier);
    final permissions = ref.watch(permissionServiceProvider);
    final canChat =
        permissions.canAccessModule(AppModule.aiAssistant) &&
        permissions.hasPermission('ai_assistant.chat');
    return Scaffold(
      appBar: AppBar(title: const Text('База знаний')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _query,
                      enabled: !state.isLoading && !state.isLoadingMore,
                      onSubmitted: notifier.setQuery,
                      textInputAction: TextInputAction.search,
                      decoration: const InputDecoration(
                        labelText: 'Поиск статей',
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Найти',
                    onPressed:
                        (state.isLoading || state.isLoadingMore)
                            ? null
                            : () => notifier.setQuery(_query.text),
                    icon: const Icon(Icons.search),
                  ),
                ],
              ),
            ),
            if (canChat)
              TextButton.icon(
                onPressed:
                    () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const MostAssistantHomeScreen(),
                      ),
                    ),
                icon: const Icon(Icons.smart_toy_outlined),
                label: const Text('Открыть помощника МОСТ'),
              ),
            if (state.isLoading)
              const LinearProgressIndicator(semanticsLabel: 'Загрузка статей'),
            if (state.error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  children: [
                    Semantics(liveRegion: true, child: Text(state.error!)),
                    TextButton(
                      onPressed: () => notifier.load(refresh: true),
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => notifier.load(refresh: true),
                child: ListView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  itemCount: state.articles.length + 1,
                  itemBuilder: (_, index) {
                    if (index == state.articles.length) {
                      if (state.hasMore) {
                        return TextButton(
                          onPressed: state.isLoadingMore ? null : notifier.load,
                          child: const Text('Показать ещё'),
                        );
                      }
                      if (!state.isLoading &&
                          state.articles.isEmpty &&
                          state.error == null) {
                        return const Padding(
                          padding: EdgeInsets.all(20),
                          child: Text('Статьи не найдены.'),
                        );
                      }
                      return const SizedBox.shrink();
                    }
                    final article = state.articles[index];
                    return ListTile(
                      title: Text(article.title),
                      subtitle:
                          article.excerpt == null
                              ? null
                              : Text(
                                article.excerpt!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap:
                          () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder:
                                  (_) => KnowledgeArticleScreen(
                                    slug: article.slug,
                                    title: article.title,
                                  ),
                            ),
                          ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
