import 'queued_sync_operation.dart';

enum SyncQueueKind {
  siteRequests,
  machineryAndJournal,
  qualityDefects,
  incomingControl,
  attachment,
}

typedef SyncQueueGroup = (SyncQueueKind, String?);

final _journalSubmitEndpoint = RegExp(r'^/journal-entries/\d+/submit$');

bool isSyncJournalSubmitEndpoint(String endpoint) =>
    _journalSubmitEndpoint.hasMatch(endpoint);

bool syncGroupsShareOrder(SyncQueueGroup? earlier, SyncQueueGroup? later) =>
    earlier == null ||
    later == null ||
    (earlier.$1 == later.$1 && earlier.$1 != SyncQueueKind.attachment) ||
    (earlier.$2 != null && earlier.$2 == later.$2);

bool isStandaloneAttachmentUpload(QueuedSyncOperation operation) =>
    operation.operationType == 'upload_site_request_file' ||
    operation.operationType == 'upload_journal_attachment';

bool canAutomaticallyRetrySyncOperation(QueuedSyncOperation operation) =>
    operation.status == SyncOperationStatuses.queued ||
    (operation.status == SyncOperationStatuses.sending &&
        hasConfirmedSyncIdempotencyContract(operation));

SyncQueueGroup? syncQueueGroup(QueuedSyncOperation operation) {
  final module = operation.moduleSlug;
  final type = operation.operationType;
  if (operation.method.toUpperCase() == 'POST') {
    if (module == 'site_requests' &&
        type == 'upload_site_request_file' &&
        RegExp(r'^/site-requests/\d+/files$').hasMatch(operation.endpoint)) {
      return (SyncQueueKind.attachment, operation.endpoint);
    }
    if (module == 'construction_journal' &&
        type == 'upload_journal_attachment' &&
        RegExp(
          r'^/journal-entries/\d+/attachments$',
        ).hasMatch(operation.endpoint)) {
      return (SyncQueueKind.attachment, operation.endpoint);
    }

    if (module == 'construction_journal' &&
        type == 'submit_entry' &&
        isSyncJournalSubmitEndpoint(operation.endpoint)) {
      return (
        SyncQueueKind.machineryAndJournal,
        operation.endpoint.replaceFirst(RegExp(r'/submit$'), '/attachments'),
      );
    }
    if (module == 'machinery_operations' &&
        type == 'create_shift_report' &&
        operation.endpoint == '/machinery-operations/shift-reports') {
      return const (SyncQueueKind.machineryAndJournal, null);
    }
  }
  if (!_matchesKnownIdempotentEndpoint(operation)) return null;

  final payload = operation.payload;
  return switch ((module, type)) {
    ('site_requests', 'create_site_request')
        when const {
          'material_request',
          'personnel_request',
          'info_request',
          'issue_report',
          'other',
        }.contains(payload['request_type']) =>
      const (SyncQueueKind.siteRequests, null),
    (
      'machinery_operations',
      'start_shift' || 'finish_shift' || 'submit_shift' || 'record_downtime',
    ) ||
    (
      'construction_journal',
      'create_entry' || 'create_and_submit_entry',
    ) => const (SyncQueueKind.machineryAndJournal, null),
    ('machinery_operations', 'record_fuel')
        when (int.tryParse(payload['shift_report_id']?.toString() ?? '') ?? 0) >
            0 =>
      const (SyncQueueKind.machineryAndJournal, null),
    ('quality_control', 'create_defect')
        when payload['construction_journal_entry_id'] == null &&
            payload['completed_work_id'] == null =>
      const (SyncQueueKind.qualityDefects, null),
    ('quality_control', 'resolve_defect') => const (
      SyncQueueKind.qualityDefects,
      null,
    ),
    (
      'quality_control',
      'create_incoming_control' ||
          'decide_incoming_control' ||
          'revise_incoming_control' ||
          'revoke_incoming_control' ||
          'attach_incoming_control' ||
          'executive_incoming_control' ||
          'return_incoming_control',
    ) =>
      const (SyncQueueKind.incomingControl, null),
    _ => null,
  };
}

bool hasConfirmedSyncIdempotencyContract(QueuedSyncOperation operation) {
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
    ('machinery_operations', 'start_shift') =>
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
