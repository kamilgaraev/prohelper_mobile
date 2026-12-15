import 'dart:async';
import 'package:flutter/material.dart';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:image_picker/image_picker.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/error/user_message.dart';
import '../../../core/models/user_context.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/providers/context_provider.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_loading_state.dart';
import '../../../core/widgets/industrial_card.dart';
import '../../projects/domain/projects_provider.dart';
import '../../auth/domain/auth_provider.dart';
import '../../actions/presentation/mobile_action_search.dart';
import '../../knowledge_hub/domain/knowledge_hub_provider.dart';
import '../../knowledge_hub/presentation/knowledge_article_screen.dart';
import '../../../core/providers/module_provider.dart';
import '../data/assistant_source_navigation.dart';
import '../data/ai_assistant_draft_turn_store.dart';
import '../data/ai_assistant_models.dart';
import '../data/ai_assistant_repository.dart';
import 'ai_assistant_menu.dart';
import 'ai_assistant_sharing_screen.dart';
import 'ai_assistant_presentation_view.dart';

const _progressLabels = <String, List<String>>{
  'rag_search': [
    'Ищу информацию',
    'Информация собрана',
    'Поиск информации прерван',
  ],
  'estimates': [
    'Проверяю сметы',
    'Сметы проверены',
    'Не удалось проверить сметы',
  ],
  'estimate_position_search': [
    'Поиск позиций сметы',
    'Поиск позиций сметы завершён',
    'Не удалось завершить поиск позиций сметы',
  ],
  'estimate_position_read': [
    'Чтение позиции сметы',
    'Чтение позиции сметы завершено',
    'Не удалось прочитать позицию сметы',
  ],
  'warehouse': [
    'Проверяю склад',
    'Склад проверен',
    'Не удалось проверить склад',
  ],
  'projects': [
    'Проверяю проекты',
    'Проекты проверены',
    'Не удалось проверить проекты',
  ],
  'contracts': [
    'Проверяю договоры',
    'Договоры проверены',
    'Не удалось проверить договоры',
  ],
  'procurement': [
    'Проверяю закупки',
    'Закупки проверены',
    'Не удалось проверить закупки',
  ],
  'schedule': [
    'Проверяю график',
    'График проверен',
    'Не удалось проверить график',
  ],
  'work_volumes': [
    'Проверяю объёмы работ',
    'Объёмы работ проверены',
    'Не удалось проверить объёмы работ',
  ],
  'materials': [
    'Проверяю материалы',
    'Материалы проверены',
    'Не удалось проверить материалы',
  ],
  'reports': [
    'Проверяю отчёты',
    'Отчёты проверены',
    'Не удалось проверить отчёты',
  ],
  'financial_data': [
    'Проверяю финансовые данные',
    'Финансовые данные проверены',
    'Не удалось проверить финансовые данные',
  ],
  'record_check': [
    'Проверяю запись',
    'Запись проверена',
    'Не удалось проверить запись',
  ],
  'composing': ['Собираю ответ', 'Ответ собран', 'Не удалось собрать ответ'],
};

List<AiAssistantProgressModel> _mergeProgress(
  List<AiAssistantProgressModel> current,
  List<AiAssistantProgressModel> incoming,
) {
  final byId = <int, AiAssistantProgressModel>{
    for (final step in current) step.id: step,
  };
  for (final step in incoming) {
    byId[step.id] = step;
  }
  final result =
      byId.values.toList()..sort((left, right) => left.id.compareTo(right.id));
  return result
      .skip(result.length > 24 ? result.length - 24 : 0)
      .toList(growable: false);
}

String _progressLabel(AiAssistantProgressModel step) =>
    _progressLabels[step.code]?[switch (step.state) {
      'completed' => 1,
      'failed' => 2,
      _ => 0,
    }] ??
    'Запрос обрабатывается';

(String, String?) _progressIdentity(AiAssistantProgressModel step) => (
  step.code,
  step.key,
);

String _currentActivity(
  String? stage,
  List<AiAssistantProgressModel> progress,
) {
  if (const {
    'generating',
    'verifying',
    'cancel_requested',
    'recovering',
  }.contains(stage)) {
    return _stageLabels[stage]!;
  }
  final latestByStep = <(String, String?), AiAssistantProgressModel>{};
  for (final step in progress) {
    latestByStep[_progressIdentity(step)] = step;
  }
  final active =
      latestByStep.values.where((step) => step.state == 'started').toList()
        ..sort((left, right) => right.id.compareTo(left.id));
  if (active.isNotEmpty) {
    return _progressLabel(active.first);
  }
  return _stageLabels[stage] ?? 'Запрос обрабатывается';
}

List<AiAssistantProgressModel> _progressHistory(
  List<AiAssistantProgressModel> progress,
) {
  final byStep = <(String, String?), AiAssistantProgressModel>{};
  for (final step in progress) {
    if (step.state == 'completed' || step.state == 'failed') {
      byStep[_progressIdentity(step)] = step;
    }
  }
  final result =
      byStep.values.toList()
        ..sort((left, right) => left.id.compareTo(right.id));
  return result;
}

const _stageLabels = <String, String>{
  'queued': 'В очереди',
  'reading': 'Анализирую данные',
  'preparing': 'Проверяю доступ',
  'access': 'Проверяю доступ',
  'searching': 'Ищу доступные источники',
  'tools': 'Получаю данные',
  'generating': 'Формирую ответ',
  'verifying': 'Проверяю ответ',
  'validating': 'Проверяю ответ',
  'cancel_requested': 'Останавливаю обработку запроса',
  'cancelled': 'Запрос остановлен',
  'failed': 'Не удалось завершить запрос',
  'sending': 'Отправляю запрос',
  'recovering': 'Проверяю состояние запроса',
};

class AiAssistantChatScreen extends ConsumerStatefulWidget {
  const AiAssistantChatScreen({
    super.key,
    this.conversationId,
    this.initialPrompt,
  });

  final int? conversationId;
  final String? initialPrompt;

  @override
  ConsumerState<AiAssistantChatScreen> createState() =>
      _AiAssistantChatScreenState();
}

enum _ActionOperation { execute, cancel }

class _AiAssistantChatScreenState extends ConsumerState<AiAssistantChatScreen> {
  static const _expiredQuoteMessage =
      'Оценка истекла. Рассчитайте стоимость снова.';
  static const _sourceBaseUrl = String.fromEnvironment(
    'ASSISTANT_SOURCE_BASE_URL',
    defaultValue: 'https://lk.xn--1-xtbgmf.xn--p1ai',
  );
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  List<AiMessageModel> _messages = const [];
  bool _isLoading = true;
  bool _isSending = false;
  bool _isPreviewLoading = false;
  _ActionOperation? _actionOperation;
  String? _error;
  String? _actionError;
  int? _conversationId;
  String? _conversationTitle;
  final _latestMessageKey = GlobalKey();
  final _historyCenter = UniqueKey();
  int _olderMessages = 0;
  AiActionPreviewModel? _activePreview;
  CancelToken? _sendCancelToken;
  int _requestRevision = 0;
  int _conversationScopeRevision = 0;
  String? _progress;
  List<AiAssistantProgressModel> _progressSteps = const [];
  final Map<int, List<AiAssistantProgressModel>> _progressByMessageId = {};
  String? _activeRequestId;
  AiAssistantRepository? _activeRequestRepository;
  Timer? _progressTimer;
  Timer? _elapsedTimer;
  int? _elapsedSeconds;
  DateTime? _elapsedReferenceAt;
  int _elapsedReferenceSeconds = 0;
  bool _hasServerElapsed = false;
  AiAssistantInterimResult? _interimResult;
  int _interimRevision = 0;
  int? _pollingRevision;
  bool _cancelRequested = false;
  DateTime? _requestStartedAt;
  bool _isQuoting = false;
  String? _quotingRequestId;
  int? _nextHistoryPage;
  int? _historyRevision;
  bool _canWrite = true;
  bool _canManageParticipants = false;
  _PendingChat? _failedRequest;
  final ImagePicker _imagePicker = ImagePicker();
  List<_DraftImage> _draftImages = const [];
  ({List<_DraftImage> images, int imageRevision, int textRevision})?
  _submittedDraft;
  bool _isUploadingImage = false;
  double? _imageUploadProgress;
  String? _imageError;
  int _draftRevision = 0;
  int _draftTextRevision = 0;
  int _uploadRevision = 0;
  bool _isOpeningSource = false;

  bool get _isActionBusy => _actionOperation != null;

  @override
  void initState() {
    super.initState();
    _conversationId = widget.conversationId;
    ref.listenManual(
      authProvider.select(
        (state) => (state.user?.serverId, state.user?.currentOrganizationId),
      ),
      (previous, next) {
        if (previous != next) _resetForOrganizationChange();
      },
    );
    _controller.text = widget.initialPrompt ?? '';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bootstrap();
    });
  }

  @override
  void didUpdateWidget(covariant AiAssistantChatScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _detachSending();
      _quotingRequestId = null;
      _isQuoting = false;
      _draftRevision++;
      _uploadRevision++;
      _conversationId = widget.conversationId;
      _conversationTitle = null;
      _olderMessages = 0;
      _draftImages = const [];
      _isUploadingImage = false;
      _imageUploadProgress = null;
      _imageError = null;
      _messages = const [];
      _activePreview = null;
      _isPreviewLoading = false;
      _actionOperation = null;
      _actionError = null;
      _progressSteps = const [];
      _progressByMessageId.clear();
      _failedRequest = null;
      _bootstrap();
    }
  }

  @override
  void dispose() {
    _detachSending(updateUi: false);
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (!mounted) return;
    if (_conversationId != null) {
      await _loadConversation(_conversationId!);
      return;
    }

    final revision = _requestRevision;
    final scope = _draftScope();
    final draftRequest =
        scope == null
            ? null
            : await ref.read(aiAssistantDraftTurnStoreProvider).read(scope);
    if (!mounted || revision != _requestRevision) return;
    setState(() {
      _isLoading = false;
    });
    if (draftRequest != null) {
      _observeRequest(draftRequest, recovering: true);
      return;
    }

    if ((widget.initialPrompt ?? '').trim().isNotEmpty) {
      await _sendMessage(widget.initialPrompt!.trim());
    }
  }

  AiAssistantDraftScope? _draftScope() {
    final user = ref.read(authProvider).user;
    final userId = user?.serverId;
    final organizationId = user?.currentOrganizationId;
    return userId == null || organizationId == null
        ? null
        : (userId: userId, organizationId: organizationId);
  }

  void _forgetDraftRequest(String requestId) {
    final scope = _draftScope();
    if (scope != null) {
      final store = ref.read(aiAssistantDraftTurnStoreProvider);
      unawaited(store.read(scope).then((_) => store.forget(scope, requestId)));
    }
  }

  Future<void> _loadConversation(int id) async {
    final requestRevision = ++_requestRevision;
    setState(() {
      _isLoading = true;
      _error = null;
      _actionError = null;
      _activePreview = null;
      _isPreviewLoading = false;
      _actionOperation = null;
    });

    try {
      final details = await ref
          .read(aiAssistantRepositoryProvider)
          .fetchConversation(id);

      if (!mounted || requestRevision != _requestRevision) return;
      setState(() {
        _conversationId = details.conversation.id;
        _conversationTitle = details.conversation.title.trim();
        _olderMessages = 0;
        _canWrite = details.conversation.canWrite;
        _canManageParticipants = details.conversation.canManageParticipants;
        _messages = details.messages;
        _nextHistoryPage = null;
      });

      final historyRequest = await _loadHistory(id, requestRevision);
      if (!mounted || requestRevision != _requestRevision) return;
      setState(() => _isLoading = false);
      final activeRequest = historyRequest ?? details.activeRequest;
      if (!_isSending && activeRequest?.isActive == true) {
        _observeRequest(activeRequest!.requestId, snapshot: activeRequest);
      }
      _revealLatestMessage();
    } catch (error) {
      if (!mounted || requestRevision != _requestRevision) return;
      setState(() {
        _error = UserMessage.fromError(error);
        _isLoading = false;
      });
    }
  }

  Future<AiAssistantChatRequest?> _loadHistory(
    int id,
    int revision, {
    int page = 1,
  }) async {
    if (_historyRevision == revision) return null;
    _historyRevision = revision;
    try {
      final result = await ref
          .read(aiAssistantRepositoryProvider)
          .fetchMessages(id, page: page);
      if (!mounted || revision != _requestRevision || id != _conversationId) {
        return null;
      }
      setState(() {
        final previousCount = _messages.length;
        final combined =
            page == 1 ? result.items : [...result.items, ..._messages];
        final ids = <int>{};
        _messages = combined.where((message) => ids.add(message.id)).toList();
        if (page > 1) _olderMessages += _messages.length - previousCount;
        _nextHistoryPage = result.nextPage;
      });
      return result.activeRequest;
    } catch (error) {
      if (mounted && revision == _requestRevision) {
        _showSnackBar(_resolveError(error));
      }
      return null;
    } finally {
      if (_historyRevision == revision) _historyRevision = null;
    }
  }

  void _observeRequest(
    String requestId, {
    AiAssistantChatRequest? snapshot,
    bool recovering = false,
  }) {
    final revision = ++_requestRevision;
    final conversationId = _conversationId;
    if (requestId != _activeRequestId) _resetTurnProgress();
    _activeRequestId = requestId;
    _activeRequestRepository = ref.read(aiAssistantRepositoryProvider);
    _requestStartedAt = DateTime.now();
    _cancelRequested = snapshot?.isCancellationPending ?? _cancelRequested;
    setState(() {
      _isSending = true;
      _error = null;
      _progressSteps = snapshot?.progress ?? const [];
      _interimResult = null;
      if (snapshot != null) {
        _updateElapsedClock(snapshot);
        _updateInterimResult(snapshot);
      }
      _progress =
          _cancelRequested
              ? 'Останавливаю обработку'
              : _currentActivity(
                recovering
                    ? 'recovering'
                    : snapshot?.stage ?? snapshot?.runStatus,
                _progressSteps,
              );
    });
    _startPolling(requestId, revision, conversationId);
  }

  void _startPolling(String requestId, int revision, int? conversationId) {
    _progressTimer?.cancel();
    _progressTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _pollProgress(requestId, revision, conversationId),
    );
    unawaited(_pollProgress(requestId, revision, conversationId));
  }

  Future<void> _pollProgress(
    String requestId,
    int revision,
    int? conversationId,
  ) async {
    if (_pollingRevision == revision ||
        !mounted ||
        revision != _requestRevision ||
        requestId != _activeRequestId) {
      return;
    }
    if (_requestStartedAt != null &&
        DateTime.now().difference(_requestStartedAt!) >
            const Duration(minutes: 9)) {
      _progressTimer?.cancel();
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      setState(() {
        _isSending = false;
        _progress = null;
        _interimResult = null;
        _error =
            'Ответ задерживается. Проверьте результат этого запроса позже.';
      });
      return;
    }
    _pollingRevision = revision;
    var checkingStatus = true;
    try {
      final repository =
          _activeRequestRepository ??
          ref.read<AiAssistantRepository>(aiAssistantRepositoryProvider);
      var progress = await repository.fetchChatRequest(
        requestId,
        conversationId: conversationId,
      );
      if (!mounted ||
          revision != _requestRevision ||
          requestId != _activeRequestId ||
          conversationId != _conversationId) {
        return;
      }
      if (progress.runStatus == 'not_submitted' && !_cancelRequested) {
        final pending = _failedRequest;
        if (pending == null) {
          _failRequest('Запрос не отправлен. Введите вопрос снова.');
          return;
        }
        if (pending.quote.hasExpired(serverExpiry: progress.quoteExpiresAt)) {
          _failRequest(_expiredQuoteMessage, restoreQuotedDraft: true);
          return;
        }
        checkingStatus = false;
        progress = await _submitRequest(repository, pending);
        if (!mounted ||
            revision != _requestRevision ||
            requestId != _activeRequestId) {
          return;
        }
      }
      _applyRequestSnapshot(progress, conversationId);
    } catch (error) {
      if (!mounted ||
          revision != _requestRevision ||
          requestId != _activeRequestId ||
          conversationId != _conversationId) {
        return;
      }
      if (error is ApiException &&
          error.message == 'Получен ответ для другого запроса.') {
        _failRequest(error.message);
        return;
      }
      if (error is ApiException &&
          const {401, 403, 404, 409, 422}.contains(error.statusCode)) {
        _rejectRequest(error, checkingStatus: checkingStatus);
        return;
      }
      if (mounted && revision == _requestRevision && _isSending) {
        setState(() {
          _progress = 'Проверяю состояние запроса';
        });
      }
    } finally {
      if (_pollingRevision == revision) _pollingRevision = null;
    }
  }

  bool _applyRequestSnapshot(
    AiAssistantChatRequest request,
    int? conversationId,
  ) {
    final result = request.result;
    if (request.runStatus == 'completed') {
      if (result == null) return false;
      _completeRequest(result, conversationId, progress: request.progress);
      return true;
    }
    if (request.isTerminal) {
      _failRequest(
        request.runStatus == 'cancelled'
            ? 'Запрос остановлен.'
            : 'Ассистент не смог подготовить ответ. Попробуйте новый запрос.',
      );
      return true;
    }
    final steps = _mergeProgress(_progressSteps, request.progress);
    final previousInterim = _interimResult;
    setState(() {
      _progressSteps = steps;
      _cancelRequested = _cancelRequested || request.isCancellationPending;
      _updateElapsedClock(request);
      _updateInterimResult(request);
      _progress =
          _cancelRequested
              ? 'Останавливаю обработку'
              : _currentActivity(request.stage ?? request.runStatus, steps);
    });
    if (_interimResult != null &&
        _interimResult?.revision != previousInterim?.revision &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter < 80) {
      _revealLatestMessage();
    }
    return false;
  }

  void _updateElapsedClock(AiAssistantChatRequest request) {
    if (!request.isActive) return;
    final now = DateTime.now();
    final acceptedAt = request.acceptedAt;
    final serverElapsed =
        request.elapsedSeconds ??
        (acceptedAt == null
            ? null
            : max(0, now.difference(acceptedAt).inSeconds));
    final current = _elapsedSeconds;
    if (current == null ||
        (serverElapsed != null &&
            (!_hasServerElapsed || serverElapsed > current))) {
      _elapsedSeconds = serverElapsed ?? 0;
      _elapsedReferenceSeconds = _elapsedSeconds!;
      _elapsedReferenceAt = now;
    }
    if (serverElapsed != null) _hasServerElapsed = true;
    _elapsedTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_isSending) return;
      final wallSeconds =
          _elapsedReferenceSeconds +
          DateTime.now().difference(_elapsedReferenceAt!).inSeconds;
      setState(() => _elapsedSeconds = max(_elapsedSeconds! + 1, wallSeconds));
    });
  }

  void _updateInterimResult(AiAssistantChatRequest request) {
    final interim =
        request.isActive && !_cancelRequested ? request.interimResult : null;
    if (interim == null) {
      _interimResult = null;
      return;
    }
    if (interim.revision >= _interimRevision) {
      _interimResult = interim;
      _interimRevision = interim.revision;
    }
  }

  void _resetTurnProgress() {
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _elapsedSeconds = null;
    _elapsedReferenceAt = null;
    _elapsedReferenceSeconds = 0;
    _hasServerElapsed = false;
    _interimResult = null;
    _interimRevision = 0;
  }

  String get _elapsedLabel {
    final elapsed = _elapsedSeconds ?? 0;
    return '${(elapsed ~/ 60).toString().padLeft(2, '0')}:${(elapsed % 60).toString().padLeft(2, '0')}';
  }

  void _completeRequest(
    AiAssistantChatResult result,
    int? conversationAtSend, {
    List<AiAssistantProgressModel> progress = const [],
  }) {
    if (!mounted ||
        result.requestId != _activeRequestId ||
        conversationAtSend != _conversationId ||
        (conversationAtSend != null &&
            result.conversationId != conversationAtSend)) {
      return;
    }
    _progressTimer?.cancel();
    _resetTurnProgress();
    final reloadHistory = _failedRequest == null;
    final completedProgress = _mergeProgress(
      _mergeProgress(_progressSteps, progress),
      result.progress,
    );
    final progressHistory = _progressHistory(completedProgress);
    if (result.message != null && progressHistory.isNotEmpty) {
      _progressByMessageId[result.message!.id] = progressHistory;
    }
    _activeRequestId = null;
    _sendCancelToken = null;
    _activeRequestRepository = null;
    _cancelRequested = false;
    _forgetDraftRequest(result.requestId);
    setState(() {
      _conversationId = result.conversationId;
      if (conversationAtSend == null) _canManageParticipants = true;
      _failedRequest = null;
      _submittedDraft = null;
      if (result.message != null &&
          !_messages.any((item) => item.id == result.message!.id)) {
        _messages = [..._messages, result.message!];
      }
      _isSending = false;
      _progress = null;
      _progressSteps = const [];
      _error = null;
    });
    final chargedMinor = result.publication?.chargedMinor;
    final charge =
        chargedMinor == null
            ? result.creditUsage?.actualCharge
            : formatAiMinor(chargedMinor);
    if (charge != null && (double.tryParse(charge) ?? 0) > 0) {
      _showSnackBar('Списано: $charge ед. МОСТ');
    } else if (result.creditUsage?.chargingEnabled == false) {
      _showSnackBar('Списания выключены. За этот запрос списано 0 ед. МОСТ.');
    }
    if (reloadHistory) {
      unawaited(
        _refreshAfterRecovery(
          result.conversationId,
          _conversationScopeRevision,
        ),
      );
    }
    if (_isReadingLatest) _revealLatestMessage();
  }

  Future<void> _refreshAfterRecovery(
    int conversationId,
    int scopeRevision,
  ) async {
    bool isCurrentScope() =>
        mounted &&
        scopeRevision == _conversationScopeRevision &&
        conversationId == _conversationId;

    try {
      final details = await ref
          .read(aiAssistantRepositoryProvider)
          .fetchConversation(conversationId);
      if (!isCurrentScope()) return;
      final ids = <int>{};
      final userRequests = <String>{};
      setState(() {
        _conversationTitle = details.conversation.title.trim();
        _canWrite = details.conversation.canWrite;
        _canManageParticipants = details.conversation.canManageParticipants;
        _messages = [...details.messages, ..._messages]
            .where((message) {
              if (!ids.add(message.id)) return false;
              final requestId = message.metadata?['request_id'];
              return !message.isUser ||
                  requestId is! String ||
                  requestId.isEmpty ||
                  userRequests.add(requestId);
            })
            .toList(growable: false);
      });
      if (_isReadingLatest) _revealLatestMessage();
    } catch (error) {
      if (isCurrentScope()) {
        _showSnackBar(_resolveError(error));
      }
    }
  }

  void _rejectRequest(ApiException error, {bool checkingStatus = false}) {
    final checkHistory =
        checkingStatus &&
        _failedRequest != null &&
        const {404, 422}.contains(error.statusCode);
    _failRequest(
      checkHistory
          ? 'Проверьте историю диалога. Если запрос не принят, рассчитайте стоимость снова.'
          : _resolveError(error),
      restoreQuotedDraft: const {404, 409, 422}.contains(error.statusCode),
    );
  }

  void _failRequest(String message, {bool restoreQuotedDraft = false}) {
    final pending = _failedRequest;
    final requestId = _activeRequestId;
    final submitted = _submittedDraft;
    final quotedDraft =
        restoreQuotedDraft &&
                !_cancelRequested &&
                pending != null &&
                pending.requestId == requestId &&
                pending.conversationId == _conversationId &&
                submitted?.imageRevision == _draftRevision &&
                submitted?.textRevision == _draftTextRevision
            ? submitted
            : null;
    _cancelRequested = false;
    _submittedDraft = null;
    if (requestId != null) _forgetDraftRequest(requestId);
    _progressTimer?.cancel();
    _resetTurnProgress();
    _activeRequestId = null;
    _sendCancelToken = null;
    _activeRequestRepository = null;
    setState(() {
      _isSending = false;
      _progress = null;
      _progressSteps = const [];
      _error = message;
      if (pending != null) {
        _messages =
            _messages.where((item) => item.id != pending.optimisticId).toList();
        if ((!restoreQuotedDraft || quotedDraft != null) &&
            _controller.text.isEmpty) {
          _controller.text = pending.message;
        }
        if (quotedDraft != null && quotedDraft.images.isNotEmpty) {
          _draftImages = quotedDraft.images;
          _draftRevision++;
        }
      }
      _failedRequest = null;
    });
  }

  void _detachSending({bool updateUi = true}) {
    _progressTimer?.cancel();
    _resetTurnProgress();
    _sendCancelToken?.cancel('Запрос отсоединён от текущего экрана.');
    _sendCancelToken = null;
    _activeRequestId = null;
    _activeRequestRepository = null;
    _cancelRequested = false;
    _submittedDraft = null;
    _requestRevision++;
    _conversationScopeRevision++;
    if (mounted && updateUi) {
      setState(() {
        _isSending = false;
        _progress = null;
        _progressSteps = const [];
      });
    } else {
      _isSending = false;
      _progress = null;
      _progressSteps = const [];
    }
  }

  void _recoverRequest() {
    if (_isSending) return;
    final activeRequestId = _activeRequestId;
    if (activeRequestId != null) {
      _observeRequest(activeRequestId, recovering: true);
    }
  }

  Future<void> _sendMessage([String? forcedValue]) async {
    final attachments = List<_DraftImage>.unmodifiable(_draftImages);
    final message =
        (forcedValue ?? _controller.text).trim().isEmpty &&
                attachments.isNotEmpty
            ? 'Проанализируй прикреплённое изображение.'
            : (forcedValue ?? _controller.text).trim();
    if (message.isEmpty ||
        _isLoading ||
        _isSending ||
        _isQuoting ||
        _isActionBusy ||
        _activeRequestId != null ||
        _failedRequest != null ||
        !_canWrite) {
      return;
    }

    _cancelRequested = false;
    final requestId = _newRequestId();
    final requestRevision = ++_requestRevision;
    final attachmentRevision = _draftRevision;
    final textRevision = _draftTextRevision;
    final attachmentIds = attachments.map((item) => item.metadata.id).toList();
    final conversationAtSend = _conversationId;
    final assistantContext = _assistantContext();
    const supportedSourcePreviews = [AiAssistantDocumentCellPreview.kind];
    setState(() => _isQuoting = true);
    _quotingRequestId = requestId;
    FocusScope.of(context).unfocus();
    final quote = await _confirmQuote(
      message,
      requestId,
      conversationAtSend,
      assistantContext,
      attachmentIds,
      supportedSourcePreviews,
    );
    if (!mounted || requestId != _quotingRequestId) return;
    setState(() => _isQuoting = false);
    _quotingRequestId = null;
    if (quote == null ||
        requestRevision != _requestRevision ||
        conversationAtSend != _conversationId ||
        attachmentRevision != _draftRevision ||
        textRevision != _draftTextRevision) {
      return;
    }
    if (quote.hasExpired()) {
      setState(() => _error = _expiredQuoteMessage);
      return;
    }
    _resetTurnProgress();
    final optimistic = AiMessageModel(
      id: DateTime.now().millisecondsSinceEpoch,
      role: 'user',
      content: message,
      createdAt: DateTime.now(),
      metadata: {'request_id': requestId},
      attachments: attachments.map((item) => item.metadata).toList(),
    );
    final pending = _PendingChat(
      requestId: requestId,
      message: message,
      conversationId: conversationAtSend,
      context: assistantContext,
      quote: quote,
      attachmentIds: attachmentIds,
      supportedSourcePreviews: supportedSourcePreviews,
      optimisticId: optimistic.id,
    );
    _failedRequest = pending;

    setState(() {
      _messages = [..._messages, optimistic];
      _isSending = true;
      _progress = 'Отправляю запрос';
      _progressSteps = const [];
      _error = null;
      _actionError = null;
      _activePreview = null;
      _draftImages = const [];
      _draftRevision++;
      _submittedDraft = (
        images: attachments,
        imageRevision: _draftRevision,
        textRevision: textRevision,
      );
      _imageError = null;
      if (forcedValue == null) {
        _controller.clear();
      }
    });

    _revealLatestMessage();

    try {
      _activeRequestId = requestId;
      _activeRequestRepository = ref.read(aiAssistantRepositoryProvider);
      final scope = _draftScope();
      if (conversationAtSend == null && scope != null) {
        ref.read(aiAssistantDraftTurnStoreProvider).track(scope, requestId);
      }
      _requestStartedAt = DateTime.now();
      final request = await _submitRequest(_activeRequestRepository!, pending);

      if (!mounted ||
          requestRevision != _requestRevision ||
          requestId != _activeRequestId ||
          conversationAtSend != _conversationId) {
        return;
      }
      if (!_applyRequestSnapshot(request, conversationAtSend)) {
        _startPolling(requestId, requestRevision, conversationAtSend);
      }
    } catch (error) {
      if (!mounted ||
          requestRevision != _requestRevision ||
          requestId != _activeRequestId ||
          conversationAtSend != _conversationId) {
        return;
      }
      if (error is ApiException &&
          {400, 401, 403, 404, 409, 422, 429}.contains(error.statusCode)) {
        _rejectRequest(error);
        return;
      }
      setState(() {
        _progress = 'Проверяю состояние запроса';
      });
      _startPolling(requestId, requestRevision, conversationAtSend);
    }
  }

  Future<void> _pickImage() async {
    if (_isUploadingImage || _draftImages.length >= 2) return;
    final revision = _draftRevision;
    final uploadRevision = ++_uploadRevision;
    final conversationAtPick = _conversationId;
    try {
      final file = await _imagePicker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 2048,
        maxHeight: 2048,
        imageQuality: 95,
      );
      if (file == null || !_isCurrentImagePick(revision, conversationAtPick)) {
        return;
      }
      final fileLength = await file.length();
      if (!_isCurrentImagePick(revision, conversationAtPick)) return;
      if (fileLength > 5 * 1024 * 1024) {
        setState(
          () => _imageError = 'Размер изображения не должен превышать 5 МБ.',
        );
        return;
      }
      final bytes = await file.readAsBytes();
      if (!_isCurrentImagePick(revision, conversationAtPick)) return;
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      ui.ImageDescriptor? descriptor;
      int width;
      int height;
      try {
        descriptor = await ui.ImageDescriptor.encoded(buffer);
        if (!_isCurrentImagePick(revision, conversationAtPick)) return;
        width = descriptor.width;
        height = descriptor.height;
      } finally {
        descriptor?.dispose();
        buffer.dispose();
      }
      if (width > 2048 || height > 2048) {
        setState(
          () =>
              _imageError =
                  'Стороны изображения не должны превышать 2048 пикселей.',
        );
        return;
      }
      final name = file.name;
      final extension = name.split('.').last.toLowerCase();
      final mime = switch (extension) {
        'png' => 'image/png',
        'webp' => 'image/webp',
        'jpg' || 'jpeg' => 'image/jpeg',
        _ => file.mimeType ?? '',
      };
      if (!_isCurrentImagePick(revision, conversationAtPick)) return;
      if (!{'image/jpeg', 'image/png', 'image/webp'}.contains(mime)) {
        setState(
          () => _imageError = 'Поддерживаются изображения JPEG, PNG и WEBP.',
        );
        return;
      }
      setState(() {
        _isUploadingImage = true;
        _imageUploadProgress = 0;
        _imageError = null;
      });
      final metadata = await ref
          .read(aiAssistantRepositoryProvider)
          .uploadImage(
            fileName: name,
            mime: mime,
            bytes: bytes,
            conversationId: conversationAtPick,
            onSendProgress: (sent, total) {
              if (!mounted || revision != _draftRevision || total <= 0) return;
              setState(() => _imageUploadProgress = sent / total);
            },
          );
      if (!mounted ||
          revision != _draftRevision ||
          conversationAtPick != _conversationId) {
        return;
      }
      setState(() {
        _draftImages = [..._draftImages, _DraftImage(metadata, bytes)];
        _draftRevision++;
      });
    } catch (error) {
      if (mounted && revision == _draftRevision) {
        setState(() => _imageError = _resolveError(error));
      }
    } finally {
      if (mounted && uploadRevision == _uploadRevision) {
        setState(() {
          _isUploadingImage = false;
          _imageUploadProgress = null;
        });
      }
    }
  }

  bool _isCurrentImagePick(int revision, int? conversationId) =>
      mounted &&
      revision == _draftRevision &&
      conversationId == _conversationId;

  void _removeDraftImage(_DraftImage image) {
    setState(() {
      _draftImages = _draftImages.where((item) => item != image).toList();
      _draftRevision++;
      _imageError = null;
    });
  }

  Future<AiCreditQuoteModel?> _confirmQuote(
    String message,
    String requestId,
    int? conversationId,
    Map<String, dynamic> assistantContext,
    List<String> attachmentIds,
    List<String> supportedSourcePreviews,
  ) async {
    try {
      final quote = await ref
          .read(aiAssistantRepositoryProvider)
          .quoteCredits(
            message: message,
            requestId: requestId,
            conversationId: conversationId,
            context: assistantContext,
            attachmentIds: attachmentIds,
            supportedSourcePreviews: supportedSourcePreviews,
          );
      if (!mounted || requestId != _quotingRequestId) return null;
      if (double.tryParse(quote.amount) == 0) return quote;
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (context) => AlertDialog(
              title: const Text('Оценка расхода'),
              content: Text(
                'Оценка до ${quote.amount} ${quote.unit}. Фактическое списание будет рассчитано после ответа.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Продолжить'),
                ),
              ],
            ),
      );
      return confirmed == true ? quote : null;
    } catch (error) {
      if (mounted) _showSnackBar(_resolveError(error));
      return null;
    }
  }

  Future<void> _stopSending() async {
    final requestId = _activeRequestId;
    final repository = _activeRequestRepository;
    if (requestId == null || repository == null || _cancelRequested) return;
    final revision = _requestRevision;
    final conversationId = _conversationId;
    setState(() {
      _cancelRequested = true;
      _progress = 'Останавливаю обработку';
      _interimResult = null;
    });
    try {
      final request = await repository.cancelRequest(
        requestId,
        conversationId: conversationId,
      );
      if (!mounted ||
          revision != _requestRevision ||
          requestId != _activeRequestId ||
          conversationId != _conversationId) {
        return;
      }
      if (!_applyRequestSnapshot(request, conversationId)) {
        _requestStartedAt = DateTime.now();
        _startPolling(requestId, revision, conversationId);
      }
    } catch (error) {
      if (mounted && revision == _requestRevision) {
        setState(() => _cancelRequested = false);
        _showSnackBar(
          'Сервер не подтвердил остановку. ${_resolveError(error)}',
        );
      }
    }
  }

  Future<AiAssistantChatRequest> _submitRequest(
    AiAssistantRepository repository,
    _PendingChat pending,
  ) {
    return repository.sendMessageRequest(
      message: pending.message,
      requestId: pending.requestId,
      conversationId: pending.conversationId,
      quoteId: pending.quote.id,
      context: pending.context,
      attachmentIds: pending.attachmentIds,
      supportedSourcePreviews: pending.supportedSourcePreviews,
      cancelToken: _sendCancelToken ??= CancelToken(),
    );
  }

  void _resetForOrganizationChange() {
    _detachSending(updateUi: false);
    _quotingRequestId = null;
    _isQuoting = false;
    _controller.clear();
    _uploadRevision++;
    _draftRevision++;
    if (!mounted) return;
    setState(() {
      _messages = const [];
      _progressSteps = const [];
      _progressByMessageId.clear();
      _draftImages = const [];
      _isUploadingImage = false;
      _imageUploadProgress = null;
      _imageError = null;
      _conversationId = null;
      _conversationTitle = null;
      _olderMessages = 0;
      _activePreview = null;
      _actionError = null;
      _error = null;
      _isSending = false;
      _progress = null;
      _isLoading = false;
      _isPreviewLoading = false;
      _actionOperation = null;
      _canWrite = true;
      _canManageParticipants = false;
      _nextHistoryPage = null;
      _failedRequest = null;
    });
  }

  String _newRequestId() {
    final random = Random.secure();
    String hex(int length) =>
        List.generate(
          length,
          (_) => random.nextInt(16).toRadixString(16),
        ).join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-${(8 + random.nextInt(4)).toRadixString(16)}${hex(3)}-${hex(12)}';
  }

  Future<void> _previewAction(AiAssistantActionModel action) async {
    if (_isSending || _isQuoting || _activeRequestId != null) return;
    if (action.type == 'navigate') {
      final navigation = action.target?['navigation'];
      final url =
          (navigation is Map ? navigation['url'] : null) ??
          action.target?['url'];
      final uri = ref
          .read(aiAssistantRepositoryProvider)
          .sourceUri(url?.toString());
      if (uri == null) {
        _showSnackBar('Ссылка недоступна.');
        return;
      }
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    if (!_canWrite) return;
    FocusScope.of(context).unfocus();
    final revision = _requestRevision;
    final conversation = _conversationId;
    if (_isPreviewLoading || _isActionBusy || !action.allowed) {
      return;
    }

    setState(() {
      _isPreviewLoading = true;
      _actionError = null;
      _activePreview = null;
    });

    try {
      final preview = await ref
          .read(aiAssistantRepositoryProvider)
          .previewAction(action: action, conversationId: _conversationId);

      if (!mounted ||
          revision != _requestRevision ||
          conversation != _conversationId) {
        return;
      }

      setState(() {
        _activePreview = preview;
        _isPreviewLoading = false;
      });
    } catch (error) {
      if (!mounted ||
          revision != _requestRevision ||
          conversation != _conversationId) {
        return;
      }

      setState(() {
        _actionError = _resolveError(error);
        _isPreviewLoading = false;
      });
    }

    _revealLatestMessage();
  }

  Future<void> _executeActivePreview() async {
    final revision = _requestRevision;
    final conversation = _conversationId;
    final preview = _activePreview;
    if (preview == null || _isActionBusy || !preview.executable) {
      return;
    }

    setState(() {
      _actionOperation = _ActionOperation.execute;
      _actionError = null;
    });

    try {
      final result = await ref
          .read(aiAssistantRepositoryProvider)
          .executeAction(preview: preview, conversationId: _conversationId);

      if (!mounted ||
          revision != _requestRevision ||
          conversation != _conversationId) {
        return;
      }

      setState(() {
        _activePreview = null;
        _actionOperation = null;
        if (_conversationId == null && result.message != null) {
          _messages = [..._messages, result.message!];
        }
      });

      if (_conversationId != null) {
        await _loadConversation(_conversationId!);
      } else if (result.messageText != null) {
        _showSnackBar(result.messageText!);
      }
    } catch (error) {
      if (!mounted ||
          revision != _requestRevision ||
          conversation != _conversationId) {
        return;
      }

      _failPreviewOperation(error);
    }

    _revealLatestMessage();
  }

  void _closeActionPreview() {
    if (_isActionBusy) return;
    setState(() {
      _activePreview = null;
      _actionError = null;
    });
  }

  Future<void> _cancelActivePreview() async {
    final conversation = _conversationId;
    final preview = _activePreview;
    if (conversation == null ||
        preview == null ||
        _isActionBusy ||
        !_canWrite) {
      return;
    }
    final scope = _conversationScopeRevision;
    bool stillActive() =>
        mounted &&
        scope == _conversationScopeRevision &&
        identical(preview, _activePreview) &&
        _actionOperation == _ActionOperation.cancel;

    setState(() {
      _actionOperation = _ActionOperation.cancel;
      _actionError = null;
    });
    try {
      await ref
          .read(aiAssistantRepositoryProvider)
          .cancelAction(preview: preview, conversationId: conversation);
      if (!stillActive()) return;
      setState(() {
        _actionOperation = null;
        _activePreview = null;
      });
      _showSnackBar('Действие отменено.');
    } catch (error) {
      if (!stillActive()) return;
      _failPreviewOperation(error);
    }
  }

  void _failPreviewOperation(Object error) {
    setState(() {
      _actionOperation = null;
      if (error is ApiException &&
          const {403, 409, 422}.contains(error.statusCode)) {
        _activePreview = null;
      }
      _actionError = _resolveError(error);
    });
  }

  String _resolveError(Object error) {
    if (error is ApiException) {
      return switch (error.statusCode) {
        403 => 'Диалог недоступен или у пользователя нет прав.',
        422 => UserMessage.fromError(error),
        429 => UserMessage.fromError(error),
        _ => UserMessage.fromError(error),
      };
    }

    return UserMessage.fromError(error);
  }

  bool get _isReadingLatest =>
      !_scrollController.hasClients ||
      _scrollController.position.extentAfter < 80;

  void _revealLatestMessage({int attempts = 0}) {
    final scope = _conversationScopeRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          scope != _conversationScopeRevision ||
          !_scrollController.hasClients) {
        return;
      }
      final position = _scrollController.position;
      if (_nextHistoryPage != null &&
          _olderMessages == 0 &&
          position.maxScrollExtent == 0 &&
          position.minScrollExtent < 0) {
        _scrollController.jumpTo(position.minScrollExtent);
        return;
      }
      final last = _latestMessageKey.currentContext;
      if (last != null) {
        Scrollable.ensureVisible(
          last,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      } else if (position.maxScrollExtent > 0 && attempts < 3) {
        _scrollController.jumpTo(position.maxScrollExtent);
        _revealLatestMessage(attempts: attempts + 1);
      }
    });
  }

  Future<void> _openReportArtifact(AiAssistantArtifact artifact) async {
    final revision = _requestRevision;
    AiDownloadedReport? report;
    var opened = false;
    try {
      report = await ref
          .read(aiAssistantRepositoryProvider)
          .downloadReport(artifact);
      if (!mounted || revision != _requestRevision) return;
      opened = (await OpenFilex.open(report.path)).type == ResultType.done;
      if (!opened) _showSnackBar('Не удалось открыть отчёт.');
    } catch (error) {
      if (mounted && revision == _requestRevision) {
        _showSnackBar(_resolveError(error));
      }
    } finally {
      if (report != null) {
        final downloaded = report;
        if (opened) {
          unawaited(
            Future<void>.delayed(
              const Duration(minutes: 2),
              downloaded.dispose,
            ),
          );
        } else {
          await downloaded.dispose();
        }
      }
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) {
      return;
    }

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  AssistantSourceTarget? _sourceTarget(AiAssistantEvidenceModel evidence) {
    final projectId =
        evidence.projectId ??
        (evidence.entityType == 'project' ? evidence.entityId : null);
    return resolveAssistantSourceTarget(
      evidence.url,
      sourceBaseUrl: _sourceBaseUrl,
      projectId: projectId,
    );
  }

  bool _canOpenSource(AiAssistantEvidenceModel evidence) {
    final target = _sourceTarget(evidence);
    if (target == null) return false;
    if (target.webPath != null || target.projectId != null) return true;
    return target.mobileRoute != null &&
        visibleMobileDestinations(
          ref.read(supportedMobileModulesProvider),
        ).any((item) => item.matches(target.mobileRoute!));
  }

  void _openKnowledgeArticle(
    AiAssistantKnowledgeSource source,
    AssistantKnowledgeArticleScope? scope,
  ) {
    if (scope == null ||
        ref.read(assistantKnowledgeArticleScopeProvider) != scope) {
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder:
            (_) => KnowledgeArticleScreen.fromAssistant(
              slug: source.slug,
              scope: scope,
            ),
      ),
    );
  }

  Future<void> _openDocumentSource(
    int messageId,
    int sourceIndex,
    AiAssistantPublishedSource source,
  ) async {
    final conversationId = _conversationId;
    final revision = _requestRevision;
    final session = _sourceSession(ref.read(authProvider));
    if (conversationId == null || session == null || _isOpeningSource) return;

    _isOpeningSource = true;
    try {
      final preview = await ref
          .read(aiAssistantRepositoryProvider)
          .fetchSourcePreview(
            conversationId: conversationId,
            messageId: messageId,
            sourceIndex: sourceIndex,
            expectedCellSource: source.cellLocator,
          );
      if (!mounted ||
          _conversationId != conversationId ||
          revision != _requestRevision ||
          _sourceSession(ref.read(authProvider)) != session) {
        return;
      }
      var sourceSessionChanged = false;
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder:
            (_) => Consumer(
              builder: (context, ref, _) {
                ref.listen(authProvider.select(_sourceSession), (_, current) {
                  if (current != session) sourceSessionChanged = true;
                });
                final isAuthorized =
                    ref.watch(authProvider.select(_sourceSession)) == session &&
                    !sourceSessionChanged;
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isAuthorized) ...[
                        Text(
                          preview.title,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 12),
                        ...switch (preview) {
                          AiAssistantSourceChunkPreview(
                            :final content,
                            :final truncated,
                          ) =>
                            [
                              SelectableText(content),
                              if (truncated)
                                const Text('Показана часть фрагмента.'),
                            ],
                          AiAssistantDocumentCellPreview(
                            :final address,
                            :final value,
                            :final unit,
                          ) =>
                            [
                              Text(address),
                              const SizedBox(height: 8),
                              SelectableText(value),
                              if (unit != null) Text(unit),
                            ],
                        },
                      ] else
                        const Text('Фрагмент источника недоступен.'),
                    ],
                  ),
                );
              },
            ),
      );
    } on ApiException catch (error) {
      if (mounted &&
          _conversationId == conversationId &&
          revision == _requestRevision &&
          _sourceSession(ref.read(authProvider)) == session) {
        _showSnackBar(_resolveError(error));
      }
    } finally {
      _isOpeningSource = false;
    }
  }

  static Object? _sourceSession(AuthState state) =>
      state is AuthAuthenticated &&
              !state.needsReauthentication &&
              state.user.serverId > 0 &&
              (state.user.currentOrganizationId ?? 0) > 0
          ? (
            state.user.serverId,
            state.user.currentOrganizationId,
            state.sessionIdentity?.sessionId,
          )
          : null;

  Future<void> _openAssistantSource(AiAssistantEvidenceModel evidence) async {
    final target = _sourceTarget(evidence);
    if (target != null && target.mobileRoute != null) {
      final destinations = visibleMobileDestinations(
        ref.read(supportedMobileModulesProvider),
      );
      final matchingDestinations = destinations
          .where((item) => item.matches(target.mobileRoute!))
          .toList(growable: false);
      final destination =
          matchingDestinations.isEmpty ? null : matchingDestinations.first;
      final selectedProject = ref.read(projectsProvider).selectedProject;
      final projectContextMatches =
          target.projectId == null ||
          selectedProject?.serverId.toString() == target.projectId;
      if (destination != null &&
          (!destination.requiresProject || projectContextMatches)) {
        await Navigator.of(
          context,
        ).push<void>(MaterialPageRoute<void>(builder: destination.builder));
        return;
      }
    }

    final webPath =
        target?.webPath ??
        (target?.projectId == null
            ? null
            : '/dashboard/projects/${Uri.encodeComponent(target!.projectId!)}');
    if (webPath != null) {
      final uri = ref.read(aiAssistantRepositoryProvider).sourceUri(webPath);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
        return;
      }
    }

    if (mounted) _showSnackBar('Переход к записи сейчас недоступен.');
  }

  Map<String, dynamic> _assistantContext() {
    final selectedProject = ref.read(projectsProvider).selectedProject;
    final userContext = ref.read(userContextProvider);
    final entityRefs = <Map<String, dynamic>>[];
    final filters = <String, dynamic>{};
    final uiState = <String, dynamic>{
      'assistant_path': 'mobile/ai-assistant/chat',
      'client': 'mobile',
      'user_context': _userContextSlug(userContext),
    };

    if (selectedProject != null) {
      entityRefs.add({
        'type': 'project',
        'id': selectedProject.serverId,
        'label': selectedProject.name,
      });
      filters['project_id'] = selectedProject.serverId;
      uiState['selected_project_id'] = selectedProject.serverId;
      uiState['selected_project_name'] = selectedProject.name;
    }

    return {
      'source_module': 'ai-assistant',
      'source_route': 'mobile/ai-assistant/chat',
      'entity_refs': entityRefs,
      'filters': filters,
      'ui_state': uiState,
    };
  }

  Widget _buildComposer(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_draftImages.isNotEmpty || _isUploadingImage)
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ..._draftImages.map(
                      (image) => Stack(
                        clipBehavior: Clip.none,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.memory(
                              image.bytes,
                              width: 64,
                              height: 64,
                              fit: BoxFit.cover,
                            ),
                          ),
                          Positioned(
                            right: 0,
                            top: 0,
                            child: IconButton.filledTonal(
                              tooltip: 'Удалить изображение',
                              constraints: const BoxConstraints.tightFor(
                                width: 48,
                                height: 48,
                              ),
                              onPressed:
                                  _isSending
                                      ? null
                                      : () => _removeDraftImage(image),
                              icon: const Icon(Icons.close, size: 16),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_isUploadingImage)
                      SizedBox(
                        width: 64,
                        height: 64,
                        child: Center(
                          child: CircularProgressIndicator(
                            value: _imageUploadProgress,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (_imageError != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _imageError!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              ),
            Row(
              children: [
                IconButton(
                  tooltip: 'Прикрепить изображение\n$_imageRequirements',
                  onPressed:
                      _isSending ||
                              _isUploadingImage ||
                              _draftImages.length >= 2
                          ? null
                          : _pickImage,
                  icon: const Icon(Icons.image_outlined),
                ),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    onChanged: (_) => _draftTextRevision++,
                    minLines: 1,
                    maxLines:
                        MediaQuery.viewInsetsOf(context).bottom > 0 ? 2 : 4,
                    style: AppTypography.bodyLarge(
                      context,
                    ).copyWith(fontWeight: FontWeight.w400, height: 1.4),
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      hintText: 'Сообщение',
                      hintMaxLines: 1,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 13,
                      ),
                      hintStyle: AppTypography.bodyLarge(context).copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w400,
                      ),
                      filled: true,
                      fillColor: theme.colorScheme.surface,
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(
                          color: theme.colorScheme.outlineVariant,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide(
                          color: theme.colorScheme.primary,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: 'Отправить сообщение',
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.square(48),
                      padding: EdgeInsets.zero,
                      shape: const CircleBorder(),
                    ),
                    onPressed:
                        _isSending ||
                                _isQuoting ||
                                _isActionBusy ||
                                _isUploadingImage ||
                                _activeRequestId != null
                            ? null
                            : () => _sendMessage(),
                    child: const Icon(Icons.send_rounded),
                  ),
                ),
              ],
            ),
            if (_draftImages.isNotEmpty || _isUploadingImage)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _imageRequirements,
                  style: AppTypography.caption(
                    context,
                  ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessage(
    BuildContext context,
    int index,
    AssistantKnowledgeArticleScope? articleScope,
  ) {
    final theme = Theme.of(context);
    if (_isSending && index == _messages.length) {
      final history = _progressHistory(_progressSteps);
      return Padding(
        key: _latestMessageKey,
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _progress ?? 'Запрос обрабатывается',
                          style: AppTypography.bodyMedium(context),
                        ),
                      ),
                      if (_elapsedSeconds != null)
                        Text(
                          'Прошло $_elapsedLabel',
                          style: AppTypography.caption(context),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (history.isNotEmpty)
              _AssistantProgressHistory(
                key: PageStorageKey(_activeRequestId),
                steps: history,
              ),
            if (_interimResult case final result?)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _AssistantInterimCard(result: result),
              ),
          ],
        ),
      );
    }

    final message = _messages[index];
    final isUser = message.isUser;
    final publication = isUser ? null : message.publication;
    final presentation = message.presentation;
    final answer =
        message.content.trim().isNotEmpty
            ? message.content
            : presentation?.leadingText ?? '';
    final exportTask = publication?.exportTask;
    final reportArtifacts =
        isUser
            ? const <AiAssistantArtifact>[]
            : [
              ...message.artifacts.where((artifact) => artifact.isReport),
              if (exportTask != null &&
                  !message.artifacts.any((artifact) => artifact.isReportTask))
                exportTask,
            ];
    final actions =
        isUser
            ? const <AiAssistantActionModel>[]
            : message.actions
                .where(
                  (action) => publication == null || action.type != 'navigate',
                )
                .toList(growable: false);
    final presentedSources =
        presentation == null
            ? const <int, AiAssistantPublishedSource>{}
            : message.presentationSources;
    final sourceLinks =
        isUser || publication != null
            ? const <AiAssistantEvidenceModel>[]
            : (presentation == null
                    ? message.evidence
                    : message.legacyPresentationLinks(presentedSources))
                .where(_canOpenSource)
                .toList();
    final bubbleColor = Color.alphaBlend(
      theme.colorScheme.primary.withValues(alpha: 0.13),
      theme.colorScheme.surface,
    );
    final bubbleTextColor =
        isUser
            ? _readableForeground(bubbleColor, theme.colorScheme.onSurface)
            : theme.colorScheme.onSurface;

    return Align(
      key:
          !_isSending && index == _messages.length - 1
              ? _latestMessageKey
              : null,
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: EdgeInsets.only(bottom: isUser ? 16 : 24),
        padding:
            isUser
                ? const EdgeInsets.symmetric(horizontal: 14, vertical: 10)
                : EdgeInsets.zero,
        constraints:
            isUser
                ? BoxConstraints(
                  maxWidth: min(600, MediaQuery.sizeOf(context).width * 0.83),
                )
                : null,
        decoration:
            isUser
                ? BoxDecoration(
                  color: bubbleColor,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(18),
                    topRight: Radius.circular(18),
                    bottomLeft: Radius.circular(18),
                    bottomRight: Radius.circular(5),
                  ),
                )
                : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (message.attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: message.attachments
                      .map(
                        (attachment) => _AuthenticatedAttachmentImage(
                          key: ValueKey(attachment.id),
                          attachment: attachment,
                        ),
                      )
                      .toList(growable: false),
                ),
              ),
            if (message.isGeneralInformation)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Общая информация · данные МОСТ не проверялись',
                  style: AppTypography.bodyMedium(context).copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            if (answer.isNotEmpty)
              SelectionArea(
                child: Text(
                  answer,
                  style: AppTypography.bodyLarge(context).copyWith(
                    color: bubbleTextColor,
                    height: isUser ? 1.4 : 1.5,
                    fontWeight: isUser ? FontWeight.w500 : FontWeight.w400,
                  ),
                ),
              ),
            if (publication != null)
              _PublishedAssistantDetails(
                publication: publication,
                showSources: presentation == null,
                knowledgeSources:
                    presentation == null && articleScope != null
                        ? message.knowledgeSources
                        : const [],
                onOpenArticle:
                    (source) => _openKnowledgeArticle(source, articleScope),
              ),
            if (presentation != null)
              AiAssistantPresentationView(
                presentation: presentation,
                sources: presentedSources,
                evidence: publication?.evidence ?? const [],
                canOpenArticle: articleScope != null,
                onOpenArticle:
                    (source) => _openKnowledgeArticle(source, articleScope),
                canOpenDocument:
                    _conversationId != null &&
                    message.id > 0 &&
                    _sourceSession(ref.read(authProvider)) != null,
                onOpenDocument:
                    (index, source) =>
                        _openDocumentSource(message.id, index, source),
              ),
            if (sourceLinks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _MessageLinks(
                  evidence: sourceLinks,
                  onOpen: _openAssistantSource,
                ),
              ),
            if (!isUser && _progressByMessageId.containsKey(message.id)) ...[
              const SizedBox(height: 10),
              _AssistantProgressHistory(
                key: PageStorageKey(message.id),
                steps: _progressByMessageId[message.id]!,
              ),
            ],
            if (reportArtifacts.isNotEmpty)
              ...reportArtifacts.map(
                (artifact) => Padding(
                  padding: EdgeInsets.only(top: answer.isEmpty ? 0 : 12),
                  child: _ReportArtifactCard(
                    artifact: artifact,
                    onOpen: () => _openReportArtifact(artifact),
                  ),
                ),
              ),
            if (actions.isNotEmpty)
              ...actions.map(
                (action) => Padding(
                  padding: EdgeInsets.only(
                    top: answer.isEmpty && reportArtifacts.isEmpty ? 0 : 12,
                  ),
                  child: _AssistantActionCard(
                    action: action,
                    isBusy:
                        _isPreviewLoading ||
                        _isActionBusy ||
                        _isSending ||
                        _isQuoting ||
                        _activeRequestId != null,
                    onPreview: () => _previewAction(action),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _messageList(BuildContext context, IndexedWidgetBuilder builder) {
    final count = _messages.length + (_isSending ? 1 : 0);
    return CustomScrollView(
      controller: _scrollController,
      center: _historyCenter,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        if (_nextHistoryPage != null)
          SliverToBoxAdapter(
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.onSurface,
              ),
              onPressed:
                  () => _loadHistory(
                    _conversationId!,
                    _requestRevision,
                    page: _nextHistoryPage!,
                  ),
              icon: const Icon(Icons.history_rounded),
              label: const Text('Ранние сообщения'),
            ),
          ),
        if (_olderMessages > 0)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            sliver: SliverList.builder(
              itemCount: _olderMessages,
              itemBuilder:
                  (context, index) =>
                      builder(context, _olderMessages - index - 1),
            ),
          ),
        SliverPadding(
          key: _historyCenter,
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 0),
          sliver: SliverList.builder(
            itemCount: count - _olderMessages,
            itemBuilder:
                (context, index) => builder(context, index + _olderMessages),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final articleScope = ref.watch(assistantKnowledgeArticleScopeProvider);

    final title =
        _conversationId == null
            ? 'Новый чат'
            : _conversationTitle?.isNotEmpty == true
            ? _conversationTitle!
            : 'Диалог #$_conversationId';
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        toolbarHeight: max(
          kToolbarHeight,
          MediaQuery.textScalerOf(context).scale(16) * 2.4 + 8,
        ),
        title: Tooltip(
          message: title,
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodyLarge(
              context,
            ).copyWith(fontWeight: FontWeight.w700, height: 1.15),
          ),
        ),
        actions: [
          if (_conversationId != null && _canManageParticipants)
            IconButton(
              tooltip: 'Доступ к чату',
              icon: const Icon(Icons.group_outlined),
              onPressed:
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder:
                          (_) => AiAssistantSharingScreen(
                            conversationId: _conversationId!,
                          ),
                    ),
                  ),
            ),
          const AiAssistantMenu(),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              children: [
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Material(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(16),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          children: [
                            Icon(
                              Icons.error_outline_rounded,
                              color: theme.colorScheme.onErrorContainer,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _error!,
                                style: AppTypography.bodyMedium(
                                  context,
                                ).copyWith(
                                  color: theme.colorScheme.onErrorContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (_error != null && _activeRequestId != null)
                  TextButton(
                    onPressed: _isSending ? null : _recoverRequest,
                    child: const Text('Проверить или возобновить запрос'),
                  ),
                Expanded(
                  child:
                      _isLoading
                          ? const AppLoadingState(message: 'Загружаем диалог')
                          : _messages.isEmpty && !_isSending
                          ? ListView(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 32,
                            ),
                            children: [
                              Icon(
                                Icons.auto_awesome_outlined,
                                size: 36,
                                color: theme.colorScheme.primary,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                _canWrite
                                    ? 'Что проверить?'
                                    : 'Сообщений пока нет',
                                textAlign: TextAlign.center,
                                style: AppTypography.h2(context),
                              ),
                              if (_canWrite) ...[
                                const SizedBox(height: 8),
                                Text(
                                  'Задайте вопрос о проекте или выберите пример.',
                                  textAlign: TextAlign.center,
                                  style: AppTypography.bodyMedium(
                                    context,
                                  ).copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                                const SizedBox(height: 22),
                                AiAssistantPrompts(
                                  prompts: _quickPrompts,
                                  onTap: (prompt) {
                                    _controller.text = prompt;
                                    _sendMessage(prompt);
                                  },
                                ),
                              ],
                            ],
                          )
                          : _messageList(
                            context,
                            (context, index) =>
                                _buildMessage(context, index, articleScope),
                          ),
                ),
                if (_activeRequestId != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: theme.colorScheme.onSurface,
                      ),
                      onPressed: _cancelRequested ? null : _stopSending,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Стоп'),
                    ),
                  ),
                if (_actionError != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: _ActionErrorPanel(message: _actionError!),
                  ),
                if (_activePreview != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: max(
                          80,
                          (MediaQuery.sizeOf(context).height -
                                  MediaQuery.viewInsetsOf(context).bottom -
                                  kToolbarHeight) *
                              0.5,
                        ),
                      ),
                      child: SingleChildScrollView(
                        child: _ActionPreviewPanel(
                          preview: _activePreview!,
                          operation: _actionOperation,
                          onExecute: _executeActivePreview,
                          onClose: _closeActionPreview,
                          onCancel:
                              _conversationId != null &&
                                      _activePreview!.action.id != null &&
                                      _canWrite
                                  ? _cancelActivePreview
                                  : null,
                        ),
                      ),
                    ),
                  ),
                if (!_canWrite)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Доступ только для просмотра.'),
                  )
                else
                  _buildComposer(context),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

const _imageRequirements =
    'До 2 изображений · JPEG, PNG или WEBP · до 5 МБ каждое';

String _userContextSlug(UserContext context) {
  return switch (context) {
    UserContext.field => 'field',
    UserContext.office => 'office',
  };
}

Color _readableForeground(Color background, Color preferred) {
  if (_contrastRatio(background, preferred) >= 4.5) {
    return preferred;
  }

  final whiteContrast = _contrastRatio(background, Colors.white);
  final blackContrast = _contrastRatio(background, Colors.black87);

  return whiteContrast >= blackContrast ? Colors.white : Colors.black87;
}

class _PublishedAssistantDetails extends StatelessWidget {
  static const _limitationLabels = {
    'document_search': 'Проверена только часть документов',
    'knowledge_search': 'Проверена только часть статей базы знаний',
    'schedule_window': 'Задачи проверены за ограниченный период',
  };

  const _PublishedAssistantDetails({
    required this.publication,
    required this.showSources,
    required this.knowledgeSources,
    required this.onOpenArticle,
  });

  final AiAssistantPublication publication;
  final bool showSources;
  final List<AiAssistantKnowledgeSource> knowledgeSources;
  final ValueChanged<AiAssistantKnowledgeSource> onOpenArticle;

  @override
  Widget build(BuildContext context) {
    final detail = switch (publication.outcome) {
      'no_match' => 'В проверенной области совпадений нет.',
      'ambiguous' => 'Найдено несколько совпадений.',
      'denied' => 'Доступ к данным ограничен.',
      'unavailable' => 'Данные сейчас недоступны.',
      'conflict' => 'Данные изменились. Уточните запрос.',
      _ => null,
    };
    final evidenceTitles =
        showSources
            ? publication.evidence.map((item) => item.title).toSet()
            : const <String>{};
    final unavailable =
        publication.uiActions.map((action) => action.label).toSet();
    final partial = publication.coverageStatus == 'partial';
    final limitations = [
      if (partial)
        for (final entry in _limitationLabels.entries)
          if (publication.coverageLimitations.contains(entry.key)) entry.value,
    ];
    if (detail == null &&
        !partial &&
        evidenceTitles.isEmpty &&
        knowledgeSources.isEmpty &&
        unavailable.isEmpty) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    final style = AppTypography.bodyMedium(
      context,
    ).copyWith(color: colors.onSurfaceVariant, height: 1.4);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (detail != null) Text(detail, style: style),
          if (partial)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 19,
                  color: colors.tertiary,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final label
                          in limitations.isEmpty
                              ? const ['Проверена часть доступных данных.']
                              : limitations)
                        Text(
                          label,
                          style: style.copyWith(color: colors.onSurface),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          if (evidenceTitles.isNotEmpty || knowledgeSources.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Источники',
              style: style.copyWith(
                fontWeight: FontWeight.w700,
                color: colors.onSurface,
              ),
            ),
            for (final title in evidenceTitles)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(title, style: style),
              ),
            for (final source in knowledgeSources)
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: colors.onSurface,
                  alignment: Alignment.centerLeft,
                ),
                onPressed: () => onOpenArticle(source),
                icon: const Icon(Icons.menu_book_outlined, size: 16),
                label: Text(source.title ?? 'Открыть статью'),
              ),
          ],
          if (unavailable.isNotEmpty) ...[
            for (final label in unavailable) Text(label, style: style),
            Text('Эти действия недоступны в приложении.', style: style),
          ],
        ],
      ),
    );
  }
}

class _MessageLinks extends StatelessWidget {
  const _MessageLinks({required this.evidence, required this.onOpen});

  final List<AiAssistantEvidenceModel> evidence;
  final Future<void> Function(AiAssistantEvidenceModel) onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children:
          evidence
              .map(
                (item) => TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.onSurface,
                    alignment: Alignment.centerLeft,
                  ),
                  onPressed: () => onOpen(item),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text(
                    item.title,
                    style: AppTypography.bodyMedium(
                      context,
                    ).copyWith(decoration: TextDecoration.underline),
                  ),
                ),
              )
              .toList(),
    );
  }
}

double _contrastRatio(Color first, Color second) {
  final firstLuminance = first.computeLuminance();
  final secondLuminance = second.computeLuminance();
  final lighter =
      firstLuminance > secondLuminance ? firstLuminance : secondLuminance;
  final darker =
      firstLuminance > secondLuminance ? secondLuminance : firstLuminance;

  return (lighter + 0.05) / (darker + 0.05);
}

class _AssistantActionCard extends StatelessWidget {
  const _AssistantActionCard({
    required this.action,
    required this.isBusy,
    required this.onPreview,
  });

  final AiAssistantActionModel action;
  final bool isBusy;
  final VoidCallback onPreview;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final available = action.isExecutableCandidate;

    return Material(
      color: theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  available
                      ? Icons.task_alt_rounded
                      : Icons.lock_outline_rounded,
                  color:
                      available
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        action.label,
                        style: AppTypography.bodyMedium(
                          context,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (!available) ...[
                        const SizedBox(height: 6),
                        Text(
                          action.reasonIfDisabled ??
                              'Действие недоступно по текущим правам.',
                          style: AppTypography.bodySmall(
                            context,
                          ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (action.requiresConfirmation)
                  Text(
                    'Требует подтверждения',
                    style: AppTypography.bodyMedium(context),
                  ),
                if (available)
                  FilledButton.icon(
                    onPressed: isBusy ? null : onPreview,
                    icon:
                        isBusy
                            ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                            : const Icon(Icons.visibility_rounded),
                    label: const Text('Подготовить'),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.lock_outline_rounded),
                    label: const Text('Недоступно'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionPreviewPanel extends StatelessWidget {
  const _ActionPreviewPanel({
    required this.preview,
    required this.operation,
    required this.onExecute,
    required this.onClose,
    required this.onCancel,
  });

  final AiActionPreviewModel preview;
  final _ActionOperation? operation;
  final VoidCallback onExecute;
  final VoidCallback onClose;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return IndustrialCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.fact_check_outlined, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      preview.title,
                      style: AppTypography.bodyLarge(
                        context,
                      ).copyWith(fontWeight: FontWeight.w800),
                    ),
                    if (preview.description.trim().isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        preview.description,
                        style: AppTypography.bodySmall(
                          context,
                        ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          if (preview.summaryItems.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (final item in preview.summaryItems)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '${item.label}: ${item.value}',
                  style: AppTypography.bodyMedium(context),
                ),
              ),
          ],
          if (preview.warnings.isNotEmpty) ...[
            const SizedBox(height: 12),
            ...preview.warnings.map(
              (warning) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        warning,
                        style: AppTypography.bodySmall(
                          context,
                        ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton(
                onPressed: operation == null ? onClose : null,
                child: const Text('Закрыть'),
              ),
              if (onCancel != null)
                TextButton(
                  onPressed: operation == null ? onCancel : null,
                  child: Text(
                    operation == _ActionOperation.cancel
                        ? 'Отменяем…'
                        : 'Отменить действие',
                  ),
                ),
              FilledButton.icon(
                onPressed:
                    preview.executable && operation == null ? onExecute : null,
                icon:
                    operation == _ActionOperation.execute
                        ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : const Icon(Icons.play_arrow_rounded),
                label: const Text('Выполнить'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ActionErrorPanel extends StatelessWidget {
  const _ActionErrorPanel({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Material(
      color: theme.colorScheme.errorContainer,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: theme.colorScheme.onErrorContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: AppTypography.bodyMedium(
                  context,
                ).copyWith(color: theme.colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReportArtifactCard extends StatelessWidget {
  const _ReportArtifactCard({required this.artifact, required this.onOpen});

  final AiAssistantArtifact artifact;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final url =
        artifact.isReportTask
            ? null
            : artifact.downloadUrl ??
                artifact.url ??
                artifact.href ??
                artifact.path;
    final rows = _artifactRows(artifact);
    final taskLabel = switch (artifact.status) {
      'ready' => 'Отчёт готов и доступен в админке.',
      'failed' => 'Не удалось подготовить отчёт.',
      'cancelled' => 'Подготовка отчёта остановлена.',
      'expired' => 'Срок доступа к отчёту истёк.',
      _ => 'Отчёт готовится. Статус доступен в админке.',
    };

    final details = {
      if (artifact.reportType != null) _reportTypeLabel(artifact.reportType),
      _artifactTypeLabel(artifact),
    };
    return Material(
      color: theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.description_outlined,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    artifact.displayTitle,
                    style: AppTypography.bodyLarge(
                      context,
                    ).copyWith(height: 1.35),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              details.join(' · '),
              style: AppTypography.bodyMedium(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${row.label}: ${row.value}',
                  style: AppTypography.bodyMedium(context),
                ),
              ),
            const SizedBox(height: 10),
            if (artifact.isReportTask)
              Text(
                taskLabel,
                style: AppTypography.bodyMedium(context).copyWith(height: 1.4),
              )
            else
              FilledButton.icon(
                onPressed: url == null ? null : onOpen,
                icon: const Icon(Icons.download_rounded),
                label: Text(url == null ? 'Файл недоступен' : 'Открыть отчёт'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ArtifactRow {
  const _ArtifactRow(this.label, this.value);

  final String label;
  final String value;
}

List<_ArtifactRow> _artifactRows(AiAssistantArtifact artifact) {
  final rows = <_ArtifactRow>[];
  final dateFrom = _dateLabel(artifact.filters['date_from']);
  final dateTo = _dateLabel(artifact.filters['date_to']);

  if (dateFrom != null || dateTo != null) {
    rows.add(
      _ArtifactRow(
        'Период',
        [dateFrom, dateTo].whereType<String>().join(' - '),
      ),
    );
  }

  const labels = {
    'project_id': 'Проект',
    'warehouse_id': 'Склад',
    'contractor_id': 'Подрядчик',
    'user_id': 'Сотрудник',
  };

  labels.forEach((key, label) {
    final value = artifact.filters[key];
    if (value is String || value is num) {
      rows.add(_ArtifactRow(label, value.toString()));
    }
  });

  final expiresAt = _dateLabel(artifact.expiresAt);
  if (expiresAt != null) {
    rows.add(_ArtifactRow('Доступен до', expiresAt));
  }

  return rows;
}

String _reportTypeLabel(String? value) {
  return switch (value) {
    'project_profitability' => 'Рентабельность',
    'work_completion' => 'Выполнение работ',
    'material_movements' => 'Движение материалов',
    'contractor_settlements' => 'Расчеты с подрядчиками',
    'warehouse_stock' => 'Остатки склада',
    'time_tracking' => 'Трудозатраты',
    'contract_payments' => 'Платежи по договорам',
    'project_timelines' => 'График работ',
    _ => 'Отчёт',
  };
}

String _artifactTypeLabel(AiAssistantArtifact artifact) {
  final raw = (artifact.type ?? artifact.mimeType ?? '').toLowerCase();

  if (raw.contains('pdf')) {
    return 'PDF';
  }

  if (raw.contains('excel') ||
      raw.contains('spreadsheet') ||
      raw.contains('xls')) {
    return 'Excel';
  }

  return 'Файл';
}

String? _dateLabel(Object? value) {
  final raw = value?.toString();
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }

  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
  if (match != null) {
    return '${match.group(3)}.${match.group(2)}.${match.group(1)}';
  }

  final parsed = DateTime.tryParse(raw);
  if (parsed == null) {
    return null;
  }

  return '${parsed.day.toString().padLeft(2, '0')}.${parsed.month.toString().padLeft(2, '0')}.${parsed.year}';
}

const _quickPrompts = [
  'Какие работы могут сорвать сроки?',
  'Что изменилось на проекте за неделю?',
  'Какие задачи требуют внимания сегодня?',
  'На что потратили больше, чем планировали?',
];

class _PendingChat {
  const _PendingChat({
    required this.requestId,
    required this.message,
    required this.conversationId,
    required this.context,
    required this.quote,
    required this.attachmentIds,
    required this.supportedSourcePreviews,
    required this.optimisticId,
  });
  final String requestId;
  final String message;
  final int? conversationId;
  final Map<String, dynamic> context;
  final AiCreditQuoteModel quote;
  final List<String> attachmentIds;
  final List<String> supportedSourcePreviews;
  final int optimisticId;
}

class _DraftImage {
  const _DraftImage(this.metadata, this.bytes);

  final AiImageAttachmentModel metadata;
  final Uint8List bytes;
}

class _AuthenticatedAttachmentImage extends ConsumerStatefulWidget {
  const _AuthenticatedAttachmentImage({super.key, required this.attachment});

  final AiImageAttachmentModel attachment;

  @override
  ConsumerState<_AuthenticatedAttachmentImage> createState() =>
      _AuthenticatedAttachmentImageState();
}

class _AuthenticatedAttachmentImageState
    extends ConsumerState<_AuthenticatedAttachmentImage> {
  late Future<Uint8List> _content;

  @override
  void initState() {
    super.initState();
    _content = _load();
  }

  @override
  void didUpdateWidget(covariant _AuthenticatedAttachmentImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.attachment.id != widget.attachment.id) {
      _content = _load();
    }
  }

  Future<Uint8List> _load() => ref
      .read(aiAssistantRepositoryProvider)
      .fetchImageContent(widget.attachment.id);

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: _content,
    builder: (context, snapshot) {
      if (snapshot.hasData && snapshot.data!.isNotEmpty) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Image.memory(
            snapshot.data!,
            width: 160,
            height: 130,
            fit: BoxFit.cover,
          ),
        );
      }
      return Container(
        width: 160,
        height: 72,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
        ),
        child:
            snapshot.hasError
                ? const Icon(Icons.broken_image_outlined)
                : const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
      );
    },
  );
}

class _AssistantProgressHistory extends StatelessWidget {
  const _AssistantProgressHistory({super.key, required this.steps});

  final List<AiAssistantProgressModel> steps;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      type: MaterialType.transparency,
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: const Text('Ход работы'),
        children: [
          for (final step in steps)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    step.state == 'failed'
                        ? Icons.error_outline
                        : Icons.check_circle_outline,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _progressLabel(step),
                      style: AppTypography.caption(
                        context,
                      ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _AssistantInterimCard extends StatelessWidget {
  const _AssistantInterimCard({required this.result});

  final AiAssistantInterimResult result;

  @override
  Widget build(BuildContext context) {
    final caption = AppTypography.caption(
      context,
    ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return IndustrialCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Промежуточный результат',
            style: AppTypography.bodyMedium(
              context,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          Text(
            result.isProjectScoped ? 'По проекту' : 'По организации',
            style: caption,
          ),
          const SizedBox(height: 8),
          Text(result.text, style: AppTypography.bodyMedium(context)),
          if (result.sources.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Источники', style: caption),
            for (final source in result.sources.toSet())
              Text(source, style: caption),
          ],
          const SizedBox(height: 8),
          Text('Работа продолжается.', style: caption),
        ],
      ),
    );
  }
}
