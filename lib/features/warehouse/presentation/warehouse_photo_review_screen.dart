import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/error/user_message.dart';
import '../../../core/providers/module_provider.dart';
import '../../../core/services/permission_service.dart';
import '../../../core/sync/field_attachment_contract.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_error_state.dart';
import '../../../core/widgets/app_loading_state.dart';
import '../../../core/widgets/pro_page_scaffold.dart';
import '../../auth/domain/auth_provider.dart';
import '../../auth/domain/auth_session_provider.dart';
import '../../projects/domain/projects_provider.dart';
import '../data/warehouse_repository.dart';
import '../data/warehouse_summary_model.dart';

typedef WarehousePhotoReviewContext =
    ({
      String owner,
      int sessionVersion,
      String roles,
      int? project,
      String? projectRole,
    });

final warehousePhotoReviewContextProvider =
    Provider<WarehousePhotoReviewContext?>((ref) {
      final auth = ref.watch(authProvider);
      final owner = attachmentScopeForAuth(auth);
      if (auth is! AuthAuthenticated ||
          owner == null ||
          ref.watch(authOrganizationSwitchCountProvider) != 0) {
        return null;
      }

      final permissions = ref.watch(permissionServiceProvider);
      if (!permissions.canAccessModule(AppModule.basicWarehouse) ||
          !permissions.hasAnyPermission(const [
            'warehouse.view',
            'warehouse.manage_stock',
          ])) {
        return null;
      }

      final project = ref.watch(projectsProvider).selectedProject;
      return (
        owner: owner,
        sessionVersion: ref.watch(authSessionVersionProvider),
        roles: (auth.user.roles.toList()..sort()).join(','),
        project: project?.serverId,
        projectRole: project?.myRole,
      );
    });

String warehousePhotoSourceLabel(WarehousePhotoTarget target) {
  final ids = target.identifiers;
  final movement = ids['movement_id'];
  return movement != null
      ? 'Движение №$movement'
      : 'Остаток · склад №${ids['warehouse_id']} · материал №${ids['material_id']}';
}

class WarehousePhotoReviewScreen extends ConsumerStatefulWidget {
  const WarehousePhotoReviewScreen({
    super.key,
    required this.target,
    required this.reviewContext,
  });

  final WarehousePhotoTarget target;
  final WarehousePhotoReviewContext reviewContext;

  @override
  ConsumerState<WarehousePhotoReviewScreen> createState() =>
      _WarehousePhotoReviewScreenState();
}

class _WarehousePhotoReviewScreenState
    extends ConsumerState<WarehousePhotoReviewScreen> {
  Future<List<WarehousePhotoModel>>? _photos;
  CancelToken? _loadToken;
  bool _contextChanged = false;

  @override
  void initState() {
    super.initState();
    _contextChanged = !_hasContext;
    ref.listenManual(warehousePhotoReviewContextProvider, (_, current) {
      if (current == widget.reviewContext || _contextChanged) return;
      _loadToken?.cancel();
      setState(() {
        _contextChanged = true;
        _photos = null;
      });
    });
    if (!_contextChanged) _photos = _load();
  }

  bool get _hasContext =>
      !_contextChanged &&
      ref.read(warehousePhotoReviewContextProvider) == widget.reviewContext;

  Future<List<WarehousePhotoModel>> _load() async {
    final token = _loadToken = CancelToken();
    final repository = ref.read(warehouseRepositoryProvider);
    final ids = widget.target.identifiers;
    final movement = ids['movement_id'];
    final scopedSession = (
      owner: widget.reviewContext.owner,
      sessionVersion: widget.reviewContext.sessionVersion,
    );
    if (movement != null) {
      return repository.getMovementPhotos(
        movement,
        scopedSession: scopedSession,
        cancelToken: token,
      );
    }
    return repository.getBalancePhotos(
      ids['warehouse_id']!,
      ids['material_id']!,
      scopedSession: scopedSession,
      cancelToken: token,
    );
  }

  @override
  void dispose() {
    _loadToken?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasContext) {
      return const ProPageScaffold(
        title: 'Сверка фотографий',
        body: AppErrorState(
          title: 'Галерея недоступна',
          description:
              'Вернитесь в очередь и проверьте доступ к складу и выбранный объект.',
        ),
      );
    }

    final movement = widget.target.identifiers['movement_id'];
    return ProPageScaffold(
      title:
          movement == null
              ? 'Фотографии остатка'
              : 'Фотографии движения №$movement',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (movement == null) Text(warehousePhotoSourceLabel(widget.target)),
          FutureBuilder<List<WarehousePhotoModel>>(
            future: _photos,
            builder: _buildPhotos,
          ),
        ],
      ),
    );
  }

  Widget _buildPhotos(
    BuildContext context,
    AsyncSnapshot<List<WarehousePhotoModel>> snapshot,
  ) {
    if (!_hasContext) return const SizedBox.shrink();
    if (snapshot.connectionState != ConnectionState.done) {
      return const AppLoadingState(message: 'Загружаем фотографии');
    }
    if (snapshot.hasError) {
      return AppErrorState(
        title: 'Не удалось загрузить фотографии',
        description: UserMessage.fromError(snapshot.error!),
        onRetry: () {
          if (_hasContext) setState(() => _photos = _load());
        },
      );
    }
    final photos = snapshot.requireData;
    if (photos.isEmpty) {
      return const AppEmptyState(
        icon: Icons.photo_library_outlined,
        title: 'В галерее пока нет фотографий',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, photo) in photos.indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(photo.originalName ?? photo.name ?? 'Фото ${index + 1}'),
                SizedBox(
                  height: 224,
                  child: InteractiveViewer(
                    child: Image.network(
                      photo.url,
                      fit: BoxFit.contain,
                      excludeFromSemantics: true,
                      errorBuilder:
                          (_, __, ___) => const Center(
                            child: Text('Не удалось показать фото'),
                          ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
