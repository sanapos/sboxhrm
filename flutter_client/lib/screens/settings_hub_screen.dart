import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../widgets/page_max_width.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../app/app_shells.dart';
import '../config/sbox_app_variant.dart';
import '../models/settings_hub_sidebar_config.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../services/biometric_login_service.dart';
import '../services/branch_session.dart';
import '../services/settings_hub_sidebar_prefs.dart';
import '../utils/landing_guide_groups.dart';
import '../utils/landing_guide_url.dart';
import '../utils/landing_usage_guide.dart';
import '../utils/navigation_notifier.dart';
import '../utils/permission_navigation.dart';
import '../utils/pos_sell_settings_helper.dart';
import '../utils/responsive_helper.dart';
import '../utils/settings_hub_catalog.dart';
import '../utils/settings_hub_features.dart';
import '../utils/settings_hub_pending.dart';
import '../utils/settings_hub_hrm_hook.dart';
import '../utils/store_role_helper.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/sbox_icon_tile.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/sbox/sbox_ui.dart';
import '../widgets/settings/settings_page.dart';
import '../widgets/settings_hub_sidebar_config_dialog.dart';
import '../widgets/store_agent_support_card.dart';
import 'account_management_screen.dart';
import 'ai_settings_screen.dart';
import 'branch_management_screen.dart';
import 'landing_guide_screen.dart';
import 'notification_settings_screen.dart';
import 'pos/pos_customer_display_settings_screen.dart';
import 'pos/pos_einvoice_settings_screen.dart';
import 'pos/pos_kds_screen.dart';
import 'pos/pos_label_print_hub_screen.dart';
import 'pos/pos_payment_gateway_settings_screen.dart';
import 'pos/pos_bida_light_settings_screen.dart';
import 'pos/pos_cancel_return_settings_screen.dart';
import 'pos/pos_loyalty_settings_screen.dart';
import 'pos/pos_price_lists_screen.dart';
import 'pos/pos_printers_tabs_screen.dart';
import 'pos/pos_promotions_screen.dart';
import 'pos/pos_qr_menu_screen.dart';
import 'pos/pos_qr_table_order_screen.dart';
import 'pos/pos_resource_floor_screen.dart';
import 'pos/pos_sell_industry_settings_screen.dart';
import 'pos/pos_topping_groups_screen.dart';
import 'pos/pos_vouchers_screen.dart';
import 'pos/sell_setup/cash_shift_setup_screen.dart';
import 'pos/sell_setup/customer_debt_setup_screen.dart';
import 'pos/sell_setup/sample_data_setup_screen.dart';
import 'pos/sell_setup/sell_screen_setup_screen.dart';
import 'pos/sell_setup/staff_sale_setup_screen.dart';
import 'pos/sell_setup/stock_scale_setup_screen.dart';
import 'pos/sell_setup/table_rules_setup_screen.dart';
import 'pos/sell_setup/tax_fees_setup_screen.dart';
import 'pos/setup_wizard/pos_setup_printers.dart';
import 'pos/setup_wizard/pos_setup_wizard_screen.dart';
import 'pos_products_screen.dart';
import '../widgets/pos/pos_hub_scope.dart';
import 'pos/pos_shipping_settings_screen.dart';
import 'pos/pos_store_settings_hub_screen.dart';
import 'pos_print_templates_screen.dart';
import 'role_permissions_screen.dart';
import 'settings_screen.dart';
import 'store_access_devices_screen.dart';
import 'zalo_bot_settings_screen.dart';

/// Thiết lập SBOX: mỗi mục có một dòng nói bên trong có gì, tìm được tới từng công tắc, tình trạng từng mục
/// (chưa cấu hình / cần chú ý), mở gần đây, nhóm theo việc khách làm. Máy tính: menu nhóm bên trái + nội dung
/// bên phải. Điện thoại: ô tìm + hàng nhóm cố định phía trên, danh sách bên dưới.
class SettingsHubScreen extends StatefulWidget {
  const SettingsHubScreen({super.key, this.initialCode, this.initialAnchor});

  /// Mở đè lên màn khác để sửa đúng một mục (và tới đúng một dòng trong trang): «Quay lại» thì về màn đó.
  final String? initialCode;
  final String? initialAnchor;

  /// Mục Thiết lập người dùng này thấy được (quyền + gói) — hub và ô «Tìm chức năng» dùng chung.
  static List<SettingsHubItemDef> visibleItems(BuildContext context, List<SettingsHubItemDef> items) =>
      _settingsVisibleItems(context, items);

  /// MainLayout lắng nghe để hiện tiêu đề + nút back khi mở trang con.
  static final ValueNotifier<int> chromeEpoch = ValueNotifier(0);

  static VoidCallback? _internalBackCallback;
  static String? _activeSubPageTitle;

  /// Callback cho main_layout: đang ở trang con thì «Quay lại» về trang Thiết lập thay vì rời hẳn.
  static VoidCallback? get internalBackCallback => _internalBackCallback;
  static set internalBackCallback(VoidCallback? value) {
    final changed = (_internalBackCallback == null) != (value == null);
    _internalBackCallback = value;
    if (changed) _bumpChrome();
  }

  /// Tiêu đề trang con đang mở (cho thanh trên của main_layout).
  static String? get activeSubPageTitle => _activeSubPageTitle;
  static set activeSubPageTitle(String? value) {
    if (_activeSubPageTitle == value) return;
    _activeSubPageTitle = value;
    _bumpChrome();
  }

  static void _bumpChrome() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      chromeEpoch.value++;
    });
  }

  /// Đang mở trang con — main_layout đã có 1 nút back.
  static bool get isEmbeddedSubPage => internalBackCallback != null;

  /// Test: thay danh sách mục được phép (bỏ qua quyền / gói dịch vụ).
  @visibleForTesting
  static List<SettingsHubItemDef>? debugPermittedItems;

  /// Mục sẽ mở thẳng — giữ ở [SettingsHubPending] để nơi điều hướng không phải nạp cả màn này.
  static ValueNotifier<int?> get pendingSubIndex => SettingsHubPending.subIndex;

  /// Mở thẳng một mục theo mã chữ cố định (vd `printers`, `printTemplates`, `device`), có thể tới đúng một dòng.
  static bool openCode(String code, {String? anchor}) => SettingsHubPending.openCode(code, anchor: anchor);

  /// Người dùng này có mở được mục [code] không (quyền + gói dịch vụ).
  static bool canOpen(BuildContext context, String code) =>
      (debugPermittedItems ?? visibleItems(context, SettingsHubCatalog.itemsForCurrentApp)).any((i) => i.code == code);

  /// Mở mục [code] từ một màn bất kỳ, có thể tới đúng một dòng trong trang. Đang ở trong Thiết lập SBOX thì chuyển
  /// trang tại chỗ («Quay lại» về trang vừa đứng); từ màn khác thì mở đè lên, đóng là về màn đó.
  static void open(BuildContext context, String code, {String? anchor}) {
    final index = SettingsHubCatalog.byCode(code)?.index;
    if (index == null) return;
    final hub = context.findAncestorStateOfType<_SettingsHubScreenState>();
    if (hub != null) {
      unawaited(hub._requestOpen(index, anchor: anchor, fromPage: true));
    } else {
      unawaited(push(context, code, anchor: anchor));
    }
  }

  /// Mở mục [code] đè lên màn đang đứng (giữ nguyên màn đó), xong khi người dùng quay lại.
  static Future<void> push(BuildContext context, String code, {String? anchor}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => PosHubScope.pushed(child: SettingsHubScreen(initialCode: code, initialAnchor: anchor)),
      ));

  /// Quay lại từ trang con Thiết lập.
  static void goBack(BuildContext context) {
    final cb = internalBackCallback;
    if (cb != null) {
      cb();
    } else {
      Navigator.maybePop(context);
    }
  }

  @override
  State<SettingsHubScreen> createState() => _SettingsHubScreenState();
}

/// Một dòng trong danh sách: mục Thiết lập, màn vận hành liên quan, hoặc một thiết lập cụ thể (kết quả tìm).
class _HubEntry {
  const _HubEntry({
    required this.icon,
    required this.label,
    required this.desc,
    required this.onTap,
    this.item,
    this.external = false,
    this.searchText = '',
  });

  final IconData icon;
  final String label;

  /// Dòng xám dưới tên — đã dịch (mục: bên trong có gì; kết quả tìm: đường đi).
  final String desc;
  final VoidCallback onTap;

  /// Mục Thiết lập (để hiện tình trạng, đánh dấu đang mở); null = dòng khác.
  final SettingsHubItemDef? item;

  /// Mở sang màn khác, không phải trang Thiết lập.
  final bool external;
  final String searchText;
}

/// Một nhóm trên trang tổng quan.
class _HubSection {
  const _HubSection(this.group, {required this.items, required this.unused, required this.links});

  final SettingsHubGroup group;
  final List<SettingsHubItemDef> items;

  /// Mục ngành đang chọn không dùng tới — gập lại, vẫn mở được.
  final List<SettingsHubItemDef> unused;
  final List<SettingsHubLinkDef> links;

  bool get isEmpty => items.isEmpty && unused.isEmpty && links.isEmpty;
}

class _SettingsHubScreenState extends State<SettingsHubScreen> {
  static const _recentKey = 'settings_hub_recent';

  /// Các màn Thiết lập đang mở, màn trên cùng đứng cuối (Thiết lập trong khung chính, Thiết lập mở đè từ màn khác).
  /// Nút quay lại, tiêu đề của khung chính là biến dùng chung nên chỉ màn trên cùng được ghi, đóng thì trả lại.
  static final _open = <_SettingsHubScreenState>[];
  VoidCallback? _outerBack;
  String? _outerTitle;
  bool _outerHandlesBack = false;

  int? _selectedIndex;

  /// Trang đã dẫn sang trang đang mở (bấm dòng dẫn bên trong trang): «Quay lại» về lần lượt từng trang.
  final _trail = <int>[];

  /// Mở đè để sửa đúng một mục: hết đường quay lại thì đóng hẳn, không về trang tổng quan.
  late bool _direct = widget.initialCode != null;

  Map<String, dynamic>? _storeAgentContact;
  SettingsHubSidebarConfig? _sidebarConfig;
  bool _sidebarConfigLoading = true;
  Map<String, Map<String, dynamic>> _health = {};
  List<int> _recent = [];
  String _q = '';
  final _search = TextEditingController();
  Timer? _typing;

  /// Cột trái của trang tổng quan: chữ đang tìm không đổi gì ở đó, gõ tìm thì dùng lại chứ không dựng lại cả cột.
  Widget? _nav;
  bool _navStale = true;
  String _navLang = '';
  final _groupKeys = <String, GlobalKey>{};

  /// Nhóm đang mở phần «Chưa dùng với ngành…».
  final _unusedOpen = <String>{};

  bool get _isTop => _open.isNotEmpty && identical(_open.last, this);

  bool get _isSuperAdmin =>
      (Provider.of<AuthProvider>(context, listen: false).currentUser?.role ?? '').toLowerCase() == 'superadmin';

  @override
  void initState() {
    super.initState();
    if (_open.isNotEmpty) {
      _outerBack = SettingsHubScreen.internalBackCallback;
      _outerTitle = SettingsHubScreen.activeSubPageTitle;
      _outerHandlesBack = SettingsLeaveGuard.hostHandlesBack;
    }
    _open.add(this);
    SettingsHubSidebarPrefs.setCache(null);
    final initial = widget.initialCode == null ? null : SettingsHubCatalog.byCode(widget.initialCode!)?.index;
    if (initial != null) {
      _selectedIndex = initial;
      // Đặt sau khung hình đầu: trang ở lớp dưới cũng nghe neo này.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) SettingsHubPending.anchor.value = widget.initialAnchor;
      });
    } else if (SettingsHubScreen.pendingSubIndex.value case final pending?) {
      _selectedIndex = pending;
      SettingsHubScreen.pendingSubIndex.value = null;
    }
    SettingsHubScreen.activeSubPageTitle = _selectedIndex == null ? null : _labelForIndex(_selectedIndex!);
    SettingsHubScreen.internalBackCallback = _selectedIndex == null ? null : _requestBack;
    SettingsHubScreen.pendingSubIndex.addListener(_onPendingSubIndex);
    BranchSession.instance.addListener(_onBranchSessionChanged);
    _loadStoreAgentContact();
    _loadSidebarConfig();
    _loadHealth();
    _loadRecent();
  }

  @override
  void dispose() {
    SettingsHubScreen.pendingSubIndex.removeListener(_onPendingSubIndex);
    BranchSession.instance.removeListener(_onBranchSessionChanged);
    final wasTop = _isTop;
    _open.remove(this);
    if (wasTop) {
      final under = _open.isNotEmpty;
      SettingsLeaveGuard.hostHandlesBack = under && _outerHandlesBack;
      SettingsHubScreen.internalBackCallback = under ? _outerBack : null;
      SettingsHubScreen.activeSubPageTitle = under ? _outerTitle : null;
    }
    _typing?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _navStale = true;
  }

  @override
  void didUpdateWidget(SettingsHubScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _navStale = true;
  }

  @override
  void setState(VoidCallback fn) {
    _navStale = true;
    super.setState(fn);
  }

  /// Gõ liền tay thì lọc một lần khi ngừng: trên T1, T2 mỗi lần lọc và vẽ lại mất cả trăm mili giây, lọc theo từng
  /// chữ làm bàn phím rơi chữ («chi nhanh» còn «chi nha»).
  void _onTyped(String v) {
    _typing?.cancel();
    if (v.trim().isEmpty) {
      _setQuery(v);
    } else {
      _typing = Timer(const Duration(milliseconds: 90), () => _setQuery(v));
    }
  }

  void _setQuery(String v) {
    _typing?.cancel();
    if (mounted && v != _q) super.setState(() => _q = v);
  }

  Future<void> _loadSidebarConfig() async {
    final config = await SettingsHubSidebarPrefs.load();
    if (!mounted) return;
    setState(() {
      _sidebarConfig = config;
      _sidebarConfigLoading = false;
    });
  }

  Future<void> _loadStoreAgentContact() async {
    if (_isSuperAdmin) return;
    try {
      final res = await ApiService().getStoreAgentContact();
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] != null) {
        setState(() => _storeAgentContact = Map<String, dynamic>.from(res['data'] as Map));
      }
    } catch (_) {}
  }

  Future<void> _loadHealth() async {
    if (_isSuperAdmin) return;
    try {
      final r = await ApiService().getSettingsHealth();
      if (!mounted || r['isSuccess'] != true || r['data'] is! List) return;
      setState(() => _health = {
            for (final x in (r['data'] as List).whereType<Map>()) '${x['key']}': Map<String, dynamic>.from(x),
          });
    } catch (_) {}
    await _loadPrinterHealth();
  }

  /// Nhãn ô «Máy in» tính ngay trên thiết bị: máy chủ không biết đang mở ở máy nào nên trước cộng
  /// máy nội bộ của MỌI thiết bị (C20 chỉ cắm 1 máy USB mà ghi «4 máy in»). Giờ = máy cài trên chính
  /// máy này + máy đang chia sẻ dùng chung (cloud); máy nội bộ của thiết bị khác không tính.
  Future<void> _loadPrinterHealth() async {
    try {
      final summary = await loadPosSetupPrinterSummary();
      if (!mounted) return;
      // Cửa hàng bán hàng (máy chủ mới có theo dõi món + gói có bán hàng): chưa có máy in = việc cần làm.
      final posChecks = _health.containsKey('products') && _isPermitted(16);
      final item = posPrinterHealthItem(
        summary,
        posChecks: posChecks,
        kitchenNeeded: PosSellSettingsHelper.lastProfile?.usesKitchenNotify ?? false,
      );
      setState(() => _health = {..._health, 'cloudPrinter': item});
    } catch (_) {}
  }

  Future<void> _loadRecent() async {
    try {
      final p = await SharedPreferences.getInstance();
      final list = p.getStringList(_recentKey) ?? const [];
      if (!mounted) return;
      setState(() => _recent = list
          .map(int.tryParse)
          .whereType<int>()
          .map(SettingsHubCatalog.canonicalIndex)
          .toSet()
          .toList());
    } catch (_) {}
  }

  Future<void> _remember(int index) async {
    final i = SettingsHubCatalog.canonicalIndex(index);
    _recent = [i, ..._recent.where((x) => x != i)].take(6).toList();
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_recentKey, _recent.map((e) => '$e').toList());
    } catch (_) {}
  }

  void _onPendingSubIndex() {
    final idx = SettingsHubScreen.pendingSubIndex.value;
    if (idx == null || !mounted || !_isTop) return;
    SettingsHubScreen.pendingSubIndex.value = null;
    // Qua cùng cửa hỏi «chưa lưu» như bấm menu — trước đây mở thẳng, mất thay đổi trang đang sửa.
    // Neo (nếu có) do [SettingsHubPending.openCode] đặt ngay sau lời gọi này.
    unawaited(_requestOpen(idx, keepAnchor: true));
  }

  String? _labelForIndex(int index) => SettingsHubCatalog.byIndex(index)?.label;

  bool _canCustomizeSidebar() {
    final role = (Provider.of<AuthProvider>(context, listen: false).currentUser?.role ?? '').toLowerCase();
    if (role == 'superadmin' || role == 'admin') return true;
    return Provider.of<PermissionProvider>(context, listen: false).canEdit('SystemSettings');
  }

  /// Khi cửa hàng mới có 1 chi nhánh: mục «Chi nhánh» đổi thành «Thêm chi nhánh»
  /// (cây / thống kê nhiều CN ẩn trong màn) để hướng nâng cấp, không gây rối.
  List<SettingsHubItemDef> _applyBranchLabel(List<SettingsHubItemDef> items) {
    final s = BranchSession.instance;
    // Chỉ người xem cả cửa hàng mới biết đúng số chi nhánh (quản lý chi nhánh chỉ thấy chi nhánh của mình).
    if (!s.loaded || !s.canSeeAll || s.branches.length > 1) return items;
    return [
      for (final i in items)
        if (i.code == 'branch')
          i.copyWith(
            icon: Icons.add_business_outlined,
            label: 'Thêm chi nhánh',
            desc: s.branches.isEmpty ? 'Chưa có chi nhánh nào' : 'Đang có 1 chi nhánh',
          )
        else
          i,
    ];
  }

  /// Thêm / xóa chi nhánh xong ([BranchSession.load]) → nhãn mục «Chi nhánh» cập nhật ngay.
  void _onBranchSessionChanged() {
    if (mounted) setState(() {});
  }

  /// App SBOX POS / KDS: chỉ các mục bán hàng, không có nhân sự / lương (gói đó cũng không chứa các màn này).
  List<SettingsHubItemDef> _permittedHubItems() =>
      SettingsHubScreen.debugPermittedItems ??
      SettingsHubScreen.visibleItems(context, _applyBranchLabel(SettingsHubCatalog.itemsForCurrentApp));

  List<SettingsHubItemDef> _orderedHubItems() => SettingsHubCatalog.applyConfig(_permittedHubItems(), _sidebarConfig);

  /// Mục cửa hàng đã tắt ở «Sắp xếp / ẩn mục» — không nằm trong danh sách nhưng ô tìm vẫn ra và cuối trang có nhắc.
  List<SettingsHubItemDef> _hiddenHubItems() {
    final config = _sidebarConfig;
    if (config == null || config.order.isEmpty) return const [];
    final hidden = SettingsHubCatalog.hiddenFor(config);
    return [for (final i in _permittedHubItems()) if (hidden.contains(i.index)) i];
  }

  bool _isPermitted(int index) {
    final i = SettingsHubCatalog.canonicalIndex(index);
    return _permittedHubItems().any((x) => x.index == i);
  }

  Future<void> _openSidebarConfigDialog() async {
    final permitted = _permittedHubItems();
    if (permitted.isEmpty) return;
    final initial = _sidebarConfig ?? SettingsHubSidebarConfig.defaults(SettingsHubCatalog.defaultOrder);
    final saved = await SettingsHubSidebarConfigDialog.show(
      context,
      initialConfig: initial,
      permittedItems: permitted,
      onSave: SettingsHubSidebarPrefs.save,
    );
    if (!mounted || saved == null) return;
    setState(() => _sidebarConfig = saved);
    final visibleIds = SettingsHubCatalog.applyConfig(permitted, saved).map((e) => e.index).toSet();
    if (_selectedIndex != null && !visibleIds.contains(_selectedIndex)) _closeSubPage();
  }

  // ─── Mở / đóng trang con ───────────────────────────────────────

  void _openSubPage(int index) {
    setState(() => _selectedIndex = index);
    if (_isTop) {
      SettingsHubScreen.activeSubPageTitle = _labelForIndex(index);
      SettingsHubScreen.internalBackCallback = _requestBack;
    }
    _remember(index);
  }

  /// Mở mục [index] — hỏi trước nếu trang đang mở chưa lưu. [fromPage]: bấm dòng dẫn bên trong trang, nhớ đường
  /// về. [anchor]: dòng cần cuộn tới; [keepAnchor]: nơi gọi đã đặt neo rồi.
  Future<void> _requestOpen(int index, {String? anchor, bool fromPage = false, bool keepAnchor = false}) async {
    if (_selectedIndex != index) {
      if (!await SettingsLeaveGuard.canLeave() || !mounted) return;
      final from = _selectedIndex;
      if (fromPage && from != null) {
        _trail.add(from);
      } else {
        _trail.clear();
        _direct = false;
      }
      _openSubPage(index);
    }
    // Neo cũ (dòng đang ẩn nên chưa ai nhận) cũng xóa ở đây, không để trang mở sau nhận nhầm.
    if (!keepAnchor) SettingsHubPending.anchor.value = anchor;
  }

  /// «Quay lại»: về trang đã dẫn sang trang này; hết thì về trang tổng quan, hoặc đóng hẳn khi mở đè từ màn khác.
  Future<void> _requestBack() async {
    if (!await SettingsLeaveGuard.canLeave() || !mounted) return;
    if (_trail.isNotEmpty) return _openSubPage(_trail.removeLast());
    if (_direct) return Navigator.of(context).pop();
    _closeSubPage();
  }

  /// «Tổng quan thiết lập» ở menu trái: về thẳng trang tổng quan.
  Future<void> _requestHome() async {
    if (_selectedIndex == null) return;
    if (await SettingsLeaveGuard.canLeave()) _closeSubPage();
  }

  void _closeSubPage() {
    _trail.clear();
    _direct = false;
    if (!mounted) {
      _selectedIndex = null;
      return;
    }
    setState(() => _selectedIndex = null);
    if (_isTop) {
      SettingsHubScreen.activeSubPageTitle = null;
      SettingsHubScreen.internalBackCallback = null;
    }
    _loadHealth();
  }

  Widget _getScreen(int index) {
    // Mở thẳng (lối tắt, thông báo) cũng phải đúng quyền / gói dịch vụ.
    if (!_isPermitted(index)) {
      return const _SettingsAccessDeniedScreen(
        title: 'Không có quyền truy cập',
        message: 'Tài khoản của bạn chưa được cấp quyền mục thiết lập này, hoặc gói dịch vụ chưa có chức năng này.',
      );
    }
    switch (index) {
      case 7:
        return const AccountManagementScreen();
      case 8:
        return const RolePermissionsScreen();
      case 11:
        return const AiSettingsScreen();
      case 13:
        return const BranchManagementScreen();
      case 15:
        return const PosPrintTemplatesScreen(embeddedInSettings: true);
      case 16:
        return const PosSellIndustrySettingsScreen();
      case 17:
        return const PosStoreSettingsHubScreen();
      case 18:
        return const PosPrintersTabsScreen();
      case 19:
        return const PosResourceFloorScreen(manageMode: true, embedded: true, showAppBar: false);
      case 21:
        return const NotificationSettingsScreen();
      case 23:
        return const PosCustomerDisplaySettingsScreen(embeddedInSettings: true);
      case 26:
        return const PosEInvoiceSettingsScreen();
      case 27:
        return const PosShippingSettingsScreen();
      case 28:
        return const PosPaymentGatewaySettingsScreen();
      case 29:
        return const PosPrintersTabsScreen(cloudFirst: true);
      case 30:
        // Bản POS (main_pos.dart) không nạp móc HRM — thiếu case này thì «Thiết bị truy cập» ra trang trắng.
        return const StoreAccessDevicesScreen();
      case 32:
        return const PosQrTableOrderScreen();
      case 33:
        return const PosLoyaltySettingsScreen();
      case 34:
        return const PosCancelReturnSettingsScreen();
      case 35:
        return const PosBidaLightSettingsScreen();
      case 36:
        return const ZaloBotSettingsScreen();
      case 37:
        return const PosSetupWizardScreen(embedded: true);
      case 38:
        return const SellScreenSetupScreen();
      case 39:
        return const TableRulesSetupScreen();
      case 40:
        return const CashShiftSetupScreen();
      case 41:
        return const StaffSaleSetupScreen();
      case 42:
        return const CustomerDebtSetupScreen();
      case 43:
        return const TaxFeesSetupScreen();
      case 44:
        return const StockScaleSetupScreen();
      case 45:
        return const SampleDataSetupScreen();
      default:
        // Các mục chỉ có ở SBOX HRM được gắn từ main.dart; bản SBOX Bán Hàng không nạp chúng.
        return settingsHubHrmPage?.call(index) ?? const SizedBox();
    }
  }

  /// Mở màn vận hành (Bảng giá, Khuyến mãi…) đè lên; màn nhân sự thì chuyển menu chính.
  Future<void> _openLink(SettingsHubLinkDef l) async {
    if (l.navModule case final module?) {
      if (!await SettingsLeaveGuard.canLeave() || !mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
      NavigationNotifier.goToModule(module);
      return;
    }
    final Widget? page = switch (l.code) {
      'qrMenu' => const PosQrMenuScreen(),
      'kds' => const PosKdsScreen(),
      'promotions' => const PosPromotionsScreen(),
      'vouchers' => const PosVouchersScreen(),
      'priceLists' => const PosPriceListsScreen(),
      'toppings' => const PosToppingGroupsScreen(),
      'labels' => const PosLabelPrintHubScreen(),
      _ => null,
    };
    if (page == null) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: page)));
  }

  // ─── Nội dung danh sách ────────────────────────────────────────

  List<SettingsHubLinkDef> _visibleLinks() {
    final profile = PosSellSettingsHelper.lastProfile;
    final user = Provider.of<AuthProvider>(context, listen: false).user;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    return [
      for (final l in SettingsHubCatalog.linksForCurrentApp)
        if ((!l.fnbOnly || profile == null || profile.usesKitchenNotify) &&
            (l.navModule == null || NavigationNotifier.mainLayoutReady.value) &&
            (SettingsHubScreen.debugPermittedItems != null ||
                PermissionNavigation.canAccessModule(
                  l.moduleCode,
                  allowedModules: user?.allowedModules,
                  perm: perm,
                  role: user?.role,
                )))
          l,
    ];
  }

  List<_HubSection> _sections() {
    final items = _orderedHubItems();
    final links = _visibleLinks();
    final profile = PosSellSettingsHelper.lastProfile;
    final timed = PosSellSettingsHelper.usageHas('timedProducts') || PosSellSettingsHelper.usageHas('dayProducts');
    bool fits(SettingsHubItemDef i) => profile == null || SettingsHubCatalog.fitsIndustry(i.code, profile, timed: timed);
    return [
      for (final g in SettingsHubCatalog.groups)
        _HubSection(
          g,
          items: [for (final i in items) if (i.groupTitle == g.title && fits(i)) i],
          unused: [for (final i in items) if (i.groupTitle == g.title && !fits(i)) i],
          links: [for (final l in links) if (l.groupTitle == g.title) l],
        ),
    ].where((s) => !s.isEmpty).toList();
  }

  _HubEntry _itemEntry(SettingsHubItemDef i, {String? desc}) => _HubEntry(
        icon: i.icon,
        label: i.label,
        desc: desc ?? tr(i.desc),
        item: i,
        // Cả bản dịch: app đang tiếng Anh / Hàn… gõ «printer» cũng ra.
        searchText: '${i.searchText} ${tr(i.label)} ${tr(i.desc)} ${tr(i.groupTitle)}',
        onTap: () => _requestOpen(i.index),
      );

  _HubEntry _linkEntry(SettingsHubLinkDef l, {bool showGroup = false}) => _HubEntry(
        icon: l.icon,
        label: l.label,
        desc: showGroup ? '${tr(l.groupTitle)} · ${tr(l.desc)}' : tr(l.desc),
        external: true,
        searchText: '${l.searchText} ${tr(l.label)} ${tr(l.desc)} ${tr(l.groupTitle)}',
        onTap: () => _openLink(l),
      );

  /// Kết quả tìm: mục, từng thiết lập bên trong các mục, màn liên quan, cài đặt cá nhân — xếp chung một danh sách.
  List<_HubEntry> _searchHits() {
    final hidden = _hiddenHubItems();
    final items = [..._orderedHubItems(), ...hidden];
    final byCode = {for (final i in items) i.code: i};
    String where(SettingsHubItemDef page, String desc) => hidden.contains(page) ? '${tr('Đang ẩn')} · $desc' : desc;
    return SettingsHubCatalog.rank<_HubEntry>(
      [
        for (final i in items) _itemEntry(i, desc: where(i, '${tr(i.groupTitle)} · ${tr(i.desc)}')),
        for (final l in _visibleLinks()) _linkEntry(l, showGroup: true),
        for (final f in SettingsHubFeatures.of(items))
          if (byCode[f.itemCode] case final page?)
            _HubEntry(
              icon: page.icon,
              label: f.label,
              desc: where(page, '${tr(page.groupTitle)} › ${tr(page.label)}'),
              searchText: '${f.searchText} ${page.label} ${tr(f.label)} ${tr(page.label)}',
              onTap: () => _requestOpen(page.index, anchor: f.target),
            ),
        for (final p in SettingsHubFeatures.personal)
          if (_hasPersonal(p))
            _HubEntry(
              icon: p.icon,
              label: p.label,
              desc: tr('Cài đặt cá nhân'),
              external: true,
              searchText: '${p.searchText} ${tr(p.label)}',
              onTap: () {
                SettingsHubPending.anchor.value = p.anchor;
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen(showAppBar: true)));
              },
            ),
      ],
      _q,
      label: (h) => h.label,
      text: (h) => h.searchText,
    ).take(30).toList();
  }

  /// Dòng có thật trên trang «Cài đặt» của máy này.
  bool _hasPersonal(SettingsPersonalDef p) => switch (p.anchor) {
        'meQuickLogin' => AppShells.quickLoginTiles != null && BiometricLoginService.instance.offered,
        'meBottomBar' => Responsive.isMobile(context) && !SboxAppVariant.companionApp,
        _ => true,
      };

  LandingGuideData? _guide;
  String _guideQuery = '';
  List<LandingGuideSearchHit> _guideFound = const [];

  // SBOX POS iOS: bài hướng dẫn chung có nhắc chức năng nhân sự (App Store 2.3.1).
  static bool get _guideOffered => !SboxAppVariant.iosPosApp;

  /// Bài hướng dẫn nói về từ đang tìm: «gộp bàn», «hạn sử dụng», «định lượng» có trong app nhưng không phải một
  /// mục thiết lập — chỉ sang cách làm, để khách không tưởng là không có.
  List<_HubEntry> _guideHits() {
    final q = _q.trim().toLowerCase();
    if (q.length < 3 || !_guideOffered) return const [];
    if (_guideQuery != q) {
      _guideQuery = q;
      // Gõ có dấu thì bài phải có đúng chữ đó: «két» không ra «kết nối».
      final plain = SboxCommandPalette.fold(q) == q;
      bool says(LandingUsageGuideStep s) =>
          plain || [s.title, s.desc, s.tip, ...s.keywords, ...s.bullets].any((t) => t.toLowerCase().contains(q));
      _guideFound = (_guide ??= LandingGuideData.defaults).search(q).where((h) => says(h.step)).take(3).toList();
    }
    return [
      for (final h in _guideFound)
        _HubEntry(
          icon: Icons.menu_book_outlined,
          label: h.step.title,
          desc: switch (LandingGuideGroups.locate(h.step.id)) {
            (final area, final group) => '${tr(area.title)} › ${tr(group.title)}',
            null => tr('Hướng dẫn sử dụng'),
          },
          external: true,
          onTap: () => _openGuide(
              GuideDeepLink(section: LandingGuideData.keyForIndex(h.sectionIndex), stepId: h.step.id)),
        ),
    ];
  }

  void _openGuide([GuideDeepLink? link]) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => LandingGuideScreen(initialLink: link)));

  static String _guideTitle(bool hasHits) =>
      hasHits ? 'Cách làm trong Hướng dẫn sử dụng' : 'Không có mục thiết lập này. Cách làm có trong Hướng dẫn sử dụng:';

  String _unusedLabel(int count) =>
      '${tr('Chưa dùng với ngành')} «${tr(PosSellSettingsHelper.lastProfile?.label ?? '')}» ($count)';

  @override
  Widget build(BuildContext context) {
    // Chỉ tự vẽ thanh tiêu đề khi shell (MainLayout) không có thanh tiêu đề trên cùng route.
    final ownChrome = !HrmShellChrome.isVisible(context);
    final wide = MediaQuery.of(context).size.width >= 1100;
    final sub = _selectedIndex;
    if (_isTop) {
      SettingsHubScreen.activeSubPageTitle = sub == null ? null : _labelForIndex(sub);
      if (sub == null) {
        SettingsHubScreen.internalBackCallback = null;
      } else {
        SettingsHubScreen.internalBackCallback ??= _requestBack;
      }
      // Mở thành trang riêng (app đồng hành, POS): nút Back của máy cũng về danh sách và hỏi nếu chưa lưu.
      SettingsLeaveGuard.hostHandlesBack = ownChrome && sub != null;
    }

    // Khóa theo mục: «Máy in» và lối tắt «Máy in cloud» cùng một màn, mở mục nào phải dựng lại mục đó.
    final page = sub == null ? _home(wide) : KeyedSubtree(key: ValueKey('settings-$sub'), child: _getScreen(sub));
    // Một cột hay hai cột vẫn là một Row có trang đứng cuối: xoay máy, kéo cửa sổ qua mốc này chỉ thêm bớt cột trái,
    // trang đang mở giữ nguyên phần chưa lưu.
    final content = ColoredBox(
      color: PosTheme.background,
      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (wide) ...[
          SizedBox(width: 290, child: _navColumn()),
          const VerticalDivider(width: 1, color: SboxColors.border),
        ],
        Expanded(key: const ValueKey('settings-page'), child: page),
      ]),
    );
    // Luôn cùng một cấu trúc (Scaffold), chỉ bật / tắt AppBar. Trước đây trả `content` trần khi
    // shell có thanh tiêu đề, bọc Scaffold khi không — trạng thái này đổi lúc mở menu / hộp
    // thoại → cả trang con bị dựng lại từ đầu (vd. Máy in cloud: chọn menu ⋮ không chạy).
    return PopScope(
      canPop: !ownChrome || sub == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestBack();
      },
      child: Scaffold(
        backgroundColor: PosTheme.background,
        appBar: !ownChrome
            ? null
            : AppBar(
                title: Text(tr((sub == null ? null : _labelForIndex(sub)) ?? 'Thiết lập SBOX')),
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: tr('Quay lại'),
                  onPressed: sub == null ? () => Navigator.maybePop(context) : _requestBack,
                ),
              ),
        body: content,
      ),
    );
  }

  // ─── Tình trạng ────────────────────────────────────────────────

  Map<String, dynamic>? _healthOf(SettingsHubItemDef i) => i.healthKey == null ? null : _health[i.healthKey];

  (SboxTone, IconData)? _toneOf(String? status) => switch (status) {
        'todo' => (SboxTone.warning, Icons.radio_button_unchecked_rounded),
        'warn' => (SboxTone.danger, Icons.error_outline_rounded),
        'ok' => (SboxTone.success, Icons.check_circle_rounded),
        'info' => (SboxTone.neutral, Icons.info_outline_rounded),
        'tip' => (SboxTone.brand, Icons.lightbulb_outline_rounded),
        _ => null,
      };

  Widget? _statusChip(SettingsHubItemDef? i) {
    if (i == null) return null;
    final h = _healthOf(i);
    final t = _toneOf(h?['status']?.toString());
    if (h == null || t == null) return null;
    return SboxStatusChip(label: '${h['text'] ?? ''}', tone: t.$1, icon: t.$2);
  }

  // ─── Menu bên trái (máy tính) ──────────────────────────────────

  Widget _navColumn() {
    if (_selectedIndex != null) return _sideNav();
    final lang = tr('Thiết lập SBOX');
    if (_nav == null || _navStale || lang != _navLang) {
      _nav = _sideNav();
      _navStale = false;
      _navLang = lang;
    }
    return _nav!;
  }

  Widget _sideNav() {
    final searching = _q.trim().isNotEmpty;
    return Material(
      color: SboxColors.surface,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Trang tổng quan đã có ô tìm kiếm lớn; chỉ hiện ô này khi đang mở một trang con.
        if (_selectedIndex != null)
          Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 8), child: _searchField('Tìm thiết lập'))
        else
          const SizedBox(height: 10),
        Expanded(
          child: ListView(padding: const EdgeInsets.only(bottom: 16), children: [
            _navTile(
              _HubEntry(icon: Icons.space_dashboard_outlined, label: 'Tổng quan thiết lập', desc: '', onTap: _requestHome),
              selected: _selectedIndex == null,
            ),
            if (searching && _selectedIndex != null)
              ..._navHits()
            else
              for (final s in _sections()) ..._navSection(s),
          ]),
        ),
        if (_canCustomizeSidebar())
          Padding(
            padding: const EdgeInsets.all(10),
            child: TextButton.icon(
              onPressed: _sidebarConfigLoading ? null : _openSidebarConfigDialog,
              icon: const Icon(Icons.dashboard_customize_outlined, size: 18),
              label: Text(tr('Sắp xếp / ẩn mục')),
            ),
          ),
      ]),
    );
  }

  List<Widget> _navHits() {
    final hits = _searchHits();
    final guides = _guideHits();
    Widget note(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 4),
          child: Text(tr(s), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
        );
    return [
      for (final h in hits) _navTile(h, selected: h.item != null && _isSelected(h.item!), twoLines: true),
      if (guides.isNotEmpty) note(_guideTitle(hits.isNotEmpty)),
      for (final g in guides) _navTile(g, selected: false, twoLines: true),
      if (hits.isEmpty && guides.isEmpty) note('Không tìm thấy thiết lập'),
    ];
  }

  bool _isSelected(SettingsHubItemDef i) =>
      _selectedIndex != null && SettingsHubCatalog.canonicalIndex(_selectedIndex!) == i.index;

  List<Widget> _navSection(_HubSection s) {
    final open = _unusedOpen.contains(s.group.title) || s.unused.any(_isSelected);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
        child: Text(tr(s.group.title).toUpperCase(),
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: SboxColors.slate400, letterSpacing: 0.4)),
      ),
      for (final i in s.items) _navTile(_itemEntry(i), selected: _isSelected(i)),
      for (final l in s.links) _navTile(_linkEntry(l), selected: false),
      if (s.unused.isNotEmpty) _unusedToggle(s, open, dense: true),
      if (open)
        for (final i in s.unused) _navTile(_itemEntry(i), selected: _isSelected(i)),
    ];
  }

  Widget _navTile(_HubEntry e, {required bool selected, bool twoLines = false}) {
    final dot = switch (e.item == null ? null : _healthOf(e.item!)?['status']?.toString()) {
      'todo' => SboxColors.warning,
      'warn' => SboxColors.danger,
      _ => null,
    };
    final fg = selected ? SboxColors.brand700 : SboxColors.slate800;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: Material(
        color: selected ? SboxColors.brand50 : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: e.onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: twoLines ? 7 : 9),
            child: Row(children: [
              Icon(e.icon, size: 19, color: selected ? SboxColors.brand700 : SboxColors.slate500),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr(e.label),
                      maxLines: twoLines ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: selected ? FontWeight.w800 : FontWeight.w600, color: fg)),
                  if (twoLines)
                    Text(e.desc,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
                ]),
              ),
              if (dot != null) Container(width: 8, height: 8, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
              if (e.external) const Icon(Icons.open_in_new_rounded, size: 14, color: SboxColors.slate400),
            ]),
          ),
        ),
      ),
    );
  }

  /// Ô tìm luôn là một nút riêng với trình đọc màn hình. Để mặc định thì lúc không có kết quả nó bị gộp chung với cả
  /// khung bên dưới: bản web tạo lại ô nhập, chữ đang gõ mất sạch.
  Widget _searchField(String hint) => Semantics(container: true, child: _searchInput(hint));

  Widget _searchInput(String hint) => TextField(
        controller: _search,
        onChanged: _onTyped,
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(Icons.search_rounded, size: 20),
          suffixIcon: _q.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  tooltip: tr('Xóa'),
                  onPressed: () {
                    _search.clear();
                    _setQuery('');
                  },
                ),
          hint: SboxFitHint(tr(hint)),
          filled: true,
          fillColor: Colors.white,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: SboxColors.border)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: SboxColors.border)),
        ),
      );

  // ─── Trang tổng quan ───────────────────────────────────────────

  Widget _home(bool wide) {
    final hPad = wide ? 28.0 : 12.0;
    final searching = _q.trim().isNotEmpty;
    final sections = _sidebarConfigLoading || searching ? const <_HubSection>[] : _sections();
    final children = <Widget>[];
    if (_storeAgentContact != null && !searching) {
      children.addAll([StoreAgentSupportCard.fromMap(_storeAgentContact!), const SizedBox(height: 14)]);
    }
    if (_sidebarConfigLoading) {
      children.add(const Padding(padding: EdgeInsets.symmetric(vertical: 48), child: Center(child: CircularProgressIndicator(strokeWidth: 2))));
    } else if (searching) {
      final hits = _searchHits();
      final guides = _guideHits();
      if (hits.isNotEmpty) children.add(_entryList(hits));
      if (guides.isNotEmpty) {
        children.addAll([
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 14, 6, 8),
            child: Text(tr(_guideTitle(hits.isNotEmpty)),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: SboxColors.slate600)),
          ),
          _entryList(guides),
        ]);
      }
      if (hits.isEmpty && guides.isEmpty) {
        children.add(SboxEmptyState(
          icon: Icons.search_off_rounded,
          title: 'Không tìm thấy thiết lập',
          message: 'Thử từ khóa khác, ví dụ: VAT, máy in, loa MoMo.',
          action: _guideOffered
              ? SboxButton.secondary(label: 'Hướng dẫn sử dụng', icon: Icons.menu_book_outlined, onPressed: _openGuide)
              : null,
        ));
      }
    } else {
      final ordered = _orderedHubItems();
      final todo = _checklist(ordered);
      if (todo != null) children.addAll([todo, const SizedBox(height: 14)]);
      final recent = _recent.map((i) => ordered.where((x) => x.index == i).firstOrNull).whereType<SettingsHubItemDef>().toList();
      if (recent.isNotEmpty) children.addAll([_recentRow(recent), const SizedBox(height: 14)]);
      for (final s in sections) {
        children.addAll([_groupTitle(s.group, wide), _sectionBody(s), const SizedBox(height: 10)]);
      }
      final hidden = _hiddenHubItems();
      if (hidden.isNotEmpty) children.add(_hiddenNote(hidden));
    }
    final list = ListView(
      padding: EdgeInsets.fromLTRB(hPad, wide ? 2 : 6, hPad, 32),
      children: [
        Center(child: PageMaxWidth(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children))),
      ],
    );
    // Ô tìm (điện thoại thêm hàng nhóm) đứng yên phía trên — danh sách dài, không phải cuộn lên lại.
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (wide)
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 12),
          child: Center(child: PageMaxWidth(child: _header(true))),
        )
      else
        Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 6), child: _header(false)),
      if (!wide && sections.length > 2) _groupChips(sections),
      Expanded(child: list),
    ]);
  }

  Widget _groupTitle(SettingsHubGroup g, bool wide) => Padding(
        key: _groupKeys.putIfAbsent(g.title, GlobalKey.new),
        padding: EdgeInsets.fromLTRB(wide ? 2 : 6, wide ? 8 : 10, 0, wide ? 8 : 6),
        child: Row(children: [
          Icon(g.icon, size: wide ? 18 : 15, color: g.color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(wide ? tr(g.title) : tr(g.title).toUpperCase(),
                style: TextStyle(
                    fontSize: wide ? 15 : 12,
                    letterSpacing: wide ? 0 : 0.4,
                    fontWeight: FontWeight.w800,
                    color: wide ? SboxColors.slate800 : SboxColors.slate500)),
          ),
        ]),
      );

  /// Hàng tên nhóm cuộn ngang: chạm là nhảy tới nhóm đó.
  Widget _groupChips(List<_HubSection> sections) => SizedBox(
        height: 42,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          itemCount: sections.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (_, k) {
            final g = sections[k].group;
            return ActionChip(
              visualDensity: VisualDensity.compact,
              avatar: Icon(g.icon, size: 16, color: g.color),
              label: Text(tr(g.title), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              onPressed: () {
                final target = _groupKeys[g.title]?.currentContext;
                if (target != null) Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
              },
            );
          },
        ),
      );

  Widget _header(bool wide) {
    if (wide) {
      return Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Thiết lập SBOX'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: SboxColors.slate900)),
            Text(tr(SboxAppVariant.standalonePos
                ? 'Mọi cấu hình của cửa hàng: bán hàng, thanh toán, in ấn, người dùng'
                : 'Mọi cấu hình của cửa hàng: bán hàng, thanh toán, in ấn, nhân sự, lương, người dùng'), style: const TextStyle(color: SboxColors.slate500)),
          ]),
        ),
        SizedBox(width: 420, child: _searchField('Tìm thiết lập: VAT, máy in, loa MoMo…')),
      ]);
    }
    return Row(children: [
      Expanded(child: _searchField('Tìm thiết lập: VAT, máy in, loa MoMo…')),
      if (_canCustomizeSidebar())
        IconButton(
          tooltip: tr('Sắp xếp / ẩn mục'),
          onPressed: _sidebarConfigLoading ? null : _openSidebarConfigDialog,
          icon: const Icon(Icons.dashboard_customize_outlined, color: SboxColors.brand600),
        ),
    ]);
  }

  /// Mục «Món / hàng hóa» trong «Việc cần làm» — không phải mục Thiết lập (màn vận hành), mở màn Hàng hóa.
  static const _productsDef = SettingsHubItemDef(
    index: -1, code: 'products', icon: Icons.restaurant_menu_rounded, label: 'Món / hàng hóa',
    desc: '', groupTitle: SettingsHubCatalog.gGoods, healthKey: 'products',
  );

  /// «Món / hàng hóa» chỉ cho cửa hàng có bán hàng (cùng điều kiện mục «Ngành hàng»).
  List<SettingsHubItemDef> _checklistItems(List<SettingsHubItemDef> items) => [
        if (_health.containsKey('products') && _isPermitted(16)) _productsDef,
        ...items,
      ];

  void _openChecklistItem(SettingsHubItemDef i) {
    if (i.index >= 0) {
      unawaited(_requestOpen(i.index));
      return;
    }
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: const PosProductsScreen())))
        .then((_) => _loadHealth());
  }

  /// «Việc cần làm»: mục chưa cấu hình / cần chú ý + tiến độ. Gợi ý (tip) không bắt buộc, không tính tiến độ.
  Widget? _checklist(List<SettingsHubItemDef> items) {
    final all = _checklistItems(items).where((i) => _healthOf(i) != null).toList();
    final tracked = all.where((i) => _healthOf(i)!['status'] != 'tip').toList();
    final tips = all.where((i) => _healthOf(i)!['status'] == 'tip').toList();
    final wizard = items.any((i) => i.code == 'setupWizard');
    if (tracked.isEmpty && tips.isEmpty) return null;
    final pending = tracked.where((i) => ['todo', 'warn'].contains(_healthOf(i)!['status'])).toList()
      ..sort((a, b) => (_healthOf(a)!['status'] == 'warn' ? 0 : 1).compareTo(_healthOf(b)!['status'] == 'warn' ? 0 : 1));
    final done = tracked.length - pending.length;
    Widget row(SettingsHubItemDef i) => InkWell(
          onTap: () => _openChecklistItem(i),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Icon(i.icon, size: 20, color: SboxColors.slate500),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Text(tr(i.label), style: const TextStyle(fontWeight: FontWeight.w700)),
                  if (_statusChip(i) != null) _statusChip(i)!,
                ]),
              ),
              const Icon(Icons.chevron_right_rounded, color: SboxColors.slate400),
            ]),
          ),
        );
    return SboxCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(pending.isEmpty ? Icons.verified_rounded : Icons.checklist_rounded,
              color: pending.isEmpty ? SboxColors.success : SboxColors.brand600),
          const SizedBox(width: 10),
          Expanded(
            child: Text(tr(pending.isEmpty ? 'Các thiết lập chính đã sẵn sàng' : 'Việc cần làm (${pending.length})'),
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(width: 10),
          Text('$done/${tracked.length}', style: const TextStyle(fontWeight: FontWeight.w800, color: SboxColors.slate600)),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: LinearProgressIndicator(
            value: tracked.isEmpty ? 0 : done / tracked.length,
            minHeight: 6,
            backgroundColor: SboxColors.slate100,
            color: SboxColors.success,
          ),
        ),
        for (final i in pending.take(6)) row(i),
        if (tips.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(tr('Gợi ý (không bắt buộc)'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: SboxColors.slate500)),
          for (final i in tips.take(3)) row(i),
        ],
        if (wizard && pending.isNotEmpty) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _requestOpen(37),
              icon: const Icon(Icons.rocket_launch_outlined, size: 18),
              label: Text(tr('Làm theo trình «Bắt đầu bán hàng»')),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _recentRow(List<SettingsHubItemDef> recent) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('Mở gần đây'), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: SboxColors.slate500)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final i in recent)
            ActionChip(
              avatar: Icon(i.icon, size: 17, color: SboxColors.brand600),
              label: Text(tr(i.label)),
              onPressed: () => _requestOpen(i.index),
            ),
        ]),
      ]);

  /// Một nhóm: mục, màn liên quan, rồi dòng gập «Chưa dùng với ngành…».
  Widget _sectionBody(_HubSection s) => LayoutBuilder(builder: (context, box) {
        final open = _unusedOpen.contains(s.group.title);
        final entries = [for (final i in s.items) _itemEntry(i), for (final l in s.links) _linkEntry(l)];
        final unused = [for (final i in s.unused) _itemEntry(i)];
        final cols = box.maxWidth >= 1000 ? 3 : (box.maxWidth >= 620 ? 2 : 1);
        if (cols == 1) {
          return _box([
            for (final e in entries) _row(e),
            if (unused.isNotEmpty) _unusedToggle(s, open),
            if (open) for (final e in unused) _row(e),
          ]);
        }
        final w = (box.maxWidth - (cols - 1) * 12) / cols;
        Widget grid(List<_HubEntry> list) =>
            Wrap(spacing: 12, runSpacing: 12, children: [for (final e in list) SizedBox(width: w, child: _card(e))]);
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (entries.isNotEmpty) grid(entries),
          if (unused.isNotEmpty) _unusedToggle(s, open),
          if (open) grid(unused),
        ]);
      });

  Widget _unusedToggle(_HubSection s, bool open, {bool dense = false}) => InkWell(
        onTap: () => setState(() {
          if (!_unusedOpen.remove(s.group.title)) _unusedOpen.add(s.group.title);
        }),
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: EdgeInsets.fromLTRB(dense ? 18 : 14, dense ? 7 : 11, 12, dense ? 7 : 11),
          child: Row(children: [
            Expanded(
              child: Text(_unusedLabel(s.unused.length),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: dense ? 12 : 13, color: SboxColors.slate500)),
            ),
            Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 20, color: SboxColors.slate400),
          ]),
        ),
      );

  /// Cuối trang: nói rõ mục nào đang bị ẩn để khách không tưởng là không có.
  Widget _hiddenNote(List<SettingsHubItemDef> hidden) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 4, 0, 0),
        child: Row(children: [
          const Icon(Icons.visibility_off_outlined, size: 17, color: SboxColors.slate500),
          const SizedBox(width: 8),
          Expanded(
            child: Text('${tr('Đang ẩn')} ${hidden.length}: ${hidden.map((i) => tr(i.label)).join(', ')}',
                style: const TextStyle(fontSize: 13, color: SboxColors.slate500)),
          ),
          if (_canCustomizeSidebar())
            TextButton(onPressed: _sidebarConfigLoading ? null : _openSidebarConfigDialog, child: Text(tr('Hiện lại'))),
        ]),
      );

  Widget _entryList(List<_HubEntry> entries) => _box([for (final e in entries) _row(e)]);

  /// Các dòng của 1 nhóm nằm chung 1 khung, mỗi mục 1 dòng gọn (kiểu cài đặt điện thoại).
  Widget _box(List<Widget> rows) => Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: Colors.white,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var k = 0; k < rows.length; k++) ...[
              if (k > 0) const Divider(height: 1, indent: 60, color: SboxColors.divider),
              rows[k],
            ],
          ]),
        ),
      );

  Widget _trailing(_HubEntry e) => e.external
      ? const Padding(
          padding: EdgeInsets.only(right: 4),
          child: Icon(Icons.open_in_new_rounded, size: 17, color: SboxColors.slate400),
        )
      : const Icon(Icons.chevron_right_rounded, color: SboxColors.slate400);

  Widget _row(_HubEntry e) {
    final chip = _statusChip(e.item);
    return InkWell(
      onTap: e.onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
        // Tên, một dòng nói bên trong có gì; trạng thái (xanh / vàng / đỏ) xuống hàng dưới — không cắt tên mục.
        child: Row(children: [
          SboxIconTile(e.icon, size: 36, iconSize: 20, radius: 10),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(e.label),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5, color: SboxColors.slate900)),
              if (e.desc.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Text(e.desc,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
                ),
              if (chip != null) ...[const SizedBox(height: 5), chip],
            ]),
          ),
          const SizedBox(width: 4),
          _trailing(e),
        ]),
      ),
    );
  }

  Widget _card(_HubEntry e) {
    final chip = _statusChip(e.item);
    return SboxCard(
      onTap: e.onTap,
      padding: const EdgeInsets.all(14),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SboxIconTile(e.icon, size: 40, iconSize: 21, radius: 12),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr(e.label), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5, color: SboxColors.slate900)),
            if (e.desc.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(e.desc,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, height: 1.35, color: SboxColors.slate500)),
              ),
            if (chip != null) ...[const SizedBox(height: 8), chip],
          ]),
        ),
        if (e.external) _trailing(e),
      ]),
    );
  }
}

/// Lọc mục Thiết lập theo quyền / gói — dùng chung cho hub và ô «Tìm chức năng».
List<SettingsHubItemDef> _settingsVisibleItems(BuildContext context, List<SettingsHubItemDef> items) {
  final authUser = Provider.of<AuthProvider>(context, listen: false).user;
  final role = (authUser?.role ?? '').toLowerCase();
  if (role == 'superadmin') return items;
  final bypassPackage = StoreRoleHelper.bypassesPackageFilter(authUser?.role);
  final permProvider = Provider.of<PermissionProvider>(context, listen: false);
  final allowedModules = authUser?.allowedModules;
  bool inPackage(String? code) => PermissionNavigation.isAllowedByPackageOrRole(
        code,
        allowedModules: allowedModules,
        perm: permProvider,
        bypassPackageFilter: bypassPackage,
      );
  bool allowed(String? code) => inPackage(code) && (code == null || permProvider.canViewExact(code));
  return items.where((item) {
    // Mục có mã thay thế (Máy in = thiết bị hoặc cloud): đủ một mã là thấy; từng tab tự lọc quyền.
    if (item.altModuleCodes.isNotEmpty) {
      return [item.moduleCode, ...item.altModuleCodes].any(allowed);
    }
    if (!inPackage(item.moduleCode)) return false;
    if (item.packageModule != null && !inPackage(item.packageModule)) return false;
    // Tick đúng chức năng trên Phân quyền — không suy từ PosSell.
    if (item.moduleCode != null && !permProvider.canViewExact(item.moduleCode!)) return false;
    if (item.requiresEdit && !permProvider.canEdit(item.moduleCode)) return false;
    return true;
  }).toList();
}

class _SettingsAccessDeniedScreen extends StatelessWidget {
  const _SettingsAccessDeniedScreen({required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.lock_outline_rounded, size: 56, color: SboxColors.slate400),
          const SizedBox(height: 12),
          Text(tr(title), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: SboxColors.slate900)),
          const SizedBox(height: 8),
          Text(tr(message), textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: SboxColors.slate500)),
        ]),
      ),
    );
  }
}
