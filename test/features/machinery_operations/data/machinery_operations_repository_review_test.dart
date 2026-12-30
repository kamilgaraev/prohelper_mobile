import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_order.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/machinery_operations/data/machinery_operations_repository.dart';
import 'package:prohelpers_mobile/features/machinery_operations/domain/machinery_action.dart';

void main() {
  test(
    'review mutations use dedicated POST endpoints without replay headers',
    () async {
      final adapter = _CaptureAdapter();
      final repository = MachineryOperationsRepository(
        Dio()..httpClientAdapter = adapter,
      );

      await repository.approveShiftReport(71);
      await repository.rejectShiftReport(72, '  Нет показаний  ');

      expect(adapter.requests, hasLength(2));
      expect(
        adapter.requests[0].path,
        '/machinery-operations/shift-reports/71/approve',
      );
      expect(adapter.requests[0].method, 'POST');
      expect(
        adapter.requests[0].headers.containsKey('Idempotency-Key'),
        isFalse,
      );
      expect(adapter.requests[0].data, isNull);
      expect(
        adapter.requests[1].path,
        '/machinery-operations/shift-reports/72/reject',
      );
      expect(adapter.requests[1].data, {'reason': 'Нет показаний'});
      expect(
        adapter.requests[1].headers.containsKey('Idempotency-Key'),
        isFalse,
      );
    },
  );

  test('reject refuses empty reason before sending request', () async {
    final adapter = _CaptureAdapter();
    final repository = MachineryOperationsRepository(
      Dio()..httpClientAdapter = adapter,
    );

    await expectLater(
      repository.rejectShiftReport(72, '  '),
      throwsA(isA<FormatException>()),
    );
    expect(adapter.requests, isEmpty);
  });

  test('related shift mutations wait before the first POST', () async {
    final adapter = _CaptureAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    final store = _MemoryQueueStore();
    final queue = SyncQueueService(store: store, dio: dio);
    final repository = MachineryOperationsRepository(
      dio,
      syncQueueServiceFuture: Future.value(queue),
    );
    await queue.enqueue(
      const SyncQueueDraft(
        moduleSlug: 'machinery_operations',
        operationType: 'finish_shift',
        method: 'POST',
        endpoint: '/machinery-operations/shift-reports/71/finish',
        payload: {
          'idempotency_key': 'earlier-finish',
          queuedMachineryAssetIdField: 15,
          'queue_project_id': 9,
        },
      ),
    );

    await expectLater(
      repository.executeAction(
        SubmitShiftAction(
          15,
          shiftId: 71,
          projectId: 9,
          idempotencyKey: 'queued-submit',
        ),
      ),
      throwsA(isA<SyncQueuedException>()),
    );
    await expectLater(
      repository.createShiftReport(
        assetId: 15,
        projectId: 9,
        reportDate: '2026-09-28',
        actualHours: 3,
        fuelConsumed: 10,
        workDescription: '  Разработка грунта  ',
      ),
      throwsA(isA<SyncQueuedException>()),
    );

    expect(adapter.requests, isEmpty);
    final operations = await store.all();
    final submit = operations.singleWhere(
      (operation) => operation.operationType == 'submit_shift',
    );
    expect(submit.endpoint, '/machinery-operations/shift-reports/71/submit');
    expect(submit.attemptCount, 0);
    expect(submit.payload, containsPair('idempotency_key', 'queued-submit'));
    expect(submit.payload, containsPair(queuedMachineryAssetIdField, 15));
    expect(submit.payload, containsPair('queue_project_id', 9));
    final report = operations.singleWhere(
      (operation) => operation.operationType == 'create_shift_report',
    );
    expect(report.endpoint, '/machinery-operations/shift-reports');
    expect(report.attemptCount, 0);
    expect(report.payload, containsPair('idempotency_key', isNotEmpty));
    final expectedReport = {
      'asset_id': 15,
      'project_id': 9,
      'report_date': '2026-09-28',
      'actual_hours': 3,
      'fuel_consumed': 10,
      'work_description': 'Разработка грунта',
    };
    for (final entry in expectedReport.entries) {
      expect(report.payload, containsPair(entry.key, entry.value));
    }

    await repository.executeAction(
      SubmitShiftAction(
        16,
        shiftId: 72,
        projectId: 9,
        idempotencyKey: 'independent-submit',
      ),
    );
    final sent = adapter.requests.single;
    expect(sent.path, '/machinery-operations/shift-reports/72/submit');
    expect(sent.headers['Idempotency-Key'], 'independent-submit');
    expect(sent.data, {'idempotency_key': 'independent-submit'});
    expect(await store.all(), hasLength(3));
  });
}

class _CaptureAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString('{"success":true}', 200);
  }
}

class _MemoryQueueStore extends Fake implements SyncQueueStore {
  final _operations = <int, QueuedSyncOperation>{};
  var _nextId = 1;

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    if (operation.id == Isar.autoIncrement) operation.id = _nextId++;
    _operations[operation.id] = operation;
    return operation;
  }

  @override
  Future<List<QueuedSyncOperation>> all() async => _operations.values.toList();

  @override
  Future<QueuedSyncOperation?> get(int id) async => _operations[id];

  @override
  Future<void> delete(int id) async => _operations.remove(id);
}
