import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/sync/field_attachment_contract.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/quality_control/data/incoming_control_upload.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_repository.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_scan_model.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_summary_model.dart';

void main() {
  test(
    'loads project custody balances using server resource projection',
    () async {
      late RequestOptions request;
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'))
        ..httpClientAdapter = _JsonAdapter((options) {
          request = options;
          return {
            'success': true,
            'message': null,
            'data': [
              {
                'id': 91,
                'project_id': 52,
                'project': {'id': 52, 'name': 'Тестовый'},
                'custody_warehouse_id': 24,
                'custody_warehouse': {'id': 24, 'name': 'У прораба'},
                'responsible_user_id': 39,
                'responsible_user': {
                  'id': 39,
                  'name': 'Кладовщик проекта',
                  'email': 'worker@example.test',
                },
                'material_id': 44,
                'material': {
                  'id': 44,
                  'name': 'Цемент М500',
                  'code': 'CEM-500',
                  'measurement_unit': {
                    'id': 2,
                    'name': 'мешок',
                    'short_name': 'меш.',
                  },
                },
                'available_quantity': 7.0,
                'reserved_quantity': 1.0,
                'incoming_quantity': 0.0,
                'total_quantity': 8.0,
                'unit_price': 510.0,
                'last_movement_at': '2026-09-28 09:15:00',
              },
            ],
          };
        });

      final balances = await WarehouseRepository(
        dio,
      ).fetchCustodyBalances(projectId: 52, responsibleUserId: 39);

      expect(balances.single.projectName, 'Тестовый');
      expect(balances.single.responsibleUserName, 'Кладовщик проекта');
      expect(balances.single.materialName, 'Цемент М500');
      expect(balances.single.availableQuantity, 7);
      expect(balances.single.unit, 'меш.');
      expect(request.path, '/warehouse/custody/balances');
      expect(request.queryParameters, {
        'project_id': 52,
        'responsible_user_id': 39,
      });
    },
  );

  test(
    'write-off sends backend operation categories and idempotency key',
    () async {
      late RequestOptions request;
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _JsonAdapter((options) {
        request = options;
        return const <String, dynamic>{'success': true, 'data': {}};
      });
      final repository = WarehouseRepository(dio);

      const categories = <WarehouseWriteOffCategory, String>{
        WarehouseWriteOffCategory.loss: 'loss',
        WarehouseWriteOffCategory.damage: 'damage',
        WarehouseWriteOffCategory.disposal: 'disposal',
        WarehouseWriteOffCategory.inventoryAdjustment: 'inventory_adjustment',
      };

      for (final entry in categories.entries) {
        await repository.writeOff(
          warehouseId: 5,
          materialId: 19,
          quantity: 2,
          reason: 'Повреждение',
          operationCategory: entry.key,
        );

        final payload = Map<String, dynamic>.from(request.data as Map);
        expect(request.path, '/warehouse/operations/write-off');
        expect(payload['warehouse_id'], 5);
        expect(payload['material_id'], 19);
        expect(payload['reason'], 'Повреждение');
        expect(payload['operation_category'], entry.value);
        expect(payload['idempotency_key'], matches(RegExp(r'^[0-9a-f-]{36}$')));
        expect(request.headers['Idempotency-Key'], payload['idempotency_key']);
      }
    },
  );

  test(
    'custody issue sends the same idempotency key in body and header',
    () async {
      late RequestOptions request;
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _JsonAdapter((options) {
        request = options;
        return const <String, dynamic>{
          'success': true,
          'data': <String, dynamic>{},
        };
      });

      await WarehouseRepository(dio).issueToResponsible(
        projectId: 10,
        projectWarehouseId: 20,
        materialId: 30,
        responsibleUserId: 40,
        quantity: 2.5,
      );

      final payload = Map<String, dynamic>.from(request.data as Map);
      expect(request.path, '/warehouse/custody/issue');
      expect(payload['idempotency_key'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(request.headers['Idempotency-Key'], payload['idempotency_key']);
    },
  );

  test(
    'custody return queues the original idempotency key on network error',
    () async {
      final store = _MemorySyncQueueStore();
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _NetworkErrorAdapter();
      final repository = WarehouseRepository(
        dio,
        syncQueueServiceFuture: Future.value(
          SyncQueueService(store: store, dio: dio),
        ),
      );

      await expectLater(
        repository.returnFromResponsible(
          projectId: 10,
          custodyWarehouseId: 21,
          materialId: 30,
          quantity: 1,
        ),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      expect(queued.moduleSlug, 'warehouse');
      expect(queued.operationType, 'custody_return');
      expect(queued.endpoint, '/warehouse/custody/return');
      expect(queued.payload['idempotency_key'], isNotEmpty);
    },
  );

  for (final linked in [false, true]) {
    test(
      'manual receipt without files uses multipart with queue linked: $linked',
      () async {
        late RequestOptions request;
        final store = _MemorySyncQueueStore();
        final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
        dio.httpClientAdapter = _JsonAdapter((options) {
          request = options;
          return const <String, dynamic>{
            'success': true,
            'data': <String, dynamic>{'movement_id': 101},
          };
        });
        final queue = linked ? SyncQueueService(store: store, dio: dio) : null;

        await WarehouseRepository(
          dio,
          syncQueueServiceFuture: queue == null ? null : Future.value(queue),
        ).createReceipt(
          const WarehouseReceiptPayload(
            warehouseId: 10,
            materialId: 20,
            quantity: 2.5,
            price: 150,
            idempotencyKey: '',
            incomingControl: {'notes': 'Проверено'},
            metadata: {'invoice': 25},
            photos: <String>[],
          ),
        );

        final formData = request.data as FormData;
        final fields = Map.fromEntries(formData.fields);
        expect(fields['metadata'], '{"invoice":25}');
        expect(fields['incoming_control'], '{"notes":"Проверено"}');
        expect(fields['idempotency_key'], matches(RegExp(r'^[0-9a-f-]{36}$')));
        expect(request.headers['Idempotency-Key'], fields['idempotency_key']);
        expect(request.path, '/warehouse/operations/receipt');
        expect(await store.all(), isEmpty);
      },
    );
  }

  test('related warehouse POSTs wait and replay with staged files', () async {
    final directory = await Directory.systemTemp.createTemp('warehouse-queue-');
    addTearDown(() async {
      await for (final file in directory.list()) {
        await file.delete();
      }
      await directory.delete();
    });
    final photo = await File(
      '${directory.path}/receipt.jpg',
    ).writeAsString('photo');
    final document = await File(
      '${directory.path}/certificate.pdf',
    ).writeAsString('certificate');
    const receiptKey = '1c2a442a675f43fea361b2e082acac10';
    final requests = <RequestOptions>[];
    final photoHash = sha256.convert(utf8.encode('photo')).toString();
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'))
      ..httpClientAdapter = _JsonAdapter((request) {
        requests.add(request);
        return {
          'success': true,
          'data': switch (request.path) {
            '/warehouse/operations/transfer' => {
              'movement_out': {'id': 100},
              'movement_in': {'id': 101},
              'avg_price': 150,
            },
            '/warehouse/operations/receipt/idempotent' => {
              'movement_id': 103,
              'incoming_control_id': 44,
              'photo_gallery': [
                {
                  'id': 201,
                  'movement_id': 103,
                  'url': 'https://api.example.test/photo/201',
                  'sha256': photoHash,
                },
              ],
            },
            '/warehouse/balances/10/20/photos' => [],
            '/warehouse/balances/10/20/photos/idempotent' => [
              {
                'id': 202,
                'warehouse_id': 10,
                'material_id': 20,
                'url': 'https://api.example.test/photo/202',
                'sha256': photoHash,
              },
            ],
            _ => {'movement_id': 102},
          },
        };
      }, advertisesBalancePhotoReplay: true);
    final store = _MemorySyncQueueStore();
    var fileIndex = 0;
    final queue = SyncQueueService(
      store: store,
      dio: dio,
      currentScope: () => '6:10:warehouse-session',
      stageQueuedAttachment: (attachment, _, _) async {
        final staged = await File(
          attachment.path,
        ).copy('${directory.path}/staged-${fileIndex++}');
        return staged.path;
      },
      materializeAttachment: (attachment, _) async => attachment.path,
    );
    final repository = WarehouseRepository(
      dio,
      syncQueueServiceFuture: Future.value(queue),
    );
    await queue.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'warehouse',
        operationType: 'create_transfer',
        method: 'POST',
        endpoint: '/warehouse/operations/transfer',
        payload: {
          'from_warehouse_id': 10,
          'to_warehouse_id': 11,
          'material_id': 20,
          'quantity': 1,
          'idempotency_key': 'earlier-transfer',
        },
      ),
    );

    await expectLater(
      repository.writeOff(
        warehouseId: 10,
        materialId: 20,
        quantity: 1,
        reason: '  Повреждение  ',
        operationCategory: WarehouseWriteOffCategory.damage,
      ),
      throwsA(isA<SyncQueuedException>()),
    );
    await expectLater(
      repository.createReceipt(
        WarehouseReceiptPayload(
          warehouseId: 10,
          materialId: 20,
          quantity: 2,
          price: 150,
          idempotencyKey: receiptKey,
          photos: [photo.path],
          incomingControl: const {'notes': 'Проверено'},
          incomingControlFiles: [
            IncomingControlUpload(path: document.path, kind: 'certificate'),
          ],
        ),
      ),
      throwsA(isA<SyncQueuedException>()),
    );
    await expectLater(
      repository.uploadBalancePhotos(10, 20, [photo.path]),
      throwsA(isA<SyncQueuedException>()),
    );
    expect(requests, isEmpty);
    final operations = await store.all();
    expect(operations, hasLength(4));
    expect(
      operations.map((operation) => operation.attemptCount),
      everyElement(0),
    );
    final writeOff = operations.singleWhere(
      (operation) => operation.operationType == 'write_off',
    );
    final receipt = operations.singleWhere(
      (operation) => operation.operationType == 'create_receipt',
    );
    final upload = operations.singleWhere(
      (operation) => operation.operationType == 'upload_photos',
    );
    expect(receipt.payload['idempotency_key'], receiptKey);
    expect(receipt.attachments, hasLength(2));
    expect(upload.attachments, hasLength(1));
    for (final operation in [receipt, upload]) {
      for (final attachment in operation.attachments) {
        expect(attachment.encrypted, isTrue);
        expect(attachment.path, isNot(anyOf(photo.path, document.path)));
      }
    }
    await photo.delete();
    await document.delete();

    expect((await queue.retryQueuedOperations()).successCount, 4);
    expect(requests.map((request) => (request.method, request.path)), [
      ('POST', '/warehouse/operations/transfer'),
      ('POST', '/warehouse/operations/write-off'),
      ('POST', '/warehouse/operations/receipt/idempotent'),
      ('GET', '/warehouse/balances/10/20/photos'),
      ('POST', '/warehouse/balances/10/20/photos/idempotent'),
    ]);
    expect(
      requests[1].headers['Idempotency-Key'],
      writeOff.payload['idempotency_key'],
    );
    expect(requests[1].data, containsPair('reason', 'Повреждение'));
    expect(requests[2].headers['Idempotency-Key'], receiptKey);
    final receiptForm = requests[2].data as FormData;
    expect(
      Map.fromEntries(receiptForm.fields),
      containsPair('incoming_control[files][0][kind]', 'certificate'),
    );
    expect(receiptForm.files.map((file) => (file.key, file.value.filename)), [
      ('photos[]', 'receipt.jpg'),
      ('incoming_control[files][0][file]', 'certificate.pdf'),
    ]);
    final uploadRequest = requests[4];
    final uploadForm = uploadRequest.data as FormData;
    expect(
      uploadRequest.headers['Idempotency-Key'],
      upload.payload['idempotency_key'],
    );
    expect(
      Map.fromEntries(uploadForm.fields)['idempotency_key'],
      upload.payload['idempotency_key'],
    );
    expect(uploadForm.files.single.key, 'photos[]');
    expect(uploadForm.files.single.value.filename, 'receipt.jpg');
    expect(await store.all(), isEmpty);
  });

  test('manual transfer queues its idempotency key on network error', () async {
    final store = _MemorySyncQueueStore();
    final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
    dio.httpClientAdapter = _NetworkErrorAdapter();
    final repository = WarehouseRepository(
      dio,
      syncQueueServiceFuture: Future.value(
        SyncQueueService(store: store, dio: dio),
      ),
    );

    await expectLater(
      repository.createTransfer(
        const WarehouseTransferPayload(
          fromWarehouseId: 10,
          toWarehouseId: 11,
          materialId: 20,
          quantity: 1,
        ),
      ),
      throwsA(isA<SyncQueuedException>()),
    );

    final queued = (await store.all()).single;
    expect(queued.operationType, 'create_transfer');
    expect(queued.endpoint, '/warehouse/operations/transfer');
    expect(
      queued.payload['idempotency_key'],
      matches(RegExp(r'^[0-9a-f-]{36}$')),
    );
  });

  test(
    'project delivery receipt queues its idempotency key on network error',
    () async {
      final store = _MemorySyncQueueStore();
      final dio = Dio(BaseOptions(baseUrl: 'https://api.example.test'));
      dio.httpClientAdapter = _NetworkErrorAdapter();
      final repository = WarehouseRepository(
        dio,
        syncQueueServiceFuture: Future.value(
          SyncQueueService(store: store, dio: dio),
        ),
      );

      await expectLater(
        repository.receiveProjectMaterialDelivery(
          deliveryId: 42,
          quantity: 1.5,
          notes: 'Принято на объекте',
          projectWarehouseId: 23,
        ),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      expect(queued.operationType, 'receive_project_delivery');
      expect(queued.payload['project_warehouse_id'], 23);
      expect(
        queued.endpoint,
        '/warehouse/project-material-deliveries/42/receive',
      );
      expect(
        queued.payload['idempotency_key'],
        matches(RegExp(r'^[0-9a-f-]{36}$')),
      );
    },
  );
}

class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.handler, {this.advertisesBalancePhotoReplay = false});

  final Map<String, dynamic> Function(RequestOptions options) handler;
  final bool advertisesBalancePhotoReplay;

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
        if (advertisesBalancePhotoReplay && options.method == 'GET')
          warehouseBalancePhotoCapabilityHeader: ['v1'],
      },
    );
  }
}

class _NetworkErrorAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionError,
    );
  }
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
    return _operations.values.toList();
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
