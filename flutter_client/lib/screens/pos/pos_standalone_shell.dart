import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../config/sbox_app_variant.dart';
import '../../l10n/app_tr.dart';
import '../../models/hrm.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/mobile_bottom_nav_prefs.dart';
import '../../services/pos_print_agent_service.dart';
import 'pos_store_printers_screen.dart';
import '../../services/signalr_service.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/notification_display_utils.dart';
import '../../services/api_service.dart';
import '../../utils/notification_navigation.dart';
import '../../utils/notification_open_screens.dart';
import '../../utils/pending_notification_launch.dart';
import '../../utils/pos_notify_focus.dart';
import '../../utils/pos_payment_gateway_listener.dart';
import '../../utils/pos_print_agent_settings.dart';
import '../../utils/pos_print_orchestrator.dart';
import '../../utils/pos_qr_order_voice.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../utils/screen_refresh_notifier.dart';
import '../../utils/tray_notification_guard.dart';
import 'pos_kds_screen.dart';
import 'pos_mobile_hub_screen.dart';
import '../../utils/pos_printer_auto_detect.dart';

/// Shell POS độc lập (Play / flavor `pos`): quyền fail-open, SignalR + in,
/// không mở [MainLayout]. SBOX POS dùng [MainLayout], xem [SboxAppVariant.posUsesMainLayout].
/// App SBOX KDS ([SboxAppVariant.kitchenApp]): chỉ màn hình bếp, không Agent in / cổng thanh toán.
/// [kitchenMode]: tài khoản vai Bếp / Bar đăng nhập app POS / Nhân Viên — cùng chế độ màn bếp như app KDS.
class PosStandaloneShell extends StatefulWidget {
  const PosStandaloneShell({super.key, this.kitchenMode = false});

  final bool kitchenMode;

  @override
  State<PosStandaloneShell> createState() => _PosStandaloneShellState();
}

class _PosStandaloneShellState extends State<PosStandaloneShell>
    with WidgetsBindingObserver {
  bool _ready = false;
  final _signalR = SignalRService();
  StreamSubscription? _notificationSub;
  bool _connectingSignalR = false;

  /// Chỉ màn bếp: app SBOX KDS hoặc tài khoản vai Bếp.
  bool get _kitchen => SboxAppVariant.kitchenApp || widget.kitchenMode;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    notificationShellHandler = _openFromNotification;
    PendingNotificationLaunch.scheduleConsume();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    if (notificationShellHandler == _openFromNotification) notificationShellHandler = null;
    WidgetsBinding.instance.removeObserver(this);
    _notificationSub?.cancel();
    unawaited(_signalR.disconnect());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    unawaited(_connectSignalR(forceAgent: true));
  }

  Future<void> _bootstrap() async {
    final auth = context.read<AuthProvider>();
    final perm = context.read<PermissionProvider>();
    perm.ensurePosSellDefaults();
    auth.ensurePosPackageDefaults();
    if (mounted) setState(() => _ready = true);

    unawaited(
      MobileBottomNavPrefs.loadAll().timeout(const Duration(seconds: 4)),
    );
    unawaited(_loadPermissionsInBackground(auth, perm));
    unawaited(_connectSignalR());
  }

  Future<void> _loadPermissionsInBackground(
    AuthProvider auth,
    PermissionProvider perm,
  ) async {
    try {
      await perm
          .loadPermissions(
            role: auth.user?.role,
            freshSession: true,
            cacheKey: auth.user == null ? null : '${auth.user!.id}:${auth.user!.storeId ?? ''}',
          )
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      debugPrint('⚠️ PosStandaloneShell permissions: $e');
    } finally {
      // Tải được quyền thì giữ đúng quyền máy chủ; chỉ mở mặc định khi không tải được.
      if (!perm.isLoaded) perm.ensurePosSellDefaults();
      auth.ensurePosPackageDefaults();
      debugPrint(
        '✅ PosStandaloneShell perms role=${auth.user?.role} '
        'loaded=${perm.isLoaded} canPay=${perm.canPosPay()}',
      );
    }
  }

  Future<void> _connectSignalR({bool forceAgent = false}) async {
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
        PosPrintAgentSettings.activeStoreId = storeId;
        // Máy Sunmi / máy in USB cắm vào → tự cài máy hóa đơn / máy tem.
        unawaited(PosPrinterAutoDetect.instance.start());
        await _signalR.joinStoreGroup(storeId);
        await PosPrintOrchestrator.instance.ensureListening();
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
    } catch (e) {
      debugPrint('⚠️ PosStandaloneShell SignalR: $e');
    } finally {
      _connectingSignalR = false;
    }
  }

  /// Bấm thông báo (popup, thanh thông báo, đẩy điện thoại): không có MainLayout nên shell tự mở màn.
  // «Món đã xong» / «Gửi thu ngân» / khách QR gọi: hub POS tự chuyển sang tab Bán và mở đúng bàn.
  bool _openFromNotification(String? entityKey, String? relatedEntityId, {DateTime? day}) =>
      mounted &&
      openNotificationInShell(context, entityKey, relatedEntityId,
          openPosSell: SboxAppVariant.kitchenApp ? null : () {});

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
    TrayNotificationGuard.markSignalRDelivered(data['id']?.toString());
    try {
      // Màn bếp / đang ở màn thu ngân: chỉ thông báo liên quan bán hàng mới hiện, loại khác xem ở chuông.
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
        onTap: () => _openTapped(data, display.title),
      );
      ScreenRefreshNotifier.refreshNotificationCount();
    } catch (e) {
      debugPrint('⚠️ PosStandaloneShell notification: $e');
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
                tr(_kitchen ? 'Đang mở màn hình bếp…' : 'Đang mở bán hàng…'),
                style: const TextStyle(
                  fontSize: 13,
                  color: PosTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return NotificationOverlay(
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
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
        child: _kitchen
            ? const PosKdsScreen()
            : const PosMobileHubScreen(
                initialTab: 2,
                restoreLastTab: false,
              ),
      ),
    );
  }
}
