// getToken / onTokenRefresh / deleteToken: bản mới khuyên register() (mã FID), nhưng kiểu đó phải bật riêng và máy chủ gửi bằng trường khác.
// Giữ mã FCM như các app SBOX còn lại.
// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api.dart';
import 'firebase_ios.dart';

/// [off]: chưa đăng ký xong; [noService]: máy không có dịch vụ Google; [denied]: điện thoại chặn thông báo;
/// [serverOff]: máy chủ chưa có khoá gửi; [failed]: lỗi mạng, thử lại được.
enum PushState { off, noService, denied, serverOff, failed, on }

/// Nhận thông báo khi app đóng (Firebase). App đang mở thì màn chính tự hỏi máy chủ, không phụ thuộc phần này.
class Push extends ChangeNotifier {
  static const _native = MethodChannel('sbox/notify');
  static const _store = FlutterSecureStorage();
  static const _kMute = 'push_mute', _kHave = 'push_have';
  static bool get _phone => Platform.isAndroid || Platform.isIOS;

  PushState state = PushState.off;
  Set<String> muted = {};

  /// Thông báo người dùng vừa chạm vào, chờ màn chính mở đúng chỗ.
  final opened = ValueNotifier<Map<String, dynamic>?>(null);

  /// Tin đến lúc app đang mở (điện thoại không tự hiện).
  void Function(RemoteMessage m)? onMessage;

  Future<bool>? _init;
  Future<void> _queue = Future.value();
  bool _wasIn = false;

  /// Làm lần lượt: đăng xuất rồi đăng nhập liền tay thì gỡ mã cũ xong mới xin mã mới.
  Future<void> _run(Future<void> Function() job) => _queue = _queue.then((_) => job()).catchError((Object e) {
        debugPrint('push: $e');
      });

  Future<bool> _firebase() => _init ??= () async {
        try {
          // Android đọc res/values/firebase.xml (cần cho cả lúc app đóng); iPhone khai ngay trong mã.
          await Firebase.initializeApp(options: Platform.isIOS ? firebaseIos : null);
          final f = FirebaseMessaging.instance;
          FirebaseMessaging.onMessage.listen((m) => onMessage?.call(m));
          FirebaseMessaging.onMessageOpenedApp.listen(_tap);
          f.onTokenRefresh.listen((_) {
            if (session.signedIn) _run(_register);
          });
          final first = await f.getInitialMessage();
          if (first != null) _tap(first);
          return true;
        } catch (e) {
          debugPrint('push: $e');
          _init = null;
          return false;
        }
      }();

  void _tap(RemoteMessage m) {
    if (session.signedIn) opened.value = m.data;
  }

  /// Gọi một lần lúc mở app, sau khi [session] đã đọc xong phiên.
  void start() {
    if (!_phone) return;
    session.addListener(_session);
    _session();
  }

  void _session() {
    if (!session.ready) return;
    final now = session.signedIn;
    if (now == _wasIn) {
      // Mở app khi chưa đăng nhập: lần đăng xuất trước có thể mất mạng, mã nhận còn sót thì gỡ nốt.
      if (!now && _init == null) _run(_drop);
      return;
    }
    _wasIn = now;
    if (now) {
      _run(_register);
    } else {
      opened.value = null;
      _set(PushState.off);
      _run(_drop);
    }
  }

  void _set(PushState s) {
    if (s == state) return;
    state = s;
    notifyListeners();
  }

  /// Xem quyền (lần đầu thì xin), lấy mã nhận và báo máy chủ. Gọi lại nhiều lần được.
  Future<void> refresh() => _phone ? _run(_register) : Future.value();

  Future<void> _register() async {
    if (!session.signedIn) return;
    muted = (await _store.read(key: _kMute) ?? '').split(',').where((s) => s.isNotEmpty).toSet();
    if (!await _firebase()) return _set(PushState.noService);
    final f = FirebaseMessaging.instance;
    // Chỉ hỏi một lần; đã từ chối thì màn «Thông báo» chỉ đường vào Cài đặt, không hỏi lại mỗi lần mở app.
    var ok = (await f.getNotificationSettings()).authorizationStatus;
    if (ok == AuthorizationStatus.notDetermined) ok = (await f.requestPermission()).authorizationStatus;
    if (ok != AuthorizationStatus.authorized && ok != AuthorizationStatus.provisional) return _set(PushState.denied);
    String? tok;
    try {
      if (Platform.isIOS) {
        for (var i = 0; i < 20 && await f.getAPNSToken() == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
      tok = await f.getToken().timeout(const Duration(seconds: 20));
    } catch (e) {
      debugPrint('push: $e');
      return _set('$e'.contains('MISSING_INSTANCEID_SERVICE') ? PushState.noService : PushState.failed);
    }
    if (tok == null || !session.signedIn) return _set(PushState.failed);
    try {
      final r = await session.post('push', {'token': tok, 'plat': Platform.isIOS ? 'ios' : 'android', 'off': muted.join(',')});
      await _store.write(key: _kHave, value: '1');
      _set(r['push'] == true ? PushState.on : PushState.serverOff);
    } on ApiError catch (e) {
      debugPrint('push: $e');
      _set(e.code == 404 ? PushState.serverOff : PushState.failed);
    }
  }

  /// Huỷ mã nhận trên máy này để người cũ không còn nhận tin, kể cả khi lúc đăng xuất máy chủ không nghe được.
  Future<void> _drop() async {
    if (await _store.read(key: _kHave) == null || !await _firebase()) return;
    await FirebaseMessaging.instance.deleteToken();
    await _store.delete(key: _kHave);
  }

  Future<void> mute(String kind, bool off) async {
    off ? muted.add(kind) : muted.remove(kind);
    notifyListeners();
    await _store.write(key: _kMute, value: muted.join(','));
    await refresh();
  }

  Future<void> openSettings() async {
    try {
      Platform.isIOS ? await launchUrl(Uri.parse('app-settings:')) : await _native.invokeMethod<void>('settings');
    } catch (e) {
      debugPrint('push: $e');
    }
  }
}

final push = Push();
