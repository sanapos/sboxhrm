import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/hrm.dart';
import '../services/api_service.dart';
import '../services/signalr_service.dart';
import '../utils/navigation_notifier.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos_pack_voice_picker.dart';
import 'pos_kds_alert.dart';
import 'pos_voice_pack.dart';
import 'pos_voice_route.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

class PosTtsVoiceOption {
  const PosTtsVoiceOption({
    required this.name,
    required this.locale,
    required this.label,
    this.score = 0,
  });

  final String name;
  final String locale;
  final String label;
  final int score;
}

/// Loa đọc thông báo POS trên Android 6 (A6 / Sunmi T1).
/// `flutter_tts` yêu cầu minSdk 24 → dùng TextToSpeech native qua kênh
/// `com.sboxhrm/tts` (PosTts.kt). Máy không có giọng tiếng Việt → phát tiếng bíp.
class PosQrOrderVoiceAlert {
  PosQrOrderVoiceAlert._();

  @visibleForTesting
  PosQrOrderVoiceAlert.forTest();

  static final PosQrOrderVoiceAlert instance = PosQrOrderVoiceAlert._();

  static const _channel = MethodChannel('com.sboxhrm/tts');
  static const _voiceNameKey = 'pos_tts_voice_name';
  static const _rateKey = 'pos_tts_rate';

  StreamSubscription<Map<String, dynamic>>? _sub;
  String? _lastKey;
  DateTime? _lastAt;
  int _kdsForeground = 0;
  double _rate = 0.45;
  String? _voiceName;
  bool _prefsLoaded = false;
  List<PosTtsVoiceOption>? _cachedVoices;

  double get rate => _rate;
  String? get voiceName => _voiceName;

  void enterKds() => _kdsForeground++;
  void leaveKds() {
    if (_kdsForeground > 0) _kdsForeground--;
  }

  bool get _onKds => _kdsForeground > 0;

  /// Máy này có nhận «Gửi thu ngân» không (tài khoản có quyền thanh toán). Null = nhận.
  bool Function()? canTakePayment;

  Future<void> start({bool Function()? canTakePayment}) async {
    if (canTakePayment != null) this.canTakePayment = canTakePayment;
    if (_sub != null) return;
    _sub = SignalRService().onPosFloorChanged.listen(_onFloor);
  }

  Future<void> _loadPrefs() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      _voiceName = p.getString(_voiceNameKey);
      _packId = p.getString(_packIdKey);
      if (!kPosPackVoices.any((v) => v.id == _packId)) _packId = null;
      _rate = (p.getDouble(_rateKey) ?? 0.45).clamp(0.25, 0.75);
    } catch (_) {}
  }

  /// Thang flutter_tts (0.5 = bình thường) → TextToSpeech native (1.0 = bình thường).
  double get _nativeRate => _rate * 2;

  Future<List<PosTtsVoiceOption>> listVoices() async {
    if (_cachedVoices != null) return _cachedVoices!;
    if (kIsWeb) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listVoices');
      final out = <PosTtsVoiceOption>[];
      for (final e in (raw ?? const []).whereType<Map>()) {
        out.add(PosTtsVoiceOption(
          name: (e['name'] ?? '').toString(),
          locale: (e['locale'] ?? '').toString(),
          label: (e['label'] ?? '').toString(),
          score: (e['score'] as num?)?.toInt() ?? 0,
        ));
      }
      out.sort((a, b) => b.score.compareTo(a.score));
      _cachedVoices = out;
      return out;
    } catch (e) {
      debugPrint('POS TTS listVoices: $e');
      return const [];
    }
  }

  Future<void> setVoice(PosTtsVoiceOption voice) async {
    _voiceName = voice.name;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_voiceNameKey, voice.name);
    } catch (_) {}
    await _applyOptions();
  }

  Future<void> setRate(double rate) async {
    _rate = rate.clamp(0.25, 0.75);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setDouble(_rateKey, _rate);
    } catch (_) {}
    await _applyOptions();
  }

  Future<void> _applyOptions() async {
    if (kIsWeb) return;
    try {
      await _channel.invokeMethod('setOptions', {
        if (_voiceName != null) 'voice': _voiceName,
        'rate': _nativeRate,
      });
    } catch (_) {}
  }

  // ─── Chọn cách đọc ───────────────────────────────────────────────

  PosVoicePlan? _plan;
  PosTtsProbe _probe = const PosTtsProbe();
  Future<PosVoicePlan>? _planning;

  /// Cách đọc đang dùng (null = chưa dò xong).
  PosVoicePlan? get plan => _plan;

  /// Việc cần làm trên đúng máy này để nghe được món.
  String get guide => posVoiceGuide(_probe);

  /// Giọng trong app do khách chọn; null = tự động.
  String? _packId;
  String? get packVoiceId => _packId;
  static const _packIdKey = 'pos_voice_pack_id';

  Future<String?> _openPack(PosPackVoice v) =>
      _channel.invokeMethod<String>('voiceOpen', {'asset': v.asset, 'id': v.id});

  Future<int?> _openProgress() async {
    try {
      return await _channel.invokeMethod<int>('voiceProgress');
    } catch (_) {
      return null;
    }
  }

  /// Giọng đang chọn; máy không bung được thì dùng giọng đầu tiên trong app.
  Future<PosVoicePack?> _loadPack() async =>
      await PosVoicePack.load(id: _packId, open: _openPack) ?? (_packId == null ? null : await PosVoicePack.load());

  /// Chọn giọng có sẵn trong app (null = tự động). false = máy không dùng được giọng này, giữ giọng cũ.
  Future<bool> setPackVoice(String? id) async {
    await _loadPrefs();
    if (id != null && await PosVoicePack.load(id: id, open: _openPack) == null) return false;
    // Đang dò bộ đọc của máy: chờ xong, để kết quả dò không đè lên giọng vừa chọn.
    await _planning;
    _packId = id;
    _plan = id == null ? null : const PosVoicePlan(PosVoiceRoute.pack);
    try {
      final p = await SharedPreferences.getInstance();
      await (id == null ? p.remove(_packIdKey) : p.setString(_packIdKey, id));
    } catch (_) {}
    await _ensurePlan();
    return true;
  }

  /// Máy đọc được bằng bộ đọc quen dùng thì giữ nguyên, không dò gì thêm.
  /// [refresh]: dò lại khi mở màn bếp / mở bảng giọng đọc, phòng khi khách vừa cài bộ đọc mới.
  Future<PosVoicePlan> _ensurePlan({bool refresh = false}) {
    final cur = _plan;
    if (cur != null && (!refresh || cur.route == PosVoiceRoute.system)) return Future.value(cur);
    return _planning ??= _makePlan().whenComplete(() => _planning = null);
  }

  Future<PosVoicePlan> _makePlan() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return _plan = const PosVoicePlan(PosVoiceRoute.system);
    }
    await _loadPrefs();
    if (_packId != null && await _loadPack() != null) return _plan = const PosVoicePlan(PosVoiceRoute.pack);
    var sys = false;
    try {
      sys = await _channel.invokeMethod<bool>('viReady').timeout(const Duration(seconds: 12)) == true;
    } catch (e) {
      debugPrint('POS TTS hỏi tiếng Việt: $e');
    }
    if (!sys) {
      try {
        _probe = PosTtsProbe.fromMap(
            await _channel.invokeMethod<Map<dynamic, dynamic>>('ttsEngines').timeout(const Duration(seconds: 25)));
      } catch (e) {
        debugPrint('POS TTS dò bộ đọc: $e');
      }
    }
    final next = planPosVoice(
      systemHasVi: sys,
      engines: _probe.engines,
      packReady: !sys && await PosVoicePack.load() != null,
    );
    debugPrint('POS TTS cách đọc: $next');
    if (next.route == PosVoiceRoute.engine) {
      try {
        await _channel.invokeMethod<bool>('useEngine', {'engine': next.engine}).timeout(const Duration(seconds: 12));
      } catch (_) {}
    }
    return _plan = next;
  }

  /// Đọc bằng giọng đóng sẵn trong app. false = không có gói / bị dừng.
  Future<bool> _speakPack(String text) async {
    final pack = await _loadPack();
    if (pack == null) return false;
    try {
      final pcm = pack.render(text);
      if (pcm.isEmpty) return false;
      return await _channel.invokeMethod<bool>('playPcm', {
            'pcm': pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes),
            'rate': pack.sampleRate,
            // Thanh tốc độ của app: 0,45 là mức mặc định.
            'speed': _rate / 0.45,
          }) ==
          true;
    } catch (e) {
      debugPrint('POS TTS gói giọng: $e');
      return false;
    }
  }

  /// Dòng mô tả cách đọc trong bảng «Giọng đọc» khi máy không có bộ đọc tiếng Việt quen dùng.
  String _planNote() {
    if (_packId != null) return 'Đang dùng giọng có sẵn trong app, đọc được cả khi mất mạng.';
    switch (_plan?.route) {
      case PosVoiceRoute.pack:
        return 'Máy này không có bộ đọc tiếng Việt nên app dùng giọng có sẵn trong app, đọc được cả khi mất mạng.';
      case PosVoiceRoute.engine:
        return 'Bộ đọc mặc định của máy không có tiếng Việt nên app dùng bộ đọc khác đã cài trên máy.';
      default:
        return posVoiceGuide(_probe);
    }
  }

  Future<void> preview() => speak(
        'Xin chào. Đây là giọng đọc. Đã thanh toán chuyển khoản thành công.',
      );

  Future<void> showSettingsSheet(BuildContext context) async {
    await _loadPrefs();
    Future<List<PosTtsVoiceOption>> machineVoices(PosVoicePlan p) async =>
        p.route == PosVoiceRoute.system || p.route == PosVoiceRoute.engine ? await listVoices() : const [];
    // Đã biết cách đọc thì mở bảng ngay, dò lại bộ đọc của máy ở phía sau (máy yếu dò mất vài giây).
    final known = _plan;
    final fresh = _ensurePlan(refresh: true);
    var plan = known ?? await fresh;
    var voices = await machineVoices(plan);
    final hasPack = !kIsWeb && defaultTargetPlatform == TargetPlatform.android && await PosVoicePack.bundled();
    if (!context.mounted) return;
    StateSetter? redraw;
    if (known != null) {
      unawaited(fresh.then((p) async {
        final changed = p.route != plan.route;
        plan = p;
        if (changed) voices = await machineVoices(p);
        redraw?.call(() {});
      }));
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        redraw = setLocal;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('Giọng đọc'),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
                ),
                const SizedBox(height: 12),
                Text(tr('Tốc độ: ${(_rate * 100).round()}%')),
                Slider(
                  value: _rate,
                  min: 0.25,
                  max: 0.75,
                  divisions: 10,
                  onChanged: (v) => setLocal(() => _rate = v),
                  onChangeEnd: (v) => unawaited(setRate(v)),
                ),
                if (plan.route != PosVoiceRoute.system) Text(tr(_planNote())),
                // Nguồn giọng: giấy phép yêu cầu ghi tên.
                if (plan.route == PosVoiceRoute.pack)
                  Text(posPackVoice(_packId).credit, style: TextStyle(fontSize: 11)),
                if (hasPack) ...[
                  const SizedBox(height: 8),
                  PosPackVoicePicker(
                    selected: _packId,
                    tr: tr,
                    progress: _openProgress,
                    onPick: (id) async {
                      final ok = await setPackVoice(id);
                      plan = await _ensurePlan();
                      if (ctx.mounted) setLocal(() {});
                      if (ok) unawaited(preview());
                      return ok;
                    },
                  ),
                ],
                if (voices.isNotEmpty)
                  SizedBox(
                    height: 220,
                    child: ListView.builder(
                      itemCount: voices.length,
                      itemBuilder: (_, i) {
                        final v = voices[i];
                        final on = v.name == _voiceName;
                        return ListTile(
                          dense: true,
                          selected: on,
                          title: Text(v.label),
                          subtitle: Text(v.locale),
                          trailing: on ? const Icon(Icons.check) : null,
                          onTap: () async {
                            if (_packId != null) plan = await setPackVoice(null).then((_) => _ensurePlan());
                            await setVoice(v);
                            if (ctx.mounted) setLocal(() {});
                          },
                        );
                      },
                    ),
                  ),
                TextButton.icon(
                  onPressed: () => unawaited(preview()),
                  icon: const Icon(Icons.record_voice_over),
                  label: Text(tr('Nghe thử')),
                ),
              ],
            ),
          ),
        );
      }),
    );
    redraw = null;
  }

  static bool _isKdsOnlyGuestAlert(String reason) =>
      reason == 'qrcallpayment' ||
      reason == 'qrcallstaff' ||
      reason == 'qrpaidconfirm';

  void _onFloor(Map<String, dynamic> event) {
    final reason =
        (event['reason'] ?? event['Reason'] ?? '').toString().toLowerCase();
    if (_onKds && _isKdsOnlyGuestAlert(reason)) return;
    // Nhiều chi nhánh: sự kiện của chi nhánh khác không đọc loa / hiện thông báo trên máy này («Tất cả» thì nhận hết).
    final evBranch = (event['branchId'] ?? event['BranchId'] ?? '').toString().trim().toLowerCase();
    final myBranch = (ApiService.currentBranchId ?? '').trim().toLowerCase();
    if (evBranch.isNotEmpty && myBranch.isNotEmpty && myBranch != 'all' && evBranch != myBranch) return;
    final table =
        (event['tableName'] ?? event['TableName'] ?? '').toString().trim();
    final extra =
        (event['message'] ?? event['Message'] ?? '').toString().trim();
    final orderId = (event['orderId'] ?? event['OrderId'] ?? '').toString();
    late final String title;
    late final String spoken;
    var playAlertSound = false;
    var paymentProblem = false;
    switch (reason) {
      case 'qrorder':
        final needsConfirm = extra.toLowerCase().contains('needsconfirm');
        playAlertSound = needsConfirm;
        title = needsConfirm ? 'QR cần xác nhận' : 'QR order tại bàn';
        spoken = needsConfirm
            ? (table.isEmpty
                ? 'Có đơn QR cần xác nhận trước khi in bếp'
                : 'Có đơn QR cần xác nhận $table trước khi in bếp')
            : (table.isEmpty
                ? 'Có khách đặt món tại bàn'
                : 'Có khách đặt món $table');
        break;
      case 'qronlineorder':
        playAlertSound = true;
        title = 'Đơn online — gọi lại khách';
        spoken = extra.isNotEmpty
            ? 'Có đơn đặt online. $extra. Gọi lại khách để xác nhận.'
            : 'Có đơn đặt hàng online. Gọi lại khách để xác nhận.';
        break;
      case 'qronlinestatus':
        title = 'Cập nhật đơn online';
        spoken = extra.isNotEmpty
            ? 'Đơn online. $extra'
            : 'Trạng thái đơn online đã cập nhật';
        break;
      case 'qrcallpayment':
        title = 'Gọi thanh toán';
        spoken =
            table.isEmpty ? 'Có khách gọi thanh toán' : '$table gọi thanh toán';
        break;
      case 'qrcallstaff':
        title = 'Gọi phục vụ';
        spoken = table.isEmpty ? 'Có khách gọi phục vụ' : '$table gọi phục vụ';
        break;
      case 'qrpaidconfirm':
        title = 'Khách xác nhận QR';
        spoken = extra.isNotEmpty
            ? extra
            : (table.isEmpty
                ? 'Khách xác nhận đã thanh toán QR. Thu ngân kiểm tra giao dịch.'
                : '$table xác nhận đã thanh toán QR. Thu ngân kiểm tra giao dịch.');
        break;
      case 'paymentrequested':
        // Tài khoản Order «Gửi thu ngân» — chỉ máy có quyền thanh toán báo (máy order khác không bị làm phiền).
        if (canTakePayment?.call() == false) return;
        playAlertSound = true;
        title = 'Gửi thu ngân';
        spoken = extra.isNotEmpty
            ? extra
            : (table.isEmpty ? 'Có đơn cần thanh toán' : '$table cần thanh toán');
        break;
      case 'tingeepaymentconfirmed':
        playAlertSound = true;
        // Server báo CK thiếu / chưa hoàn tất được đơn → cảnh báo, không báo «Đã thanh toán».
        final lower = extra.toLowerCase();
        paymentProblem = lower.startsWith('chuyển khoản thiếu') ||
            lower.contains('chưa hoàn tất được đơn');
        title = paymentProblem ? 'Cần kiểm tra chuyển khoản' : 'Đã thanh toán';
        spoken = extra.isNotEmpty
            ? extra
            : (table.isEmpty
                ? 'Đã thanh toán chuyển khoản thành công'
                : 'Đã thanh toán chuyển khoản $table');
        break;
      default:
        return;
    }
    final key = '$reason|$orderId|$table';
    final now = DateTime.now();
    if (_lastKey == key &&
        _lastAt != null &&
        now.difference(_lastAt!) < const Duration(seconds: 8)) {
      return;
    }
    _lastKey = key;
    _lastAt = now;
    unawaited(speak(spoken));
    final isOnlineOrder = reason == 'qronlineorder' ||
        reason == 'qronlinestatus' ||
        table.toLowerCase() == 'online';
    NotificationOverlayManager().show(
      title: title,
      message: spoken,
      type: paymentProblem
          ? NotificationType.warning
          : (reason == 'tingeepaymentconfirmed'
              ? NotificationType.success
              : NotificationType.info),
      duration: const Duration(seconds: 5),
      playSound: playAlertSound,
      onTap: isOnlineOrder || reason == 'tingeepaymentconfirmed' || reason == 'paymentrequested'
          ? () {
              if (isOnlineOrder) {
                NavigationNotifier.pendingOpenQrOnlineOrders.value = true;
              }
              NavigationNotifier.posHubTab.value = 2;
              NavigationNotifier.goToModule('PosSell');
            }
          : null,
    );
  }

  Future<void> speak(String text) => speakSequence([text]);

  Future<void> stopSpeaking() async {
    if (kIsWeb) return;
    _packQueue.clear();
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }

  /// Native speak dùng QUEUE_FLUSH → ghép các phần thành một câu để không cắt nhau.
  /// [append]: thông báo tự động (đơn mới / hủy) đọc nối sau câu đang đọc (QUEUE_ADD),
  /// không cắt ngang phần còn lại của đơn trước.
  Future<void> speakSequence(List<String> parts, {bool append = false}) async {
    final text = parts
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .join('. ');
    if (text.isEmpty || kIsWeb) return;
    await _loadPrefs();
    final plan = await _ensurePlan();
    if (plan.route == PosVoiceRoute.pack) {
      if (!append) {
            _packQueue.clear();
        unawaited(_channel.invokeMethod('stop').catchError((_) => null));
      }
      _packQueue.add(text);
      if (!_packBusy) unawaited(_drainPack());
      return;
    }
    if (plan.route == PosVoiceRoute.chime) {
      // Không đọc được: kêu chuông, đừng đọc tiếng Việt bằng giọng Anh.
      await PosKdsAlert.playBell();
      return;
    }
    try {
      await _channel.invokeMethod('speak', {
        'text': text,
        if (append) 'append': true,
        if (_voiceName != null) 'voice': _voiceName,
        'rate': _nativeRate,
      });
    } catch (e) {
      debugPrint('POS TTS speak: $e');
    }
  }

  final List<String> _packQueue = [];
  bool _packBusy = false;

  /// Gói giọng phát lần lượt từng câu; bấm đọc lại thì bỏ câu đang phát.
  Future<void> _drainPack() async {
    _packBusy = true;
    try {
      while (_packQueue.isNotEmpty) {
        await _speakPack(_packQueue.removeAt(0));
      }
    } finally {
      _packBusy = false;
    }
  }

  /// Âm lượng loa ngoài: {music, musicMax, viAvailable}. null trên web / lỗi kênh.
  Future<Map<String, dynamic>?> audioState() async {
    if (kIsWeb) return null;
    try {
      final r = await _channel.invokeMethod<Map<dynamic, dynamic>>('audioState');
      if (r == null) return null;
      return Map<String, dynamic>.from(r)..['viAvailable'] = (await _ensurePlan()).canSpeak;
    } catch (_) {
      return null;
    }
  }

  /// Nâng loa ngoài lên tối thiểu [percent]% (không hạ nếu đang to hơn). Trả mức mới.
  Future<int?> ensureVolume({int percent = 60}) async {
    if (kIsWeb) return null;
    try {
      return await _channel.invokeMethod<int>('ensureVolume', {'percent': percent});
    } catch (_) {
      return null;
    }
  }

  Future<void> beep() async {
    if (kIsWeb) return;
    try {
      await _channel.invokeMethod('beep');
    } catch (_) {}
  }

  Future<void> warmUp() async {
    await _loadPrefs();
    await _applyOptions();
    await _ensurePlan(refresh: true);
  }
}
