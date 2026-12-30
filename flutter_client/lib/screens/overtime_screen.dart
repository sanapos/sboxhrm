import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../services/record_news.dart';
import '../utils/api_datetime.dart';
import '../utils/branch_filter_helper.dart';
import '../utils/navigation_notifier.dart';
import '../utils/paged_load_utils.dart';
import '../utils/responsive_helper.dart';
import '../widgets/app_button.dart';
import '../widgets/app_responsive_dialog.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/hrm_collapsible_overview.dart';
import '../widgets/hrm_responsive_list_layout.dart';
import '../widgets/hrm_mini_stat_chip.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/overtime_time.dart';
import '../widgets/sbox/scroll_aware_fab.dart';
class OvertimeScreen extends StatefulWidget {
  const OvertimeScreen({super.key});

  @override
  State<OvertimeScreen> createState() => _OvertimeScreenState();
}

class _OvertimeScreenState extends State<OvertimeScreen>
    with SingleTickerProviderStateMixin {
  final ApiService _apiService = ApiService();
  late TabController _tabController;
  late final RecordNews _news;
  bool _isLoading = false;
  bool _showOverviewPanel = hrmOverviewDefaultOpen;
  int _currentPage = 1;
  final int _pageSize = 20;

  List<Map<String, dynamic>> _allOvertimes = [];
  List<Map<String, dynamic>> _myOvertimes = [];
  List<Map<String, dynamic>> _pendingOvertimes = [];
  Map<String, dynamic>? _statistics;
  List<Map<String, dynamic>> _employees = [];
  String? _selectedBranchId = BranchFilterHelper.viewBranchId;
  List<Map<String, dynamic>> _branches = [];

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) setState(() => _currentPage = 1);
    });
    _news = RecordNews({'Overtime'}, () => _loadData(showLoading: false));
    _loadData();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (NavigationNotifier.takePendingAiOpenCreate('overtime')) {
        _showCreateDialog();
      }
    });
  }

  @override
  void dispose() {
    _news.cancel();
    _tabController.dispose();
    super.dispose();
  }

  /// `/pending` là hàng chờ của người duyệt. Nhân viên không duyệt được thì «Chờ duyệt» là đơn của chính họ
  /// (trước đây luôn 0 dù đơn đang chờ).
  List<Map<String, dynamic>> get _pendingView {
    final canApprove = Provider.of<PermissionProvider>(context, listen: false).canApprove('Overtime');
    if (canApprove) return _pendingOvertimes;
    return _allOvertimes.where((o) {
      final s = o['status']?.toString().toLowerCase();
      return s == 'pending' || s == '0';
    }).toList();
  }

  Future<void> _loadData({bool showLoading = true}) async {
    if (showLoading) setState(() => _isLoading = true);
    try {
      final allFuture = fetchAllPagedMaps(
        (p, s) => _apiService.getOvertimes(page: p, pageSize: s),
        pageSize: 500,
      );
      final myRes = await _apiService.getMyOvertimes();
      final pendingRes = await _apiService.getPendingOvertimes();
      final statsRes = await _apiService.getOvertimeStatistics();
      final allList = await allFuture;
      if (!mounted) return;
      setState(() {
        _allOvertimes = allList;
        if (myRes['isSuccess'] == true) {
          _myOvertimes = mapsFromPagedApiData(myRes['data']);
          if (_myOvertimes.isEmpty && myRes['data'] is List) {
            _myOvertimes = List<Map<String, dynamic>>.from(myRes['data']);
          }
        }
        if (pendingRes['isSuccess'] == true) {
          _pendingOvertimes = mapsFromPagedApiData(pendingRes['data']);
          if (_pendingOvertimes.isEmpty && pendingRes['data'] is List) {
            _pendingOvertimes =
                List<Map<String, dynamic>>.from(pendingRes['data']);
          }
        }
        if (statsRes['isSuccess'] == true) _statistics = statsRes['data'];
      });
      if (_branches.isEmpty) {
        try {
          final emps = await _apiService.getEmployeesForSelect(pageSize: 500);
          if (mounted) {
            setState(() => _employees =
                emps.map((e) => Map<String, dynamic>.from(e as Map)).toList());
          }
        } catch (_) {}
        try {
          final br = await _apiService.getBranchesForSelect();
          final bd = br['data'];
          if (bd is List && mounted) {
            setState(() => _branches =
                bd.map((b) => Map<String, dynamic>.from(b as Map)).toList());
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint('Error loading overtime data: $e');
    }
    if (mounted) setState(() => _isLoading = false);
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = Responsive.isMobile(context);
    final canCreateOvertime =
        Provider.of<PermissionProvider>(context, listen: false)
            .canCreate('Overtime');
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: Column(
        children: [
          Expanded(
            child: isMobile
                ? HrmMobileNestedTabLayout(
                    fabAware: canCreateOvertime,
                    extendedFab: true,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    headerSections: _overtimeHeaderSections(),
                    tabBar: TabBar(
                      controller: _tabController,
                      // Bốn tab trên điện thoại: lề mặc định cắt mất chữ «Chờ duyệt».
                      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                      labelColor: HrmPageChrome.primaryNavy,
                      unselectedLabelColor: SboxColors.slate600,
                      indicatorColor: HrmPageChrome.primaryNavy,
                      indicatorWeight: 3,
                      tabs: [
                        Tab(text: tr('Tất cả')),
                        Tab(text: tr('Của tôi')),
                        Tab(text: tr('Chờ duyệt')),
                        Tab(text: tr('Thống kê')),
                      ],
                    ),
                    tabBarView: TabBarView(
                      controller: _tabController,
                      children: [
                        _isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : _buildOvertimeList(
                                _filteredOvertimes(_allOvertimes),
                                showActions: true,
                                nestedTab: true),
                        _isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : _buildOvertimeList(_myOvertimes,
                                showActions: false, nestedTab: true),
                        _isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : _buildOvertimeList(
                                _filteredOvertimes(_pendingView),
                                showActions: true,
                                nestedTab: true),
                        _isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : HrmScrollSlivers.nestedTabList(
                                child: _buildStatisticsTab()),
                      ],
                    ),
                  )
                : Column(
                    children: [
                      _buildOverviewSection(),
                      TabBar(
                        controller: _tabController,
                        labelColor: HrmPageChrome.primaryNavy,
                        unselectedLabelColor: SboxColors.slate600,
                        indicatorColor: HrmPageChrome.primaryNavy,
                        indicatorWeight: 3,
                        tabs: [
                          Tab(text: tr('Tất cả')),
                          Tab(text: tr('Của tôi')),
                          Tab(text: tr('Chờ duyệt')),
                          Tab(text: tr('Thống kê')),
                        ],
                      ),
                      Expanded(
                        child: _isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : TabBarView(
                                controller: _tabController,
                                children: [
                                  _buildOvertimeList(
                                      _filteredOvertimes(_allOvertimes),
                                      showActions: true),
                                  _buildOvertimeList(_myOvertimes,
                                      showActions: false),
                                  _buildOvertimeList(
                                      _filteredOvertimes(_pendingView),
                                      showActions: true),
                                  _buildStatisticsTab(),
                                ],
                              ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
      floatingActionButton:
          Provider.of<PermissionProvider>(context, listen: false)
                  .canCreate('Overtime')
              ? SboxFabExtended(
                  onPressed: _showCreateDialog,
                  icon: const Icon(Icons.add),
                  label: Text(tr('Đăng ký tăng ca')),
                  backgroundColor: SboxColors.isBoss ? SboxColors.action : HrmPageChrome.primaryNavy,
                )
              : null,
    );
  }

  List<Map<String, dynamic>> _filteredOvertimes(
      List<Map<String, dynamic>> list) {
    if (_selectedBranchId == null) return list;
    final branchIds = BranchFilterHelper.expandBranchIds(
      _selectedBranchId!,
      _branches,
    );
    final branchEmpIds =
        BranchFilterHelper.employeeKeysForBranches(_employees, branchIds);
    if (branchEmpIds.isEmpty) return [];
    return list.where((ot) {
      final key = ot['employeeUserId']?.toString() ??
          ot['employeeId']?.toString() ??
          '';
      return branchEmpIds.contains(key);
    }).toList();
  }

  Widget _buildBranchFilter() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: DropdownButtonFormField<String?>(
        key: ValueKey('branch_$_selectedBranchId'),
        initialValue: _selectedBranchId,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: tr('Chi nh\u00e1nh'),
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: SboxColors.slate200)),
        ),
        style: const TextStyle(fontSize: 13, color: SboxColors.slate900),
        items: [
          DropdownMenuItem<String?>(
              value: null,
              child: Text(tr('T\u1ea5t c\u1ea3 chi nh\u00e1nh'),
                  style: const TextStyle(color: SboxColors.text))),
          ..._branches.map((b) => DropdownMenuItem<String?>(
              value: b['id']?.toString(),
              child: Text(trLabel(b['name']?.toString() ?? ''),
                  style: const TextStyle(color: SboxColors.text),
                  overflow: TextOverflow.ellipsis))),
        ],
        onChanged: (v) => setState(() => _selectedBranchId = v),
      ),
    );
  }

  Widget _buildStatsRow() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      child: Row(
        children: [
          _buildMiniStat(
              'Tổng', '${_allOvertimes.length}', HrmPageChrome.primaryNavy),
          const SizedBox(width: 12),
          _buildMiniStat('Chờ duyệt', '${_pendingView.length}',
              SboxColors.warning),
          const SizedBox(width: 12),
          _buildMiniStat('Tổng giờ', '${_hoursText(_statTotalHours)}h',
              HrmPageChrome.primaryNavy),
        ],
      ),
    );
  }

  Widget _buildMiniStat(String label, String value, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: color.withValues(alpha: 0.3))),
        child: Row(
          children: [
            Container(
                width: 3,
                height: 28,
                decoration: BoxDecoration(
                    color: color, borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(value),
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: color)),
                  Text(tr(label),
                      style: TextStyle(fontSize: 10, color: SboxColors.slate600),
                      overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _overtimeHeaderSections() => [
        _buildOverviewSection(),
      ];

  Widget _buildOverviewSection() {
    return HrmCollapsibleOverview(
      expanded: _showOverviewPanel,
      onToggle: () =>
          setState(() => _showOverviewPanel = !_showOverviewPanel),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (BranchFilterHelper.showBranchFilter(_branches)) _buildBranchFilter(),
          if (BranchFilterHelper.showBranchFilter(_branches)) const SizedBox(height: 10),
          _buildStatsRow(),
        ],
      ),
    );
  }

  Widget _buildOvertimeList(List<Map<String, dynamic>> items,
      {required bool showActions, bool nestedTab = false}) {
    if (items.isEmpty) {
      final empty = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.more_time, size: 64, color: SboxColors.slate300),
            const SizedBox(height: 16),
            Text(tr('Không có yêu cầu tăng ca'),
                style: TextStyle(color: SboxColors.slate500, fontSize: 16)),
          ],
        ),
      );
      if (nestedTab) {
        // Như nhánh có đơn bên dưới: không chèn SliverOverlapInjector (context của State nằm ngoài
        // NestedScrollView → lỗi Null check, vỡ cả màn khi chưa có đơn tăng ca).
        return RefreshIndicator(
          onRefresh: _loadData,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverFillRemaining(hasScrollBody: false, child: empty),
            ],
          ),
        );
      }
      return empty;
    }
    final totalCount = items.length;
    final totalPages = (totalCount / _pageSize).ceil().clamp(1, 99999);
    final page = _currentPage.clamp(1, totalPages);
    final startIndex = (page - 1) * _pageSize;
    final endIndex = (page * _pageSize).clamp(0, totalCount);
    final paginatedItems =
        items.sublist(startIndex.clamp(0, totalCount), endIndex);

    if (nestedTab) {
      return RefreshIndicator(
        onRefresh: _loadData,
        // HrmMobileNestedTabLayout không có SliverOverlapAbsorber → không chèn SliverOverlapInjector
        // (trước đây gọi handle bằng context của State, ngoài NestedScrollView → lỗi màn hình khi có đơn).
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (ctx, i) => Padding(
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
                      child: _buildOvertimeDeckItem(paginatedItems[i],
                          showActions: showActions),
                    ),
                  ),
                  childCount: paginatedItems.length,
                ),
              ),
            ),
            if (totalPages > 1)
              SliverToBoxAdapter(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border(top: BorderSide(color: SboxColors.slate200)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(tr('Hiển thị ${startIndex + 1}-$endIndex / $totalCount'),
                        style:
                            TextStyle(fontSize: 12, color: SboxColors.slate600),
                      ),
                      Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.chevron_left, size: 20),
                            onPressed: page > 1
                                ? () => setState(() => _currentPage--)
                                : null,
                            visualDensity: VisualDensity.compact,
                          ),
                          Text(tr('$page / $totalPages'),
                              style: const TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.w500)),
                          IconButton(
                            icon: const Icon(Icons.chevron_right, size: 20),
                            onPressed: page < totalPages
                                ? () => setState(() => _currentPage++)
                                : null,
                            visualDensity: VisualDensity.compact,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: _loadData,
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              itemCount: paginatedItems.length,
              itemBuilder: (ctx, i) => Padding(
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
                  child: _buildOvertimeDeckItem(paginatedItems[i],
                      showActions: showActions),
                ),
              ),
            ),
          ),
        ),
        if (totalPages > 1)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: SboxColors.slate200)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(tr('Hiển thị ${startIndex + 1}-$endIndex / $totalCount'),
                  style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                ),
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left, size: 20),
                      onPressed: page > 1
                          ? () => setState(() => _currentPage--)
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                    Text(tr('$page / $totalPages'),
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w500)),
                    IconButton(
                      icon: const Icon(Icons.chevron_right, size: 20),
                      onPressed: page < totalPages
                          ? () => setState(() => _currentPage++)
                          : null,
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildOvertimeDeckItem(Map<String, dynamic> ot,
      {required bool showActions}) {
    final status = ot['status']?.toString() ?? 'Pending';
    final statusColor = _getStatusColor(status);
    final statusText = _getStatusText(status);
    // Chỉ hiện nút ở đơn đang chờ chính mình duyệt (danh sách máy chủ trả về cho người duyệt).
    final canDecide = showActions &&
        status == 'Pending' &&
        _pendingOvertimes.any((p) => p['id'] == ot['id']) &&
        Provider.of<PermissionProvider>(context, listen: false).canApprove('Overtime');
    final reason = '${ot['reason'] ?? ''}'.trim();
    final rejected = status == 'Rejected' ? '${ot['rejectionReason'] ?? ''}'.trim() : '';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(children: [
        Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : statusColor.withValues(alpha: 0.1),
              child: Icon(Icons.person, color: SboxColors.isBoss ? SboxColors.iconOnBox : statusColor, size: 18),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(trName(ot['employeeName'] ?? 'Nhân viên'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 14)),
                  const SizedBox(height: 2),
                  Text(
                    tr('${_formatDate(ot['date'] ?? ot['overtimeDate'])} · ${ot['startTime']?.toString().substring(0, 5) ?? '--:--'}-${ot['endTime']?.toString().substring(0, 5) ?? '--:--'} · ${_hoursText(ot['actualHours'] ?? ot['plannedHours'])}h'),
                    style: TextStyle(fontSize: 12, color: SboxColors.slate500),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (reason.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text('${tr('Lý do')}: $reason', style: TextStyle(fontSize: 12, color: SboxColors.slate700)),
                    ),
                  if (rejected.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text('${tr('Lý do từ chối')}: $rejected', style: const TextStyle(fontSize: 12, color: SboxColors.dangerText)),
                    ),
                  // Vượt giới hạn làm thêm (4 giờ/ngày, 40 giờ/tháng, 200–300 giờ/năm) — máy chủ tính, chỉ cảnh báo.
                  if ((ot['limitWarning'] ?? '').toString().isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.warning_amber_rounded, size: 14, color: Color(0xFFD97706)),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            _limitWarningText(ot),
                            style: const TextStyle(fontSize: 11.5, color: Color(0xFFB45309)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10)),
              child: Text(tr(statusText),
                  style: TextStyle(
                      color: statusColor,
                      fontWeight: FontWeight.w600,
                      fontSize: 11)),
            ),
          ],
        ),
        if (canDecide)
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton.icon(
              onPressed: () => _rejectOvertime(ot['id']),
              icon: const Icon(Icons.cancel, size: 20),
              label: Text(tr('Từ chối')),
              style: TextButton.styleFrom(foregroundColor: SboxColors.dangerText),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: () => _approveOvertime(ot['id']),
              icon: const Icon(Icons.check_circle, size: 20),
              label: Text(tr('Duyệt')),
            ),
          ]),
      ]),
    );
  }

  Widget _buildStatisticsTab() {
    if (_statistics == null) {
      return Center(child: Text(tr('Chưa có dữ liệu thống kê')));
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Row(
            children: [
              _buildStatCard(
                  'Tổng yêu cầu',
                  '${_statistics?['totalRequests'] ?? 0}',
                  Icons.list_alt,
                  HrmPageChrome.primaryNavy),
              const SizedBox(width: 16),
              _buildStatCard('Đã duyệt', '${_statistics?['approved'] ?? 0}',
                  Icons.check_circle, HrmPageChrome.primaryNavy),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _buildStatCard('Từ chối', '${_statistics?['rejected'] ?? 0}',
                  Icons.cancel, SboxColors.danger),
              const SizedBox(width: 16),
              _buildStatCard('Tổng giờ', '${_hoursText(_statTotalHours)}h',
                  Icons.schedule, HrmPageChrome.primaryNavy),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatCard(
      String label, String value, IconData icon, Color color) {
    return Expanded(
      child: HrmStatSummaryCard(
        icon: icon,
        value: value,
        label: label,
        color: color,
      ),
    );
  }

  /// Giờ đã làm thực tế nếu đã có, chưa có thì giờ đăng ký.
  num get _statTotalHours {
    final actual = _statistics?['totalActualHours'];
    return actual is num && actual > 0 ? actual : (_statistics?['totalPlannedHours'] as num? ?? 0);
  }

  /// Cảnh báo vượt giới hạn làm thêm, ghép từ `limitFlags` để dịch được; máy chủ cũ chỉ có `limitWarning`.
  String _limitWarningText(Map<String, dynamic> ot) {
    final flags = ot['limitFlags'];
    if (flags is! List || flags.isEmpty) return ot['limitWarning'].toString();
    final parts = <String>[];
    for (final f in flags.whereType<Map>()) {
      final period = (f['period'] ?? '').toString();
      final hours = _hoursText(f['hours']);
      final limit = _hoursText(f['limit']);
      switch (f['kind']) {
        case 'day':
          parts.add(tr('ngày $period làm thêm $hours giờ (tối đa $limit giờ — 50% giờ làm bình thường)'));
        case 'restDay':
          parts.add(tr('ngày $period làm $hours giờ (ngày nghỉ / lễ tối đa $limit giờ)'));
        case 'month':
          parts.add(tr('tháng $period đã $hours giờ (tối đa $limit giờ)'));
        case 'year':
          parts.add(tr('năm $period đã $hours giờ (tối đa $limit giờ)'));
      }
    }
    if (parts.isEmpty) return ot['limitWarning'].toString();
    return '${tr('Vượt giới hạn làm thêm')}: ${parts.join('; ')}.';
  }

  String _hoursText(Object? v) {
    final h = v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
    return h == h.roundToDouble() ? h.toStringAsFixed(0) : h.toStringAsFixed(1).replaceAll('.', ',');
  }

  Color _getStatusColor(String status) {
    switch (status.toLowerCase()) {
      case 'approved':
        return SboxColors.success;
      case 'rejected':
        return SboxColors.danger;
      case 'cancelled':
        return SboxColors.danger;
      case 'completed':
        return SboxColors.success;
      default:
        return SboxColors.warning;
    }
  }

  String _getStatusText(String status) {
    switch (status.toLowerCase()) {
      case 'approved':
        return 'Đã duyệt';
      case 'rejected':
        return 'Từ chối';
      case 'cancelled':
        return 'Đã hủy';
      case 'completed':
        return 'Hoàn thành';
      case 'pending':
        return 'Chờ duyệt';
      default:
        return status;
    }
  }

  String _formatDate(dynamic date) =>
      formatApiCalendarDate(date, empty: '');

  void _showCreateDialog() {
    DateTime? selectedDate;
    final startCtrl = TextEditingController();
    final endCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        final isMobile = MediaQuery.of(ctx).size.width < 768;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final content = Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  title: Text(tr(selectedDate != null
                      ? DateFormat('dd/MM/yyyy').format(selectedDate!)
                      : 'Chọn ngày')),
                  leading: const Icon(Icons.calendar_today),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: SboxColors.slate300)),
                  onTap: () async {
                    final d = await showDatePicker(
                        context: ctx,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 90)));
                    if (d != null) setDialogState(() => selectedDate = d);
                  },
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                        child: TextField(
                            controller: startCtrl,
                            keyboardType: TextInputType.datetime,
                            decoration: InputDecoration(
                                labelText: '${tr('Giờ bắt đầu')} *',
                                hintText: '18:00',
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10))))),
                    const SizedBox(width: 12),
                    Expanded(
                        child: TextField(
                            controller: endCtrl,
                            keyboardType: TextInputType.datetime,
                            decoration: InputDecoration(
                                labelText: '${tr('Giờ kết thúc')} *',
                                hintText: '20:00',
                                border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10))))),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                    controller: reasonCtrl,
                    decoration: InputDecoration(
                        labelText: tr('Lý do *'),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10))),
                    maxLines: 2),
              ],
            );
            final actions = AppDialogActions(
              onCancel: () => Navigator.pop(ctx),
              onConfirm: () async {
                if (selectedDate == null) {
                  appNotification.showWarning(
                      title: 'Chưa chọn ngày',
                      message: 'Chọn ngày tăng ca.');
                  return;
                }
                if (startCtrl.text.trim().isEmpty ||
                    endCtrl.text.trim().isEmpty) {
                  appNotification.showWarning(
                      title: 'Chưa nhập giờ',
                      message: 'Nhập giờ bắt đầu và giờ kết thúc.');
                  return;
                }
                if (reasonCtrl.text.trim().isEmpty) {
                  appNotification.showWarning(
                      title: 'Chưa nhập lý do',
                      message: 'Nhập lý do để người duyệt xem xét.');
                  return;
                }
                final start = normalizeOvertimeTime(startCtrl.text);
                final end = normalizeOvertimeTime(endCtrl.text);
                if (start == null || end == null) {
                  appNotification.showWarning(
                      title: 'Giờ chưa đúng',
                      message: tr('Nhập giờ dạng HH:mm, ví dụ 18:00'));
                  return;
                }
                // API nhận «date» và TimeSpan «HH:mm:ss» — trước đây gửi «overtimeDate», «18:00» nên luôn lỗi.
                final data = {
                  'date': selectedDate!.toIso8601String(),
                  'startTime': start,
                  'endTime': end,
                  'reason': reasonCtrl.text.trim()
                };
                final res = await _apiService.createOvertime(data);
                if (res['isSuccess'] == true) {
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadData(showLoading: false);
                } else {
                  if (ctx.mounted) {
                    appNotification.showError(
                        title: 'Không đăng ký được tăng ca',
                        message: res['message']?.toString() ??
                            'Kiểm tra kết nối rồi thử lại.');
                  }
                }
              },
              confirmLabel: 'Gửi yêu cầu',
              confirmIcon: Icons.send,
            );

            if (isMobile) {
              return Dialog(
                insetPadding: EdgeInsets.zero,
                shape: const RoundedRectangleBorder(),
                child: SizedBox(
                  width: double.infinity,
                  height: double.infinity,
                  child: Scaffold(
                    appBar: AppBar(
                      leading: IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(ctx)),
                      title: Row(children: [
                        Icon(Icons.more_time,
                            color: SboxColors.appBarFg(HrmPageChrome.primaryNavy), size: 20),
                        SizedBox(width: 10),
                        Expanded(child: Text(tr('Đăng ký tăng ca')))
                      ]),
                      elevation: 0.5,
                    ),
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: content,
                    ),
                    bottomNavigationBar: Container(
                      padding: EdgeInsets.fromLTRB(
                          16, 12, 16, 12 + MediaQuery.of(ctx).padding.bottom),
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.surface,
                        border: Border(
                            top: BorderSide(
                                color: Theme.of(ctx).dividerColor, width: 0.5)),
                      ),
                      child: SafeArea(top: false, child: actions),
                    ),
                  ),
                ),
              );
            }

            return ScrollableAlertDialog(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
              title: Row(children: [
                Icon(Icons.more_time, color: HrmPageChrome.primaryNavy),
                SizedBox(width: 8),
                Text(tr('Đăng ký tăng ca'))
              ]),
              content: SizedBox(width: 420, child: content),
              actions: [actions],
              actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
            );
          },
        );
      },
    );
  }

  Future<void> _approveOvertime(dynamic id) async {
    _reportDecision(await _apiService.approveOvertime(id.toString()), 'Đã duyệt tăng ca', fail: 'Không duyệt được tăng ca');
    await _loadData(showLoading: false);
  }

  Future<void> _rejectOvertime(dynamic id) async {
    final reasonCtrl = TextEditingController();
    final confirmed = await AppResponsiveDialog.show<bool>(
      context: context,
      title: 'Từ chối tăng ca',
      icon: Icons.cancel_outlined,
      iconColor: Colors.red,
      maxWidth: 420,
      child: TextField(
          controller: reasonCtrl,
          decoration: InputDecoration(
              labelText: tr('Lý do từ chối'),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
          maxLines: 2),
      actions: AppDialogActions(
        onCancel: () => Navigator.pop(context, false),
        onConfirm: () => Navigator.pop(context, true),
        confirmLabel: 'Từ chối',
        confirmVariant: AppButtonVariant.danger,
      ),
    );
    if (confirmed == true) {
      _reportDecision(await _apiService.rejectOvertime(id.toString(), reason: reasonCtrl.text), 'Đã từ chối tăng ca',
          fail: 'Không từ chối được tăng ca');
      await _loadData(showLoading: false);
    }
  }

  /// Máy chủ từ chối (hết quyền, đơn đã có người xử lý, mất mạng) thì phải báo, không im lặng như đã duyệt.
  void _reportDecision(Map<String, dynamic> r, String done, {required String fail}) {
    if (r['isSuccess'] == true) {
      appNotification.showSuccess(title: tr('Tăng ca'), message: tr(done));
    } else {
      appNotification.showError(title: fail, message: '${r['message'] ?? 'Kiểm tra kết nối rồi thử lại.'}');
    }
  }
}
