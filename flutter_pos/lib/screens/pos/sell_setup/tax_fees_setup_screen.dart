import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/app_tr.dart';
import '../../../providers/permission_provider.dart';
import '../../../utils/pos_sell_store_settings.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/sbox/sbox_ui.dart';
import '../../../widgets/settings/pos_sell_tax_fee_sections.dart';
import '../../../widgets/settings/settings_page.dart';
import '../../settings_hub_screen.dart';
import 'sell_setup_base.dart';

/// Thiết lập SBOX › Thanh toán & thuế › Thuế VAT & phụ thu: nơi duy nhất chỉnh thuế khi bán, phụ thu, phí giao
/// hàng (trước nằm rải ở «Hóa đơn điện tử», «Tham số hệ thống» và «Thông tin cửa hàng»).
class TaxFeesSetupScreen extends StatefulWidget {
  const TaxFeesSetupScreen({super.key, this.canEditOverride});

  /// Bỏ qua kiểm quyền sửa (test).
  final bool? canEditOverride;

  @override
  State<TaxFeesSetupScreen> createState() => _TaxFeesSetupScreenState();
}

class _TaxFeesSetupScreenState extends State<TaxFeesSetupScreen> {
  final _draft = PosSellTaxFeeDraft();
  PosSellStoreSettings? _base;
  String _savedTax = '';
  String _savedFees = '';
  /// Phí đang bật riêng trên máy này, máy chủ chưa có → coi là chưa lưu để bấm Lưu được.
  bool _feesDeviceOnly = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  bool get _canEdit {
    if (widget.canEditOverride != null) return widget.canEditOverride!;
    try {
      return Provider.of<PermissionProvider>(context, listen: false).canEditPosSetup();
    } catch (_) {
      return false;
    }
  }

  bool get _taxDirty => _draft.taxSnapshot != _savedTax;
  bool get _feesDirty => _draft.feeSnapshot != _savedFees;

  @override
  void initState() {
    super.initState();
    for (final c in _draft.controllers) {
      c.addListener(_rebuild);
    }
    _load();
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  void _fill(PosSellStoreSettings s) {
    _base = s;
    _draft.loadFrom(s);
    _savedTax = _draft.taxSnapshot;
    _savedFees = _draft.feeSnapshot;
    _feesDeviceOnly = false;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    // Bản mới nhất trên máy chủ (không dùng bản đệm): lưu bản cũ trên máy sẽ đè thay đổi của máy khác.
    final r = await PosSellStoreSettings.loadFresh();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = r.error;
      if (r.error == null) _fill(r.settings);
      if (r.feesOnThisDeviceOnly && _canEdit) {
        _feesDeviceOnly = true;
        _savedFees = '';
      }
    });
  }

  Future<void> _save() async {
    final base = _base;
    if (base == null || _saving) return;
    setState(() => _saving = true);
    final tax = _taxDirty;
    final fees = _feesDirty;
    final next = _draft.applyTo(base, tax: tax, fees: fees);
    // Máy chủ đọc lại bản mới nhất rồi chỉ ghi phần vừa đổi — tên, địa chỉ, VietQR… giữ nguyên.
    final err = await next.save(sections: {
      if (tax) PosSellStoreSection.sellTax,
      if (fees) PosSellStoreSection.fees,
    });
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (err == null) _fill(next);
    });
    if (err != null) {
      NotificationOverlayManager().showError(title: 'Không lưu được', message: err);
    } else {
      NotificationOverlayManager()
          .showSuccess(title: 'Đã lưu', message: tr('Thuế và phụ thu áp dụng cho mọi máy bán hàng'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final edit = _canEdit && !_saving;
    return sellPageShell(
      context,
      title: 'Thuế VAT & phụ thu',
      page: SettingsPage(
        title: 'Thuế VAT & phụ thu',
        subtitle: 'Giá bán đã gồm thuế hay chưa, thu thêm phụ thu và phí giao hàng khi thanh toán',
        icon: Icons.percent_rounded,
        loading: _loading,
        error: _error,
        onRetry: _load,
        saving: _saving,
        dirty: _canEdit && (_taxDirty || _feesDirty),
        onSave: _save,
        onDiscard: () => setState(() => _fill(_base ?? const PosSellStoreSettings())),
        children: [
          if (!_canEdit) const SellSetupReadOnlyNote(),
          PosSellVatSection(draft: _draft, edit: edit, onChanged: _rebuild, anchor: 'vat'),
          PosSellFeesSection(
              draft: _draft, edit: edit, deviceOnly: _feesDeviceOnly, onChanged: _rebuild, anchor: 'fees'),
          if (SettingsHubScreen.canOpen(context, 'einvoice'))
            const SboxCard(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
              child: SettingsItemLink(
                code: 'einvoice',
                divider: false,
                help: 'Kết nối nhà cung cấp, thuế ghi trên hóa đơn điện tử',
              ),
            ),
        ],
      ),
    );
  }
}
