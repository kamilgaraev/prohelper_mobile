import 'dart:async';

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../network/dio_client.dart';
import '../storage/isar_service.dart';
import '../storage/encrypted_local_file_cache.dart';
import 'isar_sync_queue_store.dart';
import 'sync_queue_service.dart';
import 'sync_queue_store.dart';
import '../../features/auth/domain/auth_provider.dart';
import '../../features/auth/domain/auth_session_provider.dart';

bool shouldAutoFlushQueueOnAuthTransition({
  required bool previousOnlineVerified,
  required String? previousScope,
  required bool nextOnlineVerified,
  required String? nextScope,
}) {
  return nextOnlineVerified &&
      nextScope != null &&
      (!previousOnlineVerified || previousScope != nextScope);
}

String? queueScopeToClearOnAuthTransition(AuthState previous, AuthState next) {
  String? scopeOf(AuthState state) {
    final identity = retainedSessionIdentity(state);
    if (identity == null) return null;
    return '${identity.userId}:${identity.organizationId ?? 0}:${identity.sessionId}';
  }

  final oldScope = scopeOf(previous);
  if (oldScope == null || oldScope == scopeOf(next)) return null;
  return oldScope;
}

Future<void> discardSyncScope(Ref ref, String scope) async {
  final files = ref.read(encryptedLocalFileCacheProvider);
  try {
    await (await ref.read(syncQueueServiceProvider.future)).clearScope(scope);
  } finally {
    await files.clearIdentity(scope);
  }
}

final syncQueueStoreProvider = FutureProvider<SyncQueueStore>((ref) async {
  final isar = await ref.watch(isarProvider.future);
  return IsarSyncQueueStore(isar);
});

final syncQueueServiceProvider = FutureProvider<SyncQueueService>((ref) async {
  final store = await ref.watch(syncQueueStoreProvider.future);
  final fileCache = ref.read(encryptedLocalFileCacheProvider);
  unawaited(fileCache.clearTemporaryPlaintext());
  String? scopeFor(AuthState state) {
    if (state is! AuthAuthenticated || state.sessionIdentity == null) {
      return null;
    }
    final identity = state.sessionIdentity!;
    return '${identity.userId}:${identity.organizationId ?? 0}:${identity.sessionId}';
  }

  late final SyncQueueService service;

  ref.listen<AuthState>(authProvider, (previous, next) {
    final oldScope = scopeFor(previous ?? AuthInitial());
    final newScope = scopeFor(next);
    final scopeToClear = queueScopeToClearOnAuthTransition(
      previous ?? AuthInitial(),
      next,
    );
    if (scopeToClear != null) {
      unawaited(
        service
            .clearScope(scopeToClear)
            .whenComplete(() => fileCache.clearIdentity(scopeToClear)),
      );
    }
    final wasVerified =
        previous is AuthAuthenticated &&
        previous.isOnlineVerified &&
        previous.sessionIdentity != null;
    final isVerified =
        next is AuthAuthenticated &&
        next.isOnlineVerified &&
        next.sessionIdentity != null;
    if (shouldAutoFlushQueueOnAuthTransition(
      previousOnlineVerified: wasVerified,
      previousScope: oldScope,
      nextOnlineVerified: isVerified,
      nextScope: newScope,
    )) {
      unawaited(service.retryDueOperations());
    }
  });
  service = SyncQueueService(
    store: store,
    dio: ref.read(dioProvider),
    standaloneAttachmentReplayEnabled: true,
    currentScope: () {
      final state = ref.read(authProvider);
      if (state is! AuthAuthenticated || state.sessionIdentity == null) {
        return null;
      }
      final identity = state.sessionIdentity!;
      return '${identity.userId}:${identity.organizationId ?? 0}:${identity.sessionId}';
    },
    attachmentContextAvailable:
        () => ref.read(authOrganizationSwitchCountProvider) == 0,
    onlineVerified: () {
      final state = ref.read(authProvider);
      return state is AuthAuthenticated &&
          state.isOnlineVerified &&
          state.sessionIdentity != null;
    },
    stageQueuedAttachment:
        (attachment, ownerIdentity, context) => fileCache.stageQueuedAttachment(
          ownerIdentity: ownerIdentity,
          context: context,
          sourcePath: attachment.path,
        ),
    verifyOnline: () async {
      final before = scopeFor(ref.read(authProvider));
      if (before == null) return false;
      final accepted =
          await ref.read(authProvider.notifier).verifyOnlineForQueue();
      final current = ref.read(authProvider);
      return accepted &&
          scopeFor(current) == before &&
          current is AuthAuthenticated &&
          current.isOnlineVerified;
    },
    materializeAttachment:
        (attachment, ownerIdentity) => fileCache.materialize(
          ownerIdentity: ownerIdentity,
          encryptedPath: attachment.path,
          context: attachment.context ?? '',
          fileName: attachment.filename,
        ),
    deleteMaterializedAttachment: (path) => fileCache.deleteStagedUpload(path),
    deleteQueuedAttachment:
        (attachment) => fileCache.deleteStagedUpload(attachment.path),
  );
  return service;
});

final syncQueueProvider =
    StateNotifierProvider<SyncQueueNotifier, SyncQueueProcessResult?>((ref) {
      return SyncQueueNotifier(ref.read(syncQueueServiceProvider.future));
    });

class SyncQueueNotifier extends StateNotifier<SyncQueueProcessResult?> {
  SyncQueueNotifier(this._serviceFuture) : super(null);

  final Future<SyncQueueService> _serviceFuture;
  Future<SyncQueueProcessResult>? _pending;

  Future<SyncQueueProcessResult> retryPending() {
    return _pending ??= _retry().whenComplete(() => _pending = null);
  }

  Future<SyncQueueProcessResult> _retry() async {
    final result = await (await _serviceFuture).retryDueOperations();
    state = result;
    return result;
  }
}
