import 'dart:math' as math;
import '../utils/app_error_utils.dart';
import '../utils/vietnamese_font.dart';
import '../utils/file_saver.dart' as file_saver;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart';
import 'package:excel/excel.dart' as excel_lib;
import '../l10n/app_localizations.dart';
import '../models/device.dart';
import '../models/device_user.dart';
import '../models/employee.dart';
import '../services/api_service.dart';
import '../widgets/loading_widget.dart';
import '../widgets/empty_state.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/app_button.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/hrm_collapsible_overview.dart';
import '../utils/branch_filter_helper.dart';
import '../utils/department_filter_helper.dart';
import '../widgets/hrm_responsive_list_layout.dart';
import '../widgets/page_top_actions.dart';
import '../widgets/copy_biometrics_dialog.dart';
import '../widgets/app_responsive_dialog.dart';
import '../utils/responsive_helper.dart';
import '../utils/report_screen_helpers.dart';
import '../utils/safe_navigator.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/vn_search.dart';
import '../widgets/sbox/sbox_basics.dart' show SboxTone;
import '../widgets/sbox/sbox_report.dart' show SboxKpi, SboxKpiStrip;
// Hàm chuyển đổi tiếng Việt có dấu sang không dấu
String removeVietnameseAccents(String str) {
  const Map<String, String> vietnameseMap = {
    'à': 'a',
    'á': 'a',
    'ả': 'a',
    'ã': 'a',
    'ạ': 'a',
    'ă': 'a',
    'ằ': 'a',
    'ắ': 'a',
    'ẳ': 'a',
    'ẵ': 'a',
    'ặ': 'a',
    'â': 'a',
    'ầ': 'a',
    'ấ': 'a',
    'ẩ': 'a',
    'ẫ': 'a',
    'ậ': 'a',
    'đ': 'd',
    'è': 'e',
    'é': 'e',
    'ẻ': 'e',
    'ẽ': 'e',
    'ẹ': 'e',
    'ê': 'e',
    'ề': 'e',
    'ế': 'e',
    'ể': 'e',
    'ễ': 'e',
    'ệ': 'e',
    'ì': 'i',
    'í': 'i',
    'ỉ': 'i',
    'ĩ': 'i',
    'ị': 'i',
    'ò': 'o',
    'ó': 'o',
    'ỏ': 'o',
    'õ': 'o',
    'ọ': 'o',
    'ô': 'o',
    'ồ': 'o',
    'ố': 'o',
    'ổ': 'o',
    'ỗ': 'o',
    'ộ': 'o',
    'ơ': 'o',
    'ờ': 'o',
    'ớ': 'o',
    'ở': 'o',
    'ỡ': 'o',
    'ợ': 'o',
    'ù': 'u',
    'ú': 'u',
    'ủ': 'u',
    'ũ': 'u',
    'ụ': 'u',
    'ư': 'u',
    'ừ': 'u',
    'ứ': 'u',
    'ử': 'u',
    'ữ': 'u',
    'ự': 'u',
    'ỳ': 'y',
    'ý': 'y',
    'ỷ': 'y',
    'ỹ': 'y',
    'ỵ': 'y',
    'À': 'A',
    'Á': 'A',
    'Ả': 'A',
    'Ã': 'A',
    'Ạ': 'A',
    'Ă': 'A',
    'Ằ': 'A',
    'Ắ': 'A',
    'Ẳ': 'A',
    'Ẵ': 'A',
    'Ặ': 'A',
    'Â': 'A',
    'Ầ': 'A',
    'Ấ': 'A',
    'Ẩ': 'A',
    'Ẫ': 'A',
    'Ậ': 'A',
    'Đ': 'D',
    'È': 'E',
    'É': 'E',
    'Ẻ': 'E',
    'Ẽ': 'E',
    'Ẹ': 'E',
    'Ê': 'E',
    'Ề': 'E',
    'Ế': 'E',
    'Ể': 'E',
    'Ễ': 'E',
    'Ệ': 'E',
    'Ì': 'I',
    'Í': 'I',
    'Ỉ': 'I',
    'Ĩ': 'I',
    'Ị': 'I',
    'Ò': 'O',
    'Ó': 'O',
    'Ỏ': 'O',
    'Õ': 'O',
    'Ọ': 'O',
    'Ô': 'O',
    'Ồ': 'O',
    'Ố': 'O',
    'Ổ': 'O',
    'Ỗ': 'O',
    'Ộ': 'O',
    'Ơ': 'O',
    'Ờ': 'O',
    'Ớ': 'O',
    'Ở': 'O',
    'Ỡ': 'O',
    'Ợ': 'O',
    'Ù': 'U',
    'Ú': 'U',
    'Ủ': 'U',
    'Ũ': 'U',
    'Ụ': 'U',
    'Ư': 'U',
    'Ừ': 'U',
    'Ứ': 'U',
    'Ử': 'U',
    'Ữ': 'U',
    'Ự': 'U',
    'Ỳ': 'Y',
    'Ý': 'Y',
    'Ỷ': 'Y',
    'Ỹ': 'Y',
    'Ỵ': 'Y',
  };

  String result = str;
  vietnameseMap.forEach((key, value) {
    result = result.replaceAll(key, value);
  });
  return result;
}

/// Bộ lọc từ chip tổng quan (Tổng user / Đã liên kết / Chưa liên kết / TB online).
enum DeviceUsersOverviewFilter {
  all,
  linked,
  unlinked,
  onOnlineDevice,

  /// Chưa có vân tay / khuôn mặt / thẻ / mật khẩu → không chấm công được.
  noBiometric,
}

/// Bộ lọc danh sách nhân viên khi gán/liên kết user máy chấm công.
enum _EmployeeLinkFilter { all, unlinked }

class DeviceUsersScreen extends StatefulWidget {
  const DeviceUsersScreen({super.key});

  @override
  State<DeviceUsersScreen> createState() => _DeviceUsersScreenState();
}

class _DeviceUsersScreenState extends State<DeviceUsersScreen> {
  AppLocalizations get _l10n => AppLocalizations.of(context);
  PermissionProvider get _perm =>
      Provider.of<PermissionProvider>(context, listen: false);

  final ApiService _apiService = ApiService();
  final GlobalKey _tableKey = GlobalKey();
  List<DeviceUser> _deviceUsers = [];
  List<Device> _devices = [];
  List<Employee> _employees = [];
  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _departments = [];
  bool _isLoading = true;
  bool _isExporting = false;
  String? _selectedDeviceId;
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  String? _selectedDepartmentId;
  String? _selectedEmployeeId;
  String _searchQuery = '';
  int _currentPage = 1;
  int _pageSize = 50;
  final List<int> _pageSizeOptions = [20, 50, 100, 200];

  bool _showOverviewPanel = hrmOverviewDefaultOpen;
  DeviceUsersOverviewFilter _overviewFilter = DeviceUsersOverviewFilter.all;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      // Load devices first - dùng getDevices(storeOnly: true) để lấy thiết bị trong store
      final devicesData = await _apiService.getDevices(storeOnly: true);
      _devices = devicesData.map((e) => Device.fromJson(e)).toList();

      // Load employees, branches, departments in parallel
      final results = await Future.wait([
        _apiService.getEmployees(pageSize: 500),
        _apiService.getBranchesForSelect(),
        _apiService.getDepartmentsForSelect(),
      ]);
      _employees =
          (results[0] as List).map((e) => Employee.fromJson(e)).toList();
      final brResult = results[1] as Map<String, dynamic>;
      final brData = brResult['data'];
      _branches = brData is List
          ? brData.map((b) => Map<String, dynamic>.from(b as Map)).toList()
          : [];
      final deptResult = results[2] as Map<String, dynamic>;
      final deptData = deptResult['data'];
      _departments = deptData is List
          ? deptData
              .map((d) => Map<String, dynamic>.from(d as Map))
              .toList()
          : [];

      // Load device users
      await _loadDeviceUsers();
    } catch (e) {
      _showError('Không tải được dữ liệu máy chấm công', AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadDeviceUsers() async {
    try {
      // Nếu không chọn device cụ thể, gửi tất cả device IDs
      List<String> deviceIds = [];
      if (_selectedDeviceId != null) {
        deviceIds = [_selectedDeviceId!];
      } else if (_devices.isNotEmpty) {
        deviceIds = _devices.map((d) => d.id).toList();
      }

      final data = await _apiService.getDeviceUsersByDeviceIds(deviceIds);
      if (mounted) {
        setState(() {
          _deviceUsers = data.map((e) => DeviceUser.fromJson(e)).toList();
        });
      }
    } catch (e) {
      _showError('Không tải được nhân viên trên máy', AppErrorUtils.userMessage(e));
    }
  }

  Future<void> _downloadUsersFromDevice() async {
    if (_devices.isEmpty) {
      _showMissing('Chưa có máy chấm công', 'Thêm máy và chờ máy kết nối rồi thử lại.');
      return;
    }

    // Show device selection dialog
    final selectedDevice = await showDialog<Device>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        title: Text(tr(_l10n.selectDevice)),
        content: SizedBox(
          width:
              math.min(400, MediaQuery.of(context).size.width - 32).toDouble(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('Chọn máy để tải danh sách nhân viên:')),
              const SizedBox(height: 6),
              Text(
                tr('Máy chấm công → SBOX: lấy nhân viên, số vân tay / khuôn mặt trên máy về đây. Không xóa hay thay đổi gì trên máy.'),
                style: const TextStyle(fontSize: 12, height: 1.35, color: SboxColors.slate600),
              ),
              const SizedBox(height: 12),
              ..._devices.map((device) {
                final isOnline = _isDeviceOnline(device.lastOnline);
                return ListTile(
                  leading: Icon(
                    Icons.router,
                    color: isOnline ? SboxColors.okSwatch : SboxColors.slate500,
                  ),
                  title: Text(trLabel(device.deviceName)),
                  subtitle: Text(tr('SN: ${device.serialNumber}')),
                  trailing: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: isOnline
                          ? SboxColors.okSwatch.withValues(alpha: 0.2)
                          : SboxColors.slate500.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      tr(isOnline ? 'Online' : 'Offline'),
                      style: TextStyle(
                        color: isOnline ? SboxColors.okSwatch : SboxColors.slate500,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  onTap: () => Navigator.pop(context, device),
                );
              }),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr(_l10n.cancel)),
          ),
        ],
      ),
    );

    if (selectedDevice == null) return;
    if (!mounted) return;

    // Show loading
    final loadingNav = SafeNavigator.capture(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => ScrollableAlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text(tr('Đang gửi lệnh tải nhân viên từ máy...')),
          ],
        ),
      ),
    );

    try {
      // Send command to device to sync users
      final success = await _apiService.sendSyncUsersCommand(selectedDevice.id);
      SafeNavigator.dismissCaptured(loadingNav);
      if (!mounted) return;

      if (success) {
        _showSuccess('Đã gửi lệnh tải nhân viên. Đang chờ dữ liệu từ máy...');

        // Ảnh chụp trước khi máy trả dữ liệu — chỉ báo «đã tải» khi danh sách thực sự thay đổi
        // (trước đây: danh sách vốn đã có user → báo xong ngay dù máy chưa gửi gì).
        String snapshot(List<DeviceUser> xs) => (xs
                .map((u) => '${u.pin}|${u.name}|${u.fingerprintCount}|${u.faceCount}|${u.cardNumber ?? ''}')
                .toList()
              ..sort())
            .join(';');
        setState(() => _selectedDeviceId = selectedDevice.id);
        await _loadDeviceUsers();
        final before = snapshot(_deviceUsers);
        final beforeCount = _deviceUsers.length;

        // Chờ tối đa ~45 giây; khi dữ liệu đổi thì chờ thêm 1 nhịp cho máy gửi nốt.
        for (int i = 0; i < 9; i++) {
          await Future.delayed(const Duration(seconds: 5));
          if (!mounted) return;
          await _loadDeviceUsers();
          if (snapshot(_deviceUsers) != before) {
            await Future.delayed(const Duration(seconds: 5));
            if (!mounted) return;
            await _loadDeviceUsers();
            final diff = _deviceUsers.length - beforeCount;
            _showSuccess(diff > 0
                ? 'Đã tải từ máy: thêm $diff user (tổng ${_deviceUsers.length}).'
                : 'Đã cập nhật dữ liệu từ máy (${_deviceUsers.length} user).');
            return;
          }
        }
        _showNote('Máy chưa gửi dữ liệu mới', 'Danh sách có thể đã khớp, hoặc máy đang mất mạng. Vài phút nữa bấm Tải lại.');
      } else {
        _showError('Không gửi được lệnh đến máy chấm công', 'Kiểm tra máy đang bật và có mạng rồi thử lại.');
      }
    } catch (e) {
      SafeNavigator.dismissCaptured(loadingNav);
      if (!mounted) return;
      _showError('Không tải được nhân viên từ máy', AppErrorUtils.userMessage(e));
    }
  }

  bool _isDeviceOnline(DateTime? lastOnline) {
    if (lastOnline == null) return false;
    return DateTime.now().toUtc().difference(lastOnline.toUtc()).inSeconds <
        120;
  }

  Set<String> get _linkedEmployeeIds => _deviceUsers
      .where((u) => u.employeeId != null)
      .map((u) => u.employeeId!)
      .toSet();

  Future<void> _uploadEmployeesToDevice() async {
    if (_devices.isEmpty) {
      _showMissing('Chưa có máy chấm công', 'Thêm máy và chờ máy kết nối rồi thử lại.');
      return;
    }
    if (_employees.isEmpty) {
      _showMissing('Chưa có hồ sơ nhân sự', 'Thêm nhân viên trước rồi tải xuống máy.');
      return;
    }

    Device? selectedDevice;
    final selectedEmployees = <Employee>{};
    bool selectAll = false;
    String searchQuery = '';

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          // Filter employees not yet on the selected device
          List<Employee> unlinkedEmployees;
          if (selectedDevice != null) {
            final deviceUsers = _deviceUsers
                .where((u) => u.deviceId == selectedDevice!.id)
                .toList();
            final existingEmployeeIds = deviceUsers
                .where((u) => u.employeeId != null)
                .map((u) => u.employeeId!)
                .toSet();
            unlinkedEmployees = _employees.where((e) {
              return !existingEmployeeIds.contains(e.id);
            }).toList();
          } else {
            unlinkedEmployees = List.from(_employees);
          }

          final displayEmployees = searchQuery.isEmpty
              ? unlinkedEmployees
              : unlinkedEmployees.where((e) {
                  final q = searchQuery.toLowerCase();
                  return e.fullName.toLowerCase().contains(q) ||
                      e.employeeCode.toLowerCase().contains(q) ||
                      (e.department?.toLowerCase().contains(q) ?? false);
                }).toList();

          return ScrollableAlertDialog(
            title: Row(
              children: [
                Icon(Icons.upload, color: (SboxColors.isBoss ? SboxColors.brandSwatch : SboxColors.okSwatch)),
                SizedBox(width: 8),
                Expanded(child: Text(tr('Tải hồ sơ nhân sự xuống máy'))),
              ],
            ),
            content: SizedBox(
              width: math
                  .min(600, MediaQuery.of(context).size.width - 32)
                  .toDouble(),
              height: 500,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Device selector
                  DropdownButtonFormField<Device>(
                    // Tên + serial dài: không có isExpanded thì tràn ngang trên điện thoại.
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: tr('Chọn thiết bị *'),
                      prefixIcon: Icon(Icons.devices),
                      border: OutlineInputBorder(),
                    ),
                    // Tên máy dài: ô đã chọn thu nhỏ cho vừa một dòng, danh sách xổ ra thì xuống dòng — không cắt «(C…».
                    selectedItemBuilder: (_) => [
                      for (final d in _devices)
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text('${d.deviceName} (${d.serialNumber})'),
                        ),
                    ],
                    items: _devices.map((d) {
                      final online = _isDeviceOnline(d.lastOnline);
                      return DropdownMenuItem(
                        value: d,
                        child: Row(
                          children: [
                            Icon(Icons.circle,
                                size: 10,
                                color: online ? SboxColors.okSwatch : SboxColors.slate500),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text('${d.deviceName} (${d.serialNumber})', maxLines: 2, overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                    onChanged: (d) => setDialogState(() {
                      selectedDevice = d;
                      selectedEmployees.clear();
                      selectAll = false;
                    }),
                  ),
                  const SizedBox(height: 12),

                  // Info
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: SboxColors.brand500.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline,
                            size: 16, color: SboxColors.brand500),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            tr(selectedDevice == null
                                ? 'Hồ sơ nhân sự → máy chấm công: tạo trên máy những nhân viên chưa có. Người đã có trên máy giữ nguyên; vân tay / khuôn mặt đăng ký sau. Chọn thiết bị để xem danh sách.'
                                : '${unlinkedEmployees.length} nhân viên chưa liên kết máy. '
                                    'PIN trên máy ≤ 8 số: dùng mã NV nếu ngắn; '
                                    'nếu mã/SĐT dài sẽ lấy đuôi 6–8 số hoặc tự cấp số mới (không trùng).'),
                            style: const TextStyle(
                                fontSize: 12, color: SboxColors.brand500),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Search
                  TextField(
                    decoration: InputDecoration(
                      hintText: tr('Tìm nhân viên...'),
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) => setDialogState(() => searchQuery = v),
                  ),
                  const SizedBox(height: 8),

                  // Select all
                  Row(
                    children: [
                      Checkbox(
                        value: selectAll,
                        onChanged: (v) {
                          setDialogState(() {
                            selectAll = v ?? false;
                            if (selectAll) {
                              selectedEmployees.addAll(displayEmployees);
                            } else {
                              selectedEmployees.clear();
                            }
                          });
                        },
                      ),
                      Text(tr('Chọn tất cả (${selectedEmployees.length}/${displayEmployees.length})')),
                    ],
                  ),
                  const Divider(height: 24),

                  // Employee list
                  Expanded(
                    child: displayEmployees.isEmpty
                        ? Center(
                            child: Text(
                            tr(selectedDevice == null
                                ? 'Chọn thiết bị để xem danh sách nhân viên'
                                : 'Tất cả nhân viên đã có trên máy chấm công'),
                          ))
                        : ListView.builder(
                            itemCount: displayEmployees.length,
                            itemBuilder: (context, index) {
                              final emp = displayEmployees[index];
                              final checked = selectedEmployees.contains(emp);
                              return CheckboxListTile(
                                value: checked,
                                onChanged: (v) {
                                  setDialogState(() {
                                    if (v == true) {
                                      selectedEmployees.add(emp);
                                    } else {
                                      selectedEmployees.remove(emp);
                                    }
                                    selectAll = selectedEmployees.length ==
                                        displayEmployees.length;
                                  });
                                },
                                secondary: CircleAvatar(
                                  radius: 18,
                                  backgroundImage: emp.avatarUrl != null
                                      ? _apiService.storeImageProvider(emp.avatarUrl!)
                                      : null,
                                  onBackgroundImageError:
                                      emp.avatarUrl != null ? (_, __) {} : null,
                                  backgroundColor: SboxColors.slate200,
                                  child: emp.avatarUrl == null
                                      ? Text(
                                          tr(emp.firstName.isNotEmpty
                                              ? emp.firstName[0].toUpperCase()
                                              : '?'),
                                          style: TextStyle(
                                              color: SboxColors.slate600))
                                      : null,
                                ),
                                title: Text(trName(emp.fullName),
                                    style: const TextStyle(fontSize: 14)),
                                subtitle: Text(
                                  '${emp.employeeCode}${emp.department != null ? ' • ${emp.department}' : ''}',
                                  style: TextStyle(
                                      fontSize: 12, color: SboxColors.slate600),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              AppDialogActions(
                onConfirm:
                    selectedDevice != null && selectedEmployees.isNotEmpty
                        ? () => Navigator.pop(context, true)
                        : null,
                confirmLabel: 'Tải ${selectedEmployees.length} nhân viên',
                confirmIcon: Icons.upload,
              ),
            ],
          );
        },
      ),
    );

    if (selectedDevice == null || selectedEmployees.isEmpty) return;

    if (!mounted) return;
    // Show progress
    final loadingNav = SafeNavigator.capture(context);
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => ScrollableAlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(
                child: Text(tr('Đang tải ${selectedEmployees.length} nhân viên xuống máy...'))),
          ],
        ),
      ),
    );

    int success = 0;
    int failed = 0;
    final failedNames = <String>[];
    final assignedPins = <String>[];

    try {
      for (final emp in selectedEmployees) {
        final deviceName = removeVietnameseAccents(emp.fullName);
        final userData = {
          'pin': emp.employeeCode,
          'name': deviceName,
          'privilege': 0,
          'deviceId': selectedDevice!.id,
          'employeeId': emp.id,
          'cardNumber': emp.cardNumber ?? '',
          'password': '',
        };

        try {
          final result = await _apiService.createDeviceUser(userData);
          if (result['isSuccess'] == true) {
            success++;
            final data = result['data'];
            final pin = data is Map ? data['pin']?.toString() : null;
            if (pin != null && pin.isNotEmpty) {
              assignedPins.add('${emp.fullName}: PIN $pin');
            }
          } else {
            failed++;
            failedNames.add(
                '${emp.fullName}${result['message'] != null ? ' (${result['message']})' : ''}');
          }
        } catch (_) {
          failed++;
          failedNames.add(emp.fullName);
        }
      }

      SafeNavigator.dismissCaptured(loadingNav);
      if (!mounted) return;

      if (success > 0) {
        final pinHint = assignedPins.isEmpty
            ? ''
            : '\n${assignedPins.take(8).join('\n')}'
                '${assignedPins.length > 8 ? '\n… +${assignedPins.length - 8} khác' : ''}';
        _showSuccess(
            'Đã tải $success nhân viên xuống máy ${selectedDevice!.deviceName}'
            '${failed > 0 ? '. $failed thất bại.' : ''}$pinHint');
        await _loadDeviceUsers();
      } else {
        _showError('Không tải được nhân viên xuống máy', 'Kiểm tra máy đang bật và có mạng rồi thử lại.');
      }

      if (failedNames.isNotEmpty) {
        if (!mounted) return;
        showDialog(
          context: context,
          builder: (context) => ScrollableAlertDialog(
            title: Text(tr('Nhân viên tải thất bại')),
            content: SizedBox(
              width: math
                  .min(400, MediaQuery.of(context).size.width - 32)
                  .toDouble(),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: failedNames
                    .map((n) => ListTile(
                          leading: const Icon(Icons.error,
                              color: Colors.red, size: 18),
                          title: Text(tr(n), style: const TextStyle(fontSize: 13)),
                        ))
                    .toList(),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr('Đóng'))),
            ],
          ),
        );
      }
    } catch (e) {
      SafeNavigator.dismissCaptured(loadingNav);
      if (!mounted) return;
      _showError('Không tải được nhân viên xuống máy', AppErrorUtils.userMessage(e));
    }
  }

  Set<String> get _onlineDeviceIds => _devices
      .where((d) => _isDeviceOnline(d.lastOnline))
      .map((d) => d.id)
      .toSet();

  List<DeviceUser> get _overviewFilteredUsers {
    switch (_overviewFilter) {
      case DeviceUsersOverviewFilter.linked:
        return _deviceUsers.where((u) => u.employeeId != null).toList();
      case DeviceUsersOverviewFilter.unlinked:
        return _deviceUsers.where((u) => u.employeeId == null).toList();
      case DeviceUsersOverviewFilter.onOnlineDevice:
        final onlineIds = _onlineDeviceIds;
        return _deviceUsers.where((u) => onlineIds.contains(u.deviceId)).toList();
      case DeviceUsersOverviewFilter.noBiometric:
        return _deviceUsers.where(_hasNoCredential).toList();
      case DeviceUsersOverviewFilter.all:
        return _deviceUsers;
    }
  }

  /// User trên máy chưa có cách xác thực nào (vân tay, khuôn mặt, thẻ, mật khẩu).
  bool _hasNoCredential(DeviceUser u) =>
      u.fingerprintCount <= 0 &&
      u.faceCount <= 0 &&
      (u.cardNumber ?? '').trim().isEmpty &&
      (u.password ?? '').trim().isEmpty;

  /// Nhân viên đang làm chưa có user trên bất kỳ máy nào.
  List<Employee> get _employeesNotOnDevice {
    final linked = _linkedEmployeeIds;
    return _employees
        .where((e) => e.workStatusDisplay != 'Đã nghỉ việc' && !linked.contains(e.id))
        .toList();
  }

  Employee? _employeeOf(DeviceUser user) {
    final id = user.employeeId;
    if (id == null || id.isEmpty) return null;
    for (final e in _employees) {
      if (e.id == id) return e;
    }
    return null;
  }

  Set<String>? get _selectedBranchIds {
    final id = _selectedBranchId;
    if (id == null || id.isEmpty) return null;
    return BranchFilterHelper.expandBranchIds(id, _branches);
  }

  Set<String>? get _selectedDepartmentIds {
    final id = _selectedDepartmentId;
    if (id == null || id.isEmpty) return null;
    return DepartmentFilterHelper.expandDepartmentIds(id, _departments);
  }

  String get _selectedDepartmentName {
    final id = _selectedDepartmentId;
    if (id == null) return '';
    for (final d in _departments) {
      if (d['id']?.toString() == id) {
        return d['name']?.toString() ?? '';
      }
    }
    return '';
  }

  List<Employee> get _employeesForFilter {
    var list = List<Employee>.from(_employees);
    final branchIds = _selectedBranchIds;
    if (branchIds != null) {
      list = list
          .where((e) => BranchFilterHelper.branchMatches(e.branchId, branchIds))
          .toList();
    }
    final deptIds = _selectedDepartmentIds;
    if (deptIds != null) {
      list = list
          .where((e) =>
              e.departmentId != null && deptIds.contains(e.departmentId))
          .toList();
    }
    list.sort((a, b) => a.fullName.compareTo(b.fullName));
    return list;
  }

  bool get _hasOrgFilter =>
      _selectedBranchId != null ||
      _selectedDepartmentId != null ||
      _selectedEmployeeId != null;

  List<DeviceUser> get _filteredUsers {
    var list = _overviewFilteredUsers;
    final branchIds = _selectedBranchIds;
    if (branchIds != null) {
      // User chưa liên kết hồ sơ chưa có chi nhánh → vẫn hiện (trước đây bị ẩn: thẻ
      // «Chưa liên kết 1» nhưng bấm vào ra danh sách rỗng).
      list = list.where((u) {
        if (u.employeeId == null || u.employeeId!.isEmpty) return true;
        final emp = _employeeOf(u);
        return emp != null && BranchFilterHelper.branchMatches(emp.branchId, branchIds);
      }).toList();
    }
    final deptIds = _selectedDepartmentIds;
    if (deptIds != null) {
      list = list.where((u) {
        final emp = _employeeOf(u);
        if (emp == null) return false;
        if (emp.departmentId != null && deptIds.contains(emp.departmentId)) {
          return true;
        }
        final filterName = _selectedDepartmentName;
        if (filterName.isEmpty) return false;
        return DepartmentFilterHelper.employeeMatchesDepartmentFilter(
          filterName: filterName,
          departments: _departments,
          departmentName: emp.department,
          departmentId: emp.departmentId,
        );
      }).toList();
    }
    if (_selectedEmployeeId != null) {
      list = list.where((u) => u.employeeId == _selectedEmployeeId).toList();
    }
    if (_searchQuery.trim().isEmpty) return list;
    // Tìm không dấu: «nguyen» khớp «Nguyễn».
    return list.where((u) {
      return vnContains(u.name, _searchQuery) ||
          vnContains(u.pin, _searchQuery) ||
          vnContains(_employeeOf(u)?.fullName, _searchQuery) ||
          vnContains(u.cardNumber, _searchQuery);
    }).toList();
  }

  void _setOverviewFilter(DeviceUsersOverviewFilter filter) {
    setState(() {
      if (_overviewFilter == filter && filter != DeviceUsersOverviewFilter.all) {
        _overviewFilter = DeviceUsersOverviewFilter.all;
      } else {
        _overviewFilter = filter;
      }
      _currentPage = 1;
    });
  }

  String get _overviewFilterLabel {
    switch (_overviewFilter) {
      case DeviceUsersOverviewFilter.linked:
        return _l10n.linkedUsers;
      case DeviceUsersOverviewFilter.unlinked:
        return _l10n.unlinkedUsers;
      case DeviceUsersOverviewFilter.onOnlineDevice:
        return _l10n.onlineDevices;
      case DeviceUsersOverviewFilter.noBiometric:
        return 'Chưa đăng ký vân tay / khuôn mặt';
      case DeviceUsersOverviewFilter.all:
        return _l10n.totalUsers;
    }
  }

  bool get _hasActiveOverviewFilter =>
      _overviewFilter != DeviceUsersOverviewFilter.all;

  ({String title, String description, IconData icon}) _emptyStateForOverviewFilter() {
    switch (_overviewFilter) {
      case DeviceUsersOverviewFilter.linked:
        return (
          title: 'Không có user đã liên kết',
          description: 'Liên kết user máy chấm công với hồ sơ nhân sự',
          icon: Icons.link,
        );
      case DeviceUsersOverviewFilter.unlinked:
        return (
          title: 'Không có user chưa liên kết',
          description: 'Tất cả user trên máy đã được liên kết nhân sự',
          icon: Icons.link_off,
        );
      case DeviceUsersOverviewFilter.noBiometric:
        return (
          title: 'Mọi user đều đã có cách chấm công',
          description: 'Không có user nào thiếu vân tay / khuôn mặt / thẻ / mật khẩu',
          icon: Icons.fingerprint,
        );
      case DeviceUsersOverviewFilter.onOnlineDevice:
        return (
          title: 'Không có user trên thiết bị online',
          description: 'Chưa có thiết bị online hoặc chưa có user trên các máy đang kết nối',
          icon: Icons.router,
        );
      case DeviceUsersOverviewFilter.all:
        return (
          title: 'Chưa có user',
          description: 'Thêm user hoặc đồng bộ từ nhân viên',
          icon: Icons.people,
        );
    }
  }

  ({List<String> keys, Map<String, List<DeviceUser>> groups})
      _groupUsersByDevice(List<DeviceUser> users) {
    final groups = <String, List<DeviceUser>>{};
    for (final u in users) {
      final key = u.deviceId.isEmpty ? '__none__' : u.deviceId;
      groups.putIfAbsent(key, () => []).add(u);
    }
    final deviceOrder = _devices.map((d) => d.id).toList();
    final keys = [
      ...deviceOrder.where((id) => groups.containsKey(id)),
      ...groups.keys
          .where((k) => !deviceOrder.contains(k) && k != '__none__'),
      if (groups.containsKey('__none__')) '__none__',
    ];
    return (keys: keys, groups: groups);
  }

  String _deviceGroupLabel(String deviceId, List<DeviceUser> users) {
    if (deviceId == '__none__') return 'Chưa gán máy';
    for (final d in _devices) {
      if (d.id == deviceId) return d.deviceName;
    }
    final fromUser = users.isNotEmpty ? (users.first.deviceName ?? '') : '';
    return fromUser.isNotEmpty ? fromUser : 'Thiết bị';
  }

  void _resetListPage() {
    _currentPage = 1;
  }

  void _syncEmployeeFilterAfterOrgChange() {
    if (_selectedEmployeeId == null) return;
    final stillValid =
        _employeesForFilter.any((e) => e.id == _selectedEmployeeId);
    if (!stillValid) _selectedEmployeeId = null;
  }

  void _showError(String title, String message) {
    if (!mounted) return;
    appNotification.showError(title: title, message: message);
  }

  /// Thiếu dữ liệu hoặc chưa đủ điều kiện: nhắc việc cần làm, không báo đỏ.
  void _showMissing(String title, String message) {
    if (!mounted) return;
    appNotification.showWarning(title: title, message: message);
  }

  void _showNote(String title, String message) {
    if (!mounted) return;
    appNotification.showInfo(title: title, message: message);
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    appNotification.showSuccess(
      title: 'Thành công',
      message: message,
    );
  }

  @override
  Widget build(BuildContext context) {
    final linkedCount = _deviceUsers.where((u) => u.employeeId != null).length;
    final unlinkedCount = _deviceUsers.length - linkedCount;
    final onlineDevices =
        _devices.where((d) => _isDeviceOnline(d.lastOnline)).length;
    final isMobile = Responsive.isMobile(context);

    final topActions = <Widget>[
      HrmTopBarAction(
        icon: Icons.table_chart_outlined,
        label: 'Excel',
        onPressed: _isExporting ? null : _exportToExcel,
      ),
      HrmTopBarAction(
        icon: Icons.image_outlined,
        label: 'PNG',
        onPressed: _isExporting ? null : _exportToPng,
      ),
      // «Tải từ máy», «Tải hồ sơ nhân sự», «Copy sinh trắc» nằm ở khung [_buildSyncActionsPanel]
      // (có chữ + chiều dữ liệu) — trước chỉ là icon trên thanh trên, khách không hiểu nút nào làm gì.
      if (_perm.canCreate('DeviceUser'))
        HrmTopBarAction(
          icon: Icons.person_add,
          label: _l10n.addUser,
          primary: true,
          showLabel: true,
          onPressed: _showAddUserDialog,
        ),
    ];

    return RegisterPageTopActions(
      actions: topActions,
      child: Scaffold(
        backgroundColor: HrmPageChrome.background,
        body: HrmResponsiveListLayout(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          headerSections: _buildUsersPageHeaderSections(
              linkedCount, unlinkedCount, onlineDevices),
          desktopBody: _buildUsersListDesktopBody(),
          mobileSlivers: (ctx) => _buildUsersListMobileSlivers(),
        ),
      ),
    );
  }

  Widget _buildHeaderActionBtn(
      IconData icon, String label, VoidCallback? onTap) {
    return Material(
      color: Colors.white.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: Colors.white),
              const SizedBox(width: 5),
              Text(tr(label),
                  style: const TextStyle(
                      fontSize: 11,
                      color: Colors.white,
                      fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _buildActiveOverviewFilterBanner() {
    if (!_hasActiveOverviewFilter) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: HrmPageChrome.primaryNavy.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: () => _setOverviewFilter(DeviceUsersOverviewFilter.all),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.filter_alt,
                    size: 16, color: HrmPageChrome.primaryNavy),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(tr('Đang lọc: $_overviewFilterLabel · ${_filteredUsers.length} user'),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: HrmPageChrome.primaryNavy,
                    ),
                  ),
                ),
                Text(tr('Bỏ lọc'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: HrmPageChrome.primaryNavy,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterFieldShell({required Widget child}) {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: child,
    );
  }

  bool get _narrowFilter => MediaQuery.sizeOf(context).width < Responsive.mobileBreakpoint;

  /// Chữ trong ô lọc: điện thoại hai ô một hàng, tên dài thu nhỏ vừa đủ thay vì cắt «…».
  Widget _filterText(String text) => !_narrowFilter || text.length > 26
      ? Text(text, overflow: TextOverflow.ellipsis)
      : FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(text, maxLines: 1),
        );

  Widget _idFilterDropdown({
    required String? value,
    required IconData icon,
    required String allLabel,
    required List<DropdownMenuItem<String?>> items,
    required ValueChanged<String?> onChanged,
  }) {
    return _filterFieldShell(
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: value,
          isExpanded: true,
          isDense: true,
          icon: const Icon(Icons.keyboard_arrow_down, size: 18),
          style: TextStyle(
              fontFamily: kVietnameseFontFamily,
              fontFamilyFallback: kVietnameseFontFallback,
              fontSize: 13,
              color: Theme.of(context).textTheme.bodyMedium?.color),
          items: [
            DropdownMenuItem<String?>(
              value: null,
              child: Row(
                children: [
                  if (!_narrowFilter) ...[
                    Icon(icon, size: 14, color: SboxColors.slate500),
                    const SizedBox(width: 6),
                  ],
                  Expanded(child: _filterText(tr(allLabel))),
                ],
              ),
            ),
            ...items,
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _branchFilterDropdown() {
    final ids = _branches.map((b) => b['id']?.toString()).toSet();
    final value = ids.contains(_selectedBranchId) ? _selectedBranchId : null;
    return _idFilterDropdown(
      value: value,
      icon: Icons.account_tree_outlined,
      allLabel: 'Tất cả chi nhánh',
      items: _branches
          .where((b) => (b['id']?.toString() ?? '').isNotEmpty)
          .map((b) => DropdownMenuItem<String?>(
                value: b['id']?.toString(),
                child: _filterText(trLabel(b['name']?.toString() ?? '')),
              ))
          .toList(),
      onChanged: (v) => setState(() {
        _selectedBranchId = v;
        _resetListPage();
        _syncEmployeeFilterAfterOrgChange();
      }),
    );
  }

  Widget _departmentFilterDropdown() {
    final ids = _departments.map((d) => d['id']?.toString()).toSet();
    final value =
        ids.contains(_selectedDepartmentId) ? _selectedDepartmentId : null;
    return _idFilterDropdown(
      value: value,
      icon: Icons.business_outlined,
      allLabel: _l10n.allDepartments,
      items: _departments
          .where((d) => (d['id']?.toString() ?? '').isNotEmpty)
          .map((d) => DropdownMenuItem<String?>(
                value: d['id']?.toString(),
                child: Text(trLabel(d['name']?.toString() ?? ''),
                    overflow: TextOverflow.ellipsis),
              ))
          .toList(),
      onChanged: (v) => setState(() {
        _selectedDepartmentId = v;
        _resetListPage();
        _syncEmployeeFilterAfterOrgChange();
      }),
    );
  }

  Widget _employeeFilterDropdown() {
    final emps = _employeesForFilter;
    final value =
        emps.any((e) => e.id == _selectedEmployeeId) ? _selectedEmployeeId : null;
    return _idFilterDropdown(
      value: value,
      icon: Icons.person_outline,
      allLabel: _l10n.allEmployees,
      items: emps.map((e) {
        final label = [
          if (e.employeeCode.isNotEmpty) e.employeeCode,
          if (e.fullName.isNotEmpty) e.fullName,
        ].join(' · ');
        return DropdownMenuItem<String?>(
          value: e.id,
          child: Text(tr(label), overflow: TextOverflow.ellipsis),
        );
      }).toList(),
      onChanged: (v) => setState(() {
        _selectedEmployeeId = v;
        _resetListPage();
      }),
    );
  }

  Widget _deviceFilterDropdown() {
    final value =
        _devices.any((d) => d.id == _selectedDeviceId) ? _selectedDeviceId : null;
    return _filterFieldShell(
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: value,
          isExpanded: true,
          isDense: true,
          icon: const Icon(Icons.keyboard_arrow_down, size: 18),
          style: TextStyle(
              fontFamily: kVietnameseFontFamily,
              fontFamilyFallback: kVietnameseFontFallback,
              fontSize: 13,
              color: Theme.of(context).textTheme.bodyMedium?.color),
          items: [
            DropdownMenuItem<String?>(
              value: null,
              child: Row(
                children: [
                  Icon(Icons.devices, size: 14, color: SboxColors.slate500),
                  const SizedBox(width: 6),
                  Text(tr(_l10n.allDevices)),
                ],
              ),
            ),
            ..._devices.map((d) => DropdownMenuItem<String?>(
                  value: d.id,
                  child: Row(
                    children: [
                      Icon(Icons.circle,
                          size: 8,
                          color: _isDeviceOnline(d.lastOnline)
                              ? HrmPageChrome.primaryNavy
                              : SboxColors.slate400),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(
                              '${d.deviceName} (${d.serialNumber})',
                              overflow: TextOverflow.ellipsis)),
                    ],
                  ),
                )),
          ],
          selectedItemBuilder: (context) => [
            Row(
              children: [
                if (!_narrowFilter) ...[
                  Icon(Icons.devices,
                      size: 14, color: Theme.of(context).primaryColor),
                  const SizedBox(width: 6),
                ],
                Expanded(child: _filterText(tr(_l10n.allDevices))),
              ],
            ),
            ..._devices.map((d) => Row(
                  children: [
                    Icon(Icons.circle,
                        size: 8,
                        color: _isDeviceOnline(d.lastOnline)
                            ? HrmPageChrome.primaryNavy
                            : SboxColors.slate400),
                    const SizedBox(width: 6),
                    Expanded(
                        child: Text(
                            '${d.deviceName} (${d.serialNumber})',
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13))),
                  ],
                )),
          ],
          onChanged: (v) async {
            setState(() {
              _selectedDeviceId = v;
              _resetListPage();
            });
            await _loadDeviceUsers();
          },
        ),
      ),
    );
  }

  Widget _searchFilterField() {
    return Container(
      height: 36,
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: TextField(
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: tr(_l10n.search),
          hintStyle: const TextStyle(fontSize: 13, color: SboxColors.slate400),
          prefixIcon:
              const Icon(Icons.search, size: 18, color: SboxColors.slate400),
          suffixIcon: _searchQuery.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear, size: 16),
                  onPressed: () => setState(() {
                    _searchQuery = '';
                    _resetListPage();
                  }),
                )
              : null,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onChanged: (value) => setState(() {
          _searchQuery = value;
          _resetListPage();
        }),
      ),
    );
  }

  Widget _userCountChip({bool compact = false}) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 12, vertical: 6),
      decoration: BoxDecoration(
        color: Theme.of(context).primaryColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.fingerprint,
              color: Theme.of(context).primaryColor, size: 16),
          SizedBox(width: compact ? 4 : 6),
          Text(
            tr(compact
                ? '${_filteredUsers.length}'
                : '${_filteredUsers.length} user'),
            style: TextStyle(
              color: Theme.of(context).primaryColor,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isFilterMobile =
              constraints.maxWidth < Responsive.mobileBreakpoint;
          final showBranch = _branches.isNotEmpty;
          final showDept = _departments.isNotEmpty;
          final showEmployee = _employees.isNotEmpty;

          Widget pair(Widget a, Widget b) => Row(
                children: [
                  Expanded(child: a),
                  const SizedBox(width: 8),
                  Expanded(child: b),
                ],
              );

          if (isFilterMobile) {
            return Column(
              children: [
                if (showBranch && showDept) ...[
                  pair(_branchFilterDropdown(), _departmentFilterDropdown()),
                  const SizedBox(height: 8),
                ] else if (showBranch) ...[
                  _branchFilterDropdown(),
                  const SizedBox(height: 8),
                ] else if (showDept) ...[
                  _departmentFilterDropdown(),
                  const SizedBox(height: 8),
                ],
                if (showEmployee) ...[
                  pair(_employeeFilterDropdown(), _deviceFilterDropdown()),
                  const SizedBox(height: 8),
                ] else ...[
                  _deviceFilterDropdown(),
                  const SizedBox(height: 8),
                ],
                Row(
                  children: [
                    Expanded(child: _searchFilterField()),
                    const SizedBox(width: 8),
                    _userCountChip(compact: true),
                  ],
                ),
              ],
            );
          }

          return Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (showBranch)
                SizedBox(width: 200, child: _branchFilterDropdown()),
              if (showDept)
                SizedBox(width: 200, child: _departmentFilterDropdown()),
              if (showEmployee)
                SizedBox(width: 220, child: _employeeFilterDropdown()),
              SizedBox(width: 240, child: _deviceFilterDropdown()),
              SizedBox(width: 220, child: _searchFilterField()),
              _userCountChip(),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _buildUsersPageHeaderSections(
      int linkedCount, int unlinkedCount, int onlineDevices) {
    return [
      _buildSyncActionsPanel(),
      const SizedBox(height: 12),
      _buildUsersOverviewSection(linkedCount, unlinkedCount, onlineDevices),
      const SizedBox(height: 12),
    ];
  }

  /// Ba thao tác đồng bộ với máy chấm công — ghi rõ chữ, chiều dữ liệu và tác dụng.
  Widget _buildSyncActionsPanel() {
    final canWrite = _perm.canCreate('DeviceUser') || _perm.canEdit('DeviceUser');
    final items = <_SyncActionInfo>[
      _SyncActionInfo(
        icon: Icons.download_rounded,
        title: 'Tải từ máy về SBOX',
        direction: 'Máy chấm công → SBOX',
        description:
            'Lấy danh sách nhân viên, số vân tay / khuôn mặt đang có trên máy về đây. Không thay đổi gì trên máy.',
        onTap: _downloadUsersFromDevice,
      ),
      if (canWrite)
        _SyncActionInfo(
          icon: Icons.upload_rounded,
          title: 'Tải hồ sơ nhân sự xuống máy',
          direction: 'Hồ sơ nhân sự → Máy chấm công',
          description:
              'Tạo trên máy những nhân viên chưa có (mã PIN, tên). Người đã có trên máy giữ nguyên; vân tay / khuôn mặt đăng ký sau.',
          onTap: _uploadEmployeesToDevice,
        ),
      if (canWrite)
        _SyncActionInfo(
          icon: Icons.fingerprint,
          title: 'Copy sinh trắc sang máy khác',
          direction: 'Máy nguồn → Máy đích',
          description:
              'Chép vân tay, khuôn mặt của nhân viên sang máy khác cùng cửa hàng. Máy nguồn giữ nguyên; người đã có trên máy đích bị ghi đè.',
          onTap: () => _showCopyBiometricsDialog(),
          warn: true,
        ),
    ];
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final tiles = [for (final i in items) _buildSyncActionTile(i, narrow: narrow)];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 6),
          child: Text(
            tr('Đồng bộ nhân viên với máy chấm công'),
            style: vietnameseTextStyle(const TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: SboxColors.slate700)),
          ),
        ),
        if (narrow)
          ...[
            for (var i = 0; i < tiles.length; i++) ...[
              if (i > 0) const SizedBox(height: 6),
              tiles[i],
            ],
          ]
        else
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < tiles.length; i++) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: tiles[i]),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildSyncActionTile(_SyncActionInfo a, {required bool narrow}) {
    final accent = a.warn ? SboxColors.warning : SboxColors.brand600;
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: SboxColors.slate200),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: a.onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: narrow ? 10 : 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(a.icon, size: 20, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tr(a.title),
                      style: vietnameseTextStyle(const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700, color: SboxColors.slate900)),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      tr(a.direction),
                      style: vietnameseTextStyle(
                          TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: accent)),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      tr(a.description),
                      style: vietnameseTextStyle(const TextStyle(
                          fontSize: 12, height: 1.35, color: SboxColors.slate600)),
                    ),
                  ],
                ),
              ),
              if (narrow)
                const Padding(
                  padding: EdgeInsets.only(left: 4, top: 8),
                  child: Icon(Icons.chevron_right, size: 20, color: SboxColors.slate400),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUsersOverviewSection(
      int linkedCount, int unlinkedCount, int onlineDevices) {
    return HrmCollapsibleOverview(
      expanded: _showOverviewPanel,
      onToggle: () =>
          setState(() => _showOverviewPanel = !_showOverviewPanel),
      subtitle: _hasActiveOverviewFilter ? hrmOverviewSummary(['Đang lọc', _overviewFilterLabel]) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildUsersStatsRow(linkedCount, unlinkedCount, onlineDevices),
          if (_buildActiveOverviewFilterBanner() != null) ...[
            const SizedBox(height: 8),
            _buildActiveOverviewFilterBanner()!,
          ],
          const SizedBox(height: 10),
          _buildFilters(),
        ],
      ),
    );
  }

  /// Thẻ KPI — bấm để lọc danh sách (bấm lại để bỏ lọc).
  Widget _buildUsersStatsRow(
      int linkedCount, int unlinkedCount, int onlineDevices) {
    final noCred = _deviceUsers.where(_hasNoCredential).length;
    final notOnDevice = _employeesNotOnDevice.length;
    final offline = _devices.length - onlineDevices;
    String sel(DeviceUsersOverviewFilter f, String note) =>
        _overviewFilter == f && f != DeviceUsersOverviewFilter.all ? 'Đang lọc — bấm để bỏ' : note;
    return SboxKpiStrip(maxColumns: 6, items: [
      SboxKpi(
        label: _l10n.totalUsers,
        value: '${_deviceUsers.length}',
        icon: Icons.people_outline,
        tone: SboxTone.brand,
        note: '${_devices.length} máy chấm công',
        onTap: () => _setOverviewFilter(DeviceUsersOverviewFilter.all),
      ),
      SboxKpi(
        label: _l10n.linkedUsers,
        value: '$linkedCount',
        icon: Icons.link,
        tone: SboxTone.success,
        note: sel(DeviceUsersOverviewFilter.linked, 'Đã gắn hồ sơ nhân sự'),
        onTap: () => _setOverviewFilter(DeviceUsersOverviewFilter.linked),
      ),
      SboxKpi(
        label: _l10n.unlinkedUsers,
        value: '$unlinkedCount',
        icon: Icons.link_off,
        tone: unlinkedCount > 0 ? SboxTone.warning : SboxTone.success,
        note: sel(DeviceUsersOverviewFilter.unlinked, unlinkedCount > 0 ? 'Công chưa vào bảng lương' : 'Đầy đủ'),
        onTap: () => _setOverviewFilter(DeviceUsersOverviewFilter.unlinked),
      ),
      SboxKpi(
        label: 'Chưa có vân tay / mặt',
        value: '$noCred',
        icon: Icons.fingerprint,
        tone: noCred > 0 ? SboxTone.danger : SboxTone.success,
        note: sel(DeviceUsersOverviewFilter.noBiometric, noCred > 0 ? 'Không chấm công được' : 'Đầy đủ'),
        onTap: () => _setOverviewFilter(DeviceUsersOverviewFilter.noBiometric),
      ),
      SboxKpi(
        label: 'NV chưa có trên máy',
        value: '$notOnDevice',
        icon: Icons.person_add_alt_1_outlined,
        // Chưa có máy nào: trước ghi «Bấm để đồng bộ lên máy» / «Tất cả đang kết nối» (0/0) gây hiểu nhầm.
        tone: _devices.isEmpty ? SboxTone.neutral : (notOnDevice > 0 ? SboxTone.warning : SboxTone.success),
        note: _devices.isEmpty ? 'Chưa có máy chấm công' : (notOnDevice > 0 ? 'Bấm để đồng bộ lên máy' : 'Đã có đủ'),
        onTap: notOnDevice > 0 && _devices.isNotEmpty ? _showSyncEmployeeDialog : null,
      ),
      SboxKpi(
        label: _l10n.onlineDevices,
        value: '$onlineDevices/${_devices.length}',
        icon: Icons.router,
        tone: _devices.isEmpty ? SboxTone.neutral : (offline > 0 ? SboxTone.warning : SboxTone.success),
        note: sel(DeviceUsersOverviewFilter.onOnlineDevice, _devices.isEmpty
            ? 'Chưa có máy chấm công'
            : (offline > 0 ? '$offline máy mất kết nối' : 'Tất cả đang kết nối')),
        onTap: () => _setOverviewFilter(DeviceUsersOverviewFilter.onOnlineDevice),
      ),
    ]);
  }

  Widget _buildUsersListDesktopBody() {
    if (_isLoading) {
      return LoadingWidget(message: tr('Đang tải...'));
    }
    if (_devices.isEmpty) {
      return const EmptyState(
        icon: Icons.devices,
        title: 'Chưa có thiết bị',
        description: 'Hãy kết nối máy chấm công trước',
      );
    }
    if (_filteredUsers.isEmpty) {
      return _buildUsersListEmptyState();
    }
    return _buildUsersList();
  }

  Widget _buildUsersListEmptyState() {
    if (_deviceUsers.isEmpty) {
      return EmptyState(
        icon: Icons.people,
        title: 'Chưa có user',
        description: 'Thêm user hoặc đồng bộ từ nhân viên',
        actionLabel: _l10n.addUser,
        onAction: _showAddUserDialog,
      );
    }
    if (_searchQuery.isNotEmpty || _hasOrgFilter) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'Không tìm thấy user',
        description: 'Thử từ khóa khác hoặc bỏ bộ lọc',
      );
    }
    if (_hasActiveOverviewFilter) {
      final empty = _emptyStateForOverviewFilter();
      return EmptyState(
        icon: empty.icon,
        title: empty.title,
        description: empty.description,
      );
    }
    return EmptyState(
      icon: Icons.people,
      title: 'Chưa có user',
      description: 'Thêm user hoặc đồng bộ từ nhân viên',
      actionLabel: _l10n.addUser,
      onAction: _showAddUserDialog,
    );
  }

  List<Widget> _buildUsersListMobileSlivers() {
    if (_isLoading) {
      return [
        HrmScrollSlivers.fillRemaining(
            child: LoadingWidget(message: tr('Đang tải...'))),
      ];
    }
    if (_devices.isEmpty) {
      return [
        HrmScrollSlivers.fillRemaining(
          child: const EmptyState(
            icon: Icons.devices,
            title: 'Chưa có thiết bị',
            description: 'Hãy kết nối máy chấm công trước',
          ),
        ),
      ];
    }
    if (_filteredUsers.isEmpty) {
      return [
        HrmScrollSlivers.fillRemaining(child: _buildUsersListEmptyState()),
      ];
    }
    return _mobileUserListSlivers(_filteredUsers);
  }

  List<Widget> _mobileUserListSlivers(List<DeviceUser> users) {
    const pad = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
    final grouped = _groupUsersByDevice(users);
    final children = <Widget>[];
    for (final key in grouped.keys) {
      final group = grouped.groups[key]!;
      children.add(_buildDeviceGroupHeader(
          _deviceGroupLabel(key, group), group.length));
      for (final user in group) {
        children.add(_buildMobileUserCard(user));
      }
    }
    return [HrmScrollSlivers.childList(children: children, padding: pad)];
  }

  Widget _buildUsersList() {
    final allFiltered = _filteredUsers;
    final isMobile = Responsive.isMobile(context);
    final totalPages = (allFiltered.length / _pageSize).ceil();
    if (_currentPage > totalPages && totalPages > 0) _currentPage = totalPages;
    final startIndex = isMobile ? 0 : (_currentPage - 1) * _pageSize;
    final endIndex = isMobile
        ? allFiltered.length
        : (startIndex + _pageSize).clamp(0, allFiltered.length);
    final displayedUsers = allFiltered.sublist(startIndex, endIndex);

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Column(
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth < Responsive.mobileBreakpoint) {
                    return _buildMobileUserList(displayedUsers);
                  }
                  return RepaintBoundary(
                    key: _tableKey,
                    child: SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints:
                            BoxConstraints(minWidth: constraints.maxWidth),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: ConstrainedBox(
                            constraints:
                                BoxConstraints(minWidth: constraints.maxWidth),
                            child: DataTable(
                              headingRowColor: WidgetStateProperty.all(
                                  SboxColors.slate50),
                              dataRowColor:
                                  WidgetStateProperty.resolveWith<Color?>(
                                      (states) {
                                if (states.contains(WidgetState.hovered)) {
                                  return SboxColors.slate100;
                                }
                                return null;
                              }),
                              dividerThickness: 0.5,
                              showCheckboxColumn: false,
                              headingRowHeight: 44,
                              dataRowMinHeight: 42,
                              dataRowMaxHeight: 48,
                              columns: [
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr('Photo'),
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr('ID'),
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr(_l10n.privilege),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr(_l10n.deviceName),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr(_l10n.nameOnDevice),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr(_l10n.employeeName),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr(_l10n.password),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr(_l10n.cardCode),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr('Vân tay'),
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                                DataColumn(
                                    label: Expanded(
                                        child: Text(tr('Khuôn mặt'),
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: SboxColors.slate500)))),
                              ],
                              rows: _buildDesktopRows(displayedUsers),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            if (totalPages > 1 && !isMobile)
              _buildPagination(totalPages, allFiltered.length),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileUserList(List<DeviceUser> users) {
    final grouped = _groupUsersByDevice(users);
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      children: [
        for (final key in grouped.keys) ...[
          _buildDeviceGroupHeader(
              _deviceGroupLabel(key, grouped.groups[key]!),
              grouped.groups[key]!.length),
          for (final user in grouped.groups[key]!) _buildMobileUserCard(user),
        ],
      ],
    );
  }

  Widget _buildMobileUserCard(DeviceUser user) {
    final avatarUrl = _getEmployeeAvatarUrl(user);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: SboxColors.slate200),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.05),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _showUserActionsDialog(user),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundImage: avatarUrl != null
                          ? _apiService.storeImageProvider(avatarUrl)
                          : null,
                      onBackgroundImageError:
                          avatarUrl != null ? (_, __) {} : null,
                      backgroundColor: SboxColors.slate200,
                      child: avatarUrl == null
                          ? Text(
                              tr(user.name.isNotEmpty
                                  ? user.name[0].toUpperCase()
                                  : '?'),
                              style: TextStyle(
                                  color: SboxColors.slate600,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14))
                          : null,
                    ),
                    const SizedBox(height: 6),
                    _buildPrivilegeChip(user.privilege, compact: true),
                  ],
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr(user.name.isNotEmpty ? user.name : 'User ${user.pin}'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                          tr([user.pin, user.deviceName ?? '']
                              .where((s) => s.isNotEmpty)
                              .join(' · ')),
                          style: const TextStyle(
                              color: SboxColors.slate500, fontSize: 12),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 4),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            user.employeeId != null
                                ? Icons.link
                                : Icons.link_off,
                            size: 14,
                            color: user.employeeId != null
                                ? SboxColors.success
                                : HrmPageChrome.chipMid,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              tr(user.employeeId != null
                                  ? _getFullEmployeeName(user)
                                  : (_l10n.notLinked)),
                              style: TextStyle(
                                fontSize: 12,
                                color: user.employeeId != null
                                    ? SboxColors.success
                                    : HrmPageChrome.chipMid,
                                fontWeight: user.employeeId != null
                                    ? FontWeight.w500
                                    : FontWeight.normal,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Row(children: [
                        Icon(Icons.lock_outline,
                            size: 12,
                            color: user.password != null &&
                                    user.password!.isNotEmpty
                                ? SboxColors.success
                                : SboxColors.slate300),
                        const SizedBox(width: 2),
                        Text(tr('MK'),
                            style: TextStyle(
                                fontSize: 10,
                                color: user.password != null &&
                                        user.password!.isNotEmpty
                                    ? SboxColors.success
                                    : SboxColors.slate400)),
                        const SizedBox(width: 8),
                        Icon(Icons.credit_card,
                            size: 12,
                            color: user.cardNumber != null &&
                                    user.cardNumber!.isNotEmpty
                                ? HrmPageChrome.chipMid
                                : SboxColors.slate300),
                        const SizedBox(width: 2),
                        Text(tr('Thẻ'),
                            style: TextStyle(
                                fontSize: 10,
                                color: user.cardNumber != null &&
                                        user.cardNumber!.isNotEmpty
                                    ? HrmPageChrome.chipMid
                                    : SboxColors.slate400)),
                        const SizedBox(width: 8),
                        Icon(Icons.fingerprint,
                            size: 12,
                            color: user.fingerprintReady
                                ? HrmPageChrome.chipMid
                                : user.fingerprintSyncing
                                    ? SboxColors.warning
                                    : SboxColors.slate300),
                        const SizedBox(width: 2),
                        Text(tr(user.fingerprintStatusLabel),
                            style: TextStyle(
                                fontSize: 10,
                                color: user.fingerprintReady
                                    ? HrmPageChrome.chipMid
                                    : user.fingerprintSyncing
                                        ? SboxColors.warning
                                        : SboxColors.slate400)),
                        const SizedBox(width: 8),
                        Icon(Icons.face,
                            size: 12,
                            color: user.faceCount > 0
                                ? HrmPageChrome.chipMid
                                : SboxColors.slate300),
                        const SizedBox(width: 2),
                        Text(trAs('${user.faceCount} KM', '${user.faceCount} khuôn mặt'),
                            style: TextStyle(
                                fontSize: 10,
                                color: user.faceCount > 0
                                    ? HrmPageChrome.chipMid
                                    : SboxColors.slate400)),
                      ]),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(Icons.chevron_right,
                      size: 18, color: SboxColors.slate400),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceGroupHeader(String deviceName, int count) {
    final primary = Theme.of(context).primaryColor;
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: LayoutBuilder(builder: (context, c) => Row(
        children: [
          Container(
            constraints: BoxConstraints(maxWidth: c.maxWidth - 24),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: primary.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.router, size: 15, color: primary),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    trLabel(deviceName),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                      color: primary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    tr('$count'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
              child: Divider(
                  color: primary.withValues(alpha: 0.25), thickness: 1)),
        ],
      )),
    );
  }

  List<DataRow> _buildDesktopRows(List<DeviceUser> users) {
    const int colCount = 10;
    final grouped = _groupUsersByDevice(users);
    final primary = Theme.of(context).primaryColor;
    final List<DataRow> rows = [];
    for (final key in grouped.keys) {
      final group = grouped.groups[key] ?? [];
      final label = _deviceGroupLabel(key, group);
      rows.add(DataRow(
        color: WidgetStateProperty.all(primary.withValues(alpha: 0.07)),
        cells: [
          DataCell(Row(children: [
            Icon(Icons.router, size: 14, color: primary),
            const SizedBox(width: 6),
            Text(tr(label),
                style: TextStyle(
                    fontWeight: FontWeight.bold, color: primary, fontSize: 13)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                  color: primary, borderRadius: BorderRadius.circular(10)),
              child: Text(tr('${group.length}'),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.bold)),
            ),
          ])),
          ...List.generate(colCount - 1, (_) => const DataCell(SizedBox())),
        ],
      ));
      rows.addAll(_buildUserDataRows(group));
    }
    return rows;
  }

  List<DataRow> _buildUserDataRows(List<DeviceUser> users) {
    return users.map((user) {
      final avatarUrl = _getEmployeeAvatarUrl(user);
      return DataRow(
        onSelectChanged: (_) => _showUserActionsDialog(user),
        cells: [
          DataCell(Center(
            child: CircleAvatar(
              radius: 18,
              backgroundImage:
                  avatarUrl != null
                      ? _apiService.storeImageProvider(avatarUrl)
                      : null,
              onBackgroundImageError: avatarUrl != null ? (_, __) {} : null,
              backgroundColor: SboxColors.slate200,
              child: avatarUrl == null
                  ? Text(
                      tr(user.name.isNotEmpty ? user.name[0].toUpperCase() : '?'),
                      style: TextStyle(
                          color: SboxColors.slate600, fontWeight: FontWeight.bold))
                  : null,
            ),
          )),
          DataCell(Center(child: Text(tr(user.pin)))),
          DataCell(Center(child: _buildPrivilegeChip(user.privilege))),
          DataCell(Center(child: Text(trLabel(user.deviceName ?? '-')))),
          DataCell(Center(child: Text(trName(user.name)))),
          DataCell(Center(
            child: user.employeeName != null
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.link, size: 14, color: SboxColors.okSwatch),
                    const SizedBox(width: 4),
                    Text(trName(_getFullEmployeeName(user)),
                        style: const TextStyle(color: SboxColors.okSwatch)),
                  ])
                : Text(tr('-'), style: TextStyle(color: SboxColors.slate500)),
          )),
          DataCell(Center(child: Text(tr(user.password ?? '-')))),
          DataCell(Center(child: Text(tr(user.cardNumber ?? '-')))),
          DataCell(Center(
              child: Text(tr(user.fingerprintReady
                      ? '${user.copyableFingerprintCount}'
                      : user.fingerprintSyncing
                          ? '…'
                          : '0'),
                  style: TextStyle(
                      color: user.fingerprintReady
                          ? HrmPageChrome.chipMid
                          : user.fingerprintSyncing
                              ? SboxColors.warning
                              : SboxColors.slate500)))),
          DataCell(Center(
              child: Text(tr('${user.faceCount}'),
                  style: TextStyle(
                      color: user.faceCount > 0
                          ? HrmPageChrome.chipMid
                          : SboxColors.slate500)))),
        ],
      );
    }).toList();
  }

  Widget _buildPagination(int totalPages, int totalItems) {
    final primary = Theme.of(context).primaryColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: SboxColors.slate200)),
      ),
      child: Builder(builder: (context) {
        final isMobile = Responsive.isMobile(context);
        final infoChip = Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: SboxColors.successSoft,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(tr('Hiển thị ${(_currentPage - 1) * _pageSize + 1}-${(_currentPage * _pageSize).clamp(0, totalItems)} / $totalItems'),
            style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: SboxColors.success),
          ),
        );
        final pageSizeSelector = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(tr('Hiển thị:'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate500)),
            const SizedBox(width: 8),
            Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: SboxColors.slate50,
                border: Border.all(color: SboxColors.slate200),
                borderRadius: BorderRadius.circular(10),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<int>(
                  value: _pageSize,
                  isDense: true,
                  style: TextStyle(fontFamily: kVietnameseFontFamily, fontFamilyFallback: kVietnameseFontFallback, fontSize: 13, color: SboxColors.slate800),
                  items: _pageSizeOptions
                      .map((s) => DropdownMenuItem(value: s, child: Text(tr('$s'))))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) {
                      setState(() {
                        _pageSize = v;
                        _currentPage = 1;
                      });
                    }
                  },
                ),
              ),
            ),
          ],
        );
        final pageNav = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildPageNavBtn(Icons.first_page, _currentPage > 1,
                () => setState(() => _currentPage = 1)),
            const SizedBox(width: 4),
            _buildPageNavBtn(Icons.chevron_left, _currentPage > 1,
                () => setState(() => _currentPage--)),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              decoration: BoxDecoration(
                color: primary,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                tr('$_currentPage / $totalPages'),
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.white),
              ),
            ),
            const SizedBox(width: 8),
            _buildPageNavBtn(Icons.chevron_right, _currentPage < totalPages,
                () => setState(() => _currentPage++)),
            const SizedBox(width: 4),
            _buildPageNavBtn(Icons.last_page, _currentPage < totalPages,
                () => setState(() => _currentPage = totalPages)),
          ],
        );
        if (isMobile) {
          return Column(children: [
            infoChip,
            const SizedBox(height: 8),
            pageSizeSelector,
            const SizedBox(height: 8),
            pageNav
          ]);
        }
        return Row(children: [
          infoChip,
          const SizedBox(width: 16),
          pageSizeSelector,
          const Spacer(),
          pageNav
        ]);
      }),
    );
  }

  Widget _buildPageNavBtn(IconData icon, bool enabled, VoidCallback onTap) {
    return Material(
      color: enabled ? SboxColors.slate100 : SboxColors.slate50,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon,
              size: 18,
              color:
                  enabled ? SboxColors.slate600 : SboxColors.slate300),
        ),
      ),
    );
  }

  void _showUserActionsDialog(DeviceUser user) {
    final infoCard = Card(
      color: SboxColors.slate500.withValues(alpha: 0.1),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            _buildInfoRow(Icons.devices, 'Thiết bị', user.deviceName ?? '-'),
            _buildInfoRow(Icons.credit_card, 'Mã thẻ', user.cardNumber ?? '-'),
            _buildInfoRow(Icons.lock, 'Mật khẩu', user.password ?? '-'),
            _buildInfoRow(
              Icons.person,
              'Liên kết NV',
              user.employeeName ?? 'Chưa liên kết',
              valueColor:
                  user.employeeName != null ? SboxColors.okSwatch : Colors.orange,
            ),
          ],
        ),
      ),
    );

    final actionsList = <Widget>[
      if (_perm.canEdit('DeviceUser')) ...[
        ListTile(
          leading: const CircleAvatar(
            backgroundColor: SboxColors.brand500,
            child: Icon(Icons.edit, color: Colors.white, size: 20),
          ),
          title: Text(tr(_l10n.editInfo)),
          subtitle: Text(tr('Sửa tên, mã thẻ, mật khẩu, quyền')),
          onTap: () {
            Navigator.pop(context);
            _showEditUserDialog(user);
          },
        ),
        ListTile(
          leading: const CircleAvatar(
            backgroundColor: Colors.purple,
            child: Icon(Icons.fingerprint, color: Colors.white, size: 20),
          ),
          title: Text(tr('Quản lý vân tay')),
          subtitle: Text(tr('Thêm, xóa dấu vân tay')),
          onTap: () {
            Navigator.pop(context);
            _showFingerprintDialog(user);
          },
        ),
        ListTile(
          leading: const CircleAvatar(
            backgroundColor: SboxColors.okSwatch,
            child: Icon(Icons.face, color: Colors.white, size: 20),
          ),
          title: Text(tr('Quản lý khuôn mặt')),
          subtitle: Text(tr('Thêm, xóa khuôn mặt')),
          onTap: () {
            Navigator.pop(context);
            _showFaceDialog(user);
          },
        ),
        ListTile(
          leading: const CircleAvatar(
            backgroundColor: (SboxColors.isBoss ? SboxColors.brandSwatch : Colors.indigo),
            child: Icon(Icons.copy_all, color: Colors.white, size: 20),
          ),
          title: Text(tr('Copy sinh trắc sang máy khác')),
          subtitle: Text(tr('Đẩy vân tay / khuôn mặt của NV này')),
          onTap: () {
            Navigator.pop(context);
            _showCopyBiometricsDialog(preselectedUser: user);
          },
        ),
        ListTile(
          leading: CircleAvatar(
            backgroundColor:
                user.employeeId != null ? SboxColors.okSwatch : Colors.orange,
            child: const Icon(Icons.link, color: Colors.white, size: 20),
          ),
          title: Text(tr(user.employeeId != null
              ? 'Đổi liên kết nhân viên'
              : 'Gán với nhân sự')),
          subtitle: Text(tr(user.employeeId != null
              ? 'Đang liên kết: ${user.employeeName}'
              : 'Liên kết với nhân viên trong hệ thống')),
          onTap: () {
            Navigator.pop(context);
            _showLinkEmployeeDialog(user);
          },
        ),
      ],
      if (_perm.canDelete('DeviceUser'))
        ListTile(
          leading: const CircleAvatar(
            backgroundColor: Colors.red,
            child: Icon(Icons.delete, color: Colors.white, size: 20),
          ),
          title:
              Text(tr('Xóa người dùng'), style: TextStyle(color: Colors.red)),
          subtitle: Text(tr('Xóa khỏi máy chấm công')),
          onTap: () {
            Navigator.pop(context);
            _confirmDeleteUser(user);
          },
        ),
    ];

    // AppResponsiveDialog: mobile/tablet = full-screen + scroll; desktop = dialog scroll.
    // Tránh AlertDialog Column không cuộn → màn hình thấp không bấm được "Xóa người dùng".
    AppResponsiveDialog.show(
      context: context,
      title: user.name.isNotEmpty ? user.name : 'User ${user.pin}',
      icon: Icons.person_outline,
      maxWidth: 420,
      scrollable: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor:
                    Theme.of(context).primaryColor.withValues(alpha: 0.2),
                child: Text(
                  tr(user.name.isNotEmpty ? user.name[0].toUpperCase() : user.pin),
                  style: TextStyle(
                      color: Theme.of(context).primaryColor,
                      fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  tr('PIN: ${user.pin} | ${user.privilegeText}'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          infoCard,
          const SizedBox(height: 8),
          ...actionsList,
        ],
      ),
    );
  }

  Widget _buildInfoRow(IconData icon, String label, String value,
      {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(icon, size: 16, color: SboxColors.slate600),
          const SizedBox(width: 8),
          SizedBox(
            width: 80,
            child: Text(tr(label),
                style: TextStyle(color: SboxColors.slate600, fontSize: 12)),
          ),
          Expanded(
            child: Text(
              tr(value),
              style: TextStyle(fontWeight: FontWeight.w500, color: valueColor),
            ),
          ),
        ],
      ),
    );
  }

  void _showFingerprintDialog(DeviceUser user) {
    int? selectedFinger; // Ngón đang chọn
    List<int> enrolledFingers = []; // Danh sách ngón đã đăng ký
    bool isLoading = true;
    bool loadStarted = false; // Tránh gọi API trùng lặp

    final fingerNames = [
      'Ngón cái phải',
      'Ngón trỏ phải',
      'Ngón giữa phải',
      'Ngón áp út phải',
      'Ngón út phải',
      'Ngón cái trái',
      'Ngón trỏ trái',
      'Ngón giữa trái',
      'Ngón áp út trái',
      'Ngón út trái',
    ];

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          // Load fingerprints từ DB khi mở dialog
          if (isLoading && !loadStarted) {
            loadStarted = true;
            _apiService.getFingerprints(user.id).then((fingerprints) {
              debugPrint('Loaded fingerprints from DB: $fingerprints');
              if (context.mounted) {
                setDialogState(() {
                  enrolledFingers = fingerprints.map((f) {
                    final index = f['fingerIndex'] ?? f['FingerIndex'];
                    return index as int;
                  }).toList();
                  debugPrint('Enrolled fingers: $enrolledFingers');
                  isLoading = false;
                });
              }
            }).catchError((e) {
              debugPrint('Error loading fingerprints: $e');
              if (context.mounted) {
                setDialogState(() => isLoading = false);
              }
            });
          }

          // Widget cho từng ngón tay - thiết kế mới đẹp hơn
          Widget buildFinger(int index, String shortName,
              {double height = 50, bool isThumb = false}) {
            final isEnrolled = enrolledFingers.contains(index);
            final isSelected = selectedFinger == index;

            return GestureDetector(
              onTap: () => setDialogState(() => selectedFinger = index),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Ngón tay
                    Container(
                      width: isThumb ? 38 : 32,
                      height: height,
                      decoration: BoxDecoration(
                        gradient: isEnrolled
                            ? LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  SboxColors.okSwatch.shade400,
                                  SboxColors.okSwatch.shade600,
                                ],
                              )
                            : LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: isSelected
                                    ? [
                                        Colors.purple.shade300,
                                        Colors.purple.shade500
                                      ]
                                    : [
                                        SboxColors.slate300,
                                        SboxColors.slate400
                                      ],
                              ),
                        borderRadius: BorderRadius.only(
                          topLeft: Radius.circular(isThumb ? 16 : 14),
                          topRight: Radius.circular(isThumb ? 16 : 14),
                          bottomLeft: const Radius.circular(6),
                          bottomRight: const Radius.circular(6),
                        ),
                        border: isSelected
                            ? Border.all(
                                color: Colors.purple.shade700, width: 2.5)
                            : Border.all(
                                color: isEnrolled
                                    ? SboxColors.okSwatch.shade700
                                    : SboxColors.slate500,
                                width: 1),
                        boxShadow: [
                          if (isSelected) ...[
                            BoxShadow(
                              color: Colors.purple.withValues(alpha: 0.4),
                              blurRadius: 10,
                              spreadRadius: 2,
                            ),
                          ] else if (isEnrolled) ...[
                            BoxShadow(
                              color: SboxColors.okSwatch.withValues(alpha: 0.3),
                              blurRadius: 6,
                              spreadRadius: 1,
                            ),
                          ],
                        ],
                      ),
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          // Fingerprint icon khi đã đăng ký
                          if (isEnrolled)
                            Icon(
                              Icons.fingerprint,
                              color: Colors.white.withValues(alpha: 0.9),
                              size: isThumb ? 22 : 18,
                            ),
                          // Đường vân tay giả
                          if (!isEnrolled)
                            Positioned(
                              top: 8,
                              child: Column(
                                children: List.generate(
                                    3,
                                    (i) => Container(
                                          margin: const EdgeInsets.symmetric(
                                              vertical: 2),
                                          width: isThumb ? 20 : 16,
                                          height: 1.5,
                                          decoration: BoxDecoration(
                                            color: isSelected
                                                ? Colors.purple.shade200
                                                : SboxColors.slate500
                                                    .withValues(alpha: 0.5),
                                            borderRadius:
                                                BorderRadius.circular(1),
                                          ),
                                        )),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    // Tên ngón tay
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 2),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? Colors.purple.withValues(alpha: 0.15)
                            : isEnrolled
                                ? SboxColors.okSwatch.withValues(alpha: 0.1)
                                : Colors.transparent,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        tr(shortName),
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.w500,
                          color: isSelected
                              ? Colors.purple.shade700
                              : isEnrolled
                                  ? SboxColors.okSwatch.shade700
                                  : SboxColors.slate600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          // Widget bàn tay
          Widget buildHand(bool isLeftHand) {
            final fingers = isLeftHand
                ? [
                    (index: 9, name: trAs('Út', 'Ngón út'), height: 40.0, isThumb: false),
                    (index: 8, name: trAs('Áp út', 'Ngón áp út'), height: 52.0, isThumb: false),
                    (index: 7, name: trAs('Giữa', 'Ngón giữa'), height: 58.0, isThumb: false),
                    (index: 6, name: trAs('Trỏ', 'Ngón trỏ'), height: 50.0, isThumb: false),
                    (index: 5, name: trAs('Cái', 'Ngón cái'), height: 38.0, isThumb: true),
                  ]
                : [
                    (index: 0, name: trAs('Cái', 'Ngón cái'), height: 38.0, isThumb: true),
                    (index: 1, name: trAs('Trỏ', 'Ngón trỏ'), height: 50.0, isThumb: false),
                    (index: 2, name: trAs('Giữa', 'Ngón giữa'), height: 58.0, isThumb: false),
                    (index: 3, name: trAs('Áp út', 'Ngón áp út'), height: 52.0, isThumb: false),
                    (index: 4, name: trAs('Út', 'Ngón út'), height: 40.0, isThumb: false),
                  ];

            return Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: SboxColors.slate50,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: SboxColors.slate200),
              ),
              child: Column(
                children: [
                  // Label bàn tay
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    decoration: BoxDecoration(
                      color: isLeftHand
                          ? SboxColors.brand50
                          : Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isLeftHand ? Icons.back_hand : Icons.front_hand,
                          size: 14,
                          color: isLeftHand
                              ? SboxColors.brand600
                              : Colors.orange.shade600,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          tr(isLeftHand ? 'TAY TRÁI' : 'TAY PHẢI'),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: isLeftHand
                                ? SboxColors.brand700
                                : Colors.orange.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Các ngón tay
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: fingers
                        .map((f) => Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 3),
                              child: buildFinger(f.index, f.name,
                                  height: f.height, isThumb: f.isThumb),
                            ))
                        .toList(),
                  ),
                  // Lòng bàn tay
                  const SizedBox(height: 6),
                  Container(
                    width: 150,
                    height: 25,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [SboxColors.slate300, SboxColors.slate200],
                      ),
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(8),
                        topRight: Radius.circular(8),
                        bottomLeft: Radius.circular(20),
                        bottomRight: Radius.circular(20),
                      ),
                      border:
                          Border.all(color: SboxColors.slate400, width: 0.5),
                    ),
                  ),
                ],
              ),
            );
          }

          final isMobile = Responsive.isMobile(context);

          if (isMobile) {
            // ====== MOBILE: Full-screen dialog, tay trái trên - tay phải dưới ======
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                  title: Row(
                    children: [
                      Icon(Icons.fingerprint, color: SboxColors.appBarFg(Colors.purple)),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(tr('Vân tay - ${user.name}'),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 16),
                        ),
                      ),
                    ],
                  ),
                ),
                body: isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          children: [
                            // Thống kê
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: SboxColors.brand500.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Icon(Icons.fingerprint,
                                      color: SboxColors.brand500, size: 20),
                                  const SizedBox(width: 8),
                                  Text(tr('Đã đăng ký: ${enrolledFingers.length}/10 vân tay'),
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: SboxColors.brand500),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            // Hướng dẫn
                            Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: Colors.orange.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.info_outline,
                                      color: Colors.orange, size: 16),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(tr('Chọn ngón tay → Đăng ký / Xóa'),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.orange.shade700),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),
                            // Chú thích màu
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Container(
                                    width: 16,
                                    height: 16,
                                    decoration: BoxDecoration(
                                        color: SboxColors.okSwatch,
                                        borderRadius:
                                            BorderRadius.circular(4))),
                                const SizedBox(width: 4),
                                Text(tr('Đã đăng ký'),
                                    style: TextStyle(fontSize: 11)),
                                const SizedBox(width: 16),
                                Container(
                                    width: 16,
                                    height: 16,
                                    decoration: BoxDecoration(
                                        color: SboxColors.slate300,
                                        borderRadius:
                                            BorderRadius.circular(4))),
                                const SizedBox(width: 4),
                                Text(tr('Chưa đăng ký'),
                                    style: TextStyle(fontSize: 11)),
                              ],
                            ),
                            const SizedBox(height: 20),
                            // Tay trái ở trên
                            buildHand(true),
                            const SizedBox(height: 12),
                            // Tay phải ở dưới
                            buildHand(false),
                            const SizedBox(height: 24),
                            // Hiển thị ngón đang chọn
                            if (selectedFinger != null) ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Colors.purple.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color:
                                          Colors.purple.withValues(alpha: 0.3)),
                                ),
                                child: Column(
                                  children: [
                                    Text(
                                      tr(fingerNames[selectedFinger!]),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 16,
                                          color: Colors.purple),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      tr(enrolledFingers.contains(selectedFinger)
                                          ? 'Đã đăng ký ✓'
                                          : 'Chưa đăng ký'),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: enrolledFingers
                                                .contains(selectedFinger)
                                            ? SboxColors.okSwatch
                                            : SboxColors.slate500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                              // Nút hành động
                              Row(
                                children: [
                                  Expanded(
                                    child: FilledButton.icon(
                                      onPressed: () async {
                                        await _enrollFingerprintAndRefresh(
                                            user,
                                            selectedFinger!,
                                            setDialogState,
                                            enrolledFingers);
                                      },
                                      icon: const Icon(Icons.add, size: 18),
                                      label: Text(
                                        tr(enrolledFingers.contains(selectedFinger)
                                            ? 'Đăng ký lại'
                                            : 'Đăng ký'),
                                        style: const TextStyle(fontSize: 13),
                                      ),
                                      style: FilledButton.styleFrom(
                                        backgroundColor: Colors.purple,
                                        padding: const EdgeInsets.symmetric(
                                            vertical: 12),
                                      ),
                                    ),
                                  ),
                                  if (enrolledFingers
                                          .contains(selectedFinger) &&
                                      _perm.canEdit('DeviceUser')) ...[
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed: () =>
                                            _deleteSingleFingerprint(
                                                user,
                                                selectedFinger!,
                                                setDialogState,
                                                enrolledFingers),
                                        icon: const Icon(Icons.delete,
                                            size: 18, color: Colors.red),
                                        label: Text(tr('Xóa'),
                                            style: TextStyle(
                                                fontSize: 13,
                                                color: Colors.red)),
                                        style: OutlinedButton.styleFrom(
                                          side: const BorderSide(
                                              color: Colors.red),
                                          padding: const EdgeInsets.symmetric(
                                              vertical: 12),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                            const SizedBox(height: 16),
                            // Nút xóa tất cả
                            if (enrolledFingers.isNotEmpty &&
                                _perm.canEdit('DeviceUser'))
                              TextButton.icon(
                                onPressed: () => _deleteAllFingerprints(user),
                                icon: const Icon(Icons.delete_sweep,
                                    color: Colors.red, size: 18),
                                label: Text(tr('Xóa tất cả'),
                                    style: TextStyle(
                                        color: Colors.red, fontSize: 12)),
                              ),
                          ],
                        ),
                      ),
              ),
            );
          }

          // ====== DESKTOP: AlertDialog, 2 tay cạnh nhau ======
          return ScrollableAlertDialog(
            title: Row(
              children: [
                const Icon(Icons.fingerprint, color: Colors.purple),
                const SizedBox(width: 8),
                Expanded(child: Text(tr('Vân tay - ${user.name}'))),
              ],
            ),
            content: isLoading
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Thống kê
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: SboxColors.brand500.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.fingerprint,
                                  color: SboxColors.brand500, size: 20),
                              const SizedBox(width: 8),
                              Text(tr('Đã đăng ký: ${enrolledFingers.length}/10 vân tay'),
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: SboxColors.brand500),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        // Hướng dẫn
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: Colors.orange.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.info_outline,
                                  color: Colors.orange, size: 16),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(tr('Chọn ngón tay → Đăng ký / Xóa'),
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.orange.shade700),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        // Chú thích màu
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                                width: 16,
                                height: 16,
                                decoration: BoxDecoration(
                                    color: SboxColors.okSwatch,
                                    borderRadius: BorderRadius.circular(4))),
                            const SizedBox(width: 4),
                            Text(tr('Đã đăng ký'),
                                style: TextStyle(fontSize: 11)),
                            const SizedBox(width: 16),
                            Container(
                                width: 16,
                                height: 16,
                                decoration: BoxDecoration(
                                    color: SboxColors.slate300,
                                    borderRadius: BorderRadius.circular(4))),
                            const SizedBox(width: 4),
                            Text(tr('Chưa đăng ký'),
                                style: TextStyle(fontSize: 11)),
                          ],
                        ),
                        const SizedBox(height: 20),
                        // 2 bàn tay cạnh nhau
                        Row(
                          children: [
                            Expanded(child: buildHand(true)), // Tay trái
                            const SizedBox(width: 8),
                            Expanded(child: buildHand(false)), // Tay phải
                          ],
                        ),
                        const SizedBox(height: 24),
                        // Hiển thị ngón đang chọn
                        if (selectedFinger != null) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: Colors.purple.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: Colors.purple.withValues(alpha: 0.3)),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  tr(fingerNames[selectedFinger!]),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 16,
                                      color: Colors.purple),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  tr(enrolledFingers.contains(selectedFinger)
                                      ? 'Đã đăng ký ✓'
                                      : 'Chưa đăng ký'),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color:
                                        enrolledFingers.contains(selectedFinger)
                                            ? SboxColors.okSwatch
                                            : SboxColors.slate500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          // Nút hành động
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton.icon(
                                  onPressed: () async {
                                    // Đăng ký vân tay và cập nhật dialog (không đóng)
                                    await _enrollFingerprintAndRefresh(
                                      user,
                                      selectedFinger!,
                                      setDialogState,
                                      enrolledFingers,
                                    );
                                  },
                                  icon: const Icon(Icons.add, size: 18),
                                  label: Text(
                                    tr(enrolledFingers.contains(selectedFinger)
                                        ? 'Đăng ký lại'
                                        : 'Đăng ký'),
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: Colors.purple,
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 12),
                                  ),
                                ),
                              ),
                              if (enrolledFingers.contains(selectedFinger) &&
                                  _perm.canEdit('DeviceUser')) ...[
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: () => _deleteSingleFingerprint(
                                      user,
                                      selectedFinger!,
                                      setDialogState,
                                      enrolledFingers,
                                    ),
                                    icon: const Icon(Icons.delete,
                                        size: 18, color: Colors.red),
                                    label: Text(tr('Xóa'),
                                        style: TextStyle(
                                            fontSize: 13, color: Colors.red)),
                                    style: OutlinedButton.styleFrom(
                                      side: const BorderSide(color: Colors.red),
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 12),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                        const SizedBox(height: 16),
                        // Nút xóa tất cả
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (enrolledFingers.isNotEmpty &&
                                _perm.canEdit('DeviceUser')) ...[
                              const SizedBox(width: 16),
                              TextButton.icon(
                                onPressed: () => _deleteAllFingerprints(user),
                                icon: const Icon(Icons.delete_sweep,
                                    color: Colors.red, size: 18),
                                label: Text(tr('Xóa tất cả'),
                                    style: TextStyle(
                                        color: Colors.red, fontSize: 12)),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('Đóng')),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _deleteSingleFingerprint(DeviceUser user, int fingerIndex,
      StateSetter setDialogState, List<int> enrolledFingers) async {
    final fingerNames = [
      'Ngón cái phải',
      'Ngón trỏ phải',
      'Ngón giữa phải',
      'Ngón áp út phải',
      'Ngón út phải',
      'Ngón cái trái',
      'Ngón trỏ trái',
      'Ngón giữa trái',
      'Ngón áp út trái',
      'Ngón út trái',
    ];

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Xóa vân tay ${fingerNames[fingerIndex]}?')),
        actions: [
          AppDialogActions.delete(
            onCancel: () => Navigator.pop(ctx, false),
            onConfirm: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final success = await _apiService.deleteFingerprint(
        user.deviceId, user.pin, fingerIndex);
    if (success) {
      _showSuccess('Đã gửi lệnh xóa vân tay ${fingerNames[fingerIndex]}');
      setDialogState(() => enrolledFingers.remove(fingerIndex));
    } else {
      _showError('Không xóa được vân tay', 'Kiểm tra máy đang bật và có mạng rồi thử lại.');
    }
  }

  /// Đăng ký vân tay và refresh dialog (không đóng dialog chính)
  Future<void> _enrollFingerprintAndRefresh(
    DeviceUser user,
    int fingerIndex,
    StateSetter setDialogState,
    List<int> enrolledFingers,
  ) async {
    // Kiểm tra thiết bị online bằng cách lấy trạng thái mới nhất từ server
    try {
      final freshDevices = await _apiService.getDevices(storeOnly: true);
      final freshDevice = freshDevices.cast<Map<String, dynamic>?>().firstWhere(
            (d) => d!['id'] == user.deviceId,
            orElse: () => null,
          );
      if (freshDevice != null) {
        if (freshDevice['allowEnrollFingerprintUi'] == false) {
          _showMissing('Máy này không đăng ký vân tay từ xa được', 'Đăng ký vân tay trực tiếp trên máy chấm công.');
          return;
        }
        final lastOnline = parseDeviceUtc(freshDevice['lastOnline']);
        if (lastOnline != null && !_isDeviceOnline(lastOnline)) {
          _showError('Máy chấm công đang mất mạng', 'Kiểm tra mạng của máy rồi đăng ký lại.');
          return;
        }
      }
    } catch (e) {
      debugPrint('Warning: Could not refresh device status: $e');
      // Tiếp tục đăng ký, server sẽ xử lý nếu offline
    }

    if (!mounted) return;

    final fingerNames = [
      'Ngón cái phải',
      'Ngón trỏ phải',
      'Ngón giữa phải',
      'Ngón áp út phải',
      'Ngón út phải',
      'Ngón cái trái',
      'Ngón trỏ trái',
      'Ngón giữa trái',
      'Ngón áp út trái',
      'Ngón út trái',
    ];

    // Show enrollment progress dialog
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _EnrollmentProgressDialog(
        user: user,
        fingerIndex: fingerIndex,
        fingerName: fingerNames[fingerIndex],
        apiService: _apiService,
        isReEnroll: enrolledFingers.contains(fingerIndex),
        onComplete: (success, message) {
          Navigator.pop(dialogContext, success);
          if (success) {
            _showSuccess(message);
          } else {
            _showNote('Đã hủy đăng ký vân tay', 'Vân tay chưa được lưu. Bấm đăng ký lại khi cần.');
          }
        },
      ),
    );

    // Nếu đăng ký thành công, cập nhật UI ngay lập tức
    if (result == true) {
      setDialogState(() {
        if (!enrolledFingers.contains(fingerIndex)) {
          enrolledFingers.add(fingerIndex);
        }
      });
      await _loadDeviceUsers();
    }
  }

  // ignore: unused_element
  Future<void> _enrollFingerprint(DeviceUser user, int fingerIndex) async {
    final fingerNames = [
      'Ngón cái phải',
      'Ngón trỏ phải',
      'Ngón giữa phải',
      'Ngón áp út phải',
      'Ngón út phải',
      'Ngón cái trái',
      'Ngón trỏ trái',
      'Ngón giữa trái',
      'Ngón áp út trái',
      'Ngón út trái',
    ];

    // Show enrollment progress dialog
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _EnrollmentProgressDialog(
        user: user,
        fingerIndex: fingerIndex,
        fingerName: fingerNames[fingerIndex],
        apiService: _apiService,
        onComplete: (success, message) {
          Navigator.pop(dialogContext);
          if (success) {
            _showSuccess(message);
          } else {
            _showNote('Đã hủy đăng ký vân tay', 'Vân tay chưa được lưu. Bấm đăng ký lại khi cần.');
          }
        },
      ),
    );
  }

  Future<void> _deleteAllFingerprints(DeviceUser user) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Bạn có chắc chắn muốn xóa tất cả vân tay của "${user.name}"?')),
        actions: [
          AppDialogActions.delete(
            onCancel: () => Navigator.pop(context, false),
            onConfirm: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    if (!mounted) return;
    Navigator.pop(context); // Close fingerprint dialog

    // Show loading
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => ScrollableAlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text(tr('Đang xóa vân tay...')),
          ],
        ),
      ),
    );

    try {
      final success =
          await _apiService.deleteFingerprint(user.deviceId, user.pin);
      if (!mounted) return;
      Navigator.pop(context); // Close loading

      if (success) {
        _showSuccess('Đã xóa tất cả vân tay của ${user.name}');
      } else {
        _showError('Không xóa được vân tay', 'Kiểm tra máy đang bật và có mạng rồi thử lại.');
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      _showError('Không xóa được vân tay', AppErrorUtils.userMessage(e));
    }
  }

  // ==================== FACE MANAGEMENT ====================

  void _showFaceDialog(DeviceUser user) {
    bool hasFace = false;
    bool isLoading = true;
    bool loadStarted = false;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          if (isLoading && !loadStarted) {
            loadStarted = true;
            _apiService.getDeviceUserFaces(user.id).then((faces) {
              if (context.mounted) {
                setDialogState(() {
                  hasFace = faces.isNotEmpty;
                  isLoading = false;
                });
              }
            }).catchError((e) {
              debugPrint('Error loading faces: $e');
              if (context.mounted) {
                setDialogState(() => isLoading = false);
              }
            });
          }

          return ScrollableAlertDialog(
            title: Row(
              children: [
                const Icon(Icons.face, color: (SboxColors.isBoss ? SboxColors.brandSwatch : SboxColors.okSwatch)),
                const SizedBox(width: 8),
                Expanded(child: Text(tr('Khuôn mặt - ${user.name}'))),
              ],
            ),
            content: isLoading
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()),
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Trạng thái khuôn mặt
                        Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: hasFace
                                ? SboxColors.okSwatch.withValues(alpha: 0.1)
                                : SboxColors.slate500.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: hasFace
                                  ? SboxColors.okSwatch.withValues(alpha: 0.3)
                                  : SboxColors.slate500.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Column(
                            children: [
                              Container(
                                width: 100,
                                height: 100,
                                decoration: BoxDecoration(
                                  color: hasFace
                                      ? SboxColors.okSwatch.shade50
                                      : SboxColors.slate100,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: hasFace
                                        ? SboxColors.okSwatch.shade400
                                        : SboxColors.slate400,
                                    width: 3,
                                  ),
                                  boxShadow: hasFace
                                      ? [
                                          BoxShadow(
                                            color: SboxColors.okSwatch
                                                .withValues(alpha: 0.3),
                                            blurRadius: 12,
                                            spreadRadius: 2,
                                          )
                                        ]
                                      : null,
                                ),
                                child: Icon(
                                  hasFace ? Icons.face : Icons.face_outlined,
                                  size: 50,
                                  color: hasFace
                                      ? SboxColors.okSwatch.shade600
                                      : SboxColors.slate400,
                                ),
                              ),
                              const SizedBox(height: 16),
                              Text(
                                tr(hasFace
                                    ? 'Đã đăng ký khuôn mặt ✓'
                                    : 'Chưa đăng ký khuôn mặt'),
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                  color: hasFace
                                      ? SboxColors.okSwatch.shade700
                                      : SboxColors.slate600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                tr(hasFace
                                    ? 'Khuôn mặt đã được lưu trên thiết bị'
                                    : 'Chưa có dữ liệu khuôn mặt'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: SboxColors.slate600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        // Hướng dẫn
                        Builder(builder: (_) {
                          final canRemoteFace =
                              _deviceAllowsRemoteFaceEnroll(user.deviceId);
                          return Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: (canRemoteFace ? (SboxColors.isBoss ? SboxColors.brandSwatch : SboxColors.okSwatch) : Colors.orange)
                                  .withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.info_outline,
                                  color: canRemoteFace
                                      ? SboxColors.okSwatch
                                      : Colors.orange,
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    tr(canRemoteFace
                                        ? 'Nhìn MÀN HÌNH MÁY CHẤM CÔNG (không phải điện thoại). Sau khi bấm đăng ký, máy có ~60 giây để quét mặt. Nếu máy không đổi giao diện: chạm/đánh thức màn hình, hoặc đăng ký Face trong Menu máy rồi bấm “Đồng bộ từ máy”.'
                                        : 'Máy này không hỗ trợ đăng ký khuôn mặt từ xa. Vui lòng đăng ký trực tiếp trên máy.'),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: canRemoteFace
                                          ? SboxColors.okSwatch.shade700
                                          : Colors.orange.shade700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                        const SizedBox(height: 20),
                        // Nút đăng ký
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed: () async {
                              if (!_deviceAllowsRemoteFaceEnroll(user.deviceId)) {
                                await _showFaceNotSupportedMessage();
                                return;
                              }
                              await _enrollFaceAndRefresh(
                                user,
                                setDialogState,
                                (val) => hasFace = val,
                                isReEnroll: hasFace,
                              );
                            },
                            icon: const Icon(Icons.face, size: 20),
                            label: Text(
                              tr(hasFace
                                  ? 'Đăng ký lại khuôn mặt'
                                  : 'Đăng ký khuôn mặt'),
                              style: const TextStyle(fontSize: 14),
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: SboxColors.okSwatch,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                          ),
                        ),
                        if (_deviceAllowsRemoteFaceEnroll(user.deviceId) &&
                            _perm.canEdit('DeviceUser')) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () => _syncFaceAfterManualEnrollment(
                                user,
                                setDialogState,
                                (val) => hasFace = val,
                                isReEnroll: hasFace,
                              ),
                              icon: const Icon(Icons.sync, size: 18),
                              label: Text(tr('Đã đăng ký trên máy — Đồng bộ'),
                                  style: TextStyle(fontSize: 14)),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: (SboxColors.isBoss ? SboxColors.brandSwatch : SboxColors.okSwatch),
                                side: const BorderSide(color: SboxColors.okSwatch),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                              ),
                            ),
                          ),
                        ],
                        if (hasFace && _perm.canEdit('DeviceUser')) ...[
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: () => _deleteDeviceUserFace(
                                user,
                                setDialogState,
                                (val) => hasFace = val,
                              ),
                              icon: const Icon(Icons.delete,
                                  size: 18, color: Colors.red),
                              label: Text(tr('Xóa khuôn mặt'),
                                  style: TextStyle(
                                      fontSize: 14, color: Colors.red)),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: Colors.red),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr('Đóng')),
              ),
            ],
          );
        },
      ),
    );
  }

  bool _deviceAllowsRemoteFaceEnroll(String deviceId) {
    for (final d in _devices) {
      if (d.id == deviceId) {
        return d.allowEnrollFaceUi || d.supportsFaceUpdate == true;
      }
    }
    return false;
  }

  Future<void> _enrollFaceAndRefresh(
    DeviceUser user,
    StateSetter setDialogState,
    void Function(bool) setHasFace, {
    bool isReEnroll = false,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => _FaceEnrollmentProgressDialog(
        user: user,
        apiService: _apiService,
        isReEnroll: isReEnroll,
        onComplete: (success, message) {
          Navigator.pop(dialogContext, success);
          if (success) {
            _showSuccess(message);
          } else {
            _showNote('Đã hủy đăng ký khuôn mặt', 'Khuôn mặt chưa được lưu. Bấm đăng ký lại khi cần.');
          }
        },
      ),
    );

    if (result == true) {
      // Refresh face status
      try {
        List<Map<String, dynamic>> faces = [];
        for (var i = 0; i < 6; i++) {
          await Future.delayed(const Duration(seconds: 2));
          faces = await _apiService.getDeviceUserFaces(user.id);
          if (faces.isNotEmpty) break;
        }
        setDialogState(() {
          setHasFace(faces.isNotEmpty);
        });
      } catch (e) {
        debugPrint('Error refreshing faces: $e');
      }
    }
  }

  Future<void> _showFaceNotSupportedMessage() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Row(
          children: [
            Icon(Icons.info_outline, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(child: Text(tr('Máy này không đăng ký khuôn mặt từ xa được'))),
          ],
        ),
        content: Text(tr('Đăng ký khuôn mặt trực tiếp trên máy chấm công.'),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            style: FilledButton.styleFrom(
              backgroundColor: HrmPageChrome.primaryNavy,
            ),
            child: Text(tr('Đã hiểu')),
          ),
        ],
      ),
    );
  }

  // ignore: unused_element
  Future<void> _syncFaceAfterManualEnrollment(
    DeviceUser user,
    StateSetter setDialogState,
    void Function(bool) setHasFace, {
    bool isReEnroll = false,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Row(
          children: [
            const Icon(Icons.info_outline, color: (SboxColors.isBoss ? SboxColors.brandSwatch : SboxColors.okSwatch)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr(isReEnroll ? 'Đăng ký lại khuôn mặt' : 'Đăng ký khuôn mặt'),
              ),
            ),
          ],
        ),
        content: Text(tr('Sau khi đăng ký khuôn mặt trực tiếp trên máy chấm công cho ${user.name}, bấm "Đồng bộ ngay" để tải dữ liệu khuôn mặt về hệ thống.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr(_l10n.cancel)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(
              backgroundColor: HrmPageChrome.primaryNavy,
            ),
            child: Text(tr('Đồng bộ ngay')),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!mounted) return;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ScrollableAlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(
              child: Text(tr('Đang gửi lệnh đồng bộ sinh trắc học từ máy...')),
            ),
          ],
        ),
      ),
    );

    try {
      final result = await _apiService.syncBiometrics(user.deviceId);
      if (!mounted) return;
      Navigator.pop(context);

      if (result['isSuccess'] != true) {
        _showError('Không đồng bộ được khuôn mặt', result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
        return;
      }

      _showSuccess(
          'Đã gửi lệnh đồng bộ. Đang chờ máy trả dữ liệu khuôn mặt...');

      List<Map<String, dynamic>> faces = [];
      for (var i = 0; i < 10; i++) {
        await Future.delayed(const Duration(seconds: 3));
        faces = await _apiService.getDeviceUserFaces(user.id);
        if (faces.isNotEmpty) {
          break;
        }
      }

      setDialogState(() {
        setHasFace(faces.isNotEmpty);
      });

      if (faces.isNotEmpty) {
        _showSuccess('Đã đồng bộ khuôn mặt cho ${user.name}');
      } else {
        _showMissing('Chưa nhận được khuôn mặt từ máy', 'Đăng ký khuôn mặt trực tiếp trên máy rồi đồng bộ lại.');
      }
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      _showError('Không đồng bộ được khuôn mặt', AppErrorUtils.userMessage(e));
    }
  }

  Future<void> _deleteDeviceUserFace(
    DeviceUser user,
    StateSetter setDialogState,
    void Function(bool) setHasFace,
  ) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Xóa khuôn mặt của "${user.name}"?')),
        actions: [
          AppDialogActions.delete(
            onCancel: () => Navigator.pop(ctx, false),
            onConfirm: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    final success =
        await _apiService.deleteDeviceUserFace(user.deviceId, user.pin);
    if (success) {
      _showSuccess('Đã gửi lệnh xóa khuôn mặt của ${user.name}');
      setDialogState(() {
        setHasFace(false);
      });
    } else {
      _showError('Không xóa được khuôn mặt', 'Kiểm tra máy đang bật và có mạng rồi thử lại.');
    }
  }

  String _getFullEmployeeName(DeviceUser user) {
    if (user.employeeId != null) {
      try {
        final emp = _employees.firstWhere((e) => e.id == user.employeeId);
        return emp.fullName;
      } catch (_) {}
    }
    return user.employeeName ?? '-';
  }

  String? _getEmployeeAvatarUrl(DeviceUser user) {
    if (user.employeeId != null) {
      try {
        final emp = _employees.firstWhere((e) => e.id == user.employeeId);
        return emp.avatarUrl;
      } catch (_) {}
    }
    return null;
  }

  // ==================== EXPORT EXCEL / PNG ====================

  Future<void> _exportToExcel() async {
    final data = _filteredUsers;
    if (data.isEmpty) {
      _showMissing('Chưa có dữ liệu để xuất', 'Chọn máy khác hoặc bỏ bớt bộ lọc.');
      return;
    }

    setState(() => _isExporting = true);

    try {
      final excelFile = excel_lib.Excel.createExcel();
      final sheet = excelFile['Nhân sự chấm công'];
      if (excelFile.sheets.containsKey('Sheet1')) {
        excelFile.delete('Sheet1');
      }

      final headerStyle = excel_lib.CellStyle(
        bold: true,
        backgroundColorHex: excel_lib.ExcelColor.fromHexString('#1565C0'),
        fontColorHex: excel_lib.ExcelColor.white,
        horizontalAlign: excel_lib.HorizontalAlign.Center,
        verticalAlign: excel_lib.VerticalAlign.Center,
        fontSize: 11,
      );

      final titleStyle = excel_lib.CellStyle(bold: true, fontSize: 14);
      sheet
          .cell(
              excel_lib.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0))
          .value = excel_lib.TextCellValue('Danh sách nhân sự chấm công');
      sheet
          .cell(
              excel_lib.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0))
          .cellStyle = titleStyle;
      sheet.merge(
          excel_lib.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 0),
          excel_lib.CellIndex.indexByColumnRow(columnIndex: 7, rowIndex: 0));

      sheet
              .cell(excel_lib.CellIndex.indexByColumnRow(
                  columnIndex: 0, rowIndex: 1))
              .value =
          excel_lib.TextCellValue(
              '${data.length} nhân viên · Xuất lúc ${DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now())}');
      sheet.merge(
          excel_lib.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: 1),
          excel_lib.CellIndex.indexByColumnRow(columnIndex: 7, rowIndex: 1));

      final headers = [
        'STT',
        'ID',
        'Quyền',
        'Tên thiết bị',
        'Tên trong máy',
        'Tên nhân viên',
        'Mật khẩu',
        'Mã thẻ từ'
      ];
      for (int i = 0; i < headers.length; i++) {
        final cell = sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: i, rowIndex: 3));
        cell.value = excel_lib.TextCellValue(headers[i]);
        cell.cellStyle = headerStyle;
      }

      sheet.setColumnWidth(0, 6);
      sheet.setColumnWidth(1, 12);
      sheet.setColumnWidth(2, 15);
      sheet.setColumnWidth(3, 20);
      sheet.setColumnWidth(4, 25);
      sheet.setColumnWidth(5, 25);
      sheet.setColumnWidth(6, 12);
      sheet.setColumnWidth(7, 15);

      final dataCellStyle = excel_lib.CellStyle(fontSize: 11);
      for (int i = 0; i < data.length; i++) {
        final user = data[i];
        final row = i + 4;

        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 0, rowIndex: row))
          ..value = excel_lib.IntCellValue(i + 1)
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 1, rowIndex: row))
          ..value = excel_lib.TextCellValue(user.pin)
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 2, rowIndex: row))
          ..value = excel_lib.TextCellValue(
              user.privilege == 14 ? 'Quản trị viên' : 'Người dùng')
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 3, rowIndex: row))
          ..value = excel_lib.TextCellValue(user.deviceName ?? '-')
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 4, rowIndex: row))
          ..value = excel_lib.TextCellValue(user.name)
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 5, rowIndex: row))
          ..value = excel_lib.TextCellValue(_getFullEmployeeName(user))
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 6, rowIndex: row))
          ..value = excel_lib.TextCellValue(user.password ?? '-')
          ..cellStyle = dataCellStyle;
        sheet.cell(
            excel_lib.CellIndex.indexByColumnRow(columnIndex: 7, rowIndex: row))
          ..value = excel_lib.TextCellValue(user.cardNumber ?? '-')
          ..cellStyle = dataCellStyle;
      }

      final bytes = excelFile.encode();
      if (bytes == null) throw Exception('Không thể tạo file Excel');

      final fileName =
          'NhanSuADMS_${DateFormat('ddMMyyyy_HHmm').format(DateTime.now())}.xlsx';
      await file_saver.saveFileBytes(bytes, fileName,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');

      if (mounted) {
        _showSuccess('Đã xuất Excel: $fileName (${data.length} nhân viên)');
      }
    } catch (e) {
      _showError('Không xuất được Excel', AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  Future<void> _exportToPng() async {
    final data = _filteredUsers;
    if (data.isEmpty) {
      _showMissing('Chưa có dữ liệu để xuất', 'Chọn máy khác hoặc bỏ bớt bộ lọc.');
      return;
    }
    await ClientPngExport.table(
      context: context,
      title: 'Danh sách nhân sự chấm công',
      filePrefix: 'NhanSuADMS',
      headers: const [
        'STT',
        'ID',
        'Quyền',
        'Tên thiết bị',
        'Tên trong máy',
        'Tên nhân viên',
        'Mật khẩu',
        'Mã thẻ từ',
      ],
      rows: [
        for (var i = 0; i < data.length; i++)
          [
            i + 1,
            data[i].pin,
            data[i].privilege == 14 ? 'Quản trị viên' : 'Người dùng',
            data[i].deviceName ?? '-',
            data[i].name,
            _getFullEmployeeName(data[i]),
            data[i].password ?? '-',
            data[i].cardNumber ?? '-',
          ],
      ],
      summaryLines: ['${data.length} nhân viên'],
    );
  }

  Widget _buildPrivilegeChip(int privilege, {bool compact = false}) {
    // ZKTeco chỉ có 2 loại: 0 = Người dùng, 14 = Quản trị viên
    final isAdmin = privilege == 14;
    final text = isAdmin ? 'Admin' : 'User';
    final color = isAdmin ? Colors.red : SboxColors.brand500;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(compact ? 8 : 12),
      ),
      child: Text(
        tr(text),
        style: TextStyle(
          color: color,
          fontSize: compact ? 10 : 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  // ignore: unused_element
  Widget _buildUserCard(DeviceUser user) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            // Avatar
            CircleAvatar(
              radius: 28,
              backgroundColor: user.isActive
                  ? Theme.of(context).primaryColor.withValues(alpha: 0.2)
                  : SboxColors.slate500.withValues(alpha: 0.2),
              child: Text(
                tr(user.name.isNotEmpty ? user.name[0].toUpperCase() : user.pin),
                style: TextStyle(
                  color: user.isActive
                      ? Theme.of(context).primaryColor
                      : SboxColors.slate500,
                  fontWeight: FontWeight.bold,
                  fontSize: 20,
                ),
              ),
            ),
            const SizedBox(width: 16),

            // Info
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr(user.name.isNotEmpty ? user.name : 'User ${user.pin}'),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      _buildStatusChip(user.isActive),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      _buildInfoChip(Icons.pin, 'PIN: ${user.pin}'),
                      const SizedBox(width: 8),
                      _buildInfoChip(Icons.security, user.privilegeText),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (user.cardNumber != null &&
                          user.cardNumber!.isNotEmpty)
                        _buildInfoChip(Icons.credit_card, user.cardNumber!),
                      if (user.deviceName != null) ...[
                        const SizedBox(width: 8),
                        _buildInfoChip(Icons.devices, user.deviceName!),
                      ],
                    ],
                  ),
                  if (user.employeeName != null) ...[
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(Icons.link, size: 14, color: SboxColors.okSwatch[400]),
                        const SizedBox(width: 4),
                        Text(tr('Liên kết: ${user.employeeName}'),
                          style:
                              TextStyle(color: SboxColors.okSwatch[400], fontSize: 13),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            // Actions
            if (_perm.canEdit('DeviceUser') || _perm.canDelete('DeviceUser'))
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert),
                onSelected: (value) {
                  switch (value) {
                    case 'edit':
                      _showEditUserDialog(user);
                      break;
                    case 'link':
                      _showLinkEmployeeDialog(user);
                      break;
                    case 'copy_bio':
                      _showCopyBiometricsDialog(preselectedUser: user);
                      break;
                    case 'delete':
                      _confirmDeleteUser(user);
                      break;
                  }
                },
                itemBuilder: (context) => [
                  if (_perm.canEdit('DeviceUser'))
                    PopupMenuItem(
                      value: 'edit',
                      child: Row(
                        children: [
                          Icon(Icons.edit, size: 20),
                          SizedBox(width: 12),
                          Text(tr('Chỉnh sửa')),
                        ],
                      ),
                    ),
                  if (_perm.canEdit('DeviceUser'))
                    PopupMenuItem(
                      value: 'link',
                      child: Row(
                        children: [
                          const Icon(Icons.link, size: 20, color: SboxColors.brand500),
                          const SizedBox(width: 12),
                          Text(tr(user.employeeId != null
                              ? 'Đổi liên kết NV'
                              : 'Liên kết NV')),
                        ],
                      ),
                    ),
                  if (_perm.canEdit('DeviceUser') ||
                      _perm.canCreate('DeviceUser'))
                    PopupMenuItem(
                      value: 'copy_bio',
                      child: Row(
                        children: [
                          const Icon(Icons.copy_all,
                              size: 20, color: (SboxColors.isBoss ? SboxColors.brandSwatch : Colors.indigo)),
                          const SizedBox(width: 12),
                          Text(tr('Copy sinh trắc')),
                        ],
                      ),
                    ),
                  if (_perm.canDelete('DeviceUser'))
                    PopupMenuItem(
                      value: 'delete',
                      child: Row(
                        children: [
                          Icon(Icons.delete, size: 20, color: Colors.red),
                          SizedBox(width: 12),
                          Text(tr('Xóa'), style: TextStyle(color: Colors.red)),
                        ],
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusChip(bool isActive) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isActive
            ? SboxColors.okSwatch.withValues(alpha: 0.2)
            : SboxColors.slate500.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Text(
        tr(isActive ? 'Active' : 'Inactive'),
        style: TextStyle(
          color: isActive ? SboxColors.okSwatch : SboxColors.slate500,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildInfoChip(IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: SboxColors.slate500),
        const SizedBox(width: 4),
        Text(tr(text), style: TextStyle(color: SboxColors.slate500, fontSize: 13)),
      ],
    );
  }

  void _showAddUserDialog() {
    if (_devices.isEmpty) {
      _showMissing('Chưa có máy chấm công', 'Thêm máy và chờ máy kết nối rồi thử lại.');
      return;
    }
    _showUserForm(null);
  }

  Future<void> _showCopyBiometricsDialog({DeviceUser? preselectedUser}) async {
    if (_devices.length < 2) {
      _showMissing('Cần ít nhất 2 máy chấm công', 'Thêm máy thứ hai rồi sao chép sinh trắc sang.');
      return;
    }
    final result = await CopyBiometricsDialog.show(
      context: context,
      devices: _devices,
      users: _deviceUsers,
      apiService: _apiService,
      initialSourceDeviceId: preselectedUser?.deviceId ?? _selectedDeviceId,
      preselectedUserId: preselectedUser?.id,
    );
    if (!mounted || result == null) return;
    if (result['isSuccess'] == true) {
      final data = result['data'];
      final title = data is Map
          ? (data['title'] ?? data['Title'] ?? 'Đã copy xong').toString()
          : 'Đã copy xong';
      final msg = data is Map
          ? (data['message'] ?? result['message'] ?? 'Máy đích online sẽ nhận trong vài giây.')
          : (result['message'] ?? 'Máy đích online sẽ nhận trong vài giây.');
      appNotification.showSuccess(
        title: title,
        message: msg.toString(),
        duration: const Duration(seconds: 6),
      );
      await _loadDeviceUsers();
    }
  }

  void _showEditUserDialog(DeviceUser user) {
    _showUserForm(user);
  }

  void _showUserForm(DeviceUser? user) {
    final isEditing = user != null;
    final pinController = TextEditingController(text: user?.pin ?? '');
    final nameController =
        TextEditingController(text: user?.name ?? ''); // Tên trong máy (không dấu)
    final employeeNameController =
        TextEditingController(); // Tên nhân viên (có dấu)
    final cardController = TextEditingController(text: user?.cardNumber ?? '');
    final passwordController = TextEditingController(text: user?.password ?? '');
    String? selectedDeviceId =
        user?.deviceId ?? _selectedDeviceId ?? _devices.first.id;
    int selectedPrivilege = user?.privilege ?? 0;
    bool autoGenerateName = true; // Tự động sinh tên không dấu

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          // Cập nhật tên trong máy khi tên nhân viên thay đổi
          // ignore: unused_element
          void updateDeviceName() {
            if (autoGenerateName && employeeNameController.text.isNotEmpty) {
              nameController.text =
                  removeVietnameseAccents(employeeNameController.text);
            }
          }

          final isMobileForm = Responsive.isMobile(context);

          Widget formFields = Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Thiết bị
              DropdownButtonFormField<String>(
                initialValue: selectedDeviceId,
                decoration: InputDecoration(
                  labelText: tr('Tên thiết bị *'),
                  prefixIcon: Icon(Icons.devices),
                  border: OutlineInputBorder(),
                ),
                items: _devices
                    .map((d) => DropdownMenuItem(
                          value: d.id,
                          child: Text(trLabel(d.deviceName)),
                        ))
                    .toList(),
                onChanged: isEditing
                    ? null
                    : (value) => setDialogState(() => selectedDeviceId = value),
              ),
              const SizedBox(height: 16),

              // Row 1: PIN và Quyền
              Row(
                children: [
                  // PIN/ID máy chấm công - Ẩn đi vì máy sẽ tự cấp khi sync
                  // Nếu muốn hiện lại, bỏ comment phần dưới
                  // Expanded(
                  //   child: TextField(
                  //     controller: pinController,
                  //     decoration: InputDecoration(
                  //       labelText: tr('ID máy chấm công (PIN)'),
                  //       prefixIcon: Icon(Icons.pin),
                  //       hintText: tr('Để trống sẽ tự sinh'),
                  //       border: OutlineInputBorder(),
                  //       helperText: tr('Máy chấm công sẽ tự cấp ID khi đồng bộ'),
                  //     ),
                  //     enabled: !isEditing,
                  //   ),
                  // ),
                  // const SizedBox(width: 16),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: selectedPrivilege == 14 ? 14 : 0,
                      decoration: InputDecoration(
                        labelText: tr('Quyền'),
                        prefixIcon: Icon(Icons.security),
                        border: OutlineInputBorder(),
                      ),
                      items: [
                        DropdownMenuItem(value: 0, child: Text(tr('Người dùng'))),
                        DropdownMenuItem(
                            value: 14, child: Text(tr('Quản trị viên'))),
                      ],
                      onChanged: (value) =>
                          setDialogState(() => selectedPrivilege = value ?? 0),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Tên nhân viên (có dấu)
              TextField(
                controller: employeeNameController,
                decoration: InputDecoration(
                  labelText: tr('Tên nhân viên (có dấu)'),
                  prefixIcon: Icon(Icons.person),
                  hintText: tr('VD: Nguyễn Văn A'),
                  border: OutlineInputBorder(),
                  helperText: tr('Nhập tên có dấu, sẽ tự động sinh tên không dấu bên dưới'),
                ),
                onChanged: (value) {
                  if (autoGenerateName) {
                    setDialogState(() {
                      nameController.text = removeVietnameseAccents(value);
                    });
                  }
                },
              ),
              const SizedBox(height: 16),

              // Tên trong máy (không dấu) với checkbox tự động
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: nameController,
                      decoration: InputDecoration(
                        labelText: tr('Tên trong máy (không dấu) *'),
                        prefixIcon: Icon(Icons.badge),
                        hintText: tr('VD: Nguyen Van A'),
                        border: OutlineInputBorder(),
                      ),
                      enabled: !autoGenerateName || isEditing,
                    ),
                  ),
                  if (!isEditing) ...[
                    const SizedBox(width: 8),
                    Column(
                      children: [
                        Checkbox(
                          value: autoGenerateName,
                          onChanged: (value) {
                            setDialogState(() {
                              autoGenerateName = value ?? true;
                              if (autoGenerateName &&
                                  employeeNameController.text.isNotEmpty) {
                                nameController.text = removeVietnameseAccents(
                                    employeeNameController.text);
                              }
                            });
                          },
                        ),
                        Text(tr('Tự động'), style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 16),

              // Row 2: Mật khẩu và Mã thẻ từ
              if (isMobileForm) ...[
                TextField(
                  controller: passwordController,
                  decoration: InputDecoration(
                    labelText: tr('Mật khẩu'),
                    prefixIcon: Icon(Icons.lock),
                    border: OutlineInputBorder(),
                  ),
                  obscureText: true,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: cardController,
                  decoration: InputDecoration(
                    labelText: tr('Mã thẻ từ'),
                    prefixIcon: Icon(Icons.credit_card),
                    border: OutlineInputBorder(),
                  ),
                ),
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: passwordController,
                        decoration: InputDecoration(
                          labelText: tr('Mật khẩu'),
                          prefixIcon: Icon(Icons.lock),
                          border: OutlineInputBorder(),
                        ),
                        obscureText: true,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextField(
                        controller: cardController,
                        decoration: InputDecoration(
                          labelText: tr('Mã thẻ từ'),
                          prefixIcon: Icon(Icons.credit_card),
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
              ],

              const SizedBox(height: 16),
              // Hiển thị UID nếu đang edit
              if (isEditing) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: SboxColors.slate100,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.fingerprint, color: SboxColors.slate500),
                      const SizedBox(width: 8),
                      Text(tr('UID: ${user.id}'),
                          style: const TextStyle(color: SboxColors.slate500)),
                    ],
                  ),
                ),
              ],
            ],
          );

          Future<void> onSubmit() async {
            if (nameController.text.isEmpty) {
              _showMissing('Chưa nhập tên trong máy', 'Nhập tên sẽ hiện trên máy chấm công.');
              return;
            }

            Navigator.pop(context);
            setState(() => _isLoading = true);

            final data = {
              'pin': pinController.text,
              'name': nameController.text,
              'cardNumber': cardController.text,
              'password': passwordController.text,
              'privilege': selectedPrivilege,
              'deviceId': selectedDeviceId,
            };

            debugPrint('=== CREATE DEVICE USER ===');
            debugPrint(
                'PIN: ${pinController.text} (nếu trống, backend tự sinh)');
            debugPrint('Name: ${nameController.text}');
            debugPrint('CardNumber: ${cardController.text}');
            debugPrint('Privilege: $selectedPrivilege');
            debugPrint('DeviceId: $selectedDeviceId');
            debugPrint('Full data: $data');

            Map<String, dynamic> result;
            if (isEditing) {
              result = await _apiService.updateDeviceUser(user.id, data);
            } else {
              result = await _apiService.createDeviceUser(data);
            }

            if (result['isSuccess'] == true) {
              _showSuccess(isEditing
                  ? 'Đã cập nhật user. Lệnh sẽ gửi đến máy chấm công.'
                  : 'Đã thêm user. ID sẽ được cấp tự động. Vui lòng tải lại để xem ID mới.');
              await _loadDeviceUsers();
            } else {
              _showError('Không lưu được nhân viên trên máy', result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
            }
            if (mounted) setState(() => _isLoading = false);
          }

          if (isMobileForm) {
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr(isEditing ? 'Chỉnh sửa user' : 'Thêm user mới')),
                  leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                  actions: sboxBarActions([
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilledButton(
                        onPressed: onSubmit,
                        style: FilledButton.styleFrom(
                          backgroundColor: HrmPageChrome.primaryNavy,
                        ),
                        child: Text(tr(isEditing ? 'Cập nhật' : 'Thêm')),
                      ),
                    ),
                  ]),
                ),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: formFields,
                ),
              ),
            );
          }

          return ScrollableAlertDialog(
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
            title: Text(tr(isEditing ? 'Chỉnh sửa user' : 'Thêm user mới')),
            content: SizedBox(
              width: math
                  .min(500, MediaQuery.of(context).size.width - 32)
                  .toDouble(),
              child: SingleChildScrollView(child: formFields),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr(_l10n.cancel)),
              ),
              FilledButton(
                onPressed: onSubmit,
                style: FilledButton.styleFrom(
                  backgroundColor: HrmPageChrome.primaryNavy,
                ),
                child: Text(tr(isEditing ? 'Cập nhật' : 'Thêm')),
              ),
            ],
          );
        },
      ),
    );
  }

  // ignore: unused_element
  void _showSyncEmployeeDialog() {
    if (_devices.isEmpty) {
      _showMissing('Chưa có máy chấm công', 'Thêm máy và chờ máy kết nối rồi thử lại.');
      return;
    }
    if (_employees.isEmpty) {
      _showMissing('Chưa có hồ sơ nhân sự', 'Thêm nhân viên trước rồi tải xuống máy.');
      return;
    }

    String? selectedDeviceId = _selectedDeviceId ?? _devices.first.id;
    Employee? selectedEmployee;
    final pinController = TextEditingController();
    final cardController = TextEditingController();
    int selectedPrivilege = 0;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ScrollableAlertDialog(
          title: Text(tr('Đồng bộ nhân viên vào máy chấm công')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(tr('Chọn nhân viên và thiết bị để đồng bộ. User sẽ được tạo trên máy chấm công.'),
                  style: TextStyle(color: SboxColors.slate500),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: selectedDeviceId,
                  decoration: InputDecoration(
                    labelText: tr('Thiết bị *'),
                    prefixIcon: Icon(Icons.devices),
                  ),
                  items: _devices
                      .map((d) => DropdownMenuItem(
                            value: d.id,
                            child: Text(trLabel(d.deviceName)),
                          ))
                      .toList(),
                  onChanged: (value) =>
                      setDialogState(() => selectedDeviceId = value),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<Employee>(
                  initialValue: selectedEmployee,
                  decoration: InputDecoration(
                    labelText: tr('Chọn nhân viên *'),
                    prefixIcon: Icon(Icons.person),
                  ),
                  items: _employees
                      .map((e) => DropdownMenuItem(
                            value: e,
                            child: Text('${e.fullName} (${e.enrollNumber})'),
                          ))
                      .toList(),
                  onChanged: (value) {
                    setDialogState(() {
                      selectedEmployee = value;
                      if (value != null) {
                        pinController.text = value.enrollNumber;
                      }
                    });
                  },
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: pinController,
                  decoration: InputDecoration(
                    labelText: tr('PIN trên máy chấm công *'),
                    prefixIcon: Icon(Icons.pin),
                    hintText: tr('Mã số trên máy chấm công'),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: cardController,
                  decoration: InputDecoration(
                    labelText: tr('Số thẻ (nếu có)'),
                    prefixIcon: Icon(Icons.credit_card),
                  ),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: selectedPrivilege == 14 ? 14 : 0,
                  decoration: InputDecoration(
                    labelText: tr('Quyền hạn'),
                    prefixIcon: Icon(Icons.security),
                  ),
                  items: [
                    DropdownMenuItem(value: 0, child: Text(tr('Người dùng'))),
                    DropdownMenuItem(value: 14, child: Text(tr('Quản trị viên'))),
                  ],
                  onChanged: (value) =>
                      setDialogState(() => selectedPrivilege = value ?? 0),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr(_l10n.cancel)),
            ),
            FilledButton.icon(
              onPressed: () async {
                if (selectedEmployee == null || pinController.text.isEmpty) {
                  _showMissing('Chưa chọn nhân viên hoặc chưa nhập PIN', 'Chọn nhân viên và nhập mã PIN trên máy.');
                  return;
                }

                Navigator.pop(context);
                setState(() => _isLoading = true);

                // Tạo DeviceUser với thông tin từ Employee
                final data = {
                  'pin': pinController.text,
                  'name': selectedEmployee!.fullName,
                  'cardNumber': cardController.text,
                  'password': '',
                  'privilege': selectedPrivilege,
                  'deviceId': selectedDeviceId,
                };

                final result = await _apiService.createDeviceUser(data);

                if (result['isSuccess'] == true) {
                  // Nếu tạo thành công, liên kết với Employee
                  final deviceUserId = result['data']?['id'];
                  final linked = deviceUserId != null &&
                      await _apiService.mapDeviceUserToEmployee(
                        deviceUserId.toString(),
                        selectedEmployee!.id,
                      );
                  if (linked) {
                    _showSuccess(
                        'Đã đồng bộ ${selectedEmployee!.fullName} vào máy chấm công');
                  } else {
                    _showMissing('Đã thêm vào máy, chưa liên kết được nhân viên',
                        'Mở ${selectedEmployee!.fullName} trong danh sách rồi liên kết với hồ sơ nhân viên.');
                  }
                  await _loadDeviceUsers();
                } else {
                  _showError('Không thêm được nhân viên vào máy', result['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                }
                if (mounted) setState(() => _isLoading = false);
              },
              icon: const Icon(Icons.sync),
              label: Text(tr('Đồng bộ')),
              style: FilledButton.styleFrom(
                backgroundColor: HrmPageChrome.primaryNavy,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showLinkEmployeeDialog(DeviceUser user) {
    Employee? selectedEmployee;
    if (user.employeeId != null) {
      try {
        selectedEmployee =
            _employees.firstWhere((e) => e.id == user.employeeId);
      } catch (_) {}
    }

    final isMobile = Responsive.isMobile(context);
    final dialogWidth = math
        .min(isMobile ? double.infinity : 520,
            MediaQuery.of(context).size.width - 32)
        .toDouble();

    showDialog(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(
        builder: (context, setDialogState) {
          final picker = _EmployeeLinkPickerPanel(
            employees: _employees,
            linkedEmployeeIds: _linkedEmployeeIds,
            initialSelection: selectedEmployee,
            preserveEmployeeId: user.employeeId,
            defaultFilter: user.employeeId != null
                ? _EmployeeLinkFilter.all
                : _EmployeeLinkFilter.unlinked,
            onSelected: (emp) =>
                setDialogState(() => selectedEmployee = emp),
          );

          Future<void> onLink() async {
            if (selectedEmployee == null) {
              _showMissing('Chưa chọn nhân viên', 'Chọn nhân viên cần liên kết.');
              return;
            }
            Navigator.pop(dialogCtx);
            setState(() => _isLoading = true);
            final success = await _apiService.mapDeviceUserToEmployee(
              user.id,
              selectedEmployee!.id,
            );
            if (!mounted) return;
            if (success) {
              _showSuccess('Đã liên kết với ${selectedEmployee!.fullName}');
              await _loadDeviceUsers();
            } else {
              _showError('Không liên kết được nhân viên', 'Kiểm tra kết nối rồi thử lại.');
            }
            if (mounted) setState(() => _isLoading = false);
          }

          if (isMobile) {
            return Dialog(
              insetPadding: const EdgeInsets.all(12),
              child: SizedBox(
                width: dialogWidth,
                height: MediaQuery.of(context).size.height * 0.85,
                child: Scaffold(
                  appBar: AppBar(
                    title: Text(
                      tr(user.employeeId != null
                          ? 'Đổi liên kết NV'
                          : 'Gán nhân sự'),
                      style: const TextStyle(fontSize: 16),
                    ),
                    leading: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(dialogCtx),
                    ),
                  ),
                  body: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                        child: _linkEmployeeDialogHeader(user),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: picker,
                        ),
                      ),
                    ],
                  ),
                  bottomNavigationBar: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: FilledButton(
                        onPressed: onLink,
                        style: FilledButton.styleFrom(
                          backgroundColor: HrmPageChrome.primaryNavy,
                          minimumSize: const Size.fromHeight(44),
                        ),
                        child: Text(tr('Liên kết')),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }

          return ScrollableAlertDialog(
            title: Row(
              children: [
                Icon(Icons.link,
                    color: user.employeeId != null
                        ? SboxColors.okSwatch
                        : Colors.orange,
                    size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr(user.employeeId != null
                        ? 'Đổi liên kết nhân viên'
                        : 'Gán nhân sự'),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: dialogWidth,
              height: 480,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _linkEmployeeDialogHeader(user),
                  const SizedBox(height: 12),
                  Expanded(child: picker),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogCtx),
                child: Text(tr(_l10n.cancel)),
              ),
              FilledButton(
                onPressed: onLink,
                style: FilledButton.styleFrom(
                  backgroundColor: HrmPageChrome.primaryNavy,
                ),
                child: Text(tr('Liên kết')),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _linkEmployeeDialogHeader(DeviceUser user) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: SboxColors.slate50,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: SboxColors.slate200),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor:
                    Theme.of(context).primaryColor.withValues(alpha: 0.12),
                child: Text(
                  tr(user.name.isNotEmpty
                      ? user.name[0].toUpperCase()
                      : user.pin),
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).primaryColor,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr(user.name.isNotEmpty ? user.name : 'PIN ${user.pin}'),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      tr('PIN ${user.pin}'
                      '${user.deviceName != null ? ' · ${user.deviceName}' : ''}'),
                      style: const TextStyle(
                        fontSize: 12,
                        color: SboxColors.slate500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Text(
          tr(user.employeeId != null
              ? 'Đang liên kết: ${user.employeeName ?? '—'}. Chọn nhân viên khác để thay đổi.'
              : 'Chọn nhân viên trong hệ thống để liên kết với user trên máy chấm công.'),
          style: const TextStyle(fontSize: 13, color: SboxColors.slate500),
        ),
      ],
    );
  }

  void _confirmDeleteUser(DeviceUser user) {
    AppResponsiveDialog.confirmDelete(
      context: context,
      itemName: user.name.isNotEmpty ? user.name : 'PIN ${user.pin}',
      message: tr('Bạn có chắc muốn xóa "${user.name}" (PIN: ${user.pin})?\n\nUser sẽ bị xóa khỏi máy chấm công.'),
      onConfirm: () async {
        setState(() => _isLoading = true);
        final success = await _apiService.deleteDeviceUser(user.id);
        if (!mounted) return;
        if (success) {
          _showSuccess('Đã xóa user. Lệnh sẽ gửi đến máy chấm công.');
          await _loadDeviceUsers();
        } else {
          _showError('Không xóa được nhân viên khỏi máy', 'Kiểm tra kết nối rồi thử lại.');
        }
        if (mounted) setState(() => _isLoading = false);
      },
    );
  }
}

/// Danh sách chọn nhân viên khi gán/liên kết (có tìm kiếm + lọc).
class _EmployeeLinkPickerPanel extends StatefulWidget {
  final List<Employee> employees;
  final Set<String> linkedEmployeeIds;
  final Employee? initialSelection;
  final String? preserveEmployeeId;
  final _EmployeeLinkFilter defaultFilter;
  final ValueChanged<Employee?> onSelected;

  const _EmployeeLinkPickerPanel({
    required this.employees,
    required this.linkedEmployeeIds,
    required this.onSelected,
    this.initialSelection,
    this.preserveEmployeeId,
    this.defaultFilter = _EmployeeLinkFilter.unlinked,
  });

  @override
  State<_EmployeeLinkPickerPanel> createState() =>
      _EmployeeLinkPickerPanelState();
}

class _EmployeeLinkPickerPanelState extends State<_EmployeeLinkPickerPanel> {
  late final TextEditingController _searchController;
  late _EmployeeLinkFilter _filter;
  Employee? _selected;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _filter = widget.defaultFilter;
    _selected = widget.initialSelection;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matchesQuery(Employee e, String q) {
    if (q.isEmpty) return true;
    final name = removeVietnameseAccents(e.fullName.toLowerCase());
    final code = removeVietnameseAccents(e.employeeCode.toLowerCase());
    final pin = removeVietnameseAccents((e.pin ?? '').toLowerCase());
    final dept = removeVietnameseAccents((e.department ?? '').toLowerCase());
    return name.contains(q) ||
        code.contains(q) ||
        pin.contains(q) ||
        dept.contains(q);
  }

  bool _isUnlinked(Employee e) {
    if (widget.preserveEmployeeId != null && e.id == widget.preserveEmployeeId) {
      return true;
    }
    return !widget.linkedEmployeeIds.contains(e.id);
  }

  List<Employee> get _allSorted {
    final list = List<Employee>.from(widget.employees);
    list.sort((a, b) => a.fullName.compareTo(b.fullName));
    return list;
  }

  List<Employee> get _unlinkedSorted =>
      _allSorted.where(_isUnlinked).toList();

  List<Employee> get _displayList {
    final q = removeVietnameseAccents(_query.toLowerCase().trim());
    final base =
        _filter == _EmployeeLinkFilter.unlinked ? _unlinkedSorted : _allSorted;
    return base.where((e) => _matchesQuery(e, q)).toList();
  }

  void _pick(Employee emp) {
    setState(() => _selected = emp);
    widget.onSelected(emp);
  }

  @override
  Widget build(BuildContext context) {
    final display = _displayList;
    final allCount = _allSorted.length;
    final unlinkedCount = _unlinkedSorted.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          decoration: InputDecoration(
            hintText: tr('Tìm theo tên, mã NV, phòng ban...'),
            prefixIcon: const Icon(Icons.search, size: 20),
            suffixIcon: _query.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _query = '');
                    },
                  )
                : null,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          onChanged: (v) => setState(() => _query = v),
        ),
        const SizedBox(height: 10),
        SegmentedButton<_EmployeeLinkFilter>(
          segments: [
            ButtonSegment(
              value: _EmployeeLinkFilter.all,
              label: Text(tr('Tất cả ($allCount)')),
              icon: const Icon(Icons.people_outline, size: 16),
            ),
            ButtonSegment(
              value: _EmployeeLinkFilter.unlinked,
              label: Text(tr('Chưa liên kết ($unlinkedCount)')),
              icon: const Icon(Icons.person_add_alt_1_outlined, size: 16),
            ),
          ],
          selected: {_filter},
          onSelectionChanged: (values) {
            if (values.isEmpty) return;
            setState(() => _filter = values.first);
          },
          style: ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        if (_selected != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: SboxColors.okSwatch.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: SboxColors.okSwatch.shade200),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle, size: 18, color: SboxColors.okSwatch.shade700),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(tr('Đã chọn: ${_selected!.fullName} · ${_selected!.enrollNumber}'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: SboxColors.okSwatch.shade800,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: tr('Bỏ chọn'),
                  onPressed: () {
                    setState(() => _selected = null);
                    widget.onSelected(null);
                  },
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text(tr('${display.length} nhân viên'),
          style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
        ),
        const SizedBox(height: 4),
        Expanded(
          child: display.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.person_search,
                          size: 40, color: SboxColors.slate300),
                      const SizedBox(height: 8),
                      Text(
                        tr(_query.isNotEmpty
                            ? 'Không tìm thấy nhân viên phù hợp'
                            : (_filter == _EmployeeLinkFilter.unlinked
                                ? 'Không còn nhân viên chưa liên kết'
                                : 'Chưa có nhân viên')),
                        style: TextStyle(color: SboxColors.slate600),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              : ListView.separated(
                  itemCount: display.length,
                  separatorBuilder: (_, __) =>
                      const Divider(height: 1, color: SboxColors.slate100),
                  itemBuilder: (context, index) {
                    final emp = display[index];
                    final isSelected = _selected?.id == emp.id;
                    final isLinked = widget.linkedEmployeeIds.contains(emp.id) &&
                        emp.id != widget.preserveEmployeeId;
                    return Material(
                      color: isSelected
                          ? Theme.of(context)
                              .primaryColor
                              .withValues(alpha: 0.08)
                          : Colors.transparent,
                      child: InkWell(
                        onTap: () => _pick(emp),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 6),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 18,
                                backgroundColor: isSelected
                                    ? Theme.of(context).primaryColor
                                    : SboxColors.slate200,
                                child: Text(
                                  tr(emp.fullName.isNotEmpty
                                      ? emp.fullName[0].toUpperCase()
                                      : '?'),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: isSelected
                                        ? Colors.white
                                        : SboxColors.slate600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      trName(emp.fullName),
                                      style: TextStyle(
                                        fontWeight: isSelected
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                        fontSize: 14,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      tr([
                                        'Mã: ${emp.enrollNumber}',
                                        if (emp.department != null &&
                                            emp.department!.isNotEmpty)
                                          emp.department!,
                                      ].join(' · ')),
                                      style: const TextStyle(
                                        fontSize: 12,
                                        color: SboxColors.slate500,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (isLinked)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.shade50,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(tr('Đã liên kết'),
                                    style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.orange.shade800,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              if (isSelected)
                                Icon(Icons.check_circle,
                                    color: Theme.of(context).primaryColor,
                                    size: 20),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// Dialog hiển thị tiến trình đăng ký vân tay
class _EnrollmentProgressDialog extends StatefulWidget {
  final DeviceUser user;
  final int fingerIndex;
  final String fingerName;
  final ApiService apiService;
  final Function(bool success, String message) onComplete;
  final bool isReEnroll;

  const _EnrollmentProgressDialog({
    required this.user,
    required this.fingerIndex,
    required this.fingerName,
    required this.apiService,
    required this.onComplete,
    this.isReEnroll = false,
  });

  @override
  State<_EnrollmentProgressDialog> createState() =>
      _EnrollmentProgressDialogState();
}

class _EnrollmentProgressDialogState extends State<_EnrollmentProgressDialog> {
  String _status = 'sending'; // sending, waiting, scanning, success, error
  String _message = 'Đang gửi lệnh đăng ký...';
  // ignore: unused_field
  int _scanCount = 0; // Số lần quét thành công
  final int _requiredScans = 3; // ZKTeco thường cần 3 lần quét
  String? _commandId;
  bool _isCancelled = false;

  @override
  void initState() {
    super.initState();
    _startEnrollment();
  }

  Future<void> _startEnrollment() async {
    try {
      // Nếu đăng ký lại ngón đã có, xóa vân tay cũ trên máy trước
      if (widget.isReEnroll) {
        setState(() {
          _message = 'Đang xóa vân tay cũ trên máy...';
        });
        await widget.apiService.deleteFingerprint(
          widget.user.deviceId,
          widget.user.pin,
          widget.fingerIndex,
        );
        // Đợi máy xử lý lệnh xóa
        await Future.delayed(const Duration(seconds: 3));
        if (_isCancelled) return;
        setState(() {
          _message = 'Đang gửi lệnh đăng ký lại...';
        });
      }

      // Gửi lệnh đăng ký
      final result = await widget.apiService.enrollFingerprintWithResponse(
        widget.user.deviceId,
        widget.user.pin,
        widget.fingerIndex,
      );

      if (_isCancelled) return;

      if (result != null && result['isSuccess'] == true) {
        final data = result['data'];
        _commandId = data?['id'];

        setState(() {
          _status = 'waiting';
          _message = 'Đã gửi lệnh.\nVui lòng đặt ngón tay lên máy chấm công.';
        });

        // Bắt đầu polling kiểm tra trạng thái
        _pollCommandStatus();
      } else {
        final apiMsg = result?['message']?.toString().trim();
        setState(() {
          _status = 'error';
          _message = (apiMsg != null && apiMsg.isNotEmpty)
              ? apiMsg
              : 'Không thể gửi lệnh đăng ký vân tay';
        });
      }
    } catch (e) {
      if (_isCancelled) return;
      setState(() {
        _status = 'error';
        _message = AppErrorUtils.userMessage(e);
      });
    }
  }

  Future<void> _pollCommandStatus() async {
    if (_commandId == null || _isCancelled) return;

    // Poll trong 120 giây (đăng ký vân tay cần nhiều thời gian - 3 lần quét)
    for (int i = 0; i < 60 && !_isCancelled; i++) {
      await Future.delayed(const Duration(seconds: 2));

      if (_isCancelled) return;

      try {
        final status = await widget.apiService.getCommandStatus(_commandId!);

        if (_isCancelled) return;

        if (status != null) {
          final commandStatus = status['status']
              ?.toString(); // Backend returns string: Created, Sent, Success, Failed

          if ((commandStatus == 'Sent' || commandStatus == '1') &&
              _status != 'scanning') {
            // Lệnh đã gửi đến máy → máy đang chờ quét vân tay
            setState(() {
              _status = 'scanning';
              _message =
                  'Máy đang chờ quét vân tay...\nĐặt ngón ${widget.fingerName} lên cảm biến.\n(Quét 3 lần theo hướng dẫn trên máy)';
            });
          }

          if (commandStatus == 'Success' || commandStatus == '2') {
            setState(() {
              _scanCount = _requiredScans;
              _status = 'success';
              _message =
                  'Vân tay đã trên máy.\nĐang nhận file về server (thường 15–60 giây)…';
            });
            final ready = await _waitForFingerprintFile();
            if (_isCancelled) return;
            setState(() {
              _message = ready
                  ? 'File vân tay đã trên server.\nCó thể Copy sang máy khác.'
                  : 'Vân tay đã trên máy. File đang lên server.\nMở Copy khi thấy “vân tay” (không còn chữ đang đồng bộ).';
            });
            await Future.delayed(Duration(seconds: ready ? 1 : 2));
            if (!_isCancelled) {
              widget.onComplete(
                  true,
                  ready
                      ? 'Đã đăng ký ${widget.fingerName}. File đã trên server — Copy được ngay.'
                      : 'Đã đăng ký ${widget.fingerName} trên máy. File lên server trong 15–60 giây — không mất dữ liệu, đợi hoặc bấm làm mới danh sách.');
            }
            return;
          }

          if (commandStatus == 'Failed' || commandStatus == '3') {
            // Failed
            final errorMsg = status['errorMessage'] as String?;
            final displayError = (errorMsg == null ||
                    errorMsg.isEmpty ||
                    errorMsg == 'Command executed successfully')
                ? 'Vui lòng đặt ngón tay lên cảm biến và thử lại.'
                : errorMsg;
            setState(() {
              _status = 'error';
              _message = 'Đăng ký thất bại!\n$displayError';
            });
            return;
          }
        }
      } catch (e) {
        debugPrint('Error polling: $e');
      }
    }

    // Timeout — chưa nhận được template từ máy
    if (!_isCancelled && _status != 'success' && _status != 'error') {
      setState(() {
        _status = 'error';
        _message = 'Hết thời gian chờ!\nVui lòng thử lại đăng ký vân tay.';
      });
    }
  }

  /// Máy ACK enroll xong vẫn chưa gửi file. Poll đến khi Copy được hoặc hết ~45s.
  Future<bool> _waitForFingerprintFile() async {
    final before = widget.user.copyableFingerprintCount;
    for (var i = 0; i < 15 && !_isCancelled; i++) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (_isCancelled) return false;
      try {
        final rows = await widget.apiService
            .getDeviceUsers(deviceId: widget.user.deviceId);
        DeviceUser? fresh;
        for (final row in rows) {
          if (row is Map) {
            final u = DeviceUser.fromJson(Map<String, dynamic>.from(row));
            if (u.id == widget.user.id) {
              fresh = u;
              break;
            }
          }
        }
        if (fresh != null && fresh.copyableFingerprintCount > before) {
          return true;
        }
        if (mounted) {
          setState(() {
            _message =
                'Vân tay đã trên máy.\nĐang nhận file về server… (${(i + 1) * 3}s)';
          });
        }
      } catch (e) {
        debugPrint('wait fingerprint file: $e');
      }
    }
    return false;
  }

  void _cancel() {
    _isCancelled = true;
    widget.onComplete(false, 'Đã hủy đăng ký');
  }

  @override
  Widget build(BuildContext context) {
    return ScrollableAlertDialog(
      title: Row(
        children: [
          Icon(
            _status == 'success'
                ? Icons.check_circle
                : _status == 'error'
                    ? Icons.error
                    : Icons.fingerprint,
            color: _status == 'success'
                ? SboxColors.okSwatch
                : _status == 'error'
                    ? Colors.red
                    : Colors.purple,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(tr('Đăng ký vân tay'))),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Hiển thị ngón tay đang đăng ký
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.purple.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.fingerprint, color: Colors.purple),
                const SizedBox(width: 8),
                Text(
                  tr(widget.fingerName),
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          // Tiến trình quét
          if (_status == 'scanning') ...[
            // Hiển thị icon vân tay đang chờ quét
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.6, end: 1.0),
              duration: const Duration(milliseconds: 800),
              builder: (context, value, child) {
                return Opacity(
                  opacity: value,
                  child: Transform.scale(
                    scale: 0.8 + (value * 0.2),
                    child: Icon(
                      Icons.fingerprint,
                      size: 80,
                      color: Colors.purple.withValues(alpha: value),
                    ),
                  ),
                );
              },
              onEnd: () {
                // Trigger rebuild to restart animation
                if (mounted && _status == 'scanning') {
                  setState(() {});
                }
              },
            ),
            const SizedBox(height: 8),
            const SizedBox(
              width: 200,
              child: LinearProgressIndicator(
                backgroundColor: SboxColors.slate200,
                valueColor: AlwaysStoppedAnimation<Color>(Colors.purple),
              ),
            ),
            const SizedBox(height: 16),
          ] else if (_status == 'success') ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(_requiredScans, (index) {
                return Container(
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: SboxColors.okSwatch,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: SboxColors.okSwatch.shade700,
                            width: 2,
                          ),
                        ),
                        child: const Icon(
                          Icons.check,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(tr('Lần ${index + 1}'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: SboxColors.okSwatch,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
            const SizedBox(height: 16),
          ],

          // Icon trạng thái
          if (_status == 'sending' || _status == 'waiting')
            const CircularProgressIndicator()
          else if (_status == 'success')
            const Icon(Icons.check_circle, color: SboxColors.okSwatch, size: 60)
          else if (_status == 'error')
            const Icon(Icons.error, color: Colors.red, size: 60)
          else if (_status == 'scanning')
            const SizedBox.shrink(), // Icon đã hiển thị ở trên

          const SizedBox(height: 16),

          // Message
          Text(
            tr(_message),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: _status == 'error' ? Colors.red : null,
            ),
          ),

          // Hướng dẫn khi đang chờ quét
          if (_status == 'waiting' || _status == 'scanning') ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, color: Colors.orange, size: 20),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(tr('Đặt ngón tay lên máy chấm công\nvà giữ yên cho đến khi hoàn tất.'),
                      style: TextStyle(fontSize: 12, color: Colors.orange),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      actions: [
        if (_status != 'success')
          TextButton(
            onPressed: _cancel,
            child: Text(tr(_status == 'error' ? 'Đóng' : 'Hủy')),
          ),
        if (_status == 'error')
          FilledButton(
            onPressed: () {
              setState(() {
                _status = 'sending';
                _message = 'Đang gửi lệnh đăng ký...';
                _scanCount = 0;
                _isCancelled = false;
              });
              _startEnrollment();
            },
            style: FilledButton.styleFrom(
              backgroundColor: HrmPageChrome.primaryNavy,
            ),
            child: Text(tr('Thử lại')),
          ),
      ],
    );
  }
}

/// Dialog hiển thị tiến trình đăng ký khuôn mặt
class _FaceEnrollmentProgressDialog extends StatefulWidget {
  final DeviceUser user;
  final ApiService apiService;
  final Function(bool success, String message) onComplete;
  final bool isReEnroll;

  const _FaceEnrollmentProgressDialog({
    required this.user,
    required this.apiService,
    required this.onComplete,
    this.isReEnroll = false,
  });

  @override
  State<_FaceEnrollmentProgressDialog> createState() =>
      _FaceEnrollmentProgressDialogState();
}

class _FaceEnrollmentProgressDialogState
    extends State<_FaceEnrollmentProgressDialog> {
  String _status = 'sending';
  String _message = 'Đang gửi lệnh đăng ký khuôn mặt...';
  String? _commandId;
  bool _isCancelled = false;

  @override
  void initState() {
    super.initState();
    _startEnrollment();
  }

  Future<void> _startEnrollment() async {
    try {
      // Nếu đăng ký lại, xóa khuôn mặt cũ trên máy trước
      if (widget.isReEnroll) {
        setState(() {
          _message = 'Đang xóa khuôn mặt cũ trên máy...';
        });
        await widget.apiService.deleteDeviceUserFace(
          widget.user.deviceId,
          widget.user.pin,
        );
        // Đợi máy xử lý lệnh xóa
        await Future.delayed(const Duration(seconds: 3));
        if (_isCancelled) return;
        setState(() {
          _message = 'Đang gửi lệnh đăng ký lại khuôn mặt...';
        });
      }

      final result = await widget.apiService.enrollFaceWithResponse(
        widget.user.deviceId,
        widget.user.pin,
      );

      if (_isCancelled) return;

      if (result != null && result['isSuccess'] == true) {
        final data = result['data'];
        _commandId = data?['id'];

        setState(() {
          _status = 'waiting';
          _message =
              'Đã gửi lệnh.\nVui lòng nhìn thẳng vào camera trên máy chấm công.';
        });

        _pollCommandStatus();
      } else {
        setState(() {
          _status = 'error';
          _message = 'Không thể gửi lệnh đăng ký khuôn mặt';
        });
      }
    } catch (e) {
      if (_isCancelled) return;
      setState(() {
        _status = 'error';
        _message = AppErrorUtils.userMessage(e);
      });
    }
  }

  Future<void> _pollCommandStatus() async {
    if (_commandId == null || _isCancelled) return;

    for (int i = 0; i < 60 && !_isCancelled; i++) {
      await Future.delayed(const Duration(seconds: 2));

      if (_isCancelled) return;

      try {
        final status = await widget.apiService.getCommandStatus(_commandId!);

        if (_isCancelled) return;

        if (status != null) {
          final commandStatus = status['status']?.toString();

          if ((commandStatus == 'Sent' || commandStatus == '1') &&
              _status != 'scanning') {
            setState(() {
              _status = 'scanning';
              _message =
                  'Máy chấm công đang mở đăng ký khuôn mặt.\nNhìn MÀN HÌNH MÁY (không phải điện thoại),\nđứng trước camera khoảng 0.5–1m.';
            });
          }

          if (commandStatus == 'Success' || commandStatus == '2') {
            setState(() {
              _status = 'success';
              _message = 'Đăng ký khuôn mặt thành công!';
            });
            await Future.delayed(const Duration(seconds: 2));
            if (!_isCancelled) {
              widget.onComplete(
                  true, 'Đã đăng ký khuôn mặt cho ${widget.user.name}');
            }
            return;
          }

          if (commandStatus == 'Failed' || commandStatus == '3') {
            final errorMsg = status['errorMessage'] as String?;
            final displayError = (errorMsg == null ||
                    errorMsg.isEmpty ||
                    errorMsg == 'Command executed successfully')
                ? 'Vui lòng đứng trước camera máy chấm công và thử lại.'
                : errorMsg;
            setState(() {
              _status = 'error';
              _message = 'Đăng ký thất bại!\n$displayError';
            });
            return;
          }
        }
      } catch (e) {
        debugPrint('Error polling face enrollment: $e');
      }
    }

    if (!_isCancelled && _status != 'success' && _status != 'error') {
      setState(() {
        _status = 'error';
        _message = 'Hết thời gian chờ!\nVui lòng thử lại đăng ký khuôn mặt.';
      });
    }
  }

  void _cancel() {
    _isCancelled = true;
    widget.onComplete(false, 'Đã hủy đăng ký');
  }

  @override
  Widget build(BuildContext context) {
    return ScrollableAlertDialog(
      title: Row(
        children: [
          Icon(
            _status == 'success'
                ? Icons.check_circle
                : _status == 'error'
                    ? Icons.error
                    : Icons.face,
            color: _status == 'success'
                ? SboxColors.okSwatch
                : _status == 'error'
                    ? Colors.red
                    : SboxColors.okSwatch,
          ),
          const SizedBox(width: 8),
          Expanded(child: Text(tr('Đăng ký khuôn mặt'))),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Avatar / Face icon
          Container(
            width: 100,
            height: 100,
            decoration: BoxDecoration(
              color: _status == 'success'
                  ? SboxColors.okSwatch.shade50
                  : _status == 'error'
                      ? Colors.red.shade50
                      : SboxColors.okSwatch.shade50,
              shape: BoxShape.circle,
              border: Border.all(
                color: _status == 'success'
                    ? SboxColors.okSwatch.shade400
                    : _status == 'error'
                        ? Colors.red.shade400
                        : SboxColors.okSwatch.shade400,
                width: 3,
              ),
            ),
            child: _status == 'sending' || _status == 'waiting'
                ? const CircularProgressIndicator()
                : Icon(
                    _status == 'success'
                        ? Icons.check_circle
                        : _status == 'error'
                            ? Icons.error
                            : Icons.face,
                    size: 50,
                    color: _status == 'success'
                        ? SboxColors.okSwatch
                        : _status == 'error'
                            ? Colors.red
                            : SboxColors.okSwatch,
                  ),
          ),
          const SizedBox(height: 20),

          // Message
          Text(
            tr(_message),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              color: _status == 'error' ? Colors.red : null,
            ),
          ),

          // Hướng dẫn khi đang chờ quét
          if (_status == 'waiting' || _status == 'scanning') ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, color: Colors.orange, size: 20),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(tr('Nhìn thẳng vào camera máy chấm công\nvà giữ yên cho đến khi hoàn tất.'),
                      style: TextStyle(fontSize: 12, color: Colors.orange),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      actions: [
        if (_status != 'success')
          TextButton(
            onPressed: _cancel,
            child: Text(tr(_status == 'error' ? 'Đóng' : 'Hủy')),
          ),
        if (_status == 'error')
          FilledButton(
            onPressed: () {
              setState(() {
                _status = 'sending';
                _message = 'Đang gửi lệnh đăng ký khuôn mặt...';
                _isCancelled = false;
              });
              _startEnrollment();
            },
            style: FilledButton.styleFrom(
              backgroundColor: HrmPageChrome.primaryNavy,
            ),
            child: Text(tr('Thử lại')),
          ),
      ],
    );
  }
}

/// Một thao tác đồng bộ trong khung «Đồng bộ nhân viên với máy chấm công».
class _SyncActionInfo {
  const _SyncActionInfo({
    required this.icon,
    required this.title,
    required this.direction,
    required this.description,
    required this.onTap,
    this.warn = false,
  });

  final IconData icon;
  final String title;
  final String direction;
  final String description;
  final VoidCallback onTap;

  /// Thao tác có ghi đè dữ liệu → tô màu cảnh báo.
  final bool warn;
}
