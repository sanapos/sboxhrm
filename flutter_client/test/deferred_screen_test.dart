import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/deferred_screen.dart';

/// Bản web tải mã của màn khi mở lần đầu. Màn mở đầu tiên từng bị dựng lại từ đầu ở lần khung chính đổi chỗ kế tiếp (xoay
/// máy, bật «Toàn màn hình»): mất chữ đang gõ, hỏi máy chủ lại hết.
void main() {
  final cho = GlobalKey();
  Widget khung(DeferredLib lib, {required bool ngang}) {
    final man = KeyedSubtree(
      key: cho,
      child: DeferredScreen.lib(lib, builder: () => const Material(child: TextField())),
    );
    return MaterialApp(home: ngang ? Row(children: [Expanded(child: man)]) : Center(child: man));
  }

  testWidgets('màn mở đầu tiên (phải chờ tải): khung đổi chỗ vẫn là màn đó', (t) async {
    final tai = Completer<void>();
    final lib = DeferredLib(() => tai.future);
    await t.pumpWidget(khung(lib, ngang: false));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    tai.complete();
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'đang gõ dở');
    final truoc = t.state(find.byType(TextField));
    for (final ngang in [true, false, true]) {
      await t.pumpWidget(khung(lib, ngang: ngang));
      await t.pumpAndSettle();
      expect(identical(t.state(find.byType(TextField)), truoc), isTrue);
      expect(find.text('đang gõ dở'), findsOneWidget);
    }
  });

  testWidgets('đã tải rồi thì lên màn ngay khung hình đầu, không qua thanh chờ', (t) async {
    final lib = DeferredLib(() async {});
    await lib.ensure();
    await t.pumpWidget(khung(lib, ngang: false));
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('mất mạng lúc tải: báo và cho thử lại; màn khác tải được thì màn này cũng lên', (t) async {
    var mang = false;
    final lib = DeferredLib(() async => mang ? null : throw StateError('mất mạng'));
    await t.pumpWidget(khung(lib, ngang: false));
    await t.pumpAndSettle();
    expect(find.text('Thử lại'), findsOneWidget);
    mang = true;
    await lib.ensure();
    await t.pumpWidget(khung(lib, ngang: true));
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });
}
