import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/cash_transaction.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/pos_einvoice_qr.dart';
import '../../utils/pos_qr_image_decode.dart';
import '../../utils/pos_sell_print_settings.dart';
import '../../utils/pos_sell_store_settings.dart';
import '../../utils/pos_vietqr_helper.dart';
import '../notification_overlay.dart';
import '../pos_barcode_scanner.dart';
import 'pos_bank_account_form_dialog.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// «QR tĩnh in trên hóa đơn»: cửa hàng chỉ có tấm QR in sẵn của ngân hàng / ví (không tạo được VietQR động)
/// → tải ảnh tấm QR lên, máy đọc nội dung mã và in mã đó trên bill khi không có QR động.
///
/// Mã là VietQR chuyển khoản (NAPAS) thì bill in kèm số tiền cần trả; thẻ còn gợi ý thêm số tài khoản đọc
/// được (thường có chữ, vd. tài khoản định danh) làm tài khoản nhận tiền để có QR động ở màn thanh toán.
class PosStaticQrCard extends StatefulWidget {
  const PosStaticQrCard({
    super.key,
    required this.canEdit,
    required this.bankAccounts,
    this.onBankAccountsChanged,
  });

  final bool canEdit;
  final List<BankAccount> bankAccounts;

  /// Đã thêm tài khoản từ mã QR → màn cha tải lại danh sách tài khoản.
  final VoidCallback? onBankAccountsChanged;

  @override
  State<PosStaticQrCard> createState() => _PosStaticQrCardState();
}

class _PosStaticQrCardState extends State<PosStaticQrCard> {
  bool _loading = true;
  bool _saving = false;
  String _payload = '';
  Uint8List? _preview;
  bool _printOnReceipt = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final store = await PosSellStoreSettings.load();
    final print = await PosSellPrintSettings.load();
    if (!mounted) return;
    setState(() {
      _payload = store.staticQrPayload.trim();
      _printOnReceipt = print.printVietQrOnReceipt;
      _loading = false;
    });
    await _renderPreview();
  }

  Future<void> _renderPreview() async {
    final p = _payload;
    final png = p.isEmpty ? null : await posQrPngBytes(p, size: 220);
    if (!mounted || p != _payload) return;
    setState(() => _preview = png);
  }

  Future<void> _save(String payload) async {
    if (!widget.canEdit) return;
    setState(() => _saving = true);
    // Bản mới nhất trên máy chủ, chỉ ghi nhóm mã tĩnh (không đè thiết lập máy khác vừa đổi).
    final fresh = await PosSellStoreSettings.loadFresh();
    final err = fresh.error ??
        await fresh.settings
            .copyWith(staticQrPayload: payload)
            .save(sections: {PosSellStoreSection.staticQr});
    if (!mounted) return;
    setState(() => _saving = false);
    if (err != null) {
      NotificationOverlayManager().showError(title: tr('Không lưu được mã QR tĩnh'), message: err);
      return;
    }
    setState(() => _payload = payload.trim());
    unawaited(_renderPreview());
    // Công tắc in QR (theo từng máy) mặc định tắt: lưu mã xong mà quên bật thì bill không bao giờ có mã
    // — người dùng báo «QR tĩnh không in ra». Lưu mã trên máy nào thì bật in QR cho máy đó.
    final turnedOn = payload.trim().isNotEmpty && !_printOnReceipt;
    if (turnedOn) await _setPrintOnReceipt(true);
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(
      title: tr('Đã lưu'),
      message: payload.trim().isEmpty
          ? tr('Đã gỡ mã QR tĩnh')
          : tr(turnedOn
              ? 'Đã bật «In mã QR trên hóa đơn» cho máy này. Phiếu tạm tính / hóa đơn chưa thu đủ sẽ in mã QR này khi không có VietQR động.'
              : 'Phiếu tạm tính / hóa đơn chưa thu đủ sẽ in mã QR này khi không có VietQR động.'),
    );
  }

  Future<void> _pickImage() async {
    if (!widget.canEdit || _saving) return;
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() => _saving = true);
    // Giải mã ảnh lớn mất vài trăm ms — nhường khung hình để vòng quay hiện trước.
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final raw = posDecodeQrFromImageBytes(bytes);
    if (!mounted) return;
    setState(() => _saving = false);
    if (raw == null || raw.isEmpty) {
      NotificationOverlayManager().showError(
        title: tr('Không đọc được mã QR'),
        message: tr('Ảnh chưa thấy mã QR rõ nét — chụp thẳng, gần, đủ sáng (cắt sát tấm QR càng tốt), hoặc dùng «Quét bằng camera».'),
      );
      return;
    }
    await _save(raw);
  }

  Future<void> _scan() async {
    if (!widget.canEdit || _saving) return;
    final raw = (await scanBarcodeWithCamera(context) ?? '').trim();
    if (!mounted || raw.isEmpty) return;
    await _save(raw);
  }

  Future<void> _setPrintOnReceipt(bool on) async {
    setState(() => _printOnReceipt = on);
    final s = await PosSellPrintSettings.load();
    await s.copyWith(printVietQrOnReceipt: on).save();
  }

  Future<void> _addAccountFromQr(({String bin, String account, String service}) t) async {
    final ok = await showPosBankAccountFormDialog(
      context,
      initialBankBin: t.bin,
      initialAccountNumber: t.account,
    );
    if (ok) widget.onBankAccountsChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(12),
        child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final edit = widget.canEdit && !_saving;
    final t = _payload.isEmpty ? null : PosVietQrHelper.parseVietQrTransfer(_payload);
    final accountKnown = t != null &&
        widget.bankAccounts.any((a) => a.accountNumber.trim().toUpperCase() == t.account.toUpperCase());
    final hasDynamic = widget.bankAccounts.any((a) => a.isActive && a.bankCode.trim().isNotEmpty);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr('Ngân hàng không tạo được VietQR động, hoặc cửa hàng chỉ có tấm QR in sẵn của ngân hàng / ví: tải ảnh tấm QR lên, hóa đơn sẽ in mã này.'),
          style: const TextStyle(fontSize: 13, height: 1.35, color: SboxColors.slate600),
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 128,
              height: 128,
              decoration: BoxDecoration(
                color: SboxColors.slate50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: SboxColors.border),
              ),
              padding: const EdgeInsets.all(6),
              child: _preview == null
                  ? const Icon(Icons.qr_code_2_rounded, size: 48, color: SboxColors.slate400)
                  : Image.memory(_preview!, fit: BoxFit.contain, filterQuality: FilterQuality.none),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _payload.isEmpty
                        ? tr('Chưa có mã QR tĩnh')
                        : t != null
                            ? tr('VietQR · ${_bankName(t.bin)} · TK ${t.account}')
                            : tr('Mã QR khác (ví / đường dẫn)'),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  if (_payload.isNotEmpty)
                    Text(
                      t != null && t.service == 'QRIBFTTA'
                          ? tr('Hóa đơn in mã kèm số tiền cần trả — khách quét không phải gõ tiền.')
                          : tr('Hóa đơn in nguyên mã — khách tự nhập số tiền khi quét.'),
                      style: const TextStyle(fontSize: 12, height: 1.35, color: SboxColors.slate600),
                    ),
                  if (hasDynamic && _payload.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        tr('Đã có tài khoản ngân hàng ở trên → hóa đơn in VietQR động; mã tĩnh chỉ dùng khi không tạo được mã động.'),
                        style: const TextStyle(fontSize: 12, height: 1.35, color: SboxColors.slate600),
                      ),
                    ),
                  const SizedBox(height: 6),
                  Wrap(spacing: 4, runSpacing: 0, children: [
                    TextButton.icon(
                      onPressed: edit ? _pickImage : null,
                      icon: _saving
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.image_outlined, size: 18),
                      label: Text(tr(_payload.isEmpty ? 'Tải ảnh QR' : 'Đổi ảnh QR')),
                    ),
                    TextButton.icon(
                      onPressed: edit ? _scan : null,
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                      label: Text(tr('Quét bằng camera')),
                    ),
                    if (_payload.isNotEmpty)
                      TextButton(
                        onPressed: edit ? () => _save('') : null,
                        child: Text(tr('Gỡ'), style: const TextStyle(color: SboxColors.danger)),
                      ),
                  ]),
                ],
              ),
            ),
          ],
        ),
        if (t != null && !accountKnown && widget.canEdit)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: OutlinedButton.icon(
              onPressed: () => _addAccountFromQr(t),
              icon: const Icon(Icons.add_card_outlined, size: 18),
              label: Text(tr('Thêm TK ${t.account} làm tài khoản nhận tiền (có VietQR động)')),
            ),
          ),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(tr('In mã QR trên hóa đơn (máy này)')),
          subtitle: Text(tr('Cùng công tắc «In mã VietQR trên hóa đơn» ở Thiết lập SBOX › Máy in')),
          value: _printOnReceipt,
          onChanged: _setPrintOnReceipt,
        ),
      ],
    );
  }

  static String _bankName(String bin) {
    const names = {
      '970407': 'Techcombank', '970436': 'Vietcombank', '970415': 'VietinBank', '970418': 'BIDV',
      '970405': 'Agribank', '970422': 'MB', '970416': 'ACB', '970432': 'VPBank', '970423': 'TPBank',
      '970403': 'Sacombank', '970437': 'HDBank', '970441': 'VIB', '970443': 'SHB', '970426': 'MSB',
    };
    return names[bin] ?? 'BIN $bin';
  }
}
