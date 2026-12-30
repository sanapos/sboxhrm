import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../models/pos_sale_order.dart';
import '../models/pos_store_printer.dart';
import '../services/pos_product_printer_service.dart';
import '../widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'pos_html_print.dart';
import 'pos_kitchen_fanout.dart';
import 'pos_print_template_runtime.dart';
import 'pos_print_config_session.dart';
import 'pos_local_printers_store.dart';
import 'pos_device_product_printers.dart';
import 'pos_print_device_scope.dart';
import 'pos_print_orchestrator.dart';
import 'pos_print_template_renderer.dart';
import 'pos_printer_readiness.dart';
import 'pos_printer_transport.dart';
import 'pos_store_printer_mapper.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_usb_printer.dart';

/// Phương thức in phiếu xuất kho khi thử lại.
enum WarehouseSlipPrintMethod {
  assigned('Máy in gán SP'),
  pickPrinter('Chọn máy in cửa hàng'),
  localThermal('Máy in trên máy này (LAN / Bluetooth)'),
  htmlPreview('Xem HTML / In A4-A5');

  const WarehouseSlipPrintMethod(this.label);
  final String label;
}

enum PendingWarehousePrintReason {
  noPrinterAssignment('Chưa gán máy in'),
  printerNotFound('Máy in không tồn tại'),
  dispatchFailed('Gửi lệnh in thất bại');

  const PendingWarehousePrintReason(this.label);
  final String label;
}

/// Chống bấm báo bếp chồng khi cùng phiếu (dedupRef) đang gửi.
final _kitchenCompactInFlight = <String, Future<bool>>{};

/// Phiếu treo chưa in được — hiển thị trên màn thu ngân.
class PendingWarehousePrintJob {
  PendingWarehousePrintJob({
    required this.id,
    required this.order,
    this.printerId,
    this.printerName = '',
    this.errorMessage,
    this.reason = PendingWarehousePrintReason.dispatchFailed,
    DateTime? createdAt,
    this.tabId,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final int? tabId;
  final PosSaleOrder order;
  final String? printerId;
  final String printerName;
  final String? errorMessage;
  final PendingWarehousePrintReason reason;
  final DateTime createdAt;

  List<PosSaleOrderLine> get lines => order.lines;

  String get lineSummary {
    final names = lines
        .map((l) => '${l.productName} × ${formatWarehouseQty(l.qty)}')
        .take(3)
        .join(', ');
    if (lines.length > 3) return '$names…';
    return names;
  }

  String get orderLabel =>
      order.orderNo.isEmpty ? 'Giỏ tạm' : order.orderNo;
}

String formatWarehouseQty(double qty) {
  if (qty == qty.roundToDouble()) return qty.toStringAsFixed(0);
  return qty.toStringAsFixed(2);
}

/// Kết quả in theo từng máy in.
class WarehouseSlipPrinterAttempt {
  const WarehouseSlipPrinterAttempt({
    required this.lines,
    this.printerId,
    this.printerName = '',
    this.success = false,
    this.errorMessage,
    this.reason = PendingWarehousePrintReason.dispatchFailed,
  });

  final String? printerId;
  final String printerName;
  final List<PosSaleOrderLine> lines;
  final bool success;
  final String? errorMessage;
  final PendingWarehousePrintReason reason;
}

/// Kết quả in phiếu báo xuất kho.
class WarehouseSlipPrintResult {
  const WarehouseSlipPrintResult({
    this.attempts = const [],
    this.noPrinterLines = const [],
  });

  final List<WarehouseSlipPrinterAttempt> attempts;
  final List<PosSaleOrderLine> noPrinterLines;

  int get successCount => attempts.where((a) => a.success).length;

  int get failCount => attempts.where((a) => !a.success).length;

  bool get anySuccess => successCount > 0;

  bool get hasFailures =>
      failCount > 0 || noPrinterLines.isNotEmpty;

  List<PosSaleOrderLine> get printedLines => attempts
      .where((a) => a.success)
      .expand((a) => a.lines)
      .toList();

  List<WarehouseSlipPrinterAttempt> get failedAttempts =>
      attempts.where((a) => !a.success).toList();

  List<String> get successPrinterNames =>
      attempts.where((a) => a.success).map((a) => a.printerName).toList();

  List<String> get failedPrinterNames =>
      attempts.where((a) => !a.success).map((a) => a.printerName).toList();

  String summaryMessage({required int lineCount}) {
    if (successCount == 0 && failCount == 0 && noPrinterLines.isNotEmpty) {
      final names = noPrinterLines
          .map((l) => l.productName)
          .toSet()
          .take(3)
          .join(', ');
      final extra = noPrinterLines.map((l) => l.productName).toSet().length > 3
          ? '…'
          : '';
      return 'Chưa gán máy in: $names$extra. Vào Thiết lập SBOX › Máy in để gán món cho máy in.';
    }
    if (successCount > 0 && failCount == 0 && noPrinterLines.isEmpty) {
      return successCount > 1
          ? 'Đã gửi $successCount phiếu tới ${successPrinterNames.join(', ')}'
          : 'Phiếu xuất kho đã gửi tới ${successPrinterNames.isNotEmpty ? successPrinterNames.first : 'máy in'}';
    }
    final parts = <String>[];
    if (successCount > 0) {
      parts.add('Thành công: ${successPrinterNames.join(', ')}');
    }
    if (failCount > 0) {
      parts.add('Lỗi: ${failedPrinterNames.join(', ')}');
    }
    if (noPrinterLines.isNotEmpty) {
      final names =
          noPrinterLines.map((l) => l.productName).toSet().take(2).join(', ');
      parts.add('Chưa gán máy in: $names');
    }
    return parts.join(' · ');
  }

  List<PendingWarehousePrintJob> toPendingJobs({
    required PosSaleOrder order,
    int? tabId,
  }) {
    final jobs = <PendingWarehousePrintJob>[];
    var seq = 0;
    for (final attempt in failedAttempts) {
      jobs.add(
        PendingWarehousePrintJob(
          id: '${DateTime.now().millisecondsSinceEpoch}_${seq++}',
          tabId: tabId,
          order: orderWithLines(order, attempt.lines),
          printerId: attempt.printerId,
          printerName: attempt.printerName,
          errorMessage: attempt.errorMessage,
          reason: attempt.reason,
        ),
      );
    }
    if (noPrinterLines.isNotEmpty) {
      jobs.add(
        PendingWarehousePrintJob(
          id: '${DateTime.now().millisecondsSinceEpoch}_nopr',
          tabId: tabId,
          order: orderWithLines(order, noPrinterLines),
          reason: PendingWarehousePrintReason.noPrinterAssignment,
          errorMessage: 'Chưa gán máy in cho sản phẩm',
        ),
      );
    }
    return jobs;
  }
}

PosSaleOrder orderWithLines(PosSaleOrder order, List<PosSaleOrderLine> lines) =>
    PosSaleOrder(
      id: order.id,
      orderNo: order.orderNo,
      status: order.status,
      note: order.note,
      customerName: order.customerName,
      lines: lines,
      lineCount: lines.length,
      saleDate: order.saleDate,
      createdAt: order.createdAt,
    );

String warehouseLineKey(PosSaleOrderLine line) =>
    '${line.productId}|${line.variantId ?? ''}';

/// Lọc dòng đơn — bỏ phần đã báo kho trước đó.
PosSaleOrder filterWarehouseSlipOrder(
  PosSaleOrder order,
  Map<String, double> alreadyPrinted,
) {
  if (alreadyPrinted.isEmpty) return order;
  final lines = <PosSaleOrderLine>[];
  for (final line in order.lines) {
    final skip = alreadyPrinted[warehouseLineKey(line)] ?? 0;
    final pending = line.qty - skip;
    if (pending <= 0) continue;
    lines.add(
      PosSaleOrderLine(
        id: line.id,
        productId: line.productId,
        variantId: line.variantId,
        productName: line.productName,
        unitName: line.unitName,
        qty: pending,
        unitPrice: line.unitPrice,
        discountAmount: line.discountAmount,
        lineTotal: line.lineTotal,
        lineNote: line.lineNote,
      ),
    );
  }
  return orderWithLines(order, lines);
}

/// Tạo đơn tạm từ giỏ hàng để in phiếu báo xuất kho trước thanh toán.
PosSaleOrder buildWarehouseSlipOrderFromCart({
  required List<PosSaleOrderLine> lines,
  String? note,
  String? customerName,
}) =>
    PosSaleOrder(
      id: '',
      orderNo: 'TẠM',
      status: 'Draft',
      note: note,
      customerName: customerName,
      lines: lines,
      lineCount: lines.length,
    );

PosThermalPrinterSettings _thermalSettingsForTemplate(
  PosThermalPrinterSettings settings,
  PosPrintTemplate? template,
) {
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

String slipTitleFromTemplate(PosPrintTemplate? template, {String? override}) {
  if (override != null && override.trim().isNotEmpty) return override.trim();
  if (template == null) return warehouseSlipDefaultTitle();
  final v2 = PosPrintTemplateRuntime.parseTemplate(template);
  if (v2 != null) {
    // Ưu tiên tiêu đề cố định trong block text của preset StockIssue.
    for (final b in v2.blocks) {
      if (b.type == PosPrintBlockType.field && b.field == 'Tieu_De_In') {
        break;
      }
      if (b.type == PosPrintBlockType.text &&
          (b.text ?? '').contains('XUẤT KHO')) {
        return b.text!.trim();
      }
    }
  }
  final html = template.htmlContent;
  final h1 = RegExp(r'<h1[^>]*>([^<]+)</h1>', caseSensitive: false)
      .firstMatch(html)
      ?.group(1)
      ?.trim();
  if (h1 != null &&
      h1.isNotEmpty &&
      !h1.contains('{{') &&
      !RegExp(r'kh[oổ]\s*k\d+', caseSensitive: false).hasMatch(h1)) {
    return h1;
  }
  // Không dùng tên mẫu («KHỔ K80 - MẪU 1») làm tiêu đề phiếu.
  return warehouseSlipDefaultTitle();
}

/// Tiêu đề phiếu báo chế biến (F&B).
String kitchenSendSlipTitle() => 'PHIẾU BÁO CHẾ BIẾN';

/// Tiêu đề phiếu hủy món đã báo bếp.
String kitchenCancelSlipTitle() => 'PHIẾU HỦY BẾP';

Future<List<int>> _buildWarehouseEscPosBytes({
  required PosSaleOrder order,
  required PosStorePrinter printer,
  required List<PosSaleOrderLine> lines,
  required PosPrintTemplate? template,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  String? slipTitleOverride,
}) async {
  var settings = toThermalSettings(printer);
  settings = _thermalSettingsForTemplate(settings, template);
  final title = slipTitleFromTemplate(template, override: slipTitleOverride);
  final v2 = PosPrintTemplateRuntime.resolveOrPreset(
    template: template,
    documentType: PosPrintDocumentTypes.stockIssue,
    paperSize: settings.paperSize,
    printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
      paperSize: settings.paperSize,
      isSunmi: settings.connectionType == PosThermalConnectionType.sunmi ||
          settings.printerBrand == PosThermalPrinterBrand.sunmi,
      isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
    ),
  );
  final output = PosPrintTemplateRuntime.compileStockIssue(
    template: v2,
    order: order,
    lines: lines,
    storeName: branchName,
    storeAddress: storeAddress,
    storePhone: storePhone,
    titleOverride: title,
  );
  return PosPrintTemplateRuntime.buildCompiledEscPosBytes(
    output: output,
    settings: settings,
  );
}

Future<bool> _dispatchWarehouseBytes({
  required PosStorePrinter printer,
  required List<int> bytes,
  required PosSaleOrder order,
  bool waitForCompletion = true,
  bool preferDirectPrint = false,
}) async {
  // In lại / nội bộ: chỉ khi có profile máy nội bộ trên máy này.
  // LAN từ Agent/cloud (không có local) → không TCP, đi cloud.
  if (!kIsWeb) {
    final ownedLocal =
        await PosLocalPrintersStore.instance.resolveForStorePrinter(
      printer,
      exactPort: true,
    );
    final onDevice = ownedLocal != null &&
        PosLocalPrintersStore.profileAllowsDirectLocal(ownedLocal);
    final tryDirect = onDevice;

    if (tryDirect) {
      final settings = (onDevice
              ? ownedLocal.toThermalSettings()
              : toThermalSettings(printer))
          .copyWith(openCashDrawer: false);
      final ok = await PosPrintOrchestrator.instance.dispatchLocalEscPos(
        bytes: bytes,
        showFeedback: false,
        successTitle: 'In phiếu xuất kho',
        settingsOverride: settings,
        skipDedup: true,
        waitForCompletion: waitForCompletion,
      );
      if (ok) return true;
      if (!preferDirectPrint && (onDevice || printer.isDeviceLocal)) {
        return false;
      }
    }
  }

  return PosPrintOrchestrator.instance.dispatchEscPos(
    documentType: PosCloudDocumentTypes.stockIssue,
    bytes: bytes,
    printerId: printer.id,
    referenceNo: order.orderNo.isEmpty ? null : order.orderNo,
    referenceId: order.id.isEmpty ? null : order.id,
    showFeedback: false,
    successTitle: 'In phiếu xuất kho',
    waitForCompletion: waitForCompletion,
    skipDedup: order.id.isEmpty || preferDirectPrint,
  );
}

/// Cloud → Agent Sunmi: JSON native (cùng mẫu in local), không gửi ESC/POS.
Future<bool> _dispatchWarehouseNativeCloud({
  required PosStorePrinter printer,
  required PosSaleOrder order,
  required List<PosSaleOrderLine> lines,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  String? slipTitle,
  bool waitForCompletion = true,
}) {
  return PosPrintOrchestrator.instance.enqueueWarehouseSlipJson(
    printer: printer,
    order: order,
    lines: lines,
    storeName: branchName,
    storeAddress: storeAddress,
    storePhone: storePhone,
    slipTitle: slipTitle,
    waitForCompletion: waitForCompletion,
  );
}

/// In phiếu báo xuất kho theo máy in gán cho từng sản phẩm.
///
/// Khi đã bật máy in cục bộ (Sunmi/BT/LAN): in local trước.
/// Nếu vẫn còn SP gán máy in cửa hàng (bếp/kho), tiếp tục gửi cloud.
Future<WarehouseSlipPrintResult> printWarehouseSlipForOrder({
  required PosSaleOrder order,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  String? templateId,
  bool forceRefreshConfig = false,
  bool waitForCompletion = true,
  String? slipTitleOverride,
}) async {
  if (order.lines.isEmpty) {
    return const WarehouseSlipPrintResult();
  }

  if (forceRefreshConfig) {
    PosPrintConfigSession.instance.invalidate();
  }
  await PosPrintConfigSession.instance.warmUp(warehouseTemplateId: templateId);
  final template =
      await PosPrintConfigSession.instance.warehouseTemplate(templateId);

  final svc = PosProductPrinterService.instance;
  await svc.preload(force: true);
  final groups = <String, List<PosSaleOrderLine>>{};
  final noPrinterLines = <PosSaleOrderLine>[];

  await PosPrintOrchestrator.instance.refreshConfig();
  final stockCapableIds = <String>{
    for (final p in PosPrintOrchestrator.instance.printers)
      if (p.documentTypes.contains(PosCloudDocumentTypes.stockIssue) ||
          p.documentTypes.contains(PosLocalPrinterRoles.stockIssue))
        p.id.toLowerCase(),
  };

  final printerIds = await Future.wait(
    order.lines.map((line) async => (
          line: line,
          printerId: await svc.resolvePrinterId(line.productId),
        )),
  );

  for (final row in printerIds) {
    final pid = row.printerId;
    if (pid == null || pid.isEmpty) {
      noPrinterLines.add(row.line);
      continue;
    }
    if (await PosPrintDeviceScope.canExactLocal(
      pid,
      documentRole: PosLocalPrinterRoles.stockIssue,
    )) {
      groups.putIfAbsent(pid, () => []).add(row.line);
      continue;
    }
    final agent = await PosPrintDeviceScope.agentFacingPrinter(pid);
    if (agent != null &&
        stockCapableIds.contains(agent.id.toLowerCase())) {
      groups.putIfAbsent(agent.id, () => []).add(row.line);
      continue;
    }
    noPrinterLines.add(row.line);
  }

  final attempts = <WarehouseSlipPrinterAttempt>[];

  // Món chưa gán: chỉ đổ vào máy kho khi cửa hàng có đúng 1 máy Xuất kho (không phải máy gửi).
  final stockCloud = await PosPrintDeviceScope.excludeSenderLocals(
    PosPrintOrchestrator.instance
        .resolvePrinters(PosCloudDocumentTypes.stockIssue),
  );
  if (noPrinterLines.isNotEmpty && stockCloud.length == 1) {
    groups.putIfAbsent(stockCloud.first.id, () => []).addAll(noPrinterLines);
    noPrinterLines.clear();
  }

  if (groups.isEmpty) {
    if (stockCloud.length > 1 && noPrinterLines.isNotEmpty) {
      return WarehouseSlipPrintResult(
        attempts: [
          WarehouseSlipPrinterAttempt(
            printerName: 'Xuất kho',
            lines: noPrinterLines,
            errorMessage:
                'Nhiều máy xuất kho — gán món cho đúng máy, không in hết lên máy đầu.',
            reason: PendingWarehousePrintReason.printerNotFound,
          ),
        ],
        noPrinterLines: noPrinterLines,
      );
    } else if (noPrinterLines.isNotEmpty || order.lines.isNotEmpty) {
      // Không cấu hình máy xuất kho → báo rõ, không đẩy sang bếp/Sunmi.
      return WarehouseSlipPrintResult(
        attempts: [
          WarehouseSlipPrinterAttempt(
            printerName: 'Xuất kho',
            lines: order.lines,
            errorMessage:
                'Chưa có máy in vai trò «Báo xuất kho». Vào Thiết lập SBOX › Máy in, sửa máy nhiệt rồi bật Báo xuất kho.',
            reason: PendingWarehousePrintReason.printerNotFound,
          ),
        ],
        noPrinterLines: order.lines,
      );
    } else {
      return const WarehouseSlipPrintResult();
    }
  }

  for (final entry in groups.entries) {
    PosStorePrinter? printer;
    for (final p in PosPrintOrchestrator.instance.printers) {
      if (p.id == entry.key) {
        printer = p;
        break;
      }
    }
    if (printer == null) {
      attempts.add(
        WarehouseSlipPrinterAttempt(
          printerId: entry.key,
          lines: entry.value,
          errorMessage: 'Máy in không còn trong cấu hình cửa hàng',
          reason: PendingWarehousePrintReason.printerNotFound,
        ),
      );
      continue;
    }

    final bytes = await _buildWarehouseEscPosBytes(
      order: order,
      printer: printer,
      lines: entry.value,
      template: template,
      branchName: branchName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      slipTitleOverride: slipTitleOverride,
    );

    final title = slipTitleFromTemplate(template, override: slipTitleOverride);
    final ok = printer.isSunmi
        ? await _dispatchWarehouseNativeCloud(
            printer: printer,
            order: order,
            lines: entry.value,
            branchName: branchName,
            storeAddress: storeAddress,
            storePhone: storePhone,
            slipTitle: title,
            waitForCompletion: waitForCompletion,
          )
        : await _dispatchWarehouseBytes(
            printer: printer,
            bytes: bytes,
            order: order,
            waitForCompletion: waitForCompletion,
          );

    attempts.add(
      WarehouseSlipPrinterAttempt(
        printerId: printer.id,
        printerName: printer.name,
        lines: entry.value,
        success: ok,
        errorMessage: ok
            ? null
            : 'Không in được trên ${printer.name}. Kiểm tra Print Agent hoặc kết nối máy in.',
        reason: PendingWarehousePrintReason.dispatchFailed,
      ),
    );
  }

  return WarehouseSlipPrintResult(
    attempts: attempts,
    // Đã in đủ trên máy cục bộ → không treo SP chưa gán máy cloud.
    noPrinterLines: noPrinterLines,
  );
}

Future<bool> _tryLocalWarehousePrint({
  required PosSaleOrder order,
  required List<PosSaleOrderLine> lines,
  required PosPrintTemplate? template,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  required PosThermalPrinterSettings thermal,
  String? slipTitleOverride,
}) async {
  var settings = _thermalSettingsForTemplate(thermal, template);
  settings = await PosPrinterTransport.prepareLocalSettings(settings);
  final title = slipTitleFromTemplate(template, override: slipTitleOverride);
  final v2 = PosPrintTemplateRuntime.resolveOrPreset(
    template: template,
    documentType: PosPrintDocumentTypes.stockIssue,
    paperSize: settings.paperSize,
    printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
      paperSize: settings.paperSize,
      isSunmi: settings.connectionType == PosThermalConnectionType.sunmi ||
          settings.printerBrand == PosThermalPrinterBrand.sunmi,
      isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
    ),
  );
  final output = PosPrintTemplateRuntime.compileStockIssue(
    template: v2,
    order: order,
    lines: lines,
    storeName: branchName,
    storeAddress: storeAddress,
    storePhone: storePhone,
    titleOverride: title,
  );

  if (settings.connectionType == PosThermalConnectionType.sunmi) {
    try {
      final sunmiOk = await PosPrintTemplateRuntime.printCompiledSunmi(
        output: output,
        settings: settings.copyWith(
          connectionType: PosThermalConnectionType.sunmi,
          printerBrand: PosThermalPrinterBrand.sunmi,
        ),
        kitchenFeed: true,
      );
      if (sunmiOk) return true;
    } catch (e) {
      debugPrint('Sunmi StockIssue compile print failed: $e');
    }
  }

  try {
    final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
      output: output,
      settings: settings,
    );
    return PosPrintOrchestrator.instance.dispatchLocalEscPos(
      bytes: bytes,
      showFeedback: false,
      successTitle: title,
      settingsOverride: settings,
      documentType: PosPrintDocumentTypes.stockIssue,
      referenceId: order.id.isEmpty ? null : order.id,
      referenceNo: order.orderNo.isEmpty ? null : order.orderNo,
      skipDedup: order.id.isEmpty,
    );
  } catch (e) {
    debugPrint('Local warehouse StockIssue ESC/POS failed: $e');
    return false;
  }
}

/// In một job treo với phương thức do thu ngân chọn.
Future<WarehouseSlipPrintResult> printWarehouseSlipWithMethod({
  required BuildContext context,
  required PosSaleOrder order,
  required WarehouseSlipPrintMethod method,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  String? templateId,
  String? overridePrinterId,
}) async {
  if (order.lines.isEmpty) {
    return const WarehouseSlipPrintResult();
  }

  await PosPrintConfigSession.instance.warmUp(warehouseTemplateId: templateId);
  final template =
      await PosPrintConfigSession.instance.warehouseTemplate(templateId);

  switch (method) {
    case WarehouseSlipPrintMethod.assigned:
      return printWarehouseSlipForOrder(
        order: order,
        branchName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        templateId: templateId,
      );

    case WarehouseSlipPrintMethod.pickPrinter:
      final printerId = overridePrinterId?.trim();
      if (printerId == null || printerId.isEmpty) {
        return const WarehouseSlipPrintResult();
      }
      PosStorePrinter? printer;
      for (final p in PosPrintOrchestrator.instance.printers) {
        if (p.id.toLowerCase() == printerId.toLowerCase()) {
          printer = p;
          break;
        }
      }
      if (printer == null) {
        return WarehouseSlipPrintResult(
          attempts: [
            WarehouseSlipPrinterAttempt(
              printerId: printerId,
              lines: order.lines,
              errorMessage: 'Không tìm thấy máy in',
              reason: PendingWarehousePrintReason.printerNotFound,
            ),
          ],
        );
      }
      // In lại chọn máy: in toàn bộ dòng lên máy đã chọn — bỏ gán SP→máy in.
      final bytes = await _buildWarehouseEscPosBytes(
        order: order,
        printer: printer,
        lines: order.lines,
        template: template,
        branchName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
      );
      final ok = await _dispatchWarehouseBytes(
        printer: printer,
        bytes: bytes,
        order: order,
        preferDirectPrint: true,
      );
      return WarehouseSlipPrintResult(
        attempts: [
          WarehouseSlipPrinterAttempt(
            printerId: printer.id,
            printerName: printer.name,
            lines: order.lines,
            success: ok,
            errorMessage: ok ? null : 'In thất bại trên ${printer.name}',
          ),
        ],
      );

    case WarehouseSlipPrintMethod.localThermal:
      final thermal = await PosThermalPrinterSettings.load();
      if (!thermal.enabled) {
        return WarehouseSlipPrintResult(
          attempts: [
            WarehouseSlipPrinterAttempt(
              lines: order.lines,
              errorMessage: 'Chưa bật máy in nào trên máy này. Vào Thiết lập SBOX › Máy in',
              reason: PendingWarehousePrintReason.dispatchFailed,
            ),
          ],
        );
      }
      final ok = await _tryLocalWarehousePrint(
        order: order,
        lines: order.lines,
        template: template,
        branchName: branchName,
        storeAddress: storeAddress,
        storePhone: storePhone,
        thermal: thermal,
      );
      return WarehouseSlipPrintResult(
        attempts: [
          WarehouseSlipPrinterAttempt(
            printerName: 'Máy in trên máy này',
            lines: order.lines,
            success: ok,
            errorMessage: ok ? null : 'Không kết nối được máy in trên máy này',
          ),
        ],
      );

    case WarehouseSlipPrintMethod.htmlPreview:
      if (template != null && template.htmlContent.trim().isNotEmpty) {
        final html = renderWarehouseSlipTemplate(
          template.htmlContent,
          order,
          storeName: branchName,
          storeAddress: storeAddress,
          storePhone: storePhone,
          paperSize: template.paperSize,
          titleOverride: slipTitleFromTemplate(template),
        );
        if (context.mounted) {
          await showPosHtmlPrintDialog(
            context,
            title:
                'Phiếu xuất kho ${order.orderNo.isEmpty ? 'tạm' : order.orderNo}',
            htmlDocument: html,
          );
        }
        return WarehouseSlipPrintResult(
          attempts: [
            WarehouseSlipPrinterAttempt(
              printerName: 'HTML',
              lines: order.lines,
              success: true,
            ),
          ],
        );
      }
      return WarehouseSlipPrintResult(
        attempts: [
          WarehouseSlipPrinterAttempt(
            lines: order.lines,
            errorMessage: 'Chưa có mẫu HTML phiếu xuất kho',
            reason: PendingWarehousePrintReason.dispatchFailed,
          ),
        ],
      );
  }
}

@Deprecated('Use printWarehouseSlipForOrder')
Future<bool> printKitchenTicketsForOrder({
  required PosSaleOrder order,
  String? branchName,
  String? storeAddress,
  String? storePhone,
  String? templateId,
}) async {
  final r = await printWarehouseSlipForOrder(
    order: order,
    branchName: branchName,
    storeAddress: storeAddress,
    storePhone: storePhone,
    templateId: templateId,
  );
  return r.anySuccess;
}

/// Dòng món trên phiếu bếp ngắn.
class KitchenTicketLine {
  const KitchenTicketLine({
    required this.productName,
    required this.qty,
    this.unitName,
    this.note,
    this.productId,
    this.sentBefore,
    this.lineKey,
    this.calledAt,
  });

  final String productName;
  final double qty;
  final String? unitName;
  final String? note;
  /// Dùng để tra máy in gán riêng cho SP/nhóm hàng (báo bếp đa máy in).
  final String? productId;

  /// SL của dòng này đã báo bếp TRƯỚC lần gửi này (mốc phần đang báo).
  ///
  /// Bán 1 phần → báo bếp → thêm 1 phần → báo bếp: cả hai lần đều là
  /// «món X, 1 phần» nên mã chống trùng cũ trùng nhau, phần thứ hai bị nuốt
  /// trong 25s (đã đánh dấu đã gửi nên không báo lại được). Mốc này tách
  /// hai lần gửi thành hai phiếu khác nhau, vẫn chặn bấm đúp cùng một phần.
  final double? sentBefore;

  /// Định danh dòng giỏ (rowId máy bán / Id dòng đơn phía server).
  ///
  /// Thêm phần mới cho món đã báo bếp sinh **dòng mới** chứ không cộng SL,
  /// nên hai lần báo đều là «món X, 1 phần, đã gửi 0» — thiếu khóa này thì
  /// phiếu thứ hai trùng mã và bị nuốt trong 25s.
  final String? lineKey;

  /// Giờ gọi món (báo bếp). Null = dùng thời điểm in phiếu.
  final DateTime? calledAt;
}

/// Phiếu bếp/hủy theo mẫu: tên bàn giữa, meta, bảng Tên hàng|SL (SL + ĐVT).
///
/// Cloud chưa in xong sau ~30s → phiếu treo (máy gửi) kèm đúng nhóm món của máy đó.
typedef KitchenPrintHangCallback = void Function({
  required String jobId,
  required String printerId,
  required String printerName,
  required List<KitchenTicketLine> lines,
  String? referenceNo,
});

/// Khi một máy trong fan-out trả false ngay (không enqueue được).
typedef KitchenPrinterFailedCallback = void Function({
  required String printerId,
  required String printerName,
  required List<KitchenTicketLine> lines,
  required String errorMessage,
});

/// [skipDedup]: mặc định false — chặn in trùng cùng nội dung trong ~25s
/// (bấm Báo bếp 2 lần / auto-retry sau khi Agent đã nhận job). Truyền true
/// chỉ khi người dùng chủ động "In lại" từ phiếu treo.
/// Câu báo khi phiếu bếp không in được. Chưa có máy nào nhận Phiếu chế biến thì nói đúng việc cần làm,
/// không bảo kiểm tra máy in / giấy khiến thu ngân kiểm tra nhầm chỗ.
Future<String> kitchenPrintFailureReason() async {
  try {
    await PosPrintOrchestrator.instance.refreshConfig();
    final cloud = await PosPrintDeviceScope.excludeSenderLocals(
      PosPrintOrchestrator.instance.resolvePrinters(PosCloudDocumentTypes.kitchenSlip),
    );
    final locals = await PosLocalPrintersStore.instance.loadAll();
    final hasLocal = locals.any((p) => p.enabled && p.roles.contains(PosCloudDocumentTypes.kitchenSlip));
    if (cloud.isEmpty && !hasLocal) {
      return 'Chưa có máy in nhận Phiếu chế biến — gán vai trò ở Thiết lập SBOX › Máy in';
    }
  } catch (e) {
    debugPrint('kitchenPrintFailureReason: $e');
  }
  return 'Gửi lệnh in thất bại — kiểm tra máy in / giấy';
}

Future<bool> printKitchenCompactSlip({
  required String tableName,
  required bool isCancel,
  required List<KitchenTicketLine> lines,
  required String senderName,
  DateTime? sentAt,
  String? orderNo,
  bool skipDedup = false,
  bool waitForCompletion = true,
  /// Toast «Đã gửi lệnh in» giống tem / hóa đơn (mặc định bật).
  bool showFeedback = true,
  /// In lại: ép in lên máy này (bỏ qua gán SP / máy mặc định).
  String? overridePrinterId,
  /// Đối tượng máy đã chọn (tránh mất máy sau refreshConfig).
  PosStorePrinter? overridePrinter,
  /// Cloud chưa in xong sau ~30s → phiếu treo theo từng máy (đúng nhóm món).
  KitchenPrintHangCallback? onCloudHang,
  /// Dispatch thất bại ngay trên một máy trong fan-out.
  KitchenPrinterFailedCallback? onPrinterFailed,
  /// Lượt gọi, ghi chú đơn, số khách, loại đơn in trên phiếu. null = theo lần báo bếp đang chạy
  /// ([PosPrintTemplateRuntime.withKitchenSlipInfo]); không có nữa thì phiếu bỏ các dòng đó.
  PosKitchenSlipInfo? slipInfo,
}) async {
  if (lines.isEmpty) return false;

  final dedupRef = _kitchenDedupReference(
    orderNo: orderNo,
    isCancel: isCancel,
    lines: lines,
  );

  // skipDedup=true (retry từ pending sheet): không dùng _kitchenCompactInFlight
  // để tránh trả về future đã complete/fail của lần gửi trước.
  if (!skipDedup) {
    final existing = _kitchenCompactInFlight[dedupRef];
    if (existing != null) {
      if (showFeedback) {
        NotificationOverlayManager().showWarning(
          title: 'Đang gửi báo bếp',
          message: tr('Lệnh trước chưa xong — vui lòng đợi'),
          relatedEntityType: kPosPrintNotifyKind,
        );
      }
      return existing;
    }
  }

  Future<bool> send() => _printKitchenCompactSlipLocked(
    tableName: tableName,
    isCancel: isCancel,
    lines: lines,
    senderName: senderName,
    sentAt: sentAt,
    orderNo: orderNo,
    skipDedup: skipDedup,
    waitForCompletion: waitForCompletion,
    showFeedback: showFeedback,
    overridePrinterId: overridePrinterId,
    overridePrinter: overridePrinter,
    onCloudHang: onCloudHang,
    onPrinterFailed: onPrinterFailed,
    dedupRef: dedupRef,
  );
  final future = slipInfo == null ? send() : PosPrintTemplateRuntime.withKitchenSlipInfo(slipInfo, send);
  _kitchenCompactInFlight[dedupRef] = future;
  try {
    return await future;
  } finally {
    if (identical(_kitchenCompactInFlight[dedupRef], future)) {
      _kitchenCompactInFlight.remove(dedupRef);
    }
  }
}

Future<bool> _printKitchenCompactSlipLocked({
  required String tableName,
  required bool isCancel,
  required List<KitchenTicketLine> lines,
  required String senderName,
  DateTime? sentAt,
  String? orderNo,
  bool skipDedup = false,
  bool waitForCompletion = true,
  bool showFeedback = true,
  String? overridePrinterId,
  PosStorePrinter? overridePrinter,
  KitchenPrintHangCallback? onCloudHang,
  KitchenPrinterFailedCallback? onPrinterFailed,
  required String dedupRef,
}) async {
  PosPrintHangCallback? wrapHang(List<KitchenTicketLine> hangLines) {
    if (onCloudHang == null) return null;
    return ({
      required String jobId,
      required String documentType,
      required String printerId,
      required String printerName,
      String? referenceNo,
    }) {
      onCloudHang(
        jobId: jobId,
        printerId: printerId,
        printerName: printerName,
        lines: hangLines,
        referenceNo: referenceNo,
      );
    };
  }

  final wantOverrideId = overridePrinterId?.trim() ?? '';
    if (overridePrinter != null || wantOverrideId.isNotEmpty) {
    PosStorePrinter? printer = overridePrinter;
    if (printer == null) {
      await PosPrintOrchestrator.instance.refreshConfig();
      printer =
          PosPrintOrchestrator.instance.printerByIdExact(wantOverrideId);
      if (printer == null) {
        debugPrint('Kitchen reprint: printer not found id=$wantOverrideId');
        return false;
      }
    }
    // In lại chọn máy: ép in máy này (bỏ gán SP). preferDirectPrint để thử
    // LAN/BT/USB trên thiết bị trước khi cloud — tránh fail vì máy chưa «gán» SP.
    final overrideRef = skipDedup
        ? kitchenRefFit('$dedupRef|r|${DateTime.now().millisecondsSinceEpoch}')
        : dedupRef;
    return PosPrintOrchestrator.instance.dispatchKitchenSlip(
      printer: printer,
      tableName: tableName,
      isCancel: isCancel,
      lines: [
        for (final l in lines)
          (
            productName: l.productName,
            qty: l.qty,
            unitName: l.unitName,
            note: PosPrintTemplateRuntime.kitchenCallNote(
              l.note,
              l.calledAt ?? sentAt ?? DateTime.now(),
            ),
          ),
      ],
      senderName: senderName.trim().isEmpty ? 'admin' : senderName.trim(),
      sentAt: sentAt ?? DateTime.now(),
      orderNo: (orderNo ?? '').trim(),
      referenceNo: overrideRef,
      retryOfReference: skipDedup ? dedupRef : null,
      showFeedback: showFeedback,
      successTitle: isCancel ? 'Hủy bếp' : 'Báo bếp',
      skipDedup: true,
      waitForCompletion: waitForCompletion,
      preferDirectPrint: true,
      forceCloud: false,
      onHang: wrapHang(lines),
    );
  }

  // Món có gán máy in riêng (SP hoặc nhóm hàng) → tách phiếu, in đúng máy đó
  // thay vì dồn hết vào 1 máy in mặc định/local.
  // skipDedup=true (in lại) vẫn fan-out theo gán SP — chỉ overridePrinter mới ép 1 máy.
  final svc = PosProductPrinterService.instance;
  final hasAnyProductId = lines.any((l) => (l.productId ?? '').isNotEmpty);
  // Món gán máy nội bộ của thiết bị khác chưa chia sẻ → vào phiếu treo, lần gửi không «thành công».
  var unreachableFailed = false;
  if (hasAnyProductId) {
    // Dùng cache TTL (máy in 3 phút, gán SP 5 phút). Bust mỗi lần bấm
    // Thông báo làm A7 đơ: 3 API + parse JSON trên isolate UI.
    await PosPrintOrchestrator.instance.refreshConfig();
    await svc.preload(force: true);
    await PosDeviceProductPrinters.instance.preload();
    final kitchenRole = isCancel
        ? PosLocalPrinterRoles.kitchenVoid
        : PosLocalPrinterRoles.kitchenSlip;
    final resolved = await Future.wait(lines.map((l) async {
      final pid = (l.productId ?? '').trim();
      final route = pid.isEmpty
          ? const KitchenPrintRoute.none()
          : await svc.resolveKitchenRoute(pid, documentRole: kitchenRole);
      return (line: l, route: route);
    }));
    final assignedGroups = <String, List<KitchenTicketLine>>{};
    final agentOnlyIds = <String>{};
    final defaultLines = <KitchenTicketLine>[];
    final unreachableGroups = <String, List<KitchenTicketLine>>{};
    for (final row in resolved) {
      final id = (row.route.printerId ?? '').trim();
      if (row.route.lane == KitchenPrintLane.unreachable && id.isNotEmpty) {
        unreachableGroups.putIfAbsent(id, () => []).add(row.line);
        continue;
      }
      if (row.route.lane == KitchenPrintLane.none || id.isEmpty) {
        defaultLines.add(row.line);
        continue;
      }
      assignedGroups.putIfAbsent(id, () => []).add(row.line);
      if (row.route.lane == KitchenPrintLane.agent) {
        agentOnlyIds.add(id.toLowerCase());
      }
    }
    // Phiếu tổng: máy bật «nhận mọi món» được thêm bản sao ĐỦ món của lần gửi này
    // (máy đã gán món vẫn in như cũ). Trước đây bỏ món chưa gán vì cho rằng máy tổng đã nhận qua đường
    // mặc định — nhưng đường mặc định chỉ in MỘT máy: có ≥2 máy Phiếu bếp thì phiếu tổng thiếu món.
    // Chống in đôi: đường mặc định gặp đúng máy tổng (đã nhận đủ món) thì bỏ qua máy đó.
    final copyAll = PosPrintOrchestrator.instance.printers
        .where((p) => p.kitchenCopyAll && p.isActive && !p.isLabelPrinter)
        .toList();
    final merged = mergeKitchenCopyAll<KitchenTicketLine>(
      assigned: assignedGroups,
      allLines: lines,
      copyPrinterIds: copyAll.map((p) => p.id),
    );
    assignedGroups
      ..clear()
      ..addAll(merged);
    final coveredByCopyAll = <String>{
      for (final p in copyAll) ...[
        p.id.toLowerCase(),
        PosPrintOrchestrator.instance.preferCloudAgentPrinter(p).id.toLowerCase(),
      ],
    };
    for (final e in unreachableGroups.entries) {
      unreachableFailed = true;
      final name = (PosPrintOrchestrator.instance.printerByIdExact(e.key) ??
                  PosPrintOrchestrator.instance.printerById(e.key))
              ?.name ??
          'Máy đã gán';
      final msg = kitchenUnreachablePrinterMessage(name);
      onPrinterFailed?.call(
        printerId: e.key,
        printerName: name,
        lines: e.value,
        errorMessage: msg,
      );
      if (showFeedback) {
        NotificationOverlayManager().showWarning(
          title: isCancel ? 'Hủy bếp chưa in' : 'Báo bếp chưa in',
          message: tr(msg),
          relatedEntityType: kPosPrintNotifyKind,
        );
      }
    }
    debugPrint(
      'Kitchen DBG: resolved=${resolved.map((r) => '${r.line.productName}->${r.route.lane.name}/${r.route.printerId}').join(', ')} '
      'assignedGroups=${assignedGroups.keys.toList()} defaultLines=${defaultLines.length}',
    );

    if (assignedGroups.isNotEmpty) {
      var allOk = true;
      // Món đã gán → chỉ máy đó. Không đổ sang bếp A7 vừa thêm (chưa gán món).
      for (final entry in assignedGroups.entries) {
        final groupLines = entry.value;
        final viaAgent = agentOnlyIds.contains(entry.key.toLowerCase());
        final printer = PosPrintOrchestrator.instance
                .printerByIdExact(entry.key) ??
            PosPrintOrchestrator.instance.printerById(entry.key);
        if (printer == null) {
          debugPrint(
            'Kitchen DBG: printer id=${entry.key} not found — KHÔNG fallback default',
          );
          allOk = false;
          onPrinterFailed?.call(
            printerId: entry.key,
            printerName: 'Máy đã gán (không tìm thấy)',
            lines: groupLines,
            errorMessage:
                'Không tìm thấy máy in đã gán — xem lại ở Thiết lập SBOX › Máy in',
          );
          continue;
        }
        final kitchenDoc = isCancel
            ? PosCloudDocumentTypes.kitchenVoid
            : PosCloudDocumentTypes.kitchenSlip;
        debugPrint(
          'Kitchen DBG: printer=${printer.name} id=${printer.id} '
          'documentTypes=${printer.documentTypes} isDeviceLocal=${printer.isDeviceLocal} '
          'conn=${printer.connectionType} kitchenDoc=$kitchenDoc',
        );
        // Gán SP → máy là nguồn sự thật. Không chặn vì documentTypes/route
        // lệch cache (user đã gán Báo bếp + món nhưng cache trống → báo sai
        // «chưa gán vai trò» rồi đưa vào phiếu treo).
        final hasKitchenRole = printer.documentTypes.contains(kitchenDoc) ||
            printer.documentTypes.contains(PosCloudDocumentTypes.kitchenSlip) ||
            PosPrintOrchestrator.instance
                .resolvePrinters(kitchenDoc)
                .any((p) => p.id.toLowerCase() == printer.id.toLowerCase()) ||
            PosPrintOrchestrator.instance
                .resolvePrinters(PosCloudDocumentTypes.kitchenSlip)
                .any((p) => p.id.toLowerCase() == printer.id.toLowerCase());
        if (!hasKitchenRole) {
          debugPrint(
            'Kitchen DBG: ${printer.name} thiếu role trên cache — vẫn in vì đã gán SP',
          );
        }
        final role = isCancel
            ? PosLocalPrinterRoles.kitchenVoid
            : PosLocalPrinterRoles.kitchenSlip;
        final onDevice = !kIsWeb
            ? await PosLocalPrintersStore.instance
                .resolveOnDeviceForStorePrinter(
                printer,
                documentRole: role,
                exactPort: true,
              )
            : null;
        final canLocalPort =
            onDevice != null || await _kitchenAssignedHasLocalPort(printer);
        // Món đã gán → chỉ máy đó (local đúng cổng hoặc cloud/Agent).
        // Không fallback bếp A7 khi gán máy A6 — trước đây in local + Agent.
        debugPrint(
          'Kitchen DBG: dispatching assigned printer ${printer.name} '
          '(${printer.connectionType}) localPort=$canLocalPort '
          'lines=${groupLines.length}',
        );
        // Ref theo máy + món nhóm — fan-out 2 máy không chung 1 ReferenceNo;
        // retry (skipDedup) thêm suffix để không dính job Queued cũ.
        final groupRef = _kitchenDedupReference(
          orderNo: orderNo,
          isCancel: isCancel,
          lines: groupLines,
          printerId: printer.id,
        );
        final refNo = skipDedup
            ? kitchenRefFit(
                '$groupRef|r|${DateTime.now().millisecondsSinceEpoch}')
            : groupRef;
        // Có cổng trên máy này → in local. Không ép cloud khi Agent tắt.
        final ok = await PosPrintOrchestrator.instance.dispatchKitchenSlip(
          printer: printer,
          tableName: tableName,
          isCancel: isCancel,
          lines: [
            for (final l in groupLines)
              (
                productName: l.productName,
                qty: l.qty,
                unitName: l.unitName,
                note: PosPrintTemplateRuntime.kitchenCallNote(
              l.note,
              l.calledAt ?? sentAt ?? DateTime.now(),
            ),
              ),
          ],
          senderName: senderName.trim().isEmpty ? 'admin' : senderName.trim(),
          sentAt: sentAt ?? DateTime.now(),
          orderNo: (orderNo ?? '').trim(),
          referenceNo: refNo,
          // In lại (bỏ chống trùng phía máy): server vẫn nhận ra lần gửi đầu đã in xong.
          retryOfReference: skipDedup ? groupRef : null,
          showFeedback: showFeedback,
          successTitle: isCancel ? 'Hủy bếp' : 'Báo bếp',
          skipDedup: skipDedup,
          waitForCompletion: waitForCompletion,
          preferDirectPrint: !viaAgent && canLocalPort,
          forceCloud: viaAgent,
          onHang: wrapHang(groupLines),
        );
        if (!ok) {
          allOk = false;
          onPrinterFailed?.call(
            printerId: printer.id,
            printerName: printer.name,
            lines: groupLines,
            // Máy có cổng trên thiết bị này không kết nối được → nói rõ IP:cổng thay vì câu chung.
            errorMessage: PosPrintOrchestrator.instance.localFailReason(printer.id) ??
                'Gửi lệnh in thất bại — ${printer.name}',
          );
        }
      }
      if (unreachableFailed) allOk = false;
      // Chỉ món chưa gán máy — không kèm món đã gán máy khác.
      if (defaultLines.isEmpty) return allOk;
      final defaultOk = await _printKitchenCompactSlipDefault(
        tableName: tableName,
        isCancel: isCancel,
        lines: defaultLines,
        senderName: senderName,
        sentAt: sentAt,
        orderNo: orderNo,
        skipDedup: skipDedup,
        dedupRef: dedupRef,
        waitForCompletion: waitForCompletion,
        showFeedback: showFeedback,
        onCloudHang: wrapHang(defaultLines),
        onPrinterFailed: onPrinterFailed,
        coveredPrinterIds: coveredByCopyAll,
      );
      return allOk && defaultOk;
    }
  }

  final defaultOk = await _printKitchenCompactSlipDefault(
    tableName: tableName,
    isCancel: isCancel,
    lines: lines,
    senderName: senderName,
    sentAt: sentAt,
    orderNo: orderNo,
    skipDedup: skipDedup,
    dedupRef: dedupRef,
    waitForCompletion: waitForCompletion,
    showFeedback: showFeedback,
    onCloudHang: wrapHang(lines),
    onPrinterFailed: onPrinterFailed,
  );
  return defaultOk && !unreachableFailed;
}

/// Khóa chống in trùng: loại phiếu + mã HĐ + (máy) + danh sách món/SL.
String _kitchenDedupReference({
  required String? orderNo,
  required bool isCancel,
  required List<KitchenTicketLine> lines,
  String? printerId,
}) {
  final code = (orderNo ?? '').trim();
  final items = lines
      .map((l) =>
          '${(l.productId ?? '').trim().isNotEmpty ? l.productId : l.productName}:${l.qty}'
          '${l.sentBefore == null ? '' : '@${l.sentBefore}'}'
          '${(l.lineKey ?? '').isEmpty ? '' : '#${l.lineKey}'}')
      .join('|');
  final p = (printerId ?? '').trim();
  final prefix = isCancel ? 'kvoid' : 'ksend';
  // Không dùng μs — dedupRef dùng chung cho mọi lần bấm Hủy cùng order+món.
  // Retry từ pending sheet (skipDedup=true) thêm |r|ms ở caller.
  if (p.isNotEmpty) return kitchenRefFit('$prefix|$code|$p|$items');
  return kitchenRefFit('$prefix|$code|$items');
}

/// PosPrintJobs.ReferenceNo là varchar(64): ref ghép (order + id máy + id món)
/// vượt 64 làm API trả 500 → không tạo được job → phiếu rơi vào hàng chờ.
/// Rút gọn ổn định: giữ đầu ref cho dễ đọc, phần đuôi thay bằng hash.
String kitchenRefFit(String ref, {int maxLen = 64}) {
  if (ref.length <= maxLen) return ref;
  final hash = _kitchenRefHash(ref);
  return '${ref.substring(0, maxLen - hash.length - 1)}~$hash';
}

String _kitchenRefHash(String s) {
  var h = 0x811c9dc5;
  for (final c in s.codeUnits) {
    h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// In lên máy in bếp theo vai trò (nội bộ KitchenSlip/KitchenVoid hoặc route cloud).
/// Không dùng máy chỉ hóa đơn / singleton nhiệt.
///
/// Thứ tự:
/// 1) Có máy in **nội bộ sẵn sàng** trên thiết bị này → in local (không cần Agent).
/// 2) Không có → đẩy **cloud** (A7/web; A6 chỉ khi không có cổng bếp cục bộ).
Future<bool> _printKitchenCompactSlipDefault({
  required String tableName,
  required bool isCancel,
  required List<KitchenTicketLine> lines,
  required String senderName,
  DateTime? sentAt,
  String? orderNo,
  bool skipDedup = false,
  String? dedupRef,
  bool waitForCompletion = true,
  bool showFeedback = true,
  PosPrintHangCallback? onCloudHang,
  KitchenPrinterFailedCallback? onPrinterFailed,
  /// Máy «phiếu tổng» đã nhận đủ món của lần gửi này (id chữ thường) — đường mặc định chọn trúng máy này
  /// thì không in lần hai.
  Set<String> coveredPrinterIds = const {},
}) async {
  if (lines.isEmpty) return false;
  debugPrint('Kitchen DBG default: ${lines.length} món — lọc món đã gán máy');
  // Máy bếp vừa thêm (chưa gán món) là catch-all — không in món đã gán máy khác.
  final work = await _kitchenOnlyUnassignedLines(lines);
  if (work.isEmpty) {
    debugPrint('Kitchen DBG: default kitchen skip — mọi món đã gán máy khác');
    return true;
  }
  if (work.length != lines.length) {
    debugPrint(
      'Kitchen DBG: default kitchen bỏ ${lines.length - work.length} món đã gán máy khác',
    );
    return _printKitchenCompactSlipDefault(
      tableName: tableName,
      isCancel: isCancel,
      lines: work,
      senderName: senderName,
      sentAt: sentAt,
      orderNo: orderNo,
      skipDedup: skipDedup,
      dedupRef: dedupRef,
      waitForCompletion: waitForCompletion,
      showFeedback: showFeedback,
      onCloudHang: onCloudHang,
      onPrinterFailed: onPrinterFailed,
      coveredPrinterIds: coveredPrinterIds,
    );
  }
  final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  final table =
      tableName.trim().isEmpty ? 'Bàn' : tableName.trim();
  final sender =
      senderName.trim().isEmpty ? 'admin' : senderName.trim();
  final code = (orderNo ?? '').trim().isEmpty ? '-' : orderNo!.trim();
  final localRole = isCancel
      ? PosLocalPrinterRoles.kitchenVoid
      : PosLocalPrinterRoles.kitchenSlip;
  final cloudDoc = isCancel
      ? PosCloudDocumentTypes.kitchenVoid
      : PosCloudDocumentTypes.kitchenSlip;
  final at = sentAt ?? DateTime.now();
  final linePayload = [
    for (final l in lines)
      (
        productName: l.productName,
        qty: l.qty,
        unitName: l.unitName,
        note: PosPrintTemplateRuntime.kitchenCallNote(
          l.note,
          l.calledAt ?? at,
        ),
      ),
  ];
  final baseRef = dedupRef ?? (code == '-' ? null : code);
  final refNo = (skipDedup && baseRef != null && baseRef.isNotEmpty)
      ? kitchenRefFit('$baseRef|r|${DateTime.now().millisecondsSinceEpoch}')
      : baseRef;

  // Máy nội bộ đã thử in mà lỗi / chưa sẵn sàng — để báo đúng tên máy khi không còn đường cloud.
  final failedLocals = <PosLocalPrinterProfile>[];
  // 1) Máy này có cổng in (USB/BT/LAN/Sunmi) → in local, không cần bật Agent.
  if (!kIsWeb) {
    var kitchenLocals =
        await PosLocalPrintersStore.instance.forRoleOnDevice(localRole);
    if (kitchenLocals.isEmpty && isCancel) {
      kitchenLocals = await PosLocalPrintersStore.instance
          .forRoleOnDevice(PosLocalPrinterRoles.kitchenSlip);
    }
    kitchenLocals = _preferKitchenDefaultLocals(kitchenLocals, cloudDoc);
    debugPrint('Kitchen DBG default: máy nội bộ bếp=${kitchenLocals.map((p) => p.name).join(', ')}');
    if (kitchenLocals.isNotEmpty) {
      final usbList = await PosPrinterReadiness.listUsbDevices();
      final usbProfiles = kitchenLocals
          .where((p) => p.connectionType == PosThermalConnectionType.usb)
          .map((p) => (id: p.id, savedRaw: p.usbDeviceName))
          .toList();
      final usbMatched =
          PosUsbPrinter.matchProfilesExclusive(usbProfiles, usbList);
      final readyLocals = <PosLocalPrinterProfile>[];
      for (final local in kitchenLocals) {
        final matched =
            local.connectionType == PosThermalConnectionType.usb
                ? usbMatched[local.id]
                : null;
        final st = await PosPrinterReadiness.probeLocal(
          local,
          usbList: usbList,
          matchedUsb: matched,
          useMatchedUsbOnly:
              local.connectionType == PosThermalConnectionType.usb,
        );
        if (st == PosPrinterLinkStatus.ready) {
          readyLocals.add(local);
        } else {
          failedLocals.add(local);
        }
      }
      if (readyLocals.isNotEmpty) {
        if (lines.length > 1 && readyLocals.any((p) => p.cutPerItem)) {
          // Món lỗi gom theo máy rồi báo MỘT lần mỗi máy (một phiếu treo) — trước đây một món in được
          // là cả lần gửi «thành công», món lỗi không vào phiếu treo.
          final failed = KitchenFailureCollector<KitchenTicketLine>();
          // Mã chống trùng theo thứ tự dòng: hai dòng cùng tên món (khác ghi chú / topping) trong một lần
          // báo trước đây trùng mã → dòng sau bị coi là «in trùng», không ra phiếu mà vẫn báo thành công.
          final split = await runKitchenCutPerItem<KitchenTicketLine>(lines,
              (line, li) async {
            var reported = false;
            final ok = await _printKitchenCompactSlipDefault(
              tableName: tableName,
              isCancel: isCancel,
              lines: [line],
              senderName: senderName,
              sentAt: sentAt,
              orderNo: orderNo,
              skipDedup: skipDedup,
              dedupRef: kitchenRefFit(
                  '${dedupRef ?? orderNo ?? 'k'}|${li + 1}|${line.productName}'),
              waitForCompletion: waitForCompletion,
              showFeedback: false,
              onCloudHang: onCloudHang,
              coveredPrinterIds: coveredPrinterIds,
              onPrinterFailed: ({
                required String printerId,
                required String printerName,
                required List<KitchenTicketLine> lines,
                required String errorMessage,
              }) {
                reported = true;
                failed.add(
                  printerId: printerId,
                  printerName: printerName,
                  lines: lines,
                  errorMessage: errorMessage,
                );
              },
            );
            if (!ok && !reported) {
              // Lần gọi con trả lỗi mà không báo máy nào — vẫn phải có phiếu treo cho món này.
              failed.add(
                printerId: '',
                printerName: 'Máy bếp mặc định',
                lines: [line],
                errorMessage: await kitchenPrintFailureReason(),
              );
            }
            return ok;
          });
          for (final g in failed.groups) {
            onPrinterFailed?.call(
              printerId: g.printerId,
              printerName: g.printerName,
              lines: g.lines,
              errorMessage: g.errorMessage,
            );
          }
          if (showFeedback && split.allOk) {
            NotificationOverlayManager().showSuccess(
              title: isCancel ? 'Hủy bếp' : 'Báo bếp',
              message: tr('${lines.length} phiếu (cắt từng món)'),
            );
          } else if (showFeedback && split.okCount > 0) {
            NotificationOverlayManager().showWarning(
              title: isCancel ? 'Hủy bếp' : 'Báo bếp',
              message: tr(
                  'In được ${split.okCount}/${lines.length} phiếu — món lỗi vào hàng chờ in'),
              relatedEntityType: kPosPrintNotifyKind,
            );
          }
          return split.allOk;
        }
        var anyOk = false;
        var attempt = 0;
        for (final local in readyLocals) {
          if (kitchenDefaultCovered(local.storePrinterId, coveredPrinterIds)) {
            debugPrint('Kitchen default: ${local.name} là máy phiếu tổng — đã nhận đủ món');
            anyOk = true;
            break;
          }
          failedLocals.add(local);
          // Máy đầu lỗi → máy sau là dự phòng của CÙNG phiếu, không phải in trùng.
          final retryDedup = skipDedup || attempt > 0;
          attempt++;
          final kitchenSettings = local.toThermalSettings().copyWith(
                openCashDrawer: false,
              );
          final tpl = await PosPrintConfigSession.instance.kitchenTemplate(
            isCancel: isCancel,
            force: true,
            paperSize:
                PosPrintPaperSizes.fromWidthMm(kitchenSettings.paperWidthMm),
          );
          final v2 = PosPrintTemplateRuntime.resolveOrPreset(
            template: tpl,
            documentType: isCancel
                ? PosPrintDocumentTypes.kitchenVoid
                : PosPrintDocumentTypes.kitchenSlip,
            paperSize: PosPrintPaperSizes.fromWidthMm(
                kitchenSettings.paperWidthMm),
            printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
              paperSize: PosPrintPaperSizes.fromWidthMm(
                  kitchenSettings.paperWidthMm),
              isSunmi: kitchenSettings.connectionType ==
                      PosThermalConnectionType.sunmi ||
                  kitchenSettings.printerBrand ==
                      PosThermalPrinterBrand.sunmi,
              isZywell: kitchenSettings.printerBrand ==
                  PosThermalPrinterBrand.zywell,
            ),
          );
          final output = PosPrintTemplateRuntime.compileKitchenSlip(
            template: v2,
            tableName: table,
            isCancel: isCancel,
            lines: [
              for (final l in lines)
                (
                  name: l.productName,
                  qty: qtyFmt.format(l.qty),
                  unit: l.unitName,
                  note: PosPrintTemplateRuntime.kitchenCallNote(
                    l.note,
                    l.calledAt ?? at,
                  ),
                ),
            ],
            senderName: sender,
            orderNo: code == '-' ? '' : code,
            sentAt: at,
          );
          if (kitchenSettings.connectionType ==
              PosThermalConnectionType.sunmi) {
            try {
              final ok = await PosPrintTemplateRuntime.printCompiledSunmi(
                output: output,
                settings: kitchenSettings.copyWith(
                  connectionType: PosThermalConnectionType.sunmi,
                  printerBrand: PosThermalPrinterBrand.sunmi,
                ),
                kitchenFeed: true,
              );
              if (ok) {
                anyOk = true;
                break;
              }
              continue;
            } catch (e) {
              debugPrint('Sunmi kitchen template print failed: $e');
            }
          }
          try {
            final bytes =
                await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
              output: output,
              settings: kitchenSettings,
            );
            final r =
                await PosPrintOrchestrator.instance.dispatchLocalEscPosResult(
              bytes: bytes,
              showFeedback: showFeedback,
              successTitle: isCancel ? 'Hủy bếp' : 'Báo bếp',
              settingsOverride: kitchenSettings,
              skipDedup: retryDedup,
              documentType: cloudDoc,
              referenceNo: refNo,
              // Luôn chờ local thật — waitForCompletion=false trả OK giả.
              waitForCompletion: true,
            );
            if (r.ok) {
              anyOk = true;
              break;
            }
            // Máy đứt khi đang nhận phiếu: có thể đã in → KHÔNG thử máy dự phòng / cloud (bếp làm món
            // 2 lần). Vào phiếu treo «có thể đã in» để thu ngân kiểm tra rồi tự in lại.
            if (r == PosPrintSendResult.maybePrinted) {
              onPrinterFailed?.call(
                printerId: (local.storePrinterId ?? '').trim(),
                printerName: local.name,
                lines: lines,
                errorMessage: PosPrintOrchestrator.maybePrintedMessage,
              );
              return false;
            }
          } catch (e) {
            debugPrint('Local kitchen template print failed: $e');
          }
        }
        if (anyOk) return true;
      }
    }
  }

  // 2) Không có máy nội bộ sẵn sàng → cloud về Agent (A7 → A6).
  // Phiếu bếp mặc định: chỉ 1 máy (isDefault hoặc máy đầu) — tránh in hết
  // USB + WiFi khi món chưa gán / fallback.
  await PosPrintOrchestrator.instance.refreshConfig();
  debugPrint('Kitchen DBG default: đã tải cấu hình máy in, tìm máy cloud cho $cloudDoc');
  var cloudPrinters = await PosPrintDeviceScope.excludeSenderLocals(
    PosPrintOrchestrator.instance.resolvePrinters(cloudDoc),
  );
  if (cloudPrinters.isEmpty && isCancel) {
    cloudPrinters = await PosPrintDeviceScope.excludeSenderLocals(
      PosPrintOrchestrator.instance
          .resolvePrinters(PosCloudDocumentTypes.kitchenSlip),
    );
  }
  // Chỉ còn máy nội bộ của thiết bị KHÁC, không máy nào chia sẻ → lệnh gửi lên máy chủ không ai nhận: phiếu nằm
  // «Hàng đợi in» mãi, chỉ còn nút «Hủy». Coi như không có máy cloud: phiếu vào «In treo» ngay kèm việc cần làm.
  final noneShared = cloudPrinters.isNotEmpty &&
      cloudPrinters.every((p) =>
          p.isDeviceLocal && PosPrintOrchestrator.instance.preferCloudAgentPrinter(p).isDeviceLocal);
  if (noneShared) cloudPrinters = const [];
  if (cloudPrinters.isEmpty) {
    debugPrint(
      'Kitchen: không có máy cloud cho $cloudDoc — kiểm tra gán Phiếu chế biến',
    );
    if (showFeedback) {
      NotificationOverlayManager().showError(
        title: isCancel ? 'Không gửi hủy bếp' : 'Không gửi báo bếp',
        message: tr(noneShared && failedLocals.isEmpty
            ? kitchenNoSharedPrinterMessage
            : 'Chưa gán máy in Phiếu chế biến (cloud/Agent)'),
        relatedEntityType: kPosPrintNotifyKind,
      );
    }
    // Báo máy lỗi để màn gọi tạo phiếu treo — trước đây trả false im lặng: trong «cắt từng món»
    // món lỗi không vào phiếu treo mà lần gửi vẫn báo thành công.
    final localNames = {for (final l in failedLocals) l.name.trim()}
        .where((n) => n.isNotEmpty)
        .join(', ');
    onPrinterFailed?.call(
      printerId: failedLocals
              .map((l) => (l.storePrinterId ?? '').trim())
              .where((id) => id.isNotEmpty)
              .firstOrNull ??
          '',
      printerName: localNames.isNotEmpty ? localNames : 'Máy bếp mặc định',
      lines: lines,
      errorMessage: localNames.isNotEmpty
          ? 'Gửi lệnh in thất bại — $localNames'
          : noneShared
              ? kitchenNoSharedPrinterMessage
              : await kitchenPrintFailureReason(),
    );
    return false;
  }
  // Máy nội bộ của máy KHÁC mà không có bản cloud (Agent) cùng cổng → không Agent nào nhận lệnh
  // (vd «usb printer» của T1 sau khi dọn máy cũ) → treo «Chờ in». Ưu tiên máy Agent nhận được.
  final reachable = cloudPrinters
      .where((p) =>
          !p.isDeviceLocal ||
          PosPrintOrchestrator.instance.preferCloudAgentPrinter(p).id != p.id)
      .toList();
  if (reachable.isNotEmpty && reachable.length < cloudPrinters.length) {
    debugPrint(
      'Kitchen default: bỏ ${cloudPrinters.length - reachable.length} máy nội bộ máy khác không Agent nhận',
    );
    cloudPrinters = reachable;
  }
  cloudPrinters = _preferExternalKitchenCloud(cloudPrinters);
  if (cloudPrinters.length > 1) {
    final picked = cloudPrinters.first;
    debugPrint(
      'Kitchen default: ${cloudPrinters.length} máy cloud → chỉ «${picked.name}» '
      '(${picked.connectionType}, không dùng isDefault hóa đơn)',
    );
    cloudPrinters = [picked];
  }
  if (cloudPrinters.length == 1 &&
      kitchenDefaultCovered(cloudPrinters.first.id, coveredPrinterIds)) {
    debugPrint('Kitchen default: ${cloudPrinters.first.name} là máy phiếu tổng — đã nhận đủ món');
    return true;
  }

  debugPrint(
    'Kitchen cloud → ${cloudPrinters.map((p) => p.name).join(", ")} '
    '(orchestrator decides local vs cloud, feedback=$showFeedback)',
  );
  var anyCloudOk = false;
  for (var i = 0; i < cloudPrinters.length; i++) {
    final p = cloudPrinters[i];
    final ok = await PosPrintOrchestrator.instance.dispatchKitchenSlip(
      printer: p,
      tableName: table,
      isCancel: isCancel,
      lines: linePayload,
      senderName: sender,
      sentAt: at,
      orderNo: code == '-' ? '' : code,
      referenceNo: refNo,
      retryOfReference: skipDedup ? baseRef : null,
      // Chỉ toast 1 lần (máy đầu) — overlay đã coalesce pos_print.
      showFeedback: showFeedback && i == 0,
      successTitle: isCancel ? 'Hủy bếp' : 'Báo bếp',
      skipDedup: skipDedup,
      waitForCompletion: waitForCompletion,
      preferDirectPrint: false,
      forceCloud: true,
      onHang: onCloudHang,
    );
    if (ok) {
      anyCloudOk = true;
    } else {
      onPrinterFailed?.call(
        printerId: p.id,
        printerName: p.name,
        lines: lines,
        errorMessage: 'Gửi lệnh in thất bại — ${p.name}',
      );
    }
  }
  return anyCloudOk;
}

/// Bếp mặc định: máy cửa hàng đã chọn (cloud pick) trước, rồi USB/LAN.
List<PosLocalPrinterProfile> _preferKitchenDefaultLocals(
  List<PosLocalPrinterProfile> locals,
  String cloudDoc,
) {
  if (locals.isEmpty) return locals;
  var cloud = PosPrintOrchestrator.instance.resolvePrinters(cloudDoc);
  if (cloud.isEmpty && cloudDoc != PosCloudDocumentTypes.kitchenSlip) {
    cloud = PosPrintOrchestrator.instance
        .resolvePrinters(PosCloudDocumentTypes.kitchenSlip);
  }
  cloud = _preferExternalKitchenCloud(cloud);
  if (cloud.isNotEmpty) {
    final want = cloud.first.id.trim().toLowerCase();
    final match = locals
        .where((p) => (p.storePrinterId ?? '').trim().toLowerCase() == want)
        .firstOrNull;
    if (match != null) {
      return [
        match,
        ..._preferExternalKitchenLocals(
          locals.where((p) => p.id != match.id).toList(),
        ),
      ];
    }
  }
  return _preferExternalKitchenLocals(locals);
}

/// USB/LAN/BT bếp trước máy in trong Sunmi. `isDefault` thường là hóa đơn.
List<PosLocalPrinterProfile> _preferExternalKitchenLocals(
  List<PosLocalPrinterProfile> locals,
) {
  if (locals.isEmpty) return locals;
  final ranked = [...locals]..sort((a, b) =>
      _kitchenPortRank(a.connectionType).compareTo(_kitchenPortRank(b.connectionType)));
  final external = ranked
      .where((p) => p.connectionType != PosThermalConnectionType.sunmi)
      .toList();
  return external.isNotEmpty ? external : ranked;
}

List<PosStorePrinter> _preferExternalKitchenCloud(List<PosStorePrinter> printers) {
  if (printers.length <= 1) return printers;
  final ranked = [...printers]..sort((a, b) {
      final byPort = _kitchenCloudRank(a).compareTo(_kitchenCloudRank(b));
      if (byPort != 0) return byPort;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  // Máy đang báo lỗi / mất kết nối (vd LAN rút dây) xếp sau — phiếu bếp mặc định không chọn máy
  // chắc chắn hỏng rồi để thu ngân chuyển tay; chỉ dùng khi không còn máy nào khác.
  final healthy = ranked
      .where((p) => p.healthStatus != 'Error' && p.healthStatus != 'Offline')
      .toList();
  final pool = healthy.isNotEmpty ? healthy : ranked;
  final external = pool.where((p) => !p.isSunmi && !p.isImin).toList();
  return external.isNotEmpty ? external : pool;
}

int _kitchenPortRank(PosThermalConnectionType t) => switch (t) {
      PosThermalConnectionType.usb => 0,
      PosThermalConnectionType.lan => 1,
      PosThermalConnectionType.bluetooth => 2,
      PosThermalConnectionType.sunmi => 3,
      PosThermalConnectionType.imin => 3,
    };

int _kitchenCloudRank(PosStorePrinter p) {
  if (p.isUsb) return 0;
  if (p.isLan) return 1;
  if (p.isBluetooth) return 2;
  if (p.isSunmi) return 3;
  return 2;
}

/// Không remap local → twin Agent. Dùng khi Agent tắt để in đúng máy cục bộ.
PosStorePrinter? _kitchenPrinterWithoutCloudRemap(String id) {
  final want = id.trim().toLowerCase();
  if (want.isEmpty) return null;
  return PosPrintOrchestrator.instance.printers
      .where((x) => x.id.toLowerCase() == want)
      .firstOrNull;
}

/// Phiếu bếp mặc định chỉ nhận món chưa gán máy (SP/nhóm).
Future<List<KitchenTicketLine>> _kitchenOnlyUnassignedLines(
  List<KitchenTicketLine> lines,
) async {
  final svc = PosProductPrinterService.instance;
  final out = <KitchenTicketLine>[];
  for (final l in lines) {
    final pid = (l.productId ?? '').trim();
    if (pid.isEmpty) {
      out.add(l);
      continue;
    }
    final route = await svc.resolveKitchenRoute(
      pid,
      documentRole: PosLocalPrinterRoles.kitchenSlip,
    );
    if (route.lane == KitchenPrintLane.none) {
      out.add(l);
    }
  }
  return out;
}

Future<bool> _kitchenAssignedHasLocalPort(PosStorePrinter printer) async {
  if (kIsWeb) return false;
  final local = await PosLocalPrintersStore.instance
      .resolveForStorePrinter(printer, exactPort: true);
  if (local != null &&
      PosLocalPrintersStore.profileAllowsDirectLocal(local)) {
    return true;
  }
  return false;
}

