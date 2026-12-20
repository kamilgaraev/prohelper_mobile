import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/most_chat_models.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/most_chat_repository.dart';
import 'package:prohelpers_mobile/features/ai_assistant/domain/most_chat_provider.dart';
import 'package:prohelpers_mobile/features/ai_assistant/presentation/ai_assistant_chat_screen.dart';
import 'package:prohelpers_mobile/features/ai_assistant/presentation/ai_assistant_home_screen.dart';

const scope = (user: 1, organization: 2, session: 'session', version: 1);
const conversation = '01930000-0000-7000-8000-000000000001';

class _Repository extends MostChatRepository {
  _Repository() : super(Dio());
  int creates = 0;
  final item = MostConversation(conversation, DateTime.utc(2026, 12, 20));
  @override
  Future<List<MostConversation>> conversations(CancelToken cancel) async => [
    item,
  ];
  @override
  Future<MostConversation> create(CancelToken cancel) async {
    creates++;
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
        child: const MaterialApp(home: AiAssistantHomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey(conversation)), findsOneWidget);
    await tester.tap(find.text('Новый чат'));
    await tester.pumpAndSettle();
    expect(repository.creates, 1);
    expect(
      tester
          .widget<AiAssistantChatScreen>(find.byType(AiAssistantChatScreen))
          .conversationId,
      conversation,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
