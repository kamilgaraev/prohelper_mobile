import 'queued_sync_operation.dart';
import 'site_request_creation.dart';

abstract class SyncQueueStore {
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation);

  Future<List<QueuedSyncOperation>> all();

  Future<List<QueuedSyncOperation>> due(DateTime now);

  Future<QueuedSyncOperation?> get(int id);

  Future<void> delete(int id);
}

abstract interface class SiteRequestReceiptStore implements SyncQueueStore {
  Future<void> acknowledgeSiteRequest(
    SiteRequestOutboxScope scope,
    SiteRequestCreationReceipt receipt,
  );

  Future<List<SiteRequestCreationReceipt>> siteRequestReceipts(
    SiteRequestOutboxScope scope,
    DateTime now,
  );

  Future<void> clearSiteRequestReceipts(String owner);
}
