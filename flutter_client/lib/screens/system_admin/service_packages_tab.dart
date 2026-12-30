import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import '../../services/api_service.dart';
import 'system_admin_helpers.dart';
import '../../widgets/hrm_page_chrome.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
class ServicePackagesTab extends StatefulWidget {
  const ServicePackagesTab({super.key});

  @override
  State<ServicePackagesTab> createState() => ServicePackagesTabState();
}

class ServicePackagesTabState extends State<ServicePackagesTab> {
  final ApiService _apiService = ApiService();
  final _searchCtrl = TextEditingController();
  List<Map<String, dynamic>> _packages = [];
  List<Map<String, dynamic>> _availableModules = [];
  bool _isLoading = false;
  /// null = mọi gói; true = công khai đăng ký; false = nội bộ.
  bool? _visibilityFilter;
  /// null = mọi trạng thái; true = hoạt động; false = tắt.
  bool? _activeFilter;

  @override
  void initState() {
    super.initState();
    loadData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get packages => _packages;

  Future<void> loadData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        _apiService.getServicePackages(),
        _apiService.getAvailableModules(),
        _apiService.saCatalog(),
      ]);
      if (!mounted) return;
      if (results[0]['isSuccess'] == true) {
        _packages =
            List<Map<String, dynamic>>.from(results[0]['data'] ?? []);
      }
      if (results[1]['isSuccess'] == true) {
        _availableModules =
            List<Map<String, dynamic>>.from(results[1]['data'] ?? []);
      }
      final cat = results[2]['data'];
      if (results[2]['isSuccess'] == true && cat is Map) {
        _requires = {
          for (final m in (cat['modules'] as List? ?? const []).whereType<Map>())
            '${m['code']}': [for (final r in (m['requires'] as List? ?? const [])) '$r'],
        };
        _presets = [
          for (final p in (cat['presets'] as List? ?? const []).whereType<Map>())
            (
              name: '${p['name']}',
              productLine: '${p['productLine']}',
              modules: [for (final m in (p['modules'] as List? ?? const [])) '$m'],
            ),
        ];
      }
    } catch (e) {
      debugPrint('ServicePackagesTab error: $e');
    }
    if (mounted) setState(() => _isLoading = false);
  }

  /// Group modules by category
  Map<String, List<Map<String, dynamic>>> get _groupedModules {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final m in _availableModules) {
      final cat = m['category']?.toString() ?? 'Khác';
      grouped.putIfAbsent(cat, () => []).add(m);
    }
    return grouped;
  }

  /// Mẫu gói + chức năng cần có lấy từ máy chủ (FeatureModuleCatalog) — không giữ danh sách riêng ở app.
  List<({String name, String productLine, List<String> modules})> _presets = [];
  Map<String, List<String>> _requires = {};

  /// Thêm đệ quy chức năng cần có (vd Hợp đồng → Báo giá → Hàng hóa).
  Set<String> _withDependencies(Set<String> selected) {
    final out = {...selected};
    final queue = [...selected];
    while (queue.isNotEmpty) {
      for (final r in _requires[queue.removeLast()] ?? const <String>[]) {
        if (out.add(r)) queue.add(r);
      }
    }
    return out;
  }

  /// Bỏ chức năng thì bỏ luôn chức năng phụ thuộc vào nó.
  Set<String> _dependentsOf(String code) {
    final out = <String>{};
    final queue = [code];
    while (queue.isNotEmpty) {
      final c = queue.removeLast();
      for (final e in _requires.entries) {
        if (e.value.contains(c) && out.add(e.key)) queue.add(e.key);
      }
    }
    return out;
  }

  static const List<(String, String)> _fcmCategories = [
    ('attendance', 'Chấm công'),
    ('travel_attendance', 'Chấm đi đường'),
    ('leave', 'Nghỉ phép'),
    ('overtime', 'Tăng ca'),
    ('payroll', 'Lương'),
    ('task', 'Công việc'),
    ('approval', 'Phê duyệt'),
    ('device', 'Thiết bị'),
    ('hr', 'Nhân sự'),
    ('system', 'Hệ thống'),
    ('kpi', 'KPI'),
    ('internal_comm', 'Truyền thông'),
    ('transaction', 'Thu chi'),
    ('penalty', 'Phiếu phạt'),
    ('meal', 'Suất ăn'),
    ('business_trip', 'Công tác'),
    ('pos', 'POS'),
    ('shift', 'Ca làm việc'),
  ];

  String _limitText(dynamic v) {
    final n = v is int ? v : int.tryParse(v?.toString() ?? '') ?? 0;
    return n <= 0 ? '∞' : n.toString();
  }

  bool _pkgBool(Map<String, dynamic> pkg, String key, {bool fallback = true}) {
    final v = pkg[key];
    if (v == null) return fallback;
    if (v is bool) return v;
    return v.toString().toLowerCase() != 'false';
  }

  bool _isPublic(Map<String, dynamic> pkg) =>
      _pkgBool(pkg, 'isPublic', fallback: true);

  /// Khớp API đăng ký: chỉ gói đang bật và bật hiện trên form đăng ký.
  bool _showsOnRegistration(Map<String, dynamic> pkg) =>
      _isPublic(pkg) && pkg['isActive'] == true;

  /// Gán tay: không xuất hiện trên form đăng ký.
  bool _isManualPackage(Map<String, dynamic> pkg) => !_isPublic(pkg);

  String _nextCopyName(String source) {
    final stem = source
        .trim()
        .replaceAll(RegExp(r'\s*\(bản sao(?: \d+)?\)$'), '');
    final taken = _packages
        .map((p) => (p['name'] ?? '').toString().trim().toLowerCase())
        .toSet();
    var candidate = '$stem (bản sao)';
    var n = 2;
    while (taken.contains(candidate.toLowerCase())) {
      candidate = '$stem (bản sao $n)';
      n++;
    }
    return candidate;
  }

  List<Map<String, dynamic>> get _filteredPackages {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _packages.where((p) {
      if (_visibilityFilter == true && !_showsOnRegistration(p)) {
        return false;
      }
      if (_visibilityFilter == false && !_isManualPackage(p)) {
        return false;
      }
      if (_activeFilter != null && (p['isActive'] == true) != _activeFilter) {
        return false;
      }
      if (q.isEmpty) return true;
      final name = (p['name'] ?? '').toString().toLowerCase();
      final desc = (p['description'] ?? '').toString().toLowerCase();
      return name.contains(q) || desc.contains(q);
    }).toList();
  }

  Map<String, dynamic> _packagePayload({
    required String name,
    required String description,
    required int days,
    required int maxUsers,
    required int maxDevices,
    required int maxAccessDevices,
    required int maxBranches,
    required bool allowWeb,
    required bool allowMobile,
    required bool allowFcm,
    required List<String> modules,
    required List<String> fcmCategories,
    required bool isActive,
    required bool isPublic,
    required int retentionRunHour,
    required int attendanceRetentionMonths,
    required int saleOrderRetentionMonths,
  }) {
    return {
      'name': name,
      'description': description,
      'defaultDurationDays': days,
      'maxUsers': maxUsers,
      'maxDevices': maxDevices,
      'maxAccessDevices': maxAccessDevices,
      'maxBranches': maxBranches,
      'allowWeb': allowWeb,
      'allowMobile': allowMobile,
      'allowFcm': allowFcm,
      'allowedFcmCategories': fcmCategories,
      'allowedModules': modules,
      'isActive': isActive,
      'isPublic': isPublic,
      'retentionRunHour': retentionRunHour.clamp(0, 23),
      'attendanceRetentionMonths': attendanceRetentionMonths.clamp(0, 120),
      'saleOrderRetentionMonths': saleOrderRetentionMonths.clamp(0, 120),
    };
  }

  int _pkgInt(Map<String, dynamic> pkg, String key, int fallback) {
    final v = pkg[key];
    if (v is int) return v;
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  Widget _posPresetChip(
    void Function(void Function()) setDialogState,
    Set<String> selectedModules, {
    required String label,
    required List<String> codes,
    bool replacePos = true,
  }) {
    final available = _availableModules
        .map((m) => m['code']?.toString() ?? '')
        .where((c) => c.isNotEmpty)
        .toSet();
    final apply = _withDependencies(codes.toSet()).where(available.contains).toList();
    final active = apply.isNotEmpty && apply.every(selectedModules.contains);
    return ActionChip(
      label: Text(tr(label), style: const TextStyle(fontSize: 12)),
      avatar: Icon(
        active ? Icons.check_circle : Icons.point_of_sale_outlined,
        size: 16,
        color: active ? AdminHelpers.primary : SboxColors.slate600,
      ),
      onPressed: apply.isEmpty
          ? null
          : () {
              setDialogState(() {
                // Mẫu gói: chỉ thay nhóm POS — giữ module HRM đã chọn. Chip lẻ (KDS, Báo giá) chỉ thêm.
                if (replacePos) selectedModules.removeWhere((c) => c.startsWith('Pos'));
                selectedModules.addAll(apply);
              });
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());

    return Column(
      children: [
        _buildToolbar(),
        Expanded(
          child: _filteredPackages.isEmpty
              ? AdminHelpers.emptyState(
                  Icons.inventory_2,
                  _packages.isEmpty
                      ? 'Chưa có gói dịch vụ nào'
                      : 'Không có gói khớp bộ lọc')
              : MediaQuery.of(context).size.width < 600
                ? ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    itemCount: _filteredPackages.length,
                    itemBuilder: (_, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Container(
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: SboxColors.slate200),
                          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 6, offset: const Offset(0, 2))],
                        ),
                        child: _buildPkgDeckItem(_filteredPackages[i]),
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    itemCount: _filteredPackages.length,
                    itemBuilder: (ctx, i) => _buildPackageCard(_filteredPackages[i]),
                  ),
        ),
      ],
    );
  }

  Widget _buildToolbar() {
    final publicCount = _packages.where(_showsOnRegistration).length;
    final internalCount = _packages.where(_isManualPackage).length;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              AdminHelpers.countBadge(
                  'Tổng gói', _packages.length, AdminHelpers.info),
              AdminHelpers.countBadge(
                  'Đăng ký', publicCount, AdminHelpers.success),
              AdminHelpers.countBadge(
                  'Gán tay', internalCount, AdminHelpers.warning),
              AdminHelpers.countBadge(
                  'Hoạt động',
                  _packages.where((p) => p['isActive'] == true).length,
                  AdminHelpers.primary),
              FilledButton.icon(
                onPressed: () => _showCreateEditDialog(null),
                icon: const Icon(Icons.add, size: 18),
                label: Text(tr('Tạo gói mới')),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AdminHelpers.primary,
                  foregroundColor: Colors.white,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: 320,
            child: TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: tr('Tìm tên / mô tả gói…'),
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _searchCtrl.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {});
                        },
                      ),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilterChip(
                label: Text(tr('Mọi hiển thị')),
                selected: _visibilityFilter == null,
                onSelected: (_) => setState(() => _visibilityFilter = null),
              ),
              FilterChip(
                label: Text(tr('Công khai đăng ký ($publicCount)')),
                selected: _visibilityFilter == true,
                onSelected: (_) => setState(() {
                  _visibilityFilter = true;
                  if (_activeFilter == false) _activeFilter = null;
                }),
              ),
              FilterChip(
                label: Text(tr('Gán tay ($internalCount)')),
                selected: _visibilityFilter == false,
                onSelected: (_) =>
                    setState(() => _visibilityFilter = false),
              ),
              FilterChip(
                label: Text(tr('Mọi trạng thái')),
                selected: _activeFilter == null,
                onSelected: (_) => setState(() => _activeFilter = null),
              ),
              FilterChip(
                label: Text(tr('Đang bật')),
                selected: _activeFilter == true,
                onSelected: (_) => setState(() => _activeFilter = true),
              ),
              FilterChip(
                label: Text(tr('Đã tắt')),
                selected: _activeFilter == false,
                onSelected: (_) => setState(() {
                  _activeFilter = false;
                  if (_visibilityFilter == true) _visibilityFilter = null;
                }),
              ),
            ],
          ),
          if (_visibilityFilter != null) ...[
            const SizedBox(height: 6),
            Text(
              tr(_visibilityFilter == true
                  ? 'Đúng danh sách khách thấy khi đăng ký: gói đang bật và bật «Hiện trên màn hình đăng ký».'
                  : 'Gói không hiện lúc đăng ký. Super Admin gán tay cho từng cửa hàng.'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate700),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPkgDeckItem(Map<String, dynamic> pkg) {
    final isActive = pkg['isActive'] == true;
    final isPublic = _isPublic(pkg);
    final name = pkg['name']?.toString() ?? '';
    final maxUsers = pkg['maxUsers'] ?? 0;
    final maxDevices = pkg['maxDevices'] ?? 0;
    final days = pkg['defaultDurationDays'] ?? 0;

    return InkWell(
      onTap: () => _showCreateEditDialog(pkg),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Container(
            width: 36, height: 36,
            decoration: BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : HrmPageChrome.primaryNavy.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
            child: const Icon(Icons.inventory_2, color: SboxColors.isBoss ? SboxColors.iconOnBox : HrmPageChrome.primaryNavy, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(trLabel(name), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(
                tr('${_limitText(maxUsers)} TK · ${_limitText(maxDevices)} MCC · ${_limitText(pkg['maxAccessDevices'])} TB · ${days}d'),
                style: const TextStyle(color: SboxColors.slate500, fontSize: 12),
              ),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: (isPublic ? SboxColors.brand500 : Colors.orange)
                  .withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              tr(isPublic ? 'Đăng ký' : 'Gán tay'),
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: isPublic ? SboxColors.brand500 : Colors.orange,
              ),
            ),
          ),
          if (context.systemAdminCanEdit) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: tr('Sao chép'),
              visualDensity: VisualDensity.compact,
              onPressed: () => _showCreateEditDialog(pkg, asCopy: true),
              icon: const Icon(Icons.copy_rounded, size: 18),
            ),
          ],
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: isActive ? SboxColors.okSwatch.withValues(alpha: 0.1) : SboxColors.slate500.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
            child: Text(tr(isActive ? 'H\u0110' : 'T\u1eaft'), style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: isActive ? SboxColors.okSwatch : SboxColors.slate500)),
          ),
        ]),
      ),
    );
  }

  Widget _buildPackageCard(Map<String, dynamic> pkg) {
    final isActive = pkg['isActive'] == true;
    final isPublic = _isPublic(pkg);
    final modules = List<String>.from(pkg['allowedModules'] ?? []);
    final storeCount = pkg['storeCount'] ?? 0;
    final totalModules = _availableModules.length;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: AdminHelpers.cardDecoration(
        borderColor: isActive ? AdminHelpers.primary : SboxColors.slate500,
      ),
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        leading: CircleAvatar(
          backgroundColor: (isActive ? AdminHelpers.primary : SboxColors.slate500)
              .withValues(alpha: 0.1),
          child: Icon(Icons.inventory_2,
              color: isActive ? AdminHelpers.primary : SboxColors.slate500, size: 22),
        ),
        title: Row(children: [
          Expanded(
            child: Text(trLabel(pkg['name'] ?? 'N/A'),
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 16)),
          ),
          if (context.systemAdminCanEdit)
            TextButton.icon(
              onPressed: () => _showCreateEditDialog(pkg, asCopy: true),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(tr('Sao chép'), style: const TextStyle(fontSize: 12)),
              style: TextButton.styleFrom(
                foregroundColor: AdminHelpers.primary,
                visualDensity: VisualDensity.compact,
              ),
            ),
          AdminHelpers.statusChip(
              isPublic ? 'Đăng ký' : 'Gán tay',
              isPublic ? AdminHelpers.info : AdminHelpers.warning),
          const SizedBox(width: 6),
          AdminHelpers.statusChip(
              isActive ? 'Hoạt động' : 'Tắt',
              isActive ? AdminHelpers.success : SboxColors.slate500),
        ]),
        subtitle: Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            _pkgLimitChip(Icons.people, '${_limitText(pkg['maxUsers'])} tài khoản'),
            _pkgLimitChip(Icons.fingerprint, '${_limitText(pkg['maxDevices'])} máy CC'),
            _pkgLimitChip(Icons.devices, '${_limitText(pkg['maxAccessDevices'])} TB truy cập'),
            _pkgLimitChip(Icons.account_tree, '${_limitText(pkg['maxBranches'])} chi nhánh'),
            _pkgLimitChip(Icons.calendar_today, '${pkg['defaultDurationDays']} ngày'),
            _pkgLimitChip(Icons.store, '$storeCount CH'),
          ],
        ),
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                AdminHelpers.statusChip(
                    isPublic ? 'Hiện lúc đăng ký' : 'Chỉ gán tay',
                    isPublic ? AdminHelpers.info : AdminHelpers.warning),
                AdminHelpers.statusChip(
                    _pkgBool(pkg, 'allowWeb') ? 'Web' : 'Không web',
                    _pkgBool(pkg, 'allowWeb')
                        ? AdminHelpers.success
                        : SboxColors.slate500),
                AdminHelpers.statusChip(
                    _pkgBool(pkg, 'allowMobile') ? 'Mobile/POS' : 'Không mobile',
                    _pkgBool(pkg, 'allowMobile')
                        ? AdminHelpers.success
                        : SboxColors.slate500),
                AdminHelpers.statusChip(
                    _pkgBool(pkg, 'allowFcm') ? 'FCM' : 'Không FCM',
                    _pkgBool(pkg, 'allowFcm')
                        ? AdminHelpers.info
                        : SboxColors.slate500),
              ],
            ),
          ),
          // Module list
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AdminHelpers.surfaceBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  const Icon(Icons.check_circle, size: 16, color: AdminHelpers.success),
                  const SizedBox(width: 6),
                  Text(tr('Chức năng: ${modules.length}/$totalModules'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 13)),
                ]),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: modules.map((code) {
                    final module = _availableModules.firstWhere(
                        (m) => m['code'] == code,
                        orElse: () => {'displayName': code});
                    return AdminHelpers.statusChip(
                        module['displayName'] ?? code,
                        AdminHelpers.primary);
                  }).toList(),
                ),
              ],
            ),
          ),
          if (pkg['description'] != null &&
              pkg['description'].toString().isNotEmpty) ...[
            const SizedBox(height: 8),
            AdminHelpers.infoRow(
                Icons.info_outline, pkg['description']),
          ],
          AdminHelpers.infoRow(Icons.calendar_today,
              'Tạo lúc: ${AdminHelpers.formatDateTime(pkg['createdAt'])}'),
          const Divider(height: 24),
          // Action buttons
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (context.systemAdminCanEdit) ...[
                OutlinedButton.icon(
                  onPressed: () => _showCreateEditDialog(pkg, asCopy: true),
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  label: Text(tr('Sao chép'), style: const TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AdminHelpers.primary,
                      side: BorderSide(
                          color: AdminHelpers.primary.withValues(alpha: 0.3))),
                ),
                OutlinedButton.icon(
                  onPressed: () => _showCreateEditDialog(pkg),
                  icon: const Icon(Icons.edit, size: 14),
                  label: Text(tr('Sửa'), style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AdminHelpers.info,
                      side: BorderSide(
                          color: AdminHelpers.info.withValues(alpha: 0.3))),
                ),
                OutlinedButton.icon(
                  onPressed: () => _togglePackagePublic(pkg),
                  icon: Icon(isPublic ? Icons.visibility_off : Icons.visibility,
                      size: 14),
                  label: Text(tr(isPublic ? 'Ẩn đăng ký' : 'Hiện đăng ký'),
                      style: const TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AdminHelpers.info,
                      side: BorderSide(
                          color: AdminHelpers.info.withValues(alpha: 0.3))),
                ),
                OutlinedButton.icon(
                  onPressed: () => _togglePackageStatus(pkg),
                icon: Icon(isActive ? Icons.pause : Icons.play_arrow,
                    size: 14),
                label: Text(tr(isActive ? 'Tắt' : 'Bật'),
                    style: const TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(
                    foregroundColor:
                        isActive ? AdminHelpers.warning : AdminHelpers.success,
                    side: BorderSide(
                        color: (isActive
                                ? AdminHelpers.warning
                                : AdminHelpers.success)
                            .withValues(alpha: 0.3))),
                ),
              ],
              if (storeCount == 0 && context.systemAdminCanDelete)
                OutlinedButton.icon(
                  onPressed: () => _deletePackage(pkg),
                  icon: const Icon(Icons.delete, size: 14),
                  label:
                      Text(tr('Xóa'), style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                      foregroundColor: AdminHelpers.danger,
                      side: BorderSide(
                          color:
                              AdminHelpers.danger.withValues(alpha: 0.3))),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _pkgLimitChip(IconData icon, String text) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: SboxColors.slate500),
        const SizedBox(width: 4),
        Text(tr(text), style: TextStyle(fontSize: 12, color: SboxColors.slate600)),
      ],
    );
  }

  // ═══════════════════════ CREATE / EDIT DIALOG ═══════════════════════
  Future<void> _showCreateEditDialog(Map<String, dynamic>? existing,
      {bool asCopy = false}) async {
    final isEdit = existing != null && !asCopy;
    final nameCtrl = TextEditingController(
        text: asCopy
            ? _nextCopyName(existing?['name']?.toString() ?? '')
            : existing?['name']?.toString() ?? '');
    final descCtrl = TextEditingController(
        text: existing?['description']?.toString() ?? '');
    final daysCtrl = TextEditingController(
        text: (existing?['defaultDurationDays'] ?? 30).toString());
    final usersCtrl = TextEditingController(
        text: (existing?['maxUsers'] ?? 10).toString());
    final devicesCtrl = TextEditingController(
        text: (existing?['maxDevices'] ?? 2).toString());
    final accessDevicesCtrl = TextEditingController(
        text: (existing?['maxAccessDevices'] ?? 0).toString());
    final branchesCtrl = TextEditingController(
        text: (existing?['maxBranches'] ?? 0).toString());
    final retentionHourCtrl = TextEditingController(
        text: (existing == null
                ? 3
                : _pkgInt(existing, 'retentionRunHour', 3))
            .toString());
    final attendanceKeepCtrl = TextEditingController(
        text: (existing == null
                ? 0
                : _pkgInt(existing, 'attendanceRetentionMonths', 0))
            .toString());
    final saleKeepCtrl = TextEditingController(
        text: (existing == null
                ? 0
                : _pkgInt(existing, 'saleOrderRetentionMonths', 0))
            .toString());

    final selectedModules = <String>{};
    final selectedFcm = <String>{};
    var allowWeb = existing == null || _pkgBool(existing, 'allowWeb');
    var allowMobile = existing == null || _pkgBool(existing, 'allowMobile');
    var allowFcm = existing == null || _pkgBool(existing, 'allowFcm');
    var isPublic = asCopy ? false : (existing == null || _isPublic(existing));
    if (existing != null) {
      selectedModules
          .addAll(List<String>.from(existing['allowedModules'] ?? []));
      selectedFcm.addAll(
          List<String>.from(existing['allowedFcmCategories'] ?? []));
    }

    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final grouped = _groupedModules;
          return ScrollableAlertDialog(
            title: Row(children: [
              Icon(
                  asCopy
                      ? Icons.copy_rounded
                      : (isEdit ? Icons.edit : Icons.add_circle),
                  color: AdminHelpers.primary,
                  size: 24),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tr(asCopy
                      ? 'Sao chép gói — đổi tên rồi lưu'
                      : (isEdit ? 'Sửa gói dịch vụ' : 'Tạo gói dịch vụ mới')),
                  style: const TextStyle(fontSize: 18),
                ),
              ),
            ]),
            content: SizedBox(
              width: MediaQuery.of(context).size.width < 600 ? MediaQuery.of(context).size.width - 32 : 600,
              height: 560,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (asCopy) ...[
                      Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: SboxColors.warningSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFFDBA74)),
                        ),
                        child: Text(
                          tr('Bản sao không gắn cửa hàng nào. Đổi số máy hoặc chức năng trước khi lưu. Mặc định ẩn khỏi đăng ký để gán tay.'),
                          style: TextStyle(
                              fontSize: 12, color: Colors.orange.shade900),
                        ),
                      ),
                    ],
                    AdminHelpers.dialogField(
                        nameCtrl, 'Tên gói dịch vụ', Icons.label),
                    const SizedBox(height: 12),
                    AdminHelpers.dialogField(
                        descCtrl, 'Mô tả', Icons.description),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Hiện trên màn hình đăng ký'),
                          style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                        tr(isPublic
                            ? 'Khách tự chọn gói này khi đăng ký cửa hàng'
                            : 'Gói nội bộ — Super Admin gán tay cho cửa hàng'),
                        style: TextStyle(
                            fontSize: 11, color: SboxColors.slate600),
                      ),
                      value: isPublic,
                      onChanged: (v) =>
                          setDialogState(() => isPublic = v),
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                          child: AdminHelpers.dialogField(
                              daysCtrl, 'Số ngày', Icons.calendar_today)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: AdminHelpers.dialogField(
                              usersCtrl, 'Tài khoản', Icons.people)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: AdminHelpers.dialogField(
                              devicesCtrl, 'Máy chấm công', Icons.fingerprint)),
                    ]),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                          child: AdminHelpers.dialogField(
                              accessDevicesCtrl, 'Thiết bị truy cập', Icons.devices)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: AdminHelpers.dialogField(
                              branchesCtrl, 'Chi nhánh', Icons.account_tree)),
                    ]),
                    Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 8),
                      child: Text(
                        tr('0 = không giới hạn (tài khoản, máy CC, thiết bị truy cập, chi nhánh)'),
                        style: TextStyle(fontSize: 11, color: SboxColors.slate600),
                      ),
                    ),
                    const Divider(),
                    Text(tr('Xóa dữ liệu định kỳ'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 16)),
                    const SizedBox(height: 4),
                    Text(
                      tr('Chỉ cửa hàng đang dùng gói này. 0 tháng = không xóa. Giờ theo Việt Nam, ví dụ 3 là 3 giờ sáng.'),
                      style: TextStyle(fontSize: 11, color: SboxColors.slate600),
                    ),
                    const SizedBox(height: 8),
                    Row(children: [
                      Expanded(
                          child: AdminHelpers.dialogField(retentionHourCtrl,
                              'Giờ chạy (0-23)', Icons.schedule)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: AdminHelpers.dialogField(attendanceKeepCtrl,
                              'Chấm công (tháng)', Icons.fingerprint)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: AdminHelpers.dialogField(saleKeepCtrl,
                              'Hóa đơn (tháng)', Icons.receipt_long)),
                    ]),
                    const SizedBox(height: 8),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Cho phép trình duyệt web'),
                          style: const TextStyle(fontSize: 13)),
                      value: allowWeb,
                      onChanged: (v) => setDialogState(() => allowWeb = v),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Cho phép mobile / POS'),
                          style: const TextStyle(fontSize: 13)),
                      value: allowMobile,
                      onChanged: (v) => setDialogState(() => allowMobile = v),
                    ),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(tr('Thông báo đẩy FCM'),
                          style: const TextStyle(fontSize: 13)),
                      subtitle: Text(
                        tr('Tắt = chỉ thông báo trong app (SignalR), không đẩy điện thoại'),
                        style: TextStyle(fontSize: 11, color: SboxColors.slate600),
                      ),
                      value: allowFcm,
                      onChanged: (v) => setDialogState(() => allowFcm = v),
                    ),
                    if (allowFcm) ...[
                      const SizedBox(height: 4),
                      Text(tr('Nhóm FCM được phép (không chọn = tất cả)'),
                          style: TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 13)),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final c in _fcmCategories)
                            FilterChip(
                              label: Text(tr(c.$2),
                                  style: const TextStyle(fontSize: 12)),
                              selected: selectedFcm.contains(c.$1),
                              onSelected: (v) {
                                setDialogState(() {
                                  if (v) {
                                    selectedFcm.add(c.$1);
                                  } else {
                                    selectedFcm.remove(c.$1);
                                  }
                                });
                              },
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                    const SizedBox(height: 8),
                    // Module selection
                    Row(children: [
                      Text(tr('Chọn chức năng'),
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 16)),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          setDialogState(() {
                            if (selectedModules.length ==
                                _availableModules.length) {
                              selectedModules.clear();
                            } else {
                              selectedModules.addAll(_availableModules.map(
                                  (m) => m['code']?.toString() ?? ''));
                            }
                          });
                        },
                        child: Text(
                            tr(selectedModules.length ==
                                    _availableModules.length
                                ? 'Bỏ chọn tất cả'
                                : 'Chọn tất cả'),
                            style: const TextStyle(fontSize: 12)),
                      ),
                      const SizedBox(width: 4),
                      AdminHelpers.statusChip(
                          '${selectedModules.length}/${_availableModules.length}',
                          AdminHelpers.primary),
                    ]),
                    const SizedBox(height: 8),
                    Text(tr('Preset POS'),
                        style: TextStyle(
                            fontSize: 12, color: SboxColors.slate600)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        // Mẫu gói POS lấy từ máy chủ — cùng nguồn với giao diện quản trị mới.
                        for (final p in _presets.where((p) => p.productLine == 'pos'))
                          _posPresetChip(
                            setDialogState,
                            selectedModules,
                            label: p.name,
                            codes: p.modules,
                          ),
                        _posPresetChip(
                          setDialogState,
                          selectedModules,
                          label: 'KDS (bếp)',
                          codes: const ['PosKds'],
                          replacePos: false,
                        ),
                        _posPresetChip(
                          setDialogState,
                          selectedModules,
                          label: 'Báo giá + hợp đồng',
                          codes: const ['PosQuotes', 'PosContracts'],
                          replacePos: false,
                        ),
                      ],
                    ),
                    const Divider(),
                    // Module categories
                    ...grouped.entries.map((entry) {
                      final catName = entry.key;
                      final catModules = entry.value;
                      final catCodes = catModules
                          .map((m) => m['code']?.toString() ?? '')
                          .toList();
                      final allSelected = catCodes
                          .every((c) => selectedModules.contains(c));

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                          color: AdminHelpers.surfaceBg,
                          borderRadius: BorderRadius.circular(10),
                          border:
                              Border.all(color: SboxColors.slate200),
                        ),
                        child: Column(
                          children: [
                            // Category header with select all
                            InkWell(
                              onTap: () {
                                setDialogState(() {
                                  if (allSelected) {
                                    selectedModules.removeAll(catCodes);
                                  } else {
                                    selectedModules.addAll(catCodes);
                                  }
                                });
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                child: Row(children: [
                                  Icon(
                                      allSelected
                                          ? Icons.check_box
                                          : Icons
                                              .check_box_outline_blank,
                                      size: 20,
                                      color: allSelected
                                          ? AdminHelpers.primary
                                          : SboxColors.slate500),
                                  const SizedBox(width: 8),
                                  Text(tr(catName),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13)),
                                  const Spacer(),
                                  Text(
                                      tr('${catCodes.where((c) => selectedModules.contains(c)).length}/${catCodes.length}'),
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: SboxColors.slate500)),
                                ]),
                              ),
                            ),
                            // Module checkboxes
                            Padding(
                              padding: const EdgeInsets.only(
                                  left: 16, right: 8, bottom: 8),
                              child: Wrap(
                                spacing: 0,
                                runSpacing: 0,
                                children:
                                    catModules.map((module) {
                                  final code =
                                      module['code']?.toString() ?? '';
                                  final isChecked =
                                      selectedModules.contains(code);
                                  return SizedBox(
                                    width: 180,
                                    child: CheckboxListTile(
                                      dense: true,
                                      contentPadding: EdgeInsets.zero,
                                      visualDensity:
                                          VisualDensity.compact,
                                      title: Text(
                                          trLabel(module['displayName'] ?? code),
                                          style: const TextStyle(
                                              fontSize: 12)),
                                      value: isChecked,
                                      activeColor: AdminHelpers.primary,
                                      onChanged: (v) {
                                        setDialogState(() {
                                          // Kéo theo chức năng cần có / bỏ chức năng phụ thuộc.
                                          if (v == true) {
                                            selectedModules.addAll(_withDependencies({code}));
                                          } else {
                                            selectedModules
                                              ..remove(code)
                                              ..removeAll(_dependentsOf(code));
                                          }
                                        });
                                      },
                                    ),
                                  );
                                }).toList(),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(tr('Hủy'))),
              FilledButton.icon(
                onPressed: () {
                  if (nameCtrl.text.trim().isEmpty) {
                    AdminHelpers.showWarning(ctx, 'Chưa nhập tên gói', 'Nhập tên gói dịch vụ.');
                    return;
                  }
                  if (selectedModules.isEmpty) {
                    AdminHelpers.showWarning(ctx, 'Chưa chọn chức năng', 'Chọn ít nhất 1 chức năng cho gói.');
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                icon: Icon(
                    asCopy ? Icons.copy_rounded : (isEdit ? Icons.save : Icons.add),
                    size: 16),
                label: Text(tr(asCopy ? 'Tạo bản sao' : (isEdit ? 'Lưu' : 'Tạo'))),
                style: ElevatedButton.styleFrom(
                    backgroundColor: AdminHelpers.primary),
              ),
            ],
          );
        },
      ),
    );

    if (result != true || !mounted) return;

    final data = _packagePayload(
      name: nameCtrl.text.trim(),
      description: descCtrl.text.trim(),
      days: int.tryParse(daysCtrl.text) ?? 30,
      maxUsers: int.tryParse(usersCtrl.text) ?? 10,
      maxDevices: int.tryParse(devicesCtrl.text) ?? 2,
      maxAccessDevices: int.tryParse(accessDevicesCtrl.text) ?? 0,
      maxBranches: int.tryParse(branchesCtrl.text) ?? 0,
      allowWeb: allowWeb,
      allowMobile: allowMobile,
      allowFcm: allowFcm,
      modules: selectedModules.toList(),
      fcmCategories: selectedFcm.toList(),
      isActive: isEdit ? (existing['isActive'] ?? true) == true : true,
      isPublic: isPublic,
      retentionRunHour: int.tryParse(retentionHourCtrl.text) ?? 3,
      attendanceRetentionMonths: int.tryParse(attendanceKeepCtrl.text) ?? 0,
      saleOrderRetentionMonths: int.tryParse(saleKeepCtrl.text) ?? 0,
    );
    if (!isEdit) data.remove('isActive');

    final res = isEdit
        ? await _apiService.updateServicePackage(
            existing['id']?.toString() ?? '', data)
        : await _apiService.createServicePackage(data);

    if (!mounted) return;
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(
          context,
          asCopy
              ? 'Đã tạo bản sao. Gói gốc và các cửa hàng đang dùng không đổi.'
              : (isEdit
                  ? 'Đã cập nhật gói dịch vụ'
                  : 'Đã tạo gói dịch vụ mới'));
      loadData();
    } else {
      AdminHelpers.showApiError(context, res, 'Không lưu được gói dịch vụ');
    }
  }

  // ═══════════════════════ TOGGLE STATUS ═══════════════════════
  Future<void> _togglePackageStatus(Map<String, dynamic> pkg) async {
    final isActive = pkg['isActive'] == true;
    final data = _packagePayload(
      name: pkg['name']?.toString() ?? '',
      description: pkg['description']?.toString() ?? '',
      days: pkg['defaultDurationDays'] is int
          ? pkg['defaultDurationDays'] as int
          : int.tryParse(pkg['defaultDurationDays']?.toString() ?? '') ?? 30,
      maxUsers: pkg['maxUsers'] is int
          ? pkg['maxUsers'] as int
          : int.tryParse(pkg['maxUsers']?.toString() ?? '') ?? 10,
      maxDevices: pkg['maxDevices'] is int
          ? pkg['maxDevices'] as int
          : int.tryParse(pkg['maxDevices']?.toString() ?? '') ?? 2,
      maxAccessDevices: pkg['maxAccessDevices'] is int
          ? pkg['maxAccessDevices'] as int
          : int.tryParse(pkg['maxAccessDevices']?.toString() ?? '') ?? 0,
      maxBranches: pkg['maxBranches'] is int
          ? pkg['maxBranches'] as int
          : int.tryParse(pkg['maxBranches']?.toString() ?? '') ?? 0,
      allowWeb: _pkgBool(pkg, 'allowWeb'),
      allowMobile: _pkgBool(pkg, 'allowMobile'),
      allowFcm: _pkgBool(pkg, 'allowFcm'),
      modules: List<String>.from(pkg['allowedModules'] ?? []),
      fcmCategories: List<String>.from(pkg['allowedFcmCategories'] ?? []),
      isActive: !isActive,
      isPublic: _isPublic(pkg),
      retentionRunHour: _pkgInt(pkg, 'retentionRunHour', 3),
      attendanceRetentionMonths: _pkgInt(pkg, 'attendanceRetentionMonths', 0),
      saleOrderRetentionMonths: _pkgInt(pkg, 'saleOrderRetentionMonths', 0),
    );

    final res = await _apiService.updateServicePackage(
        pkg['id']?.toString() ?? '', data);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(
          context, isActive ? 'Đã tắt gói dịch vụ' : 'Đã bật gói dịch vụ');
      loadData();
    } else {
      AdminHelpers.showApiError(context, res, isActive ? 'Không tắt được gói dịch vụ' : 'Không bật được gói dịch vụ');
    }
  }

  Future<void> _togglePackagePublic(Map<String, dynamic> pkg) async {
    final isPublic = _isPublic(pkg);
    final data = _packagePayload(
      name: pkg['name']?.toString() ?? '',
      description: pkg['description']?.toString() ?? '',
      days: pkg['defaultDurationDays'] is int
          ? pkg['defaultDurationDays'] as int
          : int.tryParse(pkg['defaultDurationDays']?.toString() ?? '') ?? 30,
      maxUsers: pkg['maxUsers'] is int
          ? pkg['maxUsers'] as int
          : int.tryParse(pkg['maxUsers']?.toString() ?? '') ?? 10,
      maxDevices: pkg['maxDevices'] is int
          ? pkg['maxDevices'] as int
          : int.tryParse(pkg['maxDevices']?.toString() ?? '') ?? 2,
      maxAccessDevices: pkg['maxAccessDevices'] is int
          ? pkg['maxAccessDevices'] as int
          : int.tryParse(pkg['maxAccessDevices']?.toString() ?? '') ?? 0,
      maxBranches: pkg['maxBranches'] is int
          ? pkg['maxBranches'] as int
          : int.tryParse(pkg['maxBranches']?.toString() ?? '') ?? 0,
      allowWeb: _pkgBool(pkg, 'allowWeb'),
      allowMobile: _pkgBool(pkg, 'allowMobile'),
      allowFcm: _pkgBool(pkg, 'allowFcm'),
      modules: List<String>.from(pkg['allowedModules'] ?? []),
      fcmCategories: List<String>.from(pkg['allowedFcmCategories'] ?? []),
      isActive: pkg['isActive'] == true,
      isPublic: !isPublic,
      retentionRunHour: _pkgInt(pkg, 'retentionRunHour', 3),
      attendanceRetentionMonths: _pkgInt(pkg, 'attendanceRetentionMonths', 0),
      saleOrderRetentionMonths: _pkgInt(pkg, 'saleOrderRetentionMonths', 0),
    );

    final res = await _apiService.updateServicePackage(
        pkg['id']?.toString() ?? '', data);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(
        context,
        isPublic
            ? 'Đã ẩn gói khỏi màn đăng ký (nội bộ)'
            : 'Đã hiện gói trên màn đăng ký',
      );
      loadData();
    } else {
      AdminHelpers.showApiError(context, res, isPublic ? 'Không ẩn được gói dịch vụ' : 'Không hiện được gói dịch vụ');
    }
  }

  // ═══════════════════════ DELETE PACKAGE ═══════════════════════
  Future<void> _deletePackage(Map<String, dynamic> pkg) async {
    final name = pkg['name'] ?? 'N/A';
    final confirmed = await AdminHelpers.showConfirmDialog(
        context, 'Xóa gói dịch vụ', 'Bạn chắc chắn muốn xóa gói "$name"?');

    if (confirmed != true || !mounted) return;

    final res = await _apiService
        .deleteServicePackage(pkg['id']?.toString() ?? '');
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      AdminHelpers.showSuccess(context, 'Đã xóa gói "$name"');
      loadData();
    } else {
      AdminHelpers.showApiError(context, res, 'Không xóa được gói dịch vụ');
    }
  }
}
