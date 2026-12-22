import 'package:flutter/material.dart';

import '../../models/cash_transaction.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/pos_transfer_priority.dart';
import '../../utils/pos_vietqr_helper.dart';
import '../notification_overlay.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Một nguồn nhận chuyển khoản trong danh sách ưu tiên.
class PosTransferPriorityEntry {
  const PosTransferPriorityEntry({
    required this.key,
    required this.label,
    required this.detail,
    required this.icon,
  });

  final String key;
  final String label;
  final String detail;
  final IconData icon;
}

/// Các nguồn đang dùng được, theo đúng thứ tự màn bán đang áp dụng (ẩn bản ghi VA của Tingee — đã gộp vào «Tingee»).
List<PosTransferPriorityEntry> buildPosTransferPriorityEntries({
  required List<BankAccount> accounts,
  required List<String> savedOrder,
  required bool tingeeAvailable,
  required bool preferTingee,
  required bool momoAutoConfirm,
  String? momoAccountNumber,
  String? preferredBankId,
}) {
  final momo = (momoAccountNumber ?? '').trim();
  final byKey = <String, PosTransferPriorityEntry>{
    if (tingeeAvailable)
      PosTransferPriority.tingeeKey: const PosTransferPriorityEntry(
        key: PosTransferPriority.tingeeKey,
        label: 'Tingee QR',
        detail: 'Tự báo có tiền',
        icon: Icons.bolt_rounded,
      ),
    for (final a in accounts)
      if (!PosVietQrHelper.isTingeeVaRecord(a))
        a.id.toLowerCase(): PosTransferPriorityEntry(
          key: a.id.toLowerCase(),
          label: a.bankShortName ?? a.bankName,
          detail: '${a.accountNumber} · ${a.accountName}',
          icon: Icons.account_balance_outlined,
        ),
    if (momo.isNotEmpty)
      PosTransferPriority.momoKey: PosTransferPriorityEntry(
        key: PosTransferPriority.momoKey,
        label: 'Loa MoMo QR',
        detail: momoAutoConfirm ? 'Tự báo có tiền' : 'Thu ngân nghe loa rồi bấm thanh toán',
        icon: Icons.volume_up_rounded,
      ),
  };
  final order = PosTransferPriority.resolve(
    saved: savedOrder,
    available: byKey.keys.toList(),
    defaultKey: PosTransferPriority.defaultKey(
      accounts: accounts,
      tingeeAvailable: tingeeAvailable,
      preferTingee: preferTingee,
      momoAvailable: momo.isNotEmpty,
      momoAutoConfirm: momoAutoConfirm,
      preferredBankId: preferredBankId,
    ),
  );
  return [for (final k in order) byKey[k]!];
}

/// Hộp sắp thứ tự ưu tiên. Trả về thứ tự đã lưu, hoặc null nếu bỏ qua.
Future<List<String>?> showPosTransferPriorityDialog(
  BuildContext context, {
  required List<PosTransferPriorityEntry> entries,
}) =>
    showDialog<List<String>>(
      context: context,
      builder: (_) => _PosTransferPriorityDialog(entries: entries),
    );

class _PosTransferPriorityDialog extends StatefulWidget {
  const _PosTransferPriorityDialog({required this.entries});
  final List<PosTransferPriorityEntry> entries;

  @override
  State<_PosTransferPriorityDialog> createState() => _PosTransferPriorityDialogState();
}

class _PosTransferPriorityDialogState extends State<_PosTransferPriorityDialog> {
  late final List<PosTransferPriorityEntry> _items = [...widget.entries];
  bool _saving = false;

  void _move(int from, int to) => setState(() => _items.insert(to, _items.removeAt(from)));

  Future<void> _save() async {
    setState(() => _saving = true);
    final order = [for (final e in _items) e.key];
    final res = await ApiService().putPosTransferOrder(order);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      Navigator.pop(context, order);
      return;
    }
    setState(() => _saving = false);
    final m = (res['message'] ?? '').toString().trim();
    NotificationOverlayManager().showError(
      title: tr('Chưa lưu được thứ tự'),
      message: m.isNotEmpty ? m : tr('Thử lại sau'),
    );
  }

  Widget _row(int i) {
    final e = _items[i];
    final first = i == 0;
    return Container(
      key: ValueKey(e.key),
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: first ? PosTheme.kiotBlueLight : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: first ? PosTheme.kiotBlue : PosTheme.border),
      ),
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(e.icon, size: 22, color: first ? PosTheme.kiotBlue : PosTheme.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(e.label),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: PosTheme.textPrimary)),
                  Text(first ? '${tr('Mặc định')} · ${tr(e.detail)}' : tr(e.detail),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                ],
              ),
            ),
          ),
          if (!first)
            IconButton(
              tooltip: tr('Đưa lên đầu'),
              onPressed: _saving ? null : () => _move(i, 0),
              icon: const Icon(Icons.vertical_align_top, color: PosTheme.kiotBlue),
            ),
          ReorderableDragStartListener(
            index: i,
            enabled: !_saving,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 14),
              child: Icon(Icons.drag_handle, color: SboxColors.slate500),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(tr('Ưu tiên nhận chuyển khoản')),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Tài khoản đứng đầu được chọn sẵn khi bấm «Chuyển khoản». Áp dụng cho mọi máy bán hàng của cửa hàng.'),
              style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: ReorderableListView.builder(
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                itemCount: _items.length,
                onReorder: (from, to) => _move(from, to > from ? to - 1 : to),
                itemBuilder: (_, i) => _row(i),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: Text(tr('Hủy'))),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(tr('Lưu')),
        ),
      ],
    );
  }
}
