import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/network/mobile_api_response.dart';
import 'service_credit_models.dart';
import 'document_processing_models.dart';

final organizationServicesRepositoryProvider =
    Provider<OrganizationServicesRepository>((ref) {
      return OrganizationServicesRepository(ref.read(dioProvider));
    });

class OrganizationServicesRepository {
  OrganizationServicesRepository(this._dio);
  final Dio _dio;

  Future<ServiceCreditsBalance> fetchCreditsBalance() async {
    final response = await _dio.get('/ai-assistant/credits/balance');
    return ServiceCreditsBalance.fromJson(_asMap(_unwrapData(response.data)));
  }

  Future<ServiceCreditsPage<Map<String, dynamic>>> fetchCreditHistory({
    int page = 1,
  }) async {
    final response = await _dio.get(
      '/ai-assistant/credits/history',
      queryParameters: {'page': page},
    );
    final parsed = MobileApiResponse.list(response.data);
    final current = _intValue(parsed.meta['current_page']);
    final last = _intValue(parsed.meta['last_page']);
    return ServiceCreditsPage(
      items: parsed.data,
      nextPage: current > 0 && current < last ? current + 1 : null,
      total: _intValue(parsed.meta['total']),
    );
  }

  Future<String?> purchaseCredits({int? pack, String? packId}) async {
    final response = await _dio.post(
      '/ai-assistant/credits/purchase',
      data: {'pack_id': packId ?? 'ai-credits-$pack'},
    );
    final payload = _asMap(_unwrapData(response.data));
    return payload['confirmation_url']?.toString();
  }

  Future<DocumentProcessingStatus> fetchDocumentProcessing({
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      '/ai-assistant/rag/status',
      cancelToken: cancelToken,
    );
    return DocumentProcessingStatus.fromJson(
      _asMap(_unwrapData(response.data)),
    );
  }

  Future<DocumentProcessingBudget> fetchDocumentBudget() async {
    final response = await _dio.get('/ai-assistant/documents/settings');
    return DocumentProcessingBudget.fromJson(
      _asMap(_unwrapData(response.data)),
    );
  }

  Future<DocumentProcessingBudget> approveDocumentBudget({
    required bool enabled,
    required String scope,
    required int limitMinor,
  }) async {
    if (!['new', 'archive'].contains(scope) ||
        limitMinor < 0 ||
        limitMinor > 1000000000) {
      throw const ApiException('Проверьте период и лимит распознавания.');
    }
    final response = await _dio.put(
      '/ai-assistant/documents/settings',
      data: {
        'enabled': enabled,
        'scope': scope,
        'limit_minor': limitMinor,
        'confirmed': true,
      },
    );
    return DocumentProcessingBudget.fromJson(
      _asMap(_unwrapData(response.data)),
    );
  }

  dynamic _unwrapData(dynamic response) {
    return MobileApiResponse.payload(response);
  }

  Map<String, dynamic> _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }

    if (value is Map) {
      return value.map((key, item) => MapEntry(key.toString(), item));
    }

    return const <String, dynamic>{};
  }

  int _intValue(dynamic value) {
    if (value is int) {
      return value;
    }

    if (value is num) {
      return value.toInt();
    }

    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}
