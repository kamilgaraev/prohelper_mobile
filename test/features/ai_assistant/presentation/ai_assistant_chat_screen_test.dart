import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/ai_assistant/presentation/ai_assistant_chat_screen.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/most_chat_models.dart';
import 'package:prohelpers_mobile/features/ai_assistant/data/most_chat_repository.dart';
import 'package:prohelpers_mobile/features/ai_assistant/domain/most_chat_provider.dart';

const scope = (user: 1, organization: 2, session: 'session', version: 1);
const conversation = '01930000-0000-7000-8000-000000000001';
const turnId = '01930000-0000-7000-8000-000000000002';

class _Store extends MostPendingStore {
  MostPendingInput? pending;
  @override
  Future<MostPendingInput?> read(String owner, String conversation) async =>
      pending;
  @override
  Future<void> save(
    String owner,
    String conversation,
    MostPendingInput input,
  ) async {
    pending = input;
  }

  @override
  Future<void> clear(String owner, String conversation) async {
    pending = null;
  }
}

class _Repository extends MostChatRepository {
  _Repository() : super(Dio());
  MostTurn? turn;
  bool loseResponse = false;
  bool denied = false;
  int accepts = 0;
  int acks = 0;
  List<MostMessage> history = [];
  @override
  Future<List<MostTurn>> turns(String conversation, CancelToken cancel) async {
    if (denied) {
      throw DioException(
        requestOptions: RequestOptions(path: ''),
        response: Response(
          requestOptions: RequestOptions(path: ''),
          statusCode: 403,
        ),
      );
    }
    return [if (turn != null) turn!];
  }

  @override
  Future<List<MostMessage>> messages(
    String conversation,
    CancelToken cancel,
  ) async => history;
  @override
  Future<void> acknowledge(
    String conversation,
    String messageId,
    CancelToken cancel,
  ) async {
    acks++;
  }

  @override
  Future<MostTurn?> inputStatus(
    String conversation,
    String inputId,
    CancelToken cancel,
  ) async => turn;
  @override
  Future<MostTurn> accept(
    String conversation,
    MostPendingInput input,
    CancelToken cancel,
  ) async {
    accepts++;
    turn = MostTurn(
      id: turnId,
      conversationId: conversation,
      inputId: input.id,
      state: 'running',
    );
    if (loseResponse) throw StateError('timeout');
    return turn!;
  }

  @override
  Future<MostTurn> stop(
    String conversation,
    String turnId,
    CancelToken cancel,
  ) async {
    turn = MostTurn(
      id: turnId,
      conversationId: conversation,
      inputId: turn!.inputId,
      state: 'stopped',
    );
    return turn!;
  }
}

void main() {
  testWidgets(
    'renders text before acknowledging and revokes across organization switch',
    (tester) async {
      final current = StateProvider<MostChatScope?>((ref) => scope);
      final repo =
          _Repository()
            ..history = [
              const MostMessage(
                id: '01930000-0000-7000-8000-000000000003',
                conversationId: conversation,
                turnId: turnId,
                sequence: 1,
                role: 'assistant',
                text: 'Точный текст\n**часть**',
                available: true,
                ackRequired: true,
              ),
            ];
      final container = ProviderContainer(
        overrides: [
          mostChatScopeProvider.overrideWith((ref) => ref.watch(current)),
          mostChatRepositoryProvider.overrideWithValue(repo),
          mostPendingStoreProvider.overrideWithValue(_Store()),
        ],
      );
      addTearDown(container.dispose);
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: AiAssistantChatScreen(
              scope: scope,
              conversationId: conversation,
            ),
          ),
        ),
      );
      expect(repo.acks, 0);
      await tester.pump();
      await tester.pump();
      expect(find.text('Точный текст\n**часть**'), findsOneWidget);
      expect(repo.acks, 1);
      expect(tester.takeException(), isNull);
      container.read(current.notifier).state = (
        user: 1,
        organization: 3,
        session: 'new',
        version: 2,
      );
      await tester.pump();
      expect(find.text('Точный текст\n**часть**'), findsNothing);
      expect(find.text('Доступ к диалогу недоступен.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'lost acceptance is recovered after reopening without creating duplicate',
    () async {
      final repository = _Repository()..loseResponse = true;
      final store = _Store();
      final key = (scope: scope, id: conversation);
      final first = MostChatNotifier(repository, store, key);
      await first.initialize();
      await first.send('Вопрос');
      expect(first.state.pending?.id, repository.turn?.inputId);
      expect(repository.accepts, 1);
      first.dispose();
      final reopened = MostChatNotifier(repository, store, key);
      addTearDown(reopened.dispose);
      await reopened.initialize();
      expect(store.pending, isNull);
      expect(reopened.state.active, isTrue);
      expect(repository.accepts, 1);
      await reopened.stop(turnId);
      expect(reopened.state.active, isFalse);
      repository.denied = true;
      await reopened.refresh();
      expect(reopened.state.blocked, isTrue);
      expect(reopened.state.turns, isEmpty);
    },
  );
}
