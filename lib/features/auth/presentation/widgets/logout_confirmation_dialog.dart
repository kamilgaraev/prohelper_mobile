import 'package:flutter/material.dart';

Future<bool> showLogoutConfirmationDialog(BuildContext context) async {
  final theme = Theme.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder:
        (dialogContext) => AlertDialog(
          title: const Text('Выйти из аккаунта?'),
          content: const Text(
            'Неотправленные файлы и фото с неподтверждённым результатом будут удалены с этого телефона. Чтобы проверить их, останьтесь в аккаунте и откройте «Не отправлено».',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Остаться'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: FilledButton.styleFrom(
                backgroundColor: theme.colorScheme.error,
                foregroundColor: theme.colorScheme.onError,
              ),
              icon: const Icon(Icons.logout_rounded),
              label: const Text('Выйти и удалить'),
            ),
          ],
        ),
  );

  return confirmed ?? false;
}
