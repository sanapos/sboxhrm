import 'package:flutter/widgets.dart';

import '../screens/pos/pos_standalone_shell.dart';

/// Khung bán hàng độc lập / màn bếp — luôn nạp `deferred` từ `app.dart` để màn đăng nhập trên web không phải
/// tải mã bán hàng. Dựng qua hàm này để giữ được `const` (gọi thẳng lớp của thư viện nạp trễ thì không được).
Widget buildPosStandaloneShell({bool kitchenMode = false}) =>
    kitchenMode ? const PosStandaloneShell(kitchenMode: true) : const PosStandaloneShell();
