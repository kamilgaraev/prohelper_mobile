import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/storage/entity_snapshot_provider.dart';
import '../../../core/storage/entity_snapshot_store.dart';
import '../../../core/storage/snapshot_read.dart';
import '../../../core/sync/sync_queue_provider.dart';
import '../../auth/domain/auth_provider.dart';
import '../../projects/domain/projects_provider.dart';
import '../data/site_request_model.dart';
import '../data/site_requests_repository.dart';
import '../data/site_requests_snapshot_adapter.dart';
import 'site_requests_scope.dart';

const _siteRequestsSentinel = Object();

class SiteRequestsState {
  final bool isLoading;
  final List<SiteRequestModel> requests;
  final int currentPage;
  final bool hasMore;
  final bool permissionDenied;
  final bool fromCache;
  final DateTime? pulledAt;
  final bool hasDirtyLocal;
  final String? error;
  final String? statusFilter;
  final String? searchFilter;
  final bool urgentOnly;
  final int? assignedUserFilter;
  final String? requestTypeFilter;
  final DateTime? requiredFromFilter;
  final DateTime? requiredToFilter;
  final int? projectFilter;
  final SiteRequestsScope scope;

  SiteRequestsState({
    this.isLoading = false,
    this.requests = const [],
    this.currentPage = 1,
    this.hasMore = true,
    this.permissionDenied = false,
    this.fromCache = false,
    this.pulledAt,
    this.hasDirtyLocal = false,
    this.error,
    this.statusFilter,
    this.searchFilter,
    this.urgentOnly = false,
    this.assignedUserFilter,
    this.requestTypeFilter,
    this.requiredFromFilter,
    this.requiredToFilter,
    this.projectFilter,
    this.scope = SiteRequestsScope.all,
  });

  SiteRequestsState copyWith({
    bool? isLoading,
    List<SiteRequestModel>? requests,
    int? currentPage,
    bool? hasMore,
    bool? permissionDenied,
    bool? fromCache,
    Object? pulledAt = _siteRequestsSentinel,
    bool? hasDirtyLocal,
    Object? error = _siteRequestsSentinel,
    String? statusFilter,
    String? searchFilter,
    bool? urgentOnly,
    int? assignedUserFilter,
    String? requestTypeFilter,
    DateTime? requiredFromFilter,
    DateTime? requiredToFilter,
    int? projectFilter,
    SiteRequestsScope? scope,
    bool clearStatusFilter = false,
    bool clearSearchFilter = false,
    bool clearProjectFilter = false,
  }) {
    return SiteRequestsState(
      isLoading: isLoading ?? this.isLoading,
      requests: requests ?? this.requests,
      currentPage: currentPage ?? this.currentPage,
      hasMore: hasMore ?? this.hasMore,
      permissionDenied: permissionDenied ?? this.permissionDenied,
      fromCache: fromCache ?? this.fromCache,
      pulledAt:
          identical(pulledAt, _siteRequestsSentinel)
              ? this.pulledAt
              : pulledAt as DateTime?,
      hasDirtyLocal: hasDirtyLocal ?? this.hasDirtyLocal,
      error:
          identical(error, _siteRequestsSentinel)
              ? this.error
              : error as String?,
      statusFilter:
          clearStatusFilter ? null : (statusFilter ?? this.statusFilter),
      searchFilter:
          clearSearchFilter ? null : (searchFilter ?? this.searchFilter),
      urgentOnly: urgentOnly ?? this.urgentOnly,
      assignedUserFilter: assignedUserFilter ?? this.assignedUserFilter,
      requestTypeFilter: requestTypeFilter ?? this.requestTypeFilter,
      requiredFromFilter: requiredFromFilter ?? this.requiredFromFilter,
      requiredToFilter: requiredToFilter ?? this.requiredToFilter,
      projectFilter:
          clearProjectFilter ? null : (projectFilter ?? this.projectFilter),
      scope: scope ?? this.scope,
    );
  }
}

final siteRequestsProvider =
    StateNotifierProvider<SiteRequestsNotifier, SiteRequestsState>((ref) {
      ref.watch(
        authProvider.select(
          (state) => state is AuthAuthenticated ? state.sessionIdentity : null,
        ),
      );
      final selectedProject = ref.read(projectsProvider).selectedProject;
      return SiteRequestsNotifier(
        ref.read(siteRequestsRepositoryProvider),
        snapshotAdapter: ref.read(siteRequestsSnapshotAdapterProvider),
        initialProjectId: selectedProject?.serverId,
      );
    });

final siteRequestsSnapshotAdapterProvider =
    Provider<SiteRequestsSnapshotAdapter>((ref) {
      return SiteRequestsSnapshotAdapter(
        repository: ref.read(siteRequestsRepositoryProvider),
        snapshots: ref.read(entitySnapshotServiceProvider.future),
        flushQueue: () async {
          await ref.read(syncQueueProvider.notifier).retryPending();
        },
      );
    });

class SiteRequestsNotifier extends StateNotifier<SiteRequestsState> {
  SiteRequestsNotifier(
    this._repository, {
    SiteRequestsSnapshotAdapter? snapshotAdapter,
    int? initialProjectId,
    SiteRequestsScope initialScope = SiteRequestsScope.all,
  }) : _snapshotAdapter = snapshotAdapter,
       super(
         SiteRequestsState(
           projectFilter: initialProjectId,
           scope: initialScope,
         ),
       );

  final SiteRequestsRepository _repository;
  final SiteRequestsSnapshotAdapter? _snapshotAdapter;
  int _requestEpoch = 0;

  Future<void> loadRequests({bool refresh = false}) async {
    if (!mounted) return;
    if (state.isLoading && !refresh) return;
    if (!refresh && !state.hasMore) return;
    final requestEpoch = refresh ? ++_requestEpoch : _requestEpoch;

    if (refresh) {
      state = state.copyWith(
        isLoading: true,
        permissionDenied: false,
        error: null,
        currentPage: 1,
        hasMore: true,
      );
    } else {
      state = state.copyWith(
        isLoading: true,
        permissionDenied: false,
        error: null,
      );
    }

    try {
      final adapter = _snapshotAdapter;
      if (adapter != null) {
        final read = await adapter.load(
          online: true,
          onCached:
              refresh
                  ? (cached) {
                    if (!mounted || requestEpoch != _requestEpoch) return;
                    final denied =
                        cached.presence == SnapshotPresence.permissionDenied;
                    state = state.copyWith(
                      requests: denied ? const [] : cached.data,
                      fromCache: !denied,
                      pulledAt: cached.pulledAt,
                      permissionDenied: denied,
                      hasDirtyLocal: cached.hasDirtyLocal,
                      error: cached.error,
                    );
                  }
                  : null,
          page: state.currentPage,
          projectId: state.projectFilter,
          status: state.statusFilter,
          search: state.searchFilter,
          urgentOnly: state.urgentOnly,
          assignedUserId: state.assignedUserFilter,
          requestType: state.requestTypeFilter,
          requiredFrom: state.requiredFromFilter,
          requiredTo: state.requiredToFilter,
          scope: state.scope,
        );
        if (!mounted || requestEpoch != _requestEpoch) return;
        final newRequests =
            read.presence == SnapshotPresence.permissionDenied
                ? const <SiteRequestModel>[]
                : (read.data ?? const <SiteRequestModel>[]);
        final keepExistingAfterReadError =
            refresh &&
            read.error != null &&
            read.data == null &&
            state.requests.isNotEmpty &&
            read.presence != SnapshotPresence.permissionDenied;
        state = state.copyWith(
          isLoading: false,
          requests:
              read.presence == SnapshotPresence.permissionDenied
                  ? const <SiteRequestModel>[]
                  : keepExistingAfterReadError
                  ? state.requests
                  : refresh
                  ? newRequests
                  : _mergeRequests(state.requests, newRequests),
          currentPage: state.currentPage + 1,
          hasMore: read.hasMore,
          permissionDenied: read.presence == SnapshotPresence.permissionDenied,
          fromCache: keepExistingAfterReadError || read.fromCache,
          pulledAt: keepExistingAfterReadError ? state.pulledAt : read.pulledAt,
          hasDirtyLocal:
              keepExistingAfterReadError
                  ? state.hasDirtyLocal
                  : read.hasDirtyLocal,
          error: read.error,
        );
        return;
      }

      final newRequests = await _repository.fetchSiteRequests(
        page: state.currentPage,
        status: state.statusFilter,
        search: state.searchFilter,
        urgentOnly: state.urgentOnly,
        assignedUserId: state.assignedUserFilter,
        requestType: state.requestTypeFilter,
        requiredFrom: state.requiredFromFilter,
        requiredTo: state.requiredToFilter,
        projectId: state.projectFilter,
        scope: state.scope,
      );

      if (!mounted || requestEpoch != _requestEpoch) return;
      state = state.copyWith(
        isLoading: false,
        requests: refresh ? newRequests : [...state.requests, ...newRequests],
        currentPage: state.currentPage + 1,
        hasMore: newRequests.isNotEmpty,
        fromCache: false,
        hasDirtyLocal: false,
      );
    } catch (error) {
      if (!mounted || requestEpoch != _requestEpoch) return;
      final permissionDenied = _isPermissionDenied(error);
      state = state.copyWith(
        isLoading: false,
        requests:
            permissionDenied ? const <SiteRequestModel>[] : state.requests,
        permissionDenied: permissionDenied,
        fromCache: permissionDenied ? false : state.fromCache,
        hasDirtyLocal: permissionDenied ? false : state.hasDirtyLocal,
        error: _errorMessage(error),
      );
    }
  }

  List<SiteRequestModel> _mergeRequests(
    List<SiteRequestModel> existing,
    List<SiteRequestModel> incoming,
  ) {
    final byId = <int, SiteRequestModel>{
      for (final request in existing) request.serverId: request,
    };
    for (final request in incoming) {
      byId[request.serverId] = request;
    }
    return byId.values.toList();
  }

  void syncProject(int? projectId) {
    if (state.projectFilter == projectId) {
      return;
    }

    _requestEpoch++;
    state = state.copyWith(
      isLoading: false,
      projectFilter: projectId,
      clearProjectFilter: projectId == null,
      clearSearchFilter: true,
      urgentOnly: false,
      pulledAt: null,
      requests: [],
      currentPage: 1,
      hasMore: true,
      error: null,
      permissionDenied: false,
      fromCache: false,
      hasDirtyLocal: false,
    );
  }

  void syncScope(SiteRequestsScope scope) {
    if (state.scope == scope) {
      return;
    }

    _requestEpoch++;
    state = state.copyWith(
      isLoading: false,
      scope: scope,
      clearSearchFilter: true,
      urgentOnly: false,
      pulledAt: null,
      requests: [],
      currentPage: 1,
      hasMore: true,
      error: null,
      permissionDenied: false,
      fromCache: false,
      hasDirtyLocal: false,
      clearStatusFilter: true,
    );
  }

  void setStatusFilter(String? status) {
    state = state.copyWith(
      statusFilter: status,
      clearStatusFilter: status == null,
    );
    loadRequests(refresh: true);
  }

  void setSearchFilter(String? value) {
    state = state.copyWith(
      searchFilter: value,
      clearSearchFilter: value == null,
    );
    loadRequests(refresh: true);
  }

  void setUrgentFilter(bool value) {
    state = state.copyWith(urgentOnly: value);
    loadRequests(refresh: true);
  }

  void setAssigneeFilter(int? value) {
    state = state.copyWith(assignedUserFilter: value);
    loadRequests(refresh: true);
  }

  void setRequestTypeFilter(String? value) {
    state = state.copyWith(requestTypeFilter: value);
    loadRequests(refresh: true);
  }

  void setRequiredDateRange(DateTime? from, DateTime? to) {
    state = state.copyWith(requiredFromFilter: from, requiredToFilter: to);
    loadRequests(refresh: true);
  }

  void setProjectFilter(int? projectId) {
    syncProject(projectId);
    loadRequests(refresh: true);
  }

  Future<void> changeStatus(
    int requestId,
    String status, {
    String? notes,
  }) async {
    final adapter = _snapshotAdapter;
    EntitySnapshotOwner? expectedOwner;
    if (adapter != null) {
      try {
        expectedOwner = await adapter.currentOwner();
      } catch (_) {}
    }

    try {
      final payload = await _repository.changeSiteRequestStatusPayload(
        requestId,
        status,
        notes: notes,
      );
      final updatedRequest = SiteRequestModel.fromJson(payload);
      var snapshotSaveFailed = false;

      if (adapter != null) {
        try {
          await adapter.saveAcknowledgedDetail(
            payload: payload,
            requestId: requestId,
            projectId: updatedRequest.projectId ?? state.projectFilter,
            expectedOwner: expectedOwner,
          );
        } catch (_) {
          if (expectedOwner != null &&
              await adapter.isCurrentOwner(expectedOwner)) {
            snapshotSaveFailed = true;
            try {
              await adapter.invalidateCleanDetail(
                requestId: requestId,
                projectId: updatedRequest.projectId ?? state.projectFilter,
                payload: payload,
                expectedOwner: expectedOwner,
              );
            } catch (_) {}
          }
        }
        try {
          await adapter.updateExistingListAliasesFromAcknowledgedDetail(
            payload: payload,
            requestId: requestId,
            projectId: updatedRequest.projectId ?? state.projectFilter,
            expectedOwner: expectedOwner,
          );
        } catch (_) {
          snapshotSaveFailed = true;
        }
        if (!await adapter.isCurrentOwner(expectedOwner)) {
          if (mounted) {
            state = state.copyWith(
              requests: const [],
              permissionDenied: true,
              fromCache: false,
              hasDirtyLocal: false,
              error: null,
            );
          }
          return;
        }
      }

      if (!mounted) return;

      final nextRequests = [...state.requests];
      final index = nextRequests.indexWhere(
        (request) => request.serverId == requestId,
      );

      if (index != -1) {
        if (state.scope == SiteRequestsScope.approvals &&
            updatedRequest.status != 'pending' &&
            updatedRequest.status != 'in_review') {
          nextRequests.removeAt(index);
        } else {
          nextRequests[index] = updatedRequest;
        }
      }

      state = state.copyWith(
        requests: nextRequests,
        error:
            snapshotSaveFailed
                ? 'Статус изменён на сервере, но локальная копия не обновлена.'
                : null,
      );
    } catch (error) {
      if (!mounted) return;
      if (adapter != null && !await adapter.isCurrentOwner(expectedOwner)) {
        state = state.copyWith(
          requests: const [],
          permissionDenied: true,
          fromCache: false,
          hasDirtyLocal: false,
          error: null,
        );
        return;
      }
      state = state.copyWith(
        permissionDenied: _isPermissionDenied(error),
        error: _errorMessage(error),
      );
      rethrow;
    }
  }
}

bool _isPermissionDenied(Object error) {
  return error is ApiException && error.statusCode == 403;
}

String _errorMessage(Object error) {
  if (error is ApiException) {
    return error.message;
  }

  if (error is FormatException) {
    return 'Данные заявки пришли неполными. Обновите экран и повторите попытку.';
  }

  return 'Не удалось обработать данные заявок.';
}
