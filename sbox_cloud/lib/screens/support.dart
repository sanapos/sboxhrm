import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'device.dart';

class SupportTile extends StatelessWidget {
  const SupportTile(this.x, this.reload, {super.key});
  final Json x;
  final Future<void> Function() reload;
  @override
  Widget build(BuildContext context) {
    final busy = x['state'] == 'active';
    return ListTile(
      onTap: () => open<void>(context, DeviceScreen('${x['fp']}')).then((_) => reload()),
      title: Text('${x['customer']}'.isEmpty ? 'Máy ${x['code']}' : '${x['customer']}', style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Text('${x['code']} · ${busy ? '${x['staff']} đang hỗ trợ' : 'bấm ${ago(x['created'])}'}${session.hq && '${x['dealer']}'.isNotEmpty ? '\n${x['dealer']}' : ''}', style: const TextStyle(color: C.mut)),
      trailing: FilledButton(
          onPressed: () async {
            await joinSupport(context, '${x['fp']}');
            if (context.mounted) await reload();
          },
          child: Text(busy ? 'Vào cùng' : 'Vào hỗ trợ')),
    );
  }
}

class SupportScreen extends StatelessWidget {
  const SupportScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
      'Hỗ trợ',
      DataView(
          path: 'support',
          every: const Duration(seconds: 8),
          onData: (d) => session.setBadge('support', jl(d['live']).where((x) => x['state'] == 'waiting').length),
          builder: (context, d, reload) {
            final live = jl(d['live']), c = d['counts'] as Json;
            final wait = live.where((x) => x['state'] == 'waiting').length;
            return [
              KpiGrid([
                Kpi(wait, 'Đang chờ', color: wait > 0 ? C.warn : C.ink),
                Kpi(live.length - wait, 'Đang hỗ trợ', color: C.ok),
                Kpi(c['today'] as int, 'Yêu cầu hôm nay'),
                Kpi(c['missed7'] as int, 'Bị lỡ (7 ngày)', color: C.bad),
              ]),
              ListPane(title: 'Khách đang xin hỗ trợ', empty: 'Chưa có khách nào xin hỗ trợ.\nKhách bấm «Hỗ trợ» trên máy POS là hiện ngay ở đây.', children: [for (final x in live) SupportTile(x, reload)]),
              ListPane(title: 'Lịch sử hỗ trợ', empty: 'Chưa có yêu cầu nào.', children: [
                for (final x in jl(d['history']))
                  ListTile(
                      onTap: () => open<void>(context, DeviceScreen('${x['fp']}')).then((_) => reload()),
                      title: Text('${x['customer']}'.isEmpty ? 'Máy ${x['code']}' : '${x['customer']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text('${when(x['created'])}${'${x['staff']}'.isEmpty ? '' : ' · ${x['staff']}'}', style: const TextStyle(color: C.mut)),
                      trailing: _result(x)),
              ]),
            ];
          }));

  static Widget _result(Json x) {
    int mins(Object? from) => (((x['ended'] as int) - (from as int)) / 60).floor().clamp(1, 100000);
    return switch (x['state']) {
      'done' => Tag.ok('Đã hỗ trợ ${mins((x['joined'] as int) > 0 ? x['joined'] : x['created'])} phút'),
      'missed' => Tag.bad('Bị lỡ, chờ ${mins(x['created'])} phút'),
      _ => const Tag.warn('Đang mở'),
    };
  }
}
