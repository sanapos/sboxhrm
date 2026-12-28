/// Mã hóa dữ liệu nhạy cảm lưu trên máy (phiên đăng nhập, đơn offline).
///
/// Windows: DPAPI theo tài khoản Windows — tệp chép sang máy khác / tài khoản Windows khác không đọc được.
/// Nền tảng khác giữ nguyên: Android / iOS đã cách ly dữ liệu từng app.
library;

export 'local_secret_stub.dart' if (dart.library.ffi) 'local_secret_ffi.dart';
