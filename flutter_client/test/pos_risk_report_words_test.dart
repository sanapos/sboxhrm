import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_risk_report_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';

/// Báo cáo nguy cơ gian lận: máy chủ viết câu cho quán ăn, karaoke phải đọc thấy «phòng».
void main() {
  tearDown(() => PosSellSettingsHelper.lastProfile = null);

  for (final (profile, noun) in const [(PosSellProfile.restaurant, 'bàn'), (PosSellProfile.roomHourly, 'phòng')]) {
    testWidgets('Ngành ${profile.name}: câu cảnh báo gọi là $noun, lý do nhân viên gõ giữ nguyên', (t) async {
      await initializeDateFormatting('vi_VN');
      t.view.physicalSize = const Size(900, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      PosSellSettingsHelper.lastProfile = profile;
      final report = {
        'verdict': 'yellow',
        'verdictText': 'Có 1 đơn cần soát',
        'summary': {'riskOrders': 1, 'amountAtRisk': 500000},
        'staff': [],
        'orders': [
          {
            'key': 'k1', 'orderNo': 'HD0001', 'atUtc': '2026-12-29T08:00:00Z', 'resourceName': 'P.101', 'staff': 'Lan',
            'total': 0, 'provisionalTotal': 500000, 'amountAtRisk': 500000, 'level': 'medium',
            'flags': [
              {
                'code': 'UNPAID_AFTER_BILL', 'level': 'medium', 'title': 'In tạm tính, không thu',
                'detail': 'Bàn đã in tạm tính 500.000 rồi đóng mà không có hóa đơn thanh toán (có thể do gộp / chuyển bàn — kiểm tra)',
              },
              {
                'code': 'DROPPED_BILL', 'level': 'medium', 'title': 'Đá bill',
                'detail': 'Đơn đang có món (Bia) bị hủy — 50.000. Lý do: «khách đổi bàn»',
              },
            ],
            'howToCheck': '1) Xem camera quầy / bàn đúng giờ này: khách có trả theo phiếu tạm tính không.',
          },
        ],
      };
      final client = MockClient((_) async => http.Response(jsonEncode({'isSuccess': true, 'data': report}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'}));
      await http.runWithClient(() async {
        await t.pumpWidget(const MaterialApp(home: PosRiskReportScreen()));
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pumpAndSettle();
      }, () => client);

      Finder says(String s) => find.textContaining(s, findRichText: true);
      expect(says('${noun[0].toUpperCase()}${noun.substring(1)} đã in tạm tính 500.000'), findsOneWidget);
      expect(says('gộp / chuyển $noun — kiểm tra'), findsOneWidget);
      expect(says('Xem camera quầy / $noun đúng giờ này'), findsOneWidget);
      expect(says('Lý do: «khách đổi bàn»'), findsOneWidget);
    });
  }
}
