import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'pos_einvoice_qr.dart';
import 'pos_vietqr_helper.dart';

import 'vietnamese_font.dart';
import '../l10n/app_tr.dart';
import '../models/pos_print_template_v2.dart';

/// Bề rộng các cột của bảng món (xem [PosThermalBitmapEncoder._saleColWidths]).
typedef _SaleCols = ({
  double noW,
  double noGap,
  double nameW,
  double qtyW,
  double priceW,
  double totalW,
  double gap,
  bool stacked,
});

/// Cách trình bày một dòng thuộc bảng món: cột số thứ tự, đệm trên / dưới, kẻ bảng.
class PosReceiptItemCell {
  const PosReceiptItemCell({
    this.no,
    this.noChars = 0,
    this.sub = false,
    this.grid = false,
    this.top = false,
    this.bottom = false,
    this.padTop = 0,
    this.padBottom = 0,
  });

  /// Ô cho một dòng của món thứ [index] (0 = tiêu đề cột) trong bảng [count] món: [first] là dòng tên món,
  /// các dòng sau là giảm giá / topping / ghi chú của món đó; [last] là dòng cuối của món.
  factory PosReceiptItemCell.of({
    required int index,
    required int count,
    required bool first,
    required bool last,
    bool numbers = true,
    bool grid = false,
    bool top = false,
    bool bottom = false,
    double gap = 0,
  }) {
    // Kẻ khung: chữ không được dính nét kẻ dù đặt khoảng cách bằng 0.
    final pad = grid && gap < 6 ? 3.0 : gap / 2;
    return PosReceiptItemCell(
      no: !first || !numbers
          ? null
          : index > 0
              ? (grid ? '$index' : '$index.')
              : (grid ? '#' : ''),
      noChars: numbers ? '$count'.length + 2 : 0,
      sub: !first,
      grid: grid,
      top: first && top,
      bottom: last && bottom && grid,
      padTop: first ? pad : 0,
      padBottom: last ? pad : 0,
    );
  }

  /// Khoảng cách chuẩn giữa hai món trên hóa đơn (điểm in).
  static double standardGap({required bool k58}) => k58 ? 10 : 12;

  /// Chữ đứng trước tên món ở chế độ chữ: «1. », « 1. » khi có từ 10 món; dòng phụ và tiêu đề là khoảng trắng.
  String get leadText {
    if (noChars <= 0) return '';
    final n = int.tryParse((no ?? '').replaceAll('.', ''));
    return '${(n == null ? '' : '$n.').padLeft(noChars - 1)} ';
  }

  /// Số thứ tự món («1»); chuỗi rỗng = chừa cột số nhưng không in (tiêu đề cột). Null = dòng không có cột số.
  final String? no;
  /// Bề rộng cột số tính bằng ký tự, cho máy in chế độ chữ. 0 = bảng không đánh số.
  final int noChars;
  /// Dòng phụ của món (giảm giá, topping, ghi chú): nằm dưới tên món.
  final bool sub;
  /// Kẻ khung đủ cột. False = chỉ kẻ ngang mảnh khi [top].
  final bool grid;
  /// Kẻ ngang trên dòng (chỗ bắt đầu một món) / kẻ đáy bảng.
  final bool top;
  final bool bottom;
  /// Khoảng đệm giữa chữ và đường kẻ (điểm in).
  final double padTop;
  final double padBottom;
}

/// Một dòng trên hóa đơn cần render ảnh.
class PosReceiptImageLine {
  const PosReceiptImageLine({
    required this.text,
    this.rightText,
    this.colQty,
    this.colPrice,
    this.colTotal,
    this.rightSlotFrac,
    this.bold = false,
    this.center = false,
    this.right = false,
    this.fontSize = 22,
    this.isDivider = false,
    this.spaceBefore = 0,
    this.spaceAfter = 0,
    this.indentLeft = 0,
    this.indentRight = 0,
    this.imageBytes,
    this.imageWidthFrac = 0.6,
    this.imageWidthDots,
    this.minHeight = 0,
    this.sourceBlockIndex,
    this.cell,
  });

  final String text;
  /// Nếu có: vẽ trái–phải full khổ (dòng tổng).
  final String? rightText;
  /// Cột hàng hóa — căn pixel cố định, không ghép một chuỗi.
  final String? colQty;
  final String? colPrice;
  final String? colTotal;
  /// Tỉ lệ cột phải (cặp nhãn/tiền hoặc tên/SL bếp). Mặc định 0.38.
  final double? rightSlotFrac;
  final bool bold;
  final bool center;
  final bool right;
  final double fontSize;
  /// Vẽ đường kẻ ngang đặc bằng chiều rộng giấy (không dùng ===== / -----).
  final bool isDivider;
  /// Khoảng trống trên / dưới và thụt lề trái / phải — đơn vị điểm in (dot).
  final double spaceBefore;
  final double spaceAfter;
  final double indentLeft;
  final double indentRight;
  /// Ảnh (PNG) vẽ thay cho chữ — logo / ảnh trong mẫu.
  final Uint8List? imageBytes;
  /// Chiều rộng ảnh theo phần khổ nội dung (0.1–1).
  final double imageWidthFrac;
  /// Chiều rộng ảnh tính bằng điểm in (mã vạch / QR — giữ đúng ô điểm, không co giãn).
  /// Khác null thì bỏ qua [imageWidthFrac].
  final double? imageWidthDots;
  /// Chiều cao tối thiểu (dot) — khoảng trống của khối «Cách dòng».
  final double minHeight;
  /// Khối mẫu tạo ra dòng này (xem trước bấm chọn khối).
  final int? sourceBlockIndex;
  /// Dòng của bảng món có đánh số / kẻ bảng / giãn dòng. Null = dòng thường.
  final PosReceiptItemCell? cell;

  bool get hasSaleColumns =>
      colQty != null || colPrice != null || colTotal != null || cell?.no != null;

  PosReceiptImageLine withCell(PosReceiptItemCell? cell) => PosReceiptImageLine(
        text: text,
        rightText: rightText,
        colQty: colQty,
        colPrice: colPrice,
        colTotal: colTotal,
        rightSlotFrac: rightSlotFrac,
        bold: bold,
        center: center,
        right: right,
        fontSize: fontSize,
        isDivider: isDivider,
        spaceBefore: spaceBefore,
        spaceAfter: spaceAfter,
        indentLeft: indentLeft,
        indentRight: indentRight,
        imageBytes: imageBytes,
        imageWidthFrac: imageWidthFrac,
        imageWidthDots: imageWidthDots,
        minHeight: minHeight,
        sourceBlockIndex: sourceBlockIndex,
        cell: cell,
      );
}

/// Chuyển chữ tiếng Việt thành lệnh ESC/POS raster (GS v 0).
class PosThermalBitmapEncoder {
  static bool _fontsLoaded = false;

  static int paperDots(int paperWidthMm) => paperWidthMm <= 58 ? 384 : 576;

  static Future<void> ensureFont() async {
    if (_fontsLoaded) return;
    // Font đã khai báo trong pubspec — KHÔNG gọi FontLoader cùng family
    // (load trùng làm vỡ glyph / fallback Arial → “lỗi font” trên bill ảnh).
    try {
      await preloadVietnameseFonts();
    } catch (e) {
      debugPrint('ensureFont preload: $e');
    }
    _fontsLoaded = true;
  }

  /// Style chỉ dùng BeVietnamPro — không fallback Arial/sans (thiếu tiếng Việt).
  static TextStyle _thermalStyle({
    required double fontSize,
    required bool bold,
  }) {
    return const TextStyle().copyWith(
      fontFamily: kVietnameseFontFamily,
      fontFamilyFallback: const ['Be Vietnam Pro'],
      fontSize: fontSize,
      fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
      color: const Color(0xFF000000),
      height: 1.28,
      letterSpacing: 0.15,
    );
  }

  /// PNG đúng khổ giấy — Sunmi T1 printImage (không dùng printRow).
  static Future<Uint8List?> receiptToPng(
    List<PosReceiptImageLine> lines, {
    required int paperDots,
    double lineGap = 3,
    PosPrintFrameStyle frameStyle = PosPrintFrameStyle.none,
    double frameInsetMm = 2.5,
    double frameMarginMm = 1.5,
    int trailingFeedLines = 0,
    int keepPx = 0,
    double? sidePaddingMm,
    List<PosReceiptImageLine>? columnsFrom,
  }) async {
    final image = await _renderReceiptImage(
      lines,
      paperDots: paperDots,
      lineGap: lineGap,
      frameStyle: frameStyle,
      frameInsetMm: frameInsetMm,
      frameMarginMm: frameMarginMm,
      trailingFeedLines: trailingFeedLines,
      sidePaddingMm: sidePaddingMm,
      columnsFrom: columnsFrom,
    );
    if (image == null) return null;
    final trimmed = await _trimTrailingWhite(image, keepPx: keepPx);
    if (!identical(trimmed, image)) image.dispose();
    final bd = await trimmed.toByteData(format: ui.ImageByteFormat.png);
    trimmed.dispose();
    return bd?.buffer.asUint8List();
  }

  /// Xem trước đúng bản in: PNG khổ [paperDots] + vị trí (top, height — đơn vị điểm in) của từng dòng.
  static Future<({Uint8List png, int width, int height, List<({int line, double top, double height})> rows})?>
      receiptPreview(
    List<PosReceiptImageLine> lines, {
    required int paperDots,
    double lineGap = 3,
    PosPrintFrameStyle frameStyle = PosPrintFrameStyle.none,
    double frameInsetMm = 2.5,
    double frameMarginMm = 1.5,
    double? sidePaddingMm,
    bool monochrome = false,
  }) async {
    final rows = <({int line, double top, double height})>[];
    final image = await _renderReceiptImage(
      lines,
      paperDots: paperDots,
      lineGap: lineGap,
      frameStyle: frameStyle,
      frameInsetMm: frameInsetMm,
      frameMarginMm: frameMarginMm,
      sidePaddingMm: sidePaddingMm,
      rowsOut: rows,
    );
    if (image == null) return null;
    final w = image.width;
    final h = image.height;
    if (monochrome) {
      // Cắt ngưỡng đúng như khi gửi máy in ([_imageToEscPos]) — xem trước thấy đúng nét đậm/mảnh trên giấy.
      final png = await _monochromePng(image);
      image.dispose();
      if (png == null) return null;
      return (png: png, width: w, height: h, rows: rows);
    }
    final bd = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bd == null) return null;
    return (png: bd.buffer.asUint8List(), width: w, height: h, rows: rows);
  }

  /// Render toàn bộ hóa đơn thành một ảnh bitmap (ổn định nhất cho Zywell/LAN/BT).
  static Future<List<int>?> receiptToRaster(
    List<PosReceiptImageLine> lines, {
    required int paperDots,
    double lineGap = 3,
    PosPrintFrameStyle frameStyle = PosPrintFrameStyle.none,
    double frameInsetMm = 2.5,
    double frameMarginMm = 1.5,
    bool initPrinter = true,
    int keepPx = 1,
    double? sidePaddingMm,
    List<PosReceiptImageLine>? columnsFrom,
  }) async {
    final image = await _renderReceiptImage(
      lines,
      paperDots: paperDots,
      lineGap: lineGap,
      frameStyle: frameStyle,
      frameInsetMm: frameInsetMm,
      frameMarginMm: frameMarginMm,
      sidePaddingMm: sidePaddingMm,
      columnsFrom: columnsFrom,
    );
    if (image == null) return null;
    var work = await _trimTrailingWhite(image, keepPx: keepPx);
    if (!identical(work, image)) image.dispose();
    if (work.width != paperDots) {
      final scaled = await _scaleToWidth(work, paperDots);
      if (!identical(scaled, work)) work.dispose();
      work = scaled;
    }
    try {
      return await _imageToEscPos(
        work,
        initPrinter: initPrinter,
        keepPx: keepPx,
      );
    } finally {
      work.dispose();
    }
  }

  /// PNG → GS v 0 (V2s: tránh Sunmi printImage tự đẩy đuôi giấy).
  static Future<List<int>?> pngToEscPos(
    Uint8List png, {
    bool initPrinter = false,
    int keepPx = 0,
  }) async {
    try {
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      try {
        var work = image;
        var maxW = image.width;
        if (maxW > 576 && maxW <= 1152) {
          maxW = 576;
        } else if (maxW > 384 && maxW <= 768) {
          maxW = 384;
        }
        if (work.width != maxW) {
          work = await _scaleToWidth(image, maxW);
        }
        try {
          return _imageToEscPos(
            work,
            initPrinter: initPrinter,
            keepPx: keepPx,
          );
        } finally {
          if (!identical(work, image)) work.dispose();
        }
      } finally {
        image.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  /// Độ rộng cột của cả bảng món, đo theo cỡ chữ của từng dòng rồi lấy số lớn nhất: tiêu đề đậm và món chữ thường
  /// dùng chung một bộ cột nên thẳng hàng (trước đây mỗi dòng tự đo, cột tiêu đề lệch vài điểm so với món).
  /// [nameW] gồm cả cột số thứ tự ([noW] + [noGap]); dòng không đánh số dùng trọn.
  /// [stacked]: cột tên còn quá hẹp (khổ 58 mm, giá chục triệu lẻ) nên từ dài sẽ gãy đôi «Lapto / p» → món nào tên
  /// không vừa một dòng thì in tên trọn bề rộng, số lượng và tiền xuống dòng dưới, vẫn thẳng cột.
  static _SaleCols _saleColWidths(
    double contentW, {
    required List<PosReceiptImageLine> saleLines,
    required double scale,
    bool grid = false,
  }) {
    final k58 = contentW < 900;
    // Kẻ khung: nét dọc nằm giữa khoảng hở nên cần hở đều hai bên.
    final gap = k58 || grid ? 20.0 : 12.0;
    double widest(String? Function(PosReceiptImageLine l) pick, double minW, double maxW, [double extra = 10]) {
      var w = minW;
      for (final line in saleLines) {
        final v = (pick(line) ?? '').trim();
        if (v.isEmpty) continue;
        final tp = TextPainter(
          text: TextSpan(text: tr(v), style: _thermalStyle(fontSize: line.fontSize * scale, bold: line.bold)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        if (tp.width + extra > w) w = tp.width + extra;
      }
      return w > maxW ? maxW : w;
    }

    // Đo cả giá trị thật (vd «1h55» giờ karaoke, «12,5») — trước đây chỉ đo chữ «SL» nên ô hẹp,
    // giá trị dài bị thu nhỏ còn 60% và cắt mất ký tự.
    final qtyW = saleLines.any((l) => l.colQty != null)
        ? widest((l) => l.colQty, k58 ? 56.0 : 44.0, contentW * 0.22)
        : 0.0;
    final priceW =
        saleLines.any((l) => l.colPrice != null) ? widest((l) => l.colPrice, 80.0, contentW * 0.30) : 0.0;
    final totalW =
        saleLines.any((l) => l.colTotal != null) ? widest((l) => l.colTotal, 88.0, contentW * 0.32) : 0.0;
    final noW = widest((l) => l.cell?.no, 0, contentW * 0.16, 2);
    final colCount = (qtyW > 0 ? 1 : 0) + (priceW > 0 ? 1 : 0) + (totalW > 0 ? 1 : 0);
    final nameW =
        (contentW - qtyW - priceW - totalW - gap * colCount).clamp(96.0, contentW < 96 ? 96.0 : contentW);
    final noGap = noW <= 0 ? 0.0 : (grid ? gap : 10.0);
    final textW = nameW - noW - noGap;
    final fontSize = saleLines.fold(0.0, (m, l) => l.fontSize > m ? l.fontSize : m) * scale;
    // Đủ chỗ cho khoảng 13 chữ cái thì khỏi đo từng tên.
    final stacked = colCount > 0 &&
        textW < fontSize * 7 &&
        (textW < fontSize * 4 ||
            saleLines.any((l) =>
                _tp(l.text, style: _thermalStyle(fontSize: l.fontSize * scale, bold: l.bold), maxWidth: contentW)
                    .minIntrinsicWidth >
                textW));
    return (
      noW: noW,
      noGap: noGap,
      nameW: nameW,
      qtyW: qtyW,
      priceW: priceW,
      totalW: totalW,
      gap: gap,
      stacked: stacked,
    );
  }

  static ({double leftW, double rightW, double gap}) _pairSlotWidths({
    required double contentW,
    required TextStyle style,
    required String left,
    required String right,
    double? rightFrac,
  }) {
    final gap = contentW < 900 ? 16.0 : 24.0;
    final maxRight = contentW * 0.62;
    final minRight = contentW * ((rightFrac ?? 0.22).clamp(0.16, 0.40));
    final rightTp = TextPainter(
      text: TextSpan(text: right, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final needed = rightTp.width + 12;
    final rightW = needed.clamp(minRight, maxRight);
    final leftW = (contentW - rightW - gap).clamp(48.0, contentW);
    return (leftW: leftW, rightW: rightW, gap: gap);
  }

  static TextPainter _tp(
    String text, {
    required TextStyle style,
    required double maxWidth,
    TextAlign align = TextAlign.left,
    int maxLines = 3,
    bool ellipsis = true,
  }) {
    return TextPainter(
      text: TextSpan(text: tr(text), style: style),
      textAlign: align,
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: (ellipsis && maxLines == 1) ? '…' : null,
    )..layout(maxWidth: maxWidth.clamp(1.0, 10000.0));
  }

  static void _paintInSlot(
    Canvas canvas,
    TextPainter tp, {
    required double slotLeft,
    required double slotW,
    required double y,
    required TextAlign align,
  }) {
    final x = switch (align) {
      TextAlign.center =>
        slotLeft + ((slotW - tp.width) / 2).clamp(0.0, slotW),
      TextAlign.right =>
        (slotLeft + slotW - tp.width).clamp(slotLeft, slotLeft + slotW),
      _ => slotLeft,
    };
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(slotLeft, y, slotW, tp.height + 8));
    tp.paint(canvas, Offset(x, y));
    canvas.restore();
  }

  /// Nét kẻ trong bảng món (điểm in) — 2 điểm ≈ 0,25 mm, nét 1 điểm in mờ trên nhiều máy nhiệt; độ dài một đoạn của
  /// nét đứt; đệm hai bên trong bảng kẻ khung.
  static const _itemRuleDots = 2;
  static const _dashDots = 4;
  static const _gridPadDots = 6;

  /// Tên hàng / ghi chú dài in đủ chữ — giấy cuộn không cần cắt; trần chỉ để chặn dữ liệu hỏng.
  static const nameMaxLines = 10;
  static const textMaxLines = 20;

  /// Thu nhỏ cỡ chữ cho vừa ô (số tiền dài không bị cắt).
  static TextPainter _fitInSlot(String text, TextStyle style, double slotW, TextAlign align) {
    var tp = _tp(text, style: style, maxWidth: 100000, align: align, maxLines: 1, ellipsis: false);
    if (tp.width <= slotW || text.isEmpty) {
      return _tp(text, style: style, maxWidth: slotW, align: align, maxLines: 1, ellipsis: false);
    }
    // Thu nhỏ rồi đo lại: chữ co không đúng tỉ lệ tuyệt đối, chỉ dư 1 px là ký tự cuối rơi xuống dòng ẩn
    // («26/12/2026» in thành «26/12/202», số tiền mất chữ số cuối).
    var k = (slotW / tp.width).clamp(0.4, 1.0);
    for (var i = 0; i < 12; i++) {
      tp = _tp(text, style: style.copyWith(fontSize: (style.fontSize ?? 20) * k), maxWidth: 100000, align: align, maxLines: 1, ellipsis: false);
      if (tp.width <= slotW) break;
      k *= 0.97;
    }
    return tp;
  }

  static Future<ui.Image?> _renderReceiptImage(
    List<PosReceiptImageLine> lines, {
    required int paperDots,
    double lineGap = 3,
    PosPrintFrameStyle frameStyle = PosPrintFrameStyle.none,
    double frameInsetMm = 2.5,
    double frameMarginMm = 1.5,
    int trailingFeedLines = 0,
    double? sidePaddingMm,
    List<({int line, double top, double height})>? rowsOut,
    /// Phiếu dài cắt nhiều ảnh: đo độ rộng cột theo cả phiếu để các ảnh thẳng cột với nhau.
    List<PosReceiptImageLine>? columnsFrom,
  }) async {
    if (lines.isEmpty) return null;
    await ensureFont();

    const scale = 2;
    final renderW = paperDots * scale;
    final framed = frameStyle != PosPrintFrameStyle.none;
    final mm = paperDots <= 384 ? 58.0 : 80.0;
    final dotsPerMm = paperDots / mm;
    final margin = framed ? (dotsPerMm * frameMarginMm.clamp(0.5, 20.0) * scale) : 0.0;
    final inset = framed ? (dotsPerMm * frameInsetMm.clamp(1.0, 12.0) * scale) : 0.0;
    final side = sidePaddingMm == null
        ? 8.0 * scale
        : dotsPerMm * sidePaddingMm.clamp(0.0, 15.0) * scale;
    final pad = framed ? (margin + inset) : side;
    final contentW = renderW - pad * 2;
    final saleColLines = (columnsFrom ?? lines).where((l) => l.hasSaleColumns).toList();

    // Ảnh nhúng: giải mã trước (đo chiều cao).
    final images = <int, ui.Image>{};
    for (var i = 0; i < lines.length; i++) {
      final b = lines[i].imageBytes;
      if (b == null || b.isEmpty) continue;
      try {
        final codec = await ui.instantiateImageCodec(b);
        images[i] = (await codec.getNextFrame()).image;
      } catch (_) {}
    }

    double boxWidth(PosReceiptImageLine l) =>
        (contentW - (l.indentLeft + l.indentRight) * scale).clamp(40.0, contentW);

    // Bảng món: đo cột một lần cho cả phiếu.
    final colsCache = <(double, bool), _SaleCols>{};
    _SaleCols colsFor(double w, bool grid) => colsCache[(w, grid)] ??=
            _saleColWidths(w, saleLines: saleColLines, scale: scale.toDouble(), grid: grid);

    bool thickRule(int i) => i >= 0 && i < lines.length && lines[i].isDivider;
    bool inGrid(int i) => i >= 0 && i < lines.length && (lines[i].cell?.grid ?? false);
    // Đường kẻ khối nằm sát bảng kẻ khung thì làm luôn viền bảng — không vẽ hai nét chồng nhau.
    bool ruleAbove(int i) {
      final c = lines[i].cell;
      if (c == null || !c.top) return false;
      return !c.grid || lines[i].spaceBefore > 0 || !thickRule(i - 1);
    }

    bool ruleBelow(int i) {
      final c = lines[i].cell;
      if (c == null || !c.bottom) return false;
      return !c.grid || lines[i].spaceAfter > 0 || !thickRule(i + 1);
    }

    /// Phần trên / dưới nội dung của dòng: khoảng cách khối + nét kẻ + đệm trong ô.
    double lead(int i) {
      final l = lines[i];
      return (l.spaceBefore + (l.cell?.padTop ?? 0) + (ruleAbove(i) ? _itemRuleDots : 0)) * scale;
    }

    double tail(int i) {
      final l = lines[i];
      return (l.spaceAfter + (l.cell?.padBottom ?? 0) + (ruleBelow(i) ? _itemRuleDots : 0)) * scale;
    }

    // Bố cục một dòng: trả chiều cao phần nội dung; [paint] = null chỉ đo.
    double layoutLine(int i, Canvas? canvas, double y) {
      final line = lines[i];
      final cell = line.cell;
      final grid = cell?.grid ?? false;
      final gridPad = grid ? _gridPadDots * scale : 0.0;
      var left = pad + line.indentLeft * scale + gridPad;
      var width = boxWidth(line) - gridPad * 2;
      final img = images[i];
      if (img != null) {
        final exact = line.imageWidthDots;
        final w = exact != null
            ? (exact * scale).clamp(8.0, width)
            : (width * line.imageWidthFrac.clamp(0.1, 1.0)).clamp(8.0, width);
        final h = w * img.height / img.width;
        if (canvas != null) {
          final x = line.center
              ? left + (width - w) / 2
              : line.right
                  ? left + width - w
                  : left;
          // Mã vạch / QR: bám đúng lưới điểm in. Lệch nửa điểm → thu nhỏ ra cạnh xám → cắt ngưỡng thành nét đen, ô trắng bị nuốt.
          double snap(double v) => exact != null ? (v / scale).roundToDouble() * scale : v.roundToDouble();
          canvas.drawImageRect(
            img,
            Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
            Rect.fromLTWH(snap(x), snap(y), w, h),
            // Mã vạch / QR: phóng nguyên điểm (không làm mờ cạnh vạch).
            Paint()..filterQuality = exact != null ? FilterQuality.none : FilterQuality.high,
          );
        }
        return h + lineGap * scale;
      }
      if (line.isDivider) {
        if (canvas != null) {
          final ruleH = 3.0 * scale;
          final top = inGrid(i + 1)
              ? y + 6.0 * scale - ruleH
              : inGrid(i - 1)
                  ? y
                  : y + (6.0 * scale - ruleH) / 2;
          canvas.drawRect(Rect.fromLTWH(left, top, width, ruleH), Paint()..color = const Color(0xFF000000));
        }
        return 6.0 * scale;
      }
      final style = _thermalStyle(fontSize: line.fontSize * scale, bold: line.bold);
      if (line.hasSaleColumns) {
        final cols = colsFor(width, grid);
        final numbered = (cell?.noChars ?? 0) > 0;
        final noLead = numbered ? cols.noW + cols.noGap : 0.0;
        var nameTp = _tp(line.text, style: style, maxWidth: cols.nameW - noLead, maxLines: nameMaxLines);
        // Số lượng và tiền nằm cùng dòng với tên, hoặc xuống dòng dưới khi cột tên quá hẹp.
        TextPainter? numRow;
        if (cols.stacked && nameTp.computeLineMetrics().length > 1) {
          nameTp = _tp(line.text, style: style, maxWidth: width - noLead, maxLines: nameMaxLines);
          final hasNums =
              [line.colQty, line.colPrice, line.colTotal].any((v) => (v ?? '').trim().isNotEmpty);
          if (hasNums) numRow = _tp('0', style: style, maxWidth: width, maxLines: 1);
        }
        if (canvas != null) {
          nameTp.paint(canvas, Offset(left + noLead, y));
          var x = left;
          var rowY = y;
          // Cùng đường chân chữ với tên hàng — ô bị thu nhỏ chữ không còn «nổi» lên mép trên.
          var rowBase = nameTp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
          void slot(String? v, double w, TextAlign a) {
            if (w <= 0) return;
            final tp = _fitInSlot(v ?? '', style, w, TextAlign.right);
            final dy = (v ?? '').isEmpty
                ? 0.0
                : rowBase - tp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
            _paintInSlot(canvas, tp, slotLeft: x, slotW: w, y: rowY + dy, align: a);
            x += w + cols.gap;
          }
          if (numbered) slot(cell?.no, cols.noW, grid ? TextAlign.center : TextAlign.right);
          x = left + cols.nameW + cols.gap;
          if (numRow != null) {
            rowY += nameTp.height;
            rowBase = numRow.computeDistanceToActualBaseline(TextBaseline.alphabetic);
          }
          slot(line.colQty, cols.qtyW, TextAlign.center);
          slot(line.colPrice, cols.priceW, TextAlign.right);
          slot(line.colTotal, cols.totalW, TextAlign.right);
        }
        return nameTp.height + (numRow?.height ?? 0) + lineGap * scale;
      }
      if (cell != null && cell.sub) {
        // Dòng phụ của món thụt thẳng tên món; bảng kẻ khung thì nằm gọn trong ô tên.
        final cols = colsFor(width, grid);
        final noLead = cell.noChars > 0 ? cols.noW + cols.noGap : 0.0;
        left += noLead;
        width = ((grid && !cols.stacked ? cols.nameW : width) - noLead).clamp(40.0, contentW);
      }
      final right = (line.rightText ?? '').trim();
      if (right.isNotEmpty) {
        final slots = _pairSlotWidths(
          contentW: width,
          style: style,
          left: line.text,
          right: right,
          rightFrac: line.rightSlotFrac,
        );
        // Phiếu bếp / xuất kho (tên món + SL): giới hạn ít dòng cắt mất đuôi tên («… size XXL») → làm, soạn nhầm hàng.
        final leftTp = _tp(line.text, style: style, maxWidth: slots.leftW, maxLines: nameMaxLines);
        final rightTp = _fitInSlot(right, style, slots.rightW, TextAlign.right);
        if (canvas != null) {
          leftTp.paint(canvas, Offset(left, y));
          _paintInSlot(canvas, rightTp,
              slotLeft: left + slots.leftW + slots.gap, slotW: slots.rightW, y: y, align: TextAlign.right);
        }
        final h = leftTp.height > rightTp.height ? leftTp.height : rightTp.height;
        return h + lineGap * scale;
      }
      if (line.text.trim().isEmpty) {
        return 4.0 * scale;
      }
      final tp = _tp(
        line.text,
        style: style,
        maxWidth: width,
        align: line.center
            ? TextAlign.center
            : line.right
                ? TextAlign.right
                : TextAlign.left,
        maxLines: textMaxLines,
      );
      if (tp.height <= 0) return 0;
      if (canvas != null) {
        final x = tp.textAlign == TextAlign.center
            ? left + ((width - tp.width) / 2).clamp(0.0, width)
            : tp.textAlign == TextAlign.right
                ? left + (width - tp.width).clamp(0.0, width)
                : left;
        tp.paint(canvas, Offset(x, y));
      }
      return tp.height + lineGap * scale;
    }

    double rowHeight(int i, double content) {
      final l = lines[i];
      final h = content < l.minHeight * scale ? l.minHeight * scale : content;
      return lead(i) + tail(i) + h;
    }

    /// Nét kẻ của bảng món quanh dòng [i], bám đúng lưới điểm in (lệch nửa điểm là nét ra dày mỏng không đều).
    void paintItemRules(Canvas canvas, int i, double rowTop, double rowBottom) {
      final line = lines[i];
      final cell = line.cell;
      if (cell == null) return;
      final ink = Paint()
        ..color = const Color(0xFF000000)
        ..isAntiAlias = false;
      double snap(double v) => (v / scale).roundToDouble() * scale;
      const th = _itemRuleDots * scale;
      final x0 = snap(pad + line.indentLeft * scale);
      final x1 = snap(x0 + boxWidth(line));
      final top = snap(rowTop + line.spaceBefore * scale);
      final bottom = snap(rowBottom - line.spaceAfter * scale);
      if (!cell.grid) {
        if (ruleAbove(i)) {
          for (var x = x0; x < x1; x += _dashDots * 2 * scale) {
            final e = x + _dashDots * scale;
            canvas.drawRect(Rect.fromLTRB(x, top, e > x1 ? x1 : e, top + th), ink);
          }
        }
        return;
      }
      if (ruleAbove(i)) canvas.drawRect(Rect.fromLTRB(x0, top, x1, top + th), ink);
      if (ruleBelow(i)) canvas.drawRect(Rect.fromLTRB(x0, bottom - th, x1, bottom), ink);
      void bar(double x) => canvas.drawRect(Rect.fromLTRB(x, top, x + th, bottom), ink);
      bar(x0);
      bar(x1 - th);
      const inset = _gridPadDots * scale;
      final cols = colsFor(boxWidth(line) - inset * 2, true);
      // Nét dọc giữa hai cột, nằm chính giữa khoảng hở.
      void between(double colEnd, double gap) => bar(snap(colEnd + (gap - th) / 2));
      var x = x0 + inset;
      if (cell.noChars > 0 && cols.noW > 0) between(x + cols.noW, cols.noGap);
      if (cols.stacked) return; // tên nằm trên các cột số → không kẻ dọc giữa chúng
      x += cols.nameW;
      for (final w in [cols.qtyW, cols.priceW, cols.totalW]) {
        if (w <= 0) continue;
        between(x, cols.gap);
        x += cols.gap + w;
      }
    }

    var totalH = 0.0;
    for (var i = 0; i < lines.length; i++) {
      totalH += rowHeight(i, layoutLine(i, null, 0));
    }

    final trail = trailingFeedLines.clamp(0, 40) * 16.0;
    // Chiều cao chẵn theo [scale]: thu nhỏ đúng 1/2 — tỉ lệ lẻ (501/1001) làm mờ dần từng hàng điểm.
    final hHi = ((totalH + trail + (framed ? pad * 2 : 0)) / scale).ceil().clamp(1, 8000) * scale;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, renderW.toDouble(), hHi.toDouble()),
      Paint()..color = const Color(0xFFFFFFFF),
    );

    var y = framed ? pad : 0.0;
    for (var i = 0; i < lines.length; i++) {
      final top = y;
      final content = layoutLine(i, canvas, y + lead(i));
      y += rowHeight(i, content);
      paintItemRules(canvas, i, top, y);
      rowsOut?.add((line: i, top: top / scale, height: (y - top) / scale));
    }

    if (framed) {
      final stroke = 2.2 * scale;
      final rect = Rect.fromLTWH(margin, margin, renderW - margin * 2, hHi - margin * 2);
      final rrect = frameStyle == PosPrintFrameStyle.rounded
          ? RRect.fromRectAndRadius(rect, Radius.circular(10.0 * scale))
          : RRect.fromRectAndRadius(rect, Radius.zero);
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = const Color(0xFF000000)
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke,
      );
    }
    for (final img in images.values) {
      img.dispose();
    }

    final picture = recorder.endRecording();
    final hiRes = await picture.toImage(renderW, hHi);
    final recorder2 = ui.PictureRecorder();
    final canvas2 = Canvas(recorder2);
    final outH = hHi ~/ scale;
    canvas2.drawImageRect(
      hiRes,
      Rect.fromLTWH(0, 0, renderW.toDouble(), hHi.toDouble()),
      Rect.fromLTWH(0, 0, paperDots.toDouble(), outH.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture2 = recorder2.endRecording();
    final image = await picture2.toImage(paperDots, outH);
    hiRes.dispose();
    return image;
  }

  static Future<List<int>?> textLineToRaster(
    String text, {
    required int paperDots,
    double fontSize = 22,
    bool bold = false,
    bool center = false,
  }) {
    return receiptToRaster(
      [
        PosReceiptImageLine(
          text: tr(text),
          fontSize: fontSize,
          bold: bold,
          center: center,
        ),
      ],
      paperDots: paperDots,
      lineGap: 0,
    );
  }

  static Future<List<int>?> pairLineToRaster({
    required String left,
    required String right,
    required int paperDots,
    double fontSize = 20,
  }) {
    final maxChars = paperDots <= 384 ? 32 : 48;
    final l = left.trim();
    final r = right.trim();
    final space = maxChars - l.length - r.length;
    final combined = space >= 1 ? '$l${' ' * space}$r' : '$l $r';
    return textLineToRaster(
      combined,
      paperDots: paperDots,
      fontSize: fontSize,
    );
  }

  static bool rasterHasInk(List<int> raster) {
    if (raster.length <= 10) return false;
    for (var i = 8; i < raster.length - 1; i++) {
      if (raster[i] != 0) return true;
    }
    return false;
  }

  /// Tải VietQR rồi đặt giữa khổ giấy — T1 printImage ảnh nhỏ sẽ lệch trái.
  /// Ảnh theo URL mạng, hoặc QR sinh tại máy khi URL dạng «qrdata:…» (QR tra cứu HĐĐT).
  /// QR sinh tại máy vẽ đúng [size] điểm, không qua co ảnh (co là vỡ lưới ô QR).
  static Future<Uint8List?> _fetchImageBytes(String url, {required int size}) async {
    final inline = posInlineQrData(url);
    if (inline != null) return posQrPngBytes(inline, size: size);
    // VietQR TK có BIN: sinh mã tại máy. img.vietqr.io trả SVG cho trình duyệt (bản web không
    // giải mã được → bill thiếu QR), và máy mất mạng cũng in được.
    final emv = PosVietQrHelper.emvPayloadFromImageUrl(url);
    if (emv != null) return posQrPngBytes(emv, size: size);
    final res =
        await http.get(Uri.parse(url)).timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) return null;
    return res.bodyBytes;
  }

  static Future<Uint8List?> qrCenteredOnPaper(
    String url, {
    required int paperDots,
  }) async {
    final qrDots = paperDots <= 384 ? 300 : 400;
    try {
      final body = await _fetchImageBytes(url, size: qrDots);
      if (body == null || body.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(
        body,
        targetWidth: qrDots,
      );
      final frame = await codec.getNextFrame();
      final qr = frame.image;
      final padY = 10;
      final outH = qr.height + padY * 2;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        Rect.fromLTWH(0, 0, paperDots.toDouble(), outH.toDouble()),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      final x = ((paperDots - qr.width) ~/ 2).clamp(0, paperDots).toDouble();
      canvas.drawImage(qr, Offset(x, padY.toDouble()), Paint());
      final image = await recorder.endRecording().toImage(paperDots, outH);
      qr.dispose();
      final bd = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return bd?.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> networkPngBytes(
    String url, {
    int maxWidth = 280,
  }) async {
    try {
      final body = await _fetchImageBytes(url, size: maxWidth);
      if (body == null || body.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(
        body,
        targetWidth: maxWidth,
      );
      final frame = await codec.getNextFrame();
      final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) return null;
      return png.buffer.asUint8List();
    } catch (_) {
      return null;
    }
  }

  static Future<List<int>?> networkPngToEscPos(
    String url, {
    int maxWidth = 280,
  }) async {
    try {
      final body = await _fetchImageBytes(url, size: maxWidth);
      if (body == null || body.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(
        body,
        targetWidth: maxWidth,
      );
      final frame = await codec.getNextFrame();
      return _imageToEscPos(frame.image);
    } catch (_) {
      return null;
    }
  }

  static List<int> insertRasterBeforeCut(List<int> receiptBytes, List<int> raster) {
    if (receiptBytes.length < 4) return [...receiptBytes, ...raster];
    // Cut: ESC d n + GS V m — tìm từ cuối.
    var cutStart = receiptBytes.length;
    for (var i = receiptBytes.length - 1; i >= 0; i--) {
      if (receiptBytes[i] == 0x56 && i > 0 && receiptBytes[i - 1] == 0x1D) {
        cutStart = i - 1;
        break;
      }
    }
    return [
      ...receiptBytes.sublist(0, cutStart),
      ...raster,
      ...receiptBytes.sublist(cutStart),
    ];
  }

  /// Cắt hàng trắng cuối ảnh — V2s không dao cắt, đuôi PNG trắng = giấy trắng.
  static Future<ui.Image> _trimTrailingWhite(
    ui.Image image, {
    int keepPx = 4,
  }) async {
    final w = image.width;
    final h = image.height;
    if (w <= 0 || h <= 2) return image;
    final bd = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bd == null) return image;
    final rgba = bd.buffer.asUint8List();
    var lastInk = -1;
    for (var y = h - 1; y >= 0; y--) {
      var ink = false;
      final row = y * w * 4;
      for (var x = 0; x < w; x++) {
        final i = row + x * 4;
        final lum = 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
        if (lum < 250) {
          ink = true;
          break;
        }
      }
      if (ink) {
        lastInk = y;
        break;
      }
    }
    if (lastInk < 0) return image;
    final newH = (lastInk + 1 + keepPx).clamp(1, h);
    if (newH >= h) return image;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, w.toDouble(), newH.toDouble()),
      Rect.fromLTWH(0, 0, w.toDouble(), newH.toDouble()),
      Paint(),
    );
    final picture = recorder.endRecording();
    final cropped = await picture.toImage(w, newH);
    return cropped;
  }

  /// GS v 0 phải đúng số chấm khổ giấy. Ảnh render scale=2 (768px) in lên
  /// V2s 384 chấm sẽ quấn hàng → dư đúng một khúc giấy.
  static Future<ui.Image> _scaleToWidth(ui.Image image, int targetW) async {
    final w = image.width;
    final h = image.height;
    final tw = targetW.clamp(8, 576);
    if (w == tw || w <= 0 || h <= 0) return image;
    final th = (h * tw / w).round().clamp(1, 16000);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Rect.fromLTWH(0, 0, tw.toDouble(), th.toDouble()),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    return picture.toImage(tw, th);
  }

  static Future<Uint8List?> _monochromePng(ui.Image image) async {
    final w = image.width;
    final h = image.height;
    final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (raw == null) return null;
    final px = raw.buffer.asUint8List();
    for (var i = 0; i < px.length; i += 4) {
      final v = _isInk(px[i], px[i + 1], px[i + 2]) ? 0 : 255;
      px[i] = v;
      px[i + 1] = v;
      px[i + 2] = v;
      px[i + 3] = 255;
    }
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, c.complete);
    final mono = await c.future;
    final bd = await mono.toByteData(format: ui.ImageByteFormat.png);
    mono.dispose();
    return bd?.buffer.asUint8List();
  }

  /// PNG xám → PNG đen trắng theo đúng ngưỡng in — cho máy tự in ảnh (Sunmi printImage)
  /// ra giống bản xem trước thay vì tự cắt ngưỡng / chấm sần.
  static Future<Uint8List?> toMonochromePng(Uint8List png) async {
    try {
      final frame = await (await ui.instantiateImageCodec(png)).getNextFrame();
      try {
        return await _monochromePng(frame.image);
      } finally {
        frame.image.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  /// Điểm có mực khi in nhiệt. Ngưỡng thấp hơn → nét đậm, tránh răng cưa xám thành lỗ.
  static bool _isInk(int r, int g, int b) => 0.299 * r + 0.587 * g + 0.114 * b < 160;

  static Future<List<int>?> _imageToEscPos(
    ui.Image image, {
    bool initPrinter = false,
    int keepPx = 1,
  }) async {
    final w = image.width;
    final h = image.height;
    if (w <= 0 || h <= 0) return null;

    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;
    final rgba = byteData.buffer.asUint8List();

    final bytesPerRow = (w + 7) ~/ 8;
    final raster = <int>[];

    for (var y = 0; y < h; y++) {
      for (var xByte = 0; xByte < bytesPerRow; xByte++) {
        var b = 0;
        for (var bit = 0; bit < 8; bit++) {
          final x = xByte * 8 + bit;
          if (x >= w) continue;
          final idx = (y * w + x) * 4;
          if (_isInk(rgba[idx], rgba[idx + 1], rgba[idx + 2])) {
            b |= (0x80 >> bit);
          }
        }
        raster.add(b);
      }
    }

    if (!raster.any((b) => b != 0)) return null;

    var lastInkRow = h - 1;
    for (var y = h - 1; y >= 0; y--) {
      var ink = false;
      final row = y * bytesPerRow;
      for (var i = 0; i < bytesPerRow; i++) {
        if (raster[row + i] != 0) {
          ink = true;
          break;
        }
      }
      if (ink) {
        lastInkRow = y;
        break;
      }
    }
    final keepH = (lastInkRow + 1 + keepPx).clamp(1, h);
    final cropped = keepH < h ? raster.sublist(0, keepH * bytesPerRow) : raster;

    return [
      if (initPrinter) ...[0x1B, 0x40],
      0x1D, 0x76, 0x30, 0x00,
      bytesPerRow & 0xFF,
      (bytesPerRow >> 8) & 0xFF,
      keepH & 0xFF,
      (keepH >> 8) & 0xFF,
      ...cropped,
    ];
  }

  /// 1 dòng đẩy giấy = 24 chấm (~3 mm @ 203 dpi), khớp `lineWrap` ESC/POS.
  static const dotsPerFeedLine = 24;

  static int feedDots(int lines) => lines.clamp(0, 40) * dotsPerFeedLine;

  /// Raster trắng (GS v 0) — V2s chỉ chịu đẩy giấy khi in thêm điểm ảnh.
  static List<int> feedOnlyRaster({
    required int paperDots,
    required int feedLines,
  }) {
    final extra = feedDots(feedLines);
    if (extra <= 0) return const <int>[];
    final w = paperDots.clamp(8, 576);
    final bpr = (w + 7) ~/ 8;
    final data = List<int>.filled(bpr * extra, 0);
    // 1 chấm cuối: firmware không được bỏ block toàn trắng.
    data[bpr * (extra - 1)] = 0x80;
    return [
      0x1D,
      0x76,
      0x30,
      0x00,
      bpr & 0xFF,
      (bpr >> 8) & 0xFF,
      extra & 0xFF,
      (extra >> 8) & 0xFF,
      ...data,
    ];
  }

  /// Nối hàng trắng vào GS v 0 cuối payload. LF / ESC d sau raster bị V2s nuốt.
  static List<int> extendGsV0TrailingDots(List<int> bytes, int extraDots) {
    final extra = extraDots.clamp(0, 2000);
    if (extra <= 0 || bytes.length < 8) return bytes;
    var i = 0;
    var lastCmd = -1;
    var lastBpr = 0;
    var lastH = 0;
    while (i + 7 < bytes.length) {
      if (bytes[i] == 0x1D &&
          bytes[i + 1] == 0x76 &&
          bytes[i + 2] == 0x30) {
        final bpr = bytes[i + 4] + (bytes[i + 5] << 8);
        final h = bytes[i + 6] + (bytes[i + 7] << 8);
        if (bpr <= 0 || bpr > 256 || h < 0) {
          i++;
          continue;
        }
        lastCmd = i;
        lastBpr = bpr;
        lastH = h;
        i += 8 + bpr * h;
        continue;
      }
      i++;
    }
    if (lastCmd < 0 || lastBpr <= 0) return bytes;
    final newH = (lastH + extra).clamp(1, 65535);
    final added = newH - lastH;
    if (added <= 0) return bytes;
    final dataStart = lastCmd + 8;
    final dataEnd = dataStart + lastBpr * lastH;
    if (dataEnd > bytes.length) return bytes;
    final zeros = List<int>.filled(lastBpr * added, 0);
    zeros[lastBpr * (added - 1)] = 0x80;
    return <int>[
      ...bytes.sublist(0, lastCmd + 6),
      newH & 0xFF,
      (newH >> 8) & 0xFF,
      ...bytes.sublist(dataStart, dataEnd),
      ...zeros,
      ...bytes.sublist(dataEnd),
    ];
  }

  /// V2s: nhồi feed vào cùng payload raster (không gửi LF rời).
  static List<int> appendHandheldFeed(
    List<int> bytes,
    int feedLines, {
    int paperDots = 384,
  }) {
    final n = feedLines.clamp(0, 40);
    if (n <= 0) return bytes;
    if (bytes.isEmpty) {
      return feedOnlyRaster(paperDots: paperDots, feedLines: n);
    }
    final extra = feedDots(n);
    final extended = extendGsV0TrailingDots(bytes, extra);
    if (extended.length != bytes.length) return extended;
    return <int>[
      ...bytes,
      ...feedOnlyRaster(paperDots: paperDots, feedLines: n),
    ];
  }

  /// Đường kẻ ngang đặc (GS v 0) đúng [paperDots] — thay ===== / -----.
  static List<int> horizontalRuleEscPos({
    required int paperDots,
    int thickness = 2,
  }) {
    final w = paperDots.clamp(8, 576);
    final h = thickness.clamp(1, 8);
    final bytesPerRow = (w + 7) ~/ 8;
    final raster = List<int>.filled(bytesPerRow * h, 0xFF);
    // Bit thừa ngoài bề rộng giấy → trắng.
    final rem = w % 8;
    if (rem != 0) {
      final mask = (0xFF << (8 - rem)) & 0xFF;
      for (var y = 0; y < h; y++) {
        raster[y * bytesPerRow + bytesPerRow - 1] = mask;
      }
    }
    return [
      0x1D, 0x76, 0x30, 0x00,
      bytesPerRow & 0xFF,
      (bytesPerRow >> 8) & 0xFF,
      h & 0xFF,
      (h >> 8) & 0xFF,
      ...raster,
      0x0A,
    ];
  }

  /// PNG mỏng cho Sunmi printImage — đường kẻ đúng khổ giấy.
  static Future<Uint8List?> horizontalRulePng({
    required int paperDots,
    int thickness = 3,
  }) async {
    final w = paperDots.clamp(8, 576);
    final h = (thickness + 6).clamp(4, 16);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final ruleH = thickness.toDouble();
    canvas.drawRect(
      Rect.fromLTWH(0, (h - ruleH) / 2, w.toDouble(), ruleH),
      Paint()..color = const Color(0xFF000000),
    );
    final image = await recorder.endRecording().toImage(w, h);
    final bd = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return bd?.buffer.asUint8List();
  }

  /// Hóa đơn in không theo mẫu (đường dự phòng): gắn số thứ tự, kẻ mảnh, giãn dòng chuẩn cho các dòng của món
  /// thứ [index] vừa thêm vào [lines] từ vị trí [from] (0 = tiêu đề cột) — giống hóa đơn in theo mẫu.
  static void applyStandardItemCells(
    List<PosReceiptImageLine> lines,
    int from, {
    required int index,
    required int count,
    required bool k58,
  }) {
    for (var i = from; i < lines.length; i++) {
      lines[i] = lines[i].withCell(PosReceiptItemCell.of(
        index: index,
        count: count,
        first: i == from,
        last: i == lines.length - 1,
        top: index > 0,
        gap: PosReceiptItemCell.standardGap(k58: k58),
      ));
    }
  }

  /// Kẻ ngang nét đứt mảnh (GS v 0) giữa hai món ở chế độ chữ — không tự xuống dòng.
  static List<int> dashedRuleEscPos({required int paperDots}) {
    final bytesPerRow = (paperDots.clamp(8, 576)) ~/ 8;
    return [
      0x1D, 0x76, 0x30, 0x00,
      bytesPerRow & 0xFF,
      (bytesPerRow >> 8) & 0xFF,
      _itemRuleDots,
      0x00,
      ...List<int>.filled(bytesPerRow * _itemRuleDots, 0xF0),
    ];
  }

  /// Số dòng tối đa mỗi ảnh — phiếu tổng kết trăm món vẽ một ảnh vượt giới hạn chiều cao (mất đuôi) và tốn RAM.
  static const maxLinesPerImage = 60;

  static List<List<PosReceiptImageLine>> splitLongReceipt(
    List<PosReceiptImageLine> lines,
  ) =>
      [
        for (var i = 0; i < lines.length; i += maxLinesPerImage)
          lines.sublist(
            i,
            i + maxLinesPerImage < lines.length ? i + maxLinesPerImage : lines.length,
          ),
      ];

  static List<String> wrapText(String text, int maxChars) {
    final words = text.split(RegExp(r'\s+'));
    final lines = <String>[];
    var current = '';
    for (final word in words) {
      if (word.isEmpty) continue;
      if (current.isEmpty) {
        current = word;
        continue;
      }
      if (current.length + 1 + word.length <= maxChars) {
        current = '$current $word';
      } else {
        lines.add(current);
        current = word.length > maxChars ? word.substring(0, maxChars) : word;
      }
    }
    if (current.isNotEmpty) lines.add(current);
    if (lines.isEmpty && text.isNotEmpty) lines.add(text);
    return lines;
  }
}
