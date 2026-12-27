import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../ui.dart';

/// Mở màn điều khiển máy khách (trang SBOX Hỗ trợ). Vé vào nằm trong đường dẫn máy chủ vừa cấp.
Future<bool> joinSupport(BuildContext context, String fp) async {
  final r = await act(context, '/device/support', {'fp': fp}, quiet: true);
  if (r == null) return false;
  final url = Uri.parse('${r['to']}');
  var ok = false;
  try {
    ok = await launchUrl(url, mode: LaunchMode.inAppBrowserView) || await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) toast(context, 'Không mở được trình duyệt trên điện thoại này.', bad: true);
  return true;
}

class DeviceScreen extends StatelessWidget {
  const DeviceScreen(this.fp, {super.key});
  final String fp;

  @override
  Widget build(BuildContext context) => Screen('Chi tiết thiết bị', DataView(path: 'device', query: {'fp': fp}, every: const Duration(seconds: 12), builder: _build));

  List<Widget> _build(BuildContext context, Json j, Future<void> Function() reload) {
    final d = j['device'] as Json;
    final a = {...(j['actions'] as List).cast<String>()};
    final code = '${d['code']}', status = '${d['status']}';

    Future<void> run(String path, Json body, {String? title, String text = '', String yes = 'Đồng ý', bool danger = false, bool leave = false}) async {
      if (title != null && !await ask(context, title, text, yes: yes, danger: danger)) return;
      if (!context.mounted) return;
      final r = await act(context, path, {'fp': fp, ...body}, done: leave ? 'Đã xóa máy' : null);
      if (!context.mounted) return;
      if (r != null && leave) {
        Navigator.of(context).pop();
      } else {
        await reload();
      }
    }

    Future<void> cmd(int op, String title, String text, {bool danger = false}) => run('/device/cmd', {'op': op}, title: title, text: text, yes: 'Gửi lệnh', danger: danger);

    Future<void> edit() async {
      final ok = await formSheet(
          context,
          'Thông tin khách hàng',
          [
            F('customer', 'Tên khách hàng', value: '${d['customer']}'),
            F('phone', 'Số điện thoại', value: '${d['phone']}', phone: true),
            F('address', 'Địa chỉ', value: '${d['address']}'),
            F('note', 'Ghi chú', value: '${d['note']}'),
          ],
          'Lưu',
          (c, v) async => await act(c, '/device/info', {'fp': fp, ...v}, done: 'Đã lưu thông tin khách hàng') != null);
      if (ok && context.mounted) await reload();
    }

    return [
      Pane(children: [
        Row(children: [
          Expanded(child: Text(code, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: .6))),
          Tag.device(status),
        ]),
        const SizedBox(height: 6),
        Kv('Số seri', orDash(d['sn']), copy: true),
        Kv('Mã máy', orDash(code), copy: true),
        if (d.containsKey('dealer')) Kv('Đại lý', '${d['dealer']}'.isEmpty ? 'Tổng công ty' : '${d['dealer']}'),
        if ('${d['owner']}'.isNotEmpty) Kv('Nhân viên giữ', '${d['owner']}'),
        Kv('Gọi về gần nhất', '${ago(d['last_seen'])}\n${when(d['last_seen'])}'),
        Kv('Kích hoạt', d['activated_at'] == 0 ? '—' : '${when(d['activated_at'])}${'${d['activated_by']}'.isEmpty ? '' : '\nbởi ${d['activated_by']}'}'),
        if (a.intersection({'activate', 'claim', 'unlock', 'block'}).isNotEmpty) const SizedBox(height: 8),
        if (a.contains('activate'))
          FilledButton(onPressed: () => run('/device/activate', {}, title: 'Kích hoạt máy $code?', text: 'Tổng công ty kích hoạt, không trừ khóa.', yes: 'Kích hoạt'), child: const Text('Kích hoạt')),
        if (a.contains('claim'))
          FilledButton(onPressed: () => run('/device/claim', {}, title: 'Kích hoạt máy $code?', text: 'Trừ 1 khóa kích hoạt.', yes: 'Kích hoạt'), child: const Text('Kích hoạt (trừ 1 khóa)')),
        if (a.contains('unlock'))
          FilledButton(onPressed: () => run('/device/activate', {}, title: 'Mở khóa máy $code?', text: 'Không trừ khóa kích hoạt. Máy tự mở sau 2–3 phút khi có mạng.', yes: 'Mở khóa'), child: const Text('Mở khóa máy')),
        if (a.contains('block'))
          Padding(
            padding: EdgeInsets.only(top: a.contains('activate') || a.contains('claim') ? 8 : 0),
            child: OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: C.bad),
                onPressed: () => run('/device/block', {}, title: 'Khóa máy $code?', text: 'Máy tự khóa sau khoảng 2–3 phút khi có mạng, khách không bán hàng được cho tới khi mở khóa.', yes: 'Khóa máy', danger: true),
                child: const Text('Khóa máy')),
          ),
      ]),
      Pane(title: 'Khách hàng', trailing: a.contains('edit') ? TextButton(onPressed: edit, child: const Text('Sửa')) : null, children: [
        Kv('Tên', orDash(d['customer'])),
        if ('${d['phone']}'.isEmpty)
          const Kv('Điện thoại', '—')
        else
          Row(children: [
            Expanded(child: Kv('Điện thoại', '${d['phone']}')),
            IconButton(tooltip: 'Gọi', color: C.accInk, icon: const Icon(Icons.call_outlined), onPressed: () => launchUrl(Uri(scheme: 'tel', path: '${d['phone']}'))),
          ]),
        Kv('Địa chỉ', orDash(d['address'])),
        Kv('Ghi chú', orDash(d['note'])),
      ]),
      if (a.contains('support')) ..._support(context, j['support'] as Json, code, reload),
      if (a.contains('gms'))
        Pane(title: a.contains('tech') ? 'Kỹ thuật' : 'Dịch vụ Google', children: [
          if (a.contains('tech')) ..._tech(context, j['state'] as Json, cmd, () async {
            final ok = await formSheet(context, 'Tạo khóa màn hình', const [F('pin', 'Mã PIN 4–6 số', required: true, number: true, match: '[0-9]{4,6}', matchError: 'Mã PIN gồm 4–6 chữ số')], 'Gửi lệnh',
                (c, v) async => await act(c, '/device/cmd', {'fp': fp, 'op': 4, 'pin': v['pin']}) != null,
                note: 'Nếu máy đang có khóa, máy khởi động lại một lần rồi mới đặt mã mới.');
            if (ok && context.mounted) await reload();
          })
          else
            const Text('Máy có sẵn CH Play nhưng mặc định tắt. Bật khi khách cần cài app từ CH Play (ROM 12 trở lên). Máy nhận lệnh trong 2–3 phút khi có mạng.', style: TextStyle(color: C.mut, height: 1.4)),
          const SizedBox(height: 10),
          Row(spacing: 10, children: [
            Expanded(child: OutlinedButton(onPressed: () => cmd(6, 'Bật dịch vụ Google?', 'Bật CH Play. Máy cần tài khoản Google để cài app.'), child: const Text('Bật Google'))),
            Expanded(child: OutlinedButton(onPressed: () => cmd(7, 'Tắt dịch vụ Google?', 'Máy sẽ không cài được app từ CH Play.', danger: true), child: const Text('Tắt Google'))),
          ]),
          for (final c in jl(j['cmds'])) _Cmd(c),
        ]),
      if (a.contains('setsn')) _setsn(context, j['setsn'] as Json?, d, run, reload),
      if (a.contains('assign') || a.contains('reassign'))
        Pane(title: 'Đại lý và nhân viên', children: [
          if (a.contains('assign'))
            OutlinedButton(
                onPressed: () async {
                  List<Json> ds;
                  try {
                    ds = jl((await session.get('filters'))['dealers']);
                  } catch (e) {
                    if (context.mounted) toast(context, '$e', bad: true);
                    return;
                  }
                  if (!context.mounted) return;
                  final cur = '${d['dealer_id'] ?? ''}';
                  final k = await pick(context, 'Chuyển máy sang', [('', 'Tổng công ty (không gán)'), for (final x in ds) ('${x['id']}', '${x['name']}')], current: cur);
                  if (k == null || k == cur || !context.mounted) return;
                  final to = k.isEmpty ? 'tổng công ty' : '${ds.firstWhere((x) => '${x['id']}' == k)['name']}';
                  await run('/device/assign', {'dealer': k}, title: 'Chuyển máy sang $to?', text: 'Không trừ, không hoàn khóa của đại lý nào.', yes: 'Chuyển');
                },
                child: Text('${d['dealer']}'.isEmpty ? 'Gán đại lý' : 'Chuyển đại lý')),
          if (a.contains('assign') && a.contains('reassign')) const SizedBox(height: 8),
          if (a.contains('reassign'))
            OutlinedButton(
                onPressed: () async {
                  final k = await pick(context, 'Nhân viên giữ máy', [('', 'Không gán (chủ đại lý trực tiếp)'), for (final s in jl(j['staff'])) if (s['active'] == true) ('${s['u']}', s['boss'] == true ? '${s['u']} (chủ đại lý)' : '${s['u']}')],
                      current: '${d['owner']}');
                  if (k == null || k == d['owner'] || !context.mounted) return;
                  await run('/device/reassign', {'owner': k});
                },
                child: const Text('Đổi nhân viên giữ máy')),
        ]),
      Pane(title: 'Thông tin máy', children: [
        Kv('CID eMMC', orDash(d['cid']), copy: true, mono: true),
        Kv('Vân tay', '${d['fp']}', copy: true, mono: true),
        Kv('Lần đầu thấy', when(d['first_seen'])),
        Kv('Số lần gọi', '${d['seen_count']}'),
      ]),
      if (jl(j['ips']).isNotEmpty)
        ListPane(title: 'Địa chỉ mạng gọi về', children: [for (final x in jl(j['ips'])) ListTile(dense: true, title: Text('${x['ip']}'), subtitle: Text('${x['hits']} lượt · ${ago(x['last'])}'))]),
      ListPane(title: 'Lịch sử thiết bị', empty: 'Chưa có lịch sử.', children: [
        for (final h in jl(j['history']))
          ListTile(dense: true, title: Text('${h['action']}', style: const TextStyle(fontWeight: FontWeight.w600)), subtitle: Text('${when(h['ts'])} · ${h['actor']}\n${h['detail']}'))
      ]),
      if (a.contains('delete'))
        TextButton(
            style: TextButton.styleFrom(foregroundColor: C.bad, minimumSize: const Size(48, 48)),
            onPressed: () => run('/device/delete', {}, title: 'Xóa máy $code khỏi CLOUD?', text: 'Xóa hẳn hồ sơ máy và thông tin khách hàng, không lấy lại được. Khóa đại lý đã trừ cho máy này được hoàn lại.', yes: 'Xóa', danger: true, leave: true),
            child: const Text('Xóa thiết bị')),
    ];
  }

  List<Widget> _support(BuildContext context, Json s, String code, Future<void> Function() reload) {
    final live = s['live'] == true;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (s['enabled'] != true) return const [Pane(title: 'Hỗ trợ từ xa', children: [Text('Máy chủ chưa bật hỗ trợ từ xa.', style: TextStyle(color: C.mut))])];
    return [
      Pane(title: 'Hỗ trợ từ xa', border: live ? C.acc : null, children: [
        if (live) ...[
          Text('Khách bấm «Hỗ trợ» ${ago(s['since'])}${'${s['staff']}'.isEmpty ? '' : ' · ${s['staff']} đang hỗ trợ'}.'),
          const SizedBox(height: 10),
          FilledButton.icon(
              onPressed: () async {
                await joinSupport(context, fp);
                if (context.mounted) await reload();
              },
              icon: const Icon(Icons.support_agent), label: Text('${s['staff']}'.isEmpty ? 'Vào hỗ trợ' : 'Vào cùng')),
        ] else
          const Text('Khách chưa bấm «Hỗ trợ». Nhờ khách mở app SBOX Hỗ trợ trên máy và bấm «Hỗ trợ», nút vào máy sẽ tự hiện ở đây.', style: TextStyle(color: C.mut, height: 1.4)),
        const SizedBox(height: 10),
        OutlinedButton.icon(onPressed: () => _invite(context, code, reload), icon: const Icon(Icons.link), label: const Text('Tạo link cho người khác vào')),
        for (final v in jl(s['invites']))
          Row(children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('${when(v['created'])} · ${v['by']}\n${v['exp'] == 0 ? 'Không hết hạn' : 'Hết hạn ${when(v['exp'])}'} · dùng ${v['used']} lần', style: const TextStyle(fontSize: 13, height: 1.4)),
              ),
            ),
            if (v['ok'] == true)
              TextButton(
                  style: TextButton.styleFrom(foregroundColor: C.bad),
                  onPressed: () async {
                    if (!await ask(context, 'Thu hồi link này?', 'Người đang giữ link sẽ không vào máy được nữa.', yes: 'Thu hồi', danger: true) || !context.mounted) return;
                    await act(context, '/device/invite/revoke', {'fp': fp, 'th': v['th']});
                    if (context.mounted) await reload();
                  },
                  child: const Text('Thu hồi'))
            else
              Tag.bad((v['revoked'] as int) > 0 && (v['revoked'] as int) <= now ? 'Đã thu hồi' : 'Hết hạn'),
          ]),
      ]),
    ];
  }

  Future<void> _invite(BuildContext context, String code, Future<void> Function() reload) async {
    Json? made;
    await formSheet(
        context,
        'Tạo link hỗ trợ',
        const [
          F('ttl', 'Thời hạn', value: '7200', options: [('1800', '30 phút'), ('3600', '1 giờ'), ('7200', '2 giờ'), ('14400', '4 giờ'), ('28800', '8 giờ'), ('86400', '24 giờ'), ('604800', '7 ngày'), ('2592000', '30 ngày'), ('0', 'Không hết hạn')]),
        ],
        'Tạo link',
        (c, v) async => (made = await act(c, '/device/invite', {'fp': fp, ...v}, done: 'Đã tạo link')) != null,
        note: 'Người nhận bấm link là vào được máy này mà không cần tài khoản, khi khách bấm đồng ý trên máy. Lộ link thì bấm «Thu hồi».');
    final tok = Uri.tryParse('${made?['to'] ?? ''}')?.queryParameters['invite_tok'];
    if (tok == null || !context.mounted) return;
    final link = '$apiBase/invite?t=$tok';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 640),
      builder: (d) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 12, children: [
          Text('Link hỗ trợ máy $code', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
          Center(child: Image.network('$apiBase/qr?t=$tok&fmt=png', width: 220, height: 220, errorBuilder: (_, _, _) => const SizedBox.shrink())),
          Text(link, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(color: C.mut, fontSize: 13)),
          FilledButton.icon(
              onPressed: () {
                final box = d.findRenderObject() as RenderBox?;
                SharePlus.instance.share(ShareParams(
                    text: 'Link hỗ trợ từ xa máy $code: $link', sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & Size(box.size.width, 1)));
              },
              icon: const Icon(Icons.share_outlined), label: const Text('Gửi link')),
          OutlinedButton.icon(
              onPressed: () {
                copyText(context, link);
                Navigator.pop(d);
              },
              icon: const Icon(Icons.copy), label: const Text('Sao chép link')),
        ]),
      ),
    );
    if (context.mounted) await reload();
  }

  List<Widget> _tech(BuildContext context, Json s, Future<void> Function(int, String, String, {bool danger}) cmd, VoidCallback pin) => [
        if (s['at'] == 0)
          const Text('Máy chưa báo trạng thái (cần bản ROM 5 trở lên).', style: TextStyle(color: C.mut))
        else ...[
          Kv('Kết nối', s['online'] == true ? 'Đang gọi về đều' : 'Không gọi về hơn 6 phút (tắt, mất mạng hoặc đang ở chế độ nạp)'),
          Kv('Cổng ADB', s['adb'] == 1 ? 'Đang bật' : s['adb'] == 0 ? 'Đang tắt' : 'Không rõ'),
          if (s['screen_lock'] != null) Kv('Khóa màn hình', s['screen_lock'] == 1 ? 'Có' : 'Không'),
          Kv('Bản ROM', s['locked_rom'] == true ? 'Bản khách (khóa ADB)' : 'Bản thử'),
          Kv('Máy báo lúc', when(s['at'])),
        ],
        const SizedBox(height: 10),
        Row(spacing: 10, children: [
          Expanded(child: OutlinedButton(onPressed: () => cmd(1, 'Mở cổng ADB?', 'Máy nhận lệnh trong 2–3 phút khi có mạng.'), child: const Text('Mở ADB'))),
          Expanded(child: OutlinedButton(onPressed: () => cmd(2, 'Tắt cổng ADB?', 'Máy nhận lệnh trong 2–3 phút khi có mạng.'), child: const Text('Tắt ADB'))),
        ]),
        const SizedBox(height: 8),
        Row(spacing: 10, children: [
          Expanded(child: OutlinedButton(onPressed: pin, child: const Text('Đặt mã PIN'))),
          Expanded(child: OutlinedButton(onPressed: () => cmd(5, 'Xóa khóa màn hình?', 'Máy sẽ khởi động lại.', danger: true), child: const Text('Xóa mã PIN'))),
        ]),
        const SizedBox(height: 8),
        OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: C.bad),
            onPressed: () => cmd(3, 'Đưa máy vào chế độ nạp?', 'Máy tắt màn hình và chờ cắm USB vào máy tính chạy SBOX SOFT. Khách không dùng được máy cho tới khi khởi động lại.', danger: true),
            child: const Text('Vào chế độ nạp ROM (EDL)')),
      ];

  Widget _setsn(BuildContext context, Json? job, Json d, Future<void> Function(String, Json, {String? title, String text, String yes, bool danger, bool leave}) run, Future<void> Function() reload) => Pane(title: 'Đổi số seri từ xa', children: [
        if (job != null) ...[
          Text('Đang đổi sang ${job['sn']}. ${job['sent'] == 0 ? 'Chờ máy nhận lệnh (2–3 phút khi có mạng).' : 'Máy đã nhận lúc ${when(job['sent'])}.'}'),
          const SizedBox(height: 10),
          OutlinedButton(style: OutlinedButton.styleFrom(foregroundColor: C.bad), onPressed: () => run('/device/setsn/cancel', {}, title: 'Hủy lệnh đổi số seri?', yes: 'Hủy lệnh', danger: true), child: const Text('Hủy lệnh')),
        ] else ...[
          const Text('Đổi được cả khi máy khóa ADB và EDL. Dữ liệu máy được dời theo, không trừ khóa.', style: TextStyle(color: C.mut, height: 1.4)),
          const SizedBox(height: 10),
          OutlinedButton(
              onPressed: () async {
                final ok = await formSheet(context, 'Đổi số seri', [F('sn', 'Số seri mới', required: true, upper: true, match: '[A-Za-z0-9]{8,20}', matchError: '8–20 chữ và số', hint: '${d['sn']}')], 'Gửi lệnh đổi',
                    (c, v) async => await act(c, '/device/setsn', {'fp': fp, 'sn': '${v['sn']}'.toUpperCase()}) != null,
                    note: 'Máy khóa màn hình trong ít phút rồi tự mở lại với số seri mới.');
                if (ok && context.mounted) await reload();
              },
              child: const Text('Đổi số seri')),
        ],
      ]);
}

class _Cmd extends StatelessWidget {
  const _Cmd(this.c);
  final Json c;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text('${c['label']}\n${when(c['created'])} · ${c['actor']}', style: const TextStyle(fontSize: 13, height: 1.4))),
          const SizedBox(width: 8),
          switch (c['state']) {
            'ok' => const Tag.ok('Đã làm'),
            'sent' => const Tag.info('Máy đã nhận'),
            'wait' => const Tag.warn('Chờ máy nhận'),
            'cancel' => const Tag('Đã thay', C.mut, C.bg),
            _ => const Tag.bad('Hết hạn'),
          },
        ]),
      );
}
