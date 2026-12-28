import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/widgets/pos/pos_ai_answer_rating.dart';

void main() {
  for (final size in const [Size(320, 520), Size(1366, 700)]) {
    testWidgets('chấm chưa đúng + câu đúng, máy ${size.width.toInt()}', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final sent = <(String, String?)>[];
      String? rated;
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: AiAnswerRating(
        onRated: (v) => rated = v,
        send: (r, c) async {
          sent.add((r, c));
          return {
            'isSuccess': true,
            'data': {'remembered': true}
          };
        },
      ))));
      await t.tap(find.byTooltip('Trả lời chưa đúng'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'Đóng cửa 23 giờ');
      await t.pump();
      await t.tap(find.text('Gửi'));
      await t.pumpAndSettle();
      expect(sent, [('down', null), ('down', 'Đóng cửa 23 giờ')]);
      expect(rated, 'down');
      expect(find.textContaining('Trợ lý đã nhớ'), findsOneWidget);
      await t.tap(find.byTooltip('Trả lời chưa đúng'));
      await t.pumpAndSettle();
      expect(rated, isNull);
    });
  }
}
