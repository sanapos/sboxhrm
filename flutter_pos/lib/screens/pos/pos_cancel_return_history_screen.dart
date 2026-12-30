import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../services/api_service.dart';
import '../../utils/pos_resource_words.dart';
import '../../widgets/pos/pos_theme.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../utils/api_datetime.dart';
/// Lịch sử hủy món / hủy đơn / trả hàng — lọc thao tác & trước/sau tạm tính.
class PosCancelReturnHistoryScreen extends StatefulWidget {
  const PosCancelReturnHistoryScreen({super.key});

  @override
  State<PosCancelReturnHistoryScreen> createState() =>
      _PosCancelReturnHistoryScreenState();
}

enum _ActionFilter { all, kitchenVoid, draftCancel, saleCancel, orderDelete, saleReturn, returnCancel }

enum _BillPhaseFilter { all, before, after }

class _PosCancelReturnHistoryScreenState
    extends State<PosCancelReturnHistoryScreen> {
  final _api = ApiService();
  final _fmt = DateFormat('dd/MM/yyyy HH:mm:ss');
  final _dayFmt = DateFormat('dd/MM/yyyy');
  final _money = NumberFormat('#,##0', 'vi_VN');
  final _qty = NumberFormat('#,##0.###', 'vi_VN');
  final _actorCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _items = [];
  /// Tổng của TOÀN BỘ kết quả lọc do máy chủ tính (danh sách chỉ tải 400 lượt gần nhất).
  int _total = 0;
  double _totalAmount = 0;
  bool _mineOnly = false;
  /// Đổi bộ lọc liên tục: chỉ nhận kết quả của lần tải mới nhất.
  int _seq = 0;

  DateTime _from = DateTime.now().subtract(const Duration(days: 7));
  DateTime _to = DateTime.now();
  _ActionFilter _action = _ActionFilter.all;
  _BillPhaseFilter _phase = _BillPhaseFilter.all;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _actorCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  String? get _actionTypeParam => switch (_action) {
        _ActionFilter.kitchenVoid => 'KitchenVoid',
        _ActionFilter.draftCancel => 'DraftCancel',
        _ActionFilter.saleCancel => 'SaleCancel',
        _ActionFilter.orderDelete => 'OrderDelete',
        _ActionFilter.saleReturn => 'SaleReturn',
        _ActionFilter.returnCancel => 'ReturnCancel',
        _ActionFilter.all => null,
      };

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    final fromUtc = DateTime(_from.year, _from.month, _from.day).toUtc();
    final toUtc = DateTime(_to.year, _to.month, _to.day, 23, 59, 59).toUtc();
    final res = await _api.getPosCancelReturnAudits(
      from: fromUtc,
      to: toUtc,
      actionType: _actionTypeParam,
      afterBillOnly: _phase == _BillPhaseFilter.after ? true : null,
      beforeBillOnly: _phase == _BillPhaseFilter.before ? true : null,
      actor: _actorCtrl.text.trim().isEmpty ? null : _actorCtrl.text.trim(),
      search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
      take: 400,
    );
    if (!mounted || seq != _seq) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      setState(() {
        _loading = false;
        _error = res['message']?.toString() ?? 'Không tải được lịch sử';
      });
      return;
    }
    final data = res['data'] as Map;
    final raw = data['items'] ?? data['Items'];
    final list = <Map<String, dynamic>>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) list.add(Map<String, dynamic>.from(e));
      }
    }
    double num0(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
    setState(() {
      _loading = false;
      _items = list;
      _total = (data['total'] as num?)?.toInt() ?? list.length;
      _totalAmount = data.containsKey('totalAmount')
          ? num0(data['totalAmount'])
          : list.fold(0.0, (s, m) => s + num0(m['amount']));
      _mineOnly = data['scope'] == 'mine';
    });
  }

  Future<void> _pickDay({required bool isFrom}) async {
    final initial = isFrom ? _from : _to;
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2024),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (d == null) return;
    setState(() {
      // Giữ «từ» ≤ «đến» (trước đây chọn ngược ra danh sách rỗng như không có lượt nào).
      if (isFrom) {
        _from = d;
        if (_from.isAfter(_to)) _to = _from;
      } else {
        _to = d;
        if (_to.isBefore(_from)) _from = _to;
      }
    });
    await _load();
  }

  // Đủ 6 loại thao tác như máy chủ ghi (trước đây hủy đơn tạm / xóa đơn / hủy phiếu trả hiện mã tiếng Anh).
  String _actionLabel(String? t) => switch (t) {
        'KitchenVoid' => 'Hủy món bếp',
        'DraftCancel' => 'Hủy đơn tạm',
        'SaleCancel' => 'Hủy đơn',
        'OrderDelete' => 'Xóa đơn',
        'SaleReturn' => 'Trả hàng',
        'ReturnCancel' => 'Hủy phiếu trả',
        _ => t ?? '—',
      };

  Color _actionColor(String? t) => switch (t) {
        'KitchenVoid' || 'DraftCancel' => SboxColors.warningText,
        'SaleCancel' || 'OrderDelete' => SboxColors.danger,
        'SaleReturn' => SboxColors.brand600,
        'ReturnCancel' => SboxColors.slate600,
        _ => PosTheme.textSecondary,
      };

  /// Tên nhân viên (máy chủ đổi từ email), không có thì email.
  String _actorOf(Map<String, dynamic> m) {
    final n = (m['actorName'] ?? '').toString().trim();
    return n.isNotEmpty ? n : (m['actor'] ?? '').toString().trim();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr('Lịch sử hủy / trả')),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        elevation: 0.5,
        actions: [
          IconButton(
            tooltip: tr('Tải lại'),
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        children: [
          Material(
            color: Colors.white,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              // Màn rộng (máy POS ngang): 2 hàng lọc thay vì 4 hàng dọc chiếm 1/3 màn.
              child: LayoutBuilder(builder: (context, cons) {
                  final dates = Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _pickDay(isFrom: true),
                          icon: const Icon(Icons.calendar_today, size: 16),
                          label: Text(tr('Từ ${_dayFmt.format(_from)}')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => _pickDay(isFrom: false),
                          icon: const Icon(Icons.event, size: 16),
                          label: Text(tr('Đến ${_dayFmt.format(_to)}')),
                        ),
                      ),
                    ],
                  );
                  final action = DropdownButtonFormField<_ActionFilter>(
                    value: _action,
                    decoration: InputDecoration(
                      labelText: tr('Loại thao tác'),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem(
                          value: _ActionFilter.all, child: Text(tr('Tất cả'))),
                      DropdownMenuItem(
                          value: _ActionFilter.kitchenVoid,
                          child: Text(tr('Hủy món bếp'))),
                      DropdownMenuItem(
                          value: _ActionFilter.draftCancel,
                          child: Text(tr('Hủy đơn tạm'))),
                      DropdownMenuItem(
                          value: _ActionFilter.saleCancel,
                          child: Text(tr('Hủy đơn'))),
                      DropdownMenuItem(
                          value: _ActionFilter.orderDelete,
                          child: Text(tr('Xóa đơn'))),
                      DropdownMenuItem(
                          value: _ActionFilter.saleReturn,
                          child: Text(tr('Trả hàng'))),
                      DropdownMenuItem(
                          value: _ActionFilter.returnCancel,
                          child: Text(tr('Hủy phiếu trả'))),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => _action = v);
                      unawaited(_load());
                    },
                  );
                  final phase = DropdownButtonFormField<_BillPhaseFilter>(
                    value: _phase,
                    decoration: InputDecoration(
                      labelText: tr('Trước / sau tạm tính'),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                    items: [
                      DropdownMenuItem(
                          value: _BillPhaseFilter.all,
                          child: Text(tr('Tất cả'))),
                      DropdownMenuItem(
                          value: _BillPhaseFilter.before,
                          child: Text(tr('Trước tạm tính'))),
                      DropdownMenuItem(
                          value: _BillPhaseFilter.after,
                          child: Text(tr('Sau tạm tính'))),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setState(() => _phase = v);
                      unawaited(_load());
                    },
                  );
                  final search = Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _actorCtrl,
                          decoration: InputDecoration(
                            labelText: tr('Người hủy'),
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _load(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _searchCtrl,
                          decoration: InputDecoration(
                            labelText: posStoreText('Mã đơn / bàn / lý do'),
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _load(),
                        ),
                      ),
                      IconButton(
                        onPressed: _load,
                        icon: const Icon(Icons.search),
                      ),
                    ],
                  );
                  if (cons.maxWidth >= 900) {
                    return Column(
                      children: [
                        Row(
                          children: [
                            Expanded(flex: 3, child: dates),
                            const SizedBox(width: 8),
                            Expanded(flex: 2, child: action),
                            const SizedBox(width: 8),
                            Expanded(flex: 2, child: phase),
                          ],
                        ),
                        const SizedBox(height: 8),
                        search,
                      ],
                    );
                  }
                  return Column(
                    children: [
                      dates,
                      const SizedBox(height: 8),
                      action,
                      const SizedBox(height: 8),
                      phase,
                      const SizedBox(height: 8),
                      search,
                    ],
                  );
                }),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(tr(_error!)))
                    : _items.isEmpty
                        ? Center(child: Text(tr('Chưa có bản ghi')))
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                            itemCount: _items.length + 1,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 8),
                            // Dòng đầu: tổng của cả kỳ (máy chủ tính) — danh sách chỉ có 400 lượt gần nhất.
                            itemBuilder: (_, i) => i == 0
                                ? Text(
                                    tr('${_mineOnly ? 'Lượt của tôi' : 'Tổng'}: $_total lượt · '
                                        '${_money.format(_totalAmount)} đ'
                                        '${_items.length < _total ? ' · đang hiện ${_items.length} lượt gần nhất' : ''}'),
                                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                  )
                                : _tile(_items[i - 1]),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _tile(Map<String, dynamic> m) {
    final action = m['actionType']?.toString();
    final after = m['afterProvisionalBill'] == true;
    final occurred = parseApiUtcDateTime(m['occurredAt']);
    final amount = (m['amount'] as num?)?.toDouble() ?? 0;
    final qty = (m['qty'] as num?)?.toDouble() ?? 0;
    final product = m['productName']?.toString() ?? '';
    final reason = m['reason']?.toString() ?? '';
    final note = m['detailNote']?.toString() ?? '';

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: _actionColor(action).withOpacity(0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          tr(_actionLabel(action)),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _actionColor(action),
                          ),
                        ),
                      ),
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: after
                              ? const Color(0xFFFFEDD5)
                              : SboxColors.successSoft,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          tr(after ? 'Sau tạm tính' : 'Trước tạm tính'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: after
                                ? const Color(0xFFC2410C)
                                : SboxColors.successText,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                if (amount > 0)
                  Text(
                    tr('${_money.format(amount)} đ'),
                    style: const TextStyle(
                        fontWeight: FontWeight.w700, fontSize: 14),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              tr([
                if ((m['orderNo'] ?? '').toString().isNotEmpty) m['orderNo'],
                if ((m['resourceName'] ?? '').toString().isNotEmpty)
                  m['resourceName'],
              ].whereType<Object>().join(' · ')),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
            ),
            if (product.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                tr(qty > 0 ? '$product × ${_qty.format(qty)}' : product),
                style: const TextStyle(
                    fontSize: 13, color: PosTheme.textSecondary),
              ),
            ],
            if (reason.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(tr('Lý do: $reason'),
                  style: const TextStyle(fontSize: 13)),
            ],
            if (note.isNotEmpty)
              Text(tr('Ghi chú: $note'),
                  style: const TextStyle(
                      fontSize: 12, color: PosTheme.textSecondary)),
            const SizedBox(height: 6),
            Text(
              tr([
                if (occurred != null) _fmt.format(occurred.toLocal()),
                if (_actorOf(m).isNotEmpty) _actorOf(m),
                if ((m['deviceName'] ?? '').toString().isNotEmpty)
                  m['deviceName'],
              ].whereType<Object>().join(' · ')),
              style: const TextStyle(
                  fontSize: 11, color: PosTheme.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
