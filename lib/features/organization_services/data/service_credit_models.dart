class ServiceCreditsPage<T> {
  const ServiceCreditsPage({required this.items, this.nextPage, this.total});

  final List<T> items;
  final int? nextPage;
  final int? total;

  bool get hasNextPage => nextPage != null;
}

class ServiceCreditsBalance {
  const ServiceCreditsBalance({
    required this.organizationName,
    required this.unit,
    required this.base,
    required this.purchased,
    required this.reserved,
    required this.available,
    this.canPurchase = false,
    this.chargingEnabled = false,
    this.billingMode,
    this.canManageBilling = false,
    this.packPurchaseEnabled = false,
    this.packs = const [],
    this.basePeriodExpiresAt,
  });

  final String organizationName;
  final String unit;
  final String base;
  final String purchased;
  final String reserved;
  final String available;
  final bool canPurchase;
  final bool chargingEnabled;
  final String? billingMode;
  final bool canManageBilling;
  final bool packPurchaseEnabled;
  final List<ServiceCreditPack> packs;
  final DateTime? basePeriodExpiresAt;

  factory ServiceCreditsBalance.fromJson(Map<String, dynamic>? json) {
    final value = json ?? const <String, dynamic>{};
    return ServiceCreditsBalance(
      organizationName: _stringValue(value['organization_name']) ?? '',
      unit: _stringValue(value['unit']) ?? 'ед. МОСТ',
      base: formatServiceUnits(_intValue(value['included_minor'])),
      purchased: formatServiceUnits(_intValue(value['purchased_minor'])),
      reserved: formatServiceUnits(_intValue(value['reserved_minor'])),
      available: formatServiceUnits(_intValue(value['available_minor'])),
      canPurchase: _boolValue(value['can_purchase']),
      chargingEnabled: _boolValue(value['charging_enabled']),
      billingMode: _stringValue(value['billing_mode']),
      canManageBilling: _boolValue(value['can_manage_billing']),
      packPurchaseEnabled:
          value.containsKey('pack_purchase_enabled')
              ? _boolValue(value['pack_purchase_enabled'])
              : _boolValue(value['can_purchase']),
      basePeriodExpiresAt: _dateTimeValue(value['base_period_expires_at']),
      packs:
          _asList(value['packs'])
              .map(
                (item) => ServiceCreditPack.fromJson(_nullableMap(item) ?? {}),
              )
              .where((item) => item.id.isNotEmpty)
              .toList(),
    );
  }
}

int _intValue(dynamic value) {
  if (value is int) {
    return value;
  }

  if (value is num) {
    return value.toInt();
  }

  return int.tryParse(value?.toString() ?? '') ?? 0;
}

DateTime? _dateTimeValue(dynamic value) {
  final raw = value?.toString();
  if (raw == null || raw.trim().isEmpty) {
    return null;
  }

  return DateTime.tryParse(raw);
}

Map<String, dynamic>? _nullableMap(dynamic value) {
  if (value is Map<String, dynamic>) {
    return value;
  }

  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }

  return null;
}

List<dynamic> _asList(dynamic value) {
  if (value is List<dynamic>) {
    return value;
  }

  if (value is List) {
    return value.cast<dynamic>();
  }

  return const <dynamic>[];
}

String? _stringValue(dynamic value) {
  final raw = value?.toString().trim();

  if (raw == null || raw.isEmpty) {
    return null;
  }

  return raw;
}

bool _boolValue(dynamic value) {
  if (value is bool) {
    return value;
  }

  if (value is num) {
    return value != 0;
  }

  final raw = value?.toString().trim().toLowerCase();
  return raw == 'true' || raw == '1' || raw == 'yes';
}

String formatServiceUnits(int minor) =>
    '${minor < 0 ? '-' : ''}${minor.abs() ~/ 100}.${(minor.abs() % 100).toString().padLeft(2, '0')}';

class ServiceCreditPack {
  const ServiceCreditPack({
    required this.id,
    required this.unitsMinor,
    required this.amountMinor,
  });
  final String id;
  final int unitsMinor;
  final int amountMinor;
  factory ServiceCreditPack.fromJson(Map<String, dynamic> json) =>
      ServiceCreditPack(
        id: _stringValue(json['id']) ?? '',
        unitsMinor: _intValue(json['units_minor']),
        amountMinor: _intValue(json['amount_minor']),
      );
}
