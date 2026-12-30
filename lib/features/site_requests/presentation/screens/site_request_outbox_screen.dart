import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../../core/sync/queued_sync_operation.dart';
import '../../../../core/sync/sync_queue_provider.dart';
import '../../../../core/sync/site_request_creation.dart';
import '../../../../core/widgets/app_error_notice.dart';
import '../../../../core/widgets/pro_page_scaffold.dart';
import '../../domain/site_request_detail_provider.dart';
import '../../domain/site_request_outbox_provider.dart';
import 'site_request_detail_screen.dart';

String _siteRequestDeviceStatus(PendingSiteRequest entry) => switch (entry
    .status) {
  SyncOperationStatuses.sending => 'Сохраняем на сервере.',
  SyncOperationStatuses.queued when entry.canRetry =>
    'Дождитесь связи и входа в МОСТ. Заявка сохранится как черновик.',
  SyncOperationStatuses.permissionDenied when entry.canRetry =>
    'Проверьте доступ к объекту и повторите сохранение.',
  _ =>
    'Проверьте список заявок перед созданием новой. Сохранение на сервере не подтверждено.',
};

String siteRequestReceiptStatus(SiteRequestCreationReceipt receipt) =>
    switch (receipt.serverStatus) {
      'draft' => 'Черновик на сервере',
      'pending' || 'in_review' => 'На согласовании',
      _ => 'Заявка создана на сервере',
    };

class SiteRequestOutboxScreen extends ConsumerStatefulWidget {
  const SiteRequestOutboxScreen({
    super.key,
    required this.scope,
    required this.operationId,
    this.canAct,
  });

  final SiteRequestOutboxScope scope;
  final int operationId;
  final bool Function()? canAct;

  @override
  ConsumerState<SiteRequestOutboxScreen> createState() =>
      _SiteRequestOutboxScreenState();
}

class _SiteRequestOutboxScreenState
    extends ConsumerState<SiteRequestOutboxScreen> {
  var _contextGeneration = 0;
  var _retrying = false;
  String? _retryError;

  bool _canAct() =>
      mounted &&
      ref.read(currentSiteRequestOutboxScopeProvider) == widget.scope &&
      widget.canAct?.call() != false;

  @override
  Widget build(BuildContext context) {
    final scope = widget.scope;
    final operationId = widget.operationId;
    ref.listen(currentSiteRequestOutboxScopeProvider, (previous, next) {
      if (previous != next) {
        _contextGeneration++;
        _retryError = null;
      }
    });
    final available = ref.watch(currentSiteRequestOutboxScopeProvider) == scope;
    final canAct = available && widget.canAct?.call() != false;
    final result =
        available ? ref.watch(siteRequestOutboxProvider(scope)) : null;
    final entry =
        result?.valueOrNull?.pending
            .where((entry) => entry.id == operationId)
            .firstOrNull;
    final receipt =
        result?.valueOrNull?.receipts
            .where((receipt) => receipt.operationId == operationId)
            .firstOrNull;

    return ProPageScaffold(
      title: 'Сохранение заявки',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!available)
            const Text('Выберите исходный объект и войдите в прежнюю сессию.')
          else if (result?.hasError == true) ...[
            const Text('Не удалось проверить сохранение заявки.'),
            TextButton(
              onPressed: () => ref.invalidate(siteRequestOutboxProvider(scope)),
              child: const Text('Обновить'),
            ),
          ] else if (receipt != null) ...[
            Text(
              siteRequestReceiptStatus(receipt),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            if (receipt.serverStatus == 'draft')
              const Text(
                'Откройте черновик, чтобы проверить его и отправить на согласование.',
              ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed:
                  !canAct
                      ? null
                      : () {
                        if (!_canAct()) return;
                        ref.invalidate(
                          siteRequestDetailProvider(receipt.serverId),
                        );
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder:
                                (_) => Consumer(
                                  builder: (_, ref, _) {
                                    if (ref.watch(
                                          currentSiteRequestOutboxScopeProvider,
                                        ) !=
                                        scope) {
                                      return Scaffold(
                                        appBar: AppBar(
                                          title: const Text('Заявка'),
                                        ),
                                        body: const Center(
                                          child: Text(
                                            'Объект или сеанс изменился.',
                                          ),
                                        ),
                                      );
                                    }
                                    return SiteRequestDetailScreen(
                                      id: receipt.serverId,
                                    );
                                  },
                                ),
                          ),
                        );
                      },
              child: const Text('Открыть заявку'),
            ),
          ] else if (entry != null) ...[
            SiteRequestOutboxPendingTile(entry: entry),
            if (_retryError case final error? when entry.canRetry)
              Semantics(liveRegion: true, child: Text(error)),
            if (_retrying)
              Semantics(
                liveRegion: true,
                child: const Text('Повторяем сохранение…'),
              )
            else if (entry.canRetry)
              FilledButton(
                onPressed:
                    canAct && result?.isLoading != true
                        ? () => _retry(entry)
                        : null,
                child: const Text('Повторить сохранение'),
              ),
            if (!_retrying &&
                const {
                  SyncOperationStatuses.conflict,
                  SyncOperationStatuses.needsEdit,
                  SyncOperationStatuses.permissionDenied,
                }.contains(entry.status))
              TextButton(
                onPressed: canAct ? () => _discard(entry.id) : null,
                child: const Text('Удалить с устройства'),
              ),
          ] else if (result?.isLoading == true)
            const Center(child: CircularProgressIndicator())
          else
            const Text(
              'Сведения о сохранении недоступны. Проверьте список заявок.',
            ),
        ],
      ),
    );
  }

  Future<void> _retry(PendingSiteRequest entry) async {
    if (_retrying || !entry.canRetry || !_canAct()) return;
    final generation = _contextGeneration;
    final scope = widget.scope;
    bool canRetry() =>
        generation == _contextGeneration &&
        scope == widget.scope &&
        entry.id == widget.operationId &&
        _canAct();

    setState(() {
      _retrying = true;
      _retryError = null;
    });
    String? message;
    try {
      final queue = await ref.read(syncQueueServiceProvider.future);
      if (!canRetry()) return;
      final result =
          entry.status == SyncOperationStatuses.permissionDenied
              ? await queue.retryPermissionDenied(entry.id, canRetry: canRetry)
              : await queue.retrySelectedQueuedOperation(
                entry.id,
                canRetry: canRetry,
              );
      if (result.blockedCount > 0) {
        message = 'Проверьте доступ к объекту и более ранние заявки в очереди.';
      } else if (result.successCount == 0 && result.retryCount == 0) {
        message =
            'Не удалось повторить сохранение. Проверьте связь и доступ к объекту.';
      }
    } catch (_) {
      message = 'Не удалось повторить сохранение. Попробуйте ещё раз.';
    } finally {
      if (mounted) {
        final stillCurrent = canRetry();
        if (stillCurrent) ref.invalidate(siteRequestOutboxProvider(scope));
        setState(() {
          _retrying = false;
          _retryError = stillCurrent ? message : null;
        });
      }
    }
  }

  Future<void> _discard(int id) async {
    if (_retrying || !_canAct()) return;
    final generation = _contextGeneration;
    final scope = widget.scope;
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (context) => AlertDialog(
            title: const Text('Удалить с устройства?'),
            content: const Text(
              'Проверьте список заявок: сервер мог уже принять заявку.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Удалить'),
              ),
            ],
          ),
    );
    if (confirmed != true || generation != _contextGeneration || !_canAct()) {
      return;
    }
    try {
      final queue = await ref.read(syncQueueServiceProvider.future);
      if (generation != _contextGeneration || !_canAct()) return;
      final removed = await queue.discardForCurrentOwner(
        id,
        siteRequestScope: scope,
      );
      if (mounted && removed && generation == _contextGeneration && _canAct()) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted && generation == _contextGeneration && _canAct()) {
        AppErrorNotice.show(context, error);
      }
    }
  }
}

class SiteRequestOutboxPendingTile extends StatelessWidget {
  const SiteRequestOutboxPendingTile({
    super.key,
    required this.entry,
    this.onTap,
  });

  final PendingSiteRequest entry;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.save_outlined),
    title: Text(entry.title),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('На устройстве'),
        const Text('Ещё не отправлена на согласование'),
        Text(_siteRequestDeviceStatus(entry)),
      ],
    ),
    trailing: onTap == null ? null : const Icon(Icons.chevron_right_rounded),
    onTap: onTap,
  );
}
