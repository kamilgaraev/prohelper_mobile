import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/error/user_message.dart';
import '../../../core/sync/queued_sync_operation.dart';
import '../../../core/sync/sync_queue_order.dart';
import '../../../core/sync/sync_queue_provider.dart';
import '../../../core/sync/sync_queue_service.dart';
import '../../projects/domain/projects_provider.dart';
import '../data/machinery_operations_model.dart';
import '../data/machinery_operations_repository.dart';
import 'machinery_action.dart';

const _errorSentinel = Object();

enum MachineryActionResult { confirmed, queued, failed, stale }

class MachineryOperationsState {
  const MachineryOperationsState({
    this.isLoading = false,
    this.projectFilter,
    this.assets = const [],
    this.shiftReports = const [],
    this.maintenanceOrders = const [],
    this.syncOperations = const [],
    this.error,
  });

  final bool isLoading;
  final int? projectFilter;
  final List<MachineryAssetModel> assets;
  final List<MachineryShiftReportModel> shiftReports;
  final List<MachineryMaintenanceOrderModel> maintenanceOrders;
  final List<QueuedSyncOperation> syncOperations;
  final String? error;

  MachineryOperationsState copyWith({
    bool? isLoading,
    List<MachineryAssetModel>? assets,
    List<MachineryShiftReportModel>? shiftReports,
    List<MachineryMaintenanceOrderModel>? maintenanceOrders,
    List<QueuedSyncOperation>? syncOperations,
    Object? error = _errorSentinel,
  }) {
    return MachineryOperationsState(
      isLoading: isLoading ?? this.isLoading,
      projectFilter: projectFilter,
      assets: assets ?? this.assets,
      shiftReports: shiftReports ?? this.shiftReports,
      maintenanceOrders: maintenanceOrders ?? this.maintenanceOrders,
      syncOperations: syncOperations ?? this.syncOperations,
      error: identical(error, _errorSentinel) ? this.error : error as String?,
    );
  }
}

class MachineryOperationsNotifier
    extends StateNotifier<MachineryOperationsState> {
  MachineryOperationsNotifier(this._repository, [this._syncQueueFuture])
    : super(const MachineryOperationsState());

  final MachineryOperationsRepository _repository;
  final Future<SyncQueueService>? _syncQueueFuture;
  ({String? owner, int? projectId})? _context;
  StreamSubscription<int>? _queueChanges;
  int _contextRevision = 0;
  int _loadRevision = 0;
  int _queueRevision = 0;

  int get contextRevision => _contextRevision;

  bool isCurrentContext(int revision) =>
      mounted && _contextRevision == revision;

  bool get _hasActiveOwner => _context == null || _context!.owner != null;

  void syncContext({required String? owner, required int? projectId}) {
    final next = (owner: owner, projectId: projectId);
    if (_context == next) return;
    _context = next;
    _contextRevision++;
    state = MachineryOperationsState(projectFilter: projectId);
    unawaited(_refreshSyncOperations());
  }

  Future<void> load() async {
    if (!_hasActiveOwner) return;
    final context = contextRevision;
    final revision = ++_loadRevision;
    final projectId = state.projectFilter;
    bool isCurrent() => isCurrentContext(context) && _loadRevision == revision;
    state = state.copyWith(isLoading: true, error: null);

    try {
      final assets = await _repository.fetchAssets(projectId: projectId);
      if (!isCurrent()) return;
      final results = await Future.wait<Object>([
        _repository.fetchShiftReports(projectId: projectId),
        _repository.fetchMaintenanceOrders(projectId: projectId),
      ]);
      if (!isCurrent()) return;
      state = state.copyWith(
        isLoading: false,
        assets: assets,
        shiftReports: results[0] as List<MachineryShiftReportModel>,
        maintenanceOrders: results[1] as List<MachineryMaintenanceOrderModel>,
      );
    } catch (error) {
      if (!isCurrent()) return;
      state = state.copyWith(
        isLoading: false,
        error: state.error ?? UserMessage.fromError(error),
      );
    }
  }

  Future<MachineryActionResult> execute(
    MachineryAction action, {
    bool throwOnFailure = false,
  }) async {
    final context = contextRevision;
    final projectId = state.projectFilter;
    if (!_hasActiveOwner ||
        (projectId != null &&
            action.projectId != null &&
            projectId != action.projectId)) {
      return MachineryActionResult.stale;
    }
    if (state.error != null) state = state.copyWith(error: null);

    try {
      await _repository.executeAction(action);
    } on SyncQueuedException {
      if (!isCurrentContext(context)) return MachineryActionResult.stale;
      await _refreshSyncOperations();
      return isCurrentContext(context)
          ? MachineryActionResult.queued
          : MachineryActionResult.stale;
    } catch (error) {
      if (!isCurrentContext(context)) return MachineryActionResult.stale;
      state = state.copyWith(error: UserMessage.fromError(error));
      if (throwOnFailure) rethrow;
      return MachineryActionResult.failed;
    }
    if (!isCurrentContext(context)) return MachineryActionResult.stale;
    await load();
    return isCurrentContext(context)
        ? MachineryActionResult.confirmed
        : MachineryActionResult.stale;
  }

  Future<void> approveShiftReport(int shiftReportId) async {
    final context = contextRevision;
    await _repository.approveShiftReport(shiftReportId);
    if (isCurrentContext(context)) await load();
  }

  Future<void> rejectShiftReport(int shiftReportId, String reason) async {
    final context = contextRevision;
    await _repository.rejectShiftReport(shiftReportId, reason);
    if (isCurrentContext(context)) await load();
  }

  Future<void> retryQueuedOperations() async {
    final future = _syncQueueFuture;
    final owner = _context?.owner;
    if (future == null || owner == null) return;
    final context = contextRevision;
    final pending = state.syncOperations.reversed.where(
      canRetryMachineryOperation,
    );
    try {
      final queue = await future;
      bool isCurrent() =>
          isCurrentContext(context) && queue.currentScope == owner;
      var hasAccepted = false;
      for (final operation in pending) {
        if (!isCurrent()) return;
        final result = await queue.retrySelectedQueuedOperation(
          operation.id,
          canRetry: isCurrent,
        );
        hasAccepted = hasAccepted || result.successCount > 0;
      }
      if (isCurrent()) {
        await _refreshSyncOperations();
        if (hasAccepted && isCurrent()) await load();
      }
    } catch (error) {
      if (isCurrentContext(context)) {
        state = state.copyWith(error: UserMessage.fromError(error));
      }
    }
  }

  Future<void> _refreshSyncOperations() async {
    final future = _syncQueueFuture;
    final owner = _context?.owner;
    final projectId = _context?.projectId;
    if (future == null ||
        owner == null ||
        projectId == null ||
        projectId <= 0) {
      return;
    }
    final context = contextRevision;
    final revision = ++_queueRevision;
    bool isCurrent() => isCurrentContext(context) && _queueRevision == revision;
    try {
      final queue = await future;
      if (!isCurrent() || queue.currentScope != owner) return;
      _queueChanges ??= queue.changes.listen(
        (_) => unawaited(_refreshSyncOperations()),
      );
      final operations = await queue.forCurrentOwner();
      if (!isCurrent() || queue.currentScope != owner) return;
      state = state.copyWith(
        syncOperations:
            operations
                .where((operation) => _matchesProject(operation, projectId))
                .toList()
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
      );
    } catch (error) {
      if (isCurrent()) {
        state = state.copyWith(
          error: state.error ?? UserMessage.fromError(error),
        );
      }
    }
  }

  static bool _matchesProject(QueuedSyncOperation operation, int projectId) {
    if (operation.moduleSlug != 'machinery_operations') return false;
    final payload = operation.payload;
    final wireProject = payload['project_id'];
    final queueProject = payload['queue_project_id'];
    return (wireProject != null || queueProject != null) &&
        (wireProject == null || int.tryParse('$wireProject') == projectId) &&
        (queueProject == null || int.tryParse('$queueProject') == projectId);
  }

  @override
  void dispose() {
    unawaited(_queueChanges?.cancel());
    super.dispose();
  }

  Future<void> createShiftReport(
    MachineryAssetModel asset, {
    required DateTime reportDate,
    double? plannedHours,
    required double actualHours,
    required double fuelConsumed,
    String? workDescription,
  }) async {
    final projectId = state.projectFilter ?? asset.projectId;
    if (projectId == null) {
      throw const FormatException('Выберите объект.');
    }

    await _repository.createShiftReport(
      assetId: asset.id,
      projectId: projectId,
      reportDate: reportDate.toIso8601String().split('T').first,
      plannedHours: plannedHours,
      actualHours: actualHours,
      fuelConsumed: fuelConsumed,
      workDescription: workDescription,
    );
    await load();
  }

  Future<void> createDowntime(
    MachineryAssetModel asset, {
    int? shiftReportId,
    required String reason,
    required DateTime startedAt,
    required int durationMinutes,
    String? comment,
  }) async {
    final projectId = state.projectFilter ?? asset.projectId;
    if (projectId == null) {
      throw const FormatException('Выберите объект.');
    }

    await _repository.createDowntime(
      assetId: asset.id,
      projectId: projectId,
      shiftReportId: shiftReportId,
      reason: reason,
      startedAt: startedAt.toUtc().toIso8601String(),
      durationMinutes: durationMinutes,
      comment: comment,
    );
    await load();
  }

  Future<void> createFuelIssue(
    MachineryAssetModel asset, {
    required int shiftReportId,
    required int warehouseId,
    required int materialId,
    required DateTime issuedAt,
    required String fuelType,
    required double quantity,
    required String unit,
    String? comment,
  }) async {
    final projectId = state.projectFilter ?? asset.projectId;
    if (projectId == null) {
      throw const FormatException('Выберите объект.');
    }

    await _repository.createFuelIssue(
      assetId: asset.id,
      projectId: projectId,
      shiftReportId: shiftReportId,
      warehouseId: warehouseId,
      materialId: materialId,
      issuedAt: issuedAt.toUtc().toIso8601String(),
      fuelType: fuelType,
      quantity: quantity,
      unit: unit,
      comment: comment,
    );
    await load();
  }

  Future<void> createProductionRecord(
    MachineryAssetModel asset, {
    int? shiftReportId,
    required DateTime recordedAt,
    required double quantity,
    required String unit,
    String? comment,
  }) async {
    final projectId = state.projectFilter ?? asset.projectId;
    if (projectId == null) {
      throw const FormatException('Выберите объект.');
    }

    await _repository.createProductionRecord(
      assetId: asset.id,
      projectId: projectId,
      shiftReportId: shiftReportId,
      recordedAt: recordedAt.toUtc().toIso8601String(),
      quantity: quantity,
      unit: unit,
      comment: comment,
    );
    await load();
  }
}

bool canRetryMachineryOperation(QueuedSyncOperation operation) =>
    operation.status == SyncOperationStatuses.queued &&
    hasConfirmedSyncIdempotencyContract(operation);

final _machineryContextProvider = Provider((ref) {
  return (
    owner: ref.watch(machineryOwnerScopeProvider),
    projectId: ref.watch(
      projectsProvider.select((state) => state.selectedProject?.serverId),
    ),
  );
});

final machineryOperationsProvider = StateNotifierProvider.autoDispose<
  MachineryOperationsNotifier,
  MachineryOperationsState
>((ref) {
  final notifier = MachineryOperationsNotifier(
    ref.read(machineryOperationsRepositoryProvider),
    ref.read(syncQueueServiceProvider.future),
  );
  void loadContext(({String? owner, int? projectId}) context) {
    notifier.syncContext(owner: context.owner, projectId: context.projectId);
    unawaited(notifier.load());
  }

  loadContext(ref.read(_machineryContextProvider));
  ref.listen(_machineryContextProvider, (_, next) => loadContext(next));
  return notifier;
});
