import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_draft.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/features/auth/data/auth_session_identity.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/projects/data/project_model.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_detail_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_attachment_delivery_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_requests_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_detail_screen.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/features/sync/domain/pending_sync_provider.dart';
import 'package:prohelpers_mobile/features/sync/presentation/pending_sync_screen.dart';

import '../../../helpers/mobile_integration_test_helpers.dart';

class _FakeSiteRequestsRepository extends SiteRequestsRepository {
  _FakeSiteRequestsRepository(
    this.request, {
    List<Map<String, dynamic>>? files,
    this.assignees = const [],
    this.assignmentError,
    this.filesError,
  }) : files = files ?? [],
       super(Dio());

  final SiteRequestModel request;
  final List<Map<String, dynamic>> files;
  final List<Map<String, dynamic>> assignees;
  final Object? assignmentError;
  Object? filesError;
  Completer<void>? filesGate;
  final fileRequestIds = <int>[];
  final List<int> deletedFileIds = [];
  final List<int?> assignedUserIds = [];
  int detailLoads = 0;

  @override
  Future<SiteRequestModel> fetchSiteRequestDetails(int id) async {
    detailLoads++;
    return request;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchFiles(int requestId) async {
    fileRequestIds.add(requestId);
    await filesGate?.future;
    if (filesError case final error?) throw error;
    return List<Map<String, dynamic>>.from(files);
  }

  @override
  Future<void> deleteFile(int requestId, int fileId) async {
    deletedFileIds.add(fileId);
    files.removeWhere((file) => file['id'] == fileId);
  }

  @override
  Future<List<Map<String, dynamic>>> fetchAssignees(int requestId) async =>
      List<Map<String, dynamic>>.from(assignees);

  @override
  Future<Map<String, dynamic>> assignSiteRequestPayload(
    int requestId,
    int? userId,
  ) async {
    assignedUserIds.add(userId);
    if (assignmentError case final error?) throw error;
    return {
      'id': requestId,
      'title': request.title,
      'status': request.status,
      'priority': request.priority,
      'request_type': request.requestType,
      'project_id': request.projectId,
      'assigned_to': userId,
      'assigned_user':
          userId == null
              ? null
              : assignees.firstWhere((user) => user['id'] == userId),
    };
  }
}

class _AssignmentListNotifier extends SiteRequestsNotifier {
  _AssignmentListNotifier(super.repository) : super(initialProjectId: 15);

  @override
  Future<void> loadRequests({bool refresh = false}) async {}
}

const _fileOwner = AuthSessionIdentity(
  userId: 7,
  organizationId: 10,
  sessionId: 'session-a',
);

class _FileAuthNotifier extends TestAuthNotifier {
  _FileAuthNotifier()
    : super(
        user: MostTestData.user(),
        storage: MemorySecureStorageService(),
        authenticated: true,
      ) {
    setIdentity(_fileOwner);
  }

  void setIdentity(AuthSessionIdentity identity) {
    state = AuthAuthenticated(state.user!, sessionIdentity: identity);
  }
}

class _FileQueueNotifier extends PendingSyncNotifier {
  _FileQueueNotifier(super.ref, List<QueuedSyncOperation> operations) {
    showOperations(operations);
  }

  final retriedIds = <int>[];
  final discardedIds = <int>[];

  @override
  Future<void> load() async {}

  @override
  Future<void> retryOneQueued(int id) async => retriedIds.add(id);

  @override
  Future<void> discardReviewed(int id) async => discardedIds.add(id);

  void showOperations(List<QueuedSyncOperation> operations) {
    state = PendingSyncState(operations: operations);
  }
}

QueuedSyncOperation _queuedFile({
  required int id,
  required String name,
  int requestId = 1001,
  String scope = '7:10:session-a',
  String status = SyncOperationStatuses.queued,
}) =>
    QueuedSyncOperation.fromDraft(
        SyncQueueDraft(
          moduleSlug: 'site_requests',
          operationType: 'upload_site_request_file',
          method: 'POST',
          endpoint: '/site-requests/$requestId/files',
          payload: {'queue_scope': scope},
          attachments: [
            SyncAttachmentRef(field: 'file', path: 'local', filename: name),
          ],
        ),
        createdAt: DateTime(2026, 3, 14),
      )
      ..id = id
      ..status = status;

class _CachedSiteRequestDetailNotifier extends SiteRequestDetailNotifier {
  _CachedSiteRequestDetailNotifier(super.repository, super.ref, super.id) {
    state = SiteRequestDetailState(
      request: _request,
      fromCache: true,
      error:
          'Нет соединения с сервером. Показаны данные устройства; они могут '
          'быть неактуальны до восстановления связи и синхронизации.',
    );
  }

  @override
  Future<void> loadDetails() async {}
}

final _request =
    SiteRequestModel()
      ..serverId = 1001
      ..title = 'Срочно нужен бетон'
      ..description = 'Нужно закрыть подачу бетона до конца смены.'
      ..notes = 'Подтвердить время поставки до 14:00.'
      ..status = 'draft'
      ..statusLabel = 'Черновик'
      ..priority = 'urgent'
      ..priorityLabel = 'Срочно'
      ..requestType = 'material_request'
      ..requestTypeLabel = 'Материалы'
      ..materialName = 'Бетон М300'
      ..materialQuantity = 12
      ..materialUnit = 'м3'
      ..projectId = 15
      ..projectName = 'Дом 300м Царево'
      ..canBeEdited = true
      ..userName = 'Иван Петров'
      ..assignedUserName = 'Снабжение'
      ..requiredDate = '2026-03-15'
      ..groupTitle = 'Материалы на фундамент'
      ..groupRequestCount = 2
      ..groupItems = const [
        SiteRequestGroupItem(
          id: 1001,
          title: 'Бетон М300',
          status: 'draft',
          statusLabel: 'Черновик',
          requestType: 'material_request',
          requestTypeLabel: 'Материалы',
          materialName: 'Бетон М300',
          materialQuantity: 12,
          materialUnit: 'м3',
          assignedUserName: 'Снабжение',
          isCurrent: true,
        ),
        SiteRequestGroupItem(
          id: 1002,
          title: 'Арматура А500',
          status: 'pending',
          statusLabel: 'На согласовании',
          requestType: 'material_request',
          requestTypeLabel: 'Материалы',
          materialName: 'Арматура А500',
          materialQuantity: 2,
          materialUnit: 'т',
        ),
      ]
      ..history = const [
        SiteRequestHistoryEntry(
          id: 1,
          action: 'created',
          actionLabel: 'Создана',
          userName: 'Иван Петров',
        ),
        SiteRequestHistoryEntry(
          id: 2,
          action: 'status_changed',
          actionLabel: 'Статус изменен',
          userName: 'Руководитель проекта',
          oldStatusLabel: 'Черновик',
          newStatusLabel: 'На согласовании',
          notes: 'Нужно ускорить поставку.',
        ),
      ]
      ..availableTransitions = const [
        SiteRequestTransition(status: 'pending'),
        SiteRequestTransition(status: 'cancelled'),
      ]
      ..createdAt = DateTime(2026, 3, 14);

void main() {
  test('editable metadata cannot hide the receipt card or prove closure', () {
    for (final status in ['draft', 'in_progress', 'completed']) {
      final request = SiteRequestModel.fromJson({
        'id': 1001,
        'title': 'Material',
        'status': status,
        'priority': 'medium',
        'request_type': 'material_request',
        'metadata': {
          'closure_without_procurement': {'reason': 'untrusted'},
        },
      });
      expect(request.closedWithoutProcurement, isFalse);
      expect(request.closureReason, isNull);
    }
  });
  Widget createWidget({
    SiteRequestModel? request,
    _FakeSiteRequestsRepository? repository,
    double textScaleFactor = 1,
    bool fromCache = false,
    bool enableTickers = false,
    List<QueuedSyncOperation> queuedFiles = const [],
    _FileAuthNotifier? auth,
    ProjectsNotifier? projects,
    Stream<List<SiteRequestAttachmentDelivery>>? deliveryHistory,
    void Function(_FileQueueNotifier)? onQueueCreated,
  }) {
    final fakeRepository =
        repository ?? _FakeSiteRequestsRepository(request ?? _request);
    return ProviderScope(
      overrides: [
        authProvider.overrideWith((ref) => auth ?? _FileAuthNotifier()),
        projectsProvider.overrideWith(
          (ref) => projects ?? TestProjectsNotifier(projects: const []),
        ),
        pendingSyncProvider.overrideWith((ref) {
          final notifier = _FileQueueNotifier(ref, queuedFiles);
          onQueueCreated?.call(notifier);
          return notifier;
        }),
        siteRequestAttachmentDeliveryProvider.overrideWith(
          (ref, key) => deliveryHistory ?? const Stream.empty(),
        ),
        siteRequestsRepositoryProvider.overrideWithValue(fakeRepository),
        siteRequestsProvider.overrideWith(
          (ref) => _AssignmentListNotifier(fakeRepository),
        ),
        siteRequestDetailProvider.overrideWith(
          (ref, id) =>
              fromCache
                  ? _CachedSiteRequestDetailNotifier(fakeRepository, ref, id)
                  : SiteRequestDetailNotifier(fakeRepository, ref, id),
        ),
      ],
      child: TickerMode(
        enabled: enableTickers,
        child: MaterialApp(
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScaleFactor)),
                child: child!,
              ),
          home: SiteRequestDetailScreen(id: 1001),
        ),
      ),
    );
  }

  testWidgets(
    'исторический завершённый статус без подтверждения не выглядит полной приёмкой',
    (tester) async {
      final request =
          SiteRequestModel()
            ..serverId = 1001
            ..title = 'Арматура'
            ..status = 'completed'
            ..statusLabel = 'Закрыта'
            ..priority = 'medium'
            ..requestType = 'material_request'
            ..materialQuantity = 8
            ..materialUnit = 'т';
      await tester.pumpWidget(createWidget(request: request));
      await tester.pump();
      expect(find.text('Получение не подтверждено'), findsWidgets);
      expect(find.text('Проверьте получение на объекте'), findsOneWidget);
      expect(find.text('Все действия по этой заявке завершены.'), findsNothing);
    },
  );

  testWidgets(
    'отдельное закрытие без закупки сохраняет причину и не требует поставки',
    (tester) async {
      final request = SiteRequestModel.fromJson({
        'id': 1001,
        'title': 'Арматура',
        'status': 'completed',
        'priority': 'medium',
        'request_type': 'material_request',
        'material_quantity': 8,
        'material_unit': 'т',
        'procurement_closure': {'reason': 'Материал больше не нужен'},
      });
      await tester.pumpWidget(createWidget(request: request));
      await tester.pump();
      expect(find.text('Заявка закрыта без закупки'), findsOneWidget);
      expect(find.text('Материал больше не нужен'), findsOneWidget);
      expect(find.text('Обеспечение объекта'), findsNothing);
      expect(find.text('Получение не подтверждено'), findsNothing);
    },
  );

  testWidgets('показывает ключевой контекст, группу и историю по заявке', (
    tester,
  ) async {
    await tester.pumpWidget(createWidget());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Срочно нужен бетон'), findsOneWidget);
    expect(find.text('Срочная заявка'), findsOneWidget);
    expect(find.text('Контекст заявки'), findsOneWidget);
    expect(find.text('Участники'), findsOneWidget);
    expect(find.text('Редактировать заявку'), findsOneWidget);
    expect(find.text('Состав заявки'), findsOneWidget);
    expect(find.text('История обработки'), findsOneWidget);
    expect(find.text('Отправить на согласование'), findsOneWidget);
    expect(find.text('Бетон М300'), findsWidgets);
    expect(find.text('Арматура А500'), findsOneWidget);
    expect(find.text('Дом 300м Царево'), findsOneWidget);
    expect(find.text('Иван Петров'), findsWidgets);
    expect(find.text('Подтвердить время поставки до 14:00.'), findsOneWidget);
  });

  testWidgets(
    'складской флаг старого ответа не означает полную приёмку на объекте',
    (tester) async {
      final request =
          SiteRequestModel()
            ..serverId = 1001
            ..title = 'Арматура'
            ..status = 'in_progress'
            ..priority = 'medium'
            ..requestType = 'material_request'
            ..materialQuantity = 8
            ..materialUnit = 'т'
            ..materialsReceived = true;
      await tester.pumpWidget(createWidget(request: request));
      await tester.pump();
      expect(find.text('Материалы приняты'), findsNothing);
      expect(
        find.textContaining('Складская приёмка не закрывает потребность'),
        findsOneWidget,
      );
    },
  );

  testWidgets('узкая деталь заявки прокручивает полный кеш-статусный баннер', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const cacheMessage =
        'Нет соединения с сервером. Показаны данные устройства; они могут '
        'быть неактуальны до восстановления связи и синхронизации.';
    await tester.pumpWidget(
      createWidget(textScaleFactor: 1.3, fromCache: true),
    );
    await tester.pump();

    expect(find.text('Заявка'), findsOneWidget);
    expect(find.text('Детали заявки'), findsNothing);
    expect(find.text('Сохранённая заявка'), findsOneWidget);
    expect(find.text(cacheMessage), findsOneWidget);
    expect(tester.takeException(), isNull);

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('История обработки'),
      160,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('История обработки'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.scrollUntilVisible(
      find.text(cacheMessage),
      160,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text(cacheMessage)).maxLines, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('показывает причину пустого списка без действия снятия', (
    tester,
  ) async {
    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Тестовая заявка'
          ..status = 'in_progress'
          ..priority = 'medium'
          ..requestType = 'material_request'
          ..projectId = 15
          ..projectName = 'Тестовый объект'
          ..canBeAssigned = true;
    final repository = _FakeSiteRequestsRepository(request);

    await tester.pumpWidget(
      createWidget(
        request: request,
        repository: repository,
        enableTickers: true,
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();

    expect(find.text('Исполнители объекта'), findsOneWidget);
    expect(find.text('Нет активных участников объекта'), findsOneWidget);
    expect(find.text('Снять исполнителя'), findsNothing);
  });

  testWidgets('сохраняет снятие назначенного исполнителя при пустом списке', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Тестовая заявка'
          ..status = 'in_progress'
          ..priority = 'medium'
          ..requestType = 'material_request'
          ..projectId = 15
          ..projectName = 'Тестовый объект'
          ..assignedUserId = 88
          ..canBeAssigned = true;
    final repository = _FakeSiteRequestsRepository(request);

    await tester.pumpWidget(
      createWidget(
        request: request,
        repository: repository,
        enableTickers: true,
      ),
    );
    await tester.pump();
    expect(
      find.text('Не отображается среди активных участников'),
      findsOneWidget,
    );
    expect(find.text('Исполнитель пока не назначен.'), findsNothing);
    await tester.ensureVisible(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();

    expect(find.text('Нет активных участников объекта'), findsOneWidget);
    expect(find.text('Снять исполнителя'), findsOneWidget);
    await tester.ensureVisible(find.text('Снять исполнителя'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Снять исполнителя'));
    await tester.pumpAndSettle();

    expect(repository.assignedUserIds, [null]);
    expect(repository.detailLoads, 1);
  });

  testWidgets('оставляет доступным выбор активного исполнителя', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Тестовая заявка'
          ..status = 'in_progress'
          ..priority = 'medium'
          ..requestType = 'material_request'
          ..projectId = 15
          ..projectName = 'Тестовый объект'
          ..canBeAssigned = true;
    final repository = _FakeSiteRequestsRepository(
      request,
      assignees: const [
        {'id': 24, 'name': 'Анна Сидорова'},
      ],
    );

    await tester.pumpWidget(
      createWidget(
        request: request,
        repository: repository,
        enableTickers: true,
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();

    expect(find.text('Нет активных участников объекта'), findsNothing);
    expect(find.text('Снять исполнителя'), findsNothing);
    expect(find.text('Анна Сидорова'), findsOneWidget);
    await tester.ensureVisible(find.text('Анна Сидорова'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Анна Сидорова'));
    await tester.pumpAndSettle();

    expect(repository.assignedUserIds, [24]);
    expect(repository.detailLoads, 1);
  });

  testWidgets('ошибка назначения при потере сети не дублируется в AX', (
    tester,
  ) async {
    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Тестовая заявка'
          ..status = 'in_progress'
          ..priority = 'medium'
          ..requestType = 'material_request'
          ..projectId = 15
          ..projectName = 'Тестовый объект'
          ..canBeAssigned = true;
    final repository = _FakeSiteRequestsRepository(
      request,
      assignees: const [
        {'id': 24, 'name': 'Анна Сидорова'},
      ],
      assignmentError: ApiException.fromDio(
        DioException(
          requestOptions: RequestOptions(path: '/site-requests/1001/assign'),
          type: DioExceptionType.connectionError,
        ),
      ),
    );

    await tester.pumpWidget(
      createWidget(
        request: request,
        repository: repository,
        enableTickers: true,
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Назначить исполнителя'));
    await tester.tap(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Анна Сидорова'));
    await tester.pumpAndSettle();

    const message = 'Нет соединения с сервером. Проверьте интернет.';
    expect(repository.assignedUserIds, [24]);
    expect(request.assignedUserId, isNull);
    expect(find.text(message), findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(
      tester
          .getSemantics(find.byKey(const Key('app-error-notice-message')))
          .label,
      'Ошибка: $message',
    );
    semantics.dispose();
  });

  testWidgets('ошибка снятия исполнителя сохраняет подтверждённое назначение', (
    tester,
  ) async {
    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Тестовая заявка'
          ..status = 'in_progress'
          ..priority = 'medium'
          ..requestType = 'material_request'
          ..projectId = 15
          ..projectName = 'Тестовый объект'
          ..assignedUserId = 88
          ..assignedUserName = 'Иван Сидоров'
          ..canBeAssigned = true;
    final repository = _FakeSiteRequestsRepository(
      request,
      assignmentError: ApiException.fromDio(
        DioException(
          requestOptions: RequestOptions(path: '/site-requests/1001/assign'),
          type: DioExceptionType.connectionError,
        ),
      ),
    );

    await tester.pumpWidget(
      createWidget(
        request: request,
        repository: repository,
        enableTickers: true,
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Назначить исполнителя'));
    await tester.tap(find.text('Назначить исполнителя'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Снять исполнителя'));
    await tester.tap(find.text('Снять исполнителя'));
    await tester.pumpAndSettle();

    const message = 'Нет соединения с сервером. Проверьте интернет.';
    expect(repository.assignedUserIds, [null]);
    expect(request.assignedUserId, 88);
    expect(find.text('Иван Сидоров'), findsOneWidget);
    expect(find.text(message), findsOneWidget);
    final semantics = tester.ensureSemantics();
    expect(
      tester
          .getSemantics(find.byKey(const Key('app-error-notice-message')))
          .label,
      'Ошибка: $message',
    );
    semantics.dispose();
  });

  testWidgets('детали заявки показывают сохранённые три знака количества', (
    tester,
  ) async {
    final request =
        SiteRequestModel()
          ..serverId = 1003
          ..title = 'Кабель для участка'
          ..status = 'draft'
          ..statusLabel = 'Черновик'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel = 'Материалы'
          ..materialName = 'Кабель'
          ..materialQuantity = 0.001
          ..materialUnit = 'м'
          ..projectId = 15
          ..projectName = 'Тестовый';

    await tester.pumpWidget(createWidget(request: request));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('0.001 м'), findsOneWidget);
  });

  testWidgets('не показывает действия, если backend не прислал переходы', (
    tester,
  ) async {
    final requestWithoutTransitions =
        SiteRequestModel()
          ..serverId = 1002
          ..title = 'Арматура'
          ..status = 'draft'
          ..statusLabel = 'Черновик'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel = 'Материалы'
          ..projectId = 15
          ..projectName = 'Дом 300м Царево';

    await tester.pumpWidget(createWidget(request: requestWithoutTransitions));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Арматура'), findsOneWidget);
    expect(find.text('Отправить на согласование'), findsNothing);
    expect(find.text('Отменить заявку'), findsNothing);
  });

  testWidgets('действия оставляют место деталям при крупном шрифте', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Тестовая заявка'
          ..status = 'pending'
          ..statusLabel = 'Ожидает обработки'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel = 'Материалы'
          ..projectId = 15
          ..projectName = 'Тестовый'
          ..availableTransitions = const [
            SiteRequestTransition(status: 'approved'),
            SiteRequestTransition(status: 'in_review'),
            SiteRequestTransition(status: 'cancelled'),
            SiteRequestTransition(status: 'rejected'),
          ];

    await tester.pumpWidget(
      createWidget(request: request, textScaleFactor: 1.3),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      tester.getSize(find.byType(SingleChildScrollView).first).height,
      greaterThan(500),
    );
    expect(find.text('Согласовать'), findsOneWidget);
    await tester.tap(find.byTooltip('Другие действия'));
    await tester.pumpAndSettle();
    expect(find.text('Взять на рассмотрение'), findsOneWidget);
    expect(find.text('Отменить заявку'), findsOneWidget);
    expect(find.text('Отклонить'), findsOneWidget);
  });

  testWidgets('контекст заявки читабелен на узком экране', (tester) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final request =
        SiteRequestModel()
          ..serverId = 1001
          ..title = 'Проверка заявки'
          ..status = 'pending'
          ..statusLabel = 'Ожидает обработки'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel = 'Заявка на материалы'
          ..projectId = 15
          ..projectName = 'Тестовый';

    await tester.pumpWidget(
      createWidget(request: request, textScaleFactor: 1.3),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.scrollUntilVisible(
      find.text('Объект'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.text('Тестовый')).dy,
      greaterThan(tester.getTopLeft(find.text('Объект')).dy),
    );
    expect(tester.getSize(find.text('Тестовый')).width, greaterThan(100));
  });

  testWidgets('список файлов обновляется и сохраняет время последнего чтения', (
    tester,
  ) async {
    final repository = _FakeSiteRequestsRepository(
      _request,
      files: [
        {'id': 42, 'name': 'План.pdf'},
      ],
    );
    await tester.pumpWidget(createWidget(repository: repository));
    await tester.pumpAndSettle();

    final updatedAt = find.textContaining(
      RegExp(r'^Список прочитан с сервера \d{2}\.\d{2}\.\d{4} \d{2}:\d{2}$'),
    );
    expect(updatedAt, findsOneWidget);
    final readTime = tester
        .widget<Text>(updatedAt)
        .data!
        .replaceFirst('Список прочитан с сервера ', '');
    final refresh = find.byTooltip('Обновить список файлов');
    final refreshButton = find.ancestor(
      of: refresh,
      matching: find.byType(IconButton),
    );
    await tester.ensureVisible(refresh);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(
      tester.getSemantics(refresh).getSemanticsData().tooltip,
      'Обновить список файлов',
    );
    semantics.dispose();

    repository.filesGate = Completer<void>();
    repository.filesError = const ApiException('Нет связи');
    await tester.tap(refresh);
    await tester.pump();
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNull);
    expect(find.text('Обновляем список файлов…'), findsOneWidget);
    repository.filesGate!.complete();
    await tester.pumpAndSettle();

    expect(repository.fileRequestIds, [1001, 1001]);
    expect(find.text('Не удалось загрузить файлы заявки.'), findsOneWidget);
    expect(
      find.text('Последнее успешное чтение с сервера $readTime'),
      findsOneWidget,
    );
    expect(updatedAt, findsNothing);
    expect(find.text('План.pdf'), findsNothing);

    repository.filesError = null;
    repository.files.add({'id': 43, 'name': 'Смета.pdf'});
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(repository.fileRequestIds, [1001, 1001, 1001]);
    expect(updatedAt, findsOneWidget);
    expect(find.text('План.pdf'), findsOneWidget);
    expect(find.text('Смета.pdf'), findsOneWidget);

    repository.filesError = const ApiException(
      'Доступ закрыт',
      statusCode: 403,
    );
    await tester.tap(refresh);
    await tester.pumpAndSettle();
    expect(find.text('Не удалось загрузить файлы заявки.'), findsOneWidget);
    expect(find.textContaining('чтение с сервера'), findsNothing);
    expect(updatedAt, findsNothing);
    expect(find.text('Смета.pdf'), findsNothing);
  });

  testWidgets('файлы черновика различаются по источнику статуса и времени', (
    tester,
  ) async {
    final repository = _FakeSiteRequestsRepository(
      _request,
      files: [
        {'id': 42, 'name': 'На сервере.pdf'},
      ],
    );
    final history = StreamController<List<SiteRequestAttachmentDelivery>>();
    addTearDown(history.close);
    await tester.pumpWidget(
      createWidget(
        repository: repository,
        deliveryHistory: history.stream,
        queuedFiles: [
          _queuedFile(id: 1, name: 'Очередь.png'),
          _queuedFile(
            id: 2,
            name: 'Проверка.png',
            status: SyncOperationStatuses.conflict,
          )..lastAttemptAt = DateTime(2026, 3, 14, 11, 42),
        ],
      ),
    );
    history.add([
      (
        operationId: 3,
        requestId: 1001,
        projectId: 15,
        fileId: 43,
        name: 'Подтверждённое фото.png',
      ),
    ]);
    await tester.pumpAndSettle();

    expect(find.text('Файлы прикладываются к заявке №1001.'), findsOneWidget);
    expect(
      find.text('Черновик отправляется на согласование отдельно.'),
      findsOneWidget,
    );
    expect(
      find.text('Подтверждение загрузки относится только к файлу.'),
      findsOneWidget,
    );
    expect(find.text('Статусы из очереди на устройстве'), findsOneWidget);
    final server = find.widgetWithText(ListTile, 'На сервере.pdf');
    final queued = find.widgetWithText(ListTile, 'Очередь.png');
    final conflict = find.widgetWithText(ListTile, 'Проверка.png');
    final confirmed = find.widgetWithText(ListTile, 'Подтверждённое фото.png');
    expect(
      find.descendant(of: server, matching: find.text('На сервере')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: queued,
        matching: find.text('В очереди с 14.03.2026 00:00'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: queued,
        matching: find.textContaining('Последняя попытка'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: conflict,
        matching: find.text('Последняя попытка 14.03.2026 11:42'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: confirmed,
        matching: find.text('Отправка подтверждена сервером'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: confirmed,
        matching: find.text('По ответу на загрузку в этой сессии'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('смена сессии скрывает результат незавершённого чтения файлов', (
    tester,
  ) async {
    final auth = _FileAuthNotifier();
    final repository = _FakeSiteRequestsRepository(
      _request,
      files: [
        {'id': 42, 'name': 'Чужой план.pdf'},
      ],
    )..filesGate = Completer<void>();
    await tester.pumpWidget(createWidget(repository: repository, auth: auth));
    await tester.pump();
    final refresh = find.byTooltip('Обновить список файлов');
    final refreshButton = find.ancestor(
      of: refresh,
      matching: find.byType(IconButton),
    );
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNull);

    auth.setIdentity(
      const AuthSessionIdentity(
        userId: 8,
        organizationId: 11,
        sessionId: 'session-b',
      ),
    );
    repository.filesGate!.complete();
    await tester.pumpAndSettle();

    expect(find.text('Чужой план.pdf'), findsNothing);
    expect(find.textContaining('прочитан с сервера'), findsNothing);
    expect(
      find.text('Чтобы увидеть файлы, откройте заявку снова.'),
      findsOneWidget,
    );
    expect(tester.widget<IconButton>(refreshButton).onPressed, isNull);
  });

  testWidgets('очередь видна без сети и открывает исправление одного файла', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(300, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _FakeSiteRequestsRepository(
      _request,
      filesError: const ApiException('Нет связи'),
    );
    final auth = _FileAuthNotifier();
    late _FileQueueNotifier queue;
    await tester.pumpWidget(
      createWidget(
        repository: repository,
        auth: auth,
        fromCache: true,
        enableTickers: true,
        textScaleFactor: 1.5,
        queuedFiles: [
          _queuedFile(id: 1, name: 'Эскиз.png'),
          _queuedFile(
            id: 2,
            name: 'Сверка.pdf',
            status: SyncOperationStatuses.conflict,
          ),
          _queuedFile(id: 3, name: 'Другая заявка.png', requestId: 1002),
          _queuedFile(id: 4, name: 'Чужой.png', scope: '8:10:session-b'),
        ],
        onQueueCreated: (notifier) => queue = notifier,
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Эскиз.png'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('Ждёт отправки'), findsOneWidget);
    expect(find.text('Нужно проверить результат'), findsOneWidget);
    expect(find.text('Не удалось загрузить файлы заявки.'), findsOneWidget);
    expect(find.text('На сервере'), findsNothing);
    expect(find.text('Другая заявка.png'), findsNothing);
    expect(find.text('Чужой.png'), findsNothing);

    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator).first)
          .pushReplacement(
            MaterialPageRoute<void>(
              builder: (_) => const SiteRequestDetailScreen(id: 1001),
            ),
          ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Эскиз.png'), findsOneWidget);
    expect(find.text('Ждёт отправки'), findsOneWidget);

    final check = find.text('Проверить отправку').first;
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    final focused = find.byType(PendingSyncScreen);
    expect(
      find.descendant(of: focused, matching: find.text('Эскиз.png')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: focused, matching: find.text('Сверка.pdf')),
      findsNothing,
    );
    await tester.tap(find.byTooltip('Повторить отправку'));
    await tester.pumpAndSettle();
    expect(queue.retriedIds, [1]);

    queue.showOperations([]);
    await tester.pumpAndSettle();
    expect(find.text('Результат отправки неизвестен'), findsOneWidget);
    expect(find.text('Нет неотправленных действий'), findsNothing);

    auth.setIdentity(
      const AuthSessionIdentity(
        userId: 8,
        organizationId: 10,
        sessionId: 'session-b',
      ),
    );
    await tester.pumpAndSettle();
    expect(focused, findsNothing);
    expect(find.text('Эскиз.png'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('сохраняет подтверждение POST без списка файлов', (tester) async {
    final repository = _FakeSiteRequestsRepository(
      _request,
      filesError: const ApiException('Нет связи'),
    );
    final history =
        StreamController<List<SiteRequestAttachmentDelivery>>.broadcast();
    addTearDown(history.close);
    late _FileQueueNotifier queue;
    await tester.pumpWidget(
      createWidget(
        repository: repository,
        enableTickers: true,
        deliveryHistory: history.stream,
        queuedFiles: [_queuedFile(id: 1, name: 'Эскиз.png')],
        onQueueCreated: (notifier) => queue = notifier,
      ),
    );
    await tester.pumpAndSettle();
    final check = find.text('Проверить отправку');
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Повторить отправку'));
    await tester.pumpAndSettle();
    expect(queue.retriedIds, [1]);

    history.add([
      (
        operationId: 1,
        requestId: 1001,
        projectId: 15,
        fileId: 84,
        name: 'Эскиз.png',
      ),
    ]);
    queue.showOperations([]);
    await tester.pumpAndSettle();
    expect(find.text('Отправка подтверждена сервером'), findsOneWidget);
    expect(find.text('Нет неотправленных действий'), findsNothing);

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(find.text('Отправка подтверждена сервером'), findsOneWidget);
    expect(find.text('Эскиз.png'), findsOneWidget);
    expect(find.text('Не удалось загрузить файлы заявки.'), findsOneWidget);
    expect(find.text('Ждёт отправки'), findsNothing);
  });

  testWidgets('показывает файл на сервере после подтверждения списком', (
    tester,
  ) async {
    final repository = _FakeSiteRequestsRepository(_request);
    final file = _queuedFile(id: 1, name: 'Эскиз.png');
    final discarded = _queuedFile(id: 2, name: 'Удалённый.pdf');
    late _FileQueueNotifier queue;
    await tester.pumpWidget(
      createWidget(
        repository: repository,
        queuedFiles: [file, discarded],
        onQueueCreated: (notifier) => queue = notifier,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('На сервере'), findsNothing);

    queue.showOperations([file]);
    await tester.pumpAndSettle();
    expect(find.text('Удалённый.pdf'), findsNothing);
    expect(find.text('На сервере'), findsNothing);

    repository.files.add({'id': 42, 'name': 'Эскиз.png'});
    queue.showOperations([]);
    await tester.pumpAndSettle();

    expect(find.text('Эскиз.png'), findsOneWidget);
    expect(find.text('На сервере'), findsOneWidget);
    expect(find.text('Ждёт отправки'), findsNothing);
  });

  testWidgets('смена объекта блокирует удаление из открытой очереди', (
    tester,
  ) async {
    final repository = _FakeSiteRequestsRepository(
      _request,
      files: [
        {'id': 42, 'name': 'Сервера.pdf'},
      ],
    );
    final project = Project()..serverId = 15;
    final projects = TestProjectsNotifier(
      projects: [project],
      selectedProject: project,
    );
    final auth = _FileAuthNotifier();
    late _FileQueueNotifier queue;
    await tester.pumpWidget(
      createWidget(
        repository: repository,
        auth: auth,
        projects: projects,
        enableTickers: true,
        queuedFiles: [
          _queuedFile(
            id: 1,
            name: 'Очереди.pdf',
            status: SyncOperationStatuses.conflict,
          ),
        ],
        onQueueCreated: (notifier) => queue = notifier,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Очереди.pdf'), findsOneWidget);
    expect(find.text('Сервера.pdf'), findsOneWidget);

    final check = find.text('Проверить отправку');
    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    final discard = find.text('Удалить с устройства');
    await tester.ensureVisible(discard);
    await tester.tap(discard);
    await tester.pumpAndSettle();

    projects.selectProject(Project()..serverId = 16);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Удалить'));
    await tester.pumpAndSettle();
    expect(queue.discardedIds, isEmpty);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    expect(find.text('Очереди.pdf'), findsNothing);
    expect(find.text('Сервера.pdf'), findsNothing);
  });

  testWidgets('после удаления файла список перечитывается', (tester) async {
    const cameraFileName =
        'scaled_418afa1e-638b-49a2-b4da-11392cb4411d208641228223852672.jpg';
    final repository = _FakeSiteRequestsRepository(
      _request,
      files: [
        {
          'id': 11,
          'name': cameraFileName,
          'mime_type': 'image/jpeg',
          'can_delete': true,
        },
      ],
    );

    await tester.pumpWidget(createWidget(repository: repository));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.scrollUntilVisible(
      find.text('Фото'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip(cameraFileName), findsOneWidget);
    expect(tester.widget<Text>(find.text('Фото')).maxLines, 2);
    await tester.tap(find.byTooltip('Удалить файл'));
    await tester.pumpAndSettle();

    expect(repository.deletedFileIds, [11]);
    expect(find.text('К заявке пока не приложены файлы.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
