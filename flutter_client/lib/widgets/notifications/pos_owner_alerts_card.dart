import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../services/api_service.dart';
import '../settings/settings_page.dart';

/// Thẻ «Cảnh báo cho chủ» (cấp cửa hàng, cần quyền sửa Thiết lập SBOX): chủ / quản lý nhận thông báo khi
/// hủy đơn đã thu tiền, hủy món đã báo bếp, giảm giá tay vượt ngưỡng, đóng ca thu ngân lệch tiền.
/// Bật / tắt và ngưỡng tự lưu. Máy chủ chưa có API / không đủ quyền thì thẻ tự ẩn.
class PosOwnerAlertsCard extends StatefulWidget {
  const PosOwnerAlertsCard({super.key});

  @override
  State<PosOwnerAlertsCard> createState() => _PosOwnerAlertsCardState();
}

class _PosOwnerAlertsCardState extends State<PosOwnerAlertsCard> {
  final _api = ApiService();
  Map<String, dynamic>? _cfg;
  Timer? _debounce;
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

  Future<void> _load() async {
    final r = await _api.getPosOwnerAlerts();
    if (!mounted || r['isSuccess'] != true || r['data'] is! Map) return;
    final cfg = Map<String, dynamic>.from(r['data'] as Map);
    _pctCtl.text = settingsNum(_num(cfg['discountPercent']));
    _amountCtl.text = settingsMoney(_num(cfg['discountAmount']));
    _shiftCtl.text = settingsMoney(_num(cfg['shiftDiffAmount']));
    setState(() => _cfg = cfg);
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

  Future<void> _save({bool quiet = false}) async {
    final cfg = _cfg;
    if (cfg == null) return;
    final r = await _api.savePosOwnerAlerts(cfg);
    if (quiet || !mounted) return;
    if (r['isSuccess'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr(r['message']?.toString() ?? 'Không lưu được cảnh báo cho chủ')),
        behavior: SnackBarBehavior.floating,
      ));
    }
  }

  bool _on(String key) => _cfg?[key] != false;

  @override
  Widget build(BuildContext context) {
    if (_cfg == null) return const SizedBox.shrink();
    return SettingsSection(
      title: 'Cảnh báo cho chủ',
      subtitle: 'Áp dụng cả cửa hàng — gửi cho chủ và quản lý (trừ người thao tác)',
      icon: Icons.shield_outlined,
      children: [
        SettingsTile(
          label: 'Hủy đơn đã thu tiền',
          help: 'Báo ngay khi một hóa đơn đã thanh toán bị hủy',
          control: Switch(value: _on('cancelPaid'), onChanged: (v) => _set('cancelPaid', v)),
        ),
        SettingsTile(
          label: 'Hủy món đã báo bếp',
          help: 'Món đã gửi bếp bị hủy / giảm số lượng',
          control: Switch(value: _on('kitchenVoid'), onChanged: (v) => _set('kitchenVoid', v)),
        ),
        SettingsTile(
          label: 'Giảm giá lớn',
          help: 'Giảm giá tay (không tính khuyến mãi tự động) từ ngưỡng % hoặc số tiền dưới đây',
          control: Switch(value: _on('bigDiscount'), onChanged: (v) => _set('bigDiscount', v)),
        ),
        if (_on('bigDiscount')) ...[
          SettingsTile(
            label: 'Từ % tiền hàng',
            control: SettingsPercentField(
              controller: _pctCtl,
              onChanged: (v) {
                if (v != null) _set('discountPercent', v, rebuild: false);
              },
            ),
          ),
          SettingsTile(
            label: 'Hoặc từ số tiền',
            control: SettingsMoneyField(
              controller: _amountCtl,
              onChanged: (v) => _set('discountAmount', v, rebuild: false),
            ),
          ),
        ],
        SettingsTile(
          label: 'Đóng ca lệch tiền',
          help: 'Tiền mặt đếm được khác số phải có khi đóng ca thu ngân',
          control: Switch(value: _on('shiftDiff'), onChanged: (v) => _set('shiftDiff', v)),
        ),
        if (_on('shiftDiff'))
          SettingsTile(
            label: 'Lệch từ',
            divider: false,
            control: SettingsMoneyField(
              controller: _shiftCtl,
              onChanged: (v) => _set('shiftDiffAmount', v, rebuild: false),
            ),
          ),
      ],
    );
  }
}
