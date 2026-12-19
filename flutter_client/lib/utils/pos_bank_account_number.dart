import 'package:flutter/services.dart';

/// Số tài khoản ngân hàng nhận tiền: CHỮ + SỐ.
///
/// Tài khoản gắn loa thông báo, tài khoản định danh / tài khoản ảo của ngân hàng có chữ trong số
/// (vd. thẻ QR Techcombank của hộ kinh doanh mang số «MS00P00000001519803») — trước đây ô nhập chỉ nhận số
/// nên cửa hàng không khai được, không tạo được QR động.
class PosBankAccountNumber {
  PosBankAccountNumber._();

  /// NAPAS / VietQR (EMVCo trường 38-01-01) cho tối đa 19 ký tự.
  static const int maxLength = 19;

  /// Viết hoa, bỏ khoảng trắng / dấu chấm / gạch («14.17.222222» → «1417222222», «ms00p…» → «MS00P…»).
  /// Chữ có dấu tiếng Việt không có trong số tài khoản → bỏ.
  static String normalize(String? raw) =>
      (raw ?? '').toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  /// Lỗi hiển thị dưới ô (null = hợp lệ).
  static String? validate(String? raw) {
    final v = normalize(raw);
    if (v.isEmpty) return 'Nhập số tài khoản';
    if (v.length < 4) return 'Số tài khoản không hợp lệ';
    if (v.length > maxLength) return 'Số tài khoản tối đa $maxLength ký tự';
    return null;
  }

  /// Bộ lọc ô nhập: chỉ chữ + số, tự viết hoa, tối đa [maxLength] ký tự.
  static List<TextInputFormatter> get inputFormatters => const [
        PosBankAccountNumberFormatter(),
      ];
}

/// Viết hoa + bỏ ký tự ngoài A-Z / 0-9 khi gõ / dán; giữ con trỏ ở cuối phần đã gõ.
class PosBankAccountNumberFormatter extends TextInputFormatter {
  const PosBankAccountNumberFormatter();

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final raw = newValue.text;
    var out = PosBankAccountNumber.normalize(raw);
    if (out.length > PosBankAccountNumber.maxLength) {
      out = out.substring(0, PosBankAccountNumber.maxLength);
    }
    if (out == raw) return newValue;
    // Vị trí con trỏ = số ký tự hợp lệ đứng trước con trỏ cũ.
    final cursor = newValue.selection.baseOffset.clamp(0, raw.length);
    var pos = PosBankAccountNumber.normalize(raw.substring(0, cursor)).length;
    if (pos > out.length) pos = out.length;
    return TextEditingValue(
      text: out,
      selection: TextSelection.collapsed(offset: pos),
    );
  }
}
