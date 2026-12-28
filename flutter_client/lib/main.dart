import 'package:flutter/material.dart';
import 'app/app_shells.dart';
import 'app/main_shell_part.dart' deferred as main_shell;
import 'app/staff_boss_part.dart' deferred as staff_boss;
import 'screens/hrm_screens.dart' deferred as hrm_screens;
import 'screens/main_layout_hrm_nav.dart';
import 'screens/overview/overview_entry.dart';
import 'screens/main_layout_nav_hook.dart';
import 'screens/system_admin_screen.dart' deferred as system_admin;
import 'l10n/app_tr.dart';
import 'widgets/biometric_lock_gate.dart';
import 'widgets/deferred_screen.dart';
import 'widgets/quick_login_offer_host.dart';
import 'widgets/quick_login_tiles.dart';
import 'services/app_lock.dart';
import 'services/biometric_auth.dart';
import 'services/biometric_auth_local.dart';
import 'services/global_location_reporter.dart';
import 'utils/location_reporting.dart';
import 'utils/settings_hub_hrm_hook.dart';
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
  settingsHubHrmPage = (index) => hrmSettingsHubIndexes.contains(index)
      ? DeferredScreen.lib(
          hrmScreensLib,
          key: ValueKey('hrm-settings-$index'),
          builder: () => hrm_screens.hrmSettingsHubPage(index) ?? const SizedBox(),
        )
      : null;
  // Khung màn chính của từng bản app; bản SBOX Bán Hàng (main_pos.dart) không gắn.
  hrmNavItemsHook = hrmNavItems;
  hrmOverviewScreen =
      () => DeferredScreen.lib(hrmScreensLib, builder: () => hrm_screens.buildHrmOverview());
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
  hrmOvertimePage = () => DeferredScreen.lib(
        hrmScreensLib,
        key: const ValueKey('hrm-overtime'),
        builder: () => hrm_screens.buildHrmOvertimePage(),
      );
  hrmCashHubScreen = () => DeferredScreen.lib(
        hrmScreensLib,
        key: const ValueKey('hrm-cash-hub'),
        builder: () => hrm_screens.buildHrmCashHub(),
      );
  hrmShellOverlay = (child) => DeviceSyncProgressOverlay(child: child);
  hrmSuppressPunchPopup = DeviceSyncProgressManager.shouldSuppressAttendancePopup;
  hrmSuppressPunchNotifications =
      () => DeviceSyncProgressManager.shouldSuppressAttendanceNotifications;
  hrmOverviewPeopleSheet = (context, {required title, subtitle, required rows, onTapRow}) async {
    if (!await _loadHrmFor(context) || !context.mounted) return;
    hrm_screens.showHrmOverviewPeopleSheet(context, title: title, subtitle: subtitle, rows: rows, onTapRow: onTapRow);
  };
  hrmLatePenaltySheet = (context, {required lateRows, required canApprove, required api, onOpenPenalties}) async {
    if (!await _loadHrmFor(context) || !context.mounted) return;
    await hrm_screens.showHrmLatePenaltySheet(
      context,
      lateRows: lateRows,
      canApprove: canApprove,
      api: api,
      onOpenPenalties: onOpenPenalties,
    );
  };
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

/// Bảng chi tiết trên Tổng quan nằm trong phần HRM nạp trễ: tải xong mới mở; mất mạng thì báo thay vì im lặng.
Future<bool> _loadHrmFor(BuildContext context) async {
  try {
    await hrmScreensLib.ensure();
    return true;
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(tr('Không tải được màn hình (mạng chập chờn).'))));
    }
    return false;
  }
}


/// Engine thứ 2 trên màn phụ Android gọi thẳng hàm này (CustomerDisplayHost.kt) — không chạy [main].
@pragma('vm:entry-point')
Future<void> customerDisplayMain() => runCustomerDisplay();
