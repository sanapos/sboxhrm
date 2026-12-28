import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zkteco_flutter_client/screens/ai_learned_section.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/widgets/ai_answer_rating.dart';

/// Nút «Đúng / Chưa đúng» và thẻ «Điều trợ lý đã học». Đặt SBOX_SHOT_DIR để lưu ảnh duyệt.
Future<void> _loadFonts() async {
  final fl = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
  }
  await fl.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (root != null && icons.existsSync()) {
    await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
  }
}

final _shot = GlobalKey();

Future<void> _pump(WidgetTester t, Widget child, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: ThemeData(fontFamily: 'BeVietnamPro'),
    builder: (_, c) => RepaintBoundary(key: _shot, child: c),
    home: Scaffold(body: SingleChildScrollView(padding: const EdgeInsets.all(12), child: child)),
  ));
  await t.pumpAndSettle();
}

Future<void> _save(WidgetTester t, String name) async {
  expect(t.takeException(), isNull, reason: name);
  final dir = Platform.environment['SBOX_SHOT_DIR'];
  if (dir == null) return;
  final b = _shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await t.runAsync(() async {
    final png = await (await b.toImage()).toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

http.Response _ok(Object? data) =>
    http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: {'content-type': 'application/json; charset=utf-8'});

Map<String, dynamic> _mem(String id, String phrase, String meaning, {String kind = 'fact', String source = 'taught', String status = 'active', int uses = 0}) =>
    {'id': id, 'kind': kind, 'phrase': phrase, 'meaning': meaning, 'source': source, 'status': status, 'useCount': uses, 'by': 'Thu Hà'};

void main() {
  setUpAll(_loadFonts);

  group('Chấm câu trả lời', () {
    final sent = <(String, String?)>[];
    Map<String, dynamic> reply = {'isSuccess': true, 'data': {'remembered': true}};
    String? rated;
    Widget rating() => AiAnswerRating(
          onRated: (v) => rated = v,
          send: (r, c) async {
            sent.add((r, c));
            return reply;
          },
        );
    setUp(() {
      sent.clear();
      rated = null;
      reply = {'isSuccess': true, 'data': {'remembered': true}};
    });

    testWidgets('bấm đúng rồi bấm lại = bỏ chấm', (t) async {
      await _pump(t, rating(), const Size(390, 700));
      await t.tap(find.byTooltip('Trả lời đúng'));
      await t.pumpAndSettle();
      expect(rated, 'up');
      expect(find.byType(AlertDialog), findsNothing);
      await t.tap(find.byTooltip('Trả lời đúng'));
      await t.pumpAndSettle();
      expect(rated, isNull);
      expect(sent, [('up', null), ('none', null)]);
    });

    testWidgets('chưa đúng: ghi câu đúng thì gửi kèm, báo ngay dưới nút', (t) async {
      await _pump(t, rating(), const Size(390, 700));
      await t.tap(find.byTooltip('Trả lời chưa đúng'));
      await t.pumpAndSettle();
      expect(sent, [('down', null)], reason: 'bỏ ngang bảng vẫn giữ được lần chấm');
      await _save(t, 'ai_rate_dialog');
      await t.enterText(find.byType(TextField), ' Quán đóng cửa 23 giờ ');
      await t.pump();
      await t.tap(find.text('Gửi'));
      await t.pumpAndSettle();
      expect(sent.last, ('down', 'Quán đóng cửa 23 giờ'));
      expect(find.textContaining('Trợ lý đã nhớ'), findsOneWidget);
    });

    testWidgets('nhân viên góp ý: báo chờ duyệt', (t) async {
      reply = {'isSuccess': true, 'data': {'remembered': false}};
      await _pump(t, rating(), const Size(390, 700));
      await t.tap(find.byTooltip('Trả lời chưa đúng'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Đóng cửa 23 giờ');
      await t.pump();
      await t.tap(find.text('Gửi'));
      await t.pumpAndSettle();
      expect(find.textContaining('quản lý duyệt'), findsOneWidget);
    });

    testWidgets('máy chủ lỗi: không đánh dấu đã chấm, hiện lý do', (t) async {
      reply = {'isSuccess': false, 'message': 'Mất kết nối'};
      await _pump(t, rating(), const Size(390, 700));
      await t.tap(find.byTooltip('Trả lời đúng'));
      await t.pumpAndSettle();
      expect(rated, isNull);
      expect(find.text('Mất kết nối'), findsOneWidget);
    });
  });

  group('Điều trợ lý đã học', () {
    late List<String> calls;
    late List<Map<String, dynamic>> items;
    late bool canEdit;
    String? failSave;
    final api = MockClient((r) async {
      final p = r.url.path.split('/api/ai/assistant/').last;
      calls.add('${r.method} $p ${r.body}');
      if (r.method == 'GET') {
        return _ok({
          'canEdit': canEdit, 'items': items, 'good': 18, 'bad': 3,
          'wrong': [
            {'id': 'w1', 'question': 'Tháng này lời bao nhiêu?', 'answer': 'Chưa có số liệu.', 'correction': null},
            {'id': 'w2', 'question': 'Mấy giờ đóng cửa?', 'answer': '22 giờ', 'correction': 'Đóng 23 giờ'},
          ],
        });
      }
      if (r.method != 'DELETE' && failSave != null) {
        return http.Response(jsonEncode({'isSuccess': false, 'message': failSave}), 400, headers: {'content-type': 'application/json; charset=utf-8'});
      }
      if (r.method == 'DELETE') items = items.where((m) => !p.endsWith(m['id'] as String)).toList();
      return _ok({'id': 'x'});
    });
    setUp(() {
      calls = [];
      canEdit = true;
      failSave = null;
      items = [
        _mem('p1', 'Mấy giờ đóng cửa?', 'Đóng 23 giờ', source: 'feedback', status: 'pending'),
        _mem('a1', 'tsq', 'Trà sữa QA', kind: 'alias', source: 'confirmed', uses: 12),
        _mem('f1', 'Khách sỉ', 'Khách mua từ 20 ly trở lên trong một lần, giảm 10%, không cộng dồn khuyến mãi khác'),
      ];
    });
    Future<void> open(WidgetTester t, Size size) =>
        http.runWithClient(() => _pump(t, AiLearnedSection(api: ApiService()), size), () => api);

    for (final (name, size) in [('mobile', const Size(390, 900)), ('small', const Size(320, 900)), ('desktop', const Size(1100, 800))]) {
      testWidgets('hiện đủ, không tràn — $name', (t) async {
        await open(t, size);
        expect(find.textContaining('18 câu trả lời đúng'), findsOneWidget);
        expect(find.textContaining('Chờ duyệt'), findsOneWidget);
        expect(find.textContaining('đã dùng 12 lần'), findsOneWidget);
        await t.tap(find.textContaining('Câu bị chấm chưa đúng (1)'));
        await t.pumpAndSettle();
        expect(find.text('Tháng này lời bao nhiêu?'), findsOneWidget);
        await _save(t, 'ai_learned_$name');
      });
    }

    testWidgets('duyệt góp ý và xóa', (t) async {
      await http.runWithClient(() async {
        await _pump(t, AiLearnedSection(api: ApiService()), const Size(390, 1000));
        await t.tap(find.byTooltip('Duyệt'));
        await t.pumpAndSettle();
        expect(calls.any((c) => c.startsWith('POST memories/p1/approve')), isTrue);
        await t.tap(find.byTooltip('Xóa').at(1));
        await t.pumpAndSettle();
        expect(find.textContaining('tsq'), findsNWidgets(2));
        await t.tap(find.widgetWithText(FilledButton, 'Xóa'));
        await t.pumpAndSettle();
        expect(calls.any((c) => c.startsWith('DELETE memories/a1')), isTrue);
        expect(find.textContaining('tsq'), findsNothing);
      }, () => api);
    });

    testWidgets('dạy thêm: lỗi thì giữ chữ đã nhập', (t) async {
      failSave = 'Không ghi mật khẩu vào đây';
      await http.runWithClient(() async {
        await _pump(t, AiLearnedSection(api: ApiService()), const Size(390, 1000));
        await t.tap(find.text('Dạy thêm'));
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField).first, 'ts');
        await t.enterText(find.byType(TextField).last, 'Trà sữa');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
        await t.pumpAndSettle();
        expect(find.text('Không ghi mật khẩu vào đây'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'ts'), findsOneWidget);
        await _save(t, 'ai_teach_dialog');
        failSave = null;
        await t.tap(find.widgetWithText(FilledButton, 'Lưu'));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(calls.where((c) => c.startsWith('POST memories')).length, 2);
      }, () => api);
    });

    testWidgets('không có quyền sửa: chỉ xem', (t) async {
      canEdit = false;
      await open(t, const Size(390, 900));
      expect(find.byTooltip('Xóa'), findsNothing);
      expect(find.text('Dạy thêm'), findsNothing);
      expect(find.textContaining('Câu bị chấm'), findsNothing);
    });
  });
}
