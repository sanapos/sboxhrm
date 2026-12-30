/// Hồ sơ ngành + khu vực/bàn/phòng + phiên + gói buổi.
library;

import '../l10n/app_tr.dart';
import '../utils/pos_kiot_time_range.dart';
import 'dart:convert';
import '../utils/pos_server_clock.dart';

enum PosSellProfile {
  retail,
  salon,
  roomHourly,
  restaurant,
  gym,
  hotel;

  static PosSellProfile parse(String? raw) {
    final t = (raw ?? '').trim().toLowerCase();
    switch (t) {
      case 'salon':
      case '1':
        return PosSellProfile.salon;
      case 'roomhourly':
      case '2':
        return PosSellProfile.roomHourly;
      case 'restaurant':
      case '3':
        return PosSellProfile.restaurant;
      case 'gym':
      case '4':
        return PosSellProfile.gym;
      case 'hotel':
      case '5':
      case 'khachsan':
      case 'homestay':
      case 'luutru':
        return PosSellProfile.hotel;
      case 'retail':
      case '0':
      default:
        return PosSellProfile.retail;
    }
  }

  String get apiValue => switch (this) {
        PosSellProfile.retail => 'Retail',
        PosSellProfile.salon => 'Salon',
        PosSellProfile.roomHourly => 'RoomHourly',
        PosSellProfile.restaurant => 'Restaurant',
        PosSellProfile.gym => 'Gym',
        PosSellProfile.hotel => 'Hotel',
      };

  /// Tab catalog mẫu mặc định trên picker (null = Tất cả).
  String? get sampleCatalogKind => switch (this) {
        PosSellProfile.restaurant => 'Food',
        PosSellProfile.retail => 'Packaged',
        _ => null,
      };

  String get label => switch (this) {
        PosSellProfile.retail => 'Bán lẻ / Siêu thị',
        PosSellProfile.salon => 'Salon / Spa / Nail',
        PosSellProfile.roomHourly => 'Karaoke / Bi-a / Phòng giờ',
        PosSellProfile.restaurant => 'Nhà hàng / Cafe',
        PosSellProfile.gym => 'Gym / Yoga',
        PosSellProfile.hotel => 'Khách sạn / Lưu trú',
      };

  /// Gợi ý ngắn khi chọn ngành — hệ quả UI (sơ đồ, tính giờ, gói buổi).
  String get description => switch (this) {
        PosSellProfile.retail =>
          'Quầy bán: trái hàng hóa, phải hóa đơn. Quét mã, xuất kho, tạm tính.',
        PosSellProfile.salon =>
          'Sơ đồ ghế, dịch vụ. Tính giờ, tạm tính trước khi thanh toán.',
        PosSellProfile.roomHourly =>
          'Sơ đồ phòng, tính giờ theo phòng. Bắt buộc chọn phòng khi bán.',
        PosSellProfile.restaurant =>
          'Sơ đồ bàn, thực đơn, báo bếp. Tạm tính, hỏi số khách.',
        PosSellProfile.gym =>
          'Bán gói buổi, check-in trừ buổi. Không dùng sơ đồ bàn.',
        PosSellProfile.hotel =>
          'Sơ đồ phòng, nhận/trả phòng, folio tạm tính, dịch vụ kèm (minibar, giặt ủi).',
      };

  List<String> get featureHints => switch (this) {
        PosSellProfile.retail => const [
            'Hàng hóa + hóa đơn',
            'Quét mã vạch',
            'Xuất kho / tạm tính',
          ],
        PosSellProfile.salon => [
            'Sơ đồ ghế',
            'Gói liệu trình',
            trAs('Tạm tính', 'Phiếu tạm tính'),
          ],
        PosSellProfile.roomHourly => [
            'Sơ đồ phòng',
            'Phí mở + block phút',
            trAs('Tạm tính', 'Phiếu tạm tính'),
          ],
        PosSellProfile.restaurant => [
            'Sơ đồ bàn',
            'Báo bếp',
            trAs('Tạm tính', 'Phiếu tạm tính'),
          ],
        PosSellProfile.gym => const [
            'Thẻ tập / gói buổi',
            'Check-in trừ buổi',
            'Không sơ đồ',
          ],
        PosSellProfile.hotel => const [
            'Sơ đồ phòng',
            'Theo giờ / theo ngày',
            'Folio tạm tính',
          ],
      };

  /// Bàn / ghế / phòng — rỗng với bán lẻ và gym.
  String get resourceNoun => switch (this) {
        PosSellProfile.salon => 'ghế',
        PosSellProfile.roomHourly => 'phòng',
        PosSellProfile.hotel => 'phòng',
        PosSellProfile.restaurant => 'bàn',
        _ => '',
      };

  String get resourceNounPlural => switch (this) {
        PosSellProfile.salon => 'ghế',
        PosSellProfile.roomHourly => 'phòng',
        PosSellProfile.hotel => 'phòng',
        PosSellProfile.restaurant => 'bàn',
        _ => '',
      };

  String get floorTabLabel => switch (this) {
        PosSellProfile.salon => 'Sơ đồ ghế',
        PosSellProfile.roomHourly => 'Sơ đồ phòng',
        PosSellProfile.hotel => 'Sơ đồ phòng',
        PosSellProfile.restaurant => 'Sơ đồ bàn',
        _ => 'Sơ đồ',
      };

  /// Màn lịch đặt / hẹn theo ngành.
  String get bookingCalendarTitle => switch (this) {
        PosSellProfile.salon => 'Lịch hẹn',
        PosSellProfile.restaurant => 'Lịch đặt bàn',
        PosSellProfile.hotel => 'Lịch đặt phòng',
        PosSellProfile.roomHourly => 'Lịch phòng',
        _ => 'Lịch đặt',
      };

  String get bookActionLabel => switch (this) {
        PosSellProfile.salon => 'Đặt lịch',
        PosSellProfile.restaurant => 'Đặt bàn',
        PosSellProfile.hotel => 'Đặt phòng',
        PosSellProfile.roomHourly => 'Đặt phòng',
        _ => 'Đặt chỗ',
      };

  String get catalogTabLabel => switch (this) {
        PosSellProfile.salon => 'Dịch vụ',
        PosSellProfile.roomHourly => 'Dịch vụ',
        PosSellProfile.hotel => 'Dịch vụ',
        PosSellProfile.restaurant => 'Thực đơn',
        PosSellProfile.gym => 'Gói / dịch vụ',
        _ => 'Hàng hóa',
      };

  String get searchHint => switch (this) {
        PosSellProfile.salon => 'Tìm dịch vụ (F3)',
        PosSellProfile.roomHourly => 'Tìm dịch vụ (F3)',
        PosSellProfile.hotel => 'Tìm phòng / dịch vụ (F3)',
        // Ngắn: ô tìm trên thanh HĐ (máy ngang) chỉ ~200dp — «Tìm gói / dịc…» bị cắt.
        PosSellProfile.gym => 'Tìm gói (F3)',
        PosSellProfile.restaurant => 'Tìm món (F3)',
        _ => 'Tìm hàng (F3)',
      };

  String get floorSearchHint => switch (this) {
        PosSellProfile.salon => 'Tìm ghế',
        PosSellProfile.roomHourly => 'Tìm phòng',
        PosSellProfile.hotel => 'Tìm phòng',
        PosSellProfile.restaurant => 'Tìm bàn',
        _ => 'Tìm',
      };

  /// Tiêu đề cột phải trên màn bán (không gắn bàn/ghế/phòng).
  String get invoiceTitle => switch (this) {
        PosSellProfile.salon => 'Phiếu dịch vụ',
        PosSellProfile.roomHourly => 'Phiếu phòng',
        PosSellProfile.hotel => 'Folio phòng',
        PosSellProfile.restaurant => 'Phiếu bàn',
        _ => 'Hóa đơn',
      };

  /// Đơn vị đếm dòng trên giỏ: hàng / món / dịch vụ.
  String get lineUnit => switch (this) {
        PosSellProfile.salon => 'dịch vụ',
        PosSellProfile.roomHourly => 'dịch vụ',
        PosSellProfile.hotel => 'dịch vụ',
        PosSellProfile.restaurant => 'món',
        _ => 'hàng',
      };

  String get pickCatalogLabel => switch (this) {
        PosSellProfile.salon => 'Chọn dịch vụ',
        PosSellProfile.roomHourly => 'Chọn dịch vụ',
        PosSellProfile.hotel => 'Chọn dịch vụ',
        PosSellProfile.restaurant => 'Chọn món',
        PosSellProfile.gym => 'Chọn gói / dịch vụ',
        _ => 'Chọn hàng',
      };

  /// Cột trái trên bảng giỏ hàng.
  String get catalogColumnLabel => switch (this) {
        PosSellProfile.salon => 'Dịch vụ',
        PosSellProfile.roomHourly => 'Dịch vụ',
        PosSellProfile.hotel => 'Dịch vụ',
        PosSellProfile.restaurant => 'Món',
        PosSellProfile.gym => 'Gói / dịch vụ',
        _ => 'Sản phẩm',
      };

  String get emptyCartHint => switch (this) {
        PosSellProfile.salon => 'Tìm và thêm dịch vụ vào phiếu',
        PosSellProfile.roomHourly => 'Tìm và thêm dịch vụ vào phiếu phòng',
        PosSellProfile.hotel => 'Tìm và thêm dịch vụ vào folio',
        PosSellProfile.restaurant => 'Tìm và thêm món vào phiếu bàn',
        PosSellProfile.gym => 'Tìm và thêm gói / dịch vụ vào hóa đơn',
        _ => 'Tìm và thêm hàng hóa vào hóa đơn',
      };

  bool get usesFloorPlan =>
      this == PosSellProfile.restaurant ||
      this == PosSellProfile.salon ||
      this == PosSellProfile.roomHourly ||
      this == PosSellProfile.hotel;

  /// Đặt theo khung giờ / đêm — lịch hẹn, dịch vụ, NV (salon, KS, phòng giờ).
  bool get usesTimedBooking =>
      this == PosSellProfile.salon ||
      this == PosSellProfile.hotel ||
      this == PosSellProfile.roomHourly;

  /// Đặt bàn F&B cổ điển (giờ đến, số khách, gọi món trước).
  bool get usesClassicTableBooking => this == PosSellProfile.restaurant;

  /// Gán nhân viên khi đặt (salon/spa; phòng giờ có dịch vụ).
  bool get assignsServiceStaff =>
      this == PosSellProfile.salon || this == PosSellProfile.roomHourly;

  bool get usesKitchenNotify => this == PosSellProfile.restaurant;

  /// Loại hàng F&B (topping, nguyên vật liệu) — chỉ nhà hàng / cafe dùng.
  bool get usesFnbItemTypes => this == PosSellProfile.restaurant;

  /// Bán theo gói buổi / thẻ tập (spa, gym) — bán lẻ / F&B / phòng giờ không dùng.
  bool get usesSessionPackages =>
      this == PosSellProfile.salon || this == PosSellProfile.gym;

  bool get usesWarehouseSlip =>
      this == PosSellProfile.retail || this == PosSellProfile.gym;

  PosResourceKind get defaultResourceKind => switch (this) {
        PosSellProfile.salon => PosResourceKind.chair,
        PosSellProfile.roomHourly => PosResourceKind.room,
        PosSellProfile.hotel => PosResourceKind.room,
        PosSellProfile.restaurant => PosResourceKind.table,
        _ => PosResourceKind.other,
      };
}


enum PosServiceBillingMode {
  flat,
  perHour,
  perMinute,
  perSession,
  perBlock,
  perDay;

  static PosServiceBillingMode parse(String? raw) {
    switch ((raw ?? '').toLowerCase()) {
      case 'perhour':
        return PosServiceBillingMode.perHour;
      case 'perminute':
        return PosServiceBillingMode.perMinute;
      case 'persession':
        return PosServiceBillingMode.perSession;
      case 'perblock':
        return PosServiceBillingMode.perBlock;
      case 'perday':
        return PosServiceBillingMode.perDay;
      default:
        return PosServiceBillingMode.flat;
    }
  }

  String get apiValue => switch (this) {
        PosServiceBillingMode.flat => 'Flat',
        PosServiceBillingMode.perHour => 'PerHour',
        PosServiceBillingMode.perMinute => 'PerMinute',
        PosServiceBillingMode.perSession => 'PerSession',
        PosServiceBillingMode.perBlock => 'PerBlock',
        PosServiceBillingMode.perDay => 'PerDay',
      };

  String get label => switch (this) {
        PosServiceBillingMode.flat => 'Giá cố định',
        PosServiceBillingMode.perHour => 'Theo giờ',
        PosServiceBillingMode.perMinute => 'Theo phút',
        PosServiceBillingMode.perSession => 'Theo buổi / liệu trình',
        PosServiceBillingMode.perBlock => 'Theo block (karaoke / bi-a)',
        PosServiceBillingMode.perDay => 'Theo ngày (khách sạn)',
      };

  bool get isTimed =>
      this == PosServiceBillingMode.perHour ||
      this == PosServiceBillingMode.perMinute ||
      this == PosServiceBillingMode.perBlock ||
      this == PosServiceBillingMode.perDay;
}

enum PosResourceKind {
  chair,
  table,
  room,
  other;

  static PosResourceKind parse(String? raw) {
    switch ((raw ?? '').toLowerCase()) {
      case 'chair':
        return PosResourceKind.chair;
      case 'room':
        return PosResourceKind.room;
      case 'other':
        return PosResourceKind.other;
      default:
        return PosResourceKind.table;
    }
  }

  String get apiValue => switch (this) {
        PosResourceKind.chair => 'Chair',
        PosResourceKind.table => 'Table',
        PosResourceKind.room => 'Room',
        PosResourceKind.other => 'Other',
      };

  String get label => switch (this) {
        PosResourceKind.chair => 'Ghế',
        PosResourceKind.table => 'Bàn',
        PosResourceKind.room => 'Phòng',
        PosResourceKind.other => 'Khác',
      };
}

class PosStoreSellSettingsDto {
  PosStoreSellSettingsDto({
    required this.id,
    required this.sellProfile,
    this.defaultSellMode = 'quick',
    this.enableResources = false,
    this.enableHourlyBilling = false,
    this.enableSessionPacks = false,
    this.requireResourceOnSale = false,
    this.showFloorPlan = false,
    this.allowProvisionalBill = false,
    this.enableMultiDeviceDraftLock = false,
    this.promptGuestCountOnOpen = false,
    this.allowNegativeStock = false,
    this.enableCashierShift = false,
    this.enableQrTableOrder = false,
    this.enableQrOrderAutoPrint = true,
    this.reportDayStartHour = 0,
    this.defaultHourlyProductId,
    this.extraJson,
    this.loyaltyEnabled = true,
    this.loyaltyEarnPerAmount = 10000,
    this.loyaltyRedeemValue = 100,
    this.loyaltyMaxRedeemPercent = 100,
    this.loyaltyRefundRedeemOnReturn = false,
    this.enableStaffCommission = false,
    this.requireStaffOnService = false,
  });

  final String id;
  final PosSellProfile sellProfile;
  final String defaultSellMode;
  final bool enableResources;
  final bool enableHourlyBilling;
  final bool enableSessionPacks;
  final bool requireResourceOnSale;
  final bool showFloorPlan;
  final bool allowProvisionalBill;
  /// Khóa draft / «Lấy quyền» khi nhiều máy POS song song.
  final bool enableMultiDeviceDraftLock;
  /// Hỏi số khách khi mở bàn trống.
  final bool promptGuestCountOnOpen;
  /// Cho phép bán khi tồn khả dụng &lt; số cần (OnHand có thể âm).
  final bool allowNegativeStock;
  /// Ca thu ngân (mở/đóng két). Tắt mặc định.
  final bool enableCashierShift;
  /// QR order tại bàn. Tắt mặc định.
  final bool enableQrTableOrder;
  /// QR: tự in phiếu bếp khi khách gửi món. Tắt = thu ngân in thủ công.
  final bool enableQrOrderAutoPrint;
  /// Giờ bắt đầu ngày KD VN (0=nửa đêm UTC+7; &gt;0=ngày qua đêm).
  final int reportDayStartHour;
  bool get overnightReportEnabled => reportDayStartHour > 0;
  /// SP dịch vụ tính giờ mặc định khi mở bàn.
  final String? defaultHourlyProductId;
  final String? extraJson;
  /// ExtraJson.allowEditSaleTime — thu ngân chọn ngày/giờ trên màn thanh toán.
  bool get allowEditSaleTime {
    final raw = extraJson;
    if (raw == null || raw.trim().isEmpty) return false;
    try {
      final root = jsonDecode(raw);
      if (root is! Map) return false;
      if (root['allowEditSaleTime'] == true ||
          root['AllowEditSaleTime'] == true) {
        return true;
      }
      final sell = root['sell'] ?? root['Sell'];
      if (sell is Map) {
        return sell['allowEditSaleTime'] == true ||
            sell['AllowEditSaleTime'] == true;
      }
    } catch (_) {}
    return false;
  }

  /// ExtraJson.offlineSale — cho bán offline khi mất mạng (mặc định TẮT) + số giờ tối đa.
  Map<String, dynamic> get _offlineSale {
    final raw = extraJson;
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final root = jsonDecode(raw);
      if (root is Map && root['offlineSale'] is Map) {
        return Map<String, dynamic>.from(root['offlineSale'] as Map);
      }
    } catch (_) {}
    return const {};
  }

  bool get offlineSaleEnabled => _offlineSale['enabled'] == true;
  int get offlineSaleMaxHours => (_offlineSale['maxHours'] as num?)?.toInt() ?? 8;

  static String mergeOfflineSale(String? existing, {required bool enabled, required int maxHours}) {
    Map<String, dynamic> root = {};
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existing);
        if (decoded is Map) root = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    root['offlineSale'] = {'enabled': enabled, 'maxHours': maxHours};
    return jsonEncode(root);
  }

  /// Nút phụ dưới hóa đơn (cửa hàng chọn trong Thiết lập SBOX › Màn hình bán hàng):
  /// 'auto' = theo ngành (bán lẻ / gym: Báo kho, nhà hàng: Báo chế biến), 'warehouse' = Báo kho,
  /// 'kitchen' = Báo chế biến (karaoke, salon… cũng dùng được), 'none' = không hiện.
  String get invoiceActionButton {
    final raw = extraJson;
    if (raw == null || raw.trim().isEmpty) return 'auto';
    try {
      final root = jsonDecode(raw);
      if (root is Map) {
        final v = root['invoiceActionButton']?.toString();
        if (v == 'warehouse' || v == 'kitchen' || v == 'none') return v!;
      }
    } catch (_) {}
    return 'auto';
  }

  /// Hiện nút «Báo chế biến» (gửi bếp / bar, tạo phiên order) — theo lựa chọn, mặc định theo ngành.
  bool get kitchenNotifyEnabled => switch (invoiceActionButton) {
        'kitchen' => true,
        'warehouse' || 'none' => false,
        _ => sellProfile.usesKitchenNotify,
      };

  /// Hiện nút «Báo kho» (phiếu xuất kho) — theo lựa chọn, mặc định theo ngành.
  bool get warehouseSlipEnabled => switch (invoiceActionButton) {
        'warehouse' => true,
        'kitchen' || 'none' => false,
        _ => sellProfile.usesWarehouseSlip,
      };

  static String mergeInvoiceActionButton(String? existing, String value) {
    Map<String, dynamic> root = {};
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existing);
        if (decoded is Map) root = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    if (value == 'auto') {
      root.remove('invoiceActionButton');
    } else {
      root['invoiceActionButton'] = value;
    }
    return jsonEncode(root);
  }

  /// ExtraJson.autoStartTimedOnPick — chọn món tính giờ (bi-a, giờ phòng…) là đồng hồ dòng
  /// chạy ngay. Mặc định BẬT; tắt thì dòng chờ bấm «Bắt đầu» như trước.
  bool get autoStartTimedOnPick {
    final raw = extraJson;
    if (raw == null || raw.trim().isEmpty) return true;
    try {
      final root = jsonDecode(raw);
      if (root is Map) return root['autoStartTimedOnPick'] != false;
    } catch (_) {}
    return true;
  }

  static String mergeAutoStartTimedOnPick(String? existing, bool value) {
    Map<String, dynamic> root = {};
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existing);
        if (decoded is Map) root = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    root['autoStartTimedOnPick'] = value;
    return jsonEncode(root);
  }

  static String mergeAllowEditSaleTime(String? existing, bool value) {
    Map<String, dynamic> root = {};
    if (existing != null && existing.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(existing);
        if (decoded is Map) root = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    root['allowEditSaleTime'] = value;
    root.remove('AllowEditSaleTime');
    return jsonEncode(root);
  }

  /// Tích / đổi điểm — mỗi cửa hàng tự cấu hình.
  final bool loyaltyEnabled;
  /// Số tiền (đ) để được 1 điểm. 0 = không tích.
  final double loyaltyEarnPerAmount;
  /// 1 điểm = bao nhiêu đồng giảm giá. 0 = không đổi.
  final double loyaltyRedeemValue;
  /// Tối đa % đơn (sau voucher) được trả bằng điểm.
  final double loyaltyMaxRedeemPercent;
  /// Trả hàng: hoàn lại điểm khách đã đổi trên đơn theo tỷ lệ hàng trả.
  final bool loyaltyRefundRedeemOnReturn;
  /// Gán NV làm dịch vụ / thành phần combo để tính hoa hồng.
  final bool enableStaffCommission;
  /// Bắt buộc chọn NV trên dịch vụ khi thanh toán.
  final bool requireStaffOnService;

  /// Đọc thiết lập bán của cửa hàng đang đăng nhập — đồng thời cập nhật giờ cắt ngày qua đêm cho bộ lọc thời gian.
  factory PosStoreSellSettingsDto.fromJson(Map<String, dynamic> json) {
    final dto = PosStoreSellSettingsDto._fromJson(json);
    posBusinessDayStartHour = dto.reportDayStartHour.clamp(0, 23);
    return dto;
  }

  factory PosStoreSellSettingsDto._fromJson(Map<String, dynamic> json) =>
      PosStoreSellSettingsDto(
        id: (json['id'] ?? json['Id'] ?? '').toString(),
        sellProfile: PosSellProfile.parse(
            (json['sellProfile'] ?? json['SellProfile'])?.toString()),
        defaultSellMode:
            (json['defaultSellMode'] ?? json['DefaultSellMode'] ?? 'quick')
                .toString(),
        enableResources: json['enableResources'] == true ||
            json['EnableResources'] == true,
        enableHourlyBilling: json['enableHourlyBilling'] == true ||
            json['EnableHourlyBilling'] == true,
        enableSessionPacks: json['enableSessionPacks'] == true ||
            json['EnableSessionPacks'] == true,
        requireResourceOnSale: json['requireResourceOnSale'] == true ||
            json['RequireResourceOnSale'] == true,
        showFloorPlan:
            json['showFloorPlan'] == true || json['ShowFloorPlan'] == true,
        allowProvisionalBill: json['allowProvisionalBill'] == true ||
            json['AllowProvisionalBill'] == true,
        enableMultiDeviceDraftLock:
            json['enableMultiDeviceDraftLock'] == true ||
                json['EnableMultiDeviceDraftLock'] == true,
        promptGuestCountOnOpen: json['promptGuestCountOnOpen'] == true ||
            json['PromptGuestCountOnOpen'] == true,
        allowNegativeStock: json['allowNegativeStock'] == true ||
            json['AllowNegativeStock'] == true,
        enableCashierShift: json['enableCashierShift'] == true ||
            json['EnableCashierShift'] == true,
        enableQrTableOrder: json['enableQrTableOrder'] == true ||
            json['EnableQrTableOrder'] == true,
        enableQrOrderAutoPrint: json['enableQrOrderAutoPrint'] != false &&
            json['EnableQrOrderAutoPrint'] != false,
        reportDayStartHour: () {
          final v = json['reportDayStartHour'] ?? json['ReportDayStartHour'];
          if (v is int) return v.clamp(0, 23);
          return int.tryParse('$v')?.clamp(0, 23) ?? 0;
        }(),
        defaultHourlyProductId: (json['defaultHourlyProductId'] ??
                json['DefaultHourlyProductId'])
            ?.toString(),
        extraJson: (json['extraJson'] ?? json['ExtraJson'])?.toString(),
        loyaltyEnabled: json['loyaltyEnabled'] != false &&
            json['LoyaltyEnabled'] != false,
        loyaltyEarnPerAmount: _loyaltyNum(
            json['loyaltyEarnPerAmount'] ?? json['LoyaltyEarnPerAmount'],
            10000),
        loyaltyRedeemValue: _loyaltyNum(
            json['loyaltyRedeemValue'] ?? json['LoyaltyRedeemValue'], 100),
        loyaltyMaxRedeemPercent: () {
          final v = _loyaltyNum(
              json['loyaltyMaxRedeemPercent'] ??
                  json['LoyaltyMaxRedeemPercent'],
              100);
          return v.clamp(1, 100).toDouble();
        }(),
        loyaltyRefundRedeemOnReturn: json['loyaltyRefundRedeemOnReturn'] == true ||
            json['LoyaltyRefundRedeemOnReturn'] == true,
        enableStaffCommission: json['enableStaffCommission'] == true ||
            json['EnableStaffCommission'] == true,
        requireStaffOnService: json['requireStaffOnService'] == true ||
            json['RequireStaffOnService'] == true,
      );

  static double _loyaltyNum(dynamic v, double fallback) {
    if (v is num) return v.toDouble();
    return double.tryParse('$v') ?? fallback;
  }

  Map<String, dynamic> toSaveBody({bool applyProfileDefaults = true}) {
    // Luôn gửi đủ cờ + tên ngành (string) để server không phụ thuộc enum-bind.
    return {
      'sellProfile': sellProfile.apiValue,
      'defaultSellMode': defaultSellMode,
      'enableResources': enableResources,
      'enableHourlyBilling': enableHourlyBilling,
      'enableSessionPacks': enableSessionPacks,
      'requireResourceOnSale': requireResourceOnSale,
      'showFloorPlan': showFloorPlan,
      'allowProvisionalBill': allowProvisionalBill,
      'enableMultiDeviceDraftLock': enableMultiDeviceDraftLock,
      'promptGuestCountOnOpen': promptGuestCountOnOpen,
      'allowNegativeStock': allowNegativeStock,
      'enableCashierShift': enableCashierShift,
      'enableQrTableOrder': enableQrTableOrder,
      'enableQrOrderAutoPrint': enableQrOrderAutoPrint,
      'reportDayStartHour': reportDayStartHour.clamp(0, 23),
      'defaultHourlyProductId': defaultHourlyProductId,
      'setDefaultHourlyProductId': true,
      if (extraJson != null) 'extraJson': extraJson,
      'loyaltyEnabled': loyaltyEnabled,
      'loyaltyEarnPerAmount': loyaltyEarnPerAmount,
      'loyaltyRedeemValue': loyaltyRedeemValue,
      'loyaltyMaxRedeemPercent': loyaltyMaxRedeemPercent.clamp(1, 100),
      'loyaltyRefundRedeemOnReturn': loyaltyRefundRedeemOnReturn,
      'enableStaffCommission': enableStaffCommission,
      'requireStaffOnService': requireStaffOnService,
      'applyProfileDefaults': applyProfileDefaults,
    };
  }

  /// ExtraJson.manualFlags — tùy chọn theo ngành cửa hàng đã tự chỉnh (máy chủ ghi khi lưu thường).
  Set<String> get manualFlags {
    final raw = extraJson;
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final root = jsonDecode(raw);
      final list = root is Map ? root['manualFlags'] : null;
      if (list is List) return {for (final e in list) if (e is String && e.isNotEmpty) e};
    } catch (_) {}
    return const {};
  }

  /// Tùy chọn mà ngành đặt sẵn (bool = 0/1) — PHẢI giống `PosSellProfileDefaults.Preferences` trên máy chủ.
  /// Ngành không đặt khóa nào thì đổi ngành không đụng khóa đó.
  static Map<String, int> profilePreferenceDefaults(PosSellProfile p) => switch (p) {
        PosSellProfile.retail => const {'allowProvisionalBill': 1, 'enableMultiDeviceDraftLock': 0, 'promptGuestCountOnOpen': 0},
        PosSellProfile.salon => const {
            'allowProvisionalBill': 1,
            'enableMultiDeviceDraftLock': 1,
            'promptGuestCountOnOpen': 0,
            'enableStaffCommission': 1,
          },
        PosSellProfile.roomHourly => const {'allowProvisionalBill': 1, 'enableMultiDeviceDraftLock': 1, 'promptGuestCountOnOpen': 0},
        // F&B: tạm tính, khóa đơn nhiều máy, hỏi số khách (báo bếp: nút «Theo ngành» = Báo chế biến).
        PosSellProfile.restaurant => const {'allowProvisionalBill': 1, 'enableMultiDeviceDraftLock': 1, 'promptGuestCountOnOpen': 1},
        PosSellProfile.gym => const {'allowProvisionalBill': 0, 'enableMultiDeviceDraftLock': 0, 'promptGuestCountOnOpen': 0},
        PosSellProfile.hotel => const {
            'allowProvisionalBill': 1,
            'enableMultiDeviceDraftLock': 1,
            'promptGuestCountOnOpen': 1,
            'reportDayStartHour': 12,
          },
      };

  /// Giá trị khi ngành không nói gì (cửa hàng mới tạo) — giống `Baseline` máy chủ.
  static const _prefBaseline = {
    'allowProvisionalBill': 1,
    'enableMultiDeviceDraftLock': 0,
    'promptGuestCountOnOpen': 0,
    'enableStaffCommission': 0,
    'reportDayStartHour': 0,
  };

  Map<String, int> get _prefValues => {
        'allowProvisionalBill': allowProvisionalBill ? 1 : 0,
        'enableMultiDeviceDraftLock': enableMultiDeviceDraftLock ? 1 : 0,
        'promptGuestCountOnOpen': promptGuestCountOnOpen ? 1 : 0,
        'enableStaffCommission': enableStaffCommission ? 1 : 0,
        'reportDayStartHour': reportDayStartHour,
      };

  /// Cửa hàng đã tự chỉnh tùy chọn [key]: có trong [manualFlags], hoặc (cửa hàng cũ chưa có danh sách) giá trị
  /// đang dùng khác mặc định của ngành hiện tại.
  bool isPreferenceManual(String key) {
    if (manualFlags.contains(key)) return true;
    final now = _prefValues[key];
    if (now == null) return false;
    final expected = profilePreferenceDefaults(sellProfile)[key] ?? _prefBaseline[key];
    return now != expected;
  }

  /// Mặc định theo ngành — PHẢI giống PosSellProfileDefaults.Apply trên máy chủ: app gửi kèm các cờ này khi đổi
  /// ngành nên giá trị ở đây mới là giá trị được lưu (UI phản hồi ngay khi đổi ngành).
  /// Cấu trúc (sơ đồ, bàn / phòng, tính giờ, gói buổi) luôn theo ngành mới; tùy chọn (tạm tính, khóa đơn nhiều máy,
  /// hỏi số khách, hoa hồng, giờ chốt ngày) chỉ đổi khi cửa hàng chưa tự chỉnh ([isPreferenceManual]).
  PosStoreSellSettingsDto withProfileDefaults(PosSellProfile profile) {
    final prefs = <String, int>{};
    profilePreferenceDefaults(profile).forEach((key, value) {
      if (!isPreferenceManual(key)) prefs[key] = value;
    });
    bool? flag(String key) => prefs.containsKey(key) ? prefs[key] != 0 : null;
    final structured = switch (profile) {
      PosSellProfile.retail => copyWith(
          enableResources: false,
          enableHourlyBilling: false,
          enableSessionPacks: false,
          requireResourceOnSale: false,
          showFloorPlan: false,
        ),
      PosSellProfile.salon => copyWith(
          enableResources: true,
          enableHourlyBilling: true,
          enableSessionPacks: true,
          requireResourceOnSale: false,
          showFloorPlan: true,
        ),
      PosSellProfile.roomHourly || PosSellProfile.hotel => copyWith(
          enableResources: true,
          enableHourlyBilling: true,
          enableSessionPacks: false,
          requireResourceOnSale: true,
          showFloorPlan: true,
        ),
      PosSellProfile.restaurant => copyWith(
          enableResources: true,
          enableHourlyBilling: false,
          enableSessionPacks: false,
          requireResourceOnSale: false,
          showFloorPlan: true,
        ),
      PosSellProfile.gym => copyWith(
          enableResources: false,
          enableHourlyBilling: false,
          enableSessionPacks: true,
          requireResourceOnSale: false,
          showFloorPlan: false,
        ),
    };
    return structured.copyWith(
      sellProfile: profile,
      allowProvisionalBill: flag('allowProvisionalBill'),
      enableMultiDeviceDraftLock: flag('enableMultiDeviceDraftLock'),
      promptGuestCountOnOpen: flag('promptGuestCountOnOpen'),
      enableStaffCommission: flag('enableStaffCommission'),
      reportDayStartHour: prefs['reportDayStartHour'],
    );
  }

  PosStoreSellSettingsDto copyWith({
    PosSellProfile? sellProfile,
    String? defaultSellMode,
    bool? enableResources,
    bool? enableHourlyBilling,
    bool? enableSessionPacks,
    bool? requireResourceOnSale,
    bool? showFloorPlan,
    bool? allowProvisionalBill,
    bool? enableMultiDeviceDraftLock,
    bool? promptGuestCountOnOpen,
    bool? allowNegativeStock,
    bool? enableCashierShift,
    bool? enableQrTableOrder,
    bool? enableQrOrderAutoPrint,
    int? reportDayStartHour,
    String? defaultHourlyProductId,
    bool clearDefaultHourlyProductId = false,
    String? extraJson,
    bool? loyaltyEnabled,
    double? loyaltyEarnPerAmount,
    double? loyaltyRedeemValue,
    double? loyaltyMaxRedeemPercent,
    bool? loyaltyRefundRedeemOnReturn,
    bool? enableStaffCommission,
    bool? requireStaffOnService,
  }) =>
      PosStoreSellSettingsDto(
        id: id,
        sellProfile: sellProfile ?? this.sellProfile,
        defaultSellMode: defaultSellMode ?? this.defaultSellMode,
        enableResources: enableResources ?? this.enableResources,
        enableHourlyBilling: enableHourlyBilling ?? this.enableHourlyBilling,
        enableSessionPacks: enableSessionPacks ?? this.enableSessionPacks,
        requireResourceOnSale:
            requireResourceOnSale ?? this.requireResourceOnSale,
        showFloorPlan: showFloorPlan ?? this.showFloorPlan,
        allowProvisionalBill: allowProvisionalBill ?? this.allowProvisionalBill,
        enableMultiDeviceDraftLock:
            enableMultiDeviceDraftLock ?? this.enableMultiDeviceDraftLock,
        promptGuestCountOnOpen:
            promptGuestCountOnOpen ?? this.promptGuestCountOnOpen,
        allowNegativeStock: allowNegativeStock ?? this.allowNegativeStock,
        enableCashierShift: enableCashierShift ?? this.enableCashierShift,
        enableQrTableOrder: enableQrTableOrder ?? this.enableQrTableOrder,
        enableQrOrderAutoPrint:
            enableQrOrderAutoPrint ?? this.enableQrOrderAutoPrint,
        reportDayStartHour: reportDayStartHour ?? this.reportDayStartHour,
        defaultHourlyProductId: clearDefaultHourlyProductId
            ? null
            : (defaultHourlyProductId ?? this.defaultHourlyProductId),
        extraJson: extraJson ?? this.extraJson,
        loyaltyEnabled: loyaltyEnabled ?? this.loyaltyEnabled,
        loyaltyEarnPerAmount:
            loyaltyEarnPerAmount ?? this.loyaltyEarnPerAmount,
        loyaltyRedeemValue: loyaltyRedeemValue ?? this.loyaltyRedeemValue,
        loyaltyMaxRedeemPercent:
            loyaltyMaxRedeemPercent ?? this.loyaltyMaxRedeemPercent,
        loyaltyRefundRedeemOnReturn:
            loyaltyRefundRedeemOnReturn ?? this.loyaltyRefundRedeemOnReturn,
        enableStaffCommission:
            enableStaffCommission ?? this.enableStaffCommission,
        requireStaffOnService:
            requireStaffOnService ?? this.requireStaffOnService,
      );
}

class PosServiceAreaDto {
  PosServiceAreaDto({
    required this.id,
    required this.name,
    this.code,
    this.sortOrder = 0,
    this.areaType,
    this.isActive = true,
  });

  final String id;
  final String name;
  final String? code;
  final int sortOrder;
  final String? areaType;
  final bool isActive;

  factory PosServiceAreaDto.fromJson(Map<String, dynamic> json) =>
      PosServiceAreaDto(
        id: (json['id'] ?? json['Id'] ?? '').toString(),
        name: (json['name'] ?? json['Name'] ?? '').toString(),
        code: (json['code'] ?? json['Code'])?.toString(),
        sortOrder: (json['sortOrder'] ?? json['SortOrder'] as num?)?.toInt() ?? 0,
        areaType: (json['areaType'] ?? json['AreaType'])?.toString(),
        isActive: json['isActive'] != false && json['IsActive'] != false,
      );
}

/// Hóa đơn của một bàn đang giữ trên máy lúc mất mạng. [total] cộng tiền các dòng như máy chủ tính cho sơ đồ.
typedef PosFloorLocalTable = ({
  String sessionId,
  String? orderId,
  DateTime? startedAt,
  int guests,
  double total,
  int lines,
  int kitchen,
});

class PosServiceResourceDto {
  PosServiceResourceDto({
    required this.id,
    required this.areaId,
    required this.areaName,
    required this.code,
    required this.name,
    required this.resourceKind,
    this.capacity = 1,
    this.sortOrder = 0,
    this.defaultHourlyRate,
    this.defaultServiceProductId,
    this.isActive = true,
    this.occupancyStatus = 'Free',
    this.openSessionId,
    this.openOrderId,
    this.sessionStartedAt,
    this.elapsedMinutes = 0,
    this.subtotal = 0,
    this.lineCount = 0,
    this.pendingKitchenCount = 0,
    this.guestCount = 0,
    this.billRequested = false,
    this.needsCleaning = false,
    this.orderNo,
    this.layoutX,
    this.layoutY,
    this.layoutW = 120,
    this.layoutH = 100,
    this.reservationId,
    this.reservationCustomerName,
    this.reservationPhone,
    this.reservationGuestCount = 0,
    this.reservationPreOrderCount = 0,
    this.reservationReservedAt,
    this.reservationReservedUntil,
    this.lockedByDeviceId,
    this.lockedByDeviceName,
    this.lockedByDisplayName,
    this.lockExpiresAt,
    this.tableSessionOpen = false,
    this.hasParkedBill = false,
    this.accumulatedPauseMinutes = 0,
    this.pausedAt,
    this.reservationDepositPaid = 0,
    this.reservationDepositAmount = 0,
    this.reservationDepositStatus,
    this.draftBillCount = 1,
    this.draftBills = const [],
    this.timerEndsAt,
    this.timerName,
    this.timerAlertBeforeMinutes = 5,
    this.billingLockedAt,
    this.pauseLog,
  });

  final String id;
  final String areaId;
  final String areaName;
  final String code;
  final String name;
  final PosResourceKind resourceKind;
  final int capacity;
  final int sortOrder;
  final double? defaultHourlyRate;
  final String? defaultServiceProductId;
  final bool isActive;
  final String occupancyStatus;
  final String? openSessionId;
  final String? openOrderId;
  final DateTime? sessionStartedAt;
  final int elapsedMinutes;
  final double subtotal;
  final int lineCount;
  final int pendingKitchenCount;
  final int guestCount;
  final bool billRequested;
  final bool needsCleaning;
  final String? orderNo;
  final double? layoutX;
  final double? layoutY;
  final double layoutW;
  final double layoutH;
  final String? reservationId;
  final String? reservationCustomerName;
  final String? reservationPhone;
  final int reservationGuestCount;
  final int reservationPreOrderCount;
  final DateTime? reservationReservedAt;
  final DateTime? reservationReservedUntil;
  final String? lockedByDeviceId;
  final String? lockedByDeviceName;
  final String? lockedByDisplayName;
  final DateTime? lockExpiresAt;
  /// Máy đang giữ khóa sửa đơn (đang mở bàn thật).
  final bool tableSessionOpen;
  /// Còn phiên/đơn nhưng đã nhả khóa (tạm rời sơ đồ).
  final bool hasParkedBill;
  /// Tổng phút tạm dừng đã chốt (resume).
  final int accumulatedPauseMinutes;
  /// Đang pause — mốc bắt đầu khoảng pause hiện tại.
  final DateTime? pausedAt;
  final double reservationDepositPaid;
  final double reservationDepositAmount;
  final String? reservationDepositStatus;
  final int draftBillCount;
  final List<PosResourceDraftBillDto> draftBills;
  /// Gói giờ đang chạy hết lúc (UTC) — ô bàn đếm ngược / báo hết giờ.
  final DateTime? timerEndsAt;
  final String? timerName;
  final int timerAlertBeforeMinutes;
  /// Đã chốt tiền giờ lúc (UTC) — đồng hồ dừng, tiền giờ không tăng.
  final DateTime? billingLockedAt;

  /// Nhật ký tạm dừng phiên («giâyBắtĐầu-giâyKếtThúc;…») — trừ đúng phần dừng của từng dòng giờ.
  final String? pauseLog;
  bool get isBillingLocked => billingLockedAt != null;

  bool get hasActiveLock => tableSessionOpen;

  bool isLockedByDevice(String? deviceId) {
    if (!hasActiveLock) return false;
    final mine = (deviceId ?? '').trim().toLowerCase();
    final theirs = (lockedByDeviceId ?? '').trim().toLowerCase();
    return mine.isNotEmpty && theirs.isNotEmpty && mine == theirs;
  }

  String? lockBadgeForDevice(String? deviceId) {
    if (!hasActiveLock) return null;
    if (isLockedByDevice(deviceId)) return 'Bạn giữ';
    final device = (lockedByDeviceName ?? '').trim();
    if (device.isNotEmpty) return device;
    final who = (lockedByDisplayName ?? '').trim();
    if (who.isNotEmpty) return who;
    return 'Máy khác';
  }

  /// Đang có người sửa đơn (khóa còn hiệu lực).
  bool get isActivelyOpen => tableSessionOpen;

  /// Máy khác (không phải [deviceId]) đang giữ khóa sửa.
  bool isLockedByOtherDevice(String? deviceId) =>
      tableSessionOpen && !isLockedByDevice(deviceId);

  /// Còn đơn/phiên nhưng không ai đang sửa — đã về sơ đồ.
  bool get isParked =>
      hasParkedBill ||
      occupancyStatus.toLowerCase() == 'parked' ||
      (hasOpenSession && !tableSessionOpen && !isFree && !isReserved);

  /// Đang dùng thật: có món / tạm dừng / xin TT (và đang sửa hoặc có món).
  bool get isOccupied {
    final s = occupancyStatus.toLowerCase();
    return s == 'occupied' || s == 'paused' || s == 'billrequested';
  }

  /// Đã mở phiên, đang chọn món (có khóa).
  bool get isHolding => occupancyStatus.toLowerCase() == 'holding';

  bool get isReserved => occupancyStatus.toLowerCase() == 'reserved';

  bool get hasReservation => (reservationId ?? '').isNotEmpty;

  /// Có lịch đặt và chưa có món — hiện ĐẶT, không mở khách vãng lai.
  bool get showReservedOnFloor =>
      isReserved || (hasReservation && lineCount <= 0);

  bool get isFree => occupancyStatus.toLowerCase() == 'free';
  bool get isDirty => occupancyStatus.toLowerCase() == 'dirty' || needsCleaning;
  bool get isPaused => occupancyStatus.toLowerCase() == 'paused';
  bool get isBillRequested =>
      occupancyStatus.toLowerCase() == 'billrequested' || billRequested;

  bool get hasOpenSession =>
      openSessionId != null && openSessionId!.isNotEmpty;

  bool get hasFloorLayout => layoutX != null && layoutY != null;

  /// Máy này vừa TT / trả bàn — tô trống ngay, không chờ GET sơ đồ.
  PosServiceResourceDto asLocallyFreed() => PosServiceResourceDto(
        id: id,
        areaId: areaId,
        areaName: areaName,
        code: code,
        name: name,
        resourceKind: resourceKind,
        capacity: capacity,
        sortOrder: sortOrder,
        defaultHourlyRate: defaultHourlyRate,
        defaultServiceProductId: defaultServiceProductId,
        isActive: isActive,
        occupancyStatus: needsCleaning ? 'Dirty' : 'Free',
        openSessionId: null,
        openOrderId: null,
        sessionStartedAt: null,
        elapsedMinutes: 0,
        subtotal: 0,
        lineCount: 0,
        pendingKitchenCount: 0,
        guestCount: 0,
        billRequested: false,
        needsCleaning: needsCleaning,
        orderNo: null,
        layoutX: layoutX,
        layoutY: layoutY,
        layoutW: layoutW,
        layoutH: layoutH,
        reservationId: reservationId,
        reservationCustomerName: reservationCustomerName,
        reservationPhone: reservationPhone,
        reservationGuestCount: reservationGuestCount,
        reservationPreOrderCount: reservationPreOrderCount,
        reservationReservedAt: reservationReservedAt,
        reservationReservedUntil: reservationReservedUntil,
        lockedByDeviceId: null,
        lockedByDeviceName: null,
        lockedByDisplayName: null,
        lockExpiresAt: null,
        tableSessionOpen: false,
        hasParkedBill: false,
        accumulatedPauseMinutes: 0,
        pausedAt: null,
        reservationDepositPaid: reservationDepositPaid,
        reservationDepositAmount: reservationDepositAmount,
        reservationDepositStatus: reservationDepositStatus,
        timerEndsAt: timerEndsAt,
        timerName: timerName,
        timerAlertBeforeMinutes: timerAlertBeforeMinutes,
        billingLockedAt: billingLockedAt,
        pauseLog: pauseLog,
      );

  /// Bàn mở trên máy này lúc mất mạng (máy chủ chưa biết) — sơ đồ hiện «đang dùng».
  PosServiceResourceDto asOfflineHeld({
    required String sessionId,
    String? orderId,
    DateTime? startedAt,
    int guests = 1,
    String? deviceId,
  }) =>
      PosServiceResourceDto(
        id: id,
        areaId: areaId,
        areaName: areaName,
        code: code,
        name: name,
        resourceKind: resourceKind,
        capacity: capacity,
        sortOrder: sortOrder,
        defaultHourlyRate: defaultHourlyRate,
        defaultServiceProductId: defaultServiceProductId,
        isActive: isActive,
        occupancyStatus: 'Occupied',
        openSessionId: sessionId,
        openOrderId: orderId,
        sessionStartedAt: startedAt,
        elapsedMinutes: 0,
        subtotal: 0,
        lineCount: 0,
        pendingKitchenCount: 0,
        guestCount: guests,
        billRequested: false,
        needsCleaning: needsCleaning,
        orderNo: null,
        layoutX: layoutX,
        layoutY: layoutY,
        layoutW: layoutW,
        layoutH: layoutH,
        reservationId: reservationId,
        reservationCustomerName: reservationCustomerName,
        reservationPhone: reservationPhone,
        reservationGuestCount: reservationGuestCount,
        reservationPreOrderCount: reservationPreOrderCount,
        reservationReservedAt: reservationReservedAt,
        reservationReservedUntil: reservationReservedUntil,
        lockedByDeviceId: deviceId,
        lockedByDeviceName: deviceId == null ? null : 'Máy này (offline)',
        lockedByDisplayName: null,
        lockExpiresAt: null,
        tableSessionOpen: true,
        hasParkedBill: false,
        accumulatedPauseMinutes: 0,
        pausedAt: null,
        reservationDepositPaid: reservationDepositPaid,
        reservationDepositAmount: reservationDepositAmount,
        reservationDepositStatus: reservationDepositStatus,
        timerEndsAt: timerEndsAt,
        timerName: timerName,
        timerAlertBeforeMinutes: timerAlertBeforeMinutes,
        billingLockedAt: billingLockedAt,
        pauseLog: pauseLog,
      );

  PosServiceResourceDto copyWith({
    double? layoutX,
    double? layoutY,
    double? layoutW,
    double? layoutH,
    double? subtotal,
    int? lineCount,
    int? pendingKitchenCount,
  }) =>
      PosServiceResourceDto(
        draftBills: draftBills,
        draftBillCount: draftBillCount,
        id: id,
        areaId: areaId,
        areaName: areaName,
        code: code,
        name: name,
        resourceKind: resourceKind,
        capacity: capacity,
        sortOrder: sortOrder,
        defaultHourlyRate: defaultHourlyRate,
        defaultServiceProductId: defaultServiceProductId,
        isActive: isActive,
        occupancyStatus: occupancyStatus,
        openSessionId: openSessionId,
        openOrderId: openOrderId,
        sessionStartedAt: sessionStartedAt,
        elapsedMinutes: elapsedMinutes,
        subtotal: subtotal ?? this.subtotal,
        lineCount: lineCount ?? this.lineCount,
        pendingKitchenCount: pendingKitchenCount ?? this.pendingKitchenCount,
        guestCount: guestCount,
        billRequested: billRequested,
        needsCleaning: needsCleaning,
        orderNo: orderNo,
        layoutX: layoutX ?? this.layoutX,
        layoutY: layoutY ?? this.layoutY,
        layoutW: layoutW ?? this.layoutW,
        layoutH: layoutH ?? this.layoutH,
        reservationId: reservationId,
        reservationCustomerName: reservationCustomerName,
        reservationPhone: reservationPhone,
        reservationGuestCount: reservationGuestCount,
        reservationPreOrderCount: reservationPreOrderCount,
        reservationReservedAt: reservationReservedAt,
        reservationReservedUntil: reservationReservedUntil,
        lockedByDeviceId: lockedByDeviceId,
        lockedByDeviceName: lockedByDeviceName,
        lockedByDisplayName: lockedByDisplayName,
        lockExpiresAt: lockExpiresAt,
        tableSessionOpen: tableSessionOpen,
        hasParkedBill: hasParkedBill,
        accumulatedPauseMinutes: accumulatedPauseMinutes,
        pausedAt: pausedAt,
        reservationDepositPaid: reservationDepositPaid,
        reservationDepositAmount: reservationDepositAmount,
        reservationDepositStatus: reservationDepositStatus,
        timerEndsAt: timerEndsAt,
        timerName: timerName,
        timerAlertBeforeMinutes: timerAlertBeforeMinutes,
        billingLockedAt: billingLockedAt,
        pauseLog: pauseLog,
      );

  String get elapsedLabel {
    final mins = liveElapsedMinutes;
    if (mins <= 0) return '';
    final h = mins ~/ 60;
    final m = mins % 60;
    // Bàn mở quá 1 ngày (quên đóng): «13 ngày 13h» thay vì «325h12p» khó đọc.
    if (h >= 24) {
      final d = h ~/ 24;
      final rh = h % 24;
      return rh > 0 ? '$d ngày ${rh}h' : '$d ngày';
    }
    // Có «p» ở cuối như «45p»: «22h10» trước đây đọc như giờ đồng hồ 22:10 thay vì đã ngồi 22 tiếng 10 phút.
    if (h > 0) return '${h}h${m.toString().padLeft(2, '0')}p';
    return '${m}p';
  }

  /// Thời gian sử dụng thực — trừ pause; đóng băng khi đang tạm dừng.
  int get liveElapsedMinutes {
    if (sessionStartedAt == null || lineCount <= 0) return 0;
    if (isPaused && pausedAt == null && elapsedMinutes > 0) {
      return elapsedMinutes;
    }
    return PosServiceBillingCalc.elapsedMinutes(
      sessionStartedAt!,
      null,
      accumulatedPauseMinutes: accumulatedPauseMinutes,
      pausedAt: isPaused ? pausedAt : null,
    );
  }

  factory PosServiceResourceDto.fromJson(Map<String, dynamic> json) {
    DateTime? dt(dynamic v) {
      if (v == null) return null;
      final d = DateTime.tryParse(v.toString());
      if (d == null) return null;
      if (d.isUtc) return d;
      // API Postgres thường trả UTC không kèm Z — giữ wall-clock là UTC.
      return DateTime.utc(
        d.year,
        d.month,
        d.day,
        d.hour,
        d.minute,
        d.second,
        d.millisecond,
      );
    }

    double? d(dynamic v) =>
        v == null ? null : (v is num ? v.toDouble() : double.tryParse('$v'));
    int i(dynamic v, [int def = 0]) =>
        v == null ? def : (v is num ? v.toInt() : int.tryParse('$v') ?? def);

    return PosServiceResourceDto(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      areaId: (json['areaId'] ?? json['AreaId'] ?? '').toString(),
      areaName: (json['areaName'] ?? json['AreaName'] ?? '').toString(),
      code: (json['code'] ?? json['Code'] ?? '').toString(),
      name: (json['name'] ?? json['Name'] ?? '').toString(),
      resourceKind: PosResourceKind.parse(
          (json['resourceKind'] ?? json['ResourceKind'])?.toString()),
      capacity: i(json['capacity'] ?? json['Capacity'], 1),
      sortOrder: i(json['sortOrder'] ?? json['SortOrder']),
        defaultHourlyRate:
          d(json['defaultHourlyRate'] ?? json['DefaultHourlyRate']),
      defaultServiceProductId: (json['defaultServiceProductId'] ??
              json['DefaultServiceProductId'])
          ?.toString(),
      isActive: json['isActive'] != false && json['IsActive'] != false,
      occupancyStatus:
          (json['occupancyStatus'] ?? json['OccupancyStatus'] ?? 'Free')
              .toString(),
      openSessionId:
          (json['openSessionId'] ?? json['OpenSessionId'])?.toString(),
      openOrderId: (json['openOrderId'] ?? json['OpenOrderId'])?.toString(),
      sessionStartedAt:
          dt(json['sessionStartedAt'] ?? json['SessionStartedAt']),
      elapsedMinutes: i(json['elapsedMinutes'] ?? json['ElapsedMinutes']),
      subtotal: d(json['subtotal'] ?? json['Subtotal']) ?? 0,
      lineCount: i(json['lineCount'] ?? json['LineCount']),
      pendingKitchenCount:
          i(json['pendingKitchenCount'] ?? json['PendingKitchenCount']),
      guestCount: i(json['guestCount'] ?? json['GuestCount']),
      billRequested:
          json['billRequested'] == true || json['BillRequested'] == true,
      needsCleaning:
          json['needsCleaning'] == true || json['NeedsCleaning'] == true,
      orderNo: (json['orderNo'] ?? json['OrderNo'])?.toString(),
      layoutX: d(json['layoutX'] ?? json['LayoutX']),
      layoutY: d(json['layoutY'] ?? json['LayoutY']),
      layoutW: d(json['layoutW'] ?? json['LayoutW']) ?? 120,
      layoutH: d(json['layoutH'] ?? json['LayoutH']) ?? 100,
      reservationId:
          (json['reservationId'] ?? json['ReservationId'])?.toString(),
      reservationCustomerName: (json['reservationCustomerName'] ??
              json['ReservationCustomerName'])
          ?.toString(),
      reservationPhone:
          (json['reservationPhone'] ?? json['ReservationPhone'])?.toString(),
      reservationGuestCount:
          i(json['reservationGuestCount'] ?? json['ReservationGuestCount']),
      reservationPreOrderCount: i(
          json['reservationPreOrderCount'] ?? json['ReservationPreOrderCount']),
      reservationReservedAt: dt(json['reservationReservedAt'] ??
          json['ReservationReservedAt']),
      reservationReservedUntil: dt(json['reservationReservedUntil'] ??
          json['ReservationReservedUntil']),
      lockedByDeviceId:
          (json['lockedByDeviceId'] ?? json['LockedByDeviceId'])?.toString(),
      lockedByDeviceName:
          (json['lockedByDeviceName'] ?? json['LockedByDeviceName'])
              ?.toString(),
      lockedByDisplayName:
          (json['lockedByDisplayName'] ?? json['LockedByDisplayName'])
              ?.toString(),
      lockExpiresAt: dt(json['lockExpiresAt'] ?? json['LockExpiresAt']),
      tableSessionOpen: json['tableSessionOpen'] == true ||
          json['TableSessionOpen'] == true,
      hasParkedBill:
          json['hasParkedBill'] == true || json['HasParkedBill'] == true,
      accumulatedPauseMinutes: i(
          json['accumulatedPauseMinutes'] ?? json['AccumulatedPauseMinutes']),
      pausedAt: dt(json['pausedAt'] ?? json['PausedAt']),
      reservationDepositPaid: d(json['reservationDepositPaid'] ??
              json['ReservationDepositPaid']) ??
          0,
      reservationDepositAmount: d(json['reservationDepositAmount'] ??
              json['ReservationDepositAmount']) ??
          0,
      reservationDepositStatus: (json['reservationDepositStatus'] ??
              json['ReservationDepositStatus'])
          ?.toString(),
      draftBillCount: i(json['draftBillCount'] ?? json['DraftBillCount'], 1),
      draftBills: _parseDraftBills(json['draftBills'] ?? json['DraftBills']),
      timerEndsAt: dt(json['timerEndsAt'] ?? json['TimerEndsAt']),
      timerName: (json['timerName'] ?? json['TimerName'])?.toString(),
      timerAlertBeforeMinutes: i(json['timerAlertBeforeMinutes'] ?? json['TimerAlertBeforeMinutes'], 5),
      billingLockedAt: dt(json['billingLockedAt'] ?? json['BillingLockedAt']),
      pauseLog: (json['pauseLog'] ?? json['PauseLog'])?.toString(),
    );
  }
}

class PosResourceDraftBillDto {
  const PosResourceDraftBillDto({
    required this.id,
    required this.orderNo,
    this.subtotal = 0,
    this.lineCount = 0,
    this.isSplit = false,
  });

  final String id;
  final String orderNo;
  final double subtotal;
  final int lineCount;
  final bool isSplit;

  factory PosResourceDraftBillDto.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) =>
        v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    int i(dynamic v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
    return PosResourceDraftBillDto(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      orderNo: (json['orderNo'] ?? json['OrderNo'] ?? '').toString(),
      subtotal: n(json['subtotal'] ?? json['Subtotal']),
      lineCount: i(json['lineCount'] ?? json['LineCount']),
      isSplit: json['isSplit'] == true || json['IsSplit'] == true,
    );
  }
}

List<PosResourceDraftBillDto> _parseDraftBills(dynamic raw) {
  if (raw is! List) return const [];
  return [
    for (final e in raw)
      if (e is Map)
        PosResourceDraftBillDto.fromJson(Map<String, dynamic>.from(e)),
  ];
}

/// Đặt trước bàn/phòng (list API).
class PosResourceReservationDto {
  PosResourceReservationDto({
    required this.id,
    required this.resourceId,
    required this.resourceCode,
    required this.resourceName,
    this.areaName,
    required this.customerName,
    this.phone,
    this.customerId,
    this.guestCount = 1,
    this.reservedAt,
    this.reservedUntil,
    this.status = 'Booked',
    this.note,
    this.preOrderCount = 0,
    this.depositAmount = 0,
    this.depositPaid = 0,
    this.depositStatus = 'None',
    this.depositPaymentMethod,
    this.durationMinutes,
    this.serviceProductId,
    this.serviceProductName,
    this.assignedEmployeeId,
    this.assignedEmployeeName,
    this.isTimedSlot = false,
    this.preOrderValue = 0,
    this.resourceKind,
    this.seatedSessionId,
    this.orderId,
    this.orderNo,
    this.orderStatus,
    this.orderTotal = 0,
    this.orderPaid = 0,
    this.orderLineCount = 0,
    this.seatedAt,
    this.createdAt,
    this.occasion,
    this.specialRequest,
  });

  final String id;
  final String resourceId;
  final String resourceCode;
  final String resourceName;
  final String? areaName;
  final String customerName;
  final String? phone;
  final String? customerId;
  final int guestCount;
  final DateTime? reservedAt;
  final DateTime? reservedUntil;
  final String status;
  final String? note;
  final int preOrderCount;
  final double depositAmount;
  final double depositPaid;
  final String depositStatus;
  final String? depositPaymentMethod;
  final int? durationMinutes;
  final String? serviceProductId;
  final String? serviceProductName;
  final String? assignedEmployeeId;
  final String? assignedEmployeeName;
  final bool isTimedSlot;
  final double preOrderValue;
  final String? resourceKind;
  final String? seatedSessionId;
  final String? orderId;
  final String? orderNo;
  final String? orderStatus;
  final double orderTotal;
  final double orderPaid;
  final int orderLineCount;
  final DateTime? seatedAt;
  final DateTime? createdAt;
  final String? occasion;
  final String? specialRequest;

  bool get isBooked => status.toLowerCase() == 'booked';
  bool get isSeated => status.toLowerCase() == 'seated';
  bool get isCancelled => status.toLowerCase() == 'cancelled';
  bool get isNoShow => status.toLowerCase() == 'noshow';
  bool get hasDepositHeld =>
      depositStatus.toLowerCase() == 'held' && depositPaid > 0;
  bool get isOrderCompleted =>
      (orderStatus ?? '').toLowerCase() == 'completed';
  bool get isOrderCancelled =>
      (orderStatus ?? '').toLowerCase() == 'cancelled';
  bool get isUsingTable =>
      isSeated && !isOrderCompleted && !isOrderCancelled;

  /// Tạm tính ngày đặt: món đặt trước + cọc đang giữ (chỉ Booked).
  double get expectedRevenue {
    if (!isBooked) return 0;
    return preOrderValue + (hasDepositHeld ? depositPaid : 0);
  }

  factory PosResourceReservationDto.fromJson(Map<String, dynamic> json) {
    DateTime? dt(dynamic v) => parsePosApiUtc(v?.toString());
    double d(dynamic v) =>
        v == null ? 0 : (v is num ? v.toDouble() : double.tryParse('$v') ?? 0);
    int i(dynamic v, [int def = 0]) =>
        v == null ? def : (v is num ? v.toInt() : int.tryParse('$v') ?? def);
    int? iNull(dynamic v) =>
        v == null ? null : (v is num ? v.toInt() : int.tryParse('$v'));

    final duration = iNull(json['durationMinutes'] ?? json['DurationMinutes']);
    final timedFlag = json['isTimedSlot'] ?? json['IsTimedSlot'];
    final timed = timedFlag is bool
        ? timedFlag
        : timedFlag?.toString().toLowerCase() == 'true' ||
            (duration != null && duration > 0);

    return PosResourceReservationDto(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      resourceId: (json['resourceId'] ?? json['ResourceId'] ?? '').toString(),
      resourceCode:
          (json['resourceCode'] ?? json['ResourceCode'] ?? '').toString(),
      resourceName:
          (json['resourceName'] ?? json['ResourceName'] ?? '').toString(),
      areaName: (json['areaName'] ?? json['AreaName'])?.toString(),
      customerName:
          (json['customerName'] ?? json['CustomerName'] ?? '').toString(),
      phone: (json['phone'] ?? json['Phone'])?.toString(),
      customerId: (json['customerId'] ?? json['CustomerId'])?.toString(),
      guestCount: i(json['guestCount'] ?? json['GuestCount'], 1),
      reservedAt: dt(json['reservedAt'] ??
          json['ReservedAt'] ??
          json['slotStart'] ??
          json['SlotStart']),
      reservedUntil: dt(json['reservedUntil'] ??
          json['ReservedUntil'] ??
          json['slotEnd'] ??
          json['SlotEnd']),
      status: (json['status'] ?? json['Status'] ?? 'Booked').toString(),
      note: (json['note'] ?? json['Note'])?.toString(),
      preOrderCount: i(json['preOrderCount'] ?? json['PreOrderCount']),
      depositAmount: d(json['depositAmount'] ?? json['DepositAmount']),
      depositPaid: d(json['depositPaid'] ?? json['DepositPaid']),
      depositStatus:
          (json['depositStatus'] ?? json['DepositStatus'] ?? 'None').toString(),
      depositPaymentMethod: (json['depositPaymentMethod'] ??
              json['DepositPaymentMethod'])
          ?.toString(),
      durationMinutes: duration,
      serviceProductId:
          (json['serviceProductId'] ?? json['ServiceProductId'])?.toString(),
      serviceProductName: (json['serviceProductName'] ??
              json['ServiceProductName'])
          ?.toString(),
      assignedEmployeeId: (json['assignedEmployeeId'] ??
              json['AssignedEmployeeId'])
          ?.toString(),
      assignedEmployeeName: (json['assignedEmployeeName'] ??
              json['AssignedEmployeeName'])
          ?.toString(),
      isTimedSlot: timed,
      preOrderValue: d(json['preOrderValue'] ?? json['PreOrderValue']),
      resourceKind: (json['resourceKind'] ?? json['ResourceKind'])?.toString(),
      seatedSessionId:
          (json['seatedSessionId'] ?? json['SeatedSessionId'])?.toString(),
      orderId: (json['orderId'] ?? json['OrderId'])?.toString(),
      orderNo: (json['orderNo'] ?? json['OrderNo'])?.toString(),
      orderStatus: (json['orderStatus'] ?? json['OrderStatus'])?.toString(),
      orderTotal: d(json['orderTotal'] ?? json['OrderTotal']),
      orderPaid: d(json['orderPaid'] ?? json['OrderPaid']),
      orderLineCount: i(json['orderLineCount'] ?? json['OrderLineCount']),
      seatedAt: dt(json['seatedAt'] ?? json['SeatedAt']),
      createdAt: dt(json['createdAt'] ?? json['CreatedAt']),
      occasion: (json['occasion'] ?? json['Occasion'])?.toString(),
      specialRequest:
          (json['specialRequest'] ?? json['SpecialRequest'])?.toString(),
    );
  }
}

class PosReservationOccasion {
  static const options = <(String, String)>[
    ('birthday', 'Sinh nhật'),
    ('party', 'Liên hoan'),
    ('reunion', 'Họp lớp'),
    ('partner', 'Gặp đối tác'),
    ('other', 'Khác'),
  ];

  static const requestChips = <String>[
    'Bánh kem',
    'Trang trí',
    'Phòng riêng',
    'Máy chiếu / loa',
    'Hóa đơn VAT',
    'Có trẻ em',
  ];

  /// Salon / spa: dịp và yêu cầu theo dịch vụ làm đẹp, không phải tiệc.
  static const salonOptions = <(String, String)>[
    ('first_visit', 'Lần đầu'),
    ('regular', 'Khách quen'),
    ('wedding', 'Cưới / sự kiện'),
    ('birthday', 'Sinh nhật'),
    ('other', 'Khác'),
  ];

  static const salonRequestChips = <String>[
    'Thợ quen',
    'Da nhạy cảm / dị ứng',
    'Phòng riêng',
    'Đi nhóm',
    'Hóa đơn VAT',
  ];

  static const gymOptions = <(String, String)>[
    ('trial', 'Tập thử'),
    ('pt', 'Buổi PT'),
    ('assessment', 'Đo chỉ số'),
    ('other', 'Khác'),
  ];

  static const gymRequestChips = <String>[
    'HLV quen',
    'Chấn thương cần lưu ý',
    'Hóa đơn VAT',
  ];

  static List<(String, String)> optionsFor(PosSellProfile profile) => switch (profile) {
        PosSellProfile.salon => salonOptions,
        PosSellProfile.gym => gymOptions,
        _ => options,
      };

  static List<String> requestChipsFor(PosSellProfile profile) => switch (profile) {
        PosSellProfile.salon => salonRequestChips,
        PosSellProfile.gym => gymRequestChips,
        _ => requestChips,
      };

  static String label(String? code) {
    final c = (code ?? '').trim().toLowerCase();
    if (c.isEmpty) return '';
    for (final o in [...options, ...salonOptions, ...gymOptions]) {
      if (o.$1 == c) return o.$2;
    }
    return code!.trim();
  }
}

class PosSessionBalanceDto {
  PosSessionBalanceDto({
    required this.id,
    required this.customerId,
    required this.customerName,
    this.productId,
    required this.packageName,
    required this.totalSessions,
    required this.remainingSessions,
    this.usedSessions = 0,
    this.expiresAt,
    this.createdAt,
  });

  final String id;
  final String customerId;
  final String customerName;
  final String? productId;
  final String packageName;
  final int totalSessions;
  final int remainingSessions;
  final int usedSessions;
  final DateTime? expiresAt;
  final DateTime? createdAt;

  /// Thẻ tập theo thời gian (tháng/quý/năm) — không giới hạn buổi, chỉ tính hạn.
  static const unlimitedSessions = 9999;
  bool get isUnlimited => totalSessions >= unlimitedSessions;
  bool get isExpired => expiresAt != null && expiresAt!.isBefore(DateTime.now());
  bool get canRedeem => !isExpired && remainingSessions > 0;

  /// Số ngày còn lại (theo ngày lịch), null nếu không có hạn.
  int? get daysLeft {
    if (expiresAt == null) return null;
    final e = expiresAt!.toLocal();
    final n = DateTime.now();
    return DateTime(e.year, e.month, e.day).difference(DateTime(n.year, n.month, n.day)).inDays;
  }

  /// "Còn 3/10" hoặc "Không giới hạn · đã tập 12 lượt".
  String get remainLabel => isUnlimited
      ? 'Không giới hạn buổi · đã tập $usedSessions lượt'
      : 'Còn $remainingSessions/$totalSessions · đã dùng $usedSessions';

  factory PosSessionBalanceDto.fromJson(Map<String, dynamic> json) {
    final total =
        (json['totalSessions'] ?? json['TotalSessions'] as num?)?.toInt() ?? 0;
    final remain = (json['remainingSessions'] ??
                json['RemainingSessions'] as num?)
            ?.toInt() ??
        0;
    return PosSessionBalanceDto(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      customerId: (json['customerId'] ?? json['CustomerId'] ?? '').toString(),
      customerName:
          (json['customerName'] ?? json['CustomerName'] ?? '').toString(),
      productId: (json['productId'] ?? json['ProductId'])?.toString(),
      packageName:
          (json['packageName'] ?? json['PackageName'] ?? '').toString(),
      totalSessions: total,
      remainingSessions: remain,
      usedSessions: (json['usedSessions'] ?? json['UsedSessions'] as num?)
              ?.toInt() ??
          (total - remain),
      expiresAt: DateTime.tryParse(
          (json['expiresAt'] ?? json['ExpiresAt'] ?? '').toString()),
      createdAt: DateTime.tryParse(
          (json['createdAt'] ?? json['CreatedAt'] ?? '').toString()),
    );
  }
}

class PosSessionTxnDto {
  PosSessionTxnDto({
    required this.id,
    required this.balanceId,
    required this.packageName,
    required this.transactionType,
    required this.sessionDelta,
    required this.remainingAfter,
    required this.at,
    this.usedAt,
    this.employeeId,
    this.employeeName,
    this.note,
    this.saleOrderId,
    this.orderNo,
  });

  final String id;
  final String balanceId;
  final String packageName;
  final String transactionType;
  final int sessionDelta;
  final int remainingAfter;
  final DateTime at;
  final DateTime? usedAt;
  final String? employeeId;
  final String? employeeName;
  final String? note;
  final String? saleOrderId;
  final String? orderNo;

  bool get isRedeem =>
      transactionType.toLowerCase() == 'redeem' || sessionDelta < 0;
  bool get isPurchase =>
      transactionType.toLowerCase() == 'purchase' || sessionDelta > 0;

  factory PosSessionTxnDto.fromJson(Map<String, dynamic> json) {
    final atRaw = (json['usedAt'] ??
            json['UsedAt'] ??
            json['at'] ??
            json['At'] ??
            json['createdAt'] ??
            json['CreatedAt'] ??
            '')
        .toString();
    return PosSessionTxnDto(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      balanceId: (json['balanceId'] ?? json['BalanceId'] ?? '').toString(),
      packageName:
          (json['packageName'] ?? json['PackageName'] ?? '').toString(),
      transactionType:
          (json['transactionType'] ?? json['TransactionType'] ?? json['type'] ?? '')
              .toString(),
      sessionDelta:
          (json['sessionDelta'] ?? json['SessionDelta'] as num?)?.toInt() ?? 0,
      remainingAfter:
          (json['remainingAfter'] ?? json['RemainingAfter'] as num?)?.toInt() ??
              0,
      // API trả UTC không kèm Z — parse là UTC để .toLocal() ra giờ VN (trước hiện lệch 7 tiếng).
      at: parsePosApiUtc(atRaw) ?? DateTime.now(),
      usedAt: parsePosApiUtc(
          (json['usedAt'] ?? json['UsedAt'] ?? '').toString()),
      employeeId: (json['employeeId'] ?? json['EmployeeId'])?.toString(),
      employeeName: (json['employeeName'] ?? json['EmployeeName'])?.toString(),
      note: (json['note'] ?? json['Note'])?.toString(),
      saleOrderId: (json['saleOrderId'] ?? json['SaleOrderId'])?.toString(),
      orderNo: (json['orderNo'] ?? json['OrderNo'])?.toString(),
    );
  }
}

class PosSessionOrderDto {
  PosSessionOrderDto({
    required this.id,
    required this.orderNo,
    required this.status,
    required this.total,
    required this.paidAmount,
    this.saleDate,
    this.items = const [],
  });

  final String id;
  final String orderNo;
  final String status;
  final double total;
  final double paidAmount;
  final DateTime? saleDate;
  final List<String> items;

  factory PosSessionOrderDto.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] ?? json['Items'];
    return PosSessionOrderDto(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      orderNo: (json['orderNo'] ?? json['OrderNo'] ?? '').toString(),
      status: (json['status'] ?? json['Status'] ?? '').toString(),
      total: (json['total'] ?? json['Total'] as num?)?.toDouble() ?? 0,
      paidAmount:
          (json['paidAmount'] ?? json['PaidAmount'] as num?)?.toDouble() ?? 0,
      saleDate: parsePosApiUtc(
          (json['saleDate'] ?? json['SaleDate'] ?? '').toString()),
      items: rawItems is List
          ? rawItems.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
          : const [],
    );
  }
}

/// Parse timestamp API (UTC không kèm Z) thành DateTime UTC.
DateTime? parsePosApiUtc(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final d = DateTime.tryParse(raw.trim());
  if (d == null) return null;
  if (d.isUtc) return d;
  return DateTime.utc(
    d.year,
    d.month,
    d.day,
    d.hour,
    d.minute,
    d.second,
    d.millisecond,
  );
}

/// Tính phút / qty phía client (đồng bộ PosServiceBillingMath server).
/// Giờ nhận / trả phòng khách sạn (ExtraJson.hotel) — khớp HotelStayPolicy bên C#.
class PosHotelStayPolicy {
  final bool nightMode;
  final int checkInMinute;
  final int checkOutMinute;
  final int lateHalfUntilMinute;
  final int earlyHalfFromMinute;
  final int graceMinutes;
  final double halfFraction;

  const PosHotelStayPolicy({
    this.nightMode = true,
    this.checkInMinute = 14 * 60,
    this.checkOutMinute = 12 * 60,
    this.lateHalfUntilMinute = 18 * 60,
    this.earlyHalfFromMinute = 5 * 60,
    this.graceMinutes = 30,
    this.halfFraction = 0.5,
  });

  static int _time(dynamic raw, int fallback) {
    final parts = raw?.toString().split(':');
    if (parts == null || parts.length < 2) return fallback;
    final h = int.tryParse(parts[0]), m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return fallback;
    return h * 60 + m;
  }

  /// Có mục «hotel» trong ExtraJson (cửa hàng đã tự lưu quy tắc nhận / trả phòng).
  static bool hasSection(String? extraJson) {
    if (extraJson == null || extraJson.trim().isEmpty) return false;
    try {
      final root = jsonDecode(extraJson);
      return root is Map && (root['hotel'] ?? root['Hotel']) is Map;
    } catch (_) {
      return false;
    }
  }

  /// Quy tắc áp cho cửa hàng — khớp HotelStayPolicy.ForStore bên máy chủ: ngành Khách sạn hoặc đã lưu mục
  /// «hotel» → tính theo đêm; ngành khác tính theo khối 24 giờ. Trước đây app tính theo đêm cho mọi ngành
  /// (karaoke / nhà nghỉ thuê theo ngày 08:00–20:00 hiện 1,5 ngày) trong khi máy chủ tính 1 ngày → tiền trên
  /// màn bán lệch hóa đơn.
  static PosHotelStayPolicy forStore(bool isHotelStore, String? extraJson) {
    if (isHotelStore || hasSection(extraJson)) return parse(extraJson);
    return parse(extraJson).copyWith(nightMode: false);
  }

  static PosHotelStayPolicy parse(String? extraJson) {
    const d = PosHotelStayPolicy();
    if (extraJson == null || extraJson.trim().isEmpty) return d;
    try {
      final root = jsonDecode(extraJson);
      final h = root is Map ? (root['hotel'] ?? root['Hotel']) : null;
      if (h is! Map) return d;
      final g = h['graceMinutes'];
      final f = h['halfFraction'];
      return PosHotelStayPolicy(
        nightMode: h['nightMode'] != false,
        checkInMinute: _time(h['checkIn'], d.checkInMinute),
        checkOutMinute: _time(h['checkOut'], d.checkOutMinute),
        lateHalfUntilMinute: _time(h['lateHalfUntil'], d.lateHalfUntilMinute),
        earlyHalfFromMinute: _time(h['earlyHalfFrom'], d.earlyHalfFromMinute),
        graceMinutes: g is num && g >= 0 ? g.toInt() : d.graceMinutes,
        halfFraction: f is num && f > 0 && f <= 1 ? f.toDouble() : d.halfFraction,
      );
    } catch (_) {
      return d;
    }
  }

  static String fmt(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

  PosHotelStayPolicy copyWith({
    bool? nightMode,
    int? checkInMinute,
    int? checkOutMinute,
    int? lateHalfUntilMinute,
    int? graceMinutes,
  }) =>
      PosHotelStayPolicy(
        nightMode: nightMode ?? this.nightMode,
        checkInMinute: checkInMinute ?? this.checkInMinute,
        checkOutMinute: checkOutMinute ?? this.checkOutMinute,
        lateHalfUntilMinute: lateHalfUntilMinute ?? this.lateHalfUntilMinute,
        earlyHalfFromMinute: earlyHalfFromMinute,
        graceMinutes: graceMinutes ?? this.graceMinutes,
        halfFraction: halfFraction,
      );

  /// Ghi đè khóa "hotel" trong ExtraJson, giữ các khóa khác.
  String mergeIntoExtraJson(String? extraJson) {
    Map<String, dynamic> root = {};
    try {
      final r = extraJson == null || extraJson.trim().isEmpty ? null : jsonDecode(extraJson);
      if (r is Map) root = Map<String, dynamic>.from(r);
    } catch (_) {}
    root.remove('Hotel');
    root['hotel'] = {
      'nightMode': nightMode,
      'checkIn': fmt(checkInMinute),
      'checkOut': fmt(checkOutMinute),
      'lateHalfUntil': fmt(lateHalfUntilMinute),
      'earlyHalfFrom': fmt(earlyHalfFromMinute),
      'graceMinutes': graceMinutes,
      'halfFraction': halfFraction,
    };
    return jsonEncode(root);
  }

  /// Số đêm (có thể lẻ ½) — cùng công thức PosHotelNightMath.Nights bên máy chủ.
  double nights(DateTime startUtc, DateTime endUtc) {
    final start = startUtc.toUtc().add(const Duration(hours: 7));
    var end = endUtc.toUtc().add(const Duration(hours: 7));
    if (!end.isAfter(start)) end = start;
    final startMin = start.hour * 60 + start.minute;
    final day0 = DateTime.utc(start.year, start.month, start.day);
    final anchor = startMin < earlyHalfFromMinute ? day0.subtract(const Duration(days: 1)) : day0;
    var extra = 0.0;
    if (startMin >= earlyHalfFromMinute && startMin < checkInMinute - graceMinutes) {
      extra += halfFraction;
    }
    var n = 1;
    while (end.isAfter(anchor.add(Duration(days: n, minutes: lateHalfUntilMinute)))) {
      n++;
    }
    final checkout = anchor.add(Duration(days: n, minutes: checkOutMinute));
    if (end.isAfter(checkout.add(Duration(minutes: graceMinutes)))) extra += halfFraction;
    return n + extra;
  }
}

/// Một khung giờ đặc biệt: phút trong ngày [from, to) giờ VN; to ≤ from = qua đêm. value âm = giảm.
class PosTimeSurchargeRule {
  const PosTimeSurchargeRule({
    required this.fromMinute,
    required this.toMinute,
    required this.isPercent,
    required this.value,
  });

  final int fromMinute;
  final int toMinute;
  final bool isPercent;
  final double value;

  bool contains(int minuteOfDay) => fromMinute < toMinute
      ? minuteOfDay >= fromMinute && minuteOfDay < toMinute
      : minuteOfDay >= fromMinute || minuteOfDay < toMinute;

  static String hm(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';

  Map<String, dynamic> toJson() => {
        'from': hm(fromMinute),
        'to': hm(toMinute),
        'kind': isPercent ? 'percent' : 'amount',
        'value': value == value.roundToDouble() ? value.round() : value,
      };
}

class PosServiceBillingCalc {
  /// DateTime không phải UTC trong Dart là giờ máy (đúng thời điểm) → đổi sang UTC. Trước đây ghép lại
  /// thành UTC cùng giờ / phút: phòng mở 13:13 (giờ VN) thành 13:13 UTC = 20:13 VN → giờ bắt đầu ở tương lai,
  /// phút dùng luôn 0 → tiền giờ đứng ở phí mở phòng dù đồng hồ đã chạy 2 giờ.
  static DateTime _asUtc(DateTime value) => value.isUtc ? value : value.toUtc();

  static int _ceilingMinutes(Duration span) {
    if (span <= Duration.zero) return 0;
    final ms = span.inMilliseconds;
    const msPerMinute = 60 * 1000;
    final minutes = ms ~/ msPerMinute;
    return ms % msPerMinute > 0 ? minutes + 1 : minutes;
  }

  static int elapsedMinutes(
    DateTime startedAt,
    DateTime? endedAt, {
    int accumulatedPauseMinutes = 0,
    DateTime? pausedAt,
  }) {
    final start = _asUtc(startedAt);
    final end = _asUtc(endedAt ?? posServerUtcNow());
    if (!end.isAfter(start)) return 0;
    var pause = Duration(
        minutes: accumulatedPauseMinutes < 0 ? 0 : accumulatedPauseMinutes);
    if (pausedAt != null) {
      var p = _asUtc(pausedAt);
      // Như máy chủ: dòng bắt đầu sau lúc bàn dừng chỉ trừ phần dừng từ lúc dòng bắt đầu.
      if (p.isBefore(start)) p = start;
      if (p.isBefore(end)) pause += end.difference(p);
    }
    return _ceilingMinutes(end.difference(start) - pause);
  }

  /// Phút tạm dừng cả bàn rơi vào [lineStart, lineEnd] — khớp PosServiceBillingMath.SessionPauseOverlapMinutes.
  /// null = không có / không khớp nhật ký (phiên cũ, gộp bàn) → dùng tổng phút dừng như trước.
  static int? sessionPauseOverlapMinutes(
      String? log, int accumulatedPauseMinutes, DateTime lineStart, DateTime lineEnd) {
    if (accumulatedPauseMinutes <= 0) return 0;
    if (log == null || log.isEmpty) return null;
    final ls = _asUtc(lineStart);
    final le = _asUtc(lineEnd);
    var logged = 0;
    var overlap = Duration.zero;
    for (final part in log.split(';')) {
      final dash = part.indexOf('-');
      final a = dash <= 0 ? null : int.tryParse(part.substring(0, dash));
      final b = dash <= 0 ? null : int.tryParse(part.substring(dash + 1));
      if (a == null || b == null) return null;
      final s = DateTime.fromMillisecondsSinceEpoch(a * 1000, isUtc: true);
      final e = DateTime.fromMillisecondsSinceEpoch(b * 1000, isUtc: true);
      logged += e.difference(s).inMinutes;
      final os = s.isAfter(ls) ? s : ls;
      final oe = e.isBefore(le) ? e : le;
      if (oe.isAfter(os)) overlap += oe.difference(os);
    }
    if ((logged - accumulatedPauseMinutes).abs() > 1) return null;
    return overlap.inMinutes;
  }

  static String formatDurationLabel(int minutes) {
    if (minutes <= 0) return '0p';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h > 0 && m > 0) return '${h}h${m.toString().padLeft(2, '0')}';
    if (h > 0) return '${h}h';
    return '${m}p';
  }

  static int billableMinutes({
    required int elapsed,
    required PosServiceBillingMode mode,
    int? minBillMinutes,
    int? billRoundMinutes,
    int? graceMinutes,
    int? roundAfterMinutes,
  }) {
    if (!mode.isTimed) return elapsed.clamp(0, 999999);
    final raw = elapsed.clamp(0, 999999);
    if (raw <= 0) return 0;
    final grace = (graceMinutes ?? 0) > 0 ? graceMinutes! : 0;
    if (grace > 0 && raw <= grace) return 0;
    var minutes = (raw - grace).clamp(0, 999999);
    final min = minBillMinutes ?? 0;
    if (min > 0 && minutes < min) minutes = min;
    var round = billRoundMinutes ?? 0;
    if (mode == PosServiceBillingMode.perDay && round < 60) round = 1440;
    if (mode == PosServiceBillingMode.perBlock && round <= 0) round = 5;
    final roundAfter = roundAfterMinutes ?? 0;
    final applyRound =
        round > 0 && minutes > 0 && (roundAfter <= 0 || raw > roundAfter);
    if (applyRound) {
      final blocks = (minutes / round).ceil();
      minutes = blocks * round;
    }
    return minutes;
  }

  static double billableQty({
    required PosServiceBillingMode mode,
    required int billableMinutes,
    required double fallbackQty,
    int? billRoundMinutes,
  }) {
    switch (mode) {
      case PosServiceBillingMode.perHour:
        return double.parse((billableMinutes / 60).toStringAsFixed(4));
      case PosServiceBillingMode.perMinute:
        return billableMinutes.toDouble();
      case PosServiceBillingMode.perBlock:
        final block = (billRoundMinutes ?? 0) > 0 ? billRoundMinutes! : 5;
        if (billableMinutes <= 0 || block <= 0) return 0;
        return (billableMinutes / block).ceil().toDouble();
      case PosServiceBillingMode.perDay:
        if (billableMinutes <= 0) return 1;
        return (billableMinutes / 1440).ceil().toDouble().clamp(1, 999999);
      default:
        return fallbackQty;
    }
  }

  /// Qty phần vượt OpeningMinutes (phí mở không nằm trong qty).
  static double extraQty({
    required PosServiceBillingMode mode,
    required int billableMinutes,
    int? openingMinutes,
    int? billRoundMinutes,
    double fallbackQty = 0,
  }) {
    final included = openingMinutes ?? 0;
    final extra = billableMinutes - (included > 0 ? included : 0);
    if (extra <= 0) return 0;
    return billableQty(
      mode: mode,
      billableMinutes: extra,
      fallbackQty: fallbackQty,
      billRoundMinutes: billRoundMinutes,
    );
  }

  /// Tiền phần giờ = SL × giá. Theo giờ: SL 4 chữ số lẻ (85 phút = 1,4167 giờ) → quy về phút rồi × giá / 60
  /// để ra đúng 85.000đ với giá 60.000đ / giờ (khớp PosServiceBillingMath.TimedAmount máy chủ).
  static double timedAmount(PosServiceBillingMode mode, double qty, double unitPrice) =>
      mode == PosServiceBillingMode.perHour ? (qty * 60).round() * unitPrice / 60 : qty * unitPrice;

  static double timedLineCharge({
    required PosServiceBillingMode mode,
    required int billableMinutes,
    required double unitPrice,
    double openingFee = 0,
    int? openingMinutes,
    int? billRoundMinutes,
    double toppingExtraPerUnit = 0,
  }) {
    final qty = extraQty(
      mode: mode,
      billableMinutes: billableMinutes,
      openingMinutes: openingMinutes,
      billRoundMinutes: billRoundMinutes,
    );
    final fee = openingFee < 0 ? 0.0 : openingFee;
    return _roundMoney(fee + timedAmount(mode, qty, unitPrice + toppingExtraPerUnit));
  }

  static double _roundMoney(double v) => double.parse(v.toStringAsFixed(4));

  // ─── Đơn vị tính khi bán ──────────────────────────────────────────

  static const _autoUnitNames = {'', 'cái', 'chiếc', 'phần', 'lần', 'giờ', 'phút', 'block', 'ngày', 'lượt'};

  /// ĐVT dịch vụ tính giờ theo cách tính (khớp máy chủ): SL là giờ / phút / block nên không hiện «cái».
  /// ĐVT tự đặt khác (vd «Đêm») được giữ.
  static String timedUnitName(PosServiceBillingMode mode, [String? current]) {
    final auto = switch (mode) {
      PosServiceBillingMode.perHour => 'Giờ',
      PosServiceBillingMode.perMinute => 'Phút',
      PosServiceBillingMode.perBlock => 'Block',
      PosServiceBillingMode.perDay => 'Ngày',
      _ => null,
    };
    final cur = (current ?? '').trim();
    if (auto == null) return cur.isEmpty ? 'Cái' : cur;
    return _autoUnitNames.contains(cur.toLowerCase()) ? auto : cur;
  }

  // ─── Khung giờ đặc biệt ──────────────────────────────────────────

  static int? _parseHm(String? raw) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) return null;
    final parts = s.split(':');
    final h = int.tryParse(parts[0]);
    final m = parts.length > 1 ? int.tryParse(parts[1]) : 0;
    if (h == null || m == null || h < 0 || h > 24 || m < 0 || m > 59) return null;
    return (h * 60 + m).clamp(0, 1440) % 1440;
  }

  /// Đọc JSON khung giờ (khớp PosServiceBillingMath.ParseTimeSurcharges); dòng sai bị bỏ.
  static List<PosTimeSurchargeRule> parseTimeSurcharges(String? json) {
    final out = <PosTimeSurchargeRule>[];
    if (json == null || json.trim().isEmpty) return out;
    dynamic raw;
    try {
      raw = jsonDecode(json);
    } catch (_) {
      return out;
    }
    if (raw is! List) return out;
    for (final el in raw) {
      if (el is! Map) continue;
      final from = _parseHm(el['from']?.toString());
      final to = _parseHm(el['to']?.toString());
      final v = el['value'];
      var value = v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;
      if (from == null || to == null || from == to || value == 0) continue;
      final isPercent = '${el['kind'] ?? ''}'.toLowerCase() != 'amount';
      if (isPercent) value = value.clamp(-100, 1000).toDouble();
      out.add(PosTimeSurchargeRule(fromMinute: from, toMinute: to, isPercent: isPercent, value: value));
    }
    return out;
  }

  static String? encodeTimeSurcharges(List<PosTimeSurchargeRule> rules) {
    final valid = rules.where((r) => r.fromMinute != r.toMinute && r.value != 0).take(12).toList();
    if (valid.isEmpty) return null;
    return jsonEncode(valid.map((r) => r.toJson()).toList());
  }

  static int _priceUnitMinutes(PosServiceBillingMode mode, int? billRoundMinutes) => switch (mode) {
        PosServiceBillingMode.perHour => 60,
        PosServiceBillingMode.perMinute => 1,
        PosServiceBillingMode.perBlock => (billRoundMinutes ?? 0) > 0 ? billRoundMinutes! : 5,
        _ => 0,
      };

  /// Tiền cộng / trừ do khung giờ đặc biệt — khớp PosServiceBillingMath.TimeSurchargeAmount (giờ VN = UTC+7).
  static double timeSurchargeAmount({
    required PosServiceBillingMode mode,
    required DateTime startedAt,
    required int billableMinutes,
    required double unitPrice,
    int? openingMinutes,
    int? billRoundMinutes,
    int? graceMinutes,
    String? rulesJson,
  }) {
    final unitMinutes = _priceUnitMinutes(mode, billRoundMinutes);
    if (unitMinutes <= 0 || billableMinutes <= 0) return 0;
    final rules = parseTimeSurcharges(rulesJson);
    if (rules.isEmpty) return 0;
    final included = (openingMinutes ?? 0) > 0 ? openingMinutes! : 0;
    final grace = (graceMinutes ?? 0) > 0 ? graceMinutes! : 0;
    final vn = _asUtc(startedAt).add(const Duration(hours: 7));
    final startMod = vn.hour * 60 + vn.minute;
    final perMinute = unitPrice / unitMinutes;
    var total = 0.0;
    for (var i = included; i < billableMinutes; i++) {
      final mod = (startMod + grace + i) % 1440;
      for (final r in rules) {
        if (!r.contains(mod)) continue;
        total += r.isPercent ? perMinute * r.value / 100 : r.value / unitMinutes;
        break;
      }
    }
    // Làm tròn nửa xa 0 như decimal AwayFromZero bên máy chủ.
    return total < 0 ? -((-total).roundToDouble()) : total.roundToDouble();
  }

  static List<({int elapsed, int billable, double qty, double total})> preview({
    required PosServiceBillingMode mode,
    required double unitPrice,
    int? minBillMinutes,
    int? billRoundMinutes,
    int? graceMinutes,
    int? roundAfterMinutes,
    double openingFee = 0,
    int? openingMinutes,
    List<int> elapsedSamples = const [
      0, 1, 5, 6, 10, 15, 16, 30, 31, 45, 59, 60, 61, 90, 120, 180, 240, 420
    ],
  }) {
    final fee = openingFee < 0 ? 0.0 : openingFee;
    final rows = <({int elapsed, int billable, double qty, double total})>[];
    for (final elapsed in elapsedSamples) {
      final billable = billableMinutes(
        elapsed: elapsed,
        mode: mode,
        minBillMinutes: minBillMinutes,
        billRoundMinutes: billRoundMinutes,
        graceMinutes: graceMinutes,
        roundAfterMinutes: roundAfterMinutes,
      );
      final qty = extraQty(
        mode: mode,
        billableMinutes: billable,
        openingMinutes: openingMinutes,
        billRoundMinutes: billRoundMinutes,
      );
      rows.add((
        elapsed: elapsed,
        billable: billable,
        qty: qty,
        total: _roundMoney(fee + qty * unitPrice),
      ));
    }
    return rows;
  }
}

/// Một thợ trong danh sách xếp lịch (API staff-availability / staff-day).
class PosStaffAvailabilityDto {
  PosStaffAvailabilityDto({
    required this.employeeId,
    required this.name,
    required this.onShift,
    required this.onLeave,
    required this.busy,
    required this.available,
    this.unavailableReason,
    this.isRegular = false,
    this.regularVisits = 0,
    this.jobsToday = 0,
    this.bookedMinutesToday = 0,
    this.shifts = const [],
    this.busyKind,
    this.busyFrom,
    this.busyTo,
  });

  final String employeeId;
  final String name;
  final bool onShift;
  final bool onLeave;
  final bool busy;
  final bool available;
  final String? unavailableReason;
  final bool isRegular;
  final int regularVisits;
  final int jobsToday;
  final int bookedMinutesToday;

  /// Ca trong ngày theo giờ VN: [(«08:00», «17:00»)].
  final List<(String, String)> shifts;

  /// Bận vì «booking» (lịch khác) hay «serving» (đang làm cho khách) — giờ «HH:mm» VN.
  final String? busyKind;
  final String? busyFrom;
  final String? busyTo;

  String get shiftLabel => shifts.map((s) => '${s.$1}–${s.$2}').join(', ');

  factory PosStaffAvailabilityDto.fromJson(Map<String, dynamic> j) {
    final rawShifts = j['shifts'] ?? j['Shifts'];
    return PosStaffAvailabilityDto(
      employeeId: (j['employeeId'] ?? j['EmployeeId'] ?? '').toString(),
      name: (j['name'] ?? j['Name'] ?? '').toString(),
      onShift: (j['onShift'] ?? j['OnShift']) == true,
      onLeave: (j['onLeave'] ?? j['OnLeave']) == true,
      busy: (j['busy'] ?? j['Busy']) == true,
      available: (j['available'] ?? j['Available']) == true,
      unavailableReason: (j['unavailableReason'] ?? j['UnavailableReason'])?.toString(),
      isRegular: (j['isRegular'] ?? j['IsRegular']) == true,
      regularVisits: ((j['regularVisits'] ?? j['RegularVisits']) as num?)?.toInt() ?? 0,
      jobsToday: ((j['jobsToday'] ?? j['JobsToday']) as num?)?.toInt() ?? 0,
      bookedMinutesToday:
          ((j['bookedMinutesToday'] ?? j['BookedMinutesToday']) as num?)?.toInt() ?? 0,
      busyKind: (j['busyKind'] ?? j['BusyKind'])?.toString(),
      busyFrom: (j['busyFrom'] ?? j['BusyFrom'])?.toString(),
      busyTo: (j['busyTo'] ?? j['BusyTo'])?.toString(),
      shifts: rawShifts is List
          ? [
              for (final s in rawShifts.whereType<Map>())
                ((s['start'] ?? s['Start'] ?? '').toString(),
                    (s['end'] ?? s['End'] ?? '').toString()),
            ]
          : const [],
    );
  }
}

/// Kết quả xếp thợ: scheduleKnown = ngày đó cửa hàng đã xếp ca (false → coi mọi thợ có ca).
class PosStaffAvailabilityResult {
  PosStaffAvailabilityResult({
    required this.scheduleKnown,
    this.recommendedEmployeeId,
    this.recommendedReason,
    this.items = const [],
  });

  final bool scheduleKnown;
  final String? recommendedEmployeeId;
  final String? recommendedReason;
  final List<PosStaffAvailabilityDto> items;

  PosStaffAvailabilityDto? get recommended {
    for (final i in items) {
      if (i.employeeId == recommendedEmployeeId) return i;
    }
    return null;
  }

  factory PosStaffAvailabilityResult.fromJson(Map<String, dynamic> j) {
    final raw = j['items'] ?? j['Items'];
    return PosStaffAvailabilityResult(
      scheduleKnown: (j['scheduleKnown'] ?? j['ScheduleKnown']) == true,
      recommendedEmployeeId:
          (j['recommendedEmployeeId'] ?? j['RecommendedEmployeeId'])?.toString(),
      recommendedReason: (j['recommendedReason'] ?? j['RecommendedReason'])?.toString(),
      items: raw is List
          ? [
              for (final e in raw.whereType<Map>())
                PosStaffAvailabilityDto.fromJson(Map<String, dynamic>.from(e)),
            ]
          : const [],
    );
  }
}

/// Chức năng ngành đang bật — dùng để hiện / ẩn menu (so sánh bằng giá trị: đổi thiết lập mới vẽ lại Trang chủ).
/// Menu đi theo chức năng, không theo tên ngành: đổi ngành mà vẫn bán thẻ buổi / vẫn báo chế biến thì không mất menu.
class PosIndustryMenuGate {
  final PosSellProfile profile;
  final bool sessionPacks;
  final bool fnbOrKitchen;
  final bool qrTableOrder;

  const PosIndustryMenuGate({
    required this.profile,
    required this.sessionPacks,
    required this.fnbOrKitchen,
    required this.qrTableOrder,
  });

  factory PosIndustryMenuGate.of(PosStoreSellSettingsDto s) => PosIndustryMenuGate(
        profile: s.sellProfile,
        sessionPacks: s.enableSessionPacks || s.sellProfile == PosSellProfile.gym,
        fnbOrKitchen: s.sellProfile.usesFnbItemTypes || s.kitchenNotifyEnabled,
        qrTableOrder: s.enableQrTableOrder,
      );

  @override
  bool operator ==(Object other) =>
      other is PosIndustryMenuGate &&
      other.profile == profile &&
      other.sessionPacks == sessionPacks &&
      other.fnbOrKitchen == fnbOrKitchen &&
      other.qrTableOrder == qrTableOrder;

  @override
  int get hashCode => Object.hash(profile, sessionPacks, fnbOrKitchen, qrTableOrder);
}
