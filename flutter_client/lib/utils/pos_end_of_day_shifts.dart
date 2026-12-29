import 'package:intl/intl.dart';

import '../models/pos_end_of_day_report.dart';
import 'api_datetime.dart';
import 'pos_resource_words.dart';

/// Một dòng phiếu; `left` bắt đầu bằng «>> » là đề mục.
typedef PosEodRow = ({String left, String right, bool bold});

/// Kỳ dài (cả tháng) có hàng chục ca: mỗi ca một lần gọi máy chủ và 10–15 dòng giấy → chỉ in chi tiết khi kỳ có ít ca.
const kPosEodMaxShiftDetails = 20;

double _n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
String _money(num v) => NumberFormat('#,##0', 'vi_VN').format(v);

/// Tải tổng kết từng ca (4 ca một lượt) theo thứ tự danh sách ca. Ca tải lỗi vẫn giữ số đếm két có sẵn trong danh sách
/// và đánh dấu `failed` — phiếu ghi rõ thay vì lặng lẽ thiếu ca.
Future<List<Map<String, dynamic>>> loadPosEodShiftDetails(
  List<Map<String, dynamic>> shifts,
  Future<Map<String, dynamic>> Function(String shiftId) fetch, {
  String Function(String openedBy)? displayName,
}) async {
  final out = List<Map<String, dynamic>>.filled(shifts.length, const {});
  var next = 0;
  Future<void> worker() async {
    while (next < shifts.length) {
      final i = next++;
      final s = shifts[i];
      Map<String, dynamic>? d;
      try {
        final r = await fetch('${s['id']}');
        if (r['isSuccess'] == true && r['data'] is Map) {
          d = Map<String, dynamic>.from(r['data'] as Map);
        }
      } catch (_) {}
      final by = '${d?['openedBy'] ?? s['openedByName'] ?? ''}'.trim();
      out[i] = {
        ...s,
        ...?d,
        'failed': d == null,
        'branchName': s['branchName'],
        // Tài khoản không có hồ sơ NV (chủ quán): in phần trước «@», cả email dài hết một dòng giấy.
        'staffName': by.isEmpty ? '' : (displayName?.call(by) ?? by).split('@').first,
      };
    }
  }

  await Future.wait([for (var i = 0; i < 4; i++) worker()]);
  return out;
}

/// Phần «từng ca» của phiếu tổng kết: khối tổng các ca (khi có từ 2 ca) rồi chi tiết mỗi ca.
/// Không cộng «đầu ca» / «két» của các ca với nhau: tiền bàn giao từ ca trước sang ca sau sẽ bị tính hai lần.
List<PosEodRow> buildPosEodShiftRows(PosEndOfDayReport report, List<Map<String, dynamic>> shifts) {
  if (shifts.isEmpty) return const [];
  PosEodRow row(String l, String r, {bool bold = false}) => (left: l, right: r, bold: bold);
  PosEodRow head(String t) => row('>> ${t.replaceAll(RegExp(r'\s+'), ' ').trim()}', '', bold: true);
  PosEodRow diffRow(double diff) => diff == 0
      ? row('Chênh lệch', '0')
      : row(diff > 0 ? 'THỪA' : 'THIẾU', _money(diff.abs()), bold: true);

  final rows = <PosEodRow>[];
  if (shifts.length > 1) {
    rows.add(head('TỔNG ${shifts.length} CA'));
    if (shifts.every((s) => s['failed'] != true)) {
      final orders = shifts.fold<int>(0, (a, s) => a + _n(s['orderCount']).toInt());
      rows
        ..add(row('Số đơn', '$orders'))
        ..add(row('DT ròng', _money(shifts.fold<double>(0, (a, s) => a + _n(s['revenue'])))));
      // Người bán không mở ca: tổng các ca nhỏ hơn tổng ngày — nói rõ, trừ khi ca vắt qua kỳ hoặc phiếu lọc theo NV.
      final inside = shifts.every((s) {
        final o = parseApiUtcDateTime(s['openedAt']);
        final c = parseApiUtcDateTime(s['closedAt']);
        return o != null && !o.isBefore(report.from.toLocal()) && (c == null || !c.isAfter(report.to.toLocal()));
      });
      final outside = report.orderCount - orders;
      if (inside && outside > 0 && (report.staffEmail ?? '').isEmpty && (report.staffName ?? '').isEmpty) {
        rows.add(row('Đơn bán ngoài ca', '$outside'));
      }
    }
    // Cộng riêng thừa / thiếu: ca thiếu 20.000 và ca thừa 80.000 mà gộp thành «thừa 60.000» là giấu mất ca thiếu.
    final diffs = [for (final s in shifts) if (s['difference'] != null) _n(s['difference'])];
    final short = diffs.where((d) => d < 0).fold<double>(0, (a, d) => a + d);
    final over = diffs.where((d) => d > 0).fold<double>(0, (a, d) => a + d);
    if (short != 0) rows.add(diffRow(short));
    if (over != 0) rows.add(diffRow(over));
    if (diffs.isNotEmpty && short == 0 && over == 0) rows.add(diffRow(0));
  }

  final manyBranches = shifts.map((s) => '${s['branchName'] ?? ''}').toSet().length > 1;
  final now = DateTime.now();
  String at(DateTime d) => DateFormat(
          d.year == report.from.toLocal().year || d.year == now.year ? 'dd/MM HH:mm' : 'dd/MM/yyyy HH:mm')
      .format(d);
  for (var i = 0; i < shifts.length; i++) {
    final s = shifts[i];
    final opened = parseApiUtcDateTime(s['openedAt']);
    final closed = parseApiUtcDateTime(s['closedAt']);
    final name = '${s['staffName'] ?? ''}'.trim();
    final branch = '${s['branchName'] ?? ''}'.trim();
    rows.add(head('CA ${i + 1}${name.isEmpty ? '' : ' · $name'}'));
    if (manyBranches && branch.isNotEmpty) rows.add(row('Chi nhánh: $branch', ''));
    if (opened != null) {
      final sameDay = closed != null && _sameDay(opened, closed);
      rows.add(row(
          '${at(opened)} – ${closed == null ? 'đang mở' : sameDay ? DateFormat('HH:mm').format(closed) : at(closed)}',
          ''));
    }
    if (s['failed'] == true) {
      rows.add(row('(chưa tải được đơn hàng của ca)', ''));
    } else {
      final revenue = _n(s['revenue']), payable = _n(s['payable']);
      rows
        ..add(row('Số đơn', '${_n(s['orderCount']).toInt()}'))
        // Cùng cách tính với «DT ròng» của phần tổng (đã trừ chiết khấu, chưa VAT / phí).
        ..add(row('DT ròng', _money(revenue)));
      if ((payable - revenue).abs() >= 0.5) rows.add(row('Phải thu (VAT, phí)', _money(payable)));
      for (final p in (s['payments'] as List? ?? const []).whereType<Map>()) {
        rows.add(row('${p['paymentMethod']}', _money(_n(p['total']))));
      }
      if (_n(s['debtTotal']) > 0) rows.add(row('Ghi nợ', _money(_n(s['debtTotal']))));
      if (_n(s['depositApplied']) > 0) rows.add(row('Trừ cọc $posBookingWord', _money(_n(s['depositApplied']))));
    }
    // Két: đầu ca + tiền mặt bán hàng (dòng «Tiền mặt» ở trên) ± các khoản dưới = kỳ vọng.
    rows.add(row('Tiền đầu ca', _money(_n(s['openingCash']))));
    for (final (key, label, sign) in const [
      ('debtCash', 'Thu nợ khách', ''),
      ('depositCash', 'Thu cọc', ''),
      ('otherCashIn', 'Thu khác', ''),
      ('refundCash', 'Hoàn tiền trả hàng', '-'),
      ('depositRefundCash', 'Hoàn cọc', '-'),
      ('otherCashOut', 'Chi khác', '-'),
    ]) {
      if (_n(s[key]) != 0) rows.add(row(label, '$sign${_money(_n(s[key]))}'));
    }
    rows.add(row('Két phải có', _money(_n(s['expectedCash']))));
    if (s['countedCash'] != null) rows.add(row('Két đếm được', _money(_n(s['countedCash']))));
    if (s['difference'] != null) rows.add(diffRow(_n(s['difference'])));
  }
  return rows;
}
