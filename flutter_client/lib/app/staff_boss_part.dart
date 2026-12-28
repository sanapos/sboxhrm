import 'package:flutter/widgets.dart';

import '../features/boss/boss_shell.dart';
import '../screens/staff/staff_shell.dart';

/// Khung SBOX BOSS và SBOX Nhân Viên — luôn nạp `deferred` từ `main.dart` (web bán hàng / nhân sự không dùng tới).
Widget buildBossShell() => const BossShell();

Widget buildStaffShell() => const StaffShell();
