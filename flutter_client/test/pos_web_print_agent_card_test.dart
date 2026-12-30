import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/content/app_legal_pages.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_web_print_agent_card.dart';

/// Trang «Máy in cloud» trên bản web: chỉ đúng việc cần làm (cài trình máy in ở máy tính Windows), chỉ mời tải khi máy
/// chủ có tệp thật.
void main() {
  Future<List<Uri>> pump(WidgetTester t, Map<String, dynamic> release, {double width = 360}) async {
    final opened = <Uri>[];
    t.view
      ..physicalSize = Size(width, 700)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PosWebPrintAgentCard(
            loadRelease: () async => release,
            openUrl: (u) async {
              opened.add(u);
              return true;
            },
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    return opened;
  }

  const url = 'https://sboxpos.com/api/app/print-agent-windows';

  testWidgets('có bản cài: nút tải mở đúng tệp, ghi số bản và dung lượng', (t) async {
    final opened = await pump(t, {
      'isSuccess': true,
      'data': {'versionName': '1.6.0', 'downloadUrl': url, 'fileBytes': 79691776},
    });
    expect(t.takeException(), isNull);
    expect(find.text('Bản 1.6.0 · 76 MB'), findsOneWidget);
    expect(find.textContaining('Trên máy này'), findsNothing);
    await t.tap(find.text('Tải trình máy in (Windows)'));
    expect(opened.map((u) => '$u'), [url]);
  });

  testWidgets('máy chủ chưa đăng tệp (hoặc có tin mà thiếu tệp): không mời tải, ghi số gọi', (t) async {
    for (final release in <Map<String, dynamic>>[
      {'isSuccess': false, 'message': 'Chưa cấu hình'},
      {
        'isSuccess': true,
        'data': {'versionName': '1.6.0', 'downloadUrl': url, 'fileBytes': null},
      },
    ]) {
      await t.pumpWidget(const SizedBox());
      await pump(t, release, width: 900);
      expect(find.text('Tải trình máy in (Windows)'), findsNothing);
      expect(find.textContaining(AppLegalPages.hotline), findsOneWidget);
    }
  });
}
