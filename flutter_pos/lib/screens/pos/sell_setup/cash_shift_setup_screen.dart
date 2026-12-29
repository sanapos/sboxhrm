import 'package:flutter/material.dart';

import '../../../models/pos_sell_industry.dart';
import '../../../widgets/pos/pos_hub_scope.dart';
import '../../../widgets/settings/settings_page.dart';
import '../pos_cashier_shift_screen.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Bán hàng › Ca thu ngân & ngày bán.
class CashShiftSetupScreen extends StatefulWidget {
  const CashShiftSetupScreen({super.key});

  @override
  State<CashShiftSetupScreen> createState() => _CashShiftSetupScreenState();
}

class _CashShiftSetupScreenState extends State<CashShiftSetupScreen> with SellSetupMixin {
  /// Giờ bắt đầu ngày bán: người có quyền sửa báo cáo cuối ngày cũng chỉnh được (đúng như máy chủ cho phép).
  bool get _dayReady => !sellSaving && canEditAny(const ['SettingsHub', 'PosReportEndOfDay']);

  @override
  Widget build(BuildContext context) => sellPage(
        title: 'Ca thu ngân & ngày bán',
        subtitle: 'Mở ca, đếm két và cách chia ngày bán hàng',
        icon: Icons.account_balance_wallet_outlined,
        children: (s) => [_shift(s), _day(s)],
      );

  Widget _shift(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Ca thu ngân',
        icon: Icons.point_of_sale_outlined,
        children: [
          SettingsTile(
            anchor: 'cashierShift',
            divider: false,
            label: 'Ca thu ngân (mở ca / đóng két)',
            help:
                'Mỗi tài khoản thu ngân mở ca riêng. Bật thì phải mở ca mới thanh toán được, đóng ca thì đếm két.',
            control: Switch(
              value: s.enableCashierShift,
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableCashierShift: v)) : null,
            ),
          ),
          if (s.enableCashierShift)
            SettingsLinkTile(
              icon: Icons.play_circle_outline_rounded,
              label: 'Mở ca / đóng ca ngay',
              help: 'Hằng ngày vào bằng nút ⋮ trên màn bán hàng › Ca thu ngân',
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => PosHubScope.pushed(child: const PosCashierShiftScreen())),
              ),
            ),
        ],
      );

  Widget _day(PosStoreSellSettingsDto s) {
    final h = s.reportDayStartHour.toString().padLeft(2, '0');
    return SettingsSection(
      title: 'Ngày bán hàng',
      subtitle: 'Doanh thu, báo cáo cuối ngày và danh sách ca thu ngân cùng tính theo giờ này',
      icon: Icons.nightlight_round,
      children: [
        SettingsTile(
          anchor: 'overnightDay',
          divider: false,
          label: 'Bán qua nửa đêm',
          help: s.overnightReportEnabled
              ? 'Một ngày bán tính từ $h:00 đến $h:00 hôm sau'
              : 'Tắt: tính theo ngày lịch 00:00–24:00',
          control: Switch(
            value: s.overnightReportEnabled,
            onChanged: _dayReady ? (v) => patchAndSave((c) => c.copyWith(reportDayStartHour: v ? 6 : 0)) : null,
          ),
        ),
        if (s.overnightReportEnabled)
          SettingsTile(
            label: 'Ngày bán bắt đầu lúc',
            help: 'Đơn trước giờ này tính vào ngày hôm trước. Món báo hết cũng tự mở bán lại từ giờ này.',
            control: SettingsDropdown<int>(
              width: 140,
              value: s.reportDayStartHour.clamp(1, 12),
              options: [for (var i = 1; i <= 12; i++) (i, '${i.toString().padLeft(2, '0')}:00')],
              onChanged: _dayReady ? (v) => patchAndSave((c) => c.copyWith(reportDayStartHour: v)) : null,
            ),
          ),
        SettingsNote(s.overnightReportEnabled
            ? 'Ví dụ: đơn lúc 01:00 sáng ngày 02 vẫn tính vào doanh thu ngày 01.'
            : 'Quán bán qua nửa đêm (nhậu, karaoke, bi-a) nên bật để doanh thu sau 0 giờ không nhảy sang ngày mới.'),
      ],
    );
  }
}
