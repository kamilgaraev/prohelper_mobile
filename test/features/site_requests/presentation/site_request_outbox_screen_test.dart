import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/site_request_creation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_provider.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_store.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_outbox_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_outbox_screen.dart';
import 'package:prohelpers_mobile/features/sync/domain/pending_sync_provider.dart';
import 'package:prohelpers_mobile/features/sync/presentation/pending_sync_screen.dart';

final _scope = siteRequestOutboxScope('7:10:session-a', 37)!;
final _activeScope = StateProvider<SiteRequestOutboxScope?>((ref) => _scope);
const _title = 'Материалы для объекта';
const _retry = 'Повторить сохранение';

void main() {
  for (final status in [
    SyncOperationStatuses.queued,
    SyncOperationStatuses.permissionDenied,
  ]) {
    testWidgets('общая очередь открывает повтор заявки со статусом $status', (
      tester,
    ) async {
      final harness = _Harness(tester, operation: _operation(status));
      await harness.open(tester, fromQueue: true);
      await tester.tap(find.text(_title));
      await tester.pumpAndSettle();

      await tester.tap(find.text(_retry));
      await tester.pumpAndSettle();

      final request = harness.requests.single;
      expect(request.path, '/site-requests');
      expect(request.headers['Idempotency-Key'], 'original-key');
      expect(request.data['project_id'], _scope.projectId);
      expect(harness.store.operations, isEmpty);
      expect(find.text('Черновик на сервере'), findsOneWidget);
      expect(find.text('Открыть заявку'), findsOneWidget);
      await harness.close(tester);
    });
  }

  testWidgets('сомнительный ответ скрывает повтор сохранения', (tester) async {
    final harness = _Harness(
      tester,
      operation: _operation(SyncOperationStatuses.queued),
      acknowledge: false,
    );
    await harness.open(tester);
    await tester.tap(find.text(_retry));
    await tester.pumpAndSettle();

    expect(harness.requests, hasLength(1));
    expect(
      harness.store.operations.single.status,
      SyncOperationStatuses.conflict,
    );
    expect(find.text(_retry), findsNothing);
    expect(
      find.textContaining('Сохранение на сервере не подтверждено'),
      findsOneWidget,
    );
  });

  testWidgets('смена объекта при проверке связи отменяет повтор', (
    tester,
  ) async {
    final verification = Completer<bool>();
    final harness = _Harness(
      tester,
      operation: _operation(SyncOperationStatuses.permissionDenied),
      verifyOnline: () => verification.future,
    );
    await harness.open(tester);
    await tester.tap(find.text(_retry));
    await tester.pump();
    expect(find.text(_retry), findsNothing);
    expect(find.text('Повторяем сохранение…'), findsOneWidget);

    harness.container
        .read(_activeScope.notifier)
        .state = siteRequestOutboxScope(_scope.owner, 38);
    await tester.pump();
    verification.complete(true);
    await tester.pumpAndSettle();

    expect(harness.requests, isEmpty);
    expect(harness.store.operations.single.attemptCount, 0);
    expect(find.text(_title), findsNothing);
    expect(find.text(_retry), findsNothing);
  });

  testWidgets('ошибка подготовки повтора оставляет заявку в очереди', (
    tester,
  ) async {
    final harness = _Harness(
      tester,
      operation: _operation(SyncOperationStatuses.permissionDenied),
      verifyOnline: () async => throw StateError('internal diagnostic'),
    );
    await harness.open(tester);
    await tester.tap(find.text(_retry));
    await tester.pumpAndSettle();

    expect(harness.requests, isEmpty);
    expect(harness.store.operations.single.attemptCount, 0);
    expect(find.text(_retry).hitTestable(), findsOneWidget);
    expect(find.textContaining('internal diagnostic'), findsNothing);
    expect(find.textContaining('Попробуйте'), findsOneWidget);
  });

  testWidgets('повтор сохраняет порядок заявок в очереди', (tester) async {
    final harness = _Harness(
      tester,
      operation: _operation(SyncOperationStatuses.permissionDenied),
    );
    harness.store.operations.insert(
      0,
      _operation(SyncOperationStatuses.queued)..id = 41,
    );
    await harness.open(tester);
    await tester.tap(find.text(_retry));
    await tester.pumpAndSettle();

    expect(harness.requests, isEmpty);
    expect(harness.store.operations.map((entry) => entry.id), [41, 42]);
    expect(
      find.textContaining('более ранние заявки в очереди'),
      findsOneWidget,
    );
  });

  testWidgets('истёкшая квитанция исчезает без события очереди', (
    tester,
  ) async {
    final harness = _Harness(tester);
    final createdAt = tester.binding.clock.now().subtract(
      SiteRequestCreationReceipt.retention - const Duration(seconds: 10),
    );
    await harness.store.acknowledgeSiteRequest(
      _scope,
      SiteRequestCreationReceipt(
        operationId: 42,
        serverId: 88,
        createdAt: createdAt,
        serverStatus: 'draft',
      ),
    );
    await harness.open(tester);
    expect(find.text('Открыть заявку'), findsOneWidget);

    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();

    expect(find.text('Открыть заявку'), findsNothing);
  });
}

QueuedSyncOperation _operation(String status) =>
    QueuedSyncOperation.fromDraft(
        SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'create_site_request',
          method: 'POST',
          endpoint: '/site-requests',
          payload: {
            'project_id': _scope.projectId,
            'queue_scope': _scope.owner,
            'request_type': 'material_request',
            'idempotency_key': 'original-key',
            'title': _title,
          },
        ),
        createdAt: DateTime(2026, 12, 1),
      )
      ..id = 42
      ..status = status;

class _Harness {
  _Harness(
    WidgetTester tester, {
    QueuedSyncOperation? operation,
    bool acknowledge = true,
    Future<bool> Function()? verifyOnline,
  }) : store = _Store([if (operation != null) operation]) {
    final dio = Dio(BaseOptions(baseUrl: 'https://test.invalid'));
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          requests.add(request);
          handler.resolve(
            Response<dynamic>(
              requestOptions: request,
              statusCode: 201,
              data: {
                'data': {
                  if (acknowledge) 'id': 88,
                  'project_id': _scope.projectId,
                  'status': 'draft',
                },
              },
            ),
          );
        },
      ),
    );
    final queue = SyncQueueService(
      dio: dio,
      store: store,
      currentScope: () => _scope.owner,
      verifyOnline: verifyOnline,
      now: tester.binding.clock.now,
    );
    container = ProviderContainer(
      overrides: [
        syncQueueServiceProvider.overrideWith((ref) => queue),
        currentSiteRequestOutboxScopeProvider.overrideWith(
          (ref) => ref.watch(_activeScope),
        ),
        pendingSyncProvider.overrideWith(
          (ref) => _PendingSyncNotifier(ref, store),
        ),
      ],
    );
    addTearDown(() {
      if (!_closed) container.dispose();
    });
    addTearDown(dio.close);
  }

  final _Store store;
  final requests = <RequestOptions>[];
  late final ProviderContainer container;
  var _closed = false;

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    _closed = true;
    container.dispose();
    await tester.pump();
  }

  Future<void> open(WidgetTester tester, {bool fromQueue = false}) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home:
              fromQueue
                  ? const PendingSyncScreen()
                  : SiteRequestOutboxScreen(scope: _scope, operationId: 42),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

class _PendingSyncNotifier extends PendingSyncNotifier {
  _PendingSyncNotifier(super.ref, this.store);

  final _Store store;

  @override
  Future<void> load() async =>
      state = PendingSyncState(operations: [...store.operations]);
}

class _Store implements SiteRequestReceiptStore {
  _Store(this.operations);

  final List<QueuedSyncOperation> operations;
  final receipts = <SiteRequestCreationReceipt>[];

  @override
  Future<void> acknowledgeSiteRequest(
    SiteRequestOutboxScope scope,
    SiteRequestCreationReceipt receipt,
  ) async {
    await delete(receipt.operationId);
    receipts.add(receipt);
  }

  @override
  Future<List<SiteRequestCreationReceipt>> siteRequestReceipts(
    SiteRequestOutboxScope scope,
    DateTime now,
  ) async {
    return receipts
        .where(
          (receipt) => receipt.createdAt
              .add(SiteRequestCreationReceipt.retention)
              .isAfter(now),
        )
        .toList();
  }

  @override
  Future<void> clearSiteRequestReceipts(String owner) async => receipts.clear();

  @override
  Future<List<QueuedSyncOperation>> all() async => [...operations];

  @override
  Future<List<QueuedSyncOperation>> due(DateTime now) async => all();

  @override
  Future<QueuedSyncOperation?> get(int id) async =>
      operations.where((operation) => operation.id == id).firstOrNull;

  @override
  Future<void> delete(int id) async =>
      operations.removeWhere((operation) => operation.id == id);

  @override
  Future<QueuedSyncOperation> put(QueuedSyncOperation operation) async {
    final index = operations.indexWhere((item) => item.id == operation.id);
    operations[index] = operation;
    return operation;
  }
}
