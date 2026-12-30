import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../utils/app_error_utils.dart';
import '../../utils/pos_payment_label.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/pos_customer.dart';
import '../../widgets/pos/pos_customer_debt_collect_dialog.dart';
import '../../widgets/pos/pos_debt_statement.dart';
import '../../widgets/pos/pos_party_debt_detail_page.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/reports/report_drill_sheet.dart';
import 'pos_network_report_screen.dart';
import 'pos_offline_sales_screen.dart';
import 'pos_risk_report_screen.dart';
import 'pos_reservation_report_screen.dart';
import '../../utils/api_datetime.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../models/pos_sell_industry.dart' show PosSellProfile;
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/permission_navigation.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/pos/pos_mobile_widgets.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../utils/pos_report_export.dart';
import '../../utils/excel_column_chooser.dart';
import '../../utils/pos_report_excel_columns.dart';
import '../../utils/pos_report_open.dart';
import '../../widgets/pos/reports/pos_goods_filter_sheet.dart';
import '../../widgets/pos/reports/pos_report_widgets.dart';
import '../analytics_reports_screen.dart';
import '../pos_reports_screen.dart';
import 'pos_end_of_day_screen.dart';
import 'pos_einvoice_report_screen.dart';
import 'pos_profit_report_screen.dart';
import 'pos_customer_sales_report_screen.dart';
import 'pos_stock_health_report_screen.dart';
import 'pos_material_report_screen.dart';
import 'pos_topping_report_screen.dart';
import 'pos_hkd_books_screen.dart';
import 'pos_staff_commission_report_screen.dart';
import 'pos_payment_reconcile_report_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import 'pos_shipping_report_screen.dart';
import 'pos_cancel_return_history_screen.dart';
import '../../widgets/reports/report_breakdown_sheet.dart';
import '../../widgets/reports/report_filter_collapse.dart';
import '../../widgets/sbox/sbox_ui.dart';
import '../../models/cash_transaction.dart' show PaymentMethodType;
import '../../theme/sbox_tokens.dart';
/// Hub các báo cáo POS — cùng token trang chủ A7 (nền xám, thẻ nổi, chữ #2B3437).
class PosReportsHubScreen extends StatelessWidget {
  const PosReportsHubScreen({super.key});

  static const _pageBg = (SboxColors.posApp ? SboxColors.page : Color(0xFFF1F4F6));
  static const _ink = Color(0xFF2B3437);
  static const _muted = SboxColors.slate600;
  static const _hint = Color(0xFF8A9199);

  /// Báo cáo chỉ đúng một số ngành — ẩn khi đã biết ngành (chưa tải được thì hiện đủ).
  /// Salon / gym gọi là «đặt lịch», karaoke / khách sạn «đặt phòng», còn lại «đặt bàn» (như T1).
  static String _bookingReportLabel(PosSellProfile? p) => switch (p) {
        PosSellProfile.salon || PosSellProfile.gym => 'Đặt lịch & cọc',
        PosSellProfile.roomHourly || PosSellProfile.hotel => 'Đặt phòng & cọc',
        _ => 'Đặt bàn & cọc',
      };

  static bool _fitsIndustry(String label) {
    final p = PosSellSettingsHelper.lastProfile;
    if (p == null) return true;
    // Theo ngành HOẶC cửa hàng đang có dữ liệu đó — đổi ngành không làm mất báo cáo của dữ liệu cũ (cọc đang giữ,
    // đơn COD đang giao, khách đang lưu trú, thẻ còn hạn…).
    bool has(String key) => PosSellSettingsHelper.usageHas(key);
    return switch (label) {
      'Topping' || 'Nguyên vật liệu' => p.usesFnbItemTypes || has('fnbItems'),
      'Vận chuyển' => p == PosSellProfile.retail || has('shipments'),
      'Thẻ tập sắp hết hạn' => p.usesSessionPackages || has('sessionBalances') || has('packProducts'),
      'Sổ khách lưu trú' => p == PosSellProfile.hotel || has('stayGuests'),
      // Bán lẻ không có bàn / lịch hẹn — không có gì để đặt.
      'Đặt bàn & cọc' || 'Đặt lịch & cọc' || 'Đặt phòng & cọc' => p != PosSellProfile.retail || has('reservations'),
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final perm = Provider.of<PermissionProvider>(context);
    final profile = PosSellSettingsHelper.lastProfile;
    final items = <({
      String label,
      String subtitle,
      IconData icon,
      String module,
      Widget screen
    })>[
      (label: 'Doanh thu', subtitle: 'Theo ngày', icon: Icons.trending_up, module: 'PosReportRevenue', screen: const PosRevenueReportScreen()),
      (label: 'Hàng hóa bán ra', subtitle: 'Mặt hàng', icon: Icons.shopping_cart_outlined, module: 'PosReportSoldGoods', screen: const PosSoldGoodsReportScreen()),
      (label: 'Tồn kho', subtitle: 'Kho hàng', icon: Icons.warehouse_outlined, module: 'PosReportStock', screen: const PosReportsScreen(initialTab: 1, lockTab: true)),
      (label: 'Báo cáo nhập hàng', subtitle: 'Phiếu nhập', icon: Icons.move_to_inbox_outlined, module: 'PosReportPurchases', screen: const PosPurchaseReportScreen()),
      (label: 'VAT đầu vào', subtitle: 'Bảng kê hóa đơn mua vào', icon: Icons.percent, module: 'PosReportPurchases', screen: const PosInputVatReportScreen()),
      (label: 'Phương thức thanh toán', subtitle: 'PTTT', icon: Icons.payments_outlined, module: 'PosReportPayment', screen: const PosPaymentMethodReportScreen()),
      (label: 'Đối soát tiền về', subtitle: 'Tingee / loa MoMo · khớp & không khớp', icon: Icons.fact_check_outlined, module: 'PosReportPayment', screen: const PosPaymentReconcileReportScreen()),
      (label: 'Công nợ', subtitle: 'Phải thu / trả', icon: Icons.account_balance_outlined, module: 'PosReportDebt', screen: const PosDebtCombinedReportScreen()),
      (label: 'Hàng sắp hết hạn', subtitle: 'Lô / HSD', icon: Icons.event_busy_outlined, module: 'PosReportExpiry', screen: const PosReportsScreen(initialTab: 2, lockTab: true)),
      (label: 'Lợi nhuận', subtitle: 'Theo hàng / nhóm / kênh / NV', icon: Icons.stacked_line_chart, module: 'PosReportProfit', screen: const PosProfitReportScreen()),
      (label: 'Chi phí', subtitle: 'Thu / chi', icon: Icons.money_off_outlined, module: 'PosReportExpense', screen: const PosExpenseReportScreen()),
      (label: 'Tổng kết cuối ngày', subtitle: 'Cuối ngày', icon: Icons.nightlight_round, module: 'PosReportEndOfDay', screen: const PosEndOfDayScreen()),
      (label: 'Doanh thu theo nhân viên', subtitle: 'Thu ngân', icon: Icons.badge_outlined, module: 'PosReportStaffRevenue', screen: const PosStaffRevenueReportScreen()),
      (label: 'Hoa hồng nhân viên', subtitle: 'DV / combo', icon: Icons.handshake_outlined, module: 'PosReportStaffCommission', screen: const PosStaffCommissionReportScreen()),
      (label: 'Vận chuyển', subtitle: 'Hãng / thất bại / hoàn / COD', icon: Icons.local_shipping_outlined, module: 'PosShipping', screen: const PosShippingReportScreen()),
      (label: 'Sổ quỹ', subtitle: 'Thu chi · tồn quỹ', icon: Icons.menu_book_outlined, module: 'PosReportCashbook', screen: const PosCashbookReportScreen()),
      (label: 'Kết quả kinh doanh', subtitle: 'P&L', icon: Icons.account_balance, module: 'PosReportPnl', screen: const PosPnlReportScreen()),
      (label: 'Voucher', subtitle: 'Sử dụng', icon: Icons.confirmation_number_outlined, module: 'PosReportVoucher', screen: const PosVoucherUsageReportScreen()),
      (label: 'Bán theo khách', subtitle: 'Doanh thu / nợ KH', icon: Icons.people_outline, module: 'PosReportRevenue', screen: const PosCustomerSalesReportScreen()),
      (label: _bookingReportLabel(profile), subtitle: 'Lịch đặt, cọc, không đến theo kỳ', icon: Icons.event_seat_outlined, module: 'PosBooking', screen: PosReservationReportScreen(
          title: _bookingReportLabel(profile), profile: profile)),
      (label: 'Sức khỏe kho', subtitle: 'Cháy / chậm / chết tồn', icon: Icons.inventory_2_outlined, module: 'PosReportStock', screen: const PosStockHealthReportScreen()),
      (label: 'Nguyên vật liệu', subtitle: 'Dùng theo định lượng · còn đủ mấy ngày · món tốn NVL', icon: Icons.blender_outlined, module: 'PosReportStock', screen: const PosMaterialReportScreen()),
      (label: 'Topping', subtitle: '% ly có topping · topping bán chạy · lãi topping', icon: Icons.bubble_chart_outlined, module: 'PosReportSoldGoods', screen: const PosToppingReportScreen()),
      (label: 'Hóa đơn điện tử', subtitle: 'Xuất, xem lại PDF, gửi, thay thế, hủy, đồng bộ, tải từ hãng', icon: Icons.request_quote_outlined, module: 'PosEInvoice', screen: const PosEInvoiceReportScreen()),
      (label: 'Thuế hộ kinh doanh', subtitle: 'Dưới 1 tỷ / 1–3 tỷ / trên 3 tỷ', icon: Icons.request_quote_outlined, module: 'HkdBooks', screen: const PosHkdBooksScreen()),
      (label: 'Mạng cửa hàng', subtitle: 'Mạng có đủ ổn định để order / in qua mạng', icon: Icons.wifi_tethering, module: 'PosPrinters', screen: const PosNetworkReportScreen()),
      (label: 'Nguy cơ gian lận', subtitle: 'Giảm / hủy sau tạm tính · đá bill · đá món · không in hóa đơn', icon: Icons.policy_outlined, module: 'PosSalesReport', screen: const PosRiskReportScreen()),
      (label: 'Bán offline & kiểm soát', subtitle: 'Đơn bán lúc mất mạng · lịch sử cài app · số HĐ offline', icon: Icons.cloud_off_outlined, module: 'PosSalesReport', screen: const PosOfflineSalesScreen()),
      (label: 'Sổ khách lưu trú', subtitle: 'Khai báo tạm trú', icon: Icons.hotel_outlined, module: 'PosReportStayGuests', screen: const AnalyticsReportViewer(spec: AnalyticsReportSpec.stayGuests)),
      (label: 'Thẻ tập sắp hết hạn', subtitle: profile == PosSellProfile.salon ? 'Gói liệu trình sắp hết hạn — nhắc gia hạn' : 'Gym / spa — nhắc gia hạn', icon: Icons.fitness_center_outlined, module: 'PosReportSessionExpiry', screen: const AnalyticsReportViewer(spec: AnalyticsReportSpec.sessionExpiry)),
    ].where((item) => _fitsIndustry(item.label)).where((item) => PermissionNavigation.canAccessModule(
          item.module,
          allowedModules: auth.user?.allowedModules,
          perm: perm,
          role: auth.user?.role,
        )).toList();
    final header = Material(
      color: Colors.white,
      elevation: 0,
      child: Container(
        height: 56,
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: Color(0xFFE8ECF0))),
        ),
        child: Row(
          children: [
            if (Navigator.of(context).canPop())
              IconButton(
                icon: const Icon(Icons.arrow_back, color: _ink, size: 22),
                onPressed: () => Navigator.maybePop(context),
              ),
            Expanded(
              child: Text(
                tr('Báo cáo POS'),
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: _ink,
                  letterSpacing: -0.3,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    // Material (không phải ColoredBox): mở bằng route riêng không có Scaffold → chữ bị gạch chân vàng.
    return Material(
      color: _pageBg,
      child: Column(
        children: [
          // Nằm trong khung chính (thanh trên đã ghi «Báo cáo POS») → không lặp tiêu đề.
          if (Navigator.of(context).canPop())
            posNeedsTopSafeArea(context)
                ? SafeArea(bottom: false, child: header)
                : header,
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 28),
              children: [
                _PosReportsHubSection(items: items),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Nhóm báo cáo: 23 báo cáo xếp theo việc cần xem (bán hàng / tiền / kho / nhân viên / ngành) —
/// trước đây là một danh sách dài thẻ cao, phải cuộn mãi mới thấy báo cáo cần.
const _hubGroups = <(String, IconData, List<String>)>[
  ('Bán hàng', Icons.point_of_sale_outlined, [
    'Doanh thu', 'Hàng hóa bán ra', 'Topping', 'Bán theo khách', 'Phương thức thanh toán', 'Tổng kết cuối ngày',
    'Voucher', 'Đặt bàn & cọc', 'Đặt lịch & cọc', 'Đặt phòng & cọc', 'Vận chuyển', 'Hóa đơn điện tử',
  ]),
  ('Tài chính', Icons.account_balance_wallet_outlined, [
    'Kết quả kinh doanh', 'Lợi nhuận', 'Chi phí', 'Sổ quỹ', 'Công nợ', 'Đối soát tiền về', 'Thuế hộ kinh doanh', 'VAT đầu vào',
  ]),
  ('Hàng hóa & kho', Icons.inventory_2_outlined, [
    'Tồn kho', 'Sức khỏe kho', 'Nguyên vật liệu', 'Hàng sắp hết hạn', 'Báo cáo nhập hàng',
  ]),
  ('Nhân viên', Icons.badge_outlined, ['Doanh thu theo nhân viên', 'Hoa hồng nhân viên']),
  ('Kiểm soát', Icons.policy_outlined, ['Nguy cơ gian lận', 'Bán offline & kiểm soát']),
  ('Hệ thống', Icons.router_outlined, ['Mạng cửa hàng']),
];

class _PosReportsHubSection extends StatefulWidget {
  const _PosReportsHubSection({required this.items});

  final List<
      ({
        String label,
        String subtitle,
        IconData icon,
        String module,
        Widget screen
      })> items;

  @override
  State<_PosReportsHubSection> createState() => _PosReportsHubSectionState();
}

class _PosReportsHubSectionState extends State<_PosReportsHubSection> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final q = SboxCommandPalette.fold(_q.trim());
    final items = widget.items
        .where((i) => q.isEmpty ||
            SboxCommandPalette.fold(i.label).contains(q) ||
            SboxCommandPalette.fold(i.subtitle).contains(q))
        .toList();
    final used = <String>{};
    final groups = <(String, IconData, List<dynamic>)>[];
    for (final g in _hubGroups) {
      final list = [for (final l in g.$3) ...items.where((i) => i.label == l)];
      used.addAll(list.map((i) => i.label));
      if (list.isNotEmpty) groups.add((g.$1, g.$2, list));
    }
    final rest = items.where((i) => !used.contains(i.label)).toList();
    if (rest.isNotEmpty) groups.add(('Theo ngành', Icons.storefront_outlined, rest));

    return LayoutBuilder(builder: (context, c) {
      final cols = c.maxWidth >= 1100 ? 3 : (c.maxWidth >= 680 ? 2 : 1);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hint: SboxFitHint(tr('Tìm báo cáo (doanh thu, tồn kho, công nợ…)')),
              isDense: true,
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: SboxColors.slate200),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: SboxColors.slate200),
              ),
            ),
            onChanged: (v) => setState(() => _q = v),
          ),
          const SizedBox(height: 14),
          if (groups.isEmpty)
            Padding(
              padding: const EdgeInsets.all(32),
              child: Center(child: Text(tr('Không tìm thấy báo cáo'), style: const TextStyle(color: SboxColors.slate600))),
            ),
          for (final g in groups) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
              child: Row(children: [
                Icon(g.$2, size: 18, color: PosTheme.kiotBlue),
                const SizedBox(width: 8),
                Text(tr(g.$1),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: PosReportsHubScreen._ink)),
                const SizedBox(width: 6),
                Text('${g.$3.length}', style: const TextStyle(fontSize: 12, color: PosReportsHubScreen._muted)),
              ]),
            ),
            if (cols == 1)
              Container(
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE8ECF0)),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(children: [
                  for (var i = 0; i < g.$3.length; i++) ...[
                    if (i > 0) const Divider(height: 1, indent: 60, color: (SboxColors.posApp ? SboxColors.page : Color(0xFFEEF1F4))),
                    _PosReportHubCard(item: g.$3[i], flat: true),
                  ],
                ]),
              )
            else
              Padding(
                padding: const EdgeInsets.only(bottom: 18),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final item in g.$3)
                      SizedBox(
                        width: (c.maxWidth - (cols - 1) * 12) / cols,
                        child: _PosReportHubCard(item: item),
                      ),
                  ],
                ),
              ),
          ],
        ],
      );
    });
  }
}

class _PosReportHubCard extends StatelessWidget {
  const _PosReportHubCard({required this.item, this.flat = false});

  /// Điện thoại: dòng phẳng trong khung nhóm (không bóng / viền riêng).
  final bool flat;

  final ({
    String label,
    String subtitle,
    IconData icon,
    String module,
    Widget screen
  }) item;

  @override
  Widget build(BuildContext context) {
    const color = PosTheme.kiotBlue;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => PosHubScope(
                embeddedInHub: false,
                pushedSubPage: true,
                child: item.screen,
              ),
            ),
          );
        },
        child: Ink(
          padding: flat ? const EdgeInsets.fromLTRB(14, 10, 12, 10) : const EdgeInsets.fromLTRB(16, 16, 14, 16),
          decoration: flat ? const BoxDecoration(color: Colors.white) : BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE8ECF0)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.045),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
              BoxShadow(
                color: color.withOpacity(0.04),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: flat ? 36 : 44,
                height: flat ? 36 : 44,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      color.withOpacity(0.16),
                      color.withOpacity(0.05),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(item.icon, color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr(item.label),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: PosReportsHubScreen._ink,
                        letterSpacing: -0.15,
                        height: 1.25,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      tr(item.subtitle),
                      style: const TextStyle(
                        fontSize: 12,
                        color: PosReportsHubScreen._hint,
                        height: 1.3,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              const Icon(
                Icons.arrow_forward_ios_rounded,
                size: 13,
                color: Color(0xFFB0B7BD),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _payColors = <Color>[
  PosTheme.kiotBlue,
  (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E)),
  SboxColors.violet,
  SboxColors.warningText,
  Color(0xFFBE123C),
  SboxColors.slate600,
];

double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// Giờ từ API là UTC (thường thiếu «Z») → đổi sang giờ máy; trước đây đọc như giờ địa phương nên lệch 7 tiếng.
DateTime? _parseDate(dynamic v) => parseApiUtcDateTime(v);

/// Ngày phiếu thu / chi (`transactionDate`) server lưu sẵn GIỜ VN — không coi là UTC
/// (trước đây sổ quỹ / chi phí hiện lệch +7 giờ: phiếu lúc 14:45 thành 21:45).
DateTime? _parseWallDate(dynamic v) {
  if (v == null) return null;
  final d = DateTime.tryParse(v.toString());
  if (d == null) return null;
  return d.isUtc ? d.toLocal() : d;
}

String _payMethodLabel(dynamic raw) =>
    raw == null || raw.toString().isEmpty ? '' : PaymentMethodType.parse(raw).label;

String _fmtWallDt(dynamic v) {
  final dt = _parseWallDate(v);
  return dt == null ? '' : DateFormat('dd/MM HH:mm').format(dt);
}

String _fmtWallDtYear(dynamic v) {
  final dt = _parseWallDate(v);
  return dt == null ? '' : DateFormat('dd/MM/yyyy HH:mm').format(dt);
}

List<Map<String, dynamic>> _maps(dynamic raw) => ((raw as List?) ?? [])
    .whereType<Map>()
    .map((e) => Map<String, dynamic>.from(e))
    .toList();

/// Lỗi tải (mất mạng / máy chủ lỗi) — trước đây báo cáo vẫn vẽ toàn số 0 như kỳ không bán gì.
String? _loadErrorOf(Map<String, dynamic> res) {
  if (res['isSuccess'] == true) return null;
  final m = '${res['message'] ?? ''}'.trim();
  return m.isEmpty ? 'Không tải được báo cáo' : m;
}

Widget _errorBody(String message, Future<void> Function() onRetry) => ListView(
      children: [
        SizedBox(
          height: 240,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    tr(message),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFB42318)),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(tr('Thử lại')),
                ),
              ],
            ),
          ),
        ),
      ],
    );

Widget _loadingBody() => ListView(
      children: const [
        SizedBox(
          height: 240,
          child: Center(
            child: CircularProgressIndicator(color: PosTheme.kiotBlue),
          ),
        ),
      ],
    );

String _fmtDt(dynamic v) {
  final dt = _parseDate(v);
  if (dt == null) return '';
  return DateFormat('dd/MM HH:mm').format(dt.toLocal());
}

/// Ngày giờ đủ năm cho file Excel (kỳ dài / qua năm không lẫn ngày).
String _fmtDtYear(dynamic v) {
  final dt = _parseDate(v);
  return dt == null ? '' : DateFormat('dd/MM/yyyy HH:mm').format(dt.toLocal());
}

/// Ngày kinh doanh (máy chủ trả ngày theo lịch, không múi giờ) cho file Excel.
String _fmtDay(dynamic v) {
  final dt = _parseWallDate(v);
  return dt == null ? '' : DateFormat('dd/MM/yyyy').format(dt);
}

const _invoiceExcelHeaders = [
  'Mã HĐ',
  'Ngày',
  'Khách',
  'PTTT',
  'NV',
  'Voucher',
  'Tạm tính',
  'CK',
  'VAT',
  'Tổng',
  'Đã thu',
];

List<List<dynamic>> _invoiceExcelRows(List<Map<String, dynamic>> orders) => [
      for (final e in orders)
        [
          e['orderNo'] ?? '',
          _fmtDtYear(e['saleDate'] ?? e['createdAt']),
          e['customerName'] ?? '',
          posPaymentLabelOf(e),
          e['soldByName'] ?? e['soldBy'] ?? e['createdBy'] ?? '',
          e['voucherCode'] ?? '',
          _n(e['subTotal']),
          _n(e['discount']),
          _n(e['vatAmount']),
          _n(e['total']),
          _n(e['paidAmount']),
        ],
    ];

Future<(int total, List<Map<String, dynamic>> items)> _fetchSalesOrders(
  ApiService api, {
  required DateTime? from,
  required DateTime? to,
  String? soldBy,
  String? staffKey,
  String? paymentMethod,
  String? customerId,
  String? productId,
  String? voucherCode,
  bool hasVoucher = false,
  int pageSize = 40,
  int page = 1,
}) async {
  final or = await api.getPosSalesReportOrders(
    from: from,
    to: to,
    page: page,
    pageSize: pageSize,
    soldBy: soldBy,
    staffKey: staffKey,
    paymentMethod: paymentMethod,
    customerId: customerId,
    productId: productId,
    voucherCode: voucherCode,
    hasVoucher: hasVoucher ? true : null,
  );
  if (or['isSuccess'] == true && or['data'] is Map) {
    final d = Map<String, dynamic>.from(or['data'] as Map);
    return (_n(d['total']).toInt(), _maps(d['items']));
  }
  return (0, <Map<String, dynamic>>[]);
}

/// Mọi hóa đơn của bộ lọc cho file Excel (trang 200, tối đa 50 trang) — màn chỉ tải trang đầu nên trước đây file
/// Excel của PTTT / voucher / doanh thu chỉ có 30–40 hóa đơn đầu.
Future<(int total, List<Map<String, dynamic>> items)> _fetchAllSalesOrders(
  ApiService api, {
  required DateTime? from,
  required DateTime? to,
  String? paymentMethod,
  String? voucherCode,
  bool hasVoucher = false,
}) async {
  final all = <Map<String, dynamic>>[];
  var total = 0;
  for (var page = 1; page <= 50; page++) {
    final r = await _fetchSalesOrders(api,
        from: from,
        to: to,
        paymentMethod: paymentMethod,
        voucherCode: voucherCode,
        hasVoucher: hasVoucher,
        pageSize: 200,
        page: page);
    total = r.$1;
    all.addAll(r.$2);
    if (r.$2.length < 200 || all.length >= total) break;
  }
  return (total, all);
}

/// Dòng tổng của bảng hóa đơn (đúng thứ tự / số cột của [_invoiceExcelHeaders]).
List<dynamic> _invoiceExcelTotalRow(List<Map<String, dynamic>> orders) {
  double sum(String k) => orders.fold<double>(0, (a, e) => a + _n(e[k]));
  return ['Tổng cộng', '', '', '', '', '', sum('subTotal'), sum('discount'), sum('vatAmount'), sum('total'), sum('paidAmount')];
}

/// Bảng hóa đơn cho Excel: các dòng + dòng tổng (khi có hóa đơn).
List<List<dynamic>> _invoiceExcelRowsWithTotal(List<Map<String, dynamic>> orders) =>
    [..._invoiceExcelRows(orders), if (orders.isNotEmpty) _invoiceExcelTotalRow(orders)];

/// Ghi chú khi kỳ có nhiều hóa đơn hơn số tải được.
String? _invoiceTruncatedLine(int total, int loaded) =>
    total > loaded ? 'Chỉ xuất $loaded / $total hóa đơn đầu — thu hẹp kỳ để xuất đủ' : null;

final _excelMoney = NumberFormat('#,##0', 'vi_VN');

/// Bộ lọc hàng đang áp (ghi vào file Excel; mặc định = không ghi).
String? _goodsFilterLabel(PosGoodsReportFilter f) {
  final parts = <String>[
    if (!(f.includeGoods && f.includeService && f.includeCombo))
      [
        if (f.includeGoods) 'Hàng hóa',
        if (f.includeService) 'Dịch vụ',
        if (f.includeCombo) 'Combo - Đóng gói',
      ].join(', '),
    if (f.activeOnly && !f.inactiveOnly) 'Đang kinh doanh',
    if (f.inactiveOnly && !f.activeOnly) 'Ngừng kinh doanh',
    switch (f.inventoryStatus) {
      PosGoodsInventoryFilter.belowMin => 'Dưới định mức tồn',
      PosGoodsInventoryFilter.aboveMin => 'Vượt định mức tồn',
      PosGoodsInventoryFilter.inStock => 'Còn hàng trong kho',
      PosGoodsInventoryFilter.outOfStock => 'Hết hàng trong kho',
      PosGoodsInventoryFilter.all => '',
    },
  ]..removeWhere((e) => e.isEmpty);
  return parts.isEmpty ? null : parts.join(' · ');
}

/// Dòng tóm tắt tiền trong file Excel («Doanh thu: 1.234.000») — trước đây in số thô «1234000.0».
String _moneyLine(String label, dynamic v) => '$label: ${_excelMoney.format(_n(v))}';

// ─── Biểu đồ đầu báo cáo (SBOX) ─────────────────────────────────────

/// Gộp danh sách theo ngày → (nhãn dd/MM, tổng) theo thứ tự ngày.
({List<String> labels, List<double> values}) _sumByDay(
  List<Map<String, dynamic>> items,
  String dateKey,
  double Function(Map<String, dynamic> e) valueOf,
) {
  final map = <DateTime, double>{};
  for (final e in items) {
    final d = dateKey == 'transactionDate' ? _parseWallDate(e[dateKey]) : _parseDate(e[dateKey]);
    if (d == null) continue;
    final l = d.isUtc ? d.toLocal() : d;
    final k = DateTime(l.year, l.month, l.day);
    map[k] = (map[k] ?? 0) + valueOf(e);
  }
  final keys = map.keys.toList()..sort();
  return (labels: [for (final k in keys) sboxDayLabel(k)], values: [for (final k in keys) map[k]!]);
}

/// Mọi phiếu của kỳ cho file Excel sổ quỹ / chi phí (màn chỉ nhận 80 phiếu mới nhất).
/// null khi không tải được (máy chủ cũ / mất mạng) → dùng danh sách trên màn và ghi chú trong file.
Future<List<Map<String, dynamic>>?> _fetchAllCashItems(ApiService api, String path, PosKiotTimeFilterState time) async {
  final res = await api.getReportJson(path, query: {
    if (time.from != null) 'from': time.from!.toIso8601String(),
    if (time.to != null) 'to': time.to!.toIso8601String(),
    'itemLimit': '20000',
  });
  if (res['isSuccess'] != true || res['data'] is! Map) return null;
  final d = res['data'] as Map;
  if (d['itemsTruncated'] == true) return null;
  return _maps(d['items']);
}

/// Chi theo ngày trên toàn kỳ từ `byDay` (ngày × khoản mục) của máy chủ; null nếu máy chủ cũ chưa có.
({List<String> labels, List<double> values})? _expenseByDay(Map<String, dynamic>? data, String? category) {
  final raw = data?['byDay'];
  if (raw is! List) return null;
  final map = <DateTime, double>{};
  for (final e in _maps(raw)) {
    if (category != null && (e['category']?.toString() ?? 'Khác') != category) continue;
    final d = _parseWallDate(e['date']);
    if (d == null) continue;
    final k = DateTime(d.year, d.month, d.day);
    map[k] = (map[k] ?? 0) + _n(e['total']);
  }
  final keys = map.keys.toList()..sort();
  return (labels: [for (final k in keys) sboxDayLabel(k)], values: [for (final k in keys) map[k]!]);
}

/// Tóm tắt bán hàng kỳ trước (để tính % so sánh). null nếu kỳ «Toàn thời gian».
Future<Map<String, dynamic>?> _prevSalesSummary(ApiService api, PosKiotTimeFilterState time) async {
  final prev = sboxPreviousRange(time.from, time.to);
  if (prev == null) return null;
  final r = await api.getPosSalesReportSummary(from: prev.$1, to: prev.$2);
  return r['isSuccess'] == true && r['data'] is Map ? Map<String, dynamic>.from(r['data'] as Map) : null;
}

const _vsPrev = 'kỳ trước';

// ─── Bấm thẻ số liệu → bảng chi tiết (cùng nguồn dữ liệu với thẻ để tổng khớp) ───

void _kpiSheet(
  BuildContext context,
  String title,
  List<ReportBreakdownRow> rows, {
  String? subtitle,
  String Function(num v)? format,
  String? actionLabel,
  VoidCallback? onAction,
}) =>
    unawaited(showReportBreakdownSheet(
      context,
      title: title,
      subtitle: subtitle,
      rows: rows,
      valueFormat: format ?? SboxFmt.money,
      actionLabel: actionLabel,
      onAction: onAction,
    ));

/// Ngày kinh doanh (yyyy-MM-dd từ API, không múi giờ) → [đầu ngày, cuối ngày] để mở hóa đơn của ngày đó.
(DateTime, DateTime)? _bizDayRange(dynamic iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  if (d == null) return null;
  return (DateTime(d.year, d.month, d.day), DateTime(d.year, d.month, d.day, 23, 59, 59));
}

/// Dòng theo ngày (giữ thứ tự ngày, không xếp theo giá trị).
List<ReportBreakdownRow> _dayRows(
  List<Map<String, dynamic>> days,
  double Function(Map<String, dynamic> d) valueOf, {
  String Function(Map<String, dynamic> d)? captionOf,
  String Function(Map<String, dynamic> d)? valueTextOf,
  void Function(Map<String, dynamic> d)? onTap,
}) =>
    [
      for (final d in days)
        ReportBreakdownRow(
          label: sboxDayLabel(d['date']),
          value: valueOf(d),
          caption: captionOf?.call(d),
          valueText: valueTextOf?.call(d),
          onTap: onTap == null ? null : () => onTap(d),
        ),
    ];

String _countFmt(num v, String unit) => '${SboxFmt.number(v)} $unit';

/// Dòng trong bảng chi tiết đổi bộ lọc của màn → đóng bảng trước để thấy kết quả lọc.
VoidCallback _closeSheetThen(BuildContext context, VoidCallback f) => () {
      Navigator.of(context).pop();
      f();
    };

// ─── Chip bấm ra chi tiết («số này từ đâu ra») ──────────────────────
// Endpoint /api/pos/reports/drill-split/* lọc y hệt endpoint tổng của từng báo cáo; tổng (`sum…`) tính trên toàn bộ,
// danh sách tối đa 500 dòng.

const _drillMax = 500;

Map<String, String> _drillQ(PosKiotTimeFilterState t, [Map<String, String?> extra = const {}]) => {
      if (t.from != null) 'from': t.from!.toIso8601String(),
      if (t.to != null) 'to': t.to!.toIso8601String(),
      for (final e in extra.entries)
        if (e.value != null && e.value!.isNotEmpty) e.key: e.value!,
    };

Future<Map<String, dynamic>> _drillGet(String path, Map<String, String> q) async {
  final r = await ApiService().getReportJson('/api/pos/reports/drill-split/$path', query: q);
  if (r['isSuccess'] == true && r['data'] is Map) return Map<String, dynamic>.from(r['data'] as Map);
  final m = '${r['message'] ?? ''}'.trim();
  throw Exception(m.isEmpty ? 'Không tải được dữ liệu' : m);
}

class _Drill {
  const _Drill(this.rows, {this.total, this.footer, this.countLabel, this.note});
  final List<ReportDrillRow> rows;
  final String? total;
  final String? footer;
  final String? countLabel;
  final String? note;
}

String? _drillFooter(Map<String, dynamic> d, int shown) {
  final c = _n(d['count']).toInt();
  return d['truncated'] == true || c > shown
      ? 'Hiện $shown dòng đầu trên tổng ${SboxFmt.number(c)} dòng · số tổng tính trên toàn bộ'
      : null;
}

String? _joinNotes(List<String?> parts) {
  final s = parts.whereType<String>().where((e) => e.trim().isNotEmpty).join('\n');
  return s.isEmpty ? null : s;
}

/// Tải chi tiết (vòng quay giữa màn) rồi mở sheet — tải trước để dòng tổng là tổng thật từ máy chủ.
Future<void> _openDrill(
  BuildContext context, {
  required String title,
  String? subtitle,
  String? note,
  required Future<_Drill> Function() fetch,
  String emptyText = 'Không có dữ liệu',
}) async {
  final nav = Navigator.of(context, rootNavigator: true);
  var open = true;
  unawaited(showDialog<void>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  ).whenComplete(() => open = false));
  _Drill? d;
  String? err;
  try {
    d = await fetch();
  } catch (e) {
    err = AppErrorUtils.userMessage(e);
  }
  // Người dùng bấm quay lại khi đang tải → bỏ, không mở sheet.
  if (!open) return;
  nav.pop();
  if (!context.mounted) return;
  if (d == null) {
    NotificationOverlayManager().showError(title: tr('Không tải được chi tiết'), message: tr(err ?? ''));
    return;
  }
  await showReportDrillSheet(
    context,
    title: title,
    subtitle: subtitle,
    note: _joinNotes([note, d.note]),
    rows: d.rows,
    total: d.total,
    countLabel: d.countLabel,
    footer: d.footer,
    emptyText: emptyText,
  );
}

ReportDrillRow _drillOrderRow(BuildContext context, Map<String, dynamic> e, String trailing,
        {String? extra, Color? color}) =>
    ReportDrillRow(
      title: '${e['orderNo'] ?? '—'}',
      subtitle: [
        _fmtDt(e['saleDate'] ?? e['createdAt']),
        '${e['customerName'] ?? ''}'.trim(),
        '${e['soldByName'] ?? ''}'.trim(),
        if (extra != null) extra,
      ].where((s) => s.isNotEmpty).join(' · '),
      trailing: trailing,
      trailingColor: color,
      icon: Icons.receipt_long_outlined,
      onTap: () => unawaited(PosReportOpen.sale(context, '${e['id'] ?? e['Id'] ?? ''}')),
    );

/// Đơn bán của một chip. [measure]: total (doanh thu chưa VAT), vat, inclVat, paid, discount, voucher, grand
/// (gồm VAT + phụ thu + phí giao), cogs, profit, margin. [path]: orders (bán hàng) / pnl-orders / voucher-orders.
Future<_Drill> _drillOrders(
  BuildContext context,
  PosKiotTimeFilterState t,
  String measure, {
  String path = 'orders',
  Map<String, String?> extra = const {},
}) async {
  final withCogs = const {'cogs', 'profit', 'margin'}.contains(measure);
  final d = await _drillGet(
      path,
      _drillQ(t, {
        ...extra,
        if (withCogs) 'withCogs': 'true',
        if (measure == 'discount') 'onlyDiscount': 'true',
        'sort': switch (measure) {
          'discount' => 'discount',
          'voucher' => 'voucher',
          'vat' => 'vat',
          _ => null,
        },
        'limit': '$_drillMax',
      }));
  final items = _maps(d['items']);
  if (!context.mounted) return const _Drill([]);
  // Không có quyền xem giá vốn → máy chủ bỏ trường cogs / profit.
  final masked = withCogs && d['sumCogs'] == null;
  double valueOf(Map<String, dynamic> e) => switch (measure) {
        'vat' => _n(e['vatAmount']),
        'inclVat' => _n(e['total']) + _n(e['vatAmount']),
        'paid' => _n(e['paidAmount']),
        'discount' => _n(e['discount']),
        'voucher' => _n(e['voucherDiscount']),
        'grand' => _n(e['grandTotal']),
        'cogs' => masked ? _n(e['total']) : _n(e['cogs']),
        'profit' => masked ? _n(e['total']) : _n(e['profit']),
        _ => _n(e['total']),
      };
  final sumTotal = _n(d['sumTotal']);
  final sum = switch (measure) {
    'vat' => _n(d['sumVat']),
    'inclVat' => sumTotal + _n(d['sumVat']),
    'paid' => _n(d['sumPaid']),
    'discount' => _n(d['sumDiscount']),
    'voucher' => _n(d['sumVoucherDiscount']),
    'grand' => _n(d['sumGrandTotal']),
    'cogs' => masked ? sumTotal : _n(d['sumCogs']),
    'profit' => masked ? sumTotal : _n(d['sumProfit']),
    _ => sumTotal,
  };
  String? extraOf(Map<String, dynamic> e) {
    if ((measure == 'cogs' || measure == 'profit') && !masked) {
      return 'DT ${SboxFmt.money(_n(e['total']))}${measure == 'profit' ? ' · GV ${SboxFmt.money(_n(e['cogs']))}' : ''}';
    }
    if (measure == 'voucher' || measure == 'grand') return '${e['voucherCode'] ?? ''}';
    if (measure == 'inclVat') return 'VAT ${SboxFmt.money(_n(e['vatAmount']))}';
    return null;
  }

  final rows = <ReportDrillRow>[
    for (final e in items)
      if (measure == 'margin' && !masked)
        _drillOrderRow(
          context,
          e,
          _n(e['total']) != 0 ? SboxFmt.pct(_n(e['profit']) / _n(e['total']) * 100) : '—',
          extra: 'DT ${SboxFmt.money(_n(e['total']))} · LN ${SboxFmt.money(_n(e['profit']))}',
        )
      else
        _drillOrderRow(
          context,
          e,
          SboxFmt.money(measure == 'margin' ? _n(e['total']) : valueOf(e)),
          extra: extraOf(e),
          color: measure == 'profit' && !masked && _n(e['profit']) < 0 ? SboxColors.dangerText : null,
        ),
  ];
  final sumProfit = _n(d['sumProfit']);
  return _Drill(
    rows,
    countLabel: SboxFmt.number(_n(d['count'])),
    footer: _drillFooter(d, items.length),
    total: measure == 'margin'
        ? (masked || sumTotal == 0
            ? 'Tổng doanh thu ${SboxFmt.money(sumTotal)}'
            : 'LN ${SboxFmt.money(sumProfit)} / DT ${SboxFmt.money(sumTotal)} = ${SboxFmt.pct(sumProfit / sumTotal * 100)}')
        : 'Tổng ${SboxFmt.money(sum)}',
    note: masked ? 'Tài khoản không có quyền xem giá vốn — chỉ hiện doanh thu từng đơn' : null,
  );
}

/// Phiếu khách trả hàng theo ngày trả (cùng nguồn thẻ «Hoàn trả» của báo cáo bán hàng).
Future<_Drill> _drillRefunds(BuildContext context, PosKiotTimeFilterState t) async {
  final d = await _drillGet('refunds', _drillQ(t));
  final items = _maps(d['items']);
  if (!context.mounted) return const _Drill([]);
  return _Drill(
    [
      for (final e in items)
        ReportDrillRow(
          title: '${e['returnNo'] ?? '—'}',
          subtitle: [
            if ('${e['orderNo'] ?? ''}'.isNotEmpty) 'Đơn ${e['orderNo']}',
            '${e['customerName'] ?? ''}'.trim(),
            _fmtDt(e['returnedAt']),
          ].where((s) => s.isNotEmpty).join(' · '),
          trailing: SboxFmt.money(_n(e['refund'])),
          trailingColor: SboxColors.dangerText,
          icon: Icons.assignment_return_outlined,
          onTap: () => unawaited(PosReportOpen.sale(context, '${e['orderId'] ?? ''}')),
        ),
    ],
    countLabel: SboxFmt.number(_n(d['count'])),
    footer: _drillFooter(d, items.length),
    total: 'Tổng hoàn ${SboxFmt.money(_n(d['sumRefund']))}',
    note: 'Tính theo ngày khách trả hàng (đơn gốc có thể bán ở kỳ khác). Bấm phiếu để mở hóa đơn gốc.',
  );
}

ReportDrillRow _drillCashRow(BuildContext context, Map<String, dynamic> e) {
  final income = '${e['type']}'.toLowerCase() == 'income';
  final code = '${e['transactionCode'] ?? ''}'.trim();
  return ReportDrillRow(
    title: code.isEmpty ? (income ? 'Phiếu thu' : 'Phiếu chi') : code,
    subtitle: [
      '${e['description'] ?? ''}'.trim(),
      '${e['category'] ?? ''}'.trim(),
      _payMethodLabel(e['paymentMethod']),
      _fmtWallDt(e['transactionDate']),
    ].where((s) => s.isNotEmpty).join(' · '),
    trailing: '${income ? '+' : '−'}${SboxFmt.money(_n(e['amount']))}',
    trailingColor: income ? SboxColors.successText : SboxColors.dangerText,
    icon: income ? Icons.south_west_rounded : Icons.north_east_rounded,
    onTap: () => unawaited(PosReportOpen.cashTx(context, e)),
  );
}

/// Phiếu thu / chi. [path]: cash (sổ quỹ), expenses (báo cáo chi phí), sale-receipts (thu khi bán / thu nợ).
Future<(_Drill, Map<String, dynamic>)> _drillCashRaw(
    BuildContext context, PosKiotTimeFilterState t, String path, Map<String, String?> extra) async {
  final d = await _drillGet(path, _drillQ(t, extra));
  final items = _maps(d['items']);
  if (!context.mounted) return (const _Drill([]), d);
  return (
    _Drill(
      [for (final e in items) _drillCashRow(context, e)],
      countLabel: SboxFmt.number(_n(d['count'])),
      footer: _drillFooter(d, items.length),
      total: 'Tổng ${SboxFmt.money(_n(d['sumAmount']))}',
    ),
    d,
  );
}

Future<_Drill> _drillCash(BuildContext context, PosKiotTimeFilterState t, String path,
        [Map<String, String?> extra = const {}]) async =>
    (await _drillCashRaw(context, t, path, extra)).$1;

/// «Đã thu khi bán»: quản lý → phiếu thu bán hàng trong kỳ (như sales/summary); nhân viên, hoặc kỳ không có phiếu thu
/// → tiền đã trả trên từng hóa đơn (sales/summary cũng tính như vậy trong trường hợp này).
Future<_Drill> _drillSalePaid(BuildContext context, PosKiotTimeFilterState t, {String? method}) async {
  final (drill, d) = await _drillCashRaw(context, t, 'sale-receipts', {'kind': 'sale', 'paymentMethod': method});
  if (d['mode'] != 'orders' && _n(d['count']) > 0) {
    return _Drill(drill.rows,
        countLabel: drill.countLabel,
        footer: drill.footer,
        total: drill.total,
        note: 'Phiếu thu bán hàng trong kỳ (chưa gồm thu nợ khách). Bấm phiếu để xem phiếu / hóa đơn gốc.');
  }
  if (method == null) {
    if (!context.mounted) return drill;
    final o = await _drillOrders(context, t, 'paid');
    return _Drill(o.rows,
        countLabel: o.countLabel,
        footer: o.footer,
        total: o.total,
        note: 'Tính theo tiền đã trả trên từng hóa đơn hoàn thành trong kỳ.');
  }
  final (total, orders) =
      await _fetchSalesOrders(ApiService(), from: t.from, to: t.to, paymentMethod: method, pageSize: 200);
  if (!context.mounted) return drill;
  return _Drill(
    [for (final e in orders) _drillOrderRow(context, e, SboxFmt.money(_n(e['paidAmount'])))],
    countLabel: SboxFmt.number(total),
    footer: total > orders.length ? 'Hiện ${orders.length} hóa đơn đầu trên tổng $total' : null,
    total: 'Tổng ${SboxFmt.money(orders.fold<double>(0, (a, e) => a + _n(e['paidAmount'])))}',
    note: 'Tính theo tiền đã trả trên từng hóa đơn có phương thức «$method».',
  );
}

/// Kỳ trước (chip so sánh): ghi số kỳ trước vào ghi chú; danh sách vẫn là của kỳ này.
String? _prevNote(Map<String, dynamic>? prev, String key, {bool money = true}) => prev == null
    ? null
    : 'Kỳ trước: ${money ? SboxFmt.money(_n(prev[key])) : SboxFmt.number(_n(prev[key]))}. Danh sách dưới đây là của kỳ này.';

/// Doanh thu — không gộp lợi nhuận / PTTT / nhân viên.
class PosRevenueReportScreen extends StatefulWidget {
  const PosRevenueReportScreen({super.key});

  @override
  State<PosRevenueReportScreen> createState() => _PosRevenueReportScreenState();
}

class _PosRevenueReportScreenState extends State<PosRevenueReportScreen> {
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisWeek);
  bool _loading = true;
  bool _exporting = false;
  Map<String, dynamic>? _data;
  String? _error;
  Map<String, dynamic>? _prev;
  List<Map<String, dynamic>> _orders = [];
  int _orderTotal = 0;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // Đổi kỳ khi lần tải trước chưa xong: chỉ lần tải mới nhất được ghi (trước đây kết quả kỳ cũ về sau đè kỳ mới).
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final prevF = _prevSalesSummary(_api, _time);
    final res = await _api.getPosSalesReportSummary(from: _time.from, to: _time.to);
    final prev = await prevF;
    final or = await _api.getPosSalesReportOrders(
      from: _time.from,
      to: _time.to,
      page: 1,
      pageSize: 30,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _prev = prev;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (or['isSuccess'] == true && or['data'] is Map) {
        final d = Map<String, dynamic>.from(or['data'] as Map);
        _orderTotal = _n(d['total']).toInt();
        _orders = _maps(d['items']);
      } else {
        _orderTotal = 0;
        _orders = [];
      }
    });
  }

  Future<void> _exportExcel() async {
    if (_exporting) return;
    // Chọn / sắp xếp cột trước (nhớ chung với tab Bán hàng của Báo cáo POS).
    final columns = await ExcelColumnChooser.chooseKeys(
      context,
      prefKey: 'bao_cao_doanh_thu_pos_server',
      defs: posSalesExcelColumns,
    );
    if (columns == null || !mounted) return;
    setState(() => _exporting = true);
    try {
      final ok = await PosReportExport.serverExcel(
        context: context,
        filePrefix: 'POS_DoanhThu',
        successMessage: 'Đã xuất Excel từng hóa đơn',
        fetch: () => _api.exportPosSalesReportExcel(
          from: _time.from,
          to: _time.to,
          columns: columns,
        ),
      );
      if (ok || !mounted) return;
      final d = _data;
      if (d == null) return;
      // Dự phòng khi máy chủ không xuất được: lấy đủ hóa đơn của kỳ (trước đây chỉ 30 hóa đơn trên màn).
      final all = await _fetchAllSalesOrders(_api, from: _time.from, to: _time.to);
      if (!mounted) return;
      await PosReportExport.excel(
        context: context,
        title: 'Báo cáo doanh thu',
        sheetName: 'Doanh thu',
        filePrefix: 'POS_DoanhThu',
        periodLabel: _time.exportLabel,
        headers: _invoiceExcelHeaders,
        rows: _invoiceExcelRowsWithTotal(all.$2),
        summaryLines: [
          'Cửa hàng: ${d['storeName'] ?? ''}',
          _moneyLine('DT chưa VAT', d['totalRevenue']),
          _moneyLine('VAT', d['totalVat']),
          'Số HĐ: ${all.$1}',
          if (_invoiceTruncatedLine(all.$1, all.$2.length) case final t?) t,
        ],
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _openSale(Map<String, dynamic> e) {
    final id = '${e['id'] ?? e['Id'] ?? ''}';
    unawaited(PosReportOpen.sale(context, id));
  }

  void _openAllSales({String? soldBy, String? soldByLabel, String? paymentMethod}) {
    unawaited(PosReportOpen.sales(
      context,
      from: _time.from,
      to: _time.to,
      soldBy: soldBy,
      soldByLabel: soldByLabel,
      paymentMethod: paymentMethod,
    ));
  }

  /// Bấm chip / ô số → các đơn / phiếu làm ra số đó.
  void _drillTile(String kind) {
    final t = _time;
    final prev = _prev;
    final (String title, String? note, Future<_Drill> Function() fetch) = switch (kind) {
      'orders' => (
          'Số hóa đơn',
          _joinNotes(['Hóa đơn hoàn thành trong kỳ (theo ngày bán).', _prevNote(prev, 'orderCount', money: false)]),
          () => _drillOrders(context, t, 'total'),
        ),
      'paid' => ('Đã thu khi bán', _prevNote(prev, 'totalPaid'), () => _drillSalePaid(context, t)),
      'debt' => (
          'Thu nợ khách',
          'Phiếu thu nợ khách trong kỳ (theo ngày phiếu).',
          () => _drillCash(context, t, 'sale-receipts', {'kind': 'debt'}),
        ),
      'refund' => ('Hoàn trả', _prevNote(prev, 'totalRefund'), () => _drillRefunds(context, t)),
      'vat' => ('VAT', 'VAT từng hóa đơn trong kỳ, xếp theo VAT giảm dần.', () => _drillOrders(context, t, 'vat')),
      'inclVat' => (
          'Doanh thu gồm VAT',
          'Doanh thu chưa VAT + VAT của từng hóa đơn.',
          () => _drillOrders(context, t, 'inclVat'),
        ),
      'discount' => (
          'Giảm giá',
          'Giảm giá = giảm từng dòng + giảm cả đơn + voucher + đổi điểm. Chỉ liệt kê hóa đơn có giảm giá.',
          () => _drillOrders(context, t, 'discount'),
        ),
      _ => (
          'Doanh thu (chưa VAT)',
          _joinNotes(['Tiền hàng từng hóa đơn hoàn thành (đã trừ giảm giá, hàng trả; chưa VAT).', _prevNote(prev, 'totalRevenue')]),
          () => _drillOrders(context, t, 'total'),
        ),
    };
    unawaited(_openDrill(context, title: title, subtitle: t.displayLabel, note: note, fetch: fetch));
  }

  @override
  Widget build(BuildContext context) {
    final storeName = _data?['storeName']?.toString() ?? '';
    final revenue = _n(_data?['totalRevenue']);
    final vat = _n(_data?['totalVat']);
    final revenueInclVat = _n(_data?['totalRevenueInclVat']);
    final byDay = _maps(_data?['profitByDay']).isNotEmpty ? _maps(_data?['profitByDay']) : _maps(_data?['byDay']);
    final byPay = _maps(_data?['byPayment']);
    final staff = _maps(_data?['topEmployees']);
    final hasPrev = _prev != null;
    final period = _time.displayLabel;
    void openDay(Map<String, dynamic> d) {
      final r = _bizDayRange(d['date']);
      if (r != null) unawaited(PosReportOpen.sales(context, from: r.$1, to: r.$2));
    }

    void revenueSheet() => _kpiSheet(
          context,
          'Doanh thu theo ngày',
          _dayRows(byDay, (d) => _n(d['revenue'] ?? d['total']),
              captionOf: (d) => '${_n(d['count']).toInt()} hóa đơn', onTap: openDay),
          subtitle: period,
          actionLabel: 'Xem hóa đơn trong kỳ',
          onAction: _openAllSales,
        );
    void ordersSheet() => _kpiSheet(
          context,
          'Số hóa đơn theo nhân viên',
          [
            for (final p in staff)
              ReportBreakdownRow(
                label: '${p['displayName'] ?? p['soldBy'] ?? '—'}',
                value: _n(p['orderCount']),
                caption: SboxFmt.money(_n(p['revenue'])),
                onTap: () => _openAllSales(soldBy: '${p['soldBy'] ?? ''}', soldByLabel: p['displayName']?.toString()),
              ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: period,
          format: (v) => _countFmt(v, 'HĐ'),
          actionLabel: 'Xem hóa đơn trong kỳ',
          onAction: _openAllSales,
        );
    void paidSheet() => _kpiSheet(
          context,
          'Đã thu theo phương thức',
          [
            for (final p in byPay)
              ReportBreakdownRow(
                label: '${p['paymentMethod'] ?? p['method'] ?? 'Khác'}',
                value: _n(p['total']),
                caption: '${_n(p['count']).toInt()} giao dịch',
                onTap: () => _openAllSales(paymentMethod: '${p['paymentMethod'] ?? p['method'] ?? ''}'),
              ),
          ],
          subtitle: period,
        );
    // Hoàn trả: không có danh sách phiếu trả trong dữ liệu doanh thu → mở lịch sử trả hàng cùng kỳ.
    void openRefunds() => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => PosCancelReturnHistoryScreen(
            initialFrom: _time.from,
            initialTo: _time.to,
            returnsOnly: true,
          ),
        ));
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Doanh thu (chưa VAT)', value: SboxFmt.money(revenue), icon: Icons.payments_outlined,
            current: revenue, previous: hasPrev ? _n(_prev!['totalRevenue']) : null, compareLabel: _vsPrev,
            onTap: revenueSheet),
        SboxKpi(label: 'Số hóa đơn', value: SboxFmt.number(_n(_data?['orderCount'])), icon: Icons.receipt_long_outlined, tone: SboxTone.violet,
            current: _n(_data?['orderCount']), previous: hasPrev ? _n(_prev!['orderCount']) : null, compareLabel: _vsPrev,
            onTap: ordersSheet),
        SboxKpi(label: 'Đã thu khi bán', value: SboxFmt.money(_n(_data?['totalPaid'])), icon: Icons.account_balance_wallet_outlined, tone: SboxTone.success,
            current: _n(_data?['totalPaid']), previous: hasPrev ? _n(_prev!['totalPaid']) : null, compareLabel: _vsPrev,
            onTap: paidSheet),
        SboxKpi(label: 'Hoàn trả', value: SboxFmt.money(_n(_data?['totalRefund'])), icon: Icons.assignment_return_outlined, tone: SboxTone.warning,
            current: _n(_data?['totalRefund']), previous: hasPrev ? _n(_prev!['totalRefund']) : null, higherIsBetter: false, compareLabel: _vsPrev,
            onTap: openRefunds),
      ],
      charts: [
        SboxChartCard(
          title: 'Doanh thu theo ngày',
          subtitle: _time.displayLabel,
          onMore: revenueSheet,
          child: SboxBarChart(
            labels: [for (final d in byDay) sboxDayLabel(d['date'])],
            series: [SboxSeries(name: 'Doanh thu', values: [for (final d in byDay) _n(d['revenue'] ?? d['total'])])],
            onTapIndex: (i) => openDay(byDay[i]),
          ),
        ),
        SboxChartCard(
          title: 'Theo phương thức thanh toán',
          child: SboxDonutChart(
            centerValue: SboxFmt.compact(_n(_data?['totalPaid'])),
            centerLabel: 'Đã thu',
            slices: [for (final p in byPay) SboxSlice('${p['paymentMethod'] ?? p['method'] ?? 'Khác'}', _n(p['total']))],
          ),
        ),
      ],
    );

    return PosReportMobileScaffold(
      title: 'Doanh thu',
      exportModule: 'PosReportRevenue',
      time: _time,
      pngKey: _pngKey,
      onExportExcel: _exporting ? null : () => unawaited(_exportExcel()),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_DoanhThu',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                // Khớp với sổ quỹ: «Đã thu khi bán» chưa gồm thu nợ và hoàn trả nên trước đây hai màn lệch số.
                // «− Hoàn trả» = tiền đã trả lại khách (refundPaid, máy chủ mới) — khớp «Thực nhận»; máy chủ cũ
                // chưa có trường này thì dùng giá trị hàng trả như trước.
                // «+ COD hãng trả»: tiền thu hộ hãng vận chuyển chuyển về trong kỳ (đã cộng vào «Thực nhận»).
                if (_n(_data?['debtCollected']) > 0 ||
                    _n(_data?['codCollected']) > 0 ||
                    _n(_data?['refundPaid'] ?? _data?['totalRefund']) > 0)
                  Builder(builder: (context) {
                    final hasCod = _n(_data?['codCollected']) > 0;
                    final refundIdx = hasCod ? 3 : 2;
                    return PosReportCard(
                      title: 'Đối chiếu sổ quỹ',
                      subtitle: _time.displayLabel,
                      child: PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) {
                          if (i == 0) {
                            paidSheet();
                          } else if (i == refundIdx) {
                            openRefunds();
                          } else {
                            _openAllSales();
                          }
                        },
                        tiles: [
                          (label: 'Đã thu khi bán', value: _n(_data?['totalPaid']), color: PosTheme.kiotBlue),
                          (label: '+ Thu nợ', value: _n(_data?['debtCollected']), color: (SboxColors.posApp ? SboxColors.brand600 : Color(0xFF0F766E))),
                          if (hasCod)
                            (label: '+ COD hãng trả', value: _n(_data?['codCollected']), color: const Color(0xFF0EA5E9)),
                          (label: '− Tiền trả lại khách', value: _n(_data?['refundPaid'] ?? _data?['totalRefund']), color: SboxColors.danger),
                          (label: 'Thực nhận', value: _n(_data?['netReceived']), color: SboxColors.success),
                        ],
                      ),
                    );
                  }),
                PosReportCard(
                  title: 'Doanh thu bán hàng',
                  subtitle: _time.displayLabel,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => _drillTile(const ['revenue', 'vat', 'inclVat'][i]),
                        tiles: [
                          (label: 'DT chưa VAT', value: revenue, color: PosTheme.kiotBlue),
                          (label: 'VAT', value: vat, color: SboxColors.violet),
                          (
                            label: 'DT gồm VAT',
                            value: revenueInclVat > 0 ? revenueInclVat : revenue + vat,
                            color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => _drillTile(const ['refund', 'paid', 'discount'][i]),
                        tiles: [
                          (
                            label: 'Hoàn trả',
                            value: _n(_data?['totalRefund']),
                            color: Colors.orange.shade800,
                          ),
                          (
                            label: 'Đã thu',
                            value: _n(_data?['totalPaid']),
                            color: SboxColors.successText,
                          ),
                          (
                            label: 'Giảm giá',
                            value: _n(_data?['totalDiscount']),
                            color: SboxColors.slate700,
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      PosReportBranchFooter(branchName: storeName),
                    ],
                  ),
                ),
                if (byPay.isNotEmpty)
                  PosReportCard(
                    title: 'Theo phương thức',
                    child: PosReportRankList(
                      items: byPay,
                      labelOf: (p) =>
                          '${trLabel('${p['paymentMethod'] ?? p['method'] ?? 'Khác'}')} · ${tr('${_n(p['count']).toInt()} HĐ')}',
                      valueOf: (p) => _n(p['total']),
                      moneyFmt: _moneyFmt,
                      onItemTap: (p) => _openAllSales(
                        paymentMethod: '${p['paymentMethod'] ?? p['method'] ?? ''}',
                      ),
                    ),
                  ),
                if (staff.isNotEmpty)
                  PosReportCard(
                    title: 'Theo nhân viên',
                    child: PosReportRankList(
                      items: staff,
                      labelOf: (p) =>
                          '${trName('${p['displayName'] ?? p['soldBy'] ?? '—'}')} · ${tr('${_n(p['orderCount']).toInt()} HĐ')}',
                      valueOf: (p) => _n(p['revenue']),
                      moneyFmt: _moneyFmt,
                      onItemTap: (p) => _openAllSales(
                        soldBy: '${p['soldBy'] ?? ''}',
                        soldByLabel: p['displayName']?.toString(),
                      ),
                    ),
                  ),
                PosReportCard(
                  title: 'Hóa đơn gốc',
                  subtitle: '$_orderTotal hóa đơn · bấm để mở phiếu',
                  trailing: TextButton(
                    onPressed: _openAllSales,
                    child: Text(tr('Tất cả')),
                  ),
                  child: PosReportInvoiceList(
                    items: _orders,
                    moneyFmt: _moneyFmt,
                    total: _orderTotal,
                    onOpen: _openSale,
                    onSeeAll: _openAllSales,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Hàng hóa bán ra — top theo doanh thu, không gộp tồn kho.
class PosSoldGoodsReportScreen extends StatefulWidget {
  const PosSoldGoodsReportScreen({super.key});

  @override
  State<PosSoldGoodsReportScreen> createState() =>
      _PosSoldGoodsReportScreenState();
}

class _PosSoldGoodsReportScreenState extends State<PosSoldGoodsReportScreen> {
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisWeek);
  PosGoodsReportFilter _filter = const PosGoodsReportFilter();
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosGoodsReportSummary(
      from: _time.from,
      to: _time.to,
      limit: 500,
      includeGoods: _filter.includeGoods,
      includeService: _filter.includeService,
      includeCombo: _filter.includeCombo,
      activeOnly: _filter.activeOnly,
      inactiveOnly: _filter.inactiveOnly,
      inventoryStatus: _filter.inventoryStatus == PosGoodsInventoryFilter.all
          ? null
          : _filter.inventoryStatus.name,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
    });
  }

  Future<void> _openFilter() async {
    final picked = await showModalBottomSheet<PosGoodsReportFilter>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => PosGoodsFilterSheet(initial: _filter),
    );
    if (picked == null) return;
    setState(() => _filter = picked);
    await _load();
  }

  Future<void> _exportExcel() async {
    final items = _maps(_data?['topByRevenue']);
    await PosReportExport.excel(
      context: context,
      title: 'Hàng hóa bán ra',
      sheetName: 'Hang hoa',
      filePrefix: 'POS_HangHoaBanRa',
      periodLabel: _time.exportLabel,
      filterLabel: _goodsFilterLabel(_filter),
      headers: const ['Mã SP', 'Hàng hóa', 'SL', 'Doanh thu', 'CK dòng'],
      rows: [
        for (final p in items)
          [
            p['productCode'] ?? p['productId'] ?? '',
            p['productName'] ?? p['name'] ?? '',
            _n(p['qty']),
            _n(p['revenue']),
            _n(p['lineDiscount'] ?? p['discount']),
          ],
        if (items.isNotEmpty)
          [
            'Tổng cộng',
            '',
            items.fold<double>(0, (a, e) => a + _n(e['qty'])),
            items.fold<double>(0, (a, e) => a + _n(e['revenue'])),
            items.fold<double>(0, (a, e) => a + _n(e['lineDiscount'] ?? e['discount'])),
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = _maps(_data?['topByRevenue']);
    final totalRev = items.fold<double>(0, (a, e) => a + _n(e['revenue']));
    final totalQty = items.fold<double>(0, (a, e) => a + _n(e['qty']));
    final byQty = [...items]..sort((a, b) => _n(b['qty']).compareTo(_n(a['qty'])));
    String nameOf(Map<String, dynamic> p) => p['productName']?.toString() ?? p['name']?.toString() ?? '—';
    void openProduct(Map<String, dynamic> p) => unawaited(PosReportOpen.productMenu(context,
        id: '${p['productId'] ?? p['id'] ?? ''}', name: nameOf(p), from: _time.from, to: _time.to));
    void goodsSheet(String title, {required bool byQuantity, bool soldOnly = false}) => _kpiSheet(
          context,
          title,
          [
            for (final p in (byQuantity ? byQty : items))
              if (!soldOnly || _n(p['qty']) > 0)
                ReportBreakdownRow(
                  label: nameOf(p),
                  value: byQuantity ? _n(p['qty']) : _n(p['revenue']),
                  caption: byQuantity ? SboxFmt.money(_n(p['revenue'])) : 'SL ${SboxFmt.qty(_n(p['qty']))}',
                  onTap: () => openProduct(p),
                ),
          ],
          subtitle: _time.displayLabel,
          format: byQuantity ? SboxFmt.qty : SboxFmt.money,
        );
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Doanh thu hàng bán', value: SboxFmt.money(totalRev), icon: Icons.payments_outlined, note: _time.displayLabel,
            onTap: () => goodsSheet('Doanh thu theo mặt hàng', byQuantity: false)),
        SboxKpi(label: 'Số lượng bán', value: SboxFmt.qty(totalQty), icon: Icons.shopping_cart_outlined, tone: SboxTone.violet, note: 'Tổng các mặt hàng',
            onTap: () => goodsSheet('Số lượng bán theo mặt hàng', byQuantity: true)),
        SboxKpi(label: 'Mặt hàng có bán', value: SboxFmt.number(items.where((e) => _n(e['qty']) > 0).length), icon: Icons.category_outlined, tone: SboxTone.neutral,
            onTap: () => goodsSheet('Mặt hàng có bán', byQuantity: true, soldOnly: true)),
        SboxKpi(
            label: 'Bán chạy nhất',
            valueIsName: true,
            value: byQty.isEmpty ? '—' : nameOf(byQty.first),
            icon: Icons.local_fire_department_outlined,
            tone: SboxTone.warning,
            note: byQty.isEmpty ? null : 'SL ${SboxFmt.qty(_n(byQty.first['qty']))}',
            onTap: byQty.isEmpty ? null : () => openProduct(byQty.first)),
      ],
      charts: [
        SboxChartCard(
          title: 'Top 10 theo doanh thu',
          onMore: () => goodsSheet('Doanh thu theo mặt hàng', byQuantity: false),
          child: SboxRankList(maxItems: 10, onTap: (s) {
            final p = items.where((e) => nameOf(e) == s.label).firstOrNull;
            if (p != null) openProduct(p);
          }, items: [
            for (final p in items) SboxSlice(nameOf(p), _n(p['revenue']), caption: 'SL ${SboxFmt.qty(_n(p['qty']))}'),
          ]),
        ),
        SboxChartCard(
          title: 'Tỷ trọng doanh thu',
          subtitle: '5 mặt hàng lớn nhất + khác',
          child: SboxDonutChart(
            maxSlices: 6,
            centerValue: SboxFmt.compact(totalRev),
            centerLabel: 'Doanh thu',
            slices: [for (final p in items) SboxSlice(nameOf(p), _n(p['revenue']))],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Hàng hóa bán ra',
      exportModule: 'PosReportSoldGoods',
      time: _time,
      pngKey: _pngKey,
      onFilterTap: () => unawaited(_openFilter()),
      onExportExcel: () => unawaited(_exportExcel()),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_HangHoaBanRa',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'Hàng bán trong kỳ',
                  subtitle: 'Bấm món để mở hóa đơn gốc',
                  child: PosReportRankList(
                    items: items,
                    labelOf: (p) {
                      final name = p['productName']?.toString() ??
                          p['name']?.toString() ??
                          '—';
                      final qty = _n(p['qty']);
                      return qty > 0
                          ? '$name · ${tr('SL ${NumberFormat('#,##0.##', 'vi_VN').format(qty)}')}'
                          : name;
                    },
                    valueOf: (p) => _n(p['revenue']),
                    moneyFmt: _moneyFmt,
                    allowNegative: true,
                    onItemTap: (p) => PosReportOpen.sales(
                      context,
                      from: _time.from,
                      to: _time.to,
                      productId: '${p['productId'] ?? p['id'] ?? ''}',
                      search: '${p['productId'] ?? p['id'] ?? ''}'.isEmpty
                          ? p['productName']?.toString() ?? p['name']?.toString()
                          : null,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// Bảng kê VAT đầu vào — hóa đơn mua vào theo thuế suất (kê khai / khấu trừ thuế GTGT).
class PosInputVatReportScreen extends StatefulWidget {
  const PosInputVatReportScreen({super.key});

  @override
  State<PosInputVatReportScreen> createState() => _PosInputVatReportScreenState();
}

class _PosInputVatReportScreenState extends State<PosInputVatReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  int _show = 50;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosInputVatReport(from: _time.from, to: _time.to);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _show = 50;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
    });
  }

  /// Ngày hóa đơn là ngày theo lịch (máy chủ không gắn múi giờ) — không đổi giờ.
  static String _fmtDay(dynamic v) {
    final d = DateTime.tryParse('${v ?? ''}');
    return d == null ? '' : DateFormat('dd/MM/yyyy').format(d);
  }

  @override
  Widget build(BuildContext context) {
    final d = _data ?? const <String, dynamic>{};
    final byRate = _maps(d['byRate']);
    final rows = _maps(d['rows']);
    final missing = _n(d['missingInvoiceCount']).toInt();
    final missingDocs = ((d['missingInvoiceDocs'] as List?) ?? const []).map((e) => '$e').toList();
    final period = _time.displayLabel;
    // Cùng các dòng «rows» máy chủ cộng ra tổng (dòng trả NCC mang số âm) → tổng bảng chi tiết khớp thẻ.
    void amountSheet() => _kpiSheet(
          context,
          'Giá trị chưa thuế theo nhà cung cấp',
          reportGroupBreakdown<Map<String, dynamic>>(
            rows,
            keyOf: (e) => '${e['supplierName'] ?? 'Không có NCC'}',
            valueOf: (e) => _n(e['amount']),
            captionOf: (n, g) => '${g.map((e) => e['docNo']).toSet().length} chứng từ · VAT ${SboxFmt.money(g.fold<double>(0, (s, e) => s + _n(e['vat'])))}',
          ),
          subtitle: period,
        );
    void vatSheet() => _kpiSheet(
          context,
          'VAT đầu vào theo thuế suất',
          [
            for (final r in byRate)
              ReportBreakdownRow(
                label: '${r['rate'] ?? ''}',
                value: _n(r['vat']),
                caption: '${_n(r['docCount']).toInt()} chứng từ · chưa thuế ${SboxFmt.money(_n(r['amount']))}',
              ),
          ],
          subtitle: period,
        );
    void missingSheet() => _kpiSheet(
          context,
          'Phiếu nhập thiếu số hóa đơn',
          reportGroupBreakdown<Map<String, dynamic>>(
            rows.where((e) => e['kind'] != 'Return' && _n(e['vat']) > 0 && '${e['invoiceNo'] ?? ''}'.trim().isEmpty),
            keyOf: (e) => '${e['docNo'] ?? ''}',
            valueOf: (e) => _n(e['vat']),
            captionOf: (n, g) => '${g.first['supplierName'] ?? 'Không có NCC'} · ${_fmtDay(g.first['invoiceDate'])}',
          ),
          subtitle: 'VAT chưa đủ chứng từ khấu trừ',
        );
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Giá trị chưa thuế', value: SboxFmt.money(_n(d['totalAmount'])), icon: Icons.receipt_long_outlined,
            note: '${_n(d['receiptCount']).toInt()} phiếu nhập · ${_n(d['returnCount']).toInt()} trả NCC',
            onTap: amountSheet),
        SboxKpi(label: 'VAT đầu vào', value: SboxFmt.money(_n(d['totalVat'])), icon: Icons.percent, tone: SboxTone.violet,
            note: 'Đã trừ VAT hàng trả NCC', onTap: vatSheet),
        SboxKpi(
            label: 'Thiếu số hóa đơn',
            value: '$missing',
            icon: Icons.report_gmailerrorred_outlined,
            tone: missing > 0 ? SboxTone.danger : SboxTone.success,
            note: missing > 0 ? 'Phiếu có VAT chưa ghi số HĐ' : 'Đủ số hóa đơn',
            onTap: missingSheet),
      ],
    );

    Widget rateTable() => PosReportCard(
          title: 'Theo thuế suất',
          child: Column(
            children: [
              for (var i = 0; i < byRate.length; i++) ...[
                if (i > 0) const Divider(height: 14),
                Row(
                  children: [
                    SizedBox(
                      width: 56,
                      child: Text('${byRate[i]['rate'] ?? ''}',
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                    ),
                    Expanded(
                      child: Text(
                        tr('${_n(byRate[i]['docCount']).toInt()} chứng từ · chưa thuế ${SboxFmt.money(_n(byRate[i]['amount']))}'),
                        style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                      ),
                    ),
                    PosReportMoneyLabel(_n(byRate[i]['vat']), color: const Color(0xFF2B3437)),
                  ],
                ),
              ],
            ],
          ),
        );

    Widget rowTile(Map<String, dynamic> e) {
      final isReturn = e['kind'] == 'Return';
      final no = [
        if ('${e['invoiceSerial'] ?? ''}'.isNotEmpty) '${e['invoiceSerial']}',
        if ('${e['invoiceNo'] ?? ''}'.isNotEmpty) '${e['invoiceNo']}',
      ].join(' · ');
      final tax = '${e['supplierTaxCode'] ?? ''}';
      // Chỉ nhắc đỏ khi có VAT cần khấu trừ (khớp ô «Thiếu số hóa đơn»); hàng 0% / KCT thiếu số HĐ không ảnh hưởng.
      final missingNo = no.isEmpty && !isReturn && _n(e['vat']) > 0;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  no.isEmpty ? tr('${missingNo ? 'Chưa có số HĐ' : 'Không có số HĐ'} — ${e['docNo'] ?? ''}') : no,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: missingNo ? const Color(0xFFB42318) : null),
                ),
                Text(
                  '${_fmtDay(e['invoiceDate'])}${e['invoiceDateFromImport'] == true ? tr(' (ngày nhập)') : ''} · '
                      '${e['supplierName'] ?? tr('Không có NCC')}${tax.isEmpty ? '' : tr(' · MST $tax')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
                Text(
                  tr('${isReturn ? 'Trả NCC' : 'Nhập'} ${e['docNo'] ?? ''} · ${e['rate'] ?? ''} · chưa thuế ${SboxFmt.money(_n(e['amount']))}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
              ],
            ),
          ),
          PosReportMoneyLabel(_n(e['vat']),
              color: isReturn ? const Color(0xFFB42318) : const Color(0xFF2B3437)),
        ],
      );
    }

    return PosReportMobileScaffold(
      title: 'Bảng kê VAT đầu vào',
      exportModule: 'PosReportPurchases',
      time: _time,
      pngKey: _pngKey,
      onExportExcel: () => unawaited(PosReportExport.serverExcel(
        context: context,
        fetch: () => _api.downloadAnalyticsReportExcel('/api/pos/reports/purchases/input-vat', {
          if (_time.from != null) 'from': _time.from!.toIso8601String(),
          if (_time.to != null) 'to': _time.to!.toIso8601String(),
        }),
        filePrefix: 'POS_BangKeVatDauVao',
      )),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_BangKeVatDauVao',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                  children: [
                    insight,
                    if (missing > 0)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFEF3F2),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFECDCA)),
                        ),
                        child: Text(
                          tr('$missing phiếu nhập có VAT nhưng chưa ghi số hóa đơn đầu vào — bổ sung trong phiếu nhập để đủ chứng từ khấu trừ: '
                              '${missingDocs.join(', ')}${missing > missingDocs.length ? '…' : ''}'),
                          style: const TextStyle(fontSize: 12.5, color: Color(0xFFB42318)),
                        ),
                      ),
                    if (byRate.isNotEmpty) rateTable(),
                    PosReportCard(
                      title: 'Hóa đơn mua vào (${rows.length})',
                      subtitle: 'Kỳ theo ngày hóa đơn; phiếu chưa ghi ngày HĐ lấy ngày nhập',
                      child: rows.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Text(tr('Không có hóa đơn mua vào trong kỳ'),
                                  style: const TextStyle(color: PosTheme.textSecondary)),
                            )
                          : Column(
                              children: [
                                for (var i = 0; i < rows.length && i < _show; i++) ...[
                                  if (i > 0) const Divider(height: 14),
                                  rowTile(rows[i]),
                                ],
                                if (rows.length > _show)
                                  Align(
                                    alignment: Alignment.centerLeft,
                                    child: TextButton(
                                      onPressed: () => setState(() => _show += 50),
                                      child: Text(tr('Xem thêm ${rows.length - _show} dòng')),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                  ],
                ),
    );
  }
}

/// Nhập hàng — phiếu nhập / trả NCC trong kỳ.
class PosPurchaseReportScreen extends StatefulWidget {
  const PosPurchaseReportScreen({super.key});

  @override
  State<PosPurchaseReportScreen> createState() => _PosPurchaseReportScreenState();
}

class _PosPurchaseReportScreenState extends State<PosPurchaseReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  int _docKind = 0;
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  /// Lọc NCC (máy chủ tính lại toàn bộ số liệu); danh sách NCC lấy từ lần tải không lọc của kỳ.
  String? _supplierId;
  Map<String, String> _supplierOptions = const {};
  int _showReceipts = 40;
  int _showReturns = 40;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosPurchasesReport(from: _time.from, to: _time.to, supplierId: _supplierId);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _showReceipts = 40;
      _showReturns = 40;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (_supplierId == null && _data != null) {
        _supplierOptions = {
          for (final s in _maps(_data!['bySupplier']))
            if ('${s['supplierId'] ?? ''}'.isNotEmpty) '${s['supplierId']}': '${s['supplierName'] ?? ''}',
        };
      }
    });
  }

  Future<void> _exportExcel(
    List<Map<String, dynamic>> receipts,
    List<Map<String, dynamic>> returns,
  ) async {
    final rows = <List<dynamic>>[
      if (_docKind != 2)
        for (final e in receipts)
          [
            'Nhập',
            e['receiptNo'] ?? '',
            e['supplierName'] ?? '',
            _fmtDt(e['date']),
            _n(e['TotalQty'] ?? e['totalQty']),
            _n(e['TotalVat'] ?? e['totalVat']),
            _n(e['grandTotal']),
            _n(e['PaidAmount'] ?? e['paidAmount']),
            _n(e['balanceDue']),
          ],
      if (_docKind != 1)
        for (final e in returns)
          [
            'Trả NCC',
            e['returnNo'] ?? '',
            e['supplierName'] ?? '',
            _fmtDt(e['date']),
            _n(e['TotalQty'] ?? e['totalQty']),
            // VAT của phiếu trả (trước đây ghi cứng 0 dù thành tiền đã gồm VAT).
            _n(e['TotalVat'] ?? e['totalVat']),
            _n(e['netAmount'] ?? e['totalAmount']),
            _n(e['RefundReceived'] ?? e['refundReceived']),
            _n(e['RefundDue'] ?? e['refundDue']),
          ],
    ];
    await PosReportExport.excel(
      context: context,
      title: 'Báo cáo nhập hàng',
      sheetName: 'Nhap hang',
      filePrefix: 'POS_NhapHang',
      periodLabel: _time.exportLabel,
      filterLabel: [
        const ['Tất cả', 'Phiếu nhập', 'Trả NCC'][_docKind],
        if (_supplierId != null) 'NCC: ${_supplierOptions[_supplierId] ?? ''}',
      ].join(' · '),
      headers: const ['Loại', 'Số phiếu', 'NCC', 'Ngày', 'SL', 'VAT', 'Thành tiền', 'Đã trả / đã hoàn', 'Còn nợ / còn phải hoàn'],
      rows: rows,
      summaryLines: [
        if (_docKind != 2) ...[
          'Số phiếu nhập: ${receipts.length}',
          _moneyLine('Tiền nhập hàng', receipts.fold<double>(0, (a, e) => a + _n(e['grandTotal']))),
          _moneyLine('Còn nợ NCC (phiếu trong kỳ)', receipts.fold<double>(0, (a, e) => a + _n(e['balanceDue']))),
        ],
        if (_docKind != 1) ...[
          'Số phiếu trả: ${returns.length}',
          _moneyLine('Trả nhà cung cấp', returns.fold<double>(0, (a, e) => a + _n(e['netAmount'] ?? e['totalAmount']))),
        ],
        if (_docKind == 0) _moneyLine('Nhập ròng', _data?['netAmount']),
      ],
    );
  }

  /// Chip nhập hàng → phiếu nhập / trả NCC trong kỳ (cùng danh sách máy chủ dùng để cộng số).
  void _drillPurchase(String kind, List<Map<String, dynamic>> receipts, List<Map<String, dynamic>> returns) {
    final d = _data ?? const <String, dynamic>{};
    ReportDrillRow receiptRow(Map<String, dynamic> e, double v, {String? extra}) => ReportDrillRow(
          title: e['receiptNo']?.toString() ?? '—',
          subtitle: [
            (e['supplierName']?.toString() ?? '').isEmpty ? 'Không chọn NCC' : '${e['supplierName']}',
            _fmtDt(e['date']),
            if (extra != null) extra,
          ].join(' · '),
          trailing: SboxFmt.money(v),
          icon: Icons.move_to_inbox_outlined,
          onTap: () => unawaited(PosReportOpen.purchaseReceipt(context, '${e['id'] ?? e['Id'] ?? ''}')),
        );
    ReportDrillRow returnRow(Map<String, dynamic> e, double v) => ReportDrillRow(
          title: e['returnNo']?.toString() ?? '—',
          subtitle: [
            (e['supplierName']?.toString() ?? '').isEmpty ? 'Không chọn NCC' : '${e['supplierName']}',
            _fmtDt(e['date']),
            if (_n(e['RefundDue'] ?? e['refundDue']) > 0) 'NCC còn phải hoàn ${SboxFmt.money(_n(e['RefundDue'] ?? e['refundDue']))}',
          ].join(' · '),
          trailing: SboxFmt.money(v),
          trailingColor: SboxColors.dangerText,
          icon: Icons.outbox_outlined,
          onTap: () => unawaited(PosReportOpen.purchaseReturn(context, '${e['id'] ?? e['Id'] ?? ''}')),
        );
    double retAmt(Map<String, dynamic> e) => _n(e['netAmount'] ?? e['totalAmount']);
    final List<ReportDrillRow> rows;
    final String title;
    final String note;
    final double total;
    switch (kind) {
      case 'returns':
        title = 'Trả nhà cung cấp';
        note = 'Giá trị NCC phải hoàn từng phiếu trả (sau chiết khấu, gồm VAT).';
        rows = [for (final e in returns) returnRow(e, retAmt(e))];
        total = returns.fold<double>(0, (a, e) => a + retAmt(e));
      case 'due':
        final due = receipts.where((e) => _n(e['balanceDue']) != 0).toList()
          ..sort((a, b) => _n(b['balanceDue']).compareTo(_n(a['balanceDue'])));
        title = 'Còn nợ NCC (phiếu trong kỳ)';
        note = 'Còn nợ = thành tiền − đã trả của từng phiếu nhập trong kỳ. '
            'Đã trả trên phiếu ${SboxFmt.money(_n(d['paidOnReceipts']))}'
            '${d['paidInPeriodBranchApprox'] == true ? '' : '; chi NCC trong kỳ (mọi phiếu) ${SboxFmt.money(_n(d['paidInPeriod']))}'}.';
        rows = [
          for (final e in due)
            receiptRow(e, _n(e['balanceDue']), extra: 'thành tiền ${SboxFmt.money(_n(e['grandTotal']))}'),
        ];
        total = due.fold<double>(0, (a, e) => a + _n(e['balanceDue']));
      case 'net':
        title = 'Nhập ròng';
        note = 'Nhập ròng = tiền nhập hàng − trả NCC. Phiếu trả NCC ghi âm.';
        rows = [
          for (final e in receipts) receiptRow(e, _n(e['grandTotal'])),
          for (final e in returns)
            ReportDrillRow(
              title: returnRow(e, 0).title,
              subtitle: returnRow(e, 0).subtitle,
              trailing: '−${SboxFmt.money(retAmt(e))}',
              trailingColor: SboxColors.dangerText,
              icon: Icons.outbox_outlined,
              onTap: returnRow(e, 0).onTap,
            ),
        ];
        total = receipts.fold<double>(0, (a, e) => a + _n(e['grandTotal'])) - returns.fold<double>(0, (a, e) => a + retAmt(e));
      default:
        title = 'Tiền nhập hàng';
        note = 'Thành tiền từng phiếu nhập (sau chiết khấu, gồm VAT).';
        rows = [for (final e in receipts) receiptRow(e, _n(e['grandTotal']))];
        total = receipts.fold<double>(0, (a, e) => a + _n(e['grandTotal']));
    }
    unawaited(showReportDrillSheet(
      context,
      title: title,
      subtitle: [_time.displayLabel, if (_supplierId != null) _supplierOptions[_supplierId] ?? ''].join(' · '),
      note: note,
      rows: rows,
      total: 'Tổng ${SboxFmt.money(total)}',
      emptyText: 'Không có phiếu trong kỳ',
    ));
  }

  @override
  Widget build(BuildContext context) {
    final d = _data ?? const <String, dynamic>{};
    final receipts = _maps(d['receipts']);
    final returns = _maps(d['returns']);
    final suppliers = _maps(d['bySupplier']);
    final topProducts = _maps(d['topProducts']);
    final inDay = _sumByDay(receipts, 'date', (e) => _n(e['grandTotal']));
    final balanceDue = _n(d['balanceDue']);
    String supplierOf(Map<String, dynamic> e) {
      final s = '${e['supplierName'] ?? ''}'.trim();
      return s.isEmpty ? tr('Không chọn NCC') : s;
    }

    void filterSupplier(String name) {
      final id = _supplierOptions.entries.where((e) => e.value == name).firstOrNull?.key;
      if (id == null || id == _supplierId) return;
      setState(() => _supplierId = id);
      unawaited(_load());
    }

    void dueSheet() => _kpiSheet(
          context,
          'Còn nợ NCC theo nhà cung cấp',
          reportGroupBreakdown<Map<String, dynamic>>(
            receipts.where((e) => _n(e['balanceDue']) != 0),
            keyOf: supplierOf,
            valueOf: (e) => _n(e['balanceDue']),
            captionOf: (n, g) => '$n phiếu nhập còn nợ',
          ),
          subtitle: _time.displayLabel,
          actionLabel: 'Xem phiếu nhập',
          onAction: () => setState(() => _docKind = 1),
        );
    // Nhập ròng = tiền phiếu nhập − giá trị trả NCC, gom theo NCC.
    void netSheet() => _kpiSheet(
          context,
          'Nhập ròng theo nhà cung cấp',
          reportGroupBreakdown<(String, double, bool)>(
            [
              for (final e in receipts) (supplierOf(e), _n(e['grandTotal']), false),
              for (final e in returns) (supplierOf(e), -_n(e['netAmount'] ?? e['totalAmount']), true),
            ],
            keyOf: (r) => r.$1,
            valueOf: (r) => r.$2,
            captionOf: (n, g) {
              final ret = g.where((r) => r.$3).length;
              return ret == 0 ? '${n - ret} phiếu nhập' : '${n - ret} phiếu nhập · $ret phiếu trả';
            },
          ),
          subtitle: _time.displayLabel,
        );
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Tiền nhập hàng', value: SboxFmt.money(_n(d['receiptAmount'])), icon: Icons.move_to_inbox_outlined,
            note: '${_n(d['receiptCount']).toInt()} phiếu · VAT ${SboxFmt.money(_n(d['receiptVat']))}',
            onTap: () => _drillPurchase('receipts', receipts, returns)),
        // Giá trị NCC phải hoàn (sau chiết khấu phiếu trả) — trước đây lấy trước chiết khấu nên «nhập ròng» sai.
        SboxKpi(label: 'Trả nhà cung cấp', value: SboxFmt.money(_n(d['returnAmount'])), icon: Icons.outbox_outlined, tone: SboxTone.warning,
            note: '${_n(d['returnCount']).toInt()} phiếu · đã hoàn ${SboxFmt.money(_n(d['returnRefundReceived']))}',
            onTap: () => _drillPurchase('returns', receipts, returns)),
        SboxKpi(
            label: 'Còn nợ NCC (phiếu trong kỳ)',
            value: SboxFmt.money(balanceDue),
            icon: Icons.account_balance_wallet_outlined,
            tone: balanceDue > 0 ? SboxTone.danger : SboxTone.success,
            note: 'Đã trả ${SboxFmt.money(_n(d['paidOnReceipts']))}'
                '${d['paidInPeriodBranchApprox'] == true ? '' : ' · chi NCC trong kỳ ${SboxFmt.money(_n(d['paidInPeriod']))}'}',
            onTap: dueSheet),
        SboxKpi(
            label: 'Nhập ròng',
            value: SboxFmt.money(_n(d['netAmount'])),
            icon: Icons.inventory_outlined,
            tone: SboxTone.violet,
            note: 'Nhập − trả NCC',
            onTap: netSheet),
      ],
      charts: [
        SboxChartCard(
          title: 'Giá trị nhập theo ngày',
          subtitle: _time.displayLabel,
          child: SboxBarChart(labels: inDay.labels, series: [SboxSeries(name: 'Nhập hàng', values: inDay.values)]),
        ),
        SboxChartCard(
          title: 'Theo nhà cung cấp',
          // Bấm một NCC → lọc cả báo cáo theo NCC đó.
          child: SboxRankList(onTap: (s) => filterSupplier(s.label), items: [
            for (final e in suppliers)
              SboxSlice('${e['supplierName'] ?? ''}', _n(e['amount']),
                  caption: _n(e['balanceDue']) > 0 ? 'Còn nợ ${SboxFmt.money(_n(e['balanceDue']))}' : 'Đã trả đủ'),
          ]),
        ),
      ],
    );

    Widget more(int shown, int total, VoidCallback onMore) => shown >= total
        ? const SizedBox.shrink()
        : Align(
            alignment: Alignment.centerLeft,
            child: TextButton(onPressed: onMore, child: Text(tr('Xem thêm ${total - shown} phiếu'))),
          );

    return PosReportMobileScaffold(
      title: 'Báo cáo nhập hàng',
      exportModule: 'PosReportPurchases',
      time: _time,
      pngKey: _pngKey,
      filterBar: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          PosReportChipBar(
            labels: const ['Tất cả', 'Phiếu nhập', 'Trả NCC'],
            selected: _docKind,
            onSelected: (i) => setState(() => _docKind = i),
          ),
          if (_supplierOptions.isNotEmpty)
            SboxFilterChip<String>(
              label: 'Nhà cung cấp',
              value: _supplierId ?? '',
              options: {'': 'Tất cả NCC', ..._supplierOptions},
              onChanged: (v) {
                setState(() => _supplierId = v.isEmpty ? null : v);
                _load();
              },
            ),
        ],
      ),
      onExportExcel: () => unawaited(_exportExcel(receipts, returns)),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_NhapHang',
      )),
      onTimeChanged: (s) async {
        setState(() {
          _time = s;
          _supplierId = null;
        });
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                if (_docKind != 2 && topProducts.isNotEmpty)
                  PosReportCard(
                    title: 'Mặt hàng nhập nhiều nhất',
                    child: Column(
                      children: [
                        for (var i = 0; i < topProducts.length && i < 10; i++) ...[
                          if (i > 0) const Divider(height: 14),
                          PosReportNavRow(
                            onTap: () => PosReportOpen.productDetail(context, '${topProducts[i]['productId'] ?? ''}'),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('${topProducts[i]['productName'] ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                      Text(
                                        tr('${NumberFormat('#,##0.###', 'vi_VN').format(_n(topProducts[i]['qty']))} ${topProducts[i]['unitName'] ?? ''} · '
                                            '${_n(topProducts[i]['receiptCount']).toInt()} phiếu'),
                                        style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                                      ),
                                    ],
                                  ),
                                ),
                                PosReportMoneyLabel(_n(topProducts[i]['amount']), color: const Color(0xFF2B3437)),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (_docKind != 2)
                  PosReportCard(
                    title: 'Phiếu nhập (${receipts.length})',
                    child: receipts.isEmpty
                        ? const PosReportEmpty()
                        : Column(
                            children: [
                              for (var i = 0; i < receipts.length && i < _showReceipts; i++) ...[
                                if (i > 0) const Divider(height: 14),
                                _docRow(
                                  receipts[i]['receiptNo']?.toString() ?? '—',
                                  receipts[i]['supplierName']?.toString() ?? '',
                                  receipts[i]['date'],
                                  _n(receipts[i]['grandTotal']),
                                  due: _n(receipts[i]['balanceDue']),
                                  onTap: () => PosReportOpen.purchaseReceipt(
                                    context,
                                    '${receipts[i]['id'] ?? receipts[i]['Id'] ?? ''}',
                                  ),
                                ),
                              ],
                              more(_showReceipts, receipts.length, () => setState(() => _showReceipts += 40)),
                            ],
                          ),
                  ),
                if (_docKind != 1)
                  PosReportCard(
                    title: 'Phiếu trả NCC (${returns.length})',
                    child: returns.isEmpty
                        ? const PosReportEmpty()
                        : Column(
                            children: [
                              for (var i = 0; i < returns.length && i < _showReturns; i++) ...[
                                if (i > 0) const Divider(height: 14),
                                _docRow(
                                  returns[i]['returnNo']?.toString() ?? '—',
                                  returns[i]['supplierName']?.toString() ?? '',
                                  returns[i]['date'],
                                  _n(returns[i]['netAmount'] ?? returns[i]['totalAmount']),
                                  due: _n(returns[i]['RefundDue'] ?? returns[i]['refundDue']),
                                  dueLabel: 'NCC còn phải hoàn',
                                  onTap: () => PosReportOpen.purchaseReturn(
                                    context,
                                    '${returns[i]['id'] ?? returns[i]['Id'] ?? ''}',
                                  ),
                                ),
                              ],
                              more(_showReturns, returns.length, () => setState(() => _showReturns += 40)),
                            ],
                          ),
                  ),
              ],
            ),
    );
  }

  Widget _docRow(
    String code,
    String name,
    dynamic date,
    double amount, {
    double due = 0,
    String dueLabel = 'Còn nợ',
    VoidCallback? onTap,
  }) {
    return PosReportNavRow(
      onTap: onTap,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  code,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF2B3437),
                  ),
                ),
                Text(
                  [name.isEmpty ? tr('Không chọn NCC') : name, _fmtDt(date)].where((s) => s.isNotEmpty).join(' · '),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
                if (due > 0)
                  Text(
                    tr('$dueLabel ${SboxFmt.money(due)}'),
                    style: const TextStyle(fontSize: 12, color: SboxColors.dangerText),
                  ),
              ],
            ),
          ),
          PosReportMoneyLabel(amount, color: const Color(0xFF2B3437)),
        ],
      ),
    );
  }
}

/// Phương thức thanh toán — không gộp doanh thu / lợi nhuận.
class PosPaymentMethodReportScreen extends StatefulWidget {
  const PosPaymentMethodReportScreen({super.key});

  @override
  State<PosPaymentMethodReportScreen> createState() =>
      _PosPaymentMethodReportScreenState();
}

class _PosPaymentMethodReportScreenState
    extends State<PosPaymentMethodReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisWeek);
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  String? _pay;
  List<Map<String, dynamic>> _orders = [];
  int _orderTotal = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosSalesReportSummary(from: _time.from, to: _time.to);
    final orders = await _fetchSalesOrders(
      _api,
      from: _time.from,
      to: _time.to,
      paymentMethod: _pay,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      _orderTotal = orders.$1;
      _orders = orders.$2;
    });
  }

  void _openSale(Map<String, dynamic> e) {
    unawaited(PosReportOpen.sale(context, '${e['id'] ?? e['Id'] ?? ''}'));
  }

  void _openAll() {
    unawaited(PosReportOpen.sales(
      context,
      from: _time.from,
      to: _time.to,
      paymentMethod: _pay,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final rows = _maps(_data?['byPayment']);
    final total = rows.fold<double>(0, (a, e) => a + _n(e['total']));
    final slices = <({String label, double value, Color color})>[];
    for (var i = 0; i < rows.length; i++) {
      slices.add((
        label: rows[i]['paymentMethod']?.toString() ?? 'Khác',
        value: _n(rows[i]['total']),
        color: _payColors[i % _payColors.length],
      ));
    }
    final payLabels = [
      'Tất cả',
      ...rows.map((e) => e['paymentMethod']?.toString() ?? 'Khác'),
    ];
    final paySelected = _pay == null
        ? 0
        : payLabels.indexWhere((l) => l == _pay).clamp(0, payLabels.length - 1);
    final txCount = rows.fold<double>(0, (a, e) => a + _n(e['count']));
    final sortedPay = [...rows]..sort((a, b) => _n(b['total']).compareTo(_n(a['total'])));
    void filterPay(Map<String, dynamic> e) {
      setState(() => _pay = e['paymentMethod']?.toString());
      unawaited(_load());
    }

    void paySheet(String title, {required double Function(Map<String, dynamic> e) valueOf, String Function(num v)? format,
            required String Function(Map<String, dynamic> e) captionOf}) =>
        _kpiSheet(
          context,
          title,
          [
            for (final e in rows)
              ReportBreakdownRow(
                label: '${e['paymentMethod'] ?? 'Khác'}',
                value: valueOf(e),
                caption: captionOf(e),
                onTap: _closeSheetThen(context, () => filterPay(e)),
              ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: _time.displayLabel,
          format: format,
        );
    void totalSheet() => paySheet('Đã thu theo phương thức',
        valueOf: (e) => _n(e['total']),
        captionOf: (e) =>
            '${_n(e['count']).toInt()} giao dịch${total > 0 ? ' · ${SboxFmt.pct(_n(e['total']) / total * 100)}' : ''}');
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Tổng đã thu', value: SboxFmt.money(total), icon: Icons.account_balance_wallet_outlined, note: _time.displayLabel,
            onTap: totalSheet),
        SboxKpi(label: 'Số giao dịch', value: SboxFmt.number(txCount), icon: Icons.receipt_outlined, tone: SboxTone.violet,
            onTap: () => paySheet('Số giao dịch theo phương thức',
                valueOf: (e) => _n(e['count']),
                format: (v) => _countFmt(v, 'GD'),
                captionOf: (e) => SboxFmt.money(_n(e['total'])))),
        SboxKpi(
            label: 'Phương thức chính',
            value: sortedPay.isEmpty ? '—' : '${sortedPay.first['paymentMethod'] ?? 'Khác'}',
            valueIsName: true,
            icon: Icons.star_outline_rounded,
            tone: SboxTone.success,
            note: sortedPay.isEmpty || total <= 0 ? null : 'Chiếm ${SboxFmt.pct(_n(sortedPay.first['total']) / total * 100)}',
            onTap: totalSheet),
        SboxKpi(label: 'TB mỗi giao dịch', value: SboxFmt.money(txCount > 0 ? total / txCount : 0), icon: Icons.calculate_outlined, tone: SboxTone.neutral,
            onTap: () => paySheet('TB mỗi giao dịch theo phương thức',
                valueOf: (e) => _n(e['count']) > 0 ? _n(e['total']) / _n(e['count']) : 0,
                captionOf: (e) => '${_n(e['count']).toInt()} giao dịch · ${SboxFmt.money(_n(e['total']))}')),
      ],
      charts: [
        SboxChartCard(
          title: 'Cơ cấu đã thu',
          subtitle: _time.displayLabel,
          child: SboxDonutChart(
            centerValue: SboxFmt.compact(total),
            centerLabel: 'Đã thu',
            slices: [for (final s in slices) SboxSlice(s.label, s.value, color: s.color)],
          ),
        ),
        SboxChartCard(
          title: 'Số giao dịch theo phương thức',
          child: SboxBarChart(
            valueFormat: (v) => '${SboxFmt.number(v)} GD',
            axisFormat: (v) => SboxFmt.number(v),
            labels: [for (final e in rows) trLabel('${e['paymentMethod'] ?? 'Khác'}')],
            series: [SboxSeries(name: 'Giao dịch', values: [for (final e in rows) _n(e['count'])], color: SboxColors.violet)],
            onTapIndex: (i) => filterPay(rows[i]),
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Phương thức thanh toán',
      exportModule: 'PosReportPayment',
      time: _time,
      pngKey: _pngKey,
      filterBar: payLabels.length > 1
          ? PosReportChipBar(
              labels: payLabels.take(8).toList(),
              selected: paySelected,
              onSelected: (i) {
                setState(() => _pay = i == 0 ? null : payLabels[i]);
                _load();
              },
            )
          : null,
      onExportExcel: () => unawaited(() async {
        // Đủ hóa đơn của bộ lọc (màn chỉ tải 40 hóa đơn đầu → file Excel trước đây thiếu dòng).
        final all = await _fetchAllSalesOrders(_api, from: _time.from, to: _time.to, paymentMethod: _pay);
        if (!mounted) return;
        await PosReportExport.excel(
          context: this.context,
          title: 'Phương thức thanh toán',
          sheetName: 'Hoa don',
          filePrefix: 'POS_PTTT',
          periodLabel: _time.exportLabel,
          filterLabel: _pay,
          headers: _invoiceExcelHeaders,
          rows: _invoiceExcelRowsWithTotal(all.$2),
          summaryLines: [
            // Số đếm theo phương thức là số giao dịch (phiếu thu), không phải số hóa đơn.
            for (final e in rows)
              '${e['paymentMethod'] ?? 'Khác'}: ${_n(e['count']).toInt()} giao dịch · ${_moneyFmt.format(_n(e['total']))}',
            _moneyLine('Tổng đã thu', total),
            if (_invoiceTruncatedLine(all.$1, all.$2.length) case final t?) t,
          ],
        );
      }()),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_PTTT',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'Chi tiết theo phương thức',
                  subtitle: 'Bấm để lọc hóa đơn',
                  child: Column(
                    children: [
                      PosReportRankList(
                        items: rows,
                        labelOf: (e) {
                          final name = trLabel(e['paymentMethod']?.toString() ?? 'Khác');
                          final c = _n(e['count']).toInt();
                          return c > 0 ? '$name · ${tr('$c giao dịch')}' : name;
                        },
                        valueOf: (e) => _n(e['total']),
                        moneyFmt: _moneyFmt,
                        onItemTap: (e) {
                          setState(() =>
                              _pay = e['paymentMethod']?.toString());
                          unawaited(_load());
                        },
                      ),
                    ],
                  ),
                ),
                PosReportCard(
                  title: _pay == null
                      ? 'Hóa đơn gốc'
                      : 'Hóa đơn · $_pay',
                  subtitle: '$_orderTotal hóa đơn · bấm để mở phiếu',
                  trailing: TextButton(
                    onPressed: _openAll,
                    child: Text(tr('Tất cả')),
                  ),
                  child: PosReportInvoiceList(
                    items: _orders,
                    moneyFmt: _moneyFmt,
                    total: _orderTotal,
                    onOpen: _openSale,
                    onSeeAll: _openAll,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Công nợ khách + nhà cung cấp.
class PosDebtCombinedReportScreen extends StatefulWidget {
  const PosDebtCombinedReportScreen({super.key});

  @override
  State<PosDebtCombinedReportScreen> createState() =>
      _PosDebtCombinedReportScreenState();
}

class _PosDebtCombinedReportScreenState
    extends State<PosDebtCombinedReportScreen> {
  int _loadSeq = 0;
  /// Bấm một khách nợ: thu nợ, gọi, Zalo (chép tin nhắc nợ), sổ nợ, đơn bán.
  Future<void> _customerDebtActions(Map e) async {
    final id = '${e['id'] ?? ''}';
    final name = e['name']?.toString() ?? e['customerName']?.toString() ?? '';
    final phone = (e['phone'] ?? '').toString().replaceAll(RegExp(r'\D'), '');
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final money = NumberFormat('#,##0', 'vi_VN');
    final a = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(trName(name), style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(tr('Công nợ ${money.format(_n(e['currentDebt'] ?? e['debt']))} đ'
                '${_n(e['debtOver90']) > 0 ? ' · quá 90 ngày ${money.format(_n(e['debtOver90']))} đ' : ''}')),
          ),
          ListTile(leading: const Icon(Icons.fact_check_outlined), title: Text(tr('Xem nợ từ những đơn nào')), onTap: () => Navigator.pop(ctx, 'detail')),
          if (perm.canEdit('PosCustomers'))
            ListTile(leading: const Icon(Icons.payments_outlined), title: Text(tr('Thu nợ')), onTap: () => Navigator.pop(ctx, 'collect')),
          if (phone.isNotEmpty) ...[
            ListTile(leading: const Icon(Icons.call_outlined), title: Text(tr('Gọi $phone')), onTap: () => Navigator.pop(ctx, 'call')),
            ListTile(
                leading: const Icon(Icons.chat_outlined),
                title: Text(tr('Zalo — đã chép tin nhắc nợ')),
                onTap: () => Navigator.pop(ctx, 'zalo')),
          ],
          ListTile(leading: const Icon(Icons.copy), title: Text(tr('Chép tin nhắc nợ')), onTap: () => Navigator.pop(ctx, 'copy')),
          if (perm.canView('PosCustomers'))
            ListTile(leading: const Icon(Icons.menu_book_outlined), title: Text(tr('Sổ đối chiếu công nợ')), onTap: () => Navigator.pop(ctx, 'statement')),
          ListTile(leading: const Icon(Icons.receipt_long_outlined), title: Text(tr('Đơn bán của khách')), onTap: () => Navigator.pop(ctx, 'sales')),
        ]),
      ),
    );
    if (!mounted || a == null) return;
    final msg = posDebtReminderText(e, money);
    switch (a) {
      case 'detail':
        await showPosPartyDebtDetail(context,
            isCustomer: true, id: id, name: name, phone: (e['phone'] ?? '').toString(), debt: _n(e['currentDebt'] ?? e['debt']));
      case 'collect':
        final res = await _api.getPosCustomerById(id);
        if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
        final ok = await showPosCustomerDebtCollectDialog(context,
            customer: PosCustomer.fromJson(Map<String, dynamic>.from(res['data'] as Map)));
        if (ok == true) await _load();
      case 'call':
        await launchUrl(Uri(scheme: 'tel', path: phone));
      case 'zalo':
        await Clipboard.setData(ClipboardData(text: msg));
        await launchUrl(Uri.parse('https://zalo.me/$phone'), mode: LaunchMode.externalApplication);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: msg));
        NotificationOverlayManager().showSuccess(title: 'Đã chép tin nhắc nợ', message: tr(msg));
      case 'statement':
        await showPosDebtStatementPage(
          context,
          title: name,
          subtitle: tr('Công nợ hiện tại ${money.format(_n(e['currentDebt'] ?? e['debt']))} đ'),
          loader: (from, to) => _api.getPosCustomerStatement(id, from, to),
          increaseLabel: 'Phát sinh nợ',
          decreaseLabel: 'Đã thu / trả hàng',
        );
      case 'sales':
        PosReportOpen.sales(context, from: _time.from, to: _time.to, customerId: id, customerName: name);
    }
  }

  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  final _searchCtrl = TextEditingController();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  int _party = 0;
  bool _includeZero = false;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _customers;
  Map<String, dynamic>? _suppliers;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final q = _searchCtrl.text.trim();
    final results = await Future.wait([
      _api.getPosCustomerDebtReport(
        search: q.isEmpty ? null : q,
        includeZeroDebt: _includeZero,
      ),
      _api.getPosSupplierDebtReport(
        search: q.isEmpty ? null : q,
        includeZeroDebt: _includeZero,
      ),
    ]);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      // Mất mạng / lỗi máy chủ: trước đây hiện «không có công nợ» như thể mọi khách / NCC đã trả hết.
      _error = _loadErrorOf(results[0]) ?? _loadErrorOf(results[1]);
      _customers = results[0]['isSuccess'] == true && results[0]['data'] is Map
          ? Map<String, dynamic>.from(results[0]['data'] as Map)
          : null;
      _suppliers = results[1]['isSuccess'] == true && results[1]['data'] is Map
          ? Map<String, dynamic>.from(results[1]['data'] as Map)
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final kh = _maps(_customers?['items']);
    final ncc = _maps(_suppliers?['items']);
    List<double> aging(Map<String, dynamic>? d, List<Map<String, dynamic>> rows) {
      double sumOf(String key) => rows.fold<double>(0, (a, e) => a + _n(e[key]));
      return [
        _n(d?['sumDebt0To30']) != 0 ? _n(d?['sumDebt0To30']) : sumOf('debt0To30'),
        _n(d?['sumDebt31To60']) != 0 ? _n(d?['sumDebt31To60']) : sumOf('debt31To60'),
        _n(d?['sumDebt61To90']) != 0 ? _n(d?['sumDebt61To90']) : sumOf('debt61To90'),
        _n(d?['sumDebtOver90']) != 0 ? _n(d?['sumDebtOver90']) : sumOf('debtOver90'),
        // Nợ đầu kỳ / điều chỉnh không gắn chứng từ — không có tuổi nợ nhưng vẫn là nợ (để các cột cộng lại = tổng nợ).
        _n(d?['sumDebtOther']) != 0 ? _n(d?['sumDebtOther']) : sumOf('debtOther'),
      ];
    }
    String khName(Map<String, dynamic> e) => e['name']?.toString() ?? e['customerName']?.toString() ?? '—';
    double khDebt(Map<String, dynamic> e) => _n(e['currentDebt'] ?? e['debt']);
    void openSupplier(Map<String, dynamic> e) => unawaited(showPosPartyDebtDetail(
          context,
          isCustomer: false,
          id: '${e['id'] ?? ''}',
          name: e['name']?.toString() ?? '',
          phone: e['phone']?.toString(),
          debt: _n(e['currentDebt']),
        ));
    // Thẻ công nợ: cùng danh sách «items» máy chủ cộng ra tổng → bảng chi tiết khớp số trên thẻ.
    void customersSheet() => _kpiSheet(
          context,
          'Khách hàng nợ',
          [
            for (final e in kh)
              if (khDebt(e) != 0)
                ReportBreakdownRow(
                  label: khName(e),
                  value: khDebt(e),
                  caption: [
                    if (_n(e['openOrderCount']) > 0) '${_n(e['openOrderCount']).toInt()} HĐ còn nợ',
                    if (_n(e['debtOver90']) > 0) 'quá 90 ngày ${SboxFmt.money(_n(e['debtOver90']))}',
                  ].join(' · '),
                  onTap: () => unawaited(_customerDebtActions(e)),
                ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: 'Công nợ hiện tại',
        );
    void over90Sheet() => _kpiSheet(
          context,
          'Nợ khách quá 90 ngày',
          [
            for (final e in kh)
              if (_n(e['debtOver90']) != 0)
                ReportBreakdownRow(
                  label: khName(e),
                  value: _n(e['debtOver90']),
                  caption: 'Tổng nợ ${SboxFmt.money(khDebt(e))}',
                  onTap: () => unawaited(_customerDebtActions(e)),
                ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: 'Công nợ hiện tại',
        );
    void suppliersSheet() => _kpiSheet(
          context,
          'Phải trả nhà cung cấp',
          [
            for (final e in ncc)
              if (_n(e['currentDebt']) != 0)
                ReportBreakdownRow(
                  label: e['name']?.toString() ?? '—',
                  value: _n(e['currentDebt']),
                  caption: [
                    if (_n(e['openReceiptCount']) > 0) '${_n(e['openReceiptCount']).toInt()} phiếu nhập còn nợ',
                    if (_n(e['debtOver90']) > 0) 'quá 90 ngày ${SboxFmt.money(_n(e['debtOver90']))}',
                  ].join(' · '),
                  onTap: () => openSupplier(e),
                ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: 'Công nợ hiện tại',
        );
    void netSheet() => _kpiSheet(
          context,
          'Chênh lệch thu − trả',
          [
            ReportBreakdownRow(
              label: tr('Khách hàng nợ (phải thu)'),
              value: _n(_customers?['sumDebt']),
              caption: '${kh.where((e) => khDebt(e) > 0).length} khách',
              onTap: customersSheet,
            ),
            ReportBreakdownRow(
              label: tr('Phải trả nhà cung cấp'),
              value: _n(_suppliers?['sumDebt']),
              caption: '${ncc.where((e) => _n(e['currentDebt']) > 0).length} nhà cung cấp',
              valueText: '− ${SboxFmt.money(_n(_suppliers?['sumDebt']))}',
              onTap: suppliersSheet,
            ),
          ],
          subtitle: 'Phải thu − phải trả = ${SboxFmt.money(_n(_customers?['sumDebt']) - _n(_suppliers?['sumDebt']))}',
        );
    const agingKeys = ['debt0To30', 'debt31To60', 'debt61To90', 'debtOver90', 'debtOther'];
    const agingLabels = ['0–30 ngày', '31–60 ngày', '61–90 ngày', '> 90 ngày', 'Đầu kỳ / ĐC'];
    /// [party]: 0 cả hai, 1 chỉ khách, 2 chỉ NCC (mặc định theo lựa chọn đang lọc).
    void agingSheet(int i, [int? party]) {
      final key = agingKeys[i];
      final p = party ?? _party;
      _kpiSheet(
        context,
        'Tuổi nợ ${agingLabels[i]}',
        [
          if (p != 2)
            for (final e in kh)
              if (_n(e[key]) != 0)
                ReportBreakdownRow(
                    label: khName(e), value: _n(e[key]), caption: 'Khách hàng', onTap: () => unawaited(_customerDebtActions(e))),
          if (p != 1)
            for (final e in ncc)
              if (_n(e[key]) != 0)
                ReportBreakdownRow(
                    label: e['name']?.toString() ?? '—', value: _n(e[key]), caption: 'Nhà cung cấp', onTap: () => openSupplier(e)),
        ]..sort((a, b) => b.value.compareTo(a.value)),
        subtitle: 'Công nợ hiện tại',
      );
    }

    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Khách hàng nợ', value: SboxFmt.money(_n(_customers?['sumDebt'])), icon: Icons.person_outline, tone: SboxTone.danger,
            note: '${kh.where((e) => _n(e['currentDebt'] ?? e['debt']) > 0).length} khách', onTap: customersSheet),
        SboxKpi(label: 'Nợ khách quá 90 ngày', value: SboxFmt.money(_n(_customers?['sumDebtOver90'])), icon: Icons.warning_amber_rounded, tone: SboxTone.warning,
            note: 'Cần thu hồi gấp', onTap: over90Sheet),
        SboxKpi(label: 'Phải trả NCC', value: SboxFmt.money(_n(_suppliers?['sumDebt'])), icon: Icons.local_shipping_outlined, tone: SboxTone.violet,
            note: '${ncc.where((e) => _n(e['currentDebt']) > 0).length} nhà cung cấp', onTap: suppliersSheet),
        SboxKpi(
            label: 'Chênh lệch thu − trả',
            value: SboxFmt.money(_n(_customers?['sumDebt']) - _n(_suppliers?['sumDebt'])),
            icon: Icons.balance_outlined,
            tone: SboxTone.neutral,
            onTap: netSheet),
      ],
      charts: [
        SboxChartCard(
          title: 'Tuổi nợ',
          subtitle: 'Khách hàng và nhà cung cấp theo số ngày',
          child: SboxBarChart(
            labels: [for (final x in agingLabels) tr(x)],
            series: [
              if (_party != 2) SboxSeries(name: 'Khách nợ', values: aging(_customers, kh), color: SboxColors.danger),
              if (_party != 1) SboxSeries(name: 'Nợ NCC', values: aging(_suppliers, ncc), color: SboxColors.violet),
            ],
            onTapIndex: (i) => agingSheet(i),
          ),
        ),
        SboxChartCard(
          title: _party == 2 ? 'Nợ NCC lớn nhất' : 'Khách nợ nhiều nhất',
          onMore: _party == 2 ? suppliersSheet : customersSheet,
          child: SboxRankList(
            onTap: (s) {
              if (_party == 2) {
                final e = ncc.where((x) => (x['name']?.toString() ?? '—') == s.label).firstOrNull;
                if (e != null) openSupplier(e);
              } else {
                final e = kh.where((x) => khName(x) == s.label).firstOrNull;
                if (e != null) unawaited(_customerDebtActions(e));
              }
            },
            color: _party == 2 ? SboxColors.violet : SboxColors.danger,
            items: _party == 2
                ? [for (final e in ncc) SboxSlice(e['name']?.toString() ?? '—', _n(e['currentDebt']))]
                : [for (final e in kh) SboxSlice(e['name']?.toString() ?? e['customerName']?.toString() ?? '—', _n(e['currentDebt'] ?? e['debt']))],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Báo cáo công nợ',
      exportModule: 'PosReportDebt',
      time: _time,
      showTimeFilter: true,
      pngKey: _pngKey,
      onTimeChanged: (s) async {
        setState(() => _time = s);
      },
      onRefresh: _load,
      onExportExcel: () => unawaited(PosReportExport.excel(
        context: context,
        title: 'Báo cáo công nợ',
        sheetName: 'Cong no',
        filePrefix: 'POS_CongNo',
        // Công nợ là số dư hiện tại, không theo kỳ đang chọn (kỳ chỉ dùng khi mở đơn bán của khách).
        periodLabel: 'Công nợ hiện tại lúc ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}',
        filterLabel: [
          'Tất cả',
          'Khách hàng',
          'NCC',
        ][_party] +
            (_includeZero ? ' · gồm dư 0' : '') +
            (_searchCtrl.text.trim().isEmpty ? '' : ' · Tìm: ${_searchCtrl.text.trim()}'),
        summaryLines: [
          if (_party != 2) _moneyLine('Tổng nợ khách hàng', kh.fold<double>(0, (a, e) => a + khDebt(e))),
          if (_party != 1) _moneyLine('Tổng nợ nhà cung cấp', ncc.fold<double>(0, (a, e) => a + _n(e['currentDebt']))),
        ],
        headers: const [
          'Loại',
          'Mã',
          'Tên',
          'SĐT',
          'Công nợ',
          'HĐ mở',
          '0–30',
          '31–60',
          '61–90',
          '>90',
          'Nợ đầu kỳ / điều chỉnh',
        ],
        rows: [
          if (_party != 2)
            for (final e in kh)
              [
                'KH',
                e['customerCode'] ?? '',
                e['name'] ?? e['customerName'] ?? '',
                e['phone'] ?? '',
                _n(e['currentDebt'] ?? e['debt']),
                _n(e['openOrderCount']).toInt(),
                _n(e['debt0To30']),
                _n(e['debt31To60']),
                _n(e['debt61To90']),
                _n(e['debtOver90']),
                _n(e['debtOther']),
              ],
          if (_party != 1)
            for (final e in ncc)
              [
                'NCC',
                e['supplierCode'] ?? '',
                e['name'] ?? '',
                e['phone'] ?? '',
                _n(e['currentDebt']),
                // NCC: số phiếu nhập còn nợ (trước đây đọc nhầm openOrderCount → luôn 0).
                _n(e['openReceiptCount']).toInt(),
                _n(e['debt0To30']),
                _n(e['debt31To60']),
                _n(e['debt61To90']),
                _n(e['debtOver90']),
                _n(e['debtOther']),
              ],
        ],
      )),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_CongNo',
      )),
      // Ô tìm + loại + «gồm dư 0» (3 dòng) → mở màn thu gọn còn 1 dòng tóm tắt, bấm để mở.
      filterBar: ReportFilterCollapse(
        storageKey: 'pos_debt_combined',
        summary: [
          const ['Khách hàng + NCC', 'Khách hàng', 'Nhà cung cấp'][_party],
          if (_includeZero) 'gồm dư 0',
          if (_searchCtrl.text.trim().isNotEmpty) 'tìm «${_searchCtrl.text.trim()}»',
        ].join(' · '),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: tr('Tìm khách / NCC'),
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _load(),
            ),
            const SizedBox(height: 8),
            PosReportChipBar(
              labels: const ['Tất cả', 'Khách hàng', 'NCC'],
              selected: _party,
              onSelected: (i) => setState(() => _party = i),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: FilterChip(
                label: Text(tr('Gồm dư 0')),
                selected: _includeZero,
                onSelected: (v) {
                  setState(() => _includeZero = v);
                  _load();
                },
              ),
            ),
          ],
        ),
      ),
      body: _loading
          ? _loadingBody()
          : _error != null
          ? _errorBody(_error!, _load)
          : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                if (_party != 2)
                  PosReportCard(
                    title: 'Công nợ khách hàng',
                    child: Column(
                      children: [
                        PosReportMetricTiles(
                          moneyFmt: _moneyFmt,
                          onTileTap: (i) {
                            if (i == 0) {
                              customersSheet();
                            } else if (i == 1) {
                              agingSheet(0, 1);
                            } else {
                              over90Sheet();
                            }
                          },
                          tiles: [
                            (
                              label: 'Tổng nợ',
                              value: _n(_customers?['sumDebt']),
                              color: Colors.red.shade700,
                            ),
                            (
                              label: '0–30 ngày',
                              value: _n(_customers?['sumDebt0To30']),
                              color: PosTheme.kiotBlue,
                            ),
                            (
                              label: '>90 ngày',
                              value: _n(_customers?['sumDebtOver90']),
                              color: Colors.orange.shade800,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        PosReportRankList(
                          items: kh.take(30).toList(),
                          labelOf: (e) => trName(e['name']?.toString() ??
                              e['customerName']?.toString() ??
                              '—'),
                          valueOf: (e) => _n(e['currentDebt'] ?? e['debt']),
                          moneyFmt: _moneyFmt,
                          onItemTap: (e) => _customerDebtActions(e),
                        ),
                      ],
                    ),
                  ),
                if (_party != 1)
                  PosReportCard(
                    title: 'Công nợ nhà cung cấp',
                    child: Column(
                      children: [
                        PosReportMetricTiles(
                          moneyFmt: _moneyFmt,
                          onTileTap: (i) {
                            if (i == 2) {
                              agingSheet(3, 2);
                            } else {
                              suppliersSheet();
                            }
                          },
                          tiles: [
                            (
                              label: 'Tổng nợ',
                              value: _n(_suppliers?['sumDebt']),
                              color: Colors.red.shade700,
                            ),
                            (
                              label: 'NCC',
                              value: _n(_suppliers?['totalSuppliers']),
                              color: PosTheme.kiotBlue,
                            ),
                            (
                              label: '>90 ngày',
                              value: _n(_suppliers?['sumDebtOver90']),
                              color: Colors.orange.shade800,
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        PosReportRankList(
                          items: ncc.take(30).toList(),
                          labelOf: (e) => e['name']?.toString() ?? '—',
                          valueOf: (e) => _n(e['currentDebt']),
                          moneyFmt: _moneyFmt,
                          onItemTap: (e) => showPosPartyDebtDetail(
                            context,
                            isCustomer: false,
                            id: '${e['id'] ?? ''}',
                            name: e['name']?.toString() ?? '',
                            phone: e['phone']?.toString(),
                            debt: _n(e['currentDebt']),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Tin nhắn nhắc nợ (Zalo / SMS) cho một dòng báo cáo công nợ khách.
String posDebtReminderText(Map e, NumberFormat money) {
  final over = (e['debtOver90'] as num? ?? 0) + (e['debt61To90'] as num? ?? 0) + (e['debt31To60'] as num? ?? 0);
  return 'Chào ${e['name'] ?? e['customerName'] ?? 'anh/chị'}, cửa hàng xin nhắc khoản công nợ hiện tại '
      '${money.format(e['currentDebt'] ?? e['debt'] ?? 0)} đ'
      '${over > 0 ? ' (trong đó ${money.format(over)} đ đã quá 30 ngày)' : ''}. '
      'Anh/chị vui lòng sắp xếp thanh toán giúp cửa hàng. Cảm ơn anh/chị!';
}

/// Lợi nhuận gộp — không gộp PTTT / nhân viên / HĐĐT.
class PosProfitOnlyReportScreen extends StatefulWidget {
  const PosProfitOnlyReportScreen({super.key});

  @override
  State<PosProfitOnlyReportScreen> createState() =>
      _PosProfitOnlyReportScreenState();
}

class _PosProfitOnlyReportScreenState extends State<PosProfitOnlyReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisWeek);
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  Map<String, dynamic>? _prev;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final prevF = _prevSalesSummary(_api, _time);
    final res = await _api.getPosSalesReportSummary(from: _time.from, to: _time.to);
    final prev = await prevF;
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _prev = prev;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final revenue = _n(_data?['totalRevenue']);
    final cogs = _n(_data?['totalCogs']);
    final profit = _n(_data?['totalProfit']);
    final margin = _n(_data?['profitMarginPct']);
    final days = _maps(_data?['profitByDay']);
    final hasPrev = _prev != null;
    void openDay(Map<String, dynamic> d) {
      final r = _bizDayRange(d['date']);
      if (r != null) unawaited(PosReportOpen.sales(context, from: r.$1, to: r.$2));
    }

    void openAll() => unawaited(PosReportOpen.sales(context, from: _time.from, to: _time.to));
    // Theo ngày (profitByDay — cùng nguồn máy chủ cộng ra tổng kỳ); bấm ngày → hóa đơn ngày đó.
    void daySheet(String title, double Function(Map<String, dynamic> d) valueOf,
            {String Function(num v)? format, String Function(Map<String, dynamic> d)? captionOf}) =>
        _kpiSheet(
          context,
          title,
          _dayRows(days, valueOf, captionOf: captionOf, onTap: openDay),
          subtitle: _time.displayLabel,
          format: format,
          actionLabel: 'Xem hóa đơn trong kỳ',
          onAction: openAll,
        );
    double marginOf(Map<String, dynamic> d) => _n(d['revenue']) == 0 ? 0 : _n(d['profit']) / _n(d['revenue']) * 100;
    void profitSheet() => daySheet('Lợi nhuận gộp theo ngày', (d) => _n(d['profit']),
        captionOf: (d) => 'DT ${SboxFmt.money(_n(d['revenue']))} · GV ${SboxFmt.money(_n(d['cogs']))}');
    void revenueSheet() =>
        daySheet('Doanh thu theo ngày', (d) => _n(d['revenue']), captionOf: (d) => '${_n(d['count']).toInt()} hóa đơn');
    void cogsSheet() => daySheet('Giá vốn theo ngày', (d) => _n(d['cogs']),
        captionOf: (d) => 'DT ${SboxFmt.money(_n(d['revenue']))}');
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Lợi nhuận gộp', value: SboxFmt.money(profit), icon: Icons.trending_up_rounded, tone: SboxTone.success,
            current: profit, previous: hasPrev ? _n(_prev!['totalProfit']) : null, compareLabel: _vsPrev, onTap: profitSheet),
        SboxKpi(label: 'Doanh thu', value: SboxFmt.money(revenue), icon: Icons.payments_outlined,
            current: revenue, previous: hasPrev ? _n(_prev!['totalRevenue']) : null, compareLabel: _vsPrev, onTap: revenueSheet),
        SboxKpi(label: 'Giá vốn', value: SboxFmt.money(cogs), icon: Icons.inventory_2_outlined, tone: SboxTone.warning,
            current: cogs, previous: hasPrev ? _n(_prev!['totalCogs']) : null, higherIsBetter: false, compareLabel: _vsPrev,
            onTap: cogsSheet),
        SboxKpi(label: 'Biên lợi nhuận', value: SboxFmt.pct(margin), icon: Icons.percent_rounded, tone: SboxTone.violet,
            current: margin, previous: hasPrev ? _n(_prev!['profitMarginPct']) : null, compareLabel: _vsPrev,
            onTap: () => daySheet('Biên lợi nhuận theo ngày', marginOf,
                format: SboxFmt.pct, captionOf: (d) => 'LN ${SboxFmt.money(_n(d['profit']))}')),
      ],
      charts: [
        SboxChartCard(
          title: 'Doanh thu – giá vốn – lợi nhuận',
          subtitle: _time.displayLabel,
          wide: true,
          onMore: profitSheet,
          child: SboxLineChart(
            onTapIndex: (i) => openDay(days[i]),
            labels: [for (final d in days) sboxDayLabel(d['date'])],
            series: [
              SboxSeries(name: 'Doanh thu', values: [for (final d in days) _n(d['revenue'])]),
              SboxSeries(name: 'Giá vốn', values: [for (final d in days) _n(d['cogs'])], color: SboxColors.warning),
              SboxSeries(name: 'Lợi nhuận', values: [for (final d in days) _n(d['profit'])], color: SboxColors.success),
            ],
          ),
        ),
      ],
    );

    return PosReportMobileScaffold(
      title: 'Báo cáo lợi nhuận',
      exportModule: 'PosReportProfit',
      time: _time,
      pngKey: _pngKey,
      onExportExcel: () => unawaited(PosReportExport.excel(
        context: context,
        title: 'Báo cáo lợi nhuận',
        sheetName: 'Loi nhuan',
        filePrefix: 'POS_LoiNhuan',
        periodLabel: _time.exportLabel,
        // Theo ngày như biểu đồ + dòng tổng (trước đây file chỉ có 4 số tổng).
        headers: const ['Ngày', 'Số HĐ', 'Doanh thu', 'Giá vốn', 'Lợi nhuận', 'Biên LN %'],
        rows: [
          for (final d in days)
            [
              _fmtDay(d['date']),
              _n(d['count']).toInt(),
              _n(d['revenue']),
              _n(d['cogs']),
              _n(d['profit']),
              double.parse(marginOf(d).toStringAsFixed(2)),
            ],
          ['Tổng cộng', _n(_data?['orderCount'] ?? days.fold<double>(0, (a, d) => a + _n(d['count']))).toInt(), revenue, cogs, profit, double.parse(margin.toStringAsFixed(2))],
        ],
      )),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_LoiNhuan',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'Lợi nhuận gộp',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => [profitSheet, revenueSheet, cogsSheet][i](),
                        tiles: [
                          (label: 'Lợi nhuận', value: profit, color: SboxColors.successText),
                          (label: 'Doanh thu', value: revenue, color: PosTheme.kiotBlue),
                          (label: 'Giá vốn', value: cogs, color: Colors.amber.shade700),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        tr('Biên LN: ${SboxFmt.pct(margin)}'),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: PosTheme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

/// Chi phí từ sổ quỹ (phiếu chi).
class PosExpenseReportScreen extends StatefulWidget {
  const PosExpenseReportScreen({super.key});

  @override
  State<PosExpenseReportScreen> createState() => _PosExpenseReportScreenState();
}

class _PosExpenseReportScreenState extends State<PosExpenseReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  String? _category;
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosExpenseReport(from: _time.from, to: _time.to);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cats = _maps(_data?['byCategory']);
    final items = _maps(_data?['items'])
        .where((e) =>
            _category == null || e['category']?.toString() == _category)
        .toList();
    final catLabels = [
      'Tất cả',
      ...cats.map((e) => e['category']?.toString() ?? 'Khác'),
    ];
    final catSelected = _category == null
        ? 0
        : catLabels.indexWhere((l) => l == _category).clamp(0, catLabels.length - 1);
    // Biểu đồ theo ngày cộng trên toàn kỳ (byDay); trước đây cộng từ 80 phiếu mới nhất nên kỳ dài thiếu ngày.
    final serverDay = _expenseByDay(_data, _category);
    final expDay = serverDay ?? _sumByDay(items, 'transactionDate', (e) => _n(e['amount']));
    final sortedCats = [...cats]..sort((a, b) => _n(b['total']).compareTo(_n(a['total'])));
    final totalExp = _n(_data?['total']);
    final dayCount = expDay.labels.isEmpty ? 0 : expDay.labels.length;
    void filterCat(Map<String, dynamic> e) => setState(() => _category = e['category']?.toString() ?? 'Khác');
    // byCategory: máy chủ tổng hợp cả kỳ (cùng nguồn với «Tổng chi phí» / «Số phiếu chi»).
    void catSheet(String title, {required bool byCount}) => _kpiSheet(
          context,
          title,
          [
            for (final e in sortedCats)
              ReportBreakdownRow(
                label: '${e['category'] ?? 'Khác'}',
                value: byCount ? _n(e['count']) : _n(e['total']),
                caption: byCount ? SboxFmt.money(_n(e['total'])) : '${_n(e['count']).toInt()} phiếu chi',
                onTap: _closeSheetThen(context, () => filterCat(e)),
              ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: _time.displayLabel,
          format: byCount ? (v) => _countFmt(v, 'phiếu') : null,
        );
    void daySheet() => _kpiSheet(
          context,
          'Chi theo ngày',
          [
            for (var i = 0; i < expDay.labels.length; i++)
              ReportBreakdownRow(label: expDay.labels[i], value: expDay.values[i]),
          ],
          // Danh sách phiếu chỉ gồm 80 phiếu mới nhất → nói rõ khi kỳ có nhiều phiếu hơn.
          subtitle: [
            _category ?? _time.displayLabel,
            if (serverDay == null && _n(_data?['count']) > _maps(_data?['items']).length)
              'theo ${_maps(_data?['items']).length} phiếu gần nhất',
          ].join(' · '),
        );
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(
            label: 'Tổng chi phí',
            value: SboxFmt.money(totalExp),
            icon: Icons.money_off_csred_outlined,
            tone: SboxTone.danger,
            // Tiền nhập hàng / hoàn trả khách / hoàn cọc không phải chi phí (khớp KQKD) — ghi rõ để khỏi thắc mắc.
            note: _n(_data?['excludedTotal']) > 0
                ? 'Không tính ${SboxFmt.money(_n(_data?['excludedTotal']))} nhập hàng / hoàn trả'
                : _time.displayLabel,
            onTap: () => catSheet('Chi phí theo khoản mục', byCount: false)),
        SboxKpi(label: 'Số phiếu chi', value: SboxFmt.number(_n(_data?['count'])), icon: Icons.receipt_outlined, tone: SboxTone.neutral,
            onTap: () => catSheet('Số phiếu chi theo khoản mục', byCount: true)),
        SboxKpi(
            label: 'Khoản chi lớn nhất',
            value: sortedCats.isEmpty ? '—' : '${sortedCats.first['category'] ?? 'Khác'}',
            valueIsName: true,
            icon: Icons.pie_chart_outline_rounded,
            tone: SboxTone.warning,
            note: sortedCats.isEmpty ? null : SboxFmt.money(_n(sortedCats.first['total'])),
            onTap: sortedCats.isEmpty ? null : () => filterCat(sortedCats.first)),
        SboxKpi(label: 'Chi TB / ngày có chi', value: SboxFmt.money(dayCount > 0 ? totalExp / dayCount : 0), icon: Icons.calendar_today_outlined, tone: SboxTone.violet,
            onTap: daySheet),
      ],
      charts: [
        SboxChartCard(
          title: 'Chi theo ngày',
          subtitle: _category ?? 'Tất cả khoản mục',
          onMore: daySheet,
          child: SboxBarChart(labels: expDay.labels, series: [SboxSeries(name: 'Chi', values: expDay.values, color: SboxColors.danger)]),
        ),
        SboxChartCard(
          title: 'Cơ cấu chi phí',
          child: SboxDonutChart(
            centerValue: SboxFmt.compact(totalExp),
            centerLabel: 'Tổng chi',
            slices: [for (final c in cats) SboxSlice('${c['category'] ?? 'Khác'}', _n(c['total']))],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Báo cáo chi phí',
      exportModule: 'PosReportExpense',
      time: _time,
      pngKey: _pngKey,
      filterBar: catLabels.length > 1
          ? PosReportChipBar(
              labels: catLabels.take(8).toList(),
              selected: catSelected,
              onSelected: (i) => setState(() {
                _category = i == 0 ? null : catLabels[i];
              }),
            )
          : null,
      onExportExcel: () => unawaited(() async {
        // Đủ phiếu chi của kỳ (trước đây file chỉ có 80 phiếu mới nhất dù «Tổng chi» tính cả kỳ).
        final full = await _fetchAllCashItems(_api, '/api/pos/reports/expenses/summary', _time);
        if (!mounted) return;
        final rows = (full ?? _maps(_data?['items']))
            .where((e) => _category == null || e['category']?.toString() == _category)
            .toList();
        final double catTotal = _category == null
            ? _n(_data?['total'])
            : cats
                .where((c) => (c['category']?.toString() ?? 'Khác') == _category)
                .fold<double>(0, (a, c) => a + _n(c['total']));
        await PosReportExport.excel(
          context: this.context,
          title: 'Báo cáo chi phí',
          sheetName: 'Chi phi',
          filePrefix: 'POS_ChiPhi',
          periodLabel: _time.exportLabel,
          filterLabel: _category,
          headers: const ['Mã', 'Danh mục', 'Mô tả', 'PTTT', 'Ngày', 'Số tiền'],
          rows: [
            for (final e in rows)
              [
                e['transactionCode'] ?? '',
                e['category'] ?? '',
                e['description'] ?? '',
                // API trả mã («Cash») — ghi nhãn tiếng Việt như Sổ quỹ.
                _payMethodLabel(e['paymentMethod']),
                _fmtWallDtYear(e['transactionDate']),
                _n(e['amount']),
              ],
            if (rows.isNotEmpty) ['Tổng cộng', '', '', '', '', rows.fold<double>(0, (a, e) => a + _n(e['amount']))],
          ],
          summaryLines: [
            _moneyLine('Tổng chi phí', catTotal),
            if (full == null && _n(_data?['count']) > _maps(_data?['items']).length)
              'Chỉ xuất ${_maps(_data?['items']).length} phiếu gần nhất — thu hẹp kỳ để xuất đủ',
          ],
        );
      }()),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_ChiPhi',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'Tổng chi',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => catSheet(i == 0 ? 'Chi phí theo khoản mục' : 'Số phiếu chi theo khoản mục',
                            byCount: i != 0),
                        tiles: [
                          (
                            label: 'Tổng chi',
                            value: _n(_data?['total']),
                            color: Colors.red.shade700,
                          ),
                          (
                            label: 'Số phiếu',
                            value: _n(_data?['count']),
                            color: PosTheme.kiotBlue,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      PosReportRankList(
                        items: cats,
                        labelOf: (e) => trLabel(e['category']?.toString() ?? 'Khác'),
                        valueOf: (e) => _n(e['total']),
                        moneyFmt: _moneyFmt,
                        // Bấm nhóm chi → danh sách phiếu chi bên dưới lọc theo nhóm đó (bấm lại để bỏ lọc).
                        onItemTap: (e) => setState(() {
                          final c = e['category']?.toString() ?? 'Khác';
                          _category = _category == c ? null : c;
                        }),
                      ),
                    ],
                  ),
                ),
                PosReportCard(
                  title: _category == null ? 'Phiếu chi gần đây' : 'Phiếu chi · $_category',
                  child: items.isEmpty
                      ? const PosReportEmpty()
                      : Column(
                          children: [
                            for (var i = 0; i < items.length; i++) ...[
                              if (i > 0) const Divider(height: 14),
                              _txRow(items[i]),
                            ],
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  Widget _txRow(Map<String, dynamic> e) {
    final code = e['transactionCode']?.toString() ??
        e['category']?.toString() ??
        tr('Chi');
    final note = e['description']?.toString() ?? e['category']?.toString() ?? '';
    final amount = _n(e['amount']);
    return PosReportNavRow(
      onTap: () => PosReportOpen.cashTx(context, e),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  code,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF2B3437),
                  ),
                ),
                Text(
                  tr([note, _fmtWallDt(e['transactionDate'])]
                      .where((s) => s.isNotEmpty)
                      .join(' · ')),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
              ],
            ),
          ),
          PosReportMoneyLabel(amount, color: const Color(0xFFB42318)),
        ],
      ),
    );
  }
}

/// Doanh thu theo nhân viên.
class PosStaffRevenueReportScreen extends StatefulWidget {
  const PosStaffRevenueReportScreen({super.key});

  @override
  State<PosStaffRevenueReportScreen> createState() =>
      _PosStaffRevenueReportScreenState();
}

class _PosStaffRevenueReportScreenState
    extends State<PosStaffRevenueReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisWeek);
  bool _loading = true;
  bool _exporting = false;
  Map<String, dynamic>? _data;
  String? _error;
  Map<String, dynamic>? _prev;
  /// Người bán đang chọn (khóa ổn định «e:<id hồ sơ>» / «n:<tên>») — lọc hóa đơn và hàng đã bán.
  String? _staffKey;
  String? _staffName;
  /// Tên hiển thị của người đang xem (họ tên thay email) — _staffName giữ nguyên để lọc hóa đơn.
  String? _staffLabel;
  List<Map<String, dynamic>> _orders = [];
  int _orderTotal = 0;
  List<Map<String, dynamic>> _goods = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<String, dynamic>?> _summary(DateTime? from, DateTime? to) async {
    final r = await _api.getPosStaffSummary(from: from, to: to);
    return r['isSuccess'] == true && r['data'] is Map ? Map<String, dynamic>.from(r['data'] as Map) : null;
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final prevRange = sboxPreviousRange(_time.from, _time.to);
    final curF = _summary(_time.from, _time.to);
    final prevF = prevRange == null ? Future.value(null) : _summary(prevRange.$1, prevRange.$2);
    final ordersF = _fetchSalesOrders(_api, from: _time.from, to: _time.to, staffKey: _staffKey);
    // activeOnly: false — hàng nhân viên đã bán rồi ngừng kinh doanh vẫn tính (mặc định máy chủ chỉ lấy hàng đang bán).
    final goodsF = _api.getPosGoodsReportSummary(
        from: _time.from, to: _time.to, limit: 50, staffKey: _staffKey, activeOnly: false);
    final cur = await curF;
    final prev = await prevF;
    final orders = await ordersF;
    final goods = await goodsF;
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = cur == null ? 'Không tải được báo cáo — kiểm tra mạng rồi thử lại' : null;
      _data = cur;
      _prev = prev;
      _orderTotal = orders.$1;
      _orders = orders.$2;
      _goods = goods['isSuccess'] == true && goods['data'] is Map
          ? _maps((goods['data'] as Map)['topByRevenue'])
          : [];
    });
  }

  /// Tên hiển thị: họ tên tài khoản cho đơn ghi email (API mới trả displayName); soldBy chỉ để lọc.
  String _who(Map<String, dynamic> e) {
    final n = (e['displayName'] ?? e['soldBy'])?.toString().trim() ?? '';
    return n.isEmpty ? '—' : n;
  }

  void _select(Map<String, dynamic>? e) {
    final key = e?['staffKey']?.toString();
    setState(() {
      if (key == null || key == _staffKey) {
        _staffKey = null;
        _staffName = null;
        _staffLabel = null;
      } else {
        _staffKey = key;
        _staffName = e?['soldBy']?.toString();
        _staffLabel = e == null ? null : _who(e);
      }
    });
    unawaited(_load());
  }

  void _openSale(Map<String, dynamic> e) {
    unawaited(PosReportOpen.sale(context, '${e['id'] ?? e['Id'] ?? ''}'));
  }

  void _openAll() {
    unawaited(PosReportOpen.sales(
      context,
      from: _time.from,
      to: _time.to,
      soldBy: _staffName,
      soldByLabel: _staffLabel,
    ));
  }

  /// Excel đủ mọi hóa đơn trong kỳ (trước đây chỉ 40 hóa đơn đầu) + bảng tổng theo nhân viên.
  Future<void> _exportExcel(List<Map<String, dynamic>> staff) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final all = <Map<String, dynamic>>[];
    try {
      for (var page = 1; page <= 50; page++) {
        final r = await _fetchSalesOrders(_api,
            from: _time.from, to: _time.to, staffKey: _staffKey, pageSize: 200, page: page);
        all.addAll(r.$2);
        if (r.$2.length < 200 || all.length >= r.$1) break;
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
    if (!mounted) return;
    await PosReportExport.excel(
      context: context,
      title: 'Doanh thu theo nhân viên',
      sheetName: 'Hoa don',
      filePrefix: 'POS_DTNhanVien',
      periodLabel: _time.exportLabel,
      filterLabel: _staffLabel ?? _staffName,
      headers: _invoiceExcelHeaders,
      rows: _invoiceExcelRowsWithTotal(all),
      summaryLines: [
        for (final e in staff)
          '${_who(e)}: ${_n(e['orderCount']).toInt()} HĐ · ${_moneyFmt.format(_n(e['revenue']))}'
              '${e.containsKey('profit') ? ' · LN ${_moneyFmt.format(_n(e['profit']))}' : ''}',
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final staff = _maps(_data?['staff']);
    final showProfit = staff.any((e) => e.containsKey('profit'));
    final total = _n(_data?['totalRevenue']);
    final prevByKey = <String, double>{for (final e in _maps(_prev?['staff'])) '${e['staffKey']}': _n(e['revenue'])};
    final best = staff.isEmpty ? null : staff.first;
    // Theo người bán (cùng danh sách «staff» máy chủ cộng ra tổng); bấm dòng → lọc báo cáo theo người đó.
    void staffSheet(String title, double Function(Map<String, dynamic> e) valueOf,
            {String Function(num v)? format, required String Function(Map<String, dynamic> e) captionOf}) =>
        _kpiSheet(
          context,
          title,
          [
            for (final e in staff)
              ReportBreakdownRow(
                label: _who(e),
                value: valueOf(e),
                caption: captionOf(e),
                onTap: _closeSheetThen(context, () {
                  if ('${e['staffKey']}' != _staffKey) _select(e);
                }),
              ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: _time.displayLabel,
          format: format,
        );
    void revenueSheet() => staffSheet('Doanh thu theo nhân viên', (e) => _n(e['revenue']),
        captionOf: (e) => '${_n(e['orderCount']).toInt()} hóa đơn · ${SboxFmt.pct(_n(e['sharePct']))}');
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Doanh thu', value: SboxFmt.money(total), icon: Icons.payments_outlined,
            current: total, previous: _prev == null ? null : _n(_prev?['totalRevenue']), compareLabel: _vsPrev,
            note: '${_n(_data?['orderCount']).toInt()} hóa đơn', onTap: revenueSheet),
        SboxKpi(label: 'Nhân viên có bán', value: SboxFmt.number(staff.length), icon: Icons.badge_outlined, tone: SboxTone.violet,
            note: 'TB ${SboxFmt.money(staff.isEmpty ? 0 : total / staff.length)} / người',
            onTap: () => staffSheet('Số hóa đơn theo nhân viên', (e) => _n(e['orderCount']),
                format: (v) => _countFmt(v, 'HĐ'), captionOf: (e) => SboxFmt.money(_n(e['revenue'])))),
        if (showProfit)
          SboxKpi(label: 'Lợi nhuận gộp', value: SboxFmt.money(_n(_data?['totalProfit'])), icon: Icons.trending_up, tone: SboxTone.success,
              note: total > 0 ? 'Biên ${SboxFmt.pct(_n(_data?['totalProfit']) / total * 100)}' : null,
              onTap: () => staffSheet('Lợi nhuận gộp theo nhân viên', (e) => _n(e['profit']),
                  captionOf: (e) => 'DT ${SboxFmt.money(_n(e['revenue']))}'))
        else
          SboxKpi(label: 'TB / hóa đơn', value: SboxFmt.money(_n(_data?['orderCount']) > 0 ? total / _n(_data?['orderCount']) : 0),
              icon: Icons.receipt_long_outlined, tone: SboxTone.neutral,
              onTap: () => staffSheet('TB / hóa đơn theo nhân viên', (e) => _n(e['avgOrder']),
                  captionOf: (e) => '${_n(e['orderCount']).toInt()} hóa đơn')),
        SboxKpi(
            label: 'Bán tốt nhất',
            value: best == null ? '—' : _who(best),
            valueIsName: true,
            icon: Icons.emoji_events_outlined,
            tone: SboxTone.success,
            note: best == null ? null : '${SboxFmt.money(_n(best['revenue']))} · ${SboxFmt.pct(_n(best['sharePct']))}',
            // Lọc hóa đơn / hàng đã bán theo người bán tốt nhất (bấm lại để bỏ lọc).
            onTap: best == null ? null : () => _select(best)),
      ],
      charts: [
        SboxChartCard(
          title: 'Doanh thu kỳ này và kỳ trước',
          subtitle: _time.displayLabel,
          onMore: revenueSheet,
          child: SboxBarChart(
            onTapIndex: (i) {
              final e = staff.take(10).elementAtOrNull(i);
              if (e != null && '${e['staffKey']}' != _staffKey) _select(e);
            },
            labels: [for (final e in staff.take(10)) trName(_who(e))],
            series: [
              SboxSeries(name: 'Kỳ này', values: [for (final e in staff.take(10)) _n(e['revenue'])]),
              if (_prev != null)
                SboxSeries(name: 'Kỳ trước', values: [for (final e in staff.take(10)) prevByKey['${e['staffKey']}'] ?? 0], color: SboxColors.slate300),
            ],
          ),
        ),
        SboxChartCard(
          title: 'Tỷ trọng doanh thu',
          child: SboxDonutChart(
            centerValue: SboxFmt.compact(total),
            centerLabel: 'Doanh thu',
            slices: [for (final e in staff) SboxSlice(_who(e), _n(e['revenue']))],
          ),
        ),
      ],
    );

    return PosReportMobileScaffold(
      title: 'Doanh thu theo nhân viên',
      exportModule: 'PosReportStaffRevenue',
      time: _time,
      pngKey: _pngKey,
      filterBar: _staffKey == null
          ? null
          : Align(
              alignment: Alignment.centerLeft,
              child: InputChip(
                avatar: const Icon(Icons.badge_outlined, size: 18),
                label: Text(tr('Đang xem: ${_staffLabel ?? _staffName ?? ''}')),
                onDeleted: () => _select(null),
                deleteButtonTooltipMessage: tr('Bỏ lọc nhân viên'),
              ),
            ),
      onExportExcel: _exporting ? null : () => unawaited(_exportExcel(staff)),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_DTNhanVien',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                Text(tr('Theo người bán · bấm một dòng để xem hóa đơn và hàng đã bán của người đó'),
                    style: SboxType.smallStyle(SboxColors.textMuted)),
                const SizedBox(height: 6),
                SboxCard(
                  padding: EdgeInsets.zero,
                  child: SboxDataTable<Map<String, dynamic>>(
                    rows: staff,
                    paginate: false,
                    emptyTitle: 'Chưa có bán hàng trong kỳ',
                    selectedRow: staff.where((e) => '${e['staffKey']}' == _staffKey).firstOrNull,
                    onRowTap: _select,
                    columns: [
                      SboxColumn(label: 'Nhân viên', primary: true, flex: 3, minWidth: 160, text: _who),
                      SboxColumn(label: 'Hóa đơn', numeric: true, minWidth: 80, text: (e) => SboxFmt.number(_n(e['orderCount'])),
                          sortValue: (e) => _n(e['orderCount'])),
                      SboxColumn(label: 'SL hàng', numeric: true, minWidth: 80, hideOnMobile: true,
                          text: (e) => _qtyFmt.format(_n(e['itemQty'])), sortValue: (e) => _n(e['itemQty'])),
                      SboxColumn(label: 'Doanh thu', numeric: true, minWidth: 120, text: (e) => SboxFmt.money(_n(e['revenue'])),
                          sortValue: (e) => _n(e['revenue'])),
                      SboxColumn(label: 'TB / HĐ', numeric: true, minWidth: 110, hideOnMobile: true,
                          text: (e) => SboxFmt.money(_n(e['avgOrder'])), sortValue: (e) => _n(e['avgOrder'])),
                      if (showProfit)
                        SboxColumn(label: 'Lợi nhuận', numeric: true, minWidth: 120, hideOnMobile: true,
                            text: (e) => SboxFmt.money(_n(e['profit'])), sortValue: (e) => _n(e['profit'])),
                      SboxColumn(label: 'Tỷ trọng', numeric: true, minWidth: 80, hideOnMobile: true,
                          text: (e) => SboxFmt.pct(_n(e['sharePct']))),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                PosReportCard(
                  title: _staffKey == null ? 'Hàng đã bán' : 'Hàng đã bán · ${_staffLabel ?? _staffName}',
                  subtitle: '${_goods.length} mặt hàng · bấm để xem chi tiết hàng',
                  child: _goods.isEmpty
                      ? const PosReportEmpty()
                      : Column(
                          children: [
                            for (var i = 0; i < _goods.length; i++) ...[
                              if (i > 0) const Divider(height: 14),
                              PosReportNavRow(
                                onTap: () => PosReportOpen.productMenu(context,
                                    id: '${_goods[i]['productId'] ?? ''}',
                                    name: '${_goods[i]['productName'] ?? ''}',
                                    from: _time.from,
                                    to: _time.to),
                                child: Row(children: [
                                  Expanded(
                                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                      Text('${_goods[i]['productName'] ?? ''}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                      Text(tr('SL ${_qtyFmt.format(_n(_goods[i]['qty']))} · ${_n(_goods[i]['orderCount']).toInt()} HĐ'),
                                          style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                                    ]),
                                  ),
                                  PosReportMoneyLabel(_n(_goods[i]['revenue']), color: const Color(0xFF2B3437)),
                                ]),
                              ),
                            ],
                          ],
                        ),
                ),
                PosReportCard(
                  title: _staffKey == null ? 'Hóa đơn gốc' : 'Hóa đơn · ${_staffLabel ?? _staffName}',
                  subtitle: '$_orderTotal hóa đơn · bấm để mở phiếu',
                  trailing: TextButton(
                    onPressed: _openAll,
                    child: Text(tr('Tất cả')),
                  ),
                  child: PosReportInvoiceList(
                    items: _orders,
                    moneyFmt: _moneyFmt,
                    total: _orderTotal,
                    onOpen: _openSale,
                    onSeeAll: _openAll,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Sổ quỹ — thu / chi / tồn kỳ.
class PosCashbookReportScreen extends StatefulWidget {
  const PosCashbookReportScreen({super.key});

  @override
  State<PosCashbookReportScreen> createState() => _PosCashbookReportScreenState();
}

class _PosCashbookReportScreenState extends State<PosCashbookReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  int _cashKind = 0;
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosCashbookReport(from: _time.from, to: _time.to);
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final items = _maps(_data?['items']).where((e) {
      if (_cashKind == 0) return true;
      final income = e['type']?.toString().toLowerCase() == 'income';
      return _cashKind == 1 ? income : !income;
    }).toList();
    final all = _maps(_data?['items']);
    bool isIncome(Map<String, dynamic> e) => e['type']?.toString().toLowerCase() == 'income';
    // Theo ngày: server tổng hợp toàn kỳ (danh sách phiếu chỉ có 80 phiếu mới nhất).
    final days = _maps(_data?['byDay']);
    final inDay = days.isNotEmpty
        ? _sumByDay(days, 'date', (e) => _n(e['income']))
        : _sumByDay(all, 'transactionDate', (e) => isIncome(e) ? _n(e['amount']) : 0);
    final outDay = days.isNotEmpty
        ? _sumByDay(days, 'date', (e) => _n(e['expense']))
        : _sumByDay(all, 'transactionDate', (e) => isIncome(e) ? 0 : _n(e['amount']));
    final hasBalance = _data?['openingBalance'] != null;
    final incomeCount = _data?['incomeCount'] ?? all.where(isIncome).length;
    final expenseCount = _data?['expenseCount'] ?? all.where((e) => !isIncome(e)).length;
    final methods = _maps(_data?['byMethod']);
    final balances = _maps(_data?['balanceByMethod']);
    final period = _time.displayLabel;
    // Theo hình thức thanh toán — số máy chủ tổng hợp cả kỳ (danh sách phiếu chỉ có 80 phiếu mới nhất).
    void methodSheet(String title, {required bool income}) => _kpiSheet(
          context,
          title,
          [
            for (final m in methods)
              if ((m['type']?.toString().toLowerCase() == 'income') == income)
                ReportBreakdownRow(
                  label: _methodLabel(m['paymentMethod']).isEmpty ? tr('Khác') : _methodLabel(m['paymentMethod']),
                  value: _n(m['total']),
                  caption: '${m['count'] ?? 0} phiếu',
                ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: period,
          actionLabel: income ? 'Chỉ xem phiếu thu' : 'Chỉ xem phiếu chi',
          onAction: () => setState(() => _cashKind = income ? 1 : 2),
        );
    void balanceSheet(String title, {required bool closing}) => _kpiSheet(
          context,
          title,
          [
            for (final m in balances)
              ReportBreakdownRow(
                label: _methodLabel(m['paymentMethod']).isEmpty ? tr('Khác') : _methodLabel(m['paymentMethod']),
                value: _n(closing ? m['closing'] : m['opening']),
                caption: closing
                    ? 'Đầu ${SboxFmt.money(_n(m['opening']))} · +${SboxFmt.money(_n(m['income']))} · −${SboxFmt.money(_n(m['expense']))}'
                    : null,
              ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: period,
        );
    void netSheet() => _kpiSheet(
          context,
          'Thu − chi theo ngày',
          [
            for (final d in days)
              ReportBreakdownRow(
                label: sboxDayLabel(d['date']),
                value: _n(d['income']) - _n(d['expense']),
                caption: '+${SboxFmt.money(_n(d['income']))} · −${SboxFmt.money(_n(d['expense']))}',
              ),
          ],
          subtitle: period,
        );
    final insight = SboxInsightPanel(
      kpis: [
        if (hasBalance)
          SboxKpi(label: 'Tồn đầu kỳ', value: SboxFmt.money(_n(_data?['openingBalance'])), icon: Icons.account_balance_wallet_outlined,
              tone: SboxTone.neutral, note: 'Gộp mọi hình thức — xem bảng tồn theo hình thức',
              onTap: () => balanceSheet('Tồn đầu kỳ theo hình thức', closing: false)),
        SboxKpi(label: 'Tổng thu', value: SboxFmt.money(_n(_data?['income'])), icon: Icons.south_west_rounded, tone: SboxTone.success,
            note: '$incomeCount phiếu thu', onTap: () => methodSheet('Tổng thu theo hình thức', income: true)),
        SboxKpi(label: 'Tổng chi', value: SboxFmt.money(_n(_data?['expense'])), icon: Icons.north_east_rounded, tone: SboxTone.danger,
            note: '$expenseCount phiếu chi', onTap: () => methodSheet('Tổng chi theo hình thức', income: false)),
        if (hasBalance)
          SboxKpi(label: 'Tồn cuối kỳ', value: SboxFmt.money(_n(_data?['closingBalance'])), icon: Icons.savings_outlined,
              tone: _n(_data?['closingBalance']) < 0 ? SboxTone.danger : SboxTone.brand, note: 'Đầu kỳ + thu − chi',
              onTap: () => balanceSheet('Tồn cuối kỳ theo hình thức', closing: true))
        else
          SboxKpi(label: 'Chênh lệch', value: SboxFmt.money(_n(_data?['net'])), icon: Icons.balance_outlined,
              tone: _n(_data?['net']) < 0 ? SboxTone.danger : SboxTone.brand, note: 'Thu − chi', onTap: netSheet),
      ],
      charts: [
        SboxChartCard(
          title: 'Thu – chi theo ngày',
          subtitle: _time.displayLabel,
          wide: true,
          onMore: days.isEmpty ? null : netSheet,
          child: SboxBarChart(
            labels: inDay.labels,
            series: [
              SboxSeries(name: 'Thu', values: inDay.values, color: SboxColors.success),
              SboxSeries(name: 'Chi', values: outDay.values, color: SboxColors.danger),
            ],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Sổ quỹ',
      exportModule: 'PosReportCashbook',
      time: _time,
      pngKey: _pngKey,
      filterBar: PosReportChipBar(
        labels: const ['Tất cả', 'Thu', 'Chi'],
        selected: _cashKind,
        onSelected: (i) => setState(() => _cashKind = i),
      ),
      onExportExcel: () => unawaited(() async {
        // Đủ phiếu thu / chi của kỳ (trước đây chỉ 80 phiếu mới nhất trong khi Thu / Chi / Tồn tính cả kỳ).
        final full = await _fetchAllCashItems(_api, '/api/pos/reports/cashbook/summary', _time);
        if (!mounted) return;
        final rows = (full ?? all).where((e) => _cashKind == 0 || (_cashKind == 1) == isIncome(e)).toList();
        double sumOf(bool income) => rows.where((e) => isIncome(e) == income).fold<double>(0, (a, e) => a + _n(e['amount']));
        await PosReportExport.excel(
          context: this.context,
          title: 'Sổ quỹ',
          sheetName: 'So quy',
          filePrefix: 'POS_SoQuy',
          periodLabel: _time.exportLabel,
          filterLabel: const ['Tất cả', 'Thu', 'Chi'][_cashKind],
          headers: const ['Mã', 'Loại', 'Danh mục', 'Mô tả', 'PTTT', 'Ngày', 'Số tiền'],
          rows: [
            for (final e in rows)
              [
                e['transactionCode'] ?? '',
                isIncome(e) ? 'Thu' : 'Chi',
                e['category'] ?? '',
                e['description'] ?? '',
                _methodLabel(e['paymentMethod']),
                _fmtWallDtYear(e['transactionDate']),
                _n(e['amount']),
              ],
            if (_cashKind != 2 && rows.any(isIncome)) ['Tổng thu', '', '', '', '', '', sumOf(true)],
            if (_cashKind != 1 && rows.any((e) => !isIncome(e))) ['Tổng chi', '', '', '', '', '', sumOf(false)],
          ],
          summaryLines: [
            if (hasBalance) 'Tồn đầu kỳ: ${_moneyFmt.format(_n(_data?['openingBalance']))}',
            'Thu: ${_moneyFmt.format(_n(_data?['income']))}',
            'Chi: ${_moneyFmt.format(_n(_data?['expense']))}',
            'Chênh lệch: ${_moneyFmt.format(_n(_data?['net']))}',
            if (hasBalance) 'Tồn cuối kỳ: ${_moneyFmt.format(_n(_data?['closingBalance']))}',
            if (full == null && all.length >= 80) 'Chỉ xuất ${all.length} phiếu gần nhất — thu hẹp kỳ để xuất đủ',
          ],
        );
      }()),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_SoQuy',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'Thu — chi kỳ',
                  child: PosReportMetricTiles(
                    moneyFmt: _moneyFmt,
                    onTileTap: (i) {
                      if (i == 0) {
                        methodSheet('Tổng thu theo hình thức', income: true);
                      } else if (i == 1) {
                        methodSheet('Tổng chi theo hình thức', income: false);
                      } else {
                        netSheet();
                      }
                    },
                    tiles: [
                      (
                        label: 'Thu',
                        value: _n(_data?['income']),
                        color: SboxColors.successText,
                      ),
                      (
                        label: 'Chi',
                        value: _n(_data?['expense']),
                        color: Colors.red.shade700,
                      ),
                      (
                        label: 'Chênh lệch',
                        value: _n(_data?['net']),
                        color: PosTheme.kiotBlue,
                      ),
                    ],
                  ),
                ),
                if (methods.isNotEmpty)
                  PosReportCard(
                    title: 'Theo phương thức thanh toán',
                    child: Column(
                      children: [
                        for (var i = 0; i < methods.length; i++) ...[
                          if (i > 0) const Divider(height: 14),
                          PosReportNavRow(
                            onTap: () => _drillCashbook(
                              '${methods[i]['type']}'.toLowerCase() == 'income' ? 'Income' : 'Expense',
                              method: '${methods[i]['paymentMethod'] ?? ''}',
                            ),
                            child: _methodRow(methods[i]),
                          ),
                        ],
                      ],
                    ),
                  ),
                if (_maps(_data?['balanceByMethod']).isNotEmpty)
                  PosReportCard(
                    title: 'Tồn quỹ theo hình thức',
                    child: Column(
                      children: [
                        for (final m in _maps(_data?['balanceByMethod'])) ...[
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(_methodLabel(m['paymentMethod']),
                                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                ),
                                Text(
                                  [
                                    tr('Đầu ${_moneyFmt.format(_n(m['opening']))}'),
                                    if (_n(m['income']) != 0) '+${_moneyFmt.format(_n(m['income']))}',
                                    if (_n(m['expense']) != 0) '−${_moneyFmt.format(_n(m['expense']))}',
                                  ].join(' · '),
                                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF6B7280)),
                                ),
                                const SizedBox(width: 10),
                                Text(_moneyFmt.format(_n(m['closing'])),
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: _n(m['closing']) < 0 ? Colors.red.shade700 : const Color(0xFF2B3437))),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                PosReportCard(
                  title: _data?['itemsTruncated'] == true
                      ? 'Giao dịch gần đây (80 phiếu mới nhất — còn nhiều phiếu khác trong kỳ, thu hẹp ngày hoặc xem màn Thu chi)'
                      : 'Giao dịch gần đây',
                  child: items.isEmpty
                      ? const PosReportEmpty()
                      : Column(
                          children: [
                            for (var i = 0; i < items.length; i++) ...[
                              if (i > 0) const Divider(height: 14),
                              _cashRow(items[i]),
                            ],
                          ],
                        ),
                ),
              ],
            ),
    );
  }

  /// Chip sổ quỹ → mọi phiếu thu / chi hoàn thành trong kỳ (cùng lọc với cashbook/summary), không chỉ 80 phiếu mới nhất.
  void _drillCashbook(String type, {String? method}) {
    final t = _time;
    final income = type == 'Income';
    final label = method == null || method.isEmpty ? null : _methodLabel(method);
    unawaited(_openDrill(
      context,
      title: '${income ? 'Tổng thu' : 'Tổng chi'}${label == null ? '' : ' · $label'}',
      subtitle: t.displayLabel,
      note: 'Phiếu ${income ? 'thu' : 'chi'} đã hoàn thành trong kỳ (theo ngày phiếu). Bấm phiếu để xem chi tiết.',
      fetch: () => _drillCash(context, t, 'cash', {'type': type, 'paymentMethod': method}),
    ));
  }

  Widget _cashRow(Map<String, dynamic> e) {
    final income = e['type']?.toString().toLowerCase() == 'income';
    final amount = _n(e['amount']);
    return PosReportNavRow(
      onTap: () => PosReportOpen.cashTx(context, e),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e['transactionCode']?.toString() ??
                      e['category']?.toString() ??
                      (income ? tr('Thu') : tr('Chi')),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF2B3437),
                  ),
                ),
                Text(
                  tr([
                    e['description']?.toString() ?? '',
                    _methodLabel(e['paymentMethod']),
                    _fmtWallDt(e['transactionDate']),
                  ].where((s) => s.isNotEmpty).join(' · ')),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
              ],
            ),
          ),
          PosReportMoneyLabel(
            amount,
            prefix: income ? '+' : '-',
            color: income ? SboxColors.successText : const Color(0xFFB42318),
          ),
        ],
      ),
    );
  }

  static String _methodLabel(dynamic raw) =>
      raw == null || raw.toString().isEmpty ? '' : PaymentMethodType.parse(raw).label;

  Widget _methodRow(Map<String, dynamic> m) {
    final income = m['type']?.toString().toLowerCase() == 'income';
    return Row(
      children: [
        Expanded(
          child: Text(
            tr('${income ? 'Thu' : 'Chi'} · ${_methodLabel(m['paymentMethod'])} · ${m['count'] ?? 0} phiếu'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: Color(0xFF2B3437)),
          ),
        ),
        PosReportMoneyLabel(
          _n(m['total']),
          prefix: income ? '+' : '-',
          color: income ? SboxColors.successText : const Color(0xFFB42318),
          format: _moneyFmt,
          full: true,
        ),
      ],
    );
  }
}

/// Kết quả kinh doanh (P&L).
class PosPnlReportScreen extends StatefulWidget {
  const PosPnlReportScreen({super.key});

  @override
  State<PosPnlReportScreen> createState() => _PosPnlReportScreenState();
}

class _PosPnlReportScreenState extends State<PosPnlReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  List<Map<String, dynamic>> _orders = [];
  int _orderTotal = 0;
  List<Map<String, dynamic>> _expenses = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosPnlReport(from: _time.from, to: _time.to);
    final ordersF = _fetchSalesOrders(
      _api,
      from: _time.from,
      to: _time.to,
    );
    final expF = _api.getPosExpenseReport(from: _time.from, to: _time.to);
    final orders = await ordersF;
    final exp = await expF;
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      _orderTotal = orders.$1;
      _orders = orders.$2;
      _expenses = exp['isSuccess'] == true && exp['data'] is Map
          ? _maps((exp['data'] as Map)['items'])
          : [];
    });
  }

  void _openSale(Map<String, dynamic> e) {
    unawaited(PosReportOpen.sale(context, '${e['id'] ?? e['Id'] ?? ''}'));
  }

  /// Chip KQKD theo đơn → từng hóa đơn hoàn thành trong kỳ (cùng lọc với pnl/summary).
  void _drillPnlOrders(String measure) {
    final t = _time;
    final (title, note) = switch (measure) {
      'vat' => ('VAT', 'VAT từng hóa đơn (không tính vào doanh thu thuần).'),
      'discount' => (
          'Giảm giá',
          'Giảm giá = giảm từng dòng + giảm cả đơn + voucher + đổi điểm. Chỉ liệt kê hóa đơn có giảm giá.',
        ),
      'cogs' => ('Giá vốn', 'Giá vốn thuần từng hóa đơn (đã trừ giá vốn hàng khách trả).'),
      'profit' => ('Lợi nhuận gộp', 'Lợi nhuận gộp = doanh thu thuần − giá vốn của từng hóa đơn.'),
      _ => (
          'Doanh thu thuần',
          'Doanh thu thuần = tiền hàng từng hóa đơn (chưa VAT, đã trừ giảm giá và hàng khách trả).',
        ),
    };
    unawaited(_openDrill(context,
        title: title,
        subtitle: t.displayLabel,
        note: note,
        fetch: () => _drillOrders(context, t, measure, path: 'pnl-orders')));
  }

  @override
  Widget build(BuildContext context) {
    final net = _n(_data?['netProfit']);
    final expCats = _maps(_data?['expenseByCategory']);
    final shipIncome = _n(_data?['surchargeIncome']) + _n(_data?['deliveryFeeIncome']);
    final carrier = _n(_data?['carrierCost']);
    final depreciation = _n(_data?['depreciation']);
    final forfeited = _n(_data?['forfeitedDeposits']);
    // Hao hụt kho âm = kỳ này kiểm kho ra THỪA hàng: là khoản cộng, không phải chi phí âm («− -9.000 ₫», «Chi phí -9.000 ₫»).
    final stockLoss = math.max(0.0, _n(_data?['inventoryLoss']));
    final stockGain = math.max(0.0, -_n(_data?['inventoryLoss']));
    final allCosts = _n(_data?['expenses']) + stockLoss + carrier + depreciation;
    final costParts = [
      if (stockLoss > 0) tr('hao hụt kho ${SboxFmt.money(stockLoss)}'),
      if (carrier != 0) tr('cước hãng ${SboxFmt.money(carrier)}'),
      if (depreciation != 0) tr('khấu hao ${SboxFmt.money(depreciation)}'),
    ];
    // Các bước từ doanh thu tới lãi ròng; khoản bằng 0 (cửa hàng không dùng) thì ẩn cho gọn.
    final steps = <(String, double)>[
      ('Doanh thu', _n(_data?['revenue'])),
      ('Giá vốn', _n(_data?['cogs'])),
      ('LN gộp', _n(_data?['grossProfit'])),
      if (stockLoss > 0) ('Hao hụt kho', stockLoss),
      if (stockGain > 0) ('Kiểm kho thừa', stockGain),
      if (shipIncome != 0) ('Phụ thu, phí GH', shipIncome),
      if (carrier != 0) ('Cước hãng', carrier),
      if (depreciation != 0) ('Khấu hao', depreciation),
      ('Chi phí', _n(_data?['expenses'])),
      if (forfeited != 0) ('Cọc khách bỏ', forfeited),
      ('Thu khác', _n(_data?['otherIncome'])),
      ('LN ròng', net),
    ];
    final period = _time.displayLabel;
    void openSales() => unawaited(PosReportOpen.sales(context, from: _time.from, to: _time.to));
    void openExpenses() =>
        unawaited(Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PosExpenseReportScreen())));
    // Các bước cộng / trừ (cùng số với biểu đồ «Từ doanh thu đến lợi nhuận ròng»).
    ReportBreakdownRow stepRow(String label, double v, {bool minus = false, bool plus = false, String? caption, VoidCallback? onTap}) =>
        ReportBreakdownRow(
          label: tr(label),
          value: v.abs(),
          valueText: '${minus ? '− ' : plus ? '+ ' : ''}${SboxFmt.money(v)}',
          caption: caption,
          onTap: onTap,
        );
    void grossSheet() => _kpiSheet(
          context,
          'Lợi nhuận gộp',
          [
            stepRow('Doanh thu', _n(_data?['revenue']), caption: '${_n(_data?['orderCount']).toInt()} hóa đơn', onTap: openSales),
            stepRow('Giá vốn', _n(_data?['cogs']), minus: true),
            stepRow('Lợi nhuận gộp', _n(_data?['grossProfit']), caption: 'Biên lãi gộp ${SboxFmt.pct(_n(_data?['marginPct']))}'),
          ],
          subtitle: period,
          actionLabel: 'Xem hóa đơn trong kỳ',
          onAction: openSales,
        );
    // «Chi phí» = chi phí sổ quỹ (theo khoản mục) + hao hụt kho + cước hãng + khấu hao — đúng các phần cộng ra thẻ.
    void costSheet() => _kpiSheet(
          context,
          'Chi phí',
          [
            for (final c in expCats)
              ReportBreakdownRow(
                label: '${c['category'] ?? 'Khác'}',
                value: _n(c['amount']),
                caption: '${_n(c['count']).toInt()} phiếu chi',
              ),
            if (expCats.isEmpty && _n(_data?['expenses']) != 0)
              ReportBreakdownRow(label: tr('Chi phí sổ quỹ'), value: _n(_data?['expenses'])),
            if (stockLoss > 0) ReportBreakdownRow(label: tr('Hao hụt kho'), value: stockLoss),
            if (carrier != 0) ReportBreakdownRow(label: tr('Cước hãng vận chuyển'), value: carrier),
            if (depreciation != 0) ReportBreakdownRow(label: tr('Khấu hao tài sản'), value: depreciation),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: period,
          actionLabel: 'Mở báo cáo chi phí',
          onAction: openExpenses,
        );
    void netSheet() => _kpiSheet(
          context,
          'Lợi nhuận ròng',
          [
            for (final s in steps)
              stepRow(s.$1, s.$2,
                  minus: !_PnlStepBars._totals.contains(s.$1) && !_PnlStepBars._incomes.contains(s.$1),
                  plus: _PnlStepBars._incomes.contains(s.$1),
                  onTap: s.$1 == 'Chi phí' ? costSheet : null),
          ],
          subtitle: 'Biên lãi ròng ${SboxFmt.pct(_n(_data?['netMarginPct']))} · $period',
        );
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Doanh thu', value: SboxFmt.money(_n(_data?['revenue'])), icon: Icons.payments_outlined,
            note: '${_n(_data?['orderCount']).toInt()} hóa đơn', onTap: openSales),
        SboxKpi(label: 'Lợi nhuận gộp', value: SboxFmt.money(_n(_data?['grossProfit'])), icon: Icons.trending_up_rounded, tone: SboxTone.success,
            onTap: grossSheet),
        SboxKpi(label: 'Chi phí', value: SboxFmt.money(allCosts), icon: Icons.money_off_csred_outlined, tone: SboxTone.warning,
            note: costParts.isEmpty ? null : '${tr('Gồm')} ${costParts.join(', ')}', onTap: costSheet),
        SboxKpi(label: 'Lợi nhuận ròng', value: SboxFmt.money(net), icon: Icons.savings_outlined, tone: net < 0 ? SboxTone.danger : SboxTone.success,
            note: 'Biên lãi ròng ${SboxFmt.pct(_n(_data?['netMarginPct']))}', onTap: netSheet),
      ],
      charts: [
        SboxChartCard(
          title: 'Từ doanh thu đến lợi nhuận ròng',
          subtitle: _time.displayLabel,
          onMore: netSheet,
          // Thanh ngang: biểu đồ cột trên màn hẹp chỉ đủ ~5 nhãn → ẩn mất Giá vốn / Thu khác…
          child: _PnlStepBars(steps: steps),
        ),
        SboxChartCard(
          title: 'Cơ cấu chi phí',
          child: SboxDonutChart(
            centerValue: SboxFmt.compact(_n(_data?['expenses'])),
            centerLabel: 'Chi phí',
            slices: [for (final c in expCats) SboxSlice('${c['category'] ?? 'Khác'}', _n(c['amount']))],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Kết quả kinh doanh',
      exportModule: 'PosReportPnl',
      time: _time,
      pngKey: _pngKey,
      // Bảng KQKD theo chỉ tiêu (cùng `lines` máy chủ cộng ra LN ròng). Trước đây file là 40 hóa đơn đầu tiên
      // + các số tóm tắt dạng số thô («1234000.0») — kỳ nhiều hóa đơn thì bảng thiếu dòng.
      onExportExcel: () => unawaited(PosReportExport.excel(
        context: context,
        title: 'Kết quả kinh doanh',
        sheetName: 'KQKD',
        filePrefix: 'POS_KQKD',
        periodLabel: _time.exportLabel,
        headers: const ['Mã', 'Chỉ tiêu', 'Số tiền'],
        rows: (_data?['lines'] as List?)?.isNotEmpty == true
            ? [
                for (final l in _maps(_data!['lines'])) [l['code'] ?? '', l['label'] ?? '', _n(l['amount'])],
              ]
            : [
                ['', 'Doanh thu', _n(_data?['revenue'])],
                ['', 'Giá vốn', -_n(_data?['cogs'])],
                ['', 'Lợi nhuận gộp', _n(_data?['grossProfit'])],
                ['', 'Phụ thu, phí giao hàng thu khách', shipIncome],
                ['', 'Cước hãng vận chuyển', -carrier],
                ['', 'Khấu hao tài sản', -depreciation],
                ['', 'Chi phí', -_n(_data?['expenses'])],
                ['', 'Cọc khách bỏ', forfeited],
                ['', 'Thu nhập khác', _n(_data?['otherIncome'])],
                ['', 'Lợi nhuận ròng', net],
              ],
        summaryLines: [
          _moneyLine('VAT', _data?['vat']),
          _moneyLine('Giảm giá', _data?['discount']),
          'Biên lãi gộp: ${SboxFmt.pct(_n(_data?['marginPct']))}',
          'Biên lãi ròng: ${SboxFmt.pct(_n(_data?['netMarginPct']))}',
          'Số HĐ: ${_n(_data?['orderCount']).toInt()}',
        ],
      )),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_KQKD',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'P&L kỳ',
                  subtitle: _time.displayLabel,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => _drillPnlOrders(const ['total', 'vat', 'discount'][i]),
                        tiles: [
                          (
                            label: 'Doanh thu',
                            value: _n(_data?['revenue']),
                            color: PosTheme.kiotBlue,
                          ),
                          (
                            label: 'VAT',
                            value: _n(_data?['vat']),
                            color: SboxColors.violet,
                          ),
                          (
                            label: 'Giảm giá',
                            value: _n(_data?['discount']),
                            color: SboxColors.slate700,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => (i == 2 ? costSheet : grossSheet)(),
                        tiles: [
                          (
                            label: 'Giá vốn',
                            value: _n(_data?['cogs']),
                            color: Colors.amber.shade700,
                          ),
                          (
                            label: 'LN gộp',
                            value: _n(_data?['grossProfit']),
                            color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E)),
                          ),
                          (
                            label: 'Chi phí',
                            value: _n(_data?['expenses']),
                            color: Colors.red.shade700,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Text(
                        tr('LN ròng: ${posReportMoney(net)}  ·  biên lãi ròng ${_n(_data?['netMarginPct']).toStringAsFixed(1).replaceAll('.', ',')}%  ·  ${_n(_data?['orderCount']).toInt()} HĐ'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: net < 0
                              ? const Color(0xFFB42318)
                              : SboxColors.successText,
                        ),
                      ),
                    ],
                  ),
                ),
                if ((_data?['lines'] as List?)?.isNotEmpty == true)
                  PosReportCard(
                    title: 'Báo cáo kết quả kinh doanh',
                    subtitle: 'Doanh thu thuần = tiền hàng (chưa VAT) − hàng khách trả. Phụ thu, phí giao hàng, cước hãng, '
                        'khấu hao, cọc khách bỏ tính riêng bên dưới.',
                    child: Column(
                      children: [
                        for (final l in (_data!['lines'] as List).whereType<Map>())
                          InkWell(
                            // Dòng chi phí → báo cáo chi phí; còn lại (doanh thu, giá vốn, lợi nhuận) → hóa đơn trong kỳ.
                            onTap: () {
                              final label = '${l['label']}'.toLowerCase();
                              if (label.contains('chi phí')) {
                                Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PosExpenseReportScreen()));
                              } else {
                                unawaited(PosReportOpen.sales(context, from: _time.from, to: _time.to));
                              }
                            },
                            child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    tr('${l['label']}'),
                                    style: TextStyle(
                                      fontWeight: const {'10', '20', '50'}
                                              .contains('${l['code']}')
                                          ? FontWeight.w700
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                                Text(
                                  _moneyFmt.format(_n(l['amount'])),
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    color: _n(l['amount']) < 0
                                        ? const Color(0xFFB42318)
                                        : SboxColors.successText,
                                  ),
                                ),
                              ],
                            ),
                            ),
                          ),
                      ],
                    ),
                  ),
                if ((_data?['expenseByCategory'] as List?)?.isNotEmpty == true ||
                    (_data?['otherIncomeByCategory'] as List?)?.isNotEmpty == true)
                  PosReportCard(
                    title: 'Chi phí & thu nhập khác theo khoản mục',
                    subtitle: 'Từ sổ quỹ — không gồm nhập hàng, tiền bán hàng, cọc, trả hàng, mua tài sản (đã tính khấu hao)',
                    child: Column(
                      children: [
                        for (final c in ((_data?['expenseByCategory'] as List?) ?? const [])
                            .whereType<Map>())
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(children: [
                              Expanded(child: Text('${trLabel('${c['category']}')} (${c['count']})')),
                              PosReportMoneyLabel(_n(c['amount']), prefix: '-'),
                            ]),
                          ),
                        for (final c in ((_data?['otherIncomeByCategory'] as List?) ?? const [])
                            .whereType<Map>())
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 3),
                            child: Row(children: [
                              Expanded(child: Text('${trLabel('${c['category']}')} (${c['count']})')),
                              PosReportMoneyLabel(_n(c['amount']), prefix: '+'),
                            ]),
                          ),
                      ],
                    ),
                  ),
                PosReportCard(
                  title: 'Hóa đơn gốc',
                  subtitle: '$_orderTotal hóa đơn · bấm để mở phiếu',
                  trailing: TextButton(
                    onPressed: () => unawaited(PosReportOpen.sales(
                      context,
                      from: _time.from,
                      to: _time.to,
                    )),
                    child: Text(tr('Tất cả')),
                  ),
                  child: PosReportInvoiceList(
                    items: _orders,
                    moneyFmt: _moneyFmt,
                    total: _orderTotal,
                    onOpen: _openSale,
                    onSeeAll: () => unawaited(PosReportOpen.sales(
                      context,
                      from: _time.from,
                      to: _time.to,
                    )),
                  ),
                ),
                if (_expenses.isNotEmpty)
                  PosReportCard(
                    title: 'Phiếu chi kỳ',
                    child: Column(
                      children: [
                        for (var i = 0; i < _expenses.take(20).length; i++) ...[
                          if (i > 0) const Divider(height: 14),
                          PosReportNavRow(
                            onTap: () => PosReportOpen.cashTx(
                                context, _expenses[i]),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${_expenses[i]['transactionCode'] ?? trLabel('${_expenses[i]['category'] ?? 'Chi'}')} · ${_fmtWallDt(_expenses[i]['transactionDate'])}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                PosReportMoneyLabel(
                                  _n(_expenses[i]['amount']),
                                  prefix: '-',
                                  color: const Color(0xFFB42318),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Voucher đã dùng trên hóa đơn — không phải màn CRUD.
class PosVoucherUsageReportScreen extends StatefulWidget {
  const PosVoucherUsageReportScreen({super.key});

  @override
  State<PosVoucherUsageReportScreen> createState() =>
      _PosVoucherUsageReportScreenState();
}

class _PosVoucherUsageReportScreenState
    extends State<PosVoucherUsageReportScreen> {
  int _loadSeq = 0;
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _pngKey = GlobalKey();
  PosKiotTimeFilterState _time =
      const PosKiotTimeFilterState(preset: PosKiotTimePreset.thisMonth);
  bool _loading = true;
  Map<String, dynamic>? _data;
  String? _error;
  String? _code;
  List<Map<String, dynamic>> _orders = [];
  int _orderTotal = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    setState(() => _loading = true);
    final res = await _api.getPosVoucherReport(from: _time.from, to: _time.to);
    final orders = await _fetchSalesOrders(
      _api,
      from: _time.from,
      to: _time.to,
      voucherCode: _code,
      hasVoucher: _code == null,
    );
    if (!mounted || seq != _loadSeq) return;
    setState(() {
      _loading = false;
      _error = _loadErrorOf(res);
      _data = res['isSuccess'] == true && res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      _orderTotal = orders.$1;
      _orders = orders.$2;
    });
  }

  void _openSale(Map<String, dynamic> e) {
    unawaited(PosReportOpen.sale(context, '${e['id'] ?? e['Id'] ?? ''}'));
  }

  void _openAll() {
    unawaited(PosReportOpen.sales(
      context,
      from: _time.from,
      to: _time.to,
      voucherCode: _code,
      hasVoucher: _code == null,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final items = _maps(_data?['items']);
    final uses = _n(_data?['uses']);
    void filterCode(String? code) {
      if (code == null || code == _code) return;
      setState(() => _code = code);
      unawaited(_load());
    }

    // Theo mã voucher (danh sách «items» máy chủ cộng ra tổng); bấm mã → lọc hóa đơn theo mã đó.
    void codeSheet(String title, double Function(Map<String, dynamic> e) valueOf,
            {String Function(num v)? format, required String Function(Map<String, dynamic> e) captionOf}) =>
        _kpiSheet(
          context,
          title,
          [
            for (final e in items)
              ReportBreakdownRow(
                label: '${e['voucherCode'] ?? '—'}',
                value: valueOf(e),
                caption: captionOf(e),
                onTap: _closeSheetThen(context, () => filterCode(e['voucherCode']?.toString())),
              ),
          ]..sort((a, b) => b.value.compareTo(a.value)),
          subtitle: _time.displayLabel,
          format: format,
        );
    void discountSheet() => codeSheet('Tiền giảm theo mã voucher', (e) => _n(e['discount']),
        captionOf: (e) => '${_n(e['uses']).toInt()} lượt · DT ${SboxFmt.money(_n(e['revenue']))}');
    void revenueSheet() => codeSheet('Doanh thu kèm voucher theo mã', (e) => _n(e['revenue']),
        captionOf: (e) => '${_n(e['uses']).toInt()} lượt · giảm ${SboxFmt.money(_n(e['discount']))}');
    void usesSheet() => codeSheet('Lượt dùng theo mã voucher', (e) => _n(e['uses']),
        format: (v) => _countFmt(v, 'lượt'), captionOf: (e) => 'Giảm ${SboxFmt.money(_n(e['discount']))}');
    final insight = SboxInsightPanel(
      kpis: [
        SboxKpi(label: 'Tiền giảm bằng voucher', value: SboxFmt.money(_n(_data?['totalDiscount'])), icon: Icons.local_offer_outlined, tone: SboxTone.warning,
            onTap: discountSheet),
        SboxKpi(label: 'Doanh thu kèm voucher', value: SboxFmt.money(_n(_data?['revenueWithVoucher'])), icon: Icons.payments_outlined,
            onTap: revenueSheet),
        SboxKpi(label: 'Lượt dùng', value: SboxFmt.number(uses), icon: Icons.confirmation_number_outlined, tone: SboxTone.violet,
            note: '${items.length} mã voucher', onTap: usesSheet),
        SboxKpi(
            label: 'Giảm TB / lượt',
            value: SboxFmt.money(uses > 0 ? _n(_data?['totalDiscount']) / uses : 0),
            icon: Icons.calculate_outlined,
            tone: SboxTone.neutral,
            onTap: () => codeSheet('Giảm TB / lượt theo mã voucher',
                (e) => _n(e['uses']) > 0 ? _n(e['discount']) / _n(e['uses']) : 0,
                captionOf: (e) => '${_n(e['uses']).toInt()} lượt')),
      ],
      charts: [
        SboxChartCard(
          title: 'Doanh thu mang về theo mã',
          onMore: revenueSheet,
          child: SboxRankList(onTap: (s) => filterCode(s.label == '—' ? null : s.label), items: [
            for (final e in items) SboxSlice('${e['voucherCode'] ?? '—'}', _n(e['revenue']), caption: '${_n(e['uses']).toInt()} lượt'),
          ]),
        ),
        SboxChartCard(
          title: 'Tiền giảm theo mã',
          child: SboxDonutChart(
            centerValue: SboxFmt.compact(_n(_data?['totalDiscount'])),
            centerLabel: 'Đã giảm',
            slices: [for (final e in items) SboxSlice('${e['voucherCode'] ?? '—'}', _n(e['discount']))],
          ),
        ),
      ],
    );
    return PosReportMobileScaffold(
      title: 'Báo cáo voucher',
      exportModule: 'PosReportVoucher',
      time: _time,
      pngKey: _pngKey,
      onExportExcel: () => unawaited(() async {
        final all = await _fetchAllSalesOrders(_api,
            from: _time.from, to: _time.to, voucherCode: _code, hasVoucher: _code == null);
        if (!mounted) return;
        await PosReportExport.excel(
          context: this.context,
          title: 'Báo cáo voucher',
          sheetName: 'Hoa don',
          filePrefix: 'POS_Voucher',
          periodLabel: _time.exportLabel,
          filterLabel: _code,
          headers: _invoiceExcelHeaders,
          rows: _invoiceExcelRowsWithTotal(all.$2),
          summaryLines: [
            'Tổng giảm: ${_moneyFmt.format(_n(_data?['totalDiscount']))}',
            'DT kèm VC: ${_moneyFmt.format(_n(_data?['revenueWithVoucher']))}',
            for (final e in items)
              '${e['voucherCode']}: ${_n(e['uses']).toInt()} lượt · CK ${_moneyFmt.format(_n(e['discount']))} · DT ${_moneyFmt.format(_n(e['revenue']))}',
            if (_invoiceTruncatedLine(all.$1, all.$2.length) case final t?) t,
          ],
        );
      }()),
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_Voucher',
      )),
      onTimeChanged: (s) async {
        setState(() => _time = s);
        await _load();
      },
      onRefresh: _load,
      body: _loading
          ? _loadingBody()
          : _error != null
              ? _errorBody(_error!, _load)
              : ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                insight,
                PosReportCard(
                  title: 'Sử dụng voucher',
                  subtitle: _time.displayLabel,
                  child: Column(
                    children: [
                      PosReportMetricTiles(
                        moneyFmt: _moneyFmt,
                        onTileTap: (i) => [discountSheet, revenueSheet, usesSheet][i](),
                        tiles: [
                          (
                            label: 'Giảm giá',
                            value: _n(_data?['totalDiscount']),
                            color: Colors.orange.shade800,
                          ),
                          (
                            label: 'DT kèm VC',
                            value: _n(_data?['revenueWithVoucher']),
                            color: PosTheme.kiotBlue,
                          ),
                          (
                            label: 'Lượt dùng',
                            value: _n(_data?['uses']),
                            color: SboxColors.successText,
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      PosReportRankList(
                        items: items,
                        labelOf: (e) {
                          final code = e['voucherCode']?.toString() ?? '—';
                          final uses = _n(e['uses']).toInt();
                          return uses > 0 ? '$code · ${tr('$uses lượt')}' : code;
                        },
                        valueOf: (e) => _n(e['discount']),
                        moneyFmt: _moneyFmt,
                        onItemTap: (e) {
                          setState(() =>
                              _code = e['voucherCode']?.toString());
                          unawaited(_load());
                        },
                      ),
                    ],
                  ),
                ),
                PosReportCard(
                  title: _code == null
                      ? 'Hóa đơn dùng voucher'
                      : 'Hóa đơn · $_code',
                  subtitle: '$_orderTotal hóa đơn · bấm để mở phiếu',
                  trailing: TextButton(
                    onPressed: _openAll,
                    child: Text(tr('Tất cả')),
                  ),
                  child: PosReportInvoiceList(
                    items: _orders,
                    moneyFmt: _moneyFmt,
                    total: _orderTotal,
                    onOpen: _openSale,
                    onSeeAll: _openAll,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Các bước doanh thu → lãi ròng, mỗi dòng đủ tên + số tiền; khoản trừ màu đỏ, khoản cộng xanh.
class _PnlStepBars extends StatelessWidget {
  const _PnlStepBars({required this.steps});

  final List<(String, double)> steps;

  static const _totals = {'Doanh thu', 'LN gộp', 'LN ròng'};
  static const _incomes = {'Phụ thu, phí GH', 'Cọc khách bỏ', 'Thu khác', 'Kiểm kho thừa'};

  @override
  Widget build(BuildContext context) {
    final peak = steps.fold<double>(0, (a, e) => e.$2.abs() > a ? e.$2.abs() : a);
    final top = peak <= 0 ? 1.0 : peak;
    return Column(children: [
      for (final s in steps)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Builder(builder: (_) {
            final total = _totals.contains(s.$1);
            final color = total
                ? (s.$2 < 0 ? SboxColors.danger : SboxColors.brand500)
                : (_incomes.contains(s.$1) ? SboxColors.success : SboxColors.danger);
            final sign = total ? '' : (_incomes.contains(s.$1) ? '+ ' : '− ');
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(
                  child: Text(tr(s.$1),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: total
                          ? SboxType.smallStyle(SboxColors.text).copyWith(fontWeight: FontWeight.w700)
                          : SboxType.smallStyle(SboxColors.text)),
                ),
                Text('$sign${SboxFmt.money(s.$2)}', style: SboxType.moneyStyle(size: SboxType.small)),
              ]),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: SboxRadius.pillAll,
                child: LinearProgressIndicator(
                  value: (s.$2.abs() / top).clamp(0.0, 1.0),
                  minHeight: 6,
                  backgroundColor: SboxColors.slate100,
                  valueColor: AlwaysStoppedAnimation(color),
                ),
              ),
            ]);
          }),
        ),
    ]);
  }
}
