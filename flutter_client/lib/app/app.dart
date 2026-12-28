import 'sbox_scroll_behavior.dart';
import '../widgets/impersonation_banner.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/sign_out_route_reset.dart';
import '../screens/design_system_showcase_screen.dart';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../l10n/app_locale.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../providers/theme_provider.dart';
import '../services/session_reset.dart';
import '../utils/app_text_scaler.dart';
import '../utils/vietnamese_font.dart';
import '../screens/login_screen.dart';
import '../screens/register_screen.dart';
import '../screens/forgot_password_screen.dart';
import '../screens/reset_password_screen.dart';
// Deferred: chỉ tài khoản SuperAdmin / Đại lý mở — bản web không tải phần này cho cửa hàng.
import '../widgets/deferred_screen.dart';
import '../screens/agent_register_screen.dart';
import '../screens/admin_login_screen.dart';
import '../screens/pos/pos_customer_display_screen.dart';
import 'pos_shell_part.dart' deferred as pos_shell;
import '../config/sbox_app_variant.dart';
import 'app_shells.dart';
import '../theme/sbox_tokens.dart';
import '../utils/media_query_safe_padding.dart';
import '../utils/play_system_ui.dart';
import '../utils/system_ui_inset_mode.dart';
import '../utils/web_route_parser.dart';
import '../utils/store_role_helper.dart';
import '../widgets/app_boot_screen.dart';
import '../widgets/web_static_home_redirect.dart';
import '../widgets/pos/pos_form_keyboard.dart';

bool _overlayStyleResetScheduled = false;

/// Khung bán hàng độc lập / màn bếp — bản web tải riêng, sau màn đăng nhập.
final DeferredLib posShellLib = DeferredLib(pos_shell.loadLibrary);

Widget _posShell({bool kitchenMode = false}) => DeferredScreen.lib(
      posShellLib,
      builder: () => pos_shell.buildPosStandaloneShell(kitchenMode: kitchenMode),
    );

/// App chỉ có màn khách: engine thứ 2 của màn phụ Android (điểm vào `customerDisplayMain`) và link
/// `/customer-display` trên trình duyệt.
class CustomerDisplayApp extends StatelessWidget {
  const CustomerDisplayApp({super.key});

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

class ZKTecoApp extends StatelessWidget {
  const ZKTecoApp({super.key});

  static bool get _isCustomerDisplayRoute {
    if (InitialWebRoute.showCustomerDisplay) return true;
    final name = ui.PlatformDispatcher.instance.defaultRouteName;
    if (name.contains('customer-display')) return true;
    if (kIsWeb) {
      try {
        final path = Uri.base.path;
        if (path.contains('customer-display')) return true;
      } catch (_) {}
      final segs = parseWebHashPathSegments();
      if (segs.isNotEmpty && segs.first == 'customer-display') return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Màn hình phụ — không cần đăng nhập; chỉ nhận state sync local.
    if (_isCustomerDisplayRoute) return const CustomerDisplayApp();

    return Consumer<ThemeProvider>(
      builder: (context, themeProvider, child) {
        SessionReset.bindPermissionProvider(
          Provider.of<PermissionProvider>(context, listen: false),
        );
        return MaterialApp(
          title: SboxAppVariant.materialAppTitle,
          debugShowCheckedModeBanner: false,
          scrollBehavior: const SboxScrollBehavior(),
          theme: themeProvider.lightTheme,
          darkTheme: themeProvider.darkTheme,
          themeMode:
              themeProvider.isDarkMode ? ThemeMode.dark : ThemeMode.light,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: [
            for (final code in AppLocale.languages.keys) Locale(code),
          ],
          locale: themeProvider.locale,
          builder: (context, child) {
            // SBOX KDS: màn bếp đổi sáng / tối → dải thanh hệ thống và icon đổi theo.
            return ValueListenableBuilder<bool>(
              valueListenable: SboxColors.kdsDarkChrome,
              builder: (context, _, __) => ValueListenableBuilder<bool>(
              valueListenable: SystemUiInsetMode.immersive,
              builder: (context, immersive, _) {
                var mediaQuery = mediaQueryWithSystemPadding(
                  MediaQuery.of(context),
                  rawView: MediaQueryData.fromView(View.of(context)),
                  immersive: immersive,
                ).copyWith(alwaysUse24HourFormat: true);
                // Web OSK overlay: đừng để viewInsets co/đẩy cả app (che dữ liệu phía trên).
                if (kIsWeb && mediaQuery.viewInsets.bottom > 0) {
                  mediaQuery = mediaQuery.copyWith(
                    viewInsets: mediaQuery.viewInsets.copyWith(bottom: 0),
                  );
                }
                final barStyle = playOverlayFor(darkTheme: themeProvider.isDarkMode);
                // MaterialApp (_themeBuilder) luôn set OverlayStyle.dark (icon tối)
                // trên theme sáng — ghi đè lại sau frame để giờ/Wi‑Fi hiện trên thanh đen.
                // Builder chạy lại mỗi frame khi bàn phím / cửa sổ đổi cỡ → chỉ đăng ký 1 callback mỗi frame.
                if (!_overlayStyleResetScheduled) {
                  _overlayStyleResetScheduled = true;
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _overlayStyleResetScheduled = false;
                    SystemChrome.setSystemUIOverlayStyle(barStyle);
                  });
                  SystemChrome.setSystemUIOverlayStyle(barStyle);
                }
                // Màn cảm ứng (web trên tablet / máy tính Windows cảm ứng): vùng chạm tối thiểu 48px cho mọi nút Material
                // (nền web / Windows mặc định thu nhỏ vùng chạm theo kiểu chuột).
                final touchUi = posWebHasTouchPoints();
                Widget wrapTouch(Widget w) => touchUi
                    ? Theme(
                        data: Theme.of(context).copyWith(
                          materialTapTargetSize: MaterialTapTargetSize.padded,
                          visualDensity: kIsWeb ? null : VisualDensity.standard,
                        ),
                        child: w,
                      )
                    : w;
                return wrapTouch(AnnotatedRegion<SystemUiOverlayStyle>(
                  value: barStyle,
                  child: ColoredBox(
                    color: SboxColors.systemBandFor(dark: themeProvider.isDarkMode),
                    child: MediaQuery(
                      data: mediaQuery.copyWith(
                        textScaler: AppTextScaler.resolve(context),
                      ),
                      child: Builder(
                        builder: (ctx) => padAwaySystemBars(
                          ctx,
                          ColoredBox(
                            // SBOX POS: nền trang, đổi màn không nháy dải cobalt / đen.
                            color: SboxColors.posApp
                                ? SboxColors.page
                                : SboxColors.isBoss
                                    ? SboxColors.bar
                                    : SboxColors.isKds
                                        ? SboxColors.systemBandFor(dark: false)
                                        : const Color(0xFF000000),
                            child: PosTouchImeHost(
                              child: PosKeyboardLift(
                                child: DefaultTextStyle(
                                  style: kDefaultVietnameseTextStyle,
                                  child: _lockable(NotificationOverlay(
                                    child: ImpersonationBanner(child: child!),
                                  )),
                                ),
                              ),
                            ),
                          ),
                          immersive: immersive,
                        ),
                      ),
                    ),
                  ),
                ));
              },
            ),
            );
          },
          routes: {
            '/customer-display': (_) => const PosCustomerDisplayScreen(),
            '/register': (context) {
              // SBOX POS iOS không đăng ký tài khoản trong app.
              if (SboxAppVariant.iosStoreApp) return const LoginScreen();
              final args = ModalRoute.of(context)?.settings.arguments;
              String? agentCode;
              String? packageName;
              if (args is Map) {
                agentCode = args['agentCode']?.toString();
                packageName = args['packageName']?.toString();
              }
              agentCode ??= InitialWebRoute.agentCode;
              return RegisterScreen(
                initialAgentCode: agentCode,
                initialPackageName: packageName,
              );
            },
            '/agent-register': (context) {
              if (SboxAppVariant.iosStoreApp) return const LoginScreen();
              final token = parseAgentRegistrationToken() ?? '';
              return AgentRegisterScreen(token: token);
            },
            '/forgot-password': (context) {
              final args = ModalRoute.of(context)?.settings.arguments;
              if (args is Map) {
                return ForgotPasswordScreen(
                  initialStoreCode: args['storeCode']?.toString(),
                  initialEmail: args['email']?.toString(),
                );
              }
              return const ForgotPasswordScreen();
            },
            '/admin': (context) => SboxAppVariant.standalonePos || SboxAppVariant.bossApp
                ? const LoginScreen()
                : const _AdminRouteGuard(),
            '/login-app': (context) => const LoginScreen(),
            '/landing': (context) => const WebStaticHomeRedirect(),
            '/guide': (context) =>
                AppShells.landingGuide?.call() ?? const SizedBox.shrink(),
            '/design-system': (context) => const DesignSystemShowcaseScreen(),
          },
          onGenerateRoute: (settings) {
            if (settings.name == '/customer-display') {
              return MaterialPageRoute(
                builder: (_) => const PosCustomerDisplayScreen(),
              );
            }
            if (settings.name == '/reset-password') {
              final args = settings.arguments as Map<String, String>?;
              final uri = Uri.parse(settings.name ?? '');
              final email =
                  args?['email'] ?? uri.queryParameters['email'] ?? '';
              final token =
                  args?['token'] ?? uri.queryParameters['token'] ?? '';
              return MaterialPageRoute(
                builder: (context) =>
                    ResetPasswordScreen(email: email, token: token),
              );
            }
            final name = settings.name ?? '';
            if (SboxAppVariant.iosStoreApp && name.startsWith('/agent-register')) {
              return MaterialPageRoute(builder: (_) => const LoginScreen());
            }
            if (name.startsWith('/agent-register/')) {
              final token = name.replaceFirst('/agent-register/', '').trim();
              return MaterialPageRoute(
                builder: (context) => AgentRegisterScreen(token: token),
              );
            }
            if (name == '/agent-register') {
              final token = parseAgentRegistrationToken() ?? '';
              return MaterialPageRoute(
                builder: (context) => AgentRegisterScreen(token: token),
              );
            }
            return null;
          },
          home: SignOutRouteReset(child: _quickLoginHost(Selector<AuthProvider, ({bool isInit, bool isAuth, String role})>(
            selector: (_, auth) => (
              isInit: auth.isInitializing,
              isAuth: auth.isAuthenticated,
              role: auth.userRole,
            ),
            builder: (context, state, child) {
              if (state.isInit) {
                return const AppBootScreen();
              }
              if (!state.isAuth) {
                if (kIsWeb && InitialWebRoute.showAgentRegister) {
                  final token = InitialWebRoute.agentRegisterToken ?? '';
                  return AgentRegisterScreen(token: token);
                }
                if (kIsWeb && InitialWebRoute.showRegister) {
                  return RegisterScreen(initialAgentCode: InitialWebRoute.agentCode);
                }
                if (kIsWeb && InitialWebRoute.showForgotPassword) {
                  return const ForgotPasswordScreen();
                }
                if (kIsWeb && InitialWebRoute.showLogin) {
                  return const LoginScreen();
                }
                if (kIsWeb && InitialWebRoute.showAdmin) {
                  return const AdminLoginScreen();
                }
                if (kIsWeb && InitialWebRoute.showGuide) {
                  final guide = AppShells.landingGuide?.call();
                  if (guide != null) return guide;
                }
                return kIsWeb
                    ? const WebStaticHomeRedirect()
                    : const LoginScreen();
              }
              if (StoreRoleHelper.isSystemPortalRole(state.role)) {
                if (SboxAppVariant.standalonePos || SboxAppVariant.bossApp) {
                  return const _StandalonePosAdminBlocked();
                }
                final agentMode = state.role.toLowerCase() == 'agent';
                return AppShells.systemAdmin?.call(agentMode) ??
                    const _StandalonePosAdminBlocked();
              }
              if (SboxAppVariant.bossApp) {
                return AppShells.boss?.call() ?? _posShell();
              }
              // Tài khoản vai Bếp / Bar trên app POS / Nhân Viên: mở thẳng màn bếp (như app SBOX KDS).
              if (StoreRoleHelper.isKitchenRole(state.role) &&
                  (SboxAppVariant.standalonePos || SboxAppVariant.staffApp)) {
                return _posShell(kitchenMode: true);
              }
              if (SboxAppVariant.posUsesMainLayout) {
                return AppShells.hrm?.call() ?? _posShell();
              }
              if (SboxAppVariant.standalonePos) {
                return _posShell();
              }
              if (SboxAppVariant.staffApp) {
                return AppShells.staff?.call() ?? _posShell();
              }
              // Bản SBOX Bán Hàng không gắn khung HRM — rơi về vỏ bán hàng.
              return AppShells.hrm?.call() ?? _posShell();
            },
          ))),
        );
      },
    );
  }
}

/// Màn che khi khóa app nằm trên cả thông báo nổi, để tin «đơn mới» không lộ số tiền.
Widget _lockable(Widget child) => AppShells.lockGate?.call(child) ?? child;

Widget _quickLoginHost(Widget child) => AppShells.quickLoginHost?.call(child) ?? child;

class _AdminRouteGuard extends StatelessWidget {
  const _AdminRouteGuard();

  @override
  Widget build(BuildContext context) {
    return Selector<AuthProvider, ({bool isAuthenticated, String? role})>(
      selector: (_, auth) => (
        isAuthenticated: auth.isAuthenticated,
        role: auth.userRole,
      ),
      builder: (context, state, child) {
        if (!state.isAuthenticated) {
          return const AdminLoginScreen();
        }

        if (StoreRoleHelper.isSystemPortalRole(state.role)) {
          final agentMode = state.role!.toLowerCase() == 'agent';
          return AppShells.systemAdmin?.call(agentMode) ?? const AdminLoginScreen();
        }

        return const AdminLoginScreen();
      },
    );
  }
}

/// POS Play: SuperAdmin/Agent không vào cổng HRM — đăng xuất về màn đăng nhập.
class _StandalonePosAdminBlocked extends StatefulWidget {
  const _StandalonePosAdminBlocked();

  @override
  State<_StandalonePosAdminBlocked> createState() =>
      _StandalonePosAdminBlockedState();
}

class _StandalonePosAdminBlockedState extends State<_StandalonePosAdminBlocked> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AuthProvider>().logout();
    });
  }

  @override
  Widget build(BuildContext context) => const AppBootScreen();
}
