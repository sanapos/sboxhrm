import 'dart:convert';

import '../../widgets/hrm_page_chrome.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/pos_product.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../utils/pos_report_open.dart';
import '../../utils/pos_promotion_engine.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_numeric_keypad.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/pos_unsaved_changes.dart';
import '../../widgets/reports/report_drill_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';

/// Khuyến mãi tự áp ở màn bán (siêu thị / cửa hàng).
class PosPromotionsScreen extends StatefulWidget {
  const PosPromotionsScreen({super.key});

  @override
  State<PosPromotionsScreen> createState() => _PosPromotionsScreenState();
}

class _PosPromotionsScreenState extends State<PosPromotionsScreen> {
  final _api = ApiService();
  List<PosPromotion> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await _api.getPosPromotions();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _items = res['isSuccess'] == true && res['data'] is List
          ? (res['data'] as List).map((e) => PosPromotion.fromJson(Map<String, dynamic>.from(e as Map))).toList()
          : [];
    });
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(title: 'Không tải được khuyến mãi', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _edit([PosPromotion? p, bool duplicate = false]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => PosPromotionEditorPage(existing: p, duplicate: duplicate)),
    );
    if (saved == true) _load();
  }

  Future<void> _toggle(PosPromotion p, bool on) async {
    final body = p.toSaveJson()..['isActive'] = on;
    final res = await _api.savePosPromotion(p.id, body);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      _load();
    } else {
      NotificationOverlayManager().showError(title: on ? 'Không bật được khuyến mãi' : 'Không tắt được khuyến mãi', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _delete(PosPromotion p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xoá chương trình «${p.name}»?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Xoá'))),
        ],
      ),
    );
    if (ok != true) return;
    final res = await _api.deletePosPromotion(p.id);
    if (!mounted) return;
    if (res['isSuccess'] == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final canEdit = perm.canEdit('PosPromotions') || perm.canCreate('PosPromotions');
    final now = DateTime.now();
    return Scaffold(
      appBar: shellAwareAppBar(context, AppBar(
        title: Text(tr('Khuyến mãi')),
        actions: sboxBarActions([
          TextButton.icon(
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const PosPromotionReportScreen())),
            icon: const Icon(Icons.insights_outlined, size: 18),
            label: Text(tr('Hiệu quả')),
          ),
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
        ]),
      )),
      floatingActionButton: canEdit
          ? SboxFabExtended(
              onPressed: () => _edit(),
              icon: const Icon(Icons.add),
              label: Text(tr('Tạo chương trình')),
            )
          : null,
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              // Giới hạn bề rộng: trên màn ngang (C20 1920px) dòng gợi ý trải hết bề ngang, khó đọc.
              ? Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.local_offer_outlined,
                              size: 48, color: SboxColors.slate400),
                          const SizedBox(height: 12),
                          Text(
                            tr('Chưa có chương trình khuyến mãi.\nVí dụ: giờ vàng 18h–21h rau cá giảm 30%, mua 2 tặng 1, '
                                'mua từ 5 cái giảm 20%, hóa đơn từ 500.000đ giảm 50.000đ…'),
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                color: SboxColors.slate600, height: 1.5),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                  itemCount: _items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final p = _items[i];
                    final live = p.isLiveAt(now, hasCustomer: true);
                    return Material(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: canEdit ? () => _edit(p) : null,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(children: [
                                      Flexible(
                                        child: Text(p.name,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                                      ),
                                      if (!live && _expired(p, now)) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(color: Colors.grey.shade200, borderRadius: BorderRadius.circular(6)),
                                          child: Text(tr('Đã hết hạn'), style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
                                        ),
                                      ],
                                      if (live) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                          decoration: BoxDecoration(
                                            color: SboxColors.okSwatch.shade50,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(tr('Đang chạy'),
                                              style: TextStyle(fontSize: 11, color: SboxColors.okSwatch.shade800)),
                                        ),
                                      ],
                                    ]),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${tr('${PosPromotionTypes.label(p.type)} · ${p.scheduleLabel}${_dateRange(p)}')}${_branchLabel(p)}',
                                      style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                                    ),
                                  ],
                                ),
                              ),
                              if (canEdit) Switch(value: p.isActive, onChanged: (v) => _toggle(p, v)),
                              if (canEdit)
                                IconButton(
                                  tooltip: tr('Sửa'),
                                  icon: const Icon(Icons.edit_outlined, size: 20),
                                  onPressed: () => _edit(p),
                                ),
                              if (canEdit)
                                IconButton(
                                  tooltip: tr('Nhân bản'),
                                  icon: const Icon(Icons.copy_outlined, size: 20),
                                  onPressed: () => _edit(p, true),
                                ),
                              if (canEdit)
                                IconButton(
                                  tooltip: tr('Xoá'),
                                  icon: const Icon(Icons.delete_outline, size: 20),
                                  onPressed: () => _delete(p),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
    );
  }

  bool _expired(PosPromotion p, DateTime now) {
    final to = p.validTo;
    return to != null && DateTime(to.year, to.month, to.day).isBefore(DateTime(now.year, now.month, now.day));
  }

  /// «Chi nhánh: A, B» — rỗng = mọi chi nhánh (không hiện).
  String _branchLabel(PosPromotion p) {
    if (p.branchIds.isEmpty) return '';
    final s = BranchSession.instance;
    return ' · ${tr('Chi nhánh')}: ${p.branchIds.map(s.nameOf).join(', ')}';
  }

  String _dateRange(PosPromotion p) {
    if (p.validFrom == null && p.validTo == null) return '';
    final f = DateFormat('dd/MM/yy');
    return ' · ${p.validFrom == null ? '…' : f.format(p.validFrom!)} → ${p.validTo == null ? '…' : f.format(p.validTo!)}';
  }
}

/// Tạo / sửa chương trình khuyến mãi.
class PosPromotionEditorPage extends StatefulWidget {
  const PosPromotionEditorPage({super.key, this.existing, this.duplicate = false});
  final PosPromotion? existing;
  /// Nhân bản: mở sẵn nội dung của [existing] nhưng lưu thành chương trình mới.
  final bool duplicate;

  @override
  State<PosPromotionEditorPage> createState() => _PosPromotionEditorPageState();
}

class _PosPromotionEditorPageState extends State<PosPromotionEditorPage> {
  final _api = ApiService();
  final _dateFmt = DateFormat('dd/MM/yyyy');
  late final TextEditingController _name;
  late final TextEditingController _note;
  final Map<String, TextEditingController> _num = {};
  late String _type;
  int _priority = 0;
  bool _stackable = false;
  bool _membersOnly = false;
  bool _active = true;
  DateTime? _from;
  DateTime? _to;
  int _days = 0;
  TimeOfDay? _timeFrom;
  TimeOfDay? _timeTo;
  String _scope = 'all';
  bool _mixed = false;
  final Set<String> _categoryIds = {};
  List<PosCatalogItem> _categories = [];
  /// Hàng trong phạm vi áp dụng (id → tên).
  final Map<String, String> _products = {};
  ({String id, String name})? _gift;
  ({String id, String name})? _addon;
  List<({TextEditingController min, TextEditingController pct})> _tiers = [];
  bool _saving = false;
  /// Chi nhánh áp dụng; rỗng = mọi chi nhánh.
  final Set<String> _branchIds = {};
  /// Ảnh chụp form lúc mở — khác thì Back hỏi trước khi bỏ (trước đây gõ xong Back là mất).
  String _initialSnapshot = '';

  String? get _saveId => widget.duplicate ? null : widget.existing?.id;

  TextEditingController _c(String key) => _num.putIfAbsent(key, () => TextEditingController());

  @override
  void initState() {
    super.initState();
    final p = widget.existing;
    _name = TextEditingController(text: widget.duplicate && p != null ? '${p.name} (bản sao)' : (p?.name ?? ''));
    _branchIds.addAll(p?.branchIds ?? const []);
    _note = TextEditingController(text: p?.note ?? '');
    _type = p?.type ?? PosPromotionTypes.timeDiscount;
    _priority = p?.priority ?? 0;
    _stackable = p?.stackable ?? false;
    _membersOnly = p?.membersOnly ?? false;
    _active = p?.isActive ?? true;
    _from = p?.validFrom;
    _to = p?.validTo;
    _days = p?.daysOfWeekMask ?? 0;
    if (p?.timeFromMinutes != null) {
      _timeFrom = TimeOfDay(hour: p!.timeFromMinutes! ~/ 60, minute: p.timeFromMinutes! % 60);
    }
    if (p?.timeToMinutes != null) {
      _timeTo = TimeOfDay(hour: p!.timeToMinutes! ~/ 60, minute: p.timeToMinutes! % 60);
    }
    final cfg = p?.config ?? const <String, dynamic>{};
    for (final k in ['percent', 'amountPerUnit', 'salePrice', 'buyQty', 'getQty', 'giftPercent', 'comboQty',
      'comboPrice', 'minBill', 'billPercent', 'billAmount', 'maxDiscount', 'addonPrice', 'maxPerTrigger',
      'nearExpiryDays']) {
      final v = cfg[k];
      if (v is num && v != 0) _c(k).text = v == v.roundToDouble() ? v.toInt().toString() : '$v';
    }
    _mixed = cfg['mixed'] == true;
    final t = cfg['target'] is Map ? Map<String, dynamic>.from(cfg['target'] as Map) : const <String, dynamic>{};
    _scope = '${t['scope'] ?? 'all'}';
    _categoryIds.addAll(((t['categoryIds'] as List?) ?? const []).map((e) => '$e'));
    for (final e in (t['products'] as List?) ?? const []) {
      if (e is Map) {
        _products['${e['id']}'] = '${e['name'] ?? e['id']}';
      } else {
        _products['$e'] = '$e';
      }
    }
    if (cfg['giftProductId'] != null) {
      _gift = (id: '${cfg['giftProductId']}', name: '${cfg['giftProductName'] ?? ''}');
    }
    if (cfg['addonProductId'] != null) {
      _addon = (id: '${cfg['addonProductId']}', name: '${cfg['addonProductName'] ?? ''}');
    }
    _tiers = [
      for (final e in (cfg['tiers'] as List?) ?? const [])
        if (e is Map)
          (
            min: TextEditingController(text: '${(e['minQty'] as num?)?.toInt() ?? ''}'),
            pct: TextEditingController(text: '${e['percent'] ?? ''}'),
          ),
    ];
    if (_tiers.isEmpty) _tiers.add((min: TextEditingController(), pct: TextEditingController()));
    if (_type == PosPromotionTypes.buyXGetY) {
      if (_c('buyQty').text.isEmpty) _c('buyQty').text = '2';
      if (_c('getQty').text.isEmpty) _c('getQty').text = '1';
    }
    _initialSnapshot = _snapshot();
    _loadCategories();
  }

  String _snapshot() => jsonEncode([
        _name.text.trim(), _note.text.trim(), _type, _priority, _stackable, _membersOnly, _active,
        _from?.toIso8601String(), _to?.toIso8601String(), _days,
        _timeFrom == null ? null : _timeFrom!.hour * 60 + _timeFrom!.minute,
        _timeTo == null ? null : _timeTo!.hour * 60 + _timeTo!.minute,
        (_branchIds.toList()..sort()), _config(),
      ]);

  bool _dirty() => !_saving && _snapshot() != _initialSnapshot;

  @override
  void dispose() {
    _name.dispose();
    _note.dispose();
    for (final c in _num.values) {
      c.dispose();
    }
    for (final t in _tiers) {
      t.min.dispose();
      t.pct.dispose();
    }
    super.dispose();
  }

  Future<void> _loadCategories() async {
    final res = await _api.getPosProductCategories();
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() {
      _categories = (res['data'] as List)
          .map((e) => PosCatalogItem.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    });
  }

  double _n(String k) => double.tryParse(_c(k).text.trim().replaceAll('.', '').replaceAll(',', '.')) ?? 0;

  Map<String, dynamic> _config() {
    final cfg = <String, dynamic>{};
    void put(String k) {
      final v = _n(k);
      if (v != 0) cfg[k] = v;
    }

    final usesTarget = _type != PosPromotionTypes.billDiscount && _type != PosPromotionTypes.nearExpiry;
    if (usesTarget) {
      cfg['target'] = {
        'scope': _scope,
        if (_scope == 'categories') 'categoryIds': _categoryIds.toList(),
        if (_scope == 'products')
          'products': [for (final e in _products.entries) {'id': e.key, 'name': e.value}],
      };
    }
    switch (_type) {
      case PosPromotionTypes.timeDiscount:
        put('percent');
        put('amountPerUnit');
        put('salePrice');
      case PosPromotionTypes.nearExpiry:
        put('percent');
        cfg['nearExpiryDays'] = _n('nearExpiryDays') > 0 ? _n('nearExpiryDays').toInt() : 3;
      case PosPromotionTypes.qtyDiscount:
        cfg['mixed'] = _mixed;
        cfg['tiers'] = [
          for (final t in _tiers)
            if ((int.tryParse(t.min.text.trim()) ?? 0) > 0 && (double.tryParse(t.pct.text.trim()) ?? 0) > 0)
              {'minQty': int.parse(t.min.text.trim()), 'percent': double.parse(t.pct.text.trim())},
        ];
      case PosPromotionTypes.buyXGetY:
        put('buyQty');
        put('getQty');
        cfg['giftPercent'] = _n('giftPercent') > 0 ? _n('giftPercent') : 100;
        if (_gift != null) {
          cfg['giftProductId'] = _gift!.id;
          cfg['giftProductName'] = _gift!.name;
        }
      case PosPromotionTypes.comboPrice:
        put('comboQty');
        put('comboPrice');
      case PosPromotionTypes.billDiscount:
        put('minBill');
        put('billPercent');
        put('billAmount');
        put('maxDiscount');
      case PosPromotionTypes.addonPrice:
        put('addonPrice');
        cfg['maxPerTrigger'] = _n('maxPerTrigger') > 0 ? _n('maxPerTrigger') : 1;
        if (_addon != null) {
          cfg['addonProductId'] = _addon!.id;
          cfg['addonProductName'] = _addon!.name;
        }
    }
    return cfg;
  }

  String? _validate(Map<String, dynamic> cfg) {
    if (_name.text.trim().isEmpty) return 'Nhập tên chương trình';
    if (_scope == 'products' && cfg['target'] != null && _products.isEmpty) return 'Chọn ít nhất 1 mặt hàng';
    if (_scope == 'categories' && cfg['target'] != null && _categoryIds.isEmpty) return 'Chọn ít nhất 1 nhóm hàng';
    // Gõ nhầm 150% vẫn lưu được → máy chủ cắt còn 100% = cho không cả cửa hàng.
    final tierPcts = (cfg['tiers'] as List?)?.map((t) => (t as Map)['percent']) ?? const [];
    if (['percent', 'giftPercent', 'billPercent'].any((k) => _n(k) > 100) ||
        tierPcts.any((p) => p is num && p > 100)) {
      return 'Mức giảm % không được quá 100%';
    }
    switch (_type) {
      case PosPromotionTypes.timeDiscount:
        if (_n('percent') <= 0 && _n('amountPerUnit') <= 0 && _n('salePrice') <= 0) {
          return 'Nhập % giảm, số tiền giảm / đơn vị hoặc giá bán khuyến mãi';
        }
      case PosPromotionTypes.nearExpiry:
        if (_n('percent') <= 0) return 'Nhập % giảm';
      case PosPromotionTypes.qtyDiscount:
        if ((cfg['tiers'] as List).isEmpty) return 'Nhập ít nhất 1 mức: mua từ … giảm …%';
      case PosPromotionTypes.buyXGetY:
        if (_n('buyQty') <= 0 || _n('getQty') <= 0) return 'Nhập số lượng mua và số lượng tặng';
      case PosPromotionTypes.comboPrice:
        if (_n('comboQty') < 2 || _n('comboPrice') <= 0) return 'Nhập số món (≥ 2) và giá đồng giá';
      case PosPromotionTypes.billDiscount:
        if (_n('billPercent') <= 0 && _n('billAmount') <= 0) return 'Nhập % hoặc số tiền giảm';
      case PosPromotionTypes.addonPrice:
        if (_addon == null) return 'Chọn hàng mua kèm';
    }
    return null;
  }

  Future<void> _save() async {
    final cfg = _config();
    final err = _validate(cfg);
    if (err != null) {
      NotificationOverlayManager().showWarning(title: 'Thiếu thông tin', message: tr(err));
      return;
    }
    final promo = PosPromotion(
      id: _saveId ?? '',
      name: _name.text.trim(),
      type: _type,
      priority: _priority,
      stackable: _stackable,
      validFrom: _from,
      validTo: _to,
      daysOfWeekMask: _days,
      timeFromMinutes: _timeFrom == null || _timeTo == null ? null : _timeFrom!.hour * 60 + _timeFrom!.minute,
      timeToMinutes: _timeFrom == null || _timeTo == null ? null : _timeTo!.hour * 60 + _timeTo!.minute,
      membersOnly: _membersOnly,
      config: cfg,
      note: _note.text.trim().isEmpty ? null : _note.text.trim(),
      isActive: _active,
      branchIds: _branchIds.toList(),
    );
    setState(() => _saving = true);
    final res = await _api.savePosPromotion(_saveId, promo.toSaveJson());
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(title: 'Không lưu được khuyến mãi', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<({String id, String name})?> _pickProduct() async {
    final picked = await showDialog<PosProduct>(context: context, builder: (_) => const _ProductSearchDialog());
    return picked == null ? null : (id: picked.id, name: picked.name);
  }

  // Ô tiền (đ) trên máy cảm ứng: chạm → bàn phím số của app như các màn POS khác.
  Widget _numField(String key, String label, {String? hint, String? suffix}) => TextField(
        controller: _c(key),
        readOnly: posUsesAppKeypad && suffix == 'đ',
        onTap: posUsesAppKeypad && suffix == 'đ'
            ? () => posPickAmountInto(context, _c(key), title: label)
            : null,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
        decoration: PosTheme.inputDecoration(label: suffix == null ? label : '$label ($suffix)', hint: hint),
      );

  Widget _row(List<Widget> children) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: children[i]),
            ],
          ],
        ),
      );

  Widget _section(String title, List<Widget> children) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr(title), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
              const SizedBox(height: 10),
              ...children,
            ],
          ),
        ),
      );

  Widget _pickTile(String label, ({String id, String name})? v, void Function(({String id, String name})?) set) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        leading: const Icon(Icons.inventory_2_outlined),
        title: Text(tr(v == null ? label : v.name)),
        subtitle: v == null ? null : Text(tr(label)),
        trailing: Wrap(children: [
          if (v != null) IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => set(null))),
          TextButton(
            onPressed: () async {
              final p = await _pickProduct();
              if (p != null) setState(() => set(p));
            },
            child: Text(tr('Chọn hàng')),
          ),
        ]),
      );

  Widget _ruleSection() {
    switch (_type) {
      case PosPromotionTypes.timeDiscount:
        return _section('Mức giảm (chọn 1 cách)', [
          _row([
            _numField('percent', 'Giảm', suffix: '%'),
            _numField('amountPerUnit', 'Giảm mỗi đơn vị', suffix: 'đ'),
          ]),
          _row([_numField('salePrice', 'Hoặc bán đồng giá', suffix: 'đ', hint: 'vd 9.000đ / sp')]),
        ]);
      case PosPromotionTypes.nearExpiry:
        return _section('Hàng cận hạn', [
          _row([
            _numField('nearExpiryDays', 'Lô còn ≤', suffix: 'ngày', hint: 'Mặc định 3'),
            _numField('percent', 'Giảm', suffix: '%'),
          ]),
          Text(tr('Áp cho hàng có lô sắp hết hạn (theo HSD nhập kho), tự cập nhật mỗi lần mở màn bán.'),
              style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
          const SizedBox(height: 8),
        ]);
      case PosPromotionTypes.qtyDiscount:
        return _section('Mức giảm theo số lượng', [
          for (var i = 0; i < _tiers.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: _tiers[i].min,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: PosTheme.inputDecoration(label: 'Mua từ (sp)'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _tiers[i].pct,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: PosTheme.inputDecoration(label: 'Giảm (%)'),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: _tiers.length <= 1 ? null : () => setState(() => _tiers.removeAt(i)),
                ),
              ]),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _tiers.add((min: TextEditingController(), pct: TextEditingController()))),
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Thêm mức')),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _mixed,
            onChanged: (v) => setState(() => _mixed = v),
            title: Text(tr('Cộng dồn số lượng các mặt hàng trong phạm vi')),
            subtitle: Text(tr('Tắt: tính riêng từng mặt hàng')),
          ),
        ]);
      case PosPromotionTypes.buyXGetY:
        return _section('Mua … tặng …', [
          _row([
            _numField('buyQty', 'Mua', suffix: 'sp'),
            _numField('getQty', 'Tặng', suffix: 'sp'),
            _numField('giftPercent', 'Giảm hàng tặng', suffix: '%', hint: '100 = miễn phí'),
          ]),
          _pickTile('Hàng tặng (trống = tặng cùng loại)', _gift, (v) => _gift = v),
        ]);
      case PosPromotionTypes.comboPrice:
        return _section('Đồng giá combo', [
          _row([
            _numField('comboQty', 'Số món', suffix: 'sp'),
            _numField('comboPrice', 'Giá cả combo', suffix: 'đ'),
          ]),
        ]);
      case PosPromotionTypes.billDiscount:
        return _section('Giảm theo tổng hóa đơn', [
          _row([_numField('minBill', 'Hóa đơn từ', suffix: 'đ')]),
          _row([
            _numField('billPercent', 'Giảm', suffix: '%'),
            _numField('billAmount', 'Hoặc giảm', suffix: 'đ'),
          ]),
          _row([_numField('maxDiscount', 'Giảm tối đa', suffix: 'đ', hint: 'Trống = không giới hạn')]),
        ]);
      case PosPromotionTypes.addonPrice:
        return _section('Mua kèm giá ưu đãi', [
          _pickTile('Hàng mua kèm', _addon, (v) => _addon = v),
          _row([
            _numField('addonPrice', 'Giá ưu đãi', suffix: 'đ'),
            _numField('maxPerTrigger', 'Tối đa / 1 sp mua', hint: 'Mặc định 1'),
          ]),
        ]);
    }
    return const SizedBox.shrink();
  }

  Widget _targetSection() {
    if (_type == PosPromotionTypes.billDiscount || _type == PosPromotionTypes.nearExpiry) {
      return const SizedBox.shrink();
    }
    final title = switch (_type) {
      PosPromotionTypes.buyXGetY => 'Hàng phải mua',
      PosPromotionTypes.addonPrice => 'Khi mua hàng',
      _ => 'Áp dụng cho',
    };
    return _section(title, [
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (final s in const [
          ('all', 'Tất cả hàng'),
          ('categories', 'Theo nhóm hàng'),
          ('products', 'Mặt hàng cụ thể'),
          ('barcoded', 'Hàng có mã vạch'),
        ])
          ChoiceChip(
            label: Text(tr(s.$2)),
            selected: _scope == s.$1,
            onSelected: (_) => setState(() => _scope = s.$1),
          ),
      ]),
      const SizedBox(height: 8),
      if (_scope == 'categories')
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final c in _categories)
            FilterChip(
              label: Text(c.name),
              selected: _categoryIds.contains(c.id),
              onSelected: (v) => setState(() => v ? _categoryIds.add(c.id) : _categoryIds.remove(c.id)),
            ),
          if (_categories.isEmpty) Text(tr('Chưa có nhóm hàng')),
        ]),
      if (_scope == 'products') ...[
        for (final e in _products.entries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(e.value),
            trailing: IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => setState(() => _products.remove(e.key)),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () async {
              final p = await _pickProduct();
              if (p != null) setState(() => _products[p.id] = p.name);
            },
            icon: const Icon(Icons.add, size: 18),
            label: Text(tr('Thêm mặt hàng')),
          ),
        ),
      ],
      const SizedBox(height: 6),
    ]);
  }

  Widget _scheduleSection() {
    Future<void> pickDate(bool from) async {
      final now = DateTime.now();
      final d = await showDatePicker(
        context: context,
        initialDate: (from ? _from : _to) ?? now,
        firstDate: DateTime(now.year - 1),
        lastDate: DateTime(now.year + 5),
      );
      if (d != null) setState(() => from ? _from = d : _to = d);
    }

    Future<void> pickTime(bool from) async {
      final t = await showTimePicker(
        context: context,
        initialTime: (from ? _timeFrom : _timeTo) ?? TimeOfDay(hour: from ? 18 : 21, minute: 0),
      );
      if (t != null) setState(() => from ? _timeFrom = t : _timeTo = t);
    }

    String hm(TimeOfDay? t) => t == null ? '--:--' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

    return _section('Thời gian áp dụng', [
      _row([
        OutlinedButton.icon(
          onPressed: () => pickDate(true),
          icon: const Icon(Icons.event, size: 16),
          label: Text(_from == null ? tr('Từ ngày') : _dateFmt.format(_from!)),
        ),
        OutlinedButton.icon(
          onPressed: () => pickDate(false),
          icon: const Icon(Icons.event, size: 16),
          label: Text(_to == null ? tr('Đến ngày') : _dateFmt.format(_to!)),
        ),
      ]),
      _row([
        OutlinedButton.icon(
          onPressed: () => pickTime(true),
          icon: const Icon(Icons.schedule, size: 16),
          label: Text(tr('Từ ${hm(_timeFrom)}')),
        ),
        OutlinedButton.icon(
          onPressed: () => pickTime(false),
          icon: const Icon(Icons.schedule, size: 16),
          label: Text(tr('Đến ${hm(_timeTo)}')),
        ),
      ]),
      if (_timeFrom != null || _timeTo != null || _from != null || _to != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () => setState(() {
              _timeFrom = _timeTo = null;
              _from = _to = null;
            }),
            child: Text(tr('Xoá ngày / giờ (áp dụng mọi lúc)')),
          ),
        ),
      Wrap(spacing: 6, runSpacing: 6, children: [
        for (var i = 0; i < 7; i++)
          FilterChip(
            label: Text(trWeekday(i + 1)),
            selected: _days & (1 << i) != 0,
            onSelected: (v) => setState(() => _days = v ? _days | (1 << i) : _days & ~(1 << i)),
          ),
      ]),
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 4),
        child: Text(tr('Không chọn thứ = mọi ngày. Giờ kết thúc nhỏ hơn giờ bắt đầu = qua đêm.'),
            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) =>
      UnsavedChangesScope(isDirty: _dirty, child: _buildPage(context));

  Widget _buildPage(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(tr(widget.existing == null ? 'Tạo khuyến mãi' : 'Sửa khuyến mãi')),
        actions: sboxBarActions([
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              style: PosTheme.filledButtonStyle,
              onPressed: _saving ? null : _save,
              child: Text(tr('Lưu')),
            ),
          ),
        ]),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
        children: [
          _section('Chương trình', [
            TextField(controller: _name, decoration: PosTheme.inputDecoration(label: 'Tên chương trình', hint: 'vd: Giờ vàng rau cá')),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _type,
              isExpanded: true,
              decoration: PosTheme.inputDecoration(label: 'Loại khuyến mãi'),
              items: [
                for (final t in PosPromotionTypes.all)
                  DropdownMenuItem(value: t, child: Text(tr(PosPromotionTypes.label(t)))),
              ],
              onChanged: widget.existing != null
                  ? null
                  : (v) => setState(() {
                        _type = v ?? _type;
                        if (_type == PosPromotionTypes.buyXGetY) {
                          if (_c('buyQty').text.isEmpty) _c('buyQty').text = '2';
                          if (_c('getQty').text.isEmpty) _c('getQty').text = '1';
                        }
                      }),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: Text(tr(PosPromotionTypes.hint(_type)),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
            ),
          ]),
          _ruleSection(),
          _targetSection(),
          _scheduleSection(),
          _section('Tùy chọn', [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _active,
              onChanged: (v) => setState(() => _active = v),
              title: Text(tr('Đang bật')),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _stackable,
              onChanged: (v) => setState(() => _stackable = v),
              title: Text(tr('Cộng dồn với khuyến mãi khác')),
              subtitle: Text(tr('Tắt: cùng 1 mặt hàng chỉ lấy chương trình giảm nhiều nhất')),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _membersOnly,
              onChanged: (v) => setState(() => _membersOnly = v),
              title: Text(tr('Chỉ khách thành viên')),
              subtitle: Text(tr('Áp khi đã chọn khách hàng trên hóa đơn')),
            ),
            if (BranchSession.instance.usesBranches && BranchSession.instance.branches.length > 1) ...[
              const SizedBox(height: 4),
              Text(tr('Áp dụng tại chi nhánh'), style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(tr(_branchIds.isEmpty ? 'Tất cả chi nhánh' : 'Chỉ ${_branchIds.length} chi nhánh đã chọn'),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final b in BranchSession.instance.branches.where((b) => b.isActive))
                  FilterChip(
                    label: Text(b.name),
                    selected: _branchIds.contains(b.id),
                    onSelected: (v) => setState(() => v ? _branchIds.add(b.id) : _branchIds.remove(b.id)),
                  ),
              ]),
              const SizedBox(height: 8),
            ],
            Row(children: [
              Expanded(child: Text(tr('Ưu tiên (khi giảm bằng nhau)'))),
              IconButton(onPressed: () => setState(() => _priority--), icon: const Icon(Icons.remove)),
              Text('$_priority'),
              IconButton(onPressed: () => setState(() => _priority++), icon: const Icon(Icons.add)),
            ]),
            TextField(controller: _note, decoration: PosTheme.inputDecoration(label: 'Ghi chú')),
            const SizedBox(height: 10),
          ]),
        ],
      ),
    );
  }
}

class _ProductSearchDialog extends StatefulWidget {
  const _ProductSearchDialog();

  @override
  State<_ProductSearchDialog> createState() => _ProductSearchDialogState();
}

class _ProductSearchDialogState extends State<_ProductSearchDialog> {
  final _api = ApiService();
  final _money = NumberFormat('#,###', 'vi_VN');
  List<PosProduct> _items = [];
  bool _loading = false;

  Future<void> _search(String q) async {
    if (q.trim().isEmpty) {
      setState(() => _items = []);
      return;
    }
    setState(() => _loading = true);
    final res = await _api.getPosProducts(search: q.trim(), pageSize: 30);
    if (!mounted) return;
    final raw = res['isSuccess'] == true && res['data'] is Map
        ? ((res['data'] as Map)['items'] as List? ?? const [])
        : const [];
    setState(() {
      _loading = false;
      _items = raw.map((e) => PosProduct.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Chọn hàng')),
      content: SizedBox(
        width: 460,
        height: 420,
        child: Column(children: [
          TextField(
            autofocus: true,
            decoration: PosTheme.inputDecoration(label: 'Tìm tên / mã / mã vạch'),
            onChanged: _search,
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: ListView(children: [
              for (final p in _items)
                ListTile(
                  dense: true,
                  title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(tr('${p.productCode} · ${_money.format(p.basePrice.round())} đ')),
                  onTap: () => Navigator.pop(context, p),
                ),
            ]),
          ),
        ]),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Đóng')))],
    );
  }
}

/// Hiệu quả khuyến mãi: số hóa đơn, tiền giảm, doanh thu hóa đơn có áp.
class PosPromotionReportScreen extends StatefulWidget {
  const PosPromotionReportScreen({super.key});

  @override
  State<PosPromotionReportScreen> createState() => _PosPromotionReportScreenState();
}

class _PosPromotionReportScreenState extends State<PosPromotionReportScreen> {
  final _api = ApiService();
  final _money = NumberFormat('#,###', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy');
  late DateTime _from;
  late DateTime _to;
  Map<String, dynamic>? _data;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _to = DateTime(now.year, now.month, now.day);
    _from = _to.subtract(const Duration(days: 29));
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await _api.getPosPromotionReport(_from, _to);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _data = res['isSuccess'] == true && res['data'] is Map ? Map<String, dynamic>.from(res['data'] as Map) : null;
    });
  }

  Future<void> _pickRange() async {
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 1)),
      initialDateRange: DateTimeRange(start: _from, end: _to),
    );
    if (r == null) return;
    _from = r.start;
    _to = r.end;
    _load();
  }

  double _nn(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

  /// Hóa đơn có khuyến mãi trong kỳ = hợp các hóa đơn của từng chương trình (một hóa đơn áp nhiều
  /// chương trình chỉ tính một lần, tiền giảm cộng dồn). Nguồn: report/orders từng chương trình.
  Future<List<Map<String, dynamic>>> _promoOrders() async {
    final items = ((_data?['items'] as List?) ?? const []).whereType<Map>().toList();
    final byId = <String, Map<String, dynamic>>{};
    for (final i in items) {
      final res = await _api.getPosPromotionReportOrders('${i['promotionId']}', _from, _to);
      if (res['isSuccess'] != true || res['data'] is! Map) {
        throw Exception(res['message']?.toString() ?? 'Không tải được danh sách hóa đơn');
      }
      for (final o in (((res['data'] as Map)['items'] as List?) ?? const []).whereType<Map>()) {
        final id = '${o['id']}';
        final cur = byId[id];
        if (cur == null) {
          byId[id] = {...Map<String, dynamic>.from(o), 'programs': <String>['${i['name']}']};
        } else {
          cur['discount'] = _nn(cur['discount']) + _nn(o['discount']);
          (cur['programs'] as List<String>).add('${i['name']}');
        }
      }
    }
    final list = byId.values.toList()
      ..sort((a, b) => '${b['at']}'.compareTo('${a['at']}'));
    return list;
  }

  /// [field]: discount / total — số bên phải mỗi hóa đơn.
  void _drillOrders(String title, String field, {String? note, String? total}) {
    showReportDrillSheet(
      context,
      title: title,
      subtitle: '${_dateFmt.format(_from)} → ${_dateFmt.format(_to)}',
      note: note,
      total: total,
      footer: 'Mỗi chương trình tải tối đa 500 hóa đơn mới nhất.',
      emptyText: 'Không có hóa đơn',
      load: () async {
        final list = await _promoOrders();
        final fmt = DateFormat('dd/MM HH:mm');
        return [
          for (final o in list)
            ReportDrillRow(
              title: '${o['orderNo']}${(o['customerName'] ?? '').toString().isEmpty ? '' : ' · ${o['customerName']}'}',
              subtitle: [
                if (DateTime.tryParse('${o['at']}') != null) fmt.format(DateTime.parse('${o['at']}')),
                (o['programs'] as List<String>).join(', '),
                if (field != 'discount') 'giảm ${_money.format(_nn(o['discount']))} đ',
              ].join(' · '),
              trailing: '${_money.format(_nn(o[field]))} đ',
              trailingColor: field == 'discount' ? Colors.red.shade700 : null,
              icon: Icons.receipt_long_outlined,
              onTap: () => PosReportOpen.sale(context, '${o['id']}'),
            ),
        ];
      },
    );
  }

  /// Lãi gộp theo chương trình (máy chủ chỉ trả lãi theo chương trình, không theo hóa đơn).
  void _drillProfit() {
    final items = ((_data?['items'] as List?) ?? const []).whereType<Map>().toList()
      ..sort((a, b) => _nn(b['profit']).compareTo(_nn(a['profit'])));
    final d = _data!;
    showReportDrillSheet(
      context,
      title: 'Lãi gộp HĐ có KM',
      subtitle: '${_dateFmt.format(_from)} → ${_dateFmt.format(_to)}',
      note: 'Lãi gộp = Doanh thu HĐ có KM − giá vốn = ${_money.format(_nn(d['promoRevenue']))} − '
          '${_money.format(_nn(d['promoRevenue']) - _nn(d['promoProfit']))} = ${_money.format(_nn(d['promoProfit']))} đ; '
          'biên ${_nn(d['promoMarginPct']).toStringAsFixed(1).replaceAll('.', ',')}%. '
          'Dưới đây là lãi theo từng chương trình — hóa đơn áp nhiều chương trình được tính ở mỗi chương trình.',
      rows: [
        for (final i in items)
          ReportDrillRow(
            title: '${i['name']}',
            subtitle: '${i['orders']} HĐ · doanh thu ${_money.format(_nn(i['revenue']))} đ'
                '${i['marginPct'] != null ? ' · biên ${_nn(i['marginPct']).toStringAsFixed(1).replaceAll('.', ',')}%' : ''}',
            trailing: '${_money.format(_nn(i['profit']))} đ',
            icon: Icons.local_offer_outlined,
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => PosPromotionOrdersPage(
                  promotionId: '${i['promotionId']}', name: '${i['name']}', from: _from, to: _to),
            )),
          ),
      ],
    );
  }

  String _delta(double cur, double prev) {
    if (prev <= 0) return cur > 0 ? 'mới phát sinh' : 'kỳ trước: 0';
    final pct = (cur - prev) / prev * 100;
    return '${pct >= 0 ? '+' : ''}${pct.toStringAsFixed(0)}% so với kỳ trước';
  }

  @override
  Widget build(BuildContext context) {
    List<Map<String, dynamic>> maps(dynamic v) =>
        ((v as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    final items = maps(_data?['items']);
    final unused = maps(_data?['unused']);
    final daily = maps(_data?['byDay']);
    double n(dynamic v) => v is num ? v.toDouble() : 0;
    final d = _data;
    final prev = d?['previous'] is Map ? Map<String, dynamic>.from(d!['previous'] as Map) : const <String, dynamic>{};
    final maxDay = daily.fold<double>(0, (m, e) => n(e['discount']) > m ? n(e['discount']) : m);
    return Scaffold(
      appBar: AppBar(title: Text(tr('Hiệu quả khuyến mãi'))),
      body: Column(children: [
        ListTile(
          leading: const Icon(Icons.date_range),
          title: Text('${_dateFmt.format(_from)} → ${_dateFmt.format(_to)}'),
          trailing: TextButton(onPressed: _pickRange, child: Text(tr('Đổi'))),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : d == null
                  ? Center(child: Text(tr('Không tải được báo cáo')))
                  : ListView(padding: const EdgeInsets.all(16), children: [
                      Wrap(spacing: 12, runSpacing: 12, children: [
                        _kpi('Hóa đơn có KM', '${d['orders'] ?? 0} / ${d['allOrders'] ?? 0}',
                            '${n(d['promoOrderRate']).toStringAsFixed(1).replaceAll('.', ',')}% tổng hóa đơn · ${_delta(n(d['orders']), n(prev['orders']))}',
                            onTap: () => _drillOrders('Hóa đơn có khuyến mãi', 'total',
                                note: 'Tỷ lệ = hóa đơn có KM ÷ tổng hóa đơn hoàn tất = ${d['orders'] ?? 0} ÷ ${d['allOrders'] ?? 0} = '
                                    '${n(d['promoOrderRate']).toStringAsFixed(1).replaceAll('.', ',')}%. Số bên phải là tiền hóa đơn.')),
                        _kpi('Tổng tiền giảm', '${_money.format(n(d['totalDiscount']))} đ',
                            '${n(d['discountRate']).toStringAsFixed(1).replaceAll('.', ',')}% giá trị hàng · ${_delta(n(d['totalDiscount']), n(prev['totalDiscount']))}',
                            onTap: () => _drillOrders('Tiền giảm khuyến mãi', 'discount',
                                total: 'Tổng ${_money.format(n(d['totalDiscount']))} đ',
                                note: '% giá trị hàng = tiền giảm ÷ (doanh thu HĐ có KM + tiền giảm) = '
                                    '${_money.format(n(d['totalDiscount']))} ÷ (${_money.format(n(d['promoRevenue']))} + '
                                    '${_money.format(n(d['totalDiscount']))}).')),
                        _kpi('HĐ bình quân có KM', '${_money.format(n(d['avgBillPromo']))} đ',
                            'không KM: ${_money.format(n(d['avgBillNormal']))} đ',
                            onTap: () => _drillOrders('HĐ bình quân có KM', 'total',
                                note: 'Bình quân = doanh thu HĐ có KM ÷ số HĐ có KM = ${_money.format(n(d['promoRevenue']))} ÷ '
                                    '${d['orders'] ?? 0} = ${_money.format(n(d['avgBillPromo']))} đ.\n'
                                    'Không KM = (tổng doanh thu − doanh thu HĐ có KM) ÷ (tổng HĐ − HĐ có KM) = '
                                    '(${_money.format(n(d['allRevenue']))} − ${_money.format(n(d['promoRevenue']))}) ÷ '
                                    '(${d['allOrders'] ?? 0} − ${d['orders'] ?? 0}).')),
                        _kpi('Doanh thu HĐ có KM', '${_money.format(n(d['promoRevenue']))} đ',
                            'trên tổng ${_money.format(n(d['allRevenue']))} đ',
                            onTap: () => _drillOrders('Doanh thu HĐ có KM', 'total',
                                total: 'Tổng ${_money.format(n(d['promoRevenue']))} đ')),
                        if (d['promoMarginPct'] != null)
                          _kpi('Lãi gộp HĐ có KM', '${_money.format(n(d['promoProfit']))} đ',
                              'biên ${n(d['promoMarginPct']).toStringAsFixed(1).replaceAll('.', ',')}% (đã trừ khuyến mãi) · HĐ không KM: ${n(d['normalMarginPct']).toStringAsFixed(1).replaceAll('.', ',')}%',
                              onTap: _drillProfit),
                      ]),
                      if (daily.any((e) => n(e['discount']) > 0)) ...[
                        const SizedBox(height: 20),
                        Text(tr('Tiền giảm theo ngày'), style: const TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 90,
                          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                            for (final e in daily)
                              Expanded(
                                child: Tooltip(
                                  message: '${e['date'].toString().substring(0, 10)}: ${e['orders']} HĐ · −${_money.format(n(e['discount']))} đ',
                                  child: Container(
                                    margin: const EdgeInsets.symmetric(horizontal: 1),
                                    height: maxDay <= 0 ? 0 : 4 + 82 * n(e['discount']) / maxDay,
                                    color: n(e['discount']) > 0 ? PosTheme.kiotBlue : Colors.transparent,
                                  ),
                                ),
                              ),
                          ]),
                        ),
                      ],
                      const SizedBox(height: 20),
                      Text(tr('Theo chương trình'), style: const TextStyle(fontWeight: FontWeight.w700)),
                      if (items.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Text(tr('Chưa có hóa đơn áp khuyến mãi trong khoảng này')),
                        ),
                      for (final i in items)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => PosPromotionOrdersPage(
                                promotionId: '${i['promotionId']}', name: '${i['name']}', from: _from, to: _to),
                          )),
                          title: Text('${i['name']}'),
                          subtitle: Text(tr(
                              '${i['orders']} hóa đơn · doanh thu ${_money.format(n(i['revenue']))} đ · bình quân ${_money.format(n(i['avgBill']))} đ/HĐ · giảm ${n(i['discountRate']).toStringAsFixed(1).replaceAll('.', ',')}% giá trị hàng'
                              '${i['marginPct'] != null ? ' · lãi gộp ${_money.format(n(i['profit']))} đ (${n(i['marginPct']).toStringAsFixed(1).replaceAll('.', ',')}%)' : ''}'
                              '\nBấm để xem từng hóa đơn')),
                          isThreeLine: true,
                          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(tr('−${_money.format(n(i['discount']))} đ'),
                                style: TextStyle(fontWeight: FontWeight.w700, color: Colors.red.shade700)),
                            const Icon(Icons.chevron_right),
                          ]),
                        ),
                      if (unused.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        Text(tr('Chưa phát sinh trong kỳ'), style: const TextStyle(fontWeight: FontWeight.w700)),
                        const SizedBox(height: 4),
                        Text(tr('Chương trình chưa có hóa đơn nào áp dụng — xem lại điều kiện, thời gian hoặc dừng nếu không còn cần.'),
                            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                        for (final u in unused)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            leading: Icon(u['isActive'] == true ? Icons.hourglass_empty : Icons.pause_circle_outline,
                                color: PosTheme.textSecondary),
                            title: Text('${u['name']}'),
                            subtitle: Text(tr('${PosPromotionTypes.label('${u['type']}')} · ${_statusOf(u)}')),
                          ),
                      ],
                    ]),
        ),
      ]),
    );
  }

  /// Đã hết hạn (quá ngày kết thúc) / đang bật / đã tắt — «đang bật» mà đã quá hạn dễ gây hiểu nhầm.
  String _statusOf(Map<String, dynamic> u) {
    final to = DateTime.tryParse('${u['validTo'] ?? ''}');
    final today = DateTime.now();
    if (to != null && DateTime(to.year, to.month, to.day).isBefore(DateTime(today.year, today.month, today.day))) {
      return 'đã hết hạn';
    }
    return u['isActive'] == true ? 'đang bật' : 'đã tắt';
  }

  Widget _kpi(String label, String value, String note, {VoidCallback? onTap}) => ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 220, maxWidth: 300),
        child: Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(label), style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
              const SizedBox(height: 2),
              Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: 2),
              Text(tr(note), style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary)),
            ]),
          ),
          ),
        ),
      );
}

/// Hóa đơn đã áp một chương trình trong kỳ — bấm để mở hóa đơn gốc.
class PosPromotionOrdersPage extends StatefulWidget {
  const PosPromotionOrdersPage(
      {super.key, required this.promotionId, required this.name, required this.from, required this.to});

  final String promotionId;
  final String name;
  final DateTime from;
  final DateTime to;

  @override
  State<PosPromotionOrdersPage> createState() => _PosPromotionOrdersPageState();
}

class _PosPromotionOrdersPageState extends State<PosPromotionOrdersPage> {
  final _api = ApiService();
  final _money = NumberFormat('#,###', 'vi_VN');
  final _fmt = DateFormat('dd/MM/yyyy HH:mm');
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _items = [];
  double _total = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await _api.getPosPromotionReportOrders(widget.promotionId, widget.from, widget.to);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        final d = Map<String, dynamic>.from(res['data'] as Map);
        _items = ((d['items'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        _total = (d['totalDiscount'] as num?)?.toDouble() ?? 0;
      } else {
        _error = res['message']?.toString() ?? 'Không tải được danh sách hóa đơn';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    double n(dynamic v) => v is num ? v.toDouble() : 0;
    return Scaffold(
      appBar: AppBar(title: Text(widget.name)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(tr(_error!)))
              : Column(children: [
                  ListTile(
                    title: Text(tr('${_items.length} hóa đơn · tổng giảm ${_money.format(_total)} đ')),
                    subtitle: Text(tr('Bấm một hóa đơn để xem chi tiết')),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: _items.isEmpty
                        ? Center(child: Text(tr('Không có hóa đơn nào trong kỳ')))
                        : ListView.separated(
                            itemCount: _items.length,
                            separatorBuilder: (_, __) => const Divider(height: 1),
                            itemBuilder: (_, i) {
                              final o = _items[i];
                              final at = DateTime.tryParse('${o['at']}');
                              return ListTile(
                                onTap: () => PosReportOpen.sale(context, '${o['id']}'),
                                title: Text('${o['orderNo']}${(o['customerName'] ?? '').toString().isEmpty ? '' : ' · ${o['customerName']}'}'),
                                subtitle: Text(tr('${at == null ? '' : _fmt.format(at)} · ${o['paymentMethod'] ?? ''}')),
                                trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                                  Text('${_money.format(n(o['total']))} đ', style: const TextStyle(fontWeight: FontWeight.w700)),
                                  Text(tr('giảm ${_money.format(n(o['discount']))} đ'),
                                      style: TextStyle(fontSize: 12, color: Colors.red.shade700)),
                                ]),
                              );
                            },
                          ),
                  ),
                ]),
    );
  }
}
