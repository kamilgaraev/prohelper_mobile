import 'dart:math';

import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/network/mobile_api_response.dart';
import '../../../core/sync/site_request_creation.dart';
import '../../../core/sync/sync_queue_draft.dart';
import '../../../core/sync/sync_queue_provider.dart';
import '../../../core/sync/sync_queue_repository.dart';
import '../../../core/sync/sync_queue_service.dart';
import '../../auth/domain/auth_provider.dart';
import '../domain/site_requests_scope.dart';
import 'site_request_model.dart';

final siteRequestsRepositoryProvider = Provider<SiteRequestsRepository>((ref) {
  return SiteRequestsRepository(
    ref.read(dioProvider),
    syncQueueServiceFuture: ref.read(syncQueueServiceProvider.future),
    currentAttachmentScope:
        () => attachmentScopeForAuth(ref.read(authProvider)),
  );
});

class SiteRequestsRepository extends SyncQueueAwareRepository {
  SiteRequestsRepository(
    this._dio, {
    Future<SyncQueueService>? syncQueueServiceFuture,
    String? Function()? currentAttachmentScope,
  }) : super(
         syncQueueServiceFuture,
         currentAttachmentScope: currentAttachmentScope,
       );

  final Dio _dio;

  Future<List<SiteRequestModel>> fetchSiteRequests({
    int page = 1,
    int perPage = 20,
    String? status,
    int? projectId,
    String? search,
    bool urgentOnly = false,
    int? assignedUserId,
    String? requestType,
    DateTime? requiredFrom,
    DateTime? requiredTo,
    SiteRequestsScope scope = SiteRequestsScope.all,
  }) async {
    final payloads = await fetchSiteRequestPayloads(
      page: page,
      perPage: perPage,
      status: status,
      projectId: projectId,
      search: search,
      urgentOnly: urgentOnly,
      assignedUserId: assignedUserId,
      requestType: requestType,
      requiredFrom: requiredFrom,
      requiredTo: requiredTo,
      scope: scope,
    );
    return payloads.map(SiteRequestModel.fromJson).toList();
  }

  Future<List<Map<String, dynamic>>> fetchSiteRequestPayloads({
    int page = 1,
    int perPage = 20,
    String? status,
    int? projectId,
    String? search,
    bool urgentOnly = false,
    int? assignedUserId,
    String? requestType,
    DateTime? requiredFrom,
    DateTime? requiredTo,
    SiteRequestsScope scope = SiteRequestsScope.all,
  }) async {
    try {
      final queryParams = {
        'page': page,
        'per_page': perPage,
        'scope': scope.value,
        if (status != null) 'status': status,
        if (projectId != null) 'project_id': projectId,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
        if (urgentOnly) 'urgent': 1,
        if (assignedUserId != null) 'assigned_user_id': assignedUserId,
        if (requestType != null && requestType.isNotEmpty)
          'request_type': requestType,
        if (requiredFrom != null)
          'required_from': requiredFrom.toIso8601String().split('T').first,
        if (requiredTo != null)
          'required_to': requiredTo.toIso8601String().split('T').first,
      };

      final response = await _dio.get(
        '/site-requests',
        queryParameters: queryParams,
      );

      return MobileApiResponse.dataList(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить заявки.',
      );
    }
  }

  Future<SiteRequestModel> fetchSiteRequestDetails(int id) async {
    return SiteRequestModel.fromJson(await fetchSiteRequestDetailsPayload(id));
  }

  Future<Map<String, dynamic>> fetchSiteRequestDetailsPayload(int id) async {
    try {
      final response = await _dio.get('/site-requests/$id');
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить детали заявки.',
      );
    }
  }

  Future<SiteRequestModel> createSiteRequest(Map<String, dynamic> data) async {
    final ownerScope = captureAttachmentScope();
    final payload = Map<String, dynamic>.from(data);
    final providedKey = payload['idempotency_key']?.toString();
    final idempotencyKey =
        providedKey == null || providedKey.trim().isEmpty
            ? _newIdempotencyKey()
            : providedKey;
    payload['idempotency_key'] = idempotencyKey;

    try {
      final response = await _dio.post(
        '/site-requests',
        data: payload,
        options: Options(
          headers: {'Idempotency-Key': idempotencyKey},
          extra:
              ownerScope == null
                  ? null
                  : {siteRequestCreationScopeExtra: ownerScope},
          followRedirects: false,
        ),
      );
      return _parseSiteRequestResponse(
        MobileApiResponse.payload(response.data),
      );
    } on DioException catch (error) {
      if (SyncQueueService.shouldQueueDioException(error)) {
        await queueAndThrow(
          SyncQueueDraft(
            moduleSlug: 'site_requests',
            operationType: 'create_site_request',
            method: 'POST',
            endpoint: '/site-requests',
            payload: {
              ...payload,
              if (ownerScope != null) 'queue_scope': ownerScope,
            },
          ),
          cause: error,
        );
      }

      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось создать заявку.',
      );
    }
  }

  Future<List<Map<String, dynamic>>> fetchAssignees(int requestId) async {
    try {
      final response = await _dio.get('/site-requests/$requestId/assignees');
      return MobileApiResponse.dataList(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить список исполнителей.',
      );
    }
  }

  Future<SiteRequestModel> assignSiteRequest(
    int requestId,
    int? userId,
  ) async => SiteRequestModel.fromJson(
    await assignSiteRequestPayload(requestId, userId),
  );

  Future<Map<String, dynamic>> assignSiteRequestPayload(
    int requestId,
    int? userId,
  ) async {
    final Map<String, dynamic> acknowledged;
    try {
      final response = await _dio.put(
        '/site-requests/$requestId/assignee',
        data: {'assigned_user_id': userId},
      );
      acknowledged = MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось назначить исполнителя.',
      );
    }
    if (_confirmsAssignment(acknowledged, requestId)) return acknowledged;
    try {
      final verified = await fetchSiteRequestDetailsPayload(requestId);
      if (_confirmsAssignment(verified, requestId)) return verified;
    } catch (_) {}
    throw const ApiException(
      'Сервер не подтвердил исполнителя в ответе. Обновите заявку, чтобы проверить результат.',
    );
  }

  bool _confirmsAssignment(Map<String, dynamic> payload, int requestId) {
    if (int.tryParse('${payload['id']}') != requestId ||
        !payload.containsKey('assigned_to') ||
        !payload.containsKey('assigned_user')) {
      return false;
    }
    final assignee = payload['assigned_to'];
    final user = payload['assigned_user'];
    if (assignee == null) return user == null;
    final assignedId = int.tryParse(assignee.toString());
    return assignedId != null &&
        assignedId > 0 &&
        (user == null ||
            (user is Map && int.tryParse('${user['id']}') == assignedId));
  }

  Future<List<Map<String, dynamic>>> fetchFiles(int requestId) async {
    try {
      final response = await _dio.get('/site-requests/$requestId/files');
      return MobileApiResponse.dataList(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить файлы заявки.',
      );
    }
  }

  Future<void> uploadFile(int requestId, String path, {int? projectId}) async {
    final endpoint = '/site-requests/$requestId/files';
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
        moduleSlug: 'site_requests',
        operationType: 'upload_site_request_file',
        method: 'POST',
        endpoint: endpoint,
        payload: {
          'idempotency_key': key,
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
      businessMessage: 'Не удалось загрузить файл.',
    );
  }

  Future<void> deleteFile(int requestId, int fileId) async {
    try {
      await _dio.delete('/site-requests/$requestId/files/$fileId');
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось удалить файл.',
      );
    }
  }

  String _newIdempotencyKey() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(16).toRadixString(16),
    ).join();
  }

  Future<SiteRequestModel> updateSiteRequest(
    int id,
    Map<String, dynamic> data,
  ) async {
    try {
      final response = await _dio.put('/site-requests/$id', data: data);
      return SiteRequestModel.fromJson(
        MobileApiResponse.dataMap(response.data),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось обновить заявку.',
      );
    }
  }

  Future<SiteRequestModel> updateSiteRequestGroup(
    int groupId,
    Map<String, dynamic> data,
  ) async {
    try {
      final response = await _dio.put(
        '/site-requests/groups/$groupId',
        data: data,
      );
      return _parseSiteRequestResponse(
        MobileApiResponse.payload(response.data),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось обновить группу заявок.',
      );
    }
  }

  Future<SiteRequestModel> submitSiteRequest(int id) async {
    return SiteRequestModel.fromJson(await submitSiteRequestPayload(id));
  }

  Future<Map<String, dynamic>> submitSiteRequestPayload(int id) async {
    try {
      final response = await _dio.post('/site-requests/$id/submit');
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось отправить заявку.',
      );
    }
  }

  Future<SiteRequestModel> cancelSiteRequest(int id, {String? notes}) async {
    return SiteRequestModel.fromJson(
      await cancelSiteRequestPayload(id, notes: notes),
    );
  }

  Future<Map<String, dynamic>> cancelSiteRequestPayload(
    int id, {
    String? notes,
  }) async {
    try {
      final response = await _dio.post(
        '/site-requests/$id/cancel',
        data: {if (notes != null) 'notes': notes},
      );
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось отменить заявку.',
      );
    }
  }

  Future<SiteRequestModel> completeSiteRequest(int id, {String? notes}) async {
    return SiteRequestModel.fromJson(
      await completeSiteRequestPayload(id, notes: notes),
    );
  }

  Future<Map<String, dynamic>> completeSiteRequestPayload(
    int id, {
    String? notes,
  }) async {
    try {
      final response = await _dio.post(
        '/site-requests/$id/complete',
        data: {if (notes != null) 'notes': notes},
      );
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось завершить заявку.',
      );
    }
  }

  Future<SiteRequestModel> changeSiteRequestStatus(
    int id,
    String status, {
    String? notes,
  }) async {
    return SiteRequestModel.fromJson(
      await changeSiteRequestStatusPayload(id, status, notes: notes),
    );
  }

  Future<Map<String, dynamic>> changeSiteRequestStatusPayload(
    int id,
    String status, {
    String? notes,
  }) async {
    try {
      final response = await _dio.post(
        '/site-requests/$id/status',
        data: {
          'status': status,
          if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        },
      );
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось изменить статус заявки.',
      );
    }
  }

  Future<List<Map<String, dynamic>>> fetchTemplates() async {
    try {
      final response = await _dio.get('/site-requests/templates');
      return MobileApiResponse.dataList(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить шаблоны.',
      );
    }
  }

  Future<SiteRequestModel> createFromTemplate(
    int templateId,
    int projectId,
  ) async {
    try {
      final response = await _dio.post(
        '/site-requests/from-template/$templateId',
        data: {'project_id': projectId},
      );
      return SiteRequestModel.fromJson(
        MobileApiResponse.dataMap(response.data),
      );
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось создать заявку из шаблона.',
      );
    }
  }

  Future<Map<String, dynamic>> fetchMeta() async {
    try {
      final response = await _dio.get('/site-requests/meta');
      return MobileApiResponse.dataMap(response.data);
    } on DioException catch (error) {
      throw ApiException.fromDio(
        error,
        fallbackMessage: 'Не удалось загрузить справочники.',
      );
    }
  }

  SiteRequestModel _parseSiteRequestResponse(dynamic responseData) {
    if (responseData is Map<String, dynamic>) {
      if (responseData['primary_request'] is Map<String, dynamic>) {
        return SiteRequestModel.fromJson(responseData['primary_request']);
      }

      if (responseData['requests'] is List &&
          (responseData['requests'] as List).isNotEmpty) {
        final first = (responseData['requests'] as List).first;
        if (first is Map<String, dynamic>) {
          return SiteRequestModel.fromJson(first);
        }
      }

      return SiteRequestModel.fromJson(responseData);
    }

    throw const ApiException('Не удалось обработать данные заявки.');
  }
}
