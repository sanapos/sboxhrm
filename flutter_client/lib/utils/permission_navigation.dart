import 'package:flutter/material.dart';
import '../config/sbox_app_variant.dart';
import '../providers/permission_provider.dart';
import 'permission_modules.dart';
import 'store_role_helper.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Điều hướng an toàn theo quyền — dùng chung nav, thông báo, dashboard CTA.
class PermissionNavigation {
  PermissionNavigation._();

  /// Trả hàng không còn mở theo quyền Bán (Phục vụ thấy mục mà máy chủ trả 403) — người quản lý hàng
  /// vẫn được qua PermissionProvider (PosProducts Tạo/Sửa).
  static const Map<String, List<String>> _viewAliases = <String, List<String>>{};

  /// Gói không suy ra module con từ Bán hàng — Super Admin tick từng chức năng.
  /// Mã chức năng dùng chung giữa gói POS và HRM: có một trong các mã thay thế là coi như có.
  static const Map<String, List<String>> _packageAliases = <String, List<String>>{
    // Tài khoản nhận tiền (VietQR / Tingee) cần cho cả bán hàng lẫn thu chi.
    'BankAccount': ['PosSell', 'CashTransaction'],
    // Thiết lập AI có khi gói có Trợ lý AI.
    'AIGemini': ['AIAssistant'],
    // PT · Khách của tôi là quyền con của Check-in gym (không chọn riêng trong gói).
    'PosGymTrainer': ['PosGymCheckIn'],
  };

  /// Mục trong Thiết lập Sbox / Thiết lập POS. Menu hub mở khi gói có một trong các mã này,
  /// kể cả khi chưa tick riêng «Trung tâm thiết lập» (SettingsHub).
  static const settingsMenuPackageModules = <String>[
    'ShiftSetup',
    'Holiday',
    'Device',
    'Allowance',
    'PenaltySetup',
    'Insurance',
    'Tax',
    'ProductSalary',
    'SalarySettings',
    'Branch',
    'Geofence',
    'SystemSettings',
    'NotificationSettings',
    'AIGemini',
    'PosPrintTemplates',
    'PosPrinters',
    'PosStorePrinters',
    'PosEInvoice',
    'PosShipping',
    'PosCustomerDisplay',
  ];

  static bool _allowedHas(List<String> allowed, String code) {
    final needle = code.toLowerCase();
    return allowed.any((m) => m.toLowerCase() == needle);
  }

  static bool packageOpensSettingsMenu(List<String>? allowedModules) {
    if (allowedModules == null || allowedModules.isEmpty) return false;
    if (_allowedHas(allowedModules, 'SettingsHub')) return true;
    for (final code in settingsMenuPackageModules) {
      if (_allowedHas(allowedModules, code)) return true;
    }
    return false;
  }

  static bool canNavigate(PermissionProvider perm, String? moduleCode) {
    if (moduleCode == null || moduleCode.isEmpty) return true;
    if (PermissionModules.selfServiceModules.contains(moduleCode)) {
      return true;
    }
    // Tổng quan luôn mở menu — màn tự route HRM / POS / nhân viên theo quyền.
    if (moduleCode == 'Dashboard') return true;
    if (moduleCode == 'SettingsHub' && perm.canViewPosSetup()) return true;
    if (moduleCode == 'SettingsHub') {
      for (final code in settingsMenuPackageModules) {
        if (code.startsWith('Pos')) continue;
        if (perm.canView(code)) return true;
      }
    }
    if (perm.canViewNav(moduleCode)) return true;
    for (final alt in _viewAliases[moduleCode] ?? const []) {
      if (perm.canViewNav(alt)) return true;
    }
    return false;
  }

  /// Chỉ hiện menu khi module nằm trong gói dịch vụ (hoặc self-service).
  static bool isAllowedByPackageOrRole(
    String? moduleCode, {
    required List<String>? allowedModules,
    required PermissionProvider perm,
    required bool bypassPackageFilter,
  }) {
    if (SboxAppVariant.hidesModule(moduleCode)) return false;
    if (bypassPackageFilter) return true;
    if (moduleCode == null || moduleCode.isEmpty) return true;
    // Lịch sử thao tác có ở mọi gói (quyền xem vẫn theo vai trò).
    if (moduleCode == 'ActivityLog') return true;
    // Tổng quan có ở mọi gói — màn OverviewRouter tự chọn HRM / POS / nhân viên;
    // dữ liệu chi tiết vẫn theo quyền vai trò.
    if (moduleCode == 'Dashboard') return true;
    if (PermissionModules.selfServiceModules.contains(moduleCode)) {
      return true;
    }
    if (allowedModules == null || allowedModules.isEmpty) {
      return false;
    }
    final code = moduleCode.toLowerCase();
    if (allowedModules.any((m) => m.toLowerCase() == code)) return true;
    for (final alt in _packageAliases[moduleCode] ?? const []) {
      final a = alt.toLowerCase();
      if (allowedModules.any((m) => m.toLowerCase() == a)) return true;
    }
    if (moduleCode == 'SettingsHub' &&
        packageOpensSettingsMenu(allowedModules)) {
      return true;
    }
    return false;
  }

  /// Thông báo từ middleware gói dịch vụ — không cần hiện toast khi module đã ẩn.
  static bool isPackageRestrictionMessage(String? message) {
    if (message == null || message.isEmpty) return false;
    final m = message.toLowerCase();
    return m.contains('gói dịch vụ') && m.contains('không bao gồm');
  }

  /// Gói dịch vụ + quyền role — dùng trước khi gọi API / mount màn hình.
  static bool canAccessModule(
    String? moduleCode, {
    required List<String>? allowedModules,
    required PermissionProvider perm,
    String? role,
  }) {
    if (moduleCode == null || moduleCode.isEmpty) return true;
    final bypass = StoreRoleHelper.bypassesPackageFilter(role);
    if (!isAllowedByPackageOrRole(
      moduleCode,
      allowedModules: allowedModules,
      perm: perm,
      bypassPackageFilter: bypass,
    )) {
      return false;
    }
    return canNavigate(perm, moduleCode);
  }

  static String label(String moduleCode) {
    switch (moduleCode) {
      case 'Home':
        return 'Trang chủ';
      case 'Dashboard':
        return 'Tổng quan';
      case 'MobileAttendance':
        return 'Chấm công Mobile';
      case 'Task':
        return 'Công việc';
      case 'Payroll':
        return 'Tổng hợp lương';
      case 'Payslip':
        return 'Phiếu lương';
      case 'ShiftSwap':
        return 'Đổi ca';
      case 'ScheduleApproval':
        return 'Duyệt lịch làm việc';
      case 'AttendanceApproval':
        return 'Duyệt chấm công';
      case 'MobileAttendanceApproval':
        return 'Duyệt chấm công Mobile';
      case 'BonusPenalty':
        return 'Thưởng phạt';
      case 'AdvanceRequests':
        return 'Ứng lương';
      case 'BusinessTripExpense':
        return 'Công tác phí';
      case 'CashTransaction':
        return 'Thu chi';
      case 'Production':
        return 'Sản lượng';
      case 'PosProducts':
        return 'Hàng hóa';
      case 'PosSell':
        return 'Bán hàng';
      case 'PosQuotes':
        return 'Báo giá';
      case 'PosPromotions':
        return 'Khuyến mãi';
      case 'PosPrintTemplates':
        return 'Mẫu in';
      case 'PosSaleOrders':
        return 'Đơn hàng';
      case 'PosSaleReturns':
        return 'Trả hàng bán';
      case 'PosPurchaseReceipts':
        return 'Nhập hàng NCC';
      case 'PosPurchaseReturns':
        return 'Trả hàng nhập';
      case 'PosStockCounts':
        return 'Kiểm kho';
      case 'PosDamageIssues':
        return 'Xuất hủy';
      case 'PosInternalUseIssues':
        return 'Xuất dùng nội bộ';
      case 'PosSalesReport':
        return 'Báo cáo POS';
      case 'PosReportRevenue':
        return 'Doanh thu';
      case 'PosReportSoldGoods':
        return 'Hàng hóa bán ra';
      case 'PosReportStock':
        return 'Tồn kho';
      case 'PosReportPurchases':
        return 'Báo cáo nhập hàng';
      case 'PosReportPayment':
        return 'Phương thức thanh toán';
      case 'PosReportDebt':
        return 'Công nợ';
      case 'PosReportExpiry':
        return 'Hàng sắp hết hạn';
      case 'PosReportProfit':
        return 'Lợi nhuận';
      case 'PosReportExpense':
        return 'Chi phí';
      case 'PosReportEndOfDay':
        return 'Tổng kết cuối ngày';
      case 'PosReportStaffRevenue':
        return 'Doanh thu theo nhân viên';
      case 'PosReportStaffCommission':
        return 'Hoa hồng nhân viên';
      case 'PosReportCashbook':
        return 'Sổ quỹ';
      case 'PosReportPnl':
        return 'Kết quả kinh doanh';
      case 'PosReportVoucher':
        return 'Báo cáo voucher';
      case 'PosBooking':
        return 'Đặt bàn / lịch hẹn';
      case 'PosCustomers':
        return 'Khách hàng POS';
      case 'PosWarranty':
        return 'Bảo hành POS';
      case 'PosCustomerDisplay':
        return 'Màn hình phụ';
      case 'PosEInvoice':
        return 'Hóa đơn điện tử';
      case 'PosKds':
        return 'Màn hình bếp (KDS)';
      case 'PosQrOrder':
        return 'QR order bàn';
      case 'PosCashierShift':
        return 'Ca thu ngân';
      case 'PosPrinters':
        return 'Máy in thiết bị';
      case 'PosStorePrinters':
        return 'Máy in cloud';
      case 'PosShipping':
        return 'Đơn vị giao hàng';
      case 'PenaltyReport':
        return 'Báo cáo phạt';
      case 'CashReport':
        return 'Báo cáo thu chi';
      case 'HkdBooks':
        return 'Thuế hộ kinh doanh';
      case 'AdvanceReport':
        return 'Báo cáo ứng lương';
      case 'BusinessTripReport':
        return 'Báo cáo công tác phí';
      case 'LeaveReport':
        return 'Báo cáo nghỉ phép';
      case 'AssetReport':
        return 'Báo cáo tài sản';
      case 'Settings':
        return 'Cài đặt';
      case 'SettingsHub':
        return 'Thiết lập SBOX';
      default:
        return moduleCode;
    }
  }

  static void showDenied(BuildContext context, String moduleCode) {
    final name = label(moduleCode);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(tr('Bạn không có quyền truy cập $name'))),
    );
  }
}
