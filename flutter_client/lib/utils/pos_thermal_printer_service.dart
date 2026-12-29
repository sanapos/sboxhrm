import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

import 'package:intl/intl.dart';




import '../models/pos_sale_order.dart';
import '../models/pos_print_template_v2.dart';
import 'pos_sell_store_settings.dart';
import 'pos_topping_format.dart';

import 'pos_esc_pos_text_codec.dart';

import 'pos_print_code_lines.dart';
import 'pos_print_template_compiler.dart';

import 'pos_thermal_bitmap.dart';

import 'pos_printer_transport.dart';
import 'pos_printer_hardware.dart';
import 'pos_receipt_layout.dart';
import 'pos_receipt_money.dart';

import 'pos_table_label.dart';

import 'pos_sunmi_native_print.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_printer_peripheral.dart';
import 'pos_vietqr_helper.dart';
import '../l10n/app_tr.dart';



/// In hóa đơn ra máy in nhiệt (LAN / Sunmi / Bluetooth).

class PosThermalPrinterService {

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
  static final _dateOnly = DateFormat('dd/MM/yyyy');



  static Future<bool> isSunmiDevice() async {
    return PosPrinterTransport.isSunmiDevice();
  }



  static Future<List<Map<String, String>>> listBluetoothDevices({
    bool askPermission = true,
  }) async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return [];
    final r = await PosPrinterHardware.listBluetoothForPicker(
        askPermission: askPermission);
    return r.devices;
  }

  /// Giống [listBluetoothDevices] kèm gợi ý khi danh sách rỗng.
  static Future<({List<Map<String, String>> devices, String? hint})>
      listBluetoothDevicesWithHint() =>
          PosPrinterHardware.listBluetoothForPicker();




  static Future<bool> printSaleOrder(

    PosSaleOrder order, {

    required PosThermalPrinterSettings settings,

    String? storeName,

    String? storeAddress,

    String? storePhone,

    bool mergeSameItems = true,

    int copies = 1,

    String? vietQrImageUrl,

  }) async {

    if (!settings.enabled || kIsWeb) return false;

    final bytes = await _buildEscPosReceipt(

      order: order,

      settings: settings,

      storeName: storeName,

      storeAddress: storeAddress,

      storePhone: storePhone,

      mergeSameItems: mergeSameItems,

      vietQrImageUrl: vietQrImageUrl,

    );



    for (var c = 0; c < copies.clamp(1, 10); c++) {

      final ok = await _sendBytes(settings, bytes);

      if (!ok) return false;

    }

    return true;

  }



  /// Điều cần báo sau khi in thử; null = ổn. Dịch vụ in Sunmi nhận lệnh cả khi thiết bị không gắn
  /// máy in (D2 đời 2) — chỉ dựa vào «đã gửi» thì app báo xanh mà không có tờ giấy nào ra.
  static Future<String?> testPrintProblem(
    PosThermalPrinterSettings settings, {
    required bool sent,
  }) async {
    if (kIsWeb || settings.connectionType != PosThermalConnectionType.sunmi) return null;
    final err = PosPrinterTransport.lastSunmiError;
    if (!sent && err != null) {
      return 'Máy in Sunmi báo lỗi ($err) — kiểm tra giấy / nắp máy rồi in lại';
    }
    if (await PosPrinterTransport.sunmiBuiltinPrinterPresent()) return null;
    return noBuiltinSunmiPrinter;
  }

  static const noBuiltinSunmiPrinter =
      'Không thấy máy in gắn trong thiết bị này. Nếu giấy không ra, hãy chọn kết nối LAN, USB hoặc Bluetooth.';

  static Future<bool> testPrint(PosThermalPrinterSettings settings) async {

    if (!settings.enabled || kIsWeb) return false;

    // Chỉ in native Sunmi khi kết nối đã chọn là Sunmi — không ép máy Sunmi
    // khi đang cấu hình USB / BT / LAN ngoài.
    if (settings.connectionType == PosThermalConnectionType.sunmi) {
      final nativeOk = await PosSunmiNativePrint.printTest(
        storeLabel: 'SBOX POS',
        feedLines: settings.resolvedFeedBeforeCut,
        paperWidthMm: settings.paperWidthMm,
      );
      if (nativeOk) return true;
      // Máy đã báo rõ lỗi (hết giấy, mở nắp): gửi thêm bản thứ hai chỉ làm ra 2 tờ khi lắp giấy.
      if (PosPrinterTransport.lastSunmiError != null) return false;
    }

    final bytes = await buildTestEscPosBytes(settings);

    return _sendBytes(settings, bytes);

  }

  /// In lần lượt 4 chế độ chữ (image / tcvn3 / cp1258 / utf8) để chọn mode đúng máy.
  /// Trả về số phiếu gửi thành công.
  /// [sunmiNativeOnly] = true khi máy Sunmi (ESC/POS mode không dùng cho HĐ native).
  static Future<int> probeTextModes(PosThermalPrinterSettings settings) async {
    if (kIsWeb) return 0;

    // Chỉ khi cấu hình kết nối Sunmi — không ghi đè USB/BT/LAN.
    if (settings.connectionType == PosThermalConnectionType.sunmi) {
      final ok = await PosSunmiNativePrint.printTest(
        storeLabel: 'SBOX POS — Sunmi UTF-8',
        feedLines: settings.resolvedFeedBeforeCut,
        paperWidthMm: settings.paperWidthMm,
      );
      return ok ? -1 : 0;
    }

    const modes = [
      PosThermalTextMode.image,
      PosThermalTextMode.tcvn3,
      PosThermalTextMode.cp1258,
      PosThermalTextMode.utf8,
    ];
    var okCount = 0;
    for (final mode in modes) {
      final draft = settings.copyWith(enabled: true, textMode: mode);
      final bytes = await _buildProbeReceipt(draft, mode);
      final ok = await _sendBytes(draft, bytes);
      if (ok) okCount++;
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
    return okCount;
  }

  static Future<List<int>> _buildProbeReceipt(
    PosThermalPrinterSettings settings,
    PosThermalTextMode mode,
  ) async {
    final b = await _EscPosBuilder.create(settings);
    b.center();
    await b.boldLine('SBOX — THU CHE DO CHU', size: 24);
    await b.line('Mode: ${mode.key}');
    await b.line(mode.label);
    await b.line('Tieng Viet: Dau phong da ca');
    await b.line('Có dấu: Đậu phộng — 35.000đ');
    await b.line('Hoa: ĂÂÊÔƠƯ ĐẠ');
    await b.line(_date.format(DateTime.now()));
    await b.finishAsync();
    return b.bytes;
  }



  /// Tạo byte ESC/POS hóa đơn bán (dùng cho cloud print / agent).

  static Future<List<int>> buildSaleOrderEscPosBytes(

    PosSaleOrder order, {

    required PosThermalPrinterSettings settings,

    String? storeName,

    String? storeAddress,

    String? storePhone,

    bool mergeSameItems = true,

    String? vietQrImageUrl,

    List<PosSaleOrderLine>? linesOverride,

    bool warehouseSlip = false,
    @Deprecated('Use warehouseSlip') bool kitchenSlip = false,
    String? slipTitle,

    double vatAmount = 0,

    double surchargeAmount = 0,

    double deliveryFee = 0,

  }) =>

      _buildEscPosReceipt(

        order: order,

        settings: settings,

        storeName: storeName,

        storeAddress: storeAddress,

        storePhone: storePhone,

        mergeSameItems: mergeSameItems,

        vietQrImageUrl: (warehouseSlip || kitchenSlip) ? null : vietQrImageUrl,

        linesOverride: linesOverride,

        warehouseSlip: warehouseSlip || kitchenSlip,
        slipTitle: slipTitle,

        vatAmount: vatAmount,

        surchargeAmount: surchargeAmount,

        deliveryFee: deliveryFee,

      );



  static Future<List<int>> buildTestEscPosBytes(

    PosThermalPrinterSettings settings,

  ) =>

      _buildTestReceipt(settings);



  /// In từ mẫu V2 đã biên dịch (bitmap Zywell / ESC/POS).
  ///
  /// Chế độ ảnh: cùng [compiledStepToImageLine] như A6 Sunmi native —
  /// 4 cột hàng hóa, không ép chuỗi monospace (Agent/XP-80C hay lệch cột).
  static Future<List<int>> buildCompiledEscPosBytes(
    PosPrintCompiledOutput output, {
    required PosThermalPrinterSettings settings,
  }) async {
    final b = await _EscPosBuilder.create(settings);
    b._frameStyle = output.frameStyle;
    b._frameInsetMm = output.frameInsetMm;
    // Mẫu K58 trên máy 80 mm: giữ bề rộng mẫu, căn giữa giấy.
    b._frameMarginMm = output.frameMarginOn(settings.paperWidthMm.toDouble());
    b._sidePaddingMm = output.sidePaddingOn(settings.paperWidthMm.toDouble());
    bool rule(int i) {
      final s = i >= 0 && i < output.steps.length ? output.steps[i] : null;
      return s is PosPrintCompiledLine && s.isDivider;
    }

    for (var i = 0; i < output.steps.length; i++) {
      final step = output.steps[i];
      if (step is PosPrintCompiledQr && settings.isImpact) {
        // Máy kim không in ảnh QR — chỉ in chú thích / số tiền.
        b.center();
        if (step.caption.trim().isNotEmpty) await b.line(step.caption.trim());
        if (step.amountText != null && step.amountText!.trim().isNotEmpty) {
          await b.line('${step.amountText!.trim()} đ');
        }
        continue;
      }
      if (step is PosPrintCompiledBarcode && settings.isImpact) {
        // Máy kim không in mã vạch → in mã dạng chữ.
        b.center();
        await b.line(step.data.trim());
        continue;
      }
      if (step is PosPrintCompiledQr || step is PosPrintCompiledBarcode) {
        // Mã vạch / QR vẽ bằng cùng bộ vẽ với bản xem trước của trình soạn mẫu.
        final lines = await posPrintCodeStepLines(step, paperDots: b._paperDots);
        if (b._useImageBatch) {
          for (final l in lines) {
            b.queueReceiptImageLine(l);
          }
        } else if (lines.isNotEmpty) {
          final raster = await PosThermalBitmapEncoder.receiptToRaster(
            lines,
            paperDots: b._paperDots,
            sidePaddingMm: b._sidePaddingMm,
            initPrinter: false,
          );
          if (raster != null) b.appendRaw(raster);
        }
        continue;
      }

      // Ảnh: pipeline V2 giống A6 (cột SL / Đ.giá / TT).
      if (b._useImageBatch) {
        final img = compiledStepToImageLine(step);
        if (img != null) b.queueReceiptImageLine(img);
        continue;
      }

      if (step is PosPrintCompiledImage) {
        if (settings.isImpact) continue; // máy kim không in ảnh (logo…)
        final dots = PosThermalBitmapEncoder.paperDots(settings.paperWidthMm);
        final raster = await PosThermalBitmapEncoder.receiptToRaster(
          [compiledStepToImageLine(step)!],
          paperDots: dots,
          sidePaddingMm: b._sidePaddingMm,
          initPrinter: false,
        );
        if (raster != null) b.appendRaw(raster);
        continue;
      }

      if (step is PosPrintCompiledLine) {
        final line = step;
        if (line.isDivider) {
          await b.separator();
          continue;
        }
        final cell = line.cell;
        if (cell != null) {
          await b.itemSubLine(line.text, cell);
          if (cell.bottom && !rule(i + 1)) b.itemRule(cell.padBottom);
          continue;
        }
        if (line.center) {
          b.center();
        } else if (line.right) {
          b.right();
        } else {
          b.left();
        }
        if (line.text.trim().isEmpty) {
          b.feed(1);
          continue;
        }
        if (line.bold) {
          await b.boldLine(line.text, size: line.fontSize);
        } else {
          await b.line(line.text);
        }
      } else if (step is PosPrintCompiledSaleRow) {
        b.left();
        final layout = PosReceiptLayout.fromSettingsChars(b.maxChars);
        final cell = step.cell;
        final lead = cell?.leadText ?? '';
        if (cell != null && i > 0 && !rule(i - 1)) {
          cell.top ? b.itemRule(cell.padTop) : b.feedDots(cell.padTop * 2);
        }
        final rows = step.nameOnly
            ? [
                for (final (n, t) in PosReceiptLayout.wrap(step.name, layout.chars - lead.length).indexed)
                  '${n == 0 ? lead : ' ' * lead.length}$t',
              ]
            : (step.showQty && !step.showPrice && !step.showTotal)
                ? layout.nameQtyRows(name: step.name, qty: step.qty, lead: lead)
                : layout.saleItemRows(
                    name: step.name,
                    qty: step.showQty ? step.qty : '',
                    price: step.showPrice ? step.price : '',
                    total: step.showTotal ? step.total : '',
                    lead: lead,
                  );
        for (final row in rows) {
          if (step.bold) {
            await b.boldLine(row, size: step.fontSize);
          } else {
            await b.line(row);
          }
        }
        if (cell != null && cell.bottom && !rule(i + 1)) b.itemRule(cell.padBottom);
      } else if (step is PosPrintCompiledPair) {
        b.left();
        if (step.bold) {
          await b.boldPair(step.left, step.right);
        } else {
          await b.pair(step.left, step.right);
        }
      }
    }
    await b.finishAsync();
    return b.bytes;
  }



  /// Phiếu text đơn giản (cuối ngày, phiếu kho…).

  static Future<List<int>> buildTextEscPosBytes({
    required PosThermalPrinterSettings settings,
    String? title,
    required List<String> lines,
    String? footer,
    String? header,
    bool tabular = false,
  }) async {
    final b = await _textSlip(
      textSlipSettings(settings),
      title: title,
      lines: lines,
      footer: footer,
      header: header,
      tabular: tabular,
    );
    await b.finishAsync();
    return b.bytes;
  }

  /// Phiếu chữ gửi thô UTF-8 ra «���» trên máy in không có bảng mã đó (Sunmi luôn bị đặt utf8, Xprinter chọn nhầm)
  /// → vẽ ảnh như hóa đơn. TCVN3 / CP1258 / không dấu người dùng tự chọn thì giữ nguyên.
  static PosThermalPrinterSettings textSlipSettings(PosThermalPrinterSettings s) =>
      s.resolvedTextMode == PosThermalTextMode.utf8 && !s.isImpact
          ? s.copyWith(textMode: PosThermalTextMode.image)
          : s;

  /// Các dòng ảnh của phiếu chữ — máy Sunmi in bằng printImage, cùng mẫu với máy in ngoài.
  static Future<List<PosReceiptImageLine>> buildTextImageLines({
    required PosThermalPrinterSettings settings,
    String? title,
    required List<String> lines,
    String? footer,
    String? header,
    bool tabular = false,
  }) async {
    final b = await _textSlip(
      settings.copyWith(textMode: PosThermalTextMode.image),
      title: title,
      lines: lines,
      footer: footer,
      header: header,
      tabular: tabular,
    );
    return List.of(b._imageLines);
  }

  /// [tabular] — phiếu dạng bảng (tổng kết ca / cuối ngày): dòng «-----» → đường kẻ, dòng «nhãn␠␠…␠␠số» → cặp
  /// trái/phải thẳng cột, dòng [productRow] → 3 cột tên / SL / tiền, đề mục IN HOA → đậm giữa, còn lại căn trái.
  /// Không bật thì in nguyên dòng (căn theo tiêu đề).
  static Future<_EscPosBuilder> _textSlip(
    PosThermalPrinterSettings settings, {
    String? title,
    required List<String> lines,
    String? footer,
    String? header,
    required bool tabular,
  }) async {
    final b = await _EscPosBuilder.create(settings);
    if (header != null && header.trim().isNotEmpty) {
      b.center();
      await b.boldLine(header.trim());
    }
    if (title != null && title.trim().isNotEmpty) {
      b.center();
      await b.boldLine(title.trim(), size: 26);
      if (!tabular) b.feed(1);
    }
    if (tabular) b.left();
    for (final line in lines) {
      if (line.trim().isEmpty) {
        b.feed(1);
      } else if (tabular) {
        await _tabularLine(b, line);
      } else {
        await b.line(line);
      }
    }
    if (footer != null && footer.trim().isNotEmpty) {
      if (!tabular) b.feed(1);
      if (tabular) b.center();
      await b.line(footer.trim());
    }
    return b;
  }

  static final _ruleLine = RegExp(r'^[-=_]{6,}$');
  static final _pairLine = RegExp(r'^(.*\S)\s{2,}(\S.*)$');

  /// Dòng hàng bán của phiếu [tabular]: tên / SL / tiền trên MỘT dòng (tên dài mới xuống dòng).
  /// Gộp khoảng trắng thừa trong tên — «Trà sữa sốt    socola» từng bị hiểu là cặp trái / phải.
  static String productRow(String name, String qty, String amount) =>
      '${name.replaceAll(RegExp(r'\s+'), ' ').trim()}\t$qty\t$amount';

  /// Chữ IN HOA không có số («TIỀN MẶT KÉT») — mã hóa đơn «HD181220260007» không tính.
  static bool _isUpper(String t) =>
      t == t.toUpperCase() && t != t.toLowerCase() && !RegExp(r'\d').hasMatch(t);

  static Future<void> _tabularLine(_EscPosBuilder b, String line) async {
    final t = line.trim();
    if (_ruleLine.hasMatch(t)) {
      await b.separator();
      b.left();
      return;
    }
    final cols = line.split('\t');
    if (cols.length == 3) {
      await b.productRow(cols[0], cols[1], cols[2]);
      return;
    }
    final m = _pairLine.firstMatch(line);
    if (m != null) {
      final l = m.group(1)!;
      await b.tablePair(l, m.group(2)!, bold: _isUpper(l));
      return;
    }
    // «>> CA 1 · Lan» là đề mục dù có số / chữ thường.
    if (t.startsWith('>>') || _isUpper(t)) {
      b.center();
      await b.boldLine(t.replaceFirst(RegExp(r'^>+\s*'), ''), size: b._tableFontSize);
      b.left();
      return;
    }
    await b.line(t);
  }

  static Future<bool> _sendBytes(

    PosThermalPrinterSettings settings,

    List<int> bytes,

  ) async {

    switch (settings.connectionType) {

      case PosThermalConnectionType.lan:

        return _sendLan(settings, bytes);

      case PosThermalConnectionType.sunmi:

        return _sendSunmi(settings, bytes);

      case PosThermalConnectionType.bluetooth:

        return _sendBluetooth(settings, bytes);

      case PosThermalConnectionType.imin:
        return PosPrinterTransport.send(
          connectionType: PosThermalConnectionType.imin,
          bytes: bytes,
        );

      case PosThermalConnectionType.usb:
        return PosPrinterTransport.send(
          connectionType: PosThermalConnectionType.usb,
          usbDeviceName: settings.usbDeviceName,
          lanHost: settings.lanHost,
          lanPort: settings.lanPort,
          bytes: bytes,
          sunmiFeedLines: settings.resolvedFeedBeforeCut,
        );
    }
  }



  static Future<bool> _sendLan(
    PosThermalPrinterSettings settings,
    List<int> bytes,
  ) async {
    return PosPrinterTransport.send(
      connectionType: PosThermalConnectionType.lan,
      lanHost: settings.lanHost,
      lanPort: settings.lanPort,
      bytes: bytes,
    );
  }

  static Future<bool> _sendSunmi(
    PosThermalPrinterSettings settings,
    List<int> bytes,
  ) async {
    return PosPrinterTransport.send(
      connectionType: PosThermalConnectionType.sunmi,
      bytes: bytes,
      sunmiFeedLines: settings.resolvedFeedBeforeCut,
    );
  }

  static Future<bool> _sendBluetooth(
    PosThermalPrinterSettings settings,
    List<int> bytes,
  ) async {
    return PosPrinterTransport.send(
      connectionType: PosThermalConnectionType.bluetooth,
      bluetoothAddress: settings.bluetoothAddress,
      bytes: bytes,
    );
  }


  static Future<List<int>> _buildTestReceipt(

    PosThermalPrinterSettings settings,

  ) async {

    final b = await _EscPosBuilder.create(settings);

    b.center();

    await b.boldLine('SBOX POS', size: 26);

    await b.line('Kiểm tra máy in');

    await b.line('Hãng: ${settings.printerBrand.label}');

    await b.line('Chế độ chữ: ${settings.resolvedTextMode.label}');

    await b.line('Khổ giấy: ${settings.paperWidthMm}mm');

    await b.line('Tiếng Việt: Đậu phộng da cá — 35.000 đ');

    await b.line(_date.format(DateTime.now()));

    b.feed(1);

    await b.line('Cảm ơn quý khách!');

    await b.finishAsync();

    return b.bytes;

  }



  static Future<List<int>> _buildEscPosReceipt({

    required PosSaleOrder order,

    required PosThermalPrinterSettings settings,

    String? storeName,

    String? storeAddress,

    String? storePhone,

    bool mergeSameItems = true,

    String? vietQrImageUrl,

    List<PosSaleOrderLine>? linesOverride,

    bool warehouseSlip = false,
    @Deprecated('Use warehouseSlip') bool kitchenSlip = false,
    String? slipTitle,

    double vatAmount = 0,

    double surchargeAmount = 0,

    double deliveryFee = 0,

  }) async {

    final isWarehouseSlip = warehouseSlip || kitchenSlip;
    final b = await _EscPosBuilder.create(settings);

    final saleDate =

        order.saleDate?.toLocal() ?? order.createdAt?.toLocal() ?? DateTime.now();

    final rawLines = linesOverride ?? order.lines;

    final lines = mergeSameItems ? mergePosSaleLines(rawLines) : rawLines;

    final isSubset = linesOverride != null;

    final lineDiscount = lines.fold<double>(0, (s, l) => s + l.discountAmount);

    final linesTotal = lines.fold<double>(0, (s, l) => s + l.lineTotal);

    final receiptTotal = isSubset ? linesTotal : order.total;

    final orderDiscount = isSubset ? 0.0 : order.discount;



    b.center();

    await b.boldLine(

      storeName?.trim().isNotEmpty == true ? storeName!.trim() : 'CỬA HÀNG',

      size: 26,

    );

    if (storeAddress != null && storeAddress.trim().isNotEmpty) {

      await b.line('DC: ${storeAddress.trim()}');

    }

    if (storePhone != null && storePhone.trim().isNotEmpty) {

      await b.line('SDT: ${storePhone.trim()}');

    }

    b.center();

    await b.boldLine(
      isWarehouseSlip
          ? (slipTitle?.trim().isNotEmpty == true
              ? slipTitle!.trim()
              : 'PHIẾU BÁO XUẤT KHO')
          : (slipTitle?.trim().isNotEmpty == true
              ? slipTitle!.trim()
              : (order.printCount > 1
                  ? 'HÓA ĐƠN BÁN HÀNG — IN LẠI'
                  : 'HÓA ĐƠN BÁN HÀNG')),
      size: 24,
    );

    b.left();

    if (!isWarehouseSlip && order.printCount > 1) {
      await b.line('*** BẢN IN LẠI — Lần in thứ ${order.printCount} ***');
    }

    if ((order.returnSlipNo ?? '').trim().isNotEmpty) {
      await b.line('Số phiếu trả: ${order.returnSlipNo!.trim()}');
    }
    await b.line(
      'Số HĐ: ${order.orderNo.isEmpty ? '-' : PosReceiptLayout.formatSaleInvoiceNo(order.orderNo)}',
    );
    final tableLine = formatPosTableOneLine(
      areaName: order.serviceAreaName,
      tableName: order.serviceResourceName ?? order.serviceResourceCode,
    );
    if (tableLine.isNotEmpty) {
      await b.line(tableLine);
    }
    await b.line('Ngày: ${DateFormat('dd/MM/yyyy HH:mm').format(saleDate)}');

    final inAt = order.serviceStartedAt?.toLocal();
    final outAt = order.serviceEndedAt?.toLocal();
    if (inAt != null) {
      await b.line('Giờ vào: ${_date.format(inAt)}');
    }
    final isProvisionalTitle =
        (slipTitle ?? '').toUpperCase().contains('TẠM');
    if (outAt != null && !isWarehouseSlip && !isProvisionalTitle) {
      await b.line('Giờ ra: ${_date.format(outAt)}');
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
          await b.line('Thời lượng: $wallLabel (tính ${_fmtTimedMinutes(bill)})');
        } else {
          await b.line('Thời lượng: $wallLabel');
        }
      } else if (bill != null && bill > 0) {
        await b.line('Thời lượng tính: ${_fmtTimedMinutes(bill)}');
      }
    }

    await b.line(
      'KH: ${order.customerName ?? 'Khach le'}',
    );

    final seller = (order.soldByName ?? order.soldBy)?.trim();
    if (seller != null && seller.isNotEmpty) {
      await b.line('Thu ngân: $seller');
    }

    await b.separator();

    await _printLineTable(b, lines);

    final extraSurcharge = isSubset
        ? 0.0
        : (surchargeAmount > 0 ? surchargeAmount : order.surchargeAmount);
    final extraShip = isSubset
        ? 0.0
        : (deliveryFee > 0 ? deliveryFee : order.deliveryFee);
    final extraVat = isSubset ? 0.0 : vatAmount;
    final payableTotal = receiptTotal + extraVat + extraSurcharge + extraShip;

    await _printReceiptSummary(
      b,
      subTotal: isSubset ? linesTotal : (order.subTotal > 0 ? order.subTotal : linesTotal),
      total: payableTotal,
      orderDiscount: orderDiscount,
      lineDiscount: lineDiscount,
      vatAmount: extraVat,
      surchargeAmount: extraSurcharge,
      deliveryFee: extraShip,
      includePayment: !isWarehouseSlip,
      order: isWarehouseSlip ? null : order,
      breakdown: isSubset || isWarehouseSlip ? null : PosReceiptMoney.of(order),
    );

    if (isWarehouseSlip) {
      if (order.note != null && order.note!.trim().isNotEmpty) {
        await b.line('Ghi chú: ${order.note!.trim()}');
      }
      b.feed(1);
      await b.finishAsync();
      return b.bytes;
    }

    if (order.note != null && order.note!.trim().isNotEmpty) {

      await b.line('Ghi chú: ${order.note!.trim()}');

    }

    if (vietQrImageUrl != null &&
        vietQrImageUrl.isNotEmpty &&
        !settings.isImpact) {

      b.feed(1);

      b.center();

      await b.line('Quét VietQR thanh toán');

      await b.line('${_money.format(PosVietQrHelper.qrAmountForOrder(order))} đ');

    }

    b.feed(1);

    b.center();

    await b.line('Cảm ơn quý khách!');

    await b.finishAsync();

    var result = b.bytes;

    if (vietQrImageUrl != null && vietQrImageUrl.isNotEmpty) {

      final qrRaster = await PosThermalBitmapEncoder.networkPngToEscPos(

        vietQrImageUrl,

        maxWidth: PosThermalBitmapEncoder.paperDots(settings.paperWidthMm) - 48,

      );

      if (qrRaster != null) {

        result = PosThermalBitmapEncoder.insertRasterBeforeCut(result, qrRaster);

      }

    }

    return result;

  }



  static Future<void> _printLineTable(
    _EscPosBuilder b,
    List<PosSaleOrderLine> lines,
  ) async {
    b.left();
    final layout = PosReceiptLayout.fromSettingsChars(b.maxChars);
    String money(double v) => layout.k58
        ? PosReceiptLayout.moneyItemCompact(v)
        : PosReceiptLayout.moneyItem(v);

    /// Món thứ [no] (0 = tiêu đề cột) kèm các dòng phụ — đánh số, kẻ mảnh, giãn dòng như hóa đơn in theo mẫu.
    Future<void> item(int no, String name, String qty, String price, String total, [List<String> subs = const []]) async {
      if (b._useImageBatch) {
        final at = b._imageLines.length;
        final size = layout.k58 ? 18.0 : 24.0;
        b.queueReceiptImageLine(PosReceiptImageLine(
          text: name,
          colQty: qty,
          colPrice: price,
          colTotal: total,
          fontSize: size,
          bold: no == 0,
        ));
        for (final t in subs) {
          b.queueReceiptImageLine(PosReceiptImageLine(text: '  $t', fontSize: size - 3));
        }
        PosThermalBitmapEncoder.applyStandardItemCells(b._imageLines, at,
            index: no, count: lines.length, k58: layout.k58);
        return;
      }
      final cell = PosReceiptItemCell.of(
        index: no,
        count: lines.length,
        first: true,
        last: true,
        gap: PosReceiptItemCell.standardGap(k58: layout.k58),
      );
      if (no > 0) b.itemRule(cell.padTop);
      final rows = layout.saleItemRows(name: name, qty: qty, price: price, total: total, lead: cell.leadText);
      for (final row in rows) {
        no == 0 ? await b.boldLine(row, size: layout.k58 ? 17 : 21) : await b.line(row);
      }
      for (final t in subs) {
        await b.itemSubLine(t, cell);
      }
    }

    await item(0, 'Tên hàng', 'SL', 'Đ.giá', 'T.T');
    for (final (n, line) in lines.indexed) {
      final name = line.productName;
      // Tiền giờ theo giờ: «1h55» thay «1,92».
      final qty = line.timedQtyLabel ?? _qty.format(line.qty);
      final saleUnit = line.qty > 0 ? line.lineTotal / line.qty : line.unitPrice;
      final price = money(
        line.discountAmount > 0 ? saleUnit : line.unitPrice,
      );
      final original = line.discountAmount > 0
          ? money(line.unitPrice)
          : null;
      final total = money(line.lineTotal);
      final note = posToppingNoteFromSaleLine(line, withPrice: true);
      await item(n + 1, name, qty, price, total, [
        if (original != null) '~$original',
        if (line.isTimedLine) '* ${line.timedNote(money)}',
        for (final t in note.split('\n').map((s) => s.trim()))
          if (t.isNotEmpty) posNoteIsSubLine(t) ? t : '* $t',
      ]);
    }
  }

  static Future<void> _printReceiptSummary(
    _EscPosBuilder b, {
    required double total,
    double subTotal = 0,
    double orderDiscount = 0,
    double lineDiscount = 0,
    double vatAmount = 0,
    double surchargeAmount = 0,
    double deliveryFee = 0,
    bool includePayment = true,
    PosSaleOrder? order,
    /// Hóa đơn đủ (không phải phiếu con): in từng khoản giảm trừ để các dòng cộng trừ ra Tổng cộng.
    PosReceiptMoney? breakdown,
  }) async {
    b.left();
    await b.separator();
    if (breakdown != null) {
      await b.pair('Tổng thành tiền:', _money.format(breakdown.goods));
      for (final (label, v) in [
        ('Giảm giá dòng:', breakdown.lineDiscount),
        ('Chiết khấu:', breakdown.orderDiscount),
        ('Voucher:', breakdown.voucher),
        ('Đổi điểm:', breakdown.points),
      ]) {
        if (v >= 0.5) await b.pair(label, _money.format(v));
      }
    } else {
      final hangTotal = subTotal > 0 ? subTotal : total;
      await b.pair('Tổng thành tiền:', _money.format(hangTotal));
      final ck = orderDiscount > 0 ? orderDiscount : lineDiscount;
      if (ck > 0) {
        await b.pair('Chiết khấu:', _money.format(ck));
      }
    }
    if (vatAmount > 0) {
      await b.pair('VAT:', _money.format(vatAmount));
    }
    if (surchargeAmount > 0) {
      await b.pair('${PosSellStoreSettings.billSurchargeName}:', _money.format(surchargeAmount));
    }
    if (deliveryFee > 0) {
      await b.pair('Phí giao hàng:', _money.format(deliveryFee));
    }
    if (breakdown != null && breakdown.returned >= 0.5) {
      await b.pair('Đã trả hàng:', _money.format(breakdown.returned));
    }
    await b.boldPair('Tổng cộng:', _money.format(total));
    if (includePayment && order != null) {
      await b.pair('Thanh toán:', _money.format(order.paidAmount));
      if (order.cashTendered > 0) {
        await b.pair('Khách đưa:', _money.format(order.cashTendered));
      }
      if (order.changeAmount >= 0.5) {
        await b.pair('Tiền thừa:', _money.format(order.changeAmount));
      }
      if (order.hasRecordedDebt) {
        await b.boldPair('Còn nợ:', _money.format(order.balanceDue));
        await b.pair('HTTT:', order.paymentLabel);
      }
    }
  }




}



class _EscPosBuilder {

  _EscPosBuilder._(this._settings)

      : _textMode = _settings.resolvedTextMode,

        _paperDots = PosThermalBitmapEncoder.paperDots(_settings.paperWidthMm);



  final PosThermalPrinterSettings _settings;

  final PosThermalTextMode _textMode;

  final int _paperDots;

  final List<int> _buf = [];

  final List<PosReceiptImageLine> _imageLines = [];

  bool _centered = false;

  bool get _useImageBatch => _textMode == PosThermalTextMode.image;

  PosPrintFrameStyle _frameStyle = PosPrintFrameStyle.none;

  double _frameInsetMm = 2.5;

  double _frameMarginMm = 1.5;

  /// Lề trái/phải nội dung của mẫu (mm) — null = mặc định.
  double? _sidePaddingMm;

  double get _bodyFontSize => _settings.paperWidthMm <= 58 ? 20.0 : 22.0;



  int get maxChars => _settings.isImpact
      ? (_settings.paperWidthMm <= 58 ? 30 : 40)
      : (_settings.paperWidthMm <= 58 ? 32 : 48);

  bool get _isImpact => _settings.isImpact;



  List<int> get bytes => List<int>.from(_buf);



  static Future<_EscPosBuilder> create(PosThermalPrinterSettings settings) async {

    final b = _EscPosBuilder._(settings);

    b._add([0x1B, 0x40]);

    switch (b._textMode) {

      case PosThermalTextMode.tcvn3:

        b._add(PosEscPosTextCodec.initTcvn3());

      case PosThermalTextMode.cp1258:

        b._add(PosEscPosTextCodec.initCp1258(page: b._settings.escPosCodePage));

      case PosThermalTextMode.utf8:

        b._add(PosEscPosTextCodec.initUtf8());

      case PosThermalTextMode.image:

      case PosThermalTextMode.ascii:

      case PosThermalTextMode.auto:

        break;

    }

    if (b._useImageBatch) {

      await PosThermalBitmapEncoder.ensureFont();

    }

    // GS W — đặt độ rộng vùng in (80mm = 576 dots) để máy K80 không in như K58.
    // Máy kim không hiểu GS W (in ra ký tự rác) → bỏ.
    if (b._settings.paperWidthMm > 58 && !b._settings.isImpact) {
      b._add([0x1D, 0x57, 0x40, 0x02]);
    }

    b.left();

    return b;

  }



  void _add(List<int> data) => _buf.addAll(data);

  void appendRaw(List<int> data) => _add(data);

  /// ESC/POS QR (GS ( k) — nội dung UTF-8, module 6, sửa lỗi M.
  void printQr(String data, {bool showText = false}) {
    final text = data.trim();
    if (text.isEmpty) return;
    if (_useImageBatch || _isImpact) {
      _imageLines.add(PosReceiptImageLine(text: text, fontSize: 18, center: true));
      return;
    }
    center();
    final bytes = utf8.encode(text);
    final len = bytes.length + 3;
    _add([0x1D, 0x28, 0x6B, 4, 0, 0x31, 0x41, 0x32, 0x00]); // model 2
    _add([0x1D, 0x28, 0x6B, 3, 0, 0x31, 0x43, 6]); // module 6
    _add([0x1D, 0x28, 0x6B, 3, 0, 0x31, 0x45, 0x31]); // sửa lỗi M
    _add([0x1D, 0x28, 0x6B, len & 0xFF, (len >> 8) & 0xFF, 0x31, 0x50, 0x30, ...bytes]);
    _add([0x1D, 0x28, 0x6B, 3, 0, 0x31, 0x51, 0x30]); // in
    _add([0x0A]);
    if (showText) _add([...text.codeUnits.where((c) => c >= 32 && c <= 126), 0x0A]);
  }

  /// ESC/POS CODE128 (GS k 73).
  void printCode128(String data, {int height = 60, bool showText = true}) {
    final code = data.trim();
    if (code.isEmpty) return;
    if (_useImageBatch) {
      _imageLines.add(PosReceiptImageLine(
        text: code,
        fontSize: 20,
        bold: true,
        center: true,
      ));
      return;
    }
    center();
    if (_isImpact) {
      // Máy kim không in barcode → in mã dạng chữ.
      _add([...code.codeUnits.where((c) => c >= 32 && c <= 126), 0x0A]);
      return;
    }
    final h = height.clamp(1, 255);
    _add([0x1D, 0x68, h]); // GS h n
    _add([0x1D, 0x48, showText ? 0x02 : 0x00]); // GS H n — dưới / không
    _add([0x1D, 0x77, 0x02]); // GS w — độ rộng module
    final bytes = code.codeUnits.where((c) => c >= 32 && c <= 126).toList();
    if (bytes.isEmpty) return;
    // CODE128: m=73, n=length, data
    _add([0x1D, 0x6B, 73, bytes.length, ...bytes]);
    _add([0x0A]);
  }

  void left() {
    _centered = false;
    if (!_useImageBatch) {
      _add([0x1B, 0x61, 0x00]);
    }
  }

  void center() {
    _centered = true;
    if (!_useImageBatch) {
      _add([0x1B, 0x61, 0x01]);
    }
  }

  void right() {
    _centered = false;
    if (!_useImageBatch) {
      _add([0x1B, 0x61, 0x02]);
    }
  }

  void _queueImageLine(
    String text, {
    String? rightText,
    bool bold = false,
    double? fontSize,
    bool isDivider = false,
  }) {
    _imageLines.add(
      PosReceiptImageLine(
        text: isDivider ? '' : tr(text),
        rightText: rightText == null || rightText.trim().isEmpty
            ? null
            : tr(rightText),
        bold: bold,
        center: _centered,
        fontSize: fontSize ?? _bodyFontSize,
        isDivider: isDivider,
      ),
    );
  }

  /// Hàng ảnh từ mẫu V2 (có cột sale) — khớp A6 Sunmi.
  void queueReceiptImageLine(PosReceiptImageLine line) {
    _imageLines.add(line);
  }

  /// Đẩy batch ảnh ra ESC/POS trước QR/barcode (giữ đúng thứ tự in).
  Future<void> flushImageBatch() async {
    if (!_useImageBatch || _imageLines.isEmpty) return;
    await _addImageLines(textFallback: false);
  }

  /// Vẽ các dòng đang chờ thành GS v 0. Phiếu dài (không khung) cắt nhiều ảnh nối liền nhau.
  Future<void> _addImageLines({required bool textFallback}) async {
    final all = List<PosReceiptImageLine>.of(_imageLines);
    _imageLines.clear();
    final parts = _frameStyle == PosPrintFrameStyle.none
        ? PosThermalBitmapEncoder.splitLongReceipt(all)
        : [all];
    for (var i = 0; i < parts.length; i++) {
      final raster = await PosThermalBitmapEncoder.receiptToRaster(
        parts[i],
        paperDots: _paperDots,
        frameStyle: _frameStyle,
        frameInsetMm: _frameInsetMm,
        frameMarginMm: _frameMarginMm,
        sidePaddingMm: _sidePaddingMm,
        // ESC @ giữa phiếu làm một số máy in ngắt quãng — chỉ khởi tạo ở ảnh đầu.
        initPrinter: i == 0,
        // Ảnh giữa phiếu giữ nguyên khoảng cách dòng cuối, không cắt trắng.
        keepPx: i == parts.length - 1 ? 1 : 64,
        columnsFrom: all,
      );
      if (raster != null && PosThermalBitmapEncoder.rasterHasInk(raster)) {
        _add(raster);
      } else if (textFallback) {
        // Không vẽ được ảnh: in không dấu — đọc được trên mọi máy. UTF-8 thô ra toàn «���».
        debugPrint('Raster image failed — fallback chữ không dấu');
        for (final ln in parts[i]) {
          final t = [ln.text, ln.colQty, ln.colPrice, ln.colTotal, ln.rightText]
              .whereType<String>()
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .join('  ');
          if (t.isEmpty) continue;
          _add(PosEscPosTextCodec.encodeUtf8(PosEscPosTextCodec.stripDiacritics(t)));
          _add([0x0A]);
        }
      }
    }
  }

  Future<void> line(String text) async {
    if (text.trim().isEmpty) {
      if (_useImageBatch) {
        _queueImageLine(' ', fontSize: 10);
      } else {
        _add([0x0A]);
      }
      return;
    }

    switch (_textMode) {
      case PosThermalTextMode.image:
        _queueImageLine(text);
      case PosThermalTextMode.tcvn3:
        _add(PosEscPosTextCodec.encodeTcvn3(text));
        _add([0x0A]);
      case PosThermalTextMode.cp1258:
        _add(PosEscPosTextCodec.encodeCp1258(text));
        _add([0x0A]);
      case PosThermalTextMode.utf8:
        _add(PosEscPosTextCodec.encodeUtf8(text));
        _add([0x0A]);
      case PosThermalTextMode.ascii:
      case PosThermalTextMode.auto:
        _add(PosEscPosTextCodec.encodeUtf8(
          PosEscPosTextCodec.stripDiacritics(text),
        ));
        _add([0x0A]);
    }
  }

  Future<void> boldLine(String text, {double size = 24}) async {
    if (_useImageBatch) {
      _queueImageLine(text, bold: true, fontSize: size);
      return;
    }

    _add([0x1B, 0x45, 0x01]);
    await line(text);
    _add([0x1B, 0x45, 0x00]);
  }

  Future<void> pair(String left, String right) async {
    String l;
    String r;
    if (_textMode == PosThermalTextMode.tcvn3 ||
        _textMode == PosThermalTextMode.cp1258 ||
        _textMode == PosThermalTextMode.utf8 ||
        _useImageBatch) {
      l = left.trim();
      r = right.trim();
    } else {
      l = PosEscPosTextCodec.stripDiacritics(left);
      r = PosEscPosTextCodec.stripDiacritics(right);
    }

    if (_useImageBatch) {
      _queueImageLine(
        l,
        rightText: r,
        fontSize: _settings.paperWidthMm <= 58 ? 22 : 26,
      );
      return;
    }

    final space = maxChars - l.length - r.length;
    if (space >= 1) {
      await line('$l${' ' * space}$r');
    } else {
      final keep = (maxChars - r.length - 1).clamp(1, maxChars);
      final clipped = l.length > keep ? l.substring(0, keep) : l;
      await line('$clipped $r');
    }
  }

  /// Cỡ chữ dòng nhãn / số của phiếu bảng — nhỏ hơn hóa đơn để phiếu gọn.
  double get _tableFontSize => _settings.paperWidthMm <= 58 ? 20 : 24;

  Future<void> tablePair(String left, String right, {bool bold = false}) async {
    if (!_useImageBatch) {
      await (bold ? boldPair(left, right) : pair(left, right));
      return;
    }
    _queueImageLine(
      left.trim(),
      rightText: right.trim(),
      bold: bold,
      fontSize: _tableFontSize,
    );
  }

  /// Tên hàng / SL / tiền trên một dòng, tên dài xuống dòng trong cột của nó.
  Future<void> productRow(String name, String qty, String amount) async {
    if (_useImageBatch) {
      _imageLines.add(PosReceiptImageLine(
        text: name,
        colQty: qty,
        colTotal: amount,
        bold: qty == 'SL', // dòng tiêu đề bảng
        fontSize: _settings.paperWidthMm <= 58 ? 19 : 23,
      ));
      return;
    }
    final right = '${qty.padLeft(maxChars <= 32 ? 5 : 7)} ${amount.padLeft(maxChars <= 32 ? 10 : 12)}';
    final nameW = (maxChars - right.length).clamp(8, maxChars);
    final rows = PosThermalBitmapEncoder.wrapText(name, nameW);
    for (var i = 0; i < rows.length; i++) {
      await line(i == 0 ? '${rows[i].padRight(nameW)}$right' : ' ${rows[i]}');
    }
  }

  Future<void> boldPair(String left, String right) async {
    if (_useImageBatch) {
      _queueImageLine(
        left.trim(),
        rightText: right.trim(),
        bold: true,
        fontSize: _settings.paperWidthMm <= 58 ? 24 : 28,
      );
      return;
    }

    _add([0x1B, 0x45, 0x01]);
    await pair(left, right);
    _add([0x1B, 0x45, 0x00]);
  }

  Future<void> separator() async {
    if (_useImageBatch) {
      _queueImageLine('', isDivider: true);
      return;
    }
    left();
    if (_isImpact) {
      _add([...List.filled(maxChars, 0x2D), 0x0A]);
      return;
    }
    appendRaw(PosThermalBitmapEncoder.horizontalRuleEscPos(
      paperDots: _paperDots,
    ));
  }

  /// Khoảng trống nhỏ hơn một dòng chữ (ESC J), chỉ dùng ở chế độ chữ.
  void feedDots(double dots) {
    final n = dots.round().clamp(0, 255);
    if (n > 0 && !_useImageBatch) _add([0x1B, 0x4A, n]);
  }

  /// Kẻ mảnh giữa hai món ở chế độ chữ, cách chữ mỗi bên [pad] điểm.
  void itemRule(double pad) {
    left();
    if (_isImpact) {
      _add([...List.filled(maxChars, 0x2D), 0x0A]);
      return;
    }
    feedDots(pad);
    _add(PosThermalBitmapEncoder.dashedRuleEscPos(paperDots: _paperDots));
    feedDots(pad);
  }

  /// Dòng phụ của món (giảm giá, topping, ghi chú) ở chế độ chữ: thụt dưới tên món.
  Future<void> itemSubLine(String text, PosReceiptItemCell cell) async {
    left();
    final hang = ' ' * (cell.noChars + 2);
    for (final row in PosReceiptLayout.wrap(text.trim(), maxChars - hang.length)) {
      await line('$hang$row');
    }
  }

  void feed(int lines) {
    if (_useImageBatch) {
      for (var i = 0; i < lines; i++) {
        _queueImageLine(' ', fontSize: 10);
      }
      return;
    }
    for (var i = 0; i < lines; i++) {
      _add([0x0A]);
    }
  }

  Future<void> finishAsync() async {
    if (_useImageBatch && _imageLines.isNotEmpty) {
      await _addImageLines(textFallback: true);
    }

    final n = _settings.resolvedFeedBeforeCut.clamp(0, 28);
    if (!_useImageBatch && !_settings.compactCutFeed && n > 0) {
      feed(2);
    }
    if (n > 0) {
      _add([0x1B, 0x64, n]);
    }
    // Máy không dao cắt (V2s): GS V bị firmware hiểu thành đẩy giấy rất dài.
    if (_settings.printerBrand != PosThermalPrinterBrand.sunmi) {
      _add([0x1D, 0x56, _settings.partialCut ? 0x01 : 0x00]);
    }
    // Bip / mở két sau cắt — stripTrailingCut (Sunmi) giữ lại các lệnh này.
    PosPrinterPeripheral.appendEscPosTrailing(
      _buf,
      _settings,
      openDrawer: _settings.openCashDrawer,
    );
  }
}

