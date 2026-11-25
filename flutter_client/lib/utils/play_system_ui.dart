import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../theme/sbox_tokens.dart';

/// App SBOX POS, SBOX Nhân Viên: các thanh cùng màu nền trang sáng nên icon hệ thống phải tối.
/// SBOX HRM (không đặt SBOX_APP) cũng vậy: thanh hệ thống trắng như AppBar — xem [SboxColors.lightSystemBars].
/// SBOX BOSS liền một nền nhạt từ trên xuống dưới: icon hệ thống tối.
const _posApp = bool.fromEnvironment('SBOX_POS_STANDALONE') ||
    String.fromEnvironment('SBOX_APP') == 'staff' ||
    String.fromEnvironment('SBOX_APP') == '' ||
    String.fromEnvironment('SBOX_APP') == 'boss';

/// Giao diện tối (HRM bật chế độ tối): dải nền tối → icon hệ thống sáng.
const kPlayOverlayDarkTheme = SystemUiOverlayStyle(
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarIconBrightness: Brightness.light,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarContrastEnforced: false,
);

/// SBOX KDS: thanh hệ thống theo giao diện sáng / tối riêng của màn bếp ([SboxColors.kdsDarkChrome]).
const _kdsApp = String.fromEnvironment('SBOX_APP') == 'kds';

const _kOverlayLightChrome = SystemUiOverlayStyle(
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemNavigationBarIconBrightness: Brightness.dark,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarContrastEnforced: false,
);

/// Kiểu thanh hệ thống cho khung app theo giao diện sáng / tối.
SystemUiOverlayStyle playOverlayFor({required bool darkTheme}) {
  if (_kdsApp) return SboxColors.kdsDarkChrome.value ? kPlayOverlayDarkTheme : _kOverlayLightChrome;
  return darkTheme && !_alwaysLightChrome ? kPlayOverlayDarkTheme : kPlayOverlayOnDarkBg;
}

/// POS / Nhân Viên: luôn khung sáng (không theo chế độ tối).
const _alwaysLightChrome =
    bool.fromEnvironment('SBOX_POS_STANDALONE') || String.fromEnvironment('SBOX_APP') == 'staff';

/// Overlay styles without status/nav bar colors.
/// Those colors map to deprecated Window.setStatusBarColor /
/// setNavigationBarColor on Android 15 (Play Console quality scan).
const kPlayOverlayOnLightBg = SystemUiOverlayStyle(
  statusBarIconBrightness: _posApp ? Brightness.dark : Brightness.light,
  statusBarBrightness: _posApp ? Brightness.light : Brightness.dark,
  systemNavigationBarIconBrightness: _posApp ? Brightness.dark : Brightness.light,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarContrastEnforced: false,
);

const kPlayOverlayOnDarkBg = SystemUiOverlayStyle(
  statusBarIconBrightness: _posApp ? Brightness.dark : Brightness.light,
  statusBarBrightness: _posApp ? Brightness.light : Brightness.dark,
  systemNavigationBarIconBrightness: _posApp ? Brightness.dark : Brightness.light,
  systemStatusBarContrastEnforced: false,
  systemNavigationBarContrastEnforced: false,
);

/// Ẩn status/nav (POS phóng toàn màn). Dùng [manual] overlays rỗng —
/// [SystemUiMode.immersiveSticky] cũng ẩn nhưng khi thoát [edgeToEdge]
/// không gỡ IMMERSIVE_STICKY (phải vuốt mới hiện thanh).
Future<void> hideSystemBarsForImmersive() {
  return SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: const [],
  );
}

/// Hiện lại status/nav rồi trở về edge-to-edge.
/// Chỉ [edgeToEdge] không xóa FULLSCREEN / IMMERSIVE_STICKY.
Future<void> restoreSystemBarsEdgeToEdge() async {
  await SystemChrome.setEnabledSystemUIMode(
    SystemUiMode.manual,
    overlays: SystemUiOverlay.values,
  );
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(_kdsApp ? playOverlayFor(darkTheme: false) : kPlayOverlayOnDarkBg);
  await hideNavigationBarIfHrm();
}

/// SBOX POS: ẩn luôn **thanh trạng thái** chứ không chỉ thanh điều hướng, ngay từ lúc mở app.
/// Máy POS màn nhỏ (V2s 720×1440, C20 cao < 720dp) — 48px thanh trạng thái là đúng một dòng phiếu.
/// Vuốt từ cạnh có thanh vào trong vẫn gọi được tạm (bhv = SHOW_TRANSIENT_BARS_BY_SWIPE).
///
/// KHÁC chế độ «Toàn màn hình» (`AppFullscreen`): chế độ đó ngoài thanh hệ thống còn ẩn cả khung
/// app (AppBar + thanh điều hướng dưới của app) — đo trên V2s 25/11/2026: lấy nó làm mặc định thì
/// màn Trang chủ POS mất sạch thanh dưới, chỉ còn cụm nút nổi. Đây chỉ bỏ thanh của hệ điều hành.
const kPosHidesStatusBar = bool.fromEnvironment('SBOX_POS_STANDALONE');

Future<void> hideSystemBarsForPos() async {
  if (!kPosHidesStatusBar || kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  await hideSystemBarsForImmersive();
}

const _systemBars = MethodChannel('com.sboxhrm/system_bars');

/// SBOX HRM, SBOX POS trên Android: ẩn thanh điều hướng (vuốt từ mép dưới lên để hiện tạm).
/// SystemChrome.edgeToEdge làm thanh hiện lại → gọi sau mỗi lần đặt chế độ hệ thống.
Future<void> hideNavigationBarIfHrm() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await _systemBars.invokeMethod<bool>('hideNavigationBar');
  } catch (_) {
    // Bản Android cũ chưa có kênh: giữ thanh như cũ.
  }
}
