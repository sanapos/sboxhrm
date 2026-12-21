import '../models/pos_store_printer.dart';
import 'pos_label_printer_settings.dart';
import 'pos_thermal_printer_settings.dart';

/// Chuyển cấu hình máy in cloud → thiết lập thermal local để in.
PosThermalPrinterSettings toThermalSettings(PosStorePrinter printer) {
  PosThermalConnectionType conn;
  switch (printer.connectionType) {
    case 'Lan':
      conn = PosThermalConnectionType.lan;
      break;
    case 'Usb':
      conn = PosThermalConnectionType.usb;
      break;
    case 'Sunmi':
      conn = PosThermalConnectionType.sunmi;
      break;
    case 'Imin':
      conn = PosThermalConnectionType.imin;
      break;
    default:
      conn = PosThermalConnectionType.bluetooth;
  }

  // Sunmi: luôn brand + UTF-8 — tránh auto→image (chữ rác / giấy trắng dài qua printEscPos).
  final isSunmi = conn == PosThermalConnectionType.sunmi;
  // SboxPrintAgent (Windows) từng lưu brand=Windows + textMode=Utf8 → XP/Zywell lỗi font VN.
  // Coi như Xprinter + auto (→ in ảnh) để hóa đơn có dấu đúng.
  final rawBrand = (printer.printerBrand ?? '').trim().toLowerCase();
  final fromWindowsAgent = rawBrand == 'windows' || rawBrand == 'auto';
  final brand = isSunmi
      ? PosThermalPrinterBrand.sunmi
      : PosThermalPrinterBrand.fromKey(
          fromWindowsAgent ? 'xprinter' : rawBrand,
        );
  var textMode = isSunmi
      ? PosThermalTextMode.utf8
      : PosThermalTextMode.fromKey(printer.textMode?.toLowerCase());
  if (!isSunmi &&
      fromWindowsAgent &&
      textMode == PosThermalTextMode.utf8) {
    textMode = PosThermalTextMode.auto;
  }

  return PosThermalPrinterSettings(
    enabled: true,
    connectionType: conn,
    printerBrand: brand,
    textMode: textMode,
    paperSize: printer.paperSize,
    bluetoothAddress: printer.bluetoothAddress,
    bluetoothName: printer.bluetoothName,
    lanHost: printer.lanHost,
    lanPort: printer.lanPort,
    usbDeviceName: printer.usbDeviceName,
    feedBeforeCut: printer.feedBeforeCut,
    partialCut: printer.partialCut,
    cutPerItem: printer.cutPerItem,
    openCashDrawer: printer.openCashDrawer,
    openDrawerCashOnly: printer.openDrawerCashOnly,
    beepOnPrint: printer.beepOnPrint,
    cashDrawerPin: printer.cashDrawerPin,
  );
}

/// Chuyển máy in tem cloud → thiết lập in tem local.
PosLabelPrinterSettings toLabelSettings(PosStorePrinter printer) {
  PosThermalConnectionType conn;
  switch (printer.connectionType) {
    case 'Lan':
      conn = PosThermalConnectionType.lan;
      break;
    case 'Usb':
      conn = PosThermalConnectionType.usb;
      break;
    case 'Sunmi':
      conn = PosThermalConnectionType.sunmi;
      break;
    case 'Imin':
      conn = PosThermalConnectionType.imin;
      break;
    default:
      conn = PosThermalConnectionType.bluetooth;
  }

  return PosLabelPrinterSettings(
    enabled: true,
    connectionType: conn,
    protocol: PosLabelPrinterProtocol.fromKey(printer.textMode?.toLowerCase()),
    templateId: printer.paperSize,
    dpi: 203,
    gapMm: printer.feedBeforeCut.clamp(1, 10).toDouble(),
    bluetoothAddress: printer.bluetoothAddress,
    bluetoothName: printer.bluetoothName,
    lanHost: printer.lanHost,
    lanPort: printer.lanPort,
    usbDeviceName: printer.usbDeviceName,
  );
}

Map<String, dynamic> thermalToPrinterSaveJson(
  PosThermalPrinterSettings s, {
  required String name,
  bool isDefault = false,
  int sortOrder = 0,
}) {
  String conn;
  switch (s.connectionType) {
    case PosThermalConnectionType.lan:
      conn = 'Lan';
      break;
    case PosThermalConnectionType.usb:
      conn = 'Usb';
      break;
    case PosThermalConnectionType.sunmi:
      conn = 'Sunmi';
      break;
    case PosThermalConnectionType.imin:
      conn = 'Imin';
      break;
    default:
      conn = 'Bluetooth';
  }

  return {
    'name': name,
    'connectionType': conn,
    'printerBrand': s.printerBrand.key,
    'paperSize': s.paperSize,
    'textMode': s.textMode.key,
    'bluetoothAddress': s.bluetoothAddress,
    'bluetoothName': s.bluetoothName,
    'lanHost': s.lanHost,
    'lanPort': s.lanPort,
    'usbDeviceName': s.usbDeviceName,
    'feedBeforeCut': s.feedBeforeCut,
    'partialCut': s.partialCut,
    'cutPerItem': s.cutPerItem,
    'openCashDrawer': s.openCashDrawer,
    'openDrawerCashOnly': s.openDrawerCashOnly,
    'beepOnPrint': s.beepOnPrint,
    'cashDrawerPin': s.cashDrawerPin,
    'isDefault': isDefault,
    'sortOrder': sortOrder,
    'isActive': true,
  };
}

/// Tìm máy in theo [id] trong [printers]; không có thì tìm máy mang [id] trong `aliasPrinterIds`.
/// Danh sách máy in khi bán chỉ gồm máy dùng chung + máy của chi nhánh đang thao tác: món gán máy
/// «Bếp A» của chi nhánh khác phải in ra máy cùng mã ở chi nhánh này thay vì rơi về máy bếp mặc định.
/// Không thấy cả hai → null (nơi gọi giữ hành vi cũ).
PosStorePrinter? findPrinterByIdOrAlias(
  Iterable<PosStorePrinter> printers,
  String? id,
) {
  final want = (id ?? '').trim().toLowerCase();
  if (want.isEmpty) return null;
  PosStorePrinter? alias;
  for (final p in printers) {
    if (p.id.toLowerCase() == want) return p;
    if (p.aliasPrinterIds.any((a) => a.trim().toLowerCase() == want)) {
      // Cùng mã ở cả máy dùng chung lẫn máy riêng chi nhánh → ưu tiên máy riêng chi nhánh.
      if (alias == null || (alias.branchId == null && p.branchId != null)) {
        alias = p;
      }
    }
  }
  return alias;
}

/// Id máy in thật cho món: id gốc nếu có trong danh sách, id máy alias nếu id là máy chi nhánh khác,
/// không thì giữ nguyên [id].
String? resolvePrinterAliasId(Iterable<PosStorePrinter> printers, String? id) {
  final raw = id?.trim() ?? '';
  if (raw.isEmpty) return id;
  return findPrinterByIdOrAlias(printers, raw)?.id ?? raw;
}
