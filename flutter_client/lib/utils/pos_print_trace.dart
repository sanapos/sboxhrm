import 'dart:async';

/// Ghi lại các lần gửi ra máy in trong lúc chạy một việc, kể cả khi hàm in chỉ trả true / false.
/// Agent cần biết lệnh hỏng là «chưa in» (được in lại) hay «có thể đã in» (không tự in lại).
class PosPrintTrace {
  static final _key = Object();

  /// Số phần đã in xong (nhiều bản / nhiều phiếu trong một lệnh).
  int printed = 0;
  bool maybePrinted = false;
  String? reason;

  /// Hỏng nhưng giấy có thể đã ra: đứt giữa chừng, hoặc phần trước đã in xong.
  bool get mayHavePaper => maybePrinted || printed > 0;

  /// Mã + lời báo về máy chủ khi lệnh in hỏng. PRINT_TIMEOUT = có thể đã ra giấy: máy chủ giữ món «đã báo bếp»,
  /// máy bán không tự in lại. PRINT_FAILED = chắc chắn chưa in: máy chủ trả món về «chưa báo bếp», được in lại.
  /// Trước đây ngoài Windows luôn báo PRINT_FAILED — máy in đứt giữa phiếu bếp thì bếp nhận hai phiếu.
  ({String code, String message}) failure({required bool onSunmi}) => mayHavePaper
      ? (
          code: 'PRINT_TIMEOUT',
          message: '${reason ?? 'Máy in dừng giữa chừng'} — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại',
        )
      : (
          code: 'PRINT_FAILED',
          message: onSunmi ? 'Không in được trên Sunmi' : reason ?? 'Không gửi được dữ liệu tới máy in',
        );

  static PosPrintTrace? get current => Zone.current[_key] as PosPrintTrace?;

  Future<T> run<T>(Future<T> Function() body) => runZoned(body, zoneValues: {_key: this});
}
