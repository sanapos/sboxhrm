// Màn hỗ trợ từ xa: phóng to, chạm, giao thức với máy chủ SBOX Hỗ trợ (máy chủ giả trong bộ thử).
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_cloud/api.dart' show Json;
import 'package:sbox_cloud/remote/link.dart';
import 'package:sbox_cloud/remote/video.dart';
import 'package:sbox_cloud/remote/view.dart';
import 'package:sbox_cloud/screens/remote.dart';
import 'package:sbox_cloud/ui.dart';

const _dev = 'sup-abababababab-01234567';

void main() {
  // Nút bị che hoặc tràn ra ngoài phải làm hỏng bộ thử.
  WidgetController.hitTestWarningShouldBeFatal = true;

  group('hình', () {
    PicView v() => PicView()..lay(const Size(800, 400), const Size(1920, 1080), const Rect.fromLTWH(0, 0, 1, 1), 0);

    test('vừa khung, đổi điểm ra tỉ lệ và ngược lại', () {
      final x = v();
      expect(x.rect.height, closeTo(400, .01));
      expect(x.rect.center, const Offset(400, 200));
      expect(x.ratio(const Offset(400, 200)), const Offset(.5, .5));
      expect(x.ratio(const Offset(0, 0)).dx, 0, reason: 'ngoài viền đen thì kẹp vào mép');
      final p = x.point(const Offset(.25, .75));
      expect((x.ratio(p) - const Offset(.25, .75)).distance, lessThan(1e-9));
    });

    test('phóng quanh hai ngón: điểm dưới tay đứng yên, không kéo lố ra ngoài', () {
      final x = v();
      const f = Offset(300, 120);
      final r = x.ratio(f);
      x.pinch(f, 2.5, Offset.zero);
      expect(x.zoom, 2.5);
      expect((x.ratio(f) - r).distance, lessThan(1e-9));
      x.pinch(f, 1, const Offset(5000, 5000));
      expect(x.rect.topLeft, Offset.zero);
      x.pinch(f, 100, Offset.zero);
      expect(x.zoom, PicView.maxZoom);
      x.pinch(f, .001, Offset.zero);
      expect(x.zoom, 1);
      expect(x.rect.center, const Offset(400, 200));
    });

    test('bỏ thanh trạng thái và thanh điều hướng, chạm vẫn đúng chỗ trên cả màn', () {
      const st = {
        'navBar': {'side': 'bottom', 'size': 72, 'w': 1920, 'h': 1080},
        'statusBar': {'size': 48, 'w': 1920, 'h': 1080},
      };
      final c = cropOf(st, const Size(1280, 720));
      expect(c.top, closeTo(48 / 1080, 1e-9));
      expect(c.bottom, closeTo(1 - 72 / 1080, 1e-9));
      expect(cropOf(st, const Size(720, 1280)), const Rect.fromLTRB(0, 0, 1, 1), reason: 'máy vừa xoay, trạng thái chưa kịp đổi');
      final x = PicView()..lay(const Size(800, 400), const Size(1280, 720), c, 0);
      expect(x.ratio(x.rect.topLeft).dy, closeTo(48 / 1080, 1e-9));
      expect(x.ratio(x.rect.bottomRight).dy, closeTo(1 - 72 / 1080, 1e-9));
    });

    test('bàn phím che nửa dưới: vẫn kéo được phần dưới của hình lên', () {
      final x = v()..lay(const Size(800, 400), const Size(1920, 1080), const Rect.fromLTWH(0, 0, 1, 1), 250);
      x.focus(const Offset(.5, .95), 1);
      expect(x.point(const Offset(.5, .95)).dy, lessThan(150));
      x.lay(const Size(800, 400), const Size(1920, 1080), const Rect.fromLTWH(0, 0, 1, 1), 0);
      expect(x.rect.top, 0);
    });
  });

  group('chạm', () {
    late List<(String, Json)> sent;
    late PicView view;
    TouchPad pad(int sdk, {bool ok = true}) {
      sent = [];
      view = PicView()..lay(const Size(1000, 500), const Size(1000, 500), const Rect.fromLTWH(0, 0, 1, 1), 0);
      return TouchPad(view: view, sdk: () => sdk, send: (c, a) async {
        sent.add((c, a));
        return ok;
      });
    }

    List<String> names() => [for (final (c, a) in sent) a['phase'] == null ? c : '$c ${a['phase']}'];
    Future<void> wait(WidgetTester t, int ms) => t.pump(Duration(milliseconds: ms));

    testWidgets('bấm', (t) async {
      final p = pad(25)..down(1, const Offset(500, 250));
      await wait(t, 60);
      p.up(1, const Offset(503, 252));
      expect(sent.single.$1, 'tap');
      expect(sent.single.$2, {'x': .5, 'y': .5, 'describe': false});
    });

    testWidgets('giữ trên Android 7: làm ngay khi còn giữ tay, thả tay không bấm thêm', (t) async {
      final p = pad(25)..down(1, const Offset(500, 250));
      await wait(t, 400);
      expect(names(), ['longpress']);
      p.up(1, const Offset(500, 250));
      expect(names(), ['longpress']);
    });

    testWidgets('hai ngón chỉ phóng hình, không gửi gì xuống máy khách', (t) async {
      final p = pad(28)..down(1, const Offset(400, 250));
      await wait(t, 20);
      p.move(1, const Offset(385, 250)); // ngón đầu đã nhích trước khi ngón hai chạm
      await wait(t, 20);
      p.down(2, const Offset(600, 250));
      p.move(1, const Offset(300, 250));
      p.move(2, const Offset(700, 250));
      expect(view.zoom, greaterThan(1.8));
      p.up(1, const Offset(300, 250));
      final at = view.rect;
      p.move(2, const Offset(650, 250));
      expect(view.rect.left, closeTo(at.left - 50, .01), reason: 'ngón còn lại vẫn dời hình');
      p.up(2, const Offset(650, 250));
      await wait(t, 500);
      expect(sent, isEmpty);
      // Nhấc hết tay rồi thì bấm lại bình thường, đúng chỗ trên hình đã phóng.
      p.down(3, const Offset(500, 250));
      final r = view.ratio(const Offset(500, 250));
      p.up(3, const Offset(500, 250));
      expect(sent.single.$2['x'], closeTo(r.dx, 1e-4));
    });

    testWidgets('kéo trên Android 8 trở lên: theo tay ngay', (t) async {
      final p = pad(28)..down(1, const Offset(500, 400));
      for (var i = 1; i <= 20; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await wait(t, 10);
        p.move(1, Offset(500, 400 - i * 10));
      }
      p.up(1, const Offset(500, 200));
      final n = names();
      expect(n.first, 'touch down');
      expect(n.last, 'touch up');
      expect(n.where((x) => x == 'touch move').length, inInclusiveRange(3, 20));
      expect(sent.last.$2['y'], .4);
      expect(n, isNot(contains('swipe')));
    });

    testWidgets('kéo trên Android 7: từng đoạn nối nhau, không hụt', (t) async {
      final p = pad(25)..down(1, const Offset(500, 450));
      for (var i = 1; i <= 40; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 12)));
        await wait(t, 12);
        p.move(1, Offset(500, 450 - i * 10));
      }
      p.up(1, const Offset(500, 40));
      expect(sent.length, greaterThan(1));
      expect({for (final (c, _) in sent) c}, {'swipe'});
      expect(sent.first.$2['y1'], .9);
      expect(sent.last.$2['y2'], .08);
      for (var i = 1; i < sent.length; i++) {
        expect(sent[i].$2['y1'], sent[i - 1].$2['y2']);
      }
    });

    testWidgets('máy khách không kéo theo thời gian thực được: gửi cả nét khi thả tay', (t) async {
      final p = pad(30, ok: false)..down(1, const Offset(500, 400));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 90)));
      p.move(1, const Offset(500, 300));
      await wait(t, 10);
      p.up(1, const Offset(500, 100));
      expect(names().last, 'swipe');
      sent.clear();
      p.down(2, const Offset(500, 400));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 90)));
      p.move(2, const Offset(500, 300));
      p.up(2, const Offset(500, 100));
      expect(names(), ['swipe']);
    });
  });

  group('màn hỗ trợ', () {
    for (final (name, size) in [('dọc nhỏ', const Size(320, 568)), ('dọc', const Size(390, 844)), ('ngang', const Size(720, 360)), ('ngang thấp', const Size(568, 320)), ('máy tính bảng', const Size(1024, 768))]) {
      testWidgets(name, (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        // Không có bộ giải mã trong bộ thử: app phải tự xin ảnh JPEG.
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('sbox/video'), (_) async => null);
        RemoteLink.giveUp = const Duration(seconds: 1);
        final srv = (await t.runAsync(_Server.start))!;
        Future<void> settle([int ms = 150]) async {
          await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
          await t.pump(const Duration(milliseconds: 100));
          await t.pump(const Duration(milliseconds: 400));
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await t.pump();
        }

        HttpOverrides.global = null;
        await t.runAsync(() async {
              await t.pumpWidget(MaterialApp(theme: appTheme(), home: Builder(builder: (c) => Center(child: FilledButton(onPressed: () => open(c, RemoteScreen(srv.page, again: (_) async => srv.page)), child: const Text('Vào'))))));
              await t.tap(find.text('Vào'));
              await t.pump();
              await t.pump(const Duration(milliseconds: 400));
              await Future<void>.delayed(const Duration(milliseconds: 300));
            });
        await settle();
        expect(srv.got.map((m) => m['type']), containsAllInOrder(['auth', 'view', 'watch']));
        expect(srv.got.firstWhere((m) => m['type'] == 'view')['codecs'], isEmpty);
        expect(find.text('Đang chờ hình từ máy khách…'), findsOneWidget);
        await t.runAsync(() => srv.frame(1280, 720));
        await settle();
        expect(find.byType(RawImage), findsOneWidget);
        expect(t.takeException(), isNull);

        // Bấm giữa hình
        await t.tapAt(t.getCenter(find.byKey(const ValueKey('pad'))));
        await settle(60);
        expect(srv.cmds('tap').single['args']['x'], closeTo(.5, .02));

        // Phím
        await t.tap(find.byTooltip('Quay lại'));
        await settle(60);
        expect(srv.cmds('key').single['args']['name'], 'back');

        // Gõ chữ: chỉ gửi phần vừa đổi
        await t.tap(find.byTooltip('Gõ chữ'));
        await settle(60);
        await t.enterText(find.byType(TextField), 'cà phe');
        await settle();
        await t.enterText(find.byType(TextField), 'cà phê đá');
        await settle();
        expect([for (final m in srv.cmds('text')) (m['args']['text'], m['args']['backspace'])], [('cà phe', 0), ('ê đá', 1)]);
        await t.testTextInput.receiveAction(TextInputAction.done);
        await settle();
        expect(srv.cmds('key').last['args']['name'], 'enter');
        expect(t.takeException(), isNull);
        await t.tap(find.byTooltip('Đóng bàn phím'));
        await settle(60);

        // Vẽ
        await t.tap(find.byTooltip('Vẽ chỉ chỗ cho khách'));
        await settle(60);
        await t.timedDragFrom(t.getCenter(find.byKey(const ValueKey('pad'))), const Offset(60, 40), const Duration(milliseconds: 300));
        await settle();
        expect(srv.cmds('annotate').where((m) => m['args']['op'] == 'stroke').first['args']['start'], true);
        expect(srv.cmds('swipe'), isEmpty);
        expect(t.takeException(), isNull);
        await t.tap(find.byTooltip('Vẽ xong'));
        await settle(60);

        // Bảng Thêm, lời nhắn
        await t.tap(find.byTooltip('Thêm'));
        await settle(60);
        await t.tap(find.text('Gửi lời nhắn lên màn khách'));
        await settle(60);
        expect(t.takeException(), isNull);
        await t.tap(find.textContaining('chờ một chút'));
        await settle();
        expect(srv.cmds('annotate').last['args']['op'], 'msg');

        // Khách rớt mạng rồi nối lại: tự xin hình lại
        srv.send({'type': 'device_removed', 'deviceId': _dev});
        await settle(60);
        expect(find.text('Đang chờ máy khách'), findsOneWidget);
        expect(t.takeException(), isNull);
        srv.got.clear();
        srv.send({'type': 'device', 'device': srv.device});
        await settle(60);
        expect(srv.got.where((m) => m['type'] == 'watch'), hasLength(1));
        expect(find.text('Đang chờ máy khách'), findsNothing);

        // Khách tắt hẳn
        srv.send({'type': 'device_removed', 'deviceId': _dev});
        await settle(1200);
        expect(find.text('Phiên hỗ trợ đã kết thúc'), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.tap(find.text('Đóng'));
        await settle(60);
        await t.pump(const Duration(seconds: 2));
        expect(find.byType(RemoteScreen), findsNothing);
        await t.runAsync(srv.stop);
        await t.pump(const Duration(seconds: 45));
      });
    }

    test('ảnh cũ tới trễ không đè lên video; nối lại mạng thì về lại video', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      HttpOverrides.global = null;
      final srv = await _Server.start();
      final v = _FakeVideo();
      final l = RemoteLink(srv.page, video: v);
      Future<void> wait([int ms = 200]) => Future<void>.delayed(Duration(milliseconds: ms));
      Future<void> video() async {
        srv.raw([5, _dev.length, ...ascii.encode(_dev), 1, ...List.filled(20, 0)]);
        await wait(50);
      }

      await l.start();
      await wait();
      expect(srv.got.firstWhere((m) => m['type'] == 'view')['codecs'], ['h264']);
      // Ảnh rồi video tới sát nhau, đúng thứ tự máy chủ gửi khi vào máy.
      final late = srv.frame(1280, 720);
      await video();
      v.onSize!(1280, 720);
      await late;
      await wait();
      expect(l.useVideo, true);
      expect(v.packets, 1);

      // Rớt mạng quá 3 giây: ảnh hiện tạm, video chạy tiếp (bộ giải mã không báo cỡ lại) thì phải về video.
      await wait(3100);
      await srv.frame(640, 360);
      await wait();
      expect(l.useVideo, false);
      await video();
      expect(l.useVideo, true);
      expect(l.size, const Size(1280, 720));

      // Điện thoại không giải được video: xin ảnh, và ảnh hiện ngay.
      v.onFail!();
      await wait(50);
      expect(srv.got.last, {'type': 'view', 'quality': 'auto', 'codecs': <Object?>[]});
      await srv.frame(640, 360);
      await wait();
      expect(l.useVideo, false);
      expect(l.size, const Size(640, 360));
      l.dispose();
      await srv.stop();
    });

    test('vé hết hạn', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      HttpOverrides.global = null;
      final srv = await _Server.start(ok: false);
      final l = RemoteLink(srv.page);
      await l.start();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(l.state, LinkState.denied);
      l.dispose();
      await srv.stop();
    });
  });
}

class _FakeVideo extends NativeVideo {
  int packets = 0;
  @override
  Future<bool> open() async {
    texture = 1;
    return true;
  }

  @override
  void push(ByteData packet) => packets++;
}

/// Máy chủ SBOX Hỗ trợ giả: nhận đúng các tin app gửi, trả lời như server/src/hub.js.
class _Server {
  _Server(this._http, this.ok);
  final HttpServer _http;
  final bool ok;
  WebSocket? _ws;
  final got = <Json>[];
  Uri get page => Uri.parse('http://127.0.0.1:${_http.port}/hotro/?device=$_dev#ht=ve');
  final Json device = {
    'id': _dev, 'name': 'Quán Cà phê Sớm Mai có tên rất dài để thử', 'online': true,
    'info': {'sdk': 25, 'appVersion': '1.0.5'},
    'status': {'accessibility': true, 'projection': true, 'landscape': true},
  };

  static Future<_Server> start({bool ok = true}) async {
    final s = _Server(await HttpServer.bind('127.0.0.1', 0), ok);
    s._http.listen((r) async {
      expect(r.uri.path, '/hotro/ws/web');
      final ws = s._ws = await WebSocketTransformer.upgrade(r);
      ws.listen((raw) {
        final m = jsonDecode(raw as String) as Json;
        s.got.add(m);
        if (m['type'] == 'auth') {
          expect(m['supportTicket'], 've');
          s.send({'type': 'auth', 'ok': ok});
          ok ? s.send({'type': 'devices', 'devices': [s.device]}) : ws.close(4401);
        } else if (m['type'] == 'cmd') {
          expect(m['deviceIds'], [_dev]);
          s.send({'type': 'result', 'reqId': m['reqId'], 'deviceId': _dev, 'ok': true, 'data': null});
        }
      });
    });
    return s;
  }

  Iterable<Json> cmds(String c) => got.where((m) => m['type'] == 'cmd' && m['cmd'] == c);
  void raw(List<int> b) => _ws!.add(Uint8List.fromList(b));
  void send(Json m) => _ws!.add(jsonEncode(m));

  Future<void> frame(int w, int h) async {
    final rec = ui.PictureRecorder();
    Canvas(rec).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xFF28BDBF));
    final png = (await (await rec.endRecording().toImage(w, h)).toByteData(format: ui.ImageByteFormat.png))!;
    _ws!.add(Uint8List.fromList([2, _dev.length, ...ascii.encode(_dev), ...png.buffer.asUint8List()]));
  }

  Future<void> stop() async {
    await _ws?.close();
    await _http.close(force: true);
  }
}
