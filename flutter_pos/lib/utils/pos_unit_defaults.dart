import '../models/pos_product.dart';
import '../models/pos_sell_industry.dart';

/// Đơn vị điền sẵn cho hàng mới (khớp PosUnitDefaults ở máy chủ). Quán ăn bán theo phần: trước đây ngành nào cũng «Cái» mà
/// form quán ăn lại không hiện ô đơn vị, nên cả thực đơn thành «Cái».
String posDefaultUnitName(PosSellProfile? profile, PosProductType type) =>
    profile == PosSellProfile.restaurant && type != PosProductType.material ? 'Phần' : 'Cái';

/// Đơn vị bấm chọn nhanh, hay dùng nhất đứng trước.
List<String> posQuickUnitNames(PosSellProfile profile, PosProductType type) => switch (type) {
      PosProductType.material => const ['Kg', 'Gram', 'Lít', 'ml', 'Chai', 'Hộp', 'Gói', 'Cái'],
      // Quán ăn hay khai món pha chế là dịch vụ (không giữ tồn) nên vẫn chọn như món.
      PosProductType.service when profile != PosSellProfile.restaurant => const ['Lần', 'Buổi', 'Gói', 'Thẻ'],
      _ => switch (profile) {
          PosSellProfile.restaurant ||
          PosSellProfile.roomHourly ||
          PosSellProfile.hotel =>
            const ['Phần', 'Ly', 'Chai', 'Lon', 'Tô', 'Đĩa', 'Cái'],
          _ => const ['Cái', 'Hộp', 'Chai', 'Gói', 'Kg'],
        },
    };
