import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:local_auth_platform_interface/local_auth_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/services/app_lock.dart';
import 'package:zkteco_flutter_client/services/biometric_auth.dart';
import 'package:zkteco_flutter_client/services/biometric_auth_local.dart';
import 'package:zkteco_flutter_client/services/biometric_login_service.dart';

class _FakeLocalAuth extends LocalAuthPlatform {
  bool allow = true;
  bool hardware = true;
  List<BiometricType> enrolled = [BiometricType.strong];
  LocalAuthExceptionCode? fail;
  int prompts = 0;

  @override
  Future<bool> authenticate({
    required String localizedReason,
    required Iterable<AuthMessages> authMessages,
    AuthenticationOptions options = const AuthenticationOptions(),
  }) async {
    prompts++;
    if (fail != null) throw LocalAuthException(code: fail!);
    if (!allow) throw const LocalAuthException(code: LocalAuthExceptionCode.userCanceled);
    return true;
  }

  @override
  Future<bool> deviceSupportsBiometrics() async => hardware;

  @override
  Future<List<BiometricType>> getEnrolledBiometrics() async => enrolled;

  @override
  Future<bool> isDeviceSupported() async => true;

  @override
  Future<bool> stopAuthentication() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bio = BiometricLoginService.instance;
  late _FakeLocalAuth auth;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    auth = _FakeLocalAuth();
    LocalAuthPlatform.instance = auth;
    // Lớp đọc cảm biến nay được gắn từ điểm vào (bản SBOX Bán Hàng không gắn).
    biometricAuth = LocalAuthBiometric();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    biometricAuth = null;
  });

  test('bật sau khi xác thực → Face ID trả lại đúng mật khẩu', () async {
    expect(await bio.isAvailable(), isTrue);
    expect(
        await bio.enable(storeCode: 'sanapos', email: 'an@x.vn', password: 'p@ss123'),
        BiometricOutcome.success);

    final acc = await bio.accountForCurrentServer();
    expect(acc, isNotNull);
    expect(acc!.server, ApiService.baseUrl);
    expect(acc.sameAs(ApiService.baseUrl, 'SANAPOS', 'AN@x.vn'), isTrue);
    expect((await bio.unlockPassword(acc, 'r')).password, 'p@ss123');
    expect(auth.prompts, 2);
  });

  test('hủy Face ID → không lưu, không trả mật khẩu', () async {
    auth.allow = false;
    expect(
        await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p@ss123'),
        BiometricOutcome.canceled);
    expect(await bio.savedAccount(), isNull);

    auth.allow = true;
    await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p@ss123');
    auth.allow = false;
    final acc = (await bio.savedAccount())!;
    expect(await bio.unlockPassword(acc, 'r'), (password: null, outcome: BiometricOutcome.canceled));
    // Hủy không làm mất cài đặt.
    expect(await bio.savedAccount(), isNotNull);
  });

  test('máy chưa dùng được → biết rõ vì sao', () async {
    auth.enrolled = [];
    expect(await bio.isAvailable(), isFalse);
    expect(await bio.readiness(), BiometricReadiness.notEnrolled);
    auth.hardware = false;
    expect(await bio.readiness(), BiometricReadiness.noHardware);
  });

  test('Android 8 trở xuống → không mời (hộp vân tay cũ đòi giao diện AppCompat, có thể văng)', () async {
    for (final (sdk, want) in [(26, BiometricReadiness.oldAndroid), (27, BiometricReadiness.oldAndroid), (28, BiometricReadiness.ready)]) {
      biometricAuth = LocalAuthBiometric(androidSdk: () async => sdk);
      expect(await bio.readiness(), want, reason: 'sdk $sdk');
    }
  });

  test('mỗi lỗi có một câu báo riêng', () async {
    final seen = <String>{};
    for (final (code, want) in [
      (LocalAuthExceptionCode.userCanceled, BiometricOutcome.canceled),
      (LocalAuthExceptionCode.temporaryLockout, BiometricOutcome.lockedOut),
      (LocalAuthExceptionCode.biometricLockout, BiometricOutcome.lockedUntilUnlock),
      (LocalAuthExceptionCode.noBiometricsEnrolled, BiometricOutcome.notEnrolled),
      (LocalAuthExceptionCode.systemCanceled, BiometricOutcome.interrupted),
      (LocalAuthExceptionCode.unknownError, BiometricOutcome.failed),
    ]) {
      auth.fail = code;
      final got = await bio.authenticate('r');
      expect(got, want);
      expect(bio.outcomeMessage(got), isNotEmpty);
      expect(seen.add(bio.outcomeMessage(got)), isTrue);
    }
    expect(bio.outcomeMessage(BiometricOutcome.success), isEmpty);
  });

  test('đổi mật khẩu chỉ cập nhật đúng tài khoản đã bật', () async {
    await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'old-pass');
    await bio.updatePasswordIfEnabled(
        storeCode: 's', email: 'other@x.vn', password: 'wrong');
    final acc = (await bio.savedAccount())!;
    expect((await bio.unlockPassword(acc, 'r')).password, 'old-pass');

    await bio.updatePasswordIfEnabled(
        storeCode: 'S', email: 'E@x.vn', password: 'new-pass');
    expect((await bio.unlockPassword(acc, 'r')).password, 'new-pass');
  });

  test('mất mật khẩu trong kho bảo mật → tự tắt', () async {
    await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p@ss123');
    final acc = (await bio.savedAccount())!;
    FlutterSecureStorage.setMockInitialValues({});
    expect(await bio.unlockPassword(acc, 'r'), (password: null, outcome: BiometricOutcome.dataLost));
    expect(await bio.savedAccount(), isNull);
  });

  test('«Để sau» chỉ áp dụng cho tài khoản đó', () async {
    await bio.markDeclined('s', 'e@x.vn');
    expect(await bio.wasDeclined('S', 'E@X.VN'), isTrue);
    expect(await bio.wasDeclined('s', 'khac@x.vn'), isFalse);
  });

  test('web không hỗ trợ / tắt xóa sạch', () async {
    await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p@ss123');
    await bio.disable();
    expect(await bio.savedAccount(), isNull);
  });

  group('mời bật sau khi đăng nhập bằng mật khẩu', () {
    setUp(() => bio.pendingOffer.value = null);

    test('Android: có lời mời; đã bật rồi thì chỉ cập nhật mật khẩu', () async {
      await bio.afterPasswordLogin(storeCode: 's', email: 'e@x.vn', password: 'p1');
      expect(bio.pendingOffer.value?.email, 'e@x.vn');
      expect(bio.pendingOffer.value?.replaces, isNull);

      await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p1');
      await bio.afterPasswordLogin(storeCode: 's', email: 'e@x.vn', password: 'p2');
      expect(bio.pendingOffer.value, isNull);
      expect((await bio.unlockPassword((await bio.savedAccount())!, 'r')).password, 'p2');

      await bio.afterPasswordLogin(storeCode: 's', email: 'khac@x.vn', password: 'p');
      expect(bio.pendingOffer.value?.replaces, 'e@x.vn', reason: 'báo sẽ thay tài khoản người trước');
    });

    test('đã bấm «Để sau», máy chưa cài, hoặc iOS → không mời', () async {
      await bio.markDeclined('s', 'e@x.vn');
      await bio.afterPasswordLogin(storeCode: 's', email: 'e@x.vn', password: 'p');
      expect(bio.pendingOffer.value, isNull);

      auth.enrolled = [];
      await bio.afterPasswordLogin(storeCode: 's', email: 'b@x.vn', password: 'p');
      expect(bio.pendingOffer.value, isNull);

      auth.enrolled = [BiometricType.face];
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await bio.afterPasswordLogin(storeCode: 's', email: 'c@x.vn', password: 'p');
      expect(bio.pendingOffer.value, isNull);
    });
  });

  group('khóa khi mở lại app', () {
    final lock = AppLock.instance;
    var clock = DateTime(2026, 12, 27, 8);

    setUp(() {
      lock.unlock();
      clock = DateTime(2026, 12, 27, 8);
      lock.now = () => clock;
    });

    Future<void> away(Duration d) async {
      lock.didChangeAppLifecycleState(AppLifecycleState.hidden);
      lock.didChangeAppLifecycleState(AppLifecycleState.paused);
      clock = clock.add(d);
      lock.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueue();
    }

    Future<void> signIn(String email) => bio.rememberIdentity(storeCode: 's', email: email);

    test('khóa khi mở app và sau 5 phút ở nền, không khóa khi ra ngoài một lát', () async {
      await signIn('e@x.vn');
      expect(await bio.shouldLock(), isFalse, reason: 'chưa bật');
      await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p');
      expect(await bio.shouldLock(), isTrue);

      await away(const Duration(minutes: 4));
      expect(lock.locked, isFalse);
      await away(const Duration(minutes: 6));
      expect(lock.locked, isTrue);
      lock.unlock();
      await away(const Duration(hours: -1));
      expect(lock.locked, isTrue, reason: 'chỉnh lùi giờ máy không né được');
    });

    test('tắt «Khóa khi mở lại app», người khác đăng nhập, hoặc máy ghép bằng mã → không khóa', () async {
      await signIn('e@x.vn');
      await bio.enable(storeCode: 's', email: 'e@x.vn', password: 'p');
      await bio.setLockEnabled(false);
      expect(await bio.shouldLock(), isFalse);
      await bio.setLockEnabled(true);
      await signIn('khac@x.vn');
      expect(await bio.shouldLock(), isFalse);
      await bio.rememberIdentity(storeCode: '', email: '');
      expect(await bio.shouldLock(), isFalse);
      expect((await bio.lastLoginIdentity()).email, isEmpty);
    });
  });

  test('phiên mở từ bản cũ: lấy tài khoản từ thông tin màn đăng nhập đã lưu', () async {
    SharedPreferences.setMockInitialValues({'saved_store_code': 's', 'saved_email': 'e@x.vn'});
    expect(await bio.lastLoginIdentity(), (storeCode: 's', email: 'e@x.vn'));
  });
}
