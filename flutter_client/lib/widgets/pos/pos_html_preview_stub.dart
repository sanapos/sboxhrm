import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_html/flutter_html.dart';

import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../utils/pos_print_template_defaults.dart';

import '../../theme/sbox_tokens.dart';
/// flutter_html 3: khối căn giữa (`text-align:center` trên h2/div) ở chế độ
/// shrink-wrap co về bề rộng nội dung → tiêu đề 2 từ như «BẢNG BÁO GIÁ» bị bẻ
/// xuống dòng. Bảng thì luôn giãn hết dòng (qua table extension) và ô hỗ trợ
/// `white-space:nowrap`. Đổi `<h2>` tiêu đề thành bảng 1 ô full-width, căn giữa,
/// nowrap → render 1 dòng, căn giữa như trình duyệt / bản in.
final _h2TitleRe = RegExp(r'<h2\b[^>]*>([\s\S]*?)</h2>', caseSensitive: false);
String _posFixCenteredHeading(String html) => html.replaceAllMapped(
      _h2TitleRe,
      (m) =>
          '<table style="width:100%;border-collapse:collapse;margin:14px 0 10px">'
          '<tr><td style="text-align:center;font-weight:bold;font-size:20px;'
          'white-space:nowrap;border:none;padding:0">${m.group(1) ?? ''}</td></tr></table>',
    );

/// Render HTML mẫu in (kèm bảng — flutter_html 3 tách table ra extension).
Widget buildPosRenderedHtml(
  String html, {
  double bodyFontSize = 13,
  double tableFontSize = 12,
  bool a4Width = false,
  bool shrinkWrap = false,
  HtmlPaddings? bodyPadding,
  double? pageWidth,
}) {
  final child = Html(
    // Tiêu đề h2 → bảng căn giữa 1 dòng (khớp bản in), rồi bọc chữ đứng trước khối.
    data: wrapPosInlineBeforeBlock(_posFixCenteredHeading(html)),
    shrinkWrap: shrinkWrap || !a4Width,
    extensions: const [PosPrintTableExtension(), PosPrintImageExtension()],
    style: {
      'html': Style(backgroundColor: Colors.white),
      'body': Style(
        margin: Margins.zero,
        padding: bodyPadding ?? HtmlPaddings.all(12),
        fontSize: FontSize(bodyFontSize),
        fontFamily: '"Times New Roman", Times, serif',
        color: Colors.black,
        lineHeight: LineHeight.number(1.4),
      ),
      'div': Style(
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
        lineHeight: LineHeight.number(1.35),
      ),
      'h2': Style(
        fontSize: FontSize(18),
        fontWeight: FontWeight.w700,
        textAlign: TextAlign.center,
        alignment: Alignment.center,
        width: Width(100, Unit.percent),
        margin: Margins.symmetric(vertical: 8),
      ),
      'h3': Style(
        fontSize: FontSize(14),
        fontWeight: FontWeight.w700,
        textAlign: TextAlign.left,
        margin: Margins.only(bottom: 2),
      ),
      'b': Style(fontWeight: FontWeight.w700),
      'strong': Style(fontWeight: FontWeight.w700),
      'table': Style(
        width: Width(100, Unit.percent),
        fontSize: FontSize(tableFontSize),
      ),
      'p': Style(
        margin: Margins.symmetric(vertical: 6),
        lineHeight: LineHeight.number(1.45),
        textAlign: TextAlign.justify,
      ),
      'th': Style(
        padding: HtmlPaddings.symmetric(horizontal: 6, vertical: 5),
        fontSize: FontSize(tableFontSize),
        fontWeight: FontWeight.w700,
        textAlign: TextAlign.center,
      ),
      'td': Style(
        padding: HtmlPaddings.symmetric(horizontal: 6, vertical: 5),
        fontSize: FontSize(tableFontSize),
      ),
    },
  );
  if (a4Width) {
    final w = pageWidth ?? kPosA4CssWidth;
    return SizedBox(
      width: w,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [ClipRect(child: child)],
      ),
    );
  }
  return child;
}

/// Khổ A4 CSS @ 96dpi — luôn render đúng 794×1123 rồi thu phóng, không reflow.
const kPosA4CssWidth = 794.0;
const kPosA4CssHeight = kPosA4CssWidth * 297 / 210;

/// Dàn con ở khổ thật, vẽ thu/phóng đều. Chiều khung = khổ thật × tỷ lệ, không cắt chữ.
class PosA4UniformScale extends SingleChildRenderObjectWidget {
  const PosA4UniformScale({super.key, required this.scale, required super.child});

  final double scale;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPosA4UniformScale(scale);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPosA4UniformScale renderObject,
  ) {
    renderObject.scale = scale;
  }
}

class _RenderPosA4UniformScale extends RenderProxyBox {
  _RenderPosA4UniformScale(this._scale);

  double _scale;

  double get scale => _scale;

  set scale(double value) {
    if (value == _scale) return;
    _scale = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(const BoxConstraints(), parentUsesSize: true);
    size = constraints.constrain(Size(
      child.size.width * _scale,
      child.size.height * _scale,
    ));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || _scale == 1) {
      super.paint(context, offset);
      return;
    }
    context.pushTransform(
      needsCompositing,
      offset,
      Matrix4.diagonal3Values(_scale, _scale, 1),
      (context, offset) => child.paint(context, offset),
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (_scale == 1) {
      return super.hitTestChildren(result, position: position);
    }
    return result.addWithPaintTransform(
      transform: Matrix4.diagonal3Values(_scale, _scale, 1),
      position: position,
      hitTest: (result, position) {
        return super.hitTestChildren(result, position: position);
      },
    );
  }
}

/// Tờ A4/A5: một dải giấy liền, vạch cắt trang — không nhân bản widget (phóng to không lẫn).
Widget buildPosA4ScaledSheet({
  Widget? child,
  Widget Function()? buildChild,
  required double zoom,
  EdgeInsets pad = const EdgeInsets.all(8),
  double pageWidth = kPosA4CssWidth,
  double pageHeight = kPosA4CssHeight,
}) {
  assert(child != null || buildChild != null);
  return PosA4PaginatedSheet(
    zoom: zoom,
    pad: pad,
    pageWidth: pageWidth,
    pageHeight: pageHeight,
    buildChild: buildChild ?? () => child!,
  );
}

class PosA4PaginatedSheet extends StatelessWidget {
  const PosA4PaginatedSheet({
    super.key,
    required this.buildChild,
    required this.zoom,
    this.pad = const EdgeInsets.all(8),
    this.pageWidth = kPosA4CssWidth,
    this.pageHeight = kPosA4CssHeight,
  });

  final Widget Function() buildChild;
  final double zoom;
  final EdgeInsets pad;
  final double pageWidth;
  final double pageHeight;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: SboxColors.slate200,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availW =
              math.max(80.0, constraints.maxWidth - pad.horizontal);
          final scale = zoom <= 0
              ? (availW / pageWidth).clamp(0.12, 1.0)
              : zoom.clamp(0.2, 3.0);
          final viewW = pageWidth * scale;
          final paper = SizedBox(
            width: pageWidth,
            child: Material(
              color: Colors.white,
              elevation: 5,
              child: CustomPaint(
                foregroundPainter: _A4PageMarksPainter(pageHeight: pageHeight),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: pageWidth,
                    maxWidth: pageWidth,
                    minHeight: pageHeight,
                  ),
                  child: buildChild(),
                ),
              ),
            ),
          );
          final scaled = PosA4UniformScale(scale: scale, child: paper);
          final body = Padding(
            padding: pad,
            child: Align(alignment: Alignment.topCenter, child: scaled),
          );
          return Scrollbar(
            thumbVisibility: true,
            child: SingleChildScrollView(
              child: viewW > availW + 1
                  ? SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: body,
                    )
                  : body,
            ),
          );
        },
      ),
    );
  }
}

class _A4PageMarksPainter extends CustomPainter {
  _A4PageMarksPainter({required this.pageHeight});

  final double pageHeight;

  @override
  void paint(Canvas canvas, Size size) {
    if (pageHeight <= 0 || size.height <= 0) return;
    final pages = math.max(1, (size.height / pageHeight).ceil());
    final line = Paint()
      ..color = SboxColors.slate400
      ..strokeWidth = 1;
    for (var i = 1; i < pages; i++) {
      final y = i * pageHeight;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
      final tp = TextPainter(
        text: TextSpan(
          text: tr('Trang $i / $pages'),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: SboxColors.slate500,
            backgroundColor: Color(0xE6FFFFFF),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(8, y - tp.height - 4));
    }
    if (pages > 1) {
      final tp = TextPainter(
        text: TextSpan(
          text: tr('Trang $pages / $pages'),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: SboxColors.slate500,
            backgroundColor: Color(0xE6FFFFFF),
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(8, (pages - 1) * pageHeight + 6));
    }
  }

  @override
  bool shouldRepaint(covariant _A4PageMarksPainter old) =>
      old.pageHeight != pageHeight;
}

bool posHtmlLooksLikeA4(String html) {
  final t = html.toLowerCase();
  return t.contains('a4') ||
      t.contains('a5') ||
      t.contains('210mm') ||
      t.contains('148mm') ||
      t.contains('times new roman') ||
      t.contains('báo giá') ||
      t.contains('hợp đồng') ||
      t.contains('nghiệm thu') ||
      t.contains('bàn giao');
}

/// flutter_html 3 không tạo khối ẩn danh: `<div>chữ<br>chữ<div>…</div></div>` thì chữ và
/// div con dính chung một dòng, mất căn giữa (quốc hiệu «Độc lập – Tự do…» + gạch dưới).
/// Bọc phần chữ đứng trước div con vào một `<div>` riêng — trình duyệt / bản in hiển thị y hệt.
String wrapPosInlineBeforeBlock(String html) {
  final re = RegExp(
    r'(<div\b[^>]*>)((?:(?!<div\b|</div>)[\s\S])*?(?!<div\b|</div>)\S(?:(?!<div\b|</div>)[\s\S])*?)(?=<div\b)',
    caseSensitive: false,
  );
  return html.replaceAllMapped(re, (m) {
    final inner = m.group(2)!;
    // Chỉ khoảng trắng / comment → giữ nguyên.
    if (inner.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '').trim().isEmpty) return m.group(0)!;
    return '${m.group(1)}<div>$inner</div>';
  });
}

/// Bỏ vỏ `<html><head>…` khi In thử bọc document — preview chỉ lấy body như tab Xem.
String stripPosHtmlDocumentShell(String html) {
  final t = html.trim();
  if (!t.toLowerCase().contains('<html')) return html;
  final m = RegExp(
    r'<body[^>]*>([\s\S]*)</body>',
    caseSensitive: false,
  ).firstMatch(t);
  return m?.group(1)?.trim() ?? html;
}

HtmlPaddings _pageSetupPadding(PosCommercialPageSetup setup) {
  const mm = 3.78;
  return HtmlPaddings.only(
    top: setup.topMm * mm,
    right: setup.rightMm * mm,
    bottom: setup.bottomMm * mm,
    left: setup.leftMm * mm,
  );
}

/// Luôn dàn trang đúng khổ A4 (794px). [zoom] chỉ thu cả tờ, không xếp lại chữ.
Widget buildPosA4ZoomedPage(String html, {double zoom = 1}) {
  final setup = PosCommercialPageSetup.parse(html);
  final scale = zoom <= 0 ? 1.0 : zoom.clamp(0.2, 3.0);
  final page = buildPosRenderedHtml(
    stripPosHtmlDocumentShell(html),
    bodyFontSize: 13,
    tableFontSize: 12,
    a4Width: true,
    shrinkWrap: true,
    pageWidth: setup.cssWidth,
    bodyPadding: _pageSetupPadding(setup),
  );
  return PosA4UniformScale(
    scale: scale,
    child: SizedBox(width: setup.cssWidth, child: page),
  );
}

Widget buildPosA4PaperPreview(String html, {double zoom = 0}) {
  final setup = PosCommercialPageSetup.parse(html);
  return buildPosA4ScaledSheet(
    zoom: zoom,
    pageWidth: setup.cssWidth,
    pageHeight: setup.cssHeight,
    buildChild: () => buildPosRenderedHtml(
      stripPosHtmlDocumentShell(html),
      bodyFontSize: 13,
      tableFontSize: 12,
      a4Width: true,
      shrinkWrap: true,
      pageWidth: setup.cssWidth,
      bodyPadding: _pageSetupPadding(setup),
    ),
  );
}

/// Xem trước A4 có nút thu phóng (cả trang / 50–200%).
class PosA4ZoomablePreview extends StatefulWidget {
  const PosA4ZoomablePreview({super.key, required this.html});

  final String html;

  @override
  State<PosA4ZoomablePreview> createState() => _PosA4ZoomablePreviewState();
}

class _PosA4ZoomablePreviewState extends State<PosA4ZoomablePreview> {
  double _zoom = 0;
  static const _steps = <double>[0.4, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

  @override
  Widget build(BuildContext context) {
    final label = _zoom <= 0 ? tr('Cả trang') : '${(_zoom * 100).round()}%';
    return Column(
      children: [
        Material(
          color: Colors.white,
          child: Row(
            children: [
              IconButton(
                tooltip: tr('Thu nhỏ'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.remove, size: 20),
                onPressed: () => setState(() {
                  if (_zoom <= 0) return;
                  _zoom = _steps.lastWhere((z) => z < _zoom - 0.001,
                      orElse: () => 0);
                }),
              ),
              Text(label,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13)),
              IconButton(
                tooltip: tr('Phóng to'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.add, size: 20),
                onPressed: () => setState(() {
                  if (_zoom <= 0) {
                    _zoom = 0.75;
                    return;
                  }
                  final i = _steps.indexWhere((z) => z > _zoom + 0.001);
                  if (i >= 0) _zoom = _steps[i];
                }),
              ),
              // Ẩn lối tắt trùng mức đang xem (trước: «− Cả trang +» rồi lại nút «Cả trang» ngay cạnh).
              if (_zoom > 0)
                TextButton(
                  onPressed: () => setState(() => _zoom = 0),
                  child: Text(tr('Cả trang')),
                ),
              if (_zoom != 1)
                TextButton(
                  onPressed: () => setState(() => _zoom = 1),
                  child: Text(tr('100%')),
                ),
            ],
          ),
        ),
        Expanded(child: buildPosA4PaperPreview(widget.html, zoom: _zoom)),
      ],
    );
  }
}

/// Xem trước HTML mẫu in trên mobile/desktop (không cần web).
Widget buildPosHtmlPreview(String htmlDocument, {bool? a4Paper}) {
  if (htmlDocument.trim().isEmpty) {
    return Center(child: Text(tr('Chưa có nội dung')));
  }
  final a4 = a4Paper ?? posHtmlLooksLikeA4(htmlDocument);
  if (a4) {
    return PosA4ZoomablePreview(html: stripPosHtmlDocumentShell(htmlDocument));
  }
  return LayoutBuilder(
    builder: (context, constraints) {
      final paperW = constraints.maxWidth.clamp(280.0, 420.0);
      return SingleChildScrollView(
        padding: const EdgeInsets.all(12),
        child: Align(
          alignment: Alignment.topCenter,
          child: Container(
            width: paperW,
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: SboxColors.slate300),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x14000000),
                  blurRadius: 8,
                  offset: Offset(0, 2),
                ),
              ],
            ),
            child: buildPosRenderedHtml(
              htmlDocument,
              bodyFontSize: 11,
              tableFontSize: 10,
            ),
          ),
        ),
      );
    },
  );
}

Future<void> printPosHtmlDocument(String htmlDocument) async {}

/// Bảng in A4: Flutter [Table] + độ rộng cố định — không dùng LayoutGrid
/// (flutter_html_table bung chiều cao, chữ biến mất trên điện thoại).
class PosPrintImageExtension extends HtmlExtension {
  const PosPrintImageExtension();

  @override
  Set<String> get supportedTags => {'img'};

  @override
  InlineSpan build(ExtensionContext context) {
    final src = context.attributes['src'] ?? '';
    final w = double.tryParse(context.attributes['width'] ?? '') ?? 112;
    final h = double.tryParse(context.attributes['height'] ?? '') ?? w;
    final bytes = _dataImageBytes(src);
    final Widget child;
    if (bytes != null) {
      child = Image.memory(
        bytes,
        width: w,
        height: h,
        fit: BoxFit.contain,
        gaplessPlayback: true,
      );
    } else if (src.startsWith('http://') || src.startsWith('https://')) {
      child = Image.network(src, width: w, height: h, fit: BoxFit.contain);
    } else {
      child = const SizedBox.shrink();
    }
    return WidgetSpan(
      alignment: PlaceholderAlignment.top,
      child: child,
    );
  }

  static Uint8List? _dataImageBytes(String src) {
    final comma = src.indexOf(',');
    if (!src.startsWith('data:') || comma < 0) return null;
    try {
      return base64Decode(src.substring(comma + 1).replaceAll(RegExp(r'\s'), ''));
    } catch (_) {
      return null;
    }
  }
}

class PosPrintTableExtension extends HtmlExtension {
  const PosPrintTableExtension();

  @override
  Set<String> get supportedTags => {'table'};

  @override
  InlineSpan build(ExtensionContext context) {
    if (context.elementName != 'table' || context.element == null) {
      return const WidgetSpan(child: SizedBox.shrink());
    }
    return WidgetSpan(
      alignment: PlaceholderAlignment.top,
      child: _PosHtmlTableView(table: context.element!),
    );
  }
}

class _PosHtmlTableView extends StatelessWidget {
  const _PosHtmlTableView({required this.table});

  final dynamic table;

  static final _widthRe = RegExp(r'width\s*:\s*([\d.]+)\s*(%|px)?');
  static final _fontSizeRe = RegExp(r'font-size\s*:\s*([\d.]+)\s*px');

  /// Chỉ hàng/cột trực tiếp — querySelectorAll gom cả table lồng (quốc hiệu nhân đôi).
  List<dynamic> _directCols(dynamic t) {
    final cols = <dynamic>[];
    for (final child in t.children) {
      final n = '${child.localName}';
      if (n == 'col') cols.add(child);
      if (n == 'colgroup') {
        for (final g in child.children) {
          if ('${g.localName}' == 'col') cols.add(g);
        }
      }
    }
    return cols;
  }

  List<dynamic> _directRows(dynamic t) {
    final rows = <dynamic>[];
    void takeTrs(dynamic parent) {
      for (final c in parent.children) {
        if ('${c.localName}' == 'tr') rows.add(c);
      }
    }

    for (final child in t.children) {
      final n = '${child.localName}';
      if (n == 'tr') {
        rows.add(child);
      } else if (n == 'thead' || n == 'tbody' || n == 'tfoot') {
        takeTrs(child);
      }
    }
    return rows;
  }

  /// % giữ tỷ lệ. px (logo 88px) không được thành flex 88 cạnh cột không khai báo (flex 1).
  Map<int, TableColumnWidth> _columnFlexWidths() {
    final cols = _directCols(table);
    final cells = <dynamic>[];
    if (cols.isNotEmpty) {
      cells.addAll(cols);
    } else {
      final rows = _directRows(table);
      if (rows.isNotEmpty) {
        for (final cell in rows.first.children) {
          final n = '${cell.localName}';
          if (n == 'td' || n == 'th') cells.add(cell);
        }
      }
    }
    final px = List<double?>.filled(cells.length, null);
    final pct = List<double?>.filled(cells.length, null);
    for (var i = 0; i < cells.length; i++) {
      final style = '${cells[i].attributes['style'] ?? ''}';
      final m = _widthRe.firstMatch(style);
      final attr = cells[i].attributes['width']?.toString();
      final unit = m?.group(2);
      final n = double.tryParse(m?.group(1) ?? attr ?? '');
      if (n == null || n <= 0) continue;
      if (unit == '%') {
        pct[i] = n;
      } else {
        px[i] = n;
      }
    }
    final widths = <int, TableColumnWidth>{};
    final hasPct = pct.any((v) => v != null);
    final hasPx = px.any((v) => v != null);
    if (!hasPct && !hasPx) return widths;
    if (hasPct && !hasPx) {
      final sum = pct.fold<double>(0, (a, v) => a + (v ?? 0));
      final open = pct.where((v) => v == null).length;
      final share = open == 0 ? 0.0 : math.max(1.0, 100 - sum) / open;
      for (var i = 0; i < pct.length; i++) {
        widths[i] = FlexColumnWidth(pct[i] ?? share);
      }
      return widths;
    }
    final pxSum = px.fold<double>(0, (a, v) => a + (v ?? 0));
    final open = px.where((v) => v == null).length;
    final share = open == 0
        ? 0.0
        : math.max(40.0, kPosA4CssWidth - pxSum) / open;
    for (var i = 0; i < px.length; i++) {
      final asPct = pct[i];
      if (asPct != null) {
        widths[i] = FlexColumnWidth(asPct / 100 * kPosA4CssWidth);
      } else {
        widths[i] = FlexColumnWidth(px[i] ?? share);
      }
    }
    return widths;
  }

  @override
  Widget build(BuildContext context) {
    final widths = _columnFlexWidths();

    final allRows = _directRows(table);
    if (allRows.isEmpty) return const SizedBox.shrink();

    final bordered = table.outerHtml.contains('border:1px') ||
        table.outerHtml.contains('border: 1px');
    final headerBg = SboxColors.slate100;
    final bodyRows = <dynamic>[];
    final footRows = <dynamic>[];
    for (final row in allRows) {
      if (row.parent?.localName == 'tfoot') {
        footRows.add(row);
      } else {
        bodyRows.add(row);
      }
    }

    final colCount = math.max<int>(
      widths.length,
      bodyRows.fold<int>(
          0, (m, r) => math.max(m, _expandedCells(r, bordered: bordered).length)),
    );

    final children = <TableRow>[
      for (final row in bodyRows)
        TableRow(
          decoration: BoxDecoration(
            color: row.children.any((c) => c.localName == 'th') ||
                    (row.attributes['style'] ?? '').contains('background')
                ? headerBg
                : null,
          ),
          children: _padRow(_expandedCells(row, bordered: bordered), colCount),
        ),
    ];

    Widget result = Table(
      columnWidths: widths.isEmpty ? null : widths,
      defaultColumnWidth: const FlexColumnWidth(),
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: bordered
          ? TableBorder.all(color: const Color(0xFF111111), width: 0.7)
          : const TableBorder(),
      children: children,
    );
    if (footRows.isNotEmpty) {
      result = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          result,
          for (final row in footRows) _footerRow(row, bordered),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final w = (!c.maxWidth.isFinite || c.maxWidth < 40)
            ? kPosA4CssWidth
            : math.min(c.maxWidth, kPosA4CssWidth);
        return SizedBox(width: w, child: result);
      },
    );
  }

  List<Widget> _expandedCells(dynamic row, {required bool bordered}) {
    final out = <Widget>[];
    for (final cell in row.children) {
      if (cell.localName != 'td' && cell.localName != 'th') continue;
      final span = int.tryParse(cell.attributes['colspan'] ?? '1') ?? 1;
      final c = _cell(cell, isHead: cell.localName == 'th', bordered: bordered);
      // Ô ghi vertical-align:top (khung ký: tên một bên có thêm «Người lập») — giữ như bản in, không căn giữa dọc.
      final top = '${cell.attributes['valign'] ?? ''}'.toLowerCase() == 'top' ||
          '${cell.attributes['style'] ?? ''}'.replaceAll(' ', '').contains('vertical-align:top');
      out.add(top ? TableCell(verticalAlignment: TableCellVerticalAlignment.top, child: c) : c);
      for (var i = 1; i < span; i++) {
        out.add(const SizedBox.shrink());
      }
    }
    return out;
  }

  List<Widget> _padRow(List<Widget> cells, int colCount) {
    if (cells.length >= colCount) return cells;
    return [...cells, for (var i = cells.length; i < colCount; i++) const SizedBox.shrink()];
  }

  Widget _footerRow(dynamic row, bool bordered) {
    final cells = row.children
        .where((c) => c.localName == 'td' || c.localName == 'th')
        .toList();
    if (cells.isEmpty) return const SizedBox.shrink();
    final left = cells.first;
    final right = cells.length > 1 ? cells.last : null;
    final box = BoxDecoration(
      color: (row.attributes['style'] ?? '').contains('background')
          ? SboxColors.slate50
          : null,
      border: bordered
          ? const Border(
              left: BorderSide(color: Color(0xFF111111), width: 0.7),
              right: BorderSide(color: Color(0xFF111111), width: 0.7),
              bottom: BorderSide(color: Color(0xFF111111), width: 0.7),
            )
          : null,
    );
    return Container(
      decoration: box,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: _cell(left, isHead: true, bordered: bordered),
          ),
          Expanded(
            flex: 2,
            child: right == null
                ? const SizedBox.shrink()
                : _cell(right, isHead: true, bordered: bordered),
          ),
        ],
      ),
    );
  }

  String _cellText(dynamic cell) {
    var html = '${cell.innerHtml}';
    html = html.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');
    html = html.replaceAll(RegExp(r'</div>', caseSensitive: false), '\n');
    html = html.replaceAll(RegExp(r'<[^>]+>'), '');
    html = html
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
    return html
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r' *\n *'), '\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

  double _fontSizeOf(String style, {required bool bordered}) {
    final m = _fontSizeRe.firstMatch(style);
    final n = m == null ? null : double.tryParse(m.group(1)!);
    return n ?? (bordered ? 12.0 : 13.0);
  }

  static final _heightRe = RegExp(r'(?:^|;)\s*height\s*:\s*([\d.]+)\s*px');

  /// Ô khai báo chiều cao (ô ký 116px của mẫu A4) — Table của Flutter co hàng theo nội dung,
  /// ô chỉ có «&nbsp;» thì mất chỗ ký, tên người ký dính sát tiêu đề.
  Widget _cell(dynamic cell, {required bool isHead, required bool bordered}) {
    final style = '${cell.attributes['style'] ?? ''}';
    final h = double.tryParse(
        _heightRe.firstMatch(style)?.group(1) ?? '${cell.attributes['height'] ?? ''}');
    final child = _cellContent(cell, isHead: isHead, bordered: bordered);
    return h == null || h <= 0 ? child : ConstrainedBox(constraints: BoxConstraints(minHeight: h), child: child);
  }

  Widget _cellContent(dynamic cell, {required bool isHead, required bool bordered}) {
    final style = cell.attributes['style'] ?? '';
    final inner = '${cell.innerHtml}';
    final align = style.contains('text-align:right')
        ? TextAlign.right
        : style.contains('text-align:center')
            ? TextAlign.center
            : style.contains('text-align:left')
                ? TextAlign.left
                : (cell.localName == 'th' ? TextAlign.center : TextAlign.left);
    final bold = isHead ||
        cell.localName == 'th' ||
        inner.contains('<b>') ||
        inner.contains('<h2') ||
        inner.contains('<h3') ||
        style.contains('font-weight:bold') ||
        style.contains('font-weight:700') ||
        style.contains('font-weight:800');
    final fs = _fontSizeOf(style, bordered: bordered);
    final rich = inner.contains('<h2') ||
        inner.contains('<h3') ||
        inner.contains('<div') ||
        inner.contains('<table') ||
        inner.contains('<img') ||
        inner.contains('<br');
    if (rich) {
      // Html shrinkWrap co về dòng dài nhất rồi nằm sát trái ô (tiêu đề ký «XÁC NHẬN…» lệch trái) → đặt theo
      // text-align của ô.
      final box = align == TextAlign.right
          ? Alignment.topRight
          : align == TextAlign.center
              ? Alignment.topCenter
              : Alignment.topLeft;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: Align(
          alignment: box,
          child: ClipRect(
            child: Html(
            data: inner,
            shrinkWrap: true,
            extensions: const [PosPrintTableExtension(), PosPrintImageExtension()],
            style: {
              'body': Style(
                margin: Margins.zero,
                padding: HtmlPaddings.zero,
                fontSize: FontSize(fs),
                fontFamily: '"Times New Roman", Times, serif',
                color: Colors.black,
                textAlign: align,
                // Tiêu đề cột có dòng phụ («Đơn giá» + «(đã gồm VAT)») đi nhánh này — giữ đậm như cột khác.
                fontWeight: isHead || cell.localName == 'th' ? FontWeight.w700 : null,
                lineHeight: LineHeight.number(1.35),
              ),
              'h2': Style(
                fontSize: FontSize(18),
                fontWeight: FontWeight.w700,
                textAlign: TextAlign.center,
                margin: Margins.symmetric(vertical: 4),
              ),
              'h3': Style(
                fontSize: FontSize(14),
                fontWeight: FontWeight.w700,
                textAlign: TextAlign.left,
                margin: Margins.only(bottom: 2),
              ),
              'div': Style(
                margin: Margins.zero,
                padding: HtmlPaddings.zero,
                fontSize: FontSize(13),
              ),
              'b': Style(fontWeight: FontWeight.w700),
              'strong': Style(fontWeight: FontWeight.w700),
              'i': Style(fontStyle: FontStyle.italic),
              'p': Style(margin: Margins.zero),
            },
          ),
          ),
        ),
      );
    }
    final text = _cellText(cell);
    final nowrap = style.contains('white-space:nowrap') ||
        style.contains('white-space: nowrap');
    final alignDir = align == TextAlign.right
        ? Alignment.centerRight
        : align == TextAlign.center
            ? Alignment.center
            : Alignment.centerLeft;
    final textW = Text(
      text,
      textAlign: align,
      softWrap: !nowrap,
      maxLines: nowrap ? 1 : null,
      overflow: nowrap ? TextOverflow.clip : TextOverflow.visible,
      style: TextStyle(
        fontSize: fs,
        fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
        height: 1.3,
        color: Colors.black,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
      child: nowrap
          ? Align(
              alignment: alignDir,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: alignDir,
                child: textW,
              ),
            )
          : textW,
    );
  }
}
