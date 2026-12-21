import 'package:flutter_test/flutter_test.dart';
import 'package:prohelpers_mobile/features/organization_services/data/service_credit_models.dart';

void main() {
  test('parses shadow billing status and zero actual charge', () {
    final balance = ServiceCreditsBalance.fromJson({
      'included_minor': 500000,
      'purchased_minor': 0,
      'reserved_minor': 0,
      'available_minor': 500000,
      'charging_enabled': false,
      'billing_mode': 'shadow',
      'can_purchase': false,
      'can_manage_billing': true,
      'pack_purchase_enabled': false,
      'packs': [
        {'id': 'ai-credits-1000', 'units_minor': 100000, 'amount_minor': 50000},
      ],
    });
    expect(balance.billingMode, 'shadow');
    expect(balance.chargingEnabled, isFalse);
    expect(balance.canPurchase, isFalse);
    expect(balance.packPurchaseEnabled, isFalse);
    expect(balance.canManageBilling, isTrue);
  });
}
