import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart' as excel_lib;
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/excel_column_chooser.dart';
import 'package:zkteco_flutter_client/utils/excel_report_builder.dart';
import 'package:zkteco_flutter_client/utils/excel_table_tools.dart';
import 'package:zkteco_flutter_client/widgets/report_column_picker.dart';

List<int> _build(List<String> headers, List<List<dynamic>> rows, {List<List<dynamic>> notes = const [], bool twoTables = false}) {
  final wb = ExcelReportBuilder.createWorkbook(sheetName: 'Báo cáo');
  final sh = wb['Báo cáo'];
  final layout = ExcelReportBuilder.applyMeta(sh, title: 'Doanh thu', columnCount: headers.length, rowCount: rows.length);
  ExcelReportBuilder.applyHeaderRow(sh, layout.headerRow, headers);
  var r = layout.dataStartRow;
  for (final row in rows) {
    ExcelReportBuilder.writeRow(sh, r++, [
      for (final v in row) v is num ? excel_lib.IntCellValue(v.toInt()) : excel_lib.TextCellValue('$v'),
    ]);
  }
  r++; // dòng trống
  for (final n in notes) {
    ExcelReportBuilder.writeRow(sh, r++, [for (final v in n) excel_lib.TextCellValue('$v')]);
  }
  if (twoTables) ExcelReportBuilder.applyHeaderRow(sh, r + 1, headers);
  return ExcelReportBuilder.encodeReport(wb)!;
}

String _file(List<int> bytes, String name) =>
    utf8.decode(ZipDecoder().decodeBytes(bytes).findFile(name)!.content as List<int>);

void main() {
  test('chèn autoFilter + freeze, bỏ dòng tổng khỏi vùng lọc', () {
    final bytes = _build(
      ['Ngày', 'Doanh thu', 'Số đơn'],
      [
        ['01/12', 1000, 2],
        ['02/12', 3000, 5],
        ['Tổng', 4000, 7],
      ],
    );
    final sheet = _file(bytes, 'xl/worksheets/sheet1.xml');
    // Tiêu đề, cửa hàng? (không), xuất lúc, trống → tiêu đề bảng ở dòng 4 (1-based).
    expect(sheet, contains('<autoFilter ref="A4:C6"/>'));
    expect(sheet, contains('state="frozen"'));
    expect(sheet.indexOf('<autoFilter'), lessThan(sheet.indexOf('<mergeCells')));
    expect(_file(bytes, 'xl/workbook.xml'), contains('_xlnm._FilterDatabase'));
    final out = Platform.environment['EXCEL_FILTER_OUT'];
    if (out != null) File(out).writeAsBytesSync(bytes);
    // Gói excel đọc lại được.
    final back = excel_lib.Excel.decodeBytes(bytes);
    expect(back.tables.keys, contains('Báo cáo'));
  });

  test('ghi chú sau dòng trống không nằm trong vùng lọc; 2 bảng trong sheet thì không gắn', () {
    final rows = [
      ['01/12', 1000, 2],
      ['02/12', 3000, 5],
    ];
    final a = _file(_build(['Ngày', 'Doanh thu', 'Số đơn'], rows, notes: [['Người lập biểu']]), 'xl/worksheets/sheet1.xml');
    expect(a, contains('<autoFilter ref="A4:C6"/>'));
    final b = _file(_build(['Ngày', 'Doanh thu', 'Số đơn'], rows, twoTables: true), 'xl/worksheets/sheet1.xml');
    expect(b, isNot(contains('<autoFilter')));
    expect(b, isNot(contains('state="frozen"')));
  });

  test('khóa cột: tiêu đề trùng được đánh số', () {
    expect(ExcelColumnChooser.keysFor(['SL', 'Tiền', 'SL', ' ', 'SL']), ['SL', 'Tiền', 'SL #2', '(trống)', 'SL #3']);
  });

  test('sắp xếp + ẩn cột theo lựa chọn', () {
    final keys = ExcelColumnChooser.keysFor(['A', 'B', 'C']);
    final layout = ReportColumnLayout(['C', 'A', 'B'], {'B'});
    expect(projectReportColumns(['a', 'b', 'c'], keys, layout.visibleOrder), ['c', 'a']);
  });

  test('lựa chọn đã nhớ: cột mới thêm cuối, cột không còn bị bỏ', () {
    final defs = [for (final k in ['A', 'B', 'D']) ReportColumnDef(k, k)];
    final n = ReportColumnLayout(['B', 'X', 'A'], {'A', 'X'}).normalized(defs);
    expect(n.order, ['B', 'A', 'D']);
    expect(n.visibleOrder, ['B', 'D']);
  });

  test('nhãn tổng ở cột sau (cột đầu là số tiền) vẫn được nhận ra', () {
    expect(isExcelTotalRow([90000, 'TỔNG CỘNG', null]), isTrue);
    expect(isExcelTotalRow(['90000', 'Tổng', '']), isTrue);
    expect(isExcelTotalRow([1000, 'HD1', '01/12']), isFalse);
    final bytes = _build(['Tổng gồm VAT', 'Mã đơn'], [
      [1000, 'HD1'],
      [2000, 'HD2'],
      [3000, 'TỔNG CỘNG'],
    ]);
    expect(_file(bytes, 'xl/worksheets/sheet1.xml'), contains('<autoFilter ref="A4:B6"/>'));
  });
}
