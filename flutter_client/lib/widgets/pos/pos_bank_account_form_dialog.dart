import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../models/cash_transaction.dart';
import '../../services/api_service.dart';
import '../../utils/pos_bank_account_number.dart';
import '../../utils/pos_vietqr_helper.dart';
import '../../utils/responsive_helper.dart';
import '../notification_overlay.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

const _kiotBlue = PosTheme.kiotBlue;

/// Form thêm/sửa tài khoản ngân hàng (dùng trong POS).
/// [initialBankBin] / [initialAccountNumber]: điền sẵn khi thêm mới (vd. đọc từ ảnh QR tĩnh của ngân hàng).
Future<bool> showPosBankAccountFormDialog(
  BuildContext context, {
  BankAccount? account,
  String? initialBankBin,
  String? initialAccountNumber,
}) async {
  final api = ApiService();
  final banksRes = await api.getVietQRBanks();
  if (!context.mounted) return false;
  if (banksRes['isSuccess'] != true || banksRes['data'] is! List) {
    NotificationOverlayManager().showError(
      title: 'Không tải được danh sách ngân hàng',
      message: banksRes['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
    );
    return false;
  }
  final banks = (banksRes['data'] as List)
      .map((e) => VietQRBank.fromJson(e as Map<String, dynamic>))
      .toList();

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => _PosBankAccountFormDialog(
      account: account,
      vietQRBanks: banks,
      initialBankBin: initialBankBin,
      initialAccountNumber: initialAccountNumber,
    ),
  );
  return ok == true;
}

class _PosBankAccountFormDialog extends StatefulWidget {
  const _PosBankAccountFormDialog({
    this.account,
    required this.vietQRBanks,
    this.initialBankBin,
    this.initialAccountNumber,
  });

  final BankAccount? account;
  final List<VietQRBank> vietQRBanks;
  final String? initialBankBin;
  final String? initialAccountNumber;

  @override
  State<_PosBankAccountFormDialog> createState() =>
      _PosBankAccountFormDialogState();
}

class _PosBankAccountFormDialogState extends State<_PosBankAccountFormDialog> {
  final _formKey = GlobalKey<FormState>();
  final _api = ApiService();
  final _accountNameCtrl = TextEditingController();
  final _accountNumberCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  String? _selectedBankCode;
  bool _isDefault = false;
  bool _saving = false;

  /// VA Tingee: số do Tingee cấp — đổi tay là QR trỏ về số không có thật.
  bool get _isTingeeVa => widget.account != null && PosVietQrHelper.isTingeeVaRecord(widget.account!);

  @override
  void initState() {
    super.initState();
    final a = widget.account;
    if (a != null) {
      _accountNameCtrl.text = a.accountName;
      _accountNumberCtrl.text = a.accountNumber;
      // bankCode lưu BIN; tài khoản cũ có thể lưu mã («VCB») — quy về BIN, không thì để trống
      // (giá trị không có trong danh sách làm ô chọn ngân hàng báo lỗi, không mở được form).
      final banks = widget.vietQRBanks;
      _selectedBankCode = banks.any((b) => b.bin == a.bankCode)
          ? a.bankCode
          : banks.where((b) => b.code == a.bankCode).map((b) => b.bin).firstOrNull;
      _noteCtrl.text = a.note ?? '';
      _isDefault = a.isDefault;
    } else if (widget.vietQRBanks.isNotEmpty) {
      final bin = (widget.initialBankBin ?? '').trim();
      _selectedBankCode = widget.vietQRBanks.any((b) => b.bin == bin) ? bin : widget.vietQRBanks.first.bin;
      _accountNumberCtrl.text = PosBankAccountNumber.normalize(widget.initialAccountNumber);
    }
  }

  @override
  void dispose() {
    _accountNameCtrl.dispose();
    _accountNumberCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  VietQRBank get _bank => widget.vietQRBanks.firstWhere(
        (b) => b.bin == _selectedBankCode,
        orElse: () => widget.vietQRBanks.first,
      );

  Future<void> _save() async {
    if (!_formKey.currentState!.validate() || _selectedBankCode == null) return;
    setState(() => _saving = true);
    final bank = _bank;
    final data = {
      'accountName': _accountNameCtrl.text.trim(),
      'accountNumber': PosBankAccountNumber.normalize(_accountNumberCtrl.text),
      'bankCode': bank.bin,
      'bankName': bank.name,
      'bankShortName': bank.shortName,
      'bankLogoUrl': bank.logoUrl,
      'isDefault': _isDefault,
      if (_noteCtrl.text.trim().isNotEmpty) 'note': _noteCtrl.text.trim(),
      // Sửa: giữ trạng thái đang dùng / ngừng (thiếu trường này máy chủ coi là «đang dùng»).
      if (widget.account != null) 'isActive': widget.account!.isActive,
    };

    final res = widget.account == null
        ? await _api.createBankAccount(data)
        : await _api.updateBankAccount(widget.account!.id, data);

    if (!mounted) return;
    setState(() => _saving = false);

    if (res['isSuccess'] == true) {
      Navigator.pop(context, true);
      // Máy chủ có thể kèm lưu ý (vd. cửa hàng chưa có tài khoản nhận tiền mặc định).
      final note = (res['message'] ?? '').toString().trim();
      NotificationOverlayManager().showSuccess(
        title: 'Thành công',
        message: note.isNotEmpty
            ? note
            : widget.account == null ? 'Đã thêm tài khoản' : 'Đã cập nhật tài khoản',
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được tài khoản',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = Responsive.isMobile(context);
    final title = widget.account == null ? 'Thêm tài khoản NH' : 'Sửa tài khoản NH';

    final form = Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String>(
            value: _selectedBankCode,
            // Bắt buộc: mục có Expanded → không isExpanded thì ô đã chọn vẽ rỗng
            // (chọn Vietcombank xong ô «Ngân hàng» vẫn trống).
            isExpanded: true,
            decoration: InputDecoration(
              labelText: tr('Ngân hàng *'),
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.account_balance),
            ),
            items: widget.vietQRBanks
                .map(
                  (b) => DropdownMenuItem(
                    value: b.bin,
                    child: Row(
                      children: [
                        if (b.logoUrl.isNotEmpty)
                          // Logo ngân hàng là ảnh ngang — 22×22 chỉ còn vệt ~10px cao.
                          CachedNetworkImage(
                            imageUrl: b.logoUrl,
                            width: 56,
                            height: 24,
                            fit: BoxFit.contain,
                            // Ô đã có biểu tượng ngân hàng ở đầu — logo lỗi thì để trống, tránh 2 biểu tượng.
                            errorWidget: (_, __, ___) => const SizedBox.shrink(),
                          ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(trLabel(b.shortName),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14)),
                        ),
                      ],
                    ),
                  ),
                )
                .toList(),
            onChanged: (v) => setState(() => _selectedBankCode = v),
            validator: (v) => v == null ? 'Chọn ngân hàng' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _accountNameCtrl,
            decoration: InputDecoration(
              labelText: tr('Tên chủ tài khoản *'),
              border: OutlineInputBorder(),
            ),
            textCapitalization: TextCapitalization.characters,
            validator: (v) =>
                v == null || v.trim().isEmpty ? 'Nhập tên chủ tài khoản' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _accountNumberCtrl,
            readOnly: _isTingeeVa,
            decoration: InputDecoration(
              labelText: tr('Số tài khoản *'),
              helperText: _isTingeeVa
                  ? tr('Số VA do Tingee cấp — không đổi được')
                  : tr('Nhận cả chữ và số (tài khoản định danh, tài khoản gắn loa)'),
              border: OutlineInputBorder(),
            ),
            // Bàn phím chữ: tài khoản định danh / gắn loa có chữ (vd. MS00P…) — bàn phím số không gõ được.
            keyboardType: TextInputType.visiblePassword,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            inputFormatters: PosBankAccountNumber.inputFormatters,
            validator: (v) {
              final err = PosBankAccountNumber.validate(v);
              return err == null ? null : tr(err);
            },
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _noteCtrl,
            decoration: InputDecoration(
              labelText: tr('Ghi chú'),
              border: OutlineInputBorder(),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Tài khoản mặc định VietQR')),
            value: _isDefault,
            onChanged: (v) => setState(() => _isDefault = v),
          ),
        ],
      ),
    );

    if (isMobile) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(
            title: Text(tr(title)),
            leading: IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.pop(context, false),
            ),
          ),
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: form,
          ),
          bottomNavigationBar: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: _kiotBlue),
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                      )
                    : Text(tr(widget.account == null ? 'Tạo tài khoản' : 'Lưu')),
              ),
            ),
          ),
        ),
      );
    }

    return AlertDialog(
      title: Text(tr(title)),
      // Cửa sổ thấp (laptop phóng chữ, máy 7 inch): cuộn được, không mất ô cuối. Chừa 6 px cho nhãn nổi của ô đầu.
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(padding: const EdgeInsets.only(top: 6), child: form),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Huỷ'))),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: _kiotBlue),
          onPressed: _saving ? null : _save,
          child: Text(tr(widget.account == null ? 'Tạo' : 'Lưu')),
        ),
      ],
    );
  }
}
