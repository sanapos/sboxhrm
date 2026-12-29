import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart';

import '../../models/cash_transaction.dart';
import '../../utils/pos_einvoice_qr.dart';
import '../../utils/pos_vietqr_helper.dart';
import 'pos_theme.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
const _kiotBlue = PosTheme.kiotBlue;

/// Hiển thị mã VietQR động theo số tiền.
class PosVietQrPaymentPanel extends StatefulWidget {
  const PosVietQrPaymentPanel({
    super.key,
    required this.accounts,
    required this.amount,
    this.preferredAccountId,
    this.description,
    this.title = 'VietQR thanh toán',
    this.lockAccountSelection = false,
    this.compact = false,
    this.onAccountChanged,
  });

  final List<BankAccount> accounts;
  final double amount;
  final String? preferredAccountId;
  final String? description;
  final String title;
  final bool lockAccountSelection;
  final bool compact;
  final ValueChanged<BankAccount>? onAccountChanged;

  @override
  State<PosVietQrPaymentPanel> createState() => _PosVietQrPaymentPanelState();
}

class _PosVietQrPaymentPanelState extends State<PosVietQrPaymentPanel> {
  late BankAccount? _account;
  final _money = NumberFormat('#,##0', 'vi_VN');

  @override
  void initState() {
    super.initState();
    _account = PosVietQrHelper.resolveAccount(
      widget.accounts,
      preferredId: widget.preferredAccountId,
    );
  }

  @override
  void didUpdateWidget(covariant PosVietQrPaymentPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // So theo id: màn bán dựng list TK mới mỗi lần build — so theo đối tượng list làm TK vừa chọn bị đặt lại về mặc
    // định ngay lần vẽ sau (QR nhảy về TK cũ).
    if (!_sameAccountIds(oldWidget.accounts, widget.accounts) ||
        oldWidget.preferredAccountId != widget.preferredAccountId) {
      _account = PosVietQrHelper.resolveAccount(
        widget.accounts,
        preferredId: widget.preferredAccountId,
      );
    } else if (_account != null) {
      for (final a in widget.accounts) {
        if (a.id == _account!.id) {
          _account = a;
          break;
        }
      }
    }
  }

  static bool _sameAccountIds(List<BankAccount> a, List<BankAccount> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  String? get _qrUrl {
    final acc = _account;
    if (acc == null || widget.amount <= 0) return null;
    return PosVietQrHelper.qrImageUrl(
      account: acc,
      amount: widget.amount,
      description: widget.description,
    );
  }

  /// Mã VietQR dựng tại máy (TK có BIN 6 số, gồm cả ví loa MoMo 971025): hiện ngay, không cần tải ảnh
  /// img.vietqr.io (mạng chậm / mất mạng là mất mã). null → quay về ảnh tải từ mạng như cũ.
  String? _localQrSvg(double size) {
    final acc = _account;
    if (acc == null || widget.amount <= 0) return null;
    final payload = PosVietQrHelper.emvPayload(
      bankBin: PosVietQrHelper.bankBinOf(acc.bankCode) ?? acc.bankShortName ?? '',
      accountNumber: acc.accountNumber,
      amount: widget.amount,
      description: widget.description,
    );
    if (payload == null) return null;
    final svg = posQrSvg(payload, size: size);
    return svg.isEmpty ? null : svg;
  }

  @override
  Widget build(BuildContext context) {
    final acc = _account;
    if (acc == null || widget.accounts.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.orange.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.orange.shade200),
        ),
        child: Text(tr('Chưa có tài khoản ngân hàng. Vào Thiết lập SBOX › Tài khoản nhận tiền để thêm.'),
          style: TextStyle(fontSize: 12),
        ),
      );
    }

    final qrSize = widget.compact ? 160.0 : 220.0;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: PosTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.qr_code_2, color: _kiotBlue, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(tr(widget.title),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              Text(tr('${_money.format(widget.amount)} đ'),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: _kiotBlue,
                ),
              ),
            ],
          ),
          if (widget.accounts.length > 1 && !widget.lockAccountSelection) ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: acc.id,
              isDense: true,
              decoration: InputDecoration(
                labelText: tr('Tài khoản nhận'),
                border: OutlineInputBorder(),
                isDense: true,
                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: widget.accounts
                  .map(
                    (a) => DropdownMenuItem(
                      value: a.id,
                      child: Text(
                        '${a.bankShortName ?? a.bankName} · ${a.accountNumber}'
                        '${a.isDefault ? tr(' (Mặc định)') : ''}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (id) {
                if (id == null) return;
                setState(() {
                  _account = widget.accounts.firstWhere((a) => a.id == id);
                });
                widget.onAccountChanged?.call(_account!);
              },
            ),
          ] else ...[
            const SizedBox(height: 6),
            Text(
              '${acc.bankShortName ?? acc.bankName} · ${acc.accountNumber}',
              style: TextStyle(fontSize: 11, color: SboxColors.slate700),
            ),
            Text(
              trLabel(acc.accountName),
              style: TextStyle(fontSize: 11, color: SboxColors.slate600),
            ),
          ],
          const SizedBox(height: 10),
          Center(
            child: _qrUrl == null
                ? SizedBox(
                    width: qrSize,
                    height: qrSize,
                    child: const Center(child: CircularProgressIndicator()),
                  )
                : Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: SboxColors.slate300),
                    ),
                    child: _localQrSvg(qrSize) != null
                        ? SvgPicture.string(
                            _localQrSvg(qrSize)!,
                            width: qrSize,
                            height: qrSize,
                          )
                        : CachedNetworkImage(
                      imageUrl: _qrUrl!,
                      width: qrSize,
                      height: qrSize,
                      fit: BoxFit.contain,
                      placeholder: (_, __) => SizedBox(
                        width: qrSize,
                        height: qrSize,
                        child: const Center(child: CircularProgressIndicator()),
                      ),
                      errorWidget: (_, __, ___) => SizedBox(
                        width: qrSize,
                        height: qrSize,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.error_outline, color: Colors.red),
                            SizedBox(height: 6),
                            Text(tr('Không tải được mã QR'), style: TextStyle(fontSize: 11)),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
          if (widget.description != null && widget.description!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(tr('Nội dung: ${widget.description!.trim()}'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: SboxColors.slate700),
            ),
          ],
        ],
      ),
    );
  }
}

/// Dialog / full-screen VietQR.
Future<void> showPosVietQrPaymentDialog(
  BuildContext context, {
  required List<BankAccount> accounts,
  required double amount,
  String? preferredAccountId,
  String? description,
  String title = 'VietQR thanh toán',
  String dialogTitle = 'Quét VietQR thanh toán',
  bool lockAccountSelection = false,
  ValueChanged<BankAccount>? onAccountChanged,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr(dialogTitle)),
      content: SizedBox(
        width: 320,
        child: PosVietQrPaymentPanel(
          accounts: accounts,
          amount: amount,
          preferredAccountId: preferredAccountId,
          description: description,
          title: title,
          lockAccountSelection: lockAccountSelection,
          onAccountChanged: onAccountChanged,
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
      ],
    ),
  );
}
