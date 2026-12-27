import 'dart:math';

import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'devices.dart';
import 'home.dart';

/// Danh sách ô chọn quyền từ máy chủ (chỉ gồm quyền người này được cấp).
List<F> permFields(Object? grant, {Set<String> have = const {}}) => [
      for (final g in jl(grant)) F('p_${g['k']}', '${g['label']}', check: true, on: have.contains(g['k'])),
    ];

String permText(Object? perms, Object? grant) {
  final label = {for (final g in jl(grant)) g['k']: '${g['label']}'.split(' (').first};
  final l = [for (final p in (perms as List? ?? const [])) label[p] ?? _permNames[p] ?? '$p'];
  return l.isEmpty ? 'Chỉ xem' : l.join(', ');
}

const _permNames = {
  'shop_owner': 'Chủ đại lý', 'activate': 'Kích hoạt máy', 'lock': 'Khóa / mở khóa máy', 'support': 'Hỗ trợ từ xa', 'flash': 'Nạp ROM cho máy',
  'flash_act': 'Kích hoạt ngay khi nạp', 'edit': 'Sửa thông tin khách hàng', 'user': 'Quản lý nhân viên',
};

const _account = F('u', 'Tài khoản', required: true, match: '[\\w.@-]+', matchError: 'Chỉ dùng chữ không dấu, số và . _ - @');
const _password = F('p', 'Mật khẩu', required: true, secret: true, min: 6);

class UserTile extends StatelessWidget {
  const UserTile(this.u, this.grant, this.reload, {super.key});
  final Json u;
  final Object? grant;
  final Future<void> Function() reload;
  @override
  Widget build(BuildContext context) {
    final k = u['keys'] as Json?;
    final canOpen = u['can_edit'] == true || u['me'] == true;
    return ListTile(
      onTap: canOpen ? () => open<void>(context, UserScreen('${u['u']}')).then((_) => reload()) : null,
      title: Text('${u['u']}${u['me'] == true ? ' (bạn)' : ''}', style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text(
          [
            [u['role_label'], if (session.hq && '${u['dealer']}'.isNotEmpty) u['dealer']].join(' · '),
            if (u['role'] == 'dealer' && u['boss'] != true) permText(u['perms'], grant),
            if (k != null) 'Còn ${k['left']} khóa, đã dùng ${k['used']}',
            (u['nsess'] as int) > 0 ? 'Đang đăng nhập ${u['nsess']} nơi' : 'Đăng nhập cuối ${when(u['last_login'])}',
          ].join('\n'),
          style: const TextStyle(color: C.mut)),
      trailing: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [if (u['active'] != true) const Tag.bad('Tạm khóa'), if (canOpen) const Icon(Icons.chevron_right, color: C.mut)]),
    );
  }
}

class UsersScreen extends StatelessWidget {
  const UsersScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      session.hq ? 'Người dùng' : 'Nhân viên',
      DataView(
          path: 'users',
          builder: (context, d, reload) => [
                if (d['pool'] != null) Pane(children: [Kv('Khóa đại lý còn', '${d['pool']}')]),
                FilledButton.icon(
                    onPressed: () async {
                      final hq = session.hq;
                      final ok = await formSheet(
                          context,
                          hq ? 'Thêm tài khoản tổng công ty' : 'Thêm nhân viên',
                          [
                            _account,
                            _password,
                            if (hq) F('role', 'Vai trò', value: 'viewer', options: [for (final r in jl(d['roles'])) ('${r['k']}', '${r['label']}')], help: 'Chủ sở hữu quản lý người dùng và đại lý. Quản lý cấp, khóa thiết bị. Chỉ xem không sửa được gì.')
                            else ...permFields(d['grant'], have: const {'support'}),
                          ],
                          'Thêm',
                          (c, v) async => await act(c, '/user/add', v) != null,
                          note: hq ? 'Tài khoản của đại lý thì tạo trong mục «Đại lý».' : 'Không chọn quyền nào thì chỉ xem được máy của chính nhân viên đó.');
                      if (ok && context.mounted) await reload();
                    },
                    icon: const Icon(Icons.person_add_alt), label: Text(session.hq ? 'Thêm tài khoản' : 'Thêm nhân viên')),
                const SizedBox(height: 12),
                ListPane(children: [for (final u in jl(d['items'])) UserTile(u, d['grant'], reload)]),
              ]));
}

/// Một tài khoản. name rỗng = tài khoản đang dùng.
class UserScreen extends StatelessWidget {
  const UserScreen(this.name, {super.key});
  final String name;

  @override
  Widget build(BuildContext context) => Screen(name.isEmpty || name == session.me?['user'] ? 'Tài khoản của tôi' : 'Tài khoản', DataView(path: 'user', query: {'u': name}, builder: _build));

  static String _random() {
    const c = 'abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final r = Random.secure();
    return List.generate(10, (_) => c[r.nextInt(c.length)]).join();
  }

  List<Widget> _build(BuildContext context, Json d, Future<void> Function() reload) {
    final u = d['user'] as Json;
    final un = '${u['u']}', me = u['me'] == true, edit = u['can_edit'] == true && !me, on = u['active'] == true;
    final keys = u['keys'] as Json?;

    Future<void> run(String path, Json body, {String? title, String text = '', String yes = 'Đồng ý', bool danger = false, bool leave = false, String? done}) async {
      if (title != null && !await ask(context, title, text, yes: yes, danger: danger)) return;
      if (!context.mounted) return;
      final r = await act(context, path, {'u': un, ...body}, done: done);
      if (!context.mounted) return;
      if (r != null && leave) {
        Navigator.pop(context);
      } else {
        await reload();
      }
    }

    Future<void> form(String title, List<F> f, String submit, String path, {String? note, String? done, Json Function(Json)? map}) async {
      final ok = await formSheet(context, title, f, submit, (c, v) async => await act(c, path, {'u': un, ...(map == null ? v : map(v))}, done: done) != null, note: note);
      if (ok && context.mounted) await reload();
    }

    Future<void> moveKeys(bool give) => form(give ? 'Cấp khóa cho $un' : 'Thu khóa của $un', [F('n', 'Số khóa', required: true, number: true, match: '[1-9][0-9]*', matchError: 'Nhập số lớn hơn 0')],
        give ? 'Cấp' : 'Thu về', '/user/keys',
        note: give ? 'Lấy từ khóa của đại lý, đang còn ${d['pool']}.' : 'Trả lại cho đại lý. Nhân viên đang còn ${keys!['left']}.', map: (v) => {'n': give ? v['n'] : '-${v['n']}'});

    return [
      Pane(children: [
        Row(children: [Expanded(child: Text(un, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800))), on ? const Tag.ok('Hoạt động') : const Tag.bad('Tạm khóa')]),
        const SizedBox(height: 6),
        Kv('Vai trò', [u['role_label'], if ('${u['dealer']}'.isNotEmpty) u['dealer']].join(' · ')),
        if (u['role'] == 'dealer') Kv('Quyền', permText(u['perms'], d['grant'])),
        Kv('Tạo lúc', when(u['created'])),
        Kv('Đăng nhập cuối', when(u['last_login'])),
        if (edit) ...[
          const SizedBox(height: 8),
          if (u['role'] == 'dealer')
            OutlinedButton(
                onPressed: () => form('Quyền của $un', permFields(d['grant'], have: {...(u['perms'] as List).cast<String>()}), 'Lưu quyền', '/user/perms', done: 'Đã lưu quyền'),
                child: const Text('Sửa quyền'))
          else
            OutlinedButton(
                onPressed: () => form('Vai trò của $un', [F('role', 'Vai trò', value: '${u['role']}', options: [for (final r in jl(d['roles'])) ('${r['k']}', '${r['label']}')])], 'Lưu', '/user/role', done: 'Đã đổi vai trò'),
                child: const Text('Đổi vai trò')),
        ],
      ]),
      if (keys != null)
        Pane(title: 'Khóa kích hoạt', children: [
          Kv('Còn', '${keys['left']}'),
          Kv('Đã dùng', '${keys['used']}'),
          Kv('Tổng đã cấp', '${keys['granted']}'),
          if (edit && d['pool'] != null) ...[
            const SizedBox(height: 8),
            Row(spacing: 10, children: [
              Expanded(child: FilledButton(onPressed: (d['pool'] as int) > 0 ? () => moveKeys(true) : null, child: const Text('Cấp thêm'))),
              Expanded(child: OutlinedButton(onPressed: (keys['left'] as int) > 0 ? () => moveKeys(false) : null, child: const Text('Thu về'))),
            ]),
          ],
        ]),
      if (me)
        Pane(title: 'Mật khẩu', children: [
          const Text('Đổi xong, mọi nơi khác đang đăng nhập tài khoản này bị đăng xuất.', style: TextStyle(color: C.mut)),
          const SizedBox(height: 10),
          OutlinedButton(
              onPressed: () => formSheet(context, 'Đổi mật khẩu', const [F('old', 'Mật khẩu đang dùng', required: true, secret: true), F('p', 'Mật khẩu mới', required: true, secret: true, min: 6), F('p2', 'Nhập lại mật khẩu mới', required: true, secret: true, min: 6)], 'Đổi mật khẩu',
                          (c, v) async => await act(c, '/user/passwd', v) != null)
                      .then((ok) {
                    if (ok && context.mounted) reload();
                  }),
              child: const Text('Đổi mật khẩu')),
        ]),
      if (edit)
        Pane(title: 'Quản lý', children: [
          OutlinedButton(
              onPressed: () {
                final p = _random();
                form('Đặt mật khẩu mới cho $un', [F('p', 'Mật khẩu mới', required: true, min: 6, value: p), const F('out', 'Đăng xuất tài khoản này khỏi mọi thiết bị', check: true, on: true)], 'Đặt mật khẩu', '/user/reset',
                    note: 'Đã điền sẵn mật khẩu ngẫu nhiên. Chép lại để gửi cho người dùng trước khi bấm.');
              },
              child: const Text('Đặt lại mật khẩu')),
          const SizedBox(height: 8),
          OutlinedButton(
              style: on ? OutlinedButton.styleFrom(foregroundColor: C.bad) : null,
              onPressed: () => run('/user/active', {'v': on ? '0' : '1'},
                  title: on ? 'Tạm khóa $un?' : 'Mở lại $un?', text: on ? 'Tài khoản bị đăng xuất ở mọi nơi và không đăng nhập được nữa.' : 'Tài khoản đăng nhập lại được.', yes: on ? 'Tạm khóa' : 'Mở lại', danger: on),
              child: Text(on ? 'Tạm khóa tài khoản' : 'Mở lại tài khoản')),
          const SizedBox(height: 8),
          OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: C.bad),
              onPressed: () => run('/user/delete', {}, title: 'Xóa tài khoản $un?', text: 'Không lấy lại được.${keys == null ? '' : ' ${keys['left']} khóa còn lại trả về đại lý.'}', yes: 'Xóa', danger: true, leave: true, done: 'Đã xóa tài khoản $un'),
              child: const Text('Xóa tài khoản')),
        ]),
      SessionsPane(jl(d['sessions']), reload, title: 'Đang đăng nhập'),
      if (jl(d['sessions']).any((x) => x['me'] != true))
        TextButton(
            style: TextButton.styleFrom(foregroundColor: C.bad, minimumSize: const Size(48, 48)),
            onPressed: () => run('/session/endall', {}, title: me ? 'Đăng xuất các thiết bị khác?' : 'Đăng xuất $un khỏi mọi thiết bị?', text: 'Phần mềm SBOX SOFT đang nạp máy bằng tài khoản này cũng bị dừng.', yes: 'Đăng xuất', danger: true),
            child: Text(me ? 'Đăng xuất các thiết bị khác' : 'Đăng xuất mọi thiết bị')),
    ];
  }
}

class SessionsPane extends StatelessWidget {
  const SessionsPane(this.items, this.reload, {super.key, required this.title, this.names = false});
  final List<Json> items;
  final Future<void> Function() reload;
  final String title;
  final bool names;
  @override
  Widget build(BuildContext context) => ListPane(title: title, empty: 'Không đăng nhập ở đâu.', children: [
        for (final x in items)
          ListTile(
              leading: Icon(x['kind'] == 'app' ? Icons.smartphone : x['kind'] == 'tool' ? Icons.memory : Icons.language, color: C.accInk),
              title: Text(names ? '${x['u']}' : '${x['what']}', style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${names ? '${x['what']}\n' : ''}${x['ip']} · dùng ${ago(x['last'])}', style: const TextStyle(color: C.mut)),
              trailing: x['me'] == true
                  ? const Tag.ok('Máy này')
                  : TextButton(
                      style: TextButton.styleFrom(foregroundColor: C.bad),
                      onPressed: () async {
                        if (!await ask(context, 'Đăng xuất nơi này?', '${x['u']} · ${x['what']}', yes: 'Đăng xuất', danger: true) || !context.mounted) return;
                        await act(context, '/session/end', {'u': x['u'], 'k': x['kind'], 'id': x['id']});
                        if (context.mounted) await reload();
                      },
                      child: const Text('Đăng xuất'))),
      ]);
}

// ---- khoá kích hoạt ----
class KeysScreen extends StatelessWidget {
  const KeysScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      'Khóa kích hoạt',
      DataView(
          path: 'keys',
          builder: (context, d, reload) {
            if (d['scope'] == 'user') {
              return [
                KpiGrid([Kpi(d['left'] as int, 'Khóa còn của bạn', color: C.accInk), Kpi(d['used'] as int, 'Đã dùng')]),
                ListPane(title: 'Lịch sử cấp, thu khóa', empty: 'Chưa có.', children: [for (final h in jl(d['log'])) ListTile(title: Text('${h['detail']}'), subtitle: Text('${when(h['ts'])} · ${h['actor']}'))]),
              ];
            }
            final t = d['total'] as Json?;
            return [
              if (t != null)
                KpiGrid([
                  Kpi(t['granted'] as int, 'Đã cấp cho đại lý'),
                  Kpi(t['dealer_left'] as int, 'Đại lý còn', color: C.accInk),
                  Kpi(t['staff_left'] as int, 'Nhân viên còn', color: C.accInk),
                  Kpi((t['dealer_used'] as int) + (t['staff_used'] as int), 'Đã dùng'),
                ]),
              for (final x in jl(d['dealers']))
                Pane(
                    title: '${x['name']}',
                    trailing: session.can('dealer') ? TextButton(onPressed: () => giveDealerKeys(context, x).then((_) => reload()), child: const Text('Cấp khóa')) : null,
                    children: [
                      Row(children: [for (final (l, n) in [('Đã cấp', x['granted']), ('Còn', x['left']), ('Đã dùng', (x['used'] as int) + (x['staff_used'] as int))]) Expanded(child: _Num(l, n))]),
                      const SizedBox(height: 6),
                      for (final s in jl(x['staff']))
                        InkWell(
                          onTap: session.can('user') && s['u'] != session.me?['user'] ? () => open<void>(context, UserScreen('${s['u']}')).then((_) => reload()) : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(children: [
                              Expanded(child: Text('${s['u']}${s['active'] == true ? '' : ' (tạm khóa)'}', style: const TextStyle(fontWeight: FontWeight.w600))),
                              Text(s['boss'] == true ? 'dùng khóa đại lý' : 'còn ${s['left']}, dùng ${s['used']}', style: const TextStyle(color: C.mut)),
                            ]),
                          ),
                        ),
                    ]),
            ];
          }));
}

class _Num extends StatelessWidget {
  const _Num(this.label, this.n);
  final String label;
  final Object? n;
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('$n', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)), Text(label, style: const TextStyle(color: C.mut, fontSize: 13))]);
}

Future<void> giveDealerKeys(BuildContext context, Json d) => formSheet(
    context, 'Cấp khóa cho ${d['name']}', const [F('n', 'Số khóa', required: true, number: true, match: '-?[1-9][0-9]*', matchError: 'Nhập số khác 0', help: 'Số âm để thu bớt, ví dụ -5.')], 'Cập nhật',
    (c, v) async => await act(c, '/dealer/keys', {'id': d['id'], 'n': v['n']}) != null,
    note: 'Đại lý đang còn ${d['left']} khóa.');

// ---- đại lý ----
class DealersScreen extends StatelessWidget {
  const DealersScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      'Đại lý',
      DataView(
          path: 'dealers',
          builder: (context, d, reload) => [
                FilledButton.icon(
                    onPressed: () async {
                      final ok = await formSheet(
                          context,
                          'Thêm đại lý',
                          const [
                            F('name', 'Tên đại lý', required: true), F('phone', 'Số điện thoại', phone: true), F('address', 'Địa chỉ'), F('keys', 'Số khóa kích hoạt', value: '10', number: true, match: '[0-9]+', matchError: 'Nhập số từ 0'),
                            F('u', 'Tài khoản chủ đại lý', required: true, match: '[\\w.@-]+', matchError: 'Chỉ dùng chữ không dấu, số và . _ - @'), _password,
                          ],
                          'Thêm đại lý',
                          (c, v) async => await act(c, '/dealer/add', v) != null);
                      if (ok && context.mounted) await reload();
                    },
                    icon: const Icon(Icons.add_business_outlined), label: const Text('Thêm đại lý')),
                const SizedBox(height: 12),
                ListPane(empty: 'Chưa có đại lý.', children: [
                  for (final x in jl(d['items']))
                    ListTile(
                        onTap: () => open<void>(context, DealerScreen(x['id'] as int, '${x['name']}')).then((_) => reload()),
                        title: Text('${x['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Text('${x['ndev']} máy · còn ${x['left']} khóa · ${x['nuser']} tài khoản', style: const TextStyle(color: C.mut)),
                        trailing: Row(mainAxisSize: MainAxisSize.min, spacing: 6, children: [if (x['active'] != true) const Tag.bad('Tạm khóa'), const Icon(Icons.chevron_right, color: C.mut)])),
                ]),
                SummaryPane(d['summary'] as Json),
              ]));
}

class DealerScreen extends StatelessWidget {
  const DealerScreen(this.id, this.name, {super.key});
  final int id;
  final String name;
  @override
  Widget build(BuildContext context) => Screen(
      name,
      DataView(
          path: 'dealer',
          query: {'id': '$id'},
          builder: (context, d, reload) {
            final x = d['dealer'] as Json, s = d['stats'] as Json, on = x['active'] == true;
            return [
              if (!on) const Alert('Đại lý đang tạm khóa: mọi tài khoản của đại lý không đăng nhập được.', bad: true),
              KpiGrid([
                Kpi(x['left'] as int, 'Khóa còn lại', color: C.accInk),
                Kpi(x['used'] as int, 'Khóa đã dùng'),
                Kpi(s['active'] as int, 'Máy đang chạy', color: C.ok),
                Kpi(s['blocked'] as int, 'Máy đã khóa', color: C.bad),
              ]),
              Pane(title: 'Thông tin', trailing: TextButton(
                  onPressed: () async {
                    final ok = await formSheet(
                        context,
                        'Sửa đại lý',
                        [F('name', 'Tên đại lý', value: '${x['name']}', required: true), F('phone', 'Số điện thoại', value: '${x['phone']}', phone: true), F('address', 'Địa chỉ', value: '${x['address']}'), F('note', 'Ghi chú', value: '${x['note']}')],
                        'Lưu',
                        (c, v) async => await act(c, '/dealer/edit', {'id': id, ...v}) != null);
                    if (ok && context.mounted) await reload();
                  },
                  child: const Text('Sửa')), children: [
                Kv('Điện thoại', orDash(x['phone'])),
                Kv('Địa chỉ', orDash(x['address'])),
                if ('${x['note']}'.isNotEmpty) Kv('Ghi chú', '${x['note']}'),
                Kv('Tổng khóa đã cấp', '${x['granted']}'),
                Kv('Tạo lúc', when(x['created'])),
                const SizedBox(height: 8),
                FilledButton(onPressed: () => giveDealerKeys(context, x).then((_) => reload()), child: const Text('Cấp khóa')),
                const SizedBox(height: 8),
                OutlinedButton(onPressed: () => open<void>(context, DevicesScreen(dealer: '$id', title: 'Máy của đại lý')).then((_) => reload()), child: Text('Xem ${s['total']} thiết bị')),
              ]),
              ListPane(
                  title: 'Tài khoản',
                  trailing: TextButton(
                      onPressed: () async {
                        final ok = await formSheet(context, 'Thêm tài khoản cho đại lý', [_account, _password, ...permFields(d['grant'])], 'Thêm', (c, v) async => await act(c, '/user/add', {'dealer': id, ...v}) != null,
                            note: 'Không chọn «Chủ đại lý» thì là nhân viên, chỉ thấy máy của mình.');
                        if (ok && context.mounted) await reload();
                      },
                      child: const Text('Thêm')),
                  empty: 'Chưa có tài khoản.',
                  children: [for (final u in jl(d['users'])) UserTile({...u, 'dealer': ''}, d['grant'], reload)]),
              ListPane(title: 'Bản ROM được nạp', empty: 'Chưa có bản ROM nào cho đại lý này.', children: [
                for (final r in jl(d['roms'])) ListTile(title: Text('${r['name']}'), subtitle: Text(r['all'] == true ? 'Mọi đại lý' : 'Cấp riêng', style: const TextStyle(color: C.mut)))
              ]),
              if (jl(d['moves']).isNotEmpty)
                ListPane(title: 'Nhận, chuyển máy', children: [
                  for (final m in jl(d['moves']))
                    ListTile(title: Text('${m['sn']}'), subtitle: Text('${m['from']} → ${m['to']}\n${when(m['ts'])} · ${m['actor']}', style: const TextStyle(color: C.mut)), trailing: m['in'] == true ? const Tag.ok('Nhận về') : const Tag.warn('Chuyển đi'))
                ]),
              TextButton(
                  style: TextButton.styleFrom(foregroundColor: on ? C.bad : C.accInk, minimumSize: const Size(48, 48)),
                  onPressed: () async {
                    if (!await ask(context, on ? 'Tạm khóa đại lý $name?' : 'Mở lại đại lý $name?', on ? 'Mọi tài khoản của đại lý bị thoát ra và không đăng nhập được. Máy của khách vẫn chạy.' : 'Các tài khoản của đại lý dùng lại được.', yes: on ? 'Tạm khóa' : 'Mở lại', danger: on) ||
                        !context.mounted) {
                      return;
                    }
                    await act(context, '/dealer/active', {'id': id, 'v': on ? '0' : '1'});
                    if (context.mounted) await reload();
                  },
                  child: Text(on ? 'Tạm khóa đại lý' : 'Mở lại đại lý')),
            ];
          }));
}
