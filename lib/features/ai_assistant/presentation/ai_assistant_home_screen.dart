import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

import '../data/most_chat_models.dart';
import '../domain/most_chat_provider.dart';
import 'ai_assistant_chat_screen.dart';
import 'ai_assistant_menu.dart';

class AiAssistantHomeScreen extends ConsumerWidget {
  const AiAssistantHomeScreen({super.key});

  Future<void> _open(
    BuildContext context,
    WidgetRef ref,
    MostChatScope scope,
    MostConversation conversation,
  ) async {
    if (!context.mounted || ref.read(mostChatScopeProvider) != scope) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => AiAssistantChatScreen(
              scope: scope,
              conversationId: conversation.id,
            ),
      ),
    );
    if (context.mounted && ref.read(mostChatScopeProvider) == scope) {
      ref.invalidate(mostConversationsProvider(scope));
    }
  }

  Future<void> _create(
    BuildContext context,
    WidgetRef ref,
    MostChatScope scope,
  ) async {
    final conversation =
        await ref
            .read(mostConversationCreationProvider(scope).notifier)
            .create();
    if (conversation == null ||
        !context.mounted ||
        ref.read(mostChatScopeProvider) != scope) {
      return;
    }
    await _open(context, ref, scope, conversation);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(mostChatScopeProvider);
    if (scope == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Помощник МОСТ')),
        body: const Center(
          child: Text('Войдите в систему и выберите организацию.'),
        ),
      );
    }
    final list = ref.watch(mostConversationsProvider(scope));
    final creation = ref.watch(mostConversationCreationProvider(scope));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Помощник МОСТ'),
        actions: const [AiAssistantMenu()],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed:
                      creation.isLoading
                          ? null
                          : () => _create(context, ref, scope),
                  icon: const Icon(Icons.add),
                  label: const Text('Новый чат'),
                ),
              ),
            ),
            if (creation.hasError)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Semantics(
                  liveRegion: true,
                  child: const Text(
                    'Не удалось создать чат. Обновите список перед повтором.',
                  ),
                ),
              ),
            Expanded(
              child: list.when(
                loading:
                    () => const Center(
                      child: CircularProgressIndicator(
                        semanticsLabel: 'Загрузка диалогов',
                      ),
                    ),
                error:
                    (_, _) => Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('Не удалось загрузить диалоги.'),
                          TextButton(
                            onPressed:
                                () => ref.invalidate(
                                  mostConversationsProvider(scope),
                                ),
                            child: const Text('Повторить'),
                          ),
                        ],
                      ),
                    ),
                data:
                    (items) => RefreshIndicator(
                      onRefresh: () async {
                        ref.invalidate(mostConversationsProvider(scope));
                        await ref.read(mostConversationsProvider(scope).future);
                      },
                      child:
                          items.isEmpty
                              ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: const [
                                  Padding(
                                    padding: EdgeInsets.all(20),
                                    child: Text('Здесь появятся ваши диалоги.'),
                                  ),
                                ],
                              )
                              : ListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                itemCount: items.length,
                                itemBuilder: (_, index) {
                                  final item = items[index];
                                  return ListTile(
                                    key: ValueKey(item.id),
                                    leading: const Icon(
                                      Icons.chat_bubble_outline,
                                    ),
                                    title: Text(
                                      'Диалог от ${DateFormat('dd.MM.yyyy HH:mm').format(item.updatedAt.toLocal())}',
                                    ),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap:
                                        () => _open(context, ref, scope, item),
                                  );
                                },
                              ),
                    ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
