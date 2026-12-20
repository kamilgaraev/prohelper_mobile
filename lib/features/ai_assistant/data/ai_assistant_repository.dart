import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/network/dio_client.dart';
import '../../../core/network/mobile_api_response.dart';
import 'ai_assistant_models.dart';
import 'ai_assistant_document_models.dart';

final aiAssistantRepositoryProvider = Provider<AiAssistantRepository>((ref) {
  return AiAssistantRepository(ref.read(dioProvider));
});

class AiAssistantRepository {
  AiAssistantRepository(this._dio);
  final Dio _dio;

  Future<AiCreditsBalanceModel> fetchCreditsBalance() async {
    final response = await _dio.get('/ai-assistant/credits/balance');
    return AiCreditsBalanceModel.fromJson(_asMap(_unwrapData(response.data)));
  }

  Future<AiAssistantPage<Map<String, dynamic>>> fetchCreditHistory({
    int page = 1,
  }) async {
    final response = await _dio.get(
      '/ai-assistant/credits/history',
      queryParameters: {'page': page},
    );
    final parsed = MobileApiResponse.list(response.data);
    final current = _intValue(parsed.meta['current_page']);
    final last = _intValue(parsed.meta['last_page']);
    return AiAssistantPage(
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

  Future<AiDocumentProcessingStatus> fetchDocumentProcessing({
    CancelToken? cancelToken,
  }) async {
    final response = await _dio.get(
      '/ai-assistant/rag/status',
      cancelToken: cancelToken,
    );
    return AiDocumentProcessingStatus.fromJson(
      _asMap(_unwrapData(response.data)),
    );
  }

  Future<AiDocumentBudget> fetchDocumentBudget() async {
    final response = await _dio.get('/ai-assistant/documents/settings');
    return AiDocumentBudget.fromJson(_asMap(_unwrapData(response.data)));
  }

  Future<AiDocumentBudget> approveDocumentBudget({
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
    return AiDocumentBudget.fromJson(_asMap(_unwrapData(response.data)));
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
