import 'package:flutter/foundation.dart';

import 'pos_web_ime.dart';

/// Giao diện cho ngón tay: máy bán hàng / điện thoại Android, iOS, hoặc web / máy tính Windows có màn cảm ứng.
///
/// [posWebHasTouchPoints] chỉ xét web và Windows (Android / iOS luôn false) — trước đây các nút, tab, thanh nhóm
/// hàng dùng nó để chọn cỡ «cho ngón tay», nên chính máy POS cảm ứng (Sunmi T1/T2/V2s) lại nhận cỡ nhỏ
/// của máy tính dùng chuột, chạm mép nút hay trượt.
bool posIsTouchUi() =>
    posWebHasTouchPoints() ||
    (!kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS));
