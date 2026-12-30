import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../network/mobile_api_response.dart';
import 'queued_sync_operation.dart';

const attachmentScopeExtra = 'queued_attachment_scope';
const attachmentFingerprintField = 'queue_attachment_fingerprint';
const queuedAttachmentVersionField = 'queue_attachment_record_version';

const queuedAttachmentReplayField = 'queue_standalone_attachment_replay';
const standaloneAttachmentReplayContract = 'erp-063-v1';

const warehouseMovementPhotoCapabilityHeader =
    'x-warehouse-movement-photo-idempotency';
const warehouseBalancePhotoCapabilityHeader =
    'x-warehouse-balance-photo-idempotency';
const warehousePhotoCapability = 'v1';
const queuedWarehouseMovementPhotoReplayField =
    'queue_warehouse_movement_photo_replay';
const queuedWarehouseBalancePhotoReplayField =
    'queue_warehouse_balance_photo_replay';

final _warehouseMovementPhotoEndpoint = RegExp(
  r'^/warehouse/movements/([1-9][0-9]*)/photos$',
);
final _warehouseBalancePhotoEndpoint = RegExp(
  r'^/warehouse/balances/([1-9][0-9]*)/([1-9][0-9]*)/photos$',
);
final _warehousePhotoKey = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
final _warehouseLegacyReceiptKey = RegExp(r'^[0-9a-f]{32}$');

typedef WarehousePhotoTarget =
    ({
      String capabilityHeader,
      String replayField,
      Map<String, int> identifiers,
      bool requiresCapability,
    });

WarehousePhotoTarget? warehousePhotoTarget(QueuedSyncOperation operation) {
  if (operation.moduleSlug != 'warehouse' ||
      operation.operationType != 'upload_photos' ||
      operation.method.toUpperCase() != 'POST') {
    return null;
  }
  final movement = _warehouseMovementPhotoEndpoint.firstMatch(
    operation.endpoint,
  );
  final movementId = int.tryParse(movement?[1] ?? '');
  if (movementId != null) {
    return (
      capabilityHeader: warehouseMovementPhotoCapabilityHeader,
      replayField: queuedWarehouseMovementPhotoReplayField,
      identifiers: {'movement_id': movementId},
      requiresCapability: false,
    );
  }
  final balance = _warehouseBalancePhotoEndpoint.firstMatch(operation.endpoint);
  if (balance == null) return null;
  final warehouseId = int.tryParse(balance[1]!);
  final materialId = int.tryParse(balance[2]!);
  if (warehouseId == null || materialId == null) return null;
  return (
    capabilityHeader: warehouseBalancePhotoCapabilityHeader,
    replayField: queuedWarehouseBalancePhotoReplayField,
    identifiers: {'warehouse_id': warehouseId, 'material_id': materialId},
    requiresCapability: true,
  );
}

bool hasWarehousePhotoKey(QueuedSyncOperation operation) {
  final key = operation.payload['idempotency_key'];
  return key is String && _warehousePhotoKey.hasMatch(key);
}

bool hasWarehousePhotoReplay(QueuedSyncOperation operation) {
  final target = warehousePhotoTarget(operation);
  if (target == null || !hasWarehousePhotoKey(operation)) {
    return false;
  }
  final payload = operation.payload;
  if (payload[target.replayField] != warehousePhotoCapability ||
      payload[attachmentFingerprintField] is! String ||
      payload['queue_scope'] is! String ||
      (payload['queue_scope'] as String).isEmpty) {
    return false;
  }
  final attachments = operation.attachments;
  return attachments.isNotEmpty &&
      attachments.length <= 4 &&
      attachments.every(
        (file) =>
            file.encrypted &&
            file.field == 'photos[]' &&
            (file.filename?.isNotEmpty ?? false),
      );
}

bool isWarehouseReceipt(QueuedSyncOperation operation) =>
    operation.moduleSlug == 'warehouse' &&
    operation.operationType == 'create_receipt' &&
    operation.method.toUpperCase() == 'POST' &&
    operation.endpoint == '/warehouse/operations/receipt';

bool hasWarehouseReceiptPhotos(QueuedSyncOperation operation) =>
    isWarehouseReceipt(operation) &&
    operation.attachments.any((file) => file.field == 'photos[]');

bool hasWarehouseReceiptReplayKey(QueuedSyncOperation operation) {
  final key = operation.payload['idempotency_key'];
  return key is String &&
      (_warehousePhotoKey.hasMatch(key) ||
          _warehouseLegacyReceiptKey.hasMatch(key));
}

bool confirmsWarehouseReceipt(
  QueuedSyncOperation operation,
  int? status,
  Object? body,
  List<String> sentHashes,
) {
  if (status != 200 || body is! Map || body['success'] != true) return false;
  final data = MobileApiResponse.dataMap(body);
  final movementId = int.tryParse('${data['movement_id'] ?? ''}');
  final files = operation.attachments;
  if (files.length != sentHashes.length) return false;
  if (double.tryParse('${operation.payload['quantity'] ?? ''}') == 0) {
    final control = data['incoming_control'];
    return movementId == null &&
        control is Map<String, dynamic> &&
        (int.tryParse('${control['id'] ?? ''}') ?? 0) > 0 &&
        _confirmsIncomingFiles(control, files.length, sentHashes);
  }
  if (movementId == null || movementId <= 0) return false;
  final photos = [
    for (var index = 0; index < files.length; index++)
      if (files[index].field == 'photos[]') sentHashes[index],
  ];
  if (files.length > photos.length &&
      (int.tryParse('${data['incoming_control_id'] ?? ''}') ?? 0) <= 0) {
    return false;
  }
  return photos.isEmpty ||
      _confirmsWarehousePhotoList(
        data['photo_gallery'],
        {'movement_id': movementId},
        photos.length,
        photos,
        requireProof: true,
      );
}

bool matchesStandaloneAttachmentEndpoint(QueuedSyncOperation operation) =>
    operation.method.toUpperCase() == 'POST' &&
    (switch ((operation.moduleSlug, operation.operationType)) {
      ('site_requests', 'upload_site_request_file') => RegExp(
        r'^/site-requests/\d+/files$',
      ).hasMatch(operation.endpoint),
      ('construction_journal', 'upload_journal_attachment') => RegExp(
        r'^/journal-entries/\d+/attachments$',
      ).hasMatch(operation.endpoint),
      _ => false,
    });

bool _supportsStandaloneAttachmentReplay(QueuedSyncOperation operation) {
  final payload = operation.payload;
  final key = payload['idempotency_key'];
  final scope = payload['queue_scope'];
  final attachment = operation.attachments.singleOrNull;
  return matchesStandaloneAttachmentEndpoint(operation) &&
      key is String &&
      RegExp(r'^[A-Za-z0-9_-]{16,128}$').hasMatch(key) &&
      scope is String &&
      scope.isNotEmpty &&
      attachment != null &&
      attachment.encrypted &&
      attachment.field == 'file' &&
      (attachment.filename?.isNotEmpty ?? false);
}

bool hasStandaloneAttachmentReplay(QueuedSyncOperation operation) =>
    operation.payload[queuedAttachmentReplayField] ==
        standaloneAttachmentReplayContract &&
    _supportsStandaloneAttachmentReplay(operation);

bool isFieldAttachment(QueuedSyncOperation operation) =>
    operation.attachments.isNotEmpty &&
    (switch ((operation.moduleSlug, operation.operationType)) {
      ('site_requests', 'upload_site_request_file') ||
      ('construction_journal', 'upload_journal_attachment') ||
      (
        'quality_control',
        'create_defect' ||
            'resolve_defect' ||
            'create_incoming_control' ||
            'decide_incoming_control' ||
            'revise_incoming_control' ||
            'attach_incoming_control',
      ) => true,
      ('warehouse', 'upload_photos') => warehousePhotoTarget(operation) != null,
      ('warehouse', 'create_receipt') => isWarehouseReceipt(operation),
      ('warehouse', 'receive_project_delivery') ||
      ('procurement', 'receive_materials') => true,
      _ => false,
    });

bool confirmsFieldAttachment(
  QueuedSyncOperation operation,
  int? status,
  Object? body, {
  String? sentAttachmentHash,
  List<String> sentAttachmentHashes = const [],
}) {
  final warehousePhoto = warehousePhotoTarget(operation);
  if (warehousePhoto != null) {
    return _confirmsWarehousePhotos(
      operation,
      warehousePhoto,
      status,
      body,
      sentAttachmentHashes,
    );
  }
  if (body is! Map || body['success'] != true || body['data'] is! Map) {
    return false;
  }
  final data = MobileApiResponse.dataMap(body);
  final path = operation.endpoint;
  final returnedId = int.tryParse(data['id']?.toString() ?? '');
  switch (operation.operationType) {
    case 'upload_site_request_file':
      return status == 201 &&
          returnedId != null &&
          returnedId > 0 &&
          RegExp(r'^/site-requests/\d+/files$').hasMatch(path);
    case 'upload_journal_attachment':
      return status == 201 &&
          RegExp(r'^/journal-entries/\d+/attachments$').hasMatch(path) &&
          RegExp(
            r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
            caseSensitive: false,
          ).hasMatch(data['id']?.toString() ?? '');
  }
  if (returnedId == null || returnedId <= 0) return false;
  switch (operation.operationType) {
    case 'receive_project_delivery':
      return status == 200 &&
          path == '/warehouse/project-material-deliveries/$returnedId/receive';
    case 'receive_materials':
      return status == 200 &&
          path == '/procurement/purchase-orders/$returnedId/receive-materials';
  }
  final projectId = int.tryParse(
    operation.payload['project_id']?.toString() ?? '',
  );
  if (projectId != null &&
      int.tryParse(data['project_id']?.toString() ?? '') != projectId) {
    return false;
  }

  switch (operation.operationType) {
    case 'create_defect':
      return status == 201 &&
          path == '/quality-control/defects' &&
          _confirmsDefectPhotos(operation, data, sentAttachmentHashes);
    case 'resolve_defect':
      return status == 200 &&
          path == '/quality-control/defects/$returnedId/resolve' &&
          _confirmsDefectPhotos(operation, data, sentAttachmentHashes);
  }

  final version = int.tryParse(data['version']?.toString() ?? '');
  final expectedVersion = int.tryParse(
    (operation.payload[queuedAttachmentVersionField] ??
                operation.payload['expected_version'])
            ?.toString() ??
        '',
  );
  if (version == null ||
      version <= 0 ||
      (expectedVersion != null && version <= expectedVersion)) {
    return false;
  }
  final base = '/quality-control/incoming-controls';
  final endpointConfirmed = switch (operation.operationType) {
    'create_incoming_control' => status == 201 && path == base,
    'decide_incoming_control' =>
      status == 200 && path == '$base/$returnedId/decision',
    'revise_incoming_control' =>
      status == 200 && path == '$base/$returnedId/revise',
    'attach_incoming_control' =>
      status == 200 &&
          path == '$base/$returnedId/attachments' &&
          _confirmsIncomingAttachment(operation, data, sentAttachmentHash),
    _ => false,
  };
  if (!endpointConfirmed) return false;
  return operation.operationType == 'attach_incoming_control' ||
      _confirmsIncomingFiles(
        data,
        operation.attachments.length,
        sentAttachmentHashes,
      );
}

bool _confirmsDefectPhotos(
  QueuedSyncOperation operation,
  Map<String, dynamic> data,
  List<String> sentHashes,
) {
  final photos = data['photos'];
  final uploadedIds = data['uploaded_photo_ids'];
  final attachments = operation.attachments;
  final payload = operation.payload;
  final actor = int.tryParse(
    '${payload['queue_scope'] ?? ''}'.split(':').first,
  );
  if (actor == null ||
      actor <= 0 ||
      photos is! List ||
      uploadedIds is! List ||
      sentHashes.length != attachments.length ||
      uploadedIds.length != attachments.length ||
      attachments.isEmpty) {
    return false;
  }

  final selectedIds = <int>{};
  for (final value in uploadedIds) {
    final id = int.tryParse('${value ?? ''}');
    if (id == null || id <= 0 || !selectedIds.add(id)) return false;
  }
  final expected = <(String, String), int>{};
  for (var index = 0; index < attachments.length; index++) {
    final typeField = attachments[index].field.replaceFirst(
      RegExp(r'\[file\]$'),
      '[type]',
    );
    final type = payload[typeField];
    if (type is! String || type.isEmpty) return false;
    expected.update(
      (type, sentHashes[index]),
      (count) => count + 1,
      ifAbsent: () => 1,
    );
  }

  final verifiedIds = <int>{};
  for (final photo in photos.whereType<Map>()) {
    final id = int.tryParse('${photo['id'] ?? ''}');
    if (id == null || !selectedIds.contains(id)) continue;
    final type = photo['type'];
    final hash = photo['sha256'];
    final url = photo['url'];
    if (type is! String ||
        hash is! String ||
        url is! String ||
        url.trim().isEmpty ||
        int.tryParse('${photo['uploaded_by_id'] ?? ''}') != actor ||
        !verifiedIds.add(id)) {
      return false;
    }
    final evidence = (type, hash);
    final remaining = expected[evidence];
    if (remaining == null) return false;
    if (remaining == 1) {
      expected.remove(evidence);
    } else {
      expected[evidence] = remaining - 1;
    }
  }
  return expected.isEmpty;
}

bool _confirmsIncomingFiles(
  Map<String, dynamic> data,
  int expectedLength,
  List<String> sentHashes,
) {
  if (expectedLength == 0) return true;
  final files = data['attachments'];
  if (sentHashes.length != expectedLength || files is! List) return false;
  final ids = <String>{};
  final outstanding = [...sentHashes];
  for (final file in files.whereType<Map>()) {
    final id = file['id'];
    final hash = file['content_hash'];
    if (id is String && id.isNotEmpty && ids.add(id) && hash is String) {
      outstanding.remove(hash);
    }
  }
  return outstanding.isEmpty;
}

bool _confirmsWarehousePhotos(
  QueuedSyncOperation operation,
  WarehousePhotoTarget target,
  int? status,
  Object? body,
  List<String> sentHashes,
) {
  if (status != 200 || body is! Map || body['success'] != true) return false;
  return _confirmsWarehousePhotoList(
    body['data'],
    target.identifiers,
    operation.attachments.length,
    sentHashes,
    requireProof:
        target.requiresCapability ||
        operation.payload[target.replayField] == warehousePhotoCapability,
  );
}

bool _confirmsWarehousePhotoList(
  Object? photos,
  Map<String, int> identifiers,
  int expectedLength,
  List<String> sentHashes, {
  required bool requireProof,
}) {
  if (photos is! List || photos.length != expectedLength) {
    return false;
  }
  final ids = <int>{};
  for (var index = 0; index < photos.length; index++) {
    final photo = photos[index];
    if (photo is! Map) return false;
    final id = int.tryParse(photo['id']?.toString() ?? '');
    final url = photo['url'];
    if (id == null ||
        id <= 0 ||
        !ids.add(id) ||
        url is! String ||
        url.isEmpty) {
      return false;
    }
    if (requireProof ||
        identifiers.keys.any(photo.containsKey) ||
        photo.containsKey('sha256')) {
      if (index >= sentHashes.length ||
          identifiers.entries.any(
            (entry) => int.tryParse('${photo[entry.key] ?? ''}') != entry.value,
          ) ||
          photo['sha256'] != sentHashes[index]) {
        return false;
      }
    }
  }
  return true;
}

bool _confirmsIncomingAttachment(
  QueuedSyncOperation operation,
  Map<String, dynamic> data,
  String? sentHash,
) {
  final scope = operation.payload['queue_scope']?.toString();
  final actor = int.tryParse(scope?.split(':').first ?? '');
  final key = operation.payload['idempotency_key']?.toString();
  final attachments = data['attachments'];
  if (actor == null ||
      actor <= 0 ||
      key == null ||
      key.isEmpty ||
      sentHash == null ||
      attachments is! List) {
    return false;
  }
  final expectedId = sha256.convert(utf8.encode('$actor:$key')).toString();
  return attachments.whereType<Map>().any(
    (file) => file['id'] == expectedId && file['content_hash'] == sentHash,
  );
}
