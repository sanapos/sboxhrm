import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:local_auth_android/local_auth_android.dart';

import 'biometric_auth.dart';

/// Đăng nhập sinh trắc bằng gói `local_auth`. Chỉ `lib/main.dart` (SBOX HRM, SBOX POS Android) nạp tệp này.
class LocalAuthBiometric implements BiometricAuth {
  LocalAuthBiometric({Future<int?> Function()? androidSdk}) : _androidSdk = androidSdk ?? _readAndroidSdk;

  final LocalAuthentication _auth = LocalAuthentication();
  final Future<int?> Function() _androidSdk;

  static Future<int?> _readAndroidSdk() async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      return (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<BiometricReadiness> readiness() async {
    if (!await _auth.canCheckBiometrics) return BiometricReadiness.noHardware;
    final sdk = await _androidSdk();
    if (sdk != null && sdk < 28) return BiometricReadiness.oldAndroid;
    if ((await _auth.getAvailableBiometrics()).isEmpty) return BiometricReadiness.notEnrolled;
    return BiometricReadiness.ready;
  }

  @override
  Future<bool> fingerprintOnly() async {
    final types = await _auth.getAvailableBiometrics();
    return !types.contains(BiometricType.face) && types.contains(BiometricType.fingerprint);
  }

  @override
  Future<BiometricOutcome> authenticate({
    required String reason,
    required String androidTitle,
    required String androidCancel,
  }) async {
    try {
      final ok = await _auth.authenticate(
        localizedReason: reason,
        authMessages: [
          AndroidAuthMessages(
            signInTitle: androidTitle,
            signInHint: '',
            cancelButton: androidCancel,
          ),
        ],
        persistAcrossBackgrounding: true,
      );
      return ok ? BiometricOutcome.success : BiometricOutcome.failed;
    } on LocalAuthException catch (e) {
      debugPrint('BiometricLogin: authenticate ${e.code.name}');
      return switch (e.code) {
        LocalAuthExceptionCode.userCanceled || LocalAuthExceptionCode.userRequestedFallback => BiometricOutcome.canceled,
        LocalAuthExceptionCode.systemCanceled ||
        LocalAuthExceptionCode.timeout ||
        LocalAuthExceptionCode.authInProgress ||
        LocalAuthExceptionCode.uiUnavailable =>
          BiometricOutcome.interrupted,
        LocalAuthExceptionCode.temporaryLockout => BiometricOutcome.lockedOut,
        LocalAuthExceptionCode.biometricLockout => BiometricOutcome.lockedUntilUnlock,
        LocalAuthExceptionCode.noBiometricsEnrolled ||
        LocalAuthExceptionCode.noCredentialsSet =>
          BiometricOutcome.notEnrolled,
        _ => BiometricOutcome.failed,
      };
    }
  }
}
