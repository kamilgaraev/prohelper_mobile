import 'dart:math';

sealed class MachineryAction {
  MachineryAction(this.assetId, {String? idempotencyKey})
    : idempotencyKey =
          idempotencyKey == null || idempotencyKey.trim().isEmpty
              ? newIdempotencyKey(assetId)
              : idempotencyKey;

  final int assetId;
  final String idempotencyKey;

  int? get projectId => null;
  String get operationType;
  String get method => 'POST';
  String get endpoint;
  Map<String, dynamic> get payload;

  static String newIdempotencyKey(int assetId) {
    final now = DateTime.now().microsecondsSinceEpoch;
    final entropy = Random.secure().nextInt(0x7fffffff);
    return 'machinery-$assetId-$now-$entropy';
  }
}

final class StartShiftAction extends MachineryAction {
  StartShiftAction(
    super.assetId, {
    required this.assignmentId,
    required this.projectId,
    required this.meterStart,
    required this.preShiftInspection,
    this.plannedHours,
    super.idempotencyKey,
  });

  final int assignmentId;
  @override
  final int projectId;
  final double meterStart;
  final Map<String, dynamic> preShiftInspection;
  final double? plannedHours;

  @override
  String get operationType => 'start_shift';

  @override
  String get endpoint => '/machinery-operations/shift-reports';

  @override
  Map<String, dynamic> get payload => {
    'asset_id': assetId,
    'project_id': projectId,
    'assignment_id': assignmentId,
    'report_date': DateTime.now().toIso8601String().split('T').first,
    if (plannedHours != null) 'planned_hours': plannedHours,
    'actual_hours': 0,
    'fuel_consumed': 0,
    'meter_start': meterStart,
    'pre_shift_inspection': preShiftInspection,
  };
}

final class FinishShiftAction extends MachineryAction {
  FinishShiftAction(
    super.assetId, {
    required this.shiftId,
    required this.actualHours,
    required this.fuelConsumed,
    required this.meterEnd,
    required this.postShiftInspection,
    this.projectId,
    this.workDescription,
    super.idempotencyKey,
  });

  final int shiftId;
  @override
  final int? projectId;
  final double actualHours;
  final double fuelConsumed;
  final double meterEnd;
  final Map<String, dynamic> postShiftInspection;
  final String? workDescription;

  @override
  String get operationType => 'finish_shift';

  @override
  String get endpoint => '/machinery-operations/shift-reports/$shiftId/finish';

  @override
  Map<String, dynamic> get payload => {
    'actual_hours': actualHours,
    'fuel_consumed': fuelConsumed,
    'meter_end': meterEnd,
    'post_shift_inspection': postShiftInspection,
    if (workDescription?.trim().isNotEmpty ?? false)
      'work_description': workDescription!.trim(),
  };
}

final class SubmitShiftAction extends MachineryAction {
  SubmitShiftAction(
    super.assetId, {
    required this.shiftId,
    this.projectId,
    super.idempotencyKey,
  });

  final int shiftId;
  @override
  final int? projectId;

  @override
  String get operationType => 'submit_shift';

  @override
  String get endpoint => '/machinery-operations/shift-reports/$shiftId/submit';

  @override
  Map<String, dynamic> get payload => const {};
}

final class RecordDowntimeAction extends MachineryAction {
  RecordDowntimeAction(
    super.assetId, {
    required this.projectId,
    required this.shiftId,
    required this.reasonCode,
    required this.startedAt,
    required this.durationMinutes,
    this.comment,
    super.idempotencyKey,
  });

  @override
  final int projectId;
  final int shiftId;
  final String reasonCode;
  final DateTime startedAt;
  final int durationMinutes;
  final String? comment;

  @override
  String get operationType => 'record_downtime';

  @override
  String get endpoint => '/machinery-operations/downtimes';

  @override
  Map<String, dynamic> get payload => {
    'asset_id': assetId,
    'project_id': projectId,
    'shift_report_id': shiftId,
    'reason': reasonCode,
    'started_at': startedAt.toUtc().toIso8601String(),
    'duration_minutes': durationMinutes,
    if (comment?.trim().isNotEmpty ?? false) 'comment': comment!.trim(),
  };
}

final class RecordFuelAction extends MachineryAction {
  RecordFuelAction(
    super.assetId, {
    required this.projectId,
    required this.shiftId,
    required this.warehouseId,
    required this.materialId,
    required this.fuelType,
    required this.quantity,
    required this.unit,
    required this.issuedAt,
    this.comment,
    super.idempotencyKey,
  });

  @override
  final int projectId;
  final int shiftId;
  final int warehouseId;
  final int materialId;
  final String fuelType;
  final double quantity;
  final String unit;
  final DateTime issuedAt;
  final String? comment;

  @override
  String get operationType => 'record_fuel';

  @override
  String get endpoint => '/machinery-operations/fuel-issues';

  @override
  Map<String, dynamic> get payload => {
    'asset_id': assetId,
    'project_id': projectId,
    'shift_report_id': shiftId,
    'warehouse_id': warehouseId,
    'material_id': materialId,
    'fuel_type': fuelType.trim(),
    'quantity': quantity,
    'unit': unit.trim(),
    'issued_at': issuedAt.toUtc().toIso8601String(),
    if (comment?.trim().isNotEmpty ?? false) 'comment': comment!.trim(),
  };
}

final class CompleteMaintenanceAction extends MachineryAction {
  CompleteMaintenanceAction(
    super.assetId, {
    required this.orderId,
    this.projectId,
    this.completionComment,
    super.idempotencyKey,
  });

  final int orderId;
  @override
  final int? projectId;
  final String? completionComment;

  @override
  String get operationType => 'complete_maintenance';

  @override
  String get endpoint =>
      '/machinery-operations/maintenance-orders/$orderId/complete';

  @override
  Map<String, dynamic> get payload => {
    if (completionComment?.trim().isNotEmpty ?? false)
      'completion_comment': completionComment!.trim(),
  };
}

final class IssueAssetAction extends MachineryAction {
  IssueAssetAction(
    super.assetId, {
    required this.recipientUserId,
    required this.expectedReturnAt,
    super.idempotencyKey,
  });

  final int recipientUserId;
  final DateTime expectedReturnAt;

  @override
  String get operationType => 'issue_asset';

  @override
  String get endpoint => '/warehouse/custody/issue';

  @override
  Map<String, dynamic> get payload => {
    'organization_asset_id': assetId,
    'responsible_user_id': recipientUserId,
    'expected_return_at': expectedReturnAt.toUtc().toIso8601String(),
  };
}
