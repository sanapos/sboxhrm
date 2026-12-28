import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:signalr_netcore/signalr_client.dart';
import '../models/attendance.dart';
import '../utils/screen_refresh_notifier.dart';
import 'api_service.dart';
import 'branch_session.dart';

/// Device status notification model
class DeviceStatusNotification {
  final String deviceId;
  final String serialNumber;
  final String deviceName;
  final String? location;
  final String status;
  final String eventType;
  final DateTime timestamp;
  final String message;

  DeviceStatusNotification({
    required this.deviceId,
    required this.serialNumber,
    required this.deviceName,
    this.location,
    required this.status,
    required this.eventType,
    required this.timestamp,
    required this.message,
  });

  factory DeviceStatusNotification.fromJson(Map<String, dynamic> json) {
    // Support both camelCase and PascalCase (SignalR may send either)
    V? get<V>(String camelKey) {
      final v = json[camelKey];
      if (v != null) return v as V;
      final pascalKey = camelKey[0].toUpperCase() + camelKey.substring(1);
      return json[pascalKey] as V?;
    }

    return DeviceStatusNotification(
      deviceId: get('deviceId') ?? '',
      serialNumber: get('serialNumber') ?? '',
      deviceName: get('deviceName') ?? '',
      location: get('location'),
      status: get('status') ?? '',
      eventType: get('eventType') ?? '',
      timestamp: _parseTimestamp(get('timestamp')),
      message: get('message') ?? '',
    );
  }

  /// Parse timestamp từ server (UTC) và chuyển sang local time
  static DateTime _parseTimestamp(dynamic value) {
    if (value == null) return DateTime.now();
    final strValue = value.toString();
    // Server có thể gửi UTC không có Z suffix, thêm Z để parse đúng rồi chuyển local
    final parsed = DateTime.tryParse(strValue.endsWith('Z') ? strValue : '${strValue}Z');
    return parsed?.toLocal() ?? DateTime.now();
  }

  bool get isOnline => status == 'Online';
  bool get isOffline => status == 'Offline';
  bool get isPending => status == 'Pending';
}

/// Service for real-time notifications via SignalR
class SignalRService {
  static final SignalRService _instance = SignalRService._internal();
  factory SignalRService() => _instance;
  SignalRService._internal();

  HubConnection? _hubConnection;
  bool _isConnected = false;
  bool _isReconnecting = false;
  /// Đã ngắt chủ động (đăng xuất / thoát): không tự kết nối lại nữa.
  bool _stopped = false;
  int _reconnectAttempt = 0;
  String? _lastConnectionError;
  Completer<void>? _connectCompleter; // Mutex for concurrent connect calls
  
  // Track connection params for auto-reconnect
  String? _lastBaseUrl;
  String? _lastAccessToken;
  Future<String?> Function()? _tokenFactory;
  
  // Track joined groups for auto-rejoin on reconnect
  String? _currentStoreId;
  String? _currentUserId;
  final Set<String> _currentDeviceIds = {};
  bool _printAgentJoined = false;
  
  // Stream controllers for broadcasting events
  final _attendanceController = StreamController<Attendance>.broadcast();
  final _notificationController = StreamController<Map<String, dynamic>>.broadcast();
  final _deviceStatusController = StreamController<DeviceStatusNotification>.broadcast();
  final _connectionStateController = StreamController<bool>.broadcast();
  final _connectionRestoredController = StreamController<void>.broadcast();
  final _communicationController = StreamController<Map<String, dynamic>>.broadcast();
  final _commFeedController = StreamController<Map<String, dynamic>>.broadcast();
  final _notificationReadController = StreamController<Map<String, dynamic>>.broadcast();
  final _notificationDeletedController = StreamController<Map<String, dynamic>>.broadcast();
  final _printJobNewController = StreamController<Map<String, dynamic>>.broadcast();
  final _printAgentHeartbeatController =
      StreamController<Map<String, dynamic>>.broadcast();
  final _printJobStatusController = StreamController<Map<String, dynamic>>.broadcast();
  final _printerStatusController = StreamController<Map<String, dynamic>>.broadcast();
  final _posFloorChangedController = StreamController<Map<String, dynamic>>.broadcast();
  final _posRemoteApprovalController = StreamController<Map<String, dynamic>>.broadcast();

  // Recent notification IDs for deduplication (id -> arrival time).
  // Drops duplicate NewNotification events delivered within [_dedupWindow].
  final Map<String, DateTime> _recentNotificationIds = <String, DateTime>{};
  static const Duration _dedupWindow = Duration(minutes: 2);

  /// Stream of new attendance notifications
  Stream<Attendance> get onNewAttendance => _attendanceController.stream;

  /// Stream of general notifications (deduplicated by id within a 2-minute window)
  Stream<Map<String, dynamic>> get onNewNotification => _notificationController.stream;

  /// Stream of read-status updates broadcast from the server
  /// (so other devices/tabs of the same user can sync the read state).
  Stream<Map<String, dynamic>> get onNotificationRead => _notificationReadController.stream;

  /// Thông báo bị xóa hoặc bị người gửi thu hồi {id, all}; id null = tải lại cả danh sách.
  Stream<Map<String, dynamic>> get onNotificationDeleted => _notificationDeletedController.stream;
  
  /// Stream of device status change notifications
  Stream<DeviceStatusNotification> get onDeviceStatusChanged => _deviceStatusController.stream;
  
  /// Stream of connection state changes (true = connected, false = disconnected)
  Stream<bool> get onConnectionStateChanged => _connectionStateController.stream;

  /// Nối lại được sau khi rớt: sự kiện phát trong lúc rớt không tới nữa, màn đang mở phải tự hỏi lại máy chủ.
  Stream<void> get onConnectionRestored => _connectionRestoredController.stream;
  bool _dropped = false;

  void _emitConnection(bool connected) {
    _connectionStateController.add(connected);
    if (!connected) {
      _dropped = true;
    } else if (_dropped) {
      _dropped = false;
      ScreenRefreshNotifier.refreshNotificationCount();
      ScreenRefreshNotifier.schedulePunchDashboardRefresh();
      BranchSession.instance.retryNow();
      _connectionRestoredController.add(null);
    }
  }

  /// Stream of communication events (created, published, comment, reaction)
  Stream<Map<String, dynamic>> get onCommunicationEvent => _communicationController.stream;

  /// Truyền thông v2: bài / bình luận / cảm xúc thay đổi ({event: post|comment|reaction, ...}).
  Stream<Map<String, dynamic>> get onCommFeedEvent => _commFeedController.stream;

  /// POS print cloud: job mới trong hàng đợi
  Stream<Map<String, dynamic>> get onPrintJobNew => _printJobNewController.stream;
  Stream<Map<String, dynamic>> get onPrintAgentHeartbeat =>
      _printAgentHeartbeatController.stream;

  /// POS print cloud: trạng thái job thay đổi
  Stream<Map<String, dynamic>> get onPrintJobStatusChanged =>
      _printJobStatusController.stream;

  /// POS print cloud: trạng thái máy in thay đổi
  Stream<Map<String, dynamic>> get onPrinterStatusChanged =>
      _printerStatusController.stream;

  /// POS sơ đồ / draft bàn — mở/đóng/chuyển/TT/báo bếp…
  Stream<Map<String, dynamic>> get onPosFloorChanged =>
      _posFloorChangedController.stream;

  /// Duyệt từ xa đổi trạng thái {id, status} — máy POS đang chờ nhận kết quả ngay, BOSS tải lại «Cần duyệt».
  Stream<Map<String, dynamic>> get onPosRemoteApprovalChanged =>
      _posRemoteApprovalController.stream;
  
  /// Whether the connection is active
  bool get isConnected => _isConnected;
  
  /// Last connection error message (for debugging)
  String? get lastError => _lastConnectionError;

  /// Connect to the SignalR hub
  /// [tokenFactory] is called to get a fresh token on each (re)connection
  Future<void> connect([String? baseUrl, String? accessToken, Future<String?> Function()? tokenFactory]) async {
    _stopped = false;
    // Prevent concurrent connect calls (token race condition)
    if (_connectCompleter != null && !_connectCompleter!.isCompleted) {
      debugPrint('📡 Connect already in progress, waiting...');
      await _connectCompleter!.future;
      return;
    }
    _connectCompleter = Completer<void>();

    // If already connected but need to reconnect with token
    if (_isConnected && accessToken != null && _hubConnection != null) {
      debugPrint('📡 SignalR already connected, reconnecting with auth token...');
      await disconnect();
      // disconnect() bật _stopped để hủy vòng nối lại — nhưng đây là nối lại có chủ ý. Không bỏ cờ thì lần mất
      // mạng sau (quá ~42 giây tự nối lại của thư viện) _scheduleReconnect thoát ngay: mất realtime tới khi mở lại app.
      _stopped = false;
    }
    
    if (_isConnected) {
      debugPrint('📡 SignalR already connected');
      _connectCompleter!.complete();
      return;
    }

    // Save connection params for auto-reconnect
    if (baseUrl != null) _lastBaseUrl = baseUrl;
    if (accessToken != null) _lastAccessToken = accessToken;
    if (tokenFactory != null) _tokenFactory = tokenFactory;

    try {
      // Get fresh token via factory if available
      String? token = _lastAccessToken;
      if (_tokenFactory != null) {
        token = await _tokenFactory!();
        _lastAccessToken = token;
      }
      
      final url = _lastBaseUrl ?? ApiService.baseUrl;
      final hubUrl = '$url/hubs/attendance';
      debugPrint('📡 Connecting to SignalR hub: $hubUrl (auth: ${token != null ? "yes" : "no"})');

      // Mặc định thư viện 2 giây cho negotiate — Wi-Fi yếu / 4G là rớt realtime liên tục.
      final options = HttpConnectionOptions(
        requestTimeout: 15000,
        accessTokenFactory: token != null
            ? () async {
                // Use token factory to get fresh token on each reconnect
                if (_tokenFactory != null) {
                  final freshToken = await _tokenFactory!();
                  if (freshToken != null) {
                    _lastAccessToken = freshToken;
                    return freshToken;
                  }
                }
                return _lastAccessToken ?? token!;
              }
            : null,
      );

      final hub = HubConnectionBuilder()
          .withUrl(hubUrl, options: options)
          .withAutomaticReconnect()
          .build();
      // Hub cũ có thể còn trong vòng tự nối lại của thư viện — không dừng thì nó nối lại được và sống
      // song song (thêm 1 websocket + handler trùng) mỗi lần mở lại app khi mạng chập chờn.
      final oldHub = _hubConnection;
      _hubConnection = hub;
      if (oldHub != null && !identical(oldHub, hub)) {
        unawaited(oldHub.stop().catchError((_) {}));
      }
      // Sự kiện trạng thái của kết nối CŨ (đã thay bằng kết nối mới) không được đè trạng thái kết nối hiện tại.
      bool stale() => !identical(_hubConnection, hub);

      // Register event handlers
      _hubConnection!.on('NewAttendance', _handleNewAttendance);
      _hubConnection!.on('NewNotification', _handleNewNotification);
      _hubConnection!.on('NotificationRead', _handleNotificationRead);
      _hubConnection!.on('NotificationUnread', (args) {
        try {
          if (args == null || args.isEmpty) return;
          final data = Map<String, dynamic>.from(args[0] as Map);
          _notificationReadController.add({...data, 'unread': true});
          ScreenRefreshNotifier.refreshNotificationCount();
        } catch (e) {
          debugPrint('📡 Error parsing notification-unread: $e');
        }
      });
      _hubConnection!.on('NotificationDeleted', (args) {
        try {
          if (args == null || args.isEmpty) return;
          _notificationDeletedController.add(Map<String, dynamic>.from(args[0] as Map));
          ScreenRefreshNotifier.refreshNotificationCount();
        } catch (e) {
          debugPrint('📡 Error parsing notification-deleted: $e');
        }
      });
      _hubConnection!.on('DeviceStatusChanged', _handleDeviceStatusChanged);
      _hubConnection!.on('CommunicationCreated', _handleCommunicationEvent);
      _hubConnection!.on('CommunicationPublished', _handleCommunicationEvent);
      _hubConnection!.on('CommunicationCommentAdded', _handleCommunicationEvent);
      _hubConnection!.on('CommunicationReactionUpdated', _handleCommunicationEvent);
      _hubConnection!.on('CommPostChanged', (a) => _handleCommFeed('post', a));
      _hubConnection!.on('CommCommentChanged', (a) => _handleCommFeed('comment', a));
      _hubConnection!.on('CommReactionChanged', (a) => _handleCommFeed('reaction', a));
      _hubConnection!.on('PrintJobNew', _handlePrintJobNew);
      _hubConnection!.on('PrintJobStatusChanged', _handlePrintJobStatusChanged);
      _hubConnection!.on('PrinterStatusChanged', _handlePrinterStatusChanged);
      _hubConnection!.on('PrinterAgentHeartbeat', _handlePrintAgentHeartbeat);
      _hubConnection!.on('PosFloorChanged', _handlePosFloorChanged);
      _hubConnection!.on('PosRemoteApprovalChanged', (args) {
        try {
          if (args == null || args.isEmpty || args[0] is! Map) return;
          _posRemoteApprovalController.add(Map<String, dynamic>.from(args[0] as Map));
        } catch (e) {
          debugPrint('📡 Error parsing PosRemoteApprovalChanged: $e');
        }
      });

      // Connection state handlers
      _hubConnection!.onclose(({Exception? error}) {
        if (stale()) return;
        debugPrint('📡 SignalR connection closed: $error');
        _isConnected = false;
        _lastConnectionError = error?.toString();
        _emitConnection(false);
        _scheduleReconnect();
      });

      _hubConnection!.onreconnecting(({Exception? error}) {
        if (stale()) return;
        debugPrint('📡 SignalR reconnecting: $error');
        _isConnected = false;
        _emitConnection(false);
      });

      _hubConnection!.onreconnected(({String? connectionId}) async {
        if (stale()) return;
        debugPrint('📡 SignalR reconnected: $connectionId');
        _isConnected = true;
        _lastConnectionError = null;
        // Trước đây báo «đã kết nối» rồi mới vào lại nhóm → màn hình đồng bộ ngay khi chưa vào nhóm cửa hàng, sự
        // kiện phát trong khoảng đó bị lỡ; giờ vào lại nhóm xong mới báo.
        await _rejoinGroups();
        if (stale() || !_isConnected) return;
        _emitConnection(true);
      });

      await _hubConnection!.start();
      _isConnected = true;
      _isReconnecting = false;
      _reconnectAttempt = 0;
      _lastConnectionError = null;
      // Kết nối mới (nối lại sau khi rớt hẳn / đổi token) chưa ở nhóm nào: vào lại nhóm đã nhớ TRƯỚC khi báo
      // «đã kết nối» — trước đây báo trước, màn hình đồng bộ xong mới vào nhóm nên lỡ sự kiện ở giữa.
      await _rejoinGroups();
      if (_isConnected) _emitConnection(true);
      _connectCompleter?.complete();
      debugPrint('📡 SignalR connected successfully!');
    } catch (e) {
      debugPrint('📡 SignalR connection error: $e');
      _isConnected = false;
      _lastConnectionError = e.toString();
      _emitConnection(false);
      _connectCompleter?.complete();
      _scheduleReconnect();
    }
  }

  /// Schedule a reconnect attempt with exponential backoff (max 60s)
  void _scheduleReconnect() {
    if (_isReconnecting) return;
    _isReconnecting = true;
    // Giới hạn số mũ: 2^63 tràn số → delay âm / 0 giây → vòng lặp kết nối lại liên tục
    // (đã gặp: 54.000 lần/giờ sau khi mất kết nối ~1 giờ, dội server + nghẽn mạng máy).
    final delay = math.min(5 * (1 << math.min(_reconnectAttempt, 4)), 60);
    _reconnectAttempt++;
    debugPrint('📡 Scheduling reconnect in $delay seconds (attempt $_reconnectAttempt)...');
    Future.delayed(Duration(seconds: delay), () async {
      if (_stopped) {
        _isReconnecting = false;
        return;
      }
      // Đã đăng xuất (không còn token): hub bắt buộc đăng nhập → thử lại vô ích.
      if (_tokenFactory != null && (await _tokenFactory!()) == null) {
        debugPrint('📡 Không còn phiên đăng nhập — dừng kết nối lại SignalR');
        _isReconnecting = false;
        _reconnectAttempt = 0;
        return;
      }
      if (_isConnected) {
        _isReconnecting = false;
        _reconnectAttempt = 0;
        return;
      }
      debugPrint('📡 Attempting to reconnect...');
      _hubConnection = null;
      await connect();
      if (_isConnected) {
        _reconnectAttempt = 0; // connect() đã vào lại nhóm trước khi báo kết nối
      } else {
        _isReconnecting = false;
        _scheduleReconnect();
      }
    });
  }

  /// Handle device status change notification
  void _handleDeviceStatusChanged(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      
      final data = args[0] as Map<String, dynamic>;
      debugPrint('📡 Received device status change: $data');
      
      final notification = DeviceStatusNotification.fromJson(data);
      _deviceStatusController.add(notification);
    } catch (e) {
      debugPrint('📡 Error parsing device status notification: $e');
    }
  }

  /// Handle incoming attendance notification
  void _handleNewAttendance(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      
      final data = args[0] as Map<String, dynamic>;
      debugPrint('📡 Received new attendance: $data');
      
      // Use fromJson to properly parse all fields
      final attendance = Attendance.fromJson(data);
      
      _attendanceController.add(attendance);
    } catch (e) {
      debugPrint('📡 Error parsing attendance notification: $e');
    }
  }

  @visibleForTesting
  void debugReceiveNotification(Map<String, dynamic> data) => _handleNewNotification([data]);

  @visibleForTesting
  void debugConnection(bool connected) => _emitConnection(connected);

  /// Handle incoming general notification (with deduplication by id)
  void _handleNewNotification(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;

      final data = args[0] as Map<String, dynamic>;
      debugPrint('📡 Received new notification: $data');

      // Deduplicate: drop if the same id was already delivered recently.
      // The server may deliver the same notification multiple times when:
      //  - the user is in overlapping groups (e.g. user_X and store_Y)
      //  - the SignalR connection is briefly duplicated during reconnect
      //  - the notification scheduler re-runs after a crash
      final rawId = data['id'] ?? data['Id'];
      final id = rawId?.toString();
      if (id != null && id.isNotEmpty) {
        final now = DateTime.now();
        // Always evict expired entries to keep memory bounded regardless of volume.
        _recentNotificationIds
            .removeWhere((_, t) => now.difference(t) > _dedupWindow);
        final last = _recentNotificationIds[id];
        if (last != null && now.difference(last) < _dedupWindow) {
          debugPrint('📡 Dropping duplicate notification id=$id');
          return;
        }
        _recentNotificationIds[id] = now;
      }

      _notificationController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing notification: $e');
    }
  }

  /// Handle NotificationRead event broadcast by the server when the user marks
  /// a notification as read on another device. Payload: { id, readAt }.
  void _handleNotificationRead(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      final data = args[0] as Map<String, dynamic>;
      debugPrint('📡 Received notification-read: $data');
      _notificationReadController.add(data);
      // Đọc trên máy khác: số trên chuông của mọi khung app (BOSS, Nhân Viên, POS) giảm theo ngay.
      ScreenRefreshNotifier.refreshNotificationCount();
    } catch (e) {
      debugPrint('📡 Error parsing notification-read: $e');
    }
  }

  /// Handle communication events (created, published, comment, reaction)
  void _handleCommunicationEvent(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      
      final data = args[0] as Map<String, dynamic>;
      debugPrint('📡 Received communication event: $data');
      
      _communicationController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing communication event: $e');
    }
  }

  void _handleCommFeed(String event, List<Object?>? args) {
    try {
      if (args == null || args.isEmpty || args[0] is! Map) return;
      _commFeedController.add({...Map<String, dynamic>.from(args[0] as Map), 'event': event});
    } catch (e) {
      debugPrint('📡 Error parsing comm feed event: $e');
    }
  }

  void _handlePrintJobNew(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      final data = Map<String, dynamic>.from(args[0] as Map);
      debugPrint('📡 PrintJobNew: $data');
      _printJobNewController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing PrintJobNew: $e');
    }
  }

  void _handlePrintJobStatusChanged(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      final data = Map<String, dynamic>.from(args[0] as Map);
      debugPrint('📡 PrintJobStatusChanged: $data');
      _printJobStatusController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing PrintJobStatusChanged: $e');
    }
  }

  void _handlePrinterStatusChanged(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      final data = Map<String, dynamic>.from(args[0] as Map);
      debugPrint('📡 PrinterStatusChanged: $data');
      _printerStatusController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing PrinterStatusChanged: $e');
    }
  }

  void _handlePrintAgentHeartbeat(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      final data = Map<String, dynamic>.from(args[0] as Map);
      debugPrint('📡 PrinterAgentHeartbeat: $data');
      _printAgentHeartbeatController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing PrinterAgentHeartbeat: $e');
    }
  }

  @visibleForTesting
  void debugPosFloorChanged(String reason) => _handlePosFloorChanged([{'reason': reason}]);

  void _handlePosFloorChanged(List<Object?>? args) {
    try {
      if (args == null || args.isEmpty) return;
      final data = Map<String, dynamic>.from(args[0] as Map);
      _posFloorChangedController.add(data);
    } catch (e) {
      debugPrint('📡 Error parsing PosFloorChanged: $e');
    }
  }

  /// Join a store group to receive store-scoped notifications
  Future<void> joinStoreGroup(String storeId) async {
    _currentStoreId = storeId;
    await _invokeWithRetry('JoinStoreGroup', [storeId], 'store group: $storeId');
  }

  /// Join print-agent group (nhận job in cloud trên thiết bị agent).
  Future<void> joinPrintAgentGroup(String storeId) async {
    _currentStoreId ??= storeId;
    final ok = await _invokeWithRetry(
      'JoinPrintAgentGroup',
      [storeId],
      'print agent group: $storeId',
    );
    // Chỉ đánh dấu đã join khi hub invoke thành công — tránh «online HTTP»
    // nhưng không nhận PrintJobNew vì chưa vào group.
    if (ok) _printAgentJoined = true;
  }

  Future<void> leavePrintAgentGroup(String storeId) async {
    if (!_isConnected || _hubConnection == null) return;
    _printAgentJoined = false;
    try {
      await _hubConnection!.invoke('LeavePrintAgentGroup', args: [storeId]);
      debugPrint('📡 Left print agent group: $storeId');
    } catch (e) {
      debugPrint('📡 Error leaving print agent group: $e');
    }
  }

  /// Leave a store group
  Future<void> leaveStoreGroup(String storeId) async {
    if (!_isConnected || _hubConnection == null) return;
    
    try {
      await _hubConnection!.invoke('LeaveStoreGroup', args: [storeId]);
      debugPrint('📡 Left store group: $storeId');
    } catch (e) {
      debugPrint('📡 Error leaving store group: $e');
    }
  }

  /// Join a device group to receive device-specific notifications
  Future<void> joinDeviceGroup(String deviceId) async {
    _currentDeviceIds.add(deviceId);
    await _invokeWithRetry('JoinDeviceGroup', [deviceId], 'device group: $deviceId');
  }

  /// Leave a device group
  Future<void> leaveDeviceGroup(String deviceId) async {
    if (!_isConnected || _hubConnection == null) return;
    
    try {
      await _hubConnection!.invoke('LeaveDeviceGroup', args: [deviceId]);
      debugPrint('📡 Left device group: $deviceId');
    } catch (e) {
      debugPrint('📡 Error leaving device group: $e');
    }
  }

  /// Join a user group to receive user-specific notifications
  Future<void> joinUserGroup(String userId) async {
    _currentUserId = userId;
    await _invokeWithRetry('JoinUserGroup', [userId], 'user group: $userId');
  }

  /// Leave a user group
  Future<void> leaveUserGroup(String userId) async {
    if (!_isConnected || _hubConnection == null) return;
    
    try {
      await _hubConnection!.invoke('LeaveUserGroup', args: [userId]);
      debugPrint('📡 Left user group: $userId');
    } catch (e) {
      debugPrint('📡 Error leaving user group: $e');
    }
  }

  /// Invoke a hub method with retry logic for transient connection issues
  Future<bool> _invokeWithRetry(String method, List<Object> args, String label) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (!_isConnected || _hubConnection == null) {
        debugPrint('📡 Cannot join $label - not connected (attempt ${attempt + 1})');
        if (attempt < 2) {
          await Future.delayed(Duration(seconds: 1 + attempt));
          continue;
        }
        return false;
      }
      try {
        await _hubConnection!.invoke(method, args: args);
        debugPrint('📡 Joined $label');
        return true;
      } catch (e) {
        debugPrint('📡 Error joining $label (attempt ${attempt + 1}): $e');
        if (attempt < 2) {
          await Future.delayed(Duration(seconds: 1 + attempt));
        }
      }
    }
    return false;
  }

  /// Rejoin all previously joined groups after reconnection
  Future<void> _rejoinGroups() async {
    debugPrint('📡 Rejoining groups after reconnect...');
    if (_currentStoreId != null) {
      await _invokeWithRetry('JoinStoreGroup', [_currentStoreId!], 'store group: $_currentStoreId');
    }
    if (_printAgentJoined && _currentStoreId != null) {
      await _invokeWithRetry(
        'JoinPrintAgentGroup',
        [_currentStoreId!],
        'print agent group: $_currentStoreId',
      );
    }
    if (_currentUserId != null) {
      await _invokeWithRetry('JoinUserGroup', [_currentUserId!], 'user group: $_currentUserId');
    }
    for (final deviceId in _currentDeviceIds) {
      await _invokeWithRetry('JoinDeviceGroup', [deviceId], 'device group: $deviceId');
    }
  }

  /// Đăng xuất: ngắt kết nối và quên nhóm cửa hàng / người dùng đang theo dõi. Trước đây kết nối còn sống ở
  /// màn đăng nhập và tự vào lại nhóm cửa hàng cũ sau khi tài khoản khác đăng nhập.
  Future<void> forgetSession() async {
    _currentStoreId = null;
    _currentUserId = null;
    _currentDeviceIds.clear();
    _printAgentJoined = false;
    await disconnect();
  }

  /// Disconnect from the SignalR hub
  Future<void> disconnect() async {
    // Hủy cả vòng kết nối lại đang chờ (trước đây vẫn chạy tiếp sau khi ngắt / đăng xuất).
    _stopped = true;
    _isReconnecting = false;
    _reconnectAttempt = 0;
    final hub = _hubConnection;
    if (hub != null) {
      await hub.stop();
      // Trong lúc chờ stop() có thể đã có kết nối mới — không đánh nó là «mất kết nối».
      if (identical(_hubConnection, hub)) _isConnected = false;
      debugPrint('📡 SignalR disconnected');
    }
  }

  /// Dispose resources
  void dispose() {
    _attendanceController.close();
    _notificationController.close();
    _deviceStatusController.close();
    _connectionStateController.close();
    _connectionRestoredController.close();
    _communicationController.close();
    _notificationReadController.close();
    _notificationDeletedController.close();
    _printJobNewController.close();
    _printJobStatusController.close();
    _printAgentHeartbeatController.close();
    _printerStatusController.close();
    _posFloorChangedController.close();
    // Fire-and-forget but suppress any errors during teardown
    disconnect().catchError((_) {});
  }
}

/// Alias for backward compatibility  
typedef AttendanceSignalRService = SignalRService;
