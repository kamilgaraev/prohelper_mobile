import 'package:dio/dio.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_session_provider.dart';
import 'package:prohelpers_mobile/core/error/user_message.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_article_model.dart';
import 'package:prohelpers_mobile/features/knowledge_hub/data/knowledge_hub_repository.dart';

const _knowledgeHubSentinel = Object();

typedef KnowledgeAccessScope =
    ({int userId, int organizationId, String? sessionId, int sessionVersion});
typedef KnowledgeHubFilters =
    ({String? contextKey, String? moduleSlug, String? permissionKey});

final knowledgeAccessScopeProvider = Provider<KnowledgeAccessScope?>((ref) {
  if (ref.watch(authOrganizationSwitchCountProvider) > 0) return null;
  final version = ref.watch(authSessionVersionProvider);
  final state = ref.watch(authProvider);
  if (state is! AuthAuthenticated || state.needsReauthentication) return null;
  final user = state.user;
  final organization = user.currentOrganizationId;
  if (user.serverId <= 0 || organization == null || organization <= 0) {
    return null;
  }
  return (
    userId: user.serverId,
    organizationId: organization,
    sessionId: state.sessionIdentity?.sessionId,
    sessionVersion: version,
  );
});

typedef AssistantKnowledgeArticleScope =
    ({int userId, int organizationId, String? sessionId});

final assistantKnowledgeArticleScopeProvider =
    Provider<AssistantKnowledgeArticleScope?>((ref) {
      if (ref.watch(authOrganizationSwitchCountProvider) > 0) return null;
      return ref.watch(
        authProvider.select((state) {
          if (state is! AuthAuthenticated || state.needsReauthentication) {
            return null;
          }
          final user = state.user;
          final organizationId = user.currentOrganizationId;
          if (user.serverId <= 0 ||
              organizationId == null ||
              organizationId <= 0) {
            return null;
          }
          return (
            userId: user.serverId,
            organizationId: organizationId,
            sessionId: state.sessionIdentity?.sessionId,
          );
        }),
      );
    });

final assistantKnowledgeArticleProvider = FutureProvider.autoDispose.family<
  KnowledgeArticleModel,
  ({String slug, AssistantKnowledgeArticleScope scope})
>((ref, entry) {
  if (ref.watch(assistantKnowledgeArticleScopeProvider) != entry.scope) {
    throw const ApiException('Статья недоступна.');
  }
  final cancelToken = CancelToken();
  ref.onDispose(cancelToken.cancel);
  return ref
      .watch(knowledgeHubRepositoryProvider)
      .fetchAssistantArticle(entry.slug, cancelToken: cancelToken);
});

class KnowledgeHubState {
  const KnowledgeHubState({
    this.isLoading = false,
    this.isLoadingMore = false,
    this.articles = const <KnowledgeArticleModel>[],
    this.currentPage = 1,
    this.lastPage = 1,
    this.total = 0,
    this.query = '',
    this.error,
  });

  final bool isLoading;
  final bool isLoadingMore;
  final List<KnowledgeArticleModel> articles;
  final int currentPage;
  final int lastPage;
  final int total;
  final String query;
  final String? error;

  bool get hasMore => currentPage < lastPage;

  KnowledgeHubState copyWith({
    bool? isLoading,
    bool? isLoadingMore,
    List<KnowledgeArticleModel>? articles,
    int? currentPage,
    int? lastPage,
    int? total,
    String? query,
    Object? error = _knowledgeHubSentinel,
  }) {
    return KnowledgeHubState(
      isLoading: isLoading ?? this.isLoading,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      articles: articles ?? this.articles,
      currentPage: currentPage ?? this.currentPage,
      lastPage: lastPage ?? this.lastPage,
      total: total ?? this.total,
      query: query ?? this.query,
      error:
          identical(error, _knowledgeHubSentinel)
              ? this.error
              : error as String?,
    );
  }
}

final knowledgeHubProvider = StateNotifierProvider.autoDispose
    .family<KnowledgeHubNotifier, KnowledgeHubState, KnowledgeHubFilters>((
      ref,
      filters,
    ) {
      final scope = ref.watch(knowledgeAccessScopeProvider);
      return KnowledgeHubNotifier(
        ref.watch(knowledgeHubRepositoryProvider),
        filters,
        canLoad: scope != null,
      );
    });

class KnowledgeHubNotifier extends StateNotifier<KnowledgeHubState> {
  KnowledgeHubNotifier(this._repository, this._filters, {required this.canLoad})
    : super(const KnowledgeHubState()) {
    if (canLoad) load(refresh: true);
  }
  final KnowledgeHubRepository _repository;
  final KnowledgeHubFilters _filters;
  final bool canLoad;
  final _cancel = CancelToken();
  bool get _valid => mounted && !_cancel.isCancelled && canLoad;

  Future<void> load({bool refresh = false}) async {
    if (!_valid ||
        state.isLoading ||
        state.isLoadingMore ||
        (!refresh && !state.hasMore)) {
      return;
    }
    final nextPage = refresh ? 1 : state.currentPage + 1;
    state = state.copyWith(
      isLoading: refresh,
      isLoadingMore: !refresh,
      articles: refresh ? const <KnowledgeArticleModel>[] : null,
      currentPage: refresh ? 1 : state.currentPage,
      lastPage: refresh ? 1 : state.lastPage,
      total: refresh ? 0 : state.total,
      error: null,
    );
    try {
      final page = await _repository.fetchArticles(
        page: nextPage,
        query: state.query,
        contextKey: _filters.contextKey,
        moduleSlug: _filters.moduleSlug,
        permissionKey: _filters.permissionKey,
        cancelToken: _cancel,
      );
      if (!_valid) return;
      state = state.copyWith(
        isLoading: false,
        isLoadingMore: false,
        articles: refresh ? page.items : [...state.articles, ...page.items],
        currentPage: page.currentPage,
        lastPage: page.lastPage,
        total: page.total,
        error: null,
      );
    } catch (error) {
      if (!_valid) return;
      final denied = _accessDenied(error);
      state = state.copyWith(
        isLoading: false,
        isLoadingMore: false,
        articles: denied ? const [] : null,
        currentPage: denied ? 1 : null,
        lastPage: denied ? 1 : null,
        total: denied ? 0 : null,
        error: denied ? 'База знаний недоступна.' : _errorMessage(error),
      );
    }
  }

  Future<void> setQuery(String value) async {
    if (!_valid || state.isLoading || state.isLoadingMore) return;
    final normalized = value.trim();
    if (normalized.isNotEmpty && normalized.length < 2) {
      state = state.copyWith(
        error: 'Введите не менее двух символов для поиска.',
      );
      return;
    }
    if (normalized == state.query) {
      await load(refresh: true);
      return;
    }
    state = state.copyWith(query: normalized);
    await load(refresh: true);
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }
}

class KnowledgeArticleDetailState {
  const KnowledgeArticleDetailState({
    this.isLoading = false,
    this.isSubmittingFeedback = false,
    this.article,
    this.feedbackReaction,
    this.error,
  });

  final bool isLoading;
  final bool isSubmittingFeedback;
  final KnowledgeArticleModel? article;
  final KnowledgeFeedbackReaction? feedbackReaction;
  final String? error;

  KnowledgeArticleDetailState copyWith({
    bool? isLoading,
    bool? isSubmittingFeedback,
    Object? article = _knowledgeHubSentinel,
    KnowledgeFeedbackReaction? feedbackReaction,
    bool clearFeedbackReaction = false,
    Object? error = _knowledgeHubSentinel,
  }) {
    return KnowledgeArticleDetailState(
      isLoading: isLoading ?? this.isLoading,
      isSubmittingFeedback: isSubmittingFeedback ?? this.isSubmittingFeedback,
      article:
          identical(article, _knowledgeHubSentinel)
              ? this.article
              : article as KnowledgeArticleModel?,
      feedbackReaction:
          clearFeedbackReaction
              ? null
              : feedbackReaction ?? this.feedbackReaction,
      error:
          identical(error, _knowledgeHubSentinel)
              ? this.error
              : error as String?,
    );
  }
}

typedef KnowledgeArticleRequest = ({String slug, KnowledgeAccessScope scope});

final knowledgeArticleDetailProvider = StateNotifierProvider.autoDispose.family<
  KnowledgeArticleDetailNotifier,
  KnowledgeArticleDetailState,
  KnowledgeArticleRequest
>((ref, request) {
  final scope = ref.watch(knowledgeAccessScopeProvider);
  return KnowledgeArticleDetailNotifier(
    ref.watch(knowledgeHubRepositoryProvider),
    request.slug,
    canLoad: scope == request.scope,
  );
});

class KnowledgeArticleDetailNotifier
    extends StateNotifier<KnowledgeArticleDetailState> {
  KnowledgeArticleDetailNotifier(
    this._repository,
    this._slug, {
    required this.canLoad,
  }) : super(const KnowledgeArticleDetailState()) {
    if (canLoad) load();
  }
  final KnowledgeHubRepository _repository;
  final String _slug;
  final bool canLoad;
  final _cancel = CancelToken();
  bool get _valid => mounted && !_cancel.isCancelled && canLoad;

  Future<void> load() async {
    if (!_valid || state.isLoading || state.isSubmittingFeedback) return;
    state = state.copyWith(
      isLoading: true,
      article: null,
      error: null,
      clearFeedbackReaction: true,
    );
    try {
      final article = await _repository.fetchArticle(
        _slug,
        cancelToken: _cancel,
      );
      if (!_valid) return;
      state = state.copyWith(isLoading: false, article: article, error: null);
    } catch (error) {
      if (!_valid) return;
      state = state.copyWith(
        isLoading: false,
        article: null,
        error:
            _accessDenied(error) ? 'Статья недоступна.' : _errorMessage(error),
      );
    }
  }

  Future<void> submitFeedback(KnowledgeFeedbackReaction reaction) async {
    final article = state.article;
    if (!_valid || article == null || state.isSubmittingFeedback) return;
    state = state.copyWith(isSubmittingFeedback: true, error: null);
    try {
      await _repository.sendFeedback(
        articleId: article.id,
        reaction: reaction,
        moduleSlug:
            article.moduleSlugs.isNotEmpty ? article.moduleSlugs.first : null,
        contextKey:
            article.contextKeys.isNotEmpty ? article.contextKeys.first : null,
        cancelToken: _cancel,
      );
      if (!_valid) return;
      state = state.copyWith(
        isSubmittingFeedback: false,
        feedbackReaction: reaction,
        error: null,
      );
    } catch (error) {
      if (!_valid) return;
      state = state.copyWith(
        isSubmittingFeedback: false,
        error: _errorMessage(error),
      );
      rethrow;
    }
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }
}

class KnowledgeContextHelpParams {
  const KnowledgeContextHelpParams({
    required this.contextKey,
    this.moduleSlug,
    this.permissionKey,
    this.limit = 4,
  });

  final String contextKey;
  final String? moduleSlug;
  final String? permissionKey;
  final int limit;

  @override
  bool operator ==(Object other) {
    return other is KnowledgeContextHelpParams &&
        other.contextKey == contextKey &&
        other.moduleSlug == moduleSlug &&
        other.permissionKey == permissionKey &&
        other.limit == limit;
  }

  @override
  int get hashCode => Object.hash(contextKey, moduleSlug, permissionKey, limit);
}

final knowledgeContextHelpProvider = FutureProvider.family<
  KnowledgeContextHelpModel,
  KnowledgeContextHelpParams
>((ref, params) {
  return ref
      .read(knowledgeHubRepositoryProvider)
      .fetchContextHelp(
        contextKey: params.contextKey,
        moduleSlug: params.moduleSlug,
        permissionKey: params.permissionKey,
        limit: params.limit,
      );
});

bool _accessDenied(Object error) =>
    error is ApiException && const {401, 403, 404}.contains(error.statusCode);

String _errorMessage(Object error) {
  if (error is ApiException) return UserMessage.fromError(error);
  return 'Не удалось обработать данные базы знаний.';
}
