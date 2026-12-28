import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/pos_label_design.dart';
import 'pos_label_renderer.dart';
import 'pos_thermal_bitmap.dart';
import 'vietnamese_font.dart';

/// Vẽ tem thiết kế tự do — cùng một hàm cho khung soạn, ảnh xem trước, ảnh in nhiệt (raster) và PDF
/// → in ở đâu cũng giống màn soạn.
abstract final class PosLabelDesignPainter {
  static final _token = RegExp(r'\{(\w+)\}');

  /// Trường + ký hiệu tiền dính sau ({Don_Gia}₫, {Don_Gia}đ) — trường trống thì bỏ luôn ký hiệu.
  static final _tokenMoney = RegExp(r'\{(\w+)\}(?:([₫đ])(?![\p{L}\d]))?', unicode: true);

  /// Ngăn cách «__» / «·» thừa ở đầu, cuối dòng khi trường hai bên trống («Bàn 5__[1/2]__» khi món 0 đồng).
  static final _edgeSep = RegExp(r'^(?:\s*(?:__+|·)\s*)+|(?:\s*(?:__+|·)\s*)+$');

  /// Thay {Truong} bằng dữ liệu (trường không có → rỗng).
  static String resolve(String template, Map<String, String> data) {
    if (!template.contains('{')) return template;
    final out = template.replaceAllMapped(_tokenMoney, (m) {
      final v = fieldValue(m[1]!, data);
      return v.isEmpty ? '' : '$v${m[2] ?? ''}';
    });
    return out == template ? out : out.replaceAll(_edgeSep, '');
  }

  /// Giá trị trường. «…_In_Hoa» = trường gốc viết hoa ({Ten_Cua_Hang_In_Hoa} → «QUÁN TRÀ AN»), dùng được cho mọi
  /// trường mà không cần nạp sẵn vào dữ liệu tem.
  static String fieldValue(String key, Map<String, String> data) {
    final v = data[key];
    if (v != null && v.trim().isNotEmpty) return v;
    const up = '_In_Hoa';
    // Trường in hoa có sẵn trong dữ liệu nhưng để trống → vẫn suy từ trường gốc.
    if (key.toLowerCase().endsWith(up.toLowerCase())) {
      return fieldValue(key.substring(0, key.length - up.length), data).toUpperCase();
    }
    if (v != null) return v;
    // Tên trường gõ tay sai chữ hoa / thường ({ten_cua_hang}) → vẫn nhận.
    final low = key.toLowerCase();
    for (final e in data.entries) {
      if (e.key.toLowerCase() == low) return e.value;
    }
    return '';
  }

  /// Dính số bàn với chữ đứng trước («Bàn 4») khi dòng phải xuống hàng — trước đây tem ra «Trong nhà · Bàn» / «4__[1/2]».
  /// Chỉ dùng khi vẽ chữ; nội dung mã vạch / QR giữ dấu cách thường.
  static String glueTableNo(String s, Map<String, String> data) {
    final table = fieldValue('Ten_Ban', data).trim();
    if (table.isEmpty || !s.contains(table)) return s;
    return s.replaceAll(table, table.replaceFirst(RegExp(r' (?=\d\S*$)'), '\u00A0'));
  }

  /// Phần tử chữ có trường mà mọi trường đều trống → ẩn (vd «Bảo hành: {Bao_Hanh}» với hàng không bảo hành).
  static bool hasContent(String template, Map<String, String> data) {
    final tokens = _token.allMatches(template).map((m) => m[1]!).toList();
    if (tokens.isEmpty) return template.trim().isNotEmpty;
    return tokens.any((t) => fieldValue(t, data).trim().isNotEmpty);
  }

  /// Nội dung mặc định khi ô mã vạch / QR để trống.
  static String codeTemplate(PosLabelElement e) =>
      e.text.trim().isNotEmpty ? e.text : '{Ma_Vach}';

  /// Giải mã ảnh của mẫu (một lần trước khi vẽ).
  static Future<Map<String, ui.Image>> loadImages(PosLabelDesign d) async {
    final out = <String, ui.Image>{};
    for (final e in d.elements) {
      final data = e.imageData;
      if (e.type != PosLabelElementType.image || data == null || data.isEmpty) continue;
      try {
        final raw = base64Decode(data.contains(',') ? data.split(',').last : data);
        final codec = await ui.instantiateImageCodec(raw);
        out[e.id] = (await codec.getNextFrame()).image;
      } catch (_) {}
    }
    return out;
  }

  /// Vẽ một tem vào [origin] (góc trên trái, px). [pxPerMm] = tỉ lệ (máy in 203 dpi ≈ 8 px/mm).
  static void paint(
    ui.Canvas canvas,
    PosLabelDesign d,
    Map<String, String> data,
    double pxPerMm, {
    Offset origin = Offset.zero,
    Map<String, ui.Image> images = const {},
    bool background = true,
    bool placeholders = false,
  }) {
    final labelRect = Rect.fromLTWH(origin.dx, origin.dy, d.widthMm * pxPerMm, d.heightMm * pxPerMm);
    if (background) canvas.drawRect(labelRect, Paint()..color = Colors.white);
    canvas.save();
    canvas.clipRect(labelRect);
    for (final e in d.elements) {
      final r = Rect.fromLTWH(
        origin.dx + e.x * pxPerMm,
        origin.dy + e.y * pxPerMm,
        math.max(1, e.w * pxPerMm),
        math.max(1, e.h * pxPerMm),
      );
      final room = roomBelowMm(d, e, data, images: images, placeholders: placeholders, anyLines: true);
      paintElement(canvas, e, r, data, pxPerMm,
          images: images, placeholders: placeholders, growPx: math.max(0, room - e.h) * pxPerMm);
    }
    canvas.restore();
  }

  /// Vẽ một phần tử vào ô [r] (px, toạ độ trên tem). Xoay quanh tâm ô.
  static void paintElement(
    ui.Canvas canvas,
    PosLabelElement e,
    Rect r,
    Map<String, String> data,
    double pxPerMm, {
    Map<String, ui.Image> images = const {},
    bool placeholders = false,
    /// Chỗ trống bên dưới ô (px) mà chữ dài được lấn xuống thay vì thu nhỏ — xem [roomBelowMm].
    double growPx = 0,
  }) {
    final rot = e.rotation % 360;
    final swap = rot == 90 || rot == 270;
    final local = Rect.fromCenter(
      center: Offset.zero,
      width: swap ? r.height : r.width,
      height: swap ? r.width : r.height,
    );
    canvas.save();
    // Chữ được lấn xuống chỗ trống: mở rộng vùng cắt đúng phần lấn (chỉ chữ không xoay).
    final grow = e.type == PosLabelElementType.text && rot == 0 ? growPx : 0.0;
    // Chữ in hoa có dấu (Á, Ế…) nhô lên trên dòng đầu → chừa thêm một chút phía trên để không mất dấu.
    final accent = e.type == PosLabelElementType.text && rot == 0 ? e.fontSize * 0.3528 * pxPerMm * 0.2 : 0.0;
    canvas.clipRect(Rect.fromLTRB(r.left, r.top - accent, r.right, r.bottom + grow));
    canvas.translate(r.center.dx, r.center.dy);
    if (rot != 0) canvas.rotate(rot * math.pi / 180);
    switch (e.type) {
      case PosLabelElementType.text:
        final s = resolve(e.text, data);
        final show = hasContent(e.text, data);
        if (e.invert && (show || placeholders)) {
          canvas.drawRect(local, Paint()..color = Colors.black);
        }
        if (show) {
          _paintText(canvas, e, s, local, pxPerMm,
              glued: glueTableNo(s, data), color: e.invert ? Colors.white : Colors.black, growPx: grow);
        } else if (placeholders) {
          _paintText(canvas, e.copyWith(bold: false), e.text, local, pxPerMm,
              color: e.invert ? Colors.white54 : const Color(0xFF9AA4B2));
        }
      case PosLabelElementType.barcode:
        final code = resolve(codeTemplate(e), data).trim();
        if (code.isEmpty) {
          if (placeholders) _placeholderBox(canvas, local, 'Mã vạch', pxPerMm);
          break;
        }
        var bars = local;
        if (e.showText) {
          final textH = math.min(local.height * 0.32, 3.0 * pxPerMm);
          bars = Rect.fromLTRB(local.left, local.top, local.right, local.bottom - textH);
          final tp = _layout(code, textH * 0.82, false, local.width, 1, TextAlign.center, Colors.black);
          tp.paint(canvas, Offset(local.left + (local.width - tp.width) / 2, bars.bottom + (textH - tp.height) / 2));
        }
        PosLabelRenderer.paintBarcode(canvas, code, bars);
      case PosLabelElementType.qr:
        final content = resolve(codeTemplate(e), data).trim();
        final side = math.min(local.width, local.height);
        final q = Rect.fromCenter(center: local.center, width: side, height: side);
        if (content.isEmpty) {
          if (placeholders) _placeholderBox(canvas, q, 'QR', pxPerMm);
          break;
        }
        PosLabelRenderer.paintQr(canvas, content, q);
      case PosLabelElementType.image:
        final img = images[e.id];
        if (img == null) {
          if (placeholders) _placeholderBox(canvas, local, 'Ảnh', pxPerMm);
          break;
        }
        final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
        final fit = applyBoxFit(BoxFit.contain, src.size, local.size);
        final dst = Alignment.center.inscribe(fit.destination, local);
        canvas.drawImageRect(img, Alignment.center.inscribe(fit.source, src), dst, Paint()..filterQuality = FilterQuality.medium);
      case PosLabelElementType.line:
        final t = math.max(1.0, e.strokeMm * pxPerMm);
        final p = Paint()..color = Colors.black;
        if (local.width >= local.height) {
          canvas.drawRect(Rect.fromCenter(center: local.center, width: local.width, height: t), p);
        } else {
          canvas.drawRect(Rect.fromCenter(center: local.center, width: t, height: local.height), p);
        }
      case PosLabelElementType.box:
        final t = math.max(1.0, e.strokeMm * pxPerMm);
        if (e.filled) {
          canvas.drawRect(local, Paint()..color = Colors.black);
        } else {
          canvas.drawRect(
            local.deflate(t / 2),
            Paint()
              ..color = Colors.black
              ..style = PaintingStyle.stroke
              ..strokeWidth = t,
          );
        }
    }
    canvas.restore();
  }

  static TextPainter _layout(String s, double fontPx, bool bold, double maxW, int maxLines, TextAlign align, Color color) =>
      TextPainter(
        text: TextSpan(
          text: s,
          style: vietnameseTextStyle(TextStyle(
            fontSize: fontPx,
            fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
            color: color,
            height: 1.1,
          )),
        ),
        textAlign: align,
        textDirection: TextDirection.ltr,
        maxLines: maxLines,
        ellipsis: '…',
      )..layout(minWidth: maxW, maxWidth: maxW);

  /// Chiều cao (mm) chữ của [e] được dùng: ô của nó + chỗ trống liền bên dưới (tới phần tử có nội dung
  /// gần nhất cùng cột, khung bao quanh, hoặc mép tem). Tên món dài xuống dòng vào chỗ trống thay vì
  /// thu nhỏ chữ — trước đây ô tên cố định 2 dòng nên tên dài bị bóp nhỏ dù dưới tem không in gì.
  /// Chỉ áp cho ô chữ nhiều dòng, xem [_canWrap].
  static double roomBelowMm(
    PosLabelDesign d,
    PosLabelElement e,
    Map<String, String> data, {
    Map<String, ui.Image> images = const {},
    bool placeholders = false,
    /// Tính cả ô 1 dòng: chữ không vừa một dòng thì xuống dòng vào chỗ trống thay vì bị cắt «…».
    bool anyLines = false,
  }) {
    if (e.type != PosLabelElementType.text || !(anyLines ? _canGrow(e) : _canWrap(e))) return e.h;
    const edge = 0.5; // chừa mép tem / khoảng cách tới phần tử dưới (mm)
    final top = e.y;
    final bottom = e.y + e.h;
    var limit = d.heightMm - edge;
    for (final o in d.elements) {
      if (identical(o, e) || o.id == e.id) continue;
      // Cùng cột: chồng nhau theo chiều ngang (bỏ phần chạm mép).
      if (o.x >= e.x + e.w - 0.2 || o.x + o.w <= e.x + 0.2) continue;
      final encloses = (o.type == PosLabelElementType.box || o.invert) &&
          o.y <= top + 0.01 && o.y + o.h >= bottom - 0.01;
      if (encloses) {
        // Khung / ô nền bao quanh chữ: không lấn ra ngoài khung.
        limit = math.min(limit, o.y + o.h - (o.type == PosLabelElementType.box ? o.strokeMm + 0.3 : 0.3));
        continue;
      }
      // Chỉ tính phần tử bắt đầu từ nửa dưới ô chữ trở xuống.
      if (o.y < top + e.h * 0.5) continue;
      if (!_occupies(o, data, images, placeholders)) continue;
      limit = math.min(limit, o.y - 0.3);
    }
    return math.max(e.h, limit - top);
  }

  /// Chữ được xuống thêm dòng / lấn chỗ trống: bật «Xuống dòng khi dài», ô nhiều dòng (ô 1 dòng như giá, mã đơn
  /// thu nhỏ trước — xuống dòng giữa số tiền khó đọc), không nền đen, không xoay.
  static bool _canWrap(PosLabelElement e) => _canGrow(e) && e.maxLines >= 2;

  /// Được lấn xuống chỗ trống bên dưới ô.
  static bool _canGrow(PosLabelElement e) => e.growDown && !e.invert && e.rotation % 360 == 0;

  /// Cỡ chữ lớn nhất trong [minPx]..[maxPx] để [text] nằm trọn trong [w]×[room], xuống bao nhiêu dòng cũng được.
  static ({TextPainter tp, double px})? _bestWrap(
      String text, double maxPx, double minPx, bool bold, double w, double room, TextAlign align, Color color) {
    for (var px = maxPx; px >= minPx - 0.01; px *= 0.95) {
      final n = ((room + 0.5) / (px * 1.1)).floor().clamp(1, 12);
      final tp = _layout(text, px, bold, w, n, align, color);
      if (!tp.didExceedMaxLines && tp.height <= room + 0.5) return (tp: tp, px: px);
    }
    return null;
  }

  /// Phần tử có in ra gì không (chữ có trường mà trường trống → ẩn, mã vạch không mã…).
  static bool _occupies(PosLabelElement o, Map<String, String> data, Map<String, ui.Image> images, bool placeholders) {
    if (placeholders) return true; // màn soạn vẫn vẽ ô mờ cho phần tử trống
    return switch (o.type) {
      PosLabelElementType.text => hasContent(o.text, data),
      PosLabelElementType.barcode || PosLabelElementType.qr => resolve(codeTemplate(o), data).trim().isNotEmpty,
      PosLabelElementType.image => images.containsKey(o.id) || (o.imageData ?? '').isNotEmpty,
      PosLabelElementType.line || PosLabelElementType.box => true,
    };
  }

  static void _paintText(ui.Canvas canvas, PosLabelElement e, String s, Rect box, double pxPerMm,
      {required Color color, double growPx = 0, String? glued}) {
    if (s.trim().isEmpty) return;
    final r = _fitText(e, s, box, pxPerMm, color: color, growPx: growPx, glued: glued);
    r.tp.paint(canvas, Offset(box.left + r.pad, box.top + math.max(0, r.dy)));
  }

  /// Các dòng chữ của ô [e] đúng như lúc in — cho test.
  @visibleForTesting
  static List<String> textLines(PosLabelElement e, Map<String, String> data, {double pxPerMm = 8, double growMm = 0}) {
    final s = resolve(e.text, data);
    final tp = _fitText(e, s, Rect.fromLTWH(0, 0, e.w * pxPerMm, e.h * pxPerMm), pxPerMm,
            color: Colors.black, growPx: growMm * pxPerMm, glued: glueTableNo(s, data))
        .tp;
    final text = tp.plainText;
    final out = <String>[];
    for (var at = 0; at < text.length;) {
      final b = tp.getLineBoundary(TextPosition(offset: at));
      final end = b.end <= at ? text.length : b.end;
      out.add(text.substring(at, end).trim());
      at = end;
      while (at < text.length && (text[at] == ' ' || text[at] == '\n')) {
        at++;
      }
    }
    return out;
  }

  static ({TextPainter tp, double pad, double dy}) _fitText(PosLabelElement e, String s, Rect box, double pxPerMm,
      {required Color color, double growPx = 0, String? glued}) {
    final align = switch (e.align) {
      PosLabelAlign.left => TextAlign.left,
      PosLabelAlign.center => TextAlign.center,
      PosLabelAlign.right => TextAlign.right,
    };
    final text = s.trim();
    final pad = e.invert ? 0.6 * pxPerMm : 0.0;
    final w = math.max(1.0, box.width - pad * 2);
    final h = box.height;
    var lines = e.maxLines.clamp(1, 12);
    var fontPx = math.max(2.0, e.fontSize * 0.3528 * pxPerMm);
    var tp = _layout(text, fontPx, e.bold, w, lines, align, color);
    bool fits(TextPainter t, double hh) => !t.didExceedMaxLines && t.height <= hh + 0.5;

    // Không vừa ô mà bên dưới còn trống → xuống thêm dòng ở cỡ chữ gốc trước, rồi mới thu nhỏ.
    var boxH = h;
    var grown = false;
    if (!fits(tp, h) && _canWrap(e)) {
      // Số dòng tối đa của mẫu chỉ là mức tối thiểu: ô (cộng chỗ trống dưới) chứa được bao nhiêu dòng thì xuống bấy nhiêu.
      final room = h + growPx;
      int linesFor(double px) => math.max(lines, (room / (px * 1.1)).floor()).clamp(1, 12);
      lines = linesFor(fontPx);
      tp = _layout(text, fontPx, e.bold, w, lines, align, color);
      boxH = room;
      grown = growPx > 0.5;
      if (!fits(tp, room) && e.autoShrink) {
        final minPx = fontPx * 0.55;
        while (!fits(tp, room) && fontPx > minPx) {
          fontPx *= 0.92;
          lines = linesFor(fontPx);
          tp = _layout(text, fontPx, e.bold, w, lines, align, color);
        }
      }
    } else if (e.autoShrink) {
      final minPx = fontPx * 0.55;
      while ((tp.height > h + 0.5 || tp.didExceedMaxLines) && fontPx > minPx) {
        fontPx *= 0.92;
        tp = _layout(text, fontPx, e.bold, w, lines, align, color);
      }
    }
    // Còn mất chữ («…»), hoặc ô 1 dòng phải bóp chữ quá nhỏ (tên nhiều từ) → xuống dòng ở cỡ lớn nhất còn vừa.
    // Áp cho mọi ô: số dòng tối đa / «Tự thu nhỏ» của mẫu không được làm mất chữ. Số tiền, mã (1–2 từ) vẫn giữ
    // một dòng, chỉ xuống dòng khi không còn cách nào khác.
    final basePx = math.max(2.0, e.fontSize * 0.3528 * pxPerMm);
    final whole = fits(tp, boxH);
    final tiny = lines == 1 && fontPx < basePx * 0.75 && text.split(RegExp(r'\s+')).length >= 3;
    if (!whole || tiny) {
      final room = h + growPx;
      final minPx = whole ? fontPx * 1.15 : math.min(basePx * 0.55, 4 * 0.3528 * pxPerMm);
      final r = _bestWrap(text, basePx, minPx, e.bold, w, room, align, color);
      if (r != null) {
        tp = r.tp;
        fontPx = r.px;
        boxH = room;
        grown = true;
      }
    }
    if (tp.height > boxH + 0.5) {
      // Vẫn cao hơn ô: cắt bớt dòng cho vừa, không tràn khỏi ô.
      final fit = (boxH / (fontPx * 1.1)).floor().clamp(1, lines);
      tp = _layout(text, fontPx, e.bold, w, fit, align, color);
    }
    // Đã chốt cỡ chữ và số dòng: thử giữ «Bàn 4» liền nhau, thu nhẹ tối đa 15% nếu cụm dính sát mép.
    // Vẫn dài hơn ô thì thôi (sẽ bị ngắt giữa số tiền).
    final g = (glued ?? text).trim();
    if (g != text) {
      final n = tp.computeLineMetrics().length;
      if (n > 1) {
        final room = math.max(boxH, tp.height);
        for (var px = fontPx; px >= fontPx * 0.85; px *= 0.95) {
          final gt = _layout(g, px, e.bold, w, n, align, color);
          if (gt.minIntrinsicWidth > w || !fits(gt, room)) continue;
          tp = gt;
          break;
        }
      }
    }
    // Đã lấn xuống: chữ bắt đầu từ đầu ô (đọc liền mạch); còn lại căn dọc trong ô như mẫu.
    final dy = grown && tp.height > h
        ? 0.0
        : switch (e.vAlign) {
            PosLabelVAlign.top => 0.0,
            PosLabelVAlign.middle => (h - tp.height) / 2,
            PosLabelVAlign.bottom => h - tp.height,
          };
    return (tp: tp, pad: pad, dy: dy);
  }

  static void _placeholderBox(ui.Canvas canvas, Rect r, String label, double pxPerMm) {
    canvas.drawRect(r, Paint()..color = const Color(0xFFEFF2F6));
    final tp = _layout(label, math.min(r.height * 0.4, 3 * pxPerMm), false, r.width, 1, TextAlign.center,
        const Color(0xFF9AA4B2));
    tp.paint(canvas, Offset(r.left, r.top + (r.height - tp.height) / 2));
  }

  /// Ảnh một tem (xem trước / thumbnail).
  static Future<ui.Image> renderImage(
    PosLabelDesign d,
    Map<String, String> data, {
    double pxPerMm = 8,
    Map<String, ui.Image>? images,
  }) async {
    await PosThermalBitmapEncoder.ensureFont();
    final imgs = images ?? await loadImages(d);
    final w = (d.widthMm * pxPerMm).round();
    final h = (d.heightMm * pxPerMm).round();
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    paint(canvas, d, data, pxPerMm, images: imgs);
    return rec.endRecording().toImage(w, h);
  }

  static Future<Uint8List?> renderPng(PosLabelDesign d, Map<String, String> data, {double pxPerMm = 8}) async {
    final img = await renderImage(d, data, pxPerMm: pxPerMm);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  /// Ảnh đen trắng một hàng tem (1–4 tem ngang) cho máy in tem nhiệt.
  static Future<({Uint8List raster, int widthPx, int heightPx})> renderRowRaster(
    PosLabelDesign d,
    List<Map<String, String>> rowData, {
    int dpi = 203,
    /// Hiệu chỉnh máy tem: dời nội dung sang phải (mm) — bù tem lệch trái.
    double shiftRightMm = 0,
  }) async {
    await PosThermalBitmapEncoder.ensureFont();
    final imgs = await loadImages(d);
    final pxPerMm = dpi / 25.4;
    final cols = d.columns.clamp(1, 4);
    final rowWmm = d.widthMm * cols + d.columnGapMm * (cols - 1);
    final w = (rowWmm * pxPerMm).round();
    final h = (d.heightMm * pxPerMm).round();
    // Dời phải mà mẫu chạm mép phải (tem cân: thanh thành tiền, đơn giá căn phải) → phần cuối rơi
    // ra ngoài tem. Thu nhỏ đều cả mẫu cho vừa phần còn lại thay vì cắt chữ.
    final shift = shiftRightMm.clamp(0.0, d.widthMm / 2);
    final contentRight =
        d.elements.fold<double>(0, (m, e) => math.max(m, e.x + e.w)).clamp(0.0, d.widthMm);
    final fit = shift > 0 && contentRight + shift > d.widthMm && contentRight > 0
        ? (d.widthMm - shift) / contentRight
        : 1.0;
    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = Colors.white);
    for (var i = 0; i < rowData.length && i < cols; i++) {
      canvas.save();
      canvas.translate((i * (d.widthMm + d.columnGapMm) + shift) * pxPerMm, 0);
      canvas.scale(fit);
      paint(canvas, d, rowData[i], pxPerMm, images: imgs);
      canvas.restore();
    }
    final image = await rec.endRecording().toImage(w, h);
    return PosLabelRenderer.imageToRaster(image);
  }
}
