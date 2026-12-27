import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../api.dart' show Json;
import 'video.dart';

enum LinkState { connecting, live, waiting, ended, denied }

/// Đường nối tới máy chủ SBOX Hỗ trợ cho đúng một máy khách: nhận hình, gửi thao tác.
/// Cùng giao thức với trang web /hotro (sbox-hotro/server/public/js).
class RemoteLink extends ChangeNotifier {
  RemoteLink(this.page, {NativeVideo? video}) : video = video ?? NativeVideo() {
    device = page.queryParameters['device'] ?? '';
    _ticket = Uri.splitQueryString(page.fragment)['ht'] ?? '';
  }

  /// Đường dẫn vào hỗ trợ máy chủ vừa cấp: `.../hotro/?device=MÃ#ht=VÉ`
  final Uri page;
  final NativeVideo video;
  late final String device;
  late final String _ticket;

  LinkState state = LinkState.connecting;
  Json info = const {};
  Json status = const {};
  String name = '';

  /// Mức hình máy khách đang gửi (máy chủ báo).
  String preset = '';
  String quality = 'auto';

  /// Cỡ hình đang hiện; null khi chưa có khung nào.
  ui.Size? size;
  final image = ValueNotifier<ui.Image?>(null);
  bool useVideo = false;

  /// Máy khách mất hẳn chừng này thì coi là hết phiên.
  static Duration giveUp = const Duration(seconds: 25);

  /// Lỗi thao tác cần báo người dùng.
  void Function(String text)? onError;

  WebSocket? _ws;
  Timer? _retry, _gone;
  bool _closed = false, _paused = false, _videoOk = false;
  int _turn = 0, _req = 0;

  /// Cỡ hình bộ giải mã đang chạy; null khi chưa vẽ được khung nào.
  ui.Size? _videoSize;
  final _wait = <String, Completer<Object?>>{};
  DateTime _lastVideo = DateTime(0), _lastKeyAsk = DateTime(0);

  int get sdk => (info['sdk'] as num?)?.toInt() ?? 0;
  bool get controllable => status['accessibility'] != false;
  bool get sharing => status['projection'] != false;
  String get agent => '${info['appVersion'] ?? ''}';

  /// Ứng dụng máy khách từ 1.0.3 mới biết bật / tắt vòng chỉ chỗ bấm.
  bool get showsTaps {
    final p = agent.split('.').map((x) => int.tryParse(x) ?? 0).toList();
    if (p.length < 3) return false;
    return p[0] * 10000 + p[1] * 100 + p[2] >= 10003;
  }

  Future<void> start() async {
    video
      ..onSize = (w, h) {
        if (!_videoOk) return;
        _videoSize = ui.Size(w.toDouble(), h.toDouble());
        _showVideo();
      }
      ..onKey = _askKey
      ..onFail = () {
        _videoOk = false;
        useVideo = false;
        _videoSize = null;
        _lastVideo = DateTime(0);
        _view();
        notifyListeners();
      };
    _videoOk = await video.open();
    if (_closed) return;
    unawaited(video.awake(true));
    await _connect();
  }

  @override
  void dispose() {
    _closed = true;
    _retry?.cancel();
    _gone?.cancel();
    _ws?.close();
    _failAll('Đã rời màn hỗ trợ');
    unawaited(video.awake(false));
    unawaited(video.close());
    image.value?.dispose();
    image.value = null;
    image.dispose();
    super.dispose();
  }

  // ---- nối, nối lại ----
  Future<void> _connect() async {
    if (_closed || _paused || state == LinkState.ended || state == LinkState.denied) return;
    _retry?.cancel();
    final turn = ++_turn;
    final url = page.replace(scheme: page.scheme == 'http' ? 'ws' : 'wss', path: '${page.path.replaceAll(RegExp(r'/+$'), '')}/ws/web', query: '').toString().split(RegExp('[?#]')).first;
    try {
      final ws = await WebSocket.connect(url, compression: CompressionOptions.compressionOff).timeout(const Duration(seconds: 12));
      if (_closed || _paused || turn != _turn) {
        unawaited(ws.close());
        return;
      }
      _ws = ws;
      ws.pingInterval = const Duration(seconds: 8);
      ws.listen((m) => m is String ? _text(m) : _frame(m as Uint8List), onDone: () => _lost(turn), onError: (_) {}, cancelOnError: false);
      _send({'type': 'auth', 'supportTicket': _ticket});
    } catch (_) {
      _lost(turn);
    }
  }

  void _lost(int turn) {
    if (turn != _turn || _closed || _paused) return;
    _ws = null;
    _failAll('Mất kết nối, đang nối lại');
    if (state == LinkState.ended || state == LinkState.denied) return;
    _set(LinkState.connecting);
    _retry?.cancel();
    _retry = Timer(const Duration(milliseconds: 1500), _connect);
  }

  void _set(LinkState s) {
    if (state == s) return;
    state = s;
    notifyListeners();
  }

  /// App xuống nền: thôi nhận hình, nhả bộ giải mã. Quay lại thì nối lại ngay.
  void pause() {
    if (_paused) return;
    _paused = true;
    _turn++;
    _retry?.cancel();
    _ws?.close();
    _ws = null;
    _failAll('App đang ở nền');
    _videoSize = null;
    unawaited(video.pause());
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    if (state == LinkState.live || state == LinkState.waiting) _set(LinkState.connecting);
    _connect();
  }

  void _send(Json m) => _ws?.add(jsonEncode(m));

  void _view() => _send({'type': 'view', 'quality': quality, 'codecs': [if (_videoOk) 'h264']});

  void setQuality(String q) {
    quality = q;
    _view();
    notifyListeners();
  }

  void _askKey() {
    final now = DateTime.now();
    if (now.difference(_lastKeyAsk).inMilliseconds < 500) return;
    _lastKeyAsk = now;
    _send({'type': 'keyframe'});
  }

  // ---- tin nhận về ----
  void _text(String raw) {
    if (_closed) return;
    Json m;
    try {
      m = jsonDecode(raw) as Json;
    } catch (_) {
      return;
    }
    switch (m['type']) {
      case 'auth':
        if (m['ok'] != true) return _set(LinkState.denied);
        _view();
        _send({'type': 'watch', 'deviceId': device});
      case 'devices':
        final d = (m['devices'] as List).cast<Json>().where((x) => x['id'] == device);
        d.isEmpty ? _away() : _device(d.first);
      case 'device':
        final d = m['device'] as Json;
        if (d['id'] == device) _device(d);
      case 'device_removed':
        if (m['deviceId'] == device) _away();
      case 'stream_preset':
        if (m['deviceId'] == device) {
          preset = '${m['preset']}';
          notifyListeners();
        }
      case 'result':
        final w = _wait.remove('${m['reqId']}');
        if (w == null) return;
        m['ok'] == true ? w.complete(m['data']) : w.completeError(RemoteError('${m['error'] ?? 'Máy khách báo lỗi'}'));
    }
  }

  void _device(Json d) {
    info = (d['info'] as Json?) ?? const {};
    status = (d['status'] as Json?) ?? const {};
    name = '${d['name'] ?? ''}';
    if (d['online'] == false) return _away();
    final back = state != LinkState.live;
    _gone?.cancel();
    _gone = null;
    if (back) {
      // Vừa vào, hoặc máy khách nối lại sau khi rớt mạng: xin hình lại từ đầu.
      _send({'type': 'watch', 'deviceId': device});
      if (showsTaps) unawaited(cmd('annotate', {'op': 'taps', 'on': true}, quiet: true));
    }
    state = LinkState.live;
    notifyListeners();
  }

  /// Máy khách không còn trên máy chủ: có thể khách tắt, có thể chỉ rớt mạng. Chờ một lúc rồi mới coi là hết phiên.
  void _away() {
    if (state == LinkState.ended) return;
    _set(LinkState.waiting);
    _gone ??= Timer(giveUp, () {
      if (_closed) return;
      state = LinkState.ended;
      _turn++;
      _ws?.close();
      _ws = null;
      notifyListeners();
    });
  }

  // ---- hình: [loại][độ dài mã máy][mã máy][nội dung] ----
  static const _live = 2, _h264 = 5;

  void _frame(Uint8List b) {
    if (_closed || b.length < 3) return;
    final at = 2 + b[1];
    if (b.length <= at || ascii.decode(b.sublist(2, at), allowInvalid: true) != device) return;
    final kind = b[0];
    if (kind == _h264) {
      _lastVideo = DateTime.now();
      if (!_videoOk) return;
      video.push(ByteData.sublistView(b, at));
      // Nối lại mạng, bộ giải mã vẫn chạy tiếp nên không báo cỡ hình nữa: tự chuyển từ ảnh về video.
      if (!useVideo && _videoSize != null) _showVideo();
    } else if (kind == 1 || kind == _live) {
      // Đang có video thì ảnh thưa cho lưới không vẽ đè lên.
      if (_hasVideo) return;
      _jpeg(Uint8List.sublistView(b, at));
    }
  }

  bool get _hasVideo => _videoOk && DateTime.now().difference(_lastVideo).inMilliseconds < 3000;

  void _showVideo() {
    useVideo = true;
    size = _videoSize;
    notifyListeners();
  }

  bool _decoding = false;
  Uint8List? _next;

  Future<void> _jpeg(Uint8List data) async {
    // Giải mã không kịp thì chỉ giữ ảnh mới nhất.
    _next = data;
    if (_decoding) return;
    _decoding = true;
    while (_next != null && !_closed) {
      final d = _next!;
      _next = null;
      try {
        final c = await ui.instantiateImageCodec(d);
        final img = (await c.getNextFrame()).image;
        c.dispose();
        // Lúc vào, máy chủ gửi kèm ảnh cũ: video tới trong khi ảnh còn đang giải mã thì bỏ ảnh.
        if (_closed || (useVideo && _hasVideo)) {
          img.dispose();
          continue;
        }
        final old = image.value;
        final s = ui.Size(img.width.toDouble(), img.height.toDouble());
        final changed = useVideo || size != s;
        useVideo = false;
        size = s;
        image.value = img;
        old?.dispose();
        if (changed) notifyListeners();
      } catch (_) {}
    }
    _decoding = false;
  }

  // ---- thao tác ----
  void _failAll(String why) {
    final all = _wait.values.toList();
    _wait.clear();
    for (final c in all) {
      c.completeError(RemoteError(why, lost: true));
    }
  }

  /// Gửi một lệnh, trả kết quả của máy khách. [quiet]: lỗi không báo lên màn hình. Lỗi thì trả null.
  Future<Object?> cmd(String c, Json args, {bool quiet = false}) async => (await tryCmd(c, args, quiet: quiet)).$2;

  /// Như [cmd] nhưng cho biết có làm được không.
  Future<(bool, Object?, String)> tryCmd(String c, Json args, {bool quiet = false}) async {
    if (_ws == null || state != LinkState.live) {
      if (!quiet) onError?.call('Chưa nối được với máy khách');
      return (false, null, 'Chưa nối được với máy khách');
    }
    final id = '${++_req}';
    final w = Completer<Object?>();
    _wait[id] = w;
    _send({'type': 'cmd', 'reqId': id, 'deviceIds': [device], 'cmd': c, 'args': args});
    try {
      return (true, await w.future.timeout(const Duration(seconds: 40)), '');
    } on RemoteError catch (e) {
      if (!quiet && !e.lost && !_closed) onError?.call(e.text);
      return (false, null, e.text);
    } on TimeoutException {
      _wait.remove(id);
      return (false, null, 'Máy khách không trả lời');
    }
  }
}

class RemoteError implements Exception {
  RemoteError(this.text, {this.lost = false});
  final String text;
  final bool lost;
}
