import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_kds_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_kds_press.dart';

/// Khách gọi thêm đúng món mà phần trước bếp đã làm xong, đang chờ mang ra: trạm bếp phải thấy phần gọi thêm, màn Ra món
/// chỉ được đóng phần đã làm.

class _Auth extends AuthProvider {
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@comganam.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: 's1',
      allowedModules: const ['PosSell', 'PosKds']);
}

/// Máy chủ giả: Bàn 1 có một dòng Lẩu thái — đã báo bếp / đã làm xong / đã mang ra bao nhiêu phần. Trả vé và nhận thao tác
/// giống máy chủ thật.
class _Kitchen {
  double sent = 1, cooked = 1, out = 0;
  bool cooking = false, down = false;
  final calls = <Map<String, dynamic>>[];
  int chimes = 0;

  /// Vé tự khai, thay cho vé Lẩu thái ở trên.
  List<Map<String, Object?>>? board;

  Map<String, Object?> _item(String status, double qty, double sentQty, [String? part]) => {
        'id': 'l1', 'part': part, 'productId': 'p1', 'productName': 'Lẩu thái', 'qty': qty, 'sentQty': sentQty,
        'status': status, 'sentAt': DateTime.now().toUtc().subtract(const Duration(minutes: 3)).toIso8601String(),
      };

  List<Map<String, Object?>> get tickets {
    if (board case final b?) return b;
    final items = [
      if (sent > cooked) _item(cooking ? 'cooking' : 'queued', sent - cooked, sent),
      if (cooked > out) _item('ready', cooked - out, cooked, sent > cooked ? 'ready' : null),
    ];
    return [
      if (items.isNotEmpty)
        {
          'orderId': 'o1', 'orderNo': 'HD000231', 'tableName': 'Bàn 1', 'areaName': 'Tầng 1', 'status': 'queued',
          'sentAt': DateTime.now().toUtc().subtract(const Duration(minutes: 3)).toIso8601String(), 'items': items,
        },
    ];
  }

  void _prep(Map<String, dynamic> b) {
    calls.add(b);
    double? q(String k) => (b[k] as num?)?.toDouble();
    final seen = math.min(q('seenSentQty') ?? sent, sent);
    final cookOnly = b['cookOnly'] == true;
    switch (b['status']) {
      case 'ready':
        cooked = math.max(cooked, seen);
        cooking = false;
      case 'done' when seen > cooked:
        out = cookOnly ? out + seen - cooked : seen;
        cooked = seen;
        cooking = false;
      case 'done':
        if (!cookOnly) out = math.max(out, seen);
      case 'cooking':
        cooked = q('keepCookedQty') ?? (cooked >= sent ? out : cooked);
        cooking = true;
    }
  }

  Future<http.Response> handle(http.Request rq) async {
    if (down) throw const SocketException('mất mạng');
    Object? data = const [];
    if (rq.url.path.endsWith('/kds/tickets')) data = {'tickets': tickets};
    if (rq.url.path.endsWith('/kds/lines/l1/prep')) {
      _prep(Map<String, dynamic>.from(jsonDecode(rq.body) as Map));
      data = {};
    }
    return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
  }
}

Future<void> _settle(WidgetTester t, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Lượt tải vé định kỳ (8 giây khi không có SignalR).
Future<void> _poll(WidgetTester t) async {
  await t.pump(const Duration(seconds: 8));
  await _settle(t);
}

Future<void> _board(WidgetTester t, _Kitchen k, {required bool expoStep, String view = 'table',
    required Future<void> Function() act}) async {
  SharedPreferences.setMockInitialValues({'pos_kds_expo_step': expoStep, 'pos_kds_view': view, 'pos_kds_voice_on': false});
  t.view.physicalSize = const Size(1280, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  for (final ch in ['flutter_tts', 'dev.fluttercommunity.plus/wakelock_plus']) {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
  }
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.sboxhrm/kds_device'), (c) async {
    if (c.method == 'chime') k.chimes++;
    return null;
  });
  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
        ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
      ],
      child: MaterialApp(
        theme: ThemeProvider().lightTheme,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('vi')],
        home: const PosKdsScreen(),
      ),
    ));
    await _settle(t, 14);
    await act();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 12));
  }, () => MockClient(k.handle));
  expect(t.takeException(), isNull);
}

final _dish = find.text('Lẩu thái');
final _finish = find.byIcon(Icons.restaurant);

void main() {
  group('lệnh gửi máy chủ', () {
    KdsPressItem item(String id, String part, String status, double qty, double sent) =>
        (id: id, key: kdsItemKey(id, part), status: status, qty: qty, sentQty: sent);
    // SL đã báo 3, đã xong 1 (chờ mang ra).
    final board = [
      item('a', '', 'cooking', 2, 3),
      item('a', 'ready', 'ready', 1, 1),
      item('b', '', 'queued', 1, 1),
    ];

    test('mang ra phần chờ: chỉ đóng tới phần đã xong', () {
      final p = kdsPress(board, ['a|ready'], 'done');
      expect(p.ids, ['a']);
      expect(p.seen, {'a': 1});
      expect(p.cookOnly, isEmpty);
    });
    test('làm xong phần gọi thêm: gửi số đã báo, nhớ số đã xong trước đó để gọi lại', () {
      final p = kdsPress(board, ['a', 'b'], 'ready');
      expect(p.ids, ['a', 'b']);
      expect(p.seen, {'a': 3, 'b': 1});
      expect(p.keep, {'a': 1, 'b': 0});
      expect(p.cookOnly, isEmpty);
    });
    test('trạm không dùng bước Ra món bấm phần đang làm: phần chờ mang ra để nguyên', () {
      final p = kdsPress(board, ['a', 'b'], 'done');
      expect(p.seen, {'a': 3, 'b': 1});
      expect(p.cookOnly, ['a']);
    });
    test('bấm cả hai phần: một mã, đóng hết', () {
      final p = kdsPress(board, ['a', 'a|ready'], 'done');
      expect(p.ids, ['a']);
      expect(p.seen, {'a': 3});
      expect(p.cookOnly, isEmpty);
    });
    test('gọi lại món đã rời bảng: vẫn gửi đúng mã dòng', () {
      final p = kdsPress(const [], ['a'], 'cooking');
      expect(p.ids, ['a']);
      expect(p.seen, isEmpty);
    });
    test('thao tác chờ gửi áp theo từng phần; thao tác của bản app cũ theo mã dòng', () {
      final v = kdsPendingView([
        {'kind': 'prep', 'ids': ['a'], 'keys': ['a|ready'], 'status': 'done'},
        {'kind': 'prep', 'ids': ['b'], 'status': 'ready'},
        {'kind': 'prep', 'ids': ['c'], 'keys': ['c'], 'status': 'cooking', 'keep': {'c': 2}},
        {'kind': 'ack', 'ids': ['v']},
      ]);
      expect(v.status['a'], isNull);
      expect(v.status['a|ready']?.status, 'done');
      expect(v.status['b']?.status, 'ready');
      expect(v.status['c'], (status: 'cooking', keep: 2.0));
      expect(v.gone, {'v'});
    });
  });

  testWidgets('trạm bếp thấy phần gọi thêm, «Gọi lại» chỉ trả phần vừa bấm', (t) async {
    final k = _Kitchen();
    await _board(t, k, expoStep: true, act: () async {
      expect(_dish, findsNothing, reason: 'phần đầu đã xong, nằm ở màn Ra món');
      k.sent = 2;
      await _poll(t);
      expect(_dish, findsOneWidget, reason: 'phần gọi thêm phải lên trạm bếp');

      await t.tap(_finish.last);
      await _settle(t);
      expect(k.calls.last, {'status': 'ready', 'seenSentQty': 2});
      expect(_dish, findsNothing);

      await t.tap(find.textContaining('Gọi lại'));
      await _settle(t);
      expect(k.calls.last, {'status': 'cooking', 'keepCookedQty': 1});
      expect((k.cooked, k.out), (1, 0), reason: 'phần đầu vẫn chờ mang ra');
      expect(_dish, findsOneWidget);
    });
  });

  testWidgets('màn Ra món: mang ra phần đã xong, phần gọi thêm còn ở bếp; bếp làm xong thì kêu', (t) async {
    final k = _Kitchen()..sent = 2;
    await _board(t, k, expoStep: true, view: 'expo', act: () async {
      expect(find.text('Đã mang ra (1)'), findsOneWidget);
      expect(find.text('Còn chờ bếp: 1 Lẩu thái'), findsOneWidget);

      // Bếp làm xong phần gọi thêm khi phần đầu chưa mang ra: vẫn một món nhưng là 2 phần → phải kêu.
      final before = k.chimes;
      k.cooked = 2;
      await _poll(t);
      expect(find.text('Đã mang ra (2)'), findsOneWidget);
      expect(k.chimes, before + 1);

      k.cooked = 1;
      await _poll(t);
      await t.tap(find.text('Đã mang ra (1)'));
      await _settle(t);
      expect(k.calls.last, {'status': 'done', 'seenSentQty': 1});
      expect((k.sent, k.cooked, k.out), (2, 1, 1), reason: 'phần gọi thêm vẫn chờ bếp');
      expect(find.textContaining('Đã mang ra ('), findsNothing);
    });
  });

  testWidgets('trạm không dùng bước Ra món: bấm xong phần gọi thêm không đóng phần trạm khác đang chờ mang ra', (t) async {
    final k = _Kitchen()
      ..sent = 2
      ..cooking = true;
    await _board(t, k, expoStep: false, act: () async {
      expect(_dish, findsNWidgets(2));
      await t.tap(_dish.first);
      await _settle(t);
      expect(k.calls.last, {'status': 'done', 'seenSentQty': 2, 'cookOnly': true});
      expect((k.cooked, k.out), (2, 1));
      expect(_dish, findsOneWidget);
    });
  });

  testWidgets('bấm lúc mất mạng: gửi lại đúng phần đã bấm', (t) async {
    final k = _Kitchen()..sent = 2;
    await _board(t, k, expoStep: true, view: 'expo', act: () async {
      k.down = true;
      await t.tap(find.text('Đã mang ra (1)'));
      await _settle(t);
      expect(k.calls, isEmpty);
      expect(find.textContaining('Đã mang ra ('), findsNothing, reason: 'hiện ngay kết quả bấm');

      k.down = false;
      await _poll(t);
      expect(k.calls, [
        {'status': 'done', 'seenSentQty': 1},
      ]);
      expect((k.cooked, k.out), (1, 1));
    });
  });

  // Khách chọn hai topping, đơn ghi «Ít đá 50%»: thẻ gộp món từng chỉ hiện «+ Trân châu», bếp làm thiếu phần còn lại.
  testWidgets('bếp thấy đủ topping, ghi chú món và ghi chú đơn ở cả ba khung nhìn', (t) async {
    Map<String, Object?> ve(int ban, String mon, {String? ghiChu, String? don, double sl = 1, String tt = 'queued'}) => {
          'orderId': 'o$ban', 'orderNo': 'HD$ban', 'tableName': 'Bàn $ban', 'areaName': 'Tầng 1', 'status': tt,
          'orderNote': don, 'sentAt': DateTime.now().toUtc().toIso8601String(),
          'items': [
            {'id': 'l$ban', 'productId': mon, 'productName': mon, 'qty': sl, 'sentQty': sl, 'status': tt, 'note': ghiChu,
              'sentAt': DateTime.now().toUtc().toIso8601String()},
          ],
        };
    final k = _Kitchen()
      ..board = [
        ve(1, 'Trà sữa', ghiChu: '+ Trân châu\n+ Thạch phô mai', don: 'Ít đá 50%'),
        ve(2, 'Cà phê', ghiChu: '+ Shot x2'),
        ve(3, 'Cà phê', sl: 2),
        ve(4, 'Cà phê', don: 'Mang đi'),
        ve(5, 'Bạc xỉu', ghiChu: 'ít đá 50%', don: 'Ít đá 50%'),
      ];
    await _board(t, k, expoStep: false, view: 'dish', act: () async {
      expect(find.text('+ Trân châu\n+ Thạch phô mai\nÍt đá 50%'), findsOneWidget);
      expect(find.text('1 × + Shot x2'), findsOneWidget);
      expect(find.text('1 × Mang đi'), findsOneWidget);
      expect(find.text('ít đá 50%'), findsOneWidget, reason: 'gõ trùng ở hai ô thì hiện một lần');
      final o = t.renderObject<RenderParagraph>(find.descendant(
          of: find.text('+ Trân châu\n+ Thạch phô mai\nÍt đá 50%'), matching: find.byType(RichText)));
      expect(o.didExceedMaxLines, isFalse);
      expect(o.size.height, greaterThan(40), reason: 'đủ ba dòng, không bị cắt');
    });
    await _board(t, k, expoStep: false, view: 'table', act: () async {
      expect(find.text('+ Trân châu\n+ Thạch phô mai'), findsOneWidget);
      expect(find.text('Ít đá 50%'), findsNWidgets(2), reason: 'ghi chú đơn của Bàn 1 và Bàn 5');
      expect(find.text('Mang đi'), findsOneWidget);
    });
    k.board = [ve(1, 'Trà sữa', ghiChu: '+ Trân châu', don: 'Mang đi', tt: 'ready')];
    await _board(t, k, expoStep: true, view: 'expo', act: () async {
      expect(find.text('Mang đi'), findsOneWidget);
    });
  });

  testWidgets('thanh đầu màn bếp co vừa bề ngang ở tiếng Việt và tiếng Anh', (t) async {
    await t.runAsync(() async {
      final font = FontLoader('BeVietnamPro');
      for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
        font.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
      }
      await font.load();
    });
    addTearDown(() => trUseLanguage('vi'));
    for (final lang in const ['vi', 'en']) {
      await _board(t, _Kitchen(), expoStep: true, act: () async {
        await t.runAsync(() => trUseLanguage(lang));
        // Hẹp nhất trước: mỗi hàng chỉ báo tràn khung một lần.
        for (final w in const [760.0, 834.0, 960.0, 1024.0, 1100.0, 1280.0]) {
          t.view.physicalSize = Size(w, 800);
          await _settle(t, 2);
          expect(t.takeException(), isNull, reason: '$lang · rộng $w');
          expect(find.text(tr('Ra món')).hitTestable(), findsWidgets, reason: '$lang · rộng $w');
        }
      });
    }
  });
}
