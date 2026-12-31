import 'package:intl/intl.dart';

import '../models/pos_product.dart';
import '../services/api_service.dart';

/// Format / validate SL theo cờ [PosProduct.allowDecimalQty].
class PosQtyRules {
  PosQtyRules._();

  static final _decFmt = NumberFormat('#,##0.####', 'vi_VN');
  static final _intFmt = NumberFormat('#,##0', 'vi_VN');

  static bool isWhole(double qty) => qty == qty.roundToDouble();

  /// Bỏ phần dư của phép cộng trừ số thực, như máy chủ: 1,2 − 1 = 0,19999999999999996 → 0,2; 0,3 trả 0,3 còn 5e-17 → 0.
  /// Số lẻ thật hơn 4 chữ số (bán theo diện tích, giờ) giữ nguyên, làm tròn là lệch tiền.
  static double settle(double qty) {
    if (!qty.isFinite) return qty;
    final r = (qty * 10000).roundToDouble() / 10000;
    if (r == 0) return 0;
    return (qty - r).abs() < 1e-9 ? r : qty;
  }

  /// Hàng bật được «Bán số lẻ»: mọi loại (hàng hóa, NVL, topping, dịch vụ, combo) trừ hàng seri,
  /// gói buổi / thẻ tập (cấp buổi nguyên) và dịch vụ tính giờ (số giờ lẻ do đồng hồ tính) — như API.
  static bool canUseDecimal(PosProduct product) =>
      !product.requiresSerial &&
      product.sessionPackCount <= 0 &&
      !product.isTimedService;

  /// Lý do không bật được «Bán số lẻ»; null = bật được.
  static String? decimalBlockedReason(PosProduct product) {
    if (product.requiresSerial) return 'Hàng bắt buộc seri chỉ bán số nguyên.';
    if (product.sessionPackCount > 0) return 'Gói buổi / thẻ tập chỉ bán số nguyên.';
    if (product.isTimedService) return 'Dịch vụ tính giờ đã tự tính số giờ lẻ theo đồng hồ.';
    return null;
  }

  /// Hàng bắt buộc seri, gói buổi hoặc chưa bật thập phân → chỉ số nguyên.
  static bool mustBeWhole(PosProduct product) => !allowsDecimal(product);

  static bool allowsDecimal(PosProduct product) =>
      (product.allowDecimalQty || product.allowAreaQty) &&
      canUseDecimal(product);

  /// [allowDecimal] = false: cố ý làm tròn (vd «bán được khoảng 3 combo»). Còn lại SL lẻ có thật
  /// (tiền giờ, tồn NVL trừ theo định lượng, hàng vừa tắt «Bán số lẻ») luôn hiện đủ phần lẻ — trước đây
  /// hàng chưa bật cờ bị làm tròn 1,5 thành «2». [product] giữ cho chỗ gọi cũ.
  static String format(
    double qty, {
    PosProduct? product,
    bool? allowDecimal,
  }) {
    final dec = allowDecimal ?? true;
    if (!dec || isWhole(qty)) return _intFmt.format(qty.round());
    return _decFmt.format(qty);
  }

  /// Chữ trong ô nhập SL: không nhóm nghìn, phẩy thập phân, tối đa 4 số lẻ («1000», «1,5», «0,125»).
  /// Dùng cho TextEditingController — [format] có dấu chấm nhóm nghìn («1.000») chỉ để hiển thị.
  static String formatInput(double qty) {
    if (isWhole(qty)) return '${qty.round()}';
    return qty
        .toStringAsFixed(4)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '')
        .replaceAll('.', ',');
  }

  /// Đọc ô SL kiểu Việt Nam. Có dấu phẩy → phẩy là thập phân, chấm là nhóm nghìn («1.000,5» = 1000,5).
  /// Không có phẩy → chấm là thập phân («1.5» từ bàn phím số). Trước đây nhiều màn kho bỏ dấu phẩy:
  /// «1,5» thành 15, «1.000» thành 1.
  static double? parse(String? raw) {
    var s = (raw ?? '').trim().replaceAll(' ', '').replaceAll('\u00a0', '');
    if (s.isEmpty) return null;
    if (s.contains(',')) s = s.replaceAll('.', '').replaceAll(',', '.');
    return double.tryParse(s);
  }

  /// Null = hợp lệ.
  static String? validate(PosProduct product, double qty, {String action = 'Thao tác'}) {
    if (qty <= 0) return '$action: số lượng phải > 0 («${product.name}»).';
    if (mustBeWhole(product) && !isWhole(qty)) {
      if (product.requiresSerial) {
        return '$action: «${product.name}» bắt buộc seri — số lượng phải là số nguyên.';
      }
      if (product.sessionPackCount > 0) {
        return '$action: «${product.name}» là gói buổi / thẻ tập — số lượng phải là số nguyên.';
      }
      return '$action: «${product.name}» chưa bật Bán số lẻ. Bật để dùng $qty (vd 1,5 · 1,45).';
    }
    return null;
  }

  /// Danh mục bán cache 20 phút và trước đây không có cờ diện tích.
  /// Đọc lại hàng hóa để ô số lượng đúng với thiết lập trong hàng hóa.
  static Future<PosProduct> withFreshQtyFlags(
    ApiService api,
    PosProduct product,
  ) async {
    final id = product.id.trim();
    if (id.isEmpty) return product;
    try {
      final res = await api.getPosProduct(id);
      final data = res['data'];
      if (res['isSuccess'] != true || data is! Map) return product;
      final map = Map<String, dynamic>.from(data);
      bool flag(String camel, String pascal) =>
          map[camel] == true || map[pascal] == true;
      final unit =
          (map['baseUnitName'] ?? map['BaseUnitName'])?.toString().trim();
      bool axis(String camel, String pascal) {
        if (!map.containsKey(camel) && !map.containsKey(pascal)) return true;
        return map[camel] == true || map[pascal] == true;
      }
      return product.copyWith(
        allowDecimalQty: flag('allowDecimalQty', 'AllowDecimalQty'),
        allowAreaQty: flag('allowAreaQty', 'AllowAreaQty'),
        areaLength: axis('allowAreaLength', 'AllowAreaLength'),
        areaWidth: axis('allowAreaWidth', 'AllowAreaWidth'),
        areaHeight: axis('allowAreaHeight', 'AllowAreaHeight'),
        areaQuickSizes: parseAreaQuickSizes(map['areaQuickSizes'] ?? map['AreaQuickSizes']),
        baseUnitName:
            (unit == null || unit.isEmpty) ? product.baseUnitName : unit,
      );
    } catch (_) {
      return product;
    }
  }

  /// Lưu cờ bán số lẻ. [product] null khi lỗi.
  static Future<({PosProduct? product, String? error})> persistAllowDecimal(
    ApiService api,
    PosProduct product,
    bool allow,
  ) async {
    final blocked = decimalBlockedReason(product);
    if (allow && blocked != null) {
      return (product: null, error: blocked);
    }
    if (product.allowDecimalQty == allow) {
      return (product: product, error: null);
    }
    final res = await api.setPosProductAllowDecimal(product.id, allow);
    if (res['isSuccess'] == true) {
      return (product: product.copyWith(allowDecimalQty: allow), error: null);
    }
    final msg = res['message']?.toString().trim();
    return (
      product: null,
      error: (msg == null || msg.isEmpty) ? 'Không lưu được bán số lẻ.' : msg,
    );
  }
}
