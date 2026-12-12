import 'package:flutter/material.dart';

import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/pro_card.dart';
import '../../data/site_request_material_progress.dart';

class SiteRequestMaterialProgressCard extends StatelessWidget {
  const SiteRequestMaterialProgressCard({super.key, this.progress});

  final SiteRequestMaterialProgress? progress;

  @override
  Widget build(BuildContext context) {
    final value = progress;
    final theme = Theme.of(context);
    String quantity(double? amount) {
      if (amount == null) return 'Нет подтверждённых данных';
      final number = amount
          .toStringAsFixed(3)
          .replaceFirst(RegExp(r'\.?0+$'), '');
      return '$number ${value?.unit ?? ''}'.trim();
    }

    Widget fact(String label, String text) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: AppTypography.caption(context)),
          Text(text, style: AppTypography.bodyLarge(context)),
        ],
      ),
    );

    final confirmed = value?.quantitiesConfirmed == true;
    final warning =
        value?.scheduleRisk == 'late' || value?.scheduleRisk == 'overdue';
    final date = DateTime.tryParse(value?.remainingDeliveryDate ?? '');
    final dateText =
        date == null
            ? 'Срок остатка не подтверждён'
            : '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Обеспечение объекта', style: AppTypography.h2(context)),
          if (!confirmed)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                value == null
                    ? 'Получение на объекте не подтверждено. Складская приёмка не закрывает потребность объекта.'
                    : 'Принятое количество не подтверждено. Проверьте материал, единицы и входной контроль.',
                style: AppTypography.bodyMedium(context),
              ),
            ),
          if (value?.requestedQuantity != null)
            fact('Нужно по заявке', quantity(value!.requestedQuantity)),
          if (confirmed) ...[
            fact('Принято на объекте', quantity(value!.siteAcceptedQuantity)),
            fact(
              'Осталось получить и принять на объекте',
              quantity(value.remainingQuantity),
            ),
            if (value.isComplete)
              fact('Потребность объекта', 'Получена полностью')
            else ...[
              fact('План оставшейся поставки на объект', dateText),
              fact(
                'Ответственный за оставшуюся поставку',
                value.responsibleName?.trim().isNotEmpty == true
                    ? value.responsibleName!
                    : 'Не подтверждён',
              ),
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  switch (value.scheduleRisk) {
                    'overdue' =>
                      'Срок потребности прошёл, остаток ещё не принят',
                    'late' => 'Есть риск опоздания оставшейся поставки',
                    'on_time' =>
                      'По подтверждённому плану — к сроку потребности',
                    _ => 'Риск срока пока нельзя оценить',
                  },
                  style: AppTypography.bodyMedium(context).copyWith(
                    color:
                        warning
                            ? theme.colorScheme.error
                            : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
          if (value?.warehouseAcceptedQuantity != null)
            fact(
              'Принято на складе',
              quantity(value!.warehouseAcceptedQuantity),
            ),
          if (value?.warehouseRejectedQuantity != null &&
              value!.warehouseRejectedQuantity! > 0)
            fact(
              'Отклонено на складе',
              quantity(value.warehouseRejectedQuantity),
            ),
          if (value?.siteReceivedQuantity != null)
            fact('Получено на объекте', quantity(value!.siteReceivedQuantity)),
        ],
      ),
    );
  }
}
