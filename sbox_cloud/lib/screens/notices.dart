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
/// Chưa đọc và đã đọc nằm hai khung riêng. Vuốt trái để xóa, vuốt phải để đổi đã đọc / chưa đọc, giữ tay để chọn.
class NoticesScreen extends StatefulWidget {
  const NoticesScreen({super.key});
  @override
  State<NoticesScreen> createState() => _NoticesScreenState();
}

class _NoticesScreenState extends State<NoticesScreen> {
  final _view = GlobalKey<DataViewState>();

  /// Tin vừa xóa: ẩn ngay, không chờ máy chủ trả lời.
  final _gone = <int>{};
  List<Json> _items = const [];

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

  Future<void> _reload() async => _view.currentState?.reload(quiet: true);

  Future<void> _tap(Json x) async {
    final to = _target(x);
    if (x['read'] != true) await readNotice({'id': x['id']});
    if (!mounted) return;
    if (to != null) await open<void>(context, to);
    await _reload();
  }

  Future<void> _toggle(Json x) async {
    await readNotice({'id': x['id'], if (x['read'] == true) 'read': '0'});
    await _reload();
  }

  Future<void> _delete(List<Json> xs, Json what) async {
    final ids = {for (final x in xs) x['id'] as int};
    if (ids.isEmpty) return;
    final bar = ScaffoldMessenger.of(context);
    setState(() => _gone.addAll(ids));
    session.setBadge('notices', _items.where((x) => x['read'] != true && !_gone.contains(x['id'])).length);
    try {
      final r = await session.post('notices/delete', what);
      session.setBadge('notices', r['unread'] as int);
      await _reload();
      bar
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(ids.length == 1 ? 'Đã xóa thông báo' : 'Đã xóa ${ids.length} thông báo'), backgroundColor: C.ink, duration: const Duration(seconds: 6), persist: false,
            action: SnackBarAction(label: 'Hoàn tác', textColor: Colors.white, onPressed: () => _undo(ids, '${r['undo']}'))));
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() => _gone.removeAll(ids));
      toast(context, 'Chưa xóa được. ${e.message}', bad: true);
      await _reload();
    }
  }

  Future<void> _undo(Set<int> ids, String undo) async {
    try {
      final r = await session.post('notices/restore', {'undo': undo});
      session.setBadge('notices', r['unread'] as int);
      if (!mounted) return;
      setState(() => _gone.removeAll(ids));
      await _reload();
    } on ApiError catch (e) {
      if (mounted) toast(context, 'Chưa khôi phục được. ${e.message}', bad: true);
    }
  }

  static int _last(List<Json> xs) => xs.fold(0, (m, x) => m > (x['id'] as int) ? m : x['id'] as int);

  Future<void> _deleteAll(List<Json> xs) async {
    final fresh = xs.where((x) => x['read'] != true).length;
    if (await ask(context, 'Xóa tất cả thông báo?', 'Xóa ${xs.length} thông báo${fresh > 0 ? ', trong đó $fresh tin chưa đọc' : ''}. Chỉ xóa ở tài khoản của bạn, người khác vẫn còn.', yes: 'Xóa tất cả', danger: true)) {
      await _delete(xs, {'upto': _last(xs)});
    }
  }

  void _menu(Json x) => showModalBottomSheet<void>(
      context: context,
      builder: (c) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(
                leading: Icon(x['read'] == true ? Icons.mark_email_unread_outlined : Icons.mark_email_read_outlined),
                title: Text(x['read'] == true ? 'Đánh dấu chưa đọc' : 'Đánh dấu đã đọc'),
                onTap: () {
                  Navigator.pop(c);
                  _toggle(x);
                }),
            ListTile(
                leading: const Icon(Icons.delete_outline, color: C.bad), title: const Text('Xóa thông báo', style: TextStyle(color: C.bad)),
                onTap: () {
                  Navigator.pop(c);
                  _delete([x], {'id': x['id']});
                }),
            const SizedBox(height: 8),
          ])));

  Widget _under(bool left, Color bg, IconData icon, String text) => ColoredBox(
      color: bg,
      child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(mainAxisAlignment: left ? MainAxisAlignment.start : MainAxisAlignment.end, spacing: 8, children: [
            Icon(icon, color: Colors.white),
            Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          ])));

  Widget _row(Json x) {
    final fresh = x['read'] != true;
    final (icon, color) = _icon('${x['kind']}');
    return Dismissible(
      key: ValueKey(x['id']),
      background: _under(true, C.accInk, fresh ? Icons.mark_email_read_outlined : Icons.mark_email_unread_outlined, fresh ? 'Đã đọc' : 'Chưa đọc'),
      secondaryBackground: _under(false, C.bad, Icons.delete_outline, 'Xóa'),
      confirmDismiss: (dir) async {
        if (dir == DismissDirection.endToStart) return true;
        await _toggle(x);
        return false;
      },
      onDismissed: (_) => _delete([x], {'id': x['id']}),
      child: Material(
        color: fresh ? const Color(0xFFF1FAFA) : C.card,
        child: ListTile(
          leading: Icon(icon, color: fresh ? color : C.mut),
          title: Text('${x['title']}', style: TextStyle(fontWeight: fresh ? FontWeight.w800 : FontWeight.w500, color: fresh ? C.ink : C.mut)),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
            Text('${x['body']}', style: TextStyle(color: fresh ? C.ink : C.mut, height: 1.35)),
            Text('${ago(x['ts'])} · ${when(x['ts'])}', style: const TextStyle(color: C.mut, fontSize: 13)),
          ]),
          trailing: fresh ? Semantics(label: 'Chưa đọc', child: const CircleAvatar(radius: 5, backgroundColor: C.bad)) : null,
          onTap: () => _tap(x),
          onLongPress: () => _menu(x),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shown = _items.where((x) => !_gone.contains(x['id'])).toList();
    return Screen(
      'Thông báo',
      DataView(
          key: _view,
          path: 'notices',
          every: const Duration(seconds: 15),
          onData: (d) {
            session.setBadge('notices', d['unread'] as int);
            setState(() => _items = jl(d['items']));
          },
          builder: (context, d, _) {
            final all = jl(d['items']).where((x) => !_gone.contains(x['id'])).toList();
            final fresh = all.where((x) => x['read'] != true).toList(), old = all.where((x) => x['read'] == true).toList();
            return [
              if (all.isEmpty)
                const ListPane(empty: 'Chưa có thông báo nào.\nKhách xin hỗ trợ, đăng nhập sai nhiều lần, khóa sắp hết sẽ hiện ở đây.', children: []),
              if (fresh.isNotEmpty)
                ListPane(
                    title: 'Chưa đọc (${fresh.length})',
                    trailing: TextButton(
                        onPressed: () async {
                          await readNotice({'upto': _last(all)});
                          await _reload();
                        },
                        child: const Text('Đọc hết')),
                    children: [for (final x in fresh) _row(x)]),
              if (old.isNotEmpty)
                ListPane(
                    title: 'Đã đọc (${old.length})',
                    trailing: TextButton(onPressed: () => _delete(old, {'upto': _last(all), 'read': '1'}), child: const Text('Xóa tin đã đọc')),
                    children: [for (final x in old) _row(x)]),
              Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text('${all.isEmpty ? '' : 'Vuốt trái để xóa, vuốt phải để đổi đã đọc hoặc chưa đọc.\n'}Thông báo được giữ ${d['keep_days']} ngày.',
                      style: const TextStyle(color: C.mut, fontSize: 13, height: 1.45))),
            ];
          }),
      actions: [
        if (shown.isNotEmpty) IconButton(tooltip: 'Xóa tất cả', onPressed: () => _deleteAll(shown), icon: const Icon(Icons.delete_sweep_outlined)),
        IconButton(tooltip: 'Cài đặt thông báo', onPressed: () => open<void>(context, const NotifyScreen()), icon: const Icon(Icons.settings_outlined)),
      ],
    );
  }
}
