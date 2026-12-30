import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/services/pos_network_monitor.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_offline_banner.dart';

import 'fixtures/store_disk.dart';

/// Đơn offline bị giữ (tài khoản không có quyền ở chi nhánh đã bán): thanh báo mời «bấm để xem lý do» → mở ra phải thấy
/// lý do ngay, không phải tự mở mục đang gập. Đặt SBOX_SHOT_DIR để lưu ảnh duyệt giao diện.
const _why = 'Đơn bán ở Chi nhánh B — tài khoản này không có quyền ở đó. '
    'Đăng nhập tài khoản của Chi nhánh B hoặc chủ cửa hàng trên máy này để gửi.';

void main() {
  waitForStoreDisk();
  final off = PosOfflineService.instance;
  final mon = PosNetworkMonitor.instance;

  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    final fl = FontLoader('BeVietnamPro');
    for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await fl.load();
    final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
    }
  });

  final client = MockClient((rq) async {
    final sale = rq.url.path.endsWith('/pos/sales');
    return http.Response(
        jsonEncode(sale
            ? {'isSuccess': false, 'errors': [_why], 'message': _why}
            : {'isSuccess': false, 'message': 'Chỉ chủ / quản lý xem được'}),
        sale ? 403 : 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
  });

  testWidgets('Đơn bị giữ: thanh báo hiện đủ số đơn, bấm vào thấy ngay lý do', (t) async {
    late Directory dir;
    final key = GlobalKey();
    // Cỡ màn Sunmi V2s.
    await t.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(() => t.binding.setSurfaceSize(null));

    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> shot(String name) async {
      final out = Platform.environment['SBOX_SHOT_DIR'];
      if (out == null) return;
      await t.runAsync(() async {
        final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final data = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
        File('$out/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
      });
    }

    await http.runWithClient(() async {
      await t.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('pos_offline_held');
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
        SharedPreferences.setMockInitialValues({});
        await off.init('0c907904-b73e-4509-b7c8-0000000000a1');
        await off.addSale(OfflineSaleRecord(
          offlineNo: 'OFF-000232',
          seq: 232,
          createdAt: DateTime(2026, 12, 27, 19, 14),
          draftOrderId: null,
          body: {'lines': const [], 'complete': true, 'offlineBranchId': 'bbbbbbbb-0000-0000-0000-000000000002'},
          total: 100000,
          cashier: 'Thu ngân B',
        ));
        await off.syncAll();
      });
      await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthProvider()),
          ChangeNotifierProvider(create: (_) => PermissionProvider()),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeProvider().lightTheme,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              DefaultMaterialLocalizations.delegate,
              DefaultWidgetsLocalizations.delegate,
            ],
            home: const Scaffold(body: SafeArea(child: Column(children: [PosOfflineBanner()]))),
          ),
        ),
      ));
      await settle();
      expect(off.heldSales.value, 1);
      expect(find.textContaining('1 đơn offline chưa gửi được với tài khoản này'), findsOneWidget);
      await shot('held_1_thanh_bao');

      await t.tap(find.textContaining('bấm để xem lý do'));
      await settle();
      final reason = find.text(_why);
      expect(reason, findsOneWidget);
      expect(t.getBottomLeft(reason).dy, lessThan(720), reason: 'thấy ngay, không phải cuộn');
      await shot('held_2_ly_do');

      // Mất mạng, còn đơn chờ: số đơn nằm cuối câu vẫn hiện đủ trên điện thoại hẹp.
      Navigator.of(t.element(reason)).pop();
      await settle();
      mon.reachable.value = false;
      await t.pump();
      final text = find.textContaining('Mất kết nối máy chủ');
      expect(t.widget<Text>(text).data, endsWith('1 đơn offline chờ gửi'));
      expect(t.renderObject<RenderParagraph>(find.descendant(of: text, matching: find.byType(RichText))).didExceedMaxLines, isFalse);
      await shot('held_3_mat_mang');
      mon.reachable.value = true;
      await t.pump();
    }, () => client);

    await t.runAsync(() async {
      await off.onLogout();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    expect(t.takeException(), isNull);
  });
}
