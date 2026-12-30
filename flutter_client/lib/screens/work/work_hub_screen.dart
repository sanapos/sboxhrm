import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_tr.dart';
import '../../models/employee.dart';
import '../../models/task.dart';
import '../../models/task_v2.dart';
import '../../providers/auth_provider.dart';
import '../../services/api_service.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/store_role_helper.dart';
import '../../widgets/sbox/sbox_ui.dart';
import 'work_assign_sheet.dart';
import 'work_common.dart';
import 'work_setup.dart';
import '../../services/work_api.dart';
import 'work_projects.dart';
import 'work_task_detail.dart';
import 'work_task_editor.dart';
import 'work_views.dart';

/// Bộ lọc phạm vi: tất cả / của tôi / không thuộc dự án / một dự án.
const _kAll = '__all';
const _kMine = '__mine';
const _kLoose = '__loose';

enum WorkView { today, overview, board, list, timeline, people }

/// Công việc v2: dự án theo ngành, bảng giai đoạn kéo thả, Gantt, tải việc, checklist có ảnh.
class WorkHubScreen extends StatefulWidget {
  const WorkHubScreen({super.key, this.debugViewer, this.initialView, this.initialProjectId});

  /// Kiểm thử: bỏ qua đăng nhập / tra nhân viên.
  final WorkViewer? debugViewer;
  final WorkView? initialView;
  /// Mở sẵn một dự án (liên kết sâu / kiểm thử).
  final String? initialProjectId;

  @override
  State<WorkHubScreen> createState() => _WorkHubScreenState();
}

class _WorkHubScreenState extends State<WorkHubScreen> {
  final _api = ApiService();
  final _search = TextEditingController();
  WorkViewer _viewer = const WorkViewer(isManager: false);
  bool _ready = false;
  bool _loading = true;
  WorkView _view = WorkView.overview;
  String _scope = _kAll;
  WorkTaskStatus? _statusFilter;
  bool _overdueOnly = false;

  List<TaskProjectV2> _projects = [];
  List<WorkTask> _tasks = [];
  TaskInsightsV2? _insights;
  List<TaskWorkloadV2> _workload = [];
  List<TaskTimelineItemV2> _timeline = [];
  List<WorkPerson> _people = [];
  List<TaskTemplateV2> _templates = [];
  List<TaskIndustryPackV2> _packs = [];
  TaskWorkspaceV2 _ws = TaskWorkspaceV2.empty();
  TaskDashboardV2? _dash;
  int _seq = 0;
  Timer? _debounce;
  static const _guideKey = 'work_guide_hidden_v1';
  static const _guideSeenKey = 'work_guide_seen_v1';
  bool _guideHidden = true;
  bool _guideCompact = false;

  TaskProjectV2? get _project => _projects.where((p) => p.id == _scope).firstOrNull;

  @override
  void initState() {
    super.initState();
    _openId = NavigationNotifier.takeHighlight('Task');
    NavigationNotifier.notificationHighlightId.addListener(_onHighlight);
    _init();
  }

  @override
  void dispose() {
    NavigationNotifier.notificationHighlightId.removeListener(_onHighlight);
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    if (widget.debugViewer != null) {
      _viewer = widget.debugViewer!;
    } else {
      final role = context.read<AuthProvider>().userRole;
      String? empId;
      final me = await _api.getMyEmployee();
      if (me['isSuccess'] == true && me['data'] is Map) {
        final d = me['data'] as Map;
        empId = (d['id'] ?? d['Id'])?.toString();
      }
      _viewer = WorkViewer(isManager: StoreRoleHelper.isManagerOrAbove(role), employeeId: empId);
    }
    if (!_viewer.isManager) _scope = _kMine;
    if (widget.initialProjectId != null) _scope = widget.initialProjectId!;
    _view = widget.initialView ?? (_viewer.isManager ? WorkView.overview : WorkView.today);
    if (_view == WorkView.today && widget.initialProjectId == null) _scope = _kMine;
    try {
      final prefs = await SharedPreferences.getInstance();
      _guideHidden = prefs.getBool(_guideKey) ?? false;
      // Lần đầu: đầy đủ; các lần sau: 1 dòng (bấm «Xem» để mở).
      _guideCompact = prefs.getBool(_guideSeenKey) ?? false;
      await prefs.setBool(_guideSeenKey, true);
    } catch (_) {
      _guideHidden = false;
    }
    _ready = true;
    await Future.wait([_loadProjects(), _loadPeople(), _loadTemplates(), _loadWorkspace()]);
    await _load();
    _openPending();
  }

  /// Việc cần mở sau khi bấm thông báo giao việc.
  String? _openId;

  /// Khung chính giữ màn này sống: đang xem mà bấm tin mới thì mở luôn. App BOSS / Nhân Viên mở trang mới cho mỗi tin và
  /// không báo màn đang xem, nên trang cũ nằm dưới không giành mã của trang vừa mở.
  void _onHighlight() {
    if (NavigationNotifier.currentModuleCode.value != 'Task') return;
    _openId = NavigationNotifier.takeHighlight('Task') ?? _openId;
    _openPending();
  }

  void _openPending() {
    final id = _openId;
    if (id == null || !_ready || !mounted) return;
    _openId = null;
    NavigationNotifier.taskOpenComments.value = false;
    _openTaskId(id);
  }

  // ─── Tải dữ liệu ──────────────────────────────────────────────

  Future<void> _loadProjects() async {
    final r = await _api.getTaskProjects();
    if (!mounted) return;
    setState(() => _projects = r['data'] is List
        ? (r['data'] as List).whereType<Map>().map((e) => TaskProjectV2.fromJson(Map<String, dynamic>.from(e))).toList()
        : []);
  }

  Future<void> _loadPeople() async {
    if (!_viewer.isManager) return;
    final list = await _api.getEmployeesForSelect(pageSize: 500);
    if (!mounted) return;
    setState(() => _people = list.whereType<Map>().map((e) => WorkPerson.fromEmployee(Employee.fromJson(Map<String, dynamic>.from(e)))).toList()
      ..sort((a, b) => a.name.compareTo(b.name)));
  }

  Future<void> _loadWorkspace() async {
    final r = await WorkApi(_api).workspace();
    if (!mounted || r['isSuccess'] != true || r['data'] is! Map) return;
    setState(() => _ws = TaskWorkspaceV2.fromJson(Map<String, dynamic>.from(r['data'] as Map)));
  }

  Future<void> _openSettings() async {
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => WorkSettingsPage(people: _people)));
    if (changed == true) {
      await _loadWorkspace();
      _loadTemplates();
      _refreshAll();
    }
  }

  void _openPieceRates() =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WorkPieceRatePage()));

  Future<void> _loadTemplates() async {
    if (!_viewer.isManager) return;
    final r = await _api.getTaskTemplatesV2();
    if (!mounted) return;
    setState(() => _templates = r['data'] is List
        ? (r['data'] as List).whereType<Map>().map((e) => TaskTemplateV2.fromJson(Map<String, dynamic>.from(e))).toList()
        : []);
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() => _loading = true);
    final projectId = _project?.id;
    final mine = _scope == _kMine;
    final now = DateTime.now();
    final futures = <String, Future<Map<String, dynamic>>>{
      'tasks': _api.getTasksV2(
        projectId: projectId,
        noProject: _scope == _kLoose,
        onlyAssignedToMe: mine,
        search: _search.text.trim(),
        status: _statusFilter?.index,
        isOverdue: _overdueOnly,
        pageSize: 300,
      ),
      if (_view == WorkView.overview)
        'insights': _api.getTaskInsights(projectId: projectId, onlyMine: mine, from: now.subtract(const Duration(days: 13)), to: now),
      if (_viewer.isManager && (_view == WorkView.overview || _view == WorkView.people))
        'workload': _api.getTaskWorkload(projectId: projectId),
      if (_view == WorkView.timeline) 'timeline': _api.getTaskTimeline(projectId: projectId),
      if (_viewer.isManager && _view == WorkView.overview) 'dashboard': WorkApi(_api).dashboard(projectId: projectId),
    };
    final keys = futures.keys.toList();
    final values = await Future.wait(futures.values);
    if (!mounted || seq != _seq) return;
    final r = {for (var i = 0; i < keys.length; i++) keys[i]: values[i]};
    List<Map<String, dynamic>> items(Map<String, dynamic>? res) {
      final d = res?['data'];
      final list = d is Map ? d['items'] : d;
      return list is List ? list.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : const [];
    }

    setState(() {
      _loading = false;
      _tasks = items(r['tasks']).map(WorkTask.fromJson).where((t) => t.status != WorkTaskStatus.cancelled).toList();
      if (r['insights']?['data'] is Map) {
        _insights = TaskInsightsV2.fromJson(Map<String, dynamic>.from(r['insights']!['data'] as Map));
      }
      if (r.containsKey('workload')) _workload = items(r['workload']).map(TaskWorkloadV2.fromJson).toList();
      if (r['dashboard']?['data'] is Map) {
        _dash = TaskDashboardV2.fromJson(Map<String, dynamic>.from(r['dashboard']!['data'] as Map));
      }
      if (r.containsKey('timeline')) {
        _timeline = items(r['timeline']).map(TaskTimelineItemV2.fromJson).toList();
        if (mine && _viewer.employeeId != null) {
          final ids = _tasks.map((t) => t.id).toSet();
          _timeline = _timeline.where((t) => ids.contains(t.id)).toList();
        }
      }
    });
  }

  Future<void> _refreshAll() async {
    await _loadProjects();
    await _load();
  }

  void _setScope(String s) {
    if (_scope == s) return;
    setState(() => _scope = s);
    _load();
  }

  void _setView(WorkView v) {
    if (_view == v) return;
    setState(() {
      _view = v;
      // «Hôm nay» là danh sách việc của chính mình.
      if (v == WorkView.today) _scope = _kMine;
    });
    _load();
  }

  // ─── Điều hướng ───────────────────────────────────────────────

  Future<void> _openTaskId(String id) async {
    final changed = await showWorkTaskDetail(context, taskId: id, viewer: _viewer, onEdit: _viewer.isManager ? _editTask : null);
    if (changed) _refreshAll();
  }

  Future<void> _editTask(WorkTask t) async {
    await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => WorkTaskEditorPage(task: t, projects: _projects, people: _people, templates: _templates),
    ));
  }

  Future<void> _createTask({String? stageKey, WorkAssignMore? more}) async {
    if (stageKey == null && more == null) {
      final ok = await showWorkAssignSheet(
        context,
        templates: _templates,
        people: _people,
        taskLabel: _ws.taskLabel,
        industryName: _ws.industryName,
        projectId: _project?.id,
        onMore: (m) => _createTask(more: m),
        onInstallPacks: () => _openPacks(),
      );
      if (ok) _refreshAll();
      return;
    }
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => WorkTaskEditorPage(
        projects: _projects,
        people: _people,
        templates: _templates,
        initialProjectId: _project?.id,
        initialStageKey: stageKey,
        initialTemplate: more?.template,
        initialTitle: more?.title,
        initialPeople: more?.people ?? const [],
        initialDue: more?.due,
      ),
    ));
    if (ok == true) _refreshAll();
  }

  Future<void> _setGuideHidden(bool hidden) async {
    setState(() {
      _guideHidden = hidden;
      if (!hidden) _guideCompact = false; // mở lại từ menu → đầy đủ
    });
    try {
      await (await SharedPreferences.getInstance()).setBool(_guideKey, hidden);
    } catch (_) {}
  }

  Widget? _guide() => _guideHidden
      ? null
      : WorkGuideCard(
          isManager: _viewer.isManager,
          industryName: _ws.industryName,
          projectLabel: _ws.projectLabel,
          compact: _guideCompact,
          onExpand: () => setState(() => _guideCompact = false),
          onClose: () => _setGuideHidden(true),
          onAssign: _viewer.isManager ? () => _createTask() : null,
          onPacks: _viewer.isManager ? () => _openPacks() : null,
        );

  // ─── Thao tác nhanh của nhân viên trên thẻ việc ───────────────

  Future<void> _quick(Future<Map<String, dynamic>> Function() call, String ok) async {
    final r = await call();
    if (!mounted) return;
    if (r['isSuccess'] == true) {
      workToast(context, ok);
      _load();
    } else {
      workToast(context, '${r['message'] ?? 'Chưa lưu được. Kiểm tra kết nối rồi thử lại.'}', error: true);
    }
  }

  void _acceptTask(WorkTask t) =>
      _quick(() => _api.acceptTask(t.id, startImmediately: true), 'Đã nhận việc — bắt đầu làm');

  void _startTask(WorkTask t) =>
      _quick(() => _api.updateTaskStatus(t.id, {'status': WorkTaskStatus.inProgress.index}), 'Đã bắt đầu');

  Future<void> _progressTask(WorkTask t) async {
    var v = t.progress.toDouble();
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(tr('Cập nhật tiến độ')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(t.title, style: SboxType.smallStyle(SboxColors.textSecondary)),
            const SizedBox(height: 8),
            Text('${v.round()}%', style: SboxType.headlineStyle()),
            Slider(value: v, max: 100, divisions: 20, onChanged: (x) => set(() => v = x)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, v.round()), child: Text(tr('Lưu'))),
          ],
        ),
      ),
    );
    if (picked == null) return;
    await _quick(() => _api.updateTaskProgress(t.id, {'progress': picked}), 'Đã cập nhật $picked%');
  }

  Future<void> _completeTask(WorkTask t) async {
    final open = t.checklistItems.where((i) => !i.done).length;
    final go = await SboxDialogs.confirm(
      context,
      title: open > 0 ? 'Còn $open mục checklist chưa tick' : 'Báo xong việc này?',
      message: open > 0 ? 'Vẫn báo xong việc này?' : t.title,
      confirmLabel: open > 0 ? 'Vẫn báo xong' : 'Báo xong',
    );
    if (!go) return;
    await _quick(() => _api.updateTaskStatus(t.id, {'status': WorkTaskStatus.completed.index}), 'Đã báo xong');
  }

  Future<void> _ensurePacks() async {
    if (_packs.isNotEmpty) return;
    final r = await _api.getTaskIndustryPacks();
    if (r['data'] is List) {
      _packs = (r['data'] as List).whereType<Map>().map((e) => TaskIndustryPackV2.fromJson(Map<String, dynamic>.from(e))).toList();
    }
  }

  Future<void> _editProject([TaskProjectV2? p]) async {
    await _ensurePacks();
    if (!mounted) return;
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => WorkProjectEditorPage(project: p, packs: _packs, people: _people),
    ));
    if (ok == true) {
      await _loadProjects();
      if (p != null && !_projects.any((x) => x.id == p.id)) _scope = _kAll;
      _load();
    }
  }

  Future<void> _openPacks({int tab = 0}) async {
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => WorkPacksPage(people: _people, initialTab: tab)));
    _packs = [];
    if (ok == true) {
      _loadTemplates();
      _load();
    }
  }

  // ─── Bảng: cột + kéo thả ──────────────────────────────────────

  List<WorkBoardColumn> _columns() {
    final p = _project;
    if (p != null && p.stages.isNotEmpty) {
      return [
        for (final s in p.stages)
          WorkBoardColumn(
            id: s.key,
            title: s.name,
            color: s.colorValue,
            done: s.done,
            tasks: _tasks.where((t) => t.stageKey == s.key || (t.stageKey == null && s == p.stages.first)).toList(),
          ),
      ];
    }
    final cutoff = DateTime.now().subtract(const Duration(days: 14));
    WorkBoardColumn col(WorkTaskStatus s, Color c, {bool done = false}) => WorkBoardColumn(
          id: 'status_${s.index}',
          title: getTaskStatusLabel(s),
          color: c,
          done: done,
          tasks: _tasks.where((t) => t.status == s && (!done || (t.completedDate ?? t.updatedAt ?? t.createdAt).isAfter(cutoff))).toList(),
        );
    return [
      if (_viewer.isManager || _tasks.any((t) => t.status == WorkTaskStatus.assigned)) col(WorkTaskStatus.assigned, SboxColors.warning),
      col(WorkTaskStatus.todo, SboxColors.slate400),
      col(WorkTaskStatus.inProgress, SboxColors.brand500),
      col(WorkTaskStatus.inReview, SboxColors.violet),
      if (_tasks.any((t) => t.status == WorkTaskStatus.onHold)) col(WorkTaskStatus.onHold, SboxColors.slate300),
      col(WorkTaskStatus.completed, SboxColors.success, done: true),
    ];
  }

  Future<void> _move(WorkTask t, WorkBoardColumn to) async {
    final Map<String, dynamic> r;
    if (to.id.startsWith('status_')) {
      final status = WorkTaskStatus.values[int.parse(to.id.substring(7))];
      if (status == WorkTaskStatus.assigned) {
        workToast(context, 'Không thể kéo về «Chờ xác nhận»', error: true);
        return;
      }
      r = await _api.updateTaskStatus(t.id, {'status': status.index});
    } else {
      r = await _api.moveTaskStage(t.id, to.id);
    }
    if (!mounted) return;
    if (r['isSuccess'] != true) {
      workToast(context, '${r['message'] ?? 'Không chuyển được'}', error: true);
      return;
    }
    _load();
  }

  // ─── Giao diện ────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final mobile = SboxBreakpoints.isMobile(context);
    final pad = SboxSpace.pagePadding(MediaQuery.sizeOf(context).width);
    return ColoredBox(
      color: SboxColors.page,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: EdgeInsets.fromLTRB(pad, pad, pad, 0), child: _header(mobile)),
        SizedBox(height: mobile ? SboxSpace.sm : SboxSpace.md),
        if (!mobile) ...[_scopeStrip(pad), const SizedBox(height: SboxSpace.sm)],
        Padding(padding: EdgeInsets.symmetric(horizontal: pad), child: _viewTabs(mobile)),
        if (_loading) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
        Expanded(child: !_ready ? const SboxLoading() : _body(pad)),
      ]),
    );
  }

  Widget _header(bool mobile) {
    final p = _project;
    final subtitle = p != null
        ? [
            if ((p.customerName ?? '').isNotEmpty) p.customerName!,
            if ((p.address ?? '').isNotEmpty) p.address!,
            'Tiến độ ${p.progress}% · ${p.doneCount}/${p.taskCount} việc',
            if (p.dueDate != null) 'hạn ${workDate(p.dueDate)}',
          ].join(' · ')
        : (_viewer.isManager
            ? [if (_ws.industryName != null) _ws.industryName!, 'Giao việc, theo dõi tiến độ, ảnh hiện trường và biểu mẫu'].join(' · ')
            : 'Việc được giao cho bạn');
    final menu = _menu();
    if (mobile) {
      // Điện thoại: tiêu đề + nút trên cùng một hàng (trước đây nút «⋮» đứng riêng một dòng, phụ đề 2 dòng).
      final short = p != null
          ? 'Tiến độ ${p.progress}% · ${p.doneCount}/${p.taskCount} việc${p.dueDate != null ? ' · hạn ${workDate(p.dueDate)}' : ''}'
          : (_viewer.isManager ? (_ws.industryName ?? 'Giao việc và theo dõi tiến độ') : 'Việc được giao cho bạn');
      return Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            // Không chọn nhóm việc: thanh trên đã ghi «Công việc» — bỏ dòng lặp, chỉ còn bộ chọn phạm vi.
            if (p != null) ...[
              Text(trLabel(p.name), style: SboxType.titleStyle(), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
            ],
            // Phạm vi xem (Tất cả / Của tôi / Việc lẻ / nhóm việc) — chạm để đổi; thay hàng chip cuộn ngang.
            InkWell(
              borderRadius: SboxRadius.smAll,
              onTap: _pickScope,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  // Đang xem một nhóm việc: tiêu đề đã là tên nhóm → dòng phụ chỉ ghi tiến độ (không lặp tên).
                  Flexible(
                    child: Text(tr(p != null ? short : _scopeLabel()),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SboxType.smallStyle(SboxColors.brand700).copyWith(fontWeight: FontWeight.w600)),
                  ),
                  const Icon(Icons.expand_more_rounded, size: 18, color: SboxColors.brand700),
                ]),
              ),
            ),
          ]),
        ),
        if (p != null && _viewer.isManager)
          IconButton(tooltip: tr('Sửa dự án'), onPressed: () => _editProject(p), icon: const Icon(Icons.edit_outlined)),
        if (_viewer.isManager)
          IconButton.filled(
            tooltip: tr('Giao việc'),
            style: IconButton.styleFrom(backgroundColor: SboxColors.brand600, foregroundColor: Colors.white),
            onPressed: () => _createTask(),
            icon: const Icon(Icons.add_rounded),
          ),
        menu,
      ]);
    }
    return SboxPageHeader(
      title: p?.name ?? 'Công việc',
      subtitle: subtitle,
      actions: [
        if (_viewer.isManager)
          SboxButton(label: 'Giao việc', icon: Icons.send_rounded, onPressed: () => _createTask()),
        if (p != null && _viewer.isManager)
          SboxButton.secondary(label: 'Sửa dự án', icon: Icons.edit_outlined, onPressed: () => _editProject(p)),
        menu,
      ],
    );
  }

  Widget _menu() {
    return PopupMenuButton<String>(
          tooltip: tr('Thêm'),
          onSelected: (v) => switch (v) {
            'project' => _editProject(),
            'packs' => _openPacks(),
            'templates' => _openPacks(tab: 1),
            'settings' => _openSettings(),
            'piece' => _openPieceRates(),
            'guide' => _setGuideHidden(false),
            'board' => _setView(WorkView.board),
            'timeline' => _setView(WorkView.timeline),
            _ => _refreshAll(),
          },
          itemBuilder: (_) => [
            if (_viewer.isManager) ...[
              PopupMenuItem(
                  value: 'project',
                  child: ListTile(
                    leading: const Icon(Icons.create_new_folder_outlined),
                    title: Text(tr('Tạo ${_ws.projectLabel.toLowerCase()}')),
                    subtitle: Text(tr('Gom nhiều việc để xem tiến độ chung (không bắt buộc)')),
                  )),
              PopupMenuItem(value: 'packs', child: ListTile(leading: const Icon(Icons.category_outlined), title: Text(tr('Mẫu việc theo ngành')))),
              PopupMenuItem(value: 'templates', child: ListTile(leading: const Icon(Icons.event_repeat_outlined), title: Text(tr('Mẫu việc, biểu mẫu và việc định kỳ')))),
              PopupMenuItem(value: 'piece', child: ListTile(leading: const Icon(Icons.payments_outlined), title: Text(tr('Khoán theo việc')))),
              PopupMenuItem(value: 'settings', child: ListTile(leading: const Icon(Icons.settings_outlined), title: Text(tr('Thiết lập: ngành, ảnh / Google Drive')))),
            ],
            if (SboxBreakpoints.isMobile(context)) ...[
              PopupMenuItem(value: 'board', child: ListTile(leading: const Icon(Icons.view_kanban_outlined), title: Text(tr('Xem dạng bảng (Kanban)')))),
              PopupMenuItem(value: 'timeline', child: ListTile(leading: const Icon(Icons.view_timeline_outlined), title: Text(tr('Xem tiến độ (Gantt)')))),
            ],
            PopupMenuItem(value: 'guide', child: ListTile(leading: const Icon(Icons.help_outline_rounded), title: Text(tr('Hướng dẫn sử dụng')))),
            PopupMenuItem(value: 'refresh', child: ListTile(leading: const Icon(Icons.refresh_rounded), title: Text(tr('Tải lại')))),
          ],
          child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.more_vert_rounded)),
        );
  }

  String _scopeLabel() => switch (_scope) {
        _kAll => 'Tất cả việc',
        _kMine => 'Việc của tôi',
        _kLoose => 'Việc lẻ (không thuộc nhóm)',
        _ => _project?.name ?? 'Tất cả việc',
      };

  Future<void> _pickScope() async {
    Widget tile(String id, String label, {Color? color, String? sub}) => ListTile(
          leading: color == null
              ? Icon(id == _kMine ? Icons.person_outline : (id == _kLoose ? Icons.inbox_outlined : Icons.list_alt_rounded))
              : Container(width: 14, height: 14, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          title: Text(tr(label)),
          subtitle: sub == null ? null : Text(tr(sub)),
          trailing: _scope == id ? const Icon(Icons.check_rounded, color: SboxColors.brand600) : null,
          onTap: () => Navigator.pop(context, id),
        );
    final picked = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            ListTile(title: Text(tr('Xem việc của'), style: const TextStyle(fontWeight: FontWeight.w700))),
            if (_viewer.isManager) tile(_kAll, 'Tất cả việc'),
            tile(_kMine, 'Việc của tôi'),
            if (_viewer.isManager) tile(_kLoose, 'Việc lẻ (không thuộc nhóm)'),
            for (final p in _projects)
              tile(p.id, p.name, color: p.colorValue, sub: 'Tiến độ ${p.progress}%${p.overdueCount > 0 ? ' · ${p.overdueCount} trễ' : ''}'),
            if (_viewer.isManager)
              ListTile(
                leading: const Icon(Icons.create_new_folder_outlined),
                title: Text(tr('Tạo ${_ws.projectLabel.toLowerCase()}')),
                subtitle: Text(tr('Gom nhiều việc để xem tiến độ chung (không bắt buộc)')),
                onTap: () => Navigator.pop(context, '__new'),
              ),
          ]),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    if (picked == '__new') {
      _editProject();
    } else {
      _setScope(picked);
    }
  }

  Widget _scopeStrip(double pad) {
    Widget chip(String id, String label, {Color? color, int? progress, int? late}) {
      final sel = _scope == id;
      return Padding(
        padding: const EdgeInsets.only(right: SboxSpace.sm),
        child: Material(
          color: sel ? (color ?? SboxColors.brand600) : SboxColors.surface,
          shape: RoundedRectangleBorder(borderRadius: SboxRadius.pillAll, side: BorderSide(color: sel ? Colors.transparent : SboxColors.border)),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => _setScope(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (color != null && !sel) ...[
                  Container(width: 9, height: 9, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                  const SizedBox(width: 6),
                ],
                Text(tr(label), style: SboxType.smallStyle(sel ? Colors.white : SboxColors.text).copyWith(fontWeight: FontWeight.w600)),
                if (progress != null) ...[
                  const SizedBox(width: 6),
                  Text('$progress%', style: SboxType.captionStyle(sel ? Colors.white70 : SboxColors.textMuted)),
                ],
                if (late != null && late > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(color: sel ? Colors.white24 : SboxColors.dangerSoft, borderRadius: SboxRadius.pillAll),
                    child: Text(tr('$late trễ'), style: SboxType.captionStyle(sel ? Colors.white : SboxColors.dangerText).copyWith(fontSize: 11)),
                  ),
                ],
              ]),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 40,
      child: ListView(scrollDirection: Axis.horizontal, padding: EdgeInsets.symmetric(horizontal: pad), children: [
        if (_viewer.isManager) chip(_kAll, 'Tất cả việc'),
        chip(_kMine, 'Việc của tôi'),
        if (_viewer.isManager) chip(_kLoose, 'Việc lẻ'),
        for (final p in _projects) chip(p.id, p.name, color: p.colorValue, progress: p.progress, late: p.overdueCount),
        if (_viewer.isManager && _projects.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: SboxSpace.sm),
            child: ActionChip(
              avatar: const Icon(Icons.add_rounded, size: 18),
              label: Text(tr(_projects.isEmpty ? 'Tạo ${_ws.projectLabel.toLowerCase()}' : '${_ws.projectLabel} mới')),
              onPressed: () => _editProject(),
            ),
          ),
      ]),
    );
  }

  Widget _viewTabs(bool mobile) {
    final views = <(WorkView, String, IconData)>[
      (WorkView.today, 'Hôm nay', Icons.today_outlined),
      if (_viewer.isManager) (WorkView.overview, 'Tổng quan', Icons.insights_outlined),
      if (!mobile || _view == WorkView.board) (WorkView.board, 'Bảng', Icons.view_kanban_outlined),
      (WorkView.list, 'Danh sách', Icons.view_list_outlined),
      if (!mobile || _view == WorkView.timeline) (WorkView.timeline, 'Tiến độ', Icons.view_timeline_outlined),
      if (_viewer.isManager) (WorkView.people, 'Nhân sự', Icons.groups_2_outlined),
    ];
    // Điện thoại: mọi chế độ xem chia đều một hàng (biểu tượng trên, nhãn dưới) — trước đây cuộn ngang,
    // «Tiến độ» / «Nhân sự» bị che mất, người dùng không biết còn tab.
    final tabs = mobile
        ? Row(children: [
            for (final v in views)
              Expanded(
                child: InkWell(
                  borderRadius: SboxRadius.mdAll,
                  onTap: () => _setView(v.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    decoration: BoxDecoration(
                      color: _view == v.$1 ? SboxColors.brand50 : null,
                      borderRadius: SboxRadius.mdAll,
                    ),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(v.$3, size: 20, color: _view == v.$1 ? SboxColors.brand700 : SboxColors.textSecondary),
                      const SizedBox(height: 2),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(tr(v.$2),
                            maxLines: 1,
                            style: SboxType.captionStyle(_view == v.$1 ? SboxColors.brand700 : SboxColors.textSecondary)
                                .copyWith(fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  ),
                ),
              ),
          ])
        : SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final v in views)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: _view == v.$1 ? SboxColors.brand700 : SboxColors.textSecondary,
                backgroundColor: _view == v.$1 ? SboxColors.brand50 : null,
                shape: const RoundedRectangleBorder(borderRadius: SboxRadius.mdAll),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => _setView(v.$1),
              icon: Icon(v.$3, size: 18),
              label: Text(tr(v.$2), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
          ),
      ]),
    );
    if (_view == WorkView.overview || _view == WorkView.people || _view == WorkView.today) return tabs;
    final filters = Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: mobile ? 150 : 240,
        height: 36,
        child: TextField(
          controller: _search,
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 18),
            hintText: tr('Tìm việc'),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
          ),
          onChanged: (_) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 400), _load);
          },
        ),
      ),
      const SizedBox(width: 6),
      if (_view == WorkView.list)
        SboxFilterChip<WorkTaskStatus?>(
          label: 'Trạng thái',
          value: _statusFilter,
          options: {
            null: 'Mọi trạng thái',
            for (final s in WorkTaskStatus.values.where((s) => s != WorkTaskStatus.cancelled)) s: getTaskStatusLabel(s),
          },
          onChanged: (v) {
            setState(() => _statusFilter = v);
            _load();
          },
        ),
      const SizedBox(width: 6),
      FilterChip(
        label: Text(tr('Quá hạn')),
        selected: _overdueOnly,
        onSelected: (v) {
          setState(() => _overdueOnly = v);
          _load();
        },
      ),
    ]);
    if (mobile) {
      // Ô tìm giãn hết chiều ngang; trạng thái thành nút lọc gọn (trước đây cả cụm phải cuộn ngang).
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        tabs,
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: SizedBox(
              height: 40,
              child: TextField(
                controller: _search,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 18),
                  hintText: tr('Tìm việc'),
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                ),
                onChanged: (_) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 400), _load);
                },
              ),
            ),
          ),
          if (_view == WorkView.list)
            PopupMenuButton<WorkTaskStatus?>(
              tooltip: tr('Lọc trạng thái'),
              onSelected: (v) {
                setState(() => _statusFilter = v);
                _load();
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: null, child: Text(tr('Mọi trạng thái'))),
                for (final s in WorkTaskStatus.values.where((s) => s != WorkTaskStatus.cancelled))
                  PopupMenuItem(value: s, child: Text(tr(getTaskStatusLabel(s)))),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Badge(
                  isLabelVisible: _statusFilter != null,
                  smallSize: 8,
                  child: Icon(Icons.filter_list_rounded,
                      color: _statusFilter != null ? SboxColors.brand600 : SboxColors.textSecondary),
                ),
              ),
            ),
          const SizedBox(width: 4),
          FilterChip(
            label: Text(tr('Quá hạn')),
            visualDensity: VisualDensity.compact,
            selected: _overdueOnly,
            onSelected: (v) {
              setState(() => _overdueOnly = v);
              _load();
            },
          ),
        ]),
        const SizedBox(height: 6),
      ]);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(children: [Expanded(child: tabs), filters]),
    );
  }

  Widget _body(double pad) {
    if (_viewer.isManager && !_ws.onboarded && !_loading && _tasks.isEmpty && _projects.isEmpty && _search.text.isEmpty) {
      return WorkIndustryPicker(
        people: _people,
        onDone: (ws) {
          setState(() => _ws = ws);
          _loadTemplates();
          _refreshAll();
        },
      );
    }
    if (!_loading && _tasks.isEmpty && _projects.isEmpty && _viewer.isManager && _scope == _kAll && _search.text.isEmpty) {
      return _welcome();
    }
    final quickAdd = _viewer.isManager
        ? Padding(
            padding: const EdgeInsets.only(bottom: SboxSpace.md),
            child: WorkQuickAddBar(
              people: _people,
              templates: _templates,
              taskLabel: _ws.taskLabel,
              projectId: _project?.id,
              onCreated: _refreshAll,
            ),
          )
        : null;
    final p = _project;
    switch (_view) {
      case WorkView.today:
        return RefreshIndicator(
          onRefresh: _refreshAll,
          child: ListView(padding: EdgeInsets.fromLTRB(pad, SboxSpace.sm, pad, pad + SboxSpace.xl), children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (_guide() case final g?) g,
                  if (quickAdd != null) quickAdd,
                  WorkTodayView(
                    tasks: _tasks,
                    onOpenTask: (t) => _openTaskId(t.id),
                    onAccept: _acceptTask,
                    onStart: _startTask,
                    onProgress: _progressTask,
                    onComplete: _completeTask,
                    canAct: _viewer.isParticipant,
                  ),
                ]),
              ),
            ),
          ]),
        );
      case WorkView.overview:
        return RefreshIndicator(
          onRefresh: _refreshAll,
          child: ListView(padding: EdgeInsets.fromLTRB(pad, SboxSpace.sm, pad, pad + SboxSpace.xl), children: [
            if (_guide() case final g?) g,
            WorkOverviewView(
              insights: _insights,
              tasks: _tasks,
              projects: _projects,
              workload: _workload,
              isManager: _viewer.isManager,
              onlyMine: _scope == _kMine,
              selectedProject: p,
              onOpenTask: (t) => _openTaskId(t.id),
              onOpenProject: (x) => _setScope(x.id),
            ),
            // Chất lượng / khoán đặt sau các chỉ số chính — trước đây đứng đầu trang, lặp lại «Quá hạn»,
            // «Đúng hạn», «Thời gian xử lý» với hàng KPI ngay bên dưới (hai số khác nhau vì khác kỳ).
            if (_viewer.isManager && _dash != null) ...[
              const SizedBox(height: SboxSpace.lg),
              WorkDashboardCard(data: _dash!, onOpenPieceRates: _openPieceRates),
            ],
          ]),
        );
      case WorkView.board:
        return WorkBoardView(
          columns: _columns(),
          showProject: p == null,
          onOpenTask: (t) => _openTaskId(t.id),
          onMove: _move,
          onAdd: _viewer.isManager ? (c) => _createTask(stageKey: c.id.startsWith('status_') ? null : c.id) : null,
        );
      case WorkView.list:
        return RefreshIndicator(
          onRefresh: _refreshAll,
          child: ListView(padding: EdgeInsets.fromLTRB(pad, SboxSpace.sm, pad, pad + SboxSpace.xl), children: [
            if (quickAdd != null) quickAdd,
            WorkListView(tasks: _tasks, stages: p?.stages ?? const [], showProject: p == null, onOpenTask: (t) => _openTaskId(t.id)),
          ]),
        );
      case WorkView.timeline:
        return WorkGanttView(items: _timeline, stages: p?.stages ?? const [], onOpen: _openTaskId);
      case WorkView.people:
        return RefreshIndicator(
          onRefresh: _refreshAll,
          child: ListView(padding: EdgeInsets.fromLTRB(pad, SboxSpace.sm, pad, pad + SboxSpace.xl), children: [
            WorkWorkloadView(rows: _workload),
          ]),
        );
    }
  }

  Widget _welcome() {
    return ListView(padding: const EdgeInsets.all(SboxSpace.xl), children: [
      SboxEmptyState(
        icon: Icons.rocket_launch_outlined,
        title: 'Bắt đầu quản lý công việc',
        message: 'Giao việc nhanh ở ô dưới, hoặc tạo việc có đủ khách hàng, checklist, biểu mẫu.',
        action: Wrap(spacing: SboxSpace.sm, runSpacing: SboxSpace.sm, alignment: WrapAlignment.center, children: [
          SboxButton(label: 'Giao việc theo mẫu', icon: Icons.send_rounded, onPressed: () => _createTask()),
          SboxButton.secondary(label: 'Mẫu việc theo ngành', icon: Icons.category_outlined, onPressed: () => _openPacks()),
        ]),
      ),
    ]);
  }
}
