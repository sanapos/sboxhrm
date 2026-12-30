import '../../widgets/hrm_page_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/sbox_endpoints.dart';
import '../../models/qr_order_lock_config.dart';
import '../../utils/image_source_picker.dart';
import '../../config/sbox_app_variant.dart';
import '../../services/api_service.dart';
import '../../utils/pos_qr_table_print.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/settings/settings_anchor.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'pos_qr_menu_screen.dart';
import 'pos_qr_online_orders_screen.dart';
import '../../services/branch_session.dart';

import '../../theme/sbox_tokens.dart';
/// QR order tại bàn: bật / tắt, quy tắc gọi món, đặt hàng online, in mã QR dán bàn. Mặc định tắt.
class PosQrTableOrderScreen extends StatefulWidget {
  const PosQrTableOrderScreen({super.key});

  @override
  State<PosQrTableOrderScreen> createState() => _PosQrTableOrderScreenState();
}

class _PosQrTableOrderScreenState extends State<PosQrTableOrderScreen> {
  final _api = ApiService();
  bool _loading = true;
  bool _busy = false;
  bool _enabled = false;
  bool _autoPrint = true;
  bool _requireOpenSession = false;
  bool _requireGeofence = false;
  bool _requireOrderConfirmation = false;
  bool _geoConfigured = false;
  bool _enableOnline = false;
  double _onlineMinOrder = 0;
  double _onlineShipFee = 0;
  double _onlineFreeShipFrom = 0;
  String _onlineBranchId = '';
  bool _onlineAutoConfirm = false;
  bool _onlineHoursEnabled = false;
  String _onlineOpenTime = '08:00';
  String _onlineCloseTime = '22:00';
  String _onlineAfterHoursMode = 'block';
  bool _onlineOpenNow = true;
  Map<String, List<List<String>>>? _onlineSchedule;
  String _onlineTodayText = '';
  String _onlineNextOpen = '';
  bool _onlineAutoPrintKitchen = false;
  bool _onlineAutoPay = false;
  bool _onlineAutoPrintProvisional = false;
  bool _onlineAutoCreateShipment = false;
  String _onlineDefaultCarrierCode = '';
  String _storeZalo = '';
  String? _onlineUrl;
  late final TextEditingController _storeZaloCtrl;
  String _storePhone = '';
  String _storeAddress = '';
  String? _logoUrl;
  List<String> _banners = [];
  String? _error;
  String _storeName = '';
  List<_QrTable> _tables = [];
  double _pdfCellCm = kPosTableQrPdfCellCm;

  @override
  void initState() {
    super.initState();
    _storeZaloCtrl = TextEditingController();
    _load();
  }

  @override
  void dispose() {
    _storeZaloCtrl.dispose();
    super.dispose();
  }

  /// [silent]: tải lại sau khi lưu — giữ nguyên danh sách (không thay bằng vòng xoay → không cuộn về đầu).
  Future<void> _load({bool silent = false}) async {
    setState(() {
      if (!silent) _loading = true;
      _error = null;
    });
    final cellCm = await loadPosQrTablePdfCellCm();
    final res = await _api.getPosQrOrderTables();
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      setState(() {
        _loading = false;
        _error = res['message']?.toString() ?? 'Không tải được QR bàn';
        _pdfCellCm = cellCm;
      });
      return;
    }
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final raw = data['tables'] ?? data['Tables'];
    final tables = <_QrTable>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        tables.add(_QrTable.fromJson(Map<String, dynamic>.from(e)));
      }
    }
    setState(() {
      _enabled = data['enabled'] == true || data['Enabled'] == true;
      _autoPrint = data['autoPrintKitchen'] != false &&
          data['AutoPrintKitchen'] != false;
      _requireOpenSession = data['requireOpenSession'] == true ||
          data['RequireOpenSession'] == true;
      _requireGeofence =
          data['requireGeofence'] == true || data['RequireGeofence'] == true;
      _requireOrderConfirmation =
          data['requireOrderConfirmation'] == true ||
          data['RequireOrderConfirmation'] == true;
      _geoConfigured =
          data['geoConfigured'] == true || data['GeoConfigured'] == true;
      _enableOnline =
          data['enableOnline'] == true || data['EnableOnline'] == true;
      double dn(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
      _onlineMinOrder = dn(data['onlineMinOrder']);
      _onlineShipFee = dn(data['onlineShipFee']);
      _onlineFreeShipFrom = dn(data['onlineFreeShipFrom']);
      _onlineBranchId = (data['onlineBranchId'] ?? '').toString();
      _onlineAutoConfirm = data['onlineAutoConfirm'] == true ||
          data['OnlineAutoConfirm'] == true;
      _onlineHoursEnabled = data['onlineHoursEnabled'] == true ||
          data['OnlineHoursEnabled'] == true;
      _onlineOpenTime =
          (data['onlineOpenTime'] ?? data['OnlineOpenTime'] ?? '08:00').toString();
      _onlineCloseTime =
          (data['onlineCloseTime'] ?? data['OnlineCloseTime'] ?? '22:00').toString();
      _onlineAfterHoursMode =
          (data['onlineAfterHoursMode'] ?? data['OnlineAfterHoursMode'] ?? 'block')
                      .toString()
                      .toLowerCase() ==
                  'preorder'
              ? 'preorder'
              : 'block';
      _onlineOpenNow =
          data['onlineOpenNow'] != false && data['OnlineOpenNow'] != false;
      _onlineSchedule = QrOrderLockConfig.parseSchedule(
          data['onlineSchedule'] ?? data['OnlineSchedule']);
      _onlineTodayText =
          (data['onlineTodayText'] ?? data['OnlineTodayText'] ?? '').toString();
      _onlineNextOpen =
          (data['onlineNextOpen'] ?? data['OnlineNextOpen'] ?? '').toString();
      _onlineAutoPrintKitchen = data['onlineAutoPrintKitchen'] == true ||
          data['OnlineAutoPrintKitchen'] == true;
      _onlineAutoPay =
          data['onlineAutoPay'] == true || data['OnlineAutoPay'] == true;
      _onlineAutoPrintProvisional = data['onlineAutoPrintProvisional'] == true ||
          data['OnlineAutoPrintProvisional'] == true;
      _onlineAutoCreateShipment = data['onlineAutoCreateShipment'] == true ||
          data['OnlineAutoCreateShipment'] == true;
      _onlineDefaultCarrierCode =
          (data['onlineDefaultCarrierCode'] ?? data['OnlineDefaultCarrierCode'] ?? '')
              .toString()
              .trim();
      _storeName = (data['storeName'] ?? data['StoreName'] ?? '').toString();
      _storePhone = (data['storePhone'] ?? data['StorePhone'] ?? '').toString();
      _storeZalo =
          (data['storeZalo'] ?? data['StoreZalo'] ?? _storePhone).toString();
      _storeZaloCtrl.text = _storeZalo;
      final onlineUrl = (data['onlineUrl'] ?? data['OnlineUrl'])?.toString();
      _onlineUrl = (onlineUrl == null || onlineUrl.trim().isEmpty)
          ? null
          : onlineUrl.trim();
      final addr = (data['storeAddress'] ?? data['StoreAddress'] ?? '').toString();
      final province =
          (data['storeProvince'] ?? data['StoreProvince'] ?? '').toString();
      _storeAddress = [addr, province]
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .join(', ');
      final logo = (data['logoUrl'] ?? data['LogoUrl'])?.toString().trim();
      _logoUrl = (logo == null || logo.isEmpty) ? null : logo;
      final rawBanners = data['banners'] ?? data['Banners'];
      _banners = [];
      if (rawBanners is List) {
        for (final e in rawBanners) {
          final s = e.toString().trim();
          if (s.isNotEmpty) _banners.add(s);
        }
      }
      _tables = tables;
      _pdfCellCm = cellCm;
      _loading = false;
    });
  }

  List<PosQrTablePrintItem> _items(List<_QrTable> tables) => [
        for (final t in tables)
          PosQrTablePrintItem(label: t.label, url: t.url),
      ];

  /// Bật / tắt khách gọi món bằng QR tại bàn. Mã QR của bàn giữ nguyên khi tắt — bật lại là dùng tiếp.
  Future<void> _setEnabled(bool on) async {
    final failTitle = on ? 'Không bật được' : 'Không tắt được';
    setState(() => _busy = true);
    final helper = PosSellSettingsHelper(_api);
    final loaded = await helper.load();
    if (loaded.settings == null) {
      if (mounted) setState(() => _busy = false);
      NotificationOverlayManager().showError(
        title: failTitle,
        message: loaded.error ?? 'Thiếu thiết lập POS',
      );
      return;
    }
    final saved = await helper.save(
      loaded.settings!.copyWith(enableQrTableOrder: on),
      applyDefaults: false,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (saved.settings == null) {
      NotificationOverlayManager().showError(
        title: failTitle,
        message: saved.error ?? 'Thử lại',
      );
      return;
    }
    await _load(silent: true);
  }

  /// Trước đây trang này chỉ có nút bật; muốn tắt phải sang trang ngành hàng.
  Future<void> _confirmDisable() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tắt QR order tại bàn?')),
        content: Text(tr('Khách quét mã QR trên bàn sẽ không gọi món được nữa. Mã QR đã in giữ nguyên, bật lại là dùng tiếp.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Tắt'))),
        ],
      ),
    );
    if (ok == true && mounted) await _setEnabled(false);
  }

  /// SĐT / địa chỉ quán hiện trên trang đặt hàng (trước đây chỉ lấy lúc đăng ký, chủ quán không sửa được).
  Future<void> _editStoreContact() async {
    final phoneCtrl = TextEditingController(text: _storePhone);
    final addrCtrl = TextEditingController(text: _storeAddress);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Liên hệ quán trên trang đặt hàng')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(labelText: tr('Số điện thoại')),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: addrCtrl,
                maxLines: 2,
                decoration: InputDecoration(labelText: tr('Địa chỉ')),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Lưu'))),
        ],
      ),
    );
    final phone = phoneCtrl.text.trim();
    final address = addrCtrl.text.trim();
    phoneCtrl.dispose();
    addrCtrl.dispose();
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final res = await _api.savePosQrStoreContact(phone: phone, address: address);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
      return;
    }
    setState(() {
      _storePhone = phone;
      _storeAddress = address;
    });
    NotificationOverlayManager().showSuccess(
      title: 'Đã lưu',
      message: tr('Khách thấy SĐT / địa chỉ mới trên trang đặt hàng'),
    );
  }

  Future<void> _setAutoPrint(bool value) async {
    setState(() => _busy = true);
    final helper = PosSellSettingsHelper(_api);
    final loaded = await helper.load();
    if (loaded.settings == null) {
      if (mounted) setState(() => _busy = false);
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: loaded.error ?? 'Thiếu thiết lập POS',
      );
      return;
    }
    final saved = await helper.save(
      loaded.settings!.copyWith(enableQrOrderAutoPrint: value),
      applyDefaults: false,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (saved.settings == null) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: saved.error ?? 'Thử lại',
      );
      return;
    }
    setState(() => _autoPrint = value);
  }

  String _money(double v) => v.round().toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (m) => '.');

  Future<void> _editOnlineRules() async {
    final minCtl = TextEditingController(text: _onlineMinOrder > 0 ? _onlineMinOrder.round().toString() : '');
    final feeCtl = TextEditingController(text: _onlineShipFee > 0 ? _onlineShipFee.round().toString() : '');
    final freeCtl = TextEditingController(text: _onlineFreeShipFrom > 0 ? _onlineFreeShipFrom.round().toString() : '');
    var branch = _onlineBranchId;
    final branches = BranchSession.instance.branches;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('Quy tắc đơn online')),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(
                  controller: minCtl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr('Đơn tối thiểu (đ) — để trống: không giới hạn')),
                ),
                TextField(
                  controller: feeCtl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr('Phí giao hàng thu khách (đ)')),
                ),
                TextField(
                  controller: freeCtl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: tr('Miễn phí giao từ (đ) — để trống: không miễn')),
                ),
                if (BranchSession.instance.usesBranches && branches.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: branches.any((b) => b.id == branch) ? branch : '',
                    decoration: InputDecoration(labelText: tr('Chi nhánh nhận đơn online')),
                    items: [
                      DropdownMenuItem(value: '', child: Text(tr('Trụ sở'))),
                      for (final b in branches.where((b) => !b.isHeadquarter))
                        DropdownMenuItem(value: b.id, child: Text(b.name)),
                    ],
                    onChanged: (v) => setD(() => branch = v ?? ''),
                  ),
                ],
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Lưu'))),
          ],
        ),
      ),
    );
    double n(String s) => double.tryParse(s.replaceAll('.', '').replaceAll(',', '').trim()) ?? 0;
    final minV = n(minCtl.text), feeV = n(feeCtl.text), freeV = n(freeCtl.text);
    minCtl.dispose();
    feeCtl.dispose();
    freeCtl.dispose();
    if (ok != true) return;
    setState(() => _busy = true);
    final res = await _api.setPosQrOrderOnline(
      enabled: true,
      branchId: branch,
      minOrder: minV,
      shipFee: feeV,
      freeShipFrom: freeV,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] != true) {
      NotificationOverlayManager()
          .showError(title: 'Không lưu được', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return;
    }
    await _load(silent: true);
  }

  Future<void> _assignTablesBranch() async {
    final branches = BranchSession.instance.branches;
    String? pick = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Gán TẤT CẢ bàn QR cho chi nhánh')),
        children: [
          for (final b in branches)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, b.isHeadquarter ? '' : b.id),
              child: Text(b.isHeadquarter ? tr('${b.name} (trụ sở)') : b.name),
            ),
        ],
      ),
    );
    if (pick == null || !mounted) return;
    setState(() => _busy = true);
    final res = await _api.setPosQrTablesBranch(branchId: pick.isEmpty ? null : pick);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
          title: 'Chi nhánh bàn', message: tr('Đã gán ${(res['data'] as Map?)?['updated'] ?? 0} bàn — đơn QR sẽ ghi về chi nhánh này'));
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không lưu được', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _setOnline(bool value, {bool rotate = false}) async {
    setState(() => _busy = true);
    final res = await _api.setPosQrOrderOnline(enabled: value, rotate: rotate);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
      return;
    }
    await _load(silent: true);
  }

  Future<void> _printOnline() async {
    final url = _onlineUrl;
    if (url == null || url.isEmpty) return;
    final item = PosQrTablePrintItem(
      label: tr('Đặt hàng online'),
      url: url,
    );
    final printer = await pickPosQrLabelPrinter(context);
    if (printer == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await printPosQrTablesToLabelPrinter(
        tables: [item],
        storeName: _storeName,
        printer: printer,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareOnlinePdf() async {
    final url = _onlineUrl;
    if (url == null || url.isEmpty) return;
    setState(() => _busy = true);
    try {
      await sharePosQrTablePdf(
        tables: [
          PosQrTablePrintItem(label: tr('Đặt hàng online'), url: url),
        ],
        storeName: _storeName,
        cellCm: _pdfCellCm,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static const _dayLabels = {
    'mon': 'Thứ Hai',
    'tue': 'Thứ Ba',
    'wed': 'Thứ Tư',
    'thu': 'Thứ Năm',
    'fri': 'Thứ Sáu',
    'sat': 'Thứ Bảy',
    'sun': 'Chủ nhật',
  };

  Future<void> _saveSchedule(Map<String, List<List<String>>>? next) async {
    final ok = await _patchBrand((c) => next == null
        ? c.copyWith(clearOnlineSchedule: true)
        : c.copyWith(onlineSchedule: next));
    if (ok && mounted) setState(() => _onlineSchedule = next);
  }

  Future<String?> _pickHm(String title, String initial) async {
    final parts = initial.split(':');
    final picked = await showTimePicker(
      context: context,
      helpText: tr(title),
      initialTime: TimeOfDay(
        hour: int.tryParse(parts.first) ?? 8,
        minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
      ),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null) return null;
    return '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
  }

  /// Lịch tuần: mỗi ngày nhiều ca, không ca = nghỉ; «Áp dụng cho mọi ngày» chép lịch một ngày.
  Widget _buildWeekEditor() {
    final sched = _onlineSchedule!;
    Map<String, List<List<String>>> copy() => {
          for (final k in QrOrderLockConfig.scheduleDayKeys)
            k: [for (final s in sched[k] ?? const <List<String>>[]) List<String>.from(s)],
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final k in QrOrderLockConfig.scheduleDayKeys)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 82,
                  child: Text(tr(_dayLabels[k]!),
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                ),
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if ((sched[k] ?? const []).isEmpty)
                        Text(tr('Nghỉ'),
                            style: TextStyle(color: Colors.red.shade700, fontSize: 13)),
                      for (var i = 0; i < (sched[k] ?? const []).length; i++)
                        InputChip(
                          label: Text(tr('${sched[k]![i][0]}–${sched[k]![i][1]}'
                              '${sched[k]![i][1].compareTo(sched[k]![i][0]) < 0 ? ' (qua đêm)' : ''}')),
                          onDeleted: _busy
                              ? null
                              : () {
                                  final n = copy();
                                  n[k]!.removeAt(i);
                                  _saveSchedule(n);
                                },
                        ),
                      ActionChip(
                        avatar: const Icon(Icons.add, size: 16),
                        label: Text(tr('Ca')),
                        onPressed: _busy
                            ? null
                            : () async {
                                final st = await _pickHm('Giờ mở ca', '08:00');
                                if (st == null || !mounted) return;
                                final en = await _pickHm('Giờ đóng ca', '22:00');
                                if (en == null || !mounted) return;
                                final n = copy();
                                n[k]!.add([st, en]);
                                n[k]!.sort((a, b) => a[0].compareTo(b[0]));
                                _saveSchedule(n);
                              },
                      ),
                      if (k == 'mon')
                        TextButton(
                          onPressed: _busy
                              ? null
                              : () {
                                  final n = copy();
                                  for (final d in QrOrderLockConfig.scheduleDayKeys) {
                                    n[d] = [for (final s in n['mon']!) List<String>.from(s)];
                                  }
                                  _saveSchedule(n);
                                },
                          child: Text(tr('Áp dụng cho mọi ngày')),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 4),
      ],
    );
  }

  /// Giờ nhận đơn online: bật/tắt, giờ mở – đóng, ngoài giờ không cho đặt hay vẫn nhận đặt trước.
  List<Widget> _buildOnlineHours() {
    Widget timeBtn(String label, String value, ValueChanged<String> onPick) =>
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () async {
                  final parts = value.split(':');
                  final picked = await showTimePicker(
                    context: context,
                    helpText: tr(label),
                    initialTime: TimeOfDay(
                      hour: int.tryParse(parts.first) ?? 8,
                      minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
                    ),
                    builder: (ctx, child) => MediaQuery(
                      data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
                      child: child!,
                    ),
                  );
                  if (picked == null) return;
                  onPick('${picked.hour.toString().padLeft(2, '0')}:'
                      '${picked.minute.toString().padLeft(2, '0')}');
                },
          icon: const Icon(Icons.schedule, size: 18),
          label: Text('${tr(label)}: $value'),
        );
    final overnight = _onlineCloseTime.compareTo(_onlineOpenTime) < 0;
    return [
      SwitchListTile(
        title: Text(tr('Giờ nhận đơn online')),
        subtitle: Text(tr(!_onlineHoursEnabled
            ? 'Tắt: khách đặt được 24/24'
            : _onlineSchedule != null
                ? 'Hôm nay: ${_onlineTodayText.isEmpty ? '—' : _onlineTodayText} · '
                    '${_onlineOpenNow ? 'đang trong giờ' : 'đang ngoài giờ'}'
                    '${!_onlineOpenNow && _onlineNextOpen.isNotEmpty ? ', mở lại $_onlineNextOpen' : ''}'
                : 'Nhận đơn $_onlineOpenTime–$_onlineCloseTime'
                    '${overnight ? ' (qua đêm)' : ''} · '
                    '${_onlineOpenNow ? 'đang trong giờ' : 'đang ngoài giờ'}')),
        value: _onlineHoursEnabled,
        onChanged: _busy
            ? null
            : (v) async {
                if (await _patchBrand((c) => c.copyWith(
                      onlineHoursEnabled: v,
                      onlineOpenTime: _onlineOpenTime,
                      onlineCloseTime: _onlineCloseTime,
                      onlineAfterHoursMode: _onlineAfterHoursMode,
                    ))) {
                  setState(() => _onlineHoursEnabled = v);
                }
              },
      ),
      if (_onlineHoursEnabled)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Lịch khác nhau theo ngày')),
                subtitle: Text(tr('Ngày nghỉ (vd thứ Hai), 2 ca sáng / tối…')),
                value: _onlineSchedule != null,
                onChanged: _busy
                    ? null
                    : (v) => _saveSchedule(v
                        ? {
                            for (final k in QrOrderLockConfig.scheduleDayKeys)
                              k: [
                                [_onlineOpenTime, _onlineCloseTime]
                              ],
                          }
                        : null),
              ),
              if (_onlineSchedule != null) _buildWeekEditor(),
              if (_onlineSchedule == null)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  timeBtn('Mở nhận đơn', _onlineOpenTime, (t) async {
                    if (await _patchBrand((c) => c.copyWith(onlineOpenTime: t))) {
                      setState(() => _onlineOpenTime = t);
                    }
                  }),
                  timeBtn('Ngưng nhận đơn', _onlineCloseTime, (t) async {
                    if (await _patchBrand((c) => c.copyWith(onlineCloseTime: t))) {
                      setState(() => _onlineCloseTime = t);
                    }
                  }),
                ],
              ),
              const SizedBox(height: 8),
              Text(tr('Ngoài giờ nhận đơn'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(
                    value: 'block',
                    icon: const Icon(Icons.block, size: 16),
                    label: Text(tr('Không cho đặt')),
                  ),
                  ButtonSegment(
                    value: 'preorder',
                    icon: const Icon(Icons.event_available, size: 16),
                    label: Text(tr('Vẫn nhận (đặt trước)')),
                  ),
                ],
                selected: {_onlineAfterHoursMode},
                onSelectionChanged: _busy
                    ? null
                    : (s) async {
                        final mode = s.first;
                        if (await _patchBrand((c) => c.copyWith(onlineAfterHoursMode: mode))) {
                          setState(() => _onlineAfterHoursMode = mode);
                        }
                      },
              ),
              const SizedBox(height: 4),
              Text(
                tr(_onlineAfterHoursMode == 'preorder'
                    ? 'Ngoài giờ khách vẫn đặt — đơn ghi «ĐẶT NGOÀI GIỜ», không tự xác nhận / in bếp, quán xử lý khi mở cửa.'
                    : 'Ngoài giờ trang đặt hàng báo giờ mở cửa và khóa nút đặt.'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate600),
              ),
            ],
          ),
        ),
    ];
  }

  Future<bool> _patchBrand(
      QrOrderLockConfig Function(QrOrderLockConfig c) fn) async {
    setState(() => _busy = true);
    try {
      final helper = PosSellSettingsHelper(_api);
      final loaded = await helper.load();
      if (loaded.settings == null) {
        NotificationOverlayManager().showError(
          title: 'Không lưu được',
          message: loaded.error ?? 'Thiếu thiết lập POS',
        );
        return false;
      }
      final next =
          fn(QrOrderLockConfig.fromExtraJson(loaded.settings!.extraJson));
      final saved = await helper.save(
        loaded.settings!.copyWith(
          extraJson: next.mergeIntoExtraJson(loaded.settings!.extraJson),
        ),
        applyDefaults: false,
      );
      if (!mounted) return false;
      if (saved.settings == null) {
        NotificationOverlayManager().showError(
          title: 'Không lưu được',
          message: saved.error ?? 'Thử lại',
        );
        return false;
      }
      await _load(silent: true);
      return true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _pickUploadQrImage() async {
    final picked = await pickSingleImageWithCamera(context, maxEdge: 1600);
    if (picked == null) return null;
    final name = picked.name.isNotEmpty
        ? picked.name
        : 'qr_${DateTime.now().millisecondsSinceEpoch}.jpg';
    setState(() => _busy = true);
    try {
      final res = await _api.uploadFile(
        picked.bytes,
        name,
        folder: 'uploads/qr-order',
      );
      if (!mounted) return null;
      if (res['isSuccess'] == true && res['data'] is Map) {
        final data = Map<String, dynamic>.from(res['data'] as Map);
        final path =
            (data['filePath'] ?? data['fileUrl'] ?? '').toString().trim();
        if (path.isNotEmpty) return path;
      }
      NotificationOverlayManager().showError(
        title: 'Không tải được ảnh lên',
        message: res['message']?.toString() ?? tr('Thử lại hoặc chọn ảnh khác.'),
      );
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setLogo() async {
    final path = await _pickUploadQrImage();
    if (path == null) return;
    await _patchBrand((c) => c.copyWith(logoUrl: path));
  }

  Future<void> _clearLogo() async {
    await _patchBrand((c) => c.copyWith(clearLogo: true));
  }

  Future<void> _addBanner() async {
    if (_banners.length >= 5) {
      NotificationOverlayManager().showError(
        title: 'Ảnh quảng cáo',
        message: tr('Tối đa 5 ảnh'),
      );
      return;
    }
    final path = await _pickUploadQrImage();
    if (path == null) return;
    await _patchBrand((c) => c.copyWith(banners: [...c.banners, path]));
  }

  Future<void> _removeBanner(int index) async {
    await _patchBrand((c) {
      if (index < 0 || index >= c.banners.length) return c;
      final next = [...c.banners]..removeAt(index);
      return c.copyWith(banners: next);
    });
  }

  Future<void> _setLock({
    bool? requireOpenSession,
    bool? requireGeofence,
    bool? requireOrderConfirmation,
  }) async {
    setState(() => _busy = true);
    final helper = PosSellSettingsHelper(_api);
    final loaded = await helper.load();
    if (loaded.settings == null) {
      if (mounted) setState(() => _busy = false);
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: loaded.error ?? 'Thiếu thiết lập POS',
      );
      return;
    }
    final next = QrOrderLockConfig.fromExtraJson(loaded.settings!.extraJson)
        .copyWith(
      requireOpenSession: requireOpenSession,
      requireGeofence: requireGeofence,
      requireOrderConfirmation: requireOrderConfirmation,
    );
    final saved = await helper.save(
      loaded.settings!.copyWith(
        extraJson: next.mergeIntoExtraJson(loaded.settings!.extraJson),
      ),
      applyDefaults: false,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (saved.settings == null) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: saved.error ?? 'Thử lại',
      );
      return;
    }
    setState(() {
      _requireOpenSession = next.requireOpenSession;
      _requireGeofence = next.requireGeofence;
      _requireOrderConfirmation = next.requireOrderConfirmation;
    });
  }

  Future<void> _printLabel(List<_QrTable> tables) async {
    final printer = await pickPosQrLabelPrinter(context);
    if (printer == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await printPosQrTablesToLabelPrinter(
        tables: _items(tables),
        storeName: _storeName,
        printer: printer,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportPdf(List<_QrTable> tables, {required bool share}) async {
    if (tables.isEmpty) return;
    setState(() => _busy = true);
    try {
      if (share) {
        await sharePosQrTablePdf(
          tables: _items(tables),
          storeName: _storeName,
          cellCm: _pdfCellCm,
        );
      } else {
        await layoutPosQrTablePdf(
          tables: _items(tables),
          storeName: _storeName,
          cellCm: _pdfCellCm,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openPrintAllSheet() async {
    if (_tables.isEmpty) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        var cell = _pdfCellCm;
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                16 + MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    tr('In tất cả QR (${_tables.length} bàn)'),
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (_storeName.trim().isNotEmpty)
                    Text(
                      _storeName,
                      style: TextStyle(color: SboxColors.slate700),
                    ),
                  const SizedBox(height: 12),
                  Text(
                    tr('Kích thước mỗi khung (PDF)'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tr('Mặc định 6×6 cm — dùng khi xuất PDF để khách in.'),
                    style: TextStyle(
                      fontSize: 12,
                      color: SboxColors.slate700,
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Slider(
                          value: cell,
                          min: 4,
                          max: 10,
                          divisions: 12,
                          label: '${cell.toStringAsFixed(1)} cm',
                          onChanged: (v) => setLocal(() => cell = v),
                        ),
                      ),
                      SizedBox(
                        width: 72,
                        child: Text(
                          '${cell.toStringAsFixed(1)} cm',
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: () async {
                      await savePosQrTablePdfCellCm(cell);
                      if (mounted) setState(() => _pdfCellCm = cell);
                      if (ctx.mounted) Navigator.pop(ctx);
                      await _exportPdf(_tables, share: false);
                    },
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: Text(tr('Xuất PDF / In')),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await savePosQrTablePdfCellCm(cell);
                      if (mounted) setState(() => _pdfCellCm = cell);
                      if (ctx.mounted) Navigator.pop(ctx);
                      await _exportPdf(_tables, share: true);
                    },
                    icon: const Icon(Icons.share_outlined),
                    label: Text(tr('Chia sẻ PDF')),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () async {
                      await savePosQrTablePdfCellCm(cell);
                      if (mounted) setState(() => _pdfCellCm = cell);
                      if (ctx.mounted) Navigator.pop(ctx);
                      await _printLabel(_tables);
                    },
                    icon: const Icon(Icons.label_outline),
                    label: Text(tr('In tem 60×40 (chọn máy)')),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openSinglePrintSheet(_QrTable table) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                tr('In QR · ${table.label}'),
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
              ),
            ),
            if (_storeName.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  _storeName,
                  style: TextStyle(color: SboxColors.slate700),
                ),
              ),
            ListTile(
              leading: const Icon(Icons.label_outline),
              title: Text(tr('In tem 60×40')),
              subtitle: Text(tr('Chọn máy in tem · thiết kế mã QR bàn')),
              onTap: () {
                Navigator.pop(ctx);
                _printLabel([table]);
              },
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: Text(tr('Xuất PDF / In')),
              subtitle: Text(
                tr('Khung ${_pdfCellCm.toStringAsFixed(1)}×${_pdfCellCm.toStringAsFixed(1)} cm'),
              ),
              onTap: () {
                Navigator.pop(ctx);
                _exportPdf([table], share: false);
              },
            ),
            ListTile(
              leading: const Icon(Icons.share_outlined),
              title: Text(tr('Chia sẻ PDF')),
              onTap: () {
                Navigator.pop(ctx);
                _exportPdf([table], share: true);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  bool get _hasLanUrl =>
      _tables.any((t) => _looksLan(t.url)) ||
      (_onlineUrl != null && _looksLan(_onlineUrl!));

  static bool _looksLan(String url) {
    final uri = Uri.tryParse(url);
    final host = (uri?.host ?? '').toLowerCase();
    if (host.isEmpty) return true;
    if (host == 'localhost' || host == '127.0.0.1') return true;
    if (host.startsWith('192.168.') || host.startsWith('10.')) return true;
    if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(host)) return true;
    final port = uri?.port ?? 0;
    return port == 7070 || port == 3000;
  }

  @override
  Widget build(BuildContext context) {
    final pushed = PosHubScope.pushedSubPageOf(context);
    return Scaffold(
      backgroundColor: SboxColors.slate100,
      appBar: HrmPageChrome.isHubBody(context) ? null : AppBar(
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        automaticallyImplyLeading: pushed,
        title: Text(tr('QR order tại bàn')),
        actions: [
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                // Dựng sẵn phần thiết lập: ô tìm kiếm mở tới dòng ở dưới màn hình.
                cacheExtent: 4000,
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: [
                  if (_error != null) ...[
                    Text(tr(_error!), style: TextStyle(color: Colors.red.shade700)),
                    const SizedBox(height: 12),
                  ],
                  if (!_enabled) _buildDisabled() else _buildEnabled(),
                  const SizedBox(height: 12),
                  SettingsAnchor('qrOnline', child: _buildOnlineCard()),
                  const SizedBox(height: 12),
                  _buildRelatedPages(),
                  const SizedBox(height: 12),
                  SettingsAnchor('qrBrand', child: _buildBrandCard()),
                ],
              ),
            ),
    );
  }

  /// Hai màn đi kèm: món khách thấy khi quét mã, và danh sách đơn đặt online.
  Widget _buildRelatedPages() {
    Widget row(IconData icon, String title, String subtitle, Widget page) => ListTile(
          leading: Icon(icon, color: PosTheme.kiotBlue),
          title: Text(tr(title), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(tr(subtitle)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: page))),
        );
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: Column(
        children: [
          row(Icons.restaurant_menu_outlined, 'Menu QR / Online', 'Chọn món khách thấy khi quét mã', const PosQrMenuScreen()),
          const Divider(height: 1),
          row(Icons.delivery_dining_outlined, 'Đơn online',
              'Theo dõi & đổi trạng thái: chờ xác nhận → chuẩn bị → giao hàng', const PosQrOnlineOrdersScreen()),
        ],
      ),
    );
  }

  Widget _brandThumb(String url, {double size = 56}) {
    final src = _api.getPublicFileUrl(url);
    if (src.isEmpty) {
      return Container(
        width: size,
        height: size,
        color: SboxColors.slate100,
        child: const Icon(Icons.image_outlined),
      );
    }
    return Image.network(
      src,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(
        width: size,
        height: size,
        color: SboxColors.slate100,
        child: const Icon(Icons.broken_image_outlined),
      ),
    );
  }

  Widget _buildBrandCard() {
    final logo = _logoUrl;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Thương hiệu trang đặt hàng'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 4),
            Text(
              tr(
                'Logo, tên quán, SĐT, địa chỉ hiện khi khách mở QR. Ảnh quảng cáo: ảnh đầu làm nền, các ảnh hiện popup.',
              ),
              style: TextStyle(color: SboxColors.slate700, height: 1.35, fontSize: 13),
            ),
            const SizedBox(height: 12),
            if (_storeName.trim().isNotEmpty)
              Text(_storeName,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            if (_storePhone.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('☎ $_storePhone'),
              ),
            if (_storeAddress.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text('⌖ $_storeAddress'),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  if (_storePhone.trim().isEmpty && _storeAddress.trim().isEmpty)
                    Text(
                      tr('Chưa có SĐT / địa chỉ — khách không biết gọi / tìm quán.'),
                      style: TextStyle(color: Colors.orange.shade800, fontSize: 12),
                    ),
                  TextButton.icon(
                    onPressed: _busy ? null : _editStoreContact,
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: Text(tr(_storePhone.trim().isEmpty && _storeAddress.trim().isEmpty
                        ? 'Nhập ngay'
                        : 'Sửa SĐT / địa chỉ')),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: logo == null
                      ? Container(
                          width: 64,
                          height: 64,
                          color: SboxColors.slate100,
                          child: const Icon(Icons.storefront_outlined),
                        )
                      : _brandThumb(logo, size: 64),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: _busy ? null : _setLogo,
                        child: Text(tr(logo == null ? 'Thêm logo' : 'Đổi logo')),
                      ),
                      if (logo != null)
                        TextButton(
                          onPressed: _busy ? null : _clearLogo,
                          child: Text(tr('Xóa logo')),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              tr('Ảnh quảng cáo (${_banners.length}/5)'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 72,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (var i = 0; i < _banners.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: _brandThumb(_banners[i], size: 72),
                          ),
                          Positioned(
                            top: -8,
                            right: -8,
                            child: IconButton.filledTonal(
                              style: IconButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(28, 28),
                              ),
                              onPressed: _busy ? null : () => _removeBanner(i),
                              icon: const Icon(Icons.close, size: 16),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_banners.length < 5)
                    OutlinedButton(
                      onPressed: _busy ? null : _addBanner,
                      child: Text(tr('+ Ảnh')),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOnlineCard() {
    final url = _onlineUrl;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              title: Text(tr('Đặt hàng online ngoài cửa hàng')),
              subtitle: Text(tr(
                'QR riêng cho khách ngoài quán — khách nhập tên, SĐT, địa chỉ để đặt.',
              )),
              value: _enableOnline,
              onChanged: _busy ? null : (v) => _setOnline(v),
            ),
            if (_enableOnline) ...[
              ..._buildOnlineHours(),
              ListTile(
                leading: const Icon(Icons.rule_rounded),
                title: Text(tr('Quy tắc đơn online')),
                subtitle: Text(tr(
                    'Tối thiểu ${_onlineMinOrder > 0 ? '${_money(_onlineMinOrder)} đ' : 'không'} · '
                    'Phí giao ${_onlineShipFee > 0 ? '${_money(_onlineShipFee)} đ' : 'miễn phí'}'
                    '${_onlineFreeShipFrom > 0 ? ' · miễn từ ${_money(_onlineFreeShipFrom)} đ' : ''}')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _busy ? null : _editOnlineRules,
              ),
              if (BranchSession.instance.usesBranches)
                ListTile(
                  leading: const Icon(Icons.store_mall_directory_outlined),
                  title: Text(tr('Chi nhánh của các bàn QR')),
                  subtitle: Text(tr('Đơn khách gọi tại bàn ghi về chi nhánh được gán (mặc định: trụ sở)')),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _busy ? null : _assignTablesBranch,
                ),
              SwitchListTile(
                title: Text(tr('Tự xác nhận đơn online')),
                subtitle: Text(tr(
                    'Khách gửi đơn → trạng thái «Đã xác nhận» ngay, không chờ gọi lại.')),
                value: _onlineAutoConfirm,
                onChanged: _busy
                    ? null
                    : (v) => _patchBrand((c) => c.copyWith(onlineAutoConfirm: v)),
              ),
              SwitchListTile(
                title: Text(tr('Tự in bếp khi đơn online được xác nhận')),
                subtitle: Text(tr(
                    'In phiếu bếp ở máy in dùng chung khi đơn chuyển sang «Đã xác nhận» '
                    '(tự động hoặc thu ngân bấm xác nhận).')),
                value: _onlineAutoPrintKitchen,
                onChanged: _busy
                    ? null
                    : (v) =>
                        _patchBrand((c) => c.copyWith(onlineAutoPrintKitchen: v)),
              ),
              SwitchListTile(
                title: Text(tr('Tự hoàn thành COD khi xác nhận')),
                subtitle: Text(tr(
                    'Đơn xác nhận → hoàn thành bán hàng COD (trừ tồn), thu tiền khi giao.')),
                value: _onlineAutoPay,
                onChanged: _busy
                    ? null
                    : (v) => _patchBrand((c) => c.copyWith(onlineAutoPay: v)),
              ),
              SwitchListTile(
                title: Text(tr('Gợi ý in tạm tính sau xác nhận')),
                subtitle: Text(tr(
                    'Trên màn «Đơn online», tự in hóa đơn tạm tính khi bấm xác nhận.')),
                value: _onlineAutoPrintProvisional,
                onChanged: _busy
                    ? null
                    : (v) => _patchBrand(
                        (c) => c.copyWith(onlineAutoPrintProvisional: v)),
              ),
              SwitchListTile(
                title: Text(tr('Tự tạo vận đơn khi «Đang giao»')),
                subtitle: Text(tr(
                    'Chuyển trạng thái giao hàng → tạo AWB hãng mặc định hoặc giao nội bộ.')),
                value: _onlineAutoCreateShipment,
                onChanged: _busy
                    ? null
                    : (v) => _patchBrand(
                        (c) => c.copyWith(onlineAutoCreateShipment: v)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: DropdownButtonFormField<String>(
                  value: _onlineDefaultCarrierCode.isEmpty
                      ? null
                      : _onlineDefaultCarrierCode,
                  decoration: InputDecoration(
                    labelText: tr('Hãng vận chuyển mặc định'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: null,
                      child: Text(tr('— Chọn thủ công —')),
                    ),
                    DropdownMenuItem(
                      value: 'Internal',
                      child: Text(tr('Giao hàng nội bộ')),
                    ),
                    const DropdownMenuItem(value: 'Ghn', child: Text('GHN')),
                    const DropdownMenuItem(value: 'Ghtk', child: Text('GHTK')),
                    const DropdownMenuItem(
                        value: 'ViettelPost', child: Text('Viettel Post')),
                    const DropdownMenuItem(
                        value: 'Ahamove', child: Text('AhaMove')),
                    const DropdownMenuItem(
                        value: 'Spx', child: Text('SPX Express')),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => _patchBrand((c) => v == null || v.isEmpty
                          ? c.copyWith(clearOnlineDefaultCarrier: true)
                          : c.copyWith(onlineDefaultCarrierCode: v)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  decoration: InputDecoration(
                    labelText: tr('SĐT / Zalo quán (hiển thị cho khách)'),
                    hintText: _storePhone.isNotEmpty ? _storePhone : '090…',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  keyboardType: TextInputType.phone,
                  controller: _storeZaloCtrl,
                  onSubmitted: _busy
                      ? null
                      : (v) => _patchBrand(
                          (c) => c.copyWith(storeZalo: v.trim())),
                ),
              ),
            ],
            if (_enableOnline && url != null && url.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: SelectableText(
                  url,
                  style: TextStyle(color: SboxColors.slate800, fontSize: 13),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () async {
                              await Clipboard.setData(ClipboardData(text: url));
                              NotificationOverlayManager().showSuccess(
                                title: 'Đã chép',
                                message: tr('Link đặt online'),
                              );
                            },
                      icon: const Icon(Icons.copy, size: 18),
                      label: Text(tr('Sao chép link')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _printOnline,
                      icon: const Icon(Icons.print_outlined, size: 18),
                      label: Text(tr('In tem QR')),
                    ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _shareOnlinePdf,
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: Text(tr('Chia sẻ PDF')),
                    ),
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _setOnline(true, rotate: true),
                      child: Text(tr('Đổi mã QR')),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDisabled() {
    return SettingsAnchor('qrEnable', child: Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('Chưa bật QR order tại bàn'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 8),
            Text(
              tr(
                'In QR dán bàn: khách tự gọi món trên điện thoại, máy POS đọc loa khi có đơn, thanh toán tại quầy.',
              ),
              style: TextStyle(color: SboxColors.slate700, height: 1.4),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : () => _setEnabled(true),
              icon: const Icon(Icons.qr_code_2),
              label: Text(tr(_busy ? 'Đang bật…' : 'Bật QR order')),
            ),
          ],
        ),
      ),
    ));
  }

  /// Đang bật: công tắc tắt, quy tắc gọi món, nút in cả loạt rồi tới mã từng bàn ([_buildTableQrs]).
  Widget _buildEnabled() {
    Widget card(String anchor, Widget child) => SettingsAnchor(
          anchor,
          child: Material(color: Colors.white, borderRadius: BorderRadius.circular(14), child: child),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card(
          'qrEnable',
          SwitchListTile(
            title: Text(tr('QR order tại bàn'), style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Text(tr('Khách quét mã dán trên bàn để tự gọi món')),
            value: true,
            onChanged: _busy ? null : (_) => _confirmDisable(),
          ),
        ),
        const SizedBox(height: 12),
        Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          child: Column(
            children: [
              SettingsAnchor(
                'qrAutoPrint',
                child: SwitchListTile(
                  title: Text(tr('Tự in phiếu bếp')),
                  subtitle: Text(tr(_autoPrint
                      ? 'Khách gửi món là in phiếu bếp ngay ở máy in dùng chung'
                      : 'Tắt: thu ngân bấm Báo bếp để in thủ công')),
                  value: _autoPrint,
                  onChanged: _busy ? null : _setAutoPrint,
                ),
              ),
              SettingsAnchor(
                'qrConfirm',
                child: SwitchListTile(
                  title: Text(tr('Bật xác nhận order (QR)')),
                  subtitle: Text(tr(_requireOrderConfirmation
                      ? 'Món không in thẳng xuống bếp — có âm thanh + thông báo để thu ngân xác nhận (Báo bếp).'
                      : 'Mặc định tắt: không cần xác nhận — theo «Tự in phiếu bếp».')),
                  value: _requireOrderConfirmation,
                  onChanged: _busy ? null : (v) => _setLock(requireOrderConfirmation: v),
                ),
              ),
              SettingsAnchor(
                'qrRequireOpen',
                child: SwitchListTile(
                  title: Text(tr('Chỉ gọi món khi đã mở bàn')),
                  subtitle: Text(tr(
                      'Khóa mạnh nhất: khách ngoài quán quét QR cũ cũng không tự mở đơn. '
                      'Thu ngân mở bàn trên sơ đồ rồi khách mới đặt được.')),
                  value: _requireOpenSession,
                  onChanged: _busy ? null : (v) => _setLock(requireOpenSession: v),
                ),
              ),
              // SBOX POS iOS không có vùng chấm công và không dùng vị trí.
              if (!SboxAppVariant.iosPosApp)
                SettingsAnchor(
                  'qrGeofence',
                  child: SwitchListTile(
                    title: Text(tr('Chỉ gọi món trong phạm vi quán (GPS)')),
                    subtitle: Text(tr(_geoConfigured
                        ? 'Dùng vị trí chấm công của cửa hàng. Khách phải bật định vị trên điện thoại.'
                        : SboxAppVariant.standalonePos
                            ? 'Chưa có vị trí của quán. Thêm ở web sboxhrm.com: Thiết lập SBOX › Chấm công Mobile › Vị trí chấm công.'
                            : 'Chưa có vị trí của quán. Vào Thiết lập SBOX › Chấm công Mobile › Vị trí chấm công, thêm vòng 80–150 m quanh quán rồi bật lại.')),
                    value: _requireGeofence,
                    onChanged: _busy ? null : (v) => _setLock(requireGeofence: v),
                  ),
                ),
            ],
          ),
        ),
        if (_hasLanUrl) ...[
          const SizedBox(height: 12),
          Material(
            color: SboxColors.warningSoft,
            borderRadius: BorderRadius.circular(14),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '${tr('Link QR đang trỏ máy nội bộ / LAN. Khách dùng 4G sẽ không mở được menu. Cần trỏ về máy chủ công khai rồi in lại:')} '
                '${SboxEndpoints.publicSiteFor(ApiService.baseUrl)}',
                style: TextStyle(color: Colors.orange.shade900, height: 1.35),
              ),
            ),
          ),
        ],
        if (_tables.isNotEmpty) ...[
          const SizedBox(height: 12),
          SettingsAnchor(
            'qrTables',
            child: FilledButton.icon(
              onPressed: _busy ? null : _openPrintAllSheet,
              icon: const Icon(Icons.print_outlined),
              label: Text(tr('In tất cả QR (${_tables.length} bàn)')),
            ),
          ),
        ],
        const SizedBox(height: 12),
        _buildTableQrs(),
      ],
    );
  }

  /// Mã QR từng bàn: sao chép link, in lại một tem. Quán nhiều bàn thì gập sẵn, khỏi đẩy phần đặt hàng online xuống sâu.
  Widget _buildTableQrs() {
    if (_tables.isEmpty) {
      return Text(tr('Chưa có bàn — thêm bàn trong sơ đồ rồi quay lại.'),
          style: TextStyle(color: SboxColors.slate700));
    }
    final open = _tables.length <= 6;
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: ValueKey('qr-tables-$open'),
        initiallyExpanded: open,
        shape: const Border(),
        collapsedShape: const Border(),
        title: Text(tr('Mã QR từng bàn'), style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(_storeName.trim().isEmpty ? tr(kPosTableQrSboxIntro) : '$_storeName · ${tr(kPosTableQrSboxIntro)}'),
        children: [
          for (final t in _tables) ...[
            const Divider(height: 1),
            ListTile(
              title: Text(t.label, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(t.url, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: Wrap(
                spacing: 0,
                children: [
                  IconButton(
                    tooltip: tr('Sao chép link'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: t.url));
                      NotificationOverlayManager().showSuccess(
                        title: 'Đã chép',
                        message: t.label,
                      );
                    },
                    icon: const Icon(Icons.copy),
                  ),
                  IconButton(
                    tooltip: tr('In QR'),
                    onPressed: _busy ? null : () => _openSinglePrintSheet(t),
                    icon: const Icon(Icons.print_outlined),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _QrTable {
  const _QrTable({
    required this.id,
    required this.name,
    required this.url,
    this.areaName,
  });

  final String id;
  final String name;
  final String url;
  final String? areaName;

  String get label =>
      (areaName ?? '').isEmpty ? name : '$areaName · $name';

  factory _QrTable.fromJson(Map<String, dynamic> json) => _QrTable(
        id: (json['id'] ?? json['Id'] ?? '').toString(),
        name: (json['name'] ?? json['Name'] ?? '').toString(),
        url: (json['url'] ?? json['Url'] ?? '').toString(),
        areaName: (json['areaName'] ?? json['AreaName'])?.toString(),
      );
}
