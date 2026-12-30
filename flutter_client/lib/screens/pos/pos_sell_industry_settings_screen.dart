import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_sell_industry.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/settings/settings_page.dart';
import '../../utils/pos_resource_words.dart';
import 'sell_setup/sell_setup_base.dart';

/// Thiết lập SBOX › Cửa hàng › Ngành hàng: chỉ chọn ngành. Các công tắc từng nằm chung ở đây (tạm tính, bàn, ca thu
/// ngân, công nợ, cân…) đã tách thành trang riêng theo việc khách làm — cuối trang có đường dẫn sang từng trang.
class PosSellIndustrySettingsScreen extends StatefulWidget {
  const PosSellIndustrySettingsScreen({super.key});

  @override
  State<PosSellIndustrySettingsScreen> createState() => _PosSellIndustrySettingsScreenState();
}

class _PosSellIndustrySettingsScreenState extends State<PosSellIndustrySettingsScreen> with SellSetupMixin {
  @override
  Widget build(BuildContext context) => sellPage(
        title: 'Ngành hàng',
        subtitle:
            'Ngành quyết định màn bán hàng: bán theo hàng hóa hay sơ đồ bàn / ghế / phòng, báo bếp, tính giờ, gói buổi',
        icon: Icons.category_outlined,
        children: (s) => [_industries(s), _related(s)],
      );

  Widget _industries(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Chọn ngành hàng',
        subtitle:
            'Đổi ngành sẽ lưu ngay và bật sẵn cấu hình mặc định của ngành đó (tùy chọn đã tự chỉnh được giữ nguyên).',
        icon: Icons.category_outlined,
        children: [
          const SizedBox(height: 6),
          LayoutBuilder(builder: (context, box) {
            final cols = box.maxWidth >= 720 ? 2 : 1;
            final w = (box.maxWidth - (cols - 1) * 10) / cols;
            return Wrap(spacing: 10, runSpacing: 8, children: [
              for (final p in PosSellProfile.values) SizedBox(width: w, child: _profileCard(p, s.sellProfile)),
            ]);
          }),
          const SizedBox(height: 10),
        ],
      );

  /// Người quen tìm mọi công tắc ở trang này: chỉ chỗ mới, bấm là sang.
  Widget _related(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Chỉnh cách bán chi tiết',
        subtitle: 'Mỗi việc một trang, nằm trong Thiết lập SBOX',
        icon: Icons.tune_rounded,
        children: [
          const SettingsItemLink(code: 'sellScreen', divider: false),
          if (s.sellProfile.usesFloorPlan || s.enableHourlyBilling) const SettingsItemLink(code: 'tableRules'),
          if (s.sellProfile.usesKitchenNotify || s.enableQrTableOrder) const SettingsItemLink(code: 'qrOrder'),
          const SettingsItemLink(code: 'cashShift'),
          const SettingsItemLink(code: 'staffSale'),
          const SettingsItemLink(code: 'customerDebt'),
          const SettingsItemLink(code: 'stockScale'),
          const SettingsItemLink(code: 'taxFees'),
        ],
      );

  Future<void> _onProfileChanged(PosSellProfile v) async {
    final prev = sell;
    if (prev == null || prev.sellProfile == v) return;

    final next = prev.withProfileDefaults(v);
    if (prev.enableResources && !next.enableResources) {
      final open = await openResourceSessions();
      if (!mounted) return;
      if (open > 0) {
        final noun = prev.sellProfile.resourceNoun;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(noun.isEmpty ? tr('Còn $open phiên đang mở') : posResourceText('Còn $open bàn đang mở', noun)),
            content: Text(noun.isEmpty
                ? tr('Còn $open phiên đang mở. Thanh toán hoặc đóng trước khi đổi sang «${v.label}».')
                : posResourceText('Còn $open bàn đang mở. Thanh toán hoặc đóng trước khi đổi sang «${v.label}».', noun)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đã hiểu'))),
            ],
          ),
        );
        return;
      }
    }

    // Chức năng đang có dữ liệu (khách còn buổi, dịch vụ tính giờ, bếp đang dùng…) — máy chủ tự giữ, còn lại cảnh báo.
    final impactRes = await ApiService().getPosProfileChangeImpact(v.apiValue);
    if (!mounted) return;
    final impact =
        (impactRes['data'] is List ? impactRes['data'] as List : const []).whereType<Map>().toList();
    final kept = impact.where((e) => e['kept'] == true).toList();
    final warned = impact.where((e) => e['kept'] != true).toList();
    String line(Map e) => '• ${tr('${e['label'] ?? ''}')}: ${tr('${e['detail'] ?? ''}')}';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đổi ngành hàng?')),
        content: SingleChildScrollView(
          child: Text([
            tr('Chuyển sang «${v.label}» sẽ áp cấu hình mặc định:\n${v.description}\n\nCác tùy chọn bạn đã tự chỉnh (tạm tính, khóa đơn nhiều máy, hỏi số khách…) được giữ nguyên.'),
            if (kept.isNotEmpty) '\n${tr('Vẫn giữ vì đang có dữ liệu:')}\n${kept.map(line).join('\n')}',
            if (warned.isNotEmpty) '\n${tr('Sẽ tắt:')}\n${warned.map(line).join('\n')}',
          ].join('\n')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Đổi ngành'))),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;

    if (!await saveSell(next, applyDefaults: true) || !mounted) return;
    NotificationOverlayManager()
        .showSuccess(title: 'Đã lưu', message: tr('Ngành hàng: ${sell?.sellProfile.label ?? v.label}'));
  }

  IconData _profileIcon(PosSellProfile p) => switch (p) {
        PosSellProfile.retail => Icons.storefront_outlined,
        PosSellProfile.salon => Icons.content_cut_outlined,
        PosSellProfile.roomHourly => Icons.meeting_room_outlined,
        PosSellProfile.restaurant => Icons.restaurant_outlined,
        PosSellProfile.gym => Icons.fitness_center_outlined,
        PosSellProfile.hotel => Icons.hotel_outlined,
      };

  Widget _profileCard(PosSellProfile p, PosSellProfile selected) {
    final on = p == selected;
    return Material(
      color: on ? PosTheme.kiotBlueLight : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: on ? PosTheme.kiotBlue : PosTheme.border, width: on ? 2 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: sellReady ? () => unawaited(_onProfileChanged(p)) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(_profileIcon(p), color: on ? PosTheme.kiotBlue : SboxColors.slate600),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr(p.label),
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                        color: on ? PosTheme.kiotBlue : PosTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(tr(p.description),
                        style: const TextStyle(fontSize: 12, color: SboxColors.slate700, height: 1.3)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (final h in p.featureHints)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: on ? Colors.white : SboxColors.slate100,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              tr(h),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: on ? PosTheme.kiotBlue : SboxColors.slate700,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (on) const Icon(Icons.check_circle, color: PosTheme.kiotBlue),
            ],
          ),
        ),
      ),
    );
  }
}
