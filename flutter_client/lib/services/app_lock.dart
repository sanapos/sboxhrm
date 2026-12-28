import 'package:flutter/widgets.dart';

import 'biometric_login_service.dart';

/// Khóa app bằng khuôn mặt / vân tay khi còn phiên đăng nhập: mở lại app, hoặc quay lại sau [grace] ở nền.
///
/// Chỉ giữ trạng thái; màn che là `BiometricLockGate`, do `lib/main.dart` gắn qua `AppShells.lockGate`
/// (bản SBOX Bán Hàng trên iOS không gắn nên không có phần này).
class AppLock extends ChangeNotifier with WidgetsBindingObserver {
  AppLock._();
  static final AppLock instance = AppLock._();

  /// Đủ dài để ra app ngân hàng xem tiền về, nghe điện thoại, chọn ảnh rồi quay lại mà không bị hỏi.
  static const Duration grace = Duration(minutes: 5);

  bool _locked = false;
  bool get locked => _locked;

  /// Tăng mỗi lần khóa: màn che chỉ tự hỏi một lần cho mỗi lần khóa (hủy xong không bị hỏi lặp lại).
  int get lockCount => _lockCount;
  int _lockCount = 0;

  /// Màn che đang hiện (đã khóa và còn phiên).
  bool showing = false;

  DateTime? _hiddenAt;
  Future<bool>? _shouldLock;

  @visibleForTesting
  DateTime Function() now = DateTime.now;

  /// Gọi trước `runApp`: phải đăng ký trước WidgetsApp thì mới chặn được nút Quay lại khi đang khóa,
  /// và khóa sẵn để màn chính không lóe lên trước màn che.
  Future<void> prepare() async {
    WidgetsBinding.instance.addObserver(this);
    if (await BiometricLoginService.instance.shouldLock()) _lock();
  }

  void _lock() {
    _locked = true;
    _lockCount++;
    notifyListeners();
  }

  void unlock() {
    if (!_locked) return;
    _locked = false;
    notifyListeners();
  }

  @override
  Future<bool> didPopRoute() async => showing;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (_hiddenAt != null) return;
        _hiddenAt = now();
        _shouldLock = BiometricLoginService.instance.shouldLock();
      case AppLifecycleState.resumed:
        final since = _hiddenAt;
        final should = _shouldLock;
        _hiddenAt = null;
        _shouldLock = null;
        if (since == null || should == null) return;
        final away = now().difference(since);
        // Âm = giờ máy bị chỉnh lùi trong lúc app ở nền: coi như đã lâu.
        if (away < grace && !away.isNegative) return;
        should.then((yes) {
          if (yes) _lock();
        });
      case AppLifecycleState.inactive:
        break;
    }
  }
}
