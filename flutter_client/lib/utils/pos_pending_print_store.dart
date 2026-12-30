import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/pos_sale_order.dart';
import 'pos_cup_label_print.dart';
import 'pos_kitchen_print.dart';
import 'pos_print_template_runtime.dart';
import 'pos_sale_order_print.dart';

/// Snapshot hàng chờ in — sống qua kill app (SharedPreferences). Chỉ ghi sau khi đã đọc xong bản lưu
/// ([_loadPendingPrintQueueFromDisk] bên màn bán hàng), không thì danh sách rỗng lúc mở màn đè mất phiếu treo.
class PosPendingPrintSnapshot {
  const PosPendingPrintSnapshot({
    this.warehouse = const [],
    this.sales = const [],
    this.kitchen = const [],
    this.cups = const [],
  });

  final List<PendingWarehousePrintJob> warehouse;
  final List<PendingSalePrintJob> sales;
  final List<PendingKitchenPrintJob> kitchen;
  final List<PendingCupLabelPrintJob> cups;

  int get totalCount =>
      warehouse.length + sales.length + kitchen.length + cups.length;

  bool get isEmpty => totalCount == 0;

  PosPendingPrintSnapshot copyWith({
    List<PendingWarehousePrintJob>? warehouse,
    List<PendingSalePrintJob>? sales,
    List<PendingKitchenPrintJob>? kitchen,
    List<PendingCupLabelPrintJob>? cups,
  }) =>
      PosPendingPrintSnapshot(
        warehouse: warehouse ?? this.warehouse,
        sales: sales ?? this.sales,
        kitchen: kitchen ?? this.kitchen,
        cups: cups ?? this.cups,
      );
}

/// Phiếu bếp/hủy chưa in được (đã báo hệ thống / đã ghi hủy).
class PendingKitchenPrintJob {
  PendingKitchenPrintJob({
    required this.id,
    required this.isCancel,
    required this.tableName,
    required this.senderName,
    required this.lines,
    this.orderNo,
    this.errorMessage,
    this.attemptCount = 0,
    this.printerId,
    this.printerName,
    this.slipInfo,
    DateTime? createdAt,
    DateTime? sentAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        sentAt = sentAt ?? DateTime.now();

  final String id;
  final bool isCancel;
  final String tableName;
  final String senderName;
  final String? orderNo;
  final List<KitchenTicketLine> lines;
  final String? errorMessage;
  final int attemptCount;
  final DateTime createdAt;
  final DateTime sentAt;

  /// Máy in đích khi lỗi một phần (fan-out nhiều máy). Null = chưa biết / cả bill.
  final String? printerId;
  final String? printerName;

  /// Lượt gọi, ghi chú đơn, số khách, loại đơn lúc báo bếp — in lại phải ra đủ như phiếu lần đầu.
  final PosKitchenSlipInfo? slipInfo;

  String get title => isCancel ? 'Phiếu hủy bếp' : 'Phiếu báo bếp';

  String get lineSummary {
    final names = lines.map((l) => l.productName).take(3).join(', ');
    if (lines.length > 3) return '$names…';
    return names.isEmpty ? '${lines.length} món' : names;
  }

  PendingKitchenPrintJob copyWith({
    String? id,
    List<KitchenTicketLine>? lines,
    String? errorMessage,
    int? attemptCount,
    String? printerId,
    String? printerName,
  }) =>
      PendingKitchenPrintJob(
        id: id ?? this.id,
        isCancel: isCancel,
        tableName: tableName,
        senderName: senderName,
        orderNo: orderNo,
        lines: lines ?? this.lines,
        errorMessage: errorMessage ?? this.errorMessage,
        attemptCount: attemptCount ?? this.attemptCount,
        printerId: printerId ?? this.printerId,
        printerName: printerName ?? this.printerName,
        slipInfo: slipInfo,
        createdAt: createdAt,
        sentAt: sentAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'isCancel': isCancel,
        'tableName': tableName,
        'senderName': senderName,
        'orderNo': orderNo,
        'errorMessage': errorMessage,
        'attemptCount': attemptCount,
        'printerId': printerId,
        'printerName': printerName,
        if (slipInfo != null) 'slipInfo': slipInfo!.toJson(),
        'createdAt': createdAt.toIso8601String(),
        'sentAt': sentAt.toIso8601String(),
        'lines': lines
            .map((l) => {
                  'productName': l.productName,
                  'qty': l.qty,
                  'unitName': l.unitName,
                  'note': l.note,
                  'productId': l.productId,
                  'sentBefore': l.sentBefore,
                  'lineKey': l.lineKey,
                })
            .toList(),
      };

  factory PendingKitchenPrintJob.fromJson(Map<String, dynamic> json) {
    final rawLines = json['lines'];
    final lines = <KitchenTicketLine>[];
    if (rawLines is List) {
      for (final e in rawLines) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        lines.add(KitchenTicketLine(
          productName: (m['productName'] ?? '').toString(),
          qty: (m['qty'] is num)
              ? (m['qty'] as num).toDouble()
              : double.tryParse('${m['qty']}') ?? 0,
          unitName: m['unitName']?.toString(),
          note: m['note']?.toString(),
          productId: m['productId']?.toString(),
          sentBefore: (m['sentBefore'] is num)
              ? (m['sentBefore'] as num).toDouble()
              : double.tryParse('${m['sentBefore']}'),
          lineKey: m['lineKey']?.toString(),
        ));
      }
    }
    return PendingKitchenPrintJob(
      id: (json['id'] ?? '').toString(),
      isCancel: json['isCancel'] == true,
      tableName: (json['tableName'] ?? '').toString(),
      senderName: (json['senderName'] ?? '').toString(),
      orderNo: json['orderNo']?.toString(),
      errorMessage: json['errorMessage']?.toString(),
      attemptCount: json['attemptCount'] is num
          ? (json['attemptCount'] as num).toInt()
          : int.tryParse('${json['attemptCount']}') ?? 0,
      printerId: json['printerId']?.toString(),
      printerName: json['printerName']?.toString(),
      slipInfo: PosKitchenSlipInfo.fromJson(json['slipInfo']),
      createdAt: DateTime.tryParse('${json['createdAt']}') ?? DateTime.now(),
      sentAt: DateTime.tryParse('${json['sentAt']}') ?? DateTime.now(),
      lines: lines,
    );
  }
}

/// Tem ly chưa in được.
class PendingCupLabelPrintJob {
  PendingCupLabelPrintJob({
    required this.id,
    required this.tickets,
    this.tableLabel,
    this.orderNo,
    this.errorMessage,
    this.attemptCount = 0,
    this.sourceJobId,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final List<CupLabelTicket> tickets;

  /// Lệnh in cloud gốc (tem gửi qua Agent rồi treo) — «In lại» xếp lại đúng lệnh này, «Bỏ» thì hủy lệnh.
  final String? sourceJobId;
  final String? tableLabel;
  final String? orderNo;
  final String? errorMessage;
  final int attemptCount;
  final DateTime createdAt;

  String get lineSummary {
    final names = tickets.map((t) => t.productName).take(3).join(', ');
    if (tickets.length > 3) return '$names…';
    return names.isEmpty ? '${tickets.length} tem' : names;
  }

  PendingCupLabelPrintJob copyWith({
    String? errorMessage,
    int? attemptCount,
  }) =>
      PendingCupLabelPrintJob(
        id: id,
        tickets: tickets,
        tableLabel: tableLabel,
        orderNo: orderNo,
        errorMessage: errorMessage ?? this.errorMessage,
        attemptCount: attemptCount ?? this.attemptCount,
        sourceJobId: sourceJobId,
        createdAt: createdAt,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'tableLabel': tableLabel,
        'orderNo': orderNo,
        'errorMessage': errorMessage,
        'attemptCount': attemptCount,
        if (sourceJobId != null) 'sourceJobId': sourceJobId,
        'createdAt': createdAt.toIso8601String(),
        'tickets': tickets.map((t) => t.toJson()).toList(),
      };

  factory PendingCupLabelPrintJob.fromJson(Map<String, dynamic> json) {
    final raw = json['tickets'];
    final tickets = <CupLabelTicket>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        tickets.add(CupLabelTicket.fromJson(Map<String, dynamic>.from(e)));
      }
    }
    return PendingCupLabelPrintJob(
      id: (json['id'] ?? '').toString(),
      tableLabel: json['tableLabel']?.toString(),
      orderNo: json['orderNo']?.toString(),
      errorMessage: json['errorMessage']?.toString(),
      attemptCount: json['attemptCount'] is num
          ? (json['attemptCount'] as num).toInt()
          : int.tryParse('${json['attemptCount']}') ?? 0,
      sourceJobId: json['sourceJobId']?.toString(),
      createdAt: DateTime.tryParse('${json['createdAt']}') ?? DateTime.now(),
      tickets: tickets,
    );
  }
}

/// Lưu / tải hàng chờ in cục bộ.
class PosPendingPrintStore {
  static const _kKey = 'pos_pending_print_queue_v1';
  static const maxJobsPerKind = 40;

  /// Hàng chờ riêng từng cửa hàng — trước dùng chung cả máy: đăng nhập cửa hàng khác vẫn thấy (và in lại)
  /// phiếu treo của cửa hàng trước.
  static String _keyFor(String? storeId) =>
      (storeId ?? '').trim().isEmpty ? _kKey : '${_kKey}_${storeId!.trim()}';

  static Future<PosPendingPrintSnapshot> load({String? storeId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyFor(storeId));
      if (raw == null || raw.isEmpty) return const PosPendingPrintSnapshot();
      final map = jsonDecode(raw);
      if (map is! Map) return const PosPendingPrintSnapshot();
      // Giữ nguyên mọi phiếu treo — chỉ thu ngân Bỏ qua / In lại mới xóa.
      return _fromMap(Map<String, dynamic>.from(map));
    } catch (e) {
      debugPrint('PosPendingPrintStore.load: $e');
      return const PosPendingPrintSnapshot();
    }
  }

  static Future<void> save(PosPendingPrintSnapshot snap, {String? storeId}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = jsonEncode(_toMap(snap));
      await prefs.setString(_keyFor(storeId), payload);
    } catch (e) {
      debugPrint('PosPendingPrintStore.save: $e');
    }
  }

  static Future<void> clear({String? storeId}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyFor(storeId));
  }

  static Map<String, dynamic> _toMap(PosPendingPrintSnapshot snap) => {
        'warehouse': snap.warehouse.map(_warehouseToJson).toList(),
        'sales': snap.sales.map(_saleToJson).toList(),
        'kitchen': snap.kitchen.map((j) => j.toJson()).toList(),
        'cups': snap.cups.map((j) => j.toJson()).toList(),
      };

  static PosPendingPrintSnapshot _fromMap(Map<String, dynamic> map) {
    List<Map<String, dynamic>> listOf(String key) {
      final raw = map[key];
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }

    return PosPendingPrintSnapshot(
      warehouse: listOf('warehouse')
          .map(_warehouseFromJson)
          .whereType<PendingWarehousePrintJob>()
          .toList(),
      sales: listOf('sales')
          .map(_saleFromJson)
          .whereType<PendingSalePrintJob>()
          .toList(),
      kitchen: listOf('kitchen').map(PendingKitchenPrintJob.fromJson).toList(),
      cups: listOf('cups').map(PendingCupLabelPrintJob.fromJson).toList(),
    );
  }

  static Map<String, dynamic> _saleToJson(PendingSalePrintJob job) => {
        'errorMessage': job.errorMessage,
        'sourceJobId': job.sourceJobId,
        'createdAt': job.createdAt.toIso8601String(),
        'order': _orderToJson(job.order),
      };

  static PendingSalePrintJob? _saleFromJson(Map<String, dynamic> json) {
    final orderMap = json['order'];
    if (orderMap is! Map) return null;
    try {
      return PendingSalePrintJob(
        order: PosSaleOrder.fromJson(Map<String, dynamic>.from(orderMap)),
        errorMessage: json['errorMessage']?.toString(),
        sourceJobId: (json['sourceJobId'] as String?)?.trim().isEmpty == true ? null : json['sourceJobId'] as String?,
        createdAt: DateTime.tryParse('${json['createdAt']}') ?? DateTime.now(),
      );
    } catch (e) {
      debugPrint('PendingSalePrintJob decode: $e');
      return null;
    }
  }

  static Map<String, dynamic> _warehouseToJson(PendingWarehousePrintJob job) => {
        'id': job.id,
        'tabId': job.tabId,
        'printerId': job.printerId,
        'printerName': job.printerName,
        'errorMessage': job.errorMessage,
        'reason': job.reason.name,
        'createdAt': job.createdAt.toIso8601String(),
        'order': _orderToJson(job.order),
      };

  static PendingWarehousePrintJob? _warehouseFromJson(Map<String, dynamic> json) {
    final orderMap = json['order'];
    if (orderMap is! Map) return null;
    try {
      final reasonName = (json['reason'] ?? 'dispatchFailed').toString();
      final reason = PendingWarehousePrintReason.values.firstWhere(
        (e) => e.name == reasonName,
        orElse: () => PendingWarehousePrintReason.dispatchFailed,
      );
      return PendingWarehousePrintJob(
        id: (json['id'] ?? '').toString(),
        tabId: json['tabId'] is num ? (json['tabId'] as num).toInt() : null,
        printerId: json['printerId']?.toString(),
        printerName: (json['printerName'] ?? '').toString(),
        errorMessage: json['errorMessage']?.toString(),
        reason: reason,
        createdAt: DateTime.tryParse('${json['createdAt']}') ?? DateTime.now(),
        order: PosSaleOrder.fromJson(Map<String, dynamic>.from(orderMap)),
      );
    } catch (e) {
      debugPrint('PendingWarehousePrintJob decode: $e');
      return null;
    }
  }

  /// Giờ lưu kèm `Z`: [PosSaleOrder.fromJson] coi chuỗi không múi giờ là UTC — lưu giờ máy không `Z` thì đọc lại lệch +7h.
  static String? _dt(DateTime? d) => d?.toUtc().toIso8601String();

  /// Lưu ĐỦ các trường [PosSaleOrder.fromJson] đọc: hóa đơn in lại sau khi khởi động lại app phải giống lúc in
  /// (trước đây mất VAT / phụ thu / phí giao / voucher / điểm, khách, giao hàng, HĐĐT, mẫu in… → tổng sai, VietQR sai tiền).
  static Map<String, dynamic> _orderToJson(PosSaleOrder o) => {
        'id': o.id,
        'orderNo': o.orderNo,
        'status': o.status,
        'returnStatus': o.returnStatus,
        'subTotal': o.subTotal,
        'discount': o.discount,
        'total': o.total,
        'vatAmount': o.vatAmount,
        'surchargeAmount': o.surchargeAmount,
        'deliveryFee': o.deliveryFee,
        'paidAmount': o.paidAmount,
        'balanceDue': o.balanceDue,
        'returnedAmount': o.returnedAmount,
        if ((o.returnSlipNo ?? '').isNotEmpty) 'returnSlipNo': o.returnSlipNo,
        if (o.cashTendered > 0) 'cashTendered': o.cashTendered,
        if (o.changeAmount > 0) 'changeAmount': o.changeAmount,
        if ((o.transferQrUrl ?? '').isNotEmpty) 'transferQrUrl': o.transferQrUrl,
        if ((o.transferQrUrl ?? '').isNotEmpty) 'transferQrAmount': o.transferQrAmount,
        'paymentMethod': o.paymentMethod,
        'customerName': o.customerName,
        'customerId': o.customerId,
        'customerCode': o.customerCode,
        'customerPhone': o.customerPhone,
        'isDelivery': o.isDelivery,
        'deliveryAddress': o.deliveryAddress,
        'deliveryPhone': o.deliveryPhone,
        'deliveryPartner': o.deliveryPartner,
        'deliveryProvince': o.deliveryProvince,
        'deliveryDistrict': o.deliveryDistrict,
        'deliveryWard': o.deliveryWard,
        'deliveryStatus': o.deliveryStatus,
        'deliveryDate': _dt(o.deliveryDate),
        'deliveryTrackingCode': o.deliveryTrackingCode,
        'deliveryCarrierOrderId': o.deliveryCarrierOrderId,
        'deliveryCarrierCode': o.deliveryCarrierCode,
        'deliveryLabelUrl': o.deliveryLabelUrl,
        'note': o.note,
        'saleDate': _dt(o.saleDate),
        'soldBy': o.soldBy,
        'soldByName': o.soldByName,
        'createdByName': o.createdByName,
        'soldByEmployeeId': o.soldByEmployeeId,
        'salesChannel': o.salesChannel,
        'priceListId': o.priceListId,
        'priceListName': o.priceListName,
        'voucherCode': o.voucherCode,
        'promotionsJson': o.promotionsJson,
        'printTemplateId': o.printTemplateId,
        'printNote': o.printNote,
        'voucherDiscount': o.voucherDiscount,
        'pointsRedeemed': o.pointsRedeemed,
        'pointsDiscount': o.pointsDiscount,
        'pointsEarned': o.pointsEarned,
        'sessionGrants': o.sessionGrants,
        'createdAt': _dt(o.createdAt),
        'createdBy': o.createdBy,
        'lineCount': o.lineCount,
        'printCount': o.printCount,
        'dailyOrderIndex': o.dailyOrderIndex,
        'dailySalesTotal': o.dailySalesTotal,
        'serviceResourceId': o.serviceResourceId,
        'resourceSessionId': o.resourceSessionId,
        'serviceStartedAt': _dt(o.serviceStartedAt),
        'serviceEndedAt': _dt(o.serviceEndedAt),
        'serviceResourceCode': o.serviceResourceCode,
        'serviceResourceName': o.serviceResourceName,
        'serviceAreaName': o.serviceAreaName,
        'splitFromOrderId': o.splitFromOrderId,
        'eInvoiceStatus': o.eInvoiceStatus,
        'eInvoiceProvider': o.eInvoiceProvider,
        'eInvoiceNo': o.eInvoiceNo,
        'eInvoiceSeries': o.eInvoiceSeries,
        'eInvoiceReservationCode': o.eInvoiceReservationCode,
        'eInvoiceCode': o.eInvoiceCode,
        'eInvoiceIssuedAt': _dt(o.eInvoiceIssuedAt),
        'eInvoiceError': o.eInvoiceError,
        'eInvoiceBuyerName': o.eInvoiceBuyerName,
        'eInvoiceBuyerTaxCode': o.eInvoiceBuyerTaxCode,
        'eInvoiceLookupUrl': o.eInvoiceLookupUrl,
        'eInvoiceSellerTaxCode': o.eInvoiceSellerTaxCode,
        'eInvoicePrintOnReceipt': o.eInvoicePrintOnReceipt,
        'lines': o.lines
            .map((l) => {
                  'id': l.id,
                  'productId': l.productId,
                  'variantId': l.variantId,
                  'productName': l.productName,
                  'productCode': l.productCode,
                  'unitName': l.unitName,
                  'qty': l.qty,
                  'unitPrice': l.unitPrice,
                  'discountAmount': l.discountAmount,
                  'lineTotal': l.lineTotal,
                  'lineNote': l.lineNote,
                  'returnedQty': l.returnedQty,
                  if (l.serialNumbers.isNotEmpty) 'serialNumbers': l.serialNumbers,
                  'durationMinutes': l.durationMinutes,
                  'billableMinutes': l.billableMinutes,
                  'serviceStartedAt': _dt(l.serviceStartedAt),
                  'serviceEndedAt': _dt(l.serviceEndedAt),
                  'servicePausedAt': _dt(l.servicePausedAt),
                  'servicePauseMinutes': l.servicePauseMinutes,
                  'warrantyMonths': l.warrantyMonths,
                  'warrantyExpiry': _dt(l.warrantyExpiry),
                  'toppingsJson': l.toppings.isEmpty
                      ? null
                      : jsonEncode(l.toppings.map((t) => t.toJson()).toList()),
                })
            .toList(),
      };

  static List<T> capList<T>(List<T> list) {
    if (list.length <= maxJobsPerKind) return list;
    return list.sublist(0, maxJobsPerKind);
  }
}
