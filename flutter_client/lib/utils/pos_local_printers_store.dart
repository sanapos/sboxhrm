import 'app_error_utils.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/pos_store_printer.dart';
import '../services/api_service.dart';
import 'pos_device_identity.dart';
import 'pos_device_product_printers.dart';
import 'pos_print_agent_settings.dart';
import '../services/pos_print_agent_service.dart';
import 'pos_print_orchestrator.dart';
import 'pos_label_printer_settings.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_printer_auto_detect.dart';

/// Loại máy in nội bộ trên thiết bị.
enum PosLocalPrinterKind {
  receipt('receipt'),
  label('label');

  const PosLocalPrinterKind(this.key);
  final String key;

  static PosLocalPrinterKind fromKey(String? key) =>
      key == 'label' ? PosLocalPrinterKind.label : PosLocalPrinterKind.receipt;

  String get labelVi =>
      this == PosLocalPrinterKind.label ? 'Máy in tem' : 'Máy in nhiệt';
}

/// Vai trò chứng từ của máy in nội bộ (khớp PosPrintDocumentType API).
class PosLocalPrinterRoles {
  static const saleInvoice = 'SaleInvoice';
  static const kitchenSlip = 'KitchenSlip';
  static const kitchenVoid = 'KitchenVoid';
  static const kitchenLabel = 'KitchenLabel';
  static const stockIssue = 'StockIssue';
  static const endOfDay = 'EndOfDayReport';
  static const barcodeLabel = 'BarcodeLabel';
  /// Tem vận đơn (máy tem khổ lớn 100×150 / 80×80).
  static const shippingLabel = 'ShippingLabel';

  static const all = <String>[
    saleInvoice,
    kitchenSlip,
    kitchenVoid,
    kitchenLabel,
    stockIssue,
    endOfDay,
    barcodeLabel,
    shippingLabel,
  ];

  static const receiptRoles = <String>[
    saleInvoice,
    kitchenSlip,
    kitchenVoid,
    stockIssue,
    endOfDay,
  ];

  static const labelRoles = <String>[
    kitchenLabel,
    barcodeLabel,
    shippingLabel,
  ];

  static String label(String role) => switch (role) {
        saleInvoice => 'Hóa đơn',
        kitchenSlip => 'Báo bếp',
        kitchenVoid => 'Hủy bếp',
        kitchenLabel => 'Tem bếp',
        stockIssue => 'Báo kho / xuất kho',
        endOfDay => 'Tổng kết cuối ngày',
        barcodeLabel => 'Tem mã vạch',
        shippingLabel => 'Tem vận đơn',
        _ => role,
      };

  /// «In hộ máy khác»: máy nội bộ nhận in cho các máy POS khác (Hóa đơn / Báo bếp / Tem).
  static const shareInvoice = saleInvoice;
  static const shareKitchen = kitchenSlip;
  static const shareLabel = kitchenLabel;

  static List<String> shareOptionsFor(PosLocalPrinterKind kind) =>
      kind == PosLocalPrinterKind.label
          ? const [shareLabel]
          : const [shareInvoice, shareKitchen];

  static String shareLabelOf(String role) => switch (role) {
        shareInvoice => 'Dùng máy in hóa đơn này cho các máy khác',
        shareKitchen => 'Dùng làm máy in chế biến cho máy khác',
        shareLabel => 'In tem cho máy khác',
        _ => role,
      };

  /// Vai trò nội bộ đi kèm khi bật in hộ (máy này cũng in đúng loại đó).
  static Set<String> localRolesForShare(String role) => switch (role) {
        shareInvoice => const {saleInvoice},
        shareKitchen => const {kitchenSlip, kitchenVoid},
        shareLabel => const {kitchenLabel},
        _ => const <String>{},
      };

  static List<String> forKind(PosLocalPrinterKind kind) =>
      kind == PosLocalPrinterKind.label ? labelRoles : receiptRoles;

  /// Vai trò cần gán sản phẩm (bếp / hủy bếp / kho / tem ly / tem mã vạch).
  static bool needsProductAssignment(Set<String> roles) =>
      roles.contains(kitchenSlip) ||
      roles.contains(kitchenVoid) ||
      roles.contains(stockIssue) ||
      roles.contains(kitchenLabel) ||
      roles.contains(barcodeLabel);
}

/// Một máy in nội bộ trên thiết bị POS (BT/LAN/USB/Sunmi) — nhiệt hoặc tem.
class PosLocalPrinterProfile {
  const PosLocalPrinterProfile({
    required this.id,
    required this.name,
    this.storePrinterId,
    this.enabled = true,
    this.kind = PosLocalPrinterKind.receipt,
    this.roles = const {PosLocalPrinterRoles.saleInvoice},
    this.connectionType = PosThermalConnectionType.bluetooth,
    this.printerBrand = PosThermalPrinterBrand.zywell,
    this.textMode = PosThermalTextMode.auto,
    this.paperSize = 'K80',
    this.bluetoothAddress,
    this.bluetoothName,
    this.lanHost,
    this.lanPort = 9100,
    this.usbDeviceName,
    this.escPosCodePage = 27,
    this.feedBeforeCut = 5,
    this.partialCut = true,
    this.cutPerItem = false,
    this.openCashDrawer = false,
    this.openDrawerCashOnly = true,
    this.beepOnPrint = false,
    this.cashDrawerPin = 0,
    this.labelProtocol = PosLabelPrinterProtocol.tspl,
    this.labelTemplateId = 'roll_1_50x30',
    this.labelDpi = 203,
    this.labelGapMm = 2.0,
    this.labelDensity = 0,
    this.labelShiftRightMm = 3.0,
    this.labelMarginRightMm = 2.0,
    this.labelMarginTopMm = 2.0,
    this.labelMarginBottomMm = 2.0,
    this.labelFontScale = 1.2,
    this.labelShowHeader = true,
    this.labelShowTable = true,
    this.labelShowOrderNo = true,
    this.labelShowToppings = true,
    this.labelShowNote = true,
    this.labelShowQty = true,
    this.shareRoles = const {},
  });

  final String id;
  /// Id máy trên server (PosStorePrinter) sau khi sync — dùng gán món.
  final String? storePrinterId;
  final String name;
  final bool enabled;
  final PosLocalPrinterKind kind;
  final Set<String> roles;
  final PosThermalConnectionType connectionType;
  final PosThermalPrinterBrand printerBrand;
  final PosThermalTextMode textMode;
  final String paperSize;
  final String? bluetoothAddress;
  final String? bluetoothName;
  final String? lanHost;
  final int lanPort;
  final String? usbDeviceName;
  final int escPosCodePage;
  final int feedBeforeCut;
  final bool partialCut;
  final bool cutPerItem;
  final bool openCashDrawer;
  final bool openDrawerCashOnly;
  final bool beepOnPrint;
  /// Chân xung mở két ESC p: 0 = chân 2 (phổ biến), 1 = chân 5.
  final int cashDrawerPin;
  final PosLabelPrinterProtocol labelProtocol;
  final String labelTemplateId;
  final int labelDpi;
  final double labelGapMm;

  /// Độ đậm máy tem 1–15 (0 = theo máy).
  final int labelDensity;
  /// Lề trái (mm) — giữ tên cũ để tương thích JSON.
  final double labelShiftRightMm;
  final double labelMarginRightMm;
  final double labelMarginTopMm;
  final double labelMarginBottomMm;
  final double labelFontScale;
  final bool labelShowHeader;
  final bool labelShowTable;
  final bool labelShowOrderNo;
  final bool labelShowToppings;
  final bool labelShowNote;
  final bool labelShowQty;

  /// «In hộ máy khác» đang bật (SaleInvoice / KitchenSlip / KitchenLabel) — máy chủ giữ bản
  /// cloud liên kết (SharedFromPrinterId), Agent của máy này nhận in thay các máy khác.
  final Set<String> shareRoles;

  bool get isShared => shareRoles.isNotEmpty;

  double get labelMarginLeftMm => labelShiftRightMm;

  bool get isLabel => kind == PosLocalPrinterKind.label;

  bool hasRole(String role) => roles.contains(role);

  PosThermalPrinterSettings toThermalSettings() => PosThermalPrinterSettings(
        enabled: enabled,
        connectionType: connectionType,
        printerBrand: printerBrand,
        textMode: textMode,
        paperSize: paperSize,
        bluetoothAddress: bluetoothAddress,
        bluetoothName: bluetoothName,
        lanHost: lanHost,
        lanPort: lanPort,
        usbDeviceName: usbDeviceName,
        escPosCodePage: escPosCodePage,
        feedBeforeCut: feedBeforeCut,
        partialCut: partialCut,
        cutPerItem: cutPerItem,
        openCashDrawer: openCashDrawer,
        openDrawerCashOnly: openDrawerCashOnly,
        beepOnPrint: beepOnPrint,
        cashDrawerPin: cashDrawerPin,
      );

  PosLabelPrinterSettings toLabelSettings() => PosLabelPrinterSettings(
        enabled: enabled,
        connectionType: connectionType,
        protocol: labelProtocol,
        templateId: labelTemplateId,
        dpi: labelDpi,
        gapMm: labelGapMm,
        density: labelDensity,
        marginLeftMm: labelShiftRightMm,
        marginRightMm: labelMarginRightMm,
        marginTopMm: labelMarginTopMm,
        marginBottomMm: labelMarginBottomMm,
        fontScale: labelFontScale,
        showHeader: labelShowHeader,
        showTable: labelShowTable,
        showOrderNo: labelShowOrderNo,
        showToppings: labelShowToppings,
        showNote: labelShowNote,
        showQty: labelShowQty,
        bluetoothAddress: bluetoothAddress,
        bluetoothName: bluetoothName,
        lanHost: lanHost,
        lanPort: lanPort,
        usbDeviceName: usbDeviceName,
      );

  PosLocalPrinterProfile copyWith({
    String? id,
    String? storePrinterId,
    String? name,
    bool? enabled,
    PosLocalPrinterKind? kind,
    Set<String>? roles,
    PosThermalConnectionType? connectionType,
    PosThermalPrinterBrand? printerBrand,
    PosThermalTextMode? textMode,
    String? paperSize,
    String? bluetoothAddress,
    String? bluetoothName,
    String? lanHost,
    int? lanPort,
    String? usbDeviceName,
    int? escPosCodePage,
    int? feedBeforeCut,
    bool? partialCut,
    bool? cutPerItem,
    bool? openCashDrawer,
    bool? openDrawerCashOnly,
    bool? beepOnPrint,
    int? cashDrawerPin,
    PosLabelPrinterProtocol? labelProtocol,
    String? labelTemplateId,
    int? labelDpi,
    double? labelGapMm,
    int? labelDensity,
    double? labelShiftRightMm,
    double? labelMarginRightMm,
    double? labelMarginTopMm,
    double? labelMarginBottomMm,
    double? labelFontScale,
    bool? labelShowHeader,
    bool? labelShowTable,
    bool? labelShowOrderNo,
    bool? labelShowToppings,
    bool? labelShowNote,
    bool? labelShowQty,
    Set<String>? shareRoles,
    bool clearStorePrinterId = false,
  }) =>
      PosLocalPrinterProfile(
        id: id ?? this.id,
        storePrinterId:
            clearStorePrinterId ? null : (storePrinterId ?? this.storePrinterId),
        name: name ?? this.name,
        enabled: enabled ?? this.enabled,
        kind: kind ?? this.kind,
        roles: roles ?? this.roles,
        connectionType: connectionType ?? this.connectionType,
        printerBrand: printerBrand ?? this.printerBrand,
        textMode: textMode ?? this.textMode,
        paperSize: paperSize ?? this.paperSize,
        bluetoothAddress: bluetoothAddress ?? this.bluetoothAddress,
        bluetoothName: bluetoothName ?? this.bluetoothName,
        lanHost: lanHost ?? this.lanHost,
        lanPort: lanPort ?? this.lanPort,
        usbDeviceName: usbDeviceName ?? this.usbDeviceName,
        escPosCodePage: escPosCodePage ?? this.escPosCodePage,
        feedBeforeCut: feedBeforeCut ?? this.feedBeforeCut,
        partialCut: partialCut ?? this.partialCut,
        cutPerItem: cutPerItem ?? this.cutPerItem,
        openCashDrawer: openCashDrawer ?? this.openCashDrawer,
        openDrawerCashOnly: openDrawerCashOnly ?? this.openDrawerCashOnly,
        beepOnPrint: beepOnPrint ?? this.beepOnPrint,
        cashDrawerPin: cashDrawerPin ?? this.cashDrawerPin,
        labelProtocol: labelProtocol ?? this.labelProtocol,
        labelTemplateId: labelTemplateId ?? this.labelTemplateId,
        labelDpi: labelDpi ?? this.labelDpi,
        labelGapMm: labelGapMm ?? this.labelGapMm,
        labelDensity: labelDensity ?? this.labelDensity,
        labelShiftRightMm: labelShiftRightMm ?? this.labelShiftRightMm,
        labelMarginRightMm: labelMarginRightMm ?? this.labelMarginRightMm,
        labelMarginTopMm: labelMarginTopMm ?? this.labelMarginTopMm,
        labelMarginBottomMm: labelMarginBottomMm ?? this.labelMarginBottomMm,
        labelFontScale: labelFontScale ?? this.labelFontScale,
        labelShowHeader: labelShowHeader ?? this.labelShowHeader,
        labelShowTable: labelShowTable ?? this.labelShowTable,
        labelShowOrderNo: labelShowOrderNo ?? this.labelShowOrderNo,
        labelShowToppings: labelShowToppings ?? this.labelShowToppings,
        labelShowNote: labelShowNote ?? this.labelShowNote,
        labelShowQty: labelShowQty ?? this.labelShowQty,
        shareRoles: shareRoles ?? this.shareRoles,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'storePrinterId': storePrinterId,
        'name': name,
        'enabled': enabled,
        'kind': kind.key,
        'roles': roles.toList(),
        'connectionType': connectionType.key,
        'printerBrand': printerBrand.key,
        'textMode': textMode.key,
        'paperSize': paperSize,
        'bluetoothAddress': bluetoothAddress,
        'bluetoothName': bluetoothName,
        'lanHost': lanHost,
        'lanPort': lanPort,
        'usbDeviceName': usbDeviceName,
        'escPosCodePage': escPosCodePage,
        'feedBeforeCut': feedBeforeCut,
        'partialCut': partialCut,
        'cutPerItem': cutPerItem,
        'openCashDrawer': openCashDrawer,
        'openDrawerCashOnly': openDrawerCashOnly,
        'beepOnPrint': beepOnPrint,
        'cashDrawerPin': cashDrawerPin,
        'labelProtocol': labelProtocol.key,
        'labelTemplateId': labelTemplateId,
        'labelDpi': labelDpi,
        'labelGapMm': labelGapMm,
        if (labelDensity > 0) 'labelDensity': labelDensity,
        'labelShiftRightMm': labelShiftRightMm,
        'labelMarginRightMm': labelMarginRightMm,
        'labelMarginTopMm': labelMarginTopMm,
        'labelMarginBottomMm': labelMarginBottomMm,
        'labelFontScale': labelFontScale,
        'labelShowHeader': labelShowHeader,
        'labelShowTable': labelShowTable,
        'labelShowOrderNo': labelShowOrderNo,
        'labelShowToppings': labelShowToppings,
        'labelShowNote': labelShowNote,
        'labelShowQty': labelShowQty,
        if (shareRoles.isNotEmpty) 'shareRoles': shareRoles.toList(),
      };

  factory PosLocalPrinterProfile.fromJson(Map<String, dynamic> json) {
    final rolesRaw = json['roles'];
    final roles = <String>{};
    if (rolesRaw is List) {
      for (final r in rolesRaw) {
        final s = r?.toString() ?? '';
        if (s.isNotEmpty) roles.add(s);
      }
    }
    final kindRaw = json['kind']?.toString();
    final kind = kindRaw != null && kindRaw.isNotEmpty
        ? PosLocalPrinterKind.fromKey(kindRaw)
        : (roles.isNotEmpty &&
                roles.every(PosLocalPrinterRoles.labelRoles.contains)
            ? PosLocalPrinterKind.label
            : PosLocalPrinterKind.receipt);
    if (roles.isEmpty) {
      roles.addAll(
        kind == PosLocalPrinterKind.label
            ? {PosLocalPrinterRoles.barcodeLabel}
            : {PosLocalPrinterRoles.saleInvoice},
      );
    }
    return PosLocalPrinterProfile(
      id: json['id']?.toString() ?? _newId(),
      storePrinterId: json['storePrinterId']?.toString(),
      name: json['name']?.toString() ??
          (kind == PosLocalPrinterKind.label
              ? 'Máy in tem nội bộ'
              : 'Máy in nhiệt nội bộ'),
      enabled: json['enabled'] != false,
      kind: kind,
      roles: roles,
      connectionType:
          PosThermalConnectionType.fromKey(json['connectionType']?.toString()),
      printerBrand:
          PosThermalPrinterBrand.fromKey(json['printerBrand']?.toString()),
      textMode: PosThermalTextMode.fromKey(json['textMode']?.toString()),
      paperSize: json['paperSize']?.toString() ?? 'K80',
      bluetoothAddress: json['bluetoothAddress']?.toString(),
      bluetoothName: json['bluetoothName']?.toString(),
      lanHost: json['lanHost']?.toString(),
      lanPort: (json['lanPort'] as num?)?.toInt() ?? 9100,
      usbDeviceName: json['usbDeviceName']?.toString(),
      escPosCodePage: (json['escPosCodePage'] as num?)?.toInt() ?? 27,
      feedBeforeCut: (json['feedBeforeCut'] as num?)?.toInt() ?? 5,
      partialCut: json['partialCut'] != false,
      cutPerItem: json['cutPerItem'] == true,
      openCashDrawer: json['openCashDrawer'] == true,
      openDrawerCashOnly: json['openDrawerCashOnly'] != false,
      beepOnPrint: json['beepOnPrint'] == true,
      cashDrawerPin: (json['cashDrawerPin'] as num?)?.toInt() == 1 ? 1 : 0,
      labelProtocol:
          PosLabelPrinterProtocol.fromKey(json['labelProtocol']?.toString()),
      labelTemplateId: json['labelTemplateId']?.toString() ??
          (kind == PosLocalPrinterKind.label
              ? (json['paperSize']?.toString() ?? 'roll_1_50x30')
              : 'roll_1_50x30'),
      labelDpi: (json['labelDpi'] as num?)?.toInt() ?? 203,
      labelDensity: ((json['labelDensity'] as num?)?.toInt() ?? 0).clamp(0, 15),
      labelGapMm: (json['labelGapMm'] as num?)?.toDouble() ??
          (kind == PosLocalPrinterKind.label
              ? ((json['feedBeforeCut'] as num?)?.toDouble() ?? 2.0)
              : 2.0),
      labelShiftRightMm: (json['labelMarginLeftMm'] as num?)?.toDouble() ??
          (json['labelShiftRightMm'] as num?)?.toDouble() ??
          3.0,
      labelMarginRightMm:
          (json['labelMarginRightMm'] as num?)?.toDouble() ?? 2.0,
      labelMarginTopMm: (json['labelMarginTopMm'] as num?)?.toDouble() ?? 2.0,
      labelMarginBottomMm:
          (json['labelMarginBottomMm'] as num?)?.toDouble() ?? 2.0,
      labelFontScale: (json['labelFontScale'] as num?)?.toDouble() ?? 1.2,
      labelShowHeader: json['labelShowHeader'] != false,
      labelShowTable: json['labelShowTable'] != false,
      labelShowOrderNo: json['labelShowOrderNo'] != false,
      labelShowToppings: json['labelShowToppings'] != false,
      labelShowNote: json['labelShowNote'] != false,
      labelShowQty: json['labelShowQty'] != false,
      shareRoles: {
        if (json['shareRoles'] is List)
          for (final r in json['shareRoles'] as List)
            if (PosLocalPrinterRoles.shareOptionsFor(kind)
                .contains(r?.toString()))
              r.toString(),
      },
    );
  }

  factory PosLocalPrinterProfile.fromLegacy(PosThermalPrinterSettings s) =>
      PosLocalPrinterProfile(
        id: _newId(),
        name: 'Máy in nhiệt nội bộ',
        enabled: s.enabled,
        kind: PosLocalPrinterKind.receipt,
        // Chỉ hóa đơn / cuối ngày — không tự gắn bếp/kho (tránh báo bếp in nhầm).
        roles: {
          PosLocalPrinterRoles.saleInvoice,
          PosLocalPrinterRoles.endOfDay,
        },
        connectionType: s.connectionType,
        printerBrand: s.printerBrand,
        textMode: s.textMode,
        paperSize: s.paperSize,
        bluetoothAddress: s.bluetoothAddress,
        bluetoothName: s.bluetoothName,
        lanHost: s.lanHost,
        lanPort: s.lanPort,
        usbDeviceName: s.usbDeviceName,
        escPosCodePage: s.escPosCodePage,
        feedBeforeCut: s.feedBeforeCut <= 0 ? 5 : s.feedBeforeCut,
        partialCut: s.partialCut,
        cutPerItem: s.cutPerItem,
        openCashDrawer: s.openCashDrawer,
        openDrawerCashOnly: s.openDrawerCashOnly,
        beepOnPrint: s.beepOnPrint,
        cashDrawerPin: s.cashDrawerPin,
      );

  factory PosLocalPrinterProfile.fromLabelLegacy(PosLabelPrinterSettings s) =>
      PosLocalPrinterProfile(
        id: _newId(),
        name: 'Máy in tem nội bộ',
        enabled: s.enabled,
        kind: PosLocalPrinterKind.label,
        roles: {
          PosLocalPrinterRoles.barcodeLabel,
          PosLocalPrinterRoles.kitchenLabel,
        },
        connectionType: s.connectionType,
        bluetoothAddress: s.bluetoothAddress,
        bluetoothName: s.bluetoothName,
        lanHost: s.lanHost,
        lanPort: s.lanPort,
        usbDeviceName: s.usbDeviceName,
        labelProtocol: s.protocol,
        labelTemplateId: s.templateId,
        labelDpi: s.dpi,
        labelGapMm: s.gapMm,
        labelDensity: s.density,
        labelShiftRightMm: s.marginLeftMm,
        labelMarginRightMm: s.marginRightMm,
        labelMarginTopMm: s.marginTopMm,
        labelMarginBottomMm: s.marginBottomMm,
        labelFontScale: s.fontScale,
        labelShowHeader: s.showHeader,
        labelShowTable: s.showTable,
        labelShowOrderNo: s.showOrderNo,
        labelShowToppings: s.showToppings,
        labelShowNote: s.showNote,
        labelShowQty: s.showQty,
      );
}

String _newId() {
  final r = Random();
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  final n = List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join();
  return 'loc-$t-$n';
}

/// Kho máy in nội bộ (nhiều máy / thiết bị) + đồng bộ server để gán món.
class PosLocalPrintersStore {
  PosLocalPrintersStore._();
  static final PosLocalPrintersStore instance = PosLocalPrintersStore._();

  static const _kList = 'pos_local_printers_v1';
  final _api = ApiService();

  Future<List<PosLocalPrinterProfile>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kList);

    // Đã từng lưu (kể cả list rỗng `[]`) → không migrate lại (tránh máy cuối bị «mọc» lại).
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          return decoded
              .whereType<Map>()
              .map((e) =>
                  PosLocalPrinterProfile.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        }
      } catch (_) {
        // fall through → migrate
      }
    }

    // Lần đầu: migrate singleton cũ.
    List<PosLocalPrinterProfile> list = [];
    final legacy = await PosThermalPrinterSettings.loadLegacyRaw();
    if (legacy != null &&
        (legacy.enabled ||
            legacy.bluetoothAddress?.trim().isNotEmpty == true ||
            legacy.lanHost?.trim().isNotEmpty == true ||
            legacy.connectionType == PosThermalConnectionType.sunmi ||
            legacy.connectionType == PosThermalConnectionType.imin)) {
      list = [PosLocalPrinterProfile.fromLegacy(legacy)];
    }

    final labelLegacy = await PosLabelPrinterSettings.load();
    final labelConfigured = labelLegacy.enabled ||
        (labelLegacy.bluetoothAddress?.trim().isNotEmpty == true) ||
        (labelLegacy.lanHost?.trim().isNotEmpty == true);
    if (labelConfigured && !list.any((p) => p.isLabel)) {
      list = [...list, PosLocalPrinterProfile.fromLabelLegacy(labelLegacy)];
    }

    // Ghi `[]` nếu không có gì — khóa migrate lần sau.
    await saveAll(list);
    return list;
  }

  Future<void> saveAll(List<PosLocalPrinterProfile> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kList,
      jsonEncode(list.map((e) => e.toJson()).toList()),
    );

    // Giữ singleton legacy đồng bộ (tương thích code cũ).
    final invoice = list
            .where((p) =>
                p.enabled &&
                !p.isLabel &&
                p.hasRole(PosLocalPrinterRoles.saleInvoice))
            .firstOrNull ??
        list.where((p) => p.enabled && !p.isLabel).firstOrNull;
    if (invoice != null) {
      await invoice.toThermalSettings().save();
    } else {
      await const PosThermalPrinterSettings(enabled: false).save();
    }

    final label = list.where((p) => p.enabled && p.isLabel).firstOrNull;
    if (label != null) {
      await label.toLabelSettings().save();
    } else {
      await const PosLabelPrinterSettings(enabled: false).save();
    }
  }

  Future<List<PosLocalPrinterProfile>> forRole(String role) async {
    final all = await loadAll();
    return all.where((p) => p.enabled && p.hasRole(role)).toList();
  }

  Future<PosLocalPrinterProfile?> byStorePrinterId(String storePrinterId) async {
    if (storePrinterId.isEmpty) return null;
    final all = await loadAll();
    return all
        .where((p) => p.storePrinterId == storePrinterId && p.enabled)
        .firstOrNull;
  }

  /// Cổng được in thẳng khi đã cài trên máy nội bộ của thiết bị này
  /// (USB / BT / Sunmi / LAN). Địa chỉ LAN chỉ lấy từ profile nội bộ —
  /// không dùng lanHost đọc từ máy cloud/Agent.
  static bool isOnDeviceDirectPort(PosThermalConnectionType t) =>
      t == PosThermalConnectionType.usb ||
      t == PosThermalConnectionType.bluetooth ||
      t == PosThermalConnectionType.sunmi ||
      t == PosThermalConnectionType.imin ||
      t == PosThermalConnectionType.lan;

  static bool profileAllowsDirectLocal(PosLocalPrinterProfile p) =>
      p.enabled && isOnDeviceDirectPort(p.connectionType);

  /// User đã thêm máy in nội bộ trên thiết bị này khớp máy cloud.
  /// Máy Sunmi có sẵn in trong máy nhưng chưa cài trong app → false → cloud.
  Future<bool> hasInstalledOnDevice(PosStorePrinter printer) async {
    if (printer.id.isEmpty) return false;
    final local = await resolveForStorePrinter(printer, exactPort: true);
    return local != null && profileAllowsDirectLocal(local);
  }

  /// Vai trò chứng từ khớp máy nội bộ (bếp/hủy, tem/barcode).
  static bool roleMatchesDocument(Set<String> roles, String documentRole) {
    if (roles.contains(documentRole)) return true;
    if (documentRole == PosLocalPrinterRoles.kitchenVoid &&
        roles.contains(PosLocalPrinterRoles.kitchenSlip)) {
      return true;
    }
    if (documentRole == PosLocalPrinterRoles.kitchenSlip &&
        roles.contains(PosLocalPrinterRoles.kitchenVoid)) {
      return true;
    }
    if (documentRole == PosLocalPrinterRoles.barcodeLabel &&
        roles.contains(PosLocalPrinterRoles.kitchenLabel)) {
      return true;
    }
    if (documentRole == PosLocalPrinterRoles.kitchenLabel &&
        roles.contains(PosLocalPrinterRoles.barcodeLabel)) {
      return true;
    }
    return false;
  }

  /// Máy nội bộ trên máy này, trùng máy cloud + chức năng.
  /// Có cổng trên thiết bị → in local (không cần bật Agent). A7/web không có
  /// profile khớp cổng thì null → gửi cloud.
  Future<PosLocalPrinterProfile?> resolveOnDeviceForStorePrinter(
    PosStorePrinter printer, {
    required String documentRole,
    bool exactPort = false,
  }) async {
    final local = await resolveForStorePrinter(printer, exactPort: exactPort);
    if (local == null || !profileAllowsDirectLocal(local)) return null;
    if (!roleMatchesDocument(local.roles, documentRole)) return null;
    return local;
  }

  /// Máy nội bộ theo vai trò đã cài trên thiết bị (gồm LAN nội bộ).
  Future<List<PosLocalPrinterProfile>> forRoleOnDevice(String role) async {
    final all = await forRole(role);
    return all.where(profileAllowsDirectLocal).toList();
  }

  /// Map máy cloud → máy nội bộ: ưu tiên storePrinterId, rồi khớp cổng USB/BT/LAN/Sunmi.
  /// (Chip Agent trước đây hay không ghi storePrinterId → cloud test Zywell thiếu usbDeviceName.)
  ///
  /// Quan trọng: không dùng chip USB khi job là máy LAN/WiFi (storePrinterId gắn nhầm) —
  /// nếu không, báo bếp gán WiFi sẽ in ra USB rồi treo/ báo lỗi máy WiFi.
  Future<PosLocalPrinterProfile?> resolveForStorePrinter(
    PosStorePrinter printer, {
    bool exactPort = false,
  }) async {
    if (printer.id.isEmpty) return null;
    final byId = await byStorePrinterId(printer.id);
    if (byId != null) {
      // Máy in trong máy (Sunmi/iMin) không có cổng để so — storePrinterId do chính syncOne
      // ghi nên tin luôn; so tên thì hỏng vì máy chủ lưu tên đã đổi «(máy này)» → «(<tên máy>)».
      if (_isBuiltIn(byId.connectionType) &&
          _connName(byId.connectionType) == printer.connectionType) {
        return byId;
      }
      // Chỉ tin storePrinterId khi cổng khớp — không nhận mọi USB/LAN cùng loại.
      if (matchesStorePrinter(byId, printer, exactPort: exactPort)) {
        return byId;
      }
      debugPrint(
        'LocalPrinters: bỏ link storePrinterId lệch cổng '
        'local=${byId.name}/${byId.connectionType} ↔ '
        'store=${printer.name}/${printer.connectionType}',
      );
    }

    final all = await loadAll();
    for (final p in all.where((x) => x.enabled)) {
      if (matchesStorePrinter(p, printer, exactPort: exactPort)) return p;
    }
    return null;
  }

  /// Định danh máy USB không gồm đường dẫn cổng: `vid:pid:serial|/dev/bus/usb/001/005`
  /// → `vid:pid:serial`. Rút ra cắm cổng khác vẫn là cùng máy (giống UsbIdentity phía server).
  static String usbIdentity(String? saved) {
    final s = (saved ?? '').trim().toLowerCase();
    final i = s.indexOf('|');
    return i >= 0 ? s.substring(0, i).trim() : s;
  }

  static int _lanPortOf(int port) => port <= 0 ? 9100 : port;

  static String _connName(PosThermalConnectionType t) => switch (t) {
        PosThermalConnectionType.lan => 'Lan',
        PosThermalConnectionType.bluetooth => 'Bluetooth',
        PosThermalConnectionType.usb => 'Usb',
        PosThermalConnectionType.sunmi => 'Sunmi',
        PosThermalConnectionType.imin => 'Imin',
      };

  static bool _isBuiltIn(PosThermalConnectionType t) =>
      t == PosThermalConnectionType.sunmi || t == PosThermalConnectionType.imin;

  static bool matchesStorePrinter(
    PosLocalPrinterProfile local,
    PosStorePrinter store, {
    bool exactPort = false,
  }) {
    final conn = _connName(local.connectionType);
    if (store.connectionType != conn) return false;
    switch (local.connectionType) {
      case PosThermalConnectionType.lan:
        final host = (store.lanHost ?? '').trim();
        final localHost = (local.lanHost ?? '').trim();
        if (host.isEmpty || localHost.isEmpty) return false;
        // Cùng IP khác cổng (print server nhiều cổng) là 2 máy khác nhau.
        return host.toLowerCase() == localHost.toLowerCase() &&
            _lanPortOf(store.lanPort) == _lanPortOf(local.lanPort);
      case PosThermalConnectionType.bluetooth:
        final a = (store.bluetoothAddress ?? '').trim();
        final b = (local.bluetoothAddress ?? '').trim();
        if (a.isEmpty || b.isEmpty) return false;
        return a.toLowerCase() == b.toLowerCase();
      case PosThermalConnectionType.usb:
        final a = usbIdentity(store.usbDeviceName);
        final b = usbIdentity(local.usbDeviceName);
        if (a.isNotEmpty && b.isNotEmpty) return a == b;
        // Gán món / 2 máy «Bếp»: không khớp chỉ vì cùng tên — A7 in local + Agent.
        if (exactPort) return false;
        return local.name.trim().toLowerCase() ==
            store.name.trim().toLowerCase();
      case PosThermalConnectionType.sunmi:
      case PosThermalConnectionType.imin:
        return _builtInMatches(local, store);
    }
  }

  /// Sunmi/iMin: máy in có ownerDeviceId là máy này thì chính là máy in trong máy này;
  /// của thiết bị khác thì không phải. Không rõ chủ → so tên, chấp nhận cả dạng đã đổi
  /// «(máy này)» → «(<tên máy>)» mà [syncOne] đẩy lên máy chủ.
  static bool _builtInMatches(
      PosLocalPrinterProfile local, PosStorePrinter store) {
    final me = (PosDeviceIdentity.cachedId ?? '').trim().toLowerCase();
    final owner = (store.ownerDeviceId ?? '').trim().toLowerCase();
    if (me.isNotEmpty && owner.isNotEmpty) return owner == me;
    final storeName = store.name.trim().toLowerCase();
    final localName = local.name.trim();
    if (localName.toLowerCase() == storeName) return true;
    final dn = PosDeviceIdentity.cachedName ?? '';
    return dn.trim().isNotEmpty &&
        PosDeviceIdentity.storeNameForLocalPrinter(localName, dn)
                .trim()
                .toLowerCase() ==
            storeName;
  }

  /// Kết quả «In hộ máy khác» của lần [upsert] gần nhất (null = không đổi chia sẻ).
  PosLocalPrinterShareResult? lastShareResult;

  Future<PosLocalPrinterProfile> upsert(PosLocalPrinterProfile profile,
      {bool syncServer = true, bool replaceSharedInvoice = false}) async {
    lastShareResult = null;
    final list = await loadAll();
    final idx = list.indexWhere((p) => p.id == profile.id);
    final old = idx >= 0 ? list[idx] : null;
    var next = profile;
    if (idx >= 0) {
      // Máy đang in hộ: máy chủ giữ bản cloud liên kết — không sửa bản cloud đoán theo cổng.
      if (syncServer && !old!.isShared) await _updateCloudTwin(old, next);
      list[idx] = next;
    } else {
      list.add(next);
    }
    if (syncServer) {
      next = await syncOne(next) ?? next;
      final i2 = list.indexWhere((p) => p.id == next.id);
      if (i2 >= 0) list[i2] = next;
    }
    await saveAll(list);
    if (syncServer && _shareChanged(old, next)) {
      // «Thay máy cũ» chỉ áp ở lần VỪA bật ô hóa đơn và người dùng chọn «Thay». Mọi lần gọi lại
      // (đổi tên, IP, cắm lại USB…) gửi false — trước đây mặc định true nên «Giữ cả hai» bị gỡ ngầm.
      final invoiceAdded =
          !_effShare(old).contains(PosLocalPrinterRoles.shareInvoice) &&
              _effShare(next).contains(PosLocalPrinterRoles.shareInvoice);
      final res = await applyShare(next,
          replaceExisting: replaceSharedInvoice && invoiceAdded);
      lastShareResult = res;
      if (!res.ok) {
        // Máy chủ chưa nhận: hoàn lại ô in hộ như trước để danh sách không ghi «Đang in hộ» sai,
        // và lần lưu sau còn thấy khác để gửi lại.
        final rolled = next.copyWith(shareRoles: old?.shareRoles ?? const <String>{});
        final i3 = list.indexWhere((p) => p.id == rolled.id);
        if (i3 >= 0) list[i3] = rolled;
        await saveAll(list);
        next = rolled;
      }
    }
    return next;
  }

  static Set<String> _effShare(PosLocalPrinterProfile? p) =>
      p == null || !p.enabled ? const <String>{} : p.shareRoles;

  static bool _shareChanged(
      PosLocalPrinterProfile? old, PosLocalPrinterProfile next) {
    final a = _effShare(old), b = _effShare(next);
    if (a.length != b.length || !a.containsAll(b)) return true;
    // Đổi kết nối / tên khi đang in hộ: gọi lại để máy chủ chép thiết lập mới sang bản cloud.
    if (b.isEmpty || old == null) return false;
    String n(String? v) => (v ?? '').trim().toLowerCase();
    return old.connectionType != next.connectionType ||
        n(old.lanHost) != n(next.lanHost) ||
        old.lanPort != next.lanPort ||
        // Định danh USB ổn định — phần «|/dev/bus/usb/…» đổi mỗi lần cắm lại, không phải đổi máy.
        usbIdentity(old.usbDeviceName) != usbIdentity(next.usbDeviceName) ||
        n(old.bluetoothAddress) != n(next.bluetoothAddress) ||
        old.name.trim() != next.name.trim() ||
        old.paperSize != next.paperSize ||
        // Đủ các trường máy chủ chép sang bản cloud (CopyPrintSettings) — đổi «in ảnh» để sửa
        // lỗi font mà bản cloud không theo thì máy khác vẫn in chữ rác.
        old.printerBrand != next.printerBrand ||
        old.textMode != next.textMode ||
        old.feedBeforeCut != next.feedBeforeCut ||
        old.partialCut != next.partialCut ||
        old.cutPerItem != next.cutPerItem ||
        old.openCashDrawer != next.openCashDrawer ||
        old.openDrawerCashOnly != next.openDrawerCashOnly ||
        old.beepOnPrint != next.beepOnPrint ||
        old.cashDrawerPin != next.cashDrawerPin;
  }

  /// Máy cloud đang giữ vai Hóa đơn (không phải bản in hộ của chính [p]) — để hỏi
  /// «thay máy cũ?» trước khi bật «Dùng máy in hóa đơn này cho các máy khác».
  List<PosStorePrinter> sharedInvoiceHolders(PosLocalPrinterProfile p) {
    final localId = (p.storePrinterId ?? '').trim().toLowerCase();
    return PosPrintOrchestrator.instance.printers
        .where((x) =>
            !x.isDeviceLocal &&
            x.isActive &&
            x.documentTypes.contains(PosLocalPrinterRoles.saleInvoice) &&
            (localId.isEmpty ||
                (x.sharedFromPrinterId ?? '').toLowerCase() != localId))
        .toList();
  }

  /// Bật / đổi / tắt «In hộ máy khác» trên máy chủ cho [p] (theo [p.shareRoles]; máy tắt = thôi
  /// in hộ), rồi thêm / bỏ máy cloud liên kết khỏi Agent của thiết bị này.
  Future<PosLocalPrinterShareResult> applyShare(
    PosLocalPrinterProfile p, {
    bool replaceExisting = true,
  }) async {
    final localId = (p.storePrinterId ?? '').trim();
    if (localId.isEmpty) {
      return const PosLocalPrinterShareResult.failed(
          'Máy in chưa đồng bộ lên máy chủ — kiểm tra mạng rồi lưu lại.');
    }
    try {
      final device = await PosDeviceIdentity.get();
      final types = p.enabled ? p.shareRoles.toList() : <String>[];
      List<String>? kitchenIds;
      List<String>? labelIds;
      if (types.contains(PosLocalPrinterRoles.shareKitchen)) {
        kitchenIds = (await PosDeviceProductPrinters.instance
                .productIdsForPrinter(localId, label: false))
            .toList();
      }
      if (types.contains(PosLocalPrinterRoles.shareLabel)) {
        labelIds = (await PosDeviceProductPrinters.instance
                .productIdsForPrinter(localId, label: true))
            .toList();
      }
      final res = await _api.sharePosLocalPrinter(
        localId,
        ownerDeviceId: device.id,
        documentTypes: types,
        replaceExisting: replaceExisting,
        deviceKitchenProductIds: kitchenIds,
        deviceLabelProductIds: labelIds,
      );
      if (res['isSuccess'] != true || res['data'] is! Map) {
        return PosLocalPrinterShareResult.failed(
            res['message']?.toString() ?? 'Máy chủ không nhận yêu cầu in hộ.');
      }
      final data = Map<String, dynamic>.from(res['data'] as Map);
      final cloudId = data['cloudPrinterId']?.toString().trim() ?? '';
      final stopped = data['stopped'] == true;
      if (cloudId.isNotEmpty) await _syncAgentChip(cloudId, add: !stopped);
      unawaited(PosPrintOrchestrator.instance.refreshConfig(force: true));
      return PosLocalPrinterShareResult(
        ok: true,
        stopped: stopped,
        cloudPrinterId: cloudId,
        replacedPrinters: [
          if (data['replacedPrinters'] is List)
            for (final n in data['replacedPrinters'] as List) n.toString(),
        ],
      );
    } catch (e) {
      debugPrint('LocalPrinters.applyShare error: $e');
      return PosLocalPrinterShareResult.failed(AppErrorUtils.userMessage(e));
    }
  }

  /// Gán / bỏ gán món (gán trên máy này) cho máy nội bộ [storePrinterId] đang bật «In hộ»: máy chủ chỉ nhận
  /// danh sách món lúc bật / đổi chia sẻ — món gán sau đó máy khác không in được. Gửi lại [applyShare] (máy chủ
  /// nhận món mới về bản cloud) và gỡ [removedProductIds] khỏi bản cloud.
  /// null = xong hoặc máy không in hộ lane này; chuỗi = lỗi để báo người dùng.
  Future<String?> syncSharedProductAssignment(
    String storePrinterId, {
    required bool label,
    Iterable<String> removedProductIds = const [],
  }) async {
    final want = storePrinterId.trim().toLowerCase();
    if (want.isEmpty) return null;
    final p = (await loadAll())
        .where((x) => x.enabled && (x.storePrinterId ?? '').trim().toLowerCase() == want)
        .firstOrNull;
    final role = label ? PosLocalPrinterRoles.shareLabel : PosLocalPrinterRoles.shareKitchen;
    if (p == null || !p.shareRoles.contains(role)) return null;
    // Không «thay máy hóa đơn cũ» — chỉ cập nhật món.
    final res = await applyShare(p, replaceExisting: false);
    if (!res.ok) return res.message ?? 'Máy chủ không nhận yêu cầu in hộ.';
    final cloudId = (res.cloudPrinterId ?? '').trim();
    final removed = [
      for (final id in removedProductIds)
        if (id.trim().isNotEmpty) id.trim(),
    ];
    if (cloudId.isNotEmpty && removed.isNotEmpty) {
      // Máy chủ chỉ gỡ món đang gán đúng bản cloud này.
      final r = await _api.unassignProductsFromPosPrinter(
        cloudId,
        productIds: removed,
        forLabel: label,
      );
      if (r['isSuccess'] != true) {
        return r['message']?.toString() ?? 'Máy chủ không nhận yêu cầu in hộ.';
      }
    }
    return null;
  }

  /// Agent trên máy này nhận (hoặc thôi nhận) lệnh in của bản cloud [cloudId].
  Future<void> _syncAgentChip(String cloudId, {required bool add}) async {
    var agent = await PosPrintAgentSettings.load();
    final want = cloudId.toLowerCase();
    final ids = [
      for (final id in agent.assignedPrinterIds)
        if (id.toLowerCase() != want) id,
      if (add) cloudId,
    ];
    agent = agent.copyWith(
      assignedPrinterIds: ids,
      // Bật in hộ = bật Agent; thôi in hộ không tắt Agent (có thể còn máy chia sẻ khác).
      enabled: add ? true : agent.enabled,
    );
    await agent.save();
    final storeId = PosPrintAgentSettings.activeStoreId;
    if (agent.enabled && storeId != null && storeId.isNotEmpty) {
      await PosPrintAgentService.instance
          .ensureRunning(storeId, forceReregister: true);
    }
  }

  /// Máy cloud (Agent) cùng cổng với máy nội bộ cũ — đổi USB→LAN / IP mới mà không sửa
  /// thì Agent vẫn in vào cổng cũ (lỗi) dù máy nội bộ đã đúng.
  Future<void> _updateCloudTwin(
      PosLocalPrinterProfile old, PosLocalPrinterProfile next) async {
    String norm(String? v) => (v ?? '').trim().toLowerCase();
    final changed = old.connectionType != next.connectionType ||
        norm(old.lanHost) != norm(next.lanHost) ||
        old.lanPort != next.lanPort ||
        norm(old.usbDeviceName) != norm(next.usbDeviceName) ||
        norm(old.bluetoothAddress) != norm(next.bluetoothAddress);
    if (!changed) return;
    try {
      final oldType = _apiConnection(old.connectionType).toLowerCase();
      final hits = PosPrintOrchestrator.instance.printers.where((p) {
        if (p.isDeviceLocal || p.connectionType.toLowerCase() != oldType) {
          return false;
        }
        switch (old.connectionType) {
          case PosThermalConnectionType.lan:
            return norm(old.lanHost).isNotEmpty &&
                norm(p.lanHost) == norm(old.lanHost) &&
                _lanPortOf(p.lanPort) == _lanPortOf(old.lanPort);
          case PosThermalConnectionType.usb:
            return usbIdentity(old.usbDeviceName).isNotEmpty &&
                usbIdentity(p.usbDeviceName) == usbIdentity(old.usbDeviceName);
          case PosThermalConnectionType.bluetooth:
            return norm(old.bluetoothAddress).isNotEmpty &&
                norm(p.bluetoothAddress) == norm(old.bluetoothAddress);
          case PosThermalConnectionType.sunmi:
          case PosThermalConnectionType.imin:
            return false;
        }
      }).toList();
      if (hits.length != 1) return;
      final twin = hits.first;
      final body = twin.toSaveJson()
        ..['connectionType'] = _apiConnection(next.connectionType)
        ..['lanHost'] = next.lanHost
        ..['lanPort'] = next.lanPort
        ..['usbDeviceName'] = next.usbDeviceName
        ..['bluetoothAddress'] = next.bluetoothAddress
        ..['bluetoothName'] = next.bluetoothName;
      final res = await _api.updatePosStorePrinter(twin.id, body);
      debugPrint('LocalPrinters: sửa máy cloud ${twin.name} theo kết nối mới '
          '→ ${res['isSuccess'] == true ? 'OK' : res['message']}');
      if (res['isSuccess'] == true) {
        unawaited(PosPrintOrchestrator.instance.refreshConfig(force: true));
      }
    } catch (e) {
      debugPrint('LocalPrinters: sửa máy cloud lỗi $e');
    }
  }

  Future<void> remove(String id, {bool syncServer = true}) async {
    final list = await loadAll();
    final victim = list.where((p) => p.id == id).firstOrNull;
    list.removeWhere((p) => p.id == id);
    await saveAll(list);
    // Xóa tay máy Sunmi / USB → không tự nhận lại khi quét.
    if (victim != null) await PosPrinterAutoDetect.rememberRemoved(victim);
    // Thôi in hộ trước khi xóa — trả món về, gỡ khỏi Agent, tắt bản cloud liên kết.
    if (syncServer && victim != null && victim.isShared) {
      await applyShare(victim.copyWith(shareRoles: const {}));
    }
    if (syncServer &&
        victim?.storePrinterId != null &&
        victim!.storePrinterId!.isNotEmpty) {
      try {
        await _api.deletePosStorePrinter(victim.storePrinterId!);
      } catch (_) {}
    }
  }

  /// Đẩy máy nội bộ lên server (IsDeviceLocal) để hiện trong gán món toàn hệ thống.
  /// Trả về profile đã cập nhật [storePrinterId]; `null` nếu sync thất bại.
  Future<PosLocalPrinterProfile?> syncOne(
    PosLocalPrinterProfile p, {
    bool forceNew = false,
  }) async {
    try {
      final device = await PosDeviceIdentity.get();
      final sendId = !forceNew &&
          p.storePrinterId != null &&
          p.storePrinterId!.trim().isNotEmpty;
      final res = await _api.upsertPosDeviceLocalPrinter({
        if (sendId) 'id': p.storePrinterId!.trim(),
        'ownerDeviceId': device.id,
        'name': PosDeviceIdentity.storeNameForLocalPrinter(p.name, device.name),
        'connectionType': _apiConnection(p.connectionType),
        'printerBrand': p.isLabel ? 'label' : p.printerBrand.key,
        'paperSize': p.isLabel ? p.labelTemplateId : p.paperSize,
        'textMode': p.isLabel ? p.labelProtocol.key : p.textMode.key,
        'bluetoothAddress': p.bluetoothAddress,
        'bluetoothName': p.bluetoothName,
        'lanHost': p.lanHost,
        'lanPort': p.lanPort,
        'usbDeviceName': p.usbDeviceName,
        'feedBeforeCut':
            p.isLabel ? p.labelGapMm.round().clamp(1, 10) : p.feedBeforeCut,
        'partialCut': !p.isLabel && p.partialCut,
        'cutPerItem': !p.isLabel && p.cutPerItem,
        'openCashDrawer': !p.isLabel && p.openCashDrawer,
        'openDrawerCashOnly': p.openDrawerCashOnly,
        'beepOnPrint': !p.isLabel && p.beepOnPrint,
        'cashDrawerPin': p.cashDrawerPin,
        'isActive': p.enabled,
        'documentTypes': p.roles.toList(),
      });
      if (res['isSuccess'] == true && res['data'] is Map) {
        final data = Map<String, dynamic>.from(res['data'] as Map);
        final id = (data['id'] ?? data['Id'])?.toString().trim();
        if (id != null && id.isNotEmpty && id != 'null') {
          final next = p.copyWith(storePrinterId: id);
          // Persist ngay để gán SP không dùng ID stale.
          final list = await loadAll();
          final i = list.indexWhere((x) => x.id == next.id);
          if (i >= 0) {
            list[i] = next;
            await saveAll(list);
          }
          return next;
        }
      }
      debugPrint(
        'LocalPrinters.syncOne fail forceNew=$forceNew '
        'oldId=${p.storePrinterId} msg=${res['message']}',
      );
      // Server không tìm thấy ID thì tự tạo mới; ở đây server TỪ CHỐI hẳn (máy Agent / sai cửa hàng)
      // → tạo máy device-local mới. Lỗi mạng / 401 / hết giờ: giữ ID cũ — tạo mới lúc đó sinh máy trùng.
      final code = (res['statusCode'] as num?)?.toInt() ?? 0;
      if (!forceNew && sendId && (code == 400 || code == 403 || code == 404)) {
        return syncOne(p.copyWith(clearStorePrinterId: true), forceNew: true);
      }
    } catch (e) {
      debugPrint('LocalPrinters.syncOne error: $e');
    }
    return null;
  }

  /// Máy in nội bộ của CHÍNH máy này còn trên server (cùng OwnerDeviceId) mà danh sách
  /// trên máy chưa có — vd. app vừa cài lại / xóa dữ liệu. Dùng để khôi phục thay vì thêm
  /// lại từ đầu (thêm lại từng tạo máy in trùng trên server).
  Future<List<PosStorePrinter>> serverPrintersToRestore() async {
    try {
      final device = await PosDeviceIdentity.get();
      final res = await _api.getPosStorePrinters();
      final raw = res['data'];
      final list = raw is List
          ? raw
          : (raw is Map && raw['items'] is List ? raw['items'] as List : const []);
      final mine = await loadAll();
      final have = mine.map((p) => p.storePrinterId).whereType<String>().toSet();
      return list
          .whereType<Map>()
          .map((e) => PosStorePrinter.fromJson(Map<String, dynamic>.from(e)))
          .where((p) =>
              p.id.isNotEmpty &&
              p.isActive &&
              p.isDeviceLocal &&
              (p.ownerDeviceId ?? '').trim() == device.id &&
              !have.contains(p.id))
          .toList();
    } catch (e) {
      debugPrint('LocalPrinters.serverPrintersToRestore: $e');
      return const [];
    }
  }

  /// Dựng lại hồ sơ máy nội bộ từ bản ghi server — giữ [storePrinterId] (không tạo máy mới).
  Future<int> restoreFromServer(List<PosStorePrinter> printers) async {
    final list = await loadAll();
    var added = 0;
    for (final p in printers) {
      if (list.any((x) => x.storePrinterId == p.id)) continue;
      final isLabel = (p.printerBrand ?? '').toLowerCase() == 'label';
      final kind = isLabel ? PosLocalPrinterKind.label : PosLocalPrinterKind.receipt;
      final allowed = PosLocalPrinterRoles.forKind(kind).toSet();
      final roles = p.documentTypes.where(allowed.contains).toSet();
      list.add(PosLocalPrinterProfile.fromJson({
        'id': _newId(),
        'storePrinterId': p.id,
        'name': p.name,
        'enabled': true,
        'kind': kind.key,
        'roles': roles.isEmpty ? null : roles.toList(),
        'connectionType': p.connectionType.toLowerCase(),
        'printerBrand': isLabel ? null : p.printerBrand,
        'textMode': isLabel ? null : p.textMode,
        'paperSize': isLabel ? 'K80' : p.paperSize,
        'bluetoothAddress': p.bluetoothAddress,
        'bluetoothName': p.bluetoothName,
        'lanHost': p.lanHost,
        'lanPort': p.lanPort,
        'usbDeviceName': p.usbDeviceName,
        'feedBeforeCut': isLabel ? 5 : p.feedBeforeCut,
        'partialCut': p.partialCut,
        'cutPerItem': p.cutPerItem,
        'openCashDrawer': p.openCashDrawer,
        'openDrawerCashOnly': p.openDrawerCashOnly,
        'beepOnPrint': p.beepOnPrint,
        if (isLabel) 'labelProtocol': p.textMode,
        if (isLabel) 'labelTemplateId': p.paperSize,
        if (isLabel) 'labelGapMm': p.feedBeforeCut.toDouble(),
      }));
      added++;
    }
    if (added > 0) await saveAll(list);
    return added;
  }

  /// Bảo đảm có [storePrinterId] hợp lệ trên server (luôn gọi trước khi gán SP).
  Future<PosLocalPrinterProfile?> ensureServerPrinter(
    PosLocalPrinterProfile p,
  ) async {
    final synced = await syncOne(p);
    if (synced != null && (synced.storePrinterId ?? '').trim().isNotEmpty) {
      return synced;
    }
    // Chưa có ID → syncOne đã tạo mới; có ID mà lỗi mạng → không tạo máy trùng.
    return null;
  }

  Future<void> syncAll() async {
    final list = await loadAll();
    final out = <PosLocalPrinterProfile>[];
    for (final p in list) {
      out.add(await syncOne(p) ?? p);
    }
    await saveAll(out);
  }

  static String _apiConnection(PosThermalConnectionType t) => switch (t) {
        PosThermalConnectionType.bluetooth => 'Bluetooth',
        PosThermalConnectionType.lan => 'Lan',
        PosThermalConnectionType.usb => 'Usb',
        PosThermalConnectionType.sunmi => 'Sunmi',
        PosThermalConnectionType.imin => 'Imin',
      };
}

/// Kết quả bật / tắt «In hộ máy khác».
class PosLocalPrinterShareResult {
  const PosLocalPrinterShareResult({
    required this.ok,
    this.stopped = false,
    this.cloudPrinterId,
    this.replacedPrinters = const [],
    this.message,
  });

  const PosLocalPrinterShareResult.failed(String this.message)
      : ok = false,
        stopped = false,
        cloudPrinterId = null,
        replacedPrinters = const [];

  final bool ok;
  final bool stopped;
  final String? cloudPrinterId;
  /// Máy cloud vừa bị bỏ vai Hóa đơn (thay bằng máy này).
  final List<String> replacedPrinters;
  final String? message;
}
