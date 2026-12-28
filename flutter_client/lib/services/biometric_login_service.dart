import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../config/sbox_app_variant.dart';
import 'biometric_auth.dart';
import 'api_service.dart';

/// Tài khoản đã bật đăng nhập bằng Face ID / vân tay trên máy này (không có mật khẩu).
class BiometricAccount {
  const BiometricAccount({
    required this.server,
    required this.storeCode,
    required this.email,
  });

  final String server;

  /// Mã cửa hàng thật gửi lên khi đăng nhập ('' = cổng SuperAdmin/Agent).
  final String storeCode;
  final String email;

  bool sameAs(String server, String storeCode, String email) =>
      this.server == server &&
      this.storeCode.toLowerCase() == storeCode.trim().toLowerCase() &&
      this.email.toLowerCase() == email.trim().toLowerCase();

  Map<String, String> toJson() =>
      {'server': server, 'storeCode': storeCode, 'email': email};

  static BiometricAccount? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final server = raw['server']?.toString() ?? '';
    final email = raw['email']?.toString() ?? '';
    if (server.isEmpty || email.isEmpty) return null;
    return BiometricAccount(
      server: server,
      storeCode: raw['storeCode']?.toString() ?? '',
      email: email,
    );
  }
}

/// Lời mời bật đăng nhập nhanh đang chờ hiện. [replaces]: tài khoản khác đang bật trên máy, sẽ bị thay.
class QuickLoginOffer {
  const QuickLoginOffer({
    required this.storeCode,
    required this.email,
    required this.password,
    this.replaces,
  });

  final String storeCode;
  final String email;
  final String password;
  final String? replaces;
}

/// Đăng nhập nhanh bằng Face ID / Touch ID / vân tay của điện thoại.
///
/// Đăng xuất là thu hồi phiên trên máy chủ, nên muốn vào lại phải có mật khẩu:
/// mật khẩu được giữ trong kho bảo mật của máy (Keychain iOS, Keystore Android),
/// chỉ đọc ra sau khi xác thực sinh trắc học thành công rồi đăng nhập như thường.
/// Không lưu ở SharedPreferences, không đồng bộ iCloud, không gửi đi đâu khác.
///
/// Khi còn phiên (phiên sống tới 30 ngày) thì app mở thẳng, không qua màn đăng nhập: phần hỏi khuôn mặt /
/// vân tay lúc đó do [AppLock] lo, dựa vào [shouldLock].
class BiometricLoginService {
  BiometricLoginService._();
  static final BiometricLoginService instance = BiometricLoginService._();

  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );

  static const String _secretKey = 'sbox_bio_login_secret_v1';
  static const String _accountPref = 'sbox_bio_login_account_v1';
  static const String _declinedPref = 'sbox_bio_login_declined_v1';
  static const String _lockPref = 'sbox_bio_lock_v1';
  static const String _identityPref = 'sbox_login_identity_v1';

  /// Được tự hỏi khuôn mặt / vân tay ở màn đăng nhập hay không: một lần khi mở app, và khi phiên hết hạn.
  /// Vừa bấm Đăng xuất thì không — trước đây app tự hỏi sau 2 giây, quét đúng là vào lại tài khoản vừa thoát.
  bool autoPromptAllowed = true;

  /// Tài khoản vừa đăng nhập bằng mật khẩu, chờ mời bật (hiện sau khi đã vào màn chính). Chỉ nằm trong bộ nhớ.
  final ValueNotifier<QuickLoginOffer?> pendingOffer = ValueNotifier(null);

  bool get platformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Bản app này có đăng nhập bằng khuôn mặt / vân tay hay không (chưa xét tới cảm biến của máy).
  bool get offered => platformSupported && !SboxAppVariant.iosPosApp && biometricAuth != null;

  Future<BiometricReadiness> readiness() async {
    final auth = biometricAuth;
    if (!offered || auth == null) return BiometricReadiness.noHardware;
    try {
      return await auth.readiness();
    } catch (e) {
      debugPrint('BiometricLogin: availability check failed: $e');
      return BiometricReadiness.noHardware;
    }
  }

  /// Máy có cảm biến và đã cài khuôn mặt / vân tay.
  Future<bool> isAvailable() async => await readiness() == BiometricReadiness.ready;

  /// Câu báo cho người dùng khi xác thực không thành công ('' = thành công).
  String outcomeMessage(BiometricOutcome outcome) => switch (outcome) {
        BiometricOutcome.success => '',
        BiometricOutcome.canceled => tr('Đã hủy xác thực.'),
        BiometricOutcome.interrupted => tr('Xác thực bị ngắt giữa chừng. Bấm để thử lại.'),
        BiometricOutcome.lockedOut =>
          tr('Quét sai nhiều lần nên máy tạm khóa. Chờ khoảng 30 giây rồi thử lại, hoặc dùng mật khẩu.'),
        BiometricOutcome.lockedUntilUnlock =>
          tr('Máy đã khóa vân tay / khuôn mặt. Tắt màn hình, mở lại bằng mã PIN của máy rồi thử lại.'),
        BiometricOutcome.notEnrolled =>
          tr('Máy chưa cài vân tay / khuôn mặt. Cài trong phần Cài đặt của máy rồi thử lại.'),
        BiometricOutcome.dataLost => tr('Mật khẩu đã lưu trên máy không còn. Đăng nhập bằng mật khẩu rồi bật lại.'),
        BiometricOutcome.failed => tr('Không xác thực được. Thử lại hoặc dùng mật khẩu.'),
      };

  /// Nhãn nút / công tắc theo loại cảm biến của máy.
  Future<String> loginLabel() async {
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        if (await biometricAuth?.fingerprintOnly() ?? false) {
          return tr('Đăng nhập bằng Touch ID');
        }
      } catch (_) {}
      return tr('Đăng nhập bằng Face ID');
    }
    return tr('Đăng nhập bằng vân tay / khuôn mặt');
  }

  Future<BiometricAccount?> savedAccount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_accountPref);
      if (raw == null || raw.isEmpty) return null;
      return BiometricAccount.fromJson(json.decode(raw));
    } catch (_) {
      return null;
    }
  }

  /// Tài khoản đã bật cho máy chủ đang kết nối (đổi máy chủ thì không hiện nút).
  Future<BiometricAccount?> accountForCurrentServer() async {
    final acc = await savedAccount();
    if (acc == null || acc.server != ApiService.baseUrl) return null;
    return acc;
  }

  Future<BiometricOutcome> authenticate(String reason) async {
    final auth = biometricAuth;
    if (auth == null) return BiometricOutcome.failed;
    try {
      return await auth.authenticate(
        reason: reason,
        androidTitle: tr('Xác thực đăng nhập SBOX'),
        androidCancel: tr('Hủy'),
      );
    } catch (e) {
      debugPrint('BiometricLogin: authenticate error: $e');
      return BiometricOutcome.failed;
    }
  }

  /// Bật cho tài khoản vừa nhập đúng mật khẩu. Hỏi Face ID trước khi lưu.
  Future<BiometricOutcome> enable({
    required String storeCode,
    required String email,
    required String password,
  }) async {
    final outcome = await authenticate(tr('Xác nhận để bật đăng nhập nhanh'));
    if (outcome != BiometricOutcome.success) return outcome;
    return await _write(storeCode: storeCode, email: email, password: password)
        ? BiometricOutcome.success
        : BiometricOutcome.failed;
  }

  /// Gọi ngay sau khi đăng nhập đúng bằng mật khẩu. Không cần màn đăng nhập còn mở: màn đó bị thay bằng màn chính
  /// ngay khung hình kế tiếp nên hộp mời đặt ở đó chưa bao giờ hiện.
  Future<void> afterPasswordLogin({
    required String storeCode,
    required String email,
    required String password,
  }) async {
    pendingOffer.value = null;
    if (!offered || email.trim().isEmpty) return;
    final acc = await savedAccount();
    if (acc != null && acc.sameAs(ApiService.baseUrl, storeCode, email)) {
      // Đã bật cho tài khoản này — giữ mật khẩu mới nhất (vừa đổi trên máy khác).
      await _write(storeCode: storeCode, email: email, password: password);
      return;
    }
    // iOS: không mời bật — hộp tự làm đứng trước hộp Face ID của hệ thống (Apple 5.1.1(iv)).
    // Người dùng bật trong Cài đặt, đúng như câu NSFaceIDUsageDescription.
    if (defaultTargetPlatform == TargetPlatform.iOS) return;
    if (!await isAvailable() || await wasDeclined(storeCode, email)) return;
    pendingOffer.value = QuickLoginOffer(
      storeCode: storeCode,
      email: email,
      password: password,
      replaces: acc?.email,
    );
  }

  /// Cập nhật mật khẩu đã lưu khi người dùng đăng nhập/đổi mật khẩu đúng tài khoản đó.
  Future<void> updatePasswordIfEnabled({
    required String storeCode,
    required String email,
    required String password,
  }) async {
    final acc = await savedAccount();
    if (acc == null || !acc.sameAs(ApiService.baseUrl, storeCode, email)) {
      return;
    }
    await _write(storeCode: storeCode, email: email, password: password);
  }

  Future<bool> _write({
    required String storeCode,
    required String email,
    required String password,
  }) async {
    final acc = BiometricAccount(
      server: ApiService.baseUrl,
      storeCode: storeCode.trim(),
      email: email.trim(),
    );
    try {
      await _storage.write(
        key: _secretKey,
        value: json.encode({...acc.toJson(), 'password': password}),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_accountPref, json.encode(acc.toJson()));
      return true;
    } catch (e) {
      debugPrint('BiometricLogin: save failed: $e');
      return false;
    }
  }

  /// Face ID → trả về mật khẩu đã lưu của [acc]; null kèm lý do nếu hủy hoặc không còn dữ liệu.
  Future<({String? password, BiometricOutcome outcome})> unlockPassword(
      BiometricAccount acc, String reason) async {
    final outcome = await authenticate(reason);
    if (outcome != BiometricOutcome.success) return (password: null, outcome: outcome);
    try {
      final raw = await _storage.read(key: _secretKey);
      final data = raw == null ? null : json.decode(raw);
      final stored = BiometricAccount.fromJson(data);
      final password = data is Map ? data['password']?.toString() : null;
      if (stored == null ||
          password == null ||
          password.isEmpty ||
          !stored.sameAs(acc.server, acc.storeCode, acc.email)) {
        await disable();
        return (password: null, outcome: BiometricOutcome.dataLost);
      }
      return (password: password, outcome: BiometricOutcome.success);
    } catch (e) {
      // Khóa Keystore mất (khôi phục bản sao lưu, xóa khóa màn hình…) → tắt hẳn.
      debugPrint('BiometricLogin: read failed: $e');
      await disable();
      return (password: null, outcome: BiometricOutcome.dataLost);
    }
  }

  Future<void> disable() async {
    try {
      await _storage.delete(key: _secretKey);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_accountPref);
    } catch (_) {}
  }

  String _declineKey(String storeCode, String email) =>
      '${ApiService.baseUrl}|${storeCode.trim().toLowerCase()}|${email.trim().toLowerCase()}';

  /// Người dùng đã bấm «Để sau» cho tài khoản này — không hỏi lại sau mỗi lần đăng nhập.
  Future<bool> wasDeclined(String storeCode, String email) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(_declinedPref) ?? const [])
          .contains(_declineKey(storeCode, email));
    } catch (_) {
      return false;
    }
  }

  Future<void> markDeclined(String storeCode, String email) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_declinedPref) ?? <String>[];
      final key = _declineKey(storeCode, email);
      if (!list.contains(key)) {
        await prefs.setStringList(_declinedPref, [...list, key]);
      }
    } catch (_) {}
  }

  /// Tự khóa app khi mở lại. Máy bếp mặc định không khóa: màn treo tường, nhiều người dùng chung, tay ướt.
  Future<bool> lockEnabled() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_lockPref) ?? !SboxAppVariant.kitchenApp;
    } catch (_) {
      return false;
    }
  }

  Future<void> setLockEnabled(bool on) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_lockPref, on);
  }

  /// Phiên đang đăng nhập có phải của tài khoản đã bật khuôn mặt / vân tay và đang chọn «khóa khi mở lại».
  Future<bool> shouldLock() async {
    if (!offered) return false;
    try {
      final acc = await accountForCurrentServer();
      if (acc == null || !await lockEnabled()) return false;
      final me = await lastLoginIdentity();
      return acc.sameAs(ApiService.baseUrl, me.storeCode, me.email);
    } catch (_) {
      return false;
    }
  }

  /// Ghi danh tính của phiên vừa mở. [email] rỗng = máy ghép bằng mã, không có mật khẩu để lưu — nếu không ghi thì
  /// Cài đặt lấy nhầm email của người đăng nhập trước đó trên máy.
  Future<void> rememberIdentity({required String storeCode, required String email}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_identityPref, json.encode({'storeCode': storeCode.trim(), 'email': email.trim()}));
    } catch (_) {}
  }

  /// Danh tính đăng nhập gần nhất trên máy (giống cách màn đăng nhập gửi lên server).
  Future<({String storeCode, String email})> lastLoginIdentity() async {
    final prefs = await SharedPreferences.getInstance();
    try {
      final raw = prefs.getString(_identityPref);
      final m = raw == null ? null : json.decode(raw);
      if (m is Map) return (storeCode: '${m['storeCode'] ?? ''}', email: '${m['email'] ?? ''}');
    } catch (_) {}
    // Phiên mở từ bản cũ, chưa có dòng ghi ở trên.
    final email = prefs.getString('saved_email') ?? '';
    final adminEmail = prefs.getString('admin_saved_email') ?? '';
    var storeCode = prefs.getString('saved_store_code') ?? '';
    if (adminEmail.isNotEmpty &&
        email.toLowerCase() == adminEmail.toLowerCase()) {
      storeCode = '';
    }
    return (storeCode: storeCode, email: email);
  }
}
