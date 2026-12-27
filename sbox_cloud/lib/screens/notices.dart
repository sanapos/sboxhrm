import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'accounts.dart';
import 'device.dart';
import 'notify.dart';
import 'system.dart';

/// Máy chủ bản cũ chưa có hộp thông báo thì không hiện chuông.
bool get hasNotices => (session.me?['badges'] as Map?)?.containsKey('notices') ?? false;

/// Chuông ở trang Tổng quan, kèm số tin chưa đọc.
class Bell extends StatelessWidget {
  const Bell({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final n = session.badge('notices');
        if (!hasNotices) return const SizedBox();
        return IconButton(
            tooltip: n > 0 ? 'Thông báo, $n tin chưa đọc' : 'Thông báo',
            onPressed: () => open<void>(context, const NoticesScreen()),
            icon: Badge(isLabelVisible: n > 0, label: Text(n > 99 ? '99+' : '$n'), backgroundColor: C.bad, child: const Icon(Icons.notifications_outlined)));
      });
}

/// Đánh dấu đã đọc; hỏng mạng thì thôi, lần sau đọc lại.
Future<void> readNotice(Json what) async {
  try {
    session.setBadge('notices', (await session.post('notices/read', what))['unread'] as int);
  } on ApiError catch (_) {}
}

/// Hộp thông báo: nội dung các tin đã gửi trong 30 ngày, kể cả tin đến lúc điện thoại tắt hoặc đang chặn thông báo.
class NoticesScreen extends StatelessWidget {
  const NoticesScreen({super.key});

  static (IconData, Color) _icon(String kind) => switch (kind) {
        'support' => (Icons.support_agent_outlined, C.accInk),
        'alerts' => (Icons.content_copy_outlined, C.bad),
        'logins' => (Icons.lock_person_outlined, C.warn),
        'keys' => (Icons.confirmation_number_outlined, C.accInk),
        _ => (Icons.notifications_outlined, C.mut),
      };

  static Widget? _target(Json x) {
    final fp = '${x['fp']}';
    if (fp.isNotEmpty) return DeviceScreen(fp);
    return switch (x['kind']) { 'alerts' => const AlertsScreen(), 'logins' => const LoginsScreen(), 'keys' => const KeysScreen(), _ => null };
  }

  Widget _row(BuildContext context, Json x, Future<void> Function() reload) {
    final (icon, color) = _icon('${x['kind']}');
    final fresh = x['read'] != true, to = _target(x);
    return ListTile(
      leading: Icon(icon, color: color),
      title: Text('${x['title']}', style: TextStyle(fontWeight: fresh ? FontWeight.w800 : FontWeight.w500)),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
        Text('${x['body']}', style: TextStyle(color: fresh ? C.ink : C.mut, height: 1.35)),
        Text('${ago(x['ts'])} · ${when(x['ts'])}', style: const TextStyle(color: C.mut, fontSize: 13)),
      ]),
      trailing: fresh ? Semantics(label: 'Chưa đọc', child: const CircleAvatar(radius: 5, backgroundColor: C.bad)) : null,
      onTap: () async {
        if (fresh) await readNotice({'id': x['id']});
        if (!context.mounted) return;
        if (to != null) await open<void>(context, to);
        if (context.mounted) await reload();
      },
    );
  }

  @override
  Widget build(BuildContext context) => Screen(
        'Thông báo',
        DataView(
            path: 'notices',
            every: const Duration(seconds: 15),
            onData: (d) => session.setBadge('notices', d['unread'] as int),
            builder: (context, d, reload) {
              final items = jl(d['items']);
              return [
                ListPane(
                    title: (d['unread'] as int) > 0 ? '${d['unread']} tin chưa đọc' : 'Đã đọc hết',
                    trailing: (d['unread'] as int) > 0
                        ? TextButton(
                            onPressed: () async {
                              await readNotice({'upto': items.map((x) => x['id'] as int).reduce((a, b) => a > b ? a : b)});
                              if (context.mounted) await reload();
                            },
                            child: const Text('Đọc hết'))
                        : null,
                    empty: 'Chưa có thông báo nào.\nKhách xin hỗ trợ, đăng nhập sai nhiều lần, khóa sắp hết sẽ hiện ở đây.',
                    children: [for (final x in items) _row(context, x, reload)]),
                Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text('Thông báo được giữ ${d['keep_days']} ngày.', style: const TextStyle(color: C.mut, fontSize: 13))),
              ];
            }),
        actions: [IconButton(tooltip: 'Cài đặt thông báo', onPressed: () => open<void>(context, const NotifyScreen()), icon: const Icon(Icons.settings_outlined))],
      );
}
