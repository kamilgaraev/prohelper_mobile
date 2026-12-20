import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/most_assistant/data/most_chat_models.dart';
import 'package:prohelpers_mobile/features/most_assistant/data/most_chat_repository.dart';
import 'package:prohelpers_mobile/features/most_assistant/domain/most_chat_provider.dart';
import 'package:prohelpers_mobile/features/most_assistant/presentation/most_assistant_chat_screen.dart';
import 'package:prohelpers_mobile/features/most_assistant/presentation/most_assistant_home_screen.dart';

const scope = (user: 1, organization: 2, session: 'session', version: 1);
const conversation = '01930000-0000-7000-8000-000000000001';

class _Repository extends MostChatRepository {
  _Repository() : super(Dio());
  int creates = 0;
  Completer<void>? createGate;
  CancelToken? creationToken;
  final item = MostConversation(conversation, DateTime.utc(2026, 12, 20));
  @override
  Future<List<MostConversation>> conversations(CancelToken cancel) async => [
    item,
  ];
  @override
  Future<MostConversation> create(CancelToken cancel) async {
    creates++;
    creationToken = cancel;
    await createGate?.future;
    return item;
  }

  @override
  Future<List<MostTurn>> turns(String conversation, CancelToken cancel) async =>
      [];
  @override
  Future<List<MostMessage>> messages(
    String conversation,
    CancelToken cancel,
  ) async => [];
}

class _Store extends MostPendingStore {
  @override
  Future<MostPendingInput?> read(String owner, String conversation) async =>
      null;
}

void main() {
  testWidgets('opens new conversation using the server UUID', (tester) async {
    final repository = _Repository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mostChatScopeProvider.overrideWithValue(scope),
          mostChatRepositoryProvider.overrideWithValue(repository),
          mostPendingStoreProvider.overrideWithValue(_Store()),
        ],
        child: const MaterialApp(home: MostAssistantHomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(conversation)), findsOneWidget);
    expect(find.byTooltip('Меню помощника'), findsNothing);
    expect(find.text('Баланс сервисов'), findsNothing);
    expect(find.text('Обработка документов'), findsNothing);
    await tester.tap(find.text('Новый чат'));
    await tester.pumpAndSettle();
    expect(repository.creates, 1);
    expect(
      tester
          .widget<MostAssistantChatScreen>(find.byType(MostAssistantChatScreen))
          .conversationId,
      conversation,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'organization switch cancels in-flight creation without opening another scope',
    (tester) async {
      final repository = _Repository()..createGate = Completer<void>();
      final current = StateProvider<MostChatScope?>((ref) => scope);
      final container = ProviderContainer(
        overrides: [
          mostChatScopeProvider.overrideWith((ref) => ref.watch(current)),
          mostChatRepositoryProvider.overrideWithValue(repository),
          mostPendingStoreProvider.overrideWithValue(_Store()),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: MostAssistantHomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Новый чат'));
      await tester.pump();
      expect(repository.creates, 1);
      expect(
        container.read(mostConversationCreationProvider(scope)).isLoading,
        isTrue,
      );
      container.read(current.notifier).state = (
        user: 1,
        organization: 3,
        session: 'new',
        version: 2,
      );
      await tester.pump();
      expect(repository.creationToken?.isCancelled, isTrue);
      repository.createGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(MostAssistantChatScreen), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
