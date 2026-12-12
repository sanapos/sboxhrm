import 'dart:convert';

import 'package:archive/archive.dart';

/// Bổ sung cho file xlsx do gói `excel` tạo (gói này không ghi được autoFilter / freeze pane):
/// - Bộ lọc tự động (nút ▼ lọc / sắp xếp) trên dòng tiêu đề bảng.
/// - Cố định dòng tiêu đề khi cuộn.
///
/// [headerRow0] và [lastDataRow0] là chỉ số dòng 0-based (như [ExcelReportBuilder.applyMeta]).
/// Dòng tổng cuối bảng nên để ngoài vùng lọc ([lastDataRow0] = dòng dữ liệu cuối, không tính dòng tổng),
/// nếu không Excel sẽ sắp xếp dòng tổng lẫn vào dữ liệu.
/// Chỉ xử lý sheet đầu tiên. Lỗi gì cũng trả lại nguyên bytes ban đầu.
List<int> addExcelTableFilter(
  List<int> xlsxBytes, {
  required int headerRow0,
  required int lastDataRow0,
  required int columnCount,
}) =>
    injectExcelTableFilter(
      xlsxBytes,
      (_) => (headerRow0: headerRow0, lastDataRow0: lastDataRow0, columnCount: columnCount),
    );

/// Vùng bảng của một sheet: dòng tiêu đề, dòng dữ liệu cuối (0-based), số cột.
typedef ExcelTableRange = ({int headerRow0, int lastDataRow0, int columnCount});

/// Như [addExcelTableFilter] nhưng hỏi vùng bảng theo tên sheet đầu tiên; [resolve] trả null = bỏ qua.
List<int> injectExcelTableFilter(List<int> xlsxBytes, ExcelTableRange? Function(String sheetName) resolve) {
  try {
    final archive = ZipDecoder().decodeBytes(xlsxBytes);
    final wbFile = archive.findFile('xl/workbook.xml');
    if (wbFile == null) return xlsxBytes;
    final wbXml = utf8.decode(wbFile.content as List<int>);
    final sheetTag = RegExp(r'<sheet\b[^>]*>').firstMatch(wbXml)?.group(0);
    if (sheetTag == null) return xlsxBytes;
    final sheetName = _xmlUnescape(RegExp(r'\bname="([^"]*)"').firstMatch(sheetTag)?.group(1) ?? '');
    final rid = RegExp(r'\br:id="([^"]*)"').firstMatch(sheetTag)?.group(1);
    final sheetPath = _sheetPath(archive, rid) ?? 'xl/worksheets/sheet1.xml';
    final sheetFile = archive.findFile(sheetPath);
    if (sheetFile == null || sheetName.isEmpty) return xlsxBytes;
    final range = resolve(sheetName);
    if (range == null) return xlsxBytes;
    final headerRow0 = range.headerRow0;
    final lastDataRow0 = range.lastDataRow0;
    final columnCount = range.columnCount;
    if (columnCount < 1 || lastDataRow0 <= headerRow0) return xlsxBytes;
    final sheetXml = utf8.decode(sheetFile.content as List<int>);
    if (sheetXml.contains('<autoFilter')) return xlsxBytes;

    final first = headerRow0 + 1;
    final last = lastDataRow0 + 1;
    final lastCol = excelColumnLetters(columnCount);
    final ref = 'A$first:$lastCol$last';

    final newSheet = _injectSheet(sheetXml, ref: ref, headerRow1: first);
    if (newSheet == null) return xlsxBytes;
    final quoted = "'${sheetName.replaceAll("'", "''")}'";
    final definedName =
        '<definedName name="_xlnm._FilterDatabase" localSheetId="0" hidden="1">'
        '${_xmlEscape('$quoted!\$A\$$first:\$$lastCol\$$last')}</definedName>';
    String newWb;
    if (wbXml.contains('<definedNames>')) {
      newWb = wbXml.replaceFirst('<definedNames>', '<definedNames>$definedName');
    } else if (wbXml.contains('<definedNames/>')) {
      newWb = wbXml.replaceFirst('<definedNames/>', '<definedNames>$definedName</definedNames>');
    } else if (wbXml.contains('</sheets>')) {
      newWb = wbXml.replaceFirst('</sheets>', '</sheets><definedNames>$definedName</definedNames>');
    } else {
      return xlsxBytes;
    }

    final out = Archive();
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final name = f.name.replaceAll('\\', '/');
      if (name == sheetPath) {
        final data = utf8.encode(newSheet);
        out.addFile(ArchiveFile(f.name, data.length, data));
      } else if (name == 'xl/workbook.xml') {
        final data = utf8.encode(newWb);
        out.addFile(ArchiveFile(f.name, data.length, data));
      } else {
        out.addFile(ArchiveFile(f.name, f.size, f.content));
      }
    }
    return ZipEncoder().encode(out) ?? xlsxBytes;
  } catch (_) {
    return xlsxBytes;
  }
}

String excelColumnLetters(int oneBased) {
  var n = oneBased;
  final codes = <int>[];
  while (n > 0) {
    n--;
    codes.add(65 + (n % 26));
    n ~/= 26;
  }
  return String.fromCharCodes(codes.reversed);
}

String? _sheetPath(Archive archive, String? rid) {
  if (rid == null) return null;
  final rels = archive.findFile('xl/_rels/workbook.xml.rels');
  if (rels == null) return null;
  final xml = utf8.decode(rels.content as List<int>);
  for (final m in RegExp(r'<Relationship\b[^>]*>').allMatches(xml)) {
    final tag = m.group(0)!;
    if (RegExp(r'\bId="([^"]*)"').firstMatch(tag)?.group(1) != rid) continue;
    var target = RegExp(r'\bTarget="([^"]*)"').firstMatch(tag)?.group(1);
    if (target == null) return null;
    if (target.startsWith('/')) return target.substring(1);
    return 'xl/$target';
  }
  return null;
}

String? _injectSheet(String xml, {required String ref, required int headerRow1}) {
  var out = xml;
  // autoFilter đứng sau sheetData (và sheetProtection...), trước mergeCells theo thứ tự lược đồ.
  final filter = '<autoFilter ref="$ref"/>';
  final insertBefore = [
    '<mergeCells',
    '<phoneticPr',
    '<conditionalFormatting',
    '<dataValidations',
    '<hyperlinks',
    '<printOptions',
    '<pageMargins',
    '<pageSetup',
  ];
  var placed = false;
  for (final tag in insertBefore) {
    final at = out.indexOf(tag, out.indexOf('</sheetData>').clamp(0, out.length));
    if (at >= 0) {
      out = out.replaceRange(at, at, filter);
      placed = true;
      break;
    }
  }
  if (!placed) {
    if (out.contains('</sheetData>')) {
      out = out.replaceFirst('</sheetData>', '</sheetData>$filter');
    } else if (out.contains('<sheetData/>')) {
      out = out.replaceFirst('<sheetData/>', '<sheetData/>$filter');
    } else {
      return null;
    }
  }

  // Cố định dòng tiêu đề (chỉ khi chưa có pane).
  if (!out.contains('<pane')) {
    final pane =
        '<pane ySplit="$headerRow1" topLeftCell="A${headerRow1 + 1}" activePane="bottomLeft" state="frozen"/>';
    final selfClosed = RegExp(r'<sheetView\b([^>]*?)/>');
    final open = RegExp(r'<sheetView\b([^>]*?)>');
    if (selfClosed.hasMatch(out)) {
      out = out.replaceFirstMapped(selfClosed, (m) => '<sheetView${m[1]}>$pane</sheetView>');
    } else if (open.hasMatch(out)) {
      out = out.replaceFirstMapped(open, (m) => '<sheetView${m[1]}>$pane');
    } else {
      final at = out.indexOf('<sheetFormatPr');
      final at2 = at >= 0 ? at : out.indexOf('<cols');
      final at3 = at2 >= 0 ? at2 : out.indexOf('<sheetData');
      if (at3 >= 0) {
        out = out.replaceRange(
          at3,
          at3,
          '<sheetViews><sheetView workbookViewId="0">$pane</sheetView></sheetViews>',
        );
      }
    }
  }
  return out;
}

String _xmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _xmlUnescape(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// Dòng cuối có phải dòng «Tổng / Cộng» không (để để ngoài vùng lọc / sắp xếp).
/// Xét mọi ô chữ (không phải số): nhãn tổng có thể nằm ở cột khác cột A khi người dùng tự sắp cột.
bool isExcelTotalRow(List<dynamic> row) {
  for (final v in row) {
    if (v == null || v is num) continue;
    final s = v.toString().trim();
    if (s.isEmpty || num.tryParse(s.replaceAll(',', '')) != null) continue;
    final lower = s.toLowerCase();
    if (lower.startsWith('tổng') || lower.startsWith('cộng') || lower == 'total') return true;
  }
  return false;
}
