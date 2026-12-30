import 'dart:async';

import 'package:flutter/foundation.dart';
import 'pos_perf.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../models/pos_sale_order.dart';
import '../models/pos_store_printer.dart';
import '../services/api_service.dart';
import '../widgets/notification_overlay.dart';
import 'pos_html_print.dart';
import 'pos_local_printers_store.dart';
import 'pos_print_template_loader.dart';
import 'pos_pdf_fonts.dart';
import 'pos_print_device_scope.dart';
import 'pos_print_alert.dart';
import 'pos_print_orchestrator.dart';
import 'pos_print_problem.dart';
import 'pos_print_role.dart';
import 'pos_printer_situation.dart';
import 'pos_print_template_renderer.dart';
import 'pos_topping_format.dart';
import 'pos_printer_transport.dart';
import 'pos_print_store_info.dart';
import 'pos_purchase_receipt_print.dart';
import 'pos_store_printer_mapper.dart';
import 'pos_sunmi_native_print.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_thermal_printer_service.dart';
import 'pos_print_template_runtime.dart';
import 'pos_docx_print.dart';
import 'pos_sell_store_settings.dart';
import 'pos_printer_peripheral.dart';
import 'pos_store_logo.dart';
import 'pos_vietqr_helper.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

/// Hóa đơn bán chưa in được — treo trên màn thu ngân để in lại.
class PendingSalePrintJob {
  PendingSalePrintJob({
    required this.order,
    this.errorMessage,
    this.sourceJobId,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final PosSaleOrder order;
  final String? errorMessage;
  /// Lệnh in cloud gốc đang treo (phiếu treo sau 30–60s). «In lại» xếp lại đúng lệnh này trên máy chủ
  /// thay vì gửi lệnh mới (tránh in 2 hóa đơn khi Agent sống lại). Null = in lỗi ngay, chưa có lệnh.
  final String? sourceJobId;
  final DateTime createdAt;

  String get id => order.id;

  String get orderLabel =>
      order.orderNo.isEmpty ? 'Đơn vừa bán' : order.orderNo;

  String get lineSummary {
    final names = order.lines.map((l) => l.productName).take(3).join(', ');
    if (order.lines.length > 3) return '$names…';
    if (names.isEmpty) return '${order.lines.length} dòng';
    return names;
  }
}

/// Vì sao máy in cài trên chính thiết bị này không in được hóa đơn.
String _localSaleFailReason(PosThermalPrinterSettings s, String name) {
  if (s.connectionType == PosThermalConnectionType.sunmi) {
    final err = PosPrinterTransport.lastSunmiError;
    return err == null ? printSendFailedMessage : 'Máy in Sunmi báo lỗi: $err. Kiểm tra giấy, nắp máy in.';
  }
  return PosPrintOrchestrator.localPrinterUnreachableReason(
    printerName: name.isEmpty ? 'hóa đơn' : name,
    connectionType: s.connectionType,
    lanHost: s.lanHost,
    lanPort: s.lanPort,
  );
}

/// Tiêu đề khi chứng từ in qua đường hóa đơn chưa ra giấy: hóa đơn, phiếu tạm tính hay phiếu trả hàng.
String _saleSlipTitle(String documentType, String? documentTitle, PosUnprinted item) {
  if (documentType == PosPrintDocumentTypes.saleReturn) {
    return tr(item.maybePrinted ? 'Phiếu trả hàng có thể đã in' : 'Phiếu trả hàng chưa in');
  }
  if ((documentTitle ?? '').toUpperCase().contains('TẠM')) {
    return tr(item.maybePrinted ? 'Phiếu tạm tính có thể đã in' : 'Phiếu tạm tính chưa in');
  }
  return posUnprintedTitle('', [item]);
}

/// Tạo PDF hóa đơn bán hàng kiểu KiotViet (khổ ngang A4, font tiếng Việt).
Future<Uint8List> buildPosSaleOrderPdfBytes({
  required String orderNo,
  required DateTime saleDate,
  String? branchName,
  String? createdBy,
  String? soldBy,
  String? customerName,
  String? salesChannel,
  String? priceListName,
  String? note,
  String paymentMethod = 'Tiền mặt',
  required double subTotal,
  required double discount,
  required double total,
  required double paidAmount,
  required double balanceDue,
  required double returnedAmount,
  required List<PosSaleOrderLine> lines,
  int copies = 1,
  bool mergeSameItems = false,
  int printCount = 0,
  int dailyOrderIndex = 0,
  double dailySalesTotal = 0,
}) async {
  final fonts = await loadPosPdfFonts();
  final pdf = pw.Document(
    theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
  );
  final body9 = pw.TextStyle(font: fonts.regular, fontSize: 9);
  final bold9 = pw.TextStyle(font: fonts.bold, fontSize: 9);
  final bold20 = pw.TextStyle(font: fonts.bold, fontSize: 20);
  final body10 = pw.TextStyle(font: fonts.regular, fontSize: 10);
  final bold10 = pw.TextStyle(font: fonts.bold, fontSize: 10);

  final money = NumberFormat('#,##0', 'vi_VN');
  final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  final dateFmt = DateFormat('dd/MM/yyyy HH:mm');
  final totalQty = lines.fold<double>(0, (a, l) => a + l.qty);

  final printLines = mergeSameItems ? mergePosSaleLines(lines) : lines;
  final printQty = mergeSameItems
      ? printLines.fold<double>(0, (a, l) => a + l.qty)
      : totalQty;

  pw.Widget pageContent() => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Center(
            child: pw.Text(
              printCount > 1 ? 'HÓA ĐƠN BÁN HÀNG IN LẠI' : 'HÓA ĐƠN BÁN HÀNG',
              style: bold20,
            ),
          ),
          if (printCount > 1) ...[
            pw.SizedBox(height: 6),
            pw.Center(
              child: pw.Text(tr('*** Bản in lại — thông báo chủ cửa hàng ***'),
                style: pw.TextStyle(
                  font: fonts.bold,
                  fontSize: 11,
                  color: PdfColors.red800,
                ),
              ),
            ),
          ],
          pw.SizedBox(height: 10),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text('${tr('Mã đơn: ')}${orderNo.isEmpty ? '—' : orderNo}', style: body10),
              pw.Text(tr('Ngày bán: ${dateFmt.format(saleDate.toLocal())}'), style: body10),
            ],
          ),
          pw.SizedBox(height: 6),
          if (branchName != null && branchName.isNotEmpty)
            pw.Text(tr('Chi nhánh: $branchName'), style: body10),
          if (createdBy != null && createdBy.isNotEmpty)
            pw.Text(tr('Người tạo: $createdBy'), style: body10),
          if (soldBy != null && soldBy.isNotEmpty)
            pw.Text(tr('Người bán: $soldBy'), style: body10),
          pw.Text('${tr('Khách hàng: ')}${customerName ?? 'Khách lẻ'}', style: body10),
          if (salesChannel != null && salesChannel.isNotEmpty)
            pw.Text(tr('Kênh bán: $salesChannel'), style: body10),
          if (priceListName != null && priceListName.isNotEmpty)
            pw.Text(tr('Bảng giá: $priceListName'), style: body10),
          pw.SizedBox(height: 12),
          pw.TableHelper.fromTextArray(
            headers: const [
              'STT',
              'Tên hàng',
              'Đơn giá',
              'SL',
              'CK',
              'Thành tiền',
            ],
            data: List.generate(printLines.length, (i) {
              final l = printLines[i];
              final unitSuffix =
                  l.unitName != null && l.unitName!.isNotEmpty ? ' (${l.unitName})' : '';
              var name = '${l.productName}$unitSuffix';
              final toppingNote = posToppingNoteFromSaleLine(
                l,
                withPrice: true,
                money: money,
              );
              if (toppingNote.isNotEmpty) {
                name = '$name\n$toppingNote';
              }
              return [
                '${i + 1}',
                name,
                money.format(l.unitPrice),
                qtyFmt.format(l.qty),
                l.discountAmount > 0 ? money.format(l.discountAmount) : '—',
                money.format(l.lineTotal),
              ];
            }),
            headerStyle: bold9,
            cellStyle: body9,
            cellAlignment: pw.Alignment.centerLeft,
          ),
          pw.SizedBox(height: 10),
          pw.Text(tr('Tổng số lượng: ${qtyFmt.format(printQty)}'), style: body10),
          pw.Text(tr('Tổng tiền hàng: ${money.format(subTotal)}'), style: body10),
          pw.Text(tr('Giảm giá: ${money.format(discount)}'), style: body10),
          pw.Text(tr('Tổng cộng: ${money.format(total)}'), style: bold10),
          pw.Text(tr('Đã thanh toán: ${money.format(paidAmount)} ($paymentMethod)'), style: body10),
          pw.Text(tr('Còn lại: ${money.format(balanceDue)}'), style: body10),
          if (returnedAmount > 0)
            pw.Text(tr('Đã trả hàng: ${money.format(returnedAmount)}'), style: body10),
          if (note != null && note.isNotEmpty) ...[
            pw.SizedBox(height: 8),
            pw.Text(tr('Ghi chú: $note'), style: body10),
          ],
          pw.Spacer(),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
            children: [
              pw.Column(
                children: [
                  pw.Text(tr('Khách hàng'), style: bold10),
                  pw.SizedBox(height: 48),
                  pw.Text(tr('(Ký, họ tên)'), style: body10),
                ],
              ),
              pw.Column(
                children: [
                  pw.Text(tr('Người bán'), style: bold10),
                  pw.SizedBox(height: 48),
                  pw.Text(tr('(Ký, họ tên)'), style: body10),
                ],
              ),
            ],
          ),
        ],
      );

  final copyCount = copies.clamp(1, 20);
  for (var c = 0; c < copyCount; c++) {
    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: const pw.EdgeInsets.all(28),
        theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
        build: (_) => pageContent(),
      ),
    );
  }

  return Uint8List.fromList(await pdf.save());
}

/// In hóa đơn bán hàng — mở dialog xem trước.
Future<PosPrintTemplate?> _resolveSalePrintTemplate(
  String? templateId, {
  String documentType = PosPrintDocumentTypes.saleInvoice,
  String? paperSize,
}) async {
  var list = await loadPosPrintTemplates(ApiService(), documentType);
  if (list.isEmpty && documentType == PosPrintDocumentTypes.saleReturn) {
    list = await loadPosPrintTemplates(
      ApiService(),
      PosPrintDocumentTypes.saleInvoice,
    );
  }
  return pickPosPrintTemplateForPaper(
    list,
    paperSize: paperSize,
    templateId: templateId,
  );
}

PosThermalPrinterSettings _thermalSettingsForTemplate(
  PosThermalPrinterSettings settings,
  PosPrintTemplate? template,
) {
  // Máy K58 là nguồn sự thật — không ép layout K80 (vỡ chữ 58mm).
  if (settings.paperWidthMm <= 58) {
    return settings.copyWith(paperSize: PosPrintPaperSizes.k58);
  }
  if (template != null &&
      template.paperSize == PosPrintPaperSizes.k58) {
    return settings;
  }
  if (template != null && PosPrintPaperSizes.isThermal(template.paperSize)) {
    return settings.copyWith(paperSize: template.paperSize);
  }
  return settings;
}

/// Cloud / Agent: cùng mẫu V2 như in nội bộ A6 (tạm tính + thanh toán).
Future<List<int>> _buildSaleEscPosMatchingLocal({
  required PosSaleOrder printOrder,
  required PosThermalPrinterSettings settings,
  PosPrintTemplate? template,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  required bool mergeSameItems,
  String? vietQrImageUrl,
  String? documentTitle,
  String documentType = PosPrintDocumentTypes.saleInvoice,
  double vatAmount = 0,
  bool vatIncludedInPrice = false,
}) async {
  // Xprinter/Zywell qua Agent: luôn in ảnh — khớp A6 + tránh Agent vẽ layout thô.
  var s = settings;
  if (s.printerBrand != PosThermalPrinterBrand.sunmi &&
      s.printerBrand != PosThermalPrinterBrand.epson &&
      s.resolvedTextMode != PosThermalTextMode.image) {
    s = s.copyWith(textMode: PosThermalTextMode.image);
  }

  // Khổ theo máy in — mẫu K80 không được biên dịch 80mm rồi đẩy máy 58mm.
  final paper = PosPrintPaperSizes.fromWidthMm(s.paperWidthMm);
  final v2 = PosPrintTemplateRuntime.resolveOrPreset(
    template: template,
    documentType: documentType,
    paperSize: paper,
    printerProfile: s.paperWidthMm <= 58
        ? PosPrintPrinterProfiles.sunmiK58
        : PosPrintPrinterProfiles.sunmiK80,
  );
  if (v2.blocks.isNotEmpty) {
    final output = PosPrintTemplateRuntime.compileSaleOrder(
      template: v2,
      order: printOrder,
      storeName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      mergeSameItems: mergeSameItems,
      titleOverride: documentTitle,
      vietQrImageUrl: vietQrImageUrl,
      vatAmount: vatAmount,
      vatIncludedInPrice: vatIncludedInPrice,
    );
    return PosPrintTemplateRuntime.buildCompiledEscPosBytes(
      output: output,
      settings: s,
    );
  }
  return PosThermalPrinterService.buildSaleOrderEscPosBytes(
    printOrder,
    settings: s,
    storeName: branchName,
    storeAddress: storeAddress,
    storePhone: storePhone,
    mergeSameItems: mergeSameItems,
    vietQrImageUrl: vietQrImageUrl,
    slipTitle: documentTitle,
    vatAmount: vatAmount,
  );
}

Future<bool> printPosSaleOrder({
  required BuildContext context,
  required PosSaleOrder order,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  bool mergeSameItems = false,
  int copies = 1,
  String? templateId,
  String? vietQrImageUrl,
  bool skipDedup = false,
  bool showFeedback = true,
  /// Sau thanh toán trên máy POS: chỉ in nhiệt/cloud, không mở dialog HTML/PDF.
  bool preferDevicePrintOnly = false,
  /// Mặc định: chỉ mở két khi in lần đầu (không phải in lại).
  bool? openCashDrawer,
  /// VD: «HÓA ĐƠN TẠM TÍNH» / «PHIẾU TRẢ HÀNG» — ghi đè tiêu đề in.
  String? documentTitle,
  /// Loại mẫu: SaleInvoice (mặc định) hoặc SaleReturn.
  String documentType = PosPrintDocumentTypes.saleInvoice,
  /// Thuế VAT in trên bill (trước Tổng cộng). Null → lấy từ [order.vatAmount].
  double? vatAmount,
  bool? vatIncludedInPrice,
  double vatRate = 0,
  /// In lại chọn máy cửa hàng / Agent.
  String? overridePrinterId,
  PosStorePrinter? overridePrinter,
  PosPrintHangCallback? onCloudHang,
  /// In lại từ hàng «In treo» hóa đơn CHƯA từng ra giấy (lần in sau thanh toán lỗi):
  /// lần lỗi đã được ghi đếm nên bản này bị coi «IN LẠI» — khách nhận bản đầu lại ghi in lại.
  bool firstCopy = false,
  /// Các máy in chưa in được và lý do. Có thì nơi gọi tự báo (gom với phiếu khác thành một thẻ), ở đây không báo lỗi.
  /// Lệnh gửi cho thiết bị khác mà không ai nhận thì đi đường [onCloudHang], không gọi ở đây.
  PosSlipFailedCallback? onFailed,
}) async {
  final perf = PosPerf('printSaleOrder');
  String? nz(String? v) => (v == null || v.isEmpty) ? null : v;
  final failures = <({String reason, String? printerId, String? printerName})>[];
  Future<bool> done(bool ok) async {
    if (failures.isEmpty) return ok;
    if (onFailed != null) {
      for (final f in failures) {
        onFailed(f.reason, printerId: f.printerId, printerName: f.printerName);
      }
      return ok;
    }
    // Bill đã ra ở một máy in, máy in khác lỗi: luôn nói, dù nơi gọi tắt thông báo.
    if (!ok && !showFeedback) return ok;
    final shop = await PosPrinterSituation.read();
    final problems = [
      for (final f in failures)
        shop.describe(
            slip: PosSlipKind.invoice, reason: f.reason, printerId: f.printerId, printerName: f.printerName),
    ];
    NotificationOverlayManager().showWarning(
      title: _saleSlipTitle(documentType, documentTitle, PosUnprinted(slip: PosSlipKind.invoice, problems: problems, partly: ok)),
      message: posPrintProblemsBrief(problems, tr: tr),
      relatedEntityType: kPosPrintNotifyKind,
      duration: const Duration(seconds: 8),
    );
    return ok;
  }

  Future<bool> fail(String reason) {
    failures.add((reason: reason, printerId: null, printerName: null));
    return done(false);
  }
  final hasOverride = overridePrinter != null ||
      (overridePrinterId ?? '').trim().isNotEmpty;
  // Chạy song song: ghi lần in (server) + mẫu in + cấu hình máy in — trước đây nối tiếp ~2,8s.
  final earlyTemplateId = nz(order.printTemplateId) ?? templateId;
  final templateF = _resolveSalePrintTemplate(earlyTemplateId, documentType: documentType);
  final configF = hasOverride
      ? Future.value(true)
      : PosPrintOrchestrator.instance.refreshConfig();
  final storeSettingsF = PosSellStoreSettings.load();
  // Hóa đơn chọn mẫu A4/A5 cho lần in này: chỉ mở hộp xem trước — ghi lần in khi bấm «In»
  // (mở xem rồi đóng không tính là đã in lại).
  final earlyPick = nz(order.printTemplateId);
  PosPrintTemplate? pageTemplate;
  if (!hasOverride && earlyPick != null && order.lines.isNotEmpty) {
    final t = await templateF;
    if (t != null && t.id == earlyPick && _isPagePrintTemplate(t)) pageTemplate = t;
  }
  var printOrder =
      pageTemplate != null ? _peekPrintOrder(order) : await _resolvePrintOrder(order);
  if (firstCopy && printOrder.printCount > 1) {
    printOrder = printOrder.copyWithPrintContext(printCount: 1);
  }
  perf.mark('order');
  // Hóa đơn có mẫu nhớ riêng / mẫu chọn cho lần in này → thắng mẫu của thiết lập máy in.
  templateId = nz(order.printTemplateId) ?? nz(printOrder.printTemplateId) ?? templateId;
  // Ghi chú in riêng của hóa đơn: in kèm ghi chú đơn (không đổi số liệu bán).
  final printNote = (order.printNote ?? printOrder.printNote ?? '').trim();
  if (printNote.isNotEmpty) {
    final base = (printOrder.note ?? '').trim();
    printOrder = printOrder.copyWithPrintContext(
      noteOverride: base.isEmpty ? printNote : '$base\n$printNote',
    );
  }
  // Tự gắn VietQR khi bật «In mã VietQR» — kể cả in từ danh sách đơn (caller quên truyền URL).
  var effectiveVietQr = vietQrImageUrl;
  if (effectiveVietQr == null || effectiveVietQr.isEmpty) {
    if (documentType != PosPrintDocumentTypes.saleReturn) {
      effectiveVietQr =
          await PosVietQrHelper.resolvePrintImageUrlForOrder(printOrder);
    }
  }
  perf.mark('vietQr');
  // Khối «Logo cửa hàng» của mẫu: nạp sẵn logo (trình biên dịch mẫu chạy đồng bộ).
  await PosStoreLogo.ensureLoaded();
  final template = templateId == earlyTemplateId
      ? await templateF
      : await _resolveSalePrintTemplate(templateId, documentType: documentType);
  perf.mark('template');
  final effectiveVat = vatAmount ?? printOrder.vatAmount;
  // Ưu tiên flag caller; không có thì theo thiết lập cửa hàng (giá đã gồm → không cộng VAT).
  final storeTaxMode = (await storeSettingsF).taxMode;
  // Đơn có VAT > 0 thì lúc bán đã cộng thuế (máy chủ lưu VAT 0 ở chế độ «giá đã gồm thuế») — in đúng như đơn, kể cả khi
  // cửa hàng đổi chế độ sau đó (trước đây in lại: Tổng 100.000, Thanh toán 108.000, Tiền thừa 8.000).
  final effectiveIncluded = vatIncludedInPrice ??
      (effectiveVat > 0.5 ? false : storeTaxMode == PosSellTaxMode.includedInPrice);

  // Luôn lấy tên/địa chỉ/SĐT cửa hàng từ thiết lập POS nếu caller không truyền.
  if (branchName == null ||
      branchName.trim().isEmpty ||
      storeAddress == null ||
      storePhone == null) {
    final store = await PosPrintStoreInfo.load();
    branchName =
        (branchName != null && branchName.trim().isNotEmpty)
            ? branchName
            : store.storeName;
    storeAddress =
        (storeAddress != null && storeAddress.trim().isNotEmpty)
            ? storeAddress
            : store.address;
    storePhone =
        (storePhone != null && storePhone.trim().isNotEmpty)
            ? storePhone
            : store.phone;
  }

  // Cùng điều kiện mở két với bản ESC/POS bên dưới — dùng cho máy Sunmi in native.
  bool kickDrawerFor(PosStorePrinter printer) {
    final isProvisional = (documentTitle ?? '').toUpperCase().contains('TẠM');
    final allowKick = openCashDrawer ?? !printOrder.isReprint;
    return !isProvisional &&
        allowKick &&
        PosPrinterPeripheral.shouldOpenDrawerForOrder(
          toThermalSettings(printer),
          printOrder,
        );
  }

  // Khách chọn mẫu khổ trang (A4/A5) cho lần in này (Tùy chọn in / mẫu nhớ theo hóa đơn) → in trang
  // HTML / PDF cho máy in văn phòng (Android: dịch vụ in hệ thống). Trước đây mẫu A4 bị bỏ qua,
  // vẫn đẩy bản K80 ra máy nhiệt.
  final pickedId = nz(order.printTemplateId) ?? nz(printOrder.printTemplateId);
  if (!hasOverride &&
      template != null &&
      pickedId != null &&
      template.id == pickedId &&
      _isPagePrintTemplate(template) &&
      context.mounted) {
    final html = renderSaleOrderTemplate(
      template.htmlContent,
      printOrder,
      storeName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      paperSize: template.paperSize,
      mergeSameItems: mergeSameItems,
    );
    await showPosHtmlPrintDialog(
      context,
      title: 'Hóa đơn ${printOrder.orderNo.isEmpty ? 'tạm' : printOrder.orderNo}'
          ' · ${template.paperSize}${printOrder.isReprint ? ' (IN LẠI)' : ''}',
      htmlDocument: html,
      initialCopies: copies,
      a4Paper: template.paperSize == PosPrintPaperSizes.a4,
      onPrinted: pageTemplate != null ? () => _recordPagePrinted(order) : null,
      agentPagePrint: true,
      agentDocumentType: documentType,
      referenceNo: printOrder.orderNo,
      referenceId: printOrder.id,
    );
    return true;
  }

  // In lại chọn máy: bỏ máy nội bộ mặc định — gửi đúng máy đã chọn (cloud/Agent).
  if (hasOverride) {
    await PosPrintOrchestrator.instance.refreshConfig(force: true);
    PosStorePrinter? target = overridePrinter;
    if (target == null) {
      final want = overridePrinterId!.trim().toLowerCase();
      target = PosPrintOrchestrator.instance.printers
          .where((p) => p.id.toLowerCase() == want)
          .firstOrNull;
    }
    if (target == null) return fail('Máy in vừa chọn không còn trong quán. Chọn máy in khác.');
    final printed = await PosPrintOrchestrator.instance.dispatchSaleOrder(
      order: printOrder,
      copies: copies,
      referenceNo: printOrder.orderNo.isEmpty ? null : printOrder.orderNo,
      referenceId: printOrder.id,
      showFeedback: showFeedback,
      successTitle: 'Đã in lại hóa đơn',
      skipDedup: true,
      storeName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      mergeSameItems: mergeSameItems,
      documentTitle: documentTitle,
      vatIncludedInPrice: effectiveIncluded,
      vietQrImageUrl: effectiveVietQr,
      overridePrinter: target,
      onHang: onCloudHang,
      onFailed: (reason, {printerId, printerName}) =>
          failures.add((reason: reason, printerId: printerId, printerName: printerName)),
      shouldKickDrawer: kickDrawerFor,
      buildEscPos: (printer) async {
        var settings = toThermalSettings(printer);
        final tpl = await _resolveSalePrintTemplate(
          templateId,
          documentType: documentType,
          paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
        );
        settings = _thermalSettingsForTemplate(settings, tpl);
        final isProvisional =
            (documentTitle ?? '').toUpperCase().contains('TẠM');
        final allowKick = openCashDrawer ?? !printOrder.isReprint;
        final kick = !isProvisional &&
            allowKick &&
            PosPrinterPeripheral.shouldOpenDrawerForOrder(
              settings,
              printOrder,
            );
        settings = settings.copyWith(openCashDrawer: kick);
        return _buildSaleEscPosMatchingLocal(
          printOrder: printOrder,
          settings: settings,
          template: tpl,
          branchName: branchName,
          storeAddress: storeAddress,
          storePhone: storePhone,
          mergeSameItems: mergeSameItems,
          vietQrImageUrl: effectiveVietQr,
          documentTitle: documentTitle,
          documentType: documentType,
          // Giá đã gồm thuế: không cộng VAT lần nữa — khớp đường in nội bộ.
          vatAmount: effectiveIncluded ? 0 : effectiveVat,
          vatIncludedInPrice: effectiveIncluded,
        );
      },
    );
    return done(printed);
  }

  perf.mark('storeInfo');
  final thermal = await PosThermalPrinterSettings.load();
  await configF;
  perf.mark('printerConfig');
  perf.done('(chuẩn bị in — phần gửi lệnh = invoicePrint − phần này)');
  var cloudPrinters = PosPrintOrchestrator.instance
      .resolveCloudPrinters(PosCloudDocumentTypes.saleInvoice);
  // Máy này có máy hóa đơn riêng → không gửi thêm sang máy nội bộ của máy bán hàng khác.
  String? ownDeviceOnly;

  // Máy cloud đã in qua cổng nội bộ ở máy này (id chữ thường) — không gửi Agent lần nữa.
  final localCovered = <String>{};
  var localOk = false;
  var localPrintedCount = 0;

  // App: in local khi máy này có cổng hóa đơn (không cần bật Agent).
  // A7/web không có profile → cloud.
  if (!kIsWeb) {
    final saleLocals = (await PosLocalPrintersStore.instance
            .forRoleOnDevice(PosLocalPrinterRoles.saleInvoice))
        .where((p) => !p.isLabel)
        .toList();
    final candidateOf = Map<PosThermalPrinterSettings, PosLocalPrinterProfile>.identity();
    final thermalCandidates = <PosThermalPrinterSettings>[
      for (final p in saleLocals) p.toThermalSettings(),
    ];
    for (var i = 0; i < saleLocals.length; i++) {
      candidateOf[thermalCandidates[i]] = saleLocals[i];
    }
    if (thermalCandidates.isEmpty &&
        thermal.enabled &&
        PosLocalPrintersStore.isOnDeviceDirectPort(thermal.connectionType) &&
        thermal.connectionType != PosThermalConnectionType.sunmi) {
      thermalCandidates.add(thermal);
    }

    if (thermalCandidates.isNotEmpty) {
      ownDeviceOnly = await PosPrintDeviceScope.myDeviceId();
      cloudPrinters = PosPrintOrchestrator.instance.resolveCloudPrinters(
        PosCloudDocumentTypes.saleInvoice,
        ownDeviceOnly: ownDeviceOnly,
      );
      // Ưu tiên máy gắn thẳng vào thiết bị: Sunmi (in native — tránh USB «OK» giả rồi bỏ Sunmi),
      // rồi USB, sau cùng LAN/BT. Máy nhiệt cắm USB ở quầy là máy hóa đơn; trước đây theo thứ tự
      // danh sách nên máy bếp LAN có vai trò Hóa đơn in bill trước. Cùng nhóm giữ thứ tự cũ.
      int rank(PosThermalPrinterSettings s) => switch (s.connectionType) {
            PosThermalConnectionType.sunmi => 0,
            PosThermalConnectionType.usb => 1,
            _ => 2,
          };
      final indexed = [
        for (var i = 0; i < thermalCandidates.length; i++) (i, thermalCandidates[i]),
      ]..sort((a, b) {
          final r = rank(a.$2).compareTo(rank(b.$2));
          return r != 0 ? r : a.$1.compareTo(b.$1);
        });
      thermalCandidates
        ..clear()
        ..addAll(indexed.map((e) => e.$2));
      final isProvisional =
          (documentTitle ?? '').toUpperCase().contains('TẠM');
      for (var i = 0; i < thermalCandidates.length; i++) {
        final cand = thermalCandidates[i];
        final tpl = await _resolveSalePrintTemplate(
          templateId,
          documentType: documentType,
          paperSize: PosPrintPaperSizes.fromWidthMm(cand.paperWidthMm),
        );
        final settings = await _prepareLocalThermalSettings(
          cand,
          tpl,
          order: isProvisional ? null : printOrder,
          allowOpenCashDrawer: openCashDrawer ?? !printOrder.isReprint,
        );
        PosPrinterTransport.lastSunmiError = null;
        final result = await _tryLocalSalePrint(
          printOrder: printOrder,
          settings: settings,
          template: tpl,
          branchName: branchName,
          storeAddress: storeAddress,
          storePhone: storePhone,
          mergeSameItems: mergeSameItems,
          vietQrImageUrl: effectiveVietQr,
          copies: copies,
          // Chỉ báo lỗi/thành công ở máy cuối hoặc khi đã có kết quả gộp.
          showFeedback: false,
          skipDedup: skipDedup || i > 0,
          documentTitle: documentTitle,
          documentType: documentType,
          vatAmount: effectiveIncluded ? 0 : effectiveVat,
          vatIncludedInPrice: effectiveIncluded,
        );
        // Mỗi máy cài vai trò Hóa đơn in 1 bill — 2 máy Hóa đơn thì 2 bill, đúng cài đặt. Máy lỗi là thiếu bill.
        if (result.ok) {
          localOk = true;
          localPrintedCount++;
        } else {
          final own = candidateOf[cand];
          failures.add((
            reason: result == PosPrintSendResult.maybePrinted
                ? PosPrintOrchestrator.maybePrintedMessage
                : _localSaleFailReason(cand, own?.name ?? ''),
            printerId: own?.storePrinterId,
            printerName: own?.name,
          ));
        }
      }
      // Máy cloud trùng máy vừa in (cùng cổng) hoặc do chính máy này làm Agent: đã in /
      // đã thử ở trên — gửi Agent nữa là 2 bill trên một máy.
      final localIds = {for (final p in saleLocals) p.id};
      for (final p in cloudPrinters) {
        final twin =
            await PosLocalPrintersStore.instance.resolveForStorePrinter(p);
        if ((twin != null && localIds.contains(twin.id)) ||
            await PosPrintRole.isAgentForPrinter(p.id)) {
          localCovered.add(p.id.toLowerCase());
        }
      }
      final cloudRest = cloudPrinters
          .where((p) => !localCovered.contains(p.id.toLowerCase()))
          .toList();
      if (localOk && cloudRest.isEmpty) {
        if (showFeedback) {
          NotificationOverlayManager().showSuccess(
            title: printOrder.isReprint ? 'Đã in lại hóa đơn' : 'Đã in hóa đơn',
            message: printOrder.orderNo,
          );
        }
        // Máy thứ 2 lỗi trước đây im lặng (showFeedback:false từng máy) — báo đúng tên máy.
        return done(true);
      }
      if (!localOk && cloudRest.isEmpty && localCovered.isNotEmpty) return done(false);
      // Chỉ bỏ cloud khi không còn máy Agent — Oppo vẫn phải gửi được sang Sunmi.
      if (!localOk && preferDevicePrintOnly && cloudPrinters.isEmpty) return done(false);
    }
  }

  // Bản đệm cấu hình quá hạn vẫn được dùng (tải lại ở nền) → máy in vừa được chia sẻ
  // Agent sẽ trượt đúng lần in đầu. Chưa thấy máy cloud nào → tải lại ngay 1 lần.
  if (cloudPrinters.isEmpty) {
    await PosPrintOrchestrator.instance.refreshConfig(force: true);
    cloudPrinters = PosPrintOrchestrator.instance
        .resolveCloudPrinters(PosCloudDocumentTypes.saleInvoice,
            ownDeviceOnly: ownDeviceOnly);
  }

  // Cloud → Print Agent (app + web). Web bán hàng dùng đường này để giống app.
  if (cloudPrinters.any((p) => !localCovered.contains(p.id.toLowerCase()))) {
    // Không toast «Đang gửi…» — orchestrator đã báo 1 dòng «Đã gửi lệnh in».
    final printed = await PosPrintOrchestrator.instance.dispatchSaleOrder(
      order: printOrder,
      copies: copies,
      referenceNo: printOrder.orderNo.isEmpty ? null : printOrder.orderNo,
      referenceId: printOrder.id,
      showFeedback: showFeedback,
      successTitle: printOrder.isReprint ? 'Đã in lại hóa đơn' : 'Đã in hóa đơn',
      // Bill nội bộ vừa in đã ghi khóa chống in đôi cho đơn này.
      skipDedup: skipDedup || localOk,
      storeName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      mergeSameItems: mergeSameItems,
      documentTitle: documentTitle,
      vatIncludedInPrice: effectiveIncluded,
      vietQrImageUrl: effectiveVietQr,
      overridePrinterId: overridePrinterId,
      overridePrinter: overridePrinter,
      excludePrinterIds: localCovered,
      printedElsewhere: localPrintedCount,
      ownDeviceOnly: ownDeviceOnly,
      onHang: onCloudHang,
      onFailed: (reason, {printerId, printerName}) =>
          failures.add((reason: reason, printerId: printerId, printerName: printerName)),
      shouldKickDrawer: kickDrawerFor,
      buildEscPos: (printer) async {
        var settings = toThermalSettings(printer);
        final tpl = await _resolveSalePrintTemplate(
          templateId,
          documentType: documentType,
          paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
        );
        settings = _thermalSettingsForTemplate(settings, tpl);
        final isProvisional =
            (documentTitle ?? '').toUpperCase().contains('TẠM');
        final allowKick = openCashDrawer ?? !printOrder.isReprint;
        final kick = !isProvisional &&
            allowKick &&
            PosPrinterPeripheral.shouldOpenDrawerForOrder(
              settings,
              printOrder,
            );
        settings = settings.copyWith(openCashDrawer: kick);
        return _buildSaleEscPosMatchingLocal(
          printOrder: printOrder,
          settings: settings,
          template: tpl,
          branchName: branchName,
          storeAddress: storeAddress,
          storePhone: storePhone,
          mergeSameItems: mergeSameItems,
          vietQrImageUrl: effectiveVietQr,
          documentTitle: documentTitle,
          documentType: documentType,
          // Giá đã gồm thuế: không cộng VAT lần nữa — khớp đường in nội bộ.
          vatAmount: effectiveIncluded ? 0 : effectiveVat,
          vatIncludedInPrice: effectiveIncluded,
        );
      },
    );
    if (printed || localOk) return done(true);
    if (preferDevicePrintOnly) return done(false);
    failures.clear();
  }

  // Fallback HTML/PDF: chỉ khi caller cho phép VÀ không phải POS cảm ứng (Android/iOS).
  // Thanh toán không máy in → không mở hộp thoại in hệ thống.
  if (preferDevicePrintOnly || !kIsWeb) {
    if (failures.isNotEmpty) return done(false);
    return fail(PosPrintOrchestrator.instance.configFetchedAt == null ? printNoNetworkMessage : invoiceNoPrinterMessage);
  }

  final saleDate =
      printOrder.saleDate?.toLocal() ?? printOrder.createdAt?.toLocal() ?? DateTime.now();

  // Mẫu Word (A4, giữ bố cục file khách): máy chủ điền dữ liệu → PDF.
  if (template != null && template.isDocx) {
    final ok = await printWithPosDocxTemplate(
      context,
      template: template,
      data: buildSaleOrderPrintData(
        printOrder,
        storeName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        paperSize: template.paperSize,
      ),
      lines: buildSaleOrderPrintLines(printOrder.lines, mergeSameItems: mergeSameItems),
      title: 'Hóa đơn ${printOrder.orderNo.isEmpty ? 'tạm' : printOrder.orderNo}',
    );
    if (ok) return true;
  }

  // Fallback HTML/PDF chỉ trên web khi caller cho phép.
  if (template != null && template.htmlContent.trim().isNotEmpty && !template.isDocx) {
    final html = renderSaleOrderTemplate(
      template.htmlContent,
      printOrder,
      storeName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      paperSize: template.paperSize,
      mergeSameItems: mergeSameItems,
    );
    await showPosHtmlPrintDialog(
      context,
      title: 'Hóa đơn ${printOrder.orderNo.isEmpty ? 'tạm' : printOrder.orderNo}'
          '${printOrder.isReprint ? ' (IN LẠI)' : ''}',
      htmlDocument: html,
      initialCopies: copies,
    );
    return true;
  }

  await showPosPurchaseReceiptPrintDialog(
    context,
    title: 'Hóa đơn ${printOrder.orderNo.isEmpty ? 'tạm' : printOrder.orderNo}'
        '${printOrder.isReprint ? ' (IN LẠI)' : ''}',
    buildPdf: (c) => buildPosSaleOrderPdfBytes(
      orderNo: printOrder.orderNo,
      saleDate: saleDate,
      branchName: branchName,
      createdBy: printOrder.createdBy,
      soldBy: printOrder.soldBy,
      customerName: printOrder.customerName,
      salesChannel: printOrder.salesChannel,
      priceListName: printOrder.priceListName,
      note: printOrder.note,
      paymentMethod: printOrder.paymentMethod,
      subTotal: printOrder.subTotal,
      discount: printOrder.discount,
      total: printOrder.total,
      paidAmount: printOrder.paidAmount,
      balanceDue: printOrder.balanceDue,
      returnedAmount: printOrder.returnedAmount,
      lines: printOrder.lines,
      copies: c,
      mergeSameItems: mergeSameItems,
      printCount: printOrder.printCount,
      dailyOrderIndex: printOrder.dailyOrderIndex,
      dailySalesTotal: printOrder.dailySalesTotal,
    ),
  );
  return true;
}

Future<PosThermalPrinterSettings> _prepareLocalThermalSettings(
  PosThermalPrinterSettings thermal,
  PosPrintTemplate? template, {
  PosSaleOrder? order,
  bool allowOpenCashDrawer = true,
}) async {
  var settings = _thermalSettingsForTemplate(thermal, template);
  settings = await PosPrinterTransport.prepareLocalSettings(settings);
  if (order != null && allowOpenCashDrawer && !order.isReprint) {
    final kick = PosPrinterPeripheral.shouldOpenDrawerForOrder(settings, order);
    settings = settings.copyWith(openCashDrawer: kick);
  } else {
    settings = settings.copyWith(openCashDrawer: false);
  }
  return settings;
}

/// [PosPrintSendResult.maybePrinted]: máy đứt khi đang nhận hóa đơn — dừng, KHÔNG thử lại chế độ chữ khác
/// trên cùng máy (trước đây có thể ra tới 7 bản).
Future<PosPrintSendResult> _tryLocalSalePrint({
  required PosSaleOrder printOrder,
  required PosThermalPrinterSettings settings,
  PosPrintTemplate? template,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  required bool mergeSameItems,
  String? vietQrImageUrl,
  required int copies,
  required bool showFeedback,
  required bool skipDedup,
  String? documentTitle,
  String documentType = PosPrintDocumentTypes.saleInvoice,
  double vatAmount = 0,
  bool vatIncludedInPrice = true,
}) async {
  // Sunmi: luôn in mẫu V2 đã thiết kế. Native chỉ là fallback khi V2 lỗi.
  // Chỉ native khi connectionType = sunmi — không ép máy USB/BT/LAN trên thiết bị Sunmi.
  if (settings.connectionType == PosThermalConnectionType.sunmi) {
    try {
      // HTML legacy không parse được — dùng preset V2 (4 cột), không in HTML 1 x giá.
      final v2 = PosPrintTemplateRuntime.resolveOrPreset(
        template: template,
        documentType: documentType,
        paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
        printerProfile: settings.paperWidthMm <= 58
            ? PosPrintPrinterProfiles.sunmiK58
            : PosPrintPrinterProfiles.sunmiK80,
      );
      debugPrint(
        'SALE PRINT local sunmi parsed=${PosPrintTemplateRuntime.parseTemplate(template) != null} '
        'preset=${v2.blocks.length}blks vat=$vatAmount '
        'tpl=${template?.id ?? "-"} paper=${template?.paperSize ?? "-"}',
      );
      // Luôn in theo mẫu V2 đã thiết kế (kể cả khi có VAT / phụ thu / phí GH).
      final output = PosPrintTemplateRuntime.compileSaleOrder(
        template: v2,
        order: printOrder,
        storeName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        mergeSameItems: mergeSameItems,
        titleOverride: documentTitle,
        vietQrImageUrl: vietQrImageUrl,
        vatAmount: vatAmount,
        vatIncludedInPrice: vatIncludedInPrice,
      );
      final sunmiOk = await PosPrintTemplateRuntime.printCompiledSunmi(
        output: output,
        settings: settings.copyWith(
          connectionType: PosThermalConnectionType.sunmi,
          printerBrand: PosThermalPrinterBrand.sunmi,
        ),
        copies: copies,
      );
      if (sunmiOk) {
        await PosPrinterPeripheral.afterSunmiNativePrint(
          settings,
          openDrawer: settings.openCashDrawer,
        );
        if (showFeedback) {
          NotificationOverlayManager().showSuccess(
            title: printOrder.isReprint ? 'In lại hóa đơn' : 'In hóa đơn',
            message: tr('Máy in Sunmi (mẫu V2)'),
          );
        }
        return PosPrintSendResult.printed;
      }
      final nativeOk = await PosSunmiNativePrint.printSaleOrder(
        printOrder,
        settings: settings.copyWith(
          connectionType: PosThermalConnectionType.sunmi,
          printerBrand: PosThermalPrinterBrand.sunmi,
        ),
        storeName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        mergeSameItems: mergeSameItems,
        copies: copies,
        documentTitle: documentTitle,
      );
      if (nativeOk) {
        await PosPrinterPeripheral.afterSunmiNativePrint(
          settings,
          openDrawer: settings.openCashDrawer,
        );
        if (showFeedback) {
          NotificationOverlayManager().showSuccess(
            title: printOrder.isReprint ? 'In lại hóa đơn' : 'In hóa đơn',
            message: tr('Máy in Sunmi'),
          );
        }
        return PosPrintSendResult.printed;
      }
    } catch (e) {
      debugPrint('Sunmi native sale print failed: $e');
    }
  }

  Future<PosPrintSendResult> attempt(PosThermalPrinterSettings s, {String? qr}) async {
    final v2 = PosPrintTemplateRuntime.resolveOrPreset(
      template: template,
      documentType: documentType,
      paperSize: PosPrintPaperSizes.fromWidthMm(s.paperWidthMm),
      printerProfile: s.paperWidthMm <= 58
          ? PosPrintPrinterProfiles.sunmiK58
          : PosPrintPrinterProfiles.sunmiK80,
    );
    if (v2.blocks.isNotEmpty) {
      final output = PosPrintTemplateRuntime.compileSaleOrder(
        template: v2,
        order: printOrder,
        storeName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        mergeSameItems: mergeSameItems,
        titleOverride: documentTitle,
        vietQrImageUrl: qr ?? vietQrImageUrl,
        vatAmount: vatAmount,
        vatIncludedInPrice: vatIncludedInPrice,
      );
      final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
        output: output,
        settings: s,
      );
      return PosPrintOrchestrator.instance.dispatchLocalEscPosResult(
        bytes: bytes,
        copies: copies,
        showFeedback: false,
        successTitle: printOrder.isReprint ? 'Đã in lại hóa đơn' : 'Đã in hóa đơn',
        settingsOverride: s,
        documentType: documentType,
        skipDedup: skipDedup,
      );
    }
    final bytes = await PosThermalPrinterService.buildSaleOrderEscPosBytes(
      printOrder,
      settings: s,
      storeName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      mergeSameItems: mergeSameItems,
      vietQrImageUrl: qr,
      slipTitle: documentTitle,
    );
    return PosPrintOrchestrator.instance.dispatchLocalEscPosResult(
      bytes: bytes,
      copies: copies,
      showFeedback: false,
      successTitle: printOrder.isReprint ? 'Đã in lại hóa đơn' : 'Đã in hóa đơn',
      settingsOverride: s,
      documentType: documentType,
      referenceId: printOrder.id,
      referenceNo: printOrder.orderNo.isEmpty ? null : printOrder.orderNo,
      skipDedup: skipDedup,
    );
  }

  try {
    final r = await attempt(settings, qr: vietQrImageUrl);
    if (r.ok) {
      if (showFeedback) {
        NotificationOverlayManager().showSuccess(
          title: printOrder.isReprint ? 'In lại hóa đơn' : 'In hóa đơn',
          message: tr('Máy in cục bộ'),
        );
      }
      return r;
    }
    if (r == PosPrintSendResult.maybePrinted) return r;
  } catch (e) {
    debugPrint('Local sale print (primary) failed: $e');
  }

  // Fallback chuỗi chế độ chữ: image lỗi → tcvn3 → cp1258 → utf8 (giữ dấu).
  // Giữ VietQR nếu có; chỉ bỏ QR khi mọi mode kèm QR đều thất bại.
  if (settings.resolvedTextMode == PosThermalTextMode.image ||
      (vietQrImageUrl != null && vietQrImageUrl.isNotEmpty)) {
    const fallbackModes = [
      PosThermalTextMode.tcvn3,
      PosThermalTextMode.cp1258,
      PosThermalTextMode.utf8,
    ];
    for (final keepQr in [true, false]) {
      if (keepQr && (vietQrImageUrl == null || vietQrImageUrl.isEmpty)) {
        continue;
      }
      for (final mode in fallbackModes) {
        if (mode == settings.resolvedTextMode) continue;
        final fallback = settings.copyWith(textMode: mode);
        try {
          final r = await attempt(
            fallback,
            qr: keepQr ? vietQrImageUrl : null,
          );
          if (r.ok) {
            if (showFeedback) {
              NotificationOverlayManager().showSuccess(
                title: printOrder.isReprint ? 'In lại hóa đơn' : 'In hóa đơn',
                message: tr('Máy in cục bộ (${mode.label})'),
              );
            }
            return r;
          }
          if (r == PosPrintSendResult.maybePrinted) return r;
        } catch (e) {
          debugPrint('Local sale print ($mode keepQr=$keepQr) fallback failed: $e');
        }
      }
    }
  }

  if (showFeedback) {
    NotificationOverlayManager().showError(
      title: 'In thất bại',
      message: tr('Không in được hóa đơn trên máy in cục bộ'),
    );
  }
  return PosPrintSendResult.notSent;
}

/// Server cũ chưa có record-print-lite → dùng bản đầy đủ, khỏi thử lại mỗi lần in.
bool _printLiteUnsupported = false;

bool _isPagePrintTemplate(PosPrintTemplate? t) =>
    t != null &&
    !t.isDocx &&
    (t.paperSize == PosPrintPaperSizes.a4 || t.paperSize == PosPrintPaperSizes.a5) &&
    t.htmlContent.trim().startsWith('<');

/// Mẫu khổ trang chỉ mở hộp xem trước — chưa ghi lần in (đếm +1 cục bộ để in «lần thứ …»).
PosSaleOrder _peekPrintOrder(PosSaleOrder order) {
  if (order.id.isEmpty || order.status != 'Completed' || order.id.startsWith('offline-')) {
    return order;
  }
  return order.copyWithPrintContext(printCount: order.printCount + 1);
}

/// Ghi lần in khi người dùng thật sự bấm «In» trong hộp xem trước A4/A5.
Future<void> _recordPagePrinted(PosSaleOrder order) async {
  if (order.id.isEmpty || order.status != 'Completed' || order.id.startsWith('offline-')) return;
  try {
    await ApiService().recordPosSalePrint(order.id);
  } catch (e) {
    debugPrint('recordPosSalePrint (A4/A5) error: $e');
  }
}

/// Tiền mặt khách đưa / tiền thừa chỉ có trên máy vừa thu tiền (máy chủ không lưu) — đơn đọc lại từ máy chủ
/// (record-print trả cả đơn) phải mang theo, không thì bản in ngay sau thanh toán mất «Khách đưa / Tiền thừa».
PosSaleOrder keepPayPrintContext(PosSaleOrder from, PosSaleOrder resolved) {
  final keepCash = from.cashTendered > 0 && resolved.cashTendered <= 0;
  final keepQr = (from.transferQrUrl ?? '').isNotEmpty && (resolved.transferQrUrl ?? '').isEmpty;
  if (!keepCash && !keepQr) return resolved;
  return resolved.copyWithPrintContext(
    cashTendered: keepCash ? from.cashTendered : null,
    changeAmount: keepCash ? from.changeAmount : null,
    transferQrUrl: keepQr ? from.transferQrUrl : null,
    transferQrAmount: keepQr ? from.transferQrAmount : null,
  );
}

/// Ghi lần in đầu lên máy chủ sau khi đã gửi lệnh in (không chặn giấy ra). Máy chủ cũ không có
/// record-print-lite → dùng record-print đầy đủ.
Future<void> _recordFirstPrintInBackground(String orderId) async {
  try {
    final res = await ApiService().recordPosSalePrintLite(orderId);
    if (res['isSuccess'] == true) return;
    final code = res['statusCode'];
    if (code == 404 || code == 405) {
      _printLiteUnsupported = true;
      await ApiService().recordPosSalePrint(orderId);
      return;
    }
    debugPrint('recordPosSalePrintLite (nền) failed: ${res['message']}');
  } catch (e) {
    debugPrint('recordPosSalePrintLite (nền) error: $e');
  }
}

Future<PosSaleOrder> _resolvePrintOrder(PosSaleOrder order) async =>
    keepPayPrintContext(order, await _resolvePrintOrderCore(order));

Future<PosSaleOrder> _resolvePrintOrderCore(PosSaleOrder order) async {
  if (order.id.isEmpty || order.status != 'Completed') return order;
  // Hóa đơn tạm bán lúc mất mạng (OFF-…) chưa có trên máy chủ — không gọi mạng (chờ hết giờ mới in) và
  // không để lỗi 404 làm tắt «record-print-lite» cho mọi lần in sau.
  if (order.id.startsWith('offline-')) return order;
  // Lần in ĐẦU (đơn vừa thanh toán, chưa in lần nào) đã đủ dòng: in ngay với «lần 1», ghi lần in chạy nền.
  // Bill nhiệt không dùng STT / doanh số ngày; chờ record-print-lite làm Sunmi ra giấy chậm thêm ~0,5 s sau
  // thanh toán (T1 demopos 22/12/2026). Mẫu chọn riêng của đơn đã nằm sẵn trong [order.printTemplateId].
  if (order.printCount == 0 && order.lines.isNotEmpty && !_printLiteUnsupported) {
    unawaited(_recordFirstPrintInBackground(order.id));
    return order.copyWithPrintContext(printCount: 1);
  }
  // Đơn đã có đủ dòng (in ngay sau thanh toán) → chỉ cần context in, không tải lại cả đơn.
  if (order.lines.isNotEmpty && !_printLiteUnsupported) {
    try {
      final res = await ApiService().recordPosSalePrintLite(order.id);
      if (res['isSuccess'] == true && res['data'] is Map) {
        final d = Map<String, dynamic>.from(res['data'] as Map);
        int toInt(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
        double toDouble(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
        final count = toInt(d['printCount']);
        final tpl = (d['printTemplateId'] ?? '').toString();
        return order.copyWithPrintContext(
          printCount: count > 0 ? count : order.printCount + 1,
          dailyOrderIndex: toInt(d['dailyOrderIndex']),
          dailySalesTotal: toDouble(d['dailySalesTotal']),
          printTemplateIdOverride: tpl.isEmpty ? null : tpl,
        );
      }
      final code = res['statusCode'];
      if (code == 404 || code == 405) _printLiteUnsupported = true;
      debugPrint('recordPosSalePrintLite failed: ${res['message']}');
    } catch (e) {
      debugPrint('recordPosSalePrintLite error: $e');
    }
  }
  try {
    final res = await ApiService().recordPosSalePrint(order.id);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final data = Map<String, dynamic>.from(res['data'] as Map);
      final fromApi = PosSaleOrder.fromJson(data);
      final count = fromApi.printCount > 0
          ? fromApi.printCount
          : order.printCount + 1;
      if (fromApi.lines.isEmpty && order.lines.isNotEmpty) {
        return order.copyWithPrintContext(
          printCount: count,
          dailyOrderIndex: fromApi.dailyOrderIndex,
          dailySalesTotal: fromApi.dailySalesTotal,
        );
      }
      return fromApi.printCount > 0
          ? fromApi
          : fromApi.copyWithPrintContext(printCount: count);
    }
    debugPrint('recordPosSalePrint failed: ${res['message']}');
  } catch (e) {
    debugPrint('recordPosSalePrint error: $e');
  }
  return order.copyWithPrintContext(printCount: order.printCount + 1);
}

/// In phiếu trả hàng (mẫu SaleReturn gọn) — không ghi đếm lần in hóa đơn gốc.
Future<bool> printPosSaleReturn({
  required BuildContext context,
  required PosSaleOrder sourceOrder,
  required List<PosSaleOrderLine> returnLines,
  required double refundTotal,
  String? note,
  String? refundPaymentMethod,
  /// Số phiếu trả TH… máy chủ cấp — in cùng số HĐ gốc (trước đây phiếu chỉ có số HĐ gốc).
  String? returnNo,
}) async {
  if (returnLines.isEmpty || refundTotal <= 0) return false;
  final slip = PosSaleOrder(
    id: '',
    orderNo: sourceOrder.orderNo,
    returnSlipNo: (returnNo ?? '').trim().isEmpty ? null : returnNo!.trim(),
    status: 'Return',
    subTotal: refundTotal,
    discount: 0,
    total: refundTotal,
    paidAmount: refundTotal,
    paymentMethod: refundPaymentMethod ?? sourceOrder.paymentMethod,
    customerName: sourceOrder.customerName,
    customerPhone: sourceOrder.customerPhone ?? sourceOrder.deliveryPhone,
    note: note,
    saleDate: DateTime.now(),
    soldBy: sourceOrder.soldBy,
    createdBy: sourceOrder.createdBy,
    lines: returnLines,
    serviceResourceName: sourceOrder.serviceResourceName,
    serviceAreaName: sourceOrder.serviceAreaName,
  );
  return printPosSaleOrder(
    context: context,
    order: slip,
    documentTitle: 'PHIẾU TRẢ HÀNG',
    documentType: PosPrintDocumentTypes.saleReturn,
    preferDevicePrintOnly: true,
    openCashDrawer: false,
    mergeSameItems: false,
    showFeedback: true,
    skipDedup: true,
  );
}
