import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../data/incoming_control_model.dart';
import '../data/incoming_control_offline_store.dart';
import '../data/incoming_control_repository.dart';
import '../data/incoming_control_draft_store.dart';
import '../../../core/storage/entity_snapshot_provider.dart';
import '../../../core/storage/encrypted_local_file_cache.dart';
import '../../../core/storage/cached_entity_codec.dart';

export '../data/incoming_control_offline_store.dart'
    show incomingControlOwnerScopeProvider;

const _fullReferencesType = 'incoming_control_references';
const _receivingReferencesType = 'incoming_control_receiving_references';

final incomingControlDraftStoreProvider = Provider<IncomingControlDraftStore>(
  (ref) => IncomingControlDraftStore(
    snapshots: ref.read(entitySnapshotServiceProvider.future),
    files: ref.read(encryptedLocalFileCacheProvider),
    ownerScope: () => ref.read(incomingControlOwnerScopeProvider),
  ),
);

final AutoDisposeFutureProviderFamily<IncomingControlReferences, int>
incomingControlReferencesProvider = FutureProvider.autoDispose.family<
  IncomingControlReferences,
  int
>((ref, projectId) async {
  ref.watch(incomingControlOwnerScopeProvider);
  final repository = ref.read(incomingControlRepositoryProvider);
  final store = ref.read(incomingControlOfflineStoreProvider);
  var active = true;
  ref.onDispose(() => active = false);
  var cache = await store.open(
    _fullReferencesType,
    projectId,
    active: () => active,
  );
  final IncomingControlReferences references;
  try {
    references = await repository.fetchReferences(projectId);
  } catch (error) {
    if (isIncomingControlAccessDenied(error)) {
      final changed = await cache?.invalidate(
        relatedType: _receivingReferencesType,
      );
      if (changed == true && active) {
        ref.invalidate(incomingControlReceivingReferencesProvider(projectId));
      }
      rethrow;
    }
    if (!isSnapshotOffline(error)) rethrow;
    final cached = await cache?.read('references', legacyKey: 'references');
    if (cached == null) rethrow;
    return IncomingControlReferences({
      ...cached.data,
      'from_cache': true,
      'cached_at': cached.pulledAt.toIso8601String(),
    });
  }
  if (cache != null && !references.can('create')) {
    final cached = await cache.read('references', legacyKey: 'references');
    final cachedGrant =
        cached != null && IncomingControlReferences(cached.data).can('create');
    final changed = await cache.invalidate(
      relatedType: _receivingReferencesType,
      keepCurrent: !cachedGrant,
    );
    if (changed && active) {
      ref.invalidate(incomingControlReceivingReferencesProvider(projectId));
    }
    if (cachedGrant) {
      cache = await store.open(
        _fullReferencesType,
        projectId,
        active: () => active,
      );
    }
  }
  await cache?.write('references', references.data, DateTime.now().toUtc());
  return references;
});

final incomingControlDetailProvider = FutureProvider.autoDispose
    .family<IncomingControlModel, int>((ref, id) {
      ref.watch(incomingControlOwnerScopeProvider);
      return ref.read(incomingControlRepositoryProvider).fetch(id);
    });

final incomingControlReceivingReferencesProvider = FutureProvider.autoDispose
    .family<IncomingControlReferences, int>((ref, projectId) async {
      ref.watch(incomingControlOwnerScopeProvider);
      final repository = ref.read(incomingControlRepositoryProvider);
      var active = true;
      ref.onDispose(() => active = false);
      final cache = await ref
          .read(incomingControlOfflineStoreProvider)
          .open(_receivingReferencesType, projectId, active: () => active);
      final IncomingControlReferences references;
      try {
        references = await repository.fetchReceivingReferences(projectId);
      } catch (error) {
        if (isIncomingControlAccessDenied(error) ||
            error is IncomingControlCreatePermissionException) {
          final changed = await cache?.invalidate(
            relatedType: _fullReferencesType,
          );
          if (changed == true && active) {
            ref.invalidate(incomingControlReferencesProvider(projectId));
          }
          rethrow;
        }
        if (error is IncomingControlNotReadyException ||
            error is FormatException) {
          await cache?.invalidate();
          rethrow;
        }
        if (!isSnapshotOffline(error)) rethrow;
        final cached = await cache?.read('references', legacyKey: 'references');
        if (cached == null) rethrow;
        final savedReferences = IncomingControlReferences({
          ...cached.data,
          'from_cache': true,
          'cached_at': cached.pulledAt.toIso8601String(),
        });
        if (savedReferences.enabled && !savedReferences.can('create')) {
          await cache?.invalidate();
          throw const IncomingControlCreatePermissionException();
        }
        return savedReferences;
      }
      await cache?.write('references', references.data, DateTime.now().toUtc());
      return references;
    });

extension IncomingControlReceivingState
    on AsyncValue<IncomingControlReferences>? {
  IncomingControlReferences? get receivingReferences =>
      this?.hasError == true ? null : this?.valueOrNull;

  bool get canSubmitReceiving =>
      this == null ||
      (this?.isLoading == false &&
          receivingReferences?.canSubmitReceiving == true);
}

final incomingControlHistoryProvider = FutureProvider.autoDispose
    .family<List<Map<String, dynamic>>, int>((ref, id) {
      ref.watch(incomingControlOwnerScopeProvider);
      return ref.read(incomingControlRepositoryProvider).fetchHistory(id);
    });

final incomingControlDependenciesProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>, int>((ref, id) {
      ref.watch(incomingControlOwnerScopeProvider);
      return ref.read(incomingControlRepositoryProvider).fetchDependencies(id);
    });
