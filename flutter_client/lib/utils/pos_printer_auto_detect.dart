import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/pos_store_printer.dart';
import '../widgets/notification_overlay.dart';
import 'pos_imin_printer.dart';
import 'pos_local_printers_store.dart';
import 'pos_print_device_scope.dart';
import 'pos_print_orchestrator.dart';
import 'pos_printer_transport.dart';
import 'pos_thermal_printer_settings.dart';
import 'pos_usb_labels.dart';
import 'pos_usb_printer.dart';

/// Tự nhận máy in gắn trên thiết bị (không cần vào Thiết lập máy in):
/// - Máy Sunmi: máy in trong máy → máy in hóa đơn (K80 nếu có dao cắt, K58 máy cầm tay).
/// - Máy iMin: máy in trong máy (SDK iMin) → máy in hóa đơn, khổ theo máy in / model.
/// - Cắm USB máy in nhiệt → máy in hóa đơn K80; tên/model gợi ý máy tem → máy in tem 50×30.
/// - Rút ra cắm cổng khác: khớp lại theo VID/PID (xem [PosUsbPrinter.matchProfilesExclusive]),
///   không tạo máy trùng.
/// Máy người dùng đã xóa không tự thêm lại ([_kIgnored]).
class PosPrinterAutoDetect {
  PosPrinterAutoDetect._();
  static final PosPrinterAutoDetect instance = PosPrinterAutoDetect._();

  static const _kIgnored = 'pos_printer_autodetect_ignored_v1';
  /// Hồ sơ máy in trong đã được nâng thêm vai Phiếu chế biến (chỉ nâng một lần).
  static const _kKitchenUpgraded = 'pos_printer_builtin_kitchen_v1';
  static const sunmiIgnoreKey = 'sunmi';
  static const sunmiProfileId = 'auto_sunmi_builtin';
  static const iminIgnoreKey = 'imin';
  static const iminProfileId = 'auto_imin_builtin';

  /// VID:PID máy in trong nối USB nội bộ trên máy iMin đời SDK 1.0 (lấy từ iminPrinterSDK
  /// V1.3.2). Chỉ coi là máy in trong khi thiết bị là iMin — trên máy khác các mã này
  /// (0x28E9 Zywell, 0x0483 STMicro…) là máy in USB ngoài bình thường.
  static const iminBuiltinUsbIds = <String>{
    '1305:8211', // 0x0519:0x2013
    '1305:8213', // 0x0519:0x2015
    '1155:30016', // 0x0483:0x7540
    '10473:653', // 0x28E9:0x028D
    '14569:4749', // 0x38E9:0x128D
    '14569:4750', // 0x38E9:0x128E
  };

  StreamSubscription<Map<String, dynamic>>? _usbSub;
  Future<List<PosLocalPrinterProfile>>? _inflight;

  /// Gọi sau khi đăng nhập cửa hàng (máy Android). An toàn khi gọi nhiều lần.
  Future<void> start() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    _usbSub ??= PosUsbPrinter.deviceEvents.listen((e) {
      if (e['action'] == 'attached') {
        // Đợi Android liệt kê xong thiết bị mới.
        Future<void>.delayed(const Duration(milliseconds: 800), scan);
      }
    });
    await scan();
  }

  /// Quét và thêm máy chưa có. Trả về các máy vừa thêm.
  Future<List<PosLocalPrinterProfile>> scan() {
    return _inflight ??= _scanOnce().whenComplete(() => _inflight = null);
  }

  /// Chờ lượt quét đang chạy xong (Agent đăng ký sau khi máy tự nhận đã ghi). Không có lượt nào
  /// thì xong ngay; quá [timeout] thì thôi, nhịp tim sau của Agent xét lại.
  Future<void> waitIdle({Duration timeout = const Duration(seconds: 5)}) async {
    final running = _inflight;
    if (running == null) return;
    try {
      await running.timeout(timeout);
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.waitIdle: $e');
    }
  }

  Future<List<PosLocalPrinterProfile>> _scanOnce() async {
    try {
      final store = PosLocalPrintersStore.instance;
      final existing = await store.loadAll();
      final isSunmi = await PosPrinterTransport.isSunmiDevice();
      final hasCutter = isSunmi && await PosPrinterTransport.sunmiHasAutoCutter();
      final isImin = !isSunmi && await PosPrinterTransport.isIminDevice();
      final iminMm = isImin ? await PosIminPrinter.paperWidthMm() : 80;
      final devices = await PosUsbPrinter.listDevices();
      final ignored = await ignoredKeys();
      final storeHasKitchen = await storeHasKitchenPrinter();
      var seq = 0;
      final plan = planNewProfiles(
        existing: existing,
        devices: devices,
        isSunmiDevice: isSunmi,
        sunmiHasCutter: hasCutter,
        isIminDevice: isImin,
        iminPaperSize: iminMm <= 58 ? 'K58' : 'K80',
        storeHasKitchenPrinter: storeHasKitchen,
        ignored: ignored,
        newId: () => 'auto_${DateTime.now().microsecondsSinceEpoch}_${seq++}',
      );
      final added = <PosLocalPrinterProfile>[];
      for (final p in plan) {
        added.add(await store.upsert(p));
      }
      for (final p in added) {
        NotificationOverlayManager().showInfo(
          title: 'Đã nhận máy in',
          message: '${p.name} — ${p.isLabel ? 'máy in tem ${_labelSize(p)}' : 'máy in hóa đơn ${p.paperSize}'}. '
              'Đổi vai trò trong Thiết lập › Máy in.',
        );
      }
      await _upgradeBuiltinKitchenRoles(
        existing: [...existing, ...added],
        storeHasKitchenPrinter: storeHasKitchen,
      );
      return added;
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.scan: $e');
      return const [];
    }
  }

  /// Cửa hàng đã có máy in Phiếu chế biến KHÁC máy in trong của thiết bị này? (máy bếp LAN /
  /// USB qua Print Agent, hoặc máy POS khác đang nhận báo bếp).
  /// Báo bếp luôn ưu tiên máy nội bộ của thiết bị gửi: giành vai khi bếp đã có máy riêng sẽ
  /// kéo phiếu về máy cầm tay thay vì xuống bếp. Chưa đọc được cấu hình máy chủ → coi như CÓ.
  static Future<bool> storeHasKitchenPrinter() async {
    try {
      final orch = PosPrintOrchestrator.instance;
      // refreshConfig trả false cả khi cửa hàng chưa có máy nào → xét thêm mốc tải thành công.
      final ok = await orch.refreshConfig();
      final at = orch.configFetchedAt;
      if (!ok &&
          (at == null ||
              DateTime.now().difference(at) > const Duration(minutes: 10))) {
        return true;
      }
      final kitchen = <PosStorePrinter>[
        ...orch.resolvePrinters(PosCloudDocumentTypes.kitchenSlip),
        ...orch.resolvePrinters(PosCloudDocumentTypes.kitchenVoid),
      ];
      if (kitchen.isEmpty) return false;
      final others = await PosPrintDeviceScope.excludeSenderLocals(kitchen);
      return others.isNotEmpty;
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.storeHasKitchenPrinter: $e');
      return true;
    }
  }

  /// Hồ sơ máy in trong đã nâng vai Phiếu chế biến một lần (bỏ vai thì không thêm lại).
  static Future<Set<String>> kitchenUpgradedIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kKitchenUpgraded);
      if (raw == null) return {};
      return (jsonDecode(raw) as List).map((e) => e.toString()).toSet();
    } catch (_) {
      return {};
    }
  }

  /// Máy cài từ bản cũ: máy in trong chỉ nhận Hóa đơn → nhận thêm Phiếu chế biến.
  Future<void> _upgradeBuiltinKitchenRoles({
    required List<PosLocalPrinterProfile> existing,
    required bool storeHasKitchenPrinter,
  }) async {
    try {
      final done = await kitchenUpgradedIds();
      final plan = planKitchenUpgrades(
        existing: existing,
        storeHasKitchenPrinter: storeHasKitchenPrinter,
        upgraded: done,
      );
      if (plan.isEmpty) return;
      final store = PosLocalPrintersStore.instance;
      for (final p in plan) {
        await store.upsert(p);
        done.add(p.id);
        NotificationOverlayManager().showInfo(
          title: 'Máy in trong nhận thêm phiếu bếp',
          message: '${p.name} nay in cả Phiếu chế biến vì cửa hàng chưa có máy in bếp riêng. '
              'Bỏ vai trò trong Thiết lập › Máy in nếu không cần.',
        );
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kKitchenUpgraded, jsonEncode(done.toList()));
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.upgradeKitchenRoles: $e');
    }
  }

  /// Hồ sơ cần nâng thêm vai Phiếu chế biến — hàm thuần để test.
  /// Chỉ nâng máy in TRONG (Sunmi / iMin), chỉ khi không còn chỗ nào khác in phiếu bếp,
  /// và chỉ một lần cho mỗi hồ sơ.
  static List<PosLocalPrinterProfile> planKitchenUpgrades({
    required List<PosLocalPrinterProfile> existing,
    required bool storeHasKitchenPrinter,
    Set<String> upgraded = const {},
  }) {
    if (storeHasKitchenPrinter) return const [];
    if (existing.any(_takesKitchen)) return const [];
    for (final p in existing) {
      final isBuiltin = p.connectionType == PosThermalConnectionType.sunmi ||
          p.connectionType == PosThermalConnectionType.imin;
      if (!isBuiltin ||
          !p.enabled ||
          p.isLabel ||
          upgraded.contains(p.id) ||
          !p.hasRole(PosLocalPrinterRoles.saleInvoice)) {
        continue;
      }
      // Một máy bếp là đủ — không nâng hai hồ sơ cùng lúc.
      return [
        p.copyWith(roles: {
          ...p.roles,
          PosLocalPrinterRoles.kitchenSlip,
          PosLocalPrinterRoles.kitchenVoid,
        }),
      ];
    }
    return const [];
  }

  static bool _takesKitchen(PosLocalPrinterProfile p) =>
      p.enabled &&
      !p.isLabel &&
      (p.hasRole(PosLocalPrinterRoles.kitchenSlip) ||
          p.hasRole(PosLocalPrinterRoles.kitchenVoid));

  static String _labelSize(PosLocalPrinterProfile p) =>
      p.labelTemplateId == 'roll_1_50x30' ? '50×30' : p.labelTemplateId;

  /// Máy USB đã cài nhưng không thấy ở cổng cũ (rút ra cắm cổng khác, đường dẫn đổi; máy
  /// không có serial) → khớp lại theo VID/PID trên toàn bộ máy USB đã cài (mỗi cổng chỉ thuộc
  /// 1 máy) và lưu cổng mới.
  static Future<PosUsbDevice?> resolveMovedUsb(String? savedRaw) async {
    final raw = (savedRaw ?? '').trim();
    if (raw.isEmpty) return null;
    final list = (await PosUsbPrinter.listDevices()).where((d) => d.canPrint && !d.isHid).toList();
    if (list.isEmpty) return null;
    final store = PosLocalPrintersStore.instance;
    final usb = (await store.loadAll())
        .where((p) =>
            p.connectionType == PosThermalConnectionType.usb &&
            (p.usbDeviceName ?? '').trim().isNotEmpty)
        .toList();
    final identity = PosLocalPrintersStore.usbIdentity(raw);
    final target = usb.where((p) => p.usbDeviceName!.trim() == raw).firstOrNull ??
        usb.where((p) => PosLocalPrintersStore.usbIdentity(p.usbDeviceName) == identity).firstOrNull;
    const adHoc = '_target';
    final profiles = [
      for (final p in usb) (id: p.id, savedRaw: p.usbDeviceName),
      if (target == null) (id: adHoc, savedRaw: raw),
    ];
    final hit = PosUsbPrinter.matchProfilesExclusive(profiles, list)[target?.id ?? adHoc];
    if (hit == null) return null;
    if (target != null && target.usbDeviceName != hit.savedRef) {
      debugPrint('USB: ${target.name} đổi cổng → ${hit.deviceName}');
      unawaited(store.upsert(target.copyWith(usbDeviceName: hit.savedRef)));
    }
    return hit;
  }

  /// Khóa bỏ qua cho máy: `sunmi` hoặc `vid:pid` (máy USB không serial đổi cổng vẫn cùng khóa).
  static String usbIgnoreKey(int vendorId, int productId) => '$vendorId:$productId';

  static Future<Set<String>> ignoredKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kIgnored);
      if (raw == null) return {};
      return (jsonDecode(raw) as List).map((e) => e.toString()).toSet();
    } catch (_) {
      return {};
    }
  }

  /// Người dùng xóa máy tự nhận → ghi nhớ để không thêm lại.
  static Future<void> rememberRemoved(PosLocalPrinterProfile p) async {
    String? key;
    if (p.connectionType == PosThermalConnectionType.sunmi) {
      key = sunmiIgnoreKey;
    } else if (p.connectionType == PosThermalConnectionType.imin) {
      key = iminIgnoreKey;
    } else if (p.connectionType == PosThermalConnectionType.usb) {
      final ref = PosUsbSavedRef.parse(p.usbDeviceName);
      final parts = (ref.stableId ?? '').split(':');
      final vid = parts.isNotEmpty ? int.tryParse(parts[0]) : null;
      final pid = parts.length > 1 ? int.tryParse(parts[1]) : null;
      if (vid != null && pid != null) key = usbIgnoreKey(vid, pid);
    }
    if (key == null) return;
    final prefs = await SharedPreferences.getInstance();
    final set = await ignoredKeys()..add(key);
    await prefs.setString(_kIgnored, jsonEncode(set.toList()));
  }

  /// Tên / model gợi ý máy in tem (TSPL): Xprinter XP-3xxB/4xxB/DT…, TSC, Zebra, Godex, «label».
  static bool looksLikeLabelPrinter(PosUsbDevice d) {
    final blob = '${d.manufacturerName ?? ''} ${d.productName ?? ''}'.toLowerCase();
    if (RegExp(r'\b(label|tspl|tsc|zebra|godex|barcode printer)\b').hasMatch(blob)) return true;
    // Xprinter tem: XP-365B, XP-420B, XP-460B, XP-470B, XP-DT108B, XP-D4601B.
    if (RegExp(r'xp-?(3\d\d|4\d\d|dt\d+|d\d{3,})b').hasMatch(blob)) return true;
    // Gprinter tem: GP-1324D, GP-3120TU, GP-9034T…
    if (RegExp(r'gp-?(1\d{3}d|3\d{3}tu?|9\d{3}t)').hasMatch(blob)) return true;
    return false;
  }

  /// Máy cần thêm mới — hàm thuần để test.
  static List<PosLocalPrinterProfile> planNewProfiles({
    required List<PosLocalPrinterProfile> existing,
    required List<PosUsbDevice> devices,
    required bool isSunmiDevice,
    required bool sunmiHasCutter,
    bool isIminDevice = false,
    String iminPaperSize = 'K80',
    /// Cửa hàng đã có máy in Phiếu chế biến khác → máy in trong chỉ nhận Hóa đơn.
    /// Mặc định true: chưa biết thì không giành vai của máy bếp.
    bool storeHasKitchenPrinter = true,
    required Set<String> ignored,
    required String Function() newId,
  }) {
    final out = <PosLocalPrinterProfile>[];
    bool hasInvoice(Iterable<PosLocalPrinterProfile> list) => list.any((p) =>
        p.enabled && !p.isLabel && p.hasRole(PosLocalPrinterRoles.saleInvoice));
    // Máy in trong (Sunmi / iMin) là máy in DUY NHẤT của thiết bị cầm tay: nhận luôn
    // Phiếu chế biến, nếu không cửa hàng một máy báo bếp xong chẳng in ra đâu cả.
    // Đã có chỗ in phiếu bếp — máy nhiệt nội bộ khác (bếp LAN / USB) hoặc máy in bếp của
    // cửa hàng qua Agent — thì KHÔNG giành: báo bếp ưu tiên máy nội bộ của thiết bị gửi,
    // giành vai là phiếu về máy cầm tay thay vì xuống bếp.
    final Set<String> builtinRoles = {
      PosLocalPrinterRoles.saleInvoice,
      if (!storeHasKitchenPrinter && !existing.any(_takesKitchen)) ...[
        PosLocalPrinterRoles.kitchenSlip,
        PosLocalPrinterRoles.kitchenVoid,
      ],
    };

    if (isSunmiDevice &&
        !ignored.contains(sunmiIgnoreKey) &&
        !existing.any((p) => p.connectionType == PosThermalConnectionType.sunmi) &&
        // Đã cài máy hóa đơn khác (USB/LAN/BT) → không giành vai trò.
        !hasInvoice(existing)) {
      out.add(PosLocalPrinterProfile(
        id: sunmiProfileId,
        name: 'Máy in Sunmi (máy này)',
        connectionType: PosThermalConnectionType.sunmi,
        printerBrand: PosThermalPrinterBrand.sunmi,
        paperSize: sunmiHasCutter ? 'K80' : 'K58',
        roles: builtinRoles,
      ));
    }

    if (isIminDevice &&
        !ignored.contains(iminIgnoreKey) &&
        !existing.any((p) => p.connectionType == PosThermalConnectionType.imin) &&
        // Đã cài máy hóa đơn khác (kể cả máy in trong qua USB theo cách cũ) → không giành vai trò.
        !hasInvoice(existing)) {
      out.add(PosLocalPrinterProfile(
        id: iminProfileId,
        name: 'Máy in iMin (máy này)',
        connectionType: PosThermalConnectionType.imin,
        printerBrand: PosThermalPrinterBrand.imin,
        paperSize: iminPaperSize,
        roles: builtinRoles,
      ));
    }

    final printable = devices
        .where((d) => d.canPrint && !d.isHid && d.vendorId != 0)
        // Máy iMin: máy in trong cũng hiện là thiết bị USB — đã có kiểu «Máy in iMin», không thêm trùng.
        .where((d) =>
            !isIminDevice ||
            !iminBuiltinUsbIds.contains(usbIgnoreKey(d.vendorId, d.productId)))
        .toList();
    if (printable.isEmpty) return out;
    final usbProfiles = [
      for (final p in existing)
        if (p.connectionType == PosThermalConnectionType.usb &&
            (p.usbDeviceName ?? '').trim().isNotEmpty)
          (id: p.id, savedRaw: p.usbDeviceName),
    ];
    final matched = PosUsbPrinter.matchProfilesExclusive(usbProfiles, printable);
    final used = {for (final d in matched.values) if (d != null) d.deviceName};
    // Máy đã cấu hình nhưng chưa khớp (đang rút / chờ khớp): giữ VID/PID của nó,
    // không tạo máy mới cùng model — tránh trùng khi cắm lại cổng khác.
    final pendingVp = <String>{};
    for (final p in usbProfiles) {
      if (matched[p.id] != null) continue;
      final parts = (PosUsbSavedRef.parse(p.savedRaw).stableId ?? '').split(':');
      if (parts.length >= 2) pendingVp.add('${parts[0]}:${parts[1]}');
    }

    // Máy nhiệt cắm USB = máy hóa đơn, trừ khi đã có máy hóa đơn USB đang cắm / Bluetooth trên
    // máy này. Máy LAN (thường là máy bếp) và máy USB cũ đã rút không giữ chỗ hóa đơn.
    var invoiceTaken = existing.any((p) =>
        p.enabled &&
        !p.isLabel &&
        p.hasRole(PosLocalPrinterRoles.saleInvoice) &&
        ((p.connectionType == PosThermalConnectionType.usb && matched[p.id] != null) ||
            p.connectionType == PosThermalConnectionType.bluetooth));
    for (final d in printable) {
      if (used.contains(d.deviceName)) continue;
      final vp = usbIgnoreKey(d.vendorId, d.productId);
      if (ignored.contains(vp) || pendingVp.contains(vp)) continue;
      final isLabel = looksLikeLabelPrinter(d);
      final brand = PosUsbLabels.brandLabel(
        vendorId: d.vendorId,
        productId: d.productId,
        manufacturer: d.manufacturerName,
        product: d.productName,
      );
      final brandEnum = PosUsbLabels.brandEnum(
            vendorId: d.vendorId,
            manufacturer: d.manufacturerName,
            product: d.productName,
          ) ??
          PosThermalPrinterBrand.generic;
      final Set<String> roles;
      if (isLabel) {
        roles = const {PosLocalPrinterRoles.barcodeLabel, PosLocalPrinterRoles.kitchenLabel};
      } else if (!invoiceTaken) {
        roles = const {PosLocalPrinterRoles.saleInvoice};
        invoiceTaken = true;
      } else {
        // Máy hóa đơn đã có → máy nhiệt thứ hai làm máy bếp.
        roles = const {PosLocalPrinterRoles.kitchenSlip, PosLocalPrinterRoles.kitchenVoid};
      }
      out.add(PosLocalPrinterProfile(
        id: newId(),
        name: '${isLabel ? 'Máy tem' : 'Máy in'} $brand (USB)',
        kind: isLabel ? PosLocalPrinterKind.label : PosLocalPrinterKind.receipt,
        connectionType: PosThermalConnectionType.usb,
        printerBrand: brandEnum,
        paperSize: 'K80',
        labelTemplateId: 'roll_1_50x30',
        usbDeviceName: d.savedRef,
        roles: roles,
      ));
      used.add(d.deviceName);
      pendingVp.add(vp);
    }
    return out;
  }
}
