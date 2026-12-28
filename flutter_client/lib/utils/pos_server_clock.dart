/// Giờ máy chủ. Máy bán hay chạy sai giờ (hết pin đồng hồ, tắt tự cập nhật giờ): so giờ máy với mốc máy chủ thì bàn máy
/// khác đang mở bị coi là đã bỏ (giành mất quyền), hoặc giữ mãi không lấy được; tiền giờ cũng tính sai theo.
Duration _offset = Duration.zero;

/// Lệch dưới mức này coi như đúng: tiêu đề `Date` chỉ tới giây và có độ trễ mạng.
const _tolerance = Duration(seconds: 5);

DateTime posServerUtcNow() => DateTime.now().toUtc().add(_offset);

/// Ghi giờ từ tiêu đề HTTP `Date` của một câu trả lời vừa nhận («Fri, 25 Dec 2026 06:10:00 GMT»).
void notePosServerDate(String? header) {
  final at = _parseHttpDate(header);
  if (at == null) return;
  final diff = at.difference(DateTime.now().toUtc());
  _offset = diff.abs() < _tolerance ? Duration.zero : diff;
}

void resetPosServerClock() => _offset = Duration.zero;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

DateTime? _parseHttpDate(String? s) {
  final m = RegExp(r'^\w{3}, (\d{2}) (\w{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$').firstMatch(s?.trim() ?? '');
  if (m == null) return null;
  final month = _months.indexOf(m[2]!) + 1;
  if (month == 0) return null;
  return DateTime.utc(int.parse(m[3]!), month, int.parse(m[1]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
}
