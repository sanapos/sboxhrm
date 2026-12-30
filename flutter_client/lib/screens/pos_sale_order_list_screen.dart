import '../widgets/export_file_icon.dart';
import '../utils/vietnamese_font.dart';
import 'dart:async';
import '../utils/pos_list_prefs.dart';
import '../widgets/pos/pos_master_detail_layout.dart';
import '../utils/pos_shipping_label_print.dart';
import '../utils/api_datetime.dart';
import '../utils/pos_payment_label.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_einvoice.dart';
import '../utils/pos_einvoice_actions.dart';
import '../models/pos_sale_order.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import 'pos/pos_einvoice_report_screen.dart';
import '../widgets/pos/pos_cancel_return_reason_dialog.dart';
import '../utils/file_saver.dart' as file_saver;
import '../utils/pos_kiot_time_range.dart';
import '../utils/pos_sale_order_print.dart';
import '../utils/pos_sell_print_settings.dart';
import '../utils/pos_print_store_info.dart';
import '../utils/pos_sell_stock_patch.dart';
import '../utils/pos_mutation_result.dart';
import '../widgets/loading_widget.dart';
import '../utils/screen_refresh_notifier.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos/pos_list_filters.dart';
import '../widgets/pos/pos_mobile_widgets.dart';
import '../widgets/pos/pos_hub_scope.dart';
import '../widgets/hrm_page_chrome.dart';
import '../utils/navigation_notifier.dart';
import '../widgets/pos/pos_module_toolbar.dart';
import '../widgets/pos/pos_sale_order_helpers.dart';
import '../widgets/pos/pos_sale_order_receipt_view.dart';
import '../widgets/pos/pos_sale_print_options.dart';
import '../widgets/pos/pos_sale_purge_dialog.dart';
import '../widgets/pos/pos_theme.dart';
import 'pos_sale_order_editor_screen.dart';
import 'pos_sale_return_screen.dart';
import '../widgets/pos/pos_shipping_compare_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../widgets/sbox/sbox_ui.dart';
import '../utils/pos_owner_password_gate.dart';
import '../utils/pos_sell_settings_helper.dart';
import '../models/pos_sell_industry.dart' show PosSellProfile;
enum _ListColumn {
  orderNo('Mã đơn'),
  time('Thời gian'),
  customer('Khách hàng'),
  subTotal('Tạm tính'),
  discount('Giảm giá'),
  total('Tổng'),
  paid('Đã trả'),
  balance('Còn lại'),
  payment('Thanh toán'),
  delivery('Giao hàng'),
  deliveryStatus('TT giao hàng'),
  status('Trạng thái'),
  eInvoice('HĐĐT');

  const _ListColumn(this.label);
  final String label;
}

/// Độ rộng cột dùng chung cho tiêu đề và từng dòng (để chữ thẳng hàng).
const _statusColWidth = 120.0;
int _colFlex(_ListColumn c) => switch (c) {
      _ListColumn.orderNo => 3,
      _ListColumn.customer => 3,
      _ListColumn.delivery => 1,
      _ListColumn.eInvoice => 2,
      _ => 2,
    };

/// Cột mặc định gọn — tránh bảng quá nhiều cột gây rối (còn lại bật trong Tùy chọn cột).
Set<_ListColumn> _defaultListColumns() => {
      _ListColumn.orderNo,
      _ListColumn.time,
      _ListColumn.customer,
      _ListColumn.total,
      _ListColumn.payment,
      _ListColumn.status,
      _ListColumn.eInvoice,
    };

class PosSaleOrderListScreen extends StatefulWidget {
  const PosSaleOrderListScreen({
    super.key,
    this.initialFrom,
    this.initialTo,
    this.initialSearch,
    this.initialSoldBy,
    this.initialSoldByLabel,
    this.initialPaymentMethod,
    this.initialCustomerId,
    this.initialProductId,
    this.initialVoucherCode,
    this.initialHasVoucher = false,
  });

  final DateTime? initialFrom;
  final DateTime? initialTo;
  final String? initialSearch;
  final String? initialSoldBy;

  /// Tên hiển thị người bán (họ tên thay email) cho chip lọc; null = hiện [initialSoldBy].
  final String? initialSoldByLabel;
  final String? initialPaymentMethod;
  final String? initialCustomerId;
  final String? initialProductId;
  final String? initialVoucherCode;
  final bool initialHasVoucher;

  @override
  State<PosSaleOrderListScreen> createState() => _PosSaleOrderListScreenState();
}

class _PosSaleOrderListScreenState extends State<PosSaleOrderListScreen> {
  /// Tem vận đơn cho ngành có giao hàng (bán lẻ / F&B), hoặc cửa hàng vẫn đang có đơn giao (đổi ngành sau khi
  /// đã gửi vận đơn — trước đây mất nút in tem / tra vận đơn).
  bool get _showShipping {
    final p = PosSellSettingsHelper.lastProfile;
    return p == null ||
        p == PosSellProfile.retail ||
        p == PosSellProfile.restaurant ||
        PosSellSettingsHelper.usageHas('shipments');
  }

  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy HH:mm', 'vi_VN');

  bool _loading = true;
  String? _completingId;
  List<PosSaleOrder> _items = [];
  int _total = 0;
  int _page = 1;
  static const _pageSize = 50;

  final Set<String> _statusFilter = {'Completed', 'Cancelled'};
  String? _paymentMethod;
  String? _soldBy;
  String? _customerId;
  String? _productId;
  String? _voucherCode;
  bool _hasVoucher = false;
  bool? _isDeliveryFilter;
  PosKiotTimeFilterState _timeFilter = PosKiotTimeFilterState.thisMonth();
  Set<_ListColumn> _visibleColumns = _defaultListColumns();
  bool _exporting = false;
  double? _filteredCompletedTotal;
  String? _soldByLabel;

  String? _expandedId;
  PosSaleOrder? _expandedDetail;
  bool _detailLoading = false;
  int _detailTab = 0;
  List<Map<String, dynamic>> _payments = [];

  static const _paymentMethods = [
    null,
    'Tiền mặt',
    'Chuyển khoản',
    'Thẻ',
    'Công nợ',
  ];

  @override
  void initState() {
    super.initState();
    PosManagerApproval.attach(context);
    final w = widget;
    if (w.initialSearch != null && w.initialSearch!.trim().isNotEmpty) {
      _searchCtrl.text = w.initialSearch!.trim();
    }
    if (w.initialPaymentMethod != null &&
        w.initialPaymentMethod!.trim().isNotEmpty) {
      _paymentMethod = w.initialPaymentMethod!.trim();
    }
    if (w.initialSoldBy != null && w.initialSoldBy!.trim().isNotEmpty) {
      _soldBy = w.initialSoldBy!.trim();
      final label = w.initialSoldByLabel?.trim();
      _soldByLabel = label == null || label.isEmpty ? null : label;
    }
    if (w.initialCustomerId != null && w.initialCustomerId!.trim().isNotEmpty) {
      _customerId = w.initialCustomerId!.trim();
    }
    if (w.initialProductId != null && w.initialProductId!.trim().isNotEmpty) {
      _productId = w.initialProductId!.trim();
    }
    if (w.initialVoucherCode != null && w.initialVoucherCode!.trim().isNotEmpty) {
      _voucherCode = w.initialVoucherCode!.trim();
    }
    _hasVoucher = w.initialHasVoucher;
    if (w.initialFrom != null || w.initialTo != null) {
      _timeFilter = PosKiotTimeFilterState(
        isCustom: true,
        customFrom: w.initialFrom,
        customTo: w.initialTo,
      );
    }
    ScreenRefreshNotifier.posSaleOrders.addListener(_onExternalRefresh);
    _load();
    _restoreSort();
  }

  /// Sắp xếp danh sách (server): time_desc | time_asc | total_desc | total_asc — nhớ theo máy.
  String _sort = 'time_desc';

  static const _sortLabels = {
    'time_desc': 'Mới nhất',
    'time_asc': 'Cũ nhất',
    'total_desc': 'Tổng tiền cao → thấp',
    'total_asc': 'Tổng tiền thấp → cao',
  };

  Future<void> _restoreSort() async {
    final v = await PosListPrefs.loadSort('sale_orders');
    if (!mounted || v == null || v == _sort || !_sortLabels.containsKey(v)) return;
    setState(() => _sort = v);
    _load();
  }

  Widget _buildSortButton() {
    final byTotal = _sort.startsWith('total');
    return PopupMenuButton<String>(
      tooltip: tr('Sắp xếp'),
      onSelected: (v) {
        if (v == _sort) return;
        setState(() => _sort = v);
        PosListPrefs.saveSort('sale_orders', v);
        _load();
      },
      itemBuilder: (_) => [
        for (final e in _sortLabels.entries)
          PopupMenuItem(
            value: e.key,
            child: Row(children: [
              Expanded(child: Text(tr(e.value))),
              if (e.key == _sort) const Icon(Icons.check, size: 18, color: PosTheme.kiotBlue),
            ]),
          ),
      ],
      // Nút có chữ («Mới nhất ▾») — biểu tượng đồng hồ nhỏ trước đây khó nhận ra là nút sắp xếp.
      child: Container(
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: _sort == 'time_desc' ? Colors.white : PosTheme.kiotBlueLight,
          border: Border.all(
              color: _sort == 'time_desc' ? PosTheme.border : PosTheme.kiotBlue),
          borderRadius: BorderRadius.circular(17),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(byTotal ? Icons.payments_outlined : Icons.sort,
              size: 16, color: PosTheme.kiotBlue),
          const SizedBox(width: 4),
          Text(tr(_sortLabels[_sort] ?? ''),
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.w600, color: PosTheme.kiotBlue)),
          const Icon(Icons.arrow_drop_down, size: 18, color: PosTheme.kiotBlue),
        ]),
      ),
    );
  }

  void _onExternalRefresh() {
    if (mounted) _load(page: _page);
  }

  @override
  void dispose() {
    PosManagerApproval.detach(context);
    ScreenRefreshNotifier.posSaleOrders.removeListener(_onExternalRefresh);
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({int page = 1}) async {
    setState(() => _loading = true);
    if (_statusFilter.isEmpty) {
      if (mounted) {
        setState(() {
          _loading = false;
          _items = [];
          _total = 0;
          _dropMissingMdOrder();
        });
      }
      return;
    }

    final res = await _api.getPosSales(
      search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
      statuses: _statusFilter.toList(),
      paymentMethod: _paymentMethod,
      soldBy: _soldBy,
      customerId: _customerId,
      productId: _productId,
      voucherCode: _voucherCode,
      hasVoucher: _hasVoucher ? true : null,
      isDelivery: _isDeliveryFilter,
      from: _timeFilter.from,
      to: _timeFilter.to,
      sort: _sort,
      page: page,
      pageSize: _pageSize,
    );

    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final data = res['data'] as Map;
      setState(() {
        _loading = false;
        _page = page;
        _total = (data['total'] as num?)?.toInt() ?? 0;
        _filteredCompletedTotal = (data['completedTotal'] as num?)?.toDouble();
        _items = ((data['items'] as List?) ?? [])
            .map((e) => PosSaleOrder.fromJson(e as Map<String, dynamic>))
            // Slot bán hàng (TMP…) không hiện trong DS đơn — chỉ dùng tab Bán hàng.
            .where((o) => !(o.status == 'Draft' &&
                o.orderNo.toUpperCase().startsWith('TMP')))
            .toList();
        _dropMissingMdOrder();
      });
    } else {
      setState(() => _loading = false);
    }
  }

  Future<void> _toggleExpand(PosSaleOrder summary) async {
    if (_expandedId == summary.id) {
      setState(() {
        _expandedId = null;
        _expandedDetail = null;
        _payments = [];
      });
      return;
    }
    setState(() {
      _expandedId = summary.id;
      _expandedDetail = null;
      _detailLoading = true;
      _detailTab = 0;
      _payments = [];
    });

    final res = await _api.getPosSale(summary.id);
    if (!mounted || _expandedId != summary.id) return;
    if (res['isSuccess'] == true) {
      setState(() {
        _expandedDetail =
            PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
        _detailLoading = false;
      });
    } else {
      setState(() => _detailLoading = false);
    }
  }

  void _collapseExpanded() {
    setState(() {
      _expandedId = null;
      _expandedDetail = null;
      _payments = [];
    });
  }

  Future<void> _refreshExpandedDetail(String id) async {
    if (_expandedId != id) return;
    final res = await _api.getPosSale(id);
    if (!mounted || _expandedId != id) return;
    if (res['isSuccess'] == true && res['data'] is Map<String, dynamic>) {
      setState(() {
        _expandedDetail =
            PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      });
    } else {
      _collapseExpanded();
    }
  }

  Future<void> _loadPayments(String id) async {
    final res = await _api.getPosSalePayments(id);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is List) {
      setState(() {
        _payments = (res['data'] as List).cast<Map<String, dynamic>>();
      });
    }
  }

  void _onTimeFilterChanged(PosKiotTimeFilterState s) {
    setState(() => _timeFilter = s);
    _load();
  }

  /// Tùy chọn in riêng hóa đơn: mẫu khác (lần này / nhớ), ghi chú in riêng.
  Future<void> _printOptions(PosSaleOrder o) async {
    var order = o;
    final res = await _api.getPosSale(o.id);
    if (res['isSuccess'] == true && res['data'] is Map) {
      order = PosSaleOrder.fromJson(Map<String, dynamic>.from(res['data'] as Map));
    }
    if (!mounted) return;
    await showPosSalePrintOptions(
      context,
      order: order,
      onPrint: (picked) => _printOrder(picked, templateOverride: picked.printTemplateId),
    );
  }

  Future<void> _printOrder(PosSaleOrder o, {String? templateOverride}) async {
    PosSaleOrder order = o;
    if (order.lines.isEmpty) {
      final res = await _api.getPosSale(o.id);
      if (res['isSuccess'] == true && mounted) {
        order = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      }
    }
    if (!mounted) return;
    if (templateOverride != null) {
      order = order.copyWithPrintContext(printTemplateIdOverride: templateOverride);
    }
    final printSettings = await PosSellPrintSettings.load();
    final store = await PosPrintStoreInfo.load();
    if (!mounted) return;
    await printPosSaleOrder(
      context: context,
      order: order,
      branchName: store.storeName,
      storeAddress: store.address,
      storePhone: store.phone,
      mergeSameItems: printSettings.mergeSameItems,
      copies: printSettings.copies,
      templateId: printSettings.templateId,
      skipDedup: true,
      preferDevicePrintOnly: true,
      showFeedback: true,
    );
    // Làm mới printCount trên danh sách sau khi ghi nhận in.
    if (!mounted) return;
    final refreshed = await _api.getPosSale(o.id);
    if (refreshed['isSuccess'] == true && refreshed['data'] is Map) {
      _patchOrderInList(
        PosSaleOrder.fromJson(refreshed['data'] as Map<String, dynamic>),
      );
    }
  }

  void _patchOrderInList(PosSaleOrder updated) {
    setState(() {
      _items = _items.map((x) => x.id == updated.id ? updated : x).toList();
      if (_expandedId == updated.id) _expandedDetail = updated;
      if (_mdOrder?.id == updated.id) _mdOrder = updated;
    });
  }

  /// Giữ trạng thái từ API mutation (hủy/hoàn thành) nếu reload danh sách trả dữ liệu cũ.
  void _reconcileOrderAfterLoad(PosSaleOrder authoritative) {
    if (!mounted) return;
    final idx = _items.indexWhere((x) => x.id == authoritative.id);
    if (idx < 0) return;
    if (_items[idx].status != authoritative.status ||
        _items[idx].returnStatus != authoritative.returnStatus) {
      _patchOrderInList(authoritative);
    } else if (_expandedId == authoritative.id) {
      setState(() => _expandedDetail = authoritative);
    }
  }

  Future<void> _cancelOrder(PosSaleOrder o) async {
    // Tiền đã thu qua chuyển khoản / VietQR / thẻ: hủy đơn không hoàn tiền này (không tạo phiếu hoàn) — trước
    // hộp xác nhận chỉ kể hoàn kho / công nợ / điểm / voucher, thu ngân tưởng app tự hoàn cả tiền CK.
    final nonCash = posNonCashPaidOf(o.paymentMethod, paid: o.paidAmount);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy đơn')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('Hủy đơn ${o.orderNo}?\n\n'
                '• Hoàn kho hàng đã bán\n'
                '• Hoàn công nợ / điểm / voucher (nếu có)\n'
                '• Thu hồi gói buổi / thẻ dịch vụ bán trong đơn (nếu có)\n'
                '• Đơn chuyển sang «Đã hủy» (vẫn thấy trong danh sách)\n\n'
                'Chỉ dùng khi đơn đã hoàn thành và chưa trả hàng.')),
            if (nonCash != null) ...[
              const SizedBox(height: 12),
              Container(
                key: const ValueKey('cancel-noncash-warning'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
                ),
                child: Text(
                  tr(nonCash.exact
                      ? 'Đơn đã thu ${_moneyFmt.format(nonCash.amount)} đ qua ${nonCash.methods}. '
                          'App KHÔNG tự hoàn tiền này — hoàn cho khách ngoài app (chuyển khoản lại / hoàn thẻ).'
                      : 'Đơn đã thu ${_moneyFmt.format(nonCash.amount)} đ, có phần qua ${nonCash.methods}. '
                          'App KHÔNG tự hoàn phần chuyển khoản / thẻ — hoàn cho khách ngoài app.'),
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.red.shade800),
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Hủy đơn')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final reasonCfg = await fetchCancelReturnReasonConfig(_api);
    if (!mounted) return;
    final reasonResult = await showPosCancelReturnReasonDialog(
      context,
      config: reasonCfg,
      title: 'Lý do hủy đơn',
    );
    if (reasonResult == null || !mounted) return;
    final res = await _api.cancelPosSale(
      o.id,
      reason: reasonResult.reason.isEmpty ? null : reasonResult.reason,
      detailNote: reasonResult.detailNote,
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      if (res['data'] is! Map<String, dynamic>) {
        NotificationOverlayManager().showError(
          title: 'Không hủy được đơn',
          message: tr('Máy chủ không trả về đơn này. Tải lại danh sách rồi thử lại.'),
        );
        await _load(page: _page);
        return;
      }
      final updated = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      if (updated.status != 'Cancelled') {
        NotificationOverlayManager().showError(
          title: 'Không hủy được đơn',
          message: tr('Đơn vẫn ở trạng thái ${posSaleOrderStatusLabel(updated.status)}. Tải lại danh sách rồi thử lại.'),
        );
        await _load(page: _page);
        return;
      }
      _patchOrderInList(updated);
      final stockLines = updated.lines
          .where((line) => line.productId.isNotEmpty && line.qty > 0)
          .map(
            (line) => PosSellStockLineDelta(
              productId: line.productId,
              variantId: line.variantId,
              qty: line.qty,
              addBack: true,
            ),
          )
          .toList();
      ScreenRefreshNotifier.refreshPosAfterStockChange(sellStockLines: stockLines);
      NotificationOverlayManager().showSuccess(
          title: 'Đã hủy đơn',
          message: tr('${o.orderNo} · trạng thái: Đã hủy'));
      await _load(page: _page);
      _reconcileOrderAfterLoad(updated);
      if (mounted) setState(() {});
    } else {
      NotificationOverlayManager().showError(
          title: 'Không hủy được đơn', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _deleteOrder(PosSaleOrder o) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canDelete('PosSaleOrders') && !perm.canDelete('PosProducts')) {
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa khỏi danh sách')),
        content: Text(tr('Ẩn đơn ${o.orderNo} khỏi danh sách?\n\n'
            '• Không hoàn kho thêm (kho đã xử lý trước đó)\n'
            '• Chỉ xóa khỏi màn hình — dữ liệu vẫn lưu trên máy chủ\n\n'
            'Dùng cho đơn đã hủy, đơn tạm, hoặc đơn đã trả hết 100%.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.deletePosSale(o.id);
    if (!mounted) return;
    final deleteResult = PosDocMutationResult.parseDelete(
      Map<String, dynamic>.from(res),
    );
    if (deleteResult.ok) {
      NotificationOverlayManager().showSuccess(title: 'Đã xóa', message: o.orderNo);
      _collapseExpanded();
      setState(() {
        _items = _items.where((x) => x.id != o.id).toList();
        if (_total > 0) _total -= 1;
        _dropMissingMdOrder();
      });
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (o.status == 'Completed' && _filteredCompletedTotal != null && mounted) {
        setState(() => _filteredCompletedTotal = _filteredCompletedTotal! - o.payableTotal);
      }
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được đơn',
        message: deleteResult.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  /// «Xóa hoàn toàn»: xóa đơn + mọi chứng từ liên quan (thu/chi, kho, trả hàng, công nợ, điểm…).
  /// Hộp thoại tự xem trước (purge-preview) và cảnh báo ca đã chốt / ngày đã qua.
  Future<void> _purgeOrder(PosSaleOrder o) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canDelete('PosSaleOrders')) return;
    final result = await showPosSalePurgeDialog(
      context,
      api: _api,
      orderId: o.id,
      orderNo: o.orderNo,
    );
    if (result == null || !mounted) return;
    final orderNo = result.orderNo.isNotEmpty ? result.orderNo : o.orderNo;
    NotificationOverlayManager().showSuccess(
      title: tr('Đã xóa hoàn toàn'),
      message: tr('Đã xóa hoàn toàn đơn $orderNo'),
    );
    _collapseExpanded();
    setState(() {
      _items = _items.where((x) => x.id != o.id).toList();
      if (_total > 0) _total -= 1;
      if (_mdOrder?.id == o.id) _mdOrder = null;
      _dropMissingMdOrder();
    });
    ScreenRefreshNotifier.refreshPosAfterStockChange();
    if (o.status == 'Completed' && _filteredCompletedTotal != null && mounted) {
      setState(() => _filteredCompletedTotal = _filteredCompletedTotal! - o.payableTotal);
    }
  }

  Future<void> _openEditor({String? orderId}) async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => PosSaleOrderEditorScreen(orderId: orderId),
      ),
    );
    if (mounted) _load(page: _page);
  }

  Widget _eInvoiceChip(PosSaleOrder o) {
    final st = (o.eInvoiceStatus ?? 'None').trim();
    Color bg;
    Color fg;
    switch (st) {
      case 'Issued':
        bg = SboxColors.successSoft;
        fg = SboxColors.successText;
      case 'Failed':
        bg = SboxColors.dangerSoft;
        fg = SboxColors.dangerText;
      case 'Pending':
        bg = SboxColors.warningSoft;
        fg = SboxColors.warningText;
      case 'Skipped':
        bg = SboxColors.slate100;
        fg = SboxColors.slate600;
      default:
        bg = SboxColors.slate50;
        fg = SboxColors.slate500;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: fg.withOpacity(0.25)),
      ),
      child: Text(
        tr(posEInvoiceChipLabel(
          st,
          provider: o.eInvoiceProvider,
          invoiceNo: o.eInvoiceNo,
        )),
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: fg),
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Future<void> _eInvoiceApi(
    PosSaleOrder o,
    String title,
    Future<Map<String, dynamic>> Function() action,
  ) async {
    final res = await action();
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      final data = res['data'];
      final st = data is Map
          ? (data['eInvoiceStatus'] ?? data['EInvoiceStatus'])?.toString()
          : null;
      if (st == 'Failed') {
        NotificationOverlayManager().showError(
          title: '$title thất bại',
          message: data is Map
              ? (data['eInvoiceError'] ??
                      data['EInvoiceError'] ??
                      'Nhà cung cấp từ chối')
                  .toString()
              : 'Nhà cung cấp từ chối',
        );
      } else {
        NotificationOverlayManager().showSuccess(
          title: title,
          message: tr(res['data'] is Map
              ? (res['data']['eInvoiceNo'] ??
                      res['data']['EInvoiceNo'] ??
                      o.orderNo)
                  .toString()
              : o.orderNo),
        );
      }
    } else {
      NotificationOverlayManager().showError(
        title: '$title thất bại',
        message: res['message']?.toString() ?? 'Nhà cung cấp từ chối hóa đơn',
      );
    }
    await _load(page: _page);
  }

  Future<String?> _promptEInvoice(String title, String hint) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(title)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(hintText: tr(hint)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
            child: Text(tr('OK')),
          ),
        ],
      ),
    );
    final text = ctrl.text.trim();
    ctrl.dispose();
    return ok == true ? text : null;
  }

  Future<void> _issueEInvoice(PosSaleOrder o) async {
    if (o.status != 'Completed') return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xuất hóa đơn điện tử')),
        content: Text(tr(
            'Xuất HĐĐT cho đơn ${o.orderNo}?\nKhách: ${o.customerName ?? 'Khách lẻ'}')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
            child: Text(tr('Xuất')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _eInvoiceApi(o, 'Đã xuất HĐĐT', () => _api.issuePosEInvoice(o.id));
  }

  Future<void> _showEInvoiceActions(PosSaleOrder o) async {
    if (o.status != 'Completed') return;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canApprove('PosEInvoice') &&
        !perm.canEdit('PosEInvoice') &&
        !perm.canEdit('PosProducts')) {
      return;
    }
    final st = o.eInvoiceStatus;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) {
        Widget tile(IconData icon, String label, VoidCallback onTap,
            {Color? color}) {
          return ListTile(
            leading: Icon(icon, color: color ?? PosTheme.kiotBlue),
            title: Text(tr(label)),
            onTap: () {
              Navigator.pop(ctx);
              onTap();
            },
          );
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(tr('HĐĐT · ${o.orderNo}')),
                subtitle: Text(tr(posEInvoiceChipLabel(
                  st,
                  provider: o.eInvoiceProvider,
                  invoiceNo: o.eInvoiceNo,
                ))),
              ),
              if (posEInvoiceCanView(st))
                tile(Icons.picture_as_pdf_outlined, 'Xem lại hóa đơn (PDF)',
                    () => PosEInvoiceActions.viewTarget(
                        context, _api, PosEInvoiceTarget.fromOrder(o))),
              if (st == 'Issued')
                tile(Icons.share_outlined, 'Gửi HĐĐT qua ứng dụng khác (Zalo, email…)',
                    () => PosEInvoiceActions.share(
                        context, _api, PosEInvoiceTarget.fromOrder(o))),
              if (posEInvoiceCanPreviewDraft(st)) ...[
                tile(Icons.preview_outlined, 'Xem bản nháp (chưa ký)',
                    () => PosEInvoiceActions.viewTarget(
                        context, _api, PosEInvoiceTarget.fromOrder(o))),
                tile(Icons.ios_share, 'Gửi bản nháp cho khách kiểm tra',
                    () => PosEInvoiceActions.share(
                        context, _api, PosEInvoiceTarget.fromOrder(o))),
              ],
              if (posEInvoiceCanIssue(st))
                tile(Icons.send_outlined, 'Phát hành / xuất lại',
                    () => _issueEInvoice(o)),
              if (posEInvoiceCanDraft(st))
                tile(Icons.note_add_outlined, 'Xuất nháp (chưa ký)', () {
                  _eInvoiceApi(
                      o, 'Đã lưu nháp HĐĐT', () => _api.draftPosEInvoice(o.id));
                }),
              if (posEInvoiceCanEmail(st))
                tile(Icons.email_outlined, 'Gửi email cho khách', () async {
                  final mail = await _promptEInvoice(
                      'Gửi hóa đơn qua email', 'Email khách hàng');
                  if (mail == null || mail.isEmpty || !mounted) return;
                  await _eInvoiceApi(o, 'Đã gửi email HĐĐT',
                      () => _api.emailPosEInvoice(o.id, email: mail));
                }),
              if (posEInvoiceCanReplace(st))
                tile(Icons.find_replace, 'Thay thế hóa đơn', () async {
                  final reason = await _promptEInvoice(
                      'Thay thế hóa đơn', 'Lý do thay thế');
                  if (reason == null || !mounted) return;
                  await _eInvoiceApi(o, 'Đã thay thế HĐĐT',
                      () => _api.replacePosEInvoice(o.id, reason: reason));
                }),
              if (posEInvoiceCanCancel(st))
                tile(Icons.cancel_outlined, 'Hủy hóa đơn', () async {
                  final reason = await _promptEInvoice(
                      'Hủy hóa đơn', 'Lý do hủy');
                  if (reason == null || !mounted) return;
                  await _eInvoiceApi(
                    o,
                    'Đã hủy HĐĐT',
                    () => _api.cancelPosEInvoice(o.id,
                        reason: reason, agreementDesc: reason),
                  );
                }, color: Colors.red.shade700),
              if (posEInvoiceCanSync(st))
                tile(Icons.sync, 'Đồng bộ từ nhà cung cấp', () {
                  _eInvoiceApi(
                      o, 'Đã đồng bộ HĐĐT', () => _api.syncPosEInvoice(o.id));
                }),
              tile(Icons.list_alt_outlined, 'Mở quản lý HĐĐT', () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const PosEInvoiceReportScreen(),
                  ),
                );
              }),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  Future<void> _completeOrder(PosSaleOrder o) async {
    if (_completingId != null) return;
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canPosPay()) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hoàn thành đơn')),
        content: Text(tr('Xác nhận hoàn thành đơn ${o.orderNo} và trừ kho?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
            child: Text(tr('Hoàn thành')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _completingId = o.id);
    try {
    var res = await _api.completePosSale(o.id);
    final msg = (res['message'] ?? '').toString().toLowerCase();
    if (res['isSuccess'] != true &&
        res['statusCode'] == 409 &&
        (msg.contains('xung đột') ||
            msg.contains('trùng mã') ||
            msg.contains('đồng thời'))) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      if (!mounted) return;
      res = await _api.completePosSale(o.id);
    }
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      PosSaleOrder? updated;
      if (res['data'] is Map<String, dynamic>) {
        updated = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
        _patchOrderInList(updated);
      }
      final stockLines = (updated?.lines ?? o.lines)
          .where((line) => line.productId.isNotEmpty && line.qty > 0)
          .map(
            (line) => PosSellStockLineDelta(
              productId: line.productId,
              variantId: line.variantId,
              qty: line.qty,
              addBack: false,
            ),
          )
          .toList();
      ScreenRefreshNotifier.refreshPosAfterStockChange(sellStockLines: stockLines);
      NotificationOverlayManager().showSuccess(title: 'Hoàn thành', message: o.orderNo);
      await _load(page: _page);
      if (updated != null) _reconcileOrderAfterLoad(updated);
      await _refreshExpandedDetail(o.id);
      if (mounted) setState(() {});
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không hoàn thành được đơn hàng', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
    } finally {
      if (mounted) setState(() => _completingId = null);
    }
  }

  void _showColumnPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(tr('Tùy chọn cột')),
          content: SizedBox(
            width: 280,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: _ListColumn.values.map((c) {
                  return CheckboxListTile(
                    dense: true,
                    activeColor: PosTheme.kiotBlue,
                    title: Text(tr(c.label), style: const TextStyle(fontSize: 13)),
                    value: _visibleColumns.contains(c),
                    onChanged: (v) {
                      setDlg(() {
                        if (v == true) {
                          _visibleColumns.add(c);
                        } else if (_visibleColumns.length > 1) {
                          _visibleColumns.remove(c);
                        }
                      });
                    },
                  );
                }).toList(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => setDlg(() => _visibleColumns = _defaultListColumns()),
              child: Text(tr('Mặc định')),
            ),
            FilledButton(
              onPressed: () {
                setState(() {});
                Navigator.pop(ctx);
              },
              style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
              child: Text(tr('Áp dụng')),
            ),
          ],
        ),
      ),
    );
  }

  /// In tem vận đơn nhiều đơn giao hàng trong trang đang xem (chọn đơn → in thẳng ra máy tem).
  Future<void> _bulkShippingLabels() async {
    final candidates = _items
        .where((o) => o.isDelivery && o.status.toLowerCase() != 'cancelled')
        .toList();
    if (candidates.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'In tem vận đơn',
        message: tr('Trang này không có đơn giao hàng — lọc «Giao hàng» rồi thử lại.'),
      );
      return;
    }
    if (!await PosShippingLabelPrinter.hasPrinter()) {
      NotificationOverlayManager().showWarning(
        title: 'Chưa có máy tem vận đơn',
        message: tr('Thêm máy tem 100×150 (vai trò «Tem vận đơn») ở Thiết lập SBOX › Máy in, hoặc dùng máy tem thiết bị khác đã chia sẻ.'),
      );
      return;
    }
    if (!mounted) return;
    final selected = {for (final o in candidates) o.id};
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(tr('In tem vận đơn (${selected.length}/${candidates.length})')),
          content: SizedBox(
            width: 420,
            height: 360,
            child: ListView(
              children: [
                for (final o in candidates)
                  CheckboxListTile(
                    dense: true,
                    value: selected.contains(o.id),
                    onChanged: (v) => setDlg(() => v == true ? selected.add(o.id) : selected.remove(o.id)),
                    title: Text('${o.orderNo} · ${trName(o.customerName ?? '')}',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      tr((o.deliveryTrackingCode ?? '').isEmpty
                          ? 'Tự giao — tem tự in'
                          : '${o.deliveryCarrierCode ?? o.deliveryPartner ?? ''} · ${o.deliveryTrackingCode}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: PosTheme.kiotBlue),
              child: Text(tr('In ${selected.length} tem')),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final ids = candidates.where((o) => selected.contains(o.id)).map((o) => o.id).toList();
    final progress = ValueNotifier<int>(0);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        content: ValueListenableBuilder<int>(
          valueListenable: progress,
          builder: (_, done, __) => Row(
            children: [
              const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 14),
              Expanded(child: Text(tr('Đang in tem vận đơn $done/${ids.length}…'))),
            ],
          ),
        ),
      ),
    ));
    final r = await PosShippingLabelPrinter.printMany(ids, onProgress: (d, _) => progress.value = d);
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
    progress.dispose();
    if (r.failed == 0) {
      NotificationOverlayManager().showSuccess(title: 'Đã in tem vận đơn', message: tr('${r.printed} đơn'));
    } else {
      NotificationOverlayManager().showWarning(
        title: 'In tem vận đơn',
        message: tr('Đã in ${r.printed} · lỗi ${r.failed} (mở từng đơn để in lại)'),
      );
    }
  }

  Future<void> _exportExcel(PermissionProvider perm) async {
    if (!perm.canExport('PosSaleOrders') && !perm.canExport('PosProducts')) return;
    setState(() => _exporting = true);
    try {
      final res = await _api.exportPosSalesExcel(
        search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
        statuses: _statusFilter.toList(),
        paymentMethod: _paymentMethod,
        isDelivery: _isDeliveryFilter,
        from: _timeFilter.from,
        to: _timeFilter.to,
      );
      if (res['isSuccess'] == true) {
        final bytes = Uint8List.fromList(List<int>.from(res['data']));
        await file_saver.saveFileBytes(
          bytes,
          'don_hang_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now())}.xlsx',
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        NotificationOverlayManager()
            .showSuccess(title: 'Xuất file', message: tr('Đã xuất Excel đơn hàng'));
      } else {
        NotificationOverlayManager().showError(
            title: 'Không xuất được Excel', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _copyOrder(PosSaleOrder o) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    if (!perm.canPosOrder()) return;
    final res = await _api.copyPosSale(o.id);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] != null) {
      final copy = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      NotificationOverlayManager()
          .showSuccess(title: 'Sao chép', message: tr('Đã tạo ${copy.orderNo}'));
      await _openEditor(orderId: copy.id);
    } else {
      NotificationOverlayManager().showError(
          title: 'Không sao chép được đơn', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  /// «Bàn 1 · Bán cho người tiêu dùng» — đơn F&B kèm tên bàn để biết hóa đơn của bàn nào.
  String _customerWithTable(PosSaleOrder o) {
    final customer = trName(o.customerName ?? 'Khách lẻ');
    final table = (o.serviceResourceName ?? '').trim();
    return table.isEmpty ? customer : '$table · $customer';
  }

  double _balance(PosSaleOrder o) =>
      o.balanceDue != 0
          ? o.balanceDue
          : o.total + o.vatAmount + o.surchargeAmount + o.deliveryFee - o.paidAmount;

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    if (!perm.canView('PosSaleOrders') && !perm.canView('PosProducts')) {
      return Scaffold(
          appBar: AppBar(title: Text(tr('Hóa đơn'))),
          body: Center(child: Text(tr('Không có quyền xem đơn hàng'))));
    }
    final canEdit =
        perm.canEdit('PosSaleOrders') || perm.canEdit('PosProducts');
    final mobile = posUseMobileList(context);
    _md = mobile && MediaQuery.sizeOf(context).width >= 1000;
    final inHub = PosHubScope.of(context);
    // Mở đè lên shell («Nhiều hơn», báo cáo, sơ đồ bàn…) → tự vẽ nút quay lại + tiêu đề.
    final pushed = !inHub &&
        (PosHubScope.pushedSubPageOf(context) || HrmPageChrome.isPushedOverShell(context));

    return Scaffold(
      backgroundColor: SboxColors.page,
      body: Column(
        children: [
          if (!inHub) const PosModuleToolbar(activeModule: 'PosSaleOrders'),
          if (mobile)
            _buildMobileTop(perm, inHub: inHub, pushed: pushed)
          else ...[
            if (pushed) _buildPushedHeader(),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
              child: _buildFilterBar(perm),
            ),
          ],
          if (mobile && !_md) _buildMobileSummaryCard(),
          Expanded(
            child: _md
                // Màn ngang rộng dạng mobile (C20 ~1280dp): danh sách trái · chi tiết phải như T1.
                ? PosMasterDetailLayout(
                    prefsKey: 'sale_orders',
                    initialFraction: 0.42,
                    minMasterWidth: 420,
                    minDetailWidth: 460,
                    master: ColoredBox(
                      color: SboxColors.page,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildMobileSummaryCard(),
                          Expanded(child: _buildListArea(mobile, canEdit)),
                        ],
                      ),
                    ),
                    detail: _buildMdOrderPane(canEdit),
                  )
                : _buildListArea(mobile, canEdit),
          ),
        ],
      ),
    );
  }

  Widget _buildListArea(bool mobile, bool canEdit) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: mobile ? 0 : 12),
      child: Column(
        children: [
          Expanded(
            child: _loading
                ? const LoadingWidget()
                : _items.isEmpty
                    ? RefreshIndicator(
                        onRefresh: () => _load(page: _page),
                        child: ListView(
                          physics:
                              const AlwaysScrollableScrollPhysics(),
                          children: const [
                            SizedBox(height: 60),
                            SboxEmptyState(
                              icon: Icons.receipt_long_outlined,
                              title: 'Chưa có hóa đơn',
                              message: 'Đổi khoảng thời gian hoặc trạng thái để xem thêm.',
                            ),
                          ],
                        ),
                      )
                    : Column(
                        crossAxisAlignment:
                            CrossAxisAlignment.stretch,
                        children: [
                          _buildTableHeader(),
                          Expanded(child: _buildList(canEdit)),
                        ],
                      ),
          ),
          _buildPager(),
        ],
      ),
    );
  }

  Timer? _debounce;

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), () => _load());
  }

  Widget _buildFilterBar(PermissionProvider perm) {
    final canExport = perm.canExport('PosSaleOrders') || perm.canExport('PosProducts');
    return SboxFilterBar(
      searchHint: 'Tìm mã đơn, khách hàng…',
      searchController: _searchCtrl,
      onSearch: _onSearchChanged,
      filters: [
        PosMultiChip(
          label: 'Trạng thái',
          options: const {'Draft': 'Đang xử lý', 'Completed': 'Hoàn thành', 'Cancelled': 'Đã hủy'},
          selected: _statusFilter,
          onChanged: (v) {
            setState(() => _statusFilter
              ..clear()
              ..addAll(v));
            _load();
          },
        ),
        PosTimeRangeChip(state: _timeFilter, onChanged: _onTimeFilterChanged),
        SboxFilterChip<String>(
          label: 'Sắp xếp',
          value: _sort,
          options: _sortLabels,
          onChanged: (v) {
            if (v == _sort) return;
            setState(() => _sort = v);
            PosListPrefs.saveSort('sale_orders', v);
            _load();
          },
        ),
        SboxFilterChip<String>(
          label: 'Loại đơn',
          value: _isDeliveryFilter == null ? 'all' : (_isDeliveryFilter! ? 'ship' : 'store'),
          options: const {'all': 'Tất cả', 'store': 'Không giao hàng', 'ship': 'Giao hàng'},
          onChanged: (v) {
            setState(() => _isDeliveryFilter = v == 'all' ? null : v == 'ship');
            _load();
          },
        ),
        PosPickChip(
          label: 'Thanh toán',
          value: _paymentMethod,
          options: {for (final m in _paymentMethods.whereType<String>()) m: m},
          onChanged: (v) {
            setState(() => _paymentMethod = v);
            _load();
          },
        ),
        if (_hasReportFilter)
          InputChip(
            label: Text(tr('Từ báo cáo: ${_reportFilterLabel()}')),
            onDeleted: _clearReportFilter,
            deleteButtonTooltipMessage: tr('Bỏ lọc'),
          ),
      ],
      actions: [
        if (canExport)
          SboxButton.secondary(
            label: 'Xuất Excel',
            icon: Icons.download_outlined,
            loading: _exporting,
            onPressed: _exporting ? null : () => _exportExcel(perm),
          ),
        SboxButton.secondary(
          label: 'In tem vận đơn',
          icon: Icons.local_shipping_outlined,
          onPressed: _bulkShippingLabels,
        ),
        if (!posUseMobileList(context))
          IconButton(
            tooltip: tr('Hiển thị cột'),
            onPressed: _showColumnPicker,
            icon: const Icon(Icons.view_column_outlined, color: SboxColors.slate600),
          ),
      ],
    );
  }

  static const _defaultStatuses = {'Completed', 'Cancelled'};
  static const _statusLabels = {'Draft': 'Đang xử lý', 'Completed': 'Hoàn thành', 'Cancelled': 'Đã hủy'};

  bool get _hasReportFilter =>
      _soldBy != null || _customerId != null || _productId != null || _voucherCode != null || _hasVoucher;

  String _reportFilterLabel() => [
        if (_soldBy != null) '${trAs('NV', 'Nhân viên')} ${_soldByLabel ?? _soldBy}',
        if (_customerId != null) tr('khách hàng'),
        if (_productId != null) tr('hàng hóa'),
        if (_voucherCode != null) 'voucher $_voucherCode' else if (_hasVoucher) tr('có voucher'),
      ].join(', ');

  void _clearReportFilter() {
    setState(() {
      _soldBy = null;
      _soldByLabel = null;
      _customerId = null;
      _productId = null;
      _voucherCode = null;
      _hasVoucher = false;
    });
    _load();
  }

  bool get _statusIsDefault =>
      _statusFilter.length == _defaultStatuses.length && _statusFilter.containsAll(_defaultStatuses);

  bool get _timeIsDefault => !_timeFilter.isCustom && _timeFilter.preset == PosKiotTimePreset.thisMonth;

  int get _activeFilterCount => [
        !_statusIsDefault,
        !_timeIsDefault,
        _isDeliveryFilter != null,
        _paymentMethod != null,
        _hasReportFilter,
      ].where((x) => x).length;

  void _resetFilters() {
    setState(() {
      _statusFilter
        ..clear()
        ..addAll(_defaultStatuses);
      _timeFilter = PosKiotTimeFilterState.thisMonth();
      _isDeliveryFilter = null;
      _paymentMethod = null;
      _soldBy = null;
      _soldByLabel = null;
      _customerId = null;
      _productId = null;
      _voucherCode = null;
      _hasVoucher = false;
    });
    _load();
  }

  /// Desktop mở đè (từ báo cáo…): thanh tiêu đề có nút quay lại.
  Widget _buildPushedHeader() => Material(
        color: Colors.white,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 24, 8),
          child: Row(children: [
            IconButton(
              tooltip: tr('Quay lại'),
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.maybePop(context),
            ),
            const SizedBox(width: 4),
            Text(tr('Hóa đơn'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ]),
        ),
      );

  /// Điện thoại: tiêu đề + quay lại, ô tìm + nút «Bộ lọc» (đếm số lọc), dòng tóm tắt lọc đang áp dụng.
  Widget _buildMobileTop(PermissionProvider perm, {required bool inHub, required bool pushed}) {
    final canExport = perm.canExport('PosSaleOrders') || perm.canExport('PosProducts');
    // Trong hub POS / mở đè: không có AppBar ngoài → tự vẽ tiêu đề (như các tab POS khác).
    final showTitle = inHub || pushed || !HrmPageChrome.shellHasVisibleChrome(context);
    final count = _activeFilterCount;
    final exportBtn = canExport
        ? IconButton(
            tooltip: tr('Xuất Excel'),
            onPressed: _exporting ? null : () => _exportExcel(perm),
            icon: _exporting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const ExportFileIcon(ExportFileKind.excel),
          )
        : null;
    final summary = <Widget>[
      _summaryChip(Icons.calendar_today_outlined, _timeFilter.displayLabel),
      _summaryChip(
          Icons.flag_outlined,
          _statusFilter.length == _statusLabels.length
              ? 'Mọi trạng thái'
              : _statusFilter.map((s) => _statusLabels[s] ?? s).join(', ')),
      if (_isDeliveryFilter != null)
        _summaryChip(Icons.local_shipping_outlined, _isDeliveryFilter! ? 'Giao hàng' : 'Không giao hàng'),
      if (_paymentMethod != null) _summaryChip(Icons.payments_outlined, _paymentMethod!),
      if (_hasReportFilter)
        InputChip(
          visualDensity: VisualDensity.compact,
          label: Text(tr('Từ báo cáo: ${_reportFilterLabel()}'), style: const TextStyle(fontSize: 12)),
          onDeleted: _clearReportFilter,
        ),
    ];

    final titleRow = Row(children: [
              if (pushed)
                IconButton(
                  tooltip: tr('Quay lại'),
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.maybePop(context),
                )
              else if (inHub)
                IconButton(
                  tooltip: tr(NavigationNotifier.mainLayoutReady.value ? 'Về SBOX HRM' : 'Về trang chủ'),
                  icon: Icon(
                    NavigationNotifier.mainLayoutReady.value ? Icons.apps_outlined : Icons.home_outlined,
                    color: SboxColors.appBarFg(PosTheme.textPrimary),
                  ),
                  onPressed: NavigationNotifier.leavePosHubToAppHome,
                ),
              Expanded(
                child: Text(tr('Hóa đơn'),
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: SboxColors.appBarFg(PosTheme.textPrimary))),
              ),
              if (exportBtn != null) exportBtn,
              if (_showShipping)
              IconButton(
                tooltip: tr('In tem vận đơn'),
                onPressed: _bulkShippingLabels,
                icon: const Icon(Icons.local_shipping_outlined),
              ),
            ]);

    final content = Padding(
      padding: EdgeInsets.fromLTRB(showTitle && (pushed || inHub) ? 4 : 12, 6, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTitle && !SboxColors.isBoss) titleRow,
          Padding(
            padding: EdgeInsets.only(left: showTitle && (pushed || inHub) ? 8 : 0, top: showTitle ? 2 : 0),
            child: Row(children: [
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: _onSearchChanged,
                    textInputAction: TextInputAction.search,
                    style: const TextStyle(fontSize: 14),
                    decoration: InputDecoration(
                      isDense: true,
                      hint: SboxFitHint(tr('Tìm mã đơn, khách hàng…'), style: const TextStyle(fontSize: 14)),
                      prefixIcon: const Icon(Icons.search, size: 20),
                      contentPadding: EdgeInsets.zero,
                      filled: true,
                      fillColor: SboxColors.isBoss ? SboxColors.white : SboxColors.slate50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: PosTheme.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: PosTheme.border),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 40,
                child: OutlinedButton.icon(
                  onPressed: _openFilterSheet,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    side: BorderSide(color: count > 0 ? PosTheme.kiotBlue : PosTheme.border),
                    backgroundColor: count > 0 ? SboxColors.brand50 : SboxColors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  icon: const Icon(Icons.tune, size: 18),
                  label: Text(tr(count > 0 ? 'Lọc ($count)' : 'Lọc')),
                ),
              ),
              if (!showTitle && exportBtn != null) exportBtn,
              // Có dòng tiêu đề thì nút đã nằm trên đó — trước đây hiện 2 xe tải.
              if (!showTitle && _showShipping)
                IconButton(
                  tooltip: tr('In tem vận đơn'),
                  onPressed: _bulkShippingLabels,
                  icon: const Icon(Icons.local_shipping_outlined),
                ),
            ]),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.only(left: showTitle && (pushed || inHub) ? 8 : 0),
              children: [
                for (final w in summary) Padding(padding: const EdgeInsets.only(right: 6), child: w),
              ],
            ),
          ),
        ],
      ),
    );
    final bar = Material(
      color: showTitle ? SboxColors.appBarBg(Colors.white) : Colors.white,
      child: posNeedsTopSafeArea(context) ? SafeArea(bottom: false, child: content) : content,
    );
    return SboxColors.posApp && showTitle ? sboxOnChromeScope(bar) : bar;
  }

  Widget _summaryChip(IconData icon, String label) => ActionChip(
        visualDensity: VisualDensity.compact,
        avatar: Icon(icon, size: 14, color: PosTheme.textSecondary),
        label: Text(tr(label), style: const TextStyle(fontSize: 12)),
        onPressed: _openFilterSheet,
      );

  Future<void> _openFilterSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        void apply(VoidCallback change) {
          setState(change);
          setSheet(() {});
          _load();
        }

        Widget section(String title, Widget child) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(tr(title), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                child,
              ]),
            );

        Widget choice(String label, bool selected, VoidCallback onTap) => ChoiceChip(
              label: Text(tr(label)),
              selected: selected,
              onSelected: (_) => onTap(),
            );

        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.85),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 4, 0),
                    child: Row(children: [
                      Expanded(
                        child: Text(tr('Bộ lọc hóa đơn'),
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                      ),
                      TextButton(
                        onPressed: () {
                          _resetFilters();
                          setSheet(() {});
                        },
                        child: Text(tr('Đặt lại')),
                      ),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ]),
                  ),
                  section(
                    'Thời gian',
                    Align(
                      alignment: Alignment.centerLeft,
                      child: PosTimeRangeChip(
                        state: _timeFilter,
                        onChanged: (s) => apply(() => _timeFilter = s),
                      ),
                    ),
                  ),
                  section(
                    'Trạng thái',
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final e in _statusLabels.entries)
                        FilterChip(
                          label: Text(tr(e.value)),
                          selected: _statusFilter.contains(e.key),
                          onSelected: (on) {
                            // Luôn giữ ít nhất một trạng thái.
                            if (!on && _statusFilter.length == 1) return;
                            apply(() => on ? _statusFilter.add(e.key) : _statusFilter.remove(e.key));
                          },
                        ),
                    ]),
                  ),
                  section(
                    'Loại đơn',
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      choice('Tất cả', _isDeliveryFilter == null, () => apply(() => _isDeliveryFilter = null)),
                      choice('Không giao hàng', _isDeliveryFilter == false,
                          () => apply(() => _isDeliveryFilter = false)),
                      choice('Giao hàng', _isDeliveryFilter == true, () => apply(() => _isDeliveryFilter = true)),
                    ]),
                  ),
                  section(
                    'Thanh toán',
                    Wrap(spacing: 8, runSpacing: 8, children: [
                      for (final m in _paymentMethods)
                        choice(m ?? 'Tất cả', _paymentMethod == m, () => apply(() => _paymentMethod = m)),
                    ]),
                  ),
                  if (_hasReportFilter)
                    section(
                      'Lọc từ báo cáo',
                      InputChip(
                        label: Text(_reportFilterLabel()),
                        onDeleted: () {
                          _clearReportFilter();
                          setSheet(() {});
                        },
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx),
                      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                      child: Text(tr('Xem kết quả')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildPager() {
    if (posUseMobileList(context)) {
      return PosMobilePager(
        total: _total,
        page: _page,
        pageSize: _pageSize,
        label: 'đơn',
        onPageChanged: (p) => _load(page: p),
      );
    }
    if (_total <= _pageSize) return const SizedBox.shrink();
    return SboxPager(page: _page, pageSize: _pageSize, total: _total, onPage: (p) => _load(page: p));
  }

  Widget _buildTableHeader() {
    if (posUseMobileList(context)) return const SizedBox.shrink();
    TextStyle h = const TextStyle(
        fontSize: 11, fontWeight: FontWeight.w600, color: PosTheme.textSecondary);
    Widget col(_ListColumn c, {TextAlign align = TextAlign.left}) {
      if (!_visibleColumns.contains(c)) return const SizedBox.shrink();
      final t = Text(tr(c.label), style: h, textAlign: align, maxLines: 1, overflow: TextOverflow.ellipsis);
      if (c == _ListColumn.status) {
        return SizedBox(width: _statusColWidth, child: Padding(padding: const EdgeInsets.only(left: 12), child: t));
      }
      return Expanded(
        flex: _colFlex(c),
        child: Padding(padding: const EdgeInsets.only(left: 12), child: t),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Row(
        children: [
          const SizedBox(width: 24),
          col(_ListColumn.orderNo),
          col(_ListColumn.time),
          col(_ListColumn.customer),
          col(_ListColumn.subTotal, align: TextAlign.right),
          col(_ListColumn.discount, align: TextAlign.right),
          col(_ListColumn.total, align: TextAlign.right),
          col(_ListColumn.paid, align: TextAlign.right),
          col(_ListColumn.balance, align: TextAlign.right),
          col(_ListColumn.payment),
          col(_ListColumn.delivery),
          col(_ListColumn.deliveryStatus),
          col(_ListColumn.status),
          col(_ListColumn.eInvoice),
        ],
      ),
    );
  }

  Widget _buildMobileSummaryCard() {
    final completed = _items.where((o) => o.status == 'Completed');
    // Tổng số khách phải trả (gồm VAT / phụ thu / phí giao) của HĐ hoàn thành theo bộ lọc — khớp cột «Tổng» từng
    // hóa đơn. Trước đây lọc mỗi thời gian thì lấy doanh thu báo cáo (chỉ tiền hàng) nên lệch tổng từng dòng.
    final totalAmount = _filteredCompletedTotal ??
        completed.fold<double>(0, (s, o) => s + o.payableTotal);
    final returnedTotal =
        completed.fold<double>(0, (s, o) => s + o.returnedAmount);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
      child: Container(
        decoration: PosTheme.mobileCardDecoration(),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        // Tổng tiền trên, số HĐ / đã trả dưới — cùng một hàng thì tổng tỷ đồng đẩy «7130 HĐ · Trả …» thành «7130 H…».
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    // Cùng kiểu «… đ» với tổng ngày và từng hóa đơn bên dưới.
                    '${_moneyFmt.format(totalAmount)} đ',
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: PosTheme.kiotBlue,
                    ),
                  ),
                  Text(
                    tr('$_total HĐ${returnedTotal > 0 ? ' · Trả ${_moneyFmt.format(returnedTotal)} đ' : ''}'),
                    style: const TextStyle(
                        fontSize: 12, color: PosTheme.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            _buildSortButton(),
          ],
        ),
      ),
    );
  }

  double _daySalesTotal(List<PosSaleOrder> orders) => orders
      .where((o) => o.status == 'Completed')
      .fold<double>(0, (sum, o) => sum + o.payableTotal);

  double _dayReturnTotal(List<PosSaleOrder> orders) => orders
      .where((o) => o.status == 'Completed')
      .fold<double>(0, (sum, o) => sum + o.returnedAmount);

  // Số tiền đã trả nằm trong chip «Trả một phần · … đ» ở dòng 2 — cột tổng chỉ 1 dòng,
  // không đẩy mã đơn xa tên khách.
  Widget _buildOrderTotalColumn(PosSaleOrder o) {
    final cancelled = o.status == 'Cancelled';
    return Text(tr('${_moneyFmt.format(o.payableTotal)} đ'),
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.bold,
        color: cancelled ? Colors.red.shade800 : null,
        decoration: cancelled ? TextDecoration.lineThrough : null,
        decorationColor: cancelled ? Colors.red.shade400 : null,
      ),
    );
  }

  String _dayHeaderLabel(String key) {
    if (key == 'unknown') return tr('KHÔNG RÕ NGÀY');
    return posBusinessDayLabel(DateTime.parse(key));
  }

  Widget _buildList(bool canEdit) => _buildGroupedList(canEdit);

  Widget _buildGroupedList(bool canEdit) {
    final groups = <String, List<PosSaleOrder>>{};
    final order = <String>[];
    // Xếp theo tổng tiền: một danh sách liền, không chia nhóm theo ngày.
    final byTotal = _sort.startsWith('total');
    for (final o in _items) {
      final dt = o.saleDate ?? o.createdAt;
      final key = byTotal
          ? 'all'
          : dt != null
              ? DateFormat('yyyy-MM-dd').format(posBusinessToday(dt.toLocal()))
              : 'unknown';
      if (!groups.containsKey(key)) {
        groups[key] = [];
        order.add(key);
      }
      groups[key]!.add(o);
    }

    final children = <Widget>[];
    for (final key in order) {
      final list = groups[key]!;
      if (byTotal) {
        for (final o in list) {
          children.add(posUseMobileList(context)
              ? _buildKiotInvoiceTile(o, canEdit)
              : _buildOrderBlock(o, canEdit));
        }
        continue;
      }
      final label = _dayHeaderLabel(key);
      final dayNet = _daySalesTotal(list);
      final dayReturn = _dayReturnTotal(list);
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: PosTheme.textSecondary,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              Text(
                // Cùng một cách ghi cho mọi ngày: số thu thuần, có trả hàng thì ghi thêm phần đã trừ.
                tr('${_moneyFmt.format(dayNet)} đ'
                    '${dayReturn > 0 ? ' · đã trừ trả ${_moneyFmt.format(dayReturn)} đ' : ''}'),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: PosTheme.kiotBlue,
                ),
              ),
            ],
          ),
        ),
      );
      for (final o in list) {
        if (posUseMobileList(context)) {
          children.add(_buildKiotInvoiceTile(o, canEdit));
        } else {
          children.add(_buildOrderBlock(o, canEdit));
        }
      }
    }

    return RefreshIndicator(
      onRefresh: () => _load(page: _page),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
        children: children,
      ),
    );
  }

  Future<void> _createShipmentFromList(PosSaleOrder order) async {
    if (!order.isDelivery) {
      NotificationOverlayManager().showWarning(
        title: 'Không phải đơn giao',
        message: tr('Chỉ tạo vận đơn cho đơn giao hàng'),
      );
      return;
    }
    if ((order.deliveryTrackingCode ?? '').isNotEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Đã có vận đơn',
        message: order.deliveryTrackingCode!,
      );
      return;
    }
    final pick = await showShippingCompareDialog(
      context: context,
      orderId: order.id,
      orderNo: order.orderNo,
      codAmount: order.balanceDue > 0 ? order.balanceDue : 0,
    );
    if (pick == null || !mounted) return;
    final res = await _api.createPosShipment({
      'carrierCode': pick.carrierCode,
      'orderId': order.id,
      'codAmount': order.balanceDue > 0 ? order.balanceDue : 0,
      'weightGrams': pick.weightGrams,
      'lengthCm': pick.lengthCm,
      'widthCm': pick.widthCm,
      'heightCm': pick.heightCm,
      if ((pick.serviceCode ?? '').isNotEmpty) 'serviceCode': pick.serviceCode,
      if ((pick.serviceName ?? '').isNotEmpty) 'serviceName': pick.serviceName,
      'shipFeePayer': pick.shipFeePayer,
      if (pick.fixedShipFee != null) 'fixedShipFee': pick.fixedShipFee,
    });
    if (!mounted) return;
    final data = res['data'] is Map
        ? Map<String, dynamic>.from(res['data'] as Map)
        : <String, dynamic>{};
    final ok = res['isSuccess'] == true &&
        (data['success'] == true || data['Success'] == true);
    if (ok) {
      final tracking =
          (data['trackingCode'] ?? data['TrackingCode'] ?? '').toString();
      NotificationOverlayManager().showSuccess(
        title: 'Đã tạo vận đơn',
        message: tracking.isEmpty ? pick.carrierName : tracking,
      );
      await _load();
      unawaited(PosShippingLabelPrinter.autoPrintAfterCreate(order.id));
    } else {
      NotificationOverlayManager().showError(
        title: 'Tạo vận đơn thất bại',
        message: (data['message'] ?? data['Message'] ?? res['message'] ?? res)
            .toString(),
      );
    }
  }

  String _printBtnLabel(PosSaleOrder o) =>
      o.printCount > 0 ? 'In (${o.printCount})' : 'In';

  Widget _compactOrderBtn({
    required String label,
    required VoidCallback onPressed,
    bool filled = false,
    Color? color,
    bool enabled = true,
  }) {
    final child = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        tr(label),
        maxLines: 1,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
    );
    final pad = const EdgeInsets.symmetric(horizontal: 10);
    if (filled) {
      return FilledButton(
        onPressed: enabled ? onPressed : null,
        style: FilledButton.styleFrom(
          backgroundColor: color ?? PosTheme.kiotBlue,
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: pad,
          minimumSize: const Size(0, 36),
        ),
        child: child,
      );
    }
    return OutlinedButton(
      onPressed: enabled ? onPressed : null,
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: pad,
        minimumSize: const Size(0, 36),
      ),
      child: child,
    );
  }

  Widget _orderDetailActionBar(List<Widget> children) {
    if (children.isEmpty) return const SizedBox.shrink();
    // Lưới nút đều nhau: trước đây cuộn ngang → nút «In» hẹp, nút cuối bị cắt mép phải.
    const gap = 6.0;
    return LayoutBuilder(builder: (context, c) {
      if (!c.hasBoundedWidth) {
        return Wrap(spacing: gap, runSpacing: gap, children: children);
      }
      final fit = ((c.maxWidth + gap) / (104 + gap)).floor();
      final perRow = fit < 1 ? 1 : (fit > children.length ? children.length : fit);
      final w = ((c.maxWidth - gap * (perRow - 1)) / perRow).floorToDouble();
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final b in children) SizedBox(width: w, height: 40, child: b)],
      );
    });
  }

  List<Widget> _orderActionButtons(
    PosSaleOrder o,
    bool canEdit, {
    BuildContext? sheetCtx,
    bool desktopExtras = false,
  }) {
    void run(VoidCallback fn) {
      if (sheetCtx != null) Navigator.pop(sheetCtx);
      fn();
    }

    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canDelete =
        perm.canDelete('PosSaleOrders') || perm.canDelete('PosProducts');
    final canPay = perm.canPosPay();
    final canReturn = perm.canApprove('PosSaleReturns') ||
        perm.canApprove('PosSell') ||
        perm.canEdit('PosProducts');
    final canEInvoice = perm.canApprove('PosEInvoice') ||
        perm.canEdit('PosEInvoice') ||
        perm.canEdit('PosProducts');
    final canOrder = perm.canPosOrder();

    final btns = <Widget>[];
    if (o.status == 'Completed') {
      btns.add(_compactOrderBtn(
        label: _printBtnLabel(o),
        filled: true,
        onPressed: () => run(() => _printOrder(o)),
      ));
      btns.add(_compactOrderBtn(
        label: 'Tùy chọn in',
        onPressed: () => run(() => _printOptions(o)),
      ));
    }
    if (canEdit && o.status == 'Draft') {
      btns.add(_compactOrderBtn(
        label: 'Sửa',
        filled: true,
        onPressed: () => run(() => _openEditor(orderId: o.id)),
      ));
      if (desktopExtras && canPay) {
        btns.add(_compactOrderBtn(
          label: _completingId == o.id ? '…' : 'Hoàn thành',
          enabled: _completingId == null,
          onPressed: () => _completeOrder(o),
        ));
      }
    }
    if (canEdit && o.canCancelWithStock && perm.canPosCancelPaid()) {
      btns.add(_compactOrderBtn(
        label: 'Hủy đơn',
        color: Colors.red.shade700,
        onPressed: () => run(() => _cancelOrder(o)),
      ));
    }
    if (canEdit &&
        o.isDelivery &&
        (o.deliveryTrackingCode == null || o.deliveryTrackingCode!.isEmpty) &&
        o.status != 'Cancelled') {
      btns.add(_compactOrderBtn(
        label: 'Vận đơn',
        filled: true,
        color: (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF0F766E)),
        onPressed: () => run(() => _createShipmentFromList(o)),
      ));
    }
    if (canReturn && o.status == 'Completed' && !o.isFullyReturned) {
      btns.add(_compactOrderBtn(
        label: 'Trả hàng',
        onPressed: () async {
          if (sheetCtx != null) Navigator.pop(sheetCtx);
          final ok = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => PosSaleReturnScreen(orderId: o.id),
            ),
          );
          if (ok == true && mounted) {
            _load();
            // Khung chi tiết đang mở giữ số cũ (Tổng 305.171 trong khi dòng đã 256.623).
            unawaited(_refreshExpandedDetail(o.id));
          }
        },
      ));
    }
    if (canEInvoice && o.status == 'Completed') {
      btns.add(_compactOrderBtn(
        label: 'HĐĐT',
        onPressed: () => _showEInvoiceActions(o),
      ));
    }
    if (canOrder && desktopExtras && o.status == 'Completed') {
      btns.add(_compactOrderBtn(
        label: 'Sao chép',
        onPressed: () => _copyOrder(o),
      ));
    }
    if (canDelete && o.canDeleteFromList) {
      btns.add(_compactOrderBtn(
        label: 'Xóa',
        color: Colors.red,
        onPressed: () => run(() => _deleteOrder(o)),
      ));
    }
    // Xóa hẳn đơn + mọi chứng từ liên quan — chỉ quyền Xóa «Hóa đơn» (không nhận quyền Sửa / Hàng hóa).
    if (perm.canDelete('PosSaleOrders')) {
      btns.add(_compactOrderBtn(
        label: 'Xóa hoàn toàn',
        filled: true,
        color: SboxColors.danger,
        onPressed: () => run(() => _purgeOrder(o)),
      ));
    }
    return btns;
  }

  // ── Màn chia đôi (C20 ngang): đơn đang xem ở cột phải ──
  bool _md = false;
  PosSaleOrder? _mdOrder;
  List<Map<String, dynamic>> _mdPayments = const [];
  bool _mdLoading = false;

  /// Đổi lọc / tìm / trang hoặc xóa mà đơn đang xem không còn trong danh sách → về «Chọn hóa đơn bên trái».
  void _dropMissingMdOrder() {
    final o = _mdOrder;
    if (o != null && !_items.any((x) => x.id == o.id)) _mdOrder = null;
  }

  Future<void> _selectMdOrder(PosSaleOrder summary) async {
    setState(() {
      _mdOrder = summary;
      _mdPayments = const [];
      _mdLoading = true;
    });
    final results = await Future.wait([_api.getPosSale(summary.id), _api.getPosSalePayments(summary.id)]);
    if (!mounted || _mdOrder?.id != summary.id) return;
    final res = results[0];
    final payRes = results[1];
    if (res['isSuccess'] == true && res['data'] is Map<String, dynamic>) {
      _patchOrderInList(PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>));
    }
    setState(() {
      _mdPayments = payRes['isSuccess'] == true && payRes['data'] is List
          ? (payRes['data'] as List).cast<Map<String, dynamic>>()
          : const [];
      _mdLoading = false;
    });
  }

  Widget _buildMdOrderPane(bool canEdit) {
    final o = _mdOrder;
    if (o == null) {
      return ColoredBox(
        color: SboxColors.slate50,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.receipt_long_outlined, size: 56, color: SboxColors.slate400),
              const SizedBox(height: 12),
              Text(tr('Chọn hóa đơn bên trái'),
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text(tr('Chi tiết, lịch sử thanh toán và thao tác (in lại, trả hàng, hủy…) hiện ở đây'),
                  style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
            ],
          ),
        ),
      );
    }
    return ColoredBox(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(children: [
              Expanded(
                child: Text(tr('Chi tiết hóa đơn'),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              ),
              IconButton(
                tooltip: tr('Đóng'),
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => _mdOrder = null),
              ),
            ]),
          ),
          const Divider(height: 1),
          Expanded(
            child: _mdLoading
                ? const LoadingWidget()
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PosSaleOrderReceiptView(order: o),
                        _mobilePaymentHistory(o, _mdPayments),
                      ],
                    ),
                  ),
          ),
          const Divider(height: 1),
          // Nút thao tác ghim đáy.
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: _orderDetailActionBar(_orderActionButtons(o, canEdit)),
          ),
        ],
      ),
    );
  }

  Future<void> _showMobileOrderDetail(PosSaleOrder summary, bool canEdit) async {
    PosSaleOrder order = summary;
    final results = await Future.wait([_api.getPosSale(summary.id), _api.getPosSalePayments(summary.id)]);
    final res = results[0];
    final payRes = results[1];
    final payments = payRes['isSuccess'] == true && payRes['data'] is List
        ? (payRes['data'] as List).cast<Map<String, dynamic>>()
        : <Map<String, dynamic>>[];
    if (mounted && res['isSuccess'] == true && res['data'] is Map<String, dynamic>) {
      order = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      _patchOrderInList(order);
    }
    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.88,
        minChildSize: 0.45,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 8, 8),
              child: Row(
                children: [
                  // Mã đơn + trạng thái đã có ở đầu tờ hóa đơn bên dưới.
                  Expanded(
                    child: Text(
                      tr('Chi tiết hóa đơn'),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                controller: scrollCtrl,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    PosSaleOrderReceiptView(order: order),
                    _mobilePaymentHistory(order, payments),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: _orderDetailActionBar(
                  _orderActionButtons(order, canEdit, sheetCtx: ctx),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildKiotInvoiceTile(PosSaleOrder o, bool canEdit) {
    final dt = o.saleDate ?? o.createdAt;
    final timeStr =
        dt != null ? DateFormat('dd/MM/yyyy HH:mm', 'vi_VN').format(dt.toLocal()) : '—';
    final firstLine = o.lines.isNotEmpty ? o.lines.first : null;
    final isCancelled = o.status == 'Cancelled';

    final selected = _md && _mdOrder?.id == o.id;
    return Material(
      color: selected ? PosTheme.kiotBlueLight : posSaleOrderRowBackground(o.status),
      shape: selected
          ? const Border(left: BorderSide(color: PosTheme.kiotBlue, width: 3))
          : null,
      child: InkWell(
        onTap: () => _md ? _selectMdOrder(o) : _showMobileOrderDetail(o, canEdit),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Dòng 1: khách (cỡ nhỏ hơn để hết 1 hàng) · tổng tiền phải. Canh trên: đơn có trả hàng
              // (tổng + «Đã trả …» 2 dòng) trước đây đẩy tên khách xuống giữa, lệch các dòng khác.
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isCancelled) ...[
                    Icon(Icons.cancel, size: 16, color: Colors.red.shade700),
                    const SizedBox(width: 4),
                  ],
                  Expanded(
                    child: Text(
                      _customerWithTable(o),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        color: isCancelled ? Colors.red.shade800 : null,
                        decoration:
                            isCancelled ? TextDecoration.lineThrough : null,
                        decorationColor:
                            isCancelled ? Colors.red.shade400 : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _buildOrderTotalColumn(o),
                ],
              ),
              const SizedBox(height: 4),
              // Dòng 2: mã đơn trái · trạng thái (dưới tổng tiền) phải. Mã đơn luôn đủ chữ — chip
              // «Hoàn thành» + «Trả một phần · … đ» thu nhỏ lại thay vì cắt mã thành «HD291020260…».
              Row(
                children: [
                  Text(
                    tr(o.orderNo),
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: PosTheme.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: posSaleOrderStatusChip(o.status,
                            returnStatus: o.returnStatus, returnedAmount: o.returnedAmount),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Text(
                    tr(timeStr),
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 11,
                      color: PosTheme.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Tên ngân hàng dài: rút gọn «…» — trước đây chiếm hết dòng, giờ bán bị ép mỗi dòng một chữ số.
                  Expanded(
                    child: Text(
                      // Đơn tạm / đã hủy: paymentLabel trả mã thô (Cash…) → hiện tiếng Việt.
                      tr(posPaymentMethodVi(o.paymentLabel)),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontSize: 11,
                        color: o.paymentLabel.contains('Công nợ') ? SboxColors.dangerText : PosTheme.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              if (firstLine != null) ...[
                const SizedBox(height: 6),
                Text(
                  tr('${firstLine.productName} x${_qtyFmt(firstLine.qty)}'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _qtyFmt(double q) {
    return q == q.roundToDouble() ? q.toStringAsFixed(0) : q.toStringAsFixed(1);
  }

  Widget _cell(_ListColumn c, Widget child) {
    final padded = Padding(padding: const EdgeInsets.only(left: 12), child: child);
    if (c == _ListColumn.status) return SizedBox(width: _statusColWidth, child: padded);
    return Expanded(flex: _colFlex(c), child: padded);
  }

  Widget _buildOrderBlock(PosSaleOrder o, bool canEdit) {
    final expanded = _expandedId == o.id;
    final dt = o.saleDate ?? o.createdAt;
    if (posUseMobileList(context)) {
      return PosMobileExpandableDocCard(
        expanded: expanded,
        onTap: () => _toggleExpand(o),
        code: o.orderNo,
        status: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (posEInvoiceHasTag(o.eInvoiceStatus)) ...[
              _eInvoiceChip(o),
              const SizedBox(width: 6),
            ],
            posSaleOrderStatusChip(o.status, returnStatus: o.returnStatus),
          ],
        ),
        accentColor: posSaleOrderAccentColor(o.status, fallback: PosTheme.kiotBlue),
        fields: [
          PosMobileField(
            'Thời gian',
            dt != null ? _dateFmt.format(dt.toLocal()) : '—',
          ),
          PosMobileField('Khách', _customerWithTable(o)),
          PosMobileField('Tổng', '${_moneyFmt.format(o.payableTotal)} đ'),
          if (o.hasReturns)
            PosMobileField('Đã trả', '${_moneyFmt.format(o.returnedAmount)} đ'),
        ],
        detail: expanded ? _buildDetailPanel(o, canEdit) : null,
      );
    }
    return Material(
      color: posSaleOrderRowBackground(o.status),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => _toggleExpand(o),
            hoverColor: o.status == 'Cancelled'
                ? Colors.red.shade100.withValues(alpha: 0.35)
                : SboxColors.slate100,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                      color: expanded ? SboxColors.slate200 : Colors.transparent),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    expanded ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_right,
                    size: 20,
                    color: o.status == 'Cancelled'
                        ? Colors.red.shade700
                        : PosTheme.textSecondary,
                  ),
                  const SizedBox(width: 4),
                  if (_visibleColumns.contains(_ListColumn.orderNo))
                    _cell(_ListColumn.orderNo, Row(
                        children: [
                          Flexible(
                            child: Text(
                              tr(o.orderNo),
                              style: TextStyle(
                                color: posSaleOrderAccentColor(o.status,
                                    fallback: PosTheme.kiotBlue),
                                fontWeight: FontWeight.w600,
                                fontSize: 12,
                                decoration: o.status == 'Cancelled'
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (posEInvoiceHasTag(o.eInvoiceStatus)) ...[
                            const SizedBox(width: 6),
                            Flexible(child: _eInvoiceChip(o)),
                          ],
                        ],
                      ),
                    ),
                  if (_visibleColumns.contains(_ListColumn.time))
                    _cell(_ListColumn.time, Text(
                        tr(dt != null ? _dateFmt.format(dt.toLocal()) : '—'),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  if (_visibleColumns.contains(_ListColumn.customer))
                    _cell(_ListColumn.customer, Text(
                        _customerWithTable(o),
                        style: posSaleOrderCancelledTextStyle(
                              o.status,
                              base: const TextStyle(fontSize: 12),
                            ) ??
                            const TextStyle(fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (_visibleColumns.contains(_ListColumn.subTotal))
                    _cell(_ListColumn.subTotal, Text(tr('${_moneyFmt.format(o.grossSubTotal)} đ'),
                          style: const TextStyle(fontSize: 12),
                          textAlign: TextAlign.right),
                    ),
                  if (_visibleColumns.contains(_ListColumn.discount))
                    _cell(_ListColumn.discount, Text(tr('${_moneyFmt.format(o.discount)} đ'),
                          style: const TextStyle(fontSize: 12),
                          textAlign: TextAlign.right),
                    ),
                  if (_visibleColumns.contains(_ListColumn.total))
                    _cell(_ListColumn.total, Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(tr('${_moneyFmt.format(o.payableTotal)} đ'),
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: o.status == 'Cancelled'
                                  ? Colors.red.shade800
                                  : null,
                              decoration: o.status == 'Cancelled'
                                  ? TextDecoration.lineThrough
                                  : null,
                              decorationColor: o.status == 'Cancelled'
                                  ? Colors.red.shade400
                                  : null,
                            ),
                            textAlign: TextAlign.right,
                          ),
                          if (o.hasReturns)
                            Text(tr('Đã trả ${_moneyFmt.format(o.returnedAmount)}'),
                              style: TextStyle(
                                fontSize: 10,
                                color: Colors.orange.shade800,
                              ),
                              textAlign: TextAlign.right,
                            ),
                        ],
                      ),
                    ),
                  if (_visibleColumns.contains(_ListColumn.paid))
                    _cell(_ListColumn.paid, Text(tr('${_moneyFmt.format(o.paidAmount)} đ'),
                          style: const TextStyle(fontSize: 12),
                          textAlign: TextAlign.right),
                    ),
                  if (_visibleColumns.contains(_ListColumn.balance))
                    _cell(_ListColumn.balance, Text(tr('${_moneyFmt.format(_balance(o))} đ'),
                          style: const TextStyle(fontSize: 12),
                          textAlign: TextAlign.right),
                    ),
                  if (_visibleColumns.contains(_ListColumn.payment))
                    // Thu chưa đủ → «Công nợ» / «Tiền mặt + Công nợ» (chữ đỏ).
                    _cell(_ListColumn.payment, Text(tr(posPaymentMethodVi(o.paymentLabel)),
                          style: TextStyle(
                              fontSize: 12,
                              color: o.paymentLabel.contains('Công nợ') ? SboxColors.dangerText : null,
                              fontWeight: o.paymentLabel.contains('Công nợ') ? FontWeight.w600 : null),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ),
                  if (_visibleColumns.contains(_ListColumn.delivery))
                    _cell(_ListColumn.delivery, Text(tr(o.isDelivery ? 'Có' : '—'),
                          style: const TextStyle(fontSize: 12)),
                    ),
                  if (_visibleColumns.contains(_ListColumn.deliveryStatus))
                    _cell(_ListColumn.deliveryStatus, Text(tr(o.deliveryStatus ?? '—'),
                          style: const TextStyle(fontSize: 12),
                          overflow: TextOverflow.ellipsis),
                    ),
                  if (_visibleColumns.contains(_ListColumn.status))
                    _cell(_ListColumn.status,
                      Align(
                        alignment: Alignment.centerLeft,
                        child: posSaleOrderStatusChip(o.status, returnStatus: o.returnStatus),
                      ),
                    ),
                  if (_visibleColumns.contains(_ListColumn.eInvoice))
                    _cell(_ListColumn.eInvoice, Align(
                        alignment: Alignment.centerLeft,
                        child: _eInvoiceChip(o),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (expanded) _buildDetailPanel(o, canEdit),
        ],
      ),
    );
  }

  Widget _buildDetailPanel(PosSaleOrder summary, bool canEdit) {
    if (_detailLoading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
      );
    }
    final o = _expandedDetail ?? summary;

    return Container(
      color: SboxColors.slate50,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _detailTabBtn(0, 'Thông tin'),
              _detailTabBtn(1, 'Lịch sử thanh toán'),
              // Trạng thái đã có ở dòng bảng và đầu tờ hoá đơn — không lặp lần 3.
            ],
          ),
          const SizedBox(height: 8),
          if (_detailTab == 0) _buildInfoTab(o) else _buildPaymentsTab(o),
          const SizedBox(height: 8),
          _orderDetailActionBar(
            _orderActionButtons(o, canEdit, desktopExtras: true),
          ),
        ],
      ),
    );
  }

  Widget _detailTabBtn(int idx, String label) {
    final active = _detailTab == idx;
    return TextButton(
      onPressed: () {
        setState(() => _detailTab = idx);
        if (idx == 1 && _expandedId != null) _loadPayments(_expandedId!);
      },
      style: TextButton.styleFrom(
        foregroundColor: active ? PosTheme.kiotBlue : PosTheme.textSecondary,
        textStyle: TextStyle(
            fontFamily: kVietnameseFontFamily,
            fontFamilyFallback: kVietnameseFontFallback,
            fontWeight: active ? FontWeight.w600 : FontWeight.normal,
            fontSize: 13),
      ),
      child: Text(tr(label)),
    );
  }

  Widget _buildInfoTab(PosSaleOrder o) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: PosSaleOrderReceiptView(order: o),
    );
  }

  // Text.rich (không phải RichText): kế thừa font của theme, RichText thì không.
  Widget _meta(String label, String value) => Text.rich(
        TextSpan(
          style: const TextStyle(fontSize: 12, color: SboxColors.text),
          children: [
            TextSpan(
                text: tr('$label: '),
                style: const TextStyle(color: PosTheme.textSecondary)),
            TextSpan(text: tr(value)),
          ],
        ),
      );

  /// Điện thoại: lịch sử thanh toán (thu khi bán, cọc trừ vào đơn, thu nợ sau) + còn phải thu.
  Widget _mobilePaymentHistory(PosSaleOrder o, List<Map<String, dynamic>> payments) {
    final balance = _balance(o);
    double paid = 0;
    final rows = <Widget>[];
    for (final p in payments) {
      final amount = ((p['amount'] ?? p['Amount']) as num?)?.toDouble() ?? 0;
      paid += amount;
      final kind = (p['kind'] ?? p['Kind'] ?? 'sale').toString();
      final paidAt = p['paidAt'] ?? p['PaidAt'];
      final dt = paidAt != null ? parseApiUtcDateTime(paidAt.toString()) : null;
      final method = posPaymentMethodVi((p['paymentMethod'] ?? p['PaymentMethod'])?.toString());
      final (icon, color, label) = switch (kind) {
        'deposit' => (Icons.event_available_outlined, SboxColors.brand600, 'Tiền cọc'),
        'debt' => (Icons.savings_outlined, SboxColors.success, 'Thu nợ'),
        _ => (Icons.point_of_sale_outlined, PosTheme.kiotBlue, 'Thu khi bán'),
      };
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(color: SboxColors.isBoss ? SboxColors.iconBox : color.withValues(alpha: 0.1), shape: BoxShape.circle),
            child: Icon(icon, size: 16, color: SboxColors.isBoss ? SboxColors.iconOnBox : color),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(label), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              Text(tr('${p['paymentNo'] ?? p['PaymentNo'] ?? ''}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary)),
              Text(
                tr([if (dt != null) _dateFmt.format(dt.toLocal()), if (method.isNotEmpty) method]
                    .join(' · ')),
                style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
              ),
            ]),
          ),
          const SizedBox(width: 8),
          Text(tr('${_moneyFmt.format(amount)} đ'),
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        ]),
      ));
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: PosTheme.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.history, size: 18, color: PosTheme.textSecondary),
          const SizedBox(width: 6),
          Expanded(
            child: Text(tr('Lịch sử thanh toán'), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
          ),
          if (payments.isNotEmpty)
            Text(tr('${payments.length} lần'), style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
        ]),
        const SizedBox(height: 4),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              tr(o.status == 'Completed' ? 'Chưa có thanh toán' : 'Đơn chưa hoàn thành — chưa ghi nhận thanh toán'),
              style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
            ),
          )
        else
          ...rows,
        const Divider(height: 16),
        Row(children: [
          Expanded(child: Text(tr('Đã thu'), style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary))),
          Text(tr('${_moneyFmt.format(paid)} đ'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        ]),
        if (o.status == 'Completed' && balance > 0.5) ...[
          const SizedBox(height: 4),
          Row(children: [
            Expanded(
              child: Text(tr('Còn phải thu'), style: TextStyle(fontSize: 12, color: Colors.red.shade700)),
            ),
            Text(tr('${_moneyFmt.format(balance)} đ'),
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.red.shade700)),
          ]),
        ],
        // Đơn chỉ lưu phương thức của tiền đã thu («Tiền mặt»): có phiếu thu nợ gắn đơn thì nói rõ đơn từng ghi nợ.
        if (o.status == 'Completed' &&
            balance <= 0.5 &&
            payments.any((p) => (p['kind'] ?? p['Kind']) == 'debt')) ...[
          const SizedBox(height: 4),
          Text(tr('Ghi nợ · đã thu đủ'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.success)),
        ],
      ]),
    );
  }

  Widget _buildPaymentsTab(PosSaleOrder o) {
    if (_payments.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Text(tr('Chưa có thanh toán'),
            style: TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
      );
    }
    return Column(
      children: _payments.map((p) {
        final paidAt = p['paidAt'] ?? p['PaidAt'];
        final dt = paidAt != null ? parseApiUtcDateTime(paidAt.toString()) : null;
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
              tr('${p['paymentNo'] ?? p['PaymentNo']} — ${_moneyFmt.format((p['amount'] ?? p['Amount'] as num?)?.toDouble() ?? 0)} đ'),
              style: const TextStyle(fontSize: 12)),
          subtitle: Text(
            tr([
              if (dt != null) _dateFmt.format(dt.toLocal()),
              p['paymentMethod'] ?? p['PaymentMethod'],
              // Ngoặc: «a ?? b != null» là «a ?? (b != null)» → ghi chú dạng chuỗi làm vỡ màn.
              if ((p['note'] ?? p['Note']) != null) p['note'] ?? p['Note'],
            ].whereType<String>().join(' · ')),
            style: const TextStyle(fontSize: 11),
          ),
        );
      }).toList(),
    );
  }
}
