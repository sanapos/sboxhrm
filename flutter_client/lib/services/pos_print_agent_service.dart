import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/pos_store_printer.dart';
import '../models/pos_sale_order.dart';
import '../services/api_service.dart';
import '../services/signalr_service.dart';
import '../services/desktop_shell.dart';
import '../models/pos_print_template.dart';
import '../models/pos_print_template_v2.dart';
import '../utils/pos_cup_label_print.dart';
import '../utils/pos_device_identity.dart';
import '../utils/pos_local_printers_store.dart';
import '../utils/pos_kds_alert.dart';
import '../utils/pos_print_agent_settings.dart';
import '../utils/pos_print_config_session.dart';
import '../utils/pos_print_role.dart';
import '../utils/pos_print_trace.dart';
import '../utils/pos_windows_page_print.dart';
import '../utils/pos_windows_spooler.dart';
import '../utils/pos_printer_auto_detect.dart';
import '../utils/pos_printer_readiness.dart';
import '../utils/pos_print_orchestrator.dart';
import '../utils/pos_print_template_runtime.dart';
import '../utils/pos_sell_store_settings.dart';
import '../utils/pos_print_template_renderer.dart';
import '../utils/pos_printer_transport.dart';
import '../utils/pos_printer_peripheral.dart';
import '../utils/pos_usb_printer.dart';
import '../utils/pos_store_printer_mapper.dart';
import '../utils/pos_sunmi_native_print.dart';
import '../utils/pos_thermal_printer_settings.dart';
import '../widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../utils/pos_print_template_v2_codec.dart';
import '../utils/pos_print_template_compiler.dart';
import '../utils/pos_store_logo.dart';

/// Print Agent: thiết bị nhận job in cloud (LAN/BT/USB) về in cục bộ.
class PosPrintAgentService {
  PosPrintAgentService._();
  static final PosPrintAgentService instance = PosPrintAgentService._();

  static const _settledPrefsKey = 'pos_print_agent_settled_job_ids';

  final _api = ApiService();
  final _signalR = SignalRService();

  Timer? _heartbeatTimer;
  Timer? _claimTimer;
  StreamSubscription<Map<String, dynamic>>? _jobNewSub;
  String? _storeId;
  String? _agentId;
  String? _deviceId;
  bool _running = false;
  /// Đang gửi 1 yêu cầu claim (claim luôn tuần tự → danh sách máy bận luôn đúng).
  bool _claimInFlight = false;
  /// Job đang in (song song theo máy in, tối đa [_maxWorkers]).
  int _workers = 0;
  static const _maxWorkers = 3;
  /// Máy in đang có job chạy trên Agent này — claim kế tiếp bỏ qua (server giao máy khác).
  final _busyPrinterIds = <String>{};
  /// «In xong» chưa báo được lên server (mất mạng) — gửi lại ở mỗi nhịp heartbeat.
  final Map<String, DateTime> _pendingCompletes = {};
  /// Đổi mỗi lần job được giao lại để «In lại» — «in xong» của lần in cũ (đang thử lại / chờ gửi)
  /// không được chốt lần in lại chưa ra giấy.
  final Map<String, int> _completeGen = {};
  static const _pendingCompletesKey = 'pos_print_agent_pending_completes';
  DateTime? _lastTimerClaimAt;
  /// Số lần hỏi lệnh / heartbeat lỗi liên tiếp (máy chủ sập, mất mạng) → giãn nhịp, có lệch ngẫu nhiên
  /// theo máy. Trước đây mất realtime là mọi Agent hỏi 2s/lần, máy chủ vừa lên lại bị dồn cùng lúc.
  int _claimFailStreak = 0;
  int _registerFailStreak = 0;
  final _jitter = math.Random();
  List<PosStorePrinter> _printers = [];
  final _activeJobIds = <String>{};
  final _notifiedReceiveJobIds = <String>{};
  /// Job đã complete/fail → timeout không được ghi đè thành Failed sau khi giấy đã in.
  /// Persist nhẹ để tránh restart Agent → reclaim → in chồng.
  final _settledJobIds = <String>{};
  /// Mốc lần gửi in (dispatchKey máy chủ cấp) của lần Agent đã xử lý xong từng lệnh.
  final _settledDispatch = <String, String>{};
  /// Mốc lần gửi in của lệnh đang xử lý.
  final _claimDispatch = <String, String>{};
  /// Lệnh Agent đã báo lỗi khi CHƯA ra giấy — «In lại» phải in thật.
  final _notPrintedJobIds = <String>{};
  bool _settledLoaded = false;
  Timer? _claimDebounce;
  String? _lastRegisterError;
  bool _warnedNoPrinters = false;
  /// Màn gốc gán sau khi đăng nhập. Tài khoản không có quyền thiết lập máy in không nhận cảnh báo
  /// «Agent chưa nhận lệnh» — nhân viên order không sửa được, chủ / quản lý mới cần biết.
  bool Function()? canConfigurePrinters;
  VoidCallback? openPrinterSettings;
  /// Cảnh báo «chưa thấy cổng in» chỉ 1 lần cho tới khi cổng in lại được (trước đây
  /// cờ chung bị đặt lại mỗi nhịp tim → thông báo hiện lại mỗi ~12 giây, che nút góc phải).
  bool _warnedNoPort = false;
  DateTime? _lastConfigRefreshAt;
  DateTime? _lastRegisterAt;
  StreamSubscription<Map<String, dynamic>>? _forceStopSub;
  StreamSubscription<bool>? _connSub;
  bool _ensureRunningInFlight = false;
  /// PrinterIds lần heartbeat thành công gần nhất (server AssignedPrinterIdsJson).
  List<String> _registeredPrinterIds = const [];
  DateTime? _lastOfflineMarkAt;

  bool get isRunning => _running;
  bool get isRegistered => _agentId != null && _agentId!.isNotEmpty;
  String? get agentId => _agentId;
  String? get lastRegisterError => _lastRegisterError;
  List<String> get registeredPrinterIds =>
      List<String>.unmodifiable(_registeredPrinterIds);

  /// Tạm dừng claim (tránh đua với test cloud trên chính máy Agent).
  bool _claimsPaused = false;

  void pauseClaims() => _claimsPaused = true;
  void resumeClaims() {
    _claimsPaused = false;
    _scheduleClaim();
  }

  /// Ép claim ngay (sau khi tạo job trên máy khác / cùng máy).
  void nudgeClaim() => _scheduleClaim();

  Future<void> ensureRunning(String? storeId, {bool forceReregister = false}) async {
    // Web không in được BT/LAN/USB → không đăng ký Agent (tránh claim rồi fail).
    // Máy Android/tablet cạnh máy in mới chạy Agent.
    if (kIsWeb) {
      await stop();
      return;
    }
    if (storeId == null || storeId.isEmpty) return;
    PosPrintAgentSettings.activeStoreId = storeId;
    if (_ensureRunningInFlight) return;
    _ensureRunningInFlight = true;
    try {
      final settings = await PosPrintAgentSettings.load();
      if (!settings.enabled) {
        await stop();
        return;
      }
      // App mở lại / SignalR reconnect: luôn join lại group + heartbeat,
      // không chỉ khi forceReregister (tránh phải tắt-bật Agent tay).
      if (_running && _storeId == storeId) {
        await _waitForSignalR();
        await _signalR.joinPrintAgentGroup(storeId);
        await _register(refreshPrinters: forceReregister);
        _scheduleClaim();
        return;
      }

      await stop(markOffline: false);
      _storeId = storeId;
      _deviceId = await PosPrintOrchestrator.stableDeviceId();
      _running = true;
      await _loadSettledJobIds();
      await _loadPendingCompletes();

      await _waitForSignalR();
      await _signalR.joinPrintAgentGroup(storeId);
      // Máy Sunmi / USB đang được tự nhận chưa ghi xong → đăng ký lúc này sẽ báo nhầm thiếu máy in.
      await PosPrinterAutoDetect.instance.waitIdle();
      await _register(refreshPrinters: true);

      // Heartbeat 12s ← server stale 90s; Oppo thấy Agent online ổn định hơn.
      _heartbeatTimer =
          Timer.periodic(const Duration(seconds: 12), (_) => _register());
      // Lệnh mới đến qua SignalR (PrintJobNew) ⇒ claim ngay. Timer chỉ là dự phòng:
      // hub đang nối → 10s/lần; mất hub → 2s/lần. Trước đây 2s cố định trên mọi
      // máy Agent ⇒ server bị hỏi liên tục cả khi cửa hàng không in gì.
      _claimTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        final now = DateTime.now();
        final last = _lastTimerClaimAt;
        if (last != null && now.difference(last) < _claimPollEvery()) return;
        _lastTimerClaimAt = now;
        _scheduleClaim();
      });
      await _jobNewSub?.cancel();
      _jobNewSub = _signalR.onPrintJobNew.listen((_) => _scheduleClaim());
      await _forceStopSub?.cancel();
      _forceStopSub = _signalR.onPrintAgentHeartbeat.listen(_onRemoteForceStop);
      await _connSub?.cancel();
      _connSub = _signalR.onConnectionStateChanged.listen((connected) {
        if (!connected || !_running || _storeId == null) return;
        // Máy chủ vừa khởi động lại (deploy): mọi Agent nối lại cùng lúc → lệch 0–4s mỗi máy
        // để đăng ký / hỏi lệnh không dồn một nhịp.
        final sid = _storeId!;
        Future<void>.delayed(Duration(milliseconds: _jitter.nextInt(4000)), () {
          if (_running && _storeId == sid) unawaited(ensureRunning(sid));
        });
      });

      debugPrint('??? Print Agent started for store $storeId');
      // Windows: thay chương trình Print Agent riêng — đóng cửa sổ vẫn nhận lệnh, bật máy là chạy.
      DesktopShell.beforeExit = stop;
      DesktopShell.setBackground(true);
      unawaited(DesktopShell.defaultAutoStartOn());
    } finally {
      _ensureRunningInFlight = false;
    }
  }

  /// Nhịp hỏi lệnh dự phòng: realtime nối → 10s (lệnh mới đến qua PrintJobNew); mất realtime → 3s;
  /// hỏi lỗi liên tiếp → 6, 12, 24… tối đa 30s. Cộng lệch ngẫu nhiên tới 20% để các máy không trùng nhịp.
  Duration _claimPollEvery() {
    final baseSec = _claimFailStreak > 0
        ? math.min(30, 3 << math.min(_claimFailStreak, 4))
        : (_signalR.isConnected ? 10 : 3);
    final ms = baseSec * 1000;
    return Duration(milliseconds: ms + _jitter.nextInt(ms ~/ 5 + 1));
  }

  Future<void> _waitForSignalR({int maxAttempts = 8}) async {
    for (var i = 0; i < maxAttempts; i++) {
      if (_signalR.isConnected) return;
      await Future.delayed(Duration(milliseconds: 250 + (i * 150)));
    }
  }

  Future<void> _onRemoteForceStop(Map<String, dynamic> data) async {
    final deviceId =
        (data['deviceId'] ?? data['DeviceId'])?.toString() ?? '';
    final forceStop = data['forceStop'] == true || data['ForceStop'] == true;
    final online = data['isOnline'] == true || data['IsOnline'] == true;
    if (!forceStop || online) return;
    if (deviceId.isEmpty || deviceId != _deviceId) return;
    if (!_running) return;

    debugPrint('??? Print Agent force-stopped by remote device');
    final settings = await PosPrintAgentSettings.load();
    await settings.copyWith(enabled: false).save();
    await stop(markOffline: false);
    NotificationOverlayManager().showWarning(
      title: 'Agent đã tắt từ máy khác',
      message: tr('Chỉ giữ Agent trên máy gắn máy in'),
    );
  }

  /// Ép đăng ký lại (gắn chip máy in lên server trước khi claim).
  Future<bool> forceRegister({bool refreshPrinters = false}) async {
    if (!_running || _storeId == null) return false;
    await _register(refreshPrinters: refreshPrinters);
    return isRegistered;
  }

  Future<void> stop({bool markOffline = true}) async {
    final wasRunning = _running;
    final deviceId = _deviceId;
    final storeId = _storeId;
    _running = false;
    DesktopShell.setBackground(false);
    _heartbeatTimer?.cancel();
    _claimTimer?.cancel();
    _claimDebounce?.cancel();
    await _jobNewSub?.cancel();
    await _forceStopSub?.cancel();
    await _connSub?.cancel();
    _heartbeatTimer = null;
    _claimTimer = null;
    _claimDebounce = null;
    _jobNewSub = null;
    _forceStopSub = null;
    _connSub = null;
    _activeJobIds.clear();
    _notifiedReceiveJobIds.clear();
    // Giữ _settledJobIds (+ prefs) → tránh restart Agent in chồng job vừa in.
    if (storeId != null) {
      await _signalR.leavePrintAgentGroup(storeId);
    }
    if (markOffline && wasRunning && deviceId != null && deviceId.isNotEmpty) {
      try {
        await _api.markPosPrintAgentOffline(
          deviceId: deviceId,
          forceStop: false,
        );
      } catch (_) {}
    }
    _storeId = null;
    _agentId = null;
    _registeredPrinterIds = const [];
    debugPrint('??? Print Agent stopped');
  }

  /// Mạng chậm: 1 lượt register (refreshConfig + POST) có thể quá 12s nhịp tim → 2 lượt chồng nhau.
  bool _registerInFlight = false;

  Future<void> _register({bool refreshPrinters = false}) async {
    if (_registerInFlight && !refreshPrinters) return;
    _registerInFlight = true;
    try {
      await _registerOnce(refreshPrinters: refreshPrinters);
    } finally {
      _registerInFlight = false;
    }
  }

  Future<void> _registerOnce({bool refreshPrinters = false}) async {
    if (!_running || _storeId == null) return;
    unawaited(_flushPendingCompletes());
    // Chống bão register (UI/heartbeat) — tối thiểu 8s giữa 2 lần trừ khi refresh máy in.
    final now = DateTime.now();
    // Heartbeat lỗi liên tiếp → giãn 24, 48, 60s (máy chủ sập không bị mọi Agent gọi 12s/lần).
    final minGap = _registerFailStreak > 0
        ? Duration(seconds: math.min(60, 12 << math.min(_registerFailStreak, 3)))
        : const Duration(seconds: 8);
    if (!refreshPrinters &&
        _lastRegisterAt != null &&
        now.difference(_lastRegisterAt!) < minGap) {
      return;
    }
    _lastRegisterAt = now;
    final settings = await PosPrintAgentSettings.load();
    if (!settings.enabled) {
      await stop();
      return;
    }

    // Heartbeat nhẹ — không refresh máy in mỗi lần (tránh chậm / lỗi mạng làm Agent offline).
    final needRefresh = refreshPrinters ||
        _printers.isEmpty ||
        _lastConfigRefreshAt == null ||
        DateTime.now().difference(_lastConfigRefreshAt!) >
            const Duration(minutes: 2);
    final orchestrator = PosPrintOrchestrator.instance;
    final fetchedBefore = orchestrator.configFetchedAt;
    if (needRefresh) {
      await orchestrator.refreshConfig(force: refreshPrinters || _printers.isEmpty);
      _printers = orchestrator.printers;
      _lastConfigRefreshAt = DateTime.now();
    }

    final assigned = List<String>.from(settings.assignedPrinterIds);
    var fresh = orchestrator.configFetchedAt != fetchedBefore;
    final known = orchestrator.storePrinterIds;
    if (!fresh &&
        known.isNotEmpty &&
        assigned.any((id) => !known.any((k) => PosPrintRole.matchesPrinterId(k, id)))) {
      // Danh sách đang dùng có thể cũ: tải lại rồi mới kết luận chip đã bị xóa.
      await orchestrator.refreshConfig(force: true);
      _printers = orchestrator.printers;
      fresh = orchestrator.configFetchedAt != fetchedBefore;
    }
    // Trước đây so với danh sách máy đang bật: tạm tắt máy in là mất chip vĩnh viễn, và nhịp tim
    // ngay sau lần đăng ký đầu ghi đè chip thành rỗng. Tải lỗi lúc chưa có máy nào → chưa kết luận.
    final chips = PosPrintRole.reconcileAgentChips(
      assigned: assigned,
      storeIds: orchestrator.storePrinterIds,
      activeIds: _printers.isEmpty && !fresh
          ? orchestrator.storePrinterIds
          : _printers.map((p) => p.id),
      fresh: fresh,
      keepIfAllMissing: refreshPrinters,
    );
    if (chips.saved.length != assigned.length) {
      await settings.copyWith(assignedPrinterIds: chips.saved).save();
      debugPrint(
        '??? Print Agent: bỏ chip máy in đã xóa, còn ${chips.saved.length}',
      );
    }
    var printerIds = chips.toRegister;
    // Sunmi chưa cài máy nội bộ: không đăng ký claim — hardware in ≠ đã cài.
    if (printerIds.isNotEmpty) {
      final claimable = <String>[];
      for (final id in printerIds) {
        final p = _printers
            .where((x) => PosPrintRole.matchesPrinterId(x.id, id))
            .firstOrNull;
        if (p == null || !p.isSunmi) {
          claimable.add(id);
        } else if (await _canPrintPrinterLocally(id)) {
          claimable.add(id);
        }
      }
      printerIds = claimable;
    }
    if (printerIds.isEmpty) {
      // Không tự gắn hết máy của hàng — user đã tắt chip thì giữ trống
      // (trước đây khiến danh sách «nhảy» lại 6 máy sau mỗi heartbeat).
      _registeredPrinterIds = const [];
      await _markOfflineOnServerIfNeeded();
      _agentId = null;
      if (chips.saved.isEmpty) {
        _lastRegisterError = 'Chưa chọn chip máy in cho Agent';
        _warnAgentNotReady(
          title: 'Agent chưa gắn máy in',
          message: tr('Bấm để chọn máy in cho Agent'),
        );
      } else if (chips.toRegister.isEmpty) {
        _lastRegisterError = 'Máy in gắn Agent đang tắt trên cửa hàng';
        _warnAgentNotReady(
          title: 'Agent: máy in đang tắt',
          message: tr('Máy in gắn Agent đang tắt trên cửa hàng. Bấm để xem máy in cloud'),
        );
      } else {
        _lastRegisterError = 'Chưa cài máy in Sunmi trên máy này';
        _warnAgentNotReady(
          title: 'Agent: chưa cài máy in Sunmi',
          message: tr('Chưa cài máy in Sunmi trên máy này. Bấm để mở thiết lập máy in'),
        );
      }
      return;
    }
    _warnedNoPrinters = false;

    // Đăng ký đủ chip user đã chọn — kể cả USB tạm mất (ADB / rút cáp).
    // Lọc printable trước đây khiến A6 chỉ còn Sunmi → báo bếp Zywell
    // agentOnlineForPrinter=0, không ai Claim. Claim lúc in: release nếu chưa có cổng.
    final printableNow = await _filterLocallyPrintableIds(printerIds);
    if (printableNow.isEmpty) {
      debugPrint(
        '⚠️ Print Agent: ${printerIds.length} chip đã chọn nhưng chưa thấy cổng in '
        '— vẫn đăng ký (USB có thể bị ADB chiếm)',
      );
      if (!_warnedNoPort) {
        _warnedNoPort = true;
        NotificationOverlayManager().showWarning(
          title: 'Agent: chưa thấy cổng in',
          message: tr(
            'Vẫn nhận lệnh cloud. Rút USB ADB nếu in Tem/Zywell; kiểm tra chip máy in',
          ),
        );
      }
    } else {
      _warnedNoPort = false;
    }

    try {
      final device = await PosDeviceIdentity.get(refreshName: true);
      final res = await _api.registerPosPrintAgent(
        deviceId: _deviceId ?? await PosPrintOrchestrator.stableDeviceId(),
        deviceName: device.name,
        employeeName: settings.accountLabel,
        printerIds: printerIds,
        // Chỉ Online khi cổng in còn sẵn sàng — USB rút không bị heartbeat ép Online.
        onlinePrinterIds: printableNow,
      );
      if (res['isSuccess'] == true && res['data'] is Map) {
        final data = res['data'] as Map;
        _agentId =
            data['agentId']?.toString() ?? data['AgentId']?.toString();
        _registeredPrinterIds = List<String>.from(printerIds);
        _lastRegisterError = null;
        _lastOfflineMarkAt = null;
        _registerFailStreak = 0;
        _scheduleClaim();
        debugPrint(
          '??? Print Agent registered id=$_agentId printers=${printerIds.length}',
        );
      } else {
        // Giữ agentId cũ nếu heartbeat lỗi tạm thời → tránh Oppo mất Agent giữa chừng.
        _lastRegisterError =
            res['message']?.toString() ?? 'Đăng ký Agent thất bại';
        _registerFailStreak++;
        debugPrint('Print Agent register soft-fail: $_lastRegisterError');
      }
    } catch (e) {
      _registerFailStreak++;
      _lastRegisterError = e.toString();
      debugPrint('Print Agent register failed: $e');
    }
  }

  void _warnAgentNotReady({required String title, required String message}) {
    // Quyền có thể chưa tải xong lúc mở app → chưa đánh dấu đã báo, nhịp tim sau xét lại.
    if (_warnedNoPrinters || canConfigurePrinters?.call() != true) return;
    _warnedNoPrinters = true;
    NotificationOverlayManager().showWarning(
      title: title,
      message: message,
      onTap: openPrinterSettings,
      duration: const Duration(seconds: 6),
    );
  }

  Future<void> _markOfflineOnServerIfNeeded() async {
    final deviceId = _deviceId;
    if (deviceId == null || deviceId.isEmpty) return;
    final now = DateTime.now();
    if (_lastOfflineMarkAt != null &&
        now.difference(_lastOfflineMarkAt!) < const Duration(seconds: 20)) {
      return;
    }
    _lastOfflineMarkAt = now;
    try {
      await _api.markPosPrintAgentOffline(
        deviceId: deviceId,
        forceStop: false,
      );
    } catch (e) {
      debugPrint('Print Agent mark offline: $e');
    }
  }

  void _scheduleClaim() {
    if (!_running) return;
    _claimDebounce?.cancel();
    _claimDebounce = Timer(const Duration(milliseconds: 80), _tryClaim);
  }

  /// PrintJobNew đến lúc đang claim dở / đủ worker → nhớ lại, claim tiếp khi rảnh
  /// (không thì job mới phải đợi timer dự phòng 10s).
  bool _claimRequested = false;

  Future<void> _tryClaim() async {
    if (!_running || _claimsPaused || _agentId == null) return;
    if (_claimInFlight || _workers >= _maxWorkers) {
      _claimRequested = true;
      return;
    }
    _claimRequested = false;
    _claimInFlight = true;
    var workerStarted = false;
    /// Server vừa giao job (kể cả job phải nhả) → có thể còn job khác: claim tiếp ngay.
    var gotJob = false;
    String? busyPrinterId;
    // Job đã nhận nhưng chưa chốt. Lỗi bất ngờ (mất mạng lúc markPrinting, lỗi
    // cổng in…) mà bỏ qua thì job nằm Claimed tới khi server hủy STUCK — phiếu
    // bếp mất mà thu ngân không hề biết.
    String? claimedJobId;
    try {
      final res = await _api.claimPosPrintJob(
        _agentId!,
        excludePrinterIds: _busyPrinterIds.toList(),
      );
      if (res['isSuccess'] != true) {
        _claimFailStreak++;
        return;
      }
      _claimFailStreak = 0;
      final raw = res['data'];
      if (raw == null) return;
      if (raw is! Map) return;
      final data = Map<String, dynamic>.from(raw);

      final jobId = data['jobId']?.toString() ?? data['JobId']?.toString() ?? '';
      if (jobId.isEmpty) return;
      gotJob = true;

      // Đã/đang xử lý job này → KHÔNG fail (tránh báo «không in được»
      // trong khi lần claim đầu đã in ra giấy, rồi reclaim/claim lại).
      // Mốc lần gửi in: máy chủ đổi khi người dùng bấm «In lại» / «Chuyển máy» (máy chủ cũ không gửi).
      final dispatch =
          data['dispatchKey']?.toString() ?? data['DispatchKey']?.toString() ?? '';
      if (_settledJobIds.contains(jobId)) {
        final doneDispatch = _settledDispatch[jobId];
        final userReprint = _notPrintedJobIds.contains(jobId) ||
            (dispatch.isNotEmpty && doneDispatch != null && doneDispatch != dispatch);
        if (!userReprint) {
          // App chủ/Agent claim lại job đã in: complete trên server để không
          // reclaim → Queued → in lại phiếu bếp khi in hóa đơn sau.
          debugPrint('Print Agent: job $jobId đã in xong — báo lại «in xong» lên server');
          await _reportComplete(jobId);
          return;
        }
        // «In lại» dùng lại đúng mã lệnh cũ. Trước đây Agent thấy mã đã xử lý nên chỉ báo «in xong»
        // mà không in — máy bếp hết giấy, thay giấy rồi bấm «In lại» vẫn không ra phiếu.
        debugPrint('Print Agent: job $jobId được yêu cầu in lại — in thật');
        _settledJobIds.remove(jobId);
        _settledDispatch.remove(jobId);
        _notPrintedJobIds.remove(jobId);
        _pendingCompletes.remove(jobId);
        if (_completeGen.length > 200) _completeGen.clear();
        _completeGen[jobId] = (_completeGen[jobId] ?? 0) + 1;
      }
      if (dispatch.isNotEmpty) {
        if (_claimDispatch.length > 200) _claimDispatch.clear();
        _claimDispatch[jobId] = dispatch;
      }
      if (_activeJobIds.contains(jobId)) {
        debugPrint('Print Agent: bỏ claim trùng job $jobId (đang xử lý)');
        return;
      }

      final printerId =
          data['printerId']?.toString() ?? data['PrinterId']?.toString() ?? '';
      if (printerId.isEmpty) {
        await _api.failPosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'NO_PRINTER_ID',
          errorMessage: 'Job thiếu printerId',
        );
        return;
      }

      // Job do chính máy này gửi lên cloud → để Agent khác (A6) nhận, không tự claim.
      if (PosPrintSessionRegistry.isOutbound(jobId)) {
        debugPrint('Print Agent: bỏ claim job outbound $jobId (máy gửi)');
        await _api.releasePosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'OUTBOUND_SKIP',
          errorMessage: 'Máy gửi lệnh — nhả cho Print Agent',
        );
        return;
      }

      // ClaimNext đã lọc AssignedPrinterIdsJson trên server → không fail «không phục vụ»
      // khi SharedPreferences chip lệch tạm thời (A7 báo đủ để A6 vẫn in được).
      // Chỉ nhả khi cổng in không có trên máy này.
      if (!await _canPrintPrinterLocally(printerId)) {
        debugPrint(
          'Print Agent: nhả job $jobId — máy này không kết nối cổng in $printerId',
        );
        await _api.releasePosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'NOT_LOCAL_PORT',
          errorMessage: 'Máy này không kết nối được cổng in — nhả cho Agent khác',
        );
        return;
      }

      _activeJobIds.add(jobId);
      claimedJobId = jobId;
      // Từ đây job thuộc 1 «worker»: nhả khóa claim để Agent nhận tiếp job của máy in khác
      // trong lúc máy này đang in (trước đây Agent xử lý tuần tự mọi máy in — tem chậm chặn
      // cả phiếu bếp).
      busyPrinterId = printerId.toLowerCase();
      _busyPrinterIds.add(busyPrinterId);
      _workers++;
      workerStarted = true;
      _claimInFlight = false;
      if (_running && !_claimsPaused && _workers < _maxWorkers) _scheduleClaim();
      if (_activeJobIds.length > 50) {
        _activeJobIds.remove(_activeJobIds.first);
      }

      _notifyReceivedOnce(data, jobId);

      // Payload tem TSPL lớn: claim đôi khi về rỗng / cắt → lấy lại qua GET.
      var formatEarly =
          data['payloadFormat']?.toString() ?? data['PayloadFormat']?.toString() ?? '';
      var payloadEarly =
          data['payload']?.toString() ?? data['Payload']?.toString() ?? '';
      if (payloadEarly.trim().isEmpty ||
          (formatEarly == 'EscPosBase64' && payloadEarly.length < 32)) {
        try {
          final full = await _api.getPosPrintJob(jobId);
          if (full['isSuccess'] == true && full['data'] is Map) {
            final m = Map<String, dynamic>.from(full['data'] as Map);
            final p = m['payload']?.toString() ?? m['Payload']?.toString() ?? '';
            if (p.trim().isNotEmpty) {
              data['payload'] = p;
              data['Payload'] = p;
              data['payloadFormat'] =
                  m['payloadFormat']?.toString() ?? formatEarly;
            }
          }
        } catch (e) {
          debugPrint('Print Agent: refill payload $jobId: $e');
        }
      }

      // Chỉ in khi server xác nhận «đang in». Không xác nhận được mà vẫn in thì
      // server còn coi job là Claimed → có thể nhả cho Agent khác → in 2 phiếu.
      var marked = await _api.markPosPrintJobPrinting(jobId, _agentId!);
      if (marked['isSuccess'] != true) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
        marked = await _api.markPosPrintJobPrinting(jobId, _agentId!);
      }
      if (marked['isSuccess'] != true) {
        debugPrint('Print Agent: không xác nhận được bắt đầu in $jobId — nhả, không in');
        _activeJobIds.remove(jobId);
        claimedJobId = null;
        try {
          await _api.releasePosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'MARK_PRINTING_FAILED',
            errorMessage: 'Agent không xác nhận được bắt đầu in — xếp lại hàng đợi',
          );
        } catch (_) {}
        return;
      }
      // Timeout — tránh 1 job USB/tem treo làm Agent ngừng claim.
      // USB native block isolate: timeout chỉ kích khi future yield; vẫn fail
      // nếu send có timeout riêng.
      try {
        final trace = PosPrintTrace();
        await trace.run(() => _executeJob(data, jobId, trace)).timeout(const Duration(seconds: 75));
        // Xử lý xong (in được hoặc đã báo lỗi) → rời danh sách «đang xử lý». Vài nhánh báo lỗi sớm trước đây để
        // sót mã lệnh ở đây: bấm «In lại» thì Agent tưởng lệnh còn đang in và bỏ qua, lệnh kẹt.
        _activeJobIds.remove(jobId);
      } on TimeoutException {
        debugPrint('Print Agent: job $jobId timeout 75s');
        if (_settledJobIds.contains(jobId)) return;
        try {
          final statusRes = await _api.getPosPrintJob(jobId);
          final st = (statusRes['data'] is Map)
              ? (statusRes['data'] as Map)['status']?.toString()
              : null;
          if (st == 'Completed' || st == 'Failed' || st == 'Expired') {
            _markJobSettled(jobId);
            return;
          }
        } catch (_) {}
        if (_settledJobIds.contains(jobId)) return;
        try {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'PRINT_TIMEOUT',
            errorMessage:
                'Quá 75 giây chưa xác nhận in xong — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại',
          );
          _markJobSettled(jobId);
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Print Agent claim error: $e');
      if (claimedJobId == null && !gotJob) _claimFailStreak++;
      await _failAbandonedJob(claimedJobId, e);
    } finally {
      if (workerStarted) {
        _workers--;
        if (busyPrinterId != null) _busyPrinterIds.remove(busyPrinterId);
      } else {
        _claimInFlight = false;
      }
      // Vừa có job → xả tiếp hàng đợi ngay. Hàng đợi trống / lỗi mạng → KHÔNG claim lại liền
      // (trước đây hỏi server liên tục ~80ms/lần kể cả lúc không có gì in); lệnh mới đến qua
      // SignalR PrintJobNew, dự phòng bằng timer (10s khi nối realtime, 2s khi mất).
      if (_running && !_claimsPaused && (workerStarted || gotJob || _claimRequested)) {
        _scheduleClaim();
      }
    }
  }

  /// Báo «in xong» chắc chắn: thử 3 lần (0 / 1s / 3s). Mất mạng → cất lại, gửi ở heartbeat.
  /// Trước đây gọi 1 lần không kiểm tra → server hủy STUCK → máy gửi báo lỗi → in lại 2 phiếu.
  Future<void> _reportComplete(String jobId) async {
    final agentId = _agentId;
    if (agentId == null) return;
    final gen = _completeGen[jobId] ?? 0;
    bool stale() => (_completeGen[jobId] ?? 0) != gen;
    for (final wait in const [0, 1000, 3000]) {
      if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
      if (stale()) return;
      try {
        final res = await _api.completePosPrintJob(jobId, agentId);
        if (res['isSuccess'] == true) {
          _pendingCompletes.remove(jobId);
          unawaited(_persistPendingCompletes());
          return;
        }
        final code = res['statusCode'];
        // Server từ chối hẳn (404: job đã được «In lại» / hủy tay) → không thử nữa.
        // 401/403/5xx/mất mạng → cất lại gửi sau.
        if (code == 404 || code == 409) {
          _pendingCompletes.remove(jobId);
          unawaited(_persistPendingCompletes());
          return;
        }
      } catch (_) {}
    }
    if (stale()) return;
    _pendingCompletes[jobId] = DateTime.now();
    unawaited(_persistPendingCompletes());
  }

  /// Gửi lại các «in xong» còn treo (giữ tối đa 30 phút).
  Future<void> _flushPendingCompletes() async {
    if (_pendingCompletes.isEmpty || _agentId == null) return;
    final now = DateTime.now();
    _pendingCompletes.removeWhere(
        (_, at) => now.difference(at) > const Duration(minutes: 30));
    for (final id in _pendingCompletes.keys.toList()) {
      // Đã bị gỡ giữa chừng (job được «In lại») → không chốt lần in mới.
      if (!_pendingCompletes.containsKey(id)) continue;
      try {
        final res = await _api.completePosPrintJob(id, _agentId!);
        final code = res['statusCode'];
        if (res['isSuccess'] == true || code == 404 || code == 409) {
          _pendingCompletes.remove(id);
        }
      } catch (_) {}
    }
    unawaited(_persistPendingCompletes());
  }

  Future<void> _persistPendingCompletes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_pendingCompletesKey, [
        for (final e in _pendingCompletes.entries)
          '${e.key}|${e.value.millisecondsSinceEpoch}',
      ]);
    } catch (_) {}
  }

  Future<void> _loadPendingCompletes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final raw in prefs.getStringList(_pendingCompletesKey) ?? const <String>[]) {
        final i = raw.indexOf('|');
        if (i <= 0) continue;
        final ms = int.tryParse(raw.substring(i + 1));
        if (ms == null) continue;
        _pendingCompletes[raw.substring(0, i)] = DateTime.fromMillisecondsSinceEpoch(ms);
      }
    } catch (_) {}
  }

  /// Báo hỏng job đã nhận nhưng chưa in xong, để máy gửi thấy lỗi ngay thay vì
  /// chờ server hủy STUCK sau 3 phút (thu ngân tưởng bếp đã nhận món).
  Future<void> _failAbandonedJob(String? jobId, Object error) async {
    if (jobId == null || jobId.isEmpty) return;
    if (_settledJobIds.contains(jobId)) return;
    final agentId = _agentId;
    if (agentId == null) {
      _activeJobIds.remove(jobId);
      return;
    }
    try {
      await _api.failPosPrintJob(
        jobId,
        agentId,
        errorCode: 'AGENT_ERROR',
        errorMessage: 'Agent lỗi khi in — thử lại hoặc chọn máy khác ($error)',
      );
      _markJobSettled(jobId);
    } catch (e) {
      debugPrint('Print Agent: không báo hỏng được job $jobId: $e');
      _activeJobIds.remove(jobId);
    }
  }

  /// [printed] false = chắc chắn chưa ra giấy (lỗi trước / trong lúc gửi máy in).
  void _markJobSettled(String jobId, {bool printed = true}) {
    _activeJobIds.remove(jobId);
    _settledJobIds.add(jobId);
    if (printed) {
      _notPrintedJobIds.remove(jobId);
    } else {
      _notPrintedJobIds.add(jobId);
    }
    final dispatch = _claimDispatch.remove(jobId);
    if (dispatch != null && dispatch.isNotEmpty) _settledDispatch[jobId] = dispatch;
    if (_settledJobIds.length > 120) {
      final drop = _settledJobIds.take(_settledJobIds.length - 100).toList();
      for (final id in drop) {
        _settledJobIds.remove(id);
        _settledDispatch.remove(id);
        _notPrintedJobIds.remove(id);
      }
    }
    unawaited(_persistSettledJobIds());
  }

  Future<void> _loadSettledJobIds() async {
    if (_settledLoaded) return;
    _settledLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getStringList(_settledPrefsKey) ?? const [];
      _settledJobIds.clear();
      _settledDispatch.clear();
      // «mã lệnh» hoặc «mã lệnh|mốc lần gửi in».
      for (final e in raw.take(120)) {
        final t = e.trim();
        if (t.isEmpty) continue;
        final cut = t.indexOf('|');
        final id = cut > 0 ? t.substring(0, cut) : t;
        _settledJobIds.add(id);
        if (cut > 0 && cut + 1 < t.length) _settledDispatch[id] = t.substring(cut + 1);
      }
    } catch (e) {
      debugPrint('Print Agent load settled ids: $e');
    }
  }

  Future<void> _persistSettledJobIds() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _settledPrefsKey,
        // Lệnh chưa ra giấy không lưu: mở lại app rồi «In lại» vẫn phải in thật.
        // 100 lệnh MỚI NHẤT (trước đây take(100) giữ cũ nhất, bỏ tới 20 lệnh vừa in → mở lại app khi báo «đã in»
        // chưa gửi được thì máy chủ giao lại và in trùng phiếu bếp).
        (() {
          final ids = _settledJobIds.where((id) => !_notPrintedJobIds.contains(id)).toList();
          return ids.length > 100 ? ids.sublist(ids.length - 100) : ids;
        })()
            .map((id) => _settledDispatch[id] == null ? id : '$id|${_settledDispatch[id]}')
            .toList(growable: false),
      );
    } catch (_) {}
  }

  void _notifyReceivedOnce(Map<String, dynamic> job, String jobId) {
    if (_notifiedReceiveJobIds.contains(jobId)) return;
    _notifiedReceiveJobIds.add(jobId);
    if (_notifiedReceiveJobIds.length > 50) {
      _notifiedReceiveJobIds.remove(_notifiedReceiveJobIds.first);
    }
    // Máy Agent: 1 dòng gọn — không chồng toast với máy gửi.
    final format =
        (job['payloadFormat'] ?? job['PayloadFormat'] ?? '').toString();
    final doc =
        (job['documentType'] ?? job['DocumentType'] ?? '').toString().toLowerCase();
    final kitchen = format == 'KitchenSlipJson' || doc.contains('kitchen');
    if (kitchen) unawaited(_tingKitchenIfEnabled());
    final ref = job['referenceNo']?.toString() ?? '';
    NotificationOverlayManager().show(
      title: 'Đã nhận lệnh in',
      message: ref.isNotEmpty ? 'Đơn $ref — đang in…' : 'Đang in chứng từ…',
      duration: const Duration(seconds: 2),
      relatedEntityType: kPosPrintNotifyKind,
    );
  }

  Future<void> _tingKitchenIfEnabled() async {
    if (!await PosKdsAlert.printTingEnabled()) return;
    await PosKdsAlert.playTing();
  }

  /// TSPL thường bắt đầu bằng SIZE / CLS / BITMAP; EscPos bắt đầu ESC (@…).
  static bool _payloadLooksLikeTspl(List<int> bytes) {
    if (bytes.isEmpty) return false;
    final n = bytes.length < 96 ? bytes.length : 96;
    final head = String.fromCharCodes(bytes.take(n));
    final u = head.toUpperCase();
    return u.contains('SIZE ') ||
        u.contains('CLS') ||
        u.contains('BITMAP') ||
        u.contains('PRINT ');
  }

  Future<void> _executeJob(Map<String, dynamic> job, String jobId, PosPrintTrace trace) async {
    final printerId =
        job['printerId']?.toString() ?? job['PrinterId']?.toString() ?? '';
    final format =
        job['payloadFormat']?.toString() ?? job['PayloadFormat']?.toString() ?? '';
    final payload = job['payload']?.toString() ?? job['Payload']?.toString() ?? '';
    final copies = (job['copies'] as num?)?.toInt() ??
        (job['Copies'] as num?)?.toInt() ??
        1;
    final referenceNo =
        job['referenceNo']?.toString() ?? job['ReferenceNo']?.toString() ?? '';

    PosStorePrinter? printer =
        _printers.where((p) => p.id == printerId).firstOrNull;
    if (printer == null && printerId.isNotEmpty) {
      final res = await _api.getPosStorePrinter(printerId);
      if (res['isSuccess'] == true && res['data'] is Map) {
        printer = PosStorePrinter.fromJson(res['data'] as Map<String, dynamic>);
      }
    }
    if (printer == null) {
      await _api.failPosPrintJob(
        jobId,
        _agentId!,
        errorCode: 'NO_PRINTER',
        errorMessage: 'Không tìm thấy cấu hình máy in',
      );
      _markJobSettled(jobId, printed: false);
      return;
    }

    // Ưu tiên cổng USB/BT/LAN đã lưu trên máy Agent (in nội bộ OK) —
    // cloud đôi khi thiếu/sai usbDeviceName → job Completed nhưng không ra giấy.
    final local =
        await PosLocalPrintersStore.instance.resolveForStorePrinter(printer, exactPort: true);
    final settings = local != null
        ? local.toThermalSettings()
        : toThermalSettings(printer);
    var ok = true;

    // Máy in văn phòng (A4 / A5) in qua driver Windows; phiếu nhiệt gửi vào đó chỉ ra giấy rác.
    final pagePaper = printer.paperSize == 'A4' || printer.paperSize == 'A5';
    if (PosWindowsSpooler.isSupported && pagePaper && format != 'PdfBase64') {
      await _api.failPosPrintJob(
        jobId,
        _agentId!,
        errorCode: 'PRINT_FAILED',
        errorMessage: 'Máy in ${printer.paperSize} chỉ in chứng từ khổ trang — phiếu nhiệt hãy gán cho máy in nhiệt',
      );
      _markJobSettled(jobId, printed: false);
      return;
    }

    if (PosWindowsSpooler.isSupported && format == 'PdfBase64') {
      ok = await _printPdfOnWindows(printer, settings, payload, copies, trace);
    } else if (format == 'SaleOrderJson') {
      // Sunmi: compile mẫu thiết kế store (cùng local) — không hardcode layout.
      try {
        final map = jsonDecode(payload);
        if (map is! Map) {
          throw const FormatException('SaleOrderJson không phải object');
        }
        if (!await PosPrinterTransport.isSunmiDevice()) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'NOT_SUNMI',
            errorMessage: 'Job SaleOrderJson cần máy Sunmi làm Agent',
          );
          return;
        }

        PosSaleOrder? order;
        final orderMap = map['order'];
        if (orderMap is Map) {
          try {
            order = PosSaleOrder.fromJson(Map<String, dynamic>.from(orderMap));
          } catch (e) {
            debugPrint('Print Agent: parse order payload failed: $e');
          }
        }
        final orderId = map['orderId']?.toString() ?? '';
        if (order == null && orderId.isNotEmpty) {
          final saleRes = await _api.getPosSale(orderId);
          if (saleRes['isSuccess'] == true && saleRes['data'] is Map) {
            order = PosSaleOrder.fromJson(
              Map<String, dynamic>.from(saleRes['data'] as Map),
            );
          }
        }
        if (order == null) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'NO_ORDER',
            errorMessage: 'Không tải được đơn để in Sunmi',
          );
          return;
        }

        final warehouseSlip = map['warehouseSlip'] == true;
        List<PosSaleOrderLine>? linesOverride;
        final linesRaw = map['linesOverride'] ?? map['lines'];
        if (linesRaw is List) {
          linesOverride = linesRaw
              .whereType<Map>()
              .map((e) => PosSaleOrderLine.fromJson(Map<String, dynamic>.from(e)))
              .toList();
          if (linesOverride.isEmpty) linesOverride = null;
        }

        final vatIncludedFlag = map['vatIncludedInPrice'];
        bool? vatIncludedInPrice;
        if (vatIncludedFlag == true) {
          vatIncludedInPrice = true;
        } else if (vatIncludedFlag == false) {
          vatIncludedInPrice = false;
        }
        ok = await _printSaleOrderWithStoreTemplate(
          order: order,
          settings: settings,
          storeName: map['storeName']?.toString(),
          storeAddress: map['storeAddress']?.toString(),
          storePhone: map['storePhone']?.toString(),
          mergeSameItems: map['mergeSameItems'] != false && !warehouseSlip,
          documentTitle: map['documentTitle']?.toString() ??
              map['slipTitle']?.toString(),
          warehouseSlip: warehouseSlip,
          linesOverride: linesOverride,
          copies: copies,
          vatIncludedInPrice: vatIncludedInPrice,
          vietQrImageUrl: map['vietQrImageUrl']?.toString(),
        );
        // Máy gửi đã xét tiền mặt / in lại → chỉ mở két khi được yêu cầu.
        if (ok && !warehouseSlip) {
          await PosPrinterPeripheral.afterSunmiNativePrint(
            settings,
            openDrawer: map['openCashDrawer'] == true,
          );
        }
      } catch (e) {
        await _api.failPosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'BAD_PAYLOAD',
          errorMessage: 'SaleOrderJson lỗi: $e',
        );
        return;
      }
    } else if (format == 'KitchenSlipJson') {

      try {
        final map = jsonDecode(payload);
        if (map is! Map) {
          throw const FormatException('KitchenSlipJson khong phai object');
        }

        final slipMap = Map<String, dynamic>.from(map);
        final kind = slipMap['kind']?.toString() ?? '';
        if (kind == 'cupLabels') {
          final raw = slipMap['tickets'];
          final tickets = <CupLabelTicket>[
            if (raw is List)
              for (final e in raw)
                if (e is Map) CupLabelTicket.fromJson(Map<String, dynamic>.from(e)),
          ];
          final localProfile = await PosLocalPrintersStore.instance
              .resolveForStorePrinter(printer, exactPort: true);
          ok = await printCupTicketsOnStorePrinter(
            tickets: tickets,
            isLabelPrinter: printer.isLabelPrinter || (localProfile?.isLabel ?? false),
            labelSettings: localProfile?.toLabelSettings() ?? toLabelSettings(printer),
            thermalSettings: settings,
          );
        } else if (kind == 'kdsReady') {
          ok = await _printKdsReadySlip(
            printer: printer,
            settings: settings,
            slipMap: slipMap,
            copies: copies,
          );
        } else {
        final linesRaw = slipMap['lines'];
        if (linesRaw is! List || linesRaw.isEmpty) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'NO_LINES',
            errorMessage: 'Phiếu bếp không có món',
          );
          return;
        }

        final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
        final nativeLines =
            <({String name, String qty, String? unit, String? note})>[];
        for (final item in linesRaw) {
          if (item is! Map) continue;
          final row = Map<String, dynamic>.from(item);
          final name = row['productName']?.toString() ?? '';
          if (name.isEmpty) continue;
          final qtyNum = (row['qty'] as num?)?.toDouble() ?? 0;
          nativeLines.add((
            name: name,
            qty: qtyFmt.format(qtyNum),
            unit: row['unitName']?.toString(),
            note: row['note']?.toString(),
          ));
        }
        if (nativeLines.isEmpty) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'NO_LINES',
            errorMessage: 'Phiếu bếp không có món hợp lệ',
          );
          return;
        }

        final sentAtRaw = slipMap['sentAt']?.toString() ?? '';
        final sentAt =
            DateTime.tryParse(sentAtRaw)?.toLocal() ?? DateTime.now();
        final isCancel = slipMap['isCancel'] == true;
        final tableName = slipMap['tableName']?.toString() ?? 'Ban';
        final senderName = slipMap['senderName']?.toString() ?? 'admin';
        final orderNo = slipMap['orderNo']?.toString() ?? '';
        final cutPerItem = slipMap['cutPerItem'] == true;

        final reprintTag = slipMap['reprintTag']?.toString().trim() ?? '';
        final slipInfo = PosKitchenSlipInfo.fromJson(slipMap['slipInfo']);

        Future<bool> printGroup(
          List<({String name, String qty, String? unit, String? note})> group,
        ) async {
          Future<bool> run() => _printKitchenSlipEscPos(
                settings: settings.copyWith(openCashDrawer: false),
                isCancel: isCancel,
                tableName: tableName,
                lines: group,
                senderName: senderName,
                orderNo: orderNo,
                sentAt: sentAt,
                copies: copies,
              );
          // Phiếu in lại / chuyển máy từ hàng chờ của máy gửi → in kèm dấu; lệnh thường đặt rỗng (không ăn dấu
          // của lần in lại khác đang chạy trên máy này).
          return PosPrintTemplateRuntime.withKitchenSlipInfo(
              slipInfo, () => PosPrintTemplateRuntime.withKitchenReprintTag(reprintTag, run));
        }

        if (cutPerItem && nativeLines.length > 1) {
          ok = true;
          for (final line in nativeLines) {
            if (!await printGroup([line])) {
              ok = false;
              break;
            }
          }
        } else {
          ok = await printGroup(nativeLines);
        }
        }
      } catch (e) {
        await _api.failPosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'BAD_PAYLOAD',
          errorMessage: 'KitchenSlipJson lỗi: $e',
        );
        return;
      }
    } else if (format == 'TestPrintJson') {

      try {
        if (!await PosPrinterTransport.isSunmiDevice()) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'NOT_SUNMI',
            errorMessage: 'Job TestPrintJson cần máy Sunmi làm Agent',
          );
          return;
        }
        Map<String, dynamic> map = {};
        if (payload.trim().isNotEmpty) {
          final decoded = jsonDecode(payload);
          if (decoded is Map) map = Map<String, dynamic>.from(decoded);
        }
        for (var i = 0; i < copies.clamp(1, 10); i++) {
          final sent = await PosSunmiNativePrint.printTest(
            storeLabel: map['storeLabel']?.toString() ?? printer.name,
            feedLines: settings.resolvedFeedBeforeCut,
            paperWidthMm: settings.paperWidthMm,
          );
          if (!sent) {
            ok = false;
            break;
          }
        }
      } catch (e) {
        await _api.failPosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'BAD_PAYLOAD',
          errorMessage: 'TestPrintJson lỗi: $e',
        );
        return;
      }
    
    } else if (format == 'TemplatePreviewJson') {
      // In thử mẫu V2 từ editor — Agent compile đúng draft, Sunmi native / ESC.
      try {
        final map = jsonDecode(payload);
        if (map is! Map) {
          throw const FormatException('TemplatePreviewJson không phải object');
        }
        final content = map['templateContent']?.toString() ?? '';
        final docType = map['documentType']?.toString() ??
            PosPrintDocumentTypes.saleInvoice;
        final paperSize = (map['paperSize']?.toString() ?? '').trim().isNotEmpty
            ? map['paperSize'].toString()
            : settings.paperSize;
        final v2raw = PosPrintTemplateV2Codec.tryParse(content);
        if (v2raw == null) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'BAD_TEMPLATE',
            errorMessage: 'Không parse được mẫu V2 preview',
          );
          _markJobSettled(jobId, printed: false);
          return;
        }
        final v2 = v2raw.copyWith(
          documentType: docType,
          paperSize: paperSize,
        );
        final mode = map['mode']?.toString() ?? 'sale';
        late final PosPrintCompiledOutput output;
        if (mode == 'kitchenSlip') {
          final k = map['kitchen'];
          final km = k is Map ? Map<String, dynamic>.from(k) : <String, dynamic>{};
          final linesRaw = km['lines'];
          final lines = <({String name, String qty, String? unit, String? note})>[];
          if (linesRaw is List) {
            for (final e in linesRaw) {
              if (e is! Map) continue;
              lines.add((
                name: e['name']?.toString() ?? e['Ten_Hang_Hoa']?.toString() ?? '',
                qty: e['qty']?.toString() ?? e['So_Luong']?.toString() ?? '1',
                unit: e['unit']?.toString() ?? e['Don_Vi_Tinh']?.toString(),
                note: e['note']?.toString() ?? e['Ghi_Chu']?.toString(),
              ));
            }
          }
          output = PosPrintTemplateRuntime.compileKitchenSlip(
            template: v2,
            tableName: km['tableName']?.toString() ?? 'Bàn',
            isCancel: km['isCancel'] == true ||
                docType == PosPrintDocumentTypes.kitchenVoid,
            lines: lines.isEmpty
                ? const [
                    (name: 'Món demo', qty: '1', unit: null, note: null),
                  ]
                : lines,
            senderName: km['senderName']?.toString() ?? 'NV',
            orderNo: km['orderNo']?.toString() ?? 'DH0001',
            sentAt: DateTime.tryParse(km['sentAt']?.toString() ?? '') ??
                DateTime.now(),
          );
        } else {
          final dataRaw = map['data'];
          final data = <String, String>{};
          if (dataRaw is Map) {
            dataRaw.forEach((k, v) {
              data[k.toString()] = v?.toString() ?? '';
            });
          }
          final items = <Map<String, String>>[];
          final li = map['lineItems'];
          if (li is List) {
            for (final e in li) {
              if (e is! Map) continue;
              items.add({
                for (final me in e.entries)
                  me.key.toString(): me.value?.toString() ?? '',
              });
            }
          }
          // Mẫu có khối «Logo cửa hàng» → nạp logo trước khi biên dịch.
          if (v2.blocks.any((b) => b.storeLogo)) await PosStoreLogo.ensureLoaded();
          output = PosPrintTemplateCompiler.compile(
            template: v2,
            data: data,
            lineItems: items,
          );
        }
        final kitchenFeed = map['kitchenFeed'] == true || mode == 'kitchenSlip';
        final targetSunmi =
            printer.isSunmi ||
            settings.connectionType == PosThermalConnectionType.sunmi;
        if (targetSunmi && await PosPrinterTransport.isSunmiDevice()) {
          ok = await PosPrintTemplateRuntime.printCompiledSunmi(
            output: output,
            settings: settings.copyWith(
              connectionType: PosThermalConnectionType.sunmi,
              printerBrand: PosThermalPrinterBrand.sunmi,
              paperSize: paperSize,
            ),
            copies: copies.clamp(1, 10),
            kitchenFeed: kitchenFeed,
          );
        } else {
          final bytes =
              await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
            output: output,
            settings: settings.copyWith(paperSize: paperSize),
          );
          for (var i = 0; i < copies.clamp(1, 10); i++) {
            final sent = await PosPrinterTransport.send(
              connectionType: settings.connectionType,
              bluetoothAddress: settings.bluetoothAddress,
              lanHost: settings.lanHost,
              lanPort: settings.lanPort,
              usbDeviceName: settings.usbDeviceName,
              bytes: bytes,
              sunmiFeedLines: settings.resolvedFeedBeforeCut,
            );
            if (!sent) {
              ok = false;
              break;
            }
          }
        }
      } catch (e) {
        await _api.failPosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'TEMPLATE_PREVIEW_FAIL',
          errorMessage: 'TemplatePreviewJson lỗi: $e',
        );
        _markJobSettled(jobId);
        return;
      }

    } else if (format == 'EscPosBase64') {
      // Sunmi: ESC/POS qua printEscPos hay lỗi font tiếng Việt / in ra lệnh thô.
      // Mọi job trên máy Sunmi → ưu tiên native (test JSON hoặc test slip).
      final isTest = referenceNo.toUpperCase() == 'TEST' ||
          referenceNo.toUpperCase().startsWith('TEST');
      final onSunmi = printer.isSunmi &&
          await PosPrinterTransport.isSunmiDevice();
      if (onSunmi && isTest) {
        for (var i = 0; i < copies.clamp(1, 10); i++) {
          final sent = await PosSunmiNativePrint.printTest(
            storeLabel: printer.name,
            feedLines: settings.resolvedFeedBeforeCut,
            paperWidthMm: settings.paperWidthMm,
          );
          if (!sent) {
            ok = false;
            break;
          }
        }
      } else if (onSunmi && !isTest) {
        // Không dump ESC/POS lên Sunmi (font/rác). Job phải là SaleOrderJson.
        await _api.failPosPrintJob(
          jobId,
          _agentId!,
          errorCode: 'UNSUPPORTED_ON_SUNMI',
          errorMessage:
              'Sunmi không in EscPosBase64 (lỗi font VN). Dùng SaleOrderJson / TestPrintJson.',
        );
        _markJobSettled(jobId, printed: false);
        return;
      } else {
        List<int> bytes;
        try {
          bytes = base64Decode(payload);
        } catch (e) {
          await _api.failPosPrintJob(
            jobId,
            _agentId!,
            errorCode: 'BAD_PAYLOAD',
            errorMessage: 'Payload không hợp lệ',
          );
          return;
        }
        // Máy tem TSPL nhận nhầm EscPos → USB ghi OK nhưng không ra tem.
        if (printer.isLabelPrinter) {
          final proto = (printer.textMode ?? 'tspl').toLowerCase();
          if (proto.contains('tspl') && !_payloadLooksLikeTspl(bytes)) {
            await _api.failPosPrintJob(
              jobId,
              _agentId!,
              errorCode: 'WRONG_LABEL_PROTOCOL',
              errorMessage:
                  'Máy tem TSPL nhận lệnh ESC/POS — cập nhật app gửi tem (TSPL)',
            );
            _markJobSettled(jobId, printed: false);
            return;
          }
        }
        final sunmiFeed = printer.isSunmi ? 4 : settings.resolvedFeedBeforeCut;
        // Không ép Sunmi nội bộ cho job máy LAN/BT/USB (tem).
        final conn = settings.connectionType;
        // Tem TSPL đã chứa PRINT 1,1 → copies>1 sẽ ra gấp đôi/gấp ba.
        final effectiveCopies = (printer.isLabelPrinter ||
                _payloadLooksLikeTspl(bytes))
            ? 1
            : copies.clamp(1, 10);
        // Độ đậm máy tem đặt trên máy Agent — lệnh tem do máy khác dựng không biết thiết lập này.
        var outBytes = bytes;
        final density = local?.labelDensity ?? 0;
        if (density > 0 && _payloadLooksLikeTspl(bytes)) {
          final head = String.fromCharCodes(bytes.take(160)).toUpperCase();
          if (!head.contains('DENSITY')) {
            outBytes = [...utf8.encode('DENSITY ${density.clamp(1, 15)}\r\n'), ...bytes];
          }
        }
        for (var i = 0; i < effectiveCopies; i++) {
          final sent = await PosPrinterTransport.send(
            connectionType: conn,
            bluetoothAddress: settings.bluetoothAddress,
            lanHost: settings.lanHost,
            lanPort: settings.lanPort,
            usbDeviceName: settings.usbDeviceName,
            bytes: outBytes,
            sunmiFeedLines: sunmiFeed,
          );
          if (!sent) {
            ok = false;
            break;
          }
        }
      }
    } else {
      await _api.failPosPrintJob(
        jobId,
        _agentId!,
        errorCode: 'UNSUPPORTED_FORMAT',
        errorMessage: 'Agent không hỗ trợ $format',
      );
      _markJobSettled(jobId, printed: false);
      return;
    }

    if (ok) {
      _markJobSettled(jobId);
      // Không chờ: mất mạng thì các lần thử báo xong giữ lệnh in kế tiếp hàng chục
      // giây. Job đã đánh dấu settle — server claim lại thì chỉ báo xong lại.
      unawaited(_reportComplete(jobId));
      unawaited(_api
          .reportPosPrinterHealth(printer.id, status: 'Online')
          .then<void>((_) {}, onError: (_) {}));
      NotificationOverlayManager().showSuccess(
        title: 'In xong',
        message: referenceNo.isNotEmpty
            ? 'Đơn $referenceNo — ${printer.name}'
            : printer.name,
        relatedEntityType: kPosPrintNotifyKind,
        duration: const Duration(seconds: 2),
      );
    } else {
      // Windows: lệnh kẹt giữa chừng có thể đã ra giấy → PRINT_TIMEOUT, máy bán không tự in lại ở máy khác.
      final maybe = PosWindowsSpooler.isSupported && trace.mayHavePaper;
      final reason = PosWindowsSpooler.isSupported ? trace.reason : null;
      _markJobSettled(jobId, printed: maybe);
      await _api.failPosPrintJob(
        jobId,
        _agentId!,
        errorCode: maybe ? 'PRINT_TIMEOUT' : 'PRINT_FAILED',
        errorMessage: maybe
            ? '${reason ?? 'Máy in dừng giữa chừng'} — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại'
            : printer.isSunmi
                ? 'Không in được trên Sunmi'
                : reason ?? 'Không gửi được dữ liệu tới máy in',
      );
      await _api.reportPosPrinterHealth(
        printer.id,
        status: 'Offline',
        errorMessage: reason ?? 'In thất bại trên agent',
      );
    }
  }

  Future<bool> _printPdfOnWindows(
    PosStorePrinter printer,
    PosThermalPrinterSettings settings,
    String payload,
    int copies,
    PosPrintTrace trace,
  ) async {
    final device = await PosUsbPrinter.resolveSaved(savedRaw: settings.usbDeviceName);
    if (!printer.isUsb || device == null) {
      trace.reason = 'Chứng từ A4/A5 cần máy in đã cài trong Windows';
      return false;
    }
    try {
      final r = await printPdfOnWindows(device.deviceName, base64Decode(payload.trim()), copies: copies);
      if (r.outcome == PosWinPrintOutcome.maybePrinted) trace.maybePrinted = true;
      trace.reason = r.reason;
      return r.outcome == PosWinPrintOutcome.printed;
    } catch (e) {
      trace.reason = 'Không đọc được chứng từ PDF';
      debugPrint('Print Agent PDF: $e');
      return false;
    }
  }

  /// Nhận danh sách lệnh đã in của Print Agent cũ («mã lệnh» hoặc «mã lệnh|mốc lần gửi in»).
  Future<void> adoptSettledJobs(List<String> raw) async {
    await _loadSettledJobIds();
    for (final e in raw.take(100)) {
      final cut = e.indexOf('|');
      final id = cut > 0 ? e.substring(0, cut) : e.trim();
      if (id.isEmpty) continue;
      _settledJobIds.add(id);
      if (cut > 0 && cut + 1 < e.length) _settledDispatch[id] = e.substring(cut + 1);
    }
    await _persistSettledJobIds();
  }

  Future<bool> _printKdsReadySlip({
    required PosStorePrinter printer,
    required PosThermalPrinterSettings settings,
    required Map<String, dynamic> slipMap,
    required int copies,
  }) async {
    final table = slipMap['tableName']?.toString() ?? '';
    final area = slipMap['areaName']?.toString() ?? '';

    final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
    final itemRows = <String>[];
    DateTime? earliestCall;
    final linesRaw = slipMap['lines'];
    if (linesRaw is List) {
      for (final item in linesRaw) {
        if (item is! Map) continue;
        final row = Map<String, dynamic>.from(item);
        final name = row['productName']?.toString() ?? '';
        if (name.isEmpty) continue;
        final qtyNum = (row['qty'] as num?)?.toDouble() ??
            double.tryParse('${row['qty']}') ??
            1;
        itemRows.add('${qtyFmt.format(qtyNum)} × $name');
        final c = DateTime.tryParse(row['calledAt']?.toString() ?? '');
        if (c != null && (earliestCall == null || c.isBefore(earliestCall))) {
          earliestCall = c;
        }
      }
    }
    if (itemRows.isEmpty) {
      final product = slipMap['productName']?.toString() ?? '';
      final qty = slipMap['qty'];
      final qtyNum = qty is num
          ? qty.toDouble()
          : double.tryParse('$qty') ?? 1;
      if (product.isNotEmpty) {
        itemRows.add('${qtyFmt.format(qtyNum)} × $product');
      }
    }
    if (itemRows.isEmpty) return false;

    earliestCall ??= DateTime.tryParse(slipMap['calledAt']?.toString() ?? '');
    final readyAt = DateTime.tryParse(slipMap['readyAt']?.toString() ?? '') ??
        DateTime.now();
    final calledAt = earliestCall ?? readyAt;
    final compiledLines =
        <({String name, String qty, String? unit, String? note})>[];
    if (linesRaw is List) {
      for (final item in linesRaw) {
        if (item is! Map) continue;
        final row = Map<String, dynamic>.from(item);
        final name = row['productName']?.toString() ?? '';
        if (name.isEmpty) continue;
        final qtyNum = (row['qty'] as num?)?.toDouble() ??
            double.tryParse('${row['qty']}') ??
            1;
        compiledLines.add((
          name: name,
          qty: qtyFmt.format(qtyNum),
          unit: row['unitName']?.toString(),
          note: row['note']?.toString(),
        ));
      }
    }
    if (compiledLines.isEmpty) {
      for (final row in itemRows) {
        compiledLines.add((
          name: row.contains(' × ')
              ? row.split(' × ').skip(1).join(' × ')
              : row,
          qty: row.contains(' × ') ? row.split(' × ').first : '1',
          unit: null,
          note: null,
        ));
      }
    }
    final paperSize = PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm);
    final output = PosPrintTemplateRuntime.compileKdsReadySlip(
      paperSize: paperSize,
      printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
        paperSize: paperSize,
        isSunmi: settings.printerBrand == PosThermalPrinterBrand.sunmi,
        isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
      ),
      tableName: table,
      areaName: area,
      orderNo: slipMap['orderNo']?.toString() ?? '',
      calledAt: calledAt,
      readyAt: readyAt,
      lines: compiledLines,
    );
    final printSettings = settings.copyWith(openCashDrawer: false);
    final targetIsSunmi =
        printSettings.connectionType == PosThermalConnectionType.sunmi ||
            printSettings.printerBrand == PosThermalPrinterBrand.sunmi;
    if (targetIsSunmi && await PosPrinterTransport.isSunmiDevice()) {
      return PosPrintTemplateRuntime.printCompiledSunmi(
        output: output,
        settings: printSettings,
        copies: copies.clamp(1, 10),
        kitchenFeed: true,
      );
    }
    final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
      output: output,
      settings: printSettings,
    );
    for (var i = 0; i < copies.clamp(1, 10); i++) {
      final sent = await PosPrinterTransport.send(
        connectionType: printSettings.connectionType,
        bluetoothAddress: printSettings.bluetoothAddress,
        lanHost: printSettings.lanHost,
        lanPort: printSettings.lanPort,
        usbDeviceName: printSettings.usbDeviceName,
        bytes: bytes,
        sunmiFeedLines: printSettings.resolvedFeedBeforeCut,
      );
      if (!sent) return false;
    }
    return true;
  }


  /// Gia da gom thue: uu tien flag job; khong co thi doc thiet lap ban hang local.
  Future<bool> _resolveVatIncludedInPrice(bool? fromJob, {double orderVat = 0}) async {
    if (fromJob != null) return fromJob;
    // Đơn có VAT > 0: lúc bán đã cộng thuế — in như đơn dù thiết lập đổi sau đó.
    if (orderVat > 0.5) return false;
    try {
      final s = await PosSellStoreSettings.load();
      return s.taxMode == PosSellTaxMode.includedInPrice;
    } catch (_) {
      return true;
    }
  }

  /// In hóa đơn / tạm tính / xuất kho theo mẫu thiết kế store (đồng bộ local Sunmi).
  Future<bool> _printSaleOrderWithStoreTemplate({
    required PosSaleOrder order,
    required PosThermalPrinterSettings settings,
    String? storeName,
    String? storeAddress,
    String? storePhone,
    bool mergeSameItems = true,
    String? documentTitle,
    bool warehouseSlip = false,
    List<PosSaleOrderLine>? linesOverride,
    int copies = 1,
    bool? vatIncludedInPrice,
    String? vietQrImageUrl,
  }) async {
    final docType = warehouseSlip
        ? PosPrintDocumentTypes.stockIssue
        : PosPrintDocumentTypes.saleInvoice;
    final paperSize = PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm);
    final template = await resolvePosPrintTemplate(
      documentType: docType,
      paperSize: paperSize,
    );
    final v2 = PosPrintTemplateRuntime.resolveOrPreset(
      template: template,
      documentType: docType,
      paperSize: paperSize,
      printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
        paperSize: paperSize,
        isSunmi: true,
        isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
      ),
    );

    final output = warehouseSlip
        ? PosPrintTemplateRuntime.compileStockIssue(
            template: v2,
            order: order,
            lines: linesOverride ?? order.lines,
            storeName: storeName,
            storeAddress: storeAddress,
            storePhone: storePhone,
            titleOverride: documentTitle,
          )
        : PosPrintTemplateRuntime.compileSaleOrder(
            template: v2,
            order: order,
            storeName: storeName,
            storeAddress: storeAddress,
            storePhone: storePhone,
            mergeSameItems: mergeSameItems && linesOverride == null,
            titleOverride: documentTitle,
            linesOverride: linesOverride,
            vatIncludedInPrice: await _resolveVatIncludedInPrice(vatIncludedInPrice, orderVat: order.vatAmount),
            vietQrImageUrl: vietQrImageUrl,
          );

    return PosPrintTemplateRuntime.printCompiledSunmi(
      output: output,
      settings: settings,
      copies: copies.clamp(1, 10),
    );
  }

  Future<bool> _printKitchenSlipEscPos({
    required PosThermalPrinterSettings settings,
    required bool isCancel,
    required String tableName,
    required List<({String name, String qty, String? unit, String? note})> lines,
    required String senderName,
    required String orderNo,
    required DateTime sentAt,
    required int copies,
  }) async {
    final tpl = await PosPrintConfigSession.instance.kitchenTemplate(
      isCancel: isCancel,
      force: true,
      paperSize: PosPrintPaperSizes.fromWidthMm(settings.paperWidthMm),
    );
    final v2 = PosPrintTemplateRuntime.resolveOrPreset(
      template: tpl,
      documentType: isCancel
          ? PosPrintDocumentTypes.kitchenVoid
          : PosPrintDocumentTypes.kitchenSlip,
      paperSize: settings.paperSize,
      printerProfile: PosPrintPrinterProfiles.forPaperAndBrand(
        paperSize: settings.paperSize,
        isSunmi: settings.printerBrand == PosThermalPrinterBrand.sunmi,
        isZywell: settings.printerBrand == PosThermalPrinterBrand.zywell,
      ),
    );
    final output = PosPrintTemplateRuntime.compileKitchenSlip(
      template: v2,
      tableName: tableName,
      isCancel: isCancel,
      lines: lines,
      senderName: senderName,
      orderNo: orderNo,
      sentAt: sentAt,
    );
    // Chỉ in native Sunmi khi ĐÍCH job là máy Sunmi. Job Zywell LAN/USB
    // không được dump ra máy in trong A6 chỉ vì Agent chạy trên Sunmi.
    final targetIsSunmi =
        settings.connectionType == PosThermalConnectionType.sunmi ||
            settings.printerBrand == PosThermalPrinterBrand.sunmi;
    if (targetIsSunmi && await PosPrinterTransport.isSunmiDevice()) {
      return PosPrintTemplateRuntime.printCompiledSunmi(
        output: output,
        settings: settings,
        copies: copies.clamp(1, 10),
        kitchenFeed: true,
      );
    }
    final bytes = await PosPrintTemplateRuntime.buildCompiledEscPosBytes(
      output: output,
      settings: settings,
    );
    for (var i = 0; i < copies.clamp(1, 10); i++) {
      final sent = await PosPrinterTransport.send(
        connectionType: settings.connectionType,
        bluetoothAddress: settings.bluetoothAddress,
        lanHost: settings.lanHost,
        lanPort: settings.lanPort,
        usbDeviceName: settings.usbDeviceName,
        bytes: bytes,
        sunmiFeedLines: settings.resolvedFeedBeforeCut,
      );
      if (!sent) return false;
    }
    return true;
  }

  /// Heartbeat chỉ báo printerIds mà máy này thực sự in được (USB gắn / Sunmi / LAN-BT).
  Future<List<String>> _filterLocallyPrintableIds(List<String> ids) async {
    if (ids.isEmpty) return ids;
    final out = <String>[];
    for (final id in ids) {
      if (await _canPrintPrinterLocally(id)) out.add(id);
    }
    return out;
  }

  Future<bool> _canPrintPrinterLocally(String printerId) async {
    if (printerId.isEmpty) return false;
    PosStorePrinter? printer =
        _printers.where((p) => p.id == printerId).firstOrNull;
    if (printer == null) {
      try {
        final res = await _api.getPosStorePrinter(printerId);
        if (res['isSuccess'] == true && res['data'] is Map) {
          printer =
              PosStorePrinter.fromJson(res['data'] as Map<String, dynamic>);
        }
      } catch (_) {}
    }
    if (printer == null) return false;

    // Chip Sunmi: chỉ Online / claim khi đã cài máy in nội bộ trên máy này.
    // Hardware Sunmi chưa cài → nhả job cho Agent máy đã cài (A6 K80).
    if (printer.isSunmi) {
      final sunmiLocal =
          await PosLocalPrintersStore.instance.resolveForStorePrinter(printer, exactPort: true);
      return sunmiLocal != null &&
          PosLocalPrintersStore.profileAllowsDirectLocal(sunmiLocal) &&
          sunmiLocal.connectionType == PosThermalConnectionType.sunmi &&
          await PosPrinterTransport.isSunmiDevice();
    }

    final local =
        await PosLocalPrintersStore.instance.resolveForStorePrinter(printer, exactPort: true);
    final settings = local != null
        ? local.toThermalSettings()
        : toThermalSettings(printer);

    // BT: có địa chỉ → giữ chip. LAN: probe TCP (Zywell/XP mất kết nối → không Online).
    if (settings.connectionType == PosThermalConnectionType.bluetooth) {
      return (settings.bluetoothAddress ?? '').trim().isNotEmpty;
    }


    final usbList = await PosPrinterReadiness.listUsbDevices();
    return PosPrinterReadiness.probePort(
      connectionType: settings.connectionType,
      usbDeviceName: settings.usbDeviceName,
      lanHost: settings.lanHost,
      lanPort: settings.lanPort,
      bluetoothAddress: settings.bluetoothAddress,
      usbList: usbList,
    );
  }
}
