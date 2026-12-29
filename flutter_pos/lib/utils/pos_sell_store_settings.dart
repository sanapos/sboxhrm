import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_service.dart';
import 'pos_sell_settings_helper.dart';

typedef PosSellFeesParsed = ({
  bool enableSurcharge,
  bool enableDeliveryFee,
  String? surchargeLabel,
  bool? surchargeIsPercent,
  double? surchargeDefault,
  double? deliveryFeeDefault,
});

typedef PosSellVietQrParsed = ({
  bool showAtPayment,
  String? bankAccountId,
  bool? showOverlay,
});

/// Cách tính thuế VAT trên màn bán hàng.
enum PosSellTaxMode {
  includedInPrice('included', 'Giá bán đã bao gồm thuế'),
  perItem('per_item', 'Thuế theo từng mặt hàng'),
  orderTotal('order_total', 'Thuế trên tổng đơn hàng');

  const PosSellTaxMode(this.key, this.label);

  final String key;
  final String label;

  static PosSellTaxMode fromKey(String? key) {
    return PosSellTaxMode.values.firstWhere(
      (e) => e.key == key,
      orElse: () => PosSellTaxMode.includedInPrice,
    );
  }
}

/// Nhóm dữ liệu trong ExtraJson của thiết lập bán hàng mà một màn thiết lập sửa — lưu chỉ ghi nhóm này,
/// nhóm khác giữ theo bản mới nhất trên máy chủ (không lưu đè thay đổi của máy khác bằng bản cũ trên máy).
///
/// [staticQr] chỉ ghi khi được nêu rõ trong `sections` (màn «QR tĩnh in trên hóa đơn»).
enum PosSellStoreSection { receiptStore, sellTax, fees, vietQr, staticQr }

/// Thông tin cửa hàng hiển thị trên màn bán hàng và mẫu in.
class PosSellStoreSettings {
  const PosSellStoreSettings({
    this.storeName = '',
    this.address = '',
    this.phone = '',
    this.taxMode = PosSellTaxMode.includedInPrice,
    this.defaultVatRate = 8,
    this.vietQrBankAccountId,
    this.showVietQrAtPayment = true,
    this.showPaymentQrOverlay = true,
    this.enableSurcharge = false,
    this.enableDeliveryFee = false,
    this.surchargeLabel = '',
    this.surchargeIsPercent = false,
    this.surchargeDefault = 0,
    this.deliveryFeeDefault = 0,
    this.staticQrPayload = '',
  });

  final String storeName;
  final String address;
  final String phone;

  /// Chế độ tính thuế VAT.
  final PosSellTaxMode taxMode;

  /// % VAT mặc định (đơn hàng hoặc giá đã gồm thuế).
  final double defaultVatRate;

  /// Tài khoản NH nhận VietQR (null = dùng mặc định).
  final String? vietQrBankAccountId;

  /// Hiện mã VietQR trên màn thanh toán.
  final bool showVietQrAtPayment;

  /// Chọn chuyển khoản → QR nổi che màn chính. Tắt: QR vẫn trong màn thanh toán + màn phụ.
  final bool showPaymentQrOverlay;

  /// Hiện phụ thu (tiền hoặc %) trên màn thanh toán.
  final bool enableSurcharge;

  /// Hiện phí giao hàng trên màn thanh toán.
  final bool enableDeliveryFee;

  /// Tên hiển thị (trống = «Phụ thu»).
  final String surchargeLabel;

  /// Mặc định phụ phí theo % (true) hoặc tiền (false).
  final bool surchargeIsPercent;

  /// Mức mặc định tự nhảy trên đơn mới. 0 = không tự điền.
  final double surchargeDefault;

  /// Gợi ý phí GH (đ) tự nhảy trên đơn mới. 0 = không tự điền.
  final double deliveryFeeDefault;

  /// Nội dung mã QR tĩnh in trên hóa đơn khi không tạo được VietQR động (ngân hàng không hỗ trợ, chỉ có tấm
  /// QR in sẵn của ngân hàng / ví). Giải mã từ ảnh chủ cửa hàng tải lên. Rỗng = không có.
  final String staticQrPayload;

  String get surchargeDisplayName {
    final t = surchargeLabel.trim();
    return t.isEmpty ? 'Phụ thu' : t;
  }

  bool get hasInfo =>
      storeName.trim().isNotEmpty ||
      address.trim().isNotEmpty ||
      phone.trim().isNotEmpty;

  PosSellStoreSettings copyWith({
    String? storeName,
    String? address,
    String? phone,
    PosSellTaxMode? taxMode,
    double? defaultVatRate,
    String? vietQrBankAccountId,
    bool clearVietQrBankAccountId = false,
    bool? showVietQrAtPayment,
    bool? showPaymentQrOverlay,
    bool? enableSurcharge,
    bool? enableDeliveryFee,
    String? surchargeLabel,
    bool? surchargeIsPercent,
    double? surchargeDefault,
    double? deliveryFeeDefault,
    String? staticQrPayload,
  }) =>
      PosSellStoreSettings(
        storeName: storeName ?? this.storeName,
        address: address ?? this.address,
        phone: phone ?? this.phone,
        taxMode: taxMode ?? this.taxMode,
        defaultVatRate: defaultVatRate ?? this.defaultVatRate,
        vietQrBankAccountId: clearVietQrBankAccountId
            ? null
            : (vietQrBankAccountId ?? this.vietQrBankAccountId),
        showVietQrAtPayment: showVietQrAtPayment ?? this.showVietQrAtPayment,
        showPaymentQrOverlay: showPaymentQrOverlay ?? this.showPaymentQrOverlay,
        enableSurcharge: enableSurcharge ?? this.enableSurcharge,
        enableDeliveryFee: enableDeliveryFee ?? this.enableDeliveryFee,
        surchargeLabel: surchargeLabel ?? this.surchargeLabel,
        surchargeIsPercent: surchargeIsPercent ?? this.surchargeIsPercent,
        surchargeDefault: surchargeDefault ?? this.surchargeDefault,
        deliveryFeeDefault: deliveryFeeDefault ?? this.deliveryFeeDefault,
        staticQrPayload: staticQrPayload ?? this.staticQrPayload,
      );

  static const _kName = 'pos_sell_store_name';
  static const _kAddress = 'pos_sell_store_address';
  static const _kPhone = 'pos_sell_store_phone';
  static const _kTaxMode = 'pos_sell_tax_mode';
  static const _kVatRate = 'pos_sell_default_vat_rate';
  static const _kVietQrBankId = 'pos_sell_vietqr_bank_id';
  static const _kShowVietQr = 'pos_sell_show_vietqr_payment';
  static const _kShowPaymentQrOverlay = 'pos_sell_show_payment_qr_overlay';
  static const _kEnableSurcharge = 'pos_sell_enable_surcharge';
  static const _kEnableDeliveryFee = 'pos_sell_enable_delivery_fee';
  static const _kSurchargeLabel = 'pos_sell_surcharge_label';
  static const _kSurchargeIsPercent = 'pos_sell_surcharge_is_percent';
  static const _kSurchargeDefault = 'pos_sell_surcharge_default';
  static const _kDeliveryFeeDefault = 'pos_sell_delivery_fee_default';
  static const _kStaticQr = 'pos_sell_static_qr_payload';

  static String formatAmount(double v) =>
      v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  static double parseAmount(String raw) {
    final t = raw.replaceAll(RegExp(r'[^0-9.,]'), '').replaceAll(',', '.');
    return double.tryParse(t) ?? 0;
  }

  /// Tên phụ phí ghi trên hóa đơn (chủ cửa hàng đặt «Phí dịch vụ» thì giấy ghi đúng vậy) — theo lần đọc thiết lập gần
  /// nhất; mọi đường in đều đọc thiết lập ngay trước khi in. Trước đây giấy luôn ghi «Phụ thu».
  static String billSurchargeName = 'Phụ thu';

  /// Bản vừa lưu — màn bán đang mở (giữ sống dưới màn thiết lập) nhận thay đổi ngay.
  static final ValueNotifier<PosSellStoreSettings?> saved = ValueNotifier(null);

  static String? _peekedExtraJson;
  static DateTime? _peekedAt;

  /// Lần đọc gần nhất lấy được thiết lập từ máy chủ (kể cả ExtraJson rỗng).
  static bool _peekedFromServer = false;

  static void invalidateServerCache() {
    _peekedExtraJson = null;
    _peekedFromServer = false;
    _peekedAt = null;
  }

  /// Bỏ bản thiết lập bán hàng lưu trên máy (tên / địa chỉ in bill, thuế, VietQR, phụ thu) khi máy chuyển sang
  /// cửa hàng khác: các khóa này không gắn mã cửa hàng, để lại thì cửa hàng mới in đầu trang và bị lưu đè
  /// thuế / tài khoản VietQR của cửa hàng cũ.
  static Future<void> clearDeviceCopy() async {
    invalidateServerCache();
    final prefs = await SharedPreferences.getInstance();
    for (final k in const [
      _kName, _kAddress, _kPhone, _kTaxMode, _kVatRate, _kVietQrBankId, _kShowVietQr,
      _kShowPaymentQrOverlay, _kEnableSurcharge, _kEnableDeliveryFee, _kSurchargeLabel,
      _kSurchargeIsPercent, _kSurchargeDefault, _kDeliveryFeeDefault, _kStaticQr,
    ]) {
      await prefs.remove(k);
    }
  }

  static Future<String?>? _peekInflight;

  /// Đã có bản đệm → trả ngay (in bill không chờ API thiết lập ~0,4s), quá 30s thì tải lại ở nền.
  static Future<String?> _peekSellExtraJson() async {
    if (_peekedAt != null) {
      if (DateTime.now().difference(_peekedAt!) >= const Duration(seconds: 30)) {
        unawaited(_fetchSellExtraJson());
      }
      return _peekedExtraJson;
    }
    return _fetchSellExtraJson();
  }

  static Future<String?> _fetchSellExtraJson() {
    return _peekInflight ??= () async {
      try {
        final loaded = await PosSellSettingsHelper(ApiService()).load();
        _peekedExtraJson = loaded.settings?.extraJson;
        _peekedFromServer = loaded.settings != null;
        _peekedAt = DateTime.now();
      } catch (_) {}
      return _peekedExtraJson;
    }()
        .whenComplete(() {
      _peekInflight = null;
    });
  }

  /// Tên/địa chỉ/SĐT in bill = Thiết lập cửa hàng (prefs + ExtraJson.receiptStore).
  /// Không lấy JWT / tên tài khoản («link cửa hàng»).
  static Future<PosSellStoreSettings> load({
    String? extraJson,
    bool peekServer = true,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    var name = prefs.getString(_kName) ?? '';
    var address = prefs.getString(_kAddress) ?? '';
    var phone = prefs.getString(_kPhone) ?? '';

    final callerGaveServerJson = extraJson != null;
    extraJson ??= peekServer ? await _peekSellExtraJson() : null;
    final fromServer = callerGaveServerJson || (peekServer && _peekedFromServer);
    final parsed = parseReceiptStoreFields(extraJson);
    if (parsed != null) {
      // Máy chủ có trường nào thì lấy đúng trường đó, kể cả rỗng (chủ cửa hàng xóa địa chỉ / SĐT in bill);
      // trước đây rỗng thì giữ bản cũ trên máy nên không xóa được.
      if ((parsed.$1 ?? '').isNotEmpty) name = parsed.$1!;
      if (parsed.$2 != null) address = parsed.$2!;
      if (parsed.$3 != null) phone = parsed.$3!;
    }

    final vatRaw = prefs.getDouble(_kVatRate);
    // Thuế theo server (hóa đơn, QR đều đọc ExtraJson.sellTax) — tránh máy mới hiện mặc định rồi lưu đè.
    final serverTax = parseSellTax(extraJson);
    final fees = parseFees(extraJson);
    final vietQr = parseVietQr(extraJson);
    final settings = PosSellStoreSettings(
      storeName: name.trim(),
      address: address.trim(),
      phone: phone.trim(),
      // Máy chủ chưa có mục thuế → máy chủ tính «giá đã gồm thuế» (QrOrderTaxHelper). Trước đây máy lấy chế độ
      // lưu riêng trên máy (vd «thuế trên tổng 8%») → thu khách 540.000đ, đơn ghi 500.000đ, VAT 0.
      // Chỉ dùng bản trên máy khi không đọc được máy chủ (mất mạng).
      taxMode: serverTax?.$1 ??
          (fromServer ? PosSellTaxMode.includedInPrice : PosSellTaxMode.fromKey(prefs.getString(_kTaxMode))),
      defaultVatRate: serverTax?.$2 ?? (fromServer ? 8 : vatRaw ?? 8),
      vietQrBankAccountId: vietQr?.bankAccountId ?? prefs.getString(_kVietQrBankId),
      showVietQrAtPayment:
          vietQr?.showAtPayment ?? prefs.getBool(_kShowVietQr) ?? true,
      showPaymentQrOverlay:
          vietQr?.showOverlay ?? prefs.getBool(_kShowPaymentQrOverlay) ?? true,
      enableSurcharge: fees?.enableSurcharge ??
          prefs.getBool(_kEnableSurcharge) ??
          false,
      enableDeliveryFee: fees?.enableDeliveryFee ??
          prefs.getBool(_kEnableDeliveryFee) ??
          false,
      surchargeLabel: (fees?.surchargeLabel != null &&
              fees!.surchargeLabel!.isNotEmpty)
          ? fees.surchargeLabel!
          : (prefs.getString(_kSurchargeLabel) ?? ''),
      surchargeIsPercent: fees?.surchargeIsPercent ??
          prefs.getBool(_kSurchargeIsPercent) ??
          false,
      surchargeDefault: fees?.surchargeDefault ??
          prefs.getDouble(_kSurchargeDefault) ??
          0,
      deliveryFeeDefault: fees?.deliveryFeeDefault ??
          prefs.getDouble(_kDeliveryFeeDefault) ??
          0,
      // Bản trên máy để mất mạng vẫn in được mã tĩnh.
      staticQrPayload: parseStaticQr(extraJson) ?? prefs.getString(_kStaticQr) ?? '',
    );
    billSurchargeName = settings.surchargeDisplayName;
    return settings;
  }

  /// Tải thẳng từ máy chủ, bỏ bản đệm — màn thiết lập dùng trước khi cho sửa (bản đệm có thể cũ, lưu lại sẽ
  /// đè thay đổi của máy khác). [error] khác null: không tải được, [settings] là bản trên máy chỉ để xem.
  ///
  /// [feesOnThisDeviceOnly]: phụ thu / phí giao hàng đang bật trên máy này nhưng máy chủ chưa có (bản app cũ ghi lên máy
  /// trước khi máy chủ nhận) → tài khoản và máy khác không thấy; màn thiết lập phải mời bấm Lưu.
  static Future<({PosSellStoreSettings settings, String? error, bool feesOnThisDeviceOnly})> loadFresh(
      {ApiService? api}) async {
    String? error;
    String? extra;
    try {
      final loaded = await PosSellSettingsHelper(api ?? ApiService()).load();
      if (loaded.settings != null) {
        extra = loaded.settings!.extraJson ?? '';
        _peekedExtraJson = loaded.settings!.extraJson;
        _peekedFromServer = true;
        _peekedAt = DateTime.now();
      } else {
        error = loaded.error ?? 'Không tải được thiết lập';
      }
    } catch (_) {
      error = 'Không tải được thiết lập';
    }
    final s = await load(extraJson: extra, peekServer: false);
    return (
      settings: s,
      error: error,
      feesOnThisDeviceOnly: error == null && parseFees(extra) == null && (s.enableSurcharge || s.enableDeliveryFee),
    );
  }

  /// Lưu lên máy chủ rồi mới ghi bản trên máy. Trả null khi máy chủ đã lưu, ngược lại là lý do lỗi.
  /// [sections]: chỉ ghi các nhóm này lên máy chủ (null = mọi nhóm, như cũ).
  ///
  /// Trước đây ghi bản trên máy trước: máy chủ từ chối (mất mạng, không có quyền) thì máy này vẫn chạy theo số mới còn
  /// tài khoản khác thì không — «bật phụ thu ở đây được, nhân viên đăng nhập lại không có».
  Future<String?> save({ApiService? api, Set<PosSellStoreSection>? sections}) async {
    invalidateServerCache();
    final err = await persistSellTax(api ?? ApiService(), includeReceiptStore: true, sections: sections);
    if (err != null) return err;
    // Nhóm không sửa lấy theo máy chủ (bản vừa lưu) để màn bán đang mở không nhận lại bản cũ trên máy.
    final serverExtra = _peekedExtraJson;
    final kept = sections == null
        ? this
        : withServerReceiptStore(serverExtra)
            .withServerTax(serverExtra)
            .withServerFees(serverExtra)
            .withServerVietQr(serverExtra)
            .withServerStaticQr(serverExtra);
    await kept._writeDeviceCopy();
    saved.value = kept;
    return null;
  }

  /// Bản trên máy: dùng khi mất mạng.
  Future<void> _writeDeviceCopy() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kName, storeName.trim());
    await prefs.setString(_kAddress, address.trim());
    await prefs.setString(_kPhone, phone.trim());
    await prefs.setString(_kTaxMode, taxMode.key);
    await prefs.setDouble(_kVatRate, defaultVatRate);
    if (vietQrBankAccountId != null && vietQrBankAccountId!.isNotEmpty) {
      await prefs.setString(_kVietQrBankId, vietQrBankAccountId!);
    } else {
      await prefs.remove(_kVietQrBankId);
    }
    await prefs.setBool(_kShowVietQr, showVietQrAtPayment);
    await prefs.setBool(_kShowPaymentQrOverlay, showPaymentQrOverlay);
    await prefs.setBool(_kEnableSurcharge, enableSurcharge);
    await prefs.setBool(_kEnableDeliveryFee, enableDeliveryFee);
    await prefs.setString(_kSurchargeLabel, surchargeLabel.trim());
    await prefs.setBool(_kSurchargeIsPercent, surchargeIsPercent);
    await prefs.setDouble(_kSurchargeDefault, surchargeDefault);
    await prefs.setDouble(_kDeliveryFeeDefault, deliveryFeeDefault);
    await prefs.setString(_kStaticQr, staticQrPayload.trim());
  }

  /// Server thắng prefs — QR bill đọc ExtraJson.sellTax.
  PosSellStoreSettings withServerTax(String? extraJson) {
    final parsed = parseSellTax(extraJson);
    if (parsed == null) return this;
    return copyWith(taxMode: parsed.$1, defaultVatRate: parsed.$2);
  }

  /// Tên in bill từ ExtraJson.receiptStore — không dùng JWT.
  PosSellStoreSettings withServerReceiptStore(String? extraJson) {
    final parsed = parseReceiptStoreFields(extraJson);
    if (parsed == null) return this;
    return copyWith(
      storeName: (parsed.$1 ?? '').isNotEmpty ? parsed.$1 : storeName,
      address: parsed.$2 ?? address,
      phone: parsed.$3 ?? phone,
    );
  }

  /// Như [parseReceiptStore] nhưng phân biệt «không có trường» (null) với «để trống» ('').
  static (String?, String?, String?)? parseReceiptStoreFields(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return null;
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) return null;
      final rs = root['receiptStore'] ?? root['ReceiptStore'];
      if (rs is! Map) return null;
      final m = Map<String, dynamic>.from(rs);
      String? field(String a, String b) {
        return (m[a] ?? m[b])?.toString().trim();
      }

      return (field('name', 'Name'), field('address', 'Address'), field('phone', 'Phone'));
    } catch (_) {
      return null;
    }
  }

  /// Phụ thu / phí GH từ ExtraJson.fees — server thắng prefs.
  PosSellStoreSettings withServerFees(String? extraJson) {
    final parsed = parseFees(extraJson);
    if (parsed == null) return this;
    return copyWith(
      enableSurcharge: parsed.enableSurcharge,
      enableDeliveryFee: parsed.enableDeliveryFee,
      surchargeLabel: parsed.surchargeLabel,
      surchargeIsPercent: parsed.surchargeIsPercent,
      surchargeDefault: parsed.surchargeDefault,
      deliveryFeeDefault: parsed.deliveryFeeDefault,
    );
  }

  /// VietQR từ ExtraJson.vietQr — server thắng prefs (đồng bộ đa máy).
  PosSellStoreSettings withServerVietQr(String? extraJson) {
    final parsed = parseVietQr(extraJson);
    if (parsed == null) return this;
    return copyWith(
      showVietQrAtPayment: parsed.showAtPayment,
      showPaymentQrOverlay: parsed.showOverlay,
      clearVietQrBankAccountId: (parsed.bankAccountId ?? '').isEmpty,
      vietQrBankAccountId: parsed.bankAccountId,
    );
  }

  /// QR tĩnh từ ExtraJson.staticQr — server thắng prefs.
  PosSellStoreSettings withServerStaticQr(String? extraJson) {
    final parsed = parseStaticQr(extraJson);
    if (parsed == null) return this;
    return copyWith(staticQrPayload: parsed);
  }

  /// Nội dung QR tĩnh (`staticQr.payload`); null = máy chủ chưa có khóa này.
  static String? parseStaticQr(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return null;
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) return null;
      final sq = root['staticQr'] ?? root['StaticQr'];
      if (sq is! Map) return null;
      return '${sq['payload'] ?? sq['Payload'] ?? ''}'.trim();
    } catch (_) {
      return null;
    }
  }

  static bool hasServerReceiptStore(String? extraJson) =>
      parseReceiptStore(extraJson) != null;

  static (String, String, String)? parseReceiptStore(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return null;
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) return null;
      final rs = root['receiptStore'] ?? root['ReceiptStore'];
      if (rs is! Map) return null;
      final m = Map<String, dynamic>.from(rs);
      return (
        (m['name'] ?? m['Name'] ?? '').toString().trim(),
        (m['address'] ?? m['Address'] ?? '').toString().trim(),
        (m['phone'] ?? m['Phone'] ?? '').toString().trim(),
      );
    } catch (_) {
      return null;
    }
  }

  static bool hasServerTax(String? extraJson) => parseSellTax(extraJson) != null;

  static (PosSellTaxMode, double)? parseSellTax(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return null;
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) return null;
      final tax = root['sellTax'] ?? root['SellTax'];
      if (tax is! Map) return null;
      final m = Map<String, dynamic>.from(tax);
      final mode = PosSellTaxMode.fromKey(
          (m['mode'] ?? m['Mode'] ?? '').toString());
      final raw = m['vatRate'] ?? m['VatRate'];
      final rate = raw is num
          ? raw.toDouble()
          : double.tryParse('$raw') ?? 8;
      return (mode, rate.clamp(0, 100));
    } catch (_) {
      return null;
    }
  }

  static PosSellFeesParsed? parseFees(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return null;
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) return null;
      final fees = root['fees'] ?? root['Fees'];
      if (fees is! Map) return null;
      final m = Map<String, dynamic>.from(fees);
      bool flag(dynamic v) =>
          v == true || v == 1 || '$v'.toLowerCase() == 'true';
      double numVal(dynamic v) {
        if (v is num) return v.toDouble();
        return parseAmount('$v');
      }

      dynamic pick(String a, String b) {
        if (m.containsKey(a)) return m[a];
        if (m.containsKey(b)) return m[b];
        return null;
      }

      final labelRaw = pick('surchargeLabel', 'SurchargeLabel');
      final percentRaw = pick('surchargeIsPercent', 'SurchargeIsPercent');
      final surchargeRaw = pick('surchargeDefault', 'SurchargeDefault');
      final deliveryRaw = pick('deliveryFeeDefault', 'DeliveryFeeDefault');

      return (
        enableSurcharge: flag(m['enableSurcharge'] ?? m['EnableSurcharge']),
        enableDeliveryFee:
            flag(m['enableDeliveryFee'] ?? m['EnableDeliveryFee']),
        surchargeLabel: labelRaw == null ? null : '$labelRaw'.trim(),
        surchargeIsPercent: percentRaw == null ? null : flag(percentRaw),
        surchargeDefault: surchargeRaw == null ? null : numVal(surchargeRaw),
        deliveryFeeDefault: deliveryRaw == null ? null : numVal(deliveryRaw),
      );
    } catch (_) {
      return null;
    }
  }

  static PosSellVietQrParsed? parseVietQr(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return null;
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) return null;
      final vq = root['vietQr'] ?? root['VietQr'] ?? root['VietQR'];
      if (vq is! Map) return null;
      final m = Map<String, dynamic>.from(vq);
      bool flag(dynamic v) =>
          v == true || v == 1 || '$v'.toLowerCase() == 'true';
      final showRaw = m['showAtPayment'] ??
          m['ShowAtPayment'] ??
          m['showVietQrAtPayment'] ??
          m['ShowVietQrAtPayment'];
      final bankRaw = m['bankAccountId'] ??
          m['BankAccountId'] ??
          m['vietQrBankAccountId'] ??
          m['VietQrBankAccountId'];
      final bank = bankRaw == null ? null : '$bankRaw'.trim();
      final overlayRaw = m['showOverlay'] ?? m['ShowOverlay'];
      return (
        showAtPayment: showRaw == null ? true : flag(showRaw),
        bankAccountId: (bank == null || bank.isEmpty) ? null : bank,
        showOverlay: overlayRaw == null ? null : flag(overlayRaw),
      );
    } catch (_) {
      return null;
    }
  }

  /// Đọc bản MỚI NHẤT trên máy chủ rồi chỉ ghi các nhóm của máy này. Trả null khi lưu được, ngược lại là lý do lỗi.
  Future<String?> persistSellTax(
    ApiService api, {
    bool includeReceiptStore = false,
    Set<PosSellStoreSection>? sections,
  }) async {
    final helper = PosSellSettingsHelper(api);
    try {
      final loaded = await helper.load();
      if (loaded.settings == null) return loaded.error ?? 'Không tải được thiết lập';
      final res = await helper.save(
        loaded.settings!.copyWith(
          extraJson: mergeSellTax(
            loaded.settings!.extraJson,
            includeReceiptStore: includeReceiptStore,
            sections: sections,
          ),
        ),
        applyDefaults: false,
      );
      if (res.settings == null) return res.error ?? 'Không lưu được';
      _peekedExtraJson = res.settings!.extraJson;
      _peekedFromServer = true;
      _peekedAt = DateTime.now();
      return null;
    } catch (_) {
      return 'Không lưu được';
    }
  }

  String mergeSellTax(
    String? existing, {
    bool includeReceiptStore = false,
    Set<PosSellStoreSection>? sections,
  }) {
    bool has(PosSellStoreSection s) => sections == null || sections.contains(s);
    Map<String, dynamic> root = {};
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existing);
        if (decoded is Map) root = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    if (has(PosSellStoreSection.sellTax)) {
      root['sellTax'] = {
        'mode': taxMode.key,
        'vatRate': defaultVatRate,
      };
    }
    if (has(PosSellStoreSection.fees)) {
      root['fees'] = {
        'enableSurcharge': enableSurcharge,
        'enableDeliveryFee': enableDeliveryFee,
        'surchargeLabel': surchargeLabel.trim(),
        'surchargeIsPercent': surchargeIsPercent,
        'surchargeDefault': surchargeDefault,
        'deliveryFeeDefault': deliveryFeeDefault,
      };
    }
    if (includeReceiptStore && has(PosSellStoreSection.receiptStore)) {
      root['receiptStore'] = {
        'name': storeName.trim(),
        'address': address.trim(),
        'phone': phone.trim(),
      };
    }
    // Khóa gốc riêng (không nằm trong «vietQr»): bản app cũ ghi đè cả nhóm vietQr sẽ không xóa mất mã tĩnh.
    if (sections != null && sections.contains(PosSellStoreSection.staticQr)) {
      root['staticQr'] = {'payload': staticQrPayload.trim()};
    }
    if (has(PosSellStoreSection.vietQr)) {
      root['vietQr'] = {
        'showAtPayment': showVietQrAtPayment,
        'showOverlay': showPaymentQrOverlay,
        'bankAccountId': (vietQrBankAccountId ?? '').trim(),
      };
    }
    invalidateServerCache();
    return jsonEncode(root);
  }
}
