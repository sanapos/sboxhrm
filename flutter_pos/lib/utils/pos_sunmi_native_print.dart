import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:sbox_pos/shims/sunmi_api_shim.dart';

import '../models/pos_print_template_v2.dart' show PosPrintFrameStyle;
import '../models/pos_sale_order.dart';
import 'pos_print_template_compiler.dart';
import 'pos_printer_transport.dart';
import 'pos_receipt_layout.dart';
import 'pos_receipt_money.dart';
import 'pos_table_label.dart';
import 'pos_topping_format.dart';
import 'pos_thermal_bitmap.dart';
import 'pos_thermal_printer_settings.dart';

/// Layout hóa đơn theo khổ giấy — cột vừa khổ, không dư khoảng trống.
class _SunmiReceiptLayout {
  const _SunmiReceiptLayout._({
    required this.k58,
    required this.chars,
    required this.titleSize,
    required this.bodySize,
    required this.smallSize,
    required this.totalSize,
    required this.colLeft,
    required this.colRight,
    required this.itemLeft,
    required this.itemRight,
  });

  factory _SunmiReceiptLayout.fromMm(int paperWidthMm) {
    final k58 = paperWidthMm <= 58;
    if (k58) {
      // K58: chữ vừa khổ, khỏi vỡ cột.
      return const _SunmiReceiptLayout._(
        k58: true,
        chars: 32,
        titleSize: 32,
        bodySize: 20,
        smallSize: 18,
        totalSize: 26,
        colLeft: 20,
        colRight: 12,
        itemLeft: 20,
        itemRight: 12,
      );
    }
    return const _SunmiReceiptLayout._(
      k58: false,
      chars: 48,
      titleSize: 44,
      bodySize: 30,
      smallSize: 24,
      totalSize: 38,
      colLeft: 30,
      colRight: 18,
      itemLeft: 32,
      itemRight: 16,
    );
  }

  final bool k58;
  final int chars;
  final int titleSize;
  final int bodySize;
  final int smallSize;
  final int totalSize;
  final int colLeft;
  final int colRight;
  final int itemLeft;
  final int itemRight;

  String get dash => List.filled(chars, '-').join();
  String get equals => List.filled(chars, '=').join();
}

/// In hóa đơn Sunmi — mẫu K58/K80 rõ hàng, đậm tổng, đẩy giấy đủ sau in.
class PosSunmiNativePrint {
  static final _money = NumberFormat('#,##0', 'vi_VN');
  static final _qty = NumberFormat('#,##0.##', 'vi_VN');
  static final _date = DateFormat('dd/MM/yyyy HH:mm');

  static String _fmtTimedMinutes(int minutes) {
    if (minutes <= 0) return '0p';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h > 0 && m > 0) return '${h}h${m.toString().padLeft(2, '0')}';
    if (h > 0) return '${h}h';
    return '${m}p';
  }

  /// Mọi lệnh in gốc chạy tuần tự trên cùng hàng đợi với ESC/POS thô tới máy
  /// Sunmi ([PosPrinterTransport.sunmiPortKey]). Bộ đệm tĩnh [_handheldEscAcc] /
  /// [_slipBatch] chỉ an toàn khi không có hai phiếu chạy song song — gửi bếp
  /// (unawaited) rồi thanh toán ngay, hay Agent nhận phiếu lúc đang in hóa đơn.
  ///
  /// KHÔNG đặt timeout ở đây: `.timeout` chỉ trả false sớm còn thân hàm vẫn in tiếp → hàng đợi
  /// nhả khi phiếu cũ chưa xong (trộn bộ đệm tĩnh), bên gọi tưởng «chưa in» rồi in dự phòng (2 phiếu).
  static Future<bool> _locked(Future<bool> Function() body) =>
      PosPrinterTransport.runOnPort(PosPrinterTransport.sunmiPortKey, body);

  /// Tôn trọng số dòng đã chỉnh (0 = không đẩy thêm).
  static const _maxFeed = 40;

  static Future<bool> printSaleOrder(
    PosSaleOrder order, {
    required PosThermalPrinterSettings settings,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    bool mergeSameItems = true,
    int copies = 1,
    bool warehouseSlip = false,
    String? slipTitle,
    String? documentTitle,
    List<PosSaleOrderLine>? linesOverride,
    double vatAmount = 0,
    bool vatIncludedInPrice = true,
    double vatRate = 0,
  }) => _locked(() async {
    if (kIsWeb || !settings.enabled) return false;
    if (!await PosPrinterTransport.isSunmiDevice()) return false;

    try {
      final bound = await PosPrinterTransport.ensureSunmiBound();
      if (!bound) return false;

      final layout = _SunmiReceiptLayout.fromMm(await _paperMm(settings.paperWidthMm));
      final raw = linesOverride ?? order.lines;
      final lines = mergeSameItems ? mergePosSaleLines(raw) : raw;
      final titleOverride = slipTitle ?? documentTitle;
      final feed = _resolveFeed(settings.resolvedFeedBeforeCut);
      final double effectiveVat = vatAmount > 0
          ? vatAmount
          : (vatIncludedInPrice ? 0.0 : order.vatAmount);
      for (var c = 0; c < copies.clamp(1, 10); c++) {
        final ok = await _printOne(
          order: order,
          lines: lines,
          layout: layout,
          storeName: storeName,
          storeAddress: storeAddress,
          storePhone: storePhone,
          feedLines: feed,
          warehouseSlip: warehouseSlip,
          slipTitle: titleOverride,
          documentTitle: documentTitle,
          vatAmount: effectiveVat,
          vatRate: vatRate,
        );
        if (!ok) return false;
      }
      return true;
    } catch (e) {
      debugPrint('Sunmi native sale print failed: $e');
      return false;
    }
  });

  static int _resolveFeed(int configured, {int min = 0}) {
    if (configured <= 0) return 0;
    final n = configured.clamp(0, _maxFeed);
    return n < min ? min : n;
  }

  /// Khổ in thật: máy cầm tay không dao (V2s…) chỉ có đầu in 58 mm, dù cài đặt để K80.
  static Future<int> _paperMm(int configured) async =>
      await PosPrinterTransport.sunmiHasAutoCutter() ? configured : 58;

  /// Khổ giấy máy in tích hợp của chính máy này sẽ dùng — màn báo cáo chọn mẫu xem trước cho khớp giấy.
  static Future<int> effectivePaperMm(int configured) => _paperMm(configured);

  static Future<void> _feedPaper(int lines) async {
    await PosPrinterTransport.finishSunmiSlip(feedLines: lines);
  }

  /// Báo cáo dạng dòng chữ (tổng kết cuối ngày, v.v.) — UTF-8 native.

  /// Phiếu bếp/hủy — ảnh 576 điểm (T1 cắt printRow 22+8).
  static Future<bool> printKitchenSlip({
    required String tableName,
    required bool isCancel,
    required List<({String name, String qty, String? unit, String? note})> lines,
    required String senderName,
    required String orderNo,
    required DateTime sentAt,
    required PosThermalPrinterSettings settings,
  }) => _locked(() async {
    if (kIsWeb || !settings.enabled) return false;
    if (!await PosPrinterTransport.isSunmiDevice()) return false;
    if (lines.isEmpty) return false;

    try {
      final bound = await PosPrinterTransport.ensureSunmiBound();
      if (!bound) return false;

      final layout = _SunmiReceiptLayout.fromMm(await _paperMm(settings.paperWidthMm));
      final feed = _resolveFeed(settings.resolvedFeedBeforeCut);
      final date = DateFormat('dd/MM/yyyy HH:mm').format(sentAt);
      final img = <PosReceiptImageLine>[
        PosReceiptImageLine(
          text: tableName.trim().isEmpty ? 'Bàn' : tableName.trim(),
          fontSize: 26,
          bold: true,
          center: true,
        ),
        PosReceiptImageLine(
          text: isCancel ? '*** PHIẾU HỦY ***' : '*** BÁO CHẾ BIẾN ***',
          fontSize: 24,
          bold: true,
          center: true,
        ),
        PosReceiptImageLine(
          text: 'Mã HĐ: ${orderNo.isEmpty ? '-' : PosReceiptLayout.formatSaleInvoiceNo(orderNo)}',
          fontSize: 20,
          bold: true,
        ),
        PosReceiptImageLine(
          text: 'NV: $senderName',
          fontSize: 20,
          bold: true,
        ),
        PosReceiptImageLine(
          text: 'Gọi lúc: $date',
          fontSize: 20,
          bold: true,
        ),
        const PosReceiptImageLine(text: '', isDivider: true),
        const PosReceiptImageLine(
          text: 'Tên hàng',
          rightText: '',
          rightSlotFrac: 0.20,
          fontSize: 20,
          bold: true,
        ),
        const PosReceiptImageLine(text: '', isDivider: true),
      ];
      for (var i = 0; i < lines.length; i++) {
        final l = lines[i];
        final u = (l.unit ?? '').trim();
        final right = u.isEmpty ? l.qty : '${l.qty} $u';
        img.add(PosReceiptImageLine(
          text: '${i + 1}. ${l.name}',
          rightText: right,
          rightSlotFrac: 0.20,
          fontSize: 22,
          bold: true,
        ));
        final note = (l.note ?? '').trim();
        if (note.isNotEmpty) {
          for (final raw in note.split(RegExp(r'[\r\n]+'))) {
            final part = raw.trim();
            if (part.isEmpty) continue;
            final topping = posNoteIsSubLine(part);
            img.add(PosReceiptImageLine(
              text: topping ? '  $part' : '  * $part',
              fontSize: 14,
              bold: false,
            ));
          }
        }
      }
      img.add(const PosReceiptImageLine(text: '', isDivider: true));
      await _printImageLines(layout, img, trailingFeedLines: feed);
      await _feedPaper(feed);
      return PosPrinterTransport.verifySunmiAfterPrint();
    } catch (e) {
      debugPrint('Sunmi kitchen slip failed: $e');
      return false;
    }
  });

  static Future<bool> printTextReport({
    required String title,
    required List<String> lines,
    required PosThermalPrinterSettings settings,
    String? footer,
    int copies = 1,
  }) => _locked(() async {
    if (kIsWeb || !settings.enabled) return false;
    if (!await PosPrinterTransport.isSunmiDevice()) return false;

    try {
      final bound = await PosPrinterTransport.ensureSunmiBound();
      if (!bound) return false;

      final layout = _SunmiReceiptLayout.fromMm(await _paperMm(settings.paperWidthMm));
      final feed = _resolveFeed(settings.resolvedFeedBeforeCut);
      for (var c = 0; c < copies.clamp(1, 10); c++) {
        _beginSlipBatch();
        await _center(title, size: layout.titleSize, bold: true);
        await _rule(layout);
        for (final raw in lines) {
          final line = raw.trimRight();
          if (line.isEmpty) {
            _slipBatch?.add(const PosReceiptImageLine(text: ''));
            continue;
          }
          if (line.replaceAll(RegExp(r'[─\-═=]'), '').trim().isEmpty) {
            await _rule(layout);
            continue;
          }
          if (line.contains('──') || line.startsWith('--')) {
            final label =
                line.replaceAll(RegExp(r'[─\-═=\s]+'), ' ').trim();
            if (label.isEmpty) {
              await _rule(layout);
            } else {
              await _center(label, size: layout.smallSize, bold: true);
            }
            continue;
          }
          await _left(line, size: layout.bodySize);
        }
        if (footer != null && footer.trim().isNotEmpty) {
          await _rule(layout);
          await _center(footer.trim(), size: layout.smallSize);
        }
        await _commitSlipBatch(layout, feedLines: feed);
        await PosPrinterTransport.finishSunmiSlip(feedLines: feed);
      }
      return true;
    } catch (e) {
      debugPrint('Sunmi native text report failed: $e');
      return false;
    }
  });

  /// Phiếu chữ dạng ảnh (tổng kết cuối ngày / ca) — cùng mẫu với máy in ngoài
  /// ([PosThermalPrinterService.buildTextImageLines]). [buildLines] nhận khổ giấy thật của máy.
  static Future<bool> printTextSlip({
    required Future<List<PosReceiptImageLine>> Function(int paperWidthMm) buildLines,
    required PosThermalPrinterSettings settings,
    int copies = 1,
  }) => _locked(() async {
    if (kIsWeb || !settings.enabled) return false;
    if (!await PosPrinterTransport.isSunmiDevice()) return false;

    try {
      final bound = await PosPrinterTransport.ensureSunmiBound();
      if (!bound) return false;

      final paperMm = await _paperMm(settings.paperWidthMm);
      final layout = _SunmiReceiptLayout.fromMm(paperMm);
      final feed = _resolveFeed(settings.resolvedFeedBeforeCut);
      final lines = await buildLines(paperMm);
      for (var c = 0; c < copies.clamp(1, 10); c++) {
        await _printImageLines(layout, lines, trailingFeedLines: feed);
        await _feedPaper(feed);
      }
      return PosPrinterTransport.verifySunmiAfterPrint();
    } catch (e) {
      debugPrint('Sunmi text slip failed: $e');
      return false;
    }
  });

  static Future<bool> printCompiled({
    required PosPrintCompiledOutput output,
    required PosThermalPrinterSettings settings,
    int copies = 1,
    bool kitchenFeed = false,
  }) => _locked(() async {
    if (kIsWeb || !settings.enabled) return false;
    if (!await PosPrinterTransport.isSunmiDevice()) return false;
    try {
      final bound = await PosPrinterTransport.ensureSunmiBound();
      if (!bound) return false;
      final handheld = !await PosPrinterTransport.sunmiHasAutoCutter();
      // Máy cầm tay (V2s…) chỉ có đầu in 58 mm: khổ K80 mặc định dựng ảnh 576 điểm → cắt mép phải.
      // In thử đã ép 58 mm; hóa đơn thật phải cùng khổ.
      final paperMm = handheld ? 58 : settings.paperWidthMm;
      final layout = _SunmiReceiptLayout.fromMm(paperMm);
      final feed = _resolveFeed(settings.resolvedFeedBeforeCut);
      final dots = PosThermalBitmapEncoder.paperDots(paperMm);
      for (var c = 0; c < copies.clamp(1, 10); c++) {
        final batch = <PosReceiptImageLine>[];
        _handheldEscAcc = handheld ? <int>[] : null;
        _handheldAccDots = dots;
        Future<void> flushBatch() async {
          if (batch.isEmpty) return;
          final lines = List<PosReceiptImageLine>.from(batch);
          batch.clear();
          await _emitCompiledLines(lines, output, paperMm: paperMm, dots: dots);
        }

        try {
          for (final step in output.steps) {
            if (step is PosPrintCompiledQr) {
              await flushBatch();
              await _printCompiledQr(step, layout);
              continue;
            }
            if (step is PosPrintCompiledBarcode) {
              await flushBatch();
              await _flushHandheldAccNow();
              await _printCompiledBarcode(step);
              continue;
            }
            final img = compiledStepToImageLine(step);
            if (img != null) batch.add(img);
          }
          await flushBatch();
          if (handheld) {
            await _commitHandheldAcc(feedLines: feed, paperDots: dots);
          } else {
            await PosPrinterTransport.finishSunmiSlip(feedLines: feed);
          }
        } finally {
          _handheldEscAcc = null;
        }
      }
      return PosPrinterTransport.verifySunmiAfterPrint();
    } catch (e) {
      debugPrint('Sunmi compiled print failed: $e');
      return false;
    }
  });

  static Future<bool> printTest({
    String storeLabel = 'SBOX POS',
    int feedLines = 14,
    int paperWidthMm = 58,
  }) => _locked(() async {
    if (kIsWeb || !await PosPrinterTransport.isSunmiDevice()) return false;
    PosPrinterTransport.lastSunmiError = null;
    try {
      final bound = await PosPrinterTransport.ensureSunmiBound();
      if (!bound) return false;
      final handheld = !await PosPrinterTransport.sunmiHasAutoCutter();
      final layout = _SunmiReceiptLayout.fromMm(handheld ? 58 : paperWidthMm);
      debugPrint(
        'Sunmi testPrint handheld=$handheld feed=$feedLines '
        'mm=${handheld ? 58 : paperWidthMm}',
      );
      // Một ảnh duy nhất — V2s printImage từng dòng sẽ đẩy đuôi trắng rất dài.
      await _printImageLines(layout, [
        _imgCenter(storeLabel, layout.titleSize),
        _imgCenter(
          layout.k58 ? 'Mẫu in thử K58' : 'Mẫu in thử K80',
          layout.bodySize,
        ),
        _imgDiv(),
        _imgCenter('Tiếng Việt: ĂÂÊÔƠƯ Đ', layout.bodySize),
        _imgSale(layout, name: 'Tên hàng', qty: 'SL', price: 'Đ.giá', total: 'T.tiền', header: true),
        _imgSale(layout, name: 'Món thử', qty: '1', price: '2.850.000', total: '2.850.000'),
        _imgDiv(),
        _imgPair(layout, 'TỔNG CỘNG', '125.000 đ', bold: true),
        _imgDiv(),
      ], trailingFeedLines: _resolveFeed(feedLines));
      await _feedPaper(_resolveFeed(feedLines));
      // Hết giấy / mở nắp: dịch vụ in vẫn nhận lệnh → phải đọc trạng thái mới biết.
      return PosPrinterTransport.verifySunmiAfterPrint();
    } catch (e) {
      debugPrint('Sunmi native test print failed: $e');
      return false;
    }
  });

  static Future<bool> _printOne({
    required PosSaleOrder order,
    required List<PosSaleOrderLine> lines,
    required _SunmiReceiptLayout layout,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    required int feedLines,
    bool warehouseSlip = false,
    String? slipTitle,
    String? documentTitle,
    double vatAmount = 0,
    double vatRate = 0,
  }) async {
    final saleDate =
        order.saleDate?.toLocal() ?? order.createdAt?.toLocal() ?? DateTime.now();

    final shop = storeName?.trim().isNotEmpty == true
        ? storeName!.trim()
        : 'CỬA HÀNG';
    _beginSlipBatch();
    await _center(shop, size: layout.titleSize, bold: true);
    if (storeAddress != null && storeAddress.trim().isNotEmpty) {
      await _center('DC: ${storeAddress.trim()}', size: layout.smallSize, bold: true);
    }
    if (storePhone != null && storePhone.trim().isNotEmpty) {
      await _center('SDT: ${storePhone.trim()}', size: layout.smallSize, bold: true);
    }

    final titleOverride = (documentTitle ?? slipTitle)?.trim();
    final isProvisional =
        (titleOverride ?? '').toUpperCase().contains('TẠM');
    if (warehouseSlip) {
      final title = (slipTitle != null && slipTitle.trim().isNotEmpty)
          ? slipTitle.trim()
          : 'PHIẾU XUẤT KHO';
      await _center(title, size: layout.titleSize - 2, bold: true);
    } else {
      final isReprint = order.printCount > 1 && !isProvisional;
      // Cùng layout HĐ bán — tạm tính chỉ đổi tiêu đề + dòng cảnh báo (không đổi cỡ/màu cột).
      await _center(
        (titleOverride != null && titleOverride.isNotEmpty)
            ? titleOverride
            : (isReprint ? 'HÓA ĐƠN BÁN HÀNG — IN LẠI' : 'HÓA ĐƠN BÁN HÀNG'),
        size: layout.titleSize - 2,
        bold: true,
      );
      if (isProvisional) {
        await _center(
          '*** CHƯA THANH TOÁN ***',
          size: layout.smallSize,
          bold: true,
        );
      } else if ((titleOverride == null || titleOverride.isEmpty) && isReprint) {
        await _center(
          '*** BẢN IN LẠI — Lần in thứ ${order.printCount} ***',
          size: layout.smallSize,
          bold: true,
        );
      }
    }

    if ((order.returnSlipNo ?? '').trim().isNotEmpty) {
      await _left('Số phiếu trả: ${order.returnSlipNo!.trim()}', size: layout.bodySize, bold: true);
    }
    await _left(
      'Số HĐ: ${order.orderNo.isEmpty ? '-' : PosReceiptLayout.formatSaleInvoiceNo(order.orderNo)}',
      size: layout.bodySize,
      bold: true,
    );
    final tableLine = formatPosTableOneLine(
      areaName: order.serviceAreaName,
      tableName: order.serviceResourceName ?? order.serviceResourceCode,
    );
    if (tableLine.isNotEmpty) {
      await _left(tableLine, size: layout.bodySize, bold: true);
    }
    await _left(
      'Ngày: ${DateFormat('dd/MM/yyyy HH:mm').format(saleDate)}',
      size: layout.bodySize,
      bold: true,
    );
    final inAt = order.serviceStartedAt?.toLocal();
    if (inAt != null) {
      await _left('Giờ vào: ${_date.format(inAt)}',
          size: layout.bodySize, bold: true);
    }
    // Tạm tính: không in Giờ ra giả; chỉ in khi đã đóng phiên / thanh toán.
    final outAt = order.serviceEndedAt?.toLocal();
    if (outAt != null && !warehouseSlip && !isProvisional) {
      await _left('Giờ ra: ${_date.format(outAt)}',
          size: layout.bodySize, bold: true);
    }
    final timedDuration = order.lines
        .map((l) => l.durationMinutes)
        .whereType<int>()
        .fold<int?>(null, (a, b) => a == null ? b : (a > b ? a : b));
    final timedBillable = order.lines
        .map((l) => l.billableMinutes)
        .whereType<int>()
        .fold<int?>(null, (a, b) => a == null ? b : (a > b ? a : b));
    if (timedDuration != null || timedBillable != null || inAt != null) {
      final wall = (inAt != null)
          ? (() {
              final end = outAt ?? DateTime.now();
              final m = end.difference(inAt).inMinutes;
              return m < 0 ? 0 : m;
            })()
          : timedDuration;
      final bill = timedBillable ?? wall;
      if (wall != null && wall > 0) {
        final wallLabel = _fmtTimedMinutes(wall);
        if (bill != null && bill != wall) {
          await _left(
            'Thời lượng: $wallLabel (tính ${_fmtTimedMinutes(bill)})',
            size: layout.bodySize,
            bold: true,
          );
        } else {
          await _left('Thời lượng: $wallLabel',
              size: layout.bodySize, bold: true);
        }
      } else if (bill != null && bill > 0) {
        await _left('Thời lượng tính: ${_fmtTimedMinutes(bill)}',
            size: layout.bodySize, bold: true);
      }
    }
    await _left(
      'KH: ${order.customerName ?? 'Khách lẻ'}',
      size: layout.bodySize,
      bold: true,
    );
    if (order.soldBy != null && order.soldBy!.trim().isNotEmpty) {
      final nv = order.soldBy!.trim();
      // Không in tên thiết bị lên phiếu.
      final looksDevice = nv.toUpperCase().contains('SUNMI') ||
          nv.toUpperCase().contains('V2S') ||
          nv.toUpperCase().contains('_GL');
      if (!looksDevice) {
        await _left('Thu ngân: $nv', size: layout.bodySize, bold: true);
      }
    }
    await _rule(layout);

    await _saleItemRow(
      layout,
      name: 'Tên hàng',
      qty: 'SL',
      price: 'Đ.giá',
      total: 'T.T',
      header: true,
    );
    // Đánh số, kẻ mảnh, giãn dòng như hóa đơn in theo mẫu.
    void asItem(int index, int from) {
      final batch = _slipBatch;
      if (batch == null) return;
      PosThermalBitmapEncoder.applyStandardItemCells(batch, from,
          index: index, count: lines.length, k58: layout.k58);
    }

    asItem(0, (_slipBatch?.length ?? 1) - 1);

    String moneyCell(double v) => layout.k58
        ? PosReceiptLayout.moneyItemCompact(v)
        : PosReceiptLayout.moneyItem(v);

    for (final (n, line) in lines.indexed) {
      final at = _slipBatch?.length ?? 0;
      final saleUnit = line.qty > 0 ? line.lineTotal / line.qty : line.unitPrice;
      final unitPrice =
          line.discountAmount > 0 ? saleUnit : line.unitPrice;
      final name = line.productName.trim().isEmpty ? 'Món' : line.productName.trim();
      await _saleItemRow(
        layout,
        name: name,
        qty: line.timedQtyLabel ?? _qty.format(line.qty),
        price: moneyCell(unitPrice),
        total: moneyCell(line.lineTotal),
      );
      if (line.discountAmount > 0) {
        await _left('  ~${moneyCell(line.unitPrice)}', size: layout.smallSize);
      }
      if (line.isTimedLine) await _left(' * ${line.timedNote(moneyCell)}', size: layout.smallSize);
      final note = posToppingNoteFromSaleLine(line, withPrice: true);
      if (note.isNotEmpty) {
        for (final part in note.split('\n')) {
          final t = part.trim();
          if (t.isEmpty) continue;
          await _left(posNoteIsSubLine(t) ? '  $t' : ' * $t', size: layout.smallSize);
        }
      }
      asItem(n + 1, at);
    }

    await _rule(layout);

    final linesTotal = lines.fold<double>(0, (s, l) => s + l.lineTotal);
    final receiptTotal = warehouseSlip ? linesTotal : order.total;
    final hangTotal = warehouseSlip
        ? linesTotal
        : (order.subTotal > 0 ? order.subTotal : linesTotal);

    // Hóa đơn: tiền hàng gốc rồi từng khoản giảm trừ (trước đây chỉ 1 dòng chiết khấu → không cộng ra tổng khi có
    // giảm dòng + giảm đơn / voucher / điểm / đã trả hàng).
    final m = warehouseSlip ? null : PosReceiptMoney.of(order);
    await _pair(layout, 'Tổng tiền hàng:', _money.format(m?.goods ?? hangTotal));
    if (m != null) {
      for (final (label, v) in [
        ('Giảm giá dòng:', m.lineDiscount),
        ('Chiết khấu:', m.orderDiscount),
        ('Voucher:', m.voucher),
        ('Đổi điểm:', m.points),
      ]) {
        if (v >= 0.5) await _pair(layout, label, _money.format(v));
      }
    }
    if (!warehouseSlip && vatAmount > 0) {
      final vatLabel = vatRate > 0
          ? 'VAT (${vatRate.toStringAsFixed(vatRate % 1 == 0 ? 0 : 1)}%):'
          : 'VAT:';
      await _pair(layout, vatLabel, _money.format(vatAmount));
    }
    if (m != null && m.returned >= 0.5) {
      await _pair(layout, 'Đã trả hàng:', _money.format(m.returned));
    }
    await _pair(
      layout,
      'TỔNG CỘNG:',
      _money.format(receiptTotal),
      bold: true,
    );

    if (warehouseSlip) {
      if (order.note != null && order.note!.trim().isNotEmpty) {
        await _left('Ghi chú: ${order.note!.trim()}', size: layout.smallSize);
      }
      await _commitSlipBatch(layout, feedLines: feedLines);
      await _feedPaper(feedLines);
      return PosPrinterTransport.verifySunmiAfterPrint();
    }

    await _pair(layout, 'Thanh toán:', _money.format(order.paidAmount));
    if (order.cashTendered > 0) {
      await _pair(layout, 'Khách đưa:', _money.format(order.cashTendered));
    }
    if (order.changeAmount >= 0.5) {
      await _pair(layout, 'Tiền thừa:', _money.format(order.changeAmount));
    }
    if (order.hasRecordedDebt) {
      await _pair(
        layout,
        'Còn nợ:',
        _money.format(order.balanceDue),
        bold: true,
      );
    }
    if (order.note != null && order.note!.trim().isNotEmpty) {
      await _left('Ghi chú: ${order.note!.trim()}', size: layout.smallSize);
    }
    await _rule(layout);
    await _center('Cảm ơn quý khách!', size: layout.bodySize, bold: true);

    await _commitSlipBatch(layout, feedLines: feedLines);
    await _feedPaper(feedLines);
    return PosPrinterTransport.verifySunmiAfterPrint();
  }

  static Future<void> _printCompiledQr(
    PosPrintCompiledQr qr,
    _SunmiReceiptLayout layout,
  ) async {
    if (qr.title != null && qr.title!.trim().isNotEmpty) {
      await _center(qr.title!.trim(), size: layout.smallSize, bold: true);
    }
    final dots = layout.k58 ? 384 : 576;
    final png = await PosThermalBitmapEncoder.qrCenteredOnPaper(
      qr.imageUrl,
      paperDots: dots,
    );
    if (png != null) {
      await _emitSunmiPng(png);
    }
    if (qr.caption.trim().isNotEmpty) {
      await _center(qr.caption.trim(), size: layout.smallSize, bold: true);
    }
    if (qr.amountText != null && qr.amountText!.trim().isNotEmpty) {
      await _center('${qr.amountText!.trim()} đ', size: layout.bodySize, bold: true);
    }
  }

  static Future<void> _printCompiledBarcode(PosPrintCompiledBarcode barcode) async {
    final data = barcode.data.trim();
    if (data.isEmpty) return;
    try {
      await SunmiPrinter.printBarCode(
        data,
        style: SunmiBarcodeStyle(
          type: SunmiBarcodeType.CODE128,
          height: barcode.height.clamp(40, 162),
          size: 2,
          textPos: barcode.showText
              ? SunmiBarcodeTextPos.TEXT_UNDER
              : SunmiBarcodeTextPos.NO_TEXT,
          align: SunmiPrintAlign.CENTER,
        ),
      );
    } catch (e) {
      debugPrint('Sunmi barcode failed, fallback text: $e');
      await _center(data, size: 22, bold: true);
    }
  }

  /// Gộp nhiều dòng thành 1 printImage — V2s đẩy đuôi trắng sau mỗi ảnh.
  static List<PosReceiptImageLine>? _slipBatch;

  /// V2s mẫu V2: gom mọi GS v 0 thành 1 printEscPos rồi mới nhồi feed.
  static List<int>? _handheldEscAcc;
  static int _handheldAccDots = 384;

  static Future<void> _flushHandheldAccNow() async {
    final acc = _handheldEscAcc;
    if (acc == null || acc.isEmpty) return;
    await SunmiPrinter.printEscPos(List<int>.from(acc));
    acc.clear();
  }

  static Future<void> _commitHandheldAcc({
    required int feedLines,
    required int paperDots,
  }) async {
    var payload = List<int>.from(_handheldEscAcc ?? const <int>[]);
    _handheldEscAcc = null;
    payload = PosThermalBitmapEncoder.appendHandheldFeed(
      payload,
      feedLines,
      paperDots: paperDots,
    );
    if (payload.isEmpty) return;
    await SunmiPrinter.printEscPos(payload);
  }

  static Future<bool> _tryAccText(
    String text, {
    required int size,
    required bool center,
    bool bold = false,
  }) async {
    if (_handheldEscAcc == null) return false;
    final raster = await PosThermalBitmapEncoder.textLineToRaster(
      text,
      paperDots: _handheldAccDots,
      fontSize: size.toDouble(),
      bold: bold,
      center: center,
    );
    if (raster != null && raster.isNotEmpty) {
      _handheldEscAcc!.addAll(PosPrinterTransport.stripTrailingCut(raster));
    }
    return true;
  }

  static void _beginSlipBatch() {
    _slipBatch = <PosReceiptImageLine>[];
  }

  static Future<void> _commitSlipBatch(
    _SunmiReceiptLayout layout, {
    int feedLines = 0,
  }) async {
    final lines = _slipBatch;
    _slipBatch = null;
    if (lines == null || lines.isEmpty) return;
    await _printImageLines(layout, lines, trailingFeedLines: feedLines);
  }

  static PosReceiptImageLine _imgCenter(String text, int size, {bool bold = true}) =>
      PosReceiptImageLine(
        text: text,
        fontSize: size.toDouble(),
        bold: bold,
        center: true,
      );

  static PosReceiptImageLine _imgLeft(String text, int size, {bool bold = true}) =>
      PosReceiptImageLine(
        text: text,
        fontSize: size.toDouble(),
        bold: bold,
      );

  static PosReceiptImageLine _imgDiv() =>
      const PosReceiptImageLine(text: '', isDivider: true);

  static PosReceiptImageLine _imgPair(
    _SunmiReceiptLayout layout,
    String left,
    String right, {
    bool bold = false,
  }) =>
      PosReceiptImageLine(
        text: left,
        rightText: right,
        fontSize: bold
            ? (layout.k58 ? 22 : 24)
            : (layout.k58 ? 20 : 22).toDouble(),
        bold: true,
      );

  /// Cỡ chữ dòng hàng (tên, SL, đơn giá, thành tiền) — gần bằng dòng thông tin (20 / 30) cho dễ đọc;
  /// trước đây 15 / 22 nên K58 in chữ rất nhỏ.
  static double _saleRowFontSize(_SunmiReceiptLayout layout) => layout.k58 ? 19 : 26;

  static PosReceiptImageLine _imgSale(
    _SunmiReceiptLayout layout, {
    required String name,
    required String qty,
    required String price,
    required String total,
    bool header = false,
  }) {
    final hasCols = qty.trim().isNotEmpty ||
        price.trim().isNotEmpty ||
        total.trim().isNotEmpty;
    return PosReceiptImageLine(
      text: name,
      colQty: hasCols ? qty : null,
      colPrice: hasCols ? price : null,
      colTotal: hasCols ? total : null,
      fontSize: _saleRowFontSize(layout),
      bold: header,
    );
  }

  static Future<void> _printImageLines(
    _SunmiReceiptLayout layout,
    List<PosReceiptImageLine> lines, {
    int trailingFeedLines = 0,
  }) async {
    final handheld = !await PosPrinterTransport.sunmiHasAutoCutter();
    final dots = handheld ? 384 : (layout.k58 ? 384 : 576);
    final parts = PosThermalBitmapEncoder.splitLongReceipt(lines);
    // V2s không dao: printImage của SDK tự đẩy ~1 đoạn giấy sau mỗi ảnh.
    // Raster phải đúng 384 chấm — ảnh scale=2 (768) in GS v 0 sẽ quấn ra thêm 1 khúc.
    if (handheld) {
      final raster = <int>[];
      for (var i = 0; i < parts.length; i++) {
        final part = await PosThermalBitmapEncoder.receiptToRaster(
          parts[i],
          paperDots: dots,
          initPrinter: false,
          keepPx: i == parts.length - 1 ? 0 : 64,
          columnsFrom: lines,
        );
        if (part != null) raster.addAll(part);
      }
      if (raster.isNotEmpty) {
        // LF sau GS v 0 bị firmware V2s bỏ qua — số dòng chỉnh không đổi.
        // Nhồi hàng trắng vào chiều cao bitmap (1 dòng = 24 chấm ≈ 3mm).
        final payload = PosThermalBitmapEncoder.appendHandheldFeed(
          PosPrinterTransport.stripTrailingCut(raster),
          trailingFeedLines,
          paperDots: dots,
        );
        await SunmiPrinter.printEscPos(payload);
      }
      return;
    }
    // Máy có dao: feed do finishSunmiSlip (lineWrap + cut) xử lý, không bake ảnh.
    for (var i = 0; i < parts.length; i++) {
      final png = await PosThermalBitmapEncoder.receiptToPng(
        parts[i],
        paperDots: dots,
        trailingFeedLines: 0,
        keepPx: i == parts.length - 1 ? 0 : 64,
        columnsFrom: lines,
      );
      if (png != null) {
        await SunmiPrinter.printImage(png, align: SunmiPrintAlign.CENTER);
      }
    }
  }

  /// Ảnh in của phiếu theo mẫu. Hóa đơn dài (trên [PosThermalBitmapEncoder.maxLinesPerImage] dòng) cắt nhiều ảnh nối
  /// liền: một ảnh quá cao bị chặn chiều cao là mất phần cuối, tức mất dòng TỔNG CỘNG. Phiếu có khung thì giữ một ảnh.
  @visibleForTesting
  static Future<List<({Uint8List png, int keepPx})>> compiledParts(
    List<PosReceiptImageLine> lines,
    PosPrintCompiledOutput output, {
    required int paperMm,
    required int dots,
  }) async {
    if (lines.isEmpty) return const [];
    final parts = output.frameStyle == PosPrintFrameStyle.none
        ? PosThermalBitmapEncoder.splitLongReceipt(lines)
        : [lines];
    final out = <({Uint8List png, int keepPx})>[];
    for (var i = 0; i < parts.length; i++) {
      // Ảnh giữa phiếu giữ nguyên khoảng trống cuối — chỗ nối không bị sát hơn chỗ khác.
      final keep = i == parts.length - 1 ? 0 : 64;
      final png = await PosThermalBitmapEncoder.receiptToPng(
        parts[i],
        paperDots: dots,
        frameStyle: output.frameStyle,
        frameInsetMm: output.frameInsetMm,
        frameMarginMm: output.frameMarginOn(paperMm.toDouble()),
        trailingFeedLines: 0,
        keepPx: keep,
        sidePaddingMm: output.sidePaddingOn(paperMm.toDouble()),
        columnsFrom: lines,
      );
      if (png != null) out.add((png: png, keepPx: keep));
    }
    return out;
  }

  static Future<void> _emitCompiledLines(
    List<PosReceiptImageLine> lines,
    PosPrintCompiledOutput output, {
    required int paperMm,
    required int dots,
  }) async {
    for (final part in await compiledParts(lines, output, paperMm: paperMm, dots: dots)) {
      await _emitSunmiPng(part.png, keepPx: part.keepPx);
    }
  }

  static Future<void> _emitSunmiPng(Uint8List png, {int keepPx = 0}) async {
    if (await PosPrinterTransport.sunmiHasAutoCutter()) {
      await SunmiPrinter.printImage(png, align: SunmiPrintAlign.CENTER);
      return;
    }
    final raster = await PosThermalBitmapEncoder.pngToEscPos(png, keepPx: keepPx);
    if (raster == null || raster.isEmpty) return;
    final bytes = PosPrinterTransport.stripTrailingCut(raster);
    if (_handheldEscAcc != null) {
      _handheldEscAcc!.addAll(bytes);
      return;
    }
    await SunmiPrinter.printEscPos(bytes);
  }

  /// Đường kẻ full khổ: font tỉ lệ nên 32 ký tự '=' ở size 18 chỉ ~3/4 giấy K58.
  static Future<void> _rule(_SunmiReceiptLayout layout) async {
    final batch = _slipBatch;
    if (batch != null) {
      batch.add(_imgDiv());
      return;
    }
    final png = await PosThermalBitmapEncoder.horizontalRulePng(
      paperDots: layout.k58 ? 384 : 576,
      thickness: 2,
    );
    if (png != null) {
      await _emitSunmiPng(png);
    }
  }

  static Future<void> _center(String text, {int size = 24, bool bold = false}) async {
    final batch = _slipBatch;
    if (batch != null) {
      batch.add(_imgCenter(text, size, bold: bold));
      return;
    }
    if (await _tryAccText(text, size: size, center: true, bold: bold)) return;
    await SunmiPrinter.printText(
      text,
      style: SunmiTextStyle(
        align: SunmiPrintAlign.CENTER,
        fontSize: size,
        bold: true,
      ),
    );
  }

  static Future<void> _left(String text, {int size = 24, bool bold = false}) async {
    final batch = _slipBatch;
    if (batch != null) {
      batch.add(_imgLeft(text, size, bold: bold));
      return;
    }
    if (await _tryAccText(text, size: size, center: false, bold: bold)) return;
    await SunmiPrinter.printText(
      text,
      style: SunmiTextStyle(
        align: SunmiPrintAlign.LEFT,
        fontSize: size,
        bold: true,
      ),
    );
  }

  static Future<void> _saleItemRow(
    _SunmiReceiptLayout layout, {
    required String name,
    required String qty,
    required String price,
    required String total,
    bool header = false,
  }) async {
    debugPrint('SALE PRINT row name="$name" qty="$qty" price="$price" total="$total"');
    final batch = _slipBatch;
    if (batch != null) {
      batch.add(_imgSale(
        layout,
        name: name,
        qty: qty,
        price: price,
        total: total,
        header: header,
      ));
      return;
    }
    final hasCols = qty.trim().isNotEmpty ||
        price.trim().isNotEmpty ||
        total.trim().isNotEmpty;
    final png = await PosThermalBitmapEncoder.receiptToPng(
      [
        PosReceiptImageLine(
          text: name,
          colQty: hasCols ? qty : null,
          colPrice: hasCols ? price : null,
          colTotal: hasCols ? total : null,
          fontSize: _saleRowFontSize(layout),
          bold: header,
        ),
      ],
      paperDots: layout.k58 ? 384 : 576,
    );
    if (png != null) {
      await _emitSunmiPng(png);
    }
  }

  static Future<void> _pair(
    _SunmiReceiptLayout layout,
    String left,
    String right, {
    bool bold = false,
  }) async {
    final batch = _slipBatch;
    if (batch != null) {
      batch.add(_imgPair(layout, left, right, bold: bold));
      return;
    }
    final png = await PosThermalBitmapEncoder.receiptToPng(
      [
        PosReceiptImageLine(
          text: left,
          rightText: right,
          fontSize: bold
              ? (layout.k58 ? 22 : 24)
              : (layout.k58 ? 20 : 22),
          bold: true,
        ),
      ],
      paperDots: layout.k58 ? 384 : 576,
    );
    if (png != null) {
      await _emitSunmiPng(png);
    }
  }
}
