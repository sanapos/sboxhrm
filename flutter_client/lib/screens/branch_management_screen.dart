import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:provider/provider.dart';
import '../models/branch.dart';
import '../services/api_service.dart';
import '../services/branch_session.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../utils/responsive_helper.dart';
import '../widgets/hrm_collapsible_overview.dart';
import '../widgets/hrm/hrm_settings_mobile_kit.dart';
import '../widgets/hrm_mini_stat_chip.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
/// Màn hình Quản lý Chi nhánh
class BranchManagementScreen extends StatefulWidget {
  const BranchManagementScreen({super.key});

  @override
  State<BranchManagementScreen> createState() => _BranchManagementScreenState();
}

class _BranchManagementScreenState extends State<BranchManagementScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _api = ApiService();

  // Data
  List<Branch> _branches = [];
  List<BranchTreeNode> _branchTree = [];
  BranchStats? _stats;
  List<BranchSelect> _branchSelect = [];
  String? _selectedBranchIdForPerm;

  bool _loading = false;
  int _currentTab = 0;
  String _searchQuery = '';
  bool? _filterActive;
  bool _showOverviewPanel = true;
  bool _isManager = false;

  PermissionProvider get _perm =>
      Provider.of<PermissionProvider>(context, listen: false);

  /// Hạn mức chi nhánh theo gói / cấu hình riêng (max 0 = không giới hạn).
  Map<String, dynamic>? _limit;
  bool get _canAddBranch => _limit?['canAdd'] != false;

  Future<void> _loadLimit() async {
    try {
      final r = await _api.getBranchLimits();
      if (mounted && r['data'] is Map) {
        setState(() => _limit = Map<String, dynamic>.from(r['data'] as Map));
      }
    } catch (_) {}
  }

  Widget? _limitBanner() {
    final l = _limit;
    final max = (l?['max'] as num?)?.toInt() ?? 0;
    if (l == null || max <= 0) return null;
    final used = (l['used'] as num?)?.toInt() ?? 0;
    final full = !_canAddBranch;
    final own = l['overridden'] == true;
    final pack = l['packageName'] ?? tr('dịch vụ');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: full ? const Color(0xFFFFF7ED) : const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: full ? const Color(0xFFFDBA74) : const Color(0xFFBFDBFE)),
      ),
      child: Row(children: [
        Icon(full ? Icons.warning_amber_rounded : Icons.info_outline,
            size: 18, color: full ? const Color(0xFFC2410C) : (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1D4ED8))),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            tr(full
                ? 'Đã dùng hết $used/$max chi nhánh ${own ? 'theo thiết lập riêng của cửa hàng' : 'theo gói «$pack»'}. Liên hệ quản trị / nâng gói để thêm chi nhánh.'
                : 'Đang dùng $used/$max chi nhánh ${own ? 'theo thiết lập riêng của cửa hàng' : 'theo gói «$pack»'}.'),
            style: TextStyle(fontSize: 12.5, color: full ? const Color(0xFF9A3412) : (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1E40AF))),
          ),
        ),
      ]),
    );
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (_tabController.indexIsChanging) return;
      setState(() => _currentTab = _tabController.index);
      _loadTabData(_tabController.index);
    });
    _checkRole();
    _loadTabData(0);
  }

  void _checkRole() {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final role = auth.user?.role.toLowerCase() ?? '';
    _isManager = role == 'admin' || role == 'manager' || role == 'superadmin';
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadTabData(int tab) async {
    setState(() => _loading = true);
    try {
      switch (tab) {
        case 0:
          await Future.wait([_loadBranches(), _loadStats(), _loadLimit()]);
          break;
        case 1:
          await Future.wait([_loadBranchTree(), _loadStats()]);
          break;
        case 2:
          await _loadStats();
          break;
        case 3:
          if (_isManager) {
            await _loadBranchSelect();
            if (_selectedBranchIdForPerm == null && _branchSelect.isNotEmpty) {
              _selectedBranchIdForPerm = _branchSelect.first.id;
            }
            if (_selectedBranchIdForPerm != null) {
              await _loadPermissions(_selectedBranchIdForPerm!);
            }
          }
          break;
      }
    } catch (e) {
      debugPrint('Error loading tab $tab: $e');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadBranches() async {
    final resp = await _api.getBranches(
        search: _searchQuery.isNotEmpty ? _searchQuery : null,
        isActive: _filterActive);
    if (resp['isSuccess'] == true && resp['data'] != null) {
      _branches = (resp['data'] as List)
          .map((b) => Branch.fromJson(b as Map<String, dynamic>))
          .toList();
    }
  }

  Future<void> _loadBranchTree() async {
    final resp = await _api.getBranchTree();
    if (resp['isSuccess'] == true && resp['data'] != null) {
      _branchTree = (resp['data'] as List)
          .map((n) => BranchTreeNode.fromJson(n as Map<String, dynamic>))
          .toList();
    }
  }

  Future<void> _loadStats() async {
    final resp = await _api.getBranchStats();
    if (resp['isSuccess'] == true && resp['data'] != null) {
      _stats = BranchStats.fromJson(resp['data'] as Map<String, dynamic>);
    }
  }

  Future<void> _loadBranchSelect() async {
    final resp = await _api.getBranchesForSelect();
    if (resp['isSuccess'] == true && resp['data'] != null) {
      _branchSelect = (resp['data'] as List)
          .map((b) => BranchSelect.fromJson(b as Map<String, dynamic>))
          .toList();
    }
  }

  @override
  Widget build(BuildContext context) {
    final embedded = HrmPageChrome.isEmbedded;
    return Scaffold(
      backgroundColor: HrmPageChrome.scaffoldBackground(context),
      appBar: AppBar(
        backgroundColor: SboxColors.appBarBg(Colors.white),
        elevation: 0,
        automaticallyImplyLeading: false,
        toolbarHeight: embedded ? 0 : kToolbarHeight,
        title: embedded
            ? null
            : Text(tr('Quản lý Chi nhánh'),
                style: TextStyle(
                    color: SboxColors.appBarFg(SboxColors.slate900), fontWeight: FontWeight.bold),
                overflow: TextOverflow.ellipsis,
                maxLines: 1),
        // Sơ đồ / Thống kê chỉ có nghĩa khi ≥ 2 chi nhánh — 1 CN thì ẩn tab,
        // chỉ còn Danh sách (vẫn thêm được chi nhánh để lên nhiều CN).
        bottom: _isMultiBranch
            ? TabBar(
                controller: _tabController,
                labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                isScrollable: false,
                tabs: [
                  for (final t in [
                    (Icons.list_alt_rounded, tr('Danh sách')),
                    (Icons.account_tree_outlined, trAs('Sơ đồ', 'Sơ đồ tổ chức')),
                    (Icons.insights_rounded, tr('Thống kê')),
                  ])
                    Tab(
                      height: 44,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(t.$1, size: 18),
                          const SizedBox(width: 6),
                          Text(t.$2),
                        ]),
                      ),
                    ),
                ],
              )
            : null,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              if (_limitBanner() case final banner?) banner,
              if (!_isMultiBranch) _singleBranchHint(),
              Expanded(
                child: _isMultiBranch
                    ? TabBarView(
                        controller: _tabController,
                        children: [
                          _buildListTab(),
                          _buildTreeTab(),
                          _buildStatsTab(),
                        ],
                      )
                    : _buildListTab(),
              ),
            ]),
    );
  }

  /// ≥ 2 chi nhánh thì mới hiện Sơ đồ + Thống kê (và bộ chọn chi nhánh toàn app).
  bool get _isMultiBranch => _branches.length > 1;

  /// Gợi ý khi cửa hàng mới có 1 chi nhánh: thêm CN để mở khóa báo cáo / chuyển kho.
  Widget _singleBranchHint() {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(children: [
        const Icon(Icons.info_outline, size: 18, color: (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1E40AF))),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            tr('Cửa hàng đang có 1 chi nhánh. Thêm chi nhánh để dùng báo cáo chi nhánh, chuyển kho & tồn theo chi nhánh.'),
            style: const TextStyle(fontSize: 12.5, color: (SboxColors.isBoss ? SboxColors.brand500 : const Color(0xFF1E40AF))),
          ),
        ),
      ]),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // TAB 1: DANH SÁCH CHI NHÁNH
  // ═══════════════════════════════════════════════════════════════

  Widget _buildListTab() {
    final embeddedKit = HrmSettingsMobileKit.active(context);
    return RefreshIndicator(
      onRefresh: () => _loadTabData(0),
      child: Column(
        children: [
          _buildListHeader(),
          Expanded(
            child: _branches.isEmpty
                ? _buildEmptyState('Chưa có chi nhánh nào',
                    'Hãy tạo chi nhánh đầu tiên cho hệ thống.')
                : embeddedKit || HrmSettingsMobileKit.preferCardList(context)
                    ? ListView(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        children: [
                          HrmSettingsEntityGrid(
                            itemCount: _branches.length,
                            columns: 2,
                            childAspectRatio: 0.88,
                            itemBuilder: (ctx, index) =>
                                _buildBranchGridTile(_branches[index]),
                          ),
                        ],
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        itemCount: _branches.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border:
                                  Border.all(color: SboxColors.slate200),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.05),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            child: _buildBranchDeckItem(_branches[index]),
                          ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _buildListHeader() {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      color: theme.colorScheme.surface,
      child: Column(
        children: [
          Row(
            children: [
              if (!HrmPageChrome.isEmbedded) ...[
                Icon(Icons.business,
                    color: theme.colorScheme.primary, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('Quản lý Chi nhánh'),
                          style: theme.textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold)),
                      Text(tr('${_branches.length} chi nhánh'),
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: SboxColors.slate500)),
                    ],
                  ),
                ),
              ] else
                Text(tr('${_branches.length} chi nhánh'),
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: SboxColors.slate500)),
              const Spacer(),
              if (_perm.canCreate('Branch'))
                HrmSettingsMobileKit.active(context)
                    ? HrmSettingsAddButton(
                        label: 'Thêm mới',
                        compact: true,
                        onPressed: () => _showBranchDialog(),
                      )
                    : FilledButton.icon(
                        onPressed: () => _showBranchDialog(),
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(tr('Thêm mới')),
                      ),
            ],
          ),
          // Điện thoại: ô tìm + lọc hiện thẳng (không khung gập «Tổng quan & bộ lọc» tốn thêm 1 hàng).
          HrmCollapsibleOverview(
            expanded: _showOverviewPanel || Responsive.isMobile(context),
            showHeader: !Responsive.isMobile(context),
            onToggle: () =>
                setState(() => _showOverviewPanel = !_showOverviewPanel),
            child: Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 40,
                    // Xoay máy, khung này dựng lại: phải nhớ chữ đang tìm.
                    child: TextFormField(
                      initialValue: _searchQuery,
                      decoration: InputDecoration(
                        hintText: tr('Tìm'),
                        prefixIcon: const Icon(Icons.search, size: 20),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10)),
                        contentPadding:
                            const EdgeInsets.symmetric(horizontal: 12),
                        isDense: true,
                      ),
                      onChanged: (value) {
                        _searchQuery = value;
                        _loadTabData(0);
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilterChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(tr('Hoạt động')),
                  selected: _filterActive == true,
                  onSelected: (v) {
                    setState(() => _filterActive = v ? true : null);
                    _loadTabData(0);
                  },
                ),
                const SizedBox(width: 4),
                FilterChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(tr('Ngừng')),
                  selected: _filterActive == false,
                  onSelected: (v) {
                    setState(() => _filterActive = v ? false : null);
                    _loadTabData(0);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBranchDeckItem(Branch branch) {
    final isActive = branch.isActive;
    final color = branch.isHeadquarter
        ? Colors.amber.shade700
        : (isActive ? SboxColors.brand500 : SboxColors.slate500);

    return InkWell(
      onTap: () => _showBranchDetail(branch),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                  color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10)),
              child: Icon(branch.isHeadquarter ? Icons.domain : Icons.business,
                  color: SboxColors.isBoss ? SboxColors.iconOnBox : color, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(trLabel(branch.name),
                      style: const TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w600),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                    tr([
                      branch.code,
                      if (branch.managerName != null) branch.managerName!,
                      '${branch.employeeCount} NV',
                      if (branch.fullAddress.isNotEmpty) branch.fullAddress,
                    ].join(' · ')),
                    style: TextStyle(fontSize: 12, color: SboxColors.slate500),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _buildStatusBadge(isActive, branch.isHeadquarter),
            if (_perm.canEdit('Branch') || _perm.canDelete('Branch'))
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert, size: 18),
                itemBuilder: (context) => [
                  if (_perm.canEdit('Branch')) ...[
                    PopupMenuItem(
                        value: 'edit',
                        child: Row(children: [
                          Icon(Icons.edit, size: 16),
                          SizedBox(width: 8),
                          Text(tr('Sửa'))
                        ])),
                    PopupMenuItem(
                      value: 'toggle',
                      child: Row(children: [
                        Icon(isActive ? Icons.block : Icons.check_circle,
                            size: 16),
                        const SizedBox(width: 8),
                        Text(tr(isActive ? 'Ngừng hoạt động' : 'Kích hoạt')),
                      ]),
                    ),
                  ],
                  if (_perm.canDelete('Branch'))
                    PopupMenuItem(
                        value: 'delete',
                        child: Row(children: [
                          Icon(Icons.delete, size: 16, color: Colors.red),
                          SizedBox(width: 8),
                          Text(tr('Xóa'), style: TextStyle(color: Colors.red))
                        ])),
                ],
                onSelected: (action) {
                  switch (action) {
                    case 'edit':
                      _showBranchDialog(branch: branch);
                      break;
                    case 'toggle':
                      _toggleBranchActive(branch);
                      break;
                    case 'delete':
                      _confirmDeleteBranch(branch);
                      break;
                  }
                },
              )
            else
              const Icon(Icons.chevron_right,
                  size: 18, color: SboxColors.slate500),
          ],
        ),
      ),
    );
  }

  Widget _buildBranchGridTile(Branch branch) {
    final isActive = branch.isActive;
    final color = branch.isHeadquarter
        ? Colors.amber.shade700
        : (isActive ? SboxColors.brand500 : SboxColors.slate500);

    return HrmSettingsEntityTile(
      title: branch.name,
      // Dòng phụ: địa chỉ + quản lý; dòng nhỏ: mã · số NV · giờ mở cửa.
      subtitle: [
        if (branch.fullAddress.isNotEmpty) branch.fullAddress,
        if ((branch.managerName ?? '').isNotEmpty) 'QL: ${branch.managerName}',
      ].join(' · ').ifEmpty('Chưa có địa chỉ'),
      meta: [
        if (branch.code.isNotEmpty) branch.code,
        '${branch.employeeCount} nhân viên',
        if ((branch.openTime ?? '').isNotEmpty) '${branch.openTime}–${branch.closeTime ?? ''}',
        if (branch.weeklyHours.isNotEmpty) 'giờ riêng theo thứ',
      ].join(' · '),
      icon: branch.isHeadquarter ? Icons.domain : Icons.business,
      iconColor: color,
      // Hoạt động là mặc định — chỉ gắn nhãn Trụ sở / Ngừng.
      badge: branch.isHeadquarter ? 'Trụ sở' : (isActive ? null : 'Ngừng'),
      badgeColor: branch.isHeadquarter
          ? Colors.amber.shade700
          : (isActive ? SboxColors.okSwatch : Colors.red),
      onTap: () => _showBranchDetail(branch),
      onMenuSelected: (action) {
        switch (action) {
          case 'edit':
            _showBranchDialog(branch: branch);
            break;
          case 'toggle':
            _toggleBranchActive(branch);
            break;
          case 'delete':
            _confirmDeleteBranch(branch);
            break;
        }
      },
      menuItems: [
        if (_perm.canEdit('Branch')) ...[
          PopupMenuItem(value: 'edit', child: Text(tr('Sửa'))),
          PopupMenuItem(
            value: 'toggle',
            child: Text(tr(isActive ? 'Ngừng hoạt động' : 'Kích hoạt')),
          ),
        ],
        if (_perm.canDelete('Branch'))
          PopupMenuItem(value: 'delete', child: Text(tr('Xóa'))),
      ],
    );
  }

  // Keep old card for desktop

  Widget _buildStatusBadge(bool isActive, bool isHQ) {
    if (isHQ) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.amber.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.amber.shade300),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.star, size: 12, color: Colors.amber.shade700),
            const SizedBox(width: 4),
            Text(tr('Trụ sở chính'),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.amber.shade700)),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: isActive ? SboxColors.okSwatch.shade50 : Colors.red.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
            color: isActive ? SboxColors.okSwatch.shade300 : Colors.red.shade300),
      ),
      child: Text(
        tr(isActive ? 'Hoạt động' : 'Ngừng HĐ'),
        style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: isActive ? SboxColors.okSwatch.shade700 : Colors.red.shade700),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // TAB 2: CÂY CHI NHÁNH
  // ═══════════════════════════════════════════════════════════════

  Widget _buildTreeTab() {
    return RefreshIndicator(
      onRefresh: () => _loadTabData(1),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header
            Row(
              children: [
                Icon(Icons.account_tree,
                    color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                // Expanded thay Spacer: điện thoại 390px không đủ chỗ cho tiêu đề + 2 nút.
                Expanded(
                  child: Text(tr('Cây Chi nhánh'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold)),
                ),
                TextButton.icon(
                  onPressed: () {
                    for (var n in _branchTree) {
                      _toggleExpandAll(n, true);
                    }
                    setState(() {});
                  },
                  icon: const Icon(Icons.unfold_more, size: 18),
                  label: Text(tr('Mở tất cả')),
                ),
                TextButton.icon(
                  onPressed: () {
                    for (var n in _branchTree) {
                      _toggleExpandAll(n, false);
                    }
                    setState(() {});
                  },
                  icon: const Icon(Icons.unfold_less, size: 18),
                  label: Text(tr('Thu gọn')),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_branchTree.isEmpty)
              _buildEmptyState('Chưa có dữ liệu cây chi nhánh',
                  'Hãy thêm các chi nhánh để hiển thị cây.')
            else
              ..._branchTree.map((node) => _buildTreeNode(node, 0)),
          ],
        ),
      ),
    );
  }

  void _toggleExpandAll(BranchTreeNode node, bool expand) {
    node.isExpanded = expand;
    for (var child in node.children) {
      _toggleExpandAll(child, expand);
    }
  }

  Widget _buildTreeNode(BranchTreeNode node, int depth) {
    final hasChildren = node.children.isNotEmpty;
    final color = node.isHeadquarter
        ? Colors.amber.shade700
        : (node.isActive ? SboxColors.brand500 : SboxColors.slate500);

    return Padding(
      padding: EdgeInsets.only(left: depth * 24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            elevation: depth == 0 ? 3 : 1,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(
                  color: color.withValues(alpha: 0.4),
                  width: depth == 0 ? 2 : 1),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: hasChildren
                  ? () => setState(() => node.isExpanded = !node.isExpanded)
                  : null,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    // Expand icon
                    if (hasChildren)
                      Icon(
                        node.isExpanded
                            ? Icons.keyboard_arrow_down
                            : Icons.keyboard_arrow_right,
                        color: color,
                        size: 24,
                      )
                    else
                      const SizedBox(width: 24),
                    const SizedBox(width: 8),
                    // Branch icon
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        node.isHeadquarter ? Icons.domain : Icons.business,
                        color: SboxColors.isBoss ? SboxColors.iconOnBox : color,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Info
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(trLabel(node.name),
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 14)),
                              ),
                              Text(tr(node.code),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: SboxColors.slate600,
                                      fontWeight: FontWeight.w600)),
                            ],
                          ),
                          if (node.address != null || node.city != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              tr([node.address, node.city]
                                  .where((e) => e != null && e.isNotEmpty)
                                  .join(', ')),
                              style: TextStyle(
                                  fontSize: 12, color: SboxColors.slate600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // Manager avatar
                    if (node.managerName != null)
                      Tooltip(
                        message: node.managerName!,
                        child: CircleAvatar(
                          radius: 16,
                          backgroundImage: node.managerPhoto != null
                              ? _api.storeImageProvider(node.managerPhoto!)
                              : null,
                          onBackgroundImageError:
                              node.managerPhoto != null ? (_, __) {} : null,
                          child: node.managerPhoto == null
                              ? Text(tr(node.managerName![0].toUpperCase()),
                                  style: const TextStyle(fontSize: 12))
                              : null,
                        ),
                      ),
                    const SizedBox(width: 8),
                    // Employee count
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: SboxColors.brand50,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.people,
                              size: 14, color: SboxColors.brand700),
                          const SizedBox(width: 4),
                          Text(tr('${node.employeeCount}'),
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: SboxColors.brand700)),
                        ],
                      ),
                    ),
                    // Status
                    if (!node.isActive)
                      Padding(
                        padding: const EdgeInsets.only(left: 8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.red.shade50,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(tr('Ngừng'),
                              style: TextStyle(
                                  fontSize: 10, color: Colors.red.shade700)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          // Children
          if (hasChildren && node.isExpanded)
            ...node.children.map((child) => _buildTreeNode(child, depth + 1)),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // TAB 3: THỐNG KÊ
  // ═══════════════════════════════════════════════════════════════

  Widget _buildStatsTab() {
    if (_stats == null) {
      return _buildEmptyState(
          'Chưa có dữ liệu thống kê', 'Hãy thêm chi nhánh để xem thống kê.');
    }
    final s = _stats!;
    final theme = Theme.of(context);

    return RefreshIndicator(
      onRefresh: () => _loadTabData(2),
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!HrmPageChrome.isEmbedded)
              Text(tr('Tổng quan Chi nhánh'),
                  style: theme.textTheme.titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold)),
            if (!HrmPageChrome.isEmbedded) const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, constraints) {
                final cardWidth = constraints.maxWidth >= 720
                    ? 180.0
                    : (constraints.maxWidth - 12) / 2;
                final stats = [
                  ('Tổng chi nhánh', '${s.totalBranches}', Icons.business,
                      HrmPageChrome.primaryNavy),
                  ('Đang hoạt động', '${s.activeBranches}', Icons.check_circle,
                      HrmPageChrome.primaryNavy),
                  ('Ngừng hoạt động', '${s.inactiveBranches}', Icons.block,
                      SboxColors.danger),
                  ('Trụ sở chính', '${s.headquarterCount}', Icons.domain,
                      SboxColors.warning),
                  ('Tổng nhân viên', '${s.totalEmployees}', Icons.people,
                      HrmPageChrome.primaryNavy),
                ];
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: stats
                      .map(
                        (e) => SizedBox(
                          width: cardWidth,
                          child: HrmStatSummaryCard(
                            icon: e.$3,
                            value: e.$2,
                            label: e.$1,
                            color: e.$4,
                            valueFontSize: 20,
                          ),
                        ),
                      )
                      .toList(),
                );
              },
            ),
            const SizedBox(height: 24),
            // Ratio chart
            if (s.totalBranches > 0) ...[
              Text(tr('Tỷ lệ hoạt động'),
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              _buildRatioBar(s),
              const SizedBox(height: 24),
            ],
            // Average
            if (s.totalBranches > 0 && s.activeBranches > 0) ...[
              Text(tr('Thông tin thêm'),
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Card(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      _buildInfoRow(
                          'Trung bình NV/CN',
                          (s.totalEmployees / s.activeBranches)
                              .toStringAsFixed(1),
                          Icons.analytics),
                      const Divider(),
                      _buildInfoRow(
                          'Tỷ lệ hoạt động',
                          '${(s.activeBranches / s.totalBranches * 100).toStringAsFixed(1)}%',
                          Icons.pie_chart),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRatioBar(BranchStats s) {
    final activeRatio =
        s.totalBranches > 0 ? s.activeBranches / s.totalBranches : 0.0;
    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            height: 24,
            child: Row(
              children: [
                Expanded(
                  flex: s.activeBranches,
                  child: Container(
                    color: SboxColors.okSwatch,
                    alignment: Alignment.center,
                    child: s.activeBranches > 0
                        ? Text(tr('${s.activeBranches}'),
                            style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold))
                        : null,
                  ),
                ),
                if (s.inactiveBranches > 0)
                  Expanded(
                    flex: s.inactiveBranches,
                    child: Container(
                      color: Colors.red.shade400,
                      alignment: Alignment.center,
                      child: Text(tr('${s.inactiveBranches}'),
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold)),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            _legendDot(SboxColors.okSwatch,
                'Hoạt động (${(activeRatio * 100).toStringAsFixed(0)}%)'),
            const SizedBox(width: 16),
            _legendDot(Colors.red.shade400,
                'Ngừng HĐ (${((1 - activeRatio) * 100).toStringAsFixed(0)}%)'),
          ],
        ),
      ],
    );
  }

  Widget _legendDot(Color color, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Text(tr(label), style: const TextStyle(fontSize: 12)),
      ],
    );
  }

  Widget _buildInfoRow(String label, String value, IconData icon) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: SboxColors.slate600),
          const SizedBox(width: 12),
          Text(tr(label), style: const TextStyle(fontSize: 14)),
          const Spacer(),
          Text(tr(value),
              style:
                  const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // TAB 4: PHÂN QUYỀN CHI NHÁNH
  // ═══════════════════════════════════════════════════════════════

  Future<void> _loadPermissions(String branchId) async {
    await _api.getBranchPermissions(branchId);
  }

  // ═══════════════════════════════════════════════════════════════
  // DIALOGS
  // ═══════════════════════════════════════════════════════════════

  void _showBranchDetail(Branch branch) {
    final theme = Theme.of(context);
    final isMobile = Responsive.isMobile(context);
    showDialog(
      context: context,
      builder: (ctx) {
        final detailContent = SingleChildScrollView(
          padding: EdgeInsets.all(isMobile ? 16 : 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: (branch.isHeadquarter ? Colors.amber : SboxColors.brand500)
                          .withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      branch.isHeadquarter ? Icons.domain : Icons.business,
                      color: branch.isHeadquarter
                          ? Colors.amber.shade700
                          : SboxColors.brand500,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(trLabel(branch.name),
                            style: theme.textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.bold)),
                        Text(tr(branch.code),
                            style: TextStyle(color: SboxColors.slate600)),
                      ],
                    ),
                  ),
                  _buildStatusBadge(branch.isActive, branch.isHeadquarter),
                ],
              ),
              const Divider(height: 32),
              // Details
              if (branch.description != null &&
                  branch.description!.isNotEmpty) ...[
                Text(trLabel(branch.description!), style: const TextStyle(fontSize: 14)),
                const SizedBox(height: 12),
              ],
              _detailRow(
                  Icons.location_on,
                  'Địa chỉ',
                  branch.fullAddress.isNotEmpty
                      ? branch.fullAddress
                      : '(Chưa cập nhật)'),
              if (branch.phone != null)
                _detailRow(Icons.phone, 'Điện thoại', branch.phone!),
              if (branch.email != null)
                _detailRow(Icons.email, 'Email', branch.email!),
              if (branch.taxCode != null)
                _detailRow(Icons.receipt, 'MST', branch.taxCode!),
              if (branch.managerName != null)
                _detailRow(Icons.person, trRole('Quản lý'), branch.managerName!),
              if (branch.parentBranchName != null)
                _detailRow(Icons.account_tree, 'Chi nhánh cha',
                    branch.parentBranchName!),
              _detailRow(Icons.people, 'Nhân viên', '${branch.employeeCount}'),
              if (branch.openTime != null || branch.closeTime != null)
                _detailRow(Icons.access_time, 'Giờ làm việc',
                    '${branch.openTime ?? '--'} - ${branch.closeTime ?? '--'}'),
              if (branch.weeklyHours.isNotEmpty)
                _detailRow(Icons.event_note, 'Theo thứ',
                    BranchDayHours.summary(branch.weeklyHours)),
              if (branch.maxEmployees != null)
                _detailRow(
                    Icons.group_add, 'Sức chứa', '${branch.maxEmployees}'),
            ],
          ),
        );
        final actionButtons = (_perm.canEdit('Branch') ||
                _perm.canDelete('Branch'))
            ? Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_perm.canEdit('Branch')) ...[
                    OutlinedButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _showBranchDialog(branch: branch);
                      },
                      icon: const Icon(Icons.edit, size: 16),
                      label: Text(tr('Sửa')),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _toggleBranchActive(branch);
                      },
                      icon: Icon(
                          branch.isActive ? Icons.block : Icons.check_circle,
                          size: 16),
                      label:
                          Text(tr(branch.isActive ? 'Ngừng HĐ' : 'Kích hoạt')),
                    ),
                  ],
                ],
              )
            : null;
        if (isMobile) {
          return Dialog(
            insetPadding: EdgeInsets.zero,
            child: SizedBox(
              width: double.infinity,
              height: double.infinity,
              child: Scaffold(
                appBar: AppBar(
                  title: Text(trLabel(branch.name)),
                  leading: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.pop(ctx)),
                ),
                body: detailContent,
                bottomNavigationBar: actionButtons != null
                    ? Padding(
                        padding: const EdgeInsets.all(16), child: actionButtons)
                    : null,
              ),
            ),
          );
        }
        return Dialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Header with close button
                    Row(
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: (branch.isHeadquarter
                                    ? Colors.amber
                                    : SboxColors.brand500)
                                .withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            branch.isHeadquarter
                                ? Icons.domain
                                : Icons.business,
                            color: branch.isHeadquarter
                                ? Colors.amber.shade700
                                : SboxColors.brand500,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(trLabel(branch.name),
                                  style: theme.textTheme.titleLarge
                                      ?.copyWith(fontWeight: FontWeight.bold)),
                              Text(tr(branch.code),
                                  style:
                                      TextStyle(color: SboxColors.slate600)),
                            ],
                          ),
                        ),
                        _buildStatusBadge(
                            branch.isActive, branch.isHeadquarter),
                        const SizedBox(width: 8),
                        IconButton(
                            onPressed: () => Navigator.pop(ctx),
                            icon: const Icon(Icons.close)),
                      ],
                    ),
                    const Divider(height: 32),
                    if (branch.description != null &&
                        branch.description!.isNotEmpty) ...[
                      Text(trLabel(branch.description!),
                          style: const TextStyle(fontSize: 14)),
                      const SizedBox(height: 12),
                    ],
                    _detailRow(
                        Icons.location_on,
                        'Địa chỉ',
                        branch.fullAddress.isNotEmpty
                            ? branch.fullAddress
                            : '(Chưa cập nhật)'),
                    if (branch.phone != null)
                      _detailRow(Icons.phone, 'Điện thoại', branch.phone!),
                    if (branch.email != null)
                      _detailRow(Icons.email, 'Email', branch.email!),
                    if (branch.taxCode != null)
                      _detailRow(Icons.receipt, 'MST', branch.taxCode!),
                    if (branch.managerName != null)
                      _detailRow(Icons.person, trRole('Quản lý'), branch.managerName!),
                    if (branch.parentBranchName != null)
                      _detailRow(Icons.account_tree, 'Chi nhánh cha',
                          branch.parentBranchName!),
                    _detailRow(
                        Icons.people, 'Nhân viên', '${branch.employeeCount}'),
                    if (branch.openTime != null || branch.closeTime != null)
                      _detailRow(Icons.access_time, 'Giờ làm việc',
                          '${branch.openTime ?? '--'} - ${branch.closeTime ?? '--'}'),
                    if (branch.weeklyHours.isNotEmpty)
                      _detailRow(Icons.event_note, 'Theo thứ',
                          BranchDayHours.summary(branch.weeklyHours)),
                    if (branch.maxEmployees != null)
                      _detailRow(Icons.group_add, 'Sức chứa',
                          '${branch.maxEmployees}'),
                    const SizedBox(height: 16),
                    if (_perm.canEdit('Branch'))
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _showBranchDialog(branch: branch);
                            },
                            icon: const Icon(Icons.edit, size: 16),
                            label: Text(tr('Sửa')),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx);
                              _toggleBranchActive(branch);
                            },
                            icon: Icon(
                                branch.isActive
                                    ? Icons.block
                                    : Icons.check_circle,
                                size: 16),
                            label: Text(
                                tr(branch.isActive ? 'Ngừng HĐ' : 'Kích hoạt')),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: SboxColors.slate600),
          const SizedBox(width: 8),
          SizedBox(
              width: 100,
              child: Text(tr(label),
                  style: TextStyle(fontSize: 13, color: SboxColors.slate600))),
          Expanded(
              child: Text(tr(value),
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w500))),
        ],
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // CREATE / EDIT DIALOG
  // ═══════════════════════════════════════════════════════════════

  void _showBranchDialog({Branch? branch}) async {
    if (branch == null) {
      // Báo trước khi mở form: hết hạn mức thì giải thích rõ, không để người dùng điền xong mới bị từ chối.
      await _loadLimit();
      if (!mounted) return;
      if (!_canAddBranch) {
        final l = _limit!;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Đã hết hạn mức chi nhánh')),
            content: Text(tr(
                'Cửa hàng đã dùng ${l['used']}/${l['max']} chi nhánh ${l['overridden'] == true ? 'theo thiết lập riêng của cửa hàng' : 'theo gói «${l['packageName'] ?? 'dịch vụ'}»'}.\n'
                'Vui lòng nâng cấp gói hoặc liên hệ quản trị SBOX để tăng số chi nhánh.')),
            actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đã hiểu')))],
          ),
        );
        return;
      }
    }
    await _loadBranchSelect();
    if (!mounted) return;

    List<Map<String, dynamic>> managerCandidates = [];
    try {
      final emps = await _api.getEmployeesForSelect(pageSize: 500);
      managerCandidates =
          emps.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {}
    if (!mounted) return;

    final isEdit = branch != null;
    // Dữ liệu chi nhánh KHÔNG qua tr(): app đang ở ngôn ngữ khác thì tr() dịch tên / địa chỉ, bấm Lưu là ghi đè bản dịch.
    final codeCtrl = TextEditingController(text: branch?.code ?? '');
    final nameCtrl = TextEditingController(text: branch?.name ?? '');
    final descCtrl = TextEditingController(text: branch?.description ?? '');
    final phoneCtrl = TextEditingController(text: branch?.phone ?? '');
    final emailCtrl = TextEditingController(text: branch?.email ?? '');
    final addressCtrl = TextEditingController(text: branch?.address ?? '');
    final cityCtrl = TextEditingController(text: branch?.city ?? '');
    final districtCtrl = TextEditingController(text: branch?.district ?? '');
    final wardCtrl = TextEditingController(text: branch?.ward ?? '');
    final taxCodeCtrl = TextEditingController(text: branch?.taxCode ?? '');
    final openTimeCtrl = TextEditingController(text: branch?.openTime ?? '');
    final closeTimeCtrl = TextEditingController(text: branch?.closeTime ?? '');
    final maxEmpCtrl =
        TextEditingController(text: branch?.maxEmployees?.toString() ?? '');
    final sortOrderCtrl =
        TextEditingController(text: branch?.sortOrder.toString() ?? '0');
    bool isHeadquarter = branch?.isHeadquarter ?? false;
    // Giờ khác theo thứ: ô để trống = dùng giờ chung; «Nghỉ» = đóng cửa ngày đó.
    final initialWeekly = branch?.weeklyHours ?? const <BranchDayHours>[];
    BranchDayHours? weeklyOf(int day) {
      for (final d in initialWeekly) {
        if (d.day == day) return d;
      }
      return null;
    }

    bool perDay = initialWeekly.isNotEmpty;
    final dayOpenCtrls = List.generate(
        7, (i) => TextEditingController(text: weeklyOf(i + 1)?.open ?? ''));
    final dayCloseCtrls = List.generate(
        7, (i) => TextEditingController(text: weeklyOf(i + 1)?.close ?? ''));
    final dayClosed =
        List.generate(7, (i) => weeklyOf(i + 1)?.closed ?? false);
    String? parentBranchId = branch?.parentBranchId;
    String? managerId = branch?.managerId;
    // Keep current manager in list even if not in select page.
    if (managerId != null &&
        managerId.isNotEmpty &&
        !managerCandidates.any((e) => e['id']?.toString() == managerId)) {
      managerCandidates.insert(0, {
        'id': managerId,
        'fullName': branch?.managerName ?? 'Quản lý hiện tại',
        'employeeCode': '',
      });
    }
    bool saving = false;

    final formKey = GlobalKey<FormState>();

    final isMobileBranch = Responsive.isMobile(context);

    await showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final formContent = SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Form(
              key: formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Mã & tên
                  Row(
                    children: [
                      Expanded(
                        flex: 1,
                        child: TextFormField(
                          controller: codeCtrl,
                          decoration:
                              _inputDecoration('Mã chi nhánh *', Icons.tag),
                          validator: (v) =>
                              v == null || v.isEmpty ? 'Bắt buộc' : null,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: TextFormField(
                          controller: nameCtrl,
                          decoration: _inputDecoration(
                              'Tên chi nhánh *', Icons.business),
                          validator: (v) =>
                              v == null || v.isEmpty ? 'Bắt buộc' : null,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: descCtrl,
                    decoration: _inputDecoration('Mô tả', Icons.description),
                    maxLines: 2,
                  ),
                  const SizedBox(height: 12),
                  // phone & email
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: phoneCtrl,
                          decoration:
                              _inputDecoration('Số điện thoại', Icons.phone),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextFormField(
                          controller: emailCtrl,
                          decoration: _inputDecoration('Email', Icons.email),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(tr('Địa chỉ'),
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: SboxColors.slate700)),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: addressCtrl,
                    decoration: _inputDecoration('Địa chỉ', Icons.location_on),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                          child: TextFormField(
                              controller: cityCtrl,
                              decoration: _inputDecoration(
                                  'Tỉnh/Thành phố', Icons.location_city))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TextFormField(
                              controller: districtCtrl,
                              decoration:
                                  _inputDecoration('Quận/Huyện', Icons.map))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TextFormField(
                              controller: wardCtrl,
                              decoration:
                                  _inputDecoration('Phường/Xã', Icons.place))),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(tr('Cấu hình'),
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: SboxColors.slate700)),
                  const SizedBox(height: 8),
                  // Parent branch
                  DropdownButtonFormField<String>(
                    initialValue: parentBranchId,
                    // Tên chi nhánh dài tràn trên điện thoại.
                    isExpanded: true,
                    decoration:
                        _inputDecoration('Chi nhánh cha', Icons.account_tree),
                    items: [
                      DropdownMenuItem(
                          value: null, child: Text(tr('-- Không có --'))),
                      ..._branchSelect.where((b) => b.id != branch?.id).map(
                          (b) => DropdownMenuItem(
                              value: b.id,
                              child: Text('${b.code} - ${b.name}', overflow: TextOverflow.ellipsis))),
                    ],
                    onChanged: (v) => setDialogState(() => parentBranchId = v),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: managerId,
                    isExpanded: true,
                    decoration: _inputDecoration(
                        'Quản lý chi nhánh', Icons.person_outline),
                    items: [
                      DropdownMenuItem(
                          value: null, child: Text(tr('-- Chưa gán --'))),
                      ...managerCandidates
                          .where((e) =>
                              (e['id']?.toString() ?? '').isNotEmpty)
                          .map((e) {
                        final id = e['id']!.toString();
                        final name = e['fullName']?.toString() ??
                            e['name']?.toString() ??
                            '';
                        final code = e['employeeCode']?.toString() ?? '';
                        final label = code.isEmpty ? name : '$code - $name';
                        return DropdownMenuItem(
                          value: id,
                          child: Text(label, overflow: TextOverflow.ellipsis),
                        );
                      }),
                    ],
                    onChanged: (v) => setDialogState(() => managerId = v),
                  ),
                  const SizedBox(height: 12),
                  // Headquarters toggle
                  SwitchListTile(
                    title: Text(tr('Trụ sở chính')),
                    subtitle:
                        Text(tr('Đánh dấu đây là trụ sở chính của công ty')),
                    value: isHeadquarter,
                    onChanged: (v) => setDialogState(() => isHeadquarter = v),
                    contentPadding: EdgeInsets.zero,
                  ),
                  const SizedBox(height: 12),
                  // Tax code & sort order
                  Row(
                    children: [
                      Expanded(
                          child: TextFormField(
                              controller: taxCodeCtrl,
                              decoration: _inputDecoration(
                                  'Mã số thuế', Icons.receipt))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TextFormField(
                              controller: sortOrderCtrl,
                              decoration:
                                  _inputDecoration('Thứ tự', Icons.sort),
                              keyboardType: TextInputType.number)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  // Working hours & capacity
                  Row(
                    children: [
                      Expanded(
                          child: TextFormField(
                              controller: openTimeCtrl,
                              decoration: _inputDecoration(
                                  'Giờ mở cửa', Icons.access_time))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TextFormField(
                              controller: closeTimeCtrl,
                              decoration: _inputDecoration(
                                  'Giờ đóng cửa', Icons.access_time_filled))),
                      const SizedBox(width: 12),
                      Expanded(
                          child: TextFormField(
                              controller: maxEmpCtrl,
                              decoration: _inputDecoration(
                                  'Sức chứa NV', Icons.group_add),
                              keyboardType: TextInputType.number)),
                    ],
                  ),
                  SwitchListTile(
                    title: Text(tr('Giờ khác nhau theo thứ')),
                    subtitle: Text(tr('Ngày để trống dùng giờ chung ở trên')),
                    value: perDay,
                    onChanged: (v) => setDialogState(() => perDay = v),
                    contentPadding: EdgeInsets.zero,
                  ),
                  if (perDay)
                    for (var i = 0; i < 7; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 34,
                              child: Text(trWeekday(i + 1),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                            ),
                            Expanded(
                              child: TextFormField(
                                controller: dayOpenCtrls[i],
                                enabled: !dayClosed[i],
                                decoration: _dayTimeDecoration('Mở', '07:00'),
                                validator: (v) => !dayClosed[i] &&
                                        (v ?? '').trim().isEmpty !=
                                            dayCloseCtrls[i].text.trim().isEmpty
                                    ? tr('Nhập đủ giờ mở và đóng')
                                    : null,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextFormField(
                                controller: dayCloseCtrls[i],
                                enabled: !dayClosed[i],
                                decoration:
                                    _dayTimeDecoration('Đóng', '22:00'),
                              ),
                            ),
                            const SizedBox(width: 6),
                            FilterChip(
                              label: Text(tr('Nghỉ')),
                              selected: dayClosed[i],
                              onSelected: (v) =>
                                  setDialogState(() => dayClosed[i] = v),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          );
          final onSave = saving
              ? null
              : () async {
                  if (!formKey.currentState!.validate()) return;
                  setDialogState(() => saving = true);

                  final weekly = <BranchDayHours>[
                    for (var i = 0; i < 7; i++)
                      if (dayClosed[i])
                        BranchDayHours(i + 1, closed: true)
                      else if (dayOpenCtrls[i].text.trim().isNotEmpty &&
                          dayCloseCtrls[i].text.trim().isNotEmpty)
                        BranchDayHours(i + 1,
                            open: dayOpenCtrls[i].text.trim(),
                            close: dayCloseCtrls[i].text.trim()),
                  ];
                  final data = {
                    'code': codeCtrl.text.trim(),
                    'name': nameCtrl.text.trim(),
                    'description': descCtrl.text.trim().isEmpty
                        ? null
                        : descCtrl.text.trim(),
                    'phone': phoneCtrl.text.trim().isEmpty
                        ? null
                        : phoneCtrl.text.trim(),
                    'email': emailCtrl.text.trim().isEmpty
                        ? null
                        : emailCtrl.text.trim(),
                    'address': addressCtrl.text.trim().isEmpty
                        ? null
                        : addressCtrl.text.trim(),
                    'city': cityCtrl.text.trim().isEmpty
                        ? null
                        : cityCtrl.text.trim(),
                    'district': districtCtrl.text.trim().isEmpty
                        ? null
                        : districtCtrl.text.trim(),
                    'ward': wardCtrl.text.trim().isEmpty
                        ? null
                        : wardCtrl.text.trim(),
                    'taxCode': taxCodeCtrl.text.trim().isEmpty
                        ? null
                        : taxCodeCtrl.text.trim(),
                    'openTime': openTimeCtrl.text.trim().isEmpty
                        ? null
                        : openTimeCtrl.text.trim(),
                    'closeTime': closeTimeCtrl.text.trim().isEmpty
                        ? null
                        : closeTimeCtrl.text.trim(),
                    // "" = xóa giờ theo thứ khi sửa; null khi tạo mới = không có.
                    'weeklyHoursJson': perDay && weekly.isNotEmpty
                        ? BranchDayHours.serialize(weekly)
                        : (isEdit ? '' : null),
                    'maxEmployees': maxEmpCtrl.text.trim().isEmpty
                        ? null
                        : int.tryParse(maxEmpCtrl.text.trim()),
                    'sortOrder': int.tryParse(sortOrderCtrl.text.trim()) ?? 0,
                    'parentBranchId': parentBranchId,
                    'managerId': managerId,
                    'isHeadquarter': isHeadquarter,
                    // Giữ trạng thái hoạt động hiện tại (máy chủ cũ mặc định true → sửa chi nhánh đã ngừng làm nó hoạt động lại).
                    if (branch != null) 'isActive': branch.isActive,
                  };

                  final resp = isEdit
                      ? await _api.updateBranch(branch.id, data)
                      : await _api.createBranch(data);

                  // Hộp thoại có thể đã đóng trong lúc chờ — setDialogState trên hộp đã đóng ném lỗi, danh sách không tải lại.
                  if (ctx.mounted) setDialogState(() => saving = false);

                  if (resp['isSuccess'] == true) {
                    if (ctx.mounted) Navigator.pop(ctx);
                    appNotification.showSuccess(
                      title: isEdit ? 'Cập nhật thành công' : 'Tạo thành công',
                      message: isEdit
                          ? 'Chi nhánh đã được cập nhật.'
                          : 'Chi nhánh mới đã được tạo.',
                    );
                    _afterBranchesChanged();
                  } else {
                    appNotification.showError(
                      title: isEdit ? 'Không lưu được chi nhánh' : 'Không tạo được chi nhánh',
                      message: resp['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
                    );
                  }
                };
          final saveIcon = saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(isEdit ? Icons.save : Icons.add, size: 18);
          final saveLabel =
              Text(tr(saving ? 'Đang lưu...' : (isEdit ? 'Lưu' : 'Tạo mới')));
          if (isMobileBranch) {
            return Dialog(
              insetPadding: EdgeInsets.zero,
              child: SizedBox(
                width: double.infinity,
                height: double.infinity,
                child: Scaffold(
                  appBar: AppBar(
                    title:
                        Text(tr(isEdit ? 'Sửa chi nhánh' : 'Thêm chi nhánh mới')),
                    leading: IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: saving ? null : () => Navigator.pop(ctx)),
                  ),
                  body: formContent,
                  bottomNavigationBar: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton(
                          onPressed: saving ? null : () => Navigator.pop(ctx),
                          child: Text(tr('Hủy')),
                        ),
                        const SizedBox(width: 12),
                        FilledButton.icon(
                          onPressed: onSave,
                          icon: saveIcon,
                          label: saveLabel,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }
          return Dialog(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600, maxHeight: 700),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Header
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: SboxColors.brand50,
                      borderRadius:
                          const BorderRadius.vertical(top: Radius.circular(16)),
                    ),
                    child: Row(
                      children: [
                        Icon(isEdit ? Icons.edit : Icons.add_business,
                            color: SboxColors.brand500),
                        const SizedBox(width: 12),
                        Text(
                          tr(isEdit ? 'Sửa chi nhánh' : 'Thêm chi nhánh mới'),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                        const Spacer(),
                        IconButton(
                            onPressed: saving ? null : () => Navigator.pop(ctx),
                            icon: const Icon(Icons.close)),
                      ],
                    ),
                  ),
                  // Form
                  Flexible(child: formContent),
                  // Actions
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      border:
                          Border(top: BorderSide(color: SboxColors.slate200)),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        OutlinedButton(
                          onPressed: saving ? null : () => Navigator.pop(ctx),
                          child: Text(tr('Hủy')),
                        ),
                        const SizedBox(width: 12),
                        FilledButton.icon(
                          onPressed: onSave,
                          icon: saveIcon,
                          label: saveLabel,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  InputDecoration _dayTimeDecoration(String label, String hint) {
    return InputDecoration(
      labelText: tr(label),
      hintText: hint,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      isDense: true,
    );
  }

  InputDecoration _inputDecoration(String label, IconData icon) {
    return InputDecoration(
      labelText: tr(label),
      prefixIcon: Icon(icon, size: 20),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      isDense: true,
    );
  }

  // ═══════════════════════════════════════════════════════════════
  // ACTIONS
  // ═══════════════════════════════════════════════════════════════

  /// Sau khi thêm / sửa / xóa / bật-tắt chi nhánh: tải lại danh sách và bộ chọn chi nhánh của phiên
  /// (chi nhánh đang chọn bị xóa thì [BranchSession.load] tự chọn lại chi nhánh còn hợp lệ).
  void _afterBranchesChanged() {
    if (mounted) _loadTabData(_currentTab);
    BranchSession.instance.load();
  }

  Future<void> _toggleBranchActive(Branch branch) async {
    final resp = await _api.toggleBranchActive(branch.id);
    if (resp['isSuccess'] == true) {
      appNotification.showSuccess(
        title: 'Thành công',
        message: branch.isActive
            ? 'Đã ngừng hoạt động chi nhánh.'
            : 'Đã kích hoạt chi nhánh.',
      );
      _afterBranchesChanged();
    } else {
      appNotification.showError(
          title: branch.isActive ? 'Không ngừng được chi nhánh' : 'Không bật lại được chi nhánh',
          message: resp['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  /// Xem trước dữ liệu gắn với chi nhánh rồi mới cho xóa.
  Future<void> _confirmDeleteBranch(Branch branch) async {
    final usage = await _api.getBranchUsage(branch.id);
    if (!mounted) return;
    final u = usage['isSuccess'] == true && usage['data'] is Map
        ? Map<String, dynamic>.from(usage['data'] as Map)
        : <String, dynamic>{};
    int n(String k) => (u[k] as num?)?.toInt() ?? 0;
    final blocker = u['blocker']?.toString();
    final lines = <String>[
      if (n('employees') > 0) '${n('employees')} nhân viên sẽ không còn thuộc chi nhánh nào',
      if (n('accounts') > 0) '${n('accounts')} quyền xem chi nhánh của tài khoản sẽ bị gỡ',
      if (n('stockItems') > 0) 'Tồn kho của ${n('stockItems')} mặt hàng chuyển về trụ sở',
      if (n('saleOrders') > 0) '${n('saleOrders')} hóa đơn bán hàng vẫn giữ trong báo cáo',
    ];
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        title: Row(children: [
          Icon(blocker != null ? Icons.block : Icons.warning_amber, color: Colors.red.shade400),
          const SizedBox(width: 8),
          Expanded(child: Text(tr(blocker != null ? 'Chưa xóa được' : 'Xóa chi nhánh "${branch.name}"?'))),
        ]),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (blocker != null)
            Text(tr(blocker))
          else ...[
            if (lines.isEmpty) Text(tr('Chi nhánh chưa có dữ liệu nào.')),
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Padding(padding: EdgeInsets.only(top: 6), child: Icon(Icons.circle, size: 6)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(tr(l))),
                ]),
              ),
            const SizedBox(height: 8),
            Text(tr('Không hoàn tác được. Nếu chi nhánh chỉ tạm đóng cửa, nên dùng «Ngừng hoạt động».'),
                style: TextStyle(color: SboxColors.slate500, fontSize: 13)),
          ],
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(blocker != null ? 'Đóng' : 'Hủy'))),
          if (blocker == null)
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Xóa')),
            ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final resp = await _api.deleteBranch(branch.id);
    if (resp['isSuccess'] == true) {
      appNotification.showSuccess(title: 'Đã xóa', message: tr('Chi nhánh "${branch.name}" đã được xóa.'));
      _afterBranchesChanged();
    } else {
      appNotification.showError(title: 'Không xóa được chi nhánh', message: resp['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  // ═══════════════════════════════════════════════════════════════
  // COMMON
  // ═══════════════════════════════════════════════════════════════

  Widget _buildEmptyState(String title, String subtitle) {
    return Center(
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.business_outlined, size: 64, color: SboxColors.slate400),
            const SizedBox(height: 16),
            Text(tr(title),
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: SboxColors.slate600)),
            const SizedBox(height: 8),
            Text(tr(subtitle),
                style: TextStyle(fontSize: 13, color: SboxColors.slate500),
                textAlign: TextAlign.center),
            if (_perm.canCreate('Branch')) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => _showBranchDialog(),
                icon: const Icon(Icons.add, size: 18),
                label: Text(tr('Thêm chi nhánh')),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String fallback) => isEmpty ? fallback : this;
}
