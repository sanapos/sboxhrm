import 'pos_sell_store_settings.dart';

/// Phụ thu / phí dịch vụ của một đơn, đọc từ hai cột của máy chủ:
/// `surchargePercent` null = chưa ai đặt phí · 0 = số tiền cố định (0 đ là thu ngân đã bỏ phí) · lớn hơn 0 = % tiền hàng.
///
/// Trước đây mở lại đơn chỉ lấy số tiền: bàn vừa mở về 0 đ dù cửa hàng có mức tự điền, còn phí 5% thành số cứng nên khách
/// gọi thêm món không được tính thêm.
class PosOrderSurcharge {
  const PosOrderSurcharge({required this.isPercent, required this.input, required this.settled});

  final bool isPercent;

  /// Số trong ô nhập: % hoặc tiền.
  final double input;

  /// false = chưa ai đặt phí cho đơn → theo mức đang bật của cửa hàng.
  final bool settled;

  /// [goods]: tiền hàng sau giảm giá đơn, trước voucher và điểm — đúng nền màn bán dùng để tính %.
  static PosOrderSurcharge read({
    required double amount,
    required double? percent,
    required double goods,
    required PosSellStoreSettings store,
  }) {
    if (percent != null && percent > 0) {
      return PosOrderSurcharge(isPercent: true, input: percent, settled: true);
    }
    if (percent != null || amount <= 0) {
      return PosOrderSurcharge(isPercent: false, input: amount, settled: percent != null);
    }
    // Đơn lưu bằng bản cũ chỉ nhớ số tiền: đúng bằng mức % của cửa hàng thì hiểu là phí theo %.
    final byRate = amountOf(isPercent: true, input: store.surchargeDefault, goods: goods);
    final isRate = store.enableSurcharge &&
        store.surchargeIsPercent &&
        store.surchargeDefault > 0 &&
        (byRate - amount).abs() < 1;
    return PosOrderSurcharge(
        isPercent: isRate, input: isRate ? store.surchargeDefault : amount, settled: true);
  }

  static double amountOf({required bool isPercent, required double input, required double goods}) {
    final v = isPercent ? (goods * input / 100).roundToDouble() : input;
    return v > 0 ? v : 0;
  }

  /// Gửi kèm khi lưu đơn. null = chưa ai đặt phí, máy chủ giữ nguyên.
  static double? percentToSave({required bool isPercent, required double input, required bool settled}) {
    if (input > 0) return isPercent ? input : 0;
    return settled ? 0 : null;
  }

  /// Dấu so giỏ trên máy với đơn trên máy chủ. Phí theo % so bằng mức % — so bằng tiền thì lệch 1 đ làm tròn cũng bị coi
  /// là đơn vừa đổi.
  static String mark({required bool isPercent, required double input, required bool settled}) {
    if (!settled) return '?';
    return isPercent && input > 0 ? 'p${input.toStringAsFixed(4)}' : 'a${input.toStringAsFixed(0)}';
  }
}
