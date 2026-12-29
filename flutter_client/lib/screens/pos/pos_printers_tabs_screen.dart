import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../utils/settings_hub_pending.dart';
import '../../widgets/sbox/sbox_ui.dart';
import 'pos_local_printers_screen.dart';
import 'pos_print_queue_screen.dart';
import 'pos_printer_settings_hub_screen.dart';
import 'pos_store_printers_screen.dart';

/// Đánh dấu nội dung đang nằm trong các tab Máy in — trang con khỏi vẽ lại nút sang tab bên cạnh.
class PosPrinterTabsScope extends InheritedWidget {
  const PosPrinterTabsScope({super.key, required super.child});

  static bool inTabs(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PosPrinterTabsScope>() != null;

  @override
  bool updateShouldNotify(PosPrinterTabsScope oldWidget) => false;
}

enum _PrinterTab { device, cloud, options, queue }

/// Thiết lập SBOX › Máy in: danh sách máy in nối với máy này (Bluetooth / LAN / USB), máy in cloud dùng chung
/// cả cửa hàng (Print Agent), tùy chọn in và hàng đợi. Mỗi tab theo quyền riêng của nó.
class PosPrintersTabsScreen extends StatefulWidget {
  const PosPrintersTabsScreen({super.key, this.cloudFirst = false, this.debugTabs});

  /// Mở sẵn tab «Máy in cloud» (lối tắt cũ «Máy in cloud»).
  final bool cloudFirst;

  /// Test: bỏ qua quyền, chọn tab hiển thị (device, cloud).
  @visibleForTesting
  final ({bool device, bool cloud})? debugTabs;

  /// Mã dòng thiết lập nằm ở tab «Tùy chọn in» (ô tìm kiếm mở tới — xem `SettingsHubFeatures`).
  static const optionAnchors = {
    'printOnPay', 'printMerge', 'printVietQr', 'printCopies', 'printInvoiceTemplate', 'cupLabel', 'kitchenSlip', 'stockSlip',
  };

  @override
  State<PosPrintersTabsScreen> createState() => _PosPrintersTabsScreenState();
}

class _PosPrintersTabsScreenState extends State<PosPrintersTabsScreen> with TickerProviderStateMixin {
  /// Mã mở tới cả một tab (không có dòng riêng để tô nổi).
  static const _tabAnchors = {
    'localPrinters': _PrinterTab.device,
    'cloudPrinters': _PrinterTab.cloud,
    'printQueue': _PrinterTab.queue,
  };

  List<_PrinterTab> _shown = const [];
  TabController? _tabs;

  @override
  void initState() {
    super.initState();
    SettingsHubPending.anchor.addListener(_onAnchor);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final perm = Provider.of<PermissionProvider>(context);
    final all = (Provider.of<AuthProvider>(context).user?.role ?? '').toLowerCase() == 'superadmin';
    final device = widget.debugTabs?.device ?? (all || perm.canViewExact('PosPrinters'));
    final cloud = widget.debugTabs?.cloud ?? (all || perm.canViewExact('PosStorePrinters'));
    final next = [
      // Trình duyệt không nối thẳng được máy in: web chỉ in qua máy in cloud.
      if (device && !kIsWeb) _PrinterTab.device,
      if (cloud) _PrinterTab.cloud,
      if (device) _PrinterTab.options,
      // Lệnh in của mọi máy trong cửa hàng: chờ / treo / lỗi → In lại, chuyển máy in, hủy.
      if (device || cloud) _PrinterTab.queue,
    ];
    if (listEquals(next, _shown)) return;
    final current = _tabs == null ? (widget.cloudFirst ? _PrinterTab.cloud : null) : _shown[_tabs!.index];
    _tabs?.dispose();
    _shown = next;
    final at = current == null ? -1 : next.indexOf(current);
    _tabs = next.length < 2 ? null : TabController(length: next.length, vsync: this, initialIndex: at < 0 ? 0 : at);
    _onAnchor();
  }

  @override
  void dispose() {
    SettingsHubPending.anchor.removeListener(_onAnchor);
    _tabs?.dispose();
    super.dispose();
  }

  /// Ô tìm kiếm mở tới một dòng ở tab khác: sang tab đó (dòng tự tô nổi khi tab dựng xong).
  void _onAnchor() {
    final a = SettingsHubPending.anchor.value;
    if (a == null) return;
    final tab = _tabAnchors[a] ?? (PosPrintersTabsScreen.optionAnchors.contains(a) ? _PrinterTab.options : null);
    if (tab == null) return;
    final at = _shown.indexOf(tab);
    if (at >= 0) _tabs?.index = at;
    if (_tabAnchors.containsKey(a)) SettingsHubPending.anchor.value = null;
  }

  static (String, IconData, Widget) _def(_PrinterTab t) => switch (t) {
        _PrinterTab.device => ('Trên máy này', Icons.print_outlined, const PosLocalPrintersScreen(embedded: true)),
        _PrinterTab.cloud => ('Máy in cloud', Icons.cloud_outlined, const PosStorePrintersScreen(embeddedInSettings: true)),
        _PrinterTab.options => ('Tùy chọn in', Icons.tune_rounded, const PosPrinterSettingsHubScreen()),
        _PrinterTab.queue => ('Hàng đợi in', Icons.queue_outlined, const PosPrintQueueScreen(embedded: true)),
      };

  @override
  Widget build(BuildContext context) {
    if (_shown.isEmpty) {
      return const SboxEmptyState(
        icon: Icons.lock_outline_rounded,
        title: 'Không có quyền',
        message: 'Tài khoản chưa được cấp quyền máy in thiết bị hoặc máy in cloud.',
      );
    }
    final defs = [for (final t in _shown) _def(t)];
    if (_tabs == null) return defs.first.$3;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Material(
        color: SboxColors.surface,
        child: TabBar(
          controller: _tabs,
          labelColor: SboxColors.brand700,
          unselectedLabelColor: SboxColors.slate500,
          indicatorColor: SboxColors.brand600,
          labelPadding: const EdgeInsets.symmetric(horizontal: 6),
          tabs: [
            for (final d in defs)
              Tab(
                icon: Icon(d.$2, size: 20),
                iconMargin: const EdgeInsets.only(bottom: 2),
                // Điện thoại: «Trên máy này» bị cắt «Trên máy nà…» → thu nhỏ chữ cho vừa.
                child: FittedBox(fit: BoxFit.scaleDown, child: Text(tr(d.$1), maxLines: 1)),
              ),
          ],
        ),
      ),
      const Divider(height: 1, color: SboxColors.border),
      Expanded(
        child: PosPrinterTabsScope(
          child: TabBarView(controller: _tabs, children: [for (final d in defs) d.$3]),
        ),
      ),
    ]);
  }
}
