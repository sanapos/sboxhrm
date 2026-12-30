import 'dart:async';

import '../../providers/permission_provider.dart';
import 'package:provider/provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/pos_store_printer.dart';
import '../../services/api_service.dart';
import '../../services/pos_product_printer_service.dart';
import '../../utils/pos_imin_printer.dart';
import '../../utils/pos_printer_transport.dart';
import '../../utils/pos_barcode_print.dart';
import '../../utils/pos_label_printer_service.dart';
import '../../utils/pos_label_printer_settings.dart';
import '../../utils/pos_kitchen_fanout.dart';
import '../../utils/pos_local_printers_store.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../utils/pos_sell_print_settings.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/pos_printer_readiness.dart';
import '../../utils/pos_thermal_printer_service.dart';
import '../../utils/pos_thermal_printer_settings.dart';
import '../../utils/pos_usb_printer.dart';
import '../../utils/pos_usb_labels.dart';
import '../../utils/pos_printer_hardware.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../utils/pos_lan_printer_netconfig.dart';
import '../../widgets/pos/pos_lan_printer_ip_dialog.dart';
import '../../widgets/pos/pos_lan_printer_scan_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'pos_product_printer_assignment_screen.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_action_fab.dart';
import '../../utils/pos_printer_auto_detect.dart';
/// Quản lý nhiều máy in nội bộ (nhiệt + tem) trên thiết bị này.
/// Windows: máy in đã cài trong Windows (USB, LAN, COM… — in RAW qua hàng đợi).
bool get _isWindows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

class PosLocalPrintersScreen extends StatefulWidget {
  const PosLocalPrintersScreen({super.key, this.embedded = false});

  /// Nằm trong tab «Trên máy này» của Thiết lập SBOX › Máy in: khung ngoài đã có tiêu đề.
  final bool embedded;

  @override
  State<PosLocalPrintersScreen> createState() => _PosLocalPrintersScreenState();
}

class _PosLocalPrintersScreenState extends State<PosLocalPrintersScreen> {
  final _store = PosLocalPrintersStore.instance;
  final _api = ApiService();
  List<PosLocalPrinterProfile> _items = [];
  /// Máy cửa hàng nhận Phiếu chế biến nhưng không cài trên máy này (in qua Agent máy khác).
  List<PosStorePrinter> _kitchenElsewhere = const [];

  /// Cửa hàng chỉ có máy bếp gắn riêng ở thiết bị khác, chưa chia sẻ → phiếu từ máy này không in được.
  bool _kitchenNotShared = false;

  /// Cửa hàng đã có máy bếp dùng chung? Chưa đọc được cấu hình thì coi như có (không giành phiếu bếp).
  bool _storeHasKitchen = true;
  bool _loading = true;
  bool _syncing = false;
  final Map<String, PosPrinterLinkStatus> _linkStatus = {};

  /// IP → máy in LAN đã lưu đang để DHCP (dò UDP khi mở màn) — IP có thể nhảy.
  final Map<String, PosLanNetDevice> _dhcpLan = {};
  Timer? _probeTimer;
  StreamSubscription<Map<String, dynamic>>? _usbEventSub;

  @override
  void initState() {
    super.initState();
    _reload();
    _probeTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && !_loading) unawaited(_refreshLinkStatus());
    });
    if (!kIsWeb && PosUsbPrinter.isSupported) {
      _usbEventSub = PosUsbPrinter.deviceEvents.listen((e) {
        if (mounted && !_loading) unawaited(_refreshLinkStatus());
        if (e['action'] == 'attached') unawaited(_autoDetect());
      });
    }
    unawaited(_autoDetect());
  }

  /// Máy USB vừa cắm / Sunmi chưa cài → tự thêm rồi hiện ngay trong danh sách.
  Future<void> _autoDetect() async {
    if (kIsWeb) return;
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final added = await PosPrinterAutoDetect.instance.scan();
    if (added.isNotEmpty && mounted) await _reload();
  }

  @override
  void dispose() {
    _probeTimer?.cancel();
    unawaited(_usbEventSub?.cancel() ?? Future<void>.value());
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final list = await _store.loadAll();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
    unawaited(_refreshLinkStatus());
    unawaited(_loadKitchenElsewhere(list));
    unawaited(_loadStockSlipUse());
    unawaited(_checkDhcp());
    if (list.isEmpty && !_restoreOffered) {
      _restoreOffered = true;
      unawaited(_offerRestoreFromServer());
    }
  }

  bool _restoreOffered = false;

  /// Máy này hoặc cửa hàng có dùng phiếu xuất kho. Không dùng (quán cafe…) thì khỏi nhắc «chưa có máy nhận Báo kho»:
  /// trước lời nhắc này hiện ở mọi cửa hàng.
  bool _usesStockSlip = false;

  Future<void> _loadStockSlipUse() async {
    var uses = (await PosSellPrintSettings.load()).warehousePrintMode != PosWarehousePrintMode.off;
    if (!uses) uses = (await PosSellSettingsHelper(ApiService()).load()).settings?.warehouseSlipEnabled ?? false;
    if (mounted && uses != _usesStockSlip) setState(() => _usesStockSlip = uses);
  }

  /// Máy này chưa có máy nhận Báo bếp → liệt kê máy cửa hàng đang nhận Phiếu chế biến.
  /// Trước danh sách trống mà phiếu vẫn ra máy LAN của thiết bị khác — không biết máy nào đang nhận.
  Future<void> _loadKitchenElsewhere(List<PosLocalPrinterProfile> list) async {
    final hasLocalKitchen = list.any((p) =>
        p.enabled &&
        !p.isLabel &&
        (p.roles.contains(PosLocalPrinterRoles.kitchenSlip) ||
            p.roles.contains(PosLocalPrinterRoles.kitchenVoid)));
    if (hasLocalKitchen) {
      if (mounted && (_kitchenElsewhere.isNotEmpty || _kitchenNotShared)) {
        setState(() {
          _kitchenElsewhere = const [];
          _kitchenNotShared = false;
        });
      }
      return;
    }
    try {
      await PosPrintOrchestrator.instance.refreshConfig();
    } catch (_) {
      return;
    }
    final installed = list.map((p) => p.storePrinterId).whereType<String>().toSet();
    final found = PosPrintOrchestrator.instance.printers
        .where((p) =>
            p.isActive &&
            !p.isLabelPrinter &&
            !installed.contains(p.id) &&
            (p.documentTypes.contains(PosCloudDocumentTypes.kitchenSlip) ||
                p.documentTypes.contains(PosCloudDocumentTypes.kitchenVoid)))
        .toList();
    if (!mounted) return;
    // Máy nội bộ của thiết bị khác không nhận được phiếu gửi từ đây — trước đây liệt kê cả chục máy như thể có nhận.
    final shared = found.where((p) => !p.isDeviceLocal).toList();
    setState(() {
      _kitchenElsewhere = shared;
      _storeHasKitchen = shared.isNotEmpty || found.any(
          (p) => !PosPrintOrchestrator.instance.preferCloudAgentPrinter(p).isDeviceLocal);
      _kitchenNotShared = found.isNotEmpty && !_storeHasKitchen;
    });
  }

  /// App cài lại / xóa dữ liệu: danh sách trống nhưng server còn máy in nội bộ của máy này
  /// → hỏi khôi phục (giữ đúng máy trên server, không thêm máy trùng).
  Future<void> _offerRestoreFromServer() async {
    final found = await _store.serverPrintersToRestore();
    if (found.isEmpty || !mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Khôi phục máy in đã cài?')),
        content: Text([
          tr('Máy này từng cài ${found.length} máy in, thông tin còn lưu trên máy chủ:'),
          for (final p in found) '• ${p.name}',
          '',
          tr('Khôi phục để dùng lại, khỏi phải thêm từ đầu.'),
        ].join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Để sau')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Khôi phục')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final n = await _store.restoreFromServer(found);
    await PosPrintOrchestrator.instance.invalidateCache();
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã khôi phục máy in',
      message: tr('$n máy in trên máy này'),
    );
    await _reload();
  }

  /// Máy in LAN mất kết nối vì router cấp IP mới: quét mạng, chọn IP, lưu (máy cloud cùng cổng tự sửa theo).
  Future<void> _relocateLanPrinter(PosLocalPrinterProfile p) async {
    final hit = await showPosLanPrinterScanSheet(context);
    if (hit == null || !mounted) return;
    final old = '${p.lanHost ?? ''}:${p.lanPort}';
    final now = '${hit.host}:${hit.port}';
    if (old == now) {
      NotificationOverlayManager().showWarning(
        title: 'Vẫn IP cũ',
        message: tr('$now — máy in vẫn ở IP này; kiểm tra nguồn / dây mạng máy in'),
      );
      return;
    }
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đổi IP «${p.name}»?')),
        content: Text(tr(
          '$old → $now\n'
          'Nên đặt IP cố định cho máy in trên router (giữ IP theo MAC) để không phải sửa lại.',
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Đổi IP'))),
        ],
      ),
    );
    if (yes != true) return;
    await _store.upsert(p.copyWith(
      name: posPrinterNameForHost(p.name, p.lanHost, hit.host),
      lanHost: hit.host,
      lanPort: hit.port,
    ));
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã đổi IP máy in',
      message: '${p.name}: $now',
    );
    await _reload();
  }

  /// Máy in LAN đã lưu đang để DHCP: router có thể cấp IP khác → app mất máy in. Hiện cảnh báo + nút đặt IP tĩnh.
  Future<void> _checkDhcp() async {
    if (kIsWeb) return;
    final hosts = {
      for (final p in _items)
        if (p.connectionType == PosThermalConnectionType.lan && (p.lanHost ?? '').isNotEmpty) p.lanHost!,
    };
    if (hosts.isEmpty) return;
    final list = await PosLanNetConfig.discover();
    if (!mounted) return;
    setState(() {
      _dhcpLan
        ..clear()
        ..addEntries(list
            .where((d) => d.dhcp == true && d.canSetIp && hosts.contains(d.ip))
            .map((d) => MapEntry(d.ip, d)));
    });
  }

  Future<void> _makeStatic(PosLocalPrinterProfile p) async {
    final host = p.lanHost ?? '';
    if (host.isEmpty) return;
    final hit = await runPosLanPrinterMakeStatic(context, host, device: _dhcpLan[host]);
    if (hit == null || !mounted) return;
    await _store.upsert(p.copyWith(
      name: posPrinterNameForHost(p.name, p.lanHost, hit.host),
      lanHost: hit.host,
      lanPort: hit.port,
    ));
    await PosPrintOrchestrator.instance.invalidateCache();
    _dhcpLan.remove(host);
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã đặt IP tĩnh',
      message: tr('${p.name}: ${hit.host}:${hit.port} — IP không còn nhảy'),
    );
    await _reload();
  }

  Future<void> _refreshLinkStatus() async {
    if (kIsWeb || !mounted || _items.isEmpty) return;
    final usbList = await PosPrinterReadiness.listUsbDevices();
    final usbProfiles = _items
        .where((p) =>
            p.enabled && p.connectionType == PosThermalConnectionType.usb)
        .map((p) => (id: p.id, savedRaw: p.usbDeviceName))
        .toList();
    final usbMatched =
        PosUsbPrinter.matchProfilesExclusive(usbProfiles, usbList);

    final next = <String, PosPrinterLinkStatus>{};
    for (final p in _items) {
      final matched = p.connectionType == PosThermalConnectionType.usb
          ? usbMatched[p.id]
          : null;
      final status = await PosPrinterReadiness.probeLocal(
        p,
        usbList: usbList,
        matchedUsb: matched,
        useMatchedUsbOnly:
            p.connectionType == PosThermalConnectionType.usb,
      );
      next[p.id] = status;
      final sid = (p.storePrinterId ?? '').trim();
      if (sid.isEmpty) continue;
      if (status == PosPrinterLinkStatus.ready) {
        unawaited(_api.reportPosPrinterHealth(sid, status: 'Online'));
      } else if (status == PosPrinterLinkStatus.lost) {
        unawaited(_api.reportPosPrinterHealth(
          sid,
          status: 'Offline',
          errorMessage: 'Mất kết nối nội bộ',
        ));
      }
    }
    if (!mounted) return;
    setState(() {
      _linkStatus
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _syncAll() async {
    setState(() => _syncing = true);
    await _store.syncAll();
    await PosProductPrinterService.instance.invalidate();
    await _reload();
    if (!mounted) return;
    setState(() => _syncing = false);
    NotificationOverlayManager().showSuccess(
      title: 'Đã đồng bộ',
      message: tr('Máy in trên máy này đã có trong danh sách gán món của cả cửa hàng'),
    );
  }

  Future<void> _edit([PosLocalPrinterProfile? existing]) async {
    final isNew = existing == null;
    final result = await showModalBottomSheet<PosLocalPrinterProfile>(
      context: context,
      isScrollControlled: true,
      useSafeArea: false,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (_) => _LocalPrinterEditorSheet(
        initial: existing,
        newReceiptRoles: PosPrinterAutoDetect.receiptRolesFor(
          others: _items,
          storeHasKitchenPrinter: _storeHasKitchen,
        ),
        hasSunmiProfile: _items.any(
            (p) => p.connectionType == PosThermalConnectionType.sunmi),
        hasIminProfile: _items.any(
            (p) => p.connectionType == PosThermalConnectionType.imin),
      ),
    );
    if (result == null) return;
    var replaceInvoice = true;
    final wantsInvoice = result.enabled &&
        result.shareRoles.contains(PosLocalPrinterRoles.shareInvoice);
    final hadInvoice = existing != null &&
        existing.enabled &&
        existing.shareRoles.contains(PosLocalPrinterRoles.shareInvoice);
    if (wantsInvoice && !hadInvoice) {
      final holders = _store.sharedInvoiceHolders(result);
      if (holders.isNotEmpty && mounted) {
        final names = holders.map((p) => '«${p.name}»').join(', ');
        final replace = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Đã có máy in hóa đơn dùng chung')),
            content: Text(
              tr('$names đang in hóa đơn cho các máy khác. Thay bằng «${result.name}»?'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Giữ cả hai')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Thay máy cũ')),
              ),
            ],
          ),
        );
        // Bấm ra ngoài hộp = «Giữ cả hai» — trước đây bỏ luôn mọi chỉnh sửa vừa nhập.
        replaceInvoice = replace ?? false;
      }
    }
    final saved = await _store.upsert(result,
        syncServer: true, replaceSharedInvoice: replaceInvoice);
    final share = _store.lastShareResult;
    if (share != null && mounted) {
      if (!share.ok) {
        NotificationOverlayManager().showError(
          title: 'Chưa bật in hộ máy khác',
          message: tr(share.message ?? ''),
        );
      } else if (share.stopped) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã thôi in hộ',
          message: tr('«${saved.name}» chỉ in cho máy này.'),
        );
      } else {
        final replaced = share.replacedPrinters.isEmpty
            ? ''
            : '\n${tr('Thay máy hóa đơn cũ')}: ${share.replacedPrinters.join(', ')}';
        NotificationOverlayManager().showSuccess(
          title: 'Đã bật in hộ máy khác',
          message: '${tr('Các máy khác in qua «${saved.name}».')}$replaced',
        );
      }
    }
    await PosProductPrinterService.instance.invalidate();
    await PosPrintOrchestrator.instance.invalidateCache();
    await _reload();
    if (!mounted) return;
    if (!isNew) return;

    final testNow = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('In thử máy vừa thêm?')),
        content: Text(
          tr('Gửi trang in thử tới «${saved.name}» để kiểm tra kết nối ngay.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Để sau')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('In thử')),
          ),
        ],
      ),
    );
    if (testNow == true && mounted) await _testProfile(saved);
  }

  Future<void> _testProfile(PosLocalPrinterProfile p) async {
    NotificationOverlayManager().show(
      title: 'Đang in thử…',
      message: p.name,
      duration: const Duration(seconds: 2),
    );
    final ok = p.isLabel
        ? await PosLabelPrinterService.testPrint(
            p.toLabelSettings().copyWith(enabled: true),
          )
        : await PosThermalPrinterService.testPrint(
            p.toThermalSettings().copyWith(enabled: true),
          );
    final problem = p.isLabel
        ? null
        : await PosThermalPrinterService.testPrintProblem(p.toThermalSettings(), sent: ok);
    if (!mounted) return;
    if (ok && problem != null) {
      setState(() => _linkStatus[p.id] = PosPrinterLinkStatus.lost);
      NotificationOverlayManager().showWarning(
        title: 'In thử',
        message: tr(problem),
        duration: const Duration(seconds: 8),
      );
    } else if (ok) {
      setState(() => _linkStatus[p.id] = PosPrinterLinkStatus.ready);
      final sid = (p.storePrinterId ?? '').trim();
      if (sid.isNotEmpty) {
        unawaited(_api.reportPosPrinterHealth(sid, status: 'Online'));
      }
      NotificationOverlayManager().showSuccess(
        title: 'Đã in thử',
        message: trLabel(p.name),
      );
    } else {
      setState(() => _linkStatus[p.id] = PosPrinterLinkStatus.lost);
      final sid = (p.storePrinterId ?? '').trim();
      if (sid.isNotEmpty) {
        unawaited(_api.reportPosPrinterHealth(
          sid,
          status: 'Offline',
          errorMessage: 'In thử thất bại',
        ));
      }
      NotificationOverlayManager().showError(
        title: 'In thử thất bại',
        message: tr(problem ??
            'Kiểm tra kết nối «${p.name}» (${p.connectionType.label})'),
      );
    }
  }

  Future<void> _delete(PosLocalPrinterProfile p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa máy in này?')),
        content: Text(trLabel(p.name)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Xóa'))),
        ],
      ),
    );
    if (ok != true) return;
    await _store.remove(p.id, syncServer: true);
    await PosProductPrinterService.instance.invalidate();
    await PosPrintOrchestrator.instance.invalidateCache();
    await _reload();
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã xóa',
      message: trLabel(p.name),
    );
  }

  Future<void> _assignProducts(PosLocalPrinterProfile p) async {
    // Luôn sync lại: storePrinterId cũ có thể trỏ máy Agent / đã xóa / sai cửa hàng
    // → API gán trả «Máy in không hợp lệ».
    final profile = await _store.ensureServerPrinter(p);
    final id = profile?.storePrinterId?.trim();
    if (profile == null || id == null || id.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Chưa đồng bộ máy in',
        message: tr(
          'Máy in «${p.name}» chưa lưu được lên máy chủ. '
          'Kiểm tra mạng rồi bấm Đồng bộ.',
        ),
      );
      return;
    }
    if (!mounted) return;
    await _reload();

    // Máy nội bộ: gán danh sách trên máy này — không remap sang twin Agent
    // (twin chung cửa hàng sẽ hiện món máy khác đã gán).
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PosPrinterManageProductsScreen(
          printerId: id,
          printerName: profile.name,
          isLabel: profile.isLabel,
          purpose: purposeFromRoles(profile.roles),
        ),
      ),
    );
    await PosProductPrinterService.instance.invalidate();
  }

  void _showViewOnly() {
    NotificationOverlayManager().show(
      title: 'Chỉ xem',
      message: tr('Chỉ chủ cửa hàng / quản lý (quyền Sửa «Máy in») được thêm, sửa, xóa máy in.'),
      duration: const Duration(seconds: 3),
    );
  }

  /// Mẹo nối máy in, gập sẵn ở cuối trang (trước nằm đầu trang, che nửa màn điện thoại trước danh sách máy in).
  Widget _helpCard() => Card(
        color: SboxColors.brand50,
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          shape: const Border(),
          collapsedShape: const Border(),
          leading: const Icon(Icons.help_outline_rounded, color: SboxColors.brand700),
          title: Text(tr('Mẹo nối máy in'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          subtitle: Text(tr('Chữ tiếng Việt bị lỗi, in thêm bill, dùng chung cho máy khác'), style: const TextStyle(fontSize: 12.5)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr('• Máy in ở đây chỉ in cho chính máy này (Bluetooth / LAN / USB / Sunmi), không qua thiết bị khác.\n• Bật vai trò «Hóa đơn» trên máy nhiệt: khi thanh toán, máy này in ngay; máy khác của cửa hàng cũng bật «Hóa đơn» thì in thêm 1 bill ở máy đó.\n• Máy in nhiệt: hóa đơn, báo bếp, báo kho… · Máy tem: tem mã vạch / tem bếp.\n• Chữ tiếng Việt lỗi: Hãng = Xprinter/Zywell + Chế độ chữ = «In ảnh» hoặc «Tự động» (không dùng UTF-8 thuần trên XP-80C).\n• Máy in dùng chung cho web và các máy khác: thêm ở Thiết lập SBOX › Máy in › Máy in cloud.'),
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    // Thêm / sửa / xóa / vai trò / gán món: quyền Sửa «Máy in» — nhân viên order chỉ in thử, tìm lại IP.
    // Cấu hình lưu trên máy nên server không chặn được, phải chặn ở đây.
    final canEditPrinters = context.watch<PermissionProvider>().canEdit('PosPrinters');
    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: widget.embedded ? null : AppBar(
        title: Text(tr('Máy in trên máy này')),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: tr('Quay lại'),
          onPressed: () => Navigator.maybePop(context),
        ),
      ),
      // Thao tác phụ gom vào nút nổi có chữ (trước là 4 biểu tượng không chữ trên thanh tiêu đề).
      floatingActionButton: SboxActionFab(actions: [
        if (canEditPrinters)
          SboxFabAction(icon: Icons.add, label: 'Thêm máy in', onTap: () => _edit()),
        SboxFabAction(
          icon: Icons.wifi_tethering,
          label: 'Kiểm tra kết nối',
          onTap: _loading ? null : () => unawaited(_refreshLinkStatus()),
        ),
        if (canEditPrinters)
          SboxFabAction(
            icon: Icons.link,
            label: 'Gán sản phẩm (mọi máy)',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PosProductPrinterAssignmentScreen()),
            ),
          ),
        if (canEditPrinters)
          SboxFabAction(
            icon: Icons.cloud_upload_outlined,
            label: 'Đồng bộ lên máy chủ',
            busy: _syncing,
            onTap: _syncAll,
          ),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              // Đáy chừa chỗ nút nổi — thẻ máy cuối (⋮, Gán sản phẩm) không bị che.
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
              children: [
                if (_usesStockSlip &&
                    _items.isNotEmpty &&
                    !_items.any((p) =>
                        p.enabled &&
                        !p.isLabel &&
                        p.roles.contains(PosLocalPrinterRoles.stockIssue))) ...[
                  const SizedBox(height: 8),
                  Card(
                    color: SboxColors.warningSoft,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.warning_amber_rounded,
                              color: Color(0xFFC2410C), size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              tr('Chưa máy in nào nhận phiếu xuất kho nên bấm «Báo kho» sẽ không in. Mở một máy in nhiệt bên dưới › Sửa › bật «Báo kho / xuất kho».'),
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.35,
                                color: Color(0xFF9A3412),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (_kitchenElsewhere.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Card(
                    color: SboxColors.warningSoft,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.soup_kitchen_outlined, color: Color(0xFFC2410C), size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              [
                                tr('Máy này chưa có máy in Báo bếp. Phiếu chế biến của cửa hàng đang gửi tới:'),
                                for (final p in _kitchenElsewhere)
                                  '• ${p.name}${p.isLan && (p.lanHost ?? '').trim().isNotEmpty ? ' (LAN ${p.lanHost!.trim()})' : ''}${tr(p.isOnline ? ' — đang nhận in' : ' — chưa có thiết bị nào nhận in')}',
                                tr('Máy in này cắm ở thiết bị khác, chỉ in được khi thiết bị đó đang mở SBOX và chia sẻ máy in. Muốn in thẳng từ máy này: thêm máy in nhiệt và bật vai trò Báo bếp.'),
                              ].join('\n'),
                              style: const TextStyle(fontSize: 13, height: 1.35, color: Color(0xFF9A3412)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (_kitchenNotShared) ...[
                  const SizedBox(height: 8),
                  Card(
                    color: SboxColors.warningSoft,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.soup_kitchen_outlined, color: Color(0xFFC2410C), size: 22),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              tr(kitchenNoSharedPrinterMessage),
                              style: const TextStyle(fontSize: 13, height: 1.35, color: Color(0xFF9A3412)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                if (_items.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(children: [
                      Text(
                        tr(canEditPrinters
                            ? 'Chưa có máy in nào trên máy này.\nBấm «Thêm máy in» rồi chọn Máy in nhiệt hoặc Máy in tem.'
                            : 'Chưa có máy in trên máy này. Tài khoản của bạn không có quyền thêm máy in.'),
                        textAlign: TextAlign.center,
                      ),
                      if (canEditPrinters) ...[
                        const SizedBox(height: 14),
                        FilledButton.icon(
                          onPressed: () => _edit(),
                          icon: const Icon(Icons.add, size: 18),
                          label: Text(tr('Thêm máy in')),
                        ),
                      ],
                    ]),
                  )
                else
                  ..._items.map((p) {
                    final roles =
                        p.roles.map(PosLocalPrinterRoles.label).join(' · ');
                    final canAssign = canEditPrinters &&
                        PosLocalPrinterRoles.needsProductAssignment(p.roles);
                    final link = _linkStatus[p.id] ??
                        PosPrinterLinkStatus.unknown;
                    final ready = link == PosPrinterLinkStatus.ready;
                    final lost = link == PosPrinterLinkStatus.lost;
                    final statusColor = !p.enabled
                        ? SboxColors.slate500
                        : ready
                            ? SboxColors.okSwatch
                            : lost
                                ? Colors.red
                                : SboxColors.slate500;
                    final statusText = !p.enabled
                        ? 'Tắt'
                        : PosPrinterReadiness.labelVi(link);
                    final avatarBg = ready
                        ? SboxColors.successSoft
                        : lost
                            ? SboxColors.dangerSoft
                            : (p.enabled
                                ? PosTheme.kiotBlue.withOpacity(0.12)
                                : SboxColors.slate200);
                    final avatarFg = ready
                        ? SboxColors.payHover
                        : lost
                            ? SboxColors.dangerText
                            : (p.enabled ? PosTheme.kiotBlue : SboxColors.slate500);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Card(
                        child: Column(
                          children: [
                            ListTile(
                              leading: CircleAvatar(
                                backgroundColor: avatarBg,
                                child: Icon(
                                  p.isLabel
                                      ? Icons.label_outline
                                      : Icons.receipt_long,
                                  color: avatarFg,
                                ),
                              ),
                              title: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      trLabel(p.name),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                  Icon(Icons.circle,
                                      size: 10, color: statusColor),
                                  const SizedBox(width: 6),
                                  Text(
                                    tr(statusText),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: statusColor,
                                    ),
                                  ),
                                ],
                              ),
                              subtitle: Text(
                                tr('${p.kind.labelVi} · ${p.enabled ? 'Bật' : 'Tắt'} · ${p.connectionType.label}\n$roles') +
                                    (p.enabled && p.isShared
                                        ? '\n${tr('Đang in hộ máy khác')}: ${p.shareRoles.map((r) => tr(PosLocalPrinterRoles.label(r))).join(' · ')}'
                                        : ''),
                                style: const TextStyle(fontSize: 12),
                              ),
                              isThreeLine: true,
                              trailing: PopupMenuButton<String>(
                                onSelected: (v) {
                                  if (v == 'relocate') unawaited(_relocateLanPrinter(p));
                                  if (v == 'static') unawaited(_makeStatic(p));
                                  if (v == 'test') _testProfile(p);
                                  if (v == 'edit') _edit(p);
                                  if (v == 'assign') _assignProducts(p);
                                  if (v == 'delete') _delete(p);
                                },
                                itemBuilder: (_) => [
                                  PopupMenuItem(
                                      value: 'test',
                                      child: Text(tr('In thử'))),
                                  if (p.connectionType == PosThermalConnectionType.lan)
                                    PopupMenuItem(
                                      value: 'relocate',
                                      child: Text(tr('Tìm lại IP (máy in đổi IP)')),
                                    ),
                                  if (p.connectionType == PosThermalConnectionType.lan)
                                    PopupMenuItem(
                                      value: 'static',
                                      child: Text(tr('Đặt IP tĩnh (chống nhảy IP)')),
                                    ),
                                  if (canEditPrinters)
                                    PopupMenuItem(
                                        value: 'edit', child: Text(tr('Sửa'))),
                                  if (canAssign)
                                    PopupMenuItem(
                                      value: 'assign',
                                      child: Text(tr('Gán sản phẩm')),
                                    ),
                                  if (canEditPrinters)
                                    PopupMenuItem(
                                        value: 'delete', child: Text(tr('Xóa'))),
                                ],
                              ),
                              onTap: canEditPrinters ? () => _edit(p) : _showViewOnly,
                            ),
                            if (!lost &&
                                p.connectionType == PosThermalConnectionType.lan &&
                                _dhcpLan.containsKey(p.lanHost))
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        tr('Máy in đang để DHCP — router có thể đổi IP, app sẽ mất máy in.'),
                                        style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
                                      ),
                                    ),
                                    TextButton.icon(
                                      onPressed: () => unawaited(_makeStatic(p)),
                                      icon: const Icon(Icons.push_pin_outlined, size: 18),
                                      label: Text(tr('Đặt IP tĩnh')),
                                    ),
                                  ],
                                ),
                              ),
                            if (lost &&
                                p.enabled &&
                                p.connectionType == PosThermalConnectionType.lan)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        tr('Không kết nối ${p.lanHost}:${p.lanPort} — router có thể đã đổi IP máy in.'),
                                        style: const TextStyle(fontSize: 12, color: SboxColors.dangerText),
                                      ),
                                    ),
                                    TextButton.icon(
                                      onPressed: () => unawaited(_relocateLanPrinter(p)),
                                      icon: const Icon(Icons.search, size: 18),
                                      label: Text(tr('Tìm lại IP')),
                                    ),
                                  ],
                                ),
                              ),
                            if (canAssign)
                              Align(
                                alignment: Alignment.centerRight,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                                  child: TextButton.icon(
                                    onPressed: () => _assignProducts(p),
                                    icon: const Icon(Icons.link, size: 18),
                                    label: Text(tr('Gán sản phẩm')),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  }),
                const SizedBox(height: 8),
                // Chưa có máy nào thì nút đã nằm ngay dưới câu hướng dẫn phía trên.
                if (canEditPrinters && _items.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    onPressed: () => _edit(),
                    style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
                    icon: const Icon(Icons.add),
                    label: Text(tr('Thêm máy in')),
                  ),
                ),
                const SizedBox(height: 8),
                _helpCard(),
              ],
            ),
    );
  }
}

class _LocalPrinterEditorSheet extends StatefulWidget {
  const _LocalPrinterEditorSheet({
    this.initial,
    this.hasSunmiProfile = false,
    this.hasIminProfile = false,
    this.newReceiptRoles = const {PosLocalPrinterRoles.saleInvoice},
  });
  final PosLocalPrinterProfile? initial;

  /// Vai trò bật sẵn khi thêm máy in nhiệt: máy đầu tiên nhận mọi việc chưa có máy nào làm (như lúc app tự nhận
  /// máy in) — trước đây chỉ bật «Hóa đơn» nên thêm máy xong vẫn không in được phiếu bếp, tổng kết.
  final Set<String> newReceiptRoles;

  /// Máy này đã có hồ sơ máy in Sunmi — thêm mới không tự chọn Sunmi nữa.
  final bool hasSunmiProfile;

  /// Máy này đã có hồ sơ máy in iMin — thêm mới không tự chọn iMin nữa.
  final bool hasIminProfile;

  @override
  State<_LocalPrinterEditorSheet> createState() =>
      _LocalPrinterEditorSheetState();
}

class _LocalPrinterEditorSheetState extends State<_LocalPrinterEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _lanHost;
  late final TextEditingController _lanPort;
  late final TextEditingController _usbName;
  late final TextEditingController _btMac;
  late final TextEditingController _feedBeforeCut;
  late bool _enabled;
  late PosLocalPrinterKind _kind;
  late Set<String> _roles;
  /// «In hộ máy khác» — xem [PosLocalPrinterRoles.shareOptionsFor].
  late Set<String> _shareRoles;
  late PosThermalConnectionType _type;
  late PosThermalPrinterBrand _brand;
  late PosThermalTextMode _textMode;
  late String _paperSize;
  late bool _openCashDrawer;
  late bool _openDrawerCashOnly;
  late bool _beepOnPrint;
  late int _cashDrawerPin;
  late bool _cutPerItem;
  late PosLabelPrinterProtocol _labelProtocol;
  late String _labelTemplateId;
  late double _labelGapMm;
  late int _labelDensity;
  late double _labelShiftRightMm;
  late double _labelMarginRightMm;
  late double _labelMarginTopMm;
  late double _labelMarginBottomMm;
  late double _labelFontScale;
  late bool _labelShowHeader;
  late bool _labelShowTable;
  late bool _labelShowOrderNo;
  late bool _labelShowToppings;
  late bool _labelShowNote;
  late bool _labelShowQty;
  String? _btAddr;
  String? _btName;
  String? _usbStableId;
  String? _usbDisplayLabel;
  bool _isSunmi = false;
  bool _isImin = false;
  bool _testing = false;
  List<Map<String, String>> _btDevices = [];
  List<PosUsbDevice> _usbDevices = [];
  bool _usbScanning = false;

  bool get _isLabel => _kind == PosLocalPrinterKind.label;

  static const _mmItems = <DropdownMenuItem<double>>[
    DropdownMenuItem(value: 0.0, child: Text('0 mm')),
    DropdownMenuItem(value: 1.0, child: Text('1 mm')),
    DropdownMenuItem(value: 2.0, child: Text('2 mm')),
    DropdownMenuItem(value: 3.0, child: Text('3 mm')),
    DropdownMenuItem(value: 4.0, child: Text('4 mm')),
    DropdownMenuItem(value: 5.0, child: Text('5 mm')),
    DropdownMenuItem(value: 6.0, child: Text('6 mm')),
    // Máy tem đầu in rộng hơn tem (cuộn tem canh giữa / lệch so với điểm đầu): tem có thể lệch 3–5 mm,
    // «Trái» tối đa 6 mm chỉ dời tem ly được 3 mm ⇒ vẫn mất chữ bên trái.
    DropdownMenuItem(value: 7.0, child: Text('7 mm')),
    DropdownMenuItem(value: 8.0, child: Text('8 mm')),
    DropdownMenuItem(value: 10.0, child: Text('10 mm')),
  ];

  @override
  void initState() {
    super.initState();
    final i = widget.initial;
    _name = TextEditingController(
      text: i?.name ??
          (_isLabelDefault(i) ? 'Máy in tem nội bộ' : 'Máy in nhiệt nội bộ'),
    );
    _lanHost = TextEditingController(text: i?.lanHost ?? '');
    _lanPort = TextEditingController(text: '${i?.lanPort ?? 9100}');
    _usbName = TextEditingController(text: i?.usbDeviceName ?? '');
    _btMac = TextEditingController(text: i?.bluetoothAddress ?? '');
    _feedBeforeCut =
        TextEditingController(text: '${i?.feedBeforeCut ?? 1}');
    _enabled = i?.enabled ?? true;
    _kind = i?.kind ?? PosLocalPrinterKind.receipt;
    _roles = {...(i?.roles ?? _defaultRoles(_kind))};
    _shareRoles = {...(i?.shareRoles ?? const <String>{})};
    _type = i?.connectionType ?? PosThermalConnectionType.defaultForDevice;
    _brand = i?.printerBrand ?? PosThermalPrinterBrand.zywell;
    _textMode = i?.textMode ?? PosThermalTextMode.auto;
    _paperSize = i?.paperSize ?? 'K80';
    _openCashDrawer = i?.openCashDrawer ?? false;
    _openDrawerCashOnly = i?.openDrawerCashOnly ?? true;
    _beepOnPrint = i?.beepOnPrint ?? false;
    _cashDrawerPin = i?.cashDrawerPin ?? 0;
    _cutPerItem = i?.cutPerItem ?? false;
    _labelProtocol = i?.labelProtocol ?? PosLabelPrinterProtocol.tspl;
    _labelTemplateId = i?.labelTemplateId ?? 'roll_1_50x30';
    _labelGapMm = i?.labelGapMm ?? 2.0;
    _labelDensity = i?.labelDensity ?? 0;
    _labelShiftRightMm = i?.labelShiftRightMm ?? 3.0;
    _labelMarginRightMm = i?.labelMarginRightMm ?? 2.0;
    _labelMarginTopMm = i?.labelMarginTopMm ?? 2.0;
    _labelMarginBottomMm = i?.labelMarginBottomMm ?? 2.0;
    _labelFontScale = i?.labelFontScale ?? 1.2;
    _labelShowHeader = i?.labelShowHeader ?? true;
    _labelShowTable = i?.labelShowTable ?? true;
    _labelShowOrderNo = i?.labelShowOrderNo ?? true;
    _labelShowToppings = i?.labelShowToppings ?? true;
    _labelShowNote = i?.labelShowNote ?? true;
    _labelShowQty = i?.labelShowQty ?? true;
    _btAddr = i?.bluetoothAddress;
    _btName = i?.bluetoothName;
    final savedUsb = (i?.usbDeviceName ?? '').trim();
    if (savedUsb.isNotEmpty) {
      _usbStableId = savedUsb;
      _usbDisplayLabel = PosUsbLabels.fromSavedRaw(savedUsb);
    }
    PosThermalPrinterService.isSunmiDevice().then((v) async {
      if (!mounted) return;
      setState(() => _isSunmi = v);
      // Máy Sunmi thêm máy mới: mặc định máy in tích hợp — chỉ khi thiết bị thật sự có máy in
      // (D2 đời 2 không gắn máy in: chọn sẵn «Máy in Sunmi» là mất phiếu).
      if (!v || widget.initial != null || widget.hasSunmiProfile) return;
      if (!await PosPrinterTransport.sunmiBuiltinPrinterPresent() || !mounted) return;
      if (_kind != PosLocalPrinterKind.receipt ||
          _type != PosThermalConnectionType.bluetooth ||
          _btMac.text.trim().isNotEmpty) {
        return;
      }
      setState(() {
        _type = PosThermalConnectionType.sunmi;
        _applySunmiDefaults();
        _syncAutoName();
      });
    });
    PosPrinterTransport.isIminDevice().then((v) {
      if (!mounted) return;
      setState(() {
        _isImin = v;
        // Máy iMin thêm máy mới: mặc định máy in tích hợp (giống Sunmi).
        if (v &&
            widget.initial == null &&
            !widget.hasIminProfile &&
            _kind == PosLocalPrinterKind.receipt &&
            _type == PosThermalConnectionType.bluetooth) {
          _type = PosThermalConnectionType.imin;
          _applyIminDefaults();
          _syncAutoName();
        }
      });
    });
    if (_type == PosThermalConnectionType.usb) {
      unawaited(_refreshUsbDevices(selectSaved: true));
    }
  }

  bool _isLabelDefault(PosLocalPrinterProfile? i) =>
      i?.kind == PosLocalPrinterKind.label;

  Set<String> _defaultRoles(PosLocalPrinterKind kind) => kind ==
          PosLocalPrinterKind.label
      ? {PosLocalPrinterRoles.barcodeLabel, PosLocalPrinterRoles.kitchenLabel}
      : widget.initial == null
          ? widget.newReceiptRoles
          : {PosLocalPrinterRoles.saleInvoice};

  @override
  void dispose() {
    _name.dispose();
    _lanHost.dispose();
    _lanPort.dispose();
    _usbName.dispose();
    _btMac.dispose();
    _feedBeforeCut.dispose();
    super.dispose();
  }

  /// Tên do app tự đặt (mặc định / theo IP / Sunmi) — được phép đổi theo kết nối.
  bool _isAutoName(String t) {
    final v = t.trim();
    return v.isEmpty ||
        v == 'Máy in nhiệt nội bộ' ||
        v == 'Máy in tem nội bộ' ||
        v == 'Máy in nội bộ' ||
        v == 'Máy in Sunmi' ||
        v == 'Máy in iMin' ||
        RegExp(r'^\S+ \d{1,3}(\.\d{1,3}){3}$').hasMatch(v);
  }

  /// Đổi kiểu kết nối → tên tự đặt theo (trước giữ «LAN 192.168.1.100» khi đổi sang Sunmi).
  void _syncAutoName() {
    if (!_isAutoName(_name.text)) return;
    final host = _lanHost.text.trim();
    _name.text = switch (_type) {
      PosThermalConnectionType.sunmi => 'Máy in Sunmi',
      PosThermalConnectionType.imin => 'Máy in iMin',
      PosThermalConnectionType.lan when host.isNotEmpty => 'LAN $host',
      _ => _isLabel ? 'Máy in tem nội bộ' : 'Máy in nhiệt nội bộ',
    };
  }

  void _applySunmiDefaults() {
    _brand = PosThermalPrinterBrand.sunmi;
    _textMode = PosThermalTextMode.utf8;
    // Khổ theo máy: Sunmi có dao cắt (T1/T2) in K80; máy cầm tay (V2s) giấy 58mm.
    // Trước đây giữ K80 mặc định của form → V2s in tràn khổ.
    unawaited(PosPrinterTransport.sunmiHasAutoCutter().then((cutter) {
      if (mounted) setState(() => _paperSize = cutter ? 'K80' : 'K58');
    }));
  }

  void _applyIminDefaults() {
    _brand = PosThermalPrinterBrand.imin;
    // Khổ theo máy in iMin (SDK 2.0 báo loại giấy; đời cũ đoán theo model: M2/Swift = 58mm).
    unawaited(PosIminPrinter.paperWidthMm().then((mm) {
      if (mounted) setState(() => _paperSize = mm <= 58 ? 'K58' : 'K80');
    }));
  }

  void _setKind(PosLocalPrinterKind kind) {
    setState(() {
      _kind = kind;
      _roles = _defaultRoles(kind);
      _shareRoles = {};
      // Máy in iMin chỉ in hóa đơn / phiếu (không in tem TSPL).
      if (kind == PosLocalPrinterKind.label &&
          _type == PosThermalConnectionType.imin) {
        _type = PosThermalConnectionType.bluetooth;
      }
      if (_name.text.trim().isEmpty ||
          _name.text == 'Máy in nhiệt nội bộ' ||
          _name.text == 'Máy in tem nội bộ' ||
          _name.text == 'Máy in nội bộ') {
        _name.text = kind == PosLocalPrinterKind.label
            ? 'Máy in tem nội bộ'
            : 'Máy in nhiệt nội bộ';
      }
    });
  }

  Future<void> _scanLanPrinters() async {
    final hit = await showPosLanPrinterScanSheet(context);
    if (hit == null || !mounted) return;
    setState(() {
      _lanHost.text = hit.host;
      _lanPort.text = '${hit.port}';
      if (hit.brand != PosThermalPrinterBrand.generic) {
        _brand = hit.brand;
      }
      if (_name.text.trim().isEmpty ||
          _name.text == 'Máy in nhiệt nội bộ' ||
          _name.text == 'Máy in tem nội bộ') {
        _name.text = hit.brand == PosThermalPrinterBrand.generic
            ? 'LAN ${hit.host}'
            : '${hit.brand.label} ${hit.host}';
      }
    });
  }

  Future<void> _pickBluetooth() async {
    setState(() => _testing = true);
    String? hint;
    try {
      final r = await PosThermalPrinterService.listBluetoothDevicesWithHint();
      _btDevices = r.devices;
      hint = r.hint;
    } finally {
      if (mounted) setState(() => _testing = false);
    }
    if (!mounted) return;
    if (_btDevices.isEmpty) {
      final open = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Không thấy máy in Bluetooth')),
          content: Text(
            tr(hint ??
                'Ghép máy in trong Cài đặt Bluetooth (PIN 0000/1234), rồi thử lại. Hoặc nhập địa chỉ MAC bên dưới.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'mac'),
              child: Text(tr('Nhập MAC')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'settings'),
              child: Text(tr('Mở Bluetooth')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'retry'),
              child: Text(tr('Thử lại')),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (open == 'settings') {
        await PosPrinterHardware.openBluetoothSettings();
        return;
      }
      if (open == 'retry') {
        await _pickBluetooth();
        return;
      }
      // mac: focus field — already visible
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.5,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr('Chọn máy in Bluetooth đã ghép'),
                        style: const TextStyle(
                            fontSize: 18, fontWeight: FontWeight.w600),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Cài đặt BT'),
                      onPressed: () async {
                        await PosPrinterHardware.openBluetoothSettings();
                      },
                      icon: const Icon(Icons.settings_bluetooth),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView(
                  children: [
                    for (final d in _btDevices)
                      ListTile(
                        title: Text(trLabel(d['name'] ?? 'Máy in')),
                        subtitle: Text(tr(d['address'] ?? '')),
                        onTap: () {
                          setState(() {
                            _btAddr = d['address'];
                            _btName = d['name'];
                            _btMac.text = d['address'] ?? '';
                          });
                          Navigator.pop(ctx);
                        },
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _refreshUsbDevices({bool selectSaved = false}) async {
    if (!PosUsbPrinter.isSupported) return;
    setState(() => _usbScanning = true);
    try {
      final list = await PosUsbPrinter.listDevices();
      if (!mounted) return;
      setState(() {
        _usbDevices = list;
        if (selectSaved && (_usbName.text).trim().isNotEmpty) {
          final hit = PosUsbPrinter.matchInList(list, _usbName.text) ??
              list
                  .where((d) =>
                      d.stableId == _usbStableId ||
                      d.deviceName == _usbStableId)
                  .firstOrNull;
          if (hit != null) {
            _usbStableId = hit.stableId;
            _usbDisplayLabel = PosUsbLabels.title(hit);
            _usbName.text = hit.savedRef;
          }
        }
      });
    } finally {
      if (mounted) setState(() => _usbScanning = false);
    }
  }

  Future<void> _pickUsb() async {
    await _refreshUsbDevices();
    if (!mounted) return;
    final diag = await PosPrinterHardware.usbDiagnostics();
    final hint = diag['hint']?.toString();
    if (_usbDevices.isEmpty) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr(_isWindows ? 'Chưa có máy in nào trong Windows' : 'Không thấy cổng USB')),
          content: Text(
            tr(
              _isWindows
                  ? '• Thêm máy in (USB hoặc mạng LAN) vào Windows: '
                      'Cài đặt → Bluetooth & thiết bị → Máy in & máy quét → Thêm.\n'
                      '• Máy in hiện trong danh sách máy in của Windows thì bấm Thử lại.\n'
                      '• Máy in LAN chưa cài driver: chọn kết nối LAN rồi nhập IP máy in.'
                  : '${hint ?? ''}\n\n'
                      '• Cắm máy in vào cổng USB Type-A phía sau/máy POS (không cắm vào cổng đang nối PC).\n'
                      '• Bật nguồn máy in, chờ 3–5 giây rồi bấm Thử lại.\n'
                      '• Nếu vẫn trống: dùng Bluetooth (ghép trước) hoặc LAN (IP máy in).',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'close'),
              child: Text(tr('Đóng')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'retry'),
              child: Text(tr('Thử lại')),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (action == 'retry') {
        await _pickUsb();
      }
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.55,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr(_isWindows ? 'Chọn máy in trên Windows' : 'Chọn cổng / máy in USB'),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (hint != null && hint.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    tr(hint),
                    style: TextStyle(
                        fontSize: 12, color: Colors.orange.shade800),
                  ),
                ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: _usbDevices.length,
                  itemBuilder: (_, i) {
                    final d = _usbDevices[i];
                    final selected = d.stableId == _usbStableId;
                    return ListTile(
                      selected: selected,
                      // Máy quét mã / bàn phím USB: hiện để biết máy đã nhận, nhưng không chọn làm máy in.
                      enabled: d.canPrint,
                      leading: Icon(
                        _isWindows ? Icons.print : Icons.usb,
                        color: selected ? PosTheme.kiotBlue : null,
                      ),
                      title: Text(PosUsbLabels.title(d)),
                      subtitle: Text(d.canPrint
                          ? PosUsbLabels.subtitle(d)
                          : tr('Không phải máy in (máy quét mã / bàn phím) — không chọn được')),
                      trailing: selected
                          ? const Icon(Icons.check_circle,
                              color: PosTheme.kiotBlue)
                          : null,
                      onTap: () async {
                        var device = d;
                        if (!device.hasPermission) {
                          final ok =
                              await PosUsbPrinter.requestPermission(device);
                          if (!ok) {
                            NotificationOverlayManager().showError(
                              title: 'Chưa cấp quyền USB',
                              message: tr('Cho phép truy cập thiết bị để in'),
                            );
                            return;
                          }
                          await _refreshUsbDevices();
                          device = _usbDevices
                                  .where((x) => x.stableId == d.stableId)
                                  .firstOrNull ??
                              d;
                        }
                        if (!mounted) return;
                        setState(() {
                          _usbStableId = device.stableId;
                          _usbDisplayLabel = PosUsbLabels.title(device);
                          // Lưu stableId|deviceName — phân biệt nhiều máy cùng model.
                          _usbName.text = device.savedRef;
                          if (_name.text.trim().isEmpty ||
                              _name.text == 'Máy in nhiệt nội bộ' ||
                              _name.text == 'Máy in tem nội bộ') {
                            _name.text = PosUsbLabels.title(device);
                          }
                          final b = PosUsbLabels.brandEnum(
                            vendorId: device.vendorId,
                            manufacturer: device.manufacturerName,
                            product: device.productName,
                          );
                          if (b != null &&
                              _type != PosThermalConnectionType.sunmi &&
                              _type != PosThermalConnectionType.imin) {
                            _brand = b;
                          }
                        });
                        if (ctx.mounted) Navigator.pop(ctx);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  PosLocalPrinterProfile _buildDraft({required bool forTest}) {
    final base = widget.initial ??
        PosLocalPrinterProfile(
          id: _newId(),
          name: _name.text.trim().isEmpty
              ? (_isLabel ? 'Máy in tem nội bộ' : 'Máy in nhiệt nội bộ')
              : _name.text.trim(),
        );
    final port = int.tryParse(_lanPort.text.trim()) ?? 9100;
    final feed = int.tryParse(_feedBeforeCut.text.trim()) ?? 1;
    final mac = _btMac.text.trim().isNotEmpty ? _btMac.text.trim() : _btAddr;
    final allowed = PosLocalPrinterRoles.forKind(_kind).toSet();
    final roles = _roles.where(allowed.contains).toSet();
    // In hộ loại nào thì chính máy này cũng giữ vai đó (Agent bỏ qua lệnh do chính máy gửi —
    // bỏ vai nội bộ mà vẫn in hộ thì máy chủ không in được hóa đơn / phiếu của mình).
    if (_enabled) {
      for (final r in _shareRoles) {
        roles.addAll(PosLocalPrinterRoles.localRolesForShare(r).where(allowed.contains));
      }
    }
    if (_type == PosThermalConnectionType.sunmi) {
      _applySunmiDefaults();
    }
    return base.copyWith(
      // Tên tự đặt theo IP («Bếp LAN 192.168.1.230») đổi theo khi sửa IP — không thì tên một IP, máy một IP.
      name: posPrinterNameForHost(
        _name.text.trim().isEmpty ? base.name : _name.text.trim(),
        widget.initial?.lanHost,
        _type == PosThermalConnectionType.lan ? _lanHost.text.trim() : null,
      ),
      enabled: forTest ? true : _enabled,
      kind: _kind,
      roles: roles.isEmpty ? _defaultRoles(_kind) : roles,
      connectionType: _type,
      printerBrand: _isLabel
          ? PosThermalPrinterBrand.zywell
          : (_type == PosThermalConnectionType.sunmi
              ? PosThermalPrinterBrand.sunmi
              : _type == PosThermalConnectionType.imin
                  ? PosThermalPrinterBrand.imin
                  : _brand),
      textMode: _type == PosThermalConnectionType.sunmi
          ? PosThermalTextMode.utf8
          : _textMode,
      paperSize: _paperSize,
      bluetoothAddress:
          _type == PosThermalConnectionType.bluetooth ? mac : null,
      bluetoothName:
          _type == PosThermalConnectionType.bluetooth ? _btName : null,
      lanHost: _type == PosThermalConnectionType.lan &&
              _lanHost.text.trim().isNotEmpty
          ? _lanHost.text.trim()
          : null,
      lanPort: port,
      usbDeviceName: _type == PosThermalConnectionType.usb
          ? ((_usbStableId ?? _usbName.text).trim().isNotEmpty
              ? (_usbStableId ?? _usbName.text).trim()
              : null)
          : null,
      feedBeforeCut: feed < 0 ? 1 : feed,
      partialCut: !_isLabel,
      cutPerItem: !_isLabel && _cutPerItem,
      openCashDrawer: !_isLabel && _openCashDrawer,
      openDrawerCashOnly: _openDrawerCashOnly,
      beepOnPrint: !_isLabel && _beepOnPrint,
      cashDrawerPin: _cashDrawerPin,
      labelProtocol: _labelProtocol,
      labelTemplateId: _labelTemplateId,
      labelGapMm: _labelGapMm,
      labelDensity: _labelDensity,
      labelShiftRightMm: _labelShiftRightMm,
      labelMarginRightMm: _labelMarginRightMm,
      labelMarginTopMm: _labelMarginTopMm,
      labelMarginBottomMm: _labelMarginBottomMm,
      labelFontScale: _labelFontScale,
      labelShowHeader: _labelShowHeader,
      labelShowTable: _labelShowTable,
      labelShowOrderNo: _labelShowOrderNo,
      labelShowToppings: _labelShowToppings,
      labelShowNote: _labelShowNote,
      labelShowQty: _labelShowQty,
      shareRoles: _shareRoles
          .where(PosLocalPrinterRoles.shareOptionsFor(_kind).contains)
          .toSet(),
    );
  }

  Future<void> _testPrint() async {
    if (_type == PosThermalConnectionType.bluetooth) {
      final mac = _btMac.text.trim().isNotEmpty ? _btMac.text.trim() : _btAddr;
      if (mac == null || mac.isEmpty) {
        NotificationOverlayManager().showError(
          title: 'Thiếu Bluetooth',
          message: tr('Chọn hoặc nhập địa chỉ MAC máy in'),
        );
        return;
      }
    }
    if (_type == PosThermalConnectionType.lan &&
        _lanHost.text.trim().isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Thiếu IP',
        message: tr('Nhập địa chỉ IP máy in LAN'),
      );
      return;
    }
    if (_type == PosThermalConnectionType.usb &&
        (_usbStableId ?? _usbName.text).trim().isEmpty) {
      NotificationOverlayManager().showError(
        title: _isWindows ? 'Chưa chọn máy in' : 'Chưa chọn cổng USB',
        message: tr(_isWindows ? 'Bấm chọn máy in đã cài trong Windows' : 'Bấm chọn máy in USB đang cắm'),
      );
      return;
    }
    setState(() => _testing = true);
    final draft = _buildDraft(forTest: true);
    final ok = _isLabel
        ? await PosLabelPrinterService.testPrint(draft.toLabelSettings())
        : await PosThermalPrinterService.testPrint(draft.toThermalSettings());
    final problem = _isLabel
        ? null
        : await PosThermalPrinterService.testPrintProblem(draft.toThermalSettings(), sent: ok);
    if (!mounted) return;
    setState(() => _testing = false);
    if (ok && problem != null) {
      NotificationOverlayManager().showWarning(
        title: 'In thử',
        message: tr(problem),
        duration: const Duration(seconds: 8),
      );
    } else if (ok) {
      NotificationOverlayManager()
          .showSuccess(title: 'In thử', message: tr('Đã gửi lệnh in thử'));
    } else {
      // Máy in iMin báo rõ lý do (hết giấy / mở nắp / quá nóng…).
      final iminMsg = _type == PosThermalConnectionType.imin
          ? PosIminPrinter.statusMessage(PosPrinterTransport.lastIminStatus)
          : null;
      NotificationOverlayManager().showError(
        title: 'In thử thất bại',
        message: iminMsg != null
            ? tr(iminMsg)
            : tr(problem ??
                (_type == PosThermalConnectionType.lan
                    ? PosPrintOrchestrator.localPrinterUnreachableReason(
                        printerName: draft.name,
                        connectionType: _type,
                        lanHost: draft.lanHost,
                        lanPort: draft.lanPort,
                        retry: 'In thử',
                      )
                    : 'Kiểm tra kết nối máy in và quyền Bluetooth/USB')),
      );
    }
  }

  /// «Dùng cho máy khác»: máy này in hộ các máy POS khác (bật Agent + máy in cloud liên kết).
  Widget _shareSection() {
    final options = PosLocalPrinterRoles.shareOptionsFor(_kind);
    return Container(
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      decoration: BoxDecoration(
        color: SboxColors.brand50,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('Dùng cho máy khác (máy này in hộ)'),
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          Text(
            tr('Máy POS, điện thoại khác in qua thiết bị này. Thiết bị này cần mở app và có mạng.'),
            style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          for (final role in options)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(tr(PosLocalPrinterRoles.shareLabelOf(role))),
              value: _shareRoles.contains(role),
              onChanged: (on) => setState(() {
                if (on == true) {
                  _shareRoles.add(role);
                  // In hộ loại nào thì máy này cũng in loại đó.
                  _roles.addAll(PosLocalPrinterRoles.localRolesForShare(role));
                } else {
                  _shareRoles.remove(role);
                }
              }),
            ),
        ],
      ),
    );
  }

  void _save() {
    if (_type == PosThermalConnectionType.bluetooth) {
      final mac = _btMac.text.trim().isNotEmpty ? _btMac.text.trim() : _btAddr;
      if (mac == null || mac.isEmpty) {
        NotificationOverlayManager().showError(
          title: 'Thiếu Bluetooth',
          message: tr('Chọn hoặc nhập địa chỉ MAC máy in'),
        );
        return;
      }
    }
    if (_type == PosThermalConnectionType.lan &&
        _lanHost.text.trim().isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Thiếu IP',
        message: tr('Nhập địa chỉ IP máy in LAN'),
      );
      return;
    }
    if (_type == PosThermalConnectionType.usb &&
        (_usbStableId ?? _usbName.text).trim().isEmpty) {
      NotificationOverlayManager().showError(
        title: _isWindows ? 'Chưa chọn máy in' : 'Chưa chọn cổng USB',
        message: tr(_isWindows ? 'Bấm chọn máy in đã cài trong Windows' : 'Bấm chọn máy in USB đang cắm'),
      );
      return;
    }
    if (!_isLabel && _type == PosThermalConnectionType.sunmi) {
      // Không chặn (firmware lạ có thể không trả trạng thái) nhưng phải cho người dùng biết.
      unawaited(PosPrinterTransport.sunmiBuiltinPrinterPresent().then((ok) {
        if (ok) return;
        NotificationOverlayManager().showWarning(
          title: 'Máy in Sunmi',
          message: tr(PosThermalPrinterService.noBuiltinSunmiPrinter),
          duration: const Duration(seconds: 8),
        );
      }));
    }
    Navigator.pop(context, _buildDraft(forTest: false));
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final kb = mq.viewInsets.bottom;
    final view = View.of(context);
    final dpr = view.devicePixelRatio;
    final sysBottom = view.viewPadding.bottom / dpr;
    final sysTop = view.viewPadding.top / dpr;
    final top = [mq.viewPadding.top, mq.padding.top, sysTop].reduce((a, b) => a > b ? a : b);
    final nav = [
      mq.viewPadding.bottom,
      mq.padding.bottom,
      sysBottom,
      48.0, // V2s 3-nút: viewPadding.bottom = 0 nhưng nav overlay ~48dp
    ].reduce((a, b) => a > b ? a : b);
    final bottomGap = kb > 0 ? kb : nav;
    final roleOptions = PosLocalPrinterRoles.forKind(_kind);
    // Không trừ bottomGap khỏi chiều cao: sheet neo đáy nên trừ ở đây chỉ tạo
    // khoảng trống phía TRÊN. Khoảng chừa đáy xử lý bằng padding-bottom bên dưới.
    final sheetH = (mq.size.height - top - 8)
        .clamp(320.0, mq.size.height);
    return Padding(
      padding: EdgeInsets.only(top: top),
      child: SizedBox(
      height: sheetH,
      child: Padding(
        // Chừa đáy = bottomGap (thanh điều hướng / bàn phím). Sheet neo đáy màn
        // hình nên phải đệm đáy tại đây, nếu không nút "Lưu" bị nav bar che.
        padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + bottomGap),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
            Text(
              tr(widget.initial == null
                  ? 'Thêm máy in'
                  : 'Sửa máy in'),
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              decoration: InputDecoration(
                labelText: tr('Tên máy'),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<PosLocalPrinterKind>(
              segments: [
                ButtonSegment(
                  value: PosLocalPrinterKind.receipt,
                  label: Text(tr('Máy in nhiệt')),
                  icon: const Icon(Icons.receipt_long, size: 18),
                ),
                ButtonSegment(
                  value: PosLocalPrinterKind.label,
                  label: Text(tr('Máy in tem')),
                  icon: const Icon(Icons.label_outline, size: 18),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => _setKind(s.first),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Bật máy in')),
              value: _enabled,
              onChanged: (v) => setState(() => _enabled = v),
            ),
            DropdownButtonFormField<PosThermalConnectionType>(
              value: _type,
              decoration: InputDecoration(
                labelText: tr('Kết nối'),
                border: const OutlineInputBorder(),
              ),
              items: [
                for (final e in PosThermalConnectionType.ordered)
                  if ((e != PosThermalConnectionType.sunmi || _isSunmi) &&
                      // iMin: chỉ trên máy iMin, chỉ máy in hóa đơn (SDK không in tem TSPL);
                      // giữ mục đang chọn để hồ sơ cũ mở được.
                      (e != PosThermalConnectionType.imin ||
                          _type == PosThermalConnectionType.imin ||
                          (_isImin && !_isLabel)))
                    DropdownMenuItem(value: e, child: Text(tr(e.label))),
              ],
              onChanged: (v) {
                if (v == null) return;
                setState(() {
                  _type = v;
                  if (v == PosThermalConnectionType.sunmi) {
                    _applySunmiDefaults();
                  }
                  if (v == PosThermalConnectionType.imin) {
                    _applyIminDefaults();
                  }
                  _syncAutoName();
                });
                if (v == PosThermalConnectionType.usb) {
                  unawaited(_refreshUsbDevices(selectSaved: true));
                }
              },
            ),
            if (_isImin &&
                !_isLabel &&
                _type != PosThermalConnectionType.imin) ...[
              const SizedBox(height: 8),
              Text(
                tr('Máy iMin: chọn kết nối «Máy in iMin» để in bằng máy in trong máy.'),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_type == PosThermalConnectionType.lan) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _testing ? null : _scanLanPrinters,
                icon: const Icon(Icons.wifi_tethering, size: 18),
                label: Text(tr('Quét IP Zywell / Xprinter / HPRT')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _lanHost,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                // Bàn phím số tiếng Việt chỉ có dấu phẩy.
                inputFormatters: [FilteringTextInputFormatter(',', allow: false, replacementString: '.')],
                decoration: InputDecoration(
                  labelText: tr('IP LAN'),
                  hintText: tr('192.168.1.100'),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _lanPort,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: tr('Cổng'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
            if (_type == PosThermalConnectionType.bluetooth) ...[
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Máy in đã ghép')),
                subtitle: Text(
                  tr(_btName?.isNotEmpty == true
                      ? '$_btName ($_btAddr)'
                      : 'Chưa chọn — bấm để chọn'),
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: _testing ? null : _pickBluetooth,
                ),
                onTap: _testing ? null : _pickBluetooth,
              ),
              TextField(
                controller: _btMac,
                decoration: InputDecoration(
                  labelText: tr('Địa chỉ MAC (nhập tay nếu cần)'),
                  hintText: tr('AA:BB:CC:DD:EE:FF'),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (v) =>
                    _btAddr = v.trim().isEmpty ? _btAddr : v.trim(),
              ),
            ],
            if (_type == PosThermalConnectionType.usb) ...[
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr(_isWindows ? 'Máy in trên Windows' : 'Cổng / máy in USB')),
                subtitle: Text(
                  tr((_usbDisplayLabel ?? '').isNotEmpty
                      ? '$_usbDisplayLabel\nĐã nhớ — lần sau tự dùng máy này'
                      : _isWindows
                          ? 'Chưa chọn — bấm để liệt kê máy in đã cài trong Windows'
                          : 'Chưa chọn — bấm để liệt kê cổng USB đang cắm'),
                ),
                isThreeLine: (_usbDisplayLabel ?? '').isNotEmpty,
                trailing: IconButton(
                  icon: _usbScanning
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(_isWindows ? Icons.print : Icons.usb),
                  onPressed: _testing ? null : _pickUsb,
                ),
                onTap: _testing ? null : _pickUsb,
              ),
              Text(
                tr(_isWindows
                    ? 'In lệnh ESC/POS thô qua hàng đợi in Windows — giữ cắt giấy, mở két. '
                        'Driver «Generic / Text Only» hoặc driver hãng đều dùng được.'
                    : 'Mỗi máy USB lưu VID/PID/serial riêng — nhiều máy không đá nhau.'),
                style: TextStyle(fontSize: 12, color: PosTheme.textSecondary),
              ),
            ],
            if (_type == PosThermalConnectionType.imin)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.print, color: PosTheme.kiotBlue),
                title: Text(tr('Máy in iMin tích hợp')),
                subtitle: Text(
                  tr('Tự dùng máy in trong máy iMin — không cần Bluetooth / LAN / USB. Khổ giấy tự nhận, kiểm lại bên dưới.'),
                ),
              ),
            if (_type == PosThermalConnectionType.sunmi)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.print, color: PosTheme.kiotBlue),
                title: Text(tr('Máy in Sunmi tích hợp')),
                subtitle: Text(
                  tr('Tự dùng máy in trong máy — không cần BT/LAN/hãng/chế độ chữ.'),
                ),
              ),
            if (_isLabel) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _labelTemplateId,
                decoration: InputDecoration(
                  labelText: tr('Khổ tem'),
                  border: const OutlineInputBorder(),
                ),
                items: posBarcodeLabelTemplates
                    .map((t) => DropdownMenuItem(
                          value: t.id,
                          child: Text(
                            '${trLabel(t.name)} (${tr(t.sizeLabel)})',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _labelTemplateId = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<PosLabelPrinterProtocol>(
                value: _labelProtocol,
                decoration: InputDecoration(
                  labelText: tr('Giao thức'),
                  border: const OutlineInputBorder(),
                ),
                items: PosLabelPrinterProtocol.values
                    .map((p) => DropdownMenuItem(
                          value: p,
                          child: Text(tr(p.label)),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _labelProtocol = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<double>(
                value: _labelGapMm,
                decoration: InputDecoration(
                  labelText: tr('Khoảng cách tem (mm)'),
                  border: const OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(value: 2.0, child: Text('2 mm')),
                  DropdownMenuItem(value: 3.0, child: Text('3 mm')),
                  DropdownMenuItem(value: 4.0, child: Text('4 mm')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _labelGapMm = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                value: _labelDensity,
                decoration: InputDecoration(
                  labelText: tr('Độ đậm in'),
                  helperText: tr('Mã vạch nhạt / máy quét khó đọc → tăng độ đậm'),
                  border: const OutlineInputBorder(),
                ),
                items: [
                  DropdownMenuItem(value: 0, child: Text(tr('Theo máy'))),
                  for (final d in const [6, 8, 10, 12, 14, 15])
                    DropdownMenuItem(value: d, child: Text(tr('$d${d == 15 ? ' (đậm nhất)' : ''}'))),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _labelDensity = v);
                },
              ),
              const SizedBox(height: 10),
              Text(
                tr('Lề nội dung tem (mm)'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<double>(
                      value: _labelMarginTopMm,
                      decoration: InputDecoration(
                        labelText: tr('Trên'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: _mmItems,
                      onChanged: (v) {
                        if (v != null) setState(() => _labelMarginTopMm = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<double>(
                      value: _labelMarginBottomMm,
                      decoration: InputDecoration(
                        labelText: tr('Dưới'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: _mmItems,
                      onChanged: (v) {
                        if (v != null) {
                          setState(() => _labelMarginBottomMm = v);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<double>(
                      value: _labelShiftRightMm,
                      decoration: InputDecoration(
                        labelText: tr('Trái'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                        helperText: tr('Tem lệch trái: thử 3–5'),
                      ),
                      items: _mmItems,
                      onChanged: (v) {
                        if (v != null) setState(() => _labelShiftRightMm = v);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButtonFormField<double>(
                      value: _labelMarginRightMm,
                      decoration: InputDecoration(
                        labelText: tr('Phải'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: _mmItems,
                      onChanged: (v) {
                        if (v != null) setState(() => _labelMarginRightMm = v);
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<double>(
                value: _labelFontScale,
                decoration: InputDecoration(
                  labelText: tr('Cỡ chữ tem'),
                  border: const OutlineInputBorder(),
                  helperText: tr('50×30 nên ≥ 1.2'),
                ),
                items: [
                  DropdownMenuItem(value: 0.9, child: Text(tr('Nhỏ (0.9)'))),
                  DropdownMenuItem(value: 1.0, child: Text(tr('Vừa (1.0)'))),
                  DropdownMenuItem(value: 1.2, child: Text(tr('Lớn (1.2)'))),
                  DropdownMenuItem(value: 1.4, child: Text(tr('Rất lớn (1.4)'))),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _labelFontScale = v);
                },
              ),
              const SizedBox(height: 8),
              Text(
                tr('Thông số in trên tem'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Tiêu đề TEM LY')),
                value: _labelShowHeader,
                onChanged: (v) => setState(() => _labelShowHeader = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Bàn / khu')),
                value: _labelShowTable,
                onChanged: (v) => setState(() => _labelShowTable = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Số hóa đơn')),
                value: _labelShowOrderNo,
                onChanged: (v) => setState(() => _labelShowOrderNo = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Topping')),
                value: _labelShowToppings,
                onChanged: (v) => setState(() => _labelShowToppings = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Ghi chú')),
                value: _labelShowNote,
                onChanged: (v) => setState(() => _labelShowNote = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Số lượng (SL)')),
                value: _labelShowQty,
                onChanged: (v) => setState(() => _labelShowQty = v),
              ),
            ] else ...[
              if (_type != PosThermalConnectionType.sunmi) ...[
                if (_type != PosThermalConnectionType.imin) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<PosThermalPrinterBrand>(
                    value: _brand,
                    decoration: InputDecoration(
                      labelText: tr('Hãng máy in'),
                      border: const OutlineInputBorder(),
                    ),
                    items: PosThermalPrinterBrand.values
                        .map((b) => DropdownMenuItem(
                              value: b,
                              child: Text(tr(b.label)),
                            ))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _brand = v);
                    },
                  ),
                ],
                const SizedBox(height: 10),
                DropdownButtonFormField<PosThermalTextMode>(
                  value: _textMode,
                  decoration: InputDecoration(
                    labelText: tr('Chế độ chữ'),
                    helperText: tr(
                        'XP-80C / Zywell: «In ảnh» hoặc «Tự động». UTF-8 thường lỗi font tiếng Việt.'),
                    border: const OutlineInputBorder(),
                  ),
                  items: PosThermalTextMode.values
                      .map((m) => DropdownMenuItem(
                            value: m,
                            child: Text(tr(m.label)),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _textMode = v);
                  },
                ),
              ],
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _paperSize,
                decoration: InputDecoration(
                  labelText: tr('Khổ giấy'),
                  border: const OutlineInputBorder(),
                ),
                items: [
                  DropdownMenuItem(value: 'K58', child: Text(tr('K58 (58mm)'))),
                  DropdownMenuItem(value: 'K80', child: Text(tr('K80 (80mm)'))),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _paperSize = v);
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _feedBeforeCut,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: tr('Số dòng đẩy giấy sau khi in'),
                  helperText: tr(
                      '1 dòng ≈ 3mm. V2s xé tay: thử 8–12 để lộ chữ khỏi nắp đầu in.'),
                  border: const OutlineInputBorder(),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('In bếp: cắt từng món')),
                subtitle: Text(tr('Mỗi món một phiếu — bếp treo/giao từng phần')),
                value: _cutPerItem,
                onChanged: (v) => setState(() => _cutPerItem = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Mở két tiền khi in hóa đơn')),
                value: _openCashDrawer,
                onChanged: (v) => setState(() => _openCashDrawer = v),
              ),
              if (_openCashDrawer)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Chỉ mở két với tiền mặt')),
                  value: _openDrawerCashOnly,
                  onChanged: (v) => setState(() => _openDrawerCashOnly = v),
                ),
              if (_openCashDrawer)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Chân mở két')),
                  subtitle: Text(tr('Két không bật thì thử đổi chân')),
                  trailing: DropdownButton<int>(
                    value: _cashDrawerPin,
                    items: [
                      DropdownMenuItem(value: 0, child: Text(tr('Chân 2 (phổ biến)'))),
                      DropdownMenuItem(value: 1, child: Text(tr('Chân 5'))),
                    ],
                    onChanged: (v) => setState(() => _cashDrawerPin = v ?? 0),
                  ),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Bip loa máy in khi in')),
                value: _beepOnPrint,
                onChanged: (v) => setState(() => _beepOnPrint = v),
              ),
            ],
            const SizedBox(height: 8),
            Text(tr('Vai trò chứng từ'),
                style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final role in roleOptions)
                  FilterChip(
                    label: Text(tr(PosLocalPrinterRoles.label(role))),
                    selected: _roles.contains(role),
                    onSelected: (on) {
                      setState(() {
                        if (on) {
                          _roles.add(role);
                        } else {
                          _roles.remove(role);
                        }
                      });
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (!kIsWeb) _shareSection(),
          ],
                  ),
                ),
              ),
              OutlinedButton.icon(
              onPressed: _testing ? null : _testPrint,
              icon: _testing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.print),
              label: Text(tr('In thử')),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _save,
              style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
              child: Text(tr('Lưu')),
            ),
            ],
          ),
        ),
      ),
    );
  }
}

String _newId() {
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  return 'loc-$t';
}

/// Tên máy chứa IP cũ → thay bằng IP mới (tên khác giữ nguyên).
String posPrinterNameForHost(String name, String? oldHost, String? newHost) {
  final o = (oldHost ?? '').trim();
  final n = (newHost ?? '').trim();
  if (o.isEmpty || n.isEmpty || o == n) return name;
  return name.replaceAll(RegExp('${RegExp.escape(o)}(?![0-9])'), n);
}
