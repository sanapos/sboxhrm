import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import '../../utils/api_datetime.dart';

import '../../utils/notification_sound.dart';
import '../../widgets/pos/pos_package_timer.dart';
import '../../widgets/pos/pos_quick_number_chips.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/pos_customer.dart';
import '../../models/pos_product.dart';
import '../../models/pos_sale_order.dart';
import '../../models/pos_sell_industry.dart';
import '../../widgets/pos/pos_split_bill_sheet.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../services/pos_network_monitor.dart';
import '../../services/pos_offline_service.dart';
import '../../services/signalr_service.dart';
import '../../utils/permission_navigation.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../utils/pos_owner_password_gate.dart';
import '../../utils/pos_device_identity.dart';
import '../../utils/pos_draft_open.dart';
import '../../utils/pos_floor_realtime.dart';
import '../../utils/pos_kitchen_print.dart';
import '../../utils/pos_pending_print_store.dart';
import '../../utils/pos_print_template_runtime.dart' show PosKitchenSlipInfo;
import '../../utils/pos_resource_words.dart';
import '../../utils/pos_sell_print_settings.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/pos_table_label.dart';
import '../../utils/safe_navigator.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_deposit_payment_picker.dart';
import '../../widgets/pos/pos_h_scroll_chip_row.dart';
import '../../widgets/pos/pos_numeric_keypad.dart';
import '../../widgets/pos/pos_offline_banner.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/pos_stay_guests_sheet.dart';
import '../../widgets/pos/pos_vnd_thousands_formatter.dart';
import '../../widgets/pos/pos_still_picture.dart';
import 'pos_appointment_day_screen.dart';
import 'pos_kitchen_void_list_screen.dart';
import 'pos_kds_screen.dart';
import 'setup_wizard/pos_setup_quick_tables.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/l10n/app_ui_locale.dart';
import '../../widgets/hrm_page_chrome.dart';

import '../../theme/sbox_tokens.dart';
import '../../utils/pos_request_id.dart';
import '../../utils/pos_server_clock.dart';
import '../../widgets/pos/pos_take_over_dialog.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';
/// Kết quả chọn bàn/phòng từ sơ đồ.
typedef PosFloorSelectCallback = void Function(Map<String, dynamic> result);

/// Bàn vừa trả về trống (để màn bán hủy draft gắn bàn đó).
typedef PosFloorResourceFreedCallback = void Function(String resourceId);

/// Bàn có người mở nhưng không món, không lịch đặt, không máy khác giữ — tức là bàn bị bỏ quên.
bool isSeatLeftEmpty(PosServiceResourceDto r, String? deviceId) =>
    !r.isFree &&
    !r.isDirty &&
    !r.isPaused &&
    !r.hasReservation &&
    !r.isReserved &&
    r.lineCount <= 0 &&
    !r.isLockedByOtherDevice(deviceId);

/// Sơ đồ khu vực — ô bàn/ghế/phòng với màu trạng thái, giờ, tạm tính.
///
/// [manageMode] = true: thêm/sửa khu–bàn, kéo sắp xếp vị trí (vào từ Nhiều hơn).
/// [manageMode] = false: chỉ chọn bàn / thao tác bán (nhúng trong Bán hàng).
class PosResourceFloorScreen extends StatefulWidget {
  const PosResourceFloorScreen({
    super.key,
    this.embedded = false,
    this.onSelect,
    this.onResourceFreed,
    this.showAppBar = true,
    this.autoRefreshSeconds = 20,
    this.sellProfile,
    this.manageMode = true,
    this.onHome,
    this.zeroPendingKitchenResourceIds = const {},
    this.billRequestedResourceIds = const {},
    this.releasedOrderIds = const {},
    this.freedResourceIds = const {},
    this.localTables = const {},
    this.onReconcileOptimisticFlags,
    this.promptGuestCountOnOpen = false,
    this.allowProvisionalBill = true,
    this.onActiveTotalsChanged,
    this.searchQuery = '',
    this.pendingOpenCode,
    this.pendingOpenToken = 0,
    this.paneActive = true,
    this.onKitchenPrintFailed,
    this.beforeOpenOrder,
  });

  /// Chờ trước khi giành quyền một đơn (màn bán đang nhả khóa chính đơn đó vì vừa rời bàn).
  final Future<void> Function(String orderId)? beforeOpenOrder;

  /// Báo bếp từ sơ đồ in lỗi / treo → đưa phiếu vào «In treo» của màn bán. Máy chủ đã đánh dấu «đã báo bếp»
  /// trước khi in: phiếu mất mà không vào hàng chờ thì món chìm luôn.
  final void Function(PendingKitchenPrintJob job)? onKitchenPrintFailed;

  /// Nhúng trong màn bán hàng (không push route).
  final bool embedded;
  final PosFloorSelectCallback? onSelect;
  final PosFloorResourceFreedCallback? onResourceFreed;
  final bool showAppBar;
  final int autoRefreshSeconds;
  final PosSellProfile? sellProfile;

  /// true = quản lý mặt bằng; false = chỉ bán / chọn bàn.
  final bool manageMode;

  /// Nút về trang chủ (khi nhúng bán hàng).
  final VoidCallback? onHome;

  /// Tổng tạm tính + số bàn đang có đơn (nhúng top bar bán hàng).
  final void Function(double subtotal, int activeCount)? onActiveTotalsChanged;

  /// Bàn vừa báo bếp xong — ép badge chờ bếp = 0 đến khi server khớp.
  final Set<String> zeroPendingKitchenResourceIds;

  /// Bàn vừa in tạm tính — ép màu vàng cam đến khi server khớp.
  final Set<String> billRequestedResourceIds;

  /// Đơn máy này vừa nhả khóa khi về sơ đồ — không hiện «đang giữ».
  final Set<String> releasedOrderIds;

  /// Bàn máy này vừa TT / trả trống — tô Free ngay, không chờ GET.
  final Set<String> freedResourceIds;

  /// Bàn (mã chữ thường) có hóa đơn đang giữ trên máy lúc mất mạng.
  final Map<String, PosFloorLocalTable> localTables;

  /// Sau mỗi GET: gỡ cờ lạc quan đã khớp / bị máy khác ghi đè (tránh kẹt đến khi mở lại app).
  final void Function({
    Set<String> dropFreed,
    Set<String> dropKitchen,
    Set<String> dropBill,
  })? onReconcileOptimisticFlags;

  /// Hỏi số khách khi mở bàn trống (Thiết lập ngành POS).
  final bool promptGuestCountOnOpen;

  /// Cho phép tạm tính (Thiết lập ngành POS).
  final bool allowProvisionalBill;

  /// Lọc bàn theo tên / mã / khu (từ thanh tìm màn bán).
  final String searchQuery;

  /// Mã quét/submit từ thanh tìm — tăng [pendingOpenToken] để mở bàn khớp.
  final String? pendingOpenCode;
  final int pendingOpenToken;

  /// false khi pane Offstage — không poll/rebuild đồng hồ.
  final bool paneActive;

  @override
  State<PosResourceFloorScreen> createState() => PosResourceFloorScreenState();
}

class PosResourceFloorScreenState extends State<PosResourceFloorScreen> {
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  List<PosServiceAreaDto> _areas = [];
  List<PosServiceResourceDto> _resources = [];
  String? _areaFilter;
  bool _loading = true;
  String? _error;
  bool _layoutEdit = false;
  /// Vị trí lúc bắt đầu sắp xếp — lưu chỉ gửi bàn đã đổi (không ghi đè vị trí máy khác vừa xếp).
  Map<String, ({double? x, double? y})> _layoutBaseline = const {};
  bool _draggingLayout = false;
  int? _dragIndex;
  int? _dragPointer;
  Timer? _poll;
  Timer? _clock;
  String? _deviceId;
  final _floorRealtime = PosFloorRealtimeSubscription(
    debounce: const Duration(milliseconds: 650),
  );
  String? _openingResourceId;

  /// Đơn của lần chọn bàn gần nhất đã báo cho màn bán — không được nhả khóa.
  String? _emittedOrderId;
  int _openGen = 0;
  bool _reloadInFlight = false;
  bool _reloadQueued = false;
  DateTime? _lastSuccessfulReloadAt;

  /// Đã có dữ liệu sống từ server (bản lưu trên máy chỉ để hiện sơ đồ ngay).
  bool _liveLoaded = false;
  StreamSubscription<bool>? _connSub;
  AppLifecycleListener? _lifecycle;
  Completer<void>? _liveWaiter;
  int _silentReloads = 0;
  bool _areasStale = false;
  PosSellProfile? _loadedSellProfile;

  /// «bàn» / «ghế» / «phòng»: chữ gọi chung mọi ô của quán. Từng ô thì hỏi [_nounOf] — quán vừa karaoke vừa bi-a có cả
  /// phòng lẫn bàn.
  String get _resNoun {
    if (!identical(_nounSource, _resources) || _nounProfile != _sellProfile) {
      _nounSource = _resources;
      _nounProfile = _sellProfile;
      _storeNoun = posStoreResourceNoun(_sellProfile, _resources);
    }
    return _storeNoun;
  }

  List<PosServiceResourceDto>? _nounSource;
  PosSellProfile? _nounProfile;
  String _storeNoun = 'bàn';

  String _nounOf(PosServiceResourceDto r) =>
      posResourceNoun(_sellProfile, name: r.name, kind: r.resourceKind);

  /// Chữ gọi ô [id] cho màn bán; đơn chưa gắn ô nào thì theo cả quán.
  String nounForResource(String? id, {String? name}) {
    final r = (id ?? '').isEmpty ? null : _resources.where((x) => x.id == id).firstOrNull;
    if (r != null) return _nounOf(r);
    return (name ?? '').trim().isEmpty ? _resNoun : posResourceNoun(_sellProfile, name: name);
  }

  /// Câu viết cho quán ăn («Không tìm thấy bàn») hiện theo chữ gọi ô [of], hoặc theo cả quán.
  String _resText(String vietnamese, {PosServiceResourceDto? of, List<String?> keep = const []}) =>
      posResourceText(vietnamese, of == null ? _resNoun : _nounOf(of), keep: keep);

  /// [_resText] cho câu có một con số: «Bàn còn {0} món». Dịch cả câu rồi mới điền số, ngành nào cũng đủ câu.
  String _resCount(String vietnamese, int n, {PosServiceResourceDto? of}) =>
      _resText(vietnamese, of: of).replaceFirst('{0}', '$n');

  // Hai nhãn ngắn ghi đủ chữ, không ghép chữ gọi ô: mẫu dịch «Chuyển {0}» sẽ bắt nhầm câu khác.
  static String _transferLabel(String noun) =>
      switch (noun) { 'phòng' => 'Chuyển phòng', 'ghế' => 'Chuyển ghế', _ => 'Chuyển bàn' };
  static String _splitLabel(String noun) =>
      switch (noun) { 'phòng' => 'Tách phòng', 'ghế' => 'Tách ghế', _ => 'Tách bàn' };

  PosSellProfile get _sellProfile =>
      widget.sellProfile ?? _loadedSellProfile ?? PosSellProfile.restaurant;

  bool get _isFnB => _sellProfile == PosSellProfile.restaurant;

  /// Cửa hàng bật nút «Báo chế biến» (mặc định chỉ nhà hàng; karaoke / salon bật trong Thiết lập SBOX › Màn hình bán hàng).
  bool? _loadedKitchenOn;
  bool get _kitchenOn => _loadedKitchenOn ?? _isFnB;

  String get _kitchenWord =>
      _sellProfile.usesKitchenNotify ? 'Báo bếp' : 'Báo chế biến';

  /// Mã báo bếp đang chờ theo phiên bàn (giữ lại khi lần gửi trước lỗi mạng).
  final Map<String, String> _kitchenSendKeys = {};
  /// Cửa hàng bật tính tiền giờ (salon tính giờ theo ghế cũng cần tạm dừng / chốt giờ).
  bool _hourlyBillingOn = false;
  /// Bàn / phòng tính giờ: ngành bi-a / karaoke, hoặc ngành khác (salon, cafe có bàn bi-a…) đã bật tính giờ.
  /// Trước chỉ bi-a / salon — quán F&B bật tính giờ mất tạm dừng / chốt giờ, trả bàn đang chạy giờ không hỏi mật khẩu.
  bool get _isHourly =>
      _sellProfile == PosSellProfile.roomHourly || (!_isHotel && _hourlyBillingOn);
  bool get _isHotel => _sellProfile == PosSellProfile.hotel;
  bool get _usesAppointmentCalendar => _sellProfile.usesTimedBooking;
  String get _bookingChipLabel => 'Đặt lịch';
  /// Bàn đang chờ mà chưa có dịch vụ tính giờ: karaoke / salon mọi bàn; quán ăn / cafe đã bật tính giờ chỉ bàn có
  /// dịch vụ giờ mặc định (bàn bi-a) — trước đây bàn bi-a trong quán cafe không được nhắc.
  bool _warnMissingTimed(PosServiceResourceDto r) =>
      _sellProfile == PosSellProfile.roomHourly ||
      _sellProfile == PosSellProfile.salon ||
      (_isHourly && (r.defaultServiceProductId ?? '').isNotEmpty);

  /// Bàn máy này đang **sửa** (có khóa), không tính bàn tạm rời.
  List<PosServiceResourceDto> get _tablesHeldByMe => _resources
      .where((r) =>
          r.isActivelyOpen &&
          r.isLockedByDevice(_deviceId) &&
          (r.openOrderId == null ||
              !widget.releasedOrderIds.contains(r.openOrderId)))
      .toList();

  @override
  void initState() {
    super.initState();
    PosManagerApproval.attach(context);
    // Luôn đọc cài đặt ngành: cần cờ tính tiền giờ kể cả khi đã truyền sẵn ngành.
    unawaited(_loadSellProfile());
    unawaited(_loadDeviceId());
    if (!widget.manageMode) unawaited(_readLastSeat());
    // Hiện sơ đồ đã lưu trên máy ngay (tên / vị trí bàn) — trạng thái cập nhật sau vài trăm ms.
    unawaited(_restoreFloorCache());
    PosOfflineService.instance.tablesVersion.addListener(_onOfflineTablesChanged);
    _reload();
    // Bán hàng: poll 8–12s làm fallback; SignalR PosFloorChanged reload tức thì.
    // manageMode giữ autoRefreshSeconds (mặc định 20).
    final pollSec = widget.manageMode
        ? widget.autoRefreshSeconds
        : (widget.autoRefreshSeconds > 0
            ? widget.autoRefreshSeconds.clamp(8, 12)
            : 10);
    if (pollSec > 0) {
      _poll = Timer.periodic(
        Duration(seconds: pollSec),
        (_) {
          if (!mounted || _layoutEdit || !widget.paneActive) return;
          // Đang nối realtime (PosFloorChanged báo ngay khi bàn đổi) → poll dự phòng 30s.
          final last = _lastSuccessfulReloadAt;
          if (!widget.manageMode &&
              SignalRService().isConnected &&
              last != null &&
              DateTime.now().difference(last) < const Duration(seconds: 30)) {
            return;
          }
          _reload(silent: true);
        },
      );
    }
    _floorRealtime.start((event) {
      final reason = PosSyncReasons.of(event);
      if (PosSyncReasons.notFloor.contains(reason)) return;
      if (reason == 'layoutchanged') _areasStale = true;
      // heal khi có sự kiện realtime — tránh ghost Occupied đến khi mở lại app.
      if (mounted && !_layoutEdit && widget.paneActive) {
        _reload(silent: true, heal: true);
      }
    });
    // Nối lại realtime / mở lại app → có thể lỡ sự kiện: tải lại ngay.
    _connSub = SignalRService().onConnectionStateChanged.listen((connected) {
      if (connected && mounted && !_layoutEdit && widget.paneActive) {
        _reload(silent: true, heal: true);
      }
    });
    _lifecycle = AppLifecycleListener(onResume: () {
      if (mounted && !_layoutEdit && widget.paneActive) _reload(silent: true, heal: true);
    });
    // Đồng hồ bàn: 15s đủ (hiển thị phút); bàn có gói giờ đếm ngược → cập nhật mỗi giây + báo hết giờ.
    var tick = 0;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _layoutEdit || !widget.paneActive) return;
      tick++;
      final hasCountdown = _resources.any((r) => r.timerEndsAt != null && r.isActivelyOpen);
      if (hasCountdown) _checkFloorTimers();
      // Đếm ngược từng ô do _FloorCountdown tự vẽ; cả sơ đồ chỉ dựng lại 15 giây / lần.
      if (tick % 15 == 0 &&
          (hasCountdown || _resources.any((r) => r.liveElapsedMinutes > 0))) {
        setState(() {});
      }
    });
  }

  static const _lastSeatKey = 'pos_last_open_seat_v1';

  /// Bàn máy này mở gần nhất ở LẦN CHẠY TRƯỚC. App bị tắt ngang (hết pin, cập nhật) lúc vừa mở bàn chưa gọi món
  /// thì bàn đó kẹt «-- · 1 khách»: lần tải sơ đồ đầu tiên thấy vẫn không món, không máy nào giữ → trả về trống.
  String? _leftSeatId;

  Future<void> _readLastSeat() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _openingResourceId != null) return;
    _leftSeatId = prefs.getString(_lastSeatKey);
  }

  void _rememberSeat(String resourceId) {
    // Từ lúc nhân viên tự mở bàn trong lần chạy này thì không dọn nữa — có thể chính là bàn đang dùng.
    _leftSeatId = null;
    unawaited(SharedPreferences.getInstance().then((p) => p.setString(_lastSeatKey, resourceId)));
  }

  Future<void> _freeLeftSeat() async {
    final id = _leftSeatId;
    if (id == null || _deviceId == null || _openingResourceId != null) return;
    _leftSeatId = null;
    final r = _resources.where((x) => x.id == id).firstOrNull;
    // Phòng tính giờ: chưa có món vẫn đang chạy giờ — để nhân viên tự xử lý.
    if (r == null || !isSeatLeftEmpty(r, _deviceId) || _isHourly || _isHotel) return;
    final res = await _api.freePosServiceResource(id);
    if (mounted && res['isSuccess'] == true) unawaited(_reload(silent: true));
  }

  void _markLive() {
    _liveLoaded = true;
    final w = _liveWaiter;
    _liveWaiter = null;
    if (w != null && !w.isCompleted) w.complete();
  }

  Future<void> _waitLive() async {
    if (_liveLoaded) return;
    final w = _liveWaiter ??= Completer<void>();
    await w.future.timeout(const Duration(seconds: 6), onTimeout: () {});
  }

  String _floorCacheKey() {
    final sid = Provider.of<AuthProvider>(context, listen: false).user?.storeId ?? '';
    // Bản lưu theo chi nhánh: đổi chi nhánh lúc mạng chậm / mất mạng không hiện bàn của chi nhánh cũ.
    final branch = ApiService.currentBranchId ?? '';
    return sid.isEmpty ? '' : 'pos_floor_cache_v1_$sid${branch.isEmpty ? '' : '_$branch'}';
  }

  /// Lưu sơ đồ (khu + bàn) để lần mở sau hiện ngay. Trạng thái trong bản lưu chỉ để hiển thị.
  List? _floorCacheAreas;
  String? _floorCacheLast;
  DateTime? _floorCacheAt;

  Future<void> _saveFloorCache(List? areasRaw, List resourcesRaw) async {
    try {
      final key = _floorCacheKey();
      if (key.isEmpty) return;
      // Bản lưu chỉ để hiện ngay lúc mở lại — reload chạy theo MỌI sự kiện bàn của cả cửa hàng,
      // ghi prefs mỗi lần là ghi lại cả tệp XML. Tối đa 1 lần / 60 giây, giống hệt thì bỏ qua.
      final now = DateTime.now();
      final at = _floorCacheAt;
      if (areasRaw == null && at != null && now.difference(at) < const Duration(seconds: 60)) {
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      Object? areas = areasRaw ?? _floorCacheAreas;
      if (areas == null) {
        final old = prefs.getString(key);
        areas = old == null ? null : (jsonDecode(old) as Map)['areas'];
      }
      if (areas is! List) return;
      _floorCacheAreas = areas;
      _floorCacheAt = now;
      final s = jsonEncode({'areas': areas, 'resources': resourcesRaw});
      if (s == _floorCacheLast) return;
      _floorCacheLast = s;
      await prefs.setString(key, s);
    } catch (_) {}
  }

  Future<void> _restoreFloorCache() async {
    try {
      final key = _floorCacheKey();
      if (key.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || !mounted || _liveLoaded || _resources.isNotEmpty) return;
      final m = jsonDecode(raw) as Map;
      final areas = ((m['areas'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => PosServiceAreaDto.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      final resources = ((m['resources'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => PosServiceResourceDto.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      if (resources.isEmpty || !mounted || _liveLoaded) return;
      setState(() {
        _areas = areas;
        posKnownResources = _resources = resources.map(_patchResourceFlags).toList();
        _loading = false;
        // Mất mạng: lượt tải lỗi có thể xong trước bản lưu — vẫn hiện sơ đồ đã lưu thay vì dòng báo lỗi.
        _error = null;
      });
    } catch (_) {}
  }

  /// Đã báo (bàn|mốc hết giờ|giai đoạn) — mỗi mốc chỉ báo 1 lần trên máy này.
  final Set<String> _floorTimerAlerted = {};

  void _checkFloorTimers() {
    final now = posServerUtcNow();
    for (final r in _resources) {
      final ends = r.timerEndsAt;
      if (ends == null || !r.isActivelyOpen) continue;
      final left = ends.difference(now);
      final key = '${r.id}|${ends.toIso8601String()}';
      final name = r.name.isNotEmpty ? r.name : r.code;
      if (left <= Duration.zero) {
        // Mở sơ đồ khi đã quá giờ lâu → chỉ tô đỏ, không kêu lại.
        if (_floorTimerAlerted.add('$key|over') && left > const Duration(minutes: -2)) {
          NotificationSound().play();
          NotificationOverlayManager().showError(
            title: 'HẾT GIỜ',
            message: tr('$name · ${r.timerName ?? 'Gói giờ'} đã hết — đang tính quá giờ'),
          );
        }
      } else if (r.timerAlertBeforeMinutes > 0 && left <= Duration(minutes: r.timerAlertBeforeMinutes)) {
        if (_floorTimerAlerted.add('$key|soon')) {
          NotificationSound().play();
          NotificationOverlayManager().showWarning(
            title: 'Sắp hết giờ',
            message: tr('$name · ${r.timerName ?? 'Gói giờ'}: còn ${PosPackageTimerCalc.fmt(left)}'),
          );
        }
      }
    }
  }

  Future<void> _loadSellProfile() async {
    try {
      final res = await _api.getPosSellSettings();
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] is Map) {
        final dto = PosStoreSellSettingsDto.fromJson(
          Map<String, dynamic>.from(res['data'] as Map),
        );
        setState(() {
          _loadedSellProfile = dto.sellProfile;
          _hourlyBillingOn = dto.enableHourlyBilling;
          _loadedKitchenOn = dto.kitchenNotifyEnabled;
        });
      }
    } catch (_) {}
  }

  Future<void> _loadDeviceId() async {
    final device = await PosDeviceIdentity.get();
    if (!mounted) return;
    setState(() => _deviceId = device.id);
  }

  PosServiceResourceDto _patchResourceFlags(PosServiceResourceDto r) =>
      _applyLocalTable(_applyOfflineHeld(_applyPaidOffline(_patchResourceFlagsBase(r))));

  /// Khách đã trả tiền lúc mất mạng, đơn còn chờ gửi: máy chủ (và bản sơ đồ lưu trên máy) vẫn báo bàn có khách → hiện
  /// trống để đón khách mới. Đơn bị kẹt thì giữ theo máy chủ, bấm vào nói rõ lý do ([_openResource]).
  PosServiceResourceDto _applyPaidOffline(PosServiceResourceDto r) {
    final paid = PosOfflineService.instance.paidOffline(r.openOrderId);
    return paid != null && !paid.stuck && _billsLeft(r).isEmpty ? r.asLocallyFreed() : r;
  }

  /// Hóa đơn của bàn còn phải thu: bỏ hóa đơn tách rỗng và hóa đơn đã thu lúc mất mạng.
  List<PosResourceDraftBillDto> _billsLeft(PosServiceResourceDto r) => r.draftBills
      .where((b) =>
          b.id.isNotEmpty &&
          !(b.isSplit && b.lineCount <= 0) &&
          PosOfflineService.instance.paidOffline(b.id) == null)
      .toList();

  /// Hóa đơn mở ra khi bấm bàn: hóa đơn chính, hoặc hóa đơn còn lại nếu hóa đơn chính đã thu lúc mất mạng.
  String? _billToOpen(PosServiceResourceDto r) => PosOfflineService.instance.paidOffline(r.openOrderId) == null
      ? r.openOrderId
      : _billsLeft(r).firstOrNull?.id;

  /// Bàn mở trên máy này lúc mất mạng: máy chủ chưa biết → hiện «đang dùng» (máy chủ báo máy khác
  /// đã mở bàn thì giữ theo máy chủ). Bàn hết giữ offline → về trống, trừ khi đã lên máy chủ thành hóa đơn.
  PosServiceResourceDto _applyOfflineHeld(PosServiceResourceDto r) {
    final held = PosOfflineService.instance.offlineTable(r.id);
    if (held != null) {
      if (!(r.isFree || r.isDirty || PosOfflineService.isOfflineSession(r.openSessionId))) return r;
      return r.asOfflineHeld(
        sessionId: held['sessionId']?.toString() ?? 'offline-',
        startedAt: DateTime.tryParse(held['startedAt']?.toString() ?? ''),
        guests: (held['guests'] as num?)?.toInt() ?? 1,
        deviceId: _deviceId,
      );
    }
    if (!PosOfflineService.isOfflineSession(r.openSessionId)) return r;
    final opened = PosOfflineService.instance.openedTable(r.id);
    return opened == null
        ? r.asLocallyFreed()
        : r.asOfflineHeld(
            sessionId: opened.session,
            orderId: opened.order,
            startedAt: r.sessionStartedAt,
            guests: r.guestCount,
            deviceId: _deviceId,
          );
  }

  /// Mất mạng thì sơ đồ đứng ở lần tải cuối: bàn máy này mở sau đó vẫn ghi «Trống», món gọi thêm không vào tiền bàn, nhân viên xếp
  /// khách mới vào bàn đang có người → lấy theo hóa đơn đang giữ trên máy.
  PosServiceResourceDto _applyLocalTable(PosServiceResourceDto r) {
    final t = widget.localTables[r.id.toLowerCase()];
    if (t == null) return r;
    if (r.isFree || r.isDirty) {
      r = r.asOfflineHeld(
        sessionId: t.sessionId,
        orderId: t.orderId,
        startedAt: t.startedAt,
        guests: t.guests,
        deviceId: _deviceId,
      );
    } else if (t.orderId == null ? r.openSessionId != t.sessionId : r.openOrderId != t.orderId) {
      return r; // máy chủ báo bàn đang có hóa đơn khác
    }
    return r.copyWith(subtotal: t.total, lineCount: t.lines, pendingKitchenCount: t.kitchen);
  }

  void _onOfflineTablesChanged() {
    if (!mounted) return;
    setState(() => _resources = _resources.map(_patchResourceFlags).toList());
    _notifyActiveTotals();
    // Đơn vừa lên máy chủ hoặc vừa bị từ chối → lấy lại trạng thái thật của bàn.
    if (PosNetworkMonitor.instance.reachable.value) refreshQuiet();
  }

  /// Mất kết nối máy chủ: bàn mở offline trên máy này → vào lại; bàn trống → mở offline (máy Android
  /// đã bật bán offline); bàn đang có đơn trên máy chủ → màn bán xử lý (chỉ vào lại bàn đang mở trên máy này).
  Future<void> _openResourceOffline(PosServiceResourceDto r) async {
    final off = PosOfflineService.instance;
    final held = off.offlineTable(r.id);
    if (held != null) {
      _emitSelect(_tableSelectPayload(r, extra: {
        'saleOrderId': null,
        'sessionId': held['sessionId']?.toString(),
        'orderNo': null,
        'startedAt': held['startedAt']?.toString(),
        'guestCount': (held['guests'] as num?)?.toInt() ?? 1,
        'accumulatedPauseMinutes': 0,
        'isPaused': false,
        'pausedAt': null,
        'offlineOpen': true,
      }));
      return;
    }
    if (!(r.isFree || r.isDirty)) {
      _emitSelect(_tableSelectPayload(r, extra: {'offlineTap': true}));
      return;
    }
    final reason = off.offlineTableBlockedReason();
    if (reason != null) {
      NotificationOverlayManager().showError(
        title: _resText('Mất mạng — chưa mở bàn được', of: r),
        message: reason,
      );
      return;
    }
    final guests = widget.promptGuestCountOnOpen ? await _promptGuestCount(r) : 1;
    if (guests == null || !mounted) return;
    _emitSelect(_tableSelectPayload(r, extra: {
      'saleOrderId': null,
      'sessionId': 'offline-${PosRequestId.newId()}',
      'orderNo': null,
      'startedAt': posServerUtcNow().toIso8601String(),
      'guestCount': guests,
      'accumulatedPauseMinutes': 0,
      'isPaused': false,
      'pausedAt': null,
      'offlineOpen': true,
    }));
  }

  PosServiceResourceDto _patchResourceFlagsBase(PosServiceResourceDto r) {
    final rid = r.id.toLowerCase();
    final markedFreed =
        widget.freedResourceIds.any((e) => e.toLowerCase() == rid);
    // Chỉ ép Free khi server chưa xác nhận trống VÀ chưa bị máy khác mở lại.
    if (markedFreed) {
      final reopened = r.hasOpenSession ||
          r.isOccupied ||
          r.isHolding ||
          r.isReserved ||
          r.isBillRequested ||
          r.isPaused ||
          (r.lineCount > 0);
      if (!reopened && !r.isFree && !r.isDirty) {
        return r.asLocallyFreed();
      }
      // Free/Dirty = đã khớp; Occupied… = máy khác đã lấy — không đè nữa.
    }
    // Badge bếp: chỉ ép 0 khi server vẫn còn pending cũ; nếu đã về 0 thì thôi
    // (để lần order sau hiện đúng — không kẹt 0 đến hết phiên app).
    final zeroKitchen =
        widget.zeroPendingKitchenResourceIds.any((e) => e.toLowerCase() == rid) &&
            r.pendingKitchenCount > 0;
    final forceBill =
        widget.billRequestedResourceIds.any((e) => e.toLowerCase() == rid) &&
            !r.billRequested &&
            !r.isBillRequested &&
            (r.hasOpenSession ||
                r.lineCount > 0 ||
                (r.occupancyStatus != 'Free' &&
                    r.occupancyStatus != 'Available' &&
                    r.occupancyStatus != 'Dirty'));
    var out = r;
    if (zeroKitchen || forceBill) {
      out = PosServiceResourceDto(
        id: r.id,
        draftBills: r.draftBills,
        draftBillCount: r.draftBillCount,
        areaId: r.areaId,
        areaName: r.areaName,
        code: r.code,
        name: r.name,
        resourceKind: r.resourceKind,
        capacity: r.capacity,
        sortOrder: r.sortOrder,
        defaultHourlyRate: r.defaultHourlyRate,
        defaultServiceProductId: r.defaultServiceProductId,
        isActive: r.isActive,
        occupancyStatus: forceBill ? 'BillRequested' : r.occupancyStatus,
        openSessionId: r.openSessionId,
        openOrderId: r.openOrderId,
        sessionStartedAt: r.sessionStartedAt,
        elapsedMinutes: r.elapsedMinutes,
        subtotal: r.subtotal,
        lineCount: r.lineCount,
        pendingKitchenCount: zeroKitchen ? 0 : r.pendingKitchenCount,
        guestCount: r.guestCount,
        billRequested: forceBill ? true : r.billRequested,
        needsCleaning: r.needsCleaning,
        orderNo: r.orderNo,
        layoutX: r.layoutX,
        layoutY: r.layoutY,
        layoutW: r.layoutW,
        layoutH: r.layoutH,
        reservationId: r.reservationId,
        reservationCustomerName: r.reservationCustomerName,
        reservationPhone: r.reservationPhone,
        reservationGuestCount: r.reservationGuestCount,
        reservationPreOrderCount: r.reservationPreOrderCount,
        reservationReservedUntil: r.reservationReservedUntil,
        reservationDepositPaid: r.reservationDepositPaid,
        reservationDepositAmount: r.reservationDepositAmount,
        reservationDepositStatus: r.reservationDepositStatus,
        lockedByDeviceId: r.lockedByDeviceId,
        lockedByDeviceName: r.lockedByDeviceName,
        lockedByDisplayName: r.lockedByDisplayName,
        lockExpiresAt: r.lockExpiresAt,
        tableSessionOpen: r.tableSessionOpen,
        hasParkedBill: r.hasParkedBill,
        reservationReservedAt: r.reservationReservedAt,
        accumulatedPauseMinutes: r.accumulatedPauseMinutes,
        pausedAt: r.pausedAt,
        timerEndsAt: r.timerEndsAt,
        timerName: r.timerName,
        timerAlertBeforeMinutes: r.timerAlertBeforeMinutes,
        billingLockedAt: r.billingLockedAt,
      );
    }
    // Máy này vừa về sơ đồ — hiện «tạm rời» ngay nếu server chưa cập nhật.
    // Máy khác đã lấy quyền → giữ theo server (đỏ / chỉ xem).
    final oid = out.openOrderId;
    if (oid != null &&
        oid.isNotEmpty &&
        widget.releasedOrderIds.contains(oid)) {
      if (out.tableSessionOpen && !out.isLockedByDevice(_deviceId)) {
        return out;
      }
      if (!out.tableSessionOpen || out.isLockedByDevice(_deviceId)) {
        return PosServiceResourceDto(
          id: out.id,
          draftBills: out.draftBills,
          draftBillCount: out.draftBillCount,
          areaId: out.areaId,
          areaName: out.areaName,
          code: out.code,
          name: out.name,
          resourceKind: out.resourceKind,
          capacity: out.capacity,
          sortOrder: out.sortOrder,
          defaultHourlyRate: out.defaultHourlyRate,
          defaultServiceProductId: out.defaultServiceProductId,
          isActive: out.isActive,
          occupancyStatus: out.lineCount > 0 ? 'Occupied' : 'Parked',
          openSessionId: out.openSessionId,
          openOrderId: out.openOrderId,
          sessionStartedAt: out.sessionStartedAt,
          elapsedMinutes: out.elapsedMinutes,
          subtotal: out.subtotal,
          lineCount: out.lineCount,
          pendingKitchenCount: out.pendingKitchenCount,
          guestCount: out.guestCount,
          billRequested: out.billRequested,
          needsCleaning: out.needsCleaning,
          orderNo: out.orderNo,
          layoutX: out.layoutX,
          layoutY: out.layoutY,
          layoutW: out.layoutW,
          layoutH: out.layoutH,
          reservationId: out.reservationId,
          reservationCustomerName: out.reservationCustomerName,
          reservationPhone: out.reservationPhone,
          reservationGuestCount: out.reservationGuestCount,
          reservationPreOrderCount: out.reservationPreOrderCount,
          reservationReservedUntil: out.reservationReservedUntil,
          reservationDepositPaid: out.reservationDepositPaid,
          reservationDepositAmount: out.reservationDepositAmount,
          reservationDepositStatus: out.reservationDepositStatus,
          lockedByDeviceId: null,
          lockedByDeviceName: null,
          lockedByDisplayName: null,
          lockExpiresAt: null,
          tableSessionOpen: false,
          hasParkedBill: true,
          reservationReservedAt: out.reservationReservedAt,
          accumulatedPauseMinutes: out.accumulatedPauseMinutes,
          pausedAt: out.pausedAt,
          timerEndsAt: out.timerEndsAt,
          timerName: out.timerName,
          timerAlertBeforeMinutes: out.timerAlertBeforeMinutes,
          billingLockedAt: out.billingLockedAt,
        );
      }
    }
    return out;
  }

  @override
  void didUpdateWidget(covariant PosResourceFloorScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final kitchenChanged = oldWidget.zeroPendingKitchenResourceIds !=
        widget.zeroPendingKitchenResourceIds;
    final billChanged =
        oldWidget.billRequestedResourceIds != widget.billRequestedResourceIds;
    final releasedChanged =
        oldWidget.releasedOrderIds != widget.releasedOrderIds;
    final freedChanged = oldWidget.freedResourceIds != widget.freedResourceIds;
    final localChanged = !mapEquals(oldWidget.localTables, widget.localTables);
    if ((kitchenChanged || billChanged || releasedChanged || freedChanged || localChanged) &&
        _resources.isNotEmpty) {
      setState(() {
        _resources = _resources.map(_patchResourceFlags).toList();
      });
      _notifyActiveTotals();
    }
    if (widget.paneActive && !oldWidget.paneActive) {
      final recent = _lastSuccessfulReloadAt != null &&
          DateTime.now().difference(_lastSuccessfulReloadAt!) <
              const Duration(seconds: 3);
      if (_resources.isEmpty || !recent) {
        unawaited(_reload(silent: true));
      }
    }
    if (widget.pendingOpenToken != oldWidget.pendingOpenToken &&
        (widget.pendingOpenCode ?? '').trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ok = tryOpenByCode(widget.pendingOpenCode!);
        if (!ok && mounted) {
          NotificationOverlayManager().showWarning(
            title: _resText('Không tìm thấy bàn'),
            message: tr(widget.pendingOpenCode!.trim()),
          );
        }
      });
    }
  }

  double _lastEmittedSubtotal = -1;
  int _lastEmittedCount = -1;

  void _notifyActiveTotals() {
    if (!widget.paneActive) return;
    final s = _activeTablesSubtotal;
    final n = _activeTableCount;
    if (s == _lastEmittedSubtotal && n == _lastEmittedCount) return;
    _lastEmittedSubtotal = s;
    _lastEmittedCount = n;
    final cb = widget.onActiveTotalsChanged;
    if (cb == null) return;
    // Tránh setState parent trong lúc build sơ đồ.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      cb(s, n);
    });
  }

  @override
  void dispose() {
    PosManagerApproval.detach(context);
    PosOfflineService.instance.tablesVersion.removeListener(_onOfflineTablesChanged);
    _poll?.cancel();
    _clock?.cancel();
    _floorRealtime.dispose();
    _connSub?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  void refreshQuiet() {
    if (!mounted || !widget.paneActive) return;
    unawaited(_reload(silent: true));
  }

  Future<void> openAppointmentCalendar({String? resourceId}) =>
      _openAppointmentCalendar(resourceId: resourceId);

  Future<void> _reload({bool silent = false, bool? heal}) async {
    if (silent && _reloadInFlight) {
      _reloadQueued = true;
      return;
    }
    if (!silent && _reloadInFlight) {
      while (_reloadInFlight) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (!mounted) return;
      }
    }
    _reloadInFlight = true;
    try {
      if (!silent) {
        setState(() {
          // Đã có sơ đồ (bản lưu / lần trước) → không che bằng vòng xoay.
          _loading = _resources.isEmpty;
          _error = null;
        });
      }
      // Khu vực hầu như không đổi: tải khi mở / khi có bàn thuộc khu chưa biết / mỗi 6 lần poll.
      final needAreas = !silent || _areas.isEmpty || _areasStale || (++_silentReloads % 6 == 0);
      final results = await Future.wait([
        needAreas
            ? _api.getPosServiceAreas()
            : Future.value(<String, dynamic>{'isSuccess': true, 'data': null}),
        _api.getPosServiceResources(heal: heal ?? !silent),
      ]);
      final areaRes = results[0];
      final resRes = results[1];
      if (!mounted) return;
      if (areaRes['isSuccess'] != true || resRes['isSuccess'] != true) {
        if (!silent) {
          setState(() {
            // Đang có sơ đồ (bản lưu / lần tải trước) thì giữ — mất mạng đã có dải báo riêng.
            _error = _resources.isNotEmpty
                ? null
                : areaRes['message']?.toString() ??
                    resRes['message']?.toString() ??
                    'Không tải được sơ đồ';
            _loading = false;
          });
        }
        return;
      }
      final rawResources = ((resRes['data'] as List?) ?? [])
          .whereType<Map>()
          .map((e) =>
              PosServiceResourceDto.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      _reconcileOptimisticFlags(rawResources);
      if (areaRes['data'] is List) {
        _areas = (areaRes['data'] as List)
            .whereType<Map>()
            .map((e) => PosServiceAreaDto.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        _areasStale = false;
      }
      final knownAreas = {for (final a in _areas) a.id};
      if (rawResources.any((r) => r.areaId.isNotEmpty && !knownAreas.contains(r.areaId))) {
        _areasStale = true; // khu mới → lần sau tải lại khu vực
      }
      posKnownResources = _resources = rawResources.map(_patchResourceFlags).toList();
      _loading = false;
      _error = null;
      _lastSuccessfulReloadAt = DateTime.now();
      _markLive();
      unawaited(_saveFloorCache(
        areaRes['data'] is List ? areaRes['data'] as List : null,
        resRes['data'] as List? ?? const [],
      ));
      // Đang mở bàn: đừng rebuild lưới — mất gesture, đơ lần bấm tiếp.
      if (_openingResourceId == null) {
        setState(() {});
      }
      _notifyActiveTotals();
      if (_leftSeatId != null) unawaited(_freeLeftSeat());
    } finally {
      _reloadInFlight = false;
      if (_reloadQueued && mounted) {
        _reloadQueued = false;
        unawaited(_reload(silent: true, heal: heal));
      }
    }
  }

  /// Gỡ cờ lạc quan đã khớp server hoặc bị ghi đè — tránh phải mở lại app.
  void _reconcileOptimisticFlags(List<PosServiceResourceDto> server) {
    final cb = widget.onReconcileOptimisticFlags;
    if (cb == null) return;
    final dropFreed = <String>{};
    final dropKitchen = <String>{};
    final dropBill = <String>{};
    for (final r in server) {
      final rid = r.id;
      final key = rid.toLowerCase();
      if (widget.freedResourceIds.any((e) => e.toLowerCase() == key)) {
        final reopened = r.hasOpenSession ||
            r.isOccupied ||
            r.isHolding ||
            r.isReserved ||
            r.isBillRequested ||
            r.isPaused ||
            r.lineCount > 0;
        if (r.isFree || r.isDirty || reopened) {
          dropFreed.add(rid);
        }
      }
      if (widget.zeroPendingKitchenResourceIds
              .any((e) => e.toLowerCase() == key) &&
          r.pendingKitchenCount == 0) {
        dropKitchen.add(rid);
      }
      if (widget.billRequestedResourceIds.any((e) => e.toLowerCase() == key)) {
        if (r.isBillRequested ||
            r.isFree ||
            r.isDirty ||
            (!r.hasOpenSession && r.lineCount <= 0)) {
          dropBill.add(rid);
        }
      }
    }
    if (dropFreed.isEmpty && dropKitchen.isEmpty && dropBill.isEmpty) return;
    cb(
      dropFreed: dropFreed,
      dropKitchen: dropKitchen,
      dropBill: dropBill,
    );
  }

  void _emitSelect(Map<String, dynamic> result) {
    _emittedOrderId = result['saleOrderId']?.toString();
    if (widget.onSelect != null) {
      widget.onSelect!(result);
      return;
    }
    // Hub / nhúng sơ đồ: không pop shell (MainLayout).
    if (widget.embedded || HrmPageChrome.hideOuterChrome(context)) return;
    SafeNavigator.popPageIfPushed(context, result);
  }

  Future<PosServiceResourceDto> _probeResourceLock(PosServiceResourceDto r) async {
    final oid = r.openOrderId;
    if (oid == null || oid.isEmpty) return r;
    final device = await PosDeviceIdentity.get();
    final res = await _api.getPosSale(
      oid,
      deviceId: device.id,
      deviceName: device.name,
    );
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return r;
    return _applyLockProbe(r, Map<String, dynamic>.from(res['data'] as Map));
  }

  /// Ghi trạng thái khóa vừa hỏi được vào ô bàn trên sơ đồ.
  PosServiceResourceDto _applyLockProbe(PosServiceResourceDto r, Map<String, dynamic> data) {
    final isLocked = data['isLocked'] == true || data['IsLocked'] == true;
    final lockedDev =
        (data['lockedByDeviceId'] ?? data['LockedByDeviceId'])?.toString();
    final lockedName =
        (data['lockedByDeviceName'] ?? data['LockedByDeviceName'])?.toString();
    final lockedWho =
        (data['lockedByDisplayName'] ?? data['LockedByDisplayName'])?.toString();
    final expRaw = data['lockExpiresAt'] ?? data['LockExpiresAt'];
    final atRaw = data['lockedAt'] ?? data['LockedAt'];
    final exp = expRaw != null
        ? parseApiUtcDateTime(expRaw.toString())?.toUtc()
        : null;
    final at =
        atRaw != null ? parseApiUtcDateTime(atRaw.toString())?.toUtc() : null;
    final now = posServerUtcNow();
    var sessionOpen = false;
    if (isLocked && exp != null && exp.isAfter(now)) {
      if (at == null) {
        sessionOpen = true;
      } else {
        sessionOpen = now.difference(at).inSeconds <= 45;
      }
    }
    final updated = PosServiceResourceDto(
      id: r.id,
      draftBills: r.draftBills,
      draftBillCount: r.draftBillCount,
      areaId: r.areaId,
      areaName: r.areaName,
      code: r.code,
      name: r.name,
      resourceKind: r.resourceKind,
      capacity: r.capacity,
      sortOrder: r.sortOrder,
      defaultHourlyRate: r.defaultHourlyRate,
      defaultServiceProductId: r.defaultServiceProductId,
      isActive: r.isActive,
      occupancyStatus: r.occupancyStatus,
      openSessionId: r.openSessionId,
      openOrderId: r.openOrderId,
      sessionStartedAt: r.sessionStartedAt,
      elapsedMinutes: r.elapsedMinutes,
      subtotal: r.subtotal,
      lineCount: r.lineCount,
      pendingKitchenCount: r.pendingKitchenCount,
      guestCount: r.guestCount,
      billRequested: r.billRequested,
      needsCleaning: r.needsCleaning,
      orderNo: r.orderNo,
      layoutX: r.layoutX,
      layoutY: r.layoutY,
      layoutW: r.layoutW,
      layoutH: r.layoutH,
      reservationId: r.reservationId,
      reservationCustomerName: r.reservationCustomerName,
      reservationPhone: r.reservationPhone,
      reservationGuestCount: r.reservationGuestCount,
      reservationPreOrderCount: r.reservationPreOrderCount,
      reservationReservedUntil: r.reservationReservedUntil,
      reservationDepositPaid: r.reservationDepositPaid,
      reservationDepositAmount: r.reservationDepositAmount,
      reservationDepositStatus: r.reservationDepositStatus,
      lockedByDeviceId: sessionOpen ? lockedDev : null,
      lockedByDeviceName: sessionOpen ? lockedName : null,
      lockedByDisplayName: sessionOpen ? lockedWho : null,
      lockExpiresAt: sessionOpen ? exp : null,
      tableSessionOpen: sessionOpen,
      hasParkedBill: !sessionOpen && r.hasOpenSession,
      reservationReservedAt: r.reservationReservedAt,
      accumulatedPauseMinutes: r.accumulatedPauseMinutes,
      pausedAt: r.pausedAt,
      timerEndsAt: r.timerEndsAt,
      timerName: r.timerName,
      timerAlertBeforeMinutes: r.timerAlertBeforeMinutes,
      billingLockedAt: r.billingLockedAt,
    );
    final patched = _patchResourceFlags(updated);
    final idx = _resources.indexWhere((x) => x.id == r.id);
    if (idx >= 0 && mounted) {
      setState(() => _resources[idx] = patched);
    }
    return patched;
  }

  /// Mở bàn đang dùng bằng một lượt gọi: vừa giành quyền sửa vừa lấy đơn, màn bán hiện món ngay khi vào.
  /// Trả null → đi từng bước như cũ (nhiều hóa đơn trên bàn, đơn đã thu / hủy, cần quyền duyệt, máy chủ bản cũ).
  Future<Map<String, dynamic>?> _openBillOnce(PosServiceResourceDto r, int gen) async {
    final orderId = _billToOpen(r) ?? '';
    if (orderId.isEmpty || _billsLeft(r).length > 1) return null;
    await widget.beforeOpenOrder?.call(orderId);
    if (!mounted || gen != _openGen) return null;
    final device = await PosDeviceIdentity.get();
    // Bàn chờ / tạm rời: lấy lại quyền kể cả khi máy kia bỏ khóa đó. Máy chủ vẫn từ chối nếu máy kia đang sửa.
    final parked = r.hasParkedBill || (r.isParked && !r.isActivelyOpen);
    final opened = await openPosDraftOnce(
      _api,
      orderId,
      deviceId: device.id,
      deviceName: device.name,
      force: parked,
    );
    if (!mounted || gen != _openGen) {
      // Đã bấm sang bàn khác trong lúc chờ: nhả ngay, không để máy khác thấy bàn này «đang mở».
      final reopened = mounted && (_openingResourceId == r.id || _emittedOrderId == orderId);
      if (opened != null && !opened.readOnly && !reopened) {
        unawaited(_api.unlockPosSaleDraft(orderId, deviceId: device.id, deviceName: device.name));
      }
      return null;
    }
    if (opened == null) return null;
    if (opened.readOnly) {
      return _tableSelectPayload(_applyLockProbe(r, opened.lock), extra: {'opened': opened});
    }
    return _payloadForBill(r, orderId, extra: {if (parked) 'forceClaim': true, 'opened': opened});
  }

  String _holderName(Map<String, dynamic> lock) => [
        for (final k in const ['lockedByDisplayName', 'lockedByDeviceName'])
          if ((lock[k] ?? '').toString().trim() case final v when v.isNotEmpty) v,
      ].join(' · ');

  /// Bàn máy khác đang mở: hỏi «Chỉ xem» hay «Vào bàn này». Trước đây chỉ cho xem, nên máy kia mở bàn rồi để đó là không
  /// máy nào khác gọi món hay thu tiền được.
  Future<void> _openHeldElsewhere(
    PosServiceResourceDto r,
    int gen, {
    required String holder,
    Map<String, dynamic>? view,
  }) async {
    void look() => view != null ? _emitSelect(view) : _emitViewOnlyTable(r);
    if (!Provider.of<PermissionProvider>(context, listen: false).canPosOrder()) return look();
    final take =
        await askPosTakeOver(context, holder: holder, say: (s, keep) => _resText(s, of: r, keep: keep));
    if (!mounted || gen != _openGen || take == null) return;
    if (!take) return look();
    final billId = view?['saleOrderId']?.toString() ?? await _chooseDraftBillId(r);
    if (!mounted || gen != _openGen || billId == null || billId.isEmpty) return;
    final device = await PosDeviceIdentity.get();
    final opened = await openPosDraftOnce(_api, billId,
        deviceId: device.id, deviceName: device.name, force: true, takeOver: true);
    if (!mounted || gen != _openGen) {
      final reopened = mounted && (_openingResourceId == r.id || _emittedOrderId == billId);
      if (opened != null && !opened.readOnly && !reopened) {
        unawaited(_api.unlockPosSaleDraft(billId, deviceId: device.id, deviceName: device.name));
      }
      return;
    }
    if (opened != null && opened.readOnly) {
      NotificationOverlayManager().showWarning(
        title: _resText('Chưa vào được bàn này', of: r),
        message: _resText(opened.message ?? 'Thử lại sau vài giây', of: r, keep: [holder]),
      );
      return look();
    }
    // Đơn vừa thu / hủy, mạng chập chờn: đi tiếp từng bước như mở bàn thường, các bước đó tự báo.
    _emitSelect(_payloadForBill(r, billId, extra: {'forceClaim': true, if (opened != null) 'opened': opened}));
  }

  void _emitViewOnlyTable(PosServiceResourceDto r) {
    if (r.openOrderId == null || r.openOrderId!.isEmpty) return;
    _emitSelect(_tableSelectPayload(r));
  }

  Future<String?> _chooseDraftBillId(PosServiceResourceDto r) async {
    final bills = _billsLeft(r);
    if (bills.length <= 1) return _billToOpen(r);
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(
                tr('Hóa đơn trên ${r.name}'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(tr('${bills.length} hóa đơn — chọn để mở')),
            ),
            const Divider(height: 1),
            for (final b in bills)
              ListTile(
                leading: Icon(
                  b.isSplit ? Icons.call_split : Icons.receipt_long,
                  color: PosTheme.kiotBlue,
                ),
                title: Text(tr(b.orderNo.isEmpty ? 'Hóa đơn' : b.orderNo)),
                subtitle: Text(tr(
                    '${b.lineCount} món · ${_moneyFmt.format(b.subtotal)} đ'
                    '${b.isSplit ? ' · Tách bill' : ''}')),
                onTap: () => Navigator.pop(ctx, b.id),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Map<String, dynamic> _payloadForBill(
    PosServiceResourceDto r,
    String billId, {
    Map<String, dynamic>? extra,
  }) {
    final split = r.draftBills.any((b) => b.id == billId && b.isSplit);
    return _tableSelectPayload(r, extra: {
      'saleOrderId': billId,
      if (split) 'sessionId': '',
      if (split) 'isSplitBill': true,
      if (split && (r.openOrderId ?? '').isNotEmpty)
        'splitFromOrderId': r.openOrderId,
      if (extra != null) ...extra,
    });
  }

  Map<String, dynamic> _tableSelectPayload(
    PosServiceResourceDto r, {
    Map<String, dynamic>? extra,
  }) =>
      {
        'saleOrderId': r.openOrderId,
        'sessionId': r.openSessionId,
        'resourceId': r.id,
        'resourceName': r.name,
        'areaName': r.areaName,
        'startedAt': r.sessionStartedAt?.toUtc().toIso8601String(),
        'guestCount': r.guestCount,
        'accumulatedPauseMinutes': r.accumulatedPauseMinutes,
        'pauseLog': r.pauseLog,
        'pausedAt': r.pausedAt?.toUtc().toIso8601String(),
        'isPaused': r.isPaused,
        'defaultHourlyRate': r.defaultHourlyRate,
        if ((r.reservationDepositStatus ?? '').toLowerCase() == 'applied' &&
            r.reservationDepositPaid > 0) ...{
          'paidAmount': r.reservationDepositPaid,
          'depositApplied': r.reservationDepositPaid,
        },
        if (extra != null) ...extra,
      };

  /// Việc bán lúc mất mạng ở bàn còn trên đường lên máy chủ: gửi xong mới mở bàn. null = chưa mở được (đã báo), hoặc vừa bấm sang
  /// bàn khác.
  Future<PosServiceResourceDto?> _sendBeforeOpen(
    PosServiceResourceDto r,
    Future<bool> Function() send, {
    required String title,
    required String message,
    required String failed,
  }) async {
    final gen = ++_openGen;
    _openingResourceId = r.id;
    final slow = Timer(
      const Duration(seconds: 1),
      () => NotificationOverlayManager().showInfo(title: title, message: message),
    );
    try {
      // Máy chủ nhận mà không trả lời: báo sau 20 giây, không bắt chờ hết giờ của từng lệnh. Việc gửi vẫn chạy tiếp ở nền.
      final sent = await send().timeout(const Duration(seconds: 20), onTimeout: () => false);
      if (!mounted || gen != _openGen) return null;
      if (!sent && PosNetworkMonitor.instance.reachable.value) {
        NotificationOverlayManager().showWarning(title: 'Chưa mở được ${r.name}', message: failed);
        return null;
      }
      if (sent) await _reload();
      if (!mounted || gen != _openGen) return null;
      return _resources.where((x) => x.id == r.id).firstOrNull ?? r;
    } finally {
      slow.cancel();
      if (_openGen == gen) _openingResourceId = null;
    }
  }

  Future<void> _openResource(
    PosServiceResourceDto r, {
    bool skipHoldingPrompt = false,
  }) async {
    final off = PosOfflineService.instance;
    final sale = off.waitingSaleOf(r.id);
    if (PosNetworkMonitor.instance.reachable.value && sale != null) {
      // Khách trước trả tiền lúc mất mạng: mở ngay thì máy chủ đưa lại đúng đơn đã thu.
      final fresh = await _sendBeforeOpen(
        r,
        () => off.sendPaidSalesOf(r.id),
        title: 'Đang gửi đơn ${sale.offlineNo}',
        message: _resText('Đơn của khách trước ở ${r.name} — gửi xong sẽ mở bàn', of: r, keep: [r.name]),
        failed: tr('Đơn ${sale.offlineNo} của khách trước chưa lên được máy chủ — thử lại sau ít giây'),
      );
      if (fresh == null) return;
      r = fresh;
    }
    if (PosNetworkMonitor.instance.reachable.value && off.hasUnsentCart(r.id, r.openOrderId)) {
      // Món gọi lúc mất mạng: mở ngay thì hóa đơn thiếu món, nhân viên gọi lại là thành đôi.
      final fresh = await _sendBeforeOpen(
        r,
        () => off.sendCartOf(r.id, r.openOrderId),
        title: 'Đang gửi món gọi lúc mất mạng',
        message: tr('Gửi xong sẽ mở ${r.name}'),
        failed: tr('Món gọi lúc mất mạng chưa lên được máy chủ — thử lại sau ít giây'),
      );
      if (fresh == null) return;
      r = fresh;
    }
    final paid = off.paidOffline(r.openOrderId);
    if (paid != null && _billsLeft(r).isEmpty) {
      if (mounted) await showPosPaidOffline(context, paid);
      return;
    }
    if (!PosNetworkMonitor.instance.reachable.value) {
      await _openResourceOffline(r);
      return;
    }
    if (!_liveLoaded) {
      // Sơ đồ đang hiện bản lưu: đợi trạng thái thật (bàn có thể vừa có khách ở máy khác).
      await _waitLive();
      if (!mounted || !_liveLoaded) return;
      final fresh = _resources.where((x) => x.id == r.id).firstOrNull;
      if (fresh == null) return;
      r = fresh;
    }
    final gen = ++_openGen;
    _openingResourceId = r.id;
    _emittedOrderId = null;
    if (!widget.manageMode) _rememberSeat(r.id);
    try {
      await _openResourceBody(r, skipHoldingPrompt: skipHoldingPrompt, gen: gen);
    } finally {
      if (_openGen == gen) _openingResourceId = null;
    }
  }

  Future<void> _openResourceBody(
    PosServiceResourceDto r, {
    required bool skipHoldingPrompt,
    required int gen,
  }) async {
    bool current() => mounted && gen == _openGen;
    if (r.showReservedOnFloor) {
      // Lịch đặt còn xa (ngoài khung giữ 60′) → cho mở bàn khách vãng lai, lịch đặt vẫn giữ.
      final walkIn = await _showReservedActions(r, allowWalkIn: true);
      if (!walkIn || !current()) return;
    }

    // Đang dùng / tạm rời / holding → vào lại đơn.
    if (r.isOccupied || r.isHolding || r.isParked) {
      final once = await _openBillOnce(r, gen);
      if (!current()) return;
      if (once != null) {
        final opened = once['opened'];
        if (opened is PosDraftOpened && opened.readOnly) {
          await _openHeldElsewhere(r, gen, holder: _holderName(opened.lock), view: once);
        } else {
          _emitSelect(once);
        }
        return;
      }
      // Luôn hỏi lại trạng thái khóa — máy khác có thể vừa vào.
      if (r.hasParkedBill || (r.isParked && !r.isActivelyOpen)) {
        r = await _probeResourceLock(r);
        if (!current()) return;
      }

      if (r.isLockedByOtherDevice(_deviceId)) {
        await _openHeldElsewhere(r, gen,
            holder: _holderName({'lockedByDisplayName': r.lockedByDisplayName, 'lockedByDeviceName': r.lockedByDeviceName}));
        return;
      }

      // Bàn chờ / tạm rời (không ai đang sửa): vào thẳng + lấy quyền — không dialog.
      if (r.hasParkedBill && !r.isActivelyOpen) {
        if (r.openOrderId != null && r.openOrderId!.isNotEmpty) {
          final billId = await _chooseDraftBillId(r);
          if (!current() || billId == null || billId.isEmpty) return;
          _emitSelect(_payloadForBill(r, billId, extra: {'forceClaim': true}));
          return;
        }
      }
      if (r.openOrderId != null && r.openOrderId!.isNotEmpty) {
        // Đơn đã TT / hủy nhưng phiên còn sót → giải phóng rồi mở bàn mới ngay.
        final probe = await _api.getPosSale(r.openOrderId!);
        if (!current()) return;
        if (PosOfflineService.shouldRetryLater(probe)) {
          // Mạng chập chờn: chưa biết hóa đơn còn hay không. Đóng phiên lúc này là bàn đang có khách bị mất giờ vào, phút tạm dừng.
          if (!PosNetworkMonitor.instance.reachable.value) return _openResourceOffline(r);
          NotificationOverlayManager().showError(
            title: 'Không mở được',
            message: probe['message']?.toString() ?? 'Lỗi',
          );
          return;
        }
        if (probe['isSuccess'] == true && probe['data'] is Map) {
          final st = (probe['data']['status'] ?? probe['data']['Status'] ?? '')
              .toString()
              .toLowerCase();
          if (st != 'draft') {
            if (r.openSessionId != null && r.openSessionId!.isNotEmpty) {
              await _api.closePosResourceSession(r.openSessionId!);
            }
            if (!current()) return;
            await _reload();
            if (!current()) return;
            final freed =
                _resources.where((x) => x.id == r.id).firstOrNull ?? r;
            // Còn Occupied (draft mồ côi) → OpenSession heal; Free → mở mới.
            await _startResourceSession(freed, openGen: gen);
            return;
          }
        } else if (probe['isSuccess'] != true) {
          // Không tải được đơn (đã xóa/lỗi) — đóng phiên sót rồi mở mới.
          if (r.openSessionId != null && r.openSessionId!.isNotEmpty) {
            await _api.closePosResourceSession(r.openSessionId!);
          }
          if (!current()) return;
          await _reload();
          if (!current()) return;
          final freed = _resources.where((x) => x.id == r.id).firstOrNull ?? r;
          await _startResourceSession(freed, openGen: gen);
          return;
        }
        final billId = await _chooseDraftBillId(r);
        if (!current() || billId == null || billId.isEmpty) return;
        _emitSelect(_payloadForBill(r, billId));
      } else {
        // Occupied/Holding không có openOrderId (draft mồ côi) → OpenSession gắn lại.
        await _startResourceSession(r, openGen: gen);
      }
      return;
    }

    final guests = widget.promptGuestCountOnOpen
        ? await _promptGuestCount(r)
        : 1;
    if (guests == null || !current()) return;
    await _startResourceSession(r, guestCount: guests, openGen: gen);
  }

  Future<int?> _promptGuestCount(PosServiceResourceDto r) async {
    final maxGuests = r.capacity > 0 ? r.capacity : 99;
    var guests = maxGuests < 2 ? 1 : 2;
    final ctrl = TextEditingController(text: '$guests');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(tr('Mở ${r.name}')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                tr(r.capacity > 0
                    ? 'Số khách (tối đa $maxGuests)'
                    : 'Số khách'),
                style: const TextStyle(
                    fontSize: 13, color: PosTheme.textSecondary),
              ),
              const SizedBox(height: 8),
              // Đủ từng số 1…20 (không quá sức chứa) — trước bàn lớn chỉ có 1 · 2 · 4 · 6 · 8.
              PosQuickNumberChips(
                max: maxGuests < 20 ? maxGuests : 20,
                selected: guests,
                onPick: (n) => setLocal(() {
                  guests = n;
                  ctrl.text = '$n';
                }),
              ),
              const SizedBox(height: 8),
              PosNoSoftKeyboardField(
                controller: ctrl,
                allowDecimal: false,
                keypadTitle: 'Số khách',
                decoration: InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: tr('Số khác'),
                  isDense: true,
                ),
                onChanged: (v) {
                  final n = int.tryParse(v.trim());
                  if (n != null) setLocal(() => guests = n.clamp(1, maxGuests));
                },
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Huỷ'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                // Theo ngành như tiêu đề khu («0/2 phòng») — khách sạn / karaoke không gọi là «bàn».
                child: Text(_resText('Mở bàn', of: r))),
          ],
        ),
      ),
    );
    if (ok != true) return null;
    final n = int.tryParse(ctrl.text.trim()) ?? guests;
    return n.clamp(1, maxGuests);
  }

  Future<void> _startResourceSession(
    PosServiceResourceDto r, {
    int guestCount = 1,
    int? openGen,
  }) async {
    final device = await PosDeviceIdentity.get();
    final res = await _api.openPosResourceSession({
      'resourceId': r.id,
      'deviceId': device.id,
      'deviceName': device.name,
      'guestCount': guestCount,
    });
    if (!mounted) return;
    if (openGen != null && openGen != _openGen) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không mở được',
        message: _resText(res['message']?.toString() ?? 'Lỗi', of: r),
      );
      return;
    }
    final data = res['data'] as Map? ?? {};
    _emitSelect(_tableSelectPayload(
      r,
      extra: {
        'saleOrderId': data['saleOrderId']?.toString(),
        'sessionId': data['sessionId']?.toString(),
        'orderNo': data['orderNo']?.toString(),
        'startedAt': data['startedAt']?.toString(),
        'guestCount': (data['guestCount'] as num?)?.toInt() ?? guestCount,
        'accumulatedPauseMinutes': 0,
        'isPaused': false,
        'pausedAt': null,
      },
    ));
  }

  static String _depositStatusVi(String s) => switch (s.toLowerCase()) {
        'held' => 'đang giữ',
        'applied' => 'đã trừ vào hóa đơn',
        'refunded' => 'đã hoàn',
        'forfeited' => 'mất cọc',
        'none' => 'chưa thu',
        _ => s,
      };

  /// Trả về true khi thu ngân chọn «Khách vãng lai» (mở bàn bình thường, giữ lịch đặt).
  Future<bool> _showReservedActions(PosServiceResourceDto r, {bool allowWalkIn = false}) async {
    final arrival = _reservationArrivalLocal(r);
    final canWalkIn = allowWalkIn &&
        arrival != null &&
        arrival.isAfter(DateTime.now().add(const Duration(minutes: 60)));
    final depositHeld = (r.reservationDepositStatus ?? '').toLowerCase() == 'held' &&
        r.reservationDepositPaid > 0;
    final tableLabel =
        formatPosTableLabel(areaName: r.areaName, tableName: r.name);
    final summary = [
      r.reservationCustomerName ?? 'Khách đặt',
      if ((r.reservationPhone ?? '').isNotEmpty) r.reservationPhone!,
      if (r.reservationGuestCount > 0) '${r.reservationGuestCount} khách',
      if (_reservationTimeLabel(r).isNotEmpty)
        'Giờ ${_reservationTimeLabel(r)}'
      else if (r.reservationReservedUntil != null)
        'Đến ${DateFormat('dd/MM HH:mm').format(r.reservationReservedUntil!.toLocal())}',
      if (r.reservationPreOrderCount > 0)
        '${r.reservationPreOrderCount} món đặt trước',
      if (r.reservationDepositPaid > 0)
        'Cọc ${_moneyFmt.format(r.reservationDepositPaid)} đ'
            '${r.reservationDepositStatus != null ? ' (${_depositStatusVi(r.reservationDepositStatus!)})' : ''}',
    ].join(' · ');
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(tableLabel)),
        content: Text(tr(summary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'cancel'),
            child: Text(tr('Hủy đặt'),
                style: const TextStyle(color: Colors.red)),
          ),
          if (!depositHeld &&
              Provider.of<PermissionProvider>(context, listen: false)
                  .canPosDeposit())
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'deposit'),
              child: Text(tr('Thu cọc')),
            ),
          if (canWalkIn)
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, 'walkin'),
              child: Text(tr('Khách vãng lai')),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'seat'),
            child: Text(tr('Nhận ${_nounOf(r)}')),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return false;
    if (action == 'walkin') return true;
    if (action == 'deposit') {
      await _collectDepositForResource(r);
      return false;
    }
    if (action == 'cancel') {
      final rid = r.reservationId;
      if (rid == null || rid.isEmpty) return false;
      var refund = false;
      var forfeit = true;
      if (depositHeld) {
        final choice = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Hủy đặt — xử lý cọc')),
            content: Text(tr(
                'Đã thu cọc ${_moneyFmt.format(r.reservationDepositPaid)} đ. '
                'Hoàn lại cho khách hay giữ (mất cọc)?')),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Không hủy'))),
              TextButton(
                  onPressed: () => Navigator.pop(ctx, 'refund'),
                  child: Text(tr('Hoàn cọc'))),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, 'forfeit'),
                  child: Text(tr('Mất cọc'))),
            ],
          ),
        );
        if (choice == null) return false;
        refund = choice == 'refund';
        forfeit = choice == 'forfeit';
      } else {
        // Không cọc vẫn hỏi lại — hủy lịch không khôi phục được.
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(posResourceText('Hủy đặt bàn?', posBookingNoun(_sellProfile, noun: _nounOf(r)))),
            content: Text(tr('${r.reservationCustomerName ?? 'Khách đặt'} · $tableLabel — lịch đặt sẽ bị hủy.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không hủy'))),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Hủy đặt')),
              ),
            ],
          ),
        );
        if (ok != true || !mounted) return false;
      }
      final res = await _api.cancelPosResourceReservation(
        rid,
        forfeitDeposit: forfeit,
        refundDeposit: refund,
      );
      if (!mounted) return false;
      if (res['isSuccess'] == true) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã hủy đặt',
          message: r.name,
        );
        await _reload();
      } else {
        NotificationOverlayManager().showError(
          title: 'Lỗi',
          message: _resText(res['message']?.toString() ?? 'Không hủy được', of: r),
        );
      }
      return false;
    }
    if (action == 'seat') {
      final rid = r.reservationId;
      if (rid == null || rid.isEmpty) return false;
      final res = await _api.seatPosResourceReservation(rid);
      if (!mounted) return false;
      if (res['isSuccess'] != true) {
        NotificationOverlayManager().showError(
          title: tr('Không nhận được ${_nounOf(r)}'),
          message: _resText(res['message']?.toString() ?? 'Lỗi', of: r),
        );
        return false;
      }
      final data = res['data'] as Map? ?? {};
      _emitSelect(_tableSelectPayload(
        r,
        extra: {
          'saleOrderId': data['saleOrderId']?.toString(),
          'sessionId': data['sessionId']?.toString(),
          'orderNo': data['orderNo']?.toString(),
          'startedAt': data['startedAt']?.toString(),
          'guestCount': data['guestCount'],
          'paidAmount': data['paidAmount'],
          'depositApplied': data['depositApplied'],
          'customerId': data['customerId']?.toString(),
          'accumulatedPauseMinutes': 0,
          'isPaused': false,
          'pausedAt': null,
          'defaultHourlyRate':
              data['defaultHourlyRate'] ?? r.defaultHourlyRate,
        },
      ));
    }
    return false;
  }

  Future<void> _collectDepositForResource(PosServiceResourceDto r) async {
    final rid = r.reservationId;
    if (rid == null || rid.isEmpty) return;
    final initial = r.reservationDepositAmount > r.reservationDepositPaid
        ? '${(r.reservationDepositAmount - r.reservationDepositPaid).round()}'
        : '';
    final picked = await showPosCollectDepositDialog(
      context: context,
      title: 'Thu cọc — ${r.name}',
      initialAmount: initial,
    );
    if (picked == null || !mounted) return;
    final amount = picked.amount;
    final res = await _api.collectPosResourceReservationDeposit(rid, {
      'amount': amount,
      'expectedPaid': r.reservationDepositPaid,
      ...picked.pay.toCollectBody(),
    });
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã thu cọc',
        message: tr('${_moneyFmt.format(amount)} đ · ${picked.pay.methodLabel} · ${r.name}'),
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: posResourceText(res['message']?.toString() ?? 'Không thu được cọc',
            posBookingNoun(_sellProfile, noun: _nounOf(r)), keep: const ['Đặt bàn · Duyệt']),
      );
    }
  }

  Future<void> _openAppointmentCalendar({String? resourceId}) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PosAppointmentDayScreen(
          initialResourceId: resourceId,
          sellProfile: _sellProfile,
          onSeated: (payload) {
            final rid = payload['resourceId']?.toString();
            final match = _resources.where((x) => x.id == rid).toList();
            if (match.isEmpty) {
              _emitSelect(payload);
              return;
            }
            _emitSelect(_tableSelectPayload(match.first, extra: payload));
          },
        ),
      ),
    );
    if (mounted) await _reload();
  }

  Future<void> _showTodayReservations() async {
    final now = DateTime.now();
    final day = DateTime.utc(now.year, now.month, now.day);
    final res = await _api.getPosResourceReservations(day: day);
    if (!mounted) return;
    final raw = res['data'];
    final list = <PosResourceReservationDto>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) {
          list.add(PosResourceReservationDto.fromJson(
              Map<String, dynamic>.from(e)));
        }
      }
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        minChildSize: 0.35,
        maxChildSize: 0.9,
        builder: (ctx, scroll) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      tr('Đặt trước hôm nay (${list.length})'),
                      style: const TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(tr('Chưa có đặt trước trong ngày'),
                          style: TextStyle(color: PosTheme.textSecondary)))
                  : ListView.separated(
                      controller: scroll,
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final b = list[i];
                        final start = b.reservedAt?.toLocal();
                        final until = b.reservedUntil?.toLocal();
                        final table = b.areaName == null || b.areaName!.isEmpty
                            ? b.resourceName
                            : '${b.areaName} · ${b.resourceName}';
                        final timeLabel = start == null
                            ? (until == null
                                ? null
                                : DateFormat('HH:mm').format(until))
                            : until == null
                                ? DateFormat('HH:mm').format(start)
                                : '${DateFormat('HH:mm').format(start)}–${DateFormat('HH:mm').format(until)}';
                        return ListTile(
                          title: Text('${b.customerName} — $table'),
                          subtitle: Text(tr([
                            if (timeLabel != null) timeLabel,
                            if ((b.serviceProductName ?? '').isNotEmpty)
                              b.serviceProductName!,
                            if ((b.assignedEmployeeName ?? '').isNotEmpty)
                              b.assignedEmployeeName!,
                            if ((b.phone ?? '').isNotEmpty) b.phone!,
                            if (!b.isTimedSlot) '${b.guestCount} khách',
                            if (b.preOrderCount > 0)
                              '${b.preOrderCount} món',
                            if (b.depositPaid > 0)
                              'Cọc ${_moneyFmt.format(b.depositPaid)} đ',
                          ].join(' · '))),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () {
                            Navigator.pop(ctx);
                            final table = _resources
                                .where((x) => x.id == b.resourceId)
                                .firstOrNull;
                            if (table != null && table.showReservedOnFloor) {
                              unawaited(_showReservedActions(table));
                            } else {
                              unawaited(_openAppointmentCalendar(
                                  resourceId: b.resourceId));
                            }
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showReserveDialog(PosServiceResourceDto r) async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final guestCtrl = TextEditingController(text: '2');
    final noteCtrl = TextEditingController();
    final depositCtrl = TextEditingController();
    final depositPaidCtrl = TextEditingController();
    var depositPay = const PosDepositPayChoice();
    String? customerId;
    final preItems = <Map<String, dynamic>>[];
    var guests = 2;
    final now = DateTime.now();
    var arriveDate = DateTime(now.year, now.month, now.day);
    var arriveTime = () {
      var h = now.hour;
      var m = now.minute;
      if (m == 0) {
        m = 30;
      } else if (m <= 30) {
        m = 30;
      } else {
        m = 0;
        h = (h + 1) % 24;
      }
      return TimeOfDay(hour: h, minute: m);
    }();
    final tableLabel = r.areaName.trim().isEmpty
        ? r.name
        : '${r.areaName} · ${r.name}';
    final bookLabel = _sellProfile.bookActionLabel;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text('${tr(bookLabel)} — $tableLabel'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () async {
                        final c = await _pickCustomerForReserve();
                        if (c == null) return;
                        setLocal(() {
                          customerId = c.id;
                          nameCtrl.text = c.name;
                          if ((c.phone ?? '').isNotEmpty) {
                            phoneCtrl.text = c.phone!;
                          }
                        });
                      },
                      icon: const Icon(Icons.person_search_outlined, size: 18),
                      label: Text(tr(customerId == null
                          ? 'Chọn khách CRM'
                          : 'Đổi khách CRM')),
                    ),
                  ),
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: tr('Tên khách *'),
                      border: OutlineInputBorder(),
                    ),
                    textCapitalization: TextCapitalization.words,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: phoneCtrl,
                    decoration: InputDecoration(
                      labelText: tr('SĐT'),
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.phone,
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(tr('Số khách'),
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final n in const [2, 4, 6, 8])
                        ChoiceChip(
                          label: Text('$n'),
                          selected: guests == n,
                          onSelected: (_) => setLocal(() {
                            guests = n;
                            guestCtrl.text = '$n';
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(tr('Ngày đến'),
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: [
                      ChoiceChip(
                        label: Text(tr('Hôm nay')),
                        selected: arriveDate ==
                            DateTime(now.year, now.month, now.day),
                        onSelected: (_) => setLocal(() => arriveDate =
                            DateTime(now.year, now.month, now.day)),
                      ),
                      ChoiceChip(
                        label: Text(tr('Ngày mai')),
                        selected: arriveDate ==
                            DateTime(now.year, now.month, now.day)
                                .add(const Duration(days: 1)),
                        onSelected: (_) => setLocal(() => arriveDate =
                            DateTime(now.year, now.month, now.day)
                                .add(const Duration(days: 1))),
                      ),
                      ActionChip(
                        label: Text(
                          tr(DateFormat('dd/MM').format(arriveDate)),
                        ),
                        onPressed: () async {
                          final d = await showDatePicker(
                            context: ctx,
                            initialDate: arriveDate,
                            firstDate: DateTime(now.year, now.month, now.day),
                            lastDate: now.add(const Duration(days: 365)),
                            locale: appUiLocale(),
                          );
                          if (d != null) {
                            setLocal(() => arriveDate =
                                DateTime(d.year, d.month, d.day));
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(tr('Giờ đến'),
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final t in [
                        arriveTime,
                        const TimeOfDay(hour: 18, minute: 0),
                        const TimeOfDay(hour: 18, minute: 30),
                        const TimeOfDay(hour: 19, minute: 0),
                        const TimeOfDay(hour: 19, minute: 30),
                        const TimeOfDay(hour: 20, minute: 0),
                      ].fold<List<TimeOfDay>>([], (acc, t) {
                        if (acc.any(
                            (x) => x.hour == t.hour && x.minute == t.minute)) {
                          return acc;
                        }
                        acc.add(t);
                        return acc;
                      }))
                        ChoiceChip(
                          label: Text(
                            '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}',
                          ),
                          selected: arriveTime.hour == t.hour &&
                              arriveTime.minute == t.minute,
                          onSelected: (_) =>
                              setLocal(() => arriveTime = t),
                        ),
                      ActionChip(
                        avatar: const Icon(Icons.schedule, size: 16),
                        label: Text(tr('Khác')),
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: ctx,
                            initialTime: arriveTime,
                            builder: (c, child) => MediaQuery(
                              data: MediaQuery.of(c).copyWith(
                                alwaysUse24HourFormat: true,
                              ),
                              child: child ?? const SizedBox.shrink(),
                            ),
                          );
                          if (t != null) setLocal(() => arriveTime = t);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: depositCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('Cọc yêu cầu'),
                            border: OutlineInputBorder(),
                            isDense: true,
                            suffixText: tr('đ'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: depositPaidCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('Đã thu ngay'),
                            border: OutlineInputBorder(),
                            isDense: true,
                            suffixText: tr('đ'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  PosDepositPaymentPicker(
                    compact: true,
                    value: depositPay,
                    onChanged: (v) => setLocal(() => depositPay = v),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteCtrl,
                    decoration: InputDecoration(
                      labelText: tr('Ghi chú'),
                      border: OutlineInputBorder(),
                    ),
                    maxLines: 2,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(tr('Món đặt trước'),
                            style: TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final item = await _pickPreOrderProduct();
                          if (item == null) return;
                          setLocal(() => preItems.add(item));
                        },
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(tr('Chọn từ menu')),
                      ),
                    ],
                  ),
                  if (preItems.isEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(_resText('Chưa chọn món (có thể thêm sau khi nhận bàn)', of: r),
                        style: TextStyle(
                            fontSize: 12, color: PosTheme.textSecondary),
                      ),
                    )
                  else
                    ...preItems.asMap().entries.map((e) {
                      final i = e.key;
                      final it = e.value;
                      final qty = (it['qty'] as num?)?.toDouble() ?? 1;
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(trLabel('${it['name']}')),
                        subtitle: Text(tr('SL: ${qty % 1 == 0 ? qty.toInt() : qty}')),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.remove_circle_outline,
                                  size: 20),
                              onPressed: () => setLocal(() {
                                final q =
                                    ((it['qty'] as num?)?.toDouble() ?? 1) - 1;
                                if (q <= 0) {
                                  preItems.removeAt(i);
                                } else {
                                  it['qty'] = q;
                                }
                              }),
                            ),
                            IconButton(
                              icon: const Icon(Icons.add_circle_outline,
                                  size: 20),
                              onPressed: () => setLocal(() {
                                final q =
                                    ((it['qty'] as num?)?.toDouble() ?? 1) + 1;
                                it['qty'] = q;
                              }),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              onPressed: () =>
                                  setLocal(() => preItems.removeAt(i)),
                            ),
                          ],
                        ),
                      );
                    }),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Hủy'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Lưu $bookLabel'))),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final name = nameCtrl.text.trim();
    if (name.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Thiếu tên khách',
        message: posResourceText('Nhập tên khách đặt bàn', posBookingNoun(_sellProfile, noun: _nounOf(r))),
      );
      return;
    }
    guests = int.tryParse(guestCtrl.text.trim()) ?? guests;
    if (guests < 1) guests = 1;
    final arriveLocal = DateTime(
      arriveDate.year,
      arriveDate.month,
      arriveDate.day,
      arriveTime.hour,
      arriveTime.minute,
    );
    final depositAmount =
        double.tryParse(depositCtrl.text.trim().replaceAll(',', '')) ?? 0;
    final depositPaid =
        double.tryParse(depositPaidCtrl.text.trim().replaceAll(',', '')) ?? 0;
    final res = await _api.createPosResourceReservation({
      'resourceId': r.id,
      'customerName': name,
      'phone': phoneCtrl.text.trim().isEmpty ? null : phoneCtrl.text.trim(),
      if (customerId != null) 'customerId': customerId,
      'guestCount': guests < 1 ? 1 : guests,
      'reservedUntil': arriveLocal.toUtc().toIso8601String(),
      'note': noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
      if (preItems.isNotEmpty) 'preOrderItems': preItems,
      if (depositAmount > 0) 'depositAmount': depositAmount,
      if (depositPaid > 0) 'depositPaid': depositPaid,
      if (depositPaid > 0) ...depositPay.toCreateBody(),
    });
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: tr('Đã $bookLabel'),
        message:
            '$tableLabel · $name · ${DateFormat('dd/MM HH:mm').format(arriveLocal)}',
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không đặt được',
        message: _resText(res['message']?.toString() ?? 'Lỗi', of: r),
      );
    }
  }

  Future<PosCustomer?> _pickCustomerForReserve() async {
    final searchCtrl = TextEditingController();
    var hits = <PosCustomer>[];
    var loading = false;

    return showDialog<PosCustomer>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          Future<void> search() async {
            setLocal(() => loading = true);
            final res = await _api.getPosCustomers(
              search: searchCtrl.text.trim(),
              pageSize: 20,
            );
            final raw = res['data'];
            final items = raw is Map
                ? (raw['items'] ?? raw['Items'])
                : raw is List
                    ? raw
                    : null;
            final next = <PosCustomer>[];
            if (items is List) {
              for (final e in items) {
                if (e is Map) {
                  next.add(PosCustomer.fromJson(Map<String, dynamic>.from(e)));
                }
              }
            }
            if (ctx.mounted) {
              setLocal(() {
                hits = next;
                loading = false;
              });
            }
          }

          return AlertDialog(
            title: Text(tr('Chọn khách hàng')),
            content: SizedBox(
              width: 360,
              height: 360,
              child: Column(
                children: [
                  TextField(
                    controller: searchCtrl,
                    decoration: InputDecoration(
                      labelText: tr('Tìm tên / SĐT'),
                      border: OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.search),
                        onPressed: () => unawaited(search()),
                      ),
                    ),
                    onSubmitted: (_) => unawaited(search()),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: loading
                        ? const Center(child: CircularProgressIndicator())
                        : hits.isEmpty
                            ? Center(
                                child: Text(tr('Nhập từ khóa rồi tìm'),
                                    style: TextStyle(
                                        color: PosTheme.textSecondary)))
                            : ListView.builder(
                                itemCount: hits.length,
                                itemBuilder: (_, i) {
                                  final c = hits[i];
                                  return ListTile(
                                    dense: true,
                                    title: Text(c.name),
                                    subtitle: Text(tr(
                                        [c.phone, c.customerCode]
                                            .where((e) =>
                                                (e ?? '').trim().isNotEmpty)
                                            .join(' · '))),
                                    onTap: () => Navigator.pop(ctx, c),
                                  );
                                },
                              ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Đóng'))),
            ],
          );
        },
      ),
    );
  }

  /// Chọn món từ menu (danh mục + tìm kiếm) — gắn productId để nhận bàn đưa vào đơn.
  Future<Map<String, dynamic>?> _pickPreOrderProduct() async {
    final searchCtrl = TextEditingController();
    List<Map<String, dynamic>> categories = [];
    List<Map<String, dynamic>> hits = [];
    String? categoryId;
    var loading = true;
    String? err;
    var bootstrapped = false;

    Future<void> loadProducts(
      void Function(void Function()) setLocal, {
      String? search,
      String? catId,
    }) async {
      setLocal(() {
        loading = true;
        err = null;
      });
      final res = await _api.getPosProducts(
        search: (search ?? '').trim().isEmpty ? null : search!.trim(),
        categoryId: catId,
        isDirectSale: true,
        pageSize: 80,
        sortBy: PosProductSortBy.name,
        sortDesc: false,
      );
      if (!mounted) return;
      if (res['isSuccess'] != true) {
        setLocal(() {
          loading = false;
          err = res['message']?.toString() ?? 'Không tải được menu';
          hits = [];
        });
        return;
      }
      final data = res['data'];
      final raw = data is Map
          ? ((data['items'] as List?) ??
              (data['Items'] as List?) ??
              const [])
          : ((data as List?) ?? const []);
      final seen = <String>{};
      final list = <Map<String, dynamic>>[];
      for (final e in raw.whereType<Map>()) {
        final m = Map<String, dynamic>.from(e);
        final id = (m['id'] ?? m['Id'] ?? '').toString().trim().toLowerCase();
        if (id.isEmpty || !seen.add(id)) continue;
        list.add(m);
      }
      setLocal(() {
        loading = false;
        hits = list;
      });
    }

    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final h = MediaQuery.sizeOf(ctx).height * 0.78;
        return SafeArea(
          child: SizedBox(
            height: h,
            child: StatefulBuilder(
              builder: (ctx, setLocal) {
                if (!bootstrapped) {
                  bootstrapped = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) async {
                    final catRes = await _api.getPosProductCategories();
                    if (!ctx.mounted) return;
                    final raw = (catRes['data'] as List?) ?? const [];
                    final cats = raw
                        .whereType<Map>()
                        .map((e) => Map<String, dynamic>.from(e))
                        .toList();
                    setLocal(() => categories = cats);
                    await loadProducts(setLocal);
                  });
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
                      child: Text(tr('Chọn món từ menu'),
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: TextField(
                        controller: searchCtrl,
                        decoration: InputDecoration(
                          hintText: tr('Tìm món…'),
                          prefixIcon: Icon(Icons.search),
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onChanged: (q) {
                          Future<void>.delayed(
                            const Duration(milliseconds: 280),
                            () {
                              if (searchCtrl.text != q) return;
                              loadProducts(setLocal,
                                  search: q, catId: categoryId);
                            },
                          );
                        },
                      ),
                    ),
                    if (categories.isNotEmpty)
                      SizedBox(
                        height: 44,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FilterChip(
                                label: Text(tr('Tất cả')),
                                selected: categoryId == null,
                                onSelected: (_) {
                                  setLocal(() => categoryId = null);
                                  loadProducts(setLocal,
                                      search: searchCtrl.text, catId: null);
                                },
                              ),
                            ),
                            ...categories.map((c) {
                              final id =
                                  (c['id'] ?? c['Id'] ?? '').toString();
                              final name =
                                  (c['name'] ?? c['Name'] ?? '').toString();
                              if (id.isEmpty) return const SizedBox.shrink();
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: FilterChip(
                                  label: Text(name),
                                  selected: categoryId == id,
                                  onSelected: (_) {
                                    setLocal(() => categoryId = id);
                                    loadProducts(setLocal,
                                        search: searchCtrl.text, catId: id);
                                  },
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                    const Divider(height: 12),
                    Expanded(
                      child: loading
                          ? const Center(child: CircularProgressIndicator())
                          : err != null
                              ? Center(child: Text(tr(err!)))
                              : hits.isEmpty
                                  ? Center(
                                      child: Text(tr('Không có món trong menu')))
                                  : ListView.builder(
                                      itemCount: hits.length,
                                      itemBuilder: (_, i) {
                                        final p = hits[i];
                                        final id = (p['id'] ?? p['Id'] ?? '')
                                            .toString();
                                        final name =
                                            (p['name'] ?? p['Name'] ?? '')
                                                .toString();
                                        final price = (p['basePrice'] ??
                                                    p['BasePrice'] as num?)
                                                ?.toDouble() ??
                                            0;
                                        final unit = (p['baseUnitName'] ??
                                                p['BaseUnitName'] ??
                                                '')
                                            .toString();
                                        return ListTile(
                                          title: Text(name),
                                          subtitle: Text(
                                              tr('${_moneyFmt.format(price)} đ'
                                              '${unit.isEmpty ? '' : ' / $unit'}')),
                                          onTap: () {
                                            if (id.isEmpty) return;
                                            Navigator.pop(ctx, {
                                              'productId': id,
                                              'name': name,
                                              'qty': 1,
                                              'unitPrice': price,
                                              'unitName': unit,
                                            });
                                          },
                                        );
                                      },
                                    ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: Text(tr('Đóng')),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<void> _showOccupiedActions(PosServiceResourceDto r) async {
    final noun = _nounOf(r);
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final maxH = MediaQuery.sizeOf(ctx).height * 0.85;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxH),
            child: Theme(
              data: Theme.of(ctx).copyWith(
                listTileTheme: const ListTileThemeData(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(height: 8),
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.black26,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    ListTile(
                      title: Text(
                        tr(formatPosTableLabel(
                            areaName: r.areaName, tableName: r.name)),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(tr([
                        if (r.guestCount > 0) '${r.guestCount} khách',
                        if (r.elapsedLabel.isNotEmpty) trDuration(r.elapsedLabel),
                        if (r.subtotal > 0)
                          '${_moneyFmt.format(r.subtotal)} đ',
                        if (r.lineCount > 0) '${r.lineCount} món',
                        if (r.draftBillCount > 1)
                          '${r.draftBillCount} hóa đơn',
                      ].join(' · '))),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.restaurant_menu),
                      title: Text(tr('Vào chọn món / dịch vụ')),
                      onTap: () => Navigator.pop(ctx, 'open'),
                    ),
                    ListTile(
                      leading: const Icon(Icons.receipt_long_outlined),
                      title: Text(tr('Tách hóa đơn')),
                      subtitle: Text(
                          _resText('Khách trả một phần — bàn giữ món còn lại', of: r)),
                      onTap: () => Navigator.pop(ctx, 'splitBill'),
                    ),
                    // Đánh dấu tạm tính cần quyền «In tạm tính»; bỏ đánh dấu thì ai cũng làm được.
                    if (widget.allowProvisionalBill &&
                        (r.isBillRequested ||
                            Provider.of<PermissionProvider>(context, listen: false)
                                .canPosPrintBill()))
                      ListTile(
                        leading: Icon(
                          r.isBillRequested
                              ? Icons.request_quote
                              : Icons.request_quote_outlined,
                        ),
                        title: Text(r.isBillRequested ? tr('Huỷ tạm tính') : trAs('Tạm tính', 'Phiếu tạm tính')),
                        onTap: () => Navigator.pop(ctx, 'bill'),
                      ),
                    ListTile(
                      leading: const Icon(Icons.swap_horiz),
                      title: Text(tr(_transferLabel(noun))),
                      onTap: () => Navigator.pop(ctx, 'transfer'),
                    ),
                    ListTile(
                      leading: const Icon(Icons.call_split),
                      title: Text(tr(_splitLabel(noun))),
                      subtitle:
                          Text(_resText('Chọn món chuyển sang bàn trống', of: r)),
                      onTap: () => Navigator.pop(ctx, 'split'),
                    ),
                    ListTile(
                      leading: const Icon(Icons.merge_type),
                      title: Text(_resText('Gộp bàn vào đây', of: r)),
                      onTap: () => Navigator.pop(ctx, 'merge'),
                    ),
                    if (_kitchenOn)
                      ListTile(
                        leading: const Icon(Icons.soup_kitchen_outlined),
                        title: Text(
                          // Cùng chữ với nút ở màn bán: nhà hàng «Báo bếp», ngành khác «Báo chế biến».
                          tr(r.pendingKitchenCount > 0
                              ? (_sellProfile.usesKitchenNotify
                                  ? 'Báo bếp (${r.pendingKitchenCount} món)'
                                  : 'Báo chế biến (${r.pendingKitchenCount} món)')
                              : _kitchenWord),
                        ),
                        onTap: () => Navigator.pop(ctx, 'kitchen'),
                      ),
                    ListTile(
                      leading: const Icon(Icons.people_outline),
                      title: Text(tr('Số khách')),
                      onTap: () => Navigator.pop(ctx, 'guests'),
                    ),
                    // Khách sạn, hoặc cửa hàng đã có khách lưu trú / phòng theo ngày (đổi ngành vẫn khai báo tạm trú).
                    if ((_isHotel ||
                            PosSellSettingsHelper.usageHas('stayGuests') ||
                            PosSellSettingsHelper.usageHas('dayProducts')) &&
                        (r.openSessionId ?? '').isNotEmpty)
                      ListTile(
                        leading: const Icon(Icons.badge_outlined),
                        title: Text(tr('Khách lưu trú (tạm trú)')),
                        onTap: () => Navigator.pop(ctx, 'stay_guests'),
                      ),
                    if (_isHourly && (r.openSessionId ?? '').isNotEmpty) ...[
                      if (r.isBillingLocked)
                        ListTile(
                          leading: const Icon(Icons.lock_open, color: SboxColors.violet),
                          title: Text(tr('Mở chốt giờ')),
                          subtitle: Text(tr('Đồng hồ chạy tiếp, không tính khoảng đã chốt')),
                          onTap: () => Navigator.pop(ctx, 'unlock_billing'),
                        )
                      else
                        ListTile(
                          leading: const Icon(Icons.lock_clock, color: SboxColors.violet),
                          title: Text(tr('Chốt tiền giờ')),
                          subtitle: Text(tr('Dừng đồng hồ tại giờ này để tính tiền — tiền giờ không tăng thêm')),
                          onTap: () => Navigator.pop(ctx, 'lock_billing'),
                        ),
                    ],
                    if (_isHourly && !r.isBillingLocked) ...[
                      if (r.isPaused)
                        ListTile(
                          leading: const Icon(Icons.play_arrow),
                          title: Text(tr('Tiếp tục tính giờ')),
                          onTap: () => Navigator.pop(ctx, 'resume'),
                        )
                      else
                        ListTile(
                          leading: const Icon(Icons.pause),
                          title: Text(tr('Tạm dừng tính giờ')),
                          onTap: () => Navigator.pop(ctx, 'pause'),
                        ),
                    ],
                    ListTile(
                      leading: Icon(Icons.event_seat_outlined,
                          color: Colors.red.shade700),
                      title: Text(_resText('Trả về bàn trống', of: r)),
                      subtitle: Text(_isWaitingTable(r)
                          ? _resText('Đóng phiên — bàn chưa gọi món', of: r)
                          : r.lineCount > 0
                              ? tr('Xóa ${r.lineCount} món trên đơn tạm và đóng phiên')
                              : _resText('Đóng phiên — trả bàn về trống', of: r)),
                      onTap: () => Navigator.pop(ctx, 'free'),
                    ),
                    if (widget.manageMode)
                      ListTile(
                        leading: const Icon(Icons.stop_circle_outlined,
                            color: Colors.red),
                        title: Text(tr('Đóng phiên (giữ đơn)')),
                        onTap: () => Navigator.pop(ctx, 'close'),
                      ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;

    // Đơn đã thu tiền mà máy chủ chưa nhận: tách món ra là khách trả hai lần, gộp bàn khác vào là mất tiền bàn đó.
    final paid = PosOfflineService.instance.paidOffline(r.openOrderId);
    if (paid != null && const {'split', 'splitBill', 'merge'}.contains(action)) {
      await showPosPaidOffline(context, paid);
      return;
    }

    // Từng nhánh return — tránh chạy nhầm nhiều thao tác.
    if (action == 'open') {
      await _openResource(r, skipHoldingPrompt: true);
      return;
    }
    if (action == 'free') {
      if (!_canFreeWithoutOwnerPassword(r)) {
        if (!await confirmPosOwnerPassword(context, noun: noun)) return;
        if (!mounted) return;
      }
      await _returnTableToEmpty(r);
      return;
    }
    if (action == 'kitchen') {
      await _kitchenSend(r);
      return;
    }
    if (action == 'transfer') {
      await _transfer(r);
      return;
    }
    if (action == 'split') {
      await _split(r);
      return;
    }
    if (action == 'splitBill') {
      await _splitBill(r);
      return;
    }
    if (action == 'merge') {
      await _merge(r);
      return;
    }
    if (action == 'pause') {
      await _pause(r);
      return;
    }
    if (action == 'resume') {
      await _resume(r);
      return;
    }
    if (action == 'lock_billing' || action == 'unlock_billing') {
      await _setBillingLock(r, action == 'lock_billing');
      return;
    }
    if (action == 'guests') {
      await _setGuests(r);
      return;
    }
    if (action == 'stay_guests') {
      await showPosStayGuestsSheet(
        context,
        sessionId: r.openSessionId!,
        roomLabel: r.name.isNotEmpty ? r.name : r.code,
      );
      return;
    }
    if (action == 'bill') {
      await _toggleBill(r);
      return;
    }
    if (action == 'close') {
      await _closeSession(r);
    }
  }

  Future<void> _kitchenSend(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null) return;
    // Optimistic: xóa badge chờ bếp ngay trên ô bàn.
    if (r.pendingKitchenCount > 0) {
      setState(() {
        _resources = _resources.map((x) {
          if (x.id != r.id) return x;
          return PosServiceResourceDto(
            id: x.id,
            areaId: x.areaId,
            areaName: x.areaName,
            code: x.code,
            name: x.name,
            resourceKind: x.resourceKind,
            capacity: x.capacity,
            sortOrder: x.sortOrder,
            defaultHourlyRate: x.defaultHourlyRate,
          defaultServiceProductId: x.defaultServiceProductId,
            isActive: x.isActive,
            occupancyStatus: x.occupancyStatus,
            openSessionId: x.openSessionId,
            openOrderId: x.openOrderId,
            sessionStartedAt: x.sessionStartedAt,
            elapsedMinutes: x.elapsedMinutes,
            subtotal: x.subtotal,
            lineCount: x.lineCount,
            pendingKitchenCount: 0,
            guestCount: x.guestCount,
            billRequested: x.billRequested,
            needsCleaning: x.needsCleaning,
            orderNo: x.orderNo,
            layoutX: x.layoutX,
            layoutY: x.layoutY,
            layoutW: x.layoutW,
            layoutH: x.layoutH,
            reservationId: x.reservationId,
            reservationCustomerName: x.reservationCustomerName,
            reservationPhone: x.reservationPhone,
            reservationGuestCount: x.reservationGuestCount,
            reservationPreOrderCount: x.reservationPreOrderCount,
            reservationReservedUntil: x.reservationReservedUntil,
            reservationDepositPaid: x.reservationDepositPaid,
            reservationDepositAmount: x.reservationDepositAmount,
            reservationDepositStatus: x.reservationDepositStatus,
            reservationReservedAt: x.reservationReservedAt,
            lockedByDeviceId: x.lockedByDeviceId,
            lockedByDeviceName: x.lockedByDeviceName,
            lockedByDisplayName: x.lockedByDisplayName,
            lockExpiresAt: x.lockExpiresAt,
            tableSessionOpen: x.tableSessionOpen,
            hasParkedBill: x.hasParkedBill,
            accumulatedPauseMinutes: x.accumulatedPauseMinutes,
            pausedAt: x.pausedAt,
            draftBillCount: x.draftBillCount,
            draftBills: x.draftBills,
            timerEndsAt: x.timerEndsAt,
            timerName: x.timerName,
            timerAlertBeforeMinutes: x.timerAlertBeforeMinutes,
            billingLockedAt: x.billingLockedAt,
          );
        }).toList();
      });
    }
    final device = await PosDeviceIdentity.get();
    // Lần trước lỗi (mất mạng) → dùng lại mã: server trả lại đúng món đã báo để in.
    final kitchenKey = _kitchenSendKeys[sid] ??= PosRequestId.newId();
    final res = await _api.kitchenSendPosResourceSession(
      sid,
      deviceId: device.id,
      deviceName: device.name,
      requestId: kitchenKey,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) _kitchenSendKeys.remove(sid);
    if (res['isSuccess'] == true) {
      final data = res['data'] is Map ? res['data'] as Map : const {};
      final n = (data['sentLines'] as num?)?.toInt() ?? 0;
      if (n <= 0 || data['alreadyAllSent'] == true) {
        NotificationOverlayManager().showWarning(
          title: 'Không có món mới',
          message: _resText(data['message']?.toString() ?? 'Các món đã báo bếp rồi — tránh in trùng', of: r),
        );
      } else {
        // Silent — báo chế biến OK không toast che sơ đồ.
        debugPrint('Floor kitchen send OK: $n · ${r.name}');
        unawaited(_printFloorKitchenSlip(r, data));
      }
      await _reload(silent: true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: _resText(res['message']?.toString() ?? 'Không gửi được', of: r),
      );
      await _reload(silent: true);
    }
  }

  /// Báo bếp từ sơ đồ bàn cũng phải ra phiếu. Trước đây màn này chỉ gọi API
  /// đánh dấu đã gửi: bếp không nhận được gì, mà vì đã đánh dấu nên mở bàn ra
  /// bấm Báo bếp lại cũng báo «không có món mới» — món chìm luôn.
  /// Màn sơ đồ không giữ giỏ hàng nên dựng phiếu từ `sentItems` server trả về.
  Future<void> _printFloorKitchenSlip(
    PosServiceResourceDto r,
    Map data,
  ) async {
    final tableName = formatPosTableLabel(areaName: r.areaName, tableName: r.name);
    final orderNo = data['orderNo']?.toString();
    // Màn sơ đồ không giữ giỏ: ghi chú đơn, số khách, lượt gọi lấy theo máy chủ.
    final slipInfo = PosKitchenSlipInfo.fromJson({
      'round': data['kitchenRound'],
      'orderNote': data['orderNote'],
      'guests': data['guestCount'],
    });
    var sender = '';
    var queued = false;
    var printLines = <KitchenTicketLine>[];
    void fail(List<KitchenTicketLine> lines, String error,
        {String? id, String? printerId, String? printerName}) {
      queued = true;
      final cb = widget.onKitchenPrintFailed;
      if (cb != null) {
        cb(PendingKitchenPrintJob(
          id: id ?? 'kitchen_floor_${printerId ?? ''}_${DateTime.now().millisecondsSinceEpoch}',
          isCancel: false,
          tableName: tableName,
          senderName: sender,
          orderNo: orderNo,
          lines: lines,
          slipInfo: slipInfo,
          printerId: printerId,
          printerName: printerName,
          errorMessage: error,
        ));
      }
      NotificationOverlayManager().showWarning(
        title: 'Phiếu bếp chưa in',
        message: tr('$tableName: ${lines.length} món chưa ra phiếu bếp — ${cb != null ? 'mở «In treo» để in lại' : error}'),
        relatedEntityType: kPosPrintNotifyKind,
        duration: const Duration(seconds: 8),
      );
    }

    try {
      sender = (await PosDeviceIdentity.get()).name;
      final settings = await PosSellPrintSettings.load();
      if (!settings.kitchenSlipPrintMode.shouldPrintOnBaoBep) return;

      final raw = data['sentItems'];
      if (raw is! List || raw.isEmpty) return;
      final lines = <KitchenTicketLine>[];
      for (final e in raw) {
        if (e is! Map) continue;
        final qty = (e['qty'] as num?)?.toDouble() ?? 0;
        if (qty <= 0) continue;
        lines.add(KitchenTicketLine(
          productName: e['productName']?.toString() ?? '',
          qty: qty,
          unitName: e['unitName']?.toString(),
          note: e['note']?.toString(),
          productId: e['productId']?.toString(),
          sentBefore: (e['sentBefore'] as num?)?.toDouble(),
          lineKey: e['lineId']?.toString(),
          calledAt: parseApiUtcDateTime(e['calledAt']?.toString() ?? '') ??
              parseApiUtcDateTime(e['sentAt']?.toString() ?? '') ??
              DateTime.now(),
        ));
      }
      if (lines.isEmpty) return;
      printLines = lines;

      final ok = await printKitchenCompactSlip(
        tableName: tableName,
        isCancel: false,
        lines: lines,
        senderName: sender,
        orderNo: orderNo,
        slipInfo: slipInfo,
        waitForCompletion: false,
        showFeedback: false,
        onCloudHang: ({
          required String jobId,
          required String printerId,
          required String printerName,
          required List<KitchenTicketLine> lines,
          String? referenceNo,
        }) =>
            fail(
                lines,
                PosPrintOrchestrator.instance
                    .hangReason(jobId, printerName, printerId: printerId),
                id: 'kitchen_hang_$jobId', printerId: printerId, printerName: printerName),
        onPrinterFailed: ({
          required String printerId,
          required String printerName,
          required List<KitchenTicketLine> lines,
          required String errorMessage,
        }) =>
            fail(lines, errorMessage, printerId: printerId, printerName: printerName),
      );
      if (!ok && !queued) fail(lines, await kitchenPrintFailureReason());
    } catch (e) {
      debugPrint('Floor kitchen print: $e');
      if (!queued && printLines.isNotEmpty) fail(printLines, 'Lỗi in phiếu bếp: $e');
    }
  }

  Future<PosServiceResourceDto?> _pickFreeResource({
    required String title,
    String? excludeId,
    String? preferredAreaId,
  }) async {
    final free = _resources
        .where((x) => x.isFree && x.id != excludeId)
        .toList()
      ..sort((a, b) {
        final aa = a.areaName.compareTo(b.areaName);
        if (aa != 0) return aa;
        return a.sortOrder != b.sortOrder
            ? a.sortOrder.compareTo(b.sortOrder)
            : a.code.compareTo(b.code);
      });
    if (free.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: _resText('Không có bàn trống'),
        message: _resText('Tất cả bàn đang dùng hoặc đang mở phiên'),
      );
      return null;
    }

    final areaIds = <String>{};
    for (final t in free) {
      if (t.areaId.isNotEmpty) areaIds.add(t.areaId);
    }
    final areaOptions = _areas.where((a) => areaIds.contains(a.id)).toList();
    // Ưu tiên khu bàn nguồn / bộ lọc sơ đồ / khu đầu có bàn trống.
    String? areaFilter = preferredAreaId;
    if (areaFilter == null ||
        areaFilter.isEmpty ||
        !areaIds.contains(areaFilter)) {
      areaFilter = (_areaFilter != null && areaIds.contains(_areaFilter))
          ? _areaFilter
          : (areaOptions.isNotEmpty ? areaOptions.first.id : null);
    }

    return showModalBottomSheet<PosServiceResourceDto>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        // Cao vừa số bàn (trần 62% màn) — trước đây luôn 62%: 1 bàn trống mà sheet trắng gần hết màn.
        final maxH = MediaQuery.sizeOf(ctx).height * 0.62;
        final want = 64.0 + (areaOptions.length > 1 ? 44 : 0) + free.length * 64.0 + 16;
        final h = want < maxH ? want : maxH;
        return SafeArea(
          child: SizedBox(
            height: h,
            child: StatefulBuilder(
              builder: (ctx, setLocal) {
                final filtered = areaFilter == null
                    ? free
                    : free.where((t) => t.areaId == areaFilter).toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
                      child: Row(children: [
                        Expanded(
                          child: Text(tr(title),
                              style: const TextStyle(
                                  fontSize: 16, fontWeight: FontWeight.w600)),
                        ),
                        IconButton(
                          tooltip: tr('Đóng'),
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ]),
                    ),
                    if (areaOptions.length > 1)
                      SizedBox(
                        height: 44,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: FilterChip(
                                label: Text(tr('Tất cả (${free.length})')),
                                selected: areaFilter == null,
                                onSelected: (_) =>
                                    setLocal(() => areaFilter = null),
                              ),
                            ),
                            ...areaOptions.map((a) {
                              final n =
                                  free.where((t) => t.areaId == a.id).length;
                              return Padding(
                                padding: const EdgeInsets.only(right: 8),
                                child: FilterChip(
                                  label: Text('${a.name} ($n)'),
                                  selected: areaFilter == a.id,
                                  onSelected: (_) =>
                                      setLocal(() => areaFilter = a.id),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                    const Divider(height: 1),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(_resText('Không có bàn trống trong nhóm này')))
                          : ListView.builder(
                              itemCount: filtered.length,
                              itemBuilder: (_, i) {
                                final t = filtered[i];
                                return ListTile(
                                  leading: Icon(_kindIcon(t.resourceKind),
                                      color: PosTheme.kiotBlue),
                                  title: Text(t.name),
                                  subtitle:
                                      Text('${t.code} · ${t.areaName}'),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () => Navigator.pop(ctx, t),
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }

  Future<void> _transfer(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null || sid.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không chuyển được',
        message: _resText('Bàn chưa có phiên mở', of: r),
      );
      return;
    }
    final target = await _pickFreeResource(
      title: _resText('Chuyển sang bàn…'),
      excludeId: r.id,
      preferredAreaId: r.areaId,
    );
    if (target == null) return;
    // Ưu tiên theo resourceId — tránh session orphan / id lệch trên sơ đồ.
    var res = await _api.transferPosResource(r.id, target.id);
    final code = (res['statusCode'] as num?)?.toInt() ?? 0;
    // Mất phản hồi / cổng 502–504: máy chủ có thể ĐÃ chuyển — không gọi lệnh dự phòng (sẽ báo «bàn không có
    // phiên» sai, thu ngân tưởng chưa chuyển). Báo lỗi gốc, sơ đồ tự tải lại.
    final uncertain = PosOfflineService.isConnectionFailure(res) ||
        code == 408 || code == 502 || code == 503 || code == 504;
    if (res['isSuccess'] != true && !uncertain) {
      res = await _api.transferPosResourceSession(sid, target.id);
    }
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      // Optimistic: cập nhật sơ đồ ngay — không nhảy sang màn bán (để thấy đổi).
      setState(() {
        _resources = _resources.map((x) {
          if (x.id == r.id) {
            return PosServiceResourceDto(
              id: x.id,
              areaId: x.areaId,
              areaName: x.areaName,
              code: x.code,
              name: x.name,
              resourceKind: x.resourceKind,
              capacity: x.capacity,
              sortOrder: x.sortOrder,
              defaultHourlyRate: x.defaultHourlyRate,
          defaultServiceProductId: x.defaultServiceProductId,
              isActive: x.isActive,
              occupancyStatus: 'Free',
              openSessionId: null,
              openOrderId: null,
              sessionStartedAt: null,
              elapsedMinutes: 0,
              subtotal: 0,
              lineCount: 0,
              pendingKitchenCount: 0,
              guestCount: 0,
              billRequested: false,
              needsCleaning: false,
              orderNo: null,
              layoutX: x.layoutX,
              layoutY: x.layoutY,
              layoutW: x.layoutW,
              layoutH: x.layoutH,
            );
          }
          if (x.id == target.id) {
            return PosServiceResourceDto(
              id: x.id,
              areaId: x.areaId,
              areaName: x.areaName,
              code: x.code,
              name: x.name,
              resourceKind: x.resourceKind,
              capacity: x.capacity,
              sortOrder: x.sortOrder,
              defaultHourlyRate: x.defaultHourlyRate,
          defaultServiceProductId: x.defaultServiceProductId,
              isActive: x.isActive,
              occupancyStatus:
                  r.lineCount > 0 || r.subtotal > 0 ? 'Occupied' : 'Holding',
              openSessionId: sid,
              openOrderId: r.openOrderId,
              sessionStartedAt: r.sessionStartedAt ?? posServerUtcNow(),
              elapsedMinutes: r.elapsedMinutes,
              subtotal: r.subtotal,
              lineCount: r.lineCount,
              pendingKitchenCount: r.pendingKitchenCount,
              guestCount: r.guestCount,
              billRequested: r.billRequested,
              needsCleaning: false,
              orderNo: r.orderNo,
              layoutX: x.layoutX,
              layoutY: x.layoutY,
              layoutW: x.layoutW,
              layoutH: x.layoutH,
            );
          }
          return x;
        }).toList();
      });
      widget.onResourceFreed?.call(r.id);
      NotificationOverlayManager().showSuccess(
        title: 'Đã chuyển',
        message:
            '${formatPosTableLabel(areaName: r.areaName, tableName: r.name)} → '
            '${formatPosTableLabel(areaName: target.areaName, tableName: target.name)}',
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: _resText('Lỗi chuyển bàn', of: r),
        message: _resText(res['message']?.toString() ?? 'Không chuyển được', of: r),
      );
    }
  }

  Future<void> _split(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    final oid = r.openOrderId;
    if (sid == null || sid.isEmpty || oid == null || oid.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không tách được',
        message: _resText('Bàn chưa có phiên / đơn', of: r),
      );
      return;
    }

    final orderRes = await _api.getPosSale(oid);
    if (!mounted) return;
    if (orderRes['isSuccess'] != true || orderRes['data'] is! Map) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Không tải được đơn để tách'),
      );
      return;
    }
    final data = Map<String, dynamic>.from(orderRes['data'] as Map);
    final rawLines = (data['lines'] ?? data['Lines']) as List? ?? [];
    final lines = <Map<String, dynamic>>[];
    for (final e in rawLines) {
      if (e is Map) lines.add(Map<String, dynamic>.from(e));
    }
    if (lines.length < 2) {
      NotificationOverlayManager().showWarning(
        title: 'Không tách được',
        message: tr('Cần ít nhất 2 dòng món'),
      );
      return;
    }

    final selected = <String>{};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(_resText('Chọn món tách bàn', of: r)),
          content: SizedBox(
            width: 360,
            child: ListView(
              shrinkWrap: true,
              children: lines.map((l) {
                final id = (l['id'] ?? l['Id'])?.toString() ?? '';
                final name = (l['productName'] ?? l['ProductName'] ?? '').toString();
                final qty = (l['qty'] ?? l['Qty'] as num?)?.toDouble() ?? 0;
                return CheckboxListTile(
                  value: selected.contains(id),
                  title: Text(name),
                  // «SL 3» chứ không «SL 3.0» (double in thẳng).
                  subtitle: Text(tr('SL ${NumberFormat('#,##0.##', 'vi_VN').format(qty)}')),
                  onChanged: (v) => setLocal(() {
                    if (v == true) {
                      selected.add(id);
                    } else {
                      selected.remove(id);
                    }
                  }),
                );
              }).toList(),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Huỷ'))),
            // Chưa chọn món thì «Tiếp» mờ — trước đây bấm được rồi đóng hộp im lặng.
            FilledButton(
                onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, true),
                child: Text(tr('Tiếp'))),
          ],
        ),
      ),
    );
    if (ok != true || selected.isEmpty) return;

    final target =
        await _pickFreeResource(
          title: _resText('Tách sang bàn…'),
          excludeId: r.id,
          preferredAreaId: r.areaId,
        );
    if (target == null) return;

    final res = await _api.splitPosResourceSession(
      sid,
      targetResourceId: target.id,
      lineIds: selected.toList(),
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      // Chặn autosave giỏ cũ ghi món đã tách trở lại bàn nguồn.
      widget.onResourceFreed?.call(r.id);
      NotificationOverlayManager().showSuccess(
        title: _resText('Đã tách bàn', of: r),
        message: '→ ${formatPosTableLabel(areaName: target.areaName, tableName: target.name)}',
      );
      await _reload();
      final data2 = res['data'] as Map? ?? {};
      final newOrderId = data2['newSaleOrderId']?.toString();
      if (newOrderId != null && newOrderId.isNotEmpty) {
        _emitSelect(_tableSelectPayload(
          target,
          extra: {
            'saleOrderId': newOrderId,
            'sessionId': data2['newSessionId']?.toString(),
          },
        ));
      }
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: _resText(res['message']?.toString() ?? 'Không tách được', of: r),
      );
    }
  }

  Future<void> _splitBill(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    final oid = r.openOrderId;
    if (sid == null || sid.isEmpty || oid == null || oid.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không tách được',
        message: _resText('Bàn chưa có phiên / đơn', of: r),
      );
      return;
    }
    final orderRes = await _api.getPosSale(oid);
    if (!mounted) return;
    if (orderRes['isSuccess'] != true || orderRes['data'] is! Map) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Không tải được đơn để tách bill'),
      );
      return;
    }
    final order = PosSaleOrder.fromJson(
        Map<String, dynamic>.from(orderRes['data'] as Map));
    if (order.lines.isEmpty) return;
    final picks = await showPosSplitBillSheet(
      context: context,
      lines: order.lines,
      noun: _nounOf(r),
    );
    if (!mounted || picks == null || picks.isEmpty) return;

    final res = await _api.splitPosBill(
      sid,
      items: [
        for (final p in picks) {'lineId': p.lineId, 'qty': p.qty},
      ],
      deviceId: _deviceId,
    );
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không tách được',
        message: _resText(posSplitBillErrorMessage(res['message']?.toString()), of: r),
      );
      return;
    }
    final data2 = res['data'] as Map? ?? {};
    final newOrderId = data2['newSaleOrderId']?.toString();
    widget.onResourceFreed?.call(r.id);
    NotificationOverlayManager().showSuccess(
      title: 'Đã tách bill',
      message: tr('Thanh toán phần này — món còn lại giữ ${r.name}'),
    );
    await _reload();
    if (!mounted || newOrderId == null || newOrderId.isEmpty) return;
    _emitSelect(_tableSelectPayload(
      r,
      extra: {
        'saleOrderId': newOrderId,
        'sessionId': '',
        'isSplitBill': true,
        'splitFromOrderId': data2['splitFromOrderId']?.toString() ?? oid,
      },
    ));
  }

  Future<void> _merge(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null || sid.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không gộp được',
        message: _resText('Bàn đích chưa có phiên mở', of: r),
      );
      return;
    }
    // Gộp từ bàn đang dùng HOẶC đang holding (đã mở phiên).
    final others = _resources
        .where((x) =>
            x.id != r.id &&
            x.openSessionId != null &&
            x.openSessionId!.isNotEmpty &&
            (x.isOccupied || x.isHolding) &&
            PosOfflineService.instance.paidOffline(x.openOrderId) == null)
        .toList();
    if (others.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: _resText('Không có bàn khác'),
        message: _resText('Cần bàn đang dùng để gộp vào đây'),
      );
      return;
    }
    final source = await showModalBottomSheet<PosServiceResourceDto>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        final h = MediaQuery.sizeOf(ctx).height * 0.5;
        return SafeArea(
          child: SizedBox(
            height: h,
            child: Column(
              children: [
                Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(_resText('Gộp bàn nào vào đây?'),
                      style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    children: others
                        .map((t) => ListTile(
                              title: Text(t.name),
                              subtitle: Text(tr('${_moneyFmt.format(t.subtotal)} đ · ${t.lineCount} món')),
                              onTap: () => Navigator.pop(ctx, t),
                            ))
                        .toList(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (source?.openSessionId == null) return;
    final res =
        await _api.mergePosResourceSession(sid, source!.openSessionId!);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final data = res['data'] as Map? ?? {};
      final mergedLines =
          (data['mergedLines'] as num?)?.toInt() ?? source.lineCount;
      final mergedSub = r.subtotal + source.subtotal;
      final mergedGuests = (data['guestCount'] as num?)?.toInt() ??
          (r.guestCount + source.guestCount);
      setState(() {
        _resources = _resources.map((x) {
          if (x.id == source.id) {
            return PosServiceResourceDto(
              id: x.id,
              areaId: x.areaId,
              areaName: x.areaName,
              code: x.code,
              name: x.name,
              resourceKind: x.resourceKind,
              capacity: x.capacity,
              sortOrder: x.sortOrder,
              defaultHourlyRate: x.defaultHourlyRate,
          defaultServiceProductId: x.defaultServiceProductId,
              isActive: x.isActive,
              occupancyStatus: 'Free',
              openSessionId: null,
              openOrderId: null,
              sessionStartedAt: null,
              elapsedMinutes: 0,
              subtotal: 0,
              lineCount: 0,
              pendingKitchenCount: 0,
              guestCount: 0,
              billRequested: false,
              needsCleaning: false,
              orderNo: null,
              layoutX: x.layoutX,
              layoutY: x.layoutY,
              layoutW: x.layoutW,
              layoutH: x.layoutH,
            );
          }
          if (x.id == r.id) {
            return PosServiceResourceDto(
              id: x.id,
              areaId: x.areaId,
              areaName: x.areaName,
              code: x.code,
              name: x.name,
              resourceKind: x.resourceKind,
              capacity: x.capacity,
              sortOrder: x.sortOrder,
              defaultHourlyRate: x.defaultHourlyRate,
          defaultServiceProductId: x.defaultServiceProductId,
              isActive: x.isActive,
              occupancyStatus: 'Occupied',
              openSessionId: sid,
              openOrderId: r.openOrderId,
              sessionStartedAt: r.sessionStartedAt,
              elapsedMinutes: r.elapsedMinutes,
              subtotal: mergedSub,
              lineCount: r.lineCount + mergedLines,
              pendingKitchenCount:
                  r.pendingKitchenCount + source.pendingKitchenCount,
              guestCount: mergedGuests,
              billRequested: r.billRequested,
              needsCleaning: false,
              orderNo: r.orderNo,
              layoutX: x.layoutX,
              layoutY: x.layoutY,
              layoutW: x.layoutW,
              layoutH: x.layoutH,
            );
          }
          return x;
        }).toList();
      });
      widget.onResourceFreed?.call(source.id);
      NotificationOverlayManager().showSuccess(
        title: 'Đã gộp',
        message:
            '${formatPosTableLabel(areaName: source.areaName, tableName: source.name)} → '
            '${formatPosTableLabel(areaName: r.areaName, tableName: r.name)}',
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: _resText('Lỗi gộp bàn', of: r),
        message: _resText(res['message']?.toString() ?? 'Không gộp được', of: r),
      );
    }
  }

  Future<void> _pause(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null) return;
    final res = await _api.pausePosResourceSession(sid);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager()
          .showSuccess(title: 'Đã tạm dừng', message: r.name);
      await _reload();
    }
  }

  Future<void> _setBillingLock(PosServiceResourceDto r, bool lock) async {
    final sid = r.openSessionId;
    if (sid == null) return;
    final res = await _api.setPosResourceBillingLock(sid, lock);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final now = DateTime.now();
      NotificationOverlayManager().showSuccess(
        title: lock ? 'Đã chốt tiền giờ' : 'Đã mở chốt giờ',
        message: tr(lock
            ? '${r.name} · chốt lúc ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}'
            : '${r.name} · tính giờ tiếp'),
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: lock ? 'Không chốt được giờ' : 'Không mở chốt được',
        message: _resText(res['message']?.toString() ?? 'Lỗi', of: r),
      );
    }
  }

  Future<void> _resume(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null) return;
    final res = await _api.resumePosResourceSession(sid);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager()
          .showSuccess(title: 'Tiếp tục giờ', message: r.name);
      await _reload();
    }
  }

  Future<void> _setGuests(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null) return;
    final maxGuests = r.capacity > 0 ? r.capacity : 99;
    var guests = r.guestCount > 0 ? r.guestCount : 1;
    final ctrl = TextEditingController(text: '$guests');
    // Cùng kiểu hộp «Mở bàn»: số gợi ý + ô số — trước đây chỉ một ô trơn phải gõ.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
        title: Text(tr('Số khách')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PosQuickNumberChips(
              max: maxGuests < 20 ? maxGuests : 20,
              selected: guests,
              onPick: (n) => setLocal(() {
                guests = n;
                ctrl.text = '$n';
              }),
            ),
            const SizedBox(height: 8),
            PosNoSoftKeyboardField(
              controller: ctrl,
              allowDecimal: false,
              keypadTitle: 'Số khách',
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                hintText: tr('Số khác'),
                isDense: true,
              ),
              onChanged: (v) {
                final n = int.tryParse(v.trim());
                if (n != null) setLocal(() => guests = n.clamp(1, maxGuests));
              },
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Lưu'))),
        ],
      ),
      ),
    );
    if (ok != true) return;
    final n = (int.tryParse(ctrl.text.trim()) ?? guests).clamp(1, maxGuests);
    await _api.setPosResourceSessionGuests(sid, n);
    await _reload();
  }

  Future<void> _toggleBill(PosServiceResourceDto r) async {
    if (!widget.allowProvisionalBill && !r.isBillRequested) return;
    final sid = r.openSessionId;
    if (sid == null) return;
    final res =
        await _api.requestPosResourceBill(sid, requested: !r.isBillRequested);
    if (res['isSuccess'] != true && mounted) {
      NotificationOverlayManager().showError(
        title: tr('Không đổi được tạm tính'),
        message: _resText(res['message']?.toString() ?? 'Lỗi không xác định', of: r),
      );
    }
    await _reload();
  }

  Future<void> _closeSession(PosServiceResourceDto r) async {
    final sid = r.openSessionId;
    if (sid == null || sid.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đóng ${r.name}?')),
        content: Text(tr('Đóng phiên sẽ dừng tính giờ. Đơn Draft vẫn giữ để thanh toán.'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Đóng phiên'))),
        ],
      ),
    );
    if (ok != true) return;
    final res = await _api.closePosResourceSession(sid);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager()
          .showSuccess(title: 'Đã đóng phiên', message: r.name);
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: _resText(res['message']?.toString() ?? 'Không đóng được', of: r),
      );
    }
  }

  List<PosServiceResourceDto> get _busyTables => _resources
      .where((r) => r.isOccupied || r.isHolding || r.isParked)
      .toList();

  int get busyTableCount => _busyTables.length;

  Future<void> returnAllTablesToEmpty({bool requireOwnerPassword = true}) =>
      _returnAllTablesToEmpty(requireOwnerPassword: requireOwnerPassword);

  /// Bàn đã nhận nhưng chưa có gì để mất: không món, không tiền (đơn, cọc, tiền giờ), không tạm tính, không báo bếp.
  /// Máy chủ vẫn từ chối trả bàn còn món nếu số liệu ở đây đã cũ.
  bool _canFreeWithoutOwnerPassword(PosServiceResourceDto r) =>
      r.lineCount <= 0 &&
      r.subtotal <= 0 &&
      r.pendingKitchenCount <= 0 &&
      r.reservationDepositPaid <= 0 &&
      !r.isBillRequested &&
      // Phòng khách sạn đã nhận (đang tính đêm) cũng là tiền phải thu, như bàn tính giờ.
      !((_isHourly || _isHotel) && r.elapsedMinutes > 0) &&
      !r.draftBills.any((b) => b.lineCount > 0 || b.subtotal > 0);

  /// Như [_canFreeWithoutOwnerPassword] cho màn bán; không thấy bàn trên sơ đồ thì vẫn hỏi mật khẩu.
  bool canFreeWithoutOwnerPassword(String? resourceId) {
    final r = _resources.where((x) => x.id == resourceId).firstOrNull;
    return r != null && _canFreeWithoutOwnerPassword(r);
  }

  /// Trả bàn về trống. Bàn còn món: xóa đơn tạm rồi đóng phiên.
  Future<bool> _returnTableToEmpty(
    PosServiceResourceDto r, {
    bool confirmIfBusy = true,
  }) async {
    final busy = r.lineCount > 0 || r.subtotal > 0;
    if (confirmIfBusy && busy) {
      final left = [
        _resCount('Bàn còn {0} món', r.lineCount, of: r),
        if (r.subtotal > 0) '${_moneyFmt.format(r.subtotal)} đ',
        if (r.draftBillCount > 1) tr('${r.draftBillCount} hóa đơn'),
      ].join(' · ');
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Trả {0} về trống?').replaceFirst('{0}', r.name)),
          content: Text('$left.\n${tr('Xóa đơn tạm, không thu tiền, đóng phiên.')}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Trả về trống')),
            ),
          ],
        ),
      );
      if (ok != true) return false;
    }

    // Bàn có nhiều hóa đơn (tách bill): xóa hết hóa đơn còn món. Trước đây chỉ xóa hóa đơn đang mở → máy chủ
    // từ chối trả bàn vì còn hóa đơn khác, hóa đơn kia đã mất mà bàn vẫn không trống.
    final orderIds = <String>{
      if (busy && (r.openOrderId ?? '').trim().isNotEmpty) r.openOrderId!.trim(),
      for (final b in r.draftBills)
        if (b.id.trim().isNotEmpty && (b.lineCount > 0 || b.subtotal > 0)) b.id.trim(),
    };
    for (final orderId in orderIds) {
      final del = await _api.deletePosSale(orderId);
      if (!mounted) return false;
      if (del['isSuccess'] != true && del['statusCode'] != 404) {
        NotificationOverlayManager().showError(
          title: 'Không xóa được đơn',
          message: _resText(
              del['message']?.toString() ?? 'Không trả được bàn còn món. Mở bàn → xóa món hoặc hủy đơn.',
              of: r),
        );
        await _reload(silent: true);
        return false;
      }
    }

    await _freeHoldingTable(r, quiet: !confirmIfBusy);
    return true;
  }

  Future<void> _returnAllTablesToEmpty({bool requireOwnerPassword = true}) async {
    final busy = _busyTables;
    if (busy.isEmpty) return;
    if (requireOwnerPassword) {
      if (!await confirmPosOwnerPassword(context, noun: _resNoun)) return;
      if (!mounted) return;
    }
    final withItems = busy.where((r) => r.lineCount > 0 || r.subtotal > 0).length;
    final using = [
      _resCount('{0} bàn đang dùng', busy.length),
      if (withItems > 0) _resCount('{0} bàn còn món', withItems),
    ].join(' · ');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_resText('Trả hết bàn về trống?')),
        content: Text('$using.\n${tr('Xóa đơn tạm, không thu tiền, đóng mọi phiên.')}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Huỷ')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Trả hết trống')),
          ),
        ],
      ),
    );
    if (ok != true) return;

    var done = 0;
    var fail = 0;
    for (final r in List<PosServiceResourceDto>.from(busy)) {
      final okOne = await _returnTableToEmpty(r, confirmIfBusy: false);
      if (okOne) {
        done++;
      } else {
        fail++;
      }
      if (!mounted) return;
    }
    if (!mounted) return;
    final returned = _resCount('Đã trả {0} bàn', done);
    if (fail == 0) {
      NotificationOverlayManager().showSuccess(title: 'Đã trả hết về trống', message: returned);
    } else {
      final failed = _resCount('{0} bàn lỗi', fail);
      final retry = _resText('Thử lại bàn còn món.');
      NotificationOverlayManager().showError(
        title: _resText('Trả bàn chưa xong'),
        message: '$returned · $failed. $retry',
      );
    }
    await _reload();
  }

  /// Bàn Holding (chưa gọi món) → đóng mọi phiên, trả về trống.
  Future<void> _freeHoldingTable(
    PosServiceResourceDto r, {
    bool quiet = false,
  }) async {
    // Hủy autosave / draft local trước — tránh race mở lại phiên trống.
    widget.onResourceFreed?.call(r.id);

    PosServiceResourceDto asFree(PosServiceResourceDto x) => PosServiceResourceDto(
          id: x.id,
          areaId: x.areaId,
          areaName: x.areaName,
          code: x.code,
          name: x.name,
          resourceKind: x.resourceKind,
          capacity: x.capacity,
          sortOrder: x.sortOrder,
          defaultHourlyRate: x.defaultHourlyRate,
          defaultServiceProductId: x.defaultServiceProductId,
          isActive: x.isActive,
          occupancyStatus: 'Free',
          openSessionId: null,
          openOrderId: null,
          sessionStartedAt: null,
          elapsedMinutes: 0,
          subtotal: 0,
          lineCount: 0,
          pendingKitchenCount: 0,
          guestCount: 0,
          billRequested: false,
          needsCleaning: false,
          orderNo: null,
          layoutX: x.layoutX,
          layoutY: x.layoutY,
          layoutW: x.layoutW,
          layoutH: x.layoutH,
          reservationId: x.reservationId,
          reservationCustomerName: x.reservationCustomerName,
          reservationPhone: x.reservationPhone,
          reservationGuestCount: x.reservationGuestCount,
          reservationPreOrderCount: x.reservationPreOrderCount,
          reservationReservedUntil: x.reservationReservedUntil,
          reservationDepositPaid: x.reservationDepositPaid,
          reservationDepositAmount: x.reservationDepositAmount,
          reservationDepositStatus: x.reservationDepositStatus,
          reservationReservedAt: x.reservationReservedAt,
        );

    void markFreeLocal() {
      setState(() {
        _resources =
            _resources.map((x) => x.id == r.id ? asFree(x) : x).toList();
      });
    }

    var res = await _api.freePosServiceResource(r.id);
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: _resText('Không trả được bàn', of: r),
        message: _resText(res['message']?.toString() ?? 'Lỗi', of: r),
      );
      return;
    }

    markFreeLocal();
    if (!quiet) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã trả về trống',
        message: r.name,
      );
    }

    await Future<void>.delayed(const Duration(milliseconds: 250));
    await _reload(silent: true);
    if (!mounted) return;
    var still = _resources.where((x) => x.id == r.id).firstOrNull;
    // Còn Holding/Occupied nhưng không món → free lần 2 rồi ép Free trên UI.
    if (still != null &&
        (still.isHolding || still.isOccupied) &&
        still.lineCount <= 0) {
      res = await _api.freePosServiceResource(r.id);
      if (!mounted) return;
      await _reload(silent: true);
      if (!mounted) return;
      still = _resources.where((x) => x.id == r.id).firstOrNull;
      if (still != null &&
          (still.isHolding || still.isOccupied) &&
          still.lineCount <= 0) {
        markFreeLocal();
      }
    }
  }

  Future<void> _addArea() async {
    await _showAreaEditor();
  }

  Future<void> _showAreaEditor({PosServiceAreaDto? existing}) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(isEdit ? 'Sửa tên nhóm' : 'Thêm khu vực')),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: InputDecoration(
            labelText: tr('Tên khu (Tầng 1, Khu A…)'),
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr(isEdit ? 'Lưu' : 'Thêm'))),
        ],
      ),
    );
    if (ok != true || nameCtrl.text.trim().isEmpty) return;
    final name = nameCtrl.text.trim();
    final res = isEdit
        ? await _api.updatePosServiceArea(existing.id, {
            'name': name,
            'code': existing.code,
            'sortOrder': existing.sortOrder,
            'areaType': existing.areaType,
            'isActive': existing.isActive,
          })
        : await _api.createPosServiceArea({'name': name});
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: isEdit ? 'Đã đổi tên nhóm' : 'Đã thêm khu',
        message: name,
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: res['message']?.toString() ??
            (isEdit ? 'Không sửa được nhóm' : 'Không thêm được'),
      );
    }
  }

  Future<void> _deleteArea(PosServiceAreaDto a) async {
    final tableCount = _resources.where((r) => r.areaId == a.id).length;
    // Khi đang lọc nhóm khác, đếm từ API không có — hỏi xác nhận chung.
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa nhóm / khu vực?')),
        content: Text(
          _resText(
              tableCount > 0
                  ? 'Xóa «${a.name}» và $tableCount bàn/ghế/phòng trong nhóm?\n'
                      'Bàn đang dùng sẽ chặn xóa.'
                  : 'Xóa «${a.name}»?\n'
                      'Các bàn trống trong nhóm (nếu có) cũng sẽ bị xóa.',
              keep: [a.name]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final res = await _api.deletePosServiceArea(a.id);
    if (!mounted) return;
    final deleted = res['data'] is Map
        ? (res['data']['deleted'] == true || res['data']['Deleted'] == true)
        : false;
    if (res['isSuccess'] == true && deleted) {
      if (_areaFilter == a.id) _areaFilter = null;
      NotificationOverlayManager().showSuccess(
        title: 'Đã xóa nhóm',
        message: a.name,
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi xóa nhóm',
        message: _resText(res['message']?.toString() ?? 'Không xóa được', keep: [a.name]),
      );
    }
  }

  Future<void> _manageAreas() async {
    if (_areas.isEmpty) {
      await _addArea();
      return;
    }
    var local = List<PosServiceAreaDto>.from(_areas);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: SizedBox(
                height: MediaQuery.sizeOf(ctx).height * 0.55,
                child: Column(
                  children: [
                    ListTile(
                      title: Text(tr('Nhóm / khu vực'),
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(tr('Kéo để sắp xếp · chạm Sửa để đổi tên')),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: ReorderableListView.builder(
                        itemCount: local.length,
                        onReorder: (oldIndex, newIndex) {
                          setLocal(() {
                            if (newIndex > oldIndex) newIndex -= 1;
                            final item = local.removeAt(oldIndex);
                            local.insert(newIndex, item);
                          });
                        },
                        itemBuilder: (context, i) {
                          final a = local[i];
                          return ListTile(
                            key: ValueKey(a.id),
                            leading: const Icon(Icons.drag_handle),
                            title: Text(a.name),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: tr('Đổi tên'),
                                  icon: const Icon(Icons.edit_outlined),
                                  onPressed: () async {
                                    Navigator.pop(ctx);
                                    await _showAreaEditor(existing: a);
                                  },
                                ),
                                IconButton(
                                  tooltip: tr('Xóa'),
                                  icon: const Icon(Icons.delete_outline,
                                      color: Colors.red),
                                  onPressed: () async {
                                    Navigator.pop(ctx);
                                    await _deleteArea(a);
                                  },
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Row(
                        children: [
                          // Máy cầm tay 360: ba nút không vừa một hàng, «Lưu thứ tự» bị cắt.
                          Expanded(
                            child: Wrap(
                              spacing: 4,
                              children: [
                                TextButton.icon(
                                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                                  onPressed: () async {
                                    Navigator.pop(ctx);
                                    await _addArea();
                                  },
                                  icon: const Icon(Icons.add),
                                  label: Text(tr('Thêm')),
                                ),
                                TextButton.icon(
                                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                                  onPressed: () async {
                                    Navigator.pop(ctx);
                                    await _showQuickCreateTables();
                                  },
                                  icon: const Icon(Icons.playlist_add),
                                  label: Text(tr('Tạo nhanh')),
                                ),
                              ],
                            ),
                          ),
                          FilledButton(
                            onPressed: () async {
                              final items = <Map<String, dynamic>>[];
                              for (var i = 0; i < local.length; i++) {
                                items.add({
                                  'id': local[i].id,
                                  'sortOrder': i,
                                });
                              }
                              final res =
                                  await _api.sortPosServiceAreas(items);
                              if (!mounted) return;
                              Navigator.pop(ctx);
                              if (res['isSuccess'] == true) {
                                NotificationOverlayManager().showSuccess(
                                  title: 'Đã sắp xếp nhóm',
                                  message: '${items.length} khu',
                                );
                                await _reload();
                              } else {
                                NotificationOverlayManager().showError(
                                  title: 'Lỗi',
                                  message: res['message']?.toString() ??
                                      'Không lưu thứ tự',
                                );
                              }
                            },
                            child: Text(tr('Lưu thứ tự')),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _addResource() => _showResourceEditor();

  /// Tạo nhanh: nhập tên nhóm + số bàn → tự sinh mã/tên Bàn 1…N, hoặc theo tên quán đặt (VIP 1…N).
  Future<void> _showQuickCreateTables() async {
    var initialGroup = '';
    if (_areaFilter != null) {
      for (final a in _areas) {
        if (a.id == _areaFilter) {
          initialGroup = a.name;
          break;
        }
      }
    }
    final groupCtrl = TextEditingController(text: initialGroup);
    final nameCtrl = TextEditingController();
    var count = 8;
    var startNo = 1;
    var capacity = 4;
    var kind = switch (_sellProfile) {
      PosSellProfile.salon => PosResourceKind.chair,
      PosSellProfile.roomHourly => PosResourceKind.room,
      PosSellProfile.hotel => PosResourceKind.room,
      _ => PosResourceKind.table,
    };
    final countCtrl = TextEditingController(text: '$count');
    final startCtrl = TextEditingController(text: '$startNo');
    final capacityCtrl = TextEditingController(text: '$capacity');

    /// Tên bàn đã có trong nhóm [groupName] (nhóm chưa có → rỗng).
    Set<String> namesIn(String groupName) {
      final ids = {
        for (final a in _areas)
          if (a.name.trim().toLowerCase() == groupName.toLowerCase()) a.id,
      };
      return {
        for (final r in _resources)
          if (ids.contains(r.areaId)) r.name,
      };
    }

    List<({String code, String name})> previewFor(String groupName) => PosSetupQuickTables.plan(
          areaName: groupName,
          count: count,
          kind: kind,
          usedCodes: {for (final r in _resources) r.code},
          usedNames: namesIn(groupName),
          naming: nameCtrl.text,
          startNo: startNo,
        );

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final groupName = groupCtrl.text.trim();
          final preview = groupName.isEmpty
              ? const <({String code, String name})>[]
              : previewFor(groupName);
          return AlertDialog(
            title: Text(_resText('Tạo bàn nhanh')),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 8), // nhãn nổi của ô đầu không bị khung cuộn cắt
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: groupCtrl,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: tr('Tên nhóm'),
                        hintText: tr('VD: Tầng 1, Khu A, Sân thượng…'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => setLocal(() {}),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: nameCtrl,
                      maxLength: 40,
                      decoration: InputDecoration(
                        labelText: _resText('Tên bàn'),
                        helperText: tr('Gõ VIP thì ra VIP 1, VIP 2… Để trống thì tự đặt tên.'),
                        helperMaxLines: 2,
                        counterText: '',
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => setLocal(() {}),
                    ),
                    const SizedBox(height: 12),
                    Text(_resText('Số bàn trong nhóm'),
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final n in const [4, 6, 8, 10, 12, 16, 20])
                          ChoiceChip(
                            label: Text('$n'),
                            selected: count == n,
                            onSelected: (_) {
                              setLocal(() {
                                count = n;
                                countCtrl.text = '$n';
                              });
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: countCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: tr('Hoặc nhập số'),
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (v) {
                              final n = int.tryParse(v.trim());
                              if (n != null && n >= 1 && n <= 99) {
                                setLocal(() => count = n);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: startCtrl,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: tr('Số bắt đầu'),
                              border: const OutlineInputBorder(),
                              isDense: true,
                            ),
                            onChanged: (v) {
                              final n = int.tryParse(v.trim());
                              if (n != null && n >= 1 && n <= 999) {
                                setLocal(() => startNo = n);
                              }
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<PosResourceKind>(
                      value: kind,
                      decoration: InputDecoration(
                        labelText: tr('Loại'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: PosResourceKind.values
                          .map((k) => DropdownMenuItem(
                                value: k,
                                child: Text(tr(k.label)),
                              ))
                          .toList(),
                      onChanged: (v) => setLocal(() => kind = v ?? kind),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: capacityCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: _resText('Sức chứa mỗi bàn'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    if (preview.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        _resText('Sẽ tạo ${preview.length} bàn'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 13),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 140),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF5F7FA)),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: SboxColors.slate200),
                        ),
                        child: SingleChildScrollView(
                          child: Text(
                            preview
                                .map((e) => '${e.name}  (${e.code})')
                                .join('\n'),
                            style: const TextStyle(
                                fontSize: 13, height: 1.35),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Huỷ')),
              ),
              FilledButton(
                onPressed: groupName.isEmpty || preview.isEmpty
                    ? null
                    : () => Navigator.pop(ctx, true),
                child: Text(tr('Tạo')),
              ),
            ],
          );
        },
      ),
    );

    final groupName = groupCtrl.text.trim();
    count = int.tryParse(countCtrl.text.trim()) ?? count;
    startNo = int.tryParse(startCtrl.text.trim()) ?? startNo;
    capacity = int.tryParse(capacityCtrl.text.trim()) ?? capacity;
    if (capacity < 1) capacity = 1;
    if (count < 1) count = 1;
    if (count > 99) count = 99;
    if (ok != true || groupName.isEmpty) return;

    final preview = previewFor(groupName);
    if (preview.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không tạo được',
        message: _resText('Không sinh được mã bàn — thử đổi số bắt đầu'),
      );
      return;
    }

    // Nhóm trùng tên (không phân biệt hoa thường) → dùng lại; không thì tạo mới.
    PosServiceAreaDto? area;
    final groupKey = groupName.toLowerCase();
    for (final a in _areas) {
      if (a.name.trim().toLowerCase() == groupKey) {
        area = a;
        break;
      }
    }
    if (area == null) {
      final areaRes = await _api.createPosServiceArea({'name': groupName});
      if (!mounted) return;
      if (areaRes['isSuccess'] != true || areaRes['data'] is! Map) {
        NotificationOverlayManager().showError(
          title: 'Lỗi tạo nhóm',
          message: areaRes['message']?.toString() ?? 'Không tạo được nhóm',
        );
        return;
      }
      area = PosServiceAreaDto.fromJson(
          Map<String, dynamic>.from(areaRes['data'] as Map));
    }
    final targetArea = area;

    const tileW = 120.0;
    const tileH = 100.0;
    const gap = 16.0;
    const stepX = tileW + gap;
    const stepY = tileH + gap;
    // Vị trí theo từng khu: ô trống kế tiếp trong khu đích (4 cột). Trước đây tính theo tổng số bàn
    // mọi khu → bàn thứ 41+ nằm ngoài canvas, bàn khu mới bắt đầu ở hàng 10.
    final baseIndex =
        _resources.where((r) => r.areaId == targetArea.id).length;
    final usedCells = _occupiedLayoutCells(targetArea.id, stepX, stepY);
    var nextCell = 0;
    (int, int) takeFreeCell() {
      while (true) {
        final cell = (nextCell % 4, nextCell ~/ 4);
        nextCell++;
        if (usedCells.add(cell)) return cell;
      }
    }
    var created = 0;
    String? lastErr;
    // Mã đã dùng (kể cả mã máy chủ báo trùng: bàn ở khu mình không được xem, bàn đã xóa trên máy chủ cũ,
    // máy khác vừa tạo) → gặp «đã tồn tại» thì lấy số kế tiếp chưa dùng (tên riêng thì giữ tên, đổi mã).
    final usedCodes = {
      for (final r in _resources) r.code,
      for (final e in preview) e.code,
    };
    final usedNames = {...namesIn(groupName), for (final e in preview) e.name};
    var dupRetries = 0;
    for (var i = 0; i < preview.length; i++) {
      var item = preview[i];
      final (col, row) = takeFreeCell();
      final body = <String, dynamic>{
        'areaId': targetArea.id,
        'code': item.code,
        'name': item.name,
        'resourceKind': kind.apiValue,
        'capacity': capacity,
        'sortOrder': baseIndex + i,
        'isActive': true,
        'layoutX': col * stepX,
        'layoutY': row * stepY,
        'layoutW': tileW,
        'layoutH': tileH,
      };
      var res = await _api.createPosServiceResource(body);
      while (res['isSuccess'] != true &&
          (res['message']?.toString() ?? '').contains('đã tồn tại') &&
          dupRetries < 200) {
        dupRetries++;
        item = PosSetupQuickTables.plan(
          areaName: groupName,
          count: 1,
          kind: kind,
          usedCodes: usedCodes,
          usedNames: usedNames.difference({item.name}),
          naming: nameCtrl.text,
          startNo: startNo,
        ).first;
        usedCodes.add(item.code);
        usedNames.add(item.name);
        body['code'] = item.code;
        body['name'] = item.name;
        res = await _api.createPosServiceResource(body);
      }
      if (res['isSuccess'] == true) {
        created++;
      } else {
        lastErr = res['message']?.toString();
        break;
      }
    }

    if (!mounted) return;
    _areaFilter = targetArea.id;
    await _reload();
    if (created > 0) {
      NotificationOverlayManager().showSuccess(
        title: _resText('Đã tạo bàn nhanh'),
        message: _resText('$created bàn trong «${targetArea.name}»', keep: [targetArea.name]),
      );
    }
    if (created < preview.length) {
      NotificationOverlayManager().showError(
        title: 'Tạo chưa đủ',
        message: lastErr != null
            ? _resText(lastErr)
            : _resText('Chỉ tạo được $created/${preview.length} bàn'),
      );
    }
  }

  Future<void> _showManageResourceActions(PosServiceResourceDto r) async {
    if (_layoutEdit) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(r.name,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text('${r.code} · ${r.areaName} · ${tr(r.resourceKind.label)}'),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(_resText('Sửa bàn', of: r)),
              onTap: () => Navigator.pop(ctx, 'edit'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: Colors.red),
              title: Text(_resText('Xóa bàn', of: r)),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'edit') {
      await _showResourceEditor(existing: r);
    } else if (action == 'delete') {
      await _deleteResource(r);
    }
  }

  Future<void> _deleteResource(PosServiceResourceDto r) async {
    if (r.isOccupied || r.isHolding) {
      NotificationOverlayManager().showWarning(
        title: 'Không xóa được',
        message: _resText('Bàn đang có phiên — đóng / thanh toán trước', of: r),
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_resText('Xóa bàn?', of: r)),
        content: Text(tr('Xóa «${r.name}» (${r.code})?\nKhông thể hoàn tác.'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final res = await _api.deletePosServiceResource(r.id);
    if (!mounted) return;
    final deleted = res['data'] is Map
        ? (res['data']['deleted'] == true || res['data']['Deleted'] == true)
        : res['isSuccess'] == true;
    if (res['isSuccess'] == true && deleted) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã xóa',
        message: r.name,
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi xóa',
        message: _resText(res['message']?.toString() ?? 'Không xóa được', of: r),
      );
    }
  }

  Future<void> _showResourceEditor({PosServiceResourceDto? existing}) async {
    if (_areas.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Thiếu khu vực',
        message: _resText('Thêm khu vực trước khi tạo bàn/ghế/phòng'),
      );
      return;
    }
    final isEdit = existing != null;
    var areaId = existing?.areaId ??
        (_areaFilter != null && _areas.any((a) => a.id == _areaFilter)
            ? _areaFilter!
            : _areas.first.id);
    var kind = existing?.resourceKind ??
        switch (_sellProfile) {
          PosSellProfile.salon => PosResourceKind.chair,
          PosSellProfile.roomHourly => PosResourceKind.room,
          PosSellProfile.hotel => PosResourceKind.room,
          _ => PosResourceKind.table,
        };
    var capacity = existing?.capacity ?? 4;
    var isActive = existing?.isActive ?? true;
    final codeCtrl = TextEditingController(text: existing?.code ?? '');
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final capacityCtrl =
        TextEditingController(text: capacity.toString());
    final rateCtrl = TextEditingController(
      text: existing?.defaultHourlyRate == null
          ? ''
          : PosVndThousandsFormatter.format(existing!.defaultHourlyRate!),
    );
    final originalServiceProductId = existing?.defaultServiceProductId;
    String? defaultServiceProductId = originalServiceProductId;
    List<PosProduct> timedProducts = [];
    final timedRes = await _api.getPosProducts(
      productType: PosProductType.service,
      pageSize: 200,
      sortBy: PosProductSortBy.name,
      sortDesc: false,
    );
    if (!mounted) return;
    final timedRaw = timedRes['data'];
    final timedItems = timedRaw is Map
        ? (timedRaw['items'] ?? timedRaw['Items'])
        : timedRaw is List
            ? timedRaw
            : null;
    if (timedItems is List) {
      for (final e in timedItems) {
        if (e is! Map) continue;
        final p = PosProduct.fromJson(Map<String, dynamic>.from(e));
        if (p.isTimedService) timedProducts.add(p);
      }
    }
    // SP tính giờ của bàn nằm ngoài 200 SP đầu (hoặc tải danh sách lỗi) → vẫn giữ, tải riêng để hiện tên.
    // Trước đây bị đặt null rồi lưu → bàn mất SP tính giờ của chính nó.
    String? keptServiceProductLabel;
    if (defaultServiceProductId != null &&
        !timedProducts.any((p) => p.id == defaultServiceProductId)) {
      final one = await _api.getPosProduct(defaultServiceProductId);
      if (!mounted) return;
      final d = one['data'];
      if (one['isSuccess'] == true && d is Map) {
        final p = PosProduct.fromJson(Map<String, dynamic>.from(d));
        if (p.name.trim().isNotEmpty) keptServiceProductLabel = p.name;
      }
      keptServiceProductLabel ??= _resText('SP hiện tại của bàn', of: existing);
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(_resText(existing != null ? 'Sửa bàn' : 'Thêm bàn', of: existing)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  value: areaId,
                  decoration: InputDecoration(
                    labelText: tr('Khu vực'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: _areas
                      .map((a) =>
                          DropdownMenuItem(value: a.id, child: Text(a.name)))
                      .toList(),
                  onChanged: (v) => setLocal(() => areaId = v ?? areaId),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<PosResourceKind>(
                  value: kind,
                  decoration: InputDecoration(
                    labelText: tr('Loại'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: PosResourceKind.values
                      .map((k) => DropdownMenuItem(
                            value: k,
                            child: Row(
                              children: [
                                Icon(
                                  switch (k) {
                                    PosResourceKind.chair =>
                                      Icons.chair_outlined,
                                    PosResourceKind.room =>
                                      Icons.meeting_room_outlined,
                                    PosResourceKind.other =>
                                      Icons.category_outlined,
                                    PosResourceKind.table =>
                                      Icons.table_restaurant_outlined,
                                  },
                                  size: 20,
                                ),
                                const SizedBox(width: 8),
                                Text(tr(k.label)),
                              ],
                            ),
                          ))
                      .toList(),
                  onChanged: (v) => setLocal(() => kind = v ?? kind),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: codeCtrl,
                  decoration: InputDecoration(
                    labelText: tr('Mã (B01, P02…)'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: nameCtrl,
                  decoration: InputDecoration(
                    labelText: tr('Tên hiển thị'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: capacityCtrl,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: tr('Sức chứa (số khách)'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: rateCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [PosVndThousandsFormatter()],
                  decoration: InputDecoration(
                    labelText: tr('Giá giờ mặc định (bi-a / karaoke)'),
                    hintText: tr('Khi SP theo giờ chưa có giá'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String?>(
                  value: defaultServiceProductId,
                  decoration: InputDecoration(
                    labelText: _resText('SP tính giờ khi mở bàn', of: existing),
                    hintText: tr('Ghi đè SP mặc định cửa hàng'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem<String?>(
                      value: null,
                      child: Text(tr('— Dùng mặc định cửa hàng —')),
                    ),
                    if (keptServiceProductLabel != null)
                      DropdownMenuItem<String?>(
                        value: originalServiceProductId,
                        child: Text(keptServiceProductLabel,
                            overflow: TextOverflow.ellipsis),
                      ),
                    ...timedProducts.map(
                      (p) => DropdownMenuItem<String?>(
                        value: p.id,
                        child: Text(p.name, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ],
                  onChanged: (v) =>
                      setLocal(() => defaultServiceProductId = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Đang hoạt động')),
                  value: isActive,
                  onChanged: (v) => setLocal(() => isActive = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Huỷ'))),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr(isEdit ? 'Lưu' : 'Thêm'))),
          ],
        ),
      ),
    );
    if (ok != true) return;
    final code = codeCtrl.text.trim();
    final name = nameCtrl.text.trim().isEmpty ? code : nameCtrl.text.trim();
    if (code.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Thiếu mã',
        message: _resText('Nhập mã bàn'),
      );
      return;
    }
    capacity = int.tryParse(capacityCtrl.text.trim()) ?? capacity;
    if (capacity < 1) capacity = 1;
    // Ô có dấu ngăn nghìn («50.000») — double.tryParse đọc thành 50.
    final rateText = rateCtrl.text.trim();
    final double? rate =
        rateText.isEmpty ? null : PosVndThousandsFormatter.parse(rateText);

    final body = <String, dynamic>{
      'areaId': areaId,
      'code': code,
      'name': name,
      'resourceKind': kind.apiValue,
      'capacity': capacity,
      'sortOrder': existing?.sortOrder ?? _resources.length,
      'isActive': isActive,
      'defaultHourlyRate': (rate != null && rate > 0) ? rate : null,
      // Sửa bàn: chỉ gửi khi đổi SP — thiếu khóa thì máy chủ giữ SP đang lưu.
      if (!isEdit || defaultServiceProductId != originalServiceProductId)
        'defaultServiceProductId': defaultServiceProductId,
      if (existing?.layoutX != null) 'layoutX': existing!.layoutX,
      if (existing?.layoutY != null) 'layoutY': existing!.layoutY,
      'layoutW': existing?.layoutW ?? 120,
      'layoutH': existing?.layoutH ?? 100,
    };

    final res = isEdit
        ? await _api.updatePosServiceResource(existing.id, body)
        : await _api.createPosServiceResource(body);
    if (!mounted) return;
    final updated = (res['data'] is Map)
        ? ((res['data']['updated'] ?? res['data']['Updated']) as num?)?.toInt()
        : null;
    if (res['isSuccess'] == true && (updated == null || updated > 0)) {
      NotificationOverlayManager().showSuccess(
        title: isEdit ? 'Đã cập nhật' : 'Đã thêm',
        message: name,
      );
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: _resText(res['message']?.toString() ?? (isEdit ? 'Không sửa được' : 'Không thêm được'), of: existing),
      );
    }
  }

  Future<void> _saveLayoutPositions() async {
    // Bàn 120×100, bước lưới có khoảng cách giữa các ô.
    const tileW = 120.0;
    const tileH = 100.0;
    const gap = 16.0;
    const stepX = tileW + gap;
    const stepY = tileH + gap;
    final items = <Map<String, dynamic>>[];
    // Chỉ gửi bàn có vị trí khác lúc bắt đầu xếp (bàn đã kéo ở mọi khu + bàn chưa có vị trí đang hiện
    // trên canvas) — trước đây gửi vị trí MỌI bàn → ghi đè sơ đồ máy khác vừa xếp.
    final visible = _layoutCanvasIndices();
    for (var i = 0; i < _resources.length; i++) {
      final r = _resources[i];
      final j = visible.indexOf(i);
      if ((r.layoutX == null || r.layoutY == null) && j < 0) continue;
      final base = _layoutBaseline[r.id];
      // Khu khác, không kéo → giữ nguyên (không «nắn lưới» bàn của khu không xem).
      if (j < 0 && base != null && base.x == r.layoutX && base.y == r.layoutY) {
        continue;
      }
      final rawX = r.layoutX ?? ((j % 3) * stepX);
      final rawY = r.layoutY ?? ((j ~/ 3) * stepY);
      final sx = _snapToGrid(rawX, stepX);
      final sy = _snapToGrid(rawY, stepY);
      final changed = base == null ||
          base.x == null ||
          base.y == null ||
          (base.x! - sx).abs() > 0.5 ||
          (base.y! - sy).abs() > 0.5;
      if (!changed) continue;
      items.add({
        'id': r.id,
        'layoutX': sx,
        'layoutY': sy,
        'layoutW': tileW,
        'layoutH': tileH,
      });
      _resources[i] = r.copyWith(
        layoutX: sx,
        layoutY: sy,
        layoutW: tileW,
        layoutH: tileH,
      );
    }
    if (items.isEmpty) {
      // Không kéo bàn nào → thoát chế độ sắp xếp, không gọi máy chủ.
      setState(() {
        _layoutEdit = false;
        _draggingLayout = false;
        _dragIndex = null;
      });
      return;
    }
    final res = await _api.savePosResourceLayout(items);
    if (!mounted) return;
    final saved = (res['data'] is Map)
        ? ((res['data']['saved'] ?? res['data']['Saved']) as num?)?.toInt()
        : null;
    if (res['isSuccess'] == true && (saved == null || saved > 0)) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã lưu sơ đồ',
        message: tr('${saved ?? items.length} ô'),
      );
      setState(() {
        _layoutEdit = false;
        _draggingLayout = false;
        _dragIndex = null;
      });
      await _reload();
    } else {
      NotificationOverlayManager().showError(
        title: 'Lỗi lưu sơ đồ',
        message: _resText(res['message']?.toString() ??
            (saved == 0 ? 'Máy chủ không ghi được vị trí (0 bàn).' : 'Không lưu layout')),
      );
    }
  }

  static double _snapToGrid(double v, double cell) {
    if (cell <= 0) return v;
    return (v / cell).round() * cell;
  }

  /// Vào chế độ sắp xếp: mỗi khu có mặt bằng riêng — đang «Tất cả» thì chọn khu đầu tiên
  /// (trước đây mọi khu vẽ chồng lên một canvas).
  void _startLayoutEdit() {
    setState(() {
      if (_areaFilter == null && _areas.length > 1) {
        final sorted = List<PosServiceAreaDto>.from(_areas)
          ..sort((a, b) {
            final c = a.sortOrder.compareTo(b.sortOrder);
            return c != 0 ? c : a.name.compareTo(b.name);
          });
        _areaFilter = sorted.first.id;
      }
      _layoutBaseline = {
        for (final r in _resources) r.id: (x: r.layoutX, y: r.layoutY),
      };
      _layoutEdit = true;
    });
  }

  /// Chỉ số trong [_resources] của các bàn hiện trên canvas sắp xếp (theo khu đang chọn).
  List<int> _layoutCanvasIndices() {
    final area = _areaFilter;
    return [
      for (var i = 0; i < _resources.length; i++)
        if (area == null || _resources[i].areaId == area) i,
    ];
  }

  /// Ô lưới (cột, hàng) đang có bàn trong một khu — «Tạo nhanh» đặt bàn mới vào ô trống của khu đó.
  Set<(int, int)> _occupiedLayoutCells(String areaId, double stepX, double stepY) {
    final cells = <(int, int)>{};
    var j = 0;
    for (final r in _resources) {
      if (r.areaId != areaId) continue;
      // Bàn chưa có vị trí: canvas vẽ theo thứ tự trong khu, 3 cột.
      final x = r.layoutX ?? ((j % 3) * stepX);
      final y = r.layoutY ?? ((j ~/ 3) * stepY);
      j++;
      cells.add(((x / stepX).round(), (y / stepY).round()));
    }
    return cells;
  }

  bool _tableInUse(PosServiceResourceDto r) {
    if (_isWaitingTable(r)) return false;
    return r.isOccupied ||
        r.isActivelyOpen ||
        (r.isParked && r.lineCount > 0);
  }

  static const _waitingTileBg = SboxColors.posApp ? SboxColors.brand500 : Color.fromRGBO(32, 178, 170, 1);
  static const _waitingTileBorder = SboxColors.posApp ? SboxColors.brand600 : Color.fromRGBO(26, 150, 144, 1);
  static const _waitingTileAccent = Colors.white;

  Color _tileBg(PosServiceResourceDto r) {
    // Tạm tính: cam đậm dễ nhận (ưu tiên trước Occupied).
    if (r.billRequested || r.isBillRequested) return const Color(0xFFFFCC80);
    if (r.showReservedOnFloor) return (SboxColors.posApp ? SboxColors.page : Color(0xFFE0F2FE));
    if (r.isPaused) return SboxColors.warningSoft;
    // Máy khác đang sửa — đỏ nhạt.
    if (r.isActivelyOpen && r.isLockedByOtherDevice(_deviceId)) {
      return SboxColors.dangerSoft;
    }
    // Bàn chờ khách — xám nhạt.
    if (_isWaitingTable(r)) return _waitingTileBg;
    // Bàn đang dùng / chọn món — xanh Edge.
    if (_tableInUse(r)) return PosTheme.edgeBlueLight;
    return Colors.white;
  }

  Color _tileBorder(PosServiceResourceDto r) {
    if (r.billRequested || r.isBillRequested) return const Color(0xFFEA580C);
    if (r.showReservedOnFloor) return (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7));
    if (r.isPaused) return SboxColors.warning;
    if (r.isActivelyOpen && r.isLockedByOtherDevice(_deviceId)) {
      return SboxColors.danger;
    }
    if (_isWaitingTable(r)) return _waitingTileBorder;
    if (_tableInUse(r)) return SboxColors.posApp ? SboxColors.brand200 : PosTheme.edgeBlue;
    return SboxColors.slate300;
  }

  // Trạng thái "Tạm tính"/"Máy khác" thể hiện bằng màu nền + icon giữa ô,
  // không gắn chip chữ cạnh tên bàn.

  bool _isWaitingTable(PosServiceResourceDto r) =>
      r.isHolding && r.lineCount <= 0 && !r.hasReservation;

  Color _tileAccent(PosServiceResourceDto r) {
    if (r.isLockedByOtherDevice(_deviceId)) return SboxColors.dangerText;
    if (r.billRequested || r.isBillRequested) return const Color(0xFFEA580C);
    if (r.showReservedOnFloor) return (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7));
    if (r.isPaused) return SboxColors.warning;
    if (_isWaitingTable(r)) return _waitingTileAccent;
    if (_tableInUse(r)) return PosTheme.edgeBlue;
    return PosTheme.textSecondary;
  }

  Widget _tileMiniRow({
    required IconData icon,
    required String text,
    required Color color,
    double iconSize = 14,
    double fontSize = 11,
    FontWeight fontWeight = FontWeight.w600,
    bool shrink = false,
  }) {
    final label = Text(
      tr(text),
      maxLines: 1,
      overflow: shrink ? null : TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: fontWeight,
        color: color,
        height: 1.1,
      ),
    );
    return Row(
      children: [
        Icon(icon, size: iconSize, color: color),
        const SizedBox(width: 3),
        Expanded(
          // Số tiền: thu nhỏ cho đủ chữ số — «28.484.00…» đọc thành số khác.
          child: shrink
              ? FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: label)
              : label,
        ),
      ],
    );
  }

  Widget _buildTileCenter(PosServiceResourceDto r, Color accent) {
    if (r.isFree) {
      return Center(
        child: Text(tr('Trống'),
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: accent.withValues(alpha: 0.85),
          ),
        ),
      );
    }

    if (r.showReservedOnFloor) {
      final customer = (r.reservationCustomerName ?? '').trim();
      return LayoutBuilder(
        builder: (_, box) => Center(
          // Ô thấp (điện thoại 360px): bỏ biểu tượng ghế — nhãn «ĐẶT» đã nói đủ; vẫn thiếu chỗ thì thu nhỏ cả cụm.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(
              width: box.maxWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!r.hasReservation || box.maxHeight >= 74) ...[
                    Icon(Icons.event_seat_outlined, size: 22, color: accent),
                    const SizedBox(height: 4),
                  ],
                  if (customer.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Text(
                        customer,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                  Text(
                    _tileReservedMeta(r, wide: box.maxWidth >= 120) ??
                        posResourceText('Đặt bàn — không mở khách vãng lai',
                            posBookingNoun(_sellProfile, noun: _nounOf(r))),
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: accent.withValues(alpha: customer.isEmpty ? 1 : 0.9),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (_isWaitingTable(r)) {
      final guests = r.guestCount > 0 ? '${r.guestCount}' : '–';
      final missingTimed = _warnMissingTimed(r);
      return Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.person_outline, size: 18, color: accent),
                const SizedBox(height: 2),
                Text(
                  tr(guests),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(missingTimed ? tr('Thiếu SP giờ') : posWaitingLabel(_nounOf(r)),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: missingTimed ? const Color(0xFFC2410C) : accent,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Icon(
              missingTimed
                  ? Icons.timer_off_outlined
                  : _kindIcon(r.resourceKind),
              size: 26,
              color: (missingTimed ? const Color(0xFFC2410C) : accent)
                  .withValues(alpha: 0.75),
            ),
          ),
        ],
      );
    }

    if (r.isBillingLocked) {
      final t = r.billingLockedAt!.toLocal();
      const c = SboxColors.violet;
      return Center(
        child: FittedBox(fit: BoxFit.scaleDown, child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.lock_clock, size: 22, color: c),
            const SizedBox(height: 2),
            Text(
              tr('Chốt ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: c),
            ),
            if (r.elapsedLabel.isNotEmpty)
              Text(trDuration(r.elapsedLabel), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: c)),
          ],
        )),
      );
    }

    if (r.isPaused) {
      return Center(
        child: FittedBox(fit: BoxFit.scaleDown, child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.pause_circle_outline, size: 22, color: accent),
            const SizedBox(height: 2),
            Text(tr('Tạm dừng'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: accent)),
          ],
        )),
      );
    }

    if (r.isActivelyOpen && r.isLockedByOtherDevice(_deviceId)) {
      return Center(
        child: FittedBox(fit: BoxFit.scaleDown, child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.phonelink_lock, size: 22, color: accent),
            const SizedBox(height: 2),
            Text(tr('Máy khác'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: accent)),
          ],
        )),
      );
    }

    // Gói giờ: đếm ngược / quá giờ (màu vàng khi sắp hết, đỏ khi hết).
    if (r.timerEndsAt != null && r.isActivelyOpen) {
      // Ô tự đếm mỗi giây — không setState cả sơ đồ mỗi giây.
      return _FloorCountdown(
        endsAt: r.timerEndsAt!,
        alertBeforeMinutes: r.timerAlertBeforeMinutes,
      );
    }
    final time = r.elapsedLabel.isNotEmpty ? trDuration(r.elapsedLabel) : '--';
    // Thêm dòng «n bếp» thì phần giữa thấp lại — thu nhỏ đồng hồ thay vì đè lên dòng tiền.
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.schedule_rounded, size: 18, color: accent),
          const SizedBox(height: 2),
          Text(
            tr(time),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: accent,
              height: 1,
            ),
          ),
        ],
        ),
      ),
    );
  }

  double _floorTileAspectRatio(double tileW, {bool compact = false}) {
    // Ô hẹp (phone / nhiều cột): cân đối hơn.
    if (compact || tileW < 110) {
      if (tileW < 100) return 0.86;
      if (tileW < 120) return 0.90;
      return 0.94;
    }
    // Ô rộng: cao hơn một chút để vừa tên · tiền · khách.
    if (tileW < 140) return 0.80;
    return 0.86;
  }

  /// Số cột lưới bàn theo bề rộng **ô chứa** (pane trái tablet ≠ full screen).
  /// Không dùng breakpoint 768 — pane F&B thường 500–700px vẫn đủ 4–6 cột.
  int _floorGridColumns(double usable, {double gap = 8}) {
    if (usable < 300) return 2;
    if (usable < 380) return 3;
    // Mục tiêu ô ~130–150px → pane trái tablet 10" ~5 cột, full ~7–8. Ô 104px làm «Phòng QA 1»
    // xuống 2 dòng, ô trông chật dù pane còn thừa chỗ.
    const minTile = 128.0;
    return ((usable + gap) / (minTile + gap)).floor().clamp(3, 8);
  }

  /// Số khách, món gọi trước, tiền cọc. Giờ đến đã ở nhãn «ĐẶT 18:30», tên khách có dòng riêng: ghi lại nữa thì ô điện
  /// thoại hết chỗ, tiền cọc bị cắt. [wide]: ô đủ rộng thì thêm «Đang chờ» khi đã tới giờ (ô hẹp chỉ báo bằng màu nhãn).
  String? _tileReservedMeta(PosServiceResourceDto r, {required bool wide}) {
    if (!r.hasReservation) return null;
    final parts = [
      if (wide && _reservationArrivalLocal(r) != null && !_reservationIsUpcoming(r)) tr('Đang chờ'),
      if (r.reservationGuestCount > 0) tr('${r.reservationGuestCount} khách'),
      if (r.reservationPreOrderCount > 0) tr('${r.reservationPreOrderCount} món'),
      if (r.reservationDepositPaid > 0) tr('Cọc ${_moneyFmt.format(r.reservationDepositPaid)}'),
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  DateTime? _reservationArrivalLocal(PosServiceResourceDto r) {
    final at = r.reservationReservedAt?.toLocal();
    if (at != null) return at;
    return r.reservationReservedUntil?.toLocal();
  }

  String _reservationTimeLabel(PosServiceResourceDto r) {
    final start = r.reservationReservedAt?.toLocal();
    final end = r.reservationReservedUntil?.toLocal();
    if (start != null &&
        end != null &&
        end.isAfter(start.add(const Duration(minutes: 1)))) {
      return '${DateFormat('HH:mm').format(start)}–${DateFormat('HH:mm').format(end)}';
    }
    final arrival = _reservationArrivalLocal(r);
    if (arrival == null) return '';
    // Khách đến hôm khác → ghi kèm ngày (tránh hiểu nhầm là hôm nay).
    return DateUtils.isSameDay(arrival, DateTime.now())
        ? DateFormat('HH:mm').format(arrival)
        : DateFormat('dd/MM HH:mm').format(arrival);
  }

  bool _reservationIsUpcoming(PosServiceResourceDto r) {
    final arrival = _reservationArrivalLocal(r);
    if (arrival == null) return false;
    return arrival.isAfter(DateTime.now().add(const Duration(minutes: 15)));
  }

  Widget _reservedTableBadge(PosServiceResourceDto r) {
    final time = _reservationTimeLabel(r);
    final label = time.isNotEmpty ? 'ĐẶT $time' : 'ĐẶT';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: _reservationIsUpcoming(r)
            ? const Color(0xFFEA580C)
            : (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        tr(label),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 9,
          fontWeight: FontWeight.w700,
          height: 1.1,
        ),
      ),
    );
  }

  int get _reservedTableCount =>
      _resources.where((r) => r.hasReservation).length;

  Color _tileNameColor(PosServiceResourceDto r) {
    if (r.isActivelyOpen && r.isLockedByOtherDevice(_deviceId)) {
      return SboxColors.dangerText;
    }
    if (r.billRequested || r.isBillRequested) return const Color(0xFF9A3412);
    if (_isWaitingTable(r)) return _waitingTileAccent;
    if (_tableInUse(r)) return PosTheme.edgeBlue;
    if (r.isParked) return SboxColors.slate600;
    return PosTheme.textPrimary;
  }

  /// Tổng tạm tính các bàn đang dùng / holding / đã xin tạm tính.
  double get _activeTablesSubtotal {
    var s = 0.0;
    for (final r in _resources) {
      if (r.isOccupied ||
          r.isHolding ||
          r.billRequested ||
          r.isBillRequested) {
        s += r.subtotal;
      }
    }
    return s;
  }

  int get _activeTableCount {
    var n = 0;
    for (final r in _resources) {
      if (r.isOccupied ||
          r.isHolding ||
          r.billRequested ||
          r.isBillRequested) {
        n++;
      }
    }
    return n;
  }

  bool _resourceMatchesSearch(PosServiceResourceDto r) {
    final q = widget.searchQuery.trim().toLowerCase();
    if (q.isEmpty) return true;
    return r.name.toLowerCase().contains(q) ||
        r.code.toLowerCase().contains(q) ||
        r.areaName.toLowerCase().contains(q);
  }

  List<PosServiceResourceDto> get _searchFilteredResources {
    Iterable<PosServiceResourceDto> list = _resources;
    final area = _areaFilter;
    if (area != null) list = list.where((r) => r.areaId == area);
    return list.where(_resourceMatchesSearch).toList();
  }

  /// Quét mã / gõ mã bàn → mở bàn khớp chính xác (code hoặc tên).
  bool tryOpenByCode(String raw) {
    final code = raw.trim().toLowerCase();
    if (code.isEmpty) return false;
    final exact = _resources
        .where((r) =>
            r.code.toLowerCase() == code || r.name.toLowerCase() == code)
        .toList();
    final hit = exact.length == 1
        ? exact.first
        : _searchFilteredResources.length == 1
            ? _searchFilteredResources.first
            : null;
    if (hit == null) return false;
    unawaited(_openResource(hit));
    return true;
  }

  /// Bán hàng / xem: lưới theo bề rộng pane (tablet ≥4–6 cột khi đủ chỗ).
  /// Chỉ khi sắp xếp (_layoutEdit) mới dùng canvas kéo thả.
  List<PosServiceResourceDto> get _resourcesByFloorOrder {
    final list = List<PosServiceResourceDto>.from(_searchFilteredResources);
    list.sort((a, b) {
      final ay = a.layoutY ?? (a.sortOrder * 1000.0);
      final by = b.layoutY ?? (b.sortOrder * 1000.0);
      final cy = ay.compareTo(by);
      if (cy != 0) return cy;
      final ax = a.layoutX ?? (a.sortOrder * 10.0);
      final bx = b.layoutX ?? (b.sortOrder * 10.0);
      final cx = ax.compareTo(bx);
      if (cx != 0) return cx;
      final cs = a.sortOrder.compareTo(b.sortOrder);
      if (cs != 0) return cs;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  /// Số cột theo bề rộng ô chứa. Khi lọc «Tất cả»: chia nhóm theo khu vực.
  Widget _buildSellFloorGrid() {
    if (_areaFilter == null && _areas.isNotEmpty) {
      return _buildGroupedFloorList();
    }
    final list = _resourcesByFloorOrder;
    // Lọc khu chưa có bàn (hoặc tìm không ra) — trước là màn trắng, tưởng app treo.
    if (list.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _resText('Không có bàn nào ở đây.\nChọn «Tất cả» hoặc khu khác.'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: PosTheme.textSecondary),
          ),
        ),
      );
    }
    return _buildFlatFloorGrid(list);
  }

  Widget _buildGroupedFloorList() {
    final areas = List<PosServiceAreaDto>.from(_areas)
      ..sort((a, b) {
        final c = a.sortOrder.compareTo(b.sortOrder);
        if (c != 0) return c;
        return a.name.compareTo(b.name);
      });
    final byArea = <String, List<PosServiceResourceDto>>{};
    for (final r in _searchFilteredResources) {
      byArea.putIfAbsent(r.areaId, () => []).add(r);
    }
    for (final list in byArea.values) {
      list.sort((a, b) {
        final cs = a.sortOrder.compareTo(b.sortOrder);
        if (cs != 0) return cs;
        return a.name.compareTo(b.name);
      });
    }
    // Khu không còn trong danh sách areas (hiếm) — vẫn hiện cuối.
    final orphanIds = byArea.keys
        .where((id) => areas.every((a) => a.id != id))
        .toList();

    return ListView(
      // Chế độ thiết lập: chừa chỗ cho nút nổi «Thêm / Tạo nhanh» ở góc dưới phải.
      padding: EdgeInsets.fromLTRB(10, 4, 10, widget.manageMode ? 140 : 24),
      children: [
        for (final a in areas) ...[
          if ((byArea[a.id] ?? const []).isNotEmpty) ...[
            _buildAreaSectionHeader(a.name, byArea[a.id]!),
            _buildFloorGridSliver(byArea[a.id]!),
          ],
        ],
        for (final oid in orphanIds) ...[
          _buildAreaSectionHeader(
            byArea[oid]!.first.areaName.isNotEmpty
                ? byArea[oid]!.first.areaName
                : tr('Khác'),
            byArea[oid]!,
          ),
          _buildFloorGridSliver(byArea[oid]!),
        ],
      ],
    );
  }

  /// Header khu khi xem «Tất cả»: tên · tổng tạm tính · bàn mở/tổng khu.
  Widget _buildAreaSectionHeader(
      String name, List<PosServiceResourceDto> tables) {
    var open = 0;
    var money = 0.0;
    for (final r in tables) {
      if (r.isOccupied ||
          r.isHolding ||
          r.billRequested ||
          r.isBillRequested) {
        open++;
        money += r.subtotal;
      }
    }
    final total = tables.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 12, 2, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              name,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: PosTheme.textPrimary,
              ),
            ),
          ),
          Text(tr('${_moneyFmt.format(money)} đ · $open/$total ${posStoreResourceNoun(_sellProfile, tables)}'),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: PosTheme.kiotBlue,
            ),
          ),
        ],
      ),
    );
  }

  /// Lưới cố định chiều cao theo số hàng — dùng trong ListView nhóm khu.
  Widget _buildFloorGridSliver(List<PosServiceResourceDto> items) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        const gap = 8.0;
        final usable = w.clamp(200.0, 4000.0);
        final cols = _floorGridColumns(usable, gap: gap);
        final tileW = (usable - gap * (cols - 1)) / cols;
        final ratio = _floorTileAspectRatio(tileW, compact: cols >= 5);
        final tileH = tileW / ratio;
        final rows = (items.length / cols).ceil().clamp(1, 9999);
        final gridH = rows * tileH + (rows - 1) * gap;

        return SizedBox(
          height: gridH,
          child: GridView.builder(
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              mainAxisSpacing: gap,
              crossAxisSpacing: gap,
              childAspectRatio: ratio,
            ),
            itemCount: items.length,
            itemBuilder: (_, i) => _buildTile(items[i]),
          ),
        );
      },
    );
  }

  Widget _buildFlatFloorGrid(List<PosServiceResourceDto> items) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        const gap = 8.0;
        const pad = 8.0;
        final usable = (w - pad * 2).clamp(200.0, 4000.0);
        final cols = _floorGridColumns(usable, gap: gap);
        final tileW = (usable - gap * (cols - 1)) / cols;
        final ratio = _floorTileAspectRatio(tileW, compact: cols >= 5);

        return GridView.builder(
          padding: const EdgeInsets.fromLTRB(pad, 4, pad, 24),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            mainAxisSpacing: gap,
            crossAxisSpacing: gap,
            childAspectRatio: ratio,
          ),
          itemCount: items.length,
          itemBuilder: (_, i) => _buildTile(items[i]),
        );
      },
    );
  }

  bool _canOpenKds(BuildContext context) {
    final perm = context.watch<PermissionProvider>();
    final user = context.watch<AuthProvider>().user;
    return PermissionNavigation.canAccessModule(
      'PosKds',
      allowedModules: user?.allowedModules,
      perm: perm,
      role: user?.role,
    );
  }

  @override
  Widget build(BuildContext context) {
    // Đồng bộ tổng tạm tính lên top bar màn bán (embedded).
    _notifyActiveTotals();
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _error != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr(_error!), textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(
                        onPressed: _reload, child: Text(tr('Thử lại'))),
                  ],
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Thanh nhóm / khu vực — kéo ngang khi nhiều nhóm.
                  Material(
                    color: Colors.white,
                    child: PosHScrollChipRow(
                      height: 56,
                      trailing: widget.manageMode
                          ? Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ActionChip(
                                    avatar: const Icon(Icons.tune, size: 18),
                                    label: Text(tr('Sắp nhóm'),
                                        style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13)),
                                    onPressed: () =>
                                        unawaited(_manageAreas()),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 4, vertical: 4),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                ],
                              ),
                            )
                          : null,
                      children: [
                        _AreaChip(
                          label: 'Tất cả',
                          selected: _areaFilter == null,
                          onTap: () {
                            if (_areaFilter == null) return;
                            setState(() => _areaFilter = null);
                          },
                        ),
                        // Khu dùng chung cả cửa hàng: đang ở một chi nhánh thì bỏ khu chỉ có bàn của chi nhánh khác
                        // (bấm vào trống trơn). Màn quản lý vẫn hiện đủ để thêm bàn.
                        ..._areas
                            .where((a) =>
                                widget.manageMode ||
                                !BranchSession.instance.showSwitcher ||
                                _areaFilter == a.id ||
                                _resources.any((r) => r.areaId == a.id))
                            .map((a) => _AreaChip(
                              label: a.name,
                              selected: _areaFilter == a.id,
                              onTap: () {
                                if (_areaFilter == a.id) return;
                                setState(() => _areaFilter = a.id);
                              },
                              onLongPress: widget.manageMode
                                  ? () => unawaited(
                                      _showAreaEditor(existing: a))
                                  : null,
                            )),
                      ],
                    ),
                  ),
                  if (!widget.manageMode && _tablesHeldByMe.isNotEmpty)
                    Material(
                      color: SboxColors.successSoft,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                        child: Row(
                          children: [
                            const Icon(Icons.lock_outline,
                                size: 16, color: SboxColors.successText),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(tr('Máy này đang giữ: ${_tablesHeldByMe.map((e) => e.name).join(', ')}'),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: SboxColors.successText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  // Chú thích màu — quản lý đầy đủ; bán hàng chỉ nhắc khi có bàn đặt.
                  // Chú thích màu + hướng dẫn (ⓘ) chung 1 hàng — không thêm dòng chữ nhỏ bên dưới.
                  if (widget.manageMode)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
                      child: Row(children: [
                        const Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Row(children: [
                              _LegendDot(color: SboxColors.slate300, label: 'Trống'),
                              SizedBox(width: 10),
                              _LegendDot(color: PosTheme.kiotBlue, label: 'Đang dùng'),
                              SizedBox(width: 10),
                              _LegendDot(color: Color(0xFFEA580C), label: 'Tạm tính', meaning: 'Phiếu tạm tính'),
                              SizedBox(width: 10),
                              _LegendDot(color: SboxColors.slate400, label: 'Chưa gọi'),
                              SizedBox(width: 10),
                              _LegendDot(color: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)), label: 'Đã đặt'),
                            ]),
                          ),
                        ),
                        if (!_layoutEdit)
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            tooltip: tr('Hướng dẫn'),
                            icon: const Icon(Icons.info_outline_rounded, size: 20, color: SboxColors.slate500),
                            onPressed: () => showDialog<void>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: Text(_resText('Quản lý bàn')),
                                content: Text(_resText('• Chạm vào bàn để sửa hoặc xóa.\n'
                                    '• Giữ lâu tên nhóm để đổi tên.\n'
                                    '• «Sắp nhóm» để kéo đổi thứ tự nhóm.\n'
                                    '• «Tạo nhanh» để thêm nhiều bàn một lần.')),
                                actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đã hiểu')))],
                              ),
                            ),
                          ),
                      ]),
                    )
                  else if (_reservedTableCount > 0)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                      child: Row(
                        children: [
                          const _LegendDot(
                              color: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)), label: 'Đã đặt'),
                          const SizedBox(width: 8),
                          const _LegendDot(
                              color: Color(0xFFEA580C),
                              label: 'Sắp đến'),
                          const Spacer(),
                          Text(
                            _resText('$_reservedTableCount bàn đặt'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_layoutEdit)
                    Padding(
                      padding: EdgeInsets.fromLTRB(12, 0, 12, 4),
                      child: Text(_resText('Kéo bàn — thả ra dính ô (cách nhau 16px), rồi Lưu.'),
                        style: TextStyle(
                            fontSize: 12, color: PosTheme.textSecondary),
                      ),
                    ),
                  Expanded(
                    child: _resources.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    _resText(widget.manageMode
                                        ? 'Chưa có bàn.\nDùng «Tạo bàn nhanh» hoặc thêm từng bàn.'
                                        : 'Chưa có bàn.\nVào Thiết lập SBOX › Sơ đồ bàn / ghế / phòng để thêm.'),
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                        color: PosTheme.textSecondary),
                                  ),
                                  if (widget.manageMode) ...[
                                    const SizedBox(height: 16),
                                    FilledButton.icon(
                                      onPressed: () =>
                                          unawaited(_showQuickCreateTables()),
                                      icon: const Icon(Icons.playlist_add),
                                      label: Text(_resText('Tạo bàn nhanh')),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        // Bán hàng + xem quản lý: lưới theo bề rộng pane.
                        // Chỉ chế độ sắp xếp mới dùng canvas kéo.
                        : _layoutEdit
                            ? _buildLayoutCanvas(editable: true)
                            : _buildSellFloorGrid(),
                  ),
                ],
              );

    final fab = _manageFab();
    if (widget.embedded && !widget.showAppBar) {
      return ColoredBox(
        color: PosTheme.background,
        child: fab == null
            ? body
            : Stack(children: [
                Positioned.fill(child: body),
                Positioned(right: 16, bottom: 16, child: fab),
              ]),
      );
    }

    final activeTotal = _activeTablesSubtotal;
    final totalLabel = _resources.isNotEmpty
        ? 'Tổng: ${_moneyFmt.format(activeTotal)} đ'
        : null;

    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: widget.showAppBar
          ? AppBar(
              // Bán hàng: chỉ tổng tạm tính (không hiện số bàn).
              title: widget.manageMode
                  ? Text(_resText('Quản lý bàn'))
                  : totalLabel != null
                      ? Text(
                          tr(totalLabel),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: SboxColors.isBoss ? SboxColors.onBar : PosTheme.kiotBlue,
                          ),
                        )
                      : const SizedBox.shrink(),
              backgroundColor: SboxColors.appBarBg(Colors.white),
              foregroundColor: SboxColors.appBarFg(SboxColors.text),
              elevation: 0.5,
              leading: widget.onHome != null
                  ? IconButton(
                      tooltip: tr('Về trang chủ'),
                      icon: const Icon(Icons.home_outlined),
                      onPressed: widget.onHome,
                    )
                  : null,
              actions: [
                if (_sellProfile.usesKitchenNotify && _canOpenKds(context))
                  IconButton(
                    tooltip: tr('Màn hình bếp (KDS)'),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const PosKdsScreen()),
                      );
                    },
                    icon: const Icon(Icons.kitchen_outlined),
                  ),
                if (widget.manageMode) ...[
                  if (_sellProfile.usesKitchenNotify)
                  IconButton(
                    tooltip: tr('Phiếu hủy bếp'),
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const PosKitchenVoidListScreen(),
                        ),
                      );
                    },
                    icon: const Icon(Icons.cancel_presentation_outlined),
                  ),
                  IconButton(
                    tooltip: tr(_layoutEdit ? 'Lưu vị trí' : 'Sắp xếp sơ đồ'),
                    onPressed: () async {
                      if (_layoutEdit) {
                        await _saveLayoutPositions();
                      } else {
                        _startLayoutEdit();
                      }
                    },
                    icon: Icon(_layoutEdit
                        ? Icons.save_outlined
                        : Icons.dashboard_customize_outlined),
                  ),
                  IconButton(
                    tooltip: tr('Quản lý nhóm'),
                    onPressed: () => unawaited(_manageAreas()),
                    icon: const Icon(Icons.layers_outlined),
                  ),
                ],
                IconButton(
                  tooltip: tr(_bookingChipLabel),
                  onPressed: () => unawaited(_openAppointmentCalendar()),
                  icon: const Icon(Icons.calendar_month_outlined),
                ),
              ],
            )
          : null,
      floatingActionButton: fab,
      body: body,
    );
  }

  /// Thiết lập sơ đồ: nút nổi góc dưới phải — «Tạo nhanh» (nhiều bàn) phía trên, «Thêm bàn» (từng bàn) chính.
  Widget? _manageFab() {
    if (!widget.manageMode || _layoutEdit || _loading || _error != null) return null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        SboxFabExtended(
          heroTag: 'pos_floor_quick_create',
          onPressed: () => unawaited(_showQuickCreateTables()),
          backgroundColor: Colors.white,
          foregroundColor: PosTheme.kiotBlue,
          elevation: 3,
          icon: const Icon(Icons.playlist_add),
          label: Text(_resText('Tạo bàn nhanh')),
        ),
        const SizedBox(height: 12),
        SboxFabExtended(
          heroTag: 'pos_floor_add_one',
          onPressed: () => unawaited(_addResource()),
          icon: const Icon(Icons.add),
          label: Text(_resText('Thêm bàn')),
        ),
      ],
    );
  }

  Widget _buildLayoutCanvas({required bool editable}) {
    // Bàn 120×100, cách nhau 16px (bước lưới 136×116).
    const tileW = 120.0;
    const tileH = 100.0;
    const gap = 16.0;
    const stepX = tileW + gap;
    const stepY = tileH + gap;
    // Mỗi khu một mặt bằng; canvas tối thiểu 8×10 ô, nới thêm khi bàn nằm xa hơn (trước đây cố định
    // 8×10 → bàn ngoài khung không kéo / không thấy được).
    final visible = _layoutCanvasIndices();
    final positions = <int, ({double x, double y})>{};
    var maxCol = 0;
    var maxRow = 0;
    for (var j = 0; j < visible.length; j++) {
      final i = visible[j];
      final r = _resources[i];
      final rawX = r.layoutX ?? ((j % 3) * stepX);
      final rawY = r.layoutY ?? ((j ~/ 3) * stepY);
      // Snap khi hiển thị — bàn cũ sát nhau sẽ tách đúng khoảng gap.
      final x = editable ? _snapToGrid(rawX, stepX) : rawX;
      final y = editable ? _snapToGrid(rawY, stepY) : rawY;
      positions[i] = (x: x, y: y);
      maxCol = math.max(maxCol, (x / stepX).ceil());
      maxRow = math.max(maxRow, (y / stepY).ceil());
    }
    final cols = math.max(8, maxCol + (editable ? 2 : 1));
    final rows = math.max(10, maxRow + (editable ? 2 : 1));
    final maxX = cols * stepX;
    final maxY = rows * stepY;

    void endDrag(int i) {
      final cur = _resources[i];
      final pos = positions[i]!;
      final sx =
          _snapToGrid(cur.layoutX ?? pos.x, stepX).clamp(0.0, maxX - tileW);
      final sy =
          _snapToGrid(cur.layoutY ?? pos.y, stepY).clamp(0.0, maxY - tileH);
      _resources[i] = cur.copyWith(
        layoutX: sx,
        layoutY: sy,
        layoutW: tileW,
        layoutH: tileH,
      );
      _draggingLayout = false;
      _dragIndex = null;
      _dragPointer = null;
    }

    final canvas = SizedBox(
      width: maxX,
      height: maxY,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _FloorGridPainter(
                cellW: stepX,
                cellH: stepY,
                tileW: tileW,
                tileH: tileH,
                show: editable,
              ),
            ),
          ),
          ...visible.map((i) {
            final r = _resources[i];
            final pos = positions[i]!;
            final tile = editable
                ? Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) {
                      if (_dragPointer != null) return;
                      _dragPointer = e.pointer;
                      _dragIndex = i;
                      _draggingLayout = true;
                      final cur = _resources[i];
                      if (cur.layoutX == null || cur.layoutY == null) {
                        _resources[i] = cur.copyWith(
                          layoutX: pos.x,
                          layoutY: pos.y,
                          layoutW: tileW,
                          layoutH: tileH,
                        );
                      }
                      setState(() {});
                    },
                    onPointerMove: (e) {
                      if (_dragPointer != e.pointer || _dragIndex != i) return;
                      setState(() {
                        final cur = _resources[i];
                        final cx = cur.layoutX ?? pos.x;
                        final cy = cur.layoutY ?? pos.y;
                        _resources[i] = cur.copyWith(
                          layoutX: (cx + e.delta.dx).clamp(0.0, maxX - tileW),
                          layoutY: (cy + e.delta.dy).clamp(0.0, maxY - tileH),
                          layoutW: tileW,
                          layoutH: tileH,
                        );
                      });
                    },
                    onPointerUp: (e) {
                      if (_dragPointer != e.pointer) return;
                      setState(() => endDrag(i));
                    },
                    onPointerCancel: (e) {
                      if (_dragPointer != e.pointer) return;
                      setState(() => endDrag(i));
                    },
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: PosTheme.kiotBlue, width: 2),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x440070F4),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                      child: _buildTile(r, interactive: false),
                    ),
                  )
                : _buildTile(r);
            return Positioned(
              left: pos.x,
              top: pos.y,
              width: tileW,
              height: tileH,
              child: tile,
            );
          }),
        ],
      ),
    );

    if (editable) {
      return Stack(
        children: [
          ColoredBox(
            color: const Color(0xFFE8EEF5),
            child: InteractiveViewer(
              panEnabled: !_draggingLayout,
              scaleEnabled: false,
              constrained: false,
              boundaryMargin: const EdgeInsets.all(80),
              minScale: 1,
              maxScale: 1,
              child: Padding(
                padding: const EdgeInsets.only(top: 28),
                child: canvas,
              ),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            top: 6,
            child: Text(_resText('Chạm kéo bàn · kéo nền trống để xem thêm · thả ra dính ô'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: PosTheme.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Positioned(
            right: 12,
            bottom: 12,
            child: FilledButton.icon(
              onPressed: _saveLayoutPositions,
              icon: const Icon(Icons.save),
              label: Text(tr('Lưu vị trí')),
            ),
          ),
        ],
      );
    }

    return ColoredBox(
      color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF0F4F8)),
      child: InteractiveViewer(
        constrained: false,
        boundaryMargin: const EdgeInsets.all(48),
        minScale: 0.5,
        maxScale: 1.8,
        child: canvas,
      ),
    );
  }


  IconData _kindIcon(PosResourceKind kind) => switch (kind) {
        PosResourceKind.chair => Icons.chair_outlined,
        PosResourceKind.room => Icons.meeting_room_outlined,
        PosResourceKind.other => Icons.category_outlined,
        PosResourceKind.table => Icons.table_restaurant_outlined,
      };

  Widget _buildTile(PosServiceResourceDto r, {bool interactive = true}) {
    // Bán hàng: chạm/giữ = thao tác bán. Quản lý (không sắp xếp): sửa/xóa.
    final allowSellActions =
        interactive && !_layoutEdit && !widget.manageMode;
    final allowManageActions =
        interactive && !_layoutEdit && widget.manageMode;

    final kindIcon = _kindIcon(r.resourceKind);
    final accent = _tileAccent(r);
    final showMoney = r.subtotal > 0 &&
        !_isWaitingTable(r) &&
        !r.isFree &&
        !r.showReservedOnFloor;
    final showGuestsFooter = !_isWaitingTable(r) && !r.isFree;
    final guestText = r.guestCount > 0 ? '${r.guestCount}' : '–';

    final body = Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
      decoration: BoxDecoration(
        color: _tileBg(r),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _tileBorder(r), width: 1.5),
      ),
      padding: const EdgeInsets.fromLTRB(6, 5, 6, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Chỉ tên bàn — không gắn chip "Tạm tính"/"Máy khác" cạnh tên
          // (đã thể hiện bằng màu nền / icon giữa ô).
          // Ô hẹp (điện thoại, 3 cột ~108px): bỏ biểu tượng để «Bàn 1» nằm trọn một dòng.
          LayoutBuilder(
            builder: (_, header) => Stack(
              alignment: Alignment.centerRight,
              children: [
                Padding(
                  // Tên bàn được lấn vào khoảng trống bên trái nút ⋯ («Phòng QA 1» trước vỡ thành «Phòn / g Q…»); vùng chạm của nút vẫn đủ rộng.
                  padding: EdgeInsets.only(right: allowSellActions ? 24 : 0),
                  child: Row(
                  children: [
                    if (header.maxWidth >= 100) ...[
                      Icon(kindIcon, size: 13, color: _tileBorder(r)),
                      const SizedBox(width: 3),
                    ],
                    Expanded(
                      child: Text(
                        r.name,
                        // 2 dòng: «Phòng QA 1» trên ô ~130px bị cắt thành «Phòng Q…».
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          // 13: tên bàn đọc rõ trên máy POS ngang (12 quá nhỏ so với số tiền / giờ trong ô).
                          fontSize: 13,
                          color: _tileNameColor(r),
                          height: 1.1,
                        ),
                      ),
                    ),
                  ],
                  ),
                ),
                if (allowSellActions)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => unawaited(_showSellTileActions(r)),
                    // Vùng chạm rộng hơn biểu tượng (≈44×26): nút ⋯ là đường vào menu bàn khi bán hàng.
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(22, 4, 4, 4),
                      child: Icon(
                        Icons.more_horiz,
                        size: 18,
                        color: _tileBorder(r).withValues(alpha: 0.85),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Nhãn «ĐẶT 18:30» đứng hàng riêng: chung hàng với tên và nút ⋯ thì ô 108–150px chỉ còn ~20px mỗi bên,
          // tên bàn gãy chữ còn nhãn thành ô trống.
          if (r.hasReservation)
            Container(
              alignment: Alignment.centerLeft,
              // Không có nút ⋯ thì hàng tên thấp hơn, nhãn dính sát tên bàn.
              padding: EdgeInsets.only(top: allowSellActions ? 0 : 4),
              child: FittedBox(fit: BoxFit.scaleDown, child: _reservedTableBadge(r)),
            ),
          Expanded(child: _buildTileCenter(r, accent)),
          if (showMoney) ...[
            const SizedBox(height: 2),
            _tileMiniRow(
              icon: Icons.payments_outlined,
              text: tr(r.draftBillCount > 1
                  ? '${_moneyFmt.format(r.subtotal)} đ · ${r.draftBillCount} HĐ'
                  : '${_moneyFmt.format(r.subtotal)} đ'),
              color: accent,
              iconSize: 13,
              fontSize: 13,
              fontWeight: FontWeight.w800,
              shrink: true,
            ),
          ],
          // «n bếp» chỉ có nghĩa với ngành có bếp — salon / phòng giờ không hiện.
          if (_sellProfile.usesKitchenNotify && r.pendingKitchenCount > 0 && !_isWaitingTable(r)) ...[
            const SizedBox(height: 1),
            _tileMiniRow(
              icon: Icons.soup_kitchen_outlined,
              // «2 bếp» khó hiểu (2 bếp? 2 món đang nấu?) — số này là dòng chưa gửi bếp.
              text: tr('${r.pendingKitchenCount} chưa báo bếp'),
              color: SboxColors.warningText,
              iconSize: 12,
              fontSize: 10,
              shrink: true,
            ),
          ],
          const SizedBox(height: 2),
          Row(
            children: [
              if (showGuestsFooter) ...[
                Icon(Icons.person_outline, size: 12, color: accent.withValues(alpha: 0.85)),
                const SizedBox(width: 2),
                Text(
                  tr(guestText),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ] else
                const Spacer(),
              const Spacer(),
              Text(
                r.code,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 9, color: PosTheme.textSecondary),
              ),
            ],
          ),
        ],
      ),
        ),
        if (r.hasReservation)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: Container(
              height: 3,
              decoration: BoxDecoration(
                color: _reservationIsUpcoming(r)
                    ? const Color(0xFFEA580C)
                    : (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0284C7)),
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(10),
                ),
              ),
            ),
          ),
      ],
    );

    // Sắp xếp: không InkWell. Quản lý: sửa/xóa. Bán hàng: mở bàn / menu.
    if (!allowSellActions && !allowManageActions) {
      return PosStillPicture(child: body);
    }

    return PosStillPicture(
      child: Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: allowManageActions
            ? () => unawaited(_showManageResourceActions(r))
            : () => unawaited(_openResource(r)),
        // Bán hàng: không bắt giữ lâu — giữ lâu rồi nhả = mở bàn như chạm (trước đây bấm chậm tay mở menu
        // thay vì vào bàn). Menu thao tác bàn ở nút ⋯ trên ô.
        onLongPress: allowManageActions
            ? () => unawaited(_showManageResourceActions(r))
            : null,
        child: body,
      ),
    ),
    );
  }

  /// Menu thao tác bàn (⋯ hoặc long-press) — không chỉ dựa vào giữ lâu.
  Future<void> _showSellTileActions(PosServiceResourceDto r) async {
    if (r.isOccupied || r.isHolding) {
      await _showOccupiedActions(r);
    } else if (r.showReservedOnFloor) {
      await _showReservedActions(r);
    } else if (r.isFree) {
      if (_usesAppointmentCalendar) {
        await _openAppointmentCalendar(resourceId: r.id);
      } else {
        await _showReserveDialog(r);
      }
    } else {
      // Parked / Dirty / trạng thái mới: trước đây bấm ⋯ không phản hồi gì
      // (bàn «Tạm tính» xóa hết món thấy rõ trên T2) — vẫn mở menu bàn đang dùng.
      await _showOccupiedActions(r);
    }
  }
}

class _FloorGridPainter extends CustomPainter {
  _FloorGridPainter({
    required this.cellW,
    required this.cellH,
    required this.tileW,
    required this.tileH,
    required this.show,
  });

  final double cellW;
  final double cellH;
  final double tileW;
  final double tileH;
  final bool show;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFE8EEF5),
    );
    if (!show) return;

    final slot = Paint()
      ..color = const Color(0xFFCFD8DC)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    final fill = Paint()..color = const Color(0x33FFFFFF);

    for (double y = 0; y + tileH <= size.height + 0.5; y += cellH) {
      for (double x = 0; x + tileW <= size.width + 0.5; x += cellW) {
        final rect = Rect.fromLTWH(x, y, tileW, tileH);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(8)),
          fill,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(8)),
          slot,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FloorGridPainter old) =>
      old.cellW != cellW ||
      old.cellH != cellH ||
      old.tileW != tileW ||
      old.tileH != tileH ||
      old.show != show;
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label, this.meaning});
  final Color color;
  final String label;

  /// The full phrase to translate when the short [label] has two senses.
  final String? meaning;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.35),
            border: Border.all(color: color),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 4),
        Text(trAs(label, meaning ?? label),
            style: const TextStyle(fontSize: 11.5, color: PosTheme.textSecondary)),
      ],
    );
  }
}

/// Chip nhóm khu vực — to hơn ChoiceChip mặc định để dễ bấm trên máy bán hàng.
class _AreaChip extends StatelessWidget {
  const _AreaChip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final bg = selected ? PosTheme.kiotBlue : SboxColors.slate100;
    final fg = selected ? Colors.white : SboxColors.slate700;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(22),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(22),
        child: Container(
          constraints: const BoxConstraints(minHeight: 42),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          alignment: Alignment.center,
          child: Text(
            tr(label),
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              fontSize: 16,
              height: 1.1,
            ),
          ),
        ),
      ),
    );
  }
}

/// Đồng hồ gói giờ trên ô bàn — tự cập nhật mỗi giây, chỉ dựng lại chính nó.
class _FloorCountdown extends StatefulWidget {
  const _FloorCountdown({required this.endsAt, required this.alertBeforeMinutes});

  final DateTime endsAt;
  final int alertBeforeMinutes;

  @override
  State<_FloorCountdown> createState() => _FloorCountdownState();
}

class _FloorCountdownState extends State<_FloorCountdown> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.endsAt.difference(posServerUtcNow());
    final over = left <= Duration.zero;
    final soon = !over && left <= Duration(minutes: widget.alertBeforeMinutes);
    final c = over ? SboxColors.danger : soon ? SboxColors.warning : SboxColors.success;
    return Center(
      // Ô thấp (điện thoại, thêm nhãn «ĐẶT» hoặc dòng tiền): thu nhỏ, không đè xuống dòng dưới.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(over ? Icons.alarm_on : Icons.timer_outlined, size: 22, color: c),
            const SizedBox(height: 2),
            Text(
              over ? '+${PosPackageTimerCalc.fmt(left)}' : PosPackageTimerCalc.fmt(left),
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: c, height: 1),
            ),
            if (over)
              Text(tr('Hết giờ'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: c)),
          ],
        ),
      ),
    );
  }
}
