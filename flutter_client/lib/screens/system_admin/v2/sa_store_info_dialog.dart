import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../data/vietnam_provinces.dart';
import '../../../l10n/app_tr.dart';
import '../../../services/api_service.dart';
import '../../../widgets/sbox/sbox_ui.dart';
import 'sa_v2_common.dart';

/// Đổi tên / mã / thông tin cửa hàng (Store.Name — tên hệ thống, khác «tên in hóa đơn» trong Thiết lập SBOX).
/// [data] là bản đọc từ GET /api/system-admin/stores/{id}: PUT ghi đè cả 5 trường nên luôn gửi lại đủ.
/// Mã cửa hàng (mã đăng nhập) đổi qua PUT .../stores/{id}/code sau khi xác nhận; mã cũ vẫn đăng nhập được.
class StoreInfoDialog extends StatefulWidget {
  const StoreInfoDialog({super.key, required this.api, required this.storeId, required this.data});
  final ApiService api;
  final String storeId;
  final Map<String, dynamic> data;

  @override
  State<StoreInfoDialog> createState() => _StoreInfoDialogState();
}

/// Mã cửa hàng: chữ thường không dấu và số (cùng quy tắc StoreCodeRules phía máy chủ).
class _StoreCodeFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    final t = newValue.text.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    if (t == newValue.text) return newValue;
    return TextEditingValue(text: t, selection: TextSelection.collapsed(offset: t.length));
  }
}

class _StoreInfoDialogState extends State<StoreInfoDialog> {
  String _text(String key) => '${widget.data[key] ?? ''}';

  late final _name = TextEditingController(text: _text('name'));
  late final _code = TextEditingController(text: _text('code').toLowerCase());
  late final _desc = TextEditingController(text: _text('description'));
  late final _address = TextEditingController(text: _text('address'));
  late final _phone = TextEditingController(text: _text('phone'));
  // Tỉnh cũ không khớp danh sách mới vẫn giữ nguyên khi lưu (chỉ đổi khi chọn lại).
  late String? _province = vnMatchProvinceName(widget.data['province']?.toString()) ??
      (_text('province').trim().isEmpty ? null : _text('province'));
  // Mã đang lưu trên máy chủ — đổi mã xong mà lưu thông tin lỗi thì bấm Lưu lại không đổi mã lần nữa.
  late String _savedCode = _text('code').toLowerCase();
  bool _saving = false;

  List<String> get _previousCodes =>
      _text('previousCodes').split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  @override
  void dispose() {
    for (final c in [_name, _code, _desc, _address, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<bool> _confirmCodeChange(String from, String to) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đổi mã cửa hàng?')),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(from, style: SboxType.bodyStrong(SboxColors.textSecondary)),
              const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Icon(Icons.arrow_forward, size: 18)),
              Text(to, style: SboxType.bodyStrong()),
            ]),
            const SizedBox(height: 12),
            Text(tr('Nhân viên đăng nhập bằng mã mới. Mã cũ vẫn đăng nhập được và không cửa hàng nào khác lấy được; ảnh, tệp và dữ liệu giữ nguyên.')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Xác nhận đổi mã'))),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _saving) return;
    final newCode = _code.text.trim().toLowerCase();
    final codeChanged = newCode.isNotEmpty && newCode != _savedCode;
    if (codeChanged && !await _confirmCodeChange(_savedCode, newCode)) return;
    if (!mounted) return;
    setState(() => _saving = true);
    if (codeChanged) {
      final rc = await widget.api.saChangeStoreCode(widget.storeId, newCode);
      if (!mounted) return;
      if (rc['isSuccess'] != true) {
        setState(() => _saving = false);
        saToast(context, '${rc['message'] ?? 'Chưa lưu được. Kiểm tra kết nối rồi thử lại.'}', error: true);
        return;
      }
      _savedCode = newCode;
    }
    final r = await widget.api.updateStore(
      widget.storeId,
      name: _name.text.trim(),
      description: _desc.text.trim(),
      address: _address.text.trim(),
      province: _province?.trim(),
      phone: _phone.text.trim(),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (saOk(context, r, codeChanged ? 'Đã đổi mã cửa hàng' : 'Cập nhật cửa hàng thành công')) Navigator.pop(context, true);
  }

  Widget _field(TextEditingController c, String label, IconData icon, {TextInputType? keyboard}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          keyboardType: keyboard,
          decoration: saInput(label).copyWith(prefixIcon: Icon(icon, size: 20)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final prev = _previousCodes;
    return AlertDialog(
      title: Text(tr('Chỉnh sửa cửa hàng')),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 4),
            _field(_name, 'Tên cửa hàng', Icons.store_outlined),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: TextField(
                controller: _code,
                maxLength: 20,
                inputFormatters: [_StoreCodeFormatter()],
                decoration: saInput('Mã cửa hàng').copyWith(
                  helperText: tr('Mã đăng nhập. Đổi mã thì mã cũ vẫn đăng nhập được.') +
                      (prev.isEmpty ? '' : '\n${tr('Mã cũ')}: ${prev.join(', ')}'),
                  helperMaxLines: 3,
                  prefixIcon: const Icon(Icons.vpn_key_outlined, size: 20),
                  counterText: '',
                ),
              ),
            ),
            _field(_desc, 'Mô tả', Icons.description_outlined),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: DropdownButtonFormField<String>(
                initialValue: _province != null && kVietnamProvinces.contains(_province) ? _province : null,
                isExpanded: true,
                decoration: saInput('Tỉnh / thành phố').copyWith(prefixIcon: const Icon(Icons.location_city_outlined, size: 20)),
                items: kVietnamProvinces.map((p) => DropdownMenuItem(value: p, child: Text(tr(p)))).toList(),
                onChanged: (v) => setState(() => _province = v),
              ),
            ),
            _field(_address, 'Địa chỉ chi tiết', Icons.location_on_outlined),
            _field(_phone, 'Số điện thoại', Icons.phone_outlined, keyboard: TextInputType.phone),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.pop(context), child: Text(tr('Hủy'))),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _name,
          builder: (_, v, __) => FilledButton.icon(
            onPressed: _saving || v.text.trim().isEmpty ? null : _save,
            icon: _saving
                ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save, size: 16),
            label: Text(tr('Lưu')),
          ),
        ),
      ],
    );
  }
}
