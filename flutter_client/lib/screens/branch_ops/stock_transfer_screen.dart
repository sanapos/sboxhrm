import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/api_datetime.dart';
import '../../utils/pos_qty_rules.dart';
import '../../utils/pos_stock_transfer_print.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_master_detail_layout.dart';
import '../../widgets/pos/pos_stock_move_tools.dart';
import '../../widgets/pos_barcode_scanner.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/page_top_actions.dart';
import 'branch_ops_ui.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';

final _dt = DateFormat('HH:mm dd/MM');

/// Chuyển kho giữa chi nhánh: danh sách phiếu + tạo / gửi / nhận / hủy.
class StockTransferScreen extends StatefulWidget {
  const StockTransferScreen({
    super.key,
    this.branchId,
    this.embedded = false,
    this.prefillProduct,
    this.prefillToBranchId,
  });

  /// Chỉ phiếu liên quan chi nhánh này (tab trong chi tiết chi nhánh).
  final String? branchId;
  final bool embedded;

  /// Mở sẵn màn tạo phiếu với 1 mặt hàng (từ Kho chi nhánh).
  final Map<String, dynamic>? prefillProduct;
  final String? prefillToBranchId;

  @override
  State<StockTransferScreen> createState() => _StockTransferScreenState();
}

class _StockTransferScreenState extends State<StockTransferScreen> {
  final _api = ApiService();
  int? _status;
  /// Lọc theo chi nhánh (chỉ khi mở màn chung, không phải tab trong chi tiết chi nhánh).
  String? _branchFilter;
  final _searchCtrl = TextEditingController();
  bool _loading = true;
  List<Map<String, dynamic>> _items = [];

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Tìm ngay trên danh sách đã tải (mã phiếu, chi nhánh, ghi chú, tên / mã hàng).
  List<Map<String, dynamic>> get _visible {
    final q = _searchCtrl.text.trim().toLowerCase();
    if (q.isEmpty) return _items;
    bool hit(Object? v) => '${v ?? ''}'.toLowerCase().contains(q);
    return [
      for (final t in _items)
        if (hit(t['transferNo']) ||
            hit(t['fromBranchName']) ||
            hit(t['toBranchName']) ||
            hit(t['note']) ||
            (t['lines'] as List? ?? const []).any((l) => hit((l as Map)['productName']) || hit(l['sku'])))
          t,
    ];
  }

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.prefillProduct != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openCreate(
            prefill: widget.prefillProduct,
            toBranchId: widget.prefillToBranchId,
          ));
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await _api.getStockTransfers(status: _status, branchId: widget.branchId ?? _branchFilter);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _items = r['isSuccess'] == true && r['data'] is List
          ? [for (final x in r['data'] as List) Map<String, dynamic>.from(x as Map)]
          : [];
    });
  }

  /// [copyFrom]: «Sao chép phiếu» — phiếu mới cùng kho đi / kho đến / hàng, chưa gửi.
  Future<void> _openCreate({Map<String, dynamic>? prefill, String? toBranchId, Map<String, dynamic>? copyFrom}) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => _CreateTransferPage(prefill: prefill, toBranchId: toBranchId, copyFrom: copyFrom),
    ));
    if (ok == true) _load();
  }

  /// Quyền tạo phiếu (lấy trong build) — nút «Sao chép phiếu».
  bool _canCreate = false;

  // ── Màn chia đôi (C20 ngang ≥1000dp): danh sách trái · chi tiết phiếu phải như T1 ──
  bool _md = false;
  String? _mdId;

  Map<String, dynamic>? get _mdTransfer {
    for (final t in _items) {
      if (t['id'].toString() == _mdId) return t;
    }
    return null;
  }

  Widget _buildMdPane() {
    final t = _mdTransfer;
    if (t == null) {
      return ColoredBox(
        color: SboxColors.slate50,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.local_shipping_outlined, size: 56, color: SboxColors.slate400),
            const SizedBox(height: 12),
            Text(tr('Chọn phiếu chuyển bên trái'), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(tr('Hàng trong phiếu và thao tác (gửi hàng, nhận hàng, hủy, in) hiện ở đây'),
                style: const TextStyle(fontSize: 13, color: SboxColors.slate500)),
          ]),
        ),
      );
    }
    return ColoredBox(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: _TransferDetailSheet(
          // Trạng thái đổi (gửi / nhận / hủy) → dựng lại với dữ liệu mới.
          key: ValueKey('tr-${t['id']}-${t['status']}'),
          transfer: t,
          onChanged: _load,
          onClose: () => setState(() => _mdId = null),
          onCopy: _canCreate ? (src) => _openCreate(copyFrom: src) : null,
        ),
      ),
    );
  }

  Future<void> _openDetail(Map<String, dynamic> t) async {
    if (_md) {
      setState(() => _mdId = t['id'].toString());
      return;
    }
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _TransferDetailSheet(
        transfer: t,
        onCopy: _canCreate ? (src) => _openCreate(copyFrom: src) : null,
      ),
    );
    if (changed == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    _md = !widget.embedded && MediaQuery.sizeOf(context).width >= 1000;
    _canCreate = context.watch<PermissionProvider>().canCreate('PosProducts');
    final listView = RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.fromLTRB(widget.embedded ? 0 : 14, 12, widget.embedded ? 0 : 14, 90),
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final f in const [(null, 'Tất cả'), (0, 'Nháp'), (1, 'Đang chuyển'), (2, 'Đã nhận'), (3, 'Đã hủy')])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(tr(f.$2)),
                    selected: _status == f.$1,
                    onSelected: (_) {
                      setState(() => _status = f.$1);
                      _load();
                    },
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: tr('Tìm mã phiếu, chi nhánh, hàng…'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            if (widget.branchId == null && BranchSession.instance.branches.length > 1) ...[
              const SizedBox(width: 8),
              _branchFilterButton(),
            ],
          ]),
          const SizedBox(height: 10),
          if (_loading)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else if (_items.isNotEmpty && _visible.isEmpty)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                child: Text(tr('Không có phiếu khớp «${_searchCtrl.text.trim()}»'),
                    style: const TextStyle(color: SboxColors.slate500)),
              ),
            )
          else if (_items.isEmpty)
            BranchBox(
              child: Column(children: [
                const Icon(Icons.local_shipping_outlined, size: 40, color: SboxColors.slate300),
                const SizedBox(height: 8),
                Text(tr('Chưa có phiếu chuyển kho'), style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(tr('Chuyển hàng từ chi nhánh dư sang chi nhánh thiếu — tổng tồn cửa hàng không đổi.'),
                    textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.slate500, fontSize: 12.5)),
              ]),
            )
          else
            for (final t in _visible) _card(t),
        ],
      ),
    );
    final list = _md
        ? PosMasterDetailLayout(
            prefsKey: 'stock_transfers',
            initialFraction: 0.42,
            minMasterWidth: 420,
            minDetailWidth: 460,
            master: listView,
            detail: _buildMdPane(),
          )
        : listView;
    // Chỉ người có quyền tạo (khớp API) mới thấy nút tạo phiếu.
    final canCreate = _canCreate;
    final fab = SboxFabExtended(
      onPressed: () => _openCreate(),
      icon: const Icon(Icons.add),
      label: Text(tr('Tạo phiếu chuyển')),
    );
    if (widget.embedded) {
      return Stack(children: [list, if (canCreate) Positioned(right: 0, bottom: 12, child: fab)]);
    }
    final inShell = HrmPageChrome.hideInPageTitle(context);
    final scaffold = Scaffold(
      backgroundColor: SboxColors.slate50,
      // Trong khung chính thanh trên đã có tiêu đề — không lặp.
      appBar: inShell ? null : AppBar(title: Text(tr('Chuyển kho chi nhánh'))),
      floatingActionButton: inShell || !canCreate ? null : fab,
      body: list,
    );
    if (!inShell) return scaffold;
    // Trong khung chính: dùng nút nổi chung của app (điện thoại) / thanh trên (máy tính).
    return RegisterPageTopActions(
      actions: [
        if (canCreate)
          HrmTopBarAction(
            icon: Icons.add,
            label: 'Tạo phiếu chuyển',
            primary: true,
            showLabel: true,
            onPressed: () => _openCreate(),
          ),
        HrmTopBarAction(icon: Icons.refresh, label: 'Làm mới', onPressed: _load),
      ],
      child: scaffold,
    );
  }

  Widget _branchFilterButton() {
    final branches = BranchSession.instance.branches;
    String? name;
    for (final b in branches) {
      if (b.id == _branchFilter) name = b.name;
    }
    final on = _branchFilter != null;
    return PopupMenuButton<String>(
      tooltip: tr('Lọc theo chi nhánh'),
      onSelected: (v) {
        setState(() => _branchFilter = v.isEmpty ? null : v);
        _load();
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: '', child: Text(tr('Mọi chi nhánh'))),
        for (final b in branches)
          PopupMenuItem(
            value: b.id,
            child: Text('${b.name}${b.isHeadquarter ? tr(' (trụ sở)') : ''}'),
          ),
      ],
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: on ? SboxColors.brand50 : Colors.white,
          border: Border.all(color: on ? SboxColors.brand500 : SboxColors.slate300),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.store_outlined, size: 18, color: on ? SboxColors.brand600 : SboxColors.slate500),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 120),
            child: Text(trLabel(name ?? 'Mọi CN'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w600, color: on ? SboxColors.brand600 : SboxColors.slate700)),
          ),
          const Icon(Icons.expand_more, size: 18),
        ]),
      ),
    );
  }

  Widget _card(Map<String, dynamic> t) {
    final status = (t['status'] as num?)?.toInt() ?? 0;
    final created = parseApiUtcDateTime(t['createdAt']);
    final selected = _md && t['id'].toString() == _mdId;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: selected ? SboxColors.brand50 : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: selected ? SboxColors.brand500 : SboxColors.slate200, width: selected ? 2 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openDetail(t),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Text(t['transferNo']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(width: 8),
              TransferStatusChip(status: status, label: t['statusLabel']?.toString() ?? ''),
              const Spacer(),
              if (created != null)
                Text(_dt.format(created.toLocal()), style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Flexible(child: Text(trLabel(t['fromBranchName']?.toString() ?? ''), style: const TextStyle(fontWeight: FontWeight.w600))),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 8),
                child: Icon(Icons.arrow_forward_rounded, size: 18, color: SboxColors.brand500),
              ),
              Flexible(child: Text(trLabel(t['toBranchName']?.toString() ?? ''), style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
            const SizedBox(height: 4),
            Text(
              tr('${(t['lines'] as List? ?? const []).length} mặt hàng · ${bQty(t['totalQty'])} đơn vị'
                  '${(t['note'] ?? '').toString().isNotEmpty ? ' · ${t['note']}' : ''}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600),
            ),
          ]),
        ),
      ),
    );
  }
}

/// ─────────────────────────── Chi tiết phiếu ───────────────────────────

List<Map<String, dynamic>> _maps(Object? v) =>
    [for (final x in (v as List? ?? const [])) Map<String, dynamic>.from(x as Map)];

List<String> _serialsOf(Map<String, dynamic> l) =>
    [for (final s in (l['serialNumbers'] as List? ?? const [])) s.toString()];

class _TransferDetailSheet extends StatefulWidget {
  const _TransferDetailSheet({super.key, required this.transfer, this.onChanged, this.onClose, this.onCopy});
  final Map<String, dynamic> transfer;

  /// «Sao chép phiếu» (null = không có quyền tạo phiếu).
  final ValueChanged<Map<String, dynamic>>? onCopy;

  /// Nhúng ở cột phải màn chia đôi: xong thao tác gọi [onChanged] (tải lại danh sách) thay vì đóng sheet.
  final VoidCallback? onChanged;
  final VoidCallback? onClose;

  @override
  State<_TransferDetailSheet> createState() => _TransferDetailSheetState();
}

class _TransferDetailSheetState extends State<_TransferDetailSheet> {
  final _api = ApiService();
  late final Map<String, dynamic> _t = widget.transfer;
  final Map<String, TextEditingController> _recv = {};

  /// Phần nhận thiếu từng dòng: 'return' (trả về kho đi) / 'writeoff' (ghi hao hụt).
  final Map<String, String> _action = {};

  /// Hàng có seri: các seri người nhận tích đã nhận (mặc định đủ).
  final Map<String, Set<String>> _ticked = {};
  bool _busy = false;

  @override
  void dispose() {
    for (final c in _recv.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, dynamic>> get _lines => [for (final l in (_t['lines'] as List? ?? const [])) Map<String, dynamic>.from(l as Map)];

  TextEditingController _ctrlOf(Map<String, dynamic> l) => _recv.putIfAbsent(
      l['id'].toString(), () => TextEditingController(text: PosQtyRules.formatInput(bNum(l['qty']))));

  Set<String> _tickedOf(Map<String, dynamic> l) =>
      _ticked.putIfAbsent(l['id'].toString(), () => _serialsOf(l).toSet());

  /// Số thực nhận đang nhập của dòng (hàng có seri = số seri đã tích).
  double _got(Map<String, dynamic> l) {
    if (_serialsOf(l).isNotEmpty) return _tickedOf(l).length.toDouble();
    return PosQtyRules.parse(_ctrlOf(l).text) ?? bNum(l['qty']);
  }

  void _receiveAll() {
    setState(() {
      for (final l in _lines) {
        _ctrlOf(l).text = PosQtyRules.formatInput(bNum(l['qty']));
        _ticked[l['id'].toString()] = _serialsOf(l).toSet();
        _action.remove(l['id'].toString());
      }
    });
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() call, String okMsg) async {
    setState(() => _busy = true);
    final r = await call();
    if (!mounted) return;
    setState(() => _busy = false);
    if (r['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(title: okMsg, message: _t['transferNo']?.toString() ?? '');
      final changed = widget.onChanged;
      if (changed != null) {
        changed();
      } else {
        Navigator.pop(context, true);
      }
    } else {
      NotificationOverlayManager().showError(title: 'Không thực hiện được', message: r['message']?.toString() ?? '');
    }
  }

  Future<void> _confirmReceive() async {
    final lines = _lines;
    final over = lines.where((l) => _got(l) > bNum(l['qty'])).toList();
    if (over.isNotEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Nhận nhiều hơn số gửi',
        message: tr('«${over.first['productName']}» chỉ gửi ${bQty(bNum(over.first['qty']))} — hàng dư nhập kho bằng phiếu nhập hoặc kiểm kho riêng'),
      );
      return;
    }
    final writeOff =
        lines.where((l) => _got(l) < bNum(l['qty']) && _action[l['id'].toString()] == 'writeoff').toList();
    if (writeOff.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Ghi hao hụt phần nhận thiếu?')),
          content: Text(tr('Phần thiếu của ${writeOff.length} mặt hàng được ghi hao hụt: trừ khỏi tồn kho cửa hàng, không trả về kho đi.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Ghi hao hụt'))),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _run(
        () => _api.receiveStockTransfer(_t['id'].toString(), lines: [
              for (final l in lines)
                {
                  'lineId': l['id'],
                  'receivedQty': _got(l),
                  'shortfallAction': _action[l['id'].toString()] ?? 'return',
                  if (_serialsOf(l).isNotEmpty) 'receivedSerials': _tickedOf(l).toList(),
                },
            ]),
        'Đã nhận hàng');
  }

  void _copy() {
    final cb = widget.onCopy;
    if (cb == null) return;
    // Mở dạng bảng dưới → đóng bảng trước khi mở màn tạo phiếu.
    if (widget.onChanged == null) Navigator.pop(context);
    cb(_t);
  }

  /// Hỏi lại trước khi hủy — phiếu đang chuyển thì hàng trả về kho đi.
  Future<void> _confirmCancel(int status) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy phiếu ${_t['transferNo'] ?? ''}?')),
        content: Text(tr(status == 1 ? 'Hàng đang chuyển sẽ trả về kho đi.' : 'Phiếu nháp sẽ bị hủy.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Hủy phiếu')),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _run(() => _api.cancelStockTransfer(_t['id'].toString()), 'Đã hủy phiếu');
    }
  }

  /// Dòng hàng khi nhận: số thực nhận (hàng có seri: tích seri), cảnh báo nhận dư, cách xử lý phần thiếu.
  Widget _receiveLine(Map<String, dynamic> l) {
    final id = l['id'].toString();
    final sent = bNum(l['qty']);
    final serials = _serialsOf(l);
    final got = _got(l);
    final over = got > sent;
    final short = sent - got;
    final action = _action[id] ?? 'return';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l['productName']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(tr('${l['sku'] ?? ''} · gửi ${bQty(sent)} ${l['unit'] ?? ''}'),
                  style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
            ]),
          ),
          if (serials.isNotEmpty)
            Text(tr('Nhận ${bQty(got)}/${bQty(sent)}'), style: const TextStyle(fontWeight: FontWeight.w800))
          else
            SizedBox(
              width: 90,
              child: TextField(
                controller: _ctrlOf(l),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textAlign: TextAlign.right,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  labelText: tr('Thực nhận'),
                  border: const OutlineInputBorder(),
                  errorText: over ? tr('Hơn số gửi') : null,
                ),
              ),
            ),
        ]),
        if (serials.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(tr('Tích các seri đã nhận:'), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final s in serials)
              FilterChip(
                label: Text(s, style: const TextStyle(fontSize: 12)),
                selected: _tickedOf(l).contains(s),
                visualDensity: VisualDensity.compact,
                onSelected: (v) => setState(() {
                  final set = _tickedOf(l);
                  v ? set.add(s) : set.remove(s);
                }),
              ),
          ]),
        ],
        if (over)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tr('Nhiều hơn số gửi (${bQty(sent)}) — sửa lại số thực nhận'),
                style: const TextStyle(fontSize: 12, color: SboxColors.danger)),
          )
        else if (short > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(tr('Thiếu ${bQty(short)}:'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.warningText)),
              ChoiceChip(
                label: Text(tr('Trả về kho đi')),
                selected: action == 'return',
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _action[id] = 'return'),
              ),
              ChoiceChip(
                label: Text(tr('Ghi hao hụt')),
                selected: action == 'writeoff',
                visualDensity: VisualDensity.compact,
                onSelected: (_) => setState(() => _action[id] = 'writeoff'),
              ),
            ]),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = (_t['status'] as num?)?.toInt() ?? 0;
    final s = BranchSession.instance;
    bool canUse(String? id) => s.canSeeAll || s.branches.any((b) => b.id == id);
    final canSend = status == 0 && canUse(_t['fromBranchId']?.toString());
    final canReceive = status == 1 && canUse(_t['toBranchId']?.toString());
    final canCancel = (status == 0 || status == 1) && canUse(_t['fromBranchId']?.toString());
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
            // Nhúng cột phải: chiếm hết chiều cao, nút thao tác ghim đáy.
            mainAxisSize: widget.onClose != null ? MainAxisSize.max : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          Flexible(
            fit: widget.onClose != null ? FlexFit.tight : FlexFit.loose,
            child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Text(_t['transferNo']?.toString() ?? '', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(width: 8),
              TransferStatusChip(status: status, label: _t['statusLabel']?.toString() ?? ''),
              const Spacer(),
              IconButton(
                tooltip: tr('In phiếu chuyển'),
                icon: const Icon(Icons.print_outlined),
                onPressed: () => printPosStockTransfer(context: context, transfer: _t),
              ),
              if (widget.onClose != null)
                IconButton(tooltip: tr('Đóng'), icon: const Icon(Icons.close), onPressed: widget.onClose),
            ]),
            const SizedBox(height: 6),
            Text('${_t['fromBranchName']} → ${_t['toBranchName']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Wrap(spacing: 12, runSpacing: 2, children: [
              for (final e in [
                ('Tạo', _t['createdAt'], _t['createdByName']),
                ('Gửi', _t['sentAt'], _t['sentByName']),
                ('Nhận', _t['receivedAt'], _t['receivedByName']),
              ])
                if (e.$2 != null)
                  Text(
                    '${tr(e.$1)}: ${_dt.format(parseApiUtcDateTime(e.$2)!)}${e.$3 != null ? ' · ${e.$3}' : ''}',
                    style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500),
                  ),
            ]),
            if ((_t['note'] ?? '').toString().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(tr('Ghi chú: ${_t['note']}'), style: const TextStyle(fontSize: 12.5)),
            ],
            PosDocQuickToolbar(
              padding: const EdgeInsets.only(top: 8),
              actions: [
                PosDocQuickAction(
                  Icons.table_view_outlined,
                  'Xuất Excel',
                  () => posExportStockDocExcel(_api,
                      kind: 'transfer',
                      id: _t['id'].toString(),
                      docNo: _t['transferNo']?.toString() ?? '',
                      filePrefix: 'ChuyenKho'),
                ),
                if (widget.onCopy != null) PosDocQuickAction(Icons.copy_outlined, 'Sao chép phiếu', _copy),
              ],
            ),
            const Divider(height: 22),
            if (canReceive)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _busy ? null : _receiveAll,
                  icon: const Icon(Icons.done_all_rounded, size: 18),
                  label: Text(tr('Nhận đủ tất cả')),
                ),
              ),
            for (final l in _lines)
              if (canReceive)
                _receiveLine(l)
              else
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(l['productName']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
                        Text(tr('${l['sku'] ?? ''} · gửi ${bQty(l['qty'])} ${l['unit'] ?? ''}'
                            '${l['receivedQty'] != null ? ' · nhận ${bQty(l['receivedQty'])}' : ''}'
                            '${bNum(l['writtenOffQty']) > 0 ? ' · hao hụt ${bQty(l['writtenOffQty'])}' : ''}'),
                            style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
                      ]),
                    ),
                    Text(bQty(l['qty']), style: const TextStyle(fontWeight: FontWeight.w800)),
                  ]),
                ),
            if (canReceive)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                    tr('Nhận thiếu: chọn trả phần thiếu về kho đi hoặc ghi hao hụt (hàng mất / hỏng trên đường).'),
                    style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
              ),
          ]),
            ),
          ),
          // Nút gửi / nhận / hủy ghim đáy — phiếu nhiều dòng không phải cuộn hết mới thấy.
          const Divider(height: 16),
            Row(children: [
              if (canCancel)
                TextButton.icon(
                  onPressed: _busy ? null : () => _confirmCancel(status),
                  style: TextButton.styleFrom(foregroundColor: SboxColors.danger),
                  icon: const Icon(Icons.close_rounded),
                  label: Text(tr(status == 1 ? 'Hủy & trả hàng về kho đi' : 'Hủy phiếu')),
                ),
              const Spacer(),
              if (canSend)
                FilledButton.icon(
                  onPressed: _busy ? null : () => _run(() => _api.sendStockTransfer(_t['id'].toString()), 'Đã gửi hàng'),
                  icon: const Icon(Icons.local_shipping_rounded),
                  label: Text(tr('Gửi hàng')),
                ),
              if (canReceive)
                FilledButton.icon(
                  onPressed: _busy ? null : _confirmReceive,
                  icon: const Icon(Icons.inventory_rounded),
                  label: Text(tr('Xác nhận đã nhận')),
                ),
            ]),
        ]),
      ),
    );
  }
}

// ─────────────────────────── Tạo phiếu ───────────────────────────

class _CreateTransferPage extends StatefulWidget {
  const _CreateTransferPage({this.prefill, this.toBranchId, this.copyFrom});
  final Map<String, dynamic>? prefill;
  final String? toBranchId;

  /// «Sao chép phiếu»: điền sẵn kho đi / kho đến / ghi chú / hàng của phiếu này.
  final Map<String, dynamic>? copyFrom;

  @override
  State<_CreateTransferPage> createState() => _CreateTransferPageState();
}

/// ĐVT chọn được cho một dòng: đơn vị cơ bản, ĐVT phụ (unitId) hoặc biến thể chỉ-ĐVT (variantId) — server quy đổi.
class _UnitOpt {
  const _UnitOpt(this.key, this.name, this.rate, {this.unitId, this.variantId});
  final String key;
  final String name;
  final double rate;
  final String? unitId;
  final String? variantId;
}

/// ĐVT của mặt hàng [item] (GET stock/items): cơ bản trước, rồi ĐVT phụ, rồi biến thể chỉ-ĐVT (không áp cho dòng
/// biến thể size / màu).
List<_UnitOpt> _unitOptions(Map<String, dynamic> item, {required bool variantLine}) => [
      _UnitOpt('', item['unit']?.toString() ?? '', 1),
      for (final u in _maps(item['units']))
        if (bNum(u['conversionRate']) > 0)
          _UnitOpt('u:${u['id']}', u['name']?.toString() ?? '', bNum(u['conversionRate']), unitId: u['id'].toString()),
      if (!variantLine)
        for (final v in _maps(item['variants']))
          if (v['unitOnly'] == true && bNum(v['conversionRate']) > 0)
            _UnitOpt('v:${v['id']}', (v['unitName'] ?? v['name'] ?? '').toString(), bNum(v['conversionRate']),
                variantId: v['id'].toString()),
    ];

class _Line {
  _Line({
    required this.productId,
    required this.variantId,
    required this.name,
    required this.code,
    required this.units,
    required this.baseAvailable,
    this.unitIndex = 0,
    double qty = 1,
  })  : _value = qty,
        ctrl = TextEditingController(text: PosQtyRules.formatInput(qty));
  final String productId;

  /// Biến thể size / màu (null = hàng không biến thể).
  final String? variantId;
  final String name;
  final String code;
  final List<_UnitOpt> units;
  int unitIndex;

  /// Tồn kho đi theo đơn vị cơ bản (của biến thể nếu là dòng biến thể).
  double baseAvailable;
  double _value;

  /// Ô gõ số lượng — đồng bộ với nút +/−.
  final TextEditingController ctrl;

  String get key => '$productId|${variantId ?? ''}';
  _UnitOpt get unit => units[unitIndex.clamp(0, units.length - 1)];
  double get available => unit.rate > 0 ? baseAvailable / unit.rate : baseAvailable;
  bool get over => _value * unit.rate > baseAvailable + 1e-9;

  double get qty => _value;
  set qty(double v) {
    _value = v < 0 ? 0 : v;
    ctrl.text = PosQtyRules.formatInput(_value);
  }

  void setFromText(String t) {
    // «1.5» gõ tay trước thành 15 (bỏ dấu chấm coi như nhóm nghìn).
    _value = PosQtyRules.parse(t) ?? 0;
  }

  Map<String, dynamic> toJson() => {
        'productId': productId,
        'variantId': variantId ?? unit.variantId,
        'unitId': unit.unitId,
        'qty': _value,
      };
}

class _CreateTransferPageState extends State<_CreateTransferPage> {
  final _api = ApiService();
  final _note = TextEditingController();
  final _search = TextEditingController();
  Timer? _debounce;
  String? _from;
  String? _to;
  final List<_Line> _lines = [];
  List<Map<String, dynamic>> _results = [];
  bool _searching = false;
  bool _saving = false;
  bool _bulkBusy = false;

  @override
  void initState() {
    super.initState();
    final s = BranchSession.instance;
    _to = widget.toBranchId;
    // Kho đi mặc định: trụ sở (nếu kho đến là chi nhánh khác) hoặc chi nhánh đang thao tác.
    _from = (s.headquarterId != null && s.headquarterId != _to && s.branches.any((b) => b.id == s.headquarterId))
        ? s.headquarterId
        : s.writeBranchId;
    if (_from == _to) {
      _from = s.branches.firstWhere((b) => b.id != _to, orElse: () => s.branches.first).id;
    }
    // Chưa chọn kho đến (mở từ nút «+») → lấy sẵn chi nhánh khác kho đi, đỡ phải chọn mới lưu được.
    _to ??= s.branches.where((b) => b.id != _from).map((b) => b.id).firstOrNull;
    final cp = widget.copyFrom;
    if (cp != null) {
      final f = cp['fromBranchId']?.toString();
      final t = cp['toBranchId']?.toString();
      if (s.branches.any((b) => b.id == f)) _from = f;
      if (t != _from && s.branches.any((b) => b.id == t)) {
        _to = t;
      } else if (_to == _from) {
        _to = s.branches.where((b) => b.id != _from).map((b) => b.id).firstOrNull;
      }
      _note.text = cp['note']?.toString() ?? '';
      final src = _maps(cp['lines']);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _addBatch([
          for (final l in src)
            if (bNum(l['qty']) > 0)
              (
                productId: l['productId'].toString(),
                variantId: l['variantId']?.toString(),
                unitId: null,
                qty: bNum(l['qty']),
                label: l['productName']?.toString() ?? '',
              ),
        ], warnOver: true);
      });
    }
    final p = widget.prefill;
    if (p != null) {
      // Hàng có biến thể → hỏi chọn biến thể sau khi màn dựng xong.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addProduct(p['productId'].toString(), variantId: p['variantId']?.toString());
      });
    }
    _doSearch();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _note.dispose();
    _search.dispose();
    for (final l in _lines) {
      l.ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _doSearch() async {
    if (_from == null) return;
    setState(() => _searching = true);
    final r = await _api.getBranchStock(branchId: _from, search: _search.text, filter: 'instock', pageSize: 30);
    if (!mounted) return;
    setState(() {
      _searching = false;
      _results = _maps((r['data'] as Map?)?['items']);
    });
  }

  String _branchName(String? id) {
    for (final b in BranchSession.instance.branches) {
      if (b.id == id) return b.name;
    }
    return '';
  }

  /// Thêm nhiều dòng một lần (nhập Excel, gợi ý tồn thấp, sao chép phiếu): cùng hàng + biến thể → cộng dồn,
  /// quy theo ĐVT của dòng đang có.
  Future<void> _addBatch(
    List<({String productId, String? variantId, String? unitId, double qty, String label})> adds, {
    bool warnOver = false,
  }) async {
    if (_from == null || adds.isEmpty) return;
    setState(() => _bulkBusy = true);
    final r = await _api.getTransferStockItems(
        branchId: _from, productIds: {for (final a in adds) a.productId}.toList());
    if (!mounted) return;
    setState(() => _bulkBusy = false);
    if (r['isSuccess'] != true) {
      NotificationOverlayManager()
          .showError(title: 'Không tải được tồn kho đi', message: r['message']?.toString() ?? '');
      return;
    }
    final byId = {for (final it in _maps(r['data'])) it['productId'].toString(): it};
    var added = 0, merged = 0;
    final failed = <String>[];
    setState(() {
      for (final a in adds) {
        final it = byId[a.productId];
        if (it == null || a.qty <= 0) {
          failed.add(a.label);
          continue;
        }
        final variants = _maps(it['variants']);
        final m = a.variantId == null ? null : variants.where((v) => v['id'].toString() == a.variantId).firstOrNull;
        Map<String, dynamic>? variant;
        var unitKey = (a.unitId ?? '').isNotEmpty ? 'u:${a.unitId}' : '';
        if (m != null && m['unitOnly'] == true) {
          unitKey = 'v:${a.variantId}';
        } else if (m != null) {
          variant = m;
        }
        // Hàng có biến thể size / màu mà dòng không ghi biến thể → bỏ (phải chọn tay).
        if (variant == null && variants.any((v) => v['unitOnly'] != true)) {
          failed.add(a.label);
          continue;
        }
        final units = _unitOptions(it, variantLine: variant != null);
        final ui = units.indexWhere((u) => u.key == unitKey);
        if (ui < 0 && unitKey.isNotEmpty) {
          failed.add(a.label);
          continue;
        }
        final unitIndex = ui < 0 ? 0 : ui;
        final key = '${a.productId}|${variant?['id'] ?? ''}';
        final exist = _lines.where((l) => l.key == key).firstOrNull;
        if (exist != null) {
          final rate = units[unitIndex].rate, er = exist.unit.rate;
          exist.qty = exist.qty + (er > 0 ? a.qty * rate / er : a.qty);
          merged++;
          continue;
        }
        _lines.add(_Line(
          productId: a.productId,
          variantId: variant?['id']?.toString(),
          name: variant == null ? (it['name']?.toString() ?? '') : '${it['name'] ?? ''} - ${variant['name'] ?? ''}',
          code: ((variant?['skuCode'] ?? '').toString().isNotEmpty ? variant!['skuCode'] : it['productCode'] ?? '')
              .toString(),
          units: units,
          unitIndex: unitIndex,
          baseAvailable: bNum(variant == null ? it['qty'] : variant['qty']),
          qty: a.qty,
        ));
        added++;
      }
    });
    posReportBulkAdd(added: added, merged: merged, failed: failed);
    final over = _lines.where((l) => l.over).length;
    if (warnOver && over > 0) {
      NotificationOverlayManager().showWarning(
          title: 'Vượt tồn kho đi', message: tr('$over dòng vượt tồn kho đi — sửa số lượng trước khi gửi'));
    }
  }

  Future<void> _importExcel() async {
    if (_from == null) return;
    final lines = await posPickDocLinesFromExcel(
      context,
      purpose: 'transfer',
      branchId: _from,
      title: tr('Chuyển kho: nhập từ Excel / Dán'),
    );
    if (lines == null || !mounted) return;
    await _addBatch([
      for (final l in lines)
        (productId: l.productId!, variantId: l.variantId, unitId: l.unitId, qty: l.qty, label: l.displayName),
    ]);
  }

  Future<void> _suggest() async {
    if (_from == null || _to == null || _from == _to) {
      NotificationOverlayManager().showWarning(title: 'Chọn kho', message: tr('Chọn kho đi và kho đến khác nhau'));
      return;
    }
    final picked = await showPosTransferSuggestPicker(context, _api,
        fromBranchId: _from!, toBranchId: _to!, fromName: _branchName(_from), toName: _branchName(_to));
    if (picked == null || picked.isEmpty || !mounted) return;
    await _addBatch([
      for (final s in picked)
        (productId: s.productId, variantId: s.variantId, unitId: null, qty: s.suggestQty, label: s.displayName),
    ]);
  }

  Widget _quickToolbar() => PosDocQuickToolbar(
        actions: [
          PosDocQuickAction(Icons.upload_file_outlined, 'Nhập từ Excel / Dán', _bulkBusy ? null : _importExcel),
          PosDocQuickAction(Icons.download_outlined, 'Tải file mẫu',
              () => posDownloadDocLineTemplateFile(_api, 'transfer', fileName: 'Mau_chuyen_kho.xlsx')),
          PosDocQuickAction(Icons.trending_down_rounded, 'Gợi ý theo tồn thấp', _bulkBusy ? null : _suggest),
        ],
      );

  /// Đổi kho đi → cập nhật số tồn có thể chuyển của đúng các mặt hàng / biến thể đang có trong phiếu.
  Future<void> _refreshAvailability() async {
    if (_from == null || _lines.isEmpty) return;
    final r = await _api.getTransferStockItems(
        branchId: _from, productIds: {for (final l in _lines) l.productId}.toList());
    if (!mounted || r['isSuccess'] != true) return;
    final byId = {for (final it in _maps(r['data'])) it['productId'].toString(): it};
    setState(() {
      for (final l in _lines) {
        final it = byId[l.productId];
        if (it == null) {
          l.baseAvailable = 0;
        } else if (l.variantId == null) {
          l.baseAvailable = bNum(it['qty']);
        } else {
          final v = _maps(it['variants']).where((v) => v['id'].toString() == l.variantId).firstOrNull;
          l.baseAvailable = bNum(v?['qty']);
        }
      }
    });
  }

  /// Hàng có biến thể (size, màu…) → hỏi chọn biến thể, hiện tồn kho đi của từng biến thể.
  Future<String?> _pickVariant(Map<String, dynamic> item) {
    final variants = _maps(item['variants']).where((v) => v['unitOnly'] != true).toList();
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(tr('Chọn biến thể · ${item['name'] ?? ''}')),
        children: [
          for (final v in variants)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, v['id'].toString()),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(v['name']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
                    if ((v['skuCode'] ?? '').toString().isNotEmpty)
                      Text(v['skuCode'].toString(), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
                  ]),
                ),
                Text(tr('kho đi còn ${bQty(bNum(v['qty']))}'),
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: bNum(v['qty']) > 0 ? SboxColors.slate900 : SboxColors.danger)),
              ]),
            ),
        ],
      ),
    );
  }

  /// Thêm 1 đơn vị mặt hàng [productId] (đã có dòng → +1). Hàng có biến thể: [variantId] (quét mã biến thể)
  /// hoặc hỏi chọn. [unitId] / biến thể chỉ-ĐVT → chọn sẵn ĐVT đó.
  Future<void> _addProduct(String productId,
      {Map<String, dynamic>? item, String? variantId, String? unitId}) async {
    if (_from == null) return;
    if (item == null) {
      final r = await _api.getTransferStockItems(branchId: _from, productIds: [productId]);
      if (!mounted) return;
      final items = r['isSuccess'] == true ? _maps(r['data']) : const <Map<String, dynamic>>[];
      item = items.firstOrNull;
    }
    if (item == null) {
      NotificationOverlayManager()
          .showWarning(title: 'Không tìm thấy hàng', message: tr('Hàng không còn hoặc không phải hàng hóa có tồn kho'));
      return;
    }
    final it = item;
    final variants = _maps(it['variants']);
    final real = variants.where((v) => v['unitOnly'] != true).toList();
    String? vid;
    var unitKey = unitId != null ? 'u:$unitId' : '';
    if (variantId != null) {
      final m = variants.where((v) => v['id'].toString() == variantId).firstOrNull;
      if (m != null && m['unitOnly'] == true) {
        unitKey = 'v:$variantId';
      } else if (m != null) {
        vid = variantId;
      }
    }
    if (real.isNotEmpty && vid == null) {
      vid = await _pickVariant(it);
      if (vid == null || !mounted) return;
      if (unitKey.startsWith('v:')) unitKey = '';
    }
    final variant = vid == null ? null : real.where((v) => v['id'].toString() == vid).firstOrNull;
    final units = _unitOptions(it, variantLine: variant != null);
    final unitIndex = units.indexWhere((u) => u.key == unitKey);
    final key = '$productId|${variant?['id'] ?? ''}';
    setState(() {
      final exist = _lines.where((l) => l.key == key).firstOrNull;
      if (exist != null) {
        exist.qty += 1;
        return;
      }
      _lines.add(_Line(
        productId: productId,
        variantId: variant?['id']?.toString(),
        name: variant == null ? (it['name']?.toString() ?? '') : '${it['name'] ?? ''} - ${variant['name'] ?? ''}',
        code: ((variant?['skuCode'] ?? '').toString().isNotEmpty ? variant!['skuCode'] : it['productCode'] ?? '')
            .toString(),
        units: units,
        unitIndex: unitIndex < 0 ? 0 : unitIndex,
        baseAvailable: bNum(variant == null ? it['qty'] : variant['qty']),
      ));
    });
  }

  /// Máy quét (gõ mã + Enter vào ô tìm) hoặc camera: mã hàng / mã vạch hàng, biến thể hoặc ĐVT → thêm 1.
  Future<void> _addByCode(String raw) async {
    final code = raw.trim();
    if (code.isEmpty || _from == null) return;
    final r = await _api.lookupTransferStock(branchId: _from, code: code);
    if (!mounted) return;
    final data = r['isSuccess'] == true && r['data'] is Map ? Map<String, dynamic>.from(r['data'] as Map) : null;
    if (data == null) {
      NotificationOverlayManager().showWarning(
        title: 'Không tìm thấy hàng',
        message: tr('«$code» không khớp mã hàng / mã vạch nào — chọn hàng trong danh sách bên dưới'),
      );
      _search.text = code;
      _doSearch();
      return;
    }
    await _addProduct(data['productId'].toString(),
        item: data,
        variantId: data['matchedVariantId']?.toString(),
        unitId: data['matchedUnitId']?.toString());
    if (!mounted) return;
    _search.clear();
    _doSearch();
  }

  Future<void> _scanCamera() async {
    final code = await scanBarcodeWithCamera(context);
    if (code != null && mounted) await _addByCode(code);
  }

  Future<void> _save(bool sendNow) async {
    if (_from == null || _to == null || _from == _to) {
      NotificationOverlayManager().showWarning(title: 'Chọn kho', message: tr('Chọn kho đi và kho đến khác nhau'));
      return;
    }
    final lines = _lines.where((l) => l.qty > 0).toList();
    if (lines.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Chưa có hàng', message: tr('Thêm hàng cần chuyển'));
      return;
    }
    final over = lines.where((l) => l.over).toList();
    if (sendNow && over.isNotEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Vượt tồn kho đi',
          message: tr('«${over.first.name}» chỉ còn ${bQty(over.first.available)} ${over.first.unit.name}'));
      return;
    }
    setState(() => _saving = true);
    final r = await _api.createStockTransfer({
      'fromBranchId': _from,
      'toBranchId': _to,
      'note': _note.text.trim(),
      'sendNow': sendNow,
      'lines': [for (final l in lines) l.toJson()],
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (r['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
          title: sendNow ? 'Đã gửi hàng' : 'Đã lưu nháp', message: (r['data'] as Map?)?['transferNo']?.toString() ?? '');
      Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(title: 'Không tạo được phiếu', message: r['message']?.toString() ?? '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = BranchSession.instance;
    DropdownButtonFormField<String> branchPick(String label, String? value, ValueChanged<String?> onChanged) =>
        DropdownButtonFormField<String>(
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(labelText: tr(label), isDense: true, border: const OutlineInputBorder()),
          items: [
            for (final b in s.branches)
              // 1 dòng + «…»: tên dài xuống dòng thì ô chọn chỉ còn chữ đầu («QA» thay vì «QA Retail …»).
              DropdownMenuItem(
                value: b.id,
                child: Text('${b.name}${b.isHeadquarter ? tr(' (trụ sở)') : ''}',
                    maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged,
        );
    final totalQty = _lines.fold<double>(0, (a, l) => a + l.qty);
    return Scaffold(
      backgroundColor: SboxColors.slate50,
      appBar: AppBar(
          title: Text(tr(widget.copyFrom == null ? 'Tạo phiếu chuyển kho' : 'Sao chép phiếu chuyển kho'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 110),
        children: [
          BranchBox(
            child: Column(children: [
              Row(children: [
                Expanded(
                  child: branchPick('Kho đi', _from, (v) {
                    setState(() => _from = v);
                    _refreshAvailability();
                    _doSearch();
                  }),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: Icon(Icons.arrow_forward_rounded, color: SboxColors.brand500),
                ),
                Expanded(child: branchPick('Kho đến', _to, (v) => setState(() => _to = v))),
              ]),
              if (s.branches.length < 2)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(tr('Cửa hàng mới có 1 kho — cần thêm chi nhánh mới chuyển kho được.'),
                      style: const TextStyle(fontSize: 12, color: SboxColors.warningText)),
                ),
              const SizedBox(height: 10),
              TextField(
                controller: _note,
                decoration: InputDecoration(
                  isDense: true,
                  labelText: tr('Ghi chú (tùy chọn)'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ]),
          ),
          const SizedBox(height: 12),
          BranchBox(
            title: 'Hàng chuyển (${_lines.length})',
            trailing: Text(tr('Tổng ${bQty(totalQty)}'), style: const TextStyle(fontWeight: FontWeight.w700)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _quickToolbar(),
              if (_bulkBusy) const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 10),
              if (_lines.isEmpty)
                Text(tr('Chọn hàng từ danh sách bên dưới'), style: const TextStyle(color: SboxColors.slate500))
              else
                Column(children: [
                    for (final l in _lines)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(children: [
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(l.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                              Text(tr('${l.code} · kho đi còn ${bQty(l.available)} ${l.unit.name}'),
                                  style: TextStyle(fontSize: 12, color: l.over ? SboxColors.danger : SboxColors.slate500)),
                            ]),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() => l.qty = l.qty - 1),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          SizedBox(
                            width: 64,
                            child: TextField(
                              controller: l.ctrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontWeight: FontWeight.w800),
                              decoration: const InputDecoration(
                                isDense: true,
                                border: OutlineInputBorder(),
                                contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                              ),
                              onChanged: (t) => setState(() => l.setFromText(t)),
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() => l.qty += 1),
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                          if (l.units.length > 1)
                            DropdownButton<int>(
                              value: l.unitIndex,
                              isDense: true,
                              underline: const SizedBox.shrink(),
                              items: [
                                for (var i = 0; i < l.units.length; i++)
                                  DropdownMenuItem(value: i, child: Text(trLabel(l.units[i].name))),
                              ],
                              onChanged: (i) => setState(() => l.unitIndex = i ?? 0),
                            ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() {
                              _lines.remove(l);
                              l.ctrl.dispose();
                            }),
                            icon: const Icon(Icons.delete_outline, color: SboxColors.danger),
                          ),
                        ]),
                      ),
                  ]),
            ]),
          ),
          const SizedBox(height: 12),
          BranchBox(
            title: 'Thêm hàng từ kho đi',
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              TextField(
                controller: _search,
                onChanged: (_) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 350), _doSearch);
                },
                onSubmitted: _addByCode,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: tr('Tìm hoặc quét mã vạch hàng ở kho đi…'),
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: tr('Quét mã vạch bằng camera'),
                    icon: const Icon(Icons.qr_code_scanner),
                    onPressed: _scanCamera,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              if (_searching)
                const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
              else if (_results.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(tr('Không có hàng còn tồn phù hợp'), style: const TextStyle(color: SboxColors.slate500)),
                )
              else
                for (final it in _results)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(it['name']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(tr('${it['productCode'] ?? ''} · còn ${bQty(it['qty'])} ${it['unit'] ?? ''}')),
                    trailing: IconButton(
                      onPressed: () => _addProduct(it['productId'].toString()),
                      icon: const Icon(Icons.add_circle_rounded, color: SboxColors.brand500),
                    ),
                    onTap: () => _addProduct(it['productId'].toString()),
                  ),
              const SizedBox(height: 4),
              Text(tr('Hàng có biến thể (size, màu…): chọn biến thể khi thêm — quét mã vạch của biến thể sẽ chọn sẵn.'),
                  style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
            ]),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
          child: Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : () => _save(false),
                child: Text(tr('Lưu nháp')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: FilledButton.icon(
                onPressed: _saving ? null : () => _save(true),
                icon: _saving
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.local_shipping_rounded),
                label: Text(tr('Gửi hàng ngay')),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
