import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../config/sbox_app_variant.dart';
import '../utils/screen_refresh_notifier.dart';
import '../services/api_service.dart';
import '../utils/notification_display_utils.dart';
import '../utils/notification_navigation.dart';
import '../utils/tray_notification_guard.dart';
import '../utils/pos_notify_focus.dart';

/// Service để hiển thị thông báo trên thanh notification của Android
class SystemNotificationService {
  static final SystemNotificationService _instance =
      SystemNotificationService._internal();
  factory SystemNotificationService() => _instance;
  SystemNotificationService._internal();

  final ApiService _apiService = ApiService();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int _notificationId = 0;

  /// Khởi tạo plugin - gọi 1 lần khi app start
  Future<void> initialize() async {
    if (_initialized) return;

    const androidSettings =
        AndroidInitializationSettings('@drawable/ic_stat_sbox');

    // iOS: do NOT request permissions here — FcmService.registerForCurrentUser()
    // calls FirebaseMessaging.requestPermission() which is the single iOS prompt.
    // Requesting again here causes a duplicate dialog.
    const darwinSettings = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
    );

    await _plugin.initialize(
      initSettings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    // Android 13+: FcmService hỏi một lần sau khi đăng nhập, không hỏi lúc vừa mở app.
    _initialized = true;
    debugPrint('🔔 SystemNotificationService initialized');
  }

  /// Xử lý khi người dùng bấm vào thông báo hệ thống
  void _onNotificationTap(NotificationResponse response) async {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) {
      navigateFromNotification(relatedEntityType: null);
      return;
    }

    debugPrint('🔔 System notification tapped, payload: $payload');

    // payload = "relatedEntityType|notificationRowId|highlightEntityId" (phần 3 tùy chọn)
    final parts = payload.split('|');
    final entityType = parts.isNotEmpty ? parts[0] : '';
    String? notificationRowId;
    String? highlightId;
    if (parts.length > 1 && parts[1].isNotEmpty) {
      notificationRowId = parts[1];
      highlightId = notificationRowId;
    }
    if (parts.length > 2 && parts[2].isNotEmpty) {
      highlightId = parts[2];
    }

    if (notificationRowId != null) {
      try {
        await _apiService.getStoredToken();
        final result =
            await _apiService.markNotificationAsRead(notificationRowId);
        debugPrint('🔔 Mark as read result: $result');
      } catch (e) {
        debugPrint('🔔 Error marking notification as read: $e');
      }
    }
    ScreenRefreshNotifier.refreshNotificationCount();

    String? part(int i) => parts.length > i && parts[i].isNotEmpty ? Uri.decodeComponent(parts[i]) : null;

    navigateFromNotification(
      relatedEntityType: entityType.isEmpty ? null : entityType,
      relatedEntityId: highlightId,
      title: part(3),
      categoryCode: part(4),
      actionUrl: part(5),
    );
  }

  /// Hiển thị thông báo trên thanh notification Android
  Future<void> show({
    required String title,
    required String body,
    String? categoryLabel,
    String? channelId,
    String? channelName,
    String? payload,
    bool quiet = false,
  }) async {
    if (!_initialized) await initialize();

    // Nội dung dài (liệt kê nhiều mặt hàng, món…) làm thông báo bung che màn hình → rút gọn.
    title = SboxAppVariant.rebrand(title);
    final clippedBody = PosNotifyFocus.clip(SboxAppVariant.rebrand(body), max: 200);

    String? trayId;
    if (payload != null && payload.contains('|')) {
      final parts = payload.split('|');
      if (parts.length > 1 && parts[1].isNotEmpty) trayId = parts[1];
      if (trayId != null && !TrayNotificationGuard.shouldShow(trayId)) {
        return;
      }
    }

    final androidId = trayId != null && trayId.isNotEmpty
        ? trayId.hashCode & 0x7fffffff
        : _notificationId++;

    final androidDetails = AndroidNotificationDetails(
      channelId ?? 'sbox_hrm_default',
      channelName ?? 'Thông báo chung',
      channelDescription: SboxAppVariant.rebrand('Thông báo từ SBOX HRM'),
      importance: quiet ? Importance.low : Importance.high,
      priority: quiet ? Priority.low : Priority.high,
      playSound: !quiet,
      enableVibration: !quiet,
      icon: '@drawable/ic_stat_sbox',
      tag: trayId,
      styleInformation: BigTextStyleInformation(
        clippedBody,
        contentTitle: title,
        summaryText: categoryLabel ?? SboxAppVariant.rebrand('SBOX HRM'),
      ),
      autoCancel: true, // Chỉ dismiss khi user tap vào
    );

    final darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: false,
      presentSound: !quiet,
    );

    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );

    await _plugin.show(
      androidId,
      title,
      clippedBody,
      details,
      payload: payload,
    );
  }

  /// payload: entityType|notificationRowId|highlightEntityId|title (phần 3–4 tùy chọn)
  /// "loại|mã thông báo|mã bản ghi|tiêu đề|nhóm|đường dẫn" — đủ như bấm từ danh sách thông báo
  /// (thiếu nhóm / đường dẫn thì cùng thông báo, bấm từ thanh thông báo đi chỗ khác).
  String _makePayload(
    String entityType, {
    String? notificationRowId,
    String? highlightEntityId,
    String? title,
    String? categoryCode,
    String? actionUrl,
  }) {
    String enc(String? v) => v == null || v.trim().isEmpty ? '' : Uri.encodeComponent(v.trim());
    final row = notificationRowId ?? '';
    final highlight = highlightEntityId == null || highlightEntityId == row ? '' : highlightEntityId;
    final parts = <String>[entityType, row, highlight, enc(title), enc(categoryCode), enc(actionUrl)];
    while (parts.length > 1 && parts.last.isEmpty) {
      parts.removeLast();
    }
    return parts.join('|');
  }

  /// Thông báo thiết bị kết nối/ngắt kết nối
  Future<void> showDeviceStatus({
    required String deviceName,
    required bool isOnline,
    String? notificationId,
  }) async {
    await show(
      title: isOnline ? 'Thiết bị kết nối' : 'Thiết bị ngắt kết nối',
      body: isOnline
          ? "Máy chấm công '$deviceName' đã kết nối"
          : "Máy chấm công '$deviceName' đã ngắt kết nối",
      channelId: 'sbox_hrm_device',
      channelName: 'Thiết bị',
      payload: _makePayload('Device', notificationRowId: notificationId),
    );
  }

  /// Thông báo chấm công — title = họ tên (iOS không cắt), body = giờ · chi nhánh/thiết bị
  Future<void> showAttendance({
    required String employeeName,
    required String time,
    required String deviceName,
    String? branchName,
    String? notificationId,
  }) async {
    final rawDetail = branchName != null && branchName.trim().isNotEmpty
        ? '$time - $deviceName tại ${branchName.trim()}'
        : '$time - $deviceName';
    await show(
      title: employeeName,
      body: compactAttendanceDetailForPush(rawDetail),
      categoryLabel: 'Chấm công',
      channelId: 'sbox_hrm_attendance',
      channelName: 'Chấm công',
      payload: _makePayload('Attendance', notificationRowId: notificationId),
    );
  }

  /// Xóa mọi thông báo trên khay của app (kể cả FCM đã hiện).
  Future<void> cancelAll() async {
    try {
      await _plugin.cancelAll();
    } catch (e) {
      debugPrint('cancelAll notifications failed: $e');
    }
  }

  /// Thông báo chung. [channelId]: kênh máy chủ chọn cho gói đẩy (đã tạo sẵn ở [FcmService]); [quiet]: đang giờ yên lặng.
  Future<void> showGeneral({
    required String title,
    required String message,
    String? categoryLabel,
    String? relatedEntityType,
    String? notificationId,
    String? relatedEntityId,
    String? categoryCode,
    String? actionUrl,
    String? channelId,
    bool quiet = false,
  }) async {
    await show(
      title: title,
      body: message,
      categoryLabel: categoryLabel,
      channelId: channelId ?? 'sbox_hrm_general',
      channelName: 'Thông báo chung',
      quiet: quiet,
      payload: _makePayload(
        relatedEntityType ?? 'Notification',
        notificationRowId: notificationId,
        highlightEntityId: relatedEntityId,
        title: title,
        categoryCode: categoryCode,
        actionUrl: actionUrl,
      ),
    );
  }
}
