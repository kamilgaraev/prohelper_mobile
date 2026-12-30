import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/network/mobile_api_response.dart';
import '../../../core/storage/cached_entity_codec.dart';
import '../../../core/sync/sync_queue_draft.dart';
import '../../../core/sync/field_attachment_contract.dart';
import '../../../core/sync/sync_queue_provider.dart';
import '../../../core/sync/sync_queue_repository.dart';
import '../../../core/sync/sync_queue_service.dart';
import '../../auth/domain/auth_provider.dart';
import 'incoming_control_model.dart';
import 'incoming_control_offline_store.dart';
import 'incoming_control_upload.dart';

final incomingControlRepositoryProvider = Provider<IncomingControlRepository>((
  ref,
) {
  return IncomingControlRepository(
    ref.read(dioProvider),
    syncQueueServiceFuture: ref.read(syncQueueServiceProvider.future),
    currentAttachmentScope:
        () => attachmentScopeForAuth(ref.read(authProvider)),
    offlineStore: ref.read(incomingControlOfflineStoreProvider),
  );
});

class IncomingControlNotReadyException extends ApiException {
  const IncomingControlNotReadyException(super.message);
}

class IncomingControlCreatePermissionException extends ApiException {
  const IncomingControlCreatePermissionException()
    : super(
        'Недостаточно прав на создание входного контроля. Запросите доступ и обновите правила.',
      );
}

class IncomingControlRepository extends SyncQueueAwareRepository {
  IncomingControlRepository(
    this._dio, {
    Future<SyncQueueService>? syncQueueServiceFuture,
    String? Function()? currentAttachmentScope,
    IncomingControlOfflineStore? offlineStore,
  }) : _offlineStore = offlineStore,
       super(
         syncQueueServiceFuture,
         currentAttachmentScope: currentAttachmentScope,
       );
  final Dio _dio;
  final IncomingControlOfflineStore? _offlineStore;
  static const endpoint = '/quality-control/incoming-controls';

  Future<IncomingControlPage> fetchPage({
    required int projectId,
    int page = 1,
    String? status,
    String? search,
    String? sourceType,
    String? dateFrom,
    String? dateTo,
  }) async {
    final trimmedSearch = search?.trim();
    final query = <String, dynamic>{
      'project_id': projectId,
      'page': page,
      'per_page': 30,
      if (status != null) 'status': status,
      if (trimmedSearch != null && trimmedSearch.isNotEmpty)
        'search': trimmedSearch,
      if (sourceType != null) 'source_type': sourceType,
      if (dateFrom != null) 'date_from': dateFrom,
      if (dateTo != null) 'date_to': dateTo,
    };
    final cache = await _offlineStore?.open('incoming_control_list', projectId);
    try {
      final response = await _dio.get(endpoint, queryParameters: query);
      final pulledAt = DateTime.now().toUtc();
      final result = MobileApiResponse.list(response.data);
      final lastPage =
          int.tryParse(result.meta['last_page']?.toString() ?? '') ?? page;
      final items = result.data
          .map(IncomingControlModel.fromJson)
          .toList(growable: false);
      if (items.any((item) => item.projectId != projectId)) {
        throw const FormatException('Журнал содержит записи другого объекта.');
      }
      cache?.ensureCurrent();
      await cache?.write(query, {
        'last_page': lastPage,
        'items': [
          for (final item in items)
            {
              'id': item.id,
              'project_id': item.projectId,
              'version': item.version,
              'number': item.number,
              'material': {'name': item.materialName},
              'status': item.status,
              'batch_number': item.text('batch_number'),
              'accepted_quantity': item.data['accepted_quantity'],
              'presented_quantity': item.data['presented_quantity'],
            },
        ],
      }, pulledAt);
      return IncomingControlPage(items, page: page, lastPage: lastPage);
    } on DioException catch (error) {
      final failure = ApiException.fromDio(error);
      if (isIncomingControlAccessDenied(failure)) {
        await cache?.invalidate();
      } else if (cache != null && isSnapshotOffline(failure)) {
        final saved = await cache.read(query);
        if (saved != null) {
          final items = incomingMaps(
            saved.data['items'],
          ).map(IncomingControlModel.fromJson).toList(growable: false);
          if (items.every((item) => item.projectId == projectId)) {
            return IncomingControlPage(
              items,
              page: page,
              lastPage: saved.data['last_page'] as int,
              cachedAt: saved.pulledAt,
            );
          }
        }
        throw const ApiException(
          'Для этих фильтров нет сохранённой страницы. Подключитесь к интернету и обновите журнал.',
        );
      }
      throw failure;
    }
  }

  Future<IncomingControlReferences> fetchReferences(int projectId) async {
    try {
      final response = await _dio.get(
        '$endpoint/references',
        queryParameters: {'project_id': projectId},
      );
      return IncomingControlReferences(
        MobileApiResponse.dataMap(response.data),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<IncomingControlReferences> fetchReceivingReferences(
    int projectId,
  ) async {
    try {
      final response = await _dio.get(
        '$endpoint/readiness',
        queryParameters: {'project_id': projectId},
      );
      final readiness = MobileApiResponse.dataMap(response.data);
      if (readiness['required'] == true && readiness['ready'] != true) {
        final issues = (readiness['issues'] as List? ?? [])
            .whereType<String>()
            .join(' ');
        throw IncomingControlNotReadyException(
          issues.isEmpty
              ? 'Входной контроль обязателен, но объект ещё не готов к приёмке.'
              : issues,
        );
      }
      if (readiness['required'] == false) {
        return IncomingControlReferences({
          'policy': {'enabled': false},
          'permissions': const {},
          'readiness': readiness,
        });
      }
      if (readiness['required'] != true) {
        throw const FormatException(
          'Сервер не подтвердил правила приёмки объекта.',
        );
      }
      if (incomingMap(readiness['permissions'])['create'] != true) {
        throw const IncomingControlCreatePermissionException();
      }
      final references = await fetchReferences(projectId);
      if (!references.can('create')) {
        throw const IncomingControlCreatePermissionException();
      }
      if (!references.enabled) {
        throw const IncomingControlNotReadyException(
          'Правила приёмки изменились. Обновите данные и повторите попытку.',
        );
      }
      return references;
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<void> updatePolicy(
    int projectId, {
    required bool enabled,
    required bool mandatoryDocuments,
    required bool requireBatchNumber,
  }) async {
    try {
      await _dio.put(
        '$endpoint/policy',
        data: {
          'project_id': projectId,
          'enabled': enabled,
          'mandatory_documents': mandatoryDocuments,
          'require_batch_number': requireBatchNumber,
        },
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<IncomingControlModel> fetch(int id) async {
    try {
      final response = await _dio.get('$endpoint/$id');
      return IncomingControlModel.fromJson(
        MobileApiResponse.dataMap(response.data),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<List<Map<String, dynamic>>> fetchHistory(int id) async {
    try {
      final response = await _dio.get('$endpoint/$id/history');
      return MobileApiResponse.dataList(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<Map<String, dynamic>> fetchDependencies(int id) async {
    try {
      final response = await _dio.get('$endpoint/$id/dependencies');
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(error);
    }
  }

  Future<IncomingControlModel> returnMaterials(
    IncomingControlModel record, {
    required double quantity,
    required String reason,
    required String idempotencyKey,
  }) => _save('$endpoint/${record.id}/return', 'return_incoming_control', {
    'project_id': record.projectId,
    'expected_version': record.version,
    'idempotency_key': idempotencyKey,
    'quantity': quantity,
    'reason': reason.trim(),
  }, record: record);

  Future<IncomingControlModel> create(
    Map<String, dynamic> values, {
    required String idempotencyKey,
    List<IncomingControlUpload> files = const [],
  }) => _save(endpoint, 'create_incoming_control', {
    ...values,
    'idempotency_key': idempotencyKey,
  }, files: files);

  Future<Map<String, dynamic>> createExecutiveDocument(
    IncomingControlModel record, {
    required int documentSetId,
    required String idempotencyKey,
  }) async {
    final target = '$endpoint/${record.id}/executive-document';
    final payload = {
      'project_id': record.projectId,
      'document_set_id': documentSetId,
      'expected_version': record.version,
      'idempotency_key': idempotencyKey,
    };
    final scope = (await syncQueueServiceFuture)?.currentScope;
    final response = await executeOrQueue(
      request:
          () => _dio.post(
            target,
            data: payload,
            options: Options(headers: {'Idempotency-Key': idempotencyKey}),
          ),
      draft: SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: 'executive_incoming_control',
        method: 'POST',
        endpoint: target,
        payload: {...payload, if (scope != null) 'queue_scope': scope},
      ),
      businessMessage:
          'Не удалось передать журнал в исполнительную документацию.',
    );
    return MobileApiResponse.dataMap(response.data);
  }

  Future<IncomingControlModel> decide(
    IncomingControlModel record,
    Map<String, dynamic> values, {
    required String idempotencyKey,
    List<IncomingControlUpload> files = const [],
  }) => _save(
    '$endpoint/${record.id}/decision',
    'decide_incoming_control',
    {
      ...values,
      'project_id': record.projectId,
      'expected_version': record.version,
      'idempotency_key': idempotencyKey,
    },
    files: files,
    record: record,
  );

  Future<IncomingControlModel> revoke(
    IncomingControlModel record, {
    required String reason,
    required String idempotencyKey,
  }) {
    return _save('$endpoint/${record.id}/revoke', 'revoke_incoming_control', {
      'project_id': record.projectId,
      'expected_version': record.version,
      'reason': reason.trim(),
      'idempotency_key': idempotencyKey,
    }, record: record);
  }

  Future<IncomingControlModel> revise(
    IncomingControlModel record,
    Map<String, dynamic> values, {
    required String idempotencyKey,
    List<IncomingControlUpload> files = const [],
  }) => _save(
    '$endpoint/${record.id}/revise',
    'revise_incoming_control',
    {
      ...values,
      'project_id': record.projectId,
      'expected_version': record.version,
      'idempotency_key': idempotencyKey,
    },
    files: files,
    record: record,
  );

  Future<IncomingControlModel> _save(
    String path,
    String operation,
    Map<String, dynamic> payload, {
    List<IncomingControlUpload> files = const [],
    IncomingControlModel? record,
  }) async {
    final key = payload['idempotency_key'].toString();
    final materialId = record?.materialId;
    final warehouseId = record?.warehouseId;
    final scope =
        captureAttachmentScope() ??
        (files.isEmpty ? (await syncQueueServiceFuture)?.currentScope : null);
    final wirePayload =
        files.isEmpty ? payload : flattenIncomingControlFields(payload);
    final attachments = <SyncAttachmentRef>[];
    for (var index = 0; index < files.length; index++) {
      final prefix = 'files[$index]';
      wirePayload.addAll(files[index].fields(prefix));
      attachments.add(files[index].attachment(prefix));
    }
    final response = await executeWithDurableAttachments(
      request:
          () async => _dio.post(
            path,
            data:
                files.isEmpty
                    ? wirePayload
                    : await incomingControlMultipart(wirePayload, attachments),
            options: Options(headers: {'Idempotency-Key': key}),
          ),
      draft: SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: operation,
        method: 'POST',
        endpoint: path,
        payload: {
          ...wirePayload,
          if (scope != null) 'queue_scope': scope,
          if (materialId != null) 'queue_material_id': materialId,
          if (warehouseId != null) 'queue_warehouse_id': warehouseId,
        },
        attachments: attachments,
      ),
      businessMessage: 'Не удалось сохранить входной контроль.',
      expectedScope: scope,
    );
    return IncomingControlModel.fromJson(
      MobileApiResponse.dataMap(response.data),
    );
  }

  Future<void> attach(
    IncomingControlModel record,
    String path, {
    required String idempotencyKey,
    String kind = 'inspection_photo',
    Map<String, String> metadata = const {},
  }) async {
    final target = '$endpoint/${record.id}/attachments';
    final filename = path.replaceAll('\\', '/').split('/').last;
    final payload = <String, dynamic>{
      ...metadata,
      'project_id': record.projectId,
      'idempotency_key': idempotencyKey,
      'kind': kind,
    };
    final scope = captureAttachmentScope();
    await executeWithDurableAttachments(
      request:
          () async => _dio.post(
            target,
            data: FormData.fromMap({
              ...payload,
              'file': await MultipartFile.fromFile(path, filename: filename),
            }),
            options: Options(headers: {'Idempotency-Key': idempotencyKey}),
          ),
      draft: SyncQueueDraft(
        moduleSlug: 'quality_control',
        operationType: 'attach_incoming_control',
        method: 'POST',
        endpoint: target,
        payload: {
          ...payload,
          queuedAttachmentVersionField: record.version,
          if (scope != null) 'queue_scope': scope,
        },
        attachments: [
          SyncAttachmentRef(field: 'file', path: path, filename: filename),
        ],
      ),
      businessMessage: 'Не удалось сохранить фотографию контроля.',
      expectedScope: scope,
    );
  }
}
