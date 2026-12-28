/// Cảm biến vân tay / khuôn mặt của máy, tách khỏi gói `local_auth`.
///
/// Bản cài đặt thật nằm ở `biometric_auth_local.dart` và chỉ được `lib/main.dart` gắn vào. Bản SBOX Bán Hàng
/// dùng điểm vào riêng, không gắn gì — `biometricAuth` là null nên đăng nhập sinh trắc tự tắt và gói không
/// chứa `local_auth` (Apple từ chối bản POS theo điều 2.5.19 vì quét thấy mã sinh trắc trong gói).
abstract class BiometricAuth {
  /// Máy dùng được chưa, chưa thì vì sao.
  Future<BiometricReadiness> readiness();

  /// true = máy chỉ có vân tay (iOS gọi là Touch ID); false = có khuôn mặt.
  Future<bool> fingerprintOnly();

  Future<BiometricOutcome> authenticate({
    required String reason,
    required String androidTitle,
    required String androidCancel,
  });
}

enum BiometricReadiness {
  ready,

  /// Có cảm biến nhưng chưa cài khuôn mặt / vân tay. Trên iOS còn gồm cả trường hợp người dùng đã bấm
  /// «Không cho phép» Face ID — hệ thống không cho phân biệt hai trường hợp.
  notEnrolled,

  /// Android 8 trở xuống: hộp vân tay của hệ thống đòi giao diện AppCompat, app dùng giao diện khác nên có thể văng.
  oldAndroid,

  noHardware,
}

/// Kết quả một lần hỏi khuôn mặt / vân tay. Trước đây chỉ có đúng / sai nên hỏng mà không báo được lý do.
enum BiometricOutcome {
  success,
  canceled,

  /// Hệ thống ngắt giữa chừng (có cuộc gọi, tắt màn hình, hết giờ chờ).
  interrupted,

  /// Quét sai nhiều lần, máy khóa tạm khoảng 30 giây.
  lockedOut,

  /// Khóa hẳn tới khi mở màn hình bằng mã PIN.
  lockedUntilUnlock,
  notEnrolled,

  /// Xác thực đúng nhưng mật khẩu đã lưu không còn (khôi phục máy, xóa khóa màn hình).
  dataLost,
  failed,
}

/// Null = máy / bản app này không có đăng nhập sinh trắc.
BiometricAuth? biometricAuth;
