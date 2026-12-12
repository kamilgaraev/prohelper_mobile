import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/ai_assistant_models.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/ai_assistant_repository.dart';
import 'package:prohelpers_mobile/features/ai_assistant/presentation/ai_assistant_home_screen.dart';
import 'package:prohelpers_mobile/features/ai_assistant/presentation/ai_assistant_credits_screen.dart';

void main() {
  testWidgets('shows shadow billing as estimate and does not offer purchase', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAssistantRepositoryProvider.overrideWithValue(
            _ShadowCreditsRepository(),
          ),
        ],
        child: const MaterialApp(home: AiAssistantCreditsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Списания выключены. Показана оценка расхода, фактическое списание — 0.',
      ),
      findsOneWidget,
    );
    expect(find.byType(OutlinedButton), findsNothing);
  });

  testWidgets('shows new chat and the latest conversation before statistics', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(720, 1280);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiAssistantRepositoryProvider.overrideWithValue(_Repository()),
        ],
        child: MaterialApp(
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: const TextScaler.linear(1.3)),
                child: child!,
              ),
          home: const AiAssistantHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final button = find.widgetWithText(FilledButton, 'Новый чат');
    final title = find.text('Сроки по корпусу 2');
    expect(button.hitTestable(), findsOneWidget);
    expect(title.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(title).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(button).dy),
    );
    expect(find.text('Статистика помощника'), findsNothing);
    await tester.tap(find.byTooltip('Найти диалог'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Поставка');
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(find.text('Остатки материалов'), findsOneWidget);
    await tester.tap(find.byTooltip('Закрыть поиск'));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Меню помощника'));
    await tester.pumpAndSettle();
    for (final item in ['Документы', 'Память', 'Баланс', 'Статистика']) {
      expect(find.text(item), findsOneWidget);
    }
    await tester.tap(find.text('Статистика'));
    await tester.pumpAndSettle();
    expect(find.text('Статистика помощника'), findsOneWidget);
    expect(find.text('Запросов: 0'), findsOneWidget);
  });
}

class _Repository extends AiAssistantRepository {
  _Repository() : super(Dio());

  @override
  Future<AiAssistantHomeModel> fetchHome() async => const AiAssistantHomeModel(
    usage: AiUsageModel(
      monthlyLimit: null,
      used: 0,
      remaining: null,
      percentageUsed: null,
    ),
    conversations: [
      AiConversationModel(
        id: 1,
        title: 'Сроки по корпусу 2',
        createdAt: null,
        updatedAt: null,
        lastMessagePreview: 'Монтаж каркаса отстаёт на четыре дня.',
      ),
      AiConversationModel(
        id: 2,
        title: 'Остатки материалов',
        createdAt: null,
        updatedAt: null,
        lastMessagePreview: 'Следующая поставка запланирована на завтра.',
      ),
    ],
  );
}

class _ShadowCreditsRepository extends AiAssistantRepository {
  _ShadowCreditsRepository() : super(Dio());

  @override
  Future<AiCreditsBalanceModel> fetchCreditsBalance() async =>
      const AiCreditsBalanceModel(
        organizationName: 'Организация',
        unit: 'ед. МОСТ',
        base: '5000.00',
        purchased: '0.00',
        reserved: '0.00',
        available: '5000.00',
        chargingEnabled: false,
        billingMode: 'shadow',
        canPurchase: false,
        packPurchaseEnabled: false,
        packs: [
          AiCreditPack(
            id: 'ai-credits-1000',
            unitsMinor: 100000,
            amountMinor: 50000,
          ),
        ],
      );
}
