import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Chỗ đặt nhóm sản phẩm ở màn bán hàng.
enum PosSellCategoryLayout {
  /// Hàng chip ngang phía trên lưới món (mặc định).
  top('top'),

  /// Cột dọc sát mép trái lưới món.
  left('left');

  const PosSellCategoryLayout(this.key);

  final String key;

  static PosSellCategoryLayout fromKey(String? key) =>
      values.firstWhere((e) => e.key == key, orElse: () => top);
}

/// Lưu theo TỪNG MÁY (như cân điện tử, máy in), không theo cửa hàng: cùng một quán có máy màn ngang lớn
/// ở quầy và máy cầm tay, mỗi máy hợp một kiểu.
class PosSellCategoryLayoutPrefs {
  PosSellCategoryLayoutPrefs._();

  static const prefKey = 'pos_sell_category_layout';

  /// Kiểu đang dùng — màn bán đang mở dưới màn thiết lập nghe để đổi ngay.
  static final ValueNotifier<PosSellCategoryLayout> current =
      ValueNotifier(PosSellCategoryLayout.top);

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      current.value = PosSellCategoryLayout.fromKey(p.getString(prefKey));
    } catch (_) {
      // Không đọc được bộ nhớ máy → giữ kiểu đang dùng.
    }
  }

  static Future<void> save(PosSellCategoryLayout layout) async {
    current.value = layout;
    final p = await SharedPreferences.getInstance();
    await p.setString(prefKey, layout.key);
  }
}
