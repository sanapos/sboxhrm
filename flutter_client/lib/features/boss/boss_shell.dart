import 'dart:async';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import '../../config/sbox_app_variant.dart';
import '../../l10n/app_tr.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../utils/screen_refresh_notifier.dart';
import '../../screens/notifications_screen.dart';
import '../../screens/settings_screen.dart';
import '../../screens/staff/staff_nav.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../services/signalr_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/notification_display_utils.dart';
import '../../utils/notification_navigation.dart';
import '../../utils/notification_open_screens.dart';
import '../../utils/pending_notification_launch.dart';
import '../../utils/settings_hub_pending.dart';
import '../../utils/store_role_helper.dart';
import '../../utils/tray_notification_guard.dart';
import '../../widgets/branch_switcher.dart';
import '../../widgets/companion_account_links.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/sbox/sbox_basics.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';
import '../../widgets/sbox_bottom_inset.dart';
import 'boss_dashboard_screen.dart';
import 'boss_inbox_screen.dart';
import 'boss_manage_screen.dart';
import 'boss_reports_screen.dart';
import 'boss_vouchers_screen.dart';
import 'boss_icon_badge.dart';

/// Shell app SBOX BOSS (flavor `boss`): chỉ chủ / quản lý — tab Tổng quan · Cần duyệt · Báo cáo · Quản lý · Thêm,
/// chuông thông báo, nút ＋ tạo phiếu nhanh.
/// Tài khoản khác thấy [BossRoleBlockedScreen].
class BossShell extends StatefulWidget {
  const BossShell({super.key});

  @override
  State<BossShell> createState() => _BossShellState();
}

class _BossShellState extends State<BossShell> with WidgetsBindingObserver {
  int _tab = 0;
  int _unread = 0;

  final _signalR = SignalRService();
  StreamSubscription? _notificationSub;
  StreamSubscription? _restoredSub;
  bool _connectingSignalR = false;

  static const _titles = ['Tổng quan hôm nay', 'Cần duyệt', 'Báo cáo', 'Quản lý', 'Thêm'];

  static const _navItems = <(int, IconData, IconData, String)>[
    (0, Icons.dashboard_outlined, Icons.dashboard_rounded, 'Tổng quan'),
    (1, Icons.fact_check_outlined, Icons.fact_check_rounded, 'Cần duyệt'),
    (2, Icons.bar_chart_outlined, Icons.bar_chart_rounded, 'Báo cáo'),
    (3, Icons.apps_outlined, Icons.apps_rounded, 'Quản lý'),
    (4, Icons.more_horiz_rounded, Icons.more_horiz_rounded, 'Thêm'),
  ];

  @override
  void initState() {
    super.initState();
    if (!BranchSession.instance.loaded) BranchSession.instance.load();
    WidgetsBinding.instance.addObserver(this);
    notificationShellHandler = _openFromNotification;
    notificationShellCanOpen = _canOpenNotification;
    PendingNotificationLaunch.scheduleConsume();
    ScreenRefreshNotifier.notifications.addListener(_refreshUnread);
    NavigationNotifier.navigateToModule.addListener(_onModuleRequested);
    NavigationNotifier.navigateTo.addListener(_onIndexRequested);
    _restoredSub = _signalR.onConnectionRestored.listen((_) => _retryPermissions());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadPermissions());
      unawaited(_refreshUnread());
      unawaited(_connectSignalR());
    });
  }

  @override
  void dispose() {
    if (notificationShellHandler == _openFromNotification) notificationShellHandler = null;
    if (notificationShellCanOpen == _canOpenNotification) notificationShellCanOpen = null;
    ScreenRefreshNotifier.notifications.removeListener(_refreshUnread);
    NavigationNotifier.navigateToModule.removeListener(_onModuleRequested);
    NavigationNotifier.navigateTo.removeListener(_onIndexRequested);
    WidgetsBinding.instance.removeObserver(this);
    _notificationSub?.cancel();
    _restoredSub?.cancel();
    unawaited(_signalR.disconnect());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    unawaited(_refreshUnread());
    unawaited(_connectSignalR());
    BranchSession.instance.retryNow();
    _retryPermissions();
  }

  /// Mở app lúc mất mạng thì quyền chưa tải được: tải lại khi có mạng hoặc khi quay lại app.
  void _retryPermissions() {
    if (mounted && context.read<PermissionProvider>().loadFailed) unawaited(_loadPermissions());
  }

  /// Kết nối realtime bằng token: màn Chấm công, Thông báo dùng chung kết nối này (không tự có token).
  Future<void> _connectSignalR() async {
    if (_connectingSignalR || !mounted) return;
    _connectingSignalR = true;
    try {
      await _notificationSub?.cancel();
      if (!mounted) return;
      // Nghe trước khi kết nối: lần đầu mất mạng thì kết nối tự nối lại sau vẫn có người nhận tin.
      _notificationSub = _signalR.onNewNotification.listen(_handleNewNotification);
      final auth = context.read<AuthProvider>();
      final token = await auth.getValidToken();
      if (!mounted) return;
      if (!_signalR.isConnected) {
        await _signalR.connect(null, token, () => auth.getValidToken());
      }
      final storeId = auth.user?.storeId;
      if (storeId != null && storeId.isNotEmpty) {
        await _signalR.joinStoreGroup(storeId);
      }
      final userId = auth.user?.id;
      if (userId != null && userId.isNotEmpty) {
        await _signalR.joinUserGroup(userId);
      }
    } catch (e) {
      debugPrint('⚠️ BossShell SignalR: $e');
    } finally {
      _connectingSignalR = false;
    }
  }

  void _openTapped(Map<String, dynamic> data, String title) {
    final rowId = (data['notificationId'] ?? data['id'])?.toString();
    if (rowId != null && rowId.isNotEmpty) {
      unawaited(ApiService().markNotificationAsRead(rowId).then((_) {
        ScreenRefreshNotifier.refreshNotificationCount();
      }));
    }
    navigateFromNotification(
      relatedEntityType: data['relatedEntityType']?.toString(),
      relatedEntityId: data['relatedEntityId']?.toString(),
      title: title,
      categoryCode: data['categoryCode']?.toString(),
      actionUrl: (data['actionUrl'] ?? data['relatedUrl'])?.toString(),
    );
  }

  void _handleNewNotification(Map<String, dynamic> data) {
    // Đẩy Firebase cùng tin này tới sau vài giây: đã hiện ở đây thì không hiện lần nữa.
    TrayNotificationGuard.markSignalRDelivered(data['id']?.toString());
    try {
      final display = resolveNotificationDisplay(data);
      final typeValue = data['type'] ?? 0;
      var type = NotificationType.info;
      if (typeValue is int && typeValue >= 0 && typeValue < NotificationType.values.length) {
        type = NotificationType.values[typeValue];
      }
      NotificationOverlayManager().show(
        title: display.title,
        message: display.body.isEmpty ? 'Có thông báo mới' : display.body,
        type: type,
        relatedEntityType: data['relatedEntityType']?.toString(),
        duration: const Duration(seconds: 5),
        compact: false, // «Đơn đã được duyệt» là loại thành công: viên gọn không kêu thì dễ bỏ sót
        incoming: true,
        onTap: () => _openTapped(data, display.title),
      );
      ScreenRefreshNotifier.refreshNotificationCount();
      // Vừa có hóa đơn / việc bán hàng: số trên Tổng quan đổi theo, không chờ lượt tự tải mỗi phút.
      if (data['categoryCode'] == 'pos') ScreenRefreshNotifier.schedulePunchDashboardRefresh();
    } catch (e) {
      debugPrint('⚠️ BossShell notification: $e');
    }
  }

  /// Màn dùng chung xin mở màn khác (vd «Thiết lập lương», «Phòng ban»): không có MainLayout nên shell tự mở.
  void _onModuleRequested() {
    final code = NavigationNotifier.navigateToModule.value;
    if (code == null || !mounted) return;
    NavigationNotifier.navigateToModule.value = null;
    openBossModule(context, code);
  }

  void _onIndexRequested() {
    final index = NavigationNotifier.navigateTo.value;
    if (index == null || !mounted) return;
    NavigationNotifier.navigateTo.value = null;
    openBossModule(context, switch (index) {
      NavigationNotifier.departments => 'Department',
      NavigationNotifier.employees => 'Employee',
      NavigationNotifier.deviceUsers => 'DeviceUser',
      NavigationNotifier.attendance => 'Attendance',
      NavigationNotifier.attendanceSummary => 'AttendanceSummary',
      NavigationNotifier.attendanceByShift => 'AttendanceByShift',
      NavigationNotifier.payroll => 'Payroll',
      NavigationNotifier.workSchedule => 'WorkSchedule',
      _ => '',
    });
  }

  /// Các màn kho, công việc… kiểm quyền qua [PermissionProvider] — shell phải tải trước khi mở.
  Future<void> _loadPermissions() async {
    final user = context.read<AuthProvider>().user;
    try {
      await context
          .read<PermissionProvider>()
          .loadPermissions(
            role: user?.role,
            freshSession: true,
            cacheKey: user == null ? null : '${user.id}:${user.storeId ?? ''}',
          )
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      debugPrint('⚠️ BossShell permissions: $e');
    }
  }

  Future<void> _refreshUnread() async {
    final n = await ApiService().getUnreadNotificationCount();
    if (n != null && mounted) setState(() => _unread = n);
  }

  /// Việc cần chủ / quản lý duyệt — bấm thông báo mở tab «Cần duyệt» (trước mở danh sách thông báo chung).
  static const _inboxEntityKeys = {
    'posremoteapproval', 'leave', 'leaverequest', 'overtime', 'advancerequest', 'advance',
    'attendancecorrection', 'correction', 'shiftswap', 'scheduleregistration', 'mobileattendance',
    'penaltyticket', 'cashtransaction', 'businesstripcase', 'businesstripexpense', 'shift', 'approval',
  };

  /// Loại có màn riêng ở tab «Quản lý» (trước chỉ mở danh sách thông báo chung).
  static const _toolOf = {
    'attendance': 'Attendance', 'newattendance': 'Attendance',
    'workschedule': 'WorkSchedule', 'schedule': 'WorkSchedule',
    'worktask': 'Task', 'task': 'Task',
    'payroll': 'Payroll', 'payslip': 'Payslip',
    'bonuspenalty': 'BonusPenalty', 'paymenttransaction': 'BonusPenalty', 'hrfinancedispute': 'BonusPenalty',
    'employee': 'Employee', 'department': 'Department', 'account': 'UserManagement',
    'feedback': 'Feedback',
  };

  static const _shiftEntityKeys = {'workschedule', 'schedule', 'scheduleregistration', 'shift', 'shiftswap'};

  static const _deviceEntityKeys = {'authorizedmobiledevice', 'devicechangerequest', 'device', 'devicestatus'};

  /// Bản App Store ẩn chấm công điện thoại và máy chấm công.
  bool get _opensDeviceSettings => !SboxAppVariant.hidesModule('MobileAttendance');

  bool _canOpenNotification(String? entityKey) =>
      _inboxEntityKeys.contains(entityKey) ||
      _toolOf.containsKey(entityKey) ||
      (_opensDeviceSettings && _deviceEntityKeys.contains(entityKey)) ||
      canOpenNotificationInShell(entityKey);

  /// Bấm thông báo (thanh thông báo, đẩy điện thoại): không có MainLayout nên shell tự mở màn.
  bool _openFromNotification(String? entityKey, String? relatedEntityId, {DateTime? day}) {
    if (!mounted) return false;
    // Tin về ca có kèm ngày là tin về lịch của chính người nhận, không phải việc cần duyệt → bảng xếp ca, đúng tuần.
    final ownShift = day != null && _shiftEntityKeys.contains(entityKey);
    if (!ownShift && entityKey != null && _inboxEntityKeys.contains(entityKey)) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      setState(() => _tab = 1);
      return true;
    }
    // Mở app bằng cách bấm thông báo: quyền chưa tải xong mà kiểm ngay là báo nhầm «chưa được cấp quyền».
    final perm = context.read<PermissionProvider>();
    if (!perm.isLoaded) {
      perm.whenLoaded(() => _openFromNotification(entityKey, relatedEntityId, day: day));
      return true;
    }
    if (ownShift) {
      NavigationNotifier.setScheduleDate(day, 'WorkSchedule');
      openBossModule(context, 'WorkSchedule');
      return true;
    }
    if (_toolOf[entityKey] case final String module) {
      NavigationNotifier.setHighlight(relatedEntityId, module);
      openBossModule(context, module);
      return true;
    }
    // Duyệt điện thoại chấm công, máy chấm công mất kết nối: màn nằm trong Thiết lập.
    if (_opensDeviceSettings && _deviceEntityKeys.contains(entityKey)) {
      final target = resolveNotificationNavigation(entityKey);
      SettingsHubPending.subIndex.value = target?.settingsHubSubIndex;
      NavigationNotifier.mobileAttendanceSettingsTab.value = target?.mobileAttendanceSettingsTab;
      openBossModule(context, 'SettingsHub');
      return true;
    }
    // Đơn bán / cảnh báo chủ → tờ hóa đơn đúng đơn; đơn online, đặt bàn, kho, lệch ca, KPI → màn của loại đó.
    return openNotificationInShell(context, entityKey, relatedEntityId);
  }

  Future<void> _openNotifications() async {
    await openStaffPage(context, title: 'Thông báo', child: const NotificationsScreen());
    if (mounted) unawaited(_refreshUnread());
  }

  @override
  Widget build(BuildContext context) {
    final role = context.select<AuthProvider, String>((a) => a.userRole);
    if (!StoreRoleHelper.isBossRole(role)) return const BossRoleBlockedScreen();
    // Nút Back của máy: tab khác về Tổng quan trước, ở Tổng quan mới thoát app.
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(() => _tab = 0);
      },
      child: _buildScaffold(),
    );
  }

  Widget _buildScaffold() {
    // Điện thoại: nút chi nhánh trên thanh tiêu đề chỉ còn 90 điểm, cắt cả tên chi nhánh lẫn tiêu đề và đè số thông báo
    // → đưa xuống thành dòng «Đang xem: …» dùng hết bề ngang.
    final narrow = MediaQuery.sizeOf(context).width < 600;
    return Scaffold(
      backgroundColor: SboxColors.page,
      appBar: AppBar(
        backgroundColor: SboxColors.bar,
        foregroundColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.white,
        titleSpacing: SboxSpace.lg,
        title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(tr(_titles[_tab]))),
        actions: [
          IconButton(
            tooltip: tr('Thông báo'),
            onPressed: _openNotifications,
            icon: Badge(
              isLabelVisible: _unread > 0,
              label: Text(_unread > 99 ? '99+' : '$_unread'),
              child: const Icon(Icons.notifications_outlined),
            ),
          ),
          if (!narrow)
            const Padding(
              padding: EdgeInsets.only(right: SboxSpace.sm),
              child: Center(child: BranchSwitcher(compact: true)),
            )
          else
            const SizedBox(width: SboxSpace.sm), // chừa chỗ cho số thông báo khỏi mép màn
        ],
      ),
      body: Column(children: [
        if (narrow) const BranchViewStrip(),
        Expanded(
          child: IndexedStack(
            index: _tab,
            children: [
              BossDashboardScreen(onOpenInbox: () => setState(() => _tab = 1)),
              const BossInboxScreen(),
              const BossReportsScreen(),
              const BossManageScreen(),
              const _BossMoreScreen(),
            ],
          ),
        ),
      ]),
      floatingActionButton: _tab == 0
          ? ScrollAwareFab(builder: (context, compact) => FloatingActionButton(
              mini: compact,
              tooltip: tr('Tạo phiếu'),
              backgroundColor: SboxColors.action,
              foregroundColor: SboxColors.onAction,
              onPressed: () => showBossCreateSheet(context),
              child: const Icon(Icons.add_rounded),
            ))
          : null,
      // Thanh dưới gọn như SBOX HRM / Nhân Viên (trước dùng NavigationBar Material 3 cao 80 — tốn chỗ hiển thị).
      bottomNavigationBar: ValueListenableBuilder<int>(
        valueListenable: bossInboxCount,
        builder: (context, pending, _) => Material(
          color: SboxColors.chrome,
          child: SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(SboxSpace.xs, SboxSpace.xxs, SboxSpace.xs, sboxBottomNavInset(context)),
              child: Row(children: [
                for (final (i, icon, activeIcon, label) in _navItems)
                  Expanded(
                    child: _BossNavItem(
                      icon: _tab == i ? activeIcon : icon,
                      label: label,
                      selected: _tab == i,
                      badge: i == 1 ? pending : 0,
                      onTap: () => setState(() => _tab = i),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Một ô thanh dưới: biểu tượng 20, chữ 10, nền nhạt khi chọn — cùng cỡ với thanh dưới SBOX HRM / Nhân Viên.
class _BossNavItem extends StatelessWidget {
  const _BossNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge = 0,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final int badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // SBOX BOSS: ô đang chọn nền vàng gold, icon / chữ xanh đen (như logo).
    final color = selected
        ? (SboxColors.isBoss ? SboxColors.brand800 : SboxColors.brand600)
        : (SboxColors.isBoss ? SboxColors.textSecondary : SboxColors.slate500);
    return Semantics(
      button: true,
      selected: selected,
      label: tr(label),
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: SboxSpace.xs, vertical: 6),
          decoration: selected
              ? BoxDecoration(
                  color: SboxColors.isBoss ? SboxColors.goldMain : SboxColors.brand600.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(SboxRadius.lg),
                )
              : null,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Badge(
              isLabelVisible: badge > 0,
              label: Text(badge > 99 ? '99+' : '$badge'),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(height: 2),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                tr(label),
                maxLines: 1,
                style: TextStyle(fontSize: 10, fontWeight: selected ? FontWeight.w600 : FontWeight.w400, color: color),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

Future<void> _confirmLogout(BuildContext context) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Đăng xuất')),
      content: Text(tr('Đăng xuất khỏi ${SboxAppVariant.productLine} trên máy này?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Đăng xuất'))),
      ],
    ),
  );
  if (ok == true && context.mounted) await context.read<AuthProvider>().logout();
}

class _BossMoreScreen extends StatefulWidget {
  const _BossMoreScreen();

  @override
  State<_BossMoreScreen> createState() => _BossMoreScreenState();
}

class _BossMoreScreenState extends State<_BossMoreScreen> {
  String _version = '';

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((info) {
      if (mounted) setState(() => _version = 'v${info.version} (${info.buildNumber})');
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final user = context.select<AuthProvider, ({String name, String email, String role})>((a) => (
          name: a.user?.fullName ?? '',
          email: a.user?.email ?? '',
          role: a.userRole,
        ));
    return ListView(
      padding: const EdgeInsets.all(SboxSpace.lg),
      children: [
        SboxCard(
          child: Row(children: [
            CircleAvatar(
              radius: 24,
              backgroundColor: SboxColors.brand600,
              child: Text(
                user.name.trim().isEmpty ? '?' : user.name.trim()[0].toUpperCase(),
                style: SboxType.titleStyle(SboxColors.gold),
              ),
            ),
            const SizedBox(width: SboxSpace.md),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(user.name, style: SboxType.titleSmStyle(), maxLines: 2, overflow: TextOverflow.ellipsis),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(user.email, style: SboxType.smallStyle(SboxColors.textMuted), maxLines: 1),
                ),
                const SizedBox(height: SboxSpace.xs),
                SboxStatusChip(label: trRole(_roleLabel(user.role)), tone: SboxTone.brand),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: SboxSpace.md),
        SboxCard(
          padding: EdgeInsets.zero,
          child: Column(children: [
            ListenableBuilder(
              listenable: BranchSession.instance,
              builder: (context, _) {
                final s = BranchSession.instance;
                if (!s.showSwitcher) return const SizedBox.shrink();
                return ListTile(
                  leading: const BossIconBadge(Icons.storefront_rounded, size: 36),
                  title: Text(tr('Chi nhánh đang xem')),
                  subtitle: Text(tr(s.currentLabel)),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => BranchViewStrip.pick(context),
                );
              },
            ),
            ListTile(
              leading: const BossIconBadge(Icons.settings_rounded, size: 36),
              title: Text(tr('Cài đặt')),
              subtitle: Text(tr('Hồ sơ, đổi mật khẩu, Face ID / vân tay, ngôn ngữ, thông báo')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsScreen(showAppBar: true)),
              ),
            ),
            ListTile(
              leading: const BossIconBadge(Icons.logout_rounded, size: 36, color: SboxColors.danger),
              title: Text(tr('Đăng xuất'), style: const TextStyle(color: SboxColors.dangerText)),
              onTap: () => _confirmLogout(context),
            ),
          ]),
        ),
        const SizedBox(height: SboxSpace.md),
        const SboxCard(padding: EdgeInsets.zero, child: CompanionAccountLinks()),
        const SizedBox(height: SboxSpace.lg),
        Center(
          child: Text('${SboxAppVariant.productLine} $_version'.trim(), style: SboxType.captionStyle()),
        ),
      ],
    );
  }
}

String _roleLabel(String role) => switch (role.trim().toLowerCase()) {
      'admin' || 'storeowner' => 'Chủ cửa hàng',
      'director' => 'Giám đốc',
      'manager' => 'Quản lý',
      _ => role,
    };

/// Tài khoản nhân viên / thu ngân đăng nhập nhầm vào SBOX BOSS.
class BossRoleBlockedScreen extends StatelessWidget {
  const BossRoleBlockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: SboxEmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'SBOX BOSS dành cho chủ cửa hàng',
          message: 'Tài khoản này không phải chủ / quản lý cửa hàng. '
              'Nhân viên dùng app SBOX POS hoặc SBOX Nhân Viên.',
          action: SboxButton(label: 'Đăng xuất', onPressed: () => context.read<AuthProvider>().logout()),
        ),
      ),
    );
  }
}
