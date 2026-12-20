import 'package:flutter/material.dart';

import '../../../core/theme/app_typography.dart';
import 'ai_assistant_credits_screen.dart';
import 'ai_assistant_documents_screen.dart';

class AiAssistantMenu extends StatelessWidget {
  const AiAssistantMenu({super.key});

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
              'Баланс',
              Icons.account_balance_wallet_outlined,
              () => open(const AiAssistantCreditsScreen()),
            ),
          ],
    );
  }
}
