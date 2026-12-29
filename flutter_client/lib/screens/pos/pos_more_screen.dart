import 'pos_stock_reconcile_screen.dart';
import 'pos_serial_ledger_screen.dart';
import 'pos_serial_count_screen.dart';
import 'pos_promotions_screen.dart';
import '../../widgets/ai_assistant_sheet.dart';
import 'package:flutter/material.dart';
import '../../widgets/delete_account_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../../config/sbox_app_variant.dart';
import '../../models/pos_sell_industry.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/permission_navigation.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/store_role_helper.dart';
import '../../utils/screen_refresh_notifier.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/pos/pos_mobile_widgets.dart';
import '../../widgets/pos/pos_theme.dart';
import '../pos/pos_price_lists_screen.dart';
import '../pos_products_screen.dart';
import '../pos_sale_order_list_screen.dart';
import '../pos_sale_return_list_screen.dart';
import '../pos_sell_screen.dart';
import '../warehouse/wh_mobile_hub_screen.dart';
import '../warehouse/wh_mobile_nav.dart';
import 'pos_warranty_lookup_screen.dart';
import 'pos_appointment_day_screen.dart';
import 'pos_customer_debt_report_screen.dart';
import 'pos_customers_screen.dart';
import 'pos_cancel_return_history_screen.dart';
import 'pos_cashier_shift_screen.dart';
import 'pos_qr_table_order_screen.dart';
import 'pos_qr_menu_screen.dart';
import 'pos_qr_online_orders_screen.dart';
import 'pos_kds_screen.dart';
import 'pos_end_of_day_screen.dart';
import 'pos_split_report_screens.dart';
import 'pos_transfer_confirm_screen.dart';
import 'pos_einvoice_report_screen.dart';
import '../pos_print_templates_screen.dart';
import 'pos_vouchers_screen.dart';
import '../settings_hub_screen.dart';
import 'pos_quote_list_screen.dart';
import '../settings_screen.dart';
import 'pos_gym_checkin_screen.dart';
import 'pos_gym_pt_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Hub «Nhiều hơn» — module POS phụ kiểu KiotViet.
class PosMoreScreen extends StatefulWidget {
  const PosMoreScreen({super.key});

  @override
  State<PosMoreScreen> createState() => _PosMoreScreenState();
}

class _PosMoreScreenState extends State<PosMoreScreen> {
  PosStoreSellSettingsDto? _sell;
  // Lấy thông tin phiên bản 1 lần — không gọi lại mỗi lần build
  final Future<PackageInfo> _packageInfoFuture = PackageInfo.fromPlatform();

  bool get _shiftOn => _sell?.enableCashierShift == true;
  bool get _qrOn => _sell?.enableQrTableOrder == true;
  bool get _gymOn => _sell?.enableSessionPacks == true;

  @override
  void initState() {
    super.initState();
    ScreenRefreshNotifier.posSellIndustry.addListener(_reloadSell);
    _reloadSell();
  }

  @override
  void dispose() {
    ScreenRefreshNotifier.posSellIndustry.removeListener(_reloadSell);
    super.dispose();
  }

  Future<void> _reloadSell() async {
    final r = await PosSellSettingsHelper(ApiService()).load();
    if (!mounted) return;
    setState(() => _sell = r.settings);
  }

  @override
  Widget build(BuildContext context) {
    final auth = Provider.of<AuthProvider>(context);
    final perm = Provider.of<PermissionProvider>(context);
    final user = auth.user;
    bool canMod(String code) => PermissionNavigation.canAccessModule(
          code,
          allowedModules: user?.allowedModules,
          perm: perm,
          role: user?.role,
        );

    return ColoredBox(
      color: PosTheme.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PosMobileKiotHeader(
            title: 'Nhiều hơn',
            trailing: [
              if (canUseAiAssistant(context))
              IconButton(
                icon: const Icon(Icons.auto_awesome, color: Color(0xFF7C3AED)),
                tooltip: tr('Trợ lý ảo'),
                onPressed: () => showAiAssistant(context),
              ),
            ],
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              children: [
                PosMobileProfileCard(
                  name: user?.fullName ?? 'Cửa hàng',
                  subtitle: (user != null && user.email.isNotEmpty)
                      ? user.email
                      : (user?.position ??
                          user?.department ??
                          'Chi nhánh'),
                ),
                const SizedBox(height: 12),
                // Hai lối vào duy nhất: «Thiết lập SBOX» (cấu hình cửa hàng) và «Cài đặt» (của tôi). Đặt trên cùng —
                // trước nằm dưới mấy chục ô chức năng, khách không biết là có.
                Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  clipBehavior: Clip.antiAlias,
                  child: Column(children: [
                    if (_canOpenSetup(perm)) ...[
                      ListTile(
                        leading: const Icon(Icons.tune_rounded, color: PosTheme.kiotBlue),
                        title: Text(tr('Thiết lập SBOX'), style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text(tr('Cửa hàng, bán hàng, thanh toán, máy in, người dùng')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => const SettingsHubScreen()),
                        ),
                      ),
                      const Divider(height: 1),
                    ],
                    ListTile(
                      leading: const Icon(Icons.person_outline, color: PosTheme.kiotBlue),
                      title: Text(tr('Cài đặt'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(tr('Hồ sơ, mật khẩu, giao diện, ngôn ngữ, phiên bản')),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const SettingsScreen(showAppBar: true)),
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 12),
                _section(
                  context,
                  perm,
                  title: 'Kho hàng',
                  items: [
                    _Item('Trung tâm Kho', Icons.warehouse_outlined, 'PosProducts',
                        const WhMobileHubScreen()),
                  ],
                ),
                const SizedBox(height: 12),
                _section(
                  context,
                  perm,
                  title: 'Thương mại',
                  items: [
                    _Item('Báo giá', Icons.request_quote_outlined, 'PosQuotes',
                        const PosQuoteListScreen()),
                    _Item('Hợp đồng', Icons.handshake_outlined, 'PosContracts',
                        const PosQuoteListScreen(initialTab: 1)),
                    _Item('Mẫu in báo giá', Icons.article_outlined,
                        'PosPrintTemplates',
                        const PosPrintTemplatesScreen(
                            initialDocumentType: 'Quote'),
                        visible: canMod('PosQuotes')),
                  ],
                ),
                const SizedBox(height: 12),
                _section(
                  context,
                  perm,
                  title: 'Giao dịch',
                  items: [
                    _Item('Bán hàng', Icons.shopping_bag_outlined, 'PosSell',
                        const PosSellScreen()),
                    _Item(_sell?.sellProfile.bookActionLabel ?? 'Đặt lịch', Icons.event_available_outlined, 'PosBooking',
                        const PosAppointmentDayScreen()),
                    _Item('Check-in hội viên', Icons.fingerprint, 'PosGymCheckIn',
                        const PosGymCheckInScreen(),
                        visible: _gymOn),
                    _Item('PT · Khách của tôi', Icons.sports_gymnastics, 'PosGymTrainer',
                        const PosGymPtScreen(),
                        visible: _gymOn),
                    _Item('Hóa đơn', Icons.receipt_long_outlined, 'PosSaleOrders',
                        const PosSaleOrderListScreen()),
                    _Item('Trả hàng bán', Icons.assignment_return_outlined, 'PosSaleReturns',
                        const PosSaleReturnListScreen()),
                    _Item('Lịch sử hủy / trả', Icons.history, 'PosSell',
                        const PosCancelReturnHistoryScreen(),
                        altModules: const ['PosSaleOrders', 'PosSaleReturns']),
                    _Item('Nhập hàng', Icons.move_to_inbox_outlined,
                        'PosPurchaseReceipts', const WhAdaptivePurchaseReceiptList()),
                    _Item('Trả hàng nhập', Icons.undo_outlined, 'PosPurchaseReturns',
                        const WhAdaptivePurchaseReturnList()),
                    _Item('Hóa đơn điện tử', Icons.receipt_long_outlined, 'PosEInvoice',
                        const PosEInvoiceReportScreen()),
                    _Item('Cuối ngày', Icons.nightlight_round, 'PosReportEndOfDay',
                        const PosEndOfDayScreen()),
                    _Item('Ca thu ngân', Icons.account_balance_wallet_outlined, 'PosCashierShift',
                        const PosCashierShiftScreen(),
                        visible: _shiftOn),
                    _Item('QR order tại bàn', Icons.qr_code_2, 'PosQrOrder',
                        const PosQrTableOrderScreen(),
                        visible: _qrOn),
                    _Item('Menu QR / Online', Icons.restaurant_menu, 'PosQrOrder',
                        const PosQrMenuScreen(),
                        visible: _qrOn),
                    _Item('Đơn online', Icons.delivery_dining_outlined, 'PosQrOrder',
                        const PosQrOnlineOrdersScreen(),
                        visible: _qrOn),
                    _Item(
                      'Xác nhận CK',
                      Icons.payments_outlined,
                      'PosSell',
                      const PosTransferConfirmScreen(),
                      altModules: const ['PosSell'],
                    ),
                    _Item('Màn hình bếp (KDS)', Icons.kitchen_outlined, 'PosKds',
                        const PosKdsScreen()),
                  ],
                ),
                const SizedBox(height: 12),
                _section(
                  context,
                  perm,
                  title: 'Hàng hóa',
                  items: [
                    _Item('Hàng hóa', Icons.inventory_2_outlined, 'PosProducts',
                        const PosProductsScreen()),
                    _Item('Bảng giá', Icons.price_change_outlined, 'PosProducts',
                        const PosPriceListsScreen(),
                        altModules: const ['PosSell']),
                    _Item('Tra cứu BH', Icons.verified_outlined, 'PosWarranty',
                        const PosWarrantyLookupScreen()),
                    _Item('Kiểm kho', Icons.fact_check_outlined, 'PosStockCounts',
                        const WhAdaptiveStockCountList()),
                    _Item('Kiểm kho theo mã', Icons.qr_code_scanner_rounded, 'PosStockCounts',
                        const PosSerialCountScreen()),
                    _Item('Sổ seri máy', Icons.confirmation_number_outlined, 'PosProducts',
                        const PosSerialLedgerScreen()),
                    _Item('Đối soát kho', Icons.rule_folder_outlined, 'PosStockCounts',
                        const PosStockReconcileScreen()),
                    _Item('Xuất hủy', Icons.delete_forever_outlined,
                        'PosDamageIssues', const WhAdaptiveDamageIssueList()),
                    _Item('Dùng nội bộ', Icons.build_outlined,
                        'PosInternalUseIssues', const WhAdaptiveInternalUseList()),
                  ],
                ),
                const SizedBox(height: 12),
                _section(
                  context,
                  perm,
                  title: 'Khách hàng',
                  items: [
                    _Item('Khách hàng', Icons.people_outline, 'PosCustomers',
                        const PosCustomersScreen()),
                    _Item('Công nợ KH', Icons.account_balance_wallet_outlined,
                        'PosReportDebt', const PosCustomerDebtReportScreen()),
                    _Item('Voucher', Icons.confirmation_number_outlined, 'PosProducts',
                        const PosVouchersScreen(),
                        altModules: const ['PosSell']),
                    _Item('Khuyến mãi', Icons.local_offer_outlined, 'PosPromotions',
                        const PosPromotionsScreen()),
                  ],
                ),
                const SizedBox(height: 12),
                if (PermissionNavigation.canAccessModule(
                  'PosSalesReport',
                  allowedModules: auth.user?.allowedModules,
                  perm: perm,
                  role: auth.user?.role,
                )) ...[
                  const SizedBox(height: 12),
                  Material(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    child: ListTile(
                      leading: const Icon(Icons.bar_chart_outlined,
                          color: PosTheme.kiotBlue),
                      title: Text(
                        tr('Báo cáo POS'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(tr('Doanh thu, hàng hóa, công nợ')),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const PosHubScope(
                              embeddedInHub: false,
                              pushedSubPage: true,
                              child: PosReportsHubScreen(),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                if (canUseAiAssistant(context)) ...[
                const SizedBox(height: 12),
                Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  child: ListTile(
                    leading: const Icon(Icons.auto_awesome, color: Color(0xFF7C3AED)),
                    title: Text(tr('Trợ lý ảo'), style: const TextStyle(fontWeight: FontWeight.w700)),
                    subtitle: Text(tr('Hỏi & phân tích doanh thu, lợi nhuận, tồn kho, nhân sự')),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => showAiAssistant(context),
                  ),
                ),
                ],
                const SizedBox(height: 16),
                Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  child: ListTile(
                    leading: Icon(Icons.logout, color: Colors.red.shade600),
                    title: Text(
                      tr('Đăng xuất'),
                      style: TextStyle(
                        color: Colors.red.shade700,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    subtitle: Text(tr('Thoát tài khoản cửa hàng')),
                    onTap: () => showPosLogoutDialog(context),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: TextButton.icon(
                    onPressed: () => showDeleteAccountDialog(context),
                    icon: Icon(Icons.person_remove_outlined, size: 18, color: Colors.red.shade400),
                    label: Text(tr('Xóa tài khoản'), style: TextStyle(color: Colors.red.shade400)),
                  ),
                ),
                const SizedBox(height: 12),
                FutureBuilder<PackageInfo>(
                  future: _packageInfoFuture,
                  builder: (context, snap) {
                    final info = snap.data;
                    final label = info == null
                        ? '…'
                        : 'v${info.version} (${info.buildNumber})';
                    final name = SboxAppVariant.standalonePos
                        ? 'SBOX POS'
                        : 'SBOX HRM';
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                      child: Text(
                        '$name $label',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: SboxColors.slate600,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(
    BuildContext context,
    PermissionProvider perm, {
    required String title,
    required List<_Item> items,
  }) {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final visible = items.where((i) => _canSeeItem(perm, i, auth)).toList();
    if (visible.isEmpty) return const SizedBox.shrink();

    return PosMobileHubSectionGrid(
      title: title,
      items: visible
          .map(
            (item) => PosMobileHubGridItem(
              label: item.label,
              icon: item.icon,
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
            ),
          )
          .toList(),
    );
  }

  /// Thiết lập SBOX: thấy khi có quyền ít nhất một mục cấu hình.
  bool _canOpenSetup(PermissionProvider perm) => _canSeeItem(
        perm,
        const _Item('Thiết lập SBOX', Icons.tune_rounded, 'SettingsHub', SizedBox.shrink(), altModules: [
          'PosPrinters',
          'PosStorePrinters',
          'PosPrintTemplates',
          'PosEInvoice',
          'PosShipping',
          'PosCustomerDisplay',
          'PosQrOrder',
          'UserManagement',
          'Role',
        ]),
        context.read<AuthProvider>(),
      );

  static bool _canSeeItem(PermissionProvider perm, _Item item, AuthProvider auth) {
    if (!item.visible) return false;
    bool inPackage(String code) => PermissionNavigation.isAllowedByPackageOrRole(
          code,
          allowedModules: auth.user?.allowedModules,
          perm: perm,
          bypassPackageFilter:
              StoreRoleHelper.bypassesPackageFilter(auth.user?.role),
        );
    bool exact(String code) => perm.canViewExact(code) && inPackage(code);
    bool ok(String code) => PermissionNavigation.canAccessModule(
          code,
          allowedModules: auth.user?.allowedModules,
          perm: perm,
          role: auth.user?.role,
        );
    const setupExact = {
      'SettingsHub',
      'PosPrinters',
      'PosStorePrinters',
      'PosPrintTemplates',
      'PosEInvoice',
      'PosShipping',
      'PosCustomerDisplay',
    };
    if (item.altModules.isNotEmpty) {
      if (ok(item.moduleCode)) return true;
      for (final alt in item.altModules) {
        if (exact(alt) || ok(alt)) return true;
      }
      return false;
    }
    if (setupExact.contains(item.moduleCode)) {
      return exact(item.moduleCode);
    }
    return ok(item.moduleCode);
  }
}

class _Item {
  const _Item(this.label, this.icon, this.moduleCode, this.screen,
      {this.altModules = const [], this.visible = true});
  final String label;
  final IconData icon;
  final String moduleCode;
  final Widget screen;
  final List<String> altModules;
  final bool visible;
}
