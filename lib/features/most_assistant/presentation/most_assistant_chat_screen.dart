import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../data/most_chat_models.dart';
import '../domain/most_chat_provider.dart';

class MostAssistantChatScreen extends ConsumerStatefulWidget {
  const MostAssistantChatScreen({
    super.key,
    required this.scope,
    required this.conversationId,
  });
  final MostChatScope scope;
  final String conversationId;

  @override
  ConsumerState<MostAssistantChatScreen> createState() => _ChatState();
}

class _ChatState extends ConsumerState<MostAssistantChatScreen> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  bool _editingRejected = false;
  @override
  void dispose() {
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _latest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final scope = ref.watch(mostChatScopeProvider);
    final key = (scope: widget.scope, id: widget.conversationId);
    if (scope != widget.scope) {
      return Scaffold(
        appBar: AppBar(title: const Text('Помощник МОСТ')),
        body: const Center(child: Text('Доступ к диалогу недоступен.')),
      );
    }
    final state = ref.watch(mostChatProvider(key));
    final notifier = ref.read(mostChatProvider(key).notifier);
    ref.listen(mostChatProvider(key), (previous, next) {
      if (previous != null &&
          previous.messages.length != next.messages.length &&
          (!_scroll.hasClients || _scroll.offset < 100)) {
        _latest();
      }
    });
    final pending = state.pending;
    final editing = _editingRejected && state.pendingRejected;
    final canCompose =
        state.loaded &&
        !state.blocked &&
        !state.active &&
        (pending == null || editing);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Помощник МОСТ'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: state.blocked ? null : notifier.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child:
            state.blocked
                ? const Center(child: Text('Доступ к диалогу недоступен.'))
                : Column(
                  children: [
                    if (!state.loaded && state.error == null)
                      const Expanded(
                        child: Center(
                          child: CircularProgressIndicator(
                            semanticsLabel: 'Загрузка истории',
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child:
                            state.messages.isEmpty
                                ? const Center(
                                  child: Padding(
                                    padding: EdgeInsets.all(20),
                                    child: Text('Задайте вопрос помощнику.'),
                                  ),
                                )
                                : NotificationListener<ScrollEndNotification>(
                                  onNotification: (_) {
                                    setState(() {});
                                    return false;
                                  },
                                  child: ListView.builder(
                                    controller: _scroll,
                                    reverse: true,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 12,
                                    ),
                                    itemCount: state.messages.length,
                                    itemBuilder: (_, index) {
                                      final message =
                                          state.messages[state.messages.length -
                                              index -
                                              1];
                                      return _Message(
                                        key: ValueKey(message.id),
                                        message: message,
                                        onShown:
                                            () => notifier.acknowledge(message),
                                      );
                                    },
                                  ),
                                ),
                      ),
                    if (state.error != null)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            state.error!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      ),
                    if (pending != null && !editing)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              state.pendingRejected
                                  ? 'Отправка отклонена'
                                  : 'Ожидает подтверждения отправки',
                            ),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 100),
                              child: SingleChildScrollView(
                                child: SelectableText(pending.text),
                              ),
                            ),
                            if (state.pendingRejected)
                              TextButton(
                                onPressed:
                                    state.busy
                                        ? null
                                        : () => setState(() {
                                          _editingRejected = true;
                                          _text.text = pending.text;
                                        }),
                                child: const Text('Изменить сообщение'),
                              )
                            else
                              OutlinedButton(
                                onPressed:
                                    state.busy ? null : notifier.retryPending,
                                child: const Text('Повторить отправку'),
                              ),
                          ],
                        ),
                      ),
                    for (final turn in state.turns.where((turn) => turn.active))
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                liveRegion: true,
                                child: Text('Помощник готовит ответ…'),
                              ),
                            ),
                            TextButton(
                              onPressed:
                                  state.busy
                                      ? null
                                      : () => notifier.stop(turn.id),
                              child: const Text('Остановить'),
                            ),
                          ],
                        ),
                      ),
                    if (state.turns.isNotEmpty &&
                        !state.active &&
                        state.turns.first.state != 'completed')
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            state.turns.first.state == 'stopped'
                                ? 'Ответ остановлен.'
                                : 'Запрос завершён без полного ответа.',
                          ),
                        ),
                      ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _text,
                              enabled: canCompose,
                              minLines: 1,
                              maxLines: 6,
                              onChanged: (_) => setState(() {}),
                              decoration: const InputDecoration(
                                labelText: 'Сообщение',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            tooltip: 'Отправить',
                            onPressed:
                                canCompose &&
                                        !state.busy &&
                                        _text.text.trim().isNotEmpty
                                    ? () async {
                                      final input = _text.text;
                                      if (await notifier.send(
                                            input,
                                            replaceRejected: editing,
                                          ) &&
                                          mounted &&
                                          _text.text == input) {
                                        setState(() {
                                          _editingRejected = false;
                                          _text.clear();
                                        });
                                        _latest();
                                      }
                                    }
                                    : null,
                            icon: const Icon(Icons.send),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}

class _Message extends StatefulWidget {
  const _Message({super.key, required this.message, required this.onShown});
  final MostMessage message;
  final VoidCallback onShown;
  @override
  State<_Message> createState() => _MessageState();
}

class _MessageState extends State<_Message> {
  final _content = GlobalKey();
  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final theme = Theme.of(context);
    final user = message.role == 'user';
    final text = message.available ? message.text : null;
    if (text != null && message.ackRequired) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        final row = _content.currentContext?.findRenderObject();
        final viewport = Scrollable.of(context).context.findRenderObject();
        if (row is! RenderBox ||
            viewport is! RenderBox ||
            !row.hasSize ||
            !viewport.hasSize) {
          return;
        }
        final visible = (row.localToGlobal(Offset.zero) & row.size).overlaps(
          viewport.localToGlobal(Offset.zero) & viewport.size,
        );
        if (visible) widget.onShown();
      });
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment:
            user ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(
            user
                ? 'Вы'
                : message.fragment
                ? 'Помощник МОСТ · часть ответа'
                : 'Помощник МОСТ',
            style: theme.textTheme.labelMedium,
          ),
          const SizedBox(height: 4),
          Container(
            width: user ? null : double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color:
                  user
                      ? theme.colorScheme.primaryContainer
                      : theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(
              key: _content,
              text ??
                  (message.available
                      ? 'Этот ответ недоступен в мобильной версии.'
                      : 'Сообщение недоступно.'),
              style: theme.textTheme.bodyLarge?.copyWith(
                height: 1.5,
                color:
                    user
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
