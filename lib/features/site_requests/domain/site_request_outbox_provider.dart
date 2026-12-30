import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/sync/queued_sync_operation.dart';
import '../../../core/sync/site_request_creation.dart';
import '../../../core/sync/sync_queue_order.dart';
import '../../../core/sync/sync_queue_provider.dart';
import '../../auth/domain/auth_provider.dart';
import '../../auth/domain/auth_session_provider.dart';
import '../../projects/domain/projects_provider.dart';

final currentSiteRequestOutboxScopeProvider = Provider<SiteRequestOutboxScope?>(
  (ref) {
    if (ref.watch(authOrganizationSwitchCountProvider) != 0) return null;
    final owner = ref.watch(authProvider.select(attachmentScopeForAuth));
    if (owner == null) return null;
    final projectId = ref.watch(
      projectsProvider.select((state) => state.selectedProject?.serverId),
    );
    return siteRequestOutboxScope(owner, projectId);
  },
);

class PendingSiteRequest {
  const PendingSiteRequest({
    required this.id,
    required this.title,
    required this.status,
    required this.canRetry,
  });

  final int id;
  final String title;
  final String status;
  final bool canRetry;

  static PendingSiteRequest? fromOperation(
    QueuedSyncOperation operation,
    SiteRequestOutboxScope scope,
  ) {
    if (!isSiteRequestCreation(operation)) return null;
    final payload = operation.payload;
    if (payload['queue_scope'] != scope.owner ||
        siteRequestPositiveId(payload['project_id']) != scope.projectId) {
      return null;
    }
    final title = payload['title'];
    return PendingSiteRequest(
      id: operation.id,
      title: title is String && title.trim().isNotEmpty ? title : 'Заявка',
      status: operation.status,
      canRetry:
          (operation.status == SyncOperationStatuses.queued ||
              operation.status == SyncOperationStatuses.permissionDenied) &&
          hasConfirmedSyncIdempotencyContract(operation),
    );
  }
}

class SiteRequestOutbox {
  const SiteRequestOutbox({this.pending = const [], this.receipts = const []});

  final List<PendingSiteRequest> pending;
  final List<SiteRequestCreationReceipt> receipts;
}

final siteRequestOutboxProvider = StreamProvider.autoDispose
    .family<SiteRequestOutbox, SiteRequestOutboxScope>((ref, scope) {
      final active = ref.watch(currentSiteRequestOutboxScopeProvider);
      if (active != scope) return Stream.value(const SiteRequestOutbox());
      final service = ref.watch(syncQueueServiceProvider.future);
      Timer? expiryTimer;
      ref.onDispose(() => expiryTimer?.cancel());

      return Stream.multi((controller) {
        var version = 0;
        StreamSubscription<int>? changes;
        Future<void> read() async {
          final reading = ++version;
          try {
            final queue = await service;
            if (controller.isClosed || reading != version) return;
            changes ??= queue.changes.listen((_) => unawaited(read()));
            final operations = await queue.forCurrentOwner();
            final receipts = [
              ...await queue.siteRequestCreationReceipts(scope),
            ];
            if (controller.isClosed || reading != version) return;
            final confirmedOperationIds =
                receipts.map((row) => row.operationId).toSet();
            final pending = [
              for (final operation in operations.reversed)
                if (!confirmedOperationIds.contains(operation.id))
                  if (PendingSiteRequest.fromOperation(operation, scope)
                      case final pending?)
                    pending,
            ];
            void publish() {
              final now = queue.currentTime;
              DateTime? nextExpiry;
              receipts.removeWhere((receipt) {
                final expires = receipt.createdAt.add(
                  SiteRequestCreationReceipt.retention,
                );
                if (!expires.isAfter(now)) return true;
                if (nextExpiry == null || expires.isBefore(nextExpiry!)) {
                  nextExpiry = expires;
                }
                return false;
              });
              controller.add(
                SiteRequestOutbox(
                  pending: pending,
                  receipts: receipts.reversed.toList(),
                ),
              );
              expiryTimer?.cancel();
              if (nextExpiry case final expiry?) {
                expiryTimer = Timer(expiry.difference(now), () {
                  publish();
                  unawaited(read());
                });
              }
            }

            publish();
          } catch (error, stackTrace) {
            if (!controller.isClosed && reading == version) {
              controller.addError(error, stackTrace);
            }
          }
        }

        controller.onCancel = () async {
          version++;
          expiryTimer?.cancel();
          await changes?.cancel();
        };
        unawaited(read());
      });
    });
