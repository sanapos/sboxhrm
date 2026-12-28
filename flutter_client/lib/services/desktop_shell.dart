import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Cửa sổ app Windows: bàn phím cảm ứng, chạy ngầm dưới khay cạnh đồng hồ để nhận lệnh in, tự mở cùng Windows
/// (windows/runner/desktop_shell.cpp). Nền tảng khác: không làm gì.
class DesktopShell {
  DesktopShell._();

  static const _ch = MethodChannel('com.sboxhrm/desktop');
  static const _kAutoStartAsked = 'desktop_autostart_defaulted';

  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static Timer? _backgroundLater;

  /// Việc cần làm trước khi thoát từ khay (báo máy chủ ngừng nhận lệnh in).
  static Future<void> Function()? beforeExit;

  /// [on]: đóng cửa sổ thì thu xuống khay, app vẫn nhận lệnh in. Gộp nhịp tắt / bật khi Agent khởi động lại.
  static void setBackground(bool on) {
    if (!supported) return;
    _listen();
    _backgroundLater?.cancel();
    _backgroundLater = Timer(const Duration(milliseconds: 400), () => unawaited(_call<void>('setBackground', on)));
  }

  static Future<bool> autoStartEnabled() async => await _call<bool>('getAutoStart') ?? false;

  static Future<bool> setAutoStart(bool on) async => await _call<bool>('setAutoStart', on) ?? false;

  /// Lần đầu máy này nhận lệnh in: bật tự mở cùng Windows (bật máy lên là in được). Người dùng tắt rồi thì thôi.
  static Future<void> defaultAutoStartOn() async {
    if (!supported) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_kAutoStartAsked) == true) return;
    if (await setAutoStart(true)) await prefs.setBool(_kAutoStartAsked, true);
  }

  /// Đang ẩn dưới khay mà cần người dùng (đăng nhập lại) → hiện cửa sổ.
  static Future<void> show() async {
    if (supported) await _call<void>('show');
  }

  static ValueChanged<double>? _onKeyboardInset;

  /// Báo phần chiều cao app (px logic) bị bàn phím cảm ứng Windows che; 0 khi bàn phím thu lại.
  static void listenKeyboardInset(ValueChanged<double> onChanged) {
    if (!supported) return;
    _onKeyboardInset = onChanged;
    _listen();
  }

  /// [numeric]: bàn phím số cho ô tiền / số lượng / điện thoại.
  static Future<void> showKeyboard({bool numeric = false}) async {
    if (supported) await _call<void>('showKeyboard', numeric);
  }

  static Future<void> hideKeyboard() async {
    if (supported) await _call<void>('hideKeyboard');
  }

  static bool _listening = false;
  static void _listen() {
    if (_listening) return;
    _listening = true;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'keyboardInset') {
        _onKeyboardInset?.call((call.arguments as num).toDouble());
        return;
      }
      if (call.method != 'exit') return;
      try {
        await beforeExit?.call().timeout(const Duration(seconds: 3));
      } catch (e) {
        debugPrint('DesktopShell.exit: $e');
      }
      await _call<void>('quit');
    });
  }

  static Future<T?> _call<T>(String method, [Object? arg]) async {
    if (!supported) return null;
    try {
      return await _ch.invokeMethod<T>(method, arg);
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('DesktopShell.$method: $e');
      return null;
    }
  }
}
