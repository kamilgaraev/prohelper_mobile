import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/features/most_assistant/presentation/most_assistant_chat_screen.dart';
import 'package:prohelpers_mobile/features/most_assistant/data/most_chat_models.dart';
import 'package:prohelpers_mobile/features/most_assistant/data/most_chat_repository.dart';
import 'package:prohelpers_mobile/features/most_assistant/domain/most_chat_provider.dart';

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
  bool expireInput = false;
  bool acceptedBeforeExpiry = false;
  Completer<void>? turnGate;
  final attemptedIds = <String>[];
  final lookedUpIds = <String>[];
  int accepts = 0;
  int acks = 0;
  List<MostMessage> history = [];
  @override
  Future<List<MostTurn>> turns(String conversation, CancelToken cancel) async {
    await turnGate?.future;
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
  ) async {
    lookedUpIds.add(inputId);
    return turn;
  }

  @override
  Future<MostTurn> accept(
    String conversation,
    MostPendingInput input,
    CancelToken cancel,
  ) async {
    accepts++;
    attemptedIds.add(input.id);
    if (expireInput) {
      if (acceptedBeforeExpiry) {
        turn = MostTurn(
          id: turnId,
          conversationId: conversation,
          inputId: input.id,
          state: 'running',
        );
      }
      final request = RequestOptions(path: '');
      throw DioException(
        requestOptions: request,
        response: Response(requestOptions: request, statusCode: 410),
      );
    }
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
            home: MostAssistantChatScreen(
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

  test('expired unaccepted input can be edited after restart', () async {
    const expiredId = '01930000-0000-7000-8000-000000000003';
    const original = 'Сохранённый вопрос';
    final repository = _Repository()..expireInput = true;
    TestWidgetsFlutterBinding.ensureInitialized();
    FlutterSecureStorage.setMockInitialValues({});
    final store = MostPendingStore();
    await store.save(
      '1_2',
      conversation,
      const MostPendingInput(expiredId, original),
    );
    const key = (scope: scope, id: conversation);
    final first = MostChatNotifier(repository, store, key);
    addTearDown(() {
      if (first.mounted) first.dispose();
    });
    await first.initialize();
    await first.retryPending();
    expect(repository.lookedUpIds, [expiredId, expiredId]);
    expect(repository.attemptedIds, [expiredId]);
    expect(first.state.pendingRejected, isTrue);
    expect(first.state.pending?.text, original);
    first.dispose();
    final restoredStore = MostPendingStore();
    final reopened = MostChatNotifier(repository, restoredStore, key);
    addTearDown(reopened.dispose);
    await reopened.initialize();
    expect(reopened.state.pendingRejected, isTrue);
    expect(reopened.state.pending?.text, original);
    expect(reopened.state.pending?.rejectionStatus, 410);
    expect(repository.attemptedIds, [expiredId]);
    await reopened.retryPending();
    expect(await reopened.send(original), isFalse);
    expect(repository.attemptedIds, [expiredId]);
    repository.expireInput = false;
    expect(
      await reopened.send('Исправленный вопрос', replaceRejected: true),
      isTrue,
    );
    expect(repository.attemptedIds, hasLength(2));
    final newId = repository.attemptedIds.last;
    expect(newId, isNot(expiredId));
    expect(newId[14], '7');
    expect(repository.turn?.inputId, newId);
    expect(await restoredStore.read('1_2', conversation), isNull);
  });

  test(
    'expiry response does not release an existing accepted input for replacement',
    () async {
      const expiredId = '01930000-0000-7000-8000-000000000003';
      final repository =
          _Repository()
            ..expireInput = true
            ..acceptedBeforeExpiry = true;
      final store =
          _Store()..pending = const MostPendingInput(expiredId, 'Вопрос');
      final notifier = MostChatNotifier(repository, store, (
        scope: scope,
        id: conversation,
      ));
      addTearDown(notifier.dispose);
      await notifier.initialize();
      await notifier.retryPending();
      expect(repository.lookedUpIds, [expiredId, expiredId]);
      expect(repository.attemptedIds, [expiredId]);
      expect(notifier.state.pendingRejected, isFalse);
      expect(notifier.state.active, isTrue);
      expect(store.pending, isNull);
    },
  );

  test('history refresh publishes busy before network completion', () async {
    final repository = _Repository();
    final notifier = MostChatNotifier(repository, _Store(), (
      scope: scope,
      id: conversation,
    ));
    addTearDown(notifier.dispose);
    await notifier.initialize();
    final gate = Completer<void>();
    repository.turnGate = gate;
    final refresh = notifier.refresh();
    expect(notifier.state.busy, isTrue);
    expect(await notifier.send('Вопрос'), isFalse);
    expect(repository.accepts, 0);
    gate.complete();
    await refresh;
    expect(notifier.state.busy, isFalse);
    expect(await notifier.send('Вопрос'), isTrue);
    expect(repository.accepts, 1);
  });

  testWidgets(
    'rejected input is editable and retains its stored ID until explicit send',
    (tester) async {
      const expiredId = '01930000-0000-7000-8000-000000000003';
      final repository = _Repository();
      final store =
          _Store()
            ..pending = const MostPendingInput(
              expiredId,
              'Сохранённый вопрос',
              rejectionStatus: 410,
            );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mostChatScopeProvider.overrideWithValue(scope),
            mostChatRepositoryProvider.overrideWithValue(repository),
            mostPendingStoreProvider.overrideWithValue(store),
          ],
          child: const MaterialApp(
            home: MostAssistantChatScreen(
              scope: scope,
              conversationId: conversation,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Изменить сообщение'), findsOneWidget);
      expect(find.text('Повторить отправку'), findsNothing);
      await tester.tap(find.text('Изменить сообщение'));
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.enabled, isTrue);
      expect(field.controller?.text, 'Сохранённый вопрос');
      expect(store.pending?.id, expiredId);
      expect(repository.accepts, 0);
      await tester.enterText(find.byType(TextField), 'Исправленный вопрос');
      await tester.tap(find.byTooltip('Отправить'));
      await tester.pumpAndSettle();
      expect(repository.accepts, 1);
      expect(repository.attemptedIds.single, isNot(expiredId));
      expect(store.pending, isNull);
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
