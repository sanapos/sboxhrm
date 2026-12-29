import 'package:flutter/foundation.dart';

import 'settings_hub_catalog.dart';

/// Mục Thiết lập SBOX sẽ mở thẳng khi điều hướng tới trang Thiết lập.
///
/// Tách khỏi `SettingsHubScreen` để nơi điều hướng (`NavigationNotifier`) không phải nạp cả màn Thiết lập —
/// màn đó import 12 màn chấm công / lương, kéo theo cả phần HRM vào gói SBOX Bán Hàng (Apple 2.5.19).
abstract final class SettingsHubPending {
  /// Đặt giá trị kể cả khi đang ở trang Thiết lập; màn Thiết lập theo dõi và mở mục tương ứng.
  static final ValueNotifier<int?> subIndex = ValueNotifier<int?>(null);

  /// Dòng thiết lập cần cuộn tới và làm nổi khi trang mở xong (mã của `SettingsAnchor` trên trang đó).
  static final ValueNotifier<String?> anchor = ValueNotifier<String?>(null);

  /// Mở thẳng một mục theo mã chữ cố định (vd `printers`, `printTemplates`, `device`), có thể tới đúng một dòng
  /// trong trang ([anchor]). Gọi trước khi điều hướng tới Thiết lập SBOX. Trả về false nếu mã không tồn tại.
  static bool openCode(String code, {String? anchor}) {
    final item = SettingsHubCatalog.byCode(code);
    if (item == null) return false;
    subIndex.value = item.index;
    // Đặt sau: màn Thiết lập đang mở xóa neo cũ khi chuyển mục.
    SettingsHubPending.anchor.value = anchor;
    return true;
  }
}
