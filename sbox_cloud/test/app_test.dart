// Chạy app thật với máy chủ thử (F:/rom sunmi/T1_port_N/licsrv/apptest/seed.py <cổng>): mở mọi màn cho từng loại tài khoản ở 4 cỡ máy,
// bắt lỗi tràn chữ, lỗi dựng màn, lỗi đọc dữ liệu.
//   flutter test --dart-define=API=http://127.0.0.1:8393
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:sbox_cloud/api.dart';
import 'package:sbox_cloud/main.dart';
import 'package:sbox_cloud/push.dart';
import 'package:sbox_cloud/screens/accounts.dart';
import 'package:sbox_cloud/screens/device.dart';
import 'package:sbox_cloud/screens/devices.dart';
import 'package:sbox_cloud/screens/more.dart';
import 'package:sbox_cloud/screens/notice_rules.dart';
import 'package:sbox_cloud/screens/notices.dart';
import 'package:sbox_cloud/screens/notify.dart';
import 'package:sbox_cloud/screens/support.dart';
import 'package:sbox_cloud/screens/system.dart';
import 'package:sbox_cloud/ui.dart';

const _pw = String.fromEnvironment('PW', defaultValue: 'thu-123456');
/// Chạy một phần tài khoản để chia bộ thử ra nhiều tiến trình.
const _only = String.fromEnvironment('WHO');
const _sizes = {'dt-nho': Size(320, 568), 'dt': Size(390, 844), 'ngang': Size(844, 390), 'bang': Size(1024, 768)};

void main() {
  final live = !apiBase.contains('pos.sana.vn');

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    HttpOverrides.global = null;
    session = Session(client: _RealTime());
    final store = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async {
      final a = (c.arguments as Map?) ?? const {};
      switch (c.method) {
        case 'write':
          store['${a['key']}'] = '${a['value']}';
        case 'delete':
          store.remove(a['key']);
        case 'read':
          return store[a['key']];
      }
      return null;
    });
  });

  test('khoá màn và giờ Việt Nam', () {
    expect(when(1735232400), '27/12/2024 00:00'); // 17:00 UTC ngày 26 = 0 giờ ngày 27 ở Việt Nam
    expect(when(0), '—');
  });

  testWidgets('lọc máy online / offline', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 60));
        if (i > 4 && find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
    }

    await t.runAsync(() async {
      await session.start();
      await session.login('chu1', _pw);
    });
    await t.pumpWidget(MaterialApp(theme: appTheme(), home: const DevicesScreen()));
    await settle();
    List<bool> shown() => t.widgetList<Online>(find.byType(Online, skipOffstage: false)).map((o) => o.on).toList();
    expect(find.textContaining('Kích hoạt '), findsWidgets);
    await t.tap(find.textContaining(RegExp(r'^Online \d+$')));
    await settle();
    expect(shown(), isNotEmpty);
    expect(shown(), everyElement(true));
    await t.tap(find.textContaining(RegExp(r'^Offline \d+$')));
    await settle();
    expect(shown(), isNotEmpty);
    expect(shown(), everyElement(false));
    await t.runAsync(session.logout);
  }, skip: !live || !(_only.isEmpty || _only.contains('chu1')));

  testWidgets('hộp thông báo: đọc nội dung, đánh dấu đã đọc', (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<void> settle() async {
      for (var i = 0; i < 40; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 60));
        if (i > 14 && find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
    }

    await t.runAsync(() async {
      await session.start();
      await session.login('chu1', _pw);
    });
    await t.pumpWidget(const CloudApp());
    await settle();
    final n = session.badge('notices');
    expect(n, greaterThan(1), reason: 'bài này đọc hết tin mẫu: chạy lại seed.py trước khi thử lần nữa');
    await t.tap(find.byTooltip('Thông báo, $n tin chưa đọc'));
    await settle();
    expect(find.text('Chưa đọc ($n)'), findsOneWidget);
    expect(find.text('Khách xin hỗ trợ'), findsWidgets);
    await t.tap(find.text('Khách xin hỗ trợ').first);
    await settle();
    expect(find.text('Chi tiết thiết bị'), findsOneWidget);
    expect(session.badge('notices'), n - 1);
    await t.tap(find.byType(BackButton).last);
    await settle();
    await t.tap(find.text('Đọc hết'));
    await settle();
    expect(find.textContaining('Chưa đọc ('), findsNothing);
    expect(session.badge('notices'), 0);
    final row = find.descendant(of: find.byType(ListPane, skipOffstage: false), matching: find.byType(Dismissible, skipOffstage: false), skipOffstage: false);
    int rows() => row.evaluate().length;
    final all = rows();
    // Vuốt phải: để lại thành chưa đọc.
    await t.drag(row.first, const Offset(300, 0));
    await settle();
    expect(find.text('Chưa đọc (1)'), findsOneWidget);
    expect(session.badge('notices'), 1);
    expect(rows(), all);
    // Vuốt trái: xóa một tin, rồi hoàn tác.
    await t.drag(row.first, const Offset(-300, 0));
    await settle();
    expect(rows(), all - 1);
    expect(session.badge('notices'), 0);
    await t.tap(find.text('Hoàn tác'));
    await settle();
    expect(rows(), all);
    expect(session.badge('notices'), 1);
    // Xóa tin đã đọc chừa tin chưa đọc; xóa tất cả thì hỏi trước.
    await t.tap(find.text('Xóa tin đã đọc'));
    await settle();
    expect(rows(), 1);
    await t.tap(find.byTooltip('Xóa tất cả'));
    await settle();
    await t.tap(find.text('Không'));
    await settle();
    expect(rows(), 1);
    await t.tap(find.byTooltip('Xóa tất cả'));
    await settle();
    await t.tap(find.widgetWithText(FilledButton, 'Xóa tất cả'));
    await settle();
    expect(rows(), 0);
    expect(find.textContaining('Chưa có thông báo nào'), findsOneWidget);
    // Phân quyền: chủ đại lý chỉ thấy phần nhân viên.
    await t.tap(find.byTooltip('Cài đặt thông báo'));
    await settle();
    await t.scrollUntilVisible(find.text('Phân quyền thông báo'), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text('Phân quyền thông báo'));
    await settle();
    expect(find.text('Nhân viên đại lý'), findsOneWidget);
    expect(find.text('Tổng công ty'), findsNothing);
    bool on() => t.widget<SwitchListTile>(find.byType(SwitchListTile).first).value;
    expect(on(), true);
    await t.tap(find.byType(SwitchListTile).first);
    await settle();
    expect(on(), false);
    await t.tap(find.byType(SwitchListTile).first);
    await settle();
    expect(on(), true);
    await t.runAsync(session.logout);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 40));
  }, skip: !live || !(_only.isEmpty || _only.contains('chu1')));

  for (final u in ['tongcty', 'chixem', 'chu1', 'nv1', 'nvxem'].where((u) => _only.isEmpty || _only.split(',').contains(u))) {
    for (final s in _sizes.entries) {
      testWidgets('$u ${s.key}', (t) async {
        t.view.physicalSize = s.value;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        // Chữ to 1,3 lần trên điện thoại thường: kiểm luôn người dùng phóng chữ.
        if (s.key == 'dt') t.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);

        Future<void> settle() async {
          for (var i = 0; i < 40; i++) {
            await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
            await t.pump(const Duration(milliseconds: 60));
            if (i > 2 && find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
          }
          await t.pump(const Duration(milliseconds: 400));
          expect(find.byType(CircularProgressIndicator), findsNothing);
          expect(find.byType(LoadError), findsNothing);
          expect(t.takeException(), isNull);
        }

        Future<void> scroll() async {
          final l = find.byType(ListView);
          if (l.evaluate().isEmpty) return;
          for (var i = 0; i < 12; i++) {
            await t.drag(l.last, const Offset(0, -400), warnIfMissed: false);
            await t.pump(const Duration(milliseconds: 30));
          }
          await settle();
        }

        await t.runAsync(() async {
          await session.start();
          await session.login(u, _pw);
        });
        await t.pumpWidget(const CloudApp());
        await settle();
        expect(find.text('SBOX CLOUD'), findsOneWidget);
        await scroll();
        final nav = t.state<NavigatorState>(find.byType(Navigator).first);
        final list = await t.runAsync(() => session.get('devices', {'n': '1'}));
        final fp = jl(list!['items']).firstOrNull?['fp'] as String?;
        final screens = <Widget>[
          const DevicesScreen(), if (fp != null) DeviceScreen(fp), const MoreScreen(), const NoticesScreen(), if (session.can('user') && !session.staff) const NoticeRulesScreen(), for (final s in PushState.values) _Notify(s), const KeysScreen(), const HistoryScreen(), const LoginsScreen(), const UserScreen(''),
          if (session.can('support')) const SupportScreen(), if (session.can('user')) const UsersScreen(), if (session.can('dealer')) ...[const DealersScreen(), const DealerScreen(1, 'Đại lý')],
          if (session.can('flash')) const FlashScreen(), if (session.can('alerts')) const AlertsScreen(),
        ];
        for (final w in screens) {
          nav.push(MaterialPageRoute<void>(builder: (_) => w));
          await t.pump();
          await settle();
          await scroll();
          nav.pop();
          await t.pump(const Duration(milliseconds: 400));
          expect(t.takeException(), isNull, reason: '$w');
        }
        await t.runAsync(session.logout);
        await t.pump(const Duration(milliseconds: 400));
        expect(find.text('Đăng nhập'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 40));
      }, skip: !live);
    }
  }

  test('mất kết nối khi đang gửi thao tác thì báo chưa rõ kết quả', () async {
    final s = Session(client: _Drop());
    await expectLater(s.act('/device/block', const {}), throwsA(isA<ApiError>().having((e) => e.unsure, 'unsure', true)));
    await expectLater(s.get('home'), throwsA(isA<ApiError>().having((e) => e.unsure, 'unsure', false)));
  });
}

/// Màn «Thông báo» ở từng trạng thái.
class _Notify extends StatelessWidget {
  const _Notify(this.s);
  final PushState s;
  @override
  Widget build(BuildContext context) {
    push.state = s;
    return const NotifyScreen();
  }
}

/// Mạng chạy ngoài thời gian giả lập của flutter_test.
class _RealTime extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final out = Completer<http.StreamedResponse>();
    Zone.root.run(() async {
      final c = http.Client();
      try {
        final r = await c.send(request);
        final b = await r.stream.toBytes();
        out.complete(http.StreamedResponse(Stream.value(b), r.statusCode, headers: r.headers));
      } catch (e, s) {
        out.completeError(e, s);
      } finally {
        c.close();
      }
    });
    return out.future;
  }
}

class _Drop extends http.BaseClient {
  @override
  Future<IOStreamedResponse> send(http.BaseRequest request) => throw http.ClientException('Connection closed before full header was received');
}
