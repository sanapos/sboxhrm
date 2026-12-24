import 'dart:math';
import 'dart:convert';

/// Trạng thái đẩy sang màn hình phụ (khách).
enum CustomerDisplayMode {
  idle,
  active,
}

class CustomerDisplayLine {
  const CustomerDisplayLine({
    required this.name,
    required this.qty,
    required this.unitPrice,
    required this.lineTotal,
    this.unitLabel,
    this.imageUrl,
    this.note,
    this.listUnitPrice,
  });

  final String name;
  final double qty;
  /// Đơn giá khách trả (đã trừ khuyến mãi / chiết khấu dòng, gồm topping).
  final double unitPrice;
  final double lineTotal;
  final String? unitLabel;
  final String? imageUrl;
  final String? note;
  /// Đơn giá gốc khi dòng có giảm — màn khách gạch ngang.
  final double? listUnitPrice;

  bool get hasLineDiscount => listUnitPrice != null && listUnitPrice! > unitPrice + 0.5;

  Map<String, dynamic> toJson() => {
        'name': name,
        'qty': qty,
        'unitPrice': unitPrice,
        'lineTotal': lineTotal,
        if (unitLabel != null) 'unitLabel': unitLabel,
        if (imageUrl != null) 'imageUrl': imageUrl,
        if (note != null) 'note': note,
        if (listUnitPrice != null) 'listUnitPrice': listUnitPrice,
      };

  factory CustomerDisplayLine.fromJson(Map<String, dynamic> j) =>
      CustomerDisplayLine(
        name: (j['name'] ?? '').toString(),
        qty: (j['qty'] as num?)?.toDouble() ?? 0,
        unitPrice: (j['unitPrice'] as num?)?.toDouble() ?? 0,
        lineTotal: (j['lineTotal'] as num?)?.toDouble() ?? 0,
        unitLabel: j['unitLabel']?.toString(),
        imageUrl: j['imageUrl']?.toString(),
        note: j['note']?.toString(),
        listUnitPrice: (j['listUnitPrice'] as num?)?.toDouble(),
      );
}

/// Một khoản thanh toán hiện cho khách («Tiền mặt 150.000», «Chuyển khoản 200.000»).
class CustomerDisplayPayment {
  const CustomerDisplayPayment({required this.label, required this.amount});

  final String label;
  final double amount;

  Map<String, dynamic> toJson() => {'label': label, 'amount': amount};

  factory CustomerDisplayPayment.fromJson(Map<String, dynamic> j) => CustomerDisplayPayment(
        label: (j['label'] ?? '').toString(),
        amount: (j['amount'] as num?)?.toDouble() ?? 0,
      );
}

/// Giai đoạn màn khách — máy thu ngân quyết định, màn khách chỉ vẽ.
enum CustomerDisplayPhase {
  /// Chờ khách: trình chiếu.
  idle,
  /// Vừa mở bàn, chưa có món.
  table,
  /// Đang gọi món / bán.
  order,
  /// Đang thanh toán (không có mã QR): cần trả, khách đưa, tiền thối.
  checkout,
  /// Có mã QR chuyển khoản.
  qr,
  /// Đã thanh toán xong (giữ vài giây) → lời cảm ơn.
  paid,
  /// Ngân hàng báo chuyển thiếu.
  underpaid,
}

extension CustomerDisplayPhaseX on CustomerDisplayPhase {
  static CustomerDisplayPhase? tryParse(String? raw) {
    final s = (raw ?? '').trim().toLowerCase();
    for (final p in CustomerDisplayPhase.values) {
      if (p.name == s) return p;
    }
    return null;
  }
}

class CustomerDisplayPromoItem {
  const CustomerDisplayPromoItem({
    required this.title,
    this.imageUrl,
    this.videoUrl,
    this.subtitle,
    this.price,
  });

  final String title;
  final String? imageUrl;
  final String? videoUrl;
  final String? subtitle;
  final double? price;

  Map<String, dynamic> toJson() => {
        'title': title,
        if (imageUrl != null) 'imageUrl': imageUrl,
        if (videoUrl != null) 'videoUrl': videoUrl,
        if (subtitle != null) 'subtitle': subtitle,
        if (price != null) 'price': price,
      };

  factory CustomerDisplayPromoItem.fromJson(Map<String, dynamic> j) =>
      CustomerDisplayPromoItem(
        title: (j['title'] ?? '').toString(),
        imageUrl: j['imageUrl']?.toString(),
        videoUrl: j['videoUrl']?.toString(),
        subtitle: j['subtitle']?.toString(),
        price: (j['price'] as num?)?.toDouble(),
      );
}

/// Loại đầu ra màn phụ (thiết lập POS).
enum CustomerDisplayTarget {
  /// Sunmi T1 7″ — Presentation native (ảnh/chữ + VietQR), không FlutterEngine #2.
  t1Native,
  /// Android DisplayManager + Flutter UI đầy đủ (media/video) — nặng trên T1.
  androidFlutter,
  /// Cửa sổ trình duyệt / TV khác qua link viewerCode.
  window,
}

extension CustomerDisplayTargetX on CustomerDisplayTarget {
  String get wire => name;

  String get labelVi {
    switch (this) {
      case CustomerDisplayTarget.t1Native:
        return 'Màn phụ gọn (máy Android 6: Sunmi T1, D1)';
      case CustomerDisplayTarget.androidFlutter:
        return 'Màn phụ đầy đủ (ảnh, video)';
      case CustomerDisplayTarget.window:
        return 'Chỉ mở bằng link trên TV / máy khác';
    }
  }

  String get hintVi {
    switch (this) {
      case CustomerDisplayTarget.t1Native:
        return 'Máy Android 6 vẽ màn khách dạng ảnh (nhẹ, không video). Máy Android 7 trở lên luôn dùng màn đầy đủ';
      case CustomerDisplayTarget.androidFlutter:
        return 'Ảnh / video trình chiếu, hóa đơn, mã QR — máy có màn phụ gắn liền (T2, D2, D3…)';
      case CustomerDisplayTarget.window:
        return 'Không mở màn phụ gắn trên máy — mở link trên TV / máy khác';
    }
  }

  static CustomerDisplayTarget parse(String? raw) {
    final s = (raw ?? '').trim().toLowerCase();
    if (s == 't1native' || s == 't1' || s == 'sunmi_t1' || s == 'native') {
      return CustomerDisplayTarget.t1Native;
    }
    if (s == 'window' || s == 'web' || s == 'browser') {
      return CustomerDisplayTarget.window;
    }
    if (s == 'androidflutter' || s == 'android' || s == 'flutter') {
      return CustomerDisplayTarget.androidFlutter;
    }
    return CustomerDisplayTarget.t1Native;
  }
}

class CustomerDisplayState {
  const CustomerDisplayState({
    this.mode = CustomerDisplayMode.idle,
    this.tableLabel,
    this.areaName,
    this.orderNo,
    this.guestCount = 0,
    this.lines = const [],
    this.subtotal = 0,
    this.discount = 0,
    this.total = 0,
    this.promoItems = const [],
    this.storeName,
    this.idleSeconds = 8,
    this.videoSound = false,
    this.updatedAtMs = 0,
    this.paymentQrUrl,
    this.paymentStatus,
    this.paymentConfirmedMessage,
    this.phaseRaw,
    this.lineDiscount = 0,
    this.vatAmount = 0,
    this.feeAmount = 0,
    this.depositAmount = 0,
    this.dueAmount,
    this.qrAmount,
    this.qrPayload,
    this.qrProvider,
    this.qrReceived = false,
    this.bankName,
    this.accountName,
    this.accountNo,
    this.transferNote,
    this.payments = const [],
    this.changeAmount = 0,
    this.receivedAmount,
    this.holdSeconds = 0,
    this.logoUrl,
    this.deviceId,
  });

  final CustomerDisplayMode mode;
  final String? tableLabel;
  final String? areaName;
  final String? orderNo;
  final int guestCount;
  final List<CustomerDisplayLine> lines;
  final double subtotal;
  final double discount;
  final double total;
  final List<CustomerDisplayPromoItem> promoItems;
  final String? storeName;
  /// Đồng bộ từ POS — engine phụ không có sell-settings.
  final int idleSeconds;
  /// Video trình chiếu có tiếng (đồng bộ từ thiết lập POS — máy xem từ xa không có sell-settings).
  final bool videoSound;
  final int updatedAtMs;
  /// URL ảnh VietQR (img.vietqr.io…) — T1 native tải bitmap.
  final String? paymentQrUrl;

  /// waiting | confirmed — Tingee xác nhận CK.
  final String? paymentStatus;

  final String? paymentConfirmedMessage;

  /// Giai đoạn (bản mới). Null = máy thu ngân bản cũ → suy từ mode / QR / paymentStatus.
  final String? phaseRaw;

  /// Khuyến mãi + chiết khấu từng dòng (tạm tính − giảm dòng − giảm đơn + VAT + phí = tổng).
  final double lineDiscount;
  final double vatAmount;
  /// Phụ phí + phí giao.
  final double feeAmount;
  /// Tiền cọc đã thu trước (trừ vào số phải trả).
  final double depositAmount;
  /// Số khách còn phải trả ở bước thanh toán (null = total).
  final double? dueAmount;

  /// Số tiền mã QR đòi (một phần khi trả nhiều lần).
  final double? qrAmount;
  /// Chuỗi VietQR (EMV) — màn khách tự vẽ, không tải ảnh.
  final String? qrPayload;
  /// tingee | momo | bank — tingee / momo tự báo khi tiền về.
  final String? qrProvider;
  /// Tiền đã về, chờ thu ngân hoàn tất.
  final bool qrReceived;
  final String? bankName;
  final String? accountName;
  final String? accountNo;
  final String? transferNote;

  final List<CustomerDisplayPayment> payments;
  final double changeAmount;
  /// Chuyển thiếu: số đã nhận.
  final double? receivedAmount;
  /// paid: số giây máy thu ngân giữ màn này.
  final int holdSeconds;
  final String? logoUrl;
  /// Máy thu ngân gửi (mã xem theo máy).
  final String? deviceId;

  CustomerDisplayPhase get phase {
    final p = CustomerDisplayPhaseX.tryParse(phaseRaw);
    if (p != null) return p;
    // Máy thu ngân bản cũ.
    if ((paymentStatus ?? '').toLowerCase() == 'confirmed') return CustomerDisplayPhase.paid;
    if ((paymentQrUrl ?? '').isNotEmpty) return CustomerDisplayPhase.qr;
    if (mode != CustomerDisplayMode.active) return CustomerDisplayPhase.idle;
    if (lines.isEmpty) {
      return (tableLabel ?? '').isNotEmpty ? CustomerDisplayPhase.table : CustomerDisplayPhase.idle;
    }
    return CustomerDisplayPhase.order;
  }

  int get itemCount => lines.fold<double>(0, (a, l) => a + l.qty).round();

  bool get isActive =>
      mode == CustomerDisplayMode.active &&
      ((tableLabel ?? '').isNotEmpty || lines.isNotEmpty);

  CustomerDisplayState copyWith({
    CustomerDisplayMode? mode,
    String? tableLabel,
    String? areaName,
    String? orderNo,
    int? guestCount,
    List<CustomerDisplayLine>? lines,
    double? subtotal,
    double? discount,
    double? total,
    List<CustomerDisplayPromoItem>? promoItems,
    String? storeName,
    int? idleSeconds,
    bool? videoSound,
    int? updatedAtMs,
    String? paymentQrUrl,
    String? paymentStatus,
    String? paymentConfirmedMessage,
    bool clearTable = false,
    bool clearPaymentQr = false,
    bool clearPaymentStatus = false,
    String? phaseRaw,
    String? deviceId,
    double? qrAmount,
    String? qrPayload,
    String? qrProvider,
    bool? qrReceived,
    String? bankName,
    String? accountName,
    String? accountNo,
    String? transferNote,
    List<CustomerDisplayPayment>? payments,
    double? receivedAmount,
    String? logoUrl,
  }) {
    return CustomerDisplayState(
      phaseRaw: phaseRaw ?? this.phaseRaw,
      lineDiscount: lineDiscount,
      vatAmount: vatAmount,
      feeAmount: feeAmount,
      depositAmount: depositAmount,
      dueAmount: dueAmount,
      qrAmount: clearPaymentQr ? null : (qrAmount ?? this.qrAmount),
      qrPayload: clearPaymentQr ? null : (qrPayload ?? this.qrPayload),
      qrProvider: qrProvider ?? this.qrProvider,
      qrReceived: qrReceived ?? this.qrReceived,
      bankName: bankName ?? this.bankName,
      accountName: accountName ?? this.accountName,
      accountNo: accountNo ?? this.accountNo,
      transferNote: transferNote ?? this.transferNote,
      payments: payments ?? this.payments,
      changeAmount: changeAmount,
      receivedAmount: receivedAmount ?? this.receivedAmount,
      holdSeconds: holdSeconds,
      logoUrl: logoUrl ?? this.logoUrl,
      deviceId: deviceId ?? this.deviceId,
      mode: mode ?? this.mode,
      tableLabel: clearTable ? null : (tableLabel ?? this.tableLabel),
      areaName: clearTable ? null : (areaName ?? this.areaName),
      orderNo: clearTable ? null : (orderNo ?? this.orderNo),
      guestCount: guestCount ?? this.guestCount,
      lines: lines ?? this.lines,
      subtotal: subtotal ?? this.subtotal,
      discount: discount ?? this.discount,
      total: total ?? this.total,
      promoItems: promoItems ?? this.promoItems,
      storeName: storeName ?? this.storeName,
      idleSeconds: idleSeconds ?? this.idleSeconds,
      videoSound: videoSound ?? this.videoSound,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      paymentQrUrl:
          clearPaymentQr ? null : (paymentQrUrl ?? this.paymentQrUrl),
      paymentStatus: clearPaymentStatus
          ? null
          : (paymentStatus ?? this.paymentStatus),
      paymentConfirmedMessage: clearPaymentStatus
          ? null
          : (paymentConfirmedMessage ?? this.paymentConfirmedMessage),
    );
  }

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        'tableLabel': tableLabel,
        'areaName': areaName,
        'orderNo': orderNo,
        'guestCount': guestCount,
        'lines': lines.map((e) => e.toJson()).toList(),
        'subtotal': subtotal,
        'discount': discount,
        'total': total,
        'promoItems': promoItems.map((e) => e.toJson()).toList(),
        'storeName': storeName,
        'idleSeconds': idleSeconds,
        if (videoSound) 'videoSound': true,
        'updatedAtMs': updatedAtMs,
        if (paymentQrUrl != null && paymentQrUrl!.isNotEmpty)
          'paymentQrUrl': paymentQrUrl,
        if (paymentStatus != null && paymentStatus!.isNotEmpty)
          'paymentStatus': paymentStatus,
        if (paymentConfirmedMessage != null &&
            paymentConfirmedMessage!.isNotEmpty)
          'paymentConfirmedMessage': paymentConfirmedMessage,
        if (phaseRaw != null) 'phase': phaseRaw,
        if (lineDiscount > 0) 'lineDiscount': lineDiscount,
        if (vatAmount > 0) 'vatAmount': vatAmount,
        if (feeAmount != 0) 'feeAmount': feeAmount,
        if (depositAmount > 0) 'depositAmount': depositAmount,
        if (dueAmount != null) 'dueAmount': dueAmount,
        if (qrAmount != null) 'qrAmount': qrAmount,
        if ((qrPayload ?? '').isNotEmpty) 'qrPayload': qrPayload,
        if ((qrProvider ?? '').isNotEmpty) 'qrProvider': qrProvider,
        if (qrReceived) 'qrReceived': true,
        if ((bankName ?? '').isNotEmpty) 'bankName': bankName,
        if ((accountName ?? '').isNotEmpty) 'accountName': accountName,
        if ((accountNo ?? '').isNotEmpty) 'accountNo': accountNo,
        if ((transferNote ?? '').isNotEmpty) 'transferNote': transferNote,
        if (payments.isNotEmpty) 'payments': payments.map((e) => e.toJson()).toList(),
        if (changeAmount > 0) 'changeAmount': changeAmount,
        if (receivedAmount != null) 'receivedAmount': receivedAmount,
        if (holdSeconds > 0) 'holdSeconds': holdSeconds,
        if ((logoUrl ?? '').isNotEmpty) 'logoUrl': logoUrl,
        if ((deviceId ?? '').isNotEmpty) 'deviceId': deviceId,
      };

  factory CustomerDisplayState.fromJson(Map<String, dynamic> j) {
    final modeRaw = (j['mode'] ?? 'idle').toString();
    final mode = modeRaw == 'active'
        ? CustomerDisplayMode.active
        : CustomerDisplayMode.idle;
    final qr = (j['paymentQrUrl'] ?? j['PaymentQrUrl'] ?? '').toString().trim();
    final paySt =
        (j['paymentStatus'] ?? j['PaymentStatus'] ?? '').toString().trim();
    final payMsg = (j['paymentConfirmedMessage'] ??
            j['PaymentConfirmedMessage'] ??
            '')
        .toString()
        .trim();
    return CustomerDisplayState(
      mode: mode,
      tableLabel: j['tableLabel']?.toString(),
      areaName: j['areaName']?.toString(),
      orderNo: j['orderNo']?.toString(),
      guestCount: (j['guestCount'] as num?)?.toInt() ?? 0,
      lines: ((j['lines'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => CustomerDisplayLine.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      subtotal: (j['subtotal'] as num?)?.toDouble() ?? 0,
      discount: (j['discount'] as num?)?.toDouble() ?? 0,
      total: (j['total'] as num?)?.toDouble() ?? 0,
      promoItems: ((j['promoItems'] as List?) ?? [])
          .whereType<Map>()
          .map((e) =>
              CustomerDisplayPromoItem.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      storeName: j['storeName']?.toString(),
      idleSeconds: (j['idleSeconds'] as num?)?.toInt().clamp(3, 60) ?? 8,
      videoSound: j['videoSound'] == true,
      updatedAtMs: (j['updatedAtMs'] as num?)?.toInt() ?? 0,
      paymentQrUrl: qr.isEmpty ? null : qr,
      paymentStatus: paySt.isEmpty ? null : paySt,
      paymentConfirmedMessage: payMsg.isEmpty ? null : payMsg,
      phaseRaw: j['phase']?.toString(),
      lineDiscount: (j['lineDiscount'] as num?)?.toDouble() ?? 0,
      vatAmount: (j['vatAmount'] as num?)?.toDouble() ?? 0,
      feeAmount: (j['feeAmount'] as num?)?.toDouble() ?? 0,
      depositAmount: (j['depositAmount'] as num?)?.toDouble() ?? 0,
      dueAmount: (j['dueAmount'] as num?)?.toDouble(),
      qrAmount: (j['qrAmount'] as num?)?.toDouble(),
      qrPayload: _str(j['qrPayload']),
      qrProvider: _str(j['qrProvider']),
      qrReceived: j['qrReceived'] == true,
      bankName: _str(j['bankName']),
      accountName: _str(j['accountName']),
      accountNo: _str(j['accountNo']),
      transferNote: _str(j['transferNote']),
      payments: ((j['payments'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => CustomerDisplayPayment.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      changeAmount: (j['changeAmount'] as num?)?.toDouble() ?? 0,
      receivedAmount: (j['receivedAmount'] as num?)?.toDouble(),
      holdSeconds: (j['holdSeconds'] as num?)?.toInt() ?? 0,
      logoUrl: _str(j['logoUrl']),
      deviceId: _str(j['deviceId']),
    );
  }

  static String? _str(Object? v) {
    final s = (v ?? '').toString().trim();
    return s.isEmpty ? null : s;
  }

  String encode() => jsonEncode(toJson());

  static CustomerDisplayState? tryDecode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final j = jsonDecode(raw);
      if (j is Map) {
        return CustomerDisplayState.fromJson(Map<String, dynamic>.from(j));
      }
    } catch (_) {}
    return null;
  }

  static const idle = CustomerDisplayState();
}

/// Cấu hình trong sell-settings.extraJson → customerDisplay.
class CustomerDisplayConfig {
  const CustomerDisplayConfig({
    this.enabled = false,
    this.idleSeconds = 8,
    this.videoSound = false,
    this.useProductImages = true,
    this.productIds = const [],
    this.promoVideoUrls = const [],
    this.promoImageUrls = const [],
    this.autoOpenOnPos = false,
    this.viewerCode = '',
    this.target = CustomerDisplayTarget.t1Native,
    this.logoUrl = '',
    this.paidHoldSeconds = 8,
    this.configured = false,
  });

  final bool enabled;

  /// Cửa hàng đã lưu thiết lập màn hình phụ (có mục `customerDisplay` trong extraJson).
  final bool configured;
  /// Logo cửa hàng trên màn khách (path stores/... hoặc URL). Trống → tên cửa hàng.
  final String logoUrl;
  /// Số giây giữ màn «Thanh toán thành công» + lời cảm ơn trước khi về trình chiếu.
  final int paidHoldSeconds;
  final int idleSeconds;
  /// Bật tiếng video trình chiếu (mặc định tắt — trình duyệt chặn tự phát có tiếng).
  final bool videoSound;
  final bool useProductImages;
  /// Mã các sản phẩm được chiếu, theo thứ tự chọn. Trống = chiếu chung các món đầu thực đơn.
  final List<String> productIds;
  static const maxProducts = 24;

  static final _guid = RegExp(r'^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');

  /// Thiết lập bán hàng của cả cửa hàng chỉ chứa 4.000 ký tự → nén mỗi mã 36 ký tự còn 22.
  static String packProductIds(List<String> ids) => [
        for (final id in ids.map((e) => e.trim().toLowerCase()).where(_guid.hasMatch).toSet().take(maxProducts))
          base64Url.encode([
            for (var hex = id.replaceAll('-', ''), i = 0; i < 32; i += 2)
              int.parse(hex.substring(i, i + 2), radix: 16),
          ]).substring(0, 22),
      ].join(',');

  static List<String> unpackProductIds(Object? raw) {
    if (raw is! String) return const [];
    final out = <String>[];
    for (final s in raw.split(',')) {
      if (s.length != 22) continue;
      try {
        final h = base64Url.decode('$s==').map((b) => b.toRadixString(16).padLeft(2, '0')).join();
        out.add('${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}');
      } catch (_) {}
    }
    return out;
  }
  final List<String> promoVideoUrls;
  /// Ảnh trình chiếu riêng (path stores/... hoặc URL http).
  final List<String> promoImageUrls;
  final bool autoOpenOnPos;
  /// Mã mở link màn phụ trên máy khác: /customer-display?v=CODE
  final String viewerCode;
  /// T1 native | Android Flutter | Window/browser.
  final CustomerDisplayTarget target;

  /// Mã ngẫu nhiên an toàn (link xem không cần đăng nhập — không được đoán từ thời gian tạo).
  static String newViewerCode() {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rnd = Random.secure();
    return List.generate(10, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  factory CustomerDisplayConfig.fromExtraJson(String? extraJson) {
    // Không tự sinh mã mới ở đây — tránh lệch mã giữa máy thu ngân / link copy.
    // CustomerDisplaySync / màn cài đặt sẽ gán + persist mã ổn định.
    if (extraJson == null || extraJson.trim().isEmpty) {
      return const CustomerDisplayConfig();
    }
    try {
      final root = jsonDecode(extraJson);
      if (root is! Map) {
        return const CustomerDisplayConfig();
      }
      final cd = root['customerDisplay'] ?? root['CustomerDisplay'];
      if (cd is! Map) {
        return const CustomerDisplayConfig();
      }
      final m = Map<String, dynamic>.from(cd);
      final videos = (m['promoVideoUrls'] as List?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];
      final images = (m['promoImageUrls'] as List?)
              ?.map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList() ??
          const <String>[];
      final code = (m['viewerCode'] ?? m['ViewerCode'] ?? '').toString().trim();
      final targetRaw =
          (m['target'] ?? m['Target'] ?? m['displayTarget'] ?? '').toString();
      return CustomerDisplayConfig(
        enabled: m['enabled'] == true,
        idleSeconds: (m['idleSeconds'] as num?)?.toInt().clamp(3, 60) ?? 8,
        videoSound: m['videoSound'] == true,
        useProductImages: m['useProductImages'] != false,
        productIds: unpackProductIds(m['productIds']),
        promoVideoUrls: videos,
        promoImageUrls: images,
        autoOpenOnPos: m['autoOpenOnPos'] == true,
        viewerCode: code.length >= 4 ? code : '',
        target: CustomerDisplayTargetX.parse(targetRaw),
        logoUrl: (m['logoUrl'] ?? '').toString().trim(),
        paidHoldSeconds: (m['paidHoldSeconds'] as num?)?.toInt().clamp(3, 30) ?? 8,
        configured: true,
      );
    } catch (_) {
      return const CustomerDisplayConfig();
    }
  }

  String mergeIntoExtraJson(String? existing) {
    Map<String, dynamic> root = {};
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existing);
        if (decoded is Map) root = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    final code = viewerCode.trim().length >= 4 ? viewerCode.trim() : newViewerCode();
    final old = root['customerDisplay'];
    root['customerDisplay'] = {
      // Giữ mục do bản app mới hơn lưu.
      if (old is Map) ...Map<String, dynamic>.from(old),
      'enabled': enabled,
      'idleSeconds': idleSeconds,
      'videoSound': videoSound,
      'useProductImages': useProductImages,
      'productIds': packProductIds(productIds),
      'promoVideoUrls': promoVideoUrls,
      'promoImageUrls': promoImageUrls,
      'autoOpenOnPos': autoOpenOnPos,
      'viewerCode': code,
      'target': target.wire,
      'logoUrl': logoUrl,
      'paidHoldSeconds': paidHoldSeconds,
    };
    return jsonEncode(root);
  }

  CustomerDisplayConfig copyWith({
    bool? enabled,
    int? idleSeconds,
    bool? videoSound,
    bool? useProductImages,
    List<String>? productIds,
    List<String>? promoVideoUrls,
    List<String>? promoImageUrls,
    bool? autoOpenOnPos,
    String? viewerCode,
    CustomerDisplayTarget? target,
    String? logoUrl,
    int? paidHoldSeconds,
    bool? configured,
  }) {
    return CustomerDisplayConfig(
      configured: configured ?? this.configured,
      logoUrl: logoUrl ?? this.logoUrl,
      paidHoldSeconds: paidHoldSeconds ?? this.paidHoldSeconds,
      enabled: enabled ?? this.enabled,
      idleSeconds: idleSeconds ?? this.idleSeconds,
      videoSound: videoSound ?? this.videoSound,
      useProductImages: useProductImages ?? this.useProductImages,
      productIds: productIds ?? this.productIds,
      promoVideoUrls: promoVideoUrls ?? this.promoVideoUrls,
      promoImageUrls: promoImageUrls ?? this.promoImageUrls,
      autoOpenOnPos: autoOpenOnPos ?? this.autoOpenOnPos,
      viewerCode: viewerCode ?? this.viewerCode,
      target: target ?? this.target,
    );
  }

  /// Chuẩn hoá link Drive/Dropbox → URL file trực tiếp (không YouTube).
  static String normalizeExternalMediaUrl(String raw) {
    final u = raw.trim();
    if (u.isEmpty) return u;
    // Google Drive: /file/d/FILE_ID/...
    final driveFile = RegExp(r'drive\.google\.com/file/d/([a-zA-Z0-9_-]+)')
        .firstMatch(u);
    if (driveFile != null) {
      final id = driveFile.group(1)!;
      return 'https://drive.google.com/uc?export=download&confirm=t&id=$id';
    }
    // Google Drive: open?id= / uc?id=
    if (u.contains('drive.google.com')) {
      final idMatch = RegExp(r'[?&]id=([a-zA-Z0-9_-]+)').firstMatch(u);
      if (idMatch != null) {
        final id = idMatch.group(1)!;
        return 'https://drive.google.com/uc?export=download&confirm=t&id=$id';
      }
    }
    // Dropbox share → direct
    if (u.contains('dropbox.com')) {
      return u
          .replaceAll('?dl=0', '?dl=1')
          .replaceAll('&dl=0', '&dl=1')
          .replaceFirst('www.dropbox.com', 'dl.dropboxusercontent.com');
    }
    return u;
  }
}
