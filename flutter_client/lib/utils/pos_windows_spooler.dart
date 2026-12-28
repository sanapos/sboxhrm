/// Máy in trên Windows: in ESC/POS thô qua hàng đợi in của Windows (winspool).
///
/// Khác Android (mở thẳng cổng USB, ghi xong là máy in đã nhận): Windows nhận lệnh vào hàng đợi rồi mới
/// đẩy xuống máy in. Máy in tắt / hết giấy thì lệnh NẰM LẠI và tự in ra khi máy in sống lại — nên phải
/// theo dõi lệnh tới khi rời hàng đợi, kẹt thì gỡ lệnh trước khi cho in ở máy khác (tránh ra hai phiếu).
library;

export 'pos_windows_spooler_types.dart';
export 'pos_windows_spooler_stub.dart' if (dart.library.ffi) 'pos_windows_spooler_ffi.dart';
