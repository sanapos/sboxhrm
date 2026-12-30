import 'package:barcode/barcode.dart';
import 'package:flutter/material.dart';

import '../../models/pos_print_template.dart';
import '../../models/pos_print_template_v2.dart';
import '../../utils/pos_print_template_compiler.dart';
import '../../utils/pos_print_template_renderer.dart';
import '../../utils/pos_sell_store_settings.dart';
import '../../utils/pos_thermal_bitmap.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Xem trước mẫu in V2 — cỡ chữ / tên cửa hàng khớp bill in nhiệt.
Widget buildPosPrintTemplatePreview(
  PosPrintTemplateV2 template, {
  int? selectedBlockIndex,
  ValueChanged<int>? onSelectBlock,
}) {
  return _PosPrintTemplatePreviewLive(
    template: template,
    selectedBlockIndex: selectedBlockIndex,
    onSelectBlock: onSelectBlock,
  );
}

class _PosPrintTemplatePreviewLive extends StatefulWidget {
  const _PosPrintTemplatePreviewLive({
    required this.template,
    this.selectedBlockIndex,
    this.onSelectBlock,
  });

  final PosPrintTemplateV2 template;
  final int? selectedBlockIndex;
  final ValueChanged<int>? onSelectBlock;

  @override
  State<_PosPrintTemplatePreviewLive> createState() =>
      _PosPrintTemplatePreviewLiveState();
}

class _PosPrintTemplatePreviewLiveState
    extends State<_PosPrintTemplatePreviewLive> {
  Map<String, String> _data = const {};

  @override
  void initState() {
    super.initState();
    _data = posPrintSampleData(documentType: widget.template.documentType);
    _loadStore();
  }

  @override
  void didUpdateWidget(covariant _PosPrintTemplatePreviewLive oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.template.documentType != widget.template.documentType) {
      _loadStore();
    }
  }

  Future<void> _loadStore() async {
    final s = await PosSellStoreSettings.load();
    if (!mounted) return;
    setState(() {
      _data = posPrintSampleData(
        documentType: widget.template.documentType,
        storeName: s.storeName,
        storeAddress: s.address,
        storePhone: s.phone,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final template = widget.template;
    final samples = posPrintSampleLines();
    final lines = template.documentType == PosPrintDocumentTypes.kitchenLabel
        ? samples.take(1).toList()
        : samples;
    final output = PosPrintTemplateCompiler.compile(
      template: template,
      data: _data,
      lineItems: lines,
      // Chỉ hiện QR khi mẫu có khối VietQR — URL mẫu để khối đó vẽ placeholder.
      vietQrImageUrl: 'sample',
    );
    if (output.steps.isEmpty) {
      return Center(child: Text(tr('Chưa có nội dung')));
    }

    final metrics = _PaperPreviewMetrics.of(template.paperSize, documentType: template.documentType);
    // Tem in 203 DPI dùng fontSize * 0.72 — preview phải cùng hệ số, không lấy K58=384.
    final scale = metrics.isLabel
        ? (3.78 / (203 / 25.4)) * 0.72
        : metrics.widthPx / PosPrintPaperSizes.thermalDots(template.paperSize);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = (constraints.maxWidth - 16).clamp(80.0, 2000.0);
        final fit = metrics.widthPx > maxW ? maxW / metrics.widthPx : 1.0;
        final paperW = metrics.widthPx * fit;
        final paperH = metrics.fixedHeightPx == null
            ? null
            : metrics.fixedHeightPx! * fit;
        final minH = metrics.minHeightPx * fit;

        final framed = template.frameStyle != PosPrintFrameStyle.none;
        final marginMm = framed ? template.frameMarginMm.clamp(0.5, 8.0) : 0.0;
        final insetMm = framed ? template.frameInsetMm.clamp(1.0, 12.0) : 0.0;
        final marginPx = marginMm * 3.78 * fit;
        final insetPx = insetMm * 3.78 * fit;
        final rounded = template.frameStyle == PosPrintFrameStyle.rounded;

        final innerContent = Padding(
          padding: EdgeInsets.symmetric(
            horizontal: metrics.isLabel ? 4 * fit : 6 * fit,
            vertical: metrics.isLabel ? 3 * fit : 8 * fit,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final step in output.steps)
                _PreviewStep(
                  step: step,
                  scale: scale * fit,
                  isLabel: metrics.isLabel,
                  selectedBlockIndex: widget.selectedBlockIndex,
                  onSelectBlock: widget.onSelectBlock,
                ),
            ],
          ),
        );
        final content = !framed
            ? innerContent
            : Padding(
                padding: EdgeInsets.all(marginPx.clamp(2.0, 28.0)),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.black, width: 1.6 * fit.clamp(0.7, 1.4)),
                    borderRadius: rounded
                        ? BorderRadius.circular((metrics.isLabel ? 7 : 4) * fit)
                        : BorderRadius.zero,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(insetPx.clamp(3.0, 32.0)),
                    child: innerContent,
                  ),
                ),
              );

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
          child: Column(
            children: [
              Text(
                tr(metrics.caption),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: SboxColors.slate800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                tr(metrics.sizeHint),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: SboxColors.slate600),
              ),
              if (template.documentType == PosPrintDocumentTypes.kitchenLabel)
                Text(
                  tr('1 sản phẩm / 1 tem'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: SboxColors.slate700),
                ),
              if (fit < 0.99) ...[
                const SizedBox(height: 2),
                Text(
                  tr('Thu nhỏ ${(fit * 100).round()}% để vừa màn hình'),
                  style: TextStyle(fontSize: 10, color: SboxColors.slate500),
                ),
              ],
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                decoration: BoxDecoration(
                  color: const Color(0xFFE7E2D8),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFC9C2B4)),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: paperW,
                      height: paperH,
                      constraints: paperH == null
                          ? BoxConstraints(minHeight: minH)
                          : null,
                      clipBehavior: Clip.hardEdge,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(
                          color: SboxColors.text,
                          width: metrics.isLabel ? 1.5 : 2,
                        ),
                        borderRadius: metrics.isLabel
                            ? BorderRadius.circular(6)
                            : BorderRadius.zero,
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x33000000),
                            blurRadius: 10,
                            offset: Offset(0, 3),
                          ),
                        ],
                      ),
                      child: paperH == null
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!metrics.isLabel) const _ThermalPerforation(),
                                content,
                              ],
                            )
                          : Stack(
                              children: [
                                Positioned.fill(
                                  child: SingleChildScrollView(
                                    physics: const NeverScrollableScrollPhysics(),
                                    child: content,
                                  ),
                                ),
                              ],
                            ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: paperW,
                      child: _MmRuler(
                        widthMm: metrics.widthMm,
                        heightMm: metrics.isLabel ? metrics.heightMm : null,
                      ),
                    ),
                    if (widget.selectedBlockIndex != null &&
                        !output.steps.any((s) =>
                            _stepSourceIndex(s) == widget.selectedBlockIndex))
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: SizedBox(
                          width: paperW,
                          child: Text(
                            tr(template.documentType ==
                                    PosPrintDocumentTypes.kitchenLabel
                                ? 'Khối đang chọn không in trên tem (đã gộp / ẩn). Chạm hàng vàng để chọn đúng khối.'
                                : 'Khối đang chọn không hiện trên xem trước (trống hoặc bị ẩn).'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: Colors.amber.shade900,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Tỉ lệ ~96 dpi (3.78 px/mm) — K80 80 mm và tem 50×30 / 40×30 đúng khổ đối chiếu.
class _PaperPreviewMetrics {
  const _PaperPreviewMetrics({
    required this.widthMm,
    required this.heightMm,
    required this.isLabel,
    required this.widthPx,
    this.fixedHeightPx,
    required this.minHeightPx,
    required this.caption,
    required this.sizeHint,
  });

  final double widthMm;
  final double heightMm;
  final bool isLabel;
  final double widthPx;
  final double? fixedHeightPx;
  final double minHeightPx;
  final String caption;
  final String sizeHint;

  factory _PaperPreviewMetrics.of(String paperSize, {String? documentType}) {
    const pxPerMm = 3.78;
    final wMm = PosPrintPaperSizes.widthMm(paperSize);
    final hMm = PosPrintPaperSizes.heightMm(paperSize);
    final isLabel = PosPrintPaperSizes.isLabelSize(paperSize);
    final isPage = paperSize == PosPrintPaperSizes.a4 ||
        paperSize == PosPrintPaperSizes.a5;
    // A4/A5 quá rộng nếu 1:1 — thu để vừa panel; K80/tem giữ tỉ lệ thật.
    final px = isPage ? 1.2 : pxPerMm;
    final short = PosPrintPaperSizes.shortLabel(paperSize);
    // Phiếu bếp / đặt hàng… khổ nhiệt: ghi đúng tên phiếu, không để «Hóa đơn K80» cho mọi loại.
    final docName = documentType == null || documentType == PosPrintDocumentTypes.saleInvoice
        ? null
        : PosPrintDocumentTypes.all[documentType];
    final thermal = paperSize == PosPrintPaperSizes.k80 || paperSize == PosPrintPaperSizes.k58;
    final caption = isLabel
        ? 'Tem $short mm'
        : thermal && docName != null
            ? '${tr(docName)} $short'
            : paperSize == PosPrintPaperSizes.k80
            ? 'Hóa đơn K80'
            : paperSize == PosPrintPaperSizes.k58
                ? 'Hóa đơn K58'
                : PosPrintPaperSizes.displayLabel(paperSize);
    final sizeHint = isLabel
        ? 'Khổ thật $short mm — khung đúng tỉ lệ tem in'
        : isPage
            ? 'Khổ ${wMm.toInt()}×${hMm.toInt()} mm (thu nhỏ trên màn hình)'
            : 'Khổ thật rộng ${wMm.toInt()} mm — khung bill nhiệt';
    return _PaperPreviewMetrics(
      widthMm: wMm,
      heightMm: hMm,
      isLabel: isLabel,
      widthPx: wMm * px,
      fixedHeightPx: isLabel ? hMm * px : null,
      minHeightPx: isLabel ? hMm * px : (isPage ? 80 : 90 * pxPerMm),
      caption: caption,
      sizeHint: sizeHint,
    );
  }
}

class _ThermalPerforation extends StatelessWidget {
  const _ThermalPerforation();

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      height: 8,
      width: double.infinity,
      child: CustomPaint(painter: _DashPainter()),
    );
  }
}

class _DashPainter extends CustomPainter {
  const _DashPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = SboxColors.slate400
      ..strokeWidth = 1;
    const dash = 4.0;
    const gap = 3.0;
    var x = 0.0;
    final y = size.height / 2;
    while (x < size.width) {
      canvas.drawLine(Offset(x, y), Offset((x + dash).clamp(0, size.width), y), paint);
      x += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _MmRuler extends StatelessWidget {
  const _MmRuler({required this.widthMm, this.heightMm});

  final double widthMm;
  final double? heightMm;

  @override
  Widget build(BuildContext context) {
    final h = heightMm;
    final label = h != null && h > 0
        ? '${widthMm.toInt()} × ${h.toInt()} mm'
        : '← ${widthMm.toInt()} mm →';
    return Row(
      children: [
        Container(width: 1, height: 10, color: SboxColors.textSecondary),
        Expanded(child: Container(height: 1, color: SboxColors.textSecondary)),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            tr(label),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: SboxColors.text,
            ),
          ),
        ),
        Expanded(child: Container(height: 1, color: SboxColors.textSecondary)),
        Container(width: 1, height: 10, color: SboxColors.textSecondary),
      ],
    );
  }
}

/// Bill nhiệt: font × (px khổ / thermalDots). Tem: đã gồm 0.72 × 203dpi → 96dpi.
double _previewFontSize(
  double printerFontSize,
  double scale, {
  bool isLabel = false,
}) =>
    (printerFontSize * scale).clamp(isLabel ? 5.0 : 8.0, isLabel ? 28.0 : 48.0);

int? _stepSourceIndex(Object step) {
  if (step is PosPrintCompiledLine) return step.sourceBlockIndex;
  if (step is PosPrintCompiledPair) return step.sourceBlockIndex;
  if (step is PosPrintCompiledSaleRow) return step.sourceBlockIndex;
  if (step is PosPrintCompiledQr) return step.sourceBlockIndex;
  if (step is PosPrintCompiledBarcode) return step.sourceBlockIndex;
  return null;
}

class _PreviewStep extends StatelessWidget {
  const _PreviewStep({
    required this.step,
    required this.scale,
    this.isLabel = false,
    this.selectedBlockIndex,
    this.onSelectBlock,
  });

  final Object step;
  final double scale;
  final bool isLabel;
  final int? selectedBlockIndex;
  final ValueChanged<int>? onSelectBlock;

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (step is PosPrintCompiledLine) {
      child = _PreviewLine(
        line: step as PosPrintCompiledLine,
        scale: scale,
        isLabel: isLabel,
      );
    } else if (step is PosPrintCompiledSaleRow) {
      child = _PreviewSaleRow(
        row: step as PosPrintCompiledSaleRow,
        scale: scale,
        isLabel: isLabel,
      );
    } else if (step is PosPrintCompiledPair) {
      child = _PreviewPair(
        pair: step as PosPrintCompiledPair,
        scale: scale,
        isLabel: isLabel,
      );
    } else if (step is PosPrintCompiledQr) {
      child = _PreviewQr(
        qr: step as PosPrintCompiledQr,
        scale: scale,
        isLabel: isLabel,
      );
    } else if (step is PosPrintCompiledBarcode) {
      child = _PreviewBarcode(
        barcode: step as PosPrintCompiledBarcode,
        scale: scale,
        isLabel: isLabel,
      );
    } else {
      return const SizedBox.shrink();
    }

    final src = _stepSourceIndex(step);
    final selected =
        selectedBlockIndex != null && src != null && src == selectedBlockIndex;
    // Giữ full khổ giấy — Stack/ColoredBox từng co hàng → căn giữa thành căn trái.
    child = SizedBox(width: double.infinity, child: child);
    if (selected) {
      child = DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFFFFF3BF),
          border: Border.all(color: SboxColors.warning, width: 1.2),
          borderRadius: BorderRadius.circular(3),
        ),
        child: child,
      );
    }
    if (onSelectBlock == null || src == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onSelectBlock!(src),
      child: child,
    );
  }
}

class _PreviewLine extends StatelessWidget {
  const _PreviewLine({
    required this.line,
    required this.scale,
    this.isLabel = false,
  });

  final PosPrintCompiledLine line;
  final double scale;
  final bool isLabel;

  @override
  Widget build(BuildContext context) {
    if (line.isDivider) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Container(
          width: double.infinity,
          height: 1.5,
          color: SboxColors.text,
        ),
      );
    }
    if (line.text.trim().isEmpty) {
      return const SizedBox(height: 6);
    }

    final align = line.center
        ? TextAlign.center
        : line.right
            ? TextAlign.right
            : TextAlign.left;

    final style = TextStyle(
      fontSize: _previewFontSize(line.fontSize, scale, isLabel: isLabel),
      fontWeight: line.bold ? FontWeight.w700 : FontWeight.w400,
      height: 1.15,
      color: Colors.black,
    );
    return _itemBox(
      line.cell,
      scale,
      style,
      SizedBox(width: double.infinity, child: Text(tr(line.text), textAlign: align, style: style)),
    );
  }
}

/// Một dòng của bảng món: cột số thứ tự, khoảng giãn và nét kẻ. [cell] null = dòng thường.
Widget _itemBox(PosReceiptItemCell? cell, double scale, TextStyle style, Widget child) {
  if (cell == null) {
    return Padding(padding: const EdgeInsets.symmetric(vertical: 1), child: child);
  }
  const line = BorderSide(color: SboxColors.slate400, width: .8);
  return Container(
    padding: EdgeInsets.fromLTRB(
      cell.grid ? 3 : 0,
      1 + cell.padTop * scale,
      cell.grid ? 3 : 0,
      1 + cell.padBottom * scale,
    ),
    decoration: BoxDecoration(
      border: Border(
        top: cell.top ? line : BorderSide.none,
        bottom: cell.bottom ? line : BorderSide.none,
        left: cell.grid ? line : BorderSide.none,
        right: cell.grid ? line : BorderSide.none,
      ),
    ),
    child: cell.noChars <= 0
        ? child
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: cell.noChars * (style.fontSize ?? 12) * .55, child: Text(cell.no ?? '', style: style)),
              Expanded(child: child),
            ],
          ),
  );
}

class _PreviewSaleRow extends StatelessWidget {
  const _PreviewSaleRow({
    required this.row,
    required this.scale,
    this.isLabel = false,
  });

  final PosPrintCompiledSaleRow row;
  final double scale;
  final bool isLabel;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: _previewFontSize(row.fontSize, scale, isLabel: isLabel),
      fontWeight: row.bold ? FontWeight.w700 : FontWeight.w400,
      height: 1.15,
      color: Colors.black,
    );
    if (row.nameOnly) {
      return _itemBox(row.cell, scale, style, Text(trLabel(row.name), style: style));
    }
    if (row.showQty && !row.showPrice && !row.showTotal) {
      return _itemBox(
        row.cell,
        scale,
        style,
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(flex: 3, child: Text(trLabel(row.name), style: style)),
            const SizedBox(width: 6),
            Expanded(
              flex: 1,
              child: Text(tr(row.qty), style: style, textAlign: TextAlign.right),
            ),
          ],
        ),
      );
    }
    return _itemBox(
      row.cell,
      scale,
      style,
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 6, child: Text(trLabel(row.name), style: style)),
          if (row.showQty)
            SizedBox(
              width: 36,
              child: Text(tr(row.qty), style: style, textAlign: TextAlign.right),
            ),
          if (row.showPrice)
            SizedBox(
              width: 48,
              child: Text(tr(row.price), style: style, textAlign: TextAlign.right),
            ),
          if (row.showTotal)
            SizedBox(
              width: 52,
              child: Text(tr(row.total), style: style, textAlign: TextAlign.right),
            ),
        ],
      ),
    );
  }
}

class _PreviewPair extends StatelessWidget {
  const _PreviewPair({
    required this.pair,
    required this.scale,
    this.isLabel = false,
  });

  final PosPrintCompiledPair pair;
  final double scale;
  final bool isLabel;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontSize: _previewFontSize(pair.fontSize, scale, isLabel: isLabel),
      fontWeight: pair.bold ? FontWeight.w700 : FontWeight.w400,
      height: 1.15,
      color: Colors.black,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(tr(pair.left), style: style)),
          const SizedBox(width: 6),
          Text(tr(pair.right), style: style, textAlign: TextAlign.right),
        ],
      ),
    );
  }
}

class _PreviewQr extends StatelessWidget {
  const _PreviewQr({
    required this.qr,
    required this.scale,
    this.isLabel = false,
  });

  final PosPrintCompiledQr qr;
  final double scale;
  final bool isLabel;

  @override
  Widget build(BuildContext context) {
    final captionStyle = TextStyle(
      fontSize: _previewFontSize(22, scale, isLabel: isLabel),
      fontWeight: FontWeight.w600,
      color: Colors.black,
    );
    final size = (qr.size * scale).clamp(72.0, 160.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: [
          if (qr.title != null && qr.title!.trim().isNotEmpty)
            Text(tr(qr.title!.trim()), textAlign: TextAlign.center, style: captionStyle),
          Container(
            width: size,
            height: size,
            margin: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              border: Border.all(color: SboxColors.slate400),
              color: SboxColors.slate100,
            ),
            child: const Icon(Icons.qr_code_2, size: 48, color: SboxColors.textSecondary),
          ),
          if (qr.caption.trim().isNotEmpty)
            Text(tr(qr.caption.trim()), textAlign: TextAlign.center, style: captionStyle),
          if (qr.amountText != null && qr.amountText!.trim().isNotEmpty)
            Text(tr('${qr.amountText!.trim()} đ'),
              textAlign: TextAlign.center,
              style: captionStyle.copyWith(fontWeight: FontWeight.w700),
            ),
        ],
      ),
    );
  }
}

class _PreviewBarcode extends StatelessWidget {
  const _PreviewBarcode({
    required this.barcode,
    required this.scale,
    this.isLabel = false,
  });

  final PosPrintCompiledBarcode barcode;
  final double scale;
  final bool isLabel;

  @override
  Widget build(BuildContext context) {
    final h = (barcode.height * scale).clamp(isLabel ? 16.0 : 28.0, isLabel ? 48.0 : 72.0);
    if (barcode.qr) {
      final side = (barcode.height * 1.6 * scale).clamp(36.0, isLabel ? 96.0 : 140.0);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            SizedBox(
              width: side,
              height: side,
              child: CustomPaint(painter: _PreviewQrPainter(barcode.data)),
            ),
            if (barcode.showText)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  barcode.data,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: _previewFontSize(14, scale, isLabel: isLabel)),
                ),
              ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: [
          Container(
            height: h,
            width: double.infinity,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.all(color: SboxColors.slate400),
              color: SboxColors.slate50,
            ),
            child: Text(
              tr('|||| ${barcode.data} ||||'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: _previewFontSize(18, scale, isLabel: isLabel),
                letterSpacing: 1.2,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (barcode.showText)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                tr(barcode.data),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: _previewFontSize(18, scale, isLabel: isLabel),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PreviewQrPainter extends CustomPainter {
  _PreviewQrPainter(this.data);
  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    try {
      final els = Barcode.qrCode().make(data, width: size.width, height: size.height, drawText: false);
      final p = Paint()..color = Colors.black;
      for (final e in els) {
        if (e is BarcodeBar && e.black) {
          canvas.drawRect(Rect.fromLTWH(e.left, e.top, e.width, e.height), p);
        }
      }
    } catch (_) {}
  }

  @override
  bool shouldRepaint(covariant _PreviewQrPainter old) => old.data != data;
}
