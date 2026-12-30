import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../models/pos_store_printer.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../utils/app_error_utils.dart';
import '../../utils/pos_device_identity.dart';
import '../../utils/permission_navigation.dart';
import '../../services/api_service.dart';
import '../../services/desktop_shell.dart';
import '../../utils/pos_windows_spooler.dart';
import '../../services/branch_session.dart';
import '../../services/pos_print_agent_service.dart';
import '../../services/signalr_service.dart';
import '../../utils/pos_print_agent_settings.dart';
import '../../utils/pos_print_role.dart';
import '../../utils/pos_barcode_print.dart';
import '../../utils/pos_label_printer_settings.dart';
import '../../utils/pos_local_printers_store.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../utils/pos_print_device_scope.dart';
import '../../utils/pos_printer_readiness.dart';
import '../../utils/pos_thermal_printer_service.dart';
import '../../utils/pos_thermal_printer_settings.dart';
import '../../utils/pos_store_printer_mapper.dart';
import '../../utils/pos_usb_printer.dart';
import '../../utils/pos_usb_labels.dart';
import '../../utils/media_query_safe_padding.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/pos_lan_printer_scan_sheet.dart';
import '../../widgets/pos/pos_web_print_agent_card.dart';
import 'pos_local_printers_screen.dart';
import 'pos_printers_tabs_screen.dart' show PosPrinterTabsScope;
import 'pos_network_report_screen.dart';
import 'pos_product_printer_assignment_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_action_fab.dart';
/// Cửa hàng có ≥ 2 chi nhánh (người dùng được xem) → hiện ô / nhãn chi nhánh của máy in.
bool _multiBranchStore() =>
    BranchSession.instance.usesBranches && BranchSession.instance.branches.length >= 2;

/// Nhãn nhỏ dưới tên máy: chi nhánh (cửa hàng nhiều chi nhánh) + mã máy in khớp file Excel.
List<String> _printerScopeTags(PosStorePrinter p) => [
      if (_multiBranchStore())
        p.branchId == null
            ? tr('Dùng chung mọi chi nhánh')
            : (p.branchName ?? BranchSession.instance.nameOf(p.branchId)),
      if ((p.slotCode ?? '').isNotEmpty) tr(PosPrinterSlotCode.labelOf(p.slotCode)),
    ];

/// Quản lý máy in cloud + vai trò từng máy + Print Agent.
class PosStorePrintersScreen extends StatefulWidget {
  const PosStorePrintersScreen({
    super.key,
    this.embeddedInSettings = false,
  });

  /// Hub thiết lập đã có AppBar ngoài — ẩn AppBar trong để tránh tràn tiêu đề.
  final bool embeddedInSettings;

  @override
  State<PosStorePrintersScreen> createState() => _PosStorePrintersScreenState();
}

class _PosStorePrintersScreenState extends State<PosStorePrintersScreen> {
  final _api = ApiService();
  List<PosStorePrinter> _printers = [];
  List<PosPrinterRoute> _routes = [];
  PosPrintAgentSettings _agent = const PosPrintAgentSettings();
  bool _loading = true;
  bool _savingRoutes = false;
  bool _agentsLoading = false;

  /// Đang mở menu ⋮ của một máy in → hoãn dựng lại màn (poll Agent 8 giây / heartbeat).
  /// PopupMenuButton bị dựng lại trong lúc menu mở thì bỏ luôn lựa chọn — trước đây bấm
  /// «In thử qua cloud» / «Sửa» không có phản hồi gì.
  bool _menuOpen = false;
  bool _rebuildPending = false;

  @override
  void setState(VoidCallback fn) {
    if (_menuOpen) {
      fn();
      _rebuildPending = true;
      return;
    }
    super.setState(fn);
  }

  void _menuClosed() {
    _menuOpen = false;
    if (_rebuildPending && mounted) {
      _rebuildPending = false;
      super.setState(() {});
    }
  }
  List<Map<String, String>> _btDevices = [];
  /// Máy in đã cấu hình trên thiết bị này (chọn nhanh cho Agent).
  List<PosLocalPrinterProfile> _localPrinters = [];
  List<_OnlinePrintAgent> _onlineAgents = [];
  bool _multiAgent = false;
  bool _hasPrinterConflict = false;
  bool _agentAssignBusy = false;

  /// Windows: máy in văn phòng (A4 / A5) đã cài trên máy tính này.
  List<PosWinPrinter> _officePrinters = const [];
  bool _autoStart = false;
  Timer? _agentPoll;
  String? _myDeviceId;

  /// Mã thiết bị gắn với máy in tích hợp (Sunmi / iMin) — trùng ownerDeviceId của máy in nội bộ.
  String _printerOwnerId = '';
  StreamSubscription<Map<String, dynamic>>? _agentHbSub;
  /// Máy in sẵn sàng trên thiết bị này (USB hiện diện / Sunmi OK / LAN ping…).
  final Set<String> _readyPrinterIds = {};
  /// Máy đã cấu hình nhưng mất cổng / không ping được.
  final Set<String> _lostPrinterIds = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    if (DesktopShell.supported) unawaited(_loadDesktop());
    // Bluetooth scan chậm — không chặn UI.
    if (!kIsWeb) {
      unawaited(PosThermalPrinterService.listBluetoothDevices(askPermission: false)
          .then((d) {
        if (mounted) setState(() => _btDevices = d);
      }));
    }
    _agentPoll = Timer.periodic(const Duration(seconds: 8), (_) {
      if (mounted && !_loading && !_agentsLoading) {
        unawaited(_loadOnlineAgents(silent: true));
      }
    });
    _agentHbSub = SignalRService().onPrintAgentHeartbeat.listen((data) {
      if (!mounted) return;
      unawaited(_onAgentHeartbeatEvent(data));
    });
  }

  Future<void> _onAgentHeartbeatEvent(Map<String, dynamic> data) async {
    final deviceId =
        (data['deviceId'] ?? data['DeviceId'])?.toString() ?? '';
    final forceStop = data['forceStop'] == true || data['ForceStop'] == true;
    final isOnlineFlag =
        data['isOnline'] == true || data['IsOnline'] == true;

    if (forceStop &&
        !isOnlineFlag &&
        deviceId.isNotEmpty &&
        deviceId == _myDeviceId) {
      // Chỉ đồng bộ UI — PosPrintAgentService đã tắt Agent + toast.
      _agent = await PosPrintAgentSettings.load();
      if (mounted) setState(() {});
    }

    // Cập nhật list ngay từ SignalR — không chờ API / không forceRegister
    // (tránh vòng lặp heartbeat → register → heartbeat làm Agent nghẽn, job hóa đơn «trôi»).
    if (mounted && deviceId.isNotEmpty) {
      _upsertAgentFromHeartbeat(data, online: isOnlineFlag);
    }
  }

  void _upsertAgentFromHeartbeat(
    Map<String, dynamic> data, {
    required bool online,
  }) {
    final deviceId =
        (data['deviceId'] ?? data['DeviceId'])?.toString() ?? '';
    if (deviceId.isEmpty) return;

    final names = <String>[];
    final ids = <String>[];
    final rawIds = data['printerIds'] ?? data['PrinterIds'];
    if (rawIds is List) {
      for (final id in rawIds) {
        final pid = id.toString();
        if (pid.isEmpty) continue;
        ids.add(pid);
        final p = _printers.where((x) => x.id == pid).firstOrNull;
        if (p != null) names.add(p.name);
      }
    }

    final account = (data['employeeName'] ??
            data['EmployeeName'] ??
            data['accountLabel'] ??
            '')
        .toString()
        .trim();

    // Heartbeat online nhưng printerIds rỗng tạm thời → giữ chip cũ (tránh chấm
    // Online nhấp nháy «Chưa có Agent» đến khi reload API).
    final existing = _onlineAgents
        .where((a) => a.deviceId == deviceId)
        .firstOrNull;
    final keepIds = online &&
            ids.isEmpty &&
            existing != null &&
            existing.printerIds.isNotEmpty;
    final effectiveIds = keepIds ? existing.printerIds : ids;
    final effectiveNames = keepIds
        ? (existing.printerNames.isNotEmpty
            ? existing.printerNames
            : names)
        : names;

    final agent = _OnlinePrintAgent(
      deviceId: deviceId,
      deviceName: (data['deviceName'] ?? data['DeviceName'])?.toString() ?? '',
      accountDisplay: account.isNotEmpty ? account : 'Agent',
      printerNames: effectiveNames,
      printerIds: effectiveIds,
      isOnline: online,
      lastHeartbeatAt: DateTime.now().toUtc(),
    );

    setState(() {
      final next = List<_OnlinePrintAgent>.from(_onlineAgents);
      final idx = next.indexWhere((a) => a.deviceId == deviceId);
      if (!online) {
        if (idx >= 0) next.removeAt(idx);
      } else if (idx >= 0) {
        next[idx] = agent;
      } else {
        next.insert(0, agent);
      }
      _onlineAgents = next;
      _multiAgent = next.length > 1;
    });
  }

  /// Máy cloud / Agent — chỉ hiện khi có Agent đang nhận (kể cả LAN/WiFi).
  List<PosStorePrinter> get _cloudAgentPrinters => _printers.where((p) {
        if (!p.isCloudAgentPrinter) return false;
        final covered = _onlineAgents.any((a) => a.coversPrinter(p.id));
        final mine =
            _agent.enabled && _agent.assignedPrinterIds.contains(p.id);
        return covered || mine;
      }).toList();

  /// Máy cloud tồn tại nhưng không Agent nào nhận — "mồ côi".
  List<PosStorePrinter> get _orphanCloudPrinters => _printers.where((p) {
        if (!p.isCloudAgentPrinter) return false;
        final covered = _onlineAgents.any((a) => a.coversPrinter(p.id));
        final mine =
            _agent.enabled && _agent.assignedPrinterIds.contains(p.id);
        return !covered && !mine;
      }).toList();

  /// Máy cloud không ai đang chia sẻ nhưng còn vai trò in: máy chủ vẫn xếp lệnh in vào → «In treo».
  /// Trước đây bị ẩn khỏi danh sách (demopos: Xprinter vai trò Hóa đơn, mỗi lần thanh toán treo thêm
  /// 1 bill mà không có chỗ nào để tắt).
  List<PosStorePrinter> get _orphanRolePrinters {
    final shown = _cloudAgentPrinters.map((p) => p.id).toSet();
    return _printers
        .where((p) =>
            p.isCloudAgentPrinter &&
            p.isActive &&
            !shown.contains(p.id) &&
            _rolesForPrinter(p.id).isNotEmpty)
        .toList();
  }

  /// Thêm/sửa máy cửa hàng: quyền module, không khóa theo công tắc Agent.
  /// Thêm / sửa / xóa / vai trò / gán món: cần quyền Sửa «Máy in» (server cũng chặn).
  /// Trước luôn true → tài khoản chỉ Xem vẫn thấy nút, bấm Lưu mới bị server từ chối.
  bool get _canManageCloudPrinters =>
      Provider.of<PermissionProvider>(context, listen: false).canEdit('PosPrinters');

  bool _agentCoversPrinter(String printerId) =>
      _onlineAgents.any((a) => a.coversPrinter(printerId));

  @override
  void dispose() {
    _agentPoll?.cancel();
    _agentHbSub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _agent = await PosPrintAgentSettings.load()
          .timeout(const Duration(seconds: 3), onTimeout: () => _agent);
      // Trình duyệt không in hộ được: bản web cũ lỡ cho bật chia sẻ → coi như tắt.
      if (kIsWeb) _agent = _agent.copyWith(enabled: false);
      _myDeviceId = await PosPrintOrchestrator.stableDeviceId()
          .timeout(const Duration(seconds: 3), onTimeout: () => _myDeviceId ?? '');
      if (_myDeviceId != null && _myDeviceId!.isEmpty) _myDeviceId = null;
      _printerOwnerId = await PosPrintDeviceScope.myDeviceId()
          .timeout(const Duration(seconds: 3), onTimeout: () => _printerOwnerId);

      try {
        _localPrinters = await PosLocalPrintersStore.instance.loadAll();
      } catch (_) {
        _localPrinters = [];
      }

      final results = await Future.wait([
        // Thiết lập: thấy máy in mọi chi nhánh (máy chủ vẫn giới hạn theo chi nhánh được xem).
        _api.getPosStorePrinters(allBranches: true),
        _api.getPosPrinterRoutes(),
      ]).timeout(
        const Duration(seconds: 12),
        onTimeout: () => <Map<String, dynamic>>[
          {'isSuccess': false, 'message': 'Hết thời gian tải máy in'},
          {'isSuccess': false},
        ],
      );
      if (!mounted) return;
      final pr = results[0];
      final rt = results[1];

      if (pr['isSuccess'] == true) {
        final raw = pr['data'];
        final list = raw is List
            ? raw
            : (raw is Map && raw['items'] is List
                ? raw['items'] as List
                : const []);
        _printers = list
            .whereType<Map>()
            .map((e) => PosStorePrinter.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.id.isNotEmpty)
            .toList();
      }
      if (_printers.isEmpty &&
          PosPrintOrchestrator.instance.printers.isNotEmpty) {
        _printers = List.from(PosPrintOrchestrator.instance.printers);
      }
      if (pr['isSuccess'] != true && _printers.isEmpty && mounted) {
        NotificationOverlayManager().showWarning(
          title: 'Không tải danh sách máy in',
          message: pr['message']?.toString() ?? 'Kéo xuống để thử lại',
        );
      }

      if (rt['isSuccess'] == true && rt['data'] is List) {
        _routes = (rt['data'] as List)
            .whereType<Map>()
            .map((e) => PosPrinterRoute.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (e) {
      debugPrint('PosStorePrintersScreen._load: $e');
      if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không tải được máy in',
          message: AppErrorUtils.userMessage(e),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
      if (mounted) {
        await _loadOnlineAgents(silent: true);
        // Không tự xoá máy cloud «trùng máy nội bộ»: Agent máy khác tạm tắt vẫn bị coi là
        // không ai nhận → mất máy in của máy đó. Dọn tay ở mục «máy in mồ côi».
      }
      unawaited(PosPrintOrchestrator.instance.refreshConfig(force: true));
      unawaited(_refreshPrinterReadiness());
    }
  }

  Future<void> _linkLocalToStorePrinter(
    PosLocalPrinterProfile local,
    String storePrinterId,
  ) async {
    if (storePrinterId.isEmpty) return;
    if (local.storePrinterId == storePrinterId) return;
    final next = await PosLocalPrintersStore.instance.upsert(
      local.copyWith(storePrinterId: storePrinterId),
      syncServer: false,
    );
    final i = _localPrinters.indexWhere((p) => p.id == local.id);
    if (i >= 0) {
      _localPrinters[i] = next;
    }
  }

  /// Chỉ probe/report máy gán Agent trên thiết bị này — A7 thu ngân không
  /// được ghi Offline nhầm cho máy USB đang gắn ở A6.
  Future<void> _refreshPrinterReadiness() async {
    if (kIsWeb || !mounted) return;
    final targets = _printers
        .where((p) =>
            !p.isDeviceLocal &&
            _agent.enabled &&
            _agent.assignedPrinterIds.contains(p.id))
        .toList();
    if (targets.isEmpty) {
      if (mounted &&
          (_readyPrinterIds.isNotEmpty || _lostPrinterIds.isNotEmpty)) {
        setState(() {
          _readyPrinterIds.clear();
          _lostPrinterIds.clear();
        });
      }
      return;
    }

    final usbList = await PosPrinterReadiness.listUsbDevices();
    final ready = <String>{};
    final lost = <String>{};
    for (final p in targets) {
      final local =
          await PosLocalPrintersStore.instance.resolveForStorePrinter(p);
      final ok = p.isLabelPrinter
          ? await PosPrinterReadiness.probePort(
              connectionType: (local?.toLabelSettings() ?? toLabelSettings(p))
                  .connectionType,
              usbDeviceName:
                  (local?.toLabelSettings() ?? toLabelSettings(p)).usbDeviceName,
              lanHost: (local?.toLabelSettings() ?? toLabelSettings(p)).lanHost,
              lanPort: (local?.toLabelSettings() ?? toLabelSettings(p)).lanPort,
              bluetoothAddress: (local?.toLabelSettings() ?? toLabelSettings(p))
                  .bluetoothAddress,
              usbList: usbList,
            )
          : await PosPrinterReadiness.probePort(
              connectionType:
                  (local?.toThermalSettings() ?? toThermalSettings(p))
                      .connectionType,
              usbDeviceName:
                  (local?.toThermalSettings() ?? toThermalSettings(p))
                      .usbDeviceName,
              lanHost:
                  (local?.toThermalSettings() ?? toThermalSettings(p)).lanHost,
              lanPort:
                  (local?.toThermalSettings() ?? toThermalSettings(p)).lanPort,
              bluetoothAddress:
                  (local?.toThermalSettings() ?? toThermalSettings(p))
                      .bluetoothAddress,
              usbList: usbList,
            );
      if (ok) {
        ready.add(p.id);
        unawaited(_api.reportPosPrinterHealth(p.id, status: 'Online'));
      } else {
        lost.add(p.id);
        unawaited(_api.reportPosPrinterHealth(
          p.id,
          status: 'Offline',
          errorMessage: 'Mất kết nối nội bộ trên máy Agent',
        ));
      }
    }
    if (!mounted) return;
    setState(() {
      _readyPrinterIds
        ..clear()
        ..addAll(ready);
      _lostPrinterIds
        ..clear()
        ..addAll(lost);
    });
  }

  Future<void> _loadOnlineAgents({bool silent = false}) async {
    if (_agentsLoading) return;
    _agentsLoading = true;
    try {
      // Chỉ đăng ký lại khi user bấm tải lại (không silent) — silent poll/heartbeat
      // không được gọi forceRegister (gây bão heartbeat, claim/in hóa đơn bị nghẽn).
      if (!silent &&
          _agent.enabled &&
          PosPrintAgentService.instance.isRunning) {
        await PosPrintAgentService.instance
            .forceRegister(refreshPrinters: false);
      }

      // Lấy tất cả rồi lọc — tránh onlineOnly rỗng do timezone server cũ.
      final res = await _api
          .getPosPrintAgents(onlineOnly: false, staleSeconds: 240)
          .timeout(
        const Duration(seconds: 8),
        onTimeout: () => {
          'isSuccess': false,
          'message': 'Máy chủ trả lời chậm. Thử lại sau ít phút.',
        },
      );
      if (!mounted) return;

      List<_OnlinePrintAgent> parseAgents(Map data) {
        final raw = data['agents'] ?? data['Agents'];
        return (raw is List ? raw : const [])
            .whereType<Map>()
            .map((e) => _OnlinePrintAgent.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }

      bool isFresh(_OnlinePrintAgent a) {
        if (a.isOnline) return true;
        final hb = a.lastHeartbeatAt;
        if (hb == null) return false;
        return DateTime.now().toUtc().difference(hb.toUtc()).inSeconds.abs() <
            240;
      }

      if (res['isSuccess'] != true || res['data'] is! Map) {
        if (!silent) {
          NotificationOverlayManager().showWarning(
            title: 'Không tải được thiết bị đang chia sẻ',
            message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
          );
        }
        return; // giữ list SignalR
      }

      final data = res['data'] as Map;
      final list = parseAgents(data).where(isFresh).toList();

      // Ưu tiên SignalR (chip/tươi) khi API trả agent online nhưng printerIds trống.
      final merged = <String, _OnlinePrintAgent>{};
      for (final a in list) {
        merged[a.deviceId] = a;
      }
      for (final a in _onlineAgents) {
        if (!a.isOnline) continue;
        final cur = merged[a.deviceId];
        if (cur == null) {
          merged[a.deviceId] = a;
        } else if (cur.printerIds.isEmpty && a.printerIds.isNotEmpty) {
          merged[a.deviceId] = _OnlinePrintAgent(
            deviceId: cur.deviceId,
            deviceName: cur.deviceName.isNotEmpty ? cur.deviceName : a.deviceName,
            accountDisplay: cur.accountDisplay.isNotEmpty
                ? cur.accountDisplay
                : a.accountDisplay,
            printerNames: a.printerNames,
            printerIds: a.printerIds,
            isOnline: true,
            lastHeartbeatAt: cur.lastHeartbeatAt ?? a.lastHeartbeatAt,
          );
        }
      }

      if (_agent.enabled &&
          PosPrintAgentService.instance.isRunning &&
          PosPrintAgentService.instance.isRegistered &&
          (_myDeviceId ?? '').isNotEmpty &&
          !merged.containsKey(_myDeviceId)) {
        final names = _printers
            .where((p) => _agent.assignedPrinterIds.contains(p.id))
            .map((p) => p.name)
            .toList();
        merged[_myDeviceId!] = _OnlinePrintAgent(
          deviceId: _myDeviceId!,
          deviceName: 'Máy này',
          accountDisplay: _accountLabelForHeartbeat().isNotEmpty
              ? _accountLabelForHeartbeat()
              : 'Agent local',
          printerNames: names,
          printerIds: List<String>.from(_agent.assignedPrinterIds),
          isOnline: true,
          lastHeartbeatAt: DateTime.now().toUtc(),
        );
      }

      // deviceId heartbeat có thể khác _myDeviceId (android.id ngắn) — vẫn giữ.
      if (!mounted) return;
      setState(() {
        _onlineAgents = merged.values.toList();
        _multiAgent = _onlineAgents.length > 1;
        _hasPrinterConflict = data['hasPrinterConflict'] == true;
      });
    } catch (e) {
      debugPrint('PosStorePrintersScreen._loadOnlineAgents: $e');
    } finally {
      _agentsLoading = false;
    }
  }

  /// Tắt Agent trên máy khác (cùng cửa hàng) — không cần cầm máy đó.
  Future<void> _forceOfflineAgent(_OnlinePrintAgent a) async {
    if (a.deviceId.isEmpty || a.deviceId == _myDeviceId) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tắt chia sẻ máy in ở thiết bị kia?')),
        content: Text(tr('«${a.deviceName.isNotEmpty ? a.deviceName : 'Máy POS'}» sẽ không in hộ máy khác nữa.\n'
          'Chỉ nên bật chia sẻ trên thiết bị đang cắm máy in.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Tắt')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.markPosPrintAgentOffline(deviceId: a.deviceId);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã tắt chia sẻ ở thiết bị kia',
        message: a.deviceName.isNotEmpty ? a.deviceName : a.accountDisplay,
      );
      await _loadOnlineAgents(silent: true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không tắt được',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  String _accountLabelForHeartbeat() {
    final u = Provider.of<AuthProvider>(context, listen: false).user;
    final parts = <String>[
      if ((u?.fullName ?? '').trim().isNotEmpty) u!.fullName.trim(),
      if ((u?.email ?? '').trim().isNotEmpty) u!.email.trim(),
    ];
    return parts.join(' · ');
  }


  Set<String> _rolesForPrinter(String printerId) => _routes
      .where((r) => r.printerId == printerId)
      .map((r) => r.documentType)
      .toSet();

  bool _printerNeedsProductAssign(PosStorePrinter p) {
    final roles = _rolesForPrinter(p.id);
    if (roles.isNotEmpty) {
      return PosLocalPrinterRoles.needsProductAssignment(roles);
    }
    return p.isLabelPrinter;
  }

  List<String> _assignRoles(PosStorePrinter p) {
    final roles = _rolesForPrinter(p.id);
    return roles.isEmpty ? p.documentTypes : roles.toList();
  }

  bool _assignIsLabel(PosStorePrinter p) => assignLaneIsLabel(
        isLabelPrinter: p.isLabelPrinter,
        roles: _assignRoles(p),
      );

  String _productAssignButtonLabel(PosStorePrinter p) {
    final purpose = purposeForAssignLane(
      isLabel: _assignIsLabel(p),
      roles: _assignRoles(p),
    );
    return switch (purpose) {
      PosAssignPrinterPurpose.kitchenSlip => 'Gán món báo bếp',
      PosAssignPrinterPurpose.kitchenLabel => 'Gán món in tem',
      PosAssignPrinterPurpose.stockIssue => 'Gán món báo kho',
      PosAssignPrinterPurpose.mixed => 'Gán sản phẩm in',
    };
  }

  Future<void> _openProductAssign(PosStorePrinter p) async {
    final isLabel = _assignIsLabel(p);
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PosPrinterManageProductsScreen(
          printerId: p.id,
          printerName: p.name,
          isLabel: isLabel,
          purpose: purposeForAssignLane(isLabel: isLabel, roles: _assignRoles(p)),
        ),
      ),
    );
  }

  Future<void> _setPrinterRole(
    String printerId,
    String docType,
    bool selected,
  ) async {
    if (!_canManageCloudPrinters) return;
    // Chỉ đổi đúng vai trò vừa bấm. Không tự tắt vai trò khác / máy khác: 2 máy cài
    // Hóa đơn thì in cả 2 — đúng như người dùng đã tick.
    _toggleRoute(docType, printerId, selected);
    await _saveRoutes(silent: true);
  }

  void _toggleRoute(String docType, String printerId, bool selected) {
    if (selected) {
      final exists = _routes.any(
          (r) => r.documentType == docType && r.printerId == printerId);
      if (!exists) {
        _routes.add(PosPrinterRoute(
          documentType: docType,
          printerId: printerId,
          defaultCopies: 1,
        ));
      }
    } else {
      _routes.removeWhere(
          (r) => r.documentType == docType && r.printerId == printerId);
    }
    setState(() {});
  }

  Future<void> _toggleAgent(bool v) async {
    final agentPrinters = _printers.where((p) => p.needsPrintAgent).toList();
    if (v) {
      if (agentPrinters.isEmpty &&
          _localPrinters.where((p) => p.enabled).isEmpty) {
        NotificationOverlayManager().showWarning(
          title: 'Chưa có máy in để chia sẻ',
          message: tr('Thêm máy in ở tab «Trên máy này» trước, rồi chọn máy in đó ở đây.'),
        );
      }

      await _loadOnlineAgents(silent: true);
      if (!mounted) return;
      final others = _onlineAgents
          .where((a) => a.deviceId != _myDeviceId && a.isOnline)
          .toList();
      if (others.isNotEmpty) {
        final lines = others
            .map((a) =>
                '• ${a.deviceName.isNotEmpty ? a.deviceName : tr('Máy')} — ${a.accountDisplay}')
            .join('\n');
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Đã có thiết bị khác chia sẻ máy in')),
            content: Text(
              tr('Một máy in chỉ nên do một thiết bị chia sẻ, nếu không dễ in trùng.\n\nĐang chia sẻ:\n$lines\n\nVẫn bật chia sẻ trên máy này?'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Hủy')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Vẫn bật')),
              ),
            ],
          ),
        );
        if (!mounted || ok != true) return;
      }

      final label = _accountLabelForHeartbeat();
      // Không tự gán chip khi bật Agent — user chọn chip thủ công.
      // (Trước đây empty → match hết máy local / cửa hàng → danh sách «nhảy» lại 6 máy.)
      _agent = _agent.copyWith(enabled: true, accountLabel: label);
    } else {
      _agent = _agent.copyWith(enabled: false);
    }
    await _agent.save();
    if (!mounted) return;
    setState(() {});
    final storeId =
        Provider.of<AuthProvider>(context, listen: false).user?.storeId;
    if (v && storeId != null && storeId.isNotEmpty) {
      await PosPrintAgentService.instance.ensureRunning(storeId);
      NotificationOverlayManager().showSuccess(
        title: 'Đã bật chia sẻ máy in',
        message: tr(DesktopShell.supported
            ? 'Đóng cửa sổ app, máy này vẫn in hộ các máy khác. App tự mở cùng Windows.'
            : 'Giữ app mở để các máy khác của quán in qua máy này.'),
      );
      if (DesktopShell.supported) {
        await DesktopShell.defaultAutoStartOn();
        await _loadDesktop();
      }
      await _loadOnlineAgents(silent: true);
    } else if (!v) {
      await PosPrintAgentService.instance.stop();
      await _loadOnlineAgents(silent: true);
    }
  }

  Future<void> _saveRoutes({bool silent = false}) async {
    setState(() => _savingRoutes = true);
    try {
      final body = _routes.map((r) => r.toJson()).toList();
      // Phạm vi lưu = máy đang hiện trên màn: máy chủ chỉ gỡ vai trò của các máy này.
      final res = await _api.savePosPrinterRoutes(
        body,
        printerIds: [for (final p in _printers) if (p.id.isNotEmpty) p.id],
      );
      if (res['isSuccess'] == true) {
        if (!silent) {
          NotificationOverlayManager().showSuccess(
            title: 'Đã lưu vai trò máy in',
            message: tr('Phân loại in đã lưu lên máy chủ'),
          );
        }
        await PosPrintOrchestrator.instance.invalidateCache();
        // Agent đang chạy: refresh chip gán máy ngay — tránh lạc máy sau đổi vai trò.
        if (PosPrintAgentService.instance.isRunning) {
          unawaited(
            PosPrintAgentService.instance.forceRegister(refreshPrinters: true),
          );
        }
      } else {
        NotificationOverlayManager().showError(
          title: 'Không lưu được vai trò',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
        await _load();
      }
    } catch (e) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được vai trò',
        message: AppErrorUtils.userMessage(e),
      );
      await _load();
    } finally {
      if (mounted) setState(() => _savingRoutes = false);
    }
  }

  Future<void> _openEditor([PosStorePrinter? existing]) async {
    final saved = await showModalBottomSheet<PosStorePrinter>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => _PrinterEditorSheet(
        existing: existing,
        btDevices: _btDevices,
        onRefreshBluetooth: () async {
          final list = await PosThermalPrinterService.listBluetoothDevices();
          if (mounted) setState(() => _btDevices = list);
          return list;
        },
      ),
    );
    if (saved != null) await _load();
  }

  /// Thao tác phụ của màn — gom vào nút nổi có chữ (trước là 5 biểu tượng không chữ trên đầu tab).
  Widget _cloudPrinterFab() => SboxActionFab(actions: [
        if (_canManageCloudPrinters)
          SboxFabAction(icon: Icons.add, label: 'Thêm máy in', onTap: () => _openEditor()),
        // Trong Thiết lập SBOX › Máy in: máy nội bộ đã là tab bên cạnh.
        if (!PosPrinterTabsScope.inTabs(context))
          SboxFabAction(
            icon: Icons.phone_android,
            label: 'Máy in trên máy này',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PosLocalPrintersScreen()),
            ).then((_) => _load()),
          ),
        SboxFabAction(
          icon: Icons.wifi_tethering,
          label: 'Mạng cửa hàng',
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const PosNetworkReportScreen()),
          ),
        ),
        if (_canManageCloudPrinters)
          SboxFabAction(
            icon: Icons.cleaning_services_outlined,
            label: 'Dọn máy in cũ',
            onTap: _cleanupStalePrinters,
          ),
        SboxFabAction(icon: Icons.refresh, label: 'Tải lại', onTap: _load),
      ]);

  /// Máy in lâu không hoạt động (cài lại app / đổi máy để lại bản ghi) → tắt, không xóa.
  Future<void> _cleanupStalePrinters() async {
    const days = 14;
    final res = await _api.getPosStalePrinters(days: days);
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không tải được',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
      return;
    }
    final list = (res['data'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    if (list.isEmpty) {
      NotificationOverlayManager().showSuccess(
        title: tr('Không có máy in cũ'),
        message: tr('Mọi máy in đều hoạt động trong $days ngày qua'),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tắt ${list.length} máy in cũ?')),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Không có lệnh in và không thiết bị nào nhận in trong $days ngày. Chỉ tắt (bật lại được), không xóa.'),
                style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final p in list)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          p['isDeviceLocal'] == true
                              ? Icons.phone_android
                              : Icons.cloud_outlined,
                          size: 18,
                        ),
                        title: Text('${p['name'] ?? ''} · ${p['connectionType'] ?? ''}'),
                        subtitle: Text(p['reason']?.toString() ?? ''),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Tắt máy cũ')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final r = await _api.deactivatePosStalePrinters(days: days);
    if (!mounted) return;
    if (r['isSuccess'] == true) {
      final n = (r['data'] is Map ? (r['data'] as Map)['deactivated'] : null) ?? list.length;
      NotificationOverlayManager().showSuccess(
        title: 'Đã tắt $n máy in cũ',
        message: 'Bật lại trong danh sách nếu cần',
      );
      unawaited(PosPrintOrchestrator.instance.refreshConfig(force: true));
      await _load();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không tắt được',
        message: r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  /// Tính một lần khi mở màn. Trước đây tính lại mỗi lần dựng: menu ⋮ / hộp thoại cũng là
  /// route trên Navigator → canPop() đổi true → cả màn dựng lại kiểu có AppBar, nút ⋮ bị hủy
  /// → bấm «In thử qua cloud», «Sửa», «Xóa» không có phản hồi.
  bool? _hideCloudChromeCached;

  bool get _hideCloudChrome =>
      _hideCloudChromeCached ??= _computeHideCloudChrome();

  bool _computeHideCloudChrome() {
    // Overlay từ «Máy in (thiết bị)» / Thiết lập in — luôn có tiêu đề + back.
    // Trong khung chính / hub (kể cả hub mở đè từ «Nhiều hơn»): đã có tiêu đề ngoài — không vẽ lần hai.
    return !HrmPageChrome.showInPageAppBar(context);
  }

  PreferredSizeWidget? _cloudPrinterAppBar({required bool denyAccess}) {
    if (_hideCloudChrome) return null;
    return AppBar(
      title: Text(
        tr('Máy in cloud'),
        overflow: TextOverflow.ellipsis,
        maxLines: 1,
      ),
      backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
      foregroundColor: SboxColors.appBarFg(SboxColors.text),
      leading: IconButton(
        icon: const Icon(Icons.arrow_back),
        tooltip: tr('Quay lại'),
        onPressed: () => Navigator.maybePop(context),
      ),
    );
  }

  Widget _chromeWrap(Widget scaffold) {
    final mq = MediaQuery.of(context);
    final view = View.of(context);
    final sysTop = view.viewPadding.top / view.devicePixelRatio;
    var top = mq.padding.top;
    if (mq.viewPadding.top > top) top = mq.viewPadding.top;
    if (sysTop > top) top = sysTop;
    if (top < 0.5) top = 36;
    return MediaQuery(
      data: mediaQueryWithSystemPadding(mq).copyWith(
        padding: mediaQueryWithSystemPadding(mq).padding.copyWith(top: top),
      ),
      child: scaffold,
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final auth = Provider.of<AuthProvider>(context);
    if (!PermissionNavigation.canAccessModule(
      'PosStorePrinters',
      allowedModules: auth.user?.allowedModules,
      perm: perm,
      role: auth.user?.role,
    )) {
      return _chromeWrap(
        Scaffold(
          backgroundColor: PosTheme.background,
          appBar: _cloudPrinterAppBar(denyAccess: true),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                tr('Gói dịch vụ chưa bao gồm Máy in cloud. Super Admin có thể bật module này trong Gói dịch vụ.'),
                textAlign: TextAlign.center,
                style: const TextStyle(color: PosTheme.textSecondary, height: 1.4),
              ),
            ),
          ),
        ),
      );
    }
    return _chromeWrap(
      Scaffold(
      backgroundColor: PosTheme.background,
      appBar: _cloudPrinterAppBar(denyAccess: false),
      floatingActionButton: _loading ? null : _cloudPrinterFab(),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                // Đáy chừa chỗ nút nổi «Thao tác».
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                // Khách hay rối «Agent / chip / nội bộ»: trang này chỉ nói về máy in DÙNG CHUNG —
                // xem máy nào đang chia sẻ trước, phần bật chia sẻ cho thiết bị này để sau.
                children: [
                  if (kIsWeb) const PosWebPrintAgentCard() else _introCard(),
                  const SizedBox(height: 12),
                  _printersSection(),
                  _orphanPrintersSection(),
                  if (_canManageCloudPrinters) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: () => _openEditor(),
                        icon: const Icon(Icons.add),
                        label: Text(tr('Thêm máy in dùng chung (LAN / Bluetooth)')),
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  _agentCard(),
                ],
              ),
            ),
    ),
    );
  }

  String _localApiConnection(PosThermalConnectionType t) => switch (t) {
        PosThermalConnectionType.bluetooth => 'Bluetooth',
        PosThermalConnectionType.lan => 'Lan',
        PosThermalConnectionType.usb => 'Usb',
        PosThermalConnectionType.sunmi => 'Sunmi',
        PosThermalConnectionType.imin => 'Imin',
      };

  /// usbDeviceName = «VID:PID:serial|/dev/bus/usb/001/007». Phần sau dấu «|»
  /// đổi mỗi lần cắm lại / khởi động lại máy, chỉ VID:PID:serial mới cố định.
  /// So cả chuỗi khiến cắm lại USB là không nhận ra máy cloud cũ → app tạo
  /// thêm một máy in trùng tên, chip Agent giữ máy cũ còn món gán máy mới
  /// (hoặc ngược lại) → job nằm hàng đợi tới khi hết hạn, không ra phiếu.
  static String _usbIdentity(String? raw) {
    final t = (raw ?? '').trim();
    if (t.isEmpty) return '';
    final pipe = t.indexOf('|');
    return (pipe > 0 ? t.substring(0, pipe) : t).toLowerCase();
  }

  bool _sameLocalConnection(PosStorePrinter p, PosLocalPrinterProfile local) {
    final conn = _localApiConnection(local.connectionType);
    if (p.connectionType != conn) return false;
    switch (conn) {
      case 'Lan':
        return (p.lanHost ?? '').trim() == (local.lanHost ?? '').trim();
      case 'Bluetooth':
        return (p.bluetoothAddress ?? '').toLowerCase() ==
            (local.bluetoothAddress ?? '').toLowerCase();
      case 'Usb':
        final a = _usbIdentity(p.usbDeviceName);
        final b = _usbIdentity(local.usbDeviceName);
        if (a.isNotEmpty && b.isNotEmpty) return a == b;
        return p.name.trim().toLowerCase() == local.name.trim().toLowerCase();
      case 'Sunmi':
      case 'Imin':
        // Máy in tích hợp: mọi thiết bị cùng tên «Máy in Sunmi» — chỉ là một máy khi cùng thiết bị.
        final owner = (p.ownerDeviceId ?? '').trim();
        return owner.isNotEmpty &&
            _printerOwnerId.isNotEmpty &&
            owner.toLowerCase() == _printerOwnerId.toLowerCase();
      default:
        return p.name.trim() == local.name.trim();
    }
  }

  PosStorePrinter? _findAgentPrinterForLocal(PosLocalPrinterProfile local) {
    // Bản cloud do «In hộ máy khác» tạo từ chính máy này — đúng tuyệt đối, không đoán theo cổng.
    final serverId = (local.storePrinterId ?? '').trim().toLowerCase();
    if (serverId.isNotEmpty) {
      for (final p in _printers) {
        if (!p.isDeviceLocal &&
            (p.sharedFromPrinterId ?? '').toLowerCase() == serverId) {
          return p;
        }
      }
    }
    for (final p in _printers) {
      if (p.isDeviceLocal) continue;
      if (_sameLocalConnection(p, local)) return p;
    }
    return null;
  }

  bool _isLocalAssignedToAgent(PosLocalPrinterProfile local) {
    final match = _findAgentPrinterForLocal(local);
    if (match == null) return false;
    return _agent.assignedPrinterIds.contains(match.id);
  }

  Future<String?> _ensureCloudPrinterFromLocal(PosLocalPrinterProfile local) async {
    final existing = _findAgentPrinterForLocal(local);
    if (existing != null) {
      // Giữ storePrinterId device-local (gán món) — không ghi đè bằng id cloud Agent.
      if ((local.storePrinterId ?? '').trim().isEmpty) {
        await _linkLocalToStorePrinter(local, existing.id);
      }
      return existing.id;
    }

    final conn = _localApiConnection(local.connectionType);
    final deviceName = (await PosDeviceIdentity.get()).name;
    final body = <String, dynamic>{
      'name': local.name.trim().isEmpty
          ? 'Máy in Agent'
          : PosDeviceIdentity.storeNameForLocalPrinter(local.name.trim(), deviceName),
      'connectionType': conn,
      'printerBrand': local.isLabel ? 'label' : local.printerBrand.key,
      'paperSize': local.isLabel ? local.labelTemplateId : local.paperSize,
      'textMode': local.isLabel ? local.labelProtocol.key : local.textMode.key,
      'bluetoothAddress':
          conn == 'Bluetooth' ? local.bluetoothAddress : null,
      'bluetoothName': conn == 'Bluetooth' ? local.bluetoothName : null,
      'lanHost': conn == 'Lan' && (local.lanHost ?? '').trim().isNotEmpty
          ? local.lanHost!.trim()
          : null,
      'lanPort': local.lanPort,
      'usbDeviceName':
          conn == 'Usb' && (local.usbDeviceName ?? '').trim().isNotEmpty
              ? local.usbDeviceName!.trim()
              : null,
      'feedBeforeCut': local.isLabel
          ? local.labelGapMm.round().clamp(1, 10)
          : local.feedBeforeCut,
      'partialCut': !local.isLabel && local.partialCut,
      'cutPerItem': !local.isLabel && local.cutPerItem,
      'openCashDrawer': !local.isLabel && local.openCashDrawer,
      'openDrawerCashOnly': local.openDrawerCashOnly,
      'beepOnPrint': !local.isLabel && local.beepOnPrint,
      'cashDrawerPin': local.cashDrawerPin,
      // Không gửi isDefault / sortOrder / kitchenCopyAll: máy chủ gộp vào máy cùng địa chỉ sẵn có thì giữ
      // nguyên (trước đây gửi isDefault:false làm mất máy in mặc định).
      'isActive': true,
      if ((conn == 'Sunmi' || conn == 'Imin') && _printerOwnerId.isNotEmpty)
        'ownerDeviceId': _printerOwnerId,
    };
    final res = await _api.createPosStorePrinter(body);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final created = PosStorePrinter.fromJson(
        Map<String, dynamic>.from(res['data'] as Map),
      );
      if (created.id.isNotEmpty) {
        // Server gộp vào máy in sẵn có cùng địa chỉ → thay dòng cũ, không thêm trùng.
        setState(() {
          _printers = [
            for (final p in _printers)
              if (p.id != created.id) p,
            created,
          ];
        });
        final note = res['message']?.toString() ?? '';
        if (note.isNotEmpty) {
          NotificationOverlayManager().showWarning(title: 'Máy in trùng địa chỉ', message: tr(note));
        }
        if ((local.storePrinterId ?? '').trim().isEmpty) {
          await _linkLocalToStorePrinter(local, created.id);
        }
        return created.id;
      }
    }
    if (mounted) {
      NotificationOverlayManager().showError(
        title: 'Không chia sẻ được máy in',
        message: res['message']?.toString() ?? local.name,
      );
    }
    return null;
  }

  Future<void> _loadDesktop() async {
    final office = [
      for (final p in await PosWindowsSpooler.listPrinterInfos())
        if (PosWinSpoolRules.isOffice(p)) p,
    ];
    final auto = await DesktopShell.autoStartEnabled();
    if (!mounted) return;
    setState(() {
      _officePrinters = office;
      _autoStart = auto;
    });
  }

  PosStorePrinter? _cloudOfficePrinter(PosWinPrinter w) => _printers
      .where((p) =>
          !p.isDeviceLocal &&
          p.isUsb &&
          (p.paperSize == 'A4' || p.paperSize == 'A5') &&
          (PosUsbSavedRef.parse(p.usbDeviceName).deviceName ?? '').toLowerCase() == w.name.toLowerCase())
      .firstOrNull;

  bool _isOfficeShared(PosWinPrinter w) {
    final p = _cloudOfficePrinter(w);
    return p != null && _agent.assignedPrinterIds.any((id) => PosPrintRole.matchesPrinterId(id, p.id));
  }

  /// Nhận / thôi nhận chứng từ A4 cho máy in văn phòng của Windows.
  Future<void> _toggleOffice(PosWinPrinter w, bool on) async {
    setState(() => _agentAssignBusy = true);
    try {
      var printer = _cloudOfficePrinter(w);
      if (on && printer == null) {
        final res = await _api.createPosStorePrinter({
          'name': w.name,
          'connectionType': 'Usb',
          'printerBrand': 'xprinter',
          'paperSize': 'A4',
          'textMode': 'auto',
          'usbDeviceName': 'win:${w.name}|${w.name}',
          'feedBeforeCut': 3,
          'isActive': true,
        });
        if (res['isSuccess'] != true || res['data'] is! Map) {
          NotificationOverlayManager().showError(
            title: 'Không thêm được máy in A4',
            message: res['message']?.toString() ?? w.name,
          );
          return;
        }
        printer = PosStorePrinter.fromJson(Map<String, dynamic>.from(res['data'] as Map));
        final added = printer;
        if (mounted) {
          setState(() => _printers = [
                for (final p in _printers)
                  if (p.id != added.id) p,
                added,
              ]);
        }
      }
      if (printer == null) return;
      final id = printer.id;
      _agent = _agent.copyWith(
        assignedPrinterIds: [
          for (final x in _agent.assignedPrinterIds)
            if (!PosPrintRole.matchesPrinterId(x, id)) x,
          if (on) id,
        ],
        accountLabel: _accountLabelForHeartbeat(),
      );
      await _agent.save();
      if (!mounted) return;
      setState(() {});
      final storeId = Provider.of<AuthProvider>(context, listen: false).user?.storeId;
      if (_agent.enabled && storeId != null && storeId.isNotEmpty) {
        await PosPrintAgentService.instance.ensureRunning(storeId, forceReregister: true);
        await _loadOnlineAgents(silent: true);
      }
    } finally {
      if (mounted) setState(() => _agentAssignBusy = false);
    }
  }

  Widget _desktopAgentOptions() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_officePrinters.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(tr('Máy in A4 trên máy tính này (hóa đơn, chứng từ khổ trang)'),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final w in _officePrinters)
                  FilterChip(
                    label: Text(w.name, style: const TextStyle(fontSize: 11)),
                    selected: _isOfficeShared(w),
                    onSelected: _agentAssignBusy || !_canManageCloudPrinters
                        ? null
                        : (v) => unawaited(_toggleOffice(w, v)),
                  ),
              ],
            ),
          ],
          if (_agent.enabled)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _autoStart,
              onChanged: (v) async {
                final ok = await DesktopShell.setAutoStart(v);
                if (ok && mounted) setState(() => _autoStart = v);
              },
              title: Text(tr('Tự mở cùng Windows')),
              subtitle: Text(tr('Bật máy tính là nhận lệnh in ngay, app nằm ở khay cạnh đồng hồ')),
            ),
        ],
      );

  Future<void> _toggleLocalAsAgent(
    PosLocalPrinterProfile local,
    bool selected,
  ) async {
    setState(() => _agentAssignBusy = true);
    try {
      var ids = List<String>.from(_agent.assignedPrinterIds);
      if (selected) {
        // Đã từng «In hộ» (có bản cloud liên kết, có thể đang tắt sau khi thôi in hộ): bật lại qua
        // máy chủ để hồi sinh đúng bản cũ kèm vai trò + món — trước đây chỉ gắn chip vào bản đang
        // tắt, máy khác không in được.
        final linkedId = (local.storePrinterId ?? '').trim().toLowerCase();
        final hasLinked = linkedId.isNotEmpty &&
            _printers.any((p) =>
                !p.isDeviceLocal &&
                (p.sharedFromPrinterId ?? '').toLowerCase() == linkedId);
        if (hasLinked && !local.isShared) {
          final roles = <String>{
            if (local.isLabel)
              PosLocalPrinterRoles.shareLabel
            else ...[
              if (local.roles.contains(PosLocalPrinterRoles.saleInvoice))
                PosLocalPrinterRoles.shareInvoice,
              if (local.roles.contains(PosLocalPrinterRoles.kitchenSlip))
                PosLocalPrinterRoles.shareKitchen,
              if (local.roles.contains(PosLocalPrinterRoles.kitchenLabel))
                PosLocalPrinterRoles.shareLabel,
            ],
          };
          if (roles.isEmpty) roles.add(PosLocalPrinterRoles.shareInvoice);
          final store = PosLocalPrintersStore.instance;
          final next = await store.upsert(local.copyWith(shareRoles: roles),
              syncServer: true);
          final share = store.lastShareResult;
          if (share != null && !share.ok) {
            NotificationOverlayManager().showError(
              title: 'Chưa bật in hộ máy khác',
              message: tr(share.message ?? ''),
            );
            return;
          }
          final i = _localPrinters.indexWhere((p) => p.id == local.id);
          if (i >= 0) _localPrinters[i] = next;
          _agent = await PosPrintAgentSettings.load();
          await _load();
          return;
        }
        final storeId = await _ensureCloudPrinterFromLocal(local);
        if (storeId == null || storeId.isEmpty) return;
        if (!ids.contains(storeId)) ids.add(storeId);
      } else {
        // Máy đang «In hộ máy khác» (bản cloud liên kết): thôi in hộ — giữ máy cloud + món đã gán
        // để bật lại không phải gán lại; máy chủ tự gỡ chip Agent.
        final localServerId = (local.storePrinterId ?? '').trim().toLowerCase();
        if (local.isShared) {
          final store = PosLocalPrintersStore.instance;
          final next = await store.upsert(local.copyWith(shareRoles: const {}),
              syncServer: true);
          final share = store.lastShareResult;
          if (share != null && !share.ok) {
            // Máy chủ vẫn để bản cloud nhận lệnh — đừng gỡ chip, không thì lệnh của máy khác treo.
            NotificationOverlayManager().showError(
              title: 'Chưa thôi in hộ',
              message: tr(share.message ?? ''),
            );
            return;
          }
          final i = _localPrinters.indexWhere((p) => p.id == local.id);
          if (i >= 0) _localPrinters[i] = next;
          _agent = await PosPrintAgentSettings.load();
          ids = List<String>.from(_agent.assignedPrinterIds);
        }
        // Gỡ chip + xóa bản cloud clone (tránh A7 vẫn thấy đủ list máy nội bộ A6).
        final removeIds = <String>[];
        for (final p in _printers) {
          if (p.isDeviceLocal || !p.requiresAgent) continue;
          if (localServerId.isNotEmpty &&
              (p.sharedFromPrinterId ?? '').toLowerCase() == localServerId) {
            ids.remove(p.id);
            continue;
          }
          if (_sameLocalConnection(p, local)) {
            ids.remove(p.id);
            removeIds.add(p.id);
          }
        }
        for (final id in removeIds) {
          try {
            await _api.deletePosStorePrinter(id);
          } catch (_) {}
        }
        if (removeIds.isNotEmpty && mounted) {
          setState(() {
            _printers =
                _printers.where((p) => !removeIds.contains(p.id)).toList();
          });
        }
      }
      _agent = _agent.copyWith(
        assignedPrinterIds: ids,
        accountLabel: _accountLabelForHeartbeat(),
      );
      await _agent.save();
      if (mounted) setState(() {});
      final storeId =
          Provider.of<AuthProvider>(context, listen: false).user?.storeId;
      if (_agent.enabled && storeId != null && storeId.isNotEmpty) {
        await PosPrintAgentService.instance
            .ensureRunning(storeId, forceReregister: true);
        await _loadOnlineAgents(silent: true);
      }
      unawaited(_refreshPrinterReadiness());
    } finally {
      if (mounted) setState(() => _agentAssignBusy = false);
    }
  }

  Widget _introCard() => Card(
        color: SboxColors.brand50,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(Icons.cloud_outlined, color: PosTheme.kiotBlue),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('Máy in cloud là máy in dùng chung'),
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: SboxColors.brand800)),
                    const SizedBox(height: 4),
                    Text(
                      tr('Thiết bị đang cắm máy in bật chia sẻ → điện thoại, máy thu ngân, web khác in nhờ qua thiết bị đó.\n'
                          'Máy in chỉ dùng trên một thiết bị thì không cần chia sẻ — xem ở tab «Trên máy này».'),
                      style: const TextStyle(fontSize: 13, height: 1.4, color: SboxColors.brand800),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

  /// Thiết bị đang chia sẻ máy [p] (Agent nhận máy đó) — để thẻ máy ghi «Chia sẻ từ …».
  String? _sharedFrom(PosStorePrinter p) {
    if (_agent.enabled && _agent.assignedPrinterIds.contains(p.id)) return tr('thiết bị này');
    for (final a in _onlineAgents) {
      if (a.coversPrinter(p.id)) return a.displayTitle;
    }
    return null;
  }

  /// Công tắc «Chia sẻ máy in của thiết bị này» + chọn máy — bản web không có (trình duyệt không in hộ được).
  List<Widget> _shareThisDevice(List<PosStorePrinter> agentPrinters) => [
        Row(
          children: [
            const Icon(Icons.hub_outlined, color: PosTheme.kiotBlue),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Chia sẻ máy in của thiết bị này'),
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 2),
                  Text(
                    tr(_agent.enabled
                        ? DesktopShell.supported
                            ? 'Đang bật — máy khác in nhờ được, đóng cửa sổ vẫn nhận lệnh'
                            : 'Đang bật — máy khác in nhờ được qua thiết bị này (giữ app mở)'
                        : 'Đang tắt — chỉ bật trên đúng 1 thiết bị đang cắm máy in'),
                    style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                  ),
                ],
              ),
            ),
            Switch(
              value: _agent.enabled,
              // Bật Agent / đổi máy chia sẻ là thiết lập máy in; người chỉ Xem vẫn tắt được Agent trên máy mình.
              onChanged: _canManageCloudPrinters || _agent.enabled ? _toggleAgent : null,
            ),
          ],
        ),
        if (_localPrinters.where((p) => p.enabled).isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            tr('Chọn máy in muốn chia sẻ'),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final local in _localPrinters.where((p) => p.enabled))
                FilterChip(
                  avatar: Icon(
                    Icons.cloud_outlined,
                    size: 16,
                    color: _isLocalAssignedToAgent(local)
                        ? Colors.white
                        : (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)),
                  ),
                  label: Text(
                    trLabel(local.name),
                    style: TextStyle(
                      fontSize: 11,
                      color: _isLocalAssignedToAgent(local)
                          ? Colors.white
                          : (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E)),
                    ),
                  ),
                  selected: _isLocalAssignedToAgent(local),
                  selectedColor: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)),
                  checkmarkColor: Colors.white,
                  backgroundColor: (SboxColors.posApp ? SboxColors.page : Color(0xFFE0F2FE)),
                  side: const BorderSide(color: (SboxColors.isBoss ? SboxColors.brand200 : const Color(0xFF7DD3FC))),
                  onSelected: _agentAssignBusy || !_canManageCloudPrinters
                      ? null
                      : (v) => unawaited(_toggleLocalAsAgent(local, v)),
                ),
            ],
          ),
        ] else if (agentPrinters.isEmpty &&
            _localPrinters.where((p) => p.enabled).isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('Thiết bị này chưa có máy in — thêm ở tab «Trên máy này» rồi chọn ở đây để chia sẻ'),
              style: const TextStyle(fontSize: 11, color: Colors.orange),
            ),
          ),
        if (DesktopShell.supported) _desktopAgentOptions(),
        if (agentPrinters.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('Đang chia sẻ ${agentPrinters.length} máy in — xem ở danh sách phía trên'),
              style: const TextStyle(fontSize: 12, color: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7))),
            ),
          ),
        if (_agent.enabled && _agent.assignedPrinterIds.isEmpty)
          Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(tr('⚠ Chưa chọn máy in nào để chia sẻ — máy khác chưa in nhờ được'),
              style: TextStyle(color: Colors.orange, fontSize: 12),
            ),
          ),
        if (_agent.enabled &&
            _agent.assignedPrinterIds.isNotEmpty &&
            PosPrintAgentService.instance.isRunning &&
            !PosPrintAgentService.instance.isRegistered)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('⚠ Chưa kết nối được máy chủ'
              '${PosPrintAgentService.instance.lastRegisterError != null ? ': ${PosPrintAgentService.instance.lastRegisterError}' : ''}'),
              style: const TextStyle(color: Colors.red, fontSize: 12),
            ),
          ),
        if (_agent.enabled &&
            _agent.assignedPrinterIds.isNotEmpty &&
            PosPrintAgentService.instance.isRunning &&
            PosPrintAgentService.instance.isRegistered)
          Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(tr('● Đang chia sẻ — sẵn sàng nhận lệnh in của máy khác'),
              style: TextStyle(color: SboxColors.okSwatch, fontSize: 12),
            ),
          ),
      ];

  Widget _agentCard() {
    // Chỉ hiện máy đã gán cho Agent này — không liệt kê cả cửa hàng.
    final agentPrinters = _printers
        .where((p) => _agent.assignedPrinterIds.contains(p.id))
        .toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!kIsWeb) ...[
              ..._shareThisDevice(agentPrinters),
              const SizedBox(height: 10),
            ],
            Row(
              children: [
                Expanded(
                  child: Text(tr('Thiết bị đang chia sẻ máy in'),
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ),
              ],
            ),
            if (_multiAgent || _hasPrinterConflict)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: SboxColors.warningSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFFDBA74)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr(_hasPrinterConflict
                          ? 'Cảnh báo: cùng một máy in đang được từ 2 thiết bị trở lên chia sẻ — dễ in trùng. Chỉ giữ 1 thiết bị.'
                          : 'Cảnh báo: đang có ${_onlineAgents.length} thiết bị bật chia sẻ. Chỉ nên bật trên thiết bị đang cắm máy in.'),
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.35,
                        color: Color(0xFF9A3412),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (_onlineAgents.any((a) => a.deviceId != _myDeviceId)) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () async {
                            final others = _onlineAgents
                                .where((a) => a.deviceId != _myDeviceId)
                                .toList();
                            for (final a in others) {
                              await _api.markPosPrintAgentOffline(
                                  deviceId: a.deviceId);
                            }
                            if (!mounted) return;
                            NotificationOverlayManager().showSuccess(
                              title: 'Đã gửi lệnh tắt chia sẻ ở các thiết bị khác',
                              message: tr('Đợi vài giây rồi tải lại trang.'),
                            );
                            await _loadOnlineAgents(silent: true);
                          },
                          icon: const Icon(Icons.power_settings_new, size: 16),
                          label: Text(tr('Tắt chia sẻ ở các thiết bị khác')),
                          style: TextButton.styleFrom(
                            foregroundColor: const Color(0xFF9A3412),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            if (_onlineAgents.isEmpty)
              Text(tr('Chưa có thiết bị nào đang chia sẻ (đều tắt hoặc đã đóng app).'),
                style: TextStyle(fontSize: 12, color: PosTheme.textSecondary),
              )
            else
              ..._onlineAgents.map((a) {
                final mine = a.deviceId == _myDeviceId;
                return Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: mine
                        ? SboxColors.successSoft
                        : SboxColors.slate50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: mine
                          ? (SboxColors.posApp ? SboxColors.brand300 : Color(0xFF86EFAC))
                          : SboxColors.slate200,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.smartphone,
                            size: 16,
                            color: mine
                                ? SboxColors.successText
                                : PosTheme.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              tr(a.displayTitle),
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: mine
                                    ? SboxColors.successText
                                    : SboxColors.text,
                              ),
                            ),
                          ),
                          if (mine)
                            Text(tr('Máy này'),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: SboxColors.successText,
                              ),
                            )
                          else
                            TextButton(
                              onPressed: _canManageCloudPrinters
                                  ? () => unawaited(_forceOfflineAgent(a))
                                  : null,
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.red.shade700,
                                padding: EdgeInsets.zero,
                                minimumSize: const Size(0, 28),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: Text(tr('Tắt'),
                                  style: TextStyle(fontSize: 12)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(tr('Tài khoản: ${a.accountDisplay}'),
                        style: const TextStyle(fontSize: 12),
                      ),
                      if (a.printerNames.isNotEmpty)
                        Text(
                          tr('Máy in: ${a.printerNames.join(', ')}'),
                          style: const TextStyle(
                            fontSize: 11,
                            color: PosTheme.textSecondary,
                          ),
                        ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  Widget _printersSection() {
    // Toàn bộ máy cloud cửa hàng — A7 thu ngân phải thấy để test/in qua Agent.
    final cloud = _cloudAgentPrinters;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('Máy in đang chia sẻ (${cloud.length})'),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            const SizedBox(height: 4),
            Text(
              tr('Mọi thiết bị của cửa hàng in được vào các máy này. Chọn vai trò in (hóa đơn, phiếu bếp…) ngay dưới tên máy.'),
              style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            if (cloud.isEmpty)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    kIsWeb
                        ? tr('Chưa có máy in nào — cài trình máy in ở khung trên, hoặc mở app SBOX trên thiết bị cắm máy in rồi bật chia sẻ.')
                        : tr('Chưa có máy in nào được chia sẻ.\n'
                            'Trên thiết bị đang cắm máy in: bật «Chia sẻ máy in của thiết bị này» ở khung cuối trang rồi chọn máy.'),
                    style: const TextStyle(color: PosTheme.textSecondary, height: 1.4),
                  ),
                  TextButton.icon(
                    onPressed: () => unawaited(_load()),
                    icon: const Icon(Icons.refresh, size: 16),
                    label: Text(tr('Tải lại danh sách')),
                  ),
                ],
              ),
            ...cloud.map(_printerTile),
            if (_orphanRolePrinters.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                tr('Máy chưa có thiết bị nhận (${_orphanRolePrinters.length})'),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: SboxColors.dangerText),
              ),
              const SizedBox(height: 4),
              Text(
                // Một chuỗi liền (không nối '...' '...') để công cụ dịch lấy đúng cả câu.
                tr('Vẫn được giao vai trò in nhưng không thiết bị nào bật chia sẻ → phiếu nằm ở «In treo». Bật chia sẻ ở thiết bị cắm máy, hoặc bỏ vai trò / xóa máy nếu không dùng nữa.'),
                style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary, height: 1.35),
              ),
              const SizedBox(height: 6),
              ..._orphanRolePrinters.map(_printerTile),
            ],
          ],
        ),
      ),
    );
  }

  Widget _orphanPrintersSection() {
    final orphans = _orphanCloudPrinters;
    if (orphans.isEmpty) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.warning_amber_rounded,
                  size: 18, color: Colors.orange.shade700),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  tr('Đã chia sẻ nhưng thiết bị chia sẻ đang tắt (${orphans.length})'),
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      color: Colors.orange.shade800),
                ),
              ),
            ]),
            const SizedBox(height: 4),
            Text(
              tr('Máy khác gửi in vào đây sẽ chờ trong hàng đợi. Mở app trên thiết bị cắm máy in và bật chia sẻ, '
                  'hoặc xóa nếu không dùng nữa.'),
              style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
            ),
            const SizedBox(height: 8),
            ...orphans.map((p) => ListTile(
                  dense: true,
                  leading: Icon(_connectionIcon(p), size: 20),
                  title: Text(p.name,
                      style: const TextStyle(fontSize: 13)),
                  subtitle: Text(
                    [p.connectionType.toUpperCase(), ..._printerScopeTags(p)].join(' · '),
                    style:
                        TextStyle(fontSize: 11, color: PosTheme.textSecondary),
                  ),
                  trailing: _canManageCloudPrinters
                      ? IconButton(
                          icon: const Icon(Icons.delete_outline,
                              color: Colors.red, size: 20),
                          tooltip: tr('Xóa máy in'),
                          onPressed: () => _deleteOrphanPrinter(p),
                        )
                      : null,
                )),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteOrphanPrinter(PosStorePrinter p) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('Xóa máy in?')),
        content: Text(tr('${p.name}\n\nKhông thiết bị nào đang chia sẻ máy này — xóa không ảnh hưởng việc in hiện tại.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('Hủy'))),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              child: Text(tr('Xóa'))),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final res = await _api.deletePosStorePrinter(p.id);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() {
        _printers.removeWhere((x) => x.id == p.id);
        _routes.removeWhere((x) => x.printerId == p.id);
      });
    }
  }

  IconData _connectionIcon(PosStorePrinter p) {
    if (p.isLabelPrinter) return Icons.label_outline;
    if (p.isSunmi) return Icons.point_of_sale_outlined;
    if (p.isLan) return Icons.wifi;
    if (p.isUsb) return PosUsbLabels.connectionName(p.usbDeviceName) == 'USB' ? Icons.usb : Icons.print;
    return Icons.bluetooth;
  }

  Widget _printerTile(PosStorePrinter p) {
    final locallyReady = _readyPrinterIds.contains(p.id);
    final locallyLost = _lostPrinterIds.contains(p.id);
    final viaAgent = _agentCoversPrinter(p.id);
    final mine =
        _agent.enabled && _agent.assignedPrinterIds.contains(p.id);
    // Danh sách trạm in tự tải lại 8 giây một lần nên tin nó; giờ «thấy máy» chỉ đọc lúc mở màn này, đứng lâu là cũ.
    final shared = viaAgent && p.healthStatus != 'Offline';
    final ready = locallyReady || (shared && !locallyLost);
    final statusColor = ready
        ? SboxColors.okSwatch
        : (locallyLost || p.healthStatus == 'Offline')
            ? Colors.red
            : SboxColors.slate500;
    final statusText = locallyLost
        ? 'Mất kết nối'
        : locallyReady
            ? 'Sẵn sàng'
            : shared
                ? 'Online'
                : (p.healthStatus == 'Offline'
                    ? 'Mất kết nối'
                    : 'Thiết bị chia sẻ đang tắt');
    final from = _sharedFrom(p);
    final isAgentCloud = !p.isDeviceLocal;
    final displayName = p.name;
    final kind = p.isLabelPrinter ? 'Tem nhãn' : p.connectionType;
    final avatarBg = ready
        ? SboxColors.successSoft
        : (locallyLost
            ? SboxColors.dangerSoft
            : (isAgentCloud ? (SboxColors.posApp ? SboxColors.page : Color(0xFFE0F2FE)) : PosTheme.kiotBlueLight));
    final avatarFg = ready
        ? SboxColors.payHover
        : (locallyLost
            ? SboxColors.dangerText
            : (isAgentCloud ? (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)) : PosTheme.kiotBlue));
    final roleKeys = p.isLabelPrinter
        ? PosLocalPrinterRoles.labelRoles
        : PosLocalPrinterRoles.receiptRoles;
    final selectedRoles = _rolesForPrinter(p.id);
    final needProducts = _printerNeedsProductAssign(p);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: CircleAvatar(
            backgroundColor: avatarBg,
            child: Icon(
              p.isDeviceLocal
                  ? Icons.phone_android
                  : (isAgentCloud
                      ? Icons.cloud_outlined
                      : _connectionIcon(p)),
              color: avatarFg,
              size: 20,
            ),
          ),
          title: Text(
            tr(mine ? '${p.name} · máy này' : p.name),
            style: TextStyle(
              color: isAgentCloud ? (SboxColors.posApp ? SboxColors.brand800 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0C4A6E)) : null,
              fontWeight: isAgentCloud ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
          subtitle: Text(
            [
              tr(kind),
              tr(statusText),
              if (from != null) '${tr('Chia sẻ từ')} $from',
              ..._printerScopeTags(p),
            ].join(' · '),
            style: TextStyle(
              fontSize: 11,
              color: ready
                  ? SboxColors.payHover
                  : (isAgentCloud ? (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0369A1)) : null),
            ),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_savingRoutes)
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              Tooltip(
                message: tr(statusText),
                child: Icon(Icons.circle, size: 10, color: statusColor),
              ),
              PopupMenuButton<String>(
                onOpened: () => _menuOpen = true,
                onCanceled: _menuClosed,
                onSelected: (a) async {
                  _menuClosed();
                  if (a == 'edit') {
                    await _openEditor(p);
                  } else if (a == 'products') {
                    await _openProductAssign(p);
                  } else if (a == 'test' || a == 'test_cloud') {
                    final locallyReadyNow = _readyPrinterIds.contains(p.id);
                    final forceCloud = a == 'test_cloud' ||
                        !locallyReadyNow ||
                        (p.needsPrintAgent &&
                            !(_agent.enabled &&
                                _agent.assignedPrinterIds.contains(p.id)));
                    final ok =
                        await PosPrintOrchestrator.instance.testPrinter(
                      p,
                      forceRemote: forceCloud,
                    );
                    if (!mounted) return;
                    if (ok) {
                      if (mine) {
                        setState(() => _readyPrinterIds.add(p.id));
                      }
                      unawaited(_refreshPrinterReadiness());
                    }
                  } else if (a == 'delete') {
                    final yes = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: Text(tr('Xóa máy in?')),
                        content: Text(trLabel(displayName)),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(c, false),
                              child: Text(tr('Hủy'))),
                          FilledButton(
                              onPressed: () => Navigator.pop(c, true),
                              child: Text(tr('Xóa'))),
                        ],
                      ),
                    );
                    if (yes == true) {
                      final deletedId = p.id;
                      final res =
                          await _api.deletePosStorePrinter(deletedId);
                      if (!mounted) return;
                      if (res['isSuccess'] == true) {
                        setState(() {
                          _printers
                              .removeWhere((x) => x.id == deletedId);
                          _routes.removeWhere(
                              (x) => x.printerId == deletedId);
                          if (_agent.assignedPrinterIds
                              .contains(deletedId)) {
                            _agent = _agent.copyWith(
                              assignedPrinterIds: _agent
                                  .assignedPrinterIds
                                  .where((id) => id != deletedId)
                                  .toList(),
                            );
                            unawaited(_agent.save());
                          }
                        });
                        NotificationOverlayManager().showSuccess(
                          title: 'Đã xóa máy in',
                          message: p.name,
                        );
                        await _load();
                      } else {
                        NotificationOverlayManager().showError(
                          title: 'Không xóa được',
                          message: res['message']?.toString() ??
                              'Kiểm tra quyền PosSell (Sửa) hoặc thử lại',
                        );
                      }
                    }
                  }
                },
                itemBuilder: (_) {
                  final locallyReadyNow = _readyPrinterIds.contains(p.id);
                  final isRemoteCloud = !locallyReadyNow ||
                      (p.needsPrintAgent &&
                          !(_agent.enabled &&
                              _agent.assignedPrinterIds.contains(p.id)));
                  return [
                    if (needProducts)
                      PopupMenuItem(
                        value: 'products',
                        child: Text(tr(_productAssignButtonLabel(p))),
                      ),
                    if (locallyReadyNow)
                      PopupMenuItem(
                          value: 'test',
                          child: Text(tr('In thử từ máy này'))),
                    PopupMenuItem(
                      value: 'test_cloud',
                      child: Text(tr(isRemoteCloud
                          ? 'In thử qua cloud'
                          : 'In thử qua cloud (máy thu ngân)')),
                    ),
                    if (_canManageCloudPrinters) ...[
                      PopupMenuItem(
                          value: 'edit', child: Text(tr('Sửa'))),
                      PopupMenuItem(
                          value: 'delete', child: Text(tr('Xóa'))),
                    ],
                  ];
                },
              ),
            ],
          ),
          onTap: _canManageCloudPrinters
              ? () => _openEditor(p)
              : () {
                  NotificationOverlayManager().show(
                    title: 'Chỉ xem',
                    message: tr(
                        'Tài khoản chỉ có quyền xem máy in — nhờ quản lý cấp quyền Sửa «Máy in» để thêm / sửa / gán món.'),
                    duration: const Duration(seconds: 3),
                  );
                },
        ),
        if (_canManageCloudPrinters) ...[
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4, bottom: 2),
            child: Text(
              tr('Vai trò in (tự lưu)'),
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: PosTheme.textSecondary,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 4, bottom: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final role in roleKeys)
                  FilterChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      tr(PosLocalPrinterRoles.label(role)),
                      style: const TextStyle(fontSize: 11),
                    ),
                    selected: selectedRoles.contains(role),
                    onSelected: _savingRoutes
                        ? null
                        : (v) => unawaited(_setPrinterRole(p.id, role, v)),
                  ),
              ],
            ),
          ),
          if (needProducts)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => unawaited(_openProductAssign(p)),
                icon: const Icon(Icons.restaurant_menu_outlined, size: 18),
                label: Text(tr(_productAssignButtonLabel(p))),
              ),
            ),
        ],
        const Divider(height: 16),
      ],
    );
  }
}

class _PrinterEditorSheet extends StatefulWidget {
  const _PrinterEditorSheet({
    this.existing,
    required this.btDevices,
    required this.onRefreshBluetooth,
  });
  final PosStorePrinter? existing;
  final List<Map<String, String>> btDevices;
  final Future<List<Map<String, String>>> Function() onRefreshBluetooth;

  @override
  State<_PrinterEditorSheet> createState() => _PrinterEditorSheetState();
}

class _PrinterEditorSheetState extends State<_PrinterEditorSheet> {
  final _api = ApiService();
  final _nameCtrl = TextEditingController();
  final _lanHostCtrl = TextEditingController();
  final _lanPortCtrl = TextEditingController(text: '9100');
  final _usbNameCtrl = TextEditingController();
  final _btMacCtrl = TextEditingController();
  String _printerKind = 'receipt';
  String _connection = 'Lan';
  String _brand = 'zywell';
  String _textMode = 'auto';
  String _paper = 'K80';
  String _templateId = 'roll_1_50x30';
  String _protocol = 'tspl';
  int _gapMm = 2;
  int _feedBeforeCut = 1;
  String? _btAddr;
  String? _btName;
  bool _isDefault = false;
  bool _openCashDrawer = false;
  bool _openDrawerCashOnly = true;
  bool _beepOnPrint = false;
  int _cashDrawerPin = 0;
  bool _cutPerItem = false;
  bool _kitchenCopyAll = false;
  bool _saving = false;
  bool _isSunmi = false;
  List<Map<String, String>> _btDevices = [];

  /// Chi nhánh của máy: '' = dùng chung mọi chi nhánh, còn lại = id chi nhánh.
  String _branchScope = '';
  String _initialBranchScope = '';

  /// Mã máy in khớp file Excel (null = không có).
  String? _slotCode;
  String? _initialSlotCode;
  List<PosPrinterSlotCode> _slotCodes = PosPrinterSlotCode.fallback;
  static List<PosPrinterSlotCode>? _slotCodesCache;

  bool get _isLabel => _printerKind == 'label';

  @override
  void initState() {
    super.initState();
    _btDevices = List.from(widget.btDevices);
    final e = widget.existing;
    if (e != null) {
      _nameCtrl.text = e.name;
      _printerKind = e.isLabelPrinter ? 'label' : 'receipt';
      _connection = e.connectionType;
      if (e.isLabelPrinter) {
        _templateId = e.paperSize;
        _protocol = e.textMode ?? 'tspl';
        _gapMm = e.feedBeforeCut.clamp(1, 10);
      } else {
        final rawBrand = (e.printerBrand ?? 'zywell').toLowerCase();
        _brand = (rawBrand.trim().isEmpty ||
                rawBrand == 'windows' ||
                rawBrand == 'auto')
            ? 'xprinter'
            : rawBrand;
        final rawMode = (e.textMode ?? 'auto').toLowerCase();
        // Agent cũ: Windows+Utf8 → chọn auto để UI khớp hành vi in ảnh.
        _textMode = (rawBrand == 'windows' || rawBrand == 'auto') &&
                rawMode == 'utf8'
            ? 'auto'
            : rawMode;
        if (!PosThermalTextMode.values.any((m) => m.key == _textMode)) {
          _textMode = 'auto';
        }
        if (!PosThermalPrinterBrand.values.any((b) => b.key == _brand)) {
          _brand = 'xprinter';
        }
        _paper = e.paperSize;
        _feedBeforeCut = e.feedBeforeCut <= 0 ? 1 : e.feedBeforeCut;
      }
      _btAddr = e.bluetoothAddress;
      _btName = e.bluetoothName;
      _btMacCtrl.text = e.bluetoothAddress ?? '';
      _lanHostCtrl.text = e.lanHost ?? '';
      _lanPortCtrl.text = '${e.lanPort}';
      _usbNameCtrl.text = e.usbDeviceName ?? '';
      _isDefault = e.isDefault;
      _openCashDrawer = e.openCashDrawer;
      _openDrawerCashOnly = e.openDrawerCashOnly;
      _beepOnPrint = e.beepOnPrint;
      _cashDrawerPin = e.cashDrawerPin;
      _cutPerItem = e.cutPerItem;
      _kitchenCopyAll = e.kitchenCopyAll;
      _slotCode = PosPrinterSlotCode.byCode(e.slotCode)?.code ?? e.slotCode;
    }
    // Máy mới: mặc định chi nhánh đang thao tác; máy cũ: chi nhánh đang lưu (null = dùng chung).
    final branchId = e != null ? e.branchId : BranchSession.instance.writeBranchId;
    final known = BranchSession.instance.branches
        .where((b) => b.id.toLowerCase() == (branchId ?? '').toLowerCase())
        .firstOrNull;
    _branchScope = known?.id ?? branchId ?? '';
    _initialBranchScope = _branchScope;
    _initialSlotCode = _slotCode;
    if (_slotCodesCache != null) _slotCodes = _slotCodesCache!;
    unawaited(_loadSlotCodes());
    PosThermalPrinterService.isSunmiDevice().then((v) {
      if (mounted) setState(() => _isSunmi = v);
    });
  }

  /// Danh sách mã từ máy chủ; lỗi / máy chủ cũ → giữ danh sách cứng (giống hệt máy chủ).
  Future<void> _loadSlotCodes() async {
    if (_slotCodesCache != null) return;
    final res = await _api.getPosPrinterSlotCodes();
    if (res['isSuccess'] != true || res['data'] is! List) return;
    final list = [
      for (final e in (res['data'] as List).whereType<Map>())
        PosPrinterSlotCode.fromJson(Map<String, dynamic>.from(e)),
    ].where((c) => c.code.isNotEmpty).toList();
    if (list.isEmpty) return;
    _slotCodesCache = list;
    if (mounted) setState(() => _slotCodes = list);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _lanHostCtrl.dispose();
    _lanPortCtrl.dispose();
    _usbNameCtrl.dispose();
    _btMacCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanLanPrinters() async {
    final hit = await showPosLanPrinterScanSheet(context);
    if (hit == null || !mounted) return;
    setState(() {
      _lanHostCtrl.text = hit.host;
      _lanPortCtrl.text = '${hit.port}';
      if (hit.brand != PosThermalPrinterBrand.generic) {
        _brand = hit.brand.key;
      }
      if (_nameCtrl.text.trim().isEmpty) {
        _nameCtrl.text = hit.brand == PosThermalPrinterBrand.generic
            ? 'LAN ${hit.host}'
            : '${hit.brand.label} ${hit.host}';
      }
    });
  }

  bool get _windowsPrinter => PosUsbLabels.connectionName(_usbNameCtrl.text) != 'USB';

  Future<void> _pickUsbPort() async {
    if (!PosUsbPrinter.isSupported) return;
    final list = await PosUsbPrinter.listDevices();
    if (!mounted) return;
    if (list.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: PosUsbPrinter.usesWindowsSpooler ? 'Chưa có máy in nào trong Windows' : 'Không thấy cổng USB',
        message: tr(PosUsbPrinter.usesWindowsSpooler
            ? 'Thêm máy in (USB hoặc mạng LAN) trong Cài đặt Windows, rồi thử lại'
            : 'Cắm máy in USB, bật nguồn, rồi thử lại'),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                tr(PosUsbPrinter.usesWindowsSpooler ? 'Chọn máy in trên Windows' : 'Chọn cổng USB'),
                style: const TextStyle(
                    fontSize: 18, fontWeight: FontWeight.w600),
              ),
            ),
            ...list.map(
              (d) => ListTile(
                leading: Icon(PosUsbPrinter.usesWindowsSpooler ? Icons.print : Icons.usb),
                title: Text(PosUsbLabels.title(d)),
                subtitle: Text(PosUsbLabels.subtitle(d)),
                onTap: () async {
                  var device = d;
                  if (!device.hasPermission) {
                    await PosUsbPrinter.requestPermission(device);
                  }
                  if (!mounted) return;
                  setState(() {
                    _usbNameCtrl.text = device.savedRef;
                    if (_nameCtrl.text.trim().isEmpty) {
                      _nameCtrl.text = PosUsbLabels.title(device);
                    }
                    final b = PosUsbLabels.brandEnum(
                      vendorId: device.vendorId,
                      manufacturer: device.manufacturerName,
                      product: device.productName,
                    );
                    if (b != null) _brand = b.key;
                  });
                  Navigator.pop(ctx);
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _pickBluetooth() async {
    _btDevices = await widget.onRefreshBluetooth();
    if (!mounted) return;
    setState(() {});
    if (_btDevices.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không tìm thấy máy in BT',
        message: tr('Ghép máy in trong Cài đặt Android → Bluetooth, rồi bấm Làm mới'),
      );
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.all(16),
              child: Text(tr('Chọn máy in Bluetooth'),
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            ..._btDevices.map(
              (d) => ListTile(
                title: Text(trLabel(d['name'] ?? 'Máy in')),
                subtitle: Text(trLabel(d['address'] ?? '')),
                onTap: () {
                  setState(() {
                    _btAddr = d['address'];
                    _btName = d['name'];
                    _btMacCtrl.text = d['address'] ?? '';
                  });
                  Navigator.pop(ctx);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) return;

    if (_connection == 'Bluetooth') {
      final mac = _btMacCtrl.text.trim().isNotEmpty
          ? _btMacCtrl.text.trim()
          : _btAddr;
      if (mac == null || mac.isEmpty) {
        NotificationOverlayManager().showError(
          title: 'Thiếu Bluetooth',
          message: tr('Chọn hoặc nhập địa chỉ MAC máy in'),
        );
        return;
      }
      _btAddr = mac;
    }
    if (_connection == 'Lan' && _lanHostCtrl.text.trim().isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Thiếu IP',
        message: tr('Nhập địa chỉ IP máy in LAN'),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final body = <String, dynamic>{
        'name': name,
        'connectionType': _connection,
        'printerBrand': _isLabel
            ? 'label'
            : (_connection == 'Sunmi'
                ? 'sunmi'
                : _connection == 'Imin'
                    ? 'imin'
                    : _brand),
        'paperSize': _isLabel ? _templateId : _paper,
        'textMode': _isLabel
            ? _protocol
            : (_connection == 'Sunmi' ? 'utf8' : _textMode),
        'bluetoothAddress': _connection == 'Bluetooth' ? _btAddr : null,
        'bluetoothName': _connection == 'Bluetooth' ? _btName : null,
        'lanHost': _connection == 'Lan' && _lanHostCtrl.text.trim().isNotEmpty
            ? _lanHostCtrl.text.trim()
            : null,
        'lanPort': int.tryParse(_lanPortCtrl.text) ?? 9100,
        'usbDeviceName':
            _connection == 'Usb' && _usbNameCtrl.text.trim().isNotEmpty
                ? _usbNameCtrl.text.trim()
                : null,
        'feedBeforeCut': _isLabel ? _gapMm : _feedBeforeCut,
        'partialCut': !_isLabel,
        'cutPerItem': !_isLabel && _cutPerItem,
        'kitchenCopyAll': !_isLabel && _kitchenCopyAll,
        'openCashDrawer': !_isLabel && _openCashDrawer,
        'openDrawerCashOnly': _openDrawerCashOnly,
        'beepOnPrint': !_isLabel && _beepOnPrint,
        'cashDrawerPin': _cashDrawerPin,
        'isDefault': _isDefault,
        // Giữ thứ tự / trạng thái bật của máy đang sửa (trước đây luôn gửi 0 / true → bật lại máy đã tắt).
        'sortOrder': widget.existing?.sortOrder ?? 0,
        'isActive': widget.existing?.isActive ?? true,
      };
      if (widget.existing == null && (_connection == 'Sunmi' || _connection == 'Imin')) {
        final owner = await PosPrintDeviceScope.myDeviceId();
        if (owner.isNotEmpty) body['ownerDeviceId'] = owner;
      }
      // Chỉ gửi khi người dùng chọn / đổi: không gửi → máy chủ giữ nguyên (như bản app cũ).
      if (_multiBranchStore() &&
          (widget.existing == null || _branchScope != _initialBranchScope)) {
        body['branchScope'] = _branchScope;
      }
      if (_slotCode != _initialSlotCode) body['slotCode'] = _slotCode ?? '';
      final Map<String, dynamic> res;
      if (widget.existing != null) {
        res = await _api.updatePosStorePrinter(widget.existing!.id, body);
      } else {
        res = await _api.createPosStorePrinter(body);
      }
      if (res['isSuccess'] == true && res['data'] is Map) {
        if (!mounted) return;
        final note = res['message']?.toString() ?? '';
        if (note.isNotEmpty) {
          NotificationOverlayManager().showWarning(title: 'Máy in trùng địa chỉ', message: tr(note));
        }
        Navigator.pop(
          context,
          PosStorePrinter.fromJson(res['data'] as Map<String, dynamic>),
        );
      } else {
        NotificationOverlayManager().showError(
          title: 'Không lưu được máy in',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _branchField() {
    final branches = BranchSession.instance.branches;
    return DropdownButtonFormField<String>(
      value: _branchScope,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr('Chi nhánh'),
        border: const OutlineInputBorder(),
      ),
      items: [
        DropdownMenuItem(value: '', child: Text(tr('Dùng chung mọi chi nhánh'))),
        for (final b in branches) DropdownMenuItem(value: b.id, child: Text(b.name)),
        // Chi nhánh đang lưu không còn trong danh sách được xem — giữ để ô chọn hợp lệ.
        if (_branchScope.isNotEmpty && !branches.any((b) => b.id == _branchScope))
          DropdownMenuItem(
            value: _branchScope,
            child: Text(widget.existing?.branchName ?? _branchScope),
          ),
      ],
      onChanged: (v) => setState(() => _branchScope = v ?? ''),
    );
  }

  Widget _slotCodeField() {
    // Máy tem chỉ nhận mã Tem; máy hóa đơn / bếp nhận Bếp, Pha chế (mã đang lưu luôn giữ trong danh sách).
    final options = [
      for (final c in _slotCodes)
        if (c.isLabelLane == _isLabel || c.code == _slotCode) c,
    ];
    return DropdownButtonFormField<String?>(
      value: _slotCode,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr('Mã máy in (khớp file Excel)'),
        helperText: tr('Món nhập từ Excel ghi «KitchenA» / «Bếp A»… sẽ tự in ra máy mang mã đó.'),
        helperMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
      items: [
        DropdownMenuItem<String?>(value: null, child: Text(tr('Không có'))),
        for (final c in options)
          DropdownMenuItem<String?>(value: c.code, child: Text(tr(c.label))),
        if (_slotCode != null && !options.any((c) => c.code == _slotCode))
          DropdownMenuItem<String?>(value: _slotCode, child: Text(_slotCode!)),
      ],
      onChanged: (v) => setState(() => _slotCode = v),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final connections = <String, String>{
      'Lan': 'LAN / WiFi',
      'Bluetooth': 'Bluetooth',
      'Usb': PosUsbLabels.connectionName(_usbNameCtrl.text),
      // Hồ sơ đã là Sunmi thì luôn có mục (máy không phải Sunmi / _isSunmi chưa nạp xong) — tránh
      // giá trị Dropdown không có trong danh sách.
      if (_isSunmi || _connection == 'Sunmi') 'Sunmi': 'Sunmi (máy tích hợp)',
      // Máy in iMin là máy nội bộ của từng thiết bị — chỉ hiện để mở được hồ sơ đã có.
      if (_connection == 'Imin') 'Imin': 'iMin (máy tích hợp)',
    };

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr(widget.existing == null ? 'Thêm máy in' : 'Sửa máy in'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameCtrl,
              decoration: InputDecoration(
                labelText: tr('Tên máy in'),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            SegmentedButton<String>(
              segments: [
                ButtonSegment(value: 'receipt', label: Text(tr('Hóa đơn'))),
                ButtonSegment(value: 'label', label: Text(tr('Tem nhãn'))),
              ],
              selected: {_printerKind},
              onSelectionChanged: (s) =>
                  setState(() => _printerKind = s.first),
            ),
            if (_multiBranchStore()) ...[
              const SizedBox(height: 10),
              _branchField(),
            ],
            const SizedBox(height: 10),
            _slotCodeField(),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: _connection,
              decoration: InputDecoration(
                labelText: tr('Kết nối'),
                border: OutlineInputBorder(),
              ),
              items: connections.entries
                  .map((e) => DropdownMenuItem(
                        value: e.key,
                        child: Text(tr(e.value)),
                      ))
                  .toList(),
              onChanged: (v) => setState(() {
                _connection = v ?? 'Lan';
                if (_connection == 'Sunmi') {
                  _brand = 'sunmi';
                }
              }),
            ),
            if (_connection == 'Lan') ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _scanLanPrinters,
                icon: const Icon(Icons.wifi_tethering, size: 18),
                label: Text(tr('Quét IP Zywell / Xprinter / HPRT')),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _lanHostCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                // Bàn phím số tiếng Việt chỉ có dấu phẩy.
                inputFormatters: [FilteringTextInputFormatter(',', allow: false, replacementString: '.')],
                decoration: InputDecoration(
                  labelText: tr('IP máy in'),
                  hintText: tr('192.168.1.100'),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _lanPortCtrl,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: tr('Port (9100)'),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            if (_connection == 'Bluetooth') ...[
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
                  onPressed: _pickBluetooth,
                ),
                onTap: _pickBluetooth,
              ),
              TextField(
                controller: _btMacCtrl,
                decoration: InputDecoration(
                  labelText: tr('Địa chỉ MAC (nhập tay nếu cần)'),
                  hintText: tr('AA:BB:CC:DD:EE:FF'),
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => _btAddr = v.trim().isEmpty ? _btAddr : v.trim(),
              ),
            ],
            if (_connection == 'Usb') ...[
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr(_windowsPrinter ? 'Máy in trên Windows' : 'Cổng USB')),
                subtitle: Text(
                  tr(_usbNameCtrl.text.trim().isEmpty
                      ? (_windowsPrinter
                          ? 'Chưa chọn — bấm để liệt kê máy in đã cài trong Windows'
                          : 'Chưa chọn — bấm để liệt kê cổng đang cắm')
                      : PosUsbLabels.fromSavedRaw(_usbNameCtrl.text)),
                ),
                trailing: Icon(_windowsPrinter ? Icons.print : Icons.usb),
                onTap: _pickUsbPort,
              ),
              TextField(
                controller: _usbNameCtrl,
                decoration: InputDecoration(
                  labelText: tr(_windowsPrinter ? 'Máy in đã lưu' : 'Mã cổng đã lưu'),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
            if (_connection == 'Sunmi')
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.print, color: PosTheme.kiotBlue),
                title: Text(tr('Máy in Sunmi tích hợp')),
                subtitle: Text(tr('Tự nhận trên thiết bị Sunmi')),
              ),
            if (_isLabel) ...[
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _templateId,
                decoration: InputDecoration(
                  labelText: tr('Khổ tem'),
                  border: OutlineInputBorder(),
                ),
                items: posBarcodeLabelTemplates
                    .map((t) => DropdownMenuItem(
                          value: t.id,
                          child: Text('${tr(t.sizeLabel)} — ${trLabel(t.name)}',
                              style: const TextStyle(fontSize: 12)),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _templateId = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _protocol,
                decoration: InputDecoration(
                  labelText: tr('Giao thức'),
                  border: OutlineInputBorder(),
                ),
                items: PosLabelPrinterProtocol.values
                    .map((p) => DropdownMenuItem(
                          value: p.key,
                          child: Text(tr(p.label)),
                        ))
                    .toList(),
                onChanged: (v) {
                  if (v != null) setState(() => _protocol = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                value: _gapMm,
                decoration: InputDecoration(
                  labelText: tr('Khoảng cách tem (mm)'),
                  border: OutlineInputBorder(),
                ),
                items: [
                  DropdownMenuItem(value: 2, child: Text(tr('2 mm'))),
                  DropdownMenuItem(value: 3, child: Text(tr('3 mm'))),
                  DropdownMenuItem(value: 4, child: Text(tr('4 mm'))),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _gapMm = v);
                },
              ),
            ] else ...[
              if (_connection != 'Sunmi') ...[
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: _brand,
                  decoration: InputDecoration(
                    labelText: tr('Hãng máy in'),
                    border: OutlineInputBorder(),
                  ),
                  items: PosThermalPrinterBrand.values
                      .map((b) => DropdownMenuItem(
                            value: b.key,
                            child: Text(tr(b.label)),
                          ))
                      .toList(),
                  onChanged: (v) => setState(() => _brand = v ?? 'zywell'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: _textMode,
                  decoration: InputDecoration(
                    labelText: tr('Chế độ chữ'),
                    helperText: tr(
                        'XP-80C / Zywell: chọn «In ảnh» hoặc «Tự động» — UTF-8 hay lỗi font tiếng Việt'),
                    border: OutlineInputBorder(),
                  ),
                  items: PosThermalTextMode.values
                      .map((m) => DropdownMenuItem(
                            value: m.key,
                            child: Text(tr(m.label)),
                          ))
                      .toList(),
                  onChanged: (v) => setState(() => _textMode = v ?? 'auto'),
                ),
              ],
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _paper,
                decoration: InputDecoration(
                  labelText: tr('Khổ giấy'),
                  border: OutlineInputBorder(),
                ),
                items: [
                  DropdownMenuItem(value: 'K58', child: Text(tr('K58 (58mm)'))),
                  DropdownMenuItem(value: 'K80', child: Text(tr('K80 (80mm)'))),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _paper = v);
                },
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                value: _feedBeforeCut.clamp(1, 20),
                decoration: InputDecoration(
                  labelText: tr('Số dòng giãn cách trước khi cắt'),
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (var i = 1; i <= 10; i++)
                    DropdownMenuItem(value: i, child: Text('$i')),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _feedBeforeCut = v);
                },
              ),
            ],
            if (!_isLabel) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('In bếp: cắt từng món')),
                subtitle: Text(tr('Mỗi món một phiếu — bếp treo/giao từng phần')),
                value: _cutPerItem,
                onChanged: (v) => setState(() => _cutPerItem = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Phiếu tổng (nhận mọi món báo bếp)')),
                subtitle: Text(tr(
                    'In thêm bản sao tất cả món, kể cả món đã gán máy khác — dùng cho quầy điều phối / thu ngân')),
                value: _kitchenCopyAll,
                onChanged: (v) => setState(() => _kitchenCopyAll = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Mở két tiền khi in hóa đơn')),
                subtitle: Text(tr('ESC p / SunmiDrawer — két gắn cổng RJ11 máy in')),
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
                subtitle: Text(tr('Lệnh ESC B')),
                value: _beepOnPrint,
                onChanged: (v) => setState(() => _beepOnPrint = v),
              ),
            ],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Máy in mặc định')),
              value: _isDefault,
              onChanged: (v) => setState(() => _isDefault = v),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _saving ? null : _save,
              child: _saving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(tr('Lưu')),
            ),
          ],
        ),
      ),
    );
  }
}

class _OnlinePrintAgent {
  _OnlinePrintAgent({
    required this.deviceId,
    required this.deviceName,
    required this.accountDisplay,
    required this.printerNames,
    required this.isOnline,
    this.printerIds = const [],
    this.lastHeartbeatAt,
  });

  final String deviceId;
  final String deviceName;
  final String accountDisplay;
  final List<String> printerNames;
  final List<String> printerIds;
  final bool isOnline;
  final DateTime? lastHeartbeatAt;

  /// Tên máy ưu tiên model thiết bị; tránh hiện «SBOX POS» chung chung.
  String get displayTitle {
    final n = deviceName.trim();
    if (n.isNotEmpty &&
        n.toLowerCase() != 'sbox pos' &&
        n.toLowerCase() != 'android pos' &&
        n.toLowerCase() != 'máy pos') {
      return n;
    }
    if (accountDisplay.isNotEmpty && accountDisplay != 'Không rõ tài khoản') {
      return accountDisplay;
    }
    return n.isNotEmpty ? n : 'Máy POS';
  }

  bool coversPrinter(String printerId) {
    if (printerId.isEmpty || !isOnline) return false;
    return printerIds.any((id) => id.toLowerCase() == printerId.toLowerCase());
  }

  factory _OnlinePrintAgent.fromJson(Map<String, dynamic> json) {
    final names = (json['printerNames'] as List? ?? json['PrinterNames'] as List?)
            ?.map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final ids = (json['printerIds'] as List? ?? json['PrinterIds'] as List?)
            ?.map((e) => e.toString())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final account = (json['accountLabel'] ??
                json['AccountLabel'] ??
                json['employeeName'] ??
                json['EmployeeName'] ??
                json['accountEmail'] ??
                json['accountUserName'] ??
                '')
            .toString()
            .trim();
    DateTime? hb;
    final rawHb = json['lastHeartbeatAt'] ?? json['LastHeartbeatAt'];
    if (rawHb != null) {
      final s = rawHb.toString();
      hb = DateTime.tryParse(s.endsWith('Z') || s.contains('+') ? s : '${s}Z');
    }
    final onlineRaw = json['isOnline'] ?? json['IsOnline'];
    final isOnline = onlineRaw == true ||
        onlineRaw?.toString().toLowerCase() == 'true' ||
        (onlineRaw == null &&
            hb != null &&
            DateTime.now().toUtc().difference(hb.toUtc()).inMinutes < 3);
    return _OnlinePrintAgent(
      deviceId: (json['deviceId'] ?? json['DeviceId'])?.toString() ?? '',
      deviceName: (json['deviceName'] ?? json['DeviceName'])?.toString() ?? '',
      accountDisplay: account.isNotEmpty ? account : 'Không rõ tài khoản',
      printerNames: names,
      printerIds: ids,
      isOnline: isOnline,
      lastHeartbeatAt: hb,
    );
  }
}
