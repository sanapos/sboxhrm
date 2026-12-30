import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../models/pos_end_of_day_report.dart';
import '../models/pos_store_printer.dart';
import '../widgets/notification_overlay.dart';
import 'pos_end_of_day_shifts.dart';
import 'pos_html_print.dart';
import 'pos_pdf_fonts.dart';
import 'pos_print_orchestrator.dart';
import 'pos_printer_transport.dart';
import 'pos_resource_words.dart';
import 'pos_store_printer_mapper.dart';
import 'pos_sunmi_native_print.dart';
import 'pos_thermal_printer_service.dart';
import 'pos_thermal_printer_settings.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

enum PosEndOfDayPrintFormat {
  /// Bill nhiệt 58mm (Sunmi V2s / K58).
  bill58,

  /// Bill nhiệt 80mm.
  bill80,

  /// Báo cáo A4.
  a4;

  bool get isThermalBill => this == bill58 || this == bill80;

  int get paperWidthMm => switch (this) {
        bill58 => 58,
        bill80 => 80,
        a4 => 210,
      };

  int get thermalChars => paperWidthMm <= 58 ? 32 : 48;

  String get label => switch (this) {
        bill58 => 'Bill K58',
        bill80 => 'Bill K80',
        a4 => 'Khổ A4',
      };
}

String buildPosEndOfDayHtml(
  PosEndOfDayReport report, {
  PosEndOfDayPrintFormat format = PosEndOfDayPrintFormat.bill58,
  bool showProductDetail = true,
  List<Map<String, dynamic>> shifts = const [],
}) {
  return format == PosEndOfDayPrintFormat.a4
      ? _buildA4(report, showProductDetail: showProductDetail, shifts: shifts)
      : _buildBillHtml(
          report,
          showProductDetail: showProductDetail,
          shifts: shifts,
          paperWidthMm: format.paperWidthMm,
        );
}

String _money(num v) => NumberFormat('#,##0', 'vi_VN').format(v);
String _qty(num v) => NumberFormat('#,##0.##', 'vi_VN').format(v);
String _dt(DateTime d) => DateFormat('dd/MM/yyyy HH:mm').format(d.toLocal());
String _d(DateTime d) => DateFormat('dd/MM/yyyy').format(d.toLocal());
String _dtShort(DateTime d) => DateFormat('dd/MM HH:mm').format(d.toLocal());

String _lr(String left, String right, int width) {
  final r = right.trim();
  final gap = 1;
  final maxL = (width - r.length - gap).clamp(4, width);
  var l = left.trim();
  if (l.length > maxL) l = '${l.substring(0, maxL - 1)}…';
  return '${l.padRight(maxL)}${' ' * gap}$r';
}

String _rule(int width, [String ch = '-']) =>
    List.filled(width.clamp(8, 64), ch).join();

/// Dòng thermal đã căn trái/phải theo khổ giấy.
class _EodThermalLayout {
  _EodThermalLayout(this.report,
      {required this.chars, required this.showProductDetail, this.shifts = const []});

  final PosEndOfDayReport report;
  final int chars;
  final bool showProductDetail;

  /// Tổng kết từng ca (quản lý) — rỗng thì phiếu chỉ có phần tổng.
  final List<Map<String, dynamic>> shifts;

  String get staff =>
      report.staffName ?? report.staffEmail ?? 'Tất cả nhân viên';

  bool get _hasDeposit =>
      report.depositCollected != 0 ||
      report.depositRefunded != 0 ||
      report.depositForfeited != 0 ||
      report.depositHeld != 0 ||
      report.depositApplied != 0;

  List<String> buildLines() {
    final r = report;
    final lines = <String>[
      _rule(chars, '='),
      'NV: $staff',
      '${_dtShort(r.from)} – ${_dtShort(r.to)}',
      _rule(chars),
      '>> BÁN HÀNG',
      _lr('Số đơn', '${r.orderCount}', chars),
      _lr('Doanh thu', _money(r.totalSales), chars),
      if (r.lineDiscountTotal > 0)
        _lr('CK mặt hàng', _money(r.lineDiscountTotal), chars),
      if (r.orderDiscount != 0) _lr('Chiết khấu đơn', _money(r.orderDiscount), chars),
      if (r.voucherDiscount > 0)
        _lr('Voucher', _money(r.voucherDiscount), chars),
      if (r.pointsDiscount > 0)
        _lr('CK điểm', _money(r.pointsDiscount), chars),
      if (r.vat != 0) _lr('VAT', _money(r.vat), chars),
      if (r.surchargeTotal > 0)
        _lr('Phụ thu', _money(r.surchargeTotal), chars),
      if (r.deliveryFeeTotal > 0)
        _lr('Phí GH', _money(r.deliveryFeeTotal), chars),
      _lr('DT ròng', _money(r.netSales), chars),
      if (r.closedOffDayOrders.isNotEmpty) ...[
        _rule(chars),
        '>> CHỐT NGÀY KHÁC',
        _lr('Số HĐ', '${r.closedOffDayCount}', chars),
        for (final o in r.closedOffDayOrders)
          _lr(o.orderNo, o.draftDayLabel, chars),
      ],
      _rule(chars),
      '>> TRẢ / HỦY',
      _lr('Trả hàng trong ngày', _money(r.refundTotal), chars),
      _lr('Hủy đơn', '${r.canceledCount}', chars),
      if (r.canceledTotal > 0) _lr('GT hủy', _money(r.canceledTotal), chars),
      _rule(chars),
      '>> THANH TOÁN BÁN HÀNG',
      _lr('Tiền mặt HĐ', _money(r.cashTotal), chars),
      if (r.debtTotal != 0) _lr('Ghi nợ', _money(r.debtTotal), chars),
    ];

    for (final p in r.payments) {
      final m = p.paymentMethod.toLowerCase();
      if (m.contains('mặt') || m == 'cash' || m.contains('ghi nợ') || m.contains('debt')) {
        continue;
      }
      lines.add(_lr(p.paymentMethod, _money(p.total), chars));
    }
    lines.addAll([
      _lr('Thực thu HĐ', _money(r.actualReceived), chars),
      // Quán không nhận cọc: 5 dòng «0» chỉ tốn giấy.
      if (_hasDeposit) ...[
        _rule(chars),
        '>> CỌC ${posBookingWord.toUpperCase()}',
        _lr('Thu cọc hôm nay', _money(r.depositCollected), chars),
        for (final p in r.depositByPayment)
          _lr(p.paymentMethod, _money(p.total), chars),
        if (r.depositRefunded != 0) _lr('Hoàn cọc', _money(r.depositRefunded), chars),
        if (r.depositForfeited != 0) _lr('Mất cọc', _money(r.depositForfeited), chars),
        _lr('Đang giữ', _money(r.depositHeld), chars),
        if (r.depositApplied != 0) _lr('Đã trừ HĐ', _money(r.depositApplied), chars),
      ],
      // Thu nợ / hoàn trả (màn hình có, phiếu trước đây thiếu) — «Tiền mặt thu trong kỳ» = tiền mặt HĐ + cọc
      // tiền mặt + thu nợ tiền mặt − hoàn tiền mặt ± thu/chi khác; thiếu 2 dòng này số trên giấy không cộng ra.
      ..._cashFlowRows().map((e) => e.left.startsWith('>>') ? e.left : _lr(e.left, e.right, chars)),
      if (r.otherCashIn > 0) _lr('Thu tiền mặt khác', _money(r.otherCashIn), chars),
      if (r.otherCashOut > 0) _lr('Chi tiền mặt khác', '-${_money(r.otherCashOut)}', chars),
      _rule(chars),
      _lr('TIỀN MẶT THU TRONG KỲ', _money(r.drawerCash), chars),
      '(chưa gồm tiền đầu ca)',
      _lr('QUỸ VÀO HÔM NAY', _money(r.fundInToday), chars),
    ]);

    for (final e in buildPosEodShiftRows(r, shifts)) {
      if (e.left.startsWith('>>')) {
        lines
          ..add(_rule(chars))
          ..add(e.left);
      } else {
        lines.add(e.right.isEmpty ? e.left : _lr(e.left, e.right, chars));
      }
    }

    if (showProductDetail && r.products.isNotEmpty) {
      lines.add(_rule(chars));
      lines.add(PosThermalPrinterService.productRow('HÀNG BÁN', 'SL', 'Tiền'));
      for (final p in r.products) {
        lines.add(PosThermalPrinterService.productRow(
            p.productName, _qty(p.qty), _money(p.revenue)));
      }
      lines.add(_rule(chars));
    }

    return lines;
  }

  /// Khách trả nợ (+) / hoàn tiền trả hàng (−) trong kỳ và COD hãng chuyển về — các khoản cấu thành
  /// «Tiền mặt thu trong kỳ» / «Quỹ vào hôm nay» ngoài tiền bán hàng và cọc. Dòng «>> …» là đề mục.
  List<({String left, String right, bool bold})> _cashFlowRows() {
    final r = report;
    return [
      if (r.debtCollected > 0 || r.refundPaid > 0) ...[
        (left: '>> THU NỢ / HOÀN TRẢ', right: '', bold: true),
        (left: 'Khách trả nợ', right: _money(r.debtCollected), bold: false),
        if ((r.debtCollectedCash - r.debtCollected).abs() >= 0.5)
          (left: '  · tiền mặt', right: _money(r.debtCollectedCash), bold: false),
        (left: 'Hoàn tiền trả hàng', right: r.refundPaid > 0 ? '-${_money(r.refundPaid)}' : '0', bold: false),
        if ((r.refundPaidCash - r.refundPaid).abs() >= 0.5)
          (left: '  · tiền mặt', right: r.refundPaidCash > 0 ? '-${_money(r.refundPaidCash)}' : '0', bold: false),
      ],
      if (r.codCollected > 0) (left: 'COD hãng VC trả (TK)', right: _money(r.codCollected), bold: false),
    ];
  }

  /// Nội dung tiếng Việt đầy đủ cho Sunmi native / PDF (không ASCII hóa).
  List<({String left, String right, bool bold})> salesRows() => [
        (left: 'Số đơn', right: '${report.orderCount}', bold: false),
        (left: 'Doanh thu', right: _money(report.totalSales), bold: false),
        if (report.lineDiscountTotal > 0)
          (left: 'CK mặt hàng', right: _money(report.lineDiscountTotal), bold: false),
        (left: 'Chiết khấu đơn', right: _money(report.orderDiscount), bold: false),
        if (report.voucherDiscount > 0)
          (left: 'Voucher', right: _money(report.voucherDiscount), bold: false),
        if (report.pointsDiscount > 0)
          (left: 'CK điểm', right: _money(report.pointsDiscount), bold: false),
        (left: 'VAT', right: _money(report.vat), bold: false),
        if (report.surchargeTotal > 0)
          (left: 'Phụ thu', right: _money(report.surchargeTotal), bold: false),
        if (report.deliveryFeeTotal > 0)
          (left: 'Phí GH', right: _money(report.deliveryFeeTotal), bold: false),
        (left: 'DT ròng', right: _money(report.netSales), bold: true),
        if (report.closedOffDayOrders.isNotEmpty)
          (left: 'Chốt ngày khác', right: '${report.closedOffDayCount}', bold: false),
      ];

  List<({String left, String right, bool bold})> offDayRows() =>
      report.closedOffDayOrders
          .map((o) => (left: o.orderNo, right: o.draftDayLabel, bold: false))
          .toList();

  List<({String left, String right, bool bold})> refundRows() => [
        (left: 'Trả hàng trong ngày', right: _money(report.refundTotal), bold: false),
        (left: 'Hủy đơn', right: '${report.canceledCount}', bold: false),
        if (report.canceledTotal > 0)
          (left: 'GT hủy', right: _money(report.canceledTotal), bold: false),
      ];

  List<({String left, String right, bool bold})> paymentRows() {
    final rows = <({String left, String right, bool bold})>[
      (left: 'Tiền mặt HĐ', right: _money(report.cashTotal), bold: false),
      (left: 'Ghi nợ', right: _money(report.debtTotal), bold: false),
    ];
    for (final p in report.payments) {
      final m = p.paymentMethod.toLowerCase();
      if (m.contains('mặt') || m == 'cash' || m.contains('ghi nợ') || m.contains('debt')) {
        continue;
      }
      rows.add((left: p.paymentMethod, right: _money(p.total), bold: false));
    }
    rows.add((left: 'Thực thu HĐ', right: _money(report.actualReceived), bold: false));
    rows.add((left: 'Thu cọc hôm nay', right: _money(report.depositCollected), bold: false));
    for (final p in report.depositByPayment) {
      rows.add((left: 'Cọc ${p.paymentMethod}', right: _money(p.total), bold: false));
    }
    rows.add((left: 'Hoàn cọc', right: _money(report.depositRefunded), bold: false));
    rows.add((left: 'Mất cọc', right: _money(report.depositForfeited), bold: false));
    rows.add((left: 'Đang giữ', right: _money(report.depositHeld), bold: false));
    for (final e in _cashFlowRows()) {
      // Sunmi / PDF không có đề mục riêng giữa nhóm — đề mục in thành dòng đậm không số.
      rows.add(e.left.startsWith('>> ')
          ? (left: e.left.substring(3), right: '', bold: true)
          : e);
    }
    if (report.otherCashIn > 0) {
      rows.add((left: 'Thu tiền mặt khác', right: _money(report.otherCashIn), bold: false));
    }
    if (report.otherCashOut > 0) {
      rows.add((left: 'Chi tiền mặt khác', right: '-${_money(report.otherCashOut)}', bold: false));
    }
    rows.add((left: 'TIỀN MẶT THU TRONG KỲ', right: _money(report.drawerCash), bold: true));
    rows.add((left: '(chưa gồm tiền đầu ca)', right: '', bold: false));
    rows.add((left: 'QUỸ VÀO HÔM NAY', right: _money(report.fundInToday), bold: true));
    return rows;
  }

  List<({String name, String qty, String amount})> productRows() {
    if (!showProductDetail) return const [];
    return report.products
        .map((p) => (
              name: p.productName,
              qty: _qty(p.qty),
              amount: _money(p.revenue),
            ))
        .toList();
  }
}

/// Dòng phiếu nhiệt cuối ngày (K58 = 32 ký tự, K80 = 48) — cho test.
@visibleForTesting
List<String> buildPosEndOfDayThermalLines(
  PosEndOfDayReport report, {
  int chars = 32,
  bool showProductDetail = true,
  List<Map<String, dynamic>> shifts = const [],
}) =>
    _EodThermalLayout(report, chars: chars, showProductDetail: showProductDetail, shifts: shifts)
        .buildLines();

/// Dòng thanh toán / cọc / két cho bản in Sunmi native và PDF — cho test.
@visibleForTesting
List<({String left, String right, bool bold})> buildPosEndOfDayPaymentRows(PosEndOfDayReport report) =>
    _EodThermalLayout(report, chars: 32, showProductDetail: false).paymentRows();

String _buildBillHtml(
  PosEndOfDayReport r, {
  required bool showProductDetail,
  required int paperWidthMm,
  List<Map<String, dynamic>> shifts = const [],
}) {
  final staff = r.staffName ?? r.staffEmail ?? 'Tất cả nhân viên';
  final k58 = paperWidthMm <= 58;
  final pageW = k58 ? '58mm' : '80mm';
  final font = k58 ? '10px' : '11px';
  final title = k58 ? '13px' : '15px';

  String row(String label, String amt, {bool bold = false, bool sub = false}) {
    final weight = bold ? 'font-weight:700;' : '';
    final pad = sub ? 'padding-left:10px;color:#444;' : '';
    return '<tr style="$weight">'
        '<td style="$pad">${_esc(label)}</td>'
        '<td class="amt">${_esc(amt)}</td></tr>';
  }

  String section(String name) =>
      '<tr class="sec"><td colspan="2">${_esc(name)}</td></tr>';

  final rows = StringBuffer()
    ..write(section('BÁN HÀNG'))
    ..write(row('Số đơn hàng', '${r.orderCount}'))
    ..write(row('Tổng doanh thu', _money(r.totalSales)));
  if (r.lineDiscountTotal > 0) {
    rows.write(row('CK mặt hàng', _money(r.lineDiscountTotal)));
  }
  rows.write(row('Chiết khấu đơn', _money(r.orderDiscount)));
  if (r.voucherDiscount > 0) {
    rows.write(row('Voucher', _money(r.voucherDiscount)));
  }
  if (r.pointsDiscount > 0) {
    rows.write(row('CK điểm', _money(r.pointsDiscount)));
  }
  rows.write(row('VAT', _money(r.vat)));
  if (r.surchargeTotal > 0) {
    rows.write(row('Phụ thu', _money(r.surchargeTotal)));
  }
  if (r.deliveryFeeTotal > 0) {
    rows.write(row('Phí giao hàng', _money(r.deliveryFeeTotal)));
  }
  rows.write(row('Doanh thu ròng', _money(r.netSales), bold: true));
  if (r.closedOffDayOrders.isNotEmpty) {
    rows.write(section('CHỐT NGÀY KHÁC'));
    rows.write(row('Số HĐ', '${r.closedOffDayCount}'));
    for (final o in r.closedOffDayOrders) {
      rows.write(row(o.orderNo, o.draftDayLabel, sub: true));
    }
  }
  rows
    ..write(section('TRẢ / HỦY'))
    ..write(row('Trả hàng trong ngày', _money(r.refundTotal)))
    ..write(row('Hóa đơn hủy', '${r.canceledCount}'))
    ..write(section('THANH TOÁN BÁN HÀNG'))
    ..write(row('Tiền mặt HĐ', _money(r.cashTotal), sub: true))
    ..write(row('Ghi nợ', _money(r.debtTotal), sub: true));

  for (final p in r.payments) {
    final m = p.paymentMethod.toLowerCase();
    if (m.contains('mặt') || m == 'cash') continue;
    rows.write(row(p.paymentMethod, _money(p.total), sub: true));
  }
  rows
    ..write(row('Thực thu HĐ', _money(r.actualReceived)))
    ..write(section('CỌC ${posBookingWord.toUpperCase()}'))
    ..write(row('Thu cọc hôm nay', _money(r.depositCollected), sub: true));
  for (final p in r.depositByPayment) {
    rows.write(row(p.paymentMethod, _money(p.total), sub: true));
  }
  rows
    ..write(row('Hoàn cọc', _money(r.depositRefunded), sub: true))
    ..write(row('Mất cọc', _money(r.depositForfeited), sub: true))
    ..write(row('Đang giữ', _money(r.depositHeld), sub: true));
  if (r.debtCollected > 0 || r.refundPaid > 0) {
    rows
      ..write(section('THU NỢ / HOÀN TRẢ'))
      ..write(row('Khách trả nợ', _money(r.debtCollected), sub: true));
    if ((r.debtCollectedCash - r.debtCollected).abs() >= 0.5) {
      rows.write(row('· tiền mặt', _money(r.debtCollectedCash), sub: true));
    }
    rows.write(row('Hoàn tiền trả hàng', r.refundPaid > 0 ? '-${_money(r.refundPaid)}' : '0', sub: true));
    if ((r.refundPaidCash - r.refundPaid).abs() >= 0.5) {
      rows.write(row('· tiền mặt', r.refundPaidCash > 0 ? '-${_money(r.refundPaidCash)}' : '0', sub: true));
    }
  }
  if (r.codCollected > 0) {
    rows.write(row('COD hãng vận chuyển trả (vào TK)', _money(r.codCollected), sub: true));
  }
  rows
    ..write(r.otherCashIn > 0 ? row('Thu tiền mặt khác', _money(r.otherCashIn), sub: true) : '')
    ..write(r.otherCashOut > 0 ? row('Chi tiền mặt khác', '-${_money(r.otherCashOut)}', sub: true) : '')
    ..write(row('TIỀN MẶT THU TRONG KỲ', _money(r.drawerCash), bold: true))
    ..write(row('(chưa gồm tiền đầu ca)', '', sub: true))
    ..write(row('QUỸ VÀO HÔM NAY', _money(r.fundInToday), bold: true));

  for (final e in buildPosEodShiftRows(r, shifts)) {
    rows.write(e.left.startsWith('>> ')
        ? section(e.left.substring(3))
        : row(e.left, e.right, bold: e.bold, sub: true));
  }

  if (showProductDetail && r.products.isNotEmpty) {
    rows.write(section('HÀNG BÁN'));
    for (final p in r.products) {
      // Một dòng mỗi món; tên dài xuống dòng trong cột của nó, SL · tiền không ngắt dòng.
      rows.write(row(p.productName, '${_qty(p.qty)} · ${_money(p.revenue)}', sub: true));
    }
    if (r.lineDiscountTotal > 0) {
      rows.write(row('CK mặt hàng', _money(r.lineDiscountTotal)));
    }
  }

  return '''
<!DOCTYPE html>
<html><head><meta charset="utf-8"/>
<style>
  @page { margin: 3mm; size: $pageW auto; }
  body { font-family: Arial, sans-serif; font-size: $font; margin: 0; color: #111; }
  h1 { font-size: $title; text-align: center; margin: 0 0 2px; letter-spacing: 0.3px; }
  .badge { text-align: center; font-size: 9px; color: #555; margin-bottom: 6px; }
  .meta { text-align: center; font-size: 9px; margin-bottom: 8px; line-height: 1.35; }
  table { width: 100%; border-collapse: collapse; }
  td { padding: 3px 1px; vertical-align: top; border-bottom: 1px dotted #ccc; }
  td.amt { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
  tr.sec td { border-bottom: 1px solid #111; font-weight: 700; padding-top: 8px;
    letter-spacing: 0.4px; font-size: 9px; }
  .footer { margin-top: 10px; font-size: 8px; text-align: center; color: #666; }
</style></head><body>
  ${r.storeName != null && r.storeName!.isNotEmpty ? '<div class="meta"><b>${_esc(r.storeName!)}</b></div>' : ''}
  <h1>TỔNG KẾT CUỐI NGÀY</h1>
  <div class="badge">Bill ${k58 ? 'K58' : 'K80'}</div>
  <div class="meta">
    <div>NV: ${_esc(staff)}</div>
    <div>${_dt(r.from)} – ${_dt(r.to)}</div>
  </div>
  <table>${rows.toString()}</table>
  <div class="footer">In lúc ${_dt(r.generatedAt)} · SBOX POS</div>
</body></html>''';
}

String _buildA4(PosEndOfDayReport r,
    {required bool showProductDetail, List<Map<String, dynamic>> shifts = const []}) {
  final staff = r.staffName ?? r.staffEmail ?? 'Tất cả nhân viên';
  final summaryRows = '''
    <tr><td>Số đơn hàng</td><td class="r">${r.orderCount}</td></tr>
    <tr><td>Tổng doanh thu</td><td class="r">${_money(r.totalSales)}</td></tr>
    ${r.lineDiscountTotal > 0 ? '<tr><td>CK mặt hàng</td><td class="r">${_money(r.lineDiscountTotal)}</td></tr>' : ''}
    <tr><td>Chiết khấu đơn</td><td class="r">${_money(r.orderDiscount)}</td></tr>
    ${r.voucherDiscount > 0 ? '<tr><td>Voucher</td><td class="r">${_money(r.voucherDiscount)}</td></tr>' : ''}
    ${r.pointsDiscount > 0 ? '<tr><td>CK điểm</td><td class="r">${_money(r.pointsDiscount)}</td></tr>' : ''}
    <tr><td>VAT</td><td class="r">${_money(r.vat)}</td></tr>
    ${r.surchargeTotal > 0 ? '<tr><td>Phụ thu</td><td class="r">${_money(r.surchargeTotal)}</td></tr>' : ''}
    ${r.deliveryFeeTotal > 0 ? '<tr><td>Phí giao hàng</td><td class="r">${_money(r.deliveryFeeTotal)}</td></tr>' : ''}
    <tr><td>Doanh thu ròng</td><td class="r">${_money(r.netSales)}</td></tr>
    ${r.closedOffDayOrders.isNotEmpty ? '<tr><td>Chốt ngày khác</td><td class="r">${r.closedOffDayCount}</td></tr>' : ''}
    <tr><td>Trả hàng trong ngày</td><td class="r">${_money(r.refundTotal)}</td></tr>
    <tr><td>Hóa đơn hủy</td><td class="r">${r.canceledCount} (${_money(r.canceledTotal)})</td></tr>
    <tr><td>Tiền mặt</td><td class="r">${_money(r.cashTotal)}</td></tr>
    <tr><td>Ghi nợ</td><td class="r">${_money(r.debtTotal)}</td></tr>
    <tr><td><b>Thực thu</b></td><td class="r"><b>${_money(r.actualReceived)}</b></td></tr>
    ${r.debtCollected > 0 || r.refundPaid > 0 ? '<tr><td>Khách trả nợ</td><td class="r">${_money(r.debtCollected)}</td></tr><tr><td>Hoàn tiền trả hàng</td><td class="r">${r.refundPaid > 0 ? '-' : ''}${_money(r.refundPaid)}</td></tr>' : ''}
    ${r.codCollected > 0 ? '<tr><td>COD hãng vận chuyển trả (vào TK)</td><td class="r">${_money(r.codCollected)}</td></tr>' : ''}
    <tr><td><b>Tiền mặt thu trong kỳ</b> (chưa gồm tiền đầu ca)</td><td class="r"><b>${_money(r.drawerCash)}</b></td></tr>
    <tr><td><b>Quỹ vào hôm nay</b></td><td class="r"><b>${_money(r.fundInToday)}</b></td></tr>
    <tr><td>Giảm giá dòng hàng</td><td class="r">${_money(r.lineDiscountTotal)}</td></tr>
  ''';

  final shiftRows = buildPosEodShiftRows(r, shifts);
  final shiftTable = shiftRows.isEmpty
      ? ''
      : '''
<h3>Chi tiết từng ca</h3>
<table class="grid"><tbody>
  ${shiftRows.map((e) => e.left.startsWith('>> ') ? '<tr><th colspan="2">${_esc(e.left.substring(3))}</th></tr>' : e.bold ? '<tr><td><b>${_esc(e.left)}</b></td><td class="r"><b>${_esc(e.right)}</b></td></tr>' : '<tr><td>${_esc(e.left)}</td><td class="r">${_esc(e.right)}</td></tr>').join()}
</tbody></table>''';

  final productTable = showProductDetail && r.products.isNotEmpty
      ? '''
<h3>Hàng hóa bán ra</h3>
<table class="grid">
  <thead><tr>
    <th>STT</th><th>Tên hàng</th><th class="r">SL</th><th class="r">Doanh thu</th><th class="r">Giảm giá</th>
  </tr></thead>
  <tbody>
    ${r.products.asMap().entries.map((e) {
      final p = e.value;
      return '<tr><td>${e.key + 1}</td><td>${_esc(p.productName)}</td>'
          '<td class="r">${_qty(p.qty)}</td><td class="r">${_money(p.revenue)}</td>'
          '<td class="r">${_money(p.lineDiscount)}</td></tr>';
    }).join()}
  </tbody>
</table>'''
      : '';

  final txTable = r.transactions.isNotEmpty
      ? '''
<h3>Chi tiết giao dịch</h3>
<table class="grid">
  <thead><tr>
    <th>Mã GD</th><th>Thời gian</th><th class="r">SL</th><th class="r">Doanh thu</th>
    <th class="r">VAT</th><th class="r">Phí trả</th><th class="r">Thực thu</th><th>HTTT</th>
  </tr></thead>
  <tbody>
    ${r.transactions.map((t) => '''
      <tr>
        <td>${_esc(t.closedOffDay ? '${t.orderNo} · ${t.note ?? 'Chốt ngày khác'}' : t.orderNo)}</td>
        <td>${_dt(t.createdAt)}</td>
        <td class="r">${_qty(t.qty)}</td>
        <td class="r">${_money(t.revenue)}</td>
        <td class="r">${_money(t.vat)}</td>
        <td class="r">${_money(t.returnFee)}</td>
        <td class="r">${_money(t.actualReceived)}</td>
        <td>${_esc(t.paymentMethod)}</td>
      </tr>''').join()}
  </tbody>
</table>'''
      : '';

  return '''
<!DOCTYPE html>
<html><head><meta charset="utf-8"/>
<style>
  @page { size: A4; margin: 12mm; }
  body { font-family: Arial, sans-serif; font-size: 12px; color: #111; }
  h1 { text-align: center; font-size: 20px; margin: 0 0 4px; }
  h2 { font-size: 14px; margin: 16px 0 8px; color: #2563EB; }
  h3 { font-size: 13px; margin: 14px 0 6px; }
  .meta { text-align: center; margin-bottom: 16px; line-height: 1.5; }
  table.sum { width: 100%; max-width: 520px; margin: 0 auto 12px; border-collapse: collapse; }
  table.sum td { padding: 5px 8px; border-bottom: 1px solid #e5e7eb; }
  table.sum td.r { text-align: right; font-variant-numeric: tabular-nums; }
  table.grid { width: 100%; border-collapse: collapse; font-size: 11px; }
  table.grid th, table.grid td { border: 1px solid #d1d5db; padding: 5px 6px; }
  table.grid th { background: #f3f4f6; text-align: left; }
  table.grid td.r, table.grid th.r { text-align: right; }
  .footer { margin-top: 20px; text-align: center; font-size: 10px; color: #666; }
</style></head><body>
  <h1>BÁO CÁO CUỐI NGÀY VỀ BÁN HÀNG</h1>
  <div class="meta">
    ${r.storeName != null && r.storeName!.isNotEmpty ? '<div><b>${_esc(r.storeName!)}</b></div>' : ''}
    <div>Ngày bán: ${_d(r.from)} – ${_d(r.to)}</div>
    <div>Nhân viên: ${_esc(staff)}</div>
  </div>
  <h2>Tổng kết</h2>
  <table class="sum">$summaryRows</table>
  ${r.closedOffDayOrders.isNotEmpty ? '''
<h3>Hóa đơn chốt ngày khác</h3>
<table class="grid">
  <thead><tr><th>Mã HĐ</th><th>Nháp</th><th class="r">Thành tiền</th></tr></thead>
  <tbody>
    ${r.closedOffDayOrders.map((o) => '<tr><td>${_esc(o.orderNo)}</td><td>${_esc(o.draftDayLabel)}</td><td class="r">${_money(o.total)}</td></tr>').join()}
  </tbody>
</table>''' : ''}
  $shiftTable
  $productTable
  $txTable
  <div class="footer">In lúc ${_dt(r.generatedAt)} · SBOX POS</div>
</body></html>''';
}

String _esc(String s) =>
    s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

Future<Uint8List> buildPosEndOfDayPdfBytes(
  PosEndOfDayReport r, {
  PosEndOfDayPrintFormat format = PosEndOfDayPrintFormat.bill58,
  bool showProductDetail = true,
  List<Map<String, dynamic>> shifts = const [],
}) async {
  // Phông mặc định của thư viện PDF không có chữ tiếng Việt → tên hàng, đề mục ra ô vuông.
  final fonts = await loadPosPdfFonts();
  final pdf = pw.Document(
    theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
  );
  final shiftRows = buildPosEodShiftRows(r, shifts);
  final staff = r.staffName ?? r.staffEmail ?? 'Tất cả nhân viên';
  final pageFormat = switch (format) {
    PosEndOfDayPrintFormat.a4 => PdfPageFormat.a4,
    PosEndOfDayPrintFormat.bill58 => PdfPageFormat.roll57,
    PosEndOfDayPrintFormat.bill80 => PdfPageFormat.roll80,
  };
  final layout = _EodThermalLayout(
    r,
    chars: format.thermalChars,
    showProductDetail: showProductDetail,
  );
  final fs = format == PosEndOfDayPrintFormat.bill58 ? 8.5 : 9.5;

  pw.Widget pair(String label, String value, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
        child: pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(
              child: pw.Text(
                label,
                style: pw.TextStyle(
                  fontSize: fs,
                  fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
                ),
              ),
            ),
            pw.Text(
              value,
              style: pw.TextStyle(
                fontSize: fs,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              ),
            ),
          ],
        ),
      );

  pw.Widget section(String title) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6, bottom: 2),
        child: pw.Text(
          title,
          style: pw.TextStyle(fontSize: fs, fontWeight: pw.FontWeight.bold),
          textAlign: pw.TextAlign.center,
        ),
      );

  List<pw.Widget> shiftWidgets() => [
        for (final e in shiftRows)
          e.left.startsWith('>> ')
              ? section(e.left.substring(3))
              : pair(e.left, e.right, bold: e.bold),
      ];

  if (format == PosEndOfDayPrintFormat.a4) {
    // Nhiều trang: trước đây dồn vào một trang nên danh sách hàng dài bị cắt mất phần cuối.
    pdf.addPage(
      pw.MultiPage(
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.all(12),
        maxPages: 200,
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        footer: (ctx) => pw.Center(
          child: pw.Text(tr('In lúc ${_dt(r.generatedAt)} · SBOX POS'),
              style: const pw.TextStyle(fontSize: 8)),
        ),
        build: (ctx) => [
              pw.Center(
                child: pw.Text(tr('BÁO CÁO CUỐI NGÀY VỀ BÁN HÀNG'),
                  style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold),
                ),
              ),
              pw.SizedBox(height: 8),
              if (r.storeName != null && r.storeName!.isNotEmpty)
                pw.Center(child: pw.Text(r.storeName!, style: const pw.TextStyle(fontSize: 10))),
              pw.Center(child: pw.Text(tr('Nhân viên: $staff'), style: const pw.TextStyle(fontSize: 9))),
              pw.Center(
                child: pw.Text('${_dt(r.from)} - ${_dt(r.to)}',
                    style: const pw.TextStyle(fontSize: 9)),
              ),
              pw.SizedBox(height: 12),
              ...layout.salesRows().map((e) => pair(e.left, e.right, bold: e.bold)),
              ...layout.refundRows().map((e) => pair(e.left, e.right, bold: e.bold)),
              ...layout.paymentRows().map((e) => pair(e.left, e.right, bold: e.bold)),
              pair('Thực thu', _money(r.actualReceived), bold: true),
              if (shiftRows.isNotEmpty) ...[
                pw.SizedBox(height: 10),
                pw.Text(tr('Chi tiết từng ca'),
                    style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                ...shiftWidgets(),
              ],
              if (showProductDetail && r.products.isNotEmpty) ...[
                pw.SizedBox(height: 10),
                pw.Text(tr('Hàng hóa bán ra'),
                    style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                ...r.products.map(
                      (p) => pair(p.productName, '${_qty(p.qty)} · ${_money(p.revenue)}'),
                    ),
              ],
        ],
      ),
    );
    return Uint8List.fromList(await pdf.save());
  }

  pdf.addPage(
    pw.Page(
      pageFormat: pageFormat,
      margin: const pw.EdgeInsets.all(8),
      build: (ctx) {
        return pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (r.storeName != null && r.storeName!.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  r.storeName!.trim(),
                  style: pw.TextStyle(fontSize: fs + 1, fontWeight: pw.FontWeight.bold),
                  textAlign: pw.TextAlign.center,
                ),
              ),
            pw.Center(
              child: pw.Text(tr('TỔNG KẾT CUỐI NGÀY'),
                style: pw.TextStyle(fontSize: fs + 2, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Center(
              child: pw.Text(
                'Bill ${format == PosEndOfDayPrintFormat.bill58 ? 'K58' : 'K80'}',
                style: pw.TextStyle(fontSize: fs - 1),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Text('NV: $staff', style: pw.TextStyle(fontSize: fs)),
            pw.Text(tr('Từ: ${_dtShort(r.from)}'), style: pw.TextStyle(fontSize: fs - 0.5)),
            pw.Text(tr('Đến: ${_dtShort(r.to)}'), style: pw.TextStyle(fontSize: fs - 0.5)),
            pw.Divider(thickness: 0.6),
            section('BÁN HÀNG'),
            ...layout.salesRows().map((e) => pair(e.left, e.right, bold: e.bold)),
            if (layout.offDayRows().isNotEmpty) ...[
              pw.Divider(thickness: 0.4),
              section('CHỐT NGÀY KHÁC'),
              ...layout.offDayRows().map((e) => pair(e.left, e.right)),
            ],
            pw.Divider(thickness: 0.4),
            section('TRẢ / HỦY'),
            ...layout.refundRows().map((e) => pair(e.left, e.right, bold: e.bold)),
            pw.Divider(thickness: 0.4),
            section('THANH TOÁN / CỌC'),
            // «Tiền mặt thu trong kỳ» đã nằm trong paymentRows — trước đây in lặp thêm một dòng «TIỀN MẶT KÉT».
            ...layout.paymentRows().map((e) => pair(e.left, e.right, bold: e.bold)),
            pw.Divider(thickness: 0.8),
            if (shiftRows.isNotEmpty) ...[
              ...shiftWidgets(),
              pw.Divider(thickness: 0.8),
            ],
            if (layout.productRows().isNotEmpty) ...[
              section('HÀNG BÁN'),
              // Tên / SL / tiền trên một dòng — trước đây mỗi món 2 dòng.
              pw.Table(
                columnWidths: const {
                  0: pw.FlexColumnWidth(),
                  1: pw.IntrinsicColumnWidth(),
                  2: pw.IntrinsicColumnWidth(),
                },
                children: [
                  for (final p in layout.productRows())
                    pw.TableRow(children: [
                      pw.Text(p.name, style: pw.TextStyle(fontSize: fs)),
                      pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(horizontal: 6),
                        child: pw.Text(p.qty,
                            textAlign: pw.TextAlign.right,
                            style: pw.TextStyle(fontSize: fs)),
                      ),
                      pw.Text(p.amount,
                          textAlign: pw.TextAlign.right,
                          style: pw.TextStyle(fontSize: fs)),
                    ]),
                ],
              ),
            ],
            pw.SizedBox(height: 8),
            pw.Center(
              child: pw.Text(tr('In lúc ${_dt(r.generatedAt)} · SBOX POS'),
                style: pw.TextStyle(fontSize: fs - 1),
              ),
            ),
          ],
        );
      },
    ),
  );

  return Uint8List.fromList(await pdf.save());
}

/// Khổ giấy của máy in sẽ nhận phiếu tổng kết (cùng thứ tự chọn máy như [_printEndOfDayThermal]);
/// null = chưa cài máy in nào.
Future<PosEndOfDayPrintFormat?> resolvePosEndOfDayBillFormat() async {
  Future<PosEndOfDayPrintFormat> of(PosThermalPrinterSettings s) async {
    var mm = s.paperWidthMm;
    if (!kIsWeb &&
        s.connectionType == PosThermalConnectionType.sunmi &&
        await PosPrinterTransport.isSunmiDevice()) {
      mm = await PosSunmiNativePrint.effectivePaperMm(mm);
    }
    return mm <= 58 ? PosEndOfDayPrintFormat.bill58 : PosEndOfDayPrintFormat.bill80;
  }

  final orchestrator = PosPrintOrchestrator.instance;
  await orchestrator.refreshConfig();
  // Máy in ngay tại đây quyết định mẫu xem trước; máy dùng chung khác khổ vẫn tự vẽ theo khổ của nó.
  PosStorePrinter nearest(List<PosStorePrinter> list) =>
      list.firstWhere((p) => p.isDeviceLocal, orElse: () => list.first);
  final eod =
      await orchestrator.resolvePrintersForThisDevice(PosCloudDocumentTypes.endOfDayReport);
  if (eod.isNotEmpty) return of(toThermalSettings(nearest(eod)));
  if (!kIsWeb) {
    final local = await PosThermalPrinterSettings.load();
    if (local.enabled) return of(await PosPrinterTransport.prepareLocalSettings(local));
  }
  final invoice =
      await orchestrator.resolvePrintersForThisDevice(PosCloudDocumentTypes.saleInvoice);
  return invoice.isEmpty ? null : of(toThermalSettings(nearest(invoice)));
}

Future<void> printPosEndOfDayReport(
  BuildContext context,
  PosEndOfDayReport report, {
  PosEndOfDayPrintFormat format = PosEndOfDayPrintFormat.bill58,
  bool showProductDetail = true,
  List<Map<String, dynamic>> shifts = const [],
}) async {
  if (format.isThermalBill) {
    final printed = await _printEndOfDayThermal(
      report,
      format: format,
      showProductDetail: showProductDetail,
      shifts: shifts,
    );
    if (printed) return;
    if (kIsWeb) {
      NotificationOverlayManager().showError(
        title: 'Chưa in được',
        message: tr(
            'Chưa có máy in hóa đơn nào được chia sẻ. Trên thiết bị nối với máy in, mở Thiết lập SBOX › Máy in và bật «Chia sẻ máy in của thiết bị này».'),
      );
      return;
    }
  }

  final bytes = await buildPosEndOfDayPdfBytes(
    report,
    format: format,
    showProductDetail: showProductDetail,
    shifts: shifts,
  );
  final title = switch (format) {
    PosEndOfDayPrintFormat.a4 => 'TongKetCuoiNgay_A4',
    PosEndOfDayPrintFormat.bill58 => 'TongKetCuoiNgay_K58',
    PosEndOfDayPrintFormat.bill80 => 'TongKetCuoiNgay_K80',
  };

  if (!context.mounted) return;

  if (kIsWeb) {
    final html = buildPosEndOfDayHtml(
      report,
      format: format,
      showProductDetail: showProductDetail,
      shifts: shifts,
    );
    await showPosHtmlPrintDialog(context, title: title, htmlDocument: html);
    return;
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('In tổng kết · ${format.label}')),
      content: Text(tr('Chọn cách in hoặc xuất PDF.')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
        OutlinedButton(
          onPressed: () async {
            Navigator.pop(ctx);
            await Printing.layoutPdf(
              onLayout: (_) async => bytes,
              name: title,
            );
          },
          child: Text(tr('In')),
        ),
        FilledButton(
          onPressed: () async {
            Navigator.pop(ctx);
            await Printing.sharePdf(bytes: bytes, filename: '$title.pdf');
          },
          child: Text(tr('Xuất PDF')),
        ),
      ],
    ),
  );
}

/// K58/K80: máy cục bộ (app) rồi cloud/Agent. Web luôn gửi máy hóa đơn, không in trình duyệt.
Future<bool> _printEndOfDayThermal(
  PosEndOfDayReport report, {
  required PosEndOfDayPrintFormat format,
  required bool showProductDetail,
  required List<Map<String, dynamic>> shifts,
}) async {
  await PosPrintOrchestrator.instance.refreshConfig();
  final footer = 'In lúc ${_dt(report.generatedAt)} · SBOX POS';
  final header = report.storeName?.trim();
  const title = 'TỔNG KẾT CUỐI NGÀY';

  // Khổ theo máy in thật (như hóa đơn), không theo khổ đang xem trước: phiếu K80 vẽ 576 điểm gửi máy 58mm là vỡ chữ,
  // phiếu K58 in máy 80mm thì hẹp và dài.
  List<String> linesFor(int paperWidthMm) => _EodThermalLayout(
        report,
        chars: paperWidthMm <= 58 ? 32 : 48,
        showProductDetail: showProductDetail,
        shifts: shifts,
      ).buildLines();

  Future<List<int>> bytesFor(PosThermalPrinterSettings settings) =>
      PosThermalPrinterService.buildTextEscPosBytes(
        settings: settings,
        header: header,
        title: title,
        lines: linesFor(settings.paperWidthMm),
        footer: footer,
        tabular: true,
      );

  // Máy in tích hợp đã báo lỗi (hết giấy…): các bước sau không đẩy lại — nạp giấy vào sẽ ra 2–3 phiếu trùng.
  var sunmiFailed = false;
  Future<bool> printSunmi(PosThermalPrinterSettings settings, {int copies = 1}) async {
    if (sunmiFailed) return false;
    final ok = await PosSunmiNativePrint.printTextSlip(
      settings: settings,
      copies: copies,
      buildLines: (mm) => PosThermalPrinterService.buildTextImageLines(
        settings: settings.copyWith(paperSize: mm <= 58 ? 'K58' : 'K80'),
        header: header,
        title: title,
        lines: linesFor(mm),
        footer: footer,
        tabular: true,
      ),
    );
    sunmiFailed = !ok;
    return ok;
  }

  Future<bool> dispatch(String documentType, List<PosStorePrinter> printers) {
    return PosPrintOrchestrator.instance.dispatchEscPosToAll(
      documentType: documentType,
      onlyPrinters: printers,
      referenceNo: 'EOD-${_d(report.from)}',
      skipDedup: true,
      showFeedback: true,
      successTitle: 'In cuối ngày',
      buildBytes: (printer) => bytesFor(toThermalSettings(printer)),
      printOnThisSunmi: (printer, copies) =>
          printSunmi(toThermalSettings(printer), copies: copies),
    );
  }

  // Máy đã gán vai trò «Tổng kết cuối ngày» in trước. Trước đây máy Sunmi luôn đẩy vào máy in tích hợp — dịch vụ in
  // nhận lệnh cả khi hết giấy (báo thành công) nên máy in LAN được gán vai trò không bao giờ nhận phiếu.
  final eodPrinters = await PosPrintOrchestrator.instance
      .resolvePrintersForThisDevice(PosCloudDocumentTypes.endOfDayReport);
  if (eodPrinters.isNotEmpty &&
      await dispatch(PosCloudDocumentTypes.endOfDayReport, eodPrinters)) {
    return true;
  }


  if (!kIsWeb) {
    final local = await PosThermalPrinterSettings.load();
    if (local.enabled) {
      final settings = await PosPrinterTransport.prepareLocalSettings(local);
      var printed = false;

      if (settings.connectionType == PosThermalConnectionType.sunmi ||
          await PosPrinterTransport.isSunmiDevice()) {
        try {
          printed = await printSunmi(settings.copyWith(
            connectionType: PosThermalConnectionType.sunmi,
            printerBrand: PosThermalPrinterBrand.sunmi,
          ));
        } catch (e) {
          debugPrint('Sunmi EOD native print failed: $e');
        }
      }

      if (!printed &&
          !(sunmiFailed && settings.connectionType == PosThermalConnectionType.sunmi)) {
        try {
          final bytes = await bytesFor(settings);
          printed = await PosPrintOrchestrator.instance.dispatchLocalEscPos(
            bytes: bytes,
            showFeedback: false,
            successTitle: 'In cuối ngày',
            settingsOverride: settings,
          );
        } catch (e) {
          debugPrint('Local EOD ESC/POS failed: $e');
        }
      }

      if (printed) {
        NotificationOverlayManager().showSuccess(
          title: 'In cuối ngày',
          message: tr('Máy in trên máy này · Bill ${settings.paperWidthMm <= 58 ? 'K58' : 'K80'}'),
        );
        return true;
      }
    }
  }

  final invoicePrinters = await PosPrintOrchestrator.instance
      .resolvePrintersForThisDevice(PosCloudDocumentTypes.saleInvoice);
  if (invoicePrinters.isNotEmpty &&
      await dispatch(PosCloudDocumentTypes.saleInvoice, invoicePrinters)) {
    return true;
  }
  return false;
}
