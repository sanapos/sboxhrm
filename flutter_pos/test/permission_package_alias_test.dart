import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/providers/permission_provider.dart';
import 'package:sbox_pos/utils/permission_navigation.dart';

void main() {
  // Gói POS (PosSell) không tick riêng BankAccount vẫn phải thấy «Tài khoản nhận tiền» (VietQR / QR tĩnh) — như web.
  test('BankAccount mở theo gói PosSell hoặc CashTransaction', () {
    final perm = PermissionProvider();
    bool ok(List<String> mods) => PermissionNavigation.isAllowedByPackageOrRole(
          'BankAccount',
          allowedModules: mods,
          perm: perm,
          bypassPackageFilter: false,
        );
    expect(ok(['PosSell']), isTrue);
    expect(ok(['CashTransaction']), isTrue);
    expect(ok(['BankAccount']), isTrue);
    expect(ok(['Attendance']), isFalse);
  });
}
