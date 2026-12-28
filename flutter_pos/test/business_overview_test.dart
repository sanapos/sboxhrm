import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sbox_pos/screens/overview/business_overview_screen.dart';
import 'package:sbox_pos/widgets/sbox/sbox_ui.dart';

/// Tổng quan bán hàng (SBOX POS Android 6): số lấy từ máy chủ, lỗi mạng không hiện 0 đ, máy chủ cũ vẫn chạy.
http.Response _json(Object body, [int code = 200]) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

const _sales = {
  'totalRevenue': 5000000, 'totalProfit': 2000000, 'totalPaid': 4200000, 'orderCount': 30, 'unpaid': 800000, 'unpaidCount': 4,
  'byPayment': [{'paymentMethod': 'Tiền mặt', 'total': 4200000}],
  'topProducts': [{'productName': 'Cơm gà', 'revenue': 1800000, 'qty': 40}],
  'topEmployees': [{'soldBy': 'lan', 'displayName': 'Trần Thị Lan', 'orderCount': 18, 'revenue': 3000000}],
  'profitByDay': [{'date': '2026-12-27', 'revenue': 5000000, 'profit': 2000000}],
};

String? _mode;
final _client = MockClient((req) async {
  final p = req.url.path;
  if (_mode == 'denied' && RegExp(r'/overview/(todos|highlights)|stock/summary').hasMatch(p)) {
    return _json({'isSuccess': false, 'message': 'Bạn không có quyền thực hiện thao tác này.'}, 403);
  }
  if (_mode == 'down') return _json({'isSuccess': false, 'message': 'May chu ban'}, 500);
  if (p.endsWith('/sales/overview')) {
    if (_mode == 'old') return http.Response('', 404);
    return _json({
      'isSuccess': true,
      'data': {
        'businessDate': '2026-12-27', 'dayStartHour': 4, 'sameTime': true, 'current': _sales,
        'previous': {'totalRevenue': 4000000, 'totalProfit': 1600000, 'totalPaid': 4000000, 'orderCount': 25},
        'days': [for (var i = 21; i <= 27; i++) {'date': '2026-12-$i', 'revenue': 100000 * i, 'profit': 40000 * i}],
      },
    });
  }
  if (p.endsWith('/sales/summary')) return _json({'isSuccess': true, 'data': _sales});
  if (p.endsWith('/overview/todos')) {
    return _json({
      'isSuccess': true,
      'data': [{'key': 'outOfStock', 'group': 'pos', 'label': 'Hàng đã hết', 'count': 2, 'severity': 'danger', 'moduleCode': 'PosProducts'}],
    });
  }
  return _json({'isSuccess': true, 'data': {}});
});

SboxKpi _kpi(WidgetTester t, String label) =>
    t.widgetList<SboxKpiStrip>(find.byType(SboxKpiStrip)).expand((s) => s.items).firstWhere((k) => k.label == label);

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _open(WidgetTester t) async {
  t.view.physicalSize = const Size(1280, 4000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
      home: Scaffold(body: BusinessOverviewScreen(mode: OverviewMode.pos, canAccess: (_) => true))));
  await _settle(t);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _mode = null;
  });

  testWidgets('Số từ máy chủ: chưa thu, cùng giờ hôm qua', (t) async {
    await http.runWithClient(() => _open(t), () => _client);
    expect(t.takeException(), isNull);
    expect(_kpi(t, 'Doanh thu').value, SboxFmt.money(5000000));
    expect(_kpi(t, 'Doanh thu').compareLabel, 'cùng giờ hôm qua');
    expect(_kpi(t, 'Chưa thu (khách nợ)').value, SboxFmt.money(800000));
    expect(_kpi(t, 'Chưa thu (khách nợ)').note, '4 đơn chưa trả đủ');
    expect(find.text('Hàng đã hết'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Máy chủ lỗi: báo và «Thử lại», không hiện 0 đ', (t) async {
    _mode = 'down';
    await http.runWithClient(() async {
      await _open(t);
      expect(_kpi(t, 'Doanh thu').value, '…');
      expect(find.text('0 đ'), findsNothing);
      expect(find.text('Đã xử lý hết'), findsNothing);
      _mode = null;
      await t.tap(find.text('Thử lại').first);
      await _settle(t);
      expect(_kpi(t, 'Doanh thu').value, SboxFmt.money(5000000));
      expect(find.text('Thử lại'), findsNothing);
    }, () => _client);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Thu ngân không có quyền xem việc cần làm: bỏ thẻ đó, không nói «Đã xử lý hết»', (t) async {
    _mode = 'denied';
    await http.runWithClient(() => _open(t), () => _client);
    expect(_kpi(t, 'Doanh thu').value, SboxFmt.money(5000000));
    expect(find.textContaining('không có quyền'), findsNothing);
    expect(find.text('Việc cần xử lý'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Máy chủ cũ chưa có API gọn: ghép từ báo cáo bán hàng', (t) async {
    _mode = 'old';
    await http.runWithClient(() => _open(t), () => _client);
    expect(_kpi(t, 'Số đơn').value, '30');
    expect(_kpi(t, 'Doanh thu').compareLabel, 'hôm qua');
    expect(t.widget<SboxBarChart>(find.byType(SboxBarChart).first).labels, hasLength(7));
    await t.pumpWidget(const SizedBox());
  });
}
