import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_resource_floor_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_device_identity.dart';
import 'package:zkteco_flutter_client/utils/pos_resource_words.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/pos_table_label.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';

/// Sơ đồ lúc bán trên điện thoại (3 ô một hàng, ô ~108px): bàn đã đặt vẫn đọc được tên và nhãn «ĐẶT 18:30»;
/// menu «⋯» gọi đúng bàn / phòng / ghế theo ngành; hộp «Trả về trống» đủ câu ở mọi ngôn ngữ của app.
/// Đặt SBOX_SHOT_DIR để lưu ảnh.

DateTime _today(int h, int m) {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day, h, m);
}

Map<String, Object?> _res(
  String name, {
  String status = 'Free',
  int guests = 0,
  num subtotal = 0,
  int lines = 0,
  int kitchen = 0,
  bool booked = false,
  DateTime? at,
  DateTime? until,
  String? customer,
  Duration? timer,
  String? holder,
}) {
  final id = name.replaceAll(' ', '').toLowerCase();
  final open = status == 'Occupied';
  return {
    'id': id, 'name': name, 'code': name, 'areaId': 'a1', 'areaName': 'Tầng 1', 'sortOrder': 1, 'capacity': 4,
    'isActive': true, 'resourceKind': 'Table', 'occupancyStatus': status,
    'guestCount': guests, 'subtotal': subtotal, 'lineCount': lines, 'pendingKitchenCount': kitchen,
    if (open) ...{
      'openOrderId': 'o$id', 'openSessionId': 's$id', 'orderNo': 'HD-$id', 'hasOpenSession': true,
      'sessionStartedAt': DateTime.now().toUtc().subtract(const Duration(minutes: 95)).toIso8601String(),
    },
    if (timer != null) ...{
      'timerEndsAt': DateTime.now().toUtc().add(timer).toIso8601String(), 'timerName': 'Gói 2 giờ',
      'tableSessionOpen': true, 'lockedByDeviceId': holder,
    },
    if (booked) ...{
      'reservationId': 'rv-$id', 'reservationCustomerName': customer, 'reservationPhone': '0903456789',
      'reservationGuestCount': 6, 'reservationPreOrderCount': 5, 'reservationDepositPaid': 200000,
      'reservationReservedAt': at?.toUtc().toIso8601String(), 'reservationReservedUntil': until?.toUtc().toIso8601String(),
    },
  };
}

class _Auth extends AuthProvider {
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@caphemoc.vn', fullName: 'Nguyễn Văn An', role: 'Admin', storeId: 's1',
      allowedModules: const ['PosSell', 'PosProducts', 'PosBooking', 'PosCustomers', 'PosSaleOrders']);
}

void main() {
  late Directory dir;
  late String me; // mã máy này: đồng hồ gói giờ chỉ hiện ở máy đang giữ phòng
  final key = GlobalKey();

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

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pos_floor_reserved');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    me = (await PosDeviceIdentity.get()).id;
  });

  tearDown(() {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } on FileSystemException catch (_) {
      // Windows chưa nhả tệp vừa ghi: để đó, máy tự dọn thư mục tạm.
    }
  });

  const languages = ['vi', 'en', 'ko', 'ja', 'zh'];
  tearDown(() => trUseLanguage('vi'));
  Future<void> speak(WidgetTester t, String lang) => t.runAsync(() => trUseLanguage(lang));

  Future<void> settle(WidgetTester t, [int n = 12]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> shot(WidgetTester t, String name) async {
    final out = Platform.environment['SBOX_SHOT_DIR'];
    if (out == null) return;
    await t.runAsync(() async {
      final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final png = await (await b.toImage(pixelRatio: 2)).toByteData(format: ui.ImageByteFormat.png);
      File('$out/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  /// Dựng sơ đồ lúc bán của ngành [profile] với các ô [resources].
  /// [refuse]: máy chủ từ chối lệnh có đường dẫn kết thúc như vậy, kèm câu trả lời.
  Future<void> floor(WidgetTester t, PosSellProfile profile, List<Map<String, Object?>> resources, Future<void> Function() body,
      {Size size = const Size(360, 760), bool manage = false, Map<String, String> refuse = const {}}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    PosSellSettingsHelper.lastProfile = profile;
    final client = MockClient((rq) async {
      final p = rq.url.path;
      for (final MapEntry(key: end, value: message) in refuse.entries) {
        if (p.endsWith(end)) {
          return http.Response(jsonEncode({'isSuccess': false, 'message': message}), 400,
              headers: {'content-type': 'application/json; charset=utf-8'});
        }
      }
      final Object data = p.endsWith('/api/pos/service-resources')
          ? resources
          : p.endsWith('/api/pos/service-areas')
              ? [{'id': 'a1', 'name': 'Tầng 1', 'code': 'T1', 'sortOrder': 1, 'isActive': true}]
              : const <Object>[];
      return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    });
    await http.runWithClient(() async {
      await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
          ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
        ],
        child: RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeProvider().lightTheme,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('vi')],
            home: Scaffold(
              body: PosResourceFloorScreen(
                  sellProfile: profile, embedded: true, showAppBar: false, manageMode: manage, paneActive: true, onSelect: (_) {}),
            ),
          ),
        ),
      ));
      await settle(t);
      try {
        await body();
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 12)); // thông báo, hẹn giờ của màn tự tắt
      }
    }, () => client);
  }

  /// Ô của bàn [name].
  Finder tile(String name) => find.ancestor(of: find.text(name).first, matching: find.byType(InkWell)).first;

  Future<void> openMenu(WidgetTester t, String name) async {
    await t.tap(find.descendant(of: tile(name), matching: find.byIcon(Icons.more_horiz)));
    await settle(t, 6);
  }

  /// Tên bàn nằm trọn một dòng; nhãn đặt [label] đủ chữ, nằm trong ô và gần cỡ chữ thật.
  void readable(WidgetTester t, String name, String label) {
    final n = find.descendant(of: tile(name), matching: find.text(name)).first;
    expect(t.renderObject<RenderParagraph>(n).didExceedMaxLines, isFalse, reason: 'tên «$name» bị cắt');
    expect(t.getSize(n).height, lessThan(20), reason: 'tên «$name» gãy thành hai dòng');

    final badge = find.descendant(of: tile(name), matching: find.text(label));
    expect(badge, findsOneWidget, reason: 'ô «$name» thiếu nhãn «$label»');
    final text = t.renderObject<RenderParagraph>(badge);
    expect(text.didExceedMaxLines, isFalse, reason: 'nhãn «$label» của «$name» bị cắt');
    expect(text.size.width, greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity) - 0.5), reason: 'nhãn «$label» co lại');
    final shown = t.getRect(badge), box = t.getRect(tile(name));
    expect(shown.width / text.size.width, greaterThan(0.9), reason: 'nhãn «$label» thu nhỏ quá, khó đọc');
    expect(shown.left, greaterThanOrEqualTo(box.left));
    expect(shown.right, lessThanOrEqualTo(box.right));
    expect(shown.top, greaterThanOrEqualTo(t.getRect(n).bottom - 0.5), reason: 'nhãn đè lên tên bàn');
  }

  for (final size in const [Size(390, 844), Size(360, 760)]) {
    final w = size.width.toInt();

    testWidgets('Máy $w px: ô bàn đã đặt đọc được tên và nhãn đặt', (t) async {
      final other = _today(18, 30).add(const Duration(days: 3));
      String two(int n) => '$n'.padLeft(2, '0');
      await floor(t, PosSellProfile.restaurant, size: size, [
        _res('Bàn 5', status: 'Reserved', booked: true, at: _today(18, 30), customer: 'Chị Mai'),
        _res('Bàn 12', status: 'Occupied', guests: 10, subtotal: 28484000, lines: 6, kitchen: 2,
            booked: true, at: _today(18, 30), until: _today(20, 0), customer: 'Công ty TNHH Thương mại Hoàng Gia'),
        _res('Bàn 7', status: 'Reserved', booked: true),
        _res('Bàn 8', status: 'Reserved', booked: true, at: other, customer: 'Anh Nguyễn Hoàng Minh Quân'),
        _res('Bàn 1', status: 'Occupied', guests: 2, subtotal: 93000, lines: 3),
        _res('Bàn 2'),
      ], () async {
        await shot(t, 'soban-dat-$w');
        readable(t, 'Bàn 5', 'ĐẶT 18:30');
        readable(t, 'Bàn 12', 'ĐẶT 18:30–20:00');
        readable(t, 'Bàn 7', 'ĐẶT');
        readable(t, 'Bàn 8', 'ĐẶT ${two(other.day)}/${two(other.month)} 18:30');
        // Tên khách một dòng, giờ đến chỉ ở nhãn: phần còn lại vừa ô, tiền cọc đọc đủ số.
        for (final (name, customer) in [('Bàn 5', 'Chị Mai'), ('Bàn 8', 'Anh Nguyễn Hoàng Minh Quân'), ('Bàn 7', null)]) {
          final meta = find.descendant(of: tile(name), matching: find.textContaining('Cọc'));
          expect(t.widget<Text>(meta).data, '6 khách · 5 món · Cọc 200.000', reason: name);
          expect(t.renderObject<RenderParagraph>(meta).didExceedMaxLines, isFalse, reason: 'dòng phụ của «$name» bị cắt');
          if (customer != null) {
            expect(find.descendant(of: tile(name), matching: find.textContaining(customer)), findsOneWidget, reason: name);
          }
        }
        expect(find.descendant(of: tile('Bàn 12'), matching: find.textContaining('28.484.000')), findsOneWidget);
        for (final name in ['Bàn 1', 'Bàn 2']) {
          expect(find.descendant(of: tile(name), matching: find.textContaining('ĐẶT')), findsNothing, reason: name);
        }
      });
    });

    testWidgets('Máy $w px: phòng đang đếm giờ mà có lịch đặt sau, không tràn ô', (t) async {
      await floor(t, PosSellProfile.roomHourly, size: size, [
        _res('P.101', status: 'Occupied', guests: 8, subtotal: 1250000, lines: 4, timer: const Duration(minutes: 40), holder: me,
            booked: true, at: _today(21, 0), customer: 'Anh Hùng'),
        _res('P.102', status: 'Occupied', guests: 4, subtotal: 640000, lines: 3, timer: const Duration(minutes: -12), holder: me,
            booked: true, at: _today(22, 30), customer: 'Chị Lan'),
      ], () async {
        await shot(t, 'phong-dem-gio-$w');
        readable(t, 'P.101', 'ĐẶT 21:00');
        readable(t, 'P.102', 'ĐẶT 22:30');
        expect(find.textContaining('2/2 phòng'), findsOneWidget);
        expect(find.descendant(of: tile('P.102'), matching: find.text('Hết giờ')), findsOneWidget);
      });
    });
  }

  testWidgets('Ô rộng (máy tính bảng): khách tới giờ mà chưa đến thì ghi thêm «Đang chờ»', (t) async {
    final now = DateTime.now();
    await floor(t, PosSellProfile.restaurant, size: const Size(1280, 800), [
      _res('Bàn 5', status: 'Reserved', booked: true, at: now.subtract(const Duration(minutes: 20)), customer: 'Chị Mai'),
      _res('Bàn 8', status: 'Reserved', booked: true, at: now.add(const Duration(hours: 5)), customer: 'Anh Quân'),
    ], () async {
      await shot(t, 'soban-dat-1280');
      for (final (name, want) in [
        ('Bàn 5', 'Đang chờ · 6 khách · 5 món · Cọc 200.000'),
        ('Bàn 8', '6 khách · 5 món · Cọc 200.000'),
      ]) {
        final meta = find.descendant(of: tile(name), matching: find.textContaining('Cọc'));
        expect(t.widget<Text>(meta).data, want);
        expect(t.renderObject<RenderParagraph>(meta).didExceedMaxLines, isFalse, reason: 'dòng phụ của «$name» bị cắt');
      }
    });
  });

  for (final (profile, noun) in [
    (PosSellProfile.restaurant, 'bàn'),
    (PosSellProfile.roomHourly, 'phòng'),
    (PosSellProfile.hotel, 'phòng'),
    (PosSellProfile.salon, 'ghế'),
  ]) {
    testWidgets('Menu «⋯» ngành ${profile.name} gọi là $noun', (t) async {
      final names = [for (final n in [3, 4]) '${noun[0].toUpperCase()}${noun.substring(1)} $n'];
      await floor(t, profile, [
        _res(names[0], status: 'Occupied', guests: 4, subtotal: 212000, lines: 6),
      ], () async {
        await openMenu(t, names[0]);
        await shot(t, 'menu-${profile.name}');
        for (final s in [
          'Khách trả một phần — $noun giữ món còn lại', 'Chuyển $noun', 'Tách $noun', 'Chọn món chuyển sang $noun trống',
          'Gộp $noun vào đây',
        ]) {
          expect(find.text(s, skipOffstage: false), findsOneWidget, reason: s);
        }
        if (noun != 'bàn') {
          final sheet = find.byType(BottomSheet);
          expect(sheet, findsOneWidget);
          expect(find.descendant(of: sheet, matching: find.textContaining(RegExp('[Bb]àn'))), findsNothing);
        }

        // Chỉ có một ô và ô đó đang dùng: hai thao tác sau báo thiếu chỗ, cũng gọi đúng tên.
        final say = NotificationOverlayManager();
        await t.ensureVisible(find.text('Chuyển $noun'));
        await t.pump(const Duration(milliseconds: 300));
        await t.tap(find.text('Chuyển $noun'));
        await settle(t, 6);
        expect([for (final n in say.notifications) (n.title, n.message)],
            [('Không có $noun trống', 'Tất cả $noun đang dùng hoặc đang mở phiên')]);

        await openMenu(t, names[0]);
        await t.ensureVisible(find.text('Gộp $noun vào đây'));
        await t.pump(const Duration(milliseconds: 300));
        await t.tap(find.text('Gộp $noun vào đây'));
        await settle(t, 6);
        expect([for (final n in say.notifications) (n.title, n.message)],
            [('Không có $noun khác', 'Cần $noun đang dùng để gộp vào đây')]);
      });
    });
  }

  /// Chữ «bàn» đang hiện trên màn (chữ, gợi ý nút, thông báo).
  Set<String> tableWords() {
    final word = RegExp(r'(?<!\p{L})bàn(?!\p{L})', unicode: true, caseSensitive: false);
    return {
      for (final e in find.byType(RichText).evaluate()) (e.widget as RichText).text.toPlainText(),
      for (final e in find.byType(Tooltip).evaluate()) (e.widget as Tooltip).message ?? '',
      for (final n in NotificationOverlayManager().notifications) ...[n.title, n.message],
    }.where(word.hasMatch).toSet();
  }

  for (final (profile, seat, booking, waiting) in [
    (PosSellProfile.restaurant, 'bàn', 'bàn', 'Bàn chờ'),
    (PosSellProfile.roomHourly, 'phòng', 'phòng', 'Thiếu SP giờ'),
    (PosSellProfile.hotel, 'phòng', 'phòng', 'Có khách'),
    (PosSellProfile.salon, 'ghế', 'lịch', 'Thiếu SP giờ'),
  ]) {
    testWidgets('Nhận khách, hủy đặt, máy chủ từ chối: ngành ${profile.name} gọi là $seat', (t) async {
      final cap = '${seat[0].toUpperCase()}${seat.substring(1)}';
      final say = NotificationOverlayManager();
      await floor(t, profile, [
        _res('$cap 3', status: 'Holding', guests: 2),
        _res('$cap 5', status: 'Reserved', booked: true, at: _today(18, 30), customer: 'Chị Mai'),
      ], refuse: {
        '/seat': 'Không nhận bàn được. Thử lại.',
        '/cancel': 'Đặt bàn không còn hiệu lực',
      }, () async {
        await shot(t, 'nhan-${profile.name}');
        final chip = find.descendant(of: tile('$cap 3'), matching: find.text(waiting));
        expect(chip, findsOneWidget);
        expect(t.renderObject<RenderParagraph>(chip).didExceedMaxLines, isFalse, reason: 'nhãn «$waiting» bị cắt');

        Future<void> open() async {
          await t.tap(tile('$cap 5'));
          await settle(t, 6);
        }

        await open();
        await shot(t, 'dat-${profile.name}');
        await t.tap(find.text('Nhận $seat'));
        await settle(t, 6);
        expect([for (final n in say.notifications) (n.title, n.message)],
            [('Không nhận được $seat', 'Không nhận $seat được. Thử lại.')]);

        say.clear();
        await open();
        await t.tap(find.text('Hủy đặt'));
        await settle(t, 6);
        if (find.text('Mất cọc').evaluate().isNotEmpty) {
          await t.tap(find.text('Mất cọc'));
        } else {
          expect(find.text('Hủy đặt $booking?'), findsOneWidget);
          await t.tap(find.widgetWithText(FilledButton, 'Hủy đặt'));
        }
        await settle(t, 6);
        expect([for (final n in say.notifications) n.message], ['Đặt $booking không còn hiệu lực']);
        expect(tableWords().isEmpty, seat != 'bàn', reason: '${tableWords()}');
      });
    });

    testWidgets('Quản lý sơ đồ: ngành ${profile.name} gọi là $seat', (t) async {
      for (final list in [const <Map<String, Object?>>[], [_res('${seat[0].toUpperCase()}${seat.substring(1)} 3')]]) {
        await floor(t, profile, list, manage: true, size: const Size(390, 844), () async {
          await shot(t, 'quan-ly-${profile.name}-${list.length}');
          final add = find.text('Tạo $seat nhanh').hitTestable();
          expect(add, findsWidgets);
          expect(tableWords().isEmpty, seat != 'bàn', reason: '${tableWords()}');
          await t.tap(add.first);
          await settle(t, 6);
          await shot(t, 'tao-nhanh-${profile.name}-${list.length}');
          expect(find.text('Tạo $seat nhanh'), findsWidgets);
          expect(find.text('Số $seat trong nhóm'), findsOneWidget);
          if (seat != 'bàn') expect(tableWords().difference({'Bàn'}), isEmpty); // «Bàn» là một loại ô trong danh sách chọn
        });
      }
    });
  }

  testWidgets('Ô có khách mà thiếu sản phẩm giờ: nhãn tiếng nước ngoài nằm gọn trong ô', (t) async {
    for (final lang in languages) {
      SharedPreferences.setMockInitialValues({'languageCode': lang}); // dựng giao diện là đọc lại ngôn ngữ đã lưu
      await speak(t, lang);
      await floor(t, PosSellProfile.roomHourly, [_res('Phòng 3', status: 'Holding', guests: 2)], () async {
        await shot(t, 'thieu-gio-$lang');
        final label = find.text(tr('Thiếu SP giờ'));
        expect(label, findsOneWidget);
        expect(t.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse, reason: '$lang: nhãn bị cắt');
        expect(t.takeException(), isNull, reason: lang);
      });
    }
  });

  for (final (profile, seat) in [
    (PosSellProfile.restaurant, 'bàn'),
    (PosSellProfile.roomHourly, 'phòng'),
    (PosSellProfile.salon, 'ghế'),
  ]) {
    testWidgets('Trả về trống ngành ${profile.name}: hộp hỏi và thông báo đủ câu, gọi là $seat', (t) async {
      final cap = '${seat[0].toUpperCase()}${seat.substring(1)}';
      final say = NotificationOverlayManager();
      final marks = RegExp('[ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ]', caseSensitive: false);
      final table = RegExp('table|테이블|テーブル|桌', caseSensitive: false);
      Map<String, Object?> busy(int n, {int bills = 1}) => {
            ..._res('$cap $n', status: 'Occupied', guests: 4, subtotal: 212000, lines: 6),
            'id': 't$n', 'openOrderId': 'o$n', 'openSessionId': 's$n', 'draftBillCount': bills,
          };

      /// Chữ trong hộp đang mở: tiêu đề rồi nội dung.
      List<String> dialog() {
        final box = t.widget<AlertDialog>(find.byType(AlertDialog));
        return [(box.title! as Text).data!, (box.content! as Text).data!];
      }

      /// Câu của ngôn ngữ [lang]: hết chữ Việt, đủ chỗ điền số, quán không có bàn thì không nhắc tới bàn.
      void clean(String lang, Iterable<String> texts) {
        for (final s in texts) {
          final own = s.replaceAll(RegExp('$cap \\d'), '').replaceAll(' đ', '');
          expect(own, isNot(contains('{0}')), reason: '$lang: $s');
          if (lang != 'vi') expect(marks.hasMatch(own), isFalse, reason: '$lang còn chữ Việt: $s');
          if (lang != 'vi' && seat != 'bàn') expect(table.hasMatch(own), isFalse, reason: '$lang gọi $seat là bàn: $s');
        }
      }

      for (final lang in languages) {
        await floor(t, profile, [busy(3, bills: 2), busy(4), _res('$cap 5')], refuse: const {'/o4': 'Không trả được bàn còn món.'}, () async {
          await speak(t, lang);

          // Một ô, qua menu «⋯» và mật khẩu chủ quán.
          await openMenu(t, '$cap 3');
          final free = find.text(posResourceText('Trả về bàn trống', seat));
          await t.ensureVisible(free);
          await t.pump(const Duration(milliseconds: 300));
          await t.tap(free);
          await settle(t, 6);
          await t.enterText(find.byType(TextField), '123456');
          await t.tap(find.text(tr('Xác nhận')));
          await settle(t, 6);
          await shot(t, 'tra-mot-${profile.name}-$lang');
          if (lang == 'vi') {
            expect(dialog(), [
              'Trả $cap 3 về trống?',
              '$cap còn 6 món · 212.000 đ · 2 hóa đơn.\nXóa đơn tạm, không thu tiền, đóng phiên.',
            ]);
          }
          expect(dialog().join(' '), allOf(contains('$cap 3'), contains('6'), contains('212.000 đ'), contains('2')));
          clean(lang, dialog());
          await t.tap(find.text(tr('Huỷ')));
          await settle(t, 6);

          // Cả quán: một ô máy chủ không cho trả.
          t.state<PosResourceFloorScreenState>(find.byType(PosResourceFloorScreen)).returnAllTablesToEmpty(requireOwnerPassword: false);
          await settle(t, 6);
          await shot(t, 'tra-het-${profile.name}-$lang');
          if (lang == 'vi') {
            expect(dialog(), [
              'Trả hết $seat về trống?',
              '2 $seat đang dùng · 2 $seat còn món.\nXóa đơn tạm, không thu tiền, đóng mọi phiên.',
            ]);
          }
          clean(lang, dialog());
          say.clear();
          await t.tap(find.text(tr('Trả hết trống')));
          await settle(t);
          final said = [for (final n in say.notifications) ...[tr(n.title), tr(n.message)]];
          if (lang == 'vi') {
            expect(said, containsAll(['Trả $seat chưa xong', 'Đã trả 1 $seat · 1 $seat lỗi. Thử lại $seat còn món.']));
          }
          clean(lang, said);
          say.clear();
          await speak(t, 'vi');
        });
      }
    });
  }

  testWidgets('Quán vừa karaoke vừa bi-a: mỗi ô gọi theo tên của nó', (t) async {
    await floor(t, PosSellProfile.roomHourly, [
      {..._res('Phòng 1', status: 'Occupied', guests: 2, subtotal: 100000, lines: 1), 'resourceKind': 'Room'},
      _res('Bàn bi-a 1', status: 'Occupied', guests: 2, subtotal: 50000, lines: 1),
    ], size: const Size(390, 844), () async {
      for (final (name, noun, other) in [('Bàn bi-a 1', 'bàn', 'phòng'), ('Phòng 1', 'phòng', 'bàn')]) {
        await openMenu(t, name);
        await shot(t, 'lan-lon-$noun');
        expect(find.text('Chuyển $noun', skipOffstage: false), findsOneWidget);
        expect(find.text('Gộp $noun vào đây', skipOffstage: false), findsOneWidget);
        expect(find.text('Chuyển $other', skipOffstage: false), findsNothing);
        Navigator.of(t.element(find.byType(BottomSheet))).pop();
        await settle(t, 6);
      }
    });
  });

  testWidgets('Mở sơ đồ xong thì phiếu in biết ô nào là phòng, ô nào là bàn, kể cả lúc mất mạng', (t) async {
    void printed() {
      expect(formatPosTableOneLine(areaName: 'Tầng 1', tableName: 'VIP 3'), 'Phòng: VIP 3    Khu: Tầng 1');
      expect(formatPosTableOneLine(areaName: 'Tầng 1', tableName: '05'), 'Bàn: 05    Khu: Tầng 1');
    }

    await floor(t, PosSellProfile.roomHourly, [{..._res('VIP 3'), 'resourceKind': 'Room'}, _res('05')], () async => printed());
    posKnownResources = const []; // mở lại app lúc mất mạng: chỉ còn sơ đồ đã lưu trên máy
    await floor(t, PosSellProfile.roomHourly, const [],
        refuse: const {'/service-areas': 'mất mạng', '/service-resources': 'mất mạng'}, () async {
      expect(find.text('VIP 3'), findsWidgets);
      printed();
    });
  });
}
