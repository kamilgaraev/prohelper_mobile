import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_retry_schedule.dart';

void main() {
  final now = DateTime.utc(2026, 9, 27, 17, 40);

  test('повторяет текущую очередь после истечения задержки', () {
    final operations = [
      _operation('other', nextAttemptAt: now.add(const Duration(seconds: 10))),
      _operation('current', nextAttemptAt: now.add(const Duration(minutes: 3))),
      _operation('current', nextAttemptAt: now.add(const Duration(minutes: 1))),
    ];

    expect(
      nextSyncRetryDelay(operations, scope: 'current', now: now),
      const Duration(minutes: 3),
    );
  });

  test('просроченную очередь повторяет без частого опроса', () {
    final operations = [
      _operation(
        'current',
        nextAttemptAt: now.subtract(const Duration(seconds: 5)),
      ),
      _operation('current', status: SyncOperationStatuses.needsEdit),
    ];

    expect(
      nextSyncRetryDelay(operations, scope: 'current', now: now),
      const Duration(seconds: 30),
    );
  });

  test('не планирует повтор для чужих и заблокированных операций', () {
    final operations = [
      _operation('other'),
      _operation('current', status: SyncOperationStatuses.conflict),
      _operation('current'),
    ];

    expect(nextSyncRetryDelay(operations, scope: 'current', now: now), isNull);
  });

  test('конфликт смены сохраняет таймер независимой заявки', () {
    final operations = [
      _shift(status: SyncOperationStatuses.conflict),
      _shift(
        operationType: 'record_fuel',
        endpoint: '/machinery-operations/fuel-issues',
      ),
      _materialRequest(nextAttemptAt: now.add(const Duration(minutes: 1))),
    ];

    expect(
      nextSyncRetryDelay(operations, scope: 'current', now: now),
      const Duration(minutes: 1),
    );
  });

  test('выбирает самый ранний повтор среди голов доступных групп', () {
    final operations = [
      _shift(nextAttemptAt: now.add(const Duration(minutes: 3))),
      _shift(
        operationType: 'record_fuel',
        endpoint: '/machinery-operations/fuel-issues',
      ),
      _materialRequest(nextAttemptAt: now.add(const Duration(minutes: 1))),
      _materialRequest(),
    ];

    expect(
      nextSyncRetryDelay(operations, scope: 'current', now: now),
      const Duration(minutes: 1),
    );
  });

  test('не ставит таймер, если перед заявкой есть неизвестная зависимость', () {
    final operations = [
      _shift(status: SyncOperationStatuses.conflict),
      _operation('current'),
      _materialRequest(),
    ];

    expect(nextSyncRetryDelay(operations, scope: 'current', now: now), isNull);
  });

  test('таймер учитывает независимую заявку после неизвестной команды', () {
    final operations = [
      _operation(
        'current',
        status: SyncOperationStatuses.conflict,
      )..payloadJson = jsonEncode({'queue_scope': 'current', 'project_id': 15}),
      _materialRequest(projectId: 15),
      _materialRequest(
        projectId: 16,
        nextAttemptAt: now.add(const Duration(minutes: 2)),
      ),
    ];

    expect(
      nextSyncRetryDelay(operations, scope: 'current', now: now),
      const Duration(minutes: 2),
    );
  });

  test(
    'ставит таймер только для подтверждённого повтора отправленной команды',
    () {
      final legacy = _shift(
        status: SyncOperationStatuses.sending,
        operationType: 'create_shift_report',
      );
      final idempotent = _shift(status: SyncOperationStatuses.sending);

      expect(nextSyncRetryDelay([legacy], scope: 'current', now: now), isNull);
      expect(
        nextSyncRetryDelay([idempotent], scope: 'current', now: now),
        const Duration(seconds: 30),
      );
    },
  );
}

QueuedSyncOperation _operation(
  String scope, {
  String status = SyncOperationStatuses.queued,
  DateTime? nextAttemptAt,
}) {
  return QueuedSyncOperation()
    ..moduleSlug = 'legacy'
    ..operationType = 'unknown'
    ..method = 'POST'
    ..endpoint = '/legacy'
    ..status = status
    ..payloadJson = jsonEncode({'queue_scope': scope})
    ..nextAttemptAt = nextAttemptAt;
}

QueuedSyncOperation _shift({
  String status = SyncOperationStatuses.queued,
  String operationType = 'start_shift',
  String endpoint = '/machinery-operations/shift-reports',
  DateTime? nextAttemptAt,
}) =>
    _operation('current', status: status, nextAttemptAt: nextAttemptAt)
      ..moduleSlug = 'machinery_operations'
      ..operationType = operationType
      ..endpoint = endpoint
      ..payloadJson = jsonEncode({
        'queue_scope': 'current',
        if (operationType != 'create_shift_report') 'idempotency_key': 'shift',
        if (operationType == 'record_fuel') 'shift_report_id': 42,
      });

QueuedSyncOperation _materialRequest({
  DateTime? nextAttemptAt,
  int? projectId,
}) =>
    _operation('current', nextAttemptAt: nextAttemptAt)
      ..moduleSlug = 'site_requests'
      ..operationType = 'create_site_request'
      ..endpoint = '/site-requests'
      ..payloadJson = jsonEncode({
        'queue_scope': 'current',
        if (projectId != null) 'project_id': projectId,
        'request_type': 'material_request',
        'idempotency_key': 'material-request',
      });
