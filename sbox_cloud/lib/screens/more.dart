import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'accounts.dart';
import 'notice_rules.dart';
import 'notices.dart';
import 'notify.dart';
import 'system.dart';

class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: session,
        builder: (context, _) {
          Widget item(IconData i, String t, String sub, Widget to, {int n = 0}) => ListTile(
              leading: Icon(i, color: C.accInk), title: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)), subtitle: Text(sub, style: const TextStyle(color: C.mut)),
              trailing: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [if (n > 0) Badge(label: Text('$n'), backgroundColor: C.bad), const Icon(Icons.chevron_right, color: C.mut)]),
              onTap: () => open<void>(context, to));
          final me = session.me;
          return Screen(
            'Thêm',
            PageList(children: [
              ListPane(children: [item(Icons.account_circle_outlined, '${me?['user'] ?? session.lastUser}', [me?['role_label'], me?['dealer']].whereType<String>().where((s) => s.isNotEmpty).join(' · '), const UserScreen(''))]),
              ListPane(children: [
                item(Icons.confirmation_number_outlined, 'Khóa kích hoạt', session.hq ? 'Tổng công ty, đại lý, nhân viên' : 'Còn lại, đã dùng, cấp phát', const KeysScreen()),
                if (session.can('dealer')) item(Icons.storefront_outlined, 'Đại lý', 'Thêm đại lý, cấp khóa', const DealersScreen()),
                if (session.can('user')) item(Icons.people_outline, session.hq ? 'Người dùng' : 'Nhân viên', 'Tài khoản và quyền', const UsersScreen()),
                if (session.can('flash')) item(Icons.memory, 'Nạp ROM', 'Bản ROM và nhật ký nạp', const FlashScreen()),
              ]),
              ListPane(children: [
                if (hasNotices) item(Icons.notifications_outlined, 'Thông báo', 'Đọc lại, xóa các thông báo đã nhận', const NoticesScreen(), n: session.badge('notices')),
                item(Icons.tune, 'Cài đặt thông báo', 'Chọn việc cần báo trên điện thoại này', const NotifyScreen()),
                if (canRuleNotices)
                  item(Icons.rule_outlined, 'Phân quyền thông báo', session.hq ? 'Tổng công ty, đại lý, nhân viên nhận loại nào' : 'Nhân viên của đại lý nhận loại nào', const NoticeRulesScreen()),
                item(Icons.history, 'Lịch sử', 'Nhật ký thao tác', const HistoryScreen()),
                item(Icons.lock_person_outlined, 'Đăng nhập', 'Ai đang đăng nhập, từ đâu', const LoginsScreen(), n: session.badge('logins')),
                if (session.can('alerts')) item(Icons.content_copy_outlined, 'Cảnh báo sao chép', 'Một máy gọi về từ nhiều nơi', const AlertsScreen(), n: session.badge('alerts')),
              ]),
              const SizedBox(height: 4),
              OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: C.bad, backgroundColor: C.card),
                  onPressed: () async {
                    if (await ask(context, 'Đăng xuất?', 'Lần sau mở app phải nhập lại mật khẩu.', yes: 'Đăng xuất')) await session.logout();
                  },
                  child: const Text('Đăng xuất')),
              Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text('SBOX CLOUD ${session.version} · ${Uri.parse(apiBase).host}', textAlign: TextAlign.center, style: const TextStyle(color: C.mut, fontSize: 13))),
            ]),
          );
        },
      );
}
