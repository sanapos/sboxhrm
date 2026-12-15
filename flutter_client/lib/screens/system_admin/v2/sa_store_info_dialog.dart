import 'package:flutter/material.dart';

import '../../../data/vietnam_provinces.dart';
import '../../../l10n/app_tr.dart';
import '../../../services/api_service.dart';
import 'sa_v2_common.dart';

/// Đổi tên / sửa thông tin cửa hàng (Store.Name — tên hệ thống, khác «tên in hóa đơn» trong Thiết lập SBOX).
/// [data] là bản đọc từ GET /api/system-admin/stores/{id}: PUT ghi đè cả 5 trường nên luôn gửi lại đủ.
class StoreInfoDialog extends StatefulWidget {
  const StoreInfoDialog({super.key, required this.api, required this.storeId, required this.data});
  final ApiService api;
  final String storeId;
  final Map<String, dynamic> data;

  @override
  State<StoreInfoDialog> createState() => _StoreInfoDialogState();
}

class _StoreInfoDialogState extends State<StoreInfoDialog> {
  String _text(String key) => '${widget.data[key] ?? ''}';

  late final _name = TextEditingController(text: _text('name'));
  late final _desc = TextEditingController(text: _text('description'));
  late final _address = TextEditingController(text: _text('address'));
  late final _phone = TextEditingController(text: _text('phone'));
  // Tỉnh cũ không khớp danh sách mới vẫn giữ nguyên khi lưu (chỉ đổi khi chọn lại).
  late String? _province = vnMatchProvinceName(widget.data['province']?.toString()) ??
      (_text('province').trim().isEmpty ? null : _text('province'));
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_name, _desc, _address, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _saving) return;
    setState(() => _saving = true);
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
    if (saOk(context, r, 'Cập nhật cửa hàng thành công')) Navigator.pop(context, true);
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
    return AlertDialog(
      title: Text(tr('Chỉnh sửa cửa hàng')),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 4),
            _field(_name, 'Tên cửa hàng', Icons.store_outlined),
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
