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
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';

/// Khung chung cho bài thử một màn POS đứng riêng: máy chủ giả trả lời theo đuôi đường dẫn, tài khoản Admin, phông thật.

typedef FakeAnswer = Object? Function(http.Request rq);

/// Máy chủ báo lỗi với câu [message].
class FakeError {
  const FakeError(this.message, [this.code = 400]);
  final String message;
  final int code;
}

class FakePosServer {
  /// Khóa là đuôi đường dẫn; khóa dài được xét trước. Đường không khai thì trả danh sách rỗng.
  FakePosServer(this.answers);
  final Map<String, FakeAnswer> answers;

  /// Mọi lệnh đã nhận, dạng «POST /api/pos/…».
  final calls = <String>[];
  final requests = <http.Request>[];

  /// Thân JSON của các lệnh có đuôi [suffix], theo thứ tự nhận.
  List<Map<String, dynamic>> bodies(String suffix) => [
        for (final r in requests)
          if (r.url.path.endsWith(suffix) && r.body.startsWith('{')) Map<String, dynamic>.from(jsonDecode(r.body) as Map),
      ];

  late final client = MockClient((rq) async {
    requests.add(rq);
    calls.add('${rq.method} ${rq.url.path}');
    final keys = answers.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
    final hit = keys.where((k) => rq.url.path.endsWith(k));
    final data = hit.isEmpty ? const <Object?>[] : answers[hit.first]!(rq);
    final error = data is FakeError ? data : null;
    return http.Response(
      jsonEncode({
        'isSuccess': error == null,
        if (error != null) 'message': error.message,
        'data': error == null ? data : null,
      }),
      error?.code ?? 200,
      headers: {'content-type': 'application/json; charset=utf-8', 'date': HttpDate.format(DateTime.now().toUtc())},
    );
  });
}

class FakeAuth extends AuthProvider {
  FakeAuth({this.role = 'Admin', this.modules = const ['PosSell', 'PosProducts', 'PosCustomers', 'PosSaleOrders']});
  final String role;
  final List<String> modules;
  @override
  User? get user => User(
      id: 'u1', employeeId: 'e1', email: 'admin@caphemoc.vn', fullName: 'Nguyễn Văn An', role: role, storeId: 's1', allowedModules: modules);
  @override
  User? get currentUser => user;
  @override
  String get userRole => role;
}

Future<void> loadPosFonts() async {
  final font = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    font.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
  }
  await font.load();
  final icons = File('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (icons.existsSync()) {
    await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
  }
}

/// Cho khung hình và máy chủ giả chạy tới khi yên (đồng hồ giả).
Future<void> settle(WidgetTester t, [int n = 12]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Đặt POS_SHOT_DIR để lưu ảnh từng bước (xem lại khi sửa giao diện).
Future<void> shot(WidgetTester t, String name) async {
  final dir = Platform.environment['POS_SHOT_DIR'];
  if (dir == null) return;
  await t.runAsync(() async {
    final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
    final img = await layer.toImage(Offset.zero & t.view.physicalSize);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

/// Dựng [screen] với máy chủ giả [server], chạy [body], rồi gỡ màn và cho mọi hẹn giờ chạy hết.
Future<void> withPosScreen(
  WidgetTester t,
  FakePosServer server,
  Widget screen,
  Future<void> Function() body, {
  Size size = const Size(1280, 900),
  FakeAuth? auth,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => Directory.systemTemp.createTempSync('sbox_man').path);
  t.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('com.sboxhrm/sunmi_scanner'), MockStreamHandler.inline(onListen: (_, __) {}));
  final who = auth ?? FakeAuth();
  await http.runWithClient(() async {
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: who),
        ChangeNotifierProvider(create: (_) => PermissionProvider()..loadPermissions(role: who.role)),
      ],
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
        home: screen,
      ),
    ));
    await settle(t);
    try {
      await body();
    } finally {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 40));
    }
  }, () => server.client);
}
