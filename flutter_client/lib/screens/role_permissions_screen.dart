import 'package:flutter/material.dart';
import '../widgets/permission_preset_sheet.dart';
import 'package:provider/provider.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import '../services/api_service.dart';
import '../screens/settings_hub_screen.dart';
import '../utils/dashboard_permission_modules.dart';
import '../utils/permission_module_catalog.dart';
import '../utils/permission_module_labels.dart';
import '../utils/permission_navigation.dart';
import '../utils/permission_role_catalog.dart';
import '../utils/responsive_helper.dart';
import '../utils/store_role_helper.dart';
import '../widgets/hrm/hrm_settings_mobile_kit.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/loading_widget.dart';
import '../widgets/notification_overlay.dart';
import 'account_data_scope_panel.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../theme/sbox_tokens.dart';
class RolePermissionsScreen extends StatefulWidget {
  const RolePermissionsScreen({super.key});

  @override
  State<RolePermissionsScreen> createState() => _RolePermissionsScreenState();
}

class _RolePermissionsScreenState extends State<RolePermissionsScreen> {
  PermissionProvider get _perm =>
      Provider.of<PermissionProvider>(context, listen: false);

  final ApiService _apiService = ApiService();
  List<Map<String, dynamic>> _roles = [];
  List<Map<String, dynamic>> _modules = [];
  Map<String, dynamic>? _selectedRolePermissions;
  String? _selectedRoleName;
  bool _isLoading = true;
  bool _isLoadingPermissions = false;
  bool _isSaving = false;

  /// Lọc bảng theo một nhóm (null = tất cả nhóm).
  String? _filterGroupId;

  /// 0 = ma trận chức danh, 1 = phạm vi CN/PB theo tài khoản.
  int _section = 0;

  /// Back của Settings Hub khi drill-down danh sách quyền (mobile + embedded).
  VoidCallback? _savedHubBack;

  /// Fingerprint gói dịch vụ — rebuild catalog khi `allowedModules` tải xong.
  String? _packageModsKey;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    if (_savedHubBack != null) {
      SettingsHubScreen.internalBackCallback = _savedHubBack;
    }
    super.dispose();
  }

  void _updateEmbeddedBack() {
    if (!mounted || !HrmPageChrome.isEmbedded || !Responsive.isMobile(context)) {
      return;
    }
    if (_selectedRolePermissions != null) {
      _savedHubBack ??= SettingsHubScreen.internalBackCallback;
      SettingsHubScreen.internalBackCallback = () {
        if (!mounted) return;
        setState(() {
          _selectedRoleName = null;
          _selectedRolePermissions = null;
        });
        SettingsHubScreen.internalBackCallback = _savedHubBack;
        _savedHubBack = null;
      };
    } else if (_savedHubBack != null) {
      SettingsHubScreen.internalBackCallback = _savedHubBack;
      _savedHubBack = null;
    }
  }

  static bool _isLegacyDashboardModule(String? module) =>
      module == DashboardPermissionModules.legacyDashboard ||
      DashboardPermissionModules.allWidgets.contains(module ?? '');

  /// Luôn hiện trên UI phân quyền (đang ở màn này / quản trị tài khoản).
  static const _alwaysShowInPermissionUi = {'Role', 'UserManagement'};

  /// Chỉ hiện module thuộc gói dịch vụ cửa hàng (giống sidebar).
  bool _isModuleInServicePackage(String? module) {
    if (module == null || module.isEmpty) return false;
    // Dùng AI chung SBOX: cấp theo gói dịch vụ, không phân cho vai trò.
    if (module == 'AISharedKey') return false;
    if (_alwaysShowInPermissionUi.contains(module)) return true;
    final auth = Provider.of<AuthProvider>(context, listen: false);
    if (StoreRoleHelper.bypassesPackageFilter(auth.userRole)) return true;
    final allowed = auth.currentUser?.allowedModules;
    // Chưa tải my-modules — tạm hiện đủ; khi có gói sẽ lọc lại.
    if (allowed == null) return true;
    return PermissionNavigation.isAllowedByPackageOrRole(
      module,
      allowedModules: allowed,
      perm: _perm,
      bypassPackageFilter: false,
    );
  }

  List<PermissionUiGroup> get _packageVisibleGroups => PermissionRoleCatalog
      .groups
      .where((g) => g.moduleCodes.any(_isModuleInServicePackage))
      .toList();

  void _syncModulesWithPackage() {
    final key =
        Provider.of<AuthProvider>(context, listen: false)
            .currentUser
            ?.allowedModules
            ?.join('|');
    if (key == _packageModsKey) return;
    _packageModsKey = key;
    setState(() {
      _modules = _ensureUiModules(
        _modules.isNotEmpty ? _modules : _getAllModules(),
      );
    });
  }

  static const List<String> _systemRoleOrder = [
    'Admin',
    'Director',
    'Accountant',
    'DepartmentHead',
    'Manager',
    'Cashier',
    'Waiter',
    'Kitchen',
    'Employee',
    'User',
  ];

  List<Map<String, dynamic>> _sortRoles(List<Map<String, dynamic>> roles) {
    int orderKey(String? name) {
      if (name == null) return 999;
      final i = _systemRoleOrder.indexWhere(
          (r) => r.toLowerCase() == name.toLowerCase());
      return i >= 0 ? i : 100 + name.toLowerCase().codeUnitAt(0);
    }

    final sorted = List<Map<String, dynamic>>.from(roles);
    sorted.sort((a, b) {
      final ka = orderKey(a['roleName'] as String?);
      final kb = orderKey(b['roleName'] as String?);
      final c = ka.compareTo(kb);
      if (c != 0) return c;
      return ((a['roleDisplayName'] ?? '') as String)
          .compareTo((b['roleDisplayName'] ?? '') as String);
    });
    return sorted;
  }

  /// Gộp module từ API với catalog UI (8 khối Tổng quan, …) — DB có thể chưa seed kịp.
  List<Map<String, dynamic>> _ensureUiModules(
      List<Map<String, dynamic>> apiModules) {
    final byModule = <String, Map<String, dynamic>>{};
    for (final m in apiModules) {
      final mod = m['module'] as String?;
      if (mod != null && mod.isNotEmpty) {
        byModule[mod] = Map<String, dynamic>.from(m);
      }
    }

    void upsert(Map<String, dynamic> def) {
      final mod = def['module'] as String?;
      if (mod == null || !PermissionRoleCatalog.showInPermissionUi(mod)) return;
      final existing = byModule[mod];
      if (existing != null) {
        byModule[mod] = {
          ...existing,
          'moduleDisplayName': PermissionModuleLabels.resolve(
            mod,
            def['moduleDisplayName'] as String? ??
                existing['moduleDisplayName'] as String?,
          ),
          'displayOrder': existing['displayOrder'] ?? def['displayOrder'],
        };
        return;
      }
      final copy = Map<String, dynamic>.from(def);
      copy['moduleDisplayName'] = PermissionModuleLabels.resolve(
        mod,
        def['moduleDisplayName'] as String?,
      );
      final guid = PermissionModuleCatalog.idsByModule[mod];
      if (guid != null) copy['id'] = guid;
      byModule[mod] = copy;
    }

    for (final def in _getAllModules()) {
      upsert(def);
    }
    for (final g in PermissionRoleCatalog.groups) {
      for (final code in g.moduleCodes) {
        if (byModule.containsKey(code)) continue;
        final fromDefs = _getAllModules()
            .where((m) => m['module'] == code)
            .cast<Map<String, dynamic>?>()
            .firstOrNull;
        if (fromDefs != null) {
          upsert(fromDefs);
        } else {
          upsert({
            'id': PermissionModuleCatalog.idsByModule[code] ?? '',
            'module': code,
            'moduleDisplayName': code,
            'displayOrder': 999,
          });
        }
      }
    }

    final list = byModule.values
        .where((m) => _isModuleInServicePackage(m['module'] as String?))
        .toList();
    list.sort((a, b) =>
        ((a['displayOrder'] as int?) ?? 999)
            .compareTo((b['displayOrder'] as int?) ?? 999));
    return list;
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        _apiService.getRoles(),
        _apiService.getPermissionModules(),
      ]);
      setState(() {
        _roles = _sortRoles(List<Map<String, dynamic>>.from(results[0]));
        _modules = _ensureUiModules(List<Map<String, dynamic>>.from(results[1]));
      });

      // Fallback: if API returns empty, use defaults
      if (_roles.isEmpty) {
        _loadSampleData();
      }
      if (_modules.isEmpty) {
        setState(() => _modules = _ensureUiModules(_getAllModules()));
      }
    } catch (e) {
      // Use sample data
      _loadSampleData();
    } finally {
      setState(() => _isLoading = false);
    }
  }

  void _loadSampleData() {
    setState(() {
      _roles = _sortRoles([
        {
          'roleName': 'Admin',
          'roleDisplayName': 'Quản trị viên',
          'permissionCount': 42
        },
        {
          'roleName': 'Director',
          'roleDisplayName': 'Giám đốc',
          'permissionCount': 42
        },
        {
          'roleName': 'Accountant',
          'roleDisplayName': 'Kế toán',
          'permissionCount': 42
        },
        {
          'roleName': 'DepartmentHead',
          'roleDisplayName': 'Trưởng phòng',
          'permissionCount': 42
        },
        {
          'roleName': 'Manager',
          'roleDisplayName': 'Quản lý',
          'permissionCount': 42
        },
        {
          'roleName': 'Cashier',
          'roleDisplayName': 'Thu ngân',
          'permissionCount': 42
        },
        {
          'roleName': 'Waiter',
          'roleDisplayName': 'Order',
          'permissionCount': 42
        },
        {
          'roleName': 'Kitchen',
          'roleDisplayName': 'Bếp / Bar',
          'permissionCount': 42
        },
        {
          'roleName': 'Employee',
          'roleDisplayName': 'Nhân viên',
          'permissionCount': 42
        },
        {
          'roleName': 'User',
          'roleDisplayName': 'Người dùng',
          'permissionCount': 42
        },
      ]);
      _modules = _ensureUiModules(_getAllModules());
    });
  }

  /// Định nghĩa các quyền thực sự có nghĩa cho từng module.
  /// Quyền KHÔNG có trong set sẽ bị ẩn (hiển thị dấu trừ) trong bảng phân quyền.
  static const Map<String, Set<String>> _moduleCapabilities = {
    // ── TỔNG QUAN ──
    'Home': {'canView'},
    'Notification': {'canView', 'canDelete'},
    'DashboardAttendanceOverview': {'canView'},
    'DashboardHrInsights': {'canView'},
    'DashboardTodaySchedule': {'canView'},
    'DashboardRealtimeAttendance': {'canView'},
    'DashboardAbsent': {'canView'},
    'DashboardLateEarly': {'canView'},
    'DashboardKpiPanel': {'canView'},
    'DashboardInternalNews': {'canView'},
    // ── HỒ SƠ NHÂN SỰ ──
    'Employee': {'canView', 'canCreate', 'canEdit', 'canDelete', 'canExport'},
    'Department': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'SalarySettings': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'HrDocument': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'OrgChart': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    // ── CHẤM CÔNG ──
    'DeviceUser': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Leave': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove',
    },
    'Overtime': {'canView', 'canCreate', 'canApprove'},
    'ShiftSwap': {'canView', 'canCreate', 'canApprove'},
    'Attendance': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
    },
    'AttendanceCorrection': {
      'canView',
      'canCreate',
      'canDelete',
      'canApprove',
    },
    'WorkSchedule': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove'
    },
    'AttendanceSummary': {'canView', 'canExport'},
    'AttendanceByShift': {'canView', 'canExport'},
    'AttendanceApproval': {
      'canView',
      'canApprove',
      'canExport',
      'canDelete',
    },
    'ScheduleApproval': {'canView', 'canApprove', 'canDelete'},
    'Payroll': {'canView', 'canExport'},
    'Payslip': {'canView', 'canExport'},
    // ── BÁO CÁO ──
    'AttendanceReport': {'canView', 'canExport'},
    'HrAnalyticsReport': {'canView', 'canExport'},
    'PosReportStayGuests': {'canView', 'canExport'},
    'PosReportSessionExpiry': {'canView', 'canExport'},
    // ── TÀI CHÍNH ──
    'BonusPenalty': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove',
    },
    'PenaltyTickets': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canApprove',
    },
    'AdvanceRequests': {
      'canView',
      'canCreate',
      'canApprove',
      'canExport',
      'canDelete',
    },
    'BusinessTripExpense': {
      'canView',
      'canCreate',
      'canEdit',
      'canApprove',
      'canExport',
      'canDelete',
    },
    'CashTransaction': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove',
    },
    'BankAccount': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    // ── QUẢN LÝ VẬN HÀNH ──
    'Asset': {'canView', 'canCreate', 'canEdit', 'canDelete', 'canExport'},
    'Task': {'canView', 'canCreate', 'canEdit', 'canDelete', 'canExport'},
    'Communication': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'KPI': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove',
    },
    'Production': {'canView', 'canCreate', 'canEdit', 'canDelete', 'canExport'},
    'MobileDeviceRegistration': {'canView', 'canApprove'},
    'MobileAttendanceApproval': {'canView', 'canApprove'},
    'Meal': {'canView', 'canCreate', 'canEdit', 'canDelete', 'canExport'},
    'FieldCheckIn': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Feedback': {'canView', 'canCreate', 'canDelete', 'canApprove'},
    // ── BÁO CÁO — chỉ xem + xuất ──
    'LeaveReport': {'canView', 'canExport'},
    'CashReport': {'canView', 'canExport'},
    'HkdBooks': {'canView', 'canEdit', 'canExport'},
    'PenaltyReport': {'canView', 'canExport'},
    'AdvanceReport': {'canView', 'canExport'},
    'BusinessTripReport': {'canView', 'canExport'},
    'AssetReport': {'canView', 'canExport'},
    // ── CÀI ĐẶT ──
    'SettingsHub': {'canView', 'canEdit'},
    'ShiftSetup': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'MobileAttendance': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canApprove',
    },
    'Holiday': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Device': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canApprove',
    },
    'Branch': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Geofence': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'DepartmentPermission': {'canView', 'canCreate', 'canDelete'},
    'Allowance': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'PenaltySetup': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Insurance': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Tax': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'ProductSalary': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'UserManagement': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'Role': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'SystemSettings': {'canView', 'canEdit'},
    'NotificationSettings': {'canView', 'canEdit'},
    'AIGemini': {'canView', 'canEdit'},
    'PosSell': {
      // Xem = vào màn bán; Thêm = Order/tạm tính; Sửa = tách bill / trả bàn; Duyệt = Thanh toán
      'canView',
      'canCreate',
      'canEdit',
      'canApprove',
    },
    'PosProducts': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
    },
    'PosPrintTemplates': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
    },
    'PosSaleOrders': {'canView', 'canEdit', 'canDelete', 'canExport'},
    'PosPromotions': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'PosQuotes': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove',
    },
    // Quyền con bán hàng — tick riêng (trước đây đi theo «Duyệt» của Bán hàng).
    'PosSellPriceEdit': {'canView', 'canEdit'},
    'PosSellDiscount': {'canView', 'canEdit'},
    'PosSellCancelPaid': {'canView', 'canApprove'},
    // Hủy món đã gửi bếp: không tick → order / thu ngân cần quản lý nhập mật khẩu duyệt.
    'PosSellVoidSent': {'canView', 'canApprove'},
    // In tạm tính: không tick → tài khoản chỉ gọi món / báo bếp, không in phiếu tạm tính cho khách.
    'PosSellPrintBill': {'canView', 'canApprove'},
    'PosViewCost': {'canView'},
    // Điều chỉnh công nợ & hạn mức: Sửa = nhập nợ đầu kỳ / sửa nợ / đặt hạn mức.
    'PosDebtAdjust': {'canView', 'canEdit'},
    // Check-in gym: Thêm = check-in / mở cửa / thêm hội viên lên máy; Sửa = bảo lưu, khung giờ, gỡ hội viên.
    'PosGymCheckIn': {'canView', 'canCreate', 'canEdit', 'canExport'},
    // PT: Xem = khách mình phụ trách + lịch; Thêm = đặt lịch, đo thể trạng, đánh giá, phác đồ; Sửa = đổi lịch, gửi link.
    'PosGymTrainer': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'PosSaleReturns': {
      // Xem = menu/danh sách; Duyệt = thực hiện trả / hủy phiếu trả
      'canView',
      'canApprove',
    },
    'PosPurchaseReceipts': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
    },
    'PosPurchaseReturns': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
    },
    'PosStockCounts': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
    },
    'PosDamageIssues': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
    },
    'PosInternalUseIssues': {
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
    },
    'PosSalesReport': {'canView', 'canExport'},
    'PosReportRevenue': {'canView', 'canExport'},
    'PosReportSoldGoods': {'canView', 'canExport'},
    'PosReportStock': {'canView', 'canExport'},
    'PosReportPurchases': {'canView', 'canExport'},
    'PosReportPayment': {'canView', 'canExport'},
    'PosReportDebt': {'canView', 'canExport'},
    'PosReportExpiry': {'canView', 'canExport'},
    'PosReportProfit': {'canView', 'canExport'},
    'PosReportExpense': {'canView', 'canExport'},
    'PosReportEndOfDay': {'canView', 'canExport'},
    'PosReportStaffRevenue': {'canView', 'canExport'},
    'PosReportStaffCommission': {'canView', 'canExport'},
    'PosReportCashbook': {'canView', 'canExport'},
    'PosReportPnl': {'canView', 'canExport'},
    'PosReportVoucher': {'canView', 'canExport'},
    'PosEInvoice': {'canView', 'canEdit', 'canExport', 'canApprove'},
    'PosKds': {'canView', 'canCreate'},
    'PosQrOrder': {'canView', 'canEdit', 'canApprove'},
    'PosCashierShift': {'canView', 'canCreate'},
    'PosPrinters': {'canView', 'canEdit', 'canExport'},
    'PosStorePrinters': {'canView', 'canEdit'},
    'PosShipping': {'canView', 'canCreate', 'canEdit', 'canExport'},
    'PosBooking': {'canView', 'canCreate', 'canEdit'},
    'PosCustomers': {'canView', 'canCreate', 'canEdit', 'canDelete'},
    'PosWarranty': {'canView'},
    'PosCustomerDisplay': {'canView', 'canCreate', 'canEdit'},
    'Settings': {'canView', 'canEdit'},
  };

  /// Trả về true nếu module hỗ trợ quyền này
  static bool _moduleSupports(String? module, String permType) {
    if (module == null) return true;
    final caps = _moduleCapabilities[module];
    if (caps == null) return true; // module lạ → hiện tất cả
    return caps.contains(permType);
  }

  static List<Map<String, dynamic>> _getAllModules() =>
      PermissionRoleCatalog.buildDefaultModuleList();

  Future<void> _selectRole(String roleName) async {
    setState(() {
      _selectedRoleName = roleName;
      _isLoadingPermissions = true;
    });

    try {
      // Check if we already have permissions loaded from getRoles() (GET /all)
      final existingRole = _roles.firstWhere(
        (r) =>
            r['roleName'] == roleName &&
            r['permissions'] != null &&
            (r['permissions'] as List).isNotEmpty,
        orElse: () => {},
      );

      if (existingRole.isNotEmpty) {
        setState(() {
          _selectedRolePermissions = Map<String, dynamic>.from(existingRole);
        });
      } else {
        final permissions = await _apiService.getRolePermissions(roleName);
        if (permissions.isNotEmpty && permissions.containsKey('permissions')) {
          setState(() {
            _selectedRolePermissions = Map<String, dynamic>.from(permissions);
          });
        } else {
          _loadSamplePermissions(roleName);
        }
      }
    } catch (e) {
      // Use sample permissions
      _loadSamplePermissions(roleName);
    } finally {
      if (_selectedRolePermissions != null) {
        _normalizeLoadedPermissions();
      }
      setState(() => _isLoadingPermissions = false);
      _updateEmbeddedBack();
    }
  }

  /// Gộp module mới từ API catalog; đồng bộ quyền Dashboard legacy → từng widget.
  void _normalizeLoadedPermissions() {
    if (_selectedRolePermissions == null) return;
    final catalog =
        _ensureUiModules(_modules.isNotEmpty ? _modules : _getAllModules());
    final permissions = List<Map<String, dynamic>>.from(
        _selectedRolePermissions!['permissions'] ?? []);

    for (final m in catalog) {
      final mod = m['module'] as String?;
      if (mod == null || mod == DashboardPermissionModules.legacyDashboard) {
        continue;
      }
      if (permissions.any((p) => p['module'] == mod)) continue;
      permissions.add({
        'permissionId': m['id'],
        'module': mod,
        'moduleDisplayName': m['moduleDisplayName'],
        'displayOrder': m['displayOrder'],
        'canView': false,
        'canCreate': false,
        'canEdit': false,
        'canDelete': false,
        'canExport': false,
        'canApprove': false,
      });
    }

    Map<String, dynamic>? legacy;
    for (final p in permissions) {
      if (p['module'] == DashboardPermissionModules.legacyDashboard) {
        legacy = p;
        break;
      }
    }
    if (legacy != null && legacy['canView'] == true) {
      for (final code in DashboardPermissionModules.allWidgets) {
        final idx = permissions.indexWhere((p) => p['module'] == code);
        if (idx >= 0) {
          permissions[idx] = Map<String, dynamic>.from(permissions[idx]);
          permissions[idx]['canView'] = true;
        }
      }
    }

    // Ẩn module Dashboard cũ trên UI — quyền đã map sang từng widget.
    permissions.removeWhere(
      (p) => p['module'] == DashboardPermissionModules.legacyDashboard,
    );

    for (var i = 0; i < permissions.length; i++) {
      final mod = permissions[i]['module'] as String?;
      final uiName = PermissionModuleLabels.forModule(mod);
      if (uiName == null) continue;
      permissions[i] = Map<String, dynamic>.from(permissions[i]);
      permissions[i]['moduleDisplayName'] = uiName;
    }

    _selectedRolePermissions!['permissions'] = permissions;
  }

  void _loadSamplePermissions(String roleName) {
    final roleDisplay = _roles.firstWhere(
      (r) => r['roleName'] == roleName,
      orElse: () => {'roleDisplayName': roleName},
    )['roleDisplayName'];

    final modules = _modules.isNotEmpty ? _modules : _getAllModules();

    setState(() {
      _selectedRolePermissions = {
        'roleName': roleName,
        'roleDisplayName': roleDisplay,
        'permissions': modules.map((m) {
          final perm = _getDefaultPermission(roleName, m['module'] as String);
          return {
            'permissionId': m['id'],
            'module': m['module'],
            'moduleDisplayName': m['moduleDisplayName'],
            'displayOrder': m['displayOrder'],
            ...perm,
          };
        }).toList(),
      };
    });
  }

  static Map<String, bool> _getDefaultPermission(
      String roleName, String module) {
    switch (roleName.toLowerCase()) {
      case 'admin':
        return {
          'canView': true,
          'canCreate': true,
          'canEdit': true,
          'canDelete': true,
          'canExport': true,
          'canApprove': true
        };

      case 'director':
        if (['Settings', 'Device', 'Geofence', 'DeviceUser'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        if (['Store', 'Role', 'UserManagement'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': true,
            'canApprove': false
          };
        }
        return {
          'canView': true,
          'canCreate': true,
          'canEdit': true,
          'canDelete': true,
          'canExport': true,
          'canApprove': true
        };

      case 'accountant':
        if (module == 'BusinessTripExpense') {
          return {
            'canView': true,
            'canCreate': true,
            'canEdit': true,
            'canDelete': true,
            'canExport': true,
            'canApprove': true,
          };
        }
        if ([
          'Salary',
          'Payslip',
          'Allowance',
          'Insurance',
          'Tax',
          'Advance',
          'Transaction',
          'CashTransaction',
          'BankAccount',
          'Benefit',
          'BusinessTripExpense',
        ].contains(module)) {
          return {
            'canView': true,
            'canCreate': true,
            'canEdit': true,
            'canDelete': true,
            'canExport': true,
            'canApprove': false
          };
        }
        if (['Report', 'Employee', 'Attendance'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': true,
            'canApprove': false
          };
        }
        if (module == 'Notification') {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': true,
            'canExport': false,
            'canApprove': false
          };
        }
        if (_isLegacyDashboardModule(module) ||
            ['Leave', 'Shift', 'Holiday', 'Overtime'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        return {
          'canView': false,
          'canCreate': false,
          'canEdit': false,
          'canDelete': false,
          'canExport': false,
          'canApprove': false
        };

      case 'departmenthead':
        if ([
          'Employee',
          'Attendance',
          'Leave',
          'Shift',
          'Overtime',
          'AttendanceCorrection',
          'WorkSchedule',
          'ShiftSwap',
          'Task',
          'KPI',
          'HrDocument'
        ].contains(module)) {
          return {
            'canView': true,
            'canCreate': true,
            'canEdit': true,
            'canDelete': false,
            'canExport': true,
            'canApprove': true
          };
        }
        if (['Notification', 'Communication'].contains(module)) {
          return {
            'canView': true,
            'canCreate': true,
            'canEdit': false,
            'canDelete': module == 'Notification',
            'canExport': false,
            'canApprove': false
          };
        }
        if (['Report', 'Salary', 'Payslip'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': true,
            'canApprove': false
          };
        }
        if (_isLegacyDashboardModule(module) ||
            [
              'Allowance',
              'Holiday',
              'Insurance',
              'Advance',
              'ShiftTemplate',
              'ShiftSalaryLevel',
              'Benefit',
              'Asset',
              'OrgChart',
              'Department'
            ].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        return {
          'canView': false,
          'canCreate': false,
          'canEdit': false,
          'canDelete': false,
          'canExport': false,
          'canApprove': false
        };

      case 'manager':
        if (['Settings', 'Store', 'Role'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        if (module == 'Notification') {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': true,
            'canExport': false,
            'canApprove': false
          };
        }
        return {
          'canView': true,
          'canCreate': true,
          'canEdit': true,
          'canDelete': false,
          'canExport': true,
          'canApprove': true
        };

      case 'employee':
        if (module == 'Notification') {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': true,
            'canExport': false,
            'canApprove': false
          };
        }
        if (_isLegacyDashboardModule(module) ||
            ['Attendance', 'Payslip', 'Shift'].contains(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        if (['Leave', 'ShiftSwap', 'AttendanceCorrection', 'Overtime',
                'AdvanceRequests', 'BusinessTripExpense']
            .contains(module)) {
          return {
            'canView': true,
            'canCreate': true,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        if (module == 'Task') {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': true,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        return {
          'canView': false,
          'canCreate': false,
          'canEdit': false,
          'canDelete': false,
          'canExport': false,
          'canApprove': false
        };

      case 'user':
        if (_isLegacyDashboardModule(module)) {
          return {
            'canView': true,
            'canCreate': false,
            'canEdit': false,
            'canDelete': false,
            'canExport': false,
            'canApprove': false
          };
        }
        return {
          'canView': false,
          'canCreate': false,
          'canEdit': false,
          'canDelete': false,
          'canExport': false,
          'canApprove': false
        };

      default:
        return {
          'canView': false,
          'canCreate': false,
          'canEdit': false,
          'canDelete': false,
          'canExport': false,
          'canApprove': false
        };
    }
  }

  /// Mẫu phân quyền dựng sẵn: áp dụng thẳng cho nhiều vai trò, hoặc nạp vào bảng để chỉnh rồi lưu.
  Future<void> _openPresets({String? focusRole}) async {
    final res = await PermissionPresetSheet.show(context, focusRole: focusRole);
    if (res == null || !mounted) return;
    if (res.isApplied) {
      await _loadData();
      if (mounted && _selectedRoleName != null) await _selectRole(_selectedRoleName!);
      return;
    }
    setState(() {
      _selectedRoleName = res.roleName;
      _selectedRolePermissions = Map<String, dynamic>.from(res.preview!);
      _normalizeLoadedPermissions();
    });
    appNotification.showInfo(
      title: 'Đang xem mẫu — chưa lưu',
      message: tr('Chỉnh từng quyền nếu cần rồi bấm «Lưu thay đổi» để áp dụng cho vai trò.'),
    );
  }

  Future<void> _savePermissions() async {
    if (_selectedRolePermissions == null) return;
    if (!_perm.canEdit('Role')) return;
    // Quản trị viên / Giám đốc luôn toàn quyền trên máy chủ — bảng quyền không có tác dụng.
    if (StoreRoleHelper.isFullAccess(_selectedRoleName)) {
      appNotification.showWarning(
        title: 'Vai trò toàn quyền',
        message: tr('Quản trị viên và Giám đốc luôn có toàn quyền trong cửa hàng (theo gói dịch vụ). Không cần phân quyền.'),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final res = await _apiService.saveRolePermissions(_selectedRolePermissions!);
      if (res['isSuccess'] != true) {
        // Vd: không được sửa quyền vai trò ngang / cao hơn mình.
        appNotification.showError(
          title: 'Không lưu được',
          message: res['message']?.toString() ?? 'Không thể lưu phân quyền',
        );
        return;
      }
      appNotification.showSuccess(
        title: 'Thành công',
        message: 'Đã lưu phân quyền cho ${_selectedRolePermissions!['roleDisplayName']}',
      );
      _loadData(); // Reload to update permission count
    } catch (e) {
      appNotification.showError(
        title: 'Lỗi',
        message: tr('Không thể lưu phân quyền: $e'),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  void _togglePermission(int index, String permissionType) {
    if (_selectedRolePermissions == null) return;

    setState(() {
      final permissions = List<Map<String, dynamic>>.from(
          _selectedRolePermissions!['permissions']);
      permissions[index] = Map<String, dynamic>.from(permissions[index]);
      permissions[index][permissionType] =
          !(permissions[index][permissionType] ?? false);
      _selectedRolePermissions!['permissions'] = permissions;
    });
  }

  void _toggleAllForModule(int index, bool value) {
    if (_selectedRolePermissions == null) return;

    setState(() {
      final permissions = List<Map<String, dynamic>>.from(
          _selectedRolePermissions!['permissions']);
      permissions[index] = Map<String, dynamic>.from(permissions[index]);
      final mod = permissions[index]['module'] as String?;
      if (_moduleSupports(mod, 'canView')) {
        permissions[index]['canView'] = value;
      }
      if (_moduleSupports(mod, 'canCreate')) {
        permissions[index]['canCreate'] = value;
      }
      if (_moduleSupports(mod, 'canEdit')) {
        permissions[index]['canEdit'] = value;
      }
      if (_moduleSupports(mod, 'canDelete')) {
        permissions[index]['canDelete'] = value;
      }
      if (_moduleSupports(mod, 'canExport')) {
        permissions[index]['canExport'] = value;
      }
      if (_moduleSupports(mod, 'canApprove')) {
        permissions[index]['canApprove'] = value;
      }
      _selectedRolePermissions!['permissions'] = permissions;
    });
  }

  void _setAllPermissions(String permissionType, bool value) {
    if (_selectedRolePermissions == null) return;

    setState(() {
      final permissions = List<Map<String, dynamic>>.from(
          _selectedRolePermissions!['permissions']);
      for (int i = 0; i < permissions.length; i++) {
        permissions[i] = Map<String, dynamic>.from(permissions[i]);
        permissions[i][permissionType] = value;
      }
      _selectedRolePermissions!['permissions'] = permissions;
    });
  }

  // Chọn tất cả quyền cho role
  void _selectAllPermissions() {
    if (_selectedRolePermissions == null) return;

    setState(() {
      final permissions = List<Map<String, dynamic>>.from(
          _selectedRolePermissions!['permissions']);
      for (int i = 0; i < permissions.length; i++) {
        permissions[i] = Map<String, dynamic>.from(permissions[i]);
        permissions[i]['canView'] = true;
        permissions[i]['canCreate'] = true;
        permissions[i]['canEdit'] = true;
        permissions[i]['canDelete'] = true;
        permissions[i]['canExport'] = true;
        permissions[i]['canApprove'] = true;
      }
      _selectedRolePermissions!['permissions'] = permissions;
    });
  }

  List<Map<String, dynamic>> _allPermissions() =>
      List<Map<String, dynamic>>.from(
          _selectedRolePermissions!['permissions'] ?? []);

  List<Map<String, dynamic>> _visiblePermissions() {
    var list = PermissionRoleCatalog.sortForUi(_allPermissions())
        .where((p) => _isModuleInServicePackage(p['module'] as String?))
        .toList();
    if (_filterGroupId != null) {
      final g = PermissionRoleCatalog.groupById(_filterGroupId!);
      if (g != null) {
        final codes = g.moduleCodes.toSet();
        list = list.where((p) => codes.contains(p['module'])).toList();
      }
    }
    return list;
  }

  int _permissionIndex(String module) {
    final permissions = _allPermissions();
    return permissions.indexWhere((p) => p['module'] == module);
  }

  void _applyGroup(String groupId, PermissionBundleLevel level) {
    final g = PermissionRoleCatalog.groupById(groupId);
    if (g == null || _selectedRolePermissions == null) return;
    final codes =
        g.moduleCodes.where(_isModuleInServicePackage).toList(growable: false);
    if (codes.isEmpty) return;
    setState(() {
      final permissions = _allPermissions();
      PermissionRoleCatalog.applyToPermissionsList(
        permissions,
        moduleCodes: codes,
        level: level,
        moduleSupports: _moduleSupports,
      );
      _selectedRolePermissions!['permissions'] = permissions;
    });
  }

  String _levelLabel(PermissionBundleLevel level) {
    switch (level) {
      case PermissionBundleLevel.none:
        return 'Tắt';
      case PermissionBundleLevel.viewOnly:
        return 'Chỉ xem';
      case PermissionBundleLevel.operate:
        return 'Vận hành';
      case PermissionBundleLevel.full:
        return 'Toàn quyền';
    }
  }

  Widget _buildGroupFilterBar() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(bottom: BorderSide(color: SboxColors.slate200)),
      ),
      child: Row(
        children: [
          Text(tr('Lọc nhóm:'),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: SboxColors.slate600)),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  FilterChip(
                    label: Text(tr('Tất cả')),
                    selected: _filterGroupId == null,
                    onSelected: (_) => setState(() => _filterGroupId = null),
                  ),
                  const SizedBox(width: 6),
                  for (final g in _packageVisibleGroups)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: FilterChip(
                        avatar: Icon(g.icon, size: 16, color: g.color),
                        label: Text(tr(g.title)),
                        selected: _filterGroupId == g.id,
                        onSelected: (_) =>
                            setState(() => _filterGroupId = g.id),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPermissionRow(Map<String, dynamic> perm) {
    final modKey = perm['module'] as String?;
    final globalIndex = _permissionIndex(modKey ?? '');
    if (globalIndex < 0) return const SizedBox.shrink();

    final supportedDesktop = [
      'canView',
      'canCreate',
      'canEdit',
      'canDelete',
      'canExport',
      'canApprove',
    ].where((p) => _moduleSupports(modKey, p));
    final allChecked = supportedDesktop.isNotEmpty &&
        supportedDesktop.every((p) => perm[p] == true);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 200,
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: _getModuleColor(perm['module'])
                        .withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    _getModuleIcon(perm['module']),
                    size: 16,
                    color: _getModuleColor(perm['module']),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tr(perm['moduleDisplayName'] ?? perm['module']),
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ),
          _buildPermissionCheckbox(globalIndex, 'canView', perm['canView'] ?? false,
              supported: _moduleSupports(modKey, 'canView')),
          _buildPermissionCheckbox(globalIndex, 'canCreate', perm['canCreate'] ?? false,
              supported: _moduleSupports(modKey, 'canCreate')),
          _buildPermissionCheckbox(globalIndex, 'canEdit', perm['canEdit'] ?? false,
              supported: _moduleSupports(modKey, 'canEdit')),
          _buildPermissionCheckbox(globalIndex, 'canDelete', perm['canDelete'] ?? false,
              supported: _moduleSupports(modKey, 'canDelete')),
          _buildPermissionCheckbox(globalIndex, 'canExport', perm['canExport'] ?? false,
              supported: _moduleSupports(modKey, 'canExport')),
          _buildPermissionCheckbox(globalIndex, 'canApprove', perm['canApprove'] ?? false,
              supported: _moduleSupports(modKey, 'canApprove')),
          SizedBox(
            width: 90,
            child: Center(
              child: Checkbox(
                value: allChecked,
                onChanged: _perm.canEdit('Role')
                    ? (value) =>
                        _toggleAllForModule(globalIndex, value ?? false)
                    : null,
                activeColor: HrmPageChrome.primaryNavy,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupedPermissionSections() {
    final visible = _visiblePermissions();
    final byGroup = <String, List<Map<String, dynamic>>>{};
    for (final p in visible) {
      final gid =
          PermissionRoleCatalog.groupIdForModule(p['module'] as String?) ??
              'other';
      byGroup.putIfAbsent(gid, () => []).add(p);
    }

    final sectionOrder = [
      ..._packageVisibleGroups.map((g) => g.id),
      'other',
    ];

    return Column(
      children: [
        for (final gid in sectionOrder)
          if (byGroup.containsKey(gid)) ...[
            _buildGroupSectionHeader(gid, byGroup[gid]!),
            ...byGroup[gid]!.map(_buildPermissionRow),
            const Divider(height: 1, color: SboxColors.slate200),
          ],
      ],
    );
  }

  Widget _buildGroupSectionHeader(
      String groupId, List<Map<String, dynamic>> items) {
    final g = PermissionRoleCatalog.groupById(groupId);
    final title = g?.title ?? 'Khác';
    final desc = g?.description ?? '';
    final color = g?.color ?? SboxColors.slate400;
    final icon = g?.icon ?? Icons.folder_outlined;
    final enabledCount =
        items.where((p) => p['canView'] == true).length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: color.withValues(alpha: 0.06),
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr(title),
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: color)),
                if (desc.isNotEmpty)
                  Text(tr(desc),
                      style: const TextStyle(
                          fontSize: 11, color: SboxColors.slate500)),
              ],
            ),
          ),
          Text(tr('$enabledCount/${items.length}'),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: color)),
          const SizedBox(width: 8),
          PopupMenuButton<PermissionBundleLevel>(
            tooltip: tr('Áp dụng cho cả nhóm'),
            icon: Icon(Icons.more_vert, size: 20, color: color),
            onSelected: (level) {
              if (g != null) _applyGroup(g.id, level);
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: PermissionBundleLevel.viewOnly,
                  child: Text(tr('Nhóm: Chỉ xem'))),
              PopupMenuItem(
                  value: PermissionBundleLevel.operate,
                  child: Text(tr('Nhóm: Vận hành'))),
              PopupMenuItem(
                  value: PermissionBundleLevel.full,
                  child: Text(tr('Nhóm: Toàn quyền'))),
              PopupMenuItem(
                  value: PermissionBundleLevel.none,
                  child: Text(tr('Nhóm: Tắt hết'))),
            ],
          ),
        ],
      ),
    );
  }

  // Bỏ tất cả quyền cho role
  void _deselectAllPermissions() {
    if (_selectedRolePermissions == null) return;

    setState(() {
      final permissions = List<Map<String, dynamic>>.from(
          _selectedRolePermissions!['permissions']);
      for (int i = 0; i < permissions.length; i++) {
        permissions[i] = Map<String, dynamic>.from(permissions[i]);
        permissions[i]['canView'] = false;
        permissions[i]['canCreate'] = false;
        permissions[i]['canEdit'] = false;
        permissions[i]['canDelete'] = false;
        permissions[i]['canExport'] = false;
        permissions[i]['canApprove'] = false;
      }
      _selectedRolePermissions!['permissions'] = permissions;
    });
  }

  void _showAddRoleDialog() {
    final nameController = TextEditingController();
    final displayNameController = TextEditingController();
    final isMobile = Responsive.isMobile(context);
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => ScrollableAlertDialog(
        insetPadding: isMobile
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(isMobile ? 0 : 16)),
        title: Text(tr('Thêm chức danh mới')),
        content: SizedBox(
          width: isMobile ? double.infinity : null,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                decoration: InputDecoration(
                  labelText: tr('Mã chức danh'),
                  hintText: tr('VD: HRManager, HRSettings...'),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: displayNameController,
                decoration: InputDecoration(
                  labelText: tr('Tên hiển thị'),
                  hintText: tr('VD: HR tổng quan, HR thiết lập...'),
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () async {
              nameController.text = nameController.text.trim();
              displayNameController.text = displayNameController.text.trim();
              if (nameController.text.isEmpty ||
                  displayNameController.text.isEmpty) {
                appNotification.showWarning(
                    title: 'Cảnh báo',
                    message: tr('Vui lòng nhập đầy đủ thông tin'));
                return;
              }
              // Mã nằm trong đường dẫn API + so khớp vai trò: chỉ chữ không dấu / số / gạch dưới.
              if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{1,39}$')
                  .hasMatch(nameController.text)) {
                appNotification.showWarning(
                    title: 'Cảnh báo',
                    message: tr(
                        'Mã chức danh chỉ gồm chữ không dấu, số và dấu gạch dưới, bắt đầu bằng chữ, 2–40 ký tự.'));
                return;
              }

              // Trùng mã (không phân biệt hoa thường) với chức danh đã có / chức danh hệ thống.
              final code = nameController.text.toLowerCase();
              final exists = _roles.any((r) =>
                      '${r['roleName'] ?? ''}'.toLowerCase() == code) ||
                  _systemRoleCodes.any((r) => r.toLowerCase() == code);
              if (exists) {
                appNotification.showWarning(
                    title: 'Cảnh báo',
                    message: tr('Chức danh "${nameController.text}" đã tồn tại'));
                return;
              }

              Navigator.pop(context);

              final defaultModules = _getAllModules();
              final permRows = defaultModules
                  .map((m) => {
                        'permissionId': m['id'],
                        'module': m['module'],
                        'canView': false,
                        'canCreate': false,
                        'canEdit': false,
                        'canDelete': false,
                        'canExport': false,
                        'canApprove': false,
                      })
                  .toList();

              final permissions = permRows
                  .map((p) => {
                        'permissionId': p['permissionId'],
                        'canView': p['canView'],
                        'canCreate': p['canCreate'],
                        'canEdit': p['canEdit'],
                        'canDelete': p['canDelete'],
                        'canExport': p['canExport'],
                        'canApprove': p['canApprove'],
                      })
                  .toList();

              final result = await _apiService.saveRolePermissions({
                'roleName': nameController.text,
                // Lưu tên hiển thị lên máy chủ (trước đây chỉ giữ ở máy, tải lại là mất).
                'roleDisplayName': displayNameController.text,
                'permissions': permissions,
              });

              if (result['isSuccess'] == true ||
                  (result['statusCode'] != null &&
                      result['statusCode'] < 400)) {
                // Add new role to local list
                setState(() {
                  _roles.add({
                    'roleName': nameController.text,
                    'roleDisplayName': displayNameController.text,
                    'permissionCount': 0,
                  });
                });
                _selectRole(nameController.text);
                appNotification.showSuccess(
                    title: 'Thành công',
                    message: tr('Đã tạo chức danh "${displayNameController.text}"'));
              } else {
                appNotification.showError(
                    title: 'Lỗi',
                    message: result['message'] ?? 'Không thể tạo chức danh');
              }
            },
            style: FilledButton.styleFrom(
              backgroundColor: HrmPageChrome.primaryNavy,
            ),
            child: Text(tr('Thêm')),
          ),
        ],
      ),
      ),
    );
  }

  /// Chức danh hệ thống + vai trò nền tảng: không tạo trùng mã (kể cả khác hoa thường), không xóa.
  static const _systemRoleCodes = [
    'Admin',
    'Director',
    'Accountant',
    'DepartmentHead',
    'Manager',
    'Cashier',
    'Waiter',
    'Kitchen',
    'Employee',
    'User',
    'SuperAdmin',
    'Agent',
  ];

  Future<void> _deleteRole(String roleName) async {
    if (!_perm.canDelete('Role')) return;
    if (_systemRoleCodes
        .any((r) => r.toLowerCase() == roleName.toLowerCase())) {
      appNotification.showWarning(
        title: 'Không thể xóa',
        message: tr('Không thể xóa chức danh mặc định của hệ thống'),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Bạn có chắc muốn xóa chức danh "$roleName" và tất cả quyền liên quan?')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(
                backgroundColor: SboxColors.danger),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      final result = await _apiService.deleteRole(roleName);
      if (result['isSuccess'] == true) {
        appNotification.showSuccess(
          title: 'Thành công',
          message: tr('Đã xóa chức danh "$roleName"'),
        );
        setState(() {
          _roles.removeWhere((r) => r['roleName'] == roleName);
          if (_selectedRoleName == roleName) {
            _selectedRoleName = null;
            _selectedRolePermissions = null;
          }
        });
      } else {
        appNotification.showError(
          title: 'Lỗi',
          message: result['message'] ?? 'Không thể xóa chức danh',
        );
      }
    } catch (e) {
      appNotification.showError(
        title: 'Lỗi',
        message: tr('Không thể xóa chức danh: $e'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    context.watch<AuthProvider>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncModulesWithPackage();
    });

    final canEditRoles = _section == 0 && _perm.canEdit('Role');
    final saveAction = canEditRoles
        ? Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (SboxColors.isBoss && MediaQuery.sizeOf(context).width < SboxBreakpoints.mobile)
                IconButton(
                  tooltip: tr('Mẫu phân quyền'),
                  onPressed: _isSaving ? null : () => _openPresets(),
                  icon: const Icon(Icons.auto_awesome_outlined, size: 20),
                )
              else
              OutlinedButton.icon(
                onPressed: _isSaving ? null : () => _openPresets(),
                icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text(tr('Mẫu phân quyền')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: HrmPageChrome.primaryNavy,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                ),
              ),
              if (_selectedRolePermissions != null) ...[
                const SizedBox(width: 8),
                IconButton(
                  tooltip: tr('Nạp mẫu cho vai trò này'),
                  onPressed: _isSaving ? null : () => _openPresets(focusRole: _selectedRoleName),
                  icon: const Icon(Icons.playlist_add_check_rounded, color: HrmPageChrome.primaryNavy),
                ),
                const SizedBox(width: 4),
                FilledButton.icon(
              onPressed: _isSaving ? null : _savePermissions,
              icon: _isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.save, size: 18),
              label: Text(tr(_isSaving ? 'Đang lưu...' : 'Lưu thay đổi')),
              style: FilledButton.styleFrom(
                backgroundColor: HrmPageChrome.primaryNavy,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
            ),
              ],
            ]),
          )
        : null;

    final roleBody = Responsive.isMobile(context)
        ? _buildMobileBody()
        : Row(
            children: [
              // Left sidebar - Role list
              Container(
                width: 280,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(right: BorderSide(color: SboxColors.slate200)),
                ),
                child: Column(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: const BoxDecoration(
                        border:
                            Border(bottom: BorderSide(color: SboxColors.slate200)),
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: HrmPageChrome.primaryNavy
                                  .withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.badge,
                                color: HrmPageChrome.primaryNavy, size: 20),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(tr('Chức danh'),
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    color: SboxColors.slate900,
                                  ),
                                ),
                                Text(tr('Chọn để phân quyền'),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: SboxColors.slate500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_perm.canCreate('Role'))
                            IconButton(
                              onPressed: _showAddRoleDialog,
                              icon: const Icon(Icons.add_circle,
                                  color: HrmPageChrome.primaryNavy),
                              tooltip: tr('Thêm chức danh'),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: _roles.length,
                        itemBuilder: (context, index) {
                          final role = _roles[index];
                          final isSelected =
                              role['roleName'] == _selectedRoleName;
                          return _buildRoleItem(role, isSelected);
                        },
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _selectedRolePermissions == null
                    ? Center(
                        child: Text(tr('Chọn một chức danh để xem và chỉnh sửa quyền'),
                          style: TextStyle(color: SboxColors.slate500),
                        ),
                      )
                    : _isLoadingPermissions
                        ? const LoadingWidget()
                        : _buildPermissionsTable(),
              ),
            ],
          );

    final body = _isLoading
        ? const LoadingWidget()
        : Column(
            children: [
              if (HrmPageChrome.isEmbedded)
                HrmPageChrome.embeddedActionBar(
                  context: context,
                  actions: saveAction != null ? [saveAction] : [],
                ),
              _buildSectionSwitcher(),
              Expanded(
                child: _section == 1
                    ? const AccountDataScopePanel()
                    : roleBody,
              ),
            ],
          );

    if (HrmPageChrome.isEmbedded) {
      return ColoredBox(
          color: HrmPageChrome.scaffoldBackground(context), child: body);
    }
    return Scaffold(
      backgroundColor: HrmPageChrome.scaffoldBackground(context),
      appBar: HrmPageChrome.appBar(
        context: context,
        title: 'Phân quyền',
        actions: saveAction != null ? [saveAction] : null,
      ),
      body: body,
    );
  }

  Widget _buildSectionSwitcher() {
    Widget chip(int index, IconData icon, String label) {
      final selected = _section == index;
      return Expanded(
        child: Material(
          color: selected
              ? HrmPageChrome.primaryNavy.withValues(alpha: 0.1)
              : SboxColors.slate100,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _section = index),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon,
                      size: 16,
                      color: selected
                          ? HrmPageChrome.primaryNavy
                          : SboxColors.slate500),
                  const SizedBox(width: 6),
                  Text(
                    tr(label),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? HrmPageChrome.primaryNavy
                          : SboxColors.slate700,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Row(
        children: [
          chip(0, Icons.badge_outlined, 'Chức danh'),
          const SizedBox(width: 8),
          chip(1, Icons.account_tree_outlined, 'Phạm vi dữ liệu'),
        ],
      ),
    );
  }

  // ===== MOBILE BODY =====
  Widget _buildMobileBody() {
    if (_selectedRolePermissions == null) {
      // Step 1: Show role list
      if (HrmSettingsMobileKit.active(context) ||
          HrmSettingsMobileKit.preferCardList(context)) {
        return SingleChildScrollView(
          padding: HrmSettingsMobileKit.active(context)
              ? HrmSettingsMobileKit.pagePadding(context)
              : const EdgeInsets.all(12),
          child: HrmSettingsSection(
            title: 'Chức danh',
            trailing: _perm.canCreate('Role')
                ? HrmSettingsAddButton(
                    label: 'Thêm chức danh',
                    onPressed: _showAddRoleDialog,
                  )
                : null,
            child: HrmSettingsEntityGrid(
              itemCount: _roles.length,
              columns: 3,
              childAspectRatio: 0.88,
              itemBuilder: (ctx, index) =>
                  _buildMobileRoleTile(_roles[index]),
            ),
          ),
        );
      }
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(bottom: BorderSide(color: SboxColors.slate200)),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: SboxColors.isBoss ? SboxColors.iconBox : HrmPageChrome.primaryNavy.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.badge,
                      color: SboxColors.isBoss ? SboxColors.iconOnBox : HrmPageChrome.primaryNavy, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('Chức danh'),
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: SboxColors.slate900)),
                      Text(tr('Chọn để phân quyền'),
                          style: TextStyle(
                              fontSize: 12, color: SboxColors.slate500)),
                    ],
                  ),
                ),
                if (_perm.canCreate('Role'))
                  IconButton(
                    onPressed: _showAddRoleDialog,
                    icon: const Icon(Icons.add_circle,
                        color: HrmPageChrome.primaryNavy),
                    tooltip: tr('Thêm chức danh'),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: _roles.length,
              itemBuilder: (context, index) {
                final role = _roles[index];
                final isSelected = role['roleName'] == _selectedRoleName;
                return _buildRoleItem(role, isSelected);
              },
            ),
          ),
        ],
      );
    }

    // Step 2: Show permissions for selected role
    final visible = _visiblePermissions();
    return Column(
      children: [
        // Header with back and role info
        Container(
          padding: const EdgeInsets.all(12),
          color: Colors.white,
          child: Row(
            children: [
              if (!HrmPageChrome.isEmbedded)
                IconButton(
                  icon: const Icon(Icons.arrow_back, color: SboxColors.slate900),
                  onPressed: () {
                    setState(() {
                      _selectedRoleName = null;
                      _selectedRolePermissions = null;
                    });
                    _updateEmbeddedBack();
                  },
                ),
              if (!HrmPageChrome.isEmbedded) const SizedBox(width: 4),
              Expanded(
                child: Text(
                  tr(_selectedRolePermissions!['roleDisplayName'] ?? ''),
                  style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: SboxColors.slate900),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: _selectAllPermissions,
                icon: const Icon(Icons.check_box, size: 16),
                label: Text(tr('Tất cả'), style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  foregroundColor: HrmPageChrome.primaryNavy,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              TextButton.icon(
                onPressed: _deselectAllPermissions,
                icon: const Icon(Icons.check_box_outline_blank, size: 16),
                label: Text(tr('Bỏ'), style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  foregroundColor: SboxColors.danger,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              if (HrmSettingsMobileKit.active(context) && _perm.canEdit('Role'))
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: FilledButton(
                    onPressed: _isSaving ? null : _savePermissions,
                    style: FilledButton.styleFrom(
                      backgroundColor: HrmPageChrome.primaryNavy,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      minimumSize: const Size(0, 36),
                    ),
                    child: _isSaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.save, size: 18),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: _isLoadingPermissions
              ? const LoadingWidget()
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    if (StoreRoleHelper.isFullAccess(_selectedRoleName))
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: SboxColors.infoSoft,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(children: [
                          const Icon(Icons.verified_user_outlined, color: SboxColors.info, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              tr('Vai trò này luôn có toàn quyền mọi chức năng trong gói dịch vụ — bảng bên dưới chỉ để tham khảo, không cần lưu.'),
                              style: const TextStyle(fontSize: 13, color: SboxColors.infoText),
                            ),
                          ),
                        ]),
                      ),
                    _buildGroupFilterBar(),
                    for (final gid in [
                      ..._packageVisibleGroups.map((g) => g.id),
                      'other',
                    ]) ...[
                      if (visible.any((p) =>
                          (PermissionRoleCatalog.groupIdForModule(
                                  p['module'] as String?) ??
                              'other') ==
                          gid)) ...[
                        _buildGroupSectionHeader(
                          gid,
                          visible
                              .where((p) =>
                                  (PermissionRoleCatalog.groupIdForModule(
                                          p['module'] as String?) ??
                                      'other') ==
                                  gid)
                              .toList(),
                        ),
                        ...visible
                            .where((p) =>
                                (PermissionRoleCatalog.groupIdForModule(
                                        p['module'] as String?) ??
                                    'other') ==
                                gid)
                            .map((perm) {
                          final modKey = perm['module'] as String?;
                          final index = _permissionIndex(modKey ?? '');
                    // allChecked: chỉ tính các quyền module thực sự hỗ trợ
                    final supportedPerms = [
                      'canView',
                      'canCreate',
                      'canEdit',
                      'canDelete',
                      'canExport',
                      'canApprove'
                    ].where((p) => _moduleSupports(modKey, p));
                    final allChecked = supportedPerms.isNotEmpty &&
                        supportedPerms.every((p) => perm[p] == true);
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                    color: SboxColors.slate200),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: _getModuleColor(perm['module'])
                                              .withValues(alpha: 0.1),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Icon(
                                            _getModuleIcon(perm['module']),
                                            size: 16,
                                            color: _getModuleColor(
                                                perm['module'])),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          tr(perm['moduleDisplayName'] ??
                                              perm['module']),
                                          style: const TextStyle(
                                              fontWeight: FontWeight.w600,
                                              fontSize: 14),
                                        ),
                                      ),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(tr(allChecked ? 'Toàn quyền' : ''),
                                              style: const TextStyle(
                                                  fontSize: 11,
                                                  color: SboxColors.slate500)),
                                          Checkbox(
                                            value: allChecked,
                                            onChanged: _perm.canEdit('Role')
                                                ? (value) =>
                                                    _toggleAllForModule(
                                                        index, value ?? false)
                                                : null,
                                            activeColor:
                                                HrmPageChrome.primaryNavy,
                                            materialTapTargetSize:
                                                MaterialTapTargetSize
                                                    .shrinkWrap,
                                            visualDensity:
                                                VisualDensity.compact,
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      if (_moduleSupports(
                                          perm['module'], 'canView'))
                                        _mobilePermChip(
                                            _posActionLabel(
                                                perm['module'], 'canView'),
                                            index,
                                            'canView',
                                            perm['canView'] ?? false),
                                      if (_moduleSupports(
                                          perm['module'], 'canCreate'))
                                        _mobilePermChip(
                                            _posActionLabel(
                                                perm['module'], 'canCreate'),
                                            index,
                                            'canCreate',
                                            perm['canCreate'] ?? false),
                                      if (_moduleSupports(
                                          perm['module'], 'canEdit'))
                                        _mobilePermChip('Sửa', index, 'canEdit',
                                            perm['canEdit'] ?? false),
                                      if (_moduleSupports(
                                          perm['module'], 'canDelete'))
                                        _mobilePermChip(
                                            'Xóa',
                                            index,
                                            'canDelete',
                                            perm['canDelete'] ?? false),
                                      if (_moduleSupports(
                                          perm['module'], 'canExport'))
                                        _mobilePermChip(
                                            'Xuất',
                                            index,
                                            'canExport',
                                            perm['canExport'] ?? false),
                                      if (_moduleSupports(
                                          perm['module'], 'canApprove'))
                                        _mobilePermChip(
                                            _posActionLabel(
                                                perm['module'], 'canApprove'),
                                            index,
                                            'canApprove',
                                            perm['canApprove'] ?? false),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
                        const SizedBox(height: 8),
                      ],
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _mobilePermChip(String label, int index, String permType, bool value) {
    return GestureDetector(
      onTap: () => _togglePermission(index, permType),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: value
              ? _getPermissionColor(permType).withValues(alpha: 0.1)
              : SboxColors.slate100,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: value
                  ? _getPermissionColor(permType).withValues(alpha: 0.3)
                  : SboxColors.slate200),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              value ? Icons.check_circle : Icons.circle_outlined,
              size: 14,
              color: value
                  ? _getPermissionColor(permType)
                  : SboxColors.slate400,
            ),
            const SizedBox(width: 4),
            Text(tr(label),
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: value
                        ? _getPermissionColor(permType)
                        : SboxColors.slate500)),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileRoleTile(Map<String, dynamic> role) {
    final permissions = role['permissions'] as List?;
    final moduleCount = permissions != null
        ? permissions.where((p) => p['canView'] == true).length
        : (role['permissionCount'] ?? 0);
    final roleName = role['roleName'] as String? ?? '';
    final defaultRoles = [
      'Admin',
      'Director',
      'Accountant',
      'DepartmentHead',
      'Manager',
      'Cashier',
      'Waiter',
      'Kitchen',
      'Employee',
      'User'
    ];
    final canDelete =
        _perm.canDelete('Role') && !defaultRoles.contains(roleName);

    return HrmSettingsEntityTile(
      title: role['roleDisplayName'] ?? roleName,
      subtitle: defaultRoles.contains(roleName) ? 'Chức danh mặc định' : 'Chức danh tự tạo',
      meta: '$moduleCount chức năng được xem',
      icon: _getRoleIcon(roleName),
      iconColor: _getRoleColor(roleName),
      onTap: () => _selectRole(roleName),
      menuItems: canDelete
          ? [
              PopupMenuItem(value: 'delete', child: Text(tr('Xóa chức danh'))),
            ]
          : null,
      onMenuSelected: canDelete ? (_) => _deleteRole(roleName) : null,
    );
  }

  Widget _buildRoleItem(Map<String, dynamic> role, bool isSelected) {
    final permissions = role['permissions'] as List?;
    final permCount = permissions != null
        ? permissions.where((p) => p['canView'] == true).length
        : (role['permissionCount'] ?? 0);
    final defaultRoles = [
      'Admin',
      'Director',
      'Accountant',
      'DepartmentHead',
      'Manager',
      'Cashier',
      'Waiter',
      'Kitchen',
      'Employee',
      'User'
    ];
    final canDelete = _perm.canDelete('Role') &&
        !defaultRoles.contains(role['roleName']);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isSelected
            ? HrmPageChrome.primaryNavy.withValues(alpha: 0.1)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isSelected ? HrmPageChrome.primaryNavy : Colors.transparent,
        ),
      ),
      child: ListTile(
        onTap: () => _selectRole(role['roleName']),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: SboxColors.isBoss ? SboxColors.iconBox : _getRoleColor(role['roleName']).withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            _getRoleIcon(role['roleName']),
            color: SboxColors.isBoss ? SboxColors.iconOnBox : _getRoleColor(role['roleName']),
            size: 20,
          ),
        ),
        title: Text(
          tr(role['roleDisplayName'] ?? role['roleName']),
          style: TextStyle(
            fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
            color:
                isSelected ? HrmPageChrome.primaryNavy : SboxColors.slate900,
          ),
        ),
        subtitle: Text(tr('$permCount module được cấp quyền'),
          style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isSelected)
              const Icon(Icons.check_circle,
                  color: HrmPageChrome.primaryNavy, size: 20),
            if (canDelete)
              IconButton(
                onPressed: () => _deleteRole(role['roleName']),
                icon: const Icon(Icons.delete_outline, size: 18),
                color: SboxColors.danger,
                tooltip: tr('Xóa chức danh'),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionsTable() {
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(
          child: Container(
          padding: const EdgeInsets.all(20),
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(bottom: BorderSide(color: SboxColors.slate200)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      _getRoleColor(_selectedRoleName ?? ''),
                      _getRoleColor(_selectedRoleName ?? '')
                          .withValues(alpha: 0.7),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  _getRoleIcon(_selectedRoleName ?? ''),
                  color: Colors.white,
                  size: 24,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr('${tr('Phân quyền cho: ')}${_selectedRolePermissions!['roleDisplayName']}'),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: SboxColors.slate900,
                      ),
                    ),
                    Text(tr('Chọn từng chức năng theo nhóm — lưu khi bấm "Lưu thay đổi"'),
                      style: TextStyle(
                        fontSize: 13,
                        color: SboxColors.slate600,
                      ),
                    ),
                  ],
                ),
              ),
              // Quick select buttons
              Flexible(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _selectAllPermissions,
                      icon: const Icon(Icons.check_box, size: 18),
                      label: Text(tr('Chọn tất cả')),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: HrmPageChrome.primaryNavy,
                        side: const BorderSide(color: HrmPageChrome.primaryNavy),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _deselectAllPermissions,
                      icon: const Icon(Icons.check_box_outline_blank, size: 18),
                      label: Text(tr('Bỏ tất cả')),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: SboxColors.danger,
                        side: const BorderSide(color: SboxColors.danger),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
        SliverToBoxAdapter(child: _buildGroupFilterBar()),
        SliverPadding(
          padding: const EdgeInsets.all(20),
          sliver: SliverToBoxAdapter(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: SboxColors.slate200),
              ),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                    decoration: const BoxDecoration(
                      color: SboxColors.slate50,
                      borderRadius:
                          BorderRadius.vertical(top: Radius.circular(12)),
                      border:
                          Border(bottom: BorderSide(color: SboxColors.slate200)),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 200,
                          child: Text(tr('${_visiblePermissions().length} chức năng'),
                            style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                color: SboxColors.slate600),
                          ),
                        ),
                        _buildHeaderCheckbox('Xem danh sách', 'canView'),
                        _buildHeaderCheckbox('Thêm mới', 'canCreate'),
                        _buildHeaderCheckbox('Chỉnh sửa', 'canEdit'),
                        _buildHeaderCheckbox('Xóa', 'canDelete'),
                        _buildHeaderCheckbox('Xuất Excel', 'canExport'),
                        _buildHeaderCheckbox('Phê duyệt', 'canApprove'),
                        SizedBox(
                            width: 90,
                            child: Text(tr('Toàn quyền'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: SboxColors.slate600))),
                      ],
                    ),
                  ),
                  _buildGroupedPermissionSections(),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHeaderCheckbox(String label, String permissionType) {
    final canEdit = _perm.canEdit('Role');
    return SizedBox(
      width: 100,
      child: InkWell(
        onTap: canEdit
            ? () {
                final permissions = List<Map<String, dynamic>>.from(
                    _selectedRolePermissions!['permissions'] ?? []);
                final allSelected =
                    permissions.every((p) => p[permissionType] == true);
                _setAllPermissions(permissionType, !allSelected);
              }
            : null,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Text(
                tr(label),
                style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: SboxColors.slate600,
                    fontSize: 12),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.unfold_more, size: 14, color: SboxColors.slate400),
          ],
        ),
      ),
    );
  }

  Widget _buildPermissionCheckbox(int index, String permissionType, bool value,
      {bool supported = true}) {
    final canEdit = _perm.canEdit('Role');
    return SizedBox(
      width: 100,
      child: Center(
        child: supported
            ? Checkbox(
                value: value,
                onChanged: canEdit
                    ? (_) => _togglePermission(index, permissionType)
                    : null,
                activeColor: _getPermissionColor(permissionType),
              )
            : Text(tr('—'),
                style: TextStyle(fontSize: 18, color: SboxColors.slate300)),
      ),
    );
  }

  Color _getRoleColor(String roleName) {
    switch (roleName) {
      case 'Admin':
        return SboxColors.danger;
      case 'Director':
        return HrmPageChrome.chipDark;
      case 'Accountant':
        return HrmPageChrome.primaryNavy;
      case 'DepartmentHead':
        return HrmPageChrome.primaryNavy;
      case 'Manager':
        return HrmPageChrome.primaryNavy;
      case 'Cashier':
        return HrmPageChrome.chip;
      case 'Waiter':
      case 'Kitchen':
        return HrmPageChrome.chipMid;
      case 'Employee':
        return HrmPageChrome.primaryNavy;
      case 'User':
        return SboxColors.slate500;
      default:
        return SboxColors.slate500;
    }
  }

  IconData _getRoleIcon(String roleName) {
    switch (roleName) {
      case 'Admin':
        return Icons.admin_panel_settings;
      case 'Director':
        return Icons.business_center;
      case 'Accountant':
        return Icons.calculate;
      case 'DepartmentHead':
        return Icons.groups;
      case 'Manager':
        return Icons.supervisor_account;
      case 'Cashier':
        return Icons.point_of_sale;
      case 'Waiter':
        return Icons.room_service_outlined;
      case 'Kitchen':
        return Icons.soup_kitchen_outlined;
      case 'Employee':
        return Icons.person;
      case 'User':
        return Icons.person_outline;
      default:
        return Icons.badge;
    }
  }

  Color _getModuleColor(String? module) {
    switch (module) {
      case 'DashboardAttendanceOverview':
      case 'DashboardHrInsights':
      case 'DashboardTodaySchedule':
      case 'DashboardRealtimeAttendance':
      case 'DashboardAbsent':
      case 'DashboardLateEarly':
      case 'DashboardKpiPanel':
      case 'DashboardInternalNews':
        return HrmPageChrome.chip;
      case 'Dashboard':
        return HrmPageChrome.primaryNavy;
      case 'Employee':
        return HrmPageChrome.primaryNavy;
      case 'Attendance':
        return HrmPageChrome.chipLight;
      case 'Leave':
        return HrmPageChrome.primaryNavy;
      case 'Salary':
      case 'Payslip':
        return HrmPageChrome.primaryNavy;
      case 'Device':
        return HrmPageChrome.chipLight;
      case 'Report':
        return HrmPageChrome.chip;
      case 'Settings':
        return SboxColors.slate500;
      default:
        return SboxColors.slate500;
    }
  }

  IconData _getModuleIcon(String? module) {
    switch (module) {
      case 'DashboardAttendanceOverview':
        return Icons.pie_chart_outline;
      case 'DashboardHrInsights':
        return Icons.insights_outlined;
      case 'DashboardTodaySchedule':
        return Icons.calendar_today_outlined;
      case 'DashboardRealtimeAttendance':
        return Icons.sensors;
      case 'DashboardAbsent':
        return Icons.person_off_outlined;
      case 'DashboardLateEarly':
        return Icons.schedule_send_outlined;
      case 'DashboardKpiPanel':
        return Icons.track_changes;
      case 'DashboardInternalNews':
        return Icons.newspaper_outlined;
      case 'Dashboard':
        return Icons.dashboard;
      case 'Employee':
        return Icons.people;
      case 'Attendance':
        return Icons.fingerprint;
      case 'Leave':
        return Icons.event_busy;
      case 'Shift':
        return Icons.schedule;
      case 'Salary':
        return Icons.attach_money;
      case 'Payslip':
        return Icons.receipt_long;
      case 'Device':
        return Icons.devices;
      case 'Report':
        return Icons.assessment;
      case 'Settings':
        return Icons.settings;
      case 'Account':
        return Icons.manage_accounts;
      case 'Role':
        return Icons.security;
      case 'Store':
        return Icons.store;
      case 'Allowance':
        return Icons.card_giftcard;
      case 'Holiday':
        return Icons.celebration;
      case 'Insurance':
        return Icons.health_and_safety;
      case 'Tax':
        return Icons.receipt;
      case 'Advance':
        return Icons.money;
      case 'Notification':
        return Icons.notifications;
      default:
        return Icons.folder;
    }
  }

  Color _getPermissionColor(String permissionType) {
    switch (permissionType) {
      case 'canView':
        return HrmPageChrome.primaryNavy;
      case 'canCreate':
        return HrmPageChrome.primaryNavy;
      case 'canEdit':
        return HrmPageChrome.chipLight;
      case 'canDelete':
        return SboxColors.danger;
      case 'canExport':
        return HrmPageChrome.primaryNavy;
      case 'canApprove':
        return HrmPageChrome.chipLight;
      default:
        return SboxColors.slate500;
    }
  }

  /// Nhãn quyền POS: Order / Thanh toán / Trả hàng thay vì Thêm / Duyệt chung.
  static String _posActionLabel(Object? module, String action) {
    if (module == 'PosSellVoidSent' && action == 'canApprove') return 'Được hủy';
    if (module == 'PosSellPrintBill' && action == 'canApprove') return 'Được in';
    if (module == 'PosSell') {
      switch (action) {
        case 'canView':
          return 'Vào bán';
        case 'canCreate':
          return 'Order';
        case 'canEdit':
          return 'Sửa đơn';
        case 'canApprove':
          return 'Thanh toán';
      }
    }
    if (module == 'PosSaleReturns') {
      switch (action) {
        case 'canView':
          return 'Xem trả hàng';
        case 'canApprove':
          return 'Trả hàng';
      }
    }
    if (module == 'PosKds') {
      switch (action) {
        case 'canView':
          return 'Vào bếp';
        case 'canCreate':
          return 'Bump món';
      }
    }
    if (module == 'PosSaleOrders') {
      switch (action) {
        case 'canView':
          return 'Xem hóa đơn';
        case 'canEdit':
          return 'Sửa đơn';
        case 'canDelete':
          return 'Xóa đơn';
      }
    }
    if (module == 'PosQrOrder') {
      switch (action) {
        case 'canView':
          return 'Xem QR';
        case 'canEdit':
          return 'In / bật QR';
        case 'canApprove':
          return 'Duyệt đơn online';
      }
    }
    if (module == 'PosCustomers') {
      switch (action) {
        case 'canView':
          return 'Xem khách';
        case 'canCreate':
          return 'Thêm khách';
        case 'canEdit':
          return 'Sửa khách';
        case 'canDelete':
          return 'Xóa khách';
      }
    }
    if (module == 'PosCashierShift') {
      switch (action) {
        case 'canView':
          return 'Xem ca';
        case 'canCreate':
          return 'Mở / đóng ca';
      }
    }
    if (module == 'SettingsHub') {
      switch (action) {
        case 'canView':
          return 'Xem thiết lập';
        case 'canEdit':
          return 'Sửa thiết lập';
      }
    }
    if (module == 'PosPrinters') {
      switch (action) {
        case 'canView':
          return 'Xem máy in';
        case 'canEdit':
          return 'Gán máy in';
      }
    }
    if (module == 'PosStorePrinters') {
      switch (action) {
        case 'canView':
          return 'Xem máy in cloud';
        case 'canEdit':
          return 'Sửa máy in cloud';
      }
    }
    if (module == 'PosEInvoice') {
      switch (action) {
        case 'canView':
          return 'Xem HĐĐT';
        case 'canEdit':
          return 'Cấu hình';
        case 'canApprove':
          return 'Xuất HĐĐT';
      }
    }
    switch (action) {
      case 'canView':
        return 'Xem';
      case 'canCreate':
        return 'Thêm';
      case 'canApprove':
        return 'Duyệt';
      default:
        return action;
    }
  }
}
