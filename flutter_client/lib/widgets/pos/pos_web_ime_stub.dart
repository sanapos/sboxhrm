import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:win32/win32.dart' show GetSystemMetrics;

/// Chiều cao bàn phím ảo đè lên app (px logic): trình duyệt, hoặc bàn phím cảm ứng Windows
/// ([DesktopShell.onKeyboardInset]). Android / iOS luôn 0 — hệ điều hành đã báo qua viewInsets.
final ValueNotifier<double> posWebKeyboardInset = ValueNotifier<double>(0);

void posStartWebKeyboardWatch() {}

@visibleForTesting
bool? posWindowsTouchOverride;

/// Máy tính Windows có màn cảm ứng (SM_MAXIMUMTOUCHES). Hỏi mỗi lần: màn cảm ứng USB có thể cắm sau khi mở app.
bool posWebHasTouchPoints() => posWindowsTouchOverride ?? (Platform.isWindows && GetSystemMetrics(95) > 0);

void posFocusWebEditingElement() {}

void posArmWebImeForGesture() {}
