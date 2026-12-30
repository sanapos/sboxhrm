import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/attendance.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/screens/attendance/payroll_summary_tab.dart';
import 'package:zkteco_flutter_client/screens/business_trip_case_detail_screen.dart';
import 'package:zkteco_flutter_client/screens/hr_finance/hr_fin_common.dart';
import 'package:zkteco_flutter_client/screens/hr_finance/hr_finance_hub_screen.dart';
import 'package:zkteco_flutter_client/screens/kpi_screen.dart';
import 'package:zkteco_flutter_client/screens/mobile_attendance_approval_screen.dart';
import 'package:zkteco_flutter_client/screens/penalty_tickets_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_shipping_report_screen.dart';
import 'package:zkteco_flutter_client/widgets/api_action.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/page_top_actions.dart';

import 'fixtures/payroll_fixture.dart';
import 'guide_shots/guide_shot_kit.dart' show guideScrollTo;

/// 31/12/2026: hàm trong ApiService không ném lỗi mà trả `isSuccess: false`, nơi gọi bỏ qua nên bấm xong không thấy gì.
/// Người bấm phải biết việc chưa xong, vì sao, và chữ đã nhập còn nguyên để bấm lại.

/// Máy chủ giả: GET trả [reads] theo đuôi đường dẫn (null là 404); lệnh gửi lên thì ghi vào [sent] rồi hỏi [answer].
class _Server {
  _Server(this.reads);

  final Map<String, Object?> reads;
  final sent = <({String path, Map<String, dynamic> body})>[];

  /// Câu từ chối cho lệnh tới [path]; null là máy chủ nhận.
  String? Function(String path) answer = (_) => null;

  /// Dữ liệu trả về khi nhận lệnh.
  Object? accepted = const {};

  /// Giữ lệnh gửi lại chưa trả lời.
  Completer<void>? hold;
  bool offline = false;

  late final client = MockClient((req) async {
    final path = req.url.path;
    if (offline) throw http.ClientException('Connection refused');
    if (req.method == 'GET' || path.contains('seed')) {
      final at = reads.keys.where(path.endsWith);
      if (at.isNotEmpty && reads[at.first] == null) return _reply(const {}, 404);
      return _reply({'isSuccess': true, 'data': at.isEmpty ? const [] : reads[at.first]});
    }
    sent.add((path: path, body: req.body.isEmpty ? {} : jsonDecode(req.body) as Map<String, dynamic>));
    await hold?.future;
    final no = answer(path);
    return _reply(no == null ? {'isSuccess': true, 'data': accepted} : {'isSuccess': false, 'message': no}, no == null ? 200 : 400);
  });

  static http.Response _reply(Object body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code,
      headers: {'content-type': 'application/json; charset=utf-8'});
}

class _FullAccess extends PermissionProvider {
  @override
  bool canView(String? moduleCode) => true;
  @override
  bool canCreate(String? moduleCode) => true;
  @override
  bool canEdit(String? moduleCode) => true;
  @override
  bool canApprove(String? moduleCode) => true;
}

Future<void> _settle(WidgetTester t, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Thông báo đang hiện: (tiêu đề, nội dung).
List<(String, String)> get _shown =>
    [for (final n in NotificationOverlayManager().notifications) (n.title, n.message)];

/// Mở [screen] trên máy tính với máy chủ [server], chạy [act], rồi chờ thông báo tự tắt.
Future<void> _open(WidgetTester t, Widget screen, _Server server, Future<void> Function() act) async {
  SharedPreferences.setMockInitialValues({});
  NotificationOverlayManager().clear();
  t.view.physicalSize = const Size(1400, 1000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(
            create: (_) => AuthProvider()
              ..debugSetUser(User(id: 'u1', email: 'admin@comganam.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: 's1'))),
        ChangeNotifierProvider<PermissionProvider>(create: (_) => _FullAccess()),
      ],
      child: MaterialApp(localizationsDelegates: const [AppLocalizations.delegate], home: Scaffold(body: screen)),
    ));
    await _settle(t);
    await act();
    NotificationOverlayManager().clear();
    await t.pump(const Duration(seconds: 13)); // hẹn giờ của thông báo nổi
    expect(t.takeException(), isNull);
  }, () => server.client);
}

void main() {
  group('Tiền công tác', () {
    Map<String, Object?> trip(Map<String, Object?> advance) => {
          '/api/BusinessTripCases/categories': [
            {'id': 'c1', 'name': 'Tiền ăn', 'sortOrder': 0, 'requiresInvoice': false, 'isActive': true}
          ],
          '/api/BusinessTripCases/bt1': {
            'id': 'bt1', 'caseCode': 'CT-0007', 'title': 'Đi Đà Lạt', 'status': 1, 'employeeName': 'Lê Văn Minh',
            'tripFromDate': '2026-11-04T00:00:00', 'tripToDate': '2026-11-06T00:00:00',
            'advanceAmount': 3000000, 'settledAmount': 0, 'balanceAmount': 0,
            'advance': {'id': 'ad1', 'amount': 3000000, 'isPaid': false, ...advance},
          },
        };
    const screen = BusinessTripCaseDetailScreen(caseId: 'bt1');
    Finder button(String label) =>
        find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()).first;
    Future<void> press(WidgetTester t, String label) async {
      await t.ensureVisible(button(label));
      await t.pump();
      await t.tap(button(label));
      await _settle(t);
    }

    testWidgets('«Duyệt ứng» bị từ chối thì hiện lý do của máy chủ', (t) async {
      final server = _Server(trip({'status': 0}))..answer = (_) => 'Phiếu ứng đã được xử lý';
      await _open(t, screen, server, () async {
        await press(t, 'Duyệt ứng');
        expect(server.sent.single.path, endsWith('/bt1/advance/approve'));
        expect(_shown, [('Không duyệt được phiếu ứng', 'Phiếu ứng đã được xử lý')]);
      });
    });

    testWidgets('«Chi ứng ngay»: bấm đôi, bấm lại lúc đang gửi vẫn chỉ một lệnh chi', (t) async {
      final server = _Server(trip({'status': 1}));
      await _open(t, screen, server, () async {
        final pay = button('Chi ứng ngay');
        await t.ensureVisible(pay);
        await t.pump();
        await t.tap(pay);
        await t.tap(pay);
        await _settle(t);
        server.hold = Completer();
        await t.tap(find.text('Tiền mặt'));
        await _settle(t);
        expect(find.text('Chọn hình thức chi / thu'), findsNothing, reason: 'chỉ một bảng chọn hình thức chi');
        expect(t.widget<ButtonStyleButton>(pay).onPressed, isNull, reason: 'đang gửi thì khóa nút');
        await t.tap(pay, warnIfMissed: false);
        await _settle(t);
        server.hold!.complete();
        await _settle(t);
        expect(server.sent.single.path, endsWith('/bt1/advance/pay'));
        expect(server.sent.single.body, {'paymentMethod': 'Cash'});
        expect(_shown, [('Đã chi tiền ứng', 'Phiếu chi nằm trong Thu chi')]);
        expect(t.widget<ButtonStyleButton>(pay).onPressed, isNotNull);
      });
    });

    testWidgets('«Chi ứng ngay» mất mạng hay bị từ chối đều báo chưa chi', (t) async {
      final server = _Server(trip({'status': 1}))..answer = (_) => 'Chỉ chi ứng đã duyệt';
      await _open(t, screen, server, () async {
        await press(t, 'Chi ứng ngay');
        await t.tap(find.text('Chuyển khoản'));
        await _settle(t);
        expect(_shown, [('Chưa chi được tiền ứng', 'Chỉ chi ứng đã duyệt')]);

        await press(t, 'Chi ứng ngay');
        server.offline = true;
        await t.tap(find.text('Chuyển khoản'));
        await _settle(t);
        expect(_shown.single.$1, 'Chưa chi được tiền ứng');
        expect(_shown.single.$2, isNot(contains('Exception')));
      });
    });

    testWidgets('«Từ chối ứng» hỏi lý do; máy chủ chưa nhận thì hộp còn mở, chữ còn nguyên', (t) async {
      final server = _Server(trip({'status': 0}))..answer = (_) => 'Phiếu ứng đã được xử lý';
      await _open(t, screen, server, () async {
        await press(t, 'Từ chối ứng');
        final dialog = find.byType(AlertDialog);
        final field = find.descendant(of: dialog, matching: find.byType(TextField));
        final send = find.descendant(of: dialog, matching: find.byType(FilledButton));
        await t.tap(send);
        await _settle(t);
        expect(server.sent, isEmpty);
        expect(_shown, [('Thiếu lý do', 'Nhập lý do từ chối')]);

        await t.enterText(field, 'Đã ứng đủ cho chuyến trước');
        await t.tap(send);
        await _settle(t);
        expect(_shown, [('Không từ chối được phiếu ứng', 'Phiếu ứng đã được xử lý')]);
        expect(t.widget<TextField>(field).controller!.text, 'Đã ứng đủ cho chuyến trước');

        server.answer = (_) => null;
        await t.tap(send);
        await _settle(t);
        expect(dialog, findsNothing);
        expect(server.sent.last.body, {'isApproved': false, 'rejectionReason': 'Đã ứng đủ cho chuyến trước'});
      });
    });

    testWidgets('Duyệt nhiều cấp: xong một cấp thì nói còn chờ cấp sau', (t) async {
      final server = _Server(trip({'status': 0}))..accepted = {'advance': {'status': 0}};
      await _open(t, screen, server, () async {
        await press(t, 'Duyệt ứng');
        expect(_shown, [('Đã duyệt cấp này', 'Phiếu đang chờ cấp tiếp theo duyệt')]);
      });
    });
  });

  group('KPI', () {
    Map<String, Object?> target(int i, String name) => {
          'id': 't$i', 'employeeId': 'e$i', 'employeeName': name, 'employeeCode': 'NV00$i', 'criteriaType': 0,
          'targetValue': 100000000, 'actualValue': 64000000, 'completionRate': 64, 'completionSalary': 2000000,
        };
    _Server server() => _Server({
          '/api/kpi/gsheet-config/credentials-status': {'configured': false},
          '/api/kpi/periods': [
            {'id': 'p1', 'name': 'Tháng 12/2026', 'status': 0, 'periodStart': '2026-12-01T00:00:00', 'periodEnd': '2026-12-31T00:00:00'},
          ],
          '/api/kpi/dashboard': {'totalEmployees': 2, 'averageCompletion': 64, 'aboveTarget': 0, 'belowTarget': 2},
          '/api/kpi/employee-targets': [target(1, 'Nguyễn Văn An'), target(2, 'Trần Thị Bình')],
        });
    // Nút nằm trên thanh đầu trang của khung app, màn chỉ đăng ký.
    Future<void> action(WidgetTester t, String label) async {
      PageTopActions.instance.actions.whereType<HrmTopBarAction>().firstWhere((a) => a.label == label).onPressed!();
      await _settle(t);
    }

    const refused = 'Kỳ KPI đã khóa / đã tính lương — chuyển kỳ về «Mở» nếu cần sửa chỉ tiêu hoặc số thực tế';

    testWidgets('«Cập nhật doanh số»: bị từ chối thì bảng còn mở, số đã gõ còn nguyên, bấm đôi chỉ một lệnh', (t) async {
      final s = server()..answer = (_) => refused;
      await _open(t, const KpiScreen(), s, () async {
        await t.tap(find.descendant(of: find.byType(TabBar), matching: find.text('Chỉ tiêu')).first);
        await _settle(t);
        await action(t, 'Cập nhật doanh số');
        final actual = find.widgetWithText(TextField, 'Thực tế').first;
        final save = find.descendant(of: find.byType(Dialog), matching: find.byType(FilledButton));
        await t.enterText(actual, '172000000');
        await t.tap(save);
        await _settle(t);
        expect(_shown, [('Không cập nhật được doanh số', refused)]);
        expect(t.widget<TextField>(actual).controller!.text, '172.000.000');

        s.sent.clear();
        s
          ..answer = ((_) => null)
          ..hold = Completer();
        await t.tap(save);
        await t.tap(save);
        await _settle(t);
        await t.tap(save);
        await _settle(t);
        s.hold!.complete();
        await _settle(t);
        expect(s.sent, hasLength(1));
        expect((s.sent.single.body['targets'] as List).first['actualValue'], 172000000);
        expect(find.byType(Dialog), findsNothing, reason: 'máy chủ đã lưu thì bảng đóng');
      });
    });

    testWidgets('«Tạo chu kỳ» của năm khác: gõ năm ra đúng năm, bị từ chối thì bảng còn mở, bấm đôi chỉ một lệnh', (t) async {
      final s = _Server(const {})..answer = (_) => 'Đến ngày phải sau hoặc bằng Từ ngày';
      await _open(t, const KpiScreen(), s, () async {
        await t.tap(find.text('Tạo chu kỳ'));
        await _settle(t);
        final year = find.widgetWithText(TextField, 'Năm');
        final month = find.widgetWithText(TextField, 'Tháng');
        final save = find.descendant(of: find.byType(Dialog), matching: find.byType(FilledButton));
        String typed(Finder f) => t.widget<TextField>(f).controller!.text;

        // Năm nào gõ được thì bảng chọn ngày cũng phải mở được ở năm đó.
        await t.enterText(year, '2035');
        await _settle(t);
        await t.tap(find.textContaining('Từ: '));
        await _settle(t);
        expect(find.byType(DatePickerDialog), findsOneWidget);
        Navigator.of(t.element(find.byType(DatePickerDialog))).pop();
        await _settle(t);

        await t.enterText(year, '2027');
        await t.enterText(month, '2');
        await _settle(t);
        expect((typed(year), typed(month)), ('2027', '2'));
        expect(find.text('Từ: 01/02/2027'), findsOneWidget);
        expect(find.text('Đến: 28/02/2027'), findsOneWidget);
        await t.tap(save);
        await _settle(t);
        expect(_shown, [('Không tạo được chu kỳ KPI', 'Đến ngày phải sau hoặc bằng Từ ngày')]);
        expect(typed(year), '2027');

        s.sent.clear();
        s
          ..answer = ((_) => null)
          ..hold = Completer();
        await t.tap(save);
        await t.tap(save);
        await _settle(t);
        await t.tap(save);
        await _settle(t);
        s.hold!.complete();
        await _settle(t);
        final sent = s.sent.single.body;
        expect((sent['name'], sent['year'], sent['month']), ('Tháng 2/2027', 2027, 2));
        expect((sent['periodStart'], sent['periodEnd']), ('2027-02-01T00:00:00.000', '2027-02-28T00:00:00.000'));
        expect(find.byType(Dialog), findsNothing, reason: 'máy chủ đã tạo thì bảng đóng');
      });
    });

    testWidgets('«Khóa chu kỳ» bị từ chối thì hiện lý do', (t) async {
      final s = server()..answer = (_) => 'Không tìm thấy kỳ đánh giá';
      await _open(t, const KpiScreen(), s, () async {
        await action(t, 'Khóa chu kỳ');
        expect(s.sent.single.path, endsWith('/periods/p1/status'));
        expect(_shown, [('Không khóa được chu kỳ KPI', 'Không tìm thấy kỳ đánh giá')]);
      });
    });

    testWidgets('«Ghi chỉ tiêu lên Sheet» còn sót người: liệt kê đủ từng mã, đọc xong mới đóng', (t) async {
      final missing = [for (var i = 10; i < 22; i++) "Không tìm thấy chỉ tiêu cho mã NV 'NV0$i'"];
      final s = server()..accepted = {'writtenCount': 2, 'totalRows': 14, 'errors': missing};
      await _open(t, const KpiScreen(), s, () async {
        await t.tap(find.descendant(of: find.byType(TabBar), matching: find.text('Thiết lập')).first);
        await _settle(t);
        await guideScrollTo(t, find.text('Google Sheet'));
        await t.tap(find.text('Google Sheet'));
        await _settle(t);
        await guideScrollTo(t, find.text('Ghi chỉ tiêu lên Sheet'));
        await t.tap(find.text('Ghi chỉ tiêu lên Sheet'));
        await _settle(t);
        expect(find.text('Chưa ghi đủ chỉ tiêu ra Google Sheet'), findsOneWidget);
        for (final m in missing) {
          expect(find.text(m), findsOneWidget);
        }
        expect(_shown, isEmpty, reason: 'không báo «Thành công» khi còn người chưa ghi');
        await t.tap(find.text('Đóng'));
        await _settle(t);
      });
    });
  });

  testWidgets('Duyệt phiếu phạt rồi rời màn: phiếu hỏng vẫn được báo', (t) async {
    final server = _Server({
      '/api/PenaltyTickets': {
        'items': [
          for (final id in ['1', '2'])
            {'id': id, 'ticketCode': 'PP-$id', 'employeeName': 'Nguyễn Văn An', 'type': 'Late', 'status': 'Pending',
             'amount': 50000, 'violationDate': '2026-12-05T00:00:00', 'createdAt': '2026-12-05T09:00:00'},
        ],
        'totalCount': 2,
      },
      '/api/PenaltyTickets/stats': const {},
    })..answer = (path) => path.contains('/2/') ? 'Chỉ có thể duyệt phiếu phạt đang chờ duyệt' : null;
    await _open(t, const PenaltyTicketsScreen(), server, () async {
      for (var i = 0; i < 2; i++) {
        await t.tap(find.byIcon(Icons.check_box_outline_blank).first);
        await _settle(t);
      }
      await t.tap(find.text('Duyệt 2').first);
      await _settle(t);
      server.hold = Completer();
      await t.tap(find.text('Duyệt 2').last);
      await _settle(t);
      unawaited(Navigator.of(t.element(find.byType(PenaltyTicketsScreen)))
          .pushReplacement(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('màn khác')))));
      await _settle(t);
      expect(find.byType(PenaltyTicketsScreen), findsNothing);
      server.hold!.complete();
      await _settle(t);
      expect(server.sent, hasLength(2));
      expect(_shown, [('Mới duyệt được 1/2 phiếu', 'Chỉ có thể duyệt phiếu phạt đang chờ duyệt')]);
    });
  });

  final phonePunches = {
    '/mobile-attendance/pending': [
      for (final (id, name) in [('1', 'Nguyễn Văn An'), ('2', 'Trần Thị Bình'), ('3', 'Lê Văn Cường')])
        {'id': id, 'odooEmployeeId': 'NV00$id', 'employeeName': name, 'punchTime': '2026-12-30T01:00:00Z', 'punchType': 0,
         'status': 'pending'},
    ],
  };

  for (final (all, verb) in const [('Duyệt tất cả', 'duyệt'), ('Từ chối tất cả', 'từ chối')]) {
    testWidgets('Đang lọc mà bấm «$all»: chỉ các yêu cầu đang hiện, nói rõ còn mấy yêu cầu bị ẩn', (t) async {
      final server = _Server(phonePunches);
      await _open(t, const MobileAttendanceApprovalScreen(), server, () async {
        await t.enterText(find.byType(TextField).first, 'Bình');
        await _settle(t);
        expect(find.text('1 yêu cầu chờ duyệt'), findsOneWidget);
        final button = find.text(all);
        await t.tap(button);
        await t.tap(button);
        await _settle(t);
        expect(find.byType(AlertDialog), findsOneWidget, reason: 'bấm đôi chỉ mở một hộp hỏi');
        expect(find.textContaining('$verb tất cả 1 yêu cầu'), findsOneWidget);
        expect(find.text('Bộ lọc đang ẩn 2 yêu cầu khác, các yêu cầu đó vẫn chờ duyệt.'), findsOneWidget);
        await t.tap(button.last);
        await _settle(t);
        expect(server.sent.single.path, endsWith('/approve/2'));
        expect(server.sent.single.body['approved'], all == 'Duyệt tất cả');
      });
    });
  }

  testWidgets('Duyệt chấm công điện thoại, rớt mạng giữa chừng: báo số đã xong, yêu cầu còn lại vẫn ở danh sách', (t) async {
    final server = _Server(phonePunches);
    server.answer = (_) {
      server.offline = true;
      return null;
    };
    await _open(t, const MobileAttendanceApprovalScreen(), server, () async {
      expect(find.text('3 yêu cầu chờ duyệt'), findsOneWidget);
      await t.tap(find.text('Duyệt tất cả'));
      await _settle(t);
      expect(find.textContaining('Bộ lọc đang ẩn'), findsNothing);
      await t.tap(find.text('Duyệt tất cả').last);
      await _settle(t);
      expect(server.sent, hasLength(1));
      expect(_shown.single.$1, 'Mới duyệt được 1/3 yêu cầu');
      expect(find.text('2 yêu cầu chờ duyệt'), findsOneWidget);
    });
  });

  testWidgets('Duyệt hàng loạt: nói mới xong mấy phiếu, vì sao, phiếu còn lại vẫn đang chọn', (t) async {
    Map<String, Object?> item(String id, String name) => {
          'kind': 'ticket', 'id': id, 'employeeId': 'e$id', 'employeeName': name, 'employeeCode': 'NV$id', 'title': 'Đi trễ',
          'amount': 50000, 'direction': 'out', 'status': 'Pending', 'date': '2026-12-05T09:00:00', 'action': 'approve',
          'settlement': 'salary', 'evidence': const [], 'disputeStatus': 0,
        };
    final server = _Server({
      '/hr-finance/inbox': [item('1', 'Nguyễn Văn An'), item('2', 'Trần Thị Bình'), item('3', 'Lê Văn Cường')],
    })..answer = (path) => path.contains('/2/') ? 'Chỉ có thể duyệt phiếu phạt đang chờ duyệt' : null;
    await _open(
        t,
        const HrFinanceHubScreen(
            debugViewer: HrFinViewer(isManager: true, employeeId: 'e0'), initialTab: HrFinTab.inbox), server, () async {
      await t.tap(find.text('Chọn tất cả thưởng/phạt'));
      await _settle(t);
      await t.tap(find.text('Duyệt 3 phiếu').first);
      await _settle(t);
      await t.tap(find.text('Duyệt tất cả'));
      await _settle(t);
      expect(server.sent, hasLength(3));
      expect(_shown, [('Mới duyệt được 2/3 phiếu', 'Chỉ có thể duyệt phiếu phạt đang chờ duyệt')]);
      expect(find.text('Duyệt 1 phiếu'), findsOneWidget);

      // Mất mạng: không bắt chờ từng phiếu, danh sách và phiếu đang chọn còn nguyên.
      server.offline = true;
      await t.tap(find.text('Duyệt 1 phiếu'));
      await _settle(t);
      await t.tap(find.text('Duyệt tất cả'));
      await _settle(t);
      expect(_shown.single.$1, 'Chưa duyệt được phiếu nào');
      expect(find.text('Duyệt 1 phiếu'), findsOneWidget);
    });
  });

  group('Máy chủ nhận nhưng còn dòng hỏng', () {
    for (final (missing, next) in const [
      ('2 NV chưa có bảng lương — bỏ qua: Lê Văn Cường, Phạm Thị Dung',
        'Vào «Thiết lập lương» gán bảng lương cho người còn thiếu, rồi chốt lại kỳ này.'),
      ('Lê Văn Cường: máy chủ chưa chốt xong phiếu lương. Mở lại bảng lương xem rồi chốt lại.',
        'Chốt lại kỳ này cho người còn thiếu.'),
    ]) {
      testWidgets('Chốt lương, $missing: nói mới chốt được mấy người và làm gì tiếp', (t) async {
        const overpaid = 'Trần Thị Bình: đã trả 5.000.000đ, thực lĩnh mới 4.500.000đ — trả thừa 500.000đ, lập phiếu thu hoàn trong Thu chi.';
        final server = _Server({
          ...payrollFixtureResponses(),
          '/api/payroll/summary': null,
          '/api/employees': {'items': payrollFixtureEmployees, 'totalCount': payrollFixtureEmployees.length},
        })..accepted = {'created': 1, 'updated': 0, 'skipped': 0, 'errors': [missing], 'warnings': [overpaid], 'payslipIds': ['p1']};
        final screen = PayrollSummaryTab(
          attendances: [for (final a in payrollFixtureAttendanceJson()) Attendance.fromJson(a)],
          devices: const [],
          fromDate: DateTime(2026, 8, 1),
          toDate: DateTime(2026, 8, 31),
        );
        await _open(t, screen, server, () async {
          await guideScrollTo(t, find.text('Chốt lương')); // nút nằm dưới biểu đồ, danh sách dựng dần
          await t.tap(find.text('Chốt lương'));
          await _settle(t);
          await t.tap(find.textContaining('Chốt tất cả ('));
          await _settle(t);
          await t.tap(find.text('Chốt lương').last);
          await _settle(t);
          final asked = server.sent.singleWhere((r) => r.path.endsWith('/payroll/finalize')).body['employeeIds'] as List;
          expect(find.text('Mới chốt được lương cho 1/${asked.length} nhân viên'), findsOneWidget);
          expect(find.text(missing), findsOneWidget);
          expect(find.text(overpaid), findsOneWidget);
          expect(find.text(next), findsOneWidget);
          expect(_shown, isEmpty, reason: 'không báo «Thành công» khi còn người chưa chốt');
          await t.tap(find.text('Đóng'));
          await _settle(t);
          expect(find.text('Đã chốt 1 phiếu lương'), findsOneWidget); // vẫn hỏi trả lương cho người đã chốt
          await t.tap(find.text('Để sau'));
          await _settle(t);
        });
      });
    }

    testWidgets('Đối soát COD: đơn chưa giao thì nói đơn nào, không báo «Đã đối soát»', (t) async {
      final server = _Server({
        '/shipping/report': {
          'total': const {}, 'byCarrier': const [],
          'cod': [
            for (final i in [1, 2])
              {'orderId': 'o$i', 'orderNo': 'HD00$i', 'customerName': 'An', 'carrierName': 'GHN', 'codAmount': 250000},
          ],
        },
      })..accepted = {'updated': 1, 'errors': ['HD002: đơn chưa giao thành công — chưa có tiền COD để đối soát']};
      await _open(t, const PosShippingReportScreen(), server, () async {
        await t.tap(find.textContaining('Đối soát COD').first);
        await _settle(t);
        for (final box in [0, 1]) {
          await t.tap(find.byType(Checkbox).at(box));
          await t.pump();
        }
        await t.tap(find.text('Đã đối soát (2)'));
        await _settle(t);
        expect(find.text('Mới đối soát được 1/2 đơn'), findsOneWidget);
        expect(find.text('HD002: đơn chưa giao thành công — chưa có tiền COD để đối soát'), findsOneWidget);
        expect(_shown, isEmpty);
        await t.tap(find.text('Đóng'));
        await _settle(t);
      });
    });

    testWidgets('Đã sang màn khác thì báo bằng thẻ, dòng trùng chỉ nói một lần', (t) async {
      await showNotAllDone(null, title: 'Mới nhập được 3/5 dòng', reasons: [
        "Không tìm thấy NV 'NV009'", "Không tìm thấy NV 'NV009'",
      ], next: 'Sửa các dòng này rồi nhập lại.');
      expect(_shown, [('Mới nhập được 3/5 dòng', "Sửa các dòng này rồi nhập lại. Không tìm thấy NV 'NV009'")]);
      NotificationOverlayManager().clear();
      await t.pump(const Duration(seconds: 13));
    });

    test('Lý do từng dòng của máy chủ có đủ bản dịch', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      addTearDown(() => trUseLanguage('vi'));
      const lines = [
        "Không tìm thấy SP 'SP01'",
        "Không tìm thấy chỉ tiêu cho mã NV 'NV009'",
        "NV 'NV009' tháng 12/2026 đã chốt lương — bỏ qua",
        "[Tháng 12] Không tìm thấy NV 'NV009'",
        "[Tháng 12] Không tìm thấy SP 'SP01'",
        "[Tháng 12] NV 'NV009' đã chốt lương tháng 12/2026 — bỏ qua",
        'NV009: không tìm thấy nhân viên',
        'NV009: không có quyền',
        'SN-01: không có trong sổ',
        'SN-01: mã thẻ E200 đã gắn cho máy khác',
        'HD002: đơn chưa giao thành công — chưa có tiền COD để đối soát',
        'NV NV009: thiếu bảng lương',
        '2 NV chưa có bảng lương — bỏ qua: An, Bình',
        'An: đã trả 5.000.000đ, thực lĩnh mới 5.500.000đ — tạo phiếu chi bổ sung 500.000đ.',
        '«Áo thun» có biến thể (size / màu…) — quét / chọn đúng biến thể để kiểm',
      ];
      final left = RegExp(r'không|tìm thấy|bỏ qua|chốt lương|bảng lương|đã trả|biến thể|mã thẻ|chưa', caseSensitive: false);
      for (final lang in ['en', 'ko', 'ja', 'zh']) {
        await trUseLanguage(lang);
        for (final l in lines) {
          expect(tr(l), isNot(contains(left)), reason: '$lang: $l');
        }
      }
    });
  });

  group('Hàm dùng chung', () {
    Future<BuildContext> host(WidgetTester t) async {
      NotificationOverlayManager().clear();
      await t.pumpWidget(const MaterialApp(home: Scaffold(body: _Host())));
      return t.element(find.byType(_Host));
    }

    testWidgets('Ảnh hỏng thì gửi lại đúng ảnh đó, không gửi lại ảnh đã lên', (t) async {
      await host(t);
      final tried = <int>[];
      var broken = true;
      final done = sendPhotos(t.state(find.byType(_Host)), [1, 2, 3], (i) async {
        tried.add(i);
        return i == 2 && broken ? {'isSuccess': false, 'message': 'File quá lớn (tối đa 5MB).'} : {'isSuccess': true};
      }, missing: (left) => 'Đã lưu tài sản, còn $left ảnh chưa tải lên');
      await _settle(t);
      expect(tried, [1, 2, 3]);
      expect(find.text('Đã lưu tài sản, còn 1 ảnh chưa tải lên'), findsOneWidget);
      expect(find.text('File quá lớn (tối đa 5MB).'), findsOneWidget);
      broken = false;
      await t.tap(find.text('Gửi lại ảnh'));
      await _settle(t);
      await done;
      expect(tried, [1, 2, 3, 2]);
    });

    testWidgets('Mất mạng thì không thử các ảnh sau; «Để sau» thì thôi hỏi', (t) async {
      await host(t);
      final tried = <int>[];
      final done = sendPhotos(t.state(find.byType(_Host)), [1, 2, 3], (i) async {
        tried.add(i);
        return {'isSuccess': false, 'message': 'Mất kết nối', 'errorKind': 'network'};
      }, missing: (left) => 'Đã lưu tài sản, còn $left ảnh chưa tải lên');
      await _settle(t);
      expect(tried, [1]);
      expect(find.text('Đã lưu tài sản, còn 3 ảnh chưa tải lên'), findsOneWidget);
      await t.tap(find.text('Để sau'));
      await _settle(t);
      await done;
      expect(tried, [1]);
    });

    testWidgets('Đóng bảng lúc đang gửi: xong việc không đóng nhầm màn bên dưới', (t) async {
      final page = await host(t);
      final sending = Completer<Map<String, dynamic>>();
      late BuildContext sheet;
      unawaited(showDialog<void>(context: page, builder: (c) {
        sheet = c;
        return const AlertDialog(content: Text('bảng nhập'));
      }));
      await _settle(t);
      final done = closeWhenDone(sheet, sending.future, failed: 'Không lưu được');
      Navigator.pop(sheet);
      await _settle(t);
      sending.complete({'isSuccess': true});
      expect(await done, isTrue);
      await _settle(t);
      expect(find.byType(_Host), findsOneWidget);
    });

    testWidgets('Máy chủ không nói lý do thì chỉ việc cần làm', (t) async {
      NotificationOverlayManager().clear();
      expect(apiDone({'isSuccess': false, 'message': ' '}, failed: 'Không xóa được món'), isFalse);
      expect(_shown, [('Không xóa được món', 'Kiểm tra kết nối rồi thử lại.')]);
      NotificationOverlayManager().clear();
      await t.pump(const Duration(seconds: 13));
    });

    testWidgets('Lý do của máy chủ và câu của app không dính vào nhau trên thẻ', (t) async {
      const next = 'Mở Phiếu phạt để duyệt lại.';
      for (final (said, shown) in const [
        ('Phiếu phạt không tồn tại\n$next', 'Phiếu phạt không tồn tại · $next'),
        ('Kiểm tra kết nối rồi thử lại.\n$next', 'Kiểm tra kết nối rồi thử lại. $next'),
        ("Không tìm thấy NV 'NV009'\nKhông tìm thấy NV 'NV010'\n", "Không tìm thấy NV 'NV009' · Không tìm thấy NV 'NV010'"),
        ('Kiểm tra lại\n• Dây mạng\n• Nguồn', 'Kiểm tra lại • Dây mạng • Nguồn'),
      ]) {
        appNotification.showWarning(title: 'Đã tạo phiếu phạt, chưa duyệt được', message: said);
        expect(_shown.single.$2, shown);
      }
      NotificationOverlayManager().clear();
      await t.pump(const Duration(seconds: 13));
    });

    test('Lý do của máy chủ kèm câu của app: cả hai dòng đều được dịch', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      addTearDown(() => trUseLanguage('vi'));
      const refused = 'Chỉ có thể duyệt phiếu phạt đang chờ duyệt';
      for (final (lang, next) in const [
        ('en', 'Open Penalty tickets to approve it.'),
        ('ko', '벌금 전표를 열어 다시 승인하세요.'),
        ('ja', '罰金伝票を開いて、もう一度承認してください。'),
        ('zh', '请打开“罚款单”重新审批。'),
      ]) {
        await trUseLanguage(lang);
        expect(tr(refused), isNot(refused), reason: lang);
        expect(tr('$refused\nMở Phiếu phạt để duyệt lại.'), '${tr(refused)}\n$next', reason: lang);
      }
    });
  });
}

class _Host extends StatefulWidget {
  const _Host();
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  @override
  Widget build(BuildContext context) => const Text('màn bên dưới');
}
