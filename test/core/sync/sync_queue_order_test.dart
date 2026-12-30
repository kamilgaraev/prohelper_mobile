import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_order.dart';

void main() {
  test('частично созданную запись связывает её серверный ID', () {
    final journal = _group(
      'construction_journal',
      'create_and_submit_entry',
      '/construction-journals/5/entries',
      {'created_entry_id': 42},
    );
    SyncQueueGroup defect(int entryId) => _group(
      'quality_control',
      'create_defect',
      '/quality-control/defects',
      {'project_id': 15, 'construction_journal_entry_id': '$entryId'},
    );

    expect(syncGroupsShareOrder(journal, defect(42)), isTrue);
    expect(syncGroupsShareOrder(journal, defect(43)), isFalse);
  });

  test('материалы журнала зависят от своего остатка и поставки', () {
    final materials = [
      {
        'material_id': 9,
        'custody_warehouse_id': 6,
        'project_material_delivery_id': 42,
      },
    ];
    final journal = _group(
      'construction_journal',
      'create_and_submit_entry',
      '/construction-journals/5/entries',
      {'materials': materials},
    );
    final journalAfterCreation = _group(
      'construction_journal',
      'submit_entry',
      '/journal-entries/18/submit',
      {'stage': 'submit', 'materials': materials},
    );
    SyncQueueGroup custodyReturn(int materialId) => _group(
      'warehouse',
      'custody_return',
      '/warehouse/custody/return',
      {'custody_warehouse_id': 6, 'project_id': 15, 'material_id': materialId},
    );
    SyncQueueGroup receiveDelivery(int deliveryId) => _group(
      'warehouse',
      'receive_project_delivery',
      '/warehouse/project-material-deliveries/$deliveryId/receive',
      {'project_id': 15, 'material_id': deliveryId == 42 ? 9 : 10},
    );

    for (final entry in [journal, journalAfterCreation]) {
      expect(syncGroupsShareOrder(custodyReturn(9), entry), isTrue);
      expect(syncGroupsShareOrder(custodyReturn(10), entry), isFalse);
      expect(syncGroupsShareOrder(receiveDelivery(42), entry), isTrue);
      expect(syncGroupsShareOrder(receiveDelivery(43), entry), isFalse);
    }
  });

  test('фото существующего движения не удерживает создание нового', () {
    SyncQueueGroup photo(int movementId) => _group(
      'warehouse',
      'upload_photos',
      '/warehouse/movements/$movementId/photos',
    );
    final writeOff = _group(
      'warehouse',
      'write_off',
      '/warehouse/operations/write-off',
      {'warehouse_id': 7, 'material_id': 10},
    );
    final receipt = _group(
      'warehouse',
      'create_receipt',
      '/warehouse/operations/receipt',
      {'warehouse_id': 7, 'material_id': 10},
    );

    expect(syncGroupsShareOrder(photo(42), writeOff), isFalse);
    expect(syncGroupsShareOrder(photo(42), receipt), isFalse);
    expect(syncGroupsShareOrder(photo(42), photo(42)), isTrue);
    expect(syncGroupsShareOrder(photo(42), photo(43)), isFalse);
  });

  test('выдача топлива зависит от остатка и от своей смены', () {
    final fuel = _group(
      'machinery_operations',
      'record_fuel',
      '/machinery-operations/fuel-issues',
      {
        'project_id': 15,
        'shift_report_id': '42',
        'warehouse_id': 6,
        'material_id': 9,
      },
    );
    SyncQueueGroup writeOff(int warehouseId) => _group(
      'warehouse',
      'write_off',
      '/warehouse/operations/write-off',
      {'project_id': 16, 'warehouse_id': warehouseId, 'material_id': 9},
    );
    SyncQueueGroup submitShift(int shiftId) => _group(
      'machinery_operations',
      'submit_shift',
      '/machinery-operations/shift-reports/$shiftId/submit',
    );

    expect(syncGroupsShareOrder(fuel, writeOff(6)), isTrue);
    expect(syncGroupsShareOrder(fuel, writeOff(7)), isFalse);
    expect(syncGroupsShareOrder(fuel, submitShift(42)), isTrue);
    expect(syncGroupsShareOrder(fuel, submitShift(43)), isFalse);
  });

  test('выдача имущества сохраняет порядок по общему идентификатору', () {
    SyncQueueGroup issueAsset(int assetId) => _group(
      'machinery_operations',
      'issue_asset',
      '/warehouse/custody/issue',
      {'organization_asset_id': assetId},
    );
    final startShift = _group(
      'machinery_operations',
      'start_shift',
      '/machinery-operations/shift-reports',
      {'asset_id': 55, 'project_id': 15},
    );

    expect(syncGroupsShareOrder(issueAsset(4), issueAsset(4)), isTrue);
    expect(syncGroupsShareOrder(issueAsset(4), issueAsset(5)), isFalse);
    expect(syncGroupsShareOrder(issueAsset(4), startShift), isTrue);
  });

  test('вложение входного контроля задерживает изменение своей записи', () {
    final attachment = _group(
      'quality_control',
      'attach_incoming_control',
      '/quality-control/incoming-controls/18/attachments',
    );
    SyncQueueGroup revision(int controlId) => _group(
      'quality_control',
      'revise_incoming_control',
      '/quality-control/incoming-controls/$controlId/revise',
      {'project_id': 15},
    );

    expect(syncGroupsShareOrder(attachment, revision(18)), isTrue);
    expect(syncGroupsShareOrder(attachment, revision(19)), isFalse);
  });

  test('возврат и отзыв ВК удерживают только свой известный материал', () {
    final revoke = _group(
      'quality_control',
      'revoke_incoming_control',
      '/quality-control/incoming-controls/18/revoke',
      {
        'project_id': 15,
        'queue_material_id': 9,
        'queue_warehouse_id': 6,
        'material_id': 10,
      },
    );
    final returnOther = _group(
      'quality_control',
      'return_incoming_control',
      '/quality-control/incoming-controls/19/return',
      {'project_id': 16, 'queue_material_id': 10, 'queue_warehouse_id': 6},
    );
    SyncQueueGroup writeOff(int materialId) => _group(
      'warehouse',
      'write_off',
      '/warehouse/operations/write-off',
      {'warehouse_id': 7, 'material_id': materialId},
    );

    expect(syncGroupsShareOrder(revoke, returnOther), isFalse);
    expect(syncGroupsShareOrder(revoke, writeOff(10)), isFalse);
    expect(syncGroupsShareOrder(revoke, writeOff(9)), isTrue);
    expect(syncGroupsShareOrder(returnOther, writeOff(10)), isTrue);
  });

  test('приходы одного материала на разные объекты независимы', () {
    SyncQueueGroup receipt(int projectId, int warehouseId) => _group(
      'warehouse',
      'create_receipt',
      '/warehouse/operations/receipt',
      {'project_id': projectId, 'warehouse_id': warehouseId, 'material_id': 9},
    );

    expect(syncGroupsShareOrder(receipt(15, 6), receipt(16, 6)), isTrue);
    expect(syncGroupsShareOrder(receipt(15, 6), receipt(16, 7)), isFalse);
  });

  test('выработка и безопасность имеют независимые записи в одном проекте', () {
    SyncQueueGroup output(int lineId) => _group(
      'production_labor',
      'record_output',
      '/production-labor/output-entries',
      {'project_id': 15, 'work_order_line_id': lineId},
    );
    final finding = _group(
      'safety',
      'create_inspection_finding',
      '/safety-management/inspection-findings',
      {'project_id': 15, 'inspection_id': 42},
    );

    expect(syncGroupsShareOrder(output(42), output(42)), isTrue);
    expect(syncGroupsShareOrder(output(42), output(43)), isFalse);
    expect(syncGroupsShareOrder(output(42), finding), isFalse);
  });
}

SyncQueueGroup _group(
  String module,
  String type,
  String path, [
  Map<String, dynamic> payload = const {},
]) => syncQueueGroup(
  QueuedSyncOperation.fromDraft(
    SyncQueueDraft(
      moduleSlug: module,
      operationType: type,
      method: 'POST',
      endpoint: path,
      payload: payload,
    ),
    createdAt: DateTime.utc(2026),
  ),
);
