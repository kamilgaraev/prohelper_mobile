import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_detail_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_detail_screen.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';

class _FakeSiteRequestsRepository extends SiteRequestsRepository {
  _FakeSiteRequestsRepository(
    this.request, {
    List<Map<String, dynamic>>? files,
    this.assignees = const [],
    this.assignmentError,
  }) : files = files ?? [],
       super(Dio());

  final SiteRequestModel request;
  final List<Map<String, dynamic>> files;
  final List<Map<String, dynamic>> assignees;
  final Object? assignmentError;
  final List<int> deletedFileIds = [];
  final List<int?> assignedUserIds = [];

  @override
  Future<SiteRequestModel> fetchSiteRequestDetails(int id) async {
    return request;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchFiles(int requestId) async {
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
  Future<SiteRequestModel> assignSiteRequest(int requestId, int? userId) async {
    assignedUserIds.add(userId);
    if (assignmentError case final error?) throw error;
    return request;
  }
}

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
  }) {
    final fakeRepository =
        repository ?? _FakeSiteRequestsRepository(request ?? _request);
    return ProviderScope(
      overrides: [
        siteRequestsRepositoryProvider.overrideWithValue(fakeRepository),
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
