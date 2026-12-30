import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:prohelpers_mobile/core/network/api_exception.dart';
import 'package:prohelpers_mobile/core/sync/queued_sync_operation.dart';
import 'package:prohelpers_mobile/core/sync/sync_operation_presentation.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_provider.dart';
import 'package:prohelpers_mobile/core/sync/sync_queue_service.dart';
import 'package:prohelpers_mobile/features/sync/domain/pending_sync_provider.dart';
import 'package:prohelpers_mobile/features/sync/presentation/pending_sync_screen.dart';
import 'package:prohelpers_mobile/core/theme/app_colors.dart';
import 'package:prohelpers_mobile/core/design/pro_status.dart';
import 'package:prohelpers_mobile/core/theme/app_typography.dart';
import 'package:prohelpers_mobile/core/widgets/app_error_state.dart';
import 'package:prohelpers_mobile/core/widgets/app_error_notice.dart';
import 'package:prohelpers_mobile/core/widgets/app_loading_state.dart';
import 'package:prohelpers_mobile/core/widgets/mesh_background.dart';
import 'package:prohelpers_mobile/core/widgets/pro_button.dart';
import 'package:prohelpers_mobile/core/widgets/pro_card.dart';
import 'package:prohelpers_mobile/core/widgets/pro_status_banner.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_provider.dart';
import 'package:prohelpers_mobile/features/auth/domain/auth_session_provider.dart';
import 'package:prohelpers_mobile/features/projects/domain/projects_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_request_model.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_attachment_delivery_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_request_detail_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/domain/site_requests_provider.dart';
import 'package:prohelpers_mobile/features/site_requests/data/site_requests_repository.dart';
import 'package:prohelpers_mobile/features/site_requests/presentation/screens/site_request_form_screen.dart';
import '../widgets/site_request_material_progress_card.dart';

class SiteRequestDetailScreen extends ConsumerWidget {
  const SiteRequestDetailScreen({super.key, required this.id});

  final int id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(siteRequestDetailProvider(id));
    final theme = Theme.of(context);

    return MeshBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          leading: IconButton(
            icon: Icon(
              Icons.arrow_back_ios_new_rounded,
              color: theme.colorScheme.onSurface,
            ),
            onPressed: () => Navigator.of(context).pop(),
          ),
          title: Text('Заявка', style: AppTypography.h2(context)),
        ),
        body:
            state.isLoading && state.request == null
                ? const AppLoadingState(message: 'Загружаем заявку')
                : state.error != null && state.request == null
                ? AppErrorState(
                  title:
                      state.permissionDenied
                          ? 'Нет доступа к заявке'
                          : 'Не удалось загрузить заявку',
                  description: state.error,
                  onRetry:
                      () =>
                          ref
                              .read(siteRequestDetailProvider(id).notifier)
                              .loadDetails(),
                )
                : Column(
                  children: [
                    Expanded(
                      child: _SiteRequestDetailContent(
                        request: state.request!,
                        fromCache: state.fromCache,
                        cacheError: state.error,
                        onEdit:
                            state.request!.canBeEdited
                                ? () async {
                                  final updated = await Navigator.of(
                                    context,
                                  ).push<bool>(
                                    MaterialPageRoute(
                                      builder:
                                          (_) => SiteRequestFormScreen(
                                            initialRequest: state.request,
                                          ),
                                    ),
                                  );

                                  if (updated == true && context.mounted) {
                                    await ref
                                        .read(siteRequestsProvider.notifier)
                                        .loadRequests(refresh: true);
                                    await ref
                                        .read(
                                          siteRequestDetailProvider(
                                            id,
                                          ).notifier,
                                        )
                                        .loadDetails();
                                  }
                                }
                                : null,
                      ),
                    ),
                  ],
                ),
        bottomNavigationBar:
            state.request == null
                ? null
                : _SiteRequestActions(
                  transitions: state.request!.availableTransitions,
                  isLoading: state.isActionLoading,
                  onTransitionSelected:
                      (transition) =>
                          _runTransitionAction(context, ref, transition),
                ),
      ),
    );
  }

  Future<void> _runTransitionAction(
    BuildContext context,
    WidgetRef ref,
    SiteRequestTransition transition,
  ) async {
    if (_statusRequiresReason(transition.status)) {
      await _showTransitionDialog(context, transition);
      return;
    }

    try {
      await ref
          .read(siteRequestDetailProvider(id).notifier)
          .changeStatus(transition.status);
    } catch (error) {
      if (!context.mounted) {
        return;
      }

      AppErrorNotice.show(context, error);
    }
  }

  Future<void> _showTransitionDialog(
    BuildContext context,
    SiteRequestTransition transition,
  ) => showDialog<void>(
    context: context,
    builder:
        (_) => _SiteRequestTransitionDialog(id: id, transition: transition),
  );
}

class _SiteRequestTransitionDialog extends ConsumerStatefulWidget {
  const _SiteRequestTransitionDialog({
    required this.id,
    required this.transition,
  });

  final int id;
  final SiteRequestTransition transition;

  @override
  ConsumerState<_SiteRequestTransitionDialog> createState() =>
      _SiteRequestTransitionDialogState();
}

class _SiteRequestTransitionDialogState
    extends ConsumerState<_SiteRequestTransitionDialog> {
  late final TextEditingController _controller;
  var _isSubmitting = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSubmitting) return;
    final notes = _controller.text;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      await ref
          .read(siteRequestDetailProvider(widget.id).notifier)
          .changeStatus(widget.transition.status, notes: notes);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorMessage = _transitionErrorMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      backgroundColor: theme.colorScheme.surface,
      title: Text(
        _transitionActionLabel(widget.transition),
        style: AppTypography.h2(context),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            maxLines: 3,
            style: AppTypography.bodyMedium(context),
            decoration: InputDecoration(
              hintText: 'Комментарий к решению',
              hintStyle: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(
                _errorMessage!,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Назад'),
        ),
        TextButton(
          onPressed: _isSubmitting ? null : _submit,
          child: Text(
            _isSubmitting
                ? 'Сохраняем...'
                : _transitionActionLabel(widget.transition),
            style: TextStyle(color: _transitionColor(widget.transition.status)),
          ),
        ),
      ],
    );
  }
}

class _SiteRequestDetailContent extends ConsumerWidget {
  const _SiteRequestDetailContent({
    required this.request,
    required this.fromCache,
    this.cacheError,
    this.onEdit,
  });

  final SiteRequestModel request;
  final bool fromCache;
  final String? cacheError;
  final Future<void> Function()? onEdit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (fromCache) ...[
            ProStatusBanner(
              title: 'Сохранённая заявка',
              description:
                  cacheError ??
                  'Показаны данные с устройства. Они могут быть неактуальны.',
              tone: ProStatusTone.info,
              fullText: true,
            ),
            const SizedBox(height: 16),
          ],
          _RequestHeroCard(request: request),
          const SizedBox(height: 16),
          if (!request.closedWithoutProcurement &&
              (request.requestType == 'material_request' ||
                  request.requestType == 'material')) ...[
            SiteRequestMaterialProgressCard(progress: request.materialProgress),
            const SizedBox(height: 16),
          ],
          _RequestAttentionBanner(request: request),
          const SizedBox(height: 16),
          _RequestContextCard(request: request),
          const SizedBox(height: 16),
          _RequestActorsCard(
            request: request,
            onAssign:
                request.canBeAssigned
                    ? () => _assignRequest(
                      context,
                      ref,
                      request.serverId,
                      hasAssignedUser: request.assignedUserId != null,
                    )
                    : null,
          ),
          _RequestFilesCard(
            key: ValueKey((request.serverId, request.projectId)),
            requestId: request.serverId,
            projectId: request.projectId,
            isDraft: request.status == 'draft',
          ),
          if (onEdit != null) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: onEdit == null ? null : () => onEdit!.call(),
                icon: const Icon(Icons.edit_outlined),
                label: const Text('Редактировать заявку'),
              ),
            ),
          ],
          if (_hasGroupSection(request)) ...[
            const SizedBox(height: 16),
            _RequestGroupCard(request: request),
          ],
          if (_hasResourceSection(request)) ...[
            const SizedBox(height: 16),
            _RequestResourcesCard(request: request),
          ],
          if (_hasProcurementSection(request)) ...[
            const SizedBox(height: 16),
            _RequestProcurementCard(request: request),
          ],
          if ((request.notes ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 16),
            _RequestTextCard(title: 'Комментарий', description: request.notes!),
          ],
          if ((request.description ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 16),
            _RequestTextCard(
              title: 'Описание',
              description: request.description!,
            ),
          ],
          if (request.history.isNotEmpty) ...[
            const SizedBox(height: 16),
            _RequestHistoryCard(history: request.history),
          ],
          const SizedBox(height: 112),
        ],
      ),
    );
  }
}

class _RequestHeroCard extends StatelessWidget {
  const _RequestHeroCard({required this.request});

  final SiteRequestModel request;

  @override
  Widget build(BuildContext context) {
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(request.title, style: AppTypography.h1(context)),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _InfoLabel(label: 'ID #${request.serverId}'),
              _StatusBadge(
                label: _statusLabel(request),
                color:
                    _receiptStatusNeedsCheck(request)
                        ? Theme.of(context).colorScheme.error
                        : request.closedWithoutProcurement
                        ? Theme.of(context).colorScheme.onSurfaceVariant
                        : _statusColor(request.status),
              ),
              _SoftBadge(
                icon: Icons.flag_outlined,
                label: _priorityLabel(request),
                color: _priorityColor(request.priority),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            _requestSubtitle(request),
            style: AppTypography.bodyLarge(context),
          ),
        ],
      ),
    );
  }
}

class _RequestAttentionBanner extends StatelessWidget {
  const _RequestAttentionBanner({required this.request});

  final SiteRequestModel request;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color =
        _receiptStatusNeedsCheck(request)
            ? theme.colorScheme.error
            : _attentionColor(request);

    return ProCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(_attentionIcon(request), color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _attentionTitle(request),
                  style: AppTypography.bodyLarge(
                    context,
                  ).copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 4),
                Text(
                  _attentionDescription(request),
                  style: AppTypography.bodyMedium(
                    context,
                  ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RequestContextCard extends StatelessWidget {
  const _RequestContextCard({required this.request});

  final SiteRequestModel request;

  @override
  Widget build(BuildContext context) {
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Контекст заявки', style: AppTypography.h2(context)),
          const SizedBox(height: 16),
          if ((request.projectName ?? '').trim().isNotEmpty)
            _ParamRow(
              icon: Icons.location_on_outlined,
              label: 'Объект',
              value: request.projectName!,
            ),
          _ParamRow(
            icon: Icons.category_outlined,
            label: 'Тип',
            value: _requestTypeLabel(request),
          ),
          _ParamRow(
            icon: Icons.flag_outlined,
            label: 'Приоритет',
            value: _priorityLabel(request),
            valueColor: _priorityColor(request.priority),
          ),
          _ParamRow(
            icon: Icons.radio_button_checked_outlined,
            label: 'Статус',
            value: _statusLabel(request),
            valueColor: _statusColor(request.status),
          ),
          if (request.createdAt != null)
            _ParamRow(
              icon: Icons.calendar_today_outlined,
              label: 'Создана',
              value: _formatDate(request.createdAt!),
            ),
          if ((request.requiredDate ?? '').trim().isNotEmpty)
            _ParamRow(
              icon: Icons.event_available_outlined,
              label: 'Нужна к дате',
              value: request.requiredDate!,
            ),
        ],
      ),
    );
  }
}

Future<void> _assignRequest(
  BuildContext context,
  WidgetRef ref,
  int requestId, {
  required bool hasAssignedUser,
}) async {
  final initialContext = ref.read(_requestFilesContextProvider);
  bool sameContext() =>
      context.mounted &&
      initialContext == ref.read(_requestFilesContextProvider) &&
      ref.read(authOrganizationSwitchCountProvider) == 0;
  try {
    final repository = ref.read(siteRequestsRepositoryProvider);
    final assignees = await repository.fetchAssignees(requestId);
    if (!context.mounted || !sameContext()) return;
    final selectedId = await showModalBottomSheet<int?>(
      context: context,
      builder:
          (sheetContext) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                  child: Text(
                    'Исполнители объекта',
                    style: AppTypography.h2(sheetContext),
                  ),
                ),
                if (assignees.isEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 4, 20, 20),
                    child: Text('Нет активных участников объекта'),
                  ),
                if (hasAssignedUser)
                  ListTile(
                    title: const Text('Снять исполнителя'),
                    onTap: () => Navigator.pop(sheetContext, -1),
                  ),
                ...assignees.map((user) {
                  final id = int.tryParse(user['id']?.toString() ?? '');
                  return ListTile(
                    title: Text(user['name']?.toString() ?? 'Сотрудник'),
                    onTap:
                        id == null
                            ? null
                            : () => Navigator.pop(sheetContext, id),
                  );
                }),
              ],
            ),
          ),
    );
    if (!context.mounted || selectedId == null || !sameContext()) return;
    await ref
        .read(siteRequestDetailProvider(requestId).notifier)
        .assignUser(selectedId == -1 ? null : selectedId);
  } catch (error) {
    if (context.mounted && sameContext()) AppErrorNotice.show(context, error);
  }
}

typedef _RequestFilesContext = ({String ownerScope, int? selectedProjectId});

final _requestFilesContextProvider = Provider<_RequestFilesContext?>((ref) {
  final ownerScope = ref.watch(authProvider.select(attachmentScopeForAuth));
  if (ownerScope == null) return null;
  final selectedProjectId = ref.watch(
    projectsProvider.select((state) => state.selectedProject?.serverId),
  );
  return (ownerScope: ownerScope, selectedProjectId: selectedProjectId);
});

const _requestFilesContextChanged =
    'Чтобы увидеть файлы, откройте заявку снова.';

class _RequestFilesCard extends ConsumerStatefulWidget {
  const _RequestFilesCard({
    required super.key,
    required this.requestId,
    required this.projectId,
    required this.isDraft,
  });
  final int requestId;
  final int? projectId;
  final bool isDraft;

  @override
  ConsumerState<_RequestFilesCard> createState() => _RequestFilesCardState();
}

class _RequestFilesCardState extends ConsumerState<_RequestFilesCard> {
  late final _RequestFilesContext? _initialContext;
  List<Map<String, dynamic>> _files = const [];
  Object? _filesError;
  DateTime? _lastFilesReadAt;
  int _fileLoadId = 0;
  bool _loadingFiles = false;
  bool _contextChanged = false;
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    _initialContext = ref.read(_requestFilesContextProvider);
    ref.listenManual(_requestFilesContextProvider, (_, next) {
      if (next != _initialContext) _contextChanged = true;
    });
    ref.listenManual(authOrganizationSwitchCountProvider, (previous, next) {
      if ((previous ?? 0) > 0 && next == 0 && _fileLoadId == 0) {
        unawaited(_load());
      }
    });
    unawaited(_load());
  }

  bool _isCurrent(_RequestFilesContext? current) =>
      mounted &&
      !_contextChanged &&
      current != null &&
      current == _initialContext;

  bool get _isCurrentContext =>
      mounted &&
      _isCurrent(ref.read(_requestFilesContextProvider)) &&
      ref.read(authOrganizationSwitchCountProvider) == 0;

  SiteRequestAttachmentDeliveryKey _deliveryKey(String scope) => (
    scope: scope,
    requestId: widget.requestId,
    projectId: widget.projectId,
  );

  Future<void> _load() async {
    if (!_isCurrentContext) return;

    final loadId = ++_fileLoadId;
    setState(() => _loadingFiles = true);
    var files = const <Map<String, dynamic>>[];
    Object? error;
    try {
      files = await ref
          .read(siteRequestsRepositoryProvider)
          .fetchFiles(widget.requestId);
    } catch (failure) {
      error = failure;
    }
    if (!mounted ||
        !_isCurrent(ref.read(_requestFilesContextProvider)) ||
        loadId != _fileLoadId) {
      return;
    }
    setState(() {
      _files = files;
      _filesError = error;
      if (error == null) {
        _lastFilesReadAt = DateTime.now();
      } else if (_isFilesAccessError(error)) {
        _lastFilesReadAt = null;
      }
      _loadingFiles = false;
    });
  }

  bool _isFilesAccessError(Object? error) =>
      error is ApiException && const [401, 403, 404].contains(error.statusCode);

  Iterable<QueuedSyncOperation> _requestOperations(PendingSyncState state) =>
      state.operations.where(
        (operation) =>
            operation.moduleSlug == 'site_requests' &&
            operation.operationType == 'upload_site_request_file' &&
            operation.method.toUpperCase() == 'POST' &&
            operation.endpoint == '/site-requests/${widget.requestId}/files' &&
            (operation.payload['queue_project_id'] == null ||
                int.tryParse('${operation.payload['queue_project_id']}') ==
                    widget.projectId) &&
            operation.payload['queue_scope'] == _initialContext?.ownerScope,
      );

  Future<void> _takePhoto() async {
    if (_uploading || !_isCurrentContext) return;
    setState(() => _uploading = true);
    try {
      final photo = await ImagePicker().pickImage(
        source: ImageSource.camera,
        imageQuality: 85,
      );
      if (photo == null || !_isCurrentContext) return;
      await ref
          .read(siteRequestsRepositoryProvider)
          .uploadFile(
            widget.requestId,
            photo.path,
            projectId: widget.projectId,
          );
      unawaited(_load());
    } on SyncQueuedException {
      if (_isCurrentContext) {
        unawaited(ref.read(pendingSyncProvider.notifier).load());
      }
    } catch (error) {
      if (mounted && _isCurrentContext) AppErrorNotice.show(context, error);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _deleteFile(int fileId) async {
    if (!_isCurrentContext) return;
    final service = ref.read(syncQueueServiceProvider).valueOrNull;
    final target = _deliveryKey(_initialContext!.ownerScope);
    try {
      await ref
          .read(siteRequestsRepositoryProvider)
          .deleteFile(widget.requestId, fileId);
      service?.forgetSiteRequestAttachment(
        scope: target.scope,
        requestId: target.requestId,
        fileId: fileId,
      );
      unawaited(_load());
    } catch (error) {
      if (mounted && _isCurrentContext) AppErrorNotice.show(context, error);
    }
  }

  void _openDelivery(QueuedSyncOperation operation) {
    if (!_isCurrentContext) return;
    final target = _deliveryKey(_initialContext!.ownerScope);
    final fileName = operation.attachments.singleOrNull?.filename;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder:
            (_) => Consumer(
              builder: (context, ref, _) {
                final current = ref.watch(_requestFilesContextProvider);
                final switching =
                    ref.watch(authOrganizationSwitchCountProvider) > 0;
                if (!_isCurrent(current) || switching) {
                  return Scaffold(
                    appBar: AppBar(title: const Text('Проверка отправки')),
                    body: const Center(
                      child: Text(_requestFilesContextChanged),
                    ),
                  );
                }
                final history =
                    ref
                        .watch(siteRequestAttachmentDeliveryProvider(target))
                        .valueOrNull;
                final delivery =
                    history
                        ?.where((entry) => entry.operationId == operation.id)
                        .firstOrNull;
                return PendingSyncScreen(
                  operationId: operation.id,
                  canAct: () => _isCurrentContext,
                  emptyState:
                      delivery?.fileId != null
                          ? _AttachmentDeliveryResult.confirmed(
                            name: delivery?.name ?? fileName,
                            showCheck: true,
                          )
                          : _AttachmentDeliveryResult(
                            name: delivery?.name ?? fileName,
                            status:
                                delivery != null
                                    ? 'Вложение удалено с устройства'
                                    : 'Результат отправки неизвестен',
                            showCheck: true,
                          ),
                );
              },
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(_requestFilesContextProvider);
    final switching = ref.watch(authOrganizationSwitchCountProvider) > 0;
    final available = _isCurrent(current) && !switching;
    final pending = available ? ref.watch(pendingSyncProvider) : null;
    final history =
        available
            ? ref
                    .watch(
                      siteRequestAttachmentDeliveryProvider(
                        _deliveryKey(current!.ownerScope),
                      ),
                    )
                    .valueOrNull ??
                const <SiteRequestAttachmentDelivery>[]
            : const <SiteRequestAttachmentDelivery>[];
    final confirmed = history.where((entry) => entry.fileId != null).toList();
    final confirmedOperations =
        confirmed.map((entry) => entry.operationId).toSet();
    final operations =
        pending == null
            ? const <QueuedSyncOperation>[]
            : _requestOperations(pending)
                .where(
                  (operation) => !confirmedOperations.contains(operation.id),
                )
                .toList();
    if (available) {
      ref.listen(pendingSyncProvider, (previous, next) {
        if (previous == null || next.isLoading || next.error != null) return;
        final ids =
            _requestOperations(next).map((operation) => operation.id).toSet();
        if (_isCurrentContext &&
            _requestOperations(
              previous,
            ).any((operation) => !ids.contains(operation.id))) {
          unawaited(_load());
        }
      });
    }
    final lastReadAt = _lastFilesReadAt;
    final listedFileIds =
        _loadingFiles
            ? const <int?>{}
            : _files.map((file) => int.tryParse('${file['id']}')).toSet();
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Файлы и фото', style: AppTypography.h2(context)),
              ),
              IconButton(
                onPressed: available && !_loadingFiles ? _load : null,
                icon: const Icon(Icons.refresh),
                tooltip: 'Обновить список файлов',
              ),
              IconButton(
                onPressed: available && !_uploading ? _takePhoto : null,
                icon: const Icon(Icons.add_a_photo_outlined),
                tooltip: 'Добавить фото',
              ),
            ],
          ),
          if (!available) const Text(_requestFilesContextChanged),
          if (available) ...[
            Text('Файлы прикладываются к заявке №${widget.requestId}.'),
            if (widget.isDraft)
              const Text('Черновик отправляется на согласование отдельно.'),
            const Text('Подтверждение загрузки относится только к файлу.'),
            const SizedBox(height: 8),
            if (_uploading)
              const LinearProgressIndicator(semanticsLabel: 'Отправка фото'),
            if (_loadingFiles)
              Semantics(
                liveRegion: true,
                child: Text(
                  lastReadAt == null
                      ? 'Загружаем список файлов…'
                      : 'Обновляем список файлов…',
                ),
              )
            else if (_filesError != null)
              Semantics(
                liveRegion: true,
                child: const Text('Не удалось загрузить файлы заявки.'),
              ),
            if (lastReadAt != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _filesError != null || _loadingFiles
                      ? 'Последнее успешное чтение с сервера ${_formatDateTime(lastReadAt)}'
                      : 'Список прочитан с сервера ${_formatDateTime(lastReadAt)}',
                ),
              ),
            if (!_loadingFiles && _filesError == null) ...[
              if (_files.isEmpty && confirmed.isEmpty)
                Text(
                  operations.isEmpty
                      ? 'К заявке пока не приложены файлы.'
                      : 'На сервере пока нет файлов этой заявки.',
                ),
              ..._files.map((file) {
                final url =
                    file['download_url']?.toString() ?? file['url']?.toString();
                final fileId = int.tryParse(file['id']?.toString() ?? '');
                final fileName = file['name']?.toString() ?? 'Файл';
                final isCameraName =
                    file['mime_type']?.toString().startsWith('image/') ==
                        true &&
                    RegExp(
                      r'^scaled_[0-9a-f-]{24,}\.(?:jpe?g|png|webp)$',
                      caseSensitive: false,
                    ).hasMatch(fileName);
                return ListTile(
                  dense: true,
                  title: Tooltip(
                    message: fileName,
                    child: Text(
                      isCameraName ? 'Фото' : fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  subtitle: const Text('На сервере'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.download_outlined),
                        tooltip: 'Скачать файл',
                        onPressed:
                            url == null
                                ? null
                                : () async {
                                  if (!_isCurrentContext) return;
                                  final uri = Uri.tryParse(url);
                                  if (uri != null) {
                                    await launchUrl(
                                      uri,
                                      mode: LaunchMode.externalApplication,
                                    );
                                  }
                                },
                      ),
                      if (file['can_delete'] == true && fileId != null)
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          tooltip: 'Удалить файл',
                          onPressed: () => _deleteFile(fileId),
                        ),
                    ],
                  ),
                );
              }),
            ],
            if (!_isFilesAccessError(_filesError))
              for (final entry in confirmed)
                if (!listedFileIds.contains(entry.fileId))
                  _AttachmentDeliveryResult.confirmed(name: entry.name),
          ],
          if (pending?.isLoading == true && operations.isEmpty)
            const Text('Проверяем статус отправки файлов…'),
          if (operations.isNotEmpty || pending?.error != null) ...[
            const Divider(),
            Text('Передача файлов', style: AppTypography.h2(context)),
            if (operations.isNotEmpty)
              const Text('Статусы из очереди на устройстве'),
            if (pending?.error != null) ...[
              const Text('Не удалось обновить статусы отправки.'),
              TextButton(
                onPressed: () {
                  if (_isCurrentContext) {
                    unawaited(ref.read(pendingSyncProvider.notifier).load());
                  }
                },
                child: const Text('Обновить статусы'),
              ),
            ],
            for (final operation in operations)
              for (final file in operation.attachments)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(file.filename ?? 'Фото или файл'),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        SyncOperationPresentation.statusLabel(operation.status),
                      ),
                      if (operation.lastAttemptAt case final attemptedAt?)
                        Text(
                          'Последняя попытка ${_formatDateTime(attemptedAt.toLocal())}',
                        )
                      else
                        Text(
                          'В очереди с ${_formatDateTime(operation.createdAt.toLocal())}',
                        ),
                      if (operation.status != SyncOperationStatuses.sending)
                        TextButton(
                          onPressed: () => _openDelivery(operation),
                          child: const Text('Проверить отправку'),
                        ),
                    ],
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

class _AttachmentDeliveryResult extends StatelessWidget {
  const _AttachmentDeliveryResult({
    required this.name,
    required this.status,
    this.showCheck = false,
  }) : confirmed = false;

  const _AttachmentDeliveryResult.confirmed({
    required this.name,
    this.showCheck = false,
  }) : status = 'Отправка подтверждена сервером',
       confirmed = true;

  final String? name;
  final String status;
  final bool showCheck;
  final bool confirmed;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(name?.isNotEmpty == true ? name! : 'Фото или файл'),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(status),
        if (confirmed) const Text('По ответу на загрузку в этой сессии'),
        if (showCheck)
          const Text(
            'Проверьте список файлов в заявке после восстановления связи.',
          ),
      ],
    ),
  );
}

class _RequestActorsCard extends StatelessWidget {
  const _RequestActorsCard({required this.request, this.onAssign});

  final SiteRequestModel request;
  final VoidCallback? onAssign;

  @override
  Widget build(BuildContext context) {
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Участники', style: AppTypography.h2(context)),
          const SizedBox(height: 16),
          if ((request.userName ?? '').trim().isNotEmpty)
            _ParamRow(
              icon: Icons.person_outline_rounded,
              label: 'Создал',
              value: request.userName!,
            ),
          if ((request.assignedUserName ?? '').trim().isNotEmpty)
            _ParamRow(
              icon: Icons.assignment_ind_outlined,
              label: 'Исполнитель',
              value: request.assignedUserName!,
            ),
          if (request.assignedUserId != null &&
              (request.assignedUserName ?? '').trim().isEmpty)
            _ParamRow(
              icon: Icons.assignment_ind_outlined,
              label: 'Исполнитель',
              value: 'Не отображается среди активных участников',
            ),
          if (onAssign != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: onAssign,
                icon: const Icon(Icons.person_add_alt_1_outlined),
                label: const Text('Назначить исполнителя'),
              ),
            ),
          if ((request.userName ?? '').trim().isEmpty &&
              (request.assignedUserName ?? '').trim().isEmpty &&
              request.assignedUserId == null)
            Text(
              'Исполнитель пока не назначен.',
              style: AppTypography.bodyMedium(context),
            ),
        ],
      ),
    );
  }
}

class _RequestResourcesCard extends StatelessWidget {
  const _RequestResourcesCard({required this.request});

  final SiteRequestModel request;

  @override
  Widget build(BuildContext context) {
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Что требуется', style: AppTypography.h2(context)),
          const SizedBox(height: 16),
          if ((request.materialName ?? '').trim().isNotEmpty) ...[
            _ParamRow(
              icon: Icons.inventory_2_outlined,
              label: 'Материал',
              value: request.materialName!,
            ),
            if (request.materialQuantity != null ||
                (request.materialUnit ?? '').trim().isNotEmpty)
              _ParamRow(
                icon: Icons.format_list_numbered_outlined,
                label: 'Количество',
                value: [
                      request.materialQuantity != null
                          ? _formatQuantity(request.materialQuantity!)
                          : null,
                      request.materialUnit,
                    ]
                    .whereType<String>()
                    .where((value) => value.trim().isNotEmpty)
                    .join(' '),
              ),
          ],
          if ((request.personnelTypeLabel ?? '').trim().isNotEmpty ||
              request.personnelCount != null) ...[
            if ((request.personnelTypeLabel ?? '').trim().isNotEmpty)
              _ParamRow(
                icon: Icons.groups_outlined,
                label: 'Персонал',
                value: request.personnelTypeLabel!,
              ),
            if (request.personnelCount != null)
              _ParamRow(
                icon: Icons.person_outline_rounded,
                label: 'Количество',
                value: '${request.personnelCount} чел.',
              ),
          ],
          if ((request.equipmentTypeLabel ?? request.equipmentType ?? '')
              .trim()
              .isNotEmpty) ...[
            _ParamRow(
              icon: Icons.precision_manufacturing_outlined,
              label: 'Техника',
              value: request.equipmentTypeLabel ?? request.equipmentType!,
            ),
            if ((request.rentalStartDate ?? '').trim().isNotEmpty)
              _ParamRow(
                icon: Icons.event_available_outlined,
                label: 'Начало аренды',
                value: request.rentalStartDate!,
              ),
            if ((request.rentalEndDate ?? '').trim().isNotEmpty)
              _ParamRow(
                icon: Icons.event_busy_outlined,
                label: 'Окончание аренды',
                value: request.rentalEndDate!,
              ),
          ],
        ],
      ),
    );
  }
}

class _RequestProcurementCard extends StatelessWidget {
  const _RequestProcurementCard({required this.request});

  final SiteRequestModel request;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reserveStatus =
        request.materialReserved
            ? 'Материал зарезервирован'
            : request.purchaseOrders.isNotEmpty
            ? 'Ожидается резервирование или приемка'
            : 'Закупка еще не запущена';

    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Закупка', style: AppTypography.h2(context)),
          const SizedBox(height: 16),
          _ParamRow(
            icon: Icons.inventory_outlined,
            label: 'Резерв',
            value: reserveStatus,
            valueColor: request.materialReserved ? AppColors.success : null,
          ),
          if (request.reservedQuantity != null)
            _ParamRow(
              icon: Icons.scale_outlined,
              label: 'В резерве',
              value: [
                    _formatQuantity(request.reservedQuantity!),
                    request.materialUnit,
                  ]
                  .whereType<String>()
                  .where((value) => value.trim().isNotEmpty)
                  .join(' '),
            ),
          if (request.reservedAt != null)
            _ParamRow(
              icon: Icons.schedule_outlined,
              label: 'Резерв создан',
              value: _formatDateTime(request.reservedAt!),
            ),
          if (request.warehouseId != null)
            _ParamRow(
              icon: Icons.warehouse_outlined,
              label: 'Склад',
              value: 'ID #${request.warehouseId}',
            ),
          if (request.purchaseRequests.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'Заявки на закупку',
              style: AppTypography.bodyLarge(
                context,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            ...request.purchaseRequests.map(
              (item) => _ProcurementItemTile(
                icon: Icons.request_quote_outlined,
                title:
                    item.number.isNotEmpty ? item.number : 'Заявка #${item.id}',
                subtitle:
                    item.createdAt != null
                        ? _formatDateTime(item.createdAt!)
                        : null,
                badgeLabel: _purchaseRequestStatusLabel(item),
                badgeColor: _statusColor(item.status),
              ),
            ),
          ],
          if (request.supplierRequests.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Заявки поставщикам',
              style: AppTypography.bodyLarge(
                context,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            ...request.supplierRequests.map(
              (item) => _ProcurementItemTile(
                icon: Icons.assignment_turned_in_outlined,
                title:
                    item.number.isNotEmpty
                        ? item.number
                        : 'Заявка поставщику #${item.id}',
                subtitle: [
                      item.supplierName,
                      if ((item.sentAt ?? '').trim().isNotEmpty) item.sentAt,
                      if (item.createdAt != null)
                        _formatDateTime(item.createdAt!),
                    ]
                    .whereType<String>()
                    .where((value) => value.trim().isNotEmpty)
                    .join(' • '),
                badgeLabel: _supplierRequestStatusLabel(item),
                badgeColor: _statusColor(item.status),
              ),
            ),
          ],
          if (request.purchaseOrders.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'Заказы поставщику',
              style: AppTypography.bodyLarge(
                context,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            ...request.purchaseOrders.map(
              (item) => _ProcurementItemTile(
                icon: Icons.shopping_cart_checkout_outlined,
                title:
                    item.number.isNotEmpty ? item.number : 'Заказ #${item.id}',
                subtitle: [
                      item.supplierName,
                      if ((item.deliveryDate ?? '').trim().isNotEmpty)
                        item.deliveryDate,
                      if (item.createdAt != null)
                        _formatDateTime(item.createdAt!),
                    ]
                    .whereType<String>()
                    .where((value) => value.trim().isNotEmpty)
                    .join(' • '),
                badgeLabel: _purchaseOrderStatusLabel(item),
                badgeColor: _statusColor(item.status),
              ),
            ),
          ],
          if (request.purchaseRequests.isEmpty &&
              request.supplierRequests.isEmpty &&
              request.purchaseOrders.isEmpty &&
              !request.materialReserved &&
              !request.materialsReceived) ...[
            const SizedBox(height: 4),
            Text(
              'Связанных закупок по этой заявке пока нет.',
              style: AppTypography.bodyMedium(
                context,
              ).copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

class _ProcurementItemTile extends StatelessWidget {
  const _ProcurementItemTile({
    required this.icon,
    required this.title,
    required this.badgeLabel,
    required this.badgeColor,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String badgeLabel;
  final Color badgeColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: 0.35,
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: AppTypography.bodyLarge(
                    context,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
                if ((subtitle ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    subtitle!,
                    style: AppTypography.bodyMedium(
                      context,
                    ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          _StatusBadge(label: badgeLabel, color: badgeColor),
        ],
      ),
    );
  }
}

class _RequestGroupCard extends StatelessWidget {
  const _RequestGroupCard({required this.request});

  final SiteRequestModel request;

  @override
  Widget build(BuildContext context) {
    final items = request.groupItems;

    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Состав заявки', style: AppTypography.h2(context)),
          const SizedBox(height: 8),
          Text(
            request.groupTitle?.trim().isNotEmpty == true
                ? request.groupTitle!
                : 'Группа материалов',
            style: AppTypography.bodyLarge(
              context,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Text(
            'Позиций в группе: ${request.groupRequestCount > 0 ? request.groupRequestCount : items.length}',
            style: AppTypography.bodyMedium(context),
          ),
          const SizedBox(height: 16),
          ...items.map((item) {
            final subtitle = [
              item.materialName ?? '',
              if (item.materialQuantity != null)
                '${_formatQuantity(item.materialQuantity!)} ${item.materialUnit ?? ''}'
                    .trim(),
              item.assignedUserName ?? '',
            ].where((value) => value.trim().isNotEmpty).join(' • ');

            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color:
                      item.isCurrent
                          ? Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.08)
                          : Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest
                              .withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.title,
                            style: AppTypography.bodyLarge(
                              context,
                            ).copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (item.isCurrent) _InfoLabel(label: 'Текущая'),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      subtitle.isEmpty
                          ? (item.requestTypeLabel ?? item.requestType)
                          : subtitle,
                      style: AppTypography.bodyMedium(context),
                    ),
                    const SizedBox(height: 6),
                    _StatusBadge(
                      label: item.statusLabel,
                      color: _statusColor(item.status),
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _RequestTextCard extends StatelessWidget {
  const _RequestTextCard({required this.title, required this.description});

  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: AppTypography.h2(context)),
          const SizedBox(height: 12),
          Text(description, style: AppTypography.bodyMedium(context)),
        ],
      ),
    );
  }
}

class _RequestHistoryCard extends StatelessWidget {
  const _RequestHistoryCard({required this.history});

  final List<SiteRequestHistoryEntry> history;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ProCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('История обработки', style: AppTypography.h2(context)),
          const SizedBox(height: 16),
          ...history.asMap().entries.map((entry) {
            final index = entry.key;
            final item = entry.value;
            final statusChange =
                [item.oldStatusLabel, item.newStatusLabel]
                    .whereType<String>()
                    .where((value) => value.trim().isNotEmpty)
                    .toList();

            return Padding(
              padding: EdgeInsets.only(
                bottom: index == history.length - 1 ? 0 : 14,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    margin: const EdgeInsets.only(top: 6),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.actionLabel,
                          style: AppTypography.bodyLarge(
                            context,
                          ).copyWith(fontWeight: FontWeight.w700),
                        ),
                        if ((item.userName ?? '').trim().isNotEmpty ||
                            item.createdAt != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            [
                                  item.userName,
                                  if (item.createdAt != null)
                                    _formatDateTime(item.createdAt!),
                                ]
                                .whereType<String>()
                                .where((value) => value.trim().isNotEmpty)
                                .join(' • '),
                            style: AppTypography.caption(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (statusChange.length == 2) ...[
                          const SizedBox(height: 6),
                          Text(
                            '${statusChange.first} → ${statusChange.last}',
                            style: AppTypography.bodyMedium(context),
                          ),
                        ],
                        if ((item.notes ?? '').trim().isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            item.notes!,
                            style: AppTypography.bodyMedium(context).copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _SiteRequestActions extends StatelessWidget {
  const _SiteRequestActions({
    required this.transitions,
    required this.isLoading,
    required this.onTransitionSelected,
  });

  final List<SiteRequestTransition> transitions;
  final bool isLoading;
  final ValueChanged<SiteRequestTransition> onTransitionSelected;

  @override
  Widget build(BuildContext context) {
    if (transitions.isEmpty) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final sortedTransitions = [...transitions]..sort(_compareTransitions);
    final primaryTransition = sortedTransitions.first;
    final secondaryTransitions = sortedTransitions
        .skip(1)
        .toList(growable: false);

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(32)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(
              alpha: theme.brightness == Brightness.dark ? 0.3 : 0.05,
            ),
            blurRadius: 20,
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: ProButton(
              text: _transitionActionLabel(primaryTransition),
              backgroundColor: _transitionColor(primaryTransition.status),
              isLoading: isLoading,
              onPressed: () => onTransitionSelected(primaryTransition),
            ),
          ),
          if (secondaryTransitions.isNotEmpty) ...[
            const SizedBox(width: 12),
            PopupMenuButton<SiteRequestTransition>(
              enabled: !isLoading,
              tooltip: 'Другие действия',
              onSelected: onTransitionSelected,
              itemBuilder:
                  (context) =>
                      secondaryTransitions.map((transition) {
                        return PopupMenuItem(
                          value: transition,
                          child: Text(
                            _transitionActionLabel(transition),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.bodyMedium(context).copyWith(
                              color: _transitionColor(transition.status),
                            ),
                          ),
                        );
                      }).toList(),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Icon(
                  Icons.more_horiz_rounded,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _InfoLabel extends StatelessWidget {
  const _InfoLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label, style: AppTypography.bodySmall(context)),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Text(
        label,
        style: AppTypography.bodySmall(
          context,
        ).copyWith(color: color, fontWeight: FontWeight.bold),
      ),
    );
  }
}

class _SoftBadge extends StatelessWidget {
  const _SoftBadge({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: AppTypography.caption(
              context,
            ).copyWith(color: color, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _ParamRow extends StatelessWidget {
  const _ParamRow({
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelStyle = AppTypography.bodyMedium(
      context,
    ).copyWith(color: theme.colorScheme.onSurfaceVariant);
    final valueStyle = AppTypography.bodyLarge(
      context,
    ).copyWith(color: valueColor);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 420;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child:
                    compact
                        ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: labelStyle),
                            const SizedBox(height: 2),
                            Text(value, style: valueStyle),
                          ],
                        )
                        : Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 108,
                              child: Text(label, style: labelStyle),
                            ),
                            Expanded(child: Text(value, style: valueStyle)),
                          ],
                        ),
              ),
            ],
          );
        },
      ),
    );
  }
}

bool _hasResourceSection(SiteRequestModel request) {
  return (request.materialName ?? '').trim().isNotEmpty ||
      request.materialQuantity != null ||
      (request.personnelTypeLabel ?? '').trim().isNotEmpty ||
      request.personnelCount != null ||
      (request.equipmentTypeLabel ?? request.equipmentType ?? '')
          .trim()
          .isNotEmpty;
}

bool _hasProcurementSection(SiteRequestModel request) {
  return request.purchaseRequests.isNotEmpty ||
      request.supplierRequests.isNotEmpty ||
      request.purchaseOrders.isNotEmpty ||
      request.deliverySummary != null ||
      request.materialReserved ||
      request.materialsReceived ||
      request.reservedQuantity != null ||
      request.reservedAt != null ||
      request.materialsReceivedAt != null ||
      request.warehouseId != null;
}

String _supplierRequestStatusLabel(SiteRequestSupplierRequestSummary item) {
  final label = item.statusLabel?.trim();
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return switch (item.status.trim().toLowerCase()) {
    'draft' => 'Черновик',
    'sent' => 'Отправлена',
    'responded' => 'Получен ответ',
    'cancelled' => 'Отменена',
    'expired' => 'Истек срок',
    _ => 'Статус не распознан',
  };
}

bool _hasGroupSection(SiteRequestModel request) {
  return request.groupItems.isNotEmpty;
}

String _purchaseRequestStatusLabel(SiteRequestPurchaseRequestSummary item) {
  final label = item.statusLabel?.trim();
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return switch (item.status.trim().toLowerCase()) {
    'draft' => 'Черновик',
    'pending' => 'На рассмотрении',
    'approved' => 'Согласована',
    'rejected' => 'Отклонена',
    'cancelled' => 'Отменена',
    _ => 'Статус не распознан',
  };
}

String _purchaseOrderStatusLabel(SiteRequestPurchaseOrderSummary item) {
  final label = item.statusLabel?.trim();
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return switch (item.status.trim().toLowerCase()) {
    'draft' => 'Черновик',
    'sent' => 'Отправлен поставщику',
    'confirmed' => 'Подтвержден поставщиком',
    'in_delivery' => 'В доставке',
    'partially_delivered' => 'Частично доставлен',
    'delivered' => 'Доставлен',
    'cancelled' => 'Отменен',
    'approved' => 'Подтвержден',
    _ => 'Статус не распознан',
  };
}

String _transitionActionLabel(SiteRequestTransition transition) {
  return switch (transition.status.trim().toLowerCase()) {
    'pending' => 'Отправить на согласование',
    'in_review' => 'Взять на рассмотрение',
    'approved' => 'Согласовать',
    'rejected' => 'Отклонить',
    'in_progress' => 'Запустить в работу',
    'fulfilled' => 'Отметить исполненной',
    'completed' => 'Подтвердить получение',
    'cancelled' => 'Отменить заявку',
    _ =>
      transition.name?.trim().isNotEmpty == true
          ? transition.name!.trim()
          : 'Выполнить действие',
  };
}

bool _statusRequiresReason(String status) {
  final normalized = status.trim().toLowerCase();
  return normalized == 'cancelled' || normalized == 'rejected';
}

String _transitionErrorMessage(Object error) {
  if (error is ApiException) {
    if (error.statusCode == 403) {
      return 'Недостаточно прав для изменения статуса заявки.';
    }
    if (error.message.trim().isNotEmpty) {
      return error.message.trim();
    }
  }

  return 'Не удалось изменить статус заявки. Проверьте подключение и повторите попытку.';
}

int _compareTransitions(
  SiteRequestTransition left,
  SiteRequestTransition right,
) {
  return _transitionPriority(
    right.status,
  ).compareTo(_transitionPriority(left.status));
}

int _transitionPriority(String status) {
  return switch (status.trim().toLowerCase()) {
    'approved' => 80,
    'in_review' => 70,
    'in_progress' => 60,
    'fulfilled' => 50,
    'completed' => 40,
    'pending' => 30,
    'cancelled' => 20,
    'rejected' => 10,
    _ => 0,
  };
}

bool _receiptStatusNeedsCheck(SiteRequestModel request) =>
    (request.requestType == 'material_request' ||
        request.requestType == 'material') &&
    !request.closedWithoutProcurement &&
    (request.status == 'fulfilled' || request.status == 'completed') &&
    !(request.materialProgress?.quantitiesConfirmed == true &&
        request.materialProgress?.isComplete == true);

String _attentionTitle(SiteRequestModel request) {
  final status = request.status.trim().toLowerCase();

  if (request.closedWithoutProcurement) return 'Заявка закрыта без закупки';
  if (_receiptStatusNeedsCheck(request)) {
    return request.materialProgress?.quantitiesConfirmed == true
        ? 'Остаток на объекте ещё не принят'
        : 'Проверьте получение на объекте';
  }

  if (_isUrgent(request.priority)) {
    return 'Срочная заявка';
  }

  return switch (status) {
    'draft' => 'Черновик еще не отправлен',
    'pending' || 'in_review' => 'Ожидает согласования',
    'approved' => 'Можно запускать в работу',
    'in_progress' => 'Заявка в исполнении',
    'fulfilled' => 'Нужно подтвердить получение',
    'completed' => 'Заявка уже закрыта',
    'cancelled' || 'rejected' => 'Заявка завершена без исполнения',
    _ => 'Проверьте текущее состояние заявки',
  };
}

String _attentionDescription(SiteRequestModel request) {
  final status = request.status.trim().toLowerCase();

  if (request.closedWithoutProcurement) {
    return request.closureReason ??
        'Потребность закрыта по отдельному решению.';
  }
  if (_receiptStatusNeedsCheck(request)) {
    return 'В заявке указан завершённый статус, но полная приёмка на объекте не подтверждена. Проверьте данные.';
  }

  if (_isUrgent(request.priority)) {
    return 'Приоритет высокий: желательно быстро подтвердить дальнейшие действия по заявке.';
  }

  return switch (status) {
    'draft' => 'Чтобы заявка попала в работу, отправьте ее на согласование.',
    'pending' || 'in_review' => 'Заявка ожидает решения или проверки.',
    'approved' => 'Заявка уже согласована и должна перейти к исполнению.',
    'in_progress' => 'Исполнение уже началось, держите срок и обратную связь.',
    'fulfilled' =>
      'По заявке пришел результат, осталось подтвердить получение.',
    'completed' => 'Все действия по этой заявке завершены.',
    'cancelled' => 'Заявка была отменена и больше не требует действий.',
    'rejected' => 'Заявка отклонена и не пойдет в исполнение.',
    _ => 'Статус не распознан, проверьте карточку заявки вручную.',
  };
}

IconData _attentionIcon(SiteRequestModel request) {
  final status = request.status.trim().toLowerCase();
  if (_receiptStatusNeedsCheck(request)) return Icons.error_outline_rounded;

  if (_isUrgent(request.priority)) {
    return Icons.priority_high_rounded;
  }

  return switch (status) {
    'draft' => Icons.edit_note_rounded,
    'pending' || 'in_review' => Icons.hourglass_top_rounded,
    'approved' => Icons.play_circle_outline_rounded,
    'in_progress' => Icons.sync_rounded,
    'fulfilled' => Icons.inventory_2_outlined,
    'completed' => Icons.check_circle_outline_rounded,
    'cancelled' || 'rejected' => Icons.cancel_outlined,
    _ => Icons.info_outline_rounded,
  };
}

Color _attentionColor(SiteRequestModel request) {
  if (_isUrgent(request.priority)) {
    return AppColors.error;
  }

  return _statusColor(request.status);
}

String _statusLabel(SiteRequestModel request) {
  if (request.closedWithoutProcurement) return 'Закрыта без закупки';
  if (_receiptStatusNeedsCheck(request)) return 'Получение не подтверждено';
  final label = request.statusLabel?.trim();
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return switch (request.status.trim().toLowerCase()) {
    'draft' => 'Черновик',
    'pending' => 'На согласовании',
    'in_review' => 'На проверке',
    'approved' => 'Согласована',
    'in_progress' => 'В работе',
    'fulfilled' => 'Исполнена',
    'completed' => 'Закрыта',
    'cancelled' => 'Отменена',
    'rejected' => 'Отклонена',
    _ => request.status,
  };
}

String _priorityLabel(SiteRequestModel request) {
  final label = request.priorityLabel?.trim();
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return switch (request.priority.trim().toLowerCase()) {
    'urgent' => 'Срочно',
    'high' => 'Высокий',
    'medium' => 'Средний',
    'low' => 'Низкий',
    _ => 'Не указан',
  };
}

String _requestTypeLabel(SiteRequestModel request) {
  final label = request.requestTypeLabel?.trim();
  if (label != null && label.isNotEmpty) {
    return label;
  }

  return switch (request.requestType.trim().toLowerCase()) {
    'material' || 'material_request' => 'Материалы',
    'personnel' || 'personnel_request' => 'Персонал',
    'equipment' || 'equipment_request' => 'Техника',
    'info_request' => 'Запрос информации',
    'issue_report' => 'Сообщение о проблеме',
    'other' => 'Другое',
    _ => 'Заявка',
  };
}

String _requestSubtitle(SiteRequestModel request) {
  if ((request.materialName ?? '').trim().isNotEmpty) {
    final parts = <String>[
      request.materialName!,
      if (request.materialQuantity != null)
        _formatQuantity(request.materialQuantity!),
      if ((request.materialUnit ?? '').trim().isNotEmpty) request.materialUnit!,
    ];
    return parts.join(' ');
  }

  if ((request.personnelTypeLabel ?? '').trim().isNotEmpty) {
    final parts = <String>[
      request.personnelTypeLabel!,
      if (request.personnelCount != null) '${request.personnelCount} чел.',
    ];
    return parts.join(' • ');
  }

  if ((request.equipmentTypeLabel ?? request.equipmentType ?? '')
      .trim()
      .isNotEmpty) {
    return request.equipmentTypeLabel ?? request.equipmentType!;
  }

  return request.description?.trim().isNotEmpty == true
      ? request.description!
      : 'Без дополнительного описания';
}

Color _statusColor(String status) {
  return switch (status.trim().toLowerCase()) {
    'draft' => AppColors.textSecondary,
    'pending' => AppColors.warning,
    'pending_approval' => AppColors.warning,
    'in_review' => AppColors.primary,
    'approved' => AppColors.primary,
    'in_progress' => AppColors.secondary,
    'sent' => AppColors.primary,
    'confirmed' => AppColors.success,
    'in_delivery' => AppColors.warning,
    'fulfilled' => AppColors.success,
    'completed' => AppColors.success,
    'delivered' => AppColors.success,
    'on_hold' => AppColors.warning,
    'cancelled' || 'rejected' => AppColors.error,
    _ => AppColors.textSecondary,
  };
}

Color _priorityColor(String priority) {
  return switch (priority.trim().toLowerCase()) {
    'high' || 'urgent' => AppColors.error,
    'medium' => AppColors.warning,
    'normal' => AppColors.textSecondary,
    'low' => AppColors.success,
    _ => AppColors.textSecondary,
  };
}

Color _transitionColor(String status) {
  return switch (status.trim().toLowerCase()) {
    'approved' || 'completed' || 'fulfilled' => AppColors.success,
    'rejected' || 'cancelled' => AppColors.error,
    'pending' || 'in_review' => AppColors.primary,
    'in_progress' => AppColors.secondary,
    _ => AppColors.primary,
  };
}

bool _isUrgent(String priority) {
  final value = priority.trim().toLowerCase();
  return value == 'high' || value == 'urgent';
}

String _formatQuantity(double value) {
  return value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
}

String _formatDate(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day.$month.${date.year}';
}

String _formatDateTime(DateTime dateTime) {
  final day = dateTime.day.toString().padLeft(2, '0');
  final month = dateTime.month.toString().padLeft(2, '0');
  final hour = dateTime.hour.toString().padLeft(2, '0');
  final minute = dateTime.minute.toString().padLeft(2, '0');
  return '$day.$month.${dateTime.year} $hour:$minute';
}
