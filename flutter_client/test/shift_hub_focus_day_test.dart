import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/my_schedule_view.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/schedule_board_view.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/shift_hub_screen.dart';
import 'package:zkteco_flutter_client/screens/shift_hub/shift_hub_ui.dart';
import 'package:zkteco_flutter_client/theme/sbox_tokens.dart';
import 'package:zkteco_flutter_client/utils/navigation_notifier.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Bấm tin «Lịch mới ngày …» của tuần khác: lịch mở đúng tuần đó, thẻ ngày hiện ngay trong màn và có viền. Trước đây luôn mở
/// tuần hiện tại nên nhân viên đọc thành «Chưa có ca». Đặt SBOX_SHOT_DIR để lưu ảnh.
final _thisWeek = ShiftUi.monday(DateTime.now());

/// Thứ Bảy tuần sau: nằm cuối danh sách thẻ, phải cuộn mới thấy.
final _day = _thisWeek.add(const Duration(days: 12));
final _nextWeek = _thisWeek.add(const Duration(days: 7));

void main() {
  /// Tuần (thứ Hai) mà từng lệnh xin máy chủ, theo thứ tự.
  final asked = <String>[];

  /// Tuần nào trả lời chậm.
  final hold = <String, Completer<void>>{};
  var swaps = <Map<String, Object?>>[];

  Map<String, Object?> week(String from) {
    final mon = DateTime.parse(from);
    final today = ShiftUi.key(DateTime.now());
    return {
      'templates': [
        {'id': 's1', 'name': 'Ca sáng', 'start': '07:00', 'end': '15:00', 'colorIndex': 0, 'active': true},
      ],
      'employee': {'id': 'e0'},
      'employees': const [],
      'summary': const <String, Object?>{},
      'today': today,
      'incomingSwaps': swaps,
      'days': [
        for (var i = 0; i < 7; i++)
          {
            'date': ShiftUi.key(mon.add(Duration(days: i))),
            'isToday': ShiftUi.key(mon.add(Duration(days: i))) == today,
            'isPast': ShiftUi.key(mon.add(Duration(days: i))).compareTo(today) < 0,
            if (mon.add(Duration(days: i)) == _day) 'schedule': {'shiftId': 's1', 'start': '07:00', 'end': '15:00'},
            'leaves': const [], 'swaps': const [],
          },
      ],
    };
  }

  final client = MockClient((rq) async {
    http.Response json(Object? data) => http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
    final p = rq.url.path;
    if (p.endsWith('/shift-hub/my') || p.endsWith('/shift-hub/board')) {
      final from = rq.url.queryParameters['from']!;
      asked.add('${p.split('/').last} $from');
      await hold[from]?.future;
      final w = week(from);
      return json(p.endsWith('board') ? {...w, 'days': [for (final d in w['days']! as List) (d as Map)['date']]} : w);
    }
    if (p.endsWith('/shift-hub/counts')) return json(const <String, Object?>{});
    return json(const []);
  });

  final key = GlobalKey();

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> show(WidgetTester t, Widget child, Future<void> Function() body, {Size size = const Size(390, 700), String role = 'Employee', String lang = 'vi'}) async {
    SharedPreferences.setMockInitialValues({'languageCode': lang});
    await t.runAsync(() => trUseLanguage(lang));
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await http.runWithClient(() async {
      await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
              create: (_) => AuthProvider()
                ..debugSetUser(User(id: 'u1', employeeId: 'e0', email: 'a@quan.vn', fullName: 'Nguyễn Văn An', role: role, storeId: 's1'))),
          ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(debugShowCheckedModeBanner: false, theme: ThemeProvider().lightTheme, home: Scaffold(body: child)),
        ),
      ));
      await settle(t);
      await body();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 5));
    }, () => client);
    expect(t.takeException(), isNull);
  }

  Future<void> shot(WidgetTester t, String name) async {
    final out = Platform.environment['SBOX_SHOT_DIR'];
    if (out == null) return;
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final png = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  /// Thẻ có viền «ngày trong tin».
  final marked = find.byWidgetPredicate((w) =>
      w is Container &&
      w.decoration is BoxDecoration &&
      (w.decoration! as BoxDecoration).border is Border &&
      ((w.decoration! as BoxDecoration).border! as Border).top.color == SboxColors.warning &&
      ((w.decoration! as BoxDecoration).border! as Border).top.width == 2);

  setUpAll(loadGuideFonts);
  setUp(() {
    asked.clear();
    hold.clear();
    swaps = [];
    NavigationNotifier.setScheduleDate(null);
  });

  testWidgets('Lịch của tôi mở theo tin: đúng tuần, thẻ ngày đó nằm trọn trong màn và có viền', (t) async {
    await show(t, MyScheduleView(focusDate: _day), () async {
      expect(asked, ['my ${ShiftUi.key(_nextWeek)}']);
      expect(marked, findsOneWidget);
      expect(find.descendant(of: marked, matching: find.textContaining('Ca sáng')), findsWidgets);
      final card = t.getRect(marked);
      expect(card.top, greaterThanOrEqualTo(0));
      expect(card.bottom, lessThanOrEqualTo(700 - 12), reason: 'không dính vào thanh dưới');
      await shot(t, 'lich-1-theo-tin');
    });
  });

  testWidgets('Tự mở lịch: tuần này, không thẻ nào có viền', (t) async {
    await show(t, const MyScheduleView(), () async {
      expect(asked, ['my ${ShiftUi.key(_thisWeek)}']);
      expect(marked, findsNothing);
    });
  });

  testWidgets('Đồng nghiệp xin đổi đúng ca ngày đó: để nguyên đầu trang, thấy ngay nút trả lời', (t) async {
    swaps = [
      {
        'id': 'w1', 'otherName': 'Lê Thị Thanh Tú', 'theirShift': 'Ca chiều', 'theirDate': ShiftUi.key(_day), //
        'myShift': 'Ca sáng', 'myDate': ShiftUi.key(_day), 'reason': 'Bận việc',
      },
    ];
    await show(t, MyScheduleView(focusDate: _day), () async {
      expect(find.text('Đồng ý').hitTestable(), findsOneWidget);
      await shot(t, 'lich-2-xin-doi-ca');
    });
  });

  testWidgets('Chuyển tuần khi tuần trước chưa tải xong: hiện đúng tuần đang chọn dù lượt cũ về sau', (t) async {
    final slow = hold[ShiftUi.key(_thisWeek)] = Completer<void>();
    await show(t, const MyScheduleView(), () async {
      slow.complete();
      await settle(t);
      final again = hold[ShiftUi.key(_nextWeek)] = Completer<void>();
      await t.tap(find.byIcon(Icons.chevron_right_rounded).hitTestable().first);
      await settle(t);
      await t.tap(find.byIcon(Icons.chevron_left_rounded).hitTestable().first);
      await settle(t);
      again.complete();
      await settle(t);
      expect(asked.last, 'my ${ShiftUi.key(_thisWeek)}');
      expect(find.textContaining('Ca sáng'), findsNothing, reason: 'ca đó là của tuần sau');
    });
  });

  testWidgets('Đang ở sẵn màn Ca làm việc mà bấm tin: chuyển sang Lịch của tôi, đúng tuần', (t) async {
    await show(t, const ShiftHubScreen(), role: 'Manager', () async {
      expect(asked, ['board ${ShiftUi.key(_thisWeek)}'], reason: 'quản lý vào thẳng bảng xếp ca');
      NavigationNotifier.setScheduleDate(_day, 'ShiftSwap');
      await settle(t);
      expect(asked.length, 1, reason: 'tin dành cho màn khác');
      NavigationNotifier.setScheduleDate(_day, 'WorkSchedule');
      await settle(t);
      expect(asked.last, 'my ${ShiftUi.key(_nextWeek)}');
      expect(marked, findsOneWidget);
      expect(NavigationNotifier.scheduleDate.value, isNull);
    });
  });

  testWidgets('Mở màn Ca làm việc từ tin: vào thẳng Lịch của tôi, đúng tuần', (t) async {
    NavigationNotifier.setScheduleDate(_day, 'WorkSchedule');
    await show(t, const ShiftHubScreen(), role: 'Manager', () async {
      expect(asked, ['my ${ShiftUi.key(_nextWeek)}']);
    });
  });

  testWidgets('Bảng xếp ca mở theo tin: đúng tuần', (t) async {
    await show(t, ScheduleBoardView(focusDate: _day), () async {
      expect(asked, ['board ${ShiftUi.key(_nextWeek)}']);
    });
  });

  testWidgets('Tiếng Anh: «This week» dài hơn «Tuần này» vẫn nằm trong thanh chọn tuần', (t) async {
    addTearDown(() => trUseLanguage('vi'));
    for (final w in const [360.0, 390.0]) {
      await show(t, MyScheduleView(focusDate: _day), size: Size(w, 700), lang: 'en', () async {
        expect(find.text('This week').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull, reason: 'rộng $w');
      });
    }
  });
}
