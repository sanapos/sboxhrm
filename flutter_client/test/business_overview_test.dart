import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/overview/business_overview_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_kiot_time_range.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_ui.dart';

/// Tổng quan HRM / POS / HRM+POS với dữ liệu giả, khổ máy tính và điện thoại.
/// Đặt SBOX_SHOT_DIR để lưu ảnh PNG duyệt giao diện.
Future<void> _loadFonts() async {
  final fl = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    final bytes = File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync();
    fl.addFont(Future.value(ByteData.view(bytes.buffer)));
  }
  await fl.load();
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final icons = File('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      final il = FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)));
      await il.load();
    }
  }
}

http.Response _json(Object body) =>
    http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});

final _today = DateTime(2026, 9, 27);
String _d(int back) => _today.subtract(Duration(days: back)).toIso8601String();

Map<String, dynamic> _sales({double scale = 1}) => {
      'totalRevenue': 48250000 * scale,
      'totalProfit': 17900000 * scale,
      'totalPaid': 47100000 * scale,
      'orderCount': (186 * scale).round(),
      'byPayment': [
        {'paymentMethod': 'Tiền mặt', 'total': 21500000 * scale, 'count': 90},
        {'paymentMethod': 'Chuyển khoản', 'total': 17800000 * scale, 'count': 60},
        {'paymentMethod': 'Thẻ', 'total': 5200000 * scale, 'count': 20},
        {'paymentMethod': 'Ví điện tử', 'total': 2600000 * scale, 'count': 16},
      ],
      'profitByDay': [
        for (var i = 6; i >= 0; i--)
          {
            'date': _d(i),
            'revenue': (5200000 + (i * 917000) % 3100000) * scale,
            'profit': (1900000 + (i * 431000) % 1200000) * scale,
            'cogs': 0,
            'count': 20 + i,
          },
      ],
      'topProducts': [
        {'productName': 'Cà phê sữa đá', 'qty': 412, 'revenue': 11536000},
        {'productName': 'Trà đào cam sả', 'qty': 268, 'revenue': 9380000},
        {'productName': 'Bạc xỉu', 'qty': 190, 'revenue': 5890000},
        {'productName': 'Bánh mì thịt nướng', 'qty': 150, 'revenue': 4200000},
        {'productName': 'Nước ép cam', 'qty': 88, 'revenue': 3080000},
      ],
      'topEmployees': [
        {'soldBy': 'Nguyễn Thị Lan', 'revenue': 18400000, 'orderCount': 71},
        {'soldBy': 'Trần Văn Minh', 'revenue': 15250000, 'orderCount': 58},
        {'soldBy': 'Lê Hoàng Anh', 'revenue': 9800000, 'orderCount': 39},
        {'soldBy': 'Phạm Thu Hà', 'revenue': 4800000, 'orderCount': 18},
      ],
    };

const _people = [
  {'fullName': 'Nguyễn Thị Lan', 'department': 'Thu ngân', 'status': 'Present', 'checkIn': '06:52', 'lateMinutes': 0},
  {'fullName': 'Vũ Quốc Bảo', 'department': 'Phục vụ', 'status': 'Late', 'checkIn': '07:07', 'lateMinutes': 7},
  {'fullName': 'Trần Văn Minh', 'department': 'Pha chế', 'status': 'Late', 'checkIn': '07:25', 'lateMinutes': 25},
  {'fullName': 'Hoàng Gia Huy', 'department': 'Phục vụ', 'status': 'Absent', 'lateMinutes': 0},
  {'fullName': 'Phạm Thu Hà', 'department': 'Thu ngân', 'status': 'Not Yet', 'lateMinutes': 0},
];

final _trends = [
  for (var i = 6; i >= 0; i--)
    {
      'date': _d(i).split('T').first, 'onTime': 16 + (i * 3) % 5, 'late': 2 + i % 3, 'absent': i % 2 + 1, 'present': 20,
      'onLeave': 1, 'notYet': i == 0 ? 6 : 0, 'total': 28, 'headcount': 30, 'offDuty': 2, 'isHoliday': false,
      'employees': _people, 'storeHasShifts': true, 'noShiftEmployeeCount': 0,
    },
];

final _todos = [
  {'key': 'leave', 'group': 'hrm', 'label': 'Đơn nghỉ phép chờ duyệt', 'count': 3, 'severity': 'warning'},
  {'key': 'mobileAttendance', 'group': 'hrm', 'label': 'Chấm công mobile chờ duyệt', 'count': 5, 'severity': 'warning'},
  {'key': 'correction', 'group': 'hrm', 'label': 'Yêu cầu sửa công chờ duyệt', 'count': 0, 'severity': 'warning'},
  {'key': 'advance', 'group': 'hrm', 'label': 'Ứng lương chờ duyệt', 'count': 1, 'severity': 'warning'},
  {'key': 'outOfStock', 'group': 'pos', 'label': 'Hàng đã hết', 'count': 2, 'severity': 'danger'},
  {'key': 'lowStock', 'group': 'pos', 'label': 'Hàng dưới tồn tối thiểu', 'count': 7, 'severity': 'warning'},
  {'key': 'onlinePending', 'group': 'pos', 'label': 'Đơn online chờ xác nhận', 'count': 2, 'severity': 'danger'},
  {'key': 'codPending', 'group': 'pos', 'label': 'Đơn COD chưa đối soát', 'count': 4, 'severity': 'info'},
];

Map<String, dynamic> _overview() => {
      'businessDate': '2026-09-27', 'dayStartHour': 4, 'sameTime': true,
      'current': {..._sales(), 'unpaid': 1150000, 'unpaidCount': 3, 'refundPaid': 0},
      'previous': _sales(scale: 0.86),
      'days': _sales()['profitByDay'],
    };

/// Giả lỗi: 'down' = máy chủ lỗi 500, 'old' = máy chủ cũ chưa có API gọn, null = bình thường.
String? _mode;
final _calls = <String>[];

final _client = MockClient((req) async {
  final p = req.url.path;
  _calls.add('${p.split('/').skip(2).join('/')}?${req.url.query}');
  if (_mode == 'denied' && RegExp(r'/overview/(todos|highlights)|attendance-trends|stock/summary').hasMatch(p)) {
    return http.Response.bytes(utf8.encode('{"isSuccess":false,"message":"Bạn không có quyền thực hiện thao tác này."}'), 403, headers: {'content-type': 'application/json; charset=utf-8'});
  }
  if (_mode == 'down') return http.Response('{"isSuccess":false,"message":"May chu ban"}', 500, headers: {'content-type': 'application/json'});
  if (p.endsWith('/sales/overview')) return _mode == 'old' ? http.Response('', 404) : _json({'isSuccess': true, 'data': _overview()});
  if (p.endsWith('/api/overview/todos')) return _json({'isSuccess': true, 'data': _todos});
  if (p.endsWith('/sales/summary')) {
    final from = DateTime.tryParse(req.url.queryParameters['from'] ?? '');
    // Kỳ trước (from < hôm nay) nhỏ hơn một chút để thấy % tăng.
    final prev = from != null && from.isBefore(DateTime.now().subtract(const Duration(days: 1)));
    return _json({'isSuccess': true, 'data': _sales(scale: prev ? 0.86 : 1)});
  }
  if (p.endsWith('/stock/summary')) return _json({'isSuccess': true, 'data': {'outOfStockCount': 2}});
  if (p.endsWith('/attendance-trends')) return _json({'isSuccess': true, 'data': _trends});
  return _json({'isSuccess': false, 'message': 'not mocked $p'});
});

Future<void> _pump(WidgetTester tester, OverviewMode mode, Size size, String name) async {
  final key = GlobalKey();
  Widget app(Size s) => RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeProvider().lightTheme,
          home: MediaQuery(
            data: MediaQueryData(size: s),
            child: Scaffold(body: BusinessOverviewScreen(mode: mode, canAccess: (_) => true)),
          ),
        ),
      );
  Future<void> setSize(Size s) async {
    await tester.binding.setSurfaceSize(s);
    tester.view.physicalSize = s;
    tester.view.devicePixelRatio = 1;
  }

  await http.runWithClient(() async {
    await setSize(size);
    await tester.pumpWidget(app(size));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.takeException(), isNull);
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable).first);
    final tall = Size(size.width, scrollable.position.maxScrollExtent + size.height);
    await setSize(tall);
    await tester.pumpWidget(app(tall));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
  }, () => _client);

  final dir = Platform.environment['SBOX_SHOT_DIR'];
  if (dir != null) {
    await tester.runAsync(() async {
      final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await b.toImage(pixelRatio: size.width < 600 ? 2 : 1.25);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
}

void main() {
  setUpAll(_loadFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _mode = null;
    _calls.clear();
    posBusinessDayStartHour = 0;
  });

  test('Kỳ so sánh: tháng này ↔ cùng số ngày tháng trước', () {
    final now = DateTime(2026, 3, 30, 10);
    final (f, t) = SboxPeriod.thisMonth.previousRange(now);
    expect(f, DateTime(2026, 2, 1));
    expect(t.day, 28);
    final (yf, yt) = SboxPeriod.today.previousRange(now);
    expect(yf, DateTime(2026, 3, 29));
    expect(yt.day, 29);
    final (lf, lt) = SboxPeriod.last7.previousRange(now);
    expect(lf, DateTime(2026, 3, 17));
    expect(lt.day, 23);
  });

  test('KPI: % thay đổi và chiều tốt/xấu', () {
    final up = const SboxKpi(label: 'DT', value: '', current: 115, previous: 100).delta!;
    expect(up.text, '+15,0%');
    expect(up.good, true);
    final cost = const SboxKpi(label: 'Trễ', value: '', current: 5, previous: 4, higherIsBetter: false).delta!;
    expect(cost.good, false);
    expect(cost.up, true);
    expect(const SboxKpi(label: 'x', value: '', current: 0, previous: 0).delta!.good, isNull);
  });

  testWidgets('Chuyên cần: 4 loại bật / tắt riêng, luôn còn ít nhất một', (tester) async {
    await _pump(tester, OverviewMode.hrm, const Size(390, 844), 'overview_att_kinds');
    List<String> names() =>
        tester.widget<SboxBarChart>(find.byType(SboxBarChart).first).series.map((s) => s.name).toList();
    expect(names(), ['Đi làm', 'Đúng giờ', 'Đi trễ', 'Vắng']);
    expect(tester.widget<SboxBarChart>(find.byType(SboxBarChart).first).stacked, isFalse);

    Future<void> tap(String k) async {
      await tester.ensureVisible(find.byKey(ValueKey('att-kind-$k')));
      await tester.tap(find.byKey(ValueKey('att-kind-$k')));
      await tester.pump();
    }

    await tap('onTime');
    await tap('absent');
    expect(names(), ['Đi làm', 'Đi trễ']);
    await tap('present');
    await tap('late'); // loại cuối cùng: không tắt được
    expect(names(), ['Đi trễ']);
    for (final k in ['present', 'onTime', 'absent']) {
      await tap(k);
    }
    expect(names(), ['Đi làm', 'Đúng giờ', 'Đi trễ', 'Vắng']);
  });

  SboxKpi kpi(WidgetTester t, String label) =>
      t.widgetList<SboxKpiStrip>(find.byType(SboxKpiStrip)).expand((s) => s.items).firstWhere((k) => k.label == label);

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('Số bán hàng lấy từ máy chủ: chưa thu, cùng giờ hôm qua, một lần gọi', (t) async {
    await _pump(t, OverviewMode.pos, const Size(1440, 900), 'ov_sales');
    expect(kpi(t, 'Chưa thu (khách nợ)').value, SboxFmt.money(1150000));
    expect(kpi(t, 'Chưa thu (khách nợ)').note, '3 đơn chưa trả đủ');
    expect(kpi(t, 'Doanh thu').compareLabel, 'cùng giờ hôm qua');
    expect(find.textContaining('ngày bán tính từ 4 giờ'), findsOneWidget);
    expect(find.textContaining('cập nhật '), findsOneWidget);
    expect(_calls.where((c) => c.contains('sales/')), ['pos/reports/sales/overview?period=today']);
    expect(_calls.any((c) => c.contains('stock/summary')), isFalse);
  });

  testWidgets('Máy chủ lỗi: không hiện 0 đ, bấm «Thử lại» thì có số', (t) async {
    _mode = 'down';
    await _pump(t, OverviewMode.combined, const Size(1440, 900), 'ov_error');
    expect(kpi(t, 'Doanh thu').value, '…');
    expect(kpi(t, 'Vắng hôm nay').value, '…');
    expect(find.text('0 đ'), findsNothing);
    expect(find.text('Đã xử lý hết'), findsNothing);
    expect(find.textContaining('Vắng 0'), findsNothing);
    expect(find.text('Chưa có đơn bán trong kỳ'), findsNothing);
    _mode = null;
    await http.runWithClient(() async {
      await t.tap(find.text('Thử lại').first);
      await settle(t);
    }, () => _client);
    expect(kpi(t, 'Doanh thu').value, SboxFmt.money(48250000));
    expect(kpi(t, 'Vắng hôm nay').value, '1');
    expect(find.text('Thử lại'), findsNothing);
  });

  testWidgets('Thu ngân không có quyền xem chấm công, việc cần làm: bỏ hẳn hai phần đó, không báo lỗi tải', (t) async {
    _mode = 'denied';
    await _pump(t, OverviewMode.combined, const Size(1440, 900), 'ov_denied');
    expect(kpi(t, 'Doanh thu').value, SboxFmt.money(48250000));
    expect(find.textContaining('không có quyền'), findsNothing);
    expect(find.text('Thử lại'), findsNothing);
    expect(find.text('Vắng hôm nay'), findsNothing);
    expect(find.text('Việc cần xử lý'), findsNothing);
    expect(find.textContaining('cập nhật '), findsOneWidget);
  });

  testWidgets('Máy chủ cũ chưa có API gọn: ghép từ báo cáo bán hàng', (t) async {
    _mode = 'old';
    await _pump(t, OverviewMode.pos, const Size(390, 844), 'ov_old_server');
    expect(kpi(t, 'Số đơn').value, '186');
    expect(kpi(t, 'Doanh thu').compareLabel, 'hôm qua');
    expect(t.widget<SboxBarChart>(find.byType(SboxBarChart).first).labels, hasLength(7));
  });

  testWidgets('Tự làm mới 2 phút; mất mạng thì giữ số cũ và ghi rõ giờ', (t) async {
    await http.runWithClient(() async {
      await _pump(t, OverviewMode.pos, const Size(390, 844), 'ov_auto');
      _calls.clear();
      _mode = 'down';
      await t.pump(const Duration(minutes: 2));
      await settle(t);
      expect(_calls.where((c) => c.contains('sales/overview')), hasLength(1));
      expect(_calls.any((c) => c.contains('highlights')), isFalse);
      expect(kpi(t, 'Doanh thu').value, SboxFmt.money(48250000));
      expect(find.textContaining('đang hiện số liệu lúc'), findsOneWidget);
      _mode = null;
      await t.pump(const Duration(minutes: 2));
      await settle(t);
      expect(find.textContaining('đang hiện số liệu lúc'), findsNothing);
    }, () => _client);
  });

  testWidgets('Nhân sự: chưa tới giờ vào ca tách khỏi vắng, đi trễ nhiều nhất xếp trước', (t) async {
    await _pump(t, OverviewMode.hrm, const Size(390, 844), 'ov_hrm_notyet');
    expect(kpi(t, 'Chưa tới giờ vào ca').value, '6');
    expect(kpi(t, 'Vắng hôm nay').value, '1');
    // 20 người có mặt trên 22 người đã tới giờ (28 phải đi làm − 6 chưa tới giờ).
    expect(kpi(t, 'Có mặt hôm nay').note, 'Tỷ lệ ${SboxFmt.pct(20 * 100 / 22)} · tổng 30 NV');
    expect(t.getTopLeft(find.text('Trần Văn Minh')).dy, lessThan(t.getTopLeft(find.text('Vũ Quốc Bảo')).dy));
  });

  for (final (mode, tag) in [
    (OverviewMode.combined, 'combined'),
    (OverviewMode.pos, 'pos'),
    (OverviewMode.hrm, 'hrm'),
  ]) {
    testWidgets('Tổng quan $tag — máy tính 1440', (tester) async {
      await _pump(tester, mode, const Size(1440, 900), 'overview_${tag}_desktop');
      expect(find.text('Việc cần xử lý'), findsOneWidget);
    });
    testWidgets('Tổng quan $tag — điện thoại 390', (tester) async {
      await _pump(tester, mode, const Size(390, 844), 'overview_${tag}_mobile');
      expect(find.text('Việc cần xử lý'), findsOneWidget);
    });
  }
}
