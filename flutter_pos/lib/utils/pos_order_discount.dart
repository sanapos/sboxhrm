import 'dart:math' as math;

/// Giảm giá đặt cho cả đơn. Máy chủ giữ số tiền ở `discount` (gồm cả khuyến mãi trên hóa đơn) và mức ở `discountPercent`:
/// lớn hơn 0 = % tiền hàng, 0 hoặc trống = số tiền cố định.
///
/// Trước đây mở lại đơn chỉ lấy số tiền: đặt 10% rồi rời bàn, vào lại thành 20.000 đ cứng nên khách gọi thêm món không được
/// giảm thêm. Từng dòng món (`discountAmount` gồm cả khuyến mãi của món, `discountPercent`) cũng vậy.
class PosOrderDiscount {
  const PosOrderDiscount({required this.isPercent, required this.input});

  final bool isPercent;

  /// Số trong ô nhập: % hoặc tiền.
  final double input;

  /// [promotion]: khuyến mãi đang nằm trong [amount]. Máy bán tự tính lại phần này nên không vào ô nhập.
  static PosOrderDiscount read({required double amount, required double? percent, double promotion = 0}) {
    if (percent != null && percent > 0) return PosOrderDiscount(isPercent: true, input: percent);
    final typed = amount - promotion;
    return PosOrderDiscount(isPercent: false, input: typed > 0 ? typed : 0);
  }

  /// Như [read] cho các dòng món của một đơn. [promotions]: khuyến mãi theo món (`key`), các dòng cùng món ghi chung một số.
  /// Dòng giảm theo % biết chắc phần khuyến mãi của mình nên trừ trước, phần còn lại trừ dần vào các dòng kia.
  static List<PosOrderDiscount> readLines(
    List<({String key, double gross, double amount, double percent})> lines,
    Map<dynamic, dynamic>? promotions,
  ) {
    final left = {for (final e in (promotions ?? const {}).entries) '${e.key}': (e.value as num?)?.toDouble() ?? 0};
    double take(String key, double most) {
      final part = math.max(0.0, math.min(left[key] ?? 0, most));
      left[key] = (left[key] ?? 0) - part;
      return part;
    }

    for (final l in lines) {
      if (l.percent > 0) take(l.key, l.amount - amountOf(isPercent: true, input: l.percent, goods: l.gross));
    }
    return [
      for (final l in lines)
        read(amount: l.amount, percent: l.percent, promotion: l.percent > 0 ? 0 : take(l.key, l.amount)),
    ];
  }

  /// [goods]: tiền hàng sau giảm giá từng dòng; với một dòng món là thành tiền trước giảm. Cộng thêm một chút trước khi làm
  /// tròn cho khớp máy chủ: 0,35% của 43.000 là 150,5 đ nhưng số thực trên máy ra 150,49999…
  static double amountOf({required bool isPercent, required double input, required double goods}) {
    final v = isPercent ? (goods * input / 100 + 1e-7).roundToDouble() : input;
    return v > 0 ? v : 0;
  }

  /// Dấu so giỏ trên máy với đơn trên máy chủ. Giảm theo % so bằng mức % — so bằng tiền thì máy khác gọi thêm món, máy chủ
  /// tính lại tiền giảm cũng bị coi là vừa sửa giảm giá.
  static String mark({required double percent, required double amount}) =>
      percent > 0 ? 'p${percent.toStringAsFixed(4)}' : amount.toStringAsFixed(2);
}
