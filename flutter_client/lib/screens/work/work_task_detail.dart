import 'dart:convert';

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../models/task.dart';
import '../../models/task_v2.dart';
import '../../services/api_service.dart';
import '../../utils/store_file.dart';
import '../../services/work_api.dart';
import '../../widgets/sbox/sbox_ui.dart';
import 'work_common.dart';
import 'work_field_sections.dart';
import '../../theme/sbox_tokens.dart';

/// Ai đang xem: để quyết định nút hành động.
class WorkViewer {
  const WorkViewer({required this.isManager, this.employeeId});
  final bool isManager;
  final String? employeeId;

  bool isParticipant(WorkTask t) =>
      employeeId != null &&
      (t.assigneeId == employeeId || (t.assignees ?? const []).any((a) => a.employeeId == employeeId));
}

/// Mở chi tiết việc: máy tính → khung bên phải; điện thoại → trang riêng.
/// Trả về true nếu việc đã thay đổi (để màn gọi tải lại).
Future<bool> showWorkTaskDetail(
  BuildContext context, {
  required String taskId,
  required WorkViewer viewer,
  Future<void> Function(WorkTask task)? onEdit,
}) async {
  final page = WorkTaskDetailPage(taskId: taskId, viewer: viewer, onEdit: onEdit);
  if (MediaQuery.sizeOf(context).width < SboxBreakpoints.tablet) {
    final r = await Navigator.of(context).push<bool>(MaterialPageRoute(builder: (_) => page));
    return r == true;
  }
  final r = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'close',
    barrierColor: Colors.black26,
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, _, __) => Align(
      alignment: Alignment.centerRight,
      child: Material(
        elevation: 12,
        child: SizedBox(width: 560, height: double.infinity, child: page),
      ),
    ),
    transitionBuilder: (ctx, anim, _, child) => SlideTransition(
      position: Tween(begin: const Offset(0.15, 0), end: Offset.zero).animate(CurvedAnimation(parent: anim, curve: Curves.easeOut)),
      child: FadeTransition(opacity: anim, child: child),
    ),
  );
  return r == true;
}

class WorkTaskDetailPage extends StatefulWidget {
  const WorkTaskDetailPage({super.key, required this.taskId, required this.viewer, this.onEdit});
  final String taskId;
  final WorkViewer viewer;
  final Future<void> Function(WorkTask task)? onEdit;

  @override
  State<WorkTaskDetailPage> createState() => _WorkTaskDetailPageState();
}

class _WorkTaskDetailPageState extends State<WorkTaskDetailPage> {
  final _api = ApiService();
  final _commentCtrl = TextEditingController();
  WorkTask? _task;
  List<TaskStageV2> _stages = const [];
  List<TaskHistory> _history = const [];
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _busyItem;
  final List<String> _commentPhotos = [];
  bool _showHistory = false;
  TaskWorkspaceV2 _ws = TaskWorkspaceV2.empty();
  int _rev = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await _api.getTaskById(widget.taskId);
    if (!mounted) return;
    if (r['isSuccess'] != true || r['data'] is! Map) {
      setState(() => _loading = false);
      return;
    }
    final t = WorkTask.fromJson(Map<String, dynamic>.from(r['data'] as Map));
    var stages = <TaskStageV2>[];
    if (t.projectId != null) {
      final p = await _api.getTaskProject(t.projectId!);
      if (p['isSuccess'] == true && p['data'] is Map) {
        stages = TaskProjectV2.fromJson(Map<String, dynamic>.from(p['data'] as Map)).stages;
      }
    }
    final h = await _api.getTaskHistory(t.id);
    final ws = await WorkApi().workspace();
    if (!mounted) return;
    setState(() {
      if (ws['isSuccess'] == true && ws['data'] is Map) {
        _ws = TaskWorkspaceV2.fromJson(Map<String, dynamic>.from(ws['data'] as Map));
      }
      _rev++;
      _task = t;
      _stages = stages;
      _history = h['isSuccess'] == true && h['data'] is List
          ? (h['data'] as List).whereType<Map>().map((e) => TaskHistory.fromJson(Map<String, dynamic>.from(e))).toList()
          : const [];
      _loading = false;
    });
  }

  void _applyResult(Map<String, dynamic> r, {String? ok}) {
    if (!mounted) return;
    if (r['isSuccess'] == true) {
      _changed = true;
      if (r['data'] is Map) {
        setState(() => _task = WorkTask.fromJson(Map<String, dynamic>.from(r['data'] as Map)));
      }
      if (ok != null) workToast(context, ok);
      _load();
    } else {
      workToast(context, '${r['message'] ?? 'Chưa lưu được. Kiểm tra kết nối rồi thử lại.'}', error: true);
    }
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() call, {String? ok}) async {
    setState(() => _busy = true);
    final r = await call();
    if (!mounted) return;
    setState(() => _busy = false);
    _applyResult(r, ok: ok);
  }

  // ─── Hành động trạng thái ─────────────────────────────────────

  Future<void> _complete() async {
    final t = _task!;
    final open = t.checklistItems.where((i) => !i.done).length;
    if (open > 0) {
      final go = await SboxDialogs.confirm(
        context,
        title: 'Còn $open mục checklist chưa xong',
        message: 'Vẫn báo hoàn thành công việc này?',
        confirmLabel: 'Vẫn hoàn thành',
      );
      if (!go) return;
    } else if (t.status != WorkTaskStatus.inReview) {
      // Một chạm là lên 100% — người làm xác nhận trước; quản lý duyệt việc đang chờ thì không cần hỏi lại.
      final go = await SboxDialogs.confirm(
        context,
        title: 'Báo hoàn thành công việc này?',
        message: t.title,
        confirmLabel: 'Báo hoàn thành',
      );
      if (!go) return;
    }
    await _run(() => _api.updateTaskStatus(t.id, {'status': WorkTaskStatus.completed.index}), ok: 'Đã hoàn thành');
  }

  Future<void> _reject() async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Từ chối nhận việc')),
        content: TextField(controller: ctrl, autofocus: true, decoration: InputDecoration(labelText: tr('Lý do'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: Text(tr('Từ chối'))),
        ],
      ),
    );
    if (reason == null || reason.isEmpty) return;
    await _run(() => _api.rejectTask(_task!.id, reason), ok: 'Đã từ chối');
  }

  Future<void> _setProgress() async {
    var v = _task!.progress.toDouble();
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(tr('Cập nhật tiến độ')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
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
    await _run(() => _api.updateTaskProgress(_task!.id, {'progress': picked}), ok: 'Đã cập nhật tiến độ');
  }

  Future<void> _moveStage(TaskStageV2 s) async {
    if (_task!.stageKey == s.key) return;
    await _run(() => _api.moveTaskStage(_task!.id, s.key), ok: 'Đã chuyển sang «${s.name}»');
  }

  // ─── Checklist ─────────────────────────────────────────────────

  Future<void> _toggleItem(TaskChecklistItemV2 item, bool done) async {
    String? photo;
    if (done && item.requirePhoto && (item.photoUrl == null || item.photoUrl!.isEmpty)) {
      photo = (await workUploadPhoto(context, _task!.id, category: 'checklist', checklistItemId: item.id, caption: item.text))?.url;
      if (photo == null) return;
    }
    setState(() => _busyItem = item.id);
    final r = await _api.toggleTaskChecklistItem(_task!.id, item.id, done: done, photoUrl: photo);
    if (!mounted) return;
    setState(() => _busyItem = null);
    _applyResult(r);
  }

  Future<void> _attachItemPhoto(TaskChecklistItemV2 item) async {
    final photo = (await workUploadPhoto(context, _task!.id, category: 'checklist', checklistItemId: item.id, caption: item.text))?.url;
    if (photo == null || !mounted) return;
    setState(() => _busyItem = item.id);
    final r = await _api.toggleTaskChecklistItem(_task!.id, item.id, done: item.done, photoUrl: photo);
    if (!mounted) return;
    setState(() => _busyItem = null);
    _applyResult(r, ok: 'Đã thêm ảnh');
  }

  // ─── Bình luận ─────────────────────────────────────────────────

  Future<void> _sendComment() async {
    final text = _commentCtrl.text.trim();
    if (text.isEmpty && _commentPhotos.isEmpty) return;
    await _run(() => _api.addTaskComment(_task!.id, {
          'content': text.isEmpty ? tr('Ảnh cập nhật') : text,
          'commentType': _commentPhotos.isEmpty ? 0 : 1,
          if (_commentPhotos.isNotEmpty) 'imageUrls': jsonEncode(_commentPhotos),
          if (_commentPhotos.isNotEmpty) 'progressSnapshot': _task!.progress,
        }));
    _commentCtrl.clear();
    setState(() => _commentPhotos.clear());
  }

  Future<void> _addCommentPhoto() async {
    final url = (await workUploadPhoto(context, _task!.id, category: 'comment'))?.url;
    if (url != null && mounted) setState(() => _commentPhotos.add(url));
  }

  // ─── Giao diện ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final t = _task;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_changed);
      },
      child: Scaffold(
        backgroundColor: SboxColors.page,
        appBar: AppBar(
          backgroundColor: SboxColors.appBarBg(SboxColors.surface),
          surfaceTintColor: Colors.transparent,
          leading: IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.of(context).pop(_changed)),
          title: Text(t?.taskCode ?? tr('Công việc'), style: SboxType.titleSmStyle(SboxColors.textSecondary)),
          actions: [
            if (t != null && widget.onEdit != null && widget.viewer.isManager)
              IconButton(
                tooltip: tr('Sửa'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () async {
                  await widget.onEdit!(t);
                  _changed = true;
                  _load();
                },
              ),
          ],
        ),
        bottomNavigationBar: t == null || _loading ? null : _bottomBar(t),
        body: _loading
            ? const SboxLoading()
            : t == null
                ? const SboxEmptyState(title: 'Không tải được công việc', message: 'Có thể việc đã bị xóa hoặc bạn không có quyền xem.')
                : Column(children: [
                    if (_busy) const LinearProgressIndicator(minHeight: 2),
                    Expanded(
                      child: ListView(padding: const EdgeInsets.all(SboxSpace.lg), children: [
                        _header(t),
                        if (_bottomBar(t) == null) ...[const SizedBox(height: SboxSpace.md), _actions(t)],
                        // Việc nhân viên phải làm lên trước (checklist, biểu mẫu, ảnh) — trước đây nằm giữa trang,
                        // sau giai đoạn / thông tin / khách hàng / check-in, phải cuộn mới thấy.
                        const SizedBox(height: SboxSpace.lg),
                        _checklist(t),
                        if (TaskFormFieldV2.parse(t.formSchema).isNotEmpty) ...[
                          const SizedBox(height: SboxSpace.lg),
                          WorkFormCard(
                            key: ValueKey('form-${t.id}-$_rev'),
                            task: t,
                            canEdit: t.isOpen && (widget.viewer.isManager || widget.viewer.isParticipant(t)),
                            onChanged: () {
                              _changed = true;
                              _load();
                            },
                          ),
                        ],
                        const SizedBox(height: SboxSpace.lg),
                        WorkMediaCard(
                          key: ValueKey('media-${t.id}-$_rev'),
                          task: t,
                          canAct: widget.viewer.isManager || widget.viewer.isParticipant(t),
                          storageLabel: _ws.photoStorage == 'gdrive' && _ws.driveConnected ? 'Google Drive' : 'máy chủ SBOX',
                        ),
                        if ((t.description ?? '').trim().isNotEmpty) ...[
                          const SizedBox(height: SboxSpace.lg),
                          SboxCard(title: 'Mô tả', child: SelectableText(t.description!, style: SboxType.bodyStyle())),
                        ],
                        const SizedBox(height: SboxSpace.lg),
                        _info(t),
                        const SizedBox(height: SboxSpace.lg),
                        WorkCustomerCard(task: t),
                        const SizedBox(height: SboxSpace.lg),
                        WorkFieldCard(
                          key: ValueKey('field-${t.id}-$_rev'),
                          task: t,
                          canAct: widget.viewer.isManager || widget.viewer.isParticipant(t),
                          onChanged: () {
                            _changed = true;
                            _load();
                          },
                        ),
                        if (_stages.isNotEmpty) ...[const SizedBox(height: SboxSpace.lg), _stageStepper(t)],
                        const SizedBox(height: SboxSpace.lg),
                        _comments(t),
                        const SizedBox(height: SboxSpace.lg),
                        _historyCard(),
                        const SizedBox(height: SboxSpace.xxl),
                      ]),
                    ),
                  ]),
      ),
    );
  }

  Widget _header(WorkTask t) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (t.projectName != null)
        Row(children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(color: hexColor(t.projectColor), shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Flexible(child: Text(t.projectName!, style: SboxType.smallStyle(), overflow: TextOverflow.ellipsis)),
        ]),
      const SizedBox(height: 4),
      Text(t.title, style: SboxType.titleStyle()),
      const SizedBox(height: SboxSpace.sm),
      Wrap(spacing: 6, runSpacing: 6, children: [
        SboxStatusChip(label: getTaskStatusLabel(t.status), tone: workStatusTone(t.status), dot: true),
        SboxStatusChip(label: workPriorityLabel(t.priority), tone: workPriorityTone(t.priority), icon: Icons.flag_outlined),
        SboxStatusChip(label: getTaskTypeLabel(t.taskType), icon: workTypeIcon(t.taskType)),
        if (t.overdueNow) SboxStatusChip(label: workDueLabel(t).text, tone: SboxTone.danger, icon: Icons.schedule_rounded),
        if ((t.pieceRate ?? 0) > 0)
          SboxStatusChip(
            label: 'Khoán ${SboxFmt.number(t.pieceRate)} đ${t.pieceRatePaid ? ' · đã cộng lương' : ''}',
            tone: t.pieceRatePaid ? SboxTone.success : SboxTone.brand,
            icon: Icons.payments_outlined,
          ),
        if (t.reworkCount > 0) SboxStatusChip(label: 'Làm lại ${t.reworkCount} lần', tone: SboxTone.warning, icon: Icons.replay_rounded),
        if (t.requireCheckIn) const SboxStatusChip(label: 'Cần check-in', icon: Icons.my_location_rounded),
      ]),
      const SizedBox(height: SboxSpace.md),
      Row(children: [
        Expanded(child: WorkProgressBar(value: t.progress, height: 8, showLabel: true)),
        if (t.progressMode == TaskProgressMode.manual && t.isOpen && (widget.viewer.isManager || widget.viewer.isParticipant(t)))
          TextButton(onPressed: _busy ? null : _setProgress, child: Text(tr('Cập nhật %'))),
      ]),
      Text(
        tr(switch (t.progressMode) {
          TaskProgressMode.checklist => 'Tiến độ tự tính theo checklist',
          TaskProgressMode.subTasks => 'Tiến độ tự tính theo việc con',
          TaskProgressMode.manual => 'Tiến độ do người làm cập nhật',
        }),
        style: SboxType.captionStyle(),
      ),
    ]);
  }

  Widget _actions(WorkTask t) {
    final buttons = _actionButtons(t);
    if (buttons.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: SboxSpace.sm, runSpacing: SboxSpace.sm, children: buttons);
  }

  /// Điện thoại: nút thao tác cố định ở đáy — luôn bấm được «Báo xong» khi đang tick checklist bên dưới.
  /// 2 nút đầu chia đều bề ngang, còn lại vào menu «⋯» (trước đây cuộn ngang, nút thứ 3 bị cắt mép).
  Widget? _bottomBar(WorkTask t) {
    if (MediaQuery.sizeOf(context).width >= SboxBreakpoints.tablet) return null;
    final acts = _acts(t);
    if (acts.isEmpty) return null;
    final shown = acts.take(2).toList();
    final more = acts.skip(2).toList();
    return Container(
      decoration: const BoxDecoration(
        color: SboxColors.surface,
        border: Border(top: BorderSide(color: SboxColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: SboxSpace.md, vertical: SboxSpace.sm),
          child: Row(children: [
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) const SizedBox(width: SboxSpace.sm),
              Expanded(flex: i == 0 ? 3 : 2, child: _actButton(shown[i], expand: true)),
            ],
            if (more.isNotEmpty) ...[
              const SizedBox(width: 4),
              PopupMenuButton<int>(
                tooltip: tr('Thao tác khác'),
                icon: const Icon(Icons.more_horiz_rounded),
                onSelected: (i) => more[i].onPressed?.call(),
                itemBuilder: (_) => [
                  for (var i = 0; i < more.length; i++)
                    PopupMenuItem(
                      value: i,
                      enabled: more[i].onPressed != null,
                      child: ListTile(dense: true, leading: Icon(more[i].icon), title: Text(tr(more[i].label))),
                    ),
                ],
              ),
            ],
          ]),
        ),
      ),
    );
  }

  List<Widget> _actionButtons(WorkTask t) => [for (final a in _acts(t)) _actButton(a)];

  Widget _actButton(_Act a, {bool expand = false}) {
    final b = switch (a.kind) {
      _ActKind.primary => SboxButton(label: a.label, icon: a.icon, onPressed: a.onPressed),
      _ActKind.pay => SboxButton.pay(label: a.label, icon: a.icon, expand: false, onPressed: a.onPressed),
      _ActKind.secondary => SboxButton.secondary(label: a.label, icon: a.icon, onPressed: a.onPressed),
      _ActKind.ghost => SboxButton.ghost(label: a.label, icon: a.icon, onPressed: a.onPressed),
    };
    return expand ? SizedBox(width: double.infinity, child: FittedBox(fit: BoxFit.scaleDown, child: b)) : b;
  }

  /// Thao tác theo trạng thái việc và vai trò người xem — thứ tự = mức quan trọng (nút chính trước).
  List<_Act> _acts(WorkTask t) {
    final mine = widget.viewer.isParticipant(t);
    final canAct = mine || widget.viewer.isManager;
    VoidCallback? run(VoidCallback f) => _busy ? null : f;
    void status(WorkTaskStatus s, [String? ok]) => _run(() => _api.updateTaskStatus(t.id, {'status': s.index}), ok: ok);
    final acts = <_Act>[];
    if (t.status == WorkTaskStatus.assigned && mine) {
      acts.add(_Act(_ActKind.primary, 'Nhận việc và bắt đầu', Icons.play_arrow_rounded,
          run(() => _run(() => _api.acceptTask(t.id, startImmediately: true), ok: 'Đã nhận việc'))));
      acts.add(_Act(_ActKind.secondary, 'Từ chối', Icons.block_rounded, run(_reject)));
    } else if (canAct && (t.status == WorkTaskStatus.todo || t.status == WorkTaskStatus.onHold)) {
      acts.add(_Act(_ActKind.primary, 'Bắt đầu làm', Icons.play_arrow_rounded,
          run(() => status(WorkTaskStatus.inProgress, 'Đã bắt đầu'))));
    }
    if (canAct && t.status == WorkTaskStatus.inProgress) {
      acts.add(_Act(_ActKind.pay, 'Báo hoàn thành', Icons.check_rounded, run(_complete)));
      if (!widget.viewer.isManager) {
        acts.add(_Act(_ActKind.secondary, 'Gửi duyệt', Icons.rate_review_outlined,
            run(() => status(WorkTaskStatus.inReview, 'Đã gửi duyệt'))));
      }
      acts.add(_Act(_ActKind.ghost, 'Tạm hoãn', Icons.pause_rounded, run(() => status(WorkTaskStatus.onHold))));
    }
    if (widget.viewer.isManager && t.status == WorkTaskStatus.inReview) {
      acts.add(_Act(_ActKind.pay, 'Duyệt hoàn thành', Icons.verified_outlined, run(_complete)));
      acts.add(_Act(_ActKind.secondary, 'Yêu cầu làm lại', Icons.replay_rounded,
          run(() => status(WorkTaskStatus.inProgress, 'Đã trả lại'))));
    }
    if (canAct && t.status == WorkTaskStatus.completed) {
      acts.add(_Act(_ActKind.secondary, 'Mở lại', Icons.undo_rounded, run(() => status(WorkTaskStatus.inProgress, 'Đã mở lại'))));
    }
    if (t.status == WorkTaskStatus.completed || t.status == WorkTaskStatus.inReview) {
      acts.add(_Act(_ActKind.secondary, 'Phiếu hoàn thành', Icons.picture_as_pdf_outlined,
          run(() => workShareReportPdf(context, t))));
    }
    if (widget.viewer.isManager && t.status == WorkTaskStatus.completed) {
      acts.add(_Act(_ActKind.ghost, 'Đánh giá', Icons.star_outline_rounded, run(() async {
        if (await workEvaluate(context, t)) _changed = true;
      })));
    }
    if (widget.viewer.isManager && t.isOpen && t.assigneeId != null) {
      acts.add(_Act(_ActKind.ghost, 'Nhắc việc', Icons.notifications_active_outlined, run(() => workRemind(context, t))));
    }
    return acts;
  }

  Widget _stageStepper(WorkTask t) {
    final idx = _stages.indexWhere((s) => s.key == t.stageKey);
    final canMove = widget.viewer.isManager || widget.viewer.isParticipant(t);
    return SboxCard(
      title: 'Giai đoạn',
      subtitle: canMove ? 'Chạm để chuyển giai đoạn' : null,
      // Bước đánh số thay cho mũi tên «›»: khi xuống dòng, mũi tên treo ở cuối dòng trông lộn xộn.
      child: Wrap(
        spacing: 6,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (var i = 0; i < _stages.length; i++)
            InkWell(
              borderRadius: SboxRadius.pillAll,
              onTap: canMove && !_busy ? () => _moveStage(_stages[i]) : null,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: i == idx ? _stages[i].colorValue : (i < idx ? _stages[i].colorValue.withValues(alpha: 0.12) : SboxColors.surface),
                  borderRadius: SboxRadius.pillAll,
                  border: Border.all(color: i <= idx ? _stages[i].colorValue : SboxColors.border),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (i < idx)
                    Icon(Icons.check_rounded, size: 14, color: _stages[i].colorValue)
                  else
                    Text('${i + 1}.',
                        style: SboxType.captionStyle(i == idx ? Colors.white : SboxColors.textMuted).copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(width: 4),
                  Text(trLabel(_stages[i].name),
                      style: SboxType.captionStyle(i == idx ? Colors.white : (i < idx ? _stages[i].colorValue : SboxColors.textSecondary))
                          .copyWith(fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
        ],
      ),
    );
  }

  Widget _info(WorkTask t) {
    Widget row(IconData icon, String label, String value) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 18, color: SboxColors.slate400),
            const SizedBox(width: SboxSpace.sm),
            SizedBox(width: 110, child: Text(tr(label), style: SboxType.smallStyle(SboxColors.textMuted))),
            Expanded(child: Text(value, style: SboxType.smallStyle(SboxColors.text))),
          ]),
        );
    return SboxCard(
      child: Column(children: [
        row(Icons.people_outline, 'Người làm', t.peopleNames.isEmpty ? tr('Chưa giao') : t.peopleNames.join(', ')),
        row(Icons.event_outlined, 'Hạn chót', '${workDate(t.dueDate, withTime: true)}  ·  ${tr(workDueLabel(t).text)}'),
        if (t.startDate != null) row(Icons.play_circle_outline, 'Bắt đầu', workDate(t.startDate, withTime: true)),
        if (t.estimatedHours != null) row(Icons.timer_outlined, 'Ước tính', tr('${SboxFmt.number(t.estimatedHours)} giờ')),
        if ((t.location ?? '').isNotEmpty) row(Icons.place_outlined, 'Địa điểm', t.location!),
        if ((t.assignedByName ?? '').isNotEmpty) row(Icons.person_pin_outlined, 'Giao bởi', t.assignedByName!),
      ]),
    );
  }

  /// Bề rộng giải mã ảnh thumbnail (x2 để BoxFit.cover vẫn nét với ảnh ngang).
  int _thumbCacheWidth(double logicalWidth) =>
      (logicalWidth * MediaQuery.devicePixelRatioOf(context) * 2).round();

  Widget _checklist(WorkTask t) {
    final items = t.checklistItems;
    final canTick = t.isOpen && (widget.viewer.isManager || widget.viewer.isParticipant(t));
    final done = items.where((i) => i.done).length;
    return SboxCard(
      title: 'Checklist',
      subtitle: items.isEmpty ? 'Chưa có mục nào' : '$done/${items.length} mục · ${items.where((i) => i.requirePhoto).length} mục cần ảnh',
      child: items.isEmpty
          ? Text(tr('Quản lý có thể thêm checklist khi sửa công việc.'), style: SboxType.smallStyle(SboxColors.textMuted))
          : Column(children: [
              for (final it in items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                      width: 36,
                      height: 36,
                      child: _busyItem == it.id
                          ? const Padding(padding: EdgeInsets.all(9), child: CircularProgressIndicator(strokeWidth: 2))
                          : Checkbox(
                              value: it.done,
                              onChanged: canTick && _busyItem == null ? (v) => _toggleItem(it, v == true) : null,
                            ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(it.text,
                              style: SboxType.bodyStyle(it.done ? SboxColors.textMuted : SboxColors.text)
                                  .copyWith(decoration: it.done ? TextDecoration.lineThrough : null)),
                          if (it.requirePhoto && !it.done && (it.photoUrl ?? '').isEmpty)
                            Text(tr('Cần chụp ảnh khi hoàn thành'), style: SboxType.captionStyle(SboxColors.warningText)),
                          if (it.done && it.doneBy != null)
                            Text('${it.doneBy} · ${workDate(it.doneAt, withTime: true)}', style: SboxType.captionStyle()),
                          if ((it.photoUrl ?? '').isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: GestureDetector(
                                onTap: () => _openPhoto(it.photoUrl!),
                                child: ClipRRect(
                                  borderRadius: SboxRadius.smAll,
                                  child: storeImage(it.photoUrl!,
                                      width: 96, height: 72, cacheWidth: _thumbCacheWidth(96), fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Container(
                                          width: 96, height: 72, color: SboxColors.slate100, child: const Icon(Icons.broken_image_outlined))),
                                ),
                              ),
                            ),
                        ]),
                      ),
                    ),
                    if (canTick)
                      IconButton(
                        tooltip: tr('Chụp / thêm ảnh'),
                        icon: Icon(Icons.photo_camera_outlined, color: it.requirePhoto ? SboxColors.warning : SboxColors.slate400, size: 20),
                        onPressed: _busyItem == null ? () => _attachItemPhoto(it) : null,
                      ),
                  ]),
                ),
            ]),
    );
  }

  void _openPhoto(String url) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: InteractiveViewer(child: storeImage(url, fit: BoxFit.contain)),
      ),
    );
  }

  Widget _comments(WorkTask t) {
    final comments = [...(t.comments ?? const <TaskComment>[])]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    List<String> photos(TaskComment c) {
      try {
        final v = jsonDecode(c.imageUrls ?? '[]');
        return v is List ? v.map((e) => '$e').toList() : const [];
      } catch (_) {
        return const [];
      }
    }

    return SboxCard(
      title: 'Trao đổi',
      subtitle: comments.isEmpty ? 'Chưa có trao đổi' : '${comments.length} tin',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final c in comments)
          Padding(
            padding: const EdgeInsets.only(bottom: SboxSpace.md),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              WorkAvatarStack(names: [c.userName ?? '?'], size: 28, max: 1),
              const SizedBox(width: SboxSpace.sm),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(child: Text(c.userName ?? '—', style: SboxType.smallStyle(SboxColors.text).copyWith(fontWeight: FontWeight.w600))),
                    const SizedBox(width: 6),
                    Text(workDate(c.createdAt, withTime: true), style: SboxType.captionStyle()),
                    if (c.progressSnapshot != null) ...[
                      const SizedBox(width: 6),
                      SboxStatusChip(label: '${c.progressSnapshot}%', tone: SboxTone.brand),
                    ],
                  ]),
                  const SizedBox(height: 2),
                  Text(c.content, style: SboxType.bodyStyle()),
                  if (photos(c).isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Wrap(spacing: 6, runSpacing: 6, children: [
                        for (final u in photos(c))
                          GestureDetector(
                            onTap: () => _openPhoto(u),
                            child: ClipRRect(
                              borderRadius: SboxRadius.smAll,
                              child: storeImage(u, width: 80, height: 60, cacheWidth: _thumbCacheWidth(80), fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Container(width: 80, height: 60, color: SboxColors.slate100)),
                            ),
                          ),
                      ]),
                    ),
                ]),
              ),
            ]),
          ),
        if (_commentPhotos.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(spacing: 6, children: [
              for (final u in _commentPhotos)
                Stack(children: [
                  ClipRRect(borderRadius: SboxRadius.smAll, child: storeImage(u, width: 64, height: 48, cacheWidth: _thumbCacheWidth(64), fit: BoxFit.cover)),
                  Positioned(
                    right: 0,
                    top: 0,
                    child: InkWell(
                      onTap: () => setState(() => _commentPhotos.remove(u)),
                      child: Container(color: Colors.black54, child: const Icon(Icons.close, size: 14, color: Colors.white)),
                    ),
                  ),
                ]),
            ]),
          ),
        Row(children: [
          IconButton(tooltip: tr('Đính kèm ảnh'), onPressed: _busy ? null : _addCommentPhoto, icon: const Icon(Icons.add_a_photo_outlined)),
          Expanded(
            child: TextField(
              controller: _commentCtrl,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendComment(),
              decoration: InputDecoration(hintText: tr('Nhập trao đổi, báo cáo tiến độ…'), isDense: true),
            ),
          ),
          IconButton(tooltip: tr('Gửi'), onPressed: _busy ? null : _sendComment, icon: const Icon(Icons.send_rounded, color: SboxColors.brand600)),
        ]),
      ]),
    );
  }

  Widget _historyCard() {
    if (_history.isEmpty) return const SizedBox.shrink();
    final list = [..._history]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return SboxCard(
      title: 'Lịch sử',
      subtitle: '${list.length} thay đổi',
      trailing: TextButton(
        onPressed: () => setState(() => _showHistory = !_showHistory),
        child: Text(tr(_showHistory ? 'Thu gọn' : 'Xem')),
      ),
      child: !_showHistory
          ? const SizedBox.shrink()
          : Column(children: [
              for (final h in list.take(40))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 92, child: Text(workDate(h.createdAt, withTime: true), style: SboxType.captionStyle())),
                    Expanded(
                      child: Text(
                        [
                          h.userName,
                          tr(h.description ?? _historyText(h)),
                        ].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
                        style: SboxType.smallStyle(),
                      ),
                    ),
                  ]),
                ),
            ]),
    );
  }

  String _historyText(TaskHistory h) {
    final label = switch (h.changeType) {
      'StatusChanged' => 'Đổi trạng thái',
      'StageChanged' => 'Chuyển giai đoạn',
      'ProgressUpdated' => 'Cập nhật tiến độ',
      'ChecklistUpdated' => 'Checklist',
      'AssigneeChanged' => 'Đổi người làm',
      'Created' => 'Tạo việc',
      'FormUpdated' => 'Cập nhật biểu mẫu',
      'MediaAdded' => 'Thêm ảnh',
      'MediaRemoved' => 'Xoá ảnh',
      'CheckIn' => 'Check-in',
      'CheckOut' => 'Check-out',
      'PieceRate' => 'Khoán',
      _ => h.changeType,
    };
    final change = [h.oldValue, h.newValue].whereType<String>().where((s) => s.isNotEmpty).join(' → ');
    return change.isEmpty ? label : '$label: $change';
  }
}

enum _ActKind { primary, pay, secondary, ghost }

class _Act {
  const _Act(this.kind, this.label, this.icon, this.onPressed);
  final _ActKind kind;
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
}
