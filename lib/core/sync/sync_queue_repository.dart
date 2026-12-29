import 'dart:io';

import 'package:dio/dio.dart';

import '../network/api_exception.dart';
import 'queued_sync_operation.dart';
import 'sync_queue_draft.dart';
import 'sync_queue_service.dart';

abstract class SyncQueueAwareRepository {
  const SyncQueueAwareRepository(this.syncQueueServiceFuture);

  final Future<SyncQueueService>? syncQueueServiceFuture;

  Future<T> executeOrQueue<T>({
    required Future<T> Function() request,
    required SyncQueueDraft draft,
    required String businessMessage,
  }) async {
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
  }) async {
    final queue = syncQueueServiceFuture;
    if (draft.attachments.isNotEmpty && queue != null) {
      try {
        return await (await queue).sendAttachmentDraft(draft);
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
