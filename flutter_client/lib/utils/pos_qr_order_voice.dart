import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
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
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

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

/// Loa POS: đọc món KDS + thông báo QR (không phát QR trên màn KDS).
class PosQrOrderVoiceAlert {
  PosQrOrderVoiceAlert._();

  @visibleForTesting
  PosQrOrderVoiceAlert.forTest();

  static final PosQrOrderVoiceAlert instance = PosQrOrderVoiceAlert._();

  static const _voiceNameKey = 'pos_tts_voice_name';
  static const _voiceLocaleKey = 'pos_tts_voice_locale';
  static const _rateKey = 'pos_tts_rate';
  /// Một lần: xóa giọng prefs cũ (thường network/server) khiến A7 không đọc được.
  static const _voiceMigratedKey = 'pos_tts_voice_migrated_v3';

  StreamSubscription<Map<String, dynamic>>? _sub;
  FlutterTts? _tts;
  String? _lastKey;
  DateTime? _lastAt;
  int _kdsForeground = 0;
  String? _voiceName;
  String? _voiceLocale;
  double _rate = 0.45;
  bool _prefsLoaded = false;
  bool _voiceApplied = false;
  /// true = chỉ setLanguage(vi-VN), không setVoice (ổn định nhất trên C20Lite).
  bool _languageOnly = false;
  List<PosTtsVoiceOption>? _cachedVoices;
  int _speakGen = 0;
  bool _speaking = false;
  final List<String> _speakQueue = [];
  bool _drainingSpeak = false;
  Completer<void>? _utteranceDone;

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
    // Không init TTS lúc login — V2s/A7 3GB + engine Google TTS dễ OOM / crash.
    _sub = SignalRService().onPosFloorChanged.listen(_onFloor);
  }

  Future<void> _loadPrefs() async {
    if (_prefsLoaded) return;
    _prefsLoaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      if (!(p.getBool(_voiceMigratedKey) ?? false)) {
        await p.remove(_voiceNameKey);
        await p.remove(_voiceLocaleKey);
        await p.setBool(_voiceMigratedKey, true);
      }
      _voiceName = p.getString(_voiceNameKey);
      _packId = p.getString(_packIdKey);
      if (!kPosPackVoices.any((v) => v.id == _packId)) _packId = null;
      _voiceLocale = p.getString(_voiceLocaleKey);
      _rate = (p.getDouble(_rateKey) ?? 0.45).clamp(0.25, 0.75);
      if (_isUnreliableVoice(_voiceName)) {
        _voiceName = null;
        _voiceLocale = null;
        await p.remove(_voiceNameKey);
        await p.remove(_voiceLocaleKey);
      }
    } catch (_) {}
  }

  static bool _isUnreliableVoice(String? name) {
    if (name == null || name.isEmpty) return false;
    final n = name.toLowerCase();
    return n.contains('network') ||
        n.contains('server') ||
        n.contains('wavenet') ||
        n.contains('neural') ||
        n.contains('-x-gft-');
  }

  Future<void> _ensureTts() async {
    await _loadPrefs();
    if (_tts != null) {
      if (!_voiceApplied) {
        await _applyVoiceAndRate(_tts!);
        _voiceApplied = true;
      }
      return;
    }
    final tts = FlutterTts();
    try {
      // Không gọi setEngine sau FlutterTts() — plugin gửi onInit 2 lần,
      // A7 crash native: IllegalStateException Reply already submitted.
      await tts.setLanguage('vi-VN');
      await tts.setVolume(1.0);
      await tts.setPitch(1.0);
      if (!kIsWeb) {
        await tts.awaitSpeakCompletion(false);
      }
      await _applyVoiceAndRate(tts);
      _voiceApplied = true;
    } catch (e) {
      debugPrint('QR order TTS init: $e');
    }
    _tts = tts;
  }

  Future<void> _applyVoiceAndRate(FlutterTts tts) async {
    try {
      await tts.setSpeechRate(_rate);
    } catch (_) {}
    try {
      await tts.setLanguage('vi-VN');
    } catch (_) {}

    // A7: setVoice với giọng không cấp cho app → im tiếng.
    // Mặc định chỉ dùng locale; chỉ setVoice khi user chọn giọng local ổn.
    if (_languageOnly ||
        _voiceName == null ||
        _voiceName!.isEmpty ||
        _voiceLocale == null ||
        _voiceLocale!.isEmpty ||
        _isUnreliableVoice(_voiceName)) {
      _languageOnly = true;
      return;
    }

    try {
      final ok = await tts.setVoice({
        'name': _voiceName!,
        'locale': _voiceLocale!,
      });
      // flutter_tts: 1 = success trên Android.
      if (ok == 0 || ok == false) {
        debugPrint('POS TTS setVoice failed → language-only');
        await _fallbackLanguageOnly(tts);
      } else {
        _languageOnly = false;
      }
    } catch (e) {
      debugPrint('POS TTS setVoice error: $e');
      await _fallbackLanguageOnly(tts);
    }
  }

  Future<void> _fallbackLanguageOnly(FlutterTts tts) async {
    _languageOnly = true;
    _voiceName = null;
    _voiceLocale = null;
    try {
      final p = await SharedPreferences.getInstance();
      await p.remove(_voiceNameKey);
      await p.remove(_voiceLocaleKey);
    } catch (_) {}
    try {
      await tts.setLanguage('vi-VN');
    } catch (_) {}
  }

  static int scoreVoice(String name, String locale) {
    final n = name.toLowerCase();
    final loc = locale.toLowerCase();
    if (!loc.startsWith('vi')) return -100;
    var s = 10;
    // Local ổn định trên A7; network/server dễ «voice not available» / ANR.
    if (n.contains('local') && !n.contains('server')) s += 25;
    if (n.contains('vif') || n.contains('female')) s += 8;
    if (n.contains('wavenet') || n.contains('neural') || n.contains('natural')) {
      s -= 20;
    }
    if (n.contains('network') || n.contains('server') || n.contains('-x-gft-')) {
      s -= 50;
    }
    if (n.contains('vid') || n.contains('male')) s -= 3;
    return s;
  }

  static String labelVoice(String name, String locale) {
    final n = name.toLowerCase();
    final tags = <String>[];
    if (n.contains('wavenet') || n.contains('neural') || n.contains('natural')) {
      tags.add('Mượt');
    } else if (n.contains('network') || n.contains('server')) {
      tags.add('Mạng');
    } else {
      tags.add('Máy');
    }
    if (n.contains('female') || n.contains('vif')) {
      tags.add('Nữ');
    } else if (n.contains('male') || n.contains('vid')) {
      tags.add('Nam');
    }
    var short = name
        .replaceAll(RegExp(r'com\.google\.android\.tts[.:]?', caseSensitive: false), '')
        .replaceAll(RegExp(r'vi[-_]?vn[-_.]?', caseSensitive: false), '');
    if (short.length > 22) short = short.substring(0, 22);
    if (short.isEmpty) short = locale;
    return '${tags.join(' · ')} · $short';
  }

  Future<List<PosTtsVoiceOption>> listVoices() async {
    if (_cachedVoices != null) return _cachedVoices!;
    await _ensureTts();
    try {
      final raw = await _tts?.getVoices;
      if (raw is! List) return const [];
      final out = <PosTtsVoiceOption>[];
      for (final e in raw.whereType<Map>()) {
        final name = (e['name'] ?? '').toString();
        final locale = (e['locale'] ?? '').toString();
        final s = scoreVoice(name, locale);
        if (s < 0) continue;
        out.add(PosTtsVoiceOption(
          name: name,
          locale: locale,
          label: labelVoice(name, locale),
          score: s,
        ));
      }
      out.sort((a, b) => b.score.compareTo(a.score));
      _cachedVoices = out;
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<void> setVoice(PosTtsVoiceOption voice) async {
    if (_isUnreliableVoice(voice.name)) {
      // User chọn giọng mạng → vẫn cho thử, nhưng đánh dấu không language-only.
      _languageOnly = false;
    } else {
      _languageOnly = false;
    }
    _voiceName = voice.name;
    _voiceLocale = voice.locale;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString(_voiceNameKey, voice.name);
      await p.setString(_voiceLocaleKey, voice.locale);
    } catch (_) {}
    await _ensureTts();
    try {
      final ok = await _tts?.setVoice({'name': voice.name, 'locale': voice.locale});
      if (ok == 0 || ok == false) {
        await _fallbackLanguageOnly(_tts!);
      } else {
        _voiceApplied = true;
        _languageOnly = false;
      }
    } catch (_) {
      if (_tts != null) await _fallbackLanguageOnly(_tts!);
    }
  }

  Future<void> setRate(double rate) async {
    _rate = rate.clamp(0.25, 0.75);
    try {
      final p = await SharedPreferences.getInstance();
      await p.setDouble(_rateKey, _rate);
    } catch (_) {}
    try {
      await _tts?.setSpeechRate(_rate);
    } catch (_) {}
  }

  static const _kdsDevice = MethodChannel('com.sboxhrm/kds_device');

  /// Âm lượng loa ngoài: {music, musicMax, viAvailable}. null ngoài Android / lỗi kênh.
  Future<Map<String, dynamic>?> audioState() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final r = await _kdsDevice.invokeMethod<Map<dynamic, dynamic>>('audioState');
      if (r == null) return null;
      final out = Map<String, dynamic>.from(r);
      try {
        out['viAvailable'] = (await _ensurePlan()).canSpeak;
      } catch (_) {}
      return out;
    } catch (_) {
      return null;
    }
  }

  /// Nâng loa ngoài lên tối thiểu [percent]% (không hạ nếu đang to hơn). Trả mức mới.
  Future<int?> ensureVolume({int percent = 60}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      return await _kdsDevice.invokeMethod<int>('ensureVolume', {'percent': percent});
    } catch (_) {
      return null;
    }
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
      _kdsDevice.invokeMethod<String>('voiceOpen', {'asset': v.asset, 'id': v.id});

  Future<int?> _openProgress() async {
    try {
      return await _kdsDevice.invokeMethod<int>('voiceProgress');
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
      await _ensureTts().timeout(const Duration(seconds: 10));
      sys = await _tts?.isLanguageAvailable('vi-VN').timeout(const Duration(seconds: 5)) == true;
    } catch (e) {
      debugPrint('POS TTS hỏi tiếng Việt: $e');
    }
    if (!sys) {
      try {
        _probe = PosTtsProbe.fromMap(
            await _kdsDevice.invokeMethod<Map<dynamic, dynamic>>('ttsEngines').timeout(const Duration(seconds: 25)));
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
    return _plan = next;
  }

  /// Đọc bằng giọng đóng sẵn trong app. false = không có gói / bị dừng.
  Future<bool> _speakPack(String text) async {
    final pack = await _loadPack();
    if (pack == null) return false;
    try {
      final pcm = pack.render(text);
      if (pcm.isEmpty) return false;
      return await _kdsDevice.invokeMethod<bool>('playPcm', {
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
        'Xin chào. Đây là giọng đọc. Bàn 5, hai món. Phở bò số lượng 1. Cơm gà số lượng 2.',
      );

  Future<void> showSettingsSheet(BuildContext context) async {
    Future<List<PosTtsVoiceOption>> machineVoices(PosVoicePlan p) async =>
        p.route == PosVoiceRoute.system ? await listVoices() : const [];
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
      backgroundColor: const Color(0xFF101827),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) {
        return StatefulBuilder(builder: (ctx, setLocal) {
          redraw = setLocal;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr('Giọng đọc'),
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      fontSize: 18,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tr(plan.route == PosVoiceRoute.system
                        ? 'A7: nên chọn giọng «Máy» (local). Giọng Mạng dễ mất tiếng.'
                        : _planNote()),
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                  // Nguồn giọng: giấy phép yêu cầu ghi tên.
                  if (plan.route == PosVoiceRoute.pack)
                    Text(posPackVoice(_packId).credit, style: TextStyle(color: Colors.white38, fontSize: 11)),
                  if (hasPack) ...[
                    const SizedBox(height: 8),
                    PosPackVoicePicker(
                      selected: _packId,
                      tr: tr,
                      progress: _openProgress,
                      dark: true,
                      onPick: (id) async {
                        final ok = await setPackVoice(id);
                        plan = await _ensurePlan();
                        if (ctx.mounted) setLocal(() {});
                        if (ok) unawaited(preview());
                        return ok;
                      },
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(tr('Tốc độ: ${(_rate * 100).round()}%'),
                    style: const TextStyle(
                        color: Colors.white70, fontWeight: FontWeight.w700),
                  ),
                  Slider(
                    value: _rate,
                    min: 0.25,
                    max: 0.75,
                    divisions: 10,
                    activeColor: const Color(0xFFFF8A3D),
                    onChanged: (v) {
                      setLocal(() => _rate = v);
                    },
                    onChangeEnd: (v) => unawaited(setRate(v)),
                  ),
                  if (plan.route == PosVoiceRoute.system)
                    TextButton(
                      onPressed: () async {
                        if (_tts != null) await _fallbackLanguageOnly(_tts!);
                        _voiceApplied = true;
                        if (ctx.mounted) setLocal(() {});
                        unawaited(preview());
                      },
                      child: Text(tr('Dùng giọng mặc định (ổn định)'),
                        style: TextStyle(color: Color(0xFFFF8A3D)),
                      ),
                    ),
                  if (voices.isEmpty && plan.route == PosVoiceRoute.system)
                    Text(tr('Máy chưa có giọng tiếng Việt. Cài Google Text-to-Speech + gói tiếng Việt offline.'),
                      style: TextStyle(color: Colors.white54),
                    ),
                  if (voices.isNotEmpty)
                    SizedBox(
                      height: 240,
                      child: ListView.builder(
                        itemCount: voices.length,
                        itemBuilder: (_, i) {
                          final v = voices[i];
                          final on = !_languageOnly && v.name == _voiceName;
                          return ListTile(
                            dense: true,
                            selected: on,
                            selectedTileColor: const Color(0x33FF8A3D),
                            title: Text(
                              v.label,
                              style: const TextStyle(color: Colors.white),
                            ),
                            subtitle: Text(
                              v.locale,
                              style: const TextStyle(
                                  color: Colors.white38, fontSize: 11),
                            ),
                            trailing: on
                                ? const Icon(Icons.check,
                                    color: Color(0xFFFF8A3D))
                                : null,
                            onTap: () async {
                              if (_packId != null) plan = await setPackVoice(null).then((_) => _ensurePlan());
                              await setVoice(v);
                              if (ctx.mounted) setLocal(() {});
                            },
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 8),
                  TextButton.icon(
                    onPressed: () => unawaited(preview()),
                    icon: const Icon(Icons.record_voice_over,
                        color: Color(0xFFFF8A3D)),
                    label: Text(tr('Nghe thử'),
                      style: TextStyle(color: Color(0xFFFF8A3D)),
                    ),
                  ),
                ],
              ),
            ),
          );
        });
      },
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
    // Cửa hàng nhiều chi nhánh: sự kiện của chi nhánh khác không đọc loa / hiện thông báo trên máy này.
    final evBranch =
        (event['branchId'] ?? event['BranchId'] ?? '').toString().trim();
    final myBranch = (ApiService.currentBranchId ?? '').trim();
    if (evBranch.isNotEmpty &&
        myBranch.isNotEmpty &&
        // «Tất cả chi nhánh»: nhận của mọi chi nhánh (trước đây bị coi là chi nhánh khác nên bỏ hết).
        myBranch != 'all' &&
        evBranch.toLowerCase() != myBranch.toLowerCase()) {
      return;
    }
    final table =
        (event['tableName'] ?? event['TableName'] ?? '').toString().trim();
    final extra =
        (event['message'] ?? event['Message'] ?? '').toString().trim();
    final orderId =
        (event['orderId'] ?? event['OrderId'] ?? '').toString();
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
    _speakGen++;
    _speakQueue.clear();
    _speaking = false;
    try {
      if (_utteranceDone != null && !_utteranceDone!.isCompleted) {
        _utteranceDone!.complete();
      }
    } catch (_) {}
    _utteranceDone = null;
    try {
      await _tts?.stop();
    } catch (_) {}
    _stopOwnVoice();
  }

  /// Dừng câu đang đọc bằng bộ đọc khác / giọng trong app.
  void _stopOwnVoice() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android || _plan == null) return;
    unawaited(_kdsDevice.invokeMethod('ttsStop').catchError((_) => null));
  }

  /// [append]: thông báo tự động (đơn mới / hủy món) xếp nối sau câu đang đọc —
  /// không xoá phần còn lại của đơn trước (đã đánh dấu "đã đọc" nên không đọc lại).
  /// Mặc định ngắt hàng đợi (người dùng bấm đọc lại / bật loa).
  Future<void> speakSequence(List<String> parts, {bool append = false}) async {
    final cleaned =
        parts.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (cleaned.isEmpty) return;
    if (append) {
      _speakQueue.addAll(cleaned);
      const maxQueued = 40;
      if (_speakQueue.length > maxQueued) {
        _speakQueue.removeRange(0, _speakQueue.length - maxQueued);
      }
    } else {
      _speakGen++;
      _speakQueue
        ..clear()
        ..addAll(cleaned);
      _stopOwnVoice();
    }
    if (!_drainingSpeak) unawaited(_drainSpeakQueue());
  }

  Future<void> _drainSpeakQueue() async {
    _drainingSpeak = true;
    try {
      while (_speakQueue.isNotEmpty) {
        final gen = _speakGen;
        final t = _speakQueue.removeAt(0);
        await _speakOne(t, gen);
        if (gen != _speakGen) break;
      }
    } finally {
      _drainingSpeak = false;
      if (_speakQueue.isNotEmpty) unawaited(_drainSpeakQueue());
    }
  }

  Future<void> _speakOne(String text, int gen) async {
    var t = text.trim();
    if (t.isEmpty || gen != _speakGen) return;
    final plan = await _ensurePlan();
    if (gen != _speakGen) return;
    switch (plan.route) {
      case PosVoiceRoute.engine:
        var ok = false;
        try {
          ok = await _kdsDevice.invokeMethod<bool>('ttsSpeak', {
                'engine': plan.engine,
                'text': t,
                // Thang flutter_tts (0,5 = bình thường) → TextToSpeech của Android (1,0 = bình thường).
                'rate': _rate * 2,
              }).timeout(Duration(milliseconds: (4000 + t.length * 160).clamp(6000, 30000))) ==
              true;
        } catch (e) {
          debugPrint('POS TTS bộ đọc khác: $e');
        }
        if (!ok && gen == _speakGen) await _speakPack(t);
        return;
      case PosVoiceRoute.pack:
        await _speakPack(t);
        return;
      case PosVoiceRoute.chime:
        // Không đọc được: kêu chuông một lần cho cả lượt, đừng đọc tiếng Việt bằng giọng Anh.
        _speakQueue.clear();
        await PosKdsAlert.playBell();
        return;
      case PosVoiceRoute.system:
        break;
    }
    try {
      await _ensureTts();
      if (gen != _speakGen) return;
      final tts = _tts;
      if (tts == null) return;

      try {
        await tts.setLanguage('vi-VN');
        await tts.setSpeechRate(_rate);
        await tts.setVolume(1.0);
      } catch (_) {}

      final done = Completer<void>();
      _utteranceDone = done;
      void finish() {
        if (!done.isCompleted) done.complete();
      }

      tts.setCompletionHandler(finish);
      tts.setCancelHandler(finish);
      var failed = false;
      tts.setErrorHandler((_) {
        failed = true;
        finish();
      });

      _speaking = true;
      final result = await tts.speak(t);
      if (gen != _speakGen) return;

      if (result == 0 || result == false) {
        debugPrint('POS TTS speak failed ($result) → retry language-only');
        await _fallbackLanguageOnly(tts);
        if (gen != _speakGen) return;
        await tts.setLanguage('vi-VN');
        await tts.speak(t);
      }

      final waitMs = (700 + t.length * 90).clamp(900, 14000);
      await done.future.timeout(
        Duration(milliseconds: waitMs),
        onTimeout: () {},
      );
      // Bộ đọc nhận câu rồi báo lỗi (chưa tải giọng Việt, mất mạng): đọc lại bằng giọng trong app.
      if (failed && gen == _speakGen && defaultTargetPlatform == TargetPlatform.android && !kIsWeb) {
        await _speakPack(t);
      }
    } catch (e) {
      debugPrint('POS TTS speak: $e');
      try {
        final tts = _tts;
        if (tts == null || gen != _speakGen) return;
        await _fallbackLanguageOnly(tts);
        await tts.setLanguage('vi-VN');
        await tts.speak(t);
        await Future<void>.delayed(
          Duration(milliseconds: (700 + t.length * 90).clamp(900, 8000)),
        );
      } catch (e2) {
        debugPrint('POS TTS retry: $e2');
      }
    } finally {
      if (gen == _speakGen) _speaking = false;
    }
  }

  Future<void> warmUp() async {
    try {
      await _ensureTts();
      try {
        await _tts?.setLanguage('vi-VN');
      } catch (_) {}
      await _ensurePlan(refresh: true);
    } catch (_) {}
  }
}
