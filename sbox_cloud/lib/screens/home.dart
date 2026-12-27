import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'accounts.dart';
import 'devices.dart';
import 'notices.dart';
import 'shell.dart';
import 'support.dart';
import 'system.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.shell});
  final ShellState shell;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('SBOX CLOUD'), actions: const [Bell(), SizedBox(width: 4)]),
        body: DataView(path: 'home', every: const Duration(seconds: 30), onData: (d) => session.setMe(d['me'] as Json), builder: _build),
      );

  List<Widget> _build(BuildContext context, Json d, Future<void> Function() reload) {
    final s = d['stats'] as Json, me = d['me'] as Json;
    final hq = me['scope'] == 'hq', left = me['keys_left'] as int?;
    void devices(String st) => open<void>(context, DevicesScreen(status: st, title: 'Thiết bị')).then((_) => reload());
    final sup = jl(d['support']);
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text('${me['user']} · ${hq ? me['role_label'] : '${me['role_label']} · ${me['dealer']}'}', style: const TextStyle(color: C.mut)),
      ),
      if (hq && (s['suspect'] as int) > 0)
        Alert('${s['suspect']} thiết bị nghi bị sao chép: một máy mà gọi về từ nhiều nơi cùng lúc.', bad: true, onTap: () => open<void>(context, const AlertsScreen())),
      if (left != null && left <= 2)
        Alert('Còn $left khóa kích hoạt. ${me['scope'] == 'user' ? 'Nhờ chủ đại lý cấp thêm.' : 'Liên hệ tổng công ty để cấp thêm.'}', bad: left == 0),
      if (sup.isNotEmpty)
        ListPane(title: 'Khách đang xin hỗ trợ', children: [for (final x in sup) SupportTile(x, reload)]),
      KpiGrid(hq
          ? [
              Kpi(s['total'] as int, 'Tổng thiết bị', onTap: () => devices('')),
              Kpi(s['active'] as int, 'Đã kích hoạt', color: C.ok, onTap: () => devices('active')),
              Kpi(s['pending'] as int, 'Chờ kích hoạt', color: C.warn, onTap: () => devices('pending')),
              Kpi(s['blocked'] as int, 'Đã khóa', color: C.bad, onTap: () => devices('blocked')),
            ]
          : [
              Kpi(left ?? 0, me['scope'] == 'user' ? 'Khóa của bạn' : 'Khóa còn lại', color: C.accInk, onTap: () => open<void>(context, const KeysScreen())),
              Kpi(s['active'] as int, 'Máy đang chạy', color: C.ok, onTap: () => devices('active')),
              Kpi(s['blocked'] as int, 'Máy đã khóa', color: C.bad, onTap: () => devices('blocked')),
              Kpi(d['keys_used'] as int, 'Khóa đã dùng'),
            ]),
      if (session.can('activate'))
        Pane(title: 'Kích hoạt máy mới', children: [
          const Text('Gõ mã máy 8 ký tự hiện trên màn khóa của máy.', style: TextStyle(color: C.mut)),
          const SizedBox(height: 10),
          _CodeBox(onGo: (q) => open<void>(context, DevicesScreen(query: q, title: 'Tìm máy')).then((_) => reload())),
        ]),
      Pane(title: 'Kích hoạt 7 ngày qua', children: [_Week(d['week'] as List, d['today_dow'] as int)]),
      Pane(title: 'Số máy kích hoạt', children: [for (final p in jl(d['periods'])) Kv('${p['label']}', '${p['n']} máy')]),
      if (hq) SummaryPane(d['summary'] as Json),
      ListPane(
          title: 'Máy gần đây',
          trailing: TextButton(onPressed: () => shell.go('devices'), child: const Text('Tất cả')),
          empty: 'Chưa có máy nào.',
          children: [for (final x in jl(d['recent'])) DeviceTile(x, reload)]),
    ];
  }
}

class SummaryPane extends StatelessWidget {
  const SummaryPane(this.a, {super.key});
  final Json a;
  @override
  Widget build(BuildContext context) => Pane(title: 'Kích hoạt và khóa đại lý', children: [
        Kv('Tổng công ty kích', '${a['hq']} máy (đã gán đại lý ${a['hq_given']})'),
        Kv('Đại lý tự kích', '${a['dl']} máy, 30 ngày qua ${a['dl_30']}'),
        Kv('Khóa đã cấp', '${a['granted']}'),
        Kv('Đã dùng / còn', '${a['used']} / ${a['left']}'),
        Kv('Chuyển máy', '${a['moves']} lần'),
      ]);
}

class _CodeBox extends StatefulWidget {
  const _CodeBox({required this.onGo});
  final void Function(String) onGo;
  @override
  State<_CodeBox> createState() => _CodeBoxState();
}

class _CodeBoxState extends State<_CodeBox> {
  final _c = TextEditingController();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _go() {
    final q = _c.text.replaceAll(RegExp(r'\s'), '');
    if (q.isEmpty) return;
    FocusScope.of(context).unfocus();
    widget.onGo(q);
  }

  @override
  Widget build(BuildContext context) => Row(spacing: 10, children: [
        Expanded(
          child: TextField(
              controller: _c, autocorrect: false, enableSuggestions: false, textCapitalization: TextCapitalization.characters, textInputAction: TextInputAction.search,
              onSubmitted: (_) => _go(), decoration: const InputDecoration(hintText: 'Ví dụ 30A8F22C')),
        ),
        FilledButton(onPressed: _go, child: const Text('Tìm máy')),
      ]);
}

class _Week extends StatelessWidget {
  const _Week(this.n, this.today);
  final List<dynamic> n;
  final int today;
  @override
  Widget build(BuildContext context) {
    const dow = ['CN', 'T2', 'T3', 'T4', 'T5', 'T6', 'T7'];
    final mx = n.fold<int>(1, (a, b) => (b as int) > a ? b : a);
    return SizedBox(
      height: 120,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < n.length; i++)
          Expanded(
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              Text('${n[i]}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Container(
                  height: 4 + 62 * (n[i] as int) / mx, width: 24,
                  decoration: BoxDecoration(color: i == n.length - 1 ? C.accInk : C.acc, borderRadius: const BorderRadius.vertical(top: Radius.circular(6)))),
              const SizedBox(height: 6),
              Text(dow[(today - (n.length - 1 - i)) % 7], style: TextStyle(fontSize: 12, color: i == n.length - 1 ? C.accInk : C.mut)),
            ]),
          ),
      ]),
    );
  }
}
