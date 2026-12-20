import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/features/organization_services/data/document_processing_models.dart';
import 'package:prohelpers_mobile/features/organization_services/data/organization_services_repository.dart';

void main() {
  test(
    'loads actor coverage and confirms exact owner OCR budget contract',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio(
        BaseOptions(baseUrl: 'https://api.example.test/api/v1/mobile'),
      );
      dio.httpClientAdapter = _Adapter((request) {
        requests.add(request);
        final data =
            request.path.endsWith('/status')
                ? {
                  'document_coverage': {
                    'total': 4,
                    'ready': 2,
                    'ocr_required': 1,
                    'pending': 1,
                    'total_pages': 10,
                    'ocr_completed_pages': 3,
                  },
                  'archive_scan': {
                    'expected_file_count': 12,
                    'scanned_file_count': 8,
                    'processing': true,
                  },
                  'can_manage_document_settings': true,
                }
                : {
                  'enabled': true,
                  'scope': 'archive',
                  'limit_minor': 2550,
                  'reserved_minor': 100,
                  'spent_minor': 50,
                  'available_minor': 2400,
                };
        return _json(data);
      });
      final repository = OrganizationServicesRepository(dio);
      final statusCancelToken = CancelToken();
      final status = await repository.fetchDocumentProcessing(
        cancelToken: statusCancelToken,
      );
      final budget = await repository.fetchDocumentBudget();
      await repository.approveDocumentBudget(
        enabled: true,
        scope: 'archive',
        limitMinor: 2550,
      );
      expect(status.documentCoverage['ocr_completed_pages'], 3);
      expect(status.statusAvailable, isTrue);
      expect(requests[0].cancelToken, same(statusCancelToken));
      expect(status.archiveScan.scanned, 8);
      expect(status.canManageSettings, true);
      expect(budget.availableMinor, 2400);
      expect(requests.map((request) => request.path), [
        '/ai-assistant/rag/status',
        '/ai-assistant/documents/settings',
        '/ai-assistant/documents/settings',
      ]);
      expect(requests[1].method, 'GET');
      expect(requests[2].method, 'PUT');
      expect(requests[2].data, {
        'enabled': true,
        'scope': 'archive',
        'limit_minor': 2550,
        'confirmed': true,
      });
      await expectLater(
        repository.approveDocumentBudget(
          enabled: true,
          scope: 'organization',
          limitMinor: 10,
        ),
        throwsException,
      );
      expect(requests, hasLength(3));
    },
  );
  test(
    'unavailable status is explicit and legacy status defaults available',
    () {
      final unavailable = DocumentProcessingStatus.fromJson({
        'status_available': false,
        'source_count': null,
        'chunk_count': null,
        'coverage_complete': false,
        'eligible_known': false,
        'ready': false,
        'document_coverage': null,
        'archive_scan': null,
      });
      final legacy = DocumentProcessingStatus.fromJson(const {});

      expect(unavailable.statusAvailable, isFalse);
      expect(unavailable.documentCoverage['total'], 0);
      expect(unavailable.coverageComplete, isFalse);
      expect(legacy.statusAvailable, isTrue);
    },
  );
  test(
    'financial balance and historical entries preserve current mobile contracts',
    () async {
      final dio = Dio();
      dio.httpClientAdapter = _Adapter((request) {
        if (request.path == '/ai-assistant/credits/balance') {
          return _json({
            'available_minor': 2900,
            'billing_mode': 'shadow',
            'charging_enabled': false,
          });
        }
        expect(request.path, '/ai-assistant/credits/history');
        expect(request.queryParameters, {'page': 2});
        return ResponseBody.fromString(
          jsonEncode({
            'success': true,
            'data': [
              {'operation': 'charge', 'amount_minor': 100},
            ],
            'meta': {'current_page': 2, 'last_page': 3, 'total': 4},
          }),
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });
      final repository = OrganizationServicesRepository(dio);
      final balance = await repository.fetchCreditsBalance();
      expect(balance.available, '29.00');
      expect(balance.chargingEnabled, isFalse);
      final history = await repository.fetchCreditHistory(page: 2);
      expect(history.items.single['operation'], 'charge');
      expect(history.nextPage, 3);
    },
  );
  test('financial purchase retains its commercial pack', () async {
    final dio = Dio();
    dio.httpClientAdapter = _Adapter((request) {
      expect(request.path, '/ai-assistant/credits/purchase');
      expect(request.data, {'pack_id': 'ai-credits-5000'});
      return _json({'confirmation_url': 'https://pay.example.test/order'});
    });
    expect(
      await OrganizationServicesRepository(dio).purchaseCredits(pack: 5000),
      'https://pay.example.test/order',
    );
  });
}

ResponseBody _json(Object data) => ResponseBody.fromString(
  jsonEncode({'success': true, 'data': data}),
  200,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

class _Adapter implements HttpClientAdapter {
  _Adapter(this.handler);
  final ResponseBody Function(RequestOptions) handler;
  @override
  void close({bool force = false}) {}
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => handler(options);
}
