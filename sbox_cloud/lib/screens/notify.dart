import 'package:flutter/material.dart';

import '../api.dart';
import '../push.dart';
import '../ui.dart';
import 'notice_rules.dart';

class NotifyScreen extends StatefulWidget {
  const NotifyScreen({super.key});
  @override
  State<NotifyScreen> createState() => _NotifyScreenState();
}

class _NotifyScreenState extends State<NotifyScreen> with WidgetsBindingObserver {
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // Vừa bật hoặc tắt quyền trong Cài đặt điện thoại rồi quay lại.
    if (s == AppLifecycleState.resumed) push.refresh();
  }

  Future<void> _test() async {
    setState(() => _testing = true);
    try {
      final r = await session.post('push/test', const {});
      if (mounted) toast(context, '${r['msg']}');
    } on ApiError catch (e) {
      if (mounted) toast(context, e.message, bad: true);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  static List<(String, String, String)> kinds() => [
        if (session.can('support')) ('support', 'Khách xin hỗ trợ', 'Khách bấm «Hỗ trợ» trên máy POS'),
        if (session.can('alerts')) ('alerts', 'Nghi sao chép máy', 'Một máy gọi về từ nhiều mạng cùng lúc'),
        ('logins', 'Đăng nhập sai nhiều lần', session.can('user') ? 'Tài khoản của bạn và tài khoản bạn quản lý' : 'Có người thử mật khẩu tài khoản của bạn'),
        if (!session.hq) ('keys', 'Khóa kích hoạt', 'Được cấp thêm, sắp hết, đã hết') else if (session.can('dealer')) ('keys', 'Khóa kích hoạt', 'Đại lý dùng hết khóa'),
      ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: push,
        builder: (context, _) {
          final (IconData icon, Color color, String title, String? sub, String btn, VoidCallback tap) = switch (push.state) {
            PushState.on => (Icons.notifications_active_outlined, C.ok, 'Điện thoại này đang nhận thông báo', null, 'Gửi thử', _test),
            PushState.off => (Icons.notifications_none, C.mut, 'Đang đăng ký nhận thông báo', null, 'Thử lại', push.refresh),
            PushState.denied => (Icons.notifications_off_outlined, C.bad, 'Điện thoại đang chặn thông báo', 'Mở Cài đặt và cho phép SBOX CLOUD gửi thông báo.', 'Mở Cài đặt', push.openSettings),
            PushState.noService => (Icons.notifications_off_outlined, C.warn, 'Máy này không có dịch vụ Google', 'Chỉ báo khi app đang mở, không báo được khi app đã đóng.', 'Thử lại', push.refresh),
            PushState.serverOff => (Icons.notifications_paused_outlined, C.warn, 'Máy chủ chưa bật thông báo', 'Hiện chỉ báo khi app đang mở.', 'Thử lại', push.refresh),
            PushState.failed => (Icons.notifications_paused_outlined, C.bad, 'Chưa đăng ký được', 'Kiểm tra mạng rồi thử lại.', 'Thử lại', push.refresh),
          };
          return Screen(
            'Cài đặt thông báo',
            PageList(children: [
              Pane(children: [
                Row(children: [
                  Icon(icon, color: color),
                  const SizedBox(width: 12),
                  Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, height: 1.35))),
                ]),
                if (sub != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(sub, style: const TextStyle(color: C.mut, height: 1.4))),
                const SizedBox(height: 12),
                OutlinedButton(onPressed: _testing ? null : tap, child: Text(btn)),
              ]),
              ListPane(title: 'Báo cho tôi khi', children: [
                for (final k in kinds())
                  SwitchListTile(
                      value: !push.muted.contains(k.$1) && !noticeOff(k.$1),
                      onChanged: noticeOff(k.$1) ? null : (v) => push.mute(k.$1, !v),
                      title: Text(k.$2, style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(noticeOff(k.$1) ? 'Cấp của bạn không nhận loại này' : k.$3, style: const TextStyle(color: C.mut))),
              ]),
              const Padding(padding: EdgeInsets.symmetric(horizontal: 4), child: Text('Chỉ áp dụng cho điện thoại này.', style: TextStyle(color: C.mut, fontSize: 13))),
              if (canRuleNotices) ...[
                const SizedBox(height: 12),
                ListPane(children: [
                  ListTile(
                      leading: const Icon(Icons.rule_outlined, color: C.accInk),
                      title: const Text('Phân quyền thông báo', style: TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(session.hq ? 'Tổng công ty, đại lý, nhân viên nhận loại nào' : 'Nhân viên của đại lý nhận loại nào', style: const TextStyle(color: C.mut)),
                      trailing: const Icon(Icons.chevron_right, color: C.mut),
                      onTap: () => open<void>(context, const NoticeRulesScreen())),
                ]),
              ],
            ]),
          );
        },
      );
}
