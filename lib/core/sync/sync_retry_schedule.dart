import 'queued_sync_operation.dart';
import 'sync_queue_order.dart';

Duration? nextSyncRetryDelay(
  Iterable<QueuedSyncOperation> operations, {
  required String? scope,
  required DateTime now,
}) {
  if (scope == null || scope.isEmpty) return null;

  final earlierGroups = <SyncQueueGroup>{};
  DateTime? nextRetryAt;
  for (final operation in operations) {
    if (operation.payload['queue_scope']?.toString() != scope) continue;

    final group = syncQueueGroup(operation);
    if (earlierGroups.any((earlier) => syncGroupsShareOrder(earlier, group))) {
      if (group == null) break;
      continue;
    }

    if (canAutomaticallyRetrySyncOperation(operation)) {
      final dueAt = operation.nextAttemptAt ?? now;
      if (nextRetryAt == null || dueAt.isBefore(nextRetryAt)) {
        nextRetryAt = dueAt;
      }
    }

    if (group == null) break;
    earlierGroups.add(group);
  }

  if (nextRetryAt == null) return null;
  final remaining = nextRetryAt.difference(now);
  const minimumDelay = Duration(seconds: 30);
  return remaining > minimumDelay ? remaining : minimumDelay;
}
