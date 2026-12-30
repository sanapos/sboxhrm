import 'utils/pos_lite_mode.dart';
import 'utils/pos_perf.dart';
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';

import 'l10n/app_locale.dart';
import 'l10n/app_localizations.dart';
import 'l10n/app_tr.dart';
import 'providers/auth_provider.dart';
import 'widgets/sign_out_route_reset.dart';
import 'providers/permission_provider.dart';
import 'screens/login_screen.dart';
import 'screens/admin_login_screen.dart';
import 'screens/pos/pos_customer_display_screen.dart';
import 'screens/pos/pos_mobile_hub_screen.dart';
import 'screens/pos/pos_kds_screen.dart';
import 'utils/sbox_app_variant.dart';
import 'utils/store_role_helper.dart';
import 'models/hrm.dart';
import 'screens/main_layout.dart';
import 'services/api_service.dart';
import 'services/mobile_bottom_nav_prefs.dart';
import 'screens/pos/pos_store_printers_screen.dart';
import 'screens/pos/setup_wizard/pos_setup_wizard_screen.dart';
import 'services/pos_print_agent_service.dart';
import 'services/session_reset.dart';
import 'services/signalr_service.dart';
import 'utils/notification_display_utils.dart';
import 'utils/notification_navigation.dart';
import 'utils/navigation_notifier.dart';
import 'utils/pos_print_agent_settings.dart';
import 'utils/pos_print_orchestrator.dart';
import 'utils/pos_qr_order_voice.dart';
import 'utils/pos_payment_gateway_listener.dart';
import 'utils/play_system_ui.dart';
import 'utils/media_query_safe_padding.dart';
import 'utils/system_ui_inset_mode.dart';
import 'utils/low_ram_tuning.dart';
import 'utils/ssl_trust.dart';
import 'utils/vietnamese_font.dart';
import 'widgets/app_boot_screen.dart';
import 'widgets/notification_overlay.dart';
import 'widgets/pos/pos_form_keyboard.dart';
import 'widgets/pos_app_update_dialog.dart';
import 'widgets/pos/pos_theme.dart';
import 'utils/pos_notify_focus.dart';
import 'utils/safe_file_picker.dart';

import 'theme/sbox_theme.dart';
import 'theme/sbox_tokens.dart';
import 'utils/pos_printer_auto_detect.dart';
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  applyLowRamImageCache();
  installSafeFilePicker();
  await PosLiteMode.init();
  // Ghi khung hình chậm (> 100ms) ra logcat — đo độ trễ khi bấm trên máy bán hàng.
  WidgetsBinding.instance.addPostFrameCallback((_) => PosPerf.watchSlowFrames());
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    debugPrint('FlutterError: ${details.exceptionAsString()}');
  };
  ErrorWidget.builder = (details) {
    return Material(
      color: SboxColors.slate100,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SingleChildScrollView(
            child: Text(tr('Lỗi giao diện:\n${details.exceptionAsString()}'),
              style: const TextStyle(color: SboxColors.dangerText, fontSize: 13),
            ),
          ),
        ),
      ),
    );
  };

  try {
    await initializeDateFormatting('vi_VN', null);
  } catch (e) {
    debugPrint('initializeDateFormatting: $e');
  }

  // HTTPS trên Android cũ (Sunmi T1…): bổ sung ISRG Root trước mọi gọi API.
  await installPosSslTrust();
  await preloadVietnameseFonts();
  await AppLocale.loadSaved();
  trResetCache();

  // Engine màn phụ: giữ orientation theo display khách, không ép POS.
  if (!_isCustomerDisplayRoute) {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
      DeviceOrientation.portraitUp,
    ]);
  }

  runApp(const SboxPosApp());
}

/// Engine thứ 2 trên màn phụ (CustomerDisplayHost.kt) gọi thẳng hàm này — không chạy [main]: bỏ chế độ
/// máy yếu / đo khung hình / xoay màn của máy thu ngân, chỉ nạp phông + chứng chỉ để tải ảnh.
@pragma('vm:entry-point')
Future<void> customerDisplayMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  applyLowRamImageCache();
  await installPosSslTrust();
  await preloadVietnameseFonts();
  await AppLocale.loadSaved();
  trResetCache();
  runApp(const _CustomerDisplayApp());
}

class _CustomerDisplayApp extends StatelessWidget {
  const _CustomerDisplayApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SBOX Display',
      debugShowCheckedModeBanner: false,
      theme: applyVietnameseFonts(ThemeData(
        brightness: Brightness.light,
        useMaterial3: true,
        colorSchemeSeed: SboxColors.brand600,
        scaffoldBackgroundColor: SboxColors.white,
        fontFamily: kVietnameseFontFamily,
        fontFamilyFallback: kVietnameseFontFallback,
      )),
      home: const PosCustomerDisplayScreen(),
      routes: {
        '/customer-display': (_) => const PosCustomerDisplayScreen(),
      },
    );
  }
}

bool get _isCustomerDisplayRoute {
  final name = ui.PlatformDispatcher.instance.defaultRouteName;
  return name.contains('customer-display');
}

class SboxPosApp extends StatelessWidget {
  const SboxPosApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Engine phụ (Sunmi T1 7"…): chỉ UI khách, không login.
    if (_isCustomerDisplayRoute) return const _CustomerDisplayApp();

    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(create: (_) => PermissionProvider()),
        Provider(create: (_) => ApiService()),
      ],
      child: ListenableBuilder(
        listenable: AppLocale.listenable,
        builder: (context, _) {
          SessionReset.bindPermissionProvider(
            context.read<PermissionProvider>(),
          );
          return MaterialApp(
        title: kSboxKdsApp ? 'SBOX KDS' : 'SBOX POS',
        debugShowCheckedModeBanner: false,
        locale: AppLocale.locale,
        supportedLocales: const [
          Locale('vi'),
          Locale('en'),
        ],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        // Theme SBOX (cùng quy chuẩn app HRM): màu #158DC0, 7 cỡ chữ, bo góc chuẩn.
        theme: applyVietnameseFonts(SboxTheme.light().copyWith(
          appBarTheme: SboxTheme.light().appBarTheme.copyWith(
            systemOverlayStyle: kPlayOverlayOnDarkBg,
          ),
          // Máy Android 6 (T1): hiệu ứng chạm InkSparkle (shader) và chuyển trang Zoom
          // tốn GPU → khung hình 100–600ms khi bấm. Dùng gợn sóng / mờ dần nhẹ hơn.
          splashFactory: PosLiteMode.enabled ? InkRipple.splashFactory : null,
          pageTransitionsTheme: PosLiteMode.enabled
              ? const PageTransitionsTheme(builders: {
                  TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
                })
              : null,
        )),
        routes: {
          '/customer-display': (_) => const PosCustomerDisplayScreen(),
          '/admin': (_) => const AdminLoginScreen(),
        },
        builder: (context, child) {
          return ValueListenableBuilder<bool>(
            valueListenable: SystemUiInsetMode.immersive,
            builder: (context, immersive, _) {
              var mq = mediaQueryWithSystemPadding(
                MediaQuery.of(context),
                rawView: MediaQueryData.fromView(View.of(context)),
                immersive: immersive,
              ).copyWith(alwaysUse24HourFormat: true);
              final maxIme = mq.size.height / 3;
              Widget body = child ?? const SizedBox.shrink();
              // A6: IME Sunmi thường >½ màn — clamp inset để UI giữ ~⅔ phía trên.
              if (mq.viewInsets.bottom > maxIme) {
                mq = mq.copyWith(
                  viewInsets: mq.viewInsets.copyWith(bottom: maxIme),
                );
              }
              WidgetsBinding.instance.addPostFrameCallback((_) {
                SystemChrome.setSystemUIOverlayStyle(kPlayOverlayOnDarkBg);
              });
              SystemChrome.setSystemUIOverlayStyle(kPlayOverlayOnDarkBg);
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value: kPlayOverlayOnDarkBg,
                child: ColoredBox(
                  color: SboxColors.posApp ? SboxColors.chrome : const Color(0xFF000000),
                  child: MediaQuery(
                    data: mq,
                    child: Builder(
                      builder: (ctx) => padAwaySystemBars(
                        ctx,
                        ColoredBox(
                          // SBOX POS: nền trang, đổi màn không nháy dải đen.
                          color: SboxColors.posApp ? SboxColors.page : const Color(0xFF000000),
                          child: PosTouchImeHost(
                            child: PosKeyboardLift(
                              child: NotificationOverlay(child: body),
                            ),
                          ),
                        ),
                        immersive: immersive,
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
        home: SignOutRouteReset(child: Consumer<AuthProvider>(
          builder: (context, auth, _) {
            if (auth.isInitializing) {
              return const AppBootScreen();
            }
            if (!auth.isAuthenticated) return const LoginScreen();
            return const _PosAuthShell();
          },
        )),
          );
        },
      ),
    );
  }
}

/// Sau login: tải quyền (có fallback POS), rồi vào [PosMobileHubScreen]
/// (cùng bố cục 5 tab với flutter_client / SDK cao).
class _PosAuthShell extends StatefulWidget {
  const _PosAuthShell();

  @override
  State<_PosAuthShell> createState() => _PosAuthShellState();
}

class _PosAuthShellState extends State<_PosAuthShell>
    with WidgetsBindingObserver {
  bool _ready = false;
  String? _status;
  String? _error;
  final _signalR = SignalRService();
  StreamSubscription? _notificationSub;
  StreamSubscription? _notificationsChangedSub;
  bool _connectingSignalR = false;

  /// Chỉ màn bếp: app SBOX KDS, hoặc tài khoản vai Bếp / Bar đăng nhập app POS (trước đây vào màn bán, mọi nút báo
  /// «không có quyền»).
  bool get _kitchen =>
      kSboxKdsApp || StoreRoleHelper.isKitchenRole(context.read<AuthProvider>().userRole);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notificationSub?.cancel();
    _notificationsChangedSub?.cancel();
    unawaited(_signalR.disconnect());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    // Mở lại app: SignalR có thể còn «connected» nhưng group/agent đã mất.
    unawaited(_connectSignalR(forceAgent: true));
  }

  Future<void> _bootstrap() async {
    final auth = context.read<AuthProvider>();
    final perm = context.read<PermissionProvider>();
    // Fail-open ngay: vào bán hàng không chờ API quyền (tới 12s).
    perm.ensurePosSellDefaults();
    auth.ensurePosPackageDefaults();
    if (mounted) {
      setState(() {
        _ready = true;
        _status = null;
        _error = null;
      });
    }
    unawaited(
      MobileBottomNavPrefs.loadAll()
          .timeout(const Duration(seconds: 4))
          .then((_) {}, onError: (_) {}),
    );
    final permsLoaded = _loadPermissionsInBackground(auth, perm);
    // SBOX KDS: không mời cập nhật APK POS (khác mã ứng dụng).
    if (!kSboxKdsApp) {
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_promptAtStart(permsLoaded)));
    }
    unawaited(_connectSignalR());
  }

  /// Lời mời lúc mở app, lần lượt từng cái: cập nhật app, rồi trình «Bắt đầu bán hàng» cho cửa hàng còn trống (cần
  /// quyền thật của tài khoản — quyền bán tạm cấp lúc vào không gồm quyền sửa thiết lập).
  Future<void> _promptAtStart(Future<void> permsLoaded) async {
    if (!mounted) return;
    try {
      await maybePromptPosAppUpdate(context);
    } catch (e) {
      debugPrint('⚠️ PosAuthShell update prompt: $e');
    }
    await permsLoaded;
    if (mounted) await PosSetupWizardScreen.maybeAutoOpen(context);
  }

  Future<void> _loadPermissionsInBackground(
    AuthProvider auth,
    PermissionProvider perm,
  ) async {
    try {
      // Luôn gọi ACL thật — ensurePosSellDefaults() đã set isLoaded=true (fail-open UI)
      // nên không được skip; nếu skip thì Admin không lên superUser → nút TT xám mãi.
      await perm
          .loadPermissions(
            role: auth.user?.role,
            freshSession: true,
            cacheKey: auth.user == null ? null : '${auth.user!.id}:${auth.user!.storeId ?? ""}',
          )
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      debugPrint('⚠️ PosAuthShell permissions: $e');
    } finally {
      // Giữ defaults nếu ACL rỗng; không ghi đè Approve đã load / superUser.
      perm.ensurePosSellDefaults();
      auth.ensurePosPackageDefaults();
      debugPrint(
        '✅ PosAuthShell perms role=${auth.user?.role} '
        'loaded=${perm.isLoaded} canPay=${perm.canPosPay()}',
      );
    }
  }

  Future<void> _connectSignalR({bool forceAgent = false}) async {
    if (_connectingSignalR || !mounted) return;
    _connectingSignalR = true;
    try {
      await _notificationSub?.cancel();
      await _notificationsChangedSub?.cancel();
      if (!mounted) return;
      final auth = context.read<AuthProvider>();
      final token = await auth.getValidToken();
      if (!mounted) return;
      if (!_signalR.isConnected) {
        await _signalR.connect(null, token, () => auth.getValidToken());
      }

      final storeId = auth.user?.storeId;
      if (storeId != null && storeId.isNotEmpty) {
        PosPrintAgentSettings.activeStoreId = storeId;
        // Máy Sunmi / máy in USB cắm vào → tự cài máy hóa đơn / máy tem.
        unawaited(PosPrinterAutoDetect.instance.start());
        await _signalR.joinStoreGroup(storeId);
        await PosPrintOrchestrator.instance.ensureListening();
        // Màn bếp chỉ hiện / in phiếu bếp — không làm Agent in hộ, không nghe cổng thanh toán.
        if (!mounted) return;
        final kds = _kitchen;
        final agentSettings = kds ? null : await PosPrintAgentSettings.load();
        if (agentSettings != null && agentSettings.enabled) {
          final u = auth.user;
          final label = [
            if ((u?.fullName ?? '').trim().isNotEmpty) u!.fullName.trim(),
            if ((u?.email ?? '').trim().isNotEmpty) u!.email.trim(),
          ].join(' · ');
          if (label.isNotEmpty && agentSettings.accountLabel != label) {
            await agentSettings.copyWith(accountLabel: label).save();
          }
        }
        if (!kds) {
          PosPrintAgentService.instance
            ..canConfigurePrinters = (() => mounted && context.read<PermissionProvider>().canEdit('PosPrinters'))
            ..openPrinterSettings = () {
              if (!mounted) return;
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PosStorePrintersScreen()));
            };
          await PosPrintAgentService.instance.ensureRunning(
            storeId,
            forceReregister: forceAgent,
          );
        }
        unawaited(PosQrOrderVoiceAlert.instance.start(
            canTakePayment: () => context.mounted && context.read<PermissionProvider>().canPosPay()));
        if (!kds) PosPaymentGatewayListener.instance.start();
      }
      final userId = auth.user?.id;
      if (userId != null && userId.isNotEmpty) {
        await _signalR.joinUserGroup(userId);
      }

      _notificationSub =
          _signalR.onNewNotification.listen(_handleNewNotification);
      _notificationsChangedSub = _signalR.onNotificationsChanged
          .listen((_) => ScreenRefreshNotifier.refreshNotificationCount());
    } catch (e) {
      debugPrint('⚠️ PosAuthShell SignalR: $e');
    } finally {
      _connectingSignalR = false;
    }
  }

  /// Bấm thông báo «món đã xong» / «Gửi thu ngân» / khách QR gọi: sang tab Bán, mở đúng bàn.
  void _openTapped(Map<String, dynamic> data) {
    final rowId = (data['notificationId'] ?? data['id'])?.toString();
    if (rowId != null && rowId.isNotEmpty) {
      unawaited(ApiService().markNotificationAsRead(rowId).then((_) {
        ScreenRefreshNotifier.refreshNotificationCount();
      }));
    }
    if (!mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    requestOpenPosTableFromNotification(
      normalizeNotificationEntityType(data['relatedEntityType']?.toString()),
      data['relatedEntityId']?.toString(),
    );
  }

  void _handleNewNotification(Map<String, dynamic> data) {
    try {
      // Màn bếp / đang ở màn thu ngân: bỏ popup thông tin nền (đơn bán xong của người khác, tồn thấp, hạn dùng) —
      // xem ở chuông.
      if ((_kitchen || PosNotifyFocus.active) &&
          !PosNotifyFocus.isRelevant(
              relatedEntityType: data['relatedEntityType']?.toString(),
              categoryCode: data['categoryCode']?.toString())) {
        ScreenRefreshNotifier.refreshNotificationCount();
        return;
      }
      final display = resolveNotificationDisplay(data);
      final typeValue = data['type'] ?? 0;
      NotificationType type = NotificationType.info;
      if (typeValue is int &&
          typeValue >= 0 &&
          typeValue < NotificationType.values.length) {
        type = NotificationType.values[typeValue];
      }
      NotificationOverlayManager().show(
        title: display.title,
        message: display.body.isEmpty ? 'Có thông báo mới' : display.body,
        type: type,
        relatedEntityType: data['relatedEntityType']?.toString(),
        incoming: true,
        onTap: !_kitchen &&
                isPosTableNotification(
                    normalizeNotificationEntityType(data['relatedEntityType']?.toString()))
            ? () => _openTapped(data)
            : null,
      );
      ScreenRefreshNotifier.refreshNotificationCount();
    } catch (e) {
      debugPrint('⚠️ PosAuthShell notification: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return Scaffold(
        backgroundColor: PosTheme.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: PosTheme.kiotBlue),
              const SizedBox(height: 12),
              Text(
                _status ?? tr('Đang mở bán hàng…'),
                style: const TextStyle(
                  fontSize: 13,
                  color: PosTheme.textSecondary,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11, color: Colors.orange),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    // Tab Bán hàng (2) — hub lazy-load các tab khác khi mở lần đầu.
    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (nav.canPop()) {
          nav.pop();
          return;
        }
        final handler = NavigationNotifier.posHandleSystemBack;
        if (handler != null && await handler()) return;
        SystemNavigator.pop();
      },
      // Màn bếp: chỉ màn hình bếp. POS: luôn vào tab Bán hàng (không khôi phục tab cũ).
      child: _kitchen
          ? const PosKdsScreen()
          : const PosMobileHubScreen(initialTab: 2, restoreLastTab: false),
    );
  }
}
