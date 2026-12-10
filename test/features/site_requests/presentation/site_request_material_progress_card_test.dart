import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_material_progress.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/widgets/site_request_material_progress_card.dart';

void main() {
  Map<String, dynamic> payload() => {
    'quantities_confirmed': true,
    'is_complete': false,
    'unit': 'т',
    'requested_quantity': 8,
    'warehouse_accepted_quantity': 4,
    'warehouse_rejected_quantity': 1,
    'site_received_quantity': 0,
    'site_accepted_quantity': 0,
    'remaining_quantity': 8,
    'schedule_risk': 'unknown',
  };

  Future<void> show(
    WidgetTester tester,
    Map<String, dynamic>? data, {
    double scale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: SiteRequestMaterialProgressCard(
                progress:
                    data == null
                        ? null
                        : SiteRequestMaterialProgress.fromJson(data),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
    'разделяет складскую приёмку, отклонение и получение на объекте',
    (tester) async {
      await show(tester, payload());
      expect(find.text('Принято на складе'), findsOneWidget);
      expect(find.text('4 т'), findsOneWidget);
      expect(find.text('Отклонено на складе'), findsOneWidget);
      expect(find.text('1 т'), findsOneWidget);
      expect(
        find.text('Осталось получить и принять на объекте'),
        findsOneWidget,
      );
      expect(find.text('8 т'), findsNWidgets(2));
      expect(find.text('Материалы приняты'), findsNothing);
      expect(find.text('Получена полностью'), findsNothing);
      expect(find.text('Срок остатка не подтверждён'), findsOneWidget);
      expect(find.text('Не подтверждён'), findsOneWidget);
    },
  );

  testWidgets(
    'полная приёмка на объекте закрывает остаток без обещания новой поставки',
    (tester) async {
      await show(tester, {
        ...payload(),
        'site_received_quantity': 8,
        'site_accepted_quantity': 8,
        'remaining_quantity': 0,
        'is_complete': true,
        'schedule_risk': 'complete',
      });
      expect(find.text('Получена полностью'), findsOneWidget);
      expect(find.text('0 т'), findsOneWidget);
      expect(find.text('План оставшейся поставки на объект'), findsNothing);
    },
  );

  testWidgets('несовместимые единицы не превращаются в подтверждённый остаток', (
    tester,
  ) async {
    await show(tester, {
      ...payload(),
      'quantities_confirmed': false,
      'remaining_quantity': null,
      'site_accepted_quantity': null,
    });
    expect(
      find.text(
        'Принятое количество не подтверждено. Проверьте материал, единицы и входной контроль.',
      ),
      findsOneWidget,
    );
    expect(find.text('Принято на объекте'), findsNothing);
    expect(find.text('Получено на объекте'), findsOneWidget);
    expect(find.text('Принято на складе'), findsOneWidget);
    expect(find.text('4 т'), findsOneWidget);
    expect(find.text('0 т'), findsOneWidget);
    expect(find.text('Получена полностью'), findsNothing);
  });

  testWidgets(
    'старый сервер и старый кеш не подтверждают объект по складскому флагу',
    (tester) async {
      await show(tester, null);
      expect(
        find.textContaining('Складская приёмка не закрывает потребность'),
        findsOneWidget,
      );
      expect(find.text('Материалы приняты'), findsNothing);
    },
  );

  testWidgets(
    'показывает только подтверждённую дату и риск при крупном шрифте в тёмной теме',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await show(
        tester,
        {
          ...payload(),
          'remaining_delivery_date': '2026-12-14',
          'schedule_risk': 'late',
          'responsible_user': {'id': 9, 'name': 'Анна Снабжение'},
        },
        scale: 1.8,
        brightness: Brightness.dark,
      );
      expect(find.text('14.12.2026'), findsOneWidget);
      expect(find.text('Анна Снабжение'), findsOneWidget);
      expect(
        find.text('Есть риск опоздания оставшейся поставки'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'DTO отбрасывает нечисловые количества и сохраняет совместимость отсутствующего поля',
    () {
      final progress = SiteRequestMaterialProgress.fromJson({
        ...payload(),
        'remaining_quantity': 'NaN',
      });
      expect(progress.quantitiesConfirmed, isFalse);
      expect(progress.isComplete, isFalse);
      final request = SiteRequestModel.fromJson({
        'id': 1,
        'title': 'Арматура',
        'status': 'approved',
        'priority': 'medium',
        'request_type': 'material_request',
        'material_progress': payload(),
      });
      expect(request.materialProgress?.warehouseAcceptedQuantity, 4);
    },
  );
}
