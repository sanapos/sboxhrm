import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/pos_sell_category_layout.dart';
import '../settings/settings_anchor.dart';
import '../settings/settings_page.dart';
import 'pos_theme.dart';

/// Mục «Vị trí nhóm sản phẩm» trong Thiết lập › Màn hình bán hàng. Lưu ngay trên máy, không gửi máy chủ.
class PosSellCategoryLayoutSetting extends StatefulWidget {
  const PosSellCategoryLayoutSetting({super.key});

  @override
  State<PosSellCategoryLayoutSetting> createState() => _PosSellCategoryLayoutSettingState();
}

class _PosSellCategoryLayoutSettingState extends State<PosSellCategoryLayoutSetting> {
  @override
  void initState() {
    super.initState();
    unawaited(PosSellCategoryLayoutPrefs.load());
  }

  @override
  Widget build(BuildContext context) {
    return SettingsAnchor(
      'categoryLayout',
      outset: 8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 1, color: SboxColors.divider),
          const SizedBox(height: 12),
          Text(tr('Vị trí nhóm sản phẩm'), style: const TextStyle(fontWeight: FontWeight.w700, color: SboxColors.slate800)),
          const SizedBox(height: 2),
          Text(
            tr('Màn hẹp như điện thoại cầm dọc luôn xếp nhóm hàng ngang.'),
            style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500),
          ),
          const SizedBox(height: 6),
          const SettingsDeviceTag(),
          const SizedBox(height: 10),
          ValueListenableBuilder<PosSellCategoryLayout>(
            valueListenable: PosSellCategoryLayoutPrefs.current,
            // Hai thẻ rộng bằng nhau, cao bằng nhau dù nhãn (theo ngôn ngữ) xuống dòng khác nhau.
            builder: (_, value, __) => ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _option(PosSellCategoryLayout.top, tr('Hàng ngang phía trên'), value)),
                    const SizedBox(width: 10),
                    Expanded(child: _option(PosSellCategoryLayout.left, tr('Cột dọc bên trái'), value)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  Widget _option(PosSellCategoryLayout layout, String label, PosSellCategoryLayout value) {
    final on = layout == value;
    return Semantics(
      button: true,
      selected: on,
      child: Material(
        color: on ? PosTheme.kiotBlueLight : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: on ? PosTheme.kiotBlue : SboxColors.slate300, width: on ? 1.5 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => unawaited(PosSellCategoryLayoutPrefs.save(layout)),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                _LayoutSketch(layout: layout),
                const SizedBox(height: 8),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                    color: on ? PosTheme.kiotBlue : PosTheme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Hình thu nhỏ của màn bán: nhóm (đậm = đang chọn), lưới món, hóa đơn bên phải.
class _LayoutSketch extends StatelessWidget {
  const _LayoutSketch({required this.layout});

  final PosSellCategoryLayout layout;

  static Widget _box(Color color) => Expanded(
        child: Container(
          margin: const EdgeInsets.all(1.5),
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    const dish = SboxColors.slate200;
    const idle = SboxColors.slate300;
    final cats = [_box(PosTheme.kiotBlue), _box(idle), _box(idle), _box(idle)];
    final grid = Expanded(
      child: Column(
        children: [
          for (var r = 0; r < 3; r++)
            Expanded(child: Row(children: [for (var c = 0; c < 3; c++) _box(dish)])),
        ],
      ),
    );
    return Container(
      height: 66,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: SboxColors.slate300),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 3,
            child: layout == PosSellCategoryLayout.top
                ? Column(children: [SizedBox(height: 11, child: Row(children: cats)), grid])
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [SizedBox(width: 17, child: Column(children: cats)), grid],
                  ),
          ),
          const VerticalDivider(width: 5, thickness: 1, color: SboxColors.slate300),
          Expanded(child: Column(children: [_box(dish)])),
        ],
      ),
    );
  }
}
