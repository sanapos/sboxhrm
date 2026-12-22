import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../models/pos_sale_order.dart';
import '../services/api_service.dart';
import 'pos_print_template_compiler.dart';
import 'pos_print_template_loader.dart';
import 'pos_print_template_renderer.dart';
import 'pos_receipt_layout.dart';
import 'pos_print_template_v2_codec.dart';
import 'pos_print_template_v2_presets.dart';
import 'pos_sunmi_native_print.dart';
import 'pos_thermal_printer_service.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_topping_format.dart';

/// Runtime — tải, biên dịch và in mẫu V2.
abstract final class PosPrintTemplateRuntime {
  static PosPrintTemplateV2? parseTemplate(PosPrintTemplate? template) {
    if (template == null) return null;
    return PosPrintTemplateV2Codec.tryParse(template.htmlContent);
  }

  static PosPrintTemplateV2 resolveOrPreset({
    PosPrintTemplate? template,
    required String documentType,
    required String paperSize,
    required String printerProfile,
  }) {
    final parsed = parseTemplate(template);
    if (parsed != null) {
      final want = paperSize.trim();
      final got = parsed.paperSize.trim();
      // Cùng quy tắc với loader (pickPosPrintTemplateForPaper): mẫu K58 in được trên máy 80 mm — trước đây loader
      // cố ý chọn mẫu K58 cho máy 80 mm rồi chỗ này lại thay âm thầm bằng mẫu mặc định K80 (chọn mẫu như không có
      // tác dụng). Chỉ mẫu K80 trên máy 58 mm (không vừa giấy) mới dùng mẫu mặc định — có ghi log.
      final thermalMismatch = want.isNotEmpty &&
          got.isNotEmpty &&
          want != got &&
          PosPrintPaperSizes.isThermal(want) &&
          PosPrintPaperSizes.isThermal(got) &&
          !posPrintTemplateFitsPaper(got, want);
      if (!thermalMismatch) return parsed;
      debugPrint('[POS in] Mẫu «${template?.name}» khổ $got không vừa máy $want → in mẫu mặc định $want');
    }
    return PosPrintTemplateV2Presets.build(
      documentType: documentType,
      paperSize: paperSize,
      printerProfile: printerProfile,
    );
  }

  static Future<PosPrintTemplate?> loadDefaultTemplate(
    ApiService api,
    String documentType,
  ) async {
    final list = await loadPosPrintTemplates(api, documentType);
    for (final t in list) {
      if (t.isDefault) return t;
    }
    return list.isEmpty ? null : list.first;
  }

  static PosPrintCompiledOutput compileSaleOrder({
    required PosPrintTemplateV2 template,
    required PosSaleOrder order,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    bool mergeSameItems = true,
    String? titleOverride,
    String? vietQrImageUrl,
    double? vatAmount,
    bool vatIncludedInPrice = false,
    List<PosSaleOrderLine>? linesOverride,
  }) {
    final raw = linesOverride ?? order.lines;
    final lines = mergeSameItems ? _mergeLines(raw) : raw;
    final data = buildSaleOrderPrintData(
      order,
      storeName: storeName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      paperSize: template.paperSize,
      titleOverride: titleOverride,
      vatAmount: vatAmount,
      vatIncludedInPrice: vatIncludedInPrice,
    );
    final items = buildSaleOrderPrintLines(
      lines,
      compactLineMoney: template.paperSize == PosPrintPaperSizes.k58,
    );
    return PosPrintTemplateCompiler.compile(
      template: template,
      data: data,
      lineItems: items,
      vietQrImageUrl: vietQrImageUrl,
    );
  }

  /// Giờ gọi in một lần ở đầu phiếu — không gắn vào từng món.
  /// Gỡ luôn dòng «Gọi lúc HH:mm» nếu đã lẫn trong ghi chú món.
  static String kitchenCallNote(String? note, DateTime calledAt) {
    final base = (note ?? '').trim();
    if (base.isEmpty) return '';
    return base
        .split(RegExp(r'[\r\n]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .where((s) => !RegExp(r'^Gọi lúc\s+\d{1,2}:\d{2}').hasMatch(s))
        .join('\n');
  }

  static const _kitchenReprintZoneKey = #posKitchenReprintTag;
  static const _kitchenSlipInfoZoneKey = #posKitchenSlipInfo;

  /// Thông tin cả phiếu (lượt gọi, ghi chú đơn, số khách, loại đơn) của lần báo bếp đang chạy
  /// ([withKitchenSlipInfo]); null = không có (in lại từ hàng chờ, phiếu hủy…).
  static PosKitchenSlipInfo? get currentKitchenSlipInfo {
    final v = Zone.current[_kitchenSlipInfoZoneKey];
    return v is PosKitchenSlipInfo && !v.isEmpty ? v : null;
  }

  /// Chạy [body] (gửi phiếu bếp: in thẳng, Sunmi, lệnh cho Agent) với [info] — giống dấu in lại, không phải
  /// truyền qua từng hàm in. Lệnh gửi Agent mang theo info để máy nhận in cùng nội dung.
  static Future<T> withKitchenSlipInfo<T>(PosKitchenSlipInfo? info, Future<T> Function() body) =>
      runZoned(body, zoneValues: {_kitchenSlipInfoZoneKey: info});

  /// Tổng số lượng món trên phiếu («1», «1,5», «2.5» đều đọc được; ô lạ tính 1).
  static String kitchenTotalQty(Iterable<String> qtys) {
    var sum = 0.0;
    for (final q in qtys) {
      sum += double.tryParse(q.trim().replaceAll(',', '.')) ?? 1;
    }
    if (sum <= 0) return '';
    final r = (sum * 100).round() / 100;
    return r == r.roundToDouble() ? r.toInt().toString() : r.toString().replaceAll('.', ',');
  }

  /// Dấu «IN LẠI» / «CHUYỂN MÁY» của lần in phiếu bếp đang chạy ([withKitchenReprintTag]); null = in lần đầu.
  static String? get currentKitchenReprintTag {
    final v = Zone.current[_kitchenReprintZoneKey];
    return v is String && v.trim().isNotEmpty ? v.trim() : null;
  }

  /// Chạy [body] (in lại phiếu bếp từ hàng chờ) với dấu [tag] — mọi đường in bên trong (in thẳng, Sunmi, lệnh
  /// cho Agent) đều ghi dấu này lên phiếu, bếp biết phiếu có thể trùng với phiếu đã nhận.
  static Future<T> withKitchenReprintTag<T>(String tag, Future<T> Function() body) =>
      runZoned(body, zoneValues: {_kitchenReprintZoneKey: tag});

  /// Tiêu đề phiếu bếp kèm dấu in lại / chuyển máy.
  static String kitchenSlipTitle({required bool isCancel, String? reprintTag}) {
    final base = isCancel ? 'PHIẾU HỦY BẾP' : 'PHIẾU CHẾ BIẾN';
    final tag = (reprintTag ?? '').trim();
    return tag.isEmpty ? base : '$base — $tag';
  }

  static PosPrintCompiledOutput compileKitchenSlip({
    required PosPrintTemplateV2 template,
    required String tableName,
    required bool isCancel,
    required List<({String name, String qty, String? unit, String? note})> lines,
    required String senderName,
    required String orderNo,
    required DateTime sentAt,
    /// «IN LẠI» / «CHUYỂN MÁY»; null = lấy theo lần in đang chạy ([withKitchenReprintTag]).
    String? reprintTag,
  }) {
    final tag = (reprintTag ?? currentKitchenReprintTag ?? '').trim();
    final info = currentKitchenSlipInfo;
    final local = sentAt.toLocal();
    final data = {
      'Ten_Ban': tableName.trim().isEmpty ? 'Bàn' : tableName.trim(),
      'Ma_Don_Hang': orderNo.isEmpty ? '-' : orderNo,
      'Nguoi_Ban': senderName,
      'Ngay': DateFormat('dd/MM/yyyy').format(local),
      'Gio': DateFormat('HH:mm').format(local),
      'Gio_Goi': DateFormat('HH:mm').format(local),
      'Tieu_De_In': kitchenSlipTitle(isCancel: isCancel, reprintTag: tag),
      'Dot_Goi': (info?.round ?? 0) > 0 ? '${info!.round}' : '',
      'Loai_Don': info?.orderType.trim() ?? '',
      'So_Khach': (info?.guests ?? 0) > 0 ? '${info!.guests}' : '',
      'Ghi_Chu_Don': info?.orderNote.trim() ?? '',
      'Tong_So_Mon': kitchenTotalQty(lines.map((l) => l.qty)),
    };
    final items = lines
        .map((l) => {
              'Ten_Hang_Hoa': l.name,
              'So_Luong': l.qty,
              'Don_Vi_Tinh': l.unit ?? '',
              'Ghi_Chu': kitchenCallNote(l.note, sentAt),
            })
        .toList();
    final out = PosPrintTemplateCompiler.compile(
      template: template,
      data: data,
      lineItems: items,
      kitchenLines: items,
    );
    final hasTitle = template.blocks.any((b) =>
        (b.type == PosPrintBlockType.field && b.field == 'Tieu_De_In') ||
        (b.text ?? '').contains('{Tieu_De_In}'));
    if (tag.isEmpty || hasTitle) return out;
    // Mẫu không có ô tiêu đề (mẫu bếp mặc định in «*** BÁO CHẾ BIẾN ***» cố định) → in dấu ở đầu phiếu.
    return PosPrintCompiledOutput(
      steps: [
        PosPrintCompiledLine(text: '*** $tag ***', fontSize: 30, bold: true, center: true),
        ...out.steps,
      ],
      html: out.html,
      frameStyle: out.frameStyle,
      frameInsetMm: out.frameInsetMm,
      frameMarginMm: out.frameMarginMm,
      sidePaddingMm: out.sidePaddingMm,
      paperSize: out.paperSize,
    );
  }

  static String _kdsReadyItemNote(String? note) {
    final cleaned = kitchenCallNote(note, DateTime.now());
    if (cleaned.isEmpty) return '';
    return cleaned
        .split(RegExp(r'[\r\n]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .where((s) => s.toLowerCase() != 'ra món')
        .where((s) => !RegExp(r'^Gọi\s+.+\s·\s*Ra\s+').hasMatch(s))
        .join('\n');
  }

  /// Phiếu KDS «Làm xong» — dòng in cứng, không lấy mẫu báo chế biến cửa hàng.
  static PosPrintCompiledOutput compileKdsReadySlip({
    required String paperSize,
    required String printerProfile,
    required String tableName,
    String? areaName,
    required String orderNo,
    required DateTime calledAt,
    required DateTime readyAt,
    required List<({String name, String qty, String? unit, String? note})> lines,
  }) {
    final call = calledAt.toLocal();
    final ready = readyAt.toLocal();
    final stamp = DateFormat('dd/MM HH:mm');
    final table = tableName.trim().isEmpty ? 'Bàn' : tableName.trim();
    final area = (areaName ?? '').trim();
    final place = area.isEmpty ? table : '$table · $area';
    final code = orderNo.trim();
    final orderLabel = code.isEmpty
        ? '-'
        : PosReceiptLayout.formatSaleInvoiceNo(code);
    final titleSize = paperSize == PosPrintPaperSizes.k80 ? 40.0 : 36.0;
    final bodySize = paperSize == PosPrintPaperSizes.k80 ? 26.0 : 22.0;
    final itemSize = bodySize + 2;
    final steps = <Object>[
      const PosPrintCompiledLine(
        text: 'PHIẾU RA MÓN',
        fontSize: 40,
        bold: true,
        center: true,
      ),
      PosPrintCompiledLine(
        text: place,
        fontSize: titleSize - 6,
        bold: true,
        center: true,
      ),
      const PosPrintCompiledLine(text: '', isDivider: true),
      PosPrintCompiledLine(
        text: 'Mã đơn hàng: $orderLabel',
        fontSize: bodySize,
        bold: true,
      ),
      PosPrintCompiledLine(
        text: 'Thời gian gọi: ${stamp.format(call)}',
        fontSize: bodySize,
        bold: true,
      ),
      PosPrintCompiledLine(
        text: 'Thời gian ra: ${stamp.format(ready)}',
        fontSize: bodySize,
        bold: true,
      ),
      const PosPrintCompiledLine(text: '', isDivider: true),
    ];
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final unit = (l.unit ?? '').trim();
      final qty = unit.isEmpty ? l.qty : '${l.qty} $unit';
      steps.add(PosPrintCompiledSaleRow(
        name: '${i + 1}. ${l.name}',
        qty: qty,
        price: '',
        total: '',
        fontSize: itemSize,
        bold: true,
        showQty: true,
        showPrice: false,
        showTotal: false,
      ));
      final note = _kdsReadyItemNote(l.note);
      if (note.isNotEmpty) {
        for (final part in note.split(RegExp(r'[\r\n]+'))) {
          final t = part.trim();
          if (t.isEmpty) continue;
          steps.add(PosPrintCompiledLine(
            text: posNoteIsSubLine(t) ? '  $t' : '  * $t',
            fontSize: bodySize - 4,
            bold: false,
          ));
        }
      }
    }
    return PosPrintCompiledOutput(steps: steps, html: '');
  }

  /// Phiếu xuất kho / báo kho — layout StockIssue (không tiền).
  static PosPrintCompiledOutput compileStockIssue({
    required PosPrintTemplateV2 template,
    required PosSaleOrder order,
    required List<PosSaleOrderLine> lines,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    String? titleOverride,
  }) {
    final saleDate =
        order.saleDate?.toLocal() ?? order.createdAt?.toLocal() ?? DateTime.now();
    final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
    final data = <String, String>{
      'Ten_Cua_Hang': (storeName ?? '').trim().isEmpty ? 'Cửa hàng' : storeName!.trim(),
      'Dia_Chi_Chi_Nhanh': storeAddress ?? '',
      'Dien_Thoai_Chi_Nhanh': storePhone ?? '',
      'Tieu_De_In': (titleOverride ?? '').trim().isNotEmpty
          ? titleOverride!.trim()
          : 'PHIẾU XUẤT KHO',
      'Ma_Don_Hang': order.orderNo.isEmpty
          ? '—'
          : PosReceiptLayout.formatSaleInvoiceNo(order.orderNo),
      'Ngay': DateFormat('dd/MM/yyyy').format(saleDate),
      'Gio': DateFormat('HH:mm').format(saleDate),
      'Nguoi_Ban': order.soldBy ?? order.createdBy ?? '',
      'Ghi_Chu': order.note ?? '',
      'Khach_Hang': order.customerName ?? '',
      'Ten_Ban': (order.serviceResourceName ?? '').trim(),
      'Khu_Vuc': (order.serviceAreaName ?? '').trim(),
    };
    final items = lines
        .map((l) => {
              'Ten_Hang_Hoa': l.productName,
              'So_Luong': qtyFmt.format(l.qty),
              'Don_Vi_Tinh': l.unitName ?? '',
              'Ghi_Chu': l.lineNote ?? '',
              'Don_Gia': '',
              'Thanh_Tien': '',
            })
        .toList();
    return PosPrintTemplateCompiler.compile(
      template: template,
      data: data,
      lineItems: items,
      kitchenLines: items,
    );
  }

  static Future<bool> printCompiledSunmi({
    required PosPrintCompiledOutput output,
    required PosThermalPrinterSettings settings,
    int copies = 1,
    bool kitchenFeed = false,
  }) =>
      PosSunmiNativePrint.printCompiled(
        output: output,
        settings: settings,
        copies: copies,
        kitchenFeed: kitchenFeed,
      );

  static Future<List<int>> buildCompiledEscPosBytes({
    required PosPrintCompiledOutput output,
    required PosThermalPrinterSettings settings,
  }) =>
      PosThermalPrinterService.buildCompiledEscPosBytes(
        output,
        settings: settings,
      );

  static List<PosSaleOrderLine> _mergeLines(List<PosSaleOrderLine> lines) {
    final map = <String, PosSaleOrderLine>{};
    for (final l in lines) {
      final topKey = l.toppings.map((t) => '${t.id}x${t.qty}').join(',');
      final key =
          '${l.productId}|${l.variantId}|${l.unitName}|${l.unitPrice}|${l.lineNote}|$topKey';
      final hit = map[key];
      if (hit == null) {
        map[key] = l;
      } else {
        map[key] = PosSaleOrderLine(
          id: hit.id,
          productId: hit.productId,
          productName: hit.productName,
          variantId: hit.variantId,
          unitName: hit.unitName,
          qty: hit.qty + l.qty,
          unitPrice: hit.unitPrice,
          discountAmount: hit.discountAmount + l.discountAmount,
          lineTotal: hit.lineTotal + l.lineTotal,
          lineNote: hit.lineNote,
          toppings: hit.toppings,
          // Gộp món giữ seri / bảo hành / SL đã trả (trước đây mất seri khi bật «Gộp món»).
          serialNumbers: [...hit.serialNumbers, ...l.serialNumbers],
          returnedQty: hit.returnedQty + l.returnedQty,
          warrantyMonths: hit.warrantyMonths,
          warrantyExpiry: hit.warrantyExpiry,
        );
      }
    }
    return map.values.toList();
  }
}

/// Thông tin cả phiếu bếp: lượt gọi (lần báo bếp thứ mấy của bàn), ghi chú đơn, số khách, loại đơn (mang về / giao).
class PosKitchenSlipInfo {
  const PosKitchenSlipInfo({this.round = 0, this.orderNote = '', this.guests = 0, this.orderType = ''});

  final int round;
  final String orderNote;
  final int guests;
  final String orderType;

  bool get isEmpty => round <= 0 && orderNote.trim().isEmpty && guests <= 0 && orderType.trim().isEmpty;

  Map<String, dynamic> toJson() => {
        if (round > 0) 'round': round,
        if (orderNote.trim().isNotEmpty) 'orderNote': orderNote.trim(),
        if (guests > 0) 'guests': guests,
        if (orderType.trim().isNotEmpty) 'orderType': orderType.trim(),
      };

  static PosKitchenSlipInfo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    int n(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? 0;
    final info = PosKitchenSlipInfo(
      round: n(raw['round']),
      orderNote: raw['orderNote']?.toString() ?? '',
      guests: n(raw['guests']),
      orderType: raw['orderType']?.toString() ?? '',
    );
    return info.isEmpty ? null : info;
  }
}
