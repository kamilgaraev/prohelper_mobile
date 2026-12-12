import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import 'ai_assistant_credits_screen.dart';
import 'ai_assistant_documents_screen.dart';
import 'ai_assistant_memory_screen.dart';

class AiAssistantMenu extends StatelessWidget {
  const AiAssistantMenu({super.key, this.onStatistics});

  final VoidCallback? onStatistics;

  @override
  Widget build(BuildContext context) {
    void open(Widget screen) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    }

    PopupMenuItem<VoidCallback> item(
      String label,
      IconData icon,
      VoidCallback onTap,
    ) => PopupMenuItem(
      value: onTap,
      child: Row(
        children: [
          Icon(icon, size: 22),
          const SizedBox(width: 12),
          Flexible(child: Text(label, style: AppTypography.bodyLarge(context))),
        ],
      ),
    );

    return PopupMenuButton<VoidCallback>(
      tooltip: 'Меню помощника',
      onSelected: (open) => open(),
      icon: const Icon(Icons.more_vert_rounded),
      itemBuilder:
          (_) => [
            item(
              'Документы',
              Icons.description_outlined,
              () => open(const AiAssistantDocumentsScreen()),
            ),
            item(
              'Память',
              Icons.psychology_outlined,
              () => open(const AiAssistantMemoryScreen()),
            ),
            item(
              'Баланс',
              Icons.account_balance_wallet_outlined,
              () => open(const AiAssistantCreditsScreen()),
            ),
            if (onStatistics != null)
              item('Статистика', Icons.bar_chart_rounded, onStatistics!),
          ],
    );
  }
}

class AiAssistantPrompts extends StatelessWidget {
  const AiAssistantPrompts({
    super.key,
    required this.prompts,
    required this.onTap,
  });

  final List<String> prompts;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final prompt in prompts)
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: Theme.of(context).colorScheme.onSurface,
            minimumSize: const Size(0, 52),
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
            alignment: Alignment.centerLeft,
          ),
          onPressed: () => onTap(prompt),
          child: Row(
            children: [
              Expanded(
                child: Text(prompt, style: AppTypography.bodyLarge(context)),
              ),
              const SizedBox(width: 12),
              const Icon(Icons.arrow_outward_rounded, size: 20),
            ],
          ),
        ),
    ],
  );
}
