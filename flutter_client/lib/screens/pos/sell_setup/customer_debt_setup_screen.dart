import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/app_tr.dart';
import '../../../models/pos_sell_industry.dart';
import '../../../utils/pos_debt_policy.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/pos/pos_numeric_keypad.dart';
import '../../../widgets/pos/pos_vnd_thousands_formatter.dart';
import '../../../widgets/settings/settings_page.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Khách hàng & khuyến mãi › Công nợ khách hàng (ExtraJson.debt): hạn mức mặc định, hạn thanh
/// toán, chặn hay chỉ cảnh báo khi bán nợ. Khách có số riêng (hồ sơ khách) thì dùng số riêng.
class CustomerDebtSetupScreen extends StatefulWidget {
  const CustomerDebtSetupScreen({super.key});

  @override
  State<CustomerDebtSetupScreen> createState() => _CustomerDebtSetupScreenState();
}

class _CustomerDebtSetupScreenState extends State<CustomerDebtSetupScreen> with SellSetupMixin {
  final _limit = TextEditingController();
  final _term = TextEditingController();
  PosDebtPolicy _saved = const PosDebtPolicy();
  bool _blockOverLimit = false;
  bool _blockOverdue = false;

  @override
  void initState() {
    super.initState();
    for (final c in [_limit, _term]) {
      c.addListener(() {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _limit.dispose();
    _term.dispose();
    super.dispose();
  }

  @override
  void onSellLoaded(PosStoreSellSettingsDto s) => _fill(PosDebtPolicy.parse(s.extraJson));

  void _fill(PosDebtPolicy p) {
    _saved = p;
    _limit.text = p.defaultLimit == null ? '' : PosVndThousandsFormatter.format(p.defaultLimit!);
    _term.text = p.termDays > 0 ? '${p.termDays}' : '';
    _blockOverLimit = p.blockOverLimit;
    _blockOverdue = p.blockOverdue;
  }

  PosDebtPolicy get _draft {
    final limit = PosVndThousandsFormatter.parse(_limit.text);
    final term = int.tryParse(_term.text.trim()) ?? 0;
    return PosDebtPolicy(
      defaultLimit: limit > 0 ? limit : null,
      termDays: term,
      blockOverLimit: _blockOverLimit,
      blockOverdue: _blockOverdue,
    );
  }

  bool get _dirty {
    final d = _draft;
    return d.defaultLimit != _saved.defaultLimit ||
        d.termDays != _saved.termDays ||
        d.blockOverLimit != _saved.blockOverLimit ||
        d.blockOverdue != _saved.blockOverdue;
  }

  Future<void> _save() async {
    final s = sell;
    if (s == null) return;
    final d = _draft;
    if (!await saveSell(s.copyWith(extraJson: d.mergeIntoExtraJson(s.extraJson))) || !mounted) return;
    setState(() => _fill(d));
    NotificationOverlayManager().showSuccess(title: 'Đã lưu', message: tr('Quy định bán nợ áp dụng cho mọi máy bán hàng'));
  }

  Future<void> _pickLimit() => posPickAmountInto(context, _limit, title: tr('Hạn mức nợ mặc định'));

  @override
  Widget build(BuildContext context) {
    final term = _draft.termDays;
    return sellPage(
      title: 'Công nợ khách hàng',
      subtitle: 'Áp cho khách chưa đặt hạn mức / hạn riêng trong hồ sơ khách. Màn bán nhắc nợ khi chọn khách.',
      icon: Icons.account_balance_wallet_rounded,
      autoSave: false,
      dirty: canEditSell && _dirty,
      onSave: _save,
      onDiscard: () => setState(() => _fill(_saved)),
      children: (s) => [
        SettingsSection(
          title: 'Cho nợ đến đâu',
          icon: Icons.speed_outlined,
          children: [
            SettingsTile(
              anchor: 'debtLimit',
              divider: false,
              label: 'Hạn mức nợ mặc định',
              help: 'Trống = không giới hạn',
              control: SizedBox(
                width: 180,
                child: TextField(
                  controller: _limit,
                  enabled: canEditSell,
                  // Máy cảm ứng: bàn phím số của app như các ô tiền khác.
                  readOnly: posUsesAppKeypad,
                  onTap: posUsesAppKeypad ? () => unawaited(_pickLimit()) : null,
                  textAlign: TextAlign.right,
                  keyboardType: TextInputType.number,
                  inputFormatters: [PosVndThousandsFormatter()],
                  decoration: _dec('đ'),
                ),
              ),
            ),
            SettingsTile(
              anchor: 'debtOverLimit',
              label: 'Chặn bán nợ khi vượt hạn mức',
              help: 'Tắt: chỉ cảnh báo, thu ngân xác nhận vẫn ghi nợ.',
              control: Switch(
                value: _blockOverLimit,
                onChanged: sellReady ? (v) => setState(() => _blockOverLimit = v) : null,
              ),
            ),
          ],
        ),
        SettingsSection(
          title: 'Bao lâu phải trả',
          icon: Icons.event_outlined,
          children: [
            SettingsTile(
              anchor: 'debtTerm',
              divider: false,
              label: 'Hạn thanh toán',
              help: 'Trống = không theo dõi quá hạn',
              control: SizedBox(
                width: 130,
                child: TextField(
                  controller: _term,
                  enabled: canEditSell,
                  textAlign: TextAlign.right,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
                  decoration: _dec('ngày'),
                ),
              ),
            ),
            SettingsTile(
              anchor: 'debtOverdue',
              label: 'Chặn bán nợ thêm khi có đơn quá hạn',
              help: term > 0
                  ? 'Đơn nợ lâu hơn $term ngày. Tắt: chỉ cảnh báo.'
                  : 'Nhập hạn thanh toán trước thì mới theo dõi được đơn quá hạn.',
              control: Switch(
                value: _blockOverdue,
                onChanged: sellReady && term > 0 ? (v) => setState(() => _blockOverdue = v) : null,
              ),
            ),
          ],
        ),
      ],
    );
  }

  InputDecoration _dec(String suffix) => InputDecoration(
        isDense: true,
        suffixText: tr(suffix),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      );
}
