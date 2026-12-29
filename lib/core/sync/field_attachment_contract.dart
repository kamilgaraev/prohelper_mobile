import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../network/mobile_api_response.dart';
import 'queued_sync_operation.dart';

const attachmentScopeExtra = 'queued_attachment_scope';
const attachmentFingerprintField = 'queue_attachment_fingerprint';
const queuedAttachmentVersionField = 'queue_attachment_record_version';

const queuedAttachmentReplayField = 'queue_standalone_attachment_replay';
const standaloneAttachmentReplayContract = 'erp-063-v1';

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
      _ => false,
    });

bool confirmsFieldAttachment(
  QueuedSyncOperation operation,
  int? status,
  Object? body, {
  String? sentAttachmentHash,
}) {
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
  final projectId = int.tryParse(
    operation.payload['project_id']?.toString() ?? '',
  );
  if (projectId != null &&
      int.tryParse(data['project_id']?.toString() ?? '') != projectId) {
    return false;
  }

  switch (operation.operationType) {
    case 'create_defect':
      return status == 201 && path == '/quality-control/defects';
    case 'resolve_defect':
      return status == 200 &&
          path == '/quality-control/defects/$returnedId/resolve';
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
  return switch (operation.operationType) {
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
