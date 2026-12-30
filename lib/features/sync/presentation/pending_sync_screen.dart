import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/sync/queued_sync_operation.dart';
import '../../../core/sync/site_request_creation.dart';
import '../../site_requests/domain/site_request_outbox_provider.dart';
import '../../site_requests/presentation/screens/site_request_outbox_screen.dart';
import '../../../core/sync/field_attachment_contract.dart';
import '../../../core/sync/sync_queue_service.dart';
import '../../site_requests/presentation/screens/site_request_detail_screen.dart';
import '../../construction_journal/presentation/journal_entry_detail_screen.dart';
import '../../../core/sync/sync_operation_presentation.dart';
import '../../../core/sync/sync_queue_order.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_error_state.dart';
import '../../../core/widgets/pro_page_scaffold.dart';
import '../../auth/domain/auth_provider.dart';
import '../../warehouse/presentation/warehouse_photo_review_screen.dart';
import '../domain/pending_sync_provider.dart';

void showPendingFieldAttachment(
  BuildContext context,
  SyncQueuedException error,
) {
  final id = error.queueId;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(error.message),
      action:
          id == null
              ? null
              : SnackBarAction(
                label: 'Проверить',
                onPressed: () {
                  if (!context.mounted) return;
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PendingSyncScreen(operationId: id),
                    ),
                  );
                },
              ),
    ),
  );
}

class PendingSyncScreen extends ConsumerWidget {
  const PendingSyncScreen({
    super.key,
    this.operationId,
    this.canAct,
    this.emptyState,
  });

  final int? operationId;
  final bool Function()? canAct;
  final Widget? emptyState;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(pendingSyncProvider);
    final state =
        operationId == null
            ? current
            : current.copyWith(
              operations:
                  current.operations
                      .where((operation) => operation.id == operationId)
                      .toList(),
            );
    final siteScope =
        state.operations.any(isSiteRequestCreation)
            ? ref.watch(currentSiteRequestOutboxScopeProvider)
            : null;
    final warehouseOwner =
        state.operations.any(
              (operation) => warehousePhotoTarget(operation) != null,
            )
            ? ref.watch(authProvider.select(attachmentScopeForAuth))
            : null;
    final visible = state.copyWith(
      operations: [
        for (final operation in state.operations)
          if ((!isSiteRequestCreation(operation) ||
                  (siteScope != null &&
                      PendingSiteRequest.fromOperation(operation, siteScope) !=
                          null)) &&
              (warehousePhotoTarget(operation) == null ||
                  (warehouseOwner != null &&
                      operation.payload['queue_scope'] == warehouseOwner)))
            operation,
      ],
    );
    final hasQueued = visible.operations.any(
      (operation) =>
          !isSiteRequestCreation(operation) &&
          operation.status == SyncOperationStatuses.queued,
    );
    final notifier = ref.read(pendingSyncProvider.notifier);

    return ProPageScaffold(
      title: operationId == null ? 'Не отправлено' : 'Проверка отправки',
      subtitle: 'Сохранённые на устройство операции',
      onRefresh: notifier.load,
      actions: [
        if (hasQueued && operationId == null)
          IconButton(
            tooltip: 'Повторить отправку',
            onPressed: () {
              if (canAct?.call() != false) unawaited(notifier.retryQueued());
            },
            icon: const Icon(Icons.sync_rounded),
          ),
      ],
      body: _PendingSyncBody(
        state: visible,
        notifier: notifier,
        focused: operationId != null,
        siteScope: siteScope,
        canAct: canAct,
        emptyState: emptyState,
      ),
    );
  }
}

class _PendingSyncBody extends StatelessWidget {
  const _PendingSyncBody({
    required this.state,
    required this.notifier,
    required this.focused,
    required this.siteScope,
    required this.canAct,
    required this.emptyState,
  });

  final PendingSyncState state;
  final PendingSyncNotifier notifier;
  final bool focused;
  final SiteRequestOutboxScope? siteScope;
  final bool Function()? canAct;
  final Widget? emptyState;

  bool get _actionsAvailable => canAct?.call() != false;

  VoidCallback? _retryAction(QueuedSyncOperation operation) {
    final Future<void> Function()? retry = switch (operation.status) {
      SyncOperationStatuses.queued =>
        focused
            ? () => notifier.retryOneQueued(operation.id)
            : notifier.retryQueued,
      SyncOperationStatuses.attachmentRouteUnavailable =>
        () => notifier.retryOneQueued(operation.id),
      SyncOperationStatuses.permissionDenied =>
        () => notifier.retryPermissionDenied(operation.id),
      _ => null,
    };
    if (retry == null) return null;
    return () {
      if (_actionsAvailable) unawaited(retry());
    };
  }

  @override
  Widget build(BuildContext context) {
    if (state.isLoading && state.operations.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 48),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (state.operations.isEmpty && state.error != null) {
      return AppErrorState(
        title: 'Не удалось загрузить очередь',
        description: state.error,
        onRetry: () => unawaited(notifier.load()),
      );
    }

    if (state.operations.isEmpty) {
      if (emptyState case final result?) return result;
      if (focused) {
        return const Text(
          'Операции больше нет в очереди. Проверьте результат в исходной карточке.',
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'Нет неотправленных действий',
            style: AppTypography.bodyLarge(
              context,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            'Здесь появятся действия, которые сохранились на устройство, пока не было связи.',
            style: AppTypography.bodyMedium(context),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (state.error != null) _LoadErrorNotice(error: state.error!),
        for (final operation in state.operations)
          if (siteScope case final scope? when isSiteRequestCreation(operation))
            if (PendingSiteRequest.fromOperation(operation, scope)
                case final entry?)
              SiteRequestOutboxPendingTile(
                entry: entry,
                onTap:
                    !_actionsAvailable
                        ? null
                        : () {
                          if (!_actionsAvailable) return;
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder:
                                  (_) => SiteRequestOutboxScreen(
                                    scope: scope,
                                    operationId: entry.id,
                                    canAct: canAct,
                                  ),
                            ),
                          );
                        },
              )
            else
              const SizedBox.shrink()
          else
            _PendingSyncTile(
              operation: operation,
              canAct: canAct,
              onRetry: _retryAction(operation),
              onReplacePhoto: (path) => notifier.replacePhoto(operation, path),
              onDiscard:
                  operation.status == SyncOperationStatuses.conflict ||
                          operation.status == SyncOperationStatuses.needsEdit ||
                          operation.status ==
                              SyncOperationStatuses.permissionDenied ||
                          operation.status ==
                              SyncOperationStatuses.attachmentRouteUnavailable
                      ? () => unawaited(
                        _confirmDiscard(context, notifier, operation),
                      )
                      : null,
            ),
      ],
    );
  }

  Future<void> _confirmDiscard(
    BuildContext context,
    PendingSyncNotifier notifier,
    QueuedSyncOperation operation,
  ) async {
    if (!_actionsAvailable) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (dialogContext) => AlertDialog(
            scrollable: true,
            title: const Text('Удалить с устройства?'),
            content: const Text(
              'Сначала проверьте результат на объекте. На сервере ничего не удалится.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
    );
    if (context.mounted && _actionsAvailable && confirmed == true) {
      await notifier.discardReviewed(operation.id);
    }
  }
}

class _LoadErrorNotice extends StatelessWidget {
  const _LoadErrorNotice({required this.error});

  final String error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: ListTile(
        leading: Icon(
          Icons.error_outline_rounded,
          color: theme.colorScheme.error,
        ),
        title: const Text('Не удалось обновить список'),
        subtitle: Text(error),
      ),
    );
  }
}

class _PendingSyncTile extends ConsumerWidget {
  const _PendingSyncTile({
    required this.operation,
    required this.onReplacePhoto,
    this.canAct,
    this.onRetry,
    this.onDiscard,
  });

  final QueuedSyncOperation operation;
  final bool Function()? canAct;
  final VoidCallback? onRetry;
  final VoidCallback? onDiscard;
  final Future<void> Function(String) onReplacePhoto;

  bool _isWarehouseReviewAvailable(WarehousePhotoReviewContext? current) {
    if (current == null) return false;
    final payload = operation.payload;
    final project = payload['queue_project_id'] ?? payload['project_id'];
    return current.owner == payload['queue_scope'] &&
        (project == null || current.project?.toString() == project.toString());
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final warehouse = warehousePhotoTarget(operation);
    final warehouseContext =
        warehouse == null
            ? null
            : ref.watch(warehousePhotoReviewContextProvider);
    final canReviewWarehouse = _isWarehouseReviewAvailable(warehouseContext);
    final isWarehouseMovement =
        warehouse?.identifiers.containsKey('movement_id') ?? false;
    final needsEdit = operation.status == SyncOperationStatuses.needsEdit;
    final isConflict =
        operation.status == SyncOperationStatuses.conflict ||
        operation.status == SyncOperationStatuses.needsEdit;

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isConflict
                      ? Icons.compare_arrows_rounded
                      : Icons.cloud_upload_outlined,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    SyncOperationPresentation.operationLabel(operation),
                    style: AppTypography.bodyMedium(
                      context,
                    ).copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                if (onRetry != null)
                  IconButton(
                    tooltip: 'Повторить отправку',
                    onPressed: onRetry,
                    icon: const Icon(Icons.sync_rounded),
                  ),
              ],
            ),
            SizedBox(
              width: double.infinity,
              child: Text(
                SyncOperationPresentation.statusLabel(operation.status),
              ),
            ),
            if (isFieldAttachment(operation)) ...[
              if (warehouse != null)
                Text(warehousePhotoSourceLabel(warehouse))
              else if (_fieldAttachmentTarget(operation) case final target?)
                Text(target),
              for (final attachment in operation.attachments)
                Text(
                  attachment.filename ??
                      attachment.path.replaceAll(r'\', '/').split('/').last,
                ),
              if (_siteFileRequestId(operation) case final requestId?)
                TextButton(
                  onPressed:
                      () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder:
                              (_) => SiteRequestDetailScreen(id: requestId),
                        ),
                      ),
                  child: const Text('Открыть заявку'),
                ),
              if (_journalFileTarget(operation) case final journal?)
                TextButton(
                  onPressed:
                      () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder:
                              (_) => JournalEntryDetailScreen(
                                journalId: journal.journal,
                                entryId: journal.entry,
                                projectId: journal.project,
                              ),
                        ),
                      ),
                  child: const Text('Открыть запись журнала'),
                ),
              if (warehouse != null)
                if (canReviewWarehouse)
                  TextButton(
                    onPressed: () {
                      if (canAct?.call() == false ||
                          ref.read(warehousePhotoReviewContextProvider) !=
                              warehouseContext) {
                        return;
                      }
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder:
                              (_) => WarehousePhotoReviewScreen(
                                target: warehouse,
                                reviewContext: warehouseContext!,
                              ),
                        ),
                      );
                    },
                    child: Text(
                      isWarehouseMovement
                          ? 'Открыть галерею движения'
                          : 'Открыть галерею остатка',
                    ),
                  )
                else
                  const Text(
                    'Для сверки проверьте доступ к складу и выбранный объект.',
                  ),
            ],
            if (needsEdit && warehouse != null)
              Text(
                'Сверьте фотографии в указанной галерее. Если нужного фото там нет, удалите эту отправку с устройства и добавьте исправленное фото ${isWarehouseMovement ? 'к этому движению' : 'к этому остатку'} на складе.',
              )
            else if (needsEdit && isStandaloneAttachmentUpload(operation))
              TextButton(
                onPressed: () async {
                  if (canAct?.call() == false) return;
                  final photo = await ImagePicker().pickImage(
                    source: ImageSource.gallery,
                  );
                  if (context.mounted &&
                      photo != null &&
                      canAct?.call() != false) {
                    await onReplacePhoto(photo.path);
                  }
                },
                child: const Text('Выбрать другое фото'),
              ),
            if (operation.lastBusinessError != null)
              Text(
                operation.lastBusinessError!,
                style: AppTypography.caption(context).copyWith(
                  color:
                      isConflict
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                ),
              ),
            if (operation.status == SyncOperationStatuses.conflict)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  warehouse != null || isStandaloneAttachmentUpload(operation)
                      ? 'Найдите файл во вложениях исходной карточки. После сверки удалите эту операцию с устройства.'
                      : operation.lastBusinessError == null
                      ? 'Проверьте состояние операции на объекте, затем решите, нужно ли повторить действие.'
                      : 'Проверьте состояние операции на объекте. Не отправляйте её повторно, пока не убедитесь, что действие не выполнено.',
                  style: AppTypography.caption(context),
                ),
              ),
            if (onDiscard != null)
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  style: const ButtonStyle(alignment: Alignment.centerLeft),
                  onPressed: onDiscard,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Удалить с устройства'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

String? _fieldAttachmentTarget(QueuedSyncOperation operation) {
  final segments = Uri.tryParse(operation.endpoint)?.pathSegments ?? [];
  if (segments.length >= 2 &&
      int.tryParse(segments[segments.length - 2]) != null) {
    final id = segments[segments.length - 2];
    return switch (operation.operationType) {
      'upload_site_request_file' => 'Заявка №$id',
      'upload_journal_attachment' => 'Запись журнала №$id',
      'resolve_defect' => 'Дефект №$id',
      'decide_incoming_control' ||
      'revise_incoming_control' ||
      'attach_incoming_control' => 'Входной контроль №$id',
      _ => null,
    };
  }
  final projectId = operation.payload['project_id'];
  final title = operation.payload['title']?.toString();
  if (projectId == null) return title;
  return title == null ? 'Объект №$projectId' : '$title · объект №$projectId';
}

int? _siteFileRequestId(QueuedSyncOperation operation) =>
    operation.operationType == 'upload_site_request_file'
        ? int.tryParse(
          Uri.tryParse(operation.endpoint)?.pathSegments.elementAtOrNull(1) ??
              '',
        )
        : null;

({int journal, int entry, int? project})? _journalFileTarget(
  QueuedSyncOperation operation,
) {
  if (operation.operationType != 'upload_journal_attachment') return null;
  final journal = int.tryParse(
    operation.payload['queue_journal_id']?.toString() ?? '',
  );
  final entry = int.tryParse(
    Uri.tryParse(operation.endpoint)?.pathSegments.elementAtOrNull(1) ?? '',
  );
  if (journal == null || entry == null) return null;
  final project = int.tryParse(
    operation.payload['queue_project_id']?.toString() ?? '',
  );
  return (journal: journal, entry: entry, project: project);
}
