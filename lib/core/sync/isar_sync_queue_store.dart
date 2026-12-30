import 'package:isar/isar.dart';

import '../storage/cached_entity.dart';
import '../storage/cached_entity_codec.dart';
import 'queued_sync_operation.dart';
import 'site_request_creation.dart';
import 'sync_queue_store.dart';

class IsarSyncQueueStore implements SiteRequestReceiptStore {
  const IsarSyncQueueStore(this._isar);

  static const _receiptType = 'site_request_creation_receipt';

  final Isar _isar;

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    await _isar.writeTxn(() async {
      await _isar.queuedSyncOperations.put(operation);
    });

    return operation;
  }

  @override
  Future<List<QueuedSyncOperation>> all() async {
    final operations = await _isar.queuedSyncOperations.where().findAll();
    operations.sort((left, right) => left.id.compareTo(right.id));

    return operations;
  }

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) async {
    final operations = await all();

    return operations.where((operation) {
      if (operation.status != SyncOperationStatuses.queued) {
        return false;
      }

      final nextAttemptAt = operation.nextAttemptAt;
      return nextAttemptAt == null || !nextAttemptAt.isAfter(now);
    }).toList();
  }

  @override
  Future<QueuedSyncOperation?> get(int id) {
    return _isar.queuedSyncOperations.get(id);
  }

  @override
  Future<void> delete(int id) async {
    await _isar.writeTxn(() async {
      await _isar.queuedSyncOperations.delete(id);
    });
  }

  @override
  Future<void> acknowledgeSiteRequest(
    SiteRequestOutboxScope scope,
    SiteRequestCreationReceipt receipt,
  ) async {
    final entity =
        cachedEntityFromPayload(
            type: _receiptType,
            remoteId: '${receipt.operationId}',
            projectId: scope.projectId,
            updatedAt: receipt.createdAt.add(
              SiteRequestCreationReceipt.retention,
            ),
            pulledAt: receipt.createdAt,
            payload: {
              'owner': scope.owner,
              'server_id': receipt.serverId,
              if (receipt.serverStatus case final status?) 'status': status,
            },
          )
          ..userId = scope.userId
          ..orgId = scope.organizationId;
    await _isar.writeTxn(() async {
      final deleted = await _isar.queuedSyncOperations.delete(
        receipt.operationId,
      );
      if (deleted) await _isar.cachedEntities.put(entity);
      await _expiredReceipts(receipt.createdAt).deleteAll();
    });
  }

  @override
  Future<List<SiteRequestCreationReceipt>> siteRequestReceipts(
    SiteRequestOutboxScope scope,
    DateTime now,
  ) async {
    final expired = _expiredReceipts(now);
    if (await expired.count() > 0) {
      await _isar.writeTxn(() async => expired.deleteAll());
    }
    final rows =
        await _isar.cachedEntities
            .filter()
            .typeEqualTo(_receiptType)
            .userIdEqualTo(scope.userId)
            .orgIdEqualTo(scope.organizationId)
            .projectIdEqualTo(scope.projectId)
            .updatedAtGreaterThan(now)
            .findAll();
    return [
      for (final row in rows)
        if (_receiptFor(row, scope) case final receipt?) receipt,
    ];
  }

  QueryBuilder<CachedEntity, CachedEntity, QAfterFilterCondition>
  _expiredReceipts(DateTime now) => _isar.cachedEntities
      .filter()
      .typeEqualTo(_receiptType)
      .updatedAtLessThan(now, include: true);

  SiteRequestCreationReceipt? _receiptFor(
    CachedEntity row,
    SiteRequestOutboxScope scope,
  ) {
    final data = decodeSnapshotPayload(row);
    final operationId = siteRequestPositiveId(row.remoteId);
    final serverId = siteRequestPositiveId(data['server_id']);
    if (operationId == null ||
        serverId == null ||
        data['owner'] != scope.owner) {
      return null;
    }
    return SiteRequestCreationReceipt(
      operationId: operationId,
      serverId: serverId,
      createdAt: row.pulledAt,
      serverStatus: data['status'] as String?,
    );
  }

  @override
  Future<void> clearSiteRequestReceipts(String owner) async {
    await _isar.writeTxn(() async {
      final rows =
          await _isar.cachedEntities
              .filter()
              .typeEqualTo(_receiptType)
              .findAll();
      await _isar.cachedEntities.deleteAll([
        for (final row in rows)
          if (decodeSnapshotPayload(row)['owner'] == owner) row.id,
      ]);
    });
  }
}
