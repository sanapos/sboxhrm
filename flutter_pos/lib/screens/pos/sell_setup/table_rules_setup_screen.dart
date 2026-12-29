import 'package:flutter/material.dart';

import '../../../l10n/app_tr.dart';
import '../../../models/pos_product.dart';
import '../../../models/pos_sell_industry.dart';
import '../../../services/api_service.dart';
import '../../../utils/pos_resource_words.dart';
import '../../../utils/pos_sell_settings_helper.dart';
import '../../../widgets/sbox/sbox_ui.dart';
import '../../../widgets/settings/settings_page.dart';
import '../../settings_hub_screen.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Bán hàng › Bàn, phòng & tính giờ: có dùng bàn không, tính tiền giờ, giờ nhận / trả phòng.
/// Thêm bàn, chia khu vực nằm ở «Sơ đồ bàn / ghế / phòng».
class TableRulesSetupScreen extends StatefulWidget {
  const TableRulesSetupScreen({super.key});

  @override
  State<TableRulesSetupScreen> createState() => _TableRulesSetupScreenState();
}

class _TableRulesSetupScreenState extends State<TableRulesSetupScreen> with SellSetupMixin {
  List<PosProduct> _timed = [];

  /// SP tính giờ mặc định đang lưu nhưng không có trong danh sách: tên (còn bán, ngoài 200 dịch vụ đầu) hoặc
  /// null = đã bị xóa / không còn tính giờ. Không hiện thì ô chọn ghi «Không tự thêm» dù máy chủ vẫn giữ.
  String? _outsideId;
  String? _outsideName;

  @override
  void onSellLoaded(PosStoreSellSettingsDto s) {
    _loadTimed(s.defaultHourlyProductId);
  }

  Future<void> _loadTimed(String? defaultId) async {
    final res = await ApiService().getPosProducts(
      productType: PosProductType.service,
      pageSize: 200,
      sortBy: PosProductSortBy.name,
      sortDesc: false,
    );
    if (!mounted) return;
    final raw = res['data'];
    final items = raw is Map ? (raw['items'] ?? raw['Items']) : raw;
    final list = [
      if (items is List)
        for (final e in items.whereType<Map>())
          if (PosProduct.fromJson(Map<String, dynamic>.from(e)) case final p when p.isTimedService) p,
    ];
    setState(() => _timed = list);
    if (defaultId == null || defaultId.isEmpty || list.any((p) => p.id == defaultId)) return;
    final one = await ApiService().getPosProduct(defaultId);
    if (!mounted) return;
    String? name;
    if (one['isSuccess'] == true && one['data'] is Map) {
      final p = PosProduct.fromJson(Map<String, dynamic>.from(one['data'] as Map));
      if (p.isTimedService) name = p.name;
    }
    setState(() {
      _outsideId = defaultId;
      _outsideName = name;
    });
  }

  @override
  Widget build(BuildContext context) => sellPage(
        title: 'Bàn, phòng & tính giờ',
        subtitle: 'Có dùng bàn / phòng khi bán không, tính tiền theo giờ thế nào',
        icon: Icons.timer_outlined,
        children: (s) => [
          if (s.sellProfile.usesFloorPlan) _tables(s) else _noTables(s),
          _hourly(s),
          // Khách sạn, hoặc ngành khác đã lưu quy tắc nhận / trả phòng / còn dịch vụ thuê theo ngày (nhà nghỉ,
          // khách sạn đổi ngành).
          if (s.sellProfile == PosSellProfile.hotel ||
              PosHotelStayPolicy.hasSection(s.extraJson) ||
              PosSellSettingsHelper.usageHas('dayProducts'))
            _hotel(s),
          _qr(s),
        ],
      );

  String _nounOr(PosStoreSellSettingsDto s, String fallback) =>
      s.sellProfile.resourceNoun.isEmpty ? fallback : s.sellProfile.resourceNoun;

  Widget _noTables(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Không dùng bàn / phòng',
        subtitle: 'Ngành «${tr(s.sellProfile.label)}» bán thẳng theo đơn, không chọn bàn',
        icon: Icons.table_restaurant_outlined,
        children: const [
          SettingsItemLink(
            code: 'industry',
            label: 'Đổi ngành hàng',
            help: 'Chọn nhà hàng, salon, karaoke, khách sạn để bán theo bàn / ghế / phòng',
            divider: false,
          ),
        ],
      );

  Widget _tables(PosStoreSellSettingsDto s) {
    final noun = _nounOr(s, 'bàn');
    return SettingsSection(
      title: posResourceText('Dùng bàn khi bán', noun),
      icon: Icons.table_restaurant_outlined,
      children: [
        SettingsTile(
          anchor: 'enableResources',
          divider: false,
          label: posResourceText('Bật bàn phục vụ', noun),
          help: posResourceText('Mở đơn theo từng bàn, gọi thêm món và thanh toán sau', noun),
          control: Switch(
            value: s.enableResources,
            onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableResources: v)) : null,
          ),
        ),
        SettingsTile(
          anchor: 'showFloorPlan',
          label: s.sellProfile.floorTabLabel.isEmpty ? 'Hiện sơ đồ' : 'Hiện «${tr(s.sellProfile.floorTabLabel)}»',
          help: posResourceText('Thêm trang sơ đồ trên màn bán hàng để chạm chọn bàn', noun),
          control: Switch(
            value: s.showFloorPlan,
            onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(showFloorPlan: v)) : null,
          ),
        ),
        SettingsTile(
          anchor: 'requireResource',
          label: posResourceText('Bắt buộc chọn bàn khi bán', noun),
          help: posResourceText(s.enableResources ? 'Không cho bán đơn không gắn bàn' : 'Bật bàn phục vụ trước', noun),
          control: Switch(
            value: s.requireResourceOnSale,
            onChanged: sellReady && s.enableResources
                ? (v) => patchAndSave((c) => c.copyWith(requireResourceOnSale: v))
                : null,
          ),
        ),
        SettingsTile(
          anchor: 'guestCount',
          label: posResourceText('Hỏi số khách khi mở bàn', noun),
          help: 'Bật thì hiện hộp nhập số khách khi mở trống. Tắt: mở thẳng (mặc định 1 khách).',
          control: Switch(
            value: s.promptGuestCountOnOpen,
            onChanged: sellReady && s.enableResources
                ? (v) => patchAndSave((c) => c.copyWith(promptGuestCountOnOpen: v))
                : null,
          ),
        ),
        const SettingsItemLink(code: 'floor'),
      ],
    );
  }

  Widget _hourly(PosStoreSellSettingsDto s) {
    final id = s.defaultHourlyProductId;
    final noun = _nounOr(s, '');
    final current = id == null || id.isEmpty
        ? null
        : _timed.any((p) => p.id == id) || _outsideId == id
            ? id
            : null;
    return SettingsSection(
      title: 'Tính tiền theo giờ',
      icon: Icons.timer_outlined,
      children: [
        SettingsTile(
          anchor: 'hourlyBilling',
          divider: false,
          label: 'Dịch vụ tính giờ / block / ngày',
          help: 'Karaoke, bi-a, khách sạn: phí mở phòng + nhảy tiền theo block phút hoặc theo ngày',
          control: Switch(
            value: s.enableHourlyBilling,
            onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableHourlyBilling: v)) : null,
          ),
        ),
        SettingsTile(
          anchor: 'autoStartTimed',
          label: 'Tự bắt đầu tính giờ khi chọn món',
          help:
              'Bật: chọn món tính giờ (giờ bi-a, giờ phòng…) là đồng hồ chạy ngay. Tắt: dòng hiện «Chưa tính giờ», thu ngân bấm «Bắt đầu» khi khách bắt đầu dùng.',
          control: Switch(
            value: s.autoStartTimedOnPick,
            onChanged: sellReady
                ? (v) => patchAndSave(
                    (c) => c.copyWith(extraJson: PosStoreSellSettingsDto.mergeAutoStartTimedOnPick(c.extraJson, v)))
                : null,
          ),
        ),
        if (s.enableHourlyBilling)
          SettingsTile(
            anchor: 'defaultHourlyProduct',
            label: noun.isEmpty
                ? 'Món tính giờ tự thêm khi mở phiên'
                : posResourceText('Món tính giờ tự thêm khi mở bàn', noun),
            help: noun.isEmpty
                ? 'Tự thêm vào đơn trống. Có thể đặt riêng cho từng phiên ở sơ đồ.'
                : posResourceText('Tự thêm vào đơn trống. Có thể đặt riêng cho từng bàn ở sơ đồ.', noun),
            control: SettingsDropdown<String?>(
              value: current,
              options: [
                (null, '— Không tự thêm —'),
                for (final p in _timed) (p.id, p.name),
                if (_outsideId != null && _outsideId == id && !_timed.any((p) => p.id == _outsideId))
                  (_outsideId, _outsideName ?? 'SP đã bị xóa — chọn SP khác'),
              ],
              onChanged: sellReady
                  ? (v) => patchAndSave((c) =>
                      v == null ? c.copyWith(clearDefaultHourlyProductId: true) : c.copyWith(defaultHourlyProductId: v))
                  : null,
            ),
          ),
      ],
    );
  }

  /// Giờ nhận / trả phòng, trả muộn ½ đêm, ân hạn — lưu ExtraJson.hotel.
  Widget _hotel(PosStoreSellSettingsDto s) {
    final h = PosHotelStayPolicy.forStore(s.sellProfile == PosSellProfile.hotel, s.extraJson);
    void save(PosHotelStayPolicy next) =>
        patchAndSave((c) => c.copyWith(extraJson: next.mergeIntoExtraJson(c.extraJson)));
    Widget time(String label, int minute, void Function(int) onPicked) => SettingsTile(
          label: label,
          inline: true,
          control: OutlinedButton(
            onPressed: sellReady
                ? () async {
                    final t = await showTimePicker(
                        context: context, initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60));
                    if (t != null) onPicked(t.hour * 60 + t.minute);
                  }
                : null,
            child: Text(PosHotelStayPolicy.fmt(minute)),
          ),
        );
    return SettingsSection(
      anchor: 'hotelStay',
      title: 'Nhận phòng / trả phòng',
      icon: Icons.hotel_outlined,
      children: [
        SettingsTile(
          divider: false,
          label: 'Tính tiền phòng theo đêm',
          help: 'Theo giờ nhận / trả phòng. Tắt = tính theo khối 24 giờ kể từ lúc nhận.',
          control: Switch(value: h.nightMode, onChanged: sellReady ? (v) => save(h.copyWith(nightMode: v)) : null),
        ),
        if (h.nightMode) ...[
          time('Giờ nhận phòng', h.checkInMinute, (m) => save(h.copyWith(checkInMinute: m))),
          time('Giờ trả phòng', h.checkOutMinute, (m) => save(h.copyWith(checkOutMinute: m))),
          time('Trả muộn tính ½ đêm đến', h.lateHalfUntilMinute, (m) => save(h.copyWith(lateHalfUntilMinute: m))),
          SettingsTile(
            label: 'Ân hạn (phút)',
            control: SettingsDropdown<int>(
              width: 110,
              value: const [0, 15, 30, 45, 60].contains(h.graceMinutes) ? h.graceMinutes : 30,
              options: [for (final g in const [0, 15, 30, 45, 60]) (g, '$g')],
              onChanged: sellReady ? (g) => save(h.copyWith(graceMinutes: g)) : null,
            ),
          ),
          SettingsNote(
              'Đến trước ${PosHotelStayPolicy.fmt(h.earlyHalfFromMinute)} tính đêm hôm trước; đến sớm trước giờ nhận +½ đêm; trả sau giờ trả đến ${PosHotelStayPolicy.fmt(h.lateHalfUntilMinute)} +½ đêm, sau đó +1 đêm.'),
        ],
      ],
    );
  }

  /// QR gọi món chỉnh ở trang riêng; người không thấy trang đó (quyền / gói) mà QR đang bật thì vẫn tắt được ở đây.
  Widget _qr(PosStoreSellSettingsDto s) {
    final canOpen = SettingsHubScreen.canOpen(context, 'qrOrder');
    if (canOpen ? !s.sellProfile.usesKitchenNotify : !s.enableQrTableOrder) return const SizedBox.shrink();
    return SboxCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      child: canOpen
          ? const SettingsItemLink(code: 'qrOrder', divider: false)
          : SettingsTile(
              divider: false,
              label: 'QR order tại bàn',
              help: 'Khách quét QR trên bàn để gọi món',
              control: Switch(
                value: s.enableQrTableOrder,
                onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(enableQrTableOrder: v)) : null,
              ),
            ),
    );
  }
}
