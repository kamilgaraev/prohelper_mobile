class SiteRequestMaterialProgress {
  const SiteRequestMaterialProgress({
    required this.quantitiesConfirmed,
    required this.isComplete,
    required this.scheduleRisk,
    this.unit,
    this.requestedQuantity,
    this.warehouseAcceptedQuantity,
    this.warehouseRejectedQuantity,
    this.siteReceivedQuantity,
    this.siteAcceptedQuantity,
    this.remainingQuantity,
    this.remainingDeliveryDate,
    this.responsibleName,
  });

  final bool quantitiesConfirmed;
  final bool isComplete;
  final String scheduleRisk;
  final String? unit;
  final double? requestedQuantity;
  final double? warehouseAcceptedQuantity;
  final double? warehouseRejectedQuantity;
  final double? siteReceivedQuantity;
  final double? siteAcceptedQuantity;
  final double? remainingQuantity;
  final String? remainingDeliveryDate;
  final String? responsibleName;

  factory SiteRequestMaterialProgress.fromJson(Map<String, dynamic> json) {
    double? quantity(String key) {
      final value = double.tryParse(json[key]?.toString() ?? '');
      return value != null && value.isFinite && value >= 0 ? value : null;
    }

    final confirmed =
        json['quantities_confirmed'] == true &&
        (json['unit']?.toString().trim().isNotEmpty ?? false) &&
        quantity('requested_quantity') != null &&
        quantity('site_accepted_quantity') != null &&
        quantity('remaining_quantity') != null;
    final owner = json['responsible_user'];
    final date = json['remaining_delivery_date']?.toString();
    final parsedDate = date == null ? null : DateTime.tryParse(date);
    return SiteRequestMaterialProgress(
      quantitiesConfirmed: confirmed,
      isComplete: confirmed && json['is_complete'] == true,
      scheduleRisk: json['schedule_risk']?.toString() ?? 'unknown',
      unit: json['unit']?.toString(),
      requestedQuantity: quantity('requested_quantity'),
      warehouseAcceptedQuantity: quantity('warehouse_accepted_quantity'),
      warehouseRejectedQuantity: quantity('warehouse_rejected_quantity'),
      siteReceivedQuantity: quantity('site_received_quantity'),
      siteAcceptedQuantity: quantity('site_accepted_quantity'),
      remainingQuantity: quantity('remaining_quantity'),
      remainingDeliveryDate:
          confirmed &&
                  parsedDate != null &&
                  parsedDate.toIso8601String().substring(0, 10) == date
              ? date
              : null,
      responsibleName: owner is Map ? owner['name']?.toString() : null,
    );
  }
}
