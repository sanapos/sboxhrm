import 'package:flutter/material.dart';
import '../providers/permission_provider.dart';
import 'permission_modules.dart';
import 'store_role_helper.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

/// Điều hướng an toàn theo quyền — dùng chung nav, thông báo, dashboard CTA.
class PermissionNavigation {
  PermissionNavigation._();

  /// Trả hàng không còn mở theo quyền Bán — người quản lý hàng vẫn được qua PermissionProvider.
  static const Map<String, List<String>> _viewAliases = <String, List<String>>{};

  /// Gói không suy ra module con từ Bán hàng — Super Admin tick từng chức năng.
  static const Map<String, List<String>> _packageAliases = <String, List<String>>{
    // Tài khoản nhận tiền (VietQR, QR tĩnh, Tingee) cần cho cả bán hàng lẫn thu chi — như bản web.
    // Trước đây trống: gói POS (có PosSell, không tick riêng BankAccount) mất hẳn mục «Tài khoản nhận tiền»
    // trong Thiết lập SBOX ⇒ không cài được QR tĩnh / VietQR trên máy POS.
    'BankAccount': ['PosSell', 'CashTransaction'],
    // Thiết lập AI có khi gói có Trợ lý AI.
    'AIGemini': ['AIAssistant'],
    // PT · Khách của tôi là quyền con của Check-in gym (không chọn riêng trong gói).
    'PosGymTrainer': ['PosGymCheckIn'],
  };

  static bool canNavigate(PermissionProvider perm, String? moduleCode) {
    if (moduleCode == null || moduleCode.isEmpty) return true;
    if (PermissionModules.selfServiceModules.contains(moduleCode)) {
      return true;
    }
    if (moduleCode == 'SettingsHub' && perm.canViewPosSetup()) return true;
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
    if (bypassPackageFilter) return true;
    if (moduleCode == null || moduleCode.isEmpty) return true;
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
        return 'Phiếu thưởng';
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
      case 'HkdBooks':
        return 'Thuế hộ kinh doanh';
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
