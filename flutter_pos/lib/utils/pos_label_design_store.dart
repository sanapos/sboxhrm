// Bộ đọc mẫu tem dùng chung với app chính (flutter_client): cùng định dạng
// `<!-- SBOX_LABEL_DESIGN_V1 -->` của trình soạn tem. Trước đây bản Android 6 chỉ đọc được
// mẫu khối cũ nên khi app chính chuyển mẫu sang dạng mới, máy A6 âm thầm in mẫu dựng sẵn
// («sửa mẫu tem rồi mà bán hàng vẫn ra tem cũ»). Bản này CHỈ ĐỌC, không ghi mẫu lên máy chủ.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/pos_label_design.dart';
import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../services/api_service.dart';
import 'pos_label_design_presets.dart';
import 'pos_print_template_loader.dart';
import 'pos_print_template_v2_codec.dart';

/// Loại tem soạn bằng trình soạn tem (đặt tự do theo mm).
const kPosDesignerLabelTypes = [
  PosPrintDocumentTypes.barcodeLabel,
  PosPrintDocumentTypes.scaleLabel,
  PosPrintDocumentTypes.specLabel,
  PosPrintDocumentTypes.kitchenLabel,
];

bool isPosDesignerLabelType(String documentType) => kPosDesignerLabelTypes.contains(documentType);

/// Mẫu mặc định khi cửa hàng chưa có mẫu (in không bao giờ rơi về bố cục cố định cũ).
PosLabelDesign posLabelDefaultDesign(String documentType) {
  return PosLabelDesignPresets.forType(documentType).first.build(50, 30);
}

/// Mẫu cũ (khối V2 / HTML) → mẫu trình soạn cùng khổ.
PosLabelDesign posLabelDesignFromLegacy(PosPrintTemplate t) {
  final v2 = PosPrintTemplateV2Codec.tryParse(t.htmlContent);
  final size = PosPrintPaperSizes.toLabelTemplateId(v2?.paperSize ?? t.paperSize);
  final dims = PosPrintPaperSizes.customLabelDims(size) ??
      (PosPrintPaperSizes.widthMm(size), PosPrintPaperSizes.heightMm(size));
  final w = dims.$1 >= 10 && dims.$1 <= 200 ? dims.$1 : 50.0;
  final h = dims.$2 >= 8 && dims.$2 <= 300 ? dims.$2 : 30.0;
  final d = v2 != null && v2.blocks.isNotEmpty
      ? posLabelDesignFromBlocks(v2, t.documentType, w, h)
      : PosLabelDesignPresets.forType(t.documentType).first.build(w, h);
  return d.copyWith(name: t.name);
}

/// Mẫu tem + nguồn lấy được. `fromDisk` = máy chủ không trả lời nên đang dùng bản lưu
/// trên máy: có thể là mẫu CŨ (sửa mẫu xong vẫn ra tem cũ mà không báo gì).
typedef PosLabelTemplatesResult = ({List<PosPrintTemplate> items, bool fromDisk});

final _ensureRunning = <String, Future<PosLabelTemplatesResult>>{};

/// Mẫu tem của cửa hàng cho [documentType] — đảm bảo toàn bộ là mẫu trình soạn:
/// mẫu cũ (khối / HTML) được chuyển tại chỗ (giữ id, tên, «đang dùng»); chưa có mẫu nào → tạo mẫu dựng sẵn
/// làm mẫu đang dùng. Không có quyền sửa mẫu → trả danh sách đã chuyển trong bộ nhớ (in vẫn đúng).
Future<PosLabelTemplatesResult> ensurePosLabelDesignTemplatesDetail(
        ApiService api, String documentType) =>
    _ensureRunning[documentType] ??= _ensure(api, documentType).whenComplete(() {
      // Không trả về Future vừa gỡ — whenComplete sẽ chờ chính nó (treo mãi).
      _ensureRunning.remove(documentType);
    });

Future<List<PosPrintTemplate>> ensurePosLabelDesignTemplates(ApiService api, String documentType) async =>
    (await ensurePosLabelDesignTemplatesDetail(api, documentType)).items;

/// Mẫu khối gốc (V2, soạn ở «Mẫu in» bản A6) của mẫu đã chuyển trong bộ nhớ sang dạng trình soạn.
/// Lúc in phải vẽ bằng ĐÚNG bộ vẽ khối của màn xem trước — bộ chuyển [posLabelDesignFromBlocks] chỉ xấp xỉ
/// (bỏ cột SL / ĐVT của dòng món, gộp topping…) nên tem in ra khác mẫu khách đã chỉnh.
final _blocksOf = Expando<PosPrintTemplateV2>('pos_label_blocks');

/// Mẫu cũ → mẫu trình soạn trong bộ nhớ; nhớ mẫu khối gốc (nếu có) để in đúng như màn xem trước.
PosPrintTemplate _convertInMemory(PosPrintTemplate t) {
  final v2 = PosPrintTemplateV2Codec.tryParse(t.htmlContent);
  final out = t.copyWith(htmlContent: posLabelDesignFromLegacy(t).encode());
  if (v2 != null && v2.blocks.isNotEmpty) _blocksOf[out] = v2;
  return out;
}

@visibleForTesting
PosPrintTemplate posLabelConvertInMemory(PosPrintTemplate t) => _convertInMemory(t);

@visibleForTesting
PosPrintTemplateV2? posLabelBlocksOf(PosPrintTemplate t) => _blocksOf[t];

Future<PosLabelTemplatesResult> _ensure(ApiService api, String documentType) async {
  final res = await api.getPosPrintTemplates(documentType: documentType);
  if (res['isSuccess'] != true) {
    // Mất mạng: dùng mẫu đã lưu trên máy (nếu có).
    final disk = await loadPosPrintTemplates(api, documentType);
    return (
      items: [
        for (final t in disk)
          PosLabelDesign.isDesign(t.htmlContent) ? t : _convertInMemory(t),
      ],
      fromDisk: true,
    );
  }
  final list = parsePosPrintTemplatesResponse(res).where((t) => t.isActive).toList();
  // Bản Android 6 CHỈ ĐỌC mẫu tem: mẫu cũ (khối / HTML) được chuyển trong bộ nhớ để in đúng,
  // KHÔNG ghi đè lên máy chủ — app chính mới là nơi sửa / tạo mẫu.
  final out = <PosPrintTemplate>[
    for (final t in list)
      PosLabelDesign.isDesign(t.htmlContent) ? t : _convertInMemory(t),
  ];
  return (items: out, fromDisk: false);
}

/// Mẫu dùng khi in [documentType]: [preferId] (đã chọn trong hộp in) → mẫu «đang dùng» → mẫu đầu tiên →
/// mẫu dựng sẵn (không bao giờ null).
Future<PosLabelDesignForPrint> loadPosLabelDesignForPrintDetail(String documentType,
    {String? preferId}) async {
  var timedOut = false;
  try {
    final res = await ensurePosLabelDesignTemplatesDetail(ApiService(), documentType)
        .timeout(const Duration(seconds: 8), onTimeout: () {
      timedOut = true;
      return (items: const <PosPrintTemplate>[], fromDisk: false);
    });
    final list = res.items;
    final pick = list.where((t) => t.id == preferId).firstOrNull ??
        list.where((t) => t.isDefault).firstOrNull ??
        list.firstOrNull;
    final d = PosLabelDesign.tryParse(pick?.htmlContent);
    if (d != null) {
      return PosLabelDesignForPrint(
        d,
        fallback: res.fromDisk
            ? PosLabelDesignFallback.offlineCopy
            : PosLabelDesignFallback.none,
        templateName: pick?.name,
        blocks: pick == null ? null : _blocksOf[pick],
      );
    }
    return PosLabelDesignForPrint(
      posLabelDefaultDesign(documentType),
      fallback: timedOut
          ? PosLabelDesignFallback.timeout
          : pick == null
              ? PosLabelDesignFallback.noTemplate
              : PosLabelDesignFallback.unreadable,
      templateName: pick?.name,
    );
  } catch (e) {
    debugPrint('Mẫu tem $documentType: $e');
    return PosLabelDesignForPrint(posLabelDefaultDesign(documentType),
        fallback: PosLabelDesignFallback.loadFailed);
  }
}

Future<PosLabelDesign> loadPosLabelDesignForPrint(String documentType, {String? preferId}) async =>
    (await loadPosLabelDesignForPrintDetail(documentType, preferId: preferId)).design;

/// Vì sao tem in ra KHÔNG theo mẫu của cửa hàng. Lớp in dịch mã này thành câu báo
/// cho người bán — trước đây mọi trường hợp đều im lặng ra tem dựng sẵn / tem cũ.
enum PosLabelDesignFallback {
  /// Đúng mẫu của cửa hàng.
  none,

  /// Máy chủ không trả lời — dùng mẫu đã lưu trên máy, có thể là mẫu cũ.
  offlineCopy,

  /// Máy chủ không trả mẫu trong 8 giây.
  timeout,

  /// Cửa hàng chưa có mẫu nào cho loại tem này.
  noTemplate,

  /// Có mẫu nhưng nội dung không đọc được.
  unreadable,

  /// Lỗi khác khi tải mẫu.
  loadFailed,
}

/// Mẫu tem dùng khi in + lý do không dùng được mẫu của cửa hàng.
class PosLabelDesignForPrint {
  const PosLabelDesignForPrint(this.design,
      {this.fallback = PosLabelDesignFallback.none, this.templateName, this.blocks});

  final PosLabelDesign design;
  final PosLabelDesignFallback fallback;

  /// Tên mẫu đã chọn (nếu có) — để báo rõ mẫu nào không đọc được.
  final String? templateName;

  /// Mẫu khối gốc (soạn ở «Mẫu in» bản A6) — có thì in bằng bộ vẽ khối như màn xem trước, không dùng [design].
  final PosPrintTemplateV2? blocks;

  bool get isFallback => fallback != PosLabelDesignFallback.none;
}

/// Mẫu khối V2 cũ → phần tử đặt tự do (xếp từ trên xuống, co lại nếu dài hơn tem).
PosLabelDesign posLabelDesignFromBlocks(PosPrintTemplateV2 v2, String documentType, double w, double h) {
  const m = 1.5;
  const dotsPerMm = 8.0;
  final els = <PosLabelElement>[];
  var y = 1.0;
  PosLabelAlign al(PosPrintTextAlign a) => switch (a) {
        PosPrintTextAlign.center => PosLabelAlign.center,
        PosPrintTextAlign.right => PosLabelAlign.right,
        PosPrintTextAlign.left => PosLabelAlign.left,
      };
  // Cỡ chữ V2 tính theo điểm in (203 dpi) → pt.
  double pt(double dots) => (dots / (203 / 72) * 10).roundToDouble() / 10;
  PosLabelElement text(String s, PosPrintTextStyle st, double x, double ww) {
    final hh = math.max(2.5, st.fontSize / dotsPerMm * 1.2);
    return PosLabelElement(
      id: PosLabelDesignPresets.newId(),
      type: PosLabelElementType.text,
      x: x,
      y: y,
      w: ww,
      h: hh,
      text: st.uppercase ? s.toUpperCase() : s,
      fontSize: pt(st.fontSize),
      bold: st.bold,
      align: al(st.align),
      maxLines: 1,
    );
  }

  for (final b in v2.blocks) {
    switch (b.type) {
      case PosPrintBlockType.text:
      case PosPrintBlockType.field:
        final s = b.type == PosPrintBlockType.field
            ? '${(b.label ?? '').isNotEmpty ? '${b.label}: ' : ''}{${b.field}}'
            : (b.text ?? '');
        final e = text(s, b.style, m, w - 2 * m);
        els.add(e);
        y += e.h;
      case PosPrintBlockType.pair:
        final l = text('{${b.leftField}}', b.style, m, (w - 2 * m) / 2);
        final r = text('{${b.rightField}}', b.rightStyle ?? b.style, m + (w - 2 * m) / 2, (w - 2 * m) / 2)
            .copyWith(align: PosLabelAlign.right);
        els.addAll([l, r]);
        y += math.max(l.h, r.h);
      case PosPrintBlockType.barcode:
        final hh = b.barcodeQr ? math.min(b.barcodeHeight / dotsPerMm, w * 0.5) : b.barcodeHeight / dotsPerMm + (b.barcodeShowText ? 3 : 0);
        els.add(PosLabelElement(
          id: PosLabelDesignPresets.newId(),
          type: b.barcodeQr ? PosLabelElementType.qr : PosLabelElementType.barcode,
          x: b.barcodeQr ? (w - hh) / 2 : m,
          y: y,
          w: b.barcodeQr ? hh : w - 2 * m,
          h: hh,
          text: (b.codeContent ?? '').isNotEmpty ? b.codeContent! : '{${b.field ?? 'Ma_Vach'}}',
          showText: b.barcodeShowText,
        ));
        y += hh + 0.5;
      case PosPrintBlockType.divider:
        els.add(PosLabelElement(
            id: PosLabelDesignPresets.newId(), type: PosLabelElementType.line, x: m, y: y, w: w - 2 * m, h: 1));
        y += 1;
      case PosPrintBlockType.spacer:
        y += b.height / dotsPerMm;
      case PosPrintBlockType.image:
        final iw = (w - 2 * m) * b.imageWidthPct / 100;
        els.add(PosLabelElement(
          id: PosLabelDesignPresets.newId(),
          type: PosLabelElementType.image,
          x: (w - iw) / 2,
          y: y,
          w: iw,
          h: iw * 0.5,
          imageData: b.imageData,
        ));
        y += iw * 0.5;
      default:
        break;
    }
  }
  // Dài hơn tem → co toạ độ dọc + cỡ chữ cho vừa.
  final total = y + 1;
  if (total > h) {
    final k = h / total;
    for (var i = 0; i < els.length; i++) {
      final e = els[i];
      els[i] = e.copyWith(y: e.y * k, h: e.h * k, fontSize: (e.fontSize * k * 10).roundToDouble() / 10);
    }
  }
  return PosLabelDesign(documentType: documentType, widthMm: w, heightMm: h, elements: els, name: v2.name);
}
