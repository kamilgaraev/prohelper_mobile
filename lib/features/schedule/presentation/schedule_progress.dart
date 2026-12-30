import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../core/localization/most_localizations.dart';
import '../../../core/theme/app_typography.dart';
import '../data/schedule_model.dart';

final _progressNumberFormat = NumberFormat.decimalPattern(
  MostLocalizations.ru.toLanguageTag(),
)..maximumFractionDigits = 2;

String formatScheduleProgress(double value) =>
    '${_progressNumberFormat.format(value)}%';

String formatScheduleDate(String? value) {
  if (value == null || value.isEmpty) return 'Дата не указана';

  final date = DateTime.tryParse(value);
  if (date == null) return value;

  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day.$month.${date.year}';
}

class ScheduleProgressIndicator extends StatelessWidget {
  const ScheduleProgressIndicator({
    super.key,
    required this.progressPercent,
    required this.color,
  });

  final double progressPercent;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final percent = progressPercent.clamp(0, 100);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: LinearProgressIndicator(
        value: percent / 100,
        semanticsValue: '$percent%',
        minHeight: 8,
        color: color,
        backgroundColor: Theme.of(
          context,
        ).colorScheme.outline.withValues(alpha: 0.12),
      ),
    );
  }
}

class ScheduleCompletionSummary extends StatelessWidget {
  const ScheduleCompletionSummary({super.key, required this.schedule});

  final ScheduleItemModel schedule;

  @override
  Widget build(BuildContext context) {
    final method = switch (schedule.progressMethod) {
      ScheduleProgressMethod.hours => 'Расчёт прогресса: по трудозатратам',
      ScheduleProgressMethod.quantity => 'Расчёт прогресса: по объёмам работ',
      ScheduleProgressMethod.equal =>
        'Расчёт прогресса: по задачам с равным весом',
      ScheduleProgressMethod.empty => 'Нет задач для расчёта прогресса',
      null => null,
    };
    final completionDate = schedule.isCompleted ? schedule.actualEndDate : null;
    final isReady = schedule.isCompleted ? null : schedule.readyForCompletion;
    final lines = [
      if (method != null) method,
      if (completionDate != null)
        'Фактическое завершение: ${formatScheduleDate(completionDate)}',
      if (isReady != null)
        isReady ? 'Готов к завершению' : 'Не готов к завершению',
      if (!schedule.isCompleted) ...schedule.completionBlockers,
    ];
    if (lines.isEmpty) return const SizedBox.shrink();

    final style = AppTypography.bodyMedium(
      context,
    ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [for (final line in lines) Text(line, style: style)],
      ),
    );
  }
}
