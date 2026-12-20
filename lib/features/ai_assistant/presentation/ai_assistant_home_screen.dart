import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

import '../data/most_chat_models.dart';
import '../data/most_chat_repository.dart';
import '../domain/most_chat_provider.dart';
import 'ai_assistant_chat_screen.dart';
import 'ai_assistant_menu.dart';

class AiAssistantHomeScreen extends ConsumerStatefulWidget {
  const AiAssistantHomeScreen({super.key});
  @override
  ConsumerState<AiAssistantHomeScreen> createState() => _HomeState();
}

class _HomeState extends ConsumerState<AiAssistantHomeScreen> {
  CancelToken? _creating;
  String? _error;
  @override
  void dispose() {
    _creating?.cancel();
    super.dispose();
  }

  Future<void> _open(MostChatScope scope, MostConversation conversation) async {
    if (!mounted || ref.read(mostChatScopeProvider) != scope) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => AiAssistantChatScreen(
              scope: scope,
              conversationId: conversation.id,
            ),
      ),
    );
    if (mounted && ref.read(mostChatScopeProvider) == scope) {
      ref.invalidate(mostConversationsProvider(scope));
    }
  }

  Future<void> _create(MostChatScope scope) async {
    if (_creating != null) return;
    final cancel = CancelToken();
    setState(() {
      _creating = cancel;
      _error = null;
    });
    try {
      final conversation = await ref
          .read(mostChatRepositoryProvider)
          .create(cancel);
      if (!cancel.isCancelled &&
          mounted &&
          ref.read(mostChatScopeProvider) == scope) {
        ref.invalidate(mostConversationsProvider(scope));
        await _open(scope, conversation);
      }
    } catch (_) {
      if (!cancel.isCancelled && mounted) {
        setState(
          () =>
              _error =
                  'Не удалось создать чат. Обновите список перед повтором.',
        );
      }
    } finally {
      if (mounted && identical(_creating, cancel)) {
        setState(() => _creating = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = ref.watch(mostChatScopeProvider);
    ref.listen(mostChatScopeProvider, (previous, next) {
      if (previous != next) {
        _creating?.cancel();
        setState(() {
          _creating = null;
          _error = null;
        });
      }
    });
    if (scope == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Помощник МОСТ')),
        body: const Center(
          child: Text('Войдите в систему и выберите организацию.'),
        ),
      );
    }
    final list = ref.watch(mostConversationsProvider(scope));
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
                  onPressed: _creating == null ? () => _create(scope) : null,
                  icon: const Icon(Icons.add),
                  label: const Text('Новый чат'),
                ),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Semantics(liveRegion: true, child: Text(_error!)),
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
                                    onTap: () => _open(scope, item),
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
