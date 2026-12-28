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

  static PosPrintTrace? get current => Zone.current[_key] as PosPrintTrace?;

  Future<T> run<T>(Future<T> Function() body) => runZoned(body, zoneValues: {_key: this});
}
