import 'package:flutter/material.dart';

import '../../../l10n/app_tr.dart';
import '../../../models/pos_sell_industry.dart';
import '../../../utils/pos_scale_barcode.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/pos/pos_scale_device_ui.dart';
import '../../../widgets/settings/settings_page.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Hàng hóa & kho › Tồn kho & cân điện tử.
class StockScaleSetupScreen extends StatefulWidget {
  const StockScaleSetupScreen({super.key});

  @override
  State<StockScaleSetupScreen> createState() => _StockScaleSetupScreenState();
}

class _StockScaleSetupScreenState extends State<StockScaleSetupScreen> with SellSetupMixin {
  /// Máy chủ cho người có quyền sửa Hàng hóa chỉnh hai phần này (không cần quyền sửa cả Thiết lập).
  @override
  List<String> get editModules => const ['SettingsHub', 'PosProducts'];

  @override
  Widget build(BuildContext context) => sellPage(
        title: 'Tồn kho & cân điện tử',
        subtitle: 'Bán khi kho hết hàng và dùng cân khi bán hàng theo ký',
        icon: Icons.scale_outlined,
        children: (s) => [_stock(s), _barcode(s), _device()],
      );

  Widget _stock(PosStoreSellSettingsDto s) => SettingsSection(
        title: 'Tồn kho',
        icon: Icons.inventory_2_outlined,
        children: [
          SettingsTile(
            anchor: 'negativeStock',
            divider: false,
            label: 'Cho phép bán khi hết hàng / tồn âm',
            help:
                'Bật: vẫn thêm hàng và thanh toán khi tồn khả dụng không đủ (kho có thể âm). Tắt: chặn thêm/thanh toán khi hết hàng.',
            control: Switch(
              value: s.allowNegativeStock,
              onChanged: sellReady ? (v) => patchAndSave((c) => c.copyWith(allowNegativeStock: v)) : null,
            ),
          ),
        ],
      );

  /// Mã vạch cân điện tử (EAN-13 đầu 20–29) — lưu ExtraJson.scale.
  Widget _barcode(PosStoreSellSettingsDto s) {
    final c = PosScaleBarcodeConfig.parse(s.extraJson);
    void save(PosScaleBarcodeConfig next) =>
        patchAndSave((cur) => cur.copyWith(extraJson: next.mergeIntoExtraJson(cur.extraJson)));
    return SettingsSection(
      title: 'Mã vạch in từ cân',
      subtitle: 'Hàng bán theo ký (thịt, rau, bánh…): quét tem của cân là ra đúng món và trọng lượng',
      icon: Icons.qr_code_scanner_rounded,
      children: [
        SettingsTile(
          anchor: 'scaleBarcode',
          divider: false,
          label: 'Đọc mã vạch cân điện tử',
          control: Switch(value: c.enabled, onChanged: sellReady ? (v) => save(c.copyWith(enabled: v)) : null),
        ),
        if (c.enabled) ...[
          SettingsTile(
            label: 'Cân in',
            control: SettingsDropdown<String>(
              width: 220,
              value: c.mode,
              options: const [('weight', 'Trọng lượng (gram)'), ('price', 'Thành tiền (đ)')],
              onChanged: sellReady ? (v) => save(c.copyWith(mode: v)) : null,
            ),
          ),
          SettingsTile(
            label: 'Số chữ số mã hàng (PLU)',
            control: SettingsDropdown<int>(
              width: 110,
              value: c.pluDigits,
              options: [for (final n in const [4, 5, 6]) (n, '$n')],
              onChanged: sellReady ? (v) => save(c.copyWith(pluDigits: v)) : null,
            ),
          ),
          SettingsTile(
            label: 'Đầu mã của cân',
            help: 'Cách nhau dấu phẩy, vd 20, 21. Mã hàng trên cân = mã hàng / mã vạch trong phần mềm.',
            control: _PrefixField(
              key: ValueKey(c.prefixes.join(',')),
              initial: c.prefixes.join(', '),
              enabled: sellReady,
              onSave: (v) => save(c.copyWith(prefixes: v)),
            ),
          ),
        ],
      ],
    );
  }

  /// Cân điện tử nối thẳng máy này (cổng COM / USB) — cấu hình riêng từng máy, không lưu lên cửa hàng.
  Widget _device() => SettingsSection(
        anchor: 'scaleDevice',
        thisDevice: true,
        title: 'Cân điện tử nối máy này',
        subtitle:
            'Đọc khối lượng trực tiếp từ cân (RS232 / USB) cho «Cân & in tem» và màn Bán hàng. App Windows, máy Android có cổng USB (cáp USB-Serial), hoặc Chrome / Edge trên máy tính.',
        icon: Icons.monitor_weight_outlined,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 10),
            // Điện thoại nhỏ, tiếng nước ngoài dài hơn: nút xuống dòng thay vì tràn khung.
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  const PosScaleWeightBadge(),
                  OutlinedButton(onPressed: () => showPosScaleDeviceDialog(context), child: Text(tr('Kết nối cân'))),
                ],
              ),
            ),
          ),
        ],
      );
}

/// Ô đầu mã cân: rời ô hoặc bấm Xong là lưu (trước chỉ lưu khi bấm Enter — gõ xong đi chỗ khác là mất).
class _PrefixField extends StatefulWidget {
  const _PrefixField({super.key, required this.initial, required this.enabled, required this.onSave});

  final String initial;
  final bool enabled;
  final ValueChanged<List<String>> onSave;

  @override
  State<_PrefixField> createState() => _PrefixFieldState();
}

class _PrefixFieldState extends State<_PrefixField> {
  late final _ctrl = TextEditingController(text: widget.initial);
  late final _focus = FocusNode()..addListener(_onFocus);

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!_focus.hasFocus) _submit();
  }

  void _submit() {
    if (!mounted || _ctrl.text.trim() == widget.initial) return;
    final prefixes =
        _ctrl.text.split(RegExp(r'[,; ]+')).where((e) => RegExp(r'^\d{2}$').hasMatch(e)).toSet().toList();
    // Rỗng → tem vẫn in đầu 20 nhưng màn bán không đọc được tem nào.
    if (prefixes.isEmpty) {
      _ctrl.text = widget.initial;
      NotificationOverlayManager().showWarning(
        title: 'Đầu mã không hợp lệ',
        message: tr('Nhập ít nhất một đầu mã 2 số (vd 20, 21) — chưa lưu.'),
      );
      return;
    }
    if (prefixes.join(', ') == widget.initial) {
      _ctrl.text = widget.initial;
      return;
    }
    widget.onSave(prefixes);
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 220,
        child: TextField(
          controller: _ctrl,
          focusNode: _focus,
          enabled: widget.enabled,
          onSubmitted: (_) => _submit(),
          decoration: InputDecoration(isDense: true, border: OutlineInputBorder(borderRadius: BorderRadius.circular(10))),
        ),
      );
}
