import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'accounts.dart';
import 'devices.dart';

// ---- nhật ký thao tác ----
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _c = TextEditingController();
  Timer? _wait;
  String _q = '', _action = '', _user = '';
  int _n = 60;
  List<Json> _staff = [];
  static const _acts = [
    ('', 'Mọi hành động'), ('login', 'Đăng nhập'), ('claim', 'Kích hoạt (trừ khóa)'), ('auto-act', 'Nạp SBOX SOFT và kích hoạt'), ('user-keys', 'Cấp, thu khóa nhân viên'),
    ('dealer-keys', 'Cấp khóa đại lý'), ('device-reassign', 'Đổi chủ máy'), ('blocked', 'Khóa máy'), ('active', 'Kích hoạt, mở khóa máy'), ('user-add', 'Thêm tài khoản'), ('user-delete', 'Xóa tài khoản'),
  ];

  @override
  void initState() {
    super.initState();
    if (session.dealerOwner) {
      session.get('filters').then((j) {
        if (mounted) setState(() => _staff = jl(j['staff']));
      }, onError: (_) {});
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Screen(
        'Lịch sử',
        Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
                controller: _c, decoration: const InputDecoration(hintText: 'Tìm người, số seri', prefixIcon: Icon(Icons.search)),
                onChanged: (s) {
                  _wait?.cancel();
                  _wait = Timer(const Duration(milliseconds: 450), () => setState(() => _q = s.trim()));
                }),
          ),
          SizedBox(
            height: 48,
            child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
              ActionChip(
                  label: Text(_acts.firstWhere((a) => a.$1 == _action).$2),
                  onPressed: () async {
                    final k = await pick(context, 'Hành động', _acts, current: _action);
                    if (k != null && mounted) setState(() => _action = k);
                  }),
              const SizedBox(width: 8),
              if (_staff.isNotEmpty)
                ActionChip(
                    label: Text(_user.isEmpty ? 'Mọi người' : _user),
                    onPressed: () async {
                      final k = await pick(context, 'Người thao tác', [('', 'Mọi người'), for (final s in _staff) ('${s['u']}', '${s['u']}')], current: _user);
                      if (k != null && mounted) setState(() => _user = k);
                    }),
            ]),
          ),
          Expanded(
            child: DataView(
                path: 'history',
                query: {'q': _q, 'action': _action, 'user': _user, 'n': '$_n'},
                builder: (context, d, reload) => [
                      ListPane(empty: 'Không có dòng nào khớp.', children: [
                        for (final h in jl(d['items']))
                          ListTile(
                              title: Text('${h['action']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                              subtitle: Text('${when(h['ts'])} · ${h['actor']}${'${h['target']}'.isEmpty ? '' : ' · ${h['target']}'}${'${h['detail']}'.isEmpty ? '' : '\n${h['detail']}'}', style: const TextStyle(color: C.mut)))
                      ]),
                      if (d['more'] == true) OutlinedButton(onPressed: () => setState(() => _n = 300), child: const Text('Xem thêm')),
                    ]),
          ),
        ]),
      );
}

// ---- cảnh báo sao chép ----
class AlertsScreen extends StatelessWidget {
  const AlertsScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      'Cảnh báo sao chép',
      DataView(
          path: 'alerts',
          builder: (context, d, reload) => [
                if (jl(d['items']).isEmpty) const Pane(children: [Empty('Không có cảnh báo. Mỗi máy chỉ gọi về từ một nơi.')]),
                for (final x in jl(d['items']))
                  Pane(children: [
                    DeviceTile(x, reload),
                    for (final i in jl(x['ips'])) Kv('${i['ip']}', '${i['hits']} lượt · ${ago(i['last'])}'),
                  ]),
              ]));
}

// ---- nạp ROM ----
class FlashScreen extends StatelessWidget {
  const FlashScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      'Nạp ROM',
      DataView(
          path: 'flash',
          every: const Duration(seconds: 20),
          builder: (context, d, reload) {
            final t = d['tool'] as Json?, manage = d['manage'] == true;
            return [
              Pane(title: 'Phần mềm nạp ROM', children: [
                Text('Nạp ROM bằng SBOX SOFT trên máy tính Windows, đăng nhập bằng chính tài khoản này.${t == null ? '' : ' Bản mới nhất ${t['version']}, ${fileSize(t['size'] as num)}.'}', style: const TextStyle(color: C.mut, height: 1.4)),
              ]),
              ListPane(title: 'Bản ROM', empty: 'Chưa có bản ROM nào.', children: [for (final r in jl(d['roms'])) _rom(context, r, manage, reload)]),
              ListPane(title: 'Nhật ký nạp', empty: 'Chưa có lần nạp nào.', children: [
                for (final j in jl(d['jobs']))
                  ListTile(
                      title: Text('${j['sn']}'.isEmpty ? 'Chưa đọc được số seri' : '${j['sn']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${when(j['ts'])} · ${j['user']}${'${j['dealer']}'.isEmpty ? '' : ' · ${j['dealer']}'}\n${j['rom']}${j['wipe'] == true ? ' · xóa dữ liệu' : ''}${'${j['error']}'.isEmpty ? '' : '\n${j['error']}'}', style: const TextStyle(color: C.mut)),
                      trailing: switch (j['state']) { 'ok' => Tag.ok('${j['label']}'), 'fail' => Tag.bad('${j['label']}'), 'abandoned' => Tag('${j['label']}', C.mut, C.bg), _ => Tag.warn('${j['label']}') }),
              ]),
            ];
          }));

  Widget _rom(BuildContext context, Json r, bool manage, Future<void> Function() reload) {
    final on = r['active'] == true, mode = r['mode'] as int?;
    return ListTile(
      onTap: !manage
          ? null
          : () async {
              final k = await pick(context, '${r['name']}', [('access', 'Chọn đại lý được dùng'), ('active', on ? 'Ngừng dùng bản này' : 'Dùng lại bản này')], current: '-');
              if (k == null || !context.mounted) return;
              if (k == 'access') {
                await open<void>(context, RomAccessScreen(r));
              } else {
                if (!await ask(context, on ? 'Ngừng dùng bản ROM này?' : 'Dùng lại bản ROM này?', '${r['name']}\n${on ? 'Không ai nạp được bản này nữa. Máy đã nạp không bị ảnh hưởng.' : 'Những nơi đã được cấp sẽ nạp lại được.'}', yes: on ? 'Ngừng dùng' : 'Dùng lại', danger: on) || !context.mounted) return;
                await act(context, '/rom/set', {'id': r['id'], 'f': 'active', 'v': on ? '0' : '1'});
              }
              if (context.mounted) await reload();
            },
      title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('${r['model']} · ${r['version']} · ${fileSize(r['size'] as num)}', style: const TextStyle(color: C.mut)),
      trailing: !on
          ? const Tag.bad('Ngừng dùng')
          : switch (mode) { null => null, 0 => const Tag.warn('Tổng công ty'), 1 => const Tag.ok('Mọi đại lý'), _ => Tag.info('${(r['dealers'] as List).length} đại lý') },
    );
  }
}

class RomAccessScreen extends StatefulWidget {
  const RomAccessScreen(this.rom, {super.key});
  final Json rom;
  @override
  State<RomAccessScreen> createState() => _RomAccessScreenState();
}

class _RomAccessScreenState extends State<RomAccessScreen> {
  late int _mode = widget.rom['mode'] as int;
  late final Set<int> _sel = {...(widget.rom['dealers'] as List).cast<int>()};

  @override
  Widget build(BuildContext context) => Screen(
      'Ai được dùng',
      DataView(
          path: 'filters',
          builder: (context, d, _) => [
                Padding(padding: const EdgeInsets.only(bottom: 12), child: Text('${widget.rom['name']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
                RadioGroup<int>(
                  groupValue: _mode,
                  onChanged: (v) => setState(() => _mode = v ?? _mode),
                  child: const ListPane(children: [
                    RadioListTile(value: 0, title: Text('Chỉ tổng công ty'), subtitle: Text('Đại lý không thấy bản này, dùng khi đang thử')),
                    RadioListTile(value: 1, title: Text('Tất cả đại lý'), subtitle: Text('Kể cả đại lý thêm sau này')),
                    RadioListTile(value: 2, title: Text('Chỉ đại lý được chọn')),
                  ]),
                ),
                if (_mode == 2)
                  ListPane(title: 'Đại lý được dùng', empty: 'Chưa có đại lý nào.', children: [
                    for (final x in jl(d['dealers']))
                      CheckboxListTile(
                          value: _sel.contains(x['id']), title: Text('${x['name']}'), subtitle: x['active'] == true ? null : const Text('Tạm khóa'),
                          onChanged: (v) => setState(() => v == true ? _sel.add(x['id'] as int) : _sel.remove(x['id'])))
                  ]),
                FilledButton(
                    onPressed: _mode == 2 && _sel.isEmpty
                        ? null
                        : () async {
                            final r = await act(context, '/rom/access', {'id': widget.rom['id'], 'mode': _mode, for (final i in _sel) 'd_$i': true}, done: 'Đã lưu phân quyền bản ROM');
                            if (r != null && context.mounted) Navigator.pop(context);
                          },
                    child: Text(_mode == 2 && _sel.isEmpty ? 'Chọn ít nhất một đại lý' : 'Lưu phân quyền')),
              ]));
}

// ---- quản lý đăng nhập ----
class LoginsScreen extends StatelessWidget {
  const LoginsScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      'Đăng nhập',
      DataView(
          path: 'logins',
          builder: (context, d, reload) {
            final ses = jl(d['sessions']);
            final idle = ses.where((x) => x['idle'] == true && x['me'] != true).length;
            VoidCallback? view(Json x) => '${x['u']}'.isEmpty ? null : () => open<void>(context, UserScreen('${x['u']}')).then((_) => reload());
            return [
              for (final x in jl(d['attacks'])) Alert('${x['text']}', bad: true, onTap: view(x)),
              for (final x in jl(d['notes'])) Alert('${x['text']}', onTap: view(x)),
              SessionsPane(ses, reload, title: 'Đang đăng nhập (${ses.length})', names: d['manager'] == true),
              if (idle > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: OutlinedButton(
                      onPressed: () async {
                        if (!await ask(context, 'Đăng xuất $idle phiên web bỏ quên?', 'Các phiên web không dùng quá 3 giờ. Không đụng tới điện thoại và SBOX SOFT.', yes: 'Đăng xuất') || !context.mounted) return;
                        await act(context, '/session/endidle', const {});
                        if (context.mounted) await reload();
                      },
                      child: Text('Dọn $idle phiên web bỏ quên')),
                ),
              ListPane(title: 'Lịch sử 7 ngày', empty: 'Chưa có lần đăng nhập nào.', children: [
                for (final x in jl(d['log']))
                  ListTile(
                      dense: true, title: Text('${x['u']}'.isEmpty ? 'Tên không có thật' : '${x['u']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${when(x['ts'])} · ${x['what']}\n${x['ip']}', style: const TextStyle(color: C.mut)), trailing: x['ok'] == true ? const Tag.ok('Đúng') : const Tag.bad('Sai')),
              ]),
            ];
          }));
}
