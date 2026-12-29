import 'dart:convert';
import 'dart:math';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/network/mobile_api_response.dart';
import '../../../core/sync/sync_queue_draft.dart';
import '../../../core/sync/queued_sync_operation.dart';
import '../../../core/sync/sync_queue_provider.dart';
import '../../../core/sync/sync_queue_repository.dart';
import '../../../core/sync/sync_queue_service.dart';
import '../../auth/domain/auth_provider.dart';
import 'construction_journal_models.dart';
import 'journal_entry_operation_recovery.dart';

final constructionJournalRepositoryProvider =
    Provider<ConstructionJournalRepository>((ref) {
      return ConstructionJournalRepository(
        ref.read(dioProvider),
        syncQueueServiceFuture: ref.read(syncQueueServiceProvider.future),
        currentAttachmentScope:
            () => attachmentScopeForAuth(ref.read(authProvider)),
      );
    });

const _journalEntriesPerPage = 100;
const _journalEntriesMaxPages = 100;

class ConstructionJournalRepository extends SyncQueueAwareRepository {
  ConstructionJournalRepository(
    this._dio, {
    Future<SyncQueueService>? syncQueueServiceFuture,
    String? Function()? currentAttachmentScope,
  }) : super(
         syncQueueServiceFuture,
         currentAttachmentScope: currentAttachmentScope,
       );

  final Dio _dio;

  Future<ConstructionJournalListPayload> fetchJournals({
    required int projectId,
    int page = 1,
    int perPage = 20,
  }) async {
    final data = await fetchJournalListPayload(
      projectId: projectId,
      page: page,
      perPage: perPage,
    );

    return ConstructionJournalListPayload(
      items:
          _extractList(
            data['items'],
          ).map(ConstructionJournalModel.fromJson).toList(),
      meta: JournalPaginationMeta.fromJson(_extractMap(data['meta'])),
      summary: ConstructionJournalSummary.fromJournalListJson(
        _extractMap(data['summary']),
      ),
      availableActions:
          _extractList(
            data['available_actions'],
          ).map(ConstructionJournalActionModel.fromJson).toList(),
      project: ConstructionJournalProjectRef.fromJson(
        _extractMap(data['project']),
      ),
    );
  }

  Future<Map<String, dynamic>> fetchJournalListPayload({
    required int projectId,
    int page = 1,
    int perPage = 20,
  }) async {
    try {
      final response = await _dio.get(
        '/construction-journals',
        queryParameters: {
          'project_id': projectId,
          'page': page,
          'per_page': perPage,
        },
      );

      return _extractMap(MobileApiResponse.payload(response.data));
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить журналы работ.',
      );
    } catch (error) {
      _rethrowKnown(error);
      throw const ApiException('Не удалось загрузить журналы работ.');
    }
  }

  Future<ConstructionJournalDetailPayload> fetchJournalDetail(
    int journalId, {
    int? contractId,
    bool unassignedOnly = false,
  }) async {
    final data = await fetchJournalDetailPayload(
      journalId,
      contractId: contractId,
      unassignedOnly: unassignedOnly,
    );
    return ConstructionJournalDetailPayload(
      journal: ConstructionJournalModel.fromJson(_extractMap(data['journal'])),
      entries:
          _extractList(
            data['entries'],
          ).map(ConstructionJournalEntryModel.fromJson).toList(),
      entriesMeta: JournalPaginationMeta.fromJson(_extractMap(data['meta'])),
      entriesSummary: ConstructionJournalSummary.fromEntriesJson(
        _extractMap(data['summary']),
      ),
      availableActions:
          _extractList(
            data['available_actions'],
          ).map(ConstructionJournalActionModel.fromJson).toList(),
    );
  }

  Future<Map<String, dynamic>> fetchJournalDetailPayload(
    int journalId, {
    int? contractId,
    bool unassignedOnly = false,
  }) async {
    try {
      final journalResponse = await _dio.get(
        '/construction-journals/$journalId',
      );
      final journalData = _extractMap(
        MobileApiResponse.payload(journalResponse.data),
      );
      final entries = <Map<String, dynamic>>[];
      Map<String, dynamic>? entriesMeta;
      Map<String, dynamic>? entriesSummary;
      List<Map<String, dynamic>>? availableActions;
      int? lastPage;
      int? total;

      for (var page = 1; ; page++) {
        final entriesResponse = await _dio.get(
          '/construction-journals/$journalId/entries',
          queryParameters: {
            'page': page,
            'per_page': _journalEntriesPerPage,
            if (contractId != null) 'contract_id': contractId,
            if (unassignedOnly) 'unassigned_only': 1,
          },
        );
        final pageData = _extractMap(
          MobileApiResponse.payload(entriesResponse.data),
        );
        final pageItems = _extractList(pageData['items']);
        final pageMeta = _extractMap(pageData['meta']);
        final responsePage = _paginationValue(pageMeta['current_page']);
        final responseLastPage = _paginationValue(pageMeta['last_page']);
        final responseTotal = _paginationValue(
          pageMeta['total'],
          allowZero: true,
        );
        if (responsePage != page ||
            responseLastPage == null ||
            responseTotal == null) {
          throw const ApiException(
            'Не удалось загрузить все записи журнала: неверные данные страниц.',
          );
        }
        if (page == 1) {
          lastPage = responseLastPage;
          total = responseTotal;
          entriesMeta = pageMeta;
          entriesSummary = _extractMap(pageData['summary']);
          availableActions = _extractList(pageData['available_actions']);
          if (lastPage > _journalEntriesMaxPages) {
            throw const ApiException(
              'В журнале слишком много страниц для полной загрузки.',
            );
          }
        } else if (responseLastPage != lastPage || responseTotal != total) {
          throw const ApiException(
            'Не удалось загрузить все записи журнала: данные страниц изменились.',
          );
        }
        if (pageItems.isEmpty && (page != 1 || total != 0 || lastPage != 1)) {
          throw const ApiException(
            'Не удалось загрузить все записи журнала: страница пуста.',
          );
        }
        entries.addAll(pageItems);
        if (page >= lastPage!) {
          if (entries.length != total) {
            throw const ApiException(
              'Не удалось загрузить все записи журнала: число записей не совпадает с метаданными.',
            );
          }
          break;
        }
      }

      return {
        'journal': journalData,
        'entries': entries,
        'meta': entriesMeta,
        'summary': entriesSummary,
        'available_actions': availableActions,
        'project_id': journalData['project_id'],
        'updated_at': journalData['updated_at'],
      };
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить детали журнала.',
      );
    } catch (error) {
      _rethrowKnown(error);
      throw const ApiException('Не удалось загрузить детали журнала.');
    }
  }

  Future<ConstructionJournalEntryModel> fetchEntryDetail(int entryId) async {
    return ConstructionJournalEntryModel.fromJson(
      await fetchEntryDetailPayload(entryId),
    );
  }

  Future<ConstructionJournalEntryModel> assignRowContract({
    required int journalId,
    required int entryId,
    required String rowType,
    required int rowId,
    required int? contractId,
    required String reason,
  }) async {
    try {
      final response = await _dio.patch(
        '/construction-journals/$journalId/entries/$entryId/rows/$rowType/$rowId/contract',
        data: {'contract_id': contractId, 'reason': reason.trim()},
      );
      return ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage:
            'Не удалось изменить договор строки. Для этой операции требуется подключение.',
      );
    }
  }

  Future<List<JournalReportingTarget>> reportingTargets(int entryId) async {
    try {
      final response = await _dio.get(
        '/journal-entries/$entryId/reporting-targets',
      );
      return _extractList(
        MobileApiResponse.payload(response.data),
      ).map(JournalReportingTarget.fromJson).toList();
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить ваши журналы.',
      );
    }
  }

  Future<ConstructionJournalEntryModel> includeInJournal(
    int entryId,
    int targetJournalId,
    String comment,
  ) async {
    try {
      final response = await _dio.post(
        '/journal-entries/$entryId/include-in-journal',
        data: {'target_journal_id': targetJournalId, 'comment': comment.trim()},
      );
      return ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось включить запись. Можно повторить запрос.',
      );
    }
  }

  Future<void> updateReportComment(int entryId, String comment) async {
    try {
      await _dio.put(
        '/journal-entries/$entryId',
        data: {'quality_notes': comment},
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось сохранить комментарий.',
      );
    }
  }

  Future<void> uploadAttachment(
    int entryId,
    String path, {
    int? journalId,
    int? projectId,
  }) async {
    final scope = captureAttachmentScope();
    final file = File(path);
    if (await file.length() > 10 * 1024 * 1024) {
      throw const ApiException('Размер фото не должен превышать 10 МиБ.');
    }
    final extension = path.split('.').last.toLowerCase();
    if (!const ['jpg', 'jpeg', 'png', 'webp'].contains(extension)) {
      throw const ApiException('Выберите фото JPEG, PNG или WebP.');
    }
    final endpoint = '/journal-entries/$entryId/attachments';
    final key = _newIdempotencyKey();
    await executeWithDurableAttachments(
      request:
          () async => _dio.post(
            endpoint,
            data: FormData.fromMap({
              'file': await MultipartFile.fromFile(path),
            }),
            options: Options(headers: {'Idempotency-Key': key}),
          ),
      draft: SyncQueueDraft(
        moduleSlug: 'construction_journal',
        operationType: 'upload_journal_attachment',
        method: 'POST',
        endpoint: endpoint,
        payload: {
          'idempotency_key': key,
          if (journalId != null) 'queue_journal_id': journalId,
          if (projectId != null) 'queue_project_id': projectId,
        },
        attachments: [
          SyncAttachmentRef(
            field: 'file',
            path: path,
            filename: path.replaceAll('\\', '/').split('/').last,
          ),
        ],
      ),
      businessMessage: 'Не удалось добавить фото.',
      expectedScope: scope,
    );
  }

  Future<ConstructionJournalAttachmentDownload> attachmentDownload(
    int entryId,
    String attachmentId,
  ) async {
    try {
      final response = await _dio.get(
        '/journal-entries/$entryId/attachments/${Uri.encodeComponent(attachmentId)}/download',
      );
      return ConstructionJournalAttachmentDownload.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось открыть фото.',
      );
    }
  }

  Future<Map<String, dynamic>> fetchEntryDetailPayload(int entryId) async {
    try {
      final response = await _dio.get('/journal-entries/$entryId');
      return _extractMap(MobileApiResponse.payload(response.data));
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить запись журнала.',
      );
    } catch (error) {
      _rethrowKnown(error);
      throw const ApiException('Не удалось загрузить запись журнала.');
    }
  }

  Future<ConstructionJournalEntryFormOptions> fetchEntryFormOptions(
    int journalId,
  ) async {
    try {
      final response = await _dio.get(
        '/construction-journals/$journalId/entry-form-options',
      );

      return ConstructionJournalEntryFormOptions.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить данные для формы записи.',
      );
    } catch (error) {
      _rethrowKnown(error);
      throw const ApiException('Не удалось загрузить данные для формы записи.');
    }
  }

  Future<ConstructionJournalModel> createJournal({
    required int projectId,
    int? contractId,
    required String name,
    required String journalNumber,
    required String startDate,
  }) async {
    try {
      final response = await _dio.post(
        '/construction-journals',
        data: {
          'project_id': projectId,
          'contract_id': contractId,
          'name': name,
          'journal_number': journalNumber,
          'start_date': startDate,
        },
      );

      return ConstructionJournalModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось создать журнал.',
      );
    }
  }

  Future<ConstructionJournalModel> updateJournal({
    required int journalId,
    int? contractId,
    bool canManageContracts = false,
    required String name,
    required String journalNumber,
    required String startDate,
  }) async {
    try {
      final response = await _dio.put(
        '/construction-journals/$journalId',
        data: {
          'name': name,
          if (canManageContracts) 'contract_id': contractId,
          'journal_number': journalNumber,
          'start_date': startDate,
        },
      );

      return ConstructionJournalModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось обновить журнал.',
      );
    }
  }

  Future<List<ConstructionJournalContractOption>> fetchJournalFormOptions({
    required int projectId,
  }) async {
    try {
      final response = await _dio.get(
        '/construction-journals/form-options',
        queryParameters: {'project_id': projectId},
      );
      final payload = _extractMap(MobileApiResponse.payload(response.data));

      return _extractList(
        payload['contracts'] ?? const [],
      ).map(ConstructionJournalContractOption.fromJson).toList();
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить договоры проекта.',
      );
    }
  }

  Future<ConstructionJournalEntryModel> createEntry({
    required int journalId,
    required String entryDate,
    required String workDescription,
    int? scheduleTaskId,
    int? estimateId,
    String? problemsDescription,
    String? safetyNotes,
    String? visitorsNotes,
    String? qualityNotes,
    ConstructionJournalWeatherModel? weatherConditions,
    List<ConstructionJournalWorkVolumeModel> workVolumes = const [],
    List<ConstructionJournalWorkerModel> workers = const [],
    List<ConstructionJournalEquipmentModel> equipment = const [],
    List<ConstructionJournalMaterialUsageModel> materials = const [],
    bool submitAfterCreate = false,
    bool? submitIntent,
    String? idempotencyKey,
  }) async {
    idempotencyKey ??= _newIdempotencyKey();
    final shouldSubmit = submitIntent ?? submitAfterCreate;
    final payload = <String, dynamic>{
      'idempotency_key': idempotencyKey,
      'journal_id': journalId,
      'submit_after_create': submitAfterCreate,
      'submit_intent': shouldSubmit,
      if (scheduleTaskId != null) 'schedule_task_id': scheduleTaskId,
      if (estimateId != null) 'estimate_id': estimateId,
      'entry_date': entryDate,
      'work_description': workDescription,
      'problems_description': problemsDescription,
      'safety_notes': safetyNotes,
      'visitors_notes': visitorsNotes,
      'quality_notes': qualityNotes,
      'weather_conditions': weatherConditions?.toJson(),
      'work_volumes': workVolumes.map((volume) => volume.toJson()).toList(),
      'workers': workers.map((worker) => worker.toJson()).toList(),
      'equipment': equipment.map((item) => item.toJson()).toList(),
      'materials': materials.map((material) => material.toJson()).toList(),
    };

    final draft = SyncQueueDraft(
      moduleSlug: 'construction_journal',
      operationType:
          submitAfterCreate ? 'create_and_submit_entry' : 'create_entry',
      method: 'POST',
      endpoint: '/construction-journals/$journalId/entries',
      payload: payload,
    );
    final preparedOperation = await _prepareOperation(draft);
    try {
      final knownId = int.tryParse(
        preparedOperation?.payload['created_entry_id']?.toString() ?? '',
      );
      if (knownId != null) {
        return await fetchEntryDetail(knownId);
      }
      await _markPreparedOperationSending(preparedOperation);
      final response = await _dio.post(
        '/construction-journals/$journalId/entries',
        data: _wirePayload(preparedOperation?.payload ?? payload),
      );

      final result = ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
      if (preparedOperation != null &&
          preparedOperation.payload['submit_intent'] == true) {
        await _persistCreatedStage(preparedOperation, result.id);
      } else {
        await _deletePreparedOperation(preparedOperation);
      }
      return result;
    } on DioException catch (error) {
      if (SyncQueueService.shouldQueueDioException(error)) {
        if (preparedOperation != null) {
          throw await _queuedExceptionForInitialFailure(
            preparedOperation,
            error,
          );
        }
        await queueAndThrow(
          SyncQueueDraft(
            moduleSlug: 'construction_journal',
            operationType:
                submitAfterCreate ? 'create_and_submit_entry' : 'create_entry',
            method: 'POST',
            endpoint: '/construction-journals/$journalId/entries',
            payload: payload,
          ),
          cause: error,
        );
      }

      await _deletePreparedOperation(preparedOperation);
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось создать запись.',
      );
    }
  }

  Future<ConstructionJournalEntryModel> retryPendingCreate(
    PendingJournalEntryOperation operation,
  ) async {
    final scope = operation.payload['queue_scope'];
    final queueService =
        syncQueueServiceFuture == null ? null : await syncQueueServiceFuture!;
    if (scope != null && scope != queueService?.currentScope) {
      throw const ApiException(
        'Сохранённая операция относится к другой сессии.',
        statusCode: 403,
      );
    }
    try {
      final response = await _dio.post(
        operation.operation.endpoint,
        data: _wirePayload(operation.payload),
      );
      final result = ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
      final queue = syncQueueServiceFuture;
      if (queue != null && operation.payload['submit_intent'] == true) {
        await (await queue).replaceDraftPayload(
          operation.operation.id,
          payload: {
            ...operation.payload,
            'stage': 'created',
            'created_entry_id': result.id,
          },
          attachments: operation.operation.attachments,
        );
      } else {
        await clearPendingEntryOperation(operation);
      }
      return result;
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось повторить создание записи.',
      );
    }
  }

  Future<ConstructionJournalEntryModel> updateEntry({
    required int entryId,
    required String entryDate,
    required String workDescription,
    int? scheduleTaskId,
    int? estimateId,
    String? problemsDescription,
    String? safetyNotes,
    String? visitorsNotes,
    String? qualityNotes,
    ConstructionJournalWeatherModel? weatherConditions,
    List<ConstructionJournalWorkVolumeModel> workVolumes = const [],
    List<ConstructionJournalWorkerModel> workers = const [],
    List<ConstructionJournalEquipmentModel> equipment = const [],
    List<ConstructionJournalMaterialUsageModel> materials = const [],
  }) async {
    try {
      final response = await _dio.put(
        '/journal-entries/$entryId',
        data: {
          'schedule_task_id': scheduleTaskId,
          'estimate_id': estimateId,
          'entry_date': entryDate,
          'work_description': workDescription,
          'problems_description': problemsDescription,
          'safety_notes': safetyNotes,
          'visitors_notes': visitorsNotes,
          'quality_notes': qualityNotes,
          'weather_conditions': weatherConditions?.toJson(),
          'work_volumes': workVolumes.map((volume) => volume.toJson()).toList(),
          'workers': workers.map((worker) => worker.toJson()).toList(),
          'equipment': equipment.map((item) => item.toJson()).toList(),
          'materials': materials.map((material) => material.toJson()).toList(),
        },
      );

      return ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось обновить запись.',
      );
    }
  }

  Future<void> deleteEntry(int entryId) async {
    try {
      await _dio.delete('/journal-entries/$entryId');
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось удалить запись.',
      );
    }
  }

  Future<ConstructionJournalModel> transitionJournal(
    int journalId,
    String action,
  ) async {
    try {
      final response = await _dio.post(
        '/construction-journals/$journalId/$action',
      );
      return ConstructionJournalModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось изменить состояние журнала.',
      );
    }
  }

  Future<ConstructionJournalEntryModel> submitEntry(
    int entryId, {
    String? idempotencyKey,
    int? journalId,
  }) async {
    final operationKey = idempotencyKey ?? _newIdempotencyKey();
    final draft = SyncQueueDraft(
      moduleSlug: 'construction_journal',
      operationType: 'submit_entry',
      method: 'POST',
      endpoint: '/journal-entries/$entryId/submit',
      payload: {
        'idempotency_key': operationKey,
        'entry_id': entryId,
        if (journalId != null) 'journal_id': journalId,
      },
    );
    final preparedOperation = await _prepareSubmitOperation(draft, entryId);
    try {
      await _markPreparedOperationSending(preparedOperation);
      final response = await _dio.post(
        '/journal-entries/$entryId/submit',
        data: {'idempotency_key': operationKey},
      );
      final result = ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
      await _deletePreparedOperation(preparedOperation);
      return result;
    } on DioException catch (error) {
      final statusCode = error.response?.statusCode;
      if (statusCode == 403 || statusCode == 422) {
        try {
          final current = await fetchEntryDetail(entryId);
          if (current.status == 'submitted' || current.status == 'approved') {
            await _deletePreparedOperation(preparedOperation);
            return current;
          }
        } catch (_) {}
      }

      if (SyncQueueService.shouldQueueDioException(error)) {
        if (preparedOperation != null) {
          throw await _queuedExceptionForInitialFailure(
            preparedOperation,
            error,
          );
        }
        await queueAndThrow(
          SyncQueueDraft(
            moduleSlug: 'construction_journal',
            operationType: 'submit_entry',
            method: 'POST',
            endpoint: '/journal-entries/$entryId/submit',
            payload: {'idempotency_key': operationKey},
          ),
          cause: error,
        );
      }

      if (preparedOperation?.payload['created_entry_id'] == null) {
        await _deletePreparedOperation(preparedOperation);
      } else {
        preparedOperation!
          ..status =
              statusCode == 403
                  ? SyncOperationStatuses.permissionDenied
                  : SyncOperationStatuses.needsEdit
          ..lastBusinessError = ApiException.fromDio(error).message
          ..nextAttemptAt = null;
        await (await syncQueueServiceFuture!).update(preparedOperation);
      }

      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось отправить запись на согласование.',
      );
    }
  }

  Future<PendingJournalEntryOperation?> findPendingEntryOperation(
    int journalId,
  ) async {
    final queue = syncQueueServiceFuture;
    if (queue == null) {
      return null;
    }

    final candidates =
        await JournalEntryOperationRecovery(await queue).findCandidates();
    final currentScope = (await queue).currentScope;
    for (final candidate in candidates) {
      final operationScope = candidate.payload['queue_scope']?.toString();
      if (((await queue).requiresScope && operationScope == null) ||
          (operationScope != null &&
              (currentScope == null || operationScope != currentScope))) {
        continue;
      }
      if (candidate.journalId == journalId && candidate.entryId == null) {
        return candidate;
      }
      final entryId = candidate.entryId;
      if (entryId == null) {
        continue;
      }
      if (candidate.journalId == journalId) {
        return candidate;
      }
      try {
        final entry = await fetchEntryDetail(entryId);
        if (entry.journalId == journalId) {
          return candidate;
        }
      } catch (_) {
        if (candidate.journalId == journalId) {
          return candidate;
        }
      }
    }
    return null;
  }

  Future<void> clearPendingEntryOperation(
    PendingJournalEntryOperation operation,
  ) async {
    final queue = syncQueueServiceFuture;
    if (queue != null) {
      await (await queue).delete(operation.operation.id);
    }
  }

  Future<QueuedSyncOperation?> _prepareOperation(SyncQueueDraft draft) async {
    final future = syncQueueServiceFuture;
    if (future == null) {
      return null;
    }
    final service = await future;
    final scope = service.currentScope;
    if (service.requiresScope && scope == null) {
      throw const ApiException(
        'Войдите в аккаунт перед сохранением записи.',
        statusCode: 401,
      );
    }
    if (scope != null) {
      draft.payload['queue_scope'] = scope;
    }
    final key = draft.payload['idempotency_key'];
    for (final existing in await service.all()) {
      final stored = existing.payload;
      if (existing.moduleSlug == draft.moduleSlug &&
          stored['queue_scope'] == scope &&
          (existing.endpoint == draft.endpoint ||
              (stored['journal_id'] == draft.payload['journal_id'] &&
                  stored['create_idempotency_key'] == key)) &&
          (stored['idempotency_key'] == key ||
              stored['create_idempotency_key'] == key)) {
        return existing;
      }
    }
    return service.enqueue(draft);
  }

  Future<QueuedSyncOperation?> _prepareSubmitOperation(
    SyncQueueDraft draft,
    int entryId,
  ) async {
    final future = syncQueueServiceFuture;
    if (future == null) {
      return null;
    }
    final service = await future;
    for (final operation in await service.all()) {
      if (operation.moduleSlug != 'construction_journal' ||
          operation.payload['created_entry_id']?.toString() !=
              entryId.toString()) {
        continue;
      }
      final operationScope = operation.payload['queue_scope']?.toString();
      if (operationScope != null &&
          (service.currentScope == null ||
              operationScope != service.currentScope)) {
        continue;
      }
      if (operation.status != SyncOperationStatuses.queued) {
        return operation;
      }
      operation
        ..endpoint = draft.endpoint
        ..method = draft.method
        ..operationType = draft.operationType
        ..status = SyncOperationStatuses.queued
        ..nextAttemptAt = null
        ..lastBusinessError = null
        ..payloadJson = jsonEncode({
          ...operation.payload,
          ...draft.payload,
          'create_idempotency_key':
              operation.payload['create_idempotency_key'] ??
              operation.payload['idempotency_key'],
          'stage': 'submit',
        });
      await service.update(operation);
      return operation;
    }
    return _prepareOperation(draft);
  }

  Future<void> _markPreparedOperationSending(
    QueuedSyncOperation? operation,
  ) async {
    if (operation == null) return;
    if (operation.status == SyncOperationStatuses.conflict ||
        operation.status == SyncOperationStatuses.sending) {
      throw SyncQueuedException(queueId: operation.id, requiresReview: true);
    }

    final queue = syncQueueServiceFuture;
    if (queue == null) return;
    final service = await queue;
    final marked = await service.markOperationSending(operation.id);
    if (marked != null) return;

    final current = await service.get(operation.id);
    if (current?.status == SyncOperationStatuses.permissionDenied) {
      throw ApiException(
        current?.lastBusinessError ?? SyncQueueMessages.permissionDenied,
        statusCode: 403,
      );
    }
    if (current?.status == SyncOperationStatuses.needsEdit) {
      throw ApiException(
        current?.lastBusinessError ??
            'Операцию нужно исправить перед отправкой.',
      );
    }
    throw SyncQueuedException(queueId: operation.id, requiresReview: true);
  }

  Future<SyncQueuedException> _queuedExceptionForInitialFailure(
    QueuedSyncOperation operation,
    DioException error,
  ) async {
    final queue = syncQueueServiceFuture;
    final updated =
        queue == null
            ? null
            : await (await queue).recordInitialFailure(operation.id, error);
    return SyncQueuedException(
      queueId: operation.id,
      requiresReview: updated?.status == SyncOperationStatuses.conflict,
      message: updated?.lastBusinessError,
    );
  }

  Future<void> _deletePreparedOperation(QueuedSyncOperation? operation) async {
    if (operation == null || syncQueueServiceFuture == null) {
      return;
    }
    await (await syncQueueServiceFuture!).delete(operation.id);
  }

  Future<void> _persistCreatedStage(
    QueuedSyncOperation operation,
    int entryId,
  ) async {
    final queue = syncQueueServiceFuture;
    if (queue == null) {
      return;
    }
    await (await queue).replaceDraftPayload(
      operation.id,
      payload: {
        ...operation.payload,
        'stage': 'created',
        'created_entry_id': entryId,
      },
      attachments: operation.attachments,
    );
  }

  Future<ConstructionJournalEntryModel> approveEntry(int entryId) async {
    return _entryAction('/journal-entries/$entryId/approve', const {});
  }

  Future<ConstructionJournalEntryModel> rejectEntry(
    int entryId,
    String reason,
  ) async {
    return _entryAction('/journal-entries/$entryId/reject', {'reason': reason});
  }

  Future<String> exportJournal({
    required int journalId,
    required String dateFrom,
    required String dateTo,
  }) async {
    try {
      return await _requestExport(
        '/construction-journals/$journalId/export/ks6',
        {'format': 'pdf', 'date_from': dateFrom, 'date_to': dateTo},
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось сформировать экспорт журнала.',
      );
    }
  }

  Future<String> exportDailyReport(int entryId) async {
    try {
      return await _requestExport(
        '/journal-entries/$entryId/export/daily-report',
        const {},
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось сформировать дневной отчет.',
      );
    }
  }

  Future<String> _requestExport(
    String endpoint,
    Map<String, dynamic> payload,
  ) async {
    final response = await _dio.post(
      endpoint,
      data: payload,
      options: Options(headers: {'Idempotency-Key': _newIdempotencyKey()}),
    );
    var state = _extractMap(MobileApiResponse.payload(response.data));
    final exportId = _requiredString(state, 'id');

    for (
      var attempt = 0;
      attempt < 150 &&
          state['status'] != 'completed' &&
          state['status'] != 'failed';
      attempt++
    ) {
      final statusResponse = await _dio.get(
        '/construction-journal-exports/$exportId',
      );
      state = _extractMap(MobileApiResponse.payload(statusResponse.data));
      if (state['status'] != 'completed' && state['status'] != 'failed') {
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }

    if (state['status'] == 'completed') {
      return _requiredString(state, 'url');
    }
    if (state['status'] == 'failed') {
      throw ApiException(
        state['error_code'] == 'export_too_large'
            ? 'Для выбранного периода слишком много записей. Сократите период выгрузки.'
            : 'Не удалось подготовить файл.',
      );
    }
    throw const ApiException(
      'Подготовка файла заняла слишком много времени. Повторите проверку позже.',
    );
  }

  Future<ConstructionJournalEntryModel> _entryAction(
    String path,
    Map<String, dynamic> body,
  ) async {
    try {
      final response = await _dio.post(path, data: body);
      return ConstructionJournalEntryModel.fromJson(
        _extractMap(MobileApiResponse.payload(response.data)),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось выполнить действие по записи.',
      );
    }
  }

  Map<String, dynamic> _extractMap(dynamic payload) {
    if (payload is Map<String, dynamic>) {
      return payload;
    }

    if (payload is Map) {
      return payload.map((key, value) => MapEntry(key.toString(), value));
    }

    throw const FormatException(
      'Construction journal response must be an object.',
    );
  }

  List<Map<String, dynamic>> _extractList(dynamic payload) {
    if (payload is! List) {
      throw const FormatException(
        'Construction journal response must be a list.',
      );
    }

    return payload.map((item) {
      if (item is Map<String, dynamic>) {
        return item;
      }

      if (item is Map) {
        return item.map((key, value) => MapEntry(key.toString(), value));
      }

      throw const FormatException(
        'Construction journal response list must contain objects.',
      );
    }).toList();
  }

  String _requiredString(Map<String, dynamic> payload, String key) {
    final value = payload[key]?.toString().trim() ?? '';
    if (value.isEmpty) {
      throw FormatException(
        'Construction journal response field "$key" is required.',
      );
    }

    return value;
  }

  String _newIdempotencyKey() {
    final random = Random.secure();
    final entropy =
        List<int>.generate(
          4,
          (_) => random.nextInt(1 << 32),
        ).map((value) => value.toRadixString(16).padLeft(8, '0')).join();

    return 'journal-${DateTime.now().microsecondsSinceEpoch}-$entropy';
  }

  Map<String, dynamic> _wirePayload(Map<String, dynamic> payload) {
    final wire = Map<String, dynamic>.from(payload);
    for (final key in const [
      'queue_scope',
      'stage',
      'created_entry_id',
      'submit_intent',
      'journal_id',
      'entry_id',
      'create_idempotency_key',
      'confirm',
      'confirmed',
      'act',
      'acting',
      'force',
      'override',
      'skip_readiness',
      'skip_confirmation',
      'available_to_act',
    ]) {
      wire.remove(key);
    }
    return wire;
  }

  void _rethrowKnown(Object error) {
    if (error is ApiException || error is FormatException) {
      throw error;
    }
  }

  int? _paginationValue(dynamic value, {bool allowZero = false}) {
    final parsed = switch (value) {
      int number => number,
      String text => int.tryParse(text),
      _ => null,
    };
    return parsed != null && (allowZero ? parsed >= 0 : parsed > 0)
        ? parsed
        : null;
  }
}
