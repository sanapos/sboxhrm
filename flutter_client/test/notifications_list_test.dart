import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/notifications_screen.dart';
import 'package:zkteco_flutter_client/services/signalr_service.dart';
import 'package:zkteco_flutter_client/services/system_notification_service.dart';
import 'package:zkteco_flutter_client/utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Máy chủ giả giữ danh sách thông báo như máy chủ thật: lọc đã đọc, chia trang, đánh dấu đọc. [online] = false: mất mạng.
class _Inbox {
  _Inbox(int count) : rows = [for (var i = 0; i < count; i++) _row(i)];

  final List<Map<String, Object?>> rows;
  bool online = true;
  final pages = <int>[];

  static Map<String, Object?> _row(int i) => {
        'id': 'n$i', 'type': 0, 'isRead': false, 'categoryCode': 'pos', 'categoryLabel': 'Bán hàng', //
        'title': 'Đơn số $i', 'message': 'Thu ngân B: bán đơn $i', 'fromUserName': 'Thu ngân B',
        'relatedEntityType': 'PosSaleOrder', 'relatedEntityId': 'o$i',
        'createdAt': DateTime.now().toUtc().subtract(Duration(minutes: i)).toIso8601String(),
      };

  int get unread => rows.where((r) => r['isRead'] != true).length;

  late final client = MockClient((req) async {
    if (!online) throw http.ClientException('mất mạng');
    final path = req.url.path;
    Object? data = const [];
    if (path.endsWith('/api/notifications/unread-count')) {
      data = unread;
    } else if (path.endsWith('/category-counts')) {
      data = [
        {'code': 'pos', 'total': rows.length, 'unread': unread},
      ];
    } else if (path.endsWith('/read')) {
      rows.firstWhere((r) => path.contains('/${r['id']}/'))['isRead'] = true;
      data = true;
    } else if (path.endsWith('/api/notifications')) {
      final q = req.url.queryParameters;
      final page = int.parse(q['page']!), size = int.parse(q['pageSize']!);
      pages.add(page);
      final match = [for (final r in rows) if (q['isRead'] == null || '${r['isRead']}' == q['isRead']) r];
      data = {'items': match.skip((page - 1) * size).take(size).toList(), 'totalCount': match.length};
    }
    return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
  });
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

class _Auth extends AuthProvider {
  _Auth(this.role);
  final String role;
  @override
  String get userRole => role;
  @override
  User? get user => User(id: 'u1', email: 'a@quan.vn', fullName: 'A', role: role, storeId: 's1');
}

/// Chức danh nào cũng được đánh dấu «Gửi thông báo».
class _MaySend extends PermissionProvider {
  @override
  bool canCreate(String? moduleCode) => moduleCode == 'Notification';
}

Widget _app(Widget body) =>
    MaterialApp(theme: ThemeProvider().lightTheme, home: Scaffold(body: NotificationOverlay(child: body)));

Future<void> _open(WidgetTester t, _Inbox inbox, Future<void> Function() act, {String? role}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await http.runWithClient(() async {
    final app = _app(const NotificationsScreen());
    await t.pumpWidget(role == null
        ? app
        : MultiProvider(providers: [
            ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth(role)),
            ChangeNotifierProvider<PermissionProvider>(create: (_) => _MaySend()),
          ], child: app));
    await _settle(t);
    await act();
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    // Màn mở kết nối thời gian thực, trong test không có máy chủ: dừng và cho hẹn giờ nối lại chạy hết.
    await SignalRService().disconnect();
    await t.pump(const Duration(seconds: 70));
  }, () => inbox.client);
}

/// Số trong ô lọc «Chưa đọc».
Finder _unreadChip(int n) => find.descendant(of: find.widgetWithText(ChoiceChip, 'Chưa đọc'), matching: find.text('$n'));

Set<String> _titles(WidgetTester t) => {
      for (final w in t.widgetList<Text>(find.textContaining(RegExp(r'^Đơn số \d+$'), skipOffstage: false))) w.data!,
    };

/// Cuộn tới hết danh sách, gom mọi dòng từng hiện.
Future<Set<String>> _scrollAll(WidgetTester t) async {
  final seen = _titles(t);
  for (var i = 0; i < 40; i++) {
    await t.drag(find.byType(CustomScrollView), const Offset(0, -700));
    await _settle(t);
    final before = seen.length;
    seen.addAll(_titles(t));
    if (seen.length == before && find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
  }
  return seen;
}

void main() {
  setUpAll(loadGuideFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('lọc «Chưa đọc», đọc vài tin rồi cuộn: không sót tin nào của trang sau', (t) async {
    final inbox = _Inbox(50);
    await _open(t, inbox, () async {
      await t.tap(find.textContaining('Chưa đọc').first);
      await _settle(t);
      final seen = _titles(t);
      for (final title in seen.take(3).toList()) {
        await t.tap(find.text(title));
        await _settle(t);
        expect(find.text(title), findsNothing, reason: 'đọc rồi thì ra khỏi danh sách chưa đọc');
      }
      seen.addAll(await _scrollAll(t));
      expect(seen, hasLength(50));
    });
  });

  testWidgets('tin mới tới: thêm một dòng, tới hai lần không đếm đôi', (t) async {
    final inbox = _Inbox(1);
    await _open(t, inbox, () async {
      final row = {..._Inbox._row(0), 'id': 'moi', 'title': 'Đơn số 99'};
      SignalRService().debugReceiveNotification(Map<String, dynamic>.from(row));
      await _settle(t);
      expect(find.text('Đơn số 99'), findsOneWidget);
      expect(_unreadChip(2), findsOneWidget);

      // Đã có trong danh sách (vừa tải về) rồi mới tới qua kết nối thời gian thực.
      SignalRService().debugReceiveNotification(Map<String, dynamic>.from(_Inbox._row(0)));
      await _settle(t);
      expect(find.text('Đơn số 0'), findsOneWidget);
      expect(_unreadChip(2), findsOneWidget);
    });
  });

  testWidgets('mất mạng: giữ danh sách và số chưa đọc; nối lại thì tự tải tin gửi trong lúc rớt', (t) async {
    final inbox = _Inbox(3);
    await _open(t, inbox, () async {
      expect(_unreadChip(3), findsOneWidget);
      inbox.online = false;
      SignalRService().debugConnection(false);
      ScreenRefreshNotifier.refreshNotificationCount();
      await _settle(t);
      expect(_titles(t), hasLength(3));
      expect(_unreadChip(3), findsOneWidget);

      inbox.rows.insert(0, {..._Inbox._row(0), 'id': 'luc-rot', 'title': 'Đơn số 77'});
      inbox.online = true;
      SignalRService().debugConnection(true);
      await _settle(t);
      expect(find.text('Đơn số 77'), findsOneWidget);
      expect(_unreadChip(4), findsOneWidget);
    });
  });

  testWidgets('mở lúc mất mạng: nói không tải được, bấm Thử lại thì có', (t) async {
    final inbox = _Inbox(2)..online = false;
    await _open(t, inbox, () async {
      expect(find.text('Không có thông báo'), findsNothing);
      expect(find.text('Không tải được thông báo'), findsOneWidget);
      inbox.online = true;
      await t.tap(find.text('Thử lại'));
      await _settle(t);
      expect(_titles(t), hasLength(2));
    });
  });

  testWidgets('trang sau tải hỏng: không bỏ qua trang đó', (t) async {
    final inbox = _Inbox(45);
    await _open(t, inbox, () async {
      inbox.online = false;
      final seen = await _scrollAll(t);
      expect(seen, hasLength(lessThan(45)));
      inbox.online = true;
      inbox.pages.clear();
      await t.tap(find.textContaining('Xem thêm'));
      await _settle(t);
      seen.addAll(await _scrollAll(t));
      expect(inbox.pages, [2, 3]);
      expect(seen, hasLength(45));
    });
  });

  testWidgets('nội dung quá ba dòng luôn có «Xem thêm», kể cả khi máy đặt chữ to', (t) async {
    const dishes = ['Set sashimi cá hồi, cá trích ép trứng ×1', 'Cuộn bụng cá hồi bơ ×2', 'Mì udon bò Mỹ ×1', 'Lẩu cá hồi măng chua ×1', 'Trà đào cam sả ×3'];
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    for (final scale in [1.0, 1.2]) {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      final inbox = _Inbox(5);
      for (var i = 0; i < 5; i++) {
        inbox.rows[i]['message'] = 'Bàn 5 · ${dishes.take(i + 1).join(', ')} · 616.000đ';
      }
      await _open(t, inbox, () async {
        var cut = 0;
        for (var i = 0; i < 5; i++) {
          final text = find.text('${inbox.rows[i]['message']}');
          final box = t.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText)));
          final more = find.descendant(of: find.ancestor(of: text, matching: find.byType(Column)).first, matching: find.text('Xem thêm'));
          expect(more, box.didExceedMaxLines ? findsOneWidget : findsNothing, reason: 'cỡ chữ $scale, tin $i');
          if (!box.didExceedMaxLines) continue;
          cut++;
          await t.ensureVisible(more);
          await t.tap(more);
          await _settle(t);
          expect(t.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText))).didExceedMaxLines, isFalse);
        }
        expect(cut, greaterThan(0), reason: 'bài thử phải có tin dài quá ba dòng');
      });
    }
  });

  // Máy chủ chỉ nhận thông báo từ cấp quản lý trở lên: thu ngân thấy nút thì soạn xong mới bị từ chối.
  for (final (role, shown) in const [('Admin', true), ('Manager', true), ('DepartmentHead', true), ('Cashier', false), ('Accountant', false), ('Employee', false)]) {
    testWidgets('nút Gửi thông báo với $role: ${shown ? 'có' : 'không'}', (t) async {
      await _open(t, _Inbox(1), role: role, () async {
        expect(find.text('Đơn số 0'), findsOneWidget);
        expect(find.byIcon(Icons.campaign_rounded), shown ? findsOneWidget : findsNothing);
      });
    });
  }

  testWidgets('tin chỉ để đọc: bấm vào là hiện trọn nội dung, bấm lần nữa thì gọn lại', (t) async {
    final inbox = _Inbox(1);
    const long = 'Nguyễn Văn An: Nêu lý do chưa đạt và cách bù trong tuần tới, kèm danh sách khách đã gọi\n'
        'Bạn cần giải trình kết quả KPI Tháng 12/2026: đạt 64,3% chỉ tiêu.';
    for (final (id, title, message) in [('dai', 'Yêu cầu giải trình', long), ('ngan', 'Yêu cầu nộp báo cáo', 'Doanh số tuần')]) {
      inbox.rows.add({
        ..._Inbox._row(1), 'id': id, 'type': 5, 'categoryCode': 'task', 'title': title, 'message': message, //
        'relatedEntityType': null, 'relatedEntityId': null,
      });
    }
    int? lines(String text) => t.widget<Text>(find.text(text)).maxLines;
    await _open(t, inbox, () async {
      expect((lines(long), find.text('Xem thêm').evaluate().length), (3, 1));
      await t.tap(find.text('Yêu cầu giải trình'));
      await _settle(t);
      expect((lines(long), find.text('Thu gọn').evaluate().length), (null, 1));
      expect(inbox.unread, 2, reason: 'mở ra là đã đọc');

      await t.tap(find.text('Yêu cầu nộp báo cáo'));
      await _settle(t);
      expect(find.text('Thu gọn'), findsOneWidget, reason: 'tin ngắn đã hiện đủ thì không có nút «Thu gọn»');

      await t.tap(find.text('Yêu cầu giải trình'));
      await _settle(t);
      expect((lines(long), find.text('Xem thêm').evaluate().length), (3, 1));
    });
  });

  testWidgets('tên người gửi đã có trong nội dung thì không nhắc lại', (t) async {
    final inbox = _Inbox(1);
    await _open(t, inbox, () async {
      expect(find.text('Thu ngân B: bán đơn 0'), findsOneWidget);
      expect(find.text('Thu ngân B'), findsNothing);
      expect(find.text('Bán hàng'), findsWidgets);
    });
  });

  testWidgets('popup máy hẹp: tiêu đề dài xuống dòng, không mất số tiền', (t) async {
    t.view.physicalSize = const Size(360, 720);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(_app(const SizedBox.expand()));
    NotificationOverlayManager().show(
      title: 'Đơn HD271220260006 · 100.000đ', message: 'Thu ngân B: 1 món', compact: false, playSound: false, //
      type: NotificationType.success,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(t.renderObject<RenderParagraph>(find.textContaining('100.000đ')).didExceedMaxLines, isFalse);
    await t.pump(const Duration(seconds: 6));
  });

  testWidgets('giờ yên lặng: thông báo trên khay không chuông, không rung', (t) async {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    final shown = <Map>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'show') shown.add((call.arguments as Map)['platformSpecifics'] as Map);
      return true;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    await t.runAsync(() async {
      await SystemNotificationService().showGeneral(title: 'A', message: 'a', channelId: 'attendance_quiet', quiet: true);
      await SystemNotificationService().showGeneral(title: 'B', message: 'b', channelId: 'attendance_urgent');
    });
    expect([for (final s in shown) (s['channelId'], s['playSound'], s['enableVibration'])],
        [('attendance_quiet', false, false), ('attendance_urgent', true, true)]);
  });
}
