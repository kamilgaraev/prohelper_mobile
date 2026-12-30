import 'field_attachment_contract.dart';
import 'queued_sync_operation.dart';
import 'sync_queue_draft.dart';

const queuedMachineryAssetIdField = 'queue_machinery_asset_id';
const syncQueueOrderMetadataFields = {
  queuedMachineryAssetIdField,
  'queue_project_id',
  'queue_material_id',
  'queue_warehouse_id',
};

enum _SyncResource {
  siteRequest(),
  siteRequestAttachment(),
  materialRequest(),
  equipmentRequest(),
  shift(),
  equipment(crossProject: true),
  canonicalEquipment(crossProject: true),
  maintenanceOrder(),
  journalEntry(),
  journalSchedule(),
  defect(),
  completedWork(),
  incomingControl(),
  stock(crossProject: true),
  warehouseMovement(),
  warehouseMovementAttachment(),
  projectDelivery(),
  purchaseOrder(),
  workOrderLine(),
  dailyAssignment(),
  safetyIncident(),
  safetyViolation(),
  safetyInspection();

  const _SyncResource({this.crossProject = false});

  final bool crossProject;
}

typedef _OrderReference = (_SyncResource, int?, int?, {bool lookup});

class SyncQueueGroup {
  const SyncQueueGroup._(this._projectId, this._references);

  final int? _projectId;
  final List<_OrderReference> _references;
}

_OrderReference _ref(_SyncResource resource, [int? id, int? parentId]) => (
  resource,
  id,
  parentId,
  lookup: false,
);

_OrderReference _lookup(_SyncResource resource, int? id) => (
  resource,
  id,
  null,
  lookup: true,
);

final _journalSubmitEndpoint = RegExp(r'^/journal-entries/\d+/submit$');

bool isSyncJournalSubmitEndpoint(String endpoint) =>
    _journalSubmitEndpoint.hasMatch(endpoint);

bool syncGroupsShareOrder(SyncQueueGroup earlier, SyncQueueGroup later) {
  final sameProject =
      earlier._projectId == null ||
      later._projectId == null ||
      earlier._projectId == later._projectId;
  if (earlier._references.isEmpty || later._references.isEmpty) {
    return sameProject ||
        earlier._references.any((reference) => reference.$1.crossProject) ||
        later._references.any((reference) => reference.$1.crossProject);
  }

  return earlier._references.any(
    (left) => later._references.any(
      (right) => _referencesShareOrder(left, right, sameProject),
    ),
  );
}

bool _referencesShareOrder(
  _OrderReference left,
  _OrderReference right,
  bool sameProject,
) {
  final (resource, id, parentId, lookup: isLookup) = left;
  final (otherResource, otherId, otherParentId, lookup: otherIsLookup) = right;
  final equipmentIdentity =
      (resource == _SyncResource.equipment &&
          otherResource == _SyncResource.canonicalEquipment) ||
      (resource == _SyncResource.canonicalEquipment &&
          otherResource == _SyncResource.equipment);
  if (equipmentIdentity) return true;
  if (resource != otherResource) return false;
  if (isLookup && otherIsLookup) return false;
  if (resource == _SyncResource.warehouseMovement &&
      id == null &&
      otherId == null) {
    return false;
  }
  final sameParent =
      parentId == null || otherParentId == null || parentId == otherParentId;
  if (resource == _SyncResource.stock && !sameParent) return false;
  if (id != null && otherId != null) return id == otherId;
  if (resource == _SyncResource.incomingControl && !sameProject) return false;
  if (parentId != null && otherParentId != null) return sameParent;
  return resource.crossProject || sameProject;
}

bool isStandaloneAttachmentUpload(QueuedSyncOperation operation) =>
    operation.operationType == 'upload_site_request_file' ||
    operation.operationType == 'upload_journal_attachment';

bool canAutomaticallyRetrySyncOperation(QueuedSyncOperation operation) =>
    operation.status == SyncOperationStatuses.queued ||
    (operation.status == SyncOperationStatuses.sending &&
        hasConfirmedSyncIdempotencyContract(operation));

SyncQueueGroup syncQueueGroup(QueuedSyncOperation operation) {
  final payload = operation.payload;
  final projectId = _orderId(
    payload['project_id'],
    payload['queue_project_id'],
  );
  return SyncQueueGroup._(projectId, _orderReferences(operation, payload));
}

List<_OrderReference> _orderReferences(
  QueuedSyncOperation operation,
  Map<String, dynamic> payload,
) {
  final path = Uri.tryParse(operation.endpoint)?.path ?? operation.endpoint;
  final key = (operation.moduleSlug, operation.operationType);
  final method = operation.method.toUpperCase();
  final pathSegments = path.split('/');
  int? pathId(int segment) =>
      segment < pathSegments.length ? _positiveId(pathSegments[segment]) : null;
  int? id(String field) => _positiveId(payload[field]);
  final materialId = id('queue_material_id') ?? id('material_id');
  final assetId = _orderId(
    payload['asset_id'],
    payload[queuedMachineryAssetIdField],
  );
  final journalId = id('journal_id') ?? id('queue_journal_id');
  final taskId = id('schedule_task_id');
  final requestType = payload['request_type'];

  if (matchesStandaloneAttachmentEndpoint(operation)) {
    return switch (key) {
      ('site_requests', 'upload_site_request_file') => [
        _ref(_SyncResource.siteRequestAttachment, pathId(2)),
      ],
      ('construction_journal', 'upload_journal_attachment') => [
        _ref(_SyncResource.journalEntry, pathId(2), journalId),
      ],
      _ => const [],
    };
  }
  if (key == ('construction_journal', 'submit_entry') &&
      method == 'POST' &&
      isSyncJournalSubmitEndpoint(path)) {
    return [
      _ref(_SyncResource.journalEntry, pathId(2), journalId),
      _ref(_SyncResource.journalSchedule, taskId),
      ..._journalMaterialReferences(payload['materials']),
    ];
  }
  if (key == ('schedule', 'record_daily_work_fact') &&
      method == 'PATCH' &&
      _dailyWorkFactEndpoint.hasMatch(path)) {
    return [_ref(_SyncResource.dailyAssignment, pathId(3))];
  }
  if (key == ('warehouse', 'upload_photos') && method == 'POST') {
    if (warehousePhotoTarget(operation)?.identifiers['movement_id']
        case final int movementId) {
      return [_ref(_SyncResource.warehouseMovementAttachment, movementId)];
    }
    if (_warehouseBalancePhotoEndpoint.hasMatch(path)) {
      return [_ref(_SyncResource.stock, pathId(4), pathId(3))];
    }
  }
  final legacyShift =
      key == ('machinery_operations', 'create_shift_report') &&
      method == 'POST' &&
      path == '/machinery-operations/shift-reports';
  if (!legacyShift && !_matchesKnownIdempotentEndpoint(operation)) {
    return const [];
  }

  return switch (key) {
    ('site_requests', 'create_site_request')
        when const {
          'material_request',
          'personnel_request',
          'equipment_request',
          'info_request',
          'issue_report',
          'other',
        }.contains(requestType) =>
      [
        _ref(_SyncResource.siteRequest),
        if (requestType == 'material_request')
          _ref(_SyncResource.materialRequest),
        if (requestType == 'equipment_request')
          _ref(_SyncResource.equipmentRequest),
      ],
    ('machinery_operations', 'start_shift' || 'create_shift_report') => [
      _ref(_SyncResource.shift, id('shift_report_id'), assetId),
      _ref(_SyncResource.equipment, assetId),
      _lookup(_SyncResource.equipmentRequest, id('site_request_id')),
      _lookup(_SyncResource.journalSchedule, taskId),
    ],
    ('machinery_operations', 'finish_shift' || 'submit_shift') => [
      _ref(_SyncResource.shift, pathId(3), assetId),
      if (operation.operationType == 'finish_shift')
        _ref(_SyncResource.equipment, assetId),
    ],
    ('machinery_operations', 'record_downtime') => [
      _ref(_SyncResource.shift, id('shift_report_id'), assetId),
    ],
    ('machinery_operations', 'record_fuel') => [
      _ref(_SyncResource.shift, id('shift_report_id'), assetId),
      _ref(_SyncResource.equipment, assetId),
      _ref(_SyncResource.stock, materialId, id('warehouse_id')),
    ],
    ('machinery_operations', 'complete_maintenance') => [
      _ref(_SyncResource.maintenanceOrder, pathId(3)),
      _ref(_SyncResource.equipment, assetId),
    ],
    ('machinery_operations', 'issue_asset') => [
      _ref(_SyncResource.canonicalEquipment, id('organization_asset_id')),
    ],
    ('construction_journal', 'create_entry' || 'create_and_submit_entry') => [
      _ref(
        _SyncResource.journalEntry,
        id('created_entry_id') ?? id('entry_id'),
        pathId(2),
      ),
      _ref(_SyncResource.journalSchedule, taskId),
      ..._journalMaterialReferences(payload['materials']),
    ],
    ('quality_control', 'create_defect') => [
      _ref(_SyncResource.defect),
      if (payload['construction_journal_entry_id'] != null)
        _ref(_SyncResource.journalEntry, id('construction_journal_entry_id')),
      if (payload['completed_work_id'] != null)
        _ref(_SyncResource.completedWork, id('completed_work_id')),
    ],
    ('quality_control', 'resolve_defect') => [
      _ref(_SyncResource.defect, pathId(3)),
    ],
    ('quality_control', 'create_incoming_control') => [
      _ref(_SyncResource.incomingControl, null, materialId),
      _ref(_SyncResource.stock, materialId),
      if (payload['source_type'] == 'project_delivery')
        _ref(_SyncResource.projectDelivery, id('source_id')),
      if (payload['source_type'] == 'warehouse_receipt')
        _ref(_SyncResource.warehouseMovement, id('source_id')),
      if (payload['source_type'] == 'purchase_receipt')
        _ref(_SyncResource.purchaseOrder, id('purchase_order_id')),
    ],
    (
      'quality_control',
      'decide_incoming_control' ||
          'revise_incoming_control' ||
          'revoke_incoming_control' ||
          'return_incoming_control',
    ) =>
      [
        _ref(_SyncResource.incomingControl, pathId(3), materialId),
        _ref(_SyncResource.stock, materialId),
      ],
    (
      'quality_control',
      'attach_incoming_control' || 'executive_incoming_control',
    ) =>
      [_ref(_SyncResource.incomingControl, pathId(3), materialId)],
    ('warehouse', 'custody_issue' || 'custody_return') => [
      _ref(_SyncResource.stock, materialId),
    ],
    ('warehouse', 'create_receipt' || 'write_off') => [
      _ref(_SyncResource.stock, materialId, id('warehouse_id')),
      if (operation.operationType == 'create_receipt') ...[
        _ref(_SyncResource.warehouseMovement),
        _ref(_SyncResource.incomingControl, null, materialId),
      ],
    ],
    ('warehouse', 'create_transfer') => [
      _ref(_SyncResource.stock, materialId, id('from_warehouse_id')),
      _ref(_SyncResource.stock, materialId, id('to_warehouse_id')),
    ],
    ('warehouse', 'receive_project_delivery') => [
      _ref(_SyncResource.projectDelivery, pathId(3)),
      _ref(_SyncResource.materialRequest, id('site_request_id')),
      _ref(_SyncResource.stock, materialId, id('project_warehouse_id')),
      _ref(_SyncResource.warehouseMovement),
      _ref(_SyncResource.incomingControl, null, materialId),
    ],
    ('procurement', 'receive_materials') => [
      _ref(_SyncResource.purchaseOrder, pathId(3)),
      _ref(_SyncResource.materialRequest, id('site_request_id')),
      _ref(_SyncResource.stock, null, id('warehouse_id')),
      _ref(_SyncResource.warehouseMovement),
      _ref(_SyncResource.incomingControl),
    ],
    ('production_labor', 'record_output') => [
      _ref(_SyncResource.workOrderLine, id('work_order_line_id')),
    ],
    ('safety', 'create_incident') => [_ref(_SyncResource.safetyIncident)],
    ('safety', 'create_violation') => [_ref(_SyncResource.safetyViolation)],
    ('safety', 'create_inspection_finding') => [
      _ref(_SyncResource.safetyInspection, id('inspection_id')),
    ],
    _ => const [],
  };
}

Iterable<_OrderReference> _journalMaterialReferences(Object? rows) sync* {
  if (rows is! List) return;
  for (final row in rows.whereType<Map>()) {
    final deliveryId = _positiveId(row['project_material_delivery_id']);
    final warehouseId = _positiveId(row['custody_warehouse_id']);
    if (deliveryId != null || warehouseId != null) {
      yield _ref(
        _SyncResource.stock,
        _positiveId(row['material_id']),
        warehouseId,
      );
    }
    if (deliveryId != null) {
      yield _ref(_SyncResource.projectDelivery, deliveryId);
    }
  }
}

final _dailyWorkFactEndpoint = RegExp(
  r'^/schedule/daily-plan-assignments/\d+/fact$',
);
final _warehouseBalancePhotoEndpoint = RegExp(
  r'^/warehouse/balances/\d+/\d+/photos$',
);

int? _positiveId(Object? value) {
  final parsed = int.tryParse(value?.toString() ?? '');
  return parsed != null && parsed > 0 ? parsed : null;
}

int? _orderId(Object? wireValue, Object? queuedValue) {
  final wireId = _positiveId(wireValue);
  final queuedId = _positiveId(queuedValue);
  if (wireId != null && queuedId != null && wireId != queuedId) return null;
  return wireId ?? queuedId;
}

bool hasConfirmedSyncIdempotencyContract(QueuedSyncOperation operation) {
  if (hasWarehouseReceiptPhotos(operation) &&
      operation.payload[syncQueueDurableCommandField] != true) {
    return false;
  }
  if (hasStandaloneAttachmentReplay(operation) ||
      hasWarehousePhotoReplay(operation)) {
    return true;
  }
  final key = operation.payload['idempotency_key']?.toString().trim();
  return key != null &&
      key.isNotEmpty &&
      _matchesKnownIdempotentEndpoint(operation);
}

bool _matchesKnownIdempotentEndpoint(QueuedSyncOperation operation) {
  if (operation.method.toUpperCase() != 'POST') return false;

  final path = Uri.tryParse(operation.endpoint)?.path ?? operation.endpoint;
  return switch ((operation.moduleSlug, operation.operationType)) {
    ('site_requests', 'create_site_request') => path == '/site-requests',
    ('machinery_operations', 'start_shift' || 'create_shift_report') =>
      path == '/machinery-operations/shift-reports',
    ('machinery_operations', 'finish_shift') => RegExp(
      r'^/machinery-operations/shift-reports/\d+/finish$',
    ).hasMatch(path),
    ('machinery_operations', 'submit_shift') => RegExp(
      r'^/machinery-operations/shift-reports/\d+/submit$',
    ).hasMatch(path),
    ('machinery_operations', 'record_downtime') =>
      path == '/machinery-operations/downtimes',
    ('machinery_operations', 'record_fuel') =>
      path == '/machinery-operations/fuel-issues',
    ('machinery_operations', 'complete_maintenance') => RegExp(
      r'^/machinery-operations/maintenance-orders/\d+/complete$',
    ).hasMatch(path),
    ('machinery_operations', 'issue_asset') =>
      path == '/warehouse/custody/issue',
    ('production_labor', 'record_output') =>
      path == '/production-labor/output-entries',
    ('quality_control', 'create_defect') => path == '/quality-control/defects',
    ('quality_control', 'resolve_defect') => RegExp(
      r'^/quality-control/defects/\d+/resolve$',
    ).hasMatch(path),
    ('quality_control', 'create_incoming_control') =>
      path == '/quality-control/incoming-controls',
    ('quality_control', 'decide_incoming_control') => RegExp(
      r'^/quality-control/incoming-controls/\d+/decision$',
    ).hasMatch(path),
    ('quality_control', 'revise_incoming_control') => RegExp(
      r'^/quality-control/incoming-controls/\d+/revise$',
    ).hasMatch(path),
    ('quality_control', 'revoke_incoming_control') => RegExp(
      r'^/quality-control/incoming-controls/\d+/revoke$',
    ).hasMatch(path),
    ('quality_control', 'attach_incoming_control') => RegExp(
      r'^/quality-control/incoming-controls/\d+/attachments$',
    ).hasMatch(path),
    ('quality_control', 'executive_incoming_control') => RegExp(
      r'^/quality-control/incoming-controls/\d+/executive-document$',
    ).hasMatch(path),
    ('quality_control', 'return_incoming_control') => RegExp(
      r'^/quality-control/incoming-controls/\d+/return$',
    ).hasMatch(path),
    ('safety', 'create_incident') => path == '/safety-management/incidents',
    ('safety', 'create_violation') => path == '/safety-management/violations',
    ('safety', 'create_inspection_finding') =>
      path == '/safety-management/inspection-findings',
    ('warehouse', 'custody_issue') => path == '/warehouse/custody/issue',
    ('warehouse', 'write_off') => path == '/warehouse/operations/write-off',
    ('warehouse', 'custody_return') => path == '/warehouse/custody/return',
    ('warehouse', 'receive_project_delivery') => RegExp(
      r'^/warehouse/project-material-deliveries/\d+/receive$',
    ).hasMatch(path),
    ('warehouse', 'create_receipt') => path == '/warehouse/operations/receipt',
    ('warehouse', 'create_transfer') =>
      path == '/warehouse/operations/transfer',
    ('procurement', 'receive_materials') => RegExp(
      r'^/procurement/purchase-orders/\d+/receive-materials$',
    ).hasMatch(path),
    ('legal_archive', 'upload_paper_original') => RegExp(
      r'^/legal-archive/signature-requests/\d+/upload-original$',
    ).hasMatch(path),
    ('legal_archive', final action) =>
      RegExp(r'^/legal-archive/documents/\d+/actions/[^/]+$').hasMatch(path) &&
          path.endsWith('/actions/$action'),
    ('construction_journal', 'create_entry' || 'create_and_submit_entry') =>
      RegExp(r'^/construction-journals/\d+/entries$').hasMatch(path),
    _ => false,
  };
}
