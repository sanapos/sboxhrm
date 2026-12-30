import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:provider/provider.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../widgets/circle_face_capture_widget.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/notification_overlay.dart';
import '../services/signalr_service.dart';
import '../utils/app_error_utils.dart';
import '../utils/screen_refresh_notifier.dart';
import '../utils/hrm_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../config/sbox_app_variant.dart';
import '../theme/sbox_tokens.dart';
import '../utils/api_datetime.dart';
class MobileDeviceRegistrationScreen extends StatefulWidget {
  const MobileDeviceRegistrationScreen({super.key});

  @override
  State<MobileDeviceRegistrationScreen> createState() =>
      _MobileDeviceRegistrationScreenState();
}

enum _RegStatus { loading, notRegistered, pending, approved, alreadyRegisteredOnOtherDevice, pendingDeviceChange, error }

const _faceCaptureStepLabels = ['Thẳng', 'Trái', 'Phải', 'Trên', 'Dưới'];

class _MobileDeviceRegistrationScreenState
    extends State<MobileDeviceRegistrationScreen> {
  final ApiService _apiService = ApiService();
  _RegStatus _status = _RegStatus.loading;
  String? _errorMessage;
  bool _isSubmitting = false;

  // Device info
  String _deviceId = '';
  String _deviceName = '';
  String _deviceModel = '';
  String _osVersion = '';
  String? _wifiBssid;

  // Face images
  final List<String> _capturedImages = [];

  /// Cửa hàng bật chấm công khuôn mặt (không đọc được cài đặt thì coi như bật, máy chủ vẫn kiểm tra lại).
  bool _faceRequired = true;
  bool get _faceStepDone => !_faceRequired || _capturedImages.length >= 5;
  List<String> get _faceImagesToSend => _faceRequired ? _capturedImages : const [];

  // Registration result
  String? _registeredDeviceName;
  DateTime? _registeredAt;

  // Already registered device info (different device)
  String? _existingDeviceName;
  String? _existingDeviceModel;

  // Device change request
  String? _changeRequestReason;

  /// Lần đăng ký bị từ chối gần nhất (lý do từ quản lý).
  Map<String, dynamic>? _lastRejection;
  bool _cancelling = false;
  StreamSubscription<Map<String, dynamic>>? _notificationSubscription;

  // Work locations for registration / device change
  List<Map<String, dynamic>> _registrationLocations = [];
  final Set<String> _selectedLocationIds = {};
  bool _loadingLocations = false;
  String? _locationsError;

  @override
  void initState() {
    super.initState();
    _initScreen();
    HrmRefresh.mobileDeviceRegistration.addListener(_onExternalRefresh);
    _notificationSubscription =
        SignalRService().onNewNotification.listen(_onRegistrationNotification);
  }

  Future<void> _initScreen() async {
    await _loadDeviceInfo();
    await _loadFaceRequirement();
    await _loadRegistrationLocations();
    await _checkRegistrationStatus();
  }

  Future<void> _loadFaceRequirement() async {
    final r = await _apiService.getMyMobileSettings();
    final data = r['data'];
    if (!mounted || r['isSuccess'] != true || data is! Map) return;
    setState(() => _faceRequired = data['enableFaceId'] != false);
  }

  void _onExternalRefresh() {
    if (!mounted) return;
    _checkRegistrationStatus();
  }

  void _onRegistrationNotification(Map<String, dynamic> data) {
    final entityType = (data['relatedEntityType'] as String?)?.toLowerCase();
    if (entityType != 'authorizedmobiledevice' &&
        entityType != 'devicechangerequest') {
      return;
    }
    if (!mounted) return;
    final title = (data['title'] as String?)?.trim();
    final message = (data['message'] as String?)?.trim();
    if ((title != null && title.isNotEmpty) ||
        (message != null && message.isNotEmpty)) {
      NotificationOverlayManager().showInfo(
        title: title?.isNotEmpty == true ? title! : 'Đăng ký thiết bị',
        message: message?.isNotEmpty == true ? message! : '',
      );
    }
    _checkRegistrationStatus();
  }

  @override
  void dispose() {
    HrmRefresh.mobileDeviceRegistration.removeListener(_onExternalRefresh);
    _notificationSubscription?.cancel();
    super.dispose();
  }

  /// Generate a stable, persistent device ID.
  /// - Android: use androidInfo.id (already stable across reinstalls on most devices).
  /// - iOS: identifierForVendor resets when the last app from the vendor is uninstalled,
  ///   so we persist it via SharedPreferences so it survives app updates and future
  ///   identifierForVendor regenerations. (Note: iOS still clears NSUserDefaults on
  ///   full uninstall, so re-registration is expected in that case.)
  Future<String> _getPersistentDeviceId(String rawId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const key = 'sbox_persistent_device_id';
      final cached = prefs.getString(key);
      if (cached != null && cached.isNotEmpty) {
        return cached;
      }
      // First launch (or cache cleared): derive a stable ID seeded from the
      // platform raw ID plus a random suffix so two devices with the same raw
      // ID (extremely rare but possible on rooted/cloned devices) won't collide.
      final rand = math.Random.secure();
      final suffix = List<int>.generate(6, (_) => rand.nextInt(256))
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      final generated = rawId.isNotEmpty ? '${rawId}_$suffix' : 'dev_$suffix';
      await prefs.setString(key, generated);
      return generated;
    } catch (e) {
      debugPrint('Persistent device ID error: $e');
      return rawId.isNotEmpty ? rawId : 'dev_${DateTime.now().millisecondsSinceEpoch}';
    }
  }

  Future<void> _loadDeviceInfo() async {
    String rawId = '';
    try {
      final deviceInfo = DeviceInfoPlugin();
      if (kIsWeb) {
        final webInfo = await deviceInfo.webBrowserInfo;
        rawId = 'web_${webInfo.userAgent?.hashCode ?? DateTime.now().millisecondsSinceEpoch}';
        _deviceName = webInfo.browserName.name;
        _deviceModel = 'Web Browser';
        _osVersion = webInfo.platform ?? 'Unknown';
      } else if (Platform.isAndroid) {
        final androidInfo = await deviceInfo.androidInfo;
        rawId = androidInfo.id;
        _deviceName = '${androidInfo.brand} ${androidInfo.model}';
        _deviceModel = androidInfo.model;
        _osVersion = 'Android ${androidInfo.version.release}';
      } else if (Platform.isIOS) {
        final iosInfo = await deviceInfo.iosInfo;
        rawId = iosInfo.identifierForVendor ?? '';
        _deviceName = iosInfo.name;
        _deviceModel = iosInfo.model;
        _osVersion = '${iosInfo.systemName} ${iosInfo.systemVersion}';
      }
      _deviceId = await _getPersistentDeviceId(rawId);
    } catch (e) {
      debugPrint('Error getting device info: $e');
      _deviceId = await _getPersistentDeviceId(rawId);
      if (_deviceName.isEmpty) _deviceName = 'Unknown Device';
      if (_deviceModel.isEmpty) _deviceModel = 'Unknown';
      if (_osVersion.isEmpty) _osVersion = 'Unknown';
    }

    // Detect WiFi BSSID
    await _detectBssid();
  }

  Future<void> _loadRegistrationLocations({List<String>? preselectIds}) async {
    setState(() {
      _loadingLocations = true;
      _locationsError = null;
    });
    try {
      final response = await _apiService.getLocationsForRegistration();
      if (!mounted) return;
      if (response['isSuccess'] == true && response['data'] is List) {
        final list = (response['data'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        final preselect = <String>{};
        if (preselectIds != null) {
          preselect.addAll(preselectIds.where((e) => e.isNotEmpty));
        }
        if (preselect.isEmpty && list.length == 1) {
          final only = list.first['id']?.toString() ?? '';
          if (only.isNotEmpty) preselect.add(only);
        }
        setState(() {
          _registrationLocations = list;
          _selectedLocationIds
            ..clear()
            ..addAll(preselect);
          _loadingLocations = false;
        });
      } else {
        setState(() {
          _registrationLocations = [];
          _loadingLocations = false;
          _locationsError =
              response['message']?.toString() ?? 'Không tải được danh sách vị trí';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _registrationLocations = [];
        _loadingLocations = false;
        _locationsError = AppErrorUtils.userMessage(e);
      });
    }
  }

  void _toggleLocationSelection(String locationId) {
    setState(() {
      if (_selectedLocationIds.contains(locationId)) {
        _selectedLocationIds.remove(locationId);
      } else {
        _selectedLocationIds.add(locationId);
      }
    });
  }

  List<String> get _selectedLocationIdList =>
      _selectedLocationIds.where((e) => e.isNotEmpty).toList();

  bool get _hasValidLocationSelection => _selectedLocationIdList.isNotEmpty;

  Widget _buildLocationPicker({required int step}) {
    return _buildStepCard(
      step: step,
      title: 'Vị trí chấm công',
      subtitle: _registrationLocations.length == 1
          ? 'Tự chọn — cửa hàng có 1 vị trí'
          : (_selectedLocationIds.isEmpty ? 'Chọn ít nhất 1 vị trí' : 'Đã chọn ${_selectedLocationIds.length} vị trí'),
      icon: Icons.location_on_outlined,
      isCompleted: _hasValidLocationSelection,
      child: _registrationLocations.length == 1 && !_loadingLocations && _locationsError == null
          ? Row(children: [
              const Icon(Icons.check_circle, size: 18, color: SboxColors.success),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tr('Chấm công tại: ${_registrationLocations.first['name'] ?? 'Vị trí'}'),
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: SboxColors.slate900),
                ),
              ),
            ])
          : Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            tr('Chọn các chi nhánh/vị trí bạn sẽ chấm công. '
            'Sau khi được duyệt, hệ thống tự gán bạn vào các vị trí này.'),
            style: TextStyle(
              color: SboxColors.slate500,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          if (_registrationLocations.length > 1 && !_loadingLocations)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => setState(() {
                  final all = _registrationLocations
                      .map((l) => l['id']?.toString() ?? '')
                      .where((e) => e.isNotEmpty)
                      .toSet();
                  if (_selectedLocationIds.containsAll(all)) {
                    _selectedLocationIds.clear();
                  } else {
                    _selectedLocationIds
                      ..clear()
                      ..addAll(all);
                  }
                }),
                icon: const Icon(Icons.done_all_rounded, size: 18),
                label: Text(tr(_selectedLocationIds.length == _registrationLocations.length
                    ? 'Bỏ chọn tất cả'
                    : 'Chọn tất cả')),
              ),
            )
          else
            const SizedBox(height: 12),
          if (_loadingLocations)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_locationsError != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(_locationsError!),
                  style: const TextStyle(color: SboxColors.danger, fontSize: 13),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => _loadRegistrationLocations(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(tr('Tải lại')),
                ),
              ],
            )
          else if (_registrationLocations.isEmpty)
            Text(tr('Chưa có vị trí chấm công nào đang hoạt động. Liên hệ quản trị thiết lập tab Vị trí.'),
              style: TextStyle(color: SboxColors.warning, fontSize: 13),
            )
          else
            ..._registrationLocations.map((loc) {
              final id = loc['id']?.toString() ?? '';
              final name = loc['name']?.toString() ?? 'Vị trí';
              final address = loc['address']?.toString();
              final selected = _selectedLocationIds.contains(id);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: selected
                      ? HrmPageChrome.primaryNavy.withValues(alpha: 0.06)
                      : SboxColors.slate100,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: id.isEmpty ? null : () => _toggleLocationSelection(id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          Icon(
                            selected
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            size: 20,
                            color: selected
                                ? HrmPageChrome.primaryNavy
                                : SboxColors.slate400,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  trLabel(name),
                                  style: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: SboxColors.slate900,
                                  ),
                                ),
                                if (address != null && address.isNotEmpty)
                                  Text(
                                    tr(address),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: SboxColors.slate500,
                                    ),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Future<void> _detectBssid() async {
    try {
      if (!kIsWeb) {
        // BSSID chỉ là thông tin thêm, đăng ký máy không cần: không xin vị trí chỉ vì mở màn này.
        final locStatus = await Permission.location.status;
        if (!locStatus.isGranted) {
          debugPrint('Location permission not granted for BSSID detection');
          return;
        }
      }
      final info = NetworkInfo();
      final bssid = await info.getWifiBSSID();
      if (bssid != null && bssid.isNotEmpty && bssid != '02:00:00:00:00:00') {
        if (mounted) setState(() => _wifiBssid = bssid);
      }
    } catch (e) {
      debugPrint('BSSID detection error: $e');
    }
  }

  static bool _parseApiBool(dynamic value) {
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value != 0;
    final s = value.toString().trim().toLowerCase();
    return s == 'true' || s == '1';
  }

  Future<void> _checkRegistrationStatus() async {
    if (_deviceId.isEmpty) {
      await _loadDeviceInfo();
    }
    setState(() => _status = _RegStatus.loading);
    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final user = authProvider.currentUser;
      final employeeId = user?.employeeId ?? user?.id ?? '';

      final response = await _apiService.getMyDeviceStatus(
        employeeId: employeeId,
        currentDeviceId: _deviceId.isNotEmpty ? _deviceId : null,
      );

      if (!mounted) return;

      if (response['isSuccess'] == true && response['data'] != null) {
        final data = response['data'];
        final registered = _parseApiBool(data['registered']);
        final approved = _parseApiBool(data['approved']);
        final registeredOnOther = _parseApiBool(data['registeredOnOtherDevice']);
        final pendingHere = _parseApiBool(data['pending']);
        _lastRejection = data['lastRejection'] is Map ? Map<String, dynamic>.from(data['lastRejection'] as Map) : null;

        if (registeredOnOther) {
          final changeReqResponse =
              await _apiService.getMyDeviceChangeRequest(employeeId: employeeId);
          bool hasPendingChange = false;
          if (changeReqResponse['isSuccess'] == true &&
              changeReqResponse['data'] != null) {
            hasPendingChange =
                changeReqResponse['data']['hasPendingRequest'] == true;
          }
          if (hasPendingChange) {
            setState(() {
              _status = _RegStatus.pendingDeviceChange;
              _existingDeviceName = data['deviceName'];
              _registeredDeviceName =
                  changeReqResponse['data']?['newDeviceName'];
            });
          } else {
            final preselect = <String>[];
            final swl = data['selectedWorkLocations'];
            if (swl is Map<String, dynamic>) {
              final ids = swl['ids'];
              if (ids is List) {
                preselect.addAll(ids.map((e) => e.toString()));
              }
            }
            if (preselect.isEmpty) {
              final raw = data['selectedWorkLocationIds']?.toString();
              if (raw != null && raw.isNotEmpty) {
                try {
                  final decoded = jsonDecode(raw);
                  if (decoded is List) {
                    preselect.addAll(decoded.map((e) => e.toString()));
                  }
                } catch (_) {}
              }
            }
            if (preselect.isNotEmpty) {
              _loadRegistrationLocations(preselectIds: preselect);
            }
            setState(() {
              _status = _RegStatus.alreadyRegisteredOnOtherDevice;
              _existingDeviceName = data['deviceName'];
              _existingDeviceModel = data['deviceModel'];
              _registeredAt = data['registeredAt'] != null
                  ? parseApiUtcDateTime(data['registeredAt'])
                  : null;
            });
          }
        } else if (pendingHere) {
          // Đăng ký trên chính máy này đang chờ duyệt.
          setState(() {
            _status = _RegStatus.pending;
            _registeredDeviceName = data['deviceName'];
            _registeredAt = data['registeredAt'] != null ? parseApiUtcDateTime(data['registeredAt']) : null;
          });
        } else if (!registered) {
          final changeReqResponse =
              await _apiService.getMyDeviceChangeRequest(employeeId: employeeId);
          if (changeReqResponse['isSuccess'] == true &&
              changeReqResponse['data'] != null) {
            final crData = changeReqResponse['data'];
            if (crData['hasPendingRequest'] == true) {
              setState(() {
                _status = _RegStatus.pendingDeviceChange;
                _existingDeviceName = crData['oldDeviceName'];
                _registeredDeviceName = crData['newDeviceName'];
              });
              return;
            }
          }
          setState(() => _status = _RegStatus.notRegistered);
        } else if (approved) {
          setState(() {
            _status = _RegStatus.approved;
            _registeredDeviceName = data['deviceName'];
            _registeredAt = data['registeredAt'] != null
                ? parseApiUtcDateTime(data['registeredAt'])
                : null;
          });
        } else {
          setState(() {
            _status = _RegStatus.pending;
            _registeredDeviceName = data['deviceName'];
            _registeredAt = data['registeredAt'] != null
                ? parseApiUtcDateTime(data['registeredAt'])
                : null;
          });
        }
      } else {
        final code = response['statusCode'];
        var msg = response['message']?.toString() ?? 'Không thể kiểm tra trạng thái';
        if (code == 403) {
          msg =
              'Tài khoản chưa có quyền đăng ký chấm công mobile. Liên hệ quản trị bật quyền «Đăng ký CC Mobile» hoặc «Chấm công mobile».';
        }
        setState(() {
          _status = _RegStatus.error;
          _errorMessage = msg;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = _RegStatus.error;
          _errorMessage = AppErrorUtils.userMessage(e);
        });
      }
    }
  }

  Future<void> _openFaceCapture() async {
    final images = await CircleFaceCaptureWidget.show(context);
    if (!mounted || images == null) return;
    if (images.length < 5) {
      _showMissing('Chưa đủ ảnh khuôn mặt', 'Mới có ${images.length} trên 5 ảnh. Chụp lại cho đủ.');
      return;
    }
    setState(() {
      _capturedImages.clear();
      _capturedImages.addAll(images);
    });
  }

  Widget _buildFacePreviewBeforeSubmit() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Xem trước ${_capturedImages.length}/5 ảnh trước khi gửi'),
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: SboxColors.slate900,
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 100,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: List.generate(_capturedImages.length, (index) {
                Uint8List? bytes;
                try {
                  bytes = base64Decode(_capturedImages[index]);
                } catch (_) {
                  return const SizedBox.shrink();
                }
                final label = index < _faceCaptureStepLabels.length
                    ? _faceCaptureStepLabels[index]
                    : 'Ảnh ${index + 1}';
                return Padding(
                  padding: EdgeInsets.only(
                      right: index < _capturedImages.length - 1 ? 10 : 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Image.memory(
                          bytes,
                          width: 72,
                          height: 72,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        tr(label),
                        style: const TextStyle(
                            fontSize: 10, color: SboxColors.slate500),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _submitRegistration() async {
    if (!_hasValidLocationSelection) {
      _showMissing('Chưa chọn vị trí chấm công', 'Chọn ít nhất một vị trí rồi gửi lại.');
      return;
    }
    if (!_faceStepDone) {
      _showMissing('Chưa đủ ảnh khuôn mặt', 'Chụp đủ 5 ảnh khuôn mặt rồi gửi lại.');
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final user = authProvider.currentUser;
      final employeeId = user?.employeeId ?? user?.id ?? '';
      final employeeName = user?.fullName ?? '';

      if (employeeId.isEmpty) {
        _showFail('Chưa gửi được đăng ký', 'Chưa rõ tài khoản này là của nhân viên nào. Đăng nhập lại rồi thử lại.');
        return;
      }

      final response = await _apiService.registerMobileDevice(
        deviceId: _deviceId,
        deviceName: _deviceName,
        deviceModel: _deviceModel,
        osVersion: _osVersion,
        employeeId: employeeId,
        employeeName: employeeName,
        faceImages: _faceImagesToSend,
        selectedWorkLocationIds: _selectedLocationIdList,
        wifiBssid: _wifiBssid,
      );

      if (!mounted) return;

      if (response['isSuccess'] == true) {
        // Cửa hàng bật «Tự duyệt máy mới»: máy chủ duyệt ngay, chấm công được luôn.
        final autoApproved = (response['data'] as Map?)?['status'] == 'approved';
        _showSnackBar(autoApproved
            ? 'Đăng ký thành công! Thiết bị đã được duyệt.'
            : 'Đăng ký thành công! Chờ quản lý duyệt.');
        setState(() {
          _status = autoApproved ? _RegStatus.approved : _RegStatus.pending;
          _registeredDeviceName = _deviceName;
          _registeredAt = DateTime.now();
          _capturedImages.clear();
        });
      } else if (response['alreadyRegistered'] == true) {
        final data = response['data'] as Map<String, dynamic>?;
        final existingId = data?['existingDeviceId']?.toString() ?? '';
        final isSameDevice = existingId.isNotEmpty &&
            existingId.toLowerCase() == _deviceId.toLowerCase();
        if (isSameDevice) {
          final approved = data?['isAuthorized'] == true;
          setState(() {
            _status = approved ? _RegStatus.approved : _RegStatus.pending;
            _registeredDeviceName =
                data?['existingDeviceName']?.toString() ?? _deviceName;
            _registeredAt = data?['registeredAt'] != null
                ? parseApiUtcDateTime(data!['registeredAt'])
                : null;
            _capturedImages.clear();
          });
          _showSnackBar(
            approved
                ? 'Thiết bị này đã được đăng ký và duyệt.'
                : 'Thiết bị này đã đăng ký, đang chờ quản lý duyệt.',
          );
        } else {
          setState(() {
            _status = _RegStatus.alreadyRegisteredOnOtherDevice;
            _existingDeviceName = data?['existingDeviceName'] ?? 'Không rõ';
            _existingDeviceModel = data?['existingDeviceModel'] ?? '';
            _capturedImages.clear();
          });
          _showFail('Đã đăng ký trên máy khác', 'Muốn chấm công bằng máy này thì gửi yêu cầu đổi thiết bị.');
        }
      } else {
        final code = response['statusCode'];
        var msg = _sanitizeApiMessage(
          response['message']?.toString(),
          fallback: 'Kiểm tra kết nối rồi thử lại.',
        );
        if (code == 403) {
          msg = 'Tài khoản chưa có quyền chấm công mobile. Nhờ quản lý bật quyền rồi thử lại.';
        }
        _showFail('Chưa gửi được đăng ký', msg);
      }
    } catch (e) {
      if (mounted) {
        _showFail('Chưa gửi được đăng ký', AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  String _sanitizeApiMessage(String? raw, {required String fallback}) {
    final m = raw?.trim() ?? '';
    if (m.isEmpty) return fallback;
    // Chuỗi lỗi encoding từ API cũ (Thi?t b?, Kh?ng...)
    if (m.contains('?') &&
        RegExp(r'Thi\?t|Kh\?ng|nh\?n vi\?n|d\?').hasMatch(m)) {
      return fallback;
    }
    return m;
  }

  void _showSnackBar(String message) => NotificationOverlayManager()
      .showSuccess(title: 'Thành công', message: _sanitizeApiMessage(message, fallback: message));

  void _showMissing(String title, String message) =>
      NotificationOverlayManager().showWarning(title: title, message: message);

  void _showFail(String title, String message) => NotificationOverlayManager()
      .showError(title: title, message: _sanitizeApiMessage(message, fallback: message));

  Future<void> _submitDeviceChangeRequest() async {
    if (!_hasValidLocationSelection) {
      _showMissing('Chưa chọn vị trí chấm công', 'Chọn ít nhất một vị trí rồi gửi lại.');
      return;
    }
    if (!_faceStepDone) {
      _showMissing('Chưa đủ ảnh khuôn mặt', 'Chụp đủ 5 ảnh khuôn mặt rồi gửi lại.');
      return;
    }

    setState(() => _isSubmitting = true);

    try {
      final authProvider = Provider.of<AuthProvider>(context, listen: false);
      final user = authProvider.currentUser;
      final employeeId = user?.employeeId ?? user?.id ?? '';
      final employeeName = user?.fullName ?? '';

      if (employeeId.isEmpty) {
        _showFail('Chưa gửi được yêu cầu đổi máy', 'Chưa rõ tài khoản này là của nhân viên nào. Đăng nhập lại rồi thử lại.');
        return;
      }

      final response = await _apiService.requestDeviceChange(
        employeeId: employeeId,
        employeeName: employeeName,
        newDeviceId: _deviceId,
        newDeviceName: _deviceName,
        newDeviceModel: _deviceModel,
        newOsVersion: _osVersion,
        newWifiBssid: _wifiBssid,
        faceImages: _faceImagesToSend,
        selectedWorkLocationIds: _selectedLocationIdList,
        reason: _changeRequestReason,
      );

      if (!mounted) return;

      if (response['isSuccess'] == true) {
        final autoApproved = (response['data'] as Map?)?['status'] == 'approved';
        _showSnackBar(autoApproved
            ? 'Đã đổi sang máy này và được duyệt. Bạn có thể chấm công.'
            : 'Yêu cầu đổi máy đã được gửi. Chờ quản lý duyệt.');
        setState(() {
          _status = autoApproved ? _RegStatus.approved : _RegStatus.pendingDeviceChange;
          _registeredDeviceName = _deviceName;
          _capturedImages.clear();
          _changeRequestReason = null;
        });
      } else {
        _showFail('Chưa gửi được yêu cầu đổi máy', response['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } catch (e) {
      if (mounted) {
        _showFail('Chưa gửi được yêu cầu đổi máy', AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: SboxColors.slate50,
      // Trong khung MainLayout đã có thanh tiêu đề — trước lặp «Đăng ký chấm công Mobile» 2 lần.
      // Mở riêng (từ màn chấm công) thì hiện AppBar có nút quay lại.
      appBar: HrmPageChrome.showInPageAppBar(context)
          ? AppBar(
              backgroundColor: SboxColors.appBarBg(Colors.white),
              elevation: 0,
              title: Text(tr('Đăng ký chấm công Mobile'),
                style: TextStyle(
                  color: SboxColors.appBarFg(SboxColors.slate900),
                  fontWeight: FontWeight.bold,
                ),
              ),
            )
          : null,
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    switch (_status) {
      case _RegStatus.loading:
        return const Center(child: CircularProgressIndicator());

      case _RegStatus.notRegistered:
        return kIsWeb ? _buildWebNotice() : _buildRegistrationForm();

      case _RegStatus.pending:
        return _buildPendingView();

      case _RegStatus.approved:
        return _buildApprovedView();

      case _RegStatus.alreadyRegisteredOnOtherDevice:
        return _buildAlreadyRegisteredView();

      case _RegStatus.pendingDeviceChange:
        return _buildPendingDeviceChangeView();

      case _RegStatus.error:
        return _buildErrorView();
    }
  }

  String _fmtDate(DateTime? d) {
    if (d == null) return '';
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(l.hour)}:${two(l.minute)} ${two(l.day)}/${two(l.month)}/${l.year}';
  }

  /// Trình duyệt web không phải thiết bị chấm công — hướng dẫn dùng app điện thoại.
  Widget _buildWebNotice() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: const BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand50, shape: BoxShape.circle),
              child: const Icon(Icons.install_mobile_rounded, size: 56, color: SboxColors.isBoss ? SboxColors.gold : HrmPageChrome.primaryNavy),
            ),
            const SizedBox(height: 20),
            Text(tr('Đăng ký trên điện thoại'),
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: SboxColors.slate900)),
            const SizedBox(height: 10),
            Text(
              tr('Chấm công mobile gắn với chiếc điện thoại bạn dùng hằng ngày (mã máy, khuôn mặt, GPS). '
                  'Hãy mở ứng dụng SBOX HRM trên điện thoại, đăng nhập tài khoản này rồi vào «Đăng ký chấm công Mobile».'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: SboxColors.slate600, height: 1.5),
            ),
            const SizedBox(height: 18),
            for (final s in const [
              'Tải app SBOX HRM trên App Store / Google Play',
              'Đăng nhập, mở menu Chấm công → Đăng ký chấm công Mobile',
              'Chọn vị trí, chụp 5 góc khuôn mặt, gửi và chờ quản lý duyệt',
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  const Icon(Icons.check_circle_outline_rounded, size: 18, color: SboxColors.success),
                  const SizedBox(width: 8),
                  Expanded(child: Text(tr(s), style: const TextStyle(color: SboxColors.slate700))),
                ]),
              ),
          ]),
        ),
      ),
    );
  }

  List<String> get _missingSteps => [
        if (!_hasValidLocationSelection) 'chọn vị trí chấm công',
        if (!_faceStepDone) 'chụp khuôn mặt',
      ];

  Widget _stepDot(int n, String label, bool done, bool active) {
    final c = done ? SboxColors.success : (active ? HrmPageChrome.primaryNavy : SboxColors.slate300);
    return Expanded(
      child: Column(children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          alignment: Alignment.center,
          child: done
              ? const Icon(Icons.check_rounded, color: Colors.white, size: 18)
              : Text('$n', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
        ),
        const SizedBox(height: 4),
        Text(tr(label),
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: done || active ? SboxColors.slate800 : SboxColors.slate400)),
      ]),
    );
  }

  Widget _buildRegistrationForm() {
    final locDone = _hasValidLocationSelection;
    final faceDone = _faceStepDone;
    final missing = _missingSteps;
    return Column(children: [
      Expanded(
        child: RefreshIndicator(
          onRefresh: _checkRegistrationStatus,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [HrmPageChrome.primaryNavy, SboxColors.brand600]),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          const Icon(Icons.phonelink_setup_rounded, color: Colors.white, size: 26),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(tr('Đăng ký điện thoại chấm công'),
                                style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800)),
                          ),
                        ]),
                        const SizedBox(height: 8),
                        Text(
                          tr('Mỗi tài khoản dùng 1 điện thoại. Máy được duyệt là bạn chấm công được ngay trên máy này.'),
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.88), fontSize: 13, height: 1.45),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          padding: const EdgeInsets.symmetric(vertical: 10),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
                          child: Row(children: [
                            _stepDot(1, 'Vị trí', locDone, !locDone),
                            if (_faceRequired) _stepDot(2, 'Khuôn mặt', faceDone, locDone && !faceDone),
                          ]),
                        ),
                      ]),
                    ),
                    if (_lastRejection != null) ...[
                      const SizedBox(height: 12),
                      _buildRejectionCard(),
                    ],
                    const SizedBox(height: 10),
                    // Máy tự nhận — chỉ hiện 1 dòng, chi tiết kỹ thuật mở khi cần.
                    Theme(
                      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                        childrenPadding: const EdgeInsets.symmetric(horizontal: 4),
                        leading: const Icon(Icons.smartphone, color: SboxColors.slate500),
                        title: Text(tr('Điện thoại: $_deviceName · $_osVersion'),
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: SboxColors.slate700)),
                        children: [
                          _buildInfoRow(Icons.phone_android, 'Dòng máy', _deviceModel),
                          _buildInfoRow(Icons.fingerprint, 'Mã thiết bị',
                              _deviceId.length > 20 ? '${_deviceId.substring(0, 20)}…' : _deviceId),
                          _buildInfoRow(Icons.router, 'Wi-Fi (BSSID)', _wifiBssid ?? 'Chưa kết nối Wi-Fi'),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    _buildLocationPicker(step: 1),
                    const SizedBox(height: 14),
                    if (_faceRequired) _buildStepCard(
                      step: 2,
                      title: 'Chụp khuôn mặt',
                      subtitle: faceDone ? 'Đã chụp đủ 5 góc' : 'Chụp 5 góc: thẳng, trái, phải, trên, dưới',
                      icon: Icons.face_retouching_natural,
                      isCompleted: faceDone,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (_capturedImages.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(color: SboxColors.slate50, borderRadius: BorderRadius.circular(12)),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              for (final t in const [
                                'Đứng nơi đủ sáng, nhìn thẳng vào camera',
                                'Bỏ khẩu trang, kính râm; không để tóc che mặt',
                                'Xoay đầu chậm theo hướng dẫn trên màn hình',
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Row(children: [
                                    const Icon(Icons.lightbulb_outline_rounded, size: 16, color: SboxColors.warning),
                                    const SizedBox(width: 6),
                                    Expanded(
                                        child: Text(tr(t),
                                            style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600))),
                                  ]),
                                ),
                            ]),
                          )
                        else
                          _buildFacePreviewBeforeSubmit(),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: _isSubmitting ? null : _openFaceCapture,
                          icon: Icon(_capturedImages.isEmpty ? Icons.camera_alt_outlined : Icons.refresh_rounded),
                          label: Text(tr(_capturedImages.isEmpty ? 'Bắt đầu chụp' : 'Chụp lại')),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: HrmPageChrome.primaryNavy,
                            padding: const EdgeInsets.symmetric(vertical: 13),
                            side: const BorderSide(color: HrmPageChrome.primaryNavy),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                          ),
                        ),
                      ]),
                    ),
                  ]),
                ),
              ),
            ],
          ),
        ),
      ),
      Material(
        color: Colors.white,
        elevation: 8,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(
                tr(missing.isEmpty
                    ? 'Sẵn sàng gửi đăng ký.'
                    : 'Còn thiếu: ${missing.join(', ')}'),
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 12.5, color: missing.isEmpty ? SboxColors.successText : SboxColors.slate500),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: missing.isEmpty && !_isSubmitting ? _submitRegistration : null,
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                    : const Icon(Icons.send_rounded),
                label: Text(tr(_isSubmitting ? 'Đang gửi…' : 'Gửi đăng ký'),
                    style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
                style: FilledButton.styleFrom(
                  backgroundColor: HrmPageChrome.primaryNavy,
                  disabledBackgroundColor: SboxColors.slate300,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }

  Widget _buildStepCard({
    required int step,
    required String title,
    required String subtitle,
    required IconData icon,
    required bool isCompleted,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isCompleted
              ? SboxColors.success.withValues(alpha: 0.3)
              : SboxColors.slate200,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: isCompleted
                      ? SboxColors.success
                      : HrmPageChrome.primaryNavy,
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: isCompleted
                      ? const Icon(Icons.check, color: Colors.white, size: 20)
                      : Text(
                          tr('$step'),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr(title),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: SboxColors.slate900,
                      ),
                    ),
                    Text(
                      tr(subtitle),
                      style: const TextStyle(
                        fontSize: 12,
                        color: SboxColors.slate500,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(icon,
                  color: isCompleted
                      ? SboxColors.success
                      : HrmPageChrome.primaryNavy,
                  size: 24),
            ],
          ),
          const SizedBox(height: 16),
          child,
        ],
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: SboxColors.slate500),
          const SizedBox(width: 8),
          SizedBox(
            width: 100,
            child: Text(tr(label),
                style: const TextStyle(
                    fontSize: 13, color: SboxColors.slate500)),
          ),
          Expanded(
            child: Text(
              tr(value),
              style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: SboxColors.slate900),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// Gửi → Chờ quản lý duyệt → Chấm công được.
  Widget _buildRequestTimeline() {
    Widget step(IconData icon, String title, String sub, Color color, {bool done = false, bool current = false}) => Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                color: SboxColors.isBoss ? SboxColors.iconBox : done || current ? color : SboxColors.slate100,
                shape: BoxShape.circle,
              ),
              child: Icon(done ? Icons.check_rounded : icon, size: 17, color: SboxColors.isBoss ? SboxColors.iconOnBox : done || current ? Colors.white : SboxColors.slate400),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(title),
                    style: TextStyle(
                        fontWeight: FontWeight.w700, color: done || current ? SboxColors.slate900 : SboxColors.slate400)),
                Text(tr(sub), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
              ]),
            ),
          ],
        );
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200),
        ),
        child: Column(children: [
          step(Icons.send_rounded, 'Đã gửi yêu cầu',
              _registeredAt != null ? 'Lúc ${_fmtDate(_registeredAt)}' : 'Thông tin máy và ảnh khuôn mặt', SboxColors.success,
              done: true),
          const SizedBox(height: 12),
          step(Icons.hourglass_top_rounded, 'Chờ quản lý duyệt', 'Bạn sẽ nhận thông báo khi có kết quả', SboxColors.warning,
              current: true),
          const SizedBox(height: 12),
          step(Icons.fingerprint_rounded, 'Chấm công trên điện thoại', 'Mở «Chấm công Mobile» sau khi được duyệt',
              SboxColors.brand600),
        ]),
      ),
    );
  }

  Widget _buildCancelRequestButton() => TextButton.icon(
        onPressed: _cancelling ? null : _cancelMyRequest,
        icon: _cancelling
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.undo_rounded),
        label: Text(tr('Hủy yêu cầu để gửi lại')),
        style: TextButton.styleFrom(foregroundColor: SboxColors.danger),
      );

  Future<void> _cancelMyRequest() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy yêu cầu đang chờ?')),
        content: Text(tr('Yêu cầu và ảnh khuôn mặt vừa gửi sẽ bị hủy. Bạn có thể đăng ký lại ngay.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Hủy yêu cầu'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _cancelling = true);
    final user = Provider.of<AuthProvider>(context, listen: false).currentUser;
    final r = await _apiService.cancelMyDeviceRequest(employeeId: user?.employeeId);
    if (!mounted) return;
    setState(() => _cancelling = false);
    if (r['isSuccess'] == true) {
      _capturedImages.clear();
      _showSnackBar('Đã hủy yêu cầu. Bạn có thể đăng ký lại.');
      await _checkRegistrationStatus();
    } else {
      _showFail('Không hủy được yêu cầu', r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  /// Thẻ báo lần đăng ký trước bị từ chối + lý do.
  Widget _buildRejectionCard() {
    final r = _lastRejection!;
    final reason = r['reason']?.toString();
    final at = DateTime.tryParse(r['rejectedAt']?.toString() ?? '');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: SboxColors.dangerSoft,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: SboxColors.danger.withValues(alpha: 0.3)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.block_rounded, color: SboxColors.dangerText),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Lần đăng ký trước chưa được duyệt${at != null ? ' (${_fmtDate(at.toLocal())})' : ''}'),
                style: const TextStyle(fontWeight: FontWeight.w800, color: SboxColors.dangerText)),
            const SizedBox(height: 4),
            Text(
              tr(reason == null || reason.isEmpty
                  ? 'Quản lý không ghi lý do. Kiểm tra lại ảnh khuôn mặt rồi gửi lại.'
                  : 'Lý do: $reason'),
              style: const TextStyle(fontSize: 13, color: SboxColors.dangerText),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _buildPendingView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: SboxColors.warningSoft,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: SboxColors.warning.withValues(alpha: 0.2),
                    blurRadius: 20,
                    spreadRadius: 4,
                  ),
                ],
              ),
              child: const Icon(Icons.hourglass_empty,
                  size: 64, color: SboxColors.warning),
            ),
            const SizedBox(height: 32),
            Text(tr('Đang chờ duyệt'),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: SboxColors.slate900,
              ),
            ),
            const SizedBox(height: 12),
            Text(tr('Thiết bị "${_registeredDeviceName ?? ''}" đã được đăng ký.\n'
              'Vui lòng chờ quản lý duyệt yêu cầu.'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SboxColors.slate500,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            if (_registeredAt != null) ...[
              const SizedBox(height: 8),
              Text(tr('Đăng ký lúc ${_fmtDate(_registeredAt)}'),
                style: const TextStyle(
                  color: SboxColors.slate400,
                  fontSize: 13,
                ),
              ),
            ],
            const SizedBox(height: 24),
            _buildRequestTimeline(),
            const SizedBox(height: 24),
            _buildCancelRequestButton(),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _checkRegistrationStatus,
              icon: const Icon(Icons.refresh),
              label: Text(tr('Kiểm tra lại')),
              style: OutlinedButton.styleFrom(
                foregroundColor: HrmPageChrome.primaryNavy,
                padding: const EdgeInsets.symmetric(
                    horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildApprovedView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: SboxColors.successSoft,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: SboxColors.success.withValues(alpha: 0.2),
                    blurRadius: 20,
                    spreadRadius: 4,
                  ),
                ],
              ),
              child: const Icon(Icons.check_circle,
                  size: 64, color: SboxColors.success),
            ),
            const SizedBox(height: 32),
            Text(tr('Đã được duyệt!'),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: SboxColors.success,
              ),
            ),
            const SizedBox(height: 12),
            Text(tr('Thiết bị "${_registeredDeviceName ?? ''}" đã được duyệt.\n'
              'Bạn có thể sử dụng chấm công mobile.'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SboxColors.slate500,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 32),
            const Icon(Icons.phone_android,
                size: 28, color: HrmPageChrome.primaryNavy),
            const SizedBox(height: 8),
            Text(tr(SboxAppVariant.staffApp
                    ? 'Bấm «Chấm công» ở Trang chủ để bắt đầu'
                    : 'Mở "Chấm công Mobile" trong menu để bắt đầu'),
              style: TextStyle(
                color: HrmPageChrome.primaryNavy,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAlreadyRegisteredView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Warning header
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [SboxColors.warningText, SboxColors.warning],
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.warning_amber_rounded, color: Colors.white, size: 28),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(tr('Đã đăng ký trên thiết bị khác'),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(tr('Tài khoản của bạn đã đăng ký chấm công trên thiết bị:'),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.smartphone, color: Colors.white, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              tr(_existingDeviceName ?? 'Không rõ'),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_existingDeviceModel != null && _existingDeviceModel!.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.only(left: 28),
                          child: Text(
                            tr(_existingDeviceModel!),
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.8),
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ],
                      if (_registeredAt != null) ...[
                        const SizedBox(height: 4),
                        Padding(
                          padding: const EdgeInsets.only(left: 28),
                          child: Text(tr('Đăng ký lúc ${_fmtDate(_registeredAt)}'),
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.7),
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // Device change request form
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: SboxColors.slate200),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.swap_horiz, color: SboxColors.brand600, size: 24),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(tr('Yêu cầu đổi sang thiết bị này'),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: SboxColors.slate900,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  tr('Gửi yêu cầu đổi máy để chuyển chấm công sang thiết bị hiện tại. '
                  'Sau khi được duyệt, thiết bị cũ và khuôn mặt cũ sẽ bị xóa.'),
                  style: TextStyle(
                    color: SboxColors.slate500,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 16),

                // New device info
                _buildInfoRow(Icons.badge, 'Thiết bị mới', _deviceName),
                _buildInfoRow(Icons.phone_android, 'Model', _deviceModel),
                _buildInfoRow(Icons.system_update, 'Hệ điều hành', _osVersion),
                const SizedBox(height: 16),

                _buildLocationPicker(step: 1),
                const SizedBox(height: 16),

                // Reason input
                TextField(
                  decoration: InputDecoration(
                    labelText: tr('Lý do đổi máy (tùy chọn)'),
                    hintText: tr('VD: Máy cũ bị hỏng, đổi máy mới...'),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  ),
                  maxLines: 2,
                  onChanged: (v) => _changeRequestReason = v.isEmpty ? null : v,
                ),
                const SizedBox(height: 16),

                // Face capture
                if (!_faceRequired) ...const [] else if (_capturedImages.isEmpty) ...[
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: _openFaceCapture,
                      icon: const Icon(Icons.camera_alt),
                      label: Text(tr('Chụp khuôn mặt mới')),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: HrmPageChrome.primaryNavy,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        side: const BorderSide(color: HrmPageChrome.primaryNavy),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ] else ...[
                  Row(
                    children: [
                      const Icon(Icons.check_circle, color: SboxColors.success, size: 20),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(tr('Đã chụp ${_capturedImages.length} ảnh khuôn mặt'),
                          style: const TextStyle(
                            color: SboxColors.success,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _openFaceCapture,
                        child: Text(tr('Chụp lại')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildFacePreviewBeforeSubmit(),
                ],
                const SizedBox(height: 16),

                // Submit button
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: (_hasValidLocationSelection &&
                            _faceStepDone &&
                            !_isSubmitting)
                        ? _submitDeviceChangeRequest
                        : null,
                    icon: _isSubmitting
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2,
                            ),
                          )
                        : const Icon(Icons.send),
                    label: Text(
                      tr(_isSubmitting ? 'Đang gửi...' : 'Gửi yêu cầu đổi máy'),
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: HrmPageChrome.primaryNavy,
                      disabledBackgroundColor: SboxColors.slate300,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Info note
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: SboxColors.warningSoft,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, color: SboxColors.warning, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tr('Sau khi gửi yêu cầu, quản lý sẽ duyệt và thiết bị cũ + khuôn mặt cũ sẽ bị xóa. '
                    'Thiết bị mới sẽ được tự động kích hoạt.'),
                    style: TextStyle(
                      fontSize: 13,
                      color: SboxColors.warningText,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPendingDeviceChangeView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: SboxColors.brand100,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: SboxColors.brand600.withValues(alpha: 0.2),
                    blurRadius: 20,
                    spreadRadius: 4,
                  ),
                ],
              ),
              child: const Icon(Icons.swap_horiz,
                  size: 64, color: SboxColors.brand600),
            ),
            const SizedBox(height: 32),
            Text(tr('Đang chờ duyệt đổi máy'),
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: SboxColors.slate900,
              ),
            ),
            const SizedBox(height: 12),
            Text(tr('Yêu cầu đổi sang "${_registeredDeviceName ?? 'thiết bị mới'}" đang chờ quản lý duyệt.'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SboxColors.slate500,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            if (_existingDeviceName != null) ...[
              const SizedBox(height: 8),
              Text(tr('Thiết bị hiện tại: $_existingDeviceName'),
                style: const TextStyle(
                  color: SboxColors.slate400,
                  fontSize: 13,
                ),
              ),
            ],
            const SizedBox(height: 24),
            _buildRequestTimeline(),
            const SizedBox(height: 24),
            _buildCancelRequestButton(),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _checkRegistrationStatus,
              icon: const Icon(Icons.refresh),
              label: Text(tr('Kiểm tra lại')),
              style: OutlinedButton.styleFrom(
                foregroundColor: SboxColors.brand600,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 64, color: SboxColors.danger),
            const SizedBox(height: 16),
            Text(
              tr(_errorMessage ?? 'Chưa kiểm tra được máy này. Kiểm tra kết nối rồi thử lại.'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: SboxColors.slate500,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _checkRegistrationStatus,
              icon: const Icon(Icons.refresh),
              label: Text(tr('Thử lại')),
              style: FilledButton.styleFrom(
                backgroundColor: HrmPageChrome.primaryNavy,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
