import 'package:flutter/material.dart';

import '../../../models/pos_sell_industry.dart';
import '../../../widgets/pos/pos_sell_category_layout_setting.dart';
import '../../../widgets/settings/settings_anchor.dart';
import '../../../widgets/settings/settings_page.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Bán hàng › Màn hình bán hàng: thu ngân thấy gì, được làm gì trên màn bán.
class SellScreenSetupScreen extends StatefulWidget {
  const SellScreenSetupScreen({super.key});

  @override
  State<SellScreenSetupScreen> createState() => _SellScreenSetupScreenState();
}

class _SellScreenSetupScreenState extends State<SellScreenSetupScreen> with SellSetupMixin {
  @override
  Widget build(BuildContext context) => sellPage(
        title: 'Màn hình bán hàng',
        subtitle: 'Cách màn bán hàng hoạt động và thu ngân được làm gì',
        icon: Icons.point_of_sale_outlined,
        children: (s) => [_layout(s), _cashier(s), _network(s)],
      );

  Widget _layout(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Cách bán',
        icon: Icons.storefront_outlined,
        children: [
          SettingsTile(
            anchor: 'defaultSellMode',
            divider: false,
            label: 'Chế độ bán mặc định',
            help: 'Chế độ mở sẵn khi vào màn bán hàng',
            control: SettingsDropdown<String>(
              value: const {'quick', 'normal', 'delivery'}.contains(s.defaultSellMode) ? s.defaultSellMode : 'quick',
              options: const [
                ('quick', 'Bán nhanh — quét mã, thanh toán ngay'),
                ('normal', 'Bán thường — hóa đơn đủ thông tin'),
                ('delivery', 'Giao hàng — địa chỉ, phí ship'),
              ],
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(defaultSellMode: v)) : null,
            ),
          ),
          SettingsTile(
            anchor: 'invoiceAction',
            label: 'Nút dưới hóa đơn',
            help: 'Nút thu ngân bấm để gửi món xuống bếp hoặc báo kho xuất hàng',
            control: SettingsDropdown<String>(
              value: s.invoiceActionButton,
              options: [
                (
                  'auto',
                  s.sellProfile.usesKitchenNotify
                      ? 'Theo ngành — Báo chế biến'
                      : s.sellProfile.usesWarehouseSlip
                          ? 'Theo ngành — Báo kho'
                          : 'Theo ngành — không hiện'
                ),
                const ('kitchen', 'Báo chế biến (gửi bếp / bar, chia phiên order)'),
                const ('warehouse', 'Báo kho (phiếu xuất kho)'),
                const ('none', 'Không hiện'),
              ],
              onChanged: sellReady
                  ? (v) => patchAndSave(
                      (c) => c.copyWith(extraJson: PosStoreSellSettingsDto.mergeInvoiceActionButton(c.extraJson, v)))
                  : null,
            ),
          ),
          // Lưu riêng từng máy, không theo cửa hàng.
          const PosSellCategoryLayoutSetting(),
        ],
      );

  Widget _cashier(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Thu ngân được làm gì',
        icon: Icons.badge_outlined,
        children: [
          SettingsTile(
            anchor: 'provisionalBill',
            divider: false,
            label: 'Cho phép tạm tính',
            help: s.sellProfile.usesFloorPlan
                ? 'Hiện nút Tạm tính lúc thanh toán — đánh dấu ${s.sellProfile.resourceNoun} và in hóa đơn tạm'
                : 'Hiện nút Tạm tính lúc thanh toán — in chưa thu tiền',
            control: Switch(
              value: s.allowProvisionalBill,
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(allowProvisionalBill: v)) : null,
            ),
          ),
          // Công tắc trên là của cả cửa hàng; ai được in thì theo vai trò — chủ quán hay tìm chỗ đó ở đây.
          if (s.allowProvisionalBill)
            const SettingsItemLink(
              code: 'roles',
              label: 'Ai được in tạm tính',
              help: 'Ở trang «Phân quyền», dòng «In tạm tính» của từng vai trò',
            ),
          if (s.allowProvisionalBill)
            const SettingsItemLink(
              code: 'cancelControl',
              anchor: 'afterBillApproval',
              label: 'Sau tạm tính cần quản lý duyệt',
              help: 'Chống «đá món, đá bill» — chỉnh ở «Kiểm soát hủy / trả»',
            ),
          SettingsTile(
            anchor: 'editSaleTime',
            label: 'Cho phép sửa thời gian bán hàng',
            help: 'Bật: thu ngân chọn ngày/giờ trên màn thanh toán. Tắt: đơn luôn ghi thời điểm thực tế.',
            control: Switch(
              value: s.allowEditSaleTime,
              onChanged: sellReady
                  ? (v) => patchAndSave(
                      (c) => c.copyWith(extraJson: PosStoreSellSettingsDto.mergeAllowEditSaleTime(c.extraJson, v)))
                  : null,
            ),
          ),
          const SettingsAnchor(
            'sellMenuNote',
            child: SettingsNote('Báo hết món, sắp xếp thực đơn và phím tắt: bấm nút ⋮ ngay trên màn bán hàng.'),
          ),
        ],
      );

  Widget _network(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Nhiều máy & mất mạng',
        icon: Icons.devices_other_outlined,
        children: [
          SettingsTile(
            anchor: 'draftLock',
            divider: false,
            label: 'Khóa đơn tạm đa máy',
            help:
                'Bật: mỗi lúc chỉ một máy sửa một đơn. Chạm vào bàn đang mở trên máy khác thì app hỏi vào luôn hay chỉ xem; máy mở bàn mà để yên 1 phút tự nhường bàn. Tắt: nhiều máy cùng sửa một đơn (dễ xung đột). Nên bật khi có từ 2 máy bán hàng.',
            control: Switch(
              value: s.enableMultiDeviceDraftLock,
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableMultiDeviceDraftLock: v)) : null,
            ),
          ),
          SettingsTile(
            anchor: 'offlineSale',
            label: 'Cho bán offline khi mất mạng',
            help:
                'Mất mạng vẫn báo bếp ra máy in trên máy này và thu tiền mặt với số hóa đơn OFF-…; có mạng tự gửi lên máy chủ. Không nhận chuyển khoản, bán nợ, voucher, điểm khi offline.',
            control: Switch(
              value: s.offlineSaleEnabled,
              onChanged: sellReady
                  ? (v) => patchAndSave((c) => c.copyWith(
                      extraJson: PosStoreSellSettingsDto.mergeOfflineSale(c.extraJson,
                          enabled: v, maxHours: c.offlineSaleMaxHours)))
                  : null,
            ),
          ),
          if (s.offlineSaleEnabled)
            SettingsTile(
              label: 'Bán offline tối đa sau khi mất mạng',
              control: SettingsDropdown<int>(
                width: 140,
                value: const [2, 4, 8, 12, 24].contains(s.offlineSaleMaxHours) ? s.offlineSaleMaxHours : 8,
                options: [for (final h in const [2, 4, 8, 12, 24]) (h, '$h giờ')],
                onChanged: sellReady
                    ? (h) => patchAndSave((c) => c.copyWith(
                        extraJson: PosStoreSellSettingsDto.mergeOfflineSale(c.extraJson, enabled: true, maxHours: h)))
                    : null,
              ),
            ),
        ],
      );
}
