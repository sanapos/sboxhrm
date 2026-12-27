import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../push.dart';
import '../ui.dart';
import 'accounts.dart';
import 'devices.dart';
import 'home.dart';
import 'more.dart';
import 'notices.dart';
import 'support.dart';
import 'system.dart';

/// Khung chính: thanh dưới trên điện thoại, thanh bên trên máy rộng. Hỏi khách xin hỗ trợ mỗi 8 giây khi app đang mở.
class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => ShellState();
}

class ShellState extends State<Shell> with WidgetsBindingObserver {
  int _tab = 0;
  final _seen = <int>{0};
  Timer? _timer, _bell;
  int _waiting = 0;
  Set<String>? _known;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    session.addListener(_changed);
    push.opened.addListener(_opened);
    push.onMessage = _message;
    WidgetsBinding.instance.addPostFrameCallback((_) => _opened());
    _loadMe();
    _timer = Timer.periodic(const Duration(seconds: 8), (_) => _poll());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    session.removeListener(_changed);
    push.opened.removeListener(_opened);
    push.onMessage = null;
    _timer?.cancel();
    _bell?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Chạm vào thông báo: mở đúng màn.
  void _opened() {
    final d = push.opened.value;
    if (d == null || !mounted) return;
    push.opened.value = null;
    if (d['n'] != null) unawaited(readNotice({'tag': '${d['n']}'}));
    _goTo('${d['k']}');
  }

  void _goTo(String kind) {
    if (kind == 'support') return go('support');
    final to = switch (kind) { 'alerts' => const AlertsScreen(), 'logins' => const LoginsScreen(), 'keys' => const KeysScreen(), _ => null };
    if (to == null) return;
    go('more');
    open<void>(context, to);
  }

  /// App đang mở: khách xin hỗ trợ thì hỏi máy chủ ngay (khỏi chờ nhịp 8 giây), loại khác hiện thanh báo.
  void _message(RemoteMessage m) {
    if (!mounted) return;
    final kind = '${m.data['k']}';
    if (kind == 'support') return unawaited(_poll());
    final n = m.notification;
    if (n == null) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text('${n.title}\n${n.body}'), duration: const Duration(seconds: 8), persist: false, backgroundColor: C.accInk,
          action: kind == 'test'
              ? null
              : SnackBarAction(
                  label: 'Xem', textColor: Colors.white,
                  onPressed: () {
                    if (m.data['n'] != null) unawaited(readNotice({'tag': '${m.data['n']}'}));
                    _goTo(kind);
                  })));
    _loadMe();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadMe();
      _poll();
    }
  }

  Future<void> _loadMe() async {
    try {
      final j = await session.get('me');
      if (mounted) session.setMe(j);
    } catch (_) {
      // Màn đang mở tự báo lỗi mạng và có nút thử lại.
    }
  }

  Future<void> _poll() async {
    final st = WidgetsBinding.instance.lifecycleState;
    if (_asking || !session.can('support') || (st != null && st != AppLifecycleState.resumed)) return;
    _asking = true;
    try {
      final live = jl((await session.get('support', {'live': '1'}))['live']);
      if (!mounted) return;
      final waiting = {for (final x in live) if (x['state'] == 'waiting') x['sid'] as String};
      session.setBadge('support', waiting.length);
      // Khách mới xin, hoặc vừa có người vào: máy chủ ghi vào hộp thông báo trong 2 giây, hỏi lại để chuông đổi số.
      if (_known != null && (waiting.length != _waiting || waiting.difference(_known!).isNotEmpty)) {
        _bell?.cancel();
        _bell = Timer(const Duration(seconds: 3), _loadMe);
      }
      _waiting = waiting.length;
      // Loại đã tắt cho cấp của mình thì chỉ hiện số trên mục Hỗ trợ, không kêu.
      final off = (session.me?['notice_off'] as List? ?? const []).cast<String>();
      bool loud(Json x) => !off.contains(session.hq && '${x['dealer']}'.isNotEmpty ? 'support_dl' : 'support');
      final fresh = _known == null ? const <String>{} : waiting.difference(_known!).where((s) => loud(live.firstWhere((x) => x['sid'] == s))).toSet();
      _known = {...?_known, ...waiting};
      if (fresh.isNotEmpty) {
        HapticFeedback.heavyImpact();
        SystemSound.play(SystemSoundType.alert);
        final x = live.firstWhere((e) => fresh.contains(e['sid']));
        final who = '${x['customer']}'.isEmpty ? 'máy ${x['code']}' : '${x['customer']}';
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(
              content: Text('Khách xin hỗ trợ: $who'), duration: const Duration(seconds: 8), persist: false, backgroundColor: C.accInk,
              action: SnackBarAction(label: 'Xem', textColor: Colors.white, onPressed: () => go('support'))));
      }
    } catch (_) {
    } finally {
      _asking = false;
    }
  }

  List<(String, String, IconData, IconData, Widget)> get _tabs => [
        ('home', 'Tổng quan', Icons.dashboard_outlined, Icons.dashboard, HomeScreen(shell: this)),
        ('devices', 'Thiết bị', Icons.point_of_sale_outlined, Icons.point_of_sale, const DevicesScreen()),
        if (session.can('support')) ('support', 'Hỗ trợ', Icons.support_agent_outlined, Icons.support_agent, const SupportScreen()),
        ('more', 'Thêm', Icons.menu, Icons.menu, const MoreScreen()),
      ];

  void go(String key) {
    if (!mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    final i = _tabs.indexWhere((t) => t.$1 == key);
    if (i >= 0) {
      setState(() {
        _tab = i;
        _seen.add(i);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabs = _tabs;
    if (_tab >= tabs.length) _tab = 0;
    Widget icon((String, String, IconData, IconData, Widget) t, bool on) {
      final n = t.$1 == 'support' ? session.badge('support') : t.$1 == 'more' ? session.badge('alerts') + session.badge('logins') : 0;
      return Badge(isLabelVisible: n > 0, label: Text('$n'), backgroundColor: C.bad, child: Icon(on ? t.$4 : t.$3));
    }

    // Màn nào mở rồi thì giữ nguyên trạng thái; màn chưa mở thì chưa tải.
    final body = IndexedStack(index: _tab, children: [
      for (var i = 0; i < tabs.length; i++) TickerMode(enabled: i == _tab, child: _seen.contains(i) ? KeyedSubtree(key: ValueKey(tabs[i].$1), child: tabs[i].$5) : const SizedBox()),
    ]);
    void sel(int i) {
      if (tabs[i].$1 == 'support') ScaffoldMessenger.of(context).hideCurrentSnackBar();
      setState(() {
        _tab = i;
        _seen.add(i);
      });
    }
    final size = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (did, _) {
        if (!did) sel(0);
      },
      child: size.width >= 720
          ? Scaffold(
              body: SafeArea(
                child: Row(children: [
                  NavigationRail(
                      selectedIndex: _tab, onDestinationSelected: sel, labelType: NavigationRailLabelType.all,
                      destinations: [for (final t in tabs) NavigationRailDestination(icon: icon(t, false), selectedIcon: icon(t, true), label: Text(t.$2))]),
                  const VerticalDivider(width: 1, color: C.line),
                  Expanded(child: body),
                ]),
              ),
            )
          : Scaffold(
              body: body,
              bottomNavigationBar: DecoratedBox(
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: C.line))),
                child: NavigationBar(
                    selectedIndex: _tab, onDestinationSelected: sel,
                    destinations: [for (final t in tabs) NavigationDestination(icon: icon(t, false), selectedIcon: icon(t, true), label: t.$2)]),
              ),
            ),
    );
  }
}
