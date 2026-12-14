import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/permission_provider.dart';
import '../screens/kpi_screen.dart';
import '../screens/notifications_screen.dart';
import '../screens/pos/pos_cashier_shift_screen.dart';
import '../screens/pos/pos_quote_detail_screen.dart';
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

/// Thông báo lương KPI / chỉ tiêu KPI → màn KPI.
Future<void> openKpiFromNotification(BuildContext context) async {
  if (!_allowed(context, 'KPI')) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const KpiScreen()));
}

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
  if (NotificationsScreen.openCount > 0) return false;
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const NotificationsScreen()));
  return true;
}
