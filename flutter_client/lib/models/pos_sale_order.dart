import 'dart:convert';

import '../utils/api_datetime.dart';
import '../utils/pos_doc_status.dart';
import '../utils/pos_payment_label.dart';
import 'pos_product.dart' show parsePosStringList;

class PosSaleLineTopping {
  final String id;
  final String name;
  final double price;
  final int qty;

  const PosSaleLineTopping({
    required this.id,
    required this.name,
    required this.price,
    this.qty = 1,
  });

  factory PosSaleLineTopping.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? json['Id'] ?? '').toString();
    final name = (json['name'] ?? json['Name'] ?? '').toString();
    final priceRaw = json['price'] ?? json['Price'];
    final price = priceRaw is num
        ? priceRaw.toDouble()
        : double.tryParse('$priceRaw') ?? 0;
    final qtyRaw = json['qty'] ?? json['Qty'] ?? json['quantity'];
    final qty = qtyRaw is num
        ? qtyRaw.toInt()
        : int.tryParse('$qtyRaw') ?? 1;
    return PosSaleLineTopping(
      id: id.isEmpty ? name : id,
      name: name.isEmpty ? id : name,
      price: price,
      qty: qty < 1 ? 1 : qty,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'price': price,
        'qty': qty < 1 ? 1 : qty,
      };
}

List<PosSaleLineTopping> parsePosSaleLineToppings(dynamic raw) {
  if (raw == null) return const [];
  dynamic decoded = raw;
  if (raw is String) {
    if (raw.trim().isEmpty) return const [];
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const [];
    }
  }
  if (decoded is! List) return const [];
  final out = <PosSaleLineTopping>[];
  for (final e in decoded) {
    if (e is! Map) continue;
    final t = PosSaleLineTopping.fromJson(Map<String, dynamic>.from(e));
    if (t.id.isEmpty && t.name.isEmpty) continue;
    out.add(t);
  }
  return out;
}

class PosSaleOrderLine {
  final String? id;
  final String productId;
  final String? variantId;
  final String productName;
  /// Mã hàng (server trả ở chi tiết đơn) — cột «Mã hàng» mẫu A4/A5.
  final String? productCode;
  final String? unitName;
  final double qty;
  final double unitPrice;
  final double discountAmount;
  /// Dòng giảm theo % thành tiền trước giảm; 0 hoặc trống = số tiền cố định.
  final double? discountPercent;
  final double lineTotal;
  final String? lineNote;
  final double returnedQty;
  final List<String> serialNumbers;
  final int? durationMinutes;
  final int? billableMinutes;
  final DateTime? serviceStartedAt;
  final DateTime? serviceEndedAt;
  /// Đếm giờ riêng từng dòng: đang tạm dừng từ / tổng phút đã dừng.
  final DateTime? servicePausedAt;
  final int servicePauseMinutes;
  final double kitchenSentQty;
  final DateTime? kitchenSentAt;
  /// Phiên order (lượt báo chế biến) của dòng; 0 = chưa báo / dòng cũ chưa có số phiên.
  final int kitchenRound;
  /// Topping + ghi chú lúc báo bếp gần nhất — xem [posKitchenChangeLines].
  final String? kitchenSentContent;
  /// Số lượng bếp đã xong (KDS bump) và trạng thái bếp: none | queued | cooking | ready | done.
  final double kitchenDoneQty;
  final String? kitchenPrepStatus;
  final List<PosSaleLineTopping> toppings;

  /// NV làm / NV hoa hồng của dòng (dòng 1 người) — server lưu theo đơn tạm.
  final String? assignedEmployeeId;

  /// Combo nhiều bước: mỗi bước một NV (JSON `[{componentProductId, assignedEmployeeId, assignedEmployeeName}]`).
  final String? staffAssignmentsJson;

  /// Bảo hành của dòng (từ phiếu đăng ký bảo hành lúc bán) — in «BH 12 tháng — đến dd/MM/yyyy».
  final int? warrantyMonths;
  final DateTime? warrantyExpiry;

  PosSaleOrderLine({
    this.id,
    required this.productId,
    this.variantId,
    required this.productName,
    this.productCode,
    this.unitName,
    this.qty = 1,
    this.unitPrice = 0,
    this.discountAmount = 0,
    this.discountPercent,
    this.lineTotal = 0,
    this.lineNote,
    this.returnedQty = 0,
    this.serialNumbers = const [],
    this.durationMinutes,
    this.billableMinutes,
    this.serviceStartedAt,
    this.serviceEndedAt,
    this.servicePausedAt,
    this.servicePauseMinutes = 0,
    this.kitchenSentQty = 0,
    this.kitchenSentAt,
    this.kitchenRound = 0,
    this.kitchenSentContent,
    this.kitchenDoneQty = 0,
    this.kitchenPrepStatus,
    this.toppings = const [],
    this.assignedEmployeeId,
    this.staffAssignmentsJson,
    this.warrantyMonths,
    this.warrantyExpiry,
  });

  factory PosSaleOrderLine.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    int? i(dynamic v) => v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));
    return PosSaleOrderLine(
      id: (json['id'] ?? json['Id'] ?? json['lineId'] ?? json['LineId'])
          ?.toString(),
      productId: (json['productId'] ?? json['ProductId']).toString(),
      variantId: (json['variantId'] ?? json['VariantId'])?.toString(),
      productName: (json['productName'] ?? json['ProductName'] ?? '').toString(),
      productCode: (json['productCode'] ?? json['ProductCode'])?.toString(),
      unitName: json['unitName'] ?? json['UnitName'] as String?,
      qty: n(json['qty'] ?? json['Qty']),
      unitPrice: n(json['unitPrice'] ?? json['UnitPrice']),
      discountAmount: n(json['discountAmount'] ?? json['DiscountAmount']),
      discountPercent: ((json['discountPercent'] ?? json['DiscountPercent']) as num?)?.toDouble(),
      lineTotal: n(json['lineTotal'] ?? json['LineTotal']),
      lineNote: json['lineNote'] ?? json['LineNote'] as String?,
      returnedQty: n(json['returnedQty'] ?? json['ReturnedQty']),
      serialNumbers: json['serialNumbers'] != null || json['SerialNumbers'] != null
          ? parsePosStringList(json['serialNumbers'] ?? json['SerialNumbers'])
          : const [],
      durationMinutes: i(json['durationMinutes'] ?? json['DurationMinutes']),
      billableMinutes: i(json['billableMinutes'] ?? json['BillableMinutes']),
      serviceStartedAt:
          parseApiDateTime(json['serviceStartedAt'] ?? json['ServiceStartedAt']),
      serviceEndedAt:
          parseApiDateTime(json['serviceEndedAt'] ?? json['ServiceEndedAt']),
      servicePausedAt:
          parseApiDateTime(json['servicePausedAt'] ?? json['ServicePausedAt']),
      servicePauseMinutes: i(json['servicePauseMinutes'] ?? json['ServicePauseMinutes']) ?? 0,
      kitchenSentQty: n(json['kitchenSentQty'] ?? json['KitchenSentQty']),
      kitchenSentAt:
          parseApiDateTime(json['kitchenSentAt'] ?? json['KitchenSentAt']),
      kitchenRound: i(json['kitchenRound'] ?? json['KitchenRound']) ?? 0,
      kitchenSentContent: (json['kitchenSentContent'] ?? json['KitchenSentContent'])?.toString(),
      kitchenDoneQty: n(json['kitchenDoneQty'] ?? json['KitchenDoneQty']),
      kitchenPrepStatus: (json['kitchenPrepStatus'] ?? json['KitchenPrepStatus'])?.toString(),
      toppings: parsePosSaleLineToppings(
          json['toppingsJson'] ?? json['ToppingsJson']),
      assignedEmployeeId:
          (json['assignedEmployeeId'] ?? json['AssignedEmployeeId'])?.toString(),
      staffAssignmentsJson:
          (json['staffAssignmentsJson'] ?? json['StaffAssignmentsJson'])?.toString(),
      warrantyMonths: i(json['warrantyMonths'] ?? json['WarrantyMonths']),
      warrantyExpiry: parseApiDateTime(json['warrantyExpiry'] ?? json['WarrantyExpiry']),
    );
  }

  /// «BH 12 tháng — đến 02/11/2027» (trống nếu không bảo hành).
  String get warrantyLabel {
    final m = warrantyMonths ?? 0;
    if (m <= 0) return '';
    final e = warrantyExpiry?.toLocal();
    if (e == null) return 'BH $m tháng';
    String two(int v) => v.toString().padLeft(2, '0');
    return 'BH $m tháng — đến ${two(e.day)}/${two(e.month)}/${e.year}';
  }

  /// Payload gọn cho Print Agent (Sunmi native) — tránh Agent phải gọi lại API.
  Map<String, dynamic> toPrintAgentJson() => {
        'id': id,
        'productId': productId,
        'variantId': variantId,
        'productName': productName,
        'unitName': unitName,
        'qty': qty,
        'unitPrice': unitPrice,
        'discountAmount': discountAmount,
        'lineTotal': lineTotal,
        'lineNote': lineNote,
        'returnedQty': returnedQty,
        'serialNumbers': serialNumbers,
        'toppingsJson': toppings.map((t) => t.toJson()).toList(),
        if (warrantyMonths != null) 'warrantyMonths': warrantyMonths,
        if (warrantyExpiry != null) 'warrantyExpiry': warrantyExpiry!.toUtc().toIso8601String(),
      };
}

class PosSaleOrder {
  final String id;
  final String orderNo;
  final String status;
  /// `Partial` | `Full` when order has customer returns (status stays Completed).
  final String? returnStatus;
  final double subTotal;
  final double discount;
  /// Giảm giá đơn đặt theo % tiền hàng; 0 hoặc trống = số tiền cố định.
  final double? discountPercent;
  final double total;
  final double vatAmount;
  final double surchargeAmount;
  /// Phụ thu theo %: null = chưa ai đặt phí cho đơn, 0 = số tiền cố định, lớn hơn 0 = % tiền hàng.
  final double? surchargePercent;
  final double deliveryFee;
  final double paidAmount;
  final double balanceDue;
  final double returnedAmount;
  final String paymentMethod;
  final String? customerName;
  final String? customerId;
  final String? customerCode;
  final String? customerPhone;
  final bool isDelivery;
  final String? deliveryAddress;
  final String? deliveryPhone;
  final String? deliveryPartner;
  final String? deliveryProvince;
  final String? deliveryDistrict;
  final String? deliveryWard;
  final String? deliveryStatus;
  final DateTime? deliveryDate;
  final String? deliveryTrackingCode;
  final String? deliveryCarrierOrderId;
  final String? deliveryCarrierCode;
  final String? deliveryLabelUrl;
  final String? note;
  final DateTime? saleDate;
  final String? soldBy;

  /// Họ tên người bán / người tạo (API chi tiết đơn) — [soldBy]/[createdBy] có thể là email.
  final String? soldByName;
  final String? createdByName;

  /// Người bán để hiển thị / in: họ tên nếu API có, không thì [soldBy] rồi [createdBy].
  String? get sellerLabel {
    for (final v in [soldByName, soldBy, createdByName, createdBy]) {
      final t = v?.trim();
      if (t != null && t.isNotEmpty) return t;
    }
    return null;
  }
  final String? soldByEmployeeId;
  final String? salesChannel;

  /// Đơn khách tự đặt qua trang web của quán (giao hàng), không phải gọi món tại bàn.
  bool get isQrOnline => (salesChannel ?? '').trim().toLowerCase() == 'qr online';
  final String? priceListId;
  final String? priceListName;
  final String? voucherCode;
  /// Khuyến mãi tự áp đã lưu trên đơn (để mở lại đơn tạm không cộng trùng tiền giảm).
  final String? promotionsJson;
  final double voucherDiscount;
  final double pointsRedeemed;
  final double pointsDiscount;
  final double pointsEarned;
  /// Thẻ tập / gói buổi cấp từ đơn (chi tiết đơn) — vd «The Tap 1 Thang · hạn 21/03/2027».
  final List<String> sessionGrants;
  final DateTime? createdAt;
  final String? createdBy;
  final int lineCount;
  final List<PosSaleOrderLine> lines;
  final int printCount;
  final int dailyOrderIndex;
  final double dailySalesTotal;
  final String? serviceResourceId;
  final String? resourceSessionId;
  final DateTime? serviceStartedAt;
  final DateTime? serviceEndedAt;
  final String? serviceResourceCode;
  final String? serviceResourceName;
  final String? serviceAreaName;
  final String? splitFromOrderId;
  final int lockVersion;
  final bool isLocked;
  final bool isLockedByMe;
  final String? lockedByDisplayName;
  final String? lockedByDeviceId;
  final String? lockedByDeviceName;
  final DateTime? lockExpiresAt;
  final String? eInvoiceStatus;
  final String? eInvoiceProvider;
  final String? eInvoiceNo;
  final String? eInvoiceSeries;
  final String? eInvoiceReservationCode;
  final String? eInvoiceCode;
  final DateTime? eInvoiceIssuedAt;
  final String? eInvoiceError;
  final String? eInvoiceBuyerName;
  final String? eInvoiceBuyerTaxCode;
  /// Link tra cứu HĐĐT (mã QR trên bill) — server tính theo nhà cung cấp.
  final String? eInvoiceLookupUrl;
  /// MST người bán trên HĐĐT.
  final String? eInvoiceSellerTaxCode;
  /// Cửa hàng bật «In mã QR HĐĐT trên hóa đơn».
  final bool eInvoicePrintOnReceipt;

  PosSaleOrder({
    required this.id,
    required this.orderNo,
    this.status = 'Draft',
    this.returnStatus,
    this.subTotal = 0,
    this.discount = 0,
    this.total = 0,
    this.vatAmount = 0,
    this.surchargeAmount = 0,
    this.surchargePercent,
    this.discountPercent,
    this.deliveryFee = 0,
    this.paidAmount = 0,
    this.balanceDue = 0,
    this.returnedAmount = 0,
    this.paymentMethod = 'Tiền mặt',
    this.customerName,
    this.customerId,
    this.customerCode,
    this.customerPhone,
    this.isDelivery = false,
    this.deliveryAddress,
    this.deliveryPhone,
    this.deliveryPartner,
    this.deliveryProvince,
    this.deliveryDistrict,
    this.deliveryWard,
    this.deliveryStatus,
    this.deliveryDate,
    this.deliveryTrackingCode,
    this.deliveryCarrierOrderId,
    this.deliveryCarrierCode,
    this.deliveryLabelUrl,
    this.note,
    this.saleDate,
    this.soldBy,
    this.soldByName,
    this.createdByName,
    this.soldByEmployeeId,
    this.salesChannel,
    this.priceListId,
    this.priceListName,
    this.voucherCode,
    this.promotionsJson,
    this.voucherDiscount = 0,
    this.pointsRedeemed = 0,
    this.pointsDiscount = 0,
    this.pointsEarned = 0,
    this.sessionGrants = const [],
    this.createdAt,
    this.createdBy,
    this.lineCount = 0,
    this.lines = const [],
    this.printCount = 0,
    this.dailyOrderIndex = 0,
    this.dailySalesTotal = 0,
    this.serviceResourceId,
    this.resourceSessionId,
    this.serviceStartedAt,
    this.serviceEndedAt,
    this.serviceResourceCode,
    this.serviceResourceName,
    this.serviceAreaName,
    this.splitFromOrderId,
    this.lockVersion = 0,
    this.isLocked = false,
    this.isLockedByMe = false,
    this.lockedByDisplayName,
    this.lockedByDeviceId,
    this.lockedByDeviceName,
    this.lockExpiresAt,
    this.eInvoiceStatus,
    this.eInvoiceProvider,
    this.eInvoiceNo,
    this.eInvoiceSeries,
    this.eInvoiceReservationCode,
    this.eInvoiceCode,
    this.eInvoiceIssuedAt,
    this.eInvoiceError,
    this.eInvoiceBuyerName,
    this.eInvoiceBuyerTaxCode,
    this.eInvoiceLookupUrl,
    this.eInvoiceSellerTaxCode,
    this.eInvoicePrintOnReceipt = false,
    this.printTemplateId,
    this.printNote,
    this.returnSlipNo,
    this.cashTendered = 0,
    this.changeAmount = 0,
    this.transferQrUrl,
    this.transferQrAmount = 0,
  });

  /// Mẫu in nhớ riêng cho hóa đơn này (in lại dùng mẫu này).
  final String? printTemplateId;

  /// Ghi chú in riêng của hóa đơn (in kèm ghi chú đơn).
  final String? printNote;

  /// Số phiếu trả hàng (TH…) — chỉ phiếu in từ màn trả hàng (đơn máy chủ không có). Mẫu in: {Ma_Phieu_Tra}.
  final String? returnSlipNo;

  /// Tiền mặt khách đưa / tiền thối lúc thanh toán — chỉ màn bán biết (máy chủ cắt phần đưa dư nên đơn trả về
  /// không còn). Gắn vào bản in ngay sau thanh toán; in lại sau đó = 0 (không in «Khách đưa»).
  final double cashTendered;
  final double changeAmount;

  /// Mã QR chuyển khoản của lần thu tiền vừa rồi (chỉ màn bán biết): đơn đã chốt «Chuyển khoản» nhưng tiền chưa
  /// được báo về → hóa đơn in ngay sau thanh toán vẫn có mã cho khách quét. Trống = đơn trả đủ không in mã.
  final String? transferQrUrl;
  final double transferQrAmount;

  /// [noteOverride] / [printTemplateIdOverride]: chỉ cho lần in (không lưu).
  PosSaleOrder copyWithPrintContext({
    int? printCount,
    int? dailyOrderIndex,
    double? dailySalesTotal,
    String? noteOverride,
    String? printTemplateIdOverride,
    double? cashTendered,
    double? changeAmount,
    String? transferQrUrl,
    double? transferQrAmount,
  }) =>
      PosSaleOrder(
        id: id,
        orderNo: orderNo,
        status: status,
        returnStatus: returnStatus,
        subTotal: subTotal,
        discount: discount,
        total: total,
        vatAmount: vatAmount,
        surchargeAmount: surchargeAmount,
        surchargePercent: surchargePercent,
        discountPercent: discountPercent,
        deliveryFee: deliveryFee,
        paidAmount: paidAmount,
        balanceDue: balanceDue,
        returnedAmount: returnedAmount,
        paymentMethod: paymentMethod,
        customerName: customerName,
        customerId: customerId,
        customerCode: customerCode,
        customerPhone: customerPhone,
        isDelivery: isDelivery,
        deliveryAddress: deliveryAddress,
        deliveryPhone: deliveryPhone,
        deliveryPartner: deliveryPartner,
        deliveryProvince: deliveryProvince,
        deliveryDistrict: deliveryDistrict,
        deliveryWard: deliveryWard,
        deliveryStatus: deliveryStatus,
        deliveryDate: deliveryDate,
        deliveryTrackingCode: deliveryTrackingCode,
        deliveryCarrierOrderId: deliveryCarrierOrderId,
        deliveryCarrierCode: deliveryCarrierCode,
        deliveryLabelUrl: deliveryLabelUrl,
        note: noteOverride ?? note,
        printTemplateId: printTemplateIdOverride ?? printTemplateId,
        printNote: printNote,
        returnSlipNo: returnSlipNo,
        cashTendered: cashTendered ?? this.cashTendered,
        changeAmount: changeAmount ?? this.changeAmount,
        transferQrUrl: transferQrUrl ?? this.transferQrUrl,
        transferQrAmount: transferQrAmount ?? this.transferQrAmount,
        saleDate: saleDate,
        soldBy: soldBy,
        soldByName: soldByName,
        soldByEmployeeId: soldByEmployeeId,
        salesChannel: salesChannel,
        priceListId: priceListId,
        priceListName: priceListName,
        voucherCode: voucherCode,
        promotionsJson: promotionsJson,
        voucherDiscount: voucherDiscount,
        pointsRedeemed: pointsRedeemed,
        pointsDiscount: pointsDiscount,
        pointsEarned: pointsEarned,
        sessionGrants: sessionGrants,
        createdAt: createdAt,
        createdBy: createdBy,
        lineCount: lineCount,
        lines: lines,
        printCount: printCount ?? this.printCount,
        dailyOrderIndex: dailyOrderIndex ?? this.dailyOrderIndex,
        dailySalesTotal: dailySalesTotal ?? this.dailySalesTotal,
        serviceResourceId: serviceResourceId,
        resourceSessionId: resourceSessionId,
        serviceStartedAt: serviceStartedAt,
        serviceEndedAt: serviceEndedAt,
        serviceResourceCode: serviceResourceCode,
        serviceResourceName: serviceResourceName,
        serviceAreaName: serviceAreaName,
        lockVersion: lockVersion,
        isLocked: isLocked,
        isLockedByMe: isLockedByMe,
        lockedByDisplayName: lockedByDisplayName,
        lockedByDeviceId: lockedByDeviceId,
        lockedByDeviceName: lockedByDeviceName,
        lockExpiresAt: lockExpiresAt,
        eInvoiceStatus: eInvoiceStatus,
        eInvoiceProvider: eInvoiceProvider,
        eInvoiceNo: eInvoiceNo,
        eInvoiceSeries: eInvoiceSeries,
        eInvoiceReservationCode: eInvoiceReservationCode,
        eInvoiceCode: eInvoiceCode,
        eInvoiceIssuedAt: eInvoiceIssuedAt,
        eInvoiceError: eInvoiceError,
        eInvoiceBuyerName: eInvoiceBuyerName,
        eInvoiceBuyerTaxCode: eInvoiceBuyerTaxCode,
        eInvoiceLookupUrl: eInvoiceLookupUrl,
        eInvoiceSellerTaxCode: eInvoiceSellerTaxCode,
        eInvoicePrintOnReceipt: eInvoicePrintOnReceipt,
        splitFromOrderId: splitFromOrderId,
      );

  String? get lockBadgeLabel {
    if (!isLocked) return null;
    if (isLockedByMe) return 'Bạn đang giữ';
    final who = (lockedByDisplayName ?? '').trim();
    final device = (lockedByDeviceName ?? '').trim();
    if (who.isEmpty && device.isEmpty) return 'Đang mở trên máy khác';
    if (who.isEmpty) return 'Đang mở · $device';
    if (device.isEmpty) return 'Đang mở bởi $who';
    return 'Đang mở bởi $who · $device';
  }

  bool get isReprint => printCount > 1;

  /// Hình thức thanh toán hiển thị / in: thu chưa đủ → «Công nợ» / «Tiền mặt + Công nợ».
  /// Đơn tạm / đã hủy không phải công nợ — vẫn đổi mã «Cash» sang «Tiền mặt» như danh sách.
  String get paymentLabel => status == 'Draft' || status == 'Cancelled'
      ? posPaymentMethodVi(paymentMethod)
      : posPaymentLabel(paymentMethod, paid: paidAmount, due: balanceDue);

  /// Tổng gốc trước khi trả (net + đã trả).
  double get grossTotal => total + returnedAmount;

  /// Tiền hàng (tạm tính) gốc trước khi trả hàng. Máy chủ trừ TIỀN HOÀN (đã chia giảm giá đơn) vào [subTotal]
  /// nhưng giữ nguyên giảm giá → đơn 130.000 giảm 5.000 trả hết còn subTotal 5.000, «Tạm tính 5.000» trên danh
  /// sách. Hiện số gốc rồi «Đã trả» riêng (như chi tiết hóa đơn): tạm tính − giảm giá − đã trả = tổng còn lại.
  double get grossSubTotal => subTotal + (returnedAmount > 0 ? returnedAmount : 0);

  /// Số khách phải trả = tiền hàng (sau giảm, sau trả hàng) + VAT + phụ thu + phí giao — khớp «Đã thanh toán».
  double get payableTotal {
    double pos(double v) => v > 0 ? v : 0;
    return pos(total + pos(vatAmount) + pos(surchargeAmount) + pos(deliveryFee));
  }

  bool get hasReturns => returnedAmount > 0;

  /// Đơn đã chốt (hoàn tất) còn số chưa thu = đã ghi công nợ. Phiếu tạm tính / đơn nháp chưa thu đồng nào
  /// cũng có balanceDue = tổng — không phải nợ, không in «Còn nợ».
  bool get hasRecordedDebt => status == 'Completed' && balanceDue > 0.5;

  bool get isFullyReturned => returnStatus == 'Full';

  bool get isPartiallyReturned => returnStatus == 'Partial';

  /// Ẩn khỏi danh sách: đơn nháp, đã hủy, hoặc đã trả hết 100%.
  bool get canDeleteFromList =>
      status == 'Cancelled' ||
      status == 'Draft' ||
      (status == 'Completed' && isFullyReturned);

  /// Hủy đơn (hoàn kho) — chỉ khi chưa có trả hàng khách.
  bool get canCancelWithStock => status == 'Completed' && !hasReturns;

  factory PosSaleOrder.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    int i(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    final linesRaw = json['lines'] ?? json['Lines'];
    final lines = linesRaw is List
        ? linesRaw
            .map((e) => PosSaleOrderLine.fromJson(e as Map<String, dynamic>))
            .toList()
        : <PosSaleOrderLine>[];
    final total = n(json['total'] ?? json['Total']);
    final vat = n(json['vatAmount'] ?? json['VatAmount']);
    final paid = n(json['paidAmount'] ?? json['PaidAmount']);
    final hasBalance =
        json.containsKey('balanceDue') || json.containsKey('BalanceDue');
    final balance = n(json['balanceDue'] ?? json['BalanceDue']);
    final surcharge = n(json['surchargeAmount'] ??
        json['SurchargeAmount'] ??
        json['surcharge'] ??
        json['Surcharge']);
    final ship = n(json['deliveryFee'] ??
        json['DeliveryFee'] ??
        json['shippingFee'] ??
        json['ShippingFee'] ??
        json['phiGiaoHang'] ??
        json['PhiGiaoHang']);
    final payable = total + vat + surcharge + ship;
    return PosSaleOrder(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      orderNo: (json['orderNo'] ?? json['OrderNo'] ?? '').toString(),
      status: normalizePosDocStatus(json['status'] ?? json['Status']),
      returnStatus: (json['returnStatus'] ?? json['ReturnStatus'])?.toString(),
      subTotal: n(json['subTotal'] ?? json['SubTotal']),
      discount: n(json['discount'] ?? json['Discount']),
      total: total,
      vatAmount: vat,
      surchargeAmount: surcharge,
      surchargePercent: ((json['surchargePercent'] ?? json['SurchargePercent']) as num?)?.toDouble(),
      discountPercent: ((json['discountPercent'] ?? json['DiscountPercent']) as num?)?.toDouble(),
      deliveryFee: ship,
      paidAmount: paid,
      balanceDue: hasBalance ? balance : payable - paid,
      returnedAmount: n(json['returnedAmount'] ?? json['ReturnedAmount']),
      paymentMethod:
          (json['paymentMethod'] ?? json['PaymentMethod'] ?? 'Tiền mặt').toString(),
      customerName: json['customerName'] ?? json['CustomerName'] as String?,
      customerId: (json['customerId'] ?? json['CustomerId'])?.toString(),
      customerCode: json['customerCode'] ?? json['CustomerCode'] as String?,
      customerPhone: json['customerPhone'] ?? json['CustomerPhone'] as String?,
      isDelivery: json['isDelivery'] == true || json['IsDelivery'] == true,
      deliveryAddress: json['deliveryAddress'] ?? json['DeliveryAddress'] as String?,
      deliveryPhone: json['deliveryPhone'] ?? json['DeliveryPhone'] as String?,
      deliveryPartner: json['deliveryPartner'] ?? json['DeliveryPartner'] as String?,
      deliveryProvince:
          json['deliveryProvince'] ?? json['DeliveryProvince'] as String?,
      deliveryDistrict:
          json['deliveryDistrict'] ?? json['DeliveryDistrict'] as String?,
      deliveryWard: json['deliveryWard'] ?? json['DeliveryWard'] as String?,
      deliveryStatus: json['deliveryStatus'] ?? json['DeliveryStatus'] as String?,
      deliveryDate: parseApiDateTime(json['deliveryDate'] ?? json['DeliveryDate']),
      deliveryTrackingCode:
          json['deliveryTrackingCode'] ?? json['DeliveryTrackingCode'] as String?,
      deliveryCarrierOrderId:
          json['deliveryCarrierOrderId'] ?? json['DeliveryCarrierOrderId'] as String?,
      deliveryCarrierCode:
          json['deliveryCarrierCode'] ?? json['DeliveryCarrierCode'] as String?,
      deliveryLabelUrl:
          json['deliveryLabelUrl'] ?? json['DeliveryLabelUrl'] as String?,
      note: json['note'] ?? json['Note'] as String?,
      saleDate: parseApiDateTime(json['saleDate'] ?? json['SaleDate']),
      soldBy: json['soldBy'] ?? json['SoldBy'] as String?,
      soldByName: (json['soldByName'] ?? json['SoldByName']) as String?,
      createdByName: (json['createdByName'] ?? json['CreatedByName']) as String?,
      soldByEmployeeId:
          (json['soldByEmployeeId'] ?? json['SoldByEmployeeId'])?.toString(),
      salesChannel: json['salesChannel'] ?? json['SalesChannel'] as String?,
      priceListId: (json['priceListId'] ?? json['PriceListId'])?.toString(),
      priceListName: json['priceListName'] ?? json['PriceListName'] as String?,
      voucherCode: json['voucherCode'] ?? json['VoucherCode'] as String?,
      promotionsJson: (json['promotionsJson'] ?? json['PromotionsJson']) as String?,
      printTemplateId: (json['printTemplateId'] ?? json['PrintTemplateId'])?.toString(),
      printNote: (json['printNote'] ?? json['PrintNote'])?.toString(),
      returnSlipNo: json['returnSlipNo']?.toString(),
      cashTendered: n(json['cashTendered']),
      changeAmount: n(json['changeAmount']),
      transferQrUrl: json['transferQrUrl']?.toString(),
      transferQrAmount: n(json['transferQrAmount']),
      voucherDiscount: n(json['voucherDiscount'] ?? json['VoucherDiscount']),
      pointsRedeemed: n(json['pointsRedeemed'] ?? json['PointsRedeemed']),
      pointsDiscount: n(json['pointsDiscount'] ?? json['PointsDiscount']),
      pointsEarned: n(json['pointsEarned'] ?? json['PointsEarned']),
      sessionGrants: [
        for (final g in (json['sessionGrants'] ?? json['SessionGrants'] ?? const []) as List) '$g',
      ],
      createdAt: parseApiDateTime(json['createdAt'] ?? json['CreatedAt']),
      createdBy: json['createdBy'] ?? json['CreatedBy'] as String?,
      lineCount: i(json['lineCount'] ?? json['LineCount']) > 0
          ? i(json['lineCount'] ?? json['LineCount'])
          : lines.length,
      lines: lines,
      printCount: i(json['printCount'] ?? json['PrintCount']),
      dailyOrderIndex: i(json['dailyOrderIndex'] ?? json['DailyOrderIndex']),
      dailySalesTotal: n(json['dailySalesTotal'] ?? json['DailySalesTotal']),
      serviceResourceId:
          (json['serviceResourceId'] ?? json['ServiceResourceId'])?.toString(),
      resourceSessionId:
          (json['resourceSessionId'] ?? json['ResourceSessionId'])?.toString(),
      serviceStartedAt:
          parseApiDateTime(json['serviceStartedAt'] ?? json['ServiceStartedAt']),
      serviceEndedAt:
          parseApiDateTime(json['serviceEndedAt'] ?? json['ServiceEndedAt']),
      serviceResourceCode:
          (json['serviceResourceCode'] ?? json['ServiceResourceCode'])
              ?.toString(),
      serviceResourceName:
          (json['serviceResourceName'] ?? json['ServiceResourceName'])
              ?.toString(),
      serviceAreaName:
          (json['serviceAreaName'] ?? json['ServiceAreaName'])?.toString(),
      splitFromOrderId:
          (json['splitFromOrderId'] ?? json['SplitFromOrderId'])?.toString(),
      lockVersion: i(json['lockVersion'] ?? json['LockVersion']),
      isLocked: json['isLocked'] == true || json['IsLocked'] == true,
      isLockedByMe:
          json['isLockedByMe'] == true || json['IsLockedByMe'] == true,
      lockedByDisplayName:
          (json['lockedByDisplayName'] ?? json['LockedByDisplayName'])
              ?.toString(),
      lockedByDeviceId:
          (json['lockedByDeviceId'] ?? json['LockedByDeviceId'])?.toString(),
      lockedByDeviceName:
          (json['lockedByDeviceName'] ?? json['LockedByDeviceName'])
              ?.toString(),
      lockExpiresAt:
          parseApiDateTime(json['lockExpiresAt'] ?? json['LockExpiresAt']),
      eInvoiceStatus:
          (json['eInvoiceStatus'] ?? json['EInvoiceStatus'])?.toString(),
      eInvoiceProvider:
          (json['eInvoiceProvider'] ?? json['EInvoiceProvider'])?.toString(),
      eInvoiceNo: (json['eInvoiceNo'] ?? json['EInvoiceNo'])?.toString(),
      eInvoiceSeries:
          (json['eInvoiceSeries'] ?? json['EInvoiceSeries'])?.toString(),
      eInvoiceReservationCode: (json['eInvoiceReservationCode'] ??
              json['EInvoiceReservationCode'])
          ?.toString(),
      eInvoiceCode: (json['eInvoiceCode'] ?? json['EInvoiceCode'])?.toString(),
      eInvoiceIssuedAt:
          parseApiDateTime(json['eInvoiceIssuedAt'] ?? json['EInvoiceIssuedAt']),
      eInvoiceError:
          (json['eInvoiceError'] ?? json['EInvoiceError'])?.toString(),
      eInvoiceBuyerName:
          (json['eInvoiceBuyerName'] ?? json['EInvoiceBuyerName'])?.toString(),
      eInvoiceBuyerTaxCode: (json['eInvoiceBuyerTaxCode'] ??
              json['EInvoiceBuyerTaxCode'])
          ?.toString(),
      eInvoiceLookupUrl:
          (json['eInvoiceLookupUrl'] ?? json['EInvoiceLookupUrl'])?.toString(),
      eInvoiceSellerTaxCode: (json['eInvoiceSellerTaxCode'] ??
              json['EInvoiceSellerTaxCode'])
          ?.toString(),
      eInvoicePrintOnReceipt: json['eInvoicePrintOnReceipt'] == true ||
          json['EInvoicePrintOnReceipt'] == true,
    );
  }

  /// Payload gọn cho Print Agent — cùng dữ liệu Oppo đang xem, không phụ thuộc getPosSale.
  Map<String, dynamic> toPrintAgentJson() => {
        'id': id,
        'orderNo': orderNo,
        'status': status,
        'subTotal': subTotal,
        'discount': discount,
        'total': total,
        'vatAmount': vatAmount,
        'surchargeAmount': surchargeAmount,
        'deliveryFee': deliveryFee,
        'paidAmount': paidAmount,
        'balanceDue': balanceDue,
        // Khách đưa / tiền thừa của lần thu tiền (máy chủ không lưu) — Agent in hộ vẫn có dòng này.
        if (cashTendered > 0) 'cashTendered': cashTendered,
        if (cashTendered > 0) 'changeAmount': changeAmount,
        if ((transferQrUrl ?? '').isNotEmpty) 'transferQrUrl': transferQrUrl,
        if ((transferQrUrl ?? '').isNotEmpty) 'transferQrAmount': transferQrAmount,
        'paymentMethod': paymentMethod,
        'customerName': customerName,
        'customerPhone': customerPhone,
        'isDelivery': isDelivery,
        'deliveryAddress': deliveryAddress,
        'note': note,
        'saleDate': saleDate?.toIso8601String(),
        'soldBy': soldBy,
        'soldByName': soldByName,
        'createdAt': createdAt?.toIso8601String(),
        'printCount': printCount,
        'dailyOrderIndex': dailyOrderIndex,
        'serviceResourceName': serviceResourceName,
        'serviceAreaName': serviceAreaName,
        // HĐĐT — Agent in cùng khối mã / QR tra cứu như máy thu ngân.
        'eInvoiceStatus': eInvoiceStatus,
        'eInvoiceProvider': eInvoiceProvider,
        'eInvoiceNo': eInvoiceNo,
        'eInvoiceSeries': eInvoiceSeries,
        'eInvoiceReservationCode': eInvoiceReservationCode,
        'eInvoiceCode': eInvoiceCode,
        'eInvoiceLookupUrl': eInvoiceLookupUrl,
        'eInvoiceSellerTaxCode': eInvoiceSellerTaxCode,
        'eInvoicePrintOnReceipt': eInvoicePrintOnReceipt,
        'lines': lines.map((l) => l.toPrintAgentJson()).toList(),
      };
}


/// «1h55» / «45p» / «2h» từ số phút (cùng kiểu thẻ phòng trên sơ đồ).
String posFmtTimedMinutes(int minutes) {
  final m = minutes < 0 ? 0 : minutes;
  final h = m ~/ 60, mm = m % 60;
  if (h == 0) return '${mm}p';
  return mm == 0 ? '${h}h' : '${h}h${mm.toString().padLeft(2, '0')}';
}

/// Dòng tiền giờ (karaoke / bi-a) trên hóa đơn: bảng giá tính «x đ / giờ» nên SL hiện «1h55» thay «1,9167»,
/// và tách phần phí mở phòng (trước đây gộp ngầm vào thành tiền → «17 × 5.000 = 115.000» trông như tính sai).
extension PosSaleOrderLineTimed on PosSaleOrderLine {
  bool get isTimedLine => serviceStartedAt != null && billableMinutes != null;

  /// SL là số giờ: ĐVT «Giờ» và số phút không vượt phút tính tiền (đơn cũ tính block vẫn ghi «Giờ» với
  /// SL = số block, vd 17 block / 115 phút — không được hiện thành «17g»).
  bool get _qtyInHours =>
      (unitName ?? '').trim().toLowerCase() == 'giờ' && qty * 60 <= (billableMinutes ?? 0) + 0.5;

  /// SL dạng thời gian khi tính theo giờ; null = hiện SL như thường (block / phút / ngày).
  String? get timedQtyLabel => isTimedLine && _qtyInHours ? posFmtTimedMinutes((qty * 60).round()) : null;

  /// Tiền ngoài phần SL × đơn giá: phí mở phòng (+ phụ thu khung giờ nếu có).
  double get timedFixedFee {
    if (!isTimedLine) return 0;
    final base = _qtyInHours ? (qty * 60).round() * unitPrice / 60 : qty * unitPrice;
    final fee = (lineTotal + discountAmount - base).roundToDouble();
    return fee > 0 ? fee : 0;
  }

  /// Tính theo đêm / ngày (phòng nghỉ).
  bool get _qtyInDays => const {'đêm', 'ngày', 'ngày đêm'}.contains((unitName ?? '').trim().toLowerCase());

  /// Ghi chú dưới dòng: «12:22–14:15 · gồm phí mở phòng 30.000». Phòng nghỉ và phiên dài hơn một ngày ghi cả ngày
  /// («24/12 14:00 – 26/12 11:00» — trước đây chỉ «14:00–11:00»); tính theo block ghi thêm thời lượng («16:31–18:38 · 2h07»).
  String timedNote(String Function(double) money) {
    if (!isTimedLine) return '';
    String two(int v) => v.toString().padLeft(2, '0');
    final from = serviceStartedAt!.toLocal(), to = serviceEndedAt?.toLocal();
    final withDate = _qtyInDays || (to ?? DateTime.now()).difference(from).inHours >= 24;
    String at(DateTime l) => '${withDate ? '${two(l.day)}/${two(l.month)} ' : ''}${two(l.hour)}:${two(l.minute)}';
    final minutes = durationMinutes ?? (to == null ? 0 : to.difference(from).inMinutes);
    final parts = <String>[
      '${at(from)}${withDate ? ' – ' : '–'}${to != null ? at(to) : '…'}',
      if (!withDate && timedQtyLabel == null && minutes > 0) posFmtTimedMinutes(minutes),
      if (timedFixedFee > 0) 'gồm phí mở phòng ${money(timedFixedFee)}',
    ];
    return parts.join(' · ');
  }
}

/// Gộp món giống nhau khi in («Gộp món»): cùng hàng, size, ĐVT, đơn giá, ghi chú và topping. Dùng chung cho mọi đường in — trước đây
/// năm bản riêng: máy Sunmi / máy nhiệt gộp cả hai ly khác topping làm một và mất dòng topping, tiền giờ gộp xong mất giờ vào – ra.
List<PosSaleOrderLine> mergePosSaleLines(List<PosSaleOrderLine> lines) {
  final map = <String, PosSaleOrderLine>{};
  for (var i = 0; i < lines.length; i++) {
    final l = lines[i];
    // Tiền giờ mỗi phiên một khung giờ — không gộp.
    final key = l.isTimedLine
        ? 'timed|$i'
        : [
            l.productId, l.variantId ?? '', l.unitPrice, l.unitName ?? '', (l.lineNote ?? '').trim(),
            for (final t in l.toppings) '${t.id}x${t.qty}',
          ].join('|');
    final hit = map[key];
    map[key] = hit == null
        ? l
        : PosSaleOrderLine(
            id: hit.id,
            productId: hit.productId,
            variantId: hit.variantId,
            productName: hit.productName,
            productCode: hit.productCode,
            unitName: hit.unitName,
            qty: hit.qty + l.qty,
            unitPrice: hit.unitPrice,
            discountAmount: hit.discountAmount + l.discountAmount,
            lineTotal: hit.lineTotal + l.lineTotal,
            lineNote: hit.lineNote,
            toppings: hit.toppings,
            serialNumbers: [...hit.serialNumbers, ...l.serialNumbers],
            returnedQty: hit.returnedQty + l.returnedQty,
            warrantyMonths: hit.warrantyMonths,
            warrantyExpiry: hit.warrantyExpiry,
          );
  }
  return map.values.toList();
}
