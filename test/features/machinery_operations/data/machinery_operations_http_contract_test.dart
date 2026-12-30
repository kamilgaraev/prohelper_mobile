import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:isar/isar.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_provider.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/machinery_operations/data/machinery_operations_model.dart';
import 'package:prohelpers_mobile/features/machinery_operations/data/machinery_operations_repository.dart';
import 'package:prohelpers_mobile/features/machinery_operations/domain/machinery_action.dart';
import 'package:prohelpers_mobile/features/machinery_operations/domain/machinery_operations_provider.dart';
import 'package:prohelpers_mobile/features/machinery_operations/presentation/widgets/machinery_sync_status_panel.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/data/projects_repository.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';

void main() {
  test(
    'first machinery POST is durable and a late timeout stays with its owner',
    () async {
      final store = _MemorySyncQueueStore();
      final dio = Dio(BaseOptions(baseUrl: 'https://mobile-api.test'));
      final started = Completer<RequestOptions>();
      final releaseResponse = Completer<void>();
      const formerOwner = '6:10:session-a';
      const newOwner = '7:11:session-b';
      const key = 'finish-durable-00045';
      var owner = formerOwner;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) async {
            started.complete(options);
            await releaseResponse.future;
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.receiveTimeout,
              ),
            );
          },
        ),
      );
      final queue = SyncQueueService(
        store: store,
        dio: dio,
        currentScope: () => owner,
      );
      final repository = MachineryOperationsRepository(
        dio,
        syncQueueServiceFuture: Future.value(queue),
        currentAttachmentScope: () => owner,
      );
      final creation = repository.executeAction(
        FinishShiftAction(
          10,
          shiftId: 45,
          projectId: 30,
          actualHours: 8,
          fuelConsumed: 0,
          meterEnd: 200,
          postShiftInspection: const {'result': 'serviceable'},
          idempotencyKey: key,
        ),
      );
      final outcome = creation.then<Object?>(
        (_) => null,
        onError: (Object error) => error,
      );
      final request = await started.future;
      final savedBeforeResponse = await store.all();
      owner = newOwner;
      releaseResponse.complete();
      final error = await outcome;

      expect(savedBeforeResponse.single.payload['queue_scope'], formerOwner);
      expect(savedBeforeResponse.single.payload['idempotency_key'], key);
      expect(request.headers['Idempotency-Key'], key);
      expect(await queue.forCurrentOwner(), isEmpty);
      expect(
        (await store.all()).map(
          (operation) => operation.payload['queue_scope'],
        ),
        everyElement(formerOwner),
      );
      expect(error, isA<ApiException>());
    },
  );

  testWidgets('queue panel follows owner, organization and project', (
    tester,
  ) async {
    const activeOwner = '6:10:session-a';
    const newOrganization = '6:11:session-b';
    const newUser = '7:10:session-c';
    var owner = activeOwner;
    final adapter = _ContractAdapter(
      (_) => _jsonResponse({
        'errors': {
          'actual_hours': ['Проверьте фактические часы.'],
        },
      }, 422),
    );
    final dio = _dio(adapter);
    final store = _MemorySyncQueueStore();
    final queue = SyncQueueService(
      store: store,
      dio: dio,
      currentScope: () => owner,
    );
    final ownerProvider = StateProvider((_) => activeOwner);
    final projects = ProjectsNotifier(ProjectsRepository(dio));
    final container = ProviderContainer(
      overrides: [
        machineryOwnerScopeProvider.overrideWith(
          (ref) => ref.watch(ownerProvider),
        ),
        machineryOperationsRepositoryProvider.overrideWithValue(
          _EmptyMachineryRepository(),
        ),
        syncQueueServiceProvider.overrideWith((_) => queue),
        projectsProvider.overrideWith((_) => projects),
      ],
    );
    addTearDown(container.dispose);
    Project project(int id) =>
        Project()
          ..serverId = id
          ..name = 'Объект $id';
    var shiftId = 40;
    Future<QueuedSyncOperation> seed(String label, {int? projectId}) async {
      final id = shiftId++;
      final operation = await queue.enqueue(
        SyncQueueDraft(
          moduleSlug: 'machinery_operations',
          operationType: 'finish_shift',
          method: 'POST',
          endpoint: '/machinery-operations/shift-reports/$id/finish',
          payload: {
            'idempotency_key': 'test-finish-shift-$id',
            'queue_machinery_asset_id': id,
            if (projectId != null) 'queue_project_id': projectId,
          },
        ),
      );
      operation.lastBusinessError = label;
      await queue.update(operation);
      return operation;
    }

    final active = await seed('Текущий объект', projectId: 30);
    await seed('Другой объект', projectId: 31);
    await seed('Объект не известен');
    owner = newOrganization;
    await seed('Другая организация', projectId: 30);
    owner = newUser;
    await seed('Другой пользователь', projectId: 30);
    owner = activeOwner;
    projects.selectProject(project(30));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: MachinerySyncStatusPanel()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Текущий объект'), findsOneWidget);
    expect(find.text('Другой объект'), findsNothing);
    expect(find.text('Объект не известен'), findsNothing);
    expect(find.text('Другая организация'), findsNothing);
    expect(find.text('Другой пользователь'), findsNothing);

    await tester.tap(find.text('Повторить безопасно'));
    await tester.pumpAndSettle();
    expect(adapter.requests.single.path, active.endpoint);
    expect(find.text('Отклонено сервером'), findsOneWidget);
    expect(find.text('Проверьте фактические часы.'), findsOneWidget);

    projects.selectProject(project(31));
    await tester.pumpAndSettle();
    expect(find.text('Проверьте фактические часы.'), findsNothing);
    expect(find.text('Другой объект'), findsOneWidget);

    owner = newOrganization;
    container.read(ownerProvider.notifier).state = owner;
    projects.selectProject(project(30));
    await tester.pumpAndSettle();
    expect(find.text('Другой объект'), findsNothing);
    expect(find.text('Другая организация'), findsOneWidget);

    owner = newUser;
    container.read(ownerProvider.notifier).state = owner;
    await tester.pumpAndSettle();
    expect(find.text('Другая организация'), findsNothing);
    expect(find.text('Другой пользователь'), findsOneWidget);

    projects.clearSelection();
    await tester.pumpAndSettle();
    expect(find.text('Синхронизация'), findsNothing);
  });

  test('a late machinery rejection never enters a new context', () async {
    final response = Completer<Map<String, dynamic>?>();
    final repository = _PendingMachineryRepository(response.future);
    final notifier = MachineryOperationsNotifier(repository);
    final container = ProviderContainer(
      overrides: [machineryOperationsProvider.overrideWith((_) => notifier)],
    );
    addTearDown(container.dispose);
    container.listen(machineryOperationsProvider, (_, _) {});
    const owner = '6:10:session-a';
    notifier.syncContext(owner: owner, projectId: 30);
    final result = notifier.execute(
      SubmitShiftAction(10, shiftId: 45, projectId: 30),
      throwOnFailure: true,
    );

    notifier.syncContext(owner: '6:11:session-b', projectId: 30);
    response.completeError(
      const ApiException('Отказ в старой организации.', statusCode: 422),
    );
    expect(await result, MachineryActionResult.stale);
    expect(container.read(machineryOperationsProvider).error, isNull);
  });

  test('an immediate validation error allows a corrected finish', () async {
    var accepts = false;
    final adapter = _ContractAdapter(
      (_) =>
          accepts
              ? _jsonResponse({
                'data': {'id': 45, 'status': 'completed'},
              })
              : _errorResponse(422, {}),
    );
    final dio = _dio(adapter);
    final store = _MemorySyncQueueStore();
    final repository = MachineryOperationsRepository(
      dio,
      syncQueueServiceFuture: Future.value(
        SyncQueueService(store: store, dio: dio),
      ),
    );
    FinishShiftAction finish(double hours) => FinishShiftAction(
      10,
      shiftId: 45,
      projectId: 30,
      actualHours: hours,
      fuelConsumed: 0,
      meterEnd: 200,
      postShiftInspection: const {'result': 'serviceable'},
    );

    await expectLater(
      repository.executeAction(finish(0)),
      throwsA(
        isA<ApiException>().having((error) => error.statusCode, 'status', 422),
      ),
    );
    expect(await store.all(), isEmpty);

    accepts = true;
    expect(await repository.executeAction(finish(8)), containsPair('id', 45));
    expect(adapter.requests, hasLength(2));
    expect(adapter.requests.last.data, containsPair('actual_hours', 8));
    expect(await store.all(), isEmpty);
  });

  test(
    'operator start shift sends the inspected start action to mobile API',
    () async {
      final adapter = _ContractAdapter(
        (request) => _jsonResponse({
          'success': true,
          'data': {
            'id': 81,
            'asset_id': 10,
            'project_id': 30,
            'assignment_id': 20,
            'report_date': '2026-09-28',
            'status': 'active',
            'status_label': 'Смена начата',
            'actual_hours': 0,
            'fuel_consumed': 0,
            'meter_start': 125.5,
            'available_actions': <String>[],
          },
        }, 201),
      );
      final repository = MachineryOperationsRepository(_dio(adapter));
      const key = 'operator-start-shift-00081';

      final result = await repository.executeAction(
        StartShiftAction(
          10,
          assignmentId: 20,
          projectId: 30,
          meterStart: 125.5,
          preShiftInspection: const {
            'result': 'restricted',
            'notes': 'Утечка устранена временно',
            'defects': <Map<String, dynamic>>[],
          },
          idempotencyKey: key,
        ),
      );

      expect(adapter.requests.single.method, 'POST');
      expect(
        adapter.requests.single.path,
        '/machinery-operations/shift-reports',
      );
      expect(adapter.requests.single.headers['Idempotency-Key'], key);
      final payload = adapter.requests.single.data as Map<String, dynamic>;
      expect(payload, containsPair('asset_id', 10));
      expect(payload, containsPair('project_id', 30));
      expect(payload, containsPair('assignment_id', 20));
      expect(payload, containsPair('actual_hours', 0));
      expect(payload, containsPair('fuel_consumed', 0));
      expect(payload, containsPair('meter_start', 125.5));
      expect(payload['report_date'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
      expect(payload['pre_shift_inspection'], {
        'result': 'restricted',
        'notes': 'Утечка устранена временно',
        'defects': <Map<String, dynamic>>[],
      });
      expect(result, containsPair('id', 81));
      expect(result, containsPair('status', 'active'));
    },
  );

  test(
    'fuel issue and downtime send backend field names and parse server errors',
    () async {
      final adapter = _ContractAdapter(
        (request) => _jsonResponse({
          'success': true,
          'data': {'id': request.path.endsWith('fuel-issues') ? 92 : 93},
        }, 201),
      );
      final repository = MachineryOperationsRepository(_dio(adapter));

      await repository.createFuelIssue(
        assetId: 10,
        projectId: 30,
        shiftReportId: 81,
        warehouseId: 4,
        materialId: 17,
        issuedAt: '2026-09-28T11:15:00Z',
        fuelType: ' дизель ',
        quantity: 42.5,
        unit: ' л ',
        comment: '  Заправка смены  ',
      );
      await repository.executeAction(
        RecordDowntimeAction(
          10,
          projectId: 30,
          shiftId: 81,
          reasonCode: 'breakdown',
          startedAt: DateTime.utc(2026, 9, 28, 12),
          durationMinutes: 35,
          comment: '  Осмотр механиком  ',
        ),
      );

      expect(adapter.requests.map((request) => request.path), [
        '/machinery-operations/fuel-issues',
        '/machinery-operations/downtimes',
      ]);
      expect(adapter.requests.first.method, 'POST');
      expect(adapter.requests.first.headers['Idempotency-Key'], isNotEmpty);
      expect(adapter.requests.first.data, {
        'asset_id': 10,
        'project_id': 30,
        'shift_report_id': 81,
        'warehouse_id': 4,
        'material_id': 17,
        'issued_at': '2026-09-28T11:15:00.000Z',
        'fuel_type': 'дизель',
        'quantity': 42.5,
        'unit': 'л',
        'comment': 'Заправка смены',
        'idempotency_key': adapter.requests.first.data['idempotency_key'],
      });
      expect(adapter.requests.last.data, {
        'asset_id': 10,
        'project_id': 30,
        'shift_report_id': 81,
        'reason': 'breakdown',
        'started_at': '2026-09-28T12:00:00.000Z',
        'duration_minutes': 35,
        'comment': 'Осмотр механиком',
        'idempotency_key': adapter.requests.last.data['idempotency_key'],
      });

      final validation = _ContractAdapter(
        (_) => _errorResponse(422, {
          'quantity': ['Количество должно быть больше 0.'],
        }),
      );
      await expectLater(
        MachineryOperationsRepository(_dio(validation)).createFuelIssue(
          assetId: 10,
          projectId: 30,
          shiftReportId: 81,
          warehouseId: 4,
          materialId: 17,
          issuedAt: '2026-09-28T11:15:00Z',
          fuelType: 'дизель',
          quantity: 42.5,
          unit: 'л',
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.statusCode,
            'status',
            422,
          ),
        ),
      );

      final forbidden = _ContractAdapter((_) => _errorResponse(403, null));
      await expectLater(
        MachineryOperationsRepository(_dio(forbidden)).createDowntime(
          assetId: 10,
          projectId: 30,
          reason: 'breakdown',
          startedAt: '2026-09-28T12:00:00Z',
          durationMinutes: 35,
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.statusCode,
            'status',
            403,
          ),
        ),
      );
    },
  );

  test(
    'offline finish shift acceptance persists all entered inspection values',
    () async {
      final store = _MemorySyncQueueStore();
      final failed = <RequestOptions>[];
      final firstDio = Dio(
        BaseOptions(baseUrl: 'https://mobile-api.test/api/v1/mobile'),
      )..httpClientAdapter = _OfflineAdapter(failed);
      const key = 'operator-finish-shift-replay-00045';
      final queue = SyncQueueService(
        store: store,
        dio: firstDio,
        now: () => DateTime(2026, 9, 28),
      );
      final repository = MachineryOperationsRepository(
        firstDio,
        syncQueueServiceFuture: Future.value(queue),
      );
      final action = FinishShiftAction(
        10,
        shiftId: 45,
        projectId: 30,
        actualHours: 7.5,
        fuelConsumed: 12.25,
        meterEnd: 142.75,
        postShiftInspection: const {
          'result': 'restricted',
          'notes': 'Небольшая утечка',
          'defects': <Map<String, dynamic>>[],
        },
        idempotencyKey: key,
      );

      await expectLater(
        repository.executeAction(action),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      expect(queued.operationType, 'finish_shift');
      expect(queued.endpoint, '/machinery-operations/shift-reports/45/finish');
      final expectedWireData = <String, dynamic>{
        'actual_hours': 7.5,
        'fuel_consumed': 12.25,
        'meter_end': 142.75,
        'post_shift_inspection': {
          'result': 'restricted',
          'notes': 'Небольшая утечка',
          'defects': <Map<String, dynamic>>[],
        },
        'idempotency_key': key,
      };
      expect(failed.single.data, expectedWireData);
      expect(queued.payload['queue_machinery_asset_id'], 10);
      expect(queued.payload['queue_project_id'], 30);
      for (final entry in expectedWireData.entries) {
        expect(queued.payload[entry.key], entry.value);
      }
      expect(failed.single.headers['Idempotency-Key'], key);
    },
  );

  test(
    'queued operator shift keeps its idempotency key when replayed',
    () async {
      final store = _MemorySyncQueueStore();
      final failed = <RequestOptions>[];
      final firstDio = Dio(
        BaseOptions(baseUrl: 'https://mobile-api.test/api/v1/mobile'),
      )..httpClientAdapter = _OfflineAdapter(failed);
      const key = 'operator-shift-replay-key-00081';
      final queue = SyncQueueService(
        store: store,
        dio: firstDio,
        now: () => DateTime(2026, 9, 28),
      );
      final repository = MachineryOperationsRepository(
        firstDio,
        syncQueueServiceFuture: Future.value(queue),
      );

      await expectLater(
        repository.executeAction(
          StartShiftAction(
            10,
            assignmentId: 20,
            projectId: 30,
            meterStart: 125.5,
            preShiftInspection: const {'result': 'serviceable'},
            idempotencyKey: key,
          ),
        ),
        throwsA(isA<SyncQueuedException>()),
      );

      final queued = (await store.all()).single;
      expect(queued.payload['idempotency_key'], key);
      expect(failed.single.headers['Idempotency-Key'], key);

      final replayRequests = <RequestOptions>[];
      final result =
          await SyncQueueService(
            store: store,
            dio: _successDio(replayRequests),
            now: () => DateTime(2026, 9, 28, 0, 5),
          ).retryDueOperations();

      expect(result.successCount, 1);
      expect(replayRequests.single.path, '/machinery-operations/shift-reports');
      expect(replayRequests.single.headers['Idempotency-Key'], key);
      expect(
        (replayRequests.single.data as Map<String, dynamic>)['idempotency_key'],
        key,
      );
      expect(await store.all(), isEmpty);
    },
  );

  for (final action in [
    FinishShiftAction(
      10,
      shiftId: 45,
      projectId: 30,
      actualHours: 8,
      fuelConsumed: 0,
      meterEnd: 200,
      postShiftInspection: const {'result': 'serviceable'},
      idempotencyKey: 'queued-finish-shift',
    ),
    CompleteMaintenanceAction(
      10,
      orderId: 45,
      projectId: 30,
      completionComment: 'Готово',
      idempotencyKey: 'queued-maintenance',
    ),
  ]) {
    test(
      'в очереди ${action.operationType} ждёт только та же техника',
      () async {
        final store = _MemorySyncQueueStore();
        final failed = <RequestOptions>[];
        final replayed = <RequestOptions>[];
        var now = DateTime.utc(2026, 9, 28);
        final dio = Dio(
          BaseOptions(baseUrl: 'https://mobile-api.test/api/v1/mobile'),
        )..httpClientAdapter = _OfflineAdapter(failed);
        final queue = SyncQueueService(store: store, dio: dio, now: () => now);
        final repository = MachineryOperationsRepository(
          dio,
          syncQueueServiceFuture: Future.value(queue),
        );
        Future<void> queueAction(MachineryAction action) => expectLater(
          repository.executeAction(action),
          throwsA(isA<SyncQueuedException>()),
        );
        StartShiftAction start(int assetId) => StartShiftAction(
          assetId,
          assignmentId: assetId,
          projectId: 30,
          meterStart: 200,
          preShiftInspection: const {'result': 'serviceable'},
          idempotencyKey: 'queued-start-$assetId',
        );

        await queueAction(action);
        final earlier = (await store.all()).single;
        expect(earlier.payload['queue_project_id'], 30);
        earlier.status = SyncOperationStatuses.conflict;
        await queue.update(earlier);
        await queueAction(start(10));
        await queueAction(start(11));

        dio.httpClientAdapter = _SuccessAdapter(replayed);
        now = now.add(const Duration(minutes: 5));
        expect((await queue.retryDueOperations()).successCount, 1);
        expect(replayed.single.headers['Idempotency-Key'], 'queued-start-11');
        expect((await store.all()).last.payload['asset_id'], 10);

        earlier.status = SyncOperationStatuses.queued;
        await queue.update(earlier);
        expect(
          (await queue.retrySelectedQueuedOperation(earlier.id)).successCount,
          1,
        );
        expect(replayed.last.headers['Idempotency-Key'], action.idempotencyKey);
        expect(replayed.last.data, failed.first.data);
      },
    );
  }
}

class _PendingMachineryRepository extends MachineryOperationsRepository {
  _PendingMachineryRepository(this.response) : super(Dio());

  final Future<Map<String, dynamic>?> response;

  @override
  Future<Map<String, dynamic>?> executeAction(MachineryAction action) =>
      response;
}

class _EmptyMachineryRepository extends MachineryOperationsRepository {
  _EmptyMachineryRepository() : super(Dio());

  @override
  Future<List<MachineryAssetModel>> fetchAssets({int? projectId}) async => [];

  @override
  Future<List<MachineryShiftReportModel>> fetchShiftReports({
    int? projectId,
  }) async => [];

  @override
  Future<List<MachineryMaintenanceOrderModel>> fetchMaintenanceOrders({
    int? projectId,
  }) async => [];
}

Dio _dio(_ContractAdapter adapter) =>
    Dio(BaseOptions(baseUrl: 'https://mobile-api.test/api/v1/mobile'))
      ..httpClientAdapter = adapter;

ResponseBody _jsonResponse(dynamic data, [int status = 200]) =>
    ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

ResponseBody _errorResponse(int status, dynamic errors) => _jsonResponse({
  'success': false,
  'message': 'Ошибка запроса',
  'errors': errors,
}, status);

class _ContractAdapter implements HttpClientAdapter {
  _ContractAdapter(this.respond);

  final ResponseBody Function(RequestOptions request) respond;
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
    return respond(options);
  }
}

class _OfflineAdapter implements HttpClientAdapter {
  _OfflineAdapter(this.requests);

  final List<RequestOptions> requests;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.connectionError,
    );
  }
}

Dio _successDio(List<RequestOptions> requests) =>
    Dio(BaseOptions(baseUrl: 'https://mobile-api.test/api/v1/mobile'))
      ..httpClientAdapter = _SuccessAdapter(requests);

class _SuccessAdapter implements HttpClientAdapter {
  _SuccessAdapter(this.requests);

  final List<RequestOptions> requests;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return _jsonResponse({
      'success': true,
      'data': {'id': 81},
    }, 201);
  }
}

class _MemorySyncQueueStore implements SyncQueueStore {
  final Map<int, QueuedSyncOperation> _operations = {};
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
  Future<List<QueuedSyncOperation>> due(DateTime now) async =>
      _operations.values
          .where(
            (operation) =>
                operation.status == SyncOperationStatuses.queued &&
                (operation.nextAttemptAt == null ||
                    !operation.nextAttemptAt!.isAfter(now)),
          )
          .toList();

  @override
  Future<QueuedSyncOperation?> get(int id) async => _operations[id];

  @override
  Future<void> delete(int id) async => _operations.remove(id);
}
