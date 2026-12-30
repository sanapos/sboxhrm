import '../../config/sbox_app_variant.dart';
import '../../providers/auth_provider.dart';
import '../../utils/store_role_helper.dart';
import '../../widgets/pos/pos_mobile_widgets.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/pos_sell_industry.dart';
import '../../models/pos_store_printer.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/signalr_service.dart';
import '../../utils/pos_floor_realtime.dart';
import '../../utils/pos_usb_printer.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/pos_kds_alert.dart';
import '../../utils/pos_kds_note.dart';
import '../../utils/pos_kds_press.dart';
import '../../utils/pos_kitchen_direct_connect.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../utils/pos_qr_order_voice.dart';
import '../../utils/pos_resource_words.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/app_fullscreen.dart';
import '../../utils/vietnamese_font.dart';
import '../../utils/navigation_notifier.dart';
import '../../models/hrm.dart' show NotificationType;
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../settings_hub_screen.dart';
import '../../widgets/companion_account_links.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// KDS bếp: món mới = chờ làm. Đang làm → Ra món (in + rời bảng). Hủy: Đồng ý từng món.
class PosKdsScreen extends StatefulWidget {
  const PosKdsScreen({super.key});

  @override
  State<PosKdsScreen> createState() => _PosKdsScreenState();
}

enum _KdsView { dish, table, expo }

/// Cấu hình máy bếp lưu trên máy (hợp đồng với nhóm Thiết bị — ghi khi ghép máy bằng mã).
/// Trạm = id máy in làm trạm (rỗng = mọi món); chi nhánh rỗng = theo chi nhánh đang chọn của phiên.
const kKdsStationPrefKey = 'pos_kds_station_printer_id';
const kKdsBranchPrefKey = 'pos_kds_branch_id';
/// Quán dùng bước Ra món (trạm bấm Làm xong → màn Ra món bấm «Đã mang ra»).
const kKdsExpoStepKey = 'pos_kds_expo_step';
const _kKdsCacheKey = 'pos_kds_ticket_cache_v1';
const _kKdsPlacesKey = 'pos_kds_places_v1';
const _kKdsPendingKey = 'pos_kds_pending_ops_v1';

String? _kdsNonEmpty(String? s) {
  final t = (s ?? '').trim();
  return t.isEmpty ? null : t;
}

class _KdsTone {
  const _KdsTone(this.bg, this.fg);
  final Color bg;
  final Color fg;
}

class _PosKdsScreenState extends State<PosKdsScreen> {
  /// Giao diện sáng / tối — mỗi máy bếp tự chọn (menu ⋯), lưu trên máy.
  bool _dark = false;
  /// Cỡ chữ cả màn bếp (1.0 thường · 1.2 lớn · 1.4 rất lớn) — bếp đứng xa màn.
  double _textScale = 1.0;
  _KdsPalette get _p => _dark ? _KdsPalette.night : _KdsPalette.day;
  Color get _bg => _p.bg;
  Color get _bar => _p.bar;
  Color get _card => _p.card;
  Color get _line => _p.line;
  Color get _ink => _p.ink;
  Color get _muted => _p.muted;
  Color get _chipIdle => _p.chipIdle;
  Color get _blue => _p.blue;
  Color get _blueSoft => _p.blueSoft;
  Color get _orange => _p.orange;
  Color get _orangeSoft => _p.orangeSoft;
  Color get _green => _p.green;
  Color get _greenSoft => _p.greenSoft;
  /// Màu nhấn của màn (logo, BẾP, nút chọn, «Tất cả»): app SBOX KDS cam theo logo; app khác như [_blue].
  Color get _brand => _p.brand;
  Color get _brandSoft => _p.brandSoft;
  Color get _chipOn => _brand;
  Color get _sheet => _p.sheet;
  Color get _ticketHead => _p.ticketHead;
  Color get _accent => _brand;
  Color get _note => _p.note;
  Color get _cooking => _blue;
  Color get _ready => _green;
  Color get _late => _p.late;
  Color get _voided => _p.voided;
  Color get _namePanel => _p.namePanel;
  Color get _freshGlow => _brand;

  final _api = ApiService();
  final _floor = PosFloorRealtimeSubscription(
    debounce: Duration(milliseconds: 250),
  );
  final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  final _clockFmt = DateFormat('HH:mm:ss');

  bool _loading = true;
  bool _busy = false;
  bool _ticketsLoading = false;
  bool _ticketsReloadQueued = false;
  bool _ticketsReloadPing = false;
  String? _ticketsReloadVoidMessage;
  DateTime? _lastSpeakTap;
  String? _error;
  _KdsView _view = _KdsView.dish;
  bool _newestFirst = false;
  bool _onlyUnfinished = false;
  bool _lateOnly = false;
  bool _noDishTables = false;
  int _lateMinutes = PosKdsAlert.defaultLateMinutes;
  DateTime? _clockMinute;
  String? _statusFilter;
  bool _printOnDone = false;
  bool _voiceOn = true;
  bool _bellBeforeVoice = true;
  bool _printTingOn = true;
  bool _voiceSeeded = false;
  bool _voidSeeded = false;
  /// SL đã báo bếp (KitchenSentQty lũy kế) đã đọc loa — chỉ tăng;
  /// không xóa khi làm xong / API nháy thiếu (tránh đọc lại phiếu cũ + phiếu mới).
  final Map<String, double> _announcedMaxQty = {};
  /// Lần cuối khóa còn trên màn — bỏ mốc của món đã khuất quá 12 giờ (máy KDS bật nhiều ngày: trước đây mốc và id hủy
  /// tích mãi, mỗi lần hủy món lại quét toàn bộ).
  final Map<String, DateTime> _announcedSeenAt = {};
  final Map<String, DateTime> _freshUntil = {};
  final Set<String> _announcedVoidIds = {};
  /// Phiếu hủy đã Đồng ý — ẩn ngay, không chờ reload (tránh sheet/thẻ kẹt).
  final Set<String> _ackedVoidIds = {};
  bool get _isKdsFullscreen => AppFullscreen.isActive;
  void _onAppFullscreenChanged() {
    if (mounted) setState(() {});
  }
  final _boardRev = ValueNotifier<int>(0);
  String? _kdsPrinterId;
  List<PosStorePrinter> _kdsPrinters = [];
  List<_KdsTicket> _tickets = [];
  /// Trạm bếp của máy này (id máy in làm trạm) — null = mọi món.
  String? _stationId;
  List<_KdsStation> _stations = [];
  /// Chi nhánh riêng của máy bếp — null = theo chi nhánh đang chọn của phiên.
  String? _branchId;
  List<_KdsBranchOpt> _branchOptions = [];
  bool _expoStep = false;
  /// Mất kết nối: đang hiện dữ liệu lúc [_dataAt] (lần tải được gần nhất / lưu trên máy).
  bool _offline = false;
  DateTime? _dataAt;
  /// Thao tác bấm lúc mất mạng — gửi lại theo thứ tự khi có mạng.
  List<Map<String, dynamic>> _pendingOps = [];
  bool _flushing = false;
  /// Vé / thẻ đang chọn bằng phím (1–9, ←/→) — -1 = chưa chọn.
  int _sel = -1;
  bool _kbdUsed = false;
  final _keyFocus = FocusNode(debugLabel: 'kds-keys');
  /// Số phần chờ mang ra lần tải trước (màn Ra món) — -1 = chưa có mốc, lần đầu không kêu.
  double _lastReadyQty = -1;
  /// Món vừa bấm Làm xong ở trạm khi dùng bước Ra món — «Gọi lại» đưa về Đang làm.
  /// Mã dòng → số phần đã xong trước lần bấm đó (khách gọi thêm: phần trước vẫn chờ mang ra, không làm lại).
  Map<String, double> _lastFinished = {};
  String? _lastBumpedOrderId;
  int _lastOpenCount = 0;
  Timer? _poll;
  Timer? _clock;
  StreamSubscription<bool>? _connSub;
  DateTime? _lastTicketsLoadAt;
  final _nowTick = ValueNotifier<DateTime>(DateTime.now());

  @override
  void initState() {
    super.initState();
    AppFullscreen.active.addListener(_onAppFullscreenChanged);
    PosQrOrderVoiceAlert.instance.enterKds();
    PosKdsAlert.enterUi();
    unawaited(PosKdsAlert.keepScreenOn(true));
    NotificationOverlayManager().clear();
    unawaited(PosQrOrderVoiceAlert.instance.warmUp());
    unawaited(_ensureSpeakerAudible());
    unawaited(_bootstrap());
    _floor.start((event) {
      if (!mounted) return;
      final reason =
          (event['reason'] ?? event['Reason'] ?? '').toString().toLowerCase();
      // Hàng hóa / HĐ quầy / thiết lập không đổi vé bếp.
      if (PosSyncReasons.notFloor.contains(reason)) return;
      final msg = (event['message'] ?? event['Message'])?.toString();
      unawaited(_loadTickets(
        silent: true,
        pingNew: _kdsShouldAnnounce(event),
        voidMessage: reason == 'kitchenvoid' ? msg : null,
      ));
    });
    // Dự phòng khi mất sự kiện realtime: 8 giây khi SignalR mất kết nối; đang kết nối thì vé mới đã về qua
    // sự kiện → chỉ hỏi lại mỗi 30 giây (trước đây 8 giây/lần dù đang kết nối — mỗi màn bếp ~450 lần/giờ).
    _poll = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!mounted) return;
      final last = _lastTicketsLoadAt;
      // Còn thao tác bấm lúc mạng chập chờn chưa gửi được thì không đợi đủ 30 giây.
      if (_pendingOps.isEmpty &&
          SignalRService().isConnected &&
          last != null &&
          DateTime.now().difference(last) < const Duration(seconds: 30)) {
        return;
      }
      unawaited(_loadTickets(silent: true));
    });
    // Vừa kết nối lại: có thể đã lỡ sự kiện → tải ngay.
    _connSub = SignalRService().onConnectionStateChanged.listen((connected) {
      if (connected && mounted) unawaited(_loadTickets(silent: true));
    });
    _clock = Timer.periodic(Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      _nowTick.value = now;
      _pruneFresh();
      final minute = DateTime(now.year, now.month, now.day, now.hour, now.minute);
      if (_clockMinute != minute) {
        _clockMinute = minute;
        setState(() {});
      }
    });
  }

  /// App SBOX KDS: thanh trạng thái / điều hướng cùng màu thanh đầu màn bếp (sáng / tối).
  void _syncSystemBand() {
    if (SboxColors.isKds) SboxColors.kdsDarkChrome.value = _dark;
  }

  @override
  void dispose() {
    if (SboxColors.isKds) SboxColors.kdsDarkChrome.value = false;
    PosQrOrderVoiceAlert.instance.leaveKds();
    PosKdsAlert.leaveUi();
    unawaited(PosKdsAlert.keepScreenOn(false));
    unawaited(PosQrOrderVoiceAlert.instance.stopSpeaking());
    _floor.dispose();
    _poll?.cancel();
    _clock?.cancel();
    _connSub?.cancel();
    _nowTick.dispose();
    _boardRev.dispose();
    _keyFocus.dispose();
    AppFullscreen.active.removeListener(_onAppFullscreenChanged);
    if (_isKdsFullscreen && !kIsWeb) {
      unawaited(AppFullscreen.exit());
    }
    super.dispose();
  }

  Future<void> _toggleKdsFullscreen() => AppFullscreen.toggle();

  Future<void> _bootstrap() async {
    await _loadKdsPrintPrefs();
    await _loadPendingOps();
    unawaited(_loadStations());
    await _loadTickets();
  }

  String _stationKey(String name) {
    var s = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    s = s.replaceAll(
      RegExp(
        r'\s*[\(\[]\s*(usb|lan|wifi|wi-?fi|agent|local|cloud|máy này)[^)\]]*[\)\]]',
        caseSensitive: false,
      ),
      '',
    );
    return s.trim();
  }

  List<PosStorePrinter> _dedupePrinters(List<PosStorePrinter> raw) {
    final byId = <String, PosStorePrinter>{};
    for (final p in raw) {
      if (p.id.isEmpty) continue;
      byId[p.id] = p;
    }
    final byName = <String, PosStorePrinter>{};
    for (final p in byId.values) {
      final key = _stationKey(p.name);
      if (key.isEmpty) continue;
      final prev = byName[key];
      if (prev == null) {
        byName[key] = p;
        continue;
      }
      final prefer = (p.isDeviceLocal && !prev.isDeviceLocal) ||
          (p.isOnline && !prev.isOnline && p.isDeviceLocal == prev.isDeviceLocal);
      if (prefer) byName[key] = p;
    }
    return byName.values.toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
  }

  bool _ticketUnfinished(_KdsTicket t) =>
      t.items.any((i) => i.status != 'ready' && i.status != 'done');

  /// Máy bếp (T1…) hay để loa ngoài = 0 → đọc món / chuông không ra tiếng. Đang bật đọc món
  /// mà loa tắt hẳn thì nâng lên 60% và báo cho bếp biết.
  Future<void> _ensureSpeakerAudible() async {
    final prefs = await SharedPreferences.getInstance();
    final voice = prefs.getBool(PosKdsAlert.voiceOnKey) ?? true;
    final bell = prefs.getBool(PosKdsAlert.bellBeforeVoiceKey) ?? true;
    if (!voice && !bell) return;
    final st = await PosQrOrderVoiceAlert.instance.audioState();
    if (st == null) return;
    final music = (st['music'] as num?)?.toInt() ?? 1;
    if (music > 0) return;
    final now = await PosQrOrderVoiceAlert.instance.ensureVolume(percent: 60);
    final max = (st['musicMax'] as num?)?.toInt() ?? 0;
    if (!mounted || now == null || now <= 0) return;
    NotificationOverlayManager().showWarning(
      title: 'Loa đang tắt tiếng',
      message: tr('Đã bật loa lên $now/$max để nghe đọc món. Chỉnh bằng nút âm lượng của máy.'),
    );
  }

  Future<void> _testSpeaker() async {
    final st = await PosQrOrderVoiceAlert.instance.audioState();
    var music = (st?['music'] as num?)?.toInt();
    final max = (st?['musicMax'] as num?)?.toInt();
    if (music == 0) {
      music = await PosQrOrderVoiceAlert.instance.ensureVolume(percent: 60);
    }
    await PosKdsAlert.playBell();
    await Future<void>.delayed(Duration(milliseconds: 380));
    await PosQrOrderVoiceAlert.instance.speak('Loa bếp hoạt động. ${posPlaceNoun(null)} 1, hai phần bún chả');
    if (!mounted) return;
    final vi = st?['viAvailable'];
    NotificationOverlayManager().show(
      title: 'Thử loa',
      message: [
        if (music != null && max != null) tr('Âm lượng loa: $music/$max'),
        if (vi == false)
          '${tr('Chỉ kêu chuông, chưa đọc được món.')} ${tr(PosQrOrderVoiceAlert.instance.guide)}',
      ].join(' · '),
      type: vi == false ? NotificationType.warning : NotificationType.info,
    );
  }

  Future<void> _loadKdsPrintPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    _printOnDone = prefs.getBool('pos_kds_print_on_done') ?? false;
    _kdsPrinterId = prefs.getString('pos_kds_printer_id');
    _newestFirst = prefs.getBool('pos_kds_newest_first') ?? false;
    _dark = prefs.getBool('pos_kds_dark') ?? false;
    _syncSystemBand();
    _textScale = (prefs.getDouble('pos_kds_text_scale') ?? 1.0).clamp(1.0, 1.4);
    // Mặc định mở «Gộp món»; nhớ lựa chọn lần trước trên máy.
    _view = prefs.getString('pos_kds_view') == 'table' ? _KdsView.table : _KdsView.dish;
    _onlyUnfinished = prefs.getBool('pos_kds_only_unfinished') ?? false;
    _lateMinutes = (prefs.getInt(PosKdsAlert.lateMinutesKey) ??
            PosKdsAlert.defaultLateMinutes)
        .clamp(1, 120);
    _voiceOn = prefs.getBool(PosKdsAlert.voiceOnKey) ?? true;
    _bellBeforeVoice = prefs.getBool(PosKdsAlert.bellBeforeVoiceKey) ?? true;
    _printTingOn = prefs.getBool(PosKdsAlert.printTingKey) ?? true;
    _stationId = _kdsNonEmpty(prefs.getString(kKdsStationPrefKey));
    _branchId = _kdsNonEmpty(prefs.getString(kKdsBranchPrefKey));
    ApiService.kdsBranchId = _branchId;
    _expoStep = prefs.getBool(kKdsExpoStepKey) ?? false;
    if (_expoStep && prefs.getString('pos_kds_view') == 'expo') _view = _KdsView.expo;
    try {
      // Máy bếp mở lên lúc mất mạng: gọi tên ô như lần trước.
      if (PosSellSettingsHelper.lastProfile == null) _usePlaces(jsonDecode(prefs.getString(_kKdsPlacesKey) ?? '{}'));
    } catch (_) {}
    try {
      final deviceId = await PosPrintOrchestrator.stableDeviceId();
      _kdsPrinters = await PosKitchenDirectConnect.reachableKitchenPrinters(
        deviceId: deviceId,
      );
    } catch (_) {}
  }

  Future<void> _saveKdsPrintPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('pos_kds_print_on_done', _printOnDone);
    await prefs.setBool('pos_kds_newest_first', _newestFirst);
    await prefs.setBool('pos_kds_dark', _dark);
    await prefs.setDouble('pos_kds_text_scale', _textScale);
    await prefs.setString('pos_kds_view',
        _view == _KdsView.table ? 'table' : (_view == _KdsView.expo ? 'expo' : 'dish'));
    await prefs.setBool(kKdsExpoStepKey, _expoStep);
    await prefs.setBool('pos_kds_only_unfinished', _onlyUnfinished);
    await prefs.setInt(PosKdsAlert.lateMinutesKey, _lateMinutes);
    await prefs.setBool(PosKdsAlert.voiceOnKey, _voiceOn);
    await prefs.setBool(PosKdsAlert.bellBeforeVoiceKey, _bellBeforeVoice);
    await prefs.setBool(PosKdsAlert.printTingKey, _printTingOn);
    if (_kdsPrinterId == null || _kdsPrinterId!.isEmpty) {
      await prefs.remove('pos_kds_printer_id');
    } else {
      await prefs.setString('pos_kds_printer_id', _kdsPrinterId!);
    }
  }

  Future<void> _printReadyHits(List<_KdsHit> hits) async {
    if (!_printOnDone || hits.isEmpty) return;
    final deviceId = await PosPrintOrchestrator.stableDeviceId();
    final printer = await PosKitchenDirectConnect.resolvePrintTarget(
      deviceId: deviceId,
      preferredId: _kdsPrinterId,
    );
    if (printer == null) {
      NotificationOverlayManager().showError(
        title: 'Không in ra món',
        message: tr(
            'Chưa chọn máy in bếp. Mở biểu tượng máy in, kết nối USB/LAN.'),
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    if (_kdsPrinterId != printer.id) {
      _kdsPrinterId = printer.id;
      unawaited(_saveKdsPrintPrefs());
    }
    final now = DateTime.now();
    // Gom theo bàn/đơn → 1 phiếu trả món (tiết kiệm giấy).
    final groups = <String, List<_KdsHit>>{};
    for (final h in hits) {
      final key = '${h.ticket.orderId}|${h.ticket.shortTable}';
      groups.putIfAbsent(key, () => []).add(h);
    }
    for (final group in groups.values) {
      final first = group.first;
      unawaited(PosPrintOrchestrator.instance.dispatchKdsReadySlip(
        printer: printer,
        tableName: first.ticket.shortTable,
        areaName: first.ticket.areaName,
        orderNo: first.ticket.orderNo,
        readyAt: now,
        lines: [
          for (final h in group)
            (
              productName: h.item.productName,
              qty: h.item.qty,
              calledAt: h.item.sentAt ?? h.ticket.sentAt,
            ),
        ],
      ));
    }
  }

  List<_KdsHit> _hitsForKeys(List<String> keys) {
    final out = <_KdsHit>[];
    final want = keys.toSet();
    for (final t in _tickets) {
      for (final i in t.items) {
        if (want.contains(i.key)) out.add(_KdsHit(ticket: t, item: i));
      }
    }
    return out;
  }

  bool _isVoided(_KdsItem i) => i.status == 'voided';

  bool _needsPrep(_KdsItem i) =>
      i.status != 'ready' && i.status != 'done' && i.status != 'voided';

  bool _itemIsQueued(_KdsItem i) =>
      !_isVoided(i) &&
      i.status != 'cooking' &&
      i.status != 'ready' &&
      i.status != 'done';

  bool _itemIsLate(_KdsItem i, _KdsTicket t, [DateTime? now]) {
    if (!_itemIsQueued(i)) return false;
    return _waitAt(i.sentAt ?? t.sentAt, now ?? DateTime.now()).inMinutes >=
        _lateMinutes;
  }

  bool _tableHasNoStartedDish(_KdsTicket t) {
    final open = t.items.where((i) => !_isVoided(i)).toList();
    if (open.isEmpty) return false;
    return open.every(_itemIsQueued);
  }

  List<_KdsTicket> get _scopedTickets {
    var list = _tickets;
    if (_noDishTables) {
      list = list.where(_tableHasNoStartedDish).toList();
    }
    if (_lateOnly) {
      final now = DateTime.now();
      list = [
        for (final t in list)
          if (t.items.any((i) => _itemIsLate(i, t, now)))
            _ticketWithItems(
              t,
              t.items.where((i) => _itemIsLate(i, t, now)).toList(),
            ),
      ];
    }
    return list;
  }

  /// Loa khi món mới báo bếp hoặc khi hủy món đã báo.
  bool _kdsShouldAnnounce(Map<String, dynamic> event) {
    final reason =
        (event['reason'] ?? event['Reason'] ?? '').toString().toLowerCase();
    return reason == 'kitchensend' ||
        reason == 'qrorder' ||
        reason == 'kitchenvoid';
  }

  List<_KdsHit> _prepHitsOf(List<_KdsTicket> tickets) {
    final out = <_KdsHit>[];
    for (final t in tickets) {
      for (final i in t.items) {
        if (_needsPrep(i)) out.add(_KdsHit(ticket: t, item: i));
      }
    }
    return out;
  }

  List<_KdsHit> _collectNewPrepHits(List<_KdsTicket> tickets) {
    final prep = _prepHitsOf(tickets);
    final first = !_voiceSeeded;
    _voiceSeeded = true;

    // Gộp theo SP + topping + đơn — không theo Id dòng (autosave tạo Guid mới).
    final sentByKey = <String, double>{};
    final openByKey = <String, double>{};
    final hitByKey = <String, _KdsHit>{};
    for (final h in prep) {
      final key = _announceKey(h);
      if (key.isEmpty) continue;
      final open = h.item.qty;
      final sent = h.item.sentQty > 0 ? h.item.sentQty : open;
      sentByKey[key] = (sentByKey[key] ?? 0) + sent;
      openByKey[key] = (openByKey[key] ?? 0) + open;
      hitByKey[key] = h;
    }

    final newcomers = <_KdsHit>[];
    final seenNow = DateTime.now();
    for (final k in sentByKey.keys) {
      _announcedSeenAt[k] = seenNow;
    }
    final staleBefore = seenNow.subtract(const Duration(hours: 12));
    _announcedMaxQty.removeWhere((k, _) {
      final seen = _announcedSeenAt[k];
      if (seen == null) {
        _announcedSeenAt[k] = seenNow; // mốc có trước khi theo dõi → bắt đầu đếm từ giờ
        return false;
      }
      return seen.isBefore(staleBefore);
    });
    _announcedSeenAt.removeWhere((k, seen) => seen.isBefore(staleBefore));
    while (_announcedVoidIds.length > 3000) {
      _announcedVoidIds.remove(_announcedVoidIds.first);
    }
    for (final e in sentByKey.entries) {
      final prev = _announcedMaxQty[e.key] ?? 0;
      final open = openByKey[e.key] ?? 0;
      if (!first && e.value > prev + 0.0001) {
        // SentQty là lũy kế (phiếu trước + phiếu mới). Chỉ đọc phần tăng;
        // không đọc lại SL đã làm xong nếu mốc bị mất.
        var delta = e.value - prev;
        if (delta > open) delta = open;
        if (delta > 0.0001) {
          final h = hitByKey[e.key]!;
          newcomers.add(_KdsHit(
            ticket: h.ticket,
            item: h.item,
            speakQty: delta,
          ));
        }
      }
      if (e.value > prev) {
        _announcedMaxQty[e.key] = e.value;
      } else if (e.value + 0.0001 < prev) {
        // Hủy trên dòng còn hiện: hạ mốc theo KitchenSentQty thật.
        _announcedMaxQty[e.key] = e.value;
      }
    }
    if (first) return [];
    return newcomers;
  }

  List<_KdsHit> _collectNewVoidHits(List<_KdsTicket> tickets) {
    final first = !_voidSeeded;
    _voidSeeded = true;
    final newcomers = <_KdsHit>[];
    for (final t in tickets) {
      for (final i in t.items) {
        if (!_isVoided(i) || i.id.isEmpty) continue;
        if (_announcedVoidIds.contains(i.id)) continue;
        _announcedVoidIds.add(i.id);
        if (!first) {
          final hit = _KdsHit(ticket: t, item: i);
          newcomers.add(hit);
          _reduceAnnounced(hit);
        }
      }
    }
    return newcomers;
  }

  String _announceKey(_KdsHit h) {
    final pid = h.item.productId.trim();
    final name = h.item.productName.trim().toLowerCase();
    final note = (h.item.note ?? '').trim().toLowerCase();
    final id = pid.isNotEmpty ? pid : name;
    if (id.isEmpty) return '';
    return '${h.ticket.orderId}|$id|$note';
  }

  void _markFresh(List<_KdsHit> hits) {
    if (hits.isEmpty) return;
    final until = DateTime.now().add(Duration(seconds: 90));
    for (final h in hits) {
      final k = _announceKey(h);
      if (k.isNotEmpty) _freshUntil[k] = until;
    }
  }

  void _pruneFresh() {
    if (_freshUntil.isEmpty) return;
    final now = DateTime.now();
    final before = _freshUntil.length;
    _freshUntil.removeWhere((_, t) => !t.isAfter(now));
    if (_freshUntil.length != before && mounted) setState(() {});
  }

  bool _hitIsFresh(_KdsHit h) {
    final t = _freshUntil[_announceKey(h)];
    return t != null && t.isAfter(DateTime.now());
  }

  bool _itemIsFresh(_KdsItem item, _KdsTicket ticket) =>
      _hitIsFresh(_KdsHit(ticket: ticket, item: item));

  bool _aggIsFresh(_KdsAgg a) => a.hits.any(_hitIsFresh);

  Future<void> _ringThenSpeak(List<String> chunks, {required bool pingNew}) async {
    final hasVoice = chunks.isNotEmpty && _voiceOn;
    final bell = _bellBeforeVoice && (hasVoice || pingNew);
    if (bell) await PosKdsAlert.playBell();
    if (hasVoice) {
      if (bell) await Future<void>.delayed(Duration(milliseconds: 380));
      if (!mounted) return;
      await PosQrOrderVoiceAlert.instance.speakSequence(chunks, append: true);
    } else if (pingNew && !_bellBeforeVoice) {
      await PosKdsAlert.playTing();
    }
  }

  /// Hạ mốc đã đọc khi hủy — ghi chú phiếu hủy có thể khác dòng gốc.
  void _reduceAnnounced(_KdsHit h) {
    var left = h.item.qty;
    if (left <= 0) left = 1;
    void apply(String key) {
      final prev = _announcedMaxQty[key];
      if (prev == null || left <= 0) return;
      final cut = prev < left ? prev : left;
      final next = prev - cut;
      left -= cut;
      if (next <= 0.0001) {
        _announcedMaxQty.remove(key);
      } else {
        _announcedMaxQty[key] = next;
      }
    }

    final exact = _announceKey(h);
    if (exact.isNotEmpty) apply(exact);
    if (left <= 0.0001) return;
    final pid = h.item.productId.trim();
    final name = h.item.productName.trim().toLowerCase();
    final id = pid.isNotEmpty ? pid : name;
    if (id.isEmpty) return;
    final prefix = '${h.ticket.orderId}|$id|';
    for (final key in _announcedMaxQty.keys.toList()) {
      if (key.startsWith(prefix)) apply(key);
    }
  }

  String _qtyWords(double q) {
    if (q == q.roundToDouble()) return '${q.round()}';
    return _qtyFmt.format(q);
  }

  /// Bỏ tiền tố trùng «Khu / Khu vực».
  String _speakAreaCore(String raw) {
    var t = raw.trim();
    t = t.replaceFirst(
        RegExp(r'^(khu\s*vực|khu\s*vuc|khu)\s*', caseSensitive: false), '');
    t = t.trim();
    return t.isEmpty ? raw.trim() : t;
  }

  /// Đơn mang về không có bàn nên đọc là «đơn».
  String _tablePlaceSpeak(_KdsTicket t) {
    final place = (t.tableName ?? '').trim().isEmpty ? 'đơn ${t.orderNo ?? ''}'.trim() : posSpokenPlace(t.title);
    final area = (t.areaName ?? '').trim();
    return area.isEmpty ? place : '$place - Khu ${_speakAreaCore(area)}';
  }

  /// Sau SL món: «thêm topping A số lượng 1, B số lượng 1. Khách hàng báo: …».
  String _extrasSpeak(String? note) {
    final split = kdsSplitNote(note);
    // Món khách đổi sau khi báo bếp: chỉ đọc phần đổi. Trước đọc thêm cả cách làm đầy đủ nên topping vừa thêm bị đọc hai lần.
    if (split.change.isNotEmpty) return 'Bổ sung. ${_extrasSpeak(split.change)}';
    final raw = split.full;
    if (raw.isEmpty) return '';
    final tops = <String>[];
    final notes = <String>[];
    for (final line in raw
        .split(RegExp(r'[\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)) {
      if (line.startsWith('+')) {
        var t = line.replaceFirst(RegExp(r'^\+\s*'), '').trim();
        t = t.replaceFirst(
          RegExp(r'^(topping|thêm topping)\s*[:\-–]?\s*', caseSensitive: false),
          '',
        );
        final m = RegExp(
          r'^(.*?)(?:\s*[x×]\s*(\d+(?:[.,]\d+)?))\s*$',
          caseSensitive: false,
        ).firstMatch(t);
        final name = ((m?.group(1) ?? t)).trim();
        if (name.isEmpty) continue;
        final qRaw = (m?.group(2) ?? '1').replaceAll(',', '.');
        final q = double.tryParse(qRaw) ?? 1;
        tops.add('$name số lượng ${_qtyWords(q)}');
      } else {
        var n = line.replaceFirst(
          RegExp(r'^(khách hàng báo|ghi chú)\s*[:\-–]?\s*', caseSensitive: false),
          '',
        );
        if (n.isNotEmpty) notes.add(n);
      }
    }
    final parts = <String>[];
    if (tops.isNotEmpty) parts.add('thêm topping ${tops.join(', ')}');
    if (notes.isNotEmpty) parts.add('Khách hàng báo: ${notes.join(', ')}');
    return parts.join('. ');
  }

  /// Tên món → số lượng → topping → ghi chú khách.
  String _itemSpeak(_KdsHit h) {
    final qty = h.speakQty ?? h.item.qty;
    var s = '${h.item.productName.trim()}, số lượng ${_qtyWords(qty)}';
    final extras = _extrasSpeak(h.item.note);
    if (extras.isNotEmpty) s += '. $extras';
    return s;
  }

  /// [fresh]=true → món mới; false → đọc lại. [fullTable]=true không cắt số món.
  List<String> _kdsSpeakChunks(
    List<_KdsHit> hits, {
    required bool fresh,
    bool fullTable = false,
  }) {
    if (hits.isEmpty) return [];
    final byTicket = <String, List<_KdsHit>>{};
    for (final h in hits) {
      byTicket.putIfAbsent(h.ticket.orderId, () => []).add(h);
    }
    final chunks = <String>[];
    var extraTables = 0;
    var extraItems = 0;
    var tables = 0;
    var items = 0;
    const maxTables = 4;
    const maxItems = 12;
    for (final group in byTicket.values) {
      if (!fullTable && tables >= maxTables) {
        extraTables++;
        extraItems += group.length;
        continue;
      }
      tables++;
      final t = group.first.ticket;
      chunks.add(fresh
          ? 'Món mới ${_tablePlaceSpeak(t)}'
          : 'Đọc lại ${_tablePlaceSpeak(t)}');
      for (var i = 0; i < group.length; i++) {
        if (!fullTable && items >= maxItems) {
          extraItems += group.length - i;
          break;
        }
        items++;
        chunks.add(_itemSpeak(group[i]));
      }
    }
    if (extraTables > 0) {
      chunks.add('còn $extraTables ${posPlaceNoun(null)} khác');
    } else if (extraItems > 0) {
      chunks.add('còn $extraItems món khác');
    }
    return chunks;
  }

  /// VD: «Thông báo hủy 1 món Bàn 03 Khoai tây chiên».
  List<String> _voidSpeakChunks(List<_KdsHit> hits) {
    final out = <String>[];
    for (final h in hits) {
      final table = h.ticket.shortTable.trim();
      final name = h.item.productName.trim();
      if (name.isEmpty) continue;
      final place = table.isEmpty ? '' : ' $table';
      out.add('Thông báo hủy ${_qtyWords(h.item.qty)} món$place $name');
    }
    return out;
  }

  void _speakHits(List<_KdsHit> hits, {String? empty}) {
    final prep = hits.where((h) => _needsPrep(h.item)).toList();
    if (prep.isEmpty) {
      unawaited(PosQrOrderVoiceAlert.instance
          .speak(empty ?? 'Không còn món cần chế biến'));
      return;
    }
    unawaited(PosQrOrderVoiceAlert.instance.speakSequence(
      _kdsSpeakChunks(prep, fresh: false),
    ));
  }

  void _speakAgg(_KdsAgg a) {
    final voids = a.hits.where((h) => _isVoided(h.item)).toList();
    if (voids.isNotEmpty && voids.length == a.hits.length) {
      unawaited(PosQrOrderVoiceAlert.instance.speakSequence(
        _voidSpeakChunks(voids),
      ));
      return;
    }
    final prep = a.hits.where((h) => _needsPrep(h.item)).toList();
    if (prep.isEmpty) {
      unawaited(PosQrOrderVoiceAlert.instance
          .speak('Không còn ${a.name} cần chế biến'));
      return;
    }
    final qty = prep.fold<double>(0, (s, h) => s + h.item.qty);
    // Tên → số lượng.
    unawaited(PosQrOrderVoiceAlert.instance.speak(
      '${a.name}, số lượng ${_qtyWords(qty)}',
    ));
  }

  void _speakTicket(_KdsTicket t) {
    final voids = [
      for (final i in t.items)
        if (_isVoided(i)) _KdsHit(ticket: t, item: i),
    ];
    final live = [
      for (final i in t.items)
        if (!_isVoided(i)) _KdsHit(ticket: t, item: i),
    ];
    if (live.isEmpty && voids.isEmpty) {
      unawaited(PosQrOrderVoiceAlert.instance.speak(
        'Đọc lại ${_tablePlaceSpeak(t)}. Không còn món cần chế biến',
      ));
      return;
    }
    unawaited(PosQrOrderVoiceAlert.instance.speakSequence([
      ..._voidSpeakChunks(voids),
      if (live.isNotEmpty)
        ..._kdsSpeakChunks(live, fresh: false, fullTable: true),
    ]));
  }

  Future<void> _speakPending() async {
    final now = DateTime.now();
    if (_lastSpeakTap != null &&
        now.difference(_lastSpeakTap!) < Duration(milliseconds: 900)) {
      return;
    }
    _lastSpeakTap = now;
    final prep = _prepHitsOf(_tickets).where((h) => _needsPrep(h.item)).toList();
    if (prep.isEmpty) {
      unawaited(PosQrOrderVoiceAlert.instance
          .speak('Không còn món cần chế biến'));
      return;
    }
    // Nút loa: ưu tiên tóm tắt ngắn — không đọc cả hàng đợi.
    if (prep.length > 8) {
      final tables = <String>{};
      for (final h in prep) {
        tables.add(h.ticket.shortTable);
      }
      final noun = posPlaceNoun(null);
      unawaited(PosQrOrderVoiceAlert.instance.speak(
        'Có ${prep.length} món cần chế biến ${noun == 'bàn' ? 'trên' : 'cho'} ${tables.length} $noun',
      ));
      return;
    }
    _speakHits(prep);
  }

  Future<void> _setTicketCooking(_KdsTicket t) async {
    final keys = [
      for (final i in t.items)
        if (i.status == 'queued') i.key,
    ];
    if (keys.isEmpty) return;
    await _setLines(keys, 'cooking');
  }

  /// Trạng thái khi trạm bấm xong: dùng bước Ra món → «ready» (chờ mang ra), không → «done».
  String get _finishStatus => _expoStep && _view != _KdsView.expo ? 'ready' : 'done';

  String get _finishLabel => _expoStep ? tr('Làm xong') : tr('Ra món');

  Future<void> _setTicketDone(_KdsTicket t) async {
    final fin = _finishStatus;
    final keys = [
      for (final i in t.items)
        if (!_isVoided(i) && i.status != 'done' && i.status != fin) i.key,
    ];
    if (keys.isEmpty) {
      // Chỉ còn món đã làm xong (chờ mang ra) → mang ra.
      final ready = [for (final i in t.items) if (i.status == 'ready') i.key];
      if (ready.isNotEmpty) await _setLines(ready, 'done');
      return;
    }
    await _setLines(keys, fin);
    _lastBumpedOrderId = t.orderId;
  }

  List<String> _hitKeys(Iterable<_KdsHit> hits, bool Function(_KdsItem) where) =>
      [for (final h in hits) if (where(h.item)) h.item.key];

  Future<void> _aggCook(_KdsAgg a) async {
    final keys = _hitKeys(a.hits, (i) => i.status == 'queued');
    if (keys.isEmpty) return;
    await _setLines(keys, 'cooking');
  }

  Future<void> _aggDone(_KdsAgg a) async {
    final fin = _finishStatus;
    final keys = _hitKeys(
      a.hits,
      (i) => !_isVoided(i) && i.status != 'done' && i.status != fin,
    );
    if (keys.isEmpty) {
      final ready = _hitKeys(a.hits, (i) => i.status == 'ready');
      if (ready.isNotEmpty) await _setLines(ready, 'done');
      return;
    }
    await _setLines(keys, fin);
  }

  String _aggVisualStatus(_KdsAgg a) {
    if (a.hits.every((h) => _isVoided(h.item))) return 'voided';
    return a.hottest == 'done' ? 'ready' : a.hottest;
  }

  Color _statusAccent(String status) => switch (status) {
        'cooking' => _blue,
        'ready' || 'done' => _green,
        'voided' => _voided,
        _ => _orange,
      };

  /// Nền thẻ: trơn (trắng / xám than) cho mọi trạng thái, chỉ món hủy nhạt màu hơn.
  Color _statusSoft(String status) => status == 'voided' ? _chipIdle : _card;

  /// Nền nhạt của màu nhấn (ô số lượng, nhãn trạng thái).
  Color _tint(Color c) => c.withOpacity(_dark ? 0.26 : 0.12);

  Color _aggAccent(_KdsAgg a) => _statusAccent(_aggVisualStatus(a));

  List<_KdsAgg> get _visibleAggs {
    final f = _statusFilter;
    if (f == null) return _aggregates;
    return _aggregates.where((a) => _aggVisualStatus(a) == f).toList();
  }

  List<_KdsTicket> get _visibleTickets {
    final f = _statusFilter;
    final src = _scopedTickets;
    if (f == null) return src;
    return src.where((t) {
      return t.items.any((i) {
        if (_isVoided(i)) return f == 'voided';
        final s = i.status == 'done' ? 'ready' : i.status;
        return s == f;
      });
    }).toList();
  }

  Widget _statusPillsFromHits(List<_KdsHit> hits) {
    double qtyOf(String status) => hits
        .where((h) => h.item.status == status)
        .fold(0.0, (s, h) => s + h.item.qty);
    Widget pill(double qty, String label) {
      if (qty <= 0) return SizedBox.shrink();
      return Container(
        margin: EdgeInsets.only(right: 4, bottom: 2),
        padding: EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: _chipIdle,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _line),
        ),
        child: Text(
          '${_qtyFmt.format(qty)} $label',
          style: TextStyle(
            color: _muted,
            fontWeight: FontWeight.w700,
            fontSize: 11,
          ),
        ),
      );
    }

    return Wrap(
      children: [
        pill(qtyOf('queued'), tr('chờ')),
        pill(qtyOf('cooking'), tr('làm')),
        pill(qtyOf('ready'), tr('xong')),
        pill(qtyOf('voided'), tr('hủy')),
      ],
    );
  }

  void _toggleVoice() {
    setState(() => _voiceOn = !_voiceOn);
    unawaited(_saveKdsPrintPrefs());
    if (_voiceOn) {
      final n = _prepHitsOf(_tickets).where((h) => _needsPrep(h.item)).length;
      unawaited(PosQrOrderVoiceAlert.instance.speak(
        n == 0
            ? 'Đã bật loa bếp'
            : 'Đã bật loa. Có $n món cần chế biến',
      ));
    }
  }

  Future<void> _loadTickets({
    bool silent = false,
    bool pingNew = false,
    String? voidMessage,
  }) async {
    if (_ticketsLoading) {
      _ticketsReloadQueued = true;
      _ticketsReloadPing = _ticketsReloadPing || pingNew;
      if ((voidMessage ?? '').trim().isNotEmpty) {
        _ticketsReloadVoidMessage = voidMessage;
      }
      return;
    }
    _ticketsLoading = true;
    _lastTicketsLoadAt = DateTime.now();
    if (!silent && mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
    if (_pendingOps.isNotEmpty) await _flushPending();
    final res = await _api.getPosKdsTickets(printerId: _fetchStationId);
    if (!mounted) return;
    if (res['isSuccess'] != true && _isOfflineRes(res)) {
      await _showOffline(res['message']?.toString());
      return;
    }
    if (res['isSuccess'] != true) {
      setState(() {
        _loading = false;
        _error = res['message']?.toString() ?? 'Không tải được KDS';
      });
      return;
    }
    final data = res['data'];
    final raw = data is Map ? (data['tickets'] ?? data['Tickets']) : null;
    if (raw is List) unawaited(_saveCache(raw));
    var tickets = _prepareTickets(raw is List ? raw : const []);
    final expo = _view == _KdsView.expo;
    // Màn Ra món: không đọc món mới (màn trạm đã đọc) — kêu ting khi có thêm món chờ mang ra.
    final newcomers = expo ? <_KdsHit>[] : _collectNewPrepHits(tickets);
    final voidHits = expo ? <_KdsHit>[] : _collectNewVoidHits(tickets);
    if (expo) {
      // Đếm theo số phần: khách gọi thêm 1, bếp vừa làm xong thì vẫn là một món nhưng thêm 1 phần chờ mang ra.
      final readyQty = tickets.fold<double>(
          0, (s, t) => t.items.where((i) => i.status == 'ready').fold(s, (a, i) => a + i.qty));
      if (_lastReadyQty >= 0 && readyQty > _lastReadyQty + 0.0001) unawaited(PosKdsAlert.playTing());
      _lastReadyQty = readyQty;
    }
    _markFresh(newcomers);
    if (_onlyUnfinished && !expo) {
      tickets.removeWhere((t) => !_ticketUnfinished(t));
    }
    final open = tickets.fold<int>(
        0,
        (s, t) =>
            s + t.items.where((i) => !_isVoided(i)).length);
    final voiceChunks = <String>[
      ..._voidSpeakChunks(voidHits),
      if (newcomers.isNotEmpty)
        ..._kdsSpeakChunks(newcomers, fresh: true, fullTable: true),
    ];
    if (voiceChunks.isEmpty &&
        _voiceOn &&
        (voidMessage ?? '').trim().isNotEmpty) {
      voiceChunks.add(voidMessage!.trim());
    }
    if (voiceChunks.isNotEmpty && (_voiceOn || _bellBeforeVoice)) {
      unawaited(_ringThenSpeak(voiceChunks, pingNew: pingNew || newcomers.isNotEmpty));
    } else if (pingNew && open > _lastOpenCount) {
      unawaited(PosKdsAlert.playTing());
    }
    setState(() {
      _tickets = tickets;
      _lastOpenCount = open;
      _loading = false;
      _error = null;
      _offline = false;
      _dataAt = DateTime.now();
    });
    _boardRev.value++;
    } finally {
      _ticketsLoading = false;
      if (_ticketsReloadQueued) {
        final ping = _ticketsReloadPing;
        final queuedVoid = _ticketsReloadVoidMessage;
        _ticketsReloadQueued = false;
        _ticketsReloadPing = false;
        _ticketsReloadVoidMessage = null;
        if (mounted) {
          unawaited(_loadTickets(
            silent: true,
            pingNew: ping,
            voidMessage: queuedVoid,
          ));
        }
      }
    }
  }

  bool _canKdsAct() {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    return perm.canCreate('PosKds');
  }

  void _denyKdsAct() {
    NotificationOverlayManager().showWarning(
      title: 'Không có quyền',
      message: tr('Tài khoản chỉ xem KDS — không được chuyển món / xác nhận'),
      relatedEntityType: kPosKdsNotifyKind,
    );
  }

  /// [keys] = khóa món trên bảng ([_KdsItem.key]). [keep] = số phần giữ lại chờ mang ra khi «Gọi lại».
  Future<void> _setLines(List<String> keys, String status, {Map<String, double>? keep}) async {
    if (!_canKdsAct()) {
      _denyKdsAct();
      return;
    }
    keys = [
      for (final k in keys)
        if (k.isNotEmpty &&
            !_tickets.any((t) => t.items.any((i) => i.key == k && _isVoided(i))))
          k,
    ];
    if (keys.isEmpty || _busy) return;
    // In phiếu ra món khi trạm làm xong (màn Ra món bấm «Đã mang ra» không in lại).
    final printIt = status == 'ready' || (status == 'done' && _view != _KdsView.expo);
    final snapshot = printIt ? _hitsForKeys(keys) : <_KdsHit>[];
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    // Bấm «Xong»: gửi kèm số đã báo bếp đang hiện trên màn này — món vừa được gọi thêm mà màn chưa kịp tải lại
    // thì máy chủ chỉ đóng phần bếp đã thấy, phần mới vẫn nằm lại trên màn.
    final press = kdsPress([
      for (final t in _tickets)
        for (final i in t.items)
          (id: i.id, key: i.key, status: i.status, qty: i.qty, sentQty: i.sentQty),
    ], keys, status);
    final res = await _sendPrep(press.ids, status, seen: press.seen, keep: keep, cookOnly: press.cookOnly);
    if (!mounted) return;
    setState(() => _busy = false);
    if (status == 'ready' && _view != _KdsView.expo) {
      _lastFinished = {for (final id in press.ids) id: press.keep[id] ?? 0};
    }
    if (res['isSuccess'] != true && _isOfflineRes(res)) {
      // Mất mạng: xếp hàng, hiện ngay trên màn, gửi lại khi có mạng (kèm số đã báo bếp đang thấy).
      await _queueOp({
        'kind': 'prep',
        'ids': press.ids,
        'keys': keys,
        'status': status,
        'seen': press.seen,
        if (keep != null) 'keep': keep,
        if (press.cookOnly.isNotEmpty) 'cookOnly': press.cookOnly,
      });
      if (printIt) unawaited(_printReadyHits(snapshot));
      return;
    }
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'KDS',
        message: res['message']?.toString() ?? 'Không cập nhật được',
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    await _loadTickets(silent: true);
    if (printIt) {
      unawaited(_printReadyHits(snapshot));
    }
  }

  Future<Map<String, dynamic>> _sendPrep(List<String> ids, String status,
          {required Map<String, double> seen, Map<String, double>? keep, List<String> cookOnly = const []}) =>
      ids.length == 1
          ? _api.setPosKdsLinePrep(ids.first, status,
              seenSentQty: seen[ids.first], keepCookedQty: keep?[ids.first], cookOnly: cookOnly.isNotEmpty)
          : _api.setPosKdsLinesPrep(ids, status, seenSentQty: seen, keepCookedQty: keep, cookOnly: cookOnly);

  Future<void> _setLine(_KdsItem item, String status) =>
      _setLines([item.key], status);

  Future<void> _bump(_KdsTicket t) async {
    if (!_canKdsAct()) {
      _denyKdsAct();
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    final res = await _api.bumpPosKdsTicket(t.orderId, seenSentQty: {
      for (final i in t.items)
        if (i.id.isNotEmpty && i.sentQty > 0) i.id: i.sentQty,
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'KDS',
        message: res['message']?.toString() ?? 'Không bump được',
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    _lastBumpedOrderId = t.orderId;
    final hits = [for (final i in t.items) _KdsHit(ticket: t, item: i)];
    await _loadTickets(silent: true);
    unawaited(_printReadyHits(hits));
  }

  Future<void> _ackVoids(List<String> ids) async {
    if (!_canKdsAct()) {
      _denyKdsAct();
      return;
    }
    final want = ids.where((e) => e.trim().isNotEmpty).toList();
    if (want.isEmpty || _busy) return;
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    final res = await _api.ackPosKdsVoids(want);
    if (!mounted) return;
    setState(() => _busy = false);
    if (res['isSuccess'] != true && _isOfflineRes(res)) {
      _ackedVoidIds.addAll(want);
      await _queueOp({'kind': 'ack', 'ids': want});
      return;
    }
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'KDS',
        message: res['message']?.toString() ?? 'Không xác nhận hủy được',
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    _ackedVoidIds.addAll(want);
    setState(() => _tickets = _withoutAckedVoids(_tickets));
    _boardRev.value++;
    await _loadTickets(silent: true);
  }

  _KdsTicket _ticketWithItems(_KdsTicket t, List<_KdsItem> items) =>
      _KdsTicket(
        orderId: t.orderId,
        orderNo: t.orderNo,
        tableName: t.tableName,
        areaName: t.areaName,
        channel: t.channel,
        customerName: t.customerName,
        orderNote: t.orderNote,
        orderType: t.orderType,
        resourceId: t.resourceId,
        sentAt: t.sentAt,
        status: t.status,
        items: items,
      );

  List<_KdsTicket> _withoutAckedVoids(List<_KdsTicket> tickets) {
    if (_ackedVoidIds.isEmpty) return tickets;
    final out = <_KdsTicket>[];
    for (final t in tickets) {
      final items =
          t.items.where((i) => !_ackedVoidIds.contains(i.id)).toList();
      if (items.isEmpty) continue;
      out.add(items.length == t.items.length ? t : _ticketWithItems(t, items));
    }
    return out;
  }

  void _pruneAckedVoidIds(List<_KdsTicket> incoming) {
    if (_ackedVoidIds.isEmpty) return;
    _ackedVoidIds.removeWhere(
      (id) => !incoming.any((t) => t.items.any((i) => i.id == id)),
    );
  }

  static String _aggKey(String name, {required bool voided}) =>
      voided ? '${name.trim().toLowerCase()}\u0000huy' : name.trim().toLowerCase();

  static bool _aggVoided(_KdsAgg a) => a.hits.isNotEmpty && a.hits.every((h) => h.item.status == 'voided');

  _KdsAgg? _aggByName(String name, {bool voided = false}) {
    final key = name.trim().toLowerCase();
    for (final a in _aggregates) {
      if (a.name.trim().toLowerCase() == key && _aggVoided(a) == voided) return a;
    }
    return null;
  }

  Future<void> _recall() async {
    if (_busy) return;
    if (_lastFinished.isNotEmpty) {
      // Bước Ra món: món vừa bấm Làm xong còn chờ mang ra → trả về Đang làm.
      final last = _lastFinished;
      _lastFinished = {};
      await _setLines([...last.keys], 'cooking', keep: last);
      return;
    }
    final id = _lastBumpedOrderId;
    if (id == null) return;
    final res = await _api.recallPosKdsTicket(id);
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Không gọi lại được',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    await _loadTickets(silent: true);
  }

  List<_KdsAgg> get _aggregates {
    final map = <String, _KdsAgg>{};
    for (final t in _scopedTickets) {
      for (final i in t.items) {
        if (i.status == 'done') continue;
        final name = i.productName.trim().toLowerCase();
        if (name.isEmpty) continue;
        // Món đã hủy thành thẻ «Hủy» riêng — trước đây gộp vào thẻ món cùng tên đang chờ làm (thẻ ghi lý do hủy mà
        // vẫn có nút Bắt đầu làm / Ra món, danh sách bàn thiếu bàn đã hủy).
        final key = _aggKey(name, voided: _isVoided(i));
        final sent = i.sentAt ?? t.sentAt;
        final hit = _KdsHit(ticket: t, item: i);
        final liveQty = _isVoided(i) ? 0.0 : i.qty;
        final cur = map[key];
        if (cur == null) {
          map[key] = _KdsAgg(
            name: i.productName,
            qty: liveQty,
            oldest: sent,
            hottest: i.status,
            hits: [hit],
          );
        } else {
          cur.qty += liveQty;
          cur.hits.add(hit);
          if (sent.isBefore(cur.oldest)) cur.oldest = sent;
          cur.hottest = _hotter(cur.hottest, i.status);
        }
      }
    }
    final list = map.values.toList()
      ..sort((a, b) => a.oldest.compareTo(b.oldest));
    // Cả nhóm đã hủy: hiện SL hủy (gạch ngang) để bếp bấm «Đồng ý».
    for (final a in list) {
      if (a.qty <= 0) a.qty = a.hits.fold(0.0, (s, h) => s + h.item.qty);
    }
    return list;
  }

  String _hotter(String a, String b) {
    int rank(String s) => switch (s) {
          'ready' => 3,
          'cooking' => 2,
          _ => 1,
        };
    return rank(b) > rank(a) ? b : a;
  }

  Duration _waitAt(DateTime sent, DateTime now) {
    var d = now.toUtc().difference(sent.toUtc());
    if (d.isNegative) return Duration.zero;
    return d;
  }

  String _waitShortAt(DateTime sent, DateTime now) {
    final d = _waitAt(sent, now);
    if (d.inSeconds < 60) return '${d.inSeconds}s';
    if (d.inHours < 1) return trDuration('${d.inMinutes}p');
    if (d.inHours >= 24) return trDuration('${d.inDays} ngày');
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    return trDuration(m == 0 ? '${h}h' : '${h}h${m.toString().padLeft(2, '0')}');
  }

  Color _waitColor(DateTime sent, {String? status}) =>
      _toneFor(status, sent).bg;

  _KdsTone _toneFor(String? status, [DateTime? sent]) {
    final s = status ?? 'queued';
    return _KdsTone(_statusAccent(s), Colors.white);
  }

  int get _lateCount {
    final now = DateTime.now();
    var n = 0;
    for (final t in _tickets) {
      for (final i in t.items) {
        if (_itemIsLate(i, t, now)) n++;
      }
    }
    return n;
  }

  int get _noDishTableCount =>
      _tickets.where(_tableHasNoStartedDish).length;

  @override
  Widget build(BuildContext context) {
    final pushed = PosHubScope.pushedSubPageOf(context);
    final aggs = _visibleAggs;
    return Theme(
      data: ThemeData(
        // ThemeData mới không kế thừa font app → giữ Be Vietnam Pro như các màn khác.
        fontFamily: kVietnameseFontFamily,
        fontFamilyFallback: kVietnameseFontFallback,
        brightness: _dark ? Brightness.dark : Brightness.light,
        scaffoldBackgroundColor: _bg,
        colorScheme: (_dark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
          primary: _brand,
          secondary: _orange,
          surface: _card,
          onSurface: _ink,
        ),
        dividerColor: _line,
        popupMenuTheme: PopupMenuThemeData(
          color: _sheet,
          textStyle: TextStyle(color: _ink),
        ),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected) ? _chipOn : _muted),
          trackColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.selected)
                  ? _chipOn.withOpacity(0.42)
                  : _line),
        ),
      ),
      child: Scaffold(
      backgroundColor: _bg,
      // Cỡ chữ riêng cho bếp (đứng xa màn) — áp cho cả bảng, không đổi cỡ chữ máy.
      body: MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(_textScale)),
        // Phím tắt / bump bar: 1–9 chọn vé, Enter / Space xong, Backspace gọi lại, ←/→ chuyển vé.
        child: Focus(
          focusNode: _keyFocus,
          autofocus: true,
          onKeyEvent: _onKdsKey,
          child: Column(
            children: [
              _buildHeader(pushed, aggs),
              if (_view != _KdsView.expo) _buildFilters(),
              if (_offline) _offlineBanner(),
              Expanded(child: _buildBody(aggs)),
            ],
          ),
        ),
      ),
    ),
    );
  }

  /// Thanh đầu một hàng: ← BẾP · Gộp món|Theo bàn · trạm ▾ · Chờ / Đang làm / Trễ · giờ · Đã xong · loa · máy in · ⋯
  Widget _buildHeader(bool pushed, List<_KdsAgg> aggs) {
    final narrow = MediaQuery.sizeOf(context).width < 760;
    double qtyWhere(bool Function(_KdsItem i, _KdsTicket t) test) {
      var q = 0.0;
      for (final t in _tickets) {
        for (final i in t.items) {
          if (test(i, t)) q += i.qty;
        }
      }
      return q;
    }

    final queuedN = qtyWhere((i, _) => _itemIsQueued(i));
    final cookingN = qtyWhere((i, _) => i.status == 'cooking');
    final lateN = _lateCount;
    final counts = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          // Đếm theo PHẦN (1+1+3=5) — ghi rõ để khỏi lẫn với số món ở hàng lọc «Chờ làm (3)».
          _countPill(tr('phần chờ'), queuedN, _orange,
              on: _statusFilter == 'queued',
              onTap: () => setState(() => _statusFilter =
                  _statusFilter == 'queued' ? null : 'queued')),
          _countPill(tr('phần đang làm'), cookingN, _blue,
              on: _statusFilter == 'cooking',
              onTap: () => setState(() => _statusFilter =
                  _statusFilter == 'cooking' ? null : 'cooking')),
          _countPill(_lateLabel, lateN.toDouble(), _late,
              on: _lateOnly,
              onTap: () => setState(() => _lateOnly = !_lateOnly)),
          if (aggs.isNotEmpty && !narrow)
            Padding(
              padding: const EdgeInsets.only(left: 4, right: 8),
              child: _statIcon(Icons.table_restaurant_outlined,
                  '$_activeTicketCount ${posStoreText('bàn')} · ${aggs.length} ${tr('loại')}'),
            ),
        ],
      ),
    );
    return Material(
      color: _bar,
      elevation: 0,
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: _line))),
        child: SafeArea(
          top: !_isKdsFullscreen,
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
            child: Row(
              children: [
                if (pushed)
                  IconButton(
                    tooltip: tr('Quay lại'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: Icon(Icons.arrow_back, color: _ink),
                  ),
                Icon(Icons.soup_kitchen, color: _brand, size: narrow ? 24 : 28),
                if (narrow) ...[
                  const SizedBox(width: 10),
                  Flexible(
                    child: FittedBox(fit: BoxFit.scaleDown, child: _viewToggle(compact: true)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Center(
                      // Không đủ chỗ (cỡ chữ lớn / máy hẹp) thì co chữ, không xuống dòng «14:3 / 0».
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: _KdsTickText(
                          tick: _nowTick,
                          style: TextStyle(
                            color: _ink,
                            fontWeight: FontWeight.w700,
                            fontSize: 17,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                          builder: (n) => DateFormat('HH:mm').format(n),
                        ),
                      ),
                    ),
                  ),
                ] else
                  // iPad dựng đứng, tiếng Anh dài hơn: hàng không đủ chỗ thì co cả cụm bên trái, không tràn khung.
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => Row(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: box.maxWidth),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const SizedBox(width: 6),
                                  Text(
                                    tr('BẾP'),
                                    style: TextStyle(
                                      color: _brand,
                                      fontWeight: FontWeight.w800,
                                      fontSize: 24,
                                      letterSpacing: 0.4,
                                      height: 1,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  _viewToggle(),
                                  const SizedBox(width: 8),
                                  _stationChip(),
                                  const SizedBox(width: 8),
                                ],
                              ),
                            ),
                          ),
                          // iPhone nằm ngang / máy tính bảng nhỏ: dải đếm bị cắt cạnh đồng hồ — hàng lọc dưới đã có số.
                          if (MediaQuery.sizeOf(context).width >= 1100)
                            Expanded(child: counts),
                        ],
                      ),
                    ),
                  ),
                if (!narrow)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _KdsTickText(
                          tick: _nowTick,
                          style: TextStyle(
                            color: _ink,
                            fontWeight: FontWeight.w700,
                            fontSize: 22,
                            height: 1.1,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                          builder: (n) => _clockFmt.format(n),
                        ),
                        _KdsTickText(
                          tick: _nowTick,
                          style: TextStyle(color: _muted, fontWeight: FontWeight.w600, fontSize: 11),
                          builder: (n) => _dateLabel(n),
                        ),
                      ],
                    ),
                  ),
                IconButton(
                  tooltip: tr('Đã xong gần đây · gọi lại'),
                  onPressed: () => unawaited(_openRecentDone()),
                  icon: Icon(Icons.history, color: _ink),
                ),
                if (!narrow) ...[
                  IconButton(
                    tooltip: tr('Đọc món cần chế biến'),
                    onPressed: _speakPending,
                    icon: Icon(
                      _voiceOn ? Icons.volume_up : Icons.volume_off,
                      color: _voiceOn ? _brand : _muted,
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Máy in KDS'),
                    onPressed: _openKdsPrintSettings,
                    icon: Icon(
                      _printOnDone ? Icons.print : Icons.print_disabled,
                      color: _printOnDone ? _brand : _muted,
                    ),
                  ),
                ],
                _headerMenu(narrow: narrow),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _countPill(String label, double qty, Color color,
      {required bool on, required VoidCallback onTap}) {
    final has = qty > 0;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Material(
        color: on ? color : (has ? color.withOpacity(_dark ? 0.22 : 0.12) : _chipIdle),
        shape: StadiumBorder(side: BorderSide(color: has ? color : _line)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: _qtyFmt.format(qty),
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
                ),
                TextSpan(text: '  $label', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              ]),
              style: TextStyle(color: on ? Colors.white : (has ? color : _muted)),
            ),
          ),
        ),
      ),
    );
  }

  /// Màn bếp là cả app: SBOX KDS, hoặc tài khoản vai Bếp / Bar mở app SBOX POS / Nhân Viên (xem `app.dart`).
  bool get _kitchenOnly =>
      SboxAppVariant.kitchenApp ||
      ((SboxAppVariant.standalonePos || SboxAppVariant.staffApp) &&
          StoreRoleHelper.isKitchenRole(context.read<AuthProvider>().userRole));

  Widget _headerMenu({required bool narrow}) {
    return PopupMenuButton<String>(
      tooltip: tr('Thêm'),
      color: _sheet,
      icon: Icon(Icons.more_vert, color: _muted),
      onSelected: (v) async {
        switch (v) {
          case 'pos_settings':
            SettingsHubScreen.pendingSubIndex.value = null;
            if (NavigationNotifier.mainLayoutReady.value) {
              NavigationNotifier.navigateToModule.value = 'SettingsHub';
            } else if (mounted) {
              await Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => SettingsHubScreen()),
              );
            }
          case 'kds_print':
            unawaited(_openKdsPrintSettings());
          case 'station':
            unawaited(_openStationPicker());
          case 'branch':
            unawaited(_openBranchPicker());
          case 'shortcuts':
            unawaited(_showShortcuts());
          case 'voice_toggle':
            _toggleVoice();
          case 'speak':
            unawaited(_speakPending());
          case 'voice_settings':
            unawaited(PosQrOrderVoiceAlert.instance.showSettingsSheet(context));
          case 'fullscreen':
            unawaited(_toggleKdsFullscreen());
          case 'theme':
            setState(() => _dark = !_dark);
            _syncSystemBand();
            unawaited(_saveKdsPrintPrefs());
          case 'text_scale':
            setState(() => _textScale = _textScale >= 1.35 ? 1.0 : (_textScale >= 1.15 ? 1.4 : 1.2));
            unawaited(_saveKdsPrintPrefs());
          case 'sort':
            setState(() => _newestFirst = !_newestFirst);
            unawaited(_saveKdsPrintPrefs());
            unawaited(_loadTickets(silent: true));
          case 'account':
            // Trang tài khoản nền sáng: dải thanh hệ thống về sáng khi mở, trả lại theo màn bếp khi quay về.
            if (SboxColors.isKds) SboxColors.kdsDarkChrome.value = false;
            await Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CompanionAccountScreen()),
            );
            if (mounted) _syncSystemBand();
          case 'logout':
            await showPosLogoutDialog(context);
        }
      },
      itemBuilder: (_) {
        PopupMenuItem<String> item(String v, IconData icon, String label) => PopupMenuItem(
              value: v,
              child: Row(children: [
                Icon(icon, size: 20, color: _muted),
                const SizedBox(width: 12),
                Expanded(child: Text(label, style: TextStyle(color: _ink))),
              ]),
            );
        final scaleLabel = _textScale >= 1.35
            ? tr('Cỡ chữ: rất lớn')
            : _textScale >= 1.15
                ? tr('Cỡ chữ: lớn')
                : tr('Cỡ chữ: thường');
        return [
          item('theme', _dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              tr(_dark ? 'Giao diện sáng' : 'Giao diện tối')),
          item('text_scale', Icons.format_size, scaleLabel),
          item('sort', Icons.swap_vert, tr(_newestFirst ? 'Xếp: mới nhất trước' : 'Xếp: lâu nhất trước')),
          item('fullscreen', _isKdsFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
              tr(_isKdsFullscreen ? 'Thu nhỏ' : 'Phóng toàn màn hình')),
          const PopupMenuDivider(),
          if (narrow) item('speak', Icons.campaign_outlined, tr('Đọc món cần chế biến')),
          item('voice_toggle', _voiceOn ? Icons.volume_off_outlined : Icons.volume_up_outlined,
              tr(_voiceOn ? 'Tắt loa tự đọc' : 'Bật loa tự đọc')),
          item('voice_settings', Icons.record_voice_over_outlined, tr('Chọn giọng và tốc độ')),
          item('kds_print', Icons.print_outlined, tr('Máy in KDS · âm thanh')),
          const PopupMenuDivider(),
          item('station', Icons.room_service_outlined, '${tr('Trạm')}: $_stationLabel'),
          if (_branchOptions.length > 1)
            item('branch', Icons.storefront_outlined, '${tr('Chi nhánh')}: $_branchLabel'),
          item('shortcuts', Icons.keyboard_outlined, tr('Phím tắt / bump bar')),
          const PopupMenuDivider(),
          if (!SboxAppVariant.kitchenApp) item('pos_settings', Icons.tune, tr('Thiết lập SBOX')),
          // Không có hub «Nhiều hơn» → thông tin, đăng xuất ở đây.
          if (_kitchenOnly) item('account', Icons.info_outline, tr('Thông tin & tài khoản')),
          if (_kitchenOnly) item('logout', Icons.logout, tr('Đăng xuất')),
        ];
      },
    );
  }

  /// Vé đã ra món trong 6 giờ — bấm «Gọi lại» đưa cả vé về bảng bếp (bấm nhầm Ra món).
  Future<void> _openRecentDone() async {
    var res = await _api.getPosKdsRecentDone(printerId: _fetchStationId, lateMinutes: _lateMinutes);
    if (!mounted) return;
    var orders = (res['data'] is Map ? (res['data']['orders'] as List?) : null) ?? const [];
    final timeFmt = DateFormat('HH:mm');
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        Future<void> recall(String orderId) async {
          if (!_canKdsAct()) {
            _denyKdsAct();
            return;
          }
          final r = await _api.recallPosKdsTicket(orderId);
          if (r['isSuccess'] != true) {
            NotificationOverlayManager().showError(
              title: 'Không gọi lại được',
              message: r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
              relatedEntityType: kPosKdsNotifyKind,
            );
            return;
          }
          await _loadTickets(silent: true);
          res = await _api.getPosKdsRecentDone(printerId: _fetchStationId, lateMinutes: _lateMinutes);
          orders = (res['data'] is Map ? (res['data']['orders'] as List?) : null) ?? const [];
          if (ctx.mounted) setLocal(() {});
        }

        return SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * 0.8,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                  child: Row(children: [
                    Icon(Icons.history, color: _brand),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(tr('Đã ra món · 6 giờ gần nhất'),
                          style: TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 18)),
                    ),
                    IconButton(
                      onPressed: () => Navigator.pop(ctx),
                      icon: Icon(Icons.close, color: _muted),
                    ),
                  ]),
                ),
                Divider(height: 1, color: _line),
                _prepStatsCard(res['data'] is Map ? res['data']['stats'] : null),
                Expanded(
                  child: orders.isEmpty
                      ? Center(
                          child: Text(
                            res['isSuccess'] == true
                                ? tr('Chưa có vé nào ra món trong 6 giờ qua')
                                : (res['message']?.toString() ?? tr('Không tải được')),
                            style: TextStyle(color: _muted, fontSize: 16),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          itemCount: orders.length,
                          separatorBuilder: (_, __) => Divider(height: 1, color: _line),
                          itemBuilder: (_, i) {
                            final o = Map<String, dynamic>.from(orders[i] as Map);
                            final table = (o['tableName'] ?? '').toString().trim();
                            final area = (o['areaName'] ?? '').toString().trim();
                            final customer = (o['customerName'] ?? '').toString().trim();
                            final title = [
                              if (table.isNotEmpty) table else (o['orderNo'] ?? '').toString(),
                              if (area.isNotEmpty) area,
                              if (customer.isNotEmpty) customer,
                              _orderTypeLabel(
                                      _inferOrderType(
                                          o['orderType']?.toString(), o['channel']?.toString(), table.isNotEmpty),
                                      area.isEmpty ? table : '$area · $table')
                                  .$1,
                            ].join(' · ');
                            final prep = (o['prepSeconds'] as num?)?.toInt();
                            final at = DateTime.tryParse((o['doneAt'] ?? '').toString())?.toLocal();
                            final items = ((o['items'] as List?) ?? const [])
                                .whereType<Map>()
                                .map((e) => '${_qtyFmt.format((e['qty'] as num?) ?? 0)} ${e['productName']}')
                                .join(' · ');
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(vertical: 6),
                              title: Text(title, style: TextStyle(color: _ink, fontWeight: FontWeight.w700, fontSize: 16)),
                              subtitle: Text(
                                [
                                  if (at != null)
                                    '${tr('Xong lúc')} ${timeFmt.format(at)} (${_waitShortAt(at, DateTime.now())} ${tr('trước')})'
                                        '${prep != null ? ' · ${tr('làm trong')} ${_fmtPrep(prep)}' : ''}',
                                  items,
                                ].join('\n'),
                                style: TextStyle(color: _muted, height: 1.35),
                              ),
                              trailing: OutlinedButton.icon(
                                onPressed: _busy ? null : () => unawaited(recall('${o['orderId']}')),
                                icon: Icon(Icons.undo, color: _orange, size: 18),
                                label: Text(tr('Gọi lại'), style: TextStyle(color: _orange, fontWeight: FontWeight.w700)),
                                style: OutlinedButton.styleFrom(
                                  backgroundColor: Colors.transparent,
                                  side: BorderSide(color: _orange),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }

  /// «Trễ» của bếp là món làm chậm, không phải nhân viên đi trễ: bản dịch riêng.
  String get _lateLabel => trAs('Trễ', 'Món làm trễ');

  /// Màu đầu thẻ theo thời gian chờ món chưa làm: xanh < 5 phút, vàng tới ngưỡng trễ, đỏ khi trễ.
  Color _waitStripe(DateTime oldest, {required bool allDone, required bool voided}) {
    if (voided) return _voided;
    if (allDone) return _green;
    final m = _waitAt(oldest, DateTime.now()).inMinutes;
    if (m >= _lateMinutes) return _late;
    if (m >= 5) return _orange;
    return _green;
  }

  String _dateLabel(DateTime now) {
    final d = trWeekday(now.weekday, long: true);
    final dd = now.day.toString().padLeft(2, '0');
    final mm = now.month.toString().padLeft(2, '0');
    return '$d, $dd/$mm/${now.year}';
  }

  Widget _statIcon(IconData icon, String text, {Color? color}) {
    color ??= _muted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: color),
        SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
        ),
      ],
    );
  }

  Widget _viewToggle({bool compact = false}) {
    Widget tab(String label, _KdsView v) {
      final on = _view == v;
      return InkWell(
        onTap: () => _switchView(v),
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: Duration(milliseconds: 160),
          padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16, vertical: compact ? 7 : 9),
          decoration: BoxDecoration(
            color: on ? _chipOn : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: on ? Colors.white : _ink,
              fontWeight: FontWeight.w700,
              fontSize: compact ? 13 : 14,
            ),
          ),
        ),
      );
    }

    return Container(
      padding: EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: _chipIdle,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          tab(tr('Gộp món'), _KdsView.dish),
          tab(posStoreText('Theo bàn'), _KdsView.table),
          if (_expoStep) tab(tr('Ra món'), _KdsView.expo),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    final lateN = _lateCount;
    final noDishN = _noDishTableCount;
    int countOf(String? f) {
      if (_view == _KdsView.dish) {
        return f == null ? _aggregates.length : _aggregates.where((a) => _aggVisualStatus(a) == f).length;
      }
      if (f == null) return _scopedTickets.length;
      return _scopedTickets.where((t) => t.items.any((i) {
            if (_isVoided(i)) return f == 'voided';
            final s = i.status == 'done' ? 'ready' : i.status;
            return s == f;
          })).length;
    }

    String withN(String label, int n) => n > 0 ? '$label ($n)' : label;
    return Material(
      color: _bar,
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: _line))),
        child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Wrap(
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (MediaQuery.sizeOf(context).width < 760)
              Padding(padding: const EdgeInsets.only(right: 8), child: _stationChip()),
            _toneChip(withN(tr('Tất cả'), countOf(null)), null, _brand, _brandSoft),
            _toneChip(withN(tr('Chờ làm'), countOf('queued')), 'queued', _orange, _orangeSoft),
            _toneChip(withN(tr('Đang làm'), countOf('cooking')), 'cooking', _blue, _blueSoft),
            _toneChip(withN(tr('Làm xong'), countOf('ready')), 'ready', _green, _greenSoft),
            _filterChip(
              lateN > 0 ? '$_lateLabel ($lateN)' : _lateLabel,
              _lateOnly,
              () => setState(() => _lateOnly = !_lateOnly),
              accent: _late,
            ),
            _filterChip(
              withN(posStoreText(_narrowChips ? 'Bàn chưa làm' : 'Bàn chưa làm món nào'), noDishN),
              _noDishTables,
              () => setState(() {
                _noDishTables = !_noDishTables;
                if (_noDishTables) _view = _KdsView.table;
              }),
            ),
            if (_lastBumpedOrderId != null)
              _filterChip(tr('↶ Gọi lại vé vừa ra'), false, () => unawaited(_recall()), accent: _orange),
          ],
        ),
      ),
      ),
    );
  }

  bool get _narrowChips => MediaQuery.sizeOf(context).width < 760;

  Widget _toneChip(String label, String? value, Color accent, Color soft) {
    final on = _statusFilter == value;
    return Padding(
      padding: EdgeInsets.only(right: _narrowChips ? 6 : 8),
      child: Material(
        color: on ? accent : soft,
        shape: StadiumBorder(),
        child: InkWell(
          customBorder: StadiumBorder(),
          onTap: () => setState(() => _statusFilter = value),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: _narrowChips ? 10 : 12, vertical: 6),
            child: Text(
              label,
              style: TextStyle(
                color: on ? Colors.white : accent,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterChip(String label, bool on, VoidCallback tap,
      {Color? accent}) {
    accent ??= _brand;
    return Padding(
      padding: EdgeInsets.only(right: _narrowChips ? 6 : 8),
      child: Material(
        color: on ? accent : _chipIdle,
        shape: StadiumBorder(
          side: BorderSide(
            color: on ? accent : _line,
          ),
        ),
        child: InkWell(
          customBorder: StadiumBorder(),
          onTap: tap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: _narrowChips ? 10 : 12, vertical: 6),
            child: Text(
              label,
              style: TextStyle(
                color: on ? Colors.white : _ink,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openKdsPrintSettings() async {
    if (_kdsPrinters.isEmpty) await _loadKdsPrintPrefs();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheet,
      isScrollControlled: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setLocal) {
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      margin: EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: _line,
                        borderRadius: BorderRadius.circular(99),
                      ),
                    ),
                  ),
                  Text(tr(SboxAppVariant.kitchenApp ? 'Âm thanh & máy in' : 'Máy in KDS'),
                      style: TextStyle(
                          color: _ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 18)),
                  SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Đọc món cần chế biến'),
                        style: TextStyle(color: _ink)),
                    subtitle: Text(
                      tr('Tự đọc món mới. Chạm loa trên cột Đang làm / Xong để đọc lại. Nút chỉnh giọng để chọn giọng mượt và tốc độ.'),
                      style: TextStyle(color: _muted),
                    ),
                    value: _voiceOn,
                    onChanged: (v) {
                      setLocal(() => _voiceOn = v);
                      setState(() => _voiceOn = v);
                      unawaited(_saveKdsPrintPrefs());
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Chuông trước khi đọc'),
                        style: TextStyle(color: _ink)),
                    subtitle: Text(
                      tr('Kêu 1 tiếng chuông, rồi mới đọc tên món / số lượng.'),
                      style: TextStyle(color: _muted),
                    ),
                    value: _bellBeforeVoice,
                    onChanged: (v) {
                      setLocal(() => _bellBeforeVoice = v);
                      setState(() => _bellBeforeVoice = v);
                      unawaited(_saveKdsPrintPrefs());
                    },
                  ),
                  if (!SboxAppVariant.kitchenApp)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Ting khi in phiếu từ máy khác'),
                        style: TextStyle(color: _ink)),
                    subtitle: Text(
                      tr('Thiết bị này kêu ting khi in hộ phiếu bếp cho máy khác.'),
                      style: TextStyle(color: _muted),
                    ),
                    value: _printTingOn,
                    onChanged: (v) {
                      setLocal(() => _printTingOn = v);
                      setState(() => _printTingOn = v);
                      unawaited(_saveKdsPrintPrefs());
                    },
                  ),
                  SizedBox(height: 4),
                  Text(tr('Báo trễ món'),
                      style: TextStyle(
                          color: _ink, fontWeight: FontWeight.w700)),
                  Text(
                    tr('Chưa nhấn Đang làm quá số phút này thì tính là trễ.'),
                    style: TextStyle(color: _muted, fontSize: 12),
                  ),
                  SizedBox(height: 8),
                  Row(
                    children: [
                      IconButton(
                        tooltip: tr('Giảm'),
                        onPressed: _lateMinutes <= 1
                            ? null
                            : () {
                                final next = _lateMinutes - 1;
                                setLocal(() => _lateMinutes = next);
                                setState(() => _lateMinutes = next);
                                unawaited(_saveKdsPrintPrefs());
                              },
                        icon: Icon(Icons.remove_circle_outline),
                      ),
                      Text(
                        '$_lateMinutes ${tr('phút')}',
                        style: TextStyle(
                          color: _ink,
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                      ),
                      IconButton(
                        tooltip: tr('Tăng'),
                        onPressed: _lateMinutes >= 120
                            ? null
                            : () {
                                final next = _lateMinutes + 1;
                                setLocal(() => _lateMinutes = next);
                                setState(() => _lateMinutes = next);
                                unawaited(_saveKdsPrintPrefs());
                              },
                        icon: Icon(Icons.add_circle_outline),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final m in [5, 10, 15, 20, 30])
                        ChoiceChip(
                          label: Text('$m ${tr('phút')}'),
                          selected: _lateMinutes == m,
                          onSelected: (_) {
                            setLocal(() => _lateMinutes = m);
                            setState(() => _lateMinutes = m);
                            unawaited(_saveKdsPrintPrefs());
                          },
                        ),
                    ],
                  ),
                  Wrap(
                    spacing: 4,
                    children: [
                      TextButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          unawaited(
                            PosQrOrderVoiceAlert.instance.showSettingsSheet(context),
                          );
                        },
                        icon: Icon(Icons.tune, color: _accent),
                        label: Text(tr('Chọn giọng và tốc độ'),
                            style: TextStyle(color: _accent)),
                      ),
                      TextButton.icon(
                        onPressed: () => unawaited(_testSpeaker()),
                        icon: Icon(Icons.campaign_outlined, color: _accent),
                        label: Text(tr('Thử loa'),
                            style: TextStyle(color: _accent)),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Dùng bước Ra món'),
                        style: TextStyle(color: _ink)),
                    subtitle: Text(
                      tr('Trạm bấm Làm xong → món chờ ở màn «Ra món» (mọi trạm); người ra món bấm «Đã mang ra». Tắt: bấm Ra món là xong như cũ.'),
                      style: TextStyle(color: _muted),
                    ),
                    value: _expoStep,
                    onChanged: (v) {
                      setLocal(() => _expoStep = v);
                      unawaited(_setExpoStep(v));
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('In phiếu khi bấm Ra món'),
                        style: TextStyle(color: _ink)),
                    subtitle: Text(
                      tr('In rồi tự gỡ món khỏi bảng bếp'),
                      style: TextStyle(color: _muted),
                    ),
                    value: _printOnDone,
                    onChanged: (v) {
                      setLocal(() => _printOnDone = v);
                      setState(() => _printOnDone = v);
                      unawaited(_saveKdsPrintPrefs());
                    },
                  ),
                  SizedBox(height: 6),
                  Text(tr('Thêm máy in bếp trên máy này'),
                      style: TextStyle(
                          color: _ink, fontWeight: FontWeight.w700)),
                  SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            Navigator.pop(ctx);
                            final saved =
                                await PosKitchenDirectConnect.connectUsb(
                                    context);
                            if (saved == null || !mounted) return;
                            await _loadKdsPrintPrefs();
                            final id =
                                (saved.storePrinterId ?? saved.id).trim();
                            if (id.isNotEmpty) _kdsPrinterId = id;
                            if (mounted) setState(() {});
                            unawaited(_saveKdsPrintPrefs());
                          },
                          icon: Icon(PosUsbPrinter.usesWindowsSpooler ? Icons.print : Icons.usb, size: 18),
                          label: Text(tr(PosUsbPrinter.usesWindowsSpooler ? 'Máy in trên Windows' : 'USB nội bộ')),
                        ),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            Navigator.pop(ctx);
                            final saved =
                                await PosKitchenDirectConnect.connectLan(
                                    context);
                            if (saved == null || !mounted) return;
                            await _loadKdsPrintPrefs();
                            final id =
                                (saved.storePrinterId ?? saved.id).trim();
                            if (id.isNotEmpty) _kdsPrinterId = id;
                            if (mounted) setState(() {});
                            unawaited(_saveKdsPrintPrefs());
                          },
                          icon: Icon(Icons.wifi, size: 18),
                          label: Text(tr('LAN / WiFi')),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: 8),
                  // Máy Sunmi (T1 / T2 / V2s / K2) có máy in nhiệt gắn liền — in phiếu bếp ngay trên máy.
                  OutlinedButton.icon(
                    onPressed: () async {
                      Navigator.pop(ctx);
                      final saved =
                          await PosKitchenDirectConnect.connectSunmi(context);
                      if (saved == null || !mounted) return;
                      await _loadKdsPrintPrefs();
                      final id = (saved.storePrinterId ?? saved.id).trim();
                      if (id.isNotEmpty) _kdsPrinterId = id;
                      if (mounted) setState(() {});
                      unawaited(_saveKdsPrintPrefs());
                    },
                    icon: Icon(Icons.print_outlined, size: 18),
                    label: Text(tr('Máy in Sunmi gắn trên máy')),
                  ),
                  SizedBox(height: 10),
                  Text(tr('Kết nối máy in'),
                      style: TextStyle(
                          color: _ink, fontWeight: FontWeight.w700)),
                  SizedBox(height: 6),
                  if (_kdsPrinters.isEmpty)
                    Text(
                      tr('Thiết bị này chưa có máy in bếp. Thêm máy in USB, LAN hoặc máy in sẵn của Sunmi, hoặc chọn máy in thiết bị khác đã chia sẻ.'),
                      style: TextStyle(color: _muted),
                    )
                  else
                    DropdownButtonFormField<String?>(
                      isExpanded: true,
                      value: _kdsPrinters.any((p) => p.id == _kdsPrinterId)
                          ? _kdsPrinterId
                          : null,
                      hint: Text(tr('Chọn máy in bếp'),
                          style: TextStyle(color: _muted)),
                      dropdownColor: _sheet,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: _chipIdle,
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        for (final p in _kdsPrinters)
                          DropdownMenuItem(
                            value: p.id,
                            child: Text(
                              '${trLabel(p.name)}${p.isDeviceLocal ? tr(p.isSunmi ? ' · Sunmi trên máy' : ' · USB/LAN nội bộ') : ''}',
                              style: TextStyle(color: _ink),
                            ),
                          ),
                      ],
                      onChanged: (v) {
                        setLocal(() => _kdsPrinterId = v);
                        setState(() => _kdsPrinterId = v);
                        unawaited(_saveKdsPrintPrefs());
                      },
                    ),
                ],
              ),
              ),
            ),
          );
        });
      },
    );
  }

  Widget _buildBody(List<_KdsAgg> aggs) {
    if (_loading && _tickets.isEmpty) {
      return Center(
          child: CircularProgressIndicator(color: _chipOn));
    }
    if (_error != null) {
      return Center(
          child: Text(tr(_error!),
              style: TextStyle(color: Colors.redAccent)));
    }
    if (_view == _KdsView.expo) {
      return Stack(children: [
        _buildExpoGrid(),
        if (_busy)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(minHeight: 2, color: _chipOn, backgroundColor: Colors.transparent),
          ),
      ]);
    }
    if (_tickets.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.restaurant_outlined,
                size: 56, color: _muted),
            SizedBox(height: 12),
            Text(
              tr('Chưa có món báo bếp'),
              style: TextStyle(color: _muted, fontSize: 18),
            ),
          ],
        ),
      );
    }
    final scopedEmpty = _view == _KdsView.dish
        ? aggs.isEmpty
        : _visibleTickets.isEmpty;
    if (scopedEmpty) {
      final msg = _lateOnly && _noDishTables
          ? posStoreText('Không có bàn chưa làm món nào bị trễ')
          : _lateOnly
              ? tr('Không có món trễ')
              : _noDishTables
                  ? posStoreText('Không có bàn chưa làm món nào')
                  : tr('Không có món khớp bộ lọc');
      return Center(
        child: Text(msg, style: TextStyle(color: _muted, fontSize: 16)),
      );
    }
    return Stack(
      children: [
        _view == _KdsView.dish ? _buildDishGrid(aggs) : _buildTableGrid(),
        if (_busy)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(
              minHeight: 2,
              color: _chipOn,
              backgroundColor: Colors.transparent,
            ),
          ),
      ],
    );
  }

  /// Món còn phải làm (chưa ra, chưa hủy) — cùng cách đếm với thẻ món / thẻ bàn.
  static bool _isActive(_KdsItem i) => i.status != 'done' && i.status != 'voided';

  static double _activeQty(Iterable<_KdsItem> items) =>
      items.where(_isActive).fold(0.0, (a, i) => a + i.qty);

  int get _activeTicketCount => _tickets.where((t) => t.items.any(_isActive)).length;

  /// Ghi chú hiển thị: bỏ dòng món con combo («- 1 Trà sữa») — đã có danh sách món con riêng
  /// (trước hiện «• 15 Trà sữa · 15 Nem rán» rồi lại «- 1 Trà sữa» ngay dưới, bếp tưởng 2 món).
  /// Thẻ bàn: món giống nhau cùng trạng thái chờ làm / đang làm, không ghi chú riêng (topping, «ít đá»…)
  /// → một dòng cộng SL. Bàn gọi thêm nhiều lượt trước hiện 4 dòng «Combo ăn vặt» 2 · 1 · 1 · 2, bếp phải tự
  /// cộng. Món xong / hủy / có ghi chú vẫn tách riêng.
  /// Trả về (dòng hiển thị, khóa các món gốc) — bấm dòng gộp là đổi cả nhóm.
  List<(_KdsItem, List<String>)> _mergedRows(_KdsTicket t) {
    final out = <(_KdsItem, List<String>)>[];
    final at = <String, int>{};
    for (final i in t.items) {
      final key = (i.status == 'queued' || i.status == 'cooking') && _displayNote(i).isEmpty
          ? '${i.status}|${i.productName.trim().toLowerCase()}'
          : null;
      final k = key == null ? null : at[key];
      if (k != null) {
        final (m, keys) = out[k];
        out[k] = (_mergeItems(m, i), [...keys, i.key]);
        continue;
      }
      if (key != null) at[key] = out.length;
      out.add((i, [i.key]));
    }
    return out;
  }

  static _KdsItem _mergeItems(_KdsItem a, _KdsItem b) {
    final comps = <String, double>{for (final c in a.components) c.name: c.qty};
    for (final c in b.components) {
      comps[c.name] = (comps[c.name] ?? 0) + c.qty;
    }
    final sa = a.sentAt;
    final sb = b.sentAt;
    return _KdsItem(
      id: a.id,
      productId: a.productId,
      productName: a.productName,
      qty: a.qty + b.qty,
      sentQty: a.sentQty + b.sentQty,
      status: a.status,
      note: a.note,
      // Chờ lâu nhất của nhóm — món gọi trước quyết định trễ.
      sentAt: sa == null ? sb : (sb == null || sa.isBefore(sb) ? sa : sb),
      components: [for (final e in comps.entries) (name: e.key, qty: e.value)],
    );
  }

  static String _displayNote(_KdsItem i) => kdsNoteText(i.note, hideParts: i.components.isNotEmpty);

  /// Cách làm một phần: topping, ghi chú món, rồi ghi chú cả đơn (gõ trùng ở hai ô thì hiện một lần).
  static String _wayText(_KdsHit h) {
    final note = _displayNote(h.item);
    final order = h.ticket.orderNote;
    if (order.isEmpty || h.item.status == 'voided' || note.toLowerCase().contains(order.toLowerCase())) return note;
    return note.isEmpty ? order : '$note\n$order';
  }

  /// Ghi chú cả đơn nằm trên các món vì áp cho mọi món của đơn.
  Widget _orderNoteRow(String note) => Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(color: _orangeSoft, borderRadius: BorderRadius.circular(8)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.sticky_note_2_outlined, size: 15, color: _orange),
          const SizedBox(width: 6),
          Expanded(
            child: Text(note,
                style: TextStyle(color: _ink, fontSize: 13, height: 1.25, fontWeight: FontWeight.w700)),
          ),
        ]),
      );

  /// Lưới thẻ cao theo nội dung: mỗi hàng cao bằng thẻ cao nhất hàng đó. Trước cố định chiều cao —
  /// thẻ nhiều món bị cắt mất nút / che món (phải cuộn trong thẻ mới thấy), thẻ ít món thừa nửa trống.
  Widget _cardRows({
    required int count,
    required int columns,
    required Widget Function(int i) build,
    bool stretch = true,
  }) {
    final rows = (count / columns).ceil();
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      itemCount: rows,
      itemBuilder: (_, r) {
        final row = Row(
          crossAxisAlignment: stretch ? CrossAxisAlignment.stretch : CrossAxisAlignment.start,
          children: [
            for (var c = 0; c < columns; c++) ...[
              if (c > 0) const SizedBox(width: 12),
              Expanded(
                child: r * columns + c < count ? build(r * columns + c) : const SizedBox(),
              ),
            ],
          ],
        );
        return Padding(
          padding: EdgeInsets.only(top: r == 0 ? 0 : 12),
          child: stretch ? IntrinsicHeight(child: row) : row,
        );
      },
    );
  }

  Widget _buildDishGrid(List<_KdsAgg> aggs) {
    return LayoutBuilder(builder: (context, c) {
      // Chữ lớn → thẻ to hơn, ít cột hơn (không tràn chữ).
      final n = (c.maxWidth / (260 * _textScale)).floor().clamp(1, 7);
      return _cardRows(
        count: aggs.length,
        columns: n,
        build: (i) => ConstrainedBox(
          constraints: BoxConstraints(minHeight: 196 * _textScale),
          child: _dishCard(aggs[i], index: i),
        ),
      );
    });
  }

  Widget _statusBadge(String status) {
    final accent = _statusAccent(status);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: _tint(accent),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        _statusLabel(status),
        style: TextStyle(
          color: accent,
          fontWeight: FontWeight.w700,
          fontSize: 11,
        ),
      ),
    );
  }

  Widget _qtyBadge(String qty, String status, {bool fresh = false}) {
    return Container(
      width: 44,
      height: 44,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _tint(_statusAccent(status)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (fresh)
            Text(
              tr('MỚI'),
              style: TextStyle(
                color: _statusAccent(status),
                fontWeight: FontWeight.w800,
                fontSize: 7,
                height: 1,
              ),
            ),
          Text(
            qty,
            style: TextStyle(
              color: _statusAccent(status),
              fontWeight: FontWeight.w700,
              fontSize: 20,
              height: 1.05,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _prepActions({
    required VoidCallback onCook,
    required VoidCallback onDone,
    bool cooking = false,
  }) {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 40,
            child: FilledButton(
              onPressed: _busy || cooking ? null : onCook,
              // Nút phụ nhưng phải rõ: nền nhạt + viền / chữ màu trạng thái (Chờ làm = hổ phách).
              style: FilledButton.styleFrom(
                backgroundColor: _tint(_orange),
                foregroundColor: _orange,
                disabledBackgroundColor: _tint(_blue),
                disabledForegroundColor: _blue,
                side: BorderSide(color: (cooking ? _blue : _orange).withOpacity(0.75), width: 1.5),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                elevation: 0,
                padding: EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(
                tr(cooking ? 'Đang làm…' : 'Bắt đầu làm'),
                textAlign: TextAlign.center,
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              ),
            ),
          ),
        ),
        SizedBox(width: 8),
        Expanded(
          child: _primaryCta(
            label: _finishLabel,
            color: _green,
            icon: Icons.restaurant,
            onTap: onDone,
          ),
        ),
      ],
    );
  }

  Widget _primaryCta({
    required String label,
    required Color color,
    required VoidCallback? onTap,
    IconData icon = Icons.check,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 40,
      child: FilledButton.icon(
        onPressed: _busy ? null : onTap,
        icon: Icon(icon, size: 16),
        label: Text(
          label,
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        style: FilledButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          disabledBackgroundColor: color,
          disabledForegroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          elevation: 0,
        ),
      ),
    );
  }

  Widget _dishCard(_KdsAgg a, {int index = -1}) {
    final selected = _kbdUsed && index >= 0 && index == _sel;
    final voided = a.hits.every((h) => _isVoided(h.item));
    final status = _aggVisualStatus(a);
    final fresh = _aggIsFresh(a);
    // Bàn kèm SL («Bàn 02 ×2») — trước chỉ tên bàn, 1 dòng cắt «Bàn …».
    final perTable = <String, double>{};
    for (final h in a.hits) {
      if (_isVoided(h.item)) continue;
      final k = h.ticket.shortTable;
      perTable[k] = (perTable[k] ?? 0) + h.item.qty;
    }
    final tables = a.tableLabels;
    final tablesText = perTable.isEmpty
        ? tables.join(' · ')
        : perTable.entries.map((e) => '${e.key} ×${_qtyFmt.format(e.value)}').join(' · ');
    // Mỗi cách làm một dòng, đủ topping và ghi chú. Trước chỉ hiện một dòng nên topping thứ hai bị khuất, bếp làm thiếu.
    final ways = <String, double>{};
    for (final h in a.hits) {
      final way = _wayText(h);
      ways[way] = (ways[way] ?? 0) + h.item.qty;
    }
    final sub = tables.length > 1
        ? '${tables.length} ${posStoreText('bàn')}'
        : '${_qtyFmt.format(a.qty)} ${tr('phần')}';
    // Combo gộp nhiều bàn: cộng món con (5 combo → «5 Trà sữa · 5 Nem rán») — bếp làm theo món con.
    final parts = <String, double>{};
    for (final h in a.hits) {
      if (_isVoided(h.item)) continue;
      for (final c in h.item.components) {
        parts[c.name] = (parts[c.name] ?? 0) + c.qty;
      }
    }
    final late =
        a.hits.any((h) => _itemIsLate(h.item, h.ticket, DateTime.now()));
    final stripe = _waitStripe(a.oldest, allDone: status == 'ready', voided: voided);
    return Material(
      color: _statusSoft(status),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: selected ? _ink : fresh ? _accent : (late ? _late.withOpacity(0.55) : _line),
          width: selected ? 3 : (fresh || late ? 1.5 : 1),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openAggSheet(a),
        child: DecoratedBox(
          decoration: BoxDecoration(border: Border(top: BorderSide(color: stripe, width: 4))),
          child: Padding(
          padding: EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_kbdUsed && index >= 0 && index < 9) _keyIndexBadge(index),
                  _qtyBadge(_qtyFmt.format(a.qty), status, fresh: fresh),
                  SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                a.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: voided ? _voided : _ink,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                  height: 1.2,
                                  decoration: voided
                                      ? TextDecoration.lineThrough
                                      : null,
                                ),
                              ),
                            ),
                            _speakIconBtn(
                              tooltip: tr('Đọc nhóm này'),
                              onTap: () => _speakAgg(a),
                            ),
                          ],
                        ),
                        SizedBox(height: 4),
                        GestureDetector(
                          onTap: status == 'queued'
                              ? () => unawaited(_aggCook(a))
                              : null,
                          child: _statusBadge(status),
                        ),
                        SizedBox(height: 4),
                        Text(
                          sub,
                          style: TextStyle(
                            color: _muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        // Mỗi món con một dòng (như thẻ bàn) — trước gộp «10 Trà sữa · 10 Nem rán» rồi tự xuống dòng giữa tên.
                        for (final e in parts.entries)
                          Text(
                            '• ${_qtyFmt.format(e.value)} ${e.key}',
                              style: TextStyle(
                                color: _ink,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        for (final e in ways.entries)
                          if (e.key.isNotEmpty)
                            Text(
                              ways.length == 1
                                  ? e.key
                                  : '${_qtyFmt.format(e.value)} × ${e.key.replaceAll('\n', ' · ')}',
                              style: TextStyle(
                                color: _note,
                                fontSize: 12,
                                height: 1.25,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                      ],
                    ),
                  ),
                ],
              ),
              Spacer(),
              Row(
                children: [
                  Icon(Icons.table_restaurant_outlined,
                      size: 14, color: _muted),
                  SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      tablesText.isEmpty ? '—' : tablesText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: _muted, fontSize: 12),
                    ),
                  ),
                  Icon(Icons.schedule,
                      size: 14, color: late ? _late : _muted),
                  SizedBox(width: 4),
                  _KdsTickText(
                    tick: _nowTick,
                    style: TextStyle(
                      color: late ? _late : _muted,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                    builder: (now) => _waitShortAt(a.oldest, now),
                  ),
                ],
              ),
              SizedBox(height: 8),
              if (voided)
                _primaryCta(
                  label: tr('Đồng ý'),
                  color: _voided,
                  onTap: () => _ackVoids(
                    [for (final h in a.hits) if (_isVoided(h.item)) h.item.id],
                  ),
                )
              else if (status == 'ready')
                _primaryCta(
                  label: a.ready > 0 ? tr('Đã mang ra') : tr('ĐÃ HOÀN THÀNH'),
                  color: _green,
                  icon: a.ready > 0 ? Icons.room_service_outlined : Icons.check,
                  onTap: a.ready > 0 ? () => unawaited(_aggDone(a)) : null,
                )
              else
                _prepActions(
                  cooking: status == 'cooking',
                  onCook: () => _aggCook(a),
                  onDone: () => _aggDone(a),
                ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Widget _speakIconBtn(
      {required String tooltip, required VoidCallback onTap}) {
    return IconButton(
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(minWidth: 32, minHeight: 32),
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(
        Icons.volume_up,
        size: 20,
        color: _voiceOn ? _brand : _muted,
      ),
    );
  }

  Widget _sideBtn(String label, Color color, VoidCallback onTap) {
    final fg = Colors.white;
    return InkWell(
      onTap: _busy ? null : onTap,
      child: ColoredBox(
        color: color,
        child: Center(
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }

  void _openAggSheet(_KdsAgg initial) {
    final productName = initial.name;
    final voidedAgg = _aggVoided(initial);
    if (_voiceOn) _speakAgg(initial);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _sheet,
      isScrollControlled: true,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return ValueListenableBuilder<int>(
          valueListenable: _boardRev,
          builder: (ctx, _, __) {
            final a = _aggByName(productName, voided: voidedAgg);
            if (a == null || a.hits.isEmpty) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (ctx.mounted && Navigator.of(ctx).canPop()) {
                  Navigator.pop(ctx);
                }
              });
              return SizedBox(height: 8);
            }
            final hasLive = a.hits.any((h) => !_isVoided(h.item));
            final hasVoid = a.hits.any((h) => _isVoided(h.item));
            final c = _aggAccent(a);
            return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: _line,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                SizedBox(height: 12),
                Row(
                  children: [
                    Text(
                      _qtyFmt.format(a.qty),
                      style: TextStyle(
                        color: _ink,
                        fontWeight: FontWeight.w700,
                        fontSize: 36,
                      ),
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            a.name,
                            style: TextStyle(
                              color: _ink,
                              fontWeight: FontWeight.w700,
                              fontSize: 20,
                            ),
                          ),
                          _KdsTickText(
                            tick: _nowTick,
                            style: TextStyle(color: c, fontWeight: FontWeight.w700),
                            builder: (now) =>
                                '${tr('Chờ')} ${_waitShortAt(a.oldest, now)}',
                          ),
                          SizedBox(height: 6),
                          _statusPillsFromHits(a.hits),
                        ],
                      ),
                    ),
                    _speakIconBtn(
                      tooltip: tr('Đọc nhóm này'),
                      onTap: () => _speakAgg(a),
                    ),
                  ],
                ),
                SizedBox(height: 12),
                if (hasLive)
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            unawaited(_aggCook(a));
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: _blue,
                            foregroundColor: Colors.white,
                            padding: EdgeInsets.symmetric(vertical: 14),
                          ),
                          child: Text(tr('Đang làm'),
                              style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            Navigator.pop(ctx);
                            unawaited(_aggDone(a));
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: _green,
                            foregroundColor: Colors.white,
                            padding: EdgeInsets.symmetric(vertical: 14),
                          ),
                          child: Text(_finishLabel,
                              style: TextStyle(fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
                if (hasLive) ...[
                  SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () {
                      final pid = a.hits
                          .map((h) => h.item.productId.trim())
                          .firstWhere((x) => x.isNotEmpty, orElse: () => '');
                      Navigator.pop(ctx);
                      unawaited(_markSoldOut(pid, a.name));
                    },
                    icon: Icon(Icons.block, color: _late, size: 18),
                    label: Text(tr('Hết món hôm nay'),
                        style: TextStyle(color: _late, fontWeight: FontWeight.w700)),
                    style: OutlinedButton.styleFrom(side: BorderSide(color: _late)),
                  ),
                ],
                if (hasVoid) ...[
                  if (hasLive) SizedBox(height: 8),
                  Text(tr('Món hủy — Đồng ý từng dòng'),
                      style: TextStyle(
                          color: _muted, fontWeight: FontWeight.w700)),
                ],
                SizedBox(height: 12),
                Text(posStoreText('Theo bàn'),
                    style: TextStyle(
                        color: _muted, fontWeight: FontWeight.w700)),
                SizedBox(height: 6),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.4,
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: a.hits.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: _line),
                    itemBuilder: (_, i) {
                      final h = a.hits[i];
                      final sent = h.item.sentAt ?? h.ticket.sentAt;
                      final voided = _isVoided(h.item);
                      final hc = _waitColor(sent, status: h.item.status);
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${_qtyFmt.format(h.item.qty)}×  ${h.ticket.title}',
                          style: TextStyle(
                            color: voided ? _voided : _ink,
                            fontWeight: FontWeight.w700,
                            decoration:
                                voided ? TextDecoration.lineThrough : null,
                            decorationColor: _voided,
                          ),
                        ),
                        subtitle: _KdsTickText(
                          tick: _nowTick,
                          style: TextStyle(color: hc),
                          builder: (now) => [
                            if (!voided) _waitShortAt(sent, now),
                            _statusLabel(h.item.status),
                            if (h.item.components.isNotEmpty)
                              h.item.components.map((c) => '${_qtyFmt.format(c.qty)} ${c.name}').join(', '),
                            if (_wayText(h).isNotEmpty) _wayText(h),
                          ].join(' · '),
                        ),
                        trailing: voided
                            ? _miniAct(
                                tr('Đồng ý'),
                                _voided,
                                () => _ackVoids([h.item.id]),
                              )
                            : Wrap(
                                spacing: 6,
                                children: [
                                  if (h.item.status == 'queued')
                                    _miniAct(tr('Đang làm'), _cooking,
                                        () => _setLine(h.item, 'cooking')),
                                  if (h.item.status == 'ready')
                                    _miniAct(tr('Đã mang ra'), _ready,
                                        () => _setLine(h.item, 'done'))
                                  else if (h.item.status != 'done')
                                    _miniAct(_finishLabel, _ready,
                                        () => _setLine(h.item, _finishStatus)),
                                ],
                              ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
          },
        );
      },
    );
  }

  Widget _miniAct(String label, Color color, VoidCallback onTap) {
    final fg = Colors.white;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(label,
            style: TextStyle(color: fg, fontWeight: FontWeight.w700)),
      ),
    );
  }

  Widget _buildTableGrid() {
    return LayoutBuilder(builder: (context, c) {
      final n = (c.maxWidth / (290 * _textScale)).floor().clamp(1, 7);
      final list = _visibleTickets;
      // Thẻ bàn cao theo món của chính nó: bàn dài không đẩy nút «Đang làm / Ra món» của bàn ngắn xuống đáy.
      return _cardRows(count: list.length, columns: n, stretch: false, build: (i) => _ticketCard(list[i], index: i));
    });
  }

  String _ticketVisualStatus(_KdsTicket t) {
    if (t.items.isNotEmpty && t.items.every(_isVoided)) return 'voided';
    if (t.items.any((i) => i.status == 'queued')) return 'queued';
    if (t.items.any((i) => i.status == 'cooking')) return 'cooking';
    if (t.items.any((i) => i.status == 'ready' || i.status == 'done')) {
      return 'ready';
    }
    return 'queued';
  }

  Widget _ticketCard(_KdsTicket t, {int index = -1}) {
    final selected = _kbdUsed && index >= 0 && index == _sel;
    final oldest = t.oldest;
    final allVoided = t.items.isNotEmpty && t.items.every(_isVoided);
    final status = _ticketVisualStatus(t);
    final activeQty = _activeQty(t.items);
    final fresh = t.items.any((i) => _itemIsFresh(i, t));
    final late = t.items.any((i) => _itemIsLate(i, t, DateTime.now()));
    final stripe = _waitStripe(oldest, allDone: status == 'ready', voided: allVoided);
    final area = (t.areaName ?? '').trim();
    return Material(
      color: _statusSoft(status),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: selected ? _ink : fresh ? _accent : (late ? _late.withOpacity(0.55) : _line),
          width: selected ? 3 : (fresh || late ? 1.5 : 1),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Đầu thẻ đổi màu theo thời gian chờ: bàn · khu · số phút — nhìn từ xa biết bàn nào gấp.
          Container(
            decoration: BoxDecoration(
              color: _ticketHead,
              border: Border(
                left: BorderSide(color: stripe, width: 5),
                bottom: BorderSide(color: _line),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
            child: Row(children: [
              if (_kbdUsed && index >= 0 && index < 9) _keyIndexBadge(index),
              Expanded(
                child: Text(
                  [t.title, if (area.isNotEmpty && !t.title.contains(area)) area].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: _tint(stripe), borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.schedule, size: 14, color: stripe),
                  const SizedBox(width: 4),
                  _KdsTickText(
                    tick: _nowTick,
                    style: TextStyle(
                      color: stripe,
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                    builder: (now) => _waitShortAt(oldest, now),
                  ),
                ]),
              ),
            ]),
          ),
          Padding(
        padding: EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    [
                      if ((t.orderNo ?? '').isNotEmpty) t.orderNo!,
                      if ((t.customerName ?? '').trim().isNotEmpty) t.customerName!.trim(),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _ink,
                      fontWeight: FontWeight.w700,
                      fontSize: 16,
                    ),
                  ),
                ),
                _orderTypeBadge(t),
                // Số món còn phải làm của bàn — trước thẻ bàn không có.
                if (activeQty > 0)
                  Container(
                    margin: const EdgeInsets.only(left: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: _statusAccent(status).withOpacity(0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_qtyFmt.format(activeQty)} ${tr('món')}',
                      style: TextStyle(
                        color: _statusAccent(status),
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                  ),
                _speakIconBtn(
                  tooltip: posStoreText('Đọc bàn này', place: t.title),
                  onTap: () => _speakTicket(t),
                ),
              ],
            ),
            if (t.orderNote.isNotEmpty) _orderNoteRow(t.orderNote),
            // Đủ mọi món (trước chỉ 4 món + «+ N» nằm trong vùng cuộn ngầm, bếp không thấy).
            for (final (item, keys) in _mergedRows(t)) _itemRow(item, t, keys: keys),
            SizedBox(height: 8),
            if (allVoided)
              _primaryCta(
                label: tr('Đồng ý'),
                color: _voided,
                onTap: () => _ackVoids(
                  [for (final i in t.items) if (_isVoided(i)) i.id],
                ),
              )
            else if (status == 'ready')
              _primaryCta(
                label: t.items.any((i) => i.status == 'ready') ? tr('Đã mang ra') : tr('ĐÃ HOÀN THÀNH'),
                color: _green,
                icon: t.items.any((i) => i.status == 'ready') ? Icons.room_service_outlined : Icons.check,
                onTap: t.items.any((i) => i.status == 'ready') ? () => unawaited(_setTicketDone(t)) : null,
              )
            else
              _prepActions(
                cooking: status == 'cooking',
                onCook: () => _setTicketCooking(t),
                onDone: () => _setTicketDone(t),
              ),
          ],
        ),
      ),
        ],
      ),
    );
  }

  Widget _itemRow(_KdsItem item, _KdsTicket ticket, {List<String>? keys}) {
    final sent = item.sentAt ?? ticket.sentAt;
    final voided = _isVoided(item);
    final tone = _toneFor(item.status, sent);
    final note = _displayNote(item);
    final fresh = _itemIsFresh(item, ticket);
    return InkWell(
      onTap: voided
          ? null
          : () {
              final next = switch (item.status) {
                'queued' => 'cooking',
                'cooking' => _finishStatus,
                'ready' => 'done',
                _ => 'cooking',
              };
              unawaited(_setLines(keys ?? [item.key], next));
            },
      // Nhấn giữ: báo hết món hôm nay.
      onLongPress: voided ? null : () => unawaited(_markSoldOut(item.productId, item.productName)),
      child: Container(
        margin: EdgeInsets.symmetric(vertical: 3),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: fresh
              ? Border.all(color: _freshGlow, width: 1.5)
              : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 52,
              color: _tint(tone.bg),
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (fresh)
                    Text(
                      tr('MỚI'),
                      style: TextStyle(
                        color: tone.bg,
                        fontWeight: FontWeight.w700,
                        fontSize: 8,
                        letterSpacing: 0.4,
                      ),
                    ),
                  Text(
                    _qtyFmt.format(item.qty),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: tone.bg,
                      fontWeight: FontWeight.w800,
                      fontSize: 20,
                      height: 1.05,
                      decoration: voided ? TextDecoration.lineThrough : null,
                      decorationColor: tone.bg,
                      decorationThickness: 2.2,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ColoredBox(
                color: _namePanel,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(8, 6, 8, 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.productName,
                              softWrap: true,
                              style: TextStyle(
                                color: voided ? _voided : _ink,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                height: 1.2,
                                decoration: voided
                                    ? TextDecoration.lineThrough
                                    : null,
                                decorationColor: _voided,
                                decorationThickness: 2.2,
                              ),
                            ),
                            for (final c in item.components)
                              Padding(
                                padding: const EdgeInsets.only(top: 1),
                                child: Text(
                                  '• ${_qtyFmt.format(c.qty)} ${c.name}',
                                  softWrap: true,
                                  style: TextStyle(
                                    color: voided ? _voided : _ink,
                                    fontSize: 12.5,
                                    height: 1.25,
                                    fontWeight: FontWeight.w600,
                                    decoration: voided ? TextDecoration.lineThrough : null,
                                    decorationColor: _voided,
                                  ),
                                ),
                              ),
                            if (note.isNotEmpty) ...[
                              SizedBox(height: 2),
                              Text(
                                note,
                                softWrap: true,
                                style: TextStyle(
                                  color: _note,
                                  fontSize: 11,
                                  height: 1.25,
                                  fontWeight: FontWeight.w600,
                                  decoration: voided
                                      ? TextDecoration.lineThrough
                                      : null,
                                  decorationColor: _voided,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(width: 6),
                      if (voided)
                        _miniAct(
                          tr('Đồng ý'),
                          _voided,
                          () => _ackVoids([item.id]),
                        )
                      else
                        _KdsTickText(
                          tick: _nowTick,
                          style: TextStyle(
                            color: _muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                          builder: (now) => _waitShortAt(sent, now),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }

  // ───────────────────────── Trạm bếp · chi nhánh ─────────────────────────

  /// Trạm gửi lên máy chủ — màn Ra món xem mọi trạm.
  String? get _fetchStationId => _view == _KdsView.expo ? null : _stationId;

  bool _stationMatches(_KdsStation s, String id) => s.id == id || s.printerIds.contains(id);

  String get _stationLabel {
    final id = _stationId;
    if (id == null) return tr('Tất cả món');
    for (final s in _stations) {
      if (_stationMatches(s, id)) return s.name;
    }
    return tr('Trạm đã chọn');
  }

  String get _branchLabel {
    final id = _branchId;
    if (id == null) return tr('Theo chi nhánh đang chọn');
    for (final b in _branchOptions) {
      if (b.id == id) return b.name;
    }
    return tr('Chi nhánh đã chọn');
  }

  /// Tài khoản bếp không xem được sơ đồ nên máy chủ gửi kèm ngành và loại ô: có thì mới gọi đúng «phòng», «ghế».
  /// Máy chủ cũ không gửi thì giữ như đang có.
  bool _usePlaces(Object? data) {
    if (data is! Map || data['sellProfile'] == null || data['places'] is! List) return false;
    PosSellSettingsHelper.lastProfile = PosSellProfile.parse('${data['sellProfile']}');
    posKnownResources = [
      for (final e in data['places'] as List)
        if (e is Map) PosServiceResourceDto.fromJson(Map<String, dynamic>.from(e)),
    ];
    return true;
  }

  /// Danh sách trạm (máy in bếp) + chi nhánh. Trạm / chi nhánh đã lưu không còn → về «Tất cả» / theo phiên.
  Future<void> _loadStations() async {
    final res = await _api.getPosKdsStations();
    if (!mounted || res['isSuccess'] != true) return;
    final data = res['data'];
    if (data is! Map) return;
    final hasPlaces = _usePlaces(data);
    final rawStations = data['stations'] ?? data['Stations'];
    final rawBranches = data['branches'] ?? data['Branches'];
    final stations = <_KdsStation>[
      if (rawStations is List)
        for (final e in rawStations)
          if (e is Map) _KdsStation.fromJson(Map<String, dynamic>.from(e)),
    ]..removeWhere((s) => s.id.isEmpty);
    final branches = <_KdsBranchOpt>[
      if (rawBranches is List)
        for (final e in rawBranches)
          if (e is Map) _KdsBranchOpt.fromJson(Map<String, dynamic>.from(e)),
    ]..removeWhere((b) => b.id.isEmpty);
    var reload = false;
    final st = _stationId;
    if (st != null && rawStations is List && !stations.any((s) => _stationMatches(s, st))) {
      _stationId = null;
      reload = true;
    }
    final br = _branchId;
    // Máy chủ cũ không trả «branches» → giữ nguyên lựa chọn.
    if (br != null && rawBranches is List && !branches.any((b) => b.id == br)) {
      _branchId = null;
      ApiService.kdsBranchId = null;
      reload = true;
    }
    setState(() {
      _stations = stations;
      _branchOptions = branches;
    });
    if (reload) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kKdsStationPrefKey, _stationId ?? '');
      await prefs.setString(kKdsBranchPrefKey, _branchId ?? '');
      _resetBoard();
    }
    if (hasPlaces) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _kKdsPlacesKey, jsonEncode({'sellProfile': data['sellProfile'], 'places': data['places']}));
    }
  }

  /// Đổi trạm / chi nhánh / màn Ra món: bỏ vé đang hiện, không đọc lại món cũ như món mới.
  void _resetBoard() {
    _voiceSeeded = false;
    _voidSeeded = false;
    _lastReadyQty = -1;
    _lastFinished = {};
    _lastBumpedOrderId = null;
    _sel = -1;
    if (mounted) {
      setState(() {
        _tickets = [];
        _loading = true;
      });
    }
    unawaited(_loadTickets(silent: true));
  }

  void _switchView(_KdsView v) {
    if (v == _view) return;
    final crossExpo = v == _KdsView.expo || _view == _KdsView.expo;
    setState(() {
      _view = v;
      _sel = -1;
    });
    unawaited(_saveKdsPrintPrefs());
    if (crossExpo) _resetBoard();
  }

  Future<void> _setStation(String? id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kKdsStationPrefKey, id ?? '');
    if (!mounted) return;
    setState(() => _stationId = _kdsNonEmpty(id));
    _resetBoard();
  }

  Future<void> _setBranch(String? id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kKdsBranchPrefKey, id ?? '');
    if (!mounted) return;
    setState(() => _branchId = _kdsNonEmpty(id));
    ApiService.kdsBranchId = _branchId;
    unawaited(_loadStations());
    _resetBoard();
  }

  Future<void> _setExpoStep(bool on) async {
    setState(() {
      _expoStep = on;
      if (!on && _view == _KdsView.expo) _view = _KdsView.dish;
    });
    await _saveKdsPrintPrefs();
    _resetBoard();
  }

  Widget _stationChip() {
    final on = _stationId != null;
    return InkWell(
      onTap: () => unawaited(_openStationPicker()),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(maxWidth: 200),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: on ? _chipOn.withOpacity(0.14) : _chipIdle,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: on ? _chipOn : _line),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.room_service_outlined, size: 16, color: on ? _chipOn : _muted),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              _view == _KdsView.expo ? tr('Mọi trạm') : _stationLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: on ? _chipOn : _ink, fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ),
          Icon(Icons.arrow_drop_down, size: 18, color: _muted),
        ]),
      ),
    );
  }

  Future<void> _openStationPicker() async {
    if (_stations.isEmpty) await _loadStations();
    if (!mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: Text(tr('Trạm của màn bếp này'),
                    style: TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 18)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(
                  tr('Chỉ hiện món in ra máy in của trạm. Món chưa gán máy in hiện ở trạm mặc định; phiếu hủy đi theo trạm của món.'),
                  style: TextStyle(color: _muted),
                ),
              ),
              _pickTile(ctx, '', tr('Tất cả món'), tr('Mọi trạm'), _stationId == null),
              for (final s in _stations)
                _pickTile(
                  ctx,
                  s.id,
                  s.name,
                  [
                    if (s.place.isNotEmpty) s.place,
                    if (s.takesUnassigned) tr('nhận món chưa gán máy in'),
                    if (s.copyAll) tr('bản sao mọi món'),
                  ].join(' · '),
                  _stationId != null && _stationMatches(s, _stationId!),
                ),
              if (_stations.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(tr('Cửa hàng chưa có máy in bếp — màn bếp hiện mọi món.'),
                      style: TextStyle(color: _muted)),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    final next = _kdsNonEmpty(picked);
    if (next == _stationId) return;
    await _setStation(next);
  }

  Future<void> _openBranchPicker() async {
    if (_branchOptions.isEmpty) await _loadStations();
    if (!mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _sheet,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Text(tr('Chi nhánh của màn bếp này'),
                    style: TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 18)),
              ),
              _pickTile(ctx, '', tr('Theo chi nhánh đang chọn'), tr('Theo phiên đăng nhập'), _branchId == null),
              for (final b in _branchOptions)
                _pickTile(ctx, b.id, b.name, b.isHeadquarter ? tr('Trụ sở') : '', _branchId == b.id),
            ],
          ),
        ),
      ),
    );
    if (picked == null) return;
    final next = _kdsNonEmpty(picked);
    if (next == _branchId) return;
    await _setBranch(next);
  }

  Widget _pickTile(BuildContext ctx, String value, String title, String subtitle, bool selected) {
    return ListTile(
      onTap: () => Navigator.pop(ctx, value),
      leading: Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
          color: selected ? _chipOn : _muted),
      title: Text(title, style: TextStyle(color: _ink, fontWeight: FontWeight.w700)),
      subtitle: subtitle.isEmpty ? null : Text(subtitle, style: TextStyle(color: _muted)),
    );
  }

  // ───────────────────────── Mất mạng: dữ liệu lưu + hàng đợi ─────────────────────────

  static bool _isOfflineRes(Map<String, dynamic> res) {
    final kind = res['errorKind']?.toString();
    if (kind == 'network' || kind == 'timeout') return true;
    final code = res['statusCode'];
    return code == 502 || code == 503 || code == 504;
  }

  String get _cacheScope => '${_fetchStationId ?? ''}|${_branchId ?? ''}|${_view == _KdsView.expo ? 'expo' : ''}';

  Future<void> _saveCache(List raw) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kKdsCacheKey,
        jsonEncode({'scope': _cacheScope, 'at': DateTime.now().toIso8601String(), 'tickets': raw}),
      );
    } catch (_) {}
  }

  /// Parse + bỏ phiếu hủy đã Đồng ý + áp thao tác chờ gửi + ẩn món chờ mang ra ở trạm + sắp xếp.
  List<_KdsTicket> _prepareTickets(List raw) {
    var tickets = <_KdsTicket>[
      for (final e in raw)
        if (e is Map) _KdsTicket.fromJson(Map<String, dynamic>.from(e)),
    ];
    _pruneAckedVoidIds(tickets);
    tickets = _withoutAckedVoids(tickets);
    tickets = _applyPendingOps(tickets);
    if (_view == _KdsView.expo) {
      // Ra món: vé có món đã làm xong, chờ mang ra.
      tickets = tickets.where((t) => t.items.any((i) => i.status == 'ready')).toList();
    } else if (_expoStep) {
      // Trạm dùng bước Ra món: món đã Làm xong rời bảng trạm (nằm ở màn Ra món).
      final out = <_KdsTicket>[];
      for (final t in tickets) {
        final items = t.items.where((i) => i.status != 'ready').toList();
        if (items.isEmpty) continue;
        out.add(items.length == t.items.length ? t : _ticketWithItems(t, items));
      }
      tickets = out;
    }
    tickets.sort((a, b) => _newestFirst ? b.oldest.compareTo(a.oldest) : a.oldest.compareTo(b.oldest));
    return tickets;
  }

  /// Không tải được vì mất mạng: giữ vé đang hiện, hoặc lấy bản lưu trên máy (cùng trạm / chi nhánh).
  Future<void> _showOffline(String? message) async {
    var tickets = _tickets;
    var at = _dataAt;
    if (tickets.isEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        final s = prefs.getString(_kKdsCacheKey);
        if (s != null) {
          final j = jsonDecode(s);
          if (j is Map && j['scope'] == _cacheScope && j['tickets'] is List) {
            tickets = _prepareTickets(j['tickets'] as List);
            at = DateTime.tryParse('${j['at']}');
          }
        }
      } catch (_) {}
    } else {
      tickets = _applyPendingOps(tickets);
    }
    if (!mounted) return;
    setState(() {
      _offline = true;
      _loading = false;
      _tickets = tickets;
      _dataAt = at;
      _error = tickets.isEmpty && at == null ? (message ?? tr('Mất kết nối')) : null;
    });
    _boardRev.value++;
  }

  Future<void> _loadPendingOps() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(_kKdsPendingKey);
      if (s == null) return;
      final j = jsonDecode(s);
      if (j is List) {
        _pendingOps = [for (final e in j) if (e is Map) Map<String, dynamic>.from(e)];
      }
    } catch (_) {}
  }

  Future<void> _savePendingOps() async {
    final prefs = await SharedPreferences.getInstance();
    if (_pendingOps.isEmpty) {
      await prefs.remove(_kKdsPendingKey);
    } else {
      await prefs.setString(_kKdsPendingKey, jsonEncode(_pendingOps));
    }
  }

  Future<void> _queueOp(Map<String, dynamic> op) async {
    op['branchId'] = _branchId;
    op['at'] = DateTime.now().toIso8601String();
    _pendingOps = [..._pendingOps, op];
    await _savePendingOps();
    if (!mounted) return;
    setState(() {
      _offline = true;
      _tickets = _applyPendingOps(_tickets);
      if (_expoStep && _view != _KdsView.expo) {
        // Trạm dùng bước Ra món: món vừa Làm xong rời bảng trạm ngay.
        _tickets = [
          for (final t in _tickets)
            if (t.items.any((i) => i.status != 'ready'))
              _ticketWithItems(t, t.items.where((i) => i.status != 'ready').toList()),
        ];
      }
    });
    _boardRev.value++;
  }

  /// Áp thao tác chờ gửi lên dữ liệu đang hiện (bếp thấy ngay kết quả bấm).
  List<_KdsTicket> _applyPendingOps(List<_KdsTicket> tickets) {
    if (_pendingOps.isEmpty) return tickets;
    final (:status, :gone) = kdsPendingView(_pendingOps);
    final out = <_KdsTicket>[];
    for (final t in tickets) {
      final items = <_KdsItem>[];
      var changed = false;
      for (final i in t.items) {
        if (gone.contains(i.id)) {
          changed = true;
          continue;
        }
        final op = status[i.key];
        final s = op?.status;
        if (s == 'done') {
          changed = true;
          continue;
        }
        if (s != null && s != i.status) {
          items.add(i.withStatus(s, keep: op?.keep));
          changed = true;
        } else {
          items.add(i);
        }
      }
      if (items.isEmpty) continue;
      out.add(changed ? _ticketWithItems(t, items) : t);
    }
    return out;
  }

  /// Gửi lại thao tác lúc mất mạng theo thứ tự. Mất mạng tiếp → dừng, giữ hàng đợi.
  /// Máy chủ từ chối (vé đã đổi / đã hủy / không còn) → bỏ thao tác đó, báo bếp.
  Future<void> _flushPending() async {
    if (_flushing || _pendingOps.isEmpty) return;
    _flushing = true;
    var dropped = 0;
    try {
      while (_pendingOps.isNotEmpty) {
        final op = _pendingOps.first;
        final ids = kdsOpList(op, 'ids');
        // Thao tác bấm ở chi nhánh khác (đã đổi chi nhánh máy bếp) → bỏ.
        if ((op['branchId'] as String?) != _branchId || ids.isEmpty) {
          _pendingOps = _pendingOps.sublist(1);
          dropped++;
          continue;
        }
        Map<String, dynamic> res;
        if (op['kind'] == 'ack') {
          res = await _api.ackPosKdsVoids(ids);
        } else {
          res = await _sendPrep(ids, '${op['status']}',
              seen: kdsOpQty(op, 'seen'), keep: kdsOpQty(op, 'keep'), cookOnly: kdsOpList(op, 'cookOnly'));
        }
        if (res['isSuccess'] != true && _isOfflineRes(res)) break;
        if (res['isSuccess'] != true) dropped++;
        _pendingOps = _pendingOps.sublist(1);
        await _savePendingOps();
      }
      await _savePendingOps();
    } finally {
      _flushing = false;
    }
    if (dropped > 0) {
      NotificationOverlayManager().showWarning(
        title: 'KDS',
        message: '$dropped ${tr('thao tác lúc mất mạng không gửi được vì vé đã thay đổi — đã bỏ qua')}',
        relatedEntityType: kPosKdsNotifyKind,
      );
    }
  }

  Widget _offlineBanner() {
    final at = _dataAt;
    final n = _pendingOps.length;
    return Material(
      color: _late.withOpacity(0.14),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        child: Row(children: [
          Icon(Icons.cloud_off, size: 18, color: _late),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              [
                at == null
                    ? tr('Mất kết nối')
                    : '${tr('Mất kết nối – dữ liệu lúc')} ${DateFormat('HH:mm').format(at)}',
                if (n > 0) '$n ${tr('thao tác chờ gửi')}',
              ].join(' · '),
              style: TextStyle(color: _late, fontWeight: FontWeight.w700),
            ),
          ),
          TextButton(
            onPressed: () => unawaited(_loadTickets(silent: true)),
            child: Text(tr('Thử lại'), style: TextStyle(color: _late, fontWeight: FontWeight.w700)),
          ),
        ]),
      ),
    );
  }

  // ───────────────────────── Màn Ra món (expo) ─────────────────────────

  List<_KdsTicket> get _expoTickets =>
      _tickets.where((t) => t.items.any((i) => i.status == 'ready')).toList();

  Widget _buildExpoGrid() {
    final list = _expoTickets;
    if (list.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.room_service_outlined, size: 56, color: _muted),
          const SizedBox(height: 12),
          Text(tr('Chưa có món chờ mang ra'), style: TextStyle(color: _muted, fontSize: 18)),
        ]),
      );
    }
    return LayoutBuilder(builder: (context, c) {
      final n = (c.maxWidth / (290 * _textScale)).floor().clamp(1, 7);
      return _cardRows(count: list.length, columns: n, stretch: false, build: (i) => _expoCard(list[i], index: i));
    });
  }

  Future<void> _deliverTicket(_KdsTicket t) async {
    final keys = [for (final i in t.items) if (i.status == 'ready') i.key];
    if (keys.isEmpty) return;
    await _setLines(keys, 'done');
  }

  Widget _expoCard(_KdsTicket t, {int index = -1}) {
    final selected = _kbdUsed && index >= 0 && index == _sel;
    final ready = t.items.where((i) => i.status == 'ready').toList();
    final waiting = t.items.where((i) => i.status == 'queued' || i.status == 'cooking').toList();
    final readyQty = ready.fold<double>(0, (s, i) => s + i.qty);
    final area = (t.areaName ?? '').trim();
    return Material(
      color: _card,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: selected ? _ink : _green.withOpacity(0.55), width: selected ? 3 : 1.5),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              if (_kbdUsed && index >= 0 && index < 9) _keyIndexBadge(index),
              Expanded(
                child: Text(
                  [t.title, if (area.isNotEmpty && !t.title.contains(area)) area].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: _ink, fontWeight: FontWeight.w800, fontSize: 17),
                ),
              ),
              _orderTypeBadge(t),
            ]),
            if ((t.customerName ?? '').trim().isNotEmpty || (t.orderNo ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  [
                    if ((t.orderNo ?? '').isNotEmpty) t.orderNo!,
                    if ((t.customerName ?? '').trim().isNotEmpty) t.customerName!.trim(),
                  ].join(' · '),
                  style: TextStyle(color: _muted, fontWeight: FontWeight.w600),
                ),
              ),
            if (t.orderNote.isNotEmpty) _orderNoteRow(t.orderNote) else const SizedBox(height: 6),
            for (final i in ready)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(
                    width: 44,
                    child: Text(_qtyFmt.format(i.qty),
                        style: TextStyle(color: _green, fontWeight: FontWeight.w800, fontSize: 18)),
                  ),
                  Expanded(
                    child: Text(
                      [i.productName, if (_displayNote(i).isNotEmpty) _displayNote(i)].join('\n'),
                      style: TextStyle(color: _ink, fontWeight: FontWeight.w700, fontSize: 16),
                    ),
                  ),
                ]),
              ),
            if (waiting.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${tr('Còn chờ bếp')}: ${waiting.map((i) => '${_qtyFmt.format(i.qty)} ${i.productName}').join(' · ')}',
                  style: TextStyle(color: _orange, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 8),
            _primaryCta(
              label: '${tr('Đã mang ra')} (${_qtyFmt.format(readyQty)})',
              color: _green,
              icon: Icons.room_service_outlined,
              onTap: () => unawaited(_deliverTicket(t)),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────────── Loại đơn · thời gian chế biến ─────────────────────────

  (String, Color) _orderTypeLabel(String type, String place) => switch (type) {
        'dine_in' => (posStoreText('Tại bàn', place: place), _muted),
        'delivery' => (tr('Giao hàng'), _late),
        'qr' => (tr('QR'), _blue),
        'online' => (tr('Online'), _green),
        _ => (tr('Mang về'), _orange),
      };

  Widget _orderTypeBadge(_KdsTicket t) {
    final (label, color) = _orderTypeLabel(t.orderType, t.title);
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.5)),
      ),
      child: Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 12)),
    );
  }

  String _fmtPrep(int seconds) {
    if (seconds < 60) return '$seconds ${tr('giây')}';
    final m = seconds ~/ 60;
    if (m < 60) return '$m ${tr('phút')}';
    return '${m ~/ 60} ${tr('giờ')} ${m % 60} ${tr('phút')}';
  }

  /// Thẻ tóm tắt lịch sử: «TB hôm nay: x phút · trễ: y/z vé (≥ N phút)». Máy chủ cũ không trả stats → ẩn.
  Widget _prepStatsCard(dynamic stats) {
    if (stats is! Map) return const SizedBox.shrink();
    final tickets = (stats['tickets'] as num?)?.toInt() ?? 0;
    final avg = (stats['avgMinutes'] as num?)?.toDouble();
    final late = (stats['lateTickets'] as num?)?.toInt() ?? 0;
    final lateMin = (stats['lateMinutes'] as num?)?.toInt() ?? _lateMinutes;
    final text = tickets == 0 || avg == null
        ? tr('Hôm nay chưa có vé ra món')
        : '${tr('TB hôm nay')}: ${NumberFormat('#,##0.#', 'vi_VN').format(avg)} ${tr('phút')} · '
            '${trAs('trễ', 'Món làm trễ')}: $late/$tickets ${tr('vé')} (≥ $lateMin ${tr('phút')})';
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: (late > 0 ? _late : _green).withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Icon(Icons.timer_outlined, color: late > 0 ? _late : _green, size: 20),
        const SizedBox(width: 8),
        Expanded(child: Text(text, style: TextStyle(color: _ink, fontWeight: FontWeight.w700))),
      ]),
    );
  }

  // ───────────────────────── Hết món ─────────────────────────

  Future<void> _markSoldOut(String productId, String name) async {
    if (!_canKdsAct()) {
      _denyKdsAct();
      return;
    }
    if (productId.trim().isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'KDS',
        message: tr('Không xác định được món để báo hết'),
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _sheet,
        title: Text(tr('Hết món hôm nay'), style: TextStyle(color: _ink)),
        content: Text(
          '«$name» ${tr('sẽ bị khóa trên máy bán hàng tới hết ngày kinh doanh. Món đã báo bếp vẫn giữ trên màn.')}',
          style: TextStyle(color: _ink),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _late, foregroundColor: Colors.white),
            child: Text(tr('Báo hết món')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.setPosKdsProductSoldOut(productId, true);
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'KDS',
        message: res['message']?.toString() ?? tr('Không báo hết món được'),
        relatedEntityType: kPosKdsNotifyKind,
      );
      return;
    }
    NotificationOverlayManager().showSuccess(
      title: 'KDS',
      message: '${tr('Đã báo hết món')}: $name',
      relatedEntityType: kPosKdsNotifyKind,
    );
  }

  // ───────────────────────── Phím tắt / bump bar ─────────────────────────

  int get _navCount => switch (_view) {
        _KdsView.dish => _visibleAggs.length,
        _KdsView.table => _visibleTickets.length,
        _KdsView.expo => _expoTickets.length,
      };

  KeyEventResult _onKdsKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    // Đang gõ trong ô nhập → không giành phím.
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary != node && primary.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    final n = _navCount;
    int? digit;
    const digits = [
      LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5, LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8, LogicalKeyboardKey.digit9,
    ];
    const pad = [
      LogicalKeyboardKey.numpad1, LogicalKeyboardKey.numpad2, LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad4, LogicalKeyboardKey.numpad5, LogicalKeyboardKey.numpad6,
      LogicalKeyboardKey.numpad7, LogicalKeyboardKey.numpad8, LogicalKeyboardKey.numpad9,
    ];
    if (digits.contains(k)) digit = digits.indexOf(k);
    if (pad.contains(k)) digit = pad.indexOf(k);
    final d = digit;
    if (d != null) {
      if (d < n) {
        setState(() {
          _kbdUsed = true;
          _sel = d;
        });
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowRight || k == LogicalKeyboardKey.arrowDown) {
      if (n > 0) {
        setState(() {
          _kbdUsed = true;
          _sel = _sel < 0 ? 0 : (_sel + 1) % n;
        });
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.arrowUp) {
      if (n > 0) {
        setState(() {
          _kbdUsed = true;
          _sel = _sel <= 0 ? n - 1 : _sel - 1;
        });
      }
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter || k == LogicalKeyboardKey.space) {
      if (e is KeyRepeatEvent) return KeyEventResult.handled;
      _kbdUsed = true;
      final i = _sel < 0 ? 0 : _sel;
      if (i < n) unawaited(_activateAt(i));
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.backspace) {
      if (e is KeyRepeatEvent) return KeyEventResult.handled;
      unawaited(_recall());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Enter / Space: làm xong thẻ đang chọn (phiếu hủy → Đồng ý; món chờ mang ra → Đã mang ra).
  Future<void> _activateAt(int i) async {
    switch (_view) {
      case _KdsView.dish:
        final aggs = _visibleAggs;
        if (i >= aggs.length) return;
        final a = aggs[i];
        if (a.hits.every((h) => _isVoided(h.item))) {
          await _ackVoids([for (final h in a.hits) h.item.id]);
        } else {
          await _aggDone(a);
        }
      case _KdsView.table:
        final list = _visibleTickets;
        if (i >= list.length) return;
        final t = list[i];
        if (t.items.isNotEmpty && t.items.every(_isVoided)) {
          await _ackVoids([for (final x in t.items) x.id]);
        } else {
          await _setTicketDone(t);
        }
      case _KdsView.expo:
        final list = _expoTickets;
        if (i >= list.length) return;
        await _deliverTicket(list[i]);
    }
    if (mounted) {
      final n = _navCount;
      setState(() => _sel = n == 0 ? -1 : _sel.clamp(0, n - 1));
    }
  }

  Widget _keyIndexBadge(int index) {
    final on = index == _sel;
    return Container(
      margin: const EdgeInsets.only(right: 8),
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on ? _ink : _chipIdle,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '${index + 1}',
        style: TextStyle(color: on ? _bg : _ink, fontWeight: FontWeight.w800, fontSize: 14),
      ),
    );
  }

  Future<void> _showShortcuts() async {
    Widget row(String keys, String what) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: 130,
              child: Text(keys, style: TextStyle(color: _ink, fontWeight: FontWeight.w800)),
            ),
            Expanded(child: Text(what, style: TextStyle(color: _muted))),
          ]),
        );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _sheet,
        title: Text(tr('Phím tắt / bump bar'), style: TextStyle(color: _ink)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          row('1 – 9', tr('Chọn thẻ thứ 1 – 9 trên màn')),
          row('← / →', tr('Chuyển sang thẻ trước / sau')),
          row('Enter · Space', tr('Thẻ đang chọn: làm xong (Ra món), Đồng ý phiếu hủy, hoặc Đã mang ra ở màn Ra món')),
          row('Backspace', tr('Gọi lại vé vừa ra món')),
          row(tr('Nhấn giữ món'), tr('Báo hết món hôm nay')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
        ],
      ),
    );
    _keyFocus.requestFocus();
  }

  String _statusLabel(String s) => switch (s) {
        'cooking' => tr('Đang làm'),
        'ready' => tr('Làm xong'),
        'done' => tr('Làm xong'),
        'voided' => tr('Hủy'),
        _ => tr('Chờ làm'),
      };
}

class _KdsTickText extends StatelessWidget {
  const _KdsTickText({
    required this.tick,
    required this.builder,
    this.style,
  });
  final ValueListenable<DateTime> tick;
  final String Function(DateTime now) builder;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DateTime>(
      valueListenable: tick,
      builder: (_, now, __) => Text(builder(now), style: style),
    );
  }
}

class _KdsHit {
  const _KdsHit({
    required this.ticket,
    required this.item,
    this.speakQty,
  });
  final _KdsTicket ticket;
  final _KdsItem item;
  /// SL đọc TTS (phần tăng); null → dùng item.qty.
  final double? speakQty;
}

class _KdsAgg {
  _KdsAgg({
    required this.name,
    required this.qty,
    required this.oldest,
    required this.hottest,
    required this.hits,
  });
  final String name;
  double qty;
  DateTime oldest;
  String hottest;
  final List<_KdsHit> hits;

  List<String> get tableLabels {
    final seen = <String>{};
    final out = <String>[];
    for (final h in hits) {
      final n = h.ticket.shortTable;
      if (seen.add(n)) out.add(n);
    }
    return out;
  }

  int get queued => hits.where((h) => h.item.status == 'queued').length;
  int get cooking => hits.where((h) => h.item.status == 'cooking').length;
  int get ready => hits.where((h) => h.item.status == 'ready').length;

  String statusSummary(String Function(String) t) {
    final voids = hits.where((h) => h.item.status == 'voided').length;
    final parts = <String>[];
    if (queued > 0) parts.add('$queued ${t('mới')}');
    if (cooking > 0) parts.add('$cooking ${t('làm')}');
    if (ready > 0) parts.add('$ready ${t('xong')}');
    if (voids > 0) parts.add('$voids ${t('hủy')}');
    return parts.join(' · ');
  }
}

class _KdsTicket {
  const _KdsTicket({
    required this.orderId,
    required this.sentAt,
    required this.status,
    required this.items,
    this.orderNo,
    this.tableName,
    this.areaName,
    this.channel,
    this.customerName,
    this.orderNote = '',
    this.orderType = 'takeaway',
    this.resourceId,
  });

  final String orderId;
  final String? orderNo;
  final String? tableName;
  final String? areaName;
  final String? channel;
  final String? customerName;

  /// Ô «Ghi chú đơn hàng» của máy bán. Phiếu bếp in giấy và tem đều có, màn bếp cũng phải có.
  final String orderNote;

  /// dine_in · takeaway · delivery · qr · online (máy chủ cũ không gửi → suy từ kênh / bàn).
  final String orderType;
  final String? resourceId;
  final DateTime sentAt;
  final String status;
  final List<_KdsItem> items;

  String get title {
    final table = (tableName ?? '').trim();
    final area = (areaName ?? '').trim();
    if (table.isEmpty) return orderNo ?? tr('Đơn');
    if (area.isEmpty) return table;
    // API đã ghép «Khu · Bàn» vào tableName — không ghép lần nữa («Khu QA · Khu QA · Bàn T2A»).
    if (table.toLowerCase().startsWith(area.toLowerCase())) return table;
    return '$area · $table';
  }

  String get shortTable {
    final table = (tableName ?? '').trim();
    if (table.isNotEmpty) return table;
    return orderNo ?? '?';
  }

  DateTime get oldest => items
      .map((i) => i.sentAt ?? sentAt)
      .fold<DateTime>(sentAt, (a, b) => a.isBefore(b) ? a : b);

  factory _KdsTicket.fromJson(Map<String, dynamic> j) {
    final items = <_KdsItem>[];
    final raw = j['items'] ?? j['Items'];
    if (raw is List) {
      for (final e in raw) {
        if (e is Map) items.add(_KdsItem.fromJson(Map<String, dynamic>.from(e)));
      }
    }
    return _KdsTicket(
      orderId: (j['orderId'] ?? j['OrderId'] ?? '').toString(),
      orderNo: (j['orderNo'] ?? j['OrderNo'])?.toString(),
      tableName: (j['tableName'] ?? j['TableName'])?.toString(),
      areaName: (j['areaName'] ?? j['AreaName'])?.toString(),
      channel: (j['channel'] ?? j['Channel'])?.toString(),
      customerName: (j['customerName'] ?? j['CustomerName'])?.toString(),
      orderNote: (j['orderNote'] ?? j['OrderNote'] ?? '').toString().trim(),
      resourceId: (j['resourceId'] ?? j['ResourceId'])?.toString(),
      orderType: _inferOrderType(
        (j['orderType'] ?? j['OrderType'])?.toString(),
        (j['channel'] ?? j['Channel'])?.toString(),
        ((j['tableName'] ?? j['TableName'] ?? j['resourceId'] ?? j['ResourceId'])?.toString() ?? '').trim().isNotEmpty,
      ),
      sentAt: _parseUtc(j['sentAt'] ?? j['SentAt']),
      status: (j['status'] ?? j['Status'] ?? 'queued').toString(),
      items: items,
    );
  }
}

class _KdsItem {
  const _KdsItem({
    required this.id,
    required this.productName,
    required this.qty,
    required this.status,
    this.part = '',
    this.productId = '',
    this.sentQty = 0,
    this.note,
    this.sentAt,
    this.components = const [],
  });
  final String id;

  /// «ready» = phần đã làm xong chờ mang ra của dòng món khách vừa gọi thêm (cùng [id] với phần bếp đang làm).
  final String part;
  String get key => kdsItemKey(id, part);
  final String productId;
  final String productName;
  final double qty;
  final double sentQty;
  final String status;
  final String? note;
  final DateTime? sentAt;

  /// Món bên trong combo (SL đã nhân số combo) — trước vé chỉ ghi tên combo, bếp không biết làm gì.
  final List<({String name, double qty})> components;

  /// [keep]: gọi lại món vừa bấm xong — chỉ phần vượt số này quay về bếp.
  _KdsItem withStatus(String s, {double? keep}) => _KdsItem(
        id: id,
        part: part,
        productId: productId,
        productName: productName,
        qty: keep != null && keep > 0 && keep < sentQty ? sentQty - keep : qty,
        sentQty: sentQty,
        status: s,
        note: note,
        sentAt: sentAt,
        components: components,
      );

  factory _KdsItem.fromJson(Map<String, dynamic> j) {
    final q = j['qty'] ?? j['Qty'] ?? 0;
    final sentQ = j['sentQty'] ?? j['SentQty'] ?? q;
    final sentRaw = j['sentAt'] ?? j['SentAt'];
    final comps = <({String name, double qty})>[];
    for (final c in (j['components'] ?? j['Components'] ?? const []) as List) {
      if (c is! Map) continue;
      final cq = c['qty'] ?? c['Qty'] ?? 0;
      final name = (c['name'] ?? c['Name'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      comps.add((name: name, qty: cq is num ? cq.toDouble() : double.tryParse('$cq') ?? 0));
    }
    return _KdsItem(
      components: comps,
      id: (j['id'] ?? j['Id'] ?? '').toString(),
      part: (j['part'] ?? j['Part'] ?? '').toString(),
      productId: (j['productId'] ?? j['ProductId'] ?? '').toString(),
      productName: (j['productName'] ?? j['ProductName'] ?? '').toString(),
      qty: q is num ? q.toDouble() : double.tryParse('$q') ?? 0,
      sentQty: sentQ is num ? sentQ.toDouble() : double.tryParse('$sentQ') ?? 0,
      status: (j['status'] ?? j['Status'] ?? 'queued').toString(),
      note: (j['note'] ?? j['Note'])?.toString(),
      sentAt: sentRaw == null ? null : _parseUtc(sentRaw),
    );
  }
}

DateTime _parseUtc(dynamic raw) {
  if (raw == null) return DateTime.now().toUtc();
  final t = DateTime.tryParse(raw.toString());
  if (t == null) return DateTime.now().toUtc();
  if (t.isUtc) return t;
  return DateTime.utc(
    t.year,
    t.month,
    t.day,
    t.hour,
    t.minute,
    t.second,
    t.millisecond,
  );
}


/// Bảng màu KDS: sáng (mặc định) / tối (bếp tối, đỡ chói).
class _KdsPalette {
  const _KdsPalette({
    required this.bg,
    required this.bar,
    required this.card,
    required this.line,
    required this.ink,
    required this.muted,
    required this.chipIdle,
    required this.blue,
    required this.blueSoft,
    required this.brand,
    required this.brandSoft,
    required this.orange,
    required this.orangeSoft,
    required this.green,
    required this.greenSoft,
    required this.sheet,
    required this.ticketHead,
    required this.note,
    required this.late,
    required this.voided,
    required this.namePanel,
  });

  final Color bg, bar, card, line, ink, muted, chipIdle, blue, blueSoft, brand, brandSoft, orange, orangeSoft;
  final Color green, greenSoft, sheet, ticketHead, note, late, voided, namePanel;

  static const day = _KdsPalette(
    bg: Color(0xFFF3F4F6),
    bar: Color(0xFFFFFFFF),
    card: Color(0xFFFFFFFF),
    line: Color(0xFFE4E7EC),
    ink: Color(0xFF111827),
    muted: Color(0xFF6B7280),
    chipIdle: Color(0xFFF2F4F7),
    blue: SboxColors.posApp ? SboxColors.brand600 : Color(0xFF1F6FA3),
    blueSoft: SboxColors.posApp ? SboxColors.brand50 : Color(0xFFEAF2F8),
    brand: SboxColors.isKds ? SboxColors.brand600 : SboxColors.posApp ? SboxColors.brand600 : Color(0xFF1F6FA3),
    brandSoft: SboxColors.isKds || SboxColors.posApp ? SboxColors.brand50 : Color(0xFFEAF2F8),
    orange: Color(0xFFB7791F),
    orangeSoft: Color(0xFFFBF3E4),
    green: (SboxColors.posApp ? SboxColors.brand600 : Color(0xFF15803D)),
    greenSoft: SboxColors.posApp ? SboxColors.brand50 : Color(0xFFE8F5EC),
    sheet: Color(0xFFFFFFFF),
    ticketHead: Color(0xFFF9FAFB),
    note: Color(0xFF4B5563),
    late: Color(0xFFC0392B),
    voided: Color(0xFF9CA3AF),
    namePanel: Color(0xFFF9FAFB),
  );

  static const night = _KdsPalette(
    bg: Color(0xFF0F1115),
    bar: Color(0xFF15181D),
    card: Color(0xFF1B1F25),
    line: Color(0xFF2B3139),
    ink: Color(0xFFE9ECF0),
    muted: Color(0xFF8A93A0),
    chipIdle: Color(0xFF232830),
    blue: SboxColors.posApp ? SboxColors.brand300 : Color(0xFF5BA4D4),
    blueSoft: SboxColors.posApp ? Color(0xFF16292B) : Color(0xFF182A38),
    brand: SboxColors.isKds ? SboxColors.brand400 : SboxColors.posApp ? SboxColors.brand300 : Color(0xFF5BA4D4),
    brandSoft: SboxColors.isKds ? Color(0xFF2E1D12) : SboxColors.posApp ? Color(0xFF16292B) : Color(0xFF182A38),
    orange: Color(0xFFD9A048),
    orangeSoft: Color(0xFF2C2416),
    green: SboxColors.posApp ? SboxColors.brand400 : Color(0xFF2F9E66),
    greenSoft: SboxColors.posApp ? Color(0xFF12292B) : Color(0xFF16291F),
    sheet: Color(0xFF1B1F25),
    ticketHead: Color(0xFF1B1F25),
    note: Color(0xFFB5BDC8),
    late: Color(0xFFE5766B),
    voided: Color(0xFF5E6672),
    namePanel: Color(0xFF15181D),
  );
}

/// Trạm bếp = máy in bếp (gộp máy cùng tên). [printerIds] = mọi máy cùng tên.
class _KdsStation {
  const _KdsStation({
    required this.id,
    required this.name,
    this.place = '',
    this.printerIds = const [],
    this.takesUnassigned = false,
    this.copyAll = false,
  });

  final String id;
  final String name;
  final String place;
  final List<String> printerIds;
  final bool takesUnassigned;
  final bool copyAll;

  factory _KdsStation.fromJson(Map<String, dynamic> j) {
    final ids = j['printerIds'] ?? j['PrinterIds'];
    return _KdsStation(
      id: (j['id'] ?? j['Id'] ?? '').toString(),
      name: (j['name'] ?? j['Name'] ?? '').toString(),
      place: (j['place'] ?? j['Place'] ?? '').toString(),
      printerIds: [if (ids is List) for (final x in ids) '$x'],
      takesUnassigned: (j['takesUnassigned'] ?? j['TakesUnassigned']) == true,
      copyAll: (j['copyAll'] ?? j['CopyAll']) == true,
    );
  }
}

class _KdsBranchOpt {
  const _KdsBranchOpt({required this.id, required this.name, this.isHeadquarter = false});

  final String id;
  final String name;
  final bool isHeadquarter;

  factory _KdsBranchOpt.fromJson(Map<String, dynamic> j) => _KdsBranchOpt(
        id: (j['id'] ?? j['Id'] ?? '').toString(),
        name: (j['name'] ?? j['Name'] ?? '').toString(),
        isHeadquarter: (j['isHeadquarter'] ?? j['IsHeadquarter']) == true,
      );
}

/// Loại đơn cho huy hiệu: máy chủ mới gửi `orderType`; máy chủ cũ thì suy từ kênh bán / có bàn.
String _inferOrderType(String? type, String? channel, bool hasTable) {
  final t = (type ?? '').trim().toLowerCase();
  if (const {'dine_in', 'takeaway', 'delivery', 'qr', 'online'}.contains(t)) return t;
  final c = (channel ?? '').trim().toLowerCase();
  if (c.contains('giao hàng') ||
      c.contains('delivery') ||
      c.contains('grab') ||
      c.contains('shopeefood') ||
      c.contains('be food')) {
    return 'delivery';
  }
  if (c.contains('online')) return 'online';
  if (c.startsWith('qr')) return 'qr';
  return hasTable ? 'dine_in' : 'takeaway';
}
