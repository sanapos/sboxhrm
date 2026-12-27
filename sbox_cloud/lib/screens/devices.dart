import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../ui.dart';
import 'device.dart';

class DeviceTile extends StatelessWidget {
  const DeviceTile(this.d, this.changed, {super.key});
  final Json d;
  final VoidCallback changed;
  @override
  Widget build(BuildContext context) {
    final sub = [if ('${d['customer']}'.isNotEmpty) '${d['customer']}', if ('${d['dealer'] ?? ''}'.isNotEmpty) '${d['dealer']}'].join(' · ');
    final at = d['activated_at'];
    return ListTile(
      onTap: () => open<void>(context, DeviceScreen('${d['fp']}')).then((_) => changed()),
      title: Row(spacing: 8, children: [
        Expanded(child: Text('${d['code']}', style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: .4))),
        Tag.device('${d['status']}'),
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 2, children: [
        Row(spacing: 8, children: [Expanded(child: Text('${d['sn']}', style: const TextStyle(fontSize: 13, color: C.mut))), Online(isOnline(d))]),
        if (sub.isNotEmpty) Text(sub, style: const TextStyle(color: C.mut)),
        Text(at is int && at > 0 ? 'Kích hoạt ${when(at)}' : 'Chưa kích hoạt', style: const TextStyle(color: C.mut)),
      ]),
    );
  }
}

/// Danh sách máy: tìm, lọc, tải thêm khi cuộn. Dùng làm thẻ chính và cả màn mở từ nơi khác.
class DevicesScreen extends StatefulWidget {
  const DevicesScreen({super.key, this.status = '', this.query = '', this.dealer = '', this.title = 'Thiết bị'});
  final String status, query, dealer, title;
  @override
  State<DevicesScreen> createState() => _DevicesScreenState();
}

class _DevicesScreenState extends State<DevicesScreen> {
  late final _q = TextEditingController(text: widget.query);
  final _sc = ScrollController();
  late String _status = widget.status, _dealer = widget.dealer;
  String _owner = '', _net = '';
  /// Số máy online / offline; null khi máy chủ chưa hỗ trợ lọc.
  int? _on, _off;
  List<Json> _items = [], _found = [], _dealers = [], _staff = [];
  bool _more = false, _busy = false;
  Object? _err;
  int _seq = 0;
  Timer? _wait;

  @override
  void initState() {
    super.initState();
    _sc.addListener(() {
      if (_sc.position.extentAfter < 400 && _more && !_busy) _load(more: true);
    });
    _load();
    _filters();
  }

  @override
  void dispose() {
    _wait?.cancel();
    _q.dispose();
    _sc.dispose();
    super.dispose();
  }

  Future<void> _filters() async {
    if (session.staff) return;
    try {
      final j = await session.get('filters', {'dealer': _dealer});
      if (!mounted) return;
      setState(() {
        _dealers = jl(j['dealers']);
        _staff = jl(j['staff']);
      });
    } catch (_) {
      // Không có danh sách lọc thì vẫn tìm được máy.
    }
  }

  Future<void> _load({bool more = false, int? keep}) async {
    final seq = ++_seq;
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final j = await session.get('devices', {
        'q': _q.text.trim(), 'status': _status, 'dealer': _dealer, 'owner': _owner, 'net': _net, 'off': more ? '${_items.length}' : '0',
        if (keep != null) 'n': '${keep.clamp(40, 100)}',
      });
      if (!mounted || seq != _seq) return;
      final got = jl(j['items']);
      setState(() {
        // Máy vừa gọi lên đổi thứ tự giữa hai lần tải: không để trùng dòng.
        final have = {for (final x in more ? _items : const <Json>[]) x['fp']};
        _items = [if (more) ..._items, ...got.where((x) => !have.contains(x['fp']))];
        if (!more) {
          _found = jl(j['found']);
          _on = j['on'] as int?;
          _off = j['off'] as int?;
        }
        _more = j['more'] == true && got.isNotEmpty;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _busy = false;
        _err = e;
      });
    }
  }

  void _typed(String _) {
    _wait?.cancel();
    _wait = Timer(const Duration(milliseconds: 450), () => _load());
    setState(() {});
  }

  Future<void> _claim(Json d) async {
    final hq = session.hq;
    final yes = await ask(context, 'Kích hoạt máy ${d['code']}?', hq ? 'Tổng công ty kích hoạt, không trừ khóa.' : 'Trừ 1 khóa kích hoạt. Máy tự mở khóa trong vài giây.', yes: 'Kích hoạt');
    if (!yes || !mounted) return;
    final r = await act(context, '/device/claim', {'fp': d['fp']});
    if (!mounted) return;
    if (r != null) await open<void>(context, DeviceScreen('${d['fp']}'));
    if (mounted) await _load();
  }

  Future<void> _add() async {
    final hq = session.hq;
    final ok = await formSheet(
        context,
        'Thêm máy bằng số seri và CID',
        const [
          F('sn', 'Số seri', required: true, upper: true),
          F('cid', 'CID eMMC (32 ký tự)', required: true, match: '[0-9A-Fa-f]{32}', matchError: 'CID gồm đúng 32 ký tự 0–9, A–F'),
          F('customer', 'Tên khách hàng'),
          F('phone', 'Số điện thoại', phone: true),
          F('address', 'Địa chỉ'),
          F('note', 'Ghi chú'),
        ],
        hq ? 'Thêm và kích hoạt' : 'Thêm và kích hoạt (trừ 1 khóa)',
        (c, v) async => await act(c, '/device/add', v) != null,
        note: 'Kích hoạt sẵn trước khi máy gọi lên. CID xem trên màn khóa của máy.');
    if (ok && mounted) await _load();
  }

  Future<void> _pickDealer() async {
    final k = await pick(context, 'Lọc theo đại lý', [('', 'Mọi đại lý'), ('0', 'Tổng công ty (chưa gán)'), for (final d in _dealers) ('${d['id']}', '${d['name']}')], current: _dealer);
    if (k == null || !mounted) return;
    setState(() {
      _dealer = k;
      _owner = '';
      _staff = [];
    });
    unawaited(_load());
    unawaited(_filters());
  }

  Future<void> _pickStaff() async {
    final k = await pick(context, 'Lọc theo nhân viên',
        [('', 'Mọi nhân viên'), ('-', 'Chưa gán nhân viên'), for (final s in _staff) ('${s['u']}', s['boss'] == true ? '${s['u']} (chủ đại lý)' : '${s['u']}')], current: _owner);
    if (k == null || !mounted) return;
    setState(() => _owner = k);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [('', 'Tất cả'), ('pending', 'Chờ kích hoạt'), ('active', session.hq ? 'Đã kích hoạt' : 'Đang chạy'), ('blocked', 'Đã khóa'), if (session.hq) ('clone', 'Nghi sao chép')];
    final dealerName = _dealer == '0' ? 'Tổng công ty' : _dealers.where((d) => '${d['id']}' == _dealer).map((d) => '${d['name']}').firstOrNull ?? 'Đại lý';
    final typed = _q.text.trim();
    return Screen(
      widget.title,
      RefreshIndicator(
        onRefresh: _load,
        child: PageList(controller: _sc, children: [
          TextField(
              controller: _q, autocorrect: false, enableSuggestions: false, textInputAction: TextInputAction.search, onChanged: _typed,
              onSubmitted: (_) {
                _wait?.cancel();
                _load();
              },
              decoration: InputDecoration(
                  hintText: 'Mã máy, số seri, tên khách, điện thoại', prefixIcon: const Icon(Icons.search),
                  suffixIcon: _q.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Xóa', icon: const Icon(Icons.close),
                          onPressed: () {
                            _q.clear();
                            _wait?.cancel();
                            _load();
                          }))),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(spacing: 8, children: [
              for (final (k, l) in tabs)
                ChoiceChip(
                    label: Text(l), selected: _status == k, showCheckmark: false,
                    onSelected: (_) {
                      setState(() => _status = k);
                      _load();
                    }),
              if (session.hq) ActionChip(avatar: const Icon(Icons.storefront_outlined, size: 18), label: Text(_dealer.isEmpty ? 'Đại lý' : dealerName), onPressed: _pickDealer),
              if (_staff.isNotEmpty)
                ActionChip(
                    avatar: const Icon(Icons.badge_outlined, size: 18),
                    label: Text(_owner.isEmpty ? 'Nhân viên' : _owner == '-' ? 'Chưa gán' : _owner), onPressed: _pickStaff),
            ]),
          ),
          if (_on != null) ...[
            const SizedBox(height: 10),
            SegmentedButton<String>(
              showSelectedIcon: false,
              style: const ButtonStyle(padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6))),
              segments: [
                for (final (k, l) in [('', 'Mọi máy'), ('on', 'Online $_on'), ('off', 'Offline $_off')])
                  ButtonSegment(value: k, label: FittedBox(fit: BoxFit.scaleDown, child: Text(l, maxLines: 1))),
              ],
              selected: {_net},
              onSelectionChanged: (s) {
                setState(() => _net = s.first);
                _load();
              },
            ),
          ],
          const SizedBox(height: 12),
          if (_found.isNotEmpty)
            Pane(title: 'Máy chờ kích hoạt khớp mã', border: C.acc, children: [
              for (final d in _found) ...[
                Kv('Mã máy', '${d['code']}'),
                Kv('Số seri', '${d['sn']}'),
                Kv('Gọi về', ago(d['last_seen'])),
                const SizedBox(height: 8),
                FilledButton(onPressed: () => _claim(d), child: Text(session.hq ? 'Kích hoạt' : 'Kích hoạt (trừ 1 khóa)')),
              ]
            ]),
          if (_err != null && _items.isEmpty) LoadError('$_err', _load),
          if (_items.isNotEmpty || (_err == null && !_busy && _found.isEmpty))
            ListPane(
                empty: typed.isNotEmpty
                    ? 'Không thấy máy khớp «$typed».${session.can('activate') ? '\nMáy mới chỉ hiện khi gõ đúng đủ 8 ký tự mã máy và máy đã nối mạng ít nhất một lần.' : ''}'
                    : _net == 'on' ? 'Không có máy nào đang online.' : _net == 'off' ? 'Không có máy nào offline.' : 'Không có thiết bị nào.',
                children: [for (final d in _items) DeviceTile(d, () => _load(keep: _items.length))]),
          if (_busy && (_items.isEmpty || _more)) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (_err != null && _items.isNotEmpty) Center(child: TextButton(onPressed: () => _load(more: true), child: const Text('Tải thêm lỗi, bấm để thử lại'))),
        ]),
      ),
      actions: [if (session.can('activate')) IconButton(tooltip: 'Thêm máy', onPressed: _add, icon: const Icon(Icons.add))],
    );
  }
}
