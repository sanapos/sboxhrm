import 'dart:async';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../config/sbox_app_variant.dart';
import '../../models/cash_transaction.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/pos_payment_gateway_listener.dart';
import '../../utils/pos_sell_store_settings.dart';
import '../../utils/pos_transfer_priority.dart';
import '../../utils/pos_vietqr_helper.dart';
import '../../utils/tingee_supported_banks.dart';
import '../../widgets/pos/pos_transfer_priority_dialog.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_bank_account_form_dialog.dart';
import '../../widgets/pos/pos_static_qr_card.dart';
import '../../widgets/pos/tingee_bank_attach_panel.dart';
import '../../widgets/settings/settings_page.dart';
import '../../widgets/pos_barcode_scanner.dart';
import 'pos_payment_reconcile_report_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:zxing2/qrcode.dart';

import '../../theme/sbox_tokens.dart';
/// Hub cổng CK: VietQR (tài khoản NH) và Tingee (token + VA).
class PosPaymentGatewaySettingsScreen extends StatefulWidget {
  const PosPaymentGatewaySettingsScreen({super.key});

  @override
  State<PosPaymentGatewaySettingsScreen> createState() =>
      _PosPaymentGatewaySettingsScreenState();
}

/// Một dòng map: mã cửa hàng MoMo của loa (store_id) ↔ chi nhánh.
/// branchId null = cửa hàng gốc (chưa chia chi nhánh).
class _MomoSpeakerRow {
  _MomoSpeakerRow({this.branchId, String code = '', this.hasKey = false})
      : savedCode = code.trim(),
        codeCtrl = TextEditingController(text: code);
  String? branchId;
  final TextEditingController codeCtrl;

  /// Mã đã lưu trên máy chủ (rỗng = dòng mới chưa lưu) — chỉ loa đã lưu mới tạo khóa được.
  final String savedCode;

  /// Máy chủ đã có khóa cho loa này (khóa không bao giờ trả lại, chỉ biết có / chưa).
  bool hasKey;
  bool generatingKey = false;
}

class _PosPaymentGatewaySettingsScreenState
    extends State<PosPaymentGatewaySettingsScreen> {
  final _api = PosPaymentGatewayApi(ApiService());
  final _vaCtrl = TextEditingController();
  final _merchantCtrl = TextEditingController();
  final _shopCtrl = TextEditingController();
  final _momoQrCtrl = TextEditingController();

  bool _loading = true;

  /// Cấu hình cổng (Tingee / VA) tải lỗi → chặn lưu: lưu lúc này ghi đè cấu hình thật bằng giá trị trống
  /// (tắt Tingee, xóa số VA).
  bool _settingsLoadFailed = false;
  bool _savingTingee = false;
  bool _savingVietQr = false;
  bool _savingMomo = false;

  // Loa MoMo: tự xác nhận theo số tiền + mẫu VietQR động của loa.
  bool _momoAutoConfirm = false;
  String? _momoQrBin;
  String? _momoQrAccount;

  // Mã MoMo theo từng chi nhánh: map mã cửa hàng MoMo của loa ↔ chi nhánh.
  List<Map<String, dynamic>> _branches = const [];
  final List<_MomoSpeakerRow> _momoSpeakers = [];
  bool _savingMomoSpeakers = false;

  bool _vietQrEnabled = true;
  bool _paymentQrOverlay = true;
  String? _vietQrBankId;
  List<BankAccount> _bankAccounts = const [];

  bool _tingeeEnabled = false;
  bool _platformTingeeConfigured = false;
  String _defaultProvider = 'VietQr';
  String _tingeeVaAccountNumber = '';
  List<Map<String, dynamic>> _tingeeLinkedAccounts = const [];
  Map<String, dynamic>? _credits;
  List<Map<String, dynamic>> _packages = const [];
  List<Map<String, dynamic>> _purchases = const [];
  List<Map<String, dynamic>> _ledgers = const [];
  bool _creatingPurchase = false;
  /// Thứ tự ưu tiên trên màn bán đã lưu (rỗng = chưa sắp xếp).
  List<String> _transferOrder = const [];
  Timer? _creditPurchasePollTimer;
  int _creditPurchasePollTry = 0;

  /// Đổi tài khoản / cổng nhận tiền: đúng quyền server đòi («Tài khoản ngân hàng» – Sửa).
  bool get _canEdit =>
      Provider.of<PermissionProvider>(context, listen: false).canEdit('BankAccount');

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _creditPurchasePollTimer?.cancel();
    _vaCtrl.dispose();
    _merchantCtrl.dispose();
    _shopCtrl.dispose();
    _momoQrCtrl.dispose();
    for (final r in _momoSpeakers) {
      r.codeCtrl.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final settings = await _api.getSettings();
    final store = await PosSellStoreSettings.load();
    final credits = await _api.getCredits();
    final packagesRes = await ApiService().listPosNotificationCreditPackages();
    final purchasesRes =
        await ApiService().listPosNotificationCreditPurchases();
    final ledgersRes = await ApiService().listPosNotificationCreditLedgers();
    await _reloadBanks(applyState: false);
    final tingeeStatus = await ApiService().posTingeeStatus();
    _tingeeLinkedAccounts = _extractLinkedAccounts(tingeeStatus);
    final momoCfg = await ApiService().getMomoAutoConfirmConfig();
    final branchesRes = await ApiService().getBranchesForSelect();
    final speakersRes = await ApiService().getMomoSpeakers();
    if (!mounted) return;
    _branches = _extractList(branchesRes);
    _rebuildMomoSpeakerRows(_extractList(speakersRes));
    setState(() {
      _credits = credits;
      _packages =
          (packagesRes['isSuccess'] == true && packagesRes['data'] is List)
              ? (packagesRes['data'] as List)
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : const [];
      _purchases =
          (purchasesRes['isSuccess'] == true && purchasesRes['data'] is List)
              ? (purchasesRes['data'] as List)
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : const [];
      _ledgers =
          (ledgersRes['isSuccess'] == true && ledgersRes['data'] is List)
              ? (ledgersRes['data'] as List)
                  .whereType<Map>()
                  .map((e) => Map<String, dynamic>.from(e))
                  .toList()
              : const [];
      _vietQrEnabled = store.showVietQrAtPayment;
      _paymentQrOverlay = store.showPaymentQrOverlay;
      _vietQrBankId = store.vietQrBankAccountId;
      _settingsLoadFailed = settings == null;
      if (settings != null) {
        _transferOrder = PosTransferPriority.saved(settings);
        _tingeeEnabled = settings['tingeeEnabled'] == true;
        _defaultProvider =
            (settings['defaultTransferProvider'] ?? 'VietQr').toString();
        _tingeeVaAccountNumber =
            (settings['tingeeVaAccountNumber'] ?? '').toString().trim();
        _vaCtrl.text = (settings['tingeeVaAccountNumber'] ?? '').toString();
        _merchantCtrl.text = (settings['tingeeMerchantId'] ?? '').toString();
        _shopCtrl.text = (settings['tingeeShopId'] ?? '').toString();
        _platformTingeeConfigured =
            settings['platformTingeeConfigured'] == true;
      }
      if (momoCfg['isSuccess'] == true && momoCfg['data'] is Map) {
        final m = Map<String, dynamic>.from(momoCfg['data'] as Map);
        _momoAutoConfirm = m['autoConfirm'] == true;
        _momoQrBin = (m['vietQrBin'] ?? '').toString().isEmpty ? null : m['vietQrBin'].toString();
        _momoQrAccount =
            (m['vietQrAccount'] ?? '').toString().isEmpty ? null : m['vietQrAccount'].toString();
      }
      final shop = _shopBankAccounts;
      if (_vietQrBankId == null || !shop.any((a) => a.id == _vietQrBankId)) {
        _vietQrBankId = shop
                .where((a) => a.isDefault)
                .map((a) => a.id)
                .firstOrNull ??
            (shop.isEmpty ? null : shop.first.id);
      }
      _loading = false;
    });
  }

  // Chỉ loại tài khoản ảo Tingee — tài khoản của cửa hàng có chữ (định danh / gắn loa) vẫn chọn được.
  List<BankAccount> get _shopBankAccounts => _bankAccounts
      .where((a) => !PosVietQrHelper.isTingeeVaRecord(a))
      .toList();

  BankAccount? get _receiveAccount => PosVietQrHelper.resolveAccount(
        _shopBankAccounts.isEmpty ? _bankAccounts : _shopBankAccounts,
        preferredId: _vietQrBankId,
      );

  List<Map<String, dynamic>> _extractLinkedAccounts(
      Map<String, dynamic>? tingeeStatus) {
    if (tingeeStatus == null || tingeeStatus['data'] is! Map) return const [];
    final data = Map<String, dynamic>.from(tingeeStatus['data'] as Map);
    final raw = data['accounts'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  Future<void> _reloadTingeeStatus() async {
    final res = await ApiService().posTingeeStatus();
    if (!mounted) return;
    setState(() {
      _tingeeLinkedAccounts = _extractLinkedAccounts(res);
    });
  }

  /// Xóa tài khoản đang chọn ở ô «STK nhận tiền». Tài khoản đã có phiếu thu / chuyển quỹ thì máy chủ chỉ
  /// ngừng dùng (giữ chứng từ) — vẫn biến mất khỏi danh sách, kèm lời nhắn của máy chủ.
  Future<void> _deleteReceiveBank() async {
    final shop = _shopBankAccounts;
    if (shop.isEmpty) return;
    final acc = shop.firstWhere(
      (a) => a.id == (_vietQrBankId ?? shop.first.id),
      orElse: () => shop.first,
    );
    final label = '${acc.bankShortName ?? acc.bankName} · ${acc.accountNumber}';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa tài khoản nhận tiền?')),
        content: Text(tr('Gỡ $label khỏi cửa hàng. Mã QR thanh toán sẽ dùng tài khoản khác (nếu có).')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: TextButton.styleFrom(foregroundColor: SboxColors.danger),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _savingVietQr = true);
    final r = await ApiService().deleteBankAccount(acc.id);
    if (!mounted) return;
    setState(() => _savingVietQr = false);
    if (r['isSuccess'] != true) {
      final m = (r['message'] ?? '').toString().trim();
      NotificationOverlayManager().showError(
        title: tr('Không xóa được tài khoản'),
        message: m.isNotEmpty ? m : tr('Thử lại sau'),
      );
      return;
    }
    if (_vietQrBankId == acc.id) _vietQrBankId = null;
    final note = (r['message'] ?? '').toString().trim();
    NotificationOverlayManager().showSuccess(
      title: tr('Đã xóa tài khoản'),
      message: note.isNotEmpty ? note : label,
    );
    await _reloadBanks();
  }

  Future<void> _reloadBanks({bool applyState = true}) async {
    var banksRes = await ApiService().getPosBankAccounts();
    if (banksRes['isSuccess'] != true) {
      banksRes = await ApiService().getBankAccounts();
    }
    final accounts = <BankAccount>[];
    if (banksRes['isSuccess'] == true && banksRes['data'] is List) {
      for (final raw in banksRes['data'] as List) {
        final account = BankAccount.fromJson(raw as Map<String, dynamic>);
        if (account.isActive) accounts.add(account);
      }
    }
    if (!mounted) return;
    if (applyState) {
      setState(() {
        _bankAccounts = accounts;
        if (_vietQrBankId != null &&
            !_bankAccounts.any((a) => a.id == _vietQrBankId)) {
          _vietQrBankId = null;
        }
      });
    } else {
      _bankAccounts = accounts;
    }
  }

  BankAccount? _resolveTingeeVaBankAccount() {
    return PosVietQrHelper.resolveTingeeQrAccount(
      _bankAccounts,
      vaAccountNumber: _tingeeVaAccountNumber.trim(),
      preferredId: _vietQrBankId,
    );
  }

  String _tingeeVaNumberForSave({String? shopAccountNumber}) {
    final current = _tingeeVaAccountNumber.trim();
    if (PosVietQrHelper.isVirtualAccount(current, _bankAccounts)) return current;
    final shop = (shopAccountNumber ?? '').trim();
    if (shop.isNotEmpty) return shop;
    return _vaCtrl.text.trim();
  }

  /// Cấu hình cổng chưa tải được → báo lỗi và không lưu.
  bool _blockSaveWhenNotLoaded() {
    if (!_settingsLoadFailed) return false;
    NotificationOverlayManager().showError(
      title: tr('Chưa tải được cấu hình'),
      message: tr('Chưa tải được cấu hình cổng thanh toán — bấm «Tải lại» rồi lưu.'),
    );
    return true;
  }

  Widget _loadErrorCard() => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF1F2),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFFECACA)),
        ),
        child: Row(
          children: [
            const Icon(Icons.error_outline_rounded, color: Color(0xFFDC2626)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                tr('Không tải được cấu hình cổng thanh toán. Chưa lưu được thay đổi cho tới khi tải lại thành công.'),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            TextButton(
              onPressed: _loading ? null : () => unawaited(_load()),
              child: Text(tr('Tải lại')),
            ),
          ],
        ),
      );

  Future<void> _saveReceiveBank({bool bankChanged = false}) async {
    if (!_canEdit) return;
    if (_blockSaveWhenNotLoaded()) return;
    final acc = _receiveAccount;
    setState(() => _savingVietQr = true);
    // Ba lệnh lưu độc lập — gom lỗi từng lệnh, KHÔNG báo «Đã lưu» khi có lệnh lỗi.
    final errors = <String>[];
    try {
      // Đọc thẳng máy chủ và chỉ ghi nhóm VietQR — phụ thu, VAT, tên in… máy khác vừa sửa giữ nguyên.
      final fresh = await PosSellStoreSettings.loadFresh();
      final saved = fresh.error ??
          await fresh.settings
              .copyWith(
                vietQrBankAccountId: acc?.id ?? _vietQrBankId,
                showVietQrAtPayment: _vietQrEnabled,
              )
              .save(sections: {PosSellStoreSection.vietQr});
      if (saved != null && saved.trim().isNotEmpty) errors.add(saved.trim());
    } catch (e) {
      errors.add(tr('Không lưu được thiết lập QR thanh toán'));
    }
    if (acc != null && acc.id.isNotEmpty) {
      final r = await ApiService().setDefaultBankAccount(acc.id);
      if (r['isSuccess'] != true) {
        final m = (r['message'] ?? '').toString().trim();
        errors.add(m.isNotEmpty ? m : tr('Không đặt được tài khoản mặc định'));
      }
    }
    // Đã sắp thứ tự ưu tiên: STK vừa chọn phải đứng trước các STK khác, không thì màn bán vẫn chọn STK cũ.
    if (bankChanged && acc != null && _transferOrder.isNotEmpty) {
      final next = PosTransferPriority.withBankFirst(_transferOrder, acc.id);
      final r = await ApiService().putPosTransferOrder(next);
      if (r['isSuccess'] == true) {
        _transferOrder = next;
      } else {
        final m = (r['message'] ?? '').toString().trim();
        errors.add(m.isNotEmpty ? m : tr('Chưa lưu được thứ tự'));
      }
    }
    final vaNumber = _tingeeVaNumberForSave(shopAccountNumber: acc?.accountNumber);
    // Không gửi mã merchant / shop Tingee: do SBOX cấp, máy chủ bỏ qua giá trị từ cửa hàng.
    final gw = await ApiService().putPosPaymentGatewaySettings({
      'defaultTransferProvider': _defaultProvider,
      'tingeeEnabled': _tingeeEnabled,
      'tingeeVaAccountNumber': vaNumber,
    });
    if (gw['isSuccess'] != true) {
      final m = (gw['message'] ?? '').toString().trim();
      errors.add(m.isNotEmpty ? m : tr('Không lưu được cổng chuyển khoản'));
    }
    if (!mounted) return;
    if (errors.isNotEmpty) {
      setState(() => _savingVietQr = false);
      NotificationOverlayManager().showError(
        title: tr('Chưa lưu xong'),
        message: errors.join('\n'),
      );
      unawaited(_load());
      return;
    }
    if (acc != null) {
      if (!PosVietQrHelper.isVirtualAccount(_tingeeVaAccountNumber, _bankAccounts)) {
        _vaCtrl.text = acc.accountNumber;
        _tingeeVaAccountNumber = acc.accountNumber;
      }
      _vietQrBankId = acc.id;
    }
    setState(() => _savingVietQr = false);
    NotificationOverlayManager().showSuccess(
      title: tr('Đã lưu'),
      message: acc == null
          ? tr('Đã cập nhật cổng chuyển khoản')
          : tr(
              'QR và báo CK theo ${acc.bankShortName ?? acc.bankName} · ${acc.accountNumber}'),
    );
  }

  Future<void> _savePaymentQrOverlay(bool on) async {
    if (!_canEdit) return;
    setState(() {
      _paymentQrOverlay = on;
      _savingVietQr = true;
    });
    final fresh = await PosSellStoreSettings.loadFresh();
    final err = fresh.error ??
        await fresh.settings.copyWith(showPaymentQrOverlay: on).save(sections: {PosSellStoreSection.vietQr});
    if (!mounted) return;
    setState(() => _savingVietQr = false);
    if (err != null) {
      setState(() => _paymentQrOverlay = !on);
      NotificationOverlayManager().showError(title: tr('Không lưu được thiết lập QR thanh toán'), message: err);
      return;
    }
    NotificationOverlayManager().showSuccess(
      title: tr('Đã lưu'),
      message: tr(on
          ? 'Mã QR sẽ nổi lên ở màn chính khi thanh toán'
          : 'Mã QR không còn tự nổi lên ở màn chính'),
    );
  }

  Future<void> _saveVietQr({bool? enabled}) async {
    if (!_canEdit) return;
    if (enabled != null) _vietQrEnabled = enabled;
    await _saveReceiveBank();
  }

  Future<void> _saveTingee({bool? enabled}) async {
    if (!_canEdit) return;
    if (_blockSaveWhenNotLoaded()) return;
    final on = enabled ?? _tingeeEnabled;
    setState(() {
      _tingeeEnabled = on;
      _savingTingee = true;
    });
    var provider = _defaultProvider;
    if (on && !_vietQrEnabled) provider = 'Tingee';
    if (!on && _vietQrEnabled) provider = 'VietQr';
    _defaultProvider = provider;
    final res = await ApiService().putPosPaymentGatewaySettings({
      'defaultTransferProvider': provider,
      'tingeeEnabled': on,
      'tingeeVaAccountNumber': _tingeeVaNumberForSave(
          shopAccountNumber: _receiveAccount?.accountNumber),
    });
    if (!mounted) return;
    setState(() => _savingTingee = false);
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: tr('Đã lưu'),
        message: tr('Đã cập nhật cổng Tingee'),
      );
      unawaited(_load());
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được kết nối Tingee',
        message: (res['message'] ?? res['Message'] ?? 'Kiểm tra kết nối rồi thử lại.')
            .toString(),
      );
    }
  }

  void _pollCreditPurchasePaid(String externalPaymentRef) {
    _creditPurchasePollTimer?.cancel();
    _creditPurchasePollTry = 0;
    _creditPurchasePollTimer = Timer.periodic(
      const Duration(seconds: 5),
      (timer) {
        _creditPurchasePollTry++;
        if (!mounted || _creditPurchasePollTry >= 12) {
          timer.cancel();
          return;
        }
        unawaited(_checkCreditPurchasePaid(externalPaymentRef, timer));
      },
    );
  }

  Future<void> _checkCreditPurchasePaid(
    String externalPaymentRef,
    Timer timer,
  ) async {
    final res = await ApiService().listPosNotificationCreditPurchases(
      limit: 20,
    );
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! List) return;
    for (final raw in res['data']) {
      if (raw is! Map) continue;
      final ref =
          (raw['externalPaymentRef'] ?? raw['ExternalPaymentRef'] ?? '')
              .toString();
      if (ref != externalPaymentRef) continue;
      final status = (raw['status'] ?? raw['Status'] ?? '').toString();
      if (status.toLowerCase() == 'paid') {
        timer.cancel();
        NotificationOverlayManager().showSuccess(
          title: tr('Đã cộng token'),
          message: tr('Tingee đã xác nhận khoản thanh toán.'),
        );
        unawaited(_load());
        return;
      }
    }
  }

  Future<void> _createPurchase(Map<String, dynamic> pkg) async {
    final id = (pkg['id'] ?? '').toString();
    if (id.isEmpty) return;
    setState(() => _creatingPurchase = true);
    final res = await ApiService().createPosNotificationCreditPurchase(
      packageId: id,
      note: 'Tự mua từ POS',
    );
    if (!mounted) return;
    setState(() => _creatingPurchase = false);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final row = Map<String, dynamic>.from(res['data'] as Map);
      final ref = (row['externalPaymentRef'] ?? row['ExternalPaymentRef'] ?? '')
          .toString()
          .trim();
      final amountPaid = (row['amountPaid'] as num?)?.toDouble() ??
          double.tryParse((row['amountPaid'] ?? '').toString()) ??
          0.0;

      if (ref.isEmpty || amountPaid <= 0) {
        NotificationOverlayManager().showError(
          title: tr('Không tạo được QR'),
          message: tr('Dữ liệu tham chiếu không hợp lệ. Vui lòng thử lại.'),
        );
        return;
      }

      // Tiền mua lượt trả cho SBOX → QR vào tài khoản SBOX do máy chủ trả về. Trước đây QR trỏ tài khoản của
      // CHÍNH cửa hàng (tự chuyển cho mình vẫn được cộng lượt).
      final payBank = (row['payBankCode'] ?? '').toString().trim();
      final payNumber = (row['payAccountNumber'] ?? '').toString().trim();
      if (payBank.isEmpty || payNumber.isEmpty) {
        NotificationOverlayManager().showError(
          title: tr('Thiếu tài khoản nhận tiền'),
          message: tr('SBOX chưa cấu hình tài khoản nhận tiền mua gói — vui lòng liên hệ SBOX.'),
        );
        return;
      }
      final vaAccount = BankAccount(
        id: 'sbox-credit',
        accountName: (row['payAccountName'] ?? 'SBOX').toString(),
        accountNumber: payNumber,
        bankCode: payBank,
        bankName: payBank,
      );

      final qrUrl = PosVietQrHelper.qrImageUrl(
        account: vaAccount,
        amount: amountPaid,
        description: PosVietQrHelper.transferNote(
          orderNo: ref,
          prefix: 'POS',
        ),
      );
      if (qrUrl == null || qrUrl.isEmpty) {
        NotificationOverlayManager().showError(
          title: tr('Không tạo được QR'),
          message: tr('Không tạo được QR từ VA hiện tại.'),
        );
        return;
      }

      _pollCreditPurchasePaid(ref);
      if (!mounted) return;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          return AlertDialog(
            title: Text(tr('Thanh toán token Tingee')),
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(tr('Tham chiếu: $ref'),
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 12),
                  CachedNetworkImage(
                    imageUrl: qrUrl,
                    width: 220,
                    height: 220,
                    fit: BoxFit.contain,
                    placeholder: (_, __) => const SizedBox(
                      width: 220,
                      height: 220,
                      child: Center(child: CircularProgressIndicator()),
                    ),
                    errorWidget: (_, __, ___) => const Icon(Icons.qr_code_2,
                        size: 80, color: SboxColors.slate500),
                  ),
                  const SizedBox(height: 12),
                  Text(tr('Số tiền: ${amountPaid.toStringAsFixed(0)} đ')),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(tr('Đóng')),
              ),
            ],
          );
        },
      );
      unawaited(_load());
      return;
    }
    NotificationOverlayManager().showError(
      title: tr('Không tạo được đơn'),
      message: (res['message'] ?? res['Message'] ?? 'Kiểm tra kết nối rồi thử lại.').toString(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: HrmPageChrome.hideOuterChrome(context)
          ? null
          : AppBar(
              title: Text(tr('Tài khoản nhận tiền')),
              backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
              foregroundColor: SboxColors.appBarFg(SboxColors.text),
              leading: IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: tr('Quay lại'),
                onPressed: () => Navigator.maybePop(context),
              ),
            ),
      body: SettingsPage(
        title: 'Tài khoản nhận tiền',
        subtitle: 'Số tài khoản ngân hàng nhận tiền và tự báo có tiền khi khách chuyển khoản',
        icon: Icons.account_balance_outlined,
        loading: _loading,
        children: [
          if (_settingsLoadFailed) _loadErrorCard(),
          const SettingsHelp(
            summary: 'Cách hoạt động',
            steps: [
              'Tài khoản ngân hàng cửa hàng: tiền khách chuyển về số tài khoản này.',
              'Tingee: khách quét QR số tài khoản ảo (bán hàng, QR bàn, đơn online). Chuyển khoản xong, SBOX tự xác nhận đơn, báo đã thanh toán, tắt QR.',
              'Nút VietQR thường (không Tingee) không tự báo có tiền — thu ngân bấm Thanh toán sau khi kiểm tra.',
            ],
          ),
          SettingsSection(
            title: 'Tài khoản ngân hàng cửa hàng',
            subtitle: 'Số tài khoản thật nhận tiền — dùng khi bấm VietQR',
            icon: Icons.account_balance_rounded,
            children: [const SizedBox(height: 4), _bankCard(), const SizedBox(height: 8)],
          ),
          if (_priorityEntries.length > 1)
            SettingsSection(
              title: 'Ưu tiên nhận chuyển khoản trên màn bán',
              subtitle: 'Tài khoản đứng đầu được chọn sẵn khi bấm «Chuyển khoản»',
              icon: Icons.swap_vert_rounded,
              children: [const SizedBox(height: 4), _priorityCard(), const SizedBox(height: 8)],
            ),
          SettingsSection(
            title: 'QR tĩnh in trên hóa đơn',
            subtitle: 'Khi không tạo được VietQR động: tải ảnh tấm QR in sẵn của ngân hàng / ví',
            icon: Icons.qr_code_rounded,
            children: [
              const SizedBox(height: 4),
              PosStaticQrCard(
                canEdit: _canEdit,
                bankAccounts: _bankAccounts,
                onBankAccountsChanged: () => unawaited(_reloadBanks()),
              ),
              const SizedBox(height: 8),
            ],
          ),
          SettingsSection(
            title: 'Mã QR khi thanh toán',
            subtitle: 'Màn phụ cho khách luôn hiện mã, không phụ thuộc công tắc này',
            icon: Icons.qr_code_2_rounded,
            children: [const SizedBox(height: 4), _paymentQrOverlayCard(), const SizedBox(height: 8)],
          ),
          SettingsSection(
            title: 'Tự báo có tiền (Tingee)',
            subtitle: 'Màn bán hiện QR riêng; khách chuyển đúng số → đơn tự xong, QR tự tắt',
            icon: Icons.bolt_rounded,
            children: [const SizedBox(height: 4), _tingeeCard(), const SizedBox(height: 8)],
          ),
          SettingsSection(
            title: 'Tự xác nhận qua loa MoMo',
            subtitle: 'Loa báo tiền về → tự khớp đơn theo SỐ TIỀN (loa không gửi mã đơn)',
            icon: Icons.volume_up_rounded,
            children: [const SizedBox(height: 4), _momoCard(), const SizedBox(height: 8)],
          ),
        ],
      ),
    );
  }

  Future<void> _saveMomo({bool? enabled, String? vietQrRaw}) async {
    if (!_canEdit) return;
    setState(() => _savingMomo = true);
    final res = await ApiService()
        .putMomoAutoConfirmConfig(autoConfirm: enabled, vietQrRaw: vietQrRaw);
    if (!mounted) return;
    setState(() => _savingMomo = false);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final m = Map<String, dynamic>.from(res['data'] as Map);
      setState(() {
        _momoAutoConfirm = m['autoConfirm'] == true;
        _momoQrBin = (m['vietQrBin'] ?? '').toString().isEmpty ? null : m['vietQrBin'].toString();
        _momoQrAccount =
            (m['vietQrAccount'] ?? '').toString().isEmpty ? null : m['vietQrAccount'].toString();
        if (vietQrRaw != null) _momoQrCtrl.clear();
      });
      NotificationOverlayManager().showSuccess(
        title: tr('Đã lưu'),
        message: tr('Đã lưu thiết lập loa MoMo'),
      );
    } else {
      // Khôi phục công tắc nếu lưu lỗi.
      if (enabled != null) setState(() => _momoAutoConfirm = !enabled);
      NotificationOverlayManager().showError(
        title: 'Không lưu được thiết lập loa MoMo',
        message: (res['message'] ?? res['Message'] ?? 'Kiểm tra kết nối rồi thử lại.')
            .toString(),
      );
    }
  }

  // Quét QR mẫu của loa bằng camera (tái dùng bộ quét mã vạch sẵn có) → tự điền + lưu.
  Future<void> _scanMomoQr() async {
    if (!_canEdit || _savingMomo) return;
    final raw = await scanBarcodeWithCamera(context);
    if (!mounted) return;
    final s = (raw ?? '').trim();
    if (s.isEmpty) return;
    _momoQrCtrl.text = s;
    await _saveMomo(vietQrRaw: s);
  }

  // Chọn ảnh QR có sẵn (thư viện/màn chụp) rồi giải mã — web-compatible bằng image + zxing2.
  Future<void> _pickMomoQrImage() async {
    if (!_canEdit || _savingMomo) return;
    String? raw;
    try {
      final file = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (file == null) return;
      final bytes = await file.readAsBytes();
      var image = img.decodeImage(bytes);
      if (image != null) {
        // Thu nhỏ ảnh lớn để giải mã nhanh và ổn định hơn.
        final longest = image.width > image.height ? image.width : image.height;
        if (longest > 1500) {
          image = image.width >= image.height
              ? img.copyResize(image, width: 1500)
              : img.copyResize(image, height: 1500);
        }
        final pixels = Int32List(image.width * image.height);
        for (var y = 0; y < image.height; y++) {
          for (var x = 0; x < image.width; x++) {
            final p = image.getPixel(x, y);
            pixels[y * image.width + x] =
                (0xFF << 24) | (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt();
          }
        }
        final source = RGBLuminanceSource(image.width, image.height, pixels);
        final bitmap = BinaryBitmap(HybridBinarizer(source));
        final result = QRCodeReader().decode(bitmap);
        raw = result.text.trim();
      }
    } catch (_) {
      raw = null; // không tìm thấy mã QR trong ảnh hoặc ảnh lỗi
    }
    if (!mounted) return;
    if (raw == null || raw!.isEmpty) {
      NotificationOverlayManager().showError(
        title: tr('Không đọc được mã QR'),
        message: tr('Ảnh không có mã QR rõ nét — thử ảnh sắc nét/thẳng hơn, hoặc dùng "Quét QR" bằng camera.'),
      );
      return;
    }
    _momoQrCtrl.text = raw!;
    await _saveMomo(vietQrRaw: raw!);
  }

  List<Map<String, dynamic>> _extractList(Map<String, dynamic> res) {
    final ok = res['isSuccess'] == true || res['IsSuccess'] == true;
    final data = res['data'] ?? res['Data'];
    if (ok && data is List) {
      return data
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    return const [];
  }

  void _rebuildMomoSpeakerRows(List<Map<String, dynamic>> data) {
    for (final r in _momoSpeakers) {
      r.codeCtrl.dispose();
    }
    _momoSpeakers.clear();
    for (final e in data) {
      final code = (e['momoStoreId'] ?? '').toString();
      final bid = (e['branchId'] ?? '').toString();
      _momoSpeakers.add(_MomoSpeakerRow(
        branchId: bid.isEmpty ? null : bid,
        code: code,
        hasKey: e['hasKey'] == true,
      ));
    }
  }

  /// Sinh khóa cho loa đã lưu → hiện một lần để nạp vào loa. Loa chưa có khóa chỉ đọc thông báo,
  /// máy chủ không cho tự xác nhận đơn theo tiền loa báo.
  Future<void> _generateSpeakerKey(_MomoSpeakerRow row) async {
    if (!_canEdit || row.generatingKey) return;
    final code = row.savedCode;
    if (code.isEmpty || row.codeCtrl.text.trim() != code) {
      NotificationOverlayManager().showWarning(
        title: tr('Chưa lưu mã loa'),
        message: tr('Bấm «Lưu mã theo chi nhánh» trước rồi mới tạo khóa cho loa.'),
      );
      return;
    }
    if (row.hasKey) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Đổi khóa loa?')),
          content: Text(tr(
              'Khóa cũ của loa «$code» hết hiệu lực ngay. Loa còn dùng khóa cũ sẽ chỉ đọc thông báo, '
              'không tự xác nhận đơn cho tới khi nạp khóa mới.')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Hủy')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Đổi khóa')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => row.generatingKey = true);
    final res = await ApiService().createMomoSpeakerKey(code);
    if (!mounted) return;
    setState(() => row.generatingKey = false);
    final data = res['data'] ?? res['Data'];
    final key = data is Map ? (data['key'] ?? data['Key'] ?? '').toString() : '';
    if ((res['isSuccess'] == true || res['IsSuccess'] == true) && key.isNotEmpty) {
      setState(() => row.hasKey = true);
      await _showSpeakerKeyDialog(code, key);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không tạo được khóa loa',
        message: (res['message'] ?? res['Message'] ?? 'Kiểm tra kết nối rồi thử lại.').toString(),
      );
    }
  }

  Future<void> _showSpeakerKeyDialog(String code, String key) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Khóa loa «$code»')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: SboxColors.slate50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: SboxColors.slate200),
              ),
              child: SelectableText(
                key,
                style: const TextStyle(
                    fontFamily: 'monospace', fontSize: 15, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              tr('Nạp khóa này vào loa. Loa chưa có khóa chỉ đọc thông báo, không tự xác nhận đơn.'),
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
            const SizedBox(height: 6),
            Text(
              tr('Khóa chỉ hiện một lần — đóng hộp này là không xem lại được, phải tạo khóa mới.'),
              style: TextStyle(fontSize: 12, color: Colors.orange.shade800, height: 1.35),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: key));
              NotificationOverlayManager().showSuccess(
                title: tr('Đã sao chép'),
                message: tr('Đã sao chép khóa loa'),
              );
            },
            icon: const Icon(Icons.copy, size: 18),
            label: Text(tr('Sao chép')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Đóng')),
          ),
        ],
      ),
    );
  }

  List<DropdownMenuItem<String?>> _branchItems(String? current) {
    final items = <DropdownMenuItem<String?>>[
      DropdownMenuItem<String?>(
        value: null,
        child: Text(tr('Cửa hàng gốc (không chi nhánh)'),
            overflow: TextOverflow.ellipsis),
      ),
    ];
    final ids = <String?>{null};
    for (final b in _branches) {
      final id = b['id']?.toString();
      if (id == null || id.isEmpty) continue;
      ids.add(id);
      final name = (b['name'] ?? b['code'] ?? id).toString();
      final hq = b['isHeadquarter'] == true;
      items.add(DropdownMenuItem<String?>(
        value: id,
        child: Text(hq ? tr('$name (trụ sở)') : name,
            overflow: TextOverflow.ellipsis),
      ));
    }
    if (current != null && current.isNotEmpty && !ids.contains(current)) {
      items.add(DropdownMenuItem<String?>(
        value: current,
        child: Text(tr('Chi nhánh đã xoá'), overflow: TextOverflow.ellipsis),
      ));
    }
    return items;
  }

  Future<void> _saveMomoSpeakers() async {
    if (!_canEdit) return;
    // Chặn 2 dòng cùng một mã MoMo (backend khớp theo mã đầu tiên tìm thấy).
    final seen = <String>{};
    for (final r in _momoSpeakers) {
      final c = r.codeCtrl.text.trim();
      if (c.isEmpty) continue;
      if (!seen.add(c.toLowerCase())) {
        NotificationOverlayManager().showError(
          title: tr('Trùng mã'),
          message: tr('Mã MoMo "$c" bị lặp ở 2 dòng — mỗi loa một mã'),
        );
        return;
      }
    }
    setState(() => _savingMomoSpeakers = true);
    final speakers = _momoSpeakers
        .where((r) => r.codeCtrl.text.trim().isNotEmpty)
        .map((r) => <String, dynamic>{
              'momoStoreId': r.codeCtrl.text.trim(),
              'branchId': r.branchId,
            })
        .toList();
    final res = await ApiService().putMomoSpeakers(speakers);
    if (!mounted) return;
    setState(() => _savingMomoSpeakers = false);
    if (res['isSuccess'] == true || res['IsSuccess'] == true) {
      final data = res['data'] ?? res['Data'];
      if (data is List) {
        setState(() => _rebuildMomoSpeakerRows(data
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()));
      }
      NotificationOverlayManager().showSuccess(
        title: tr('Đã lưu'),
        message: tr('Đã lưu mã MoMo theo chi nhánh'),
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được mã MoMo theo chi nhánh',
        message: (res['message'] ??
                res['Message'] ??
                'Kiểm tra kết nối rồi thử lại.')
            .toString(),
      );
    }
  }

  Widget _momoBranchSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.store_mall_directory_outlined,
                size: 18, color: SboxColors.slate700),
            const SizedBox(width: 6),
            Expanded(
              child: Text(tr('Mã MoMo theo chi nhánh'),
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13)),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          tr('Mỗi loa MoMo có một "mã cửa hàng" (store_id). Gán mã đó cho đúng chi nhánh '
              'để tiền loa báo về chỉ khớp đơn của chi nhánh đó. Để chi nhánh trống = cửa hàng gốc.'),
          style: TextStyle(
              fontSize: 12, color: SboxColors.slate700, height: 1.35),
        ),
        const SizedBox(height: 10),
        if (_momoSpeakers.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(tr('Chưa gán loa nào. Bấm "Thêm loa" để thêm mã.'),
                style:
                    TextStyle(fontSize: 12, color: Colors.orange.shade800)),
          ),
        for (int i = 0; i < _momoSpeakers.length; i++) _momoSpeakerRow(i),
        const SizedBox(height: 8),
        // Wrap: hai nút không đủ chỗ trên màn điện thoại 390 px (tràn 26 px), nút Lưu bị cắt mất chữ.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton.icon(
              onPressed: (!_canEdit || _savingMomoSpeakers)
                  ? null
                  : () => setState(() => _momoSpeakers.add(_MomoSpeakerRow())),
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Thêm loa')),
            ),
            FilledButton.icon(
              onPressed:
                  (!_canEdit || _savingMomoSpeakers) ? null : _saveMomoSpeakers,
              icon: _savingMomoSpeakers
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.save_outlined, size: 18),
              label: Text(tr('Lưu mã theo chi nhánh')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _momoSpeakerRow(int i) {
    final row = _momoSpeakers[i];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                flex: 5,
                child: TextField(
                  controller: row.codeCtrl,
                  enabled: _canEdit && !_savingMomoSpeakers,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    labelText: tr('Mã MoMo của loa (store_id)'),
                    hintText: tr('vd. 0123456789'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 4,
                child: DropdownButtonFormField<String?>(
                  value: row.branchId,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: tr('Chi nhánh'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: _branchItems(row.branchId),
                  onChanged: (!_canEdit || _savingMomoSpeakers)
                      ? null
                      : (v) => setState(() => row.branchId = v),
                ),
              ),
              IconButton(
                tooltip: tr('Xoá dòng'),
                onPressed: (!_canEdit || _savingMomoSpeakers)
                    ? null
                    : () => setState(() {
                          _momoSpeakers[i].codeCtrl.dispose();
                          _momoSpeakers.removeAt(i);
                        }),
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
          if (row.savedCode.isNotEmpty) _momoSpeakerKeyLine(row),
        ],
      ),
    );
  }

  /// Chip «Đã có khóa / Chưa có khóa» + nút tạo / đổi khóa cho loa đã lưu.
  Widget _momoSpeakerKeyLine(_MomoSpeakerRow row) {
    final color = row.hasKey ? Colors.green.shade700 : Colors.orange.shade800;
    final busy = row.generatingKey || _savingMomoSpeakers;
    return Padding(
      padding: const EdgeInsets.only(top: 4, left: 2),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: color.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(row.hasKey ? Icons.verified_user_outlined : Icons.key_off_outlined,
                    size: 14, color: color),
                const SizedBox(width: 4),
                Text(row.hasKey ? tr('Đã có khóa') : tr('Chưa có khóa'),
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color)),
              ],
            ),
          ),
          TextButton.icon(
            onPressed: (!_canEdit || busy) ? null : () => unawaited(_generateSpeakerKey(row)),
            icon: row.generatingKey
                ? const SizedBox(
                    width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.key_outlined, size: 16),
            label: Text(row.hasKey ? tr('Đổi khóa') : tr('Tạo khóa loa')),
          ),
        ],
      ),
    );
  }

  Widget _momoCard() {
    final hasTpl = (_momoQrAccount ?? '').isNotEmpty;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: SboxColors.slate200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _momoAutoConfirm,
              onChanged: (!_canEdit || _savingMomo)
                  ? null
                  : (v) => _saveMomo(enabled: v),
              title: Text(tr('Tự động xác nhận thanh toán qua loa'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(tr(
                  'Loa báo tiền về → nếu đúng 1 đơn đang chờ cùng SỐ TIỀN trong 2 giờ thì tự thanh toán + in. '
                  'Nếu có 2 đơn cùng số tiền hoặc không khớp → KHÔNG tự khớp, thu ngân kiểm tra. '
                  'Chỉ chạy với loa ĐÃ CÓ KHÓA (tạo ở mục «Mã MoMo theo chi nhánh» bên dưới rồi nạp vào loa); '
                  'loa chưa có khóa chỉ đọc thông báo.')),
            ),
            _noteCard(
              icon: Icons.warning_amber_rounded,
              color: Colors.orange,
              title: 'Khớp mềm theo số tiền',
              body: 'Loa MoMo không gửi mã đơn nên chỉ khớp theo số tiền. Hai đơn cùng số tiền, '
                  'thiếu/thừa tiền hoặc tiền của khách khác đều có thể nhầm — đối chiếu trong báo cáo Đối soát.',
            ),
            const SizedBox(height: 12),
            Text(tr('Mẫu VietQR của loa (để sinh QR động theo đơn)'),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 4),
            Text(
              hasTpl
                  ? tr('Đã lưu: BIN $_momoQrBin · TK $_momoQrAccount')
                  : tr('Chưa có mẫu. Quét/dán chuỗi VietQR tĩnh in trên loa vào ô dưới.'),
              style: TextStyle(fontSize: 12, color: hasTpl ? SboxColors.slate700 : Colors.orange.shade800),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: (!_canEdit || _savingMomo) ? null : _pickMomoQrImage,
                icon: const Icon(Icons.image_outlined, size: 18),
                label: Text(tr('Tải ảnh QR (chọn ảnh có sẵn)')),
              ),
            ),
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: (!_canEdit || _savingMomo) ? null : _scanMomoQr,
                icon: const Icon(Icons.qr_code_scanner, size: 16),
                label: Text(tr('Hoặc quét bằng camera (cần máy có camera)'),
                    style: const TextStyle(fontSize: 12)),
              ),
            ),
            const SizedBox(height: 4),
            Text(tr('Khuyên dùng "Tải ảnh QR": chọn ảnh QR chụp màn hình / tải từ web MoMo → tự giải mã + điền. Máy tính bàn không có camera thì không quét trực tiếp được. Hoặc dán tay chuỗi VietQR vào ô dưới:'),
                style: const TextStyle(fontSize: 11, color: SboxColors.slate600)),
            const SizedBox(height: 6),
            TextField(
              controller: _momoQrCtrl,
              enabled: _canEdit && !_savingMomo,
              maxLines: 2,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
              decoration: InputDecoration(
                hintText: tr('00020101021138…6304XXXX'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                if (hasTpl)
                  TextButton.icon(
                    onPressed: (!_canEdit || _savingMomo) ? null : () => _saveMomo(vietQrRaw: ''),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: Text(tr('Xóa mẫu')),
                  ),
                const Spacer(),
                FilledButton.icon(
                  onPressed: (!_canEdit || _savingMomo)
                      ? null
                      : () {
                          final raw = _momoQrCtrl.text.trim();
                          if (raw.isEmpty) {
                            NotificationOverlayManager().showError(
                              title: tr('Thiếu mã'),
                              message: tr('Dán chuỗi VietQR in trên loa trước khi lưu'),
                            );
                            return;
                          }
                          _saveMomo(vietQrRaw: raw);
                        },
                  icon: _savingMomo
                      ? const SizedBox(
                          width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_outlined, size: 18),
                  label: Text(tr('Lưu mẫu QR')),
                ),
              ],
            ),
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 14),
            _momoBranchSection(),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const PosPaymentReconcileReportScreen())),
                icon: const Icon(Icons.fact_check_outlined, size: 18),
                label: Text(tr('Xem báo cáo đối soát tiền về (Tingee / loa MoMo)')),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _noteCard({
    required IconData icon,
    required MaterialColor color,
    required String title,
    required String body,
  }) {
    return Card(
      color: color.shade50,
      elevation: 0,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color.shade800, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr(title),
                      style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: color.shade900)),
                  const SizedBox(height: 4),
                  Text(tr(body),
                      style: TextStyle(
                          fontSize: 13,
                          height: 1.35,
                          color: color.shade900)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bankCard() {
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        child: _vietQrBody(),
      ),
    );
  }

  List<PosTransferPriorityEntry> get _priorityEntries => buildPosTransferPriorityEntries(
        accounts: _bankAccounts,
        savedOrder: _transferOrder,
        tingeeAvailable: _tingeeEnabled && _platformTingeeConfigured,
        preferTingee: _defaultProvider.toLowerCase().contains('tingee'),
        momoAccountNumber: _momoQrBin == null ? null : _momoQrAccount,
        momoAutoConfirm: _momoAutoConfirm,
        preferredBankId: _vietQrBankId,
      );

  Widget _priorityCard() {
    final entries = _priorityEntries;
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < entries.length; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${i + 1}. ${tr(entries[i].label)} · ${tr(entries[i].detail)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: _canEdit && !_settingsLoadFailed
                  ? () async {
                      final order = await showPosTransferPriorityDialog(context, entries: entries);
                      if (order == null || !mounted) return;
                      setState(() => _transferOrder = order);
                      NotificationOverlayManager().showSuccess(
                        title: tr('Đã lưu thứ tự ưu tiên'),
                        message: tr('Bấm «Chuyển khoản» sẽ chọn sẵn tài khoản đứng đầu'),
                      );
                    }
                  : null,
              icon: const Icon(Icons.swap_vert, size: 18),
              label: Text(tr('Sắp xếp')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _paymentQrOverlayCard() {
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Hiện mã QR nổi ở màn chính'),
              style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(
            tr(_paymentQrOverlay
                ? 'Chọn chuyển khoản là mã QR nổi lên. Hợp với quầy có tự báo chuyển khoản.'
                : 'Mã không tự nổi lên. Vẫn xem được mã trong màn thanh toán.'),
            style: const TextStyle(fontSize: 12),
          ),
          value: _paymentQrOverlay,
          onChanged: _canEdit && !_savingVietQr
              ? (v) => unawaited(_savePaymentQrOverlay(v))
              : null,
        ),
      ),
    );
  }

  Widget _tingeeCard() {
    final remain = (_credits?['remainingCount'] as num?)?.toInt() ?? 0;
    return Card(
      elevation: 0,
      color: Colors.white,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: SboxColors.slate300),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Bật tự báo CK'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(
                tr(_tingeeEnabled
                    ? 'QR bán hàng dùng số VA Tingee'
                    : 'Tắt — thu ngân tự bấm Thanh toán'),
                style: const TextStyle(fontSize: 12),
              ),
              value: _tingeeEnabled,
              onChanged: _canEdit && !_savingTingee
                  ? (v) => unawaited(_saveTingee(enabled: v))
                  : null,
            ),
            if (_tingeeEnabled) ...[
              _tingeeStatusBanner(),
              const SizedBox(height: 8),
              // SBOX POS iOS: lượt thông báo là hàng số, không bán ngoài In-App Purchase (App Store 3.1.1).
              if (!SboxAppVariant.iosStoreApp) ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.notifications_active_outlined),
                title: Text(tr('Lượt thông báo còn $remain')),
                subtitle: Text(
                  tr('Mỗi lần CK thành công trừ 1 lượt. Hết lượt thì tiền về vẫn được ghi nhận nhưng KHÔNG tự xác nhận đơn — thu ngân tự bấm thanh toán.'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              if (_packages.isNotEmpty && !SboxAppVariant.iosStoreApp)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _packages.map((pkg) {
                    final name = (pkg['name'] ?? 'Gói').toString();
                    final credits = (pkg['creditCount'] as num?)?.toInt() ?? 0;
                    final price = pkg['price']?.toString() ?? '0';
                    return OutlinedButton(
                      onPressed: _creatingPurchase
                          ? null
                          : () => _createPurchase(pkg),
                      child: Text(tr('Mua $name · $credits lượt · $price đ')),
                    );
                  }).toList(),
                ),
              const SizedBox(height: 8),
              Text(tr('Gắn / đổi ngân hàng với Tingee'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(
                tr('Điền STK cửa hàng rồi bấm Gắn STK. Mở app ngân hàng duyệt. QR bán hàng sẽ dùng số VA Tingee trả về (vd. TGE…VCB), không phải STK thật.'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate700),
              ),
              const SizedBox(height: 8),
              TingeeBankAttachPanel(
                hasMerchant: _merchantCtrl.text.trim().isNotEmpty ||
                    _platformTingeeConfigured,
                initialBankBin: _receiveAccount?.bankCode,
                initialAccountNumber: _receiveAccount?.accountNumber,
                initialAccountName: _receiveAccount?.accountName,
                linkedAccounts: _tingeeLinkedAccounts,
                onStatusChanged: () async {
                  await _reloadBanks();
                  await _reloadTingeeStatus();
                  final settings = await _api.getSettings();
                  if (!mounted || settings == null) return;
                  setState(() {
                    _tingeeVaAccountNumber =
                        (settings['tingeeVaAccountNumber'] ?? '')
                            .toString()
                            .trim();
                    _vaCtrl.text = _tingeeVaAccountNumber;
                  });
                },
                onVaApplied: (va) {
                  unawaited(_reloadBanks());
                  unawaited(_reloadTingeeStatus());
                },
              ),
              if (_vietQrEnabled)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Nút Chuyển khoản mặc định dùng Tingee')),
                    subtitle: Text(
                      tr('Tắt thì nút CK hiện VietQR STK cửa hàng (không tự hoàn tất đơn).'),
                      style: const TextStyle(fontSize: 12),
                    ),
                    value: _defaultProvider.toLowerCase().contains('tingee'),
                    onChanged: _canEdit
                        ? (v) {
                            setState(() =>
                                _defaultProvider = v ? 'Tingee' : 'VietQr');
                            unawaited(_saveTingee());
                          }
                        : null,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tingeeStatusBanner() {
    if (!_platformTingeeConfigured) {
      return _noteCard(
        icon: Icons.warning_amber,
        color: Colors.orange,
        title: 'Sbox chưa cấu hình Tingee',
        body: 'Liên hệ SuperAdmin nhập Client ID / Secret trên cổng platform trước.',
      );
    }
    final link = () {
      for (final a in _tingeeLinkedAccounts) {
        if ((a['status'] ?? '').toString().toLowerCase() == 'active') {
          return a;
        }
      }
      return _tingeeLinkedAccounts.isEmpty ? null : _tingeeLinkedAccounts.first;
    }();
    final va = (link?['vaAccountNumber'] ?? _tingeeVaAccountNumber)
        .toString()
        .trim();
    final stk = (link?['accountNumber'] ?? _receiveAccount?.accountNumber ?? '')
        .toString()
        .trim();
    final bank = tingeeBankName(
        (link?['bankBin'] ?? _receiveAccount?.bankShortName ?? 'VCB').toString());
    if (va.isEmpty) {
      return _noteCard(
        icon: Icons.link_off,
        color: Colors.orange,
        title: 'Chưa gắn ngân hàng',
        body: 'Gắn STK bên dưới rồi duyệt trên app ngân hàng. Sau đó QR bán hàng mới có số VA.',
      );
    }
    return _noteCard(
      icon: Icons.verified_outlined,
      color: SboxColors.okSwatch,
      title: 'Đã sẵn sàng nhận CK',
      body: 'QR khách quét: $va ($bank)\n'
          'Tiền về STK cửa hàng: ${stk.isEmpty ? '—' : stk}\n'
          'Nội dung CK phải giữ mã đơn trên QR để tự khớp.',
    );
  }

  Widget _vietQrBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_shopBankAccounts.isEmpty)
          Text(tr('Chưa có tài khoản. Thêm STK Vietcombank / ngân hàng của cửa hàng.'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate600))
        else
          DropdownButtonFormField<String?>(
            value: _shopBankAccounts.any((a) => a.id == _vietQrBankId)
                ? _vietQrBankId
                : (_shopBankAccounts
                        .where((a) => a.isDefault)
                        .map((a) => a.id)
                        .firstOrNull ??
                    _shopBankAccounts.first.id),
            // Tên NH + STK dài tràn ~90 px trên điện thoại khi thiếu isExpanded.
            isExpanded: true,
            decoration: InputDecoration(
              labelText: tr('STK nhận tiền'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            items: _shopBankAccounts
                .map(
                  (a) => DropdownMenuItem(
                    value: a.id,
                    child: Text(
                      a.isDefault
                          ? '${a.bankShortName ?? a.bankName} · ${a.accountNumber} (${tr('Mặc định')})'
                          : '${a.bankShortName ?? a.bankName} · ${a.accountNumber}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                )
                .toList(),
            onChanged: _canEdit
                ? (v) {
                    setState(() => _vietQrBankId = v);
                    unawaited(_saveReceiveBank(bankChanged: true));
                  }
                : null,
          ),
        Wrap(
          children: [
            TextButton.icon(
              onPressed: _canEdit
                  ? () async {
                      final ok = await showPosBankAccountFormDialog(context);
                      if (ok) await _reloadBanks();
                    }
                  : null,
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Thêm STK')),
            ),
            if (_shopBankAccounts.isNotEmpty)
              TextButton(
                onPressed: _canEdit
                    ? () async {
                        final shop = _shopBankAccounts;
                        final current = shop.firstWhere(
                          (a) => a.id ==
                              (_vietQrBankId ?? shop.first.id),
                          orElse: () => shop.first,
                        );
                        final ok = await showPosBankAccountFormDialog(
                          context,
                          account: current,
                        );
                        if (ok) await _reloadBanks();
                      }
                    : null,
                child: Text(tr('Sửa')),
              ),
            // Trước đây màn này chỉ có Thêm / Sửa: tài khoản nhập nhầm không gỡ được khỏi máy bán hàng.
            if (_shopBankAccounts.isNotEmpty)
              TextButton(
                onPressed: _canEdit && !_savingVietQr ? _deleteReceiveBank : null,
                style: TextButton.styleFrom(foregroundColor: SboxColors.danger),
                child: Text(tr('Xóa')),
              ),
          ],
        ),
      ],
    );
  }
}
