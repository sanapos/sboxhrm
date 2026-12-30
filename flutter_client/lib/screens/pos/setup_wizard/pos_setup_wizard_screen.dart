import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../config/sbox_app_variant.dart';
import '../../../l10n/app_tr.dart';
import '../../../models/pos_sell_industry.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/permission_provider.dart';
import '../../../services/api_service.dart';
import '../../../utils/file_saver.dart' as file_saver;
import '../../../utils/navigation_notifier.dart';
import '../../../utils/permission_navigation.dart';
import '../../../utils/permission_role_options.dart';
import '../../../utils/pos_printer_auto_detect.dart';
import '../../../utils/pos_resource_words.dart';
import '../../../utils/pos_sell_settings_helper.dart';
import '../../../utils/screen_refresh_notifier.dart';
import '../../../utils/settings_hub_catalog.dart';
import '../../../utils/store_role_helper.dart';
import '../../../widgets/hrm_page_chrome.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/page_max_width.dart';
import '../../../widgets/pos/pos_product_excel_import.dart';
import '../../../widgets/pos/pos_ai_menu_import.dart';
import '../../../widgets/pos/pos_hub_scope.dart';
import '../../../widgets/pos/pos_sample_catalog_picker.dart';
import '../../../widgets/pos/pos_theme.dart';
import '../../../widgets/sbox/sbox_ui.dart';
import '../../../widgets/settings/settings_page.dart';
import '../../account_management_screen.dart';
import '../../accounts_v2/ac_common.dart';
import '../../accounts_v2/ac_editor.dart';
import '../../pos_products_screen.dart';
import '../../settings_hub_screen.dart';
import '../pos_payment_gateway_settings_screen.dart';
import '../pos_printers_tabs_screen.dart';
import '../pos_resource_floor_screen.dart';
import 'pos_setup_printers.dart';
import 'pos_setup_quick_tables.dart';
import 'pos_setup_wizard_state.dart';

/// Trình «Bắt đầu bán hàng» cho cửa hàng mới: ngành → món → bàn → máy in → nhận tiền → nhân viên → bán thử.
/// Bước nào cũng «Để sau» được và tự đánh dấu xong khi đã có dữ liệu. Tự mở một lần khi cửa hàng còn thiếu
/// dữ liệu bán ([maybeAutoOpen]); đóng rồi thì không tự mở lại — mở lại ở Thiết lập SBOX › Bắt đầu bán hàng.
class PosSetupWizardScreen extends StatefulWidget {
  const PosSetupWizardScreen({super.key, this.embedded = false});

  /// Nằm trong Thiết lập SBOX (đã có thanh tiêu đề) — không vẽ AppBar / nút đóng.
  final bool embedded;

  /// Đã xét tự mở trong phiên này (theo cửa hàng) — không hỏi máy chủ lại mỗi lần dựng khung.
  static final Set<String> _autoChecked = {};

  static String? _storeKey(BuildContext context) {
    final s = Provider.of<AuthProvider>(context, listen: false).user?.storeId;
    return s == null || s.isEmpty ? null : s;
  }

  /// Chủ / quản lý có quyền sửa Thiết lập SBOX, gói có bán hàng. Không dùng trên app KDS / BOSS / Nhân Viên.
  static bool canUse(BuildContext context) {
    if (SboxAppVariant.companionApp) return false;
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final role = (auth.user?.role ?? '').toLowerCase();
    if (role == 'superadmin' || role == 'agent') return false;
    if (!perm.isLoaded || !perm.canEdit('SettingsHub')) return false;
    return PermissionNavigation.isAllowedByPackageOrRole(
      'PosSell',
      allowedModules: auth.user?.allowedModules,
      perm: perm,
      bypassPackageFilter: StoreRoleHelper.bypassesPackageFilter(auth.user?.role),
    );
  }

  static Future<void> open(BuildContext context) => Navigator.of(context).push(
        MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => const PosSetupWizardScreen()),
      );

  /// Gọi sau khi tải quyền ở khung chính. Mở khi máy chủ báo còn thiếu dữ liệu bán và người dùng chưa đóng
  /// trình này trên máy; đóng (kể cả «Để sau») là ghi nhớ, không tự mở lại.
  static Future<void> maybeAutoOpen(BuildContext context) async {
    if (!canUse(context)) return;
    final store = _storeKey(context);
    if (store == null || !_autoChecked.add(store)) return;
    final prefs = await PosSetupWizardPrefs.load(store);
    if (prefs.dismissed) return;
    final r = await ApiService().getSettingsSetupStatus();
    if (r['isSuccess'] != true || r['data'] is! Map) return;
    final status = PosSetupStatus.fromJson(Map<String, dynamic>.from(r['data'] as Map));
    final posProduct = SboxAppVariant.posUsesMainLayout || SboxAppVariant.posWebHost;
    if (!PosSetupRules.shouldAutoOpen(status: status, prefs: prefs, posProduct: posProduct)) return;
    // Để màn bán hàng vào xong rồi mới mở chồng lên.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!context.mounted || _storeKey(context) != store) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => const PosSetupWizardScreen()),
    );
    final after = await PosSetupWizardPrefs.load(store);
    after.dismissed = true;
    await after.save(store);
  }

  @override
  State<PosSetupWizardScreen> createState() => _PosSetupWizardScreenState();
}

class _PosSetupWizardScreenState extends State<PosSetupWizardScreen> {
  final _api = ApiService();
  late final PosSellSettingsHelper _sellHelper = PosSellSettingsHelper(_api);

  PosSetupStatus? _status;
  PosSetupPrinterSummary _printers = const PosSetupPrinterSummary();
  PosSetupWizardPrefs _prefs = PosSetupWizardPrefs();
  PosStoreSellSettingsDto? _sell;
  PosSetupStep? _current;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  final _productName = TextEditingController();
  final _productPrice = TextEditingController();
  final _areaName = TextEditingController();
  final _tableName = TextEditingController();
  int _tableCount = 10;

  String get _storeKey => PosSetupWizardScreen._storeKey(context) ?? 'store';
  bool get _isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  PermissionProvider get _perm => Provider.of<PermissionProvider>(context, listen: false);

  @override
  void initState() {
    super.initState();
    _load(pickCurrent: true);
  }

  @override
  void dispose() {
    _productName.dispose();
    _productPrice.dispose();
    _areaName.dispose();
    _tableName.dispose();
    super.dispose();
  }

  // ─── Dữ liệu ───────────────────────────────────────────────────

  Future<void> _load({bool pickCurrent = false}) async {
    final prefs = await PosSetupWizardPrefs.load(_storeKey);
    final r = await _api.getSettingsSetupStatus();
    final printers = await loadPosSetupPrinterSummary();
    final sell = await _sellHelper.load();
    if (!mounted) return;
    if (r['isSuccess'] != true || r['data'] is! Map) {
      setState(() {
        _loading = false;
        _error = r['message']?.toString() ?? 'Không tải được tình trạng cửa hàng';
      });
      return;
    }
    final status = PosSetupStatus.fromJson(Map<String, dynamic>.from(r['data'] as Map));
    setState(() {
      _prefs = prefs;
      _status = status;
      _printers = printers;
      _sell = sell.settings ?? _sell;
      _loading = false;
      _error = null;
      if (_areaName.text.isEmpty) {
        _areaName.text = status.profile == PosSellProfile.restaurant ? 'Tầng 1' : 'Khu A';
        _tableCount = status.profile == PosSellProfile.salon ? 4 : 10;
      }
      final steps = PosSetupRules.visibleSteps(status);
      if (pickCurrent || _current == null || !steps.contains(_current)) {
        _current = PosSetupRules.firstOpen(steps, _isDone, prefs) ?? (pickCurrent ? null : _current);
      }
    });
  }

  bool _isDone(PosSetupStep step) {
    final s = _status;
    if (s == null) return false;
    return PosSetupRules.isDone(step, s, _printers, _prefs, web: kIsWeb);
  }

  Future<void> _savePrefs() => _prefs.save(_storeKey);

  /// Sang bước chưa xong kế tiếp (sau bước vừa làm), hết thì về bước đầu chưa xong.
  void _advanceFrom(PosSetupStep step) {
    final s = _status;
    if (s == null) return;
    final steps = PosSetupRules.visibleSteps(s);
    final idx = steps.indexOf(step);
    PosSetupStep? next;
    for (final st in [...steps.skip(idx + 1), ...steps.take(idx + 1)]) {
      if (!_isDone(st) && !_prefs.skipped.contains(st.id)) {
        next = st;
        break;
      }
    }
    setState(() => _current = next);
  }

  Future<void> _markDone(PosSetupStep step) async {
    _prefs.done.add(step.id);
    _prefs.skipped.remove(step.id);
    await _savePrefs();
    if (mounted) _advanceFrom(step);
  }

  Future<void> _skip(PosSetupStep step) async {
    _prefs.skipped.add(step.id);
    await _savePrefs();
    if (mounted) _advanceFrom(step);
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pushPage(String title, Widget child, {bool ownScaffold = false}) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ownScaffold
          ? child
          : Scaffold(
              backgroundColor: PosTheme.background,
              appBar: AppBar(title: Text(tr(title))),
              // Trang đã có thanh tiêu đề: màn con không vẽ thêm thanh «← tiêu đề».
              body: HrmShellChrome(visible: true, child: child),
            ),
    ));
    if (mounted) await _load();
  }

  /// Món thêm từ đây: lưới bán và màn Hàng hóa nằm dưới trình này phải tải lại, nếu không vào bán vẫn thấy trống.
  void _productsChanged() {
    ScreenRefreshNotifier.refreshPosProducts();
    ScreenRefreshNotifier.refreshPosSellProductGrid();
  }

  void _close() => Navigator.of(context).maybePop();

  void _goSell() {
    unawaited(_markDone(PosSetupStep.trySale));
    if (!widget.embedded) Navigator.of(context).maybePop();
    NavigationNotifier.posHubTab.value = 2;
    NavigationNotifier.goToModule('PosSell');
  }

  // ─── Giao diện ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? SboxEmptyState(
                icon: Icons.cloud_off_rounded,
                title: 'Không tải được',
                message: _error,
                action: SboxButton.secondary(
                    label: 'Thử lại', icon: Icons.refresh_rounded, onPressed: () => _load(pickCurrent: true)),
              )
            : _content();
    if (widget.embedded) return ColoredBox(color: PosTheme.background, child: body);
    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr('Bắt đầu bán hàng')),
        leading: IconButton(icon: const Icon(Icons.close_rounded), tooltip: tr('Đóng'), onPressed: _close),
        actions: [
          TextButton(onPressed: _close, child: Text(tr('Để sau'))),
          const SizedBox(width: 8),
        ],
      ),
      body: body,
    );
  }

  Widget _content() {
    final s = _status!;
    final steps = PosSetupRules.visibleSteps(s);
    final done = steps.where(_isDone).length;
    final allHandled = steps.every((st) => _isDone(st) || _prefs.skipped.contains(st.id));
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
      children: [
        Center(
          child: PageMaxWidth(
            normal: 780,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _header(done, steps.length),
              const SizedBox(height: 12),
              if (allHandled && _current == null) ...[_finishedCard(done == steps.length), const SizedBox(height: 12)],
              for (var i = 0; i < steps.length; i++) _stepCard(i + 1, steps[i]),
            ]),
          ),
        ),
      ],
    );
  }

  Widget _header(int done, int total) => SboxCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Icon(Icons.rocket_launch_outlined, color: SboxColors.brand600),
            const SizedBox(width: 10),
            Expanded(
              child: Text(tr('Vài bước để bán được đơn đầu tiên'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 10),
            Text('$done/$total', style: const TextStyle(fontWeight: FontWeight.w800, color: SboxColors.slate600)),
          ]),
          const SizedBox(height: 6),
          Text(
            tr('Bước nào cũng có thể «Để sau». Bước đã có dữ liệu tự đánh dấu xong. Mở lại bất cứ lúc nào ở Thiết lập SBOX › Bắt đầu bán hàng.'),
            style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600, height: 1.35),
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: total == 0 ? 0 : done / total,
              minHeight: 6,
              backgroundColor: SboxColors.slate100,
              color: SboxColors.success,
            ),
          ),
        ]),
      );

  Widget _finishedCard(bool allDone) => SboxCard(
        child: Row(children: [
          Icon(allDone ? Icons.verified_rounded : Icons.flag_outlined,
              color: allDone ? SboxColors.success : SboxColors.brand600, size: 28),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              tr(allDone
                  ? 'Cửa hàng đã sẵn sàng bán hàng.'
                  : 'Đã đi hết các bước. Bước để sau vẫn xem lại được bên dưới.'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 8),
          SboxButton(label: 'Mở màn bán hàng', icon: Icons.point_of_sale_rounded, onPressed: _goSell),
        ]),
      );

  Widget _stepCard(int n, PosSetupStep step) {
    final done = _isDone(step);
    final skipped = !done && _prefs.skipped.contains(step.id);
    final open = _current == step;
    final chip = done
        ? const SboxStatusChip(label: 'Xong', tone: SboxTone.success, icon: Icons.check_rounded)
        : skipped
            ? const SboxStatusChip(label: 'Để sau', tone: SboxTone.neutral)
            : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: open ? SboxColors.brand600 : SboxColors.slate200, width: open ? 1.5 : 1),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            InkWell(
              onTap: () => setState(() => _current = open ? null : step),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                child: Row(children: [
                  CircleAvatar(
                    radius: 14,
                    backgroundColor: done ? SboxColors.success : (open ? SboxColors.brand600 : SboxColors.slate200),
                    child: done
                        ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
                        : Text('$n',
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: open ? Colors.white : SboxColors.slate700)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(tr(_stepTitle(step)), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      Text(tr(_stepSummary(step)),
                          style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                    ]),
                  ),
                  if (chip != null) ...[const SizedBox(width: 8), chip],
                  Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: SboxColors.slate400),
                ]),
              ),
            ),
            if (open) ...[
              const Divider(height: 1, color: SboxColors.divider),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  _stepBody(step),
                  const SizedBox(height: 12),
                  _footer(step),
                ]),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  String _noun() {
    final n = _status?.profile.resourceNoun ?? '';
    return n.isEmpty ? 'bàn' : n;
  }

  String _stepTitle(PosSetupStep step) => switch (step) {
        PosSetupStep.tables => '${_noun()[0].toUpperCase()}${_noun().substring(1)}',
        PosSetupStep.products => _status?.profile == PosSellProfile.restaurant ? 'Thực đơn' : 'Món / hàng hóa',
        _ => step.title,
      };

  String _stepSummary(PosSetupStep step) {
    final s = _status!;
    return switch (step) {
      PosSetupStep.industry => s.profile.label,
      PosSetupStep.products => s.products == 0 ? 'Chưa có món / hàng nào' : '${s.products} món / hàng đang bán',
      PosSetupStep.tables => posResourceText(s.resources == 0 ? 'Chưa có bàn nào' : '${s.resources} bàn', _noun()),
      PosSetupStep.printers => _printers.local + _printers.shared == 0
          ? (kIsWeb && _printers.anyInStore > 0 ? 'Máy in ở thiết bị khác' : 'Chưa có máy in')
          : '${_printers.local + _printers.shared} máy in${_printers.hasInvoice ? ' · có máy in Hóa đơn' : ''}'
              '${s.profile.usesKitchenNotify && _printers.hasKitchen ? ' · có máy nhận Báo bếp' : ''}',
      PosSetupStep.payment =>
        s.bankAccounts == 0 ? 'Chưa có tài khoản nhận tiền' : '${s.bankAccounts} tài khoản nhận tiền',
      PosSetupStep.staff => s.staffAccounts == 0
          ? 'Chưa có tài khoản nhân viên (bán một mình thì bỏ qua)'
          : '${s.staffAccounts} tài khoản nhân viên',
      PosSetupStep.trySale => 'Thử một đơn để kiểm tra in hóa đơn, báo bếp, nhận tiền',
    };
  }

  Widget _footer(PosSetupStep step) {
    final done = _isDone(step);
    final buttons = <Widget>[
      if (!done) SboxButton.ghost(label: 'Để sau', onPressed: _busy ? null : () => _skip(step)),
      if (step == PosSetupStep.printers && !done)
        SboxButton.secondary(label: 'Không dùng máy in', onPressed: _busy ? null : () => _markDone(step)),
      if (step == PosSetupStep.staff && !done)
        SboxButton.secondary(label: 'Tôi bán một mình', onPressed: _busy ? null : () => _markDone(step)),
      if (step == PosSetupStep.industry && !done)
        SboxButton(label: 'Dùng ngành này', icon: Icons.check_rounded, onPressed: _busy ? null : () => _markDone(step))
      else if (step != PosSetupStep.trySale)
        SboxButton(
          label: 'Tiếp tục',
          icon: Icons.arrow_forward_rounded,
          onPressed: _busy || !done ? null : () => _advanceFrom(step),
        ),
    ];
    return Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: buttons);
  }

  Widget _note(String text, {IconData icon = Icons.info_outline_rounded}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: SboxColors.slate500),
          const SizedBox(width: 8),
          Expanded(
            child: Text(tr(text), style: const TextStyle(fontSize: 13, color: SboxColors.slate700, height: 1.4)),
          ),
        ]),
      );

  Widget _actions(List<Widget> children) => Wrap(spacing: 8, runSpacing: 8, children: children);

  Widget _stepBody(PosSetupStep step) => switch (step) {
        PosSetupStep.industry => _industryBody(),
        PosSetupStep.products => _productsBody(),
        PosSetupStep.tables => _tablesBody(),
        PosSetupStep.printers => _printersBody(),
        PosSetupStep.payment => _paymentBody(),
        PosSetupStep.staff => _staffBody(),
        PosSetupStep.trySale => _trySaleBody(),
      };

  // ─── 1. Ngành ──────────────────────────────────────────────────

  Widget _industryBody() {
    final cur = _sell?.sellProfile ?? _status!.profile;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _note('Ngành quyết định màn bán: sơ đồ bàn / phòng, báo bếp, tính giờ, gói buổi. Đổi ngành sẽ bật sẵn cấu hình mặc định của ngành (F&B: báo bếp, tạm tính, khóa đơn nhiều máy; bán lẻ: quét mã, báo kho). Tùy chọn đã tự chỉnh được giữ nguyên.'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final p in PosSellProfile.values)
          ChoiceChip(
            label: Text(tr(p.label)),
            selected: p == cur,
            onSelected: _busy || _sell == null || p == cur ? null : (_) => _changeProfile(p),
          ),
      ]),
      const SizedBox(height: 8),
      Text(tr(cur.description), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
      const SizedBox(height: 8),
      // Ngành đã bật sẵn cấu hình hợp lý; chỉnh thêm thì vào đúng hai trang này của Thiết lập SBOX.
      Wrap(spacing: 4, children: [
        for (final code in const ['sellScreen', 'tableRules'])
          if (SettingsHubCatalog.byCode(code) case final item? when SettingsHubScreen.canOpen(context, code))
            TextButton.icon(
              onPressed: () async {
                await SettingsHubScreen.push(context, code);
                if (mounted) await _load();
              },
              icon: Icon(item.icon, size: 18),
              label: Text(tr(item.label)),
            ),
      ]),
    ]);
  }

  Future<void> _changeProfile(PosSellProfile v) => _run(() async {
        final prev = _sell;
        if (prev == null) return;
        final next = prev.withProfileDefaults(v);
        if (prev.enableResources && !next.enableResources) {
          final openRes = await _api.getPosOpenResourceSessions();
          final list = openRes['data'] is List ? openRes['data'] as List : const [];
          if (list.isNotEmpty) {
            NotificationOverlayManager().showError(
              title: 'Còn phiên đang mở',
              message: prev.sellProfile.resourceNoun.isEmpty
                  ? tr('Còn ${list.length} phiên đang mở. Thanh toán hoặc đóng trước khi đổi sang «${v.label}».')
                  : posResourceText('Còn ${list.length} bàn đang mở. Thanh toán hoặc đóng trước khi đổi sang «${v.label}».', prev.sellProfile.resourceNoun),
            );
            return;
          }
        }
        if (!mounted) return;
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Đổi ngành hàng?')),
            content: Text(tr('Chuyển sang «${v.label}» sẽ áp cấu hình mặc định:\n${v.description}\n\nCác tùy chọn bạn đã tự chỉnh (tạm tính, khóa đơn nhiều máy, hỏi số khách…) được giữ nguyên.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Đổi ngành'))),
            ],
          ),
        );
        if (ok != true) return;
        if (!await _saveSell(next, applyDefaults: true)) return;
        NotificationOverlayManager().showSuccess(title: 'Đã lưu', message: tr('Ngành hàng: ${v.label}'));
        await _load();
      });

  /// Lưu thiết lập bán hàng; false = máy chủ không nhận (đã báo nguyên câu của máy chủ).
  Future<bool> _saveSell(PosStoreSellSettingsDto next, {bool applyDefaults = false}) async {
    final r = await _sellHelper.save(next, applyDefaults: applyDefaults);
    if (r.settings == null) {
      NotificationOverlayManager().showError(
        title: r.status == 403 ? 'Không có quyền' : 'Không lưu được thiết lập',
        message: (r.error ?? '').trim().isNotEmpty ? r.error! : 'Kiểm tra kết nối rồi thử lại.',
      );
      return false;
    }
    _sell = r.settings;
    return true;
  }

  // ─── 2. Món ────────────────────────────────────────────────────

  Widget _productsBody() {
    final s = _status!;
    final outOfStock = s.products > 0 && _sell != null ? _outOfStockSwitch(_sell!) : null;
    if (!_perm.canCreate('PosProducts')) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _note('Tài khoản chưa có quyền thêm hàng hóa. Nhờ chủ cửa hàng thêm món hoặc cấp quyền «Hàng hóa».',
            icon: Icons.lock_outline_rounded),
        if (outOfStock != null) outOfStock,
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _note(s.products == 0
          ? 'Chưa có món nào để bán. Chọn một cách thêm bên dưới — thêm vài món là bán được, bổ sung sau.'
          : 'Đã có ${s.products} món / hàng. Có thể thêm tiếp hoặc sang bước sau.'),
      _actions([
        SboxButton.secondary(
          label: 'Chọn từ danh mục mẫu',
          icon: Icons.menu_book_outlined,
          onPressed: _busy ? null : _pickSample,
        ),
        SboxButton.secondary(
          label: 'Đọc ảnh menu bằng AI',
          icon: Icons.auto_awesome_outlined,
          onPressed: _busy
              ? null
              : () => _run(() async => _afterImport(await showPosAiMenuImport(context, _api))),
        ),
        SboxButton.secondary(label: 'Nhập từ Excel', icon: Icons.upload_file_outlined, onPressed: _busy ? null : _importExcel),
        SboxButton.ghost(label: 'Tải file Excel mẫu', icon: Icons.download_outlined, onPressed: _busy ? null : _downloadTemplate),
      ]),
      const SizedBox(height: 14),
      Text(tr('Hoặc thêm tay'), style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          flex: 3,
          child: TextField(
            controller: _productName,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
                labelText: tr('Tên món'), hintText: tr('VD: Cà phê sữa'), isDense: true, border: const OutlineInputBorder()),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 2,
          child: TextField(
            controller: _productPrice,
            keyboardType: TextInputType.number,
            onSubmitted: (_) => _quickAddProduct(),
            decoration:
                InputDecoration(labelText: tr('Giá bán (đ)'), isDense: true, border: const OutlineInputBorder()),
          ),
        ),
        const SizedBox(width: 8),
        SboxButton(label: 'Thêm', icon: Icons.add_rounded, onPressed: _busy ? null : _quickAddProduct),
      ]),
      const SizedBox(height: 8),
      if (outOfStock != null) outOfStock,
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _pushPage('Hàng hóa', PosHubScope.pushed(child: const PosProductsScreen()), ownScaffold: true),
          icon: const Icon(Icons.inventory_2_outlined, size: 18),
          label: Text(tr('Mở màn Hàng hóa (nhóm, giá, size, tồn kho…)')),
        ),
      ),
    ]);
  }

  /// Cửa hàng mới mặc định chặn bán khi hết hàng, mà món vừa thêm có tồn kho 0: không nói ở đây thì tới bước bán thử
  /// máy báo «Hết hàng», khách không biết vì sao. Cùng một công tắc với trang «Tồn kho & cân điện tử».
  Widget _outOfStockSwitch(PosStoreSellSettingsDto sell) => SettingsTile(
        label: 'Cho phép bán khi hết hàng / tồn âm',
        help: sell.allowNegativeStock
            ? 'Đang bật: món chưa nhập tồn kho vẫn bán được.'
            : 'Đang tắt: món chưa nhập tồn kho sẽ báo «Hết hàng», không bán được. Quán ăn, cafe, dịch vụ không đếm tồn thì bật lên.',
        control: Switch(
          value: sell.allowNegativeStock,
          onChanged: _busy ? null : (v) => _run(() => _saveSell(sell.copyWith(allowNegativeStock: v))),
        ),
      );

  Future<void> _afterImport(bool created) async {
    if (!created) return;
    _productsChanged();
    await _load();
  }

  Future<void> _pickSample() => _run(() async {
        final created = await showPosSampleCatalogPicker(context, _api, initialKind: _status?.profile.sampleCatalogKind);
        if (created == null) return;
        NotificationOverlayManager().showSuccess(title: 'Đã thêm', message: created.name);
        await _afterImport(true);
      });

  Future<void> _quickAddProduct() => _run(() async {
        final name = _productName.text.trim();
        final price = double.tryParse(_productPrice.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
        if (name.isEmpty) {
          NotificationOverlayManager().showWarning(title: 'Thiếu tên', message: tr('Nhập tên món trước khi thêm.'));
          return;
        }
        final r = await _api.createPosProductQuick({'name': name, 'basePrice': price});
        if (r['isSuccess'] != true) {
          NotificationOverlayManager().showError(title: 'Không thêm được', message: '${r['message'] ?? ''}');
          return;
        }
        _productName.clear();
        _productPrice.clear();
        NotificationOverlayManager().showSuccess(title: 'Đã thêm', message: name);
        await _afterImport(true);
      });

  Future<void> _importExcel() => _run(() async => _afterImport(await showPosProductExcelImport(context, _api)));

  Future<void> _downloadTemplate() => _run(() async {
        final res = await _api.exportPosProductsExcelTemplate(null);
        if (res['isSuccess'] != true || res['data'] == null) {
          NotificationOverlayManager().showError(
              title: 'Không tải được tệp mẫu', message: tr((res['message'] ?? 'Kiểm tra kết nối rồi thử lại.').toString()));
          return;
        }
        await file_saver.saveFileBytes(
          Uint8List.fromList(List<int>.from(res['data'] as List)),
          'mau_du_loai_pos.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
      });

  // ─── 3. Bàn / phòng ────────────────────────────────────────────

  Widget _tablesBody() {
    final s = _status!;
    final noun = _noun();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _note(posResourceText(
          s.resources == 0
              ? 'Tạo nhanh bàn để mở bàn, gọi món và tạm tính. Đổi tên, kéo sắp xếp sau ở Sơ đồ.'
              : 'Đã có ${s.resources} bàn. Tạo thêm khu khác hoặc sang bước sau.',
          noun)),
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: TextField(
            controller: _areaName,
            decoration: InputDecoration(
                labelText: tr('Tên khu'),
                hintText: tr('VD: Tầng 1, Khu A, Sân vườn'),
                isDense: true,
                border: const OutlineInputBorder()),
          ),
        ),
      ]),
      const SizedBox(height: 10),
      TextField(
        controller: _tableName,
        maxLength: 40,
        decoration: InputDecoration(
            labelText: posResourceText('Tên bàn', noun),
            helperText: tr('Gõ VIP thì ra VIP 1, VIP 2… Để trống thì tự đặt tên.'),
            helperMaxLines: 2,
            counterText: '',
            isDense: true,
            border: const OutlineInputBorder()),
      ),
      const SizedBox(height: 10),
      Text(posResourceText(trAs('Số bàn', 'Số lượng bàn'), noun), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final n in const [4, 6, 8, 10, 12, 16, 20])
          ChoiceChip(label: Text('$n'), selected: _tableCount == n, onSelected: (_) => setState(() => _tableCount = n)),
      ]),
      const SizedBox(height: 10),
      _actions([
        SboxButton(
          label: posResourceText('Tạo $_tableCount bàn', noun),
          icon: Icons.add_rounded,
          loading: _busy,
          onPressed: _busy ? null : _createTables,
        ),
        SboxButton.ghost(
          label: 'Mở sơ đồ',
          icon: Icons.table_restaurant_outlined,
          onPressed: () => _pushPage('Sơ đồ', const PosResourceFloorScreen(manageMode: true), ownScaffold: true),
        ),
      ]),
    ]);
  }

  Future<void> _createTables() => _run(() async {
        final s = _status!;
        final kind = PosSetupQuickTables.kindFor(s.profile);
        final r = await PosSetupQuickTables.create(_api,
            areaName: _areaName.text,
            count: _tableCount,
            kind: kind,
            naming: _tableName.text,
            capacity: kind == PosResourceKind.chair ? 1 : 4);
        if (r.created > 0) {
          _tableName.clear();
          NotificationOverlayManager().showSuccess(
              title: 'Đã tạo',
              message: posResourceText('Khu «${_areaName.text.trim()}»: đã tạo ${r.created} bàn', _noun(),
                  keep: [_areaName.text]));
        }
        if (r.error != null) {
          NotificationOverlayManager().showError(title: 'Tạo chưa đủ', message: tr(r.error!));
        }
        await _load();
      });

  // ─── 4. Máy in ─────────────────────────────────────────────────

  Widget _printersBody() {
    final p = _printers;
    final kitchen = _status!.profile.usesKitchenNotify;
    Widget role(String label, bool ok) => SboxStatusChip(
          label: label,
          tone: ok ? SboxTone.success : SboxTone.warning,
          icon: ok ? Icons.check_rounded : Icons.radio_button_unchecked_rounded,
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        role(p.hasInvoice ? 'Có máy in Hóa đơn' : 'Chưa có máy in Hóa đơn', p.hasInvoice),
        if (kitchen) role(p.hasKitchen ? 'Có máy nhận Báo bếp' : 'Chưa có máy nhận Báo bếp', p.hasKitchen),
      ]),
      const SizedBox(height: 10),
      _note(_isAndroid
          ? 'Máy POS có máy in sẵn (Sunmi, iMin) hoặc cắm máy in USB: bấm «Tự dò máy in». Chỉ có một máy in thì máy đó in đủ Hóa đơn, Tổng kết, Báo bếp, Hủy bếp. Quán đã có máy in bếp riêng (LAN, hoặc cắm ở thiết bị khác đã chia sẻ) thì phiếu bếp vẫn đi máy đó. Máy in tem được nhận riêng để in tem.'
          : 'Thêm máy in Bluetooth / LAN / USB trên máy này, hoặc dùng máy in thiết bị khác đã chia sẻ. Gán vai Hóa đơn cho máy ở quầy${kitchen ? ', vai Báo bếp cho máy ở bếp / bar' : ''}.'),
      if (kitchen && !p.hasKitchen)
        _note('Quán dùng màn hình bếp (KDS) thay máy in bếp thì bỏ qua mục Báo bếp.', icon: Icons.kitchen_outlined),
      _actions([
        if (_isAndroid)
          SboxButton.secondary(
            label: 'Tự dò máy in',
            icon: Icons.search_rounded,
            loading: _busy,
            onPressed: _busy
                ? null
                : () => _run(() async {
                      final added = await PosPrinterAutoDetect.instance.scan();
                      if (added.isEmpty) {
                        NotificationOverlayManager().showInfo(
                            title: 'Tự dò máy in',
                            message: tr(_printers.local > 0
                                ? 'Không thấy máy in mới. Máy in đã cài vẫn giữ nguyên.'
                                : 'Không thấy máy in gắn sẵn hay cắm USB. Máy in LAN / Bluetooth: bấm «Mở trang Máy in» để thêm.'));
                      }
                      await _load();
                    }),
          ),
        SboxButton.ghost(
          label: 'Mở trang Máy in',
          icon: Icons.print_outlined,
          onPressed: () => _pushPage('Máy in', const PosPrintersTabsScreen()),
        ),
      ]),
    ]);
  }

  // ─── 5. Nhận tiền ──────────────────────────────────────────────

  Widget _paymentBody() {
    final s = _status!;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _note(s.bankAccounts == 0
          ? 'Thêm tài khoản ngân hàng để hóa đơn có mã VietQR — khách quét là chuyển đúng số tiền. Kết nối Tingee để máy tự báo «đã nhận tiền».'
          : 'Đã có ${s.bankAccounts} tài khoản nhận tiền. Kiểm tra tài khoản mặc định và Tingee nếu cần.'),
      _actions([
        SboxButton.secondary(
          label: s.bankAccounts == 0 ? 'Thêm tài khoản nhận tiền' : 'Xem tài khoản nhận tiền',
          icon: Icons.account_balance_outlined,
          onPressed: () => _pushPage('Tài khoản nhận tiền',
              PosHubScope.pushed(child: const PosPaymentGatewaySettingsScreen()),
              ownScaffold: true),
        ),
      ]),
    ]);
  }

  // ─── 6. Nhân viên ──────────────────────────────────────────────

  Widget _staffBody() {
    final s = _status!;
    final canCreate = _perm.canCreate('UserManagement');
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _note(s.staffAccounts == 0
          ? 'Mỗi người một tài khoản để biết ai bán, ai hủy món. Chọn vai: Thu ngân (bán, thu tiền), Phục vụ (gọi món, không thu tiền), Bếp / Bar (chỉ màn hình bếp).'
          : 'Đã có ${s.staffAccounts} tài khoản nhân viên.'),
      if (!canCreate)
        _note('Tài khoản chưa có quyền tạo tài khoản nhân viên.', icon: Icons.lock_outline_rounded)
      else
        _actions([
          SboxButton.secondary(
            label: 'Thêm tài khoản nhân viên',
            icon: Icons.person_add_alt_outlined,
            onPressed: _busy ? null : _addAccount,
          ),
          SboxButton.ghost(
            label: 'Danh sách tài khoản',
            icon: Icons.manage_accounts_outlined,
            onPressed: () => _pushPage('Tài khoản nhân viên', const AccountManagementScreen()),
          ),
        ]),
    ]);
  }

  Future<void> _addAccount() => _run(() async {
        final r = await Future.wait<dynamic>([_api.getAccountRolePolicy(), _api.getRoles()]);
        if (!mounted) return;
        final pol = r[0] as Map<String, dynamic>;
        final myId = Provider.of<AuthProvider>(context, listen: false).user?.id;
        final policy = pol['isSuccess'] == true && pol['data'] is Map
            ? RolePolicy.fromJson(Map<String, dynamic>.from(pol['data'] as Map), myUserId: myId)
            : RolePolicy.fallback('', myUserId: myId);
        // Danh sách vai đọc từ máy chủ (gồm vai mới như Bếp / Bar khi máy chủ đã có).
        final roles = PermissionRoleOptions.parse(r[1] is List ? r[1] as List : const []);
        final saved = await showAccountEditor(
          context,
          policy: policy,
          roleOptions: roles.isEmpty ? PermissionRoleOptions.fallback : roles,
          api: _api,
        );
        if (saved) await _load();
      });

  // ─── 7. Bán thử ────────────────────────────────────────────────

  Widget _trySaleBody() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _note('Mở màn bán hàng, chọn một món và thanh toán thử bằng tiền mặt để kiểm tra hóa đơn, phiếu bếp và mã nhận tiền. Đơn thử hủy được trong danh sách hóa đơn.'),
        if (_status!.products > 0 && _sell?.allowNegativeStock == false)
          _note('Cửa hàng đang chặn bán khi hết hàng. Máy báo «Hết hàng» thì nhập tồn kho cho món, hoặc bật «Cho phép bán khi hết hàng / tồn âm» ở bước 2.',
              icon: Icons.inventory_2_outlined),
        Align(
          alignment: Alignment.centerLeft,
          child: SboxButton(label: 'Mở màn bán hàng', icon: Icons.point_of_sale_rounded, onPressed: _goSell),
        ),
      ]);
}
