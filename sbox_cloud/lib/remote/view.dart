import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../api.dart' show Json;

/// Phần màn máy khách đem ra hiện (tỉ lệ 0..1): bỏ thanh trạng thái và thanh điều hướng, vì app đã có phím riêng.
Rect cropOf(Json status, Size pic) {
  Json? bar(String k) {
    final b = status[k];
    if (b is! Json) return null;
    final w = b['w'], h = b['h'];
    // Trạng thái chưa theo kịp khi máy vừa xoay thì bỏ qua.
    return w is num && h is num && w > 0 && h > 0 && (w > h) == (pic.width > pic.height) ? b : null;
  }

  var l = 0.0, t = 0.0, r = 1.0, b = 1.0;
  final nav = bar('navBar');
  if (nav != null) {
    final f = (nav['size'] as num) / (nav['side'] == 'bottom' ? nav['h'] : nav['w'] as num);
    if (f > 0 && f < .25) {
      switch (nav['side']) {
        case 'right':
          r -= f;
        case 'left':
          l = f.toDouble();
        default:
          b -= f;
      }
    }
  }
  final top = bar('statusBar');
  if (top != null) {
    final f = (top['size'] as num) / (top['h'] as num);
    if (f > 0 && f < .12) t = f.toDouble();
  }
  return Rect.fromLTRB(l, t, r, b);
}

/// Chỗ đứng của hình trong khung nhìn: vừa khung, phóng to, kéo.
class PicView extends ChangeNotifier {
  static const maxZoom = 6.0;

  Size box = Size.zero, pic = Size.zero;
  Rect crop = const Rect.fromLTWH(0, 0, 1, 1);

  /// Phần khung bị bàn phím che ở dưới.
  double inset = 0;
  double zoom = 1;
  Offset _at = Offset.zero;

  bool get ready => !box.isEmpty && !pic.isEmpty;
  Size get _shown => Size(pic.width * crop.width, pic.height * crop.height);
  double get _fit => math.min(box.width / _shown.width, box.height / _shown.height);

  /// Khung chứa hình (đã bỏ phần cắt) theo toạ độ khung nhìn.
  Rect get rect => ready ? _at & _shown * (_fit * zoom) : Rect.zero;

  /// Đổi khung, đổi hình khi dựng lại giao diện (không báo, vì đang dựng). Giữ điểm giữa khung nhìn đứng yên.
  void lay(Size box, Size pic, Rect crop, double inset) {
    if (box == this.box && pic == this.pic && crop == this.crop && inset == this.inset) return;
    final had = ready;
    final mid = had ? ratio(Offset(this.box.width / 2, (this.box.height - this.inset) / 2)) : const Offset(.5, .5);
    if (had && (pic.width > pic.height) != (this.pic.width > this.pic.height)) zoom = 1;
    this
      ..box = box
      ..pic = pic
      ..crop = crop
      ..inset = inset;
    if (ready) _hold(mid, Offset(box.width / 2, (box.height - inset) / 2));
  }

  /// Đặt hình sao cho điểm [r] (tỉ lệ trên cả màn máy khách) nằm ở [p].
  void _hold(Offset r, Offset p) {
    final s = _shown * (_fit * zoom);
    final q = Offset((r.dx - crop.left) / crop.width, (r.dy - crop.top) / crop.height);
    _at = _clamp(p - Offset(q.dx * s.width, q.dy * s.height), s);
  }

  Offset _clamp(Offset o, Size s) {
    double axis(double v, double size, double room) => size <= room ? (room - size) / 2 : v.clamp(room - size, 0.0);
    return Offset(axis(o.dx, s.width, box.width), axis(o.dy, s.height, math.max(1, box.height - inset)));
  }

  /// Điểm trên khung nhìn đổi ra tỉ lệ 0..1 trên cả màn máy khách.
  Offset ratio(Offset p) {
    final r = rect;
    final x = ((p.dx - r.left) / r.width).clamp(0.0, 1.0), y = ((p.dy - r.top) / r.height).clamp(0.0, 1.0);
    return Offset(crop.left + x * crop.width, crop.top + y * crop.height);
  }

  Offset point(Offset r) {
    final a = rect;
    return Offset(a.left + (r.dx - crop.left) / crop.width * a.width, a.top + (r.dy - crop.top) / crop.height * a.height);
  }

  /// Hai ngón: phóng [k] lần quanh [focal], rồi kéo theo [move].
  void pinch(Offset focal, double k, Offset move) {
    if (!ready) return;
    final r = rect;
    final q = Offset((focal.dx - r.left) / r.width, (focal.dy - r.top) / r.height);
    zoom = (zoom * k).clamp(1.0, maxZoom);
    final s = _shown * (_fit * zoom);
    _at = _clamp(focal + move - Offset(q.dx * s.width, q.dy * s.height), s);
    notifyListeners();
  }

  /// Phóng tới mức [z], đưa điểm [r] về giữa.
  void focus(Offset r, double z) {
    if (!ready) return;
    zoom = z.clamp(1.0, maxZoom);
    _hold(r, Offset(box.width / 2, (box.height - inset) / 2));
    notifyListeners();
  }
}

/// Đổi chạm trên điện thoại thành thao tác trên máy khách.
/// Một ngón: bấm, giữ, kéo trên máy khách. Hai ngón: phóng to, dời hình (không gửi đi).
class TouchPad {
  TouchPad({required this.view, required this.sdk, required this.send, this.onTouch, this.onHold, this.draw});

  final PicView view;
  final int Function() sdk;

  /// Trả false nếu máy khách báo không làm được.
  final Future<bool> Function(String cmd, Json args) send;

  /// Đã bấm vào điểm này (để vẽ vòng loang, đặt lại ô gõ chữ).
  final void Function(Offset ratio)? onTouch;
  final VoidCallback? onHold;

  /// Đang bật bút vẽ: một ngón vẽ thay vì bấm. (giai đoạn 0 bắt đầu, 1 kéo, 2 xong, 3 bỏ)
  final void Function(int phase, Offset ratio)? Function()? draw;

  static const slop = 9.0;
  static const _hold = Duration(milliseconds: 380);

  // Ngón thứ hai thường tới sau vài chục ms: chờ chừng này rồi mới coi là kéo một ngón, kẻo chụm hai ngón thành vuốt.
  static const _settle = Duration(milliseconds: 70);

  // Android dưới 8 không kéo theo thời gian thực được: gửi từng đoạn vuốt ngắn, đoạn chạy 120 ms xong hẳn rồi mới tới đoạn sau.
  static const _segGap = 180, _segPx = 12.0;

  final _fingers = <int, Offset>{};
  bool _two = false;

  /// Máy khách không nhận kéo theo thời gian thực: gửi cả nét khi thả tay.
  bool liveBroken = false;
  _Finger? _f;

  Json _xy(Offset r) => {'x': _n(r.dx), 'y': _n(r.dy)};
  static double _n(double v) => (v * 100000).roundToDouble() / 100000;

  void down(int id, Offset p) {
    _fingers[id] = p;
    if (_fingers.length > 1) {
      _drop();
      _two = true;
      return;
    }
    if (_two || !view.ready || !view.rect.inflate(6).contains(p)) return;
    final f = _f = _Finger(p, view.ratio(p), draw?.call());
    if (f.pen != null) return;
    f.hold = Timer(_hold, () {
      if (_f != f || f.moved) return;
      f.held = true;
      onHold?.call();
      if (_canLive) {
        _live(f);
      } else {
        // Nhấn giữ: làm ngay khi còn giữ tay, như cầm máy thật.
        f.done = true;
        onTouch?.call(f.from);
        send('longpress', {..._xy(f.from), 'durationMs': 700});
      }
    });
  }

  bool get _canLive => !liveBroken && sdk() >= 26;

  void move(int id, Offset p) {
    final old = _fingers[id];
    if (old == null) return;
    if (_two) {
      if (_fingers.length > 1) {
        final a = _fingers.values.take(2).toList();
        _fingers[id] = p;
        final b = _fingers.values.take(2).toList();
        final d0 = (a[0] - a[1]).distance, d1 = (b[0] - b[1]).distance;
        final c0 = (a[0] + a[1]) / 2, c1 = (b[0] + b[1]) / 2;
        view.pinch(c0, d0 > 8 && d1 > 8 ? d1 / d0 : 1, c1 - c0);
      } else {
        // Đã nhấc một ngón: ngón còn lại vẫn dời hình, không bấm nhầm xuống máy khách.
        view.pinch(p, 1, p - old);
        _fingers[id] = p;
      }
      return;
    }
    _fingers[id] = p;
    final f = _f;
    if (f == null || f.done) return;
    f.at = p;
    if (!f.moved && (p - f.start).distance < slop) return;
    f.moved = true;
    if (!f.held) f.hold?.cancel();
    final wait = _settle - f.age.elapsed;
    if (wait > Duration.zero) {
      f.timer ??= Timer(wait, () {
        f.timer = null;
        if (_f == f) _drag(f);
      });
      return;
    }
    _drag(f);
  }

  void _drag(_Finger f) {
    final r = view.ratio(f.at);
    if (f.pen != null) {
      if (!f.sent) f.pen!(0, f.from);
      f.sent = true;
      return f.pen!(1, r);
    }
    if (_canLive || f.live) {
      _live(f);
      if (f.timer != null) return;
      send('touch', {'phase': 'move', ..._xy(r)});
      // Gửi vị trí mới nhất ~40 lần/giây, đủ mượt mà không dồn hàng trên mạng di động.
      f.timer = Timer(const Duration(milliseconds: 24), () {
        f.timer = null;
        if (_f == f && view.ratio(f.at) != r) _drag(f);
      });
      return;
    }
    if (liveBroken && sdk() >= 26) return;
    if (f.timer != null) return;
    final left = _segGap - f.segAge.elapsedMilliseconds;
    if (left > 0) {
      f.timer = Timer(Duration(milliseconds: left), () {
        f.timer = null;
        if (_f == f) _drag(f);
      });
      return;
    }
    if ((f.at - f.segPos).distance < _segPx) return;
    _segment(f, r, 120);
  }

  void _segment(_Finger f, Offset r, int ms) {
    send('swipe', {'x1': _n(f.seg.dx), 'y1': _n(f.seg.dy), 'x2': _n(r.dx), 'y2': _n(r.dy), 'durationMs': ms});
    f
      ..sent = true
      ..seg = r
      ..segPos = f.at
      ..segAge.reset();
  }

  void _live(_Finger f) {
    if (f.live) return;
    f.live = true;
    unawaited(send('touch', {'phase': 'down', ..._xy(f.from)}).then((ok) {
      if (!ok) liveBroken = true;
    }));
  }

  void up(int id, Offset p) {
    if (_fingers.remove(id) == null) return;
    if (_two) {
      if (_fingers.isEmpty) _two = false;
      return;
    }
    final f = _f;
    _f = null;
    if (f == null) return;
    f.stop();
    if (f.done) return;
    f.at = p;
    final r = view.ratio(p), ms = f.age.elapsedMilliseconds;
    if (f.pen != null) {
      if (f.moved && !f.sent) f.pen!(0, f.from);
      return f.pen!(f.moved ? 2 : 3, r);
    }
    final swipe = {'x1': _n(f.from.dx), 'y1': _n(f.from.dy), 'x2': _n(r.dx), 'y2': _n(r.dy), 'durationMs': ms.clamp(100, 1500)};
    if (f.live) {
      send('touch', {'phase': 'up', ..._xy(r)});
      if (liveBroken) f.moved ? send('swipe', swipe) : send('longpress', {..._xy(f.from), 'durationMs': ms.clamp(600, 3000)});
      if (!f.moved) onTouch?.call(f.from);
    } else if (!f.moved) {
      onTouch?.call(f.from);
      send('tap', {..._xy(f.from), 'describe': false});
    } else if (f.sent) {
      // Đoạn cuối giữ tốc độ lúc nhấc tay để danh sách trôi tự nhiên.
      if ((f.at - f.segPos).distance >= 2) _segment(f, r, f.segAge.elapsedMilliseconds.clamp(120, 300));
    } else {
      send('swipe', swipe);
    }
  }

  void cancel(int id) {
    _fingers.remove(id);
    _drop();
    if (_fingers.isEmpty) _two = false;
  }

  /// Bỏ thao tác một ngón đang dở (ngón thứ hai chạm xuống, hệ thống giành cử chỉ).
  void _drop() {
    final f = _f;
    _f = null;
    if (f == null) return;
    f.stop();
    if (f.live) send('touch', {'phase': 'up', ..._xy(view.ratio(f.at))});
    if (f.pen != null && f.sent) f.pen!(2, view.ratio(f.at));
  }

  void dispose() => _f?.stop();
}

class _Finger {
  _Finger(this.start, this.from, this.pen)
      : at = start,
        seg = from,
        segPos = start;
  final Offset start, from;
  final void Function(int phase, Offset ratio)? pen;
  Offset at, seg, segPos;
  final age = Stopwatch()..start(), segAge = Stopwatch()..start();
  Timer? hold, timer;
  bool moved = false, held = false, live = false, sent = false, done = false;
  void stop() {
    hold?.cancel();
    timer?.cancel();
    timer = null;
  }
}
