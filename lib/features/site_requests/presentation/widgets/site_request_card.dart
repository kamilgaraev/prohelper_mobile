import 'package:flutter/material.dart';
import 'package:prohelpers_mobile/core/design/pro_status.dart';
import 'package:prohelpers_mobile/core/theme/app_typography.dart';
import 'package:prohelpers_mobile/core/widgets/pro_card.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';

class SiteRequestCard extends StatelessWidget {
  const SiteRequestCard({
    super.key,
    required this.request,
    required this.onTap,
    this.primaryActionLabel,
    this.onPrimaryAction,
    this.secondaryActionLabel,
    this.onSecondaryAction,
    this.showWorkflowActions = true,
  });

  final SiteRequestModel request;
  final VoidCallback onTap;
  final String? primaryActionLabel;
  final VoidCallback? onPrimaryAction;
  final String? secondaryActionLabel;
  final VoidCallback? onSecondaryAction;
  final bool showWorkflowActions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statusColor = proStatusStyle(context, _statusTone(request.status));
    final priorityColor =
        proStatusStyle(context, _priorityTone(request.priority)).foreground;
    final deliveryLabel = _deliveryLabel(request.deliverySummary);
    final primaryLabel = showWorkflowActions ? primaryActionLabel : null;
    final secondaryLabel = showWorkflowActions ? secondaryActionLabel : null;

    return ProCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(request.title, style: AppTypography.h2(context)),
              const SizedBox(height: 6),
              Text(
                _requestSubtitle(request),
                style: AppTypography.bodyMedium(
                  context,
                ).copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _StatusBadge(label: _statusLabel(request), style: statusColor),
              _MetaBadge(
                icon: Icons.category_outlined,
                label: _requestTypeLabel(request),
              ),
              _MetaBadge(
                icon: Icons.flag_outlined,
                label: _priorityLabel(request),
                color: priorityColor,
              ),
              if (request.createdAt != null)
                _MetaBadge(
                  icon: Icons.schedule_outlined,
                  label: _formatDate(request.createdAt!),
                ),
              _MetaBadge(
                icon: Icons.person_outline_rounded,
                label: _assigneeLabel(request),
              ),
              if (deliveryLabel != null)
                _MetaBadge(
                  icon: Icons.local_shipping_outlined,
                  label: deliveryLabel,
                ),
              if (request.groupRequestCount > 1)
                _MetaBadge(
                  icon: Icons.layers_outlined,
                  label: '${request.groupRequestCount} позиции',
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (primaryLabel != null)
                FilledButton.tonal(
                  onPressed: onPrimaryAction,
                  child: Text(primaryLabel),
                ),
              if (secondaryLabel != null)
                OutlinedButton(
                  onPressed: onSecondaryAction,
                  child: Text(secondaryLabel),
                ),
              if (primaryLabel == null && secondaryLabel == null)
                TextButton(
                  onPressed: onTap,
                  child: const Text('Открыть заявку'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _requestSubtitle(SiteRequestModel request) {
    if ((request.materialName ?? '').trim().isNotEmpty) {
      final quantity =
          request.materialQuantity != null
              ? '${_formatQuantity(request.materialQuantity!)} ${request.materialUnit ?? ''}'
                  .trim()
              : request.materialUnit ?? '';
      return [
        request.materialName!,
        quantity,
      ].where((value) => value.trim().isNotEmpty).join(' • ');
    }

    if ((request.personnelTypeLabel ?? '').trim().isNotEmpty) {
      final count =
          request.personnelCount != null
              ? '${request.personnelCount} чел.'
              : '';
      return [
        request.personnelTypeLabel!,
        count,
      ].where((value) => value.trim().isNotEmpty).join(' • ');
    }

    if ((request.equipmentTypeLabel ?? request.equipmentType ?? '')
        .trim()
        .isNotEmpty) {
      return request.equipmentTypeLabel ?? request.equipmentType!;
    }

    return request.description?.trim().isNotEmpty == true
        ? request.description!
        : 'Без дополнительного описания';
  }

  String _requestTypeLabel(SiteRequestModel request) {
    final label = request.requestTypeLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return label;
    }

    return switch (request.requestType.trim().toLowerCase()) {
      'material' || 'material_request' => 'Материалы',
      'personnel' || 'personnel_request' => 'Персонал',
      'equipment' || 'equipment_request' => 'Техника',
      _ => 'Заявка',
    };
  }

  String _priorityLabel(SiteRequestModel request) {
    final label = request.priorityLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return label;
    }

    return switch (request.priority.trim().toLowerCase()) {
      'urgent' => 'Срочно',
      'high' => 'Высокий приоритет',
      'medium' => 'Средний приоритет',
      'low' => 'Низкий приоритет',
      _ => 'Приоритет не указан',
    };
  }

  String _statusLabel(SiteRequestModel request) {
    final label = request.statusLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return label;
    }

    return switch (request.status.trim().toLowerCase()) {
      'draft' => 'Черновик',
      'pending' => 'На согласовании',
      'in_review' => 'На проверке',
      'approved' => 'Согласована',
      'in_progress' => 'В работе',
      'fulfilled' => 'Исполнена',
      'completed' => 'Закрыта',
      'cancelled' => 'Отменена',
      'rejected' => 'Отклонена',
      'on_hold' => 'Приостановлена',
      _ => 'Статус не указан',
    };
  }

  String _assigneeLabel(SiteRequestModel request) {
    final name = request.assignedUserName?.trim();
    if (name != null && name.isNotEmpty) {
      return 'Адресат: $name';
    }

    return request.assignedUserId == null
        ? 'Адресат не назначен'
        : 'Адресат назначен, имя недоступно';
  }

  String? _deliveryLabel(SiteRequestDeliverySummary? delivery) {
    return switch (delivery?.status) {
      'partially_delivered' => 'Последняя поставка доставлена частично',
      'delivered' => 'Последняя поставка доставлена',
      'accepted' => 'Последняя поставка принята на объекте',
      _ => null,
    };
  }

  ProStatusTone _statusTone(String status) {
    return switch (status.trim().toLowerCase()) {
      'pending' || 'on_hold' => ProStatusTone.warning,
      'in_review' || 'approved' || 'in_progress' => ProStatusTone.info,
      'fulfilled' || 'completed' => ProStatusTone.success,
      'cancelled' || 'rejected' => ProStatusTone.danger,
      _ => ProStatusTone.neutral,
    };
  }

  ProStatusTone _priorityTone(String priority) {
    return switch (priority.trim().toLowerCase()) {
      'high' || 'urgent' => ProStatusTone.danger,
      'medium' => ProStatusTone.warning,
      'low' => ProStatusTone.success,
      _ => ProStatusTone.neutral,
    };
  }

  String _formatQuantity(double value) {
    return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  }

  String _formatDate(DateTime date) {
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$day.$month.${date.year}';
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.style});

  final String label;
  final ProStatusStyle style;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: style.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: style.border),
      ),
      child: Text(
        label,
        style: AppTypography.caption(
          context,
        ).copyWith(color: style.foreground, fontWeight: FontWeight.bold),
      ),
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({required this.icon, required this.label, this.color});

  final IconData icon;
  final String label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final resolvedColor = color ?? theme.colorScheme.onSurfaceVariant;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.8,
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: resolvedColor.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: resolvedColor),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: AppTypography.caption(
                  context,
                ).copyWith(color: resolvedColor, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
