import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../core/error/user_message.dart';
import '../../../core/providers/module_provider.dart';
import '../../../core/services/permission_service.dart';
import '../../../core/sync/sync_queue_service.dart';
import '../../../core/utils/quantity_format.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/design/pro_status.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_error_notice.dart';
import '../../../core/widgets/app_error_state.dart';
import '../../../core/widgets/app_loading_state.dart';
import '../../../core/widgets/industrial_card.dart';
import '../../../core/widgets/pro_action_tile.dart';
import '../../../core/widgets/pro_metric_grid.dart';
import '../../../core/widgets/pro_metric_tile.dart';
import '../../../core/widgets/pro_status_banner.dart';
import '../../auth/domain/auth_provider.dart';
import '../../auth/domain/auth_session_provider.dart';
import '../../projects/domain/projects_provider.dart';
import '../data/warehouse_media_picker.dart';
import '../data/warehouse_repository.dart';
import '../data/warehouse_summary_model.dart';
import '../domain/warehouse_provider.dart';
import 'warehouse_receipt_sheet.dart';
import 'warehouse_scan_screen.dart';
import 'warehouse_tasks_screen.dart';
import 'project_material_deliveries_screen.dart';
import 'project_resource_analytics_screen.dart';
import 'warehouse_custody_screen.dart';

enum _MovementFilter {
  all('Все'),
  receipt('Приход'),
  writeOff('Списание'),
  transfer('Перемещения');

  const _MovementFilter(this.label);

  final String label;
}

Future<bool?> showWarehouseReceiptSheet(
  BuildContext context, {
  required WarehouseSummaryModel summary,
  int? initialWarehouseId,
  WarehouseMaterialOption? initialMaterial,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder:
        (_) => WarehouseReceiptSheet(
          summary: summary,
          initialWarehouseId: initialWarehouseId,
          initialMaterial: initialMaterial,
        ),
  );
}

class WarehouseScreen extends ConsumerStatefulWidget {
  const WarehouseScreen({super.key});

  @override
  ConsumerState<WarehouseScreen> createState() => _WarehouseScreenState();
}

class _WarehouseScreenState extends ConsumerState<WarehouseScreen> {
  _MovementFilter _selectedFilter = _MovementFilter.all;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(warehouseProvider.notifier).load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(warehouseProvider);
    final permissions = ref.watch(permissionServiceProvider);
    final canReceiveMaterials =
        permissions.canAccessModule(AppModule.basicWarehouse) &&
        permissions.hasAnyPermission(const [
          'warehouse.receipts',
          'warehouse.manage_stock',
        ]);
    final canViewCustody =
        permissions.canAccessModule(AppModule.basicWarehouse) &&
        permissions.hasAnyPermission(const [
          'warehouse.view_custody',
          'warehouse.manage_stock',
        ]);
    final selectedProject = ref.watch(projectsProvider).selectedProject;
    final data = state.data;
    final filteredMovements =
        data == null
            ? const <WarehouseMovementModel>[]
            : data.recentMovements
                .where((movement) => _matchesFilter(movement, _selectedFilter))
                .toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Склад'), centerTitle: false),
      body: RefreshIndicator(
        onRefresh: () => ref.read(warehouseProvider.notifier).load(),
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (state.isLoading && data == null)
              const SliverFillRemaining(
                child: AppLoadingState(message: 'Загружаем склад'),
              )
            else if (state.error != null && data == null)
              SliverFillRemaining(
                child: AppErrorState(
                  title:
                      state.permissionDenied
                          ? 'Недостаточно прав для склада'
                          : 'Не удалось загрузить склад',
                  description: state.error,
                  onRetry: () => ref.read(warehouseProvider.notifier).load(),
                ),
              )
            else if (data == null)
              const SliverFillRemaining(
                child: AppEmptyState(
                  icon: Icons.warehouse_outlined,
                  title: 'Нет данных по складу',
                  description:
                      'Когда на сервере появятся данные, они отобразятся здесь.',
                ),
              )
            else ...[
              if (state.fromCache || state.hasDirtyLocal || state.error != null)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                  sliver: SliverToBoxAdapter(
                    child: ProStatusBanner(
                      title:
                          state.hasDirtyLocal
                              ? 'Есть локальные изменения'
                              : 'Показаны сохранённые данные',
                      description:
                          state.error ??
                          'Актуальность данных не подтверждена сетью.',
                      tone:
                          state.hasDirtyLocal || state.error != null
                              ? ProStatusTone.warning
                              : ProStatusTone.info,
                      fullText: true,
                    ),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: _SummarySection(summary: data.summary),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: _OperationalHighlights(summary: data.summary),
                ),
              ),
              if (canReceiveMaterials)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  sliver: SliverToBoxAdapter(
                    child: _ReceiptEntryCard(
                      onTap: () => _openReceiptSheet(context, data),
                    ),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: _ScanEntryCard(
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => WarehouseScanScreen(summary: data),
                        ),
                      );
                    },
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: _TaskQueueEntryCard(
                    onTap: () => _openTasksScreen(context, data),
                  ),
                ),
              ),
              if (canReceiveMaterials)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  sliver: SliverToBoxAdapter(
                    child: _ProjectDeliveriesEntryCard(
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder:
                                (_) => const ProjectMaterialDeliveriesScreen(),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              if (selectedProject != null)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  sliver: SliverToBoxAdapter(
                    child: _ResourceAnalyticsEntryCard(
                      projectName: selectedProject.name,
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder:
                                (_) => ProjectResourceAnalyticsScreen(
                                  projectId: selectedProject.serverId,
                                  projectName: selectedProject.name,
                                ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              if (canViewCustody)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  sliver: SliverToBoxAdapter(
                    child: _CustodyEntryCard(
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const WarehouseCustodyScreen(),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: _SectionHeader(
                    title: 'Склады',
                    subtitle:
                        data.warehouses.isEmpty
                            ? 'Пока нет активных складов.'
                            : 'Открывай остатки, прикрепляй фото и запускай приход прямо с телефона.',
                  ),
                ),
              ),
              if (data.warehouses.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: AppEmptyState(
                      icon: Icons.inventory_2_outlined,
                      title: 'Складов пока нет',
                      description:
                          'Когда в организации появятся активные склады, они будут показаны здесь.',
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final warehouse = data.warehouses[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _WarehouseCard(
                          warehouse: warehouse,
                          onOpenBalances:
                              () => _openBalancesSheet(context, warehouse),
                          onOpenReceipt:
                              canReceiveMaterials
                                  ? () => _openReceiptSheet(
                                    context,
                                    data,
                                    initialWarehouseId: warehouse.id,
                                  )
                                  : null,
                          onOpenTasks:
                              () => _openTasksScreen(
                                context,
                                data,
                                initialWarehouseId: warehouse.id,
                              ),
                        ),
                      );
                    }, childCount: data.warehouses.length),
                  ),
                ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: _SectionHeader(
                    title: 'Последние движения',
                    subtitle:
                        'По каждому движению можно открыть галерею и дозагрузить фотографии.',
                  ),
                ),
              ),
              if (data.recentMovements.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children:
                            _MovementFilter.values.map((filter) {
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: FilterChip(
                                  selected: _selectedFilter == filter,
                                  label: Text(filter.label),
                                  onSelected:
                                      (_) => setState(() {
                                        _selectedFilter = filter;
                                      }),
                                ),
                              );
                            }).toList(),
                      ),
                    ),
                  ),
                ),
              if (data.recentMovements.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: AppEmptyState(
                      icon: Icons.swap_horiz_rounded,
                      title: 'Движений пока нет',
                      description:
                          'Последние складские операции появятся здесь.',
                    ),
                  ),
                )
              else if (filteredMovements.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: AppEmptyState(
                      icon: Icons.filter_alt_off_outlined,
                      title: 'По фильтру ничего не найдено',
                      description:
                          'Попробуй переключить фильтр и посмотреть другие движения.',
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final movement = filteredMovements[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _MovementCard(
                          movement: movement,
                          onOpenGallery:
                              () => _openMovementGallery(context, movement),
                        ),
                      );
                    }, childCount: filteredMovements.length),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  bool _matchesFilter(WarehouseMovementModel movement, _MovementFilter filter) {
    return switch (filter) {
      _MovementFilter.all => true,
      _MovementFilter.receipt => movement.movementType == 'receipt',
      _MovementFilter.writeOff => movement.movementType == 'write_off',
      _MovementFilter.transfer =>
        movement.movementType == 'transfer_in' ||
            movement.movementType == 'transfer_out',
    };
  }

  Future<void> _openBalancesSheet(
    BuildContext context,
    WarehouseCardModel warehouse,
  ) async {
    final ownerScope = attachmentScopeForAuth(ref.read(authProvider));
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder:
          (_) => _WarehouseBalancesSheet(
            warehouse: warehouse,
            photoOwnerScope: ownerScope,
            canReceiveMaterials: _canReceiveMaterials(),
            onReceiptRequested: () async {
              Navigator.of(context).pop();
              final summary = ref.read(warehouseProvider).data;
              if (summary != null) {
                await _openReceiptSheet(
                  context,
                  summary,
                  initialWarehouseId: warehouse.id,
                );
              }
            },
          ),
    );
  }

  bool _canReceiveMaterials() {
    final permissions = ref.read(permissionServiceProvider);
    return permissions.canAccessModule(AppModule.basicWarehouse) &&
        permissions.hasAnyPermission(const [
          'warehouse.receipts',
          'warehouse.manage_stock',
        ]);
  }

  Future<void> _openReceiptSheet(
    BuildContext context,
    WarehouseSummaryModel summary, {
    int? initialWarehouseId,
  }) async {
    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder:
          (_) => WarehouseReceiptSheet(
            summary: summary,
            initialWarehouseId: initialWarehouseId,
          ),
    );

    if (created != true || !mounted) {
      return;
    }

    await ref.read(warehouseProvider.notifier).load();

    if (!context.mounted) {
      return;
    }

    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Приход успешно проведен.')));
  }

  Future<void> _openMovementGallery(
    BuildContext context,
    WarehouseMovementModel movement,
  ) async {
    final ownerScope = attachmentScopeForAuth(ref.read(authProvider));
    if (ownerScope == null ||
        ref.read(authOrganizationSwitchCountProvider) != 0) {
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder:
          (_) => _WarehousePhotoGallerySheet(
            ownerScope: ownerScope,
            title: movement.materialName ?? 'Материал не указан',
            subtitle: movement.documentNumber ?? movement.movementTypeLabel,
            initialPhotos: movement.photoGallery,
            onUpload: (paths) {
              return ref
                  .read(warehouseRepositoryProvider)
                  .uploadMovementPhotos(movement.id, paths);
            },
            onDelete: (fileId) {
              return ref
                  .read(warehouseRepositoryProvider)
                  .deleteMovementPhoto(movement.id, fileId);
            },
          ),
    );

    if (mounted &&
        attachmentScopeForAuth(ref.read(authProvider)) == ownerScope) {
      await ref.read(warehouseProvider.notifier).load();
    }
  }

  Future<void> _openTasksScreen(
    BuildContext context,
    WarehouseSummaryModel summary, {
    int? initialWarehouseId,
  }) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder:
            (_) => WarehouseTasksScreen(
              summary: summary,
              initialWarehouseId: initialWarehouseId,
            ),
      ),
    );

    if (mounted) {
      await ref.read(warehouseProvider.notifier).load();
    }
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: AppTypography.h2(context)),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: AppTypography.bodyMedium(
            context,
          ).copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _ReceiptEntryCard extends StatelessWidget {
  const _ReceiptEntryCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ProActionTile(
      title: 'Оприходовать',
      fullText: true,
      subtitle: 'Принять материалы на склад с фото и документом.',
      icon: Icons.add_a_photo_outlined,
      tone: ProStatusTone.success,
      onTap: onTap,
    );
  }
}

class _ScanEntryCard extends StatelessWidget {
  const _ScanEntryCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ProActionTile(
      title: 'Сканирование склада',
      fullText: true,
      subtitle:
          'Распознать код и сразу перейти к подходящей складской операции.',
      icon: Icons.qr_code_scanner_rounded,
      onTap: onTap,
    );
  }
}

class _TaskQueueEntryCard extends StatelessWidget {
  const _TaskQueueEntryCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ProActionTile(
      title: 'Очередь складских задач',
      fullText: true,
      subtitle:
          'Приемка, размещение, перемещение и инвентаризация в одном потоке.',
      icon: Icons.task_alt_rounded,
      tone: ProStatusTone.success,
      onTap: onTap,
    );
  }
}

class _ProjectDeliveriesEntryCard extends StatelessWidget {
  const _ProjectDeliveriesEntryCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ProActionTile(
      title: 'Материалы на объект',
      fullText: true,
      subtitle: 'Поставки из склада и закупок, приемка доставки на объекте.',
      icon: Icons.local_shipping_outlined,
      tone: ProStatusTone.success,
      onTap: onTap,
    );
  }
}

class _ResourceAnalyticsEntryCard extends StatelessWidget {
  const _ResourceAnalyticsEntryCard({
    required this.projectName,
    required this.onTap,
  });

  final String projectName;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ProActionTile(
      title: 'Остатки и расход объекта',
      fullText: true,
      subtitle:
          'Материалы, доступный остаток и расход по журналу: $projectName.',
      icon: Icons.analytics_outlined,
      tone: ProStatusTone.success,
      onTap: onTap,
    );
  }
}

class _CustodyEntryCard extends StatelessWidget {
  const _CustodyEntryCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ProActionTile(
      title: 'У меня на ответственности',
      fullText: true,
      subtitle:
          'Выдача материалов сотруднику, возврат на объект и списание в работу.',
      icon: Icons.assignment_ind_outlined,
      tone: ProStatusTone.warning,
      onTap: onTap,
    );
  }
}

const _currencyUnconfirmed = 'Валюта не подтверждена';

String? _valuationNote(WarehouseValuation? valuation) => switch (valuation
    ?.status) {
  null || WarehouseValuationStatus.unverified => _currencyUnconfirmed,
  WarehouseValuationStatus.incomplete => 'Оценка неполная',
  _ => null,
};

String? _formatValuationTotal(WarehouseValuation? valuation) {
  if (valuation == null ||
      valuation.status == WarehouseValuationStatus.unverified) {
    return null;
  }

  final total = valuation.totalValue;
  if (valuation.status == WarehouseValuationStatus.verified && total != null) {
    final currency = valuation.currency;
    if (currency != null) return _formatMoney(total, currency);
    if (valuation.byCurrency.isEmpty && _trimDecimal(total) == '0') return '0';
  }

  if (valuation.byCurrency.isEmpty) return null;
  return valuation.byCurrency.entries
      .map((entry) => _formatMoney(entry.value, entry.key))
      .join('\n');
}

String? _formatValuationUnitPrice(
  WarehouseValuation? valuation,
  double legacy,
) {
  if (valuation == null ||
      valuation.status == WarehouseValuationStatus.unverified) {
    return legacy.isFinite
        ? formatQuantity(legacy, maxFractionDigits: 2)
        : null;
  }

  final price = valuation.unitPrice;
  final currency = valuation.currency;
  if (valuation.status == WarehouseValuationStatus.verified &&
      price != null &&
      currency != null) {
    return _formatMoney(price, currency);
  }

  return null;
}

String _formatMoney(String amount, String currency) =>
    '${_trimDecimal(amount)} ${currency == 'RUB' ? '₽' : currency}';

String _trimDecimal(String value) {
  if (!value.contains('.')) return value;
  final trimmed = value.replaceFirst(RegExp(r'\.?0+$'), '');
  return trimmed == '-0' ? '0' : trimmed;
}

class _SummarySection extends StatelessWidget {
  const _SummarySection({required this.summary});

  final WarehouseSummaryData summary;

  @override
  Widget build(BuildContext context) {
    final total = _formatValuationTotal(summary.valuation);
    final note = _valuationNote(summary.valuation);
    return Column(
      children: [
        ProMetricGrid(
          spacing: 12,
          runSpacing: 12,
          children: [
            _SummaryCard(
              title: 'Складов',
              value: summary.warehouseCount.toString(),
              icon: Icons.warehouse_outlined,
              color: Theme.of(context).colorScheme.primary,
            ),
            _SummaryCard(
              title: 'Позиций',
              value: summary.uniqueItemsCount.toString(),
              icon: Icons.inventory_2_outlined,
              color: AppColors.secondary,
            ),
            _SummaryCard(
              title: 'Низкий остаток',
              value: summary.lowStockCount.toString(),
              icon: Icons.warning_amber_rounded,
              color: AppColors.warning,
            ),
            _SummaryCard(
              title: 'Резерв',
              value: summary.reservedItemsCount.toString(),
              icon: Icons.inventory_outlined,
              color: AppColors.success,
            ),
          ],
        ),
        const SizedBox(height: 12),
        IndustrialCard(
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  Icons.paid_outlined,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Стоимость остатков',
                      style: AppTypography.bodyMedium(context),
                    ),
                    if (total != null) ...[
                      const SizedBox(height: 4),
                      Text(total, style: AppTypography.h2(context)),
                    ],
                    if (note != null) ...[
                      const SizedBox(height: 4),
                      Text(note, style: AppTypography.caption(context)),
                    ],
                    const SizedBox(height: 4),
                    Text(
                      'Движений за 7 дней: ${summary.recentMovementsCount}',
                      style: AppTypography.caption(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _OperationalHighlights extends StatelessWidget {
  const _OperationalHighlights({required this.summary});

  final WarehouseSummaryData summary;

  @override
  Widget build(BuildContext context) {
    final hasAttention =
        summary.lowStockCount > 0 || summary.reservedItemsCount > 0;

    return ProStatusBanner(
      title: hasAttention ? 'Требует внимания' : 'Склад в норме',
      fullText: true,
      description:
          hasAttention
              ? 'Низкий остаток: ${summary.lowStockCount}. В резерве: ${summary.reservedItemsCount}.'
              : 'Критических складских сигналов нет.',
      tone: hasAttention ? ProStatusTone.warning : ProStatusTone.success,
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.title,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String title;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ProMetricTile(label: title, value: value, icon: icon, color: color);
  }
}

class _WarehouseCard extends StatelessWidget {
  const _WarehouseCard({
    required this.warehouse,
    required this.onOpenBalances,
    required this.onOpenReceipt,
    required this.onOpenTasks,
  });

  final WarehouseCardModel warehouse;
  final VoidCallback onOpenBalances;
  final VoidCallback? onOpenReceipt;
  final VoidCallback onOpenTasks;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return IndustrialCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (warehouse.isMain ||
              _warehouseTypeLabel(warehouse.warehouseType) != null)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (warehouse.isMain)
                  _WarehouseChip(
                    label: 'Основной',
                    backgroundColor: theme.colorScheme.primary.withValues(
                      alpha: 0.12,
                    ),
                    foregroundColor: theme.colorScheme.primary,
                  ),
                if (_warehouseTypeLabel(warehouse.warehouseType) != null)
                  _WarehouseChip(
                    label: _warehouseTypeLabel(warehouse.warehouseType)!,
                    backgroundColor: theme.colorScheme.secondaryContainer
                        .withValues(alpha: 0.6),
                    foregroundColor: theme.colorScheme.onSecondaryContainer,
                  ),
              ],
            ),
          const SizedBox(height: 8),
          Text(warehouse.name, style: AppTypography.h2(context)),
          if (warehouse.address?.trim().isNotEmpty == true) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.place_outlined,
                  size: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    warehouse.address!,
                    style: AppTypography.bodyMedium(
                      context,
                    ).copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _MetricItem(
                  label: 'Позиций',
                  value: warehouse.uniqueItemsCount.toString(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _MetricItem(
                  label: 'Стоимость остатков',
                  value: _formatValuationTotal(warehouse.valuation),
                  note: _valuationNote(warehouse.valuation),
                  alignEnd: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (context, constraints) {
              final balancesButton = OutlinedButton.icon(
                onPressed: onOpenBalances,
                icon: const Icon(Icons.photo_library_outlined),
                label: const Text('Остатки'),
              );
              final receiptButton =
                  onOpenReceipt == null
                      ? null
                      : FilledButton.icon(
                        onPressed: onOpenReceipt,
                        icon: const Icon(Icons.camera_alt_outlined),
                        label: const Text('Приход'),
                      );

              if (constraints.maxWidth < 320 ||
                  MediaQuery.textScalerOf(context).scale(14) > 16.1) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    balancesButton,
                    if (receiptButton != null) ...[
                      const SizedBox(height: 8),
                      receiptButton,
                    ],
                  ],
                );
              }

              if (receiptButton == null) {
                return balancesButton;
              }

              return Row(
                children: [
                  Expanded(child: balancesButton),
                  const SizedBox(width: 12),
                  Expanded(child: receiptButton),
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: onOpenTasks,
              icon: const Icon(Icons.task_alt_outlined),
              label: const Text('Задачи склада'),
            ),
          ),
        ],
      ),
    );
  }

  String? _warehouseTypeLabel(String? warehouseType) {
    return switch (warehouseType?.trim()) {
      'central' => 'Центральный',
      'project' => 'Объектный',
      'external' => 'Внешний',
      null || '' => null,
      _ =>
        throw ArgumentError.value(
          warehouseType,
          'warehouseType',
          'Unknown warehouse type',
        ),
    };
  }
}

class _MovementCard extends StatelessWidget {
  const _MovementCard({required this.movement, required this.onOpenGallery});

  final WarehouseMovementModel movement;
  final VoidCallback onOpenGallery;

  @override
  Widget build(BuildContext context) {
    final valuation = movement.valuation;
    final unitPrice = _formatValuationUnitPrice(valuation, movement.price);
    final showUnconfirmedPrice =
        unitPrice != null &&
        (valuation == null ||
            valuation.status == WarehouseValuationStatus.unverified);
    final accentColor = switch (movement.movementType) {
      'receipt' => AppColors.success,
      'write_off' => AppColors.warning,
      'transfer_in' || 'transfer_out' => AppColors.secondary,
      'adjustment' => Colors.blueGrey,
      'return' => Colors.teal,
      'reserved_issue' => AppColors.warning,
      _ => Theme.of(context).colorScheme.primary,
    };

    return IndustrialCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  movement.movementTypeLabel,
                  style: AppTypography.caption(
                    context,
                  ).copyWith(color: accentColor, fontWeight: FontWeight.w800),
                ),
              ),
              const Spacer(),
              if (movement.movementDate != null)
                Text(
                  _formatDate(movement.movementDate!),
                  style: AppTypography.caption(context),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            movement.materialName ?? 'Материал не указан',
            style: AppTypography.bodyLarge(
              context,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _MetricItem(
                  label: 'Количество',
                  value:
                      '${_formatQuantity(movement.quantity)} ${movement.measurementUnit ?? ''}'
                          .trim(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _MetricItem(
                  label: showUnconfirmedPrice ? 'Цена за единицу' : 'Сумма',
                  value:
                      showUnconfirmedPrice
                          ? unitPrice
                          : _formatValuationTotal(valuation),
                  note: _valuationNote(valuation),
                  alignEnd: true,
                ),
              ),
            ],
          ),
          if (!showUnconfirmedPrice && unitPrice != null) ...[
            const SizedBox(height: 8),
            _MetricItem(label: 'Цена за единицу', value: unitPrice),
          ],
          if (movement.warehouseName?.isNotEmpty == true ||
              movement.projectName?.isNotEmpty == true ||
              movement.documentNumber?.isNotEmpty == true) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (movement.warehouseName?.isNotEmpty == true)
                  _InfoPill(
                    icon: Icons.warehouse_outlined,
                    text: movement.warehouseName!,
                  ),
                if (movement.projectName?.isNotEmpty == true)
                  _InfoPill(
                    icon: Icons.apartment_outlined,
                    text: movement.projectName!,
                  ),
                if (movement.documentNumber?.isNotEmpty == true)
                  _InfoPill(
                    icon: Icons.description_outlined,
                    text: movement.documentNumber!,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          _PhotoPreviewStrip(
            photos: movement.photoGallery,
            emptyText: 'Фото не добавлены',
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: onOpenGallery,
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(
              movement.photoGallery.isEmpty
                  ? 'Открыть галерею'
                  : 'Галерея (${movement.photoGallery.length})',
            ),
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime date) {
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$day.$month.${date.year}';
  }

  String _formatQuantity(double value) {
    return formatQuantity(value, maxFractionDigits: 3);
  }
}

class _WarehouseWriteOffDialog extends StatefulWidget {
  const _WarehouseWriteOffDialog({
    required this.balance,
    required this.onSubmit,
  });

  final WarehouseBalanceModel balance;
  final Future<void> Function(_WarehouseWriteOffValues values) onSubmit;

  @override
  State<_WarehouseWriteOffDialog> createState() =>
      _WarehouseWriteOffDialogState();
}

class _WarehouseWriteOffDialogState extends State<_WarehouseWriteOffDialog> {
  final _quantity = TextEditingController();
  final _document = TextEditingController();
  final _reason = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  var _operationCategory = WarehouseWriteOffCategory.loss;
  var _isSubmitting = false;
  String? _errorMessage;

  Future<void> _submit() async {
    if (_isSubmitting || !_formKey.currentState!.validate()) {
      return;
    }

    final values = _WarehouseWriteOffValues(
      quantity: double.parse(_quantity.text.replaceAll(',', '.')),
      document: _document.text.trim(),
      reason: _reason.text.trim(),
      operationCategory: _operationCategory,
    );
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      await widget.onSubmit(values);
      if (mounted) {
        Navigator.pop(context, const _WarehouseWriteOffResult.completed());
      }
    } on SyncQueuedException catch (error) {
      if (mounted) {
        Navigator.pop(context, _WarehouseWriteOffResult.queued(error.message));
      }
    } catch (error) {
      if (mounted) {
        setState(() => _errorMessage = UserMessage.fromError(error));
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  void _clearError() {
    if (_errorMessage != null) {
      setState(() => _errorMessage = null);
    }
  }

  @override
  void dispose() {
    _quantity.dispose();
    _document.dispose();
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final balance = widget.balance;
    return PopScope(
      canPop: !_isSubmitting,
      child: AlertDialog(
        scrollable: true,
        title: Text('Списание · ${balance.materialName}'),
        content: AbsorbPointer(
          absorbing: _isSubmitting,
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Доступно: ${balance.availableQuantity} ${balance.measurementUnit ?? ''}',
                ),
                DropdownButtonFormField<WarehouseWriteOffCategory>(
                  initialValue: _operationCategory,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Категория списания',
                  ),
                  items: const [
                    DropdownMenuItem(
                      value: WarehouseWriteOffCategory.loss,
                      child: Text('Потеря'),
                    ),
                    DropdownMenuItem(
                      value: WarehouseWriteOffCategory.damage,
                      child: Text('Повреждение'),
                    ),
                    DropdownMenuItem(
                      value: WarehouseWriteOffCategory.disposal,
                      child: Text('Утилизация'),
                    ),
                    DropdownMenuItem(
                      value: WarehouseWriteOffCategory.inventoryAdjustment,
                      child: Text('Инвентаризационная корректировка'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _operationCategory = value);
                    }
                  },
                ),
                TextFormField(
                  controller: _quantity,
                  onChanged: (_) => _clearError(),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(labelText: 'Количество'),
                  validator: (value) {
                    final amount = double.tryParse(
                      (value ?? '').replaceAll(',', '.'),
                    );
                    if (amount == null || amount <= 0) {
                      return 'Укажите количество больше нуля';
                    }
                    if (amount > balance.availableQuantity) {
                      return 'Количество превышает остаток';
                    }
                    return null;
                  },
                ),
                TextFormField(
                  controller: _document,
                  onChanged: (_) => _clearError(),
                  decoration: const InputDecoration(
                    labelText: 'Номер документа (необязательно)',
                  ),
                  maxLength: 100,
                ),
                TextFormField(
                  controller: _reason,
                  onChanged: (_) => _clearError(),
                  decoration: const InputDecoration(labelText: 'Основание'),
                  maxLines: 2,
                  maxLength: 255,
                  validator:
                      (value) =>
                          value == null || value.trim().isEmpty
                              ? 'Укажите основание списания'
                              : null,
                ),
                if (_errorMessage != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _errorMessage!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actionsOverflowDirection: VerticalDirection.down,
        actionsOverflowAlignment: OverflowBarAlignment.end,
        actions: [
          TextButton(
            onPressed: _isSubmitting ? null : () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const ValueKey('warehouse-write-off-submit'),
            onPressed: _isSubmitting ? null : _submit,
            child:
                _isSubmitting
                    ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : const Text('Списать'),
          ),
        ],
      ),
    );
  }
}

class _WarehouseWriteOffValues {
  const _WarehouseWriteOffValues({
    required this.quantity,
    required this.document,
    required this.reason,
    required this.operationCategory,
  });

  final double quantity;
  final String document;
  final String reason;
  final WarehouseWriteOffCategory operationCategory;
}

class _WarehouseWriteOffResult {
  const _WarehouseWriteOffResult.completed() : queuedMessage = null;

  const _WarehouseWriteOffResult.queued(this.queuedMessage);

  final String? queuedMessage;
}

class _WarehouseBalancesSheet extends ConsumerStatefulWidget {
  const _WarehouseBalancesSheet({
    required this.warehouse,
    required this.photoOwnerScope,
    required this.canReceiveMaterials,
    required this.onReceiptRequested,
  });

  final WarehouseCardModel warehouse;
  final String? photoOwnerScope;
  final bool canReceiveMaterials;
  final Future<void> Function() onReceiptRequested;

  @override
  ConsumerState<_WarehouseBalancesSheet> createState() =>
      _WarehouseBalancesSheetState();
}

class _WarehouseBalancesSheetState
    extends ConsumerState<_WarehouseBalancesSheet> {
  late Future<List<WarehouseBalanceModel>> _balancesFuture;
  final _searchController = TextEditingController();
  Timer? _searchDebounce;
  var _searchQuery = '';
  var _isWritingOff = false;

  @override
  void initState() {
    super.initState();
    _balancesFuture = _loadBalances();
  }

  Future<List<WarehouseBalanceModel>> _loadBalances() {
    return ref
        .read(warehouseRepositoryProvider)
        .fetchBalances(widget.warehouse.id, search: _searchQuery);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _searchBalances(String value) {
    _searchDebounce?.cancel();
    setState(() => _searchQuery = value.trim());
    if (_searchQuery.isEmpty) {
      _refreshBalances();
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        _refreshBalances();
      }
    });
  }

  Future<void> _refreshBalances() async {
    setState(() {
      _balancesFuture = _loadBalances();
    });
  }

  Future<void> _writeOff(WarehouseBalanceModel balance) async {
    if (_isWritingOff || !mounted) {
      return;
    }

    setState(() => _isWritingOff = true);
    try {
      final result = await showDialog<_WarehouseWriteOffResult>(
        context: context,
        barrierDismissible: true,
        builder:
            (_) => _WarehouseWriteOffDialog(
              balance: balance,
              onSubmit: (values) {
                return ref
                    .read(warehouseRepositoryProvider)
                    .writeOff(
                      warehouseId: balance.warehouseId,
                      materialId: balance.materialId,
                      quantity: values.quantity,
                      documentNumber: values.document,
                      reason: values.reason,
                      operationCategory: values.operationCategory,
                    );
              },
            ),
      );
      if (!mounted || result == null) {
        return;
      }

      final queuedMessage = result.queuedMessage;
      if (queuedMessage == null) {
        await _refreshBalances();
        if (!mounted) {
          return;
        }
        await ref.read(warehouseProvider.notifier).load();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(queuedMessage ?? 'Списание проведено.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isWritingOff = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final permissions = ref.watch(permissionServiceProvider);
    final canWriteOff =
        permissions.canAccessModule(AppModule.basicWarehouse) &&
        permissions.hasAnyPermission(const [
          'warehouse.write_offs',
          'warehouse.manage_stock',
        ]);
    return FractionallySizedBox(
      heightFactor: 0.92,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _BottomSheetHandle(title: widget.warehouse.name),
            const SizedBox(height: 8),
            Text(
              'Остатки, фото позиций и быстрый переход к приходу.',
              style: AppTypography.bodyMedium(
                context,
              ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isWritingOff ? null : _refreshBalances,
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('Обновить'),
                  ),
                ),
                if (widget.canReceiveMaterials) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed:
                          _isWritingOff ? null : widget.onReceiptRequested,
                      icon: const Icon(Icons.add_a_photo_outlined),
                      label: const Text('Приход'),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _searchController,
              onChanged: _searchBalances,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) {
                _searchDebounce?.cancel();
                _refreshBalances();
              },
              decoration: InputDecoration(
                labelText: 'Поиск остатков',
                hintText: 'Название или код материала',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon:
                    _searchController.text.isEmpty
                        ? null
                        : IconButton(
                          tooltip: 'Очистить поиск',
                          icon: const Icon(Icons.clear_rounded),
                          onPressed: () {
                            _searchController.clear();
                            _searchBalances('');
                          },
                        ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: FutureBuilder<List<WarehouseBalanceModel>>(
                future: _balancesFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const AppLoadingState(
                      message: 'Загружаем остатки',
                      compact: true,
                    );
                  }

                  if (snapshot.hasError) {
                    return AppErrorState(
                      title: 'Не удалось загрузить остатки',
                      description: UserMessage.fromError(snapshot.error!),
                      onRetry: _refreshBalances,
                    );
                  }

                  final balances = snapshot.data;
                  if (balances == null) {
                    return AppErrorState(
                      title: 'Не удалось загрузить остатки',
                      description: 'Сервер вернул неполные данные по остаткам.',
                      onRetry: _refreshBalances,
                    );
                  }

                  if (balances.isEmpty) {
                    return AppEmptyState(
                      icon: Icons.inventory_2_outlined,
                      title:
                          _searchQuery.isEmpty
                              ? 'На складе пока нет остатков'
                              : 'Ничего не найдено',
                      description:
                          _searchQuery.isEmpty
                              ? 'После первого прихода позиции появятся здесь.'
                              : 'Попробуйте другое название или код материала.',
                    );
                  }

                  return ListView.separated(
                    itemCount: balances.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final balance = balances[index];

                      return _BalanceCard(
                        balance: balance,
                        onWriteOff:
                            canWriteOff && !_isWritingOff
                                ? () => _writeOff(balance)
                                : null,
                        showWriteOff: canWriteOff,
                        onOpenGallery: () async {
                          final ownerScope = widget.photoOwnerScope;
                          if (ownerScope == null ||
                              attachmentScopeForAuth(ref.read(authProvider)) !=
                                  ownerScope ||
                              ref.read(authOrganizationSwitchCountProvider) !=
                                  0) {
                            return;
                          }
                          await showModalBottomSheet<void>(
                            context: context,
                            isScrollControlled: true,
                            useSafeArea: true,
                            builder:
                                (_) => _WarehousePhotoGallerySheet(
                                  ownerScope: ownerScope,
                                  title: balance.materialName,
                                  subtitle: balance.warehouseName,
                                  initialPhotos: balance.effectivePhotoGallery,
                                  onUpload: (paths) {
                                    return ref
                                        .read(warehouseRepositoryProvider)
                                        .uploadBalancePhotos(
                                          balance.warehouseId,
                                          balance.materialId,
                                          paths,
                                        );
                                  },
                                  onDelete: (fileId) {
                                    return ref
                                        .read(warehouseRepositoryProvider)
                                        .deleteBalancePhoto(
                                          balance.warehouseId,
                                          balance.materialId,
                                          fileId,
                                        );
                                  },
                                ),
                          );

                          if (mounted &&
                              attachmentScopeForAuth(ref.read(authProvider)) ==
                                  ownerScope) {
                            await _refreshBalances();
                          }
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BalanceCard extends StatelessWidget {
  const _BalanceCard({
    required this.balance,
    required this.onOpenGallery,
    required this.onWriteOff,
    required this.showWriteOff,
  });

  final WarehouseBalanceModel balance;
  final VoidCallback onOpenGallery;
  final VoidCallback? onWriteOff;
  final bool showWriteOff;

  @override
  Widget build(BuildContext context) {
    return IndustrialCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  balance.materialName,
                  style: AppTypography.bodyLarge(
                    context,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              if (balance.isLowStock)
                _WarehouseChip(
                  label: 'Низкий остаток',
                  backgroundColor: AppColors.warning.withValues(alpha: 0.12),
                  foregroundColor: AppColors.warning,
                ),
            ],
          ),
          if ((balance.materialCode ?? '').isNotEmpty ||
              (balance.locationCode ?? '').isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if ((balance.materialCode ?? '').isNotEmpty)
                  _InfoPill(
                    icon: Icons.qr_code_2_rounded,
                    text: balance.materialCode!,
                  ),
                if ((balance.locationCode ?? '').isNotEmpty)
                  _InfoPill(
                    icon: Icons.place_outlined,
                    text: balance.locationCode!,
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _MetricItem(
                  label: 'Доступно',
                  value:
                      '${_formatQuantity(balance.availableQuantity)} ${balance.measurementUnit ?? ''}'
                          .trim(),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _MetricItem(
                  label: 'В резерве',
                  value: _formatQuantity(balance.reservedQuantity),
                  alignEnd: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _MetricItem(
                  label: 'Средняя цена',
                  value:
                      _formatValuationUnitPrice(
                        balance.valuation,
                        balance.averagePrice,
                      ) ??
                      '—',
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _MetricItem(
                  label: 'Сумма',
                  value: _formatValuationTotal(balance.valuation),
                  note: _valuationNote(balance.valuation),
                  alignEnd: true,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _PhotoPreviewStrip(
            photos: balance.effectivePhotoGallery,
            emptyText: 'Нет фотографий позиции',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onOpenGallery,
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(
                  balance.effectivePhotoGallery.isEmpty
                      ? 'Галерея'
                      : 'Галерея (${balance.effectivePhotoGallery.length})',
                ),
              ),
              if (showWriteOff)
                OutlinedButton.icon(
                  key: const ValueKey('warehouse-balance-write-off'),
                  onPressed: balance.availableQuantity > 0 ? onWriteOff : null,
                  icon: const Icon(Icons.remove_circle_outline_rounded),
                  label: const Text('Списать'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _formatQuantity(double value) {
    return formatQuantity(value, maxFractionDigits: 3);
  }
}

class _WarehousePhotoGallerySheet extends ConsumerStatefulWidget {
  const _WarehousePhotoGallerySheet({
    required this.ownerScope,
    required this.title,
    required this.subtitle,
    required this.initialPhotos,
    required this.onUpload,
    required this.onDelete,
  });

  final String ownerScope;
  final String title;
  final String subtitle;
  final List<WarehousePhotoModel> initialPhotos;
  final Future<List<WarehousePhotoModel>> Function(List<String> photoPaths)
  onUpload;
  final Future<void> Function(int fileId) onDelete;

  @override
  ConsumerState<_WarehousePhotoGallerySheet> createState() =>
      _WarehousePhotoGallerySheetState();
}

class _WarehousePhotoGallerySheetState
    extends ConsumerState<_WarehousePhotoGallerySheet> {
  static const int _maxPhotos = 4;

  late List<WarehousePhotoModel> _photos;
  final _deletedPhotoIds = <int>{};
  bool _ownerChanged = false;
  bool _isUploading = false;
  bool _isDeleting = false;

  @override
  void initState() {
    super.initState();
    final ownerScope = widget.ownerScope;
    _ownerChanged =
        attachmentScopeForAuth(ref.read(authProvider)) != ownerScope;
    _photos = _ownerChanged ? [] : List.of(widget.initialPhotos);
    ref.listenManual(authProvider.select(attachmentScopeForAuth), (_, next) {
      if (next != ownerScope) {
        setState(() {
          _ownerChanged = true;
          _photos = [];
        });
      }
    });
  }

  bool get _hasGalleryContext {
    if (!mounted || _ownerChanged) return false;
    return attachmentScopeForAuth(ref.read(authProvider)) ==
            widget.ownerScope &&
        ref.read(authOrganizationSwitchCountProvider) == 0;
  }

  @override
  Widget build(BuildContext context) {
    if (_ownerChanged) return const SizedBox.shrink();
    return FractionallySizedBox(
      heightFactor: 0.92,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _BottomSheetHandle(title: widget.title),
            const SizedBox(height: 8),
            Text(
              widget.subtitle,
              style: AppTypography.bodyMedium(
                context,
              ).copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        _isUploading || _photos.length >= _maxPhotos
                            ? null
                            : _uploadFromCamera,
                    icon: const Icon(Icons.camera_alt_outlined),
                    label: const Text('Камера'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed:
                        _isUploading || _photos.length >= _maxPhotos
                            ? null
                            : _uploadFromGallery,
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Галерея'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'Фотографий: ${_photos.length} из $_maxPhotos',
              style: AppTypography.caption(context),
            ),
            const SizedBox(height: 12),
            Expanded(
              child:
                  _photos.isEmpty
                      ? const AppEmptyState(
                        icon: Icons.image_not_supported_outlined,
                        title: 'Фотографий пока нет',
                        description:
                            'Сделай снимок камерой или добавь изображения из галереи.',
                      )
                      : GridView.builder(
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 2,
                              mainAxisSpacing: 12,
                              crossAxisSpacing: 12,
                              childAspectRatio: 0.92,
                            ),
                        itemCount: _photos.length,
                        itemBuilder: (context, index) {
                          final photo = _photos[index];

                          return GestureDetector(
                            onTap: () => _openViewer(index),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(18),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  Image.network(
                                    photo.url,
                                    fit: BoxFit.cover,
                                    errorBuilder:
                                        (_, __, ___) => Container(
                                          color:
                                              Theme.of(context)
                                                  .colorScheme
                                                  .surfaceContainerHighest,
                                          alignment: Alignment.center,
                                          child: const Icon(
                                            Icons.broken_image_outlined,
                                          ),
                                        ),
                                  ),
                                  Positioned(
                                    right: 8,
                                    top: 8,
                                    child: Material(
                                      color: Colors.black54,
                                      borderRadius: BorderRadius.circular(999),
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                        onTap:
                                            _isDeleting
                                                ? null
                                                : () => _deletePhoto(photo.id),
                                        child: const Padding(
                                          padding: EdgeInsets.all(8),
                                          child: Icon(
                                            Icons.delete_outline,
                                            color: Colors.white,
                                            size: 18,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _uploadFromCamera() async {
    final remain = _maxPhotos - _photos.length;
    if (remain <= 0) {
      _showMessage('Можно прикрепить не больше 4 фотографий.');
      return;
    }
    final path = await ref.read(warehouseMediaPickerProvider).pickFromCamera();
    if (path != null) {
      await _uploadPhotos([path]);
    }
  }

  Future<void> _uploadFromGallery() async {
    final remain = _maxPhotos - _photos.length;
    if (remain <= 0) {
      _showMessage('Можно прикрепить не больше 4 фотографий.');
      return;
    }
    final paths = await ref
        .read(warehouseMediaPickerProvider)
        .pickFromGallery(limit: remain);
    if (paths.isNotEmpty) {
      await _uploadPhotos(paths.take(remain).toList());
    }
  }

  Future<void> _uploadPhotos(List<String> paths) async {
    if (!_hasGalleryContext || _isUploading) return;
    setState(() {
      _isUploading = true;
    });

    try {
      final uploaded = await widget.onUpload(paths);
      if (_hasGalleryContext) {
        setState(() {
          _photos =
              {
                for (final photo in _photos) photo.id: photo,
                for (final photo in uploaded)
                  if (!_deletedPhotoIds.contains(photo.id)) photo.id: photo,
              }.values.toList();
        });
      }
    } on SyncQueuedException catch (error) {
      if (mounted &&
          _hasGalleryContext &&
          ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.message)));
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (mounted && _hasGalleryContext) {
        AppErrorNotice.show(context, error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
        });
      }
    }
  }

  Future<void> _deletePhoto(int fileId) async {
    if (!_hasGalleryContext || _isDeleting) return;
    setState(() {
      _isDeleting = true;
    });

    try {
      await widget.onDelete(fileId);
      if (_hasGalleryContext) {
        setState(() {
          _deletedPhotoIds.add(fileId);
          _photos = _photos.where((photo) => photo.id != fileId).toList();
        });
      }
    } catch (error) {
      if (mounted && _hasGalleryContext) {
        AppErrorNotice.show(context, error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDeleting = false;
        });
      }
    }
  }

  Future<void> _openViewer(int initialIndex) async {
    if (!_hasGalleryContext || _isDeleting) return;
    final ownerScope = widget.ownerScope;
    final title = widget.title;
    final photos = _photos;
    await showDialog<void>(
      context: context,
      builder:
          (context) => Consumer(
            builder: (context, ref, _) {
              if (ref.watch(authProvider.select(attachmentScopeForAuth)) !=
                      ownerScope ||
                  _ownerChanged) {
                return const SizedBox.shrink();
              }
              return Dialog.fullscreen(
                child: Scaffold(
                  appBar: AppBar(title: Text(title)),
                  body: PageView.builder(
                    controller: PageController(initialPage: initialIndex),
                    itemCount: photos.length,
                    itemBuilder: (context, index) {
                      final photo = photos[index];
                      return InteractiveViewer(
                        child: Center(
                          child: Image.network(
                            photo.url,
                            fit: BoxFit.contain,
                            errorBuilder:
                                (_, __, ___) => const Icon(
                                  Icons.broken_image_outlined,
                                  size: 64,
                                ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          ),
    );
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}

class _PhotoPreviewStrip extends StatelessWidget {
  const _PhotoPreviewStrip({required this.photos, required this.emptyText});

  final List<WarehousePhotoModel> photos;
  final String emptyText;

  @override
  Widget build(BuildContext context) {
    if (photos.isEmpty) {
      return Text(emptyText, style: AppTypography.caption(context));
    }

    return SizedBox(
      height: 72,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: photos.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final photo = photos[index];
          return ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: AspectRatio(
              aspectRatio: 1,
              child: Image.network(
                photo.url,
                fit: BoxFit.cover,
                errorBuilder:
                    (_, __, ___) => Container(
                      color:
                          Theme.of(context).colorScheme.surfaceContainerHighest,
                      alignment: Alignment.center,
                      child: const Icon(Icons.image_not_supported_outlined),
                    ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MetricItem extends StatelessWidget {
  const _MetricItem({
    required this.label,
    required this.value,
    this.note,
    this.alignEnd = false,
  });

  final String label;
  final String? value;
  final String? note;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment:
          alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        Text(
          label,
          textAlign: alignEnd ? TextAlign.end : TextAlign.start,
          style: AppTypography.caption(context),
        ),
        if (value case final amount?) ...[
          const SizedBox(height: 4),
          Text(
            amount,
            textAlign: alignEnd ? TextAlign.end : TextAlign.start,
            style: AppTypography.bodyLarge(
              context,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
        ],
        if (note case final message?) ...[
          const SizedBox(height: 4),
          Text(
            message,
            textAlign: alignEnd ? TextAlign.end : TextAlign.start,
            style: AppTypography.caption(context),
          ),
        ],
      ],
    );
  }
}

class _WarehouseChip extends StatelessWidget {
  const _WarehouseChip({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: AppTypography.caption(
          context,
        ).copyWith(color: foregroundColor, fontWeight: FontWeight.w700),
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(text, style: AppTypography.caption(context)),
        ],
      ),
    );
  }
}

class _BottomSheetHandle extends StatelessWidget {
  const _BottomSheetHandle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Center(
          child: Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.outlineVariant,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: Text(title, style: AppTypography.h2(context)),
        ),
      ],
    );
  }
}
