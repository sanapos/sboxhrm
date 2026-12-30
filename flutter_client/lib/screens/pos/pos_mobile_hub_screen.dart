import 'dart:async';

import 'package:flutter/material.dart';
import '../../theme/sbox_tokens.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/mobile_bottom_nav_config.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/mobile_bottom_nav_prefs.dart';
import '../../utils/mobile_bottom_nav_catalog.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/permission_navigation.dart';
import '../../widgets/mobile_bottom_nav_config_sheet.dart';
import '../../widgets/page_top_actions.dart';
import '../../widgets/pos/pos_hub_nav_rail.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/pos/pos_theme.dart';
import '../pos_products_screen.dart';
import '../pos_sale_order_list_screen.dart';
import 'pos_qr_online_orders_screen.dart';
import '../pos_sell_screen.dart';
import '../../utils/screen_refresh_notifier.dart';
import 'pos_more_screen.dart';
import 'pos_overview_screen.dart';
import '../../l10n/app_tr.dart';

/// Shell POS mobile 5-tab kiểu KiotViet — 5 ô cố định, tùy chỉnh được.
class PosMobileHubScreen extends StatefulWidget {
  const PosMobileHubScreen({
    super.key,
    this.initialTab = 2,
    this.restoreLastTab = true,
    this.bottomBarBuilder,
    this.screenFor,
  });

  final int initialTab;
  /// App POS độc lập: nhớ tab lần trước. HRM trang chủ: false — tôn trọng module đã chọn.
  final bool restoreLastTab;

  /// Mở từ khung chính (HRM + POS): dùng đúng thanh dưới của app thay cho bộ ô POS riêng.
  /// Nhận mã module đang hiện và hàm đổi tab hub.
  final Widget Function(
    BuildContext context,
    String currentModuleCode,
    ValueChanged<int> switchTab,
  )? bottomBarBuilder;

  /// Khung chính đưa màn «Hàng hóa», «Hóa đơn» của nó (kèm khóa) vào ô: xoay ngang thành khung máy tính bảng thì màn đi
  /// theo, còn nguyên bộ lọc và hộp thoại đang hỏi. Trả null thì hub tự dựng.
  final Widget? Function(String moduleCode)? screenFor;

  @override
  State<PosMobileHubScreen> createState() => PosMobileHubScreenState();
}

class PosMobileHubScreenState extends State<PosMobileHubScreen> {
  late int _tab = widget.initialTab.clamp(0, 4);

  /// Chỉ dựng tab đã mở — tránh IndexedStack dựng 5 màn cùng lúc (crash → màn xám trên máy yếu).
  late final Set<int> _activatedTabs = {widget.initialTab.clamp(0, 4)};

  /// Máy ngang có thanh bên ở mọi ô trừ Bán hàng: thanh bên hiện / ẩn là các ô đổi chỗ trong cây. Không có khóa thì mọi màn
  /// dựng lại, bàn đang mở bị đóng.
  final GlobalKey _tabsKey = GlobalKey(debugLabel: 'pos_hub_tabs');

  @override
  void initState() {
    super.initState();
    NavigationNotifier.posHubTab.addListener(_onExternalTab);
    NavigationNotifier.pendingOpenQrOnlineOrders
        .addListener(_onPendingQrOnlineNav);
    MobileBottomNavPrefs.revision.addListener(_onNavPrefsChanged);
    NavigationNotifier.reportScreen(
      _labelForTab(_tab),
      moduleCode: _moduleForTab(_tab),
    );
    if (widget.restoreLastTab) unawaited(_restoreLastTab());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (NavigationNotifier.pendingOpenQrOnlineOrders.value) {
        _onPendingQrOnlineNav();
      }
    });
  }

  Future<void> _restoreLastTab() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final t = prefs.getInt('pos_hub_last_tab');
      if (!mounted || t == null) return;
      final next = t.clamp(0, 4);
      if (next == _tab) return;
      setState(() {
        _activatedTabs.add(next);
        _tab = next;
      });
      NavigationNotifier.reportScreen(
        _labelForTab(next),
        moduleCode: _moduleForTab(next),
      );
    } catch (_) {}
  }

  @override
  void didUpdateWidget(PosMobileHubScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Stable hub key: sync tab when MainLayout navigates between POS modules.
    if (oldWidget.initialTab != widget.initialTab) {
      final t = widget.initialTab.clamp(0, 4);
      if (_tab != t) {
        setState(() {
          _activatedTabs.add(t);
          _tab = t;
        });
        NavigationNotifier.reportScreen(
          _labelForTab(t),
          moduleCode: _moduleForTab(t),
        );
      }
    }
  }

  @override
  void dispose() {
    MobileBottomNavPrefs.revision.removeListener(_onNavPrefsChanged);
    NavigationNotifier.posHubTab.removeListener(_onExternalTab);
    NavigationNotifier.pendingOpenQrOnlineOrders
        .removeListener(_onPendingQrOnlineNav);
    super.dispose();
  }

  void _onPendingQrOnlineNav() {
    if (!NavigationNotifier.pendingOpenQrOnlineOrders.value || !mounted) {
      return;
    }
    final highlight = NavigationNotifier.takeHighlight('PosQrOrder');
    setState(() {
      _activatedTabs.add(2);
      _tab = 2;
    });
    NavigationNotifier.reportScreen(
      _labelForTab(2),
      moduleCode: _moduleForTab(2),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!NavigationNotifier.pendingOpenQrOnlineOrders.value) return;
      NavigationNotifier.pendingOpenQrOnlineOrders.value = false;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PosHubScope(
            embeddedInHub: false,
            pushedSubPage: true,
            child: PosQrOnlineOrdersScreen(highlightOrderId: highlight),
          ),
        ),
      );
    });
  }

  void _onNavPrefsChanged() {
    if (mounted) setState(() {});
  }

  void _onExternalTab() {
    final t = NavigationNotifier.posHubTab.value;
    if (t == null || !mounted) return;
    NavigationNotifier.posHubTab.value = null;
    final next = t.clamp(0, 4);
    setState(() {
      _activatedTabs.add(next);
      _tab = next;
    });
  }

  String _moduleForTab(int tab) => switch (tab) {
        0 => 'PosSalesReport',
        1 => 'PosProducts',
        2 => 'PosSell',
        3 => 'PosSaleOrders',
        _ => 'PosHub',
      };

  String _labelForTab(int tab) {
    final layout = _resolvedPosLayout();
    for (var i = 0; i < layout.slots.length; i++) {
      if (MobileBottomNavCatalog.posTabIndexFor(layout.slots[i]) == tab) {
        return MobileBottomNavCatalog.mapFor(MobileBottomNavCatalog.posItems)[
                layout.slots[i]]
            ?.label ??
            PosHubModules.tabLabels[tab];
      }
    }
    return PosHubModules.tabLabels[tab];
  }

  Set<String> _allowedPosSlotIds(PermissionProvider perm) {
    final authUser = Provider.of<AuthProvider>(context, listen: false).user;
    final allowedModules = authUser?.allowedModules;
    final role = authUser?.role;
    final ids = <String>{MobileBottomNavCatalog.posMoreId};
    for (final d in MobileBottomNavCatalog.posItems) {
      if (d.moduleCode == null) continue;
      if (PermissionNavigation.canAccessModule(
        d.moduleCode!,
        allowedModules: allowedModules,
        perm: perm,
        role: role,
      )) {
        ids.add(d.id);
      }
    }
    return ids;
  }

  MobileBottomNavLayout _resolvedPosLayout() {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    return MobileBottomNavPrefs.posLayout.normalized(
      defaultSlots: MobileBottomNavLayout.defaultPosSlots,
      allowedIds: _allowedPosSlotIds(perm),
      fallbackOrder: const ['PosSell', 'PosSaleOrders', 'PosProducts', 'PosSalesReport'],
    );
  }

  bool _canUsePosSlot(String slotId, PermissionProvider perm) {
    if (slotId == MobileBottomNavCatalog.emptyId) return false;
    if (slotId == MobileBottomNavCatalog.posMoreId) return true;
    if (slotId == 'PosSalesReport') {
      final authUser = Provider.of<AuthProvider>(context, listen: false).user;
      return PermissionNavigation.canAccessModule(
        'PosSalesReport',
        allowedModules: authUser?.allowedModules,
        perm: perm,
        role: authUser?.role,
      );
    }
    final def = MobileBottomNavCatalog.mapFor(MobileBottomNavCatalog.posItems)[slotId];
    if (def?.moduleCode == null) return false;
    return PermissionNavigation.canNavigate(perm, def!.moduleCode!);
  }

  void _switchTab(int index) {
    if (_tab == index) {
      // Bấm lại tab Hoá đơn → đồng bộ danh sách.
      if (index == 3) ScreenRefreshNotifier.refreshPosSaleOrders();
      if (index == 2) ScreenRefreshNotifier.refreshPosAfterStockChange();
      return;
    }
    setState(() {
      _activatedTabs.add(index);
      _tab = index;
    });
    unawaited(SharedPreferences.getInstance().then((p) {
      p.setInt('pos_hub_last_tab', index);
    }));
    NavigationNotifier.reportScreen(
      _labelForTab(index),
      moduleCode: _moduleForTab(index),
    );
    if (index == 3) ScreenRefreshNotifier.refreshPosSaleOrders();
    if (index == 2) ScreenRefreshNotifier.refreshPosAfterStockChange();
  }

  Widget _lazyTab(int index, Widget child) {
    if (!_activatedTabs.contains(index)) {
      return const SizedBox.shrink();
    }
    // Tab ẩn (IndexedStack vẫn giữ sống): tắt ticker — hoạt ảnh và các vòng hỏi định kỳ (Bán hàng) nghỉ.
    return TickerMode(enabled: index == _tab, child: child);
  }

  void _onSlotTap(int slotIndex, String slotId, PermissionProvider perm) {
    if (!_canUsePosSlot(slotId, perm)) return;
    if (slotId == MobileBottomNavCatalog.posMoreId) {
      _switchTab(4);
      return;
    }
    _switchTab(MobileBottomNavCatalog.posTabIndexFor(slotId));
  }

  Widget _buildBottomNavBar(
    PermissionProvider perm,
    MobileBottomNavLayout layout,
  ) {
    return Material(
      elevation: SboxColors.pageChrome ? 0 : 8,
      color: SboxColors.pageChrome ? SboxColors.chrome : Colors.white,
      child: SafeArea(
        top: false,
        child: GestureDetector(
          onLongPress: () =>
              MobileBottomNavConfigSheet.show(context, initialPage: 1),
          child: SizedBox(
            height: PosTheme.mobileBottomNavHeight + 4,
            child: Row(
              children: List.generate(MobileBottomNavLayout.slotCount, (i) {
                final slotId = layout.slots[i];
                final def = MobileBottomNavCatalog
                    .mapFor(MobileBottomNavCatalog.posItems)[slotId];
                final enabled = _canUsePosSlot(slotId, perm);
                final tabForSlot =
                    MobileBottomNavCatalog.posTabIndexFor(slotId);
                final active = _tab == tabForSlot && enabled;

                // Không có quyền / ô trống: không chiếm chỗ — các ô còn lại dàn đều.
                if (!enabled || def == null) return const SizedBox.shrink();

                return Expanded(
                  child: InkWell(
                    onTap: () => _onSlotTap(i, slotId, perm),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          active ? def.activeIcon : def.icon,
                          size: 22,
                          color: active
                              ? PosTheme.kiotBlue
                              : PosTheme.textSecondary,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          tr(def.label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight:
                                active ? FontWeight.w600 : FontWeight.w500,
                            color: active
                                ? PosTheme.kiotBlue
                                : PosTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final layout = _resolvedPosLayout();
    // Landscape: ẩn rail khi đang Bán hàng (fullscreen thu ngân).
    final sellFullscreen = _tab == 2;
    final useVerticalRail =
        PosHubNavRail.shouldShow(context) && !sellFullscreen;
    final stack = PosHubScope(
      key: _tabsKey,
      embeddedInHub: true,
      child: IndexedStack(
        index: _tab,
        children: [
          _lazyTab(0, const PosOverviewScreen(key: ValueKey('pos_overview'))),
          _lazyTab(1, widget.screenFor?.call('PosProducts') ?? const PosProductsScreen(key: ValueKey('pos_products'))),
          _lazyTab(2, const PosSellScreen(key: ValueKey('pos_sell'))),
          _lazyTab(3, widget.screenFor?.call('PosSaleOrders') ?? const PosSaleOrderListScreen(key: ValueKey('pos_orders'))),
          _lazyTab(4, const PosMoreScreen(key: ValueKey('pos_more'))),
        ],
      ),
    );

    return Scaffold(
      backgroundColor: PosTheme.background,
      // Nút nổi chung góc dưới phải: thao tác các tab (Xuất Excel, Thêm…) đăng ký qua RegisterPageTopActions.
      floatingActionButton: sellFullscreen ? null : const PageTopActionsFab(),
      body: SafeArea(
        // padAwaySystemBars đã chừa status bar — SafeArea top chồng tạo khe xám.
        top: false,
        // Fullscreen bán hàng / rail ẩn tab đáy — không để nút Thanh toán
        // chui xuống thanh điều hướng Android (edge-to-edge).
        bottom: sellFullscreen || useVerticalRail,
        child: useVerticalRail
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  PosHubNavRail(
                    slots: PosHubNavRail.fromLayout(
                      layout: layout,
                      currentTab: _tab,
                      canUse: (id) => _canUsePosSlot(id, perm),
                      onSlotTap: (i, id) => _onSlotTap(i, id, perm),
                    ),
                    onCustomize: () => MobileBottomNavConfigSheet.show(
                      context,
                      initialPage: 1,
                    ),
                  ),
                  Expanded(child: stack),
                ],
              )
            : stack,
      ),
      bottomNavigationBar: useVerticalRail || sellFullscreen
          ? null
          : widget.bottomBarBuilder != null
              ? widget.bottomBarBuilder!(context, _moduleForTab(_tab), _switchTab)
              : SafeArea(top: false, child: _buildBottomNavBar(perm, layout)),
    );
  }

  void switchToTab(int index) => _switchTab(index.clamp(0, 4));
}
