import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../remote/link.dart';
import '../remote/view.dart';
import '../ui.dart';

const _bg = Color(0xFF0F161D), _bar = Color(0xFF1A242E), _fg = Color(0xFFEAF0F4), _dim = Color(0xFF9FB0BD);

const _colors = {'red': Color(0xFFE53935), 'yellow': Color(0xFFFFC107), 'blue': Color(0xFF1E88E5), 'green': Color(0xFF43A047)};
const _colorNames = {'red': 'Đỏ', 'yellow': 'Vàng', 'blue': 'Xanh dương', 'green': 'Xanh lá'};

const _qualities = [
  ('auto', 'Tự động'),
  ('sharp', 'Nét (chữ rõ nhất)'),
  ('smooth', 'Mượt'),
  ('balanced', 'Cân bằng'),
  ('eco', 'Tiết kiệm (mạng yếu)'),
];

const _phrases = [
  'Bạn vui lòng chờ một chút, mình đang kiểm tra máy.',
  'Bạn bấm vào chỗ khoanh đỏ trên màn hình giúp mình.',
  'Bạn đừng tắt máy hoặc rút điện trong lúc mình xử lý nhé.',
  'Đã xong rồi, bạn dùng thử lại giúp mình nhé.',
];

/// Xem và điều khiển máy khách ngay trong app.
/// [page]: đường dẫn vào hỗ trợ máy chủ vừa cấp. [again]: xin vé mới khi phiên cũ đã đóng.
class RemoteScreen extends StatefulWidget {
  const RemoteScreen(this.page, {super.key, this.again, this.link});
  final Uri page;
  final Future<Uri?> Function(BuildContext context)? again;

  /// Bộ thử đưa đường nối riêng vào.
  final RemoteLink? link;
  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> with WidgetsBindingObserver, TickerProviderStateMixin {
  static bool _hinted = false;

  late RemoteLink link;
  final view = PicView();
  late final TouchPad pad;
  final _marks = _Marks();
  late final AnimationController _fade = AnimationController(vsync: this, duration: const Duration(seconds: 1))..addListener(_marks.tick);
  late final AnimationController _zoomAnim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));

  bool _typing = false, _pen = false, _landed = false;
  String _color = 'red';

  /// Màn điện thoại: null = theo máy khách, true = ngang, false = dọc.
  bool? _wide;
  bool? _wideNow;
  bool _hint = false;
  Timer? _hintTimer;
  Offset _last = const Offset(.5, .5);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    pad = TouchPad(
      view: view,
      sdk: () => link.sdk,
      send: (c, a) async {
        final (ok, _, why) = await link.tryCmd(c, a, quiet: c == 'touch');
        // Mất mạng giữa chừng không có nghĩa là máy khách không kéo được.
        return ok || c != 'touch' || !why.contains('Android 8');
      },
      onHold: HapticFeedback.mediumImpact,
      onTouch: (r) {
        _last = r;
        _marks.ring(r, C.acc);
        _run();
        _resetTyping();
      },
      draw: () => _pen ? _stroke : null,
    );
    _open(widget.link ?? RemoteLink(widget.page));
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _open(RemoteLink l) {
    link = l
      ..onError = _oops
      ..addListener(_changed);
    l.start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    link.removeListener(_changed);
    link.dispose();
    pad.dispose();
    _typeTimer?.cancel();
    _penTimer?.cancel();
    _noteTimer?.cancel();
    _hintTimer?.cancel();
    _fade.dispose();
    _zoomAnim.dispose();
    _marks.dispose();
    view.dispose();
    _text.dispose();
    _focus.dispose();
    SystemChrome.setPreferredOrientations(const []);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: SystemUiOverlay.values);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) link.pause();
    if (s == AppLifecycleState.resumed) {
      link.resume();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  void _changed() {
    if (!mounted) return;
    if (!_landed && link.size != null) {
      _landed = true;
      if (!_hinted) {
        _hinted = _hint = true;
        _hintTimer = Timer(const Duration(seconds: 6), () {
          if (mounted) setState(() => _hint = false);
        });
      }
    }
    if (link.state == LinkState.ended || link.state == LinkState.denied) {
      _typing = _pen = false;
      _focus.unfocus();
    }
    setState(() {});
    _turnPhone();
  }

  /// Máy khách ngang (T1, D1…) thì xoay luôn màn điện thoại cho hình to nhất.
  void _turnPhone() {
    if (link.size == null || MediaQuery.sizeOf(context).shortestSide >= 600) return;
    final want = _wide ?? link.size!.width > link.size!.height;
    if (want == _wideNow) return;
    _wideNow = want;
    SystemChrome.setPreferredOrientations(
        want ? const [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : const [DeviceOrientation.portraitUp]);
  }

  DateTime _lastOops = DateTime(0);
  void _oops(String text) {
    if (!mounted || DateTime.now().difference(_lastOops).inSeconds < 2) return;
    _lastOops = DateTime.now();
    _say(text, bad: true);
  }

  String _note = '';
  bool _noteBad = false;
  Timer? _noteTimer;
  void _say(String text, {bool bad = false}) {
    _noteTimer?.cancel();
    setState(() {
      _note = text;
      _noteBad = bad;
    });
    _noteTimer = Timer(Duration(seconds: bad ? 4 : 2), () {
      if (mounted) setState(() => _note = '');
    });
  }

  void _run() {
    if (!_fade.isAnimating) _fade.repeat();
    _marks.onIdle = _fade.stop;
  }

  // ---- phóng to ----
  void _zoomTo(double z, Offset at) {
    final z0 = view.zoom;
    final c0 = view.ratio(Offset(view.box.width / 2, (view.box.height - view.inset) / 2));
    final curve = CurvedAnimation(parent: _zoomAnim, curve: Curves.easeOutCubic);
    void step() => view.focus(Offset.lerp(c0, at, curve.value)!, z0 + (z - z0) * curve.value);
    _zoomAnim
      ..stop()
      ..reset()
      ..addListener(step)
      ..forward().whenCompleteOrCancel(() {
        _zoomAnim.removeListener(step);
        curve.dispose();
      });
  }

  // ---- vẽ chỉ chỗ cho khách ----
  int _strokeId = 0;
  final _queue = <List<double>>[];
  Timer? _penTimer;
  bool _penStart = true;

  void _guide(Json a) => link.cmd('annotate', a);
  static List<double> _r4(Offset r) => [(r.dx * 10000).round() / 10000, (r.dy * 10000).round() / 10000];

  void _stroke(int phase, Offset r) {
    switch (phase) {
      case 0:
        _strokeId++;
        _penStart = true;
        _queue
          ..clear()
          ..add(_r4(r));
        _marks.begin(r, _colors[_color]!);
        _run();
      case 1 || 2:
        _queue.add(_r4(r));
        _marks.add(r);
        if (phase == 2) {
          _marks.end();
          _penTimer?.cancel();
          _penTimer = null;
          _flush();
        } else {
          _penTimer ??= Timer(const Duration(milliseconds: 50), () {
            _penTimer = null;
            _flush();
          });
        }
      case 3:
        final p = _r4(r);
        _guide({'op': 'point', 'x': p[0], 'y': p[1], 'color': _color});
        _marks.ring(r, _colors[_color]!);
        _run();
    }
  }

  void _flush() {
    if (_queue.isEmpty) return;
    _guide({'op': 'stroke', 'id': _strokeId, 'start': _penStart, 'pts': [..._queue], 'color': _color, 'width': 6});
    _penStart = false;
    _queue.clear();
  }

  // ---- gõ chữ: gửi phần vừa đổi, chữ hiện ngay trên máy khách ----
  final _text = TextEditingController();
  final _focus = FocusNode();
  Timer? _typeTimer;
  Future<void>? _sending;
  String _sent = '';

  void _resetTyping() {
    if (!_typing || (_text.text.isEmpty && _sent.isEmpty)) return;
    _typeTimer?.cancel();
    _sent = '';
    _text.clear();
  }

  void _typed([_]) {
    _typeTimer?.cancel();
    _typeTimer = Timer(const Duration(milliseconds: 90), _pushText);
  }

  Future<void> _pushText() => _sending ??= _pushLoop().whenComplete(() => _sending = null);

  Future<void> _pushLoop() async {
    while (mounted && _text.text != _sent) {
      final now = _text.text;
      final a = _sent.runes.toList(), b = now.runes.toList();
      var i = 0;
      while (i < a.length && i < b.length && a[i] == b[i]) {
        i++;
      }
      final before = _sent;
      final (ok, _, _) = await link.tryCmd('text', {'text': String.fromCharCodes(b.sublist(i)), 'backspace': a.length - i, 'append': true});
      // Vừa bấm sang ô khác trong lúc gửi: ô gõ đã xoá trắng, không tính tiếp theo chữ cũ.
      if (!ok || _sent != before) return;
      _sent = now;
    }
  }

  Future<void> _enter() async {
    _typeTimer?.cancel();
    await _pushText();
    _resetTyping();
    await link.cmd('key', {'name': 'enter'});
  }

  Future<void> _erase() async {
    if (_text.text.isNotEmpty) {
      _text.text = _text.text.characters.skipLast(1).toString();
      _text.selection = TextSelection.collapsed(offset: _text.text.length);
      return _typed();
    }
    await link.cmd('text', {'text': '', 'backspace': 1, 'append': true});
  }

  void _setTyping(bool on) {
    setState(() {
      _typing = on;
      if (on) _pen = false;
    });
    if (on) {
      _text.clear();
      _sent = '';
      _focus.requestFocus();
    } else {
      _focus.unfocus();
    }
  }

  void _key(String k) => link.cmd('key', {'name': k});

  // ---- rời màn ----
  Future<void> _leave() async {
    if (_typing) return _setTyping(false);
    if (_pen) return setState(() => _pen = false);
    if (link.state == LinkState.live) {
      final r = await _sheet<String>('Rời màn hỗ trợ', (d) => [
            _item(d, Icons.logout, 'Rời màn hình', 'Phiên vẫn mở, vào lại được', 'leave'),
            _item(d, Icons.stop_circle_outlined, 'Kết thúc phiên hỗ trợ', 'Máy khách thôi chia sẻ màn hình', 'end', color: C.bad),
          ]);
      if (r == null || !mounted) return;
      if (r == 'end') await link.tryCmd('supportend', const {}, quiet: true).timeout(const Duration(seconds: 4), onTimeout: () => (false, null, ''));
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _again() async {
    final to = await widget.again?.call(context);
    if (to == null || !mounted) return;
    final old = link..removeListener(_changed);
    // Đóng đường cũ trước: hai đường dùng chung một bộ giải mã.
    old.dispose();
    setState(() => _open(RemoteLink(to)));
  }

  // ---- bảng chọn ----
  Future<T?> _sheet<T>(String title, List<Widget> Function(BuildContext d) build) {
    final all = MediaQuery.sizeOf(context);
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: BoxConstraints(maxWidth: 560, maxHeight: all.height * .92),
      builder: (d) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(d).bottom),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 16), children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700))),
          ...build(d),
        ]),
      ),
    );
  }

  Widget _item(BuildContext d, IconData i, String t, String? sub, String v, {Color? color}) => ListTile(
      leading: Icon(i, color: color ?? C.accInk), title: Text(t, style: TextStyle(color: color)), subtitle: sub == null ? null : Text(sub), onTap: () => Navigator.pop(d, v));

  Future<void> _more() async {
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final q = _qualities.firstWhere((x) => x.$1 == link.quality).$2;
    final r = await _sheet<String>(link.name.isEmpty ? 'Máy khách' : link.name, (d) => [
          _item(d, Icons.chat_bubble_outline, 'Gửi lời nhắn lên màn khách', null, 'msg'),
          _item(d, Icons.apps, 'Mở ứng dụng trên máy khách', null, 'apps'),
          _item(d, Icons.hd_outlined, 'Chất lượng hình', q, 'quality'),
          _item(d, Icons.screen_rotation_outlined, portrait ? 'Xoay ngang điện thoại này' : 'Xoay dọc điện thoại này', null, 'phone'),
          _item(d, Icons.screen_rotation_alt_outlined, 'Xoay màn máy khách', null, 'rotate'),
          _item(d, Icons.notifications_none, 'Kéo thanh thông báo của máy khách', null, 'notifications'),
          _item(d, Icons.tune, 'Mở cài đặt nhanh của máy khách', null, 'quick_settings'),
          _item(d, Icons.open_in_browser, 'Mở bản đầy đủ trong trình duyệt', 'Gửi tệp, cài ứng dụng, nghe tiếng máy khách', 'web'),
          _item(d, Icons.stop_circle_outlined, 'Kết thúc phiên hỗ trợ', null, 'end', color: C.bad),
        ]);
    if (!mounted || r == null) return;
    switch (r) {
      case 'msg':
        await _message();
      case 'apps':
        await _apps();
      case 'quality':
        final v = await _sheet<String>('Chất lượng hình', (d) => [
              for (final (k, l) in _qualities)
                ListTile(title: Text(l), trailing: k == link.quality ? const Icon(Icons.check, color: C.accInk) : null, onTap: () => Navigator.pop(d, k)),
            ]);
        if (v != null) link.setQuality(v);
      case 'phone':
        _wide = portrait;
        _turnPhone();
      case 'rotate':
        final v = await _sheet<String>('Xoay màn máy khách', (d) => [
              _item(d, Icons.stay_current_landscape, 'Ngang', null, 'landscape'),
              _item(d, Icons.stay_current_portrait, 'Dọc', null, 'portrait'),
              _item(d, Icons.screen_rotation_outlined, 'Tự xoay như ban đầu', null, 'auto'),
            ]);
        if (v != null) await link.cmd('rotate', {'mode': v});
      case 'web':
        try {
          await launchUrl(widget.page, mode: LaunchMode.externalApplication);
        } catch (_) {
          _oops('Không mở được trình duyệt trên điện thoại này.');
        }
      case 'end':
        if (!await ask(context, 'Kết thúc phiên hỗ trợ?', 'Máy khách thôi chia sẻ màn hình. Muốn hỗ trợ lại thì khách bấm «Hỗ trợ» lần nữa.', yes: 'Kết thúc', danger: true)) return;
        await link.cmd('supportend', const {});
        if (mounted) Navigator.of(context).pop();
      default:
        _key(r);
    }
  }

  Future<void> _message() async {
    final c = TextEditingController();
    final t = await _sheet<String>('Lời nhắn cho khách', (d) => [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(children: [
              Expanded(
                  child: TextField(
                      controller: c, maxLength: 300, minLines: 1, maxLines: 3, textCapitalization: TextCapitalization.sentences,
                      decoration: const InputDecoration(hintText: 'Gõ lời nhắn', counterText: ''), onSubmitted: (v) => Navigator.pop(d, v))),
              const SizedBox(width: 8),
              IconButton.filled(tooltip: 'Gửi lời nhắn', icon: const Icon(Icons.send), onPressed: () => Navigator.pop(d, c.text)),
            ]),
          ),
          for (final p in _phrases) ListTile(title: Text(p), onTap: () => Navigator.pop(d, p)),
          ListTile(leading: const Icon(Icons.close, color: C.mut), title: const Text('Ẩn lời nhắn đang hiện'), onTap: () => Navigator.pop(d, '\u0000')),
        ]);
    // Bảng còn đang trượt xuống khi trả kết quả: đợi xong mới bỏ ô chữ.
    Future.delayed(const Duration(seconds: 1), c.dispose);
    if (t == null || !mounted) return;
    if (t == '\u0000') return _guide({'op': 'clearmsg'});
    if (t.trim().isEmpty) return;
    final (ok, _, _) = await link.tryCmd('annotate', {'op': 'msg', 'text': t.trim()});
    if (ok && mounted) _say('Đã hiện lời nhắn trên máy khách');
  }

  List<Json>? _appList;
  Future<void> _apps() async {
    if (_appList == null) {
      _say('Đang đọc danh sách ứng dụng…');
      final r = await link.cmd('apps', const {});
      if (r is! List || !mounted) return;
      // Ứng dụng khách tự cài lên trước, rồi tới ứng dụng có sẵn của máy.
      String k(Json a) => '${a['system'] == true ? 1 : 0}${'${a['label']}'.toLowerCase()}';
      _appList = r.cast<Json>()..sort((a, b) => k(a).compareTo(k(b)));
      setState(() => _note = '');
    }
    final v = await pick(context, 'Mở ứng dụng trên máy khách', [for (final a in _appList!) ('${a['package']}', '${a['label']}')]);
    if (v != null) await link.cmd('launch', {'package': v});
  }

  // ---- giao diện ----
  @override
  Widget build(BuildContext context) {
    final q = MediaQuery.of(context);
    final wide = q.size.width > q.size.height;
    final keys = [
      _btn(Icons.arrow_back, 'Quay lại', () => _key('back')),
      _btn(Icons.circle_outlined, 'Màn hình chính', () => _key('home')),
      _btn(Icons.crop_square, 'Ứng dụng gần đây', () => _key('recents')),
      _btn(Icons.keyboard_outlined, 'Gõ chữ', () => _setTyping(!_typing), on: _typing),
      _btn(Icons.draw_outlined, 'Vẽ chỉ chỗ cho khách', () => setState(() {
            _pen = !_pen;
            if (_pen) {
              _typing = false;
              _focus.unfocus();
            }
          }), on: _pen),
      _btn(Icons.more_vert, 'Thêm', _more, always: true),
    ];
    final close = _btn(Icons.close, 'Rời màn hỗ trợ', _leave, always: true);
    final screen = _screen(q, wide);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (done, _) {
        if (!done) _leave();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(statusBarColor: Colors.transparent, systemNavigationBarColor: _bg, systemNavigationBarIconBrightness: Brightness.light),
        child: Scaffold(
          backgroundColor: _bg,
          // Bàn phím hiện lên chỉ che phần dưới, hình không bị co nhỏ lại.
          resizeToAvoidBottomInset: false,
          body: Stack(children: [
            Positioned.fill(
              child: SafeArea(
                child: wide
                    ? Row(children: [
                        Expanded(child: screen),
                        Container(
                            width: 56, color: _bar,
                            child: LayoutBuilder(builder: (_, c) => SingleChildScrollView(
                                child: ConstrainedBox(
                                    constraints: BoxConstraints(minHeight: c.maxHeight),
                                    child: Column(mainAxisAlignment: _typing ? MainAxisAlignment.start : MainAxisAlignment.spaceBetween,
                                        // Bàn phím che gần hết cột phím: chỉ chừa hai phím còn thấy.
                                        children: [close, if (_typing) keys.first else ...keys]))))),
                      ])
                    : Column(children: [
                        Container(
                          color: _bar,
                          height: 56,
                          child: Row(children: [
                            close,
                            const SizedBox(width: 4),
                            Expanded(
                                child: Text(link.name.isEmpty ? 'Hỗ trợ từ xa' : link.name,
                                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _fg, fontSize: 16, fontWeight: FontWeight.w600))),
                            _btn(Icons.screen_rotation_outlined, 'Xoay ngang điện thoại', () {
                              _wide = true;
                              _turnPhone();
                            }, always: true),
                          ]),
                        ),
                        Expanded(child: screen),
                        Container(color: _bar, height: 56, child: Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: keys)),
                      ]),
              ),
            ),
            if (_typing) Positioned(left: 0, right: 0, bottom: q.viewInsets.bottom, child: _typeBar(q)),
          ]),
        ),
      ),
    );
  }

  Widget _btn(IconData i, String tip, VoidCallback f, {bool on = false, bool always = false}) => IconButton(
        tooltip: tip,
        constraints: const BoxConstraints.tightFor(width: 48, height: 48),
        style: IconButton.styleFrom(
            foregroundColor: on ? _bg : _fg, backgroundColor: on ? C.acc : null, disabledForegroundColor: _fg.withValues(alpha: .35),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
        icon: Icon(i, size: 24),
        onPressed: always || link.state == LinkState.live ? f : null,
      );

  Widget _screen(MediaQueryData q, bool wide) => LayoutBuilder(builder: (context, c) {
        final box = c.biggest;
        // Phần khung bị bàn phím và ô gõ chữ che (dưới khung còn hàng phím khi cầm dọc).
        final below = wide ? q.viewPadding.bottom : 56 + q.viewPadding.bottom;
        final hidden = _typing ? (q.viewInsets.bottom + 60 - below).clamp(0.0, box.height - 40) : 0.0;
        final pic = link.size;
        final grew = hidden > view.inset;
        if (pic != null) view.lay(box, pic, cropOf(link.status, pic), hidden);
        // Bàn phím vừa bật: đưa chỗ vừa bấm (thường là ô nhập) lên phần còn thấy.
        if (grew && pic != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _typing) view.focus(_last, view.zoom);
          });
        }
        return Stack(clipBehavior: Clip.hardEdge, children: [
          if (pic != null)
            Positioned.fill(
              child: Listener(
                key: const ValueKey('pad'),
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  if (link.state != LinkState.live) return;
                  if (_hint) setState(() => _hint = false);
                  _zoomAnim.stop();
                  pad.down(e.pointer, e.localPosition);
                },
                onPointerMove: (e) => pad.move(e.pointer, e.localPosition),
                onPointerUp: (e) => pad.up(e.pointer, e.localPosition),
                onPointerCancel: (e) => pad.cancel(e.pointer),
                child: ClipRect(
                  clipper: _PicClip(view),
                  child: CustomMultiChildLayout(delegate: _PicLayout(view), children: [
                    LayoutId(id: 0, child: RepaintBoundary(child: _picture())),
                  ]),
                ),
              ),
            ),
          if (pic != null) Positioned.fill(child: IgnorePointer(child: ClipRect(child: CustomPaint(painter: _MarksPainter(_marks, view))))),
          if (pic != null)
            Positioned(
                left: 8, top: 8,
                child: ListenableBuilder(
                    listenable: view,
                    builder: (_, _) => view.zoom < 1.02
                        ? const SizedBox.shrink()
                        : _chip('${view.zoom.toStringAsFixed(1).replaceAll('.', ',')}×', icon: Icons.fit_screen_outlined, tip: 'Thu về vừa màn hình', onTap: () => _zoomTo(1, const Offset(.5, .5))))),
          if (_pen) Positioned(left: 8, right: 8, bottom: 8, child: Center(child: _penBar())),
          if (link.state == LinkState.live && link.sharing && !link.controllable && pic != null)
            Positioned(left: 8, right: 8, bottom: 8, child: Center(child: _chip('Khách chưa bật quyền điều khiển (Trợ năng): chỉ xem được hình', icon: Icons.touch_app_outlined))),
          if (_hint) Positioned.fill(child: IgnorePointer(child: Center(child: _tips()))),
          if (_note.isNotEmpty) Positioned(left: 12, right: 12, bottom: hidden + (_pen ? 68 : 12), child: IgnorePointer(child: Center(child: _chip(_note, bad: _noteBad)))),
          ?_cover(pic != null),
        ]);
      });

  Widget _picture() {
    if (link.useVideo && link.video.texture != null) return Texture(textureId: link.video.texture!, filterQuality: FilterQuality.medium);
    return ValueListenableBuilder(valueListenable: link.image, builder: (_, img, _) => RawImage(image: img, fit: BoxFit.fill, filterQuality: FilterQuality.medium));
  }

  Widget _chip(String text, {IconData? icon, bool bad = false, String? tip, VoidCallback? onTap}) {
    final w = Material(
      color: bad ? C.bad : _bar.withValues(alpha: .94),
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: onTap == null ? 40 : 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: 20, color: _fg), const SizedBox(width: 8)],
              Flexible(child: Text(text, style: const TextStyle(color: _fg, height: 1.35))),
            ]),
          ),
        ),
      ),
    );
    return tip == null ? w : Tooltip(message: tip, child: w);
  }

  Widget _tips() {
    Widget line(IconData i, String t) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(i, color: C.acc), const SizedBox(width: 12), Flexible(child: Text(t, style: const TextStyle(color: _fg, fontSize: 15)))]));
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(color: _bar.withValues(alpha: .96), borderRadius: BorderRadius.circular(16)),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        line(Icons.touch_app_outlined, 'Một ngón: bấm, vuốt, giữ trên máy khách'),
        line(Icons.pinch_outlined, 'Hai ngón: phóng to, thu nhỏ, dời hình'),
      ]),
    );
  }

  Widget _penBar() => Material(
        color: _bar.withValues(alpha: .94),
        borderRadius: BorderRadius.circular(12),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final e in _colors.entries)
              Semantics(
                button: true, selected: _color == e.key, label: 'Màu ${_colorNames[e.key]}',
                child: InkResponse(
                  radius: 24,
                  onTap: () => setState(() => _color = e.key),
                  child: SizedBox(
                      width: 44, height: 48,
                      child: Center(
                          child: Container(
                              width: 26, height: 26,
                              decoration: BoxDecoration(color: e.value, shape: BoxShape.circle, border: Border.all(color: _color == e.key ? Colors.white : Colors.transparent, width: 3))))),
                ),
              ),
            _btn(Icons.layers_clear_outlined, 'Xóa nét vẽ', () {
              _marks.clear();
              _guide({'op': 'clear'});
            }),
            _btn(Icons.check, 'Vẽ xong', () => setState(() => _pen = false)),
          ]),
        ),
      );

  Widget _typeBar(MediaQueryData q) => Container(
        color: _bar,
        padding: EdgeInsets.fromLTRB(8 + q.viewPadding.left, 6, 4 + q.viewPadding.right, 6 + (q.viewInsets.bottom > 0 ? 0 : q.viewPadding.bottom)),
        child: Row(children: [
          Expanded(
            child: SizedBox(
              height: 48,
              child: TextField(
                controller: _text, focusNode: _focus, onChanged: _typed, onEditingComplete: _enter, textInputAction: TextInputAction.done, autocorrect: false,
                keyboardAppearance: Brightness.dark, cursorColor: C.acc, style: const TextStyle(color: _fg, fontSize: 16),
                decoration: InputDecoration(
                    hintText: 'Gõ vào ô đang chọn trên máy khách', hintStyle: const TextStyle(color: _dim, fontSize: 14), hintMaxLines: 1, fillColor: _bg,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: const BorderSide(color: C.acc))),
              ),
            ),
          ),
          _btn(Icons.backspace_outlined, 'Xóa một chữ', _erase),
          _btn(Icons.keyboard_return, 'Enter', _enter),
          _btn(Icons.keyboard_hide_outlined, 'Đóng bàn phím', () => _setTyping(false), always: true),
        ]),
      );

  /// Lớp phủ khi chưa có hình, mất mạng, hoặc hết phiên.
  Widget? _cover(bool hasPic) {
    final (String title, String text, bool busy, bool over) = switch (link.state) {
      LinkState.connecting => ('Đang nối tới máy khách…', '', true, false),
      LinkState.waiting => ('Đang chờ máy khách', 'Máy khách chưa nối mạng hoặc vừa rớt mạng. App tự nối lại khi máy khách có mạng.', true, false),
      LinkState.ended => ('Phiên hỗ trợ đã kết thúc', 'Muốn hỗ trợ tiếp, nhờ khách bấm «Hỗ trợ» trên máy rồi bấm Vào lại.', false, true),
      LinkState.denied => ('Lượt vào đã hết hạn', 'Bấm Vào lại để lấy lượt mới.', false, true),
      LinkState.live when !link.sharing => ('Khách chưa chia sẻ màn hình', 'Nhờ khách bấm «Bắt đầu ngay» trên máy.', false, false),
      LinkState.live when !hasPic => ('Đang chờ hình từ máy khách…', '', true, false),
      _ => ('', '', false, false),
    };
    if (title.isEmpty) return null;
    return Positioned.fill(
      child: ColoredBox(
        color: _bg.withValues(alpha: hasPic ? .78 : 1),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (busy) const Padding(padding: EdgeInsets.only(bottom: 18), child: SizedBox.square(dimension: 32, child: CircularProgressIndicator(color: C.acc, strokeWidth: 3))),
                Text(title, textAlign: TextAlign.center, style: const TextStyle(color: _fg, fontSize: 18, fontWeight: FontWeight.w700)),
                if (text.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: _dim, height: 1.45))),
                if (over)
                  Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Wrap(spacing: 12, runSpacing: 10, alignment: WrapAlignment.center, children: [
                      if (widget.again != null) FilledButton(onPressed: _again, child: const Text('Vào lại')),
                      OutlinedButton(
                          style: OutlinedButton.styleFrom(foregroundColor: _fg, side: const BorderSide(color: _dim)),
                          onPressed: () => Navigator.of(context).pop(), child: const Text('Đóng')),
                    ]),
                  ),
                if (link.state == LinkState.live && !link.sharing)
                  Padding(padding: const EdgeInsets.only(top: 18), child: FilledButton(onPressed: () => link.cmd('projection', const {}), child: const Text('Xin khách chia sẻ lại'))),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Đặt hình vào đúng chỗ theo mức phóng; phần thanh trạng thái, thanh điều hướng nằm ngoài vùng nhìn.
class _PicLayout extends MultiChildLayoutDelegate {
  _PicLayout(this.view) : super(relayout: view);
  final PicView view;
  @override
  void performLayout(Size size) {
    final r = view.rect, c = view.crop;
    final all = Size(r.width / c.width, r.height / c.height);
    layoutChild(0, BoxConstraints.tight(all));
    positionChild(0, r.topLeft - Offset(c.left * all.width, c.top * all.height));
  }

  @override
  bool shouldRelayout(_PicLayout old) => true;
}

class _PicClip extends CustomClipper<Rect> {
  _PicClip(this.view) : super(reclip: view);
  final PicView view;
  @override
  Rect getClip(Size size) => view.rect.intersect(Offset.zero & size);
  @override
  bool shouldReclip(_PicClip old) => true;
}

/// Vòng loang chỗ vừa bấm và nét vẽ tạm (máy khách tự vẽ nét thật, đúng cái khách thấy).
class _Marks extends ChangeNotifier {
  final rings = <(Offset, Color, Stopwatch)>[];
  final lines = <(List<Offset>, Color, Stopwatch)>[];
  VoidCallback? onIdle;
  static const ringMs = 600, keepMs = 1000, fadeMs = 300;

  void ring(Offset r, Color c) => rings.add((r, c, Stopwatch()..start()));
  void begin(Offset r, Color c) => lines.add(([r], c, Stopwatch()));
  void add(Offset r) => lines.isEmpty ? null : lines.last.$1.add(r);
  void end() => lines.isEmpty ? null : lines.last.$3.start();
  void clear() {
    lines.clear();
    rings.clear();
    notifyListeners();
  }

  void tick() {
    rings.removeWhere((x) => x.$3.elapsedMilliseconds > ringMs);
    lines.removeWhere((x) => x.$3.elapsedMilliseconds > keepMs + fadeMs);
    if (rings.isEmpty && lines.isEmpty) onIdle?.call();
    notifyListeners();
  }
}

class _MarksPainter extends CustomPainter {
  _MarksPainter(this.m, this.view) : super(repaint: Listenable.merge([m, view]));
  final _Marks m;
  final PicView view;
  @override
  void paint(Canvas canvas, Size size) {
    if (!view.ready) return;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final (pts, color, age) in m.lines) {
      final a = (1 - (age.elapsedMilliseconds - _Marks.keepMs) / _Marks.fadeMs).clamp(0.0, 1.0);
      final path = Path()..addPolygon([for (final x in pts) view.point(x)], false);
      canvas
        ..drawPath(path, p..color = Colors.white.withValues(alpha: a * .75)..strokeWidth = 7)
        ..drawPath(path, p..color = color.withValues(alpha: a)..strokeWidth = 4);
    }
    for (final (r, color, age) in m.rings) {
      final k = (age.elapsedMilliseconds / _Marks.ringMs).clamp(0.0, 1.0);
      canvas.drawCircle(view.point(r), 10 + 18 * k, p..color = color.withValues(alpha: 1 - k)..strokeWidth = 3);
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) => old.m != m || old.view != view;
}
