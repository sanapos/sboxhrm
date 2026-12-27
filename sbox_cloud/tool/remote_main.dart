// Bản thử riêng màn hỗ trợ từ xa, nối thẳng tới máy khách giả (tool/remote-fake). Không đăng nhập, không dính máy chủ thật.
// Cổng 9123 trên máy (adb forward tcp:9123 tcp:9123) giả chạm nhiều ngón và đo khung hình:
//   /touch?ms=600&p=x1,y1,x2,y2&p=...   mỗi p là một ngón đi từ điểm đầu tới điểm cuối (toạ độ logic)
//   /perf                               số khung và thời gian dựng / vẽ từ lần hỏi trước
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:sbox_cloud/screens/remote.dart';
import 'package:sbox_cloud/ui.dart';

void main() {
  runApp(MaterialApp(
    theme: appTheme(),
    debugShowCheckedModeBanner: false,
    locale: const Locale('vi'),
    supportedLocales: const [Locale('vi')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Builder(
      builder: (c) => Scaffold(
        appBar: AppBar(title: const Text('Thử hỗ trợ từ xa')),
        body: Center(
          child: FilledButton(
              onPressed: () => open(c, RemoteScreen(Uri.parse(const String.fromEnvironment('PAGE')), again: (_) async => Uri.parse(const String.fromEnvironment('PAGE')))),
              child: const Text('Vào hỗ trợ')),
        ),
      ),
    ),
  ));
  _serve();
}

Future<void> _serve() async {
  final frames = <FrameTiming>[];
  SchedulerBinding.instance.addTimingsCallback(frames.addAll);
  final s = await HttpServer.bind('127.0.0.1', 9123, shared: true);
  await for (final r in s) {
    if (r.uri.path == '/touch') {
      await _touch(r.uri.queryParametersAll['p']!, int.parse(r.uri.queryParameters['ms'] ?? '500'));
    } else {
      String ms(Iterable<int> v, double q) => v.isEmpty ? '-' : ((v.toList()..sort())[((v.length - 1) * q).round()] / 1000).toStringAsFixed(1);
      final b = frames.map((f) => f.buildDuration.inMicroseconds), g = frames.map((f) => f.rasterDuration.inMicroseconds);
      final slow = frames.where((f) => f.buildDuration.inMicroseconds > 16667 || f.rasterDuration.inMicroseconds > 16667).length;
      r.response.write('khung=${frames.length} cham=$slow dung p50=${ms(b, .5)} p95=${ms(b, .95)} ve p50=${ms(g, .5)} p95=${ms(g, .95)} max=${ms(g, 1)}\n');
      frames.clear();
    }
    await r.response.close();
  }
}

int _id = 5000;
Future<void> _touch(List<String> paths, int ms) async {
  final g = GestureBinding.instance;
  final p = [for (final x in paths) x.split(',').map(double.parse).toList()];
  final id = [for (final _ in p) ++_id];
  Offset at(int i, double k) => Offset(p[i][0] + (p[i][2] - p[i][0]) * k, p[i][1] + (p[i][3] - p[i][1]) * k);
  final t = Stopwatch()..start();
  for (var i = 0; i < p.length; i++) {
    g.handlePointerEvent(PointerDownEvent(pointer: id[i], position: at(i, 0)));
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  t.reset();
  final last = [for (var i = 0; i < p.length; i++) at(i, 0)];
  while (t.elapsedMilliseconds < ms) {
    await SchedulerBinding.instance.endOfFrame;
    for (var i = 0; i < p.length; i++) {
      final q = at(i, (t.elapsedMilliseconds / ms).clamp(0, 1));
      g.handlePointerEvent(PointerMoveEvent(pointer: id[i], position: q, delta: q - last[i]));
      last[i] = q;
    }
  }
  for (var i = 0; i < p.length; i++) {
    g.handlePointerEvent(PointerUpEvent(pointer: id[i], position: at(i, 1)));
  }
}
