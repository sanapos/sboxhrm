import 'package:flutter/material.dart';

import '../../../models/pos_sell_industry.dart';
import '../../../widgets/settings/settings_page.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Bán hàng › Hoa hồng & gói buổi.
class StaffSaleSetupScreen extends StatefulWidget {
  const StaffSaleSetupScreen({super.key});

  @override
  State<StaffSaleSetupScreen> createState() => _StaffSaleSetupScreenState();
}

class _StaffSaleSetupScreenState extends State<StaffSaleSetupScreen> with SellSetupMixin {
  @override
  Widget build(BuildContext context) => sellPage(
        title: 'Hoa hồng & gói buổi',
        subtitle: 'Chọn nhân viên làm dịch vụ khi bán; bán thẻ tập, liệu trình nhiều buổi',
        icon: Icons.badge_outlined,
        children: (s) => [_commission(s), _packs(s)],
      );

  Widget _commission(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Hoa hồng nhân viên',
        icon: Icons.handshake_outlined,
        children: [
          SettingsTile(
            anchor: 'staffCommission',
            divider: false,
            label: 'Chọn nhân viên làm dịch vụ khi bán',
            help: 'Khi bán combo / dịch vụ: chọn NV làm từng phần (cắt, gội, massage, SP bán kèm) để tính hoa hồng',
            control: Switch(
              value: s.enableStaffCommission,
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableStaffCommission: v)) : null,
            ),
          ),
          if (s.enableStaffCommission)
            SettingsTile(
              anchor: 'requireStaff',
              label: 'Bắt buộc chọn NV trên dịch vụ',
              help: 'Không thanh toán nếu dịch vụ hoặc thành phần dịch vụ trong combo chưa có NV',
              control: Switch(
                value: s.requireStaffOnService,
                onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(requireStaffOnService: v)) : null,
              ),
            ),
          const SettingsNote(
              'Mức hoa hồng (% hoặc số tiền) đặt trong từng hàng hóa / dịch vụ: Hàng hóa › mở món › «Hoa hồng nhân viên».'),
        ],
      );

  Widget _packs(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Gói buổi / liệu trình / thẻ tập',
        icon: Icons.card_membership_outlined,
        children: [
          SettingsTile(
            anchor: 'sessionPacks',
            divider: false,
            label: 'Bán gói nhiều buổi',
            help: 'Salon, spa, gym: bán gói cộng buổi, check-in trừ buổi, hạn dùng theo ngày',
            // Mọi ngành bật / tắt được: quán F&B, bán lẻ cũng bán thẻ trả trước; ngành cũ còn khách dư buổi.
            control: Switch(
              value: s.enableSessionPacks,
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableSessionPacks: v)) : null,
            ),
          ),
        ],
      );
}
