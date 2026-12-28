import 'package:flutter/widgets.dart';

import '../screens/landing_guide_screen.dart';
import '../screens/main_layout.dart';
import '../utils/landing_usage_guide.dart';
import '../utils/landing_usage_guide_hrm.dart';

/// Khung chính (bán hàng + menu HRM) và trang hướng dẫn — luôn nạp `deferred` từ `main.dart`.

/// Gắn bài hướng dẫn phần HRM; chạy ngay khi thư viện nạp xong. Trợ lý AI và trang hướng dẫn đều đọc các bài này.
void installMainShellHooks() {
  hrmGuideBasicSteps = () => hrmBasicSteps;
  hrmGuideAdvancedSteps = () => hrmAdvancedSteps;
  hrmGuideKeywords = () => hrmAllKeywords;
}

Widget buildMainLayout() => const MainLayout();

Widget buildLandingGuide() => const LandingGuideScreen();
