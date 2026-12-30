import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/link.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/kpi_screen.dart';
import 'package:zkteco_flutter_client/utils/notification_navigation.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

import 'guide_shots/guide_shot_kit.dart' show loadGuideFonts;

/// Bốn nút liên hệ nhân viên ở «Top hiệu suất» của màn KPI. Trước 30/12/2026 bấm «Gửi» chỉ hiện «Đã gửi…», không có gì
/// tới máy chủ. Chạy qua đúng màn KPI, máy chủ giả ghi lại tin đã nhận.
class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];
  bool works = true;
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return works;
  }
}

class _Perm extends PermissionProvider {
  _Perm(this.canSend, this.seesTasks);
  final bool canSend;
  final bool seesTasks;
  @override
  bool canCreate(String? moduleCode) => moduleCode == 'Notification' ? canSend : true;
  @override
  bool canView(String? moduleCode) => moduleCode == 'Task' ? seesTasks : super.canView(moduleCode);
}

/// Bình có tài khoản; Cường chưa có số, chưa có tài khoản; Dũng đang khóa tài khoản; Em không còn hồ sơ (đã nghỉ).
const _binh = 'Trần Thị Bình';
const _cuong = 'Lê Văn Cường';
const _dung = 'Phạm Minh Dũng';
const _em = 'Hoàng Thị Em';

const _profiles = [
  {'id': 'e2', 'employeeCode': 'NV2', 'lastName': 'Trần Thị', 'firstName': 'Bình', 'phoneNumber': '0912 345 678', 'hasAccount': true},
  {'id': 'e3', 'employeeCode': 'NV3', 'lastName': 'Lê Văn', 'firstName': 'Cường', 'phoneNumber': 'không có', 'hasAccount': false},
  {'id': 'e4', 'employeeCode': 'NV4', 'lastName': 'Phạm Minh', 'firstName': 'Dũng', 'phoneNumber': '0987654321 / 0911222333', 'hasAccount': true},
];

Map<String, Object?> _target(String id, String name, num rate) => {
      'id': 't-$id', 'employeeId': id, 'employeeName': name, 'employeeCode': id, 'department': 'Kinh doanh',
      'criteriaType': 0, 'targetValue': 100000000, 'actualValue': rate * 1000000, 'completionRate': rate, 'completionSalary': 0,
    };

const _binhAccount = {'employeeId': 'e2', 'userId': 'tk-binh', 'name': _binh, 'hasApp': true};

void main() {
  final launcher = _Launcher();
  late List<Map<String, dynamic>> sent;
  late List<Map<String, Object?>> audience;

  /// Trả lời của máy chủ cho lần gửi tới; null = mất mạng. Hết danh sách thì nhận bình thường.
  late List<Map<String, Object?>?> replies;
  late bool offline;
  Completer<void>? slow;

  Map<String, Object?> delivered([Map<String, Object?> more = const {}]) => {
        'isSuccess': true,
        'data': {'recipients': 1, 'withApp': 1, 'withoutApp': 0, 'delivered': 1, 'skipped': 0, 'pushSent': true, ...more},
      };

  final client = MockClient((req) async {
    final p = req.url.path;
    if (offline) throw const SocketException('Connection refused');
    Map<String, Object?> body = {'isSuccess': true, 'data': const []};
    if (p.endsWith('/kpi/periods')) {
      body = {'isSuccess': true, 'data': [{'id': 'p1', 'name': 'Tháng 12/2026', 'status': 0, 'periodStart': '2026-12-01T00:00:00', 'periodEnd': '2026-12-31T00:00:00'}]};
    } else if (p.endsWith('/credentials-status')) {
      body = {'isSuccess': true, 'data': {'configured': false}};
    } else if (p.endsWith('/kpi/dashboard')) {
      body = {'isSuccess': true, 'data': {'totalEmployees': 4, 'averageCompletion': 90}};
    } else if (p.endsWith('/kpi/employee-targets')) {
      body = {'isSuccess': true, 'data': [_target('e2', _binh, 64.25), _target('e3', _cuong, 50), _target('e4', _dung, 40), _target('e5', _em, 30)]};
    } else if (p.endsWith('/api/employees')) {
      body = {'isSuccess': true, 'data': {'items': _profiles, 'totalCount': _profiles.length}};
    } else if (p.endsWith('/notification-center/audience')) {
      body = {'isSuccess': true, 'data': {'employees': audience, 'departments': const [], 'branches': const []}};
    } else if (p.endsWith('/notification-center/send')) {
      sent.add(jsonDecode(req.body) as Map<String, dynamic>);
      await slow?.future;
      final reply = replies.isEmpty ? delivered() : replies.removeAt(0);
      if (reply == null) throw const SocketException('Connection refused');
      body = reply;
    }
    return http.Response.bytes(utf8.encode(jsonEncode(body)), body['isSuccess'] == true ? 200 : 400,
        headers: {'content-type': 'application/json; charset=utf-8'});
  });

  setUpAll(loadGuideFonts); // phông thật, không thì chữ rộng gấp đôi và báo tràn oan
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UrlLauncherPlatform.instance = launcher;
    launcher
      ..opened.clear()
      ..works = true;
    sent = [];
    audience = [_binhAccount];
    replies = [];
    offline = false;
    slow = null;
    appNotification.clear();
  });

  Future<void> settle(WidgetTester t, [int frames = 8]) async {
    for (var i = 0; i < frames; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 80));
    }
  }

  void kpiTest(
    String name,
    Future<void> Function(WidgetTester t) body, {
    Size size = const Size(1280, 1400),
    double text = 1,
    String role = 'Manager',
    bool canSend = true,
    bool seesTasks = true,
  }) =>
      testWidgets(name, (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final auth = AuthProvider()
          ..debugSetUser(User(id: 'u1', employeeId: 'e1', email: 'quanly@quan.vn', fullName: 'Nguyễn Văn An', role: role, storeId: 's1'));
        await http.runWithClient(() async {
          await t.pumpWidget(MultiProvider(
            providers: [
              ChangeNotifierProvider<AuthProvider>.value(value: auth),
              ChangeNotifierProvider<PermissionProvider>(create: (_) => _Perm(canSend, seesTasks)),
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
              locale: const Locale('vi'),
              builder: (c, child) => MediaQuery(
                data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true, textScaler: TextScaler.linear(text)),
                child: NotificationOverlay(child: child!),
              ),
              home: const Scaffold(body: KpiScreen()),
            ),
          ));
          await settle(t);
          await body(t);
          expect(t.takeException(), isNull);
          await t.pump(const Duration(seconds: 15)); // thông báo nổi tự tắt
        }, () => client);
      });

  final dialog = find.byType(AlertDialog);
  Finder inDialog(Finder f) => find.descendant(of: dialog, matching: f);

  /// Bấm nút [tip] trên dòng của [name] ở «Top hiệu suất»: bốn người xếp từ % cao xuống thấp.
  Future<void> tapOn(WidgetTester t, String name, String tip) async {
    final button = find.byTooltip(tip).at(const [_binh, _cuong, _dung, _em].indexOf(name));
    await t.ensureVisible(button);
    await t.pump();
    await t.tap(button);
    await settle(t);
  }

  Future<void> press(WidgetTester t, String label) async {
    final b = inDialog(find.text(label)).last;
    await t.ensureVisible(b);
    await t.pump();
    await t.tap(b);
    await settle(t);
  }

  /// Chữ của thông báo nổi đang hiện.
  String toast() => [for (final n in appNotification.notifications) '${n.title} · ${n.message}'].join(' | ');

  /// Nhân viên bấm vào tin thì mở danh sách thông báo (đọc được cả tin), không nhảy sang màn họ không có quyền xem.
  void expectOpensNotificationList(Map<String, dynamic> message) {
    expect(message['link'], isNull);
    expect(
        resolveEntityTypeForNotification(categoryCode: message['categoryCode'] as String, title: message['title'] as String), isNull,
        reason: '${message['title']}');
  }

  group('Gọi điện', () {
    kpiTest('hiện số của nhân viên, bấm «Gọi điện» thì mở màn gọi đúng số', (t) async {
      await tapOn(t, _binh, 'Gọi điện');
      expect(inDialog(find.text('Gọi điện cho $_binh')), findsOneWidget);
      expect(inDialog(find.text('0912 345 678')), findsOneWidget);
      expect(launcher.opened, isEmpty, reason: 'bấm nhầm nút thì chưa gọi');
      await press(t, 'Gọi điện');
      expect(launcher.opened, ['tel:0912345678']);
      expect(dialog, findsNothing);
      expect(toast(), isEmpty, reason: 'màn gọi đã mở, không cần báo gì thêm');
    });

    kpiTest('hồ sơ ghi hai số thì gọi số đầu', (t) async {
      await tapOn(t, _dung, 'Gọi điện');
      await press(t, 'Gọi điện');
      expect(launcher.opened, ['tel:0987654321']);
    });

    kpiTest('máy không gọi được thì nói rõ và giữ số trên màn', (t) async {
      launcher.works = false;
      await tapOn(t, _binh, 'Gọi điện');
      await press(t, 'Gọi điện');
      expect(toast(), 'Máy này không gọi điện được · Dùng điện thoại bấm số 0912 345 678 để gọi $_binh.');
      expect(inDialog(find.text('0912 345 678')), findsOneWidget);
    });

    kpiTest('chưa có số hoặc không xem được hồ sơ thì nói rõ, không mở bảng', (t) async {
      await tapOn(t, _cuong, 'Gọi điện');
      expect(toast(), 'Chưa có số điện thoại của $_cuong · Thêm số vào hồ sơ ở màn Nhân viên rồi gọi lại.');
      expect(dialog, findsNothing);
      await tapOn(t, _em, 'Gọi điện');
      expect(toast(), startsWith('Không có số điện thoại của $_em · Chưa tải được hồ sơ'));
      expect(dialog, findsNothing);
      expect(launcher.opened, isEmpty);
    });
  });

  group('Yêu cầu giải trình', () {
    kpiTest('gửi đúng người, đúng chữ đã soạn', (t) async {
      await tapOn(t, _binh, 'Yêu cầu giải trình');
      expect(inDialog(find.text(_binh)), findsOneWidget);
      expect(inDialog(find.text('KPI Tháng 12/2026: đạt 64,3%')), findsOneWidget);
      await t.enterText(inDialog(find.byType(TextField)), '  Nêu lý do [chậm] và {cách bù}  ');
      await press(t, 'Gửi yêu cầu');
      expect(sent, [
        {
          'title': 'Yêu cầu giải trình',
          // Máy chủ từ chối «[…]» và thay «{…}» bằng dữ liệu nhân viên nên hai dấu này đổi thành ngoặc tròn.
          'body': 'Nêu lý do (chậm) và (cách bù)\nBạn cần giải trình kết quả KPI Tháng 12/2026: đạt 64,3% chỉ tiêu.',
          'categoryCode': 'task', 'type': 5, 'audience': 'users', 'userIds': ['tk-binh'],
        }
      ]);
      expectOpensNotificationList(sent.single);
      expect(dialog, findsNothing);
      expect(toast(), 'Đã gửi yêu cầu giải trình · Đã đẩy thông báo tới điện thoại của $_binh.');
    });

    kpiTest('không soạn gì vẫn gửi được, tin không có dòng trống', (t) async {
      await tapOn(t, _binh, 'Yêu cầu giải trình');
      await press(t, 'Gửi yêu cầu');
      expect(sent.single['body'], 'Bạn cần giải trình kết quả KPI Tháng 12/2026: đạt 64,3% chỉ tiêu.');
    });

    kpiTest('máy chủ từ chối, mất mạng: báo lý do, giữ bảng và chữ đã soạn, gửi lại được', (t) async {
      const refused = 'Cửa hàng chỉ gửi được 30 thông báo mỗi giờ.';
      replies = [{'isSuccess': false, 'message': refused}, null];
      await tapOn(t, _binh, 'Yêu cầu giải trình');
      await t.enterText(inDialog(find.byType(TextField)), 'Nêu lý do');
      await press(t, 'Gửi yêu cầu');
      expect(inDialog(find.text(refused)), findsOneWidget);
      expect(toast(), isEmpty, reason: 'chưa gửi được thì không được báo «Đã gửi»');

      await press(t, 'Gửi yêu cầu');
      expect(inDialog(find.text(refused)), findsNothing);
      expect(inDialog(find.textContaining('kết nối')), findsOneWidget);
      expect(inDialog(find.textContaining('Socket')), findsNothing);
      expect(inDialog(find.text('Nêu lý do')), findsOneWidget);
      expect(toast(), isEmpty);

      await press(t, 'Gửi yêu cầu');
      expect(dialog, findsNothing);
      expect(sent, hasLength(3));
      expect(sent.last['body'], startsWith('Nêu lý do\n'));
      expect(toast(), startsWith('Đã gửi yêu cầu giải trình'));
    });

    kpiTest('chưa có tài khoản thì nói ngay, không gửi; tạo tài khoản xong gửi được luôn', (t) async {
      await tapOn(t, _cuong, 'Yêu cầu giải trình');
      final why = inDialog(find.textContaining('$_cuong chưa có tài khoản đăng nhập nên không nhận được thông báo.'));
      expect(why, findsOneWidget);
      await t.enterText(inDialog(find.byType(TextField)), 'Nêu lý do');
      await press(t, 'Gửi yêu cầu');
      expect(why, findsOneWidget);
      expect(sent, isEmpty);
      expect(toast(), isEmpty);

      audience.add({'employeeId': 'e3', 'userId': 'tk-cuong', 'name': _cuong});
      await press(t, 'Gửi yêu cầu');
      expect(sent.single['userIds'], ['tk-cuong']);
      expect(dialog, findsNothing);
    });

    kpiTest('tài khoản đang khóa thì nói đúng lý do', (t) async {
      await tapOn(t, _dung, 'Yêu cầu giải trình');
      expect(inDialog(find.textContaining('$_dung không nhận được thông báo: tài khoản đang khóa')), findsOneWidget);
      await press(t, 'Gửi yêu cầu');
      expect(sent, isEmpty);
    });

    kpiTest('mở bảng lúc mất mạng: báo lý do, có mạng lại thì gửi được', (t) async {
      offline = true;
      await tapOn(t, _binh, 'Yêu cầu giải trình');
      expect(inDialog(find.textContaining('kết nối')), findsOneWidget);
      offline = false;
      await press(t, 'Gửi yêu cầu');
      expect(sent.single['userIds'], ['tk-binh']);
    });

    kpiTest('bấm đôi chỉ gửi một tin', (t) async {
      slow = Completer();
      await tapOn(t, _binh, 'Yêu cầu giải trình');
      final button = inDialog(find.byType(FilledButton));
      await t.tap(button);
      await t.tap(button);
      await settle(t, 2);
      await t.tap(button, warnIfMissed: false);
      slow!.complete();
      await settle(t);
      expect(sent, hasLength(1));
      expect(dialog, findsNothing);
    });

    kpiTest('rời bảng bằng nút quay lại lúc đang gửi mà hỏng thì vẫn được báo', (t) async {
      slow = Completer();
      replies = [null];
      await tapOn(t, _binh, 'Yêu cầu giải trình');
      await t.tap(inDialog(find.byType(FilledButton)));
      await settle(t, 2);
      await t.binding.handlePopRoute();
      await settle(t);
      expect(dialog, findsNothing);
      slow!.complete();
      await settle(t);
      expect(toast(), startsWith('Không gửi được cho $_binh · '));
    });

    for (final (what, data, said) in [
      ('tắt loại tin này', {'skipped': 1, 'delivered': 0}, '$_binh đang tắt loại thông báo này nên chỉ thấy khi mở mục Thông báo.'),
      ('chưa có điện thoại nhận tin', {'withApp': 0, 'withoutApp': 1, 'pushSent': false}, 'Chưa có điện thoại nào của $_binh nhận thông báo SBOX'),
      ('gói chưa bật đẩy tin', {'pushSent': false}, 'Gói dịch vụ chưa bật đẩy thông báo nên $_binh chỉ thấy khi mở app.'),
    ]) {
      kpiTest('$what: báo đã gửi nhưng điện thoại không kêu', (t) async {
        replies = [delivered(data)];
        await tapOn(t, _binh, 'Yêu cầu giải trình');
        await press(t, 'Gửi yêu cầu');
        expect(dialog, findsNothing);
        expect(toast(), startsWith('Đã gửi nhưng điện thoại không báo · $said'));
        expect(toast(), endsWith('Việc gấp thì gọi điện.'));
      });
    }
  });

  group('Lên lịch họp', () {
    Future<void> pickDate(WidgetTester t, DateTime day) async {
      await t.tap(inDialog(find.text('Ngày họp')));
      await settle(t);
      await t.tap(find.byIcon(Icons.edit_outlined));
      await settle(t);
      await t.enterText(find.descendant(of: find.byType(DatePickerDialog), matching: find.byType(TextField)), DateFormat('dd/MM/yyyy').format(day));
      await t.tap(find.descendant(of: find.byType(DatePickerDialog), matching: find.text('OK')));
      await settle(t);
    }

    Future<void> pickTime(WidgetTester t, String hour, String minute) async {
      await t.tap(inDialog(find.text('Giờ họp')));
      await settle(t);
      await t.tap(find.byIcon(Icons.keyboard_outlined));
      await settle(t);
      final fields = find.descendant(of: find.byType(TimePickerDialog), matching: find.byType(TextField));
      await t.enterText(fields.at(0), hour);
      await t.enterText(fields.at(1), minute);
      await t.tap(find.descendant(of: find.byType(TimePickerDialog), matching: find.text('OK')));
      await settle(t);
    }

    kpiTest('lời mời mang đúng ngày giờ đã chọn', (t) async {
      final day = DateTime.now().add(const Duration(days: 40));
      final date = DateFormat('dd/MM/yyyy').format(day);
      await tapOn(t, _binh, 'Lên lịch họp');
      await pickDate(t, day);
      await pickTime(t, '14', '30');
      expect(inDialog(find.textContaining(date)), findsOneWidget);
      expect(inDialog(find.text('14:30')), findsOneWidget);
      await t.enterText(inDialog(find.byType(TextField)), 'Phòng họp tầng 2');
      await press(t, 'Gửi lời mời');
      expect(sent.single['title'], 'Mời họp 14:30 ngày $date');
      expect(sent.single['body'],
          'Phòng họp tầng 2\nHọp về kết quả KPI Tháng 12/2026 lúc 14:30 ${DateFormat('EEEE', 'vi').format(day)}, $date.');
      expect(sent.single['userIds'], ['tk-binh']);
      expectOpensNotificationList(sent.single);
      expect(toast(), startsWith('Đã gửi lời mời họp · '));
    });

    kpiTest('giờ đã qua thì không gửi, chọn lại là gửi được', (t) async {
      await tapOn(t, _binh, 'Lên lịch họp');
      await pickDate(t, DateTime.now());
      await pickTime(t, '0', '00');
      await press(t, 'Gửi lời mời');
      expect(inDialog(find.text('Giờ họp đã qua. Chọn lại ngày giờ.')), findsOneWidget);
      expect(sent, isEmpty);
      await pickDate(t, DateTime.now().add(const Duration(days: 1)));
      await press(t, 'Gửi lời mời');
      expect(sent, hasLength(1));
      expect(dialog, findsNothing);
    });
  });

  group('Báo cáo', () {
    // Nhân viên báo cáo tiến độ việc được giao ở màn Công việc: bảng phải chỉ chỗ đó, không được nói app chưa có chỗ nộp.
    kpiTest('bảng chỉ chỗ nhân viên báo cáo việc được giao; yêu cầu phải có nội dung rồi mới gửi', (t) async {
      await tapOn(t, _binh, 'Báo cáo');
      expect(inDialog(find.text('Báo cáo công việc - $_binh')), findsOneWidget);
      expect(inDialog(find.text('Việc đã giao thì $_binh báo cáo tiến độ ở màn Công việc.')), findsOneWidget);
      expect(find.textContaining('Chưa có báo cáo nào'), findsNothing);
      expect(inDialog(find.textContaining('chưa có chỗ')), findsNothing);
      await press(t, 'Yêu cầu báo cáo');
      expect(inDialog(find.text('Ghi rõ nộp qua đâu và hạn nộp.')), findsOneWidget);
      expect(inDialog(find.textContaining('chưa có chỗ')), findsNothing);
      await press(t, 'Gửi yêu cầu');
      expect(inDialog(find.text('Chưa ghi cần báo cáo gì. Nhập nội dung rồi gửi.')), findsOneWidget);
      expect(sent, isEmpty);

      await t.enterText(inDialog(find.byType(TextField)).first, 'Doanh số tuần, nộp qua Zalo trước 17:00 thứ Sáu');
      await t.enterText(inDialog(find.byType(TextField)).last, 'Kèm danh sách khách mới');
      await press(t, 'Gửi yêu cầu');
      expect(sent.single['title'], 'Yêu cầu nộp báo cáo');
      expect(sent.single['body'], 'Doanh số tuần, nộp qua Zalo trước 17:00 thứ Sáu\nGhi chú: Kèm danh sách khách mới');
      expectOpensNotificationList(sent.single);
      expect(toast(), startsWith('Đã gửi yêu cầu báo cáo · '));
    });

    kpiTest('người không mở được màn Công việc thì không chỉ tới màn đó', (t) async {
      await tapOn(t, _binh, 'Báo cáo');
      expect(inDialog(find.textContaining('màn Công việc')), findsNothing);
      expect(inDialog(find.text('Bấm «Yêu cầu báo cáo» để nhắn $_binh nộp cho bạn qua Zalo, email hoặc bản giấy.')), findsOneWidget);
    }, seesTasks: false);
  });

  group('Quyền', () {
    kpiTest('quản lý chưa được gửi thông báo: nói rõ nhờ ai, bật ở đâu; vẫn gọi điện được', (t) async {
      for (final tip in ['Yêu cầu giải trình', 'Lên lịch họp', 'Báo cáo']) {
        await tapOn(t, _binh, tip);
        expect(dialog, findsNothing, reason: tip);
        expect(toast(), startsWith('Bạn chưa được gửi thông báo cho nhân viên · Nhờ chủ cửa hàng mở màn Phân quyền'), reason: tip);
        appNotification.clear();
      }
      await tapOn(t, _binh, 'Gọi điện');
      expect(dialog, findsOneWidget);
    }, canSend: false);

    for (final role in ['Employee', 'Accountant', 'Cashier']) {
      kpiTest('$role xem KPI không thấy bốn nút', (t) async {
        expect(find.text(_binh), findsWidgets);
        for (final tip in ['Gọi điện', 'Yêu cầu giải trình', 'Lên lịch họp', 'Báo cáo']) {
          expect(find.byTooltip(tip), findsNothing, reason: tip);
        }
      }, role: role);
    }
  });

  // Tên dài nhất hay gặp, máy nhỏ, chữ phóng 1,2: tên phải hiện đủ, nút gửi phải bấm được.
  for (final size in const [Size(360, 640), Size(740, 360)]) {
    kpiTest('${size.width.round()}×${size.height.round()}, chữ 1,2: bốn bảng không tràn', (t) async {
      for (final (tip, title, send) in [
        ('Gọi điện', 'Gọi điện cho $_binh', 'Gọi điện'),
        ('Yêu cầu giải trình', 'Yêu cầu giải trình', 'Gửi yêu cầu'),
        ('Lên lịch họp', 'Lên lịch họp', 'Gửi lời mời'),
        ('Báo cáo', 'Báo cáo công việc - $_binh', 'Yêu cầu báo cáo'),
      ]) {
        await tapOn(t, _binh, tip);
        expect(t.takeException(), isNull, reason: tip);
        expect(inDialog(find.text(title)).hitTestable(), findsOneWidget, reason: tip);
        expect(inDialog(find.widgetWithText(FilledButton, send)).hitTestable(), findsOneWidget, reason: tip);
        await t.binding.handlePopRoute();
        await settle(t);
        expect(dialog, findsNothing);
      }
    }, size: size, text: 1.2);
  }
}
