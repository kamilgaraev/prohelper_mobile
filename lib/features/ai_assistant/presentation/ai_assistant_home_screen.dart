import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_error_state.dart';
import '../../../core/widgets/app_loading_state.dart';
import '../data/ai_assistant_models.dart';
import '../domain/ai_assistant_provider.dart';
import 'ai_assistant_chat_screen.dart';
import 'ai_assistant_menu.dart';

class AiAssistantHomeScreen extends ConsumerStatefulWidget {
  const AiAssistantHomeScreen({super.key});

  @override
  ConsumerState<AiAssistantHomeScreen> createState() =>
      _AiAssistantHomeScreenState();
}

class _AiAssistantHomeScreenState extends ConsumerState<AiAssistantHomeScreen> {
  String? _query;

  Future<void> _openChat({int? conversationId, String? prompt}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => AiAssistantChatScreen(
              conversationId: conversationId,
              initialPrompt: prompt,
            ),
      ),
    );
  }

  Future<void> _choosePrompt() async {
    final prompt = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder:
          (context) => _Sheet(
            title: 'Быстрый старт',
            child: AiAssistantPrompts(
              prompts: const [
                'Какие риски сейчас есть на проекте?',
                'Сколько денег осталось в бюджете?',
                'Какие работы отстают от графика?',
                'Какие подрядчики требуют внимания?',
              ],
              onTap: (value) => Navigator.pop(context, value),
            ),
          ),
    );
    if (mounted && prompt != null) await _openChat(prompt: prompt);
  }

  void _showStatistics(AiAssistantHomeModel home) {
    final usage = home.usage;
    final balance = home.balance;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder:
          (context) => _Sheet(
            title: 'Статистика помощника',
            child: DefaultTextStyle(
              style: AppTypography.bodyLarge(context).copyWith(height: 1.65),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Запросов: ${usage.used}'),
                  if (usage.tokensUsed != null)
                    Text('Токенов: ${usage.tokensUsed}'),
                  if (usage.costRub != null)
                    Text('Стоимость: ${usage.costRub!.toStringAsFixed(2)} ₽'),
                  const Divider(height: 24),
                  Text(
                    balance == null
                        ? 'Баланс не загружен'
                        : 'Доступно ${balance.available} ед. МОСТ',
                  ),
                  if (balance?.billingMode == 'shadow')
                    Text(
                      'Списания выключены. Показана оценка расхода, фактическое списание — 0.',
                      style: AppTypography.bodyMedium(context),
                    ),
                ],
              ),
            ),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(aiAssistantHomeProvider);
    final home = state.home;
    final colors = Theme.of(context).colorScheme;
    final all = home?.conversations ?? const <AiConversationModel>[];
    final query = _query?.trim().toLowerCase() ?? '';
    final conversations =
        query.isEmpty
            ? all
            : all
                .where(
                  (item) =>
                      item.title.toLowerCase().contains(query) ||
                      (item.lastMessagePreview?.toLowerCase().contains(query) ??
                          false),
                )
                .toList(growable: false);
    final compact =
        MediaQuery.sizeOf(context).width < 360 ||
        MediaQuery.textScalerOf(context).scale(16) > 19;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Text(
          'Помощник МОСТ',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              compact
                  ? AppTypography.bodyLarge(context)
                  : AppTypography.h2(context),
        ),
        actions: [
          AiAssistantMenu(
            onStatistics: home == null ? null : () => _showStatistics(home),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: RefreshIndicator(
              onRefresh:
                  () => ref.read(aiAssistantHomeProvider.notifier).load(),
              child: CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(18, 12, 18, 10),
                    sliver: SliverToBoxAdapter(
                      child: Row(
                        children: [
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () => _openChat(),
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('Новый чат'),
                            ),
                          ),
                          if (home != null) ...[
                            const SizedBox(width: 10),
                            if (compact)
                              IconButton(
                                tooltip: 'Быстрый старт',
                                onPressed: _choosePrompt,
                                icon: const Icon(
                                  Icons.tips_and_updates_outlined,
                                ),
                              )
                            else
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: colors.onSurface,
                                ),
                                onPressed: _choosePrompt,
                                icon: const Icon(
                                  Icons.tips_and_updates_outlined,
                                ),
                                label: const Text('Примеры'),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (state.isLoading && home == null)
                    const SliverToBoxAdapter(
                      child: AppLoadingState(message: 'Загружаем диалоги'),
                    )
                  else if (state.error != null && home == null)
                    SliverPadding(
                      padding: const EdgeInsets.all(16),
                      sliver: SliverToBoxAdapter(
                        child: AppErrorState(
                          title: 'Не удалось загрузить диалоги',
                          description: state.error,
                          onRetry:
                              () =>
                                  ref
                                      .read(aiAssistantHomeProvider.notifier)
                                      .load(),
                        ),
                      ),
                    )
                  else ...[
                    if (home?.balance?.billingMode == 'shadow')
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 18),
                          child: Text(
                            'Списания выключены. Показана оценка расхода, фактическое списание — 0.',
                            style: AppTypography.bodyMedium(context),
                          ),
                        ),
                      ),
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(18, 8, 10, 4),
                      sliver: SliverToBoxAdapter(
                        child: Row(
                          children: [
                            Expanded(
                              child:
                                  _query == null
                                      ? Semantics(
                                        header: true,
                                        child: Text(
                                          'Диалоги',
                                          style: AppTypography.h2(context),
                                        ),
                                      )
                                      : TextField(
                                        autofocus: true,
                                        decoration: const InputDecoration(
                                          hintText: 'Поиск по диалогам',
                                          hintMaxLines: 1,
                                        ),
                                        onChanged:
                                            (value) =>
                                                setState(() => _query = value),
                                      ),
                            ),
                            if (all.isNotEmpty || _query != null)
                              IconButton(
                                tooltip:
                                    _query == null
                                        ? 'Найти диалог'
                                        : 'Закрыть поиск',
                                icon: Icon(
                                  _query == null
                                      ? Icons.search_rounded
                                      : Icons.close_rounded,
                                ),
                                onPressed:
                                    () => setState(
                                      () => _query = _query == null ? '' : null,
                                    ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    SliverList.builder(
                      itemCount: conversations.length,
                      itemBuilder: (_, index) {
                        final item = conversations[index];
                        return _ConversationRow(
                          key: ValueKey(item.stableId),
                          conversation: item,
                          onOpen: () => _openChat(conversationId: item.id),
                        );
                      },
                    ),
                    if (conversations.isEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                          child: Text(
                            all.isEmpty
                                ? 'История пока пуста. Начните новый чат или выберите пример вопроса.'
                                : 'В загруженных диалогах совпадений нет.',
                            style: AppTypography.bodyMedium(
                              context,
                            ).copyWith(color: colors.onSurfaceVariant),
                          ),
                        ),
                      ),
                    if (home?.nextPage != null)
                      SliverToBoxAdapter(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.onSurface,
                          ),
                          onPressed:
                              state.isLoading
                                  ? null
                                  : () =>
                                      ref
                                          .read(
                                            aiAssistantHomeProvider.notifier,
                                          )
                                          .loadMore(),
                          child: const Text('Ещё диалоги'),
                        ),
                      ),
                    if (state.error != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            state.error!,
                            style: AppTypography.bodyMedium(
                              context,
                            ).copyWith(color: colors.error),
                          ),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: AppTypography.h2(context)),
          const SizedBox(height: 12),
          child,
        ],
      ),
    ),
  );
}

class _ConversationRow extends StatelessWidget {
  const _ConversationRow({
    super.key,
    required this.conversation,
    required this.onOpen,
  });
  final AiConversationModel conversation;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final last =
        (conversation.lastMessageAt ?? conversation.updatedAt)?.toLocal();
    final preview = conversation.lastMessagePreview?.trim().replaceAll(
      RegExp(r'\s+'),
      ' ',
    );
    final meta = [
      if (last != null) DateFormat('dd.MM.yyyy · HH:mm').format(last),
      'Сообщений: ${conversation.messagesCount}',
      if (!conversation.canWrite) 'Только просмотр',
    ];
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              Text(
                conversation.title.isEmpty
                    ? 'Диалог #${conversation.id}'
                    : conversation.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodyLarge(
                  context,
                ).copyWith(height: 1.3, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                preview == null || preview.isEmpty
                    ? 'Сообщений пока нет'
                    : preview,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodyMedium(
                  context,
                ).copyWith(height: 1.4, fontWeight: FontWeight.w400),
              ),
              const SizedBox(height: 6),
              Text(
                meta.join('  ·  '),
                style: AppTypography.caption(
                  context,
                ).copyWith(fontSize: 13, color: colors.onSurfaceVariant),
              ),
              const SizedBox(height: 14),
              Divider(height: 1, color: colors.outlineVariant),
            ],
          ),
        ),
      ),
    );
  }
}
