import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../models/pos_sell_industry.dart';

/// Các bước của trình «Bắt đầu bán hàng» (thứ tự hiển thị).
enum PosSetupStep { industry, products, tables, printers, payment, staff, trySale }

extension PosSetupStepX on PosSetupStep {
  String get id => name;

  String get title => switch (this) {
        PosSetupStep.industry => 'Ngành & cách bán',
        PosSetupStep.products => 'Món / hàng hóa',
        PosSetupStep.tables => 'Bàn / phòng',
        PosSetupStep.printers => 'Máy in',
        PosSetupStep.payment => 'Nhận tiền',
        PosSetupStep.staff => 'Nhân viên',
        PosSetupStep.trySale => 'Bán thử một đơn',
      };
}

/// Số liệu từ `GET api/settings-health/setup` (chỉ số đếm).
class PosSetupStatus {
  const PosSetupStatus({
    required this.profile,
    required this.usesFloor,
    required this.products,
    required this.resources,
    required this.staffAccounts,
    required this.bankAccounts,
    required this.cashierShift,
    required this.storeAgeDays,
    required this.needsSetup,
  });

  final PosSellProfile profile;
  final bool usesFloor;
  final int products;
  final int resources;
  final int staffAccounts;
  final int bankAccounts;
  final bool cashierShift;
  final int storeAgeDays;
  final bool needsSetup;

  static int _int(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

  factory PosSetupStatus.fromJson(Map<String, dynamic> j) => PosSetupStatus(
        profile: PosSellProfile.parse('${j['sellProfile'] ?? j['SellProfile'] ?? ''}'),
        usesFloor: (j['usesFloor'] ?? j['UsesFloor']) == true,
        products: _int(j['products'] ?? j['Products']),
        resources: _int(j['resources'] ?? j['Resources']),
        staffAccounts: _int(j['staffAccounts'] ?? j['StaffAccounts']),
        bankAccounts: _int(j['bankAccounts'] ?? j['BankAccounts']),
        cashierShift: (j['cashierShift'] ?? j['CashierShift']) == true,
        storeAgeDays: _int(j['storeAgeDays'] ?? j['StoreAgeDays'] ?? 9999),
        needsSetup: (j['needsSetup'] ?? j['NeedsSetup']) == true,
      );
}

/// Ghi nhớ trên máy, theo cửa hàng: bước đã xong / đã để sau, đã đóng trình hướng dẫn (không tự mở lại).
class PosSetupWizardPrefs {
  PosSetupWizardPrefs({Set<String>? done, Set<String>? skipped, this.dismissed = false})
      : done = done ?? <String>{},
        skipped = skipped ?? <String>{};

  final Set<String> done;
  final Set<String> skipped;

  /// Người dùng đã đóng / «Để sau» trình tự mở — không tự mở lại (vẫn mở được từ Thiết lập SBOX).
  bool dismissed;

  static String keyFor(String storeKey) => 'pos_setup_wizard_v1_$storeKey';

  static Future<PosSetupWizardPrefs> load(String storeKey) async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(keyFor(storeKey));
      if (raw == null || raw.isEmpty) return PosSetupWizardPrefs();
      final m = jsonDecode(raw);
      if (m is! Map) return PosSetupWizardPrefs();
      Set<String> set(String k) => {for (final e in (m[k] as List? ?? const [])) '$e'};
      return PosSetupWizardPrefs(done: set('done'), skipped: set('skipped'), dismissed: m['dismissed'] == true);
    } catch (_) {
      return PosSetupWizardPrefs();
    }
  }

  Future<void> save(String storeKey) async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(
        keyFor(storeKey),
        jsonEncode({'done': done.toList(), 'skipped': skipped.toList(), 'dismissed': dismissed}),
      );
    } catch (_) {}
  }
}

/// Trạng thái máy in trên máy này + máy dùng chung (tính trên thiết bị).
class PosSetupPrinterSummary {
  const PosSetupPrinterSummary({
    this.local = 0,
    this.shared = 0,
    this.anyInStore = 0,
    this.hasInvoice = false,
    this.hasKitchen = false,
  });

  /// Máy in cài trên chính máy này (đang bật).
  final int local;

  /// Máy in đã chia sẻ dùng chung (cloud / Print Agent).
  final int shared;

  /// Mọi máy in cửa hàng (kể cả máy nội bộ của thiết bị khác).
  final int anyInStore;
  final bool hasInvoice;
  final bool hasKitchen;
}

/// Quy tắc thuần (có test): bước nào hiện, bước nào xong, có tự mở không.
abstract final class PosSetupRules {
  /// Bước «Bàn» chỉ cho ngành bán theo sơ đồ (đã bật bàn / phòng phục vụ).
  static List<PosSetupStep> visibleSteps(PosSetupStatus s) => [
        for (final step in PosSetupStep.values)
          if (step != PosSetupStep.tables || s.usesFloor) step,
      ];

  /// Xong khi đã có dữ liệu (tự đánh dấu) hoặc người dùng đã bấm xong.
  static bool isDone(PosSetupStep step, PosSetupStatus s, PosSetupPrinterSummary printers, PosSetupWizardPrefs prefs,
      {bool web = false}) {
    if (prefs.done.contains(step.id)) return true;
    return switch (step) {
      // Cửa hàng đã có hàng = đã chọn ngành từ trước.
      PosSetupStep.industry => s.products > 0,
      PosSetupStep.products => s.products > 0,
      PosSetupStep.tables => !s.usesFloor || s.resources > 0,
      PosSetupStep.printers => printers.hasInvoice || (web && printers.anyInStore > 0),
      PosSetupStep.payment => s.bankAccounts > 0,
      PosSetupStep.staff => s.staffAccounts > 0,
      PosSetupStep.trySale => false,
    };
  }

  /// Bước đầu tiên chưa xong và chưa để sau (null = hết).
  static PosSetupStep? firstOpen(List<PosSetupStep> steps, bool Function(PosSetupStep) done, PosSetupWizardPrefs prefs) {
    for (final st in steps) {
      if (!done(st) && !prefs.skipped.contains(st.id)) return st;
    }
    return null;
  }

  /// Tự mở lần đầu: máy chủ báo thiếu dữ liệu bán, chưa đóng trên máy này. App / web HRM (không phải POS)
  /// chỉ tự mở với cửa hàng mới — cửa hàng nhân sự lâu năm không bán hàng thì không làm phiền.
  static bool shouldAutoOpen({
    required PosSetupStatus status,
    required PosSetupWizardPrefs prefs,
    required bool posProduct,
  }) {
    if (prefs.dismissed || !status.needsSetup) return false;
    if (!posProduct && status.storeAgeDays > 14) return false;
    return true;
  }
}
