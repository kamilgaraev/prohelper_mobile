import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/procurement/data/procurement_model.dart';
import 'package:prohelpers_mobile/features/procurement/data/procurement_repository.dart';

import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_upload.dart';

import '../procurement_test_data.dart';

void main() {
  test('fetches procurement summary with project filter', () async {
    late RequestOptions request;
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
    dio.httpClientAdapter = _JsonAdapter((options) {
      request = options;
      return _responseData(procurementSummaryJson());
    });

    final repository = ProcurementRepository(dio);
    final summary = await repository.fetchSummary(projectId: 9);

    expect(request.method, 'GET');
    expect(request.path, '/procurement/summary');
    expect(request.queryParameters['project_id'], 9);
    expect(summary.purchaseOrders.single.orderNumber, 'PO-61');
  });

  test(
    'fetches paginated request and order lists with project and filters',
    () async {
      final requests = <RequestOptions>[];
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _JsonAdapter((options) {
        requests.add(options);
        final item =
            options.path.endsWith('purchase-requests')
                ? procurementPurchaseRequestJson()
                : procurementPurchaseOrderJson();
        return _responseData({
          'items': [item],
          'meta': {'current_page': 2, 'last_page': 4, 'total': 71},
        });
      });

      final repository = ProcurementRepository(dio);
      final requestPage = await repository.fetchPurchaseRequests(
        projectId: 52,
        page: 2,
        status: 'pending',
        query: ' PR- ',
      );
      final orderPage = await repository.fetchPurchaseOrders(
        projectId: 52,
        page: 2,
        status: 'confirmed',
        query: ' PO- ',
      );

      expect(requests[0].path, '/procurement/purchase-requests');
      expect(requests[0].queryParameters, {
        'project_id': 52,
        'status': 'pending',
        'q': 'PR-',
        'page': 2,
        'per_page': 20,
      });
      expect(requestPage.items.single.requestNumber, 'PR-12');
      expect(requestPage.total, 71);
      expect(requestPage.hasMore, isTrue);
      expect(requests[1].path, '/procurement/purchase-orders');
      expect(requests[1].queryParameters['status'], 'confirmed');
      expect(orderPage.items.single.orderNumber, 'PO-61');
      expect(orderPage.currentPage, 2);
    },
  );

  test(
    'creates a purchase request with linked site request and line items',
    () async {
      late RequestOptions request;
      late Map<String, dynamic> payload;
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _JsonAdapter((options) {
        request = options;
        payload = Map<String, dynamic>.from(options.data as Map);
        return _responseData({'item': procurementPurchaseRequestJson()});
      });

      final created = await ProcurementRepository(dio).createPurchaseRequest({
        'site_request_id': 31,
        'budget_currency': 'RUB',
        'lines': [
          {'name': 'Бетон М300', 'quantity': 5, 'unit': 'м3'},
        ],
      });

      expect(request.method, 'POST');
      expect(request.path, '/procurement/purchase-requests');
      expect(payload['site_request_id'], 31);
      expect((payload['lines'] as List).single['name'], 'Бетон М300');
      expect(created.requestNumber, 'PR-12');
    },
  );

  test('fetches purchase order detail', () async {
    late RequestOptions request;
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
    dio.httpClientAdapter = _JsonAdapter((options) {
      request = options;
      return _responseData(procurementOrderDetailJson());
    });

    final repository = ProcurementRepository(dio);
    final detail = await repository.fetchOrder(61);

    expect(request.path, '/procurement/purchase-orders/61');
    expect(detail.order.items.single.remainingQuantity, 3);
    expect(detail.warehouses.single.name, 'Основной склад');
  });

  test(
    'sends receive materials with explicit warehouse date and items',
    () async {
      late RequestOptions request;
      late Map<String, dynamic> payload;
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _JsonAdapter((options) {
        request = options;
        payload = Map<String, dynamic>.from(options.data as Map);
        return _responseData(
          procurementPurchaseOrderJson(
            status: 'partially_delivered',
            receivedQuantity: 5,
            remainingQuantity: 0,
          ),
        );
      });

      final repository = ProcurementRepository(dio);
      final order = await repository.receiveMaterials(
        orderId: 61,
        warehouseId: 44,
        receiptDate: ' 2026-05-22 ',
        items: const [
          ProcurementReceiveItemPayload(
            itemId: 701,
            quantityReceived: 3,
            price: 80000,
          ),
        ],
        notes: ' Принята первая часть ',
      );

      expect(request.method, 'POST');
      expect(request.path, '/procurement/purchase-orders/61/receive-materials');
      expect(payload['warehouse_id'], 44);
      expect(payload['receipt_date'], '2026-05-22');
      expect(payload['notes'], 'Принята первая часть');
      expect((payload['items'] as List).single['item_id'], 701);
      expect(
        payload['idempotency_key'],
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(request.headers['Idempotency-Key'], payload['idempotency_key']);
      expect(order.remainingQuantity, 0);
    },
  );

  test('sends comments and approval decisions with trimmed comments', () async {
    final requests = <RequestOptions>[];
    final payloads = <Map<String, dynamic>>[];
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
    dio.httpClientAdapter = _JsonAdapter((options) {
      requests.add(options);
      payloads.add(Map<String, dynamic>.from(options.data as Map));

      if (options.path.contains('/purchase-orders/')) {
        return _responseData(procurementPurchaseOrderJson());
      }

      return _responseData(procurementApprovalJson(status: 'approved'));
    });

    final repository = ProcurementRepository(dio);
    await repository.addOrderComment(
      orderId: 61,
      comment: ' Поставка подтверждена ',
    );
    final approved = await repository.approveApproval(
      id: 21,
      comment: ' Согласовано ',
    );

    expect(requests.first.path, '/procurement/purchase-orders/61/comments');
    expect(payloads.first['comment'], 'Поставка подтверждена');
    expect(requests.last.path, '/procurement/approvals/21/approve');
    expect(payloads.last['comment'], 'Согласовано');
    expect(approved.status, 'approved');
  });

  test('rejects empty write inputs before network call', () async {
    var calls = 0;
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
    dio.httpClientAdapter = _JsonAdapter((options) {
      calls++;
      return _responseData(procurementPurchaseOrderJson());
    });

    final repository = ProcurementRepository(dio);

    expect(
      () => repository.addOrderComment(orderId: 61, comment: '   '),
      throwsArgumentError,
    );
    expect(
      () => repository.rejectApproval(id: 21, comment: '   '),
      throwsArgumentError,
    );
    expect(
      () => repository.receiveMaterials(
        orderId: 61,
        warehouseId: 44,
        receiptDate: '   ',
        items: const [
          ProcurementReceiveItemPayload(
            itemId: 701,
            quantityReceived: 3,
            price: 80000,
          ),
        ],
      ),
      throwsArgumentError,
    );
    expect(calls, 0);
  });

  test(
    'rejects a purchase receipt when scope changes while opening the queue',
    () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'))
        ..httpClientAdapter = _JsonAdapter((_) => fail('Unexpected POST'));
      final store = _MemorySyncQueueStore();
      var scope = '1:2:session';
      final pendingQueue = Completer<SyncQueueService>();
      final repository = ProcurementRepository(
        dio,
        syncQueueServiceFuture: pendingQueue.future,
        currentAttachmentScope: () => scope,
      );

      final receipt = repository.receiveMaterials(
        orderId: 61,
        warehouseId: 44,
        receiptDate: '2026-05-22',
        items: const [
          ProcurementReceiveItemPayload(
            itemId: 701,
            quantityReceived: 3,
            price: 80000,
          ),
        ],
      );
      scope = '1:3:other-session';
      pendingQueue.complete(
        SyncQueueService(store: store, dio: dio, currentScope: () => scope),
      );

      await expectLater(receipt, throwsA(isA<ApiException>()));
      expect(await store.all(), isEmpty);
    },
  );

  test(
    'persists a purchase receipt with its original passport before the first POST',
    () async {
      const receiptKey = '501d272010c7415da81c2445109309cf';
      final directory = await Directory.systemTemp.createTemp(
        'purchase-receipt-',
      );
      addTearDown(() async {
        await for (final file in directory.list()) {
          await file.delete();
        }
        await directory.delete();
      });
      final passport = await File(
        '${directory.path}/picked.pdf',
      ).writeAsString('purchase-passport');
      final store = _MemorySyncQueueStore();
      String? firstSavedStatus;
      final sent = <({String path, String? key, String body})>[];
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _ReceiptAdapter((options, stream) async {
        final form = options.data as FormData;
        final body = utf8.decode(
          await stream.expand((chunk) => chunk).toList(),
        );
        sent.add((
          path: options.path,
          key: options.headers['Idempotency-Key'] as String?,
          body: body.replaceAll(form.boundary, '{boundary}'),
        ));
        if (sent.length == 1) {
          firstSavedStatus = (await store.all()).singleOrNull?.status;
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.receiveTimeout,
          );
        }
        return _responseData(
          procurementPurchaseOrderJson(
            status: 'partially_delivered',
            receivedQuantity: 3,
            remainingQuantity: 2,
          ),
        );
      });
      SyncQueueService newQueue() => SyncQueueService(
        store: store,
        dio: dio,
        currentScope: () => '1:2:session',
        stageQueuedAttachment:
            (attachment, _, _) async =>
                (await File(
                  attachment.path,
                ).copy('${directory.path}/staged')).path,
        materializeAttachment: (attachment, _) async => attachment.path,
        deleteQueuedAttachment:
            (attachment) async => File(attachment.path).delete(),
      );
      final repository = ProcurementRepository(
        dio,
        syncQueueServiceFuture: Future.value(newQueue()),
      );

      await expectLater(
        repository.receiveMaterials(
          orderId: 61,
          warehouseId: 44,
          projectId: 19,
          receiptDate: '2026-05-22',
          operationKey: receiptKey,
          items: [
            ProcurementReceiveItemPayload(
              itemId: 701,
              quantityReceived: 3,
              price: 80000,
              incomingControl: const {'complete': true},
              incomingControlFiles: [
                IncomingControlUpload(
                  path: passport.path,
                  kind: 'quality_document',
                  originalFilename: 'original-passport.pdf',
                  metadata: const {'document_number': 'P-61'},
                ),
              ],
            ),
          ],
        ),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      final attachment = queued.attachments.single;
      expect(firstSavedStatus, SyncOperationStatuses.sending);
      expect(queued.payload['idempotency_key'], receiptKey);
      expect(attachment.encrypted, true);
      expect(attachment.path, isNot(passport.path));
      await passport.delete();
      expect((await newQueue().retryQueuedOperations()).successCount, 1);
      expect(await store.all(), isEmpty);
      expect(await File(attachment.path).exists(), false);

      final [first, retry] = sent;
      expect(first.path, '/procurement/purchase-orders/61/receive-materials');
      expect(first.key, receiptKey);
      expect(
        first.body,
        contains('name="items[0][incoming_control][complete]"'),
      );
      expect(
        first.body,
        contains(
          'name="items[0][incoming_control][files][0][document_number]"',
        ),
      );
      expect(
        first.body,
        contains('name="items[0][incoming_control][files][0][file]"'),
      );
      expect(first.body, contains('filename="original-passport.pdf"'));
      expect(first.body, contains('purchase-passport'));
      expect(retry, first);
    },
  );
}

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.handler);

  final Map<String, dynamic> Function(RequestOptions options) handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(handler(options)),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

class _ReceiptAdapter implements HttpClientAdapter {
  _ReceiptAdapter(this.handler);

  final Future<Map<String, dynamic>> Function(
    RequestOptions options,
    Stream<Uint8List> stream,
  )
  handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    jsonEncode(await handler(options, requestStream!)),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

class _MemorySyncQueueStore implements SyncQueueStore {
  final _operations = <int, QueuedSyncOperation>{};
  var _nextId = 1;

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    if (operation.id == Isar.autoIncrement) {
      operation.id = _nextId++;
    }
    _operations[operation.id] = operation;
    return operation;
  }

  @override
  Future<List<QueuedSyncOperation>> all() async {
    final operations = _operations.values.toList();
    operations.sort((left, right) => left.createdAt.compareTo(right.createdAt));
    return operations;
  }

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) async => all();

  @override
  Future<QueuedSyncOperation?> get(int id) async => _operations[id];

  @override
  Future<void> delete(int id) async {
    _operations.remove(id);
  }
}

Map<String, dynamic> _responseData(Map<String, dynamic> data) {
  return {'success': true, 'message': null, 'data': data};
}
