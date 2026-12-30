import 'pos_sell_store_settings.dart';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

import '../models/pos_label_design.dart';
import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../models/pos_store_printer.dart';
import '../widgets/notification_overlay.dart';
import 'pos_label_design_painter.dart';
import 'pos_label_design_store.dart';
import 'pos_label_printer_service.dart';
import 'pos_label_printer_settings.dart';
import 'pos_label_renderer.dart';
import 'pos_local_printers_store.dart';
import '../services/pos_product_printer_service.dart';
import 'pos_device_product_printers.dart';
import 'pos_print_device_scope.dart';
import 'pos_print_orchestrator.dart';
import 'pos_print_template_compiler.dart';
import 'pos_printer_transport.dart';
import 'pos_store_printer_mapper.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_topping_format.dart';
import '../l10n/app_tr.dart';

/// Một tem dán ly (1 phần = 1 tem).
class CupLabelTicket {
  const CupLabelTicket({
    required this.productName,
    this.productId,
    this.toppings,
    this.note,
    this.qtyLabel,
    this.tableLabel,
    this.orderNo,
    this.unitLabel,
    this.price,
    this.barcode,
    this.productCode,
  });

  final String productName;
  /// Món của tem — để in ra máy tem đã gán món (lane tem). null = máy tem mặc định.
  final String? productId;
  final String? toppings;
  final String? note;
  final String? qtyLabel;
  final String? tableLabel;
  final String? orderNo;
  /// Size / đơn vị (M, L, Ly…) — trường «Đơn vị tính» của mẫu tem.
  final String? unitLabel;
  /// Giá 1 ly (gồm topping) — trường «Đơn giá» của mẫu tem.
  final double? price;
  /// Mã vạch sản phẩm (trường «Mã vạch» — mẫu tem có mã vạch). Trống thì dùng mã hàng.
  final String? barcode;
  /// Mã hàng (trường «Mã hàng»).
  final String? productCode;

  CupLabelTicket withQty(String? qty) => CupLabelTicket(
        productName: productName,
        productId: productId,
        toppings: toppings,
        note: note,
        qtyLabel: qty,
        tableLabel: tableLabel,
        orderNo: orderNo,
        unitLabel: unitLabel,
        price: price,
        barcode: barcode,
        productCode: productCode,
      );

  /// Lưu phiếu chờ in / gửi lệnh in (khoá trùng tên tham số).
  Map<String, dynamic> toJson() => {
        'productName': productName,
        if (productId != null) 'productId': productId,
        if (toppings != null) 'toppings': toppings,
        if (note != null) 'note': note,
        if (qtyLabel != null) 'qtyLabel': qtyLabel,
        if (tableLabel != null) 'tableLabel': tableLabel,
        if (orderNo != null) 'orderNo': orderNo,
        if (unitLabel != null) 'unitLabel': unitLabel,
        if (price != null) 'price': price,
        if (barcode != null) 'barcode': barcode,
        if (productCode != null) 'productCode': productCode,
      };

  /// Đọc từ phiếu chờ in hoặc lệnh in máy chủ (đơn QR / online). Máy chủ mới gửi topping và ghi chú
  /// tách riêng (`toppings`, `lineNote`); máy chủ cũ chỉ có `note` đã gộp.
  static CupLabelTicket fromJson(Map<String, dynamic> m) {
    String? s(String k) {
      final v = m[k]?.toString().trim();
      return v == null || v.isEmpty ? null : v;
    }

    final split = m.containsKey('lineNote');
    return CupLabelTicket(
      productName: (m['productName'] ?? '').toString(),
      productId: s('productId'),
      toppings: s('toppings'),
      note: split ? s('lineNote') : s('note'),
      qtyLabel: s('qtyLabel'),
      tableLabel: s('tableLabel'),
      orderNo: s('orderNo'),
      unitLabel: s('unitLabel'),
      price: (m['price'] as num?)?.toDouble(),
      barcode: s('barcode'),
      productCode: s('productCode'),
    );
  }
}

bool _isKitchenReceiptPrinter(PosStorePrinter p) {
  bool has(String t) =>
      p.documentTypes.any((x) => x.toLowerCase() == t.toLowerCase());
  return has(PosCloudDocumentTypes.kitchenSlip) ||
      has(PosCloudDocumentTypes.kitchenVoid) ||
      has(PosLocalPrinterRoles.kitchenSlip) ||
      has(PosLocalPrinterRoles.kitchenVoid);
}

/// Máy tem Agent (chip cloud). Không dùng IsDeviceLocal của máy khác —
/// A7 gửi ID nội bộ A6 thì Agent không claim (chip là bản twin).
Future<PosStorePrinter?> _agentFacingLabelPrinter(PosStorePrinter p) async {
  if (!p.isActive) return null;
  if (_isKitchenReceiptPrinter(p)) return null;
  final facing = await PosPrintDeviceScope.agentFacingPrinter(p.id);
  if (facing == null || !facing.isActive) return null;
  if (!facing.isLabelPrinter) return null;
  if (_isKitchenReceiptPrinter(facing)) return null;
  return facing;
}

/// Máy tem nội bộ trên máy này, hoặc máy tem Agent (A6) để A7/web in hộ.
/// [refresh]: tải lại danh sách máy in khi bản đang giữ đã cũ; false = chỉ xem bản đang giữ, không chờ mạng.
Future<bool> hasReadyCupLabelPrinter({bool refresh = true}) async {
  if (!kIsWeb) {
    final all = await PosLocalPrintersStore.instance.loadAll();
    if (all.any((p) =>
        PosLocalPrintersStore.profileAllowsDirectLocal(p) && p.isLabel)) {
      return true;
    }
  }
  if (refresh) {
    try {
      await PosPrintOrchestrator.instance.refreshConfig();
    } catch (_) {}
  }
  return await _resolveCupLabelCloudPrinter() != null;
}

/// In tem trà sữa / dán ly. True khi mọi tem đã gửi máy.
///
/// Ưu tiên **máy in tem** (KitchenLabel / mọi máy kind=label),
/// không đẩy sang máy hóa đơn Sunmi trừ khi không có máy tem.
Future<bool> printCupLabels({
  required List<CupLabelTicket> tickets,
  DateTime? printedAt,
  bool showFeedback = false,
  PosPrintTemplateV2? templateOverride,
}) async =>
    (await printCupLabelsRemaining(
      tickets: tickets,
      printedAt: printedAt,
      showFeedback: showFeedback,
      templateOverride: templateOverride,
    ))
        .isEmpty;

/// Lệnh tem ly gửi Agent đã nhận nhưng không ra giấy: [tickets] = đúng các tem của lệnh [jobId].
typedef CupLabelCloudHangCallback = void Function(
  List<CupLabelTicket> tickets, {
  required String jobId,
  required String printerName,
});

/// Vì sao lần in tem gần nhất không ra ở máy tem khai trên thiết bị này (máy tắt, khác mạng, rút cáp…); null = không rõ.
/// Phiếu tem treo trước đây chỉ ghi «In tem ly thất bại» — thu ngân không biết phải bật lại máy nào.
String? lastCupLabelFailure;

/// Như [printCupLabels] nhưng trả các tem CHƯA in được (theo thứ tự). Máy tem lỗi giữa chừng (vd hết giấy ở
/// tem thứ 3/5) → chỉ 2 tem cuối cần in lại; trước đây phiếu chờ in lại cả 5 → ra tem trùng.
///
/// [onCloudHang]: tem gửi qua Agent (coi là đã gửi) mà sau đó treo — trước đây chỉ hiện thông báo rồi mất tem,
/// giờ nơi gọi đưa vào «Phiếu chưa in» kèm mã lệnh để in lại / hủy đúng lệnh đó.
Future<List<CupLabelTicket>> printCupLabelsRemaining({
  required List<CupLabelTicket> tickets,
  DateTime? printedAt,
  bool showFeedback = false,
  PosPrintTemplateV2? templateOverride,
  CupLabelCloudHangCallback? onCloudHang,
}) async {
  lastCupLabelFailure = null;
  if (tickets.isEmpty) return const [];
  Future<List<CupLabelTicket>> run(List<CupLabelTicket> part, String? target) =>
      _printCupLabelsOn(
        targetPrinterId: target,
        tickets: part,
        printedAt: printedAt,
        showFeedback: showFeedback,
        templateOverride: templateOverride,
        onCloudHang: onCloudHang,
      );
  // Món gán máy tem (lane tem) → in đúng máy đó; món chưa gán → máy tem mặc định như trước.
  // Trước: mọi tem dồn 1 máy tem, màn «Gán món in tem» không có tác dụng khi in.
  final routes = await _cupLabelRoutes(tickets);
  if (routes.every((r) => r == null)) return run(tickets, null);
  final groups = <String?, List<CupLabelTicket>>{};
  for (var i = 0; i < tickets.length; i++) {
    groups.putIfAbsent(routes[i], () => []).add(tickets[i]);
  }
  final left = Set<CupLabelTicket>.identity();
  for (final e in groups.entries) {
    left.addAll(await run(e.value, e.key));
  }
  return [for (final t in tickets) if (left.contains(t)) t];
}

/// Máy tem gán cho từng tem: gán trên thiết bị này trước, rồi gán cửa hàng (SP → nhóm).
/// Máy đã xóa / tắt coi như chưa gán.
Future<List<String?>> _cupLabelRoutes(List<CupLabelTicket> tickets) async {
  if (tickets.every((t) => (t.productId ?? '').trim().isEmpty)) {
    return List<String?>.filled(tickets.length, null);
  }
  final svc = PosProductPrinterService.instance;
  try {
    await PosPrintOrchestrator.instance.refreshConfig();
    await svc.preload();
  } catch (e) {
    debugPrint('Cup label: không tải gán máy tem — $e');
  }
  String? live(String? id) {
    final v = (id ?? '').trim();
    if (v.isEmpty) return null;
    final p = PosPrintOrchestrator.instance.printerByIdExact(v);
    // Trả id máy tìm được: gán máy chi nhánh khác → máy cùng mã ở chi nhánh này.
    return p != null && p.isActive ? p.id : null;
  }
  final byProduct = <String, String?>{};
  final out = <String?>[];
  for (final t in tickets) {
    final pid = (t.productId ?? '').trim();
    if (pid.isEmpty) {
      out.add(null);
      continue;
    }
    if (!byProduct.containsKey(pid)) {
      final device = kIsWeb
          ? null
          : live(await PosDeviceProductPrinters.instance
              .printerIdForProduct(pid, label: true));
      byProduct[pid] = device ?? live(await svc.resolveLabelPrinterId(pid));
    }
    out.add(byProduct[pid]);
  }
  return out;
}

bool _sameId(String? a, String b) =>
    (a ?? '').trim().toLowerCase() == b.trim().toLowerCase();

/// [targetPrinterId]: in lên đúng máy đã gán (nội bộ nếu có cổng trên máy này, không thì Agent);
/// null = chọn máy tem mặc định như trước.
Future<List<CupLabelTicket>> _printCupLabelsOn({
  String? targetPrinterId,
  required List<CupLabelTicket> tickets,
  DateTime? printedAt,
  bool showFeedback = false,
  PosPrintTemplateV2? templateOverride,
  CupLabelCloudHangCallback? onCloudHang,
}) async {
  if (tickets.isEmpty) return const [];
  if (targetPrinterId == null && !await hasReadyCupLabelPrinter()) {
    if (showFeedback) {
      NotificationOverlayManager().showWarning(
        title: 'Quán chưa có máy in tem',
        message: tr('Cài máy in tem ở Thiết lập SBOX › Máy in rồi in lại.'),
        relatedEntityType: kPosPrintNotifyKind,
      );
    }
    debugPrint('Cup label: bỏ qua — không có máy tem kết nối');
    return tickets;
  }
  final timeFmt = DateFormat('dd/MM/yyyy');
  final hourFmt = DateFormat('HH:mm');
  final when = printedAt ?? DateTime.now();
  final storeNameForCup = (await PosSellStoreSettings.load()).storeName;
  final total = tickets.length;
  // Số tem (tính từ đầu danh sách) đã gửi máy thành công hoặc bỏ qua vì trống.
  var done = 0;

  void feedbackOk(String message) {
    if (showFeedback) {
      NotificationOverlayManager().showSuccess(title: 'Tem ly', message: tr(message));
    }
  }

  // Mẫu tem ly (trình soạn tem) + dữ liệu từng tem — vẽ cùng bộ vẽ với màn soạn.
  final design = await _loadKitchenDesign();
  final datas = _cupDataList(
    tickets: tickets,
    timeFmt: timeFmt,
    hourFmt: hourFmt,
    when: when,
    storeName: storeNameForCup,
  );

  /// Raster một tem theo mẫu; null = tem trống (bỏ qua tem này).
  Future<({Uint8List raster, int widthPx, int heightPx})?> renderOne(
    Map<String, String> data,
    PosLabelPrinterSettings settings,
  ) async {
    final r = await design.render(data, dpi: settings.dpi, shiftRightMm: settings.designShiftRightMm);
    return PosLabelRenderer.hasEnoughInk(r.raster) ? r : null;
  }

  if (!kIsWeb) {
    final all = await PosLocalPrintersStore.instance.loadAll();
    // 1) Máy tem nội bộ đã cài (USB/BT/Sunmi/LAN) + role KitchenLabel.
    // Không có local — chỉ lanHost Agent → cloud phía dưới.
    var labelTargets = all
        .where((p) =>
            PosLocalPrintersStore.profileAllowsDirectLocal(p) &&
            p.isLabel &&
            (targetPrinterId != null
                ? _sameId(p.storePrinterId, targetPrinterId)
                : p.hasRole(PosLocalPrinterRoles.kitchenLabel)))
        .toList();
    // 2) Mọi máy tem nội bộ đang bật (kể cả chỉ BarcodeLabel)
    if (labelTargets.isEmpty && targetPrinterId == null) {
      labelTargets = all
          .where((p) =>
              PosLocalPrintersStore.profileAllowsDirectLocal(p) && p.isLabel)
          .toList();
    }

    if (labelTargets.length > 1) {
      final want =
          ((await _resolveCupLabelCloudPrinter())?.id ?? '').trim().toLowerCase();
      if (want.isNotEmpty) {
        labelTargets.sort((a, b) {
          final aHit =
              (a.storePrinterId ?? '').trim().toLowerCase() == want;
          final bHit =
              (b.storePrinterId ?? '').trim().toLowerCase() == want;
          if (aHit != bHit) return aHit ? -1 : 1;
          return 0;
        });
      }
    }

    if (labelTargets.isNotEmpty) {
      var anyInk = false;
      // Khổ in = khổ mẫu tem ly (soạn đúng cuộn tem đang dùng).
      // Máy đầu lỗi giữa chừng → máy sau in tiếp từ tem chưa ra (không in lại tem đã ra).
      final widthMm = design.widthMm;
      final heightMm = design.heightMm;
      for (final p in labelTargets) {
        if (done >= total) break;
        final settings = p.toLabelSettings().copyWith(enabled: true);
        final rest = datas.sublist(done);
        for (var i = 0; i < rest.length; i++) {
          final r = await renderOne(rest[i], settings);
          if (r == null) {
            done++;
            continue;
          }
          anyInk = true;
          final ok = await PosLabelPrinterService.printCupRasters(
            [r],
            settings: settings,
            widthMm: widthMm,
            heightMm: heightMm,
          );
          if (!ok) {
            lastCupLabelFailure ??= PosPrintOrchestrator.localPrinterUnreachableReason(
              printerName: p.name,
              connectionType: p.connectionType,
              lanHost: p.lanHost,
              lanPort: p.lanPort,
            );
            break;
          }
          done++;
        }
      }
      if (!anyInk && done >= total) {
        if (showFeedback) {
          NotificationOverlayManager().showError(
            title: 'Tem ly trống',
            message: tr('Mẫu tem không vẽ được chữ. Mở Mẫu in › Tem báo bếp để kiểm tra lại mẫu.'),
          );
        }
        return const [];
      }
      if (done >= total) {
        feedbackOk('Đã in lên máy tem');
        return const [];
      }
    }

    // 3) Máy nhiệt nội bộ có role KitchenLabel — không dùng máy phiếu chế biến.
    final thermalCup = all
        .where((p) =>
            PosLocalPrintersStore.profileAllowsDirectLocal(p) &&
            !p.isLabel &&
            (targetPrinterId != null
                // Món gán máy này (lane tem) → in đúng máy đó dù máy cũng in phiếu bếp.
                ? _sameId(p.storePrinterId, targetPrinterId)
                : p.hasRole(PosLocalPrinterRoles.kitchenLabel) &&
                    !p.hasRole(PosLocalPrinterRoles.kitchenSlip) &&
                    !p.hasRole(PosLocalPrinterRoles.kitchenVoid)))
        .toList();
    if (thermalCup.isNotEmpty && done < total) {
      for (final p in thermalCup) {
        final prepared =
            await PosPrinterTransport.prepareLocalSettings(p.toThermalSettings());
        final cupSettings = prepared.copyWith(
          feedBeforeCut: 8,
          openCashDrawer: false,
        );
        // Ảnh tem (ESC/POS, cả Sunmi) thu vừa khổ giấy. Gửi gộp một lệnh (tất cả hoặc không).
        final ok = await PosPrintOrchestrator.instance.dispatchLocalEscPos(
          bytes: await _cupReceiptBytes(design, datas.sublist(done), cupSettings.paperWidthMm),
          showFeedback: false,
          successTitle: 'Tem ly',
          settingsOverride: cupSettings,
          documentType: PosPrintDocumentTypes.kitchenLabel,
          skipDedup: true,
        );
        if (ok) {
          done = total;
          break;
        }
      }
      if (done >= total) {
        feedbackOk('Đã in tem ly');
        return const [];
      }
    }
  }

  // Cloud → Print Agent (các tem còn lại).
  final rest = datas.sublist(done);

  await PosPrintOrchestrator.instance.refreshConfig();
  var cloudPrinter = targetPrinterId != null
      ? await PosPrintDeviceScope.agentFacingPrinter(targetPrinterId)
      : await _resolveCupLabelCloudPrinter();
  if (cloudPrinter != null &&
      PosPrintOrchestrator.instance.isServedBySelfAgent(cloudPrinter)) {
    // Agent chính máy này không nhận lệnh do mình gửi → tem treo; báo lỗi để thu ngân in lại.
    debugPrint('Cup label: bỏ cloud ${cloudPrinter.name} — Agent là chính máy này');
    cloudPrinter = null;
  }
  PosPrintHangCallback? hangFor(List<CupLabelTicket> part) => onCloudHang == null
      ? null
      : ({
          required String jobId,
          required String documentType,
          required String printerId,
          required String printerName,
          String? referenceNo,
        }) =>
          onCloudHang(List.of(part), jobId: jobId, printerName: printerName);
  if (cloudPrinter != null && rest.isNotEmpty) {
    try {
      // Máy tem (TSPL/Xprinter): phải gửi bitmap TSPL — EscPos ghi USB «OK»
      // nhưng Tem 350BM không in gì.
      if (cloudPrinter.isLabelPrinter) {
        final labelSettings = toLabelSettings(cloudPrinter);
        // Khổ in = khổ mẫu tem ly.
        final widthMm = design.widthMm;
        final heightMm = design.heightMm;
        for (var i = 0; i < rest.length; i++) {
          final r = await renderOne(rest[i], labelSettings);
          if (r == null) {
            done++;
            continue;
          }
          final job = PosLabelPrinterService.buildCupRasterByteJobs(
            [r],
            settings: labelSettings,
            widthMm: widthMm,
            heightMm: heightMm,
          ).first;
          final ok = await PosPrintOrchestrator.instance.dispatchEscPos(
            documentType: PosCloudDocumentTypes.kitchenLabel,
            bytes: job,
            printerId: cloudPrinter.id,
            showFeedback: showFeedback && done == total - 1,
            successTitle: 'Tem ly',
            skipDedup: true,
            // Không treo UI 90s chờ Completed — Agent Claimed = đang in tem.
            waitForCompletion: false,
            acceptClaimedAsSuccess: true,
            hangAfter: const Duration(seconds: 90),
            referenceNo: cupLabelReference(tickets[done].orderNo, done, total),
            onHang: hangFor([tickets[done]]),
          );
          if (!ok) break;
          done++;
        }
        if (done >= total) return const [];
      } else if (targetPrinterId != null ||
          !_isKitchenReceiptPrinter(cloudPrinter)) {
        final cupSettings = toThermalSettings(cloudPrinter).copyWith(
          feedBeforeCut: 8,
          openCashDrawer: false,
        );
        final merged = await _cupReceiptBytes(design, rest, cupSettings.paperWidthMm);
        final ok = await PosPrintOrchestrator.instance.dispatchEscPos(
          documentType: PosCloudDocumentTypes.kitchenLabel,
          bytes: merged,
          printerId: cloudPrinter.id,
          showFeedback: showFeedback,
          successTitle: 'Tem ly',
          skipDedup: true,
          waitForCompletion: false,
          acceptClaimedAsSuccess: true,
          hangAfter: const Duration(seconds: 90),
          referenceNo: tickets[done].orderNo,
          onHang: hangFor(tickets.sublist(done)),
        );
        if (ok) return const [];
      } else {
        debugPrint(
          'Cup label: bỏ Agent ${cloudPrinter.name} — máy phiếu chế biến',
        );
      }
    } catch (e) {
      debugPrint('Cloud cup label failed: $e');
    }
  }

  // Không fallback EscPos «Ban: …» lên máy phiếu chế biến / máy bất kỳ.
  debugPrint('Cup label: còn ${total - done}/$total tem chưa in');
  if (showFeedback) {
    NotificationOverlayManager().showError(
      title: done > 0 ? 'Mới in $done/$total tem ly' : 'Tem ly chưa in',
      message: tr(lastCupLabelFailure ?? 'Tem chưa gửi được tới máy in tem. Kiểm tra máy in ở Thiết lập SBOX › Máy in.'),
      relatedEntityType: kPosPrintNotifyKind,
    );
  }
  return tickets.sublist(done);
}

/// Tem ly từ lệnh in máy chủ (đơn QR / online — Agent): in thẳng lên đúng máy cửa hàng đã chọn cho
/// «Tem báo bếp», máy tem (TSPL / ZPL / ESC raster) hoặc máy nhiệt có vai trò tem.
Future<bool> printCupTicketsOnStorePrinter({
  required List<CupLabelTicket> tickets,
  required bool isLabelPrinter,
  required PosLabelPrinterSettings labelSettings,
  required PosThermalPrinterSettings thermalSettings,
}) async {
  if (tickets.isEmpty) return true;
  final design = await _loadKitchenDesign();
  final storeName = (await PosSellStoreSettings.load()).storeName;
  final datas = _cupDataList(
    tickets: tickets,
    timeFmt: DateFormat('dd/MM/yyyy'),
    hourFmt: DateFormat('HH:mm'),
    when: DateTime.now(),
    storeName: storeName,
  );
  if (!isLabelPrinter) {
    final cupSettings = thermalSettings.copyWith(feedBeforeCut: 8, openCashDrawer: false);
    return PosPrintOrchestrator.instance.dispatchLocalEscPos(
      bytes: await _cupReceiptBytes(design, datas, cupSettings.paperWidthMm),
      showFeedback: false,
      successTitle: 'Tem ly',
      settingsOverride: cupSettings,
      documentType: PosPrintDocumentTypes.kitchenLabel,
      skipDedup: true,
    );
  }
  final settings = labelSettings.copyWith(enabled: true);
  final rasters = <({Uint8List raster, int widthPx, int heightPx})>[];
  for (final data in datas) {
    final r = await design.render(data, dpi: settings.dpi, shiftRightMm: settings.designShiftRightMm);
    if (PosLabelRenderer.hasEnoughInk(r.raster)) rasters.add(r);
  }
  if (rasters.isEmpty) return false;
  return PosLabelPrinterService.printCupRasters(
    rasters,
    settings: settings,
    widthMm: design.widthMm,
    heightMm: design.heightMm,
  );
}

/// Máy tem Agent (chip cloud). A7 không cài tem — không lấy IsDeviceLocal A6.
Future<PosStorePrinter?> _resolveCupLabelCloudPrinter() async {
  final orch = PosPrintOrchestrator.instance;

  Future<PosStorePrinter?> pick(Iterable<PosStorePrinter> list) async {
    PosStorePrinter? firstReady;
    final sorted = [...list]
      ..sort((a, b) {
        if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
        final ac = a.isDeviceLocal ? 1 : 0;
        final bc = b.isDeviceLocal ? 1 : 0;
        if (ac != bc) return ac.compareTo(bc);
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    for (final p in sorted) {
      final facing = await _agentFacingLabelPrinter(p);
      if (facing == null) continue;
      if (facing.isDefault) return facing;
      firstReady ??= facing;
    }
    return firstReady;
  }

  for (final doc in [
    PosCloudDocumentTypes.kitchenLabel,
    PosCloudDocumentTypes.barcodeLabel,
  ]) {
    final hit = await pick(orch.resolvePrinters(doc));
    if (hit != null) {
      debugPrint(
        'Cup label: Agent ${hit.name} (${hit.id}) doc=$doc',
      );
      return hit;
    }
  }
  final fallback = await pick(orch.printers);
  if (fallback != null) {
    debugPrint(
      'Cup label: Agent fallback ${fallback.name} (${fallback.id})',
    );
  }
  return fallback;
}

/// Mã tham chiếu riêng cho từng tem của đơn («HD0015 · 2/5»): hai ly giống hệt nhau (mẫu tem không có số thứ tự) mà cùng mã thì
/// máy chủ coi là gửi lặp, chỉ in một tem.
String? cupLabelReference(String? orderNo, int index, int total) {
  final no = (orderNo ?? '').trim();
  if (total <= 1) return no.isEmpty ? null : no;
  return [if (no.isNotEmpty) no, '${index + 1}/$total'].join(' · ');
}

/// Topping trên một dòng chạy liền («+ Trân châu x2, Thạch, Pudding») — tem 40×30 / 50×30 không đủ chỗ
/// cho mỗi topping một dòng. Ô gộp «Ghi_Chu» vẫn giữ mỗi dòng một topping như phiếu bếp.
String cupToppingInline(String toppingLines) {
  final items = toppingLines
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .map((e) => e.startsWith('+') ? e.substring(1).trim() : e)
      .where((e) => e.isNotEmpty)
      .toList();
  return items.isEmpty ? '' : '+ ${items.join(', ')}';
}

/// Dữ liệu từng tem ly cho mẫu (trường giống màn soạn tem: Ten_Ban, So_Luong, Ghi_Chu…).
List<Map<String, String>> _cupDataList({
  required List<CupLabelTicket> tickets,
  required DateFormat timeFmt,
  required DateFormat hourFmt,
  required DateTime when,
  String? storeName,
}) {
  final out = <Map<String, String>>[];
  for (final t in tickets) {
    final noteParts = <String>[];
    final tops = (t.toppings ?? '').trim();
    final topText = tops.isEmpty ? '' : posToppingLabelText(tops);
    if (topText.isNotEmpty) noteParts.add(topText);
    final note = (t.note ?? '').trim();
    if (note.isNotEmpty) noteParts.add(note);
    final code = (t.productCode ?? '').trim();
    final bc = (t.barcode ?? '').trim();
    out.add({
      'Ten_Cua_Hang': (storeName ?? '').trim(),
      // Mẫu khối (bản A6) không có kiểu chữ in hoa → trường riêng; mẫu trình soạn tự suy từ Ten_Cua_Hang.
      'Ten_Cua_Hang_In_Hoa': (storeName ?? '').trim().toUpperCase(),
      'Ten_Ban': (t.tableLabel ?? '').trim(),
      'Ma_Don_Hang': (t.orderNo ?? '').trim(),
      'Ngay': timeFmt.format(when),
      'Gio': hourFmt.format(when),
      'Ten_Hang_Hoa': t.productName.trim().isEmpty ? 'Món' : t.productName.trim(),
      'Ghi_Chu': noteParts.join('\n'),
      // Topping và ghi chú tách riêng — mẫu tem đặt hai ô khác nhau.
      'Topping': cupToppingInline(topText),
      'Ghi_Chu_Mon': note,
      // Topping + ghi chú chạy liền một đoạn — mẫu có mã vạch ít chỗ (tem 40×30).
      'Topping_Ghi_Chu': [cupToppingInline(topText), note].where((e) => e.isNotEmpty).join(' · '),
      'Ngay_Gio_In': '${hourFmt.format(when)} ${timeFmt.format(when)}',
      'So_Luong': (t.qtyLabel ?? '1').trim().isEmpty ? '1' : (t.qtyLabel ?? '1').trim(),
      'Don_Vi_Tinh': (t.unitLabel ?? '').trim(),
      'Ma_Hang': code,
      // Hàng chưa có mã vạch → mã hàng (CODE128 đọc được chữ + số), mẫu có mã vạch vẫn in.
      'Ma_Vach': bc.isNotEmpty ? bc : code,
      'Don_Gia': (t.price ?? 0) > 0 ? NumberFormat('#,##0', 'vi_VN').format(t.price) : '',
      'Tieu_De_In': 'TEM LY',
    });
  }
  return out;
}

/// Tem ly in trên máy hóa đơn (K58 / K80, Sunmi): ảnh tem theo mẫu, thu nhỏ vừa khổ in (384 / 576 điểm).
Future<List<int>> _cupReceiptBytes(_CupLabelLayout design, List<Map<String, String>> datas, int paperWidthMm) async {
  final maxDots = paperWidthMm <= 58 ? 384 : 576;
  final dpi = math.min(203, (maxDots / design.widthMm * 25.4).floor());
  final out = <int>[];
  for (final data in datas) {
    final r = await design.render(data, dpi: dpi);
    if (PosLabelRenderer.hasEnoughInk(r.raster)) out.addAll(PosLabelPrinterService.escPosRasterBytes(r));
  }
  return out;
}

DateTime? _lastDesignWarnAt;

/// Mẫu tem ly của cửa hàng. Không lấy được mẫu (mất mạng, máy chủ chậm, chưa có mẫu, mẫu
/// không đọc được) thì BÁO — trước đây im lặng in mẫu dựng sẵn nên sửa mẫu xong vẫn ra tem cũ.
/// Báo nhiều nhất 1 lần / 5 phút để không chặn quầy.
/// Câu báo cho người bán khi tem KHÔNG in theo mẫu của cửa hàng.
String? _cupDesignWarning(PosLabelDesignForPrint r) => switch (r.fallback) {
      PosLabelDesignFallback.none => null,
      PosLabelDesignFallback.offlineCopy =>
        tr('Không gọi được máy chủ — in theo mẫu tem lưu trên máy, có thể là mẫu cũ.'),
      PosLabelDesignFallback.timeout =>
        tr('Máy chủ không trả mẫu tem trong 8 giây — in theo mẫu dựng sẵn.'),
      PosLabelDesignFallback.noTemplate =>
        tr('Cửa hàng chưa có mẫu tem ly nào — in theo mẫu dựng sẵn.'),
      PosLabelDesignFallback.unreadable =>
        tr('Mẫu tem ly không đọc được — in theo mẫu dựng sẵn.'),
      PosLabelDesignFallback.loadFailed =>
        tr('Không tải được mẫu tem ly — in theo mẫu dựng sẵn.'),
    };

/// Mẫu tem ly dùng khi in. Mẫu khối (soạn ở «Mẫu in → Tem báo bếp» của bản Android 6) vẽ bằng ĐÚNG bộ vẽ
/// khối của màn xem trước (lề 2 mm, cỡ chữ 1.0, khổ theo mẫu) → tem in ra giống hệt màn thiết lập. Trước đây
/// mẫu khối bị chuyển xấp xỉ sang dạng trình soạn rồi mới vẽ: mất «2/5 Size L» cạnh tên món, topping chỉ còn
/// một dòng chữ rất nhỏ, tên món to hơn, cả tem dời phải 3 mm. Mẫu soạn bằng trình soạn tem (app chính / web)
/// vẫn vẽ bằng bộ vẽ trình soạn như cũ.
class _CupLabelLayout {
  const _CupLabelLayout(this.designOf, this.blocks);

  final PosLabelDesign designOf;
  final PosPrintTemplateV2? blocks;

  double get widthMm {
    final b = blocks;
    return b == null ? designOf.widthMm : PosPrintPaperSizes.widthMm(b.paperSize);
  }

  double get heightMm {
    final b = blocks;
    return b == null ? designOf.heightMm : PosPrintPaperSizes.heightMm(b.paperSize);
  }

  Future<({Uint8List raster, int widthPx, int heightPx})> render(
    Map<String, String> data, {
    int dpi = 203,
    double shiftRightMm = 0,
  }) async {
    final b = blocks;
    if (b == null) {
      return PosLabelDesignPainter.renderRowRaster(designOf.copyWith(columns: 1), [data],
          dpi: dpi, shiftRightMm: shiftRightMm);
    }
    // Khối «Tên hàng» là dòng món — phải có đúng 1 dòng (SL «2/5», ĐVT / size, ghi chú + topping mỗi món một dòng).
    final output = PosPrintTemplateCompiler.compile(
      template: b,
      data: data,
      lineItems: [
        {
          for (final k in const ['Ten_Hang_Hoa', 'So_Luong', 'Don_Vi_Tinh', 'Ghi_Chu', 'Don_Gia', 'Ma_Hang', 'Ma_Vach'])
            k: data[k] ?? '',
        },
      ],
    );
    // Cùng thông số với màn xem trước (PosPrintExactPreview): không lấy lề / cỡ chữ của máy tem.
    // Chỉ dời cả tem sang phải khi máy tem chỉnh «Lề trái» vượt mặc định (designShiftRightMm).
    final shift = shiftRightMm.clamp(0.0, 8.0).toDouble();
    return PosLabelRenderer.renderCompiledLabel(
      output: output,
      widthMm: widthMm,
      heightMm: heightMm,
      dpi: dpi,
      marginLeftMm: 2.0 + shift,
      marginRightMm: math.max(0.0, 2.0 - shift),
    );
  }
}

/// Ảnh một tem ly đúng như lúc in (máy tem 203 dpi) từ mẫu đã tải — cho test so với màn xem trước.
@visibleForTesting
Future<({Uint8List raster, int widthPx, int heightPx})> renderCupLabelForPrint(
  PosLabelDesignForPrint loaded,
  Map<String, String> data, {
  int dpi = 203,
  double shiftRightMm = 0,
}) =>
    _CupLabelLayout(loaded.design, loaded.blocks).render(data, dpi: dpi, shiftRightMm: shiftRightMm);

Future<_CupLabelLayout> _loadKitchenDesign() async {
  final r = await loadPosLabelDesignForPrintDetail(PosPrintDocumentTypes.kitchenLabel);
  final w = _cupDesignWarning(r);
  if (w != null) {
    debugPrint('Tem ly: $w');
    final now = DateTime.now();
    if (_lastDesignWarnAt == null ||
        now.difference(_lastDesignWarnAt!) > const Duration(minutes: 5)) {
      _lastDesignWarnAt = now;
      NotificationOverlayManager().showWarning(
        title: 'Tem ly không theo mẫu',
        message: w,
      );
    }
  }
  return _CupLabelLayout(r.design, r.blocks);
}
