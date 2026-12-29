import '../../widgets/sbox/sbox_ui.dart';
import 'dart:async';

import '../../config/sbox_app_variant.dart';
import '../../utils/pos_scale_barcode.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pos_product.dart';
import '../../models/pos_sell_industry.dart';
import '../../models/qr_order_lock_config.dart';
import '../../services/api_service.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../widgets/notification_overlay.dart';
import '../../utils/pos_debt_policy.dart';
import '../../widgets/pos/pos_scale_device_ui.dart';
import '../../widgets/pos/pos_numeric_keypad.dart';
import '../../widgets/pos/pos_sell_category_layout_setting.dart';
import '../../widgets/pos/pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../models/pos_after_bill_approval_config.dart';
/// Thiết lập hồ sơ ngành / tài nguyên (tách khỏi màn phụ & hủy-trả).
///
/// [section]: `profile` | `resources` | `all` (legacy).
class PosSellIndustrySettingsScreen extends StatefulWidget {
  const PosSellIndustrySettingsScreen({
    super.key,
    this.embeddedInSettings = false,
    this.section = 'all',
  });

  final bool embeddedInSettings;
  /// `profile` | `resources` | `all`
  final String section;

  @override
  State<PosSellIndustrySettingsScreen> createState() =>
      _PosSellIndustrySettingsScreenState();
}

class _PosSellIndustrySettingsScreenState
    extends State<PosSellIndustrySettingsScreen> {
  late final PosSellSettingsHelper _helper =
      PosSellSettingsHelper(ApiService());
  PosStoreSellSettingsDto? _settings;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  List<PosProduct> _timedProducts = [];

  /// SP tính giờ mặc định đang lưu nhưng không có trong danh sách: tên (còn bán, ngoài 200 dịch vụ đầu) hoặc
  /// null = đã bị xóa / không còn tính giờ. Trước đây ô chọn hiện im «Không tự thêm» dù máy chủ vẫn giữ id.
  String? _hourlyOutsideId;
  String? _hourlyOutsideName;

  bool get _showProfile =>
      widget.section == 'all' || widget.section == 'profile';
  bool get _showResources =>
      widget.section == 'all' || widget.section == 'resources';

  String get _title {
    final noun = _settings?.sellProfile.resourceNoun;
    return switch (widget.section) {
      'profile' => 'Ngành hàng & cách bán',
      'resources' => (noun != null && noun.isNotEmpty)
          ? '${noun[0].toUpperCase()}${noun.substring(1)} / tạm tính'
          : 'Tạm tính & tồn kho',
      _ => 'Ngành hàng & cách bán',
    };
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _loadTimedProducts() async {
    final res = await ApiService().getPosProducts(
      productType: PosProductType.service,
      pageSize: 200,
      sortBy: PosProductSortBy.name,
      sortDesc: false,
    );
    if (!mounted) return;
    final raw = res['data'];
    final items = raw is Map
        ? (raw['items'] ?? raw['Items'])
        : raw is List
            ? raw
            : null;
    final list = <PosProduct>[];
    if (items is List) {
      for (final e in items) {
        if (e is! Map) continue;
        final p = PosProduct.fromJson(Map<String, dynamic>.from(e));
        if (p.isTimedService) list.add(p);
      }
    }
    setState(() => _timedProducts = list);
    await _resolveHourlyOutsideList();
  }

  Future<void> _resolveHourlyOutsideList() async {
    final id = _settings?.defaultHourlyProductId;
    if (id == null || id.isEmpty || _timedProducts.any((p) => p.id == id)) {
      if (_hourlyOutsideId != null && mounted) setState(() => _hourlyOutsideId = null);
      return;
    }
    String? name;
    final res = await ApiService().getPosProduct(id);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final p = PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map));
      if (p.isTimedService) name = p.name;
    }
    if (!mounted) return;
    setState(() {
      _hourlyOutsideId = id;
      _hourlyOutsideName = name;
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await _helper.load();
    if (!mounted) return;
    setState(() {
      _settings = r.settings;
      _error = r.error;
      _loading = false;
    });
    if (_showResources) unawaited(_loadTimedProducts());
  }

  Future<void> _save({
    required bool applyDefaults,
    bool quiet = false,
  }) async {
    final s = _settings;
    if (s == null || _saving) return;
    setState(() => _saving = true);
    final r = await _helper.save(s, applyDefaults: applyDefaults);
    if (!mounted) return;
    setState(() => _saving = false);
    if (r.settings != null) {
      setState(() => _settings = r.settings);
      if (!quiet) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã lưu',
          message: tr('Ngành hàng: ${_settings!.sellProfile.label}'),
        );
      }
    } else {
      NotificationOverlayManager().showError(
        title: r.status == 403 ? 'Không có quyền' : 'Lỗi',
        // Máy chủ nói rõ nhóm thiết lập bị chặn («…không có quyền sửa thuế…») — hiện nguyên câu đó.
        message: (r.error ?? '').trim().isNotEmpty
            ? r.error!
            : r.status == 403
                ? 'Tài khoản không có quyền sửa bán hàng / hàng hóa.'
                : 'Không lưu được',
      );
      await _load();
    }
  }

  Future<void> _onProfileChanged(PosSellProfile? v) async {
    if (v == null || _settings == null) return;
    final prev = _settings!;
    if (prev.sellProfile == v) return;

    final next = prev.withProfileDefaults(v);
    final disablingResources = prev.enableResources && !next.enableResources;
    if (disablingResources) {
      final openRes = await ApiService().getPosOpenResourceSessions();
      if (!mounted) return;
      final list = openRes['data'] is List ? openRes['data'] as List : const [];
      if (list.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr(
                'Còn ${_resourceOpenLabel(prev.sellProfile, list.length)} đang mở')),
            content: Text(tr(
              'Còn ${_resourceOpenLabel(prev.sellProfile, list.length)} đang mở. '
              'Thanh toán hoặc đóng trước khi đổi sang «${v.label}».',
            )),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('Đã hiểu')),
              ),
            ],
          ),
        );
        setState(() {}); // giữ dropdown giá trị cũ
        return;
      }
    }

    // Chức năng đang có dữ liệu (khách còn buổi, dịch vụ tính giờ, bếp đang dùng…) — máy chủ tự giữ, còn lại cảnh báo.
    final impactRes = await ApiService().getPosProfileChangeImpact(v.apiValue);
    if (!mounted) return;
    final impact = (impactRes['data'] is List ? impactRes['data'] as List : const [])
        .whereType<Map>()
        .toList();
    final kept = impact.where((e) => e['kept'] == true).toList();
    final warned = impact.where((e) => e['kept'] != true).toList();
    String line(Map e) => '• ${tr('${e['label'] ?? ''}')}: ${tr('${e['detail'] ?? ''}')}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đổi ngành hàng?')),
        content: SingleChildScrollView(
          child: Text([
            tr('Chuyển sang «${v.label}» sẽ áp cấu hình mặc định:\n${v.description}\n\nCác tùy chọn bạn đã tự chỉnh (tạm tính, khóa đơn nhiều máy, hỏi số khách…) được giữ nguyên.'),
            if (kept.isNotEmpty)
              '\n${tr('Vẫn giữ vì đang có dữ liệu:')}\n${kept.map(line).join('\n')}',
            if (warned.isNotEmpty)
              '\n${tr('Sẽ tắt:')}\n${warned.map(line).join('\n')}',
          ].join('\n')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Đổi ngành')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) {
      setState(() {});
      return;
    }

    setState(() => _settings = next);
    await _save(applyDefaults: true);
  }

  String _resourceOpenLabel(PosSellProfile profile, int count) {
    final noun = profile.resourceNoun;
    if (noun.isEmpty) return '$count phiên';
    return '$count $noun';
  }

  Future<void> _patchAndSave(
    PosStoreSellSettingsDto Function(PosStoreSellSettingsDto) patch,
  ) async {
    final s = _settings;
    if (s == null) return;
    final next = patch(s);
    if (s.enableResources && !next.enableResources) {
      final openRes = await ApiService().getPosOpenResourceSessions();
      if (!mounted) return;
      final list = openRes['data'] is List ? openRes['data'] as List : const [];
      if (list.isNotEmpty) {
        NotificationOverlayManager().showError(
          title: 'Còn phiên đang mở',
          message: tr(
            'Còn ${_resourceOpenLabel(s.sellProfile, list.length)} đang mở. '
            'Đóng trước khi tắt tài nguyên phục vụ.',
          ),
        );
        setState(() {});
        return;
      }
    }
    setState(() => _settings = next);
    await _save(applyDefaults: false, quiet: true);
  }

  @override
  Widget build(BuildContext context) {
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? SboxEmptyState(
                icon: Icons.cloud_off_rounded,
                title: 'Không tải được thiết lập',
                message: _error,
                action: SboxButton.secondary(label: 'Thử lại', icon: Icons.refresh_rounded, onPressed: _load),
              )
            : _buildForm();

    // Điện thoại trong Thiết lập SBOX: tên đã ở thanh trên — không lặp; chỉ vạch tiến độ khi đang lưu.
    if (widget.embeddedInSettings && MediaQuery.sizeOf(context).width < 640) {
      return ColoredBox(
        color: PosTheme.background,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_saving) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: body),
        ]),
      );
    }

    if (widget.embeddedInSettings) {
      return ColoredBox(
        color: PosTheme.background,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Colors.white,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(tr(_title),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          )),
                    ),
                    if (_saving)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(child: body),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr(_title)),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        actions: [
          if (_saving)
            Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: SboxColors.appBarFg(SboxColors.primary),
                  ),
                ),
              ),
            ),
        ],
      ),
      body: body,
    );
  }

  /// Khách sạn: giờ nhận / trả phòng, trả muộn ½ đêm, ân hạn — lưu ExtraJson.hotel.
  Widget _hotelPolicyCard(PosStoreSellSettingsDto s) {
    final h = PosHotelStayPolicy.forStore(s.sellProfile == PosSellProfile.hotel, s.extraJson);
    void save(PosHotelStayPolicy next) => _patchAndSave(
        (cur) => cur.copyWith(extraJson: next.mergeIntoExtraJson(cur.extraJson)));
    Future<void> pick(int current, void Function(int) onPicked) async {
      final t = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: current ~/ 60, minute: current % 60),
      );
      if (t != null) onPicked(t.hour * 60 + t.minute);
    }

    Widget timeTile(String label, int minute, void Function(int) onPicked) => ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(tr(label)),
          trailing: OutlinedButton(
            onPressed: _saving ? null : () => pick(minute, onPicked),
            child: Text(PosHotelStayPolicy.fmt(minute)),
          ),
        );

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Tính tiền phòng theo đêm')),
              subtitle: Text(tr(
                  'Theo giờ nhận / trả phòng. Tắt = tính theo khối 24 giờ kể từ lúc nhận.')),
              value: h.nightMode,
              onChanged: _saving ? null : (v) => save(h.copyWith(nightMode: v)),
            ),
            if (h.nightMode) ...[
              timeTile('Giờ nhận phòng', h.checkInMinute,
                  (m) => save(h.copyWith(checkInMinute: m))),
              timeTile('Giờ trả phòng', h.checkOutMinute,
                  (m) => save(h.copyWith(checkOutMinute: m))),
              timeTile('Trả muộn tính ½ đêm đến', h.lateHalfUntilMinute,
                  (m) => save(h.copyWith(lateHalfUntilMinute: m))),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Ân hạn (phút)')),
                trailing: DropdownButton<int>(
                  value: const [0, 15, 30, 45, 60].contains(h.graceMinutes) ? h.graceMinutes : 30,
                  items: [
                    for (final g in const [0, 15, 30, 45, 60])
                      DropdownMenuItem(value: g, child: Text('$g')),
                  ],
                  onChanged: _saving ? null : (g) => save(h.copyWith(graceMinutes: g)),
                ),
              ),
              Text(
                tr('Đến trước ${PosHotelStayPolicy.fmt(h.earlyHalfFromMinute)} tính đêm hôm trước; '
                    'đến sớm trước giờ nhận +½ đêm; trả sau giờ trả đến '
                    '${PosHotelStayPolicy.fmt(h.lateHalfUntilMinute)} +½ đêm, sau đó +1 đêm.'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate700),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Công nợ khách: hạn mức mặc định, hạn thanh toán, chặn hay chỉ cảnh báo khi bán nợ (ExtraJson.debt).
  Widget _debtPolicyCard(PosStoreSellSettingsDto s) {
    final p = PosDebtPolicy.parse(s.extraJson);
    void save(PosDebtPolicy next) =>
        _patchAndSave((cur) => cur.copyWith(extraJson: next.mergeIntoExtraJson(cur.extraJson)));
    final money = NumberFormat('#,##0', 'vi_VN');
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Công nợ khách hàng'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          Text(tr('Áp cho khách chưa đặt hạn mức / hạn riêng (hồ sơ khách). Màn bán nhắc nợ khi chọn khách.'),
              style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              // Máy cảm ứng: bàn phím số của app như các ô tiền khác (trước mở bàn phím hệ thống, gõ không có
              // dấu chấm nghìn). Chọn số trên bàn phím là lưu luôn; máy có bàn phím cứng vẫn gõ + Enter.
              child: _DebtLimitField(
                key: ValueKey('debt-limit-${p.defaultLimit}'),
                initialText: p.defaultLimit == null ? '' : money.format(p.defaultLimit),
                onSave: (v) {
                  final n = double.tryParse(v.replaceAll('.', '').replaceAll(',', '').trim());
                  save(n == null || n <= 0 ? p.copyWith(clearLimit: true) : p.copyWith(defaultLimit: n));
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextFormField(
                key: ValueKey('debt-term-${p.termDays}'),
                initialValue: p.termDays > 0 ? '${p.termDays}' : '',
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: tr('Hạn thanh toán (ngày)'),
                  hintText: tr('Trống = không theo dõi'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onFieldSubmitted: (v) => save(p.copyWith(termDays: int.tryParse(v.trim()) ?? 0)),
              ),
            ),
          ]),
          Text(tr('Nhập xong bấm Enter để lưu.'), style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Chặn bán nợ khi vượt hạn mức')),
            subtitle: Text(tr('Tắt: chỉ cảnh báo, thu ngân xác nhận vẫn ghi nợ.')),
            value: p.blockOverLimit,
            onChanged: _saving ? null : (v) => save(p.copyWith(blockOverLimit: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Chặn bán nợ thêm khi có đơn quá hạn')),
            subtitle: Text(tr('Đơn nợ lâu hơn hạn thanh toán. Tắt: chỉ cảnh báo.')),
            value: p.blockOverdue,
            onChanged: _saving || p.termDays <= 0 ? null : (v) => save(p.copyWith(blockOverdue: v)),
          ),
        ]),
      ),
    );
  }

  /// Cân điện tử nối thẳng máy này (cổng COM / USB) — cấu hình riêng từng máy, không lưu lên cửa hàng.
  Widget _scaleDeviceCard() {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
        title: Text(tr('Cân điện tử nối máy này')),
        subtitle: Text(tr('Đọc khối lượng trực tiếp từ cân (RS232 / USB) cho «Cân & in tem» và màn Bán hàng. '
            'App Windows, máy Android có cổng USB (cáp USB-Serial), hoặc Chrome / Edge trên máy tính.')),
        trailing: const PosScaleWeightBadge(dense: true),
        onTap: () => showPosScaleDeviceDialog(context),
      ),
    );
  }

  /// Mã vạch cân điện tử (EAN-13 đầu 20–29) — lưu ExtraJson.scale.
  Widget _scaleBarcodeCard(PosStoreSellSettingsDto s) {
    final c = PosScaleBarcodeConfig.parse(s.extraJson);
    void save(PosScaleBarcodeConfig next) => _patchAndSave(
        (cur) => cur.copyWith(extraJson: next.mergeIntoExtraJson(cur.extraJson)));
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Đọc mã vạch cân điện tử')),
              subtitle: Text(tr(
                  'Hàng cân (thịt, rau, bánh…): quét mã in từ cân → tự thêm đúng trọng lượng / tiền.')),
              value: c.enabled,
              onChanged: _saving ? null : (v) => save(c.copyWith(enabled: v)),
            ),
            if (c.enabled) ...[
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Cân in')),
                trailing: DropdownButton<String>(
                  value: c.mode,
                  items: [
                    DropdownMenuItem(value: 'weight', child: Text(tr('Trọng lượng (gram)'))),
                    DropdownMenuItem(value: 'price', child: Text(tr('Thành tiền (đ)'))),
                  ],
                  onChanged: _saving ? null : (v) => save(c.copyWith(mode: v)),
                ),
              ),
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Số chữ số mã hàng (PLU)')),
                trailing: DropdownButton<int>(
                  value: c.pluDigits,
                  items: [for (final n in const [4, 5, 6]) DropdownMenuItem(value: n, child: Text('$n'))],
                  onChanged: _saving ? null : (v) => save(c.copyWith(pluDigits: v)),
                ),
              ),
              TextFormField(
                initialValue: c.prefixes.join(', '),
                decoration: InputDecoration(
                  labelText: tr('Đầu mã của cân'),
                  helperText: tr('Cách nhau dấu phẩy, vd 20, 21. Mã hàng trên cân = mã hàng / mã vạch trong phần mềm.'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
                onFieldSubmitted: (v) {
                  final prefixes = v
                      .split(RegExp(r'[,; ]+'))
                      .map((e) => e.trim())
                      .where((e) => RegExp(r'^\d{2}$').hasMatch(e))
                      .toList();
                  // Rỗng → tem vẫn in đầu 20 nhưng màn bán không đọc được tem nào.
                  if (prefixes.isEmpty) {
                    NotificationOverlayManager().showWarning(
                      title: 'Đầu mã không hợp lệ',
                      message: tr('Nhập ít nhất một đầu mã 2 số (vd 20, 21) — chưa lưu.'),
                    );
                    return;
                  }
                  save(c.copyWith(prefixes: prefixes));
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildForm() {
    final s = _settings!;
    // 25+ công tắc gom thành nhóm thu gọn được (Bán hàng · Bếp & phục vụ · Tiền & ca · Kho · Nâng cao).
    // Chỉ đổi cách bày — khóa thiết lập, điều kiện hiện / khóa từng công tắc giữ nguyên.
    final sell = <Widget>[
      if (_showProfile) ...[
          Text(tr('Chế độ bán mặc định'),
              style:
                  const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            // Chữ dài («Bán thường — hóa đơn đủ thông tin») tràn ô trên điện thoại nếu không giãn hết bề ngang.
            isExpanded: true,
            value:
                const {'quick', 'normal', 'delivery'}.contains(s.defaultSellMode)
                    ? s.defaultSellMode
                    : 'quick',
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              DropdownMenuItem(
                value: 'quick',
                child: Text(tr('Bán nhanh — quét mã, thanh toán ngay')),
              ),
              DropdownMenuItem(
                value: 'normal',
                child: Text(tr('Bán thường — hóa đơn đủ thông tin')),
              ),
              DropdownMenuItem(
                value: 'delivery',
                child: Text(tr('Giao hàng — địa chỉ, phí ship')),
              ),
            ],
            onChanged: _saving
                ? null
                : (v) {
                    if (v == null) return;
                    _patchAndSave((cur) => cur.copyWith(defaultSellMode: v));
                  },
          ),
          const SizedBox(height: 8),
          // Lưu riêng từng máy, không theo cửa hàng.
          const PosSellCategoryLayoutSetting(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Cho phép sửa thời gian bán hàng')),
            subtitle: Text(tr(
                'Bật: thu ngân chọn ngày/giờ trên màn thanh toán. Tắt: đơn luôn ghi thời điểm thực tế.')),
            value: s.allowEditSaleTime,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave((cur) => cur.copyWith(
                      extraJson: PosStoreSellSettingsDto.mergeAllowEditSaleTime(
                          cur.extraJson, v),
                    )),
          ),
      ],
      if (_showResources) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Cho phép tạm tính')),
            subtitle: Text([
              tr(s.sellProfile.usesFloorPlan
                  ? 'Hiện nút Tạm tính lúc thanh toán — đánh dấu ${s.sellProfile.resourceNoun} và in hóa đơn tạm'
                  : 'Hiện nút Tạm tính lúc thanh toán — in chưa thu tiền'),
              // Công tắc này là của cả cửa hàng; ai được in thì theo vai trò — chủ quán hay tìm chỗ đó ở đây.
              if (s.allowProvisionalBill)
                tr('Chọn ai được in: trang «Phân quyền», dòng «In tạm tính» của từng vai trò.'),
            ].join('\n')),
            value: s.allowProvisionalBill,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(allowProvisionalBill: v)),
          ),
          // Chỉ hiện khi đang cho phép tạm tính — tắt tạm tính thì tùy chọn này không có tác dụng.
          if (s.allowProvisionalBill)
            Padding(
              padding: const EdgeInsets.only(left: 16),
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.admin_panel_settings_outlined),
                title: Text(tr('Sau tạm tính: cần quản lý duyệt')),
                subtitle: Text(tr(
                    'Khách đã nhận phiếu tạm tính thì nhân viên không tự hủy món, hủy / xóa đơn hay thu ít hơn số trên phiếu — chủ / quản lý nhập mật khẩu trên máy để duyệt. Chống «đá món, đá bill».')),
                value: PosAfterBillApprovalConfig.enabledIn(s.extraJson),
                onChanged: _saving
                    ? null
                    : (v) => _patchAndSave((cur) => cur.copyWith(
                        extraJson: PosAfterBillApprovalConfig.merge(cur.extraJson, v))),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Hoa hồng nhân viên')),
            subtitle: Text(tr(
                'Khi bán combo / dịch vụ: chọn NV làm từng phần (cắt, gội, massage, SP bán kèm) để tính hoa hồng')),
            value: s.enableStaffCommission,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableStaffCommission: v)),
          ),
          if (s.enableStaffCommission)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Bắt buộc chọn NV trên dịch vụ')),
              subtitle: Text(tr(
                  'Không thanh toán nếu dịch vụ hoặc thành phần dịch vụ trong combo chưa có NV')),
              value: s.requireStaffOnService,
              onChanged: _saving
                  ? null
                  : (v) => _patchAndSave(
                      (cur) => cur.copyWith(requireStaffOnService: v)),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Gói buổi / liệu trình / thẻ tập')),
            subtitle: Text(tr(
                'Salon, spa, gym: bán gói cộng buổi, check-in trừ buổi, hạn dùng theo ngày')),
            value: s.enableSessionPacks,
            // Mọi ngành bật / tắt được: quán F&B, bán lẻ cũng bán thẻ trả trước; ngành cũ còn khách dư buổi.
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableSessionPacks: v)),
          ),
      ],
    ];
    final kitchen = <Widget>[
      if (_showProfile) ...[
          InputDecorator(
            decoration: PosTheme.inputDecoration(label: 'Nút dưới hóa đơn'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                isExpanded: true,
                isDense: true,
                value: s.invoiceActionButton,
                items: [
                  DropdownMenuItem(
                    value: 'auto',
                    child: Text(tr(s.sellProfile.usesKitchenNotify
                        ? 'Theo ngành — Báo chế biến'
                        : s.sellProfile.usesWarehouseSlip
                            ? 'Theo ngành — Báo kho'
                            : 'Theo ngành — không hiện')),
                  ),
                  DropdownMenuItem(value: 'kitchen', child: Text(tr('Báo chế biến (gửi bếp / bar, chia phiên order)'))),
                  DropdownMenuItem(value: 'warehouse', child: Text(tr('Báo kho (phiếu xuất kho)'))),
                  DropdownMenuItem(value: 'none', child: Text(tr('Không hiện'))),
                ],
                onChanged: _saving
                    ? null
                    : (v) {
                        if (v == null) return;
                        _patchAndSave((cur) => cur.copyWith(
                              extraJson: PosStoreSellSettingsDto.mergeInvoiceActionButton(cur.extraJson, v),
                            ));
                      },
              ),
            ),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Khóa đơn tạm đa máy')),
            subtitle: Text(tr(
                'Bật: máy đang mở đơn tạm giữ khóa — máy khác phải «Nhận bàn» mới sửa. '
                'Tắt: nhiều máy cùng sửa draft (dễ xung đột). Khuyến nghị bật khi ≥2 máy POS.')),
            value: s.enableMultiDeviceDraftLock,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableMultiDeviceDraftLock: v)),
          ),
      ],
      if (_showResources) ...[
          Text(
            tr(s.sellProfile.usesFloorPlan
                ? 'Công tắc tự lưu khi đổi. Thuật ngữ theo ngành: ${s.sellProfile.resourceNoun}.'
                : 'Bán lẻ / gym không dùng sơ đồ. Bật tạm tính để in hóa đơn chưa thu tiền.'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(s.sellProfile.floorTabLabel.isEmpty
                ? 'Sơ đồ'
                : s.sellProfile.floorTabLabel)),
            subtitle: Text(tr(s.sellProfile.usesFloorPlan
                ? 'Hiện tab sơ đồ trên màn bán'
                : 'Không dùng với bán lẻ / gym')),
            value: s.showFloorPlan,
            onChanged: _saving || !s.sellProfile.usesFloorPlan
                ? null
                : (v) =>
                    _patchAndSave((cur) => cur.copyWith(showFloorPlan: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(s.sellProfile.resourceNoun.isEmpty
                ? 'Bật tài nguyên phục vụ'
                : 'Bật ${s.sellProfile.resourceNoun} phục vụ')),
            value: s.enableResources,
            onChanged: _saving || !s.sellProfile.usesFloorPlan
                ? null
                : (v) =>
                    _patchAndSave((cur) => cur.copyWith(enableResources: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(s.sellProfile.resourceNoun.isEmpty
                ? 'Bắt buộc chọn tài nguyên khi bán'
                : 'Bắt buộc chọn ${s.sellProfile.resourceNoun} khi bán')),
            value: s.requireResourceOnSale,
            onChanged: _saving || !s.enableResources
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(requireResourceOnSale: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(s.sellProfile.resourceNoun.isEmpty
                ? 'Hỏi số khách khi mở phiên'
                : 'Hỏi số khách khi mở ${s.sellProfile.resourceNoun}')),
            subtitle: Text(tr(
                'Bật thì hiện hộp nhập số khách khi mở trống. Tắt: mở thẳng (mặc định 1 khách).')),
            value: s.promptGuestCountOnOpen,
            onChanged: _saving || !s.enableResources
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(promptGuestCountOnOpen: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Dịch vụ tính giờ / block / ngày')),
            subtitle: Text(tr(
                'Karaoke, bi-a, khách sạn: phí mở phòng + nhảy tiền theo block phút hoặc theo ngày')),
            value: s.enableHourlyBilling,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableHourlyBilling: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Tự bắt đầu tính giờ khi chọn món')),
            subtitle: Text(tr(
                'Bật: chọn món tính giờ (giờ bi-a, giờ phòng…) là đồng hồ chạy ngay. '
                'Tắt: dòng hiện «Chưa tính giờ», thu ngân bấm «Bắt đầu» khi khách bắt đầu dùng.')),
            value: s.autoStartTimedOnPick,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave((cur) => cur.copyWith(
                      extraJson: PosStoreSellSettingsDto.mergeAutoStartTimedOnPick(
                          cur.extraJson, v),
                    )),
          ),
          if (s.enableHourlyBilling) ...[
            const SizedBox(height: 4),
            DropdownButtonFormField<String?>(
              value: () {
                final id = s.defaultHourlyProductId;
                if (id == null || id.isEmpty) return null;
                if (_timedProducts.any((p) => p.id == id)) return id;
                if (_hourlyOutsideId == id) return id;
                return null;
              }(),
              decoration: InputDecoration(
                labelText: tr(s.sellProfile.resourceNoun.isEmpty
                    ? 'SP tính giờ mặc định khi mở phiên'
                    : 'SP tính giờ mặc định khi mở ${s.sellProfile.resourceNoun}'),
                helperText: tr(
                    'Tự thêm vào đơn trống. Có thể ghi đè từng ${s.sellProfile.resourceNoun.isEmpty ? 'tài nguyên' : s.sellProfile.resourceNoun}.'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(tr('— Không tự thêm —')),
                ),
                ..._timedProducts.map(
                  (p) => DropdownMenuItem<String?>(
                    value: p.id,
                    child: Text(p.name, overflow: TextOverflow.ellipsis),
                  ),
                ),
                if (_hourlyOutsideId != null &&
                    _hourlyOutsideId == s.defaultHourlyProductId &&
                    !_timedProducts.any((p) => p.id == _hourlyOutsideId))
                  DropdownMenuItem<String?>(
                    value: _hourlyOutsideId,
                    child: _hourlyOutsideName != null
                        ? Text(_hourlyOutsideName!, overflow: TextOverflow.ellipsis)
                        : Text(
                            tr('SP đã bị xóa — chọn SP khác'),
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.red),
                          ),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (v) => _patchAndSave((cur) => v == null
                      ? cur.copyWith(clearDefaultHourlyProductId: true)
                      : cur.copyWith(defaultHourlyProductId: v)),
            ),
            const SizedBox(height: 8),
          ],
          // Khách sạn, hoặc ngành khác đã lưu quy tắc nhận / trả phòng / còn dịch vụ thuê theo ngày (nhà nghỉ,
          // khách sạn đổi ngành) — trước đây chỉ khách sạn thấy thẻ này, ngành khác không chỉnh được giờ nhận / trả.
          if (s.sellProfile == PosSellProfile.hotel ||
              PosHotelStayPolicy.hasSection(s.extraJson) ||
              PosSellSettingsHelper.usageHas('dayProducts'))
            _hotelPolicyCard(s),
          // QR gọi món / phiếu bếp là nghiệp vụ F&B — salon, gym… ẩn (trừ khi lỡ bật, để còn tắt được).
          if (s.sellProfile.usesKitchenNotify || s.enableQrTableOrder) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('QR order tại bàn')),
            subtitle: Text(tr(
                'Tắt mặc định. Bật thì khách quét QR trên bàn để gọi món; '
                'phiếu bếp in qua Agent, thanh toán vẫn tại quầy.')),
            value: s.enableQrTableOrder,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableQrTableOrder: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Tự in phiếu bếp khi khách đặt QR')),
            subtitle: Text(tr(
                'Bật: khách gửi món là in phiếu qua Agent. '
                'Tắt: ghi món vào bàn, thu ngân bấm Báo bếp để in.')),
            value: s.enableQrOrderAutoPrint,
            onChanged: _saving || !s.enableQrTableOrder
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableQrOrderAutoPrint: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('QR: chỉ gọi món khi đã mở bàn')),
            subtitle: Text(tr(
                'Không cho khách ngoài quán tự mở đơn từ tem QR. '
                'Thu ngân mở bàn rồi khách mới đặt được.')),
            value: QrOrderLockConfig.fromExtraJson(s.extraJson)
                .requireOpenSession,
            onChanged: _saving || !s.enableQrTableOrder
                ? null
                : (v) => _patchAndSave((cur) {
                      final next =
                          QrOrderLockConfig.fromExtraJson(cur.extraJson)
                              .copyWith(requireOpenSession: v);
                      return cur.copyWith(
                        extraJson: next.mergeIntoExtraJson(cur.extraJson),
                      );
                    }),
          ),
          // SBOX POS iOS không có vùng chấm công và không dùng vị trí.
          if (!SboxAppVariant.iosPosApp) SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('QR: chỉ gọi món trong phạm vi quán (GPS)')),
            subtitle: Text(tr(
                'Cần vùng chấm công (geofence) quanh quán. '
                'Khách phải bật vị trí — có thể giả GPS trên máy root.')),
            value:
                QrOrderLockConfig.fromExtraJson(s.extraJson).requireGeofence,
            onChanged: _saving || !s.enableQrTableOrder
                ? null
                : (v) => _patchAndSave((cur) {
                      final next =
                          QrOrderLockConfig.fromExtraJson(cur.extraJson)
                              .copyWith(requireGeofence: v);
                      return cur.copyWith(
                        extraJson: next.mergeIntoExtraJson(cur.extraJson),
                      );
                    }),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('QR: bật xác nhận order')),
            subtitle: Text(tr(
                'Mặc định tắt. Bật: món không in thẳng xuống bếp — '
                'âm thanh + thông báo để thu ngân xác nhận (Báo bếp).')),
            value: QrOrderLockConfig.fromExtraJson(s.extraJson)
                .requireOrderConfirmation,
            onChanged: _saving || !s.enableQrTableOrder
                ? null
                : (v) => _patchAndSave((cur) {
                      final next =
                          QrOrderLockConfig.fromExtraJson(cur.extraJson)
                              .copyWith(requireOrderConfirmation: v);
                      return cur.copyWith(
                        extraJson: next.mergeIntoExtraJson(cur.extraJson),
                      );
                    }),
          ),
          ],
      ],
    ];
    final money = <Widget>[
      if (_showProfile) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Ca thu ngân (mở ca / đóng két)')),
            subtitle: Text(tr(
                'Mỗi tài khoản thu ngân mở ca riêng. Thanh toán bắt buộc có ca mở; đếm két khi đóng ca. Vào Menu ⋮ trên màn bán hàng → Ca thu ngân.')),
            value: s.enableCashierShift,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(enableCashierShift: v)),
          ),
      ],
      if (_showResources) ...[
          _debtPolicyCard(s),
          const SizedBox(height: 8),
          Text(tr('Báo cáo & cuối ngày'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 4),
          Text(
            tr(
              'Luôn theo giờ VN (UTC+7). '
              'Bật «ngày qua đêm» khi quán bán qua nửa đêm: ví dụ bắt đầu 06:00 → '
              'đơn 01:00 sáng vẫn thuộc ngày KD hôm trước. '
              'Báo cáo doanh thu, cuối ngày và danh sách ca thu ngân dùng cùng giờ này.',
            ),
            style: TextStyle(fontSize: 12, color: SboxColors.slate700, height: 1.4),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Ngày qua đêm (báo cáo / cuối ngày)')),
            subtitle: Text(tr(s.overnightReportEnabled
                ? 'Ngày KD: ${s.reportDayStartHour.toString().padLeft(2, '0')}:00 → '
                    '${s.reportDayStartHour.toString().padLeft(2, '0')}:00 hôm sau'
                : 'Tắt: theo ngày lịch 00:00–24:00')),
            value: s.overnightReportEnabled,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave((cur) => cur.copyWith(
                      reportDayStartHour: v ? 6 : 0,
                    )),
          ),
          if (s.overnightReportEnabled)
            DropdownButtonFormField<int>(
              value: s.reportDayStartHour.clamp(1, 12),
              decoration: InputDecoration(
                labelText: tr('Giờ bắt đầu ngày kinh doanh'),
                helperText: tr(
                  'Đơn trước giờ này tính vào ngày KD hôm trước. '
                  'Preset «Hôm nay» trên báo cáo = ngày KD hiện tại (không phải lịch dương nếu đã qua giờ).',
                ),
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              items: [
                for (var h = 1; h <= 12; h++)
                  DropdownMenuItem(
                    value: h,
                    child: Text(tr('${h.toString().padLeft(2, '0')}:00')),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (v) {
                      if (v == null) return;
                      _patchAndSave((cur) => cur.copyWith(reportDayStartHour: v));
                    },
            ),
      ],
    ];
    final stock = <Widget>[
      if (_showResources) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Cho phép bán khi hết hàng / tồn âm')),
            subtitle: Text(tr(
                'Bật: vẫn thêm hàng và thanh toán khi tồn khả dụng không đủ (kho có thể âm). Tắt: chặn thêm/thanh toán khi hết hàng.')),
            value: s.allowNegativeStock,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave(
                    (cur) => cur.copyWith(allowNegativeStock: v)),
          ),
          if (s.sellProfile == PosSellProfile.retail || s.sellProfile == PosSellProfile.restaurant) ...[
            _scaleBarcodeCard(s),
            _scaleDeviceCard(),
          ],
      ],
    ];
    final advanced = <Widget>[
      if (_showProfile) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Cho bán offline khi mất mạng')),
            subtitle: Text(tr(
                'Mặc định TẮT. Bật: mất mạng vẫn báo bếp ra máy in nội bộ và thanh toán TIỀN MẶT với số hóa đơn offline (OFF-…) cấp trước cho từng máy; có mạng tự gửi lên máy chủ. Không chuyển khoản / nợ / voucher / điểm khi offline. Chủ quán xem «Bán offline & kiểm soát» (lịch sử cài app, số chưa về).')),
            value: s.offlineSaleEnabled,
            onChanged: _saving
                ? null
                : (v) => _patchAndSave((cur) => cur.copyWith(
                      extraJson: PosStoreSellSettingsDto.mergeOfflineSale(cur.extraJson,
                          enabled: v, maxHours: cur.offlineSaleMaxHours),
                    )),
          ),
          if (s.offlineSaleEnabled)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(child: Text(tr('Bán offline tối đa sau khi mất mạng'))),
                  DropdownButton<int>(
                    value: const [2, 4, 8, 12, 24].contains(s.offlineSaleMaxHours) ? s.offlineSaleMaxHours : 8,
                    items: [
                      for (final h in const [2, 4, 8, 12, 24])
                        DropdownMenuItem(value: h, child: Text(tr('$h giờ'))),
                    ],
                    onChanged: _saving
                        ? null
                        : (h) => _patchAndSave((cur) => cur.copyWith(
                              extraJson: PosStoreSellSettingsDto.mergeOfflineSale(cur.extraJson,
                                  enabled: true, maxHours: h ?? 8),
                            )),
                  ),
                ],
              ),
            ),
      ],
    ];
    final groups = [
      (id: 'sell', title: 'Bán hàng', icon: Icons.point_of_sale_outlined,
          hint: 'Chế độ bán, vị trí nhóm sản phẩm, tạm tính, sửa giờ bán, hoa hồng, gói buổi', children: sell),
      (id: 'kitchen', title: 'Bếp & phục vụ', icon: Icons.room_service_outlined,
          hint: 'Báo bếp, khóa đơn nhiều máy, sơ đồ, số khách, tính giờ, QR gọi món', children: kitchen),
      (id: 'money', title: 'Tiền & ca', icon: Icons.payments_outlined,
          hint: 'Ca thu ngân, công nợ khách, ngày kinh doanh', children: money),
      (id: 'stock', title: 'Kho', icon: Icons.inventory_2_outlined,
          hint: 'Bán khi hết hàng, cân điện tử', children: stock),
      (id: 'advanced', title: 'Nâng cao', icon: Icons.tune_rounded,
          hint: 'Bán offline khi mất mạng', children: advanced),
    ].where((g) => g.children.isNotEmpty).toList();
    // Mở từ chỗ khác chỉ một phần (vd «Ca thu ngân») → mở sẵn mọi nhóm để thấy ngay.
    final collapse = widget.section == 'all';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
      children: [
        if (_showProfile) ...[
          Text(tr('Chọn ngành hàng'),
              style:
                  const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 4),
          Text(
            tr('Tên ngành quyết định giao diện bán: hàng hóa hay sơ đồ, bàn/ghế/phòng, báo bếp, tính giờ, gói buổi.'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          const SizedBox(height: 10),
          ...PosSellProfile.values.map((p) => _profileCard(p, s.sellProfile)),
          const SizedBox(height: 8),
          Text(
            tr('Đổi ngành sẽ lưu ngay và bật sẵn cấu hình mặc định của ngành đó (tùy chọn đã tự chỉnh được giữ nguyên).'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          const SizedBox(height: 16),
        ],
        for (var i = 0; i < groups.length; i++)
          _settingsGroup(
            id: groups[i].id,
            title: groups[i].title,
            icon: groups[i].icon,
            hint: groups[i].hint,
            initiallyExpanded: !collapse || i == 0,
            children: groups[i].children,
          ),
      ],
    );
  }

  /// Một nhóm công tắc thu gọn được (giữ trạng thái mở / gập khi lưu làm dựng lại trang).
  Widget _settingsGroup({
    required String id,
    required String title,
    required IconData icon,
    required String hint,
    required bool initiallyExpanded,
    required List<Widget> children,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: SboxColors.slate200),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: PageStorageKey<String>('pos_sell_industry_group_$id'),
          initiallyExpanded: initiallyExpanded,
          leading: Icon(icon, color: SboxColors.brand600),
          title: Text(tr(title),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
          subtitle: Text(tr(hint),
              style: TextStyle(fontSize: 12, color: SboxColors.slate500)),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          // Khóa riêng cho phần thân: ExpansionTile lưu cờ mở/gập (bool) vào PageStorage dưới khóa nhóm; ô nhập bên
          // trong (hạn mức nợ…) dùng chung khóa đó để nhớ vị trí cuộn → đọc phải bool, văng lỗi «bool is not double».
          children: [
            KeyedSubtree(
              key: PageStorageKey<String>('pos_sell_industry_group_${id}_body'),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
          ],
        ),
      ),
    );
  }

  IconData _profileIcon(PosSellProfile p) => switch (p) {
        PosSellProfile.retail => Icons.storefront_outlined,
        PosSellProfile.salon => Icons.content_cut_outlined,
        PosSellProfile.roomHourly => Icons.meeting_room_outlined,
        PosSellProfile.restaurant => Icons.restaurant_outlined,
        PosSellProfile.gym => Icons.fitness_center_outlined,
        PosSellProfile.hotel => Icons.hotel_outlined,
      };

  Widget _profileCard(PosSellProfile p, PosSellProfile selected) {
    final on = p == selected;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: on ? PosTheme.kiotBlueLight : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: on ? PosTheme.kiotBlue : PosTheme.border,
            width: on ? 2 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _saving ? null : () => unawaited(_onProfileChanged(p)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _profileIcon(p),
                  color: on ? PosTheme.kiotBlue : SboxColors.slate600,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr(p.label),
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: on ? PosTheme.kiotBlue : PosTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        tr(p.description),
                        style: TextStyle(
                          fontSize: 12,
                          color: SboxColors.slate700,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final h in p.featureHints)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: on
                                    ? Colors.white
                                    : SboxColors.slate100,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                tr(h),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: on
                                      ? PosTheme.kiotBlue
                                      : SboxColors.slate700,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (on)
                  const Icon(Icons.check_circle, color: PosTheme.kiotBlue),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Ô «Hạn mức nợ mặc định»: cùng cách các ô tiền POS — máy cảm ứng chạm mở bàn phím số app (posPickAmountInto).
class _DebtLimitField extends StatefulWidget {
  const _DebtLimitField({super.key, required this.initialText, required this.onSave});

  final String initialText;
  final ValueChanged<String> onSave;

  @override
  State<_DebtLimitField> createState() => _DebtLimitFieldState();
}

class _DebtLimitFieldState extends State<_DebtLimitField> {
  late final TextEditingController _ctrl = TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final before = _ctrl.text;
    await posPickAmountInto(context, _ctrl, title: tr('Hạn mức nợ mặc định'));
    if (!mounted || _ctrl.text == before) return;
    widget.onSave(_ctrl.text);
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _ctrl,
      keyboardType: TextInputType.number,
      readOnly: posUsesAppKeypad,
      onTap: posUsesAppKeypad ? () => unawaited(_pick()) : null,
      decoration: InputDecoration(
        labelText: tr('Hạn mức nợ mặc định (đ)'),
        hintText: tr('Trống = không giới hạn'),
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      onSubmitted: widget.onSave,
    );
  }
}
