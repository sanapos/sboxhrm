import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_printers.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_quick_tables.dart';
import 'package:zkteco_flutter_client/screens/pos/setup_wizard/pos_setup_wizard_state.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';

PosSetupStatus _st({
  PosSellProfile profile = PosSellProfile.restaurant,
  bool usesFloor = true,
  int products = 0,
  int resources = 0,
  int staff = 0,
  int banks = 0,
  int age = 1,
  bool needs = true,
}) =>
    PosSetupStatus(
      profile: profile,
      usesFloor: usesFloor,
      products: products,
      resources: resources,
      staffAccounts: staff,
      bankAccounts: banks,
      cashierShift: false,
      storeAgeDays: age,
      needsSetup: needs,
    );

void main() {
  test('Bước «Bàn» chỉ hiện với ngành có sơ đồ', () {
    expect(PosSetupRules.visibleSteps(_st()), contains(PosSetupStep.tables));
    expect(PosSetupRules.visibleSteps(_st(profile: PosSellProfile.retail, usesFloor: false)),
        isNot(contains(PosSetupStep.tables)));
  });

  test('Tự đánh dấu xong khi đã có dữ liệu; bước đầu chưa xong / chưa để sau', () {
    final prefs = PosSetupWizardPrefs();
    const none = PosSetupPrinterSummary();
    final s = _st(products: 3, resources: 0, banks: 1);
    expect(PosSetupRules.isDone(PosSetupStep.industry, s, none, prefs), isTrue); // cửa hàng có hàng
    expect(PosSetupRules.isDone(PosSetupStep.products, s, none, prefs), isTrue);
    expect(PosSetupRules.isDone(PosSetupStep.tables, s, none, prefs), isFalse);
    expect(PosSetupRules.isDone(PosSetupStep.payment, s, none, prefs), isTrue);
    expect(PosSetupRules.isDone(PosSetupStep.printers, s, const PosSetupPrinterSummary(hasInvoice: true), prefs), isTrue);
    expect(PosSetupRules.isDone(PosSetupStep.printers, s, const PosSetupPrinterSummary(anyInStore: 2), prefs, web: true),
        isTrue);
    final steps = PosSetupRules.visibleSteps(s);
    bool done(PosSetupStep x) => PosSetupRules.isDone(x, s, none, prefs);
    expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.tables);
    prefs.skipped.add('tables');
    expect(PosSetupRules.firstOpen(steps, done, prefs), PosSetupStep.printers);
    prefs.done.add('printers');
    expect(PosSetupRules.firstOpen(steps, (x) => PosSetupRules.isDone(x, s, none, prefs), prefs), PosSetupStep.staff);
  });

  test('Tự mở: chỉ khi thiếu dữ liệu, chưa đóng; app HRM chỉ cửa hàng mới', () {
    final prefs = PosSetupWizardPrefs();
    expect(PosSetupRules.shouldAutoOpen(status: _st(), prefs: prefs, posProduct: true), isTrue);
    expect(PosSetupRules.shouldAutoOpen(status: _st(needs: false), prefs: prefs, posProduct: true), isFalse);
    expect(PosSetupRules.shouldAutoOpen(status: _st(age: 400), prefs: prefs, posProduct: true), isTrue);
    expect(PosSetupRules.shouldAutoOpen(status: _st(age: 400), prefs: prefs, posProduct: false), isFalse);
    prefs.dismissed = true;
    expect(PosSetupRules.shouldAutoOpen(status: _st(), prefs: prefs, posProduct: true), isFalse);
  });

  test('Mã bàn tạo nhanh không trùng', () {
    expect(PosSetupQuickTables.codePrefix('Tầng 1'), 'T1');
    final plan = PosSetupQuickTables.plan(
        areaName: 'Tầng 1', count: 3, kind: PosResourceKind.table, usedCodes: {'t101', 'T103'});
    expect(plan.map((e) => e.code), ['T102', 'T104', 'T105']);
    expect(plan.first.name, 'Bàn 2');
  });

  test('Mục máy in trong «Việc cần làm»', () {
    const none = PosSetupPrinterSummary();
    expect(posPrinterHealthItem(none, posChecks: false, kitchenNeeded: true, web: false)['status'], 'info');
    expect(posPrinterHealthItem(none, posChecks: true, kitchenNeeded: false, web: false)['status'], 'todo');
    expect(
        posPrinterHealthItem(const PosSetupPrinterSummary(local: 1, hasInvoice: true),
            posChecks: true, kitchenNeeded: true, web: false)['status'],
        'tip');
    expect(
        posPrinterHealthItem(const PosSetupPrinterSummary(local: 1, hasInvoice: true, hasKitchen: true),
            posChecks: true, kitchenNeeded: true, web: false)['status'],
        'ok');
  });

  test('Đổi ngành không ghi đè tùy chọn đã tự chỉnh', () {
    final base = PosStoreSellSettingsDto.fromJson({
      'sellProfile': 'Restaurant',
      'enableResources': true,
      'showFloorPlan': true,
      'allowProvisionalBill': true,
      'enableMultiDeviceDraftLock': true,
      'promptGuestCountOnOpen': true,
    });
    final gym = base.withProfileDefaults(PosSellProfile.gym);
    expect(gym.allowProvisionalBill, isFalse); // chưa chỉnh tay → theo gym
    expect(gym.showFloorPlan, isFalse);

    final manual = base.copyWith(allowProvisionalBill: false).withProfileDefaults(PosSellProfile.retail);
    expect(manual.allowProvisionalBill, isFalse); // khác mặc định F&B = đã tự chỉnh → giữ

    final flagged = base.copyWith(extraJson: '{"manualFlags":["enableMultiDeviceDraftLock"]}').withProfileDefaults(
        PosSellProfile.gym);
    expect(flagged.enableMultiDeviceDraftLock, isTrue);
  });

  test('Tìm «thuế», «VAT» ra trang thuế khi bán; trình Bắt đầu bán hàng có trong Thiết lập', () {
    final all = SettingsHubCatalog.allItems;
    expect(SettingsHubCatalog.search(all, 'vat').map((e) => e.code), ['taxFees']);
    expect(SettingsHubCatalog.search(all, 'thuế gtgt').map((e) => e.code), ['taxFees']);
    expect(SettingsHubCatalog.search(all, 'thuế').first.code, 'taxFees');
    expect(SettingsHubCatalog.search(all, 'hóa đơn đỏ').first.code, 'einvoice');
    expect(SettingsHubCatalog.byCode('setupWizard')?.index, 37);
  });
}
