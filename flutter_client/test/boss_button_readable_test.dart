import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/theme/sbox_tokens.dart';

/// Chữ trên nút phải đọc được dù màn chỉ đổi màu nền nút. Trước đây ở app BOSS nút «In hóa đơn» chữ xanh đen trên nền xanh đen.
/// Chạy cho BOSS: flutter test --dart-define=SBOX_APP=boss test/boss_button_readable_test.dart
void main() {
  double contrast(Color a, Color b) {
    final x = a.computeLuminance() + 0.05, y = b.computeLuminance() + 0.05;
    return x > y ? x / y : y / x;
  }

  testWidgets('chữ và hình trên nút đọc được trên mọi màu nền đang dùng', (tester) async {
    final backgrounds = <String, Color?>{
      'mặc định': null,
      'xanh chính': SboxColors.brand600,
      'xanh đậm': SboxColors.brand800,
      'đỏ': SboxColors.danger,
      'đỏ Material': Colors.red,
      'xanh lá': SboxColors.success,
      'cam': Colors.orange,
      'vàng': SboxColors.action,
    };
    await tester.pumpWidget(MaterialApp(
      theme: ThemeProvider().lightTheme,
      home: Scaffold(
        body: Wrap(children: [
          for (final e in backgrounds.entries) ...[
            FilledButton.icon(
              style: e.value == null ? null : FilledButton.styleFrom(backgroundColor: e.value),
              onPressed: () {},
              icon: Icon(Icons.print, key: ValueKey('icon ${e.key}')),
              label: Text('chữ ${e.key}'),
            ),
            ElevatedButton(
              style: e.value == null ? null : ElevatedButton.styleFrom(backgroundColor: e.value),
              onPressed: () {},
              child: Text('nổi ${e.key}'),
            ),
          ],
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SboxColors.brand800, foregroundColor: Colors.yellow),
            onPressed: () {},
            child: const Text('tự đặt màu chữ'),
          ),
          const FilledButton(onPressed: null, child: Text('đang khóa')),
        ]),
      ),
    ));
    await tester.pumpAndSettle();

    Color textColor(String text) => DefaultTextStyle.of(tester.element(find.text(text))).style.color!;
    for (final e in backgrounds.entries) {
      final background = e.value ?? SboxColors.action;
      for (final kind in ['chữ', 'nổi']) {
        expect(contrast(textColor('$kind ${e.key}'), background), greaterThan(2.1), reason: '$kind ${e.key}');
      }
      final icon = tester.element(find.byKey(ValueKey('icon ${e.key}')));
      expect(contrast(IconTheme.of(icon).color!, background), greaterThan(2.1), reason: 'hình ${e.key}');
    }
    expect(textColor('chữ xanh chính'), Colors.white);
    expect(textColor('chữ mặc định'), SboxColors.onAction);
    expect(textColor('tự đặt màu chữ'), Colors.yellow);
  });
}
