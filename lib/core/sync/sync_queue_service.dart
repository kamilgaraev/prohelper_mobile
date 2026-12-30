import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../network/api_exception.dart';
import '../network/mobile_api_response.dart';
import 'field_attachment_contract.dart';
import 'queued_sync_operation.dart';
import 'site_request_creation.dart';
import 'sync_queue_draft.dart';
import 'sync_queue_order.dart';
import 'sync_queue_store.dart';

class SyncQueueMessages {
  static const siteRequestNotConfirmed =
      'Сервер не подтвердил создание заявки. Проверьте список заявок.';
  static const queuedForNetwork = 'Будет отправлено при восстановлении связи';
  static const serverFailure =
      'На сервере произошла ошибка. Операция сохранена и доступна для повтора.';
  static const permissionDenied =
      'Недостаточно прав для отправки сохраненной операции.';
  static const unknownOutcome =
      'Неизвестно, выполнено ли действие на сервере. Проверьте его перед повторной отправкой.';
  static const attachmentRouteUnavailable =
      'Сервер не подтвердил загрузку фото. Файл сохранён для повтора.';
  static const waitingForPredecessor = 'Ждёт предыдущей операции.';
  static const attachmentUnavailable =
      'Не удалось открыть вложение. Прикрепите файл повторно.';
  static const differentCommandForKey =
      'Сохранённая операция с этим ключом содержит другие данные.';
}

class SyncQueuedException extends ApiException {
  const SyncQueuedException({
    this.queueId,
    this.requiresReview = false,
    String? message,
  }) : super(
         message ??
             (requiresReview
                 ? SyncQueueMessages.unknownOutcome
                 : SyncQueueMessages.queuedForNetwork),
       );

  final int? queueId;
  final bool requiresReview;
}

class PendingFieldAttachmentsException extends SyncQueuedException {
  const PendingFieldAttachmentsException(int id)
    : super(
        queueId: id,
        requiresReview: true,
        message: 'Проверьте сохранённое вложение перед сменой организации.',
      );
}

class SyncQueueProcessResult {
  const SyncQueueProcessResult({
    required this.successCount,
    required this.retryCount,
    required this.blockedCount,
  });

  final int successCount;
  final int retryCount;
  final int blockedCount;
}

typedef SiteRequestAttachmentDelivery =
    ({
      int operationId,
      int requestId,
      int? projectId,
      int? fileId,
      String? name,
    });

class SyncQueueService {
  SyncQueueService({
    required SyncQueueStore store,
    required Dio dio,
    DateTime Function()? now,
    String? Function()? currentScope,
    bool Function()? onlineVerified,
    bool Function()? attachmentContextAvailable,
    bool standaloneAttachmentReplayEnabled = false,
    Future<String> Function(
      SyncAttachmentRef attachment,
      String ownerIdentity,
      String context,
    )?
    stageQueuedAttachment,
    Future<String> Function(SyncAttachmentRef attachment, String ownerIdentity)?
    materializeAttachment,
    Future<void> Function(String path)? deleteMaterializedAttachment,
    Future<void> Function(SyncAttachmentRef attachment)? deleteQueuedAttachment,
    Future<bool> Function()? verifyOnline,
  }) : _store = store,
       _dio = dio,
       _now = now ?? DateTime.now,
       _currentScope = currentScope,
       _onlineVerified = onlineVerified,
       _attachmentContextAvailable = attachmentContextAvailable,
       _standaloneAttachmentReplayEnabled = standaloneAttachmentReplayEnabled,
       _stageQueuedAttachment = stageQueuedAttachment,
       _materializeAttachment = materializeAttachment,
       _deleteMaterializedAttachment = deleteMaterializedAttachment,
       _deleteQueuedAttachment = deleteQueuedAttachment,
       _verifyOnline = verifyOnline;

  final SyncQueueStore _store;
  final Dio _dio;
  final DateTime Function() _now;
  final String? Function()? _currentScope;
  final bool Function()? _onlineVerified;
  final bool Function()? _attachmentContextAvailable;
  final bool _standaloneAttachmentReplayEnabled;
  final Future<String> Function(
    SyncAttachmentRef attachment,
    String ownerIdentity,
    String context,
  )?
  _stageQueuedAttachment;
  final Future<String> Function(
    SyncAttachmentRef attachment,
    String ownerIdentity,
  )?
  _materializeAttachment;
  final Future<void> Function(String path)? _deleteMaterializedAttachment;
  final Future<void> Function(SyncAttachmentRef attachment)?
  _deleteQueuedAttachment;
  final Future<bool> Function()? _verifyOnline;
  final StreamController<int> _changes = StreamController<int>.broadcast();
  final _siteRequestAttachmentHistory =
      <int, ({String scope, SiteRequestAttachmentDelivery delivery})>{};
  final _receiptValidationFailures = <int>{};
  var _changeVersion = 0;
  Future<SyncQueueProcessResult>? _processing;

  String? get currentScope => _currentScope?.call();
  DateTime get currentTime => _now();
  bool get requiresScope => _currentScope != null;
  Stream<int> get changes => _changes.stream;

  List<SiteRequestAttachmentDelivery> siteRequestAttachmentDeliveries({
    required String scope,
    required int requestId,
    required int? projectId,
  }) {
    if (scope != currentScope) return const [];
    return [
      for (final entry in _siteRequestAttachmentHistory.values)
        if (entry.scope == scope &&
            entry.delivery.requestId == requestId &&
            (entry.delivery.projectId == null ||
                entry.delivery.projectId == projectId))
          entry.delivery,
    ];
  }

  void forgetSiteRequestAttachment({
    required String scope,
    required int requestId,
    required int fileId,
  }) {
    if (scope != currentScope) return;
    _siteRequestAttachmentHistory.removeWhere(
      (_, entry) =>
          entry.scope == scope &&
          entry.delivery.requestId == requestId &&
          entry.delivery.fileId == fileId,
    );
    _changes.add(++_changeVersion);
  }

  void _rememberSiteRequestAttachment(
    QueuedSyncOperation operation,
    String? scope, {
    int? fileId,
    String? name,
  }) {
    if (scope == null ||
        scope != currentScope ||
        operation.payload['queue_scope'] != scope ||
        operation.operationType != 'upload_site_request_file' ||
        !matchesStandaloneAttachmentEndpoint(operation)) {
      return;
    }
    final requestId = int.tryParse(operation.endpoint.split('/')[2]);
    if (requestId == null) return;
    final filename = name ?? operation.attachments.singleOrNull?.filename;
    _siteRequestAttachmentHistory[operation.id] = (
      scope: scope,
      delivery: (
        operationId: operation.id,
        requestId: requestId,
        projectId: int.tryParse(
          '${operation.payload['queue_project_id'] ?? ''}',
        ),
        fileId: fileId,
        name: filename?.replaceAll(r'\', '/').split('/').last,
      ),
    );
    if (_siteRequestAttachmentHistory.length > 100) {
      _siteRequestAttachmentHistory.remove(
        _siteRequestAttachmentHistory.keys.first,
      );
    }
    _changes.add(++_changeVersion);
  }

  Future<QueuedSyncOperation> _save(QueuedSyncOperation operation) async {
    final stored = await _store.put(operation);
    _changes.add(++_changeVersion);
    return stored;
  }

  Future<void> _remove(int id) async {
    await _store.delete(id);
    _receiptValidationFailures.remove(id);
    _changes.add(++_changeVersion);
  }

  static bool shouldQueueDioException(DioException error) {
    if (_isNetworkError(error)) {
      return true;
    }

    final statusCode = error.response?.statusCode;
    return _isServerError(statusCode);
  }

  Future<QueuedSyncOperation> enqueue(
    SyncQueueDraft draft, {
    DioException? initialFailure,
    bool waitingForPredecessor = false,
  }) async {
    final scope = currentScope;
    if (requiresScope && (scope == null || scope.isEmpty)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    final draftScope = draft.payload['queue_scope']?.toString();
    if (requiresScope &&
        draftScope != null &&
        draftScope.isNotEmpty &&
        draftScope != scope) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    final scopedDraft =
        scope == null
            ? draft
            : SyncQueueDraft(
              moduleSlug: draft.moduleSlug,
              operationType: draft.operationType,
              method: draft.method,
              endpoint: draft.endpoint,
              payload: {...draft.payload, 'queue_scope': scope},
              attachments: draft.attachments,
              multipart: draft.multipart,
            );
    final (preparedDraft, stagedAttachments) = await _stageDraftAttachments(
      scopedDraft,
      ownerIdentity: scope,
    );
    try {
      if (requiresScope && scope != currentScope) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      final operation = QueuedSyncOperation.fromDraft(
        preparedDraft,
        createdAt: _now(),
      );
      if (initialFailure != null) {
        _recordInitialFailure(operation, initialFailure);
      } else if (waitingForPredecessor) {
        operation.lastBusinessError = SyncQueueMessages.waitingForPredecessor;
      }
      final stored = await _save(operation);
      if (requiresScope && scope != currentScope) {
        await _remove(stored.id);
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      return stored;
    } catch (_) {
      await _deleteQueuedAttachments(stagedAttachments);
      rethrow;
    }
  }

  Future<QueuedSyncOperation?> recordInitialFailure(
    int operationId,
    DioException error,
  ) async {
    final operation = await _store.get(operationId);
    if (operation == null) return null;

    final scope = currentScope;
    final operationScope = operation.payload['queue_scope']?.toString();
    if (requiresScope &&
        (scope == null || scope.isEmpty || operationScope != scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    _recordInitialFailure(operation, error, incrementAttempt: true);
    return _save(operation);
  }

  Future<void> queueIfWaitingForPredecessor(SyncQueueDraft draft) async {
    final scope = currentScope;
    final provided = draft.payload['queue_scope']?.toString();
    if (requiresScope &&
        (scope == null ||
            scope.isEmpty ||
            (provided != null && provided.isNotEmpty && provided != scope))) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    final operations =
        requiresScope ? await forCurrentOwner() : await _store.all();
    if (scope != currentScope) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    if (operations.isEmpty) return;
    final key = draft.payload['idempotency_key']?.toString();
    final pending = QueuedSyncOperation.fromDraft(draft, createdAt: _now());
    final group = syncQueueGroup(pending);
    var waiting = false;
    for (final earlier in operations) {
      final sameOperationKey =
          key != null &&
          key.trim().isNotEmpty &&
          earlier.moduleSlug == draft.moduleSlug &&
          earlier.operationType == draft.operationType &&
          earlier.method == draft.method &&
          earlier.payload['idempotency_key'] == key;
      if (sameOperationKey &&
          earlier.endpoint != draft.endpoint &&
          draft.payload[syncQueueDurableCommandField] == true &&
          _supportsReceiptCorrection(pending) &&
          _supportsReceiptCorrection(earlier)) {
        throw const ApiException(
          SyncQueueMessages.differentCommandForKey,
          statusCode: 409,
        );
      }
      if (sameOperationKey && earlier.endpoint == draft.endpoint) {
        if (draft.payload[syncQueueDurableCommandField] == true) {
          await _ensureSameCommand(earlier, pending);
          if (!_canStartPhoto(scope)) {
            throw const ApiException(SyncQueueMessages.permissionDenied);
          }
        }
        if (earlier.status == SyncOperationStatuses.permissionDenied) {
          throw const ApiException(
            SyncQueueMessages.permissionDenied,
            statusCode: 403,
          );
        }
        throw SyncQueuedException(
          queueId: earlier.id,
          requiresReview: earlier.status != SyncOperationStatuses.queued,
          message: earlier.lastBusinessError,
        );
      }
      waiting = waiting || syncGroupsShareOrder(syncQueueGroup(earlier), group);
    }
    if (!waiting) return;
    final operation = await enqueue(draft, waitingForPredecessor: true);
    throw SyncQueuedException(
      queueId: operation.id,
      message: SyncQueueMessages.waitingForPredecessor,
    );
  }

  Future<void> _ensureSameCommand(
    QueuedSyncOperation saved,
    QueuedSyncOperation pending,
  ) async {
    String intent(QueuedSyncOperation operation) => _attachmentIntent(
      operation.moduleSlug,
      operation.operationType,
      operation.method,
      operation.endpoint,
      operation.payload,
    );
    if (intent(saved) == intent(pending)) {
      try {
        if (pending.attachments.isEmpty && saved.attachments.isEmpty) return;
        if (await _sameAttachmentContents(saved, pending)) return;
      } on FileSystemException {
        throw const ApiException(SyncQueueMessages.attachmentUnavailable);
      }
    }
    throw const ApiException(
      SyncQueueMessages.differentCommandForKey,
      statusCode: 409,
    );
  }

  Future<bool> _sameAttachmentContents(
    QueuedSyncOperation saved,
    QueuedSyncOperation pending,
  ) async {
    final before = await _attachmentFingerprint(
      saved.attachments,
      saved: saved,
      includeFilenames: true,
    );
    final after = await _attachmentFingerprint(
      pending.attachments,
      saved: pending,
      includeFilenames: true,
    );
    return before == after;
  }

  Future<void> ensureOperationTurn(int operationId) async {
    final scope = currentScope;
    final operations =
        requiresScope ? await forCurrentOwner() : await _store.all();
    final operation =
        operations.where((item) => item.id == operationId).firstOrNull;
    if (scope != currentScope || operation == null) {
      throw const ApiException(
        SyncQueueMessages.permissionDenied,
        statusCode: 403,
      );
    }
    if (_waitsForPredecessor(operation, operations)) {
      if (operation.status == SyncOperationStatuses.queued &&
          operation.lastBusinessError == null) {
        operation.lastBusinessError = SyncQueueMessages.waitingForPredecessor;
        await _save(operation);
      }
      throw SyncQueuedException(
        queueId: operation.id,
        message: SyncQueueMessages.waitingForPredecessor,
      );
    }
  }

  Future<QueuedSyncOperation?> markOperationSending(int operationId) async {
    final operation = await _store.get(operationId);
    if (operation == null || operation.status != SyncOperationStatuses.queued) {
      return null;
    }

    final scope = currentScope;
    final operationScope = operation.payload['queue_scope']?.toString();
    if (requiresScope &&
        (scope == null || scope.isEmpty || operationScope != scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    await ensureOperationTurn(operationId);
    final current = await _store.get(operationId);
    if (scope != currentScope ||
        (requiresScope &&
            current != null &&
            current.payload['queue_scope'] != scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    if (current == null || current.status != SyncOperationStatuses.queued) {
      return null;
    }

    current
      ..status = SyncOperationStatuses.sending
      ..attemptCount = current.attemptCount + 1
      ..lastAttemptAt = _now()
      ..nextAttemptAt = null
      ..lastBusinessError = null;
    return _save(current);
  }

  Future<List<QueuedSyncOperation>> all() {
    return _store.all();
  }

  Future<QueuedSyncOperation?> get(int id) {
    return _store.get(id);
  }

  Future<void> delete(int id) {
    return _deleteOperation(id);
  }

  Future<bool> discardReviewedForCurrentOwner(int id) async {
    return discardForCurrentOwner(id);
  }

  Future<bool> discardForCurrentOwner(
    int id, {
    SiteRequestOutboxScope? siteRequestScope,
  }) async {
    final operation = await _store.get(id);
    if (operation == null) return false;

    final scope = currentScope;
    final operationScope = operation.payload['queue_scope']?.toString();
    if (requiresScope &&
        (scope == null || scope.isEmpty || operationScope != scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    if (siteRequestScope != null &&
        (!isSiteRequestCreation(operation) ||
            siteRequestScope.owner != scope ||
            siteRequestPositiveId(operation.payload['project_id']) !=
                siteRequestScope.projectId)) {
      return false;
    }
    if (operation.status != SyncOperationStatuses.conflict &&
        operation.status != SyncOperationStatuses.needsEdit &&
        operation.status != SyncOperationStatuses.permissionDenied &&
        operation.status != SyncOperationStatuses.attachmentRouteUnavailable) {
      return false;
    }
    if (requiresScope && scope != currentScope) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    await _deleteOperation(id);
    _rememberSiteRequestAttachment(operation, scope);
    return true;
  }

  Future<void> _deleteOperation(int id) async {
    final operation = await _store.get(id);
    await _remove(id);
    if (operation != null) {
      await _deleteQueuedAttachments(operation.attachments);
    }
  }

  Future<void> clearScope(String ownerIdentity) async {
    final processing = _processing;
    if (processing != null) {
      try {
        await processing;
      } catch (_) {}
    }
    final store = _store;
    if (store is SiteRequestReceiptStore) {
      await store.clearSiteRequestReceipts(ownerIdentity);
    }
    _siteRequestAttachmentHistory.removeWhere(
      (_, entry) => entry.scope == ownerIdentity,
    );
    _changes.add(++_changeVersion);
    for (final operation in await _store.all()) {
      if (operation.payload['queue_scope']?.toString() == ownerIdentity) {
        await _deleteOperation(operation.id);
      }
    }
  }

  Future<(SyncQueueDraft, List<SyncAttachmentRef>)> _stageDraftAttachments(
    SyncQueueDraft draft, {
    required String? ownerIdentity,
  }) async {
    final stageAttachment = _stageQueuedAttachment;
    if (stageAttachment == null ||
        ownerIdentity == null ||
        ownerIdentity.isEmpty ||
        draft.attachments.isEmpty) {
      return (draft, const <SyncAttachmentRef>[]);
    }

    final attachments = <SyncAttachmentRef>[];
    final staged = <SyncAttachmentRef>[];
    try {
      for (var index = 0; index < draft.attachments.length; index++) {
        final attachment = draft.attachments[index];
        if (attachment.encrypted) {
          attachments.add(attachment);
          continue;
        }
        final context = _newAttachmentContext(draft, index);
        final encrypted = SyncAttachmentRef(
          field: attachment.field,
          path: await stageAttachment(attachment, ownerIdentity, context),
          filename: attachment.filename ?? _fileName(attachment.path),
          encrypted: true,
          context: context,
        );
        attachments.add(encrypted);
        staged.add(encrypted);
      }
    } catch (_) {
      await _deleteQueuedAttachments(staged);
      rethrow;
    }

    return (
      SyncQueueDraft(
        moduleSlug: draft.moduleSlug,
        operationType: draft.operationType,
        method: draft.method,
        endpoint: draft.endpoint,
        payload: draft.payload,
        attachments: attachments,
        multipart: draft.multipart,
      ),
      staged,
    );
  }

  String _newAttachmentContext(SyncQueueDraft draft, int index) {
    final key = draft.payload['idempotency_key'];
    final entropy = Random.secure().nextInt(0x7fffffff);
    final stagingId = '${_now().microsecondsSinceEpoch}-$entropy';
    return 'sync-queue:${draft.moduleSlug}:${draft.operationType}:$key:$stagingId:$index';
  }

  Future<void> _deleteQueuedAttachments(
    Iterable<SyncAttachmentRef> attachments,
  ) async {
    final deleteAttachment = _deleteQueuedAttachment;
    if (deleteAttachment == null) return;
    for (final attachment in attachments) {
      if (!attachment.encrypted) continue;
      try {
        await deleteAttachment(attachment);
      } catch (_) {}
    }
  }

  Future<List<QueuedSyncOperation>> forCurrentOwner() async {
    final scope = currentScope;
    if (scope == null || scope.isEmpty) return const [];
    final operations = await _store.all();
    if (scope != currentScope) return const [];
    return operations
        .where((operation) => operation.payload['queue_scope'] == scope)
        .toList();
  }

  Future<List<SiteRequestCreationReceipt>> siteRequestCreationReceipts(
    SiteRequestOutboxScope scope,
  ) async {
    final store = _store;
    if (scope.owner != currentScope || store is! SiteRequestReceiptStore) {
      return const [];
    }
    final receipts = await store.siteRequestReceipts(scope, _now());
    return scope.owner == currentScope ? receipts : const [];
  }

  Future<void> update(QueuedSyncOperation operation) {
    return _save(operation);
  }

  Future<void> replaceDraftPayload(
    int id, {
    required Map<String, dynamic> payload,
    required List<SyncAttachmentRef> attachments,
  }) async {
    final operation = await _store.get(id);
    if (operation == null) {
      throw const FormatException('Queued operation was not found.');
    }
    final operationScope = operation.payload['queue_scope']?.toString();
    final replacementScope = payload['queue_scope']?.toString();
    final scope = currentScope;
    if (requiresScope &&
        (scope == null ||
            scope.isEmpty ||
            operationScope != scope ||
            (replacementScope != null && replacementScope != operationScope))) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    final draft = SyncQueueDraft(
      moduleSlug: operation.moduleSlug,
      operationType: operation.operationType,
      method: operation.method,
      endpoint: operation.endpoint,
      payload:
          operationScope == null
              ? payload
              : {...payload, 'queue_scope': operationScope},
      attachments: attachments,
    );
    final previousAttachments = operation.attachments;
    final (preparedDraft, stagedAttachments) = await _stageDraftAttachments(
      draft,
      ownerIdentity: operationScope,
    );
    try {
      if (requiresScope && scope != currentScope) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      operation
        ..payloadJson = preparedDraft.encodePayload()
        ..attachmentsJson = preparedDraft.encodeAttachments()
        ..localAttachments = preparedDraft.localAttachments
        ..status = SyncOperationStatuses.queued
        ..attemptCount = 0
        ..lastAttemptAt = null
        ..nextAttemptAt = null
        ..lastBusinessError = null;

      await _save(operation);
      if (requiresScope && scope != currentScope) {
        await _remove(operation.id);
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
    } catch (_) {
      await _deleteQueuedAttachments(stagedAttachments);
      rethrow;
    }

    final retainedPaths =
        preparedDraft.attachments.map((item) => item.path).toSet();
    await _deleteQueuedAttachments(
      previousAttachments.where((item) => !retainedPaths.contains(item.path)),
    );
  }

  bool _canStartPhoto(String? scope) =>
      scope == currentScope && _attachmentContextAvailable?.call() != false;

  Future<Response<dynamic>> sendCommandDraft(
    SyncQueueDraft draft, {
    String? expectedScope,
  }) async {
    final scope = expectedScope ?? currentScope;
    final draftScope = draft.payload['queue_scope'];
    if ((draftScope != null && draftScope != scope) || !_canStartPhoto(scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    final command = SyncQueueDraft(
      moduleSlug: draft.moduleSlug,
      operationType: draft.operationType,
      method: draft.method,
      endpoint: draft.endpoint,
      payload: {
        ...jsonDecode(draft.encodePayload()) as Map<String, dynamic>,
        if (scope != null) 'queue_scope': scope,
        syncQueueDurableCommandField: true,
      },
      attachments: List.of(draft.attachments),
      multipart: draft.multipart,
    );
    final pending = QueuedSyncOperation.fromDraft(command, createdAt: _now());
    if (!hasConfirmedSyncIdempotencyContract(pending)) {
      throw ArgumentError(
        'Для команды должен быть подтверждён повтор с тем же ключом.',
      );
    }
    if (command.attachments.any((file) => !file.encrypted) &&
        (scope == null || scope.isEmpty || _stageQueuedAttachment == null)) {
      throw const ApiException(SyncQueueMessages.attachmentUnavailable);
    }
    var processing = _processing;
    while (processing != null) {
      await processing;
      processing = _processing;
    }
    if (!_canStartPhoto(scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    final completion = Completer<SyncQueueProcessResult>();
    _processing = completion.future;
    _RetryOutcome? outcome;
    try {
      var operation = await _correctRejectedReceipt(pending, scope);
      if (operation == null) {
        await queueIfWaitingForPredecessor(command);
        if (!_canStartPhoto(scope)) {
          throw const ApiException(SyncQueueMessages.permissionDenied);
        }
        operation = await enqueue(command);
      }
      final operations =
          requiresScope ? await forCurrentOwner() : await _store.all();
      if (!_canStartPhoto(scope)) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      if (_waitsForPredecessor(operation, operations)) {
        operation.lastBusinessError = SyncQueueMessages.waitingForPredecessor;
        await _save(operation);
      } else if (_onlineVerified?.call() != false) {
        Response<dynamic>? accepted;
        DioException? failure;
        outcome = await _retryOperation(
          operation,
          verifiedScope: scope,
          onAccepted: (response) => accepted = response,
          onDioFailure: (error) => failure = error,
        );
        if (!_canStartPhoto(scope)) {
          throw const ApiException(SyncQueueMessages.permissionDenied);
        }
        if (accepted != null) return accepted!;
        final status = failure?.response?.statusCode;
        if (status != null &&
            status >= 400 &&
            status < 500 &&
            status != 401 &&
            operation.status !=
                SyncOperationStatuses.attachmentRouteUnavailable) {
          throw failure!;
        }
      }
      throw SyncQueuedException(
        queueId: operation.id,
        requiresReview: operation.status == SyncOperationStatuses.conflict,
        message: operation.lastBusinessError,
      );
    } finally {
      _processing = null;
      completion.complete(_singleOutcome(outcome));
    }
  }

  Future<QueuedSyncOperation?> _correctRejectedReceipt(
    QueuedSyncOperation pending,
    String? scope,
  ) async {
    final files = pending.attachments;
    if (_receiptValidationFailures.isEmpty ||
        scope == null ||
        !_supportsReceiptCorrection(pending) ||
        files.isEmpty ||
        files.any((file) => file.encrypted)) {
      return null;
    }

    final inputs = pending.payload;
    final operations = await forCurrentOwner();
    final saved =
        operations.where((operation) {
          return _receiptValidationFailures.contains(operation.id) &&
              operation.status == SyncOperationStatuses.needsEdit &&
              operation.attemptCount == 1 &&
              operation.moduleSlug == pending.moduleSlug &&
              operation.operationType == pending.operationType &&
              operation.method == pending.method &&
              operation.endpoint == pending.endpoint &&
              operation.payload['idempotency_key'] == inputs['idempotency_key'];
        }).firstOrNull;
    if (saved == null) return null;
    if (!_canStartPhoto(scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    final previous = saved.payload;
    if (previous['queue_scope'] != scope ||
        !_sameReceiptSubject(pending, previous, inputs) ||
        saved.attachments.length != files.length ||
        saved.attachments.any((file) => !file.encrypted) ||
        !await _sameAttachmentContents(saved, pending)) {
      throw const ApiException(
        SyncQueueMessages.differentCommandForKey,
        statusCode: 409,
      );
    }

    await ensureOperationTurn(saved.id);
    final current = await _store.get(saved.id);
    if (!_canStartPhoto(scope) ||
        current == null ||
        current.status != SyncOperationStatuses.needsEdit ||
        current.attemptCount != 1 ||
        current.payloadJson != saved.payloadJson ||
        current.attachmentsJson != saved.attachmentsJson) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    _receiptValidationFailures.remove(saved.id);
    current
      ..payloadJson = pending.payloadJson
      ..status = SyncOperationStatuses.queued
      ..attemptCount = 0
      ..lastAttemptAt = null
      ..nextAttemptAt = null
      ..lastBusinessError = null;
    return _save(current);
  }

  bool _supportsReceiptCorrection(QueuedSyncOperation operation) =>
      isWarehouseReceipt(operation) ||
      (const {
            ('warehouse', 'receive_project_delivery'),
            ('procurement', 'receive_materials'),
          }.contains((operation.moduleSlug, operation.operationType)) &&
          hasConfirmedSyncIdempotencyContract(operation));

  bool _sameReceiptSubject(
    QueuedSyncOperation operation,
    Map<String, dynamic> previous,
    Map<String, dynamic> current,
  ) {
    const identityFields = {
      'warehouse_id',
      'project_warehouse_id',
      'project_id',
      'material_id',
      'site_request_id',
      ...syncQueueOrderMetadataFields,
    };
    if (identityFields.any((field) => previous[field] != current[field])) {
      return false;
    }
    if (operation.operationType != 'receive_materials') return true;
    if (previous.containsKey('items') || current.containsKey('items')) {
      return false;
    }
    final itemField = RegExp(r'^items\[\d+\]\[item_id\]$');
    final itemFields = {
      ...previous.keys,
      ...current.keys,
    }.where(itemField.hasMatch);
    return itemFields.isNotEmpty &&
        itemFields.every(
          (field) =>
              previous[field] != null && previous[field] == current[field],
        );
  }

  Future<Response<dynamic>> sendAttachmentDraft(
    SyncQueueDraft draft, {
    String? expectedScope,
  }) async {
    final scope = expectedScope ?? currentScope;
    final draftScope = draft.payload['queue_scope'];
    if (draftScope != null && draftScope != scope) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    var processing = _processing;
    while (processing != null) {
      await processing;
      processing = _processing;
    }
    if (!_canStartPhoto(scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    final completion = Completer<SyncQueueProcessResult>();
    _processing = completion.future;
    _RetryOutcome? outcome;
    var staged = const <SyncAttachmentRef>[];
    var persisted = false;
    try {
      final key = draft.payload['idempotency_key'];
      final pending =
          requiresScope ? await forCurrentOwner() : await _store.all();
      if (!_canStartPhoto(scope)) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      final intent = _attachmentIntent(
        draft.moduleSlug,
        draft.operationType,
        draft.method,
        draft.endpoint,
        draft.payload,
      );
      final (prepared, files) = await _stageFingerprintedPhoto(
        draft,
        scope,
        newUpload: true,
      );
      staged = files;
      final fingerprint =
          prepared.payload[attachmentFingerprintField] as String;
      for (final candidate in pending) {
        var same = key != null && candidate.payload['idempotency_key'] == key;
        if (!same &&
            isFieldAttachment(candidate) &&
            intent ==
                _attachmentIntent(
                  candidate.moduleSlug,
                  candidate.operationType,
                  candidate.method,
                  candidate.endpoint,
                  candidate.payload,
                )) {
          final recorded = candidate.payload[attachmentFingerprintField];
          if (recorded is String && recorded.startsWith('staged:')) {
            same = recorded == fingerprint;
          } else {
            try {
              final content = await _attachmentFingerprint(
                candidate.attachments,
                saved: candidate,
                includeFilenames: warehousePhotoTarget(candidate) != null,
              );
              same = 'staged:$content' == fingerprint;
            } on FileSystemException {
              same = true;
            } on FormatException {
              same = true;
            }
          }
        }
        if (!same) continue;
        throw SyncQueuedException(
          queueId: candidate.id,
          requiresReview: candidate.status == SyncOperationStatuses.conflict,
          message: candidate.lastBusinessError,
        );
      }
      if (!_canStartPhoto(scope)) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      final operation = await enqueue(prepared);
      persisted = true;
      final operations =
          requiresScope ? await forCurrentOwner() : await _store.all();
      if (!_canStartPhoto(scope)) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      if (_waitsForPredecessor(operation, operations)) {
        operation.lastBusinessError = SyncQueueMessages.waitingForPredecessor;
        await _save(operation);
      } else if (_onlineVerified?.call() != false) {
        Response<dynamic>? accepted;
        outcome = await _retryOperation(
          operation,
          verifiedScope: scope,
          onAccepted: (response) => accepted = response,
        );
        if (accepted != null) return accepted!;
      }

      if (!_canStartPhoto(scope)) {
        throw const ApiException(SyncQueueMessages.permissionDenied);
      }
      throw SyncQueuedException(
        queueId: operation.id,
        requiresReview: operation.status == SyncOperationStatuses.conflict,
        message: operation.lastBusinessError,
      );
    } finally {
      if (!persisted) await _deleteQueuedAttachments(staged);
      _processing = null;
      completion.complete(_singleOutcome(outcome));
    }
  }

  Future<(SyncQueueDraft, List<SyncAttachmentRef>)> _stageFingerprintedPhoto(
    SyncQueueDraft draft,
    String? scope, {
    bool newUpload = false,
  }) async {
    final (prepared, staged) = await _stageDraftAttachments(
      draft,
      ownerIdentity: scope,
    );
    try {
      final ownerDraft = SyncQueueDraft(
        moduleSlug: prepared.moduleSlug,
        operationType: prepared.operationType,
        method: prepared.method,
        endpoint: prepared.endpoint,
        payload: {...prepared.payload, if (scope != null) 'queue_scope': scope},
        attachments: prepared.attachments,
      );
      final stagedOperation = QueuedSyncOperation.fromDraft(
        ownerDraft,
        createdAt: _now(),
      );
      if (newUpload &&
          warehousePhotoTarget(stagedOperation)?.requiresCapability == true &&
          (!hasWarehousePhotoKey(stagedOperation) ||
              scope == null ||
              scope.isEmpty ||
              ownerDraft.attachments.any((file) => !file.encrypted))) {
        throw const ApiException(SyncQueueMessages.attachmentUnavailable);
      }
      final fingerprint = await _attachmentFingerprint(
        ownerDraft.attachments,
        saved: stagedOperation,
        includeFilenames: warehousePhotoTarget(stagedOperation) != null,
      );
      final payload = {
        ...ownerDraft.payload,
        attachmentFingerprintField: 'staged:$fingerprint',
      };
      if (newUpload) {
        payload.remove(queuedAttachmentReplayField);
        if (_standaloneAttachmentReplayEnabled &&
            matchesStandaloneAttachmentEndpoint(stagedOperation)) {
          payload[queuedAttachmentReplayField] =
              standaloneAttachmentReplayContract;
        }
      }
      return (
        SyncQueueDraft(
          moduleSlug: ownerDraft.moduleSlug,
          operationType: ownerDraft.operationType,
          method: ownerDraft.method,
          endpoint: ownerDraft.endpoint,
          payload: payload,
          attachments: ownerDraft.attachments,
        ),
        staged,
      );
    } catch (_) {
      await _deleteQueuedAttachments(staged);
      rethrow;
    }
  }

  Future<void> replacePhotoForCurrentOwner(
    int id,
    String scope,
    String path,
  ) async {
    final operation = await _store.get(id);
    if (operation == null ||
        operation.payload['queue_scope'] != scope ||
        scope != currentScope ||
        !_canStartPhoto(scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    if (operation.status != SyncOperationStatuses.needsEdit ||
        !isStandaloneAttachmentUpload(operation) ||
        operation.attachments.length != 1) {
      throw const ApiException(SyncQueueMessages.unknownOutcome);
    }
    final replacement = SyncAttachmentRef(
      field: operation.attachments.single.field,
      path: path,
      filename: _fileName(path),
    );
    final (prepared, staged) = await _stageFingerprintedPhoto(
      SyncQueueDraft(
        moduleSlug: operation.moduleSlug,
        operationType: operation.operationType,
        method: operation.method,
        endpoint: operation.endpoint,
        payload: operation.payload,
        attachments: [replacement],
      ),
      scope,
    );
    try {
      await replaceDraftPayload(
        id,
        payload: prepared.payload,
        attachments: prepared.attachments,
      );
    } catch (_) {
      await _deleteQueuedAttachments(staged);
      rethrow;
    }
  }

  Future<int?> pendingPhotoId(String owner) async {
    await _processing;
    for (final operation in await _store.all()) {
      if (operation.payload['queue_scope'] == owner &&
          isFieldAttachment(operation)) {
        return operation.id;
      }
    }
    return null;
  }

  String _attachmentIntent(
    String module,
    String type,
    String method,
    String endpoint,
    Map<String, dynamic> payload,
  ) => jsonEncode([
    module,
    type,
    method,
    endpoint,
    _canonicalAttachmentData(
      Map<String, dynamic>.of(payload)
        ..remove('idempotency_key')
        ..remove('queue_scope')
        ..remove('queue_journal_id')
        ..remove(syncQueueDurableCommandField)
        ..removeWhere((key, _) => syncQueueOrderMetadataFields.contains(key))
        ..remove(attachmentFingerprintField)
        ..remove(queuedAttachmentReplayField)
        ..remove(queuedWarehouseMovementPhotoReplayField)
        ..remove(queuedWarehouseBalancePhotoReplayField)
        ..remove(queuedAttachmentVersionField),
    ),
  ]);

  Object? _canonicalAttachmentData(Object? value) {
    if (value is Map<String, dynamic>) {
      final keys = value.keys.toList()..sort();
      return {
        for (final key in keys) key: _canonicalAttachmentData(value[key]),
      };
    }
    if (value is List) return value.map(_canonicalAttachmentData).toList();
    return value;
  }

  Future<String> _attachmentFingerprint(
    List<SyncAttachmentRef> attachments, {
    QueuedSyncOperation? saved,
    bool includeFilenames = false,
  }) async {
    final hashes = <String>[];
    final temporary = <String>[];
    try {
      for (final attachment in attachments) {
        final file =
            attachment.encrypted && saved != null
                ? await _materializeQueuedAttachment(
                  attachment,
                  saved,
                  temporary,
                )
                : attachment.path;
        final digest = await sha256.bind(File(file).openRead()).first;
        hashes.add(digest.toString());
      }
      return _fingerprintForHashes(
        attachments,
        hashes,
        includeFilenames: includeFilenames,
      );
    } finally {
      await _removeTemporaryAttachments(temporary);
    }
  }

  String _fingerprintForHashes(
    List<SyncAttachmentRef> attachments,
    List<String> hashes, {
    required bool includeFilenames,
  }) =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode([
                for (var index = 0; index < attachments.length; index++)
                  [
                    attachments[index].field,
                    if (includeFilenames)
                      attachments[index].filename ??
                          _fileName(attachments[index].path),
                    hashes[index],
                  ],
              ]),
            ),
          )
          .toString();

  Future<void> _removeTemporaryAttachments(Iterable<String> paths) async {
    for (final path in paths) {
      try {
        await _deleteMaterializedAttachment?.call(path);
      } catch (_) {}
    }
  }

  bool _waitsForPredecessor(
    QueuedSyncOperation operation,
    List<QueuedSyncOperation> operations,
  ) {
    final index = operations.indexWhere((item) => item.id == operation.id);
    if (index < 0) return true;
    final group = syncQueueGroup(operation);
    return operations
        .take(index)
        .any(
          (predecessor) =>
              syncGroupsShareOrder(syncQueueGroup(predecessor), group),
        );
  }

  SyncQueueProcessResult _singleOutcome(_RetryOutcome? outcome) =>
      SyncQueueProcessResult(
        successCount: outcome == _RetryOutcome.success ? 1 : 0,
        retryCount: outcome == _RetryOutcome.retry ? 1 : 0,
        blockedCount: outcome == _RetryOutcome.blocked ? 1 : 0,
      );

  Future<SyncQueueProcessResult> retryDueOperations() {
    return _startProcessing(ignoreBackoff: false);
  }

  Future<SyncQueueProcessResult> retryQueuedOperations() {
    return _startProcessing(ignoreBackoff: true);
  }

  Future<SyncQueueProcessResult> retrySelectedQueuedOperation(
    int id, {
    bool Function()? canRetry,
  }) => _retrySelectedOperation(id, const {
    SyncOperationStatuses.queued,
    SyncOperationStatuses.attachmentRouteUnavailable,
  }, canRetry: canRetry);

  Future<SyncQueueProcessResult> retryPermissionDenied(
    int id, {
    bool Function()? canRetry,
  }) => _retrySelectedOperation(id, const {
    SyncOperationStatuses.permissionDenied,
  }, canRetry: canRetry);

  Future<SyncQueueProcessResult> _retrySelectedOperation(
    int id,
    Set<String> expectedStatuses, {
    required bool Function()? canRetry,
  }) async {
    final scope = currentScope;
    bool isCurrent() => scope == currentScope && canRetry?.call() != false;

    if (!isCurrent()) return _singleOutcome(null);
    var processing = _processing;
    while (processing != null) {
      await processing;
      if (!isCurrent()) return _singleOutcome(null);
      processing = _processing;
    }
    return _processing = _verifyAndRetrySelectedOperation(
      id,
      expectedStatuses,
      scope: scope,
      isCurrent: isCurrent,
    ).whenComplete(() {
      _processing = null;
    });
  }

  Future<SyncQueueProcessResult> _verifyAndRetrySelectedOperation(
    int id,
    Set<String> expectedStatuses, {
    required String? scope,
    required bool Function() isCurrent,
  }) async {
    if (!isCurrent() ||
        (_verifyOnline == null && _onlineVerified?.call() == false) ||
        (requiresScope && scope == null)) {
      return _singleOutcome(null);
    }
    final verifyOnline = _verifyOnline;
    if (verifyOnline != null && !await verifyOnline()) {
      return _singleOutcome(null);
    }
    if (!isCurrent() || _onlineVerified?.call() == false) {
      return _singleOutcome(null);
    }

    final operation = await _store.get(id);
    if (!isCurrent() ||
        operation == null ||
        !expectedStatuses.contains(operation.status)) {
      return _singleOutcome(null);
    }
    final operationScope = operation.payload['queue_scope']?.toString();
    if (requiresScope &&
        (scope == null || scope.isEmpty || operationScope != scope)) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }

    final operations =
        requiresScope ? await forCurrentOwner() : await _store.all();
    if (!isCurrent()) return _singleOutcome(null);
    if (_waitsForPredecessor(operation, operations)) {
      return _singleOutcome(_RetryOutcome.blocked);
    }

    final outcome = await _retryOperation(
      operation,
      verifiedScope: scope,
      canRetry: isCurrent,
    );
    return _singleOutcome(outcome);
  }

  Future<SyncQueueProcessResult> _startProcessing({
    required bool ignoreBackoff,
  }) {
    return _processing ??= _verifyAndProcess(
      ignoreBackoff: ignoreBackoff,
    ).whenComplete(() {
      _processing = null;
    });
  }

  Future<SyncQueueProcessResult> _verifyAndProcess({
    required bool ignoreBackoff,
  }) async {
    final initialScope = currentScope;
    if ((_verifyOnline == null && _onlineVerified?.call() == false) ||
        (requiresScope && initialScope == null && _verifyOnline != null)) {
      return const SyncQueueProcessResult(
        successCount: 0,
        retryCount: 0,
        blockedCount: 0,
      );
    }
    final verifyOnline = _verifyOnline;
    if (verifyOnline != null && !await verifyOnline()) {
      return const SyncQueueProcessResult(
        successCount: 0,
        retryCount: 0,
        blockedCount: 0,
      );
    }
    if (initialScope != currentScope || _onlineVerified?.call() == false) {
      return const SyncQueueProcessResult(
        successCount: 0,
        retryCount: 0,
        blockedCount: 0,
      );
    }
    return _processDueOperations(ignoreBackoff: ignoreBackoff);
  }

  Future<SyncQueueProcessResult> _processDueOperations({
    required bool ignoreBackoff,
  }) async {
    final now = _now();
    final verifiedScope = currentScope;
    final operations = await _store.all();
    var successCount = 0;
    var retryCount = 0;
    var blockedCount = 0;
    final blockedGroups = <SyncQueueGroup>[];

    for (final operation in operations) {
      if (requiresScope && verifiedScope != currentScope) break;
      final operationScope = operation.payload['queue_scope']?.toString();
      if (requiresScope &&
          (operationScope == null ||
              operationScope.isEmpty ||
              operationScope != verifiedScope)) {
        if (operationScope == null || operationScope.isEmpty) {
          operation
            ..status = SyncOperationStatuses.permissionDenied
            ..lastBusinessError = SyncQueueMessages.permissionDenied;
          await _save(operation);
        }
        blockedCount++;
        continue;
      }
      final group = syncQueueGroup(operation);
      if (blockedGroups.any(
        (blocked) => syncGroupsShareOrder(blocked, group),
      )) {
        blockedGroups.add(group);
        continue;
      }

      final outcome = await _retryIfDue(
        operation,
        now: now,
        ignoreBackoff: ignoreBackoff,
        verifiedScope: verifiedScope,
      );
      switch (outcome) {
        case _RetryOutcome.success:
          successCount++;
          continue;
        case _RetryOutcome.retry:
          retryCount++;
        case _RetryOutcome.blocked:
          blockedCount++;
      }

      blockedGroups.add(group);
    }

    return SyncQueueProcessResult(
      successCount: successCount,
      retryCount: retryCount,
      blockedCount: blockedCount,
    );
  }

  Future<_RetryOutcome> _retryIfDue(
    QueuedSyncOperation operation, {
    required DateTime now,
    required bool ignoreBackoff,
    required String? verifiedScope,
  }) async {
    if (!canAutomaticallyRetrySyncOperation(operation)) {
      if (operation.status == SyncOperationStatuses.sending) {
        operation
          ..status = SyncOperationStatuses.conflict
          ..lastBusinessError = SyncQueueMessages.unknownOutcome;
        await _save(operation);
      }
      return _RetryOutcome.blocked;
    }
    if ((!ignoreBackoff || operation.status != SyncOperationStatuses.queued) &&
        (operation.nextAttemptAt?.isAfter(now) ?? false)) {
      return _RetryOutcome.retry;
    }
    return _retryOperation(operation, verifiedScope: verifiedScope);
  }

  Future<_RetryOutcome> _retryOperation(
    QueuedSyncOperation operation, {
    required String? verifiedScope,
    void Function(Response<dynamic>)? onAccepted,
    void Function(DioException)? onDioFailure,
    bool Function()? canRetry,
  }) async {
    if (canRetry?.call() == false) return _RetryOutcome.blocked;
    final photo = isFieldAttachment(operation);
    final durable = operation.payload[syncQueueDurableCommandField] == true;
    final receipt = isWarehouseReceipt(operation);
    final receiptWithPhotos = hasWarehouseReceiptPhotos(operation);
    final scopedDispatch = photo || durable;
    if (scopedDispatch && !_canStartPhoto(verifiedScope)) {
      return _RetryOutcome.blocked;
    }
    final operationScope = operation.payload['queue_scope']?.toString();
    if (requiresScope && verifiedScope != currentScope) {
      operation
        ..status = SyncOperationStatuses.permissionDenied
        ..lastBusinessError = SyncQueueMessages.permissionDenied;
      await _save(operation);
      return _RetryOutcome.blocked;
    }
    if ((requiresScope &&
            (operationScope == null ||
                operationScope.isEmpty ||
                operationScope != currentScope)) ||
        (operationScope != null &&
            operationScope.isNotEmpty &&
            operationScope != currentScope)) {
      operation
        ..status = SyncOperationStatuses.permissionDenied
        ..lastBusinessError = SyncQueueMessages.permissionDenied;
      await _save(operation);
      return _RetryOutcome.blocked;
    }
    final siteRequest = isSiteRequestCreation(operation);
    if (siteRequest && !hasConfirmedSyncIdempotencyContract(operation)) {
      operation
        ..status = SyncOperationStatuses.conflict
        ..nextAttemptAt = null
        ..lastBusinessError = SyncQueueMessages.siteRequestNotConfirmed;
      await _save(operation);
      return _RetryOutcome.blocked;
    }
    if (receiptWithPhotos) {
      if (!durable && operation.attemptCount > 0) {
        return _markAttachmentForReview(operation);
      }
      if (!hasWarehouseReceiptReplayKey(operation) ||
          operation.attachments.any((file) => !file.encrypted)) {
        operation
          ..status = SyncOperationStatuses.needsEdit
          ..nextAttemptAt = null
          ..lastBusinessError = SyncQueueMessages.attachmentUnavailable;
        await _save(operation);
        return _RetryOutcome.blocked;
      }
      if (!durable) {
        operation.payloadJson = jsonEncode({
          ...operation.payload,
          syncQueueDurableCommandField: true,
        });
      }
    }
    final attachmentReplay = hasStandaloneAttachmentReplay(operation);
    final warehouseTarget = warehousePhotoTarget(operation);
    final warehousePhoto = warehouseTarget != null;
    if (!attachmentReplay &&
        ((warehouseTarget == null &&
                !receiptWithPhotos &&
                operation.status ==
                    SyncOperationStatuses.attachmentRouteUnavailable) ||
            operation.payload.containsKey(queuedAttachmentReplayField))) {
      operation
        ..status = SyncOperationStatuses.conflict
        ..nextAttemptAt = null
        ..lastBusinessError = SyncQueueMessages.unknownOutcome;
      await _save(operation);
      return _RetryOutcome.blocked;
    }
    if (warehouseTarget != null) {
      final outcome = await _prepareWarehousePhoto(
        operation,
        warehouseTarget,
        verifiedScope,
        canRetry,
      );
      if (outcome != null) return outcome;
      if (!_canStartPhoto(verifiedScope) || canRetry?.call() == false) {
        return _RetryOutcome.blocked;
      }
    }
    final warehousePhotoReplayRoute =
        warehouseTarget != null &&
        operation.payload[warehouseTarget.replayField] ==
            warehousePhotoCapability;
    final previousAttempt = (
      status: operation.status,
      count: operation.attemptCount,
      at: operation.lastAttemptAt,
      error: operation.lastBusinessError,
    );
    operation
      ..status = SyncOperationStatuses.sending
      ..attemptCount = operation.attemptCount + 1
      ..lastAttemptAt = _now()
      ..lastBusinessError = null;
    await _save(operation);

    final temporaryAttachments = <String>[];
    try {
      var journalCreate =
          operation.moduleSlug == 'construction_journal' &&
          RegExp(
            r'^/construction-journals/\d+/entries$',
          ).hasMatch(operation.endpoint);
      final knownId = int.tryParse(
        operation.payload['created_entry_id']?.toString() ?? '',
      );
      if (journalCreate &&
          knownId != null &&
          operation.payload['submit_intent'] == true) {
        await _advanceJournalToSubmit(operation, knownId);
        journalCreate = false;
      }
      final idempotencyKey = operation.payload['idempotency_key']?.toString();
      final sentAttachmentHashes = <String>[];
      final requestData = await _requestData(
        operation,
        temporaryAttachments,
        onAttachmentHash:
            warehousePhoto ||
                    receipt ||
                    (photo && operation.moduleSlug == 'quality_control')
                ? sentAttachmentHashes.add
                : null,
      );
      final stagedFingerprint = operation.payload[attachmentFingerprintField];
      if (warehousePhoto && stagedFingerprint is String) {
        final fingerprint = _fingerprintForHashes(
          operation.attachments,
          sentAttachmentHashes,
          includeFilenames: true,
        );
        if (stagedFingerprint != 'staged:$fingerprint') {
          return await _markAttachmentForReview(operation);
        }
      }
      if (canRetry?.call() == false) {
        operation
          ..status = previousAttempt.status
          ..attemptCount = previousAttempt.count
          ..lastAttemptAt = previousAttempt.at
          ..lastBusinessError = previousAttempt.error;
        await _save(operation);
        return _RetryOutcome.blocked;
      }
      if (requiresScope && verifiedScope != currentScope) {
        operation
          ..status = SyncOperationStatuses.queued
          ..lastBusinessError = SyncQueueMessages.permissionDenied;
        await _save(operation);
        return _RetryOutcome.blocked;
      }
      if (scopedDispatch && !_canStartPhoto(verifiedScope)) {
        operation.status = SyncOperationStatuses.queued;
        await _save(operation);
        return _RetryOutcome.blocked;
      }
      final response = await _dio.request<dynamic>(
        attachmentReplay || warehousePhotoReplayRoute || receiptWithPhotos
            ? '${operation.endpoint}/idempotent'
            : operation.endpoint,
        data: requestData,
        options: Options(
          method: operation.method,
          followRedirects: scopedDispatch || siteRequest ? false : null,
          extra:
              verifiedScope == null
                  ? null
                  : {
                    if (photo && !durable) attachmentScopeExtra: verifiedScope,
                    if (siteRequest)
                      siteRequestCreationScopeExtra: verifiedScope,
                    if (durable) durableCommandScopeExtra: verifiedScope,
                  },
          headers: {
            if (idempotencyKey != null && idempotencyKey.isNotEmpty)
              'Idempotency-Key': idempotencyKey,
          },
        ),
      );
      if ((requiresScope && verifiedScope != currentScope) ||
          ((warehousePhoto || durable) && !_canStartPhoto(verifiedScope))) {
        final ambiguousUpload =
            warehousePhoto || isStandaloneAttachmentUpload(operation);
        operation
          ..status =
              ambiguousUpload
                  ? SyncOperationStatuses.conflict
                  : SyncOperationStatuses.queued
          ..lastBusinessError =
              ambiguousUpload
                  ? SyncQueueMessages.unknownOutcome
                  : SyncQueueMessages.permissionDenied;
        await _save(operation);
        return _RetryOutcome.blocked;
      }
      final missingProof =
          receipt && (photo || durable)
              ? !confirmsWarehouseReceipt(
                operation,
                response.statusCode,
                response.data,
                sentAttachmentHashes,
              )
              : photo &&
                  !confirmsFieldAttachment(
                    operation,
                    response.statusCode,
                    response.data,
                    sentAttachmentHash: sentAttachmentHashes.singleOrNull,
                    sentAttachmentHashes: sentAttachmentHashes,
                  );
      final body = response.data;
      if (missingProof ||
          (durable && body is Map && body['success'] == false)) {
        operation
          ..status = SyncOperationStatuses.conflict
          ..lastBusinessError = SyncQueueMessages.unknownOutcome;
        await _save(operation);
        return _RetryOutcome.blocked;
      }
      if (journalCreate && operation.payload['submit_intent'] == true) {
        final raw = response.data;
        final data = raw is Map && raw['data'] is Map ? raw['data'] : raw;
        final id =
            data is Map ? int.tryParse(data['id']?.toString() ?? '') : null;
        final status = data is Map ? data['status']?.toString() : null;
        if (id == null ||
            id <= 0 ||
            !['draft', 'submitted', 'approved', 'rejected'].contains(status)) {
          throw const FormatException(
            'Не удалось подтвердить состояние созданной записи.',
          );
        }
        if (status == 'draft') {
          await _advanceJournalToSubmit(operation, id);
          return _retryOperation(operation, verifiedScope: verifiedScope);
        }
      }
      if (photo && operation.operationType == 'upload_site_request_file') {
        final file = MobileApiResponse.dataMap(response.data);
        final fileId = int.tryParse(file['id'].toString());
        if (fileId != null && fileId > 0) {
          _rememberSiteRequestAttachment(
            operation,
            verifiedScope,
            fileId: fileId,
            name: file['name']?.toString(),
          );
        }
      }
      if (siteRequest && !await _confirmSiteRequest(operation, response)) {
        return _RetryOutcome.blocked;
      }
      if (!siteRequest) await _remove(operation.id);
      await _deleteQueuedAttachments(operation.attachments);
      onAccepted?.call(response);
      return _RetryOutcome.success;
    } on DioException catch (error) {
      onDioFailure?.call(error);
      final statusCode = error.response?.statusCode;
      if (photo &&
          !durable &&
          (statusCode == 401 || error.type == DioExceptionType.cancel)) {
        return await _markAttachmentForReview(operation);
      }
      if (warehousePhotoReplayRoute &&
          (statusCode == 404 || statusCode == 405)) {
        if (warehouseTarget.requiresCapability) {
          return await _markAttachmentRouteUnavailable(operation);
        }
        return await _markAttachmentForReview(operation);
      }
      if (warehousePhoto &&
          !hasWarehousePhotoReplay(operation) &&
          (error.type == DioExceptionType.cancel ||
              _isNetworkError(error) ||
              _isServerError(statusCode))) {
        return await _markAttachmentForReview(operation);
      }
      if (attachmentReplay && (statusCode == 404 || statusCode == 405)) {
        return await _markAttachmentRouteUnavailable(operation);
      }
      if (receiptWithPhotos && (statusCode == 404 || statusCode == 405)) {
        return await _markAttachmentRouteUnavailable(operation);
      }
      if ((scopedDispatch || siteRequest) &&
          (error.type == DioExceptionType.cancel || statusCode == 401)) {
        operation
          ..status = SyncOperationStatuses.queued
          ..lastBusinessError = SyncQueueMessages.permissionDenied
          ..nextAttemptAt = _now().add(_backoff(operation.attemptCount));
        await _save(operation);
        return _RetryOutcome.retry;
      }
      if ((statusCode == 403 || statusCode == 422) &&
          operation.moduleSlug == 'construction_journal' &&
          isSyncJournalSubmitEndpoint(operation.endpoint) &&
          await _submitWasAlreadyApplied(operation.endpoint)) {
        await _deleteOperation(operation.id);
        return _RetryOutcome.success;
      }
      if (statusCode == 422 &&
          durable &&
          onDioFailure != null &&
          previousAttempt.count == 0 &&
          operation.attachments.isEmpty) {
        await _remove(operation.id);
        return _RetryOutcome.blocked;
      }
      await _recordRetryFailure(operation, error);
      if (_supportsReceiptCorrection(operation) &&
          durable &&
          onDioFailure != null &&
          previousAttempt.count == 0 &&
          operation.attachments.isNotEmpty &&
          verifiedScope != null &&
          _canStartPhoto(verifiedScope) &&
          _isReceiptValidationRejection(error)) {
        _receiptValidationFailures.add(operation.id);
      }

      if (operation.status == SyncOperationStatuses.queued) {
        return _RetryOutcome.retry;
      }

      return _RetryOutcome.blocked;
    } on FormatException catch (error) {
      if (warehousePhoto && previousAttempt.count > 0) {
        return await _markAttachmentForReview(operation);
      }
      operation
        ..status = SyncOperationStatuses.needsEdit
        ..lastBusinessError = error.message;
      await _save(operation);
      return _RetryOutcome.blocked;
    } on FileSystemException {
      if (warehousePhoto && previousAttempt.count > 0) {
        return await _markAttachmentForReview(operation);
      }
      operation
        ..status = SyncOperationStatuses.needsEdit
        ..lastBusinessError = SyncQueueMessages.attachmentUnavailable;
      await _save(operation);
      return _RetryOutcome.blocked;
    } finally {
      await _removeTemporaryAttachments(temporaryAttachments);
    }
  }

  Future<_RetryOutcome?> _prepareWarehousePhoto(
    QueuedSyncOperation operation,
    WarehousePhotoTarget target,
    String? scope,
    bool Function()? canRetry,
  ) async {
    final previouslySent =
        operation.attemptCount > 0 ||
        operation.status == SyncOperationStatuses.sending;
    if (previouslySent && !hasWarehousePhotoReplay(operation)) {
      return _markAttachmentForReview(operation);
    }
    if (!hasWarehousePhotoKey(operation)) {
      return target.requiresCapability
          ? await _markAttachmentForReview(operation)
          : null;
    }

    try {
      final response = await _dio.get<dynamic>(
        operation.endpoint,
        options: Options(
          followRedirects: false,
          headers: {'Cache-Control': 'no-cache'},
          extra: {if (scope != null) attachmentScopeExtra: scope},
        ),
      );
      if (!_canStartPhoto(scope) || canRetry?.call() == false) {
        return _RetryOutcome.blocked;
      }
      final data = response.data;
      if (response.statusCode != 200 ||
          data is! Map ||
          data['success'] != true ||
          data['data'] is! List) {
        if (previouslySent) return _markAttachmentForReview(operation);
        return _deferWarehousePhotoProbe(
          operation,
          SyncQueueMessages.serverFailure,
        );
      }
      if (response.headers[target.capabilityHeader]?.singleOrNull ==
          warehousePhotoCapability) {
        operation.payloadJson = jsonEncode({
          ...operation.payload,
          target.replayField: warehousePhotoCapability,
        });
        if (target.requiresCapability && !hasWarehousePhotoReplay(operation)) {
          return _markAttachmentForReview(operation);
        }
      } else if (target.requiresCapability) {
        return _markAttachmentRouteUnavailable(operation);
      } else if (previouslySent) {
        return _markAttachmentForReview(operation);
      }
      return null;
    } on DioException catch (error) {
      if (!_canStartPhoto(scope) || canRetry?.call() == false) {
        return _RetryOutcome.blocked;
      }
      final statusCode = error.response?.statusCode;
      if (target.requiresCapability &&
          (statusCode == 404 || statusCode == 405)) {
        return _markAttachmentRouteUnavailable(operation);
      }
      if (_isNetworkError(error) ||
          _isServerError(statusCode) ||
          statusCode == 401 ||
          error.type == DioExceptionType.cancel) {
        return _deferWarehousePhotoProbe(
          operation,
          _isServerError(statusCode)
              ? SyncQueueMessages.serverFailure
              : SyncQueueMessages.queuedForNetwork,
        );
      }
      if (previouslySent && statusCode != 403) {
        return _markAttachmentForReview(operation);
      }
      await _recordRetryFailure(operation, error);
      return _RetryOutcome.blocked;
    }
  }

  Future<_RetryOutcome> _deferWarehousePhotoProbe(
    QueuedSyncOperation operation,
    String message,
  ) async {
    operation
      ..status = SyncOperationStatuses.queued
      ..nextAttemptAt = _now().add(_backoff(operation.attemptCount))
      ..lastBusinessError = message;
    await _save(operation);
    return _RetryOutcome.retry;
  }

  Future<_RetryOutcome> _markAttachmentForReview(
    QueuedSyncOperation operation,
  ) async {
    operation
      ..status = SyncOperationStatuses.conflict
      ..nextAttemptAt = null
      ..lastBusinessError = SyncQueueMessages.unknownOutcome;
    await _save(operation);
    return _RetryOutcome.blocked;
  }

  Future<_RetryOutcome> _markAttachmentRouteUnavailable(
    QueuedSyncOperation operation,
  ) async {
    operation
      ..status = SyncOperationStatuses.attachmentRouteUnavailable
      ..nextAttemptAt = null
      ..lastBusinessError = SyncQueueMessages.attachmentRouteUnavailable;
    await _save(operation);
    return _RetryOutcome.blocked;
  }

  Future<bool> _confirmSiteRequest(
    QueuedSyncOperation operation,
    Response<dynamic> response,
  ) async {
    final projectId = siteRequestPositiveId(operation.payload['project_id']);
    final store = _store;
    final scope = siteRequestOutboxScope(currentScope, projectId);
    final request = confirmedSiteRequestCreation(
      response.statusCode,
      response.data,
      expectedProjectId: projectId,
      expectedScope: scope,
    );
    if (request == null ||
        (store is SiteRequestReceiptStore &&
            (scope == null ||
                scope.owner != operation.payload['queue_scope']))) {
      operation
        ..status = SyncOperationStatuses.conflict
        ..nextAttemptAt = null
        ..lastBusinessError = SyncQueueMessages.siteRequestNotConfirmed;
      await _save(operation);
      return false;
    }

    if (store is SiteRequestReceiptStore && scope != null) {
      await store.acknowledgeSiteRequest(
        scope,
        SiteRequestCreationReceipt(
          operationId: operation.id,
          serverId: request.id,
          createdAt: _now(),
          serverStatus: request.status,
        ),
      );
      _changes.add(++_changeVersion);
    } else {
      await _remove(operation.id);
    }
    return true;
  }

  Future<void> _advanceJournalToSubmit(
    QueuedSyncOperation operation,
    int entryId,
  ) async {
    final payload = Map<String, dynamic>.from(operation.payload);
    final createKey =
        payload['create_idempotency_key'] ?? payload['idempotency_key'];
    operation
      ..operationType = 'submit_entry'
      ..endpoint = '/journal-entries/$entryId/submit'
      ..method = 'POST'
      ..payloadJson = jsonEncode({
        ...payload,
        'stage': 'submit',
        'created_entry_id': entryId,
        'entry_id': entryId,
        'create_idempotency_key': createKey,
        'idempotency_key': '$createKey:submit',
      });
    await _save(operation);
  }

  Future<bool> _submitWasAlreadyApplied(String submitEndpoint) async {
    final entryEndpoint = submitEndpoint.substring(
      0,
      submitEndpoint.length - '/submit'.length,
    );
    try {
      final response = await _dio.get(entryEndpoint);
      final data = response.data;
      final payload = data is Map && data['data'] is Map ? data['data'] : data;
      final status = payload is Map ? payload['status']?.toString() : null;
      return status == 'submitted' || status == 'approved';
    } on DioException catch (_) {
      return false;
    }
  }

  Future<void> _recordRetryFailure(
    QueuedSyncOperation operation,
    DioException error,
  ) async {
    final statusCode = error.response?.statusCode;
    if (_isNetworkError(error)) {
      if (error.type == DioExceptionType.connectionTimeout ||
          hasConfirmedSyncIdempotencyContract(operation)) {
        operation
          ..status = SyncOperationStatuses.queued
          ..nextAttemptAt = _now().add(_backoff(operation.attemptCount))
          ..lastBusinessError = SyncQueueMessages.queuedForNetwork;
      } else {
        operation
          ..status = SyncOperationStatuses.conflict
          ..nextAttemptAt = null
          ..lastBusinessError = SyncQueueMessages.unknownOutcome;
      }
      await _save(operation);
      return;
    }

    if (_isServerError(statusCode)) {
      if (hasConfirmedSyncIdempotencyContract(operation)) {
        operation
          ..status = SyncOperationStatuses.queued
          ..nextAttemptAt = _now().add(_backoff(operation.attemptCount))
          ..lastBusinessError = SyncQueueMessages.serverFailure;
      } else {
        operation
          ..status = SyncOperationStatuses.conflict
          ..nextAttemptAt = null
          ..lastBusinessError = SyncQueueMessages.unknownOutcome;
      }
      await _save(operation);
      return;
    }

    if (statusCode == 403) {
      operation
        ..status = SyncOperationStatuses.permissionDenied
        ..nextAttemptAt = null
        ..lastBusinessError = SyncQueueMessages.permissionDenied;
      await _save(operation);
      return;
    }

    if (statusCode == 409) {
      operation
        ..status = SyncOperationStatuses.conflict
        ..nextAttemptAt = null
        ..lastBusinessError = ApiException.fromDio(error).message;
      await _save(operation);
      return;
    }

    operation
      ..status = SyncOperationStatuses.needsEdit
      ..nextAttemptAt = null
      ..lastBusinessError = ApiException.fromDio(error).message;
    await _save(operation);
  }

  bool _isReceiptValidationRejection(DioException error) {
    final response = error.response;
    if (response?.statusCode != 422 ||
        error.requestOptions.extra['auth_retry'] == true) {
      return false;
    }
    final body = response?.data;
    if (body case {
      'success': false,
      'data': null,
      'code': 'http_422',
      'errors': final Map errors,
    }) {
      return errors.isNotEmpty &&
          errors.entries.every(
            (entry) =>
                entry.key is String &&
                entry.value is List &&
                (entry.value as List).isNotEmpty &&
                (entry.value as List).every((message) => message is String),
          );
    }
    return false;
  }

  void _recordInitialFailure(
    QueuedSyncOperation operation,
    DioException error, {
    bool incrementAttempt = false,
  }) {
    final statusCode = error.response?.statusCode;
    final attemptedAt = _now();
    final wasSending = operation.status == SyncOperationStatuses.sending;
    operation
      ..attemptCount =
          wasSending
              ? operation.attemptCount
              : incrementAttempt
              ? operation.attemptCount + 1
              : 1
      ..lastAttemptAt = operation.lastAttemptAt ?? attemptedAt;

    if (_isNetworkError(error)) {
      if (error.type == DioExceptionType.connectionTimeout ||
          hasConfirmedSyncIdempotencyContract(operation)) {
        operation
          ..status = SyncOperationStatuses.queued
          ..nextAttemptAt = attemptedAt.add(_backoff(operation.attemptCount))
          ..lastBusinessError = SyncQueueMessages.queuedForNetwork;
      } else {
        operation
          ..status = SyncOperationStatuses.conflict
          ..nextAttemptAt = null
          ..lastBusinessError = SyncQueueMessages.unknownOutcome;
      }
      return;
    }

    if (_isServerError(statusCode)) {
      if (hasConfirmedSyncIdempotencyContract(operation)) {
        operation
          ..status = SyncOperationStatuses.queued
          ..nextAttemptAt = attemptedAt.add(_backoff(operation.attemptCount))
          ..lastBusinessError = SyncQueueMessages.serverFailure;
      } else {
        operation
          ..status = SyncOperationStatuses.conflict
          ..nextAttemptAt = null
          ..lastBusinessError = SyncQueueMessages.unknownOutcome;
      }
      return;
    }

    if (statusCode == 403) {
      operation
        ..status = SyncOperationStatuses.permissionDenied
        ..nextAttemptAt = null
        ..lastBusinessError = SyncQueueMessages.permissionDenied;
      return;
    }

    operation
      ..status =
          statusCode == 409
              ? SyncOperationStatuses.conflict
              : SyncOperationStatuses.needsEdit
      ..nextAttemptAt = null
      ..lastBusinessError = ApiException.fromDio(error).message;
  }

  Future<Object?> _requestData(
    QueuedSyncOperation operation,
    List<String> temporaryAttachments, {
    void Function(String)? onAttachmentHash,
  }) async {
    final attachments = operation.attachments;
    final payload =
        operation.moduleSlug == 'quality_control' &&
                operation.operationType == 'resolve_defect'
            ? Map<String, dynamic>.from(operation.payload)
            : operation.payload;
    final multipart = payload.remove(syncQueueMultipartField) == true;
    payload.remove(syncQueueDurableCommandField);
    payload.remove('queue_scope');
    payload.remove('queue_owner_identity');
    payload.remove('queue_session_id');
    payload.remove('queue_user_id');
    payload.remove('queue_organization_id');
    payload.remove('queue_document_id');
    payload.remove('queue_encrypted_attachment');
    payload.remove(attachmentFingerprintField);
    payload.remove(queuedAttachmentReplayField);
    payload.remove(queuedWarehouseMovementPhotoReplayField);
    payload.remove(queuedWarehouseBalancePhotoReplayField);
    payload.remove(queuedAttachmentVersionField);
    payload.remove('queue_journal_id');
    payload.removeWhere((key, _) => syncQueueOrderMetadataFields.contains(key));
    if (operation.moduleSlug == 'construction_journal') {
      if (isSyncJournalSubmitEndpoint(operation.endpoint)) {
        return {'idempotency_key': payload['idempotency_key']};
      }
      for (final key in [
        'queue_scope',
        'stage',
        'created_entry_id',
        'submit_intent',
        'create_idempotency_key',
        'journal_id',
        'entry_id',
      ]) {
        payload.remove(key);
      }
    }
    if (operation.moduleSlug == 'legal_archive') {
      for (final key in [
        'queue_scope',
        'queue_owner_identity',
        'queue_session_id',
        'queue_user_id',
        'queue_organization_id',
        'queue_document_id',
        'queue_encrypted_attachment',
      ]) {
        payload.remove(key);
      }
    }
    if (operation.moduleSlug == 'quality_control' &&
        operation.operationType == 'resolve_defect' &&
        RegExp(r'^/quality-control/defects/\d+/resolve$').hasMatch(
          Uri.tryParse(operation.endpoint)?.path ?? operation.endpoint,
        )) {
      payload.remove('idempotency_key');
    }
    if (isStandaloneAttachmentUpload(operation)) {
      payload.remove('idempotency_key');
    }
    if (attachments.isEmpty && !multipart) {
      return payload;
    }

    final formData =
        operation.moduleSlug == 'quality_control' &&
                operation.operationType == 'create_defect'
            ? FormData.fromMap(
              payload.map(
                (key, value) =>
                    MapEntry(key, value is bool ? (value ? '1' : '0') : value),
              ),
            )
            : FormData();
    if (operation.moduleSlug != 'quality_control' ||
        operation.operationType != 'create_defect') {
      payload.forEach((key, value) {
        if (value != null) {
          formData.fields.add(MapEntry(key, _formValue(value)));
        }
      });
    }

    for (final attachment in attachments) {
      final path =
          attachment.encrypted
              ? await _materializeQueuedAttachment(
                attachment,
                operation,
                temporaryAttachments,
              )
              : attachment.path;
      if (onAttachmentHash != null) {
        final digest = await sha256.bind(File(path).openRead()).first;
        onAttachmentHash(digest.toString());
      }
      formData.files.add(
        MapEntry(
          attachment.field,
          await MultipartFile.fromFile(
            path,
            filename: attachment.filename ?? _fileName(attachment.path),
          ),
        ),
      );
    }

    return formData;
  }

  Future<String> _materializeQueuedAttachment(
    SyncAttachmentRef attachment,
    QueuedSyncOperation operation,
    List<String> temporaryAttachments,
  ) async {
    final callback = _materializeAttachment;
    final ownerIdentity =
        operation.payload['queue_owner_identity']?.toString() ??
        operation.payload['queue_scope']?.toString();
    if (callback == null || ownerIdentity == null || ownerIdentity.isEmpty) {
      throw const FormatException('Не удалось открыть файл для отправки.');
    }
    final path = await callback(attachment, ownerIdentity);
    temporaryAttachments.add(path);
    return path;
  }

  Duration _backoff(int attemptCount) {
    final minutes = switch (attemptCount) {
      <= 1 => 1,
      2 => 3,
      3 => 10,
      4 => 30,
      _ => 60,
    };

    return Duration(minutes: minutes);
  }

  static bool _isNetworkError(DioException error) {
    return switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.connectionError => true,
      DioExceptionType.unknown => error.response == null,
      _ => false,
    };
  }

  static bool _isServerError(int? statusCode) =>
      statusCode != null && statusCode >= 500 && statusCode < 600;

  String _formValue(Object value) {
    if (value is String) {
      return value;
    }

    return value.toString();
  }

  String _fileName(String path) {
    final normalized = path.replaceAll('\\', '/');
    final parts = normalized.split('/');

    return parts.isEmpty ? path : parts.last;
  }
}

enum _RetryOutcome { success, retry, blocked }
