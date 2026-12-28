import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../services/api_service.dart';
import '../sbox/sbox_ui.dart';
import '../settings/settings_page.dart';
import 'branch_choice_bar.dart';

/// Thẻ «Cảnh báo cho chủ»: báo khi hủy đơn đã thu tiền, hủy món đã báo bếp, giảm giá tay vượt ngưỡng, đóng ca thu ngân lệch
/// tiền. Có phần chung và phần riêng từng chi nhánh. Chỉ chủ đổi được, người khác xem. Bật / tắt và ngưỡng tự lưu.
/// Máy chủ chưa có API / không đủ quyền thì thẻ tự ẩn.
class PosOwnerAlertsCard extends StatefulWidget {
  const PosOwnerAlertsCard({super.key});

  @override
  State<PosOwnerAlertsCard> createState() => _PosOwnerAlertsCardState();
}

class _PosOwnerAlertsCardState extends State<PosOwnerAlertsCard> {
  final _api = ApiService();
  Map<String, dynamic>? _cfg;

  /// Chi nhánh đang xem; null = phần chung cho mọi chi nhánh.
  String? _branchId;
  Timer? _debounce;

  bool get _canEdit => _cfg?['canEdit'] != false;

  List<Map> get _branches => [for (final b in (_cfg?['branches'] as List?) ?? const []) if (b is Map) b];
  final _pctCtl = TextEditingController();
  final _amountCtl = TextEditingController();
  final _shiftCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      unawaited(_save(quiet: true));
    }
    _pctCtl.dispose();
    _amountCtl.dispose();
    _shiftCtl.dispose();
    super.dispose();
  }

  Future<void> _load() async => _show(await _api.getPosOwnerAlerts(branchId: _branchId));

  /// [fields] = false: đang gõ ngưỡng, không ghi lại ô nhập.
  void _show(Map<String, dynamic> r, {bool fields = true}) {
    if (!mounted || r['isSuccess'] != true || r['data'] is! Map) return;
    final cfg = Map<String, dynamic>.from(r['data'] as Map);
    if (fields) {
      _pctCtl.text = settingsNum(_num(cfg['discountPercent']));
      _amountCtl.text = settingsMoney(_num(cfg['discountAmount']));
      _shiftCtl.text = settingsMoney(_num(cfg['shiftDiffAmount']));
    }
    setState(() => _cfg = cfg);
  }

  /// Đổi chi nhánh: lưu nốt phần đang gõ của chi nhánh cũ rồi mới tải chi nhánh mới.
  Future<void> _pick(String? branchId) async {
    if (branchId == _branchId) return;
    if (_debounce?.isActive ?? false) {
      _debounce!.cancel();
      await _save();
      if (!mounted) return;
    }
    setState(() => _branchId = branchId);
    await _load();
  }

  Future<void> _reset() async {
    _debounce?.cancel();
    final r = await _api.resetPosOwnerAlerts(_branchId!);
    if (!mounted) return;
    r['isSuccess'] == true ? _show(r) : _failed(r);
  }

  static num _num(Object? v) => v is num ? v : num.tryParse('$v') ?? 0;

  void _set(String key, Object value, {bool rebuild = true}) {
    final cfg = _cfg;
    if (cfg == null) return;
    if (rebuild) {
      setState(() => cfg[key] = value);
    } else {
      cfg[key] = value;
    }
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 800), _save);
  }

  static const _fields = [
    'cancelPaid', 'kitchenVoid', 'bigDiscount', 'discountPercent', 'discountAmount', 'shiftDiff', 'shiftDiffAmount', //
  ];

  Future<void> _save({bool quiet = false}) async {
    final cfg = _cfg;
    if (cfg == null) return;
    final branchId = _branchId;
    final r = await _api.savePosOwnerAlerts({for (final k in _fields) k: cfg[k]}, branchId: branchId);
    if (quiet || !mounted) return;
    if (r['isSuccess'] != true) {
      _failed(r);
      await _load(); // trả công tắc về đúng như đang lưu
    } else if (branchId == _branchId && !(_debounce?.isActive ?? false)) {
      _show(r, fields: false);
    }
  }

  void _failed(Map<String, dynamic> r) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr(r['message']?.toString() ?? 'Không lưu được cảnh báo cho chủ')),
        behavior: SnackBarBehavior.floating,
      ));

  bool _on(String key) => _cfg?[key] != false;

  Widget _switch(String key) => Switch(value: _on(key), onChanged: _canEdit ? (v) => _set(key, v) : null);

  @override
  Widget build(BuildContext context) {
    if (_cfg == null) return const SizedBox.shrink();
    final branches = _branches;
    return SettingsSection(
      title: 'Cảnh báo cho chủ',
      subtitle: 'Gửi cho chủ, giám đốc và quản lý của chi nhánh đó (trừ người thao tác)',
      icon: Icons.shield_outlined,
      children: [
        if (!_canEdit) const SettingsNote('Chỉ chủ cửa hàng đổi được các cảnh báo này.', icon: Icons.lock_outline_rounded),
        if (branches.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: BranchChoiceBar(
              branches: [for (final b in branches) (id: '${b['id']}', name: '${b['name'] ?? ''}'.trim())],
              value: _branchId,
              marked: {for (final b in branches) if (b['own'] == true) '${b['id']}'},
              onChanged: _pick,
            ),
          ),
          if (_branchId != null) _branchState(),
        ],
        SettingsTile(
          label: 'Hủy đơn đã thu tiền',
          help: 'Báo ngay khi một hóa đơn đã thanh toán bị hủy',
          control: _switch('cancelPaid'),
        ),
        SettingsTile(
          label: 'Hủy món đã báo bếp',
          help: 'Món đã gửi bếp bị hủy / giảm số lượng',
          control: _switch('kitchenVoid'),
        ),
        SettingsTile(
          label: 'Giảm giá lớn',
          help: 'Giảm giá tay (không tính khuyến mãi tự động) từ ngưỡng % hoặc số tiền dưới đây',
          control: _switch('bigDiscount'),
        ),
        if (_on('bigDiscount')) ...[
          SettingsTile(
            label: 'Từ % tiền hàng',
            control: SettingsPercentField(
              controller: _pctCtl,
              enabled: _canEdit,
              onChanged: (v) {
                if (v != null) _set('discountPercent', v, rebuild: false);
              },
            ),
          ),
          SettingsTile(
            label: 'Hoặc từ số tiền',
            control: SettingsMoneyField(
              controller: _amountCtl,
              enabled: _canEdit,
              onChanged: (v) => _set('discountAmount', v, rebuild: false),
            ),
          ),
        ],
        SettingsTile(
          label: 'Đóng ca lệch tiền',
          help: 'Tiền mặt đếm được khác số phải có khi đóng ca thu ngân',
          control: _switch('shiftDiff'),
        ),
        if (_on('shiftDiff'))
          SettingsTile(
            label: 'Lệch từ',
            divider: false,
            control: SettingsMoneyField(
              controller: _shiftCtl,
              enabled: _canEdit,
              onChanged: (v) => _set('shiftDiffAmount', v, rebuild: false),
            ),
          ),
      ],
    );
  }

  /// Chi nhánh đang theo phần chung hay đã đặt riêng, kèm nút quay về phần chung.
  Widget _branchState() {
    final own = _cfg?['inherited'] == false;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(children: [
        Expanded(
          child: Text(
            tr(own ? 'Chi nhánh này đang đặt riêng' : 'Đang theo phần «Mọi chi nhánh» — đổi ở đây là đặt riêng cho chi nhánh này'),
            style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500),
          ),
        ),
        if (own && _canEdit) TextButton(onPressed: _reset, child: Text(tr('Bỏ đặt riêng'))),
      ]),
    );
  }
}
