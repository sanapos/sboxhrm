import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../config/sbox_app_variant.dart';
import '../firebase_options.dart';
import '../utils/screen_refresh_notifier.dart';
import '../utils/notification_display_utils.dart';
import '../utils/notification_navigation.dart';
import '../utils/pending_notification_launch.dart';
import '../utils/tray_notification_guard.dart';
import '../widgets/device_sync_progress_overlay.dart'
    show DeviceSyncProgressManager;
import 'api_service.dart';
import 'app_permission_service.dart';
import 'fcm_register_guard.dart';
import 'system_notification_service.dart';
import '../utils/pos_notify_focus.dart';

/// Background message handler. Must be a top-level function.
/// On iOS, this handler is only called for DATA-ONLY messages (no `notification` field).
/// Notification messages (with title+body) are shown by the OS automatically — no
/// action needed here. On Android both types invoke this handler.
@pragma('vm:entry-point')
Future<void> _firebaseBgHandler(RemoteMessage message) async {
  // Guard: Firebase may already be initialized in this isolate.
  if (Firebase.apps.isEmpty) await _initFirebase();
  if (kDebugMode) debugPrint('FCM bg: ${message.messageId} ${message.notification?.title}');
}

/// App BOSS / Nhân Viên: lấy cấu hình native do google-services.json sinh ra (đúng mã app của gói);
/// DefaultFirebaseOptions là mã app HRM — dùng cho gói khác sẽ khởi tạo nhầm app.
Future<void> _initFirebase() => (SboxAppVariant.staffApp || SboxAppVariant.bossApp) && !kIsWeb
    ? Firebase.initializeApp()
    : Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

class FcmService {
  FcmService._();
  static final FcmService instance = FcmService._();

  /// Id kênh giữ nguyên ở mọi app: máy chủ gửi kèm id kênh (attendance_default / _urgent / _quiet).
  static const String _channelId = 'attendance_default';

  /// Tên kênh hiện trong Cài đặt Android › Thông báo của app — đặt theo app (trước đây app nào cũng «Chấm công…»).
  static String get _channelName {
    if (SboxAppVariant.bossApp) return 'Cửa hàng';
    if (SboxAppVariant.staffApp) return 'Thông báo nhân viên';
    if (SboxAppVariant.standalonePos) return 'Bán hàng';
    return 'Thông báo chung';
  }

  static String get _channelDesc {
    if (SboxAppVariant.bossApp) return 'Đơn bán, cảnh báo, việc cần duyệt của cửa hàng';
    if (SboxAppVariant.staffApp) return 'Lịch làm, chấm công, lương, công việc, gọi món';
    if (SboxAppVariant.standalonePos) return 'Đơn QR, món đã xong, khách gọi, đơn bán';
    return 'Chấm công và thông báo từ hệ thống';
  }

  /// App gửi kèm token (máy chủ chọn MỘT app nhận mỗi thông báo khi một máy cài nhiều app SBOX).
  static String get appCode {
    if (SboxAppVariant.kitchenApp) return 'kds';
    if (SboxAppVariant.bossApp) return 'boss';
    if (SboxAppVariant.staffApp) return 'staff';
    if (SboxAppVariant.standalonePos) return 'pos';
    return 'hrm';
  }
  static const String _tokenStorageKey = 'fcm_token_registered';

  /// Công tắc riêng máy (SBOX POS): nhận thông báo đẩy FCM ở app bán hàng hay không.
  static const String devicePushPrefKey = 'pos_device_push_enabled_v1';

  /// App có công tắc «nhận thông báo đẩy trên máy này» (mặc định tắt): SBOX POS.
  /// Thông báo của cửa hàng đã về SBOX Nhân Viên / SBOX BOSS; máy bán hàng đang mở vẫn nhận
  /// trong app qua SignalR. SBOX KDS không đăng ký FCM.
  static bool get hasDevicePushSwitch => SboxAppVariant.standalonePos && !SboxAppVariant.kitchenApp;

  /// App này có đăng ký FCM không (KDS: không; POS: theo công tắc máy, mặc định tắt; app khác: có).
  static Future<bool> devicePushEnabled() async {
    if (SboxAppVariant.kitchenApp) return false;
    if (!hasDevicePushSwitch) return true;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(devicePushPrefKey) ?? false;
  }

  /// Bật / tắt thông báo đẩy trên máy này (POS). Tắt: gỡ token trên máy chủ để thông báo về app khác.
  Future<void> setDevicePushEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(devicePushPrefKey, enabled);
    if (enabled) {
      await registerForCurrentUser();
    } else {
      await _dropRegisteredToken();
    }
  }

  /// Máy từng đăng ký token (bản cũ chưa có công tắc) mà nay tắt: gỡ trên máy chủ + hủy token Firebase.
  /// Máy chủ chọn một app mỗi máy theo loại thông báo → bỏ token POS là bản đẩy về Nhân Viên / BOSS.
  Future<void> _dropRegisteredToken() async {
    final prefs = await SharedPreferences.getInstance();
    if ((prefs.getString(_tokenStorageKey) ?? '').isEmpty) return;
    if (!_initialized) await initialize();
    if (!_initialized) return;
    await unregisterForLogout();
  }

  final FlutterLocalNotificationsPlugin _localPlugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  Future<void>? _initializing;

  /// Call ONCE at app startup (before runApp). Safe to await; failures are swallowed
  /// so the app still launches when Firebase is misconfigured.
  ///
  /// Lúc mở app có hai nơi cùng gọi (sau khung hình đầu và sau khi khôi phục phiên đăng nhập): dùng chung một lượt. Trước đây
  /// cả hai cùng chạy, bộ nghe đăng ký hai lần nên bấm một thông báo mở hai màn chồng nhau.
  Future<void> initialize() =>
      _initializing ??= _initialize().whenComplete(() {
        if (!_initialized) _initializing = null; // hỏng thì lần sau thử lại
      });

  Future<void> _initialize() async {
    if (_initialized) return;
    // Windows / macOS / Linux: không có Firebase Messaging — bỏ qua (trước đây thử khởi tạo Firebase rồi văng lỗi).
    if (!(Platform.isAndroid || Platform.isIOS)) {
      _initialized = true;
      return;
    }
    // SBOX KDS: mã ứng dụng chưa có trong Firebase; nhận thông báo qua SignalR khi mở app.
    // SBOX BOSS / Nhân Viên: bản build thiếu cấu hình Firebase thì lỗi bị bắt dưới đây,
    // _initialized = false, app vẫn nhận thông báo qua SignalR khi đang mở.
    if (SboxAppVariant.kitchenApp) return;
    try {
      // Guard against duplicate init: on iOS, FirebaseApp.configure() is called
      // natively in AppDelegate.swift before Dart runs, so Firebase.apps is already
      // populated. On Android (or if not yet initialized), initialize now.
      if (Firebase.apps.isEmpty) await _initFirebase();
      FirebaseMessaging.onBackgroundMessage(_firebaseBgHandler);

      // Local notification channel for foreground messages on Android.
      const androidInit = AndroidInitializationSettings('@drawable/ic_stat_sbox');
      const iosInit = DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      );
      await _localPlugin.initialize(
        const InitializationSettings(android: androidInit, iOS: iosInit),
      );
      final androidImpl = _localPlugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await androidImpl?.createNotificationChannel(AndroidNotificationChannel(
        _channelId,
        _channelName,
        description: _channelDesc,
        importance: Importance.high,
      ));
      // Server chọn kênh theo mức độ: khẩn (cần duyệt / cảnh báo) và yên lặng (giờ nghỉ — không chuông).
      await androidImpl?.createNotificationChannel(const AndroidNotificationChannel(
        'attendance_urgent',
        'Thông báo khẩn',
        description: 'Cần duyệt, cảnh báo — luôn đổ chuông',
        importance: Importance.max,
      ));
      await androidImpl?.createNotificationChannel(const AndroidNotificationChannel(
        'attendance_quiet',
        'Thông báo yên lặng',
        description: 'Nhận trong giờ yên lặng — không chuông, không rung',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
      ));

      // Foreground iOS presentation: tắt vì SignalR đã hiển thị in-app khi
      // app đang mở; nếu để alert=true sẽ trùng 2 thông báo trên iOS.
      await FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(
        alert: false, badge: true, sound: false,
      );

      // Listeners
      FirebaseMessaging.onMessage.listen(_onForegroundMessage);
      FirebaseMessaging.onMessageOpenedApp.listen(_onMessageOpenedApp);
      // Cold start: queue navigation until MainLayout + auth are ready.
      FirebaseMessaging.instance.getInitialMessage().then((msg) {
        if (msg != null) _queueNotificationLaunch(msg);
      });
      FirebaseMessaging.instance.onTokenRefresh.listen((t) {
        if (kDebugMode) debugPrint('FCM token refreshed');
        _registerToken(t).catchError((e) =>
            debugPrint('FCM token refresh registration failed: $e'));
      });

      _initialized = true;
    } catch (e, st) {
      debugPrint('FcmService.initialize failed: $e\n$st');
    }
  }

  /// Call after successful login. Requests permission, gets token, posts to backend.
  /// Safe to call multiple times (backend upserts). Tolerant to Firebase being uninitialized.
  Future<void> registerForCurrentUser() async {
    if (SboxAppVariant.kitchenApp) return;
    if (!await devicePushEnabled()) {
      await _dropRegisteredToken();
      return;
    }
    if (!_initialized) await initialize();
    if (!_initialized) return;
    try {
      final settings = await AppPermissionService.claimNotificationPrompt()
          ? await FirebaseMessaging.instance.requestPermission(alert: true, badge: true, sound: true)
          : await FirebaseMessaging.instance.getNotificationSettings();
      if (settings.authorizationStatus == AuthorizationStatus.denied) return;

      // iOS: APNs token must exist before getToken() on cold start.
      // registerForRemoteNotifications() is called natively in AppDelegate, but
      // the OS may still take a few seconds to deliver the token.
      if (Platform.isIOS) {
        String? apnsToken;
        for (int i = 0; i < 30; i++) {
          apnsToken = await FirebaseMessaging.instance.getAPNSToken();
          if (apnsToken != null && apnsToken.isNotEmpty) break;
          await Future.delayed(const Duration(seconds: 1));
        }
        if (apnsToken == null || apnsToken.isEmpty) {
          // Check if iOS reported a native APNs registration error
          String? nativeError;
          try {
            const ch = MethodChannel('flutter/shared_preferences');
            final map = await ch.invokeMethod<Map>('getAll');
            nativeError = map?['flutter.apns_registration_error'] as String?;
          } catch (_) {}
          if (nativeError != null) {
            debugPrint('FCM: APNs registration error: $nativeError');
            return;
          }
          // Try getToken() directly — Firebase may have captured APNs internally
          try {
            final fallbackToken = await FirebaseMessaging.instance
                .getToken()
                .timeout(const Duration(seconds: 10));
            if (fallbackToken != null && fallbackToken.isNotEmpty) {
              await _registerToken(fallbackToken);
            }
          } catch (_) {}
          return;
        }
      }

      try {
        final token = await FirebaseMessaging.instance
            .getToken()
            .timeout(const Duration(seconds: 15));
        if (token != null && token.isNotEmpty) await _registerToken(token);
      } catch (e) {
        debugPrint('FCM getToken threw: $e');
      }
    } catch (e) {
      debugPrint('FcmService.registerForCurrentUser failed: $e');
    }
  }

  /// Gọi khi đăng xuất (kể cả phiên hết hạn) và trước khi đăng nhập tài khoản khác:
  /// gỡ token trên server (không cần access token) rồi hủy token ở Firebase,
  /// để thông báo của người cũ không còn đổ về máy này.
  Future<void> unregisterForLogout() async {
    if (!_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    try {
      final current = await FirebaseMessaging.instance.getToken().timeout(const Duration(seconds: 5));
      final tokens = {
        if (current != null && current.isNotEmpty) current,
        if ((prefs.getString(_tokenStorageKey) ?? '').isNotEmpty) prefs.getString(_tokenStorageKey)!,
      };
      final accessToken = prefs.getString('access_token');
      for (final token in tokens) {
        final url = Uri.parse(
          '${ApiService.baseUrl}/api/notifications/device-token?token=${Uri.encodeQueryComponent(token)}',
        );
        await http.delete(url, headers: {
          if (accessToken != null && accessToken.isNotEmpty) 'Authorization': 'Bearer $accessToken',
        }).timeout(const Duration(seconds: 5)).catchError((e) {
          debugPrint('FCM unregister request failed: $e');
          return http.Response('', 0);
        });
      }
    } catch (e) {
      debugPrint('FcmService.unregisterForLogout failed: $e');
    }
    try {
      // Hủy hẳn token: nếu server còn sót bản ghi, lần gửi sau Firebase báo Unregistered và tự tắt.
      // Lần đăng nhập sau máy nhận token mới.
      await FirebaseMessaging.instance.deleteToken().timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('FCM deleteToken failed: $e');
    }
    await prefs.remove(_tokenStorageKey);
  }

  Future<void> _registerToken(String token) async {
    // Token đổi (onTokenRefresh) trên máy POS đã tắt đẩy: không đăng ký lại.
    if (!await devicePushEnabled()) return;
    final prefs = await SharedPreferences.getInstance();
    final accessToken = fcmRegisterAccessToken(prefs);
    if (accessToken == null) {
      debugPrint('FCM register skipped: not logged in / đang đăng nhập thay');
      return;
    }
    final platform = Platform.isIOS ? 'ios' : 'android';
    final deviceKey = prefs.getString('sbox_access_device_key');
    final body = jsonEncode({
      'token': token,
      'platform': platform,
      'app': appCode,
      if (deviceKey != null && deviceKey.isNotEmpty) 'deviceKey': deviceKey,
    });
    final url = Uri.parse('${ApiService.baseUrl}/api/notifications/device-token');
    final res = await http.post(url, headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $accessToken',
    }, body: body).timeout(const Duration(seconds: 8));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      await prefs.setString(_tokenStorageKey, token);
      if (kDebugMode) debugPrint('FCM token registered ✓');
    } else {
      debugPrint('FCM register failed: ${res.statusCode} ${res.body}');
    }
  }

  void _onForegroundMessage(RemoteMessage msg) {
    // App đang mở: SignalR (`_handleNewNotification` trong main_layout.dart) hiển thị
    // thông báo; FCM ở đây chỉ là dự phòng. Trước đây bỏ hẳn → khi SignalR rớt / kết nối
    // «chết» sau đổi mạng, người dùng không thấy gì dù server đã gửi FCM.
    final notification = msg.notification;
    if (notification == null) return; // badge_sync / data-only
    final data = msg.data.map((k, v) => MapEntry(k, v.toString()));
    final notificationId = data['notificationId'];
    unawaited(Future<void>.delayed(const Duration(seconds: 3), () async {
      if (TrayNotificationGuard.deliveredViaSignalR(notificationId)) {
        if (kDebugMode) {
          debugPrint('FCM fg (đã có qua SignalR): ${notification.title}');
        }
        return;
      }
      final entityLower = (data['relatedEntityType'] ?? '').toLowerCase();
      final isAttendance = entityLower == 'attendance' ||
          (data['categoryCode'] ?? '').toLowerCase() == 'attendance';
      if (isAttendance &&
          DeviceSyncProgressManager.shouldSuppressAttendanceNotifications) {
        return;
      }
      // Đang ở màn thu ngân: chỉ thông báo liên quan bán hàng mới hiện.
      if (PosNotifyFocus.active &&
          !PosNotifyFocus.isRelevant(
              relatedEntityType: data['relatedEntityType'], categoryCode: data['categoryCode'])) {
        return;
      }
      if (kDebugMode) {
        debugPrint('FCM fg fallback (SignalR không tới): ${notification.title}');
      }
      await SystemNotificationService().showGeneral(
        title: notification.title ?? data['displayTitle'] ?? 'Thông báo',
        message: notification.body ?? data['displayBody'] ?? '',
        categoryLabel: data['categoryLabel'],
        relatedEntityType: _relatedEntityTypeOf(data),
        notificationId: notificationId,
        relatedEntityId: data['relatedEntityId'],
        categoryCode: data['categoryCode'],
        actionUrl: data['actionUrl'],
        channelId: notification.android?.channelId,
        // Giờ yên lặng: máy chủ gửi gói không có chuông.
        quiet: notification.android?.channelId == 'attendance_quiet' ||
            (notification.apple != null && notification.apple!.sound == null),
      );
      ScreenRefreshNotifier.refreshNotificationCount();
    }));
  }

  /// User tapped FCM system notification while app was in background or
  /// terminated. Route to the right screen + refresh notification badge so
  /// the target screen does not show stale/empty data.
  void _onMessageOpenedApp(RemoteMessage msg) {
    _queueNotificationLaunch(msg);
  }

  void _queueNotificationLaunch(RemoteMessage msg) {
    try {
      final raw = msg.data;
      final data = raw.map((k, v) => MapEntry(k, v.toString()));
      final entityType = resolveEntityTypeForNotification(
        relatedEntityType: _relatedEntityTypeOf(data),
        categoryCode: data['categoryCode'],
        actionUrl: data['actionUrl'],
        title: msg.notification?.title ?? data['title'],
      );
      final notificationRowId = data['notificationId'];
      final highlightId =
          data['relatedEntityId']?.isNotEmpty == true
              ? data['relatedEntityId']
              : notificationRowId;
      final display = resolveNotificationDisplay({
        ...data,
        if (msg.notification?.title != null) 'title': msg.notification!.title,
        if (msg.notification?.body != null) 'message': msg.notification!.body,
      });
      final title = display.title;
      final actionUrl = data['actionUrl'] ?? '';
      final adminPortalMode = actionUrl.startsWith('/admin') ||
          _isAdminPortalEntity(entityType);
      if (kDebugMode) {
        debugPrint(
            'FCM tap → entity=$entityType row=$notificationRowId highlight=$highlightId admin=$adminPortalMode');
      }

      final isNew = PendingNotificationLaunch.store(
        relatedEntityType: entityType,
        notificationRowId: notificationRowId,
        highlightEntityId: highlightId,
        title: title,
        categoryCode: data['categoryCode'],
        actionUrl: data['actionUrl'],
      );
      if (isNew && !PendingNotificationLaunch.tryConsume(adminPortalMode: adminPortalMode)) {
        PendingNotificationLaunch.scheduleConsume(adminPortalMode: adminPortalMode);
      }
      ScreenRefreshNotifier.refreshNotificationCount();
    } catch (e) {
      debugPrint('FcmService._queueNotificationLaunch failed: $e');
    }
  }

  /// Push «Máy bán hàng xin duyệt» gửi thẳng (không có dòng thông báo) chỉ mang `type` — đổi thành loại để
  /// app BOSS mở đúng tab «Cần duyệt» khi bấm.
  static String? _relatedEntityTypeOf(Map<String, String> data) {
    final t = data['relatedEntityType'];
    if (t != null && t.isNotEmpty) return t;
    return data['type'] == 'pos_remote_approval' ? 'PosRemoteApproval' : t;
  }

  static bool _isAdminPortalEntity(String? entityType) {
    switch (entityType?.trim().toLowerCase()) {
      case 'store':
      case 'renewal':
      case 'licensekey':
      case 'license':
      case 'agent':
        return true;
      default:
        return false;
    }
  }

}
