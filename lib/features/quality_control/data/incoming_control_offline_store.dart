import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart'
    show SecretBoxAuthenticationError;
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/storage/cached_entity.dart';
import '../../../core/storage/cached_entity_codec.dart';
import '../../../core/storage/encrypted_local_file_cache.dart';
import '../../../core/storage/entity_snapshot_provider.dart';
import '../../../core/storage/entity_snapshot_service.dart';
import '../../../core/storage/entity_snapshot_store.dart';
import '../../auth/domain/auth_provider.dart';
import 'incoming_control_model.dart';

final incomingControlOwnerScopeProvider = Provider<String?>((ref) {
  final state = ref.watch(authProvider);
  if (state is! AuthAuthenticated || state.sessionIdentity == null) return null;
  final identity = state.sessionIdentity!;
  return '${identity.userId}:${identity.organizationId ?? 0}:${identity.sessionId}';
});

final incomingControlOfflineStoreProvider =
    Provider<IncomingControlOfflineStore>(
      (ref) => IncomingControlOfflineStore(
        snapshots: () => ref.read(entitySnapshotServiceProvider.future),
        files: ref.read(encryptedLocalFileCacheProvider),
        currentScope: () => ref.read(incomingControlOwnerScopeProvider),
      ),
    );

bool isIncomingControlAccessDenied(Object error) =>
    error is ApiException &&
    (error.statusCode == 401 || error.statusCode == 403);

class IncomingControlOfflineStore {
  IncomingControlOfflineStore({
    required Future<EntitySnapshotService> Function() snapshots,
    required EncryptedLocalFileCache files,
    required String? Function() currentScope,
  }) : _snapshots = snapshots,
       _files = files,
       _currentScope = currentScope;

  final Future<EntitySnapshotService> Function() _snapshots;
  final EncryptedLocalFileCache _files;
  final String? Function() _currentScope;
  Future<void> _mutations = Future.value();

  Future<void> _mutate(Future<void> Function() operation) {
    final mutation = _mutations.then((_) => operation());
    _mutations = mutation.then((_) {}, onError: (Object _) {});
    return mutation;
  }

  Future<IncomingControlOfflineScope?> open(
    String type,
    int projectId, {
    bool Function()? active,
  }) async {
    final scope = _currentScope();
    if (scope == null) return null;
    final service = await _snapshots();
    final owner = service.currentOwner;
    if (scope != _currentScope() || active?.call() == false) {
      throw const SnapshotOwnerChangedException();
    }
    if (owner == null) return null;
    final items = await service.getList(type, projectId);
    if (owner != service.currentOwner ||
        scope != _currentScope() ||
        active?.call() == false) {
      throw const SnapshotOwnerChangedException();
    }
    return IncomingControlOfflineScope._(
      service: service,
      owner: owner,
      scope: scope,
      files: _files,
      type: type,
      projectId: projectId,
      revokedAt: _revokedAt(items),
      isCurrent: () => scope == _currentScope() && active?.call() != false,
      mutate: _mutate,
    );
  }
}

class IncomingControlOfflineScope {
  IncomingControlOfflineScope._({
    required EntitySnapshotService service,
    required EntitySnapshotOwner owner,
    required String scope,
    required EncryptedLocalFileCache files,
    required String type,
    required int projectId,
    required DateTime? revokedAt,
    required bool Function() isCurrent,
    required Future<void> Function(Future<void> Function()) mutate,
  }) : _service = service,
       _owner = owner,
       _scope = scope,
       _files = files,
       _type = type,
       _projectId = projectId,
       _initialRevokedAt = revokedAt,
       _isCurrent = isCurrent,
       _mutate = mutate;

  final EntitySnapshotService _service;
  final EntitySnapshotOwner _owner;
  final String _scope;
  final EncryptedLocalFileCache _files;
  final String _type;
  final int _projectId;
  final DateTime? _initialRevokedAt;
  final bool Function() _isCurrent;
  final Future<void> Function(Future<void> Function()) _mutate;

  void ensureCurrent() {
    if (!_isCurrent() || _service.currentOwner != _owner) {
      throw const SnapshotOwnerChangedException();
    }
  }

  Future<({Map<String, dynamic> data, DateTime pulledAt})?> read(
    Object key, {
    String? legacyKey,
  }) async {
    ensureCurrent();
    try {
      final id = _remoteId(key);
      final entity = await _service.getOne(_type, id, projectId: _projectId);
      ensureCurrent();
      if (entity == null) {
        if (legacyKey == null) return null;
        final legacy = await _service.getOne(
          _type,
          legacyKey,
          projectId: _projectId,
        );
        ensureCurrent();
        if (legacy == null) return null;
        return (data: decodeSnapshotPayload(legacy), pulledAt: legacy.pulledAt);
      }
      final manifest = decodeSnapshotPayload(entity);
      if (manifest case {
        'path': final String path,
        'context': final String context,
        'length': final int length,
      }) {
        final data =
            await utf8.decoder
                .bind(
                  _files.decryptStream(
                    ownerIdentity: _scope,
                    encryptedPath: path,
                    context: context,
                    totalLength: length,
                  ),
                )
                .join();
        final current = await _service.getOne(_type, id, projectId: _projectId);
        ensureCurrent();
        if (current != null) {
          return (
            data: incomingMap(jsonDecode(data)),
            pulledAt: entity.pulledAt,
          );
        }
      }
      return null;
    } on FileSystemException {
      return null;
    } on SecretBoxAuthenticationError {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> write(
    Object key,
    Map<String, dynamic> data,
    DateTime pulledAt,
  ) => _mutate(() async {
    ensureCurrent();
    final id = _remoteId(key);
    final items = await _service.getList(_type, _projectId);
    ensureCurrent();
    if (_revokedAt(items) != _initialRevokedAt) {
      throw const ApiException(
        'Нет доступа к данным объекта.',
        statusCode: 403,
      );
    }
    final existing = items.where((item) => item.remoteId == id).firstOrNull;
    if (existing != null && existing.pulledAt.isAfter(pulledAt)) return;
    final context =
        '$_type:$_projectId:$id:${newIncomingControlOperationKey()}';
    final bytes = utf8.encode(jsonEncode(data));
    String? stagedPath;
    var saved = false;
    try {
      final path = await _files.streamPath(
        ownerIdentity: _scope,
        context: context,
      );
      stagedPath = path;
      await _files.appendEncryptedStream(
        ownerIdentity: _scope,
        context: context,
        encryptedPath: path,
        totalLength: bytes.length,
        source: Stream.value(bytes),
        cancelled: () {
          ensureCurrent();
          return false;
        },
      );
      ensureCurrent();
      await _service.putSnapshot(
        cachedEntityFromPayload(
          type: _type,
          remoteId: id,
          projectId: _projectId,
          pulledAt: pulledAt,
          payload: {'path': path, 'context': context, 'length': bytes.length},
        ),
        expectedOwner: _owner,
      );
      saved = true;
      ensureCurrent();
      if (items.any(isSnapshotPermissionRevoked)) {
        await _service.putSnapshot(
          snapshotCollectionMarker(
            type: _type,
            projectId: _projectId,
            at: pulledAt,
            extra: {'revoked_at': _initialRevokedAt?.toIso8601String()},
          ),
          expectedOwner: _owner,
        );
      }
    } on FileSystemException {
      ensureCurrent();
    } finally {
      if (!saved) await _delete(stagedPath);
    }
    if (saved && existing != null) {
      await _delete(decodeSnapshotPayload(existing)['path']);
    }
  });

  Future<bool> invalidate({
    String? relatedType,
    bool keepCurrent = false,
  }) async {
    var changedRelated = false;
    await _mutate(() async {
      if (!keepCurrent) await _invalidate(_type);
      if (relatedType != null) changedRelated = await _invalidate(relatedType);
    });
    return changedRelated;
  }

  Future<bool> _invalidate(String type) async {
    ensureCurrent();
    final items = await _service.getList(type, _projectId);
    ensureCurrent();
    if (items.any(isSnapshotPermissionRevoked)) return false;
    await _service.invalidateScope(type, _projectId, expectedOwner: _owner);
    for (final item in items) {
      if (!isSnapshotCollectionMarker(item)) {
        await _delete(decodeSnapshotPayload(item)['path']);
      }
    }
    return true;
  }

  String _remoteId(Object key) =>
      sha256.convert(utf8.encode(jsonEncode([_scope, key]))).toString();

  Future<void> _delete(Object? path) async {
    if (path is! String) return;
    try {
      await _files.deleteStagedUpload(path);
    } on FileSystemException {
      return;
    }
  }
}

DateTime? _revokedAt(List<CachedEntity> items) {
  final marker = items.where(isSnapshotCollectionMarker).firstOrNull;
  if (marker == null) return null;
  if (isSnapshotPermissionRevoked(marker)) return marker.pulledAt.toUtc();
  return DateTime.tryParse(
    decodeSnapshotPayload(marker)['revoked_at']?.toString() ?? '',
  )?.toUtc();
}
