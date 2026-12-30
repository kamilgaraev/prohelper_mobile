import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/widgets/site_request_card.dart';

void main() {
  testWidgets('карточка черновика показывает адресата и открывает заявку', (
    tester,
  ) async {
    var opened = 0;
    final request = _request(status: 'draft', statusLabel: 'Черновик');

    await tester.pumpWidget(_card(request, onTap: () => opened++));

    expect(find.text('Черновик'), findsOneWidget);
    expect(find.text('Адресат не назначен'), findsOneWidget);
    expect(find.text('Отправить'), findsNothing);
    await tester.tap(find.text('Открыть заявку'));
    expect(opened, 1);
  });

  testWidgets('карточка показывает адресата и действие согласования', (
    tester,
  ) async {
    var approved = 0;
    final request = _request(
      status: 'pending',
      statusLabel: 'Ожидает обработки',
      assignedUser: {'id': 12, 'name': 'Анна Сидорова'},
      transitions: [
        {'status': 'approved'},
      ],
    );

    await tester.pumpWidget(
      _card(
        request,
        primaryActionLabel: 'Согласовать',
        onPrimaryAction: () => approved++,
      ),
    );

    expect(find.text('Ожидает обработки'), findsOneWidget);
    expect(find.text('Адресат: Анна Сидорова'), findsOneWidget);
    expect(find.text('Открыть заявку'), findsNothing);
    await tester.tap(find.text('Согласовать'));
    expect(approved, 1);
  });

  testWidgets('карточка сообщает о доставке по статусу последней поставки', (
    tester,
  ) async {
    final delivered = _request(
      status: 'fulfilled',
      statusLabel: 'Выполнена',
      assignedTo: 12,
      deliveryStatus: 'delivered',
    );

    await tester.pumpWidget(_card(delivered));

    expect(find.text('Выполнена'), findsOneWidget);
    expect(find.text('Адресат назначен, имя недоступно'), findsOneWidget);
    expect(find.text('Последняя поставка доставлена'), findsOneWidget);
    expect(find.text('Подтвердить получение'), findsNothing);

    final onlyFulfilled = _request(
      status: 'fulfilled',
      statusLabel: 'Выполнена',
    );
    await tester.pumpWidget(_card(onlyFulfilled));

    expect(find.text('Выполнена'), findsOneWidget);
    expect(find.text('Последняя поставка доставлена'), findsNothing);
    expect(
      find.text('Нужно подтвердить получение или закрытие.'),
      findsNothing,
    );
    expect(find.text('Открыть заявку'), findsOneWidget);
  });

  testWidgets('сохранённая заявка не предлагает переходы из кеша', (
    tester,
  ) async {
    final request = _request(
      status: 'pending',
      statusLabel: 'Ожидает обработки',
      transitions: [
        {'status': 'approved'},
        {'status': 'rejected'},
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SiteRequestCard(
            request: request,
            showWorkflowActions: false,
            onTap: () {},
            primaryActionLabel: 'Согласовать',
            onPrimaryAction: () {},
            secondaryActionLabel: 'Отклонить',
            onSecondaryAction: () {},
          ),
        ),
      ),
    );

    expect(find.text('Согласовать'), findsNothing);
    expect(find.text('Отклонить'), findsNothing);
    expect(find.text('Открыть заявку'), findsOneWidget);
  });

  testWidgets('карточка не округляет малое количество до нуля', (tester) async {
    final request =
        SiteRequestModel()
          ..serverId = 3
          ..title = 'Тестовая заявка'
          ..status = 'draft'
          ..statusLabel = 'Черновик'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel = 'Материалы'
          ..materialName = 'Кабель'
          ..materialQuantity = 0.001
          ..materialUnit = 'м';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SiteRequestCard(request: request, onTap: () {})),
      ),
    );

    expect(find.text('Кабель • 0.001 м'), findsOneWidget);

    request.materialQuantity = 1.230;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SiteRequestCard(request: request, onTap: () {})),
      ),
    );

    expect(find.text('Кабель • 1.23 м'), findsOneWidget);
  });

  testWidgets('карточка сохраняет длинные данные на узком экране', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final shortTitleRequest =
        SiteRequestModel()
          ..serverId = 1
          ..title = 'Q'
          ..status = 'pending'
          ..statusLabel = 'Ожидает согласования руководителем проекта'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel =
              'Заявка на материалы для учебного конкурса поставщиков цемента'
          ..materialName = 'Цемент М500, мешки для склада';
    final longTitleRequest =
        SiteRequestModel()
          ..serverId = 2
          ..title = 'Учебный конкурс поставщиков цемента для нового корпуса'
          ..status = 'approved'
          ..statusLabel = 'Одобрена'
          ..priority = 'medium'
          ..priorityLabel = 'Средний'
          ..requestType = 'material_request'
          ..requestTypeLabel = 'Заявка на материалы'
          ..description =
              'Подробное описание заявки, которое должно отображаться целиком';

    await tester.pumpWidget(
      MaterialApp(
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                SiteRequestCard(request: shortTitleRequest, onTap: () {}),
                SiteRequestCard(request: longTitleRequest, onTap: () {}),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('Q'), findsOneWidget);
    expect(
      find.text(
        'Ожидает согласования руководителем проекта',
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Заявка на материалы для учебного конкурса поставщиков цемента',
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Учебный конкурс поставщиков цемента для нового корпуса',
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Подробное описание заявки, которое должно отображаться целиком',
        skipOffstage: false,
      ),
      findsOneWidget,
    );
    expect(find.text('Одобрена'), findsOneWidget);
  });
}

SiteRequestModel _request({
  required String status,
  required String statusLabel,
  int? assignedTo,
  Map<String, Object?>? assignedUser,
  String? deliveryStatus,
  List<Map<String, Object?>> transitions = const [],
}) {
  return SiteRequestModel.fromJson({
    'id': 1,
    'title': 'Заявка на цемент',
    'status': status,
    'status_label': statusLabel,
    'priority': 'medium',
    'priority_label': 'Средний',
    'request_type': 'material_request',
    'request_type_label': 'Материалы',
    'assigned_to': assignedTo,
    'assigned_user': assignedUser,
    'available_transitions': transitions,
    if (deliveryStatus != null) 'delivery_summary': {'status': deliveryStatus},
  });
}

Widget _card(
  SiteRequestModel request, {
  VoidCallback? onTap,
  String? primaryActionLabel,
  VoidCallback? onPrimaryAction,
}) {
  return MaterialApp(
    home: Scaffold(
      body: SiteRequestCard(
        request: request,
        onTap: onTap ?? () {},
        primaryActionLabel: primaryActionLabel,
        onPrimaryAction: onPrimaryAction,
      ),
    ),
  );
}
