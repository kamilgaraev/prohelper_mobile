import 'dart:io';

import 'package:dio/dio.dart';

import '../network/api_exception.dart';
import 'queued_sync_operation.dart';
import 'sync_queue_draft.dart';
import 'sync_queue_service.dart';

abstract class SyncQueueAwareRepository {
  const SyncQueueAwareRepository(
    this.syncQueueServiceFuture, {
    this.currentAttachmentScope,
  });

  final Future<SyncQueueService>? syncQueueServiceFuture;
  final String? Function()? currentAttachmentScope;

  String? captureAttachmentScope() {
    final readScope = currentAttachmentScope;
    if (readScope == null) return null;
    final scope = readScope();
    if (scope == null) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    return scope;
  }

  Future<void> queueIfWaitingForPredecessor(SyncQueueDraft draft) async {
    final queue = syncQueueServiceFuture;
    if (queue == null) return;
    final expected = captureAttachmentScope();
    final service = await queue;
    if (expected != null && service.currentScope != expected) {
      throw const ApiException(SyncQueueMessages.permissionDenied);
    }
    await service.queueIfWaitingForPredecessor(draft);
  }

  Future<T> executeOrQueue<T>({
    required Future<T> Function() request,
    required SyncQueueDraft draft,
    required String businessMessage,
  }) async {
    await queueIfWaitingForPredecessor(draft);
    try {
      return await request();
    } on DioException catch (error) {
      if (SyncQueueService.shouldQueueDioException(error)) {
        final service = await _requireSyncQueueService();
        final operation = await service.enqueue(draft, initialFailure: error);
        throw SyncQueuedException(
          queueId: operation.id,
          requiresReview: operation.status == SyncOperationStatuses.conflict,
          message: operation.lastBusinessError,
        );
      }

      throw ApiException.fromDio(error, fallbackMessage: businessMessage);
    }
  }

  Future<Response<dynamic>> executeWithDurableAttachments({
    required Future<Response<dynamic>> Function() request,
    required SyncQueueDraft draft,
    required String businessMessage,
    String? expectedScope,
  }) async {
    final queue = syncQueueServiceFuture;
    if (draft.attachments.isNotEmpty && queue != null) {
      final scope = expectedScope ?? captureAttachmentScope();
      try {
        return await (await queue).sendAttachmentDraft(
          draft,
          expectedScope: scope,
        );
      } on FileSystemException {
        throw const ApiException(SyncQueueMessages.attachmentUnavailable);
      }
    }
    if (draft.attachments.isEmpty) {
      return executeOrQueue(
        request: request,
        draft: draft,
        businessMessage: businessMessage,
      );
    }
    try {
      return await request();
    } on DioException catch (error) {
      throw ApiException.fromDio(error, fallbackMessage: businessMessage);
    }
  }

  Future<Response<dynamic>> executeDurableCommand({
    required Future<Response<dynamic>> Function() request,
    required SyncQueueDraft draft,
    required String businessMessage,
    String? expectedScope,
  }) async {
    final queue = syncQueueServiceFuture;
    final scope = expectedScope ?? captureAttachmentScope();
    try {
      if (queue == null) return await request();
      return await (await queue).sendCommandDraft(draft, expectedScope: scope);
    } on DioException catch (error) {
      throw ApiException.fromDio(error, fallbackMessage: businessMessage);
    } on FileSystemException {
      throw const ApiException(SyncQueueMessages.attachmentUnavailable);
    }
  }

  Future<Never> queueAndThrow(
    SyncQueueDraft draft, {
    DioException? cause,
  }) async {
    final service = await _requireSyncQueueService();
    final operation = await service.enqueue(draft, initialFailure: cause);
    throw SyncQueuedException(
      queueId: operation.id,
      requiresReview: operation.status == SyncOperationStatuses.conflict,
      message: operation.lastBusinessError,
    );
  }

  Future<SyncQueueService> _requireSyncQueueService() async {
    final future = syncQueueServiceFuture;
    if (future == null) {
      throw StateError('Sync queue service is not configured.');
    }

    return future;
  }
}
