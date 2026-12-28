import 'package:flutter/material.dart';
import 'app/app_shells.dart';
import 'app/main_shell_part.dart' deferred as main_shell;
import 'app/staff_boss_part.dart' deferred as staff_boss;
import 'screens/main_layout_hrm_nav.dart';
import 'screens/main_layout_nav_hook.dart';
import 'screens/system_admin_screen.dart' deferred as system_admin;
import 'widgets/biometric_lock_gate.dart';
import 'widgets/deferred_screen.dart';
import 'widgets/quick_login_offer_host.dart';
import 'widgets/quick_login_tiles.dart';
import 'services/app_lock.dart';
import 'services/biometric_auth.dart';
import 'services/biometric_auth_local.dart';
import 'services/global_location_reporter.dart';
import 'utils/location_reporting.dart';
import 'utils/hrm_shell_hooks.dart';
import 'utils/hrm_refresh_notifier.dart';
import 'widgets/device_sync_progress_overlay.dart';
import 'app_boot.dart';

/// Khung chính (bán hàng + menu HRM) — bản web tải riêng, sau màn đăng nhập.
final DeferredLib mainShellLib = DeferredLib(
  main_shell.loadLibrary,
  onReady: () => main_shell.installMainShellHooks(),
);

final DeferredLib _staffBossLib = DeferredLib(staff_boss.loadLibrary);
final DeferredLib _systemAdminLib = DeferredLib(system_admin.loadLibrary);

/// Điểm vào SBOX HRM / BOSS / Nhân Viên / SBOX POS Android.
void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Gắn các mục Thiết lập của HRM. Bản SBOX Bán Hàng có điểm vào riêng và không gắn,
  // nên mã chấm công / lương không vào gói (Apple 2.5.19).
  attachHrmScreens();
  // Khung màn chính của từng bản app; bản SBOX Bán Hàng (main_pos.dart) không gắn.
  hrmNavItemsHook = hrmNavItems;
  AppShells.hrm = () => DeferredScreen.lib(mainShellLib, builder: () => main_shell.buildMainLayout());
  AppShells.landingGuide = () => DeferredScreen.lib(
        mainShellLib,
        key: const ValueKey('landing-guide'),
        builder: () => main_shell.buildLandingGuide(),
      );
  AppShells.boss = () => DeferredScreen.lib(_staffBossLib, builder: () => staff_boss.buildBossShell());
  AppShells.staff = () => DeferredScreen.lib(
        _staffBossLib,
        key: const ValueKey('staff-shell'),
        builder: () => staff_boss.buildStaffShell(),
      );
  AppShells.systemAdmin = (agentMode) => DeferredScreen.lib(
        _systemAdminLib,
        builder: () => system_admin.SystemAdminScreen(agentMode: agentMode),
      );
  // Các mảnh HRM mà khung màn chung gọi tới; bản SBOX Bán Hàng không gắn nên không vào gói iOS.
  hrmShellOverlay = (child) => DeviceSyncProgressOverlay(child: child);
  hrmSuppressPunchPopup = DeviceSyncProgressManager.shouldSuppressAttendancePopup;
  hrmSuppressPunchNotifications =
      () => DeviceSyncProgressManager.shouldSuppressAttendanceNotifications;
  hrmOnPunchRefresh = HrmRefresh.scheduleDataRefresh;
  hrmOnMobileDeviceRefresh = () {
    HrmRefresh.refreshMobileAttendanceSettings();
    HrmRefresh.refreshMobileDeviceRegistration();
  };
  biometricAuth = LocalAuthBiometric();
  AppShells.prepareLock = AppLock.instance.prepare;
  AppShells.lockGate = (child) => BiometricLockGate(child: child);
  AppShells.quickLoginHost = (child) => QuickLoginOfferHost(child: child);
  AppShells.quickLoginTiles = () => const QuickLoginTiles();
  locationReporter = GlobalLocationReporter.instance;
  await runSbox(
    webPrefetch: mainShellLib,
    parts: [mainShellLib, hrmScreensLib, _staffBossLib, _systemAdminLib],
  );
}

/// Engine thứ 2 trên màn phụ Android gọi thẳng hàm này (CustomerDisplayHost.kt) — không chạy [main].
@pragma('vm:entry-point')
Future<void> customerDisplayMain() => runCustomerDisplay();
