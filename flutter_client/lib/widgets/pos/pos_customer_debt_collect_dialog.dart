import 'dart:math';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pos_customer.dart';
import '../../services/api_service.dart';
import '../notification_overlay.dart';
import 'pos_form_keyboard.dart';
import 'pos_numeric_keypad.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../../utils/pos_server_clock.dart';

/// Thu nợ công nợ khách hàng POS.
Future<bool?> showPosCustomerDebtCollectDialog(
  BuildContext context, {
  required PosCustomer customer,
}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => PosCustomerDebtCollectDialog(customer: customer),
  );
}

class PosCustomerDebtCollectDialog extends StatefulWidget {
  const PosCustomerDebtCollectDialog({super.key, required this.customer});

  final PosCustomer customer;

  @override
  State<PosCustomerDebtCollectDialog> createState() =>
      _PosCustomerDebtCollectDialogState();
}

class _PosCustomerDebtCollectDialogState extends State<PosCustomerDebtCollectDialog> {
  final _api = ApiService();
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  String _method = 'Tiền mặt';
  bool _saving = false;
  /// Một mã cho mỗi lần mở hộp: bấm lại sau khi mất mạng / hết giờ chờ không ghi phiếu thu thứ hai.
  final String _requestId =
      'debt-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';

  static const _methods = ['Tiền mặt', 'Chuyển khoản', 'Thẻ', 'Khác'];

  @override
  void initState() {
    super.initState();
    if (widget.customer.currentDebt > 0) {
      _amountCtrl.text = _moneyFmt.format(widget.customer.currentDebt);
    }
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  double _parseAmount() {
    final cleaned = _amountCtrl.text.replaceAll(RegExp(r'[^\d]'), '');
    if (cleaned.isEmpty) return 0;
    return double.tryParse(cleaned) ?? 0;
  }

  Future<void> _submit() async {
    final amount = _parseAmount();
    if (amount <= 0) {
      NotificationOverlayManager()
          .showError(title: 'Chưa nhập số tiền', message: tr('Nhập số tiền khách trả rồi bấm lại.'));
      return;
    }
    setState(() => _saving = true);
    final res = await _api.createPosCustomerPayment(widget.customer.id, {
      'amount': amount,
      'paymentMethod': _method,
      'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
      'paidAt': posServerUtcNow().toIso8601String(),
      'clientRequestId': _requestId,
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Thu nợ thành công',
        message: tr('${_moneyFmt.format(amount)} đ — ${widget.customer.name}'),
      );
      Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không thu được nợ',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.customer;
    return wrapPosFormDialog(
      context,
      Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('Thu nợ — ${c.name}'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(tr('Nợ hiện tại: ${_moneyFmt.format(c.currentDebt)} đ'),
                style: const TextStyle(color: PosTheme.textSecondary),
              ),
              // Chỉ thân form cuộn — bàn phím bật (ghi chú), dialog co lại vẫn giữ hàng nút.
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(top: 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Bàn phím số của app (bàn phím số hệ thống lẫn ( ) # * = và che nút).
                      PosNoSoftKeyboardField(
                        controller: _amountCtrl,
                        allowDecimal: false,
                        openKeypadOnTap: posUsesAppKeypad,
                        keypadTitle: 'Số tiền',
                        decoration: PosTheme.inputDecoration(label: 'Số tiền thu *'),
                        style: const TextStyle(fontSize: 16),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        value: _method,
                        decoration: PosTheme.inputDecoration(label: 'Hình thức'),
                        style: const TextStyle(fontSize: 16, color: PosTheme.textPrimary),
                        items: _methods
                            .map((m) => DropdownMenuItem(value: m, child: Text(tr(m))))
                            .toList(),
                        onChanged: _saving ? null : (v) => setState(() => _method = v ?? _method),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _noteCtrl,
                        decoration: PosTheme.inputDecoration(label: 'Ghi chú'),
                        style: const TextStyle(fontSize: 16),
                        maxLines: 2,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Huỷ'))),
                  const Spacer(),
                  FilledButton(
                    onPressed: _saving ? null : _submit,
                    child: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(tr('Xác nhận thu')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
