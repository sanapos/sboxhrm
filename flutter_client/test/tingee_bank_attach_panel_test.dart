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
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/link.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/system_admin/tingee_store_setup_card.dart';
import 'package:zkteco_flutter_client/utils/tingee_supported_banks.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/pos/tingee_bank_attach_panel.dart';

/// Khung gắn tài khoản Tingee trên điện thoại: tiêu đề dài không tràn khung; tài khoản đã gắn ghi tên ngân hàng và
/// trạng thái tiếng Việt, không hiện mã «970436» với «[active]». Thẻ tạo cửa hàng Tingee của Super Admin ghi cùng kiểu.
/// Đặt SBOX_SHOT_DIR để lưu ảnh.

class _Launcher extends UrlLauncherPlatform {
  final opened = <String>[];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

Map<String, dynamic> _acc(String bin, String name, String status, {String number = '', String va = ''}) =>
    {'bankBin': bin, 'accountNumber': number, 'accountName': name, 'vaAccountNumber': va, 'status': status};

void main() {
  final launcher = _Launcher();
  late List<http.Request> sent;

  // Danh sách của Tingee có ngân hàng ngoài 14 ngân hàng dự phòng trong app.
  final client = MockClient((rq) async {
    sent.add(rq);
    final p = rq.url.path;
    final Object? data = p.endsWith('/tingee/banks')
        ? [
            {'bin': '970436', 'code': 'VCB', 'name': 'Ngân hàng TMCP Ngoại thương Việt Nam', 'shortName': 'Vietcombank'},
            {'bin': '970418', 'code': 'BIDV', 'name': 'Ngân hàng TMCP Đầu tư và Phát triển Việt Nam', 'shortName': 'BIDV'},
            {'bin': '970452', 'code': 'KLB', 'name': 'Ngân hàng TMCP Kiên Long', 'shortName': 'KienlongBank'},
          ]
        : p.endsWith('/tingee/link-bank')
            ? {'message': 'Mở app ngân hàng để duyệt', 'deepLink': 'https://vcbdigibank.vietcombank.com.vn/link?code=abc123'}
            : null;
    return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
        headers: {'content-type': 'application/json; charset=utf-8'});
  });

  setUpAll(() async {
    final font = FontLoader('BeVietnamPro');
    for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      font.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
    }
    await font.load();
    final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (icons.existsSync()) {
      await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
    }
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    UrlLauncherPlatform.instance = launcher;
    launcher.opened.clear();
    sent = [];
  });

  test('Tên ngân hàng theo mã BIN: ưu tiên danh sách Tingee, mã lạ giữ nguyên', () {
    const fromServer = [TingeeSupportedBank(bin: '970452', code: 'KLB', name: 'Ngân hàng TMCP Kiên Long', shortName: 'KienlongBank')];
    expect(tingeeBankName('970436'), 'Vietcombank');
    expect(tingeeBankName(' 970436 ', fromServer), 'Vietcombank');
    expect(tingeeBankName('970452', fromServer), 'KienlongBank');
    expect(tingeeBankName('970452'), '970452');
    expect(tingeeBankName(''), '');
  });

  test('Trạng thái tài khoản Tingee sang tiếng Việt, giá trị lạ giữ nguyên', () {
    expect({for (final s in ['active', 'ACTIVE', 'inactive', 'lock', 'locked', 'pending', '']) s: tingeeAccountStatusLabel(s)}, {
      'active': 'Đang hoạt động',
      'ACTIVE': 'Đang hoạt động',
      'inactive': 'Chưa hoạt động',
      'lock': 'Đã khóa',
      'locked': 'Đã khóa',
      'pending': 'pending',
      '': '',
    });
  });

  for (final size in const [Size(390, 844), Size(360, 760)]) {
    final w = size.width.toInt();
    final key = GlobalKey();

    /// Khung nằm trong thẻ của màn «Tài khoản nhận tiền»: mỗi bên mất 40px.
    Future<void> run(WidgetTester t, List<Map<String, dynamic>> linked, Future<void> Function() body) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await http.runWithClient(() async {
        await t.pumpWidget(RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeProvider().lightTheme,
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16),
                child: TingeeBankAttachPanel(hasMerchant: true, initialBankBin: '970436', linkedAccounts: linked),
              ),
            ),
          ),
        ));
        await t.pumpAndSettle();
        await body();
        await t.pump(const Duration(seconds: 12)); // thông báo tự tắt
      }, () => client);
    }

    Future<void> shot(WidgetTester t, String name) async {
      final out = Platform.environment['SBOX_SHOT_DIR'];
      if (out == null) return;
      await t.runAsync(() async {
        final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final png = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
        File('$out/$name-$w.png').writeAsBytesSync(png!.buffer.asUint8List());
      });
    }

    /// Chữ [s] hiện đủ và nằm trọn trong thẻ (tràn khung thì flutter_test tự báo lỗi).
    void inCard(WidgetTester t, String s) {
      final text = find.text(s);
      expect(text, findsOneWidget);
      expect(t.renderObject<RenderParagraph>(text).didExceedMaxLines, isFalse);
      expect(t.getRect(text).right, lessThanOrEqualTo(t.getRect(find.ancestor(of: text, matching: find.byType(Card))).right - 12));
    }

    testWidgets('Máy $w px: chưa gắn tài khoản', (t) async {
      await run(t, const [], () async {
        inCard(t, 'Chưa có STK nào được Tingee xác nhận');
        await shot(t, 'tingee-chua-gan');
      });
    });

    testWidgets('Máy $w px: tài khoản đã gắn ghi tên ngân hàng, trạng thái tiếng Việt', (t) async {
      await run(t, [
        _acc('970436', 'NGUYEN VAN AN', 'active', number: '0071001234567', va: 'TGE123456VCB'),
        _acc('970452', 'TRAN THI BINH', 'inactive', va: 'TGE99KLB'),
        _acc('970418', '', 'lock', number: '12010001234567'),
        _acc('999999', 'LE VAN C', 'pending', number: '123'),
      ], () async {
        inCard(t, 'STK đã gắn Tingee (4)');
        inCard(t, '• Vietcombank · 0071001234567 · NGUYEN VAN AN · Đang hoạt động');
        inCard(t, '• KienlongBank · TGE99KLB · TRAN THI BINH · Chưa hoạt động');
        inCard(t, '• BIDV · 12010001234567 · Đã khóa');
        inCard(t, '• 999999 · 123 · LE VAN C · pending');
        final card = find.ancestor(of: find.text('STK đã gắn Tingee (4)'), matching: find.byType(Card));
        for (final raw in ['970436', '[', 'active']) {
          expect(find.descendant(of: card, matching: find.textContaining(raw)), findsNothing, reason: raw);
        }
        await shot(t, 'tingee-da-gan');
      });
    });

    testWidgets('Máy $w px: có link chờ duyệt trong app ngân hàng', (t) async {
      await run(t, const [], () async {
        await t.ensureVisible(find.text('Gắn STK'));
        await t.tap(find.text('Gắn STK'));
        await t.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(seconds: 2));
        expect(sent.last.url.path, endsWith('/tingee/link-bank'));
        expect(launcher.opened, ['https://vcbdigibank.vietcombank.com.vn/link?code=abc123']);
        await t.ensureVisible(find.text('Copy'));
        await t.pump();
        inCard(t, 'Mở app ngân hàng để duyệt (deep link hết hạn ~5 phút)');
        await shot(t, 'tingee-cho-duyet');
      });
    });
  }

  testWidgets('Super Admin: tài khoản trên Tingee ghi tên ngân hàng, chủ tài khoản, trạng thái tiếng Việt', (t) async {
    t.view.physicalSize = const Size(900, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final admin = MockClient((rq) async {
      final p = rq.url.path;
      final Object? data = p.endsWith('/admin/tingee-banks')
          ? [{'bin': '970452', 'code': 'KLB', 'name': 'Ngân hàng TMCP Kiên Long', 'shortName': 'KienlongBank'}]
          : p.endsWith('/admin/tingee-store')
              ? {
                  'tingeeMerchantId': 'm1', 'tingeeShopId': 's1', 'tingeeVaAccountNumber': 'VQR0001', 'confirmId': '', 'message': '',
                  'accounts': [
                    _acc('970436', 'NGUYEN VAN AN', 'active', va: 'VQR0001'),
                    _acc('970452', 'TRAN THI MAI', 'lock', va: 'VQR0002'),
                    _acc('970418', '', 'inactive', va: 'VQR0003'),
                  ],
                }
              : null;
      return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    await http.runWithClient(() async {
      await t.pumpWidget(MaterialApp(
        theme: ThemeProvider().lightTheme,
        home: const Scaffold(
          body: SingleChildScrollView(
            child: TingeeStoreSetupCard(stores: [{'id': 'st1', 'name': 'Cà phê Mộc', 'phone': '0903456789'}]),
          ),
        ),
      ));
      await t.pumpAndSettle();
      await t.tap(find.text('Tải trạng thái'));
      await t.pumpAndSettle();
      final rows = [
        for (final e in find.byType(ListTile).evaluate())
          if (e.widget case ListTile(title: Text(data: final va), subtitle: Text(data: final info))) (va, info),
      ];
      expect(rows, [
        ('VQR0001', 'Vietcombank · NGUYEN VAN AN · Đang hoạt động'),
        ('VQR0002', 'KienlongBank · TRAN THI MAI · Đã khóa'),
        ('VQR0003', 'BIDV · Chưa hoạt động'),
      ]);
      await t.pump(const Duration(seconds: 12)); // thông báo tự tắt
    }, () => admin);
  });
}
