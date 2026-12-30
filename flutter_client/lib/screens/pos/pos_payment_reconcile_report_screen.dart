import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../models/pos_sell_industry.dart' show parsePosApiUtc;
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/pos_gateway_auto_checkout.dart';

/// Báo cáo đối soát tiền về tự động (Tingee / loa MoMo):
/// - Đã nhận tiền chưa (đang chờ vs đã về)
/// - Đã khớp đúng đơn chưa (khớp cứng theo mã / khớp mềm theo số tiền)
/// - Giao dịch nào KHÔNG khớp (tiền về không có đơn, nhiều đơn trùng tiền, thiếu tiền)
///
/// Dữ liệu từ PosTransferPaymentIntent (endpoint transfer-intents + lọc from/to).
/// Cờ khớp nằm trong transferContent: #AUTO_OK (khớp mềm) / #AUTO_DUP (≥2 đơn trùng tiền) /
/// #AUTO_NONE (không có đơn); #PAY_DUP (khách chuyển trùng) / #PAY_NOCREDIT (hết lượt thông báo) /
/// #PAY_UNVERIFIED (loa chưa có khóa) / #PAY_TOPUP (lần chuyển bù). Trạng thái tiền ở status (Waiting/Confirmed/…).
class PosPaymentReconcileReportScreen extends StatefulWidget {
  const PosPaymentReconcileReportScreen({super.key});

  @override
  State<PosPaymentReconcileReportScreen> createState() =>
      _PosPaymentReconcileReportScreenState();
}

class _PosPaymentReconcileReportScreenState
    extends State<PosPaymentReconcileReportScreen> {
  final _api = ApiService();
  final _money = NumberFormat('#,##0', 'vi_VN');
  final _dt = DateFormat('dd/MM HH:mm');

  int _rangeDays = 30; // 0 = hôm nay
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _rows = const [];
  String _filter = 'all'; // all | received | review | waiting | <stateKey>

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime, DateTime) _range() {
    final now = DateTime.now();
    final from = _rangeDays <= 0
        ? DateTime(now.year, now.month, now.day)
        : now.subtract(Duration(days: _rangeDays));
    return (from, now);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final (from, to) = _range();
    final res = await _api.listPosTransferPaymentIntents(from: from, to: to, limit: _fetchLimit);
    if (!mounted) return;
    final ok = res['isSuccess'] == true || res['IsSuccess'] == true;
    final data = res['data'] ?? res['Data'];
    setState(() {
      _loading = false;
      if (ok && data is List) {
        _rows = data.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      } else {
        _rows = const [];
        _error = (res['message'] ?? res['Message'] ?? 'Không tải được dữ liệu').toString();
      }
    });
  }

  // key -> (nhãn, màu)
  static const Map<String, (String, Color)> _states = {
    'matched': ('Đã khớp đơn', Color(0xFF16A34A)),
    'soft': ('Khớp mềm (theo số tiền)', Color(0xFFD97706)),
    'noorder': ('Tiền về · không có đơn', Color(0xFFDC2626)),
    'dup': ('Nhiều đơn trùng tiền', Color(0xFFEA580C)),
    'paydup': ('Khách chuyển trùng · cần hoàn', Color(0xFFDC2626)),
    'nocredit': ('Hết lượt · chưa tự xác nhận', Color(0xFFD97706)),
    'unverified': ('Loa chưa xác thực', Color(0xFFDC2626)),
    'underpaid': ('Thiếu tiền', Color(0xFFEA580C)),
    'unfinished': ('Tiền về · đơn chưa hoàn tất', Color(0xFFDC2626)),
    'refund': ('Tiền về · đơn đã huỷ', Color(0xFFDC2626)),
    'paidcash': ('Tiền về · đơn ghi tiền mặt', Color(0xFFDC2626)),
    'nolink': ('Đã nhận · chưa gắn đơn', Color(0xFFD97706)),
    'waiting': ('Đang chờ tiền', Color(0xFF64748B)),
    'expired': ('Hết hạn · chưa nhận', Color(0xFF94A3B8)),
    'closed': ('Đơn đã thu cách khác', Color(0xFF94A3B8)),
    'cancelled': ('Đã huỷ', Color(0xFF94A3B8)),
  };

  /// Phân loại theo trạng thái lệnh + trạng thái ĐƠN gắn với lệnh (máy chủ trả orderStatus; null = không
  /// gắn đơn nào). Trước đây chỉ nhìn cờ #AUTO_*: tiền Tingee về không khớp đơn (không có cờ) bị đếm
  /// «Đã khớp đơn»; lệnh chờ bỏ dở (đơn đã thu tiền mặt) nằm mãi ở «Đang chờ» vì không ai đóng lệnh.
  String _stateOf(Map<String, dynamic> e) {
    final status = (e['status'] ?? '').toString();
    final content = (e['transferContent'] ?? '').toString();
    final orderStatus = (e['orderStatus'] ?? '').toString();
    if (status == 'Waiting') {
      if (orderStatus == 'Completed') return 'closed';
      if (orderStatus == 'Cancelled') return 'cancelled';
      final exp = parsePosApiUtc((e['expiresAt'] ?? '').toString());
      if (exp != null && exp.isBefore(DateTime.now().toUtc())) return 'expired';
      return 'waiting';
    }
    if (status == 'Expired') return 'expired';
    if (status == 'Cancelled') return 'cancelled';
    if (status == 'Underpaid') return 'underpaid';
    // Khách chuyển lần nữa cho đơn đã trả → luôn phải rà (hoàn tiền), kể cả khi đơn đã hoàn tất.
    if (content.contains('#PAY_DUP')) return 'paydup';
    // Máy chủ không tự xác nhận (loa chưa có khóa / hết lượt): chưa có đơn hoàn tất thì không phải «khớp».
    if (orderStatus != 'Completed') {
      if (content.contains('#PAY_UNVERIFIED')) return 'unverified';
      if (content.contains('#PAY_NOCREDIT')) return 'nocredit';
    }
    if (content.contains('#AUTO_NONE')) return 'noorder';
    if (content.contains('#AUTO_DUP')) return 'dup';
    // Đã nhận tiền: phải có đơn thật đã chốt mới là «khớp».
    if (orderStatus.isEmpty) {
      // Tiền về không có lệnh chờ nào → không có đơn; lệnh POS tạo trước mà không tra được đơn → chưa gắn đơn.
      return e['standalone'] == true ? 'noorder' : 'nolink';
    }
    if (orderStatus == 'Cancelled') return 'refund';
    if (orderStatus != 'Completed') return 'unfinished';
    if (_isCashOnly((e['orderPaymentMethod'] ?? '').toString())) return 'paidcash';
    if (content.contains('#AUTO_OK')) return 'soft';
    return 'matched';
  }

  /// Đơn ghi thuần tiền mặt (không kèm chuyển khoản / ví) — tiền CK đã về mà đơn ghi tiền mặt là lệch quỹ.
  static bool _isCashOnly(String method) {
    final m = method.toLowerCase();
    if (!(m.contains('mặt') || m.contains('cash'))) return false;
    const other = ['momo', 'tingee', 'chuyển', 'ck', 'vietqr', 'qr', 'ngân hàng', 'bank', '+', ','];
    return !other.any(m.contains);
  }

  // Tiền đã về tài khoản (dù khớp hay không).
  bool _isReceived(String st) =>
      st == 'matched' || st == 'soft' || st == 'noorder' || st == 'dup' ||
      st == 'underpaid' || st == 'unfinished' || st == 'refund' || st == 'paidcash' ||
      st == 'nolink' || st == 'paydup' || st == 'nocredit' || st == 'unverified';

  // Khoản lệch cần thu ngân rà lại (chưa tính đã đánh dấu xử lý hay chưa).
  bool _isIssue(String st) => _isReceived(st) && st != 'matched';

  bool _isReviewed(Map<String, dynamic> e) => e['reviewedAt'] != null;

  /// Còn phải rà: khoản lệch chưa đánh dấu «Đã xử lý».
  bool _needsReview(Map<String, dynamic> e, String st) => _isIssue(st) && !_isReviewed(e);

  final Set<String> _saving = {};

  /// Gợi ý ghi chú theo loại lệch — để người sau đọc là hiểu đã xử lý thế nào.
  String _noteHint(String st) => switch (st) {
        'noorder' || 'nolink' => 'VD: Đã gắn tay vào đơn HD0123',
        'dup' => 'VD: Là tiền của đơn HD0123 (bàn 5)',
        'paydup' => 'VD: Đã hoàn lại khách ngày 13/12',
        'nocredit' => 'VD: Đã bấm thanh toán đơn HD0123',
        'unverified' => 'VD: Đã đối chiếu sao kê, đúng tiền đơn HD0123',
        'soft' => 'VD: Đã kiểm tra, đúng đơn',
        'underpaid' => 'VD: Khách bù 5.000 tiền mặt',
        'refund' => 'VD: Đã hoàn tiền cho khách ngày 10/12',
        'paidcash' => 'VD: Đã sửa đơn sang chuyển khoản',
        'unfinished' => 'VD: Đã hoàn tất đơn tay',
        _ => 'Ghi chú (không bắt buộc)',
      };

  Future<void> _markReviewed(Map<String, dynamic> e, String st) async {
    final ctrl = TextEditingController(text: (e['reviewNote'] ?? '').toString());
    final note = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đánh dấu đã xử lý')),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('${_money.format(_amt(e))} đ · ${_states[st]?.$1 ?? ''}'),
                style: const TextStyle(fontSize: 13, color: SboxColors.slate700),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                autofocus: true,
                maxLength: 200,
                maxLines: 3,
                minLines: 1,
                decoration: InputDecoration(
                  labelText: tr('Đã xử lý thế nào?'),
                  hintText: tr(_noteHint(st)),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Huỷ'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    // Hộp còn đang thu lại và vẫn vẽ ô nhập: hủy ngay thì ô nhập dùng lại bộ chữ đã hủy.
    Future<void>.delayed(const Duration(milliseconds: 600), ctrl.dispose);
    if (note == null) return; // bấm Huỷ
    await _saveReview(e, reviewed: true, note: note);
  }

  Future<void> _saveReview(Map<String, dynamic> e,
      {required bool reviewed, String? note}) async {
    final id = (e['id'] ?? '').toString();
    if (id.isEmpty || _saving.contains(id)) return;
    setState(() => _saving.add(id));
    final res = await _api.setPosTransferIntentReviewed(id,
        reviewed: reviewed, note: (note ?? '').isEmpty ? null : note);
    if (!mounted) return;
    final ok = res['isSuccess'] == true || res['IsSuccess'] == true;
    final data = res['data'] ?? res['Data'];
    setState(() {
      _saving.remove(id);
      if (ok && data is Map) {
        // Chỉ thay các trường đánh dấu — giữ số tiền thực nhận / trạng thái đơn mà danh sách đã tải.
        final i = _rows.indexWhere((r) => (r['id'] ?? '').toString() == id);
        if (i >= 0) {
          final row = Map<String, dynamic>.from(_rows[i]);
          for (final k in ['reviewedAt', 'reviewedBy', 'reviewNote', 'transferContent']) {
            row[k] = data[k];
          }
          _rows = [..._rows]..[i] = row;
        }
      }
    });
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text((res['message'] ?? res['Message'] ?? tr('Không lưu được')).toString()),
      ));
    }
  }

  static double? _num(dynamic v) =>
      v is num ? v.toDouble() : double.tryParse('${v ?? ''}');

  /// Số cần thu của đơn.
  double _expected(Map<String, dynamic> e) => _num(e['amountExpected']) ?? 0;

  /// Tiền: đã nhận → số THỰC nhận (máy chủ bóc từ webhook; thiếu thì dùng số cần thu); chưa nhận → số cần thu.
  double _amt(Map<String, dynamic> e) {
    final got = _num(e['amountReceived']);
    return (got != null && got > 0) ? got : _expected(e);
  }

  DateTime? _timeOf(Map<String, dynamic> e) {
    final s = (e['confirmedAt'] ?? e['createdAt'] ?? '').toString();
    // Máy chủ cũ trả giờ UTC không kèm «Z» → parsePosApiUtc coi là UTC (DateTime.tryParse sẽ hiểu nhầm là giờ máy).
    return parsePosApiUtc(s)?.toLocal();
  }

  String _provLabel(String p) => switch (p) {
        'Momo' => 'Loa MoMo',
        'Tingee' => 'Tingee',
        'VietQr' => 'VietQR',
        _ => p.isEmpty ? 'Khác' : p,
      };

  static const _fetchLimit = 2000;

  String _cleanContent(String c) => stripGatewayContentFlags(c);

  @override
  Widget build(BuildContext context) {
    // Gắn sẵn state cho từng dòng.
    final rows = _rows.map((e) => (e: e, st: _stateOf(e))).toList();

    final received = rows.where((r) => _isReceived(r.st)).toList();
    final receivedTotal = received.fold<double>(0, (a, r) => a + _amt(r.e));
    final matched = rows.where((r) => r.st == 'matched').toList();
    final review = rows.where((r) => _needsReview(r.e, r.st)).toList();
    final reviewTotal = review.fold<double>(0, (a, r) => a + _amt(r.e));
    final done = rows.where((r) => _isIssue(r.st) && _isReviewed(r.e)).toList();
    final waiting = rows.where((r) => r.st == 'waiting').toList();

    List<({Map<String, dynamic> e, String st})> filtered;
    switch (_filter) {
      case 'received':
        filtered = received;
        break;
      case 'review':
        filtered = review;
        break;
      case 'done':
        filtered = done;
        break;
      case 'waiting':
        filtered = waiting;
        break;
      case 'all':
        filtered = rows;
        break;
      default:
        filtered = rows.where((r) => r.st == _filter).toList();
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF1F4F6),
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0.5,
        title: Text(tr('Đối soát tiền về tự động'),
            style: const TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF2B3437))),
        iconTheme: const IconThemeData(color: Color(0xFF2B3437)),
        actions: [
          IconButton(
            tooltip: tr('Tải lại'),
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh, color: Color(0xFF2B3437)),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 28),
          children: [
            _rangeBar(),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 48),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_error != null)
              _errorCard(_error!)
            else ...[
              if (_rows.length >= _fetchLimit)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    tr('Khoảng này có hơn ${_money.format(_fetchLimit)} giao dịch — chỉ hiện ${_money.format(_fetchLimit)} giao dịch mới nhất, số tổng chưa đủ. Chọn khoảng ngắn hơn.'),
                    style: const TextStyle(fontSize: 12, color: Color(0xFFB45309), fontWeight: FontWeight.w600),
                  ),
                ),
              _summary(
                receivedCount: received.length,
                receivedTotal: receivedTotal,
                matchedCount: matched.length,
                reviewCount: review.length,
                reviewTotal: reviewTotal,
                waitingCount: waiting.length,
              ),
              const SizedBox(height: 12),
              _filterChips(
                reviewCount: review.length,
                doneCount: done.length,
                waitingCount: waiting.length,
                receivedCount: received.length,
                total: rows.length,
              ),
              const SizedBox(height: 8),
              if (filtered.isEmpty)
                _emptyCard()
              else
                ...filtered.map((r) => _row(r.e, r.st)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _rangeBar() {
    Widget chip(String label, int days) {
      final sel = _rangeDays == days;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: sel,
          onSelected: (_) {
            setState(() => _rangeDays = days);
            _load();
          },
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        chip(tr('Hôm nay'), 0),
        chip(tr('7 ngày'), 7),
        chip(tr('30 ngày'), 30),
        chip(tr('90 ngày'), 90),
      ]),
    );
  }

  Widget _summary({
    required int receivedCount,
    required double receivedTotal,
    required int matchedCount,
    required int reviewCount,
    required double reviewTotal,
    required int waitingCount,
  }) {
    return GridView.count(
      crossAxisCount: MediaQuery.of(context).size.width >= 680 ? 4 : 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 1.9,
      children: [
        _kpi('Đã nhận', _money.format(receivedTotal), '$receivedCount giao dịch',
            const Color(0xFF16A34A), Icons.account_balance_wallet_outlined),
        _kpi('Đã khớp đơn', '$matchedCount', 'khớp đúng đơn',
            const Color(0xFF0EA5A4), Icons.check_circle_outline),
        _kpi('Cần rà', '$reviewCount', _money.format(reviewTotal),
            const Color(0xFFDC2626), Icons.report_gmailerrorred_outlined),
        _kpi('Đang chờ', '$waitingCount', 'chưa nhận tiền',
            const Color(0xFF64748B), Icons.hourglass_empty_outlined),
      ],
    );
  }

  Widget _kpi(String label, String value, String sub, Color color, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Expanded(
              child: Text(tr(label),
                  style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
                  overflow: TextOverflow.ellipsis),
            ),
          ]),
          const SizedBox(height: 6),
          Text(value,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: color),
              overflow: TextOverflow.ellipsis),
          Text(tr(sub),
              style: const TextStyle(fontSize: 11, color: SboxColors.slate600),
              overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  Widget _filterChips({
    required int reviewCount,
    required int doneCount,
    required int waitingCount,
    required int receivedCount,
    required int total,
  }) {
    Widget chip(String key, String label) {
      final sel = _filter == key;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: sel,
          onSelected: (_) => setState(() => _filter = key),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        chip('all', tr('Tất cả ($total)')),
        chip('received', tr('Đã nhận ($receivedCount)')),
        chip('review', tr('Cần rà ($reviewCount)')),
        chip('done', tr('Đã xử lý ($doneCount)')),
        chip('waiting', tr('Đang chờ ($waitingCount)')),
      ]),
    );
  }

  Widget _row(Map<String, dynamic> e, String st) {
    final meta = _states[st] ?? ('—', SboxColors.slate600);
    final time = _timeOf(e);
    final prov = _provLabel((e['provider'] ?? '').toString());
    final orderNo = (e['orderNo'] ?? '').toString();
    final txn = (e['providerTransactionCode'] ?? '').toString();
    final table = (e['tableName'] ?? '').toString();
    final content = _cleanContent((e['transferContent'] ?? '').toString());
    final ref = orderNo.isNotEmpty
        ? tr('Đơn $orderNo')
        : (txn.isNotEmpty ? tr('GD $txn') : (content.isNotEmpty ? content : '—'));

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: SboxColors.slate100,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(prov,
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.slate700)),
                      ),
                      const SizedBox(width: 8),
                      Text(time == null ? '' : _dt.format(time),
                          style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
                    ]),
                    const SizedBox(height: 6),
                    Text(ref,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFF2B3437)),
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (table.isNotEmpty)
                      Text(table, style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(_money.format(_amt(e)),
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: Color(0xFF2B3437))),
                  // Tiền thực nhận lệch số cần thu của đơn (thiếu / thừa) → hiện số cần thu để đối chiếu.
                  if (_isReceived(st) &&
                      _expected(e) > 0 &&
                      (_amt(e) - _expected(e)).abs() >= 1)
                    Text(tr('cần thu ${_money.format(_expected(e))}'),
                        style: const TextStyle(fontSize: 11, color: Color(0xFFB45309))),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: meta.$2.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(tr(meta.$1),
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: meta.$2)),
                  ),
                ],
              ),
            ],
          ),
          if (_isIssue(st)) _reviewBar(e, st),
        ],
      ),
    );
  }

  /// Khoản lệch: chưa xử lý → nút «Đánh dấu đã xử lý»; đã xử lý → ai / lúc nào / ghi chú + sửa / bỏ đánh dấu.
  Widget _reviewBar(Map<String, dynamic> e, String st) {
    final id = (e['id'] ?? '').toString();
    final busy = _saving.contains(id);
    if (!_isReviewed(e)) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Align(
          alignment: Alignment.centerRight,
          child: OutlinedButton.icon(
            onPressed: busy ? null : () => _markReviewed(e, st),
            icon: busy
                ? const SizedBox(
                    width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.task_alt, size: 16),
            // Cỡ chữ đặt ở nhãn, không ở kiểu nút: kiểu nút không kèm phông thì mất phông tiếng Việt của app.
            label: Text(tr('Đánh dấu đã xử lý'),
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
        ),
      );
    }
    final at = DateTime.tryParse((e['reviewedAt'] ?? '').toString())?.toLocal();
    final by = (e['reviewedBy'] ?? '').toString();
    final note = (e['reviewNote'] ?? '').toString();
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDF4),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFBBF7D0)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.task_alt, size: 16, color: Color(0xFF16A34A)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('Đã xử lý${at == null ? '' : ' · ${_dt.format(at)}'}${by.isEmpty ? '' : ' · $by'}'),
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w700, color: Color(0xFF166534)),
                ),
                if (note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(note,
                        style: const TextStyle(fontSize: 12, color: Color(0xFF14532D))),
                  ),
              ],
            ),
          ),
          if (busy)
            const Padding(
              padding: EdgeInsets.all(8),
              child: SizedBox(
                  width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else
            PopupMenuButton<String>(
              tooltip: tr('Tuỳ chọn'),
              icon: const Icon(Icons.more_vert, size: 18, color: SboxColors.slate600),
              onSelected: (v) {
                if (v == 'edit') _markReviewed(e, st);
                if (v == 'undo') _saveReview(e, reviewed: false);
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'edit', child: Text(tr('Sửa ghi chú'))),
                PopupMenuItem(value: 'undo', child: Text(tr('Bỏ đánh dấu (rà lại)'))),
              ],
            ),
        ],
      ),
    );
  }

  Widget _emptyCard() => Container(
        padding: const EdgeInsets.all(28),
        alignment: Alignment.center,
        child: Column(children: [
          const Icon(Icons.inbox_outlined, size: 40, color: SboxColors.slate300),
          const SizedBox(height: 8),
          Text(tr('Không có giao dịch tiền về trong khoảng này'),
              style: const TextStyle(color: SboxColors.slate600)),
        ]),
      );

  Widget _errorCard(String msg) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFFEF2F2),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFFCA5A5)),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline, color: Color(0xFFDC2626)),
          const SizedBox(width: 10),
          Expanded(child: Text(msg, style: const TextStyle(color: Color(0xFF991B1B)))),
          TextButton(onPressed: _load, child: Text(tr('Thử lại'))),
        ]),
      );
}
