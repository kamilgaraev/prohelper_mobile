import 'dart:async';

import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/providers/module_provider.dart';
import '../../../core/services/permission_service.dart';
import '../../auth/domain/auth_provider.dart';
import '../../auth/domain/auth_session_provider.dart';
import '../data/most_chat_models.dart';
import '../data/most_chat_repository.dart';

typedef MostChatScope =
    ({int user, int organization, String? session, int version});
typedef MostChatKey = ({MostChatScope scope, String id});

final mostChatScopeProvider = Provider<MostChatScope?>((ref) {
  if (ref.watch(authOrganizationSwitchCountProvider) > 0) return null;
  final version = ref.watch(authSessionVersionProvider);
  final auth = ref.watch(authProvider);
  if (auth is! AuthAuthenticated || auth.needsReauthentication) return null;
  final organization = auth.user.currentOrganizationId;
  if (organization == null || organization <= 0 || auth.user.serverId <= 0) {
    return null;
  }
  final permissions = ref.watch(permissionServiceProvider);
  if (!permissions.canAccessModule(AppModule.aiAssistant) ||
      !permissions.hasPermission('ai_assistant.chat')) {
    return null;
  }
  return (
    user: auth.user.serverId,
    organization: organization,
    session: auth.sessionIdentity?.sessionId,
    version: version,
  );
});

final mostConversationsProvider = FutureProvider.autoDispose
    .family<List<MostConversation>, MostChatScope>((ref, scope) async {
      if (ref.watch(mostChatScopeProvider) != scope) {
        throw StateError('session');
      }
      final cancel = CancelToken();
      ref.onDispose(cancel.cancel);
      return ref.watch(mostChatRepositoryProvider).conversations(cancel);
    });

final mostConversationCreationProvider = StateNotifierProvider.autoDispose
    .family<
      MostConversationCreationNotifier,
      AsyncValue<MostConversation?>,
      MostChatScope
    >((ref, scope) {
      final notifier = MostConversationCreationNotifier(
        ref.watch(mostChatRepositoryProvider),
        () => ref.invalidate(mostConversationsProvider(scope)),
      );
      if (ref.watch(mostChatScopeProvider) != scope) notifier.revoke();
      return notifier;
    });

class MostConversationCreationNotifier
    extends StateNotifier<AsyncValue<MostConversation?>> {
  MostConversationCreationNotifier(this._repository, this._onCreated)
    : super(const AsyncData(null));
  final MostChatRepository _repository;
  final void Function() _onCreated;
  final _cancel = CancelToken();
  bool get _valid => mounted && !_cancel.isCancelled;

  Future<MostConversation?> create() async {
    if (!_valid || state.isLoading) return null;
    state = const AsyncLoading();
    try {
      final created = await _repository.create(_cancel);
      if (!_valid) return null;
      state = AsyncData(created);
      _onCreated();
      return created;
    } catch (error, stack) {
      if (_valid) state = AsyncError(error, stack);
      return null;
    }
  }

  void revoke() {
    _cancel.cancel();
    if (mounted) state = const AsyncData(null);
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }
}

class MostChatState {
  const MostChatState({
    this.messages = const [],
    this.turns = const [],
    this.pending,
    this.busy = true,
    this.loaded = false,
    this.blocked = false,
    this.error,
  });
  final List<MostMessage> messages;
  final List<MostTurn> turns;
  final MostPendingInput? pending;
  bool get pendingRejected =>
      const {410, 422}.contains(pending?.rejectionStatus);
  final bool busy;
  final bool loaded;
  final bool blocked;
  final String? error;
  bool get active => turns.any((turn) => turn.active);
}

final mostChatProvider = StateNotifierProvider.autoDispose
    .family<MostChatNotifier, MostChatState, MostChatKey>((ref, key) {
      final notifier = MostChatNotifier(
        ref.watch(mostChatRepositoryProvider),
        ref.watch(mostPendingStoreProvider),
        key,
      );
      if (ref.watch(mostChatScopeProvider) != key.scope) {
        notifier.revoke();
      } else {
        unawaited(notifier.initialize());
      }
      return notifier;
    });

class MostChatNotifier extends StateNotifier<MostChatState> {
  MostChatNotifier(this._repository, this._store, this._key)
    : super(const MostChatState());
  final MostChatRepository _repository;
  final MostPendingStore _store;
  final MostChatKey _key;
  final _cancel = CancelToken();
  final _acknowledged = <String>{};
  final _acking = <String>{};
  List<MostMessage> _messages = [];
  List<MostTurn> _turns = [];
  MostPendingInput? _pending;
  bool _busy = true;
  bool _pendingLoaded = false;
  bool _loaded = false;
  bool _blocked = false;
  String? _error;
  Timer? _timer;
  String get _owner => '${_key.scope.user}_${_key.scope.organization}';
  bool get _valid => mounted && !_cancel.isCancelled;

  void _emit() {
    if (!mounted) return;
    state = MostChatState(
      messages: List.unmodifiable(_messages),
      turns: List.unmodifiable(_turns),
      pending: _pending,
      busy: _busy,
      loaded: _loaded,
      blocked: _blocked,
      error: _error,
    );
  }

  Future<void> initialize() async {
    try {
      await _refresh();
    } catch (error) {
      if (_valid) _failure(error);
    } finally {
      _finish();
    }
  }

  Future<void> _refresh() async {
    if (!_pendingLoaded) {
      final pending = await _store.read(_owner, _key.id);
      if (!_valid) return;
      _pending = pending;
      _pendingLoaded = true;
    }
    final turns = await _repository.turns(_key.id, _cancel);
    if (!_valid) return;
    final messages = await _repository.messages(_key.id, _cancel);
    if (!_valid) return;
    _turns = turns;
    _messages = messages;
    if (_pending != null && turns.any((turn) => turn.inputId == _pending!.id)) {
      await _store.clear(_owner, _key.id);
      if (!_valid) return;
      _pending = null;
    }
    _loaded = true;
    _error = _rejectionMessage;
  }

  Future<void> refresh() async {
    if (!_valid || _busy) return;
    _busy = true;
    _emit();
    try {
      await _refresh();
    } catch (error) {
      if (_valid) _failure(error);
    } finally {
      _finish();
    }
  }

  Future<bool> send(String text, {bool replaceRejected = false}) async {
    if (!_valid ||
        _busy ||
        !_loaded ||
        (_pending != null && !(replaceRejected && state.pendingRejected)) ||
        state.active ||
        text.trim().isEmpty) {
      return false;
    }
    _busy = true;
    _pending = MostPendingInput(mostInputId(), text);
    _emit();
    try {
      await _store.save(_owner, _key.id, _pending!);
      if (_valid) await _acceptPending(checkExisting: false);
    } catch (error) {
      if (_valid) _failure(error);
    } finally {
      _finish();
    }
    return true;
  }

  Future<void> retryPending() async {
    if (!_valid || _busy || _pending == null || state.pendingRejected) return;
    _busy = true;
    _emit();
    try {
      await _store.save(_owner, _key.id, _pending!);
      if (!_valid) return;
      await _acceptPending(checkExisting: true);
    } catch (error) {
      if (_valid) _failure(error);
    } finally {
      _finish();
    }
  }

  Future<void> _acceptPending({required bool checkExisting}) async {
    final input = _pending!;
    MostTurn? turn;
    try {
      turn =
          checkExisting
              ? await _repository.inputStatus(_key.id, input.id, _cancel)
              : null;
      if (!_valid) return;
      turn ??= await _repository.accept(_key.id, input, _cancel);
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (!_valid || (status != 410 && status != 422)) rethrow;
      turn = await _repository.inputStatus(_key.id, input.id, _cancel);
      if (!_valid) return;
      if (turn == null) {
        final rejected = MostPendingInput(
          input.id,
          input.text,
          rejectionStatus: status,
        );
        _pending = rejected;
        await _store.save(_owner, _key.id, rejected);
        rethrow;
      }
    }
    if (!_valid) return;
    final accepted = turn;
    _turns = [accepted, ..._turns.where((item) => item.id != accepted.id)];
    await _refresh();
  }

  Future<void> stop(String turnId) async {
    if (!_valid ||
        _busy ||
        !_turns.any((turn) => turn.id == turnId && turn.active)) {
      return;
    }
    _busy = true;
    _emit();
    try {
      await _repository.stop(_key.id, turnId, _cancel);
      if (_valid) await _refresh();
    } catch (error) {
      if (_valid) _failure(error);
    } finally {
      _finish();
    }
  }

  Future<void> acknowledge(MostMessage message) async {
    if (!_valid ||
        !message.available ||
        message.role != 'assistant' ||
        !_messages.any(
          (current) =>
              current.id == message.id &&
              current.available &&
              current.text == message.text,
        ) ||
        !message.ackRequired ||
        message.text == null ||
        _acknowledged.contains(message.id) ||
        !_acking.add(message.id)) {
      return;
    }
    try {
      await _repository.acknowledge(_key.id, message.id, _cancel);
      if (_valid) _acknowledged.add(message.id);
    } catch (error) {
      if (_valid && _accessDenied(error)) revoke();
    } finally {
      _acking.remove(message.id);
    }
  }

  bool _accessDenied(Object error) =>
      error is DioException &&
      const {401, 403, 404}.contains(error.response?.statusCode);

  String? get _rejectionMessage => switch (_pending?.rejectionStatus) {
    410 =>
      'Срок повторной отправки истёк. Проверьте сообщение и отправьте заново.',
    422 => 'Сервер отклонил сообщение. Проверьте текст.',
    _ => null,
  };

  void _failure(Object error) {
    if (_accessDenied(error)) {
      revoke();
      return;
    }
    _error =
        _rejectionMessage ??
        'Не удалось связаться с помощником. Повторите попытку.';
  }

  void _finish() {
    if (!_valid) return;
    _busy = false;
    _emit();
    _timer?.cancel();
    _timer = Timer(
      state.active || _pending != null
          ? const Duration(seconds: 2)
          : const Duration(seconds: 15),
      refresh,
    );
  }

  void revoke() {
    _cancel.cancel();
    _timer?.cancel();
    _blocked = true;
    _messages = [];
    _turns = [];
    _pending = null;
    _busy = false;
    _error = 'Доступ к диалогу недоступен.';
    _emit();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _cancel.cancel();
    super.dispose();
  }
}
