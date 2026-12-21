import '../widgets/pos/pos_customer_purchase_history_sheet.dart';
import '../widgets/pos/pos_touch_ui.dart';
import '../utils/vietnamese_font.dart';
import '../config/sbox_app_variant.dart';
import 'notifications_screen.dart';
import '../widgets/pos/pos_keyboard_builder.dart';
import 'dart:async';
import '../utils/api_datetime.dart';
import '../widgets/pos/pos_package_timer.dart';
import '../widgets/pos/pos_quick_number_chips.dart';
import '../widgets/pos/pos_quick_sell_notes_sheet.dart';
import '../widgets/pos/pos_ticking_text.dart';
import '../utils/pos_scale_barcode.dart';
import '../utils/pos_offline_cart_lock.dart';
import '../utils/pos_scale_reader.dart';
import '../widgets/pos/pos_scale_device_ui.dart';
import '../widgets/pos/pos_debt_statement.dart';
import '../widgets/pos/pos_customer_debt_collect_dialog.dart';
import '../utils/pos_promotion_engine.dart';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/cash_transaction.dart';
import '../models/pos_einvoice.dart';
import '../utils/pos_einvoice_actions.dart';
import '../models/pos_customer.dart';
import '../models/pos_price_list.dart';
import '../models/pos_product.dart';
import '../models/pos_print_template.dart';
import '../models/pos_sell_industry.dart';
import '../models/pos_sale_order.dart';
import '../models/pos_store_printer.dart';
import '../models/cancel_return_reason_config.dart';
import '../models/customer_display_models.dart';
import '../models/hrm.dart';
import '../utils/customer_display_media.dart';
import '../widgets/pos/pos_cancel_return_reason_dialog.dart';
import '../providers/permission_provider.dart';
import '../providers/auth_provider.dart';
import '../models/pos_after_bill_approval_config.dart';
import '../utils/responsive_helper.dart';
import '../services/pos_network_monitor.dart';
import '../widgets/pos/pos_offline_banner.dart';
import '../utils/pos_notify_focus.dart';
import '../services/pos_offline_service.dart';
import '../services/api_service.dart';
import '../services/branch_session.dart';
import '../widgets/branch_switcher.dart';
import '../services/customer_display_sync.dart';
import '../services/pos_product_printer_service.dart';
import '../services/pos_sell_catalog_cache.dart';
import '../services/signalr_service.dart';
import '../utils/pos_owner_password_gate.dart';
import '../utils/pos_purchase_product_lookup.dart';
import '../utils/pos_combo_stock.dart';
import '../utils/pos_kitchen_print.dart';
import '../utils/pos_printer_readiness.dart';
import '../utils/pos_print_template_runtime.dart';
import '../utils/pos_cup_label_print.dart';
import '../utils/pos_shipping_label_print.dart';
import '../utils/pos_pending_print_store.dart';
import '../utils/pos_pending_print_sink.dart';
import '../utils/pos_cup_label_tracking.dart';
import '../utils/pos_table_label.dart';
import '../utils/pos_topping_format.dart';
import '../utils/pos_print_config_session.dart';
import '../utils/pos_local_printers_store.dart';
import '../utils/pos_print_orchestrator.dart';
import '../utils/pos_printer_peripheral.dart';
import '../utils/pos_store_printer_mapper.dart';
import '../utils/pos_printer_transport.dart';
import '../utils/pos_sale_order_print.dart';
import '../utils/pos_sell_print_settings.dart';
import '../utils/pos_sell_stock_patch.dart';
import '../utils/pos_device_identity.dart';
import '../utils/pos_floor_realtime.dart';
import '../utils/app_fullscreen.dart';
import '../utils/pos_sell_store_settings.dart';
import '../utils/pos_takeaway_slot.dart';
import '../utils/pos_loyalty_rates.dart';
import '../utils/pos_sell_tax.dart';
import '../utils/pos_sell_unit_views.dart';
import '../utils/pos_vietqr_helper.dart';
import '../utils/pos_payment_gateway_listener.dart';
import '../utils/pos_gateway_auto_checkout.dart';
import '../utils/notification_sound.dart';
import '../widgets/pos/pos_vietqr_payment_panel.dart';
import '../utils/pos_thermal_printer_settings.dart';
import '../utils/pos_price_list_resolver.dart';
import '../utils/pos_product_type_picker.dart';
import '../utils/pos_qty_rules.dart';
import '../utils/pos_product_quick_note_memory.dart';
import '../widgets/pos/pos_sell_mobile_print_settings_screen.dart';
import '../widgets/pos/pos_barcode_keyboard_scope.dart';
import '../widgets/pos/pos_form_keyboard.dart';
import '../widgets/pos_barcode_scanner.dart';
import '../widgets/pos/pos_sell_product_grid.dart';
import '../widgets/pos/pos_cart_fly_effect.dart';
import '../widgets/pos/pos_sell_cart_chrome.dart';
import '../utils/pos_qr_order_voice.dart';
import '../widgets/notification_overlay.dart';
import '../utils/screen_refresh_notifier.dart';
import '../utils/store_role_helper.dart';
import '../screens/pos/pos_product_editor_page.dart';
import '../widgets/pos/pos_discount_editor_dialog.dart';
import '../widgets/pos/pos_customer_form_dialog.dart';
import '../widgets/pos/vn_admin_address_fields.dart';
import '../widgets/pos/pos_product_image.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import '../widgets/pos/pos_purchase_product_search_bar.dart';
import '../widgets/pos/pos_sample_catalog_picker.dart';
import '../widgets/pos/pos_online_orders_toolbar_button.dart';
import '../widgets/pos/pos_pending_warehouse_print_sheet.dart';
import '../widgets/pos/pos_split_bill_sheet.dart';
import '../widgets/pos/pos_sell_print_popover.dart';
import '../widgets/pos/pos_sale_quick_notes_widgets.dart';
import '../widgets/pos/pos_serial_capture_dialog.dart';
import '../widgets/pos/pos_empty_cart_brand.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/pos/pos_line_staff_assign_sheet.dart';
import '../widgets/pos/pos_hub_scope.dart';
import 'pos/pos_print_queue_screen.dart';
import 'pos/pos_price_lists_screen.dart';
import 'pos/pos_kds_screen.dart';
import 'pos/pos_qr_table_order_screen.dart';
import 'pos/pos_qr_online_orders_screen.dart';
import 'pos/pos_cashier_shift_screen.dart';
import 'pos/pos_printer_settings_hub_screen.dart';
import 'pos/pos_payment_gateway_settings_screen.dart';
import '../widgets/pos/pos_mobile_widgets.dart';
import '../widgets/pos/pos_numeric_keypad.dart';
import '../widgets/pos/pos_qty_area_dialog.dart';
import 'pos/pos_end_of_day_screen.dart';
import 'pos/pos_split_report_screens.dart';
import 'pos/pos_resource_floor_screen.dart';
import 'pos/pos_appointment_day_screen.dart';
import 'pos/pos_session_redeem_sheet.dart';
import 'pos/pos_gym_checkin_screen.dart';
import 'pos_reports_screen.dart';
import 'pos_sale_return_list_screen.dart';
import 'pos_sale_order_list_screen.dart';
import 'pos/pos_quote_list_screen.dart';
import 'pos_print_templates_screen.dart';
import '../widgets/pos/pos_cash_voucher_dialog.dart';
import '../widgets/pos/pos_pick_sale_order_dialog.dart';
import '../utils/navigation_notifier.dart';
import '../utils/permission_navigation.dart';
import 'settings_hub_screen.dart';
import 'settings_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/pos_request_id.dart';
const _kiotBlue = PosTheme.kiotBlue;
/// Chữ, icon trên thanh trên màn bán hàng.
const _barFg = SboxColors.posApp ? SboxColors.onChrome : Colors.white;

/// Tỷ lệ / khoảng cách màn bán hàng theo KiotViet.
/// Mật độ bán hàng chuẩn cảm ứng (≥44px hit, chống tràn chữ).
abstract final class _KiotLayout {
  static const topBarHeight = 52.0;
  static const bottomBarHeight = 48.0;
  static const cartRowHeight = 88.0;
  static const cartHeaderHeight = 36.0;
  static const sidePadding = 12.0;
  static const sectionGap = 12.0;
  /// Min tap target — Material / Apple HIG ~44–48.
  static const topBarActionTap = BoxConstraints(minWidth: 48, minHeight: 48);
  static const topBarActionGap = SizedBox(width: 8);
  static const tapMin = 48.0;
  static const qtyHit = 40.0;

  /// Panel thanh toán = đúng 50% màn hình (phần còn lại cho sản phẩm / giỏ).
  static double paymentPanelWidth(double screenW) => screenW * 0.5;

  static const compactSectionGap = 10.0;

  static const wDel = 40.0;
  static const wNameMin = 140.0;
  static const wQty = 120.0;
  static const wUnit = 68.0;
  static const wPrice = 80.0;
  static const wTotal = 96.0;

  static double get tableMinWidth =>
      wDel + wNameMin + wQty + wUnit + wPrice + wTotal + 24;
}

class _SellMoreAction {
  const _SellMoreAction({
    required this.id,
    required this.icon,
    required this.label,
    this.badge,
    this.iconColor,
    this.enabled = true,
  });

  final String id;
  final IconData icon;
  final String label;
  final String? badge;
  final Color? iconColor;
  final bool enabled;
}

class _PosPaymentSource {
  const _PosPaymentSource({
    required this.key,
    required this.label,
    required this.methodLabel,
    required this.methodType,
    this.bankAccountId,
  });

  final String key;
  final String label;
  final String methodLabel;
  final PaymentMethodType methodType;
  final String? bankAccountId;

  static const cashKey = 'cash';

  static const cash = _PosPaymentSource(
    key: cashKey,
    label: 'Tiền mặt',
    methodLabel: 'Tiền mặt',
    methodType: PaymentMethodType.cash,
  );

  factory _PosPaymentSource.fromBank(BankAccount account) {
    final short = account.bankShortName ?? account.bankName;
    final tail = account.accountNumber.length > 4
        ? account.accountNumber.substring(account.accountNumber.length - 4)
        : account.accountNumber;
    return _PosPaymentSource(
      key: account.id,
      label: '$short ·$tail',
      methodLabel: '${account.bankName} ${account.accountNumber}',
      methodType: PaymentMethodType.bankTransfer,
      bankAccountId: account.id,
    );
  }

  factory _PosPaymentSource.fromTingee() {
    return const _PosPaymentSource(
      key: 'tingee',
      label: 'Tingee QR',
      methodLabel: 'Tingee',
      methodType: PaymentMethodType.vietQR,
    );
  }

  static const momoLoaKey = 'momo_loa';

  /// Loa MoMo: QR động dựng từ mẫu VietQR của loa (BIN + số ví). Không gửi bankAccountId —
  /// tài khoản loa là «tài khoản ảo» trên máy, không có bản ghi BankAccount ở máy chủ (giống Tingee).
  factory _PosPaymentSource.fromMomoLoa() {
    return const _PosPaymentSource(
      key: momoLoaKey,
      label: 'Loa MoMo QR',
      methodLabel: 'MoMo',
      methodType: PaymentMethodType.vietQR,
    );
  }

  factory _PosPaymentSource.fromVietQR(BankAccount account) {
    final short = account.bankShortName ?? account.bankName;
    return _PosPaymentSource(
      key: 'vietqr_${account.id}',
      label: 'VietQR · $short',
      methodLabel: 'VietQR',
      methodType: PaymentMethodType.vietQR,
      bankAccountId: account.id,
    );
  }
}

class _SellPaymentLine {
  _SellPaymentLine({required this.sourceKey});

  String sourceKey;
  double amount = 0;
  /// Thu ngân đã tự gõ số của dòng này (vd số khách đã chuyển khoản thật) — không tự tính lại nữa.
  bool typedByUser = false;
  final TextEditingController amountCtrl = TextEditingController();

  void dispose() => amountCtrl.dispose();
}

enum _SellMode { quick, normal, delivery }

enum _CartRowExpand { note, priceDiscount }

class _CartStaffAssign {
  _CartStaffAssign({
    this.componentProductId,
    required this.assignedEmployeeId,
    required this.assignedEmployeeName,
  });
  String? componentProductId;
  String assignedEmployeeId;
  String assignedEmployeeName;
}

/// Ô «Đơn giá» trên dòng giỏ: có dấu chấm ngăn nghìn như ô chiết khấu (trước đây «10000» cạnh «1.000»).
/// Đọc lại bằng [_parseMoneyInput] (bỏ ký tự không phải số) nên dấu chấm không đổi giá trị.
String _posLinePriceText(double v) => v == v.roundToDouble()
    ? NumberFormat('#,##0', 'vi_VN').format(v)
    : v.toStringAsFixed(2);

class _SellCartLine {
  _SellCartLine({
    required this.rowId,
    required this.product,
    this.variantId,
    this.unitId,
    this.variant,
    required this.activeViewKey,
    required String unitLabel,
    required this.displayCode,
    required this.unitPrice,
    required this.unitViews,
    this.qty = 1,
    this.lineNote,
    this.discountIsPercent = false,
    this.discountInput = 0,
    this.vatRate = 8,
    this.vatExempt = false,
  })  : _unitLabel = unitLabel,
        noteCtrl = TextEditingController(),
        priceCtrl = TextEditingController(text: _posLinePriceText(unitPrice)),
        discountCtrl = TextEditingController(
          text: tr(discountInput == 0
              ? '0'
              : (discountInput == discountInput.roundToDouble()
                  ? discountInput.toStringAsFixed(0)
                  : discountInput.toStringAsFixed(2))),
        );

  final int rowId;
  PosProduct product;
  String? variantId;
  String? unitId;
  PosProductVariant? variant;
  String activeViewKey;
  String _unitLabel;

  /// ĐVT hiện / gửi máy chủ. Dịch vụ tính giờ: SL là giờ / phút / block → ĐVT theo cách tính
  /// (hàng tạo mặc định «Cái» trước đây làm dòng hiện «3 cái» dù tiền tính theo block).
  String get unitLabel => product.isTimedService
      ? PosServiceBillingCalc.timedUnitName(
          PosServiceBillingMode.parse(product.serviceBillingMode), _unitLabel)
      : _unitLabel;
  set unitLabel(String v) => _unitLabel = v;

  /// SL hiện trên giỏ: tiền giờ theo giờ hiện «1h55» (format SL nguyên trước đây làm 1,9167 giờ thành «2»).
  String get qtyLabel {
    final mode = product.isTimedService
        ? PosServiceBillingMode.parse(product.serviceBillingMode)
        : null;
    if (mode == PosServiceBillingMode.perHour) return posFmtTimedMinutes((qty * 60).round());
    // Khách sạn: nhận sớm / trả muộn tính ½ đêm — «1,5» (format SL nguyên làm 1,5 đêm thành «2»).
    if (mode == PosServiceBillingMode.perDay && qty != qty.roundToDouble()) {
      return qty.toStringAsFixed(1).replaceAll('.', ',');
    }
    return PosQtyRules.format(qty, product: product);
  }

  /// Tiền cộng / trừ của khung giờ đặc biệt (dịch vụ tính giờ) — tính lại mỗi nhịp đồng hồ.
  double timeSurcharge = 0;
  String displayCode;
  double unitPrice;
  double qty;
  /// Số lượng đã gửi in báo kho (theo dòng giỏ hiện tại).
  double warehouseSlipPrintedQty = 0;
  /// Số lượng đã báo chế biến / gửi bếp (không báo lại nếu chưa tăng SL).
  double kitchenSentQty = 0;
  /// Topping + ghi chú lúc báo bếp gần nhất — đổi sau đó là phần bổ sung, không phải món mới.
  String? kitchenSentContent;
  /// Phiên order (lượt báo chế biến) — 1 = lần báo đầu, 2 = gọi thêm…; 0 = chưa báo.
  int kitchenRound = 0;
  /// Trạng thái bếp từ KDS (chỉ để hiện huy hiệu «Đang làm / Xong / Đã ra» trên dòng giỏ).
  double kitchenDoneQty = 0;
  String kitchenPrepStatus = 'none';
  /// Lúc dòng được báo bếp lần đầu (giờ của phiên).
  DateTime? kitchenSentAt;
  /// Số phần đã in tem ly (1 phần = 1 tem; không in lại phần đã in).
  double cupLabelPrintedQty = 0;
  /// SL hủy đã ghi nhưng chưa in (legacy / chờ Báo bếp). Hủy mới in ngay, không dùng field này.
  double kitchenCancelPendingQty = 0;
  List<PosProductUnitView> unitViews;
  String? lineNote;
  bool discountIsPercent;
  double discountInput;
  double vatRate;
  bool vatExempt;
  List<String> serialNumbers = [];
  List<String> serialImeis = [];
  /// Số tháng bảo hành chỉnh lúc nhập seri (gia hạn / khuyến mãi). null = theo hàng hóa.
  int? warrantyMonths;
  /// Topping đã chọn trên dòng (id SP topping, tên, giá thêm / 1 phần món).
  List<_CartTopping> toppings = [];
  String? assignedEmployeeId;
  String? assignedEmployeeName;
  List<_CartStaffAssign> staffAssignments = [];
  /// Giờ bắt đầu riêng của dòng (gói giờ đếm ngược / dòng quá giờ). null = theo giờ mở bàn.
  DateTime? timerStartedAt;
  /// Đếm giờ riêng từng dòng: kết thúc lúc / đang tạm dừng từ / tổng phút đã dừng.
  DateTime? timerEndedAt;
  DateTime? timerPausedAt;
  int timerPauseMinutes = 0;
  bool timerAlertedSoon = false;
  bool timerAlertedEnd = false;
  /// Đã báo «HẾT GIỜ» (tách khỏi timerAlertedEnd: tab nền chờ thêm dòng quá giờ mà không báo lại mỗi 5 giây).
  bool timerEndNotified = false;
  final Set<String> selectedQuickNotes = {};
  final TextEditingController noteCtrl;
  final TextEditingController priceCtrl;
  final TextEditingController discountCtrl;

  double get toppingExtraPerUnit =>
      toppings.fold<double>(0, (s, t) => s + t.price * t.safeQty); // khớp SL gửi server

  double get toppingExtraTotal => toppingExtraPerUnit * qty;

  void dispose() {
    noteCtrl.dispose();
    priceCtrl.dispose();
    discountCtrl.dispose();
  }

  PosProductUnitView get activeView => unitViews.firstWhere(
        (v) => v.viewKey == activeViewKey,
        orElse: () => unitViews.first,
      );

  String get lineKey => '${product.id}|$activeViewKey';

  double get maxQty => activeView.onHandQty;
  /// Thành tiền dòng — làm tròn đến đồng (hàng cân 0,333kg… không để số lẻ). Khớp server.
  double get lineGross {
    final extra = (unitPrice + toppingExtraPerUnit) * qty;
    if (!product.isTimedService) return extra.roundToDouble();
    final fee = product.openingFee;
    final timed = PosServiceBillingCalc.timedAmount(
        PosServiceBillingMode.parse(product.serviceBillingMode), qty, unitPrice + toppingExtraPerUnit);
    final gross = ((fee < 0 ? 0.0 : fee) + timed + timeSurcharge).roundToDouble();
    return gross < 0 ? 0 : gross;
  }

  /// Ghi chú phiếu bếp / màn khách: mỗi topping 1 dòng, rồi ghi chú món.
  String? get noteWithToppings {
    final block = posToppingNoteBlock(
      toppings: toppings.map((t) => (name: t.name, qty: t.qty, price: t.price)),
      lineNote: lineNote,
    );
    return block.isEmpty ? null : block;
  }

  /// Ghi chú phiếu báo / hủy bếp: combo kèm món con (× [comboQty] phần), rồi topping / ghi chú.
  /// Thành phần chỉ có khi sản phẩm đã tải chi tiết — xem `_ensureComboPartsForKitchen`.
  String? kitchenNoteFor(double comboQty) {
    if (product.productType != PosProductType.combo) return noteWithToppings;
    return posKitchenNoteWithComboParts(
      [
        for (final c in product.comboLines ?? const <PosComboLine>[])
          (name: c.componentProductName, qty: c.qty * comboQty),
      ],
      noteWithToppings,
    );
  }

  /// SL còn chưa báo bếp (chỉ phần mới).
  double get kitchenPendingQty =>
      (qty - kitchenSentQty).clamp(0.0, double.infinity);

  String get kitchenContentNow => posKitchenContentEncode(
        toppings.isEmpty ? null : jsonEncode(toppings.map((t) => t.toJson()).toList()),
        lineNote,
      );

  /// Topping / ghi chú đổi so với lúc báo bếp (chỉ phần đã báo mới có chênh lệch).
  List<String> get kitchenChangeLines => kitchenSentQty <= 0
      ? const []
      : posKitchenChangeLines(
          sentContent: kitchenSentContent,
          toppings: toppings.map((t) =>
              PosSaleLineTopping(id: t.id, name: t.name, price: t.price, qty: t.safeQty)),
          lineNote: lineNote,
        );

  bool get kitchenContentChanged => kitchenChangeLines.isNotEmpty;

  /// Còn phần cần báo bếp: SL mới hoặc topping / ghi chú bổ sung.
  bool get kitchenHasPending => kitchenPendingQty > 0 || kitchenContentChanged;

  void markKitchenSent() {
    kitchenSentQty = qty;
    kitchenSentContent = kitchenContentNow;
  }

  /// Phiếu bếp của dòng: phần SL mới in đầy đủ; phần đã báo mà đổi topping chỉ in chênh lệch.
  List<KitchenTicketLine> kitchenTicketLines({DateTime? calledAt}) {
    final change = kitchenChangeLines.join('\n');
    return [
      if (kitchenPendingQty > 0)
        KitchenTicketLine(
          productName: product.name,
          qty: kitchenPendingQty,
          unitName: unitLabel,
          note: kitchenNoteFor(kitchenPendingQty),
          productId: product.id,
          sentBefore: kitchenSentQty,
          lineKey: '$rowId',
          calledAt: calledAt,
        ),
      if (change.isNotEmpty)
        KitchenTicketLine(
          productName: '$posKitchenAddOnPrefix${product.name}',
          qty: kitchenSentQty,
          unitName: unitLabel,
          note: change,
          productId: product.id,
          sentBefore: kitchenSentQty,
          // Hai lần bổ sung khác nhau cho cùng dòng là hai phiếu — mã chống trùng gồm cả nội dung.
          lineKey: '$rowId+${change.hashCode}',
          calledAt: calledAt,
        ),
    ];
  }

  /// SL còn chưa in tem ly.
  double get cupLabelPendingQty =>
      (qty - cupLabelPrintedQty).clamp(0.0, double.infinity);

  bool get kitchenFullySent => kitchenPendingQty <= 0 && !kitchenContentChanged && qty > 0;

  /// Khuyến mãi tự áp (tính lại mỗi lần giỏ đổi) — cộng vào chiết khấu dòng gửi server.
  double promoDiscount = 0;
  String? promoLabel;

  /// Chiết khấu tay của thu ngân.
  double get manualDiscountAmount {
    if (discountInput <= 0) return 0;
    if (discountIsPercent) {
      return (lineGross * discountInput / 100).roundToDouble().clamp(0, lineGross);
    }
    return discountInput.clamp(0, lineGross);
  }

  double get discountAmount =>
      (manualDiscountAmount + promoDiscount).clamp(0, lineGross).toDouble();

  /// Khóa dòng lưu trong PromotionsJson của đơn.
  String get promoSaveKey => '${product.id}|${variantId ?? ''}|${unitId ?? ''}';

  double get lineTotal => lineGross - discountAmount;
}

class _CartTopping {
  _CartTopping({
    required this.id,
    required this.name,
    required this.price,
    this.qty = 1,
  });

  final String id;
  final String name;
  final double price;
  final int qty;

  int get safeQty => qty < 1 ? 1 : qty;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'price': price,
        'qty': safeQty,
      };

  static _CartTopping? tryParse(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final id = (m['id'] ?? m['Id'] ?? '').toString();
    final name = (m['name'] ?? m['Name'] ?? '').toString();
    if (id.isEmpty && name.isEmpty) return null;
    final priceRaw = m['price'] ?? m['Price'];
    final price = priceRaw is num
        ? priceRaw.toDouble()
        : double.tryParse('$priceRaw') ?? 0;
    final qtyRaw = m['qty'] ?? m['Qty'] ?? m['quantity'];
    final parsedQty = qtyRaw is num
        ? qtyRaw.toInt()
        : int.tryParse('$qtyRaw') ?? 1;
    return _CartTopping(
      id: id.isEmpty ? name : id,
      name: name.isEmpty ? id : name,
      price: price,
      qty: parsedQty < 1 ? 1 : parsedQty,
    );
  }
}

List<_CartTopping> parseCartToppings(String? json) {
  if (json == null || json.trim().isEmpty) return [];
  try {
    final decoded = jsonDecode(json);
    if (decoded is! List) return [];
    return decoded
        .map(_CartTopping.tryParse)
        .whereType<_CartTopping>()
        .toList();
  } catch (_) {
    return [];
  }
}

/// Nhãn POS khi không chọn CRM. XML HĐĐT vẫn dùng [kPosWalkInInvoiceName].
const kPosWalkInCustomerLabel = 'Người tiêu dùng';
const kPosWalkInInvoiceName = 'Bán cho người tiêu dùng';

bool _isWalkInCustomerQuery(String q) {
  final t = q.trim();
  return t.isEmpty || t == kPosWalkInCustomerLabel || t == kPosWalkInInvoiceName;
}

/// Tên khách sẽ lưu trên đơn (giống `customerName` lúc thanh toán): khách CRM, hoặc tên khách lẻ không có mã
/// (gõ tay / nạp từ đơn nháp) nằm trong ô tìm khách. Trước đây màn thanh toán điện thoại chỉ đọc `customer` →
/// hiện «Người tiêu dùng» trong khi đơn lưu / hóa đơn in tên khách lẻ của đơn nháp.
String _tabCustomerLabel(_SellInvoiceTab tab) {
  final c = tab.customer;
  if (c != null) return c.name;
  final typed = tab._customerSearchCtrl.text.trim();
  return _isWalkInCustomerQuery(typed) ? kPosWalkInCustomerLabel : typed;
}

class _SellInvoiceTab {
  /// Khóa giữ giỏ trên máy khi mất mạng (PosOfflineService).
  /// Mở lại bàn offline sau khi app bị tắt: gán lại đúng khóa cũ (không tạo bản giữ trùng).
  String localKey = 'tab-${PosRequestId.newId()}';
  String? offlineSnapFp;
  /// Giỏ giữ trên máy không lưu được vì bàn đang mở trên máy khác: máy giữ bàn đã báo (báo một lần mỗi máy) và
  /// lần hỏi trạng thái khóa gần nhất (giãn nhịp hỏi).
  String? offlineLockNotifiedFor;
  DateTime? offlineLockCheckedAt;

  /// Lượt nạp giỏ từ server. Hai lượt chồng nhau (kéo HĐ khi mở app + kiểm tra đồng bộ /
  /// realtime) → lượt sau coi dòng lượt trước vừa nạp là «hàng vừa thêm» và giữ lại → giỏ
  /// nhân đôi (rồi autosave đẩy gấp đôi lên server). Chỉ lượt mới nhất được ghi giỏ.
  int hydrateSeq = 0;
  _SellInvoiceTab({required this.id});

  final int id;

  /// Nhãn tab gọn: «HĐ N» — đỡ rối khi nhiều slot trên thanh trên.
  /// Tên thu ngân tự đặt (vd «Anh Nam», «Mang về») — chỉ trên máy này, mất khi hóa đơn kết thúc.
  String? customName;

  /// «HĐ 1» hoặc tên tự đặt. Không kèm số dòng — trước đây «HĐ 1 · 3» làm tab dài ngắn, nháy liên tục.
  String get label {
    final n = customName?.trim();
    if (n != null && n.isNotEmpty) return n;
    return 'HĐ $id';
  }

  final List<_SellCartLine> cart = [];
  bool discountIsPercent = false;
  double discountInput = 0;
  double discount = 0;
  /// Kết quả khuyến mãi gần nhất (giảm hóa đơn + gợi ý hàng tặng + JSON lưu đơn).
  PosPromoResult? promo;
  double get promoBillDiscount => promo?.billDiscount ?? 0;
  bool surchargeIsPercent = false;
  double surchargeInput = 0;
  double surchargeAmount = 0;
  double deliveryFee = 0;
  double vatRate = 8;
  bool vatExempt = false;
  String paymentMethod = 'Tiền mặt';
  double paidAmount = 0;
  /// Cọc đặt chỗ đã thu quỹ — trừ công nợ, không đưa vào dòng TT mới.
  double reservationDepositApplied = 0;
  bool paidManuallyEdited = false;
  final List<_SellPaymentLine> paymentLines = [];
  bool paymentsManuallyEdited = false;
  /// Nút «Ghi nợ»: khách chưa trả gì — giữ các dòng TT = 0 khi tổng đổi.
  bool payOnDebt = false;
  String? note;
  PosCustomer? customer;
  String priceListLabel = 'Bảng giá chung';
  String? priceListId;
  String? deliveryAddress;
  String? deliveryPhone;
  String? deliveryPartner;
  String? deliveryProvince;
  String? deliveryDistrict;
  String? deliveryWard;
  String? sellerEmployeeId;
  String? voucherCode;
  double voucherDiscount = 0;
  String? voucherName;
  /// Tiền đơn lúc máy chủ tính voucher — giỏ đổi (khác số này) thì phải tính lại.
  double voucherBase = 0;
  double pointsToRedeem = 0;
  double pointsDiscount = 0;
  String? draftOrderId;
  /// Mã chống trùng khi tạo đơn: bấm lại (mất mạng) với cùng giỏ → server trả đơn đã tạo.
  String? clientRequestId;
  String? clientRequestFp;
  /// Mã chống trùng RIÊNG của thanh toán — tự lưu nháp / giữ giỏ xuống máy không được đổi mã này
  /// (trước đây dùng chung: TT lỗi 504 → tự lưu nháp đổi mã → bấm TT lại tạo đơn đã thu thứ hai).
  String? payRequestId;
  String? payRequestFp;
  /// Lần TT trước không rõ kết quả (504 / mất mạng): máy chủ có thể đã chốt đơn. Giữ nguyên
  /// [payRequestId] dù giỏ đổi, không tạo nháp mới cho giỏ này tới khi TT lại / làm trống giỏ.
  bool payOutcomeUnknown = false;
  /// Mã chống mất phiếu báo bếp: báo lại cùng các món chờ → server trả lại lần trước để in.
  String? kitchenRequestId;
  String? kitchenRequestFp;
  String? draftOrderNo;
  /// Mã đơn gửi Tingee webhook (nội dung CK / ExternalOrderId).
  String? tingeeTransferExternalId;
  /// Optimistic lock version từ server (Gửi kèm khi Giữ đơn / TT).
  int lockVersion = 0;
  /// Các dòng đơn trên server lần giỏ khớp server gần nhất (tải về / lưu xong). Gửi kèm khi lưu để server
  /// gộp 3 chiều: máy này cầm giỏ cũ (409 rồi lưu lại) không xóa món máy khác / bếp vừa thêm.
  /// null = chưa biết → server lưu đè như cũ.
  List<Map<String, dynamic>>? serverBaseLines;
  String? serverBaseOrderId;
  /// Dòng đơn tạm máy chủ đang giữ chỗ tồn cho tab này (lần lưu / tải gần nhất) — để kiểm tồn cộng lại phần của
  /// chính đơn: tồn khả dụng (OnHand − Reserved) đã trừ phần này nên món cuối cùng báo «Hết hàng» khi thanh toán.
  List<({String productId, String? variantId, String? unitName, double qty})>? serverReserveLines;
  /// Slot cố định trên server (= id tab: Hóa đơn 1..N).
  int get invoiceSlot => id;
  /// true = máy khác đang giữ — chỉ xem, poll cập nhật dòng hàng.
  bool draftReadOnly = false;
  String? lockedByLabel;
  /// Số dòng / tổng trên server (để tô màu tab + phát hiện sync).
  int serverLineCount = 0;
  double serverTotal = 0;
  /// Có thay đổi giỏ chưa đẩy lên server — cấm poll đè lại hàng đã xóa.
  bool localDirty = false;
  /// Tăng mỗi lần user sửa giỏ — hydrate/GET chậm không được đè món vừa chọn.
  int cartEpoch = 0;
  String? serviceResourceId;
  String? resourceSessionId;
  DateTime? serviceStartedAt;
  String? serviceResourceName;
  String? serviceAreaName;
  /// Đơn tách bill từ bàn — thanh toán không đóng phiên bàn gốc.
  String? splitFromOrderId;
  /// Kênh bán gốc từ server (vd. QR online) — không ghi đè khi lưu draft.
  String? orderSalesChannel;
  int tableGuestCount = 0;
  /// Pause phiên bàn — đồng bộ billing timed.
  int accumulatedPauseMinutes = 0;
  /// Nhật ký các khoảng tạm dừng (máy chủ) — trừ đúng phần dừng chồng lên từng dòng giờ.
  String? sessionPauseLog;
  DateTime? sessionPausedAt;
  bool sessionIsPaused = false;
  /// Giá giờ mặc định của bàn (khi SP PerHour giá 0).
  double? serviceDefaultHourlyRate;
  /// Thời gian bán do thu ngân chọn (khi cửa hàng bật «sửa thời gian bán»).
  DateTime? saleDateOverride;

  /// Đơn gắn bàn/phòng (BAN*) — không thuộc mô hình Hóa đơn 1/2/3.
  bool get isTableBound {
    if ((serviceResourceId ?? '').isNotEmpty) return true;
    if ((resourceSessionId ?? '').isNotEmpty) return true;
    final no = (draftOrderNo ?? '').trim().toUpperCase();
    return no.startsWith('BAN');
  }
  bool _voucherValidating = false;
  final _voucherCtrl = TextEditingController();
  final _pointsCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: tr('0'));
  final _surchargeCtrl = TextEditingController(text: tr('0'));
  final _deliveryFeeCtrl = TextEditingController(text: tr('0'));
  final _paidCtrl = TextEditingController();
  final _customerSearchCtrl = TextEditingController(text: kPosWalkInCustomerLabel);
  final _deliveryAddressCtrl = TextEditingController();
  final _deliveryPhoneCtrl = TextEditingController();
  final _deliveryPartnerCtrl = TextEditingController();
  final _deliveryProvinceCtrl = TextEditingController();
  final _deliveryDistrictCtrl = TextEditingController();
  final _deliveryWardCtrl = TextEditingController();

  void dispose() {
    _noteCtrl.dispose();
    _discountCtrl.dispose();
    _surchargeCtrl.dispose();
    _deliveryFeeCtrl.dispose();
    _paidCtrl.dispose();
    _customerSearchCtrl.dispose();
    _deliveryAddressCtrl.dispose();
    _deliveryPhoneCtrl.dispose();
    _deliveryPartnerCtrl.dispose();
    _deliveryProvinceCtrl.dispose();
    _deliveryDistrictCtrl.dispose();
    _deliveryWardCtrl.dispose();
    _voucherCtrl.dispose();
    _pointsCtrl.dispose();
    for (final line in cart) {
      line.dispose();
    }
    for (final pay in paymentLines) {
      pay.dispose();
    }
  }

  void _clearPaymentLines() {
    for (final pay in paymentLines) {
      pay.dispose();
    }
    paymentLines.clear();
  }

  void reset({
    double defaultVatRate = 8,
    PosSellStoreSettings? store,
    bool keepTableBinding = false,
  }) {
    customName = null;
    for (final line in cart) {
      line.dispose();
    }
    cart.clear();
    _clearPaymentLines();
    paymentLines.add(_SellPaymentLine(sourceKey: _PosPaymentSource.cashKey));
    // Dòng CK sẽ thêm khi load nguồn TT (_ensureDefaultPaymentLines).
    discountIsPercent = false;
    discountInput = 0;
    discount = 0;
    surchargeIsPercent = false;
    surchargeInput = 0;
    surchargeAmount = 0;
    deliveryFee = 0;
    vatRate = defaultVatRate;
    vatExempt = false;
    paymentMethod = 'Tiền mặt';
    paidAmount = 0;
    reservationDepositApplied = 0;
    paidManuallyEdited = false;
    paymentsManuallyEdited = false;
    note = null;
    customer = null;
    priceListLabel = 'Bảng giá chung';
    priceListId = null;
    deliveryAddress = null;
    deliveryPhone = null;
    deliveryPartner = null;
    deliveryProvince = null;
    deliveryDistrict = null;
    deliveryWard = null;
    sellerEmployeeId = null;
    voucherCode = null;
    voucherDiscount = 0;
    voucherName = null;
    voucherBase = 0;
    pointsToRedeem = 0;
    pointsDiscount = 0;
    draftOrderId = null;
    draftOrderNo = null;
    // Giỏ đã làm trống → đơn mới, mã chống trùng mới (thanh toán giữ mã tới đây).
    clientRequestId = null;
    clientRequestFp = null;
    payRequestId = null;
    payRequestFp = null;
    payOutcomeUnknown = false;
    lockVersion = 0;
    serverBaseLines = null;
    serverBaseOrderId = null;
    serverReserveLines = null;
    draftReadOnly = false;
    lockedByLabel = null;
    offlineLockNotifiedFor = null;
    offlineLockCheckedAt = null;
    serverLineCount = 0;
    serverTotal = 0;
    localDirty = false;
    cartEpoch = 0;
    if (!keepTableBinding) {
      serviceResourceId = null;
      resourceSessionId = null;
      serviceStartedAt = null;
      serviceResourceName = null;
      serviceAreaName = null;
      splitFromOrderId = null;
      tableGuestCount = 0;
      accumulatedPauseMinutes = 0;
      sessionPauseLog = null;
      sessionPausedAt = null;
      sessionIsPaused = false;
      serviceDefaultHourlyRate = null;
    }
    orderSalesChannel = null;
    saleDateOverride = null;
    _voucherCtrl.clear();
    _pointsCtrl.clear();
    _noteCtrl.clear();
    _discountCtrl.text = '0';
    _surchargeCtrl.text = '0';
    _deliveryFeeCtrl.text = '0';
    _paidCtrl.clear();
    _customerSearchCtrl.text = kPosWalkInCustomerLabel;
    _deliveryAddressCtrl.clear();
    _deliveryPhoneCtrl.clear();
    _deliveryPartnerCtrl.clear();
    _deliveryProvinceCtrl.clear();
    _deliveryDistrictCtrl.clear();
    _deliveryWardCtrl.clear();
    if (store != null) applyFeeDefaults(store);
  }

  void applyDiscount(double baseAfterLineDiscount) {
    final manual = discountIsPercent
        ? (baseAfterLineDiscount * discountInput / 100).roundToDouble()
        : discountInput;
    discount = (manual + promoBillDiscount).clamp(0, baseAfterLineDiscount).toDouble();
  }

  void applySurcharge(double baseAfterDiscount) {
    if (surchargeIsPercent) {
      surchargeAmount =
          (baseAfterDiscount * surchargeInput / 100).roundToDouble().clamp(0, double.infinity);
    } else {
      surchargeAmount = surchargeInput.clamp(0, double.infinity);
    }
  }

  void applyFeeDefaults(PosSellStoreSettings store) {
    if (store.enableSurcharge && store.surchargeDefault > 0) {
      surchargeIsPercent = store.surchargeIsPercent;
      surchargeInput = store.surchargeDefault;
      _surchargeCtrl.text =
          PosSellStoreSettings.formatAmount(store.surchargeDefault);
      applySurcharge(0);
    }
    if (store.enableDeliveryFee && store.deliveryFeeDefault > 0) {
      deliveryFee = store.deliveryFeeDefault;
      _deliveryFeeCtrl.text =
          PosSellStoreSettings.formatAmount(store.deliveryFeeDefault);
    }
  }
}

class PosSellScreen extends StatefulWidget {
  const PosSellScreen({super.key});

  @override
  State<PosSellScreen> createState() => _PosSellScreenState();
}

class _PosSellScreenState extends State<PosSellScreen>
    with WidgetsBindingObserver {
  /// Bàn phím đang mở cho ô trong giỏ (ghi chú dòng, giá…): ẩn chân giỏ (tổng + nút) để danh sách món
  /// còn chỗ — trước đây danh sách bị bóp còn 0, ô ghi chú dòng đang gõ khuất hẳn sau phần tổng tiền.
  bool _imeHidesCartFooter = false;

  bool _computeImeHidesCartFooter() {
    if (View.of(context).viewInsets.bottom <= 0) return false;
    final focusCtx = FocusManager.instance.primaryFocus?.context;
    final editable = focusCtx?.findAncestorStateOfType<EditableTextState>()?.widget ??
        (focusCtx?.widget is EditableText ? focusCtx!.widget as EditableText : null);
    // Cả ô «Ghi chú đơn hàng»: giữ chân giỏ thì bàn phím Sunmi (~½ màn) bóp danh sách món còn 0,
    // chỉ thấy ô ghi chú + tổng tiền — không biết đang ghi chú cho đơn nào.
    return editable != null;
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || _tabs.isEmpty) return;
    final hide = _computeImeHidesCartFooter();
    if (hide != _imeHidesCartFooter) setState(() => _imeHidesCartFooter = hide);
  }
  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  /// Giỏ gom theo phiên order (lượt báo chế biến): Phiên 1, Phiên 2 (gọi thêm)…, Chưa báo.
  bool _cartByRound = false;
  final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy HH:mm', 'vi_VN');
  final _printBtnKey = GlobalKey();
  final _searchBarKey = GlobalKey<PosPurchaseProductSearchBarState>();
  final _tabScrollCtrl = ScrollController();
  final _productSearchFocus = FocusNode();
  final _floorSearchCtrl = TextEditingController();
  final _floorSearchFocus = FocusNode();
  String _floorSearchQuery = '';
  String? _floorPendingOpenCode;
  int _floorPendingOpenToken = 0;
  final _customerSearchFocus = FocusNode();
  final _cartNoteEditorKeys = <int, GlobalKey>{};
  Timer? _customerSearchDebounce;
  /// Tăng khi chọn khách / khách lẻ — kết quả tìm khách về muộn (gõ rồi chọn ngay) không hiện lại danh sách cũ.
  int _customerSearchSeq = 0;
  Timer? _draftSyncDebounce;
  final _productGridKey = GlobalKey<PosSellProductGridState>();
  final _cartFlyTargetKey = GlobalKey<PosCartFlyTargetState>();
  final _floorPaneKey = GlobalKey<PosResourceFloorScreenState>();
  /// Chip ghi chú đã học theo productId (máy này) — gộp với catalog.
  final Map<String, List<String>> _learnedQuickNotes = {};
  /// Giữ state sơ đồ / thực đơn khi đổi tab (không dispose → không reload API).
  bool _floorPaneKept = true;
  bool _catalogPaneKept = false;
  /// Cùng instance widget → parent setState không rebuild lưới/sơ đồ (A6/A7).
  Widget? _cachedDesktopProductPane;
  String? _cachedProductPaneSig;
  Widget? _cachedDesktopFloorPane;
  String? _cachedFloorPaneSig;

  int _nextTabSeq = 2;
  final List<_SellInvoiceTab> _tabs = [_SellInvoiceTab(id: 1)];

  /// Bàn mở lúc mất mạng đang tạm cất khi chuyển sang bàn khác — resourceId (chữ thường) → tab.
  final Map<String, _SellInvoiceTab> _offlineTableTabs = {};
  bool _promotingOfflineTable = false;

  /// Đơn bàn máy này vừa nhả (về sơ đồ) khi đang giữ quyền sửa — mất mạng bấm lại bàn thì sửa tiếp.
  String? _lastLeftEditableDraftId;

  /// Hóa đơn (slot) lần trước — hiện ô giữ chỗ trong lúc chờ máy chủ, dải hóa đơn không «nở» từ 1 → 3.
  static List<int> _lastSlotIdsMem = const [];
  List<int> _pendingSlotIds = _lastSlotIdsMem;
  bool _slotsBootstrapped = false;

  /// Người dùng đã tự chọn hóa đơn — không tự nhảy sang hóa đơn trống khi danh sách tải xong.
  bool _userTouchedTabs = false;

  String get _slotCacheKey =>
      'pos_inv_slots_v1:${Provider.of<AuthProvider>(context, listen: false).user?.id ?? ''}';

  Future<void> _loadCachedSlotIds() async {
    if (_pendingSlotIds.isNotEmpty) return;
    try {
      final ids = (await SharedPreferences.getInstance()).getStringList(_slotCacheKey);
      if (!mounted || _slotsBootstrapped || ids == null) return;
      final parsed = ids.map(int.tryParse).whereType<int>().toList();
      if (parsed.isNotEmpty) setState(() => _pendingSlotIds = parsed);
    } catch (_) {}
  }

  void _rememberSlotIds() {
    final ids = _tabs.map((t) => t.id).toList();
    _lastSlotIdsMem = ids;
    unawaited(SharedPreferences.getInstance()
        .then((p) => p.setStringList(_slotCacheKey, [for (final i in ids) '$i']))
        .catchError((_) => false));
  }

  /// Ô giữ chỗ (không bấm được) cho hóa đơn lần trước chưa tải xong.
  List<Widget> _pendingSlotChips({required bool onBlue, double gap = 4}) {
    if (_slotsBootstrapped || _pendingSlotIds.isEmpty) return const [];
    final have = _tabs.map((t) => t.id).toSet();
    return [
      for (final id in _pendingSlotIds)
        if (!have.contains(id)) ...[
          SizedBox(width: gap),
          Opacity(
            opacity: 0.55,
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: onBlue ? Colors.white24 : SboxColors.slate100,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: onBlue ? Colors.white38 : PosTheme.border),
              ),
              child: Text('HĐ $id',
                  style: TextStyle(fontSize: 13, color: onBlue ? Colors.white : PosTheme.textSecondary)),
            ),
          ),
        ],
    ];
  }
  /// Slot vừa đóng — bỏ qua nếu sync stale còn trả về (tránh HĐ hiện lại).
  final Map<int, DateTime> _recentlyClosedSlots = {};

  /// Draft của slot vừa đóng. Server cấp lại số slot nhỏ nhất còn trống → đóng HĐ3 rồi bấm «+»
  /// được HĐ3 MỚI; chặn theo số slot thì HĐ mới bị ẩn 20 giây (bấm + không thấy gì) và giỏ
  /// không autosave. Chỉ chặn đúng draft đã đóng.
  final Map<int, String?> _recentlyClosedDraftIds = {};

  /// Đang thêm / đóng hóa đơn — chặn bấm lặp (trước đây bấm + liên tục tạo nhiều HĐ).
  bool _slotOpBusy = false;

  bool _isClosedSlotDraft(int slot, String? draftId) {
    if (!_recentlyClosedSlots.containsKey(slot)) return false;
    final closed = _recentlyClosedDraftIds[slot];
    if (closed == null || draftId == null || draftId.isEmpty) return true;
    return closed == draftId;
  }
  /// Sau khi máy này lưu Draft thành công — không để sync lật readOnly trong vài giây.
  DateTime? _ignoreReadOnlyUntil;
  Timer? _draftLockHeartbeat;
  final _floorRealtime = PosFloorRealtimeSubscription();
  bool _suspendDraftAutosave = false;
  /// Đơn đã nhả khóa khi về sơ đồ — không heartbeat/autosave gắn lại cho đến khi mở bàn lại.
  final Set<String> _floorReleasedOrderIds = {};

  /// Thêm đơn vừa nhả khóa; giữ 200 đơn gần nhất. Trước đây không bao giờ bớt (đơn đã thu không mở lại) → máy chạy nhiều
  /// ngày tích hàng nghìn id, và mỗi lần dựng màn bán lại nối cả tập thành chuỗi làm khóa cache.
  void _markFloorReleased(String id) {
    _floorReleasedOrderIds.remove(id);
    _floorReleasedOrderIds.add(id);
    while (_floorReleasedOrderIds.length > 200) {
      _floorReleasedOrderIds.remove(_floorReleasedOrderIds.first);
    }
  }
  Timer? _draftAutosaveTimer;
  DateTime? _draftAutosaveDueAt;
  /// Tab đang chờ tự lưu (giá trị = lượt do người dùng sửa, được báo lỗi khóa bàn). Trước đây chỉ có MỘT timer
  /// gắn với một tab: thêm món HĐ1 rồi đóng HĐ3 / HĐ khác thử lại trong 0,7 giây là hủy luôn lượt lưu của HĐ1.
  final Map<_SellInvoiceTab, bool> _draftAutosavePending = {};
  bool _draftAutosaveFlushing = false;
  bool _autosavingDraft = false;
  /// Lượt lưu nháp chạy ngầm ngay sau «Báo bếp» — [_confirmUnsentKitchenBeforePay] chờ nó trước khi thanh toán.
  Future<bool>? _kitchenPostSave;
  bool _pullingDraft = false;
  bool _syncInFlight = false;
  bool _syncPending = false;
  String? _posDeviceId;
  String? _posDeviceName;
  int _activeTab = 0;
  _SellMode _sellMode = _SellMode.quick;
  PosSellPrintSettings _printSettings = const PosSellPrintSettings();
  PosThermalPrinterSettings _thermalPrintSettings =
      const PosThermalPrinterSettings();
  /// In bill/tem lần TT này — độc lập thiết lập «tự động»; gieo từ settings.
  bool _quickPrintInvoice = false;
  /// Chip «In 2 liên» ở màn thanh toán — mặc định tắt; bật thì hóa đơn sau thanh toán in 2 bản.
  bool _quickPrintTwoCopies = false;
  /// Tingee đã nhận CK → in hóa đơn cho đúng đơn này, không bật chip «In HĐ» cho các đơn sau.
  bool _forceInvoicePrintOnce = false;
  bool _quickPrintCup = false;
  bool _quickPrintKitchen = false;
  /// Thu ngân đã bật / tắt «In bếp» cho đơn này — không tự bật lại lúc thanh toán.
  bool _kitchenChipUserSet = false;
  bool _quickIssueEInvoice = false;
  PosEInvoiceSettings _eInvoiceSettings = const PosEInvoiceSettings();
  PosSellStoreSettings _storeSettings = const PosSellStoreSettings();
  bool _appliedFeeDefaultsOnce = false;
  /// Máy tem USB/Agent đang kết nối — nút Tem chỉ hiệu lực khi true.
  bool _hasReadyLabelPrinter = false;
  PosStoreSellSettingsDto? _industrySettings;
  PosLoyaltyRates get _loyaltyRates =>
      PosLoyaltyRates.fromSettings(_industrySettings);
  bool _checkingOut = false;
  bool _quotingShipFee = false;
  /// Hãng đã bật từ Thiết lập → Đơn vị giao hàng (code + tên).
  List<MapEntry<String, String>> _enabledShippingCarriers = const [];
  bool _splitBillBusy = false;
  bool _parking = false;
  bool _provisionalPrinting = false;
  bool _kitchenSending = false;
  /// Chip gợi ý giảm giá đơn — chỉ hiện sau khi chạm ô nhập (màn TT gọn hơn).
  bool _orderDiscountPresetsVisible = false;
  /// Chờ warm-up + slot xong mới vẽ UI — tránh nhảy nháy dữ liệu lúc mở.
  bool _sellReady = false;
  bool _warehousePrinting = false;
  final List<PendingWarehousePrintJob> _failedWarehousePrints = [];
  final List<PendingSalePrintJob> _failedSalePrints = [];
  final List<PendingKitchenPrintJob> _failedKitchenPrints = [];
  /// Phiếu bếp đang in dở (chưa biết kết quả): được lưu xuống máy cùng hàng chờ in, không hiện trên màn.
  /// App bị tắt giữa chừng → lần mở sau chúng hiện ra như phiếu chờ in.
  final List<PendingKitchenPrintJob> _inflightKitchenPrints = [];
  final List<PendingCupLabelPrintJob> _failedCupPrints = [];
  /// Hủy bếp chờ gộp (món đã xóa khỏi giỏ sau khi báo).
  final List<KitchenTicketLine> _pendingKitchenCancels = [];
  /// Bàn vừa báo bếp — sơ đồ ép ẩn «chờ bếp» đến khi server khớp.
  Set<String> _kitchenClearedResourceIds = {};
  /// Bàn máy này vừa TT / trả trống — sơ đồ tô Free ngay.
  Set<String> _floorFreedResourceIds = {};
  Timer? _floorQuietRefreshTimer;
  /// Bàn vừa in tạm tính — sơ đồ ép màu vàng cam đến khi server khớp.
  /// Luôn tạo Set mới khi đổi để floor remount/didUpdateWidget nhận thay đổi.
  Set<String> _billRequestedResourceIds = {};
  final Set<String> _checkoutPrintGuard = {};
  bool _mobileMergeSameOnAdd = true;
  /// Nút «Quét mã» mở chế độ quét liên tục (không đóng sau 1 mã, bíp mỗi mã) — nhớ theo máy.
  bool _mobileContinuousScan = false;
  static const _kContinuousScanKey = 'pos_scan_continuous_v1';
  bool _mobileProductPickerOpen = false;
  /// Bản nháp chọn hàng (chưa vào đơn) — chỉ đồng bộ khi bấm xác nhận.
  final Map<String, double> _pickerDraftQty = {};
  final Map<String, PosPurchaseLookupPick> _pickerDraftPicks = {};
  final Map<String, String> _pickerDraftAreaNotes = {};
  /// Món có topping chọn trong màn Chọn món: vào đơn ngay (mỗi ly một dòng) để popup topping hiện
  /// liền lúc bấm — không đợi «Thêm vào bàn». Đóng (X) thì gỡ lại các dòng này.
  final Set<int> _pickerDirectRowIds = {};
  List<PosCustomer> _customerSuggestions = [];
  List<_PosPaymentSource> _paymentSources = const [_PosPaymentSource.cash];
  List<BankAccount> _bankAccounts = [];
  Map<String, dynamic>? _paymentGatewaySettings;
  // Loa MoMo: tự xác nhận theo số tiền + mẫu VietQR động của loa (hiện QR loa trên màn thanh toán).
  bool _momoAutoConfirm = false;
  String? _momoQrBin;
  String? _momoQrAccount;
  int _nextCartRowId = 1;
  int? _expandedCartRowId;
  _CartRowExpand? _expandedCartMode;
  List<Map<String, dynamic>> _sellSellers = [];
  String? _defaultSellerEmployeeId;
  List<PosPriceList> _priceLists = [];
  /// Khuyến mãi đang hiệu lực hôm nay (khung giờ / thứ xét lúc tính).
  List<PosPromotion> _promotions = [];
  Timer? _promotionsTimer;
  final Map<String, Map<String, double>> _priceOverrideCache = {};
  int _expiringLotCount = 0;
  int _expiredLotCount = 0;
  bool _expiryBannerDismissed = false;
  _SellInvoiceTab get _tab => _tabs[_activeTab];

  String? _storeIdLast;
  bool _disposing = false;

  /// Trong dispose() không tra Provider được (context đã gỡ → lỗi null check, mất lưu
  /// «Phiếu in treo» khi rời màn bán) → dùng giá trị đọc gần nhất.
  String? get _storeId {
    if (_disposing) return _storeIdLast;
    return _storeIdLast =
        Provider.of<AuthProvider>(context, listen: false).user?.storeId;
  }

  Map<String, double> get _currentPriceOverrides {
    final id = _tab.priceListId;
    if (id == null || id.isEmpty) return const {};
    return _priceOverrideCache[id] ?? const {};
  }

  void _collapseExpandedCartRow() {
    if (_expandedCartRowId == null) return;
    setState(() {
      _expandedCartRowId = null;
      _expandedCartMode = null;
    });
  }

  void _toggleCartRowExpand(int rowId, _CartRowExpand mode) {
    if (!_guardReadOnlyEdit()) return;
    setState(() {
      if (_expandedCartRowId == rowId && _expandedCartMode == mode) {
        // Đóng editor → mới commit ghi chú / CK / giá vào đơn (đồng bộ).
        final line = _tab.cart.where((l) => l.rowId == rowId).firstOrNull;
        if (line != null) {
          if (mode == _CartRowExpand.note) {
            _commitLineNote(line, scheduleSave: true);
          } else if (mode == _CartRowExpand.priceDiscount) {
            _commitLinePriceDiscount(line, scheduleSave: true);
          }
        }
        _expandedCartRowId = null;
        _expandedCartMode = null;
        return;
      }
      _expandedCartRowId = rowId;
      _expandedCartMode = mode;
      if (mode == _CartRowExpand.priceDiscount) {
        final line = _tab.cart.firstWhere((l) => l.rowId == rowId);
        line.priceCtrl.text = _posLinePriceText(line.unitPrice);
      }
      if (mode == _CartRowExpand.note) {
        final line = _tab.cart.firstWhere((l) => l.rowId == rowId);
        _initLineNoteSelection(line);
        unawaited(_ensureLearnedNotes(line));
      }
    });
    if (mode == _CartRowExpand.note && _expandedCartRowId == rowId) {
      posArmWebImeForGesture();
      posShowSoftKeyboard();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        posShowSoftKeyboard();
        final ctx = _cartNoteEditorKeys[rowId]?.currentContext;
        if (ctx != null) posScrollIntoViewAboveIme(ctx, alignment: 0.05);
      });
    }
  }

  List<String> _quickNotesFor(_SellCartLine line) => mergePosQuickNotes(
        line.product.saleQuickNotes,
        _learnedQuickNotes[line.product.id] ?? const [],
      );

  Future<void> _ensureLearnedNotes(_SellCartLine line) async {
    final id = line.product.id;
    if (id.isEmpty || _learnedQuickNotes.containsKey(id)) return;
    final loaded =
        await PosProductQuickNoteMemory.load(_storeId?.trim() ?? '', id);
    if (!mounted) return;
    _learnedQuickNotes[id] = loaded;
    _initLineNoteSelection(line);
    setState(() {});
  }

  Future<void> _learnQuickNote(_SellCartLine line, String note) async {
    final t = note.trim();
    if (t.isEmpty) return;
    final merged = mergePosQuickNotes(line.product.saleQuickNotes, [t]);
    line.product = line.product.copyWith(saleQuickNotes: merged);
    _learnedQuickNotes[line.product.id] = mergePosQuickNotes(
      _learnedQuickNotes[line.product.id] ?? const [],
      [t],
    );
    for (final other in _tab.cart) {
      if (other.product.id == line.product.id) {
        other.product = other.product.copyWith(saleQuickNotes: merged);
      }
    }
    _productGridKey.currentState?.applySaleQuickNotes(line.product.id, merged);
    await PosProductQuickNoteMemory.remember(
      _storeId?.trim() ?? '',
      line.product.id,
      t,
    );
    unawaited(_api.appendPosProductSaleQuickNote(line.product.id, t));
    if (mounted) setState(() {});
  }

  Future<void> _forgetQuickNote(_SellCartLine line, String note) async {
    final t = note.trim();
    if (t.isEmpty) return;
    bool same(String s) => s.toLowerCase() == t.toLowerCase();
    final merged =
        line.product.saleQuickNotes.where((s) => !same(s)).toList();
    line.product = line.product.copyWith(saleQuickNotes: merged);
    _learnedQuickNotes[line.product.id] =
        (_learnedQuickNotes[line.product.id] ?? const [])
            .where((s) => !same(s))
            .toList();
    for (final other in _tab.cart) {
      if (other.product.id != line.product.id) continue;
      other.product = other.product.copyWith(saleQuickNotes: merged);
      other.selectedQuickNotes.removeWhere(same);
      _applyLineNoteFromPicker(other);
    }
    _productGridKey.currentState?.applySaleQuickNotes(line.product.id, merged);
    await PosProductQuickNoteMemory.forget(
      _storeId?.trim() ?? '',
      line.product.id,
      t,
    );
    unawaited(_api.removePosProductSaleQuickNote(line.product.id, t));
    if (mounted) setState(() {});
  }

  void _initLineNoteSelection(_SellCartLine line) {
    final split = splitPosLineNote(line.lineNote, _quickNotesFor(line));
    line.selectedQuickNotes
      ..clear()
      ..addAll(split.selected);
    line.noteCtrl.text = split.extra;
  }

  /// Chỉ cập nhật local — chưa đồng bộ.
  void _applyLineNoteFromPicker(_SellCartLine line) {
    line.lineNote = joinPosLineNoteParts(
      selectedQuickNotes: line.selectedQuickNotes,
      extraNote: line.noteCtrl.text,
    );
  }

  /// Xác nhận ghi chú → mới autosave/đồng bộ.
  void _commitLineNote(_SellCartLine line, {bool scheduleSave = true}) {
    if (!_guardReadOnlyEdit()) return;
    final before = _kitchenLineSignature(line);
    _applyLineNoteFromPicker(line);
    _renotifyKitchenOnLineChange(line, before);
    if (scheduleSave) _scheduleDraftAutosave();
  }

  /// Phần nội dung bếp cần biết của 1 dòng: ghi chú + topping.
  String _kitchenLineSignature(_SellCartLine line) =>
      '${(line.lineNote ?? '').trim()}|'
      '${line.toppings.map((t) => '${t.id}x${t.safeQty}').join(',')}';

  /// Đổi ghi chú / topping của món đã báo: giữ nguyên số đã báo, Báo bếp chỉ in phần chênh lệch
  /// ([_SellCartLine.kitchenTicketLines]). Trước đây trả dòng về chưa báo → in lại cả món, bếp
  /// làm thêm một phần, và xóa món lúc đó không ra phiếu hủy.
  void _renotifyKitchenOnLineChange(_SellCartLine line, String signatureBefore) {
    if (!_isTableOrderMode) return;
    if (line.kitchenSentQty <= 0) return;
    if (_kitchenLineSignature(line) == signatureBefore) return;
    if (!line.kitchenContentChanged) return;
    NotificationOverlayManager().showWarning(
      title: 'Món đã đổi',
      message: tr('${line.product.name}: bấm Báo bếp để báo phần bổ sung cho bếp'),
    );
  }

  /// Xác nhận giá + chiết khấu dòng → mới đồng bộ.
  void _commitLinePriceDiscount(_SellCartLine line, {bool scheduleSave = true}) {
    if (!_guardReadOnlyEdit()) return;
    final price = _parseMoneyInput(line.priceCtrl.text);
    line.unitPrice = price.clamp(0, double.infinity);
    line.discountInput = _parseMoneyInput(line.discountCtrl.text);
    if (!line.discountIsPercent && line.discountInput > line.lineGross) {
      line.discountInput = 0;
      line.discountCtrl.text = '0';
    }
    _syncPaidAmount();
    if (scheduleSave) _scheduleDraftAutosave();
  }

  bool _tingeeEventMatchesTab(_SellInvoiceTab tab, Map<String, dynamic> event) {
    final eventOrderId =
        (event['orderId'] ?? event['OrderId'] ?? '').toString().trim();
    final eventOrderNo =
        (event['orderNo'] ?? event['OrderNo'] ?? '').toString().trim();
    final eventExternal = (event['externalOrderId'] ??
            event['ExternalOrderId'] ??
            '')
        .toString()
        .trim();
    final draftId = (tab.draftOrderId ?? '').toString().trim();
    final draftNo = (tab.draftOrderNo ?? '').trim();
    final extId = _tingeeExternalIdOf(tab);

    if (eventOrderId.isNotEmpty &&
        draftId.isNotEmpty &&
        eventOrderId.toLowerCase() == draftId.toLowerCase()) {
      return true;
    }
    // Sự kiện ghi rõ là của ĐƠN KHÁC → không phải hóa đơn này, dù trùng số đơn nháp «TMP{ô}» (số này dùng lại
    // cho mọi đơn cùng ô — tiền về trễ của đơn trước từng chốt nhầm đơn đang mở).
    if (eventOrderId.isNotEmpty && draftId.isNotEmpty) return false;
    if (eventOrderNo.isNotEmpty) {
      // Số đơn nháp trần chỉ được khớp khi hóa đơn này chưa có mã riêng (chưa lưu thành đơn): đã có mã riêng
      // thì sự kiện phải mang đúng mã đó hoặc đúng mã định danh đơn.
      if (draftNo.isNotEmpty && eventOrderNo == draftNo && extId == draftNo) return true;
      if (extId.isNotEmpty && eventOrderNo == extId) return true;
    }
    if (eventExternal.isNotEmpty && extId.isNotEmpty && eventExternal == extId) {
      return true;
    }
    final eventTable =
        (event['tableName'] ?? event['TableName'] ?? '').toString().trim();
    if (eventTable.isNotEmpty) {
      final cur = formatPosTableLabel(
        areaName: tab.serviceAreaName,
        tableName: tab.serviceResourceName,
      );
      if (cur.isNotEmpty && eventTable == cur) return true;
    }
    return false;
  }

  bool _tingeeEventMatchesCurrentTab(Map<String, dynamic> event) =>
      _tingeeEventMatchesTab(_tab, event);

  String _tingeeExternalIdOf(_SellInvoiceTab tab) {
    final no = (tab.draftOrderNo ?? '').trim();
    if (no.isNotEmpty) return PosVietQrHelper.transferCode(no, tab.draftOrderId);
    return (tab.tingeeTransferExternalId ?? '').trim();
  }

  bool _tingeeBelongsToOtherTab(Map<String, dynamic> event) {
    for (final t in _tabs) {
      if (identical(t, _tab)) continue;
      if (_tingeeEventMatchesTab(t, event)) return true;
    }
    return false;
  }

  bool _isWaitingTingeePayment() {
    if (_tab.cart.isEmpty) return false;
    if (_hasTingeePaymentSelected()) return true;
    if (_hasMomoLoaPaymentSelected()) return true;
    return _shouldShowPaymentQrOverlay() &&
        (_resolveTransferPaymentQr()?.isTingee ?? false);
  }

  bool _tingeeEventHasOrderIdentity(Map<String, dynamic> event) {
    String pick(dynamic a, dynamic b) => (a ?? b ?? '').toString().trim();
    return pick(event['orderId'], event['OrderId']).isNotEmpty ||
        pick(event['orderNo'], event['OrderNo']).isNotEmpty ||
        pick(event['externalOrderId'], event['ExternalOrderId']).isNotEmpty;
  }

  /// Tự chốt đơn khi tiền CK về. Ngoài các điều kiện cũ ([_tingeeEventEligibleHere]): máy chủ không đòi thu ngân
  /// xử lý (`needsCashier`), và lệnh chờ do CHÍNH máy này tạo hoặc khách tự trả QR tại bàn — trước đây máy nào
  /// đang mở cùng đơn cũng tự chốt + in (2 máy ra 2 bill).
  bool _canAutoCheckoutOnTingee(Map<String, dynamic> event) {
    final info = GatewayPaymentEvent.fromMap(event);
    return shouldAutoCheckoutOnGatewayEvent(
      eligible: _tingeeEventEligibleHere(event),
      event: info,
      createdIntentHere: info.externalOrderId.isNotEmpty &&
          _tingeeIntentsCreatedHere.contains(info.externalOrderId),
    );
  }

  /// Sự kiện tiền về thuộc hóa đơn đang mở trên máy này (và máy này được thu tiền).
  bool _tingeeEventEligibleHere(Map<String, dynamic> event) {
    if (_checkingOut || _parking || _tab.cart.isEmpty) return false;
    // Tài khoản chỉ order: không tự hoàn tất giỏ (máy chủ cũng chặn) — máy thu ngân / máy chủ xử lý.
    if (!Provider.of<PermissionProvider>(context, listen: false).canPosPay()) {
      return false;
    }
    if (!PosPaymentGatewayApi.isTingeeEnabled(_paymentGatewaySettings) &&
        !_loaMomoAutoConfirm) {
      return false;
    }
    if (_tingeeEventMatchesCurrentTab(event)) return true;
    if (!_isWaitingTingeePayment() || _tingeeBelongsToOtherTab(event)) {
      return false;
    }
    // Đơn bàn/online khác: server tự hoàn tất — không checkout giỏ hiện tại.
    if (_tingeeEventHasOrderIdentity(event)) return false;
    return true;
  }


  void _ensureTingeePaymentLine() {
    // Đang thu qua loa MoMo → giữ dòng «MoMo», không đổi thành Tingee (hóa đơn ghi đúng nguồn tiền).
    if (_hasMomoLoaPaymentSelected()) {
      for (final pay in _tab.paymentLines) {
        if (pay.sourceKey != _PosPaymentSource.momoLoaKey) continue;
        if (pay.amount <= 0 && _grandTotal > 0) {
          pay.amount = _grandTotal;
          pay.amountCtrl.text = _moneyFmt.format(_grandTotal);
        }
      }
      _syncPaidAmount();
      return;
    }
    if (!_hasTingeePaymentSelected()) {
      final due = _grandTotal;
      if (_tab.paymentLines.isEmpty) {
        _tab.paymentLines.add(_SellPaymentLine(sourceKey: 'tingee'));
      }
      // Tiền Tingee về thay cho phần CHUYỂN KHOẢN: đổi dòng không phải tiền mặt đầu tiên (đơn chỉ một dòng thì
      // đổi dòng đó). Trước đây luôn đổi dòng đầu — [tiền mặt 100k, VietQR 200k] thành [Tingee 100k, VietQR 200k]:
      // phần tiền mặt bị ghi Tingee.
      final lines = _tab.paymentLines;
      final first = lines.length == 1
          ? lines.first
          : lines.firstWhere((p) => p.sourceKey != _PosPaymentSource.cashKey,
              orElse: () => lines.first);
      first.sourceKey = 'tingee';
      if (first.amount <= 0 && due > 0) {
        first.amount = due;
        first.amountCtrl.text = due > 0 ? _moneyFmt.format(due) : '';
      }
    } else {
      for (final pay in _tab.paymentLines) {
        if (!_isTingeeSourceKey(pay.sourceKey)) continue;
        if (pay.amount <= 0 && _grandTotal > 0) {
          pay.amount = _grandTotal;
          pay.amountCtrl.text = _moneyFmt.format(_grandTotal);
        }
      }
    }
    _syncPaidAmount();
  }

  double _tingeeExpectedAmount() {
    for (final pay in _tab.paymentLines) {
      if (_isAutoConfirmSourceKey(pay.sourceKey) && pay.amount > 0) return pay.amount;
    }
    return _grandTotal;
  }

  /// Khách chuyển ít hơn số trên QR (server báo «Chuyển khoản thiếu» hoặc tổng đã nhận thấp hơn).
  /// Máy chủ mới gửi `receivedAmount` = tổng đã nhận (cộng cả lần chuyển bù), cũ chỉ có `amount`.
  bool _tingeeEventUnderpaid(Map<String, dynamic> event) =>
      gatewayEventUnderpaid(GatewayPaymentEvent.fromMap(event), _tingeeExpectedAmount());

  void _onTingeePaymentConfirmed(Map<String, dynamic> event) {
    if (!mounted) return;
    final message =
        (event['message'] ?? event['Message'] ?? '').toString().trim();
    if (_tingeeEventEligibleHere(event) && _tingeeEventUnderpaid(event)) {
      // receivedAmount = tổng đã nhận (cộng các lần chuyển bù); máy chủ cũ chỉ gửi amount.
      final raw = event['receivedAmount'] ?? event['ReceivedAmount'] ?? event['amount'] ?? event['Amount'];
      _cdUnderpaidTab = _tab;
      _cdQrReceivedTab = null;
      _cdUnderpaidGot = raw is num ? raw.toDouble() : (double.tryParse('${raw ?? ''}') ?? 0);
      _scheduleCustomerDisplayPublish(delayMs: 0);
      NotificationOverlayManager().showError(
        title: tr('Khách chuyển khoản thiếu'),
        message: message.isNotEmpty
            ? message
            : tr('Số tiền nhận được ít hơn số cần thu — kiểm tra rồi thu thêm'),
      );
      return;
    }
    // Máy chủ không tự xác nhận (chuyển trùng, đơn đã đóng, tiền chưa khớp đơn, hết lượt, loa chưa xác thực…):
    // chỉ báo, không đổi dòng thanh toán / không chốt — thu ngân kiểm tra rồi tự bấm thanh toán.
    if (GatewayPaymentEvent.fromMap(event).needsCashier == true) {
      NotificationOverlayManager().showWarning(
        title: tr('Tiền về — thu ngân kiểm tra'),
        message: message.isNotEmpty
            ? message
            : tr('Khoản chuyển khoản này chưa được tự xác nhận — kiểm tra rồi bấm thanh toán'),
        duration: const Duration(seconds: 8),
      );
      return;
    }
    NotificationSound().playPaymentSuccess();
    if (_canAutoCheckoutOnTingee(event)) {
      _completeTingeePaidOrder(
        message.isNotEmpty
            ? message
            : tr('Đang hoàn tất đơn và in hóa đơn…'),
      );
      return;
    }
    // Chỉ thu QR khi tiền về đúng của hóa đơn này. Tiền của đơn khác (loa MoMo báo MỌI lần khách chuyển)
    // trước đây cũng tắt QR + đổi dòng thanh toán của khách đang chờ.
    if (_isWaitingTingeePayment() && _tingeeEventMatchesCurrentTab(event)) {
      setState(() {
        _paymentQrOverlayDismissed = true;
        _ensureTingeePaymentLine();
        _cdQrReceivedTab = _tab;
        _cdUnderpaidTab = null;
      });
      _refreshMobilePay();
      _scheduleCustomerDisplayPublish(delayMs: 50);
    }
    NotificationOverlayManager().show(
      title: tr('Đã nhận chuyển khoản'),
      message: message.isNotEmpty
          ? message
          : tr('Xem tab Xác nhận CK nếu đơn đang mở máy khác'),
      type: NotificationType.success,
      playSound: false,
    );
  }

  /// [announce]: đọc loa ở máy này (luồng poll — không có event SignalR để loa tự đọc).
  void _completeTingeePaidOrder(String message, {bool announce = false}) {
    if (_checkingOut || _parking) return;
    _stopTingeeIntentPoll();
    if (announce) {
      NotificationSound().playPaymentSuccess();
      unawaited(PosQrOrderVoiceAlert.instance
          .speak(tr('Đã thanh toán chuyển khoản thành công')));
    }
    if (mounted) {
      setState(() {
        _paymentQrOverlayDismissed = true;
        _tabletPaymentStage = true;
        _ensureTingeePaymentLine();
        _forceInvoicePrintOnce = true;
        _cdQrReceivedTab = _tab;
        _cdUnderpaidTab = null;
      });
    } else {
      _forceInvoicePrintOnce = true;
      _paymentQrOverlayDismissed = true;
    }
    _refreshMobilePay();
    _scheduleCustomerDisplayPublish(delayMs: 50);
    NotificationOverlayManager().show(
      title: tr('Đã nhận chuyển khoản'),
      message: message,
      type: NotificationType.success,
      playSound: false,
    );
    unawaited(_checkout().whenComplete(() {
      if (mounted) _closeMobilePayIfDone();
    }));
  }

  @override
  void initState() {
    super.initState();
    AppFullscreen.active.addListener(_onAppFullscreenChanged);
    PosManagerApproval.attach(context, snapshot: _remoteApprovalSnapshot);
    PosNotifyFocus.enter();
    // Khuyến mãi có thể áp riêng từng chi nhánh → đổi chi nhánh bán thì tải lại.
    BranchSession.instance.addListener(_onBranchForPromotions);
    WidgetsBinding.instance.addObserver(this);
    PosSellStoreSettings.saved.addListener(_onStoreSettingsSaved);
    _startStorePrintPoll();
    unawaited(_loadCachedSlotIds());
    unawaited(_loadMobileScanPref());
    // Đang xem "Tất cả chi nhánh" → hỏi bán tại chi nhánh nào (đơn, kho, quỹ gắn chi nhánh đó).
    if (BranchSession.instance.isAll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && BranchSession.instance.isAll) BranchViewStrip.pick(context);
      });
    }
    _tabs.first.paymentLines
        .add(_SellPaymentLine(sourceKey: _PosPaymentSource.cashKey));
    HardwareKeyboard.instance.addHandler(_onKey);
    // Cân điện tử nối máy (cổng COM / Web Serial): nối lại nếu đã bật; ô khối lượng trên thanh trên.
    PosScaleReader.instance.addListener(_onScaleChanged);
    unawaited(PosScaleReader.instance.ensureStarted());
    void scrollSearch() {
      if (!_productSearchFocus.hasFocus) return;
      final ctx = _productSearchFocus.context;
      if (ctx != null) posScrollIntoViewAboveIme(ctx);
    }
    _productSearchFocus.addListener(scrollSearch);
    _floorSearchFocus.addListener(() {
      if (!_floorSearchFocus.hasFocus) return;
      final ctx = _floorSearchFocus.context;
      if (ctx != null) posScrollIntoViewAboveIme(ctx);
    });
    _customerSearchFocus.addListener(() {
      if (!_customerSearchFocus.hasFocus) return;
      final ctx = _customerSearchFocus.context;
      if (ctx != null) posScrollIntoViewAboveIme(ctx);
    });
    ScreenRefreshNotifier.posSellStockPatch.addListener(_syncCartStockFromPatch);
    ScreenRefreshNotifier.posPriceLists.addListener(_onPriceListsChanged);
    unawaited(_loadPromotions());
    // Nạp lại định kỳ: chương trình mới / hàng cận hạn đổi trong ngày.
    _promotionsTimer = Timer.periodic(const Duration(minutes: 10), (_) => unawaited(_loadPromotions()));
    ScreenRefreshNotifier.posSellIndustry.addListener(_onSellIndustryChanged);
    PosSellPrintSettings.revision.addListener(_loadPrintSettings);
    NavigationNotifier.posHandleSystemBack = _onSystemBack;
    _floorRealtime.start((event) {
      if (!mounted) return;
      final reason = PosSyncReasons.of(event);
      // Thiết lập đổi: xử lý ở luồng gốc bên dưới (bộ gom sự kiện có thể nuốt sự kiện này khi sự kiện bàn đến liền sau).
      if (reason == 'settingschanged') return;
      // Chỉ đồng bộ HĐ khi sự kiện đụng tới đơn / bàn đang mở trên máy này
      // (trước đây mọi sự kiện bàn nào cũng kéo mọi máy gọi invoice-slots + chi tiết đơn).
      if (!_floorEventTouchesMyTabs(event, reason)) return;
      _draftSyncDebounce?.cancel();
      _draftSyncDebounce = Timer(const Duration(milliseconds: 350), () {
        if (mounted) unawaited(_syncHeldDraftTabs());
      });
    });
    // Mất kết nối realtime rồi nối lại → có thể đã lỡ sự kiện: đồng bộ ngay.
    _signalRConnSub = SignalRService().onConnectionStateChanged.listen((connected) {
      if (connected && mounted) unawaited(_syncHeldDraftTabs());
    });
    _qrOnlineSignalSub = SignalRService().onPosFloorChanged.listen((event) {
      final reason =
          (event['reason'] ?? event['Reason'] ?? '').toString().toLowerCase();
      if (reason == 'settingschanged') {
        if (mounted) _onSellIndustryChanged();
        // Máy khác đổi tài khoản ngân hàng / cổng thanh toán (máy chủ phát settingsChanged): trước đây chỉ nạp lúc
        // mở màn → QR chuyển khoản vẫn hiện tài khoản cũ; giờ nạp lại (gom 2 giây).
        _paymentSourcesReloadDebounce?.cancel();
        _paymentSourcesReloadDebounce = Timer(const Duration(seconds: 2), () {
          if (mounted) unawaited(_loadPaymentSources());
        });
        return;
      }
      // Máy khác bật / tắt / sửa khuyến mãi (máy chủ phát catalogChanged cho /api/pos/promotions): nạp lại ngay —
      // trước đây chờ tới 10 phút, máy bán tự áp chương trình đã tắt (thu ngân không quyền giảm giá bị chặn khi lưu).
      if (reason == 'catalogchanged') {
        _promotionsReloadDebounce?.cancel();
        _promotionsReloadDebounce = Timer(const Duration(seconds: 2), () {
          if (mounted) unawaited(_loadPromotions());
        });
      }
      if (reason == 'qronlineorder' || reason == 'qronlinestatus') {
        if (_qrOnlineFeatureEnabled && mounted) {
          unawaited(_refreshQrOnlinePending());
        }
      }
      // Phiếu bếp server tự gửi (QR / online / Tingee) không in được: máy chủ đã trả món về «chưa báo bếp».
      if (reason == 'kitchenunprinted' && mounted) {
        final msg = (event['message'] ?? event['Message'] ?? '').toString();
        NotificationOverlayManager().showWarning(
          title: 'Phiếu bếp chưa in',
          message: msg.isNotEmpty ? msg : tr('Có món chưa ra phiếu bếp — mở bàn và báo bếp lại'),
          relatedEntityType: kPosPrintNotifyKind,
          duration: const Duration(seconds: 12),
        );
        // Bàn đang mở trên máy này: tải lại để món hiện «chưa báo bếp» (không thì bấm Báo bếp ra «không có món mới»).
        final orderId = (event['orderId'] ?? event['OrderId'] ?? '').toString().toLowerCase();
        if (orderId.isNotEmpty && (_tab.draftOrderId ?? '').toLowerCase() == orderId) {
          unawaited(_pullServerOrderIntoTab(_tab, quiet: true));
        }
      }
      // Bếp đổi trạng thái món (KDS): cập nhật huy hiệu «Đang làm / Xong / Đã ra» của bàn đang mở.
      if (reason == 'kds' && mounted) {
        final orderId = (event['orderId'] ?? event['OrderId'] ?? '').toString().toLowerCase();
        _kdsStatusDebounce?.cancel();
        _kdsStatusDebounce = Timer(const Duration(milliseconds: 500), () {
          if (mounted) unawaited(_refreshKitchenPrepStatus(orderId));
        });
      }
      // Hội viên gym quét thẻ hết hạn / hết buổi: báo ngay ở màn bán (trước đây chỉ báo khi đang mở màn check-in).
      if (reason == 'gym_scan') _onGymScan(event);
    });
    _notifSignalSub = SignalRService().onNewNotification.listen((_) {
      if (mounted) unawaited(_refreshSystemUnreadNotifications());
    });
    ScreenRefreshNotifier.notifications
        .addListener(_onNotificationsRefreshNotifier);
    PosPaymentGatewayListener.instance
        .addListener(_onTingeePaymentConfirmed);
    NavigationNotifier.pendingOpenQrOnlineOrders
        .addListener(_onPendingQrOnlineOrdersChanged);
    NavigationNotifier.pendingOpenQrOnlineDraftId
        .addListener(_onPendingQrOnlineDraftChanged);
    NavigationNotifier.pendingOpenTableOrderId
        .addListener(_onPendingTableOrderChanged);
    NavigationNotifier.pendingSellCustomerId.addListener(_onPendingSellCustomer);
    _startSellBadgePolling();
    unawaited(PosQrOrderVoiceAlert.instance.start(
            canTakePayment: () => context.mounted && context.read<PermissionProvider>().canPosPay()));
    // Đo mạng cửa hàng (ping / lỗi gọi server / realtime / máy in LAN) → báo cáo «Mạng cửa hàng».
    unawaited(PosNetworkMonitor.instance.start());
    // Bán offline / giữ giỏ khi mất mạng.
    PosNetworkMonitor.instance.reachable.addListener(_onReachabilityChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      PosOfflineService.instance.isLiveCart = (k) =>
          _tabs.any((t) => t.localKey == k) || _offlineTableTabs.values.any((t) => t.localKey == k);
      unawaited(PosOfflineService.instance.init(_storeId));
    });
    unawaited(_bootstrapSellScreen());
  }

  StreamSubscription<bool>? _signalRConnSub;

  bool _floorEventTouchesMyTabs(Map<String, dynamic> event, String reason) {
    if (reason == 'catalogchanged') return false;
    final orderId = PosSyncReasons.id(event, 'orderId');
    final resourceId = PosSyncReasons.id(event, 'resourceId');
    if (orderId == null && resourceId == null) {
      // Sự kiện chung (sơ đồ, đặt bàn, bếp…) không đổi HĐ đang mở trên máy này.
      return PosSyncReasons.floorOps.contains(reason);
    }
    for (final t in _tabs) {
      if (orderId != null && (t.draftOrderId ?? '').toLowerCase() == orderId) return true;
      if (resourceId != null && (t.serviceResourceId ?? '').toLowerCase() == resourceId) {
        return true;
      }
    }
    // Đơn quầy mới / HĐ dùng chung đổi trên máy khác, hoặc chuyển / gộp bàn sang bàn của mình.
    return reason == 'slotsaved' || PosSyncReasons.floorOps.contains(reason);
  }

  void _onNotificationsRefreshNotifier() {
    if (mounted) unawaited(_refreshSystemUnreadNotifications());
  }

  /// App chạy nền (ẩn / tạm dừng) — các vòng hỏi định kỳ nghỉ, mở lại thì tải ngay.
  bool _appInBackground = false;

  /// Màn bán đang hiện: app không chạy nền và không bị ẩn sau tab khác của hub POS (TickerMode tắt).
  bool get _pollsActive =>
      mounted && !_appInBackground && TickerMode.getNotifier(context).value;

  void _startSellBadgePolling() {
    _sellBadgePollTimer?.cancel();
    _sellBadgePollTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!_pollsActive) return;
      unawaited(_refreshSystemUnreadNotifications());
      if (_qrOnlineFeatureEnabled) {
        unawaited(_refreshQrOnlinePending());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      unawaited(_saveTabNames());
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _appInBackground = true;
      // App xuống nền khi còn món chưa lưu lên máy chủ → giữ một bản trên máy phòng hệ điều hành tắt app.
      for (final t in _tabs) {
        if (t.localDirty && t.cart.isNotEmpty && !t.draftReadOnly) _snapshotTabOffline(t);
      }
    } else if (state == AppLifecycleState.resumed) {
      _appInBackground = false;
    }
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(_storePrintTick());
      // Mở lại app: HĐ có thể đã đổi ở máy khác trong lúc chạy nền.
      unawaited(_syncHeldDraftTabs());
      unawaited(_refreshSystemUnreadNotifications());
      if (_qrOnlineFeatureEnabled) {
        unawaited(_refreshQrOnlinePending());
      }
    }
  }

  /// Check-in gym «Bán / gia hạn gói» (mở từ menu) → chọn sẵn khách trên hóa đơn đang mở.
  void _onPendingSellCustomer() {
    final id = NavigationNotifier.pendingSellCustomerId.value;
    if (id == null || id.isEmpty || !mounted) return;
    NavigationNotifier.pendingSellCustomerId.value = null;
    unawaited(_selectCustomerById(id));
  }

  void _onPendingQrOnlineOrdersChanged() {
    _maybeOpenPendingQrOnlineOrders();
  }

  void _onPendingQrOnlineDraftChanged() {
    unawaited(_maybeOpenPendingQrOnlineDraft());
  }

  Timer? _kdsStatusDebounce;

  /// Chỉ cập nhật trạng thái bếp trên dòng giỏ của bàn đang mở (không nạp lại giỏ — tránh đè món đang sửa).
  /// [orderId] rỗng = sự kiện bếp không kèm đơn → vẫn kiểm bàn đang mở.
  Future<void> _refreshKitchenPrepStatus(String orderId) async {
    final current = (_tab.draftOrderId ?? '').toLowerCase();
    if (current.isEmpty || !_isTableOrderMode) return;
    if (orderId.isNotEmpty && orderId != current) return;
    if (!_tab.cart.any((l) => l.kitchenSentQty > 0)) return;
    final tab = _tab;
    final json = await _fetchDraftOrderJson(tab.draftOrderId!);
    if (!mounted || json == null || !identical(tab, _tab)) return;
    final order = PosSaleOrder.fromJson(json);
    var changed = false;
    for (final c in tab.cart) {
      if (c.kitchenSentQty <= 0) continue;
      // Ghép theo hàng + phiên order; trùng nhiều dòng thì bỏ qua (không đoán).
      final matches = order.lines
          .where((l) => l.productId == c.product.id && l.kitchenRound == c.kitchenRound)
          .toList();
      if (matches.length != 1) continue;
      final m = matches.first;
      final st = (m.kitchenPrepStatus ?? 'none').toLowerCase();
      if (st != c.kitchenPrepStatus || m.kitchenDoneQty != c.kitchenDoneQty) {
        c.kitchenPrepStatus = st;
        c.kitchenDoneQty = m.kitchenDoneQty;
        changed = true;
      }
    }
    if (changed && mounted) setState(() {});
  }

  void _onPendingTableOrderChanged() {
    unawaited(_maybeOpenPendingTableOrder());
  }

  /// Bấm thông báo «Bàn X: món đã xong» / «Gửi thu ngân»: mở đúng bàn như bấm trên sơ đồ.
  /// Đơn đã thanh toán / không còn thì thôi (bàn đã trả).
  Future<void> _maybeOpenPendingTableOrder() async {
    final id = NavigationNotifier.pendingOpenTableOrderId.value;
    if (id == null || id.isEmpty || !_sellReady || !mounted) return;
    NavigationNotifier.pendingOpenTableOrderId.value = null;
    if (_tab.draftOrderId == id) {
      if (_floorMapVisible) setState(() => _floorMapVisible = false);
      return;
    }
    final json = await _fetchDraftOrderJson(id);
    if (!mounted || json == null) return;
    final order = PosSaleOrder.fromJson(json);
    if (order.status != 'Draft') {
      NotificationOverlayManager().showInfo(
        title: tr('Đơn đã đóng'),
        message: tr('Bàn này đã thanh toán hoặc đã hủy'),
      );
      return;
    }
    await _attachFloorResult({
      'saleOrderId': id,
      'sessionId': order.resourceSessionId,
      'resourceId': order.serviceResourceId,
      'resourceName': order.serviceResourceName,
      'areaName': order.serviceAreaName,
      'startedAt': json['serviceStartedAt'],
    });
  }

  Future<void> _maybeOpenPendingQrOnlineDraft() async {
    final id = NavigationNotifier.pendingOpenQrOnlineDraftId.value;
    if (id == null || id.isEmpty || !_sellReady || !mounted) return;
    NavigationNotifier.pendingOpenQrOnlineDraftId.value = null;
    final openPay = NavigationNotifier.pendingOpenQrOnlinePay.value;
    NavigationNotifier.pendingOpenQrOnlinePay.value = false;
    setState(() {
      _sellMode = _SellMode.delivery;
      _floorMapVisible = false;
      _catalogPaneKept = true;
      _mobileProductPickerOpen = false;
    });
    await _openDraftOrder(id, silent: true, forceClaim: true);
    // _openDraftOrder(silent: true) chỉ nhả cờ tạm dừng tự lưu khi !silent (luồng gắn bàn tự nhả) — ở đây không
    // ai nhả → món gọi thêm sau đó không lên máy chủ, không đồng bộ máy khác.
    if (mounted) _suspendDraftAutosave = false;
    if (!mounted) return;
    final orderJson = await _fetchDraftOrderJson(id);
    if (orderJson != null) {
      await _ensureOnlineOrderCustomer(PosSaleOrder.fromJson(orderJson));
    }
    if (!mounted) return;
    if (_tab.draftOrderId == id &&
        openPay &&
        Provider.of<PermissionProvider>(context, listen: false).canPosPay()) {
      setState(() => _tabletPaymentStage = _tab.cart.isNotEmpty);
    }
  }

  static String _sellSettingsCacheKey(String storeId) =>
      'pos_sell_industry_settings_cache_v1_$storeId';

  /// Thiết lập ngành (sell-settings) lần trước của cửa hàng này, null nếu chưa có.
  Future<Map<String, dynamic>?> _readCachedSellSettings(String? storeId) async {
    if (storeId == null || storeId.isEmpty) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_sellSettingsCacheKey(storeId));
      if (raw == null || raw.isEmpty) return null;
      final data = jsonDecode(raw);
      return data is Map ? Map<String, dynamic>.from(data) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeCachedSellSettings(
      String? storeId, Map<String, dynamic> res) async {
    if (storeId == null || storeId.isEmpty) return;
    if (res['isSuccess'] != true || res['data'] is! Map) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_sellSettingsCacheKey(storeId), jsonEncode(res['data']));
    } catch (_) {}
  }

  /// Gom tải cấu hình + slot một lần rồi mới mở UI (bỏ flicker setState rời).
  Future<void> _bootstrapSellScreen() async {
    await _ensurePosDeviceIdentity();
    if (!mounted) return;

    // Catalog decode song song lúc chờ industry — lần mở lưới/sơ đồ không đụng disk lại.
    final earlyStoreId = _storeId?.trim();
    if (earlyStoreId != null && earlyStoreId.isNotEmpty) {
      unawaited(PosSellCatalogCache.instance.warmup(earlyStoreId));
    }

    unawaited(() async {
      await PosPrintOrchestrator.instance.refreshConfig();
      await _refreshLabelPrinterReady();
    }());
    unawaited(PosProductPrinterService.instance.preload());

    final storeFut = PosSellStoreSettings.load(peekServer: false);
    final printFut = PosSellPrintSettings.load();
    final thermalFut = PosThermalPrinterSettings.load();
    final industryFut = _api.getPosSellSettings();
    final sellersFut = _api.getPosSellSellers();
    final priceListsFut = _api.getPosPriceLists();
    var banksFut = _api.getPosBankAccounts();
    final eInvFut = _api.getPosEInvoiceSettings();
    final gatewayFut = _api.getPosPaymentGatewaySettings();
    final momoCfgFut = _api.getMomoAutoConfirmConfig();
    final shippingFut = _api.getPosShippingEnabled();

    final baseStore = await storeFut;
    final printS = await printFut;
    final thermal = await thermalFut;
    // Thiết lập ngành lần trước lưu trên máy → mở màn bán ngay, không chờ mạng (trước đây
    // spinner tới 8 giây). Bản mới từ server áp vào lần setState đầy đủ bên dưới.
    final cachedIndustryData = await _readCachedSellSettings(earlyStoreId);
    final industryRes = cachedIndustryData != null
        ? <String, dynamic>{'isSuccess': true, 'data': cachedIndustryData}
        : await industryFut;
    if (!mounted) return;

    ({PosStoreSellSettingsDto? industry, _SellMode sellMode, PosSellStoreSettings store})
        deriveSell(Map<String, dynamic> res) {
      PosStoreSellSettingsDto? industry;
      var sellMode = _SellMode.quick;
      if (res['isSuccess'] == true && res['data'] is Map) {
        industry = PosStoreSellSettingsDto.fromJson(
            Map<String, dynamic>.from(res['data'] as Map));
        switch (industry.defaultSellMode) {
          case 'normal':
            sellMode = _SellMode.normal;
          case 'delivery':
            sellMode = _SellMode.delivery;
          default:
            sellMode = _SellMode.quick;
        }
      }
      var store = baseStore.withServerTax(industry?.extraJson);
      store = store.withServerReceiptStore(industry?.extraJson);
      store = store.withServerFees(industry?.extraJson);
      store = store.withServerVietQr(industry?.extraJson);
      return (industry: industry, sellMode: sellMode, store: store);
    }

    var derived = deriveSell(industryRes);
    var industry = derived.industry;
    var sellMode = derived.sellMode;
    var store = derived.store;
    // Không tự ghi thuế của máy này lên cửa hàng khi máy chủ chưa có (trước đây: chuyển thiết lập thuế cũ chỉ lưu
    // trên máy). Ghi ngầm, không chờ, lại ghi cả phụ thu / VietQR của máy → đè thiết lập máy khác; thu ngân không
    // có quyền thì lỗi im lặng. Thuế cửa hàng đặt trong Thiết lập; chưa đặt thì máy dùng mặc định của máy.
    if (cachedIndustryData == null) {
      unawaited(_writeCachedSellSettings(earlyStoreId, industryRes));
    }

    setState(() {
      _storeSettings = store;
      _applyPrintSettings(printS);
      _thermalPrintSettings = thermal;
      _industrySettings = industry;
      _sellMode = sellMode;
      for (final t in _tabs) {
        t.vatRate = store.defaultVatRate;
      }
      _sellReady = true;
      if (_useFloorAsPrimary) _catalogPaneKept = true;
    });
    _scheduleCatalogPrefetch();
    final warmupStoreId = _storeId?.trim();
    if (warmupStoreId != null &&
        warmupStoreId.isNotEmpty &&
        warmupStoreId != earlyStoreId) {
      unawaited(PosSellCatalogCache.instance.warmup(warmupStoreId));
    }

    final sellersRes = await sellersFut;
    final priceListsRes = await priceListsFut;
    var banksRes = await banksFut;
    if (banksRes['isSuccess'] != true) {
      banksRes = await _api.getBankAccounts();
    }
    final eInvRes = await eInvFut;
    final gatewayRes = await gatewayFut;
    final momoCfgRes = await momoCfgFut;
    final shippingRes = await shippingFut;
    if (!mounted) return;

    // Đã mở màn bằng bản lưu trên máy → áp bản mới từ server (đã tải song song).
    if (cachedIndustryData != null) {
      final freshRes = await industryFut;
      if (!mounted) return;
      if (freshRes['isSuccess'] == true && freshRes['data'] is Map) {
        unawaited(_writeCachedSellSettings(earlyStoreId, freshRes));
        derived = deriveSell(freshRes);
        industry = derived.industry;
        sellMode = derived.sellMode;
        store = derived.store;
      }
    }

    final shippingCarriers = _parseEnabledShippingCarriers(shippingRes);

    // Sellers
    final sellers = <Map<String, dynamic>>[];
    if (sellersRes['isSuccess'] == true && sellersRes['data'] is List) {
      for (final e in sellersRes['data'] as List) {
        if (e is Map) sellers.add(Map<String, dynamic>.from(e));
      }
    }
    Map<String, dynamic>? self;
    for (final item in sellers) {
      if (item['isSelf'] == true) {
        self = item;
        break;
      }
    }
    // Người bán = tài khoản đang đăng nhập. Không lấy người đầu danh sách: tài khoản không gắn
    // nhân viên (chủ / quản lý) trước đây ghi nhầm đơn cho người khác. null → server ghi theo tài khoản.
    final defaultSellerId = self?['employeeId']?.toString();

    // Banks / payment sources
    final accounts = <BankAccount>[];
    if (banksRes['isSuccess'] == true && banksRes['data'] is List) {
      for (final raw in banksRes['data'] as List) {
        final account = BankAccount.fromJson(raw as Map<String, dynamic>);
        if (account.isActive) accounts.add(account);
      }
    }
    Map<String, dynamic>? gatewaySettings;
    if (gatewayRes['isSuccess'] == true && gatewayRes['data'] is Map) {
      gatewaySettings =
          Map<String, dynamic>.from(gatewayRes['data'] as Map);
    }
    if (PosPaymentGatewayApi.isTingeeEnabled(gatewaySettings)) {
      var refresh = await _api.getPosBankAccounts();
      if (refresh['isSuccess'] != true) {
        refresh = await _api.getBankAccounts();
      }
      if (refresh['isSuccess'] == true && refresh['data'] is List) {
        accounts.clear();
        for (final raw in refresh['data'] as List) {
          if (raw is! Map) continue;
          final account =
              BankAccount.fromJson(Map<String, dynamic>.from(raw));
          if (account.isActive) accounts.add(account);
        }
      }
    }
    final sources = <_PosPaymentSource>[_PosPaymentSource.cash];
    if (PosPaymentGatewayApi.isTingeeEnabled(gatewaySettings)) {
      sources.add(_PosPaymentSource.fromTingee());
    }
    if (accounts.isNotEmpty) {
      final qrAccount = PosVietQrHelper.resolveAccount(
        accounts,
        preferredId: store.vietQrBankAccountId,
      );
      if (qrAccount != null) {
        sources.add(_PosPaymentSource.fromVietQR(qrAccount));
      }
      for (final account in accounts) {
        sources.add(_PosPaymentSource.fromBank(account));
      }
    }
    // Loa MoMo đã lưu mẫu VietQR → là một nguồn chuyển khoản riêng (cửa hàng chỉ có loa,
    // không có STK ngân hàng / Tingee vẫn thu chuyển khoản được).
    _applyMomoConfig(momoCfgRes);
    if (_loaMomoAccount() != null) sources.add(_PosPaymentSource.fromMomoLoa());

    // Price lists (meta only — overrides after UI ready)
    final priceLists = <PosPriceList>[];
    PosPriceList? defaultPriceList;
    if (priceListsRes['isSuccess'] == true && priceListsRes['data'] is List) {
      for (final e in priceListsRes['data'] as List) {
        priceLists.add(PosPriceList.fromJson(e as Map<String, dynamic>));
      }
      defaultPriceList = pickDefaultPosPriceList(priceLists);
    }

    setState(() {
      _storeSettings = store;
      _applyPrintSettings(printS);
      _thermalPrintSettings = thermal;
      _industrySettings = industry;
      if (eInvRes['isSuccess'] == true && eInvRes['data'] is Map) {
        _eInvoiceSettings = PosEInvoiceSettings.fromJson(
            Map<String, dynamic>.from(eInvRes['data'] as Map));
        _quickIssueEInvoice = _eInvoiceSettings.defaultIssueAtCheckout;
      }
      _sellMode = sellMode;
      _sellSellers = sellers;
      _defaultSellerEmployeeId = defaultSellerId;
      _bankAccounts = accounts;
      _paymentSources = sources;
      _paymentGatewaySettings = gatewaySettings;
      _applyMomoConfig(momoCfgRes);
      _priceLists = priceLists;
      _enabledShippingCarriers = _orderShippingCarriers(
        shippingCarriers,
        preferAhamoveFirst: industry?.sellProfile.usesFloorPlan == true,
      );
      for (final t in _tabs) {
        t.vatRate = store.defaultVatRate;
        t.sellerEmployeeId ??= defaultSellerId;
        if (t.priceListId == null && defaultPriceList != null) {
          t.priceListId = defaultPriceList.id;
          t.priceListLabel = defaultPriceList.name;
        }
        _ensureDefaultPaymentLines(t);
      }
      if (!_appliedFeeDefaultsOnce) {
        for (final t in _tabs) {
          if (t.cart.isEmpty && t.draftOrderId == null) {
            t.applyFeeDefaults(store);
          }
        }
        _appliedFeeDefaultsOnce = true;
      }
      _syncPaidAmount();
    });

    unawaited(PosPrintConfigSession.instance.warmUpIfStale(
      warehouseTemplateId: printS.warehouseTemplateId,
    ));

    _applyCustomerDisplayConfig(industry);
    unawaited(_bootstrapCustomerDisplay());
    unawaited(_refreshSystemUnreadNotifications());
    unawaited(_loadExpiryLotSummary());
    if (_tab.priceListId != null) {
      unawaited(() async {
        await _ensurePriceOverrides(_tab.priceListId!, force: true);
        if (mounted) await _applyPriceListToCart();
      }());
    }

    // Print queue + invoice slots — không chặn first paint.
    unawaited(() async {
      await _loadPendingPrintQueueFromDisk();
      if (!mounted) return;
      await _bootstrapInvoiceSlots();
      if (!mounted) return;
      _onPendingSellCustomer();
    }());
    _scheduleCatalogPrefetch();
    _maybeOpenPendingQrOnlineOrders();
    _maybeOpenPendingQrOnlineDraft();
    unawaited(_maybeOpenPendingTableOrder());
    unawaited(_bootstrapQrOnlineToolbar());
  }

  bool _posModuleInPackage(String code) {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final user = Provider.of<AuthProvider>(context, listen: false).user;
    return PermissionNavigation.canAccessModule(
      code,
      allowedModules: user?.allowedModules,
      perm: perm,
      role: user?.role,
    );
  }

  Future<void> _bootstrapQrOnlineToolbar() async {
    if (!_posModuleInPackage('PosQrOrder')) return;
    final res = await _api.getPosQrOrderTables();
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) return;
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final enabled =
        data['enableOnline'] == true || data['EnableOnline'] == true;
    setState(() => _qrOnlineFeatureEnabled = enabled);
    if (enabled) await _refreshQrOnlinePending();
  }

  Future<void> _refreshQrOnlinePending() async {
    final res = await _api.getPosQrOnlineOrders(status: 'pending');
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) return;
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final raw = data['orders'] ?? data['Orders'];
    final list = <PosOnlineToolbarOrder>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! Map) continue;
        final j = Map<String, dynamic>.from(e);
        list.add(PosOnlineToolbarOrder(
          id: (j['id'] ?? j['Id'] ?? '').toString(),
          orderNo: (j['orderNo'] ?? j['OrderNo'] ?? '').toString(),
          customerName:
              (j['customerName'] ?? j['CustomerName'] ?? '').toString(),
          phone: (j['phone'] ?? j['Phone'] ?? '').toString(),
          total: (j['total'] as num?)?.toDouble() ??
              (j['Total'] as num?)?.toDouble() ??
              0,
          statusLabel: (j['statusLabel'] ?? j['StatusLabel'] ?? tr('Chờ xác nhận'))
              .toString(),
        ));
      }
    }
    // Danh sách không đổi → không dựng lại màn bán (vòng hỏi 20 giây).
    if (_sameOnlineToolbar(_qrOnlinePending, list)) return;
    setState(() => _qrOnlinePending = list);
  }

  static bool _sameOnlineToolbar(
      List<PosOnlineToolbarOrder> a, List<PosOnlineToolbarOrder> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (x.id != y.id ||
          x.total != y.total ||
          x.statusLabel != y.statusLabel ||
          x.customerName != y.customerName ||
          x.orderNo != y.orderNo ||
          x.phone != y.phone) {
        return false;
      }
    }
    return true;
  }

  Future<void> _openQrOnlineOrdersScreen({String? highlightId}) async {
    final id = highlightId?.trim();
    if (id != null && id.isNotEmpty) {
      NavigationNotifier.notificationHighlightId.value = id;
    }
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PosHubScope(
          embeddedInHub: PosHubScope.of(context),
          pushedSubPage: true,
          child: PosQrOnlineOrdersScreen(highlightOrderId: id),
        ),
      ),
    );
    if (mounted && _qrOnlineFeatureEnabled) {
      await _refreshQrOnlinePending();
    }
  }

  Widget? _buildOnlineOrdersToolbarButton({
    Color iconColor = _barFg,
    bool labeled = true,
  }) {
    if (!_qrOnlineFeatureEnabled) return null;
    if (!_posModuleInPackage('PosQrOrder')) return null;
    return PosOnlineOrdersToolbarButton(
      pending: _qrOnlinePending,
      iconColor: iconColor,
      labeled: labeled,
      onOpenAll: () => unawaited(_openQrOnlineOrdersScreen()),
      onOpenOrder: (o) =>
          unawaited(_openQrOnlineOrdersScreen(highlightId: o.id)),
    );
  }

  void _maybeOpenPendingQrOnlineOrders() {
    if (!NavigationNotifier.pendingOpenQrOnlineOrders.value) return;
    if (PosHubScope.of(context)) return;
    NavigationNotifier.pendingOpenQrOnlineOrders.value = false;
    final highlight = NavigationNotifier.notificationHighlightId.value;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _openQrOnlineOrdersScreen(highlightId: highlight);
    });
  }

  Future<void> _bootstrapCustomerDisplay() async {
    final hasSecondary =
        await CustomerDisplaySync.instance.hasSecondaryDisplay();
    if (mounted) {
      setState(() => _hasSecondaryCustomerDisplay = hasSecondary);
    } else {
      _hasSecondaryCustomerDisplay = hasSecondary;
    }
    if (!CustomerDisplaySync.instance.enabled && !hasSecondary) return;
    await CustomerDisplaySync.instance.startListening(pollStorage: false);
    if (!CustomerDisplaySync.instance.enabled) return;
    // Luôn đẩy state (kể cả máy 1 màn) để khi mở màn phụ / popup nhận được bill.
    await _refreshCustomerDisplayPromos();
    _scheduleCustomerDisplayPublish();
    if (hasSecondary && CustomerDisplaySync.instance.autoOpenWanted) {
      await CustomerDisplaySync.instance.openSecondary();
    }
  }

  Future<void> _ensurePosDeviceIdentity() async {
    final d = await PosDeviceIdentity.get();
    if (!mounted) return;
    _posDeviceId = d.id;
    _posDeviceName = d.name;
    CustomerDisplaySync.instance.deviceId = d.id;
  }

  Future<void> _loadPaymentSources() async {
    final gatewayRes = await _api.getPosPaymentGatewaySettings();
    final momoCfgRes = await _api.getMomoAutoConfirmConfig();
    var res = await _api.getPosBankAccounts();
    if (res['isSuccess'] != true) {
      res = await _api.getBankAccounts();
    }
    if (!mounted) return;

    final accounts = <BankAccount>[];
    if (res['isSuccess'] == true && res['data'] is List) {
      for (final raw in res['data'] as List) {
        final account = BankAccount.fromJson(raw as Map<String, dynamic>);
        if (account.isActive) accounts.add(account);
      }
    }

    final sources = <_PosPaymentSource>[_PosPaymentSource.cash];
    Map<String, dynamic>? gatewaySettings;
    if (gatewayRes['isSuccess'] == true && gatewayRes['data'] is Map) {
      gatewaySettings =
          Map<String, dynamic>.from(gatewayRes['data'] as Map);
    }
    if (PosPaymentGatewayApi.isTingeeEnabled(gatewaySettings)) {
      sources.add(_PosPaymentSource.fromTingee());
    }
    if (accounts.isNotEmpty) {
      final qrAccount = PosVietQrHelper.resolveAccount(
        accounts,
        preferredId: _storeSettings.vietQrBankAccountId,
      );
      if (qrAccount != null) {
        sources.add(_PosPaymentSource.fromVietQR(qrAccount));
      }
      for (final account in accounts) {
        sources.add(_PosPaymentSource.fromBank(account));
      }
    }
    _applyMomoConfig(momoCfgRes);
    if (_loaMomoAccount() != null) sources.add(_PosPaymentSource.fromMomoLoa());

    setState(() {
      _bankAccounts = accounts;
      _paymentSources = sources;
      _paymentGatewaySettings = gatewaySettings;
    });
  }

  Future<void> _loadSellSellers() async {
    final res = await _api.getPosSellSellers();
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! List) return;

    final list = (res['data'] as List)
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    Map<String, dynamic>? self;
    for (final item in list) {
      if (item['isSelf'] == true) {
        self = item;
        break;
      }
    }
    final defaultId = self?['employeeId']?.toString();

    setState(() {
      _sellSellers = list;
      _defaultSellerEmployeeId = defaultId;
      for (final t in _tabs) {
        t.sellerEmployeeId ??= defaultId;
      }
    });
  }

  Future<void> _loadPriceLists() async {
    final res = await _api.getPosPriceLists();
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      // Bảng giá lỗi không chặn bán hàng — dùng giá gốc SP
      return;
    }
    if (res['data'] is! List) return;

    _priceOverrideCache.clear();

    final lists = (res['data'] as List)
        .map((e) => PosPriceList.fromJson(e as Map<String, dynamic>))
        .toList();
    final defaultList = pickDefaultPosPriceList(lists);

    setState(() {
      _priceLists = lists;
      if (_tab.priceListId == null && defaultList != null) {
        _tab.priceListId = defaultList.id;
        _tab.priceListLabel = defaultList.name;
      }
    });

    if (_tab.priceListId != null) {
      await _ensurePriceOverrides(_tab.priceListId!, force: true);
      if (mounted) await _applyPriceListToCart();
    }
  }

  void _onBranchForPromotions() => unawaited(_loadPromotions());

  Future<void> _loadPromotions() async {
    final res = await _api.getPosPromotions(activeOnly: true);
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() {
      _promotions = (res['data'] as List)
          .map((e) => PosPromotion.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    });
  }

  /// Tính khuyến mãi cho hóa đơn: gán tiền giảm từng dòng + giảm hóa đơn (không đụng giảm tay).
  void _applyPromotionsFor(_SellInvoiceTab tab) {
    if (_promotions.isEmpty) {
      if (tab.promo == null && tab.cart.every((c) => c.promoDiscount == 0)) return;
      for (final c in tab.cart) {
        c.promoDiscount = 0;
        c.promoLabel = null;
      }
      tab.promo = null;
    } else {
      final result = computePosPromotions(
        promotions: _promotions,
        now: DateTime.now(),
        hasCustomer: tab.customer != null,
        lines: [
          for (final c in tab.cart)
            PosPromoLine(
              key: '${c.rowId}',
              productId: c.product.id,
              categoryId: c.product.categoryId,
              hasBarcode: (c.variant?.barcode ?? c.product.barcode ?? '').trim().isNotEmpty,
              qty: c.qty,
              gross: c.lineGross,
              manualDiscount: c.manualDiscountAmount,
            ),
        ],
      );
      for (final c in tab.cart) {
        c.promoDiscount = result.lineDiscount['${c.rowId}'] ?? 0;
        final labels = result.lineLabels['${c.rowId}'];
        c.promoLabel = labels == null || labels.isEmpty ? null : labels.join(', ');
      }
      tab.promo = result.isEmpty ? null : result;
    }
    final gross = tab.cart.fold<double>(0, (a, c) => a + c.lineGross);
    final lineDisc = tab.cart.fold<double>(0, (a, c) => a + c.discountAmount);
    tab.applyDiscount((gross - lineDisc).clamp(0, double.infinity).toDouble());
  }

  int? _promoAppliedSig;

  /// Dấu vân tay đầu vào của [_applyPromotionsFor] (kể cả kết quả đã gán) — giống nhau thì
  /// bỏ qua. Theo phút để khung giờ khuyến mãi bắt đầu / kết thúc vẫn được tính lại.
  int _promoInputSig(_SellInvoiceTab tab) => Object.hash(
        identityHashCode(_promotions),
        identityHashCode(tab),
        tab.customer != null,
        tab.discountIsPercent,
        tab.discountInput,
        tab.discount,
        identityHashCode(tab.promo),
        DateTime.now().millisecondsSinceEpoch ~/ 60000,
        Object.hashAll([
          for (final c in tab.cart)
            Object.hash(
              c.rowId,
              c.product.id,
              c.product.categoryId,
              c.variant?.barcode ?? c.product.barcode,
              c.qty,
              c.lineGross,
              c.manualDiscountAmount,
              c.promoDiscount,
              c.promoLabel,
            ),
        ]),
      );

  /// Gọi trong build: chỉ chạy lại tính khuyến mãi khi giỏ / khách / giờ thay đổi
  /// (trước đây tính lại mỗi lần vẽ — mỗi phím gõ, mỗi lần chọn bàn).
  void _applyPromotionsIfChanged(_SellInvoiceTab tab) {
    if (_promoAppliedSig == _promoInputSig(tab)) return;
    _applyPromotionsFor(tab);
    _promoAppliedSig = _promoInputSig(tab);
  }

  /// JSON khuyến mãi lưu vào đơn.
  String? _promotionsJsonFor(_SellInvoiceTab tab) =>
      tab.promo?.toOrderJson({for (final c in tab.cart) '${c.rowId}': c.promoSaveKey});

  /// Thêm hàng tặng / mua kèm được gợi ý vào giỏ.
  Future<void> _addPromoSuggestion(PosPromoSuggestion s) async {
    final res = await _api.getPosProduct(s.productId);
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) {
      NotificationOverlayManager().showError(title: 'Không thêm được', message: s.productName);
      return;
    }
    final p = PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map));
    await _addPick(PosPurchaseLookupPick(product: p), mergeIfSame: true, addQty: s.qty);
  }

  void _onPriceListsChanged() {
    _cachedDesktopProductPane = null;
    _cachedProductPaneSig = null;
    _priceOverrideCache.clear();
    final id = _tab.priceListId;
    if (id == null || id.isEmpty) return;
    unawaited(() async {
      await _ensurePriceOverrides(id, force: true);
      // Giá dòng đổi theo bảng giá mới → lưu đơn tạm (trước đây chỉ đổi trên màn, máy chủ / máy khác vẫn giá cũ).
      if (mounted && await _applyPriceListToCart()) _scheduleDraftAutosave();
    }());
  }

  Future<Map<String, double>> _ensurePriceOverrides(
    String priceListId, {
    bool force = false,
  }) async {
    if (!force) {
      final cached = _priceOverrideCache[priceListId];
      if (cached != null) return cached;
    }

    final res = await _api.getPosPriceListResolvedPrices(priceListId);
    final map = res['isSuccess'] == true && res['data'] is List
        ? buildPosPriceOverrideMap(res['data'] as List)
        : <String, double>{};
    _priceOverrideCache[priceListId] = map;
    return map;
  }

  /// Gắn lại giá giỏ theo bảng hiện tại (overrides rỗng → về giá catalog). Trả true nếu có dòng đổi giá.
  Future<bool> _applyPriceListToCart({VoidCallback? onMutate}) async {
    final tab = _tab;
    final overrides = _currentPriceOverrides;
    final lines = List<_SellCartLine>.from(tab.cart);
    // Tải ĐVT song song, mỗi hàng một lần — trước đây gọi lần lượt từng dòng (giỏ 20 món = 20 lượt mạng nối nhau).
    final needApi = <String, PosProduct>{
      for (final l in lines)
        if (!posProductHasEmbeddedSellViews(l.product)) l.product.id: l.product,
    };
    final loaded = await Future.wait(needApi.values.map((p) => loadPosSellUnitViews(_api, p)));
    if (!mounted) return false;
    final apiViews = <String, List<PosProductUnitView>>{};
    var k = 0;
    for (final id in needApi.keys) {
      apiViews[id] = loaded[k++];
    }
    var priceChanged = false;
    for (final line in lines) {
      if (!tab.cart.contains(line)) continue;
      var views = posProductHasEmbeddedSellViews(line.product)
          ? buildPosSellUnitViewsFromProduct(line.product)
          : (apiViews[line.product.id] ?? const <PosProductUnitView>[]);
      views = applyPosPriceListToViews(views, line.product, overrides);
      final fresh = views
              .where((v) =>
                  v.viewKey == line.activeViewKey ||
                  (v.variantId == line.variantId && v.unitId == line.unitId))
              .firstOrNull ??
          (views.isNotEmpty ? views.first : null);
      if (fresh == null) continue;
      // Giá đang khác giá tự động của ĐVT (thu ngân sửa tay / tiền giờ lấy giá giờ mặc định của phòng) → giữ giá.
      // Trước đây đổi bảng giá đặt lại mọi dòng = giá bảng: phòng tính giờ về 0đ, giá sửa tay mất.
      final manualPrice = line.unitViews.isNotEmpty &&
          (line.unitPrice - line.activeView.basePrice).abs() > 0.005;
      final keepTimedRate = line.product.isTimedService && fresh.basePrice <= 0 && line.unitPrice > 0;
      line.unitViews = views;
      line.activeViewKey = fresh.viewKey;
      line.unitLabel = fresh.label;
      line.displayCode = fresh.displayCode;
      line.unitId = fresh.unitId;
      line.variantId = fresh.variantId;
      if (manualPrice || keepTimedRate) continue;
      if ((line.unitPrice - fresh.basePrice).abs() > 0.005) priceChanged = true;
      line.unitPrice = fresh.basePrice;
      line.priceCtrl.text = _posLinePriceText(fresh.basePrice);
    }
    if (!mounted) return priceChanged;
    if (!identical(tab, _tab)) return priceChanged;
    // Đổi bảng giá: luôn phân bổ lại TT + ép rebuild panel (kể cả sheet mobile).
    _tab.paymentsManuallyEdited = false;
    _tab.paidManuallyEdited = false;
    setState(() => _syncPaidAmount());
    _notifyPaymentUi(onMutate);
    return priceChanged;
  }

  Future<void> _selectPriceList(PosPriceList list, {VoidCallback? onMutate}) async {
    final overrides = await _ensurePriceOverrides(list.id, force: true);
    if (!mounted) return;
    _tab.priceListId = list.id;
    _tab.priceListLabel = list.name;
    await _applyPriceListToCart(onMutate: onMutate);
    _scheduleDraftAutosave();
    if (!mounted) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã đổi bảng giá',
      message: tr('${list.name} · ${overrides.length} mức giá'),
    );
  }

  Future<void> _clearPriceListSelection({
    String label = 'Bảng giá chung',
    VoidCallback? onMutate,
  }) async {
    _tab.priceListId = null;
    _tab.priceListLabel = label;
    await _applyPriceListToCart(onMutate: onMutate);
    _scheduleDraftAutosave();
  }

  _PosPaymentSource _sourceByKey(String key) {
    return _paymentSources.firstWhere(
      (s) => s.key == key,
      orElse: () => _PosPaymentSource.cash,
    );
  }

  @override
  void dispose() {
    _disposing = true;
    PosManagerApproval.detach(context);
    BranchSession.instance.removeListener(_onBranchForPromotions);
    PosNotifyFocus.leave();
    _voucherRevalidateTimer?.cancel();
    _storePrintPollTimer?.cancel();
    PosPaymentGatewayListener.instance
        .removeListener(_onTingeePaymentConfirmed);
    _stopTingeeIntentPoll();
    if (identical(NavigationNotifier.posHandleSystemBack, _onSystemBack)) {
      NavigationNotifier.posHandleSystemBack = null;
    }
    NavigationNotifier.pendingOpenQrOnlineOrders
        .removeListener(_onPendingQrOnlineOrdersChanged);
    NavigationNotifier.pendingOpenQrOnlineDraftId
        .removeListener(_onPendingQrOnlineDraftChanged);
    NavigationNotifier.pendingOpenTableOrderId
        .removeListener(_onPendingTableOrderChanged);
    _kdsStatusDebounce?.cancel();
    NavigationNotifier.pendingSellCustomerId.removeListener(_onPendingSellCustomer);
    AppFullscreen.active.removeListener(_onAppFullscreenChanged);
    if (_isPosFullscreen && !kIsWeb) {
      unawaited(AppFullscreen.exit());
    }
    unawaited(_persistPendingPrintQueue());
    PosPendingPrintSink.instance.detach(_pendingPrintSinkListener);
    _timedBillingTimer?.cancel();
    _floorActiveTotals.dispose();
    _stopDraftLockHeartbeat();
    _floorRealtime.dispose();
    PosNetworkMonitor.instance.reachable.removeListener(_onReachabilityChanged);
    PosOfflineService.instance.isLiveCart = null;
    _signalRConnSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    PosSellStoreSettings.saved.removeListener(_onStoreSettingsSaved);
    _qrOnlineSignalSub?.cancel();
    _promotionsReloadDebounce?.cancel();
    _paymentSourcesReloadDebounce?.cancel();
    _notifSignalSub?.cancel();
    _sellBadgePollTimer?.cancel();
    ScreenRefreshNotifier.notifications
        .removeListener(_onNotificationsRefreshNotifier);
    _draftAutosaveTimer?.cancel();
    _draftSyncDebounce?.cancel();
    _customerSearchDebounce?.cancel();
    _customerDisplayPublishTimer?.cancel();
    _cdPaidTimer?.cancel();
    // Rời màn bán hàng → màn khách về màn chờ (không treo hóa đơn / mã QR cũ trước mặt khách).
    if (CustomerDisplaySync.instance.enabled || _hasSecondaryCustomerDisplay) {
      _customerDisplayPublishEpoch++;
      unawaited(CustomerDisplaySync.instance.publishIdle());
    }
    _floorQuietRefreshTimer?.cancel();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    if (deviceId != null && deviceName != null) {
      for (final t in _tabs) {
        final id = t.draftOrderId;
        if (id == null || id.isEmpty || t.draftReadOnly) continue;
        unawaited(_api.unlockPosSaleDraft(
          id,
          deviceId: deviceId,
          deviceName: deviceName,
        ));
      }
    }
    ScreenRefreshNotifier.posSellStockPatch.removeListener(_syncCartStockFromPatch);
    ScreenRefreshNotifier.posPriceLists.removeListener(_onPriceListsChanged);
    _promotionsTimer?.cancel();
    ScreenRefreshNotifier.posSellIndustry.removeListener(_onSellIndustryChanged);
    PosSellPrintSettings.revision.removeListener(_loadPrintSettings);
    HardwareKeyboard.instance.removeHandler(_onKey);
    PosScaleReader.instance.removeListener(_onScaleChanged);
    _tabScrollCtrl.dispose();
    _productSearchFocus.dispose();
    _floorSearchCtrl.dispose();
    _floorSearchFocus.dispose();
    _customerSearchFocus.dispose();
    for (final t in _tabs) {
      t.dispose();
    }
    super.dispose();
  }

  /// Nút Back Android = cùng logic nút quay về trên UI.
  Future<bool> _onSystemBack() async {
    if (!mounted) return false;
    if (_mobileProductPickerOpen) {
      setState(() => _mobileProductPickerOpen = false);
      return true;
    }
    if (_tabletPaymentStage) {
      setState(() {
        _tabletPaymentStage = false;
        _paymentQrOverlayDismissed = false;
      });
      _scheduleCustomerDisplayPublish(delayMs: 50);
      return true;
    }
    if (_useFloorAsPrimary && !_floorMapVisible) {
      await _returnToFloorMap();
      return true;
    }
    // Khớp nút «Về SBOX HRM» / trang chủ trên thanh bán hàng.
    _goMobileSellHome();
    return true;
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    // Màn khác / hộp thoại đang đè lên màn bán (check-in, thanh toán QR, sửa SL…) → không bắt phím.
    // Trước đây F3 / F4 vẫn chạy ngầm, nhảy con trỏ vào ô tìm của màn bán bị che.
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return false;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.f1) {
      unawaited(_showShortcutHelp());
      return true;
    }
    if (key == LogicalKeyboardKey.f2) {
      if (!_showRetailInvoiceTabs || Responsive.isMobile(context)) return false;
      _newTab();
      return true;
    }
    if (key == LogicalKeyboardKey.f7) {
      unawaited(_applyScaleWeightToLastLine());
      return true;
    }
    if (key == LogicalKeyboardKey.f9) {
      _onPayShortcut();
      return true;
    }
    if (key == LogicalKeyboardKey.escape && _tabletPaymentStage && !Responsive.isMobile(context)) {
      // Esc ở màn thanh toán = quay lại hóa đơn (như nút ←).
      setState(() {
        _tabletPaymentStage = false;
        _paymentQrOverlayDismissed = false;
      });
      _scheduleCustomerDisplayPublish(delayMs: 50);
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.f3) {
      _productSearchFocus.requestFocus();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.f4) {
      _customerSearchFocus.requestFocus();
      if (_tab.customer == null &&
          _isWalkInCustomerQuery(_tab._customerSearchCtrl.text)) {
        _tab._customerSearchCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _tab._customerSearchCtrl.text.length,
        );
      }
      return true;
    }
    return false;
  }

  // ─── Nhắc công nợ khách ───────────────────────────────────────────────────
  /// Tóm tắt nợ đọc mới từ máy chủ theo khách (số nợ trên đối tượng khách có thể cũ: máy khác vừa thu nợ / bán nợ).
  final Map<String, ({Map<String, dynamic> data, DateTime at})> _debtSummaries = {};
  final Set<String> _debtLoading = {};

  /// Nợ hiện tại của khách: số mới đọc (≤ 1 phút) nếu có, không thì số trên đối tượng khách.
  double _customerDebtOf(PosCustomer c) {
    final d = _debtSummaries[c.id];
    final v = d?.data['currentDebt'];
    return v is num ? v.toDouble() : c.currentDebt;
  }

  /// Thẻ / gói hiện có của khách (spa / gym) — để màn thanh toán báo hạn sau khi mua thêm.
  final Map<String, List<Map<String, dynamic>>> _gymBalances = {};

  Future<void> _loadGymBalances(String customerId) async {
    if (customerId.isEmpty) return;
    // Cửa hàng tắt «Gói buổi» (đổi ngành) nhưng đang bán gói trong giỏ vẫn cần thẻ hiện có của khách.
    if (_industrySettings?.enableSessionPacks != true &&
        !_tab.cart.any((l) => l.product.sessionPackCount > 0)) {
      return;
    }
    try {
      final res = await _api.getGymCustomerBalances(customerId);
      if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
      setState(() => _gymBalances[customerId] = [
            for (final e in res['data'] as List)
              if (e is Map) Map<String, dynamic>.from(e),
          ]);
    } catch (_) {}
  }

  /// «Thẻ hiện có đến 21/11 → sau khi mua: đến 21/01» — trước lễ tân không biết mua thêm có cộng nối tiếp.
  Widget _buildSessionPackPreview() {
    final c = _tab.customer;
    if (c == null) return const SizedBox.shrink();
    final packLines = _tab.cart.where((l) => l.product.sessionPackCount > 0).toList();
    if (packLines.isEmpty) return const SizedBox.shrink();
    final balances = _gymBalances[c.id];
    if (balances == null) {
      unawaited(_loadGymBalances(c.id));
      return const SizedBox.shrink();
    }
    final now = DateTime.now();
    final dmy = DateFormat('dd/MM/yyyy');
    DateTime? exp(Map b) => DateTime.tryParse('${b['expiresAt'] ?? ''}')?.toLocal();
    final active = balances.where((b) => b['status'] == 'Active' || b['status'] == 'Frozen').toList();
    DateTime? cardEnd;
    for (final b in active.where((b) => b['unlimited'] == true)) {
      final e = exp(b);
      if (e != null && e.isAfter(now) && (cardEnd == null || e.isAfter(cardEnd))) cardEnd = e;
    }
    // Buổi còn theo từng gói (tên gói) — gói thường và gói PT trừ riêng, không cộng chung.
    int leftOf(String name) => active
        .where((b) => b['unlimited'] != true && '${b['packageName'] ?? ''}'.trim().toLowerCase() == name.trim().toLowerCase())
        .fold<int>(0, (a, b) => a + ((b['remainingSessions'] as num?)?.toInt() ?? 0));
    final lines = <String>[];
    var start = cardEnd != null && cardEnd.isAfter(now) ? cardEnd : now;
    final addByPack = <String, int>{};
    for (final l in packLines) {
      final p = l.product;
      final qty = l.qty.round().clamp(1, 999);
      if (p.sessionPackCount >= 9999) {
        start = start.add(Duration(days: (p.sessionPackValidDays > 0 ? p.sessionPackValidDays : 30) * qty));
      } else {
        addByPack[p.name] = (addByPack[p.name] ?? 0) + p.sessionPackCount * qty;
      }
    }
    if (packLines.any((l) => l.product.sessionPackCount >= 9999)) {
      lines.add(cardEnd != null
          ? 'Thẻ hiện có đến ${dmy.format(cardEnd)} → sau khi mua: đến ${dmy.format(start)} (cộng nối tiếp)'
          : 'Chưa có thẻ còn hạn → thẻ mới đến ${dmy.format(start)}');
    }
    addByPack.forEach((name, add) {
      final left = leftOf(name);
      lines.add(left > 0
          ? '$name: còn $left buổi → sau khi mua: ${left + add} buổi'
          : '$name: gói mới $add buổi');
    });
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: SboxColors.brand50,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.card_membership_outlined, size: 18, color: SboxColors.brand700),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            tr(lines.join('\n')),
            style: const TextStyle(fontSize: 12.5, color: SboxColors.slate900, fontWeight: FontWeight.w600),
          ),
        ),
      ]),
    );
  }

  Future<void> _refreshCustomerDebt(PosCustomer c, {bool alert = false, bool force = false}) async {
    final cached = _debtSummaries[c.id];
    if (!force && cached != null && DateTime.now().difference(cached.at) < const Duration(minutes: 1)) {
      if (alert) _alertCustomerDebt(c, cached.data);
      return;
    }
    if (!_debtLoading.add(c.id)) return;
    try {
      final res = await _api.getPosCustomerDebtSummary(c.id);
      if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
      final data = Map<String, dynamic>.from(res['data'] as Map);
      setState(() => _debtSummaries[c.id] = (data: data, at: DateTime.now()));
      if (alert && _tab.customer?.id == c.id) _alertCustomerDebt(c, data);
    } finally {
      _debtLoading.remove(c.id);
    }
  }

  String _debtDetailText(Map<String, dynamic> d) {
    final count = (d['openOrderCount'] as num?)?.toInt() ?? 0;
    final days = (d['oldestDays'] as num?)?.toInt() ?? 0;
    final overdue = (d['overdueDays'] as num?)?.toInt() ?? 0;
    final limit = (d['debtLimit'] as num?)?.toDouble();
    final avail = (d['availableCredit'] as num?)?.toDouble();
    return [
      if (count > 0) '$count đơn còn nợ',
      if (count > 0 && days > 0) 'lâu nhất $days ngày',
      if (overdue > 0) 'QUÁ HẠN $overdue ngày',
      if (limit != null) 'hạn mức ${_moneyFmt.format(limit)} đ (còn ${_moneyFmt.format(avail ?? 0)} đ)',
    ].join(' · ');
  }

  /// Bán ghi nợ: vượt hạn mức / có đơn quá hạn → cửa hàng chặn thì báo, không thì hỏi xác nhận. true = được ghi nợ.
  Future<bool> _confirmCreditSale(PosCustomer c, double due) async {
    await _refreshCustomerDebt(c);
    if (!mounted) return false;
    final d = _debtSummaries[c.id]?.data;
    if (d == null) return true;
    final debt = (d['currentDebt'] as num?)?.toDouble() ?? c.currentDebt;
    final limit = (d['debtLimit'] as num?)?.toDouble();
    final overdue = (d['overdueDays'] as num?)?.toInt() ?? 0;
    final problems = <String>[
      if (limit != null && debt + due > limit)
        'Vượt hạn mức: nợ hiện tại ${_moneyFmt.format(debt)} đ + đơn này ${_moneyFmt.format(due)} đ '
            '= ${_moneyFmt.format(debt + due)} đ > hạn mức ${_moneyFmt.format(limit)} đ',
      if (overdue > 0) 'Có đơn nợ quá hạn $overdue ngày (${d['oldestOrderNo'] ?? ''})',
    ];
    if (problems.isEmpty) return true;
    final blocked = (limit != null && debt + due > limit && d['blockOverLimit'] == true) ||
        (overdue > 0 && d['blockOverdue'] == true);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: SboxColors.danger, size: 40),
        title: Text(tr(blocked ? 'Không ghi nợ được cho ${c.name}' : 'Ghi nợ cho ${c.name}?')),
        content: Text(tr('${problems.join('\n')}\n\n'
            '${blocked ? 'Cửa hàng đang chặn bán nợ trong trường hợp này — thu đủ tiền, thu nợ cũ trước, hoặc nâng hạn mức ở hồ sơ khách.' : 'Vẫn ghi nợ phần còn thiếu ${_moneyFmt.format(due)} đ?'}')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr(blocked ? 'Đóng' : 'Không'))),
          if (!blocked)
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Vẫn ghi nợ'))),
        ],
      ),
    );
    return ok == true;
  }

  /// Thu nợ cũ ngay sau khi thanh toán đơn (đánh dấu ở màn thanh toán).
  bool _collectOldDebtAfterPay = false;

  void _alertCustomerDebt(PosCustomer c, Map<String, dynamic> d) {
    final debt = (d['currentDebt'] as num?)?.toDouble() ?? 0;
    if (debt <= 0) return;
    final detail = _debtDetailText(d);
    final over30 = (d['over30'] as num?)?.toDouble() ?? 0;
    NotificationOverlayManager().showWarning(
      title: 'Khách còn nợ ${_moneyFmt.format(debt)} đ',
      message: tr('${c.name}${detail.isEmpty ? '' : ' · $detail'}'
          '${over30 > 0 ? ' · quá 30 ngày ${_moneyFmt.format(over30)} đ' : ''}'),
    );
  }

  /// Dòng nhắc nợ dưới ô khách hàng (màn thanh toán): số nợ, số đơn, đơn lâu nhất + Thu nợ / Sổ nợ.
  Widget _buildCustomerDebtBanner() {
    final c = _tab.customer;
    if (c == null) return const SizedBox.shrink();
    final summary = _debtSummaries[c.id]?.data;
    if (summary == null && c.currentDebt > 0 && !_debtLoading.contains(c.id)) {
      // Khách gắn sẵn trên đơn (mở lại đơn / bàn) — chưa đọc nợ mới.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_refreshCustomerDebt(c));
      });
    }
    final debt = _customerDebtOf(c);
    if (debt <= 0) return const SizedBox.shrink();
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final detail = summary == null ? '' : _debtDetailText(summary);
    final old = ((summary?['oldestDays'] as num?)?.toInt() ?? 0) > 30 ||
        ((summary?['overdueDays'] as num?)?.toInt() ?? 0) > 0;
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
      decoration: BoxDecoration(
        color: old ? SboxColors.dangerSoft : SboxColors.warningSoft,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(children: [
        Icon(Icons.account_balance_wallet_outlined,
            size: 18, color: old ? SboxColors.dangerText : SboxColors.warningText),
        const SizedBox(width: 6),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Khách còn nợ ${_moneyFmt.format(debt)} đ'),
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: old ? SboxColors.dangerText : SboxColors.warningText)),
            if (detail.isNotEmpty)
              Text(tr(detail), style: const TextStyle(fontSize: 11.5, color: SboxColors.slate700)),
          ]),
        ),
        if (perm.canEdit('PosCustomers'))
          TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () async {
              final ok = await showPosCustomerDebtCollectDialog(context, customer: c);
              if (ok == true && mounted) await _refreshCustomerDebt(c, force: true);
            },
            child: Text(tr('Thu nợ')),
          ),
        if (perm.canView('PosCustomers'))
          TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () => showPosDebtStatementPage(
              context,
              title: c.name,
              subtitle: tr('Công nợ hiện tại ${_moneyFmt.format(debt)} đ'),
              loader: (from, to) => _api.getPosCustomerStatement(c.id, from, to),
              increaseLabel: 'Phát sinh nợ',
              decreaseLabel: 'Đã thu / trả hàng',
            ),
            child: Text(tr('Sổ nợ')),
          ),
      ]),
    );
  }

  bool _scaleBadgeShown = false;

  /// Bật / tắt cân → hiện / ẩn ô khối lượng trên thanh trên (không rebuild mỗi lần số cân đổi).
  void _onScaleChanged() {
    final show = PosScaleReader.instance.settings.enabled;
    if (show != _scaleBadgeShown && mounted) setState(() => _scaleBadgeShown = show);
  }

  /// F9: lần 1 mở màn thanh toán, lần 2 (đang ở màn thanh toán) = bấm «Thanh toán».
  /// Nhãn «Thanh toán (F9)» có từ trước nhưng phím chưa từng được gắn.
  void _onPayShortcut() {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (_checkingOut || _parking) return;
    if (_tab.cart.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Chưa có hàng', message: tr('Thêm món vào đơn trước khi thanh toán.'));
      return;
    }
    if (!perm.canPosPay()) {
      NotificationOverlayManager().showWarning(title: 'Không có quyền', message: tr('Tài khoản không được thu tiền'));
      return;
    }
    if (Responsive.isMobile(context)) {
      unawaited(_openMobilePaymentScreen(perm));
      return;
    }
    if (_tabletPaymentStage) {
      // Qua cùng cổng với nút HOÀN TẤT (chặn bấm sớm, kiểm «Chỉ xem»).
      unawaited(_checkoutTapped());
    } else {
      _enterPaymentStage();
    }
  }

  /// Bảng phím tắt màn bán (F1).
  Future<void> _showShortcutHelp() async {
    const keys = [
      ('F1', 'Bảng phím tắt này'),
      ('F2', 'Thêm hóa đơn mới (bán lẻ nhiều hóa đơn)'),
      ('F3', 'Tìm hàng hóa (gõ tên / mã / quét mã vạch)'),
      ('F4', 'Tìm khách hàng'),
      ('F7', 'Lấy khối lượng từ cân cho dòng vừa thêm'),
      ('F9', 'Thanh toán — bấm lần nữa để hoàn tất'),
      ('Esc', 'Ở màn thanh toán: quay lại hóa đơn'),
      ('Ctrl + K', 'Tìm nhanh chức năng'),
      ('Máy quét', 'Quét mã vạch ở bất kỳ đâu trên màn bán → thêm vào hóa đơn'),
    ];
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          const Icon(Icons.keyboard_outlined),
          const SizedBox(width: 8),
          Text(tr('Phím tắt bán hàng')),
        ]),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final k in keys)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(children: [
                  Container(
                    width: 84,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: SboxColors.slate100,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: SboxColors.slate300),
                    ),
                    child: Text(tr(k.$1), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(child: Text(tr(k.$2), style: const TextStyle(fontSize: 13.5))),
                ]),
              ),
            const SizedBox(height: 8),
            Text(
              tr(kIsWeb
                  ? 'Trên trình duyệt: Ctrl+N / Ctrl+T / Ctrl+W là phím của trình duyệt, không dùng được cho bán hàng.'
                  : 'Phím F có thể cần giữ Fn trên laptop.'),
              style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng')))],
      ),
    );
  }

  /// Hàng bán theo kg / gram / lạng (bán số lẻ) + cân đang ổn định → SL theo đơn vị hàng. Null = không lấy.
  double? _scaleQtyFor(PosProduct p, String unitLabel, {bool force = false}) {
    final r = PosScaleReader.instance;
    if (!r.settings.enabled || !r.connected) return null;
    if (!force && !r.settings.autoWeighOnSell) return null;
    if (posScaleKgPerUnit(unitLabel) == null || !PosQtyRules.allowsDecimal(p)) return null;
    final kg = r.stableKg;
    return kg == null ? null : posScaleQtyFromKg(kg, unitLabel);
  }

  /// F7: khối lượng đang ổn định trên cân → SL dòng cuối của hóa đơn (hàng cân).
  Future<void> _applyScaleWeightToLastLine() async {
    final r = PosScaleReader.instance;
    if (!r.settings.enabled) {
      if (r.supported) await showPosScaleDeviceDialog(context);
      return;
    }
    if (_tab.cart.isEmpty) return;
    final line = _tab.cart.last;
    if (posScaleKgPerUnit(line.unitLabel) == null) {
      NotificationOverlayManager().showWarning(
          title: 'Không phải hàng cân', message: tr('«${line.product.name}» bán theo ${line.unitLabel}'));
      return;
    }
    final kg = r.stableKg ?? await r.waitStableKg();
    if (!mounted) return;
    if (kg == null) {
      NotificationOverlayManager().showWarning(
          title: 'Cân chưa ổn định', message: tr(r.connected ? 'Đặt hàng lên cân, chờ số đứng yên' : 'Mất kết nối cân'));
      return;
    }
    final qty = posScaleQtyFromKg(kg, line.unitLabel);
    final delta = qty - line.qty;
    if (delta.abs() < 1e-9) return;
    await _adjustQty(line, delta);
  }

  void _applyPrintSettings(PosSellPrintSettings s) {
    _printSettings = s;
    // Gieo chip nhanh từ thiết lập — user có thể bật/tắt cho lần TT này.
    _quickPrintInvoice = s.autoPrint;
    _quickPrintCup = s.shouldPrintCupOnPay;
    _syncCheckoutKitchenChip();
  }

  /// Chip «In bếp» lúc TT: tắt khi không còn món chưa báo. Mode auto bật lại
  /// nếu còn món mới. Tránh in thêm phiếu chế biến lúc thanh toán.
  void _syncCheckoutKitchenChip() {
    final pending = _tab.cart.any((l) => l.kitchenHasPending);
    if (!pending) {
      _quickPrintKitchen = false;
      return;
    }
    if (_printSettings.kitchenSlipPrintMode.shouldPrintOnCheckout && !_kitchenChipUserSet) {
      _quickPrintKitchen = true;
    }
  }

  Future<void> _loadPrintSettings() async {
    final prevWarehouseId = _printSettings.warehouseTemplateId;
    final s = await PosSellPrintSettings.load();
    final thermal = await PosThermalPrinterSettings.load();
    if (mounted) {
      setState(() {
        _applyPrintSettings(s);
        _thermalPrintSettings = thermal;
      });
      if (s.warehouseTemplateId != prevWarehouseId) {
        PosPrintConfigSession.instance.invalidate(warehouseTemplateOnly: true);
      }
      unawaited(PosPrintConfigSession.instance.warmUpIfStale(
        warehouseTemplateId: s.warehouseTemplateId,
      ));
    }
  }

  Future<void> _loadStoreSettings() async {
    final s = await PosSellStoreSettings.load();
    if (mounted) {
      setState(() {
        _storeSettings = s;
        for (final t in _tabs) {
          t.vatRate = s.defaultVatRate;
        }
      });
    }
  }

  Future<void> _loadIndustrySettings() async {
    final res = await _api.getPosSellSettings();
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) return;

    final raw = Map<String, dynamic>.from(res['data'] as Map);
    final dto = PosStoreSellSettingsDto.fromJson(raw);
    final prev = _industrySettings;

    // Không nhảy F&B → bán lẻ khi API thiếu/lệch sellProfile.
    final profileRaw =
        (raw['sellProfile'] ?? raw['SellProfile'])?.toString().trim();
    final profileMissing = profileRaw == null || profileRaw.isEmpty;
    final wouldDowngradeToRetail = prev != null &&
        prev.sellProfile != PosSellProfile.retail &&
        (profileMissing || dto.sellProfile == PosSellProfile.retail) &&
        profileRaw?.toLowerCase() != 'retail' &&
        profileRaw != '0';
    final effective = wouldDowngradeToRetail
        ? dto.copyWith(
            sellProfile: prev.sellProfile,
            enableResources: prev.enableResources,
            showFloorPlan: prev.showFloorPlan,
            allowProvisionalBill: prev.allowProvisionalBill,
            enableHourlyBilling: prev.enableHourlyBilling,
            enableSessionPacks: prev.enableSessionPacks,
            requireResourceOnSale: prev.requireResourceOnSale,
            enableMultiDeviceDraftLock: prev.enableMultiDeviceDraftLock,
            promptGuestCountOnOpen: prev.promptGuestCountOnOpen,
            allowNegativeStock: prev.allowNegativeStock,
            defaultHourlyProductId: prev.defaultHourlyProductId,
          )
        : dto;

    // Lưu bản mới làm bản mở màn lần sau (trước đây chỉ lúc mở màn mới ghi — máy khác đổi thiết lập thì lần mở
    // sau vẫn hiện bản cũ tới khi tải xong).
    unawaited(_writeCachedSellSettings(_storeId?.trim(), res));
    // Thuế / tên in hóa đơn / phụ thu / VietQR nằm trong ExtraJson — áp lại (trước đây chỉ áp lúc mở màn bán).
    final store = _storeSettings
        .withServerTax(effective.extraJson)
        .withServerReceiptStore(effective.extraJson)
        .withServerFees(effective.extraJson)
        .withServerVietQr(effective.extraJson);
    final vatChanged = store.defaultVatRate != _storeSettings.defaultVatRate;

    final useFloor = effective.showFloorPlan &&
        effective.sellProfile.usesFloorPlan;
    final leavingTables = prev != null &&
        prev.enableResources &&
        !effective.enableResources;
    final leavingFloor = prev != null &&
        prev.showFloorPlan &&
        !effective.showFloorPlan;
    setState(() {
      _industrySettings = effective;
      _storeSettings = store;
      // Đơn đang có món giữ % VAT đã tính; đơn trống theo % mới.
      if (vatChanged) {
        for (final t in _tabs) {
          if (t.cart.isEmpty) t.vatRate = store.defaultVatRate;
        }
      }
      if (useFloor && !_isTableOrderMode) _floorMapVisible = true;
      if (leavingTables) {
        _detachTableBindingsAfterIndustryLeave();
      }
      if (leavingTables || leavingFloor || !useFloor) {
        _floorMapVisible = false;
      }
      switch (effective.defaultSellMode) {
        case 'normal':
          _sellMode = _SellMode.normal;
        case 'delivery':
          _sellMode = _SellMode.delivery;
        default:
          _sellMode = _SellMode.quick;
      }
    });
    _applyCustomerDisplayConfig(effective);
    unawaited(_refreshCustomerDisplayPromos());
    _scheduleCustomerDisplayPublish();
    _scheduleCatalogPrefetch();
  }

  /// F&B → bán lẻ: bỏ gắn bàn trên tab để không kẹt UI đơn bàn.
  void _detachTableBindingsAfterIndustryLeave() {
    for (final t in _tabs) {
      t.serviceResourceId = null;
      t.resourceSessionId = null;
      t.serviceStartedAt = null;
      t.serviceResourceName = null;
      t.serviceAreaName = null;
      t.tableGuestCount = 0;
      t.accumulatedPauseMinutes = 0;
      t.sessionPauseLog = null;
      t.sessionPausedAt = null;
      t.sessionIsPaused = false;
      t.serviceDefaultHourlyRate = null;
    }
  }

  void _onSellIndustryChanged() {
    _cachedDesktopProductPane = null;
    _cachedProductPaneSig = null;
    _cachedDesktopFloorPane = null;
    _cachedFloorPaneSig = null;
    unawaited(_loadIndustrySettings());
  }

  bool get _industryUsesTables =>
      _industrySettings?.enableResources == true;

  /// Chỉ khi bật «Hiện sơ đồ» — không OR với tài nguyên.
  bool get _showFloorPlan =>
      _industrySettings?.showFloorPlan == true && _sellProfile.usesFloorPlan;

  bool get _allowProvisionalBill =>
      _industrySettings?.allowProvisionalBill == true;

  /// F&B / Bi-a / Salon: sơ đồ là màn chính khi bán hàng.
  bool get _useFloorAsPrimary {
    if (!_showFloorPlan) return false;
    return _sellProfile.usesFloorPlan;
  }

  /// Bán lẻ không còn tab Bán nhanh / Bán thường / Giao hàng.
  bool get _showRetailSellModeBar => false;

  /// Dựng lưới món Offstage khi đang xem sơ đồ — lần nhấn bàn không mount lần đầu.
  void _scheduleCatalogPrefetch() {
    if (!_useFloorAsPrimary || _catalogPaneKept) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _catalogPaneKept || !_useFloorAsPrimary) return;
      setState(() => _catalogPaneKept = true);
    });
  }

  PosSellProfile get _sellProfile =>
      _industrySettings?.sellProfile ?? PosSellProfile.retail;

  /// Tổng số phần trong giỏ (cộng số lượng từng món) — trước đếm số dòng: 2 Bún chả + 3 Combo hiện «2 món».
  /// Món bán số lẻ (cân ký 0,35 kg) tính là 1.
  int get _cartItemCount {
    var n = 0;
    for (final l in _tab.cart) {
      if (l.qty <= 0) continue;
      n += l.qty == l.qty.roundToDouble() ? l.qty.round() : 1;
    }
    return n;
  }

  String _lineCountText([int? n]) {
    final c = n ?? _cartItemCount;
    // Ngành dịch vụ (spa, karaoke, KS) mà giỏ có cả hàng hóa (nước, đồ ăn) → «mục», không gọi tất cả là «dịch vụ».
    final unit = _sellProfile.lineUnit == 'dịch vụ' &&
            _tab.cart.any((l) => l.product.productType != PosProductType.service)
        ? 'mục'
        : _sellProfile.lineUnit;
    // Dịch riêng đơn vị: chuỗi ghép «3 hàng» không khớp mẫu dịch → ko/ja/zh hiện «합계 (3 hàng)».
    return '$c ${tr(unit)}';
  }

  /// true = đang xem sơ đồ (chưa vào bàn).
  bool _floorMapVisible = true;
  /// Tăng mỗi lần mở/thoát bàn — hủy attach/leave nền của bàn trước.
  int _tableAttachEpoch = 0;
  bool _tableAttachStale([int? epoch]) =>
      !mounted || (epoch != null && epoch != _tableAttachEpoch);
  /// Đang mở bàn từ sơ đồ — giữ sơ đồ, không nháy giỏ trống.
  bool _tableAttachBusy = false;
  /// Mobile F&B: giữ shell bán hàng sau lần mở bàn đầu — tránh dispose/mount lại.
  bool _mobileSellKept = false;
  /// Tổng tạm tính + số bàn mở — ValueNotifier để không rebuild cả màn bán.
  final ValueNotifier<(double, int)> _floorActiveTotals =
      ValueNotifier((0, 0));
  double get _floorActiveSubtotal => _floorActiveTotals.value.$1;
  int get _floorActiveOpenCount => _floorActiveTotals.value.$2;
  /// Tablet/desktop 2 cột: true = màn thanh toán riêng (sau khi bấm
  /// "Thanh toán"), false = chọn hàng + giỏ.
  bool _tabletPaymentStage = false;
  bool _enteringPaymentStage = false;
  DateTime? _paymentStageOpenedAt;
  /// Overlay QR chờ CK trên màn chính — thu gọn được trong lúc chờ webhook.
  bool _paymentQrOverlayDismissed = false;
  Timer? _tingeeIntentPoll;
  /// CK «Confirmed» đã có trước khi mở QR — không dùng để khớp theo số tiền.
  Set<String> _tingeeSeenConfirmedIds = const {};
  /// Mã `externalOrderId` của các lệnh chờ CK mà CHÍNH máy này đã gửi thành công (trong phiên app) —
  /// chỉ máy tạo lệnh mới tự chốt + in khi tiền về (không tính khách tự trả QR tại bàn).
  final Set<String> _tingeeIntentsCreatedHere = <String>{};
  Timer? _customerDisplayPublishTimer;
  int _customerDisplayPublishEpoch = 0;
  List<CustomerDisplayPromoItem> _customerDisplayPromos = const [];
  /// Máy có display phụ thật (Android DisplayManager / Chrome Multi-Screen).
  bool _hasSecondaryCustomerDisplay = false;
  /// Đang phóng toàn màn hình (browser fullscreen / immersive).
  bool get _isPosFullscreen => AppFullscreen.isActive;
  void _onAppFullscreenChanged() {
    if (mounted) setState(() {});
  }
  int _systemUnreadNotifications = 0;
  bool _openingPendingPrintQueue = false;
  bool _qrOnlineFeatureEnabled = false;
  List<PosOnlineToolbarOrder> _qrOnlinePending = [];
  StreamSubscription<Map<String, dynamic>>? _qrOnlineSignalSub;
  Timer? _promotionsReloadDebounce;
  Timer? _paymentSourcesReloadDebounce;
  StreamSubscription<Map<String, dynamic>>? _notifSignalSub;
  Timer? _sellBadgePollTimer;

  void _scheduleCustomerDisplayPublish({int delayMs = 180}) {
    if (!_hasSecondaryCustomerDisplay &&
        !CustomerDisplaySync.instance.enabled) {
      return;
    }
    _customerDisplayPublishTimer?.cancel();
    final epoch = ++_customerDisplayPublishEpoch;
    _customerDisplayPublishTimer = Timer(Duration(milliseconds: delayMs), () {
      unawaited(_publishCustomerDisplay(epoch));
    });
  }

  void _applyCustomerDisplayConfig([PosStoreSellSettingsDto? industry]) {
    final dto = industry ?? _industrySettings;
    unawaited(() async {
      if (await PosSellPrintSettings.cacheStoreCupMode(dto?.extraJson)) {
        final next = await PosSellPrintSettings.load();
        if (mounted) setState(() => _printSettings = next);
      }
    }());
    final cfg = CustomerDisplayConfig.fromExtraJson(dto?.extraJson);
    CustomerDisplaySync.instance.applyConfig(cfg);
  }

  Future<void> _refreshCustomerDisplayPromos() async {
    final cfg = CustomerDisplaySync.instance.config;
    if (!cfg.enabled) return;
    // Resolve public-serve / Drive / Dropbox cho màn phụ.
    String pub(String? raw) => resolveCustomerDisplayMediaUrl(_api, raw);

    final videos = [
      for (final u in cfg.promoVideoUrls)
        if (pub(u).isNotEmpty)
          CustomerDisplayPromoItem(title: 'Giới thiệu', videoUrl: pub(u)),
    ];
    final customImages = [
      for (final u in cfg.promoImageUrls)
        if (pub(u).isNotEmpty)
          CustomerDisplayPromoItem(title: '', imageUrl: pub(u)),
    ];
    if (!cfg.useProductImages) {
      _customerDisplayPromos = [...videos, ...customImages];
      _scheduleCustomerDisplayPublish();
      return;
    }
    try {
      final fromProducts = <CustomerDisplayPromoItem>[];
      final storeId = _storeId?.trim() ?? '';
      List<PosProduct> products = const [];
      if (storeId.isNotEmpty) {
        final cached = await PosSellCatalogCache.instance.read(storeId);
        products = cached?.items ?? const [];
      }
      if (products.isEmpty) {
        final res = await _api.getPosProducts(
          pageSize: 60,
          isDirectSale: true,
          sortBy: PosProductSortBy.name,
          sortDesc: false,
        );
        if (res['isSuccess'] == true && res['data'] is Map) {
          final items = (res['data'] as Map)['items'] ??
              (res['data'] as Map)['Items'];
          if (items is List) {
            products = [
              for (final e in items)
                if (e is Map)
                  PosProduct.fromJson(Map<String, dynamic>.from(e)),
            ];
          }
        }
      }
      for (final p in products) {
        final resolved = pub(p.imageUrl);
        if (resolved.isEmpty) continue;
        // Ảnh hàng hóa kèm tên + giá (màn phụ hiện chú thích dưới ảnh).
        fromProducts.add(CustomerDisplayPromoItem(
          title: p.name,
          imageUrl: resolved,
          price: p.basePrice > 0 ? p.basePrice : null,
        ));
        if (fromProducts.length >= 24) break;
      }
      // Thứ tự: video → ảnh upload → ảnh SP.
      _customerDisplayPromos = [
        ...videos,
        ...customImages,
        ...fromProducts,
      ];
    } catch (_) {
      _customerDisplayPromos = [...videos, ...customImages];
    }
    _scheduleCustomerDisplayPublish();
  }

  // ───────────── Màn hình phụ khách: máy thu ngân quyết định giai đoạn, màn phụ chỉ vẽ ─────────────

  /// Ảnh chụp «Thanh toán thành công» giữ trên màn khách sau khi chốt đơn — giỏ rỗng đẩy về không ghi đè;
  /// giỏ có món mới thì bỏ; hết giờ thì về màn chờ.
  CustomerDisplayState? _cdPaidSnap;
  DateTime? _cdPaidUntil;
  Timer? _cdPaidTimer;

  /// Tiền QR đã về cho hóa đơn này (đang hoàn tất đơn) / khách chuyển thiếu — chỉ của ô hóa đơn ghi nhận.
  _SellInvoiceTab? _cdQrReceivedTab;

  /// TK thu ngân chọn trong danh sách của QR màn chính (ô hóa đơn ghi nhận).
  _SellInvoiceTab? _cdQrAccountTab;
  String? _cdQrAccountId;
  _SellInvoiceTab? _cdUnderpaidTab;
  double _cdUnderpaidGot = 0;

  void _clearCustomerDisplayPayFlags() {
    _cdQrReceivedTab = null;
    _cdUnderpaidTab = null;
    _cdUnderpaidGot = 0;
  }

  String _customerDisplayPayLabel(String sourceKey) {
    if (_isTingeeSourceKey(sourceKey)) return tr('Chuyển khoản');
    if (sourceKey == _PosPaymentSource.momoLoaKey) return tr('Chuyển khoản');
    final src = _sourceByKey(sourceKey);
    final m = src.methodLabel.trim();
    return m.isNotEmpty ? m : src.label;
  }

  /// Dữ liệu hóa đơn đang bán (món, các dòng tiền cộng được: tạm tính − KM − giảm + phí + VAT = tổng).
  CustomerDisplayState _customerDisplayOrderState({
    required CustomerDisplayPhase phase,
    String? orderNo,
  }) {
    final lines = _tab.cart.map((c) {
      final list = c.unitPrice + c.toppingExtraPerUnit;
      final paid = c.qty > 0 ? c.lineTotal / c.qty : list;
      return CustomerDisplayLine(
        name: c.product.name,
        qty: c.qty,
        unitPrice: paid,
        lineTotal: c.lineTotal,
        unitLabel: c.unitLabel,
        imageUrl: c.product.imageUrl,
        note: c.noteWithToppings,
        listUnitPrice: c.discountAmount > 0.5 ? list : null,
      );
    }).toList();
    final rawName = (_tab.serviceResourceName ?? '').trim();
    final label = rawName.isNotEmpty
        ? formatPosTableLabel(
            areaName: _tab.serviceAreaName,
            tableName: _tab.serviceResourceName,
          )
        : null;
    final fees = (_storeSettings.enableSurcharge ? _tab.surchargeAmount : 0.0) +
        (_storeSettings.enableDeliveryFee ? _tab.deliveryFee : 0.0);
    final grand = _grandTotal;
    // VAT cộng thêm (thuế đã gồm trong giá thì không hiện dòng cộng).
    final vatAdded = (grand - fees - _merchandiseAfterPromo).clamp(0.0, double.infinity).toDouble();
    final payments = <CustomerDisplayPayment>[
      for (final p in _tab.paymentLines)
        if (p.amount > 0) CustomerDisplayPayment(label: _customerDisplayPayLabel(p.sourceKey), amount: p.amount),
    ];
    final cfg = CustomerDisplaySync.instance.config;
    return CustomerDisplayState(
      mode: CustomerDisplayMode.active,
      phaseRaw: phase.name,
      tableLabel: label,
      areaName: _tab.serviceAreaName,
      orderNo: (orderNo ?? _tab.draftOrderNo)?.trim(),
      guestCount: _tab.tableGuestCount,
      lines: lines,
      subtotal: _subTotal,
      lineDiscount: _lineDiscountTotal,
      discount: _tab.discount + _tab.voucherDiscount + _tab.pointsDiscount,
      feeAmount: fees,
      vatAmount: vatAdded,
      total: grand,
      depositAmount: _tab.reservationDepositApplied,
      dueAmount: _amountAfterDeposit,
      payments: payments,
      changeAmount: _changeAmount,
      storeName: _warehouseBranchName,
      logoUrl: cfg.logoUrl,
      holdSeconds: cfg.paidHoldSeconds,
      promoItems: _customerDisplayPromos,
    );
  }

  /// Gọi ngay TRƯỚC khi xóa giỏ sau khi thu tiền thành công.
  void _holdCustomerDisplayPaid({String? orderNo}) {
    final sync = CustomerDisplaySync.instance;
    if (!_hasSecondaryCustomerDisplay && !sync.enabled) return;
    if (_tab.cart.isEmpty) return;
    final base = _customerDisplayOrderState(phase: CustomerDisplayPhase.paid, orderNo: orderNo);
    _cdPaidSnap = base.copyWith(
      paymentStatus: 'confirmed',
      paymentConfirmedMessage: tr('Thanh toán thành công'),
    );
    final hold = sync.config.paidHoldSeconds;
    _cdPaidUntil = DateTime.now().add(Duration(seconds: hold));
    _cdPaidTimer?.cancel();
    _cdPaidTimer = Timer(Duration(seconds: hold), () {
      _cdPaidSnap = null;
      _cdPaidUntil = null;
      if (mounted) _scheduleCustomerDisplayPublish(delayMs: 0);
    });
    _clearCustomerDisplayPayFlags();
  }

  Future<void> _publishCustomerDisplay([int? epoch]) async {
    final my = epoch ?? _customerDisplayPublishEpoch;
    bool stillValid() => my == _customerDisplayPublishEpoch;
    if (!stillValid()) return;

    final sync = CustomerDisplaySync.instance;
    final cfg = sync.config;
    final hasCart = _tab.cart.isNotEmpty;

    // Đang giữ «Thanh toán thành công»: chỉ một đơn mới có món mới thay được.
    // Sơ đồ bàn đang hiện thì giỏ của tab khác (bàn máy này đang giữ) không tính là đơn mới.
    final snap = _cdPaidSnap;
    if (snap != null) {
      final until = _cdPaidUntil;
      final showingCart = hasCart && !(_useFloorAsPrimary && _floorMapVisible);
      if (!showingCart && until != null && DateTime.now().isBefore(until)) {
        await sync.publish(snap.copyWith(promoItems: _customerDisplayPromos), stillValid: stillValid);
        return;
      }
      _cdPaidSnap = null;
      _cdPaidUntil = null;
      _cdPaidTimer?.cancel();
    }

    Future<void> idle() => sync.publishIdle(
          promoItems: _customerDisplayPromos,
          storeName: _warehouseBranchName,
          logoUrl: cfg.logoUrl,
          stillValid: stillValid,
        );
    if (_useFloorAsPrimary && _floorMapVisible) return idle();
    final bound = _tab.isTableBound || (_tab.serviceResourceId ?? '').isNotEmpty;
    if (!bound && !hasCart) return idle();
    if (!hasCart) {
      if (!stillValid()) return;
      await sync.publish(_customerDisplayOrderState(phase: CustomerDisplayPhase.table), stillValid: stillValid);
      return;
    }

    final payStage = _tabletPaymentStage || (_mobilePayRoute?.isActive ?? false);
    if (!payStage) {
      _cdUnderpaidTab = null;
      _cdQrReceivedTab = null;
    }
    var phase = payStage ? CustomerDisplayPhase.checkout : CustomerDisplayPhase.order;
    var state = _customerDisplayOrderState(phase: phase);

    // QR chuyển khoản: bán lẻ hiện ngay khi chọn CK; F&B chỉ khi đã vào bước thanh toán.
    final qrInfo = (_useFloorAsPrimary && !payStage) ? null : _resolveTransferPaymentQr();
    if (qrInfo != null) {
      final accounts = _accountsForTransferQr(tingee: qrInfo.isTingee);
      var pickedId = !qrInfo.isTingee && identical(_cdQrAccountTab, _tab) ? _cdQrAccountId : null;
      if (pickedId != null && !accounts.any((a) => a.id == pickedId)) pickedId = null;
      final account = PosVietQrHelper.resolveAccount(
        accounts,
        preferredId: pickedId ?? qrInfo.preferredAccountId,
      );
      if (account != null) {
        final isMomo = account.id.startsWith('momo-loa:');
        final provider = qrInfo.isTingee
            ? 'tingee'
            : (isMomo && _loaMomoAutoConfirm ? 'momo' : 'bank');
        final short = (account.bankShortName ?? '').trim();
        final bankName = short.isNotEmpty ? short : account.bankName;
        phase = CustomerDisplayPhase.qr;
        state = state.copyWith(
          phaseRaw: phase.name,
          paymentStatus: 'waiting',
          paymentQrUrl: PosVietQrHelper.qrImageUrl(
            account: account,
            amount: qrInfo.amount,
            description: qrInfo.description,
          ),
          qrPayload: PosVietQrHelper.emvPayload(
            bankBin: PosVietQrHelper.bankBinOf(account.bankCode) ?? account.bankShortName ?? '',
            accountNumber: account.accountNumber,
            amount: qrInfo.amount,
            description: qrInfo.description,
          ),
          qrAmount: qrInfo.amount,
          qrProvider: provider,
          qrReceived: identical(_cdQrReceivedTab, _tab),
          bankName: isMomo ? 'MoMo' : bankName,
          accountName: isMomo ? null : account.accountName,
          accountNo: isMomo ? null : account.accountNumber,
          transferNote: qrInfo.description,
          // Dòng «đã trả» trên màn QR chỉ gồm phần KHÔNG phải mã này.
          payments: [
            for (final p in _tab.paymentLines)
              if (p.amount > 0 &&
                  !_isAutoConfirmSourceKey(p.sourceKey) &&
                  _sourceByKey(p.sourceKey).methodType != PaymentMethodType.bankTransfer &&
                  _sourceByKey(p.sourceKey).methodType != PaymentMethodType.vietQR)
                CustomerDisplayPayment(label: _customerDisplayPayLabel(p.sourceKey), amount: p.amount),
          ],
        );
      }
    }
    if (identical(_cdUnderpaidTab, _tab)) {
      phase = CustomerDisplayPhase.underpaid;
      state = state.copyWith(
        phaseRaw: phase.name,
        receivedAmount: _cdUnderpaidGot,
        // «Cần chuyển» = số của lệnh (mã QR giờ chỉ còn phần thiếu).
        qrAmount: qrInfo != null ? qrInfo.amount + qrInfo.alreadyReceived : _tingeeExpectedAmount(),
      );
    }
    if (!stillValid()) return;
    await sync.publish(state, stillValid: stillValid);
  }

  static bool _isTingeeSourceKey(String key) => key == 'tingee';

  /// Nguồn tự báo tiền về + tự chốt đơn: Tingee, hoặc loa MoMo đã bật «Tự xác nhận».
  bool _isAutoConfirmSourceKey(String key) =>
      _isTingeeSourceKey(key) ||
      (key == _PosPaymentSource.momoLoaKey && _loaMomoAutoConfirm);

  bool _hasTingeePaymentSelected() {
    for (final pay in _tab.paymentLines) {
      if (_isTingeeSourceKey(pay.sourceKey)) return true;
    }
    return false;
  }

  /// Đang thu qua loa MoMo có bật tự xác nhận (tắt thì thu ngân tự bấm thanh toán như STK thường).
  bool _hasMomoLoaPaymentSelected() {
    if (!_loaMomoAutoConfirm) return false;
    for (final pay in _tab.paymentLines) {
      if (pay.sourceKey == _PosPaymentSource.momoLoaKey) return true;
    }
    return false;
  }

  bool _hasAutoConfirmTransferSelected() =>
      _hasTingeePaymentSelected() || _hasMomoLoaPaymentSelected();

  bool _hasTransferPaymentSelected() {
    for (final pay in _tab.paymentLines) {
      if (_isTingeeSourceKey(pay.sourceKey)) return true;
      final src = _sourceByKey(pay.sourceKey);
      if (src.methodType == PaymentMethodType.bankTransfer ||
          src.methodType == PaymentMethodType.vietQR) {
        return true;
      }
    }
    return false;
  }

  /// [amount] = số khách còn phải chuyển trên mã QR; [alreadyReceived] = phần đã về qua mã tự xác nhận
  /// (khách chuyển thiếu) — amount + alreadyReceived là số của lệnh chuyển khoản trên máy chủ.
  ({double amount, String? preferredAccountId, String description, bool isTingee, double alreadyReceived})?
      _resolveTransferPaymentQr() {
    if (_grandTotal <= 0) return null;
    // Cửa hàng chỉ có loa MoMo (không STK ngân hàng) vẫn hiện QR loa.
    if (_bankAccounts.isEmpty && _loaMomoAccount() == null) return null;

    _SellPaymentLine? bankLine;
    String? preferredAccountId;
    var tingeeLine = false;
    for (final pay in _tab.paymentLines) {
      final src = _sourceByKey(pay.sourceKey);
      if (_isTingeeSourceKey(pay.sourceKey)) {
        bankLine = pay;
        tingeeLine = true;
        break;
      }
      if (pay.sourceKey == _PosPaymentSource.momoLoaKey) {
        final loa = _loaMomoAccount();
        if (loa == null) continue;
        bankLine = pay;
        preferredAccountId = loa.id;
        break;
      }
      if (src.methodType == PaymentMethodType.bankTransfer ||
          src.methodType == PaymentMethodType.vietQR) {
        bankLine = pay;
        preferredAccountId = src.bankAccountId;
        break;
      }
    }
    if (bankLine == null) return null;
    // Tingee dựng QR từ STK ngân hàng / VA — chưa tải STK thì chưa có QR (như trước).
    if (tingeeLine && _bankAccounts.isEmpty) return null;

    String? preferredForTingee;
    if (tingeeLine) {
      final va = (_paymentGatewaySettings?['tingeeVaAccountNumber'] ?? '')
          .toString()
          .trim();
      final tingeeAcc = PosVietQrHelper.resolveTingeeQrAccount(
        _accountsForTransferQr(tingee: true),
        vaAccountNumber: va,
        preferredId: _storeSettings.vietQrBankAccountId,
      );
      preferredForTingee = tingeeAcc?.id;
    }

    final resolvedAccountId = preferredAccountId ??
        preferredForTingee ??
        _storeSettings.vietQrBankAccountId;
    final account = PosVietQrHelper.resolveAccount(
      _accountsForTransferQr(tingee: tingeeLine),
      preferredId: resolvedAccountId,
    );
    if (account == null) return null;

    final fullAmount = bankLine.amount > 0
        ? bankLine.amount
        : (_dueAmount > 0
            ? _dueAmount
            : (_tab.reservationDepositApplied > 0 ? 0.0 : _grandTotal));
    // Khách đã chuyển thiếu qua mã tự xác nhận (Tingee / loa MoMo): mã QR chỉ còn phần thiếu — trước vẫn hiện số
    // cũ, khách quét lại chuyển cả số đó. Máy chủ cộng dồn các lần chuyển cùng nội dung.
    final alreadyReceived = identical(_cdUnderpaidTab, _tab) &&
            _cdUnderpaidGot > 0 &&
            _isAutoConfirmSourceKey(bankLine.sourceKey)
        ? _cdUnderpaidGot.clamp(0.0, fullAmount).toDouble()
        : 0.0;
    final amount = fullAmount - alreadyReceived;
    if (amount <= 0) return null;

    final description = tingeeLine
        ? _tingeeExternalOrderId()
        : PosVietQrHelper.transferNote(
            orderNo: _tab.draftOrderNo,
            prefix: 'POS',
          );
    return (
      amount: amount,
      preferredAccountId: resolvedAccountId,
      description: description,
      isTingee: tingeeLine,
      alreadyReceived: alreadyReceived,
    );
  }

  /// Thu ngân đổi TK nhận trên QR → dòng thanh toán CK ghi đúng TK đó. Trước đây chỉ QR đổi, dòng thanh toán vẫn giữ
  /// TK cũ → đơn ghi tiền về sai tài khoản (sổ quỹ / đối soát lệch).
  void _onTransferQrAccountChanged(BankAccount acc) {
    // Màn khách theo đúng TK đang hiện trên QR màn chính (kể cả TK không gắn nguồn thanh toán nào).
    _cdQrAccountTab = _tab;
    _cdQrAccountId = acc.id;
    _scheduleCustomerDisplayPublish();
    final loa = _loaMomoAccount();
    String? key;
    if (loa != null && acc.id == loa.id) {
      key = _PosPaymentSource.momoLoaKey;
    } else {
      key = _paymentSources
              .where((s) => s.methodType == PaymentMethodType.vietQR && s.bankAccountId == acc.id)
              .firstOrNull
              ?.key ??
          _paymentSources.where((s) => s.bankAccountId == acc.id).firstOrNull?.key;
    }
    if (key == null || !mounted) return;
    // Cùng cách chọn dòng CK như _resolveTransferPaymentQr: dòng chuyển khoản đầu tiên.
    for (final pay in _tab.paymentLines) {
      if (_isTingeeSourceKey(pay.sourceKey)) return;
      final src = _sourceByKey(pay.sourceKey);
      final transfer = pay.sourceKey == _PosPaymentSource.momoLoaKey ||
          src.methodType == PaymentMethodType.bankTransfer ||
          src.methodType == PaymentMethodType.vietQR;
      if (!transfer) continue;
      if (pay.sourceKey == key) return;
      setState(() => pay.sourceKey = key!);
      _refreshMobilePay();
      _scheduleCustomerDisplayPublish();
      return;
    }
  }

  List<BankAccount> _accountsForTransferQr({required bool tingee}) {
    if (!tingee) {
      // Loa MoMo → thêm tài khoản ảo của loa (để CUỐI: dòng STK ngân hàng vẫn chọn theo id của nó,
      // không bị rơi nhầm sang loa khi không khớp id).
      final loa = _loaMomoAccount();
      return loa == null ? _bankAccounts : [..._bankAccounts, loa];
    }
    final va = (_paymentGatewaySettings?['tingeeVaAccountNumber'] ?? '')
        .toString()
        .trim();
    return PosVietQrHelper.withTingeeVaAccount(
      _bankAccounts,
      vaAccountNumber: va,
      preferredId: _storeSettings.vietQrBankAccountId,
    );
  }

  void _applyMomoConfig(Map<String, dynamic>? res) {
    if (res == null || res['isSuccess'] != true || res['data'] is! Map) return;
    final m = Map<String, dynamic>.from(res['data'] as Map);
    _momoAutoConfirm = m['autoConfirm'] == true;
    _momoQrBin = (m['vietQrBin'] ?? '').toString().isEmpty ? null : m['vietQrBin'].toString();
    _momoQrAccount =
        (m['vietQrAccount'] ?? '').toString().isEmpty ? null : m['vietQrAccount'].toString();
  }

  /// Loa đã lưu mẫu QR + bật «Tự xác nhận» → tiền loa báo về tự khớp đơn chờ cùng số tiền.
  bool get _loaMomoAutoConfirm => _momoAutoConfirm && _loaMomoAccount() != null;

  /// Tài khoản ảo của loa MoMo (đã lưu mẫu VietQR). Panel dựng QR EMV động từ BIN + số tài khoản này.
  /// Bật tự xác nhận: khách chuyển đúng số tiền → loa báo về → webhook tự khớp theo số tiền.
  /// Tắt: vẫn thu được, thu ngân nghe loa rồi tự bấm thanh toán (như STK ngân hàng thường).
  BankAccount? _loaMomoAccount() {
    final bin = (_momoQrBin ?? '').trim();
    final acc = (_momoQrAccount ?? '').trim();
    if (bin.isEmpty || acc.isEmpty) return null;
    return BankAccount(
      id: 'momo-loa:$acc',
      accountName: 'Loa MoMo',
      accountNumber: acc,
      bankCode: bin,
      bankName: 'Loa MoMo (VietQR)',
      bankShortName: 'Loa MoMo',
      isDefault: false,
      note: 'Loa MoMo',
    );
  }

  String _tingeeExternalOrderId() {
    final no = (_tab.draftOrderNo ?? '').trim();
    if (no.isNotEmpty) {
      final code = PosVietQrHelper.transferCode(no, _tab.draftOrderId);
      _tab.tingeeTransferExternalId = code;
      return code;
    }
    final existing = (_tab.tingeeTransferExternalId ?? '').trim();
    if (existing.isNotEmpty) return existing;
    final gen = 'POS${_tab.id}-${DateTime.now().millisecondsSinceEpoch}';
    _tab.tingeeTransferExternalId = gen;
    return gen;
  }

  Future<void> _reloadPosBankAccounts() async {
    var banksRes = await _api.getPosBankAccounts();
    if (banksRes['isSuccess'] != true) {
      banksRes = await _api.getBankAccounts();
    }
    if (!mounted || banksRes['isSuccess'] != true || banksRes['data'] is! List) {
      return;
    }
    final accounts = <BankAccount>[];
    for (final raw in banksRes['data'] as List) {
      if (raw is! Map) continue;
      final account = BankAccount.fromJson(Map<String, dynamic>.from(raw));
      if (account.isActive) accounts.add(account);
    }
    if (!mounted) return;
    setState(() => _bankAccounts = accounts);
  }

  /// Tạo «lệnh chờ tiền» trên máy chủ cho hóa đơn đang thu chuyển khoản. Tingee khớp theo mã đơn;
  /// loa MoMo không gửi mã đơn nên máy chủ khớp lệnh chờ này theo SỐ TIỀN — thiếu lệnh chờ thì tiền
  /// loa báo về luôn «chưa khớp đơn nào».
  Future<void> _ensureTingeeTransferIntent() async {
    final tingee = PosPaymentGatewayApi.isTingeeEnabled(_paymentGatewaySettings) &&
        _hasTingeePaymentSelected();
    final momo = !tingee && _hasMomoLoaPaymentSelected();
    if (!tingee && !momo) return;
    if (_useFloorAsPrimary && !_tabletPaymentStage) return;
    if (_grandTotal <= 0) return;

    final externalId = _tingeeExternalOrderId();
    final tableLabel = formatPosTableLabel(
      areaName: _tab.serviceAreaName,
      tableName: _tab.serviceResourceName,
    );
    var amount = _grandTotal;
    for (final pay in _tab.paymentLines) {
      final hit = momo
          ? pay.sourceKey == _PosPaymentSource.momoLoaKey
          : _isTingeeSourceKey(pay.sourceKey);
      if (hit && pay.amount > 0) {
        amount = pay.amount;
        break;
      }
    }

    if (_tingeeIntentPoll == null) {
      final seen = await PosPaymentGatewayApi(_api).listIntents();
      _tingeeSeenConfirmedIds = {
        for (final r in seen)
          if (_tingeeIntentPaid(r)) (r['id'] ?? '').toString(),
      };
    }
    final created = await PosPaymentGatewayApi(_api).createIntent(
      externalOrderId: externalId,
      orderNo: _tab.draftOrderNo,
      amountExpected: amount,
      tableName: tableLabel.isEmpty ? null : tableLabel,
      saleOrderId: _tab.draftOrderId,
      provider: momo ? 'Momo' : 'Tingee',
    );
    if (created != null) _tingeeIntentsCreatedHere.add(externalId);
    _startTingeeIntentPoll();
  }

  /// Một lượt hỏi Tingee đang chạy — mạng chậm (>3 giây / lượt) trước đây chồng request (mỗi nhịp thêm một lượt tải
  /// cả danh sách lệnh), máy yếu càng chậm. Đang chạy thì bỏ nhịp.
  bool _tingeePollInFlight = false;

  void _startTingeeIntentPoll() {
    _tingeeIntentPoll?.cancel();
    _tingeeIntentPoll = Timer.periodic(const Duration(seconds: 3), (_) {
      if (_tingeePollInFlight) return;
      _tingeePollInFlight = true;
      unawaited(_pollTingeeIntentConfirmed().whenComplete(() => _tingeePollInFlight = false));
    });
  }

  void _stopTingeeIntentPoll() {
    _tingeeIntentPoll?.cancel();
    _tingeeIntentPoll = null;
  }

  static bool _tingeeIntentPaid(Map<String, dynamic> r) {
    final s = (r['status'] ?? '').toString().toLowerCase();
    return s == 'confirmed' || s == 'completed';
  }

  Future<void> _pollTingeeIntentConfirmed() async {
    if (!mounted || _checkingOut || _parking) return;
    if (!_isWaitingTingeePayment()) {
      _stopTingeeIntentPoll();
      return;
    }
    // Máy chủ nhận webhook thường tự chốt đơn luôn → lệnh nhảy thẳng «Completed», không dừng ở
    // «Confirmed». Trước đây chỉ hỏi Confirmed → SignalR rớt là máy chờ mãi, không in hóa đơn.
    final rows = (await PosPaymentGatewayApi(_api).listIntents())
        .where(_tingeeIntentPaid)
        .toList();
    if (!mounted || _checkingOut) return;
    final ext = _tingeeExternalIdOf(_tab);
    final qr = _resolveTransferPaymentQr();
    // So với số của lệnh trên máy chủ (đủ cả phần khách đã chuyển thiếu), không phải số còn lại trên mã QR.
    final expected = qr != null ? qr.amount + qr.alreadyReceived : _grandTotal;
    for (final r in rows) {
      final orderNo = (r['orderNo'] ?? '').toString().trim();
      final external = (r['externalOrderId'] ?? '').toString().trim();
      final saleOrderId = (r['saleOrderId'] ?? '').toString().trim();
      final amount = (r['amountExpected'] as num?)?.toDouble();
      final draftId = (_tab.draftOrderId ?? '').toString().trim();
      final id = (r['id'] ?? '').toString();
      // Mã TMP{ô} dùng lại cho mọi đơn của ô đó: lệnh đã trả của đơn TRƯỚC (có sẵn lúc bắt đầu
      // chờ) cùng mã + cùng tiền sẽ chốt nhầm đơn mới chưa thu tiền. Danh sách này trước chỉ ghi, không lọc.
      if (_tingeeSeenConfirmedIds.contains(id)) continue;
      // Máy chủ đòi thu ngân xử lý (chuyển trùng, hết lượt, loa chưa xác thực, thiếu so với đơn…) → không tự chốt.
      if (gatewayIntentNeedsCashier(r)) continue;
      final identityHit = (ext.isNotEmpty && (orderNo == ext || external == ext)) ||
          (draftId.isNotEmpty && saleOrderId.toLowerCase() == draftId.toLowerCase());
      // Chỉ khớp theo mã đơn / mã giao dịch của CHÍNH hóa đơn này. Trước đây còn khớp «cùng số tiền»:
      // 2 máy (hoặc 2 hóa đơn) cùng chờ 45.000 → một lần chuyển khoản hoàn tất cả hai đơn.
      if (!identityHit) continue;
      if (amount != null && expected > 0 && (amount - expected).abs() >= 1) continue;
      _tingeeSeenConfirmedIds = {..._tingeeSeenConfirmedIds, id};
      _completeTingeePaidOrder(
        tr('Đã nhận chuyển khoản — đang hoàn tất đơn…'),
        announce: true,
      );
      return;
    }
  }

  void _enterPaymentStage() {
    unawaited(_enterPaymentStageAsync());
  }

  Future<void> _enterPaymentStageAsync() async {
    if (_enteringPaymentStage) return;
    if (!Provider.of<PermissionProvider>(context, listen: false).canPosPay()) {
      NotificationOverlayManager().showWarning(
        title: tr('Không có quyền'),
        message: tr('Tài khoản không có quyền thanh toán — dùng «Gửi thu ngân».'),
      );
      return;
    }
    _enteringPaymentStage = true;
    try {
      if (!await _guardReadOnlyBeforePay()) return;
      if (!await _ensureOpenCashierShiftIfRequired()) return;
    } finally {
      _enteringPaymentStage = false;
    }
    if (!mounted) return;
    setState(() {
      _syncCheckoutKitchenChip();
      _tabletPaymentStage = true;
      _paymentStageOpenedAt = DateTime.now();
      _paymentQrOverlayDismissed = false;
      _orderDiscountPresetsVisible = false;
    });
    _scheduleCustomerDisplayPublish(delayMs: 50);
    if (PosPaymentGatewayApi.isTingeeEnabled(_paymentGatewaySettings) &&
        _bankAccounts.isEmpty) {
      await _reloadPosBankAccounts();
    }
    if (_hasAutoConfirmTransferSelected()) {
      unawaited(_ensureTingeeTransferIntent());
    }
  }

  /// Đổi công tắc QR nổi ở Thiết lập có tác dụng ngay, không cần mở lại màn bán.
  void _onStoreSettingsSaved() {
    final saved = PosSellStoreSettings.saved.value;
    if (saved == null || !mounted) return;
    setState(() {
      _storeSettings = _storeSettings.copyWith(
        showPaymentQrOverlay: saved.showPaymentQrOverlay,
      );
    });
  }

  bool _shouldShowPaymentQrOverlay() {
    if (!_storeSettings.showPaymentQrOverlay) return false;
    if (_paymentQrOverlayDismissed) return false;
    if (!_hasTransferPaymentSelected()) return false;
    return _resolveTransferPaymentQr() != null;
  }

  /// QR chờ CK: trượt lên khi chọn CK, trượt xuống khi thu gọn / Tingee báo đã nhận tiền.
  /// Luôn nằm trong Stack (ẩn = rỗng) để bật/tắt QR không dựng lại màn thanh toán bên dưới.
  /// [onChanged]: màn thanh toán mobile là route riêng — setState của màn bán không vẽ lại nó.
  Widget _paymentQrOverlayLayer({VoidCallback? onChanged}) {
    final show = _shouldShowPaymentQrOverlay();
    return IgnorePointer(
      ignoring: !show,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.35),
              end: Offset.zero,
            ).animate(anim),
            child: child,
          ),
        ),
        child: show
            ? KeyedSubtree(
                key: const ValueKey('pay-qr'),
                child: _buildPaymentQrWaitingOverlay(onChanged: onChanged),
              )
            : const SizedBox.shrink(key: ValueKey('pay-qr-none')),
      ),
    );
  }

  /// Mã QR đang hiện cho khách trên màn khách của máy này: màn phụ gắn liền thật, hoặc máy này đang giữ link
  /// chung (TV / máy khác mở link). Trước chỉ xét «bật màn hình phụ» của cả cửa hàng → V2s (điện thoại, không
  /// có màn phụ) cũng ghi «Khách quét mã trên màn phụ» khi cửa hàng bật màn phụ cho máy T2.
  bool get _customerScreenShowsPayQr {
    final sync = CustomerDisplaySync.instance;
    if (!sync.enabled || sync.effectiveTarget == null) return false;
    return _hasSecondaryCustomerDisplay || sync.sharedLinkOwned;
  }

  Widget _buildPaymentQrWaitingOverlay({VoidCallback? onChanged}) {
    final qr = _resolveTransferPaymentQr();
    if (qr == null) return const SizedBox.shrink();
    void collapse() {
      setState(() => _paymentQrOverlayDismissed = true);
      onChanged?.call();
    }
    final panelTitle =
        qr.isTingee ? 'Tingee QR thanh toán' : 'VietQR thanh toán';
    // Nền MỜ (nhìn xuyên màn bán phía sau), thẻ QR nằm gọn giữa. Đợt đổi giao diện a28b4dd0 lỡ thay black54 bằng
    // màu chữ xám đặc → tấm nền xám che kín cả màn hình.
    return Material(
      color: Colors.black54,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Card(
                elevation: 8,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              tr('Quét mã chuyển khoản'),
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: tr('Thu gọn'),
                            onPressed: collapse,
                            icon: const Icon(Icons.close),
                          ),
                        ],
                      ),
                      PosVietQrPaymentPanel(
                        accounts: _accountsForTransferQr(tingee: qr.isTingee),
                        amount: qr.amount,
                        preferredAccountId: qr.preferredAccountId,
                        description: qr.description,
                        title: panelTitle,
                        lockAccountSelection: qr.isTingee,
                        onAccountChanged: _onTransferQrAccountChanged,
                      ),
                      if (qr.isTingee) ...[
                        const SizedBox(height: 10),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                tr('Đang chờ ngân hàng báo — nhận đủ tiền sẽ tự hoàn tất và in hóa đơn'),
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: SboxColors.successText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 10),
                      Text(
                        tr(
                          // Không bật màn hình phụ (vd máy một màn) → khách quét ngay trên máy này.
                          _customerScreenShowsPayQr
                              ? 'Khách quét mã trên màn phụ. Bạn có thể thu gọn để tiếp tục thao tác.'
                              : 'Quay màn hình cho khách quét mã. Bạn có thể thu gọn để tiếp tục thao tác.',
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: SboxColors.slate700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: collapse,
                        icon: const Icon(Icons.keyboard_arrow_down),
                        label: Text(tr('Thu gọn — làm việc khác')),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _togglePosFullscreen() => AppFullscreen.toggle();

  Future<void> _refreshSystemUnreadNotifications() async {
    try {
      // Chỉ đếm và chỉ dựng lại màn khi số đổi (vòng 20 giây trước đây setState gốc màn bán mỗi lượt).
      final count = await _api.getUnreadNotificationCount();
      if (count == null) return;
      if (!mounted || count == _systemUnreadNotifications) return;
      setState(() => _systemUnreadNotifications = count);
    } catch (_) {}
  }

  Future<void> _openSystemNotifications() async {
    if (NavigationNotifier.mainLayoutReady.value) {
      NavigationNotifier.goToNotifications();
      // Quay lại bán hàng: đếm lại sau một nhịp (user có thể đã đọc).
      Future<void>.delayed(const Duration(milliseconds: 800), () {
        if (mounted) unawaited(_refreshSystemUnreadNotifications());
      });
      return;
    }
    // App POS riêng / app Nhân Viên không có MainLayout nhận goToModule — trước bấm chuông không mở gì.
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(tr('Thông báo'))),
        body: const NotificationsScreen(),
      ),
    ));
    if (mounted) unawaited(_refreshSystemUnreadNotifications());
  }

  Future<void> _openCustomerDisplay() async {
    final sync = CustomerDisplaySync.instance;
    if (!sync.enabled) {
      NotificationOverlayManager().showWarning(
        title: 'Màn hình phụ',
        message: tr('Bật trong Thiết lập SBOX › Màn hình phụ trước'),
      );
      return;
    }
    sync.ensureViewerCode();
    await _refreshCustomerDisplayPromos();
    _scheduleCustomerDisplayPublish();

    if (kIsWeb) {
      final ok = await sync.openSecondary();
      final hasSecondary = ok || await sync.hasSecondaryDisplay();
      if (mounted) {
        setState(() => _hasSecondaryCustomerDisplay = hasSecondary);
      }
      if (!mounted) return;
      if (ok) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã mở màn hình phụ',
          message: tr('Hóa đơn khách đang hiện trên màn hình thứ 2'),
        );
        return;
      }
      final reason = sync.lastOpenReason;
      NotificationOverlayManager().showWarning(
        title: 'Chưa mở được màn thứ 2',
        message: tr(_webCustomerDisplayFailMessage(reason)),
      );
      if (!mounted) return;
      await _showCustomerDisplayViewerLinkDialog();
      return;
    }

    final hasSecondary = await sync.hasSecondaryDisplay();
    if (mounted) {
      setState(() => _hasSecondaryCustomerDisplay = hasSecondary);
    }
    if (hasSecondary) {
      final ok = await sync.openSecondary();
      if (mounted && ok) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã mở màn hình phụ',
          message: tr('Ảnh/video | hóa đơn — chỉ trên màn khách'),
        );
        return;
      }
    }
    if (!mounted) return;
    await _showCustomerDisplayViewerLinkDialog();
  }

  String _webCustomerDisplayFailMessage(String reason) {
    switch (reason) {
      case 'no-second-screen':
        return 'Không thấy màn hình thứ 2. Cắm thêm màn rồi bấm lại, hoặc copy link sang máy/TV khác.';
      case 'popup-blocked':
        return 'Trình duyệt chặn cửa sổ. Cho phép popup cho trang này rồi bấm lại.';
      case 'permission-denied':
        return 'Cần cho phép quản lý cửa sổ trên mọi màn hình, rồi bấm lại.';
      case 'no-api':
        return 'Trình duyệt này không đặt được cửa sổ sang màn khác. Dùng Chrome, hoặc copy link sang máy/TV.';
      default:
        return 'Không mở được màn khách trên màn thứ 2. Có thể copy link sang máy khác.';
    }
  }

  Future<void> _showCustomerDisplayViewerLinkDialog() async {
    final link = CustomerDisplaySync.instance.viewerBrowserLink;
    final code = CustomerDisplaySync.instance.deviceViewerCode;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Link màn hình phụ')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr(
                'Mở link này trên máy/TV khác (trình duyệt — không cần đăng nhập). '
                'Link chỉ hiện hóa đơn của máy thu ngân này; giữ máy đang mở bán hàng để đồng bộ.',
              ),
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            SelectableText(
              link,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              tr('Mã: $code'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate700),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(tr('Đóng')),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: link));
              if (ctx.mounted) Navigator.of(ctx).pop();
              NotificationOverlayManager().showSuccess(
                title: 'Đã copy link',
                message: tr('Dán trên trình duyệt máy khác'),
              );
            },
            icon: const Icon(Icons.copy, size: 18),
            label: Text(tr('Copy')),
          ),
        ],
      ),
    );
  }

  Future<void> _attachFloorResult(Map<String, dynamic> result) async {
    final orderId = result['saleOrderId']?.toString();
    final sessionId = result['sessionId']?.toString();
    final resourceId = result['resourceId']?.toString();
    final resourceName = result['resourceName']?.toString();
    final areaName = result['areaName']?.toString();
    final startedRaw = result['startedAt']?.toString();
    final startedAt = parsePosApiUtc(startedRaw);
    final guestRaw = result['guestCount'];
    final guestCount = guestRaw is num
        ? guestRaw.toInt()
        : int.tryParse('$guestRaw') ?? 0;
    final pauseAccumRaw = result['accumulatedPauseMinutes'];
    final pauseAccum = pauseAccumRaw is num
        ? pauseAccumRaw.toInt()
        : int.tryParse('$pauseAccumRaw') ?? 0;
    final pausedAt = parsePosApiUtc(result['pausedAt']?.toString());
    final isPaused = result['isPaused'] == true;
    final rateRaw = result['defaultHourlyRate'];
    final defaultRate = rateRaw is num
        ? rateRaw.toDouble()
        : double.tryParse('$rateRaw');
    final paidRaw = result['paidAmount'] ?? result['depositApplied'];
    final paidFromDeposit = paidRaw is num
        ? paidRaw.toDouble()
        : double.tryParse('$paidRaw');

    void applyPauseMeta(_SellInvoiceTab tab) {
      tab.accumulatedPauseMinutes = pauseAccum;
      tab.sessionPauseLog = result['pauseLog']?.toString();
      tab.sessionPausedAt = pausedAt;
      tab.sessionIsPaused = isPaused;
      if (defaultRate != null) tab.serviceDefaultHourlyRate = defaultRate;
      if (paidFromDeposit != null && paidFromDeposit > 0) {
        tab.reservationDepositApplied = paidFromDeposit;
        tab.paidAmount = paidFromDeposit;
      }
    }
    if (!_serverReachable || result['offlineOpen'] == true || result['offlineTap'] == true) {
      if (await _attachFloorResultOffline(result)) return;
    }
    if (PosOfflineService.isOfflineSession(_tab.resourceSessionId)) {
      setState(() => _parkCurrentTabForSwitch(resourceId));
    }
    if (orderId != null && orderId.isNotEmpty) {
      final attachEpoch = ++_tableAttachEpoch;
      _floorReleasedOrderIds.remove(orderId);
      if (resourceId != null && resourceId.isNotEmpty) {
        _floorFreedResourceIds = {
          for (final e in _floorFreedResourceIds)
            if (e.toLowerCase() != resourceId.toLowerCase()) e,
        };
      }
      _suspendDraftAutosave = true;
      final forceClaim = result['forceClaim'] == true;
      final isSplitBill = result['isSplitBill'] == true;
      final splitFrom = result['splitFromOrderId']?.toString();
      final switchingTable = (_tab.draftOrderId ?? '') != orderId ||
          ((resourceId ?? '').isNotEmpty &&
              (_tab.serviceResourceId ?? '').toLowerCase() !=
                  resourceId!.toLowerCase());
      // Giữ sơ đồ đến khi hydrate xong — tránh nháy logo / Chọn món / Thanh toán.
      if (switchingTable) {
        _tab.reset(
          defaultVatRate: _storeSettings.defaultVatRate,
          store: _storeSettings,
        );
        _tab.sellerEmployeeId = _defaultSellerEmployeeId;
        _syncPaidAmount();
        _pendingKitchenCancels.clear();
      }
      _tab.serviceResourceId = resourceId ?? _tab.serviceResourceId;
      _tab.resourceSessionId =
          isSplitBill ? null : (sessionId ?? _tab.resourceSessionId);
      if (isSplitBill && (splitFrom ?? '').isNotEmpty) {
        _tab.splitFromOrderId = splitFrom;
      }
      _tab.serviceResourceName = resourceName ?? _tab.serviceResourceName;
      _tab.serviceAreaName = areaName ?? _tab.serviceAreaName;
      if (startedAt != null) _tab.serviceStartedAt = startedAt;
      _tab.serviceStartedAt ??= DateTime.now().toUtc();
      if (guestCount > 0) _tab.tableGuestCount = guestCount;
      applyPauseMeta(_tab);
      _tableAttachBusy = true;
      _catalogPaneKept = true;
      _floorMapVisible = false;
      _mobileSellKept = true;
      if (mounted) setState(() {});
      await _openDraftOrder(
        orderId,
        silent: true,
        viewOnlyOnConflict: !forceClaim,
        forceClaim: forceClaim,
        attachEpoch: attachEpoch,
      );
      if (_tableAttachStale(attachEpoch)) {
        if (mounted) setState(() => _tableAttachBusy = false);
        return;
      }
      if (_tab.draftOrderId != orderId) {
        NotificationOverlayManager().showError(
          title: 'Không vào được bàn',
          message: tr('Đơn tạm chưa tải — vẫn ở sơ đồ bàn'),
        );
        setState(() {
          _tableAttachBusy = false;
          _floorMapVisible = true;
          _tabletPaymentStage = false;
        });
        _suspendDraftAutosave = false;
        return;
      }
      if (forceClaim && _tab.draftReadOnly) {
        NotificationOverlayManager().showError(
          title: 'Không lấy được quyền',
          message: _tab.lockedByLabel != null
              ? 'Bàn vẫn đang mở trên ${_tab.lockedByLabel} — chờ máy đó về sơ đồ'
              : 'Máy kia vẫn đang giữ bàn — thử lại sau vài giây',
        );
        setState(() {
          _tableAttachBusy = false;
          _floorMapVisible = true;
          _tabletPaymentStage = false;
        });
        _suspendDraftAutosave = false;
        return;
      }
      final alreadyHydrated = _tab.cart.length == _tab.serverLineCount;
      if (!alreadyHydrated) {
        await _verifyTableCartHydrated(orderId, attachEpoch: attachEpoch);
      }
      if (_tableAttachStale(attachEpoch)) {
        if (mounted) setState(() => _tableAttachBusy = false);
        return;
      }
      setState(() {
        _tableAttachBusy = false;
        if (paidFromDeposit != null && paidFromDeposit > 0) {
          _tab.reservationDepositApplied = paidFromDeposit;
          _tab.paymentsManuallyEdited = false;
          _syncPaidAmount();
        }
        _floorMapVisible = false;
        _catalogPaneKept = true;
        _mobileSellKept = true;
        _tabletPaymentStage = isSplitBill && _tab.cart.isNotEmpty;
        _mobileProductPickerOpen = false;
        _suspendDraftAutosave = false;
      });
      if (_tab.localDirty) _scheduleDraftAutosave();
      if (isSplitBill && _tab.cart.isEmpty) {
        NotificationOverlayManager().showWarning(
          title: 'Hóa đơn tách trống',
          message: tr('Thêm món hoặc xóa hóa đơn này — bàn gốc vẫn giữ món còn lại'),
        );
        unawaited(_onSelectedTabActivated());
      }
      _refreshTimedLineQtys();
      _scheduleCustomerDisplayPublish();
      // Đơn bàn không thuộc slot TMP — bỏ sync slot để tránh đơ/đè tab bán lẻ.
      return;
    }
    if (resourceId != null && resourceId.isNotEmpty) {
      _suspendDraftAutosave = false;
      setState(() {
        _tab.serviceResourceId = resourceId;
        _tab.resourceSessionId = sessionId;
        _tab.serviceResourceName = resourceName;
        _tab.serviceAreaName = areaName;
        _tab.serviceStartedAt = startedAt ?? DateTime.now().toUtc();
        if (guestCount > 0) _tab.tableGuestCount = guestCount;
        applyPauseMeta(_tab);
        _floorMapVisible = false;
        _catalogPaneKept = true;
        _mobileSellKept = true;
        _tabletPaymentStage = false;
        _mobileProductPickerOpen = false;
      });
      _refreshTimedLineQtys();
      _scheduleCustomerDisplayPublish();
    }
  }

  /// Đang trong đơn của một bàn/phòng (không còn dùng tab Hóa đơn 1/2/3).
  bool get _isTableOrderMode => _industryUsesTables && _tab.isTableBound;

  /// Ẩn tab HĐ bán lẻ khi đang vào bàn (kể cả lúc đang hydrate đơn).
  bool get _showRetailInvoiceTabs =>
      !_isTableOrderMode && !(_useFloorAsPrimary && !_floorMapVisible);

  /// HĐ tách bill — không đóng phiên bàn gốc khi xóa / thanh toán.
  bool get _isSplitBill => (_tab.splitFromOrderId ?? '').isNotEmpty;

  Widget _buildTableGuestIconButton({
    Color iconColor = _barFg,
    bool compact = false,
  }) {
    if (!_isTableOrderMode) return const SizedBox.shrink();
    final count = _tab.tableGuestCount;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: tr(count > 0 ? '$count khách' : 'Số khách'),
          onPressed:
              _tab.draftReadOnly ? null : () => unawaited(_editTableGuestCount()),
          icon: Icon(
            Icons.people_outline,
            size: 22,
            color: iconColor,
          ),
        ),
        if (count > 0)
          Positioned(
            right: 4,
            top: 4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: compact ? PosTheme.kiotBlue : Colors.white,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: compact ? Colors.white : PosTheme.kiotBlue,
                  width: 1,
                ),
              ),
              constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
              child: Text(
                tr(count > 99 ? '99+' : '$count'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: compact ? Colors.white : PosTheme.kiotBlue,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  height: 1.1,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _editTableGuestCount() async {
    final sid = _tab.resourceSessionId;
    if (sid == null || sid.isEmpty || _tab.draftReadOnly) return;
    final ctrl = TextEditingController(
      text: tr('${_tab.tableGuestCount > 0 ? _tab.tableGuestCount : 2}'),
    );
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(tr('Số khách')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Bấm số gợi ý là xong — trước chỉ một ô phải mở bàn phím số.
              PosQuickNumberChips(
                max: 20,
                selected: int.tryParse(ctrl.text.trim()),
                onPick: (n) => setLocal(() => ctrl.text = '$n'),
              ),
              const SizedBox(height: 10),
              PosNoSoftKeyboardField(
                controller: ctrl,
                allowDecimal: false,
                keypadTitle: 'Số khách',
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: tr('Số khách đang dùng bàn'),
                  isDense: true,
                ),
                onChanged: (_) => setLocal(() {}),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Lưu'))),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final n = (int.tryParse(ctrl.text.trim()) ?? 2).clamp(1, 99);
    final res = await _api.setPosResourceSessionGuests(sid, n);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() => _tab.tableGuestCount = n);
      _scheduleCustomerDisplayPublish();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được',
        message: res['message']?.toString() ?? 'Lỗi',
      );
    }
  }

  void _scheduleFloorQuietRefresh([
    Duration delay = const Duration(milliseconds: 1600),
  ]) {
    _floorQuietRefreshTimer?.cancel();
    _floorQuietRefreshTimer = Timer(delay, () {
      if (!mounted) return;
      _floorPaneKey.currentState?.refreshQuiet();
    });
  }

  void _markFloorResourceFreed(String? resourceId) {
    final id = (resourceId ?? '').trim();
    if (id.isEmpty) return;
    setState(() {
      _floorFreedResourceIds = {..._floorFreedResourceIds, id};
    });
  }

  /// Sơ đồ báo cờ lạc quan đã khớp server / bị máy khác ghi đè.
  void _reconcileOptimisticFloorFlags({
    Set<String> dropFreed = const {},
    Set<String> dropKitchen = const {},
    Set<String> dropBill = const {},
  }) {
    if (dropFreed.isEmpty && dropKitchen.isEmpty && dropBill.isEmpty) return;
    bool hit(String e, Set<String> drop) =>
        drop.any((d) => d.toLowerCase() == e.toLowerCase());
    setState(() {
      if (dropFreed.isNotEmpty) {
        _floorFreedResourceIds = {
          for (final e in _floorFreedResourceIds)
            if (!hit(e, dropFreed)) e
        };
      }
      if (dropKitchen.isNotEmpty) {
        _kitchenClearedResourceIds = {
          for (final e in _kitchenClearedResourceIds)
            if (!hit(e, dropKitchen)) e
        };
      }
      if (dropBill.isNotEmpty) {
        _billRequestedResourceIds = {
          for (final e in _billRequestedResourceIds)
            if (!hit(e, dropBill)) e
        };
      }
    });
  }

  /// Hỏi khi rời bàn mà món chưa lưu: 'retry' / 'discard' / null (ở lại).
  Future<String?> _askUnsavedTableLeave({required bool canRetry}) {
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Món chưa lưu lên máy chủ')),
        content: Text(tr(canRetry
            ? 'Mạng chậm hoặc lưu bị lỗi. Rời bàn bây giờ thì món vừa thêm sẽ mất.'
            : 'Máy khác đang giữ quyền sửa bàn này. Món vừa thêm trên máy này chưa được lưu.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: Text(tr('Bỏ món chưa lưu'), style: TextStyle(color: Colors.red.shade700)),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Ở lại bàn'))),
          if (canRetry)
            FilledButton(onPressed: () => Navigator.pop(ctx, 'retry'), child: Text(tr('Thử lưu lại'))),
        ],
      ),
    );
  }

  /// Về sơ đồ: hiện floor ngay (optimistic), unlock/autosave chạy nền.
  /// Chỉ xem (draftReadOnly) → không unlock / không «tạm rời» — giữ «Máy khác» của máy đang sửa.
  Future<void> _returnToFloorMap() async {
    // Món vừa thêm còn chờ lượt tự lưu (~0,3–0,7 giây) — trước đây thoát bàn HỦY lượt lưu đó rồi đánh dấu
    // «đã lưu» → món / tiền giờ vừa thêm biến mất khỏi bàn (mất tiền). Lưu xong mới thoát.
    final leaving = _tab;
    if (!leaving.draftReadOnly &&
        (_draftAutosavePending.containsKey(leaving) || leaving.localDirty) &&
        (leaving.cart.isNotEmpty || (leaving.draftOrderId ?? '').isNotEmpty)) {
      _draftAutosavePending.remove(_tab);
      await _awaitDraftAutosaveIdle(maxTicks: 40, tick: const Duration(milliseconds: 80), notifyBusy: false);
      if (!mounted || !identical(leaving, _tab)) return;
      if (leaving.localDirty) {
        await _persistDraftAutosave(forTab: leaving, showLockError: true, retryOnConflict: true);
        if (!mounted || !identical(leaving, _tab)) return;
      }
    }
    // Vẫn còn món chưa lên máy chủ (mạng chậm quá 3 giây, lưu lỗi, máy khác vừa lấy quyền) → KHÔNG rời
    // bàn âm thầm. Trước đây vẫn đánh dấu «đã lưu» rồi về sơ đồ — mở lại bàn món vừa thêm biến mất.
    if (leaving.localDirty && leaving.cart.isNotEmpty) {
      while (true) {
        final choice = await _askUnsavedTableLeave(canRetry: !leaving.draftReadOnly);
        if (!mounted || !identical(leaving, _tab)) return;
        if (choice == 'retry') {
          await _awaitDraftAutosaveIdle(maxTicks: 60, tick: const Duration(milliseconds: 80), notifyBusy: false);
          if (!mounted || !identical(leaving, _tab)) return;
          await _persistDraftAutosave(forTab: leaving, showLockError: true, retryOnConflict: true);
          if (!mounted || !identical(leaving, _tab)) return;
          if (!leaving.localDirty) break;
          continue;
        }
        if (choice == 'discard') break;
        return; // Ở lại bàn — giữ nguyên giỏ, tự lưu tiếp.
      }
    }
    _tableAttachEpoch++;
    _draftAutosavePending.remove(_tab);
    _stopDraftLockHeartbeat();
    _suspendDraftAutosave = true;
    final rid = _tab.serviceResourceId;
    final sid = _tab.resourceSessionId;
    final emptyCart = _tab.cart.isEmpty;
    final hasDraft = (_tab.draftOrderId ?? '').isNotEmpty;
    final draftId = _tab.draftOrderId;
    final wasViewOnly = _tab.draftReadOnly;
    // Đơn tạm máy chủ đã xác nhận 0 món (không phải giỏ trống vì tải món lỗi) → được hủy khi rời bàn.
    final draftConfirmedEmpty = emptyCart && hasDraft && !wasViewOnly && !_tab.localDirty && _tab.serverLineCount == 0;
    _lastLeftEditableDraftId = (!wasViewOnly && hasDraft) ? draftId : null;

    // Đánh dấu nhả trước — chặn heartbeat/autosave gắn lại khóa + tô «tạm rời» trên sơ đồ.
    if (!wasViewOnly && hasDraft && draftId != null && draftId.isNotEmpty) {
      _markFloorReleased(draftId);
    }

    if (!mounted) return;
    setState(() {
      if (emptyCart && !hasDraft) {
        _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
        _tab.sellerEmployeeId = _defaultSellerEmployeeId;
        _syncPaidAmount();
        _pendingKitchenCancels.clear();
      } else if (hasDraft) {
        _tab.localDirty = false;
        _tab.draftReadOnly = true;
        _tab.lockedByLabel = null;
      }
      _floorMapVisible = true;
      _floorPaneKept = true;
      _tabletPaymentStage = false;
      _mobileProductPickerOpen = false;
      _tableAttachBusy = false;
      // Giữ suspend đến khi nền xong unlock — tránh autosave gắn lại khóa.
    });
    _scheduleFloorQuietRefresh();
    _scheduleCustomerDisplayPublish();

    unawaited(_finishLeaveTableInBackground(
      wasViewOnly: wasViewOnly,
      hasDraft: hasDraft,
      draftId: draftId,
      emptyCart: emptyCart,
      draftConfirmedEmpty: draftConfirmedEmpty,
      resourceId: rid,
      sessionId: sid,
    ));
  }

  /// Autosave idle + unlock + free empty seat — không chặn UI sơ đồ.
  /// Unlock fail: giữ releasedOrderIds (park local), retry thêm, không rollback.
  Future<void> _finishLeaveTableInBackground({
    required bool wasViewOnly,
    required bool hasDraft,
    required String? draftId,
    required bool emptyCart,
    bool draftConfirmedEmpty = false,
    required String? resourceId,
    required String? sessionId,
  }) async {
    final epoch = _tableAttachEpoch;
    await _awaitDraftAutosaveIdle(
      maxTicks: 20,
      tick: const Duration(milliseconds: 80),
      notifyBusy: false,
    );

    if (!wasViewOnly && hasDraft && draftId != null && draftId.isNotEmpty) {
      var unlocked = await _unlockDraftQuietly(draftId);
      if (!unlocked) {
        await Future<void>.delayed(const Duration(seconds: 2));
        unlocked = await _unlockDraftQuietly(draftId);
      }
      if (!unlocked && mounted && epoch == _tableAttachEpoch) {
        NotificationOverlayManager().showWarning(
          title: 'Đang nhả khóa nền',
          message: tr(
              'Đã về sơ đồ — máy khác thử «Lấy quyền» nếu vẫn báo đang sửa'),
        );
      }
    }

    // Xóa hết món rồi thoát (vd dòng tiền giờ tự thêm khi mở ghế): đơn tạm rỗng vẫn giữ bàn — sơ đồ hiện
    // «-- · 1 khách» thay vì «Trống», phải vào menu «Trả về bàn trống». Hủy đơn tạm rỗng đó.
    if (draftConfirmedEmpty && draftId != null && draftId.isNotEmpty &&
        !PosOfflineService.isOfflineSession(sessionId)) {
      try {
        await _api.cancelPosSaleDraft(draftId);
      } catch (_) {}
      if (mounted && epoch == _tableAttachEpoch) _scheduleFloorQuietRefresh();
    }

    if (PosOfflineService.isOfflineSession(sessionId)) {
      // Bàn mở offline chưa có món → bỏ giữ bàn trên máy (máy chủ chưa biết bàn này).
      if (emptyCart) unawaited(PosOfflineService.instance.clearTable(resourceId));
    } else if (emptyCart && !hasDraft && (resourceId ?? '').isNotEmpty) {
      try {
        await _api.freePosServiceResource(resourceId!);
      } catch (_) {}
    } else if (emptyCart && !hasDraft && sessionId != null && sessionId.isNotEmpty) {
      try {
        await _api.closePosResourceSession(sessionId);
      } catch (_) {}
    }

    if (!mounted || epoch != _tableAttachEpoch) return;
    _suspendDraftAutosave = false;
  }

  Future<void> _openResourceFloor() async {
    if (_useFloorAsPrimary) {
      await _returnToFloorMap();
      return;
    }
    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => PosResourceFloorScreen(
          manageMode: false,
          sellProfile: _industrySettings?.sellProfile,
          promptGuestCountOnOpen:
              _industrySettings?.promptGuestCountOnOpen == true,
          allowProvisionalBill: _allowProvisionalBill,
          onResourceFreed: _onFloorResourceFreed,
          zeroPendingKitchenResourceIds: _kitchenClearedResourceIds,
          billRequestedResourceIds: _billRequestedResourceIds,
          releasedOrderIds: Set<String>.from(_floorReleasedOrderIds),
          freedResourceIds: Set<String>.from(_floorFreedResourceIds),
          onReconcileOptimisticFlags: _reconcileOptimisticFloorFlags,
          onKitchenPrintFailed: _enqueueFailedKitchenPrint,
        ),
      ),
    );
    if (!mounted || result == null) return;
    await _attachFloorResult(result);
  }

  /// Sơ đồ trả bàn trống / chuyển-tách bàn → hủy draft/session local nếu đúng bàn đang gắn.
  void _onFloorResourceFreed(String resourceId) {
    // Không hủy lượt lưu chung: bàn được trả có thể không phải tab đang mở (tab khớp bàn bỏ dirty bên dưới).
    _suspendDraftAutosave = true;
    _markFloorResourceFreed(resourceId);
    final key = resourceId.toLowerCase();
    if (_billRequestedResourceIds.any((e) => e.toLowerCase() == key) ||
        _kitchenClearedResourceIds.any((e) => e.toLowerCase() == key)) {
      setState(() {
        _billRequestedResourceIds = {
          for (final e in _billRequestedResourceIds)
            if (e.toLowerCase() != key) e
        };
        _kitchenClearedResourceIds = {
          for (final e in _kitchenClearedResourceIds)
            if (e.toLowerCase() != key) e
        };
      });
    }
    final matchResource =
        (_tab.serviceResourceId ?? '').toLowerCase() == key;
    final draftId = _tab.draftOrderId;
    final orphanStaleCart = _tab.cart.isNotEmpty &&
        (_tab.serviceResourceId == null || _tab.serviceResourceId!.isEmpty) &&
        (draftId == null ||
            draftId.isEmpty ||
            _floorReleasedOrderIds.contains(draftId));
    // Luôn tắt dirty nếu đang gắn đúng bàn — kể cả khi đang xem sơ đồ.
    if (matchResource) {
      _tab.localDirty = false;
    }
    if (!matchResource && !orphanStaleCart) {
      _suspendDraftAutosave = false;
      return;
    }
    setState(() {
      _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
      _tab.sellerEmployeeId = _defaultSellerEmployeeId;
      _syncPaidAmount();
      _pendingKitchenCancels.clear();
      _floorMapVisible = true;
      _floorPaneKept = true;
      _tabletPaymentStage = false;
    });
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      _suspendDraftAutosave = false;
    });
  }

  /// Đánh dấu đã báo bếp theo SL / nội dung chốt lúc gửi ([snap]); không có mốc → như cũ (SL hiện tại).
  void _markKitchenSentAt(_SellCartLine l, ({double qty, String content})? snap) {
    if (snap == null) {
      l.markKitchenSent();
      return;
    }
    l.kitchenSentQty = math.min(snap.qty, l.qty);
    l.kitchenSentContent = snap.content;
  }

  /// Báo chế biến thành công: dòng chưa có phiên nhận phiên kế tiếp của hóa đơn (gọi thêm = phiên 2…).
  void _stampKitchenRound(Iterable<_SellCartLine> sent, [_SellInvoiceTab? onTab]) {
    final fresh = sent.where((l) => l.kitchenRound <= 0 && l.qty > 0).toList();
    if (fresh.isEmpty) return;
    final next = (onTab ?? _tab).cart.fold<int>(0, (m, l) => math.max(m, l.kitchenRound)) + 1;
    final now = DateTime.now().toUtc();
    for (final l in fresh) {
      l.kitchenRound = next;
      l.kitchenSentAt = now;
    }
  }

  Future<void> _kitchenSendCurrentTable() async {
    if (_kitchenSending || _checkingOut || _parking) return;
    // Chốt hóa đơn lúc bấm: trong lúc chờ máy chủ, thu ngân có thể đã sang bàn khác — phiếu giấy phải ghi đúng
    // bàn vừa báo, không phải bàn đang mở.
    final sendTab = _tab;
    // Theo «Nút dưới hóa đơn» (mặc định nhà hàng) — trước đây khóa cứng nhà hàng, karaoke bấm không có gì.
    if (!_kitchenNotifyOn) return;
    final sid = sendTab.resourceSessionId;
    if (sid == null || sid.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Chưa gắn bàn',
        message: tr('Chọn bàn trước khi báo chế biến'),
      );
      return;
    }

    final cancelLines = _collectKitchenCancelLines();
    final pendingLines =
        sendTab.cart.where((l) => l.kitchenHasPending).toList();
    if (cancelLines.isEmpty && pendingLines.isEmpty) {
      _showNothingToNotify();
      return;
    }

    if (!_serverReachable) {
      if (cancelLines.isNotEmpty) {
        NotificationOverlayManager().showWarning(
          title: 'Hủy món cần có mạng',
          message: tr('Món hủy giữ lại, báo hủy khi có mạng (cần ghi lý do lên máy chủ)'),
        );
      }
      if (pendingLines.isNotEmpty) await _sendKitchenOffline(pendingLines);
      return;
    }

    setState(() => _kitchenSending = true);
    try {
    // 1) Gộp hủy → một phiếu + ghi log (in khi bấm báo bếp, không in từng lần giảm SL).
    if (cancelLines.isNotEmpty) {
      final voided = await _voidKitchenSentLines(cancelLines);
      if (!mounted) return;
      if (!voided) {
        // User hủy dialog lý do — giữ pending hủy, không gửi món mới.
        return;
      }
      setState(() {
        _pendingKitchenCancels.clear();
        for (final l in sendTab.cart) {
          l.kitchenCancelPendingQty = 0;
        }
      });
    }

    if (pendingLines.isEmpty && cancelLines.isNotEmpty) {
      // Chỉ hủy — toast đã hiện trong _voidKitchenSentLines.
      return;
    }
    if (pendingLines.isEmpty) {
      return;
    }

    // 2) Đẩy draft lên server trước KitchenSend — chỉ máy đang giữ khóa mới được.
    // Đổi sang bàn khác trong lúc báo hủy → không lưu / gửi bếp hộ bàn kia (các bước dưới chỉ làm được trên tab đang mở).
    if (!identical(sendTab, _tab)) {
      NotificationOverlayManager().showWarning(
        title: 'Đã đổi bàn',
        message: tr('Mở lại bàn vừa báo rồi bấm Báo bếp để gửi món mới'),
      );
      return;
    }
    if (!await _ensureCanEditActiveDraft()) return;
    if (!await _ensureLockHeldForTableEdit(sendTab)) {
      NotificationOverlayManager().showError(
        title: 'Không giữ được bàn',
        message: sendTab.lockedByLabel != null
            ? 'Bàn vẫn mở trên ${sendTab.lockedByLabel}'
            : 'Thử lại sau vài giây',
      );
      return;
    }
    if (!await _awaitDraftAutosaveIdle(
          busyMessage: 'Đợi lưu xong rồi báo bếp lại')) {
      return;
    }
    await _ensureDeviceReady();
    if ((_posDeviceId ?? '').isEmpty || (_posDeviceName ?? '').isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Thiếu mã máy',
        message: tr('Không xác định được máy — mở lại app rồi thử báo bếp'),
      );
      return;
    }
    if (sendTab.draftReadOnly) {
      NotificationOverlayManager().showWarning(
        title: 'Chỉ xem',
        message: sendTab.lockedByLabel != null
            ? 'Bàn đang mở trên ${sendTab.lockedByLabel} — không báo bếp được'
            : 'Máy khác đang mở bàn này — nhờ máy đó thoát về sơ đồ rồi mở lại',
      );
      return;
    }
    final orderId = sendTab.draftOrderId;
    if (orderId != null && orderId.isNotEmpty) {
      sendTab.draftReadOnly = false;
    }
    // Luôn persist — kể cả khi !localDirty (kitchenSentQty có thể vừa đổi).
    sendTab.localDirty = true;
    final saved = await _persistDraftAutosave(
      forTab: sendTab,
      showLockError: true,
      retryOnConflict: false,
    );
    if (!mounted) return;
    if (!saved) {
      NotificationOverlayManager().showError(
        title: 'Chưa lưu được đơn',
        message: tr('Không báo bếp được — kiểm tra máy đang giữ bàn'),
      );
      return;
    }
    // Sửa giỏ trong lúc đang lưu → lưu thêm một lượt để máy chủ có đúng SL sắp chốt gửi bếp.
    if (sendTab.localDirty) {
      await _persistDraftAutosave(forTab: sendTab, showLockError: true, retryOnConflict: false);
      if (!mounted) return;
    }
    // Chốt SL / nội dung đúng lúc gửi: món thêm trong lúc chờ máy chủ không thuộc lần báo này. Trước đây đọc SL sau
    // khi máy chủ trả lời rồi đánh dấu «đã báo» cả phần vừa thêm → KDS không bao giờ nhận phần đó.
    final sentSnap = {
      for (final l in pendingLines) l: (qty: l.qty, content: l.kitchenContentNow),
    };
    var sendTicketLines = pendingLines
        .expand((l) => l.kitchenTicketLines(calledAt: DateTime.now()))
        .where((l) => l.qty > 0)
        .toList();

    // Cùng các món chờ như lần báo trước bị lỗi mạng → dùng lại mã, server trả lại
    // đúng lần đó để in (tránh mất phiếu khi server đã đánh dấu «đã gửi»).
    final kitchenFp = [
      sid,
      for (final l in pendingLines)
        '${l.rowId}:${l.qty}:${l.kitchenSentQty}:${l.kitchenChangeLines.join(',')}',
    ].join(';');
    if (sendTab.kitchenRequestId == null || sendTab.kitchenRequestFp != kitchenFp) {
      sendTab.kitchenRequestId = PosRequestId.newId();
      sendTab.kitchenRequestFp = kitchenFp;
    }
    final kitchenRequestId = sendTab.kitchenRequestId!;
    final res = await _api.kitchenSendPosResourceSession(
      sid,
      deviceId: _posDeviceId,
      deviceName: _posDeviceName,
      requestId: kitchenRequestId,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      sendTab.kitchenRequestId = null;
      sendTab.kitchenRequestFp = null;
    }
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: res['message']?.toString() ?? 'Không gửi được',
      );
      return;
    }
    final data = res['data'] is Map ? res['data'] as Map : const {};
    var sentData = data;
    var n = (data['sentLines'] as num?)?.toInt() ?? 0;
    var already = data['alreadyAllSent'] == true || n <= 0;
    var remoteVer = data['lockVersion'] is num
        ? (data['lockVersion'] as num).toInt()
        : int.tryParse('${data['lockVersion']}');

    // Client còn món mới nhưng server bảo alreadyAllSent → thường do draft
    // chưa kịp ghi Qty. Thử lưu lại + KitchenSend 1 lần — KHÔNG đánh dấu
    // kitchenSentQty=qty (trước đây làm mất phần tăng SL, không báo được nữa).
    if (sendTicketLines.isNotEmpty && already) {
      debugPrint(
        'POS kitchen: client pending=${sendTicketLines.length} but server alreadyAllSent — retry persist',
      );
      sendTab.localDirty = true;
      final savedRetry = await _persistDraftAutosave(
        forTab: sendTab,
        showLockError: true,
        retryOnConflict: identical(sendTab, _tab),
      );
      if (!mounted) return;
      if (savedRetry) {
        final res2 = await _api.kitchenSendPosResourceSession(
          sid,
          deviceId: _posDeviceId,
          deviceName: _posDeviceName,
          requestId: PosRequestId.newId(),
        );
        if (!mounted) return;
        if (res2['isSuccess'] == true) {
          final data2 = res2['data'] is Map ? res2['data'] as Map : const {};
          sentData = data2;
          n = (data2['sentLines'] as num?)?.toInt() ?? 0;
          already = data2['alreadyAllSent'] == true || n <= 0;
          remoteVer = data2['lockVersion'] is num
              ? (data2['lockVersion'] as num).toInt()
              : int.tryParse('${data2['lockVersion']}') ?? remoteVer;
        }
      }
      if (sendTicketLines.isNotEmpty && already) {
        NotificationOverlayManager().showError(
          title: 'Chưa báo được phần mới',
          message: tr(
            'Số lượng tăng chưa đồng bộ lên server — thử Báo bếp lại sau 1–2 giây',
          ),
        );
        return;
      }
    }

    // Máy chủ gửi bếp khác giỏ trên máy (máy khác đã báo một phần / lần báo trước mất phản hồi nhưng máy chủ đã
    // ghi) → in theo đúng phần máy chủ vừa gửi, không in lặp món đã báo.
    if (sendTicketLines.isNotEmpty && !already) {
      final serverLines = _kitchenLinesFromSentItems(sentData['sentItems']);
      if (serverLines != null && !_sameKitchenQty(serverLines, sendTicketLines)) {
        debugPrint('POS kitchen: server sent ${serverLines.length} lines ≠ client '
            '${sendTicketLines.length} — print server list');
        sendTicketLines = serverLines;
      }
    }

    // Chỉ in khi server ghi nhận món mới. Nếu alreadyAllSent mà vẫn in
    // theo phiếu client → phiếu báo chế biến bị in lại (thường không liên tiếp
    // vì lệch đồng bộ / báo bếp từ sơ đồ trước đó).
    final shouldPrint = sendTicketLines.isNotEmpty &&
        !already &&
        _printSettings.kitchenSlipPrintMode.shouldPrintOnBaoBep;
    if (sendTicketLines.isNotEmpty && !already) {
      if (mounted) {
        setState(() {
          _stampKitchenRound(pendingLines, sendTab);
          for (final l in pendingLines) {
            _markKitchenSentAt(l, sentSnap[l]);
            l.kitchenCancelPendingQty = 0;
            // Không đánh dấu xuất kho đã in khi chỉ báo bếp — nếu không
            // thanh toán (mode auto) sẽ lọc hết dòng và không in phiếu kho.
          }
          _syncCheckoutKitchenChip();
          if (remoteVer != null && remoteVer > 0) {
            sendTab.lockVersion = remoteVer;
          }
          sendTab.localDirty = true;
        });
      }
      // Giữ lại lượt lưu này: «Báo bếp rồi thanh toán» phải chờ nó xong (lưu nháp tăng số phiên bản đơn;
      // thanh toán mang số cũ thì máy chủ báo «Đơn đã thay đổi trên máy khác»).
      final postSave = _persistDraftAutosave(forTab: sendTab, retryOnConflict: identical(sendTab, _tab));
      _kitchenPostSave = postSave;
      unawaited(postSave);

      // Mở lại nút ngay khi server đã nhận món — in chạy nền (A7 không đơ).
      if (_kitchenSending && mounted) {
        setState(() => _kitchenSending = false);
      }
      final rid = sendTab.serviceResourceId;
      if (rid != null && rid.isNotEmpty && mounted) {
        setState(() {
          _kitchenClearedResourceIds = {
            ..._kitchenClearedResourceIds,
            rid.toLowerCase(),
          };
        });
      }
      NotificationOverlayManager().showSuccess(
        title: tr('Đã báo chế biến ${sendTicketLines.length} món'),
        message: tr(formatPosTableLabel(
          areaName: sendTab.serviceAreaName,
          tableName: sendTab.serviceResourceName,
        )),
        relatedEntityType: kPosPrintNotifyKind,
      );
      unawaited(_dispatchKitchenNotifyPrint(
        tab: sendTab,
        shouldPrint: shouldPrint,
        sendTicketLines: sendTicketLines,
        pendingLines: List<_SellCartLine>.from(pendingLines),
      ));
      return;
    }

    // Không còn phiếu client — thật sự không có món mới.
    if (sendTicketLines.isNotEmpty) {
      // Không bao giờ đánh dấu sent khi vẫn còn pending client.
      return;
    }
    if (mounted) {
      setState(() {
        for (final l in pendingLines) {
          _markKitchenSentAt(l, sentSnap[l]);
          l.kitchenCancelPendingQty = 0;
        }
        _syncCheckoutKitchenChip();
        if (remoteVer != null && remoteVer > 0) {
          sendTab.lockVersion = remoteVer;
        }
        sendTab.localDirty = true;
      });
      await _persistDraftAutosave(forTab: sendTab, retryOnConflict: identical(sendTab, _tab));
    }

    if (!mounted) return;
    final rid = sendTab.serviceResourceId;
    if (rid != null && rid.isNotEmpty) {
      setState(() {
        _kitchenClearedResourceIds = {
          ..._kitchenClearedResourceIds,
          rid.toLowerCase(),
        };
      });
    }
    _showNothingToNotify();
    } finally {
      if (mounted && _kitchenSending) {
        setState(() => _kitchenSending = false);
      }
    }
  }

  void _showNothingToNotify() {
    final n = _tab.cart.length;
    NotificationOverlayManager().showInfo(
      title: tr(n == 0 ? 'Chưa có món để báo' : 'Không còn món nào để báo'),
      message: tr(n == 0
          ? 'Thêm món vào bàn rồi bấm Thông báo'
          : 'Cả $n món đã báo chế biến — gọi thêm món mới thì báo tiếp'),
    );
  }

  /// In phiếu bếp / tem ly sau khi server đã nhận món — không chặn nút Thông báo.
  /// In phiếu bếp nền sau khi đã báo bếp. Món đã được ghi «đã báo bếp» TRƯỚC khi in, nên phiếu được ghi xuống hàng
  /// chờ in trên máy trước: app bị tắt / hết pin / lỗi giữa chừng thì mở lại vẫn còn phiếu để in lại. Trước đây
  /// phiếu chỉ nằm trong bộ nhớ, mất là không còn gì để in lại mà món vẫn hiện «đã báo».
  Future<void> _dispatchKitchenNotifyPrint({
    _SellInvoiceTab? tab,
    required bool shouldPrint,
    required List<KitchenTicketLine> sendTicketLines,
    required List<_SellCartLine> pendingLines,
  }) async {
    final src = tab ?? _tab;
    final PendingKitchenPrintJob? wal = shouldPrint && sendTicketLines.isNotEmpty
        ? PendingKitchenPrintJob(
            id: 'kitchen_wal_${DateTime.now().microsecondsSinceEpoch}',
            isCancel: false,
            tableName: formatPosTableLabel(
              areaName: src.serviceAreaName,
              tableName: src.serviceResourceName,
            ),
            senderName: _kitchenSenderName(),
            orderNo: src.draftOrderNo,
            lines: sendTicketLines,
          )
        : null;
    if (wal != null) {
      _inflightKitchenPrints.add(wal);
      unawaited(_persistPendingPrintQueue());
    }
    var keepWal = false;
    try {
      await _dispatchKitchenNotifyPrintCore(
        tab: tab,
        shouldPrint: shouldPrint,
        sendTicketLines: sendTicketLines,
        pendingLines: pendingLines,
      );
    } catch (e) {
      debugPrint('Kitchen notify print: $e');
      if (wal != null) {
        // Lỗi giữa lúc in: đưa phiếu ra hàng chờ in để thu ngân in lại. Màn đã đóng thì giữ bản lưu trên máy.
        if (mounted) {
          _enqueueFailedKitchenPrint(wal);
        } else {
          keepWal = true;
        }
      }
    } finally {
      if (wal != null && !keepWal) {
        _inflightKitchenPrints.removeWhere((j) => j.id == wal.id);
        if (mounted) {
          unawaited(_persistPendingPrintQueue());
        } else {
          // Màn đã đóng: gỡ bản ghi tạm trên đĩa / ở màn bán mới (đã đọc lên) — phiếu treo nếu có
          // sẽ vào qua PosPendingPrintSink.
          unawaited(PosPendingPrintSink.instance.removeKitchen(wal.id, storeId: _storeId));
        }
      }
    }
  }

  Future<void> _dispatchKitchenNotifyPrintCore({
    _SellInvoiceTab? tab,
    required bool shouldPrint,
    required List<KitchenTicketLine> sendTicketLines,
    required List<_SellCartLine> pendingLines,
  }) async {
    var kitchenOk = true;
    // Chốt bàn / đơn / người gửi lúc gửi — phiếu treo dựng sau 60s, lúc đó thu ngân có thể đã sang bàn khác.
    final src = tab ?? _tab;
    final hangTable = formatPosTableLabel(
      areaName: src.serviceAreaName,
      tableName: src.serviceResourceName,
    );
    final hangOrderNo = src.draftOrderNo;
    final hangSender = _kitchenSenderName();
    if (shouldPrint) {
      var enqueuedPerPrinterFail = false;
      kitchenOk = await printKitchenCompactSlip(
        tableName: hangTable,
        isCancel: false,
        lines: sendTicketLines,
        senderName: hangSender,
        orderNo: hangOrderNo,
        waitForCompletion: false,
        showFeedback: false,
        onCloudHang: ({
          required String jobId,
          required String printerId,
          required String printerName,
          required List<KitchenTicketLine> lines,
          String? referenceNo,
        }) {
          _enqueueFailedKitchenPrint(
            PendingKitchenPrintJob(
              id: 'kitchen_hang_$jobId',
              isCancel: false,
              tableName: hangTable,
              senderName: hangSender,
              orderNo: hangOrderNo,
              lines: lines,
              printerId: printerId,
              printerName: printerName,
              errorMessage: PosPrintOrchestrator.instance
                  .hangReason(jobId, printerName, printerId: printerId),
            ),
          );
          NotificationOverlayManager().showWarning(
            title: 'Phiếu bếp treo',
            message: tr(
              'Máy $printerName chưa in (${lines.length} món) — mở hàng chờ để in lại',
            ),
            relatedEntityType: kPosPrintNotifyKind,
            duration: const Duration(seconds: 5),
            onTap: () {
              if (mounted) unawaited(_openPendingPrintQueue());
            },
          );
        },
        onPrinterFailed: ({
          required String printerId,
          required String printerName,
          required List<KitchenTicketLine> lines,
          required String errorMessage,
        }) {
          enqueuedPerPrinterFail = true;
          _enqueueFailedKitchenPrint(
            PendingKitchenPrintJob(
              id:
                  'kitchen_fail_${printerId}_${DateTime.now().millisecondsSinceEpoch}',
              isCancel: false,
              tableName: hangTable,
              senderName: hangSender,
              orderNo: hangOrderNo,
              lines: lines,
              printerId: printerId,
              printerName: printerName,
              errorMessage: errorMessage,
            ),
          );
        },
      );
      if (!kitchenOk && !enqueuedPerPrinterFail) {
        _enqueueFailedKitchenPrint(
          PendingKitchenPrintJob(
            id: 'kitchen_${DateTime.now().millisecondsSinceEpoch}',
            isCancel: false,
            tableName: hangTable,
            senderName: hangSender,
            orderNo: hangOrderNo,
            lines: sendTicketLines,
            errorMessage: await kitchenPrintFailureReason(),
          ),
        );
      }
      if (!kitchenOk && mounted) {
        NotificationOverlayManager().showWarning(
          title: 'Đã báo bếp — chưa in phiếu',
          message: tr('Mở biểu tượng chờ in để in lại'),
          relatedEntityType: kPosPrintNotifyKind,
          onTap: () {
            if (mounted) unawaited(_openPendingPrintQueue());
          },
        );
      }
    }
    if (_printSettings.shouldPrintCupOnKitchenSend) {
      // Bàn / mã đơn chốt lúc gửi (như phiếu bếp) — in tem sau khi chờ phiếu bếp, thu ngân có thể đã
      // sang bàn khác; lấy theo _tab lúc in thì tem ghi nhầm bàn / đơn.
      await _printCupLabelsForLines(
        pendingLines,
        tableLabelOverride: hangTable,
        orderNoOverride: hangOrderNo ?? '',
        showFeedback: false,
      );
    }
  }

  /// Chỉ lấy SL hủy chờ in từ dòng giỏ — không cộng `_pendingKitchenCancels`
  /// cùng lúc (tránh in đúp khi trước đây ghi cả hai).
  List<KitchenTicketLine> _collectKitchenCancelLines() {
    final list = <KitchenTicketLine>[
      ..._pendingKitchenCancels,
    ];
    // Pending list đã có → không cộng thêm kitchenCancelPendingQty (legacy).
    if (_pendingKitchenCancels.isEmpty) {
      for (final l in _tab.cart) {
        if (l.kitchenCancelPendingQty <= 0) continue;
        list.add(KitchenTicketLine(
          productName: l.product.name,
          qty: l.kitchenCancelPendingQty,
          unitName: l.unitLabel,
          note: l.kitchenNoteFor(l.kitchenCancelPendingQty),
          productId: l.product.id,
          sentBefore: l.kitchenSentQty,
          lineKey: '${l.rowId}',
        ));
      }
    }
    // Gộp cùng SP + đơn vị + ghi chú. Gộp theo tên làm hai món khác ghi chú
    // dồn thành một dòng (bếp hủy nhầm phần còn giữ), và hai SP trùng tên bị
    // gán chung productId nên phiếu hủy chạy sai máy in.
    final merged = <String, KitchenTicketLine>{};
    for (final l in list) {
      final key = '${l.productId ?? l.productName}'
          '|${l.unitName ?? ''}|${l.note ?? ''}';
      final prev = merged[key];
      if (prev == null) {
        merged[key] = l;
      } else {
        merged[key] = KitchenTicketLine(
          productName: prev.productName,
          qty: prev.qty + l.qty,
          unitName: prev.unitName,
          note: prev.note ?? l.note,
          productId: prev.productId ?? l.productId,
          sentBefore: prev.sentBefore ?? l.sentBefore,
          lineKey: prev.lineKey ?? l.lineKey,
        );
      }
    }
    return merged.values.toList();
  }

  String _kitchenSenderName() {
    final id = _tab.sellerEmployeeId ?? _defaultSellerEmployeeId;
    Map<String, dynamic>? seller;
    for (final s in _sellSellers) {
      if (s['employeeId']?.toString() == id) {
        seller = s;
        break;
      }
    }
    if (seller == null) {
      for (final s in _sellSellers) {
        if (s['isSelf'] == true) {
          seller = s;
          break;
        }
      }
    }
    String? pick(Map<String, dynamic>? s) {
      if (s == null) return null;
      for (final key in ['displayName', 'email', 'phone']) {
        final v = s[key]?.toString().trim();
        if (v != null && v.isNotEmpty && !_looksLikeDeviceName(v)) return v;
      }
      return null;
    }

    final fromSeller = pick(seller);
    if (fromSeller != null) return fromSeller;

    try {
      final user = Provider.of<AuthProvider>(context, listen: false).user;
      if (user != null) {
        final n = user.fullName.trim();
        if (n.isNotEmpty && !_looksLikeDeviceName(n)) return n;
        if (user.email.trim().isNotEmpty) return user.email.trim();
      }
    } catch (_) {}
    return 'Thu ngân';
  }

  bool _looksLikeDeviceName(String s) {
    final u = s.toUpperCase();
    return u.contains('SUNMI') ||
        u.contains('V2S') ||
        u.contains('_GL') ||
        u.startsWith('ANDROID') ||
        RegExp(r'^[A-Z0-9]{8,}$').hasMatch(u);
  }

  /// Đánh dấu tạm tính + in hóa đơn tạm — ở lại màn đơn hàng (không về sơ đồ).
  Future<void> _printProvisionalBill() async {
    if (_provisionalPrinting || _checkingOut || _parking) return;
    if (!_allowProvisionalBill) {
      NotificationOverlayManager().showWarning(
        title: 'Chưa cấp quyền',
        message: tr('Bật «Cho phép tạm tính» trong Ngành hàng'),
      );
      return;
    }
    if (!Provider.of<PermissionProvider>(context, listen: false)
        .canPosPrintBill()) {
      NotificationOverlayManager().showWarning(
        title: tr('Không có quyền'),
        message: tr('Tài khoản chưa được cấp quyền «In tạm tính» — nhờ quản lý tick trong Phân quyền.'),
      );
      return;
    }
    if (_tab.cart.isEmpty) return;
    if (!await _ensureCanEditActiveDraft()) return;

    _refreshTimedLineQtys();

    setState(() => _provisionalPrinting = true);
    try {
      // Đợi autosave ngắn — tối đa ~1.6s rồi flush 1 lần.
      _suspendDraftAutosave = true;
      _draftAutosavePending.remove(_tab);
      try {
        for (var i = 0; i < 20 && _autosavingDraft; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        if (_tab.localDirty || (_tab.draftOrderId ?? '').isEmpty) {
          final saved = await _persistDraftAutosave(
            forTab: _tab,
            showLockError: true,
            retryOnConflict: true,
          );
          if (!mounted) return;
          if (!saved) return;
        }
      } finally {
        _suspendDraftAutosave = false;
      }
      final orderId = _tab.draftOrderId;
      if (orderId == null || orderId.isEmpty) {
        NotificationOverlayManager().showError(
          title: 'Chưa lưu đơn',
          message: tr('Lưu đơn tạm trước khi in tạm tính'),
        );
        return;
      }

      final rid = _tab.serviceResourceId;
      final sidCached = _tab.resourceSessionId;

      String? billDenied;
      final billFuture = () async {
        var billMarked = false;
        if (rid != null && rid.isNotEmpty) {
          final byRes =
              await _api.requestPosResourceBillByResource(rid, requested: true);
          if (byRes['statusCode'] == 403) {
            billDenied = byRes['message']?.toString();
            return false;
          }
          if (byRes['isSuccess'] == true) {
            billMarked = true;
            final data = byRes['data'] is Map ? byRes['data'] as Map : null;
            final sid = (data?['sessionId'] ?? data?['SessionId'])?.toString();
            if (sid != null && sid.isNotEmpty) {
              _tab.resourceSessionId = sid;
            }
          }
        }
        if (!billMarked) {
          var sid = sidCached ?? _tab.resourceSessionId;
          if ((sid == null || sid.isEmpty)) {
            final probe = await _api.getPosSale(orderId);
            if (probe['isSuccess'] == true && probe['data'] is Map) {
              final m = probe['data'] as Map;
              sid =
                  (m['resourceSessionId'] ?? m['ResourceSessionId'])?.toString();
              if (sid != null && sid.isNotEmpty) {
                _tab.resourceSessionId = sid;
              }
            }
          }
          if (sid != null && sid.isNotEmpty) {
            final billRes =
                await _api.requestPosResourceBill(sid, requested: true);
            if (billRes['statusCode'] == 403) {
              billDenied = billRes['message']?.toString();
            }
            billMarked = billRes['isSuccess'] == true;
          }
        }
        return billMarked;
      }();

      final orderFuture = _api.getPosSale(orderId);
      final results = await Future.wait([billFuture, orderFuture]);
      if (!mounted) return;
      final billMarked = results[0] as bool;
      final res = results[1] as Map<String, dynamic>;
      // Máy chủ từ chối (thiếu quyền «In tạm tính») → không in phiếu, không tô bàn.
      if (billDenied != null) {
        NotificationOverlayManager().showError(
          title: tr('Không in tạm tính'),
          message: (billDenied ?? '').isNotEmpty
              ? billDenied!
              : tr('Tài khoản chưa được cấp quyền «In tạm tính».'),
        );
        return;
      }

      if (rid != null && rid.isNotEmpty) {
        final key = rid.toLowerCase();
        setState(() {
          _billRequestedResourceIds = {..._billRequestedResourceIds, key};
        });
      }
      if (!billMarked && _isTableOrderMode) {
        NotificationOverlayManager().showWarning(
          title: 'Chưa lưu trạng thái tạm tính',
          message: tr(
            'Đã tô màu ${_sellProfile.resourceNoun} tạm — kiểm tra lại nếu reload mất màu',
          ),
        );
      }

      if (res['isSuccess'] != true || res['data'] is! Map) {
        NotificationOverlayManager().showError(
          title: 'Không in tạm tính',
          message: res['message']?.toString() ?? 'Không tải được đơn',
        );
        return;
      }
      final map = Map<String, dynamic>.from(res['data'] as Map);
      map['soldBy'] = _kitchenSenderName();
      final order = PosSaleOrder.fromJson(map);

      // In nền — không thoát về sơ đồ bàn.
      unawaited(() async {
        var maybePrinted = false;
        final ok = await printPosSaleOrder(
          context: context,
          order: order,
          onMaybePrinted: () => maybePrinted = true,
          branchName: _storeSettings.storeName.isNotEmpty
              ? _storeSettings.storeName
              : null,
          storeAddress:
              _storeSettings.address.isNotEmpty ? _storeSettings.address : null,
          storePhone:
              _storeSettings.phone.isNotEmpty ? _storeSettings.phone : null,
          mergeSameItems: _printSettings.mergeSameItems,
          copies: _printSettings.copies,
          templateId: _printSettings.templateId,
          skipDedup: true,
          preferDevicePrintOnly: true,
          showFeedback: false,
          documentTitle: 'HÓA ĐƠN TẠM TÍNH',
        );
        if (!mounted) return;
        if (ok) {
          NotificationOverlayManager().showSuccess(
            title: 'Tạm tính',
            message: tr('Đã gửi in hóa đơn tạm tính'),
          );
        } else if (maybePrinted) {
          // Máy đứt khi đang in: đừng gợi ý in lại ngay (có thể đã ra phiếu).
          NotificationOverlayManager().showWarning(
            title: 'Phiếu có thể đã in',
            message: PosPrintOrchestrator.maybePrintedMessage,
          );
        } else {
          // Nói rõ khi chưa cài máy in hóa đơn (như «Mở két») — trước đây chỉ «Kiểm tra máy in».
          final orch = PosPrintOrchestrator.instance;
          final noBillPrinter = orch.resolvePrinter(PosPrintDocumentTypes.saleInvoice) == null &&
              !await PosPrinterTransport.isSunmiDevice();
          if (!mounted) return;
          NotificationOverlayManager().showError(
            title: 'In tạm tính thất bại',
            message: tr(noBillPrinter
                ? 'Chưa cài máy in hóa đơn — vào Thiết lập SBOX › Máy in'
                : 'Kiểm tra máy in — thử in lại'),
          );
        }
      }());
    } finally {
      if (mounted) setState(() => _provisionalPrinting = false);
    }
  }

  Future<CancelReturnReasonResult?> _promptKitchenVoidReason() async {
    final reasonCfg =
        CancelReturnReasonConfig.fromExtraJson(_industrySettings?.extraJson);
    return showPosCancelReturnReasonDialog(
      context,
      config: reasonCfg,
      title: 'Lý do hủy món bếp',
      force: true,
      allowCustom: true,
    );
  }

  static String _kitchenVoidReasonNote(CancelReturnReasonResult r) {
    final parts = <String>[];
    final reason = r.reason.trim();
    if (reason.isNotEmpty) parts.add('Lý do: $reason');
    final detail = r.detailNote?.trim();
    if (detail != null && detail.isNotEmpty) parts.add(detail);
    return parts.join('\n');
  }

  /// In phiếu hủy bếp + ghi log server (đánh dấu nếu đã tạm tính).
  /// [reasonResult] truyền sẵn nếu đã hỏi lý do trước khi sửa giỏ (tránh hủy dialog mà món đã mất).
  /// Trả về false nếu user hủy dialog lý do (chưa ghi log / chưa in).
  /// Sau tạm tính + cửa hàng bật «cần quản lý duyệt»: hỏi duyệt TRƯỚC khi bỏ món (máy chủ cũng chặn —
  /// đây chỉ để không bỏ món trên máy rồi mới bị từ chối).
  /// Bớt / hủy món đã gửi bếp: tài khoản không có quyền «Hủy món đã gửi bếp» (order / thu ngân) → chủ / quản lý
  /// nhập mật khẩu duyệt. Hỏi TRƯỚC khi bỏ món trên máy — máy chủ cũng chặn khi lưu đơn.
  Future<bool> _ensureVoidSentPermission() async {
    if (context.read<PermissionProvider>().canPosVoidSent()) return true;
    if (ApiService.hasPosApprovalToken) return true;
    return confirmPosManagerApproval(
        context, 'Cần quản lý duyệt: hủy món đã gửi bếp — tài khoản chưa có quyền «Hủy món đã gửi bếp».');
  }

  /// Bàn / số món / tổng tiền gửi kèm yêu cầu duyệt từ xa (chủ duyệt trên SBOX BOSS).
  PosApprovalSnapshot _remoteApprovalSnapshot() {
    final hasTable = (_tab.serviceResourceName ?? '').trim().isNotEmpty ||
        (_tab.serviceAreaName ?? '').trim().isNotEmpty;
    final itemCount = _tab.cart.length;
    final parts = <String>[
      if (hasTable) formatPosTableLabel(areaName: _tab.serviceAreaName, tableName: _tab.serviceResourceName),
      if ((_tab.draftOrderNo ?? '').trim().isNotEmpty) _tab.draftOrderNo!.trim(),
      if (itemCount > 0) '$itemCount món',
    ];
    final total = _grandTotal;
    return (
      detail: parts.isEmpty ? null : parts.join(' · '),
      amount: total > 0 ? total : null,
      sessionId: _tab.resourceSessionId,
    );
  }

  Future<bool> _ensureAfterBillApproval(String action) async {
    final s = _industrySettings;
    if (s == null || !PosAfterBillApprovalConfig.isActive(s)) return true;
    final rid = _tab.serviceResourceId?.toLowerCase();
    if (rid == null || !_billRequestedResourceIds.any((e) => e.toLowerCase() == rid)) return true;
    if (PosAfterBillApprovalConfig.isManagerRole(context.read<AuthProvider>().user?.role)) return true;
    if (ApiService.hasPosApprovalToken) return true;
    return confirmPosManagerApproval(context, 'Cần quản lý duyệt: $action sau khi đã in tạm tính cho khách.');
  }

  Future<bool> _voidKitchenSentLines(
    List<KitchenTicketLine> lines, {
    CancelReturnReasonResult? reasonResult,
  }) async {
    if (lines.isEmpty || !_isTableOrderMode) return true;
    final resolved = reasonResult ?? await _promptKitchenVoidReason();
    if (resolved == null || !mounted) return false;
    final reasonNote = _kitchenVoidReasonNote(resolved);
    // Chốt bàn / đơn / người gửi lúc gửi — phiếu treo dựng sau 60s, lúc đó thu ngân có thể đã sang bàn khác.
    final hangTable = formatPosTableLabel(
      areaName: _tab.serviceAreaName,
      tableName: _tab.serviceResourceName,
    );
    final hangOrderNo = _tab.draftOrderNo;
    final hangSender = _kitchenSenderName();
    final printLines = [
      for (final l in lines)
        KitchenTicketLine(
          productName: l.productName,
          qty: l.qty,
          unitName: l.unitName,
          note: [l.note, reasonNote]
              .where((s) => (s ?? '').trim().isNotEmpty)
              .join('\n'),
          productId: l.productId,
          sentBefore: l.sentBefore,
          lineKey: l.lineKey,
          calledAt: l.calledAt,
        ),
    ];
    final body = <String, dynamic>{
      'lines': lines
          .map((l) => {
                if ((l.productId ?? '').isNotEmpty) 'productId': l.productId,
                'productName': l.productName,
                'qty': l.qty,
                if ((l.unitName ?? '').isNotEmpty) 'unitName': l.unitName,
                if ((l.note ?? '').isNotEmpty) 'lineNote': l.note,
              })
          .toList(),
      if (_tab.draftOrderId != null) 'saleOrderId': _tab.draftOrderId,
      if (hangOrderNo != null) 'orderNo': hangOrderNo,
      if (_tab.resourceSessionId != null)
        'resourceSessionId': _tab.resourceSessionId,
      if (_tab.serviceResourceId != null)
        'serviceResourceId': _tab.serviceResourceId,
      'resourceName': hangTable,
      // ok=true chỉ nghĩa là đã gửi/enqueue — chưa chắc giấy đã ra.
      'printed': false,
      if (_posDeviceName != null) 'deviceName': _posDeviceName,
      if (resolved.reason.isNotEmpty) 'reason': resolved.reason,
      if ((resolved.detailNote ?? '').isNotEmpty)
        'detailNote': resolved.detailNote,
    };
    // Ghi lên máy chủ TRƯỚC khi in phiếu hủy / bỏ món: sau tạm tính máy chủ có thể đòi quản lý duyệt
    // (ApiService tự mở hộp duyệt rồi gửi lại). Không được duyệt → giữ nguyên món. Mất mạng → vẫn hủy như cũ.
    var voidRes = const <String, dynamic>{};
    if (PosNetworkMonitor.instance.reachable.value) {
      voidRes = await _api.createPosKitchenVoids(body);
      // Máy chủ đang lỗi / khởi động lại (5xx): thử lại một lần — không ghi được thì màn bếp không có thẻ hủy.
      final voidCode = voidRes['statusCode'];
      if (voidRes['isSuccess'] != true && voidCode is int && voidCode >= 500) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        voidRes = await _api.createPosKitchenVoids(body);
      }
    } else {
      unawaited(_api.createPosKitchenVoids(body));
    }
    if (ApiService.isPosApprovalDenied(voidRes)) {
      if (mounted) {
        NotificationOverlayManager().showWarning(
          title: 'Chưa hủy món',
          message: tr('Cần chủ / quản lý duyệt vì khách đã nhận phiếu tạm tính'),
        );
      }
      return false;
    }
    // Máy chủ từ chối hẳn (4xx: thiếu lý do theo thiết lập, không có quyền chi nhánh…) → GIỮ món. Trước đây vẫn bỏ món
    // khỏi giỏ + in phiếu hủy: bếp hủy món mà sổ hủy không có, lần lưu đơn sau món biến mất không dấu vết.
    // Mất mạng / máy chủ lỗi 5xx vẫn hủy như cũ (bán khi mất mạng).
    final refusedCode = voidRes['statusCode'];
    if (voidRes.isNotEmpty &&
        voidRes['isSuccess'] != true &&
        refusedCode is int &&
        refusedCode >= 400 &&
        refusedCode < 500 &&
        !PosOfflineService.isConnectionFailure(voidRes)) {
      if (mounted) {
        NotificationOverlayManager().showWarning(
          title: 'Chưa hủy món',
          message: voidRes['message']?.toString() ?? tr('Máy chủ từ chối hủy món'),
        );
      }
      return false;
    }
    if (!mounted) return false;
    final shouldPrint =
        _printSettings.kitchenSlipPrintMode != PosKitchenSlipPrintMode.off;
    var enqueuedPerPrinterFail = false;
    final ok = !shouldPrint
        ? true
        : await printKitchenCompactSlip(
            tableName: hangTable,
            isCancel: true,
            lines: printLines,
            senderName: hangSender,
            orderNo: hangOrderNo,
            waitForCompletion: false,
            skipDedup: true,
            onCloudHang: ({
              required String jobId,
              required String printerId,
              required String printerName,
              required List<KitchenTicketLine> lines,
              String? referenceNo,
            }) {
              _enqueueFailedKitchenPrint(
                PendingKitchenPrintJob(
                  id: 'kcancel_hang_$jobId',
                  isCancel: true,
                  tableName: hangTable,
                  senderName: hangSender,
                  orderNo: hangOrderNo,
                  lines: lines,
                  printerId: printerId,
                  printerName: printerName,
                  errorMessage: 'Chưa in phiếu hủy sau 60s ($printerName)',
                ),
              );
            },
            onPrinterFailed: ({
              required String printerId,
              required String printerName,
              required List<KitchenTicketLine> lines,
              required String errorMessage,
            }) {
              enqueuedPerPrinterFail = true;
              _enqueueFailedKitchenPrint(
                PendingKitchenPrintJob(
                  id:
                      'kcancel_fail_${printerId}_${DateTime.now().millisecondsSinceEpoch}',
                  isCancel: true,
                  tableName: hangTable,
                  senderName: hangSender,
                  orderNo: hangOrderNo,
                  lines: lines,
                  printerId: printerId,
                  printerName: printerName,
                  errorMessage: errorMessage,
                ),
              );
            },
          );
    if (!mounted) return true;
    if (ok) {
      NotificationOverlayManager().showSuccess(
        title: shouldPrint ? 'Đã gửi phiếu hủy bếp' : 'Đã ghi hủy',
        message: '${lines.length} món · ${_tab.serviceResourceName ?? ''}',
      );
    } else {
      if (!enqueuedPerPrinterFail) {
        _enqueueFailedKitchenPrint(
          PendingKitchenPrintJob(
            id: 'kcancel_${DateTime.now().millisecondsSinceEpoch}',
            isCancel: true,
            tableName: hangTable,
            senderName: hangSender,
            orderNo: hangOrderNo,
            // printLines (kèm dòng lý do hủy) — in lại từ hàng chờ phải giống phiếu gốc.
            lines: printLines,
            errorMessage: 'In phiếu hủy thất bại',
          ),
        );
      }
      NotificationOverlayManager().showWarning(
        title: 'Đã ghi hủy — chưa in phiếu',
        message: tr('Mở chờ in để in lại phiếu hủy bếp'),
      );
    }
    return true;
  }

  int get _kitchenPendingLineCount =>
      _tab.cart.where((l) => l.kitchenHasPending).length;

  int get _kitchenCancelPendingCount {
    var n = _pendingKitchenCancels.length;
    for (final l in _tab.cart) {
      if (l.kitchenCancelPendingQty > 0) n++;
    }
    return n;
  }

  int get _kitchenActionCount =>
      _kitchenPendingLineCount + _kitchenCancelPendingCount;

  /// Nhãn nút Thông báo bếp — kèm số món chờ báo (giống «Báo bếp (n)» cũ).
  String get _kitchenNotifyButtonLabel {
    if (_kitchenSending) return 'Đang gửi…';
    final word = _kitchenActionWord;
    if (_kitchenActionCount == 0) return word;
    if (_kitchenCancelPendingCount > 0 && _kitchenPendingLineCount == 0) {
      return 'Báo hủy ($_kitchenCancelPendingCount)';
    }
    if (_kitchenCancelPendingCount > 0) {
      return '$word ($_kitchenActionCount)';
    }
    return '$word ($_kitchenPendingLineCount)';
  }

  /// Số TEM sẽ in (mỗi phần 1 tem; SL lẻ 0,5 = 1 tem) — trước đếm số dòng món, «In tem ly (4)» mà ra 20 tem.
  int get _cupLabelPendingCount {
    var n = 0;
    for (final l in _tab.cart) {
      final q = l.cupLabelPendingQty;
      if (q <= 0) continue;
      n += q == q.roundToDouble() ? q.round().clamp(1, 99) : 1;
    }
    return n;
  }

  bool get _cupLabelActionEnabled =>
      _cupLabelPendingCount > 0 && _hasReadyLabelPrinter;

  Future<void> _refreshLabelPrinterReady() async {
    final ready = await hasReadyCupLabelPrinter();
    if (!mounted) return;
    if (ready != _hasReadyLabelPrinter) {
      setState(() => _hasReadyLabelPrinter = ready);
    }
  }

  Future<void> _printPendingCupLabels({bool showFeedback = true}) async {
    if (!_printSettings.cupLabelPrintMode.enabled) {
      if (showFeedback) {
        NotificationOverlayManager().showWarning(
          title: 'Tem ly tắt',
          message: tr('Bật trong Thiết lập máy in → Tem dán ly'),
        );
      }
      return;
    }
    final pending =
        _tab.cart.where((l) => l.cupLabelPendingQty > 0).toList();
    if (pending.isEmpty) {
      if (showFeedback) {
        NotificationOverlayManager().showWarning(
          title: 'Không có tem mới',
          message: tr('Mọi phần đã in tem hoặc giỏ trống'),
        );
      }
      return;
    }
    await _printCupLabelsForLines(pending, showFeedback: showFeedback);
  }

  Future<void> _printCupLabelsForLines(
    List<_SellCartLine> lines, {
    String? tableLabelOverride,
    String? orderNoOverride,
    bool showFeedback = true,
  }) async {
    if (lines.isEmpty) return;
    final table = (tableLabelOverride ??
            formatPosTableLabel(
              areaName: _tab.serviceAreaName,
              tableName: _tab.serviceResourceName,
            ))
        .trim();
    final orderNo = (orderNoOverride ?? _tab.draftOrderNo ?? '').trim();
    // Giỏ / đơn chứa các dòng lúc gửi — in xong ghi số tem vào đúng giỏ dù giỏ đã được dựng lại.
    final ownerTab = _tabs.where((t) => t.cart.contains(lines.first)).firstOrNull;
    final ownerOrderId = ownerTab?.draftOrderId;
    final tickets = <CupLabelTicket>[];
    for (final l in lines) {
      final pending = l.cupLabelPendingQty;
      if (pending <= 0) continue;
      final toppings = l.toppings
          .map((t) => posToppingNameWithQty(t.name, t.safeQty))
          .join(', ');
      final noteOnly = (l.lineNote ?? '').trim();
      final whole = pending == pending.roundToDouble();
      final copies = whole ? pending.round().clamp(1, 99) : 1;
      final unit = l.unitLabel.trim();
      final cupPrice = l.unitPrice + l.toppingExtraPerUnit;
      if (whole && copies > 1) {
        for (var i = 0; i < copies; i++) {
          tickets.add(CupLabelTicket(
            productName: l.product.name,
            productId: l.product.id,
            toppings: toppings.isEmpty ? null : toppings,
            note: noteOnly.isEmpty ? null : noteOnly,
            qtyLabel: '${i + 1}/$copies',
            tableLabel: table.isEmpty ? null : table,
            orderNo: orderNo.isEmpty ? null : orderNo,
            unitLabel: unit.isEmpty ? null : unit,
            price: cupPrice > 0 ? cupPrice : null,
            barcode: l.product.barcode,
            productCode: l.product.productCode,
          ));
        }
      } else {
        tickets.add(CupLabelTicket(
          productName: l.product.name,
          productId: l.product.id,
          toppings: toppings.isEmpty ? null : toppings,
          note: noteOnly.isEmpty ? null : noteOnly,
          qtyLabel: _qtyFmt.format(pending),
          tableLabel: table.isEmpty ? null : table,
          orderNo: orderNo.isEmpty ? null : orderNo,
          unitLabel: unit.isEmpty ? null : unit,
          price: cupPrice > 0 ? cupPrice : null,
          barcode: l.product.barcode,
          productCode: l.product.productCode,
        ));
      }
    }
    if (tickets.isEmpty) return;
    // Số thứ tự ly theo cả lần in (Ly 2/5) — pha chế / giao dễ đếm đủ ly của đơn. Ly bán lẻ số lẻ (0,5) giữ SL.
    if (tickets.length > 1) {
      for (var i = 0; i < tickets.length; i++) {
        final t = tickets[i];
        final q = (t.qtyLabel ?? '1').trim();
        if (q != '1' && !q.contains('/')) continue;
        tickets[i] = t.withQty('${i + 1}/${tickets.length}');
      }
    }
    final ready = await hasReadyCupLabelPrinter();
    if (mounted && ready != _hasReadyLabelPrinter) {
      setState(() => _hasReadyLabelPrinter = ready);
    }
    if (!ready) {
      if (showFeedback) {
        NotificationOverlayManager().showWarning(
          title: 'Chưa có máy in tem',
          message: tr(
            'Kết nối máy tem trong cửa hàng rồi in. Không tạo phiếu chờ khi chưa có máy.',
          ),
        );
      }
      return;
    }
    final remaining = await printCupLabelsRemaining(
      tickets: tickets,
      showFeedback: showFeedback,
      onCloudHang: _cupCloudHang(
        tableLabel: table.isEmpty ? null : table,
        orderNo: orderNo.isEmpty ? null : orderNo,
      ),
    );
    if (remaining.isNotEmpty) {
      // Chỉ tem CHƯA in vào hàng chờ; dòng giỏ coi như đã xử lý tem (phần còn lại nằm trong hàng chờ)
      // — tránh bấm «Tem ly» in lại cả các tem đã ra.
      _enqueueFailedCupPrint(
        PendingCupLabelPrintJob(
          id: 'cup_${DateTime.now().millisecondsSinceEpoch}',
          tickets: remaining,
          tableLabel: table.isEmpty ? null : table,
          orderNo: orderNo.isEmpty ? null : orderNo,
          errorMessage: remaining.length < tickets.length
              ? 'Còn ${remaining.length}/${tickets.length} tem ly chưa in'
              : 'In tem ly thất bại',
        ),
      );
      _markCupLabelsPrinted(lines, ownerTab, ownerOrderId);
      if (mounted) setState(() {});
      return;
    }
    _markCupLabelsPrinted(lines, ownerTab, ownerOrderId);
    if (mounted) {
      setState(() {
        // Xóa phiếu tem treo CÙNG MÃ ĐƠN — tránh in lại chồng sau khi đã OK. Không xóa theo bàn: mọi
        // đơn mang đi cùng nhãn «Bàn», tem lỗi của đơn khác bị xóa mất.
        _failedCupPrints.removeWhere((j) => cupPendingClearedByPrint(
              pendingOrderNo: j.orderNo,
              printedOrderNo: orderNo,
            ));
      });
      unawaited(_persistPendingPrintQueue());
    }
    if (showFeedback) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã in tem ly',
        message: '${tickets.length} tem',
      );
    }
  }

  static String _cupSig(_SellCartLine l) => cupLineSignature(
        productId: l.product.id,
        variantId: l.variantId,
        unitLabel: l.unitLabel,
      );

  /// Ghi số tem đã in cho các dòng vừa in. Giỏ có thể đã được dựng lại trong lúc in (đồng bộ / tải lại đơn sau báo
  /// bếp — in chậm khi vừa đổi máy in của món): dòng cũ không còn trong giỏ → chuyển số tem sang dòng mới cùng
  /// khóa và vẫn lưu theo đơn lúc gửi. Trước đây số tem ghi lên dòng cũ rồi mất, lần báo sau in lại tem cũ.
  void _markCupLabelsPrinted(List<_SellCartLine> lines, _SellInvoiceTab? tab, String? orderIdAtSend) {
    for (final l in lines) {
      l.cupLabelPrintedQty = l.qty;
    }
    if (tab == null || !_tabs.contains(tab)) return;
    final atSend = (orderIdAtSend ?? '').trim();
    final now = (tab.draftOrderId ?? '').trim();
    // Tab đã chuyển sang đơn khác (bàn khác) trong lúc in → không mang số tem sang giỏ đó.
    final sameOrder = atSend.isEmpty || atSend.toLowerCase() == now.toLowerCase();
    final staleTotals = aggregateCupPrinted([
      for (final l in lines)
        if (!sameOrder || !tab.cart.contains(l)) (sig: _cupSig(l), printed: l.cupLabelPrintedQty),
    ]);
    if (sameOrder && staleTotals.isNotEmpty) {
      final cur = tab.cart;
      final next = carryCupPrinted(
        current: [for (final c in cur) (sig: _cupSig(c), qty: c.qty, printed: c.cupLabelPrintedQty)],
        printedTotals: staleTotals,
      );
      for (var i = 0; i < cur.length; i++) {
        cur[i].cupLabelPrintedQty = next[i];
      }
    }
    final orderId = sameOrder && now.isNotEmpty ? now : atSend;
    if (orderId.isEmpty) return;
    if (sameOrder) {
      // Giỏ hiện tại là nguồn đúng (SL giảm thì số tem giảm theo) — như trước.
      unawaited(PosCupLabelPrintedStore.save(
        orderId,
        aggregateCupPrinted([
          for (final l in tab.cart) (sig: _cupSig(l), printed: l.cupLabelPrintedQty),
        ]),
      ));
      return;
    }
    unawaited(() async {
      // Giỏ đã sang đơn khác: gộp vào số đã lưu của đơn lúc gửi (lấy số lớn hơn).
      final totals = Map<String, double>.from(await PosCupLabelPrintedStore.load(orderId));
      staleTotals.forEach((k, v) {
        if (v > (totals[k] ?? 0)) totals[k] = v;
      });
      await PosCupLabelPrintedStore.save(orderId, totals);
    }());
  }

  bool _ensureResourceIfRequired({bool notify = true}) {
    if (_industrySettings?.requireResourceOnSale != true) return true;
    final hasResource = (_tab.serviceResourceId ?? '').isNotEmpty;
    if (hasResource) return true;
    if (notify) {
      NotificationOverlayManager().showError(
        title: 'Chưa chọn bàn/phòng',
        message: tr('Hồ sơ ngành yêu cầu chọn bàn/phòng trước khi giữ đơn hoặc thanh toán'),
      );
    }
    return false;
  }

  void _refreshTimedLineQtys() {
    _checkPackageTimers();
    final tab = _tab;
    final dueBefore = (_grandTotal - tab.reservationDepositApplied).clamp(0.0, double.infinity) +
        _oldDebtToCollect;
    final paidBefore = _effectivePaidAmount;
    if (_refreshTimedLineQtysFor(tab) && mounted) {
      // Thu ngân đã gõ «Tiền khách trả» khác số cần trả (khách đưa 500k) → nhịp giờ 5 giây chỉ tính lại tổng, giữ số
      // đã gõ. Trước đây mỗi lần SL giờ đổi là ô tiền bị đặt lại = tổng, mất số khách đưa / tiền thối sai.
      final typedByUser = (tab.paymentsManuallyEdited || tab.paidManuallyEdited) &&
          (paidBefore - dueBefore).abs() > 0.5;
      setState(() {
        if (typedByUser) {
          _recalcTotals();
        } else {
          _syncPaidAmount();
        }
      });
      // Màn thanh toán mobile (C20) là route riêng — không vẽ lại theo setState của màn bán.
      _refreshMobilePay();
    }
    _ensureTimedBillingTimer();
  }

  String? _hotelPolicySrc;
  bool? _hotelPolicyIsHotel;
  PosHotelStayPolicy? _hotelPolicyCache;

  /// Chính sách đêm khách sạn — chỉ parse lại khi thiết lập ngành đổi (trước đây parse JSON từng dòng mỗi 5 giây).
  /// Ngành khác khách sạn (chưa lưu quy tắc nhận / trả phòng) tính theo khối 24 giờ như máy chủ.
  PosHotelStayPolicy get _hotelStayPolicy {
    final src = _industrySettings?.extraJson;
    final isHotel = _industrySettings?.sellProfile == PosSellProfile.hotel;
    if (_hotelPolicyCache == null || src != _hotelPolicySrc || isHotel != _hotelPolicyIsHotel) {
      _hotelPolicySrc = src;
      _hotelPolicyIsHotel = isHotel;
      _hotelPolicyCache = PosHotelStayPolicy.forStore(isHotel, src);
    }
    return _hotelPolicyCache!;
  }

  /// Cập nhật SL / phụ thu giờ các dòng tính giờ của [tab]; true nếu có đổi.
  bool _refreshTimedLineQtysFor(_SellInvoiceTab tab) {
    final hourly = _industrySettings?.enableHourlyBilling == true;
    final tabStarted = tab.serviceStartedAt;
    var changed = false;
    final hotel = _hotelStayPolicy;
    for (final line in tab.cart) {
      if (!line.product.isTimedService) continue;
      // Dòng có giờ riêng (quá giờ gói) luôn tính; dòng theo giờ mở bàn cần bật tính giờ.
      final started = line.timerStartedAt ?? (hourly ? tabStarted : null);
      if (started == null) continue;
      final mode = PosServiceBillingMode.parse(line.product.serviceBillingMode);
      final elapsed = _timedLineElapsed(tab, line, started);
      final billable = PosServiceBillingCalc.billableMinutes(
        elapsed: elapsed,
        mode: mode,
        minBillMinutes: line.product.minBillMinutes,
        billRoundMinutes: line.product.billRoundMinutes,
        graceMinutes: line.product.graceMinutes,
        roundAfterMinutes: line.product.roundAfterMinutes,
      );
      // Khách sạn: tính theo đêm (giờ nhận / trả phòng) — khớp máy chủ.
      final qty = mode == PosServiceBillingMode.perDay && hotel.nightMode
          ? hotel.nights(started, line.timerEndedAt ?? DateTime.now().toUtc())
          : PosServiceBillingCalc.extraQty(
              mode: mode,
              billableMinutes: billable,
              openingMinutes: line.product.openingMinutes,
              billRoundMinutes: line.product.billRoundMinutes,
              fallbackQty: line.qty,
            );
      if ((line.qty - qty).abs() > 0.0001) {
        line.qty = qty;
        changed = true;
      }
      final surcharge = mode == PosServiceBillingMode.perDay
          ? 0.0
          : PosServiceBillingCalc.timeSurchargeAmount(
              mode: mode,
              startedAt: started,
              billableMinutes: billable,
              unitPrice: line.unitPrice,
              openingMinutes: line.product.openingMinutes,
              billRoundMinutes: line.product.billRoundMinutes,
              graceMinutes: line.product.graceMinutes,
              rulesJson: line.product.timeSurchargesJson,
            );
      if ((line.timeSurcharge - surcharge).abs() > 0.5) {
        line.timeSurcharge = surcharge;
        changed = true;
      }
    }
    return changed;
  }

  // ─── Gói giờ đếm ngược ─────────────────────────────────────────────

  PosPackageTimerCalc _packageCalc(_SellCartLine line, [_SellInvoiceTab? onTab]) {
    final tab = onTab ?? _tab;
    return PosPackageTimerCalc(
      startedAt: line.timerStartedAt,
      // Như máy chủ (TimePackageMinutes × max(1, SL)): gói 60 phút × 1,5 = 90 phút, không làm tròn lên 2 gói.
      totalMinutes: (line.product.timePackageMinutes * (line.qty < 1 ? 1 : line.qty)).round(),
      pauseMinutes: tab.isTableBound ? tab.accumulatedPauseMinutes : 0,
      alertBeforeMinutes: line.product.timeAlertBeforeMinutes,
    );
  }

  void _startPackageTimer(_SellCartLine line) {
    setState(() {
      line.timerStartedAt = DateTime.now().toUtc();
      line.timerAlertedSoon = false;
      line.timerAlertedEnd = false;
      line.timerEndNotified = false;
    });
    _scheduleDraftAutosave();
    _ensureTimedBillingTimer();
    NotificationOverlayManager().showSuccess(
      title: 'Đã bắt đầu tính giờ',
      message: tr('${line.product.name} · ${_packageCalc(line).totalMinutes} phút'),
    );
  }

  /// Dòng quá giờ của gói [pkg]: dịch vụ quá giờ, bắt đầu đúng lúc hết gói.
  _SellCartLine? _overtimeLineOf(_SellCartLine pkg, [_SellInvoiceTab? onTab]) {
    final tab = onTab ?? _tab;
    final otId = pkg.product.overtimeProductId;
    final ends = _packageCalc(pkg, tab).endsAt;
    if (otId == null || ends == null) return null;
    for (final l in tab.cart) {
      if (l.product.id == otId && l.timerStartedAt != null &&
          l.timerStartedAt!.difference(ends).inSeconds.abs() <= 90) {
        return l;
      }
    }
    return null;
  }

  String _timerPlaceOf(_SellInvoiceTab tab) => (tab.serviceResourceName ?? '').isNotEmpty
      ? '${tab.serviceResourceName}'
      : tr('HĐ ${tab.id}');

  /// Chạy mỗi 5 giây: báo sắp hết / hết giờ (1 lần) và tự thêm dòng quá giờ — trên MỌI hóa đơn đang mở. Trước đây
  /// chỉ xét tab đang chọn: phòng ở tab nền không bao giờ báo «Sắp hết giờ / HẾT GIỜ», quay lại mới thêm dòng quá giờ.
  void _checkPackageTimers() {
    for (final tab in List<_SellInvoiceTab>.from(_tabs)) {
      if (tab.sessionIsPaused) continue;
      final place = _timerPlaceOf(tab);
      final active = identical(tab, _tab);
      for (final line in List<_SellCartLine>.from(tab.cart)) {
        if (line.product.timePackageMinutes <= 0 || line.timerStartedAt == null) continue;
        final calc = _packageCalc(line, tab);
        final stage = calc.stage();
        if (stage == PosPackageTimerStage.soon && !line.timerAlertedSoon) {
          line.timerAlertedSoon = true;
          NotificationSound().play();
          NotificationOverlayManager().showWarning(
            title: 'Sắp hết giờ',
            message: tr('$place · ${line.product.name}: còn ${PosPackageTimerCalc.fmt(calc.remaining()!)}'),
          );
        }
        if (stage == PosPackageTimerStage.over && !line.timerAlertedEnd) {
          line.timerAlertedSoon = true;
          final existing = _overtimeLineOf(line, tab);
          // Mở lại đơn đã có dòng quá giờ → không báo / thêm lại.
          if (existing != null) {
            line.timerAlertedEnd = true;
            continue;
          }
          if (!line.timerEndNotified) {
            line.timerEndNotified = true;
            NotificationSound().play();
            NotificationOverlayManager().showError(
              title: 'HẾT GIỜ',
              message: tr('$place · ${line.product.name} đã hết '
                  '${calc.totalMinutes} phút${line.product.overtimeProductId != null ? ' — bắt đầu tính quá giờ' : ''}'),
            );
          }
          // Dòng quá giờ thêm qua _addPick (chỉ thêm vào tab đang mở) → tab nền để timerAlertedEnd = false,
          // chọn lại tab là thêm (dòng quá giờ vẫn tính từ đúng lúc hết gói nên không mất phút).
          if (line.product.overtimeProductId != null && !active) continue;
          line.timerAlertedEnd = true;
          if (line.product.overtimeProductId != null) {
            unawaited(_addOvertimeLine(line, calc.endsAt!));
          }
        }
      }
    }
  }

  Future<void> _addOvertimeLine(_SellCartLine pkg, DateTime endsAt) async {
    final id = pkg.product.overtimeProductId!;
    final res = await _api.getPosProduct(id);
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
    final ot = PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map));
    if (_overtimeLineOf(pkg) != null) return;
    // Chỉ gắn đồng hồ vào dòng VỪA thêm, trên đúng hóa đơn của gói giờ. Trước đây lấy dòng cuối cùng cùng mã (hoặc
    // dòng cuối giỏ): _addPick từ chối (đã có dịch vụ tính giờ cùng mã / đang thanh toán) → đặt lại giờ bắt đầu của
    // dòng quá giờ của gói khác (mất phút đã tính); đổi hóa đơn lúc đang tải → gắn đồng hồ vào món của bàn khác.
    final tab = _tab;
    if (!tab.cart.contains(pkg)) {
      pkg.timerAlertedEnd = false; // đã đổi hóa đơn — quay lại sẽ thêm dòng quá giờ
      return;
    }
    final before = tab.cart.toSet();
    await _addPick(PosPurchaseLookupPick(product: ot), mergeIfSame: false, autosave: false, notifyTabSwitch: false);
    if (!mounted) return;
    final fresh = tab.cart.where((l) => l.product.id == ot.id && !before.contains(l)).toList();
    if (fresh.isEmpty) {
      // _addPick bỏ lượt vì đổi hóa đơn giữa chừng → quay lại tab của gói thì thêm lại.
      if (!identical(_tab, tab)) pkg.timerAlertedEnd = false;
      return;
    }
    // Dòng đã vào đúng giỏ của gói (kể cả khi vừa đổi HĐ sau đó) → vẫn gắn giờ bắt đầu = lúc hết gói.
    final added = fresh.last;
    setState(() {
      added.timerStartedAt = endsAt.toUtc();
      added.timerAlertedEnd = true;
      added.lineNote = tr('Quá giờ ${pkg.product.name}');
      added.noteCtrl.text = added.lineNote!;
    });
    if (identical(_tab, tab)) {
      _refreshTimedLineQtys();
    } else {
      _refreshTimedLineQtysFor(tab);
    }
    _scheduleDraftAutosave(forTab: tab);
  }

  /// Đồng hồ trên dòng giỏ: gói giờ (đếm ngược) hoặc dòng quá giờ (đang tính từ …).
  Widget? _lineTimerWidget(_SellCartLine line, {bool compact = false}) {
    if (line.product.timePackageMinutes > 0) {
      return PosPackageTimerChip(
        calc: _packageCalc(line),
        paused: _tab.sessionIsPaused,
        compact: compact,
        onStart: _tab.draftReadOnly ? null : () => _startPackageTimer(line),
      );
    }
    if (line.product.isTimedService) return _timedLineControls(line);
    return null;
  }

  // ─── Đếm giờ riêng từng dòng dịch vụ ─────────────────────────────

  /// Phút đã dùng của dòng tính giờ: trừ tạm dừng cả bàn + tạm dừng riêng dòng; dừng ở giờ kết thúc dòng.
  int _timedLineElapsed(_SellInvoiceTab tab, _SellCartLine line, DateTime start, {bool complete = false}) {
    final end = line.timerEndedAt ?? (complete ? DateTime.now().toUtc() : null);
    DateTime? pauseFrom = tab.sessionIsPaused ? tab.sessionPausedAt : null;
    final lp = line.timerPausedAt;
    if (lp != null && (pauseFrom == null || lp.isBefore(pauseFrom))) pauseFrom = lp;
    return PosServiceBillingCalc.elapsedMinutes(
      start,
      end,
      accumulatedPauseMinutes: _sessionPauseForLine(tab, start, end) + line.timerPauseMinutes,
      pausedAt: pauseFrom,
    );
  }

  /// Phút dừng cả bàn tính cho dòng bắt đầu lúc [start]: chỉ phần dừng chồng lên dòng (như máy chủ). Trước đây trừ cả
  /// tổng: dòng quá giờ của gói (bắt đầu sau lần dừng) bị trừ lại lần nữa → màn bán 30.000đ, máy chủ 60.000đ.
  int _sessionPauseForLine(_SellInvoiceTab tab, DateTime start, DateTime? end) =>
      PosServiceBillingCalc.sessionPauseOverlapMinutes(tab.sessionPauseLog, tab.accumulatedPauseMinutes, start,
          (end ?? DateTime.now()).toUtc()) ??
      tab.accumulatedPauseMinutes;

  /// Thời gian đã dùng tới giây (chỉ để hiện đồng hồ; tiền vẫn tính theo phút như máy chủ).
  Duration _timedLineDuration(_SellInvoiceTab tab, _SellCartLine line, DateTime start) {
    final end = (line.timerEndedAt ?? DateTime.now()).toUtc();
    DateTime? pauseFrom = tab.sessionIsPaused ? tab.sessionPausedAt : null;
    final lp = line.timerPausedAt;
    if (lp != null && (pauseFrom == null || lp.isBefore(pauseFrom))) pauseFrom = lp;
    var d = end.difference(start.toUtc()) -
        Duration(minutes: _sessionPauseForLine(tab, start, end) + line.timerPauseMinutes);
    if (pauseFrom != null && pauseFrom.isBefore(start)) pauseFrom = start;
    if (pauseFrom != null && pauseFrom.isBefore(end)) d -= end.difference(pauseFrom.toUtc());
    return d.isNegative ? Duration.zero : d;
  }

  /// «1:05:09» / «05:09».
  static String _fmtTimedClock(Duration d) {
    String two(int v) => v.toString().padLeft(2, '0');
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final sec = d.inSeconds % 60;
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  DateTime? _timedLineStart(_SellCartLine line) =>
      line.timerStartedAt ??
      (_industrySettings?.enableHourlyBilling == true ? _tab.serviceStartedAt : null);

  void _applyLineTimer(_SellCartLine line, void Function(DateTime now) change) {
    final now = DateTime.now().toUtc();
    setState(() {
      // Ghim giờ bắt đầu (dòng đang theo giờ mở bàn) để thao tác riêng không ảnh hưởng dòng khác.
      line.timerStartedAt ??= _timedLineStart(line);
      change(now);
    });
    _refreshTimedLineQtys();
    _scheduleDraftAutosave();
    _ensureTimedBillingTimer();
  }

  int _minutesSince(DateTime from, DateTime now) {
    final d = now.difference(from).inSeconds;
    return d <= 0 ? 0 : d ~/ 60;
  }

  void _lineTimerStart(_SellCartLine line) => _applyLineTimer(line, (now) {
        line.timerStartedAt = now;
        line.timerEndedAt = null;
        line.timerPausedAt = null;
        line.timerPauseMinutes = 0;
      });

  void _lineTimerPause(_SellCartLine line) => _applyLineTimer(line, (now) {
        line.timerPausedAt ??= now;
      });

  void _lineTimerResume(_SellCartLine line) => _applyLineTimer(line, (now) {
        final p = line.timerPausedAt;
        if (p != null) line.timerPauseMinutes += _minutesSince(p, now);
        line.timerPausedAt = null;
      });

  void _lineTimerStop(_SellCartLine line) => _applyLineTimer(line, (now) {
        final p = line.timerPausedAt;
        if (p != null) line.timerPauseMinutes += _minutesSince(p, now);
        line.timerPausedAt = null;
        line.timerEndedAt = now;
      });

  /// Tính tiếp sau khi đã kết thúc: khoảng nghỉ không tính tiền.
  void _lineTimerReopen(_SellCartLine line) => _applyLineTimer(line, (now) {
        final e = line.timerEndedAt;
        if (e != null) line.timerPauseMinutes += _minutesSince(e, now);
        line.timerEndedAt = null;
      });

  Widget _timedLineControls(_SellCartLine line) {
    String hm(DateTime t) {
      final l = t.toLocal();
      return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
    }

    final start = _timedLineStart(line);
    final readOnly = _tab.draftReadOnly;
    Widget btn(IconData icon, String tip, Color c, VoidCallback onTap) => Tooltip(
          message: tr(tip),
          child: InkWell(
            onTap: readOnly ? null : onTap,
            borderRadius: BorderRadius.circular(6),
            // Cao ~34dp (trước ~20dp) — nút Dừng / Kết thúc dễ chạm trên máy POS.
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: c.withOpacity(0.10),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.withOpacity(0.35)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, size: 16, color: c),
                const SizedBox(width: 4),
                Text(tr(tip), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c)),
              ]),
            ),
          ),
        );
    const green = SboxColors.success;
    const amber = SboxColors.warning;
    const red = SboxColors.danger;
    const slate = SboxColors.slate600;

    if (start == null) {
      return Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text(tr('⏱ Chưa tính giờ'), style: const TextStyle(fontSize: 12, color: slate)),
        btn(Icons.play_arrow, 'Bắt đầu', green, () => _lineTimerStart(line)),
      ]);
    }
    final tab = _tab;
    final ended = line.timerEndedAt != null;
    final paused = !ended && (line.timerPausedAt != null || tab.sessionIsPaused);
    final overtime = (line.lineNote ?? '').startsWith(tr('Quá giờ'));
    final color = ended ? slate : paused ? amber : overtime ? red : green;
    // Giờ block: số phút tính tiền đã làm tròn lên theo block (vd dùng 51p → block 5p tính 55p).
    // Hiện cạnh đồng hồ giờ thật để khỏi tưởng đếm sai khi 2 số lệch nhau.
    String blockNote() {
      final mode = PosServiceBillingMode.parse(line.product.serviceBillingMode);
      final round = line.product.billRoundMinutes ?? 0;
      if (round <= 1 ||
          !(mode == PosServiceBillingMode.perHour ||
              mode == PosServiceBillingMode.perMinute ||
              mode == PosServiceBillingMode.perBlock)) {
        return '';
      }
      final billable = PosServiceBillingCalc.billableMinutes(
        elapsed: _timedLineElapsed(tab, line, start, complete: true),
        mode: mode,
        minBillMinutes: line.product.minBillMinutes,
        billRoundMinutes: line.product.billRoundMinutes,
        graceMinutes: line.product.graceMinutes,
        roundAfterMinutes: line.product.roundAfterMinutes,
      );
      return billable > 0 ? ' · Giờ block ${posFmtTimedMinutes(billable)} (block ${round}p)' : '';
    }

    // Đồng hồ tự vẽ lại mỗi giây — trước chỉ vẽ lại khi SL đổi (block 15p → đứng 15 phút).
    String label() {
      final dur = _fmtTimedClock(_timedLineDuration(tab, line, start));
      return ended
          ? '⏹ ${hm(start)}–${hm(line.timerEndedAt!)} · $dur${blockNote()}'
          : paused
              ? '⏸ Tạm dừng · $dur${blockNote()}'
              : '⏱ ${overtime ? 'Quá giờ từ' : 'Từ'} ${hm(start)} · $dur${blockNote()}';
    }

    return Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
      PosTickingText(
        running: !ended && !paused,
        text: () => tr(label()),
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color),
      ),
      if (ended)
        btn(Icons.replay, 'Tính tiếp', green, () => _lineTimerReopen(line))
      else ...[
        if (line.timerPausedAt != null)
          btn(Icons.play_arrow, 'Tiếp', green, () => _lineTimerResume(line))
        else if (!_tab.sessionIsPaused)
          btn(Icons.pause, 'Dừng', amber, () => _lineTimerPause(line)),
        btn(Icons.stop, 'Kết thúc', red, () => _lineTimerStop(line)),
      ],
    ]);
  }

  Timer? _timedBillingTimer;

  void _ensureTimedBillingTimer() {
    // Xét mọi hóa đơn đang mở: trước chỉ xét tab hiện tại → sang tab không có giờ là tắt bộ đếm,
    // quay lại tab phòng hát thì tiền đứng tới khi có thao tác khác.
    bool tabNeeds(_SellInvoiceTab t) =>
        !t.sessionIsPaused &&
        (t.cart.any((l) => l.timerStartedAt != null && l.timerEndedAt == null) ||
            (_industrySettings?.enableHourlyBilling == true &&
                t.serviceStartedAt != null &&
                t.cart.any((l) => l.product.isTimedService)));
    final need = _tabs.any(tabNeeds);
    if (!need) {
      _timedBillingTimer?.cancel();
      _timedBillingTimer = null;
      return;
    }
    _timedBillingTimer ??= Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted) return;
      _refreshTimedLineQtys();
    });
  }

  /// Tra lại khách đã mua gì, giá bao nhiêu (theo đơn / theo mặt hàng); bấm «Thêm vào đơn» để bán lại món đó.
  Future<void> _openPurchaseHistory(PosCustomer c) async {
    await showPosCustomerPurchaseHistory(
      context,
      customerId: c.id,
      customerName: c.name,
      phone: c.phone,
      onAddProduct: (productId) async {
        final res = await _api.getPosProduct(productId);
        if (!mounted || res['isSuccess'] != true || res['data'] is! Map) {
          NotificationOverlayManager().showError(title: 'Không thêm được', message: tr('Hàng không còn trong danh mục'));
          return;
        }
        final p = PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map));
        await _addPick(PosPurchaseLookupPick(product: p), mergeIfSame: true);
      },
    );
  }

  void _onGymScan(Map<String, dynamic> event) {
    final g = event['gym'];
    if (!mounted || g is! Map || g['status'] == 'Ok' || g['action'] != 'in') return;
    if (_industrySettings?.enableSessionPacks != true) return;
    // Màn check-in đang mở đã tự báo — không báo hai lần.
    if (PosGymCheckInScreen.openCount > 0) return;
    SystemSound.play(SystemSoundType.alert);
    final name = '${g['customerName'] ?? ''}';
    final reason = switch ('${g['status']}') {
      'Expired' => 'Thẻ / gói đã hết hạn',
      'OutOfSessions' => 'Gói đã hết buổi',
      'Frozen' => 'Thẻ đang bảo lưu',
      'OutOfHours' => 'Ngoài khung giờ tập',
      _ => 'Khách chưa có thẻ / gói tập',
    };
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: SboxColors.danger, size: 40),
        title: Text(tr('$name — $reason')),
        content: Text(tr('Hội viên vừa quét ở ${g['deviceName'] ?? 'máy'}'
            '${g['doorOpened'] == true ? '' : ': cửa KHÔNG mở'}.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
          FilledButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_selectCustomerById('${g['customerId']}'));
            },
            icon: const Icon(Icons.shopping_cart_outlined, size: 18),
            label: Text(tr('Bán / gia hạn gói')),
          ),
        ],
      ),
    );
  }

  /// Chọn khách cho hóa đơn đang mở (bán / gia hạn thẻ tập từ cảnh báo check-in).
  Future<void> _selectCustomerById(String id) async {
    final res = await _api.getPosCustomerById(id);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      _selectCustomer(PosCustomer.fromJson(Map<String, dynamic>.from(res['data'] as Map)));
    } else {
      NotificationOverlayManager().showError(
          title: 'Không tải được khách', message: res['message']?.toString() ?? '');
    }
  }

  /// Hội viên đã check-in (máy / quầy) và đã trừ buổi hôm nay → hỏi trước khi trừ thêm ở quầy.
  Future<bool> _confirmRedeemAfterGymCheckIn(PosCustomer customer) async {
    final now = DateTime.now();
    final res = await _api.getGymVisits(from: now, to: now, customerId: customer.id);
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return true;
    final items = ((res['data'] as Map)['items'] as List? ?? const []).whereType<Map>();
    final deducted = items.where((v) => v['sessionDeducted'] == true).firstOrNull;
    if (deducted == null) return true;
    final at = parseApiUtcDateTime(deducted['checkInAt']);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hôm nay ${customer.name} đã check-in')),
        content: Text(tr('Đã trừ 1 buổi «${deducted['packageName'] ?? ''}»'
            '${at == null ? '' : ' lúc ${DateFormat('HH:mm').format(at)}'} khi quét máy / check-in. '
            'Chỉ trừ thêm nếu là buổi khác (PT, dịch vụ…).')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không trừ'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Vẫn trừ buổi'))),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _openSessionRedeem() async {
    final customer = _tab.customer;
    if (customer == null) {
      NotificationOverlayManager().showError(
        title: 'Thiếu khách hàng',
        message: tr('Chọn khách để trừ buổi trong gói'),
      );
      return;
    }
    if (!await _confirmRedeemAfterGymCheckIn(customer) || !mounted) return;
    final redeemed = await showPosSessionRedeemSheet(
      context,
      customerId: customer.id,
      customerName: customer.name,
      saleOrderId: _tab.draftOrderId,
      sellers: _sellSellers,
      requireStaff: _industrySettings?.requireStaffOnService == true,
      enableRedeem: _industrySettings?.enableSessionPacks == true,
      initialTab: 0,
    );
    if (!mounted || redeemed != true) return;
    NotificationOverlayManager().showSuccess(
      title: 'Đã trừ buổi',
      message: tr('Gói buổi của ${customer.name} đã cập nhật'),
    );
  }

  /// Đơn không gắn bàn mà máy này đã lưu lên máy chủ trong phiên này (bán mang về dở rồi về sơ đồ / vào bàn
  /// khác). «Mang về» được mở lại các đơn này; đơn nháp khác của ô HĐ thì không.
  /// Tĩnh: sống qua lần rời màn bán (Menu → Trang chủ → Bán hàng) trong cùng phiên app.
  static final Set<String> _ownTakeawayDraftIds = {};

  PosTakeawaySlotPick _pickTakeawaySlot({bool refreshed = false}) => pickPosTakeawaySlot(
        slots: [
          for (final t in _tabs)
            PosTakeawaySlotState(
              tableBound: t.isTableBound,
              localDirty: t.localDirty,
              readOnly: t.draftReadOnly,
              cartLines: t.cart.length,
              serverLineCount: t.serverLineCount,
              draftOrderId: t.draftOrderId,
            ),
        ],
        active: _activeTab,
        ownDraftIds: _ownTakeawayDraftIds,
        refreshed: refreshed,
      );

  /// «Mang về» trên điện thoại (sơ đồ bàn là màn chính): chế độ này ẩn thanh HĐ (_showRetailInvoiceTabs) nên thu ngân
  /// không thấy mình đang ở ô HĐ nào. Ô HĐ dùng chung cả cửa hàng; mở app / trả bàn xong, vòng đồng bộ tự nạp đơn
  /// của ô vào tab (_syncHeldDraftTabs: tab chưa có draftOrderId → nhận đơn của ô). Ô đang giữ một đơn nháp cũ
  /// (vd đơn giao hàng bỏ dở nhiều tuần trước) → trước đây giỏ «Mang về» hiện sẵn món của đơn đó, thanh toán hoàn tất
  /// chính đơn cũ (ngày tạo, tên khách, ghi chú, mã vận đơn cũ). Chuyển sang HĐ trống, không có thì tạo HĐ mới;
  /// đơn mang về máy này đang bán dở thì giữ nguyên.
  Future<void> _openTakeawayOnFreeSlot() async {
    if (!mounted || _floorMapVisible) return;
    var pick = _pickTakeawaySlot();
    if (pick.action == PosTakeawaySlotAction.refresh) {
      // Vừa bỏ bàn (tab đã reset): chưa biết ô HĐ này đang có đơn gì trên máy chủ → lấy lại danh sách ô.
      final tab = _tab;
      await _ensureDeviceReady();
      if (!mounted) return;
      final res = await _api.getPosInvoiceSlots(
        count: 3,
        deviceId: _posDeviceId,
        deviceName: _posDeviceName,
      );
      if (!mounted || _floorMapVisible || !identical(tab, _tab) || tab.localDirty || tab.cart.isNotEmpty) {
        return;
      }
      // Mất mạng: giữ giỏ trống đang hiện (bán offline như cũ).
      if (res['isSuccess'] != true || res['data'] is! Map) return;
      await _applyInvoiceSlotsPayload(res['data'] as Map, hydrateAll: false);
      if (!mounted || _floorMapVisible) return;
      pick = _pickTakeawaySlot(refreshed: true);
    }
    switch (pick.action) {
      case PosTakeawaySlotAction.keep:
      case PosTakeawaySlotAction.refresh:
        return;
      case PosTakeawaySlotAction.select:
        _selectTab(pick.index);
        return;
      case PosTakeawaySlotAction.create:
        await _newTabAsync(parkCurrentIfNeeded: false);
        return;
    }
  }

  void _newTab() {
    // Đồng bộ máy khác: luôn lưu Draft trước khi mở tab mới.
    // (Giữ đơn gọi _newTab(parkCurrentIfNeeded: false) sau khi đã lưu.)
    _newTabAsync();
  }

  Future<void> _newTabAsync({bool parkCurrentIfNeeded = true}) async {
    if (_slotOpBusy) return;
    if (_blockWhileCheckingOut()) return;
    setState(() => _slotOpBusy = true);
    try {
      // Lưu HĐ đang mở song song với tạo slot (2 draft khác nhau) — trước đây chờ lần lượt
      // 3–4 lượt mạng nên bấm «+» thấy đơ.
      final park = parkCurrentIfNeeded &&
              !_checkingOut &&
              !_parking &&
              (_tab.cart.isNotEmpty || _tab.localDirty) &&
              !_tab.draftReadOnly
          ? _persistDraftAutosave(forTab: _tab)
          : Future<Object?>.value();

      await _ensureDeviceReady();
      final res = await _api.addPosInvoiceSlot(
        deviceId: _posDeviceId,
        deviceName: _posDeviceName,
      );
      await park;
      if (!mounted) return;
      if (res['isSuccess'] != true || res['data'] is! Map) {
        NotificationOverlayManager().showError(
          title: 'Không thêm được hóa đơn',
          message: res['message']?.toString() ?? 'Thử lại',
        );
        return;
      }
      final data = res['data'] as Map;
      final added = data['addedSlot'] is num ? (data['addedSlot'] as num).toInt() : null;
      if (added != null) {
        _recentlyClosedSlots.remove(added);
        _recentlyClosedDraftIds.remove(added);
      }
      // HĐ mới trống: không cần kéo lại cả loạt HĐ khác trước khi hiện.
      await _applyInvoiceSlotsPayload(data, selectSlot: added, hydrateAll: false);
      if (!mounted) return;
      setState(() {
        _customerSuggestions = [];
        _syncPaidAmount();
      });
      unawaited(_onSelectedTabActivated());
    } finally {
      if (mounted) setState(() => _slotOpBusy = false);
    }
  }

  /// Áp danh sách slot từ server vào tab UI.
  Future<void> _applyInvoiceSlotsPayload(
    Map data, {
    int? selectSlot,
    bool hydrateAll = true,
  }) async {
    final rawItems = (data['items'] as List?) ?? [];
    if (rawItems.isEmpty) return;
    final cutoff = DateTime.now().subtract(const Duration(seconds: 20));
    _recentlyClosedSlots.removeWhere((_, t) => t.isBefore(cutoff));
    _recentlyClosedDraftIds.removeWhere((k, _) => !_recentlyClosedSlots.containsKey(k));
    final built = <_SellInvoiceTab>[];
    final existingBySlot = {for (final t in _tabs) t.id: t};

    for (final raw in rawItems) {
      if (raw is! Map) continue;
      final m = Map<String, dynamic>.from(raw);
      final slot = (m['invoiceSlot'] is num)
          ? (m['invoiceSlot'] as num).toInt()
          : int.tryParse('${m['invoiceSlot']}') ?? 0;
      if (slot < 1) continue;
      // Bỏ slot vừa đóng — tránh GET/sync stale hiện lại HĐ đã xóa.
      if (_isClosedSlotDraft(slot, m['id']?.toString())) continue;
      final prev = existingBySlot[slot];
      final tab = prev ?? _SellInvoiceTab(id: slot);
      if (prev == null) {
        tab.vatRate = _storeSettings.defaultVatRate;
        tab.paymentLines
            .add(_SellPaymentLine(sourceKey: _PosPaymentSource.cashKey));
        tab.sellerEmployeeId = _defaultSellerEmployeeId;
        tab.applyFeeDefaults(_storeSettings);
      }
      final newDraftId = m['id']?.toString();
      final draftIdChanged = prev != null &&
          newDraftId != null &&
          newDraftId.isNotEmpty &&
          prev.draftOrderId != null &&
          prev.draftOrderId != newDraftId;
      // Đơn bàn / đang sửa local: giữ nguyên — không đổi sang TMP slot trống.
      if (draftIdChanged && (prev.isTableBound || prev.localDirty)) {
        built.add(prev);
        continue;
      }
      // Máy khác đã thanh toán → draft id mới: bỏ dirty + xóa giỏ cũ để hydrate lại.
      if (draftIdChanged) {
        tab.localDirty = false;
        tab.lockVersion = 0;
        for (final line in List<_SellCartLine>.from(tab.cart)) {
          line.dispose();
        }
        tab.cart.clear();
        tab.serverLineCount = 0;
        tab.serverTotal = 0;
        tab.draftReadOnly = false;
        tab.lockedByLabel = null;
      }
      tab.draftOrderId = newDraftId;
      // Không đẩy lockVersion lên bằng meta khi chưa hydrate — nếu không máy khác
      // sẽ bỏ qua pull (ver đã khớp nhưng qty/note vẫn cũ).
      if (!tab.localDirty && tab.cart.isEmpty) {
        tab.lockVersion = m['lockVersion'] is num
            ? (m['lockVersion'] as num).toInt()
            : int.tryParse('${m['lockVersion']}') ?? tab.lockVersion;
      }
      final lc = m['lineCount'] is num
          ? (m['lineCount'] as num).toInt()
          : int.tryParse('${m['lineCount']}') ?? 0;
      final total = m['total'] is num
          ? (m['total'] as num).toDouble()
          : double.tryParse('${m['total']}') ?? 0;
      if (!tab.localDirty) {
        tab.serverLineCount = lc;
        tab.serverTotal = total;
      }
      final locked = m['isLocked'] == true;
      final byMeFlag = m['isLockedByMe'] == true;
      // HĐ trống: không khóa — luôn cho bán. Đang sửa local: không lật readOnly.
      if (!tab.localDirty) {
        tab.draftReadOnly = _isEffectivelyLockedByOther(
          lineCount: lc,
          isLocked: locked,
          isLockedByMeFlag: byMeFlag,
          lockedByDeviceId: m['lockedByDeviceId']?.toString(),
        );
        tab.lockedByLabel = tab.draftReadOnly ? _lockHolderLabel(m) : null;
      }
      built.add(tab);
    }
    if (built.isEmpty) return;
    built.sort((a, b) => a.id.compareTo(b.id));

    // Dispose tabs removed from server.
    final keepIds = built.map((t) => t.id).toSet();
    for (final t in List<_SellInvoiceTab>.from(_tabs)) {
      if (!keepIds.contains(t.id)) t.dispose();
    }

    // Giữ đúng slot đang mở (không nhảy theo index khi danh sách đổi).
    final preferredSlot = selectSlot ??
        (_tabs.isNotEmpty
            ? _tabs[_activeTab.clamp(0, _tabs.length - 1)].id
            : null);
    var active = 0;
    if (preferredSlot != null) {
      final idx = built.indexWhere((t) => t.id == preferredSlot);
      if (idx >= 0) {
        active = idx;
      } else if (_activeTab < built.length) {
        active = _activeTab.clamp(0, built.length - 1);
      }
    } else if (_activeTab < built.length) {
      active = _activeTab;
    } else {
      active = built.length - 1;
    }

    setState(() {
      _tabs
        ..clear()
        ..addAll(built);
      _slotsBootstrapped = true;
      _activeTab = active.clamp(0, _tabs.length - 1);
      _nextTabSeq =
          built.map((t) => t.id).fold<int>(1, (a, b) => a > b ? a : b) + 1;
    });

    _rememberSlotIds();
    if (hydrateAll) {
      // Tab đang mở trước — các tab khác hydrate nền để không chặn UI.
      final activeIdx = _activeTab.clamp(0, _tabs.length - 1);
      if (_tabs.isNotEmpty) {
        final active = _tabs[activeIdx];
        if (!active.localDirty) {
          await _pullServerOrderIntoTab(active, quiet: true);
        }
      }
      unawaited(() async {
        for (var i = 0; i < _tabs.length; i++) {
          if (!mounted) return;
          if (i == activeIdx) continue;
          final tab = _tabs[i];
          if (tab.localDirty) continue;
          await _pullServerOrderIntoTab(tab, quiet: true);
        }
      }());
    }
    if (!mounted) return;
    _restartDraftLockHeartbeat();
  }

  Future<void> _ensureSlotEditable(_SellInvoiceTab tab) async {
    final orderId = tab.draftOrderId;
    if (orderId == null || orderId.isEmpty) return;
    if (!tab.draftReadOnly) {
      // thử renew/claim nhẹ
      final access = await _claimOrViewDraft(orderId);
      if (!mounted || access == null) return;
      setState(() {
        tab.draftReadOnly = access.readOnly;
        if (access.lock != null) _applyLockMetaFromMap(access.lock, tab: tab);
      });
      return;
    }
    await _ensureCanEditActiveDraft();
  }

  Future<void> _bootstrapInvoiceSlots() async {
    await _ensureDeviceReady();
    if (!mounted) return;
    final res = await _api.getPosInvoiceSlots(
      count: 3,
      pruneEmpty: true,
      deviceId: _posDeviceId,
      deviceName: _posDeviceName,
    );
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      setState(() => _slotsBootstrapped = true);
      return;
    }
    await _applyInvoiceSlotsPayload(res['data'] as Map, hydrateAll: true);
    await _restoreTabNames();

    // Ưu tiên hóa đơn trống để bán ngay
    final emptyIdx = _tabs.indexWhere(
        (t) => t.cart.isEmpty && t.serverLineCount == 0 && !t.draftReadOnly);
    // Chỉ tự chuyển sang hóa đơn trống khi người dùng chưa chọn hóa đơn / chưa quét hàng —
    // trước đây đang thao tác cũng bị nhảy tab.
    final userBusy = _userTouchedTabs || _tab.cart.isNotEmpty || _tab.localDirty;
    if (emptyIdx >= 0 && !userBusy) {
      _selectTab(emptyIdx);
    } else {
      unawaited(_onSelectedTabActivated());
    }
  }

  Future<void> _reloadInvoiceSlot(int slot) async {
    await _ensureDeviceReady();
    final res = await _api.getPosInvoiceSlots(
      count: 3,
      deviceId: _posDeviceId,
      deviceName: _posDeviceName,
    );
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
    await _applyInvoiceSlotsPayload(
      res['data'] as Map,
      selectSlot: slot,
      hydrateAll: false,
    );
    final idx = _tabs.indexWhere((t) => t.id == slot);
    if (idx >= 0) {
      await _pullServerOrderIntoTab(_tabs[idx], quiet: true);
    }
  }

  Future<void> _closeTab(int index) async {
    if (_blockWhileCheckingOut()) return;
    // Đóng liên tiếp (HĐ6 → HĐ5 → HĐ4) mỗi lần chạy riêng — không chặn bằng _slotOpBusy.
    if (index < 0 || index >= _tabs.length) return;
    if (_tabs.length <= 1) {
      NotificationOverlayManager().showWarning(
        title: 'Không đóng được',
        message: tr('Phải giữ ít nhất 1 hóa đơn'),
      );
      return;
    }

    final tab = _tabs[index];
    final hasItems = tab.cart.isNotEmpty || tab.serverLineCount > 0;
    if (hasItems) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Đóng hóa đơn')),
          content: Text(
            tr('${tab.label} đang có hàng.\n'
            'Xóa hết hàng và đóng hóa đơn này?'),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(tr('Huỷ'))),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: _kiotBlue),
              child: Text(tr('Đóng')),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    // Dialog xong, danh sách có thể đã đổi (đồng bộ máy khác) — tìm lại theo slot.
    index = _tabs.indexOf(tab);
    if (index < 0 || _tabs.length <= 1) return;

    // Không autosave trước khi xóa — tránh tạo lại draft / đua với DELETE. Chỉ bỏ lượt chờ của tab này: trước
    // đây hủy timer chung → món vừa thêm ở HĐ khác (chưa tới 0,7 giây) không bao giờ được lưu.
    _draftAutosavePending.remove(tab);
    final wasDirty = tab.localDirty;
    tab.localDirty = false;
    final closedSlot = tab.id;
    _recentlyClosedSlots[closedSlot] = DateTime.now();
    _recentlyClosedDraftIds[closedSlot] = tab.draftOrderId;

    // Bỏ khỏi thanh HĐ ngay — trước đây chờ DELETE xong mới mất, bấm X tưởng không ăn.
    final prevActive = _activeTab;
    final wasActive = index == _activeTab;
    setState(() {
      _tabs.removeAt(index);
      if (_activeTab >= _tabs.length) {
        _activeTab = _tabs.length - 1;
      } else if (_activeTab > index) {
        _activeTab--;
      }
      _customerSuggestions = [];
      _syncPaidAmount();
    });
    if (wasActive) {
      _refreshTimedLineQtys();
      unawaited(_onSelectedTabActivated());
    }

    try {
      await _ensureDeviceReady();
      final res = await _api.removePosInvoiceSlot(
        closedSlot,
        force: true, // luôn force: trống hoặc đã xác nhận xóa hàng
        deviceId: _posDeviceId,
        deviceName: _posDeviceName,
      );
      if (!mounted) return;
      if (res['isSuccess'] != true) {
        _recentlyClosedSlots.remove(closedSlot);
        _recentlyClosedDraftIds.remove(closedSlot);
        setState(() {
          tab.localDirty = wasDirty;
          _tabs.insert(index.clamp(0, _tabs.length), tab);
          _activeTab = prevActive.clamp(0, _tabs.length - 1);
          _syncPaidAmount();
        });
        NotificationOverlayManager().showError(
          title: 'Không đóng được hóa đơn',
          message: res['message']?.toString() ?? 'Thử lại',
        );
        return;
      }
      tab.dispose();
      if (res['data'] is Map) {
        await _applyInvoiceSlotsPayload(res['data'] as Map, hydrateAll: false);
      }
      _restartDraftLockHeartbeat();
    } catch (_) {
      // Mất mạng giữa chừng: lấy lại danh sách HĐ từ server cho khớp.
      if (mounted) unawaited(_bootstrapInvoiceSlots());
    }
  }

  String get _tabNamesKey => 'pos_sell_tab_names_${_storeId ?? ''}';

  /// Lưu tên tự đặt: ô HĐ → {tên, mã đơn nháp}. Ô HĐ cấp theo từng máy nên lưu trên máy là đủ.
  Future<void> _saveTabNames() async {
    final map = <String, dynamic>{
      for (final t in _tabs)
        if ((t.customName ?? '').trim().isNotEmpty)
          '${t.id}': {'n': t.customName!.trim(), 'd': t.draftOrderId},
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      if (map.isEmpty) {
        await prefs.remove(_tabNamesKey);
      } else {
        await prefs.setString(_tabNamesKey, jsonEncode(map));
      }
    } catch (_) {}
  }

  /// Mở lại app: chỉ trả tên cho ô còn đúng đơn nháp lúc đặt tên (đã thanh toán / đơn mới → bỏ).
  Future<void> _restoreTabNames() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_tabNamesKey);
      if (raw == null || raw.isEmpty || !mounted) return;
      final map = jsonDecode(raw);
      if (map is! Map) return;
      var changed = false;
      for (final t in _tabs) {
        final e = map['${t.id}'];
        if (e is! Map) continue;
        final name = e['n']?.toString().trim() ?? '';
        final draft = e['d']?.toString();
        if (name.isEmpty || (draft ?? '') != (t.draftOrderId ?? '')) continue;
        t.customName = name;
        changed = true;
      }
      if (changed && mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _renameTab(int index) async {
    if (index < 0 || index >= _tabs.length) return;
    final tab = _tabs[index];
    final ctrl = TextEditingController(text: tab.customName ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Đổi tên HĐ ${tab.id}')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 20,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: tr('VD: Anh Nam, Mang về, Bàn ngoài'),
            helperText: tr('Để trống = HĐ ${tab.id}. Tên mất khi hóa đơn thanh toán / đóng.'),
            helperMaxLines: 3,
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: Text(tr('Lưu'))),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return;
    setState(() => tab.customName = result.trim().isEmpty ? null : result.trim());
    unawaited(_saveTabNames());
  }

  /// Đang thanh toán: không đổi / đóng / mở hóa đơn, không thêm món. Các bước sau `await` của thanh toán dùng hóa
  /// đơn đang chọn — đổi sang HĐ khác giữa chừng thì giỏ HĐ khác bị xóa, còn HĐ vừa thu tiền vẫn giữ nguyên giỏ.
  bool _blockWhileCheckingOut() {
    if (!_checkingOut) return false;
    NotificationOverlayManager().showWarning(
      title: 'Đang thanh toán',
      message: tr('Chờ thanh toán xong rồi thao tác tiếp'),
    );
    return true;
  }

  void _selectTab(int index) {
    if (index < 0 || index >= _tabs.length) return;
    if (index == _activeTab) return;
    if (_blockWhileCheckingOut()) return;
    final prev = _tab;
    // Flush autosave tab cũ trước khi đổi — tránh mất hàng / mất lần xóa.
    if (prev.localDirty && !prev.draftReadOnly) {
      unawaited(_persistDraftAutosave(forTab: prev));
    } else if (!prev.draftReadOnly &&
        prev.cart.isEmpty &&
        prev.serverLineCount == 0 &&
        prev.draftOrderId != null) {
      // Rời HĐ trống → nhả chỗ ngồi để máy khác dùng được.
      unawaited(_unlockDraftQuietly(prev.draftOrderId));
    }
    setState(() {
      _activeTab = index;
      _customerSuggestions = [];
      _syncPaidAmount();
    });
    // Tab mới có phòng / bàn đang tính giờ → cập nhật SL + tiền ngay, không chờ nhịp 5 giây.
    _refreshTimedLineQtys();
    _restartDraftLockHeartbeat();
    unawaited(_onSelectedTabActivated());
  }

  Future<void> _onSelectedTabActivated() async {
    final tab = _tab;
    if (tab.draftOrderId == null) return;
    if (!tab.localDirty) {
      await _pullServerOrderIntoTab(tab, quiet: true);
    }
    if (!mounted) return;

    // HĐ slot trống: không chiếm chỗ. Đơn bàn / tách bill trống vẫn phải claim khóa để thêm món.
    if (tab.cart.isEmpty && tab.serverLineCount == 0 && !tab.isTableBound) {
      if (tab.draftReadOnly) {
        setState(() {
          tab.draftReadOnly = false;
          tab.lockedByLabel = null;
        });
      }
      return;
    }
    if (tab.draftReadOnly) return;

    await _ensureDeviceReady();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    final orderId = tab.draftOrderId;
    if (deviceId == null || deviceName == null || orderId == null) return;

    final lockRes = await _api.lockPosSaleDraft(
      orderId,
      deviceId: deviceId,
      deviceName: deviceName,
      force: false,
    );
    if (!mounted) return;
    if (lockRes['isSuccess'] == true && lockRes['data'] is Map<String, dynamic>) {
      setState(() {
        tab.draftReadOnly = false;
        _applyLockMetaFromMap(lockRes['data'] as Map<String, dynamic>, tab: tab);
      });
      return;
    }
    if (lockRes['statusCode'] == 409) {
      // HĐ tách / bàn trống: cướp khóa để thêm món hoặc xóa (không phải máy kia đang bán).
      if (tab.isTableBound && tab.cart.isEmpty && tab.serverLineCount == 0) {
        final forced = await _api.lockPosSaleDraft(
          orderId,
          deviceId: deviceId,
          deviceName: deviceName,
          force: true,
        );
        if (!mounted) return;
        if (forced['isSuccess'] == true) {
          setState(() {
            tab.draftReadOnly = false;
            tab.lockedByLabel = null;
            if (forced['data'] is Map<String, dynamic>) {
              _applyLockMetaFromMap(
                  forced['data'] as Map<String, dynamic>, tab: tab);
            }
            _ignoreReadOnlyUntil =
                DateTime.now().add(const Duration(seconds: 45));
          });
          return;
        }
      }
      setState(() {
        tab.draftReadOnly = true;
        tab.localDirty = false;
        tab.lockedByLabel = _lockHolderLabel(
          lockRes['data'] is Map<String, dynamic>
              ? lockRes['data'] as Map<String, dynamic>
              : null,
          fallbackMessage: lockRes['message']?.toString(),
        );
      });
    }
  }

  double get _subTotal =>
      _tab.cart.fold(0.0, (a, c) => a + c.lineGross);

  double get _lineDiscountTotal =>
      _tab.cart.fold(0.0, (a, c) => a + c.discountAmount);

  double get _manualLineDiscountTotal =>
      _tab.cart.fold(0.0, (a, c) => a + c.manualDiscountAmount);

  /// Dòng «Khuyến mãi» + gợi ý hàng tặng / mua kèm ở khung tổng tiền.
  List<Widget> _promoSummaryWidgets() {
    final r = _tab.promo;
    if (r == null) return const [];
    final linePromo = _tab.cart.fold<double>(0, (a, c) => a + c.promoDiscount);
    final total = linePromo + r.billDiscount;
    return [
      if (total > 0) ...[
        const SizedBox(height: 2),
        Row(children: [
          Icon(Icons.local_offer_outlined, size: 14, color: SboxColors.okSwatch.shade800),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              tr('Khuyến mãi: ${r.applied.map((a) => a.name).join(', ')}'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: SboxColors.okSwatch.shade800),
            ),
          ),
          Text('-${_moneyFmt.format(total)}',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SboxColors.okSwatch.shade800)),
        ]),
      ],
      for (final s in r.suggestions)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Material(
            color: Colors.amber.shade50,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => _addPromoSuggestion(s),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(children: [
                  Icon(Icons.card_giftcard, size: 16, color: Colors.amber.shade900),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(tr('${s.text} (${s.promotionName})'),
                        style: TextStyle(fontSize: 12, color: Colors.amber.shade900)),
                  ),
                  Text(tr('Thêm'),
                      style: TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700, color: Colors.amber.shade900)),
                ]),
              ),
            ),
          ),
        ),
    ];
  }

  /// Khuyến mãi đã lưu trên đơn: {"lines":{khóa: tiền},"bill":tiền}.
  Map<String, dynamic>? _parsePromoSaved(String? json) {
    if (json == null || json.trim().isEmpty) return null;
    try {
      final m = jsonDecode(json);
      return m is Map ? Map<String, dynamic>.from(m) : null;
    } catch (_) {
      return null;
    }
  }

  /// Chiết khấu dòng lưu trên server gồm cả khuyến mãi → tách lấy phần giảm tay (khuyến mãi tự tính lại).
  /// Nhiều dòng cùng khóa: trừ dần phần khuyến mãi còn lại.
  double _manualPartOfSavedDiscount(Map<String, dynamic>? saved, String productId,
      String? variantId, String? unitId, double saved_) {
    final lines = saved?['lines'];
    if (lines is! Map) return saved_;
    final key = '$productId|${variantId ?? ''}|${unitId ?? ''}';
    final left = (lines[key] as num?)?.toDouble() ?? 0;
    if (left <= 0) return saved_;
    final take = left < saved_ ? left : saved_;
    lines[key] = left - take;
    return saved_ - take;
  }

  double get _afterLineDiscount => (_subTotal - _lineDiscountTotal).clamp(0, double.infinity);

  void _recalcTotals({bool publishDisplay = true}) {
    _applyPromotionsFor(_tab);
    _tab.applyDiscount(_afterLineDiscount);
    final afterOrderDiscount =
        (_afterLineDiscount - _tab.discount).clamp(0.0, double.infinity).toDouble();
    if (_storeSettings.enableSurcharge) {
      _tab.applySurcharge(afterOrderDiscount);
    }
    // Voucher % / đơn tối thiểu phụ thuộc tiền đơn — giỏ đổi thì máy chủ tính lại (trước đây giữ số cũ:
    // màn bán thu theo số cũ, máy chủ ghi số mới → lệch két).
    if (_tab.voucherCode != null && (_tab.voucherBase - _total).abs() > 0.5) {
      _scheduleVoucherRevalidate();
    }
    _capPointsToOrder(_tab);
    if (publishDisplay) _scheduleCustomerDisplayPublish();
  }

  Timer? _voucherRevalidateTimer;

  void _scheduleVoucherRevalidate() {
    _voucherRevalidateTimer?.cancel();
    final tab = _tab;
    _voucherRevalidateTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted && identical(tab, _tab)) unawaited(_revalidateVoucher());
    });
  }

  /// Tính lại voucher theo tiền đơn hiện tại (giỏ đã đổi). Không còn hợp lệ → bỏ voucher, báo thu ngân.
  /// true = voucher (nếu có) đã khớp đơn hiện tại.
  Future<bool> _revalidateVoucher() async {
    final tab = _tab;
    final code = tab.voucherCode;
    if (code == null) return true;
    final base = _total;
    if ((tab.voucherBase - base).abs() <= 0.5) return true;
    final res = await _api.validatePosVoucher(
      code: code,
      orderAmount: base,
      customerId: tab.customer?.id,
    );
    if (!mounted || !identical(tab, _tab)) return false;
    if (res['isSuccess'] != true || res['data'] is! Map) return false; // mất mạng: giữ, máy chủ tính khi TT
    final data = res['data'] as Map<String, dynamic>;
    setState(() {
      if (data['valid'] == true) {
        tab.voucherDiscount = (data['discountAmount'] as num?)?.toDouble() ??
            double.tryParse('${data['discountAmount']}') ??
            0;
        tab.voucherBase = base;
      } else {
        tab.voucherCode = null;
        tab.voucherDiscount = 0;
        tab.voucherName = null;
        tab.voucherBase = 0;
        tab._voucherCtrl.clear();
        NotificationOverlayManager().showWarning(
          title: 'Đã bỏ voucher $code',
          message: tr(data['message']?.toString() ?? 'Voucher không còn áp dụng cho đơn này'),
        );
      }
      _capPointsToOrder(tab);
      _syncPaidAmount();
    });
    _notifyPaymentUi(null);
    return true;
  }

  /// Đổi điểm: giới hạn lại theo đơn hiện tại (giỏ / voucher đổi) — cùng quy tắc máy chủ (CalcPointsRedeem).
  void _capPointsToOrder(_SellInvoiceTab tab) {
    if (tab.pointsToRedeem <= 0) return;
    final rates = _loyaltyRates;
    final c = tab.customer;
    if (c == null || !rates.canRedeem) {
      tab.pointsToRedeem = 0;
      tab.pointsDiscount = 0;
      tab._pointsCtrl.clear();
      return;
    }
    final afterLine = (tab.cart.fold<double>(0.0, (a, l) => a + l.lineGross - l.discountAmount))
        .clamp(0.0, double.infinity);
    final maxBase = (afterLine - tab.discount - tab.voucherDiscount).clamp(0.0, double.infinity);
    final requested = double.tryParse(tab._pointsCtrl.text.replaceAll(',', '')) ?? tab.pointsToRedeem;
    final capped = rates.capRedeem(requestedPoints: requested, balance: c.pointBalance, maxFromOrder: maxBase);
    tab.pointsToRedeem = capped.points;
    tab.pointsDiscount = capped.discount;
  }

  double get _total => (_afterLineDiscount - _tab.discount).clamp(0, double.infinity);

  double get _merchandiseAfterPromo =>
      (_total - _tab.voucherDiscount - _tab.pointsDiscount).clamp(0, double.infinity);

  List<PosSellTaxLine> get _taxLines => _tab.cart
      .map((c) => PosSellTaxLine(
            lineTotal: c.lineTotal,
            vatRate: c.vatRate,
            vatExempt: c.vatExempt,
          ))
      .toList();

  double get _vatAmount {
    // Voucher / đổi điểm là giảm giá trên hóa đơn → giảm giá tính thuế (cả thuế từng mặt hàng:
    // phần giảm chia theo tỷ lệ từng dòng trong PosSellTax).
    final net = _merchandiseAfterPromo;
    return PosSellTax.vatAmount(
      mode: _storeSettings.taxMode,
      netTotal: net,
      orderVatRate: _tab.vatRate,
      orderVatExempt: _tab.vatExempt,
      lines: _taxLines,
    );
  }

  double get _grandTotal {
    final fees = (_storeSettings.enableSurcharge ? _tab.surchargeAmount : 0) +
        (_storeSettings.enableDeliveryFee ? _tab.deliveryFee : 0);
    return PosSellTax.grandTotal(
          mode: _storeSettings.taxMode,
          netTotal: _merchandiseAfterPromo,
          vatAmount: _vatAmount,
        ) +
        fees;
  }

  double get _effectivePaidAmount => _effectivePaidAmountFor(_tab);

  double _effectivePaidAmountFor(_SellInvoiceTab tab) {
    final deposit = tab.reservationDepositApplied;
    if (tab.paymentLines.isNotEmpty) {
      return deposit +
          tab.paymentLines.fold(0.0, (a, p) => a + p.amount);
    }
    if (deposit > 0) return deposit;
    final fromCtrl = _parseMoneyInput(tab._paidCtrl.text);
    if (tab._paidCtrl.text.trim().isNotEmpty) return fromCtrl;
    return tab.paidAmount;
  }

  double get _changeAmount =>
      (_effectivePaidAmount - _grandTotal - _oldDebtToCollect).clamp(0, double.infinity);

  /// Nợ cũ muốn thu kèm đơn (đã tick «Thu luôn nợ cũ»).
  double get _oldDebtToCollect =>
      _collectOldDebtAfterPay && _tab.customer != null ? _customerDebtOf(_tab.customer!) : 0;

  /// Phần khách đưa vượt đơn được trừ vào nợ cũ (máy chủ ghi phiếu thu nợ).
  double get _oldDebtCollected =>
      (_effectivePaidAmount - _grandTotal).clamp(0.0, _oldDebtToCollect);

  double get _dueAmount =>
      (_grandTotal - _effectivePaidAmount).clamp(0, double.infinity);

  /// Còn phải thu sau khi trừ cọc đặt bàn (chưa kể dòng TT).
  double get _amountAfterDeposit =>
      (_grandTotal - _tab.reservationDepositApplied).clamp(0.0, double.infinity);

  static double _parseMoneyInput(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^\d]'), '');
    if (cleaned.isEmpty) return 0;
    return double.tryParse(cleaned) ?? 0;
  }

  void _notifyPaymentUi(VoidCallback? onMutate) {
    if (onMutate != null) {
      onMutate();
    } else if (mounted) {
      setState(() {});
    }
    // Đổi CK/VietQR/Tingee/số tiền → cập nhật QR trên màn phụ. Đang gõ số tiền CK thì chờ gõ xong
    // (không đổi mã QR theo từng chữ số trước mặt khách). Thu ngân sửa dòng TT → bỏ báo «chuyển thiếu».
    _cdUnderpaidTab = null;
    _scheduleCustomerDisplayPublish(delayMs: _hasTransferPaymentSelected() ? 600 : 180);
    if (_hasAutoConfirmTransferSelected()) {
      unawaited(_ensureTingeeTransferIntent());
    }
  }

  double _cartQtyFor({
    required String productId,
    String? variantId,
    String? unitId,
  }) {
    return _tab.cart
        .where((l) =>
            l.product.id == productId &&
            l.variantId == variantId &&
            l.unitId == unitId)
        .fold(0.0, (a, l) => a + l.qty);
  }

  Map<String, double> _componentReservation({String? excludeProductId}) {
    final lines = <CartLineForStock>[];
    for (final l in _tab.cart) {
      if (excludeProductId != null && l.product.id == excludeProductId) continue;
      lines.add(
        CartLineForStock(
          productId: l.product.id,
          productType: l.product.productType,
          qty: l.qty,
          comboLines: l.product.comboLines ?? const [],
          recipeLines: l.product.recipeLinesFor(l.variantId, l.unitId),
          comboTrackStock: l.product.comboTrackStock,
        ),
      );
    }
    return buildComponentReservation(lines);
  }

  Map<String, double> _comboOnlyReservation() {
    final lines = <CartLineForStock>[];
    for (final l in _tab.cart) {
      lines.add(
        CartLineForStock(
          productId: l.product.id,
          productType: l.product.productType,
          qty: l.qty,
          comboLines: l.product.comboLines ?? const [],
          recipeLines: l.product.recipeLinesFor(l.variantId, l.unitId),
          comboTrackStock: l.product.comboTrackStock,
        ),
      );
    }
    return buildComboOnlyReservation(lines);
  }

  bool get _allowNegativeStock =>
      _industrySettings?.allowNegativeStock == true;

  /// Hệ số quy về ĐVT gốc của một dòng giỏ — giống máy chủ (ĐVT phụ: × hệ số; biến thể chỉ-ĐVT: × «_conversion»).
  double _cartLineBaseFactor(_SellCartLine l) {
    final v = l.variant;
    if (l.variantId != null && v != null) return parseVariantConversionRate(v.attributeJson);
    final unitId = l.unitId;
    if (unitId != null) {
      for (final u in l.product.units ?? const <PosProductUnit>[]) {
        if (u.id == unitId && u.conversionRate > 0) return u.conversionRate;
      }
    }
    return 1;
  }

  /// Phần tồn (ĐVT gốc) máy chủ đang giữ cho chính đơn tạm của [tab] trên món [p] (dòng bán thẳng; món định
  /// lượng giữ chỗ nguyên liệu nên không tính). 0 khi tab chưa có đơn tạm hoặc chưa biết dòng đã lưu.
  double _ownDraftReservedBase(_SellInvoiceTab tab, PosProduct p) {
    final lines = tab.serverReserveLines;
    final orderId = tab.draftOrderId;
    if (lines == null || lines.isEmpty || orderId == null || orderId.isEmpty) return 0;
    if ((tab.serverBaseOrderId ?? '').toLowerCase() != orderId.toLowerCase()) return 0;
    final pid = p.id.toLowerCase();
    var sum = 0.0;
    for (final r in lines) {
      if (r.productId.toLowerCase() != pid || r.qty <= 0) continue;
      final vid = r.variantId?.toLowerCase();
      _SellCartLine? match;
      for (final l in tab.cart) {
        if (l.product.id.toLowerCase() != pid || l.variantId?.toLowerCase() != vid) continue;
        match ??= l;
        if (r.unitName != null && l.activeView.label.trim() == r.unitName!.trim()) {
          match = l;
          break;
        }
      }
      if (match != null &&
          match.product.hasRecipe &&
          match.product.recipeLinesFor(match.variantId, match.unitId).isNotEmpty) {
        continue;
      }
      sum += r.qty * (match != null ? _cartLineBaseFactor(match) : 1);
    }
    return sum;
  }

  bool _validateStockQty(
    PosProduct p,
    PosProductUnitView view,
    double requiredQty, {
    bool warnLow = true,
  }) {
    if (_allowNegativeStock) return true;
    if (p.hasRecipe && p.recipeLinesFor(view.variantId, view.unitId).isNotEmpty) {
      final reserved = _componentReservation(excludeProductId: p.id);
      final err = comboStockErrorMessage(
        combo: p.copyWith(comboLines: p.recipeLinesFor(view.variantId, view.unitId)),
        requiredComboQty: requiredQty,
        componentReserved: reserved,
        kindLabel: 'Định lượng',
      );
      if (err != null) {
        NotificationOverlayManager().showError(
          title: 'Không đủ nguyên vật liệu',
          message: err,
        );
        return false;
      }
      return true;
    }
    if (p.productType == PosProductType.service) {
      return true;
    }
    if (p.productType == PosProductType.combo) {
      final reserved = _componentReservation(excludeProductId: p.id);
      final err = comboStockErrorMessage(
        combo: p,
        requiredComboQty: requiredQty,
        componentReserved: reserved,
      );
      if (err != null) {
        NotificationOverlayManager().showError(
          title: 'Không đủ tồn combo',
          message: err,
        );
        return false;
      }
      return true;
    }
    final comboReserved = _comboOnlyReservation()[p.id] ?? 0;
    final needTotal = requiredQty + comboReserved;
    final available = resolvePosSellAvailableQty(p, view,
        ownReservedBase: _ownDraftReservedBase(_tab, p));
    if (available < needTotal) {
      NotificationOverlayManager().showError(
        title: available <= 0 ? 'Hết hàng' : 'Không đủ tồn',
        message: comboReserved > 0
            ? '${p.name} (${view.label}): còn ${_qtyFmt.format(available)}, '
                'cần ${_qtyFmt.format(requiredQty)}'
                ' (+${_qtyFmt.format(comboReserved)} trong combo)'
            : '${p.name} (${view.label}): còn ${_qtyFmt.format(available)}, '
                'cần ${_qtyFmt.format(requiredQty)}',
      );
      return false;
    }
    if (warnLow &&
        p.minStockQty > 0 &&
        available - needTotal < p.minStockQty &&
        available > 0) {
      NotificationOverlayManager().showWarning(
        title: 'Sắp hết hàng',
        message: tr(
            '${p.name} sẽ còn ${_qtyFmt.format(available - needTotal)} sau khi bán'),
      );
    }
    return true;
  }

  /// Làm mới OnHand/Reserved từ server trước khi thanh toán.
  Future<bool> _refreshCartStockBeforeCheckout() async {
    final ids = _tab.cart.map((l) => l.product.id).toSet().toList();
    if (ids.isEmpty) return true;
    final responses = await Future.wait(ids.map((id) => _api.getPosProduct(id)));
    if (!mounted) return false;
    final byId = <String, PosProduct>{};
    for (var i = 0; i < ids.length; i++) {
      final res = responses[i];
      if (res['isSuccess'] == true && res['data'] is Map) {
        byId[ids[i]] =
            PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map));
      }
    }
    final overrides = _currentPriceOverrides;
    for (final line in _tab.cart) {
      final freshProduct = byId[line.product.id];
      if (freshProduct == null) continue;
      // getPosProduct cũ có thể thiếu comboLines — giữ bản đã có trên giỏ nếu fresh rỗng.
      final mergedCombo = (freshProduct.comboLines != null &&
              freshProduct.comboLines!.isNotEmpty)
          ? freshProduct.comboLines
          : line.product.comboLines;
      final mergedRecipe = (freshProduct.recipeLines != null &&
              freshProduct.recipeLines!.isNotEmpty)
          ? freshProduct.recipeLines
          : line.product.recipeLines;
      line.product = freshProduct.copyWith(
        comboLines: mergedCombo,
        recipeLines: mergedRecipe,
      );
      var views = posProductHasEmbeddedSellViews(freshProduct)
          ? buildPosSellUnitViewsFromProduct(freshProduct)
          : await loadPosSellUnitViews(_api, freshProduct);
      if (!mounted) return false;
      views = applyPosPriceListToViews(views, freshProduct, overrides);
      final match = views
              .where((v) =>
                  v.viewKey == line.activeViewKey ||
                  (v.variantId == line.variantId && v.unitId == line.unitId))
              .firstOrNull ??
          (views.isNotEmpty ? views.first : null);
      if (match == null) continue;
      line.unitViews = views;
      line.activeViewKey = match.viewKey;
    }
    if (mounted) setState(() {});
    return true;
  }

  bool _validateStockForAdd(
    PosProduct p,
    PosProductUnitView view, {
    required double addQty,
  }) {
    final inCart = _cartQtyFor(
      productId: p.id,
      variantId: view.variantId,
      unitId: view.unitId,
    );
    return _validateStockQty(p, view, inCart + addQty);
  }

  bool _validateFullCartStock() {
    final seen = <String>{};
    for (final line in _tab.cart) {
      final key = '${line.product.id}|${line.variantId}|${line.unitId}';
      if (seen.contains(key)) continue;
      seen.add(key);
      final total = _cartQtyFor(
        productId: line.product.id,
        variantId: line.variantId,
        unitId: line.unitId,
      );
      if (!_validateStockQty(
        line.product,
        line.activeView,
        total,
        warnLow: false,
      )) {
        return false;
      }
    }
    return true;
  }

  Future<void> _loadExpiryLotSummary() async {
    final res = await _api.getPosStockLotsExpiringSummary(days: 30);
    if (!mounted || res['isSuccess'] != true) return;
    final data = res['data'];
    if (data is! Map) return;
    setState(() {
      _expiringLotCount =
          (data['expiringSoonLotCount'] ?? data['ExpiringSoonLotCount'] as num?)?.toInt() ?? 0;
      _expiredLotCount =
          (data['expiredLotCount'] ?? data['ExpiredLotCount'] as num?)?.toInt() ?? 0;
    });
  }

  final Map<String, DateTime> _expiryCheckedAt = {};

  Future<void> _maybeWarnProductExpiry(PosProduct p, {String? variantId}) async {
    if (!p.trackExpiry) return;
    final key = '${p.id}|${variantId ?? ''}';
    final last = _expiryCheckedAt[key];
    final now = DateTime.now();
    if (last != null && now.difference(last) < const Duration(seconds: 60)) {
      return;
    }
    _expiryCheckedAt[key] = now;
    final res = await _api.getPosStockLotsByProduct(p.id, variantId: variantId);
    if (!mounted || res['isSuccess'] != true) return;
    final data = res['data'];
    if (data is! Map) return;
    final isExpired = data['isExpired'] == true || data['IsExpired'] == true;
    final isExpiringSoon =
        data['isExpiringSoon'] == true || data['IsExpiringSoon'] == true;
    if (!isExpired && !isExpiringSoon) return;

    final days = (data['daysUntilExpiry'] ?? data['DaysUntilExpiry'] as num?)?.toInt();
    final lotNo = (data['nearestLotNo'] ?? data['NearestLotNo'])?.toString();
    final expiryRaw = data['nearestExpiry'] ?? data['NearestExpiry'];
    DateTime? expiry;
    if (expiryRaw != null) expiry = DateTime.tryParse(expiryRaw.toString())?.toLocal();

    if (isExpired) {
      NotificationOverlayManager().showWarning(
        title: 'Lô đã hết HSD',
        message: '${p.name}${lotNo != null ? ' · lô $lotNo' : ''}'
            '${expiry != null ? ' · HSD ${_dateFmt.format(expiry)}' : ''}',
      );
    } else {
      NotificationOverlayManager().showWarning(
        title: 'Lô sắp hết HSD',
        message: '${p.name}: còn ${days ?? '?'} ngày'
            '${lotNo != null ? ' · lô $lotNo' : ''}',
      );
    }
  }

  Widget _buildExpiryLotBanner() {
    final total = _expiringLotCount + _expiredLotCount;
    if (total <= 0 || _expiryBannerDismissed) return const SizedBox.shrink();
    final isExpired = _expiredLotCount > 0;
    return Material(
      color: isExpired ? SboxColors.dangerSoft : SboxColors.warningSoft,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(
              isExpired ? Icons.error_outline : Icons.schedule,
              size: 18,
              color: isExpired ? SboxColors.dangerText : SboxColors.warningText,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr(isExpired
                    ? 'Có $_expiredLotCount lô đã hết HSD'
                        '${_expiringLotCount > 0 ? ', $_expiringLotCount lô sắp hết' : ''}'
                    : 'Có $_expiringLotCount lô sắp hết HSD trong 30 ngày'),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isExpired ? SboxColors.dangerText : SboxColors.warningText,
                ),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => PosHubScope.pushed(
                    child: const PosReportsScreen(initialTab: 2),
                  ),
                ),
              ),
              child: Text(tr('Xem'), style: TextStyle(fontSize: 12)),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 16),
              onPressed: () => setState(() => _expiryBannerDismissed = true),
            ),
          ],
        ),
      ),
    );
  }

  /// Cache đơn vị SP trên màn bán — tránh N+1 API mỗi lần chạm cùng món.
  final Map<String, List<PosProductUnitView>> _sellUnitViewsCache = {};
  /// Dấu phiên bản món lúc lưu cache — máy khác sửa giá (đồng bộ danh mục đã mang món mới) thì cache cũ bỏ đi.
  /// Trước đây cache giữ cả phiên: lưới hiện giá mới nhưng bấm món vẫn vào giỏ giá cũ.
  final Map<String, String> _sellUnitViewsStamp = {};

  List<PosProductUnitView>? _sellViewsCacheGet(PosProduct p) {
    final cached = _sellUnitViewsCache[p.id];
    if (cached == null) return null;
    if (_sellUnitViewsStamp[p.id] != posSellViewsStamp(p)) {
      _sellUnitViewsCache.remove(p.id);
      _sellUnitViewsStamp.remove(p.id);
      return null;
    }
    return cached;
  }

  void _sellViewsCachePut(PosProduct p, List<PosProductUnitView> views) {
    if (views.isEmpty) return;
    _sellUnitViewsCache[p.id] = views;
    _sellUnitViewsStamp[p.id] = posSellViewsStamp(p);
  }

  /// Món vừa vào giỏ do chạm trên lưới / danh sách: bay từ chỗ chạm tới giỏ.
  void _flyPickedToCart(PosProduct p) {
    final from = _productGridKey.currentState?.takeFlyOrigin();
    if (from == null) return;
    posFlyToCart(
      context: context,
      from: from,
      target: _cartFlyTargetKey,
      chip: PosCartFlyChip(productId: p.id),
    );
  }

  Future<void> _addPick(
    PosPurchaseLookupPick pick, {
    bool mergeIfSame = false,
    bool autosave = true,
    double addQty = 1,
    bool notifyTabSwitch = true,
  }) async {
    if (addQty <= 0) return;
    if (_blockWhileCheckingOut()) return;
    var weighed = false;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canPosOrder()) {
      NotificationOverlayManager().showWarning(
        title: 'Không có quyền',
        message: tr('Tài khoản không được order / sửa giỏ hàng'),
      );
      return;
    }
    _playSellPickClick();
    // Giữ hóa đơn lúc bấm chọn: sau 4 lượt chờ (khóa, combo, ĐVT, biến thể) trước đây thêm vào `_tab` hiện tại
    // → đổi HĐ giữa chừng là món rơi sang hóa đơn vừa chuyển tới. Đổi HĐ thì bỏ lượt thêm này và báo.
    final pickTab = _tab;
    bool tabSwitched() {
      if (identical(pickTab, _tab)) return false;
      if (notifyTabSwitch) {
        NotificationOverlayManager().showInfo(
          title: 'Đã đổi hóa đơn',
          message: tr('Chưa thêm «${pick.product.name}» — chọn lại món trên hóa đơn đang mở'),
        );
      }
      return true;
    }
    if (!await _ensureCanEditActiveDraft()) return;
    if (!mounted || tabSwitched()) return;
    // Đánh dirty sớm — chặn sync/pull đè giỏ về 0 trong lúc load đơn vị.
    _markTabDirty(pickTab);
    // Combo: tải món con ngay khi vào giỏ — phiếu báo / hủy bếp cần ghi món bên trong.
    final p = await _withComboLines(pick.product);
    if (!mounted || tabSwitched()) return;
    // Phòng / bàn đã có dòng tiền giờ: bấm thêm lần nữa (thường bấm nhầm) không thêm dòng thứ hai —
    // trước đây ra 2 dòng tiền giờ, phòng bị tính gấp đôi.
    if (p.isTimedService && _tab.cart.any((l) => l.product.id == p.id)) {
      NotificationOverlayManager().showInfo(
        title: 'Phòng đang tính giờ',
        message: tr('«${p.name}» đã có trên phòng — dùng Dừng / Kết thúc / Tính tiếp trên dòng tiền giờ'),
      );
      return;
    }
    // Món từ danh mục bán đã nhúng đủ ĐVT + biến thể (kể cả danh sách rỗng) → không gọi API.
    // Trước đây lần chạm ĐẦU mỗi món gọi 2–3 API nối tiếp (hàng, biến thể, ĐVT) rồi mới vào giỏ:
    // mạng chậm thì bấm «không ăn», bấm thêm vài lần rồi mới nhảy.
    List<PosProductUnitView> views =
        _sellViewsCacheGet(p) ?? await loadPosSellUnitViews(_api, p, trustEmbedded: true);
    _sellViewsCachePut(p, views);
    views = applyPosPriceListToViews(views, p, _currentPriceOverrides);
    if (!mounted || views.isEmpty || tabSwitched()) return;

    final view = pickUnitView(
          views,
          variantId: pick.variantId,
          unitId: pick.unitId,
          unitLabel: pick.unitLabel,
        ) ??
        views.first;

    // Hàng cân (kg / gram / lạng) đang đặt trên cân nối máy → SL = khối lượng (mỗi lần cân một dòng riêng).
    if (addQty == 1) {
      final w = _scaleQtyFor(p, view.isBase ? p.baseUnitName : view.label);
      if (w != null && w > 0) {
        addQty = w;
        mergeIfSame = false;
        weighed = true;
      }
    }
    if (weighed) {
      NotificationOverlayManager().showSuccess(
        title: 'Lấy khối lượng từ cân',
        message: tr('${p.name}: ${NumberFormat('#,##0.###', 'vi_VN').format(addQty)} ${view.isBase ? p.baseUnitName : view.label}'),
      );
    }

    if (!_validateStockForAdd(p, view, addQty: addQty)) return;

    PosProductVariant? variant;
    if (view.variantId != null) {
      variant = p.variants
          ?.where((v) => v.id == view.variantId)
          .firstOrNull;
      variant ??= await _resolveVariant(p.id, view.variantId!);
      if (!mounted || tabSwitched()) return;
    }

    _SellCartLine? focusLine;
    setState(() {
      if (mergeIfSame) {
        // Chỉ gộp vào dòng «trơn»: dòng có ghi chú / serial / đang tính giờ giữ riêng.
        // Phần đã gửi bếp vẫn đúng nhờ kitchenSentQty (bếp chỉ nhận phần mới).
        final idx = _tab.cart.indexWhere((l) =>
            l.product.id == p.id &&
            !_autoOpensToppingPopup(p) &&
            l.variantId == view.variantId &&
            l.unitId == view.unitId &&
            l.toppings.isEmpty &&
            (l.lineNote ?? '').trim().isEmpty &&
            l.selectedQuickNotes.isEmpty &&
            l.serialNumbers.isEmpty &&
            l.timerStartedAt == null &&
            l.kitchenCancelPendingQty == 0 &&
            // Dòng đã sửa giá tay / chiết khấu tay / gán nhân viên giữ riêng — trước đây quét thêm món là phần mới
            // ăn theo giá + chiết khấu tay của dòng cũ, hoa hồng dồn hết cho một nhân viên.
            (l.unitPrice - view.basePrice).abs() < 0.005 &&
            l.discountInput <= 0 &&
            (l.assignedEmployeeId ?? '').isEmpty &&
            l.staffAssignments.isEmpty &&
            // Món gọi thêm sau khi đã báo chế biến → dòng mới thuộc phiên sau, không gộp vào phiên trước.
            l.kitchenSentQty <= 0);
        if (idx >= 0) {
          if (!_validateStockForAdd(p, view, addQty: addQty)) return;
          _tab.cart[idx].qty += addQty;
          focusLine = _tab.cart[idx];
          _syncPaidAmount();
          return;
        }
      }
      var qty = addQty;
      if (_industrySettings?.enableHourlyBilling == true &&
          p.isTimedService &&
          _tab.serviceStartedAt != null &&
          addQty == 1) {
        final mode = PosServiceBillingMode.parse(p.serviceBillingMode);
        final elapsed = PosServiceBillingCalc.elapsedMinutes(
          _tab.serviceStartedAt!,
          null,
          accumulatedPauseMinutes: _tab.accumulatedPauseMinutes,
          pausedAt: _tab.sessionIsPaused ? _tab.sessionPausedAt : null,
        );
        final billable = PosServiceBillingCalc.billableMinutes(
          elapsed: elapsed,
          mode: mode,
          minBillMinutes: p.minBillMinutes,
          billRoundMinutes: p.billRoundMinutes,
          graceMinutes: p.graceMinutes,
          roundAfterMinutes: p.roundAfterMinutes,
        );
        final hotel = _hotelStayPolicy;
        qty = mode == PosServiceBillingMode.perDay && hotel.nightMode
            ? hotel.nights(_tab.serviceStartedAt!, DateTime.now().toUtc())
            : PosServiceBillingCalc.extraQty(
                mode: mode,
                billableMinutes: billable,
                openingMinutes: p.openingMinutes,
                billRoundMinutes: p.billRoundMinutes,
                fallbackQty: 1,
              );
      }
      var unitPrice = view.basePrice;
      if (p.isTimedService &&
          unitPrice <= 0 &&
          (_tab.serviceDefaultHourlyRate ?? 0) > 0) {
        unitPrice = _tab.serviceDefaultHourlyRate!;
      }
      final line = _SellCartLine(
        rowId: _nextCartRowId++,
        product: p,
        variantId: view.variantId,
        unitId: view.unitId,
        variant: variant,
        activeViewKey: view.viewKey,
        unitLabel: view.label,
        displayCode: view.displayCode,
        unitPrice: unitPrice,
        unitViews: views,
        qty: qty,
        vatRate: p.vatExempt ? 0 : p.vatRate,
        vatExempt: p.vatExempt,
      );
      // Món tính giờ không có giờ mở bàn để theo (bán nhanh, ngành chưa bật tính giờ theo
      // bàn): đồng hồ dòng chạy ngay lúc chọn — trước đây phải bấm «Bắt đầu», hay quên → mất tiền giờ.
      if (p.isTimedService &&
          (_industrySettings?.autoStartTimedOnPick ?? true) &&
          _timedLineStart(line) == null) {
        line.timerStartedAt = DateTime.now().toUtc();
      }
      _tab.cart.add(line);
      if (_mobileProductPickerOpen) _pickerDirectRowIds.add(line.rowId);
      focusLine = line;
      _syncPaidAmount();
    });
    if (focusLine != null) _flyPickedToCart(p);
    if (focusLine?.timerStartedAt != null) _refreshTimedLineQtys();
    if (autosave) _scheduleDraftAutosave();
    _ensureTimedBillingTimer();
    await _maybeWarnProductExpiry(p, variantId: view.variantId);
    final line = focusLine;
    if (line != null && mounted && _autoOpensToppingPopup(line.product)) {
      await _openCartLineToppings(line, auto: true);
    }
    if (line != null && mounted) {
      await _maybeAssignLineStaff(line);
    }
  }

  bool _lineNeedsStaffPick(_SellCartLine line) {
    if (_industrySettings?.enableStaffCommission != true) return false;
    final p = line.product;
    // Gói liệu trình tính hoa hồng mỗi buổi: chọn NV lúc trừ buổi.
    if (p.commissionPerSession && p.sessionPackCount > 0 && p.sessionPackCount < 9999) {
      // PT nhận lúc trừ buổi; chỉ hỏi NV khi gói có hoa hồng cho người bán.
      return p.sellerCommissionPercent > 0;
    }
    // Thẻ / gói tập không cài hoa hồng: không hỏi chọn NV mỗi lần bán (gym bán thẻ liên tục).
    if (p.sessionPackCount > 0 && !p.hasCommission) return false;
    if (p.productType == PosProductType.combo &&
        (p.comboLines?.isNotEmpty ?? false)) {
      return true;
    }
    return p.productType == PosProductType.service || p.hasCommission;
  }

  Future<void> _maybeAssignLineStaff(_SellCartLine line) async {
    if (!_lineNeedsStaffPick(line)) return;
    await _assignLineStaff(line);
  }

  Future<void> _assignLineStaff(_SellCartLine line) async {
    if (_sellSellers.isEmpty) return;
    final current = line.staffAssignments
        .map((a) => PosStaffAssignment(
              componentProductId: a.componentProductId,
              assignedEmployeeId: a.assignedEmployeeId,
              assignedEmployeeName: a.assignedEmployeeName,
            ))
        .toList();
    if (current.isEmpty &&
        line.assignedEmployeeId != null &&
        line.assignedEmployeeId!.isNotEmpty) {
      current.add(PosStaffAssignment(
        assignedEmployeeId: line.assignedEmployeeId!,
        assignedEmployeeName: line.assignedEmployeeName ?? '',
      ));
    }
    final picked = await PosLineStaffAssignSheet.show(
      context: context,
      slots: PosLineStaffAssignSheet.slotsForProduct(line.product),
      sellers: _sellSellers,
      current: current,
      requireService: _industrySettings?.requireStaffOnService == true,
    );
    if (picked == null || !mounted) return;
    setState(() {
      line.staffAssignments = picked
          .map((a) => _CartStaffAssign(
                componentProductId: a.componentProductId,
                assignedEmployeeId: a.assignedEmployeeId,
                assignedEmployeeName: a.assignedEmployeeName,
              ))
          .toList();
      if (picked.isNotEmpty) {
        line.assignedEmployeeId = picked.first.assignedEmployeeId;
        line.assignedEmployeeName = picked.first.assignedEmployeeName;
      } else {
        line.assignedEmployeeId = null;
        line.assignedEmployeeName = null;
      }
    });
    _scheduleDraftAutosave();
  }

  /// NV làm đã lưu trên đơn tạm → dòng giỏ. Trước đây mở lại ghế / bàn (hoặc khởi động lại máy)
  /// thì dòng quay về «Chọn NV làm» dù server vẫn giữ — thanh toán ra hóa đơn mất hoa hồng.
  void _restoreLineStaff(_SellCartLine cartLine, PosSaleOrderLine line) {
    final staff = <_CartStaffAssign>[];
    final raw = line.staffAssignmentsJson;
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final e in decoded.whereType<Map>()) {
            final id = (e['assignedEmployeeId'] ?? e['AssignedEmployeeId'])?.toString() ?? '';
            if (id.isEmpty) continue;
            staff.add(_CartStaffAssign(
              componentProductId:
                  (e['componentProductId'] ?? e['ComponentProductId'])?.toString(),
              assignedEmployeeId: id,
              assignedEmployeeName: (e['assignedEmployeeName'] ?? e['AssignedEmployeeName'])
                      ?.toString() ??
                  _sellerNameById(id),
            ));
          }
        }
      } catch (_) {}
    }
    if (staff.isNotEmpty) {
      cartLine.staffAssignments = staff;
      cartLine.assignedEmployeeId = staff.first.assignedEmployeeId;
      cartLine.assignedEmployeeName = staff.first.assignedEmployeeName;
      return;
    }
    final id = line.assignedEmployeeId;
    if (id != null && id.isNotEmpty) {
      cartLine.assignedEmployeeId = id;
      cartLine.assignedEmployeeName = _sellerNameById(id);
    }
  }

  String _sellerNameById(String id) =>
      _sellSellers
          .where((s) => s['employeeId']?.toString() == id)
          .map((s) => s['displayName']?.toString() ?? '')
          .firstOrNull ??
      '';

  String? _staffLabelForLine(_SellCartLine line) {
    if (line.staffAssignments.isNotEmpty) {
      return line.staffAssignments
          .map((a) => a.assignedEmployeeName)
          .where((n) => n.trim().isNotEmpty)
          .join(', ');
    }
    return line.assignedEmployeeName;
  }

  bool _staffFullyAssigned(_SellCartLine line) {
    if (_staffLabelForLine(line)?.isNotEmpty != true) return false;
    final steps = PosLineStaffAssignSheet.slotsForProduct(line.product).length;
    return steps <= 1 || line.staffAssignments.length >= steps;
  }

  Future<void> _resumeDraftFromList() async {
    await _openWaitingOrdersSheet();
  }

  /// Panel đơn chờ: tab local + Draft trên server (poll khi đang mở).
  Future<void> _openWaitingOrdersSheet() async {
    // Đảm bảo giỏ hiện tại đã lên server trước khi xem danh sách (đồng bộ máy khác).
    if (_tab.cart.isNotEmpty && !_parking && !_checkingOut) {
      final ok = await _parkCurrentOrder(openNewTabAfter: false);
      if (!ok) return;
    }

    var fetched = await _fetchServerDrafts();
    if (!mounted) return;
    await _reconcileHeldDraftsMissingFrom(fetched.drafts);
    if (!mounted) return;

    var drafts = fetched.drafts;
    String? loadError = fetched.loadError;
    Timer? pollTimer;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModal) {
            pollTimer ??= Timer.periodic(const Duration(seconds: 12), (_) async {
              final next = await _fetchServerDrafts();
              if (!ctx.mounted) return;
              await _reconcileHeldDraftsMissingFrom(next.drafts);
              if (!ctx.mounted) return;
              setModal(() {
                drafts = next.drafts;
                loadError = next.loadError;
              });
            });

            final draftIds = drafts.map((d) => d.id).toSet();
            final localBusy = _tabs.where((t) {
              if (t.cart.isEmpty) return false;
              final id = t.draftOrderId;
              // Ẩn tab local nếu draft đã không còn trên server (đã TT).
              if (id != null && id.isNotEmpty && !draftIds.contains(id)) {
                return false;
              }
              return true;
            }).toList();

            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color: SboxColors.slate300,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(tr('Đơn chờ thanh toán'),
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(tr('Tự làm mới ~12s — đơn đã thanh toán sẽ biến mất'),
                      style: TextStyle(
                          fontSize: 12, color: SboxColors.slate600),
                    ),
                    if (loadError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        tr(loadError!),
                        style: const TextStyle(
                            fontSize: 12, color: SboxColors.danger),
                      ),
                    ],
                    const SizedBox(height: 12),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(ctx).height * 0.55,
                      ),
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          if (localBusy.isNotEmpty) ...[
                            Text(tr('Trên máy này'),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: SboxColors.slate500,
                              ),
                            ),
                            const SizedBox(height: 6),
                            for (final tab in localBusy)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: CircleAvatar(
                                  radius: 16,
                                  backgroundColor: PosTheme.kiotBlueLight,
                                  child: Text(
                                    tr('${tab.id}'),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: PosTheme.kiotBlue,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  tr(tab.label),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  tr(tab.draftOrderId != null
                                      ? 'Đã lưu server · ${tab.draftOrderNo ?? ''}'
                                      : 'Chưa lưu server'),
                                  style: const TextStyle(fontSize: 11),
                                ),
                                trailing: tab.id == _tab.id
                                    ? Text(tr('Đang mở'),
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: PosTheme.kiotBlue,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      )
                                    : const Icon(Icons.chevron_right, size: 20),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  final i =
                                      _tabs.indexWhere((t) => t.id == tab.id);
                                  if (i >= 0) _selectTab(i);
                                },
                              ),
                            const Divider(height: 20),
                          ],
                          Text(tr('Đơn tạm trên server'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: SboxColors.slate500,
                            ),
                          ),
                          const SizedBox(height: 6),
                          if (drafts.isEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              child: Text(
                                tr(loadError != null
                                    ? 'Không tải được danh sách đơn tạm.'
                                    : 'Chưa có đơn tạm. Thêm hàng rồi bấm «Giữ đơn» hoặc «+» tab mới để lưu lên server.'),
                                style: TextStyle(
                                  fontSize: 13,
                                  color: SboxColors.slate600,
                                ),
                              ),
                            )
                          else
                            for (final d in drafts)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(
                                  Icons.receipt_long_outlined,
                                  color: PosTheme.kiotBlue,
                                ),
                                title: Text(
                                  tr(d.orderNo.isEmpty ? 'Đơn tạm' : d.orderNo),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600),
                                ),
                                subtitle: Text(
                                  tr([
                                    d.customerName ?? 'Khách lẻ',
                                    if (d.lineCount > 0) '${d.lineCount} món',
                                    _moneyFmt.format(d.total),
                                    if (d.lockBadgeLabel != null)
                                      d.lockBadgeLabel!,
                                  ].join(' · ')),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: d.isLocked && !d.isLockedByMe
                                        ? SboxColors.warningText
                                        : null,
                                  ),
                                ),
                                trailing: d.isLocked && !d.isLockedByMe
                                    ? const Icon(
                                        Icons.lock_outline,
                                        size: 18,
                                        color: SboxColors.warningText,
                                      )
                                    : const Icon(Icons.chevron_right, size: 20),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _openDraftOrder(
                                    d.id,
                                    viewOnlyOnConflict: true,
                                  );
                                },
                              ),
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: () async {
                              Navigator.pop(ctx);
                              final picked = await showPosPickSaleOrderDialog(
                                context,
                                purpose: PosPickSaleOrderPurpose.resumeDraft,
                              );
                              if (!mounted || picked == null) return;
                              await _openDraftOrder(picked.id);
                            },
                            icon: const Icon(Icons.search, size: 18),
                            label: Text(tr('Tìm thêm đơn tạm…')),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      pollTimer?.cancel();
      pollTimer = null;
    });
  }

  Future<void> _openDraftOrder(
    String orderId, {
    bool silent = false,
    bool viewOnlyOnConflict = false,
    bool forceClaim = false,
    int? attachEpoch,
  }) async {
    final existing = _tabs.indexWhere((t) => t.draftOrderId == orderId);
    if (existing >= 0) {
      _suspendDraftAutosave = true;
      if (!_tabs[existing].localDirty || _tabs[existing].cart.isEmpty) {
        setState(() => _tabs[existing].localDirty = false);
      }
      final cleared = await _reconcileDraftTabAgainstServer(_tabs[existing]);
      if (_tableAttachStale(attachEpoch)) return;
      if (cleared) {
        _suspendDraftAutosave = false;
        return;
      }
      _selectTab(existing);
      Map<String, dynamic>? fresh;
      if (forceClaim) {
        fresh = await _fetchDraftOrderJson(orderId);
        if (_tableAttachStale(attachEpoch)) return;
        if (fresh != null) {
          final pre = PosSaleOrder.fromJson(fresh);
          setState(() {
            _tab.serverLineCount = pre.lines.length;
            _tab.serverTotal = pre.total;
          });
        }
        final ok = await _forceClaimActiveDraft(
          quiet: true,
          forceTake: true,
          restartSync: false,
        );
        if (_tableAttachStale(attachEpoch) || !ok) {
          if (mounted) _suspendDraftAutosave = false;
          return;
        }
        setState(() {
          _tab.draftReadOnly = false;
          _tab.lockedByLabel = null;
        });
        fresh = await _fetchDraftOrderJson(orderId);
        if (_tableAttachStale(attachEpoch)) return;
        if (fresh != null) {
          final order = PosSaleOrder.fromJson(fresh);
          await _hydrateTabCartFromOrder(
            _tab,
            order,
            orderJson: fresh,
            readOnly: false,
            notify: false,
            force: true,
            attachEpoch: attachEpoch,
          );
        }
      } else {
        final access = await _claimOrViewDraft(
          orderId,
          silentViewOnConflict: viewOnlyOnConflict || silent,
        );
        if (_tableAttachStale(attachEpoch) || access == null) {
          if (mounted) _suspendDraftAutosave = false;
          return;
        }
        setState(() {
          var ro = access.readOnly;
          if (access.lock != null) {
            _applyLockMetaFromMap(access.lock, tab: _tabs[existing]);
            if (ro || _isLockedByAnotherDevice(access.lock)) ro = true;
          }
          _tabs[existing].draftReadOnly = ro;
          if (!ro) {
            _tabs[existing].lockedByLabel = null;
            _ignoreReadOnlyUntil =
                DateTime.now().add(const Duration(seconds: 45));
          }
        });
        fresh = await _fetchDraftOrderJson(orderId);
        if (_tableAttachStale(attachEpoch)) return;
        if (fresh != null) {
          final order = PosSaleOrder.fromJson(fresh);
          setState(() {
            _tab.serverLineCount = order.lines.length;
            _tab.serverTotal = order.total;
          });
          await _hydrateTabCartFromOrder(
            _tabs[existing],
            order,
            orderJson: fresh,
            readOnly: _tab.draftReadOnly,
            notify: false,
            force: true,
            attachEpoch: attachEpoch,
          );
        }
      }
      if (_tableAttachStale(attachEpoch)) return;
      if (mounted) {
        _restartDraftLockHeartbeat();
        if (!silent) {
          _suspendDraftAutosave = false;
        }
      }
      // Silent chuyển tab / mở đơn tạm — không toast che sơ đồ/POS.
      return;
    }
    // Đơn bàn: món vừa chọn thuộc bàn đang mở — không tách tab mới (mất món).
    if (_tab.cart.isNotEmpty &&
        (_tab.serviceResourceId ?? '').isEmpty &&
        !_useFloorAsPrimary) {
      // Phải ĐỢI có HĐ mới rồi mới nạp đơn — trước đây gọi _newTab() không chờ: đơn nạp vào HĐ đang có hàng (gộp
      // giỏ cũ vào đơn vừa mở hoặc xóa trắng giỏ cũ). Không tạo được HĐ mới → không mở đơn.
      final before = _tab;
      await _newTabAsync();
      if (!mounted) return;
      if (identical(_tab, before) || _tab.cart.isNotEmpty) {
        NotificationOverlayManager().showError(
          title: 'Chưa mở được đơn',
          message: tr('Không tạo được hóa đơn trống để mở đơn này — giỏ đang bán vẫn giữ nguyên, thử lại sau'),
        );
        return;
      }
    }
    await _loadDraftIntoActiveTab(
      orderId,
      silent: silent,
      viewOnlyOnConflict: viewOnlyOnConflict || silent,
      forceClaim: forceClaim,
      attachEpoch: attachEpoch,
    );
  }

  Future<void> _ensureDeviceReady() async {
    if (_posDeviceId != null &&
        _posDeviceId!.isNotEmpty &&
        _posDeviceName != null &&
        _posDeviceName!.isNotEmpty) {
      return;
    }
    await _ensurePosDeviceIdentity();
  }

  /// So khớp máy đang giữ khóa. Có device trên đơn → chỉ tin device (không tin isLockedByMe cùng account).
  bool _isLockHeldByThisDevice({
    required bool isLocked,
    required bool isLockedByMeFlag,
    required String? lockedByDeviceId,
  }) {
    if (!isLocked) return false;
    final remoteDev = (lockedByDeviceId ?? '').trim().toLowerCase();
    final myDev = (_posDeviceId ?? '').trim().toLowerCase();
    if (remoteDev.isNotEmpty && myDev.isNotEmpty) {
      return remoteDev == myDev;
    }
    if (remoteDev.isNotEmpty && myDev.isEmpty) return false;
    // Khóa chưa ghim device — không tin isLockedByMe (2 máy POS cùng tài khoản).
    if (remoteDev.isEmpty) return false;
    return isLockedByMeFlag;
  }

  /// Máy khác đang giữ khóa → chỉ xem / chỉ pull trạng thái từ máy giữ.
  bool _isEffectivelyLockedByOther({
    required int lineCount,
    required bool isLocked,
    required bool isLockedByMeFlag,
    required String? lockedByDeviceId,
  }) {
    if (!isLocked) return false;
    final remoteDev = (lockedByDeviceId ?? '').trim().toLowerCase();
    final myDev = (_posDeviceId ?? '').trim().toLowerCase();
    if (remoteDev.isNotEmpty && myDev.isNotEmpty) {
      return remoteDev != myDev;
    }
    if (remoteDev.isNotEmpty && myDev.isEmpty) return true;
    return !_isLockHeldByThisDevice(
      isLocked: isLocked,
      isLockedByMeFlag: isLockedByMeFlag,
      lockedByDeviceId: lockedByDeviceId,
    );
  }

  bool _isLockLive(Map<String, dynamic>? data) {
    if (data == null) return false;
    final isLocked = data['isLocked'] == true || data['IsLocked'] == true;
    if (!isLocked) return false;
    final expRaw = data['lockExpiresAt'] ?? data['LockExpiresAt'];
    if (expRaw != null) {
      final exp = parseApiUtcDateTime(expRaw.toString())?.toUtc();
      if (exp != null && exp.isBefore(DateTime.now().toUtc())) return false;
    }
    return true;
  }

  bool _isLockedByAnotherDevice(Map<String, dynamic>? data) {
    if (!_isLockLive(data)) return false;
    final isLockedByMe =
        data!['isLockedByMe'] == true || data['IsLockedByMe'] == true;
    final lockedByDeviceId =
        (data['lockedByDeviceId'] ?? data['LockedByDeviceId'])?.toString();
    return !_isLockHeldByThisDevice(
      isLocked: true,
      isLockedByMeFlag: isLockedByMe,
      lockedByDeviceId: lockedByDeviceId,
    );
  }

  /// Máy khác vẫn đang trong đơn (khóa live + heartbeat gần đây).
  bool _isLockActivelyHeldByOther(Map<String, dynamic>? data) {
    if (!_isLockLive(data) || !_isLockedByAnotherDevice(data)) return false;
    final atRaw = data!['lockedAt'] ?? data['LockedAt'];
    if (atRaw != null) {
      final at = parseApiUtcDateTime(atRaw.toString())?.toUtc();
      if (at != null) {
        return DateTime.now().toUtc().difference(at).inSeconds < 45;
      }
    }
    return true;
  }

  void _applyLockMetaFromMap(Map<String, dynamic>? data, {_SellInvoiceTab? tab}) {
    if (data == null) return;
    final t = tab ?? _tab;
    final orderId = t.draftOrderId;
    final inGrace = identical(t, _tab) &&
        _ignoreReadOnlyUntil != null &&
        DateTime.now().isBefore(_ignoreReadOnlyUntil!);
    if (orderId != null &&
        orderId.isNotEmpty &&
        _floorReleasedOrderIds.contains(orderId) &&
        !inGrace) {
      t.draftReadOnly = true;
      t.lockedByLabel = null;
      return;
    }
    final v = data['lockVersion'] ?? data['LockVersion'];
    if (v is num) {
      final incoming = v.toInt();
      if (incoming >= t.lockVersion) t.lockVersion = incoming;
    } else if (v != null) {
      final incoming = int.tryParse('$v');
      if (incoming != null && incoming >= t.lockVersion) {
        t.lockVersion = incoming;
      }
    }
    final isLocked = data['isLocked'] == true || data['IsLocked'] == true;
    final isLockedByMe =
        data['isLockedByMe'] == true || data['IsLockedByMe'] == true;
    final lockedByDeviceId =
        (data['lockedByDeviceId'] ?? data['LockedByDeviceId'])?.toString();
    if (isLocked &&
        _isLockHeldByThisDevice(
          isLocked: true,
          isLockedByMeFlag: isLockedByMe,
          lockedByDeviceId: lockedByDeviceId,
        )) {
      t.draftReadOnly = false;
      t.lockedByLabel = null;
      return;
    }
    final lineCount = t.cart.length;
    final byOther = _isEffectivelyLockedByOther(
      lineCount: lineCount,
      isLocked: isLocked,
      isLockedByMeFlag: isLockedByMe,
      lockedByDeviceId: lockedByDeviceId,
    );
    if (inGrace && byOther) {
      t.draftReadOnly = false;
      t.lockedByLabel = null;
      return;
    }
    t.draftReadOnly = byOther;
    t.lockedByLabel = byOther ? _lockHolderLabel(data) : null;
  }

  /// GET đơn tạm kèm deviceId — isLockedByMe / lockedByDevice khớp máy này.
  Future<Map<String, dynamic>?> _fetchDraftOrderJson(String orderId) async {
    await _ensureDeviceReady();
    final res = await _api.getPosSale(
      orderId,
      deviceId: _posDeviceId,
      deviceName: _posDeviceName,
    );
    if (res['isSuccess'] == true && res['data'] is Map) {
      return Map<String, dynamic>.from(res['data'] as Map);
    }
    return null;
  }

  /// Chặn sửa ghi chú/CK/SL khi chỉ xem — không hỏi «Lấy quyền».
  bool _guardReadOnlyEdit({String? message}) {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canPosOrder()) {
      NotificationOverlayManager().showWarning(
        title: 'Không có quyền',
        message: message ?? tr('Tài khoản không được order / sửa giỏ hàng'),
      );
      return false;
    }
    if (!_tab.draftReadOnly) return true;
    NotificationOverlayManager().showWarning(
      title: 'Chỉ xem',
      message: message ??
          (_tab.lockedByLabel != null
              ? 'Bàn đang mở trên ${_tab.lockedByLabel} — không thể sửa'
              : _tab.isTableBound
                  ? 'Về sơ đồ bàn bấm «Lấy quyền» để sửa'
                  : 'Bấm «Tạm rời · bấm để mở lại» ở đầu đơn để sửa tiếp'),
    );
    return false;
  }

  String _lockHolderLabel(Map<String, dynamic>? data, {String? fallbackMessage}) {
    if (data != null) {
      final who = (data['lockedByDisplayName'] ?? data['LockedByDisplayName'] ?? '')
          .toString()
          .trim();
      final device =
          (data['lockedByDeviceName'] ?? data['LockedByDeviceName'] ?? '')
              .toString()
              .trim();
      if (who.isNotEmpty || device.isNotEmpty) {
        if (who.isEmpty) return device;
        if (device.isEmpty) return who;
        return '$who · $device';
      }
    }
    final msg = (fallbackMessage ?? '').trim();
    return msg.isNotEmpty ? msg : 'thu ngân khác';
  }

  /// Claim khóa, hoặc mở chỉ xem. null = user hủy.
  Future<({Map<String, dynamic>? lock, bool readOnly})?> _claimOrViewDraft(
    String orderId, {
    bool silentViewOnConflict = false,
  }) async {
    await _ensureDeviceReady();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    if (deviceId == null || deviceName == null) {
      return (lock: null, readOnly: false);
    }

    var res = await _api.lockPosSaleDraft(
      orderId,
      deviceId: deviceId,
      deviceName: deviceName,
      force: false,
    );
    if (res['isSuccess'] == true) {
      final data = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (_isLockedByAnotherDevice(data)) {
        return (lock: data, readOnly: true);
      }
      return (lock: data, readOnly: false);
    }

    if (res['statusCode'] == 409) {
      final data = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (silentViewOnConflict) {
        return (lock: data, readOnly: true);
      }
      final activelyHeld = _isLockActivelyHeldByOther(data);
      // Máy khác đang sửa → chỉ xem (không hỏi dialog).
      if (activelyHeld) {
        return (lock: data, readOnly: true);
      }
      // Bàn chờ / tạm rời — tự lấy quyền, không bảng xác nhận.
      res = await _api.lockPosSaleDraft(
        orderId,
        deviceId: deviceId,
        deviceName: deviceName,
        force: true,
      );
      if (res['isSuccess'] == true) {
        final forced = res['data'] is Map
            ? Map<String, dynamic>.from(res['data'] as Map)
            : null;
        _ignoreReadOnlyUntil = DateTime.now().add(const Duration(seconds: 20));
        return (lock: forced, readOnly: false);
      }
      NotificationOverlayManager().showError(
        title: 'Không lấy được quyền',
        message: res['message']?.toString() ??
            'Máy kia vẫn đang trong đơn — nhờ thoát về sơ đồ rồi thử lại',
      );
      return null;
    }

    NotificationOverlayManager().showError(
      title: 'Không khóa được đơn',
      message: res['message']?.toString() ?? 'Thử lại',
    );
    return null;
  }

  /// @deprecated path — giữ cho chỗ gọi cũ nếu còn.
  Future<Map<String, dynamic>?> _claimDraftLock(
    String orderId, {
    bool allowForcePrompt = true,
  }) async {
    final r = await _claimOrViewDraft(orderId);
    if (r == null || r.readOnly) return null;
    return r.lock;
  }

  Future<bool> _ensureCanEditActiveDraft() async {
    final orderId = _tab.draftOrderId;
    if (orderId == null || orderId.isEmpty) return true;
    // Vừa lấy quyền / mở bàn — tránh lock lại ngay gây 409 race.
    if (_ignoreReadOnlyUntil != null &&
        DateTime.now().isBefore(_ignoreReadOnlyUntil!) &&
        !_tab.draftReadOnly) {
      return true;
    }
    // Đã có quyền sửa (kể cả bàn) — heartbeat gia hạn TTL; không lock RPC mỗi lần add.
    if (!_tab.draftReadOnly) return true;

    await _ensureDeviceReady();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    if (deviceId == null || deviceName == null) return false;

    Future<Map<String, dynamic>> tryLock({required bool force}) =>
        _api.lockPosSaleDraft(
          orderId,
          deviceId: deviceId,
          deviceName: deviceName,
          force: force,
        );

    var res = await tryLock(force: false);
    if (!mounted) return false;
    if (res['isSuccess'] == true) {
      final data = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (_isLockedByAnotherDevice(data)) {
        // Khóa stale (tạm rời) — tự lấy quyền, không bắt về sơ đồ.
        if (!_isLockActivelyHeldByOther(data)) {
          res = await tryLock(force: true);
          if (!mounted) return false;
          if (res['isSuccess'] == true) {
            final forced = res['data'] is Map
                ? Map<String, dynamic>.from(res['data'] as Map)
                : null;
            if (!_isLockedByAnotherDevice(forced)) {
              _floorReleasedOrderIds.remove(orderId);
              setState(() {
                if (forced != null) _applyLockMetaFromMap(forced);
                _tab.draftReadOnly = false;
                _tab.lockedByLabel = null;
                _ignoreReadOnlyUntil =
                    DateTime.now().add(const Duration(seconds: 45));
              });
              return true;
            }
          }
        }
        setState(() {
          _applyLockMetaFromMap(data);
          _tab.draftReadOnly = true;
        });
        NotificationOverlayManager().showWarning(
          title: 'Chỉ xem',
          message: tr('Bàn đang mở trên ${_lockHolderLabel(data)} — không thể sửa'),
        );
        return false;
      }
      _floorReleasedOrderIds.remove(orderId);
      setState(() {
        _applyLockMetaFromMap(data);
        _tab.draftReadOnly = false;
        _tab.lockedByLabel = null;
        _ignoreReadOnlyUntil = DateTime.now().add(const Duration(seconds: 45));
      });
      return true;
    }

    if (res['statusCode'] != 409) {
      NotificationOverlayManager().showError(
        title: 'Không sửa được',
        message: res['message']?.toString() ?? 'Thử lại',
      );
      return false;
    }

    final data = res['data'] is Map
        ? Map<String, dynamic>.from(res['data'] as Map)
        : null;
    final holder = _tab.lockedByLabel ?? _lockHolderLabel(data);
    final activelyHeld = _isLockActivelyHeldByOther(data);

    // Bàn tạm rời / khóa cũ — tự force claim khi đã trong đơn bàn.
    if (_tab.isTableBound && !activelyHeld) {
      res = await tryLock(force: true);
      if (!mounted) return false;
      if (res['isSuccess'] == true) {
        final forced = res['data'] is Map
            ? Map<String, dynamic>.from(res['data'] as Map)
            : null;
        if (!_isLockedByAnotherDevice(forced)) {
          _floorReleasedOrderIds.remove(orderId);
          setState(() {
            if (forced != null) _applyLockMetaFromMap(forced);
            _tab.draftReadOnly = false;
            _tab.lockedByLabel = null;
            _ignoreReadOnlyUntil =
                DateTime.now().add(const Duration(seconds: 45));
          });
          return true;
        }
      }
    }

    setState(() {
      _tab.draftReadOnly = true;
      if (data != null) _applyLockMetaFromMap(data);
    });

    NotificationOverlayManager().showWarning(
      title: 'Chỉ xem',
      // Luôn nói máy nào đang giữ — trước đây giành khóa hụt chỉ báo «thử lại sau vài giây», thu ngân không biết vì sao.
      message: activelyHeld || holder.trim().isNotEmpty
          ? 'Bàn đang mở trên $holder — máy đó bấm «Thoát bàn» (hoặc về sơ đồ) rồi thử lại'
          : 'Không lấy được quyền sửa — thử lại sau vài giây',
    );
    return false;
  }

  /// Gia hạn / lấy khóa trước khi ghi đơn bàn — tránh 409 «không giữ được bàn».
  Future<bool> _ensureLockHeldForTableEdit(_SellInvoiceTab tab) async {
    if (!tab.isTableBound || tab.draftReadOnly) return !tab.draftReadOnly;
    final orderId = tab.draftOrderId;
    if (orderId == null || orderId.isEmpty) return true;
    if (_floorReleasedOrderIds.contains(orderId)) return false;
    if (identical(tab, _tab) &&
        _ignoreReadOnlyUntil != null &&
        DateTime.now().isBefore(_ignoreReadOnlyUntil!)) {
      return true;
    }

    await _ensureDeviceReady();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    if (deviceId == null || deviceName == null) return false;

    Future<Map<String, dynamic>> tryLock({required bool force}) =>
        _api.lockPosSaleDraft(
          orderId,
          deviceId: deviceId,
          deviceName: deviceName,
          force: force,
        );

    var res = await tryLock(force: false);
    if (!mounted) return false;
    if (res['isSuccess'] == true) {
      final data = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (_isLockedByAnotherDevice(data)) {
        if (!_isLockActivelyHeldByOther(data)) {
          res = await tryLock(force: true);
          if (!mounted || res['isSuccess'] != true) return false;
          final forced = res['data'] is Map
              ? Map<String, dynamic>.from(res['data'] as Map)
              : null;
          if (_isLockedByAnotherDevice(forced)) return false;
          if (identical(tab, _tab)) {
            _floorReleasedOrderIds.remove(orderId);
            setState(() {
              if (forced != null) _applyLockMetaFromMap(forced, tab: tab);
              tab.draftReadOnly = false;
              tab.lockedByLabel = null;
              _ignoreReadOnlyUntil =
                  DateTime.now().add(const Duration(seconds: 45));
            });
          } else {
            if (forced != null) _applyLockMetaFromMap(forced, tab: tab);
            tab.draftReadOnly = false;
            tab.lockedByLabel = null;
          }
          return true;
        }
        return false;
      }
      if (identical(tab, _tab)) {
        _floorReleasedOrderIds.remove(orderId);
        setState(() {
          _applyLockMetaFromMap(data, tab: tab);
          tab.draftReadOnly = false;
          tab.lockedByLabel = null;
          _ignoreReadOnlyUntil =
              DateTime.now().add(const Duration(seconds: 45));
        });
      } else {
        _applyLockMetaFromMap(data, tab: tab);
        tab.draftReadOnly = false;
        tab.lockedByLabel = null;
      }
      return true;
    }

    if (res['statusCode'] == 409 && !_isLockActivelyHeldByOther(
          res['data'] is Map
              ? Map<String, dynamic>.from(res['data'] as Map)
              : null,
        )) {
      res = await tryLock(force: true);
      if (!mounted || res['isSuccess'] != true) return false;
      final forced = res['data'] is Map
          ? Map<String, dynamic>.from(res['data'] as Map)
          : null;
      if (_isLockedByAnotherDevice(forced)) return false;
      if (identical(tab, _tab)) {
        _floorReleasedOrderIds.remove(orderId);
        setState(() {
          if (forced != null) _applyLockMetaFromMap(forced, tab: tab);
          tab.draftReadOnly = false;
          tab.lockedByLabel = null;
          _ignoreReadOnlyUntil =
              DateTime.now().add(const Duration(seconds: 45));
        });
      } else {
        if (forced != null) _applyLockMetaFromMap(forced, tab: tab);
        tab.draftReadOnly = false;
        tab.lockedByLabel = null;
      }
      return true;
    }
    return false;
  }

  /// [forceTake]: true = cướp khóa (Lấy quyền). false = chỉ gia hạn nếu đang giữ.
  /// [quiet]: true = không toast lỗi (autosave retry dùng forceTake: false).
  Future<bool> _forceClaimActiveDraft({
    bool quiet = false,
    bool forceTake = true,
    bool restartSync = true,
  }) async {
    final orderId = _tab.draftOrderId;
    if (orderId == null || orderId.isEmpty) {
      setState(() {
        _tab.draftReadOnly = false;
        _tab.lockedByLabel = null;
      });
      return true;
    }
    await _ensureDeviceReady();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    if (deviceId == null || deviceName == null) return false;

    // Không hiện bảng «Lấy quyền» — claim thẳng; lỗi thì toast.

    final res = await _api.lockPosSaleDraft(
      orderId,
      deviceId: deviceId,
      deviceName: deviceName,
      force: forceTake,
    );
    if (!mounted) return false;
    if (res['isSuccess'] != true) {
      if (res['data'] is Map) {
        _applyLockMetaFromMap(
          Map<String, dynamic>.from(res['data'] as Map),
        );
      }
      if (!quiet) {
        final activelyHeld = res['statusCode'] == 409 &&
            _isLockActivelyHeldByOther(
              res['data'] is Map
                  ? Map<String, dynamic>.from(res['data'] as Map)
                  : null,
            );
        NotificationOverlayManager().showError(
          title: 'Không lấy được quyền',
          message: res['message']?.toString() ??
              (activelyHeld
                  ? 'Máy kia vẫn đang trong đơn — chờ về sơ đồ bàn'
                  : 'Thử lại sau vài giây'),
        );
      }
      return false;
    }
    _floorReleasedOrderIds.remove(orderId);
    setState(() {
      _applyLockMetaFromMap(
        res['data'] is Map
            ? Map<String, dynamic>.from(res['data'] as Map)
            : null,
      );
      _tab.draftReadOnly = false;
      _tab.lockedByLabel = null;
      _ignoreReadOnlyUntil = DateTime.now().add(const Duration(seconds: 45));
    });
    if (restartSync) {
      _restartDraftLockHeartbeat();
    }
    if (_tab.localDirty &&
        _tab.cart.isNotEmpty &&
        restartSync) {
      unawaited(_persistDraftAutosave(forTab: _tab, showLockError: true));
    }
    return true;
  }

  Future<bool> _unlockDraftQuietly(String? orderId) async {
    if (orderId == null || orderId.isEmpty) return true;
    await _ensureDeviceReady();
    final deviceId = _posDeviceId;
    final deviceName = _posDeviceName;
    if (deviceId == null || deviceName == null) return false;
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        final res = await _api.unlockPosSaleDraft(
          orderId,
          deviceId: deviceId,
          deviceName: deviceName,
          timeout: const Duration(seconds: 5),
        );
        if (res['isSuccess'] == true) return true;
      } catch (_) {}
      if (attempt < 4) {
        await Future<void>.delayed(Duration(milliseconds: 120 * (attempt + 1)));
      }
    }
    return false;
  }

  void _stopDraftLockHeartbeat() {
    _draftLockHeartbeat?.cancel();
    _draftLockHeartbeat = null;
  }

  /// Bắt đầu vòng sync nếu chưa chạy. Không restart (tránh bão request mỗi lần autosave).
  void _ensureDraftSyncLoop() {
    final hasDraft = _tabs.any(
        (t) => t.draftOrderId != null && t.draftOrderId!.isNotEmpty);
    if (!hasDraft) {
      _stopDraftLockHeartbeat();
      return;
    }
    if (_draftLockHeartbeat != null) return;
    // SignalR connected → poll 10s; mất WS → 4s fallback. PosFloorChanged sync sớm hơn.
    final connected = SignalRService().isConnected;
    final poll =
        connected ? const Duration(seconds: 10) : const Duration(seconds: 4);
    _draftLockHeartbeat = Timer.periodic(poll, (_) {
      if (SignalRService().isConnected != connected) {
        _stopDraftLockHeartbeat();
        _ensureDraftSyncLoop();
      }
      // App chạy nền / màn bán bị ẩn sau tab khác: không gọi máy chủ mỗi 4–10 giây (mở lại app tự đồng bộ ngay).
      if (!_pollsActive) return;
      unawaited(_syncHeldDraftTabs());
    });
  }

  /// Restart có chủ đích (đổi tab / mở draft) — kèm 1 lần sync ngay.
  void _restartDraftLockHeartbeat() {
    _stopDraftLockHeartbeat();
    _ensureDraftSyncLoop();
    unawaited(_syncHeldDraftTabs());
  }

  void _markTabDirty(_SellInvoiceTab tab) {
    tab.localDirty = true;
    tab.cartEpoch++;
  }

  void _playSellPickClick() {
    unawaited(SystemSound.play(SystemSoundType.click));
  }

  /// Hủy timer autosave và đợi lần đang chạy xong — dùng trước thanh toán / giữ đơn /
  /// thao tác ghi đè draft để tránh PUT chồng → 500 serialization.
  Future<bool> _awaitDraftAutosaveIdle({
    int maxTicks = 150,
    Duration tick = const Duration(milliseconds: 80),
    String busyTitle = 'Đang lưu đơn',
    String? busyMessage,
    bool notifyBusy = true,
  }) async {
    _draftAutosavePending.remove(_tab);
    for (var i = 0; i < maxTicks && _autosavingDraft; i++) {
      await Future<void>.delayed(tick);
    }
    if (_autosavingDraft) {
      if (notifyBusy && mounted) {
        NotificationOverlayManager().showWarning(
          title: busyTitle,
          message: tr(busyMessage ?? 'Đợi lưu xong rồi thử lại'),
        );
      }
      return false;
    }
    return true;
  }

  /// [delay]: ghi chú / text dài hơn; SL / thêm hàng ngắn hơn.
  void _scheduleDraftAutosave({
    Duration delay = const Duration(milliseconds: 700),
    _SellInvoiceTab? forTab,
  }) {
    if (_checkingOut || _parking) return;
    final tab = forTab ?? _tab;
    // Máy khác giữ khóa — không tự bỏ readOnly để ghi đè.
    if (tab.draftReadOnly) return;
    _markTabDirty(tab);
    // Giỏ trống + có draftId: vẫn lưu để xóa dòng trên server.
    if (tab.cart.isEmpty &&
        (tab.draftOrderId == null || tab.draftOrderId!.isEmpty)) {
      tab.localDirty = false;
      return;
    }
    // Đang autosave: vẫn xếp lịch lần sau — tránh mất dirty (vd. sau báo bếp).
    _draftAutosavePending[tab] = true;
    _armDraftAutosaveFlush(delay);
  }

  /// Hẹn lượt lưu chung cho mọi tab đang chờ. [keepEarlier]: lượt thử lại (giãn tới 30 giây) không được đẩy lùi
  /// lượt lưu sớm hơn của tab khác vừa sửa.
  void _armDraftAutosaveFlush(Duration delay, {bool keepEarlier = false}) {
    final due = DateTime.now().add(delay);
    if (keepEarlier &&
        _draftAutosaveTimer?.isActive == true &&
        _draftAutosaveDueAt != null &&
        !_draftAutosaveDueAt!.isAfter(due)) {
      return;
    }
    _draftAutosaveTimer?.cancel();
    _draftAutosaveDueAt = due;
    _draftAutosaveTimer = Timer(delay, () => unawaited(_flushDraftAutosavePending()));
  }

  /// Lưu lần lượt mọi tab đang chờ (tab đang mở trước). Đang lưu / thanh toán / giữ đơn → dời lại, không bỏ tab nào.
  Future<void> _flushDraftAutosavePending() async {
    if (!mounted || _draftAutosavePending.isEmpty) return;
    // Đang báo bếp: không tự lưu chen giữa lúc máy chủ chốt SL gửi bếp (SL lên máy chủ lệch SL đã chốt báo).
    if (_draftAutosaveFlushing || _autosavingDraft || _checkingOut || _parking || _suspendDraftAutosave ||
        _kitchenSending) {
      _armDraftAutosaveFlush(const Duration(milliseconds: 280), keepEarlier: true);
      return;
    }
    _draftAutosaveFlushing = true;
    try {
      final active = _tab;
      final entries = _draftAutosavePending.entries.toList()
        ..sort((a, b) => (identical(a.key, active) ? 0 : 1) - (identical(b.key, active) ? 0 : 1));
      _draftAutosavePending.clear();
      for (var i = 0; i < entries.length; i++) {
        if (!mounted) return;
        final tab = entries[i].key;
        if (!_tabs.contains(tab) || !tab.localDirty || tab.draftReadOnly) continue;
        if (_autosavingDraft || _checkingOut || _parking || _suspendDraftAutosave || _kitchenSending) {
          for (final e in entries.skip(i)) {
            _draftAutosavePending[e.key] = (_draftAutosavePending[e.key] ?? false) || e.value;
          }
          _armDraftAutosaveFlush(const Duration(milliseconds: 280), keepEarlier: true);
          return;
        }
        // Đơn bàn: phải retry-on-conflict + báo lỗi, không thì lưu thất bại âm thầm
        // sau khi vừa Lấy quyền (409) → món mới add vào coi như "tự động mất".
        // Lấy quyền lại chỉ làm được cho tab đang mở (_forceClaimActiveDraft nhắm tab đang mở).
        final userEdit = entries[i].value && tab.isTableBound;
        await _persistDraftAutosave(
          forTab: tab,
          showLockError: userEdit,
          retryOnConflict: userEdit && identical(tab, _tab),
        );
      }
    } finally {
      _draftAutosaveFlushing = false;
    }
  }

  /// Tab còn sửa chưa lên máy chủ mà không còn lượt lưu nào hẹn (bị hủy khi đổi / đóng tab, thanh toán HĐ khác…)
  /// → hẹn lại. Gọi từ vòng đồng bộ.
  void _requeueDirtyDraftTabs() {
    if (!mounted || !_serverReachable) return;
    if (_draftAutosaveTimer?.isActive == true || _autosavingDraft || _draftAutosaveFlushing) return;
    for (final t in _tabs) {
      if (!t.localDirty || t.draftReadOnly) continue;
      final oid = t.draftOrderId ?? '';
      if (t.cart.isEmpty && oid.isEmpty) continue;
      if (oid.isNotEmpty && _floorReleasedOrderIds.contains(oid)) continue;
      _draftAutosavePending.putIfAbsent(t, () => false);
    }
    if (_draftAutosavePending.isEmpty) return;
    final ms = (280 * (1 << _draftSaveFailStreak)).clamp(280, 30000);
    _armDraftAutosaveFlush(Duration(milliseconds: ms), keepEarlier: true);
  }

  bool _autosaveLockRetrying = false;

  /// Số lần tự lưu đơn tạm thất bại liên tiếp — giãn lần thử lại (280ms → tối đa 30s) để máy chủ lỗi
  /// không bị dội hàng trăm PUT mỗi phút. Lưu được là về 0.
  int _draftSaveFailStreak = 0;


  // ── Mất mạng: giữ giỏ, báo bếp offline, thanh toán offline ─────────────────

  bool get _serverReachable => PosNetworkMonitor.instance.reachable.value;

  void _onReachabilityChanged() {
    if (!mounted) return;
    if (_serverReachable) {
      // Bàn mở offline đang cất: giữ bản trên máy để dịch vụ đẩy nền (mở bàn trên máy chủ + lưu món).
      for (final t in _offlineTableTabs.values) {
        t.offlineSnapFp = null;
        _snapshotTabOffline(t);
      }
      _offlineTableTabs.clear();
      // Bàn đang mở offline trên màn: mở trên máy chủ rồi lưu món.
      if (PosOfflineService.isOfflineSession(_tab.resourceSessionId)) {
        final t = _tab;
        unawaited(() async {
          if (await _promoteOfflineTable(t) && t.cart.isNotEmpty) await _persistDraftAutosave(forTab: t);
        }());
      }
      // Có mạng lại: lưu các giỏ đang giữ trên máy → bỏ bản giữ khi lưu xong.
      for (final t in _tabs) {
        if (t.localDirty && t.cart.isNotEmpty) {
          unawaited(_persistDraftAutosave(forTab: t));
        }
      }
      unawaited(PosOfflineService.instance.syncAll());
    }
    setState(() {});
  }

  /// Tab bàn còn phần sửa chưa lên máy chủ (sửa lúc mất mạng / lúc máy chủ lỗi — có bản giữ trên máy).
  bool _hasUnsavedHeldCart(_SellInvoiceTab tab) =>
      tab.isTableBound &&
      tab.localDirty &&
      tab.cart.isNotEmpty &&
      (tab.draftOrderId ?? '').isNotEmpty &&
      PosOfflineService.instance.hasCart(tab.localKey);

  bool _offlineLockRetrying = false;

  /// Có mạng lại mà giỏ giữ trên máy không lưu được vì bàn đang mở trên máy khác. Trước đây tab kẹt «Đang mở trên
  /// máy khác» + băng «đang gửi 1 giỏ…» mãi, không báo xung đột, máy kia thoát bàn rồi vẫn không gửi — phải chạm sửa.
  /// Giờ hỏi trạng thái khóa: còn bị giữ → báo rõ (giỏ chưa lưu, bàn đang mở trên máy nào) kèm giỏ máy chủ và phần
  /// chưa lưu; máy kia đã nhả / hết hạn / thôi gia hạn → lấy bàn rồi lưu (máy chủ gộp 3 chiều theo bản nền, không
  /// mất món máy kia vừa thêm).
  Future<void> _retryOfflineCartsBlockedByLock() async {
    if (!mounted || _offlineLockRetrying || !_serverReachable) return;
    if (_autosavingDraft || _checkingOut || _parking || _suspendDraftAutosave || _kitchenSending) return;
    final now = DateTime.now();
    final due = _tabs
        .where((t) =>
            _hasUnsavedHeldCart(t) &&
            (t.offlineLockCheckedAt == null || !now.isBefore(t.offlineLockCheckedAt!)))
        .toList();
    if (due.isEmpty) return;
    _offlineLockRetrying = true;
    try {
      for (final tab in due) {
        if (!mounted || !_serverReachable || !_hasUnsavedHeldCart(tab)) continue;
        if (_autosavingDraft || _checkingOut || _parking || _suspendDraftAutosave) return;
        tab.offlineLockCheckedAt = DateTime.now().add(const Duration(seconds: 3));
        final data = await _fetchDraftOrderJson(tab.draftOrderId!);
        if (!mounted) return;
        if (data == null) continue;
        final status = (data['status'] ?? data['Status'])?.toString();
        if (status != null && status != 'Draft') {
          // Máy kia đã thanh toán / đóng bàn trong lúc máy này chờ: báo món sửa lúc mất mạng chưa vào hóa đơn, rồi
          // đối chiếu như thường (làm trống tab).
          final unsaved = PosOfflineCartLock.unsavedExtras([
            for (final l in tab.cart)
              (productId: l.product.id, variantId: l.variantId, note: l.lineNote, name: l.product.name, qty: l.qty),
          ], tab.serverBaseLines);
          if (unsaved.isNotEmpty) {
            NotificationOverlayManager().showWarning(
              title: 'Món chưa vào hóa đơn',
              message: tr('${_offlineCartPlace(tab)} đã thanh toán / đóng trên máy khác. Món gọi lúc mất mạng chưa '
                  'được thu: ${PosOfflineCartLock.describe(unsaved)}'),
            );
          }
          final key = tab.localKey;
          PosOfflineService.instance.setCartBlocked(key, null);
          if (await _reconcileDraftTabAgainstServer(tab)) {
            unawaited(PosOfflineService.instance.removeCart(key));
          }
          if (!mounted) return;
          continue;
        }
        if (_isLockActivelyHeldByOther(data)) {
          final holder = _lockHolderLabel(data);
          setState(() {
            tab.draftReadOnly = true;
            tab.lockedByLabel = holder;
          });
          _noteOfflineCartBlocked(tab, data, holder);
          continue;
        }
        // Máy kia đã thoát bàn / hết hạn giữ / mất mạng thôi gia hạn → giữ bàn rồi lưu (lấy lại như «Lấy quyền»
        // khi máy kia không còn gia hạn).
        setState(() {
          tab.draftReadOnly = false;
          tab.lockedByLabel = null;
        });
        final ok = await _persistDraftAutosave(forTab: tab);
        if (!mounted) return;
        if (ok) {
          final wasBlocked = tab.offlineLockNotifiedFor != null;
          tab.offlineLockNotifiedFor = null;
          PosOfflineService.instance.setCartBlocked(tab.localKey, null);
          if (wasBlocked) {
            NotificationOverlayManager().showSuccess(
              title: 'Đã lưu giỏ ${_offlineCartPlace(tab)}',
              message: tr('Máy kia đã thoát bàn — món thêm lúc mất mạng đã gửi lên máy chủ, gộp với món máy kia đã thêm.'),
            );
          }
        } else {
          // Không giữ được bàn (máy kia vừa vào lại, thiếu quyền lấy bàn…) → giãn nhịp thử.
          tab.offlineLockCheckedAt = DateTime.now().add(const Duration(seconds: 12));
          if (_isLockedByAnotherDevice(data) && mounted) {
            final holder = _lockHolderLabel(data);
            setState(() {
              tab.draftReadOnly = true;
              tab.lockedByLabel = holder;
            });
            _noteOfflineCartBlocked(tab, data, holder);
          }
        }
      }
    } finally {
      _offlineLockRetrying = false;
    }
  }

  String _offlineCartPlace(_SellInvoiceTab tab) => tab.serviceResourceName != null || tab.serviceAreaName != null
      ? formatPosTableLabel(areaName: tab.serviceAreaName, tableName: tab.serviceResourceName)
      : (tab.draftOrderNo ?? tr('Đơn'));

  /// Báo giỏ chưa lưu bị chặn: băng trạng thái (luôn) + hộp thoại liệt kê giỏ máy chủ và phần chưa lưu (một lần mỗi
  /// máy giữ bàn).
  void _noteOfflineCartBlocked(_SellInvoiceTab tab, Map<String, dynamic> orderJson, String holder) {
    final place = _offlineCartPlace(tab);
    PosOfflineService.instance.setCartBlocked(tab.localKey, '$place đang mở trên $holder');
    if (tab.offlineLockNotifiedFor == holder || !mounted) return;
    tab.offlineLockNotifiedFor = holder;
    final unsaved = PosOfflineCartLock.unsavedExtras([
      for (final l in tab.cart)
        (productId: l.product.id, variantId: l.variantId, note: l.lineNote, name: l.product.name, qty: l.qty),
    ], tab.serverBaseLines);
    List<({String name, double qty})> server;
    try {
      server = [
        for (final l in PosSaleOrder.fromJson(orderJson).lines) (name: l.productName, qty: l.qty),
      ];
    } catch (_) {
      server = const [];
    }
    final unsavedText = unsaved.isEmpty
        ? tr('đổi số lượng / ghi chú (không có món mới)')
        : PosOfflineCartLock.describe(unsaved);
    final serverText = server.isEmpty ? tr('chưa có món') : PosOfflineCartLock.describe(server, max: 10);
    unawaited(showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Giỏ chưa lưu lên máy chủ')),
        content: SingleChildScrollView(
          child: Text(tr('$place đang mở trên $holder — máy chủ không cho lưu đè.\n\n'
              'Chưa lưu (sửa lúc mất mạng): $unsavedText\n\n'
              'Trên máy chủ hiện có: $serverText\n\n'
              'Máy này tự gửi phần chưa lưu khi máy đó thoát bàn hoặc hết hạn giữ bàn — món hai máy cùng giữ, '
              'không mất món.')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đã hiểu'))),
        ],
      ),
    ));
  }

  /// Giỏ chưa lưu được lên máy chủ → ghi xuống bộ nhớ bền trên máy (mở lại app / văng app vẫn còn).
  void _snapshotTabOffline(_SellInvoiceTab tab) {
    if (tab.cart.isEmpty) {
      unawaited(PosOfflineService.instance.removeCart(tab.localKey));
      return;
    }
    final fp = _cartSyncFingerprint(tab);
    if (fp == tab.offlineSnapFp) return;
    tab.offlineSnapFp = fp;
    unawaited(PosOfflineService.instance.saveCart(tab.localKey, {
      'draftOrderId': tab.draftOrderId,
      'tableLabel': formatPosTableLabel(
        areaName: tab.serviceAreaName,
        tableName: tab.serviceResourceName,
      ),
      'lines': tab.cart.length,
      'body': _buildSaleBodyFor(tab, complete: false),
      // Dạng đơn (như máy chủ trả) — mở lại app lúc vẫn mất mạng dựng lại giỏ từ đây.
      'order': _offlineOrderJson(tab),
      if (PosOfflineService.isOfflineSession(tab.resourceSessionId) && tab.serviceResourceId != null)
        'offlineTable': {
          'resourceId': tab.serviceResourceId,
          'guests': tab.tableGuestCount,
          'label': formatPosTableLabel(areaName: tab.serviceAreaName, tableName: tab.serviceResourceName),
        },
    }));
  }

  Map<String, dynamic> _offlineOrderJson(_SellInvoiceTab tab) => {
        'id': '',
        'orderNo': '',
        'status': 'Draft',
        'discount': tab.discount,
        'surchargeAmount': tab.surchargeAmount,
        'deliveryFee': tab.deliveryFee,
        'note': tab.note,
        'customerName': tab.customer?.name,
        if (tab.priceListId != null) 'priceListId': tab.priceListId,
        if (tab.priceListLabel != null) 'priceListName': tab.priceListLabel,
        'serviceResourceId': tab.serviceResourceId,
        'serviceResourceName': tab.serviceResourceName,
        'serviceAreaName': tab.serviceAreaName,
        'serviceStartedAt': tab.serviceStartedAt?.toUtc().toIso8601String(),
        'lines': [
          for (final l in tab.cart)
            {
              'productId': l.product.id,
              'productName': l.product.name,
              if (l.variantId != null) 'variantId': l.variantId,
              'unitName': l.unitLabel,
              'qty': l.qty,
              'unitPrice': l.unitPrice,
              'discountAmount': l.discountAmount,
              'lineTotal': l.lineTotal,
              'lineNote': l.lineNote,
              'kitchenSentQty': l.kitchenSentQty,
              if (l.kitchenSentContent != null) 'kitchenSentContent': l.kitchenSentContent,
              if (l.kitchenRound > 0) 'kitchenRound': l.kitchenRound,
              if (l.toppings.isNotEmpty)
                'toppingsJson': jsonEncode(l.toppings.map((t) => t.toJson()).toList()),
            },
        ],
      };

  /// App bị tắt lúc còn mất mạng: dựng lại bàn offline từ bản giữ trên máy (danh mục món lưu trên máy).
  /// Thiếu món nào (không có trong danh mục máy) → không mở, giữ nguyên bản cũ để có mạng tự lưu đủ.
  Future<bool> _restoreOfflineTableTab(
    String rid,
    Map<String, dynamic> held,
    Map<String, dynamic>? snap,
  ) async {
    final raw = snap?['order'];
    if (raw is! Map) return false;
    final orderJson = Map<String, dynamic>.from(raw);
    final order = PosSaleOrder.fromJson(orderJson);
    final want = order.lines.where((l) => l.productId.isNotEmpty).length;
    final sid = held['sessionId']?.toString();
    final tab = _SellInvoiceTab(id: _tab.id);
    tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
    tab.sellerEmployeeId = _defaultSellerEmployeeId;
    tab.localKey = held['cartKey']?.toString() ?? tab.localKey;
    tab.serviceResourceId = rid;
    tab.resourceSessionId = sid;
    tab.serviceResourceName = held['name']?.toString();
    tab.serviceAreaName = held['area']?.toString();
    tab.serviceStartedAt = DateTime.tryParse(held['startedAt']?.toString() ?? '')?.toUtc();
    final guests = (held['guests'] as num?)?.toInt() ?? 0;
    if (guests > 0) tab.tableGuestCount = guests;
    try {
      await _hydrateTabCartFromOrder(tab, order, readOnly: false, force: true);
    } catch (_) {
      return false;
    }
    if (!mounted) return true;
    if (tab.cart.length < want) {
      for (final c in tab.cart) {
        c.dispose();
      }
      return false;
    }
    _parkCurrentTabForSwitch(rid);
    setState(() {
      tab.draftOrderId = null;
      tab.draftOrderNo = null;
      tab.resourceSessionId = sid;
      tab.serverLineCount = 0;
      tab.localDirty = false;
      tab.draftReadOnly = false;
      tab.offlineSnapFp = _cartSyncFingerprint(tab);
      _tabs[_activeTab] = tab;
      _syncPaidAmount();
      _showSellAfterAttach();
    });
    _suspendDraftAutosave = false;
    _refreshTimedLineQtys();
    _scheduleCustomerDisplayPublish(delayMs: 50);
    NotificationOverlayManager().showSuccess(
      title: 'Đã mở lại ${formatPosTableLabel(areaName: tab.serviceAreaName, tableName: tab.serviceResourceName)}',
      message: tr('Giỏ bàn mở lúc mất mạng khôi phục từ bản giữ trên máy (${tab.cart.length} món)'),
    );
    return true;
  }

  /// Chuyển sang bàn khác: cất bàn mở offline (còn món) để bấm lại vào tiếp; bàn máy chủ sửa lúc mất mạng
  /// → giữ bản trên máy, có mạng dịch vụ tự lưu lên.
  void _parkCurrentTabForSwitch(String? nextResourceId) {
    final t = _tab;
    final cur = t.serviceResourceId;
    if (cur == null || cur.isEmpty) return;
    if (nextResourceId != null && cur.toLowerCase() == nextResourceId.toLowerCase()) return;
    final off = PosOfflineService.instance;
    if (PosOfflineService.isOfflineSession(t.resourceSessionId)) {
      if (t.cart.isEmpty) {
        unawaited(off.clearTable(cur));
        unawaited(off.removeCart(t.localKey));
      } else {
        t.offlineSnapFp = null;
        _snapshotTabOffline(t);
        _offlineTableTabs[cur.toLowerCase()] = t;
      }
    } else if (!_serverReachable && t.cart.isNotEmpty && t.localDirty) {
      t.offlineSnapFp = null;
      _snapshotTabOffline(t);
    } else {
      return;
    }
    final fresh = _SellInvoiceTab(id: t.id);
    fresh.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
    fresh.sellerEmployeeId = _defaultSellerEmployeeId;
    _tabs[_activeTab] = fresh;
  }

  void _showSellAfterAttach() {
    _floorMapVisible = false;
    _catalogPaneKept = true;
    _mobileSellKept = true;
    _tabletPaymentStage = false;
    _mobileProductPickerOpen = false;
    _tableAttachBusy = false;
  }

  /// Sơ đồ khi mất mạng. Trả true nếu đã xử lý xong.
  Future<bool> _attachFloorResultOffline(Map<String, dynamic> result) async {
    final rid = result['resourceId']?.toString() ?? '';
    if (rid.isEmpty) return false;
    final key = rid.toLowerCase();
    final off = PosOfflineService.instance;
    final offlineOpen = result['offlineOpen'] == true;
    // Bàn đang mở trên tab hiện tại → hiện lại (kể cả đơn máy chủ mở trước lúc mất mạng).
    if ((_tab.serviceResourceId ?? '').toLowerCase() == key &&
        (_tab.cart.isNotEmpty || offlineOpen || (_tab.draftOrderId ?? '').isNotEmpty)) {
      final did = _tab.draftOrderId;
      final editable = did == null || did.isEmpty || did == _lastLeftEditableDraftId;
      // Bàn offline đang trên màn mà mất dấu giữ bàn (vd về sơ đồ lúc giỏ trống) → giữ lại.
      final sidNow = _tab.resourceSessionId;
      if (PosOfflineService.isOfflineSession(sidNow) && off.offlineTable(rid) == null) {
        await off.markTable(rid, {
          'sessionId': sidNow,
          'name': _tab.serviceResourceName,
          'area': _tab.serviceAreaName,
          'startedAt': (_tab.serviceStartedAt ?? DateTime.now().toUtc()).toIso8601String(),
          'guests': _tab.tableGuestCount,
          'cartKey': _tab.localKey,
        });
        if (!mounted) return true;
      }
      if (did != null && editable) _floorReleasedOrderIds.remove(did);
      setState(() {
        if (editable) _tab.draftReadOnly = false;
        _showSellAfterAttach();
      });
      _suspendDraftAutosave = false;
      _scheduleCustomerDisplayPublish(delayMs: 50);
      return true;
    }
    if (!offlineOpen) {
      if (_serverReachable) return false;
      NotificationOverlayManager().showError(
        title: 'Mất mạng — chưa mở được bàn này',
        message: tr('Bàn đang có đơn trên máy chủ — cần có mạng để mở. Bàn trống vẫn mở được khi máy đã bật bán offline.'),
      );
      return true;
    }
    final sid = result['sessionId']?.toString() ?? '';
    final stashed = _offlineTableTabs[key];
    final held = off.offlineTable(rid);
    if (stashed == null && held != null) {
      final cartKey = held['cartKey']?.toString();
      if (off.hasCart(cartKey)) {
        // Bàn mở offline trước khi mở lại app: dựng lại giỏ từ bản giữ trên máy.
        if (await _restoreOfflineTableTab(rid, held, off.cartSnapshot(cartKey))) return true;
        if (!mounted) return true;
        NotificationOverlayManager().showWarning(
          title: 'Bàn đang giữ trên máy',
          message: tr('Bàn mở lúc mất mạng trước khi mở lại app — giỏ đã giữ trên máy, có mạng sẽ tự lưu lên máy chủ rồi mở lại bàn.'),
        );
        return true;
      }
      await off.clearTable(rid);
    }
    _parkCurrentTabForSwitch(rid);
    // Bàn offline luôn dùng tab riêng — không gắn vào HĐ bán lẻ (TMP…) đang có đơn tạm trên máy chủ.
    if ((_tab.serviceResourceId ?? '').isEmpty &&
        ((_tab.draftOrderId ?? '').isNotEmpty || _tab.cart.isNotEmpty)) {
      if (_tab.cart.isNotEmpty && _tab.localDirty) {
        _tab.offlineSnapFp = null;
        _snapshotTabOffline(_tab);
      }
      final fresh = _SellInvoiceTab(id: _tab.id);
      fresh.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
      fresh.sellerEmployeeId = _defaultSellerEmployeeId;
      _tabs[_activeTab] = fresh;
    }
    if (stashed != null) {
      _offlineTableTabs.remove(key);
      setState(() {
        _tabs[_activeTab] = stashed;
        _syncPaidAmount();
        _showSellAfterAttach();
      });
      _suspendDraftAutosave = false;
      _refreshTimedLineQtys();
      _scheduleCustomerDisplayPublish(delayMs: 50);
      return true;
    }
    final guestRaw = result['guestCount'];
    final guests = guestRaw is num ? guestRaw.toInt() : int.tryParse('$guestRaw') ?? 1;
    final startedAt = parsePosApiUtc(result['startedAt']?.toString()) ?? DateTime.now().toUtc();
    setState(() {
      _tab.serviceResourceId = rid;
      _tab.resourceSessionId = sid;
      _tab.serviceResourceName = result['resourceName']?.toString();
      _tab.serviceAreaName = result['areaName']?.toString();
      _tab.serviceStartedAt = startedAt;
      if (guests > 0) _tab.tableGuestCount = guests;
      _showSellAfterAttach();
    });
    _suspendDraftAutosave = false;
    await off.markTable(rid, {
      'sessionId': sid,
      'name': _tab.serviceResourceName,
      'area': _tab.serviceAreaName,
      'startedAt': startedAt.toIso8601String(),
      'guests': guests,
      'cartKey': _tab.localKey,
    });
    NotificationOverlayManager().showWarning(
      title: 'Mở bàn offline: ${formatPosTableLabel(areaName: _tab.serviceAreaName, tableName: _tab.serviceResourceName)}',
      message: tr('Có mạng sẽ tự mở bàn trên máy chủ và lưu món. Mất mạng chỉ thu tiền mặt.'),
    );
    _refreshTimedLineQtys();
    _scheduleCustomerDisplayPublish(delayMs: 50);
    return true;
  }

  /// Có mạng lại: mở bàn (đã mở offline) trên máy chủ — chỉ khi bàn còn trống. Máy khác đã mở bàn đó →
  /// giỏ lưu thành hóa đơn thứ 2 trên cùng bàn, không gộp đè đơn của máy kia.
  /// Trả true khi tab đã có phiên thật trên máy chủ.
  Future<bool> _promoteOfflineTable(_SellInvoiceTab tab) async {
    if (!PosOfflineService.isOfflineSession(tab.resourceSessionId)) return true;
    final rid = tab.serviceResourceId;
    if (_promotingOfflineTable || !_serverReachable || rid == null || rid.isEmpty) return false;
    _promotingOfflineTable = true;
    final off = PosOfflineService.instance;
    try {
      final res = await off.openOfflineTableOnServer(rid, guestCount: tab.tableGuestCount);
      if (!mounted || PosOfflineService.isConnectionFailure(res)) return false;
      if (!PosOfflineService.isOfflineSession(tab.resourceSessionId)) return true;
      final label = formatPosTableLabel(areaName: tab.serviceAreaName, tableName: tab.serviceResourceName);
      if (res['isSuccess'] == true && res['data'] is Map) {
        final d = res['data'] as Map;
        setState(() {
          tab.resourceSessionId = d['sessionId']?.toString();
          final oid = d['saleOrderId']?.toString();
          if (oid != null && oid.isNotEmpty) {
            tab.draftOrderId = oid;
            tab.draftOrderNo = d['orderNo']?.toString() ?? tab.draftOrderNo;
          }
          tab.draftReadOnly = false;
          if (tab.cart.isNotEmpty) tab.localDirty = true;
        });
        await off.clearTable(rid);
        NotificationOverlayManager().showSuccess(
          title: 'Đã mở $label trên máy chủ',
          message: tr('Bàn mở lúc mất mạng đã đồng bộ — đang lưu món'),
        );
        return true;
      }
      final hadCart = tab.cart.isNotEmpty;
      String? orderNo;
      if (hadCart) {
        final created = await _api.createPosSale(
            PosOfflineService.conflictDraftBody(_buildSaleBodyFor(tab, complete: false), label));
        if (!mounted) return false;
        if (created['isSuccess'] != true) {
          if (!PosOfflineService.isConnectionFailure(created)) {
            NotificationOverlayManager().showError(
              title: 'Không lưu được giỏ của $label',
              message: created['message']?.toString() ?? 'Máy chủ từ chối',
            );
          }
          return false;
        }
        final cd = created['data'];
        orderNo = cd is Map ? cd['orderNo']?.toString() : null;
      }
      await off.clearTable(rid);
      unawaited(off.removeCart(tab.localKey));
      tab.offlineSnapFp = null;
      if (!mounted) return false;
      setState(() {
        tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
        tab.sellerEmployeeId = _defaultSellerEmployeeId;
        if (identical(tab, _tab)) {
          _syncPaidAmount();
          if (_useFloorAsPrimary) _floorMapVisible = true;
        }
      });
      NotificationOverlayManager().showWarning(
        title: '$label đã có khách ở máy khác',
        message: tr(hadCart
            ? 'Giỏ mở lúc mất mạng đã lưu thành hóa đơn tách của bàn (${orderNo ?? ''}) — mở bàn để chọn, thanh toán riêng'
            : 'Bàn mở lúc mất mạng chưa có món — đã bỏ'),
      );
      return false;
    } finally {
      _promotingOfflineTable = false;
    }
  }

  /// Báo bếp lúc mất mạng: in thẳng ra máy in bếp nội bộ, ghi «đã báo» trên máy — có mạng, lưu đơn sẽ
  /// đồng bộ số đã báo lên máy chủ (không in lại).
  Future<void> _sendKitchenOffline(List<_SellCartLine> pendingLines) async {
    final off = PosOfflineService.instance;
    if (kIsWeb) {
      NotificationOverlayManager().showError(
        title: 'Mất kết nối máy chủ',
        message: tr(PosOfflineService.webBlockedReason),
      );
      return;
    }
    if (!off.enabled) {
      NotificationOverlayManager().showError(
        title: 'Mất kết nối máy chủ',
        message: tr('Chưa báo bếp được — cửa hàng chưa bật «Cho bán offline». Giỏ hàng đã giữ trên máy, có mạng báo lại.'),
      );
      return;
    }
    final lines = pendingLines
        .expand((l) => l.kitchenTicketLines(calledAt: DateTime.now()))
        .where((l) => l.qty > 0)
        .toList();
    if (lines.isEmpty) return;
    setState(() => _kitchenSending = true);
    bool ok;
    try {
      ok = await printKitchenCompactSlip(
        tableName: formatPosTableLabel(
          areaName: _tab.serviceAreaName,
          tableName: _tab.serviceResourceName,
        ),
        isCancel: false,
        lines: lines,
        senderName: _kitchenSenderName(),
        orderNo: _tab.draftOrderNo,
        showFeedback: false,
        waitForCompletion: true,
        skipDedup: false,
      );
    } catch (_) {
      ok = false;
    } finally {
      if (mounted) setState(() => _kitchenSending = false);
    }
    if (!mounted) return;
    if (!ok) {
      NotificationOverlayManager().showError(
        title: 'Mất mạng — không in được phiếu bếp',
        message: tr('Máy này không có máy in bếp nội bộ đang kết nối (LAN / USB / máy in gắn sẵn). Giỏ hàng vẫn giữ trên máy.'),
      );
      return;
    }
    setState(() {
      _stampKitchenRound(pendingLines);
      for (final l in pendingLines) {
        l.markKitchenSent();
        l.kitchenCancelPendingQty = 0;
      }
      _syncCheckoutKitchenChip();
      _tab.localDirty = true;
    });
    _snapshotTabOffline(_tab);
    NotificationOverlayManager().showSuccess(
      title: 'Đã in phiếu bếp tại máy (mất mạng)',
      message: tr('${lines.length} món — tự đồng bộ lên máy chủ khi có mạng'),
    );
  }

  /// Đơn có dùng thứ cần máy chủ (chuyển khoản, nợ, voucher, điểm, giao hàng) → không bán offline.
  String? _offlinePaymentProblem() {
    if (_sellMode == _SellMode.delivery) return 'Đơn giao hàng cần có mạng';
    if (_tab.paymentLines.any((p) => p.amount > 0 && p.sourceKey != _PosPaymentSource.cashKey)) {
      return 'Mất mạng chỉ nhận TIỀN MẶT (chuyển khoản / QR cần có mạng để xác nhận)';
    }
    if ((_grandTotal - _effectivePaidAmount) > 0.5) return 'Mất mạng không ghi nợ được — thu đủ tiền mặt';
    if ((_tab.voucherCode ?? '').isNotEmpty) return 'Voucher cần có mạng — bỏ voucher hoặc chờ có mạng';
    if (_tab.pointsToRedeem > 0) return 'Đổi điểm cần có mạng — bỏ đổi điểm hoặc chờ có mạng';
    return null;
  }

  /// Thanh toán lúc mất mạng (tiền mặt): lưu bền trên máy TRƯỚC, in hóa đơn tạm số OFF-xxxxxx, xóa giỏ.
  /// Có mạng → tự gửi lên máy chủ đúng thứ tự (máy chủ chống trùng theo số offline + mã yêu cầu).
  Future<void> _checkoutOffline({bool afterFailure = false}) async {
    final off = PosOfflineService.instance;
    final blocked = off.offlineSaleBlockedReason() ?? _offlinePaymentProblem();
    if (blocked != null) {
      await _showBlockingPayDialog(
        title: 'Mất kết nối máy chủ — chưa thanh toán được',
        message: blocked,
      );
      return;
    }
    if (!mounted) return;
    final total = _grandTotal;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Thanh toán offline?')),
        content: Text(tr(
          '${afterFailure ? 'Mất kết nối lúc thanh toán. ' : 'Đang mất kết nối máy chủ. '}'
          'Thu TIỀN MẶT ${_moneyFmt.format(total)}, in hóa đơn tạm số offline.\n'
          'Đơn lưu trên máy và tự gửi lên máy chủ khi có mạng.',
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Thanh toán offline'))),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final serial = await off.takeOfflineNo();
    if (serial == null) {
      await _showBlockingPayDialog(
        title: 'Không cấp được số hóa đơn offline',
        message: 'Hết số hoặc không ghi được bộ nhớ máy — KHÔNG thu tiền.',
      );
      return;
    }
    _refreshTimedLineQtys();
    final now = DateTime.now();
    final sellerId = Provider.of<AuthProvider>(context, listen: false).user?.id;
    final body = _buildSaleBody(complete: true)
      ..['issueEInvoice'] = false
      ..remove('expectedLockVersion');
    // Chi nhánh + người bán lúc bán: máy lưu đơn theo cửa hàng, người đăng nhập sau (chi nhánh khác) gửi lên → trước
    // đây đơn, trừ kho, phiếu thu vào chi nhánh / ca của người gửi.
    final branchAtSale = ApiService.currentBranchId;
    if (branchAtSale != null && branchAtSale.isNotEmpty) body['offlineBranchId'] = branchAtSale;
    if (sellerId != null && sellerId.isNotEmpty) body['offlineSellerUserId'] = sellerId;
    final tableLabel = formatPosTableLabel(
      areaName: _tab.serviceAreaName,
      tableName: _tab.serviceResourceName,
    );
    final saved = await off.addSale(OfflineSaleRecord(
      offlineNo: serial.no,
      seq: serial.seq,
      createdAt: now,
      draftOrderId: _tab.draftOrderId,
      body: body,
      total: total,
      tableLabel: tableLabel.isEmpty ? null : tableLabel,
      cashier: _kitchenSenderName(),
    ));
    if (!saved) {
      await _showBlockingPayDialog(
        title: 'Không lưu được đơn offline',
        message: 'Bộ nhớ máy lỗi / đầy — KHÔNG thu tiền, thử lại.',
      );
      return;
    }
    // Hóa đơn tạm (in ra máy in nội bộ) — dữ liệu dựng từ giỏ hàng.
    final receipt = <String, dynamic>{
      'id': 'offline-${serial.no}',
      'orderNo': serial.no,
      'status': 'Completed',
      'saleDate': now.toUtc().toIso8601String(),
      'subTotal': _subTotal,
      'discount': (_subTotal + _vatAmount - total).clamp(0, double.infinity),
      'vatAmount': _vatAmount,
      'total': total,
      'paidAmount': _effectivePaidAmount,
      'paymentMethod': 'Tiền mặt',
      'customerName': body['customerName'],
      'note': 'HÓA ĐƠN OFFLINE (mất mạng) — chưa đồng bộ máy chủ',
      if ((_tab.serviceAreaName ?? '').isNotEmpty) 'serviceAreaName': _tab.serviceAreaName,
      if ((_tab.serviceResourceName ?? '').isNotEmpty) 'serviceResourceName': _tab.serviceResourceName,
      'lines': [
        for (final l in _tab.cart)
          {
            'productId': l.product.id,
            'productName': l.product.name,
            'qty': l.qty,
            'unitPrice': l.unitPrice,
            'unitName': l.unitLabel,
            'lineNote': l.lineNote,
            if (l.toppings.isNotEmpty)
              'toppingsJson': jsonEncode(l.toppings.map((t) => t.toJson()).toList()),
            'discountAmount': l.discountAmount,
            'lineTotal': l.lineTotal,
          },
      ],
    };
    // Cùng điều kiện nhánh có mạng: ngành có báo bếp + chip «In bếp» đang bật. Trước đây chỉ xét chế độ in → tắt chip
    // «In bếp» (hoặc bán lẻ còn sót thiết lập in bếp) vẫn in phiếu bếp khi thanh toán offline.
    final kitchenLines = _kitchenNotifyOn &&
            _quickPrintKitchen &&
            _printSettings.kitchenSlipPrintMode != PosKitchenSlipPrintMode.off
        ? _tab.cart
            .where((l) => l.kitchenHasPending)
            .expand((l) => l.kitchenTicketLines())
            .toList()
        : const <KitchenTicketLine>[];
    final printArea = _tab.serviceAreaName;
    final printTable = _tab.serviceResourceName;
    final printResourceId = _tab.serviceResourceId;
    final useFloor = _useFloorAsPrimary;
    final localKey = _tab.localKey;
    final offlineTable = PosOfflineService.isOfflineSession(_tab.resourceSessionId);

    _stopDraftLockHeartbeat();
    _draftAutosavePending.remove(_tab);
    _suspendDraftAutosave = true;
    final draftId = _tab.draftOrderId;
    if (draftId != null && draftId.isNotEmpty) _markFloorReleased(draftId);
    _holdCustomerDisplayPaid(orderNo: serial.no);
    setState(() {
      _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
      _tab.sellerEmployeeId = _defaultSellerEmployeeId;
      _syncPaidAmount();
      if (useFloor) {
        _floorMapVisible = true;
        _tabletPaymentStage = false;
      }
    });
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      _suspendDraftAutosave = false;
    });
    unawaited(off.removeCart(localKey));
    if (offlineTable) unawaited(off.clearTable(printResourceId));
    if (useFloor) _markFloorResourceFreed(printResourceId);
    _scheduleCustomerDisplayPublish();
    NotificationOverlayManager().showSuccess(
      title: 'Đã thanh toán offline ${serial.no}',
      message: tr('Tự gửi lên máy chủ khi có mạng'),
    );
    unawaited(() async {
      await _maybePrintOrder(
        'offline-${serial.no}',
        orderJson: receipt,
        areaNameOverride: printArea,
        tableNameOverride: printTable,
      );
      if (kitchenLines.isNotEmpty) {
        await printKitchenCompactSlip(
          tableName: formatPosTableLabel(areaName: printArea, tableName: printTable),
          isCancel: false,
          lines: kitchenLines,
          senderName: _kitchenSenderName(),
          orderNo: serial.no,
          showFeedback: false,
          waitForCompletion: false,
          skipDedup: false,
        );
      }
    }());
  }

  String? _lastDraftSaveErrorMsg;
  DateTime? _lastDraftSaveErrorAt;

  Future<bool> _persistDraftAutosave({
    _SellInvoiceTab? forTab,
    bool showLockError = false,
    bool retryOnConflict = false,
  }) async {
    final tab = forTab ?? _tab;
    if (!mounted) return false;
    if (!Provider.of<PermissionProvider>(context, listen: false).canPosOrder()) {
      return false;
    }
    // Mất kết nối máy chủ: không gọi mạng (tránh thử lại liên tục) — giữ giỏ xuống máy, có mạng lưu tiếp.
    if (!_serverReachable) {
      _snapshotTabOffline(tab);
      return false;
    }
    // Bàn mở lúc mất mạng: mở bàn trên máy chủ trước (chỉ khi bàn còn trống), rồi mới lưu món.
    if (PosOfflineService.isOfflineSession(tab.resourceSessionId)) {
      if (!identical(tab, _tab) || !await _promoteOfflineTable(tab)) return false;
      if (!mounted) return false;
    }
    // Máy khác đang giữ khóa → không ghi đè; giữ dirty để không mất SL vừa tăng.
    if (tab.draftReadOnly) {
      return false;
    }
    final oid = tab.draftOrderId;
    if (oid != null && _floorReleasedOrderIds.contains(oid)) {
      return false;
    }
    if (_suspendDraftAutosave) return false;
    // TT trước chưa rõ kết quả, chưa có nháp: KHÔNG tạo nháp mới — nháp mới chứa đúng các món có thể
    // đã thu, bấm TT lại sẽ thành đơn thứ hai. Giữ dirty; TT lại (cùng mã) sẽ ra kết quả.
    if (tab.payOutcomeUnknown && tab.draftOrderId == null) return false;
    if (_autosavingDraft && !_checkingOut && !_parking && tab.localDirty) {
      // Lượt lưu khác (thường của tab khác) đang chạy → xếp hàng cho tab này. Trước đây trả false luôn: đổi tab
      // đúng lúc đang lưu là lượt lưu của tab vừa rời bị bỏ, không hẹn lại.
      _draftAutosavePending.putIfAbsent(tab, () => false);
      _armDraftAutosaveFlush(const Duration(milliseconds: 280), keepEarlier: true);
    }
    if (_checkingOut || _parking || _autosavingDraft) return false;
    final epochAtStart = tab.cartEpoch;
    final draftIdAtStart = tab.draftOrderId;
    final hadCartAtStart = tab.cart.isNotEmpty;
    // Slot vừa đóng — không tạo/ghi draft lại.
    if (_isClosedSlotDraft(tab.id, tab.draftOrderId)) return false;
    // Giỏ local trống nhưng server còn món — không ghi đè (đang mở/claim bàn).
    if (tab.cart.isEmpty &&
        tab.draftOrderId != null &&
        tab.draftOrderId!.isNotEmpty &&
        tab.serverLineCount > 0 &&
        !tab.localDirty) {
      return false;
    }
    // Giỏ trống nhưng đã có draftId → vẫn lưu để xóa dòng trên server (đồng bộ máy khác).
    if (tab.cart.isEmpty &&
        (tab.draftOrderId == null || tab.draftOrderId!.isEmpty)) {
      tab.localDirty = false;
      return true;
    }
    // Resource bắt buộc chỉ khi đang sửa tab active và còn hàng.
    // Autosave: không toast (tránh spam khi chọn món trước khi chọn bàn).
    if (identical(tab, _tab) &&
        tab.cart.isNotEmpty &&
        !_ensureResourceIfRequired(notify: false)) {
      return false;
    }

    if (tab.isTableBound && !tab.draftReadOnly) {
      final locked = await _ensureLockHeldForTableEdit(tab);
      if (!locked) {
        if (showLockError && mounted) {
          NotificationOverlayManager().showError(
            title: 'Không giữ được bàn',
            message: tab.lockedByLabel != null
                ? 'Bàn vẫn mở trên ${tab.lockedByLabel}'
                : 'Thử lại sau vài giây hoặc về sơ đồ bấm «Lấy quyền»',
          );
        }
        return false;
      }
      // Trong lúc chờ khóa bàn, thu ngân có thể đã bấm thanh toán / lưu tạm: không ghi nháp chen vào
      // (ghi nháp tăng số phiên bản → lệnh thanh toán mang số cũ bị máy chủ chặn).
      if (!mounted || _checkingOut || _parking || _autosavingDraft) return false;
    }

    final snapshotLineCount = tab.cart.length;
    final snapshotFp = _cartSyncFingerprint(tab);
    _autosavingDraft = true;
    var saveOk = false;
    // Lưu hỏng vì máy chủ lỗi / đường truyền (không phải máy chủ từ chối nội dung) → giữ giỏ xuống máy.
    var keepOnDevice = false;
    try {
      await _ensureDeviceReady();
      if (identical(tab, _tab)) {
        _refreshTimedLineQtys();
        _recalcTotals();
      } else {
        // Tab nền: SL giờ cũng phải mới (trước đây lưu SL tiền giờ của lần chọn tab gần nhất).
        _refreshTimedLineQtysFor(tab);
      }
      final body = _buildSaleBodyFor(tab, complete: false);
      var res = tab.draftOrderId != null
          ? await _api.updatePosSale(tab.draftOrderId!, body)
          : await _createSaleFor(tab, body);
      if (!mounted) return false;

      if (res['isSuccess'] != true &&
          retryOnConflict &&
          _isLockConflict(res) &&
          tab.draftOrderId != null) {
        // Đồng bộ lockVersion rồi gia hạn nếu đang giữ — không cướp máy khác.
        final conflictData = res['data'];
        if (conflictData is Map) {
          final v = conflictData['lockVersion'] ?? conflictData['LockVersion'];
          if (v is num) {
            tab.lockVersion = v.toInt();
          } else if (v != null) {
            tab.lockVersion = int.tryParse('$v') ?? tab.lockVersion;
          }
        }
        // KHÔNG force — nếu máy khác đang giữ hợp lệ thì phải thua, không cướp
        // ngược lại (trước đây forceTake: tab.isTableBound luôn = true cho đơn
        // bàn → tự cướp khóa ngược của máy vừa «Lấy quyền», gây lỗi "đơn đang mở
        // bởi..." ngay sau khi máy kia claim thành công).
        final held = await _forceClaimActiveDraft(
          quiet: true,
          forceTake: false,
          restartSync: false,
        );
        if (!mounted) return false;
        if (!held) {
          if (showLockError) {
            await _handleMutationLockConflict(
              res,
              title: 'Không lưu được đơn tạm',
            );
          }
          return false;
        }
        tab.draftReadOnly = false;
        final body2 = _buildSaleBodyFor(tab, complete: false);
        res = await _api.updatePosSale(tab.draftOrderId!, body2);
        if (!mounted) return false;
      }

      if (res['isSuccess'] != true) {
        final failCode = res['statusCode'];
        if (failCode is! int || failCode >= 500) keepOnDevice = true;
        // Giữ dirty để lần sau thử lại — không kéo đè giỏ local.
        if (_isLockConflict(res) && showLockError) {
          await _handleMutationLockConflict(res, title: 'Không lưu được đơn tạm');
        } else if (res['statusCode'] == 400 &&
            mounted &&
            '${res['message'] ?? ''}'.contains('Chỉ sửa được đơn tạm') &&
            (tab.draftOrderId ?? '').isNotEmpty) {
          // Đơn đã thanh toán / đóng trên máy khác: giỏ trên máy này là bản cũ — trước đây giữ nguyên, tự lưu
          // lỗi mãi, bấm TT lại «thành công» và in thêm hóa đơn. Làm trống giỏ, nhả đơn.
          _markFloorReleased(tab.draftOrderId!);
          _invalidateStaleDraftTab(
            tab,
            title: 'Đơn đã thanh toán hoặc đã đóng',
            message: tr('Đơn ${tab.draftOrderNo ?? ''} đã được thanh toán / đóng trên máy khác — giỏ trên máy này đã được làm trống.'),
          );
          return false;
        } else if (res['statusCode'] == 400 && mounted) {
          // Máy chủ từ chối nội dung (không phải mất mạng) — trước đây im lặng: món gọi thêm không lên máy chủ
          // và mất khi rời bàn. Báo lại, giãn 20 giây / cùng nội dung để không dội thông báo mỗi lần tự lưu.
          final msg = '${res['message'] ?? 'Máy chủ từ chối lưu đơn'}';
          final now = DateTime.now();
          if (msg != _lastDraftSaveErrorMsg ||
              _lastDraftSaveErrorAt == null ||
              now.difference(_lastDraftSaveErrorAt!) > const Duration(seconds: 20)) {
            _lastDraftSaveErrorMsg = msg;
            _lastDraftSaveErrorAt = now;
            NotificationOverlayManager().showError(title: 'Không lưu được đơn tạm', message: msg);
          }
        }
        return false;
      }
      final data = res['data'] as Map<String, dynamic>?;
      final orderId = data?['id']?.toString();
      final orderNo = data?['orderNo']?.toString() ?? '';
      final mergedRemote = (data?['mergedRemoteLines'] as num?)?.toInt() ?? 0;
      // Bấm TT đúng lúc lượt lưu đầu tiên đang tạo nháp: máy chủ ĐÃ có nháp chứa các món này. Gắn nháp vào tab
      // để thanh toán chốt chính nháp đó — trước đây bỏ nháp (chỉ nhớ trong RAM), thanh toán tạo đơn mới, nháp
      // còn nguyên món ở ô hóa đơn → máy khác / mở lại app thấy và có thể thu lần hai.
      if (_checkingOut &&
          !_parking &&
          !_suspendDraftAutosave &&
          identical(tab, _tab) &&
          tab.cartEpoch == epochAtStart &&
          (tab.draftOrderId == null || tab.draftOrderId!.isEmpty) &&
          draftIdAtStart == null &&
          mergedRemote == 0 &&
          orderId != null &&
          orderId.isNotEmpty &&
          !_floorReleasedOrderIds.contains(orderId)) {
        tab.draftOrderId = orderId;
        if (orderNo.isNotEmpty) tab.draftOrderNo = orderNo;
        tab.serverLineCount = snapshotLineCount;
        _applyLockMetaFromMap(data, tab: tab);
        _setServerBase(tab, orderId, data?['lines']);
        if (_cartSyncFingerprint(tab) == snapshotFp) tab.localDirty = false;
        return true;
      }
      // Thanh toán / về sơ đồ / reset tab trong lúc await — không gắn lại draft (tránh món «ma»).
      if (_checkingOut || _parking || _suspendDraftAutosave) {
        if (orderId != null && orderId.isNotEmpty) {
          _markFloorReleased(orderId);
        }
        return false;
      }
      if (orderId != null && _floorReleasedOrderIds.contains(orderId)) {
        return false;
      }
      if (draftIdAtStart != null &&
          draftIdAtStart.isNotEmpty &&
          _floorReleasedOrderIds.contains(draftIdAtStart)) {
        return false;
      }
      if (hadCartAtStart &&
          tab.cart.isEmpty &&
          (tab.draftOrderId == null || tab.draftOrderId!.isEmpty) &&
          tab.cartEpoch != epochAtStart) {
        if (orderId != null && orderId.isNotEmpty) {
          _markFloorReleased(orderId);
        }
        return false;
      }
      setState(() {
        if (orderId != null && orderId.isNotEmpty) {
          tab.draftOrderId = orderId;
          tab.draftOrderNo =
              orderNo.isNotEmpty ? orderNo : tab.draftOrderNo;
          if (!tab.isTableBound) _ownTakeawayDraftIds.add(orderId);
        }
        tab.serverLineCount = snapshotLineCount;
        tab.serverTotal = data?['total'] is num
            ? (data!['total'] as num).toDouble()
            : tab.serverTotal;
        // Chỉ clear dirty khi nội dung giỏ không đổi trong lúc lưu.
        if (_cartSyncFingerprint(tab) == snapshotFp) {
          tab.localDirty = false;
        }
        _applyLockMetaFromMap(data, tab: tab);
        if (mergedRemote == 0) _setServerBase(tab, orderId ?? tab.draftOrderId, data?['lines']);
      });
      if (mergedRemote > 0 && data != null && _cartSyncFingerprint(tab) != snapshotFp) {
        // Thu ngân vừa thêm / sửa món trong lúc lưu: KHÔNG nạp đè (mất món vừa thêm). Giữ dirty + nền cũ,
        // lưu lại ngay — máy chủ gộp 3 chiều lần nữa, lượt sau giỏ không đổi sẽ nạp món máy khác vào.
        tab.localDirty = true;
        _scheduleDraftAutosave(forTab: tab, delay: const Duration(milliseconds: 300));
      } else if (mergedRemote > 0 && data != null) {
        // Server đã gộp món máy khác / bếp vừa thêm vào giỏ máy này → nạp lại giỏ theo đơn trả về (giỏ
        // trên máy đang thiếu các món đó; lưu tiếp mà không nạp sẽ xóa chúng).
        tab.localDirty = false;
        await _hydrateTabCartFromOrder(
          tab,
          PosSaleOrder.fromJson(data),
          orderJson: data,
          readOnly: false,
          notify: false,
          force: true,
        );
        if (!mounted) return true;
        NotificationOverlayManager().showWarning(
          title: 'Giỏ vừa cập nhật từ máy khác',
          message: tr('Đã giữ món máy khác / bếp vừa thêm vào bàn này — kiểm tra lại giỏ.'),
        );
      }
      // Đã lên máy chủ → bỏ bản giữ trên máy.
      tab.offlineSnapFp = null;
      unawaited(PosOfflineService.instance.removeCart(tab.localKey));
      _ensureDraftSyncLoop();
      saveOk = true;
      return true;
    } catch (_) {
      // im lặng — lần sau autosave/heartbeat sẽ thử lại
      keepOnDevice = true;
      return false;
    } finally {
      _autosavingDraft = false;
      // Món vừa thêm chưa lên được máy chủ (máy chủ đang lỗi / khởi động lại): trước đây chỉ nằm trong bộ nhớ,
      // app bị tắt hay văng ra màn đăng nhập là mất. Giữ một bản trên máy; lưu được lên máy chủ thì tự gỡ.
      if (!saveOk && keepOnDevice && mounted && !tab.draftReadOnly) _snapshotTabOffline(tab);
      _draftSaveFailStreak = saveOk ? 0 : (_draftSaveFailStreak + 1).clamp(0, 8);
      final retrying = mounted && tab.localDirty && !_suspendDraftAutosave;
      if (retrying) {
        final retryMs = saveOk
            ? 280
            : (280 * (1 << _draftSaveFailStreak)).clamp(280, 30000);
        // Xếp vào hàng chờ của tab — trước đây đè timer chung, hủy lượt lưu đã hẹn của tab khác.
        _draftAutosavePending.putIfAbsent(tab, () => false);
        _armDraftAutosaveFlush(Duration(milliseconds: retryMs), keepEarlier: true);
      } else if (mounted && _draftAutosavePending.isNotEmpty && _draftAutosaveTimer?.isActive != true) {
        // Tab khác bị dời vì lượt này đang chạy → lưu tiếp ngay.
        _armDraftAutosaveFlush(const Duration(milliseconds: 280));
      }
      if (!retrying && _syncPending && mounted) {
        Future<void>.delayed(const Duration(milliseconds: 200), () {
          if (mounted) unawaited(_syncHeldDraftTabs());
        });
      }
    }
  }

  /// Ghi nền gộp 3 chiều từ danh sách dòng server trả về (JSON thô — giữ nguyên chuỗi topping).
  void _setServerBase(_SellInvoiceTab tab, String? orderId, Object? lines) {
    if (orderId == null || orderId.isEmpty || lines is! List) {
      tab.serverBaseLines = null;
      tab.serverBaseOrderId = null;
      tab.serverReserveLines = null;
      return;
    }
    tab.serverBaseOrderId = orderId;
    tab.serverReserveLines = [
      for (final raw in lines)
        if (raw is Map && (raw['productId'] ?? raw['ProductId']) != null)
          (
            productId: '${raw['productId'] ?? raw['ProductId']}',
            variantId: (raw['variantId'] ?? raw['VariantId'])?.toString(),
            unitName: (raw['unitName'] ?? raw['UnitName'])?.toString(),
            qty: ((raw['qty'] ?? raw['Qty'] ?? 0) as num).toDouble(),
          ),
    ];
    tab.serverBaseLines = [
      for (final raw in lines)
        if (raw is Map)
          {
            'id': raw['id'] ?? raw['Id'],
            'productId': raw['productId'] ?? raw['ProductId'],
            'variantId': raw['variantId'] ?? raw['VariantId'],
            'toppingsJson': raw['toppingsJson'] ?? raw['ToppingsJson'],
            'lineNote': raw['lineNote'] ?? raw['LineNote'],
            'qty': raw['qty'] ?? raw['Qty'] ?? 0,
            // Số đã báo bếp lúc đồng bộ: máy chủ trả món về «chưa báo bếp» (phiếu không in được) thì giỏ cũ
            // (vẫn thấy «đã báo») lưu lại không đánh dấu lại.
            'kitchenSentQty': raw['kitchenSentQty'] ?? raw['KitchenSentQty'] ?? 0,
            'kitchenSentContent': raw['kitchenSentContent'] ?? raw['KitchenSentContent'],
          },
    ];
  }

  void _setServerBaseFromOrder(_SellInvoiceTab tab, PosSaleOrder order) {
    if (order.id.isEmpty) {
      tab.serverBaseLines = null;
      tab.serverBaseOrderId = null;
      tab.serverReserveLines = null;
      return;
    }
    tab.serverBaseOrderId = order.id;
    tab.serverReserveLines = [
      for (final l in order.lines)
        (productId: l.productId, variantId: l.variantId, unitName: l.unitName, qty: l.qty),
    ];
    tab.serverBaseLines = [
      for (final l in order.lines)
        {
          'id': l.id,
          'productId': l.productId,
          'variantId': l.variantId,
          'toppingsJson':
              l.toppings.isEmpty ? null : jsonEncode(l.toppings.map((t) => t.toJson()).toList()),
          'lineNote': l.lineNote,
          'qty': l.qty,
          'kitchenSentQty': l.kitchenSentQty,
          if (l.kitchenSentContent != null) 'kitchenSentContent': l.kitchenSentContent,
        },
    ];
  }

  Future<void> _pullServerOrderIntoTab(
    _SellInvoiceTab tab, {
    bool quiet = false,
  }) async {
    final orderId = tab.draftOrderId;
    if (orderId == null || orderId.isEmpty) return;
    if (_floorReleasedOrderIds.contains(orderId)) {
      // Đơn vừa TT / nhả bàn — không kéo món cũ vào giỏ.
      if (identical(tab, _tab) && mounted) {
        setState(() {
          tab.reset(
              defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
          tab.sellerEmployeeId = _defaultSellerEmployeeId;
          _syncPaidAmount();
        });
      }
      return;
    }
    if (_pullingDraft || _autosavingDraft || _parking || _checkingOut) return;
    // Đang có sửa local (kể cả khi readOnly sau 409) — không đè giỏ.
    if (tab.localDirty) return;

    _pullingDraft = true;
    try {
      await _ensureDeviceReady();
      final res = await _api.getPosSale(
        orderId,
        deviceId: _posDeviceId,
        deviceName: _posDeviceName,
      );
      if (!mounted) return;
      // Bấm +/− / xóa món trong lúc chờ máy chủ → giữ giỏ trên máy (còn dirty, tự lưu sẽ gộp với máy chủ). Trước đây
      // nạp đè: dòng cũ của giỏ bị nhân đôi (giữ cả giỏ trên máy lẫn dòng máy chủ) hoặc mất lần sửa.
      if (tab.localDirty) return;
      if (res['isSuccess'] != true || res['data'] is! Map<String, dynamic>) {
        return;
      }
      final order = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      if (order.status != 'Draft') {
        // Slot đã TT / hủy → nạp lại Draft trống cùng số HĐ.
        await _reloadInvoiceSlot(tab.id);
        return;
      }

      // Nội dung đã khớp server — chỉ sync meta, không rebuild (tránh flicker).
      if (_cartSyncFingerprint(tab) == _orderSyncFingerprint(order)) {
        tab.lockVersion = order.lockVersion;
        tab.serverLineCount = order.lines.length;
        tab.serverTotal = order.total;
        _applyLockMetaFromMap(res['data'] as Map<String, dynamic>, tab: tab);
        _setServerBase(tab, orderId, (res['data'] as Map<String, dynamic>)['lines']);
        tab.draftReadOnly = false;
        return;
      }

      await _hydrateTabCartFromOrder(
        tab,
        order,
        orderJson: res['data'] as Map<String, dynamic>,
        readOnly: false,
        notify: false,
      );
    } finally {
      _pullingDraft = false;
    }
  }

  Future<void> _hydrateTabCartFromOrder(
    _SellInvoiceTab tab,
    PosSaleOrder order, {
    Map<String, dynamic>? orderJson,
    required bool readOnly,
    bool notify = false,
    bool force = false,
    int? attachEpoch,
  }) async {
    if (_tableAttachStale(attachEpoch)) return;
    final prevBaseLines = tab.serverBaseLines;
    final prevBaseOrderId = tab.serverBaseOrderId;
    if (orderJson != null) {
      _setServerBase(tab, order.id, orderJson['lines']);
    } else {
      _setServerBaseFromOrder(tab, order);
    }
    // Món user vừa chọn khi mở bàn (GET/hydrate chậm) — giữ rồi merge sau snapshot server.
    final preserve = (tab.localDirty && tab.cart.isNotEmpty)
        ? List<_SellCartLine>.from(tab.cart)
        : <_SellCartLine>[];
    // Mốc sửa của các dòng đang có — sửa SL / xóa dòng trong lúc nạp (các bước chờ mạng bên dưới) phải được giữ.
    final epochAtStart = tab.cartEpoch;
    final lineSigAtStart = preserve.isEmpty
        ? {for (final l in tab.cart) l: _lineEditSig(l)}
        : const <_SellCartLine, String>{};
    if (preserve.isNotEmpty) {
      tab.cart.clear();
      if (orderJson != null) {
        _applyLockMetaFromMap(orderJson, tab: tab);
      }
      tab.serverLineCount = order.lines.length;
      tab.serverTotal = order.total;
      if (order.lockVersion > tab.lockVersion) {
        tab.lockVersion = order.lockVersion;
      }
    }
    final hydrateSeq = ++tab.hydrateSeq;
    final originalRemainingIds = {for (final l in tab.cart) l.rowId};
    // Khôi phục bảng giá trước khi build view/giá dòng.
    final plId = order.priceListId;
    if (plId != null && plId.isNotEmpty) {
      tab.priceListId = plId;
      tab.priceListLabel = order.priceListName ?? tab.priceListLabel;
      await _ensurePriceOverrides(plId);
    } else if (order.priceListName != null && order.priceListName!.isNotEmpty) {
      tab.priceListLabel = order.priceListName ?? tab.priceListLabel;
      final match =
          _priceLists.where((p) => p.name == order.priceListName).firstOrNull;
      if (match != null) {
        tab.priceListId = match.id;
        await _ensurePriceOverrides(match.id);
      }
    }
    if (_tableAttachStale(attachEpoch)) return;

    final products = await _resolveDraftProducts(order.lines);
    if (_tableAttachStale(attachEpoch)) return;
    final variants = await _resolveDraftVariants(products, order.lines);
    if (_tableAttachStale(attachEpoch)) return;

    final overrides = tab.priceListId != null
        ? (_priceOverrideCache[tab.priceListId!] ?? const <String, double>{})
        : const <String, double>{};

    final viewsByProduct = <String, List<PosProductUnitView>>{};
    final needApiViews = <String, PosProduct>{};
    for (final line in order.lines) {
      if (line.productId.isEmpty) continue;
      final p = products[line.productId];
      if (p == null) continue;
      if (!posProductHasEmbeddedSellViews(p)) {
        needApiViews.putIfAbsent(p.id, () => p);
      }
    }
    if (needApiViews.isNotEmpty) {
      final loaded = await Future.wait(
        needApiViews.values.map((p) => loadPosSellUnitViews(_api, p)),
      );
      if (_tableAttachStale(attachEpoch)) return;
      var i = 0;
      for (final p in needApiViews.values) {
        viewsByProduct[p.id] = loaded[i++];
      }
    }

    // Tem ly đã in (máy chủ không lưu) — nhớ trên máy theo đơn, xem restoredCupPrintedQty.
    final cupSaved = await PosCupLabelPrintedStore.load(order.id);
    if (_tableAttachStale(attachEpoch)) return;
    final promoSaved = _parsePromoSaved(order.promotionsJson);
    final cartLines = <_SellCartLine>[];
    final orphanNames = <String>[];
    for (final line in order.lines) {
      if (line.productId.isEmpty) continue;
      // Không tải được hàng của dòng (hàng đã xóa lúc món còn trên phòng — dữ liệu cũ, nay máy chủ chặn xóa;
      // hoặc không có quyền xem hàng): vẫn hiện dòng theo tên / ĐVT / giá trên đơn. Trước đây bỏ qua dòng →
      // giỏ trống «Thiếu món trên giỏ», lần lưu sau máy chủ gộp theo giỏ máy và xóa mất món (mất tiền).
      final orphan = products[line.productId] == null;
      final p = products[line.productId] ?? _orphanLineProduct(line);
      if (orphan) orphanNames.add(line.productName);

      var views = orphan || posProductHasEmbeddedSellViews(p)
          ? buildPosSellUnitViewsFromProduct(p)
          : (viewsByProduct[p.id] ?? const <PosProductUnitView>[]);
      if (views.isEmpty) {
        views = await loadPosSellUnitViews(_api, p);
        if (_tableAttachStale(attachEpoch)) return;
        // Không dựng được ĐVT (mất mạng / không có quyền xem hàng): dùng ĐVT + giá trên dòng đơn — không bỏ dòng
        // (bỏ dòng → lần lưu sau máy chủ gộp theo giỏ máy và xóa mất món).
        if (views.isEmpty) views = buildPosSellUnitViewsFromProduct(_orphanLineProduct(line));
        if (views.isEmpty) continue;
      }
      views = applyPosPriceListToViews(views, p, overrides);
      final view = pickUnitView(
            views,
            variantId: line.variantId,
            unitLabel: line.unitName,
          ) ??
          views.first;
      PosProductVariant? variant;
      if (line.variantId != null && line.variantId!.isNotEmpty) {
        variant = variants[line.variantId!];
      }
      final cartLine = _SellCartLine(
        rowId: _nextCartRowId++,
        product: p,
        variantId: line.variantId,
        unitId: view.unitId,
        variant: variant,
        activeViewKey: view.viewKey,
        unitLabel: line.unitName ?? view.label,
        displayCode: view.displayCode,
        unitPrice: line.unitPrice,
        unitViews: views,
        qty: line.qty,
        lineNote: line.lineNote,
        discountInput: _manualPartOfSavedDiscount(promoSaved, line.productId,
            line.variantId, view.unitId, line.discountAmount),
        discountIsPercent: false,
        vatRate: p.vatExempt ? 0 : p.vatRate,
        vatExempt: p.vatExempt,
      );
      cartLine.kitchenSentQty =
          line.kitchenSentQty.clamp(0.0, line.qty).toDouble();
      cartLine.kitchenRound = line.kitchenRound;
      cartLine.kitchenSentAt = line.kitchenSentAt?.toUtc();
      cartLine.kitchenDoneQty = line.kitchenDoneQty;
      cartLine.kitchenPrepStatus = (line.kitchenPrepStatus ?? 'none').toLowerCase();
      // Gói giờ / dòng quá giờ: giờ bắt đầu riêng (khác giờ mở bàn).
      final ls = line.serviceStartedAt;
      final lineTimerState = p.isTimedService &&
          (line.servicePausedAt != null || line.servicePauseMinutes > 0 ||
              (line.serviceEndedAt != null && order.status.toLowerCase() == 'draft'));
      if (ls != null &&
          (p.timePackageMinutes > 0 ||
              lineTimerState ||
              (p.isTimedService &&
                  (order.serviceStartedAt == null ||
                      ls.difference(order.serviceStartedAt!).inSeconds.abs() > 60)))) {
        cartLine.timerStartedAt = ls.toUtc();
      }
      if (lineTimerState) {
        cartLine.timerEndedAt = line.serviceEndedAt?.toUtc();
        cartLine.timerPausedAt = cartLine.timerEndedAt == null ? line.servicePausedAt?.toUtc() : null;
        cartLine.timerPauseMinutes = line.servicePauseMinutes;
      }
      final prevWh = tab.cart
          .where((c) =>
              c.product.id == p.id &&
              (c.variantId ?? '') == (line.variantId ?? '') &&
              (c.unitId ?? '') == (view.unitId ?? ''))
          .map((c) => c.warehouseSlipPrintedQty)
          .firstOrNull;
      cartLine.warehouseSlipPrintedQty =
          (prevWh ?? 0).clamp(0.0, line.qty).toDouble();
      cartLine.toppings = line.toppings
          .map((t) => _CartTopping(id: t.id, name: t.name, price: t.price, qty: t.qty))
          .toList();
      // Dòng báo bếp từ bản cũ chưa có mốc → lấy nội dung hiện tại làm mốc.
      cartLine.kitchenSentContent = line.kitchenSentContent ??
          (cartLine.kitchenSentQty > 0 ? cartLine.kitchenContentNow : null);
      _restoreLineStaff(cartLine, line);
      final split = splitPosLineNote(line.lineNote, p.saleQuickNotes);
      cartLine.selectedQuickNotes
        ..clear()
        ..addAll(split.selected);
      cartLine.noteCtrl.text = split.extra;
      cartLines.add(cartLine);
    }
    // Trước đây số tem đã in chỉ nằm trong bộ nhớ dòng giỏ → mở lại bàn / dựng lại giỏ về 0, thanh toán in
    // lại toàn bộ tem.
    // Bộ nhớ giỏ cũ chỉ dùng khi tab đang giữ CHÍNH đơn này (tab dùng lại cho bàn khác không mang số tem sang).
    final prevOrderId = ((prevBaseOrderId ?? '').isNotEmpty ? prevBaseOrderId : tab.draftOrderId) ?? '';
    final cupMem = prevOrderId.toLowerCase() != order.id.toLowerCase()
        ? const <String, double>{}
        : aggregateCupPrinted([
            for (final c in preserve.isNotEmpty ? preserve : tab.cart)
              (sig: _cupSig(c), printed: c.cupLabelPrintedQty),
          ]);
    final cupTotals = {...cupSaved};
    cupMem.forEach((k, v) {
      if (v > (cupTotals[k] ?? 0)) cupTotals[k] = v;
    });
    final cupDist = distributeCupPrinted(
      cupTotals,
      [for (final c in cartLines) (sig: _cupSig(c), qty: c.qty)],
    );
    for (var i = 0; i < cartLines.length; i++) {
      cartLines[i].cupLabelPrintedQty = restoredCupPrintedQty(
        qty: cartLines[i].qty,
        saved: cupDist[i],
        kitchenSentQty: cartLines[i].kitchenSentQty,
        cupPrintedWithKitchen: _printSettings.shouldPrintCupOnKitchenSend,
      );
    }

    if (orphanNames.isNotEmpty && identical(tab, _tab) && _orphanWarnedOrderIds.add(order.id)) {
      final names = orphanNames.map((n) => '«$n»').join(', ');
      NotificationOverlayManager().showWarning(
        title: 'Món không còn trong danh mục',
        message: tr('$names đã bị xóa khỏi hàng hóa nhưng vẫn nằm trên đơn — bỏ món này khỏi giỏ rồi chọn lại món khác'),
      );
    }
    if (_tableAttachStale(attachEpoch)) return;
    if (hydrateSeq != tab.hydrateSeq) {
      // Lượt mới hơn đã ghi giỏ — chỉ trả lại hàng khách vừa thêm mà lượt này đã tạm gỡ.
      for (final c in cartLines) {
        c.dispose();
      }
      final lost = preserve.where((l) => !tab.cart.contains(l)).toList();
      if (lost.isNotEmpty && mounted) {
        setState(() {
          tab.cart.addAll(lost);
          tab.localDirty = true;
          if (identical(tab, _tab)) _syncPaidAmount();
        });
      }
      return;
    }
    if (tab.cartEpoch != epochAtStart &&
        lineSigAtStart.entries.any((e) => !tab.cart.contains(e.key) || _lineEditSig(e.key) != e.value)) {
      // Thu ngân vừa +/− / xóa dòng cũ trong lúc nạp: trước đây giỏ bị thay bằng bản máy chủ và bỏ dirty → mất lần
      // sửa. Giữ giỏ trên máy + mốc gộp cũ, lưu lại — máy chủ gộp 3 chiều phần máy khác vừa thêm rồi trả về.
      for (final c in cartLines) {
        c.dispose();
      }
      tab.serverBaseLines = prevBaseLines;
      tab.serverBaseOrderId = prevBaseOrderId;
      if (mounted) {
        setState(() => tab.localDirty = true);
        _draftAutosavePending.putIfAbsent(tab, () => false);
        _armDraftAutosaveFlush(const Duration(milliseconds: 280), keepEarlier: true);
      }
      return;
    }
    final extra = tab.cart
        .where((l) => !originalRemainingIds.contains(l.rowId))
        .toList();
    final keepLocal = preserve.isNotEmpty || extra.isNotEmpty;
    setState(() {
      for (final c in List<_SellCartLine>.from(tab.cart)) {
        if (!extra.contains(c)) c.dispose();
      }
      tab.cart
        ..clear()
        ..addAll(cartLines)
        ..addAll(preserve)
        ..addAll(extra);
      tab.draftOrderId = order.id;
      tab.draftOrderNo = order.orderNo;
      if (order.lockVersion > tab.lockVersion) {
        tab.lockVersion = order.lockVersion;
      }
      tab.serverLineCount = order.lines.length;
      tab.serverTotal = order.total;
      tab.localDirty = keepLocal;
      tab.draftReadOnly = readOnly;
      if (order.priceListId != null && order.priceListId!.isNotEmpty) {
        tab.priceListId = order.priceListId;
        tab.priceListLabel = order.priceListName ?? tab.priceListLabel;
      } else if (order.priceListName != null) {
        tab.priceListLabel = order.priceListName ?? tab.priceListLabel;
      }
      if (orderJson != null) {
        _applyLockMetaFromMap(orderJson, tab: tab);
        tab.draftReadOnly = readOnly;
      } else if (order.lockedByDisplayName != null) {
        tab.lockedByLabel = order.lockBadgeLabel;
      }
      final billPromo = (promoSaved?['bill'] as num?)?.toDouble() ?? 0;
      final manualBill = (order.discount - billPromo).clamp(0.0, double.infinity).toDouble();
      tab.discount = order.discount;
      tab.discountInput = manualBill;
      tab.discountIsPercent = false;
      tab._discountCtrl.text = manualBill == manualBill.roundToDouble()
          ? manualBill.toStringAsFixed(0)
          : manualBill.toStringAsFixed(2);
      if (orderJson != null && _storeSettings.taxMode == PosSellTaxMode.orderTotal) {
        final ex = orderJson['orderVatExempt'];
        if (ex is bool) tab.vatExempt = ex;
        final r = orderJson['orderVatRate'];
        if (r is num) tab.vatRate = r.toDouble();
      }
      tab.surchargeIsPercent = false;
      tab.surchargeInput = order.surchargeAmount;
      tab.surchargeAmount = order.surchargeAmount;
      tab._surchargeCtrl.text = order.surchargeAmount ==
              order.surchargeAmount.roundToDouble()
          ? order.surchargeAmount.toStringAsFixed(0)
          : order.surchargeAmount.toStringAsFixed(2);
      tab.deliveryFee = order.deliveryFee;
      tab._deliveryFeeCtrl.text =
          order.deliveryFee == order.deliveryFee.roundToDouble()
              ? order.deliveryFee.toStringAsFixed(0)
              : order.deliveryFee.toStringAsFixed(2);
      tab.note = order.note;
      tab._noteCtrl.text = order.note ?? '';
      tab.serviceResourceId =
          order.serviceResourceId ?? tab.serviceResourceId;
      if ((order.splitFromOrderId ?? '').isNotEmpty) {
        tab.splitFromOrderId = order.splitFromOrderId;
        tab.resourceSessionId = null;
      } else {
        tab.splitFromOrderId = null;
        // Không ghi đè session đang sống bằng null từ đơn (tránh mất tạm tính).
        if ((order.resourceSessionId ?? '').isNotEmpty) {
          tab.resourceSessionId = order.resourceSessionId;
        }
      }
      tab.serviceStartedAt =
          order.serviceStartedAt ?? tab.serviceStartedAt;
      tab.serviceResourceName = order.serviceResourceName ??
          order.serviceResourceCode ??
          tab.serviceResourceName;
      tab.serviceAreaName = order.serviceAreaName ?? tab.serviceAreaName;
      tab.orderSalesChannel = order.salesChannel;
      if (order.isDelivery ||
          (order.deliveryAddress ?? '').trim().isNotEmpty ||
          (order.deliveryPhone ?? '').trim().isNotEmpty) {
        final phone = (order.deliveryPhone ?? order.customerPhone ?? '').trim();
        final addr = (order.deliveryAddress ?? '').trim();
        if (phone.isNotEmpty) {
          tab.deliveryPhone = phone;
          tab._deliveryPhoneCtrl.text = phone;
        }
        if (addr.isNotEmpty) {
          tab.deliveryAddress = addr;
          tab._deliveryAddressCtrl.text = addr;
        }
        if ((order.deliveryProvince ?? '').trim().isNotEmpty) {
          tab.deliveryProvince = order.deliveryProvince!.trim();
          tab._deliveryProvinceCtrl.text = tab.deliveryProvince!;
        }
        if ((order.deliveryDistrict ?? '').trim().isNotEmpty) {
          tab.deliveryDistrict = order.deliveryDistrict!.trim();
          tab._deliveryDistrictCtrl.text = tab.deliveryDistrict!;
        }
        if ((order.deliveryWard ?? '').trim().isNotEmpty) {
          tab.deliveryWard = order.deliveryWard!.trim();
          tab._deliveryWardCtrl.text = tab.deliveryWard!;
        }
        if ((order.deliveryPartner ?? '').trim().isNotEmpty) {
          tab.deliveryPartner = order.deliveryPartner!.trim();
          tab._deliveryPartnerCtrl.text = tab.deliveryPartner!;
        }
      }
      if (order.customerId != null && order.customerId!.isNotEmpty) {
        tab.customer = PosCustomer(
          id: order.customerId!,
          customerCode: order.customerCode ?? '',
          name: order.customerName ?? 'Khách hàng',
          phone: order.customerPhone,
        );
        tab._customerSearchCtrl.text = order.customerName ?? '';
      } else {
        final guestName = (order.customerName ?? '').trim();
        if (guestName.isNotEmpty && !_isWalkInCustomerQuery(guestName)) {
          tab.customer = null;
          tab._customerSearchCtrl.text = guestName;
        } else {
          tab.customer = null;
          tab._customerSearchCtrl.text = kPosWalkInCustomerLabel;
        }
      }
      if (order.paidAmount > 0 && tab.reservationDepositApplied <= 0) {
        tab.reservationDepositApplied = order.paidAmount;
        tab.paidAmount = order.paidAmount;
      }
      if (identical(tab, _tab)) {
        _syncPaidAmount();
      }
    });

    // Không toast khi đồng bộ nền — tránh spam che màn hình.
  }

  /// Đảm bảo giỏ khớp server sau mở bàn (tránh Oppo/V2S lệch số món).
  Future<void> _verifyTableCartHydrated(
    String orderId, {
    int? attachEpoch,
  }) async {
    // User đang sửa — bỏ verify để không đè giỏ.
    if (_tab.localDirty || _tableAttachStale(attachEpoch)) return;
    await _ensureDeviceReady();
    if (_tableAttachStale(attachEpoch)) return;
    final orderJson = await _fetchDraftOrderJson(orderId);
    if (_tableAttachStale(attachEpoch) || orderJson == null) return;
    // Race: user vừa sửa trong lúc fetch — bỏ verify.
    if (_tab.localDirty) return;
    final order = PosSaleOrder.fromJson(orderJson);
    final remoteLines = order.lines.length;
    final remoteTotal = order.total;
    final cartMismatch = _tab.cart.length != remoteLines;
    final totalMismatch = (_tab.serverTotal - remoteTotal).abs() > 0.009 ||
        (_total - remoteTotal).abs() > 0.009;
    if (!cartMismatch && !totalMismatch) {
      setState(() {
        _tab.serverLineCount = remoteLines;
        _tab.serverTotal = remoteTotal;
        _tab.localDirty = false;
      });
      return;
    }
    if (_tab.localDirty) return;
    await _hydrateTabCartFromOrder(
      _tab,
      order,
      orderJson: orderJson,
      readOnly: _tab.draftReadOnly,
      notify: false,
      attachEpoch: attachEpoch,
    );
    if (_tableAttachStale(attachEpoch)) return;
    setState(() {
      _tab.serverLineCount = remoteLines;
      _tab.serverTotal = remoteTotal;
      if (!_tab.localDirty) _tab.localDirty = false;
    });
    if (_tab.cart.length < remoteLines) {
      NotificationOverlayManager().showWarning(
        title: 'Thiếu món trên giỏ',
        message: tr('Server có $remoteLines món · giỏ hiển thị ${_tab.cart.length} — thử tải lại danh mục'),
      );
    }
  }

  /// Dấu sửa của một dòng (SL / giá / giảm / ghi chú / topping / ĐVT) — so trước / sau khi nạp đơn từ máy chủ.
  String _lineEditSig(_SellCartLine l) =>
      '${l.qty}|${l.unitPrice}|${l.discountInput}|${l.lineNote ?? ''}|${l.toppings.length}|${l.activeViewKey}';

  String _cartSyncFingerprint(_SellInvoiceTab tab) {
    final parts = <String>[
      'note=${tab.note ?? ''}',
      'disc=${tab.discount.toStringAsFixed(2)}',
    ];
    for (final c in tab.cart) {
      parts.add([
        c.product.id,
        c.variantId ?? '',
        c.unitLabel,
        c.qty.toStringAsFixed(4),
        c.unitPrice.toStringAsFixed(2),
        c.discountAmount.toStringAsFixed(2),
        c.lineNote ?? '',
        c.kitchenSentQty.toStringAsFixed(4),
        c.toppings.map((t) => '${t.id}:${t.price}x${t.safeQty}').join(','),
      ].join(':'));
    }
    return parts.join('|');
  }

  String _orderSyncFingerprint(PosSaleOrder order) {
    final parts = <String>[
      'note=${order.note ?? ''}',
      'disc=${order.discount.toStringAsFixed(2)}',
    ];
    for (final l in order.lines) {
      parts.add([
        l.productId,
        l.variantId ?? '',
        l.unitName ?? '',
        l.qty.toStringAsFixed(4),
        l.unitPrice.toStringAsFixed(2),
        l.discountAmount.toStringAsFixed(2),
        l.lineNote ?? '',
        l.kitchenSentQty.toStringAsFixed(4),
        l.toppings.map((t) => '${t.id}:${t.price}x${t.qty}').join(','),
      ].join(':'));
    }
    return parts.join('|');
  }

  /// Đang chờ Tingee ở màn thanh toán: máy chủ tự chốt đơn ngay khi nhận tiền → vòng sync thấy ô
  /// trống sẽ xóa giỏ trước khi poll Tingee (3s) kịp chốt + in hóa đơn (SignalR rớt là gặp).
  bool get _holdSyncForTingee =>
      (_tabletPaymentStage || _mobilePayRoute != null) && _isWaitingTingeePayment();

  Future<void> _syncHeldDraftTabs() async {
    // Tab còn sửa chưa lưu mà mất lượt hẹn → hẹn lại (trước đây vòng sync chỉ kéo về, tab bẩn nằm im tới lần sửa sau).
    _requeueDirtyDraftTabs();
    // Giỏ sửa lúc mất mạng bị chặn vì máy khác giữ bàn → báo rõ / tự gửi khi máy đó nhả bàn.
    unawaited(_retryOfflineCartsBlockedByLock());
    // Tránh race: đang in tạm tính / báo bếp / checkout / autosave → bỏ qua vòng sync.
    if (_syncInFlight ||
        _parking ||
        _checkingOut ||
        _provisionalPrinting ||
        _kitchenSending ||
        _autosavingDraft ||
        _suspendDraftAutosave ||
        _holdSyncForTingee) {
      _syncPending = true;
      return;
    }
    _syncInFlight = true;
    _syncPending = false;
    try {
      await _ensureDeviceReady();
      if (!mounted) return;
      final deviceId = _posDeviceId;
      final deviceName = _posDeviceName;

      // 1) Metadata nhanh từ invoice-slots (lineCount / lock / version).
      // Không truyền số tab làm count — tránh server Ensure tạo lại slot vừa xóa.
      final slotsRes = await _api.getPosInvoiceSlots(
        count: 3,
        deviceId: deviceId,
        deviceName: deviceName,
      );
      if (!mounted) return;

      final needDetail = <_SellInvoiceTab>[];
      var metaChanged = false;
      if (slotsRes['isSuccess'] == true && slotsRes['data'] is Map) {
        final slotData = slotsRes['data'] as Map;
        final items = (slotData['items'] as List?) ?? [];
        final bySlot = <int, Map<String, dynamic>>{};
        for (final raw in items) {
          if (raw is! Map) continue;
          final m = Map<String, dynamic>.from(raw);
          final slot = (m['invoiceSlot'] is num)
              ? (m['invoiceSlot'] as num).toInt()
              : int.tryParse('${m['invoiceSlot']}') ?? 0;
          if (slot > 0) bySlot[slot] = m;
        }

        // Server thêm/xóa slot (máy khác hoặc prune) → đồng bộ lại tab UI.
        // Đang trong đơn bàn: không rebuild slot (tránh đè BAN* bằng TMP trống).
        final serverIds = bySlot.keys.toSet();
        final localIds = _tabs.map((t) => t.id).toSet();
        final inTableOrder = _tabs.any((t) => t.isTableBound);
        if (!inTableOrder &&
            serverIds.isNotEmpty &&
            (serverIds.length != localIds.length ||
                !serverIds.containsAll(localIds) ||
                !localIds.containsAll(serverIds))) {
          await _applyInvoiceSlotsPayload(slotData, hydrateAll: false);
          if (!mounted) return;
        }

        for (final tab in _tabs) {
          // Đơn bàn ngoài hệ thống slot TMP — không reconcile bằng invoice-slots.
          if (tab.isTableBound) continue;

          final m = bySlot[tab.id];
          if (m == null) continue;
          final newId = m['id']?.toString();
          final lc = m['lineCount'] is num
              ? (m['lineCount'] as num).toInt()
              : int.tryParse('${m['lineCount']}') ?? 0;
          final total = m['total'] is num
              ? (m['total'] as num).toDouble()
              : double.tryParse('${m['total']}') ?? 0;
          final ver = m['lockVersion'] is num
              ? (m['lockVersion'] as num).toInt()
              : int.tryParse('${m['lockVersion']}') ?? tab.lockVersion;
          final locked = m['isLocked'] == true;
          final byMeFlag = m['isLockedByMe'] == true;
          final effectivelyLockedRaw = _isEffectivelyLockedByOther(
            lineCount: lc,
            isLocked: locked,
            isLockedByMeFlag: byMeFlag,
            lockedByDeviceId: m['lockedByDeviceId']?.toString(),
          );
          final inGrace = _ignoreReadOnlyUntil != null &&
              DateTime.now().isBefore(_ignoreReadOnlyUntil!) &&
              identical(tab, _tab);
          final effectivelyLocked =
              effectivelyLockedRaw && !inGrace;

          // Snapshot trước khi đè meta — dùng để quyết định mustPull (qty/note/size).
          final prevLc = tab.serverLineCount;
          final prevTotal = tab.serverTotal;
          final prevVer = tab.lockVersion;
          final prevDraftId = tab.draftOrderId;
          var forceHydrate = false;

          if (newId != null &&
              newId.isNotEmpty &&
              tab.draftOrderId != null &&
              tab.draftOrderId != newId) {
            // Máy khác đã thanh toán / tạo draft mới cùng slot → đồng bộ ngược.
            // Không đè khi đang sửa local.
            if (tab.localDirty) continue;
            tab.draftOrderId = newId;
            tab.lockVersion = ver;
            tab.localDirty = false;
            tab.serverLineCount = lc;
            tab.serverTotal = total;
            if (tab.cart.isNotEmpty) {
              for (final line in List<_SellCartLine>.from(tab.cart)) {
                line.dispose();
              }
              tab.cart.clear();
            }
            forceHydrate = true;
            metaChanged = true;
          } else if (newId != null && tab.draftOrderId == null) {
            tab.draftOrderId = newId;
            forceHydrate = true;
            metaChanged = true;
          }

          // Server báo HĐ trống nhưng máy này còn dòng → bắt buộc pull (sau TT).
          // Không áp khi dirty — tránh xóa món vừa thêm vào bàn/giỏ.
          if (lc == 0 && tab.cart.isNotEmpty && !tab.localDirty) {
            forceHydrate = true;
            metaChanged = true;
          }

          // Đang sửa local: không lấy lineCount/total server đè, không cướp quyền.
          if (!tab.localDirty) {
            if (prevLc != lc ||
                (prevTotal - total).abs() > 0.009 ||
                prevVer != ver ||
                tab.draftReadOnly != effectivelyLocked) {
              tab.draftReadOnly = effectivelyLocked;
              if (effectivelyLocked) {
                tab.lockedByLabel = _lockHolderLabel(m);
              } else {
                tab.lockedByLabel = null;
              }
              if (!forceHydrate) {
                tab.serverLineCount = lc;
                tab.serverTotal = total;
              }
              metaChanged = true;
            }
          } else if (effectivelyLocked && !inGrace) {
            // Đang sửa — giữ localDirty, chỉ đánh dấu cần claim lúc lưu (không xóa giỏ).
            metaChanged = true;
          }

          final orderId = tab.draftOrderId;
          if (orderId == null || orderId.isEmpty) continue;

          final remoteAhead = ver > prevVer ||
              lc != prevLc ||
              (total - prevTotal).abs() > 0.009 ||
              prevDraftId != tab.draftOrderId ||
              (!tab.localDirty && lc != tab.cart.length);
          // Force hydrate sau TT / đổi draft id; còn lại chỉ pull khi không dirty.
          if (forceHydrate || (!tab.localDirty && remoteAhead)) {
            needDetail.add(tab);
          }
        }
      } else {
        // Fallback: không có slots → chỉ sync tab đang mở nếu không dirty.
        for (final tab in _tabs) {
          if (tab.draftOrderId != null &&
              !tab.localDirty &&
              (tab.draftReadOnly || identical(tab, _tab))) {
            needDetail.add(tab);
          }
        }
      }

      // Đơn bàn: không có trong invoice-slots — chỉ GET khi lệch dòng / remote ahead
      // (trước đây GET mọi tab bàn mỗi 4s → chậm khi mở bàn).
      for (final tab in _tabs) {
        if (!tab.isTableBound) continue;
        final oid = tab.draftOrderId;
        if (oid == null || oid.isEmpty) continue;
        if (tab.localDirty || needDetail.contains(tab)) continue;
        final lineMismatch =
            tab.serverLineCount > 0 && tab.cart.length != tab.serverLineCount;
        final activeNeedsRefresh =
            identical(tab, _tab) && tab.draftReadOnly;
        if (lineMismatch || activeNeedsRefresh) {
          needDetail.add(tab);
        }
      }

      // 2) GET chi tiết khi metadata báo remoteAhead.
      final toFetch = needDetail.where((t) => !_autosavingDraft).toList();
      var hydratedAny = false;
      if (toFetch.isNotEmpty) {
        final results = await Future.wait(toFetch.map((tab) async {
          final id = tab.draftOrderId;
          if (id == null) return null;
          final res = await _api.getPosSale(
            id,
            deviceId: deviceId,
            deviceName: deviceName,
          );
          return (tab: tab, res: res);
        }));
        if (!mounted) return;

        for (final item in results) {
          if (item == null) continue;
          final tab = item.tab;
          final res = item.res;

          if (res['isSuccess'] != true || res['data'] is! Map<String, dynamic>) {
            if (res['statusCode'] == 404) {
              await _reloadInvoiceSlot(tab.id);
            }
            continue;
          }

          final order =
              PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
          if (order.status != 'Draft') {
            await _reloadInvoiceSlot(tab.id);
            continue;
          }

          final remoteVer = order.lockVersion;
          final remoteLines = order.lines.length;
          final remoteTotal = order.total;
          final prevVer = tab.lockVersion;

          // Áp khóa theo device trước — máy giữ = nguồn; máy khác chỉ pull.
          _applyLockMetaFromMap(
              res['data'] as Map<String, dynamic>,
              tab: tab);
          final inGrace = _ignoreReadOnlyUntil != null &&
              DateTime.now().isBefore(_ignoreReadOnlyUntil!) &&
              identical(tab, _tab);
          if (inGrace && tab.draftReadOnly) {
            // Vừa Lấy quyền — đừng kéo lại readOnly/hydrate trong grace.
            tab.draftReadOnly = false;
            tab.lockedByLabel = null;
          }
          final heldByOther = tab.draftReadOnly;

          // Đang sửa trên máy giữ khóa: không đè giỏ (kể cả readOnly tạm thời).
          if (tab.localDirty) {
            continue;
          }

          final remoteFp = _orderSyncFingerprint(order);
          final localFp = _cartSyncFingerprint(tab);
          final contentChanged = remoteFp != localFp ||
              remoteVer != prevVer ||
              remoteLines != tab.cart.length ||
              (remoteTotal - tab.serverTotal).abs() > 0.009;

          tab.serverLineCount = remoteLines;
          tab.serverTotal = remoteTotal;

          if (!contentChanged || remoteFp == localFp) {
            // Chỉ cập nhật meta — tránh rebuild giỏ / toast khi ghi chú-SL đã khớp.
            tab.lockVersion = remoteVer;
            continue;
          }

          final epochBeforeHydrate = tab.cartEpoch;
          await _hydrateTabCartFromOrder(
            tab,
            order,
            orderJson: res['data'] as Map<String, dynamic>,
            readOnly: heldByOther,
            notify: false,
          );
          // Sửa / thêm món trong lúc nạp → giữ dirty để còn lưu (trước đây luôn bỏ dirty: món vừa bấm không lên máy chủ).
          if (tab.cartEpoch == epochBeforeHydrate) tab.localDirty = false;
          hydratedAny = true;
        }
      }

      // 3) Gia hạn khóa thật cho tab đang giữ (tránh TTL hết → 2 máy cùng sửa).
      await _renewHeldDraftLocks(
        deviceId: deviceId,
        deviceName: deviceName,
      );

      if (mounted && (metaChanged || hydratedAny)) setState(() {});
    } finally {
      _syncInFlight = false;
      if (_syncPending && mounted) {
        _syncPending = false;
        // Chạy lại sau thao tác in/lưu — tránh mất cập nhật từ máy khác.
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted) unawaited(_syncHeldDraftTabs());
        });
      }
    }
  }

  Future<void> _heartbeatHeldDraftLocks() => _syncHeldDraftTabs();

  /// Gia hạn TTL khóa cho tab đang giữ — bỏ qua khi đang xem sơ đồ / đã nhả khóa.
  Future<void> _renewHeldDraftLocks({
    String? deviceId,
    String? deviceName,
  }) async {
    if (_floorMapVisible) return;
    if (deviceId == null ||
        deviceId.isEmpty ||
        deviceName == null ||
        deviceName.isEmpty) {
      return;
    }
    final held = _tabs
        .where((t) {
          final id = t.draftOrderId;
          if (id == null || id.isEmpty) return false;
          if (t.draftReadOnly) return false;
          if (_floorReleasedOrderIds.contains(id)) return false;
          return true;
        })
        .toList();
    if (held.isEmpty) return;
    await Future.wait(held.map((tab) async {
      final id = tab.draftOrderId;
      if (id == null || id.isEmpty) return;
      try {
        final res = await _api.heartbeatPosSaleDraftLock(
          id,
          deviceId: deviceId,
          deviceName: deviceName,
        );
        if (!mounted) return;
        if (res['isSuccess'] == true && res['data'] is Map) {
          _applyLockMetaFromMap(
            Map<String, dynamic>.from(res['data'] as Map),
            tab: tab,
          );
          tab.draftReadOnly = false;
          tab.lockedByLabel = null;
        } else if (res['statusCode'] == 409) {
          if (res['data'] is Map) {
            _applyLockMetaFromMap(
              Map<String, dynamic>.from(res['data'] as Map),
              tab: tab,
            );
          } else {
            tab.draftReadOnly = true;
          }
        }
      } catch (_) {}
    }));
  }

  /// Xóa giỏ/draft local khi đơn trên server không còn là Draft (đã TT / hủy…).
  void _invalidateStaleDraftTab(
    _SellInvoiceTab tab, {
    required String title,
    required String message,
    bool asInfo = false,
  }) {
    if (!mounted) return;
    final index = _tabs.indexOf(tab);
    if (index < 0) return;

    if (asInfo) {
      NotificationOverlayManager().showInfo(title: title, message: message);
    } else {
      NotificationOverlayManager().showError(title: title, message: message);
    }

    setState(() {
      tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
      tab.sellerEmployeeId = _defaultSellerEmployeeId;
      if (index == _activeTab) {
        _customerSuggestions = [];
        _syncPaidAmount();
      }
    });
    _restartDraftLockHeartbeat();
  }

  /// Đối chiếu 1 tab với server. Trả về true nếu đã xóa tab (không còn Draft).
  Future<bool> _reconcileDraftTabAgainstServer(_SellInvoiceTab tab) async {
    final orderId = tab.draftOrderId;
    if (orderId == null || orderId.isEmpty) return false;

    final res = await _api.getPosSale(orderId);
    if (!mounted) return false;

    if (res['isSuccess'] != true || res['data'] is! Map<String, dynamic>) {
      final code = res['statusCode'];
      if (code == 404 || code == 403) {
        _invalidateStaleDraftTab(
          tab,
          title: 'Đơn không còn',
          message:
              '${tab.draftOrderNo ?? 'Đơn tạm'} không còn trên server — đã xóa khỏi tab',
        );
        return true;
      }
      return false;
    }

    final order = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
    if (order.status == 'Draft') {
      _applyLockMetaFromMap(res['data'] as Map<String, dynamic>, tab: tab);
      return false;
    }

    final paid = order.status == 'Completed';
    final no = order.orderNo.isNotEmpty ? order.orderNo : (tab.draftOrderNo ?? '');
    _invalidateStaleDraftTab(
      tab,
      title: paid ? 'Đơn đã thanh toán' : 'Đơn không còn tạm',
      message: paid
          ? 'Mã $no đã thanh toán trên máy khác — đã xóa khỏi tab này'
          : 'Mã $no (${order.status}) — đã xóa khỏi tab này',
      asInfo: paid,
    );
    return true;
  }

  Future<void> _reconcileAllHeldDraftTabs() async {
    final held = _tabs
        .where((t) => t.draftOrderId != null && t.draftOrderId!.isNotEmpty)
        .toList();
    for (final tab in held) {
      if (!mounted) return;
      await _reconcileDraftTabAgainstServer(tab);
    }
  }

  /// Tab local có draftId nhưng không còn trong danh sách Draft server → đối chiếu.
  Future<void> _reconcileHeldDraftsMissingFrom(List<PosSaleOrder> drafts) async {
    final ids = drafts.map((d) => d.id).toSet();
    final stale = _tabs
        .where((t) {
          final id = t.draftOrderId;
          return id != null && id.isNotEmpty && !ids.contains(id);
        })
        .toList();
    for (final tab in stale) {
      if (!mounted) return;
      await _reconcileDraftTabAgainstServer(tab);
    }
  }

  Future<({List<PosSaleOrder> drafts, String? loadError})> _fetchServerDrafts() async {
    try {
      final res = await _api.getPosSales(
        statuses: const ['Draft'],
        page: 1,
        pageSize: 40,
      );
      if (res['isSuccess'] == true && res['data'] is Map) {
        final data = res['data'] as Map;
        final drafts = ((data['items'] as List?) ?? [])
            .whereType<Map>()
            .map((e) => PosSaleOrder.fromJson(Map<String, dynamic>.from(e)))
            .where((o) => o.status == 'Draft')
            .toList();
        return (drafts: drafts, loadError: null);
      }
      return (
        drafts: <PosSaleOrder>[],
        loadError: res['message']?.toString() ?? 'Không tải được đơn tạm',
      );
    } catch (_) {
      return (
        drafts: <PosSaleOrder>[],
        loadError: 'Không tải được đơn tạm',
      );
    }
  }

  bool _isLockConflict(Map<String, dynamic> res) =>
      res['isSuccess'] != true && res['statusCode'] == 409;

  /// 409 do serialization / trùng mã HD–phiếu thu — khác khóa máy (được phép retry 1 lần).
  bool _isRetryableCheckoutConflict(Map<String, dynamic> res) {
    if (res['isSuccess'] == true || res['statusCode'] != 409) return false;
    final msg = (res['message'] ?? res['errors'] ?? '').toString().toLowerCase();
    return msg.contains('xung đột') ||
        msg.contains('trùng mã') ||
        msg.contains('đồng thời') ||
        msg.contains('serialization');
  }

  void _notifyLockConflict(Map<String, dynamic> res, {required String title}) {
    NotificationOverlayManager().showError(
      title: title,
      message: res['message']?.toString() ??
          'Đơn đang được máy khác giữ.',
    );
  }

  Future<void> _handleMutationLockConflict(
    Map<String, dynamic> res, {
    required String title,
  }) async {
    _notifyLockConflict(res, title: title);
    await _reconcileDraftTabAgainstServer(_tab);
    _maybeSuggestDraftLock();
  }

  bool _draftLockHintShown = false;

  /// HĐ quầy dùng chung giữa các máy: chưa bật «Khóa HĐ khi nhiều máy» mà 2 máy cùng sửa 1 HĐ
  /// → gợi ý (1 lần / phiên, chỉ người được sửa thiết lập). Không tự đổi thiết lập cửa hàng.
  void _maybeSuggestDraftLock() {
    if (_draftLockHintShown || !mounted) return;
    if (_industrySettings?.enableMultiDeviceDraftLock == true) return;
    if (_tab.isTableBound) return;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canEditPosSetup()) return;
    _draftLockHintShown = true;
    unawaited(showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Nhiều máy cùng sửa một hóa đơn')),
        content: Text(tr(
            'Hóa đơn quầy dùng chung giữa các máy bán. Để 2 máy không sửa đè nhau, bật '
            '«Khóa đơn tạm đa máy» trong Thiết lập SBOX → Bán hàng. '
            'Khi bật, hóa đơn đang mở ở máy này sẽ báo «đang được mở» trên máy khác.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Đã hiểu')),
          ),
        ],
      ),
    ));
  }

  /// Đơn đã báo «món không còn trong danh mục» — báo một lần mỗi đơn, không lặp mỗi lần đồng bộ nền.
  final Set<String> _orphanWarnedOrderIds = <String>{};

  /// Hàng tạm cho dòng đơn không tải được hàng hóa: giữ đúng id / tên / ĐVT / giá trên đơn để giỏ hiện và
  /// thu ngân bỏ được món. Không tính kho (dịch vụ), không VAT riêng — máy chủ tính lại khi lưu.
  PosProduct _orphanLineProduct(PosSaleOrderLine line) => PosProduct(
        id: line.productId,
        productCode: line.productCode ?? '',
        name: line.productName.isEmpty ? tr('Món không còn trong danh mục') : line.productName,
        productType: PosProductType.service,
        basePrice: line.unitPrice,
        baseUnitName: (line.unitName ?? '').isEmpty ? 'Cái' : line.unitName!,
        vatRate: 0,
        isActive: false,
      );

  Future<Map<String, PosProduct>> _resolveDraftProducts(
      Iterable<PosSaleOrderLine> lines) =>
      _resolveProductsByIds(lines
          .map((l) => l.productId)
          .where((id) => id.isNotEmpty)
          .toSet());

  /// Lấy hàng hóa theo id: lưới đang mở → bộ đệm danh mục → API (chỉ những id còn thiếu).
  Future<Map<String, PosProduct>> _resolveProductsByIds(Set<String> ids) async {
    final resolved = <String, PosProduct>{};

    for (final id in ids) {
      final fromGrid = _productGridKey.currentState?.findCatalogProduct(id);
      if (fromGrid != null) resolved[id] = fromGrid;
    }

    final storeId = _storeId?.trim() ?? '';
    if (storeId.isNotEmpty) {
      final cached = await PosSellCatalogCache.instance.read(storeId);
      if (cached != null) {
        for (final p in cached.items) {
          if (ids.contains(p.id) && !resolved.containsKey(p.id)) {
            resolved[p.id] = p;
          }
        }
      }
    }

    final missing = ids.where((id) => !resolved.containsKey(id)).toList();
    if (missing.isNotEmpty) {
      final responses =
          await Future.wait(missing.map((id) => _api.getPosProduct(id)));
      for (var i = 0; i < missing.length; i++) {
        final res = responses[i];
        if (res['isSuccess'] == true && res['data'] is Map<String, dynamic>) {
          resolved[missing[i]] =
              PosProduct.fromJson(res['data'] as Map<String, dynamic>);
        }
      }
    }
    // Danh mục / bộ đệm bán hàng không kèm món con combo — mở lại đơn rồi báo / hủy bếp vẫn phải ghi đủ.
    final combos = resolved.values
        .where((p) => p.productType == PosProductType.combo && !(p.comboLines?.isNotEmpty ?? false))
        .toList();
    if (combos.isNotEmpty) {
      for (final p in await Future.wait(combos.map(_withComboLines))) {
        resolved[p.id] = p;
      }
    }
    return resolved;
  }

  /// Món con combo đã tải theo id combo (danh sách hàng lúc bán không kèm, phải lấy chi tiết).
  final Map<String, List<PosComboLine>> _comboLinesCache = {};

  Future<PosProduct> _withComboLines(PosProduct p) async {
    if (p.productType != PosProductType.combo || (p.comboLines?.isNotEmpty ?? false)) return p;
    var lines = _comboLinesCache[p.id];
    // Mất mạng: không chờ — thêm món vẫn nhanh, phiếu bếp chỉ thiếu món con.
    if (lines == null && PosNetworkMonitor.instance.reachable.value) {
      try {
        final res = await _api.getPosProduct(p.id).timeout(const Duration(seconds: 4));
        if (res['isSuccess'] == true && res['data'] is Map) {
          lines = PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map)).comboLines ?? const [];
          _comboLinesCache[p.id] = lines;
        }
      } catch (_) {}
    }
    return (lines == null || lines.isEmpty) ? p : p.copyWith(comboLines: lines);
  }

  Future<Map<String, PosProductVariant>> _resolveDraftVariants(
    Map<String, PosProduct> products,
    Iterable<PosSaleOrderLine> lines,
  ) async {
    final byProduct = <String, String>{};
    for (final line in lines) {
      final vid = line.variantId;
      if (vid != null && vid.isNotEmpty) {
        byProduct[line.productId] = vid;
      }
    }
    final resolved = <String, PosProductVariant>{};
    final fetchProductIds = <String>[];

    for (final entry in byProduct.entries) {
      final p = products[entry.key];
      if (p == null) continue;
      final embedded = p.variants
          ?.where((v) => v.id == entry.value)
          .firstOrNull;
      if (embedded != null) {
        resolved[entry.value] = embedded;
      } else {
        fetchProductIds.add(entry.key);
      }
    }

    final uniqueFetch = fetchProductIds.toSet().toList();
    if (uniqueFetch.isNotEmpty) {
      final responses = await Future.wait(
        uniqueFetch.map((pid) => _api.getPosProductVariants(pid)),
      );
      for (var i = 0; i < uniqueFetch.length; i++) {
        final res = responses[i];
        if (res['isSuccess'] != true || res['data'] is! List) continue;
        final variants = (res['data'] as List)
            .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>));
        final wanted = byProduct[uniqueFetch[i]];
        if (wanted == null) continue;
        final match = variants.where((v) => v.id == wanted).firstOrNull;
        if (match != null) resolved[wanted] = match;
      }
    }
    return resolved;
  }

  Future<void> _loadDraftIntoActiveTab(
    String orderId, {
    bool silent = false,
    bool viewOnlyOnConflict = false,
    bool forceClaim = false,
    int? attachEpoch,
  }) async {
    await _ensureDeviceReady();
    if (_tableAttachStale(attachEpoch)) return;
    _suspendDraftAutosave = true;
    var orderJson = await _fetchDraftOrderJson(orderId);
    if (_tableAttachStale(attachEpoch)) return;
    if (orderJson == null) {
      _suspendDraftAutosave = false;
      NotificationOverlayManager().showError(
        title: 'Lỗi',
        message: tr('Không tải được đơn tạm'),
      );
      return;
    }
    final order = PosSaleOrder.fromJson(orderJson);
    if (order.status != 'Draft') {
      _suspendDraftAutosave = false;
      NotificationOverlayManager().showError(
        title: 'Không phải đơn tạm',
        message: tr('Chỉ tiếp tục được đơn ở trạng thái tạm'),
      );
      return;
    }

    final switchingOrder = (_tab.draftOrderId ?? '') != orderId;
    var readOnly = false;
    Map<String, dynamic>? lockData;
    if (_tableAttachStale(attachEpoch)) return;
    setState(() {
      final switchingTable = switchingOrder && _tab.isTableBound;
      final keepLocalCart =
          !switchingTable && _tab.localDirty && _tab.cart.isNotEmpty;
      if (switchingOrder && !keepLocalCart) {
        _tab.reset(
          defaultVatRate: _storeSettings.defaultVatRate,
          store: _storeSettings,
          keepTableBinding: _tab.isTableBound,
        );
      }
      _tab.draftOrderId = order.id;
      _tab.draftOrderNo = order.orderNo;
      _tab.sellerEmployeeId = _defaultSellerEmployeeId;
      _tab.lockVersion = order.lockVersion;
      _tab.serverLineCount = order.lines.length;
      _tab.serverTotal = order.total;
      if (!keepLocalCart) {
        _tab.localDirty = false;
      }
    });
    if (forceClaim) {
      final ok = await _forceClaimActiveDraft(
        quiet: true,
        forceTake: true,
        restartSync: false,
      );
      if (_tableAttachStale(attachEpoch) || !ok) {
        if (mounted && !_tableAttachStale(attachEpoch)) {
          setState(() {
            if (switchingOrder) {
              _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
              _tab.sellerEmployeeId = _defaultSellerEmployeeId;
            }
          });
          _suspendDraftAutosave = false;
          NotificationOverlayManager().showError(
            title: 'Không lấy được quyền',
            message: _tab.lockedByLabel != null
                ? 'Bàn vẫn đang mở trên ${_tab.lockedByLabel}'
                : 'Thử lại sau vài giây',
          );
        }
        return;
      }
      readOnly = false;
      // GET lại sau claim — tránh lockVersion cũ + meta khóa máy kia.
      orderJson = await _fetchDraftOrderJson(orderId);
      if (_tableAttachStale(attachEpoch)) return;
      if (orderJson == null) {
        _suspendDraftAutosave = false;
        NotificationOverlayManager().showError(
          title: 'Lỗi',
          message: tr('Đã lấy quyền nhưng chưa tải lại được đơn — thử mở lại bàn'),
        );
        return;
      }
    } else {
      final access = await _claimOrViewDraft(
        orderId,
        silentViewOnConflict: viewOnlyOnConflict || silent,
      );
      if (_tableAttachStale(attachEpoch) || access == null) {
        if (mounted && !_tableAttachStale(attachEpoch)) {
          _suspendDraftAutosave = false;
        }
        return;
      }
      readOnly = access.readOnly;
      lockData = access.lock;
    }

    if (_tableAttachStale(attachEpoch)) return;
    final freshOrder = PosSaleOrder.fromJson(orderJson);
    setState(() {
      _tab.draftReadOnly = readOnly;
      _tab.serverLineCount = freshOrder.lines.length;
      _tab.serverTotal = freshOrder.total;
      if (!_tab.localDirty) {
        _tab.localDirty = false;
      }
      if (lockData != null) {
        _applyLockMetaFromMap(lockData);
        if (readOnly || _isLockedByAnotherDevice(lockData)) {
          _tab.draftReadOnly = true;
          _tab.lockedByLabel ??= _lockHolderLabel(lockData);
        }
      } else if (!readOnly) {
        _applyLockMetaFromMap(orderJson);
        _tab.draftReadOnly = false;
        _tab.lockedByLabel = null;
      } else {
        _applyLockMetaFromMap(orderJson);
        _tab.lockedByLabel = freshOrder.lockBadgeLabel;
      }
    });

    await _hydrateTabCartFromOrder(
      _tab,
      freshOrder,
      orderJson: orderJson,
      readOnly: _tab.draftReadOnly,
      notify: false,
      force: true,
      attachEpoch: attachEpoch,
    );

    if (_tableAttachStale(attachEpoch)) return;
    if (!_tab.localDirty) {
      setState(() => _tab.localDirty = false);
    }
    _restartDraftLockHeartbeat();
    await _verifyTableCartHydrated(orderId, attachEpoch: attachEpoch);
    if (_tableAttachStale(attachEpoch)) return;
    if (!silent) {
      _suspendDraftAutosave = false;
    }
    // Không toast tải đơn tạm — tránh che màn bán hàng mỗi lần mở bàn.
  }

  Future<void> _onBarcodeScanned(String code, {bool mergeIfSame = true}) async {
    final trimmed = code.trim();
    if (trimmed.isEmpty) return;
    // Mã cân điện tử: tách mã hàng (PLU) + trọng lượng / thành tiền → thêm đúng số lượng.
    final scale = PosScaleBarcodeConfig.parse(_industrySettings?.extraJson).decode(trimmed);
    if (scale != null) {
      var pick = await lookupOrPickPosProduct(context, _api, scale.plu, warnIfNoStock: !_allowNegativeStock);
      final noZeros = scale.plu.replaceFirst(RegExp(r'^0+'), '');
      if (pick == null && noZeros.isNotEmpty && noZeros != scale.plu && mounted) {
        pick = await lookupOrPickPosProduct(context, _api, noZeros,
            notifyNotFound: true, warnIfNoStock: !_allowNegativeStock);
      }
      if (!mounted || pick == null) return;
      // Tem ghi thành tiền → chia theo giá của bảng giá đang chọn (trước dùng giá gốc → sai khối lượng).
      final price = resolvePosPriceListPrice(
            _currentPriceOverrides,
            productId: pick.product.id,
            variantId: pick.variantId,
            unitId: pick.unitId,
          ) ??
          pick.product.basePrice;
      // Tem «thành tiền»: SL 4 số lẻ (cột SL lưu 4 số) — giá × SL làm tròn ra đúng tiền in trên tem
      // (trước đây 3 số lẻ: tem 33.330đ, giá 150.000 → SL 0,222 → thu 33.300đ).
      // Tem trọng lượng ghi kg → SL theo đơn vị gốc (gram / lạng / kg).
      final qty = scale.isWeight
          ? posScaleQtyFromKg(scale.value, pick.product.baseUnitName)
          : (price > 0 ? double.parse((scale.value / price).toStringAsFixed(4)) : 1.0);
      await _addPick(pick, mergeIfSame: false, addQty: qty);
      return;
    }
    final pick = await lookupOrPickPosProduct(context, _api, trimmed,
        notifyNotFound: true, warnIfNoStock: !_allowNegativeStock);
    if (!mounted) return;
    if (pick == null) return;
    await _addPick(pick, mergeIfSame: mergeIfSame);
  }

  Future<void> _openNewProduct() async {
    final type = await showPosProductTypePicker(context);
    if (type == null || !mounted) return;
    final saved = await PosProductEditorPage.open(
      context,
      productType: type,
    );
    if (saved == true && mounted) {
      ScreenRefreshNotifier.refreshPosProducts();
      ScreenRefreshNotifier.refreshPosSellProductGrid();
      _productGridKey.currentState?.reload();
    }
  }

  /// Chọn món/hàng từ catalog mẫu Super Admin → sửa giá + nhóm → thêm vào giỏ.
  Future<void> _openSampleCatalog() async {
    final created = await showPosSampleCatalogPicker(
      context,
      _api,
      initialKind: _sellProfile.sampleCatalogKind,
    );
    if (created == null || !mounted) return;
    ScreenRefreshNotifier.refreshPosProducts();
    ScreenRefreshNotifier.refreshPosSellProductGrid();
    _productGridKey.currentState?.reload();
    await _addPick(
      PosPurchaseLookupPick(product: created),
      mergeIfSame: true,
    );
  }

  final Map<String, PosProductVariant> _variantByKey = {};

  Future<PosProductVariant?> _resolveVariant(String productId, String variantId) async {
    final key = '$productId|$variantId';
    final hit = _variantByKey[key];
    if (hit != null) return hit;
    final res = await _api.getPosProductVariants(productId);
    if (res['isSuccess'] != true || res['data'] is! List) return null;
    for (final e in res['data'] as List) {
      if (e is! Map) continue;
      final v = PosProductVariant.fromJson(Map<String, dynamic>.from(e));
      _variantByKey['$productId|${v.id}'] = v;
    }
    return _variantByKey[key];
  }

  void _syncPaidAmount() {
    _recalcTotals();
    _ensureDefaultPaymentLines();
    // Đổi bảng giá / tổng: luôn chỉnh dòng TT để tổng = số tiền khách cần trả.
    _distributePaymentsToDue();
  }

  /// Mặc định: chỉ tiền mặt — chọn CK / cả hai bằng nút nhanh.
  void _ensureDefaultPaymentLines([_SellInvoiceTab? forTab]) {
    final tab = forTab ?? _tab;
    if (tab.paymentLines.isEmpty) {
      tab.paymentLines
          .add(_SellPaymentLine(sourceKey: _PosPaymentSource.cashKey));
    }
  }

  /// Phân bổ / chỉnh số tiền các nguồn = [_grandTotal].
  void _distributePaymentsToDue() {
    if (_tab.paymentLines.isEmpty) {
      _tab.paymentLines
          .add(_SellPaymentLine(sourceKey: _PosPaymentSource.cashKey));
    }
    if (_tab.payOnDebt && _tab.paymentLines.every((l) => l.amount <= 0)) {
      _tab.paidAmount = _effectivePaidAmount;
      _tab.paidManuallyEdited = false;
      _tab._paidCtrl.text = _moneyFmt.format(_tab.paidAmount);
      return;
    }
    _tab.payOnDebt = false;
    final due = (_grandTotal - _tab.reservationDepositApplied)
            .clamp(0.0, double.infinity) +
        _oldDebtToCollect;
    if (_tab.paymentLines.length == 1 || !_tab.paymentsManuallyEdited) {
      // Số tiền vừa được điền lại = số cần trả → không còn là «chỉnh tay». Trước đây cờ vẫn true
      // (khách đưa 200k lần trước) nên đổi giảm giá sau đó không cập nhật ô tiền → «Đơn còn thiếu».
      _tab.paymentsManuallyEdited = false;
      // Chưa chỉnh tay: toàn bộ vào dòng đầu, các dòng còn lại = 0.
      for (var i = 0; i < _tab.paymentLines.length; i++) {
        final pay = _tab.paymentLines[i];
        final amt = i == 0 ? due : 0.0;
        pay.amount = amt;
        pay.amountCtrl.text = amt > 0 ? _moneyFmt.format(amt) : '';
      }
    } else if (_resyncMixedAutoTransfer()) {
      // «Tiền mặt + CK» chưa gõ số CK: giữ số tiền mặt, dòng CK = phần còn lại.
    } else {
      // Đã tách nguồn: giữ các dòng sau, chỉnh dòng đầu cho khớp tổng cần trả.
      var rest = 0.0;
      for (var i = 1; i < _tab.paymentLines.length; i++) {
        rest += _tab.paymentLines[i].amount;
      }
      if (rest > due) {
        for (var i = 1; i < _tab.paymentLines.length; i++) {
          _tab.paymentLines[i].amount = 0;
          _tab.paymentLines[i].amountCtrl.text = '';
        }
        rest = 0;
      }
      final firstAmt = (due - rest).clamp(0.0, due);
      final first = _tab.paymentLines.first;
      first.amount = firstAmt;
      first.amountCtrl.text = firstAmt > 0 ? _moneyFmt.format(firstAmt) : '';
    }
    _tab.paidAmount = _effectivePaidAmount;
    _tab.paidManuallyEdited = false;
    _tab._paidCtrl.text = _moneyFmt.format(_tab.paidAmount);
  }

  void _onDiscountInputChanged(String raw, {VoidCallback? onMutate}) {
    if (!_guardReadOnlyEdit()) return;
    var v = _parseMoneyInput(raw);
    // Chặn vượt trần: 150% trước đây vẫn nhận (ô hiện 150%, tiền giảm âm thầm cắt về bằng tổng).
    if (_tab.discountIsPercent && v > 100) {
      v = 100;
      if (_tab._discountCtrl.text != '100') _tab._discountCtrl.text = '100';
      NotificationOverlayManager().showWarning(
        title: 'Đã chỉnh về 100%',
        message: tr('Giảm giá đơn tối đa 100%.'),
      );
    } else if (!_tab.discountIsPercent && v > _afterLineDiscount && _afterLineDiscount > 0) {
      v = _afterLineDiscount;
    }
    // Giảm theo tiền: bàn phím trả «3000» thô → hiện «3.000» như ô tiền mặt.
    if (!_tab.discountIsPercent) {
      final shown = v > 0 ? _moneyFmt.format(v) : '';
      if (_tab._discountCtrl.text != shown) _tab._discountCtrl.text = shown;
    }
    setState(() {
      _tab.discountInput = v;
      if (!_tab.paidManuallyEdited && !_tab.paymentsManuallyEdited) {
        _syncPaidAmount();
      } else {
        _recalcTotals();
        _resyncMixedAutoTransfer();
      }
    });
    _notifyPaymentUi(onMutate);
    // Chưa đồng bộ — chỉ khi chọn preset / áp dụng.
  }

  void _setDiscountMode(bool isPercent, {VoidCallback? onMutate}) {
    if (!_guardReadOnlyEdit()) return;
    if (_tab.discountIsPercent == isPercent) return;
    setState(() {
      _tab.discountIsPercent = isPercent;
      _tab.discountInput = 0;
      _tab._discountCtrl.text = '0';
      if (!_tab.paidManuallyEdited && !_tab.paymentsManuallyEdited) {
        _syncPaidAmount();
      } else {
        _recalcTotals();
        _resyncMixedAutoTransfer();
      }
    });
    _notifyPaymentUi(onMutate);
    _scheduleDraftAutosave();
  }

  void _onSurchargeInputChanged(String raw, {VoidCallback? onMutate}) {
    if (!_guardReadOnlyEdit()) return;
    final v = _parseMoneyInput(raw);
    // Phụ thu theo tiền: bàn phím trả «10000» thô → hiện «10.000» như ô giảm giá / tiền mặt.
    if (!_tab.surchargeIsPercent) {
      final shown = v > 0 ? _moneyFmt.format(v) : '';
      if (_tab._surchargeCtrl.text != shown) _tab._surchargeCtrl.text = shown;
    }
    setState(() {
      _tab.surchargeInput = v;
      if (!_tab.paidManuallyEdited && !_tab.paymentsManuallyEdited) {
        _syncPaidAmount();
      } else {
        _recalcTotals();
        _resyncMixedAutoTransfer();
      }
    });
    _notifyPaymentUi(onMutate);
  }

  void _setSurchargeMode(bool isPercent, {VoidCallback? onMutate}) {
    if (!_guardReadOnlyEdit()) return;
    if (_tab.surchargeIsPercent == isPercent) return;
    setState(() {
      _tab.surchargeIsPercent = isPercent;
      _tab.surchargeInput = 0;
      _tab._surchargeCtrl.text = '0';
      if (!_tab.paidManuallyEdited && !_tab.paymentsManuallyEdited) {
        _syncPaidAmount();
      } else {
        _recalcTotals();
        _resyncMixedAutoTransfer();
      }
    });
    _notifyPaymentUi(onMutate);
    _scheduleDraftAutosave();
  }

  void _onDeliveryFeeInputChanged(String raw, {VoidCallback? onMutate}) {
    if (!_guardReadOnlyEdit()) return;
    final v = _parseMoneyInput(raw);
    final shown = v > 0 ? _moneyFmt.format(v) : '';
    if (_tab._deliveryFeeCtrl.text != shown) _tab._deliveryFeeCtrl.text = shown;
    setState(() {
      _tab.deliveryFee = v;
      if (!_tab.paidManuallyEdited && !_tab.paymentsManuallyEdited) {
        _syncPaidAmount();
      } else {
        _recalcTotals();
        _resyncMixedAutoTransfer();
      }
    });
    _notifyPaymentUi(onMutate);
  }

  Widget _surchargeModeChip(String label, bool isPercent, {VoidCallback? onMutate}) {
    final selected = _tab.surchargeIsPercent == isPercent;
    return Material(
      color: selected ? PosTheme.kiotBlueLight : Colors.white,
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        onTap: () => _setSurchargeMode(isPercent, onMutate: onMutate),
        borderRadius: BorderRadius.circular(4),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: selected ? _kiotBlue : PosTheme.border),
          ),
          child: Text(
            tr(label),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? _kiotBlue : PosTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _confirmKitchenVoidPrintNow({
    required String productName,
    required double qty,
  }) async {
    // In phiếu hủy thẳng — không hỏi xác nhận (ít thao tác trên sàn cảm ứng).
    return true;
  }

  Future<void> _showReturnGoodsDialog(_SellCartLine line) async {
    if (!await _ensureCanEditActiveDraft()) return;
    if (!mounted) return;
    final current = line.qty;
    // Dòng SL lẻ dưới 1 (0,5 kg): mặc định trả hết phần đó — «1» vượt SL đang có, nút Trả bị khóa.
    final returnCtrl = TextEditingController(
        text: current >= 1 ? '1' : PosQtyRules.format(current));
    final result = await showDialog<double>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final raw = returnCtrl.text.trim().replaceAll(',', '.');
            final returnQty = double.tryParse(raw) ?? 0;
            final usedQty = (current - returnQty).clamp(0.0, current);
            final valid = returnQty > 0 && returnQty <= current;
            String fmt(double v) =>
                v % 1 == 0 ? v.toInt().toString() : _qtyFmt.format(v);
            // Số gợi ý 1…24 (không quá SL hiện có) — bấm 1 lần thay vì mở bàn phím số.
            final quickMax = math.min(24, current.floor());
            return AlertDialog(
              title: Text(tr('Trả hàng')),
              content: SizedBox(
                width: 400,
                child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr('«${line.product.name}»'),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  Text(tr('Số lượng hiện tại: ${fmt(current)}')),
                  const SizedBox(height: 10),
                  PosNoSoftKeyboardField(
                    controller: returnCtrl,
                    allowDecimal: true,
                    autofocus: true,
                    keypadTitle: 'Số lượng trả',
                    decoration: InputDecoration(
                      labelText: tr('Số lượng khách trả lại'),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => setLocal(() {}),
                  ),
                  if (quickMax >= 1) ...[
                    const SizedBox(height: 10),
                    PosQuickNumberChips(
                      max: quickMax,
                      selected: returnQty,
                      onPick: (n) => setLocal(() => returnCtrl.text = '$n'),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Text(tr('Số lượng khách dùng: ${fmt(usedQty)}'),
                    style: TextStyle(
                      color: valid ? SboxColors.successText : Colors.red.shade700,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (_isTableOrderMode && line.kitchenSentQty > 0) ...[
                    const SizedBox(height: 8),
                    Text(tr('${tr('Đã báo bếp: ')}${fmt(line.kitchenSentQty)} — sẽ in phiếu hủy '
                      'cho phần trả đã gửi bếp.'),
                      style: const TextStyle(
                          fontSize: 12, color: PosTheme.textSecondary),
                    ),
                  ],
                ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy')),
                ),
                FilledButton(
                  onPressed: valid ? () => Navigator.pop(ctx, returnQty) : null,
                  style: FilledButton.styleFrom(
                      backgroundColor: Colors.red.shade700),
                  child: Text(tr('Xác nhận in phiếu')),
                ),
              ],
            );
          },
        );
      },
    );
    returnCtrl.dispose();
    if (result == null || result <= 0 || !mounted) return;

    final returnQty = result > current ? current : result;
    final productName = line.product.name;
    final kitchenVoid =
        _isTableOrderMode ? returnQty.clamp(0.0, line.kitchenSentQty) : 0.0;
    final nextQty = current - returnQty;
    final ticket = kitchenVoid > 0
        ? KitchenTicketLine(
            productName: productName,
            qty: kitchenVoid,
            unitName: line.unitLabel,
            note: line.kitchenNoteFor(kitchenVoid),
            productId: line.product.id,
            sentBefore: line.kitchenSentQty,
            lineKey: '${line.rowId}',
          )
        : null;

    CancelReturnReasonResult? voidReason;
    if (ticket != null) {
      voidReason = await _promptKitchenVoidReason();
      if (voidReason == null || !mounted) return;
      if (!await _ensureVoidSentPermission() || !mounted) return;
      if (!await _ensureAfterBillApproval('hủy món') || !mounted) return;
    }

    setState(() {
      if (kitchenVoid > 0) {
        line.kitchenSentQty =
            (line.kitchenSentQty - kitchenVoid).clamp(0.0, double.infinity);
      }
      if (nextQty <= 0) {
        line.dispose();
        if (_expandedCartRowId == line.rowId) {
          _expandedCartRowId = null;
          _expandedCartMode = null;
        }
        _tab.cart.remove(line);
      } else {
        line.qty = nextQty;
        if (line.kitchenSentQty > nextQty) line.kitchenSentQty = nextQty;
        if (line.warehouseSlipPrintedQty > nextQty) {
          line.warehouseSlipPrintedQty = nextQty;
        }
        if (line.cupLabelPrintedQty > nextQty) {
          line.cupLabelPrintedQty = nextQty;
        }
      }
      _syncPaidAmount();
    });
    _scheduleDraftAutosave();
    if (ticket != null) {
      await _voidKitchenSentLines([ticket], reasonResult: voidReason);
    } else {
      NotificationOverlayManager().showSuccess(
        title: 'Đã trả hàng',
        message: '«$productName» × ${_qtyFmt.format(returnQty)}',
      );
    }
  }

  Future<void> _removeLine(int index) async {
    if (!await _ensureCanEditActiveDraft()) return;
    final timedLine = _tab.cart[index];
    final timedFrom = timedLine.timerStartedAt ?? _tab.serviceStartedAt;
    if (timedLine.product.isTimedService && timedFrom != null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded, color: SboxColors.danger, size: 40),
          title: Text(tr('Xóa tiền giờ?')),
          content: Text(tr('Phòng đang tính giờ từ ${DateFormat('HH:mm').format(timedFrom.toLocal())}. '
              'Xóa dòng này là mất thời gian đã tính — chỉ xóa khi thêm nhầm.\n\n'
              'Tạm ngưng thì bấm «Dừng», khách về thì bấm «Kết thúc».')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không xóa'))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Xóa tiền giờ')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final line = _tab.cart[index];
    final cancelQty = line.kitchenSentQty;
    if (cancelQty > 0 && _isTableOrderMode) {
      if (line.qty > 2) {
        await _showReturnGoodsDialog(line);
        return;
      }
      if (!await _confirmKitchenVoidPrintNow(
          productName: line.product.name, qty: cancelQty)) {
        return;
      }
      final voidReason = await _promptKitchenVoidReason();
      if (voidReason == null || !mounted) return;
      if (!await _ensureVoidSentPermission() || !mounted) return;
      if (!await _ensureAfterBillApproval('hủy món') || !mounted) return;
      final ticket = KitchenTicketLine(
        productName: line.product.name,
        qty: cancelQty,
        unitName: line.unitLabel,
        note: line.kitchenNoteFor(cancelQty),
        productId: line.product.id,
        sentBefore: line.kitchenSentQty,
        lineKey: '${line.rowId}',
      );
      setState(() {
        if (_expandedCartRowId == line.rowId) {
          _expandedCartRowId = null;
          _expandedCartMode = null;
        }
        line.dispose();
        _tab.cart.remove(line);
        _syncPaidAmount();
      });
      _scheduleDraftAutosave();
      await _voidKitchenSentLines([ticket], reasonResult: voidReason);
      return;
    }
    // Nút thùng rác một chạm: dòng nhiều phần (SL ≥ 2) hỏi lại — test 10/12 xóa mất dòng 2 ly không
    // hoàn tác được. Dòng 1 phần xóa ngay như cũ (thêm lại chỉ một chạm).
    if (line.qty >= 2 && !line.product.isTimedService) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Xóa ${PosQtyRules.format(line.qty, product: line.product)} ${line.unitLabel} «${line.product.name}»?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Xóa dòng')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || !_tab.cart.contains(line)) return;
    }
    setState(() {
      if (_expandedCartRowId == line.rowId) {
        _expandedCartRowId = null;
        _expandedCartMode = null;
      }
      line.dispose();
      _tab.cart.remove(line);
      _syncPaidAmount();
    });
    _scheduleDraftAutosave();
  }

  /// SL tiền giờ do đồng hồ tính: không cho −/+ / sửa tay (bấm − khi đang «0p» từng xóa mất dòng tiền giờ,
  /// giờ đã chạy coi như về 0).
  bool _blockTimedQtyEdit(_SellCartLine line) {
    if (!line.product.isTimedService) return false;
    NotificationOverlayManager().showInfo(
      title: 'Tiền giờ tự tính',
      message: tr('Số giờ do đồng hồ tính — dùng Dừng / Kết thúc / Tính tiếp trên dòng'),
    );
    return true;
  }

  Future<void> _adjustQty(_SellCartLine line, double delta) async {
    if (_blockTimedQtyEdit(line)) return;
    if (!await _ensureCanEditActiveDraft()) return;
    final next = line.qty + delta;
    if (next > 0) {
      final err = PosQtyRules.validate(line.product, next, action: 'Đổi SL');
      if (err != null) {
        NotificationOverlayManager().showError(title: 'Số lượng', message: tr(err));
        return;
      }
    }
    if (next <= 0) {
      final cancelQty = line.kitchenSentQty;
      if (cancelQty > 0 && _isTableOrderMode) {
        if (line.qty > 2) {
          await _showReturnGoodsDialog(line);
          return;
        }
        if (!await _confirmKitchenVoidPrintNow(
            productName: line.product.name, qty: cancelQty)) {
          return;
        }
        final voidReason = await _promptKitchenVoidReason();
        if (voidReason == null || !mounted) return;
        if (!await _ensureVoidSentPermission() || !mounted) return;
        if (!await _ensureAfterBillApproval('hủy món') || !mounted) return;
        final ticket = KitchenTicketLine(
          productName: line.product.name,
          qty: cancelQty,
          unitName: line.unitLabel,
          note: line.kitchenNoteFor(cancelQty),
          productId: line.product.id,
          sentBefore: line.kitchenSentQty,
          lineKey: '${line.rowId}',
        );
        setState(() {
          line.dispose();
          if (_expandedCartRowId == line.rowId) {
            _expandedCartRowId = null;
            _expandedCartMode = null;
          }
          _tab.cart.remove(line);
          _syncPaidAmount();
        });
        _scheduleDraftAutosave();
        await _voidKitchenSentLines([ticket], reasonResult: voidReason);
        return;
      }
      setState(() {
        line.dispose();
        if (_expandedCartRowId == line.rowId) {
          _expandedCartRowId = null;
          _expandedCartMode = null;
        }
        _tab.cart.remove(line);
        _syncPaidAmount();
      });
      _scheduleDraftAutosave();
      return;
    }
    if (delta > 0) {
      final others = _cartQtyFor(
            productId: line.product.id,
            variantId: line.variantId,
            unitId: line.unitId,
          ) -
          line.qty;
      if (!_validateStockQty(line.product, line.activeView, others + next)) {
        return;
      }
    }
    // Giảm SL luôn được — trước đây chặn khi SL sau giảm vẫn > tồn (tồn tụt dưới SL dòng): bấm «−» không có tác dụng.

    // Giảm SL vào phần đã báo bếp → xác nhận + in phiếu hủy ngay (không ghi đúp).
    if (delta < 0 && line.kitchenSentQty > next && _isTableOrderMode) {
      final cut = line.kitchenSentQty - next;
      if (cut > 0) {
        if (!await _confirmKitchenVoidPrintNow(
            productName: line.product.name, qty: cut)) {
          return;
        }
        final voidReason = await _promptKitchenVoidReason();
        if (voidReason == null || !mounted) return;
        if (!await _ensureVoidSentPermission() || !mounted) return;
        if (!await _ensureAfterBillApproval('hủy món') || !mounted) return;
        final ticket = KitchenTicketLine(
          productName: line.product.name,
          qty: cut,
          unitName: line.unitLabel,
          note: line.kitchenNoteFor(cut),
          productId: line.product.id,
          sentBefore: line.kitchenSentQty,
          lineKey: '${line.rowId}',
        );
        setState(() {
          line.kitchenSentQty = next;
          line.qty = next;
          if (line.warehouseSlipPrintedQty > next) {
            line.warehouseSlipPrintedQty = next;
          }
          if (line.cupLabelPrintedQty > next) {
            line.cupLabelPrintedQty = next;
          }
          _syncPaidAmount();
        });
        // Đợi lưu kitchenSentQty trước — tránh báo bếp sau đó server vẫn alreadyAllSent.
        _draftAutosavePending.remove(_tab);
        await _persistDraftAutosave(
          forTab: _tab,
          showLockError: true,
          retryOnConflict: true,
        );
        if (!mounted) return;
        await _voidKitchenSentLines([ticket], reasonResult: voidReason);
        return;
      }
    }

    setState(() {
      line.qty = next;
      if (line.warehouseSlipPrintedQty > next) {
        line.warehouseSlipPrintedQty = next;
      }
      if (line.cupLabelPrintedQty > next) {
        line.cupLabelPrintedQty = next;
      }
      _syncPaidAmount();
    });
    // Đơn bàn: gom các lần bấm +/− liên tiếp rồi lưu một lần (~0,5 giây). Trước đây mỗi lần bấm là một lượt PUT cả đơn
    // ngay lập tức → bấm nhanh trên mạng chậm là chồng request. Đổi tab / báo bếp / về sơ đồ / thanh toán vẫn lưu ngay.
    _scheduleDraftAutosave(
      delay: _isTableOrderMode ? const Duration(milliseconds: 500) : const Duration(milliseconds: 700),
    );
  }

  Future<void> _editLineQty(_SellCartLine line) async {
    if (_blockTimedQtyEdit(line)) return;
    if (!await _ensureCanEditActiveDraft()) return;
    if (!mounted) return;
    final productNow = await PosQtyRules.withFreshQtyFlags(_api, line.product);
    if (!mounted) return;
    line.product = productNow;
    final storeId = _storeId?.trim() ?? '';
    if (storeId.isNotEmpty) {
      PosSellCatalogCache.instance.patchMemoryProducts(
        storeId,
        {productNow.id},
        (_) => productNow,
      );
    }
    // Bật «Bán số lẻ» ngay trong hộp SL: mọi loại hàng (cả dịch vụ, combo) trừ seri / gói buổi / tính giờ.
    final canToggle = PosQtyRules.canUseDecimal(productNow);
    final byArea = productNow.allowAreaQty && !productNow.requiresSerial;
    final result = await showPosLineQtyDialog(
      context: context,
      productName: productNow.name,
      unitName: line.unitLabel,
      initialQty: line.qty,
      allowDecimal: PosQtyRules.allowsDecimal(productNow) && !byArea,
      enterByArea: byArea,
      askLength: productNow.showAreaLength,
      askWidth: productNow.showAreaWidth,
      askHeight: productNow.showAreaHeight,
      productId: productNow.id,
      quickSizes: productNow.areaQuickSizes,
      serialOnly: productNow.requiresSerial,
      offerDecimalToggle: canToggle && !byArea,
      existingNote: line.lineNote,
    );
    if (result == null || !mounted) return;
    var product = line.product;
    if (canToggle && result.decimal != product.allowDecimalQty) {
      final saved = await PosQtyRules.persistAllowDecimal(
        _api,
        product,
        result.decimal,
      );
      if (!mounted) return;
      if (saved.product == null) {
        NotificationOverlayManager().showError(
          title: 'Số lượng',
          message: tr(saved.error ?? 'Không lưu được bán số lẻ'),
        );
        if (!PosQtyRules.isWhole(result.qty)) return;
      } else {
        product = saved.product!;
        _stampProductAllowDecimal(product);
      }
    }
    final err = PosQtyRules.validate(product, result.qty, action: 'Đổi SL');
    if (err != null) {
      NotificationOverlayManager().showError(title: 'Số lượng', message: tr(err));
      return;
    }
    line.product = product;
    if (result.areaNote != null) {
      line.lineNote = mergePosAreaLineNote(line.lineNote, result.areaNote!);
      _initLineNoteSelection(line);
      _commitLineNote(line);
    }
    final delta = result.qty - line.qty;
    if (delta == 0) {
      if (mounted) setState(() {});
      return;
    }
    await _adjustQty(line, delta);
  }

  void _stampProductAllowDecimal(PosProduct product) {
    for (final tab in _tabs) {
      for (final line in tab.cart) {
        if (line.product.id == product.id) {
          line.product = line.product.copyWith(
            allowDecimalQty: product.allowDecimalQty,
          );
        }
      }
    }
    for (final e in _pickerDraftPicks.entries.toList()) {
      if (e.value.product.id != product.id) continue;
      _pickerDraftPicks[e.key] = PosPurchaseLookupPick(
        product: e.value.product.copyWith(
          allowDecimalQty: product.allowDecimalQty,
        ),
        variantId: e.value.variantId,
        unitId: e.value.unitId,
        unitLabel: e.value.unitLabel,
        qty: e.value.qty,
      );
    }
  }

  Future<void> _switchUnit(_SellCartLine line, PosProductUnitView view) async {
    if (!await _ensureCanEditActiveDraft()) return;
    var views = await loadPosSellUnitViews(_api, line.product);
    if (!mounted) return;
    views = applyPosPriceListToViews(views, line.product, _currentPriceOverrides);
    final fresh = views
            .where((v) => v.viewKey == view.viewKey)
            .firstOrNull ??
        view;
    PosProductVariant? variant;
    if (fresh.variantId != null) {
      variant = await _resolveVariant(line.product.id, fresh.variantId!);
    }
    if (!mounted) return;
    setState(() {
      line.unitViews = views;
      line.activeViewKey = fresh.viewKey;
      line.unitLabel = fresh.label;
      line.displayCode = fresh.displayCode;
      line.unitPrice = fresh.basePrice;
      line.priceCtrl.text = _posLinePriceText(fresh.basePrice);
      line.variantId = fresh.variantId;
      line.unitId = fresh.unitId;
      line.variant = variant;
      line.warehouseSlipPrintedQty = 0;
      if (!line.discountIsPercent && line.discountInput > line.lineGross) {
        line.discountInput = 0;
      }
      _syncPaidAmount();
    });
    _scheduleDraftAutosave();
  }

  Future<void> _applyLinePriceInput(_SellCartLine line, String raw) async {
    if (!await _ensureCanEditActiveDraft()) return;
    final price = _parseMoneyInput(raw);
    line.unitPrice = price.clamp(0, double.infinity);
    if (!line.discountIsPercent && line.discountInput > line.lineGross) {
      line.discountInput = 0;
      line.discountCtrl.text = '0';
    }
    _syncPaidAmount();
    // Chưa đồng bộ — xác nhận khi đóng editor / bấm Áp dụng.
  }

  void _applyLineDiscountPreset(_SellCartLine line, double percent) {
    if (!_guardReadOnlyEdit()) return;
    setState(() {
      line.discountIsPercent = true;
      line.discountInput = percent;
      line.discountCtrl.text = percent % 1 == 0
          ? percent.toStringAsFixed(0)
          : percent.toStringAsFixed(2);
      _syncPaidAmount();
    });
    // Chưa đồng bộ — bấm Áp dụng / đóng editor mới lưu.
  }

  void _applyLineDiscountAmountPreset(_SellCartLine line, double amount) {
    if (!_guardReadOnlyEdit()) return;
    setState(() {
      line.discountIsPercent = false;
      final capped = amount.clamp(0, line.lineGross).toDouble();
      line.discountInput = capped;
      line.discountCtrl.text = _moneyFmt.format(capped);
      _syncPaidAmount();
    });
  }

  void _setLineDiscountMode(_SellCartLine line, bool isPercent) {
    if (!_guardReadOnlyEdit()) return;
    if (line.discountIsPercent == isPercent) return;
    setState(() {
      line.discountIsPercent = isPercent;
      line.discountInput = 0;
      line.discountCtrl.text = '0';
      _syncPaidAmount();
    });
  }

  void _onCustomerSearchChanged(String q) {
    _customerSearchDebounce?.cancel();
    if (_isWalkInCustomerQuery(q) || q.trim().length < 2) {
      setState(() => _customerSuggestions = []);
      return;
    }
    _customerSearchDebounce = Timer(const Duration(milliseconds: 280), () {
      unawaited(_searchCustomers(q));
    });
  }

  /// Vai trò không tick «Khách hàng POS» (bỏ tick là chặn thật, không suy từ quyền Bán): bán khách lẻ,
  /// không gọi API khách — tránh ô tìm im lặng không ra gì hoặc form thêm khách rồi mới báo 403.
  bool get _canViewCustomers =>
      Provider.of<PermissionProvider>(context, listen: false).canView('PosCustomers');
  bool get _canAddCustomers =>
      Provider.of<PermissionProvider>(context, listen: false).canCreate('PosCustomers');

  void _showNoCustomerPermission({bool add = false}) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(add
          ? tr('Vai trò của bạn chưa có quyền thêm khách hàng — nhờ chủ quán bật trong Phân quyền.')
          : tr('Vai trò của bạn chưa có quyền xem khách hàng — chỉ bán khách lẻ. Nhờ chủ quán bật trong Phân quyền.')),
    ));
  }

  Future<void> _searchCustomers(String q) async {
    if (!_canViewCustomers) return;
    if (_isWalkInCustomerQuery(q) || q.trim().length < 2) {
      if (mounted) setState(() => _customerSuggestions = []);
      return;
    }
    final seq = ++_customerSearchSeq;
    final res = await _api.getPosCustomers(search: q.trim(), pageSize: 8);
    if (!mounted || seq != _customerSearchSeq) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final items = (res['data'] as Map)['items'] as List? ?? [];
      setState(() {
        _customerSuggestions = items
            .map((e) => PosCustomer.fromJson(e as Map<String, dynamic>))
            .toList();
      });
    }
  }

  Future<void> _openAddCustomer() async {
    if (!_canAddCustomers) {
      _showNoCustomerPermission(add: true);
      return;
    }
    final created = await showDialog<dynamic>(
      context: context,
      builder: (_) => PosCustomerFormDialog(
        initialQuery: _tab.customer == null && !_isWalkInCustomerQuery(_tab._customerSearchCtrl.text)
            ? _tab._customerSearchCtrl.text
            : null,
      ),
    );
    if (created == null || !mounted) return;
    if (created is Map) {
      _selectCustomer(PosCustomer.fromJson(Map<String, dynamic>.from(created)));
    }
  }

  /// Đơn QR online: tìm/tạo khách CRM từ tên + SĐT + địa chỉ giao trên đơn.
  Future<void> _ensureOnlineOrderCustomer(PosSaleOrder order) async {
    if (!_canViewCustomers) return; // đơn vẫn giữ tên / SĐT khách ghi trên đơn
    final name = (order.customerName ?? '').trim();
    final phone =
        (order.deliveryPhone ?? order.customerPhone ?? '').replaceAll(RegExp(r'\D'), '');
    final address = (order.deliveryAddress ?? '').trim();
    if (name.isEmpty && phone.length < 8) return;

    PosCustomer? found;
    if (phone.length >= 8) {
      final res = await _api.getPosCustomers(search: phone, pageSize: 8);
      if (res['isSuccess'] == true && res['data'] is Map) {
        final items = (res['data'] as Map)['items'] as List? ?? [];
        for (final e in items) {
          if (e is! Map) continue;
          final c = PosCustomer.fromJson(Map<String, dynamic>.from(e));
          final p = (c.phone ?? '').replaceAll(RegExp(r'\D'), '');
          if (p.isNotEmpty && p == phone) {
            found = c;
            break;
          }
        }
      }
    }

    if (found == null && name.isNotEmpty) {
      final body = <String, dynamic>{
        'name': name,
        if (phone.length >= 8) 'phone': phone,
        if (address.isNotEmpty) 'deliveryAddress': address,
        if ((order.deliveryProvince ?? '').trim().isNotEmpty)
          'province': order.deliveryProvince!.trim(),
        if ((order.deliveryWard ?? '').trim().isNotEmpty)
          'ward': order.deliveryWard!.trim(),
        'note': 'QR online',
      };
      final res = await _api.createPosCustomer(body);
      if (res['isSuccess'] == true && res['data'] is Map) {
        found = PosCustomer.fromJson(
            Map<String, dynamic>.from(res['data'] as Map));
      }
    }

    if (!mounted) return;
    setState(() {
      if (found != null) {
        _tab.customer = found;
        _tab._customerSearchCtrl.text = found.name;
      } else if (name.isNotEmpty) {
        _tab._customerSearchCtrl.text = name;
      }
      if (phone.length >= 8) {
        _tab.deliveryPhone = phone;
        _tab._deliveryPhoneCtrl.text = phone;
      }
      if (address.isNotEmpty) {
        _tab.deliveryAddress = address;
        _tab._deliveryAddressCtrl.text = address;
      }
      if ((order.deliveryProvince ?? '').trim().isNotEmpty) {
        _tab.deliveryProvince = order.deliveryProvince!.trim();
        _tab._deliveryProvinceCtrl.text = _tab.deliveryProvince!;
      }
      if ((order.deliveryWard ?? '').trim().isNotEmpty) {
        _tab.deliveryWard = order.deliveryWard!.trim();
        _tab._deliveryWardCtrl.text = _tab.deliveryWard!;
      }
      _tab.orderSalesChannel = order.salesChannel ?? _tab.orderSalesChannel;
    });
    _scheduleDraftAutosave();
  }

  void _selectCustomer(PosCustomer c) {
    _customerSearchDebounce?.cancel();
    _customerSearchSeq++;
    unawaited(_refreshCustomerDebt(c, alert: true));
    unawaited(_loadGymBalances(c.id));
    setState(() {
      _tab.customer = c;
      _tab._customerSearchCtrl.text = c.name;
      _customerSuggestions = [];
      _tab.pointsToRedeem = 0;
      _tab.pointsDiscount = 0;
      _tab._pointsCtrl.clear();
      if (_sellMode == _SellMode.delivery) {
        if (c.phone != null && c.phone!.isNotEmpty) {
          _tab.deliveryPhone = c.phone;
          _tab._deliveryPhoneCtrl.text = c.phone!;
        }
        final addr = (c.deliveryAddress ?? '').trim().isNotEmpty
            ? c.deliveryAddress
            : c.address;
        if (addr != null && addr.isNotEmpty) {
          _tab.deliveryAddress = addr;
          _tab._deliveryAddressCtrl.text = addr;
        }
        if ((c.province ?? '').trim().isNotEmpty) {
          _tab.deliveryProvince = c.province!.trim();
          _tab._deliveryProvinceCtrl.text = c.province!.trim();
        }
        if ((c.ward ?? '').trim().isNotEmpty) {
          _tab.deliveryWard = c.ward!.trim();
          _tab._deliveryWardCtrl.text = c.ward!.trim();
        }
        _tab.deliveryDistrict = null;
        _tab._deliveryDistrictCtrl.clear();
      }
    });
  }

  Future<void> _applyVoucher({VoidCallback? onMutate}) async {
    if (!Provider.of<PermissionProvider>(context, listen: false).canPosOrder()) {
      NotificationOverlayManager().showWarning(
        title: 'Không có quyền',
        message: tr('Tài khoản không được order / sửa giỏ hàng'),
      );
      return;
    }
    final code = _tab._voucherCtrl.text.trim();
    if (code.isEmpty) {
      setState(() {
        _tab.voucherCode = null;
        _tab.voucherDiscount = 0;
        _tab.voucherName = null;
      });
      _syncPaidAmount();
      _notifyPaymentUi(onMutate);
      return;
    }
    setState(() => _tab._voucherValidating = true);
    try {
      final res = await _api.validatePosVoucher(
        code: code,
        orderAmount: _total,
        customerId: _tab.customer?.id,
      );
      if (!mounted) return;
      if (res['isSuccess'] != true || res['data'] is! Map) {
        NotificationOverlayManager().showError(
          title: 'Voucher',
          message: res['message']?.toString() ?? 'Không kiểm tra được mã',
        );
        return;
      }
      final data = res['data'] as Map<String, dynamic>;
      if (data['valid'] != true) {
        setState(() {
          _tab.voucherCode = null;
          _tab.voucherDiscount = 0;
          _tab.voucherName = null;
        });
        NotificationOverlayManager().showError(
          title: 'Voucher không hợp lệ',
          message: data['message']?.toString() ?? '',
        );
        return;
      }
      final discount = (data['discountAmount'] is num)
          ? (data['discountAmount'] as num).toDouble()
          : double.tryParse('${data['discountAmount']}') ?? 0;
      setState(() {
        _tab.voucherCode = code.toUpperCase();
        _tab.voucherDiscount = discount;
        _tab.voucherName = data['name']?.toString();
        _tab.voucherBase = _total;
      });
      _recalcPointsDiscount(onMutate: onMutate);
      _syncPaidAmount();
      _notifyPaymentUi(onMutate);
      NotificationOverlayManager().showSuccess(
        title: 'Voucher',
        message: tr('Giảm ${_moneyFmt.format(discount)} đ'),
      );
    } finally {
      if (mounted) setState(() => _tab._voucherValidating = false);
    }
  }

  void _recalcPointsDiscount({VoidCallback? onMutate}) {
    final rates = _loyaltyRates;
    final maxBase = (_total - _tab.voucherDiscount).clamp(0.0, double.infinity);
    var points = double.tryParse(_tab._pointsCtrl.text.replaceAll(',', '')) ?? 0;
    if (points <= 0 || _tab.customer == null || !rates.canRedeem) {
      _tab.pointsToRedeem = 0;
      _tab.pointsDiscount = 0;
      return;
    }
    final capped = rates.capRedeem(
      requestedPoints: points,
      balance: _tab.customer!.pointBalance,
      maxFromOrder: maxBase,
    );
    if (capped.points != points) {
      _tab._pointsCtrl.text = capped.points == capped.points.roundToDouble()
          ? capped.points.toStringAsFixed(0)
          : capped.points.toString();
    }
    _tab.pointsToRedeem = capped.points;
    _tab.pointsDiscount = capped.discount;
    _notifyPaymentUi(onMutate);
  }

  Future<bool> _collectSerialsBeforeCheckout() async {
    for (final line in _tab.cart) {
      // Tiền giờ (karaoke / bi-a): SL do hệ thống tính — 0 khi còn trong phút mở phòng (tiền là phí mở),
      // số lẻ khi tính theo giờ. Trước đây phòng dùng < 30 phút không thanh toán được.
      if (line.product.isTimedService) continue;
      final err = PosQtyRules.validate(line.product, line.qty, action: 'Thanh toán');
      if (err != null) {
        NotificationOverlayManager().showError(title: 'Số lượng', message: tr(err));
        return false;
      }
    }

    final needsSerial = _tab.cart
        .where((c) => c.product.needsSerialCapture)
        .toList();
    if (needsSerial.isEmpty) return true;

    for (final line in needsSerial) {
      if (line.qty != line.qty.roundToDouble()) {
        NotificationOverlayManager().showError(
          title: 'Seri máy',
          message: tr('Số lượng phải là số nguyên: ${line.product.name}'),
        );
        return false;
      }
    }

    final captured = await showPosSerialCaptureDialog(
      context,
      lines: needsSerial
          .map(
            (c) => (
              rowId: c.rowId,
              product: c.product,
              displayName: c.product.name,
              qty: c.qty,
            ),
          )
          .toList(),
    );
    if (captured == null) return false;

    for (final line in needsSerial) {
      final data = captured[line.rowId];
      if (data == null) continue;
      line.serialNumbers = List<String>.from(data.serials);
      line.serialImeis = List<String>.from(data.imeis);
      line.warrantyMonths = data.warrantyMonths;
    }
    return true;
  }

  /// Phiếu bếp dựng từ `sentItems` máy chủ trả về (giống màn sơ đồ). null = máy chủ không trả danh sách.
  static List<KitchenTicketLine>? _kitchenLinesFromSentItems(Object? raw) {
    if (raw is! List || raw.isEmpty) return null;
    final now = DateTime.now();
    final lines = <KitchenTicketLine>[];
    for (final e in raw) {
      if (e is! Map) continue;
      final qty = (e['qty'] as num?)?.toDouble() ?? 0;
      if (qty <= 0) continue;
      lines.add(KitchenTicketLine(
        productName: e['productName']?.toString() ?? '',
        qty: qty,
        unitName: e['unitName']?.toString(),
        note: e['note']?.toString(),
        productId: e['productId']?.toString(),
        sentBefore: (e['sentBefore'] as num?)?.toDouble(),
        lineKey: e['lineId']?.toString(),
        calledAt: now,
      ));
    }
    return lines.isEmpty ? null : lines;
  }

  /// Cùng món + cùng SL (theo mã hàng, tách phần «thêm» khỏi món mới).
  static bool _sameKitchenQty(List<KitchenTicketLine> a, List<KitchenTicketLine> b) {
    Map<String, double> sum(List<KitchenTicketLine> ls) {
      final m = <String, double>{};
      for (final l in ls) {
        final addOn = l.productName.startsWith(posKitchenAddOnPrefix);
        final k = '${(l.productId ?? '').toLowerCase()}|$addOn';
        m[k] = (m[k] ?? 0) + l.qty;
      }
      return m;
    }

    final x = sum(a), y = sum(b);
    if (x.length != y.length) return false;
    for (final e in x.entries) {
      if (((y[e.key] ?? -1) - e.value).abs() > 0.0001) return false;
    }
    return true;
  }

  /// Mã chống trùng tạo đơn. Giữ nguyên khi bấm lại với cùng giỏ hàng (mất mạng lúc
  /// server trả kết quả); đổi giỏ / đơn trước đã tạo xong → mã mới.
  String _saleRequestIdFor(_SellInvoiceTab tab, {required bool complete}) {
    final fp = [
      // Tự lưu nháp và thanh toán KHÔNG dùng chung mã: nháp tạo xong mà mất phản hồi, bấm TT cùng mã →
      // máy chủ cũ trả lại nháp như «đã thanh toán».
      'complete:$complete',
      for (final c in tab.cart)
        '${c.product.id}|${c.variantId}|${c.unitId}|${c.product.isTimedService ? '' : c.qty}|${c.unitPrice}',
      'cus:${tab.customer?.id}',
    ].join(';');
    if (complete) {
      // TT trước chưa rõ kết quả: giữ đúng mã cũ (máy chủ đã chốt thì trả lại đơn đó, không tạo đơn thứ hai).
      if (tab.payOutcomeUnknown && tab.payRequestId != null) return tab.payRequestId!;
      if (tab.payRequestId == null || tab.payRequestFp != fp) {
        tab.payRequestId = PosRequestId.newId();
        tab.payRequestFp = fp;
      }
      return tab.payRequestId!;
    }
    if (tab.clientRequestId == null || tab.clientRequestFp != fp) {
      tab.clientRequestId = PosRequestId.newId();
      tab.clientRequestFp = fp;
    }
    return tab.clientRequestId!;
  }

  /// Lỗi không chắc máy chủ đã xử lý chưa (mất phản hồi / cổng 502–504 / hết giờ).
  static bool _isUncertainPayFailure(Map<String, dynamic> res) {
    if (res['isSuccess'] == true) return false;
    if (PosOfflineService.isConnectionFailure(res)) return true;
    final code = (res['statusCode'] as num?)?.toInt() ?? 0;
    return code == 502 || code == 503 || code == 504 || code == 408;
  }

  /// Tạo đơn mới; thành công (kể cả server trả đơn cũ vì trùng mã) → bỏ mã đã dùng. [keepRequestId] (thanh toán):
  /// giữ mã tới khi giỏ được làm trống (tab.reset) — lỗi ở bước sau khi máy chủ đã thu mà bấm lại thì máy chủ trả
  /// lại đúng đơn đó, không tạo đơn đôi.
  Future<Map<String, dynamic>> _createSaleFor(
      _SellInvoiceTab tab, Map<String, dynamic> body, {bool keepRequestId = false}) async {
    final res = await _api.createPosSale(body);
    if (res['isSuccess'] == true && !keepRequestId) {
      tab.clientRequestId = null;
      tab.clientRequestFp = null;
    }
    return res;
  }

  Map<String, dynamic> _buildSaleBody({required bool complete}) =>
      _buildSaleBodyFor(_tab, complete: complete);

  Map<String, dynamic> _buildSaleBodyFor(
    _SellInvoiceTab tab, {
    required bool complete,
  }) {
    _applyPromotionsFor(tab);
    final paid = complete ? _effectivePaidAmountFor(tab) : 0.0;
    final paymentLines = complete
        ? tab.paymentLines.where((p) => p.amount > 0).toList()
        : <_SellPaymentLine>[];
    final started = tab.serviceStartedAt;
    final clientRequestId =
        tab.draftOrderId == null ? _saleRequestIdFor(tab, complete: complete) : null;
    // Đơn tại quầy (không gắn bàn) của quán có báo bếp: thanh toán cũng là lúc báo bếp. Ghi món chưa báo là «đã
    // báo bếp» để lên màn bếp (KDS) — trước đây đơn tại quầy chỉ in phiếu giấy, màn bếp không bao giờ thấy.
    // Đơn có bàn vẫn báo bếp bằng nút «Báo bếp» như cũ.
    final kitchenOnPay = complete && !tab.isTableBound && _kitchenNotifyOn;
    return <String, dynamic>{
      if (clientRequestId != null) 'clientRequestId': clientRequestId,
      'lines': tab.cart.map((c) {
        final line = <String, dynamic>{
          'productId': c.product.id,
          if (c.variantId != null) 'variantId': c.variantId,
          if (c.unitId != null) 'unitId': c.unitId,
          'qty': c.qty,
          'unitPrice': c.unitPrice,
          'discountAmount': c.discountAmount,
          'lineNote': c.lineNote,
          if (kitchenOnPay && c.kitchenHasPending) ...{
            'kitchenSentQty': c.qty,
            'kitchenSentContent': c.kitchenContentNow,
            'kitchenRound': c.kitchenRound > 0 ? c.kitchenRound : 1,
          } else ...{
            'kitchenSentQty': c.kitchenSentQty,
            if (c.kitchenSentContent != null) 'kitchenSentContent': c.kitchenSentContent,
            if (c.kitchenRound > 0) 'kitchenRound': c.kitchenRound,
          },
          if (c.toppings.isNotEmpty)
            'toppingsJson': jsonEncode(c.toppings
                .map((t) => {
                      'id': t.id,
                      'name': t.name,
                      'price': t.price,
                      'qty': t.safeQty,
                    })
                .toList()),
          if (c.serialNumbers.isNotEmpty) 'serialNumbers': c.serialNumbers,
          if (c.serialImeis.any((e) => e.trim().isNotEmpty))
            'serialImeis': c.serialImeis,
          if (c.warrantyMonths != null) 'warrantyMonths': c.warrantyMonths,
          if (c.assignedEmployeeId != null && c.assignedEmployeeId!.isNotEmpty)
            'assignedEmployeeId': c.assignedEmployeeId,
          if (c.staffAssignments.isNotEmpty)
            'staffAssignments': c.staffAssignments
                .map((a) => {
                      if (a.componentProductId != null)
                        'componentProductId': a.componentProductId,
                      'assignedEmployeeId': a.assignedEmployeeId,
                      'assignedEmployeeName': a.assignedEmployeeName,
                    })
                .toList(),
        };
        final lineStart = c.timerStartedAt ?? started;
        if (c.product.timePackageMinutes > 0 && c.timerStartedAt != null) {
          line['serviceStartedAt'] = c.timerStartedAt!.toUtc().toIso8601String();
        }
        if (c.product.isTimedService && lineStart != null) {
          final mode = PosServiceBillingMode.parse(c.product.serviceBillingMode);
          final elapsed = _timedLineElapsed(tab, c, lineStart, complete: complete);
          if (c.timerPauseMinutes > 0) line['servicePauseMinutes'] = c.timerPauseMinutes;
          if (c.timerPausedAt != null && c.timerEndedAt == null) {
            line['servicePausedAt'] = c.timerPausedAt!.toUtc().toIso8601String();
          }
          final billable = PosServiceBillingCalc.billableMinutes(
            elapsed: elapsed,
            mode: mode,
            minBillMinutes: c.product.minBillMinutes,
            billRoundMinutes: c.product.billRoundMinutes,
            graceMinutes: c.product.graceMinutes,
            roundAfterMinutes: c.product.roundAfterMinutes,
          );
          line['durationMinutes'] = elapsed;
          line['billableMinutes'] = billable;
          line['serviceStartedAt'] = lineStart.toUtc().toIso8601String();
          if (c.timerEndedAt != null) {
            line['serviceEndedAt'] = c.timerEndedAt!.toUtc().toIso8601String();
          } else if (complete) {
            line['serviceEndedAt'] = DateTime.now().toUtc().toIso8601String();
          }
        }
        return line;
      }).toList(),
      'discount': tab.discount,
      'promotionsJson': _promotionsJsonFor(tab),
      // Lựa chọn thuế của đơn: hoàn tất ở nơi khác (danh sách đơn, máy khác) giữ «Không VAT» / thuế suất riêng.
      if (_storeSettings.taxMode == PosSellTaxMode.orderTotal) ...{
        'orderVatExempt': tab.vatExempt,
        'orderVatRate': tab.vatRate,
      },
      'surchargeAmount':
          _storeSettings.enableSurcharge ? tab.surchargeAmount : 0,
      'deliveryFee': _storeSettings.enableDeliveryFee ? tab.deliveryFee : 0,
      'paidAmount': paid,
      if (complete && identical(tab, _tab) && _oldDebtCollected > 0) 'collectOldDebt': true,
      if (complete) 'vatAmount': _vatAmount,
      'paymentMethod': paymentLines.isEmpty
          ? 'Tiền mặt'
          : paymentLines.length == 1
              ? _sourceByKey(paymentLines.first.sourceKey).methodLabel
              : paymentLines
                  .map((p) => _sourceByKey(p.sourceKey).methodLabel)
                  .join(' + '),
      'payments': paymentLines
          .map((p) {
            final src = _sourceByKey(p.sourceKey);
            return {
              'amount': p.amount,
              'paymentMethod': src.methodLabel,
              if (src.bankAccountId != null) 'bankAccountId': src.bankAccountId,
            };
          })
          .toList(),
      'complete': complete,
      if (complete && _eInvoiceSettings.enabled) ...{
        'issueEInvoice': _eInvoiceSettings.askAtCheckout
            ? _quickIssueEInvoice
            : _eInvoiceSettings.defaultIssueAtCheckout,
        if (tab.customer != null)
          'eInvoiceBuyer': {
            'name': tab.customer!.name,
            if ((tab.customer!.taxCode ?? '').isNotEmpty)
              'taxCode': tab.customer!.taxCode,
            if ((tab.customer!.companyName ?? '').isNotEmpty)
              'companyName': tab.customer!.companyName,
            if ((tab.customer!.address ?? '').isNotEmpty)
              'address': tab.customer!.address,
            if ((tab.customer!.email ?? '').isNotEmpty)
              'email': tab.customer!.email,
            if ((tab.customer!.phone ?? '').isNotEmpty)
              'phone': tab.customer!.phone,
          },
      },
      'customerName': tab.customer?.name ??
          (!_isWalkInCustomerQuery(tab._customerSearchCtrl.text)
              ? tab._customerSearchCtrl.text.trim()
              : kPosWalkInInvoiceName),
      if (tab.customer?.id != null) 'customerId': tab.customer!.id,
      'note': tab.note,
      // Đơn bàn (BAN*) không gắn InvoiceSlot — tránh đụng TMP01.. và sync đè giỏ.
      if (!tab.isTableBound) 'invoiceSlot': tab.invoiceSlot,
      if (_posDeviceId != null) 'deviceId': _posDeviceId,
      if (_posDeviceName != null) 'deviceName': _posDeviceName,
      if (tab.lockVersion >= 0) 'expectedLockVersion': tab.lockVersion,
      if (tab.serverBaseLines != null &&
          tab.draftOrderId != null &&
          tab.serverBaseOrderId == tab.draftOrderId)
        'baseLines': tab.serverBaseLines,
      if (tab.priceListId != null) 'priceListId': tab.priceListId,
      if (_defaultSellerEmployeeId != null) 'soldByEmployeeId': _defaultSellerEmployeeId,
      if (tab.serviceResourceId != null)
        'serviceResourceId': tab.serviceResourceId,
      // Phiên bàn mở lúc mất mạng (offline-…) chỉ có trên máy — không gửi lên máy chủ.
      if (tab.splitFromOrderId == null &&
          tab.resourceSessionId != null &&
          !PosOfflineService.isOfflineSession(tab.resourceSessionId))
        'resourceSessionId': tab.resourceSessionId,
      if (tab.serviceStartedAt != null)
        'serviceStartedAt': tab.serviceStartedAt!.toUtc().toIso8601String(),
      if (complete &&
          _industrySettings?.allowEditSaleTime == true &&
          tab.saleDateOverride != null)
        'saleDate': tab.saleDateOverride!.toUtc().toIso8601String(),
      if (complete && tab.serviceStartedAt != null)
        'serviceEndedAt': DateTime.now().toUtc().toIso8601String(),
      'isDelivery': identical(tab, _tab) && _sellMode == _SellMode.delivery,
      if (identical(tab, _tab) && _sellMode == _SellMode.delivery) ...{
        if (tab.deliveryAddress != null && tab.deliveryAddress!.isNotEmpty)
          'deliveryAddress': tab.deliveryAddress,
        if (tab.deliveryPhone != null && tab.deliveryPhone!.isNotEmpty)
          'deliveryPhone': tab.deliveryPhone,
        if (tab.deliveryPartner != null && tab.deliveryPartner!.isNotEmpty)
          'deliveryPartner': tab.deliveryPartner,
        if (tab.deliveryProvince != null && tab.deliveryProvince!.isNotEmpty)
          'deliveryProvince': tab.deliveryProvince,
        if (tab.deliveryDistrict != null && tab.deliveryDistrict!.isNotEmpty)
          'deliveryDistrict': tab.deliveryDistrict,
        if (tab.deliveryWard != null && tab.deliveryWard!.isNotEmpty)
          'deliveryWard': tab.deliveryWard,
      },
      // Hóa đơn tách giữ kênh của bàn gốc (trước ghi «Tách bill» → báo cáo theo kênh tách riêng một
      // dòng vô nghĩa). Đơn tách đã có «Tách từ HD…» và vẫn gắn bàn — không cần kênh riêng.
      'salesChannel': (tab.splitFromOrderId ?? '').isNotEmpty
          ? ((tab.orderSalesChannel ?? '').isEmpty || tab.orderSalesChannel == 'Tách bill'
              ? 'Bán thường'
              : tab.orderSalesChannel)
          : (tab.orderSalesChannel ??
              (identical(tab, _tab)
                  ? (_sellMode == _SellMode.delivery
                      ? 'Bán giao hàng'
                      : _sellMode == _SellMode.normal
                          ? 'Bán thường'
                          : 'Bán nhanh')
                  : 'Bán nhanh')),
      if (tab.priceListLabel.isNotEmpty) 'priceListName': tab.priceListLabel,
      if (tab.voucherCode != null && tab.voucherCode!.isNotEmpty)
        'voucherCode': tab.voucherCode,
      if (tab.pointsToRedeem > 0) 'pointsToRedeem': tab.pointsToRedeem,
      // Đơn ghi cho tài khoản đang thanh toán (đơn tạm do người khác mở vẫn đổi theo người thu).
      if (_defaultSellerEmployeeId != null) 'soldByEmployeeId': _defaultSellerEmployeeId,
    };
  }

  /// Lưu đơn tạm (Draft) để phục vụ nhiều khách chờ thanh toán.
  Future<bool> _parkCurrentOrder({bool openNewTabAfter = true}) async {
    if (_checkingOut || _parking || _tab.cart.isEmpty) return false;
    setState(() => _parking = true);
    try {
      if (!await _awaitDraftAutosaveIdle(
            busyMessage: 'Đợi lưu xong rồi giữ đơn lại')) {
        return false;
      }
      if (!await _ensureCanEditActiveDraft()) return false;
      if (!_ensureResourceIfRequired()) return false;

      await _ensureDeviceReady();
      _refreshTimedLineQtys();
      _recalcTotals();
      final body = _buildSaleBody(complete: false);
      final res = _tab.draftOrderId != null
          ? await _api.updatePosSale(_tab.draftOrderId!, body)
          : await _createSaleFor(_tab, body);
      if (!mounted) return false;

      if (res['isSuccess'] != true) {
        if (_isLockConflict(res)) {
          await _handleMutationLockConflict(res, title: 'Không giữ được đơn');
        } else {
          NotificationOverlayManager().showError(
            title: 'Không giữ được đơn',
            message: res['message']?.toString() ?? 'Lưu đơn tạm thất bại',
          );
        }
        return false;
      }

      final data = res['data'] as Map<String, dynamic>?;
      final orderId = data?['id']?.toString();
      final orderNo = data?['orderNo']?.toString() ?? '';
      if (orderId != null && orderId.isNotEmpty) {
        _tab.draftOrderId = orderId;
        _tab.draftOrderNo = orderNo.isNotEmpty ? orderNo : _tab.draftOrderNo;
      }
      _applyLockMetaFromMap(data);
      _restartDraftLockHeartbeat();

      // Silent — giữ đơn thành công không cần toast che POS.
      debugPrint('POS hold OK: $orderNo');

      if (openNewTabAfter) {
        await _newTabAsync(parkCurrentIfNeeded: false);
      } else {
        setState(() {});
      }
      return true;
    } catch (e) {
      if (mounted) {
        NotificationOverlayManager().showError(
          title: 'Không giữ được đơn',
          message: tr('Kiểm tra kết nối rồi thử lại'),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _parking = false);
    }
  }

  Future<void> _openSplitBill() async {
    if (_checkingOut || _parking || _splitBillBusy) return;
    if (!_isTableOrderMode) return;
    final sessionId = _tab.resourceSessionId;
    if (sessionId == null || sessionId.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không tách được',
        message: tr('Mở bàn rồi mới tách bill'),
      );
      return;
    }
    if (_tab.cart.isEmpty) return;
    setState(() => _splitBillBusy = true);
    try {
      if (!await _awaitDraftAutosaveIdle(
          busyMessage: 'Đợi lưu xong rồi tách bill')) {
        return;
      }
      final oid = _tab.draftOrderId;
      if (oid == null || oid.isEmpty) {
        NotificationOverlayManager().showWarning(
          title: 'Không tách được',
          message: tr('Đơn bàn chưa lưu — thử lại sau 1 giây'),
        );
        return;
      }
      final orderRes = await _api.getPosSale(oid);
      if (!mounted) return;
      if (orderRes['isSuccess'] != true || orderRes['data'] is! Map) {
        NotificationOverlayManager().showError(
          title: 'Không tách được',
          message: orderRes['message']?.toString() ?? 'Không tải được đơn',
        );
        return;
      }
      var order = PosSaleOrder.fromJson(
          Map<String, dynamic>.from(orderRes['data'] as Map));
      var lines = order.lines
          .where((l) => (l.id ?? '').trim().isNotEmpty)
          .toList();
      if (lines.isEmpty && _tab.cart.isNotEmpty) {
        await _persistDraftAutosave(
          forTab: _tab,
          showLockError: true,
          retryOnConflict: true,
        );
        if (!mounted) return;
        final again = await _api.getPosSale(oid);
        if (again['isSuccess'] == true && again['data'] is Map) {
          order = PosSaleOrder.fromJson(
              Map<String, dynamic>.from(again['data'] as Map));
          lines = order.lines
              .where((l) => (l.id ?? '').trim().isNotEmpty)
              .toList();
        }
      }
      if (lines.isEmpty && _tab.cart.isNotEmpty) {
        lines = [
          for (final c in _tab.cart)
            PosSaleOrderLine(
              productId: c.product.id,
              productName: c.product.name,
              unitName: c.unitLabel,
              qty: c.qty,
              unitPrice: c.unitPrice,
              lineTotal: c.lineTotal,
            ),
        ];
      }
      if (lines.isEmpty) {
        NotificationOverlayManager().showWarning(
          title: 'Không tách được',
          message: tr('Đơn chưa có món đã lưu — thêm món, đợi lưu rồi tách lại'),
        );
        return;
      }
      final picks = await showPosSplitBillSheet(
        context: context,
        lines: lines,
      );
      if (!mounted || picks == null || picks.isEmpty) return;

      final res = await _api.splitPosBill(
        sessionId,
        items: [
          for (final p in picks) {'lineId': p.lineId, 'qty': p.qty},
        ],
        deviceId: _posDeviceId,
        deviceName: _posDeviceName,
      );
      if (!mounted) return;
      if (res['isSuccess'] != true) {
        NotificationOverlayManager().showError(
          title: 'Không tách được',
          message: posSplitBillErrorMessage(res['message']?.toString()),
        );
        return;
      }
      final data = res['data'] as Map? ?? {};
      final newId = data['newSaleOrderId']?.toString();
      if (newId == null || newId.isEmpty) return;
      NotificationOverlayManager().showSuccess(
        title: 'Đã tách bill',
        message: tr('Thanh toán phần này — món còn lại giữ bàn'),
      );
      await _openDraftOrder(newId, silent: true, forceClaim: true);
      // _openDraftOrder(silent: true) chỉ nhả cờ tạm dừng tự lưu khi !silent (luồng gắn bàn tự nhả) — ở đây không
      // ai nhả → món gọi thêm sau đó không lên máy chủ, không đồng bộ máy khác.
      if (mounted) _suspendDraftAutosave = false;
      if (!mounted) return;
      final openedEmpty = _tab.cart.isEmpty;
      setState(() {
        _tab.splitFromOrderId =
            data['splitFromOrderId']?.toString() ?? oid;
        _tab.resourceSessionId = null;
        _tab.serviceResourceName =
            _tab.serviceResourceName ?? _tab.serviceAreaName;
        _floorMapVisible = false;
        _tabletPaymentStage = !openedEmpty;
      });
      if (openedEmpty) {
        NotificationOverlayManager().showWarning(
          title: 'Hóa đơn tách trống',
          message: tr('Thêm món hoặc xóa hóa đơn này — bàn gốc vẫn giữ món còn lại'),
        );
        unawaited(_onSelectedTabActivated());
      }
      _scheduleCustomerDisplayPublish(delayMs: 50);
    } finally {
      if (mounted) setState(() => _splitBillBusy = false);
    }
  }

  /// Danh từ chỗ ngồi theo ngành (salon «ghế», karaoke / khách sạn «phòng») — mặc định «bàn».
  String get _resNoun => _sellProfile.resourceNoun.isEmpty ? 'bàn' : _sellProfile.resourceNoun;

  /// Nút lịch đặt theo ngành — trước luôn «Đặt lịch» dù màn mở ra là «Lịch đặt bàn».
  String get _bookingLabel => switch (_sellProfile) {
        PosSellProfile.salon || PosSellProfile.gym => 'Đặt lịch',
        PosSellProfile.roomHourly || PosSellProfile.hotel => 'Đặt phòng',
        _ => 'Đặt bàn',
      };

  Future<void> _onReturnTablesMenu() async {
    // Bàn đang mở trống hẳn (không món, tiền, báo bếp) thì khỏi hỏi mật khẩu chủ.
    final noPassword = !_isSplitBill &&
        _isTableOrderMode &&
        _tab.cart.isEmpty &&
        _grandTotal <= 0 &&
        (_floorPaneKey.currentState?.canFreeWithoutOwnerPassword(_tab.serviceResourceId) ?? false);
    if (!noPassword) {
      if (!await confirmPosOwnerPassword(context)) return;
      if (!mounted) return;
    }
    if (_isSplitBill) {
      await _deleteCurrentSplitBill();
      return;
    }
    final busy = _floorPaneKey.currentState?.busyTableCount ?? 0;
    final canCurrent = _isTableOrderMode;
    final canAll = _useFloorAsPrimary && busy > 0;
    if (canCurrent && canAll && busy > 1) {
      final pick = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Trả về $_resNoun trống')),
          content: Text(tr('Chọn $_resNoun hiện tại hoặc tất cả $_resNoun đang mở.')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Huỷ')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'all'),
              child: Text(tr('Tất cả ($busy)')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, 'current'),
              child: Text(tr('${_resNoun[0].toUpperCase()}${_resNoun.substring(1)} hiện tại')),
            ),
          ],
        ),
      );
      if (pick == 'current') await _returnCurrentTableToEmpty();
      if (pick == 'all') {
        await _floorPaneKey.currentState
            ?.returnAllTablesToEmpty(requireOwnerPassword: noPassword);
      }
      return;
    }
    if (canCurrent) {
      await _returnCurrentTableToEmpty();
      return;
    }
    if (canAll) {
      await _floorPaneKey.currentState
          ?.returnAllTablesToEmpty(requireOwnerPassword: false);
    }
  }

  Future<void> _deleteCurrentSplitBill() async {
    if (_checkingOut || _parking || _splitBillBusy) return;
    if (!_isSplitBill) {
      await _returnCurrentTableToEmpty();
      return;
    }
    final name = (_tab.draftOrderNo ?? '').trim().isEmpty
        ? 'hóa đơn tách'
        : _tab.draftOrderNo!;
    final lineCount = _tab.cart.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa $name?')),
        content: Text(tr(
          lineCount > 0
              ? 'Xóa hóa đơn tách ($lineCount món). Bàn gốc vẫn giữ món còn lại.'
              : 'Hóa đơn tách đang trống. Xóa hóa đơn này, bàn gốc không đổi.',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Huỷ')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa hóa đơn')),
          ),
        ],
      ),
    );
    if (ok != true) return;

    _draftAutosavePending.remove(_tab);
    _suspendDraftAutosave = true;
    if (!await _awaitDraftAutosaveIdle(
        busyMessage: 'Đợi lưu xong rồi xóa hóa đơn')) {
      _suspendDraftAutosave = false;
      return;
    }

    final orderId = (_tab.draftOrderId ?? '').trim();
    if (orderId.isNotEmpty) {
      var del = await _api.cancelPosSaleDraft(orderId);
      if (del['isSuccess'] != true) {
        del = await _api.deletePosSale(orderId);
      }
      if (!mounted) return;
      if (del['isSuccess'] != true) {
        _suspendDraftAutosave = false;
        NotificationOverlayManager().showError(
          title: 'Không xóa được hóa đơn',
          message: del['message']?.toString() ?? 'Thử lại',
        );
        return;
      }
      _markFloorReleased(orderId);
    }

    if (!mounted) return;
    setState(() {
      _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
      _tab.sellerEmployeeId = _defaultSellerEmployeeId;
      _syncPaidAmount();
      _pendingKitchenCancels.clear();
      _floorMapVisible = true;
      _floorPaneKept = true;
      _tabletPaymentStage = false;
      _mobileProductPickerOpen = false;
    });
    _scheduleFloorQuietRefresh();
    _scheduleCustomerDisplayPublish();
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      _suspendDraftAutosave = false;
    });
    NotificationOverlayManager().showSuccess(
      title: 'Đã xóa hóa đơn tách',
      message: tr('Bàn gốc vẫn giữ món còn lại'),
    );
  }

  Future<void> _returnCurrentTableToEmpty() async {
    if (_checkingOut || _parking || _splitBillBusy) return;
    if (_isSplitBill) {
      await _deleteCurrentSplitBill();
      return;
    }
    if (!_isTableOrderMode) {
      NotificationOverlayManager().showWarning(
        title: 'Chưa gắn bàn',
        message: tr('Mở bàn rồi mới trả về trống'),
      );
      return;
    }
    final name = (_tab.serviceResourceName ?? '').trim().isEmpty
        ? 'bàn'
        : _tab.serviceResourceName!;
    final lineCount = _tab.cart.length;
    final total = _grandTotal;
    final busyCart = lineCount > 0 || total > 0;
    if (busyCart) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Trả $name về trống?')),
          content: Text(tr(
            'Bàn còn $lineCount món'
            '${total > 0 ? ' · ${_moneyFmt.format(total)} đ' : ''}.\n'
            'Xóa đơn tạm, không thu tiền, đóng phiên.',
          )),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ')),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Trả về trống')),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }

    _draftAutosavePending.remove(_tab);
    _suspendDraftAutosave = true;
    if (!await _awaitDraftAutosaveIdle(
        busyMessage: 'Đợi lưu xong rồi trả bàn')) {
      _suspendDraftAutosave = false;
      return;
    }

    final orderId = (_tab.draftOrderId ?? '').trim();
    if (orderId.isNotEmpty) {
      var del = await _api.cancelPosSaleDraft(orderId);
      if (del['isSuccess'] != true) {
        del = await _api.deletePosSale(orderId);
      }
      if (!mounted) return;
      if (del['isSuccess'] != true) {
        _suspendDraftAutosave = false;
        NotificationOverlayManager().showError(
          title: 'Không xóa được đơn',
          message: del['message']?.toString() ??
              'Không trả được bàn còn món.',
        );
        return;
      }
      _markFloorReleased(orderId);
    }

    final sid = (_tab.resourceSessionId ?? '').trim();
    final rid = (_tab.serviceResourceId ?? '').trim();
    if (sid.isNotEmpty) {
      await _api.closePosResourceSession(sid);
    } else if (rid.isNotEmpty) {
      await _api.freePosServiceResource(rid);
    }
    if (!mounted) return;
    if (rid.isNotEmpty) {
      _onFloorResourceFreed(rid);
    } else {
      setState(() {
        _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
        _tab.sellerEmployeeId = _defaultSellerEmployeeId;
        _syncPaidAmount();
        _pendingKitchenCancels.clear();
        _floorMapVisible = true;
        _floorPaneKept = true;
        _tabletPaymentStage = false;
        _mobileProductPickerOpen = false;
      });
    }
    _scheduleFloorQuietRefresh();
    _scheduleCustomerDisplayPublish();
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      _suspendDraftAutosave = false;
    });
    NotificationOverlayManager()
        .showSuccess(title: 'Đã trả về trống', message: name);
  }

  Future<void> _openCashierShiftScreen() async {
    if (!mounted) return;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => const PosHubScope(
          embeddedInHub: false,
          pushedSubPage: true,
          child: PosCashierShiftScreen(),
        ),
      ),
    );
  }

  Future<void> _openCashDrawerManual() async {
    // Két tiền: chỉ thu ngân (quyền thanh toán) — trước đây nhân viên chỉ được order cũng mở được két.
    if (!context.read<PermissionProvider>().canPosPay()) {
      NotificationOverlayManager().showError(
        title: 'Không đủ quyền',
        message: tr('Mở két cần quyền thu ngân (thanh toán) — nhờ quản lý tick trong Phân quyền'),
      );
      return;
    }
    // Một đường duy nhất: két nối máy Sunmi trong → API Sunmi; còn lại → ESC p tới
    // đúng máy hóa đơn. Trước đây gọi cả hai ⇒ Sunmi bật két 2–3 lần, máy khác
    // hãng lại báo «đã mở» dù không gửi được.
    final orch = PosPrintOrchestrator.instance;
    await orch.refreshConfig();
    final bill = orch.resolvePrinter(PosPrintDocumentTypes.saleInvoice);
    final onSunmi = await PosPrinterTransport.isSunmiDevice();
    var ok = false;
    if (onSunmi && (bill == null || bill.isSunmi)) {
      ok = await PosPrinterPeripheral.kickDrawerManual();
    } else if (bill != null) {
      ok = await orch.dispatchEscPos(
        documentType: PosPrintDocumentTypes.saleInvoice,
        bytes: PosPrinterPeripheral.openDrawerEscPos(
          pin: toThermalSettings(bill).cashDrawerPin,
        ),
        printerId: bill.id,
        skipDedup: true,
        showFeedback: false,
        acceptClaimedAsSuccess: false,
      );
    }
    if (!mounted) return;
    if (ok) {
      NotificationOverlayManager()
          .showSuccess(title: 'Két', message: tr('Đã gửi lệnh mở két'));
    } else {
      NotificationOverlayManager().showError(
        title: 'Két',
        message: bill == null && !onSunmi
            ? tr('Chưa cài máy in hóa đơn — két mở qua cổng RJ11 của máy in')
            : tr('Không mở được két — kiểm tra máy in hóa đơn / két RJ11'),
      );
    }
  }

  /// Dialog trên root navigator — toast overlay nằm dưới màn Thanh toán iPhone.
  /// Tài khoản Order (không có quyền thanh toán): lưu đơn rồi báo máy thu ngân tính tiền.
  bool _sendingToCashier = false;

  Future<void> _sendToCashier() async {
    if (_tab.cart.isEmpty || !mounted || _sendingToCashier) return;
    setState(() => _sendingToCashier = true);
    try {
      await _sendToCashierCore();
    } finally {
      if (mounted) setState(() => _sendingToCashier = false);
    }
  }

  Future<void> _sendToCashierCore() async {
    _tab.localDirty = true;
    await _awaitDraftAutosaveIdle(notifyBusy: false);
    await _persistDraftAutosave(showLockError: true);
    if (!mounted) return;
    final id = _tab.draftOrderId;
    if (id == null || id.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Chưa gửi được',
        message: tr('Chưa lưu được đơn lên máy chủ — kiểm tra kết nối rồi thử lại.'),
      );
      return;
    }
    final res = await ApiService().requestPosSalePayment(id);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      // Máy chủ bỏ yêu cầu trùng (cùng đơn, cùng tiền, vừa gửi) — không có thông báo thứ hai cho thu ngân.
      final data = res['data'];
      final duplicate = data is Map && data['duplicate'] == true;
      NotificationOverlayManager().showSuccess(
        title: 'Đã gửi thu ngân',
        message: duplicate
            ? tr('Thu ngân đã nhận yêu cầu vừa gửi — không gửi lại.')
            : tr('Máy thu ngân đã nhận yêu cầu tính tiền.'),
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'Chưa gửi được',
        message: res['message']?.toString() ?? tr('Vui lòng thử lại'),
      );
    }
  }

  Future<void> _showBlockingPayDialog({
    required String title,
    required String message,
    String? actionLabel,
    Future<void> Function()? onAction,
  }) async {
    NotificationOverlayManager().showWarning(title: title, message: message);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        title: Text(tr(title)),
        content: Text(tr(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Đóng')),
          ),
          if (actionLabel != null && onAction != null)
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(onAction());
              },
              child: Text(tr(actionLabel)),
            ),
        ],
      ),
    );
  }

  Future<bool> _ensureOpenCashierShiftIfRequired() async {
    if (_industrySettings?.enableCashierShift != true) return true;
    final res = await _api.getPosCashierShiftCurrent();
    if (!mounted) return false;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      await _showBlockingPayDialog(
        title: 'Không kiểm tra được ca',
        message: res['message']?.toString() ??
            'Mạng lỗi hoặc máy chủ không phản hồi. Thử lại trước khi thanh toán.',
      );
      return false;
    }
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final enabled = data['enabled'] == true || data['Enabled'] == true;
    if (!enabled) return true;
    final open = data['open'] == true || data['Open'] == true;
    if (open) return true;
    await _showBlockingPayDialog(
      title: 'Chưa mở ca',
      message: tr('Cần mở ca thu ngân trước khi thanh toán.'),
      actionLabel: 'Mở ca',
      onAction: _openCashierShiftScreen,
    );
    return false;
  }

  String? _shippingCarrierCodeOrNull(String? partner) {
    final p = (partner ?? '').trim().toLowerCase();
    if (p.isEmpty) return null;
    if (p == 'ghn' || p.contains('giao hàng nhanh') || p.contains('giaohangnhanh')) {
      return 'Ghn';
    }
    if (p == 'ghtk' || p.contains('tiết kiệm') || p.contains('tietkiem')) {
      return 'Ghtk';
    }
    if (p == 'viettelpost' || p.contains('viettel')) return 'ViettelPost';
    if (p == 'ahamove' || p.contains('aha')) return 'Ahamove';
    if (p == 'spx' ||
        p.contains('spx') ||
        p.contains('shopee express') ||
        p.contains('shopeeexpress')) {
      return 'Spx';
    }
    return null;
  }

  List<MapEntry<String, String>> _parseEnabledShippingCarriers(
    Map<String, dynamic> res,
  ) {
    final out = <MapEntry<String, String>>[];
    if (res['isSuccess'] == true && res['data'] is List) {
      for (final e in res['data'] as List) {
        if (e is! Map) continue;
        final m = Map<String, dynamic>.from(e);
        final code = (m['code'] ?? m['Code'] ?? '').toString().trim();
        if (code.isEmpty) continue;
        final name = (m['name'] ?? m['Name'] ?? code).toString();
        out.add(MapEntry(code, name));
      }
    }
    return out;
  }

  List<MapEntry<String, String>> _orderShippingCarriers(
    List<MapEntry<String, String>> list, {
    required bool preferAhamoveFirst,
  }) {
    if (list.isEmpty) return list;
    const retailOrder = ['Ghn', 'Ghtk', 'Spx', 'ViettelPost', 'Ahamove'];
    const fnbOrder = ['Ahamove', 'Ghn', 'Ghtk', 'Spx', 'ViettelPost'];
    final order = preferAhamoveFirst ? fnbOrder : retailOrder;
    int rank(String code) {
      final i = order.indexWhere((c) => c.toLowerCase() == code.toLowerCase());
      return i < 0 ? 99 : i;
    }
    final copy = [...list];
    copy.sort((a, b) => rank(a.key).compareTo(rank(b.key)));
    return copy;
  }

  void _ensureDeliveryPartnerSelected() {
    if (_enabledShippingCarriers.isEmpty) return;
    final cur = _shippingCarrierCodeOrNull(_tab.deliveryPartner);
    final ok = cur != null &&
        _enabledShippingCarriers.any((e) => e.key.toLowerCase() == cur.toLowerCase());
    if (ok) return;
    final first = _enabledShippingCarriers.first;
    _tab.deliveryPartner = first.key;
    _tab._deliveryPartnerCtrl.text = first.key;
  }

  Future<void> _reloadEnabledShippingCarriers() async {
    final preferAhamove = _sellProfile.usesFloorPlan;
    final res = await _api.getPosShippingEnabled();
    if (!mounted) return;
    setState(() {
      _enabledShippingCarriers = _orderShippingCarriers(
        _parseEnabledShippingCarriers(res),
        preferAhamoveFirst: preferAhamove,
      );
      if (_sellMode == _SellMode.delivery) {
        _ensureDeliveryPartnerSelected();
      }
    });
  }

  Future<void> _quoteDeliveryFee({VoidCallback? onMutate}) async {
    final code = _shippingCarrierCodeOrNull(_tab.deliveryPartner);
    if (code == null) {
      NotificationOverlayManager().showWarning(
        title: 'Chọn đối tác',
        message: _enabledShippingCarriers.isEmpty
            ? tr('Chưa bật đơn vị giao hàng — vào Thiết lập → Đơn vị giao hàng')
            : tr('Chọn đơn vị vận chuyển'),
      );
      return;
    }
    final addr = (_tab.deliveryAddress ?? '').trim();
    final phone = (_tab.deliveryPhone ?? '').trim();
    if (addr.isEmpty || phone.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Thiếu thông tin',
        message: tr('Nhập SĐT và địa chỉ giao hàng'),
      );
      return;
    }
    final province = (_tab.deliveryProvince ?? '').trim();
    final ward = (_tab.deliveryWard ?? '').trim();
    final fullAddr = [
      addr,
      if (ward.isNotEmpty) ward,
      if (province.isNotEmpty) province,
    ].join(', ');
    setState(() => _quotingShipFee = true);
    final res = await _api.quotePosShipping({
      'carrierCode': code,
      'toName': _tab.customer?.name ?? 'Khách',
      'toPhone': phone,
      'toAddress': fullAddr,
      'toProvince': province.isEmpty ? null : province,
      'toDistrict': _tab.deliveryDistrict ?? (ward.isEmpty ? null : ward),
      'toWard': ward.isEmpty ? null : ward,
      'weightGrams': 500,
      'codAmount': 0,
      'insuranceValue': _grandTotal,
    });
    if (!mounted) return;
    setState(() => _quotingShipFee = false);
    final data = res['data'];
    final ok = res['isSuccess'] == true &&
        data is Map &&
        (data['success'] == true || data['Success'] == true);
    if (!ok) {
      final msg = data is Map
          ? (data['message'] ?? data['Message'] ?? res['message'])
          : res['message'];
      NotificationOverlayManager().showError(
        title: 'Không ước tính được',
        message: '${msg ?? res}',
      );
      return;
    }
    final feeRaw = data['fee'] ?? data['Fee'] ?? 0;
    final fee = (feeRaw is num) ? feeRaw.toDouble() : double.tryParse('$feeRaw') ?? 0;
    setState(() {
      _tab.deliveryFee = fee;
      _tab._deliveryFeeCtrl.text = fee.toStringAsFixed(0);
    });
    onMutate?.call();
    NotificationOverlayManager().showSuccess(
      title: 'Phí ship',
      message: '${_moneyFmt.format(fee)} (${data['serviceName'] ?? data['ServiceName'] ?? code})',
    );
  }

  Future<void> _maybeOfferCreateShipment({
    required String? orderId,
    required String? partner,
    required String orderNo,
  }) async {
    final code = _shippingCarrierCodeOrNull(partner);
    if (orderId == null || orderId.isEmpty || code == null || !mounted) return;
    final create = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tạo vận đơn?')),
        content: Text(tr(
            'Tạo vận đơn $code cho đơn $orderNo ngay sau thanh toán?')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Để sau')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Tạo vận đơn')),
          ),
        ],
      ),
    );
    if (create != true || !mounted) return;
    final res = await _api.createPosShipment({
      'carrierCode': code,
      'orderId': orderId,
      'weightGrams': 500,
    });
    if (!mounted) return;
    final data = res['data'];
    final ok = res['isSuccess'] == true &&
        data is Map &&
        (data['success'] == true || data['Success'] == true);
    if (ok) {
      final tracking =
          data['trackingCode'] ?? data['TrackingCode'] ?? '';
      NotificationOverlayManager().showSuccess(
        title: 'Đã tạo vận đơn',
        message: tracking.toString().isEmpty
            ? code
            : 'Mã: $tracking',
      );
      unawaited(PosShippingLabelPrinter.autoPrintAfterCreate(orderId));
    } else {
      final msg = data is Map
          ? (data['message'] ?? data['Message'] ?? res['message'])
          : res['message'];
      NotificationOverlayManager().showError(
        title: 'Không tạo được vận đơn',
        message: '${msg ?? res}',
      );
    }
  }

  /// Bàn đang mở trên máy khác (chỉ xem) → hộp thoại rõ ràng thay vì im lặng.
  /// Khóa cũ (máy kia đã rời bàn) thì [_ensureCanEditActiveDraft] tự lấy quyền; còn đang
  /// mở thì máy chủ không cho cướp → chỉ hướng dẫn, không đưa nút «Lấy quyền» chắc chắn lỗi.
  /// Trước đây nút Thanh toán vẫn bấm được, vào màn thanh toán rồi không phản hồi.
  Future<bool> _guardReadOnlyBeforePay() async {
    if (!_tab.draftReadOnly) return true;
    if (await _ensureCanEditActiveDraft()) return true;
    if (!mounted) return false;
    NotificationOverlayManager().clear();
    final holder = _tab.lockedByLabel;
    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.lock_outline_rounded, size: 32),
        title: Text(tr('Bàn đang mở trên máy khác')),
        content: Text(tr(holder != null
            ? 'Bàn đang mở trên $holder — máy này chỉ xem, chưa thanh toán được.\n\n'
                'Trên máy đó bấm «Thoát bàn» hoặc về sơ đồ bàn, rồi thanh toán lại ở đây.'
            : 'Máy này đang chỉ xem bàn, chưa thanh toán được.\n\n'
                'Máy đang giữ bàn cần «Thoát bàn» hoặc về sơ đồ bàn trước.')),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Đã hiểu')),
          ),
        ],
      ),
    );
    return false;
  }

  /// Nút Thanh toán / Hoàn thành do người bấm (không dùng cho tự hoàn tất chuyển khoản).
  Future<void> _checkoutTapped() async {
    // Chạm xuyên: lần chạm thứ 2 vào «Thanh toán» rơi đúng nút «HOÀN TẤT» vừa hiện cùng chỗ → đơn hoàn
    // tất ngay, chưa kịp xem tiền. Bỏ qua lần bấm trong 0,7 giây đầu sau khi mở màn thanh toán.
    final opened = _paymentStageOpenedAt;
    if (opened != null && DateTime.now().difference(opened) < const Duration(milliseconds: 700)) return;
    if (!await _guardReadOnlyBeforePay()) return;
    await _checkout();
  }

  /// Hỏi trước khi thanh toán bàn còn món «Chưa báo bếp» (test 10/12: thanh toán xong, bếp không hề
  /// nhận ly size L). Bỏ qua khi lần thanh toán này đã tự in phiếu bếp (chip «In bếp» đang bật).
  Future<bool> _confirmUnsentKitchenBeforePay() async {
    if (!_showKitchenAction) return true;
    final pending = _tab.cart.where((l) => l.kitchenHasPending).toList();
    if (pending.isEmpty) return true;
    final printsOnPay = _quickPrintKitchen &&
        _printSettings.kitchenSlipPrintMode != PosKitchenSlipPrintMode.off;
    if (printsOnPay) return true;
    final word = _kitchenActionWord;
    final names = pending.take(4).map((l) => '• ${l.product.name}').join('\n');
    final more = pending.length > 4 ? '\n… và ${pending.length - 4} món khác' : '';
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.soup_kitchen_outlined, color: SboxColors.warning, size: 40),
        title: Text(tr('Còn ${pending.length} món chưa ${word.toLowerCase()}')),
        content: Text(tr('$names$more\n\nThanh toán luôn thì bếp sẽ không nhận các món này.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, 'back'), child: Text(tr('Quay lại'))),
          OutlinedButton(onPressed: () => Navigator.pop(ctx, 'pay'), child: Text(tr('Vẫn thanh toán'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'send'), child: Text(tr('$word rồi thanh toán'))),
        ],
      ),
    );
    if (!mounted) return false;
    if (choice == 'pay') return true;
    if (choice != 'send') return false;
    _kitchenPostSave = null;
    await _kitchenSendCurrentTable();
    if (!mounted) return false;
    final postSave = _kitchenPostSave;
    _kitchenPostSave = null;
    if (postSave != null) {
      await postSave;
      if (!mounted) return false;
    }
    // Gửi lỗi (mất mạng, máy in…) → dừng lại để thu ngân xem, không thanh toán ngầm.
    return !_tab.cart.any((l) => l.kitchenHasPending);
  }

  /// «Báo bếp» cho quán ăn / cafe; ngành khác (karaoke, salon…) bật báo chế biến thì gọi «Báo chế biến».
  String get _kitchenActionWord =>
      _sellProfile.usesKitchenNotify ? 'Báo bếp' : 'Báo chế biến';

  Future<void> _checkout() async {
    // Đang thanh toán dở: cờ «in vì CK về» thuộc lần đang chạy — không xóa.
    if (_checkingOut) return;
    // Mọi lần thoát trước khối try phải xóa cờ «in vì CK về»: để lại thì lần thanh toán tay sau gặp đơn
    // đã thu ở máy khác bị coi là «CK về trên máy này» (in bill, không hiện hộp cảnh báo).
    void dropForcedPrint() => _forceInvoicePrintOnce = false;
    if (_parking || _tab.cart.isEmpty) {
      dropForcedPrint();
      return;
    }
    if (_industrySettings?.requireStaffOnService == true) {
      for (final line in _tab.cart) {
        final p = line.product;
        final combo = p.comboLines ?? const <PosComboLine>[];
        if (p.productType == PosProductType.service &&
            (line.assignedEmployeeId == null ||
                line.assignedEmployeeId!.isEmpty) &&
            line.staffAssignments.isEmpty) {
          NotificationOverlayManager().showWarning(
            title: 'Chưa chọn nhân viên',
            message: tr('«${p.name}» là dịch vụ — chọn NV để tính hoa hồng'),
          );
          await _assignLineStaff(line);
          dropForcedPrint();
          return;
        }
        if (p.productType == PosProductType.combo) {
          for (final c in combo) {
            if (c.componentProductType.toLowerCase() != 'service') continue;
            final hit = line.staffAssignments.any(
                (a) => a.componentProductId == c.componentProductId);
            if (!hit &&
                (line.assignedEmployeeId == null ||
                    line.assignedEmployeeId!.isEmpty)) {
              NotificationOverlayManager().showWarning(
                title: 'Chưa chọn nhân viên',
                message: tr(
                    'Combo «${p.name}»: chọn NV cho «${c.componentProductName}»'),
              );
              await _assignLineStaff(line);
              dropForcedPrint();
              return;
            }
          }
        }
      }
    }
    // Thẻ tập / gói buổi gắn theo khách: bán cho «Người tiêu dùng» thì thu tiền nhưng máy chủ
    // không tạo được thẻ (không có ai để ghi) — chặn trước, kể cả nhánh bán offline. Không phụ thuộc công tắc
    // «Gói buổi»: máy chủ luôn cộng buổi khi bán gói (cửa hàng đổi ngành vẫn bán thẻ cũ).
    if (_tab.customer == null &&
        _tab.cart.any((l) => l.product.sessionPackCount > 0)) {
      NotificationOverlayManager().showError(
        title: 'Thiếu khách hàng',
        message: tr(_industrySettings?.sellProfile == PosSellProfile.gym
            ? 'Thẻ tập / gói buổi phải gắn với khách — chọn hoặc thêm khách trước khi thanh toán.'
            : 'Gói buổi / liệu trình phải gắn với khách — chọn hoặc thêm khách trước khi thanh toán.'),
      );
      dropForcedPrint();
      return;
    }
    // Dòng thanh toán trỏ tới nguồn không còn (tài khoản ngân hàng vừa tắt, tắt Tingee / loa MoMo, tải nguồn lỗi):
    // _sourceByKey trả về «Tiền mặt» → đơn chuyển khoản bị ghi tiền mặt vào két. Bắt chọn lại.
    if (_tab.paymentLines.any((p) => p.amount > 0 &&
        p.sourceKey != _PosPaymentSource.cashKey &&
        !_paymentSources.any((s) => s.key == p.sourceKey))) {
      NotificationOverlayManager().showError(
        title: 'Nguồn thanh toán không còn',
        message: tr('Tài khoản / hình thức của một dòng thanh toán đã bị tắt hoặc chưa tải được. '
            'Chọn lại hình thức thanh toán rồi thanh toán.'),
      );
      dropForcedPrint();
      return;
    }
    // Còn món chưa báo bếp mà lần thanh toán này không in phiếu bếp → bếp không bao giờ nhận món.
    if (!await _confirmUnsentKitchenBeforePay()) {
      dropForcedPrint();
      return;
    }
    if (_checkingOut) return;
    if (!mounted) {
      dropForcedPrint();
      return;
    }
    // Khóa UI ngay — trước mọi await — tránh double-tap tạo 2 request chồng.
    setState(() {
      _checkingOut = true;
      _syncCheckoutKitchenChip();
    });
    final paidSessionId = _tab.resourceSessionId;
    // Máy chủ đã nhận thanh toán — lỗi sau mốc này không phải «thanh toán thất bại».
    var paidOnServer = false;
    try {
      final perm = Provider.of<PermissionProvider>(context, listen: false);
      if (!perm.canPosPay()) {
        unawaited(_showBlockingPayDialog(
          title: 'Không có quyền thanh toán',
          message: tr('Tài khoản Order chỉ tạm tính — bấm «Gửi thu ngân» để thu ngân tính tiền.'),
          actionLabel: 'Gửi thu ngân',
          onAction: _sendToCashier,
        ));
        return;
      }

      if (!_serverReachable) {
        await _checkoutOffline();
        return;
      }
      if (PosOfflineService.isOfflineSession(_tab.resourceSessionId)) {
        if (!await _promoteOfflineTable(_tab) || _tab.cart.isEmpty) return;
      }
      if (!await _ensureOpenCashierShiftIfRequired()) return;

      if (!await _awaitDraftAutosaveIdle(
            busyMessage: 'Đợi lưu xong rồi thanh toán lại')) {
        return;
      }

      if (!await _ensureCanEditActiveDraft()) return;
      if (!_ensureResourceIfRequired()) return;

      // Voucher phải khớp giỏ hiện tại trước khi tính còn thiếu / hạn mức nợ.
      _voucherRevalidateTimer?.cancel();
      if (!await _revalidateVoucher()) {
        NotificationOverlayManager().showWarning(
          title: 'Voucher',
          message: tr('Chưa kiểm tra lại được voucher theo giỏ mới — máy chủ sẽ tính lại khi thanh toán.'),
        );
      }
      if (!mounted) return;
      // Tính lại giờ TRƯỚC khi kiểm tiền thiếu / hạn mức nợ: trước đây kiểm theo số cũ (5 giây trước) rồi mới tính lại
      // → qua mốc phút / block lúc bấm, ô tiền tự tăng theo mà thu ngân không thấy.
      _refreshTimedLineQtys();
      final paid = _effectivePaidAmount;
      final due = (_grandTotal - paid).clamp(0, double.infinity);
      if (due > 0 && _tab.customer == null) {
        NotificationOverlayManager().showError(
          title: 'Thiếu khách hàng',
          message: tr(
              'Chọn khách hàng để ghi nợ phần còn thiếu (${_moneyFmt.format(due)})'),
        );
        return;
      }
      // Hạn mức nợ / đơn quá hạn: hỏi trước (máy chủ vẫn chặn nếu cửa hàng bật chặn).
      if (due > 0.5 && _tab.customer != null && !await _confirmCreditSale(_tab.customer!, due.toDouble())) {
        return;
      }

      if (!await _refreshCartStockBeforeCheckout()) return;
      if (!_validateFullCartStock()) return;

      await _ensureDeviceReady();
      if (!await _collectSerialsBeforeCheckout()) return;

      final oldDebtCollected = _oldDebtCollected;
      final body = _buildSaleBody(complete: true);

      Future<Map<String, dynamic>> payOnce() => _tab.draftOrderId != null
          ? _api.updatePosSale(_tab.draftOrderId!, body)
          : _createSaleFor(_tab, body, keepRequestId: true);
      // Lần bấm trước của chính máy này chưa rõ kết quả → «đã thanh toán trước đó» là lần đó.
      final retryOfUncertainPay = _tab.payOutcomeUnknown;

      var res = await payOnce();
      // 409 xung đột serialization/mã phiếu — thử lại 1 lần (server cũng đã retry).
      if (res['isSuccess'] != true && _isRetryableCheckoutConflict(res)) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
        if (!mounted) return;
        final retryBody = _buildSaleBody(complete: true);
        res = _tab.draftOrderId != null
            ? await _api.updatePosSale(_tab.draftOrderId!, retryBody)
            : await _createSaleFor(_tab, retryBody, keepRequestId: true);
      }
      if (!mounted) return;
      if (_isUncertainPayFailure(res)) {
        _tab.payOutcomeUnknown = true;
      } else if (res['isSuccess'] != true) {
        // Máy chủ trả lời rõ ràng (từ chối) → lần TT sau là lần mới.
        _tab.payOutcomeUnknown = false;
      }

      // Mất mạng giữa lúc thanh toán: cho thanh toán offline (máy chủ nếu đã nhận đơn sẽ trả đúng đơn đó
      // theo mã yêu cầu — không tạo đơn đôi).
      if (res['isSuccess'] != true &&
          PosOfflineService.isConnectionFailure(res) &&
          PosOfflineService.instance.enabled) {
        await _checkoutOffline(afterFailure: true);
        return;
      }
      if (res['isSuccess'] != true &&
          '${res['message'] ?? ''} ${res['errors'] ?? ''}'.contains('vừa thay đổi ở máy khác')) {
        // Máy khác / bếp vừa thêm món vào bàn — máy chủ không thu theo giỏ cũ. Lưu giỏ (máy chủ gộp, máy
        // nạp lại giỏ đã gộp), báo thu ngân xem lại tổng rồi bấm lại. Món chưa lưu trên máy này vẫn giữ.
        setState(() => _checkingOut = false);
        _tab.localDirty = true;
        final saved = await _persistDraftAutosave(
          forTab: _tab,
          showLockError: true,
          retryOnConflict: true,
        );
        if (!mounted) return;
        if (!saved) await _reconcileDraftTabAgainstServer(_tab);
        if (!mounted) return;
        await _showBlockingPayDialog(
          title: 'Bàn vừa có thay đổi',
          message: 'Máy khác hoặc bếp vừa thêm / sửa món trên bàn này. Giỏ đã được cập nhật — '
              'kiểm tra lại tổng tiền rồi bấm thanh toán lại.',
        );
        return;
      }
      if (res['isSuccess'] != true) {
        if (_isLockConflict(res)) {
          await _handleMutationLockConflict(res, title: 'Không thanh toán được');
        } else {
          final uncertain = _tab.payOutcomeUnknown;
          final msg = uncertain
              ? 'Máy chủ phản hồi chậm — chưa rõ đã nhận thanh toán hay chưa. KHÔNG thu tiền lần nữa bằng '
                  'cách khác: bấm Thanh toán lại để kiểm tra (đã nhận thì máy chủ trả lại đúng đơn đó, '
                  'không tạo đơn trùng).'
              : res['message']?.toString() ?? 'Thanh toán thất bại';
          final shiftBlocked = !uncertain &&
              (msg.contains('Chưa mở ca') || msg.toLowerCase().contains('ca thu ngân'));
          await _showBlockingPayDialog(
            title: shiftBlocked
                ? 'Chưa mở ca'
                : uncertain
                    ? 'Chưa rõ kết quả thanh toán'
                    : 'Không thanh toán được',
            message: msg,
            actionLabel: shiftBlocked ? 'Mở ca' : null,
            onAction: shiftBlocked ? _openCashierShiftScreen : null,
          );
        }
        return;
      }

      paidOnServer = true;
      final data = res['data'] as Map<String, dynamic>?;
      final orderId = data?['id']?.toString();
      final orderNo = data?['orderNo']?.toString() ?? '';
      // Máy chủ: đơn đã hoàn tất TRƯỚC lần bấm này (máy khác / Tingee / lần gửi trước) → không phải vừa
      // thu tiền: không in, không HĐĐT, báo rõ để thu ngân không thu lần hai. Giỏ vẫn làm trống, trả bàn.
      // Máy chủ báo «đã hoàn tất trước đó» nhưng đó là lần bấm trước (504) của chính máy này → coi như vừa
      // thu: in hóa đơn, phiếu kho / bếp như thường (trước đây không in, còn báo «máy khác đã thu»).
      final alreadyPaid = data?['alreadyCompleted'] == true && !retryOfUncertainPay;
      // Tingee báo tiền về ngay trên máy này: máy chủ thường đã tự chốt đơn khi nhận webhook →
      // «đã TT trước đó» là chính lần CK đang chờ, không phải máy khác. Vẫn in hóa đơn, không hiện
      // hộp cảnh báo (trước đây QR đóng nhưng bill không in, thu ngân tưởng lỗi).
      final paidByTingeeHere = alreadyPaid && _forceInvoicePrintOnce;

      // Viên gọn góc trái dưới, không kêu — trước đây thanh toán xong không có phản hồi nào
      // (in / kho vẫn báo riêng khi lỗi).
      debugPrint('POS checkout OK: $orderNo${alreadyPaid ? ' (đã TT trước đó)' : ''}');
      if (paidByTingeeHere) {
        NotificationOverlayManager().showSuccess(
          title: 'Đã thanh toán chuyển khoản',
          message: [
            if (orderNo.isNotEmpty) orderNo,
            '${_moneyFmt.format(_grandTotal)} đ',
          ].join(' · '),
        );
      } else if (alreadyPaid) {
        unawaited(_showBlockingPayDialog(
          title: 'Đơn đã được thanh toán trước đó',
          message: '${orderNo.isEmpty ? 'Đơn này' : orderNo} đã được thanh toán (máy khác, chuyển khoản tự '
              'động hoặc lần gửi trước). Không thu tiền thêm. Cần in lại thì mở Đơn hàng.',
        ));
      } else NotificationOverlayManager().showSuccess(
        title: 'Đã thanh toán',
        message: [
          if (orderNo.isNotEmpty) orderNo,
          if ((_tab.serviceResourceName ?? '').isNotEmpty) _tab.serviceResourceName!,
          '${_moneyFmt.format(_grandTotal)} đ',
        ].join(' · '),
      );
      // Máy chủ tính lại (giờ, giá, cọc…) ra số còn nợ lớn hơn màn bán định ghi nợ → phần chênh đã thành nợ (khách
      // lẻ: đơn còn nợ) mà trước đây thu ngân không được báo.
      final serverDue = (data?['balanceDue'] as num?)?.toDouble() ?? 0;
      if (!alreadyPaid && serverDue > due + 0.5) {
        final shortBy = _moneyFmt.format(serverDue - due);
        unawaited(_showBlockingPayDialog(
          title: 'Đơn còn thiếu tiền',
          message: tr('Đơn $orderNo còn thiếu $shortBy đ so với màn bán (giờ / giá tính lại khi thanh toán) — đã ghi là còn nợ. Thu thêm của khách rồi thu nợ ở Đơn hàng.'),
        ));
      }
      // Đơn vừa ghi nợ / trả bớt → số nợ đã đọc của khách không còn đúng.
      final paidCustomer = _tab.customer;
      if (paidCustomer != null) _debtSummaries.remove(paidCustomer.id);
      if (paidCustomer != null && _collectOldDebtAfterPay) {
        _collectOldDebtAfterPay = false;
        if (oldDebtCollected > 0) {
          NotificationOverlayManager().showSuccess(
            title: 'Đã thu nợ cũ',
            message: tr('${paidCustomer.name}: ${_moneyFmt.format(oldDebtCollected)} đ (phiếu thu nợ kèm đơn $orderNo)'),
          );
        } else {
          // Không đưa thêm tiền cho nợ cũ → mở hộp thu nợ để nhập số thu thực tế.
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            if (!mounted) return;
            final res = await _api.getPosCustomerById(paidCustomer.id);
            if (!mounted) return;
            final fresh = res['isSuccess'] == true && res['data'] is Map
                ? PosCustomer.fromJson(Map<String, dynamic>.from(res['data'] as Map))
                : paidCustomer;
            if (fresh.currentDebt > 0) await showPosCustomerDebtCollectDialog(context, customer: fresh);
          });
        }
      }
      if (!alreadyPaid) _notifyEInvoiceAfterCheckout(data, orderNo);

      final shipPartner = _sellMode == _SellMode.delivery ? _tab.deliveryPartner : null;
      final shipOrderId = orderId;

      final soldLines = _cartStockLinesFromCart();
      final alreadySentToWarehouse = _warehouseAlreadyPrintedMap();
      // Giữ tên khu/bàn trước khi reset tab — phiếu TT cần in đúng.
      final printAreaName = _tab.serviceAreaName;
      final printTableName = _tab.serviceResourceName;
      final printResourceId = _tab.serviceResourceId;
      final cupLabelLines = _quickPrintCup && (_industrySettings?.sellProfile.usesFnbItemTypes ?? true)
          ? List<_SellCartLine>.from(
              _tab.cart.where((l) => l.cupLabelPendingQty > 0))
          : const <_SellCartLine>[];
      final cupTableLabel = formatPosTableLabel(
        areaName: printAreaName,
        tableName: printTableName,
      );
      final cupOrderNo = orderNo.isNotEmpty ? orderNo : _tab.draftOrderNo;
      final paidSlot = _tab.invoiceSlot;
      // Khách đưa / tiền thối cho hóa đơn in ngay sau thanh toán (máy chủ cắt phần đưa dư) — lấy trước khi xóa giỏ.
      final printCash = _cashTenderedForPrint(_tab);
      final printChange = printCash > 0 ? _changeAmount : 0.0;
      final paidResourceId = _tab.serviceResourceId?.toLowerCase();
      final useFloor = _useFloorAsPrimary;
      final wantInvoicePrint = paidByTingeeHere ||
          (!alreadyPaid && (_quickPrintInvoice || _forceInvoicePrintOnce));
      final warehouseAuto = !alreadyPaid &&
          _printSettings.warehousePrintMode == PosWarehousePrintMode.auto;
      // Chip «In bếp» + chế độ in: giữ đúng thiết lập «tự in sau TT».
      // Không tắt bàn F&B — lỗi mẫu sai nằm ở chỗ chọn máy (Sunmi trong), không phải chỗ này.
      // Chỉ ngành có bếp (nhà hàng / cafe). Thiết lập in lưu theo MÁY: máy từng dùng cho quán ăn đổi sang
      // cửa hàng bán lẻ vẫn bật «in bếp khi TT» → mỗi đơn siêu thị in phiếu bếp lỗi, kẹt «In treo»
      // (chip «In bếp» lại ẩn ở bán lẻ nên không tắt được).
      final kitchenAuto = !alreadyPaid &&
          _kitchenNotifyOn &&
          _quickPrintKitchen &&
          _printSettings.kitchenSlipPrintMode != PosKitchenSlipPrintMode.off &&
          _tab.cart.any((l) => l.kitchenHasPending);
      final kitchenAutoLines = kitchenAuto
          ? _tab.cart
              .where((l) => l.kitchenHasPending)
              .expand((l) => l.kitchenTicketLines())
              .toList()
          : const <KitchenTicketLine>[];
      final kitchenAutoTable = formatPosTableLabel(
        areaName: printAreaName,
        tableName: printTableName,
      );

      // Đóng phiên + in nền — không chặn UI sau khi API TT thành công.
      if ((_tab.splitFromOrderId ?? '').isEmpty &&
          paidSessionId != null &&
          paidSessionId.isNotEmpty) {
        unawaited(() async {
          try {
            await _api.closePosResourceSession(paidSessionId);
          } catch (_) {}
        }());
      }

      if (!alreadyPaid && cupLabelLines.isNotEmpty) {
        unawaited(_printCupLabelsForLines(
          cupLabelLines,
          tableLabelOverride: cupTableLabel,
          orderNoOverride: cupOrderNo,
          showFeedback: false,
        ));
      }

      _stopDraftLockHeartbeat();
      _draftAutosavePending.remove(_tab);
      _suspendDraftAutosave = true;
      if (orderId != null && orderId.isNotEmpty) {
        _markFloorReleased(orderId);
      }
      // Màn khách: giữ «Thanh toán thành công» (đơn máy khác đã thu thì không).
      if (!alreadyPaid || paidByTingeeHere) _holdCustomerDisplayPaid(orderNo: orderNo);
      // Giỏ đã thu → bỏ bản giữ trên máy (lưu lỗi trước đó). Còn lại thì lần mở app sau đồng bộ thành nháp
      // mới chứa đúng các món đã bán.
      _tab.offlineSnapFp = null;
      unawaited(PosOfflineService.instance.removeCart(_tab.localKey));
      setState(() {
        _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
        _tab.sellerEmployeeId = _defaultSellerEmployeeId;
        _syncPaidAmount();
        if (paidResourceId != null && paidResourceId.isNotEmpty) {
          _billRequestedResourceIds = {
            for (final e in _billRequestedResourceIds)
              if (e.toLowerCase() != paidResourceId) e,
          };
          _kitchenClearedResourceIds = {
            for (final e in _kitchenClearedResourceIds)
              if (e.toLowerCase() != paidResourceId) e,
          };
        }
        // TT xong: luôn thoát màn thanh toán, quay về đơn/giỏ. Trước đây chỉ reset
        // cho F&B (useFloor) nên bán lẻ/tablet kẹt lại màn thanh toán sau khi TT.
        _tabletPaymentStage = false;
        if (useFloor) {
          _floorMapVisible = true;
          // Không bump epoch — tránh remount sơ đồ chậm; poll/flags đủ cập nhật Free.
        }
      });
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        _suspendDraftAutosave = false;
      });
      if (useFloor) {
        _markFloorResourceFreed(printResourceId);
        _scheduleFloorQuietRefresh();
      }
      _scheduleCustomerDisplayPublish();
      // Patch qua notifier + cache catalog (không chỉ GlobalKey — F&B/tablet
      // dispose lưới khi về sơ đồ / màn TT nên currentState thường null).
      ScreenRefreshNotifier.refreshPosAfterStockChange(
        sellStockLines: soldLines,
        reloadSellCatalog: false,
        storeId: _storeId,
      );

      unawaited(_maybeOfferCreateShipment(
        orderId: shipOrderId,
        partner: shipPartner,
        orderNo: orderNo,
      ));

      // Slot TMP: nạp nền. F&B về sơ đồ — không chặn.
      if (!useFloor) {
        unawaited(() async {
          await _reloadInvoiceSlot(paidSlot);
          if (mounted) _restartDraftLockHeartbeat();
        }());
      } else {
        _restartDraftLockHeartbeat();
      }

      if (orderId != null &&
          (wantInvoicePrint || warehouseAuto || kitchenAutoLines.isNotEmpty)) {
        final enriched = data == null
            ? null
            : <String, dynamic>{
                ...Map<String, dynamic>.from(data),
                if ((printAreaName ?? '').isNotEmpty)
                  'serviceAreaName': printAreaName,
                if ((printTableName ?? '').isNotEmpty)
                  'serviceResourceName': printTableName,
                if ((printResourceId ?? '').isNotEmpty)
                  'serviceResourceId': printResourceId,
              };
        // Tuần tự: hóa đơn → bếp (nếu auto) → xuất kho.
        unawaited(() async {
          if (wantInvoicePrint) {
            await _maybePrintOrder(
              orderId,
              orderJson: enriched ?? data,
              areaNameOverride: printAreaName,
              tableNameOverride: printTableName,
              cashTendered: printCash,
              changeAmount: printChange,
            );
          }
          if (kitchenAutoLines.isNotEmpty) {
            var enqueuedPerPrinterFail = false;
            final kitchenOk = await printKitchenCompactSlip(
              tableName: kitchenAutoTable,
              isCancel: false,
              lines: kitchenAutoLines,
              senderName: _kitchenSenderName(),
              orderNo: orderNo.isNotEmpty ? orderNo : null,
              // Sau TT: không toast thêm (đã toast lúc Báo bếp nếu có).
              showFeedback: false,
              waitForCompletion: false,
              skipDedup: false,
              onCloudHang: ({
                required String jobId,
                required String printerId,
                required String printerName,
                required List<KitchenTicketLine> lines,
                String? referenceNo,
              }) {
                _enqueueFailedKitchenPrint(
                  PendingKitchenPrintJob(
                    id: 'kitchen_pay_hang_$jobId',
                    isCancel: false,
                    tableName: kitchenAutoTable,
                    senderName: _kitchenSenderName(),
                    orderNo: orderNo,
                    lines: lines,
                    printerId: printerId,
                    printerName: printerName,
                    errorMessage: 'Chưa in báo bếp sau TT ($printerName)',
                  ),
                );
              },
              onPrinterFailed: ({
                required String printerId,
                required String printerName,
                required List<KitchenTicketLine> lines,
                required String errorMessage,
              }) {
                enqueuedPerPrinterFail = true;
                _enqueueFailedKitchenPrint(
                  PendingKitchenPrintJob(
                    id:
                        'kitchen_pay_fail_${printerId}_${DateTime.now().millisecondsSinceEpoch}',
                    isCancel: false,
                    tableName: kitchenAutoTable,
                    senderName: _kitchenSenderName(),
                    orderNo: orderNo,
                    lines: lines,
                    printerId: printerId,
                    printerName: printerName,
                    errorMessage: errorMessage,
                  ),
                );
              },
            );
            if (!kitchenOk && !enqueuedPerPrinterFail) {
              _enqueueFailedKitchenPrint(
                PendingKitchenPrintJob(
                  id: 'kitchen_pay_${DateTime.now().millisecondsSinceEpoch}',
                  isCancel: false,
                  tableName: kitchenAutoTable,
                  senderName: _kitchenSenderName(),
                  orderNo: orderNo,
                  lines: kitchenAutoLines,
                  errorMessage: 'In báo bếp sau TT thất bại',
                ),
              );
            }
          }
          if (warehouseAuto) {
            await _maybePrintWarehouseSlip(
              orderId,
              alreadyPrinted: alreadySentToWarehouse,
              orderJson: data,
            );
          }
        }());
      }
    } catch (e) {
      if (mounted) {
        if (paidOnServer) {
          // Lỗi ở bước sau (in / làm trống giỏ…) khi máy chủ ĐÃ thu tiền — trước đây vẫn báo «thất bại», thu ngân thu
          // lại lần nữa. Mã chống trùng còn giữ nên bấm thanh toán lại chỉ nhận lại đúng đơn đã thanh toán.
          NotificationOverlayManager().showWarning(
            title: 'Đã thanh toán',
            message: tr('Máy chủ đã ghi nhận thanh toán nhưng bước sau bị lỗi — mở Đơn hàng để kiểm tra / in lại, không thu tiền lần nữa.'),
          );
        } else {
          NotificationOverlayManager().showError(
            title: 'Lỗi',
            message: tr('Thanh toán thất bại. Kiểm tra đơn hàng trước khi thử lại.'),
          );
        }
      }
    } finally {
      _forceInvoicePrintOnce = false;
      if (mounted) setState(() => _checkingOut = false);
    }
    // «In bếp» chỉ theo đơn vừa TT; «In hóa đơn» / «In tem» / «Xuất HĐĐT» giữ cho các đơn sau.
    if (_tab.cart.isEmpty) _kitchenChipUserSet = false;
  }

  /// Quy đổi SL bán → ĐVT cơ bản (khớp server QtyInBase) để patch tồn lưới đúng.
  /// Biến thể unit-only: để nguyên — `applyPosSellStockLine` tự nhân `_conversion`.
  double _cartLineQtyInBase(_SellCartLine l) {
    if (l.variantId != null && l.variantId!.isNotEmpty) {
      return l.qty;
    }
    final unitId = l.unitId;
    if (unitId != null && unitId.isNotEmpty) {
      final u = l.product.units?.where((x) => x.id == unitId).firstOrNull;
      if (u != null) {
        final rate = u.conversionRate > 0 ? u.conversionRate : 1;
        return l.qty * rate;
      }
    }
    return l.qty;
  }

  List<PosSellStockLineDelta> _cartStockLinesFromCart() {
    final raw = <PosSellStockLineDelta>[];
    for (final l in _tab.cart) {
      if (l.product.productType == PosProductType.service &&
          !l.product.hasRecipe) {
        continue;
      }
      final baseQty = _cartLineQtyInBase(l);
      if (l.product.productType == PosProductType.combo) {
        if (l.product.comboTrackStock) {
          raw.add(
            PosSellStockLineDelta(
              productId: l.product.id,
              qty: baseQty,
            ),
          );
        }
        for (final cl in l.product.comboLines ?? const <PosComboLine>[]) {
          if (!comboLineDeductsStock(cl)) continue;
          raw.add(
            PosSellStockLineDelta(
              productId: cl.componentProductId,
              qty: cl.qty * baseQty,
            ),
          );
        }
        continue;
      }
      if (l.product.hasRecipe) {
        for (final cl in l.product.recipeLinesFor(l.variantId, l.unitId)) {
          raw.add(
            PosSellStockLineDelta(
              productId: cl.componentProductId,
              qty: cl.qty * baseQty,
            ),
          );
        }
        continue;
      }
      raw.add(
        PosSellStockLineDelta(
          productId: l.product.id,
          variantId: l.variantId,
          qty: baseQty,
        ),
      );
      for (final t in l.toppings) {
        raw.add(PosSellStockLineDelta(
          productId: t.id,
          qty: l.qty * t.safeQty,
        ));
      }
    }
    return mergeStockLineDeltas(raw);
  }

  void _syncCartStockFromPatch() {
    final lines = ScreenRefreshNotifier.posSellStockPatch.value;
    if (lines == null || lines.isEmpty || !mounted) return;
    setState(() {
      for (final line in _tab.cart) {
        line.product = applyPosSellStockLines(line.product, lines);
        line.unitViews = applyPosPriceListToViews(
          buildPosSellUnitViewsFromProduct(line.product),
          line.product,
          _currentPriceOverrides,
        );
      }
    });
  }

  double _warehouseSlipPendingQty(_SellCartLine line) =>
      (line.qty - line.warehouseSlipPrintedQty).clamp(0.0, double.infinity);

  bool _hasWarehouseSlipPending() =>
      _tab.cart.any((l) => _warehouseSlipPendingQty(l) > 0);

  int _warehouseSlipPendingLineCount() =>
      _tab.cart.where((l) => _warehouseSlipPendingQty(l) > 0).length;

  List<PosSaleOrderLine> _warehouseSlipPendingLinesFromCart() {
    final lines = <PosSaleOrderLine>[];
    for (final l in _tab.cart) {
      final pending = _warehouseSlipPendingQty(l);
      if (pending <= 0) continue;
      if (l.product.productType == PosProductType.combo) {
        lines.addAll(
          expandComboToWarehouseLines(
            combo: l.product,
            comboQty: pending,
            lineNote: l.lineNote,
          ),
        );
        continue;
      }
      if (l.product.hasRecipe) {
        lines.addAll(
          expandComboToWarehouseLines(
            combo: l.product.copyWith(comboLines: l.product.recipeLinesFor(l.variantId, l.unitId)),
            comboQty: pending,
            lineNote: l.lineNote,
          ),
        );
        continue;
      }
      lines.add(
        PosSaleOrderLine(
          productId: l.product.id,
          variantId: l.variantId,
          productName: l.product.name,
          unitName: l.unitLabel,
          qty: pending,
          unitPrice: l.unitPrice,
          lineNote: l.lineNote,
        ),
      );
    }
    return lines;
  }

  Map<String, double> _warehouseAlreadyPrintedMap() {
    final map = <String, double>{};
    for (final line in _tab.cart) {
      if (line.warehouseSlipPrintedQty <= 0) continue;
      final key = '${line.product.id}|${line.variantId ?? ''}';
      map[key] = (map[key] ?? 0) + line.warehouseSlipPrintedQty;
    }
    return map;
  }

  void _markWarehouseSlipPrintedLines(List<PosSaleOrderLine> printedLines) {
    for (final pl in printedLines) {
      for (final cartLine in _tab.cart) {
        if (cartLine.product.id != pl.productId) continue;
        if ((cartLine.variantId ?? '') != (pl.variantId ?? '')) continue;
        cartLine.warehouseSlipPrintedQty =
            (cartLine.warehouseSlipPrintedQty + pl.qty).clamp(0, cartLine.qty);
        break;
      }
    }
  }

  void _enqueueFailedWarehousePrints(
    WarehouseSlipPrintResult result,
    PosSaleOrder order,
  ) {
    final jobs = result.toPendingJobs(order: order, tabId: _tab.id);
    if (jobs.isEmpty) return;
    setState(() {
      for (final job in jobs) {
        _failedWarehousePrints.removeWhere((j) => j.id == job.id);
        _failedWarehousePrints.insert(0, job);
      }
      while (_failedWarehousePrints.length > PosPendingPrintStore.maxJobsPerKind) {
        _failedWarehousePrints.removeLast();
      }
    });
    unawaited(_persistPendingPrintQueue());
  }

  void _removeFailedWarehouseJob(PendingWarehousePrintJob job) {
    setState(() => _failedWarehousePrints.removeWhere((j) => j.id == job.id));
    unawaited(_persistPendingPrintQueue());
  }

  void _clearFailedWarehouseJobsForTab(int tabId) {
    setState(
      () => _failedWarehousePrints.removeWhere((j) => j.tabId == tabId),
    );
    unawaited(_persistPendingPrintQueue());
  }

  void _applyWarehousePrintResult({
    required WarehouseSlipPrintResult result,
    required PosSaleOrder order,
    required int lineCount,
    required String successTitle,
  }) {
    if (result.anySuccess) {
      setState(() => _markWarehouseSlipPrintedLines(result.printedLines));
    }
    if (result.hasFailures) {
      _enqueueFailedWarehousePrints(result, order);
    }
    if (result.anySuccess && !result.hasFailures) {
      // Success silent — không toast "Đã gửi kho" chồng lên màn bán hàng.
      debugPrint('Warehouse print OK: $successTitle');
      return;
    } else if (result.anySuccess && result.hasFailures) {
      NotificationOverlayManager().showWarning(
        title: 'In kho một phần',
        message: result.summaryMessage(lineCount: lineCount),
      );
    } else if (result.noPrinterLines.isNotEmpty && result.failCount == 0) {
      NotificationOverlayManager().showWarning(
        title: 'Không in được phiếu xuất kho',
        message: result.summaryMessage(lineCount: lineCount),
      );
    } else if (result.failCount > 0) {
      NotificationOverlayManager().showError(
        title: 'In kho thất bại',
        message: result.summaryMessage(lineCount: lineCount),
      );
    } else {
      NotificationOverlayManager().showWarning(
        title: 'Không in được phiếu xuất kho',
        message: tr('Kiểm tra máy in, Print Agent hoặc gán SP → máy in kho'),
      );
    }
  }

  String? get _warehouseBranchName =>
      _storeSettings.storeName.isNotEmpty ? _storeSettings.storeName : null;

  String? get _warehouseStoreAddress =>
      _storeSettings.address.isNotEmpty ? _storeSettings.address : null;

  String? get _warehouseStorePhone =>
      _storeSettings.phone.isNotEmpty ? _storeSettings.phone : null;

  void _enqueueFailedSalePrint(PosSaleOrder order, {String? errorMessage, String? sourceJobId}) {
    if (order.id.isEmpty) return;
    if (!mounted) {
      unawaited(PosPendingPrintSink.instance.addSale(
        PendingSalePrintJob(order: order, errorMessage: errorMessage, sourceJobId: sourceJobId),
        storeId: _storeId,
      ));
      return;
    }
    // Cùng đơn đã có phiếu treo với lệnh gốc → giữ lệnh gốc (lần lỗi sau không có mã lệnh không làm mất nó).
    final keepJob = sourceJobId ??
        _failedSalePrints.where((j) => j.id == order.id).map((j) => j.sourceJobId).firstOrNull;
    final job = PendingSalePrintJob(order: order, errorMessage: errorMessage, sourceJobId: keepJob);
    setState(() {
      _failedSalePrints.removeWhere((j) => j.id == job.id);
      _failedSalePrints.insert(0, job);
      while (_failedSalePrints.length > PosPendingPrintStore.maxJobsPerKind) {
        _failedSalePrints.removeLast();
      }
    });
    unawaited(_persistPendingPrintQueue());
  }

  void _removeFailedSalePrint(PendingSalePrintJob job, {bool cancelServerJob = true}) {
    // Bỏ phiếu hóa đơn treo → hủy luôn lệnh cũ trên máy chủ (Agent sống lại không in muộn).
    final src = job.sourceJobId;
    if (cancelServerJob && src != null && src.isNotEmpty && !_requeuedPrintJobIds.remove(src)) {
      unawaited(_api.cancelPosPrintJob(src).then((_) {
        if (mounted) _startStorePrintPollOnce();
      }));
    }
    setState(() => _failedSalePrints.removeWhere((j) => j.id == job.id));
    unawaited(_persistPendingPrintQueue());
  }

  void _enqueueFailedKitchenPrint(PendingKitchenPrintJob job) {
    // Lệnh treo báo về sau khi đã rời màn bán → ghi thẳng kho phiếu treo (màn mới / lần mở sau đọc lên).
    if (!mounted) {
      unawaited(PosPendingPrintSink.instance.addKitchen(job, storeId: _storeId));
      return;
    }
    setState(() {
      _failedKitchenPrints.removeWhere((j) => j.id == job.id);
      _failedKitchenPrints.insert(0, job);
      while (_failedKitchenPrints.length > PosPendingPrintStore.maxJobsPerKind) {
        _failedKitchenPrints.removeLast();
      }
    });
    unawaited(_persistPendingPrintQueue());
  }

  void _removeFailedKitchenPrint(PendingKitchenPrintJob job) {
    _cancelServerHangJob(job);
    setState(() => _failedKitchenPrints.removeWhere((j) => j.id == job.id));
    unawaited(_persistPendingPrintQueue());
  }

  /// Phiếu treo sinh từ lệnh cloud (id `kitchen_hang_<jobId>`…):
  /// gỡ khỏi máy này thì hủy luôn lệnh cũ trên server — tránh Agent in muộn ra phiếu trùng
  /// và để số «In treo» của cửa hàng giảm theo. Lệnh đã in xong / đang in: server tự từ chối.
  void _cancelServerHangJob(PendingKitchenPrintJob job) {
    final jobId = _pendingKitchenSourceJobId(job.id);
    if (jobId == null) return;
    // Vừa «In lại» = xếp lại đúng lệnh này → không hủy (bảng phiếu chờ gọi «bỏ» sau khi in lại thành công).
    if (_requeuedPrintJobIds.remove(jobId)) return;
    unawaited(_api.cancelPosPrintJob(jobId).then((_) {
      if (mounted) _startStorePrintPollOnce();
    }));
  }

  void _enqueueFailedCupPrint(PendingCupLabelPrintJob job) {
    if (!mounted) {
      unawaited(PosPendingPrintSink.instance.addCup(job, storeId: _storeId));
      return;
    }
    setState(() {
      _failedCupPrints.removeWhere((j) => j.id == job.id);
      _failedCupPrints.insert(0, job);
      while (_failedCupPrints.length > PosPendingPrintStore.maxJobsPerKind) {
        _failedCupPrints.removeLast();
      }
    });
    unawaited(_persistPendingPrintQueue());
  }

  void _removeFailedCupPrint(PendingCupLabelPrintJob job, {bool cancelServerJob = true}) {
    // Bỏ tem treo → hủy lệnh cũ trên máy chủ (Agent sống lại không in tem muộn). Vừa «In lại» = giữ lệnh.
    final src = job.sourceJobId;
    if (cancelServerJob && src != null && src.isNotEmpty && !_requeuedPrintJobIds.remove(src)) {
      unawaited(_api.cancelPosPrintJob(src).then((_) {
        if (mounted) _startStorePrintPollOnce();
      }));
    }
    setState(() => _failedCupPrints.removeWhere((j) => j.id == job.id));
    unawaited(_persistPendingPrintQueue());
  }

  /// Đã đọc hàng chờ in từ máy chưa. Màn bán hàng bị đóng / dựng lại trong lúc khởi động mà ghi trước khi đọc
  /// thì danh sách rỗng đè mất phiếu treo: hàng chờ từng về 0 sau khi mở lại app.
  bool _pendingPrintQueueLoaded = false;

  /// Màn bán đang mở nhận phiếu treo báo về từ lệnh gửi lúc màn trước (đã đóng) còn mở.
  late final PosPendingPrintListener _pendingPrintSinkListener = PosPendingPrintListener(
    storeId: () => _storeId,
    onKitchen: _enqueueFailedKitchenPrint,
    onCup: _enqueueFailedCupPrint,
    onSale: (j) => _enqueueFailedSalePrint(j.order,
        errorMessage: j.errorMessage, sourceJobId: j.sourceJobId),
    onRemoveKitchen: (id) {
      if (!mounted || !_failedKitchenPrints.any((j) => j.id == id)) return;
      setState(() => _failedKitchenPrints.removeWhere((j) => j.id == id));
      unawaited(_persistPendingPrintQueue());
    },
  );

  Future<void> _loadPendingPrintQueueFromDisk() async {
    // Gắn trước khi đọc: phiếu treo báo về trong lúc đọc vào thẳng bộ nhớ; đợi các lần ghi đĩa dở dang xong.
    PosPendingPrintSink.instance.attach(_pendingPrintSinkListener);
    await PosPendingPrintSink.instance.flush();
    if (!mounted) return;
    final snap = await PosPendingPrintStore.load(storeId: _storeId);
    if (!mounted) return;
    // Giữ phiếu vừa phát sinh trong lúc đang đọc, cộng thêm phiếu đã lưu (không xóa, không trùng).
    void merge<T>(List<T> live, List<T> saved, Object? Function(T) idOf) {
      final have = live.map(idOf).toSet();
      live.addAll(saved.where((j) => !have.contains(idOf(j))));
    }

    setState(() {
      _pendingPrintQueueLoaded = true;
      merge(_failedWarehousePrints, snap.warehouse, (j) => j.id);
      merge(_failedSalePrints, snap.sales, (j) => j.id);
      merge(_failedKitchenPrints, snap.kitchen, (j) => j.id);
      merge(_failedCupPrints, snap.cups, (j) => j.id);
    });
    // Có phiếu phát sinh trước khi đọc xong: lần ghi lúc đó đã bị bỏ qua nên ghi lại.
    unawaited(_persistPendingPrintQueue());
  }

  Future<void> _persistPendingPrintQueue() async {
    // Màn đã đóng: bản trong bộ nhớ đã cũ — ghi đè sẽ xóa phiếu treo màn mới / PosPendingPrintSink vừa ghi.
    if (!_pendingPrintQueueLoaded || !mounted) return;
    await PosPendingPrintStore.save(PosPendingPrintSnapshot(
      warehouse: List.unmodifiable(_failedWarehousePrints),
      sales: List.unmodifiable(_failedSalePrints),
      kitchen: List.unmodifiable([
        ..._failedKitchenPrints,
        for (final j in _inflightKitchenPrints)
          if (!_failedKitchenPrints.any((f) => f.id == j.id)) j,
      ]),
      cups: List.unmodifiable(_failedCupPrints),
    ), storeId: _storeId);
  }

  /// «In lại» chỉ xếp lại lệnh lên máy chủ: bảng phiếu chờ có thể đã đóng (hết phiếu) nên báo thêm một dòng.
  void _notifyPendingRetrySent() {
    NotificationOverlayManager().showInfo(
      title: 'Đã gửi lại lệnh in',
      message: tr(kPendingRetrySentMessage),
      relatedEntityType: kPosPrintNotifyKind,
    );
  }

  /// Lệnh trên máy chủ vừa được xếp lại bằng «In lại» — gỡ phiếu khỏi hàng chờ không được hủy các lệnh này.
  final Set<String> _requeuedPrintJobIds = {};

  /// Lệnh xếp lại / in lại vẫn treo → đưa đúng phiếu bếp đó trở lại hàng chờ (thay phiếu cũ, không sinh phiếu mới).
  PosPrintHangCallback _kitchenRetryHang(PendingKitchenPrintJob job) => ({
        required String jobId,
        required String documentType,
        required String printerId,
        required String printerName,
        String? referenceNo,
      }) {
        // Phiếu treo phải mang mã lệnh ĐANG treo (giống _saleRetryHang giữ sourceJobId): «In lại» có thể hủy
        // lệnh cũ J1 rồi tạo J2 — giữ id kitchen_hang_J1 thì vòng kiểm thấy J1 đã hủy gỡ mất phiếu; phiếu
        // kitchen_fail_* thì «Bỏ» không hủy được J2.
        final newId = _kitchenHangIdFor(job, jobId);
        if (newId != job.id) {
          unawaited(PosPendingPrintSink.instance.removeKitchen(job.id, storeId: _storeId));
        }
        _enqueueFailedKitchenPrint(job.copyWith(
          id: newId,
          errorMessage: 'Vẫn chưa in sau khi in lại ($printerName)',
          attemptCount: job.attemptCount + 1,
          printerId: printerId,
          printerName: printerName,
        ));
      };

  /// Id phiếu treo theo lệnh [jobId] — giữ tiền tố cũ (kitchen_hang_ / kcancel_hang_ / kitchen_pay_hang_).
  String _kitchenHangIdFor(PendingKitchenPrintJob job, String jobId) {
    final j = jobId.trim();
    if (j.length < 32) return job.id;
    if (_pendingKitchenSourceJobId(job.id) == j) return job.id;
    const prefixes = ['kitchen_hang_', 'kcancel_hang_', 'kitchen_pay_hang_'];
    final prefix = prefixes.where(job.id.startsWith).firstOrNull ??
        (job.isCancel ? 'kcancel_hang_' : 'kitchen_hang_');
    return '$prefix$j';
  }

  /// Tem ly gửi Agent rồi treo → vào «Phiếu chưa in» (bàn / HĐ lấy lúc gửi), nhớ lệnh để in lại / hủy đúng lệnh.
  CupLabelCloudHangCallback _cupCloudHang({String? tableLabel, String? orderNo, String? message}) =>
      (tickets, {required jobId, required printerName}) {
        // Màn đã đóng vẫn ghi phiếu (PosPendingPrintSink) — trước đây mất tem treo.
        if (tickets.isEmpty) return;
        _enqueueFailedCupPrint(PendingCupLabelPrintJob(
          id: 'cup_hang_$jobId',
          tickets: tickets,
          tableLabel: tableLabel,
          orderNo: orderNo,
          sourceJobId: jobId,
          errorMessage: '${message ?? 'Chưa in sau 90s'} ($printerName)',
        ));
      };

  /// Hóa đơn in lại vẫn treo → đưa lại hàng chờ, nhớ lệnh đang treo.
  PosPrintHangCallback _saleRetryHang(PendingSalePrintJob job) => ({
        required String jobId,
        required String documentType,
        required String printerId,
        required String printerName,
        String? referenceNo,
      }) {
        _enqueueFailedSalePrint(job.order,
            errorMessage: 'Vẫn chưa in sau khi in lại ($printerName)', sourceJobId: jobId);
      };

  /// Id job in gốc nằm trong id phiếu treo (`kitchen_hang_<jobId>`…).
  /// Hỏi server khi thu ngân bấm In lại — Agent chậm vẫn có thể đã in xong.
  String? _pendingKitchenSourceJobId(String id) {
    const prefixes = [
      'kitchen_hang_',
      'kcancel_hang_',
      'kitchen_pay_hang_',
    ];
    for (final p in prefixes) {
      if (!id.startsWith(p)) continue;
      final jobId = id.substring(p.length);
      return jobId.length >= 32 ? jobId : null;
    }
    return null;
  }

  /// Máy chủ từ chối In lại vì máy in đang in đúng lệnh đó → báo thu ngân đợi.
  bool _printJobBusy(String? error) {
    final e = (error ?? '').toLowerCase();
    if (!e.contains('đang in')) return false;
    NotificationOverlayManager().showWarning(
      title: 'Máy in đang in phiếu này',
      message: tr(error ?? 'Đợi khoảng 1 phút rồi mới in lại'),
      relatedEntityType: kPosPrintNotifyKind,
    );
    return true;
  }

  /// Lệnh in trên máy chủ đã ra giấy (Completed).
  /// Máy cửa hàng [p] có cổng in ngay trên thiết bị này (đã cài ở Máy in nội bộ) — in thẳng được.
  Future<bool> _printsOnThisDevice(PosStorePrinter p) async {
    if (kIsWeb) return false;
    final local = await PosLocalPrintersStore.instance.resolveForStorePrinter(p, exactPort: true);
    return local != null && PosLocalPrintersStore.profileAllowsDirectLocal(local);
  }

  Future<bool> _serverJobPrinted(String jobId) async {
    try {
      final res = await _api.getPosPrintJob(jobId);
      return res['isSuccess'] == true && res['data'] is Map && (res['data'] as Map)['status']?.toString() == 'Completed';
    } catch (_) {
      return false;
    }
  }

  /// Server đã in xong / đã hủy phiếu này → gỡ khỏi hàng chờ, không in lại.
  /// Lệnh gốc bị hủy / lỗi khi máy in ĐANG in → có thể đã ra giấy: hỏi thu ngân trước khi in lại.
  /// null = không cần hỏi; true = in lại; false = đã có phiếu (gỡ khỏi hàng chờ).
  /// [localError]: lý do phiếu treo — in thẳng trên máy này đứt giữa chừng (không có lệnh máy chủ) cũng hỏi.
  Future<bool?> _confirmReprintIfMaybePrinted(String? jobId, String label, {String? localError}) async {
    if (localError != PosPrintOrchestrator.maybePrintedMessage) {
      if (jobId == null || jobId.isEmpty) return null;
      try {
        final res = await _api.getPosPrintJob(jobId);
        if (res['isSuccess'] != true || res['data'] is! Map) return null;
        final data = res['data'] as Map;
        final status = data['status']?.toString() ?? '';
        if (status != 'Cancelled' && status != 'Failed') return null;
        if (!PosPrintOrchestrator.isMaybePrintedCode(data['errorCode']?.toString())) return null;
      } catch (_) {
        return null;
      }
    }
    if (!mounted) return false;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Phiếu có thể đã in')),
        content: Text(tr(
            '$label: máy in mất liên lạc khi đang in phiếu này — có thể giấy đã ra. '
            'Kiểm tra máy in / hỏi bếp trước. In lại khi chắc chắn chưa có phiếu (tránh làm món 2 lần).')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Đã có phiếu — bỏ khỏi hàng chờ')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Chưa có — in lại')),
          ),
        ],
      ),
    );
  }

  Future<bool> _kitchenPendingSettledOnServer(PendingKitchenPrintJob job) async {
    final jobId = _pendingKitchenSourceJobId(job.id);
    if (jobId == null) return false;
    try {
      final res = await _api.getPosPrintJob(jobId);
      if (res['isSuccess'] != true || res['data'] is! Map) return false;
      final data = res['data'] as Map;
      final status = data['status']?.toString() ?? '';
      if (status != 'Completed' && status != 'Cancelled') return false;
      // Hủy vì Agent treo / hết hạn hàng đợi = chưa ra giấy → vẫn phải in lại.
      final code = (data['errorCode']?.toString() ?? '').toUpperCase();
      if (status == 'Cancelled' &&
          (code == 'STUCK_NO_REQUEUE' ||
              code == 'STUCK_CLAIMED' ||
              code == 'STUCK_PRINTING' ||
              code == 'STALE_QUEUED' ||
              code == 'MAX_ATTEMPTS')) {
        return false;
      }
      debugPrint('Kitchen pending: bỏ ${job.id} — server báo $status');
      return true;
    } catch (_) {
      // Mất mạng: giữ phiếu treo, lần sau hỏi lại.
      return false;
    }
  }

  int get _pendingPrintCount =>
      _failedWarehousePrints.length +
      _failedSalePrints.length +
      _failedKitchenPrints.length +
      _failedCupPrints.length;

  /// Lệnh in lỗi / treo của CẢ CỬA HÀNG (mọi máy gửi) — hiện trên nút «In treo» để thu ngân biết
  /// cả khi phiếu bếp gửi từ điện thoại phục vụ không in được.
  int _storePrintProblems = 0;
  Timer? _storePrintPollTimer;

  /// Chặn chồng lượt: mạng chậm thì 1 lượt (queue + hỏi từng phiếu) có thể dài hơn 30 giây.
  bool _storePrintTickBusy = false;

  Future<void> _storePrintTick() async {
    if (_storePrintTickBusy) return;
    _storePrintTickBusy = true;
    try {
      final res = await _api.getPosPrintQueue(summaryOnly: true);
      if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
      final n = ((res['data'] as Map)['problemCount'] as num?)?.toInt() ?? 0;
      if (n != _storePrintProblems) setState(() => _storePrintProblems = n);
      await _dropSettledKitchenPending();
    } catch (_) {
      // Mất mạng: lượt sau hỏi lại.
    } finally {
      _storePrintTickBusy = false;
    }
  }

  /// Lần hỏi máy chủ gần nhất cho từng phiếu bếp treo — lệnh Failed nằm cả ngày, trước đây
  /// cứ 30 giây lại GET từng lệnh (tới 40 phiếu → 80 request/phút).
  final Map<String, DateTime> _kitchenSettledCheckedAt = {};

  void _startStorePrintPoll() {
    unawaited(_storePrintTick());
    _storePrintPollTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_pollsActive) return;
      unawaited(_storePrintTick());
      // Không cần máy chủ: máy in LAN trên chính thiết bị này sống lại thì tự in phiếu treo của nó.
      unawaited(_autoRetryLocalKitchenPending());
    });
  }

  /// Phiếu bếp treo mà lệnh gốc đã in xong (Agent chậm / máy khác In lại) → gỡ, không hủy lệnh.
  Future<void> _dropSettledKitchenPending() async {
    final jobs = _failedKitchenPrints
        .where((j) => _pendingKitchenSourceJobId(j.id) != null)
        .toList();
    _kitchenSettledCheckedAt
        .removeWhere((id, _) => !jobs.any((j) => j.id == id));
    if (jobs.isEmpty) return;
    final done = <String>{};
    final now = DateTime.now();
    for (final j in jobs) {
      final last = _kitchenSettledCheckedAt[j.id];
      // Mới treo: hỏi ngay; sau đó tối đa 2 phút / lần mỗi phiếu.
      if (last != null && now.difference(last) < const Duration(minutes: 2)) {
        continue;
      }
      _kitchenSettledCheckedAt[j.id] = now;
      if (await _kitchenPendingSettledOnServer(j)) done.add(j.id);
      if (!mounted) return;
    }
    if (done.isEmpty || !mounted) return;
    setState(() => _failedKitchenPrints.removeWhere((j) => done.contains(j.id)));
    unawaited(_persistPendingPrintQueue());
  }

  bool _autoRetryingLocalKitchen = false;

  /// Phiếu bếp treo vì không kết nối được máy in LAN khai trên CHÍNH thiết bị này (không có lệnh cloud):
  /// dò cổng mỗi 30 s, máy in bật lại thì tự in lại — trước đây phải mở «In treo» bấm từng phiếu.
  /// Bỏ phiếu cũ hơn 30 phút (bếp có thể đã làm theo lời gọi — in muộn dễ làm trùng món) và lúc bảng
  /// phiếu chờ đang mở (thu ngân đang tự xử lý).
  Future<void> _autoRetryLocalKitchenPending() async {
    if (kIsWeb || _autoRetryingLocalKitchen || _openingPendingPrintQueue || !mounted) return;
    final now = DateTime.now();
    final jobs = _failedKitchenPrints
        .where((j) =>
            _pendingKitchenSourceJobId(j.id) == null &&
            (j.printerId ?? '').trim().isNotEmpty &&
            PosPrintOrchestrator.isLocalUnreachableReason(j.errorMessage) &&
            now.difference(j.sentAt) < const Duration(minutes: 30))
        .toList();
    if (jobs.isEmpty) return;
    _autoRetryingLocalKitchen = true;
    try {
      final byPrinter = <String, List<PendingKitchenPrintJob>>{};
      for (final j in jobs.reversed) {
        byPrinter.putIfAbsent(j.printerId!.trim().toLowerCase(), () => []).add(j);
      }
      for (final entry in byPrinter.entries) {
        final printer = PosPrintOrchestrator.instance.printerByIdExact(entry.key);
        if (printer == null) continue;
        final local = await PosLocalPrintersStore.instance.resolveForStorePrinter(printer, exactPort: true);
        if (local == null ||
            !PosLocalPrintersStore.profileAllowsDirectLocal(local) ||
            local.connectionType != PosThermalConnectionType.lan) {
          continue;
        }
        final up = await PosPrinterReadiness.probePort(
          connectionType: PosThermalConnectionType.lan,
          lanHost: local.lanHost,
          lanPort: local.lanPort,
          usbList: const [],
        );
        if (!up || !mounted) continue;
        var done = 0;
        for (final job in entry.value) {
          if (!mounted || _openingPendingPrintQueue) return;
          if (!_failedKitchenPrints.any((j) => j.id == job.id)) continue;
          final ok = await PosPrintTemplateRuntime.withKitchenReprintTag(
            'IN LẠI',
            () => printKitchenCompactSlip(
              tableName: job.tableName,
              isCancel: job.isCancel,
              lines: job.lines,
              senderName: job.senderName,
              orderNo: job.orderNo,
              sentAt: job.sentAt,
              skipDedup: true,
              showFeedback: false,
              overridePrinter: printer,
            ),
          );
          if (!ok || !mounted) break;
          done++;
          setState(() => _failedKitchenPrints.removeWhere((j) => j.id == job.id));
          unawaited(_persistPendingPrintQueue());
        }
        if (done > 0) {
          NotificationOverlayManager().showSuccess(
            title: 'Đã tự in lại phiếu bếp',
            message: tr('${printer.name} kết nối lại — đã in $done phiếu treo'),
          );
        }
      }
    } catch (e) {
      debugPrint('Auto retry local kitchen: $e');
    } finally {
      _autoRetryingLocalKitchen = false;
    }
  }

  Future<void> _startStorePrintPollOnce() async {
    final res = await _api.getPosPrintQueue(summaryOnly: true);
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
    setState(() => _storePrintProblems = ((res['data'] as Map)['problemCount'] as num?)?.toInt() ?? 0);
  }

  /// Số hiện trên nút: phiếu treo của máy này hoặc lệnh lỗi của cả cửa hàng (lấy số lớn hơn).
  int get _printBadgeCount =>
      _pendingPrintCount > _storePrintProblems ? _pendingPrintCount : _storePrintProblems;

  Future<void> _openPendingPrintQueue() async {
    if (_openingPendingPrintQueue) return;
    if (_pendingPrintCount == 0) {
      // Máy này không có phiếu treo → mở hàng đợi in toàn cửa hàng (lệnh từ máy khác, in lại / chuyển máy).
      await PosPrintQueueScreen.open(context);
      if (mounted) _startStorePrintPollOnce();
      return;
    }
    _openingPendingPrintQueue = true;
    // Mở sheet ngay — không chờ refresh máy (tránh bấm nhiều lần mới thấy danh sách).
    unawaited(PosPrintOrchestrator.instance.refreshConfig(force: true));
    if (!mounted) {
      _openingPendingPrintQueue = false;
      return;
    }
    final printers = List<PosStorePrinter>.from(
      PosPrintOrchestrator.instance.printers,
    );
    try {
    await showPendingWarehousePrintSheet(
      context: context,
      jobs: List.unmodifiable(_failedWarehousePrints),
      saleJobs: List.unmodifiable(_failedSalePrints),
      kitchenJobs: List.unmodifiable(_failedKitchenPrints),
      cupJobs: List.unmodifiable(_failedCupPrints),
      printers: printers,
      onDismiss: _removeFailedWarehouseJob,
      onDismissSale: _removeFailedSalePrint,
      onDismissKitchen: _removeFailedKitchenPrint,
      onDismissCup: _removeFailedCupPrint,
      storeProblemCount: _storePrintProblems,
      onOpenStoreQueue: () async {
        await PosPrintQueueScreen.open(context);
        if (mounted) _startStorePrintPollOnce();
      },
      onDismissAll: () {
        for (final j in _failedKitchenPrints) {
          _cancelServerHangJob(j);
        }
        setState(() {
          _failedWarehousePrints.clear();
          _failedSalePrints.clear();
          _failedKitchenPrints.clear();
          _failedCupPrints.clear();
        });
        unawaited(_persistPendingPrintQueue());
      },
      onRetrySale: (job, {overridePrinterId, overridePrinter}) async {
        const printed = PendingPrintRetryResult.printed;
        const failed = PendingPrintRetryResult.failed;
        final pickId = overridePrinterId ?? overridePrinter?.id;
        final src = job.sourceJobId;
        if (src != null && src.isNotEmpty) {
          // Lệnh gốc đã ra giấy (Agent chậm) → chỉ gỡ khỏi hàng chờ, không in lần hai.
          if ((pickId ?? '').isEmpty && await _serverJobPrinted(src)) {
            if (!mounted) return printed;
            _removeFailedSalePrint(job, cancelServerJob: false);
            NotificationOverlayManager().showInfo(
              title: 'Hóa đơn đã in rồi',
              message: tr('${job.orderLabel}: máy in đã in — bỏ khỏi hàng chờ'),
              relatedEntityType: kPosPrintNotifyKind,
            );
            return printed;
          }
          final maybeAsk = await _confirmReprintIfMaybePrinted(src, job.orderLabel);
          if (maybeAsk == false) {
            if (mounted) _removeFailedSalePrint(job, cancelServerJob: false);
            return printed;
          }
          // Chọn máy cắm trên thiết bị này: hủy lệnh cloud cũ rồi in thẳng (xếp lại không ai nhận lại treo).
          if (overridePrinter != null && await _printsOnThisDevice(overridePrinter)) {
            await _api.cancelPosPrintJob(src);
          } else {
            // Xếp lại đúng lệnh cũ (đổi máy nếu chọn) — không tạo lệnh mới → không in trùng, hàng đợi không thêm lệnh.
            final r = await PosPrintOrchestrator.instance.requeueServerJob(
              jobId: src,
              documentType: PosCloudDocumentTypes.saleInvoice,
              printerId: pickId,
              referenceNo: job.order.orderNo,
              onHang: _saleRetryHang(job),
            );
            if (r.ok) {
              _requeuedPrintJobIds.add(src);
              if (mounted) _startStorePrintPollOnce();
              // Mới xếp lại lệnh cho Agent — chưa biết đã ra giấy: báo «đã gửi», treo tiếp thì quay lại hàng chờ.
              _notifyPendingRetrySent();
              return PendingPrintRetryResult.sent;
            }
            // Máy in đang in đúng lệnh này → chờ, KHÔNG hủy + gửi lệnh mới (ra 2 hóa đơn).
            if (_printJobBusy(r.error)) return failed;
            // Không xếp lại được (lệnh đã dọn…): hủy lệnh cũ cho chắc rồi in lệnh mới.
            await _api.cancelPosPrintJob(src);
          }
        } else if (await _confirmReprintIfMaybePrinted(null, job.orderLabel,
                localError: job.errorMessage) ==
            false) {
          // In thẳng trên máy này đứt giữa chừng: thu ngân xác nhận đã có hóa đơn → chỉ gỡ khỏi hàng chờ.
          if (mounted) _removeFailedSalePrint(job, cancelServerJob: false);
          return printed;
        }
        if (!mounted) return failed;
        final ok = await printPosSaleOrder(
          context: context,
          order: job.order,
          branchName: _warehouseBranchName,
          storeAddress: _warehouseStoreAddress,
          storePhone: _warehouseStorePhone,
          mergeSameItems: _printSettings.mergeSameItems,
          copies: _printSettings.copies,
          templateId: _printSettings.templateId,
          vietQrImageUrl: _buildVietQrImageUrlForOrder(job.order),
          skipDedup: true,
          preferDevicePrintOnly:
              overridePrinter == null && (overridePrinterId ?? '').isEmpty,
          showFeedback: true,
          openCashDrawer: false,
          overridePrinterId: overridePrinterId,
          overridePrinter: overridePrinter,
          // Hóa đơn chưa từng ra giấy (in sau thanh toán lỗi) → không ghi «IN LẠI».
          firstCopy: job.order.printCount == 0,
          // Lệnh in lại treo → phiếu quay lại hàng chờ (trước đây đã gỡ khỏi hàng chờ là mất luôn).
          onCloudHang: _saleRetryHang(job),
        );
        return ok ? printed : failed;
      },
      onRetryKitchen: (job, {overridePrinterId, overridePrinter}) async {
        const printed = PendingPrintRetryResult.printed;
        const failed = PendingPrintRetryResult.failed;
        final userPicked = overridePrinter != null ||
            (overridePrinterId ?? '').trim().isNotEmpty;
        // Phiếu treo dựng sau 60s, Agent chậm vẫn in sau đó. Bấm in lại 4–5
        // phiếu treo kiểu này là bếp nhận cả chồng phiếu trùng — hỏi server
        // trước, đã ra giấy thì chỉ gỡ khỏi hàng chờ.
        if (!userPicked && await _kitchenPendingSettledOnServer(job)) {
          if (!mounted) return printed;
          _removeFailedKitchenPrint(job);
          NotificationOverlayManager().showInfo(
            title: 'Phiếu đã in rồi',
            message: tr(
              '${job.tableName}: máy in đã in phiếu này — bỏ khỏi hàng chờ',
            ),
            relatedEntityType: kPosPrintNotifyKind,
          );
          return printed;
        }
        final maybeAsk = await _confirmReprintIfMaybePrinted(
            _pendingKitchenSourceJobId(job.id), job.tableName,
            localError: job.errorMessage);
        if (maybeAsk == false) {
          if (mounted) _removeFailedKitchenPrint(job);
          return printed;
        }
        // In lại cùng máy treo: vẫn ép override để không fan-out lại về máy lỗi
        // rồi dồn default. User chọn máy khác: ép máy đó (không cần gán SP).
        final pickId = userPicked
            ? (overridePrinterId ?? overridePrinter?.id)
            : (job.printerId ?? '').trim().isNotEmpty
                ? job.printerId
                : null;
        // Máy của phiếu (in lại cùng máy) hoặc máy vừa chọn.
        final target = overridePrinter ??
            ((pickId ?? '').isEmpty ? null : PosPrintOrchestrator.instance.printerByIdExact(pickId!));
        final src = _pendingKitchenSourceJobId(job.id);
        // Máy có cổng ngay trên thiết bị này (LAN / USB khai ở «Máy in nội bộ»): in thẳng tại máy, in được mới
        // hủy lệnh cloud cũ. Trước đây «In lại» cùng máy vẫn xếp lại lệnh lên máy chủ — máy nội bộ không chia sẻ
        // thì không Agent nào nhận (hủy STALE_QUEUED sau 5 phút) mà vẫn báo «In lại phiếu bếp thành công».
        // Lệnh cloud cũ bị hủy SAU khi in được (bảng phiếu chờ gỡ phiếu → _cancelServerHangJob): in lỗi thì
        // phiếu giữ nguyên lệnh gốc (lệnh bị hủy tay = «đã xử lý» với vòng dọn phiếu treo → phiếu chưa in bị gỡ).
        final onThisDevice = target != null && await _printsOnThisDevice(target);
        if (src != null && !onThisDevice) {
          // Phiếu treo có lệnh gốc: xếp lại đúng lệnh đó (đổi máy nếu chọn). Trước đây gửi lệnh MỚI trong khi lệnh
          // cũ vẫn chờ → hàng đợi thêm 1 lệnh treo, Agent sống lại in cả 2 → bếp làm trùng món.
          final r = await PosPrintOrchestrator.instance.requeueServerJob(
            jobId: src,
            documentType: job.isCancel ? PosCloudDocumentTypes.kitchenVoid : PosCloudDocumentTypes.kitchenSlip,
            printerId: userPicked ? pickId : null,
            referenceNo: job.orderNo,
            onHang: _kitchenRetryHang(job),
          );
          if (r.ok) {
            _requeuedPrintJobIds.add(src);
            if (mounted) _startStorePrintPollOnce();
            // Chỉ mới xếp lại lệnh cho Agent — không báo «thành công»; treo tiếp thì phiếu quay lại hàng chờ.
            _notifyPendingRetrySent();
            return PendingPrintRetryResult.sent;
          }
          // Máy in đang in đúng phiếu này → chờ, không gửi thêm phiếu (bếp làm trùng món).
          if (_printJobBusy(r.error)) return failed;
          await _api.cancelPosPrintJob(src);
        }
        // Phiếu in lại từ hàng chờ ghi dấu «IN LẠI»; chọn máy khác thì «CHUYỂN MÁY» — bếp biết có thể trùng phiếu.
        final moved = userPicked &&
            (pickId ?? '').trim().toLowerCase() != (job.printerId ?? '').trim().toLowerCase();
        final ok = await PosPrintTemplateRuntime.withKitchenReprintTag(
            moved ? 'CHUYỂN MÁY' : 'IN LẠI', () => printKitchenCompactSlip(
          tableName: job.tableName,
          isCancel: job.isCancel,
          lines: job.lines,
          senderName: job.senderName,
          orderNo: job.orderNo,
          sentAt: job.sentAt,
          skipDedup: true,
          overridePrinterId: pickId,
          overridePrinter: onThisDevice ? target : overridePrinter,
          // Lệnh mới vẫn treo → phiếu quay lại hàng chờ (cùng id), không mất phiếu.
          onCloudHang: ({
            required String jobId,
            required String printerId,
            required String printerName,
            required List<KitchenTicketLine> lines,
            String? referenceNo,
          }) =>
              _kitchenRetryHang(job)(
                jobId: jobId,
                documentType: PosCloudDocumentTypes.kitchenSlip,
                printerId: printerId,
                printerName: printerName,
                referenceNo: referenceNo,
              ),
        ));
        if (!ok && onThisDevice) {
          // Vẫn không kết nối được máy in trên thiết bị này → ghi đúng lý do lên phiếu treo.
          final why = PosPrintOrchestrator.instance.localFailReason(target.id);
          if (why != null && mounted) {
            _enqueueFailedKitchenPrint(job.copyWith(
              errorMessage: why,
              attemptCount: job.attemptCount + 1,
            ));
          }
        }
        return ok ? printed : failed;
      },
      onRetryCup: (job) async {
        final src = job.sourceJobId;
        final retryHang = _cupCloudHang(
          tableLabel: job.tableLabel,
          orderNo: job.orderNo,
          message: 'Vẫn chưa in sau khi in lại',
        );
        if (src != null && src.isNotEmpty) {
          // Lệnh gốc đã ra tem (Agent chậm) → chỉ gỡ khỏi hàng chờ, không in lần hai.
          if (await _serverJobPrinted(src)) {
            if (!mounted) return true;
            _removeFailedCupPrint(job, cancelServerJob: false);
            return true;
          }
          final maybeAsk = await _confirmReprintIfMaybePrinted(src, 'Tem ly ${job.orderNo ?? ''}');
          if (maybeAsk == false) {
            if (mounted) _removeFailedCupPrint(job, cancelServerJob: false);
            return true;
          }
          // Xếp lại đúng lệnh cũ — trước đây gửi lệnh mới, lệnh cũ vẫn chờ → Agent sống lại in tem 2 lần.
          final r = await PosPrintOrchestrator.instance.requeueServerJob(
            jobId: src,
            documentType: PosCloudDocumentTypes.kitchenLabel,
            referenceNo: job.orderNo,
            onHang: ({
              required String jobId,
              required String documentType,
              required String printerId,
              required String printerName,
              String? referenceNo,
            }) =>
                retryHang(job.tickets, jobId: jobId, printerName: printerName),
          );
          if (r.ok) {
            _requeuedPrintJobIds.add(src);
            if (mounted) _startStorePrintPollOnce();
            return true;
          }
          // Máy tem đang in đúng lệnh này → chờ, không gửi lệnh mới (ra tem trùng).
          if (_printJobBusy(r.error)) return false;
          await _api.cancelPosPrintJob(src);
        }
        final remaining = await printCupLabelsRemaining(
          tickets: job.tickets,
          showFeedback: true,
          onCloudHang: retryHang,
        );
        if (remaining.isEmpty) return true;
        // In được một phần: bỏ các tem đã ra khỏi phiếu chờ (sửa tại chỗ — bảng chờ đang giữ cùng phiếu),
        // lần in lại sau chỉ còn tem thiếu.
        // Bỏ ĐÚNG các tem đã ra (một phiếu chia nhiều máy tem: tem còn lại không nằm liền ở cuối —
        // removeRange(0, n) trước đây bỏ nhầm tem chưa in, giữ tem đã in).
        final keep = Set<CupLabelTicket>.identity()..addAll(remaining);
        if (remaining.length < job.tickets.length) {
          try {
            job.tickets.removeWhere((t) => !keep.contains(t));
            _enqueueFailedCupPrint(job);
          } catch (_) {
            // Danh sách tem không sửa được tại chỗ → thay bằng phiếu cùng id chỉ còn tem thiếu.
            _enqueueFailedCupPrint(PendingCupLabelPrintJob(
              id: job.id,
              tickets: [...remaining],
              tableLabel: job.tableLabel,
              orderNo: job.orderNo,
              errorMessage: job.errorMessage,
              attemptCount: job.attemptCount,
              sourceJobId: job.sourceJobId,
              createdAt: job.createdAt,
            ));
          }
        }
        return false;
      },
      onRetry: (job, method, {overridePrinterId}) async {
        // Dùng root navigator — tránh dialog/HTML gắn nhầm context sheet.
        final rootCtx = Navigator.of(context, rootNavigator: true).context;
        final result = await printWarehouseSlipWithMethod(
          context: rootCtx,
          order: job.order,
          method: method,
          branchName: _warehouseBranchName,
          storeAddress: _warehouseStoreAddress,
          storePhone: _warehouseStorePhone,
          templateId: _printSettings.warehouseTemplateId,
          overridePrinterId: overridePrinterId ?? job.printerId,
        );
        if (!mounted) return result;
        if (result.anySuccess) {
          _markWarehouseSlipPrintedLines(result.printedLines);
          // Gỡ job cũ rồi enqueue phần còn lỗi — tránh badge/sheet lệch + in chồng.
          _removeFailedWarehouseJob(job);
          if (result.hasFailures) {
            _enqueueFailedWarehousePrints(result, job.order);
          }
        }
        return result;
      },
    );
    } finally {
      _openingPendingPrintQueue = false;
      if (mounted) setState(() {});
    }
  }

  void _onWarehouseSlipButtonTap() {
    if (_warehousePrinting || _checkingOut) return;
    if (!_hasWarehouseSlipPending()) {
      NotificationOverlayManager().showInfo(
        title: 'Đã báo kho',
        message: _tab.cart.isEmpty
            ? 'Giỏ hàng trống'
            : 'Tất cả hàng trong giỏ đã gửi kho. Thêm hàng mới để in tiếp.',
      );
      return;
    }
    _printWarehouseSlipFromCart();
  }

  Future<void> _printWarehouseSlipFromCart() async {
    final pendingLines = _warehouseSlipPendingLinesFromCart();
    if (pendingLines.isEmpty || _warehousePrinting || _checkingOut) return;
    setState(() => _warehousePrinting = true);
    try {
      final order = buildWarehouseSlipOrderFromCart(
        lines: pendingLines,
        note: _tab.note,
        customerName: _tab.customer?.name,
      );
      final result = await printWarehouseSlipForOrder(
        order: order,
        branchName: _warehouseBranchName,
        storeAddress: _warehouseStoreAddress,
        storePhone: _warehouseStorePhone,
        templateId: _printSettings.warehouseTemplateId,
      );
      if (!mounted) return;
      _applyWarehousePrintResult(
        result: result,
        order: order,
        lineCount: pendingLines.length,
        successTitle: 'Đã gửi kho',
      );
    } finally {
      if (mounted) setState(() => _warehousePrinting = false);
    }
  }

  Future<void> _maybePrintWarehouseSlip(
    String orderId, {
    Map<String, double> alreadyPrinted = const {},
    String? slipTitleOverride,
    Map<String, dynamic>? orderJson,
  }) async {
    if (orderId.isEmpty) return;
    Map<String, dynamic>? data = orderJson;
    if (data == null ||
        ((data['lines'] ?? data['Lines']) is! List) ||
        ((data['lines'] ?? data['Lines']) as List).isEmpty) {
      final res = await _api.getPosSale(orderId);
      if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
      data = Map<String, dynamic>.from(res['data'] as Map);
    }
    if (!mounted || data == null) return;
    var order = PosSaleOrder.fromJson(data);
    order = filterWarehouseSlipOrder(order, alreadyPrinted);
    if (order.lines.isEmpty) return;

    final result = await printWarehouseSlipForOrder(
      order: order,
      branchName: _warehouseBranchName,
      storeAddress: _warehouseStoreAddress,
      storePhone: _warehouseStorePhone,
      templateId: _printSettings.warehouseTemplateId,
      slipTitleOverride: slipTitleOverride,
    );
    if (!mounted) return;
    _applyWarehousePrintResult(
      result: result,
      order: order,
      lineCount: order.lines.length,
      successTitle: slipTitleOverride ?? 'Đã gửi kho',
    );
  }

  /// Tiền mặt khách đưa của lần thanh toán (dòng tiền mặt, hoặc ô «Khách đưa» khi không tách hình thức).
  double _cashTenderedForPrint(_SellInvoiceTab tab) {
    if (tab.paymentLines.isNotEmpty) {
      return tab.paymentLines
          .where((p) => _sourceByKey(p.sourceKey).methodType == PaymentMethodType.cash)
          .fold<double>(0, (a, p) => a + p.amount);
    }
    if (tab.reservationDepositApplied > 0) return 0;
    return _effectivePaidAmountFor(tab);
  }

  Future<void> _maybePrintOrder(
    String orderId, {
    Map<String, dynamic>? orderJson,
    String? areaNameOverride,
    String? tableNameOverride,
    double cashTendered = 0,
    double changeAmount = 0,
  }) async {
    if (orderId.isEmpty || _checkoutPrintGuard.contains(orderId)) return;
    _checkoutPrintGuard.add(orderId);
    PosSaleOrder? order;
    try {
      Map<String, dynamic>? data = orderJson;
      if (data == null ||
          ((data['lines'] ?? data['Lines']) is! List) ||
          ((data['lines'] ?? data['Lines']) as List).isEmpty) {
        final res = await _api.getPosSale(orderId);
        if (res['isSuccess'] == true && res['data'] is Map) {
          data = Map<String, dynamic>.from(res['data'] as Map);
        }
      }
      if (!mounted || data == null) {
        if (mounted) {
          NotificationOverlayManager().showError(
            title: 'Không in được hóa đơn',
            message: tr('Không tải được đơn vừa bán. Thử in lại từ danh sách đơn.'),
          );
        }
        return;
      }
      final merged = Map<String, dynamic>.from(data);
      final apiArea =
          (merged['serviceAreaName'] ?? merged['ServiceAreaName'])?.toString();
      final apiTable = (merged['serviceResourceName'] ??
              merged['ServiceResourceName'] ??
              merged['serviceResourceCode'] ??
              merged['ServiceResourceCode'])
          ?.toString();
      if ((areaNameOverride ?? '').isNotEmpty &&
          (apiArea == null || apiArea.isEmpty)) {
        merged['serviceAreaName'] = areaNameOverride;
      }
      if ((tableNameOverride ?? '').isNotEmpty &&
          (apiTable == null || apiTable.isEmpty)) {
        merged['serviceResourceName'] = tableNameOverride;
      }
      // Fallback tab (nếu chưa reset) khi API thiếu tên.
      if ((merged['serviceAreaName'] ?? '').toString().isEmpty &&
          (_tab.serviceAreaName ?? '').isNotEmpty) {
        merged['serviceAreaName'] = _tab.serviceAreaName;
      }
      if ((merged['serviceResourceName'] ?? '').toString().isEmpty &&
          (_tab.serviceResourceName ?? '').isNotEmpty) {
        merged['serviceResourceName'] = _tab.serviceResourceName;
      }
      order = PosSaleOrder.fromJson(merged);
      if (cashTendered > 0) {
        order = order.copyWithPrintContext(cashTendered: cashTendered, changeAmount: changeAmount);
      }
      final PosSaleOrder saleForHang = order;
      var maybePrinted = false;
      final ok = await printPosSaleOrder(
        context: context,
        order: order,
        onMaybePrinted: () => maybePrinted = true,
        branchName: _storeSettings.storeName.isNotEmpty ? _storeSettings.storeName : null,
        storeAddress: _storeSettings.address.isNotEmpty ? _storeSettings.address : null,
        storePhone: _storeSettings.phone.isNotEmpty ? _storeSettings.phone : null,
        mergeSameItems: _printSettings.mergeSameItems,
        // Sau TT 1 liên; bật chip «In 2 liên» thì 2 bản. In lại / cài đặt copies dùng nút in tay.
        copies: _quickPrintTwoCopies ? 2 : 1,
        templateId: _printSettings.templateId,
        vietQrImageUrl: _buildVietQrImageUrlForOrder(order),
        skipDedup: true,
        preferDevicePrintOnly: true,
        showFeedback: true,
        onCloudHang: ({
          required String jobId,
          required String documentType,
          required String printerId,
          required String printerName,
          String? referenceNo,
        }) {
          _enqueueFailedSalePrint(
            saleForHang,
            errorMessage: 'Chưa in sau 30s ($printerName)',
            sourceJobId: jobId,
          );
          NotificationOverlayManager().showWarning(
            title: 'Hóa đơn treo',
            message: tr(
                'Máy in hóa đơn chưa ra giấy — phiếu treo, không chuyển máy khác'),
            relatedEntityType: kPosPrintNotifyKind,
            duration: const Duration(seconds: 5),
            onTap: () {
              if (mounted) unawaited(_openPendingPrintQueue());
            },
          );
        },
      );
      if (!ok && mounted) {
        // Chưa cài máy in hóa đơn nào → không xếp «In treo» (không có máy để in lại), chỉ nhắc cài máy in.
        final noBillPrinter = PosPrintOrchestrator.instance
                    .resolvePrinter(PosPrintDocumentTypes.saleInvoice) ==
                null &&
            !await PosPrinterTransport.isSunmiDevice();
        if (!mounted) return;
        if (noBillPrinter) {
          NotificationOverlayManager().showWarning(
            title: 'Hóa đơn chưa in',
            message: tr('Chưa cài máy in hóa đơn — vào Thiết lập SBOX › Máy in'),
            relatedEntityType: kPosPrintNotifyKind,
          );
          return;
        }
        _enqueueFailedSalePrint(
          order,
          // Máy đứt khi đang nhận hóa đơn: ghi «có thể đã in» — In lại sẽ hỏi trước (tránh 2 hóa đơn).
          errorMessage: maybePrinted
              ? PosPrintOrchestrator.maybePrintedMessage
              : PosPrinterTransport.lastSunmiError != null
                  ? 'Máy in Sunmi báo lỗi (${PosPrinterTransport.lastSunmiError}) — kiểm tra giấy / nắp máy rồi in lại'
                  : 'In sau thanh toán thất bại',
        );
        NotificationOverlayManager().showWarning(
          title: 'Hóa đơn chưa in',
          message: tr('Đã lưu vào hàng đợi — bấm biểu tượng máy in để in lại'),
          relatedEntityType: kPosPrintNotifyKind,
          onTap: () {
            if (mounted) unawaited(_openPendingPrintQueue());
          },
        );
      }
    } catch (e) {
      debugPrint('Auto-print after checkout failed: $e');
      if (mounted) {
        if (order != null) {
          _enqueueFailedSalePrint(
            order,
            errorMessage: 'Lỗi in sau thanh toán',
          );
        }
        NotificationOverlayManager().showError(
          title: 'Không in được hóa đơn',
          message: order != null
              ? 'Đã lưu vào hàng đợi — bấm biểu tượng máy in để in lại'
              : 'Lỗi in sau thanh toán. Thử in lại từ đơn hàng.',
        );
      }
    } finally {
      _checkoutPrintGuard.remove(orderId);
    }
  }

  Future<void> _openPrintSettings() async {
    if (Responsive.isMobile(context)) {
      final result = await Navigator.of(context)
          .push<(PosSellPrintSettings, PosThermalPrinterSettings)>(
        MaterialPageRoute(
          builder: (_) => PosSellMobilePrintSettingsScreen(
            initialPrintSettings: _printSettings,
            initialThermalSettings: _thermalPrintSettings,
            showKitchen: _kitchenNotifyOn,
          ),
        ),
      );
      if (result != null && mounted) {
        setState(() {
          _applyPrintSettings(result.$1);
          _thermalPrintSettings = result.$2;
        });
        PosPrintConfigSession.instance.invalidate(warehouseTemplateOnly: false);
        PosPrintConfigSession.instance.warmUp(
          warehouseTemplateId: result.$1.warehouseTemplateId,
        );
      }
      return;
    }
    final box = _printBtnKey.currentContext?.findRenderObject() as RenderBox?;
    final screen = MediaQuery.sizeOf(context);
    final offset = box != null
        ? box.localToGlobal(Offset.zero)
        : Offset((screen.width - 320) / 2, 72);
    final updated = await showPosSellPrintPopover(
      context,
      initial: _printSettings,
      showKitchen: _kitchenNotifyOn,
      anchor: Offset(
        offset.dx - (box != null ? 260 : 0),
        offset.dy + (box?.size.height ?? 40),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _applyPrintSettings(updated));
      PosPrintConfigSession.instance.invalidate(warehouseTemplateOnly: false);
      PosPrintConfigSession.instance.warmUp(
        warehouseTemplateId: updated.warehouseTemplateId,
      );
    }
  }

  Widget _buildVietQrPaymentSection({
    bool compact = false,
    VoidCallback? onMutate,
  }) {
    final qr = _resolveTransferPaymentQr();
    if (qr == null) return const SizedBox.shrink();
    if (!_storeSettings.showVietQrAtPayment && !qr.isTingee) {
      return const SizedBox.shrink();
    }

    final panelTitle =
        qr.isTingee ? 'Tingee QR thanh toán' : 'VietQR thanh toán';
    final dialogTitle = qr.isTingee
        ? 'Quét Tingee QR thanh toán'
        : 'Quét VietQR thanh toán';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 10),
        PosVietQrPaymentPanel(
          accounts: _accountsForTransferQr(tingee: qr.isTingee),
          amount: qr.amount,
          preferredAccountId: qr.preferredAccountId,
          description: qr.description,
          title: panelTitle,
          lockAccountSelection: qr.isTingee,
          onAccountChanged: _onTransferQrAccountChanged,
          compact: compact,
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () {
              showPosVietQrPaymentDialog(
                context,
                accounts: _accountsForTransferQr(tingee: qr.isTingee),
                amount: qr.amount,
                preferredAccountId: qr.preferredAccountId,
                description: qr.description,
                title: panelTitle,
                dialogTitle: dialogTitle,
                lockAccountSelection: qr.isTingee,
                onAccountChanged: _onTransferQrAccountChanged,
              ).then((_) => onMutate?.call());
            },
            icon: const Icon(Icons.qr_code_scanner, size: 18),
            label: Text(tr('Phóng to mã QR')),
          ),
        ),
      ],
    );
  }

  String? _buildVietQrImageUrlForOrder(PosSaleOrder order) {
    if (!_printSettings.printVietQrOnReceipt) return null;
    // Chưa có tài khoản / ngân hàng không tạo được QR động → mã QR tĩnh của cửa hàng.
    return PosVietQrHelper.qrImageUrlForOrder(
      order,
      accounts: _bankAccounts,
      preferredAccountId: _storeSettings.vietQrBankAccountId,
      staticQrPayload: _storeSettings.staticQrPayload,
    );
  }

  Future<void> _openPosMenu() async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final auth = Provider.of<AuthProvider>(context, listen: false);
    final user = auth.user;
    bool canMod(String code) => PermissionNavigation.canAccessModule(
          code,
          allowedModules: auth.user?.allowedModules,
          perm: perm,
          role: auth.user?.role,
        );
    // App Nhân Viên: menu theo đúng vai trò — phục vụ không thấy két / thiết lập cửa hàng / trả hàng;
    // tài khoản & đăng xuất đã ở tab «Tôi».
    final staffApp = SboxAppVariant.staffApp;
    final canReturn = staffApp
        ? perm.canView('PosSaleReturns')
        : PermissionNavigation.canNavigate(perm, 'PosSaleReturns');
    final canEod = canMod('PosSalesReport') || canMod('PosReportEndOfDay');
    // Két / Thiết lập SBOX: lọc theo quyền cả ở app POS (trước chỉ app Nhân Viên) — phục vụ không có quyền
    // thanh toán vẫn thấy «Mở két» (bấm ra «Không đủ quyền») và «Thiết lập SBOX» trên menu điện thoại.
    // Két = thu ngân (như _openCashDrawerManual, nút Mở két bản máy tính); thiết lập = cùng điều kiện menu chính.
    final canDrawer = perm.canPosPay();
    final canStoreSettings = canMod('SettingsHub');
    // Sắp xếp menu đổi thứ tự món của cả cửa hàng (máy chủ chỉ cho quản lý / người sửa được hàng hóa); app Nhân Viên
    // ẩn thêm khóa món và cân điện tử với phục vụ / thu ngân không quản lý hàng hóa.
    final canEditCatalog = StoreRoleHelper.isManagerOrAbove(user?.role) || perm.canEdit('PosProducts');
    final accountName = user != null && user.fullName.trim().isNotEmpty
        ? user.fullName.trim()
        : (user?.email.isNotEmpty == true ? user!.email : 'Tài khoản');
    final accountSubtitle = user != null
        ? (user.email.isNotEmpty
            ? user.email
            : (user.position ?? user.department))
        : null;

    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    final topRight = box != null && overlay != null
        ? box.localToGlobal(box.size.topRight(Offset.zero), ancestor: overlay)
        : Offset(MediaQuery.sizeOf(context).width - 8, 56);

    PopupMenuItem<String> item(
      String value,
      IconData icon,
      String label, {
      bool enabled = true,
      Color? color,
      Color? iconColor,
      String? subtitle,
    }) =>
        // Gọn hơn ListTile (48dp → 40dp) — cả menu vừa màn ngang, ít phải cuộn.
        PopupMenuItem<String>(
          value: value,
          enabled: enabled,
          height: subtitle == null ? 40 : 52,
          child: Row(
            children: [
              Icon(icon, size: 20, color: iconColor ?? color),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr(label),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: color)),
                    if (subtitle != null)
                      Text(tr(subtitle),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                  ],
                ),
              ),
            ],
          ),
        );
    // Nhóm có tiêu đề; nhóm rỗng (không mục nào hợp ngành / quyền) thì ẩn luôn tiêu đề.
    List<PopupMenuEntry<String>> section(String title, List<PopupMenuEntry<String>> items) =>
        items.isEmpty
            ? const []
            : [
                const PopupMenuDivider(height: 8),
                PopupMenuItem<String>(
                  enabled: false,
                  height: 28,
                  child: Text(
                    tr(title).toUpperCase(),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: SboxColors.slate500,
                    ),
                  ),
                ),
                ...items,
              ];

    final menuMaxH = MediaQuery.sizeOf(context).height - topRight.dy - 16;
    final menuPos = RelativeRect.fromLTRB(
        topRight.dx - 260, topRight.dy, topRight.dx, topRight.dy + 8);
    final canReturnTable = !_isSplitBill &&
        (_isTableOrderMode ||
            (_useFloorAsPrimary && (_floorPaneKey.currentState?.busyTableCount ?? 0) > 0));
    // Báo giá / mẫu in báo giá bỏ khỏi menu bán hàng (vào từ Thương mại).
    final grid = _productGridKey.currentState;
    // Bố cục điện thoại dựng lưới món trong màn «Chọn món» nên `grid` thường là null
    // ở đây — trước đây điều kiện `grid != null` làm 2 mục dưới mất hẳn trên iPhone.
    final lockOn = grid?.lockMode ?? false;
    final toolItems = <PopupMenuEntry<String>>[
      // Trước là 2 nút cuối thanh danh mục (mobile) — chiếm chỗ, ít danh mục hiện được.
      // Đang bật khóa món thì luôn còn nút tắt (không kẹt chế độ khóa).
      if (!staffApp || canEditCatalog || lockOn)
        item('lock_mode', lockOn ? Icons.lock : Icons.lock_open_outlined,
            lockOn ? 'Tắt chế độ khóa món' : 'Chế độ khóa món',
            subtitle: lockOn ? null : 'Báo hết / bán lại món trong ngày',
            iconColor: lockOn ? SboxColors.warning : null),
      if (canEditCatalog)
        item('catalog_sort', Icons.swap_vert, 'Sắp xếp menu',
            subtitle: 'Thứ tự danh mục và món'),
      if (_industrySettings?.enableSessionPacks == true &&
          Provider.of<PermissionProvider>(context, listen: false).canView('PosGymCheckIn'))
        item('gym_checkin', Icons.fingerprint, 'Check-in hội viên', subtitle: 'Qua máy chấm công'),
      if (!Responsive.isMobile(context)) item('shortcuts', Icons.keyboard_outlined, 'Phím tắt (F1)'),
      if (PosScaleReader.instance.supported && (!staffApp || canEditCatalog))
        item('scale_device', Icons.scale_outlined, 'Cân điện tử nối máy'),
    ];
    // Gom nhóm như bản Sunmi T1: mục hay dùng khi bán lên trước.
    final action = await showMenu<String>(
      context: context,
      position: menuPos,
      constraints: BoxConstraints(
        minWidth: 260,
        maxWidth: 300,
        maxHeight: menuMaxH.clamp(280, 900),
      ),
      items: [
        PopupMenuItem<String>(
          enabled: false,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Row(
            children: [
              Image.asset(
                SboxAppVariant.markAsset,
                height: 36,
                width: 36,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.point_of_sale,
                  size: 32,
                  color: PosTheme.kiotBlue,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  staffApp ? SboxAppVariant.productLine : 'SBOX POS',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: PosTheme.kiotBlue,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ],
          ),
        ),
        // Về trang chủ dùng nhiều (đổi sang chấm công, báo cáo…) → đầu menu, không giấu trong «Khác…».
        item('go_home',
            NavigationNotifier.mainLayoutReady.value ? Icons.apps_outlined : Icons.home_outlined,
            'Trở về trang chủ'),
        // Nhóm 1 — thao tác trên bàn (ghế / phòng) / hóa đơn đang mở (dùng nhiều nhất khi bán).
        ...section('$_resNoun / hóa đơn đang mở', [
          // Đang xem sơ đồ (đã «Thoát bàn»): tab vẫn gắn bàn cũ — trước menu vẫn hiện «Số khách (2)» /
          // «Tách hóa đơn» của bàn vừa thoát, bấm là sửa nhầm bàn đó.
          if (_isTableOrderMode && !_floorMapVisible)
            item(
                'guests',
                Icons.people_outline,
                _tab.tableGuestCount > 0 ? 'Số khách (${_tab.tableGuestCount})' : 'Số khách',
                enabled: !_tab.draftReadOnly),
          if (!_isTableOrderMode && (_tab.resourceSessionId ?? '').isNotEmpty && _kitchenNotifyOn)
            item('kitchen', Icons.soup_kitchen_outlined, 'Báo chế biến',
                enabled: !_kitchenSending && !_checkingOut && !_parking),
          if (_printSettings.showCupLabelManualButton)
            item('cup_label', Icons.sticky_note_2_outlined,
                _cupLabelPendingCount > 0 ? 'In tem ly ($_cupLabelPendingCount)' : 'In tem ly',
                enabled: _cupLabelActionEnabled),
          if (_isTableOrderMode && !_floorMapVisible && (_tab.splitFromOrderId ?? '').isEmpty && _tab.cart.isNotEmpty)
            item('split_bill', Icons.call_split, _splitBillBusy ? 'Đang tách…' : 'Tách hóa đơn',
                enabled: !_splitBillBusy && !_checkingOut && !_parking),
          if (_isSplitBill)
            item('delete_split', Icons.delete_outline, 'Xóa hóa đơn tách',
                color: Colors.red.shade700,
                enabled: !_checkingOut && !_parking && !_splitBillBusy),
          // Đang xem sơ đồ bàn: không có hóa đơn nào đang mở để đổi tên (trước vẫn hiện, bấm là đổi tên tab ẩn).
          if (_showRetailInvoiceTabs && !(_useFloorAsPrimary && _floorMapVisible))
            item('rename_tab', Icons.drive_file_rename_outline, 'Đổi tên hóa đơn'),
          // «Bảng giá» bỏ khỏi menu (chọn bảng giá ở thanh trên giỏ); «Trả về bàn trống» xuống cuối menu.
        ]),
        // Nhóm 2 — tra cứu đơn / lịch / trả hàng.
        ...section('Đơn & khách', [
          if (canMod('PosSaleOrders')) item('sale_orders', Icons.receipt_long_outlined, 'Đơn hàng'),
          if (_useFloorAsPrimary && canMod('PosBooking'))
            item('booking', Icons.calendar_month_outlined, _bookingLabel),
          if (_qrOnlineFeatureEnabled && canMod('PosQrOrder'))
            item('qr_online_orders', Icons.delivery_dining_outlined,
                _qrOnlinePending.isEmpty ? 'Đơn online' : 'Đơn online (${_qrOnlinePending.length})'),
          // App Nhân Viên không có menu POS bên ngoài — phục vụ xem món bếp đã làm xong ngay tại đây.
          if (staffApp && _kitchenNotifyOn && canMod('PosKds'))
            item('kds', Icons.soup_kitchen_outlined, 'Màn hình bếp',
                subtitle: 'Món đang làm / đã xong'),
          if (canReturn) item('return', Icons.keyboard_return, 'Trả hàng'),
          if (_industrySettings?.enableSessionPacks == true)
            item('session_redeem', Icons.confirmation_number_outlined, 'Trừ buổi gói'),
        ]),
        // Nhóm 3 — tiền mặt / két / chốt ca.
        ...section('Tiền & ca', [
          if (canDrawer) item('open_drawer', Icons.lock_open_outlined, 'Mở két'),
          if (canMod('CashTransaction')) ...[
            item('receipt', Icons.call_received_rounded, 'Lập phiếu thu', iconColor: SboxColors.okSwatch),
            item('payment', Icons.call_made_rounded, 'Lập phiếu chi', iconColor: Colors.red),
          ],
          if (canMod('PosCashierShift') && _industrySettings?.enableCashierShift == true)
            item('cashier_shift', Icons.account_balance_wallet_outlined, 'Ca thu ngân'),
          if (canEod) item('eod', Icons.summarize_outlined, 'Cuối ngày'),
        ]),
        // Trước gom trong menu phụ «Khác…» — phải bấm 2 lần, khó tìm. Nay hiện thẳng thành nhóm.
        ...section('Công cụ', toolItems),
        const PopupMenuDivider(),
        // Màn hình khách / toàn màn hình / thiết lập / trả bàn: hay dùng — cuối menu.
        if (canReturnTable)
          item('return_table', Icons.event_seat_outlined, 'Trả về $_resNoun trống',
              color: Colors.red.shade700,
              enabled: !_checkingOut && !_parking && !_splitBillBusy),
        if (canMod('PosCustomerDisplay'))
          item('customer_display', Icons.cast_connected_outlined, 'Màn hình khách'),
        item('fullscreen', _isPosFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
            _isPosFullscreen ? 'Thoát toàn màn hình' : 'Phóng toàn màn hình'),
        if (canStoreSettings)
          item('pos_settings_hub', Icons.settings_outlined, 'Thiết lập SBOX',
              subtitle: 'Cửa hàng, in, QR, KDS…'),
        if (!staffApp) ...[
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          enabled: false,
          child: ListTile(
            dense: true,
            leading: CircleAvatar(
              radius: 14,
              backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : PosTheme.kiotBlueLight,
              child: Text(
                tr(accountName.isNotEmpty ? accountName[0].toUpperCase() : 'S'),
                style: const TextStyle(
                  color: SboxColors.isBoss ? SboxColors.gold : PosTheme.kiotBlue,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ),
            title: Text(
              tr(accountName),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              // Mục bị tắt (chỉ hiển thị) → Flutter làm xám; giữ màu chữ thường.
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: PosTheme.textPrimary),
            ),
            subtitle: accountSubtitle != null && accountSubtitle.isNotEmpty
                ? Text(
                    tr(accountSubtitle),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
                  )
                : null,
            contentPadding: EdgeInsets.zero,
          ),
        ),
        item('logout', Icons.logout, 'Đăng xuất', color: Colors.red.shade700, iconColor: Colors.red),
        ],
      ],
    );
    if (!mounted || action == null) return;

    switch (action) {
      case 'rename_tab':
        await _renameTab(_activeTab);
      case 'go_home':
        _goMobileSellHome();
      case 'lock_mode':
        await (await _ensureProductGridMounted())?.toggleLockMode();
      case 'catalog_sort':
        await (await _ensureProductGridMounted())?.openCatalogSort();
      case 'kitchen':
        await _kitchenSendCurrentTable();
      case 'price_list':
        await _openMobilePriceListPicker();
      case 'scan_continuous':
        await _openMobileContinuousScan();
      case 'guests':
        await _editTableGuestCount();
      case 'booking':
        await _openBookingCalendar();
      case 'logout':
        await showPosLogoutDialog(context);
      case 'add_product':
        await _openNewProduct();
      case 'sample_menu':
        await _openSampleCatalog();
      case 'fullscreen':
        await _togglePosFullscreen();
      case 'cup_label':
        if (_cupLabelPendingCount > 0) {
          await _printPendingCupLabels();
        }
      case 'split_bill':
        await _openSplitBill();
      case 'delete_split':
        await _deleteCurrentSplitBill();
      case 'return_table':
        await _onReturnTablesMenu();
      case 'toggle_merge':
        setState(() => _mobileMergeSameOnAdd = !_mobileMergeSameOnAdd);
      case 'app_settings':
        if (mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const SettingsScreen(showAppBar: true),
            ),
          );
        }
      case 'more_hub':
        NavigationNotifier.posHubTab.value = 4;
      case 'pos_settings_hub':
        SettingsHubScreen.pendingSubIndex.value = null;
        if (NavigationNotifier.mainLayoutReady.value) {
          NavigationNotifier.navigateToModule.value = 'SettingsHub';
        } else if (mounted) {
          await Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SettingsHubScreen()),
          );
        }
      case 'payment_gateway':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const PosHubScope(
              embeddedInHub: false,
              pushedSubPage: true,
              child: PosPaymentGatewaySettingsScreen(),
            ),
          ),
        );
      case 'kds':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const PosHubScope(
              embeddedInHub: false,
              pushedSubPage: true,
              child: PosKdsScreen(),
            ),
          ),
        );
      case 'qr_order':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const PosHubScope(
              embeddedInHub: false,
              pushedSubPage: true,
              child: PosQrTableOrderScreen(),
            ),
          ),
        );
      case 'qr_online_orders':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const PosHubScope(
              embeddedInHub: false,
              pushedSubPage: true,
              child: PosQrOnlineOrdersScreen(),
            ),
          ),
        );
      case 'cashier_shift':
        await _openCashierShiftScreen();
      case 'open_drawer':
        await _openCashDrawerManual();
      case 'printers':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const PosHubScope(
              embeddedInHub: false,
              pushedSubPage: true,
              child: PosPrinterSettingsHubScreen(),
            ),
          ),
        );
      case 'customer_display':
        await _openCustomerDisplay();
      case 'sale_orders':
        await _openSaleOrdersFromFloor();
      case 'quotes':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PosHubScope.pushed(
              child: const PosQuoteListScreen(),
            ),
          ),
        );
      case 'quote_templates':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PosHubScope.pushed(
              child: const PosPrintTemplatesScreen(initialDocumentType: 'Quote'),
            ),
          ),
        );
      case 'session_redeem':
        await _openSessionRedeem();
      case 'shortcuts':
        await _showShortcutHelp();
      case 'scale_device':
        await showPosScaleDeviceDialog(context);
      case 'gym_checkin':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (ctx) => PosGymCheckInScreen(
              // «Bán / gia hạn gói» → về màn bán, chọn sẵn khách.
              onSellPackage: (c) {
                Navigator.of(ctx).pop();
                unawaited(_selectCustomerById('${c['id']}'));
              },
            ),
          ),
        );
      case 'eod':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PosHubScope.pushed(
              child: const PosEndOfDayScreen(),
            ),
          ),
        );
      case 'reports_hub':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const PosHubScope(
              embeddedInHub: false,
              pushedSubPage: true,
              child: PosReportsHubScreen(),
            ),
          ),
        );
      case 'return':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => PosHubScope.pushed(
              child: const PosSaleReturnListScreen(),
            ),
          ),
        );
      case 'receipt':
        final customer = _tab.customer?.name;
        await showPosCashVoucherDialog(
          context,
          type: CashTransactionType.income,
          contactName: customer,
        );
      case 'payment':
        await showPosCashVoucherDialog(
          context,
          type: CashTransactionType.expense,
        );
    }
  }


  /// Dấu các quyền mà khung màn bán (shell / panel thanh toán) đọc qua tham số `perm`.
  static String _sellPermSignature(PermissionProvider p) => [
        p.isLoaded,
        p.canPosPay(),
        p.canPosOrder(),
        p.canPosPriceEdit(),
        p.canPosDiscount(),
        p.canPosPrintBill(),
        p.canEditPosSetup(),
        p.canView('PosSaleReturns'),
        p.canView('PosCustomers'),
        p.canEdit('PosSell'),
        p.canEdit('PosCustomers'),
        p.canCreate('PosSell'),
      ].map((b) => b ? '1' : '0').join();

  @override
  Widget build(BuildContext context) {
    // Khung giờ khuyến mãi bắt đầu / kết thúc hoặc giỏ đổi → tính lại trước khi vẽ tổng tiền.
    if (_tabs.isNotEmpty) _applyPromotionsIfChanged(_tab);
    // Chưa load quyền → spinner (không hiện thoáng «không có quyền» lúc mới đăng nhập).
    final permLoading = context.select<PermissionProvider, bool>(
        (p) => !p.isLoaded && p.isLoading);
    if (permLoading) {
      return Scaffold(
        backgroundColor: SboxColors.slate100,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: _kiotBlue),
              const SizedBox(height: 12),
              Text(
                tr('Đang tải quyền…'),
                style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary),
              ),
            ],
          ),
        ),
      );
    }
    // Chỉ nghe đúng quyền cần — PermissionProvider refresh định kỳ không dựng lại cả màn bán.
    final canSell = context.select<PermissionProvider, bool>(
        (p) => p.canView('PosSell') || p.canView('PosProducts'));
    if (!canSell) {
      return Scaffold(
        body: Center(child: Text(tr('Bạn không có quyền truy cập màn hình bán hàng'))),
      );
    }

    if (!_sellReady) {
      return Scaffold(
        backgroundColor: SboxColors.slate100,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(color: _kiotBlue),
              SizedBox(height: 12),
              Text(tr('Đang tải bán hàng…'),
                style: TextStyle(fontSize: 13, color: PosTheme.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    // F&B mobile: giữ sơ đồ Offstage khi vào bàn — tránh dispose/remount (đơ, nháy tab HĐ).
    final sellBody = PosBarcodeKeyboardScope(
      enabled: !_checkingOut,
      ignoreFocusNodes: [_customerSearchFocus],
      onBarcode: _onBarcodeScanned,
      child: Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: PosTheme.background,
      body: Builder(
        builder: (context) {
          final body = LayoutBuilder(
            builder: (context, constraints) {
            final w = constraints.maxWidth;
            final wide = w >= Responsive.tabletBreakpoint;
            final isMobile = Responsive.isMobile(context);
            final isNormal = _sellMode == _SellMode.normal;
            // Chỉ nghe các quyền màn bán dùng — watch cả provider làm mỗi lần tải lại quyền dựng lại toàn bộ màn bán.
            context.select<PermissionProvider, String>(_sellPermSignature);
            final perm = context.read<PermissionProvider>();

            if (isMobile && !wide) {
              return _buildMobileShell(perm, isNormal);
            }

            // Mọi ngành / không-mobile: trái catalog (hoặc sơ đồ), phải hóa đơn.
            return _buildUnifiedSplitFlow(perm);
          },
          );
          final padded = PosImeAvoidingPadding(
            child: Column(
              children: [
                const PosOfflineBanner(),
                Expanded(child: body),
              ],
            ),
          );
          if (PosHubScope.of(context)) return padded;
          return SafeArea(top: false, child: padded);
        },
      ),
    ),
    );

    if (_useFloorAsPrimary && Responsive.isMobile(context)) {
      return Stack(
        fit: StackFit.expand,
        children: [
          TickerMode(
            enabled: _floorMapVisible,
            child: Offstage(
              offstage: !_floorMapVisible,
              child: IgnorePointer(
                ignoring: !_floorMapVisible,
                child: Scaffold(
                  backgroundColor: SboxColors.posApp ? SboxColors.chrome : _kiotBlue,
                  body: SafeArea(
                    top: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildFloorOpsTopBar(),
                        Expanded(
                          child: PosResourceFloorScreen(
                            key: _floorPaneKey,
                            embedded: true,
                            showAppBar: false,
                            manageMode: false,
                            sellProfile: _industrySettings?.sellProfile,
                            promptGuestCountOnOpen: _industrySettings
                                    ?.promptGuestCountOnOpen ==
                                true,
                            allowProvisionalBill: _allowProvisionalBill,
                            searchQuery: _floorSearchQuery,
                            pendingOpenCode: _floorPendingOpenCode,
                            pendingOpenToken: _floorPendingOpenToken,
                            paneActive: _floorMapVisible,
                            onSelect: (result) =>
                                unawaited(_attachFloorResult(result)),
                            onResourceFreed: _onFloorResourceFreed,
                            onActiveTotalsChanged: _onFloorActiveTotalsChanged,
                            zeroPendingKitchenResourceIds:
                                _kitchenClearedResourceIds,
                            billRequestedResourceIds: _billRequestedResourceIds,
                            releasedOrderIds:
                                Set<String>.from(_floorReleasedOrderIds),
                            freedResourceIds:
                                Set<String>.from(_floorFreedResourceIds),
                            onReconcileOptimisticFlags:
                                _reconcileOptimisticFloorFlags,
                            onKitchenPrintFailed: _enqueueFailedKitchenPrint,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (!_floorMapVisible || _mobileSellKept)
            TickerMode(
              enabled: !_floorMapVisible,
              child: Offstage(
                offstage: _floorMapVisible,
                child: IgnorePointer(
                  ignoring: _floorMapVisible,
                  child: sellBody,
                ),
              ),
            ),
        ],
      );
    }

    return sellBody;
  }

  /// Tab sơ đồ | catalog — thuật ngữ theo ngành (bàn / ghế / phòng).
  Widget _buildFloorMenuModeTabs({bool compact = false}) {
    if (!_useFloorAsPrimary) return const SizedBox.shrink();
    final onFloor = _floorMapVisible;
    final floorIcon = switch (_sellProfile) {
      PosSellProfile.salon => Icons.event_seat_outlined,
      PosSellProfile.roomHourly => Icons.meeting_room_outlined,
      PosSellProfile.hotel => Icons.hotel_outlined,
      _ => Icons.table_restaurant_outlined,
    };
    final catalogIcon = switch (_sellProfile) {
      PosSellProfile.restaurant => Icons.restaurant_menu_outlined,
      _ => Icons.inventory_2_outlined,
    };
    Widget tab({
      required bool selected,
      required IconData icon,
      required String label,
      required VoidCallback onTap,
    }) {
      return Material(
        color: selected ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 10 : 14,
              vertical: 8,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: selected ? PosTheme.kiotBlue : _barFg,
                ),
                const SizedBox(width: 6),
                Text(
                  tr(label),
                  style: TextStyle(
                    color: selected ? PosTheme.kiotBlue : _barFg,
                    fontWeight: FontWeight.w700,
                    fontSize: compact ? 13 : 14,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: SboxColors.posApp ? SboxColors.slate100 : Colors.white.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          tab(
            selected: onFloor,
            icon: floorIcon,
            label: _sellProfile.floorTabLabel,
            onTap: () {
              if (onFloor) return;
              unawaited(_returnToFloorMap());
            },
          ),
          const SizedBox(width: 2),
          tab(
            selected: !onFloor,
            icon: catalogIcon,
            label: _sellProfile.catalogTabLabel,
            onTap: () {
              if (!onFloor) return;
              setState(() {
                _floorMapVisible = false;
                _catalogPaneKept = true;
                _tabletPaymentStage = false;
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildProductSearchField({
    double? width = 280,
    bool expand = false,
    bool dense = false,
    bool showBrowse = true,
    bool showBarcode = true,
    bool showAddProduct = true,
  }) {
    final bar = DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
      ),
      child: SizedBox(
        height: dense ? 34 : null,
        child: PosPurchaseProductSearchBar(
          api: _api,
          sellMode: true,
          focusNode: _productSearchFocus,
          hintText: tr(_sellProfile.searchHint),
          onPick: (pick) => _addPick(pick),
          onBarcodePick: (pick) => _addPick(pick, mergeIfSame: true),
          onAddProduct: showAddProduct ? _openNewProduct : null,
          showBrowseButton: showBrowse,
          showBarcodeButton: showBarcode,
          denseBar: dense,
          // Thu ngân cảm ứng: không tự mở soft keyboard khi vào màn / sau chọn món.
          autofocusOnMount: false,
          restoreFocusAfterPick: false,
          warnIfNoStock: !_allowNegativeStock,
        ),
      ),
    );
    if (expand) return bar;
    return SizedBox(width: width, child: bar);
  }

  /// Tìm bàn/phòng trên sơ đồ (F&B · tab Phòng bàn).
  Widget _buildFloorSearchField({double width = 280}) {
    return SizedBox(
      width: width,
      height: 34,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
        ),
        child: PosImeAwareFocus(
          child: TextField(
          controller: _floorSearchCtrl,
          focusNode: _floorSearchFocus,
          onTap: posShowSoftKeyboardOnFieldTap,
          style: const TextStyle(fontSize: 13, height: 1.2),
          decoration: InputDecoration(
            hintText: tr(_sellProfile.floorSearchHint),
            hintStyle: TextStyle(color: SboxColors.slate500, fontSize: 13),
            prefixIcon: const Icon(Icons.search, size: 18, color: SboxColors.slate500),
            prefixIconConstraints:
                const BoxConstraints(minWidth: 36, minHeight: 32),
            isDense: true,
            filled: true,
            fillColor: Colors.white,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: SboxColors.slate300),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: SboxColors.slate300),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: _kiotBlue, width: 1.5),
            ),
            suffixIcon: PosBarcodeScanIcon(
              iconSize: 20,
              onScanned: (code) => unawaited(_onFloorSearchBarcode(code)),
            ),
            suffixIconConstraints:
                const BoxConstraints(minWidth: 36, minHeight: 32),
          ),
          onChanged: (v) => setState(() => _floorSearchQuery = v),
          onSubmitted: (v) => unawaited(_onFloorSearchBarcode(v)),
        ),
        ),
      ),
    );
  }

  Future<void> _onFloorSearchBarcode(String raw) async {
    final code = raw.trim();
    if (code.isEmpty) return;
    setState(() {
      _floorSearchCtrl.text = code;
      _floorSearchQuery = code;
      _floorPendingOpenCode = code;
      _floorPendingOpenToken++;
    });
  }

  Future<void> _openBookingCalendar() async {
    final floor = _floorPaneKey.currentState;
    if (floor != null) {
      await floor.openAppointmentCalendar();
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PosAppointmentDayScreen(
          sellProfile: _sellProfile,
          onSeated: _onFloorSelect,
        ),
      ),
    );
  }

  Widget _buildBookingToolbarButton({
    Color iconColor = _barFg,
    bool labeled = true,
  }) {
    if (!_posModuleInPackage('PosBooking')) return const SizedBox.shrink();
    if (!labeled) {
      return IconButton(
        constraints: _KiotLayout.topBarActionTap,
        tooltip: tr(_bookingLabel),
        onPressed: () => unawaited(_openBookingCalendar()),
        icon: Icon(Icons.calendar_month_outlined, size: 22, color: iconColor),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextButton.icon(
        onPressed: () => unawaited(_openBookingCalendar()),
        icon: Icon(Icons.calendar_month_outlined, size: 18, color: iconColor),
        label: Text(
          tr(_bookingLabel),
          style: TextStyle(
            color: iconColor,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
        style: TextButton.styleFrom(
          foregroundColor: iconColor,
          minimumSize: const Size(0, 36),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          side: BorderSide(color: iconColor.withValues(alpha: 0.45)),
        ),
      ),
    );
  }

  /// Top bar kiểu F&B cho mọi ngành: mode tabs / HĐ · tìm gọn · actions icon.
  Widget _buildTopBar({bool desktopChrome = false}) {
    final floorPrimary = _useFloorAsPrimary;
    final onFloor = floorPrimary && _floorMapVisible;

    return Material(
      color: SboxColors.posApp ? SboxColors.chrome : _kiotBlue,
      child: Container(
        height: _KiotLayout.topBarHeight,
        padding: const EdgeInsets.fromLTRB(8, 0, 4, 0),
        child: Row(
          children: [
            if (desktopChrome) ...[
              IconButton(
                constraints: _KiotLayout.topBarActionTap,
                tooltip: tr(NavigationNotifier.mainLayoutReady.value
                    ? 'Về SBOX HRM'
                    : 'Về trang chủ'),
                icon: Icon(
                  NavigationNotifier.mainLayoutReady.value
                      ? Icons.apps_outlined
                      : Icons.home_outlined,
                  size: 22,
                  color: _barFg,
                ),
                onPressed: _goMobileSellHome,
              ),
              _KiotLayout.topBarActionGap,
            ],
            if (floorPrimary) ...[
              _buildFloorMenuModeTabs(compact: true),
              const SizedBox(width: 6),
              // Bỏ «290.000đ · 1 bàn» cạnh nút Thực đơn — tổng từng khu đã ghi trên sơ đồ bàn.
            ],
            if (!floorPrimary && _showRetailInvoiceTabs)
              // Hóa đơn chiếm đúng chỗ cần, ô tìm kiếm dời sang phải; hết chỗ thì cuộn ngang.
              Expanded(child: _buildInvoiceTabsAndSearch())
            else ...[
              if (!floorPrimary) ...[
                _buildDesktopInvoiceTabsCompact(),
                const SizedBox(width: 6),
              ],
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
                child: onFloor
                    ? _buildFloorSearchField()
                    : _buildProductSearchField(
                        width: 300,
                        dense: true,
                        showBrowse: false,
                        showBarcode: true,
                        showAddProduct: false,
                      ),
              ),
              const Spacer(),
            ],
            ..._spacedTopBarActions([
              // Cân điện tử nối máy: khối lượng trực tiếp (bấm để thiết lập).
              if (PosScaleReader.instance.settings.enabled) const PosScaleWeightBadge(dense: true),
              if (_isTableOrderMode) _buildTableGuestIconButton(),
              if (_useFloorAsPrimary) _buildBookingToolbarButton(),
              if (_buildOnlineOrdersToolbarButton() != null)
                _buildOnlineOrdersToolbarButton()!,
              IconButton(
                constraints: _KiotLayout.topBarActionTap,
                tooltip: tr(_systemUnreadNotifications > 0
                    ? 'Thông báo ($_systemUnreadNotifications)'
                    : 'Thông báo hệ thống'),
                onPressed: () {
                  unawaited(_refreshSystemUnreadNotifications());
                  unawaited(_openSystemNotifications());
                },
                icon: Badge(
                  isLabelVisible: _systemUnreadNotifications > 0,
                  label: Text(tr(_systemUnreadNotifications > 99
                      ? '99+'
                      : '$_systemUnreadNotifications')),
                  child: const Icon(
                    Icons.notifications_outlined,
                    size: 22,
                    color: _barFg,
                  ),
                ),
              ),
              if (_printBadgeCount > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 2, right: 2),
                  child: TextButton.icon(
                    onPressed: _openPendingPrintQueue,
                    style: TextButton.styleFrom(
                      backgroundColor: const Color(0xFFEA580C),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(48, 36),
                      tapTargetSize: MaterialTapTargetSize.padded,
                    ),
                    icon: const Icon(Icons.print_disabled_outlined, size: 18),
                    label: Text(
                      tr('In treo ($_printBadgeCount)'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                  ),
                )
              else
                PosPendingPrintIconButton(
                  pendingCount: _printBadgeCount,
                  onTap: _openPendingPrintQueue,
                  iconColor: _barFg,
                ),
              IconButton(
                constraints: _KiotLayout.topBarActionTap,
                tooltip: tr('Menu'),
                icon: const Icon(Icons.menu, size: 24, color: _barFg),
                onPressed: _openPosMenu,
              ),
            ]),
          ],
        ),
      ),
    );
  }

  /// Dải hóa đơn (giãn theo số hóa đơn) + nút thêm (luôn thấy) + danh sách nhanh + ô tìm hàng.
  Widget _buildInvoiceTabsAndSearch() {
    return LayoutBuilder(builder: (context, c) {
      const addW = 40.0;
      final showList = _tabs.length >= 4;
      final listW = showList ? 40.0 : 0.0;
      final searchW = (c.maxWidth * .38).clamp(220.0, 300.0);
      final maxTabs = (c.maxWidth - searchW - addW - listW - 20).clamp(90.0, double.infinity);
      _scheduleEnsureActiveTabVisible();
      return Row(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxTabs),
            child: SizedBox(
              height: posIsTouchUi() ? 42 : 34,
              child: SingleChildScrollView(
                controller: _tabScrollCtrl,
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < _tabs.length; i++) ...[
                      KeyedSubtree(
                        key: i == _activeTab ? _activeInvoiceTabKey : null,
                        child: _invoiceTabChip(i),
                      ),
                      if (i < _tabs.length - 1) const SizedBox(width: 4),
                    ],
                    ..._pendingSlotChips(onBlue: !SboxColors.posApp),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          SizedBox(
            width: posIsTouchUi() ? 46 : 36,
            height: posIsTouchUi() ? 42 : 32,
            child: IconButton(
              padding: EdgeInsets.zero,
              tooltip: tr('Thêm hóa đơn'),
              style: IconButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: _kiotBlue,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
              ),
              icon: const Icon(Icons.add, size: 20),
              onPressed: _slotOpBusy ? null : _newTab,
            ),
          ),
          if (showList)
            PopupMenuButton<int>(
              tooltip: tr('Danh sách hóa đơn (${_tabs.length})'),
              icon: const Icon(Icons.expand_more, color: _barFg),
              onSelected: _selectTab,
              itemBuilder: (_) => [
                for (var i = 0; i < _tabs.length; i++)
                  PopupMenuItem(
                    value: i,
                    child: Row(children: [
                      Icon(
                        i == _activeTab ? Icons.radio_button_checked : Icons.receipt_long_outlined,
                        size: 18,
                        color: i == _activeTab ? _kiotBlue : SboxColors.slate600,
                      ),
                      const SizedBox(width: 8),
                      Text(tr(_tabs[i].label),
                          style: TextStyle(fontWeight: i == _activeTab ? FontWeight.w700 : FontWeight.normal)),
                    ]),
                  ),
              ],
            ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: _buildProductSearchField(
              width: searchW,
              dense: true,
              showBrowse: false,
              showBarcode: true,
              showAddProduct: false,
            ),
          ),
        ],
      );
    });
  }

  final _activeInvoiceTabKey = GlobalKey();
  int _ensuredTab = -1;
  int _ensuredTabCount = -1;

  /// Cuộn tới hóa đơn đang chọn / vừa thêm (khi dải hóa đơn dài hơn chỗ hiển thị).
  void _scheduleEnsureActiveTabVisible() {
    if (_ensuredTab == _activeTab && _ensuredTabCount == _tabs.length) return;
    _ensuredTab = _activeTab;
    _ensuredTabCount = _tabs.length;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _activeInvoiceTabKey.currentContext;
      if (ctx == null || !mounted) return;
      Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 200), alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
      Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 200), alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
    });
  }

  /// Tab hóa đơn gọn — cùng vị trí/khối với tab Phòng bàn|Thực đơn (F&B).
  Widget _buildDesktopInvoiceTabsCompact() {
    if (!_showRetailInvoiceTabs) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 200),
        child: Text(
          tr(_tab.serviceResourceName ?? 'Đơn bàn'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: _barFg,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
      );
    }
    return SizedBox(
      height: 36,
      width: 280,
      child: Scrollbar(
        controller: _tabScrollCtrl,
        thumbVisibility: false,
        thickness: 0,
        child: ListView(
          controller: _tabScrollCtrl,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 2),
          children: [
            for (var i = 0; i < _tabs.length; i++) ...[
              _invoiceTabChip(i),
              const SizedBox(width: 4),
            ],
            ..._pendingSlotChips(onBlue: !SboxColors.posApp, gap: 0),
            IconButton(
              visualDensity: posIsTouchUi() ? VisualDensity.standard : VisualDensity.compact,
              tooltip: tr('Thêm hóa đơn'),
              style: IconButton.styleFrom(
                backgroundColor: Colors.white,
                foregroundColor: _kiotBlue,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              icon: const Icon(Icons.add, size: 20),
              onPressed: _slotOpBusy ? null : _newTab,
            ),
          ],
        ),
      ),
    );
  }

  /// Insert [gap] between top-bar action widgets.
  List<Widget> _spacedTopBarActions(List<Widget?> actions) {
    final out = <Widget>[];
    for (final w in actions) {
      if (w == null) continue;
      if (out.isNotEmpty) out.add(_KiotLayout.topBarActionGap);
      out.add(w);
    }
    return out;
  }

  List<_SellMoreAction> _sellMoreActions({required bool floorCompact}) {
    final tableMode = _isTableOrderMode;
    final actions = <_SellMoreAction>[];
    if (_qrOnlineFeatureEnabled) {
      if (_posModuleInPackage('PosQrOrder')) {
        final n = _qrOnlinePending.length;
        actions.add(_SellMoreAction(
          id: 'qr_online_orders',
          icon: Icons.delivery_dining_outlined,
          label: 'Đơn online',
          badge: n > 0 ? (n > 99 ? '99+' : '$n') : null,
          iconColor: const Color(0xFFC2410C),
        ));
      }
    }
    if (!floorCompact) {
      if (!tableMode &&
          (_tab.resourceSessionId ?? '').isNotEmpty &&
          _kitchenNotifyOn) {
        actions.add(_SellMoreAction(
          id: 'kitchen',
          icon: Icons.soup_kitchen_outlined,
          label: 'Báo chế biến',
          iconColor: SboxColors.warningText,
          enabled: !_kitchenSending && !_checkingOut && !_parking,
        ));
      }
      if (_printSettings.showCupLabelManualButton) {
        actions.add(_SellMoreAction(
          id: 'cup_label',
          icon: Icons.sticky_note_2_outlined,
          label: 'In tem ly',
          badge: _cupLabelPendingCount > 0 ? '$_cupLabelPendingCount' : null,
          iconColor: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand400 : Color(0xFF0D9488)),
          enabled: _cupLabelActionEnabled,
        ));
      }
      if (tableMode) {
        actions.add(_SellMoreAction(
          id: 'guests',
          icon: Icons.people_outline,
          label: 'Số khách',
          badge: _tab.tableGuestCount > 0 ? '${_tab.tableGuestCount}' : null,
          enabled: !_tab.draftReadOnly,
        ));
      }
    }
    if (_useFloorAsPrimary) {
      actions.add(_SellMoreAction(
        id: 'booking',
        icon: Icons.calendar_month_outlined,
        label: _bookingLabel,
      ));
    }
    if (_pendingPrintCount == 0) {
      actions.add(const _SellMoreAction(
        id: 'pending_print',
        icon: Icons.receipt_long_outlined,
        label: 'In treo',
      ));
    }
    if (Provider.of<PermissionProvider>(context, listen: false).canPosPay()) {
      actions.add(const _SellMoreAction(
        id: 'open_drawer',
        icon: Icons.lock_open_outlined,
        label: 'Mở két',
      ));
    }
    actions.add(_SellMoreAction(
      id: 'fullscreen',
      icon: _isPosFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
      label: _isPosFullscreen ? 'Thoát full' : 'Toàn màn hình',
    ));
    actions.add(const _SellMoreAction(
      id: 'customer_display',
      icon: Icons.cast_connected_outlined,
      label: 'Màn hình khách',
    ));
    return actions;
  }

  Widget _buildSellMoreButton({
    Color iconColor = Colors.white,
    bool floorCompact = false,
  }) {
    final attention = _sellMoreActions(floorCompact: floorCompact)
        .any((a) => (a.badge ?? '').isNotEmpty);
    return IconButton(
      constraints: _KiotLayout.topBarActionTap,
      tooltip: tr('Chức năng khác'),
      onPressed: () => unawaited(_showSellMoreSheet(floorCompact: floorCompact)),
      icon: Badge(
        isLabelVisible: attention,
        smallSize: 8,
        child: Icon(Icons.more_horiz, size: 26, color: iconColor),
      ),
    );
  }

  Future<void> _showSellMoreSheet({bool floorCompact = false}) async {
    final actions = _sellMoreActions(floorCompact: floorCompact);
    if (actions.isEmpty || !mounted) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: PosTheme.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 10),
                  child: Text(
                    tr('Chức năng'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: PosTheme.textPrimary,
                    ),
                  ),
                ),
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: 4,
                  mainAxisSpacing: 4,
                  crossAxisSpacing: 4,
                  childAspectRatio: 0.88,
                  children: [
                    for (final a in actions)
                      Material(
                        color: a.enabled
                            ? (SboxColors.posApp ? SboxColors.page : Color(0xFFF4F6F8))
                            : const Color(0xFFF8F8F8),
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: a.enabled
                              ? () => Navigator.pop(ctx, a.id)
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 4, vertical: 8),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Badge(
                                  isLabelVisible: (a.badge ?? '').isNotEmpty,
                                  label: Text(tr(a.badge ?? '')),
                                  child: Icon(
                                    a.icon,
                                    size: 26,
                                    color: a.enabled
                                        ? (a.iconColor ?? PosTheme.kiotBlue)
                                        : PosTheme.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  tr(a.label),
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    height: 1.15,
                                    fontWeight: FontWeight.w600,
                                    color: a.enabled
                                        ? PosTheme.textPrimary
                                        : PosTheme.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || picked == null) return;
    await _runSellMoreAction(picked);
  }

  Future<void> _runSellMoreAction(String id) async {
    switch (id) {
      case 'qr_online_orders':
        await _openQrOnlineOrdersScreen();
        break;
      case 'kitchen':
        await _kitchenSendCurrentTable();
        break;
      case 'cup_label':
        await _printPendingCupLabels();
        break;
      case 'price_list':
        await _openMobilePriceListPicker();
        break;
      case 'scan_continuous':
        await _openMobileContinuousScan();
        break;
      case 'guests':
        await _editTableGuestCount();
        break;
      case 'booking':
        await _openBookingCalendar();
        break;
      case 'pending_print':
        _openPendingPrintQueue();
        break;
      case 'open_drawer':
        await _openCashDrawerManual();
        break;
      case 'fullscreen':
        await _togglePosFullscreen();
        break;
      case 'customer_display':
        await _openCustomerDisplay();
        break;
    }
  }

  Widget _invoiceTabChip(int index, {bool onBlue = !SboxColors.posApp}) {
    final active = index == _activeTab;
    final tab = _tabs[index];
    final hasItems = tab.localDirty
        ? tab.cart.isNotEmpty
        : (tab.cart.isNotEmpty || tab.serverLineCount > 0);
    // Chiếm chỗ (kể cả trống) hoặc đang giữ có hàng → cam + khóa.
    final lockedByOther = tab.draftReadOnly;

    Color bg;
    Color borderColor;
    Color textColor;
    if (onBlue) {
      if (active) {
        bg = Colors.white;
        borderColor = Colors.white;
        textColor = _kiotBlue;
      } else if (lockedByOther) {
        bg = const Color(0xFFFDBA74); // cam — máy khác đang giữ + có hàng
        borderColor = const Color(0xFFEA580C);
        textColor = const Color(0xFF7C2D12);
      } else if (hasItems) {
        bg = const Color(0xFFFEF08A); // vàng — có hàng
        borderColor = const Color(0xFFFACC15);
        textColor = const Color(0xFF713F12);
      } else {
        bg = Colors.white.withValues(alpha: 0.2);
        borderColor = Colors.white.withValues(alpha: 0.35);
        textColor = Colors.white;
      }
    } else {
      if (active) {
        bg = PosTheme.kiotBlueLight;
        borderColor = PosTheme.kiotBlue;
        textColor = PosTheme.kiotBlue;
      } else if (lockedByOther) {
        bg = const Color(0xFFFFEDD5);
        borderColor = const Color(0xFFEA580C);
        textColor = const Color(0xFFC2410C);
      } else if (hasItems) {
        bg = const Color(0xFFFEF9C3);
        borderColor = const Color(0xFFEAB308);
        textColor = const Color(0xFFA16207);
      } else {
        bg = SboxColors.slate100;
        borderColor = PosTheme.border;
        textColor = PosTheme.textSecondary;
      }
    }
    final closeColor = onBlue
        ? (active ? SboxColors.slate600 : (hasItems ? const Color(0xFF7C2D12) : Colors.white70))
        : PosTheme.textSecondary;

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(6),
      // Cả ô tab bấm được (trước đây chỉ phần chữ ở giữa — chạm viền / mép trên dưới không ăn).
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          _userTouchedTabs = true;
          _selectTab(index);
        },
        // Giữ lâu trên tab đang mở → đổi tên hóa đơn (hoặc Menu ≡ › Đổi tên hóa đơn).
        // Tab khác: giữ lâu = chọn như chạm — trước đây bấm chậm tay mở hộp đổi tên thay vì chuyển tab.
        onLongPress: () {
          _userTouchedTabs = true;
          if (index != _activeTab) {
            _selectTab(index);
          } else {
            unawaited(_renameTab(index));
          }
        },
        child: Container(
        // Màn cảm ứng (web trên tablet / POS cảm ứng): tab đủ cao để ngón tay bấm trúng.
        height: posIsTouchUi() ? 42 : 32,
        padding: const EdgeInsets.only(left: 8, right: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: borderColor, width: hasItems ? 1.5 : 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: posIsTouchUi() ? 10 : 4, vertical: posIsTouchUi() ? 8 : 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (lockedByOther) ...[
                    const Icon(Icons.lock_outline,
                        size: 12, color: Color(0xFF9A3412)),
                    const SizedBox(width: 4),
                  ] else if (hasItems) ...[
                    Icon(Icons.shopping_bag_outlined,
                        size: 12,
                        color: onBlue
                            ? const Color(0xFF854D0E)
                            : const Color(0xFFA16207)),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    tr(tab.label),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: (active || hasItems)
                          ? FontWeight.w700
                          : FontWeight.normal,
                      color: textColor,
                    ),
                  ),
                ],
              ),
            ),
            if (_tabs.length > 1)
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: posIsTouchUi()
                    ? const BoxConstraints(minWidth: 42, minHeight: 42)
                    : const BoxConstraints(minWidth: 26, minHeight: 26),
                tooltip: tr('Đóng hóa đơn'),
                onPressed: () {
                  // Gọi ngay — không qua InkWell cha (tránh nuốt tap).
                  unawaited(_closeTab(index));
                },
                icon: Icon(Icons.close, size: 16, color: closeColor),
              ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _buildCartPanel({required bool showFooterTotal}) {
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildDraftSyncStatusBar(),
          _buildMissingTimedServiceBanner(),
          Expanded(child: _buildKiotCartList()),
          if (showFooterTotal) _buildCartFooter(),
        ],
      ),
    );
  }

  bool get _missingTimedServiceWarning {
    if (_industrySettings?.enableHourlyBilling != true) return false;
    if (!_tab.isTableBound && (_tab.serviceResourceId ?? '').isEmpty) {
      return false;
    }
    return !_tab.cart.any((l) => l.product.isTimedService);
  }

  Widget _buildMissingTimedServiceBanner() {
    if (!_missingTimedServiceWarning) return const SizedBox.shrink();
    return const PosSellMissingTimedServiceBanner();
  }

  Widget _buildDraftReadOnlyBanner() {
    // Giữ stub — không còn UI «lấy quyền».
    return const SizedBox.shrink();
  }

  Widget _buildDraftSyncStatusBar() {
    return PosSellDraftSyncBar(draftOrderNo: _tab.draftOrderNo);
  }

  Widget _buildCartFooter() {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: _KiotLayout.sidePadding),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: PosTheme.border)),
        color: (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),
      ),
      child: Row(
        children: [
          const Icon(Icons.edit_outlined, size: 16, color: PosTheme.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _tab._noteCtrl,
              readOnly: _tab.draftReadOnly || _tableAttachBusy,
              onTap: posShowSoftKeyboardOnFieldTap,
              decoration: InputDecoration(
                hintText: tr('Ghi chú đơn hàng'),
                isDense: true,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 8),
              ),
              style: const TextStyle(fontSize: 13),
              onChanged: (v) {
                if (_tab.draftReadOnly) return;
                _tab.note = v.trim().isEmpty ? null : v;
              },
              onEditingComplete: () {
                if (_guardReadOnlyEdit()) _scheduleDraftAutosave();
              },
              onSubmitted: (_) {
                if (_guardReadOnlyEdit()) _scheduleDraftAutosave();
              },
            ),
          ),
          Text(tr('${_sellProfile.usesSessionPackages ? 'Tổng tiền' : 'Tổng tiền hàng'} ($_cartItemCount)'),
            style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary),
          ),
          const SizedBox(width: 10),
          Text(
            tr(_moneyFmt.format(_total)),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: _kiotBlue),
          ),
        ],
      ),
    );
  }

  Widget _buildCartHeader() {
    // Nút «Theo phiên» chỉ có nghĩa khi hóa đơn đã báo chế biến ít nhất một lần.
    final hasRounds = _tab.cart.any((l) => l.kitchenSentQty > 0 || l.kitchenRound > 0);
    final byRound = _cartByRound && hasRounds;
    return Container(
      height: _KiotLayout.cartHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: _KiotLayout.sidePadding),
      alignment: Alignment.centerLeft,
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(bottom: BorderSide(color: PosTheme.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              tr('${_sellProfile.catalogColumnLabel} · ${_lineCountText()}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: PosTheme.textSecondary,
              ),
            ),
          ),
          _cartHeaderChip(
            label: 'Sổ tay',
            icon: Icons.menu_book_outlined,
            active: false,
            onTap: () => unawaited(_openQuickSellNotes()),
          ),
          if (hasRounds) const SizedBox(width: 6),
          if (hasRounds)
            Material(
              color: byRound ? PosTheme.kiotBlueLight : Colors.white,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => setState(() => _cartByRound = !byRound),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: byRound ? _kiotBlue : PosTheme.border),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.layers_outlined, size: 15,
                        color: byRound ? _kiotBlue : PosTheme.textSecondary),
                    const SizedBox(width: 4),
                    Text(tr('Theo phiên'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: byRound ? _kiotBlue : PosTheme.textSecondary,
                        )),
                  ]),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Chip nhỏ trên thanh tiêu đề giỏ (Sổ tay, Theo phiên…).
  Widget _cartHeaderChip({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Material(
      color: active ? PosTheme.kiotBlueLight : Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? _kiotBlue : PosTheme.border),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: active ? _kiotBlue : PosTheme.textSecondary),
            const SizedBox(width: 4),
            Text(tr(label),
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: active ? _kiotBlue : PosTheme.textSecondary,
                )),
          ]),
        ),
      ),
    );
  }

  /// Sổ tay bán nhanh: chọn một mục → thêm cả danh sách món vào giỏ (mỗi món một dòng).
  Future<void> _openQuickSellNotes() async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final note = await PosQuickSellNotesSheet.show(
      context,
      api: _api,
      canEdit: perm.canCreate('PosSell') || perm.canEdit('PosSell'),
      cartItems: [
        for (final l in _tab.cart)
          PosQuickSellCartItem(
            productId: l.product.id,
            productName: l.product.name,
            qty: l.qty,
            price: l.product.basePrice,
          ),
      ],
    );
    if (note == null || !mounted || note.items.isEmpty) return;

    final products = await _resolveProductsByIds(
        note.items.map((i) => i.productId).toSet());
    if (!mounted) return;

    var added = 0;
    final missing = <String>[];
    for (final item in note.items) {
      final p = products[item.productId];
      if (p == null) {
        missing.add(item.productName);
        continue;
      }
      await _addPick(
        PosPurchaseLookupPick(product: p),
        mergeIfSame: true,
        addQty: item.qty <= 0 ? 1 : item.qty,
      );
      if (!mounted) return;
      added++;
    }

    if (missing.isNotEmpty) {
      NotificationOverlayManager().showWarning(
        title: tr('Thiếu món'),
        message: tr('Không thêm được: ${missing.join(', ')}'),
      );
    } else if (added > 0) {
      NotificationOverlayManager().showSuccess(
        title: tr('Đã thêm «${note.name}»'),
        message: tr('$added món vào đơn'),
      );
    }
  }

  /// Phiên của từng dòng. Dòng đã báo bếp mà chưa có số phiên (đơn cũ, gọi món qua QR, báo từ máy cũ)
  /// → chia phiên theo phút báo bếp, nối sau các phiên đã biết. 0 = chưa báo chế biến.
  Map<_SellCartLine, int> _effectiveKitchenRounds() {
    final out = <_SellCartLine, int>{};
    var maxKnown = 0;
    final unknown = <_SellCartLine>[];
    for (final l in _tab.cart) {
      if (l.kitchenRound > 0) {
        out[l] = l.kitchenRound;
        maxKnown = math.max(maxKnown, l.kitchenRound);
      } else if (l.kitchenSentQty > 0) {
        unknown.add(l);
      } else {
        out[l] = 0;
      }
    }
    if (unknown.isNotEmpty) {
      int minuteOf(_SellCartLine l) => (l.kitchenSentAt?.millisecondsSinceEpoch ?? 0) ~/ 60000;
      final minutes = unknown.map(minuteOf).toSet().toList()..sort();
      for (final l in unknown) {
        out[l] = maxKnown + 1 + minutes.indexOf(minuteOf(l));
      }
    }
    return out;
  }

  /// Danh sách giỏ gom theo phiên: Phiên 1 → Phiên N → Chưa báo chế biến (theo thứ tự gọi món).
  Widget _buildCartByRoundList() {
    final rounds = _effectiveKitchenRounds();
    final keys = rounds.values.toSet().toList()
      ..sort((a, b) => a == 0 ? 1 : (b == 0 ? -1 : a.compareTo(b)));
    // Gom dòng theo phiên + vị trí dòng một lượt (map) — trước đây mỗi phiên / mỗi tiêu đề / mỗi dòng lại quét cả giỏ
    // (indexOf, where) → O(n²) mỗi lần vẽ giỏ đơn bàn dài.
    final byRound = <int, List<_SellCartLine>>{};
    final indexOfLine = <_SellCartLine, int>{};
    for (var i = 0; i < _tab.cart.length; i++) {
      final l = _tab.cart[i];
      indexOfLine[l] = i;
      final r = rounds[l];
      if (r != null) byRound.putIfAbsent(r, () => []).add(l);
    }
    final items = <Object>[];
    for (final r in keys) {
      items.add(r);
      items.addAll(byRound[r] ?? const <_SellCartLine>[]);
    }
    final timeFmt = DateFormat('HH:mm');
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
          _KiotLayout.sidePadding, 4, _KiotLayout.sidePadding, 12),
      itemCount: items.length,
      itemBuilder: (ctx, i) {
        final it = items[i];
        if (it is int) {
          final lines = byRound[it] ?? const <_SellCartLine>[];
          final total = lines.fold<double>(0, (sum, l) => sum + l.lineTotal);
          final at = lines
              .map((l) => l.kitchenSentAt)
              .whereType<DateTime>()
              .fold<DateTime?>(null, (m, t) => m == null || t.isBefore(m) ? t : m);
          final pending = it == 0;
          final when = at != null ? ' · ${timeFmt.format(at.toLocal())}' : '';
          final title = pending ? 'Chưa báo chế biến' : 'Phiên $it$when';
          final color = pending ? Colors.orange.shade800 : _kiotBlue;
          return Padding(
            padding: EdgeInsets.only(top: i == 0 ? 4 : 12, bottom: 6),
            child: Row(children: [
              Icon(pending ? Icons.schedule_outlined : Icons.soup_kitchen_outlined,
                  size: 15, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(tr('$title · ${lines.length} món'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: color,
                    )),
              ),
              Text(_moneyFmt.format(total),
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            ]),
          );
        }
        final line = it as _SellCartLine;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: RepaintBoundary(
            key: ValueKey(line.rowId),
            child: _buildKiotCartRow(line, indexOfLine[line] ?? _tab.cart.indexOf(line)),
          ),
        );
      },
    );
  }

  Widget _buildKiotCartList({bool showHeader = true}) {
    final Widget body;
    if (_tableAttachBusy && _tab.cart.isEmpty) {
      body = const Center(
        child: CircularProgressIndicator(color: PosTheme.kiotBlue),
      );
    } else if (_tab.cart.isEmpty) {
      body = PosEmptyCartBrand(
        hint: tr(_isSplitBill
            ? 'Hóa đơn tách chưa có món — thêm từ thực đơn hoặc xóa hóa đơn'
            : _sellProfile.emptyCartHint),
        below: _isSplitBill
            ? OutlinedButton.icon(
                onPressed: (_checkingOut || _parking || _splitBillBusy)
                    ? null
                    : () => unawaited(_deleteCurrentSplitBill()),
                icon: const Icon(Icons.delete_outline),
                label: Text(tr('Xóa hóa đơn tách')),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red.shade700,
                  side: BorderSide(color: Colors.red.shade300),
                  minimumSize: const Size(0, 48),
                ),
              )
            : null,
      );
    } else if (_cartByRound &&
        _tab.cart.any((l) => l.kitchenSentQty > 0 || l.kitchenRound > 0)) {
      body = Scrollbar(
        thumbVisibility: _tab.cart.length > 5,
        child: _buildCartByRoundList(),
      );
    } else {
      body = Scrollbar(
            thumbVisibility: _tab.cart.length > 5,
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(
                _KiotLayout.sidePadding,
                8,
                _KiotLayout.sidePadding,
                12,
              ),
              itemCount: _tab.cart.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (ctx, i) {
                final line = _tab.cart[_tab.cart.length - 1 - i];
                return RepaintBoundary(
                  key: ValueKey(line.rowId),
                  child: _buildKiotCartRow(line, _tab.cart.length - 1 - i),
                );
              },
            ),
          );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader) _buildCartHeader(),
        Expanded(child: body),
      ],
    );
  }

  /// Món đã báo bếp: trạng thái từ màn bếp (KDS) — «Đang làm», «Xong» (chờ mang ra, «Xong 1/3» khi xong một phần),
  /// «Đã ra»; bếp chưa nhận / quán không dùng KDS thì «Đã báo bếp» như cũ. Tải lại khi sơ đồ nhận sự kiện bếp.
  String _kitchenPrepLabel(_SellCartLine line) {
    final sent = line.kitchenSentQty;
    final doneQty = line.kitchenDoneQty;
    switch (line.kitchenPrepStatus) {
      case 'done':
        return 'Đã ra';
      case 'ready':
        return 'Xong';
      case 'cooking':
        if (doneQty > 0 && doneQty < sent) {
          return 'Xong ${_qtyFmt.format(doneQty)}/${_qtyFmt.format(sent)}';
        }
        return 'Đang làm';
      default:
        if (doneQty > 0 && doneQty < sent) {
          return 'Xong ${_qtyFmt.format(doneQty)}/${_qtyFmt.format(sent)}';
        }
        return 'Đã báo bếp';
    }
  }

  /// Nhãn «Đã báo bếp» (xanh) / «Chưa báo bếp» hoặc «Mới +N» khi gọi thêm sau lần báo (cam).
  Widget? _kitchenStatusChip(_SellCartLine line) {
    final String label;
    final Color bg;
    final Color fg;
    final IconData icon;
    if (line.kitchenFullySent) {
      label = _kitchenPrepLabel(line);
      bg = SboxColors.successSoft;
      fg = SboxColors.successText;
      icon = switch (line.kitchenPrepStatus) {
        'done' => Icons.done_all,
        'ready' => Icons.room_service_outlined,
        'cooking' => Icons.local_fire_department_outlined,
        _ => Icons.check_circle_outline,
      };
    } else if (line.kitchenHasPending) {
      label = line.kitchenPendingQty <= 0
          ? 'Có bổ sung'
          : line.kitchenSentQty > 0
              ? 'Mới +${_qtyFmt.format(line.kitchenPendingQty)}'
              : 'Chưa báo bếp';
      bg = SboxColors.warningSoft;
      fg = SboxColors.warningText;
      icon = Icons.schedule_outlined;
    } else {
      return null;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: fg),
        const SizedBox(width: 3),
        Text(tr(label), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: fg)),
      ]),
    );
  }

  Widget _buildKiotCartRow(_SellCartLine line, int cartIndex) {
    final isExpanded = _expandedCartRowId == line.rowId;
    final noteExpanded = isExpanded && _expandedCartMode == _CartRowExpand.note;
    final priceExpanded = isExpanded && _expandedCartMode == _CartRowExpand.priceDiscount;
    final sellPerm = context.read<PermissionProvider>();
    final canEditPrice = sellPerm.canPosPriceEdit() || sellPerm.canPosDiscount();
    void openPriceEditor() {
      if (!canEditPrice) {
        NotificationOverlayManager().showError(
          title: tr('Không đủ quyền'),
          message: tr('Cần quyền «Sửa giá khi bán» hoặc «Giảm giá khi bán» — nhờ quản lý tick trong Phân quyền'),
        );
        return;
      }
      unawaited(_openLinePricePopup(line));
    }

    final meta = <Widget>[];
    if (!noteExpanded && line.lineNote != null && line.lineNote!.isNotEmpty) {
      meta.add(Text(
        tr('Ghi chú: ${line.lineNote}'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, height: 1.25, color: _kiotBlue),
      ));
    }
    if (!noteExpanded && line.toppings.isNotEmpty) {
      // Bấm dòng topping → mở lại popup topping (giữ lựa chọn cũ) để thêm tiếp.
      meta.add(InkWell(
        onTap: () => unawaited(_openCartLineToppings(line)),
        child: Text(
          tr('+ ${line.toppings.map((t) => '${posToppingNameWithQty(t.name, t.safeQty)} (+${_moneyFmt.format(t.price * t.safeQty)})').join(', ')}'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, height: 1.25, color: SboxColors.violet),
        ),
      ));
    }
    if (!noteExpanded &&
        line.product.productType == PosProductType.combo &&
        line.product.showComboComponentsOnSell &&
        (line.product.comboLines?.isNotEmpty ?? false)) {
      meta.add(Text(
        tr('+ ${formatComboComponentsSubtitle(line.product.comboLines!, comboQty: line.qty)}'),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, height: 1.25, color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E))),
      ));
    }
    final timerWidget = _lineTimerWidget(line);
    if (timerWidget != null) meta.add(timerWidget);
    if (!priceExpanded && line.manualDiscountAmount > 0) {
      meta.add(Text(
        tr('CK: -${_moneyFmt.format(line.manualDiscountAmount)}'),
        style: TextStyle(fontSize: 12, height: 1.25, color: Colors.red.shade700),
      ));
    }
    if (line.promoDiscount > 0) {
      meta.add(Text(
        tr('${_promoLineLabel(line.promoLabel)}: -${_moneyFmt.format(line.promoDiscount)}'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 12, height: 1.25, color: SboxColors.okSwatch.shade800, fontWeight: FontWeight.w600),
      ));
    }

    // Một hàng: Xóa | Tên | − SL + | ĐVT | Thành tiền (giống app POS cảm ứng).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: noteExpanded || priceExpanded
                  ? _kiotBlue.withOpacity(0.45)
                  : PosTheme.border,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 8, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // Nút xóa món: ô 44×44 + khe bên phải cũng ăn chạm (trước đây ô 36 — chạm lệch ra viền
                    // là trượt, phải bấm lại vài lần).
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _removeLine(cartIndex),
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Material(
                          color: SboxColors.dangerSoft,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            onTap: () => _removeLine(cartIndex),
                            borderRadius: BorderRadius.circular(10),
                            child: const SizedBox(
                              width: 44,
                              height: 44,
                              child: Icon(
                                Icons.delete_rounded,
                                size: 20,
                                color: SboxColors.danger,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () => unawaited(_openLineNotePopup(line)),
                        onLongPress: _lineNeedsStaffPick(line)
                            ? () => unawaited(_assignLineStaff(line))
                            : null,
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                tr(line.product.name),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  height: 1.2,
                                  fontWeight: FontWeight.w600,
                                  color: noteExpanded
                                      ? _kiotBlue
                                      : PosTheme.textPrimary,
                                  decoration: noteExpanded
                                      ? TextDecoration.underline
                                      : TextDecoration.none,
                                  decorationColor: _kiotBlue,
                                ),
                              ),
                              if (_lineNeedsStaffPick(line))
                                InkWell(
                                  onTap: () => unawaited(_assignLineStaff(line)),
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      tr(_staffLabelForLine(line)?.isNotEmpty == true
                                          ? 'NV: ${_staffLabelForLine(line)}'
                                          : 'Chọn NV hoa hồng'),
                                      style: TextStyle(
                                        fontSize: 11,
                                        // Xanh khi đủ người; cam khi chưa gán / combo còn bước trống.
                                        color: _staffFullyAssigned(line)
                                            ? (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E))
                                            : SboxColors.warningText,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              // Trạng thái báo chế biến từng món (trước chỉ có trên thẻ giỏ điện thoại — C20 /
                              // tablet không biết món nào bếp đã nhận).
                              if (_isTableOrderMode && _kitchenNotifyOn)
                                if (_kitchenStatusChip(line) case final chip?)
                                  Padding(padding: const EdgeInsets.only(top: 3), child: chip),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Món có topping: nút topping ngay trên dòng (C20 / tablet) — khỏi mở ghi chú / popup.
                    if (line.product.allowToppings ||
                        line.product.hasToppingGroups ||
                        line.product.toppingOptions.isNotEmpty)
                      Tooltip(
                        message: tr(line.product.hasToppingGroups ? 'Chọn topping' : 'Tùy chọn thêm'),
                        child: InkWell(
                          onTap: () => unawaited(_openCartLineToppings(line)),
                          borderRadius: BorderRadius.circular(10),
                          child: SizedBox(
                            width: 40,
                            height: _KiotLayout.qtyHit,
                            child: Center(
                              child: Badge(
                                isLabelVisible: line.toppings.isNotEmpty,
                                label: Text('${line.toppings.fold<int>(0, (a, t) => a + t.safeQty)}'),
                                backgroundColor: SboxColors.violet,
                                child: const Icon(Icons.add_circle_outline, size: 24, color: SboxColors.violet),
                              ),
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(width: 4),
                    // Cột SL cố định — không lệch theo độ dài tên / tiền.
                    SizedBox(
                      width: _KiotLayout.qtyHit * 2 + 32,
                      height: _KiotLayout.qtyHit,
                      child: Center(child: _qtyControls(line)),
                    ),
                    const SizedBox(width: 4),
                    SizedBox(
                      width: 58,
                      height: _KiotLayout.qtyHit,
                      child: Center(child: _unitDropdown(line)),
                    ),
                    const SizedBox(width: 2),
                    InkWell(
                      onTap: openPriceEditor,
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        width: 80,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  tr(_moneyFmt.format(line.lineTotal)),
                                  maxLines: 1,
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: priceExpanded
                                        ? _kiotBlue
                                        : PosTheme.textPrimary,
                                  ),
                                ),
                              ),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  tr(_moneyFmt.format(line.unitPrice)),
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: canEditPrice
                                        ? _kiotBlue
                                        : SboxColors.slate600,
                                    decoration: priceExpanded
                                        ? TextDecoration.underline
                                        : TextDecoration.none,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(left: 42),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: meta,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _lineDiscountChip(_SellCartLine line, bool isPercent, {VoidCallback? onChanged}) {
    final selected = line.discountIsPercent == isPercent;
    return Material(
      color: selected ? PosTheme.kiotBlueLight : Colors.white,
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        onTap: () {
          _setLineDiscountMode(line, isPercent);
          onChanged?.call();
        },
        borderRadius: BorderRadius.circular(4),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: selected ? _kiotBlue : PosTheme.border),
          ),
          child: Text(
            tr(isPercent ? '%' : 'đ'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: selected ? _kiotBlue : PosTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNormalOrderPanel(PermissionProvider perm, {bool compact = false}) {
    final canPay = perm.canPosPay();

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        border: compact
            ? const Border(top: BorderSide(color: PosTheme.border))
            : const Border(left: BorderSide(color: PosTheme.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildDraftSyncStatusBar(),
                Expanded(child: _buildKiotCartList()),
              ],
            ),
          ),
          Container(
            height: 36,
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: PosTheme.border)),
              color: (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: _KiotLayout.sidePadding),
            child: Row(
              children: [
                const Icon(Icons.edit_outlined, size: 15, color: PosTheme.textSecondary),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: _tab._noteCtrl,
                    readOnly: _tab.draftReadOnly || _tableAttachBusy,
                    onTap: posShowSoftKeyboardOnFieldTap,
                    decoration: InputDecoration(
                      hintText: tr('Ghi chú đơn hàng'),
                      isDense: true,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 4),
                    ),
                    style: const TextStyle(fontSize: 12),
                    onChanged: (v) {
                      if (_tab.draftReadOnly) return;
                      _tab.note = v.trim().isEmpty ? null : v;
                    },
                    onEditingComplete: () {
                      if (_guardReadOnlyEdit()) _scheduleDraftAutosave();
                    },
                    onSubmitted: (_) {
                      if (_guardReadOnlyEdit()) _scheduleDraftAutosave();
                    },
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                _KiotLayout.sidePadding,
                6,
                _KiotLayout.sidePadding,
                4,
              ),
              children: [_buildPaymentSummaryContent()],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              _KiotLayout.sidePadding,
              0,
              _KiotLayout.sidePadding,
              12,
            ),
            child: _buildCheckoutActions(
              canPay: canPay,
              canOrder: perm.canPosOrder(),
              busy: _checkingOut || _parking || _provisionalPrinting,
              onComplete: _checkoutTapped,
              height: compact ? 44 : 48,
              radius: 6,
              completeLabel: 'Thanh toán',
              completeFontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  Widget _unitDropdown(_SellCartLine line) {
    if (line.unitViews.length <= 1) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          tr(line.unitLabel),
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: _kiotBlue,
          ),
        ),
      );
    }
    return Material(
      color: SboxColors.brand50,
      borderRadius: BorderRadius.circular(10),
      child: PopupMenuButton<String>(
        tooltip: tr('Đơn vị'),
        initialValue: line.activeViewKey,
        onSelected: (key) {
          final view = line.unitViews.firstWhere((v) => v.viewKey == key);
          _switchUnit(line, view);
        },
        itemBuilder: (ctx) => line.unitViews
            .map((v) => PopupMenuItem<String>(
                  value: v.viewKey,
                  height: 52,
                  child: Text(
                    tr(v.label),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: v.viewKey == line.activeViewKey
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: _kiotBlue,
                    ),
                  ),
                ))
            .toList(),
        child: SizedBox(
          height: _KiotLayout.qtyHit,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      tr(line.unitLabel),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: _kiotBlue,
                      ),
                    ),
                  ),
                ),
                const Icon(Icons.expand_more_rounded, size: 16, color: _kiotBlue),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSaleTimeTile({
    VoidCallback? onMutate,
    required bool forMobile,
  }) {
    final override = _tab.saleDateOverride;
    final label =
        override == null ? tr('Hiện tại') : _dateFmt.format(override);
    if (forMobile) {
      return _buildMobilePaymentActionTile(
        icon: Icons.schedule_outlined,
        title: 'Thời gian bán',
        value: label,
        onTap: () => unawaited(_pickSaleDateOverride(onMutate: onMutate)),
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      leading: const Icon(Icons.schedule_outlined, size: 20),
      title: Text(tr('Thời gian bán')),
      subtitle: Text(label),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (override != null)
            IconButton(
              tooltip: tr('Dùng giờ hiện tại'),
              icon: const Icon(Icons.restore, size: 18),
              onPressed: () {
                setState(() => _tab.saleDateOverride = null);
                onMutate?.call();
              },
            ),
          const Icon(Icons.edit_calendar_outlined, size: 18),
        ],
      ),
      onTap: () => unawaited(_pickSaleDateOverride(onMutate: onMutate)),
    );
  }

  Future<void> _pickSaleDateOverride({VoidCallback? onMutate}) async {
    final now = DateTime.now();
    final initial = _tab.saleDateOverride ?? now;
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: now.subtract(const Duration(days: 366)),
      lastDate: now.add(const Duration(days: 1)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;
    setState(() {
      _tab.saleDateOverride = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
    onMutate?.call();
  }

  /// [showPriceList] false: ô Bảng giá đã nằm ở cột giỏ hàng (màn thanh toán tablet ngang).
  /// [wideLayout]: Giảm giá + voucher chung một hàng, nút phương thức thấp — đủ chỗ hiện số tiền
  /// và tiền thối mà không phải cuộn.
  /// Ô Bảng giá màn rộng: chạm → menu thả ngay dưới ô (trước đây bảng trượt từ đáy màn lên).
  Widget _buildPriceListTile({VoidCallback? onMutate}) {
    return Builder(
      builder: (tileCtx) => InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () async {
              await _openPriceListMenu(tileCtx, onMutate: onMutate);
              if (mounted) setState(() {});
              onMutate?.call();
            },
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: tr('Bảng giá'),
                isDense: true,
                prefixIcon: const Icon(Icons.sell_outlined, size: 18),
                suffixIcon: const Icon(Icons.expand_more_rounded, size: 18),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              ),
              child: Text(
                tr(_tab.priceListLabel),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ),
    );
  }

  Future<void> _openPriceListMenu(BuildContext anchor, {VoidCallback? onMutate}) async {
    if (_priceLists.isEmpty) await _loadPriceLists();
    if (!mounted || !anchor.mounted) return;
    final options = _priceLists.isNotEmpty
        ? _priceLists
        : [PosPriceList(id: '', name: 'Bảng giá chung')];
    final box = anchor.findRenderObject() as RenderBox;
    final overlay = Overlay.of(anchor).context.findRenderObject() as RenderBox;
    final topLeft = box.localToGlobal(Offset(0, box.size.height + 4), ancestor: overlay);
    final canSetup =
        Provider.of<PermissionProvider>(context, listen: false).canEdit('PosProducts');
    const setupKey = '__setup__';
    const generalKey = '__general__';
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        topLeft.dx,
        topLeft.dy,
        overlay.size.width - topLeft.dx - box.size.width,
        0,
      ),
      constraints: BoxConstraints(minWidth: box.size.width, maxWidth: box.size.width),
      items: [
        for (final pl in options)
          PopupMenuItem<String>(
            value: pl.id.isEmpty ? generalKey : pl.id,
            child: Row(children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr(pl.name), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                    if (pl.isDefault || pl.validFrom != null || pl.validTo != null)
                      Text(
                        tr([
                          if (pl.isDefault) 'Mặc định',
                          if (pl.validFrom != null || pl.validTo != null)
                            '${pl.validFrom != null ? DateFormat('dd/MM').format(pl.validFrom!) : '…'}'
                                '→${pl.validTo != null ? DateFormat('dd/MM').format(pl.validTo!) : '…'}',
                        ].join(' · ')),
                        style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                      ),
                  ],
                ),
              ),
              if (_tab.priceListId == pl.id ||
                  (_tab.priceListId == null && _tab.priceListLabel == pl.name))
                const Icon(Icons.check, color: _kiotBlue, size: 20),
            ]),
          ),
        if (canSetup) ...[
          const PopupMenuDivider(),
          PopupMenuItem<String>(
            value: setupKey,
            child: Row(children: [
              const Icon(Icons.settings_outlined, size: 18, color: _kiotBlue),
              const SizedBox(width: 8),
              Text(tr('Thiết lập bảng giá'), style: const TextStyle(color: _kiotBlue)),
            ]),
          ),
        ],
      ],
    );
    if (picked == null || !mounted) return;
    if (picked == setupKey) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => PosHubScope.pushed(child: const PosPriceListsScreen())));
      if (!mounted) return;
      _priceOverrideCache.clear();
      await _loadPriceLists();
      return;
    }
    final pl = options.firstWhere((o) => (o.id.isEmpty ? generalKey : o.id) == picked);
    if (pl.id.isNotEmpty) {
      await _selectPriceList(pl, onMutate: onMutate);
    } else {
      await _clearPriceListSelection(label: pl.name, onMutate: onMutate);
    }
  }

  Widget _buildVoucherRow({VoidCallback? onMutate}) {
    return Row(
          children: [
            Expanded(
              child: TextField(
                controller: _tab._voucherCtrl,
                decoration: InputDecoration(
                  hintText: tr('Mã voucher'),
                  isDense: true,
                  prefixIcon: const Icon(Icons.confirmation_number_outlined, size: 18),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                ),
                style: const TextStyle(fontSize: 12),
                textCapitalization: TextCapitalization.characters,
                onSubmitted: (_) => _applyVoucher(onMutate: onMutate),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: _tab._voucherValidating ? null : () => _applyVoucher(onMutate: onMutate),
              child: _tab._voucherValidating
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(tr('Áp dụng'), style: TextStyle(fontSize: 12)),
            ),
          ],
        );
  }

  /// Màn rộng: Giảm giá đơn và Mã voucher chung một hàng (cả hai là khoản giảm).
  Widget _discountVoucherRow({
    required bool wide,
    VoidCallback? onMutate,
    required Widget discount,
  }) {
    if (!wide) return discount;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: discount),
        const SizedBox(width: 16),
        Expanded(child: _buildVoucherRow(onMutate: onMutate)),
      ],
    );
  }

  Widget _buildPaymentSummaryContent({
    bool forMobilePayment = false,
    VoidCallback? onMutate,
    bool showPriceList = true,
    bool wideLayout = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_industrySettings?.allowEditSaleTime == true) ...[
          _buildSaleTimeTile(
            onMutate: onMutate,
            forMobile: forMobilePayment,
          ),
          SizedBox(height: forMobilePayment ? 8 : 10),
        ],
        if (!forMobilePayment) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: PosImeAwareFocus(
                  child: TextField(
                  controller: _tab._customerSearchCtrl,
                  focusNode: _customerSearchFocus,
                  readOnly: !_canViewCustomers,
                  decoration: InputDecoration(
                    hintText: _canViewCustomers
                        ? tr('Tìm khách hàng (F4)')
                        : tr('Khách lẻ — chưa có quyền xem khách hàng'),
                    isDense: true,
                    prefixIcon: const Icon(Icons.person_search_outlined, size: 22),
                    suffixIcon: (_tab.customer != null ||
                            !_isWalkInCustomerQuery(_tab._customerSearchCtrl.text))
                        ? IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () => setState(() {
                              _customerSearchDebounce?.cancel();
                              _customerSearchSeq++;
                              _tab.customer = null;
                              _tab._customerSearchCtrl.text =
                                  kPosWalkInCustomerLabel;
                              _customerSuggestions = [];
                              _tab.pointsToRedeem = 0;
                              _tab.pointsDiscount = 0;
                              _tab._pointsCtrl.clear();
                            }),
                          )
                        : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                  ),
                  style: const TextStyle(fontSize: 12),
                  onTap: () {
                    posShowSoftKeyboardOnFieldTap();
                    if (_tab.customer == null &&
                        _isWalkInCustomerQuery(_tab._customerSearchCtrl.text)) {
                      _tab._customerSearchCtrl.selection = TextSelection(
                        baseOffset: 0,
                        extentOffset: _tab._customerSearchCtrl.text.length,
                      );
                    }
                  },
                  onChanged: _onCustomerSearchChanged,
                ),
                ),
              ),
              if (_tab.customer != null)
                IconButton(
                  tooltip: tr('Lịch sử mua hàng'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: posIsTouchUi()
                      ? const BoxConstraints(minWidth: 44, minHeight: 44)
                      : const BoxConstraints(minWidth: 32, minHeight: 32),
                  icon: const Icon(Icons.receipt_long_outlined, size: 20, color: _kiotBlue),
                  onPressed: () => _openPurchaseHistory(_tab.customer!),
                ),
              if (_tab.customer != null)
                IconButton(
                  tooltip: tr('Gói buổi / dịch vụ'),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: posIsTouchUi()
                      ? const BoxConstraints(minWidth: 44, minHeight: 44)
                      : const BoxConstraints(minWidth: 32, minHeight: 32),
                  icon: const Icon(Icons.history, size: 20, color: _kiotBlue),
                  onPressed: _openSessionRedeem,
                ),
              if (_canAddCustomers)
              IconButton(
                tooltip: tr('Thêm khách hàng'),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: posIsTouchUi()
                    ? const BoxConstraints(minWidth: 44, minHeight: 44)
                    : const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: const Icon(Icons.person_add_outlined, size: 20, color: _kiotBlue),
                onPressed: _openAddCustomer,
              ),
            ],
          ),
          _buildCustomerDebtBanner(),
          if (_customerSuggestions.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 4),
              constraints: const BoxConstraints(maxHeight: 120),
              decoration: BoxDecoration(
                border: Border.all(color: PosTheme.border),
                borderRadius: BorderRadius.circular(6),
              ),
              child: ListView(
                shrinkWrap: true,
                children: _customerSuggestions
                    .map((c) => ListTile(
                          dense: true,
                          title: Text(tr(c.name), style: const TextStyle(fontSize: 13)),
                          subtitle: Text.rich(
                            TextSpan(children: [
                              TextSpan(
                                  text: tr([c.phone, c.customerCode]
                                      .where((e) => e != null && e.isNotEmpty)
                                      .join(' · '))),
                              if (c.currentDebt > 0)
                                TextSpan(
                                  text: tr(' · nợ ${_moneyFmt.format(c.currentDebt)} đ'),
                                  style: const TextStyle(
                                      color: SboxColors.dangerText, fontWeight: FontWeight.w700),
                                ),
                            ]),
                            style: const TextStyle(fontSize: 11),
                          ),
                          trailing: IconButton(
                            tooltip: tr('Lịch sử mua hàng'),
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.receipt_long_outlined, size: 18, color: _kiotBlue),
                            onPressed: () => _openPurchaseHistory(c),
                          ),
                          onTap: () => _selectCustomer(c),
                        ))
                    .toList(),
              ),
            ),
        ],
        _buildSessionPackPreview(),
        // Màn rộng (T1, tablet ngang, web): trước đây chỉ khung thanh toán điện thoại có chọn bảng giá.
        if (!forMobilePayment && showPriceList) ...[
          const SizedBox(height: 6),
          _buildPriceListTile(onMutate: onMutate),
        ],
        // Bỏ ô «Người bán»: tài khoản nào thanh toán thì đơn ghi cho tài khoản đó (không chọn người
        // khác). Nhân viên làm dịch vụ (hoa hồng) gán ở từng dòng trong giỏ.
        const SizedBox(height: 6),
        _summaryRow('${_sellProfile.usesSessionPackages ? 'Tổng tiền' : 'Tổng tiền hàng'} ($_cartItemCount)', _moneyFmt.format(_subTotal)),
        if (_manualLineDiscountTotal > 0) ...[
          const SizedBox(height: 2),
          _summaryRow('Chiết khấu SP', '-${_moneyFmt.format(_manualLineDiscountTotal)}'),
        ],
        ..._promoSummaryWidgets(),
        const SizedBox(height: 6),
        _discountVoucherRow(
          wide: wideLayout,
          onMutate: onMutate,
          discount: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 82,
              child: Text(tr('Giảm giá'), style: TextStyle(fontSize: 12)),
            ),
            _discountModeChip('%', true, onMutate: onMutate),
            const SizedBox(width: 4),
            _discountModeChip('đ', false, onMutate: onMutate),
            const SizedBox(width: 8),
            Expanded(
              child: PosNoSoftKeyboardField(
                controller: _tab._discountCtrl,
                enabled: !_tab.draftReadOnly && context.read<PermissionProvider>().canPosDiscount(),
                // Số nguyên: _parseMoneyInput bỏ dấu chấm — «12.5» trước đây thành 125.
                allowDecimal: false,
                textAlign: TextAlign.right,
                keypadTitle: 'Giảm giá đơn',
                // Chọn nhanh ngay trên bàn phím: % (bấm là chọn) hoặc mệnh giá cộng dồn như tiền khách đưa.
                quickPercents: _tab.discountIsPercent ? kPosDiscountPresets : null,
                offerCashNotes: !_tab.discountIsPercent,
                decoration: InputDecoration(
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white,
                  suffixText: tr(_tab.discountIsPercent ? '%' : 'đ'),
                  border: const OutlineInputBorder(),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                ),
                style: const TextStyle(fontSize: 13),
                onOpen: () {
                  if (_orderDiscountPresetsVisible) return;
                  _orderDiscountPresetsVisible = true;
                  if (onMutate != null) {
                    onMutate();
                  } else {
                    setState(() {});
                  }
                },
                onChanged: (v) => _onDiscountInputChanged(v, onMutate: onMutate),
                onSubmitted: (_) => _scheduleDraftAutosave(),
              ),
            ),
          ],
        ),
        ),
        // Chọn nhanh % / mệnh giá đã nằm trên bàn phím số (mọi cỡ màn) — trước đây màn hẹp còn lặp
        // thêm lưới chip dưới ô, bấm chip lại nhảy con trỏ sang ô «Mã voucher».
        if (_tab.discount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(tr('Chiết khấu đơn: -${_moneyFmt.format(_tab.discount)}'),
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 12, color: Colors.red.shade700),
            ),
          ),
        if (_storeSettings.enableSurcharge) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 82,
                child: Text(tr(_storeSettings.surchargeDisplayName),
                    style: TextStyle(fontSize: 12)),
              ),
              _surchargeModeChip('%', true, onMutate: onMutate),
              const SizedBox(width: 4),
              _surchargeModeChip('đ', false, onMutate: onMutate),
              const SizedBox(width: 8),
              Expanded(
                child: PosNoSoftKeyboardField(
                  controller: _tab._surchargeCtrl,
                  enabled: !_tab.draftReadOnly,
                  // Số nguyên như ô giảm giá đơn: _parseMoneyInput bỏ dấu chấm/phẩy («1,5» trước thành 15), và
                  // bàn phím số ở chế độ thập phân không nhóm nghìn.
                  allowDecimal: false,
                  textAlign: TextAlign.right,
                  keypadTitle: _storeSettings.surchargeDisplayName,
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                    suffixText: tr(_tab.surchargeIsPercent ? '%' : 'đ'),
                    border: const OutlineInputBorder(),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  ),
                  style: const TextStyle(fontSize: 13),
                  onChanged: (v) =>
                      _onSurchargeInputChanged(v, onMutate: onMutate),
                  onSubmitted: (_) => _scheduleDraftAutosave(),
                ),
              ),
            ],
          ),
          if (_tab.surchargeAmount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                tr('${_storeSettings.surchargeDisplayName}: +${_moneyFmt.format(_tab.surchargeAmount)}'),
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
              ),
            ),
        ],
        if (_storeSettings.enableDeliveryFee) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 82,
                child: Text(tr('Phí GH'), style: TextStyle(fontSize: 12)),
              ),
              Expanded(
                child: PosNoSoftKeyboardField(
                  controller: _tab._deliveryFeeCtrl,
                  enabled: !_tab.draftReadOnly,
                  allowDecimal: false,
                  textAlign: TextAlign.right,
                  keypadTitle: 'Phí giao hàng',
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                    suffixText: tr('đ'),
                    border: const OutlineInputBorder(),
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  ),
                  style: const TextStyle(fontSize: 13),
                  onChanged: (v) =>
                      _onDeliveryFeeInputChanged(v, onMutate: onMutate),
                  onSubmitted: (_) => _scheduleDraftAutosave(),
                ),
              ),
            ],
          ),
        ],
        if (_sellMode == _SellMode.delivery) ...[
          const SizedBox(height: 12),
          Text(tr('Giao hàng'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          TextField(
            controller: _tab._deliveryPhoneCtrl,
            decoration: InputDecoration(
              hintText: tr('SĐT người nhận'),
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
            onChanged: (v) => _tab.deliveryPhone = v.trim().isEmpty ? null : v.trim(),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _tab._deliveryAddressCtrl,
            decoration: InputDecoration(
              hintText: tr('Địa chỉ giao hàng'),
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
            maxLines: 2,
            onChanged: (v) => _tab.deliveryAddress = v.trim().isEmpty ? null : v.trim(),
          ),
          const SizedBox(height: 6),
          VnAdminAddressFields(
            provinceCtrl: _tab._deliveryProvinceCtrl,
            wardCtrl: _tab._deliveryWardCtrl,
            dense: true,
            onChanged: () {
              _tab.deliveryProvince =
                  _tab._deliveryProvinceCtrl.text.trim().isEmpty
                      ? null
                      : _tab._deliveryProvinceCtrl.text.trim();
              _tab.deliveryWard = _tab._deliveryWardCtrl.text.trim().isEmpty
                  ? null
                  : _tab._deliveryWardCtrl.text.trim();
              // Cấu trúc hành chính mới: không còn quận/huyện riêng.
              _tab.deliveryDistrict = null;
              _tab._deliveryDistrictCtrl.clear();
              onMutate?.call();
            },
          ),
          const SizedBox(height: 6),
          if (_enabledShippingCarriers.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                tr('Chưa bật đơn vị giao hàng — Thiết lập → Đơn vị giao hàng'),
                style: TextStyle(fontSize: 12, color: Colors.orange.shade800),
              ),
            )
          else
            DropdownButtonFormField<String>(
              value: () {
                final cur = _shippingCarrierCodeOrNull(_tab.deliveryPartner);
                if (cur == null) return null;
                final hit = _enabledShippingCarriers.any(
                    (e) => e.key.toLowerCase() == cur.toLowerCase());
                return hit ? cur : null;
              }(),
              isExpanded: true,
              decoration: InputDecoration(
                hintText: tr('Đối tác giao hàng'),
                isDense: true,
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: [
                for (final e in _enabledShippingCarriers)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) {
                setState(() {
                  _tab.deliveryPartner = v;
                  _tab._deliveryPartnerCtrl.text = v ?? '';
                });
                onMutate?.call();
              },
            ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _quotingShipFee || _enabledShippingCarriers.isEmpty
                  ? null
                  : () => _quoteDeliveryFee(onMutate: onMutate),
              icon: _quotingShipFee
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.local_shipping_outlined, size: 18),
              label: Text(tr('Ước tính phí ship')),
            ),
          ),
        ],
        const SizedBox(height: 8),
        // Giá đã gồm thuế → không hiện hàng thuế trên thanh toán.
        if (_storeSettings.taxMode == PosSellTaxMode.orderTotal) ...[
          Text(tr('Thuế VAT'),
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _vatRateChip('KCT', exempt: true, onMutate: onMutate),
              _vatRateChip('0%', rate: 0, onMutate: onMutate),
              _vatRateChip('5%', rate: 5, onMutate: onMutate),
              _vatRateChip('8%', rate: 8, onMutate: onMutate),
              _vatRateChip('10%', rate: 10, onMutate: onMutate),
            ],
          ),
          if (_tab.vatExempt)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(tr('Không chịu thuế GTGT'),
                style: TextStyle(fontSize: 11, color: SboxColors.slate600),
              ),
            )
          else if (_vatAmount > 0) ...[
            const SizedBox(height: 4),
            _summaryRow('Tiền hàng', _moneyFmt.format(_total)),
            _summaryRow(
              'VAT (${_tab.vatRate.toStringAsFixed(_tab.vatRate % 1 == 0 ? 0 : 1)}%)',
              _moneyFmt.format(_vatAmount),
            ),
          ],
        ] else if (_storeSettings.taxMode == PosSellTaxMode.perItem) ...[
          Text(tr('Thuế VAT theo từng mặt hàng (thiết lập trên hàng hóa)'),
            style: TextStyle(fontSize: 11, color: SboxColors.slate600),
          ),
          if (_vatAmount > 0) ...[
            const SizedBox(height: 4),
            _summaryRow('VAT', _moneyFmt.format(_vatAmount)),
          ],
        ],
        if (!wideLayout) ...[
          const SizedBox(height: 8),
          _buildVoucherRow(onMutate: onMutate),
        ],
        if (_tab.voucherDiscount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _summaryRow(
              'Voucher${_tab.voucherName != null ? ' (${_tab.voucherName})' : ''}',
              '-${_moneyFmt.format(_tab.voucherDiscount)}',
            ),
          ),
        if (_tab.customer != null &&
            _loyaltyRates.canRedeem &&
            _tab.customer!.pointBalance > 0) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: PosNoSoftKeyboardField(
                  controller: _tab._pointsCtrl,
                  allowDecimal: false,
                  keypadTitle: 'Đổi điểm',
                  decoration: InputDecoration(
                    hintText: tr(
                        'Đổi điểm (có ${_moneyFmt.format(_tab.customer!.pointBalance)} · 1đ = ${_moneyFmt.format(_loyaltyRates.redeemValue)} đ)'),
                    isDense: true,
                    prefixIcon: const Icon(Icons.stars_outlined, size: 18),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                  ),
                  style: const TextStyle(fontSize: 12),
                  onChanged: (_) {
                    _recalcPointsDiscount(onMutate: onMutate);
                    _syncPaidAmount();
                  },
                ),
              ),
            ],
          ),
        ],
        if (_tab.pointsDiscount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _summaryRow(
              'Đổi ${_moneyFmt.format(_tab.pointsToRedeem)} điểm',
              '-${_moneyFmt.format(_tab.pointsDiscount)}',
            ),
          ),
        if (_tab.customer != null && _loyaltyRates.enabled) ...[
          Builder(builder: (_) {
            final after = (_total - _tab.voucherDiscount - _tab.pointsDiscount)
                .clamp(0.0, double.infinity);
            final pts = _loyaltyRates.earnPointsForLines(after, [
              for (final l in _tab.cart) (lineTotal: l.lineTotal, percent: l.product.loyaltyPercent),
            ]);
            if (pts <= 0) return const SizedBox.shrink();
            final hasPct = _tab.cart.any((l) => (l.product.loyaltyPercent ?? 0) > 0);
            return Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                hasPct
                    ? tr('Sẽ tích ${pts.toStringAsFixed(0)} điểm ≈ ${_moneyFmt.format(pts * _loyaltyRates.redeemValue)} đ cho lần mua sau')
                    : tr('Sẽ tích ${pts.toStringAsFixed(0)} điểm (mỗi ${_moneyFmt.format(_loyaltyRates.earnPerAmount)} đ → 1 điểm)'),
                style: const TextStyle(fontSize: 11, color: SboxColors.success),
              ),
            );
          }),
        ],
        const SizedBox(height: 6),
        if (_tab.reservationDepositApplied > 0)
          _summaryRow(
            'Cọc đặt bàn',
            '-${_moneyFmt.format(_tab.reservationDepositApplied)}',
          ),
        _summaryRow(
          'Khách cần trả',
          _moneyFmt.format(_amountAfterDeposit),
          bold: true,
          blue: true,
        ),
        if (_tab.customer != null && _customerDebtOf(_tab.customer!) > 0) ...[
          const SizedBox(height: 4),
          _summaryRow('Nợ cũ KH', _moneyFmt.format(_customerDebtOf(_tab.customer!))),
          if (Provider.of<PermissionProvider>(context, listen: false).canEdit('PosCustomers'))
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              visualDensity: VisualDensity.compact,
              title: Text(tr('Thu luôn nợ cũ sau khi thanh toán'), style: const TextStyle(fontSize: 12.5)),
              value: _collectOldDebtAfterPay,
              onChanged: (v) {
                _collectOldDebtAfterPay = v == true;
                // Số khách cần đưa = đơn + nợ cũ (bỏ tick → về số của đơn).
                _applyPayQuickMode(_payQuickMode == 'debt' ? 'cash' : _payQuickMode, onMutate: onMutate);
              },
            ),
          if (_oldDebtToCollect > 0)
            _summaryRow(
              'Tổng cần thu (đơn + nợ cũ)',
              _moneyFmt.format(_amountAfterDeposit + _oldDebtToCollect),
              bold: true,
              blue: true,
            ),
        ],
        const SizedBox(height: 6),
        _buildPaymentQuickPicks(
          onMutate: onMutate,
          compact: wideLayout,
        ),
        const SizedBox(height: 6),
        _buildPaymentSplits(
          onMutate: onMutate,
          forMobile: forMobilePayment,
        ),
        _buildVietQrPaymentSection(
          compact: forMobilePayment,
          onMutate: onMutate,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          // Khách đưa dư (có tiền thối) → gọi đúng là «Khách đưa»; «Tổng thanh toán» 200.000 cho đơn
          // 140.000 dễ bị hiểu là doanh thu.
          child: _summaryRow(
            _changeAmount > 0 ? 'Khách đưa' : 'Tổng thanh toán',
            _moneyFmt.format(_effectivePaidAmount),
            bold: true,
          ),
        ),
        if (_oldDebtCollected > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _summaryRow('Trừ vào nợ cũ', _moneyFmt.format(_oldDebtCollected)),
          ),
        if (_changeAmount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            // Số thu ngân phải thối lại — đậm, xanh như «Nợ đơn này» (trước đây chữ thường, dễ bỏ sót).
            child: _summaryRow('Tiền trả khách', _moneyFmt.format(_changeAmount),
                bold: true, blue: true, labelSize: 16),
          ),
        if (_dueAmount > 0) _debtNoteBox(),
        if (_dueAmount > 0) ...[
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _summaryRow('Nợ đơn này', _moneyFmt.format(_dueAmount),
                bold: true, blue: true),
          ),
          if (_tab.customer != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _summaryRow(
                'Tổng nợ sau đơn',
                _moneyFmt.format(_customerDebtOf(_tab.customer!) + _dueAmount - _oldDebtCollected),
              ),
            ),
        ],
      ],
    );
  }

  Widget _vatRateChip(
    String label, {
    double rate = 0,
    bool exempt = false,
    VoidCallback? onMutate,
  }) {
    final selected = exempt ? _tab.vatExempt : (!_tab.vatExempt && _tab.vatRate == rate);
    return Material(
      color: selected ? PosTheme.kiotBlueLight : Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: () {
          setState(() {
            if (exempt) {
              _tab.vatExempt = true;
            } else {
              _tab.vatExempt = false;
              _tab.vatRate = rate;
            }
            if (!_tab.paidManuallyEdited && !_tab.paymentsManuallyEdited) {
              _syncPaidAmount();
            } else {
              _recalcTotals();
              _resyncMixedAutoTransfer();
            }
          });
          _notifyPaymentUi(onMutate);
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected ? _kiotBlue : PosTheme.border),
          ),
          child: Text(
            tr(label),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: selected ? _kiotBlue : PosTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  String? get _transferSourceKey {
    final preferTingee =
        PosPaymentGatewayApi.preferTingee(_paymentGatewaySettings);
    if (preferTingee) {
      for (final s in _paymentSources) {
        if (s.key == 'tingee') return s.key;
      }
    } else {
      // Loa MoMo bật tự xác nhận → chuyển khoản mặc định qua loa (tiền về tự chốt đơn).
      if (_loaMomoAutoConfirm) {
        for (final s in _paymentSources) {
          if (s.key == _PosPaymentSource.momoLoaKey) return s.key;
        }
      }
      for (final s in _paymentSources) {
        if (s.key.startsWith('vietqr_')) return s.key;
      }
    }
    for (final s in _paymentSources) {
      if (s.key != _PosPaymentSource.cashKey) return s.key;
    }
    return null;
  }

  /// «Tiền mặt + CK»: dòng CK máy tự điền (thu ngân chưa gõ số CK) luôn = phần còn lại sau tiền mặt. Gọi khi tổng
  /// đổi (giảm giá, phụ thu, VAT, thêm hàng) — trước đây cả 2 dòng đứng yên: báo «Đơn còn thiếu» hoặc QR đòi dư rồi
  /// thối tiền mặt. Trả true nếu đã chỉnh.
  bool _resyncMixedAutoTransfer() {
    final lines = _tab.paymentLines;
    if (lines.length < 2 || _payQuickMode != 'mixed') return false;
    final cash = lines[0];
    final bank = lines[1];
    if (cash.sourceKey != _PosPaymentSource.cashKey || bank.sourceKey == _PosPaymentSource.cashKey) return false;
    if (bank.typedByUser) return false;
    final due = (_grandTotal - _tab.reservationDepositApplied).clamp(0.0, double.infinity) + _oldDebtToCollect;
    var others = cash.amount;
    for (var i = 2; i < lines.length; i++) {
      others += lines[i].amount;
    }
    final rest = (due - others).clamp(0.0, due).toDouble();
    bank.amount = rest;
    bank.amountCtrl.text = rest > 0 ? _moneyFmt.format(rest) : '';
    _tab.paidAmount = _effectivePaidAmount;
    _tab._paidCtrl.text = _moneyFmt.format(_tab.paidAmount);
    return true;
  }

  String get _payQuickMode {
    if (_tab.payOnDebt && _tab.paymentLines.every((l) => l.amount <= 0)) return 'debt';
    final keys = _tab.paymentLines.map((l) => l.sourceKey).toSet();
    final hasCash = keys.contains(_PosPaymentSource.cashKey);
    final hasBank = keys.any((k) => k != _PosPaymentSource.cashKey);
    if (hasCash && hasBank) return 'mixed';
    if (hasBank) return 'transfer';
    return 'cash';
  }

  _SellPaymentLine _payLine(String key, double amount) {
    final line = _SellPaymentLine(sourceKey: key);
    line.amount = amount;
    line.amountCtrl.text = amount > 0 ? _moneyFmt.format(amount) : '';
    return line;
  }

  void _applyPayQuickMode(String mode, {VoidCallback? onMutate}) {
    if (mode == 'debt' && _tab.customer == null) {
      NotificationOverlayManager().showWarning(
        title: 'Chưa chọn khách',
        message: tr('Chọn khách hàng trước khi ghi nợ — khách lẻ không theo dõi được công nợ.'),
      );
      return;
    }
    final due = (_grandTotal - _tab.reservationDepositApplied)
            .clamp(0.0, double.infinity) +
        (mode == 'debt' ? 0 : _oldDebtToCollect);
    final bankKey = _transferSourceKey;
    setState(() {
      // Chọn nhanh Tiền mặt / CK / Ghi nợ là một dòng = số cần trả, máy tự điền — không phải thu ngân gõ tay.
      // Trước đây đặt «chỉnh tay» cho mọi chế độ: chọn CK rồi giảm giá thì dòng CK + mã QR vẫn đòi số cũ
      // (khách quét chuyển dư, thu ngân thối tiền mặt). Chỉ «Tiền mặt + CK» là thu ngân sẽ tự chia.
      _tab.paymentsManuallyEdited = mode == 'mixed';
      _tab.paidManuallyEdited = false;
      _tab.payOnDebt = mode == 'debt';
      if (mode == 'debt') _collectOldDebtAfterPay = false;
      for (final p in _tab.paymentLines) {
        p.dispose();
      }
      _tab.paymentLines.clear();
      // Chọn CK (kể cả sau khi đã thu gọn) → QR nổi lên lại cho khách quét.
      if (mode == 'transfer' || mode == 'mixed') _paymentQrOverlayDismissed = false;
      if (mode == 'transfer' && bankKey != null) {
        _tab.paymentLines.add(_payLine(bankKey, due));
      } else if (mode == 'mixed' && bankKey != null) {
        _tab.paymentLines.add(_payLine(_PosPaymentSource.cashKey, 0));
        _tab.paymentLines.add(_payLine(bankKey, due));
      } else if (mode == 'debt') {
        _tab.paymentLines.add(_payLine(_PosPaymentSource.cashKey, 0));
      } else {
        _tab.paymentLines.add(_payLine(_PosPaymentSource.cashKey, due));
      }
    });
    _notifyPaymentUi(onMutate);
  }

  /// Ghi chú khi đơn thu chưa đủ: phần thiếu ghi công nợ khách (hoặc nhắc chọn khách).
  Widget _debtNoteBox() {
    final c = _tab.customer;
    final paid = _effectivePaidAmount;
    final how = paid <= 0.5
        ? 'Khách chưa trả — ghi công nợ toàn bộ ${_moneyFmt.format(_dueAmount)} đ'
        : 'Khách trả ${_moneyFmt.format(paid)} đ (${_paymentLinesLabel()}), ghi công nợ ${_moneyFmt.format(_dueAmount)} đ';
    final warn = c == null;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: warn ? SboxColors.dangerSoft : SboxColors.warningSoft,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: warn ? SboxColors.danger : SboxColors.warning),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(warn ? Icons.error_outline : Icons.edit_note, size: 18, color: warn ? SboxColors.danger : SboxColors.warningText),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            tr(warn
                ? 'Đơn còn thiếu ${_moneyFmt.format(_dueAmount)} đ — chọn khách hàng để ghi công nợ (khách lẻ không ghi nợ được).'
                : '$how cho «${c.name}». Hóa đơn ghi «Công nợ» và số còn nợ.'),
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: warn ? SboxColors.dangerText : SboxColors.warningText),
          ),
        ),
      ]),
    );
  }

  String _paymentLinesLabel() {
    final names = _tab.paymentLines
        .where((l) => l.amount > 0)
        .map((l) => _sourceByKey(l.sourceKey).methodLabel)
        .toSet();
    return names.isEmpty ? 'Tiền mặt' : names.join(' + ');
  }

  /// [compact]: biểu tượng nhỏ cạnh chữ, ô thấp (~44 thay vì ~76) — màn thanh toán tablet ngang.
  Widget _buildPaymentQuickPicks({VoidCallback? onMutate, bool compact = false}) {
    final mode = _payQuickMode;
    final hasBank = _transferSourceKey != null;
    Widget btn(String id, String label, IconData icon) {
      final selected = mode == id;
      // Ghi nợ cần chọn khách — vai trò không có quyền khách hàng không chọn được khách: khóa, ghi lý do.
      final debtLocked = id == 'debt' && !_canViewCustomers && _tab.customer == null;
      final enabled = id == 'cash' || (id == 'debt' && !debtLocked) || hasBank;
      return Expanded(
        child: Padding(
          padding: EdgeInsets.only(right: id == 'debt' ? 0 : 6),
          child: Material(
            color: !enabled
                ? SboxColors.slate100
                : selected
                    ? _kiotBlue
                    : Colors.white,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              // Mờ vì chưa có tài khoản nhận tiền: chạm vào thì nói lý do (trước đây im lặng).
              onTap: debtLocked
                  ? () => _showNoCustomerPermission()
                  : !enabled
                  ? () => NotificationOverlayManager().showWarning(
                        title: 'Chưa có tài khoản nhận tiền',
                        message: tr('Thêm tài khoản ngân hàng, bật Tingee hoặc lưu mẫu QR loa MoMo ở Thiết lập SBOX › Tài khoản nhận tiền để thu chuyển khoản'),
                      )
                  : () => _applyPayQuickMode(id, onMutate: onMutate),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: EdgeInsets.symmetric(vertical: compact ? 10 : 14, horizontal: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: selected ? _kiotBlue : PosTheme.border,
                    width: selected ? 1.5 : 1,
                  ),
                ),
                child: Flex(
                  direction: compact ? Axis.horizontal : Axis.vertical,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: compact ? 18 : 22,
                      color: !enabled
                          ? Colors.black26
                          : selected
                              ? Colors.white
                              : PosTheme.textPrimary,
                    ),
                    SizedBox(height: compact ? 0 : 4, width: compact ? 6 : 0),
                    Flexible(
                      child: Text(
                      tr(label),
                      textAlign: TextAlign.center,
                      maxLines: compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: !enabled
                            ? Colors.black26
                            : selected
                                ? Colors.white
                                : PosTheme.textPrimary,
                      ),
                    ),
                    ),
                    // Ô mờ không rõ vì sao — ghi lý do ngay dưới nhãn. Bản compact (1 hàng
                    // ngang, tablet) giữ gọn; chạm vào vẫn hiện cảnh báo như trên.
                    if (!enabled && !compact) ...[
                      const SizedBox(height: 2),
                      Text(
                        tr(debtLocked ? 'Chưa có quyền khách hàng' : 'Chưa có TK nhận tiền'),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: SboxColors.slate500,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(tr('Khách thanh toán'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        // Nhãn 1 dòng / 2 dòng → ô cao thấp lệch nhau; ép 4 ô cùng chiều cao.
        IntrinsicHeight(
          child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            btn('cash', 'Tiền mặt', Icons.payments_outlined),
            btn('transfer', 'Chuyển khoản', Icons.account_balance_outlined),
            btn('mixed', 'Tiền mặt + CK', Icons.swap_horiz),
            btn('debt', 'Ghi nợ', Icons.edit_note),
          ],
          ),
        ),
      ],
    );
  }

  Widget _buildPaymentSplits({
    VoidCallback? onMutate,
    bool forMobile = false,
  }) {
    if (_tab.paymentLines.isEmpty) {
      _tab.paymentLines.add(_SellPaymentLine(sourceKey: _PosPaymentSource.cashKey));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(tr('Số tiền từng nguồn'),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            TextButton.icon(
              onPressed: () => _addPaymentLine(onMutate: onMutate),
              icon: const Icon(Icons.add, size: 16),
              label: Text(tr('Thêm'), style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
        ..._tab.paymentLines.asMap().entries.map((entry) {
          final index = entry.key;
          final pay = entry.value;
          return Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: forMobile
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _paymentSources.any((s) => s.key == pay.sourceKey)
                              ? pay.sourceKey
                              : _PosPaymentSource.cashKey,
                          isExpanded: true,
                          isDense: true,
                          style: const TextStyle(fontFamily: kVietnameseFontFamily, fontFamilyFallback: kVietnameseFontFallback, fontSize: 14, color: PosTheme.textPrimary),
                          items: _paymentSources
                              .map((s) => DropdownMenuItem(
                                    value: s.key,
                                    child: Text(
                                      tr(s.label),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ))
                              .toList(),
                          onChanged: (v) {
                            if (v == null) return;
                            setState(() => pay.sourceKey = v);
                            _notifyPaymentUi(onMutate);
                          },
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(
                            child: PosNoSoftKeyboardField(
                              controller: pay.amountCtrl,
                              // Tiền VND số nguyên: «65.000» điền sẵn không bị hiểu là 65,000 (thập phân).
                              allowDecimal: false,
                              textAlign: TextAlign.right,
                              keypadTitle: 'Số tiền thanh toán',
                              // Tiền mặt: nút mệnh giá «+1k … +500k» cộng dồn số khách đưa.
                              offerCashNotes: pay.sourceKey == _PosPaymentSource.cashKey,
                              decoration: InputDecoration(
                                labelText: tr('Số tiền'),
                                isDense: true,
                                border: OutlineInputBorder(),
                                contentPadding:
                                    EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                              ),
                              style: const TextStyle(fontSize: 14),
                              onChanged: (v) =>
                                  _onPaymentLineAmountChanged(pay, v, onMutate: onMutate),
                            ),
                          ),
                          if (_tab.paymentLines.length > 1)
                            IconButton(
                              icon: const Icon(Icons.close, size: 22, color: Colors.red),
                              onPressed: () =>
                                  _removePaymentLine(index, onMutate: onMutate),
                            ),
                        ],
                      ),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: _paymentSources.any((s) => s.key == pay.sourceKey)
                                ? pay.sourceKey
                                : _PosPaymentSource.cashKey,
                            isExpanded: true,
                            isDense: true,
                            style: const TextStyle(fontFamily: kVietnameseFontFamily, fontFamilyFallback: kVietnameseFontFallback, fontSize: 12, color: PosTheme.textPrimary),
                            items: _paymentSources
                                .map((s) => DropdownMenuItem(
                                      value: s.key,
                                      child: Text(
                                        tr(s.label),
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              if (v == null) return;
                              setState(() => pay.sourceKey = v);
                              _notifyPaymentUi(onMutate);
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        flex: 2,
                        child: PosNoSoftKeyboardField(
                          controller: pay.amountCtrl,
                          allowDecimal: false,
                          textAlign: TextAlign.right,
                          keypadTitle: 'Số tiền thanh toán',
                          offerCashNotes: pay.sourceKey == _PosPaymentSource.cashKey,
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                            contentPadding:
                                EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                          ),
                          style: const TextStyle(fontSize: 12),
                          onChanged: (v) =>
                              _onPaymentLineAmountChanged(pay, v, onMutate: onMutate),
                        ),
                      ),
                      if (_tab.paymentLines.length > 1)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          constraints: posIsTouchUi()
                              ? const BoxConstraints(minWidth: 44, minHeight: 44)
                              : const BoxConstraints(minWidth: 28, minHeight: 28),
                          icon: const Icon(Icons.close, size: 16, color: Colors.red),
                          onPressed: () => _removePaymentLine(index, onMutate: onMutate),
                        ),
                    ],
                  ),
          );
        }),
      ],
    );
  }

  void _addPaymentLine({VoidCallback? onMutate}) {
    setState(() {
      _tab.paymentsManuallyEdited = true;
      final src = _paymentSources.length > 1
          ? _paymentSources[1]
          : _PosPaymentSource.cash;
      final line = _SellPaymentLine(sourceKey: src.key);
      final remain = (_grandTotal - _effectivePaidAmount).clamp(0, double.infinity);
      line.amount = remain.toDouble();
      line.amountCtrl.text = remain > 0 ? _moneyFmt.format(remain) : '';
      _tab.paymentLines.add(line);
    });
    _notifyPaymentUi(onMutate);
  }

  void _removePaymentLine(int index, {VoidCallback? onMutate}) {
    setState(() {
      _tab.paymentLines[index].dispose();
      _tab.paymentLines.removeAt(index);
      _tab.paymentsManuallyEdited = true;
    });
    _notifyPaymentUi(onMutate);
  }

  void _onPaymentLineAmountChanged(
    _SellPaymentLine pay,
    String raw, {
    VoidCallback? onMutate,
  }) {
    setState(() {
      _tab.paymentsManuallyEdited = true;
      pay.amount = _parseMoneyInput(raw);
      // Bàn phím số trả «100000» thô → hiện «100.000» như số điền sẵn.
      final shown = pay.amount > 0 ? _moneyFmt.format(pay.amount) : '';
      if (pay.amountCtrl.text != shown) pay.amountCtrl.text = shown;
      final isFirst = identical(pay, _tab.paymentLines.first);
      if (!isFirst) pay.typedByUser = true;
      // «Tiền mặt + CK»: gõ tiền mặt thì dòng CK tự = phần còn lại — CHỈ khi thu ngân chưa tự gõ số CK. Khách đã
      // chuyển khoản 100k rồi đưa thêm 250k tiền mặt: trước đây dòng CK bị hạ còn 50k, màn hình báo thối 0 →
      // thối 50k từ két thì sổ ghi CK thiếu 50k, tiền mặt dư 50k.
      if (_payQuickMode == 'mixed' &&
          _tab.paymentLines.length >= 2 &&
          isFirst &&
          !_tab.paymentLines[1].typedByUser) {
        final due = (_grandTotal - _tab.reservationDepositApplied)
            .clamp(0.0, double.infinity);
        final rest = (due - pay.amount).clamp(0.0, due);
        final bank = _tab.paymentLines[1];
        bank.amount = rest;
        bank.amountCtrl.text = rest > 0 ? _moneyFmt.format(rest) : '';
      }
    });
    _notifyPaymentUi(onMutate);
  }

  Widget _qtyControls(_SellCartLine line) {
    final showReturn = line.qty > 2;
    const hit = _KiotLayout.qtyHit;
    if (line.product.isTimedService) {
      // Tiền giờ: chỉ hiện thời gian, không −/+ (đồng hồ tự tính).
      return SizedBox(
        height: hit,
        child: Center(
          child: Text(tr(line.qtyLabel),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        ),
      );
    }
    const qtyW = 32.0;
    const iconSize = 18.0;
    Widget qtyBtn({
      required IconData icon,
      required VoidCallback onPressed,
      required Color color,
      required Color bg,
      Color? border,
    }) {
      // Ink + BoxDecoration: màu luôn hiện (tránh Material/InkWell web chỉ
      // "lên màu" sau khi bấm do surfaceTint / nested Material).
      return Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(10),
          splashColor: color.withOpacity(0.18),
          highlightColor: color.withOpacity(0.08),
          child: Ink(
            width: hit,
            height: hit,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: border ?? bg, width: 1),
            ),
            child: Icon(icon, size: iconSize, color: color),
          ),
        ),
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        qtyBtn(
          icon: Icons.remove_rounded,
          color: SboxColors.slate600,
          bg: SboxColors.slate100,
          border: SboxColors.slate300,
          onPressed: () => unawaited(_adjustQty(line, -1)),
        ),
        SizedBox(
          width: qtyW,
          height: hit,
          child: InkWell(
            onTap: () => unawaited(_editLineQty(line)),
            onLongPress: showReturn
                ? () => unawaited(_showReturnGoodsDialog(line))
                : null,
            borderRadius: BorderRadius.circular(10),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  tr(line.qtyLabel),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    decoration: TextDecoration.underline,
                    decorationStyle: TextDecorationStyle.dotted,
                  ),
                ),
              ),
            ),
          ),
        ),
        qtyBtn(
          icon: Icons.add_rounded,
          color: SboxColors.slate600,
          bg: SboxColors.slate100,
          border: SboxColors.slate300,
          onPressed: () => unawaited(_adjustQty(line, 1)),
        ),
      ],
    );
  }

  Widget _buildCheckoutActions({
    required bool canPay,
    required bool busy,
    required VoidCallback? onComplete,
    VoidCallback? onPark,
    double height = 56,
    double radius = 12,
    String completeLabel = 'HOÀN TẤT',
    double completeFontSize = 15,
    bool showQuickPrintChips = true,
    VoidCallback? onPrintChipChanged,
    bool? canOrder,
  }) {
    final orderOk = canOrder ?? canPay;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final showProvisional =
        _allowProvisionalBill &&
            _tab.cart.isNotEmpty &&
            orderOk &&
            perm.canPosPrintBill();
    final canPark = onPark != null && _tab.cart.isNotEmpty && !busy && orderOk;

    Widget completeBtn({required bool expanded}) {
      // Tài khoản chỉ order (không có quyền thanh toán): không hiện nút thanh toán — thay bằng «Gửi thu ngân».
      if (!canPay && orderOk) {
        final sending = _sendingToCashier;
        return OutlinedButton.icon(
          onPressed: _tab.cart.isEmpty || busy || sending
              ? null
              : () {
                  HapticFeedback.mediumImpact();
                  unawaited(_sendToCashier());
                },
          icon: const Icon(Icons.notifications_active_outlined, size: 20),
          label: Text(
            tr('Gửi thu ngân'),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
          style: OutlinedButton.styleFrom(
            foregroundColor: PosTheme.payGreen,
            side: const BorderSide(color: PosTheme.payGreen, width: 1.4),
            minimumSize: Size(expanded ? double.infinity : 0, height),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
          ),
        );
      }
      return FilledButton(
        onPressed: _tab.cart.isEmpty || busy || !canPay
            ? null
            : () {
                HapticFeedback.mediumImpact();
                onComplete?.call();
              },
        style: FilledButton.styleFrom(
          backgroundColor: PosTheme.payGreen,
          foregroundColor: Colors.white,
          // Giỏ trống / không quyền: xám rõ — tránh nhìn như nút đang bấm được.
          disabledBackgroundColor: SboxColors.posApp ? SboxColors.slate100 : SboxColors.slate300,
          disabledForegroundColor: SboxColors.slate600,
          minimumSize: Size(expanded ? double.infinity : 0, height),
          elevation: busy || _tab.cart.isEmpty || !canPay ? 0 : 2,
          shadowColor: PosTheme.payGreen.withValues(alpha: 0.45),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
          ),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return Colors.white.withValues(alpha: 0.28);
            }
            if (states.contains(WidgetState.hovered)) {
              return Colors.white.withValues(alpha: 0.12);
            }
            return null;
          }),
        ),
        child: busy && (_checkingOut || _parking)
            ? SizedBox(
                height: height * 0.44,
                width: height * 0.44,
                child: const CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white,
                ),
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    tr(completeLabel),
                    maxLines: 1,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: completeFontSize,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ),
      );
    }

    Widget parkBtn() {
      return OutlinedButton(
        onPressed: canPark
            ? () {
                HapticFeedback.selectionClick();
                onPark();
              }
            : null,
        style: OutlinedButton.styleFrom(
          minimumSize: Size(0, height),
          foregroundColor: _kiotBlue,
          side: const BorderSide(color: PosTheme.kiotBlue, width: 1.5),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return _kiotBlue.withValues(alpha: 0.18);
            }
            return null;
          }),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(tr('Giữ đơn'),
            maxLines: 1,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
        ),
      );
    }

    Widget provisionalBtn() {
      final provisionalBusy = _provisionalPrinting;
      return OutlinedButton(
        onPressed: busy
            ? null
            : () {
                HapticFeedback.mediumImpact();
                unawaited(_printProvisionalBill());
              },
        style: OutlinedButton.styleFrom(
          minimumSize: Size(0, height),
          foregroundColor: SboxColors.warningText,
          backgroundColor: provisionalBusy
              ? SboxColors.warningSoft
              : SboxColors.warningSoft,
          side: BorderSide(
            color: provisionalBusy
                ? SboxColors.warning
                : const Color(0xFFCA8A04),
            width: provisionalBusy ? 2 : 1.5,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radius),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.pressed)) {
              return SboxColors.warning.withValues(alpha: 0.35);
            }
            return null;
          }),
        ),
        child: provisionalBusy
            ? SizedBox(
                height: height * 0.44,
                width: height * 0.44,
                child: const CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: SboxColors.warningText,
                ),
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(tr('Tạm tính'),
                  maxLines: 1,
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                ),
              ),
      );
    }

    if (!showProvisional) {
      if (onPark == null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showQuickPrintChips)
              _buildCheckoutQuickPrintChips(onChanged: onPrintChipChanged),
            completeBtn(expanded: true),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showQuickPrintChips)
            _buildCheckoutQuickPrintChips(onChanged: onPrintChipChanged),
          Row(
            children: [
              Expanded(child: parkBtn()),
              const SizedBox(width: 8),
              Expanded(flex: 2, child: completeBtn(expanded: false)),
            ],
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showQuickPrintChips)
          _buildCheckoutQuickPrintChips(onChanged: onPrintChipChanged),
        Row(
          children: [
            if (onPark != null) ...[
              Expanded(child: parkBtn()),
              const SizedBox(width: 12),
            ],
            Expanded(child: provisionalBtn()),
            const SizedBox(width: 12),
            Expanded(flex: 2, child: completeBtn(expanded: false)),
          ],
        ),
      ],
    );
  }

  /// Chip bật/tắt in hóa đơn / tem / bếp khi thanh toán (chỉ lần TT này).
  Widget _buildCheckoutQuickPrintChips({VoidCallback? onChanged}) {
    Widget chip({
      required String label,
      required IconData icon,
      required bool selected,
      required ValueChanged<bool> onSelected,
    }) {
      return FilterChip(
        selected: selected,
        showCheckmark: false,
        avatar: Icon(
          icon,
          size: 18,
          color: selected ? Colors.white : _kiotBlue,
        ),
        label: Text(
          tr(label),
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected ? Colors.white : PosTheme.textPrimary,
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        labelPadding: const EdgeInsets.symmetric(horizontal: 6),
        materialTapTargetSize: MaterialTapTargetSize.padded,
        selectedColor: _kiotBlue,
        backgroundColor: SboxColors.slate100,
        side: BorderSide(
          color: selected ? _kiotBlue : PosTheme.border,
        ),
        onSelected: onSelected,
      );
    }

    // Chip «In bếp» chỉ cho ngành có báo bếp (F&B). Bán lẻ/salon/gym… không hiện,
    // dù thiết lập in bếp còn sót lại từ ngành cũ.
    final showKitchenChip = _kitchenNotifyOn &&
        _printSettings.kitchenSlipPrintMode != PosKitchenSlipPrintMode.off;
    // Tem ly là nghiệp vụ F&B — salon / gym / phòng giờ không hiện dù cài in còn bật.
    final showCupChip = _printSettings.cupLabelPrintMode.enabled &&
        (_industrySettings == null ||
            _industrySettings!.sellProfile.usesFnbItemTypes ||
            _industrySettings!.kitchenNotifyEnabled);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            chip(
              label: 'In hóa đơn',
              icon: Icons.receipt_long_outlined,
              selected: _quickPrintInvoice,
              onSelected: (v) {
                setState(() => _quickPrintInvoice = v);
                onChanged?.call();
              },
            ),
            const SizedBox(width: 12),
            chip(
              label: 'In 2 liên',
              icon: Icons.copy_all_outlined,
              selected: _quickPrintTwoCopies,
              onSelected: (v) {
                // Bật 2 liên mà chưa bật in hóa đơn → bật luôn, kẻo bấm xong không in gì.
                setState(() {
                  _quickPrintTwoCopies = v;
                  if (v) _quickPrintInvoice = true;
                });
                onChanged?.call();
              },
            ),
            if (showCupChip) ...[
              const SizedBox(width: 12),
              chip(
                label: 'In tem',
                icon: Icons.local_cafe_outlined,
                selected: _quickPrintCup,
                onSelected: (v) {
                  setState(() => _quickPrintCup = v);
                  onChanged?.call();
                },
              ),
            ],
            if (showKitchenChip) ...[
              const SizedBox(width: 12),
              chip(
                label: 'In bếp',
                icon: Icons.soup_kitchen_outlined,
                selected: _quickPrintKitchen,
                onSelected: (v) {
                  setState(() {
                    _quickPrintKitchen = v;
                    _kitchenChipUserSet = true;
                  });
                  onChanged?.call();
                },
              ),
            ],
            if (_eInvoiceSettings.showCheckoutChip) ...[
              const SizedBox(width: 12),
              chip(
                label: 'Xuất HĐĐT',
                icon: Icons.request_quote_outlined,
                selected: _quickIssueEInvoice,
                onSelected: (v) {
                  setState(() => _quickIssueEInvoice = v);
                  onChanged?.call();
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Kết quả đẩy HĐĐT lúc thanh toán — lỗi / chờ ký phải báo thu ngân, không im lặng.
  void _notifyEInvoiceAfterCheckout(Map<String, dynamic>? data, String orderNo) {
    if (data == null || !_eInvoiceSettings.enabled) return;
    final st = (data['eInvoiceStatus'] ?? data['EInvoiceStatus'] ?? '').toString();
    final no = (data['eInvoiceNo'] ?? data['EInvoiceNo'] ?? '').toString();
    final err = (data['eInvoiceError'] ?? data['EInvoiceError'] ?? '').toString();
    final provider = posEInvoiceProviderName(
        (data['eInvoiceProvider'] ?? data['EInvoiceProvider'])?.toString());
    switch (st) {
      case 'Issued':
        final orderId = (data['id'] ?? data['Id'] ?? '').toString();
        NotificationOverlayManager().showSuccess(
          title: 'Đã xuất HĐĐT',
          message: tr('$orderNo → $provider số ${no.isEmpty ? '(chờ cấp số)' : no}'
              '${orderId.isEmpty ? '' : ' · Chạm để gửi cho khách'}'),
          duration: const Duration(seconds: 5),
          onTap: orderId.isEmpty
              ? null
              : () {
                  if (!mounted) return;
                  PosEInvoiceActions.share(
                    context,
                    _api,
                    PosEInvoiceTarget.fromOrder(PosSaleOrder.fromJson(data)),
                  );
                },
        );
      case 'Failed':
        NotificationOverlayManager().showError(
          title: 'Chưa xuất được HĐĐT',
          message: tr('$orderNo: ${err.isEmpty ? 'Nhà cung cấp từ chối' : err}. '
              'Đơn đã thanh toán — xuất lại ở Danh sách đơn / Quản lý HĐĐT.'),
          duration: const Duration(seconds: 10),
        );
      case 'Pending':
        NotificationOverlayManager().showWarning(
          title: 'HĐĐT chờ ký / chờ số',
          message: tr('$orderNo: ${err.isEmpty ? 'Đã gửi $provider, chưa có số hóa đơn' : err}'),
          duration: const Duration(seconds: 6),
        );
      default:
        break;
    }
  }

  Widget _buildPaymentSidebar(PermissionProvider perm, {required double width, bool compact = false}) {
    final canPay = perm.canPosPay();

    final summary = _buildPaymentSummaryContent();

    final payButton = _buildCheckoutActions(
      canPay: canPay,
      canOrder: perm.canPosOrder(),
      busy: _checkingOut || _parking || _provisionalPrinting,
      onComplete: _checkoutTapped,
      height: compact ? 44 : 48,
      radius: 6,
      completeLabel: 'Thanh toán',
      completeFontSize: 14,
    );

    return Container(
      width: compact ? double.infinity : width,
      decoration: BoxDecoration(
        color: Colors.white,
        border: compact
            ? const Border(top: BorderSide(color: PosTheme.border))
            : const Border(left: BorderSide(color: PosTheme.border)),
      ),
      child: compact
          ? SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                _KiotLayout.sidePadding,
                10,
                _KiotLayout.sidePadding,
                10,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [summary, payButton],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(
                      _KiotLayout.sidePadding,
                      8,
                      _KiotLayout.sidePadding,
                      6,
                    ),
                    children: [summary],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    _KiotLayout.sidePadding,
                    0,
                    _KiotLayout.sidePadding,
                    14,
                  ),
                  child: payButton,
                ),
              ],
            ),
    );
  }

  Widget _discountModeChip(String label, bool isPercent, {VoidCallback? onMutate}) {
    final selected = _tab.discountIsPercent == isPercent;
    return Material(
      color: selected ? PosTheme.kiotBlueLight : Colors.white,
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        onTap: () => _setDiscountMode(isPercent, onMutate: onMutate),
        borderRadius: BorderRadius.circular(4),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: selected ? _kiotBlue : PosTheme.border),
          ),
          child: Text(
            tr(label),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? _kiotBlue : PosTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _summaryRow(String label, String value, {bool bold = false, bool blue = false, double? labelSize}) {
    final ls = labelSize ?? 14;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Text(
            tr(label),
            style: TextStyle(fontSize: ls, fontWeight: bold ? FontWeight.w600 : null),
          ),
        ),
        const SizedBox(width: 8),
        // Align giữ số tiền sát lề phải; Flexible lỏng một mình để số nằm giữa dòng.
        Flexible(
          child: Align(
            alignment: Alignment.centerRight,
            child: Text(
              tr(value),
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: bold ? (ls + 3) : ls,
                fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                color: blue ? _kiotBlue : PosTheme.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ─── Mobile layout (Android / iOS) ───────────────────────────────────────

  Widget _buildMobileShell(PermissionProvider perm, bool isNormal) {
    final inHub = PosHubScope.of(context);
    final canPay = perm.canPosPay();
    return Stack(
      children: [
        Column(
          children: [
            _buildMobileTopBar(),
            _buildExpiryLotBanner(),
            _buildMobileSellActionBar(),
            Expanded(child: _buildMobileSellCartBody()),
            _buildMobileCheckoutBar(perm, canPay),
            if (!inHub && _showRetailSellModeBar) _buildMobileModeBar(),
          ],
        ),
        if (_mobileProductPickerOpen)
          Positioned.fill(child: _buildMobileProductPickerOverlay()),
      ],
    );
  }

  Widget _buildMobileProductPickerOverlay() {
    final pickerQty = _pickerShownQty();
    final draftCount = pickerQty.values.fold<double>(0, (a, b) => a + b);
    final draftLines = pickerQty.length;
    return Material(
      color: SboxColors.slate100,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AppBar(
              title: Text(tr(_sellProfile.pickCatalogLabel)),
              backgroundColor: SboxColors.appBarBg(Colors.white),
              foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.close),
                onPressed: _closeMobileProductPicker,
              ),
              actions: [
                // Bố cục điện thoại: menu ☰ bị màn này che, mà lưới món chỉ dựng ở
                // đây → đặt luôn nút sắp xếp trên thanh tiêu đề.
                // Như ☰ «Sắp xếp menu»: máy chủ chỉ cho quản lý / người sửa được hàng hóa.
                if (context.read<PermissionProvider>().canEdit('PosProducts') ||
                    StoreRoleHelper.isManagerOrAbove(context.read<AuthProvider>().user?.role))
                  IconButton(
                    tooltip: tr('Sắp xếp menu'),
                    icon: const Icon(Icons.swap_vert),
                    onPressed: () async {
                      await _productGridKey.currentState?.openCatalogSort();
                      if (mounted) setState(() {});
                    },
                  ),
                // Phục vụ / thu ngân chỉ xem hàng — không tạo món mới từ màn gọi món.
                if (context.read<PermissionProvider>().canCreate('PosProducts'))
                  IconButton(
                    tooltip: tr('Thêm hàng mới'),
                    icon: const Icon(Icons.add),
                    onPressed: () async {
                      await _openNewProduct();
                      if (mounted) setState(() {});
                    },
                  ),
              ],
            ),
            Expanded(
              child: PosSellProductGrid(
                key: _productGridKey,
                api: _api,
                storeId: _storeId,
                sellListLayout: true,
                priceOverrides: _currentPriceOverrides,
                allowNegativeStock: _allowNegativeStock,
                // Chỉ hiện SL đang chọn nháp — không lấy từ đơn (không sync list).
                cartQtyByProductId: pickerQty,
                onPick: (pick) async {
                  await _pickerDraftIncrement(pick);
                },
                onDecrement: (product) {
                  _pickerDraftDecrement(product);
                },
                onSetQty: (product, qty, {areaNote}) {
                  unawaited(
                    _pickerDraftSetQty(product, qty, areaNote: areaNote),
                  );
                },
              ),
            ),
            Material(
              color: Colors.white,
              elevation: 8,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                  child: Row(
                    children: [
                      PosCartFlyTarget(
                        key: _cartFlyTargetKey,
                        child: Icon(
                          Icons.shopping_cart_outlined,
                          size: 26,
                          color: draftLines == 0 ? PosTheme.textSecondary : _kiotBlue,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: draftLines == 0
                            ? Text(
                                tr('Chưa chọn hàng'),
                                style: const TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: PosTheme.textSecondary,
                                ),
                              )
                            : Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    tr('Đã chọn'),
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: PosTheme.textSecondary,
                                      height: 1.2,
                                    ),
                                  ),
                                  Text(
                                    tr('$draftLines mặt hàng · ${_qtyFmtInt(draftCount)} đơn vị'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: PosTheme.textPrimary,
                                      height: 1.25,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                      FilledButton(
                        onPressed: draftLines == 0
                            ? null
                            : () => unawaited(_confirmPickerDraftToCart()),
                        style: FilledButton.styleFrom(
                          backgroundColor: _kiotBlue,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: Text(
                          tr(_isTableOrderMode
                              ? 'Thêm vào ${_sellProfile.resourceNoun}'
                              : _sellProfile.pickCatalogLabel),
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _qtyFmtInt(double q) {
    if (q == q.roundToDouble()) return q.toStringAsFixed(0);
    return q.toStringAsFixed(1);
  }

  /// Bố cục chia đôi dựng sẵn lưới món ở cột trái, còn bố cục điện thoại chỉ dựng
  /// nó trong màn «Chọn món» → mở màn đó rồi chờ tới khi `_productGridKey` có state.
  /// Thiếu bước này thì «Khóa món» / «Sắp xếp menu» trong ☰ im lặng không làm gì.
  Future<PosSellProductGridState?> _ensureProductGridMounted() async {
    final now = _productGridKey.currentState;
    if (now != null) return now;
    if (!_mobileProductPickerOpen) _openMobileProductPicker();
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!mounted) return null;
      final state = _productGridKey.currentState;
      if (state != null) return state;
    }
    return _productGridKey.currentState;
  }

  void _openMobileProductPicker() {
    _pickerDraftQty.clear();
    _pickerDraftPicks.clear();
    _pickerDraftAreaNotes.clear();
    _pickerDirectRowIds.clear();
    setState(() => _mobileProductPickerOpen = true);
  }

  void _closeMobileProductPicker() {
    _pickerDraftQty.clear();
    _pickerDraftPicks.clear();
    _pickerDraftAreaNotes.clear();
    setState(() {
      // Hủy chọn món → gỡ cả các ly topping đã đưa vào đơn trong lượt chọn này.
      for (var i = _tab.cart.length - 1; i >= 0; i--) {
        final l = _tab.cart[i];
        if (!_pickerDirectRowIds.contains(l.rowId) || l.kitchenSentQty > 0) continue;
        l.dispose();
        _tab.cart.removeAt(i);
      }
      _pickerDirectRowIds.clear();
      _syncPaidAmount();
      _mobileProductPickerOpen = false;
    });
  }

  /// SL hiện trên màn Chọn món: bản nháp + các ly topping đã vào đơn trong lượt chọn này.
  Map<String, double> _pickerShownQty() {
    final map = Map<String, double>.from(_pickerDraftQty);
    for (final l in _tab.cart) {
      if (!_pickerDirectRowIds.contains(l.rowId)) continue;
      map[l.product.id] = (map[l.product.id] ?? 0) + l.qty;
    }
    return map;
  }

  List<PosProductUnitView>? _cachedSellViews(PosProduct p) {
    final cached = _sellViewsCacheGet(p);
    if (cached == null) return null;
    return applyPosPriceListToViews(cached, p, _currentPriceOverrides);
  }

  Future<List<PosProductUnitView>> _loadSellViewsCached(PosProduct p) async {
    final cached = _cachedSellViews(p);
    if (cached != null) return cached;
    final views = await loadPosSellUnitViews(_api, p);
    _sellViewsCachePut(p, views);
    return applyPosPriceListToViews(views, p, _currentPriceOverrides);
  }

  Future<void> _pickerDraftIncrement(PosPurchaseLookupPick pick) async {
    final id = pick.product.id;
    if (_autoOpensToppingPopup(pick.product)) {
      // Món có topping: mỗi lần bấm là một ly riêng, mở popup topping ngay.
      await _addPick(pick, autosave: false);
      if (mounted) setState(() {});
      return;
    }
    // Đơn vị lấy từ bộ nhớ đệm (trước: mỗi lần bấm gọi API → số lượng nhảy chậm).
    final views = await _loadSellViewsCached(pick.product);
    if (!mounted || views.isEmpty) return;
    final view = pickUnitView(
          views,
          variantId: pick.variantId,
          unitId: pick.unitId,
          unitLabel: pick.unitLabel,
        ) ??
        views.first;
    final draftNext = (_pickerDraftQty[id] ?? 0) + 1;
    // Tồn = giỏ hiện tại + bản nháp (chưa vào đơn).
    if (!_validateStockForAdd(pick.product, view, addQty: draftNext)) return;
    setState(() {
      _pickerDraftQty[id] = draftNext;
      _pickerDraftPicks[id] = pick;
    });
    _playSellPickClick();
    _flyPickedToCart(pick.product);
  }

  void _pickerDraftDecrement(PosProduct product) {
    final id = product.id;
    final cur = _pickerDraftQty[id] ?? 0;
    if (cur <= 0) {
      // Ly topping đã vào đơn trong lượt chọn này → bớt ly mới nhất.
      final idx = _tab.cart.lastIndexWhere((l) =>
          l.product.id == id && _pickerDirectRowIds.contains(l.rowId) && l.kitchenSentQty <= 0);
      if (idx < 0) return;
      setState(() {
        final l = _tab.cart.removeAt(idx);
        _pickerDirectRowIds.remove(l.rowId);
        l.dispose();
        _syncPaidAmount();
      });
      return;
    }
    setState(() {
      final next = cur - 1;
      if (next <= 0) {
        _pickerDraftQty.remove(id);
        _pickerDraftPicks.remove(id);
        _pickerDraftAreaNotes.remove(id);
      } else {
        _pickerDraftQty[id] = next;
      }
    });
  }

  Future<void> _pickerDraftSetQty(
    PosProduct product,
    double qty, {
    String? areaNote,
  }) async {
    final id = product.id;
    if (qty <= 0) {
      setState(() {
        _pickerDraftQty.remove(id);
        _pickerDraftPicks.remove(id);
        _pickerDraftAreaNotes.remove(id);
      });
      return;
    }
    var pick = _pickerDraftPicks[id];
    pick ??= PosPurchaseLookupPick(product: product, qty: qty);
    _pickerDraftPicks[id] = pick;
    if (product.allowDecimalQty != pick.product.allowDecimalQty) {
      pick = PosPurchaseLookupPick(
        product: product,
        variantId: pick.variantId,
        unitId: pick.unitId,
        unitLabel: pick.unitLabel,
        qty: pick.qty,
      );
      _pickerDraftPicks[id] = pick;
    }
    final err = PosQtyRules.validate(pick.product, qty, action: 'Đổi SL');
    if (err != null) {
      NotificationOverlayManager().showError(title: 'Số lượng', message: tr(err));
      return;
    }
    final views = await _loadSellViewsCached(pick.product);
    if (!mounted || views.isEmpty) return;
    final view = pickUnitView(
          views,
          variantId: pick.variantId,
          unitId: pick.unitId,
          unitLabel: pick.unitLabel,
        ) ??
        views.first;
    if (!_validateStockForAdd(pick.product, view, addQty: qty)) return;
    setState(() {
      _pickerDraftQty[id] = qty;
      final note = areaNote?.trim() ?? '';
      if (note.isEmpty) {
        _pickerDraftAreaNotes.remove(id);
      } else {
        _pickerDraftAreaNotes[id] = note;
      }
    });
  }

  /// Đưa bản nháp vào đơn → mới autosave/đồng bộ.
  Future<void> _confirmPickerDraftToCart() async {
    if (_pickerDraftQty.isEmpty && _pickerDirectRowIds.isEmpty) {
      _closeMobileProductPicker();
      return;
    }
    if (!await _ensureCanEditActiveDraft()) return;
    final entries = _pickerDraftQty.entries.toList();
    for (final e in entries) {
      final pick = _pickerDraftPicks[e.key];
      if (pick == null || e.value <= 0) continue;
      await _addPick(
        pick,
        mergeIfSame: true,
        autosave: false,
        addQty: e.value,
      );
      if (!mounted) return;
      final note = _pickerDraftAreaNotes[e.key];
      if (note != null && note.isNotEmpty) {
        for (final line in _tab.cart.reversed) {
          if (line.product.id != e.key) continue;
          line.lineNote = mergePosAreaLineNote(line.lineNote, note);
          _initLineNoteSelection(line);
          _commitLineNote(line, scheduleSave: false);
          break;
        }
      }
    }
    _pickerDraftQty.clear();
    _pickerDraftPicks.clear();
    _pickerDraftAreaNotes.clear();
    _pickerDirectRowIds.clear();
    if (!mounted) return;
    // Giữ chế độ bàn + đánh dấu dirty trước khi đóng picker / autosave.
    _markTabDirty(_tab);
    setState(() => _mobileProductPickerOpen = false);
    _scheduleDraftAutosave(delay: const Duration(milliseconds: 200));
  }

  Map<String, double> _cartQtyByProductId() {
    final map = <String, double>{};
    for (final line in _tab.cart) {
      map[line.product.id] = (map[line.product.id] ?? 0) + line.qty;
    }
    return map;
  }

  void _goMobileSellHome() {
    if (PosHubScope.of(context)) {
      NavigationNotifier.leavePosHubToAppHome();
      return;
    }
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      // Desktop/tablet POS fullscreen → về trang chủ MainLayout.
      NavigationNotifier.goTo(NavigationNotifier.home);
    }
  }

  /// Cột giỏ (desktop 3 vùng) — tách khỏi panel thanh toán.
  /// [forPayment]: màn thanh toán — bỏ dải «Đồng bộ server…» và dòng «Món · n món» (tiêu đề cột
  /// đã ghi số món), ô ghi chú có viền rõ.
  Widget _buildDesktopCartColumn({bool forPayment = false}) {
    if (forPayment) {
      return RepaintBoundary(
        child: ColoredBox(
          color: Colors.white,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _buildKiotCartList(showHeader: false)),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: _buildOrderNoteField(bordered: true),
              ),
            ],
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: ColoredBox(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Đang gõ: nhường dòng trạng thái đồng bộ cho danh sách món.
          if (!_imeHidesCartFooter) _buildDraftSyncStatusBar(),
          Expanded(child: _buildKiotCartList()),
          Container(
            height: 36,
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: PosTheme.border)),
              color: (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),
            ),
            padding:
                const EdgeInsets.symmetric(horizontal: _KiotLayout.sidePadding),
            child: Row(
              children: [
                const Icon(Icons.edit_outlined,
                    size: 15, color: PosTheme.textSecondary),
                const SizedBox(width: 6),
                Expanded(child: _buildOrderNoteField()),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  /// Ô ghi chú đơn hàng. [bordered]: khung viền rõ (màn thanh toán) — chữ «Ghi chú đơn hàng» chỉ là gợi ý,
  /// gõ vào là ẩn.
  Widget _buildOrderNoteField({bool bordered = false}) {
    return TextField(
                    controller: _tab._noteCtrl,
                    readOnly: _tab.draftReadOnly || _tableAttachBusy,
                    // Chỉ xem: chạm ô thì nói lý do thay vì im lặng.
                    onTap: () => _tab.draftReadOnly
                        ? _guardReadOnlyEdit()
                        : posShowSoftKeyboardOnFieldTap(),
                    decoration: bordered
                        ? InputDecoration(
                            hintText: tr('Ghi chú đơn hàng'),
                            isDense: true,
                            prefixIcon: const Icon(Icons.edit_outlined, size: 18),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: const BorderSide(color: SboxColors.slate300),
                            ),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                          )
                        : InputDecoration(
                            hintText: tr('Ghi chú đơn hàng'),
                            isDense: true,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: EdgeInsets.symmetric(vertical: 4),
                          ),
                    style: TextStyle(fontSize: bordered ? 14 : 12),
                    onChanged: (v) {
                      if (_tab.draftReadOnly) return;
                      _tab.note = v.trim().isEmpty ? null : v;
                    },
                    onEditingComplete: () {
                      if (_guardReadOnlyEdit()) _scheduleDraftAutosave();
                    },
                    onSubmitted: (_) {
                      if (_guardReadOnlyEdit()) _scheduleDraftAutosave();
                    },
    );
  }

  Future<void> _applyCatalogAreaQty(
    PosProduct product,
    double qty, {
    String? areaNote,
  }) async {
    if (qty <= 0) return;
    final idx = _tab.cart.indexWhere(
      (l) => l.product.id == product.id && l.toppings.isEmpty,
    );
    if (idx < 0) {
      await _addPick(
        PosPurchaseLookupPick(product: product),
        addQty: qty,
      );
    } else {
      final line = _tab.cart[idx];
      final delta = qty - line.qty;
      if (delta != 0) await _adjustQty(line, delta);
    }
    if (!mounted) return;
    final note = areaNote?.trim() ?? '';
    if (note.isEmpty) return;
    _SellCartLine? line;
    for (final item in _tab.cart.reversed) {
      if (item.product.id != product.id || item.toppings.isNotEmpty) continue;
      line = item;
      break;
    }
    if (line == null) return;
    line.lineNote = mergePosAreaLineNote(line.lineNote, note);
    _initLineNoteSelection(line);
    _commitLineNote(line);
    if (mounted) setState(() {});
  }

  Widget _buildDesktopProductPane() {
    final overrides = _currentPriceOverrides;
    final sig =
        '${_storeId ?? ''}|${_allowNegativeStock ? 1 : 0}|${_tab.priceListId ?? ''}|${identityHashCode(overrides)}';
    if (_cachedDesktopProductPane != null && _cachedProductPaneSig == sig) {
      return _cachedDesktopProductPane!;
    }
    _cachedProductPaneSig = sig;
    _cachedDesktopProductPane = RepaintBoundary(
      child: PosSellProductGrid(
        key: _productGridKey,
        api: _api,
        storeId: _storeId,
        priceOverrides: overrides,
        allowNegativeStock: _allowNegativeStock,
        // Bấm lại cùng món → tăng số lượng (như điện thoại / quét mã), không tạo dòng trùng.
        onPick: (pick) => _addPick(pick, mergeIfSame: true),
        onSetQty: (product, qty, {areaNote}) {
          unawaited(_applyCatalogAreaQty(product, qty, areaNote: areaNote));
        },
      ),
    );
    return _cachedDesktopProductPane!;
  }

  void _onFloorSelect(Map<String, dynamic> result) {
    unawaited(_attachFloorResult(result));
  }

  Widget _buildDesktopFloorPane() {
    final sig = [
      _floorSearchQuery,
      _floorPendingOpenCode ?? '',
      '$_floorPendingOpenToken',
      '${_industrySettings?.promptGuestCountOnOpen == true}',
      '${_industrySettings?.allowProvisionalBill == true}',
      '${_industrySettings?.sellProfile}',
      _kitchenClearedResourceIds.join(','),
      _billRequestedResourceIds.join(','),
      _floorReleasedOrderIds.join(','),
      _floorFreedResourceIds.join(','),
    ].join('|');
    if (_cachedDesktopFloorPane != null && _cachedFloorPaneSig == sig) {
      return _cachedDesktopFloorPane!;
    }
    _cachedFloorPaneSig = sig;
    _cachedDesktopFloorPane = PosResourceFloorScreen(
      key: _floorPaneKey,
      embedded: true,
      showAppBar: false,
      manageMode: false,
      sellProfile: _industrySettings?.sellProfile,
      promptGuestCountOnOpen:
          _industrySettings?.promptGuestCountOnOpen == true,
      allowProvisionalBill: _allowProvisionalBill,
      searchQuery: _floorSearchQuery,
      pendingOpenCode: _floorPendingOpenCode,
      pendingOpenToken: _floorPendingOpenToken,
      paneActive: _floorMapVisible,
      onSelect: _onFloorSelect,
      onResourceFreed: _onFloorResourceFreed,
      onActiveTotalsChanged: _onFloorActiveTotalsChanged,
      zeroPendingKitchenResourceIds: _kitchenClearedResourceIds,
      billRequestedResourceIds: _billRequestedResourceIds,
      releasedOrderIds: Set<String>.from(_floorReleasedOrderIds),
      freedResourceIds: Set<String>.from(_floorFreedResourceIds),
      onReconcileOptimisticFlags: _reconcileOptimisticFloorFlags,
      onKitchenPrintFailed: _enqueueFailedKitchenPrint,
    );
    return _cachedDesktopFloorPane!;
  }

  // ─── Tablet/desktop mọi ngành: trái = hàng hóa (hoặc sơ đồ F&B), phải = giỏ ───

  Widget _buildUnifiedSplitFlow(PermissionProvider perm) {
    if (_tabletPaymentStage) return _buildTabletPaymentStage(perm);
    return _buildTabletSplitStage(perm);
  }

  /// Alias tương thích — cùng [_buildUnifiedSplitFlow].
  Widget _buildTabletFnbFlow(PermissionProvider perm) =>
      _buildUnifiedSplitFlow(perm);

  /// 2 cột 6:4 — trái catalog/sơ đồ; phải giỏ + CTA thanh toán dưới.
  Widget _buildKeepAliveLeftPane() {
    if (!_useFloorAsPrimary) return _buildDesktopProductPane();
    final showFloor = _floorMapVisible;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (_floorPaneKept)
          TickerMode(
            enabled: showFloor,
            child: Offstage(
              offstage: !showFloor,
              child: IgnorePointer(
                ignoring: !showFloor,
                child: RepaintBoundary(child: _buildDesktopFloorPane()),
              ),
            ),
          ),
        if (_catalogPaneKept)
          TickerMode(
            enabled: true,
            child: Offstage(
              offstage: showFloor,
              child: IgnorePointer(
                ignoring: showFloor,
                child: _buildDesktopProductPane(),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildTabletSplitStage(PermissionProvider perm) {
    final canPay = perm.canPosPay();
    final left = _buildKeepAliveLeftPane();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildTopBar(desktopChrome: true),
        _buildExpiryLotBanner(),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 6, child: left),
              const VerticalDivider(
                  width: 1, thickness: 1, color: PosTheme.border),
              Expanded(
                flex: 4,
                child: ColoredBox(
                  color: Colors.white,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildTabletOrderCartHeader(),
                      Expanded(child: _buildDesktopCartColumn()),
                      if (!_imeHidesCartFooter)
                      _buildTabletOrderFooter(
                        canPay: canPay,
                        canOrder: perm.canPosOrder(),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// Mobile F&B: sơ đồ full-width (giữ luồng cũ trên điện thoại).
  Widget _buildTabletFloorStage() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildFloorOpsTopBar(),
        _buildExpiryLotBanner(),
        Expanded(child: _buildDesktopFloorPane()),
      ],
    );
  }

  /// Thanh sơ đồ bàn.
  /// Mobile dọc: Home · tổng tiền bàn mở · thông báo · in treo · menu ☰
  /// Ngang / màn lớn: đầy đủ tab Phòng bàn|Thực đơn + tìm món.
  Widget _buildFloorOpsTopBar() {
    final size = MediaQuery.sizeOf(context);
    final isPortrait = size.height >= size.width;
    final compact = Responsive.isMobile(context) && isPortrait;

    return Material(
      color: SboxColors.posApp ? SboxColors.chrome : _kiotBlue,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
        height: _KiotLayout.topBarHeight + (compact ? 4 : 8),
        child: Row(
          children: [
            const SizedBox(width: 4),
            if (!compact)
              IconButton(
                constraints: _KiotLayout.topBarActionTap,
                tooltip: tr(NavigationNotifier.mainLayoutReady.value
                    ? 'Về SBOX HRM'
                    : 'Về trang chủ'),
                icon: Icon(
                  NavigationNotifier.mainLayoutReady.value
                      ? Icons.apps_outlined
                      : Icons.home_outlined,
                  size: 22,
                  color: _barFg,
                ),
                onPressed: _goMobileSellHome,
              ),
            if (!compact) ...[
              _buildFloorMenuModeTabs(compact: true),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 7),
                child: _floorMapVisible
                    ? _buildFloorSearchField(width: 260)
                    : _buildProductSearchField(
                        width: 280,
                        dense: true,
                        showBrowse: false,
                        showBarcode: true,
                        showAddProduct: false,
                      ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(right: compact ? 4 : 8),
                child: _buildFloorOpsTotalsColumn(compact: compact),
              ),
            ),
            ..._spacedTopBarActions([
              // Điện thoại dọc ẩn tab «Sơ đồ | Thực đơn» → không có lối bán mang về / không gắn bàn
              // (bản máy tính có). Nút gọn mở thực đơn với đơn chưa gắn bàn.
              if (compact && _useFloorAsPrimary && _floorMapVisible)
                TextButton.icon(
                  onPressed: () {
                    setState(() {
                      // Vừa «Thoát bàn» thì tab còn gắn bàn cũ (chỉ xem) — mở đơn mới không bàn thay vì
                      // hiện lại giỏ của bàn đó.
                      if (_tab.isTableBound) {
                        _tab.reset(defaultVatRate: _storeSettings.defaultVatRate, store: _storeSettings);
                        _tab.sellerEmployeeId = _defaultSellerEmployeeId;
                        _syncPaidAmount();
                        _pendingKitchenCancels.clear();
                      }
                      _floorMapVisible = false;
                      _catalogPaneKept = true;
                      _mobileSellKept = true;
                      _tabletPaymentStage = false;
                    });
                    // Ô HĐ của tab có thể đang chứa đơn nháp cũ trên máy chủ → chuyển sang HĐ trống.
                    unawaited(_openTakeawayOnFreeSlot());
                  },
                  style: TextButton.styleFrom(
                    foregroundColor: _barFg,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(44, 40),
                  ),
                  icon: const Icon(Icons.takeout_dining_outlined, size: 20),
                  label: Text(
                    tr(_sellProfile == PosSellProfile.restaurant ? 'Mang về' : _sellProfile.catalogTabLabel),
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                ),
              if (!compact && _useFloorAsPrimary)
                _buildBookingToolbarButton(labeled: true),
              if (!compact &&
                  _buildOnlineOrdersToolbarButton(labeled: !compact) != null)
                _buildOnlineOrdersToolbarButton(labeled: !compact)!,
              IconButton(
                constraints: _KiotLayout.topBarActionTap,
                tooltip: tr(_systemUnreadNotifications > 0
                    ? 'Thông báo ($_systemUnreadNotifications)'
                    : 'Thông báo hệ thống'),
                onPressed: () {
                  unawaited(_refreshSystemUnreadNotifications());
                  unawaited(_openSystemNotifications());
                },
                icon: Badge(
                  isLabelVisible: _systemUnreadNotifications > 0,
                  label: Text(tr(_systemUnreadNotifications > 99
                      ? '99+'
                      : '$_systemUnreadNotifications')),
                  child: const Icon(
                    Icons.notifications_outlined,
                    size: 22,
                    color: _barFg,
                  ),
                ),
              ),
              if (_printBadgeCount > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 2, right: 2),
                  child: TextButton.icon(
                    onPressed: _openPendingPrintQueue,
                    style: TextButton.styleFrom(
                      backgroundColor: const Color(0xFFEA580C),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(48, 36),
                      tapTargetSize: MaterialTapTargetSize.padded,
                    ),
                    icon: const Icon(Icons.print_disabled_outlined, size: 18),
                    label: Text(
                      tr('In treo ($_printBadgeCount)'),
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 12),
                    ),
                  ),
                )
              else
                PosPendingPrintIconButton(
                  pendingCount: _printBadgeCount,
                  onTap: _openPendingPrintQueue,
                  iconColor: _barFg,
                  compact: true,
                ),
              IconButton(
                constraints: _KiotLayout.topBarActionTap,
                tooltip: tr('Menu'),
                icon: const Icon(Icons.menu, size: 26, color: _barFg),
                onPressed: _openPosMenu,
              ),
            ]),
            const SizedBox(width: 4),
          ],
        ),
          ),
          if (_tableAttachBusy)
            const LinearProgressIndicator(
              minHeight: 2,
              color: _barFg,
              backgroundColor: Color(0x33FFFFFF),
            ),
        ],
      ),
    );
  }

  Widget _buildFloorOpsTotalsColumn({required bool compact}) {
    return ValueListenableBuilder<(double, int)>(
      valueListenable: _floorActiveTotals,
      builder: (_, v, __) {
        final totalLabel = 'Tổng ${_moneyFmt.format(v.$1)} đ';
        final openLabel = v.$2 > 0
            ? '${v.$2} ${_sellProfile.resourceNounPlural}'
            : '0 ${_sellProfile.resourceNounPlural}';
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment:
              compact ? CrossAxisAlignment.start : CrossAxisAlignment.end,
          children: [
            Text(
              tr(totalLabel),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              style: TextStyle(
                color: _barFg,
                fontWeight: FontWeight.w700,
                fontSize: compact ? 16 : 14,
              ),
            ),
            Text(
              tr(openLabel),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
              style: TextStyle(
                color: _barFg.withValues(alpha: 0.88),
                fontWeight: FontWeight.w600,
                fontSize: compact ? 12 : 11,
              ),
            ),
          ],
        );
      },
    );
  }

  void _onFloorActiveTotalsChanged(double subtotal, int openCount) {
    if (!mounted) return;
    final cur = _floorActiveTotals.value;
    if ((subtotal - cur.$1).abs() < 0.009 && openCount == cur.$2) {
      return;
    }
    _floorActiveTotals.value = (subtotal, openCount);
  }

  Future<void> _openSaleOrdersFromFloor() async {
    // Mở chồng lên màn bán (như Báo giá) — trước đây đổi hẳn module trong khung chính,
    // Back về Trang chủ thay vì về hóa đơn đang bán.
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PosHubScope.pushed(
          child: const PosSaleOrderListScreen(),
        ),
      ),
    );
  }

  /// Legacy alias — F&B dùng [_buildTabletSplitStage].
  Widget _buildTabletOrderStage(PermissionProvider perm) =>
      _buildTabletSplitStage(perm);

  /// Tiêu đề cột giỏ ở màn thanh toán: tên bàn nếu đã gắn; đơn tạm / mang về ở ngành có sơ đồ ghi
  /// «Đơn chưa gắn bàn» (trước đây luôn «Phiếu bàn» — khác đầu giỏ ở màn bán).
  String _paymentOrderTitle() {
    final table = (_tab.serviceResourceName ?? '').trim();
    if (table.isNotEmpty) return table;
    if (_useFloorAsPrimary && _sellProfile.resourceNoun.isNotEmpty) {
      return 'Đơn chưa gắn ${_sellProfile.resourceNoun}';
    }
    return _sellProfile.invoiceTitle;
  }

  /// Đầu cột giỏ hàng: tên bàn/khu + số món — phân biệt rõ với vùng chọn món.
  Widget _buildTabletOrderCartHeader() {
    final tableLabel = [
      if ((_tab.serviceAreaName ?? '').isNotEmpty) _tab.serviceAreaName,
      if ((_tab.serviceResourceName ?? '').isNotEmpty) _tab.serviceResourceName,
    ].whereType<String>().join(' · ');
    // Giỏ đã có món mà chưa gắn bàn: cùng tiêu đề ở tab sơ đồ lẫn thực đơn (trước đây sơ đồ ghi
    // «Chọn bàn để bán», thực đơn ghi «Phiếu bàn» cho cùng một phiếu).
    // Ngành có sơ đồ: ghi rõ «Đơn chưa gắn bàn» (đơn tạm/mang về) — «Phiếu bàn» cạnh nút
    // Thanh toán làm thu ngân tưởng đơn đã gắn bàn.
    final title = tableLabel.isNotEmpty
        ? tableLabel
        : (_useFloorAsPrimary && _sellProfile.resourceNoun.isNotEmpty
            ? (_tab.cart.isEmpty
                ? (_floorMapVisible
                    ? 'Chọn ${_sellProfile.resourceNoun} để bán'
                    : _sellProfile.invoiceTitle)
                : 'Đơn chưa gắn ${_sellProfile.resourceNoun}')
            : _sellProfile.invoiceTitle);
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(bottom: BorderSide(color: PosTheme.border)),
      ),
      child: Row(
        children: [
          PosCartFlyTarget(
            key: _cartFlyTargetKey,
            child: Icon(
              _isTableOrderMode
                  ? Icons.table_restaurant_outlined
                  : Icons.receipt_long_outlined,
              size: 17,
              color: PosTheme.textSecondary,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              tr(title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 14,
                color: PosTheme.textPrimary,
              ),
            ),
          ),
          if (_useFloorAsPrimary && _isTableOrderMode)
            TextButton.icon(
              onPressed: () => unawaited(_returnToFloorMap()),
              icon: const Icon(Icons.logout_outlined, size: 16),
              label: Text(
                tr(_sellProfile.resourceNoun.isEmpty
                    ? 'Thoát'
                    : 'Thoát ${_sellProfile.resourceNoun}'),
                style: const TextStyle(fontSize: 12),
              ),
              style: TextButton.styleFrom(
                foregroundColor: PosTheme.kiotBlue,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                visualDensity: VisualDensity.compact,
              ),
            ),
          // Phiếu đang khoá trên máy khác: trước đây chỉ thấy nút Thanh toán xám, ô ghi chú không gõ
          // được mà không rõ vì sao. Chạm chip = xem máy nào đang giữ bàn.
          // Không có máy nào giữ (lockedByLabel null) = chính máy này vừa «Về sơ đồ» nhả đơn: trước đây
          // vẫn ghi «Đang mở trên máy khác» và bảo «về sơ đồ bấm Lấy quyền» — đơn chưa gắn bàn không có
          // ô nào trên sơ đồ để bấm → kẹt. Chạm chip = mở lại đơn.
          if (_tab.draftReadOnly)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Material(
                color: SboxColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: _tab.lockedByLabel == null
                      ? () => unawaited(_forceClaimActiveDraft(forceTake: false))
                      : () => _guardReadOnlyEdit(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(_tab.lockedByLabel == null ? Icons.lock_open_outlined : Icons.lock_outline,
                          size: 14, color: SboxColors.warning),
                      const SizedBox(width: 4),
                      Text(
                        tr(_tab.lockedByLabel == null ? 'Tạm rời · bấm để mở lại' : 'Đang mở trên máy khác'),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: SboxColors.warning,
                        ),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: PosTheme.kiotBlueLight,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
                tr(_lineCountText()),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: PosTheme.kiotBlue,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Chân hóa đơn: Xuất kho / Thông báo bếp + Thanh toán (Tạm tính ở màn thanh toán).
  /// Khung chữ cố định; số món / phiếu báo / tổng tiền / ghi chú cập nhật khi load.
  Widget _buildTabletOrderFooter({required bool canPay, required bool canOrder}) {
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: PosTheme.border)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Giảm giá đơn đặt ở màn thanh toán vẫn lưu trên bàn — hiện ra để tổng không «tự nhỏ đi».
          if (_tab.discount > 0) ...[
            _summaryRow('Giảm giá đơn', '-${_moneyFmt.format(_tab.discount)}'),
            const SizedBox(height: 4),
          ],
          _summaryRow(
            'Tổng tiền (${_lineCountText()})',
            _moneyFmt.format(_grandTotal),
            bold: true,
            blue: true,
            labelSize: 15,
          ),
          const SizedBox(height: 10),
          _buildInvoiceActionButtons(
            canPay: canPay,
            canOrder: canOrder,
            payLabel: 'Thanh toán (F9)',
            height: 52,
            onPay: _enterPaymentStage,
          ),
        ],
      ),
    );
  }

  /// Gym: phần lớn đơn chỉ là thẻ / gói tập (dịch vụ, không trừ kho) → chỉ hiện «Xuất kho»
  /// khi giỏ có hàng trừ kho (nước, thực phẩm bổ sung…).
  bool get _showWarehouseAction =>
      _warehouseSlipOn &&
      (_sellProfile != PosSellProfile.gym || _tab.cart.any((l) => l.product.showsWarehouseStock));

  bool get _showKitchenAction => _isTableOrderMode && _kitchenNotifyOn;

  /// Nút «Báo chế biến» / «Báo kho»: theo lựa chọn của cửa hàng (Ngành hàng & cách bán), mặc định theo ngành —
  /// trước đây khóa cứng: karaoke / salon không bật được báo chế biến.
  bool get _kitchenNotifyOn =>
      _industrySettings?.kitchenNotifyEnabled ?? _sellProfile.usesKitchenNotify;
  bool get _warehouseSlipOn =>
      _industrySettings?.warehouseSlipEnabled ?? _sellProfile.usesWarehouseSlip;

  Widget _invoiceSecondaryButton({
    required String label,
    String suffix = '',
    required VoidCallback? onPressed,
    required Color color,
    bool busy = false,
    bool keepLabelWhenBusy = false,
    double height = 48,
  }) {
    return OutlinedButton(
      onPressed: () {
        if (busy) return;
        onPressed?.call();
      },
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        disabledForegroundColor: color,
        backgroundColor: Colors.white,
        disabledBackgroundColor: Colors.white,
        side: BorderSide(color: color, width: 1.5),
        minimumSize: Size(0, height),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: busy && !keepLabelWhenBusy
          ? SizedBox(
              height: height * 0.4,
              width: height * 0.4,
              child: CircularProgressIndicator(strokeWidth: 2.4, color: color),
            )
          : FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '${tr(label)}$suffix',
                maxLines: 1,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
              ),
            ),
    );
  }

  /// Hàng nút dưới hóa đơn: Xuất kho · Thông báo · Thanh toán.
  Widget _buildInvoiceActionButtons({
    required bool canPay,
    required bool canOrder,
    required VoidCallback onPay,
    String payLabel = 'Thanh toán',
    double height = 52,
    bool payIsPrimaryFilled = true,
  }) {
    final cartOk = _tab.cart.isNotEmpty;
    final busy = _checkingOut || _parking;
    final showWh = _showWarehouseAction;
    final showKitchen = _showKitchenAction;
    final notifyBusy = _kitchenSending || busy;
    // Bấm được cả khi không còn món chờ — báo «không còn món để báo» (trước nút khóa, bấm không có phản hồi).
    final canNotify = showKitchen && !notifyBusy && canOrder;

    final secondaries = <Widget>[
      if (showWh)
        _invoiceSecondaryButton(
          label: _warehousePrinting
              ? 'Đang gửi…'
              // Giỏ trống: chưa có gì để báo — trước đây hiện «Đã báo kho» trên hóa đơn mới.
              : _hasWarehouseSlipPending() || !cartOk
                  ? 'Xuất kho'
                  : 'Đã báo kho',
          color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E)),
          busy: _warehousePrinting,
          height: height,
          onPressed: cartOk && !_warehousePrinting && !busy
              ? _onWarehouseSlipButtonTap
              : null,
        ),
        if (showKitchen)
        _invoiceSecondaryButton(
          // «Thông báo» trùng tên chuông thông báo hệ thống — gọi đúng việc nút làm.
          label: _kitchenActionWord,
          suffix: _kitchenActionCount > 0 ? ' ($_kitchenActionCount)' : '',
          color: PosTheme.kiotBlue,
          busy: _kitchenSending,
          keepLabelWhenBusy: true,
          height: height,
          onPressed: canNotify
              ? () => unawaited(_kitchenSendCurrentTable())
              : null,
        ),
    ];

    // Phục vụ (gọi món, không thu tiền): nút chính là «Gửi thu ngân» — trước là «Thanh toán» xám,
    // phải bấm vào ô báo lỗi mới thấy lối gửi thu ngân.
    final sendToCashier = !canPay && canOrder;
    final payEnabled = cartOk && (canPay || sendToCashier) && !busy &&
        !_tab.draftReadOnly && !_sendingToCashier;
    final payBg = sendToCashier
        ? _kiotBlue
        : (payIsPrimaryFilled ? PosTheme.payGreen : _kiotBlue);
    final payBtn = FilledButton(
      onPressed: () {
        if (busy) return;
        if (!cartOk) {
          unawaited(_showBlockingPayDialog(
            title: 'Chưa có hàng',
            message: tr('Thêm món vào đơn trước khi thanh toán.'),
          ));
          return;
        }
        if (sendToCashier) {
          // Chỉ xem: trước đây bấm nút xám không có phản hồi gì.
          if (_tab.draftReadOnly) {
            _guardReadOnlyEdit(
              message: _tab.lockedByLabel != null
                  ? tr('Bàn đang mở trên ${_tab.lockedByLabel} — không gửi thu ngân được')
                  : null,
            );
            return;
          }
          if (!_sendingToCashier) unawaited(_sendToCashier());
          return;
        }
        if (!canPay) {
          unawaited(_showBlockingPayDialog(
            title: 'Không có quyền thanh toán',
            message: tr('Tài khoản Order chỉ tạm tính — bấm «Gửi thu ngân» để thu ngân tính tiền.'),
            actionLabel: 'Gửi thu ngân',
            onAction: _sendToCashier,
          ));
          return;
        }
        onPay();
      },
      style: FilledButton.styleFrom(
        backgroundColor: payEnabled ? payBg : (SboxColors.posApp ? SboxColors.slate100 : SboxColors.slate300),
        foregroundColor: payEnabled ? Colors.white : SboxColors.slate600,
        disabledBackgroundColor: SboxColors.posApp ? SboxColors.slate100 : SboxColors.slate300,
        disabledForegroundColor: SboxColors.slate600,
        minimumSize: Size(0, height),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
      ),
      // Nút hẹp (điện thoại, cùng hàng với tổng tiền): thu nhỏ chữ thay vì cắt «Thanh to…».
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              tr(sendToCashier
                  ? (_sendingToCashier ? 'Đang gửi…' : 'Gửi thu ngân')
                  : payLabel),
              maxLines: 1,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            // Nút xám vì bàn đang mở trên máy khác — ghi lý do ngay dưới nhãn.
            if (_tab.draftReadOnly && cartOk)
              Text(
                tr(_tab.lockedByLabel != null ? 'Chỉ xem · bàn mở trên máy khác' : 'Chỉ xem'),
                maxLines: 1,
                style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 11),
              ),
          ],
        ),
      ),
    );

    if (secondaries.isEmpty) {
      return SizedBox(height: height, child: payBtn);
    }

    return Row(
      children: [
        for (var i = 0; i < secondaries.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(flex: 2, child: secondaries[i]),
        ],
        const SizedBox(width: 8),
        Expanded(flex: 3, child: payBtn),
      ],
    );
  }

  /// Bước 3: thanh toán — giữ giỏ bên trái để đối chiếu món.
  Widget _buildTabletPaymentStage(PermissionProvider perm) {
    final canPay = perm.canPosPay();
    final widePay = MediaQuery.sizeOf(context).width >= 900;
    // Thanh Tạm tính / Hoàn tất (+ nút in khi màn hẹp).
    Widget actionBar({required bool printChips}) => PosKeyboardBuilder(
          builder: (context, kbOpen, kbHeight) => (kbHeight >= 520)
              ? Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(top: BorderSide(color: PosTheme.border)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: _tab.cart.isEmpty && _isSplitBill
              ? Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: (_checkingOut || _parking || _splitBillBusy)
                            ? null
                            : () => unawaited(_deleteCurrentSplitBill()),
                        icon: const Icon(Icons.delete_outline),
                        label: Text(tr('Xóa hóa đơn')),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.red.shade700,
                          minimumSize: const Size(0, 56),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () {
                          setState(() {
                            _tabletPaymentStage = false;
                            _paymentQrOverlayDismissed = false;
                          });
                          _scheduleCustomerDisplayPublish(delayMs: 50);
                        },
                        icon: const Icon(Icons.add),
                        label: Text(tr('Thêm món')),
                        style: FilledButton.styleFrom(
                          backgroundColor: _kiotBlue,
                          minimumSize: const Size(0, 56),
                        ),
                      ),
                    ),
                  ],
                )
              : _buildCheckoutActions(
                  canPay: canPay,
                  canOrder: perm.canPosOrder(),
                  busy: _checkingOut || _parking || _provisionalPrinting,
                  onComplete: _checkoutTapped,
                  height: 56,
                  radius: 10,
                  // Tiền thối ghi ngay trên nút — không phải cuộn tìm dòng «Tiền trả khách».
                  completeLabel: _changeAmount > 0
                      ? '${tr('HOÀN TẤT')} (F9) · ${tr('Tiền trả khách')} ${_moneyFmt.format(_changeAmount)}'
                      : 'HOÀN TẤT THANH TOÁN (F9)',
                  completeFontSize: 16,
                  showQuickPrintChips: printChips,
                ),
        )
              : const SizedBox.shrink(),
        );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: SboxColors.posApp ? SboxColors.chrome : _kiotBlue,
          child: SizedBox(
            height: _KiotLayout.topBarHeight,
            child: Row(
              children: [
                IconButton(
                  tooltip: tr('Quay lại hóa đơn'),
                  icon: const Icon(Icons.arrow_back, color: _barFg),
                  onPressed: () {
                    setState(() {
                      _tabletPaymentStage = false;
                      _paymentQrOverlayDismissed = false;
                    });
                    _scheduleCustomerDisplayPublish(delayMs: 50);
                  },
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    tr('${tr('Thanh toán · ')}${_tab.serviceResourceName ?? 'Đơn hàng'}'
                        '${(_tab.draftOrderNo ?? '').isNotEmpty ? ' · ${_tab.draftOrderNo}' : ''}'),
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _barFg,
                      fontWeight: FontWeight.w600,
                      fontSize: 16,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
              ],
            ),
          ),
        ),
        _buildExpiryLotBanner(),
        Expanded(
          child: widePay
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 4,
                      child: ColoredBox(
                        color: Colors.white,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              height: 48,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              alignment: Alignment.centerLeft,
                              decoration: const BoxDecoration(
                                color: SboxColors.slate50,
                                border: Border(
                                    bottom:
                                        BorderSide(color: PosTheme.border)),
                              ),
                              child: Text(
                                tr('${_paymentOrderTitle()} · ${_lineCountText()} · ${_moneyFmt.format(_grandTotal)} đ'),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                  color: PosTheme.textPrimary,
                                ),
                              ),
                            ),
                            // Bảng giá đổi giá cả giỏ → đặt ngay trên danh sách món (cột phải dành cho tiền).
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                              child: _buildPriceListTile(),
                            ),
                            Expanded(child: _buildDesktopCartColumn(forPayment: true)),
                            // Nút in ở đáy cột trái — trước đây chiếm một hàng riêng trải cả màn.
                            Container(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                              decoration: const BoxDecoration(
                                border: Border(top: BorderSide(color: PosTheme.border)),
                              ),
                              child: _buildCheckoutQuickPrintChips(),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const VerticalDivider(
                        width: 1, thickness: 1, color: PosTheme.border),
                    Expanded(
                      flex: 6,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: ListView(
                              padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                              children: [
                                _buildPaymentSummaryContent(
                                  showPriceList: false,
                                  wideLayout: true,
                                ),
                              ],
                            ),
                          ),
                          // Tạm tính / Hoàn tất chỉ dưới cột phải, sát phần tiền.
                          actionBar(printChips: false),
                        ],
                      ),
                    ),
                  ],
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  children: [_buildPaymentSummaryContent()],
                ),
        ),
        if (!widePay) actionBar(printChips: true),
      ],
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        Positioned.fill(child: _paymentQrOverlayLayer()),
      ],
    );
  }

  Widget _buildMobileTopBar() {
    final inHub = PosHubScope.of(context);
    final tableMode = _isTableOrderMode;
    // «Mang về» trên điện thoại (sơ đồ bàn là màn chính): đơn không gắn bàn trước đây không có nút quay lại —
    // phải vào Menu → Trang chủ → Bán hàng. Hiện nút về sơ đồ như BACK hệ thống (_onSystemBack).
    final backToFloor = tableMode || (_useFloorAsPrimary && !_floorMapVisible);
    const onBlue = SboxColors.darkChrome;
    const barFg = onBlue ? SboxColors.onChrome : PosTheme.textPrimary;
    final bar = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(backToFloor || inHub ? 4 : 12, 4, 4, 0),
          child: Row(
            children: [
              if (backToFloor)
                IconButton(
                  key: const ValueKey('pos-mobile-back-to-floor'),
                  constraints: _KiotLayout.topBarActionTap,
                  tooltip: tr(tableMode ? 'Thoát bàn' : 'Về sơ đồ bàn'),
                  icon: const Icon(Icons.arrow_back_ios_new,
                      color: onBlue ? SboxColors.onChrome : PosTheme.kiotBlue, size: 18),
                  onPressed: () => unawaited(_returnToFloorMap()),
                ),
              if (backToFloor) _KiotLayout.topBarActionGap,
              Expanded(
                // Tên bàn dài («Bàn T12 · Tầng 2») trên V2s bị cắt còn «Bàn T…»: cho xuống 2 dòng, chữ nhỏ lại.
                child: Builder(builder: (context) {
                  final title = tr(tableMode && (_tab.serviceResourceName ?? '').isNotEmpty
                      ? _tab.serviceResourceName!
                      : 'Bán hàng');
                  return Text(
                    title,
                    maxLines: 2,
                    style: TextStyle(
                      fontSize: title.length > 10 ? 15 : 18,
                      height: 1.15,
                      fontWeight: FontWeight.bold,
                      color: barFg,
                    ),
                    overflow: TextOverflow.ellipsis,
                  );
                }),
              ),
              ..._spacedTopBarActions([
                IconButton(
                  constraints: _KiotLayout.topBarActionTap,
                  tooltip: tr(_systemUnreadNotifications > 0
                      ? 'Thông báo ($_systemUnreadNotifications)'
                      : 'Thông báo hệ thống'),
                  onPressed: () {
                    unawaited(_refreshSystemUnreadNotifications());
                    unawaited(_openSystemNotifications());
                  },
                  icon: Badge(
                    isLabelVisible: _systemUnreadNotifications > 0,
                    label: Text(tr(_systemUnreadNotifications > 99
                        ? '99+'
                        : '$_systemUnreadNotifications')),
                    child: const Icon(
                      Icons.notifications_outlined,
                      color: barFg,
                    ),
                  ),
                ),
                if (_printBadgeCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 2, right: 2),
                    child: TextButton.icon(
                      onPressed: _openPendingPrintQueue,
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xFFEA580C),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(48, 36),
                        tapTargetSize: MaterialTapTargetSize.padded,
                      ),
                      icon: const Icon(Icons.print_disabled_outlined, size: 18),
                      label: Text(
                        tr('In treo ($_printBadgeCount)'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 12),
                      ),
                    ),
                  )
                else
                  PosPendingPrintIconButton(
                    pendingCount: _printBadgeCount,
                    onTap: _openPendingPrintQueue,
                    iconColor: barFg,
                    compact: true,
                  ),
                IconButton(
                  constraints: _KiotLayout.topBarActionTap,
                  icon: const Icon(Icons.menu, color: barFg),
                  tooltip: tr('Menu'),
                  onPressed: _openPosMenu,
                ),
              ]),
            ],
          ),
        ),
        // Điện thoại: bản máy tính có chip «Đang mở trên máy khác» ở đầu đơn, điện thoại không có —
        // chỉ biết khi bấm sửa ra toast «Chỉ xem». Hiện dải rõ ai đang giữ bàn.
        if (_tab.draftReadOnly) _buildMobileReadOnlyStrip(),
        if (_showRetailInvoiceTabs)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
            child: SizedBox(
              height: 34,
              child: Row(
              children: [
                Expanded(
                  child: ListView(
                controller: _tabScrollCtrl,
                scrollDirection: Axis.horizontal,
                children: [
                  if (_industryUsesTables) ...[
                    Material(
                      color: PosTheme.kiotBlueLight,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: _openResourceFloor,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.table_restaurant_outlined,
                                  color: PosTheme.kiotBlue, size: 18),
                              const SizedBox(width: 4),
                              Text(
                                tr((_tab.serviceResourceName ?? '').isNotEmpty
                                    ? _tab.serviceResourceName!
                                    : 'Bàn'),
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: PosTheme.kiotBlue,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (_industrySettings?.enableSessionPacks == true) ...[
                    if (_industryUsesTables) const SizedBox(width: 6),
                    Material(
                      color: PosTheme.kiotBlueLight,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: _openSessionRedeem,
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.confirmation_number_outlined,
                                  color: PosTheme.kiotBlue, size: 18),
                              SizedBox(width: 4),
                              Text(tr('Trừ buổi'),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: PosTheme.kiotBlue,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  for (var i = 0; i < _tabs.length; i++) ...[
                    _invoiceTabChip(i, onBlue: onBlue),
                    const SizedBox(width: 6),
                  ],
                  ..._pendingSlotChips(onBlue: onBlue, gap: 0),
                ],
                  ),
                ),
                // Nút «+» ghim ngoài danh sách cuộn: nhiều hóa đơn vẫn luôn thấy, không bị cắt mép phải.
                const SizedBox(width: 6),
                Material(
                  color: PosTheme.kiotBlueLight,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _slotOpBusy ? null : _newTab,
                    child: const SizedBox(
                      width: 44,
                      height: 40,
                      child: Icon(Icons.add,
                          color: PosTheme.kiotBlue, size: 20),
                    ),
                  ),
                ),
              ],
            ),
            ),
          ),
        if (!SboxColors.posApp) const Divider(height: 1, color: PosTheme.border),
      ],
    );
    return Material(color: SboxColors.appBarBg(Colors.white), child: bar);
  }

  /// Dải «Chỉ xem» dưới thanh trên (điện thoại) — cùng hành vi chip đầu đơn bản máy tính.
  Widget _buildMobileReadOnlyStrip() {
    final holder = _tab.lockedByLabel;
    return Material(
      key: const ValueKey('pos-mobile-readonly-strip'),
      color: SboxColors.warning.withValues(alpha: 0.12),
      child: InkWell(
        onTap: holder == null
            ? () => unawaited(_forceClaimActiveDraft(forceTake: false))
            : () => _guardReadOnlyEdit(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: Row(
            children: [
              Icon(holder == null ? Icons.lock_open_outlined : Icons.lock_outline,
                  size: 16, color: SboxColors.warning),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  holder == null
                      ? tr('Tạm rời · bấm để mở lại')
                      : tr('Chỉ xem · Đang mở trên máy khác: $holder'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: SboxColors.warning,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileSellActionBar() {
    if (_tableAttachBusy && _tab.cart.isEmpty) {
      return const SizedBox.shrink();
    }
    final tableMode = _isTableOrderMode;
    return Material(
      color: (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
        child: Row(
          children: [
            Expanded(
              flex: tableMode ? 2 : 1,
              child: FilledButton.icon(
                onPressed: _openMobileProductPicker,
                icon: Icon(
                  tableMode
                      ? Icons.restaurant_menu_rounded
                      : Icons.inventory_2_outlined,
                  size: 18,
                ),
                // Một dòng: «Chọn gói / dịch vụ» (gym, spa) trước xuống 2 dòng, nút cao lệch nút «Quét mã».
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    tr(_sellProfile.pickCatalogLabel),
                    maxLines: 1,
                    style: const TextStyle(fontSize: 14),
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: PosTheme.kiotBlue,
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
            if (tableMode) ...[
              if (_industrySettings?.sellProfile ==
                  PosSellProfile.restaurant) ...[
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: OutlinedButton.icon(
                    onPressed: _checkingOut || _parking
                        ? null
                        : () => unawaited(_returnToFloorMap()),
                    icon: const Icon(Icons.table_restaurant_outlined, size: 18),
                    label: Text(
                      tr('Phòng bàn'),
                      style: const TextStyle(fontSize: 13),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: PosTheme.kiotBlue,
                      side: const BorderSide(color: PosTheme.kiotBlue),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
              ],
              if (_printSettings.showCupLabelManualButton) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: !_cupLabelActionEnabled
                        ? null
                        : () => unawaited(_printPendingCupLabels()),
                    icon: const Icon(Icons.sticky_note_2_outlined, size: 18),
                    label: Text(
                      tr(_cupLabelPendingCount > 0
                          ? 'Tem ($_cupLabelPendingCount)'
                          : 'Tem'),
                      style: const TextStyle(fontSize: 13),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand400 : Color(0xFF0D9488)),
                      side: BorderSide(
                        color: !_cupLabelActionEnabled
                            ? PosTheme.border
                            : (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand400 : Color(0xFF0D9488)),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
              ],
            ] else ...[
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _openMobileScan,
                  icon: const Icon(Icons.qr_code_scanner, size: 18),
                  label: Text(
                      tr(_mobileContinuousScan ? 'Quét liên tục' : 'Quét mã'),
                      style: const TextStyle(fontSize: 14)),
                  style: FilledButton.styleFrom(
                    backgroundColor: PosTheme.kiotBlue,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
              ),
              // Tùy chọn quét liên tục: bật/tắt nhanh ngay cạnh nút quét.
              Tooltip(
                message: tr(_mobileContinuousScan
                    ? 'Đang quét liên tục · chạm để tắt'
                    : 'Bật quét liên tục (bíp mỗi mã)'),
                child: IconButton(
                  onPressed: _toggleMobileContinuousScan,
                  icon: Icon(
                    _mobileContinuousScan
                        ? Icons.repeat_on_outlined
                        : Icons.repeat_outlined,
                    color: _mobileContinuousScan
                        ? PosTheme.kiotBlue
                        : SboxColors.slate400,
                  ),
                ),
              ),
            ],
            // Sổ tay bán nhanh: giao diện mobile không có thanh tiêu đề giỏ
            // (_buildCartHeader chỉ dùng ở desktop/tablet) nên phải có nút riêng ở đây,
            // nếu không máy POS như V2s / C20 không mở được sổ tay.
            Tooltip(
              message: tr('Sổ tay bán nhanh'),
              child: IconButton(
                onPressed: () => unawaited(_openQuickSellNotes()),
                icon: const Icon(Icons.menu_book_outlined,
                    color: PosTheme.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobileSellCartBody() {
    if (_tableAttachBusy && _tab.cart.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: PosTheme.kiotBlue),
      );
    }
    if (_tab.cart.isEmpty) {
      if (_isTableOrderMode) {
        final table = (_tab.serviceResourceName ?? '').trim();
        return PosEmptyCartBrand(
          hint: tr(table.isEmpty
              ? 'Tìm và thêm ${_sellProfile.lineUnit} vào phiếu'
              : '$table · ${_sellProfile.emptyCartHint}'),
          below: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FilledButton.icon(
                onPressed: _openMobileProductPicker,
                icon: const Icon(Icons.restaurant_menu_rounded),
                label: Text(tr(_sellProfile.pickCatalogLabel)),
                style: FilledButton.styleFrom(
                  backgroundColor: PosTheme.kiotBlue,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 24, vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
              if (_isSplitBill) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: (_checkingOut || _parking || _splitBillBusy)
                      ? null
                      : () => unawaited(_deleteCurrentSplitBill()),
                  icon: const Icon(Icons.delete_outline),
                  label: Text(tr('Xóa hóa đơn tách')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                  ),
                ),
              ],
            ],
          ),
        );
      }
      return PosEmptyCartBrand(
        hint: tr(_sellProfile.emptyCartHint),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      itemCount: _tab.cart.length,
      separatorBuilder: (_, __) => const SizedBox(height: 4),
      itemBuilder: (ctx, i) {
        final cartIndex = _tab.cart.length - 1 - i;
        final line = _tab.cart[cartIndex];
        final index = _tab.cart.length - i;
        return _buildMobileCartCard(line, index, cartIndex);
      },
    );
  }

  /// Thanh tổng tiền + nút dưới giỏ (điện thoại), 2 hàng gọn: «số món · tổng tiền» (một dòng chữ)
  /// rồi «Xuất kho / Thông báo · Thanh toán» (44dp) sát mép dưới. Trước: dòng tổng 13–18px + nút
  /// 48dp + đệm 8 → ~100dp, che bớt giỏ trên V2s.
  Widget _buildMobileCheckoutBar(PermissionProvider perm, bool canPay) {
    final inHub = PosHubScope.of(context);
    final hasQr = _resolveTransferPaymentQr() != null;

    final qrButton = IconButton(
      visualDensity: VisualDensity.compact,
      tooltip: tr('Mã QR thanh toán'),
      onPressed: () {
        final qr = _resolveTransferPaymentQr();
        if (qr == null) return;
        final panelTitle = qr.isTingee
            ? 'Tingee QR thanh toán'
            : 'VietQR thanh toán';
        final dialogTitle = qr.isTingee
            ? 'Quét Tingee QR thanh toán'
            : 'Quét VietQR thanh toán';
        showPosVietQrPaymentDialog(
          context,
          accounts: _accountsForTransferQr(tingee: qr.isTingee),
          amount: qr.amount,
          preferredAccountId: qr.preferredAccountId,
          description: qr.description,
          title: panelTitle,
          dialogTitle: dialogTitle,
          lockAccountSelection: qr.isTingee,
          onAccountChanged: _onTransferQrAccountChanged,
        );
      },
      icon: const Icon(Icons.qr_code_2, color: _kiotBlue, size: 26),
    );

    // Đang mở bàn có món: giỏ chưa nạp xong — trước chớp «Chưa có hàng · 0 đ» rồi mới hiện món.
    final attachLoading = _tableAttachBusy && _tab.cart.isEmpty;
    final amount = Text(
      attachLoading ? '' : tr('${_moneyFmt.format(_grandTotal)} đ'),
      maxLines: 1,
      style: const TextStyle(
        fontSize: 17,
        height: 1.15,
        fontWeight: FontWeight.bold,
        color: _kiotBlue,
      ),
    );
    final countLabel = Text(
      tr(attachLoading
          ? 'Đang tải $_resNoun…'
          : _tab.cart.isEmpty
              ? 'Chưa có hàng'
              : 'Tổng (${_lineCountText()})'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary),
    );

    final actions = _buildInvoiceActionButtons(
      canPay: canPay,
      canOrder: perm.canPosOrder(),
      payLabel: 'Thanh toán',
      height: 44,
      payIsPrimaryFilled: false,
      onPay: () => _openMobilePaymentScreen(perm),
    );

    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Giảm giá đơn đặt ở màn thanh toán (đóng mà chưa thu) vẫn lưu trên bàn: trước đây tổng 126.000
        // trong khi các dòng cộng 140.000, không ghi giảm ở đâu.
        if (_tab.discount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(tr('Giảm giá đơn'),
                      style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                ),
                Text('-${_moneyFmt.format(_tab.discount)} đ',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Colors.red.shade700)),
              ],
            ),
          ),
        SizedBox(
          // Nút QR (nếu có) thu nhỏ vào đúng chiều cao dòng chữ — không làm dòng tổng cao thêm.
          height: 28,
          child: Row(
            children: [
              Expanded(child: countLabel),
              if (hasQr)
                SizedBox(width: 36, height: 28, child: FittedBox(child: qrButton)),
              FittedBox(fit: BoxFit.scaleDown, child: amount),
            ],
          ),
        ),
        const SizedBox(height: 2),
        actions,
      ],
    );

    return Material(
      elevation: 6,
      color: Colors.white,
      child: SafeArea(
        top: false,
        bottom: !inHub,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: PosTheme.border)),
          ),
          child: body,
        ),
      ),
    );
  }

  Future<void> _openMobileCameraScan() async {
    final code = await scanBarcodeWithCamera(context);
    if (code != null && code.trim().isNotEmpty) {
      await _onBarcodeScanned(code, mergeIfSame: _mobileMergeSameOnAdd);
    }
  }

  Future<void> _openMobileContinuousScan() async {
    await scanBarcodeContinuously(
      context,
      onScan: (code) =>
          _onBarcodeScanned(code, mergeIfSame: _mobileMergeSameOnAdd),
    );
    if (mounted) setState(() {});
  }

  /// Nút «Quét mã» mở quét liên tục hay quét một lần tùy tùy chọn đã nhớ.
  Future<void> _openMobileScan() async {
    if (_mobileContinuousScan) {
      await _openMobileContinuousScan();
    } else {
      await _openMobileCameraScan();
    }
  }

  Future<void> _loadMobileScanPref() async {
    try {
      final on =
          (await SharedPreferences.getInstance()).getBool(_kContinuousScanKey);
      if (!mounted || on == null) return;
      setState(() => _mobileContinuousScan = on);
    } catch (_) {}
  }

  void _toggleMobileContinuousScan() {
    setState(() => _mobileContinuousScan = !_mobileContinuousScan);
    unawaited(SharedPreferences.getInstance()
        .then((p) => p.setBool(_kContinuousScanKey, _mobileContinuousScan))
        .catchError((_) => false));
    NotificationOverlayManager().showInfo(
      title: _mobileContinuousScan ? 'Đã bật quét liên tục' : 'Đã tắt quét liên tục',
      message: tr(_mobileContinuousScan
          ? 'Quét nhiều mã liên tục, bíp mỗi mã; bấm «Xong» để dừng.'
          : 'Quét một mã rồi tự đóng.'),
    );
  }

  /// Đơn giá + chiết khấu của một dòng: popup nổi giữa màn trên mọi kích thước (trước: máy rộng
  /// mở xổ trong giỏ, điện thoại chỉ sửa được chiết khấu — không đổi được đơn giá).
  /// Ô nào thiếu quyền thì khoá ô đó. Đóng bằng «Áp dụng» hoặc chạm ra ngoài đều lưu vào đơn.
  Future<void> _openLinePricePopup(_SellCartLine line) async {
    final perm = context.read<PermissionProvider>();
    final canPrice = perm.canPosPriceEdit();
    final canDiscount = perm.canPosDiscount();
    if (!canPrice && !canDiscount) {
      NotificationOverlayManager().showError(
        title: tr('Không đủ quyền'),
        message: tr('Cần quyền «Sửa giá khi bán» hoặc «Giảm giá khi bán» — nhờ quản lý tick trong Phân quyền'),
      );
      return;
    }
    if (!_guardReadOnlyEdit()) return;
    _collapseExpandedCartRow();
    line.priceCtrl.text = _posLinePriceText(line.unitPrice);
    final readOnly = _tab.draftReadOnly;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          void refresh() => setDialog(() {});
          final kb = MediaQuery.viewInsetsOf(ctx).bottom > 0;
          InputDecoration box({String? suffix}) => InputDecoration(
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                suffixText: suffix,
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              );
          final net = (line.lineGross - line.discountAmount).clamp(0, double.infinity);
          return Dialog(
            insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: kb ? 8 : 24),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 520,
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(16, kb ? 8 : 14, 12, 4),
                    child: Row(
                      children: [
                        const Icon(Icons.sell_outlined, size: 20, color: _kiotBlue),
                        const SizedBox(width: 8),
                        // Tên hàng xuống dòng riêng: chung dòng tiêu đề bị cắt «Giá & chiết khấu · D…».
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                tr('Giá & chiết khấu'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                              Text(
                                line.product.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 13,
                                  color: PosTheme.textSecondary,
                                  height: 1.25,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: FilledButton.styleFrom(
                            backgroundColor: _kiotBlue,
                            visualDensity: VisualDensity.compact,
                          ),
                          child: Text(tr('Áp dụng')),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              SizedBox(
                                width: 84,
                                child: Text(tr('Đơn giá'), style: const TextStyle(fontSize: 13)),
                              ),
                              Expanded(
                                child: PosNoSoftKeyboardField(
                                  controller: line.priceCtrl,
                                  allowDecimal: true,
                                  textAlign: TextAlign.right,
                                  keypadTitle: 'Đơn giá',
                                  enabled: !readOnly && canPrice,
                                  decoration: box(suffix: tr('đ')),
                                  style: const TextStyle(fontSize: 14),
                                  onChanged: (v) async {
                                    await _applyLinePriceInput(line, v);
                                    if (mounted) setState(() {});
                                    refresh();
                                  },
                                ),
                              ),
                            ],
                          ),
                          if (!canPrice)
                            Padding(
                              padding: const EdgeInsets.only(top: 4, left: 84),
                              child: Text(tr('Không có quyền «Sửa giá khi bán»'),
                                  style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                            ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              SizedBox(
                                width: 84,
                                child: Text(tr('Chiết khấu'), style: const TextStyle(fontSize: 13)),
                              ),
                              _lineDiscountChip(line, true, onChanged: refresh),
                              const SizedBox(width: 4),
                              _lineDiscountChip(line, false, onChanged: refresh),
                              const SizedBox(width: 8),
                              Expanded(
                                child: PosNoSoftKeyboardField(
                                  controller: line.discountCtrl,
                                  enabled: !readOnly && canDiscount,
                                  allowDecimal: true,
                                  textAlign: TextAlign.right,
                                  keypadTitle: 'Chiết khấu dòng',
                                  decoration: box(suffix: tr(line.discountIsPercent ? '%' : 'đ')),
                                  style: const TextStyle(fontSize: 14),
                                  onChanged: (v) {
                                    if (!_guardReadOnlyEdit()) return;
                                    setState(() {
                                      line.discountInput = _parseMoneyInput(v);
                                      _syncPaidAmount();
                                    });
                                    refresh();
                                  },
                                ),
                              ),
                            ],
                          ),
                          if (canDiscount && !readOnly)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: line.discountIsPercent
                                  ? buildPosDiscountPresetChips(
                                      percents: const [5, 10, 15, 20, 25, 50],
                                      onPickPercent: (p) {
                                        _applyLineDiscountPreset(line, p);
                                        refresh();
                                      },
                                    )
                                  : buildPosDiscountMoneyPresetChips(
                                      moneyFmt: _moneyFmt,
                                      baseAmount: line.lineGross,
                                      onPickAmount: (a) {
                                        _applyLineDiscountAmountPreset(line, a);
                                        refresh();
                                      },
                                    ),
                            ),
                          if (!canDiscount)
                            Padding(
                              padding: const EdgeInsets.only(top: 4, left: 84),
                              child: Text(tr('Không có quyền «Giảm giá khi bán»'),
                                  style: const TextStyle(fontSize: 11, color: SboxColors.slate500)),
                            ),
                          const Divider(height: 24),
                          _priceSummaryRow(tr('Thành tiền (${NumberFormat('#,##0.###', 'vi_VN').format(line.qty)} × ${_moneyFmt.format(line.unitPrice)})'),
                              _moneyFmt.format(line.lineGross)),
                          if (line.discountAmount > 0)
                            _priceSummaryRow(tr('Chiết khấu dòng'),
                                '-${_moneyFmt.format(line.discountAmount)}',
                                color: Colors.red.shade700),
                          _priceSummaryRow(tr('Còn lại'), _moneyFmt.format(net), bold: true),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!mounted) return;
    setState(() => _commitLinePriceDiscount(line, scheduleSave: true));
  }

  Widget _priceSummaryRow(String label, String value, {Color? color, bool bold = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  style: TextStyle(fontSize: 13, color: color ?? SboxColors.slate700)),
            ),
            Text(
              value,
              style: TextStyle(
                fontSize: bold ? 16 : 13,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                color: color ?? (bold ? _kiotBlue : SboxColors.slate800),
              ),
            ),
          ],
        ),
      );

  /// Ghi chú / tùy chọn / topping của một dòng: popup nổi giữa màn trên mọi kích thước
  /// (trước: máy rộng mở xổ ngay trong giỏ → đẩy các món khác, ô đang gõ hay bị khuất).
  /// Đóng bằng «Xong» hoặc chạm ra ngoài đều ghi ghi chú vào đơn (đồng bộ).
  Future<void> _openLineNotePopup(_SellCartLine line) async {
    if (!_guardReadOnlyEdit()) return;
    _collapseExpandedCartRow();
    setState(() => _initLineNoteSelection(line));
    unawaited(_ensureLearnedNotes(line));
    if (_quickNotesFor(line).isEmpty) posArmWebImeForGesture();
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          void update(VoidCallback fn) {
            setState(fn);
            setDialog(() {});
          }

          final media = MediaQuery.sizeOf(ctx);
          // Bàn phím mở (tablet nằm ngang chỉ còn ~nửa màn): thu lề để ô nhập không bị cắt.
          final kb = MediaQuery.viewInsetsOf(ctx).bottom > 0;
          return Dialog(
            insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: kb ? 8 : 24),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 520,
                maxHeight: media.height * 0.85,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // «Xong» trên dòng tiêu đề (không đặt dưới đáy): bàn phím mở vẫn còn chỗ cho ô nhập.
                  Padding(
                    padding: EdgeInsets.fromLTRB(16, kb ? 8 : 14, 12, 4),
                    child: Row(
                      children: [
                        const Icon(Icons.sticky_note_2_outlined, size: 20, color: _kiotBlue),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            tr('Ghi chú · ${line.product.name}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: FilledButton.styleFrom(
                            backgroundColor: _kiotBlue,
                            visualDensity: VisualDensity.compact,
                          ),
                          child: Text(tr('Xong')),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PosLineQuickNotesPicker(
                            quickNotes: _quickNotesFor(line),
                            selected: line.selectedQuickNotes,
                            onSelectedChanged: (next) => update(() {
                              line.selectedQuickNotes
                                ..clear()
                                ..addAll(next);
                              _applyLineNoteFromPicker(line);
                            }),
                            extraController: line.noteCtrl,
                            // Có ghi chú nhanh → chọn chip trước, chưa bật bàn phím (bàn phím che chip).
                            autofocusExtra: _quickNotesFor(line).isEmpty,
                            itemLabel: line.product.name,
                            onExtraChanged: () => update(() => _applyLineNoteFromPicker(line)),
                            onAddQuickNote: (note) async {
                              await _learnQuickNote(line, note);
                              setDialog(() {});
                            },
                            onDeleteQuickNote: (note) async {
                              await _forgetQuickNote(line, note);
                              setDialog(() {});
                            },
                          ),
                          if (line.product.allowToppings &&
                              line.product.toppingOptions.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Text(tr('Tùy chọn thêm'),
                                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 6),
                            ...line.product.toppingOptions.map((o) {
                              final current = line.toppings
                                  .where((t) => t.id == o.toppingProductId)
                                  .firstOrNull;
                              return _toppingQtyRow(
                                name: o.toppingProductName,
                                unitPrice: o.extraPrice,
                                qty: current?.safeQty ?? 0,
                                onChanged: (next) {
                                  _setLineToppingQty(
                                    line,
                                    id: o.toppingProductId,
                                    name: o.toppingProductName,
                                    price: o.extraPrice,
                                    qty: next,
                                  );
                                  setDialog(() {});
                                },
                              );
                            }),
                          ],
                          if (line.product.hasToppingGroups) ...[
                            const SizedBox(height: 12),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(tr('Topping'),
                                      style: const TextStyle(
                                          fontSize: 12, fontWeight: FontWeight.w600)),
                                ),
                                TextButton(
                                  onPressed: () async {
                                    await _openCartLineToppings(line);
                                    setDialog(() {});
                                  },
                                  child: Text(
                                    tr(line.toppings.isEmpty
                                        ? 'Chọn topping'
                                        : 'Sửa (${line.toppings.length})'),
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                            if (line.toppings.isNotEmpty)
                              Text(
                                tr(line.toppings
                                    .map((t) =>
                                        '↳ ${posToppingNameWithQty(t.name, t.safeQty)} (+${_moneyFmt.format(t.price * t.safeQty)})')
                                    .join('\n')),
                                style: const TextStyle(fontSize: 12, color: SboxColors.violet),
                              ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (!mounted) return;
    setState(() => _commitLineNote(line, scheduleSave: true));
  }

  void _splitMobileCartLine(int cartIndex) {
    final line = _tab.cart[cartIndex];
    if (line.qty <= 1) return;
    setState(() {
      line.qty -= 1;
      final cloned = _SellCartLine(
        rowId: _nextCartRowId++,
        product: line.product,
        variantId: line.variantId,
        unitId: line.unitId,
        variant: line.variant,
        activeViewKey: line.activeViewKey,
        unitLabel: line.unitLabel,
        displayCode: line.displayCode,
        unitPrice: line.unitPrice,
        unitViews: line.unitViews,
        qty: 1,
        lineNote: line.lineNote,
        discountIsPercent: line.discountIsPercent,
        discountInput: line.discountInput,
      );
      cloned.toppings = [
        for (final t in line.toppings)
          _CartTopping(id: t.id, name: t.name, price: t.price, qty: t.qty),
      ];
      cloned.selectedQuickNotes
        ..clear()
        ..addAll(line.selectedQuickNotes);
      cloned.noteCtrl.text = line.noteCtrl.text;
      // Chia phần đã báo bếp / in tem / in kho theo SL mỗi dòng. Trước đây dòng gốc giữ nguyên
      // «đã báo 2» với SL 1, dòng tách «chưa báo» → server thấy tổng đã báo đủ, Báo bếp báo lỗi.
      double moveOver(double done) => (done - line.qty).clamp(0.0, cloned.qty).toDouble();
      cloned.kitchenSentQty = moveOver(line.kitchenSentQty);
      line.kitchenSentQty -= cloned.kitchenSentQty;
      cloned.cupLabelPrintedQty = moveOver(line.cupLabelPrintedQty);
      line.cupLabelPrintedQty -= cloned.cupLabelPrintedQty;
      cloned.warehouseSlipPrintedQty = moveOver(line.warehouseSlipPrintedQty);
      line.warehouseSlipPrintedQty -= cloned.warehouseSlipPrintedQty;
      if (cloned.kitchenSentQty > 0) {
        cloned.kitchenRound = line.kitchenRound;
        cloned.kitchenSentAt = line.kitchenSentAt;
        cloned.kitchenSentContent = line.kitchenSentContent;
      }
      _tab.cart.insert(cartIndex + 1, cloned);
      _syncPaidAmount();
    });
    _scheduleDraftAutosave();
  }

  /// Các dòng gộp được với [cartIndex] (cùng món / size / ĐVT / ghi chú / topping / chiết khấu).
  List<int> _mergeableLineIndexes(int cartIndex) {
    final line = _tab.cart[cartIndex];
    final matches = <int>[];
    for (var i = 0; i < _tab.cart.length; i++) {
      if (i == cartIndex) continue;
      final other = _tab.cart[i];
      final sameIdentity = other.product.id == line.product.id &&
          other.variantId == line.variantId &&
          other.unitId == line.unitId;
      final sameNoteDiscount = (other.lineNote ?? '') == (line.lineNote ?? '') &&
          other.discountIsPercent == line.discountIsPercent &&
          (other.discountInput - line.discountInput).abs() < 0.0001;
      final sameToppings = other.toppings.map((t) => '${t.id}:${t.price}x${t.safeQty}').join('|') ==
          line.toppings.map((t) => '${t.id}:${t.price}x${t.safeQty}').join('|');
      if (sameIdentity && sameNoteDiscount && sameToppings) {
        matches.add(i);
      }
    }
    return matches;
  }

  void _mergeMobileCartLine(int cartIndex) {
    final line = _tab.cart[cartIndex];
    final matches = _mergeableLineIndexes(cartIndex);
    if (matches.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Không thể gộp',
        message: tr('Chỉ gộp được dòng cùng sản phẩm, ghi chú, topping và chiết khấu.'),
      );
      return;
    }
    setState(() {
      var qtyToAdd = 0.0;
      for (final i in matches) {
        final other = _tab.cart[i];
        qtyToAdd += other.qty;
        // Cộng cả phần đã báo bếp / in tem / in kho — không thì phần đó bị báo lại lần nữa.
        line.kitchenSentQty += other.kitchenSentQty;
        line.kitchenSentContent ??= other.kitchenSentContent;
        line.cupLabelPrintedQty += other.cupLabelPrintedQty;
        line.warehouseSlipPrintedQty += other.warehouseSlipPrintedQty;
        if (line.kitchenRound == 0 && other.kitchenRound > 0) {
          line.kitchenRound = other.kitchenRound;
          line.kitchenSentAt = other.kitchenSentAt;
        }
      }
      line.qty += qtyToAdd;
      for (final i in matches.reversed) {
        _tab.cart[i].dispose();
        _tab.cart.removeAt(i);
      }
      _syncPaidAmount();
    });
    _scheduleDraftAutosave();
  }

  Future<void> _openMobileCustomerPicker() async {
    if (!_canViewCustomers) {
      _showNoCustomerPermission();
      return;
    }
    final qCtrl = TextEditingController(
      text: _isWalkInCustomerQuery(_tab._customerSearchCtrl.text)
          ? ''
          : _tab._customerSearchCtrl.text,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheet) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: DraggableScrollableSheet(
                expand: false,
                initialChildSize: 0.72,
                minChildSize: 0.4,
                maxChildSize: 0.92,
                builder: (_, scroll) => Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(tr('Chọn khách hàng'),
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          if (_canAddCustomers)
                          IconButton(
                            icon: const Icon(Icons.person_add_outlined),
                            onPressed: () async {
                              Navigator.pop(ctx);
                              await _openAddCustomer();
                            },
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        controller: qCtrl,
                        autofocus: true,
                        decoration: InputDecoration(
                          hintText: tr('Tên, SĐT, mã khách...'),
                          prefixIcon: const Icon(Icons.search, size: 20),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          isDense: true,
                        ),
                        onChanged: (v) async {
                          await _searchCustomers(v);
                          setSheet(() {});
                        },
                      ),
                    ),
                    ListTile(
                      leading: const CircleAvatar(
                        child: Icon(Icons.person_outline, size: 20),
                      ),
                      title: Text(tr(kPosWalkInCustomerLabel)),
                      // Khách lẻ có tên (đơn nháp / gõ tay) không phải «Người tiêu dùng» — không đánh dấu.
                      trailing: _tab.customer == null &&
                              _isWalkInCustomerQuery(_tab._customerSearchCtrl.text)
                          ? const Icon(Icons.check, color: _kiotBlue)
                          : null,
                      onTap: () {
                        // Chọn khách lẻ: xóa luôn chữ đang tìm (tên khách cũ) và bỏ kết quả tìm còn đang về.
                        qCtrl.clear();
                        _customerSearchDebounce?.cancel();
                        _customerSearchSeq++;
                        setState(() {
                          _tab.customer = null;
                          _tab._customerSearchCtrl.text =
                              kPosWalkInCustomerLabel;
                          _customerSuggestions = [];
                          // Khách lẻ không đổi điểm (máy chủ báo lỗi khi TT).
                          _tab.pointsToRedeem = 0;
                          _tab.pointsDiscount = 0;
                          _tab._pointsCtrl.clear();
                          _syncPaidAmount();
                        });
                        Navigator.pop(ctx);
                      },
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: ListView.builder(
                        controller: scroll,
                        itemCount: _customerSuggestions.length,
                        itemBuilder: (_, i) {
                          final c = _customerSuggestions[i];
                          return ListTile(
                            title: Text(tr(c.name)),
                            subtitle: Text(
                              tr([c.phone, c.customerCode]
                                  .where((e) => e != null && e.isNotEmpty)
                                  .join(' · ')),
                            ),
                            trailing: TextButton.icon(
                              onPressed: () => _openPurchaseHistory(c),
                              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                              icon: const Icon(Icons.receipt_long_outlined, size: 18),
                              label: Text(tr('Lịch sử mua')),
                            ),
                            onTap: () {
                              _selectCustomer(c);
                              Navigator.pop(ctx);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    qCtrl.dispose();
  }

  Future<void> _openMobilePriceListPicker({VoidCallback? onMutate}) async {
    if (_priceLists.isEmpty) {
      await _loadPriceLists();
    }
    final options = _priceLists.isNotEmpty
        ? _priceLists
        : [PosPriceList(id: '', name: 'Bảng giá chung')];
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Tiêu đề + lối vào thiết lập: trước đây chỉ chọn được, không biết tạo / sửa bảng giá ở đâu.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
              child: Row(children: [
                Expanded(
                  child: Text(tr('Chọn bảng giá'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                if (Provider.of<PermissionProvider>(context, listen: false).canEdit('PosProducts'))
                  TextButton.icon(
                    onPressed: () async {
                      Navigator.pop(ctx);
                      await Navigator.of(context).push(MaterialPageRoute<void>(
                          builder: (_) => PosHubScope.pushed(child: const PosPriceListsScreen())));
                      if (!mounted) return;
                      _priceOverrideCache.clear();
                      await _loadPriceLists();
                      if (mounted) setState(() {});
                    },
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: Text(tr('Thiết lập bảng giá')),
                  ),
              ]),
            ),
            if (_priceLists.length <= 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  tr('Tạo thêm bảng giá (giá sỉ, giá VIP, giá khuyến mãi theo ngày…) ở «Thiết lập bảng giá» '
                      'hoặc Trang chủ → POS → Bảng giá.'),
                  style: const TextStyle(fontSize: 12.5, color: PosTheme.textSecondary),
                ),
              ),
            const SizedBox(height: 4),
            ...options.map(
              (pl) {
                final bits = <String>[
                  if (pl.isDefault) 'Mặc định',
                  if (pl.validFrom != null || pl.validTo != null)
                    '${pl.validFrom != null ? DateFormat('dd/MM').format(pl.validFrom!) : '…'}'
                        '→${pl.validTo != null ? DateFormat('dd/MM').format(pl.validTo!) : '…'}',
                ];
                return ListTile(
                  title: Text(tr(pl.name)),
                  subtitle: bits.isEmpty ? null : Text(tr(bits.join(' · '))),
                  trailing: _tab.priceListId == pl.id ||
                          (_tab.priceListId == null &&
                              _tab.priceListLabel == pl.name)
                      ? const Icon(Icons.check, color: _kiotBlue)
                      : null,
                  onTap: () async {
                    // Áp bảng giá XONG rồi mới đóng sheet — tránh race
                    // setPay rebuild khi giá/tổng chưa đổi.
                    if (pl.id.isNotEmpty) {
                      await _selectPriceList(pl, onMutate: onMutate);
                    } else {
                      await _clearPriceListSelection(
                          label: pl.name, onMutate: onMutate);
                    }
                    if (ctx.mounted) Navigator.pop(ctx);
                  },
                );
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildMobilePaymentActionTile({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: PosTheme.border),
          ),
          child: Row(
            children: [
              Icon(icon, size: 22, color: _kiotBlue),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr(title),
                      style: const TextStyle(
                        fontSize: 13,
                        color: PosTheme.textSecondary,
                      ),
                    ),
                    Text(
                      tr(value),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: PosTheme.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openMobilePaymentScreen(PermissionProvider perm) async {
    if (_checkingOut) return;
    if (_tab.cart.isEmpty) {
      await _showBlockingPayDialog(
        title: 'Chưa có hàng',
        message: tr('Thêm món vào đơn trước khi thanh toán.'),
      );
      return;
    }
    if (!perm.canPosPay()) {
      await _showBlockingPayDialog(
        title: 'Không có quyền thanh toán',
        message: tr('Tài khoản Order chỉ tạm tính — bấm «Gửi thu ngân» để thu ngân tính tiền.'),
        actionLabel: 'Gửi thu ngân',
        onAction: _sendToCashier,
      );
      return;
    }
    if (!await _ensureOpenCashierShiftIfRequired()) return;
    if (!mounted) return;
    final canPay = perm.canPosPay();
    var paying = false;
    _orderDiscountPresetsVisible = false;
    _paymentQrOverlayDismissed = false;
    if (PosPaymentGatewayApi.isTingeeEnabled(_paymentGatewaySettings) &&
        _bankAccounts.isEmpty) {
      unawaited(_reloadPosBankAccounts().then((_) => _refreshMobilePay()));
    }
    if (_hasAutoConfirmTransferSelected()) {
      unawaited(_ensureTingeeTransferIntent());
    }
    final route = MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) => Scaffold(
          backgroundColor: SboxColors.slate100,
          appBar: AppBar(
            title: Text(tr('Thanh toán')),
            backgroundColor: SboxColors.appBarBg(Colors.white),
            foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
            elevation: 0,
          ),
          body: StatefulBuilder(
            builder: (ctx, setPay) {
              _mobilePaySetState = setPay;
                        final busy = paying || _checkingOut;
              return Stack(
                fit: StackFit.expand,
                children: [
                  Column(
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                      children: [
                        _buildMobilePaymentActionTile(
                          icon: Icons.person_outline,
                          title: 'Khách hàng',
                          // Không có quyền khách hàng: ghi rõ như ô tìm khách bản máy tính (trước ghi «Khách lẻ»
                          // như chọn được, bấm mới báo không có quyền).
                          value: _canViewCustomers || _tab.customer != null
                              ? _tabCustomerLabel(_tab)
                              : 'Khách lẻ — chưa có quyền xem khách hàng',
                          onTap: busy
                              ? () {}
                              : () async {
                                  await _openMobileCustomerPicker();
                                  setPay(() {});
                                },
                        ),
                        if (_tab.customer != null)
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () => _openPurchaseHistory(_tab.customer!),
                              icon: const Icon(Icons.receipt_long_outlined, size: 18),
                              label: Text(tr('Lịch sử mua hàng của khách')),
                            ),
                          ),
                        const SizedBox(height: 8),
                        _buildMobilePaymentActionTile(
                          icon: Icons.sell_outlined,
                          title: 'Bảng giá',
                          value: _tab.priceListLabel,
                          onTap: busy
                              ? () {}
                              : () async {
                                  await _openMobilePriceListPicker(
                                      onMutate: () => setPay(() {}));
                                  setPay(() {});
                                },
                        ),
                        const SizedBox(height: 14),
                        _buildPaymentSummaryContent(
                          forMobilePayment: true,
                          onMutate: busy ? null : () => setPay(() {}),
                        ),
                      ],
                    ),
                  ),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      child: _buildCheckoutActions(
                        canPay: canPay,
                        canOrder: perm.canPosOrder(),
                        busy: busy || _parking || _provisionalPrinting,
                        completeLabel: 'Hoàn thành',
                        completeFontSize: 17,
                        onPrintChipChanged: () => setPay(() {}),
                        onComplete: () async {
                          setPay(() => paying = true);
                          try {
                            await _checkoutTapped();
                          } finally {
                            if (ctx.mounted) {
                              setPay(() => paying = false);
                              if (_tab.cart.isEmpty) Navigator.pop(ctx);
                            }
                          }
                        },
                      ),
                    ),
                  ),
                ],
                  ),
                  Positioned.fill(
                    child: _paymentQrOverlayLayer(onChanged: () => setPay(() {})),
                  ),
                ],
              );
            },
          ),
        ),
    );
    _mobilePayRoute = route;
    try {
      await Navigator.of(context).push<void>(route);
    } finally {
      if (identical(_mobilePayRoute, route)) {
        _mobilePayRoute = null;
        _mobilePaySetState = null;
      }
    }
    if (mounted) setState(() {});
  }

  /// Màn thanh toán mobile (route riêng) đang mở — Tingee báo tiền về thì vẽ lại / đóng nó.
  Route<void>? _mobilePayRoute;
  StateSetter? _mobilePaySetState;

  void _refreshMobilePay() {
    final route = _mobilePayRoute;
    if (route == null || !route.isActive) return;
    _mobilePaySetState?.call(() {});
  }

  /// Đơn đã hoàn tất (Tingee tự chốt) → hạ màn thanh toán mobile về màn bán.
  void _closeMobilePayIfDone() {
    final route = _mobilePayRoute;
    if (route == null || !route.isActive || _tab.cart.isNotEmpty) return;
    final nav = route.navigator;
    if (nav == null) return;
    if (route.isCurrent) {
      nav.pop();
    } else {
      nav.removeRoute(route);
    }
  }

  Widget _buildMobileModeBar() {
    if (!_showRetailSellModeBar) return const SizedBox.shrink();
    return Material(
      color: SboxColors.slate50,
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            children: [
              _modeTab('Bán nhanh', _SellMode.quick, Icons.flash_on_outlined),
              const SizedBox(width: 8),
              _modeTab('Bán thường', _SellMode.normal, Icons.receipt_long_outlined),
              const SizedBox(width: 8),
              _modeTab(
                  'Giao hàng', _SellMode.delivery, Icons.local_shipping_outlined),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMobileCartCard(
      _SellCartLine line, int index, int cartIndex) {
    final hasNote = line.lineNote != null && line.lineNote!.isNotEmpty;
    final hasDiscount = line.discountAmount > 0;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _showMobileCartLineActions(line, cartIndex),
        child: Container(
          decoration: PosTheme.mobileCardDecoration(),
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PosProductImage(
                    productId: line.product.id,
                    imageUrl: line.product.imageUrl,

                    idFallback: false,
                    updatedAt: line.product.updatedAt,
                    size: 42,
                    borderRadius: 8,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(line.product.name),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                        const SizedBox(height: 2),
                        // Biến thể (size / màu) không phải đơn vị tính: «Size L · 38.000 đ» thay vì «38.000 đ/Size L».
                        Text(tr(line.variantId != null && line.unitLabel.isNotEmpty
                            ? '${line.unitLabel} · ${_moneyFmt.format(line.unitPrice)} đ'
                            : '${_moneyFmt.format(line.unitPrice)} đ/${line.unitLabel}'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: _kiotBlue,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (_lineTimerWidget(line, compact: true) case final w?) ...[
                          const SizedBox(height: 4),
                          w,
                        ],
                      ],
                    ),
                  ),
                  // Món có topping: nút topping ngay trên dòng — khỏi mở «…» rồi mới chọn.
                  if (line.product.allowToppings ||
                      line.product.hasToppingGroups ||
                      line.product.toppingOptions.isNotEmpty)
                    IconButton(
                      tooltip: tr(line.product.hasToppingGroups ? 'Chọn topping' : 'Tùy chọn thêm'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => unawaited(_openCartLineToppings(line)),
                      icon: Badge(
                        isLabelVisible: line.toppings.isNotEmpty,
                        label: Text('${line.toppings.fold<int>(0, (a, t) => a + t.safeQty)}'),
                        backgroundColor: SboxColors.violet,
                        child: const Icon(Icons.add_circle_outline, size: 24, color: SboxColors.violet),
                      ),
                    ),
                  IconButton(
                    tooltip: tr('Thêm chức năng'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () =>
                        _showMobileCartLineActions(line, cartIndex),
                    icon: const Icon(Icons.more_horiz, size: 22),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 2, right: 2),
                    child: Material(
                      color: SboxColors.dangerSoft,
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        onTap: () => _removeLine(cartIndex),
                        borderRadius: BorderRadius.circular(10),
                        child: const SizedBox(
                          width: 40,
                          height: 48,
                          child: Icon(
                            Icons.delete_rounded,
                            size: 22,
                            color: SboxColors.danger,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (hasDiscount ||
                  hasNote ||
                  line.toppings.isNotEmpty ||
                  (line.product.productType == PosProductType.combo &&
                      line.product.showComboComponentsOnSell &&
                      (line.product.comboLines?.isNotEmpty ?? false)) ||
                  _isTableOrderMode) ...[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  children: [
                    if (line.manualDiscountAmount > 0)
                      Text(
                        tr('CK -${_moneyFmt.format(line.manualDiscountAmount)}'),
                        style:
                            TextStyle(fontSize: 12, color: Colors.red.shade700),
                      ),
                    if (line.promoDiscount > 0)
                      Text(
                        tr('${_promoLineLabel(line.promoLabel)} -${_moneyFmt.format(line.promoDiscount)}'),
                        style: TextStyle(
                            fontSize: 12, color: SboxColors.okSwatch.shade800, fontWeight: FontWeight.w600),
                      ),
                    if (hasNote)
                      Text(
                        tr('↳ ${line.lineNote}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: _kiotBlue),
                      ),
                    if (line.toppings.isNotEmpty)
                      // Bấm dòng topping → mở lại popup topping để thêm tiếp.
                      InkWell(
                        onTap: () => unawaited(_openCartLineToppings(line)),
                        child: Text(
                          tr('↳ ${line.toppings.map((t) => '${posToppingNameWithQty(t.name, t.safeQty)} (+${_moneyFmt.format(t.price * t.safeQty)})').join(', ')}'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: SboxColors.violet,
                          ),
                        ),
                      ),
                    if (line.product.productType == PosProductType.combo &&
                        line.product.showComboComponentsOnSell &&
                        (line.product.comboLines?.isNotEmpty ?? false))
                      Text(
                        tr(
                            '↳ ${formatComboComponentsSubtitle(line.product.comboLines!, comboQty: line.qty)}'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E)),
                        ),
                      ),
                    if (_isTableOrderMode && line.kitchenFullySent)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: SboxColors.successSoft,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(tr(_kitchenPrepLabel(line)),
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: SboxColors.successText,
                          ),
                        ),
                      )
                    else if (_isTableOrderMode && line.kitchenHasPending)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: SboxColors.warningSoft,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          line.kitchenPendingQty <= 0
                              ? tr('Có bổ sung')
                              : tr(line.kitchenSentQty > 0
                                  ? 'Mới +${_qtyFmt.format(line.kitchenPendingQty)}'
                                  : 'Chưa báo bếp'),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: SboxColors.warningText,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  _mobileQtyButton(
                    icon: Icons.remove,
                    onTap: line.qty > 1 ? () => _adjustQty(line, -1) : null,
                    compact: true,
                  ),
                  SizedBox(
                    width: 44,
                    height: 34,
                    child: InkWell(
                      onTap: () => unawaited(_editLineQty(line)),
                      child: Center(
                        child: Text(
                          tr(line.qtyLabel),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            decoration: TextDecoration.underline,
                            decorationStyle: TextDecorationStyle.dotted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  _mobileQtyButton(
                    icon: Icons.add,
                    onTap: () => _adjustQty(line, 1),
                    primary: true,
                    compact: true,
                  ),
                  const Spacer(),
                  Text(tr('${_moneyFmt.format(line.lineTotal)} đ'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: PosTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showMobileCartLineActions(
      _SellCartLine line, int cartIndex) async {
    var views = line.unitViews;
    if (views.length <= 1) {
      views = await loadPosSellUnitViews(_api, line.product);
      if (!mounted) return;
      views = applyPosPriceListToViews(
          views, line.product, _currentPriceOverrides);
      if (views.length > 1) {
        setState(() => line.unitViews = views);
      }
    }
    if (!mounted) return;
    final perm = context.read<PermissionProvider>();
    final canMerge = cartIndex >= 0 &&
        cartIndex < _tab.cart.length &&
        _mergeableLineIndexes(cartIndex).isNotEmpty;
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: SboxColors.slate300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  tr(line.product.name),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (views.length > 1) ...[
                  const SizedBox(height: 10),
                  Text(
                    tr('Đơn vị tính'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: SboxColors.slate500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final v in views)
                        ChoiceChip(
                          label: Text(tr(v.label)),
                          selected: v.viewKey == line.activeViewKey,
                          onSelected: (_) =>
                              Navigator.pop(ctx, 'unit:${v.viewKey}'),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                _mobileLineActionTile(
                  icon: Icons.notes_outlined,
                  label: 'Ghi chú',
                  onTap: () => Navigator.pop(ctx, 'note'),
                ),
                if (line.product.allowToppings || line.product.hasToppingGroups)
                  _mobileLineActionTile(
                    icon: Icons.add_circle_outline,
                    label: line.product.hasToppingGroups
                        ? (line.toppings.isEmpty
                            ? 'Chọn topping'
                            : 'Topping (${line.toppings.length})')
                        : (line.toppings.isEmpty
                            ? 'Tùy chọn thêm'
                            : 'Tùy chọn (${line.toppings.length})'),
                    onTap: () => Navigator.pop(ctx, 'topping'),
                  ),
                // Phục vụ không sửa giá / chiết khấu — ẩn hẳn thay vì bấm vào mới báo thiếu quyền.
                if (perm.canPosPriceEdit() || perm.canPosDiscount())
                  _mobileLineActionTile(
                    icon: Icons.sell_outlined,
                    label: 'Giá & chiết khấu',
                    onTap: () => Navigator.pop(ctx, 'discount'),
                  ),
                _mobileLineActionTile(
                  icon: Icons.call_split_outlined,
                  label: 'Tách dòng',
                  enabled: line.qty > 1,
                  onTap: () => Navigator.pop(ctx, 'split'),
                ),
                _mobileLineActionTile(
                  icon: Icons.merge_type_outlined,
                  label: 'Gộp dòng',
                  // Mờ như «Tách dòng» khi không có dòng nào gộp được (trước bấm rồi mới báo lỗi).
                  enabled: canMerge,
                  onTap: () => Navigator.pop(ctx, 'merge'),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 48,
                  child: FilledButton.icon(
                    onPressed: () => Navigator.pop(ctx, 'delete'),
                    style: FilledButton.styleFrom(
                      backgroundColor: SboxColors.danger,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.delete_rounded, size: 22),
                    label: Text(tr('Xóa khỏi hóa đơn'),
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted || action == null) return;
    if (action.startsWith('unit:')) {
      final key = action.substring(5);
      final view = views.where((v) => v.viewKey == key).firstOrNull;
      if (view != null) await _switchUnit(line, view);
      return;
    }
    switch (action) {
      case 'note':
        await _openLineNotePopup(line);
      case 'topping':
        await _openCartLineToppings(line);
      case 'discount':
        await _openLinePricePopup(line);
      case 'split':
        if (line.qty > 1) _splitMobileCartLine(cartIndex);
      case 'merge':
        _mergeMobileCartLine(cartIndex);
      case 'delete':
        await _removeLine(cartIndex);
    }
  }

  void _setLineToppingQty(
    _SellCartLine line, {
    required String id,
    required String name,
    required double price,
    required int qty,
  }) {
    if (!_guardReadOnlyEdit()) return;
    final sigBefore = _kitchenLineSignature(line);
    setState(() {
      line.toppings.removeWhere((t) => t.id == id);
      if (qty > 0) {
        line.toppings.add(_CartTopping(
          id: id,
          name: name,
          price: price,
          qty: qty,
        ));
      }
      _renotifyKitchenOnLineChange(line, sigBefore);
      _syncPaidAmount();
      _scheduleDraftAutosave();
      _scheduleCustomerDisplayPublish();
    });
  }

  /// «KM <tên>» — bỏ chữ KM thừa khi tên chương trình đã bắt đầu bằng KM («KM KM T1 10»).
  static String _promoLineLabel(String? name) {
    final n = (name ?? '').trim();
    if (n.isEmpty) return 'KM';
    return n.toUpperCase().startsWith('KM') ? n : 'KM $n';
  }

  Widget _toppingQtyRow({
    required String name,
    required double unitPrice,
    required int qty,
    required ValueChanged<int> onChanged,
  }) {
    final q = qty < 0 ? 0 : qty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          // Chạm tên topping = +1 (vùng chạm lớn); nút −/+ 44px như nút số lượng trong giỏ —
          // trước đây IconButton compact ~36px, bấm trên máy POS hay trượt.
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: q >= 99 ? null : () => onChanged(q + 1),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(tr(name), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                    Text(
                      tr('+${_moneyFmt.format(unitPrice)} đ'
                          '${q > 1 ? ' × $q = ${_moneyFmt.format(unitPrice * q)} đ' : ''}'),
                      style: const TextStyle(color: _kiotBlue, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ),
          ),
          _toppingStepButton(
            icon: Icons.remove,
            onTap: q <= 0 ? null : () => onChanged(q - 1),
          ),
          SizedBox(
            width: 40,
            child: Text(
              '$q',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 17,
                color: q > 0 ? _kiotBlue : PosTheme.textSecondary,
              ),
            ),
          ),
          _toppingStepButton(
            icon: Icons.add,
            primary: true,
            onTap: q >= 99 ? null : () => onChanged(q + 1),
          ),
        ],
      ),
    );
  }

  Widget _toppingStepButton({
    required IconData icon,
    required VoidCallback? onTap,
    bool primary = false,
  }) {
    final enabled = onTap != null;
    return Material(
      color: primary && enabled ? _kiotBlue.withValues(alpha: 0.08) : Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: primary && enabled ? _kiotBlue : PosTheme.border),
          ),
          child: Icon(
            icon,
            size: 22,
            color: !enabled ? SboxColors.slate300 : (primary ? _kiotBlue : PosTheme.textPrimary),
          ),
        ),
      ),
    );
  }

  /// Món tự mở hộp chọn topping khi thêm vào giỏ. Mỗi lần bấm là một ly riêng: gộp vào dòng cũ thì topping chọn
  /// trong hộp áp cho mọi ly của dòng (tính tiền / trừ kho topping nhiều lần).
  bool _autoOpensToppingPopup(PosProduct p) =>
      p.autoOpenToppingPopup &&
      (p.hasToppingGroups || p.toppingOptions.isNotEmpty || p.allowToppings);

  Future<void> _openCartLineToppings(_SellCartLine line, {bool auto = false}) async {
    var options = line.product.toppingGroupItems;
    if (options.isEmpty) {
      options = line.product.toppingOptions;
    }
    if (options.isEmpty &&
        (line.product.allowToppings || line.product.toppingGroupIds.isNotEmpty)) {
      final res = await _api.getPosProduct(line.product.id);
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] is Map<String, dynamic>) {
        final fresh =
            PosProduct.fromJson(res['data'] as Map<String, dynamic>);
        line.product = fresh;
        options = fresh.toppingGroupItems.isNotEmpty
            ? fresh.toppingGroupItems
            : fresh.toppingOptions;
      }
    }
    if (options.isEmpty) {
      // Tự mở khi thêm món (món bật «cho chọn topping» nhưng nhóm đã xóa / trống): bỏ qua, không báo mỗi lần bấm.
      if (auto) return;
      NotificationOverlayManager().showWarning(
        title: 'Chưa có topping',
        message: tr('Gắn nhóm topping hoặc tùy chọn thêm trong hàng hóa'),
      );
      return;
    }
    final qtyById = <String, int>{
      for (final t in line.toppings) t.id: t.safeQty,
    };
    // Popup nổi giữa màn (trước: bảng trượt dưới đáy — tablet ngang thành dải rộng, danh sách thấp).
    // «Xong, thêm ly nữa»: lưu ly này rồi thêm ngay một ly cùng món và mở lại popup cho ly mới.
    var addAnother = false;
    final confirmed = await showDialog<List<_CartTopping>>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModal) {
            List<_CartTopping> picks() => options
                .where((o) => (qtyById[o.toppingProductId] ?? 0) > 0)
                .map((o) => _CartTopping(
                      id: o.toppingProductId,
                      name: o.toppingProductName,
                      price: o.extraPrice,
                      qty: qtyById[o.toppingProductId] ?? 1,
                    ))
                .toList();
            final extra = options.fold<double>(
                0, (a, o) => a + o.extraPrice * (qtyById[o.toppingProductId] ?? 0));
            return Dialog(
              insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 520,
                  maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.add_circle_outline, size: 20, color: _kiotBlue),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              tr('Topping — ${line.product.name}'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            tooltip: tr('Đóng'),
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                      Text(
                        tr('Bấm + để chọn nhiều cùng một loại'),
                        style: TextStyle(fontSize: 12, color: SboxColors.slate700),
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: options.map((o) {
                            final q = qtyById[o.toppingProductId] ?? 0;
                            return _toppingQtyRow(
                              name: o.toppingProductName,
                              unitPrice: o.extraPrice,
                              qty: q,
                              onChanged: (next) {
                                setModal(() {
                                  if (next <= 0) {
                                    qtyById.remove(o.toppingProductId);
                                  } else {
                                    qtyById[o.toppingProductId] = next;
                                  }
                                });
                              },
                            );
                          }).toList(),
                        ),
                      ),
                      if (extra > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            tr('Topping +${_moneyFmt.format(extra)} / ly'),
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600, color: SboxColors.violet),
                          ),
                        ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          if (!_tab.draftReadOnly) ...[
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () {
                                  addAnother = true;
                                  Navigator.pop(ctx, picks());
                                },
                                icon: const Icon(Icons.add, size: 18),
                                label: Text(tr('Xong, thêm ly nữa')),
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size.fromHeight(44),
                                  foregroundColor: _kiotBlue,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: FilledButton(
                              onPressed: () => Navigator.pop(ctx, picks()),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(44),
                                backgroundColor: _kiotBlue,
                              ),
                              child: Text(tr('Xong')),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    if (!mounted || confirmed == null) return;
    final sigBefore = _kitchenLineSignature(line);
    setState(() {
      final extraIds = {
        for (final o in line.product.toppingOptions) o.toppingProductId
      };
      final keptExtras = [
        for (final t in line.toppings)
          if (extraIds.contains(t.id) && !confirmed.any((c) => c.id == t.id)) t,
      ];
      line.toppings = [...keptExtras, ...confirmed];
      _renotifyKitchenOnLineChange(line, sigBefore);
      _syncPaidAmount();
    });
    _scheduleDraftAutosave();
    _scheduleCustomerDisplayPublish();
    if (addAnother) await _addAnotherCupWithToppings(line);
  }

  /// «Xong, thêm ly nữa»: thêm một ly (dòng riêng) cùng món / biến thể / đơn vị rồi mở popup
  /// topping cho ly mới — món tự mở popup thì [_addPick] đã mở sẵn.
  Future<void> _addAnotherCupWithToppings(_SellCartLine from) async {
    final before = _tab.cart.length;
    await _addPick(
      PosPurchaseLookupPick(
        product: from.product,
        variantId: from.variantId,
        unitId: from.unitId,
        unitLabel: from.unitLabel,
      ),
      mergeIfSame: false,
    );
    if (!mounted || _autoOpensToppingPopup(from.product)) return;
    if (_tab.cart.length <= before) return;
    final added = _tab.cart.last;
    if (added.product.id == from.product.id) await _openCartLineToppings(added);
  }

  Widget _mobileLineActionTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool enabled = true,
  }) {
    return ListTile(
      enabled: enabled,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: enabled ? PosTheme.textPrimary : SboxColors.slate500),
      title: Text(
        tr(label),
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w500,
          color: enabled ? PosTheme.textPrimary : SboxColors.slate500,
        ),
      ),
      onTap: enabled ? onTap : null,
    );
  }

  Widget _mobileQtyButton({
    required IconData icon,
    required VoidCallback? onTap,
    bool primary = false,
    bool compact = false,
  }) {
    // Thẻ dòng giỏ hàng bấm được (mở thao tác dòng) — nút nhỏ quá thì chạm trượt mở nhầm bảng thao tác.
    final size = compact ? 38.0 : 40.0;
    final height = compact ? 34.0 : 36.0;
    return Material(
      color: primary
          ? _kiotBlue.withValues(alpha: 0.1)
          : SboxColors.slate100,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        // Nút mờ (SL = 1 thì «−» tắt) vẫn giữ chạm — trước đây chạm rơi xuống thẻ, mở bảng thao tác dòng.
        onTap: onTap ?? () {},
        splashFactory: onTap == null ? NoSplash.splashFactory : null,
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: size,
          height: height,
          child: Icon(
            icon,
            size: compact ? 16 : 18,
            color: onTap == null
                ? SboxColors.slate400
                : (primary ? _kiotBlue : PosTheme.textPrimary),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar() {
    if (!_showRetailSellModeBar) return const SizedBox.shrink();
    final isNormal = _sellMode == _SellMode.normal;
    if (Responsive.isMobile(context)) {
      return _buildMobileModeBar();
    }
    return Material(
      color: Colors.white,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: PosTheme.border)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!isNormal)
              Container(
                height: 48,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: PosTheme.border)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.edit_outlined, size: 15, color: PosTheme.textSecondary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TextField(
                        controller: _tab._noteCtrl,
                        onTap: posShowSoftKeyboardOnFieldTap,
                        decoration: InputDecoration(
                          hintText: tr('Ghi chú đơn hàng'),
                          isDense: true,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(vertical: 8),
                        ),
                        style: const TextStyle(fontSize: 13),
                        onChanged: (v) {
                          _tab.note = v.trim().isEmpty ? null : v;
                        },
                        onEditingComplete: () => _scheduleDraftAutosave(),
                        onSubmitted: (_) => _scheduleDraftAutosave(),
                      ),
                    ),
                  ],
                ),
              ),
            Container(
              height: _KiotLayout.bottomBarHeight,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  const Spacer(),
                  _modeTab('Bán nhanh', _SellMode.quick, Icons.flash_on_outlined),
                  const SizedBox(width: 8),
                  _modeTab('Bán thường', _SellMode.normal, Icons.receipt_long_outlined),
                  const SizedBox(width: 8),
                  _modeTab('Bán giao hàng', _SellMode.delivery, Icons.local_shipping_outlined),
                  const Spacer(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modeTab(String label, _SellMode mode, IconData icon) {
    final active = _sellMode == mode;
    return InkWell(
      onTap: () {
        setState(() {
          _sellMode = mode;
          if (mode == _SellMode.delivery) {
            if (_enabledShippingCarriers.isEmpty) {
              unawaited(_reloadEnabledShippingCarriers());
            } else {
              _ensureDeliveryPartnerSelected();
            }
          }
        });
      },
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: active ? PosTheme.kiotBlueLight : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: active ? _kiotBlue : Colors.transparent),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: active ? _kiotBlue : PosTheme.textSecondary),
            const SizedBox(width: 6),
            Text(
              tr(label),
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                color: active ? _kiotBlue : PosTheme.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
