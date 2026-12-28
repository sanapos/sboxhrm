import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/login_screen.dart';
import 'package:zkteco_flutter_client/services/app_lock.dart';
import 'package:zkteco_flutter_client/services/biometric_auth.dart';
import 'package:zkteco_flutter_client/services/biometric_login_service.dart';
import 'package:zkteco_flutter_client/widgets/biometric_lock_gate.dart';
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/quick_login_offer_host.dart';
import 'package:zkteco_flutter_client/widgets/quick_login_tiles.dart';

class _Sensor implements BiometricAuth {
  BiometricReadiness ready = BiometricReadiness.ready;
  BiometricOutcome next = BiometricOutcome.success;
  int asked = 0;

  @override
  Future<BiometricReadiness> readiness() async => ready;

  @override
  Future<bool> fingerprintOnly() async => false;

  @override
  Future<BiometricOutcome> authenticate(
      {required String reason, required String androidTitle, required String androidCancel}) async {
    asked++;
    return next;
  }
}

String _jwt(String email) {
  String part(Map<String, dynamic> m) => base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  final exp = DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000;
  return '${part({'alg': 'none'})}.${part({
        'sub': 'u1', 'nameid': 'u1', 'email': email, 'role': 'Manager', 'storeId': 's1', 'exp': exp,
      })}.x';
}

/// Cả luồng như trong app thật: màn che → trang gốc (đăng nhập hoặc màn chính).
void main() {
  final bio = BiometricLoginService.instance;
  final lock = AppLock.instance;
  late _Sensor sensor;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    biometricAuth = sensor = _Sensor();
    bio
      ..autoPromptAllowed = true
      ..pendingOffer.value = null;
    lock.unlock();
  });
  tearDown(() => biometricAuth = null);

  http.Client api() => MockClient((req) async {
        final body = switch (req.url.path.toLowerCase()) {
          final p when p.contains('login') => {
              'isSuccess': true,
              'data': {'accessToken': _jwt('an@x.vn'), 'refreshToken': 'r'}
            },
          _ => {'isSuccess': true, 'data': <String, dynamic>{}},
        };
        return http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json; charset=utf-8'});
      });

  Future<void> run(WidgetTester t, Future<void> Function(AuthProvider auth) body, {bool signedIn = false}) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    t.view.physicalSize = const Size(720, 1440);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await http.runWithClient(() async {
      final auth = AuthProvider();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      if (signedIn) {
        auth.debugSetUser(User(
            id: 'u1', employeeId: 'e1', email: 'an@x.vn', fullName: 'Chủ quán An', role: 'Manager', storeId: 's1'));
      }
      await t.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ],
        child: MaterialApp(
          builder: (_, child) => BiometricLockGate(child: NotificationOverlay(child: child!)),
          home: QuickLoginOfferHost(
            child: Selector<AuthProvider, bool>(
              selector: (_, a) => a.isAuthenticated,
              builder: (_, ok, __) => ok ? const _Home() : const LoginScreen(),
            ),
          ),
        ),
      ));
      await body(auth);
      await t.pumpWidget(const SizedBox());
      // Hẹn giờ 35 giây của FCM và của thông báo nổi.
      await t.pump(const Duration(minutes: 1));
      auth.dispose();
    }, api);
    debugDefaultTargetPlatformOverride = null;
  }

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> enableFor(String email) async {
    await bio.enable(storeCode: 's', email: email, password: 'p1');
    await bio.rememberIdentity(storeCode: 's', email: email);
    sensor.asked = 0;
  }

  testWidgets('dang nhap mat khau xong vao man chinh roi moi hien loi moi bat', (t) async {
    await run(t, (auth) async {
      await settle(t);
      await t.enterText(find.byKey(const ValueKey('login-store')), 's');
      await t.enterText(find.byKey(const ValueKey('login-email')), 'an@x.vn');
      await t.enterText(find.byType(TextFormField).last, 'p@ss123');
      final submit = find.widgetWithText(FilledButton, 'Đăng nhập');
      await t.ensureVisible(submit);
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(submit);
      await settle(t, 30);
      expect(find.text('MÀN CHÍNH'), findsOneWidget);
      expect(find.text('Bật'), findsOneWidget, reason: 'trước đây hộp mời không bao giờ hiện');
      await t.tap(find.text('Bật'));
      await settle(t);
      expect(sensor.asked, 1);
      expect((await bio.savedAccount())?.email, 'an@x.vn');
      expect(bio.pendingOffer.value, isNull);
    });
  });

  testWidgets('mo lai app khi con phien: khoa truoc, dung moi vao', (t) async {
    await enableFor('an@x.vn');
    sensor.next = BiometricOutcome.lockedOut;
    await lock.prepare();
    await run(t, signedIn: true, (auth) async {
      await settle(t);
      expect(find.text('SBOX đang khóa'), findsOneWidget);
      expect(find.text('MÀN CHÍNH'), findsNothing, reason: 'không được lộ số liệu');
      expect(sensor.asked, 1, reason: 'chỉ tự hỏi một lần, không hỏi lặp');
      expect(find.textContaining('Quét sai nhiều lần'), findsOneWidget);

      await t.binding.handlePopRoute();
      await settle(t, 2);
      expect(find.text('SBOX đang khóa'), findsOneWidget, reason: 'nút Quay lại không gỡ được màn khóa');

      sensor.next = BiometricOutcome.success;
      await t.tap(find.text('Mở khóa'));
      await settle(t);
      expect(find.text('MÀN CHÍNH'), findsOneWidget);
    });
  });

  testWidgets('mo khoa xong quay lai dung cho dang lam; dung mat khau thi ve man dang nhap', (t) async {
    await enableFor('an@x.vn');
    await run(t, signedIn: true, (auth) async {
      await settle(t);
      await t.tap(find.text('MÀN CHÍNH'));
      await t.pump();
      expect(find.text('đã bấm 1'), findsOneWidget);

      Future<void> goAway() async {
        final t0 = DateTime(2026, 12, 27, 8);
        lock.now = () => t0;
        lock.didChangeAppLifecycleState(AppLifecycleState.hidden);
        await settle(t, 2);
        lock.now = () => t0.add(const Duration(minutes: 10));
        lock.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await settle(t);
      }

      await goAway();
      expect(sensor.asked, 1);
      expect(find.text('đã bấm 1'), findsOneWidget, reason: 'giữ nguyên trạng thái');

      sensor.next = BiometricOutcome.canceled;
      await goAway();
      expect(find.text('Đã hủy xác thực.'), findsOneWidget);
      await t.tap(find.text('Dùng mật khẩu'));
      await t.pump();
      await t.tap(find.text('Đăng xuất để nhập mật khẩu'));
      await settle(t, 60);
      expect(auth.isAuthenticated, isFalse);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.text('SBOX đang khóa'), findsNothing);
    });
  });

  testWidgets('vua dang xuat thi khong tu hoi; nut nam tren dau va bao ly do khi huy', (t) async {
    await enableFor('an@x.vn');
    await run(t, signedIn: true, (auth) async {
      await settle(t);
      await t.runAsync(auth.logout);
      await settle(t, 40);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(sensor.asked, 0, reason: 'trước đây 2 giây sau tự hỏi rồi vào lại tài khoản vừa thoát');

      final button = find.text('Đăng nhập bằng vân tay / khuôn mặt');
      expect(button.hitTestable(), findsOneWidget, reason: 'phải thấy ngay trên màn 720×1440, không cần cuộn');
      sensor.next = BiometricOutcome.canceled;
      await t.tap(button);
      await settle(t);
      expect(find.text('Đã hủy xác thực.'), findsOneWidget);
      expect(auth.isAuthenticated, isFalse);

      sensor.next = BiometricOutcome.success;
      await t.tap(button);
      await settle(t, 30);
      expect(find.text('MÀN CHÍNH'), findsOneWidget);
    });
  });

  testWidgets('phien het han: bao ly do va duoc tu hoi de vao lai', (t) async {
    await enableFor('an@x.vn');
    sensor.next = BiometricOutcome.canceled;
    await run(t, signedIn: true, (auth) async {
      await settle(t);
      await t.runAsync(() => auth.logout(allowQuickLogin: true));
      await settle(t, 40);
      expect(sensor.asked, 1);
    });
  });

  testWidgets('dong Cai dat luon hien va noi ro vi sao chua bat duoc', (t) async {
    await bio.rememberIdentity(storeCode: 's', email: 'an@x.vn');
    Future<void> show() async {
      await t.pumpWidget(ChangeNotifierProvider(
        create: (_) => AuthProvider(),
        child: MaterialApp(home: Scaffold(body: QuickLoginTiles(key: UniqueKey()))),
      ));
      await settle(t, 3);
    }

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final (ready, text) in [
      (BiometricReadiness.noHardware, 'Máy này không có cảm biến vân tay / khuôn mặt.'),
      (BiometricReadiness.oldAndroid, 'Cần Android 9 trở lên.'),
    ]) {
      sensor.ready = ready;
      await show();
      expect(find.text(text), findsOneWidget);
      expect(t.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    }
    sensor.ready = BiometricReadiness.notEnrolled;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await show();
    expect(find.textContaining('quyền Face ID của app đang tắt'), findsOneWidget);

    // Đang bật thì vẫn tắt được dù cảm biến vừa bị gỡ, và có thêm công tắc khóa app.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await enableFor('an@x.vn');
    await show();
    expect(find.textContaining('máy không còn vân tay'), findsOneWidget);
    sensor.ready = BiometricReadiness.ready;
    await show();
    expect(find.text('Đang bật trên máy này'), findsOneWidget);
    sensor.ready = BiometricReadiness.notEnrolled;
    await show();
    expect(find.text('Khóa khi mở lại app'), findsOneWidget);
    await t.tap(find.byType(Switch).first);
    await settle(t, 3);
    expect(await bio.savedAccount(), isNull);

    // Máy bếp ghép bằng mã.
    sensor.ready = BiometricReadiness.ready;
    await bio.rememberIdentity(storeCode: '', email: '');
    await show();
    expect(find.textContaining('Máy ghép bằng mã'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(minutes: 1));
    debugDefaultTargetPlatformOverride = null;
  });
}

class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  int n = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          const SizedBox(height: 60),
          TextButton(onPressed: () => setState(() => n++), child: const Text('MÀN CHÍNH')),
          Text('đã bấm $n'),
        ]),
      );
}
