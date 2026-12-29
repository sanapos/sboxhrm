import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/pos_commercial_profile_local.dart';
import '../../utils/pos_store_logo.dart';
import '../../utils/pos_sell_store_settings.dart';
import '../../widgets/pos/pos_commercial_company_fields.dart';
import '../../widgets/pos/pos_sell_fee_defaults_fields.dart';
import '../../widgets/sbox/sbox_ui.dart';
import '../../widgets/settings/settings_page.dart';

/// Thông tin cửa hàng: tên in hóa đơn, thông tin công ty (báo giá / hợp đồng), logo & con dấu,
/// cách tính VAT, phụ thu & phí giao hàng, điều khoản. Thuế / phụ thu lưu trên server (đồng bộ mọi máy).
class PosStoreSettingsHubScreen extends StatefulWidget {
  const PosStoreSettingsHubScreen({super.key, this.canEditOverride});

  final bool? canEditOverride;

  @override
  State<PosStoreSettingsHubScreen> createState() => _PosStoreSettingsHubScreenState();
}

class _PosStoreSettingsHubScreenState extends State<PosStoreSettingsHubScreen> {
  final _nameCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _companyCtrl = TextEditingController();
  final _taxCtrl = TextEditingController();
  final _companyAddressCtrl = TextEditingController();
  final _companyPhoneCtrl = TextEditingController();
  final _companyEmailCtrl = TextEditingController();
  final _bankNoCtrl = TextEditingController();
  final _bankNameCtrl = TextEditingController();
  final _bankHolderCtrl = TextEditingController();
  final _repCtrl = TextEditingController();
  final _titleCtrl = TextEditingController(text: 'Giám đốc');
  final _termsCtrl = TextEditingController();
  final _warrantyCtrl = TextEditingController();
  final _surchargeNameCtrl = TextEditingController();
  final _surchargeDefaultCtrl = TextEditingController();
  final _deliveryDefaultCtrl = TextEditingController();

  List<TextEditingController> get _ctrls => [
        _nameCtrl, _addressCtrl, _phoneCtrl, _companyCtrl, _taxCtrl, _companyAddressCtrl, _companyPhoneCtrl,
        _companyEmailCtrl, _bankNoCtrl, _bankNameCtrl, _bankHolderCtrl, _repCtrl, _titleCtrl, _termsCtrl,
        _warrantyCtrl, _surchargeNameCtrl, _surchargeDefaultCtrl, _deliveryDefaultCtrl,
      ];

  PosSellTaxMode _taxMode = PosSellTaxMode.includedInPrice;
  double _vatRate = 8;
  bool _enableSurcharge = false;
  bool _enableDeliveryFee = false;
  bool _surchargeIsPercent = false;
  bool _loading = true;
  bool _saving = false;
  /// Không tải được thiết lập bán hàng từ máy chủ → cả trang báo lỗi + «Thử lại» (không sửa trên bản cũ).
  String? _sellError;
  /// Không tải được thông tin công ty → khóa phần công ty / logo / điều khoản, không gửi PUT (tránh ghi chuỗi rỗng
  /// đè tên công ty, MST, tài khoản, xóa logo / con dấu).
  String? _profileError;
  PosSellStoreSettings _sellBase = const PosSellStoreSettings();
  String _stampB64 = '';
  Uint8List? _stampBytes;
  String _logoB64 = '';
  Uint8List? _logoBytes;
  String _savedSnapshot = '';
  /// Phí đang bật riêng trên máy này, máy chủ chưa có → coi là chưa lưu để bấm Lưu được.
  bool _feesDeviceOnly = false;

  bool get _canEdit {
    if (widget.canEditOverride != null) return widget.canEditOverride!;
    try {
      return Provider.of<PermissionProvider>(context, listen: false).canEditPosSetup();
    } catch (_) {
      return false;
    }
  }

  String get _snapshot => [
        ..._ctrls.map((c) => c.text),
        _taxMode.key,
        _vatRate,
        _enableSurcharge,
        _enableDeliveryFee,
        _surchargeIsPercent,
        _stampB64.length,
        _stampB64.hashCode,
        _logoB64.length,
        _logoB64.hashCode,
      ].join('|');

  bool get _dirty => !_loading && _snapshot != _savedSnapshot;

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    for (final c in _ctrls) {
      c.addListener(_rebuild);
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    super.dispose();
  }

  Uint8List? _decodeB64(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    final comma = s.indexOf(',');
    if (s.startsWith('data:') && comma > 0) s = s.substring(comma + 1).trim();
    try {
      return base64Decode(s);
    } catch (_) {
      return null;
    }
  }

  void _toast(String m, {bool error = false}) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr(m)),
        backgroundColor: error ? SboxColors.danger : null,
        behavior: SnackBarBehavior.floating,
      ));

  Future<void> _pickImage({bool logo = false}) async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 640, maxHeight: 640, imageQuality: 92);
    if (file == null || !mounted) return;
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    if (bytes.length > 700 * 1024) {
      _toast('Ảnh cần dưới 700 KB', error: true);
      return;
    }
    setState(() {
      if (logo) {
        _logoBytes = bytes;
        _logoB64 = base64Encode(bytes);
      } else {
        _stampBytes = bytes;
        _stampB64 = base64Encode(bytes);
      }
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _sellError = null;
    });
    // Luôn đọc bản mới nhất trên máy chủ — bản đệm trên máy (trả ngay, tải lại ở nền) có thể cũ,
    // lưu lại sẽ đè thay đổi của máy khác.
    final fresh = await PosSellStoreSettings.loadFresh();
    final s = fresh.settings;
    final profileRes = await ApiService().getPosCommercialProfile();
    final local = await loadLocalCommercialProfile();
    if (!mounted) return;
    Map<String, dynamic> m = const {};
    final profileOk = profileRes['isSuccess'] == true && profileRes['data'] is Map;
    if (profileOk) {
      m = mergeCommercialProfile(Map<String, dynamic>.from(profileRes['data'] as Map), local);
    } else if (local.isNotEmpty) {
      // Chỉ để xem — phần công ty khóa, không lưu.
      m = local;
    }
    if (fresh.error != null) {
      setState(() {
        _sellError = fresh.error;
        _loading = false;
      });
      return;
    }
    String t(String a) => (m[a] ?? m[a[0].toUpperCase() + a.substring(1)] ?? '').toString();
    // Cửa hàng mới chưa lưu thông tin in → điền sẵn tên / địa chỉ / SĐT lúc đăng ký (chủ quán bấm Lưu để dùng).
    var regName = '', regAddress = '', regPhone = '';
    if (s.storeName.trim().isEmpty || s.address.trim().isEmpty || s.phone.trim().isEmpty) {
      final reg = await ApiService().getPosQrOrderTables();
      if (!mounted) return;
      if (reg['isSuccess'] == true && reg['data'] is Map) {
        final d = reg['data'] as Map;
        regName = '${d['storeName'] ?? ''}'.trim();
        regAddress = '${d['storeAddress'] ?? ''}'.trim();
        regPhone = '${d['storePhone'] ?? ''}'.trim();
      }
    }
    setState(() {
      _sellBase = s;
      _profileError = profileOk
          ? null
          : (profileRes['message']?.toString() ?? 'Không tải được thông tin công ty');
      _nameCtrl.text = s.storeName.trim().isNotEmpty ? s.storeName : regName;
      _addressCtrl.text = s.address.trim().isNotEmpty ? s.address : regAddress;
      _phoneCtrl.text = s.phone.trim().isNotEmpty ? s.phone : regPhone;
      _taxMode = s.taxMode;
      _vatRate = s.defaultVatRate;
      _enableSurcharge = s.enableSurcharge;
      _enableDeliveryFee = s.enableDeliveryFee;
      _surchargeIsPercent = s.surchargeIsPercent;
      _surchargeNameCtrl.text = s.surchargeLabel;
      _surchargeDefaultCtrl.text = s.surchargeDefault > 0 ? PosSellStoreSettings.formatAmount(s.surchargeDefault) : '';
      _deliveryDefaultCtrl.text = s.deliveryFeeDefault > 0 ? PosSellStoreSettings.formatAmount(s.deliveryFeeDefault) : '';
      _companyCtrl.text = t('companyName');
      _taxCtrl.text = t('taxCode');
      _companyAddressCtrl.text = t('address');
      _companyPhoneCtrl.text = t('phone');
      _companyEmailCtrl.text = t('email');
      _bankNoCtrl.text = t('bankAccountNumber');
      _bankNameCtrl.text = t('bankName');
      _bankHolderCtrl.text = t('bankAccountHolder');
      _repCtrl.text = t('legalRepresentative');
      _titleCtrl.text = t('legalTitle').trim().isEmpty ? 'Giám đốc' : t('legalTitle');
      _stampB64 = t('stampPngBase64').trim();
      _stampBytes = _decodeB64(_stampB64);
      _logoB64 = t('logoPngBase64').trim();
      _logoBytes = _decodeB64(_logoB64);
      _termsCtrl.text = t('defaultTerms');
      _warrantyCtrl.text = t('warrantyPolicy');
      _loading = false;
      _feesDeviceOnly = fresh.feesOnThisDeviceOnly && _canEdit;
      _savedSnapshot = _feesDeviceOnly ? '' : _snapshot;
    });
  }

  Future<void> _discard() async {
    await _load();
    if (!mounted || !_feesDeviceOnly) return;
    // Phụ thu còn riêng trên máy này thì trang vẫn báo «chưa lưu» sau khi nạp lại — đã bấm bỏ thì thôi nhắc.
    setState(() {
      _feesDeviceOnly = false;
      _savedSnapshot = _snapshot;
    });
  }

  Future<void> _save() async {
    if (!_canEdit) {
      _toast('Chỉ quản lý được lưu thiết lập cửa hàng', error: true);
      return;
    }
    if (_nameCtrl.text.trim().isEmpty) {
      _toast('Nhập tên cửa hàng (in trên hóa đơn)', error: true);
      return;
    }
    setState(() => _saving = true);
    final existing = _sellBase;
    final next = PosSellStoreSettings(
      storeName: _nameCtrl.text.trim(),
      address: _addressCtrl.text.trim(),
      phone: _phoneCtrl.text.trim(),
      taxMode: _taxMode,
      defaultVatRate: _vatRate,
      vietQrBankAccountId: existing.vietQrBankAccountId,
      showVietQrAtPayment: existing.showVietQrAtPayment,
      showPaymentQrOverlay: existing.showPaymentQrOverlay,
      enableSurcharge: _enableSurcharge,
      enableDeliveryFee: _enableDeliveryFee,
      surchargeLabel: _surchargeNameCtrl.text.trim(),
      surchargeIsPercent: _surchargeIsPercent,
      surchargeDefault: PosSellStoreSettings.parseAmount(_surchargeDefaultCtrl.text),
      deliveryFeeDefault: PosSellStoreSettings.parseAmount(_deliveryDefaultCtrl.text),
    );
    // Máy chủ đọc lại bản mới nhất rồi chỉ ghi các nhóm trang này sửa (VietQR… của máy khác giữ nguyên).
    final sellErr = await next.save(sections: const {
      PosSellStoreSection.receiptStore,
      PosSellStoreSection.sellTax,
      PosSellStoreSection.fees,
    });
    if (!mounted) return;
    if (sellErr != null) {
      setState(() => _saving = false);
      _toast('Chưa lưu được thông tin cửa hàng: $sellErr', error: true);
      return;
    }
    _sellBase = next;
    _feesDeviceOnly = false;
    if (_profileError != null) {
      // Thông tin công ty chưa tải được: không gửi (gửi là ghi rỗng đè dữ liệu thật trên máy chủ).
      setState(() {
        _saving = false;
        _savedSnapshot = _snapshot;
      });
      _toast('Đã lưu phần in hóa đơn. Thông tin công ty chưa tải được nên chưa lưu — bấm «Thử lại».', error: true);
      return;
    }
    final profileBody = <String, dynamic>{
      'companyName': _companyCtrl.text.trim(),
      'taxCode': _taxCtrl.text.trim(),
      'address': _companyAddressCtrl.text.trim(),
      'phone': _companyPhoneCtrl.text.trim(),
      'email': _companyEmailCtrl.text.trim(),
      'bankAccountNumber': _bankNoCtrl.text.trim(),
      'bankName': _bankNameCtrl.text.trim(),
      'bankAccountHolder': _bankHolderCtrl.text.trim(),
      'legalRepresentative': _repCtrl.text.trim(),
      'legalTitle': _titleCtrl.text.trim(),
      'stampPngBase64': _stampB64,
      'logoPngBase64': _logoB64,
      'defaultTerms': _termsCtrl.text.trim(),
      'warrantyPolicy': _warrantyCtrl.text.trim(),
    };
    final profileRes = await ApiService().updatePosCommercialProfile(profileBody);
    if (!mounted) return;
    setState(() => _saving = false);
    if (profileRes['isSuccess'] == true && profileRes['data'] is Map) {
      // Bản trên máy chỉ ghi SAU khi máy chủ lưu xong (trước đây ghi trước → PUT lỗi vẫn in dữ liệu chưa lưu).
      await saveLocalCommercialProfile(
          commercialProfileFromServer(Map<String, dynamic>.from(profileRes['data'] as Map)));
      // Khối «Logo cửa hàng» của mẫu in dùng logo mới ngay (không chờ lần nạp lại).
      PosStoreLogo.setFromBase64(_logoB64);
    }
    if (!mounted) return;
    if (profileRes['isSuccess'] != true) {
      _toast(profileRes['message']?.toString() ?? 'Đã lưu cửa hàng, nhưng thông tin công ty chưa lưu được — kiểm tra quyền', error: true);
      return;
    }
    setState(() => _savedSnapshot = _snapshot);
    _toast('Đã lưu thông tin cửa hàng');
  }

  InputDecoration _dec(String label, {String? hint}) => InputDecoration(
        labelText: tr(label),
        hintText: hint == null ? null : tr(hint),
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      );

  @override
  Widget build(BuildContext context) {
    final edit = _canEdit;
    // Phần công ty / logo / điều khoản chỉ sửa khi đã tải được bản trên máy chủ.
    final editProfile = edit && _profileError == null;
    return SettingsPage(
      title: 'Thông tin cửa hàng',
      subtitle: 'Tên in hóa đơn, thông tin công ty, logo, thuế VAT, phụ thu — đồng bộ mọi máy bán hàng',
      icon: Icons.store_outlined,
      loading: _loading,
      error: _sellError,
      onRetry: _load,
      dirty: _dirty,
      saving: _saving,
      onSave: _save,
      onDiscard: _discard,
      children: [
        if (!edit) const SettingsNote('Bạn chỉ có quyền xem. Cần quyền sửa «Trung tâm thiết lập».', icon: Icons.lock_outline_rounded, tone: SboxTone.neutral),
        if (_profileError != null) _profileErrorBox(),
        SettingsSection(
          title: 'In trên hóa đơn bán hàng',
          icon: Icons.receipt_long_outlined,
          children: [
            const SizedBox(height: 6),
            TextField(controller: _nameCtrl, enabled: edit, decoration: _dec('Tên cửa hàng *', hint: 'VD: SBOX Coffee Quận 1')),
            const SizedBox(height: 10),
            TextField(controller: _addressCtrl, enabled: edit, decoration: _dec('Địa chỉ')),
            const SizedBox(height: 10),
            TextField(controller: _phoneCtrl, enabled: edit, keyboardType: TextInputType.phone, decoration: _dec('Số điện thoại')),
            const SizedBox(height: 12),
          ],
        ),
        SettingsSection(
          title: 'Logo & con dấu',
          subtitle: 'Logo in trên hóa đơn / báo giá; con dấu chèn vào báo giá, hợp đồng. Ảnh dưới 700 KB',
          icon: Icons.image_outlined,
          children: [
            const SizedBox(height: 6),
            Wrap(spacing: 16, runSpacing: 12, children: [
              _imageBox('Logo', _logoBytes, editProfile, () => _pickImage(logo: true), () => setState(() {
                    _logoB64 = '';
                    _logoBytes = null;
                  })),
              _imageBox('Con dấu', _stampBytes, editProfile, () => _pickImage(), () => setState(() {
                    _stampB64 = '';
                    _stampBytes = null;
                  })),
            ]),
            const SizedBox(height: 12),
          ],
        ),
        SettingsSection(
          title: 'Thuế VAT khi bán',
          subtitle: 'Áp dụng cho mọi máy bán hàng và mã QR trên hóa đơn',
          icon: Icons.percent_rounded,
          children: [
            for (final m in PosSellTaxMode.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                enabled: edit,
                onTap: () => setState(() => _taxMode = m),
                leading: Icon(_taxMode == m ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                    color: _taxMode == m ? SboxColors.brand600 : SboxColors.slate400),
                title: Text(tr(m.label), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
            SettingsTile(
              label: 'Thuế suất mặc định',
              help: _taxMode == PosSellTaxMode.includedInPrice ? 'Giá bán đã gồm thuế — dùng để tách thuế trên hóa đơn' : 'Cộng thêm vào giá khi bán',
              control: SettingsSegment<double>(
                value: [0.0, 5.0, 8.0, 10.0].contains(_vatRate) ? _vatRate : 8.0,
                options: const [(0.0, '0%'), (5.0, '5%'), (8.0, '8%'), (10.0, '10%')],
                onChanged: edit ? (v) => setState(() => _vatRate = v) : (_) {},
              ),
            ),
          ],
        ),
        SettingsSection(
          title: 'Phụ thu & phí giao hàng',
          subtitle: 'Bật thì ô nhập hiện trên màn thanh toán, có số gợi ý tự điền',
          icon: Icons.add_card_outlined,
          children: [
            if (_feesDeviceOnly)
              const SettingsNote(
                'Phụ thu / phí giao hàng mới bật riêng trên máy này nên tài khoản và máy khác chưa thấy. Bấm «Lưu» để cả cửa hàng cùng dùng.',
                icon: Icons.sync_problem_outlined,
                tone: SboxTone.warning,
              ),
            SettingsTile(
              divider: false,
              label: 'Phụ thu',
              help: 'VD: phụ thu ngày lễ, phí dịch vụ — theo % hoặc số tiền',
              control: Switch(value: _enableSurcharge, onChanged: edit ? (v) => setState(() => _enableSurcharge = v) : null),
            ),
            SettingsTile(
              label: 'Phí giao hàng',
              control: Switch(value: _enableDeliveryFee, onChanged: edit ? (v) => setState(() => _enableDeliveryFee = v) : null),
            ),
            PosSellFeeDefaultsFields(
              enableSurcharge: _enableSurcharge,
              enableDeliveryFee: _enableDeliveryFee,
              surchargeNameCtrl: _surchargeNameCtrl,
              surchargeDefaultCtrl: _surchargeDefaultCtrl,
              deliveryDefaultCtrl: _deliveryDefaultCtrl,
              surchargeIsPercent: _surchargeIsPercent,
              onSurchargeMode: (v) => setState(() => _surchargeIsPercent = v),
            ),
            const SizedBox(height: 8),
          ],
        ),
        SettingsSection(
          title: 'Thông tin công ty',
          subtitle: 'In trên báo giá, hợp đồng, hóa đơn điện tử. Tài khoản nhận tiền tại quầy (QR) đặt ở «Tài khoản nhận tiền»',
          icon: Icons.business_outlined,
          children: [
            const SizedBox(height: 6),
            PosCommercialCompanyFields(
              company: _companyCtrl,
              tax: _taxCtrl,
              address: _companyAddressCtrl,
              phone: _companyPhoneCtrl,
              email: _companyEmailCtrl,
              bankNo: _bankNoCtrl,
              bankName: _bankNameCtrl,
              bankHolder: _bankHolderCtrl,
              rep: _repCtrl,
              title: _titleCtrl,
              enabled: editProfile,
            ),
            const SizedBox(height: 12),
          ],
        ),
        SettingsSection(
          title: 'Điều khoản mặc định',
          icon: Icons.description_outlined,
          children: [
            const SizedBox(height: 6),
            TextField(controller: _termsCtrl, enabled: editProfile, maxLines: 4, decoration: _dec('Điều khoản báo giá')),
            const SizedBox(height: 10),
            TextField(controller: _warrantyCtrl, enabled: editProfile, maxLines: 4, decoration: _dec('Chính sách bảo hành')),
            const SizedBox(height: 12),
          ],
        ),
      ],
    );
  }

  /// Thông tin công ty không tải được: báo lỗi + «Thử lại» (phần công ty khóa đến khi tải được).
  Widget _profileErrorBox() => Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: SboxColors.danger),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline_rounded, color: SboxColors.danger, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${tr('Không tải được thông tin công ty — phần công ty, logo, con dấu, điều khoản tạm khóa để không lưu đè dữ liệu trống.')} (${tr(_profileError ?? '')})',
              style: const TextStyle(color: SboxColors.danger, fontSize: 13, height: 1.35),
            ),
          ),
          TextButton(onPressed: _saving ? null : _load, child: Text(tr('Thử lại'))),
        ]),
      );

  Widget _imageBox(String label, Uint8List? bytes, bool edit, VoidCallback onPick, VoidCallback onRemove) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(tr(label), style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Container(
        width: 140,
        height: 140,
        decoration: BoxDecoration(
          color: SboxColors.slate50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: SboxColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: bytes == null
            ? const Icon(Icons.add_photo_alternate_outlined, size: 36, color: SboxColors.slate400)
            : Image.memory(bytes, fit: BoxFit.contain),
      ),
      if (edit)
        Row(mainAxisSize: MainAxisSize.min, children: [
          TextButton(onPressed: onPick, child: Text(tr(bytes == null ? 'Tải ảnh' : 'Đổi ảnh'))),
          if (bytes != null) TextButton(onPressed: onRemove, child: Text(tr('Gỡ'), style: const TextStyle(color: SboxColors.danger))),
        ]),
    ]);
  }
}
