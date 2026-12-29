import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_kds_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_resource_words.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';

/// Màn bếp chạy bằng tài khoản bếp, không xem được sơ đồ: máy chủ gửi kèm ngành và loại ô thì mới gọi đúng phòng / ghế.

class _Auth extends AuthProvider {
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'bep@karaoke.vn', fullName: 'Bếp', role: 'Admin', storeId: 's1',
      allowedModules: const ['PosKds']);
}

Map<String, Object?> _ticket(String id, String? table, String? area) => {
      'orderId': id, 'orderNo': 'HD0$id', 'tableName': table, 'areaName': area, 'status': 'queued',
      'orderType': table == null ? 'takeaway' : 'dine_in',
      'sentAt': DateTime.now().toUtc().toIso8601String(),
      'items': [
        {
          'id': 'l$id', 'productId': 'p1', 'productName': 'Mì xào', 'qty': 1, 'sentQty': 1, 'status': 'queued',
          'sentAt': DateTime.now().toUtc().toIso8601String(),
        },
      ],
    };

Map<String, Object?> _place(String name, String area, String kind) =>
    {'name': name, 'areaName': area, 'resourceKind': kind};

/// Mở màn bếp theo bàn. [stations] = null là mất mạng. Trả về những câu loa đã đọc.
Future<List<String>> _board(WidgetTester t, {required Map<String, Object?>? stations,
    required List<Map<String, Object?>> tickets, Map<String, Object> prefs = const {}, Size size = const Size(1280, 800),
    required Future<void> Function() act}) async {
  SharedPreferences.setMockInitialValues({'pos_kds_view': 'table', 'pos_kds_voice_on': false, ...prefs});
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final spoken = <String>[];
  for (final ch in ['flutter_tts', 'com.sboxhrm/tts', 'com.sboxhrm/kds_device', 'dev.fluttercommunity.plus/wakelock_plus']) {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(MethodChannel(ch), (c) async {
      final a = c.arguments;
      switch (c.method) {
        case 'speak' || 'ttsSpeak':
          spoken.add('${a is Map ? a['text'] : a}');
          return ch == 'com.sboxhrm/kds_device' ? true : 1;
        case 'isLanguageAvailable':
          return true;
        case 'setLanguage':
          return 1;
        case 'ttsEngines':
          return {
            'engines': [{'package': 'com.google.android.tts', 'vi': true, 'offline': true, 'isDefault': true}],
          };
      }
      return null;
    });
  }
  Future<void> settle([int frames = 14]) async {
    for (var i = 0; i < frames; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
        ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: 'Admin')),
      ],
      child: MaterialApp(
        theme: ThemeProvider().lightTheme,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('vi')],
        home: const PosKdsScreen(),
      ),
    ));
    await settle();
    await act();
    await settle();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 12));
  }, () => MockClient((rq) async {
        if (stations == null) throw const SocketException('mất mạng');
        final Object data = rq.url.path.endsWith('/kds/stations')
            ? stations
            : rq.url.path.endsWith('/kds/tickets')
                ? {'tickets': tickets}
                : const [];
        return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200,
            headers: {'content-type': 'application/json; charset=utf-8'});
      }));
  expect(t.takeException(), isNull);
  return spoken;
}

void main() {
  // Phông thật của app: đo bề rộng chữ như trên máy.
  setUpAll(() async {
    final font = FontLoader('BeVietnamPro');
    for (final w in const ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
      font.addFont(Future.value(ByteData.sublistView(File('assets/fonts/BeVietnamPro-$w.ttf').readAsBytesSync())));
    }
    await font.load();
  });
  tearDown(() {
    PosSellSettingsHelper.lastProfile = null;
    posKnownResources = const [];
  });

  for (final (profile, kind, name, area, noun, spoken) in const [
    ('RoomHourly', 'Room', 'P.101', 'Tầng 1', 'phòng', 'phòng 101 - Khu Tầng 1'),
    ('RoomHourly', 'Room', 'Phòng VIP 1', 'Khu VIP', 'phòng', 'Phòng VIP 1 - Khu VIP'),
    // Quán bi-a: chung ngành với karaoke nhưng ô là bàn.
    ('RoomHourly', 'Table', '05', 'Sảnh', 'bàn', 'bàn 05 - Khu Sảnh'),
    ('Hotel', 'Table', '201', '', 'phòng', 'phòng 201'),
    ('Salon', 'Chair', '3', '', 'ghế', 'ghế 3'),
    ('Restaurant', 'Table', 'Bàn 05', 'Sân vườn', 'bàn', 'bàn 05 - Khu Sân vườn'),
  ]) {
    testWidgets('Ngành $profile, ô «$name»: màn bếp ghi $noun, loa đọc «$spoken»', (t) async {
      final said = await _board(t,
          stations: {'stations': [], 'sellProfile': profile, 'places': [_place(name, area, kind)]},
          tickets: [_ticket('1', name, area)], act: () async {
        final title = '${noun[0].toUpperCase()}${noun.substring(1)}';
        expect(find.text('Theo $noun'), findsOneWidget);
        expect(find.text('$title chưa làm món nào (1)'), findsOneWidget);
        expect(find.text('Tại $noun'), findsOneWidget);
        await t.tap(find.byTooltip('Đọc $noun này'));
      });
      expect(said.join('. '), startsWith('Đọc lại $spoken'));
    });
  }

  testWidgets('Quán có cả phòng lẫn bàn bi-a: thẻ nào gọi theo ô đó; đơn mang về đọc là đơn', (t) async {
    final said = await _board(t, stations: {
      'stations': [],
      'sellProfile': 'RoomHourly',
      'places': [_place('01', 'Karaoke', 'Room'), _place('01', 'Bi-a', 'Table')],
    }, tickets: [_ticket('1', '01', 'Karaoke'), _ticket('2', '01', 'Bi-a'), _ticket('3', null, null)], act: () async {
      expect(find.text('Theo phòng'), findsOneWidget);
      expect(find.text('Tại phòng'), findsOneWidget);
      expect(find.text('Tại bàn'), findsOneWidget);
      expect(find.byTooltip('Đọc bàn này'), findsOneWidget);
      // Nút loa trên cùng đọc cả hàng đợi.
      await t.tap(find.byTooltip('Đọc bàn này'));
    });
    expect(said.join('. '), startsWith('Đọc lại bàn 01 - Khu Bi-a'));
  });

  testWidgets('Máy bếp mở lên lúc mất mạng: gọi tên ô như lần trước', (t) async {
    final places = {'sellProfile': 'Hotel', 'places': [_place('201', 'Tầng 2', 'Room')]};
    await _board(t, stations: {'stations': [], ...places}, tickets: [_ticket('1', '201', 'Tầng 2')], act: () async {});
    final saved = (await SharedPreferences.getInstance()).getString('pos_kds_places_v1');
    expect(jsonDecode(saved!), places);

    PosSellSettingsHelper.lastProfile = null;
    posKnownResources = const [];
    await _board(t, stations: null, tickets: const [], prefs: {
      'pos_kds_places_v1': saved,
      'pos_kds_ticket_cache_v1': jsonEncode({'scope': '||', 'at': '2026-12-29T10:00:00', 'tickets': [_ticket('1', '201', 'Tầng 2')]}),
    }, act: () async {
      expect(find.text('Theo phòng'), findsOneWidget);
      expect(find.byTooltip('Đọc phòng này'), findsOneWidget);
    });
  });

  testWidgets('Máy chủ cũ không gửi loại ô: ghi «bàn» như trước', (t) async {
    await _board(t, stations: {'stations': []}, tickets: [_ticket('1', '201', 'Tầng 2')], act: () async {
      expect(find.text('Theo bàn'), findsOneWidget);
      expect(find.byTooltip('Đọc bàn này'), findsOneWidget);
    });
  });

  for (final size in const [Size(1366, 768), Size(1024, 552), Size(412, 840), Size(360, 640)]) {
    testWidgets('Chữ «phòng» dài hơn «bàn» vẫn vừa màn ${size.width.round()}×${size.height.round()}', (t) async {
      await _board(t,
          size: size,
          stations: {'stations': [], 'sellProfile': 'RoomHourly', 'places': [_place('P.101', 'Tầng 1', 'Room')]},
          tickets: [_ticket('1', 'P.101', 'Tầng 1')], act: () async {
        expect(find.text('Theo phòng'), findsOneWidget);
      });
    });
  }
}
