import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_tr.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/api_datetime.dart';
import 'pos_sale_order_helpers.dart';
import 'pos_theme.dart';

/// Kết quả «Xóa hoàn toàn đơn hàng» thành công.
class PosSalePurgeResult {
  const PosSalePurgeResult({required this.orderNo, required this.documentCount});

  final String orderNo;
  final int documentCount;
}

/// Hộp «Xóa hoàn toàn đơn hàng»: tự gọi xem trước (purge-preview), liệt kê chứng từ bị xóa,
/// cảnh báo ca thu ngân đã chốt / ngày đã qua, rồi gọi purge. Trả về null khi đóng / không xóa.
///
/// Chữ từ máy chủ (typeLabel, blockers, effects.lines, nhãn ca) là dữ liệu — không bọc tr().
Future<PosSalePurgeResult?> showPosSalePurgeDialog(
  BuildContext context, {
  required String orderId,
  String? orderNo,
  ApiService? api,
}) {
  return showDialog<PosSalePurgeResult>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PosSalePurgeDialog(
      api: api ?? ApiService(),
      orderId: orderId,
      orderNo: orderNo,
    ),
  );
}

class _PosSalePurgeDialog extends StatefulWidget {
  const _PosSalePurgeDialog({
    required this.api,
    required this.orderId,
    this.orderNo,
  });

  final ApiService api;
  final String orderId;
  final String? orderNo;

  @override
  State<_PosSalePurgeDialog> createState() => _PosSalePurgeDialogState();
}

class _PosSalePurgeDialogState extends State<_PosSalePurgeDialog> {
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _reasonCtrl = TextEditingController();

  bool _loading = true;
  String? _loadError;
  Map<String, dynamic>? _preview;
  bool _ack = false;
  bool _submitting = false;
  String? _reasonError;
  String? _submitError;

  /// Thông báo 409 (chứng từ đã đổi từ lúc xem trước) — hiện sau khi tải lại.
  String? _conflictMsg;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    final res = await widget.api.getPosSalePurgePreview(widget.orderId);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _preview = Map<String, dynamic>.from(res['data'] as Map);
        // Chứng từ có thể đã đổi — buộc xác nhận lại.
        _ack = false;
      } else {
        _preview = null;
        _loadError = res['message']?.toString() ?? tr('Không tải được danh sách chứng từ');
      }
    });
  }

  // ── Đọc dữ liệu ──

  static num _n(dynamic v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

  static String _s(dynamic v) => v == null ? '' : v.toString().trim();

  static List<Map<String, dynamic>> _maps(dynamic v) => v is List
      ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : const [];

  static List<String> _strings(dynamic v) => v is List
      ? v.map((e) => _s(e)).where((e) => e.isNotEmpty).toList()
      : const [];

  String _money(num v) => _moneyFmt.format(v);

  /// «−200.000» / «+50.000» / «0».
  String _signedMoney(num v) {
    if (v < 0) return '−${_money(-v)}';
    if (v > 0) return '+${_money(v)}';
    return '0';
  }

  Map<String, dynamic> get _p => _preview ?? const {};
  List<String> get _blockers => _strings(_p['blockers']);
  bool get _requiresOwner => _p['requiresOwner'] == true;
  bool get _isOwner => _p['isOwner'] == true;
  bool get _requireReason => _p['requireReason'] == true;
  bool get _ownerBlocked => _requiresOwner && !_isOwner;
  bool get _canPurge => _preview != null && _p['canPurge'] != false && _blockers.isEmpty && !_ownerBlocked;

  String get _orderNo {
    final fromPreview = _s(_p['orderNo']);
    if (fromPreview.isNotEmpty) return fromPreview;
    return (widget.orderNo ?? '').trim();
  }

  Future<void> _submit() async {
    if (!_canPurge || !_ack || _submitting) return;
    final reason = _reasonCtrl.text.trim();
    if (_requireReason && reason.isEmpty) {
      setState(() => _reasonError = tr('Vui lòng nhập lý do xóa'));
      return;
    }
    setState(() {
      _submitting = true;
      _submitError = null;
      _conflictMsg = null;
    });
    final res = await widget.api.purgePosSale(
      widget.orderId,
      acknowledgeClosedShifts: _ack,
      reason: reason.isEmpty ? null : reason,
      expectedDocumentCount: _n(_p['checkCount'] ?? _p['documentCount']).toInt(),
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final data = res['data'] is Map ? Map<String, dynamic>.from(res['data'] as Map) : const <String, dynamic>{};
      final no = _s(data['orderNo']).isNotEmpty ? _s(data['orderNo']) : _orderNo;
      Navigator.of(context).pop(PosSalePurgeResult(
        orderNo: no,
        documentCount: _n(data['documentCount'] ?? _p['documentCount']).toInt(),
      ));
      return;
    }
    final msg = res['message']?.toString() ?? tr('Không xóa được đơn hàng');
    if (res['statusCode'] == 409) {
      setState(() {
        _submitting = false;
        _conflictMsg = msg;
      });
      await _loadPreview();
      return;
    }
    setState(() {
      _submitting = false;
      _submitError = msg;
    });
  }

  // ── Giao diện ──

  @override
  Widget build(BuildContext context) {
    final narrow = MediaQuery.sizeOf(context).width < 480;
    return PopScope(
      canPop: !_submitting,
      child: Dialog(
        insetPadding: EdgeInsets.symmetric(horizontal: narrow ? 8 : 40, vertical: narrow ? 12 : 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              const Divider(height: 1),
              Flexible(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(narrow ? 12 : 16, 12, narrow ? 12 : 16, 12),
                  child: _loading
                      ? _buildLoading()
                      : _preview == null
                          ? _buildLoadError()
                          : _buildBody(),
                ),
              ),
              const Divider(height: 1),
              _buildFooter(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      child: Row(
        children: [
          const Icon(Icons.delete_forever_outlined, color: SboxColors.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr('Xóa hoàn toàn đơn hàng'),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          IconButton(
            tooltip: tr('Đóng'),
            icon: const Icon(Icons.close),
            onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          ),
        ],
      ),
    );
  }

  Widget _buildLoading() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 12),
          Text(
            tr('Đang kiểm tra chứng từ liên quan…'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: PosTheme.textSecondary),
          ),
        ],
      ),
    );
  }

  Widget _buildLoadError() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _loadError ?? tr('Không tải được danh sách chứng từ'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: SboxColors.dangerText),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _loadPreview,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(tr('Thử lại')),
          ),
        ],
      ),
    );
  }

  Widget _box({
    required Color bg,
    required Color fg,
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: fg.withAlpha(90)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 6),
              Expanded(
                child: Text(title, style: TextStyle(color: fg, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          if (children.isNotEmpty) const SizedBox(height: 6),
          ...children,
        ],
      ),
    );
  }

  Widget _bullet(String text, {Color? color, FontWeight? weight}) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('• ', style: TextStyle(color: color)),
          Expanded(child: Text(text, style: TextStyle(color: color, fontWeight: weight))),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(text, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
    );
  }

  Widget _chip(String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
      child: Text(text, style: TextStyle(fontSize: 11, color: fg, fontWeight: FontWeight.w600)),
    );
  }

  Widget _buildBody() {
    final blockers = _blockers;
    final shifts = _maps(_p['closedShifts']);
    final pastDays = _maps(_p['pastDays']);
    final docs = _maps(_p['documents']);
    final effects = _p['effects'] is Map ? Map<String, dynamic>.from(_p['effects'] as Map) : const <String, dynamic>{};
    final effectLines = _strings(effects['lines']);
    final stock = _maps(effects['stock']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildOrderSummary(),
        const SizedBox(height: 12),
        if (_conflictMsg != null)
          _box(
            bg: SboxColors.warningSoft,
            fg: SboxColors.warningText,
            icon: Icons.sync_problem,
            title: tr('Chứng từ đã thay đổi — đã tải lại danh sách, vui lòng kiểm tra và xác nhận lại'),
            children: [Text(_conflictMsg!, style: const TextStyle(color: SboxColors.warningText))],
          ),
        if (blockers.isNotEmpty)
          _box(
            bg: SboxColors.dangerSoft,
            fg: SboxColors.dangerText,
            icon: Icons.block,
            title: tr('Không thể xóa hoàn toàn đơn này'),
            children: [for (final b in blockers) _bullet(b, color: SboxColors.dangerText)],
          ),
        if (_ownerBlocked)
          _box(
            bg: SboxColors.dangerSoft,
            fg: SboxColors.dangerText,
            icon: Icons.admin_panel_settings_outlined,
            title: tr('Chỉ chủ cửa hàng mới được xóa'),
            children: [
              Text(
                tr('Đơn có chứng từ thuộc ca thu ngân đã chốt hoặc ngày đã qua. Chỉ chủ cửa hàng (hoặc quản trị) mới được xóa hoàn toàn đơn này.'),
                style: const TextStyle(color: SboxColors.dangerText),
              ),
            ],
          ),
        if (shifts.isNotEmpty || pastDays.isNotEmpty) _buildClosedWarning(shifts, pastDays),
        if (effectLines.isNotEmpty || stock.isNotEmpty) ...[
          _sectionTitle(tr('Sẽ hoàn tác')),
          if (effectLines.isNotEmpty)
            for (final line in effectLines) _bullet(line)
          else
            for (final s in stock) _bullet(_stockLine(s)),
          const SizedBox(height: 12),
        ],
        _buildDocuments(docs),
        const SizedBox(height: 12),
        TextField(
          controller: _reasonCtrl,
          enabled: !_submitting,
          maxLength: 500,
          maxLines: 2,
          minLines: 1,
          onChanged: (_) {
            if (_reasonError != null) setState(() => _reasonError = null);
          },
          decoration: InputDecoration(
            labelText: _requireReason ? tr('Lý do xóa (bắt buộc)') : tr('Lý do xóa (tùy chọn)'),
            errorText: _reasonError,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        CheckboxListTile(
          value: _ack,
          dense: true,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          activeColor: SboxColors.danger,
          onChanged: (!_canPurge || _submitting) ? null : (v) => setState(() => _ack = v == true),
          title: Text(
            tr('Tôi hiểu chứng từ sẽ biến mất khỏi mọi sổ sách, báo cáo và không khôi phục được'),
            style: const TextStyle(fontSize: 13),
          ),
        ),
        if (_submitError != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(_submitError!, style: const TextStyle(color: SboxColors.dangerText)),
          ),
      ],
    );
  }

  String _stockLine(Map<String, dynamic> s) {
    final qty = _n(s['qty']);
    final name = _s(s['productName']);
    final q = NumberFormat('#,##0.###', 'vi_VN').format(qty.abs());
    return qty >= 0 ? tr('Trả lại kho: $q × $name') : tr('Trừ kho: $q × $name');
  }

  Widget _buildOrderSummary() {
    final status = _s(_p['status']);
    final returnLabel = posSaleReturnStatusLabel(_s(_p['returnStatus']));
    final total = _n(_p['total']);
    final saleDate = formatApiDateTime(_p['saleDate'], empty: '');
    final count = _n(_p['documentCount']).toInt();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(_orderNo, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            if (status.isNotEmpty)
              _chip(
                tr(posSaleOrderStatusLabel(status)),
                SboxColors.slate100,
                posSaleOrderStatusColor(status),
              ),
            if (returnLabel != null) _chip(tr(returnLabel), SboxColors.warningSoft, SboxColors.warningText),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 12,
          runSpacing: 2,
          children: [
            Text('${tr('Tổng')}: ${_money(total)}', style: const TextStyle(color: PosTheme.textSecondary)),
            if (saleDate.isNotEmpty) Text(saleDate, style: const TextStyle(color: PosTheme.textSecondary)),
            Text(tr('$count chứng từ'), style: const TextStyle(color: PosTheme.textSecondary)),
          ],
        ),
      ],
    );
  }

  Widget _buildClosedWarning(List<Map<String, dynamic>> shifts, List<Map<String, dynamic>> pastDays) {
    const fg = SboxColors.dangerText;
    return _box(
      bg: SboxColors.dangerSoft,
      fg: fg,
      icon: Icons.warning_amber_rounded,
      title: tr('Cảnh báo: sổ sách đã chốt sẽ bị thay đổi'),
      children: [
        if (shifts.isNotEmpty) ...[
          Text(tr('Ca thu ngân đã chốt'), style: const TextStyle(color: fg, fontWeight: FontWeight.w600)),
          for (final s in shifts) _buildShiftRow(s),
        ],
        if (pastDays.isNotEmpty) ...[
          if (shifts.isNotEmpty) const SizedBox(height: 8),
          Text(tr('Ngày đã qua (báo cáo ngày sẽ thay đổi)'),
              style: const TextStyle(color: fg, fontWeight: FontWeight.w600)),
          for (final d in pastDays) _bullet(_pastDayLine(d), color: fg),
        ],
      ],
    );
  }

  /// «11/12/2026: doanh thu 30.000đ · sổ quỹ 30.000đ» — doanh thu và tiền quỹ tách riêng (không cộng gộp).
  String _pastDayLine(Map<String, dynamic> d) {
    final date = formatApiCalendarDate(d['date'], empty: _s(d['date']));
    final revenue = _n(d['revenue']);
    final cash = _n(d['cash']);
    final rv = _money(revenue);
    final cv = _money(cash);
    final parts = <String>[
      if (revenue != 0) tr('doanh thu $rv'),
      if (cash != 0) tr('sổ quỹ $cv'),
    ];
    return '$date: ${parts.isEmpty ? tr('thẻ kho') : parts.join(' · ')}';
  }

  Widget _buildShiftRow(Map<String, dynamic> s) {
    const fg = SboxColors.dangerText;
    final label = _s(s['label']);
    final cashier = _s(s['cashier']);
    final opened = formatApiDateTime(s['openedAt'], pattern: 'dd/MM/yyyy HH:mm', empty: '');
    final closed = formatApiDateTime(s['closedAt'], pattern: 'dd/MM/yyyy HH:mm', empty: '');
    final before = _money(_n(s['expectedCashBefore']));
    final after = _money(_n(s['expectedCashAfter']));
    final delta = _signedMoney(_n(s['amountDelta']));
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _bullet(label.isEmpty ? tr('Ca thu ngân') : label, color: fg, weight: FontWeight.w600),
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (cashier.isNotEmpty) Text(tr('Thu ngân: $cashier'), style: const TextStyle(color: fg, fontSize: 13)),
                if (opened.isNotEmpty || closed.isNotEmpty)
                  Text('$opened → $closed', style: const TextStyle(color: fg, fontSize: 13)),
                Text(
                  tr('Tiền két dự kiến: $before → $after ($delta)'),
                  style: const TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDocuments(List<Map<String, dynamic>> docs) {
    final count = _n(_p['documentCount']).toInt();
    // Nhóm theo typeLabel, giữ thứ tự máy chủ trả.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final d in docs) {
      final label = _s(d['typeLabel']).isNotEmpty ? _s(d['typeLabel']) : _s(d['type']);
      groups.putIfAbsent(label, () => []).add(d);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sectionTitle(tr('Chứng từ sẽ bị xóa ($count)')),
        if (groups.isEmpty)
          Text(tr('Không có chứng từ liên quan'), style: const TextStyle(color: PosTheme.textSecondary)),
        for (final g in groups.entries)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              border: Border.all(color: PosTheme.border),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  color: SboxColors.slate100,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Text('${g.key} (${g.value.length})',
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                ),
                for (final d in g.value) _buildDocRow(d),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildDocRow(Map<String, dynamic> d) {
    final code = _s(d['code']);
    final date = formatApiDateTime(d['date'], empty: '');
    final branch = _s(d['branchName']);
    final note = _s(d['note']);
    final amount = d['amount'] == null ? null : _n(d['amount']);
    final inClosedShift = d['inClosedShift'] == true;
    final pastDay = d['pastDay'] == true;
    final meta = [date, branch].where((e) => e.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (code.isNotEmpty)
                  Text(code, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                if (meta.isNotEmpty)
                  Text(meta, style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                if (note.isNotEmpty)
                  Text(note, style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                if (inClosedShift || pastDay)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 2,
                      children: [
                        if (inClosedShift) _chip(tr('Ca đã chốt'), SboxColors.dangerSoft, SboxColors.dangerText),
                        if (pastDay) _chip(tr('Ngày đã qua'), SboxColors.warningSoft, SboxColors.warningText),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (amount != null) ...[
            const SizedBox(width: 8),
            Text(_money(amount), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ],
      ),
    );
  }

  Widget _buildFooter() {
    final canConfirm = !_loading && _canPurge && _ack && !_submitting;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        runSpacing: 8,
        children: [
          TextButton(
            onPressed: _submitting ? null : () => Navigator.of(context).pop(),
            child: Text(tr('Đóng')),
          ),
          FilledButton.icon(
            onPressed: canConfirm ? _submit : null,
            style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
            icon: _submitting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.delete_forever, size: 18),
            label: Text(tr('Xóa hoàn toàn')),
          ),
        ],
      ),
    );
  }
}
