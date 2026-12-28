import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/app/app_shells.dart';
import 'package:zkteco_flutter_client/config/sbox_app_variant.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_kds_screen.dart';

import 'guide_shots/pos_guide_common.dart';

/// Màn bếp là màn duy nhất của SBOX KDS và của vai Bếp ở app POS / Nhân Viên: phải có lối tới tài khoản và đăng xuất.
///
/// Biến thể app là hằng lúc dựng, nên chạy đủ bằng:
/// `flutter test test/pos_kds_account_menu_test.dart` rồi thêm `--dart-define=SBOX_APP=kds`,
/// `--dart-define=SBOX_APP=staff`, `--dart-define=SBOX_POS_STANDALONE=true`.
void main() {
  setUpAll(() {
    for (final ch in ['flutter_tts', 'wakelock_plus', 'dev.fluttercommunity.plus/wakelock_plus']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
    }
  });
  tearDown(() => AppShells.quickLoginTiles = null);

  for (final role in ['Kitchen', 'Manager']) {
    for (final size in [const Size(390, 800), const Size(1280, 720)]) {
      testWidgets('role $role ${size.width.toInt()}', (t) async {
        final kitchenOnly = SboxAppVariant.kitchenApp ||
            (role == 'Kitchen' && (SboxAppVariant.staffApp || SboxAppVariant.standalonePos));
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        SharedPreferences.setMockInitialValues({});
        AppShells.quickLoginTiles = () => const Text('CHỖ BẬT FACE ID');
        await http.runWithClient(() async {
          final auth = AuthProvider()
            ..debugSetUser(User(
              id: 'u1', employeeId: 'e1', email: 'bep@quan.vn', fullName: 'Bếp', role: role, storeId: 's1',
              allowedModules: posGuideModules,
            ));
          await t.pumpWidget(ChangeNotifierProvider<AuthProvider>.value(
            value: auth,
            child: const MaterialApp(home: PosKdsScreen()),
          ));
          Future<void> settle() async {
            for (var i = 0; i < 8; i++) {
              await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
              await t.pump(const Duration(milliseconds: 100));
            }
          }

          await settle();
          await t.tap(find.byType(PopupMenuButton<String>).first);
          await settle();
          final expected = kitchenOnly ? findsOneWidget : findsNothing;
          expect(find.text('Đăng xuất'), expected);
          expect(find.text('Thông tin & tài khoản'), expected);
          if (kitchenOnly) {
            await t.tap(find.text('Thông tin & tài khoản'));
            await settle();
            expect(find.text('CHỖ BẬT FACE ID'), findsOneWidget);
          }
          await t.pumpWidget(const SizedBox());
          await t.pump(const Duration(minutes: 1));
          auth.dispose();
        }, () => posGuideApi((_) => null));
        debugDefaultTargetPlatformOverride = null;
      });
    }
  }
}
