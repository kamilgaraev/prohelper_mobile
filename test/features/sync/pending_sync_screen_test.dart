import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/providers/module_provider.dart';
import 'package:prohelpers_mobile/core/network/auth_interceptor.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/core/theme/pro_theme.dart';
import 'package:prohelpers_mobile/core/widgets/app_loading_state.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_session_identity.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_session_provider.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/sync/domain/pending_sync_provider.dart';
import 'package:prohelpers_mobile/features/sync/presentation/pending_sync_screen.dart';
import 'package:prohelpers_mobile/features/warehouse/data/warehouse_repository.dart';

import '../../helpers/mobile_integration_test_helpers.dart';

void main() {
  testWidgets('shows queued and uncertain operations with safe retry', (
    tester,
  ) async {
    final queued = _operation(
      moduleSlug: 'warehouse',
      operationType: 'create_receipt',
      status: SyncOperationStatuses.queued,
    );
    final uncertain = _operation(
      moduleSlug: 'site_requests',
      operationType: 'create_site_request',
      status: SyncOperationStatuses.conflict,
      error: SyncQueueMessages.unknownOutcome,
    );
    late _StubPendingSyncNotifier notifier;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pendingSyncProvider.overrideWith((ref) {
            notifier = _StubPendingSyncNotifier(ref, [queued, uncertain]);
            return notifier;
          }),
        ],
        child: MaterialApp(
          theme: MostTheme.lightTheme,
          home: const PendingSyncScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Не отправлено'), findsOneWidget);
    expect(find.text('Приход на склад'), findsOneWidget);
    expect(find.text('Ждёт отправки'), findsOneWidget);
    expect(find.text('Заявка с объекта'), findsOneWidget);
    expect(find.text('Нужно проверить результат'), findsOneWidget);
    expect(find.text(SyncQueueMessages.unknownOutcome), findsOneWidget);
    expect(find.textContaining('Не отправляйте её повторно'), findsOneWidget);

    await tester.tap(find.byTooltip('Повторить отправку').first);
    await tester.pump();
    expect(notifier.retryCount, 1);
  });

  for (final (module, type, path, title, action) in [
    (
      'site_requests',
      'upload_site_request_file',
      '/site-requests/84/files',
      'Заявка №84',
      'Открыть заявку',
    ),
    (
      'construction_journal',
      'upload_journal_attachment',
      '/journal-entries/84/attachments',
      'Запись журнала №84',
      'Открыть запись журнала',
    ),
  ]) {
    testWidgets('сверка старого фото: $title', (tester) async {
      final operation = QueuedSyncOperation.fromDraft(
        SyncQueueDraft(
          moduleSlug: module,
          operationType: type,
          method: 'POST',
          endpoint: path,
          payload: const {
            'queue_scope': '7:10:session-a',
            'queue_journal_id': 3,
            'queue_project_id': 10,
          },
          attachments: const [
            SyncAttachmentRef(
              field: 'file',
              path: 'local',
              filename: 'photo.jpg',
            ),
          ],
        ),
        createdAt: DateTime(2026, 9, 18, 10),
      )..status = SyncOperationStatuses.conflict;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pendingSyncProvider.overrideWith(
              (ref) => _StubPendingSyncNotifier(ref, [operation]),
            ),
          ],
          child: MaterialApp(
            theme: MostTheme.lightTheme,
            home: const PendingSyncScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(title), findsOneWidget);
      expect(find.text('photo.jpg'), findsOneWidget);
      expect(find.widgetWithText(TextButton, action), findsOneWidget);
      expect(find.textContaining('Найдите файл во вложениях'), findsOneWidget);
      expect(find.byTooltip('Повторить отправку'), findsNothing);
    });
  }

  testWidgets('одноимённые фото ведут к своим складским галереям', (
    tester,
  ) async {
    final requests = <(String, String)>[];
    final dio =
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                requests.add((options.method, options.path));
                handler.resolve(
                  Response(
                    requestOptions: options,
                    data: {
                      'data': [
                        if (options.path == '/warehouse/movements/84/photos')
                          {
                            'id': 42,
                            'url': 'https://example.test/received.jpg',
                            'original_name': 'photo.jpg',
                          },
                      ],
                    },
                  ),
                );
              },
            ),
          );
    final (_, notifier) = await _pumpWarehouseQueue(tester, dio, [
      _warehousePhoto(44, '/warehouse/movements/84/photos'),
      _warehousePhoto(45, '/warehouse/balances/3/84/photos'),
    ]);

    final movement = find.text('Движение №84');
    final balance = find.text('Остаток · склад №3 · материал №84');
    expect(find.text('photo.jpg'), findsNWidgets(2));
    expect(movement, findsOneWidget);
    expect(balance, findsOneWidget);
    expect(find.text(SyncQueueMessages.unknownOutcome), findsNWidgets(2));

    await tester.tap(find.text('Открыть галерею движения'));
    await tester.pumpAndSettle();
    expect(find.text('Фотографии движения №84'), findsOneWidget);
    expect(find.text('photo.jpg'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Открыть галерею остатка'));
    await tester.pumpAndSettle();
    expect(find.text('Остаток · склад №3 · материал №84'), findsOneWidget);
    expect(find.text('В галерее пока нет фотографий'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    final balanceCard = find.ancestor(of: balance, matching: find.byType(Card));
    final discardBalance = find.descendant(
      of: balanceCard,
      matching: find.text('Удалить с устройства'),
    );
    await tester.ensureVisible(discardBalance);
    await tester.pumpAndSettle();
    await tester.tap(discardBalance);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();

    expect(requests, [
      ('GET', '/warehouse/movements/84/photos'),
      ('GET', '/warehouse/balances/3/84/photos'),
    ]);
    expect(notifier.retryCount, 0);
    expect(notifier.selectedIds, isEmpty);
    expect(notifier.discardedIds, [45]);
    expect(movement, findsOneWidget);
    expect(balance, findsNothing);
  });

  for (final (label, changeContext)
      in <(String, void Function(ProviderContainer))>[
        (
          'объекта',
          (container) => container
              .read(projectsProvider.notifier)
              .selectProject(MostTestData.project(id: 16)),
        ),
        (
          'роли на объекте',
          (container) => container
              .read(projectsProvider.notifier)
              .selectProject(MostTestData.project()..myRole = 'Observer'),
        ),
        (
          'организации',
          (container) =>
              container
                  .read(authOrganizationSwitchCountProvider.notifier)
                  .state++,
        ),
        (
          'сессии',
          (container) =>
              container.read(authSessionVersionProvider.notifier).state++,
        ),
      ]) {
    testWidgets('поздний ответ галереи скрыт после смены $label', (
      tester,
    ) async {
      RequestOptions? request;
      RequestInterceptorHandler? pending;
      final dio =
          Dio()
            ..interceptors.add(
              InterceptorsWrapper(
                onRequest: (options, handler) {
                  request = options;
                  pending = handler;
                },
              ),
            );
      final (container, _) = await _pumpWarehouseQueue(tester, dio, [
        _warehousePhoto(44, '/warehouse/movements/84/photos'),
      ]);
      await tester.tap(find.text('Открыть галерею движения'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(AppLoadingState), findsOneWidget);
      expect(request!.extra[scopedReadSessionExtra], (
        owner: '7:10:session-a',
        sessionVersion: 0,
      ));

      changeContext(container);
      await tester.pumpAndSettle();
      expect(request!.cancelToken!.isCancelled, isTrue);
      pending!.resolve(
        Response(
          requestOptions: request!,
          data: {
            'data': [
              {
                'id': 42,
                'url': 'https://example.test/hidden.jpg',
                'name': 'Чужое фото',
              },
            ],
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Галерея недоступна'), findsOneWidget);
      expect(find.text('Фотографии движения №84'), findsNothing);
      expect(find.text('Чужое фото'), findsNothing);
    });
  }

  testWidgets('галерея чужой записи недоступна', (tester) async {
    await _pumpWarehouseQueue(tester, Dio(), [
      _warehousePhoto(
        44,
        '/warehouse/movements/84/photos',
        owner: '7:20:session-a',
      ),
    ]);
    expect(find.text('Движение №84'), findsNothing);
    expect(find.text('Открыть галерею движения'), findsNothing);
    expect(find.text('Нет неотправленных действий'), findsOneWidget);
  });

  testWidgets('смена объекта при переходе отменяет открытие галереи', (
    tester,
  ) async {
    final requests = <RequestOptions>[];
    final dio =
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest: (options, handler) {
                requests.add(options);
                handler.resolve(
                  Response(requestOptions: options, data: {'data': []}),
                );
              },
            ),
          );
    final (container, _) = await _pumpWarehouseQueue(tester, dio, [
      _warehousePhoto(44, '/warehouse/movements/84/photos'),
    ]);

    await tester.tap(find.text('Открыть галерею движения'));
    final projects = container.read(projectsProvider.notifier);
    projects.selectProject(MostTestData.project(id: 16));
    await tester.pumpAndSettle();
    projects.selectProject(MostTestData.project());
    await tester.pumpAndSettle();

    expect(requests, isEmpty);
    expect(find.text('Галерея недоступна'), findsOneWidget);
  });

  testWidgets('ошибка исходной галереи видна при исправлении фото', (
    tester,
  ) async {
    final dio =
        Dio()
          ..interceptors.add(
            InterceptorsWrapper(
              onRequest:
                  (options, handler) => handler.reject(
                    DioException.connectionError(
                      requestOptions: options,
                      reason: 'offline',
                    ),
                  ),
            ),
          );
    await _pumpWarehouseQueue(tester, dio, [
      _warehousePhoto(44, '/warehouse/movements/84/photos')
        ..status = SyncOperationStatuses.needsEdit,
    ]);
    expect(find.textContaining('добавьте исправленное фото'), findsOneWidget);
    expect(find.text('Выбрать другое фото'), findsNothing);
    await tester.tap(find.text('Открыть галерею движения'));
    await tester.pumpAndSettle();
    expect(find.text('Не удалось загрузить фотографии'), findsOneWidget);
    expect(find.text('Повторить'), findsOneWidget);
  });

  testWidgets('недоступный маршрут фото повторяет выбранную операцию', (
    tester,
  ) async {
    final waiting = _operation(
      moduleSlug: 'site_requests',
      operationType: 'upload_site_request_file',
      status: SyncOperationStatuses.attachmentRouteUnavailable,
      error: SyncQueueMessages.attachmentRouteUnavailable,
    );
    late _StubPendingSyncNotifier notifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pendingSyncProvider.overrideWith((ref) {
            notifier = _StubPendingSyncNotifier(ref, [waiting]);
            return notifier;
          }),
        ],
        child: MaterialApp(
          theme: MostTheme.lightTheme,
          home: const PendingSyncScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Нужно повторить отправку'), findsOneWidget);
    expect(
      find.text(SyncQueueMessages.attachmentRouteUnavailable),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Повторить отправку'));
    expect(notifier.selectedIds, [waiting.id]);
    expect(notifier.retryCount, 0);
  });

  testWidgets('keeps operations visible when queue status refresh fails', (
    tester,
  ) async {
    final queued = _operation(
      moduleSlug: 'warehouse',
      operationType: 'create_receipt',
      status: SyncOperationStatuses.queued,
    );
    const error = 'Не удалось проверить сохранённые действия.';

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pendingSyncProvider.overrideWith(
            (ref) => _StubPendingSyncNotifier(ref, [queued], error: error),
          ),
        ],
        child: MaterialApp(
          theme: MostTheme.lightTheme,
          home: const PendingSyncScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Не удалось обновить список'), findsOneWidget);
    expect(find.text(error), findsOneWidget);
    expect(find.text('Приход на склад'), findsOneWidget);
  });

  testWidgets('shows uncertain result without offering automatic retry', (
    tester,
  ) async {
    final uncertain = _operation(
      moduleSlug: 'quality_control',
      operationType: 'create_defect',
      status: SyncOperationStatuses.conflict,
      error: SyncQueueMessages.unknownOutcome,
    );

    late _StubPendingSyncNotifier notifier;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pendingSyncProvider.overrideWith((ref) {
            notifier = _StubPendingSyncNotifier(ref, [uncertain]);
            return notifier;
          }),
        ],
        child: MaterialApp(
          theme: MostTheme.lightTheme,
          home: const PendingSyncScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Нужно проверить результат'), findsOneWidget);
    expect(find.text(SyncQueueMessages.unknownOutcome), findsOneWidget);
    expect(find.textContaining('Не отправляйте её повторно'), findsOneWidget);
    expect(find.byTooltip('Повторить отправку'), findsNothing);

    await tester.ensureVisible(find.text('Удалить с устройства'));
    await tester.tap(find.text('Удалить с устройства'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('На сервере ничего не удалится'),
      findsOneWidget,
    );
    expect(notifier.discardedIds, isEmpty);

    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(notifier.discardedIds, isEmpty);

    await tester.tap(find.text('Удалить с устройства'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить').last);
    await tester.pumpAndSettle();
    expect(notifier.discardedIds, [uncertain.id]);
  });

  testWidgets(
    'permission denied action offers manual retry and confirmed discard',
    (tester) async {
      final denied = _operation(
        moduleSlug: 'site_requests',
        operationType: 'create_site_request',
        status: SyncOperationStatuses.permissionDenied,
      );
      late _StubPendingSyncNotifier notifier;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pendingSyncProvider.overrideWith((ref) {
              notifier = _StubPendingSyncNotifier(ref, [denied]);
              return notifier;
            }),
          ],
          child: MaterialApp(
            theme: MostTheme.lightTheme,
            home: const PendingSyncScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Недостаточно прав'), findsOneWidget);
      expect(find.byTooltip('Повторить отправку'), findsOneWidget);
      expect(
        find.byTooltip('Повторить отправку').hitTestable(),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Повторить отправку'));
      await tester.pump();
      expect(notifier.permissionRetryIds, [denied.id]);

      await tester.ensureVisible(find.text('Удалить с устройства'));
      await tester.tap(find.text('Удалить с устройства'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('На сервере ничего не удалится'),
        findsOneWidget,
      );
      expect(notifier.discardedIds, isEmpty);

      await tester.tap(find.text('Удалить').last);
      await tester.pumpAndSettle();
      expect(notifier.discardedIds, [denied.id]);
    },
  );

  testWidgets('permission denied card stays readable at 1.3 text scale', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(720, 1280);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final denied = _operation(
      moduleSlug: 'journal',
      operationType: 'create_entry',
      status: SyncOperationStatuses.permissionDenied,
    );
    late _StubPendingSyncNotifier notifier;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pendingSyncProvider.overrideWith((ref) {
            notifier = _StubPendingSyncNotifier(ref, [denied]);
            return notifier;
          }),
        ],
        child: MaterialApp(
          theme: MostTheme.lightTheme,
          home: Builder(
            builder: (context) {
              return MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(1.3)),
                child: const PendingSyncScreen(),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Запись журнала'), findsOneWidget);
    expect(find.text('Недостаточно прав'), findsOneWidget);
    final status = tester.renderObject<RenderParagraph>(
      find.text('Недостаточно прав'),
    );
    expect(status.size.width, greaterThan(150));
    expect(find.byTooltip('Повторить отправку').hitTestable(), findsOneWidget);
    expect(find.text('Удалить с устройства').hitTestable(), findsOneWidget);

    await tester.tap(find.byTooltip('Повторить отправку'));
    await tester.pump();
    expect(notifier.permissionRetryIds, [denied.id]);
  });
}

QueuedSyncOperation _operation({
  required String moduleSlug,
  required String operationType,
  required String status,
  String? error,
}) {
  final operation =
      QueuedSyncOperation.fromDraft(
          SyncQueueDraft(
            moduleSlug: moduleSlug,
            operationType: operationType,
            method: 'POST',
            endpoint: '/queued-operation',
            payload: const {'queue_scope': '7:10:session-a'},
          ),
          createdAt: DateTime(2026, 9, 18, 10),
        )
        ..id = 42
        ..status = status;
  operation.lastBusinessError = error;
  return operation;
}

QueuedSyncOperation _warehousePhoto(
  int id,
  String path, {
  String owner = '7:10:session-a',
}) =>
    QueuedSyncOperation.fromDraft(
        SyncQueueDraft(
          moduleSlug: 'warehouse',
          operationType: 'upload_photos',
          method: 'POST',
          endpoint: path,
          payload: {'queue_scope': owner},
          attachments: const [
            SyncAttachmentRef(
              field: 'photos[]',
              path: 'local',
              filename: 'photo.jpg',
            ),
          ],
        ),
        createdAt: DateTime(2026, 9, 18, 10),
      )
      ..id = id
      ..status = SyncOperationStatuses.conflict
      ..lastBusinessError = SyncQueueMessages.unknownOutcome;

Future<(ProviderContainer, _StubPendingSyncNotifier)> _pumpWarehouseQueue(
  WidgetTester tester,
  Dio dio,
  List<QueuedSyncOperation> operations,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...mostCoreOverrides(
          sessionIdentity: const AuthSessionIdentity(
            userId: 7,
            organizationId: 10,
            sessionId: 'session-a',
          ),
          selectedProject: MostTestData.project(),
          modulePermissions: const {
            AppModule.basicWarehouse: {'warehouse.view'},
          },
        ),
        warehouseRepositoryProvider.overrideWithValue(WarehouseRepository(dio)),
        pendingSyncProvider.overrideWith(
          (ref) => _StubPendingSyncNotifier(ref, operations),
        ),
      ],
      child: MaterialApp(
        theme: MostTheme.lightTheme,
        home: const PendingSyncScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
    tester.element(find.byType(PendingSyncScreen)),
  );
  return (
    container,
    container.read(pendingSyncProvider.notifier) as _StubPendingSyncNotifier,
  );
}

class _StubPendingSyncNotifier extends PendingSyncNotifier {
  _StubPendingSyncNotifier(super.ref, this._operations, {this.error});

  final List<QueuedSyncOperation> _operations;
  final String? error;
  int retryCount = 0;
  final selectedIds = <int>[];
  final permissionRetryIds = <int>[];
  final discardedIds = <int>[];

  @override
  Future<void> load() async {
    state = PendingSyncState(operations: _operations, error: error);
  }

  @override
  Future<void> retryQueued() async {
    retryCount++;
  }

  @override
  Future<void> retryOneQueued(int id) async {
    selectedIds.add(id);
  }

  @override
  Future<void> retryPermissionDenied(int id) async {
    permissionRetryIds.add(id);
  }

  @override
  Future<void> discardReviewed(int id) async {
    discardedIds.add(id);
    state = state.copyWith(
      operations:
          state.operations.where((operation) => operation.id != id).toList(),
    );
  }
}
