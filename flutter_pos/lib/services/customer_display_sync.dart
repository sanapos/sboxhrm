import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/sbox_endpoints.dart';
import '../models/customer_display_models.dart';
import '../utils/pos_einvoice_qr.dart';
import 'api_service.dart';
import 'customer_display_bridge_stub.dart'
    if (dart.library.html) 'customer_display_bridge_web.dart'
    if (dart.library.io) 'customer_display_bridge_io.dart' as bridge;

/// Loại màn phụ chọn riêng cho MÁY NÀY (ghi đè thiết lập cửa hàng).
enum CustomerDisplayLocalTarget {
  /// Theo thiết lập cửa hàng.
  store,
  /// Màn phụ gắn trên máy (Presentation / T1).
  local,
  /// Không mở màn trên máy — chỉ đẩy lên link TV / trình duyệt.
  window,
  /// Máy này không dùng màn khách (máy order cầm tay…).
  off,
}

/// Đồng bộ trạng thái màn hình phụ giữa máy thu ngân ↔ màn khách.
///
/// POS và màn phụ chạy **2 FlutterEngine riêng** — EventChannel đẩy tức thì,
/// thêm đọc lại SharedPreferences định kỳ phòng khi lỡ sự kiện.
///
/// Link xem từ xa: mỗi máy có link riêng `?v=<mã cửa hàng>-<mã máy>`. Link chung `?v=<mã cửa hàng>`
/// (bản cũ) do MỘT máy giữ — máy đẩy đầu tiên, mất quyền khi 3 phút không cập nhật (máy chủ quyết).
class CustomerDisplaySync extends ChangeNotifier {
  CustomerDisplaySync._();
  static final CustomerDisplaySync instance = CustomerDisplaySync._();

  static const _prefsKey = 'sbox_customer_display_state_v1';
  static const _viewerCodePrefsKey = 'sbox_customer_display_viewer_code_v1';
  static const _deviceCodePrefsKey = 'sbox_customer_display_device_code_v1';
  static const _localTargetPrefsKey = 'sbox_customer_display_local_target_v1';

  /// Máy chủ coi trạng thái quá tuổi này là «máy thu ngân mất kết nối» → POS đẩy lại định kỳ.
  static const heartbeat = Duration(seconds: 45);

  CustomerDisplayState _state = CustomerDisplayState.idle;
  CustomerDisplayConfig _config = const CustomerDisplayConfig();
  StreamSubscription<String>? _nativeSub;
  Timer? _pollTimer;
  Timer? _heartbeatTimer;
  bool _listening = false;
  bool _pollBusy = false;
  String? _localViewerCode;
  String? _deviceCode;
  bool _sharedOwned = false;
  bool _claimShared = false;
  CustomerDisplayLocalTarget _localTarget = CustomerDisplayLocalTarget.store;

  /// Mã máy (PosDeviceIdentity) — gắn vào state.
  String? deviceId;

  CustomerDisplayState get state => _state;
  CustomerDisplayConfig get config => _config;
  bool get enabled => _config.enabled;

  /// Máy này đang giữ link chung của cửa hàng.
  bool get sharedLinkOwned => _sharedOwned;

  CustomerDisplayLocalTarget get localTarget => _localTarget;

  /// Loại màn thật sự dùng trên máy này.
  CustomerDisplayTarget? get effectiveTarget {
    switch (_localTarget) {
      case CustomerDisplayLocalTarget.store:
        return _config.target;
      case CustomerDisplayLocalTarget.local:
        return _config.target == CustomerDisplayTarget.window
            ? CustomerDisplayTarget.t1Native
            : _config.target;
      case CustomerDisplayLocalTarget.window:
        return CustomerDisplayTarget.window;
      case CustomerDisplayLocalTarget.off:
        return null;
    }
  }

  /// Máy này vẽ màn khách trên display phụ gắn liền (không phải link).
  /// Cửa hàng chưa từng lưu thiết lập: máy T1 đang dùng vẫn hiện màn khách như trước.
  bool get localDisplayWanted {
    final t = effectiveTarget;
    if (t == null || t == CustomerDisplayTarget.window) return false;
    return _config.enabled || !_config.configured || _localTarget == CustomerDisplayLocalTarget.local;
  }

  /// Báo native (T1 DSKernel / Presentation) bật / tắt màn khách gắn trên máy.
  void _syncNativeLocal() {
    unawaited(bridge.CustomerDisplayPlatformBridge.setLocal(
      on: localDisplayWanted,
      mode: (effectiveTarget ?? CustomerDisplayTarget.window).wire,
      storeName: _state.storeName,
    ));
  }

  /// Tự mở màn khách khi vào bán hàng: máy Android có màn phụ gắn liền luôn mở (màn đã đặt sẵn trước mặt khách);
  /// trình duyệt / iOS chỉ mở cửa sổ khi bật «Tự mở khi vào bán hàng».
  bool get autoOpenWanted => kIsWeb ? _config.autoOpenOnPos : localDisplayWanted;

  Future<void> setLocalTarget(CustomerDisplayLocalTarget t) async {
    _localTarget = t;
    if (!kIsWeb && !localDisplayWanted) unawaited(closeSecondary());
    _syncNativeLocal();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_localTargetPrefsKey, t.name);
    } catch (_) {}
  }

  String _origin() {
    if (kIsWeb) {
      try {
        final origin = Uri.base.origin;
        if (origin.isNotEmpty) return origin;
      } catch (_) {}
    }
    return SboxEndpoints.publicSiteFor(ApiService.baseUrl);
  }

  /// Mã xem riêng của máy này: «mã cửa hàng-mã máy».
  String get deviceViewerCode => '${ensureViewerCode()}-${ensureDeviceCode()}';

  /// Link màn khách của RIÊNG máy này (không lẫn đơn quầy khác).
  /// Dùng path `/customer-display` (không dùng `/#/...`) vì `/` phục vụ home.html SEO.
  String get viewerBrowserLink => '${_origin()}/customer-display?v=$deviceViewerCode';

  /// Link chung của cửa hàng (bản cũ) — chỉ hiện đơn của máy đang giữ link.
  String get sharedBrowserLink => '${_origin()}/customer-display?v=${ensureViewerCode()}';

  /// Đảm bảo có mã cửa hàng ≥4 ký tự (ổn định qua prefs / config server).
  String ensureViewerCode() {
    final fromCfg = _config.viewerCode.trim();
    if (fromCfg.length >= 4) {
      _localViewerCode = fromCfg;
      return fromCfg;
    }
    final local = (_localViewerCode ?? '').trim();
    if (local.length >= 4) {
      _config = _config.copyWith(viewerCode: local);
      return local;
    }
    final generated = CustomerDisplayConfig.newViewerCode();
    _localViewerCode = generated;
    _config = _config.copyWith(viewerCode: generated);
    unawaited(_persist(_viewerCodePrefsKey, generated));
    return generated;
  }

  /// Mã máy 5 ký tự, sinh một lần, giữ trong máy.
  String ensureDeviceCode() {
    final c = (_deviceCode ?? '').trim();
    if (c.length >= 3) return c;
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rnd = Random.secure();
    final gen = List.generate(5, (_) => chars[rnd.nextInt(chars.length)]).join();
    _deviceCode = gen;
    unawaited(_persist(_deviceCodePrefsKey, gen));
    return gen;
  }

  void applyConfig(CustomerDisplayConfig config) {
    final incoming = config.viewerCode.trim();
    String code;
    if (incoming.length >= 4) {
      code = incoming;
      _localViewerCode = incoming;
      unawaited(_persist(_viewerCodePrefsKey, incoming));
    } else {
      final local = (_localViewerCode ?? _config.viewerCode).trim();
      code = local.length >= 4 ? local : CustomerDisplayConfig.newViewerCode();
      _localViewerCode = code;
      unawaited(_persist(_viewerCodePrefsKey, code));
    }
    _config = config.copyWith(viewerCode: code);
    _syncNativeLocal();
    _restartHeartbeat();
    notifyListeners();
  }

  Future<void> _persist(String key, String value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (_) {}
  }

  bool _localLoaded = false;

  /// Đọc mã máy / loại màn riêng của máy từ bộ nhớ máy (một lần) — màn thiết lập gọi trước khi hiện link.
  Future<void> ensureLocalLoaded() async {
    if (_localLoaded) return;
    await _loadLocal();
  }

  Future<void> _loadLocal() async {
    _localLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final c = (prefs.getString(_viewerCodePrefsKey) ?? '').trim();
      if (c.length >= 4) _localViewerCode = c;
      final d = (prefs.getString(_deviceCodePrefsKey) ?? '').trim();
      if (d.length >= 3) _deviceCode = d;
      final t = prefs.getString(_localTargetPrefsKey);
      for (final v in CustomerDisplayLocalTarget.values) {
        if (v.name == t) _localTarget = v;
      }
    } catch (_) {}
  }

  /// [pollStorage]: màn khách đọc lại trạng thái định kỳ phòng lỡ sự kiện; máy bán hàng (bên phát) không cần —
  /// trước đây máy bán hàng cũng đọc prefs + gọi kênh native 2,5 giây/lần suốt ca.
  Future<void> startListening({bool pollStorage = true}) async {
    if (_listening) {
      if (pollStorage) _startPollTimer();
      return;
    }
    _listening = true;
    await _loadLocal();
    ensureViewerCode();
    ensureDeviceCode();
    await _pullLatestFromStorage();
    notifyListeners();

    _nativeSub?.cancel();
    final stream = bridge.CustomerDisplayPlatformBridge.nativeStateStream();
    if (stream != null) {
      _nativeSub = stream.listen(
        (raw) {
          final s = CustomerDisplayState.tryDecode(raw);
          if (s == null) return;
          _applyIfNewer(s);
        },
        onError: (Object e) {
          debugPrint('CustomerDisplay events: $e');
        },
        cancelOnError: false,
      );
    }

    // Phòng lỡ sự kiện: đọc lại prefs. 2.5s đủ; 800ms gây I/O prefs liên tục trên Sunmi.
    _pollTimer?.cancel();
    _pollTimer = null;
    if (pollStorage) _startPollTimer();
  }

  void _startPollTimer() {
    if (_pollTimer != null) return;
    _pollTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
      unawaited(_pollStorage());
    });
  }

  Future<void> _pollStorage() async {
    if (_pollBusy) return;
    _pollBusy = true;
    try {
      await _pullLatestFromStorage();
    } finally {
      _pollBusy = false;
    }
  }

  Future<void> _pullLatestFromStorage() async {
    try {
      final cached = await bridge.CustomerDisplayPlatformBridge.readNative();
      final fromBridge = CustomerDisplayState.tryDecode(cached);
      if (fromBridge != null) {
        _applyIfNewer(fromBridge);
      }
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      final local = CustomerDisplayState.tryDecode(prefs.getString(_prefsKey));
      if (local != null) {
        _applyIfNewer(local);
      }
    } catch (_) {}
  }

  void _applyIfNewer(CustomerDisplayState s) {
    if (s.updatedAtMs < _state.updatedAtMs) return;
    if (s.updatedAtMs == _state.updatedAtMs) return;
    _state = s;
    notifyListeners();
  }

  /// Đẩy trạng thái. [stillValid] trả false sau await I/O → bỏ (lần đẩy mới hơn đã thay).
  Future<void> publish(
    CustomerDisplayState next, {
    bool Function()? stillValid,
  }) async {
    final stamped = next.copyWith(
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      idleSeconds: _config.idleSeconds,
      videoSound: _config.videoSound,
      deviceId: deviceId,
    );
    if (stillValid != null && !stillValid()) return;
    _state = stamped;
    notifyListeners();

    final json = stamped.encode();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, json);
    } catch (_) {}
    if (stillValid != null && !stillValid()) return;
    await bridge.CustomerDisplayPlatformBridge.publishNative(await _nativeJson(stamped, json));

    if (stillValid != null && !stillValid()) return;
    _putRemote(json);
  }

  String? _qrPngFor;
  String? _qrPngB64;

  /// Màn gọn native (T1 DSKernel / Presentation) không tự vẽ được QR: gửi kèm ảnh PNG vẽ từ chuỗi VietQR
  /// (chỉ cho native — bản lưu máy / gửi máy chủ không mang ảnh).
  Future<String> _nativeJson(CustomerDisplayState s, String json) async {
    if (kIsWeb || s.phase != CustomerDisplayPhase.qr) return json;
    final payload = (s.qrPayload ?? '').trim();
    if (payload.isEmpty) return json;
    if (_qrPngFor != payload) {
      final bytes = await posQrPngBytes(payload, size: 400);
      _qrPngFor = payload;
      _qrPngB64 = bytes == null ? null : base64Encode(bytes);
    }
    final b64 = _qrPngB64;
    if (b64 == null) return json;
    return jsonEncode({...s.toJson(), 'qrPngB64': b64});
  }

  /// Vừa đổi ảnh / video / logo trong thiết lập: cập nhật ngay trên màn khách, giữ nguyên hóa đơn đang hiện.
  /// Ảnh sản phẩm giữ theo danh sách máy bán hàng đã đẩy (vào lại bán hàng thì lấy đủ).
  /// [productItems]: vừa đổi danh sách sản phẩm → chiếu ngay danh sách mới.
  Future<void> refreshMedia(
    String Function(String raw) resolve, {
    List<CustomerDisplayPromoItem>? productItems,
  }) async {
    if (!_config.enabled || _state.updatedAtMs == 0) return;
    final own = [
      for (final u in _config.promoVideoUrls)
        if (resolve(u).isNotEmpty) CustomerDisplayPromoItem(title: 'Giới thiệu', videoUrl: resolve(u)),
      for (final u in _config.promoImageUrls)
        if (resolve(u).isNotEmpty) CustomerDisplayPromoItem(title: '', imageUrl: resolve(u)),
    ];
    await publish(_state.copyWith(
      promoItems: [
        ...own,
        if (_config.useProductImages && productItems != null)
          ...productItems
        else if (_config.useProductImages)
          ..._state.promoItems.where((e) => (e.videoUrl ?? '').isEmpty && e.title.isNotEmpty),
      ],
      logoUrl: _config.logoUrl,
    ));
  }

  void _putRemote(String json) {
    if (!_config.enabled || _localTarget == CustomerDisplayLocalTarget.off) return;
    final code = ensureViewerCode();
    if (code.length < 4) return;
    final claim = _claimShared;
    _claimShared = false;
    unawaited(ApiService()
        .putPosCustomerDisplayState(
      stateJson: json,
      viewerCode: code,
      deviceCode: ensureDeviceCode(),
      claimShared: claim,
    )
        .then((res) {
      final data = res['data'];
      if (res['isSuccess'] == true && data is Map) {
        final owned = data['sharedOwned'] == true;
        if (owned != _sharedOwned) {
          _sharedOwned = owned;
          notifyListeners();
        }
      }
    }));
    _restartHeartbeat();
  }

  /// Lần đẩy kế tiếp giành link chung cho máy này.
  void claimSharedLink() {
    _claimShared = true;
    if (_state.updatedAtMs > 0) _putRemote(_state.encode());
  }

  /// Máy chủ coi state quá 2 phút là mất kết nối → giỏ đứng yên vẫn đẩy lại 45 giây/lần.
  void _restartHeartbeat() {
    _heartbeatTimer?.cancel();
    if (!_config.enabled || _state.updatedAtMs == 0) return;
    _heartbeatTimer = Timer(heartbeat, () {
      if (_state.updatedAtMs == 0) return;
      _putRemote(_state.encode());
    });
  }

  /// Áp state từ API (máy xem từ xa).
  void applyRemoteStateJson(String? raw) {
    final s = CustomerDisplayState.tryDecode(raw);
    if (s == null) return;
    _applyIfNewer(s);
  }

  Future<void> publishIdle({
    List<CustomerDisplayPromoItem>? promoItems,
    String? storeName,
    String? logoUrl,
    bool Function()? stillValid,
  }) {
    return publish(
      CustomerDisplayState(
        mode: CustomerDisplayMode.idle,
        phaseRaw: CustomerDisplayPhase.idle.name,
        promoItems: promoItems ?? _state.promoItems,
        storeName: storeName ?? _state.storeName,
        logoUrl: logoUrl ?? _state.logoUrl,
        idleSeconds: _config.idleSeconds,
      ),
      stillValid: stillValid,
    );
  }

  String get lastOpenReason =>
      bridge.CustomerDisplayPlatformBridge.lastOpenReason;

  Future<bool> hasSecondaryDisplay() =>
      bridge.CustomerDisplayPlatformBridge.hasSecondaryDisplay();

  /// Máy không dùng màn gắn liền → gửi «window»: native tắt Presentation đang mở, không mở màn mới.
  Future<bool> openSecondary() {
    final t = effectiveTarget ?? CustomerDisplayTarget.window;
    return bridge.CustomerDisplayPlatformBridge.openSecondary(
      mode: localDisplayWanted ? t.wire : CustomerDisplayTarget.window.wire,
      url: kIsWeb ? viewerBrowserLink : null,
    );
  }

  Future<bool> closeSecondary() =>
      bridge.CustomerDisplayPlatformBridge.closeSecondary();

  Future<List<Map<String, dynamic>>> listDisplays() =>
      bridge.CustomerDisplayPlatformBridge.listDisplays();

  @override
  void dispose() {
    _pollTimer?.cancel();
    _heartbeatTimer?.cancel();
    _nativeSub?.cancel();
    super.dispose();
  }
}
