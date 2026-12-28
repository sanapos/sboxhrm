import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_tr.dart';
import '../models/pos_product.dart' show PosStockFilter;
import '../providers/permission_provider.dart';
import '../screens/kpi_screen.dart';
import '../screens/notification_settings_screen.dart';
import '../screens/notifications_screen.dart';
import '../screens/pos/pos_appointment_day_screen.dart';
import '../screens/pos/pos_cashier_shift_screen.dart';
import '../screens/pos/pos_qr_online_orders_screen.dart';
import '../screens/pos/pos_quote_detail_screen.dart';
import '../screens/pos_products_screen.dart';
import '../screens/pos_reports_screen.dart';
import '../widgets/pos/pos_document_views.dart';
import '../widgets/pos/pos_hub_scope.dart';
import 'notification_navigation.dart';
import 'permission_navigation.dart';

/// Màn mở trực tiếp khi bấm thông báo (không phải mục menu) — dùng chung [MainLayout] và app bán hàng riêng / Staff.

bool _allowed(BuildContext context, String moduleCode) {
  final perm = Provider.of<PermissionProvider>(context, listen: false);
  if (PermissionNavigation.canNavigate(perm, moduleCode)) return true;
  PermissionNavigation.showDenied(context, moduleCode);
  return false;
}

/// Thông báo nhắc hẹn chăm sóc → chi tiết báo giá + sheet chăm sóc khách.
Future<void> openPosQuoteCareFromNotification(BuildContext context, String quoteId) async {
  if (!_allowed(context, 'PosQuotes')) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => PosQuoteDetailScreen(quoteId: quoteId, openCare: true),
  ));
}

/// «Cảnh báo hạn sử dụng» → báo cáo Hàng sắp hết hạn (cùng màn mở từ Báo cáo POS).
Future<void> openPosExpiryReportFromNotification(BuildContext context) async {
  if (!_allowed(context, 'PosReportExpiry')) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => const PosHubScope(
      embeddedInHub: false,
      pushedSubPage: true,
      child: PosReportsScreen(initialTab: 2, lockTab: true),
    ),
  ));
}

/// Bấm thông báo đơn bán / cảnh báo chủ (hủy đơn, giảm giá lớn…) → tờ hóa đơn của đúng đơn đó.
Future<void> openPosSaleOrderFromNotification(BuildContext context, String orderId) async {
  final perm = Provider.of<PermissionProvider>(context, listen: false);
  // Xem chi tiết đơn cần quyền bán hàng hoặc danh sách hóa đơn (máy chủ kiểm lại).
  if (!PermissionNavigation.canNavigate(perm, 'PosSaleOrders') && !PermissionNavigation.canNavigate(perm, 'PosSell')) {
    PermissionNavigation.showDenied(context, 'PosSaleOrders');
    return;
  }
  await PosDocumentViews.sale(context, orderId);
}

/// «Đóng ca lệch tiền» → màn Ca thu ngân (lịch sử ca).
Future<void> openPosCashierShiftFromNotification(BuildContext context) async {
  if (!_allowed(context, 'PosCashierShift')) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => const PosHubScope(
      embeddedInHub: false,
      pushedSubPage: true,
      child: PosCashierShiftScreen(),
    ),
  ));
}

Future<void> _openPosPage(BuildContext context, String moduleCode, Widget page) async {
  if (!_allowed(context, moduleCode)) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: page)));
}

/// Khung không có màn bán (SBOX BOSS): đơn online → danh sách đơn online, tô sáng đúng đơn.
Future<void> openPosOnlineOrdersFromNotification(BuildContext context, String? orderId) =>
    _openPosPage(context, 'PosQrOrder', PosQrOnlineOrdersScreen(highlightOrderId: orderId));

/// Khách đặt bàn / đặt lịch → màn Đặt lịch.
Future<void> openPosBookingFromNotification(BuildContext context) =>
    _openPosPage(context, 'PosBooking', const PosAppointmentDayScreen());

/// «Hàng cần nhập thêm» → Hàng hóa, lọc sẵn hàng dưới mức tối thiểu.
Future<void> openPosLowStockFromNotification(BuildContext context) =>
    _openPosPage(context, 'PosProducts', const PosProductsScreen(initialStockFilter: PosStockFilter.belowMin));

/// Phiếu nhập hoàn tất → tờ phiếu nhập.
Future<void> openPosPurchaseReceiptFromNotification(BuildContext context, String receiptId) async {
  if (!_allowed(context, 'PosPurchaseReceipts')) return;
  await PosDocumentViews.purchaseReceipt(context, receiptId);
}

/// «Đã tắt cảnh báo cho chủ» → màn cài đặt thông báo.
Future<void> openNotificationSettings(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(tr('Cài đặt thông báo'))),
        body: const NotificationSettingsScreen(),
      ),
    ));

/// Thông báo lương KPI / chỉ tiêu KPI → màn KPI.
Future<void> openKpiFromNotification(BuildContext context) async {
  if (!_allowed(context, 'KPI')) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const KpiScreen()));
}

/// Loại thông báo [openNotificationInShell] có màn riêng để mở (không tính danh sách thông báo).
bool canOpenNotificationInShell(String? entityKey) =>
    isPosTableNotification(entityKey) && entityKey != 'postablecall' ||
    const {
      'posquote', 'posreportexpiry', 'possaleorder', 'poscashiershift', 'posqronlineorder', 'posresourcereservation', //
      'posproduct', 'pospurchasereceipt', 'notificationsettings', 'kpisalary', 'kpiemployeetarget', 'kpiperiod', 'kpi',
    }.contains(entityKey);

/// App bán hàng riêng / Staff / BOSS: mở màn riêng theo loại thông báo; loại không có màn thì mở danh sách thông báo
/// (đang ở danh sách rồi thì thôi — tránh mở chồng khi bấm một dòng trong danh sách).
/// [openPosSell]: khung có màn bán (POS, tab Order của Nhân Viên) tự chuyển sang màn bán; null = khung không có màn bán.
bool openNotificationInShell(
  BuildContext context,
  String? entityKey,
  String? relatedEntityId, {
  VoidCallback? openPosSell,
}) {
  final hasId = relatedEntityId != null && relatedEntityId.isNotEmpty;
  if (entityKey == 'posquote' && hasId) {
    openPosQuoteCareFromNotification(context, relatedEntityId);
    return true;
  }
  if (entityKey == 'posreportexpiry') {
    openPosExpiryReportFromNotification(context);
    return true;
  }
  if (entityKey == 'possaleorder' && hasId) {
    openPosSaleOrderFromNotification(context, relatedEntityId);
    return true;
  }
  if (entityKey == 'poscashiershift') {
    openPosCashierShiftFromNotification(context);
    return true;
  }
  if (entityKey == 'kpisalary' || entityKey == 'kpiemployeetarget' || entityKey == 'kpiperiod' || entityKey == 'kpi') {
    openKpiFromNotification(context);
    return true;
  }
  if (isPosTableNotification(entityKey) && openPosSell != null) {
    requestOpenPosTableFromNotification(entityKey, relatedEntityId);
    Navigator.of(context).popUntil((r) => r.isFirst);
    openPosSell();
    return true;
  }
  // Không có màn bán: xem tờ tạm tính của bàn («khách gọi» mang mã bàn, không có đơn để xem).
  if (isPosTableNotification(entityKey) && entityKey != 'postablecall' && hasId) {
    openPosSaleOrderFromNotification(context, relatedEntityId);
    return true;
  }
  if (entityKey == 'posqronlineorder') {
    if (openPosSell == null) {
      openPosOnlineOrdersFromNotification(context, hasId ? relatedEntityId : null);
    } else {
      Navigator.of(context).popUntil((r) => r.isFirst);
      openPosSell();
      requestOpenPosOnlineOrders(relatedEntityId);
    }
    return true;
  }
  if (entityKey == 'posresourcereservation') {
    openPosBookingFromNotification(context);
    return true;
  }
  if (entityKey == 'posproduct') {
    openPosLowStockFromNotification(context);
    return true;
  }
  if (entityKey == 'pospurchasereceipt' && hasId) {
    openPosPurchaseReceiptFromNotification(context, relatedEntityId);
    return true;
  }
  if (entityKey == 'notificationsettings') {
    openNotificationSettings(context);
    return true;
  }
  if (NotificationsScreen.openCount > 0) return false;
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const NotificationsScreen()));
  return true;
}
