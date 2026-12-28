import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/local_secret.dart';
import '../utils/pos_device_identity.dart';
import '../utils/pos_machine_id.dart';
import 'api_service.dart';
import 'pos_network_monitor.dart';

/// Một đơn bán lúc mất mạng (chờ / đã gửi lên máy chủ).
class OfflineSaleRecord {
  OfflineSaleRecord({
    required this.offlineNo,
    required this.seq,
    required this.createdAt,
    required this.draftOrderId,
    required this.body,
    required this.total,
    this.tableLabel,
    this.cashier,
    this.status = 'pending',
    this.error,
    this.serverOrderNo,
    this.syncedAt,
  });

  final String offlineNo;
  final int seq;
  final DateTime createdAt;
  /// Đơn bàn đã có trên máy chủ → hoàn tất đơn đó; null → tạo đơn mới.
  final String? draftOrderId;
  final Map<String, dynamic> body;
  final double total;
  final String? tableLabel;
  final String? cashier;
  /// pending / synced / error
  String status;
  String? error;
  String? serverOrderNo;
  DateTime? syncedAt;

  Map<String, dynamic> toJson() => {
        'offlineNo': offlineNo,
        'seq': seq,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'draftOrderId': draftOrderId,
        'body': body,
        'total': total,
        'tableLabel': tableLabel,
        'cashier': cashier,
        'status': status,
        'error': error,
        'serverOrderNo': serverOrderNo,
        'syncedAt': syncedAt?.toUtc().toIso8601String(),
      };

  static OfflineSaleRecord? tryParse(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final no = m['offlineNo']?.toString() ?? '';
    final body = m['body'];
    if (no.isEmpty || body is! Map) return null;
    return OfflineSaleRecord(
      offlineNo: no,
      seq: (m['seq'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.tryParse(m['createdAt']?.toString() ?? '') ?? DateTime.now(),
      draftOrderId: (m['draftOrderId']?.toString() ?? '').isEmpty ? null : m['draftOrderId'].toString(),
      body: Map<String, dynamic>.from(body),
      total: (m['total'] as num?)?.toDouble() ?? 0,
      tableLabel: m['tableLabel']?.toString(),
      cashier: m['cashier']?.toString(),
      status: m['status']?.toString() ?? 'pending',
      error: m['error']?.toString(),
      serverOrderNo: m['serverOrderNo']?.toString(),
      syncedAt: DateTime.tryParse(m['syncedAt']?.toString() ?? ''),
    );
  }
}

/// Bán offline (mất mạng) + giữ giỏ hàng chưa lưu được — bền qua «Xóa bộ nhớ đệm», có bản sao ngoài app.
///
/// Lưu ở: (1) file trong thư mục dữ liệu app (không bị «Xóa bộ nhớ đệm» xóa), ghi nguyên tử (tmp → đổi tên);
/// (2) bản sao Download/SBOX_POS (Android) — không mất khi «Xóa dữ liệu» app, Android ≤ 10 còn giữ khi gỡ app.
/// Chống gian lận: số hóa đơn offline cấp trước theo dải từ máy chủ + báo lần cài app (mã thiết bị không đổi
/// qua cài lại) → chủ quán thấy số đã dùng mà không về máy chủ / máy cài lại khi còn đơn chưa gửi.
class PosOfflineService {
  PosOfflineService._();
  static final PosOfflineService instance = PosOfflineService._();

  static const _channel = MethodChannel('sbox/offline_vault');
  static const _installKey = 'pos_install_id_v1';
  static const _prefsVaultKey = 'pos_offline_vault_v1_';
  static const _reserveWhenBelow = 15;
  static const _reserveCount = 50;

  final _api = ApiService();
  final ValueNotifier<int> pendingSales = ValueNotifier<int>(0);
  final ValueNotifier<int> errorSales = ValueNotifier<int>(0);
  final ValueNotifier<int> pendingCarts = ValueNotifier<int>(0);
  /// Phiếu hủy món bếp làm lúc mất mạng, chưa ghi được lên máy chủ.
  final ValueNotifier<int> pendingKitchenVoids = ValueNotifier<int>(0);
  /// Phiếu hủy máy chủ từ chối hẳn (quá [kitchenVoidMaxRejects] lần) — hiện cho thu ngân báo bếp / quản lý.
  final ValueNotifier<int> failedKitchenVoids = ValueNotifier<int>(0);

  /// Giỏ chưa lưu không gửi được vì bàn đang mở trên máy khác: khóa giỏ → «Bàn 5 đang mở trên Thu ngân · V2s».
  /// Màn bán đặt / gỡ; thanh trạng thái báo rõ thay vì «đang gửi…» mãi.
  final ValueNotifier<Map<String, String>> blockedCarts = ValueNotifier<Map<String, String>>(const {});

  void setCartBlocked(String key, String? reason) {
    final cur = blockedCarts.value;
    if (reason == null) {
      if (!cur.containsKey(key)) return;
      blockedCarts.value = Map<String, String>.from(cur)..remove(key);
    } else if (cur[key] != reason) {
      blockedCarts.value = {...cur, key: reason};
    }
  }
  final ValueNotifier<bool> enabledNotifier = ValueNotifier<bool>(false);
  /// Đổi khi danh sách bàn mở lúc mất mạng thay đổi (sơ đồ vẽ lại).
  final ValueNotifier<int> tablesVersion = ValueNotifier<int>(0);

  String? _storeId;
  Map<String, dynamic> _vault = {};
  bool _ready = false;
  bool _syncing = false;
  /// Tăng mỗi lần đổi kho (đăng xuất / vào cửa hàng khác): lượt đồng bộ đang chạy dở của kho cũ thấy số
  /// đổi thì dừng, không ghi kết quả vào kho của cửa hàng mới (số OFF-xxxxxx trùng nhau giữa các cửa hàng).
  int _session = 0;
  Timer? _syncTimer;
  DateTime? _lastRegisterAt;
  String? _lastRegisterSig;
  Timer? _mirrorTimer;
  /// Giờ máy lúc khởi tạo + đồng hồ đơn điệu: lùi giờ máy trong lúc app chạy là lệch khỏi mốc này.
  DateTime? _clockBaseWall;
  final Stopwatch _clockSw = Stopwatch();
  DateTime? _clockSavedAt;
  static const _clockSkew = Duration(minutes: 10);
  /// Kết quả ghi bản sao Download lần gần nhất (null = chưa ghi / nền tảng không có bản sao).
  bool? _mirrorOk;
  /// Android: quyền «Bộ nhớ» bị từ chối (Android ≤ 9 ghi bản sao cần quyền này).
  bool _storageDenied = false;
  bool _askedStorage = false;
  String? installId;
  String? deviceKey;
  String? _deviceName;
  bool restoredFromMirror = false;
  Completer<void>? _initDone;

  /// Màn bán hàng đặt: giỏ của tab đang mở do màn bán tự lưu (tránh tạo đơn tạm trùng).
  bool Function(String key)? isLiveCart;

  List<OfflineSaleRecord> get sales => ((_vault['sales'] as List?) ?? const [])
      .map(OfflineSaleRecord.tryParse)
      .whereType<OfflineSaleRecord>()
      .toList();

  bool get enabled => (_vault['settings'] as Map?)?['enabled'] == true;

  /// Mã máy bền giống máy chủ (PosOfflineSaleRules.IsDurableDeviceKey): Android ANDROID_ID, Windows MachineGuid.
  bool get holdsDurableKey {
    final k = deviceKey ?? '';
    return k.startsWith('a:') || k.startsWith('w:');
  }

  /// Trình duyệt web KHÔNG bán offline: bộ nhớ trình duyệt ai cũng xóa / sửa được, không có mã máy bền
  /// để kiểm soát số hóa đơn — web chỉ giữ giỏ hàng chờ có mạng.
  static const webBlockedReason =
      'Trình duyệt web không bán offline — dùng app trên máy POS Android hoặc máy tính Windows '
      '(giỏ hàng vẫn giữ, có mạng lưu tiếp)';

  /// Phiên bàn mở lúc mất mạng (chưa có trên máy chủ).
  static bool isOfflineSession(String? sessionId) => (sessionId ?? '').startsWith('offline-');

  /// Bàn mở trên máy này lúc mất mạng: resourceId → {sessionId, name, area, startedAt, guests, cartKey}.
  Map<String, Map<String, dynamic>> get offlineTables {
    final raw = (_vault['tables'] as Map?) ?? const {};
    return {
      for (final e in raw.entries)
        if (e.value is Map) e.key.toString(): Map<String, dynamic>.from(e.value as Map),
    };
  }

  Map<String, dynamic>? offlineTable(String? resourceId) {
    if (resourceId == null || resourceId.isEmpty) return null;
    final key = resourceId.toLowerCase();
    for (final e in offlineTables.entries) {
      if (e.key.toLowerCase() == key) return e.value;
    }
    return null;
  }

  /// Mở bàn trống lúc mất mạng được không (null = được). Chỉ máy Android đã bật bán offline.
  String? offlineTableBlockedReason() {
    if (kIsWeb) return webBlockedReason;
    return offlineSaleBlockedReason();
  }

  Future<void> markTable(String resourceId, Map<String, dynamic> info) async {
    if (!_ready || kIsWeb) return;
    final t = Map<String, dynamic>.from((_vault['tables'] as Map?) ?? {});
    t.removeWhere((k, _) => k.toString().toLowerCase() == resourceId.toLowerCase());
    t[resourceId] = {...info, 'markedAt': DateTime.now().toUtc().toIso8601String()};
    _vault['tables'] = t;
    await _save();
    tablesVersion.value++;
  }

  Future<void> clearTable(String? resourceId) async {
    if (!_ready || resourceId == null || resourceId.isEmpty) return;
    final t = Map<String, dynamic>.from((_vault['tables'] as Map?) ?? {});
    final before = t.length;
    t.removeWhere((k, _) => k.toString().toLowerCase() == resourceId.toLowerCase());
    if (t.length == before) return;
    _vault['tables'] = t;
    await _save();
    tablesVersion.value++;
  }
  int get maxHours => ((_vault['settings'] as Map?)?['maxHours'] as num?)?.toInt() ?? 8;

  List<Map<String, int>> get _blocks => ((_vault['blocks'] as List?) ?? const [])
      .whereType<Map>()
      .map((b) => {
            'from': (b['from'] as num?)?.toInt() ?? 0,
            'to': (b['to'] as num?)?.toInt() ?? 0,
          })
      .where((b) => b['from']! > 0 && b['to']! >= b['from']!)
      .toList();

  int get _nextSeq => (_vault['nextSeq'] as num?)?.toInt() ?? 0;

  /// Số còn lại trong các dải đã cấp (từ số kế tiếp).
  int get remainingSerials {
    final next = _nextSeq;
    var n = 0;
    for (final b in _blocks) {
      final from = next > b['from']! ? next : b['from']!;
      if (from <= b['to']!) n += b['to']! - from + 1;
    }
    return n;
  }

  /// Lần cuối gọi được máy chủ (bán offline chỉ trong [maxHours] giờ kể từ lúc này).
  DateTime? get lastOnlineAt {
    final m = PosNetworkMonitor.instance.lastOkAt;
    if (m != null) return m;
    return DateTime.tryParse(_vault['lastOnlineAt']?.toString() ?? '');
  }

  /// Lỗi do mạng (không tới được / hết giờ) — khác máy chủ trả lỗi nghiệp vụ.
  static bool isConnectionFailure(Map<String, dynamic> res) {
    if (res['isSuccess'] == true) return false;
    final kind = res['errorKind']?.toString();
    return kind == 'network' || kind == 'timeout' || kind == 'unknown';
  }

  static String format(int seq) => 'OFF-${seq.toString().padLeft(6, '0')}';

  // ── Khởi tạo ───────────────────────────────────────────────────────────────

  Future<void> init(String? storeId) async {
    final sid = (storeId ?? '').trim();
    if (sid.isEmpty) return;
    if (_ready && _storeId == sid) return;
    if (_initDone != null && _storeId == sid) return _initDone!.future;
    if (_storeId != sid) {
      _ready = false;
      _session++;
      _lastRegisterAt = null;
    }
    _storeId = sid;
    _initDone = Completer<void>();
    try {
      await PosNetworkMonitor.instance.start();
      final prefs = await SharedPreferences.getInstance();
      installId = prefs.getString(_installKey);
      if (installId == null || installId!.isEmpty) {
        installId = _newId();
        await prefs.setString(_installKey, installId!);
      }
      deviceKey = await _readDeviceKey();
      _deviceName = (await PosDeviceIdentity.get()).name;
      _vault = await _load() ?? {};
      if (_vault.isEmpty) {
        // Mới cài / đã xóa dữ liệu app → thử lấy lại đơn offline từ bản sao ngoài app.
        final mirror = await _readMirror();
        if (mirror != null) {
          final pending = ((mirror['sales'] as List?) ?? const [])
              .map(OfflineSaleRecord.tryParse)
              .whereType<OfflineSaleRecord>()
              .where((r) => r.status != 'synced')
              .toList();
          final voids = (mirror['kitchenVoids'] as List?) ?? const [];
          if (pending.isNotEmpty ||
              ((mirror['carts'] as Map?)?.isNotEmpty ?? false) ||
              voids.isNotEmpty) {
            _vault = {
              'sales': pending.map((e) => e.toJson()).toList(),
              'carts': mirror['carts'] ?? {},
              if (voids.isNotEmpty) 'kitchenVoids': voids,
              'restoredFrom': mirror['installId'],
            };
            restoredFromMirror = true;
            await _save();
          }
        }
      }
      _refreshCounters();
      _ready = true;
      await _checkStoragePermission();
      // Ghi thử bản sao ngay — biết sớm máy có giữ được đơn offline qua «Xóa dữ liệu» không.
      _scheduleMirror(now: true);
      // Gỡ trước khi gắn: init chạy lại mỗi lần đăng nhập / đổi cửa hàng — trước đây listener cộng dồn.
      PosNetworkMonitor.instance.reachable.removeListener(_onReachable);
      PosNetworkMonitor.instance.reachable.addListener(_onReachable);
      _clockBaseWall = DateTime.now().toUtc();
      _clockSw
        ..reset()
        ..start();
      _touchClock();
      _syncTimer ??= Timer.periodic(const Duration(minutes: 1), (_) {
        // Nhịp đồng hồ: trước đây mốc giờ lớn nhất chỉ nâng lúc bán → máy để yên vài giờ rồi lùi giờ vẫn lọt.
        _touchClock(persist: true);
        unawaited(syncAll());
      });
      unawaited(syncAll());
    } catch (e) {
      debugPrint('PosOfflineService.init: $e');
    } finally {
      final done = _initDone;
      // Lỗi khởi tạo: bỏ completer để lần gọi sau thử lại — trước đây completer đã xong nên mọi init() sau trả về ngay,
      // bán offline tắt tới khi đăng xuất.
      if (!_ready) _initDone = null;
      done?.complete();
    }
  }

  void _onReachable() {
    if (!PosNetworkMonitor.instance.reachable.value) return;
    _lastRegisterAt = null; // có mạng lại → báo máy chủ ngay
    unawaited(syncAll());
  }

  static String _newId() {
    final r = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final h = Object().hashCode.toRadixString(36);
    return 'i$r$h';
  }

  /// Mã máy gửi lên máy chủ. Tiền tố cho biết nguồn — máy chủ chỉ cấp số hóa đơn offline cho
  /// mã bền (`a:` ANDROID_ID, `w:` MachineGuid của Windows), không cấp cho `d:` (UUID lưu trong
  /// thiết lập app — xóa dữ liệu app là mất, không kiểm soát được việc cài lại).
  Future<String> _readDeviceKey() async {
    if (!kIsWeb) {
      try {
        final k = await _channel.invokeMethod<String>('deviceKey');
        if (k != null && k.trim().isNotEmpty) return 'a:${k.trim()}';
      } catch (_) {
        // Không phải Android (kênh native không có) → thử mã máy của Windows.
      }
      final machineGuid = readWindowsMachineGuid();
      if (machineGuid != null) return 'w:$machineGuid';
    }
    return 'd:${(await PosDeviceIdentity.get()).id}';
  }

  // ── Lưu trữ ────────────────────────────────────────────────────────────────

  String get _fileName => 'sbox-offline-${_storeId!.replaceAll('-', '').substring(0, 12)}.json';

  Future<File?> _file() async {
    if (kIsWeb) return null;
    final dir = await getApplicationSupportDirectory();
    final d = Directory('${dir.path}/sbox_offline');
    if (!await d.exists()) await d.create(recursive: true);
    return File('${d.path}/$_fileName');
  }

  Future<Map<String, dynamic>?> _load() async {
    try {
      if (kIsWeb) {
        final raw = (await SharedPreferences.getInstance()).getString(_prefsVaultKey + _storeId!);
        return raw == null ? null : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      }
      final f = await _file();
      if (f == null || !await f.exists()) return null;
      final text = LocalSecret.unwrap(await f.readAsString());
      if (text == null) throw const FormatException('không giải mã được kho offline');
      return Map<String, dynamic>.from(jsonDecode(text) as Map);
    } catch (e) {
      debugPrint('PosOfflineService load: $e');
      // Kho không đọc được mà app chạy tiếp sẽ ghi đè kho rỗng lên → mất đơn chưa gửi. Giữ lại một bản.
      if (!kIsWeb) {
        try {
          final f = await _file();
          if (f != null && await f.exists()) {
            await f.copy('${f.path}.hong-${DateTime.now().millisecondsSinceEpoch}');
          }
        } catch (_) {}
      }
      return null;
    }
  }

  Future<bool> _saveTail = Future<bool>.value(true);

  /// Ghi nguyên tử. Trả false nếu không ghi được (đơn offline KHÔNG được bán khi không lưu được).
  /// Các lượt ghi xếp hàng nối tiếp: hai lượt chồng nhau (tự lưu giỏ, đồng bộ, lưu đơn) dùng chung một
  /// file .tmp → lượt sau đổi tên hỏng, báo «không lưu được» cho đơn thật ra đã lưu, hoặc hỏng file.
  Future<bool> _save() {
    final next = _saveTail.then((_) => _saveNow(), onError: (_) => _saveNow());
    _saveTail = next;
    return next;
  }

  Future<bool> _saveNow() async {
    try {
      _vault['installId'] = installId;
      _vault['deviceKey'] = deviceKey;
      _vault['savedAt'] = DateTime.now().toUtc().toIso8601String();
      final text = jsonEncode(_vault);
      if (kIsWeb) {
        await (await SharedPreferences.getInstance()).setString(_prefsVaultKey + _storeId!, text);
      } else {
        final f = (await _file())!;
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(LocalSecret.wrap(text), flush: true);
        await tmp.rename(f.path);
      }
    } catch (e) {
      debugPrint('PosOfflineService save: $e');
      return false;
    }
    _refreshCounters();
    _scheduleMirror();
    return true;
  }

  void _scheduleMirror({bool now = false}) {
    if (kIsWeb) return;
    _mirrorTimer?.cancel();
    _mirrorTimer = Timer(now ? Duration.zero : const Duration(seconds: 2), () async {
      try {
        _mirrorOk = await _channel.invokeMethod<bool>('write', {'name': _fileName, 'content': jsonEncode(_vault)});
      } catch (_) {}
    });
  }

  Future<Map<String, dynamic>?> _readMirror() async {
    if (kIsWeb) return null;
    try {
      final txt = await _channel.invokeMethod<String>('read', {'name': _fileName});
      if (txt == null || txt.isEmpty) return null;
      return Map<String, dynamic>.from(jsonDecode(txt) as Map);
    } catch (_) {
      return null;
    }
  }

  void _refreshCounters() {
    final list = sales;
    pendingSales.value = list.where((r) => r.status == 'pending').length;
    errorSales.value = list.where((r) => r.status == 'error').length;
    pendingCarts.value = ((_vault['carts'] as Map?) ?? const {}).length;
    final voids = ((_vault['kitchenVoids'] as List?) ?? const []).whereType<Map>().toList();
    failedKitchenVoids.value = voids.where((e) => e['failed'] == true).length;
    pendingKitchenVoids.value = voids.length - failedKitchenVoids.value;
    enabledNotifier.value = enabled;
  }

  // ── Máy chủ: lần cài app, cài đặt, dải số ──────────────────────────────────

  Future<void> _registerInstall() async {
    // Đăng xuất / đổi cửa hàng trong lúc chờ máy chủ: kết quả (dải số, cài đặt) là của cửa hàng cũ — ghi vào kho
    // cửa hàng mới thì máy dùng số của cửa hàng khác (trùng số, đơn offline bị từ chối).
    final session = _session;
    int? osInstall;
    if (!kIsWeb) {
      try {
        osInstall = await _channel.invokeMethod<int>('firstInstallTime');
      } catch (_) {}
    }
    String? version;
    try {
      version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {}
    final usedSeq = sales.map((r) => r.seq).fold<int>(0, (a, b) => b > a ? b : a);
    final res = await _api.offlineRegisterInstall({
      'deviceKey': deviceKey,
      'installId': installId,
      'deviceName': _deviceName,
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
      'appVersion': version,
      if (osInstall != null)
        'osFirstInstallAt': DateTime.fromMillisecondsSinceEpoch(osInstall, isUtc: true).toIso8601String(),
      'pendingOfflineSales': pendingSales.value + errorSales.value,
      if (usedSeq > 0) 'lastOfflineSeq': usedSeq,
    });
    if (session != _session) return;
    if (res['isSuccess'] != true || res['data'] is! Map) return;
    final d = Map<String, dynamic>.from(res['data'] as Map);
    _vault['settings'] = {
      'enabled': d['offlineEnabled'] == true,
      'maxHours': (d['maxHours'] as num?)?.toInt() ?? 8,
    };
    if (d['offlineEnabled'] == true) unawaited(_askStorageOnce());
    _vault['lastOnlineAt'] = DateTime.now().toUtc().toIso8601String();
    // Có mạng (máy chủ kiểm được): mốc giờ tính lại từ đây — giờ máy vừa được chỉnh đúng (trước đó chạy nhanh)
    // không bị chặn bán offline cho tới khi giờ thật vượt mốc cũ.
    _vault['maxSeenAt'] = _vault['lastOnlineAt'];
    _clockBaseWall = DateTime.now().toUtc();
    _clockSw
      ..reset()
      ..start();
    // Dải số của lần cài này (máy chủ là nguồn chuẩn — app mất dữ liệu vẫn biết dải đang dùng).
    final serverBlocks = ((d['blocks'] as List?) ?? const [])
        .whereType<Map>()
        .map((b) => {'from': (b['fromSeq'] as num?)?.toInt() ?? 0, 'to': (b['toSeq'] as num?)?.toInt() ?? 0})
        .toList();
    if (serverBlocks.isNotEmpty) _vault['blocks'] = serverBlocks;
    await _save();
    // Web không xin dải số (máy chủ cũng chỉ cấp cho máy Android).
    // Chỉ máy có mã máy bền (Android «a:», Windows «w:») được máy chủ cấp số — iPhone / iPad («d:») bị từ chối
    // 400 mỗi phút (efcoffee: 1.290 lần / 2 ngày) nên không xin nữa.
    if (!kIsWeb && enabled && holdsDurableKey && remainingSerials < _reserveWhenBelow) {
      final r = await _api.offlineReserveSerials({
        'deviceKey': deviceKey,
        'installId': installId,
        'deviceName': _deviceName,
        'count': _reserveCount,
      });
      if (session != _session) return;
      if (r['isSuccess'] == true && r['data'] is Map) {
        final b = Map<String, dynamic>.from(r['data'] as Map);
        final blocks = [..._blocks, {'from': (b['fromSeq'] as num).toInt(), 'to': (b['toSeq'] as num).toInt()}];
        _vault['blocks'] = blocks;
        await _save();
      }
    }
  }

  // ── Bán offline ────────────────────────────────────────────────────────────

  /// Lý do không bán offline được (null = được).
  String? offlineSaleBlockedReason() {
    if (kIsWeb) return webBlockedReason;
    if (!_ready) return 'Chưa sẵn sàng bán offline';
    if (!enabled) return 'Cửa hàng chưa bật «Cho bán offline» (Thiết lập → Ngành hàng & cách bán)';
    if (remainingSerials <= 0) {
      return 'Máy chưa được cấp số hóa đơn offline — cần có mạng ít nhất 1 lần sau khi bật bán offline';
    }
    // Bản sao Download không ghi được vì từ chối quyền «Bộ nhớ»: «Xóa dữ liệu» app là mất sạch đơn chưa gửi, máy chủ
    // không có dấu vết (đã thử trên T1). Không cho bán offline tới khi bật quyền.
    if (_mirrorOk == false && _storageDenied) {
      // Một chuỗi liền (không nối 2 mảnh) để công cụ dịch nhận đủ câu.
      return 'Máy chưa cho phép SBOX POS lưu bản sao đơn offline — vào Cài đặt máy > Ứng dụng > SBOX POS > Quyền, bật «Bộ nhớ» rồi mở lại app';
    }
    final last = lastOnlineAt;
    final now = DateTime.now().toUtc();
    // Giới hạn giờ offline tính theo đồng hồ máy: chỉnh lùi giờ máy là bán offline mãi không hết hạn. Nhớ mốc giờ
    // lớn nhất đã thấy (nâng mỗi phút, ghi bền 5 phút/lần) + đồng hồ đơn điệu từ lúc mở app; giờ máy lùi quá
    // 10 phút so với các mốc đó (hoặc so với lần cuối có mạng) thì chặn.
    if (_clockRolledBack(now)) {
      return 'Giờ trên máy bị lùi — chỉnh lại ngày giờ máy hoặc kết nối mạng để tiếp tục bán offline';
    }
    _touchClock();
    if (last != null && now.difference(last).inHours >= maxHours) {
      return 'Đã mất mạng quá $maxHours giờ — không bán offline thêm (giới hạn của cửa hàng)';
    }
    return null;
  }

  static bool get _isAndroid => !kIsWeb && Platform.isAndroid;

  Future<void> _checkStoragePermission() async {
    if (!_isAndroid) return;
    try {
      final st = await Permission.storage.status;
      _storageDenied = !st.isGranted;
    } catch (_) {}
  }

  /// Cửa hàng bật bán offline: xin quyền «Bộ nhớ» (một lần mỗi lần mở app) để bản sao đơn offline ghi được ra
  /// Download — trước đây chỉ xin trên A6, máy Android 7–9 khác không có bản sao: xóa dữ liệu app là mất đơn chưa gửi.
  Future<void> _askStorageOnce() async {
    if (!_isAndroid || _askedStorage) return;
    _askedStorage = true;
    try {
      var st = await Permission.storage.status;
      if (!st.isGranted && !st.isPermanentlyDenied && !st.isRestricted) st = await Permission.storage.request();
      _storageDenied = !st.isGranted;
      _scheduleMirror(now: true);
    } catch (_) {}
  }

  /// Giờ máy lùi so với mốc lớn nhất đã thấy / lần cuối có mạng / đồng hồ đơn điệu từ lúc mở app.
  /// (Đồng hồ đơn điệu dừng khi máy ngủ → chỉ có thể báo thiếu, không báo nhầm.)
  bool _clockRolledBack(DateTime now) {
    final seen = DateTime.tryParse(_vault['maxSeenAt']?.toString() ?? '');
    final last = lastOnlineAt;
    final base = _clockBaseWall;
    return (seen != null && now.isBefore(seen.subtract(_clockSkew))) ||
        (last != null && now.isBefore(last.subtract(_clockSkew))) ||
        (base != null && now.isBefore(base.add(_clockSw.elapsed).subtract(_clockSkew)));
  }

  /// Nâng mốc giờ lớn nhất đã thấy (không bao giờ hạ); [persist] ghi bền tối đa 5 phút một lần.
  void _touchClock({bool persist = false}) {
    if (!_ready) return;
    final now = DateTime.now().toUtc();
    if (_clockRolledBack(now)) return;
    final seen = DateTime.tryParse(_vault['maxSeenAt']?.toString() ?? '');
    if (seen == null || now.isAfter(seen)) _vault['maxSeenAt'] = now.toIso8601String();
    final saved = _clockSavedAt;
    if (persist && (saved == null || now.difference(saved) >= const Duration(minutes: 5))) {
      _clockSavedAt = now;
      unawaited(_save());
    }
  }

  /// Lấy số hóa đơn offline kế tiếp (ghi bền ngay — không cấp trùng kể cả khi app văng).
  Future<({String no, int seq})?> takeOfflineNo() async {
    var next = _nextSeq;
    for (final b in _blocks..sort((a, b) => a['from']!.compareTo(b['from']!))) {
      if (next < b['from']!) next = b['from']!;
      if (next <= b['to']!) {
        _vault['nextSeq'] = next + 1;
        if (!await _save()) return null;
        return (no: format(next), seq: next);
      }
    }
    return null;
  }

  /// Trả lại số vừa lấy khi không lưu được đơn (chưa in, chưa thu) — trước đây số đó thành «nhảy cóc» đỏ trong báo
  /// cáo kiểm soát. Chỉ trả khi chưa có số nào cấp sau nó.
  Future<void> releaseOfflineNo(int seq) async {
    if (_nextSeq != seq + 1) return;
    if (sales.any((r) => r.seq == seq)) return;
    _vault['nextSeq'] = seq;
    await _save();
  }

  /// Lưu đơn offline — PHẢI thành công trước khi in hóa đơn / xóa giỏ.
  Future<bool> addSale(OfflineSaleRecord r) async {
    final list = ((_vault['sales'] as List?) ?? []).toList()..add(r.toJson());
    _vault['sales'] = list;
    final ok = await _save();
    _scheduleMirror(now: true);
    return ok;
  }

  // ── Giỏ hàng chưa lưu được lên máy chủ ─────────────────────────────────────

  Future<void> saveCart(String key, Map<String, dynamic> data) async {
    if (!_ready) return;
    final carts = Map<String, dynamic>.from((_vault['carts'] as Map?) ?? {});
    carts[key] = {...data, 'savedAt': DateTime.now().toUtc().toIso8601String()};
    _vault['carts'] = carts;
    await _save();
  }

  Future<void> removeCart(String key) async {
    setCartBlocked(key, null);
    if (!_ready) return;
    final carts = Map<String, dynamic>.from((_vault['carts'] as Map?) ?? {});
    if (carts.remove(key) == null) return;
    _vault['carts'] = carts;
    await _save();
  }

  // ── Phiếu hủy món bếp chưa ghi được lên máy chủ ────────────────────────────

  /// Thân phiếu hủy gửi lại: `replay` (máy chủ không từ chối vì thiếu lý do / chưa duyệt — món đã bỏ trên máy)
  /// + giờ hủy thật (mili giây, UTC) để báo cáo đúng giờ và lần gửi lại không ra phiếu đôi.
  static Map<String, dynamic> kitchenVoidReplayBody(Map<String, dynamic> body, DateTime voidedAt) => {
        ...body,
        'replay': true,
        'voidedAt': DateTime.fromMillisecondsSinceEpoch(voidedAt.millisecondsSinceEpoch, isUtc: true)
            .toIso8601String(),
      };

  /// Hủy món đã báo bếp lúc mất mạng: món đã bỏ khỏi giỏ, phiếu hủy giữ trong kho để có mạng lại gửi lên
  /// (báo cáo hủy món, màn bếp, cảnh báo chủ). Trước đây gửi một lần không chờ → mất mạng là mất dấu, đơn
  /// như «tự mất món». false = kho chưa sẵn sàng (chưa đăng nhập cửa hàng) — người gọi tự gửi thử.
  Future<bool> queueKitchenVoid(Map<String, dynamic> body, {DateTime? voidedAt}) async {
    if (!_ready) return false;
    final list = ((_vault['kitchenVoids'] as List?) ?? const []).toList()
      ..add({
        'id': _newId(),
        'body': kitchenVoidReplayBody(body, voidedAt ?? DateTime.now()),
        'queuedAt': DateTime.now().toUtc().toIso8601String(),
      });
    _vault['kitchenVoids'] = list;
    final ok = await _save();
    _scheduleMirror(now: true);
    if (PosNetworkMonitor.instance.reachable.value) unawaited(syncAll());
    return ok;
  }

  /// Máy chủ từ chối hẳn phiếu (không phải lỗi mạng / tạm thời) quá số lần này thì bỏ, không chặn hàng đợi mãi.
  static const kitchenVoidMaxRejects = 5;

  /// Kết quả gửi một phiếu hủy: `sent` gỡ khỏi kho · `retryLater` dừng lượt này · `rejected` tính một lần bị từ chối.
  static String kitchenVoidOutcome(Map<String, dynamic> res) {
    if (res['isSuccess'] == true) return 'sent';
    if (isConnectionFailure(res) || _isTemporaryServerFailure(res)) return 'retryLater';
    final code = res['statusCode'];
    if (code is int && code >= 500) return 'retryLater';
    return 'rejected';
  }

  /// true = kho đổi (cần lưu).
  Future<bool> _pushKitchenVoids(int session) async {
    var changed = false;
    final ids = (((_vault['kitchenVoids'] as List?) ?? const []))
        .whereType<Map>()
        .map((e) => e['id']?.toString())
        .whereType<String>()
        .toList();
    for (final id in ids) {
      final cur = ((_vault['kitchenVoids'] as List?) ?? const []).toList();
      final i = cur.indexWhere((e) => e is Map && e['id']?.toString() == id);
      if (i < 0) continue;
      final item = Map<String, dynamic>.from(cur[i] as Map);
      if (item['failed'] == true) continue;
      final body = Map<String, dynamic>.from((item['body'] as Map?) ?? const {});
      final res = await _api.createPosKitchenVoids(body);
      if (session != _session) return false;
      final outcome = kitchenVoidOutcome(res);
      if (outcome == 'retryLater') break;
      // Đọc lại: trong lúc chờ máy chủ có thể đã thêm phiếu mới.
      final after = ((_vault['kitchenVoids'] as List?) ?? const []).toList();
      final j = after.indexWhere((e) => e is Map && e['id']?.toString() == id);
      if (j < 0) continue;
      if (outcome == 'sent') {
        after.removeAt(j);
      } else {
        final rejects = ((item['rejects'] as num?)?.toInt() ?? 0) + 1;
        if (rejects >= kitchenVoidMaxRejects) {
          // Trước đây bỏ im lặng → bếp vẫn làm món khách đã hủy, không ai biết. Giữ lại, hiện ở «Bán offline &
          // kiểm soát» để thu ngân báo bếp bằng miệng rồi tự bỏ qua.
          debugPrint('PosOfflineService: phiếu hủy bếp bị từ chối $rejects lần: ${res['message']}');
          after[j] = {...item, 'rejects': rejects, 'error': res['message']?.toString(), 'failed': true};
        } else {
          after[j] = {...item, 'rejects': rejects, 'error': res['message']?.toString()};
        }
      }
      _vault['kitchenVoids'] = after;
      changed = true;
    }
    return changed;
  }

  /// Phiếu hủy máy chủ từ chối hẳn: «Bàn 3: Phở x1, Trà x2 — lý do máy chủ».
  List<({String id, String text})> get failedKitchenVoidList => [
        for (final e in ((_vault['kitchenVoids'] as List?) ?? const []).whereType<Map>())
          if (e['failed'] == true) (id: e['id']?.toString() ?? '', text: describeKitchenVoid(e)),
      ];

  @visibleForTesting
  static String describeKitchenVoid(Map e) {
    final body = (e['body'] as Map?) ?? const {};
    final table = (body['resourceName'] ?? body['orderNo'] ?? '').toString().trim();
    final items = ((body['lines'] as List?) ?? const [])
        .whereType<Map>()
        .map((l) {
          final q = (l['qty'] as num?) ?? 0;
          return '${l['productName'] ?? 'Món'} x${q == q.roundToDouble() ? q.toInt() : q}';
        })
        .join(', ');
    final err = (e['error'] ?? '').toString().trim();
    return '${table.isEmpty ? '' : '$table: '}$items${err.isEmpty ? '' : ' — $err'}';
  }

  /// Thu ngân đã báo bếp / quản lý xử lý xong phiếu hủy bị từ chối → bỏ khỏi máy.
  Future<void> dismissFailedKitchenVoid(String id) async {
    final list = ((_vault['kitchenVoids'] as List?) ?? const []).toList()
      ..removeWhere((e) => e is Map && e['failed'] == true && e['id']?.toString() == id);
    _vault['kitchenVoids'] = list;
    _refreshCounters();
    await _save();
    _scheduleMirror(now: true);
  }

  // ── Đồng bộ khi có mạng ────────────────────────────────────────────────────

  /// Gửi đơn offline theo thứ tự số, rồi giỏ hàng chưa lưu, rồi báo lần cài app (số đã dùng / còn chờ).
  Future<void> syncAll() async {
    if (!_ready || _syncing) return;
    if (!PosNetworkMonitor.instance.reachable.value) return;
    _syncing = true;
    final session = _session;
    try {
      var changed = false;
      final list = sales..sort((a, b) => a.seq.compareTo(b.seq));
      for (final r in list.where((r) => r.status == 'pending')) {
        final body = {
          ...r.body,
          'offlineNo': r.offlineNo,
          'offlineAt': r.createdAt.toUtc().toIso8601String(),
          'offlineDeviceKey': deviceKey,
        }..remove('expectedLockVersion');
        if (isOfflineSession(body['resourceSessionId']?.toString())) body.remove('resourceSessionId');
        var res = r.draftOrderId != null
            ? await _api.updatePosSale(r.draftOrderId!, body)
            : await _api.createPosSale(body);
        // Đơn nháp của bàn đã bị xóa / gộp / trả bàn ở máy khác trong lúc máy này mất mạng: máy chủ trả 404 hoặc
        // «Chỉ sửa được đơn tạm» mãi → đơn đã thu tiền kẹt «lỗi», mất doanh thu. Gửi lại thành đơn mới (cùng số
        // offline nên gửi trùng vẫn không ra đơn đôi), bỏ liên kết bàn / phiên đã đóng, ghi chú bàn gốc.
        if (r.draftOrderId != null && res['isSuccess'] != true && draftGoneForOfflineSync(res)) {
          if (session != _session) return;
          res = await _api.createPosSale(offlineBodyWithoutDraft(body));
        }
        // Đã đăng xuất / đổi cửa hàng trong lúc chờ máy chủ → kho hiện tại không còn là kho của đơn này.
        if (session != _session) return;
        if (res['isSuccess'] == true) {
          _serverErrorTries.remove(r.offlineNo);
          r.status = 'synced';
          r.error = null;
          r.syncedAt = DateTime.now();
          final d = res['data'];
          r.serverOrderNo = d is Map ? d['orderNo']?.toString() : null;
          changed = true;
        } else if (isConnectionFailure(res) || _isTemporaryServerFailure(res)) {
          // Mất mạng / hết giờ giữa chừng (máy chủ có thể đã nhận — gửi lại cùng số offline không tạo đơn đôi)
          // → lần sau gửi tiếp đúng thứ tự. Máy chủ đang khởi động lại / phiên hết hạn / quá tải cũng vậy:
          // trước đây gắn «lỗi» vĩnh viễn, doanh thu không lên tới khi có người bấm gửi lại.
          break;
        } else if (res['statusCode'] == 403) {
          // Tài khoản đang đăng nhập không có quyền thu tiền (tài khoản chỉ gọi món…): đơn đã thu tiền thật, không
          // phải lỗi của đơn — giữ chờ, thu ngân đăng nhập lại là gửi tiếp. Trước đây gắn «lỗi» vĩnh viễn.
          break;
        } else if (res['statusCode'] == 500 && _countServerError(r.offlineNo) < 5) {
          // Lỗi 500 thường là tạm thời (hai quầy tranh chấp, máy chủ vừa khởi động): thử lại ở các lượt sau,
          // quá 5 lượt mới gắn «lỗi» để không chặn mãi các đơn xếp sau.
          break;
        } else {
          _serverErrorTries.remove(r.offlineNo);
          r.status = 'error';
          r.error = res['message']?.toString() ?? 'Máy chủ từ chối';
          changed = true;
        }
        _patchSale(r);
        await _save();
        if (session != _session) return;
      }
      // Dọn đơn đã đồng bộ quá 7 ngày (máy chủ đã có, báo cáo kiểm soát giữ lịch sử).
      final keep = sales.where((r) =>
          r.status != 'synced' ||
          r.syncedAt == null ||
          DateTime.now().difference(r.syncedAt!).inDays < 7);
      if (keep.length != sales.length) {
        _vault['sales'] = keep.map((e) => e.toJson()).toList();
        changed = true;
      }
      // Giỏ đã đẩy / bàn đã bỏ phải ghi xuống máy ngay: trước đây chỉ lưu khi danh sách đơn đổi → app bị tắt (hoặc
      // đăng ký máy lỗi) thì mở lại giỏ cũ sống lại và bị gửi lần hai đè lên bàn mà máy khác đã sửa.
      // Phiếu hủy món trước giỏ: máy chủ còn dòng món trong đơn để tính giá trị hủy.
      if (await _pushKitchenVoids(session)) changed = true;
      if (session != _session) return;
      if (await _pushCarts(session)) changed = true;
      if (session != _session) return;
      if (_dropOrphanTables()) changed = true;
      if (changed) await _save();
      if (session != _session) return;
      // Đăng ký máy khi trạng thái đổi (đơn chờ, số đã dùng, sắp hết dải số), lúc có mạng lại, hoặc 15 phút một lần —
      // trước đây MỖI PHÚT một POST (máy chủ SaveChanges + 3 truy vấn) và ghi lại cả kho xuống flash.
      final usedSeq = sales.map((r) => r.seq).fold<int>(0, (a, b) => b > a ? b : a);
      final sig = '${pendingSales.value}|${errorSales.value}|$usedSeq|${enabled ? 1 : 0}';
      final last = _lastRegisterAt;
      if (last == null ||
          sig != _lastRegisterSig ||
          DateTime.now().difference(last) >= const Duration(minutes: 15) ||
          remainingSerials < _reserveWhenBelow) {
        await _registerInstall();
        _lastRegisterAt = DateTime.now();
        _lastRegisterSig = sig;
      }
    } catch (e) {
      debugPrint('PosOfflineService.syncAll: $e');
    } finally {
      _syncing = false;
    }
  }

  /// Ghi trạng thái mới của MỘT đơn vào kho hiện tại. Không ghi đè cả danh sách bằng bản chụp lấy trước
  /// lúc gọi máy chủ: đơn offline bán thêm trong lúc đang gửi (mạng chập chờn) sẽ bị xóa mất.
  void _patchSale(OfflineSaleRecord r) {
    final cur = ((_vault['sales'] as List?) ?? const []).toList();
    final i = cur.indexWhere((e) => e is Map && e['offlineNo']?.toString() == r.offlineNo);
    if (i < 0) return;
    cur[i] = r.toJson();
    _vault['sales'] = cur;
  }

  final Map<String, int> _serverErrorTries = {};

  int _countServerError(String offlineNo) =>
      _serverErrorTries.update(offlineNo, (n) => n + 1, ifAbsent: () => 1);

  /// Máy chủ / cổng vào trả lỗi tạm thời (đang khởi động lại, quá tải, phiên hết hạn) — đơn chưa bị từ chối.
  static bool _isTemporaryServerFailure(Map<String, dynamic> res) {
    final code = res['statusCode'];
    return code == 401 || code == 408 || code == 429 || code == 502 || code == 503 || code == 504;
  }

  /// true = đã gỡ ít nhất một giỏ khỏi kho (cần lưu).
  Future<bool> _pushCarts(int session) async {
    final carts = Map<String, dynamic>.from((_vault['carts'] as Map?) ?? {});
    // Giỏ đã xử lý xong trong lượt này: khóa → mốc lưu của bản đã gửi.
    final done = <String, String?>{};
    for (final e in carts.entries.toList()) {
      if (session != _session) return false;
      if (isLiveCart?.call(e.key) == true) continue;
      // Màn bán vừa lưu được giỏ này lên máy chủ và đã gỡ khỏi kho → không gửi lại bản cũ.
      if (!((_vault['carts'] as Map?) ?? const {}).containsKey(e.key)) continue;
      final m = e.value is Map ? Map<String, dynamic>.from(e.value as Map) : null;
      final body = m?['body'] is Map ? Map<String, dynamic>.from(m!['body'] as Map) : null;
      if (body == null) {
        done[e.key] = m?['savedAt']?.toString();
        continue;
      }
      body.remove('expectedLockVersion');
      var draftId = m!['draftOrderId']?.toString();
      final table = m['offlineTable'] is Map ? Map<String, dynamic>.from(m['offlineTable'] as Map) : null;
      final tableId = table?['resourceId']?.toString();
      Map<String, dynamic> res;
      if ((draftId == null || draftId.isEmpty) && tableId != null && tableId.isNotEmpty) {
        // Bàn mở lúc mất mạng: mở bàn trên máy chủ (chỉ khi bàn còn trống) rồi ghi giỏ vào đơn của bàn.
        final opened = await openOfflineTableOnServer(tableId, guestCount: (table!['guests'] as num?)?.toInt() ?? 1);
        if (isConnectionFailure(opened)) break;
        if (opened['isSuccess'] == true && opened['data'] is Map) {
          final d = opened['data'] as Map;
          draftId = d['saleOrderId']?.toString();
          body['resourceSessionId'] = d['sessionId']?.toString();
          res = (draftId != null && draftId.isNotEmpty)
              ? await _api.updatePosSale(draftId, body)
              : await _api.createPosSale({...body, 'complete': false});
          if (res['isSuccess'] == true && draftId != null && draftId.isNotEmpty) {
            // Đẩy nền: nhả khóa để máy nào cũng vào bàn được ngay.
            final dev = await PosDeviceIdentity.get();
            unawaited(_api.unlockPosSaleDraft(draftId, deviceId: dev.id, deviceName: dev.name));
          }
        } else {
          // Máy khác đã mở bàn này trên máy chủ → không gộp: lưu thành hóa đơn tách của bàn (thu ngân chọn khi mở bàn).
          res = await _api.createPosSale(conflictDraftBody(body, table['label']?.toString()));
        }
        if (res['isSuccess'] == true) await clearTable(tableId);
      } else {
        res = (draftId != null && draftId.isNotEmpty)
            ? await _api.updatePosSale(draftId, body)
            : await _api.createPosSale({...body, 'complete': false});
      }
      if (res['isSuccess'] == true) {
        done[e.key] = m['savedAt']?.toString();
      } else if (isConnectionFailure(res)) {
        break;
      } else {
        // Máy chủ từ chối (đơn đã thanh toán ở máy khác…) — giữ lại 3 ngày để quản lý xem, rồi bỏ.
        final saved = DateTime.tryParse(m['savedAt']?.toString() ?? '');
        if (saved != null && DateTime.now().difference(saved).inDays >= 3) done[e.key] = m['savedAt']?.toString();
      }
    }
    if (session != _session) return false;
    // Gỡ khỏi kho HIỆN TẠI đúng các giỏ vừa xử lý — không ghi đè cả kho bằng bản chụp đầu lượt: giỏ màn
    // bán lưu / gỡ trong lúc đang gửi sẽ bị mất hoặc sống lại rồi đẩy đè lên đơn của máy khác.
    final cur = Map<String, dynamic>.from((_vault['carts'] as Map?) ?? {});
    var removed = false;
    for (final d in done.entries) {
      final now = cur[d.key];
      if (now == null) continue;
      // Giỏ vừa được lưu bản mới hơn trong lúc gửi → giữ lại, lượt sau gửi tiếp.
      if (now is Map && now['savedAt']?.toString() != d.value) continue;
      cur.remove(d.key);
      removed = true;
    }
    _vault['carts'] = cur;
    return removed;
  }

  /// Bàn mở offline mà giỏ đã trống / đã đẩy xong và không còn mở trên màn bán → bỏ giữ bàn.
  bool _dropOrphanTables() {
    final carts = (_vault['carts'] as Map?) ?? const {};
    final t = Map<String, dynamic>.from((_vault['tables'] as Map?) ?? {});
    final before = t.length;
    t.removeWhere((_, v) {
      final key = v is Map ? v['cartKey']?.toString() : null;
      if (key == null) return true;
      return !carts.containsKey(key) && isLiveCart?.call(key) != true;
    });
    if (t.length == before) return false;
    _vault['tables'] = t;
    tablesVersion.value++;
    return true;
  }

  bool hasCart(String? key) => key != null && ((_vault['carts'] as Map?) ?? const {}).containsKey(key);

  /// Bản giữ giỏ trên máy (để mở lại bàn offline sau khi app bị tắt).
  Map<String, dynamic>? cartSnapshot(String? key) {
    if (key == null) return null;
    final v = ((_vault['carts'] as Map?) ?? const {})[key];
    return v is Map ? Map<String, dynamic>.from(v) : null;
  }

  /// Đăng xuất: trên web xóa bản giữ giỏ trong trình duyệt (máy dùng chung không lộ đơn ca trước).
  /// Android giữ nguyên FILE kho (đơn offline chưa gửi + lịch sử chống gian lận), chỉ gỡ khỏi bộ nhớ.
  Future<void> onLogout() async {
    final sid = _storeId;
    // Mọi nền tảng: gỡ kho khỏi bộ nhớ. Trước đây Android giữ nguyên kho + vòng đồng bộ mỗi phút, nên tài khoản
    // kế tiếp (cửa hàng khác) đăng nhập là đơn offline của cửa hàng cũ bị gửi bằng token mới → máy chủ từ chối,
    // đơn bị gắn «lỗi»; số thứ tự offline của hai cửa hàng lẫn vào nhau. File kho trên máy vẫn giữ nguyên:
    // người của cửa hàng cũ đăng nhập lại và mở màn bán là gửi tiếp.
    _session++;
    _ready = false;
    _vault = {};
    _storeId = null;
    _initDone = null;
    _refreshCounters();
    if (!kIsWeb || sid == null) return;
    try {
      await (await SharedPreferences.getInstance()).remove(_prefsVaultKey + sid);
    } catch (_) {}
  }

  /// Mở bàn trên máy chủ cho bàn đã mở lúc mất mạng — chỉ nhận khi bàn còn trống (requireFree).
  Future<Map<String, dynamic>> openOfflineTableOnServer(String resourceId, {int guestCount = 1}) async {
    final device = await PosDeviceIdentity.get();
    return _api.openPosResourceSession({
      'resourceId': resourceId,
      'deviceId': device.id,
      'deviceName': device.name,
      'guestCount': guestCount < 1 ? 1 : guestCount,
      'requireFree': true,
    });
  }

  /// Giỏ của bàn mở offline mà máy khác đã mở bàn đó → hóa đơn thứ 2 trên cùng bàn (không gắn phiên của
  /// máy kia), ghi chú để thu ngân gộp / thanh toán riêng.
  static Map<String, dynamic> conflictDraftBody(Map<String, dynamic> body, String? tableLabel) {
    final note = [
      'Giỏ mở offline${(tableLabel ?? '').isEmpty ? '' : ' tại $tableLabel'} — bàn đã có hóa đơn ở máy khác',
      if ((body['note']?.toString() ?? '').trim().isNotEmpty) body['note'].toString().trim(),
    ].join(' · ');
    // Máy chủ gắn thành hóa đơn tách của hóa đơn đang mở trên bàn: thanh toán riêng không trả bàn,
    // không xóa hóa đơn của máy kia.
    return {...body, 'complete': false, 'note': note, 'splitOfTableBill': true}
      ..remove('resourceSessionId')
      ..remove('expectedLockVersion');
  }

  /// Gửi lại đơn lỗi (quản lý đã xử lý nguyên nhân, vd mở lại ca / thêm hàng).
  Future<void> retryErrors() async {
    _serverErrorTries.clear();
    final list = sales;
    for (final r in list.where((r) => r.status == 'error')) {
      r.status = 'pending';
      r.error = null;
    }
    _vault['sales'] = list.map((e) => e.toJson()).toList();
    await _save();
    await syncAll();
  }
}


/// Máy chủ báo đơn nháp không còn (đã xóa / gộp / trả bàn / hủy) khi đồng bộ đơn offline của bàn.
@visibleForTesting
bool draftGoneForOfflineSync(Map<String, dynamic> res) {
  final code = res['statusCode'];
  if (code == 404) return true;
  final msg = (res['message'] ?? '').toString().toLowerCase();
  return code == 400 && msg.contains('chỉ sửa được đơn tạm');
}

/// Thân đơn offline gửi lại thành đơn mới khi nháp của bàn đã mất: bỏ liên kết nháp / bàn / phiên.
@visibleForTesting
Map<String, dynamic> offlineBodyWithoutDraft(Map<String, dynamic> body) {
  final out = Map<String, dynamic>.of(body)
    ..remove('baseLines')
    ..remove('expectedLockVersion')
    ..remove('resourceSessionId')
    ..remove('serviceResourceId')
    ..remove('invoiceSlot')
    ..remove('splitOfTableBill');
  final table = (body['serviceResourceName'] ?? body['tableName'])?.toString().trim() ?? '';
  final tag = 'Đơn offline của bàn${table.isEmpty ? '' : ' $table'} (đơn tạm đã đóng ở máy khác)';
  final note = (body['note'] ?? '').toString().trim();
  out['note'] = note.isEmpty ? tag : '$note · $tag';
  return out;
}
