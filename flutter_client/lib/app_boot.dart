import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'utils/play_system_ui.dart';
import 'utils/web_route_parser.dart';
import 'utils/vietnamese_font.dart';
import 'utils/low_ram_tuning.dart';
import 'utils/safe_file_picker.dart';
import 'utils/app_error_utils.dart';
import 'utils/module_deep_link_stub.dart'
    if (dart.library.html) 'utils/module_deep_link_web.dart' as module_deep_link;
import 'config/sbox_app_variant.dart';
import 'widgets/app_fatal_error_screen.dart';
import 'widgets/deferred_screen.dart';
import 'app/app.dart';
import 'app/app_shells.dart';
import 'providers/auth_provider.dart';
import 'providers/permission_provider.dart';
import 'providers/theme_provider.dart';
import 'services/api_service.dart';
import 'services/app_icon_badge.dart';
import 'services/fcm_service_stub.dart'
    if (dart.library.io) 'services/fcm_service.dart';
import 'utils/windows_data_migration_stub.dart'
    if (dart.library.io) 'utils/windows_data_migration_io.dart';


/// Điểm vào của engine Flutter thứ 2 trên màn phụ Android (`customerDisplayMain` trong main.dart / main_pos.dart):
/// chỉ nạp những gì màn khách cần — không FCM, không phiên đăng nhập, không chỉnh thanh hệ thống của màn chính.
Future<void> runCustomerDisplay() async {
  WidgetsFlutterBinding.ensureInitialized();
  applyLowRamImageCache();
  WidgetsApp.debugAllowBannerOverride = false;
  ErrorWidget.builder = (FlutterErrorDetails details) {
    AppErrorUtils.logFlutterError(details);
    return kDebugMode ? ErrorWidget(details.exception) : const ColoredBox(color: Color(0xFFFFFFFF));
  };
  await SboxAppVariant.bootstrap();
  await ApiService.loadSavedBaseUrl();
  await preloadVietnameseFonts();
  runApp(const CustomerDisplayApp());
}

/// Phần khởi động dùng chung cho mọi bản app (SBOX HRM, BOSS, Nhân Viên, SBOX Bán Hàng).
///
/// Mỗi điểm vào gắn phần riêng của mình TRƯỚC khi gọi hàm này: `lib/main.dart` gắn khung HRM, mục Thiết lập
/// HRM, cảm biến sinh trắc và báo vị trí; `lib/main_pos.dart` không gắn gì để các phần đó không vào gói.
///
/// [webPrefetch]: thư viện khung chính — bản web tải ngầm ngay sau khi màn đăng nhập hiện ra, để người dùng gõ xong
/// mật khẩu là vào được luôn. Bản cài trên máy không cần (mã nằm sẵn trong gói).
///
/// [parts]: các thư viện nạp trễ mà điểm vào đã gắn, để bản cài trên máy đánh dấu sẵn sàng trước khung hình đầu.
Future<void> runSbox({DeferredLib? webPrefetch, List<DeferredLib> parts = const []}) async {
  applyLowRamImageCache();
  installSafeFilePicker();

  if (!kIsWeb) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(kPlayOverlayOnLightBg);
    // edgeToEdge vừa hiện lại thanh điều hướng — SBOX HRM ẩn đi (vuốt lên để hiện tạm).
    await hideNavigationBarIfHrm();
    // SBOX POS bỏ luôn thanh trạng thái cho được trọn màn.
    await hideSystemBarsForPos();
  }

  // Tắt Widget Inspector overlay trong debug mode
  WidgetsApp.debugAllowBannerOverride = false;

  // Ẩn sọc vàng đen overflow trong debug mode
  debugDisableClipLayers = false;
  debugDisablePhysicalShapeLayers = false;
  debugRepaintRainbowEnabled = false;

  // Suppress overflow error indicators visually
  final originalOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    final exception = details.exception;
    if (exception is FlutterError &&
        exception.toString().contains('overflowed by')) {
      debugPrint('⚠️ Overflow: ${details.summary}');
      return;
    }
    AppErrorUtils.logFlutterError(details);
    originalOnError?.call(details);
  };

  // Widget build lỗi → màn báo rõ (mạng / timeout / chi tiết kỹ thuật).
  ErrorWidget.builder = (FlutterErrorDetails details) {
    AppErrorUtils.logFlutterError(details);
    if (kDebugMode) {
      return ErrorWidget(details.exception);
    }
    return AppFatalErrorScreen(details: details);
  };

  // Bản Windows «SBOX»: chép dữ liệu từ thư mục cũ «SBOX HRM» trước khi đọc thiết lập.
  await migrateWindowsDataDir();

  // Biết biến thể HRM/POS trước khi chọn máy chủ API.
  await SboxAppVariant.bootstrap();
  await ApiService.loadSavedBaseUrl();
  await AppIconBadge.set(0);
  await preloadVietnameseFonts();

  // Bản cài trên máy: các thư viện «nạp trễ» nằm sẵn trong gói, đánh dấu xong trước khung hình đầu.
  if (!kIsWeb) await Future.wait([posShellLib, ...parts].map((lib) => lib.ensure()));

  InitialWebRoute.capture();
  // Trước runApp: chặn route `/m/<Mã>` trước WidgetsApp (xem module_deep_link_web.dart).
  module_deep_link.installModuleDeepLinkRouteGuard();
  // Sau loadSavedBaseUrl: tài khoản đã bật khuôn mặt / vân tay gắn với máy chủ đang dùng.
  await AppShells.prepareLock?.call();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => PermissionProvider()),
      ],
      child: const ZKTecoApp(),
    ),
  );

  // FCM sau frame đầu — giảm tranh CPU với paint đầu tiên trên iOS cold start.
  // Face model: khởi tạo lazy khi vào chấm công khuôn mặt (mobile_attendance / camera).
  WidgetsBinding.instance.addPostFrameCallback((_) {
    // ignore: discarded_futures
    FcmService.instance.initialize();
    if (kIsWeb && webPrefetch != null && !InitialWebRoute.showCustomerDisplay) {
      // Mất mạng thì bỏ qua: màn hình tự tải lại lúc mở và có nút «Thử lại».
      unawaited(webPrefetch.ensure().catchError((_) {}));
    }
  });
}
