import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../widgets/app_responsive_dialog.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/notification_overlay.dart';
import '../system_admin/admin_dialog_submit.dart';

/// Nhân viên trên một dòng KPI mà quản lý muốn liên hệ.
class KpiStaff {
  /// [target] là dòng chỉ tiêu, [employees] là các hồ sơ màn KPI đã tải (không gồm người đã nghỉ việc).
  KpiStaff(Map<String, dynamic> target, List<Map<String, dynamic>> employees, String period)
      : employeeId = '${target['employeeId'] ?? ''}',
        name = '${target['employeeName'] ?? ''}'.trim(),
        kpi = period.toLowerCase().contains('kpi') ? period : 'KPI $period'.trim(),
        rate = NumberFormat('0.#', 'vi_VN').format((target['completionRate'] as num?) ?? 0),
        _profile = employees.where((e) => '${e['id']}' == '${target['employeeId']}').firstOrNull;

  final String employeeId;
  final String name;

  /// «KPI Tháng 12/2026».
  final String kpi;
  final String rate;
  final Map<String, dynamic>? _profile;

  /// null = người xem không có hồ sơ này trong danh sách, '' = hồ sơ chưa ghi số.
  String? get phone {
    final p = _profile;
    return p == null ? null : '${p['phoneNumber'] ?? ''}'.trim();
  }

  bool get hasNoAccount => _profile?['hasAccount'] == false;
}

/// Bốn việc quản lý làm với một nhân viên từ màn KPI: gọi điện, yêu cầu giải trình, mời họp, yêu cầu báo cáo.
/// Ba việc sau gửi thông báo vào app của nhân viên.
class KpiStaffActions {
  const KpiStaffActions(this.context, this.api, this.staff);

  final BuildContext context;
  final ApiService api;
  final KpiStaff staff;

  static const callColor = HrmPageChrome.chipMid;
  static const explainColor = HrmPageChrome.chipLight;
  static const meetingColor = SboxColors.brand500;
  static const reportColor = HrmPageChrome.primaryNavy;

  void call() {
    final phone = staff.phone;
    if (phone == null) {
      appNotification.showWarning(
          title: 'Không có số điện thoại của ${staff.name}',
          message: 'Chưa tải được hồ sơ của người này. Mở lại màn KPI rồi thử lại. Vẫn vậy thì người này đã nghỉ việc, hoặc bạn không được xem hồ sơ của họ.');
      return;
    }
    if (!phone.contains(RegExp(r'\d'))) {
      appNotification.showWarning(
          title: 'Chưa có số điện thoại của ${staff.name}', message: 'Thêm số vào hồ sơ ở màn Nhân viên rồi gọi lại.');
      return;
    }
    showDialog<void>(
      context: context,
      builder: (ctx) => _KpiDialog(
        icon: Icons.phone,
        color: callColor,
        title: 'Gọi điện cho ${staff.name}',
        content: SelectableText(phone,
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
          FilledButton.icon(
            onPressed: () => _dial(ctx, phone),
            icon: const Icon(Icons.phone, size: 16),
            label: Text(tr('Gọi điện')),
            style: FilledButton.styleFrom(backgroundColor: callColor),
          ),
        ],
      ),
    );
  }

  Future<void> _dial(BuildContext ctx, String phone) async {
    // Hồ sơ hay ghi hai số «0912… / 0987…»: gọi số đầu, gộp cả hai thì ra số không có thật.
    final number = phone.split(RegExp('[/,;]')).first.replaceAll(RegExp(r'[^\d+]'), '');
    var opened = false;
    try {
      opened = await launchUrl(Uri(scheme: 'tel', path: number));
    } on PlatformException {
      // Máy không có phần gọi điện.
    }
    if (!opened) {
      appNotification.showError(
          title: 'Máy này không gọi điện được', message: 'Dùng điện thoại bấm số $phone để gọi ${staff.name}.');
    } else if (!kIsWeb && ctx.mounted) {
      // Trình duyệt luôn báo «đã mở» dù máy tính không gọi được: ở web giữ bảng để còn nhìn số mà bấm.
      Navigator.pop(ctx);
    }
  }

  void explain() => _compose(_Request.explain);

  void meeting() => _compose(_Request.meeting);

  /// Báo cáo tiến độ của việc được giao nằm ở màn Công việc, màn KPI không nhận báo cáo: bảng này chỉ chỗ đó cho người mở
  /// được màn Công việc, và dẫn tới việc nhắn nhân viên nộp.
  void report() {
    if (!_maySend()) return;
    final seesTasks = context.read<PermissionProvider>().canView('Task');
    showDialog<void>(
      context: context,
      builder: (ctx) => _KpiDialog(
        icon: Icons.assignment,
        color: reportColor,
        title: 'Báo cáo công việc - ${staff.name}',
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.assignment_outlined, size: 48, color: SboxColors.slate300),
          const SizedBox(height: 12),
          if (seesTasks) ...[
            Text(tr('Việc đã giao thì ${staff.name} báo cáo tiến độ ở màn Công việc.'),
                textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
          ],
          Text(tr('Bấm «Yêu cầu báo cáo» để nhắn ${staff.name} nộp cho bạn qua Zalo, email hoặc bản giấy.'),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: SboxColors.slate600)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              _compose(_Request.report);
            },
            style: FilledButton.styleFrom(backgroundColor: reportColor),
            child: Text(tr('Yêu cầu báo cáo')),
          ),
        ],
      ),
    );
  }

  void _compose(_Request request) {
    if (!_maySend()) return;
    showDialog<void>(
      context: context,
      barrierDismissible: false, // chạm nhầm ra ngoài không mất chữ đã soạn
      builder: (_) => _RequestDialog(request, api, staff),
    );
  }

  bool _maySend() {
    if (context.read<PermissionProvider>().canCreate('Notification')) return true;
    appNotification.showWarning(
        title: 'Bạn chưa được gửi thông báo cho nhân viên',
        message: 'Nhờ chủ cửa hàng mở màn Phân quyền, đánh dấu «Gửi thông báo» ở dòng Thông báo cho chức danh của bạn.');
    return false;
  }
}

enum _Request {
  explain('Yêu cầu giải trình', Icons.description, KpiStaffActions.explainColor, 'Gửi yêu cầu', 'Đã gửi yêu cầu giải trình'),
  meeting('Lên lịch họp', Icons.event, KpiStaffActions.meetingColor, 'Gửi lời mời', 'Đã gửi lời mời họp'),
  report('Yêu cầu báo cáo', Icons.assignment, KpiStaffActions.reportColor, 'Gửi yêu cầu', 'Đã gửi yêu cầu báo cáo');

  const _Request(this.title, this.icon, this.color, this.send, this.sent);
  final String title;
  final IconData icon;
  final Color color;
  final String send;
  final String sent;
}

/// Tài khoản nhận tin của nhân viên; [userId] null thì [problem] nói vì sao không gửi được.
typedef _Account = ({String? userId, String problem});

class _RequestDialog extends StatefulWidget {
  const _RequestDialog(this.request, this.api, this.staff);

  final _Request request;
  final ApiService api;
  final KpiStaff staff;

  @override
  State<_RequestDialog> createState() => _RequestDialogState();
}

class _RequestDialogState extends State<_RequestDialog> {
  final _submit = AdminDialogSubmit();
  final _content = TextEditingController();
  final _note = TextEditingController();
  late Future<_Account> _account;
  late DateTime _meetAt;

  KpiStaff get _staff => widget.staff;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _meetAt = DateTime(now.year, now.month, now.day + 1, 9);
    _account = _findAccount();
    // Người này không nhận được thì nói ngay lúc mở bảng, khỏi soạn xong mới biết.
    _account.then((to) {
      if (mounted && to.userId == null) _submit.fail(to.problem);
    });
  }

  @override
  void dispose() {
    _content.dispose();
    _note.dispose();
    super.dispose();
  }

  /// Dòng KPI chỉ mang mã nhân viên, còn thông báo gửi theo tài khoản.
  Future<_Account> _findAccount() async {
    final res = await widget.api.getNotificationAudience();
    if (res['isSuccess'] != true) return (userId: null, problem: _reason(res));
    final data = res['data'];
    for (final e in data is Map ? data['employees'] as List? ?? const [] : const []) {
      if (e is Map && '${e['employeeId']}' == _staff.employeeId) return (userId: '${e['userId']}', problem: '');
    }
    return (
      userId: null,
      problem: _staff.hasNoAccount
          ? '${_staff.name} chưa có tài khoản đăng nhập nên không nhận được thông báo. Tạo tài khoản cho người này rồi gửi lại, hoặc gọi điện.'
          : '${_staff.name} không nhận được thông báo: tài khoản đang khóa, đã nghỉ việc hoặc thuộc chi nhánh bạn không phụ trách. Gọi điện để báo.',
    );
  }

  static String _reason(Map<String, dynamic> res) {
    final said = '${res['message'] ?? ''}'.trim();
    return said.isEmpty ? 'Chưa gửi được. Kiểm tra kết nối rồi thử lại.' : said;
  }

  /// Tin nhân viên đọc, luôn bằng tiếng Việt. Máy chủ coi «[…]» là chỗ trống quên điền và «{…}» là biến của mẫu.
  /// Lời người gửi soạn đứng đầu: điện thoại chỉ hiện ba dòng, máy chủ còn ghi thêm tên người gửi ở trước.
  ({String title, String body}) get _message {
    String plain(String s) => s.trim().replaceAll(RegExp(r'[\[{]'), '(').replaceAll(RegExp(r'[\]}]'), ')');
    final kpi = plain(_staff.kpi);
    final content = plain(_content.text);
    final note = plain(_note.text);
    // Tiêu đề không ghi «KPI»: app đọc chữ đó để mở màn KPI, mà vai trò Nhân viên thường không được xem màn này nên bấm
    // vào chỉ thấy câu «không có quyền». Không đoán ra màn thì app mở danh sách thông báo, nơi hiện đủ nội dung.
    switch (widget.request) {
      case _Request.explain:
        return (
          title: 'Yêu cầu giải trình',
          body: [
            if (content.isNotEmpty) content,
            'Bạn cần giải trình kết quả $kpi: đạt ${_staff.rate}% chỉ tiêu.',
          ].join('\n'),
        );
      case _Request.meeting:
        final time = DateFormat('HH:mm').format(_meetAt);
        return (
          title: 'Mời họp $time ngày ${DateFormat('dd/MM/yyyy').format(_meetAt)}',
          body: [
            if (content.isNotEmpty) content,
            'Họp về kết quả $kpi lúc $time ${DateFormat('EEEE, dd/MM/yyyy', 'vi').format(_meetAt)}.',
          ].join('\n'),
        );
      case _Request.report:
        return (
          title: 'Yêu cầu nộp báo cáo',
          body: [content, if (note.isNotEmpty) 'Ghi chú: $note'].join('\n'),
        );
    }
  }

  String? _validate() => switch (widget.request) {
        _Request.meeting when !_meetAt.isAfter(DateTime.now()) => 'Giờ họp đã qua. Chọn lại ngày giờ.',
        _Request.report when _content.text.trim().isEmpty => 'Chưa ghi cần báo cáo gì. Nhập nội dung rồi gửi.',
        _ => null,
      };

  Future<Map<String, dynamic>> _send() async {
    final (:title, :body) = _message;
    var to = await _account;
    // Vừa có mạng lại hoặc vừa tạo tài khoản cho nhân viên: hỏi máy chủ lần nữa.
    if (to.userId == null) to = await (_account = _findAccount());
    final res = to.userId == null
        ? <String, dynamic>{'message': to.problem}
        : await widget.api.sendStoreNotification({
            'title': title,
            'body': body,
            'categoryCode': 'task',
            'type': NotificationType.reminder.index,
            'audience': 'users',
            'userIds': [to.userId],
          });
    if (res['isSuccess'] == true) return res;
    final reason = _reason(res);
    // Đã rời bảng bằng nút quay lại của máy lúc đang gửi: không còn bảng để hiện lý do.
    if (!mounted) appNotification.showError(title: 'Không gửi được cho ${_staff.name}', message: reason);
    return {'isSuccess': false, 'message': reason};
  }

  void _sent(Map<String, dynamic> res) {
    final d = res['data'] is Map ? res['data'] as Map : const {};
    final name = _staff.name;
    final quiet = switch (d) {
      {'skipped': final num n} when n > 0 =>
        '$name đang tắt loại thông báo này nên chỉ thấy khi mở mục Thông báo. Việc gấp thì gọi điện.',
      {'withApp': 0} =>
        'Chưa có điện thoại nào của $name nhận thông báo SBOX, nên phải mở app hoặc web mới thấy. Việc gấp thì gọi điện.',
      {'pushSent': false} =>
        'Gói dịch vụ chưa bật đẩy thông báo nên $name chỉ thấy khi mở app. Việc gấp thì gọi điện.',
      _ => null,
    };
    if (quiet == null) {
      appNotification.showSuccess(title: widget.request.sent, message: 'Đã đẩy thông báo tới điện thoại của $name.');
    } else {
      appNotification.showWarning(title: 'Đã gửi nhưng điện thoại không báo', message: quiet);
    }
  }

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final d = await showDatePicker(
      context: context,
      initialDate: _meetAt.isBefore(today) ? today : _meetAt,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (d != null && mounted) setState(() => _meetAt = DateTime(d.year, d.month, d.day, _meetAt.hour, _meetAt.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_meetAt));
    if (t != null && mounted) {
      setState(() => _meetAt = DateTime(_meetAt.year, _meetAt.month, _meetAt.day, t.hour, t.minute));
    }
  }

  InputDecoration _box(String label, {String? hint, IconData? icon}) => InputDecoration(
        labelText: tr(label),
        hintText: trN(hint),
        hintMaxLines: 3,
        alignLabelWithHint: true,
        suffixIcon: icon == null ? null : Icon(icon, size: 20),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        isDense: true,
      );

  Widget _text(TextEditingController c, String label, {String? hint, int max = 1000, int lines = 3}) => TextField(
        controller: c,
        minLines: lines,
        maxLines: lines + 3,
        inputFormatters: [LengthLimitingTextInputFormatter(max)], // máy chủ nhận tối đa 2.000 ký tự cả tin
        decoration: _box(label, hint: hint),
      );

  Widget _picked(String label, IconData icon, String value, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: InputDecorator(decoration: _box(label, icon: icon), child: Text(value)),
      );

  List<Widget> _fields() => switch (widget.request) {
        _Request.explain => [
            _text(_content, 'Nội dung yêu cầu (tùy chọn)', hint: 'VD: Nêu lý do chưa đạt và cách bù trong tuần tới'),
          ],
        _Request.meeting => [
            _picked('Ngày họp', Icons.calendar_today, trDate('EEEE, dd/MM/yyyy', _meetAt), _pickDate),
            _picked('Giờ họp', Icons.schedule, DateFormat('HH:mm').format(_meetAt), _pickTime),
            _text(_content, 'Nơi họp, nội dung (tùy chọn)', hint: 'VD: Phòng họp tầng 2, mang theo danh sách khách'),
          ],
        _Request.report => [
            _text(_content, 'Nội dung yêu cầu *', hint: 'VD: Doanh số và khách mới trong tuần, nộp qua Zalo trước 17:00 thứ Sáu'),
            _text(_note, 'Ghi chú (tùy chọn)', max: 300, lines: 1),
            Text(tr('Ghi rõ nộp qua đâu và hạn nộp.'),
                style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
          ],
      };

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    return _KpiDialog(
      icon: request.icon,
      color: request.color,
      title: request.title,
      content: _submit.content(Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: SboxColors.slate100, borderRadius: BorderRadius.circular(10)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.person_outline, size: 20, color: SboxColors.slate500),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(trName(_staff.name), style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(tr('${_staff.kpi}: đạt ${_staff.rate}%'),
                      style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
                ]),
              ),
            ]),
          ),
          for (final field in _fields()) ...[const SizedBox(height: 14), field],
        ],
      )),
      actions: [
        _submit.cancelButton(context),
        _submit.saveButton(
          context,
          label: request.send,
          validate: _validate,
          call: _send,
          onSaved: _sent,
          style: FilledButton.styleFrom(backgroundColor: request.color),
        ),
      ],
    );
  }
}

class _KpiDialog extends StatelessWidget {
  const _KpiDialog({
    required this.icon,
    required this.color,
    required this.title,
    required this.content,
    required this.actions,
  });

  final IconData icon;
  final Color color;
  final String title;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => ScrollableAlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 8),
          Expanded(child: Text(tr(title), style: const TextStyle(fontSize: 16))),
        ]),
        maxContentWidth: 420,
        content: SizedBox(width: 420, child: content),
        actions: actions,
      );
}
