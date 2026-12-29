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

/// Tự nhận máy in gắn trên thiết bị (không cần vào Thiết lập máy in). Chỉ cài khi THẤY máy in thật:
/// - Máy Sunmi: dịch vụ in báo có máy in trong ([PosPrinterTransport.sunmiBuiltinPrinterPresent]).
/// - Máy iMin: SDK iMin đọc được trạng thái máy in trong ([PosIminPrinter.builtinPresent]).
/// - USB: thiết bị đang cắm và đúng là máy in ([looksLikePrinter]) — điện thoại, USB 4G, cáp COM… bỏ qua.
/// Vai trò: máy nhiệt duy nhất nhận đủ Hóa đơn, Tổng kết, Báo kho, Báo bếp, Hủy bếp; việc nào đã có
/// máy khác nhận thì không giành ([receiptRolesFor]). Máy tem chỉ nhận in tem.
/// Cài lại app: lấy lại đúng máy đã lưu trên máy chủ, không ghi đè vai trò người dùng đã đặt.
/// Rút ra cắm cổng khác: khớp lại theo VID/PID, không tạo máy trùng.
/// Máy người dùng đã xóa không tự thêm lại ([_kIgnored]).
class PosPrinterAutoDetect {
  PosPrinterAutoDetect._();
  static final PosPrinterAutoDetect instance = PosPrinterAutoDetect._();

  static const _kIgnored = 'pos_printer_autodetect_ignored_v1';
  /// Hồ sơ đã được cho vai Phiếu chế biến (chỉ tự thêm một lần — người dùng bỏ thì thôi).
  static const _kKitchenUpgraded = 'pos_printer_builtin_kitchen_v1';
  /// Hồ sơ đã được cho vai Tổng kết + Báo kho (chỉ tự thêm một lần).
  static const _kReportUpgraded = 'pos_printer_auto_report_v1';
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
  Timer? _builtinRetry;
  int _builtinRetries = 0;

  /// Máy hãng có máy in trong nhưng lượt quét vừa rồi chưa thấy (dịch vụ in chưa chạy kịp).
  bool _builtinPending = false;

  /// Máy USB đã báo «chưa cài» trong phiên này — cắm lại / mở lại màn không báo lặp.
  final Set<String> _noticed = {};

  /// Gọi sau khi đăng nhập cửa hàng (máy Android / Windows). An toàn khi gọi nhiều lần.
  Future<void> start() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android && defaultTargetPlatform != TargetPlatform.windows)) {
      return;
    }
    _usbSub ??= PosUsbPrinter.deviceEvents.listen((e) {
      if (e['action'] == 'attached') {
        // Đợi Android liệt kê xong thiết bị mới.
        Future<void>.delayed(const Duration(milliseconds: 800), scan);
      }
    });
    await scan();
    _builtinRetries = 0;
    _scheduleBuiltinRetry();
  }

  /// Vừa cài app, dịch vụ in của hãng có thể chưa sẵn sàng → thử lại vài lần thay vì cài mò.
  void _scheduleBuiltinRetry() {
    _builtinRetry?.cancel();
    if (!_builtinPending || _builtinRetries >= 3) return;
    _builtinRetries++;
    _builtinRetry = Timer(const Duration(seconds: 20), () async {
      await scan();
      _scheduleBuiltinRetry();
    });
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
      final ignored = await ignoredKeys();
      bool has(PosThermalConnectionType t) => existing.any((p) => p.connectionType == t);
      final sunmiBrand = await PosPrinterTransport.isSunmiDevice();
      final wantSunmi = sunmiBrand &&
          !ignored.contains(sunmiIgnoreKey) &&
          !has(PosThermalConnectionType.sunmi);
      final sunmiReady = wantSunmi && await PosPrinterTransport.sunmiBuiltinPrinterPresent();
      final hasCutter = sunmiReady && await PosPrinterTransport.sunmiHasAutoCutter();
      final iminBrand = !sunmiBrand && await PosPrinterTransport.isIminDevice();
      final wantImin = iminBrand &&
          !ignored.contains(iminIgnoreKey) &&
          !has(PosThermalConnectionType.imin);
      final iminReady = wantImin && await PosIminPrinter.builtinPresent();
      final iminMm = iminReady ? await PosIminPrinter.paperWidthMm() : 80;
      _builtinPending = (wantSunmi && !sunmiReady) || (wantImin && !iminReady);
      final devices = await PosUsbPrinter.listDevices();
      final storeHasKitchen = await storeHasKitchenPrinter();
      var seq = 0;
      final plan = planNewProfiles(
        existing: existing,
        devices: devices,
        isSunmiDevice: sunmiBrand,
        sunmiPrinterReady: sunmiReady,
        sunmiHasCutter: hasCutter,
        isIminDevice: iminBrand,
        iminPrinterReady: iminReady,
        iminPaperSize: iminMm <= 58 ? 'K58' : 'K80',
        storeHasKitchenPrinter: storeHasKitchen,
        ignored: ignored,
        newId: () => 'auto_${DateTime.now().microsecondsSinceEpoch}_${seq++}',
        onSkipped: _noticeSkipped,
      );
      final added = <PosLocalPrinterProfile>[];
      final restored = <String>{};
      if (plan.isNotEmpty) {
        // App vừa cài lại: máy chủ còn giữ máy in này cùng vai trò người dùng đã đặt. Thêm mới sẽ
        // ghi đè bản đó về mặc định → lấy lại bản cũ.
        final saved = await store.serverPrintersToRestore();
        for (final p in plan) {
          final old = serverMatchFor(p, saved);
          final back = old == null ? null : await _restore(store, old, p);
          if (back != null) {
            restored.add(back.id);
            added.add(back);
          } else {
            added.add(await store.upsert(p));
          }
        }
        await _rememberRoles(added);
      }
      for (final p in added) {
        final roles = p.roles.map(PosLocalPrinterRoles.label).join(', ');
        NotificationOverlayManager().showInfo(
          title: restored.contains(p.id) ? 'Đã khôi phục máy in' : 'Đã nhận máy in',
          message: '${p.name} — ${p.isLabel ? 'máy in tem ${_labelSize(p)}' : 'khổ ${p.paperSize}'}. '
              'In: $roles. Đổi chức năng ở Thiết lập SBOX › Máy in.',
        );
      }
      await _upgradeRoles(
        existing: await store.loadAll(),
        storeHasKitchenPrinter: storeHasKitchen,
        restored: restored,
      );
      return added;
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.scan: $e');
      return const [];
    }
  }

  void _noticeSkipped(PosUsbDevice d) {
    // Chưa tải được danh sách máy in cửa hàng thì chưa biết bếp có máy hay chưa — lượt quét sau xét lại.
    if (PosPrintOrchestrator.instance.configFetchedAt == null) return;
    if (!_noticed.add(deviceKey(d))) return;
    NotificationOverlayManager().showInfo(
      title: d.isWindowsQueue ? 'Thấy máy in Windows mới' : 'Thấy máy in USB mới',
      message: '${PosUsbLabels.title(d)} — đã có máy in hóa đơn và máy in bếp nên chưa cài. '
          'Muốn dùng máy này, thêm ở Thiết lập SBOX › Máy in.',
    );
  }

  /// Bản ghi máy chủ của chính máy in sắp cài ([saved] đã lọc theo thiết bị này) — hàm thuần để test.
  static PosStorePrinter? serverMatchFor(
      PosLocalPrinterProfile p, List<PosStorePrinter> saved) {
    switch (p.connectionType) {
      case PosThermalConnectionType.sunmi:
        return saved.where((s) => s.isSunmi).firstOrNull;
      case PosThermalConnectionType.imin:
        return saved.where((s) => s.isImin).firstOrNull;
      case PosThermalConnectionType.usb:
        final id = PosLocalPrintersStore.usbIdentity(p.usbDeviceName);
        final usb = saved.where((s) => s.isUsb).toList();
        final exact = usb
            .where((s) => PosLocalPrintersStore.usbIdentity(s.usbDeviceName) == id)
            .firstOrNull;
        if (exact != null) return exact;
        // Vừa cài lại app chưa có quyền USB → chưa đọc được serial: so VID:PID, chỉ nhận khi
        // không nhầm được với máy cùng model khác.
        String vp(String v) => v.split(':').take(2).join(':');
        String sn(String v) => v.split(':').skip(2).join(':');
        final near = usb.where((s) {
          final o = PosLocalPrintersStore.usbIdentity(s.usbDeviceName);
          return vp(o) == vp(id) && (sn(o).isEmpty || sn(id).isEmpty);
        }).toList();
        return near.length == 1 ? near.first : null;
      default:
        return null;
    }
  }

  Future<PosLocalPrinterProfile?> _restore(PosLocalPrintersStore store,
      PosStorePrinter old, PosLocalPrinterProfile found) async {
    await store.restoreFromServer([old]);
    final back = (await store.loadAll())
        .where((x) => x.storePrinterId == old.id)
        .firstOrNull;
    if (back == null) return null;
    if (back.connectionType == PosThermalConnectionType.usb &&
        back.usbDeviceName != found.usbDeviceName) {
      return store.upsert(back.copyWith(usbDeviceName: found.usbDeviceName));
    }
    return back;
  }

  /// Cửa hàng đã có máy in Phiếu chế biến KHÁC máy in trong của thiết bị này? (máy bếp LAN /
  /// USB qua Print Agent, hoặc máy POS khác in hộ báo bếp).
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
      // Máy nội bộ của thiết bị KHÁC chưa chia sẻ thì phiếu gửi từ máy này không tới được (treo
      // «Chờ in») → không tính là đã có máy bếp. [resolvePrinters] đã đổi máy có chia sẻ sang bản cloud.
      return others.any((p) => !p.isDeviceLocal);
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.storeHasKitchenPrinter: $e');
      return true;
    }
  }

  static Future<Set<String>> _idSet(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null) return {};
      return (jsonDecode(raw) as List).map((e) => e.toString()).toSet();
    } catch (_) {
      return {};
    }
  }

  static Future<void> _addIds(String key, Iterable<String> ids) async {
    if (ids.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final set = await _idSet(key)
      ..addAll(ids);
    await prefs.setString(key, jsonEncode(set.toList()));
  }

  static bool _hasReport(PosLocalPrinterProfile p) =>
      p.hasRole(PosLocalPrinterRoles.endOfDay) || p.hasRole(PosLocalPrinterRoles.stockIssue);

  /// Máy vừa cài đã có vai nào thì coi như đã cho vai đó — người dùng bỏ đi sẽ không tự thêm lại.
  /// Bản khôi phục có Tổng kết / Báo kho là bản đã đủ vai hoặc người dùng tự chọn → giữ nguyên hẳn.
  static Future<void> _rememberRoles(List<PosLocalPrinterProfile> added) async {
    await _addIds(_kReportUpgraded, [for (final p in added) if (_hasReport(p)) p.id]);
    await _addIds(_kKitchenUpgraded, [for (final p in added) if (_takesKitchen(p)) p.id]);
  }

  /// Máy tự cài từ bản cũ chỉ nhận Hóa đơn → nhận thêm các việc chưa có máy nào in.
  Future<void> _upgradeRoles({
    required List<PosLocalPrinterProfile> existing,
    required bool storeHasKitchenPrinter,
    required Set<String> restored,
  }) async {
    try {
      final next = planRoleUpgrade(
        existing: existing,
        storeHasKitchenPrinter: storeHasKitchenPrinter,
        kitchenDone: await _idSet(_kKitchenUpgraded),
        reportDone: await _idSet(_kReportUpgraded),
        restored: restored,
      );
      if (next == null) return;
      final before = existing.firstWhere((p) => p.id == next.id).roles;
      await PosLocalPrintersStore.instance.upsert(next);
      await _rememberRoles([next]);
      final extra =
          next.roles.difference(before).map(PosLocalPrinterRoles.label).join(', ');
      NotificationOverlayManager().showInfo(
        title: 'Máy in nhận thêm chức năng',
        message: '${next.name} nay in thêm: $extra — vì chưa có máy in nào khác nhận. '
            'Bỏ chức năng ở Thiết lập SBOX › Máy in nếu không cần.',
      );
    } catch (e) {
      debugPrint('PosPrinterAutoDetect.upgradeRoles: $e');
    }
  }

  /// Hồ sơ cần thêm vai (null = không có) — hàm thuần để test.
  /// Chỉ xét máy hóa đơn do app tự cài (máy in trong, hoặc USB mã `auto_` / vừa khôi phục), mỗi nhóm
  /// vai chỉ thêm một lần, và chỉ thêm việc chưa máy nào nhận.
  static PosLocalPrinterProfile? planRoleUpgrade({
    required List<PosLocalPrinterProfile> existing,
    required bool storeHasKitchenPrinter,
    Set<String> kitchenDone = const {},
    Set<String> reportDone = const {},
    Set<String> restored = const {},
  }) {
    for (final p in existing) {
      final auto = _isBuiltin(p) ||
          (p.connectionType == PosThermalConnectionType.usb &&
              (p.id.startsWith('auto_') || restored.contains(p.id)));
      if (!auto || !p.enabled || p.isLabel || !p.hasRole(PosLocalPrinterRoles.saleInvoice)) {
        continue;
      }
      // Bản khôi phục đã có Tổng kết / Báo kho mà thiếu bếp = người dùng đã bỏ bếp.
      final keep = restored.contains(p.id) && _hasReport(p);
      final missing = receiptRolesFor(
        others: existing.where((x) => x.id != p.id),
        storeHasKitchenPrinter: storeHasKitchenPrinter,
      ).difference(p.roles);
      if (keep || kitchenDone.contains(p.id)) missing.removeAll(_kitchenRoles);
      if (keep || reportDone.contains(p.id) || _hasReport(p)) missing.removeAll(_reportRoles);
      if (missing.isEmpty) continue;
      return p.copyWith(roles: {...p.roles, ...missing});
    }
    return null;
  }

  static const _kitchenRoles = {
    PosLocalPrinterRoles.kitchenSlip,
    PosLocalPrinterRoles.kitchenVoid,
  };
  static const _reportRoles = {
    PosLocalPrinterRoles.endOfDay,
    PosLocalPrinterRoles.stockIssue,
  };

  /// Vai trò cho máy in hóa đơn: Hóa đơn + mọi việc chưa có máy nào ([others] = máy khác trên thiết
  /// bị này) nhận. Máy duy nhất → đủ 5 vai. Bếp đã có chỗ in riêng (máy nội bộ khác, hoặc máy bếp
  /// của cửa hàng) thì KHÔNG giành: báo bếp ưu tiên máy nội bộ của thiết bị gửi, giành vai là phiếu
  /// ra ở quầy thay vì xuống bếp.
  static Set<String> receiptRolesFor({
    required Iterable<PosLocalPrinterProfile> others,
    required bool storeHasKitchenPrinter,
  }) {
    bool taken(String role) => others.any((p) => p.enabled && !p.isLabel && p.hasRole(role));
    return {
      PosLocalPrinterRoles.saleInvoice,
      if (!taken(PosLocalPrinterRoles.endOfDay)) PosLocalPrinterRoles.endOfDay,
      if (!taken(PosLocalPrinterRoles.stockIssue)) PosLocalPrinterRoles.stockIssue,
      if (!storeHasKitchenPrinter && !others.any(_takesKitchen)) ..._kitchenRoles,
    };
  }

  static bool _isBuiltin(PosLocalPrinterProfile p) =>
      p.connectionType == PosThermalConnectionType.sunmi ||
      p.connectionType == PosThermalConnectionType.imin;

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

  /// Khóa nhận dạng máy: Android `vid:pid`; Windows «win:Tên máy in» (hàng đợi Windows không có VID/PID).
  static String deviceKey(PosUsbDevice d) =>
      d.isWindowsQueue ? d.stableId : usbIgnoreKey(d.vendorId, d.productId);

  /// [deviceKey] của máy đã lưu; null nếu không đọc được.
  static String? savedKey(String? savedRaw) {
    final sid = (PosUsbSavedRef.parse(savedRaw).stableId ?? '').trim();
    if (sid.startsWith('win:')) return sid;
    final parts = sid.split(':');
    if (parts.length < 2) return null;
    final vid = int.tryParse(parts[0]);
    final pid = int.tryParse(parts[1]);
    return vid == null || pid == null ? null : usbIgnoreKey(vid, pid);
  }

  static Future<Set<String>> ignoredKeys() => _idSet(_kIgnored);

  /// Người dùng xóa máy tự nhận → ghi nhớ để không thêm lại.
  static Future<void> rememberRemoved(PosLocalPrinterProfile p) async {
    String? key;
    if (p.connectionType == PosThermalConnectionType.sunmi) {
      key = sunmiIgnoreKey;
    } else if (p.connectionType == PosThermalConnectionType.imin) {
      key = iminIgnoreKey;
    } else if (p.connectionType == PosThermalConnectionType.usb) {
      key = savedKey(p.usbDeviceName);
    }
    if (key == null) return;
    await _addIds(_kIgnored, [key]);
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

  /// Thiết bị USB này đúng là máy in: có giao diện lớp máy in (class 7), hoặc máy dùng lớp riêng của
  /// hãng nhưng tên ghi rõ máy in. Không đoán theo VID — chip USB dùng chung (STMicro, Winbond…) có
  /// cả trên cân, cáp COM. Máy in không nhận ra được vẫn thêm tay trong Thiết lập › Máy in.
  static bool looksLikePrinter(PosUsbDevice d) {
    if (d.isWindowsQueue) return d.offlineReason == null && looksLikeWindowsReceiptPrinter(d);
    if (!d.canPrint || d.isHid || d.vendorId == 0) return false;
    if (d.isPrinterClass) return true;
    final blob = '${d.manufacturerName ?? ''} ${d.productName ?? ''}'.toLowerCase();
    return looksLikeLabelPrinter(d) ||
        RegExp(r'printer|printing|receipt|thermal|esc/?pos|xprinter|\bxp-?\w*\d|zywell|\bzy-?\d|'
                r'hprt|\btp-?80|rongta|\brp-?\d|gprinter|\bgp-?\w*\d|\bpos-?(58|80)|\btm-[a-z]|bixolon')
            .hasMatch(blob);
  }

  /// Windows: chỉ tự cài khi tên máy in / driver ghi rõ máy in nhiệt hoặc máy in tem. Không dò chữ «printer»
  /// như Android: máy in văn phòng (HP, Canon…) cũng nằm trong danh sách, nhận ESC/POS là ra hàng trang chữ rác.
  static bool looksLikeWindowsReceiptPrinter(PosUsbDevice d) {
    if (looksLikeLabelPrinter(d)) return true;
    final blob = '${d.manufacturerName ?? ''} ${d.productName ?? ''}'.toLowerCase();
    return RegExp(r'receipt|thermal|esc/?pos|xprinter|\bxp-?[a-z]?\d|zywell|\bzy-?\d|hprt|\btp-?80|rongta|'
            r'\brp-?(58|80|3\d\d)|gprinter|\bgp-?[a-z]?\d|\bpos-?(58|80)|\btm-[a-z]|bixolon|\bsrp-|\btsp\d|sunmi')
        .hasMatch(blob);
  }

  /// Máy in Windows trỏ tới IP của máy in LAN đã cài trong app: cùng một máy thật, thêm nữa là in đôi.
  static bool _sameAsLan(PosUsbDevice d, List<PosLocalPrinterProfile> existing) {
    final port = (d.port ?? '').trim().toLowerCase();
    if (!d.isWindowsQueue || port.isEmpty) return false;
    return existing.any((p) {
      final host = (p.lanHost ?? '').trim().toLowerCase();
      return p.connectionType == PosThermalConnectionType.lan &&
          host.isNotEmpty &&
          RegExp('(^|[^0-9a-z.])${RegExp.escape(host)}([^0-9a-z.]|\$)').hasMatch(port);
    });
  }

  /// Máy cần thêm mới — hàm thuần để test.
  static List<PosLocalPrinterProfile> planNewProfiles({
    required List<PosLocalPrinterProfile> existing,
    required List<PosUsbDevice> devices,
    required bool isSunmiDevice,
    /// Đã thấy máy in trong thật (không chỉ đúng hãng máy).
    bool sunmiPrinterReady = false,
    required bool sunmiHasCutter,
    bool isIminDevice = false,
    bool iminPrinterReady = false,
    String iminPaperSize = 'K80',
    /// Cửa hàng đã có máy in Phiếu chế biến khác → không tự nhận báo bếp.
    /// Mặc định true: chưa biết thì không giành vai của máy bếp.
    bool storeHasKitchenPrinter = true,
    required Set<String> ignored,
    required String Function() newId,
    /// Máy in USB thấy được nhưng không cài vì mọi việc đã có máy nhận.
    void Function(PosUsbDevice device)? onSkipped,
  }) {
    final out = <PosLocalPrinterProfile>[];
    bool isInvoice(PosLocalPrinterProfile p) =>
        p.enabled && !p.isLabel && p.hasRole(PosLocalPrinterRoles.saleInvoice);

    final builtinPresent = sunmiPrinterReady || iminPrinterReady || existing.any(_isBuiltin);
    final printable = devices
        .where(looksLikePrinter)
        .where((d) => !_sameAsLan(d, existing))
        // Máy in trong của Sunmi có thể hiện cả trên USB — đã có «Máy in Sunmi», không thêm trùng.
        .where((d) =>
            !isSunmiDevice ||
            !builtinPresent ||
            !PosUsbLabels.brandLabel(
              vendorId: d.vendorId,
              productId: d.productId,
              manufacturer: d.manufacturerName,
              product: d.productName,
            ).toLowerCase().contains('sunmi'))
        // Máy iMin: máy in trong cũng hiện là thiết bị USB — đã có kiểu «Máy in iMin», không thêm trùng.
        .where((d) =>
            !isIminDevice ||
            !iminBuiltinUsbIds.contains(usbIgnoreKey(d.vendorId, d.productId)))
        .toList();
    final usbProfiles = [
      for (final p in existing)
        if (p.connectionType == PosThermalConnectionType.usb &&
            (p.usbDeviceName ?? '').trim().isNotEmpty)
          (id: p.id, savedRaw: p.usbDeviceName),
    ];
    // Khớp máy ĐÃ cài với mọi thiết bị ghi được: máy người dùng tự thêm có thể không mang lớp máy in,
    // vẫn là máy đang cắm.
    final matched = PosUsbPrinter.matchProfilesExclusive(
      usbProfiles,
      devices.where((d) => d.canPrint && !d.isHid && (d.vendorId != 0 || d.isWindowsQueue)).toList(),
    );
    final used = {for (final d in matched.values) if (d != null) d.deviceName};
    // Máy đã cấu hình nhưng chưa khớp (đang rút / chờ khớp): giữ VID/PID của nó,
    // không tạo máy mới cùng model — tránh trùng khi cắm lại cổng khác.
    final pendingVp = <String>{};
    for (final p in usbProfiles) {
      if (matched[p.id] != null) continue;
      final key = savedKey(p.savedRaw);
      if (key != null) pendingVp.add(key);
    }

    final fresh = [
      for (final d in printable)
        if (!used.contains(d.deviceName) &&
            !ignored.contains(deviceKey(d)) &&
            !pendingVp.contains(deviceKey(d)))
          d,
    ];

    // Máy USB cũ đang rút không in được gì → không giữ chỗ việc nào của máy đang cắm.
    final active = [
      for (final p in existing)
        if (p.connectionType != PosThermalConnectionType.usb || matched[p.id] != null) p,
    ];

    // Máy in trong. Đã cài máy hóa đơn khác (USB / LAN / BT, kể cả đang rút) → không giành vai trò,
    // tránh mỗi đơn ra hai hóa đơn.
    PosLocalPrinterProfile? builtin;
    if (!existing.any(isInvoice)) {
      // Có thêm máy nhiệt USB → máy đó làm bếp; chỉ một máy → máy in trong nhận đủ.
      final usbTakesKitchen = fresh.any((d) => !looksLikeLabelPrinter(d));
      final roles = receiptRolesFor(
        others: active,
        storeHasKitchenPrinter: storeHasKitchenPrinter || usbTakesKitchen,
      );
      if (sunmiPrinterReady &&
          !ignored.contains(sunmiIgnoreKey) &&
          !existing.any((p) => p.connectionType == PosThermalConnectionType.sunmi)) {
        builtin = PosLocalPrinterProfile(
          id: sunmiProfileId,
          name: 'Máy in Sunmi (máy này)',
          connectionType: PosThermalConnectionType.sunmi,
          printerBrand: PosThermalPrinterBrand.sunmi,
          paperSize: sunmiHasCutter ? 'K80' : 'K58',
          roles: roles,
        );
      }
      if (iminPrinterReady &&
          !ignored.contains(iminIgnoreKey) &&
          !existing.any((p) => p.connectionType == PosThermalConnectionType.imin)) {
        builtin = PosLocalPrinterProfile(
          id: iminProfileId,
          name: 'Máy in iMin (máy này)',
          connectionType: PosThermalConnectionType.imin,
          printerBrand: PosThermalPrinterBrand.imin,
          paperSize: iminPaperSize,
          roles: roles,
        );
      }
    }
    if (builtin != null) out.add(builtin);

    // Máy nhiệt cắm USB = máy hóa đơn, trừ khi đã có máy in trong / USB đang cắm / Bluetooth nhận
    // hóa đơn trên máy này. Máy LAN (thường là máy bếp) và máy USB cũ đã rút không giữ chỗ hóa đơn.
    var invoiceTaken = builtin != null ||
        active.any((p) => isInvoice(p) && p.connectionType != PosThermalConnectionType.lan);
    for (final d in fresh) {
      final vp = deviceKey(d);
      // Hai cổng cùng VID/PID: chỉ cài một máy mỗi lượt.
      if (pendingVp.contains(vp)) continue;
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
        roles = receiptRolesFor(
          others: [...active, ...out],
          // Còn máy nhiệt USB khác cùng lượt → máy đó làm bếp.
          storeHasKitchenPrinter: storeHasKitchenPrinter ||
              fresh.any((x) =>
                  deviceKey(x) != vp &&
                  !pendingVp.contains(deviceKey(x)) &&
                  !looksLikeLabelPrinter(x)),
        );
        invoiceTaken = true;
      } else if (!storeHasKitchenPrinter &&
          ![...active, ...out].any((p) => _takesKitchen(p) && !_isBuiltin(p))) {
        // Máy hóa đơn đã có → máy nhiệt thứ hai làm máy bếp (luồng báo bếp ưu tiên máy ngoài hơn
        // máy in trong nên không in đôi).
        roles = _kitchenRoles;
      } else {
        onSkipped?.call(d);
        continue;
      }
      out.add(PosLocalPrinterProfile(
        id: newId(),
        name: d.isWindowsQueue
            ? '${isLabel ? 'Máy tem' : 'Máy in'} ${d.deviceName}'
            : '${isLabel ? 'Máy tem' : 'Máy in'} $brand (USB)',
        kind: isLabel ? PosLocalPrinterKind.label : PosLocalPrinterKind.receipt,
        connectionType: PosThermalConnectionType.usb,
        printerBrand: brandEnum,
        paperSize: d.isWindowsQueue && RegExp(r'58').hasMatch('${d.deviceName} ${d.manufacturerName ?? ''}')
            ? 'K58'
            : 'K80',
        labelTemplateId: 'roll_1_50x30',
        usbDeviceName: d.savedRef,
        roles: roles,
      ));
      pendingVp.add(vp);
    }
    return out;
  }
}
