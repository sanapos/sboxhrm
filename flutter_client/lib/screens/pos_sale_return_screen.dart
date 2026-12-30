import 'dart:convert';
import 'dart:async';
import '../utils/api_datetime.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_product.dart';
import '../models/pos_sale_order.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../widgets/notification_overlay.dart';
import '../utils/pos_sale_order_print.dart';
import '../utils/pos_sell_stock_patch.dart';
import '../widgets/pos/pos_cancel_return_reason_dialog.dart';
import '../widgets/pos/pos_mobile_widgets.dart';
import '../widgets/pos/pos_pick_sale_order_dialog.dart';
import '../widgets/pos/pos_product_image.dart';
import '../widgets/pos/pos_theme.dart';
import '../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
import '../utils/pos_request_id.dart';
const _kiotBlue = PosTheme.kiotBlue;

/// Trả hàng bán — chọn hóa đơn hoàn thành, nhập SL trả từng dòng.
class PosSaleReturnScreen extends StatefulWidget {
  const PosSaleReturnScreen({super.key, this.orderId});

  final String? orderId;

  @override
  State<PosSaleReturnScreen> createState() => _PosSaleReturnScreenState();
}

class _PosSaleReturnScreenState extends State<PosSaleReturnScreen> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _qtyFmt = NumberFormat('#,##0.####', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy HH:mm', 'vi_VN');

  PosSaleOrder? _order;
  final Map<String, PosProduct> _productMeta = {};
  List<_ReturnHistory> _history = [];
  bool _loading = true;
  bool _submitting = false;
  /// Mã chống trùng trả hàng: bấm lại (504 / mất mạng mà máy chủ đã ghi) với cùng nội dung → máy chủ trả
  /// lại đúng phiếu trả đó, không hoàn tiền / cộng kho lần hai.
  String? _returnReqId;
  String? _returnReqFp;
  String _refundPaymentMethod = 'Tiền mặt';
  static const _refundMethods = [
    'Tiền mặt',
    'Chuyển khoản',
    'VietQR',
    'Thẻ',
    'Ví điện tử',
  ];
  final List<_ReturnLine> _lines = [];

  /// Gợi ý phương thức hoàn theo đơn gốc — luôn là một mục trong [_refundMethods] (giá trị gửi lên = giá trị
  /// đang hiện). Trước đây gán nguyên chuỗi đơn («BIDV 0123…», «Tiền mặt + Chuyển khoản», «MoMo»): ô chọn
  /// hiện «Tiền mặt» nhưng máy chủ ghi phiếu chi theo chuỗi gốc → két / tài khoản lệch.
  /// Đơn nhiều hình thức: mặc định tiền mặt (hoàn tại quầy), thu ngân đổi nếu chuyển khoản lại.
  static String _refundMethodFor(String orderMethod) {
    final m = orderMethod.trim().toLowerCase();
    if (m.isEmpty || m.contains('+') || m.contains('mặt') || m == 'cash' || m == 'cod') {
      return 'Tiền mặt';
    }
    if (m.contains('qr')) return 'VietQR';
    if (m.contains('thẻ') || m.contains('card')) return 'Thẻ';
    if (m.contains('momo') || m.contains('ví') || m.contains('wallet') ||
        m.contains('zalopay') || m.contains('vnpay') || m.contains('shopeepay')) {
      return 'Ví điện tử';
    }
    // Chuyển khoản / Tingee / «<ngân hàng> <số TK>».
    return 'Chuyển khoản';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    for (final l in _lines) {
      l.qtyCtrl.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (widget.orderId != null) {
      await _loadOrder(widget.orderId!);
    } else {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickOrder() async {
    final picked = await showPosPickSaleOrderDialog(context);
    if (!mounted) return;
    if (picked == null) return;
    await _loadOrder(picked.id);
  }

  Future<void> _loadProductMeta(PosSaleOrder order) async {
    _productMeta.clear();
    final ids = order.lines.map((l) => l.productId).toSet();
    for (final id in ids) {
      final res = await _api.getPosProduct(id);
      if (res['isSuccess'] == true && res['data'] is Map) {
        _productMeta[id] =
            PosProduct.fromJson(res['data'] as Map<String, dynamic>);
      }
    }
  }

  Future<void> _loadReturnHistory(String orderId) async {
    _history = [];
    final res = await _api.getPosSaleReturns(orderId);
    if (res['isSuccess'] == true && res['data'] is List) {
      _history = (res['data'] as List)
          .map((e) => _ReturnHistory.fromJson(e as Map<String, dynamic>))
          .toList();
    }
  }

  Future<void> _loadOrder(String id) async {
    setState(() => _loading = true);
    final res = await _api.getPosSale(id);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final order = PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      if (order.status != 'Completed') {
        setState(() => _loading = false);
        NotificationOverlayManager().showWarning(
          title: 'Trả hàng',
          message: tr('Chỉ trả hàng trên đơn đã hoàn thành'),
        );
        return;
      }
      for (final l in _lines) {
        l.qtyCtrl.dispose();
      }
      _lines.clear();
      for (final l in order.lines) {
        if (l.returnedQty >= l.qty) continue;
        _lines.add(_ReturnLine(line: l, qtyCtrl: TextEditingController(text: '0')));
      }
      await _loadProductMeta(order);
      await _loadReturnHistory(id);
      if (!mounted) return;
      setState(() {
        _order = order;
        _refundPaymentMethod = _refundMethodFor(order.paymentMethod);
        _loading = false;
      });
    } else {
      setState(() => _loading = false);
      NotificationOverlayManager().showError(
        title: 'Trả hàng',
        message: res['message']?.toString() ?? 'Không tải được hóa đơn',
      );
    }
  }

  double _returnQty(_ReturnLine rl) =>
      double.tryParse(rl.qtyCtrl.text.replaceAll(',', '.')) ?? 0;

  double _unitRefund(PosSaleOrderLine l) {
    if (l.qty <= 0) return l.unitPrice;
    if (l.lineTotal > 0) return l.lineTotal / l.qty;
    return l.unitPrice;
  }

  /// Hệ số chia giảm giá đơn / voucher / đổi điểm vào từng dòng — giống server
  /// (PosReportMoney.Factors). Trước đây màn này báo hoàn 30.000 trong khi server
  /// ghi 29.129 (đơn có voucher) → thu ngân trả thừa tiền mặt.
  double get _billFactor {
    final o = _order;
    if (o == null) return 1;
    final sum = o.lines.fold<double>(0, (s, l) => s + l.lineTotal);
    if (sum <= 0) return 1;
    final f = (sum - o.discount - o.voucherDiscount - o.pointsDiscount) / sum;
    return f.clamp(0.0, 1.0);
  }

  ({double gross, double allocated, double refund}) get _returnBreakdown {
    final o = _order;
    if (o == null) return (gross: 0, allocated: 0, refund: 0);
    return posReturnRefundBreakdown(o, [for (final rl in _lines) (rl.line, _returnQty(rl))]);
  }

  double get _returnTotal => _returnBreakdown.refund;

  void _setReturnQty(_ReturnLine rl, double value) {
    final max = rl.maxReturnable;
    var next = value;
    if (next < 0) next = 0;
    if (next > max) next = max;
    // Giữ đủ 4 chữ số lẻ như SL dòng (0,125 · 1,3333): làm tròn 2 số thành 0,13 > SL còn lại → bị chặn trả.
    rl.qtyCtrl.text = next == next.roundToDouble()
        ? next.toStringAsFixed(0)
        : next
            .toStringAsFixed(4)
            .replaceFirst(RegExp(r'0+$'), '')
            .replaceFirst(RegExp(r'\.$'), '');
    setState(() {});
  }

  void _adjustReturnQty(_ReturnLine rl, double delta) {
    _setReturnQty(rl, _returnQty(rl) + delta);
  }

  Future<void> _voidReturn(String returnNo) async {
    final order = _order;
    if (order == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy phiếu trả hàng')),
        content: Text(tr('Hủy phiếu $returnNo?\nTrừ lại kho, hoàn tác tiền trên đơn ${order.orderNo}.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Hủy trả')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _submitting = true);
    final res = await _api.cancelPosSaleReturn(order.id, returnNo);
    if (!mounted) return;
    setState(() => _submitting = false);
    if (res['isSuccess'] == true && res['data'] is Map) {
      final updated =
          PosSaleOrder.fromJson(res['data'] as Map<String, dynamic>);
      for (final l in _lines) {
        l.qtyCtrl.dispose();
      }
      _lines.clear();
      for (final l in updated.lines) {
        if (l.returnedQty >= l.qty) continue;
        _lines.add(
            _ReturnLine(line: l, qtyCtrl: TextEditingController(text: '0')));
      }
      await _loadReturnHistory(order.id);
      setState(() => _order = updated);
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      NotificationOverlayManager().showSuccess(
        title: 'Đã hủy trả hàng',
        message: '$returnNo · ${updated.orderNo}',
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hủy được phiếu trả hàng',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  /// Chọn đúng [need] seri máy khách trả lại; null nếu huỷ.
  Future<List<String>?> _pickSerials(String name, List<String> serials, int need) {
    final picked = <String>{};
    return showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: Text(tr('Chọn seri máy trả — $name')),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(tr('Chọn đúng $need máy (đã chọn ${picked.length}). Chỉ máy được chọn bị huỷ bảo hành.'),
                    style: const TextStyle(fontSize: 12)),
                for (final s in serials)
                  CheckboxListTile(
                    dense: true,
                    value: picked.contains(s),
                    title: Text(s),
                    onChanged: (v) => setD(() {
                      if (v == true) {
                        if (picked.length < need) picked.add(s);
                      } else {
                        picked.remove(s);
                      }
                    }),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Huỷ'))),
            FilledButton(
              onPressed: picked.length == need ? () => Navigator.pop(ctx, picked.toList()) : null,
              child: Text(tr('Xác nhận')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit() async {
    final order = _order;
    if (order == null) return;

    final bodyLines = <Map<String, dynamic>>[];
    for (final rl in _lines) {
      final qty = _returnQty(rl);
      if (qty <= 0) continue;
      if (qty > rl.maxReturnable + 0.00005) {
        NotificationOverlayManager().showWarning(
          title: 'Trả hàng',
          message: tr('Vượt SL còn lại: ${rl.line.productName}'),
        );
        return;
      }
      // Hàng có seri: trả một phần số máy → phải chọn đúng máy khách trả (bảo hành theo seri).
      List<String>? pickedSerials;
      final active = rl.activeSerials;
      if (active.isNotEmpty && qty.round() < active.length) {
        pickedSerials = await _pickSerials(rl.line.productName, active, qty.round());
        if (pickedSerials == null) return;
      }
      bodyLines.add({
        'productId': rl.line.productId,
        'qty': qty,
        if (rl.line.variantId != null) 'variantId': rl.line.variantId,
        // Trả đúng dòng đang chọn (đơn 1 thùng + 2 chai: trả «2» ở dòng chai không rơi vào dòng thùng).
        if ((rl.line.id ?? '').isNotEmpty) 'saleOrderLineId': rl.line.id,
        if (pickedSerials != null) 'serialNumbers': pickedSerials,
      });
    }
    if (bodyLines.isEmpty) {
      NotificationOverlayManager()
          .showWarning(title: 'Trả hàng', message: tr('Chưa nhập số lượng trả'));
      return;
    }

    final reasonCfg = await fetchCancelReturnReasonConfig(_api);
    if (!mounted) return;
    final reasonResult = await showPosCancelReturnReasonDialog(
      context,
      config: reasonCfg,
      title: 'Lý do trả hàng',
    );
    if (reasonResult == null || !mounted) return;
    // Cửa hàng tắt «lý do trả hàng» → trước đây bấm TRẢ HÀNG là chi tiền ngay, không hỏi lại.
    if (!reasonCfg.enabled) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Xác nhận trả hàng')),
          content: Text(tr(
              'Hoàn ${_moneyFmt.format(_returnTotal)} cho khách qua $_refundPaymentMethod?')),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Huỷ')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Trả hàng')),
            ),
          ],
        ),
      );
      if (go != true || !mounted) return;
    }

    setState(() => _submitting = true);
    final note = _noteCtrl.text.trim();
    final reqFp = '${order.id}|${jsonEncode(bodyLines)}|$_refundPaymentMethod';
    if (_returnReqId == null || _returnReqFp != reqFp) {
      _returnReqId = PosRequestId.newId();
      _returnReqFp = reqFp;
    }
    final res = await _api.returnPosSale(order.id, {
      'clientRequestId': _returnReqId,
      'lines': bodyLines,
      if (note.isNotEmpty) 'note': note,
      'refundPaymentMethod': _refundPaymentMethod,
      if (reasonResult.reason.isNotEmpty) 'reason': reasonResult.reason,
      if ((reasonResult.detailNote ?? '').isNotEmpty)
        'detailNote': reasonResult.detailNote,
    });
    if (!mounted) return;
    setState(() => _submitting = false);

    if (res['isSuccess'] == true) {
      _returnReqId = null;
      _returnReqFp = null;
      final refund = res['data'] is Map
          ? (res['data'] as Map)['refundTotal']
          : null;
      final refundAmt = _num(refund);
      // Đơn còn nợ: server trừ vào nợ của đơn trước, phần dư mới hoàn tiền.
      final resData = res['data'] is Map ? res['data'] as Map : const {};
      final debtOffset = _num(resData['debtOffset']);
      final cashRefund = resData.containsKey('cashRefund')
          ? _num(resData['cashRefund'])
          : refundAmt;
      final stockLines = bodyLines
          .map(
            (line) => PosSellStockLineDelta(
              productId: line['productId']?.toString() ?? '',
              variantId: line['variantId']?.toString(),
              qty: _num(line['qty']),
              addBack: true,
            ),
          )
          .where((l) => l.productId.isNotEmpty && l.qty > 0)
          .toList();
      NotificationOverlayManager().showSuccess(
        title: 'Trả hàng thành công',
        message: refund != null
            ? [
                if (debtOffset > 0) tr('Trừ nợ ${_moneyFmt.format(debtOffset)}'),
                if (cashRefund > 0 || debtOffset <= 0)
                  tr('Hoàn ${_moneyFmt.format(cashRefund)} · $_refundPaymentMethod'),
              ].join(' · ')
            : 'Đã ghi nhận trả hàng · ${order.orderNo}',
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange(sellStockLines: stockLines);

      // In phiếu trả hàng gọn (máy hóa đơn / Print Agent).
      // Giá dòng đã chia giảm giá đơn / voucher (như số máy chủ hoàn); tổng in = số thực hoàn khách (tiền hàng + VAT
      // hoàn = trừ nợ + tiền trả lại). Trước đây dòng in giá gốc, tổng in tiền hàng chưa VAT → phiếu lệch số đã trả.
      final factor = _billFactor;
      final refundGross = resData.containsKey('cashRefund') ? debtOffset + cashRefund : refundAmt;
      final printTotal = refundGross > 0 ? refundGross : _returnTotal;
      final vatPart = refundAmt > 0 ? refundGross - refundAmt : 0.0;
      final printLines = <PosSaleOrderLine>[];
      for (final rl in _lines) {
        final qty = _returnQty(rl);
        if (qty <= 0) continue;
        final unit = _unitRefund(rl.line) * factor;
        printLines.add(PosSaleOrderLine(
          id: rl.line.id,
          productId: rl.line.productId,
          variantId: rl.line.variantId,
          productName: rl.line.productName,
          unitName: rl.line.unitName,
          qty: qty,
          unitPrice: unit,
          lineTotal: unit * qty,
          lineNote: rl.line.lineNote,
        ));
      }
      if (printLines.isNotEmpty && mounted) {
        unawaited(printPosSaleReturn(
          context: context,
          sourceOrder: order,
          returnLines: printLines,
          refundTotal: printTotal,
          note: [
            if (note.isNotEmpty) note,
            if (vatPart >= 0.5) 'Gồm VAT hoàn ${_moneyFmt.format(vatPart)}',
            if (debtOffset > 0)
              'Trừ nợ đơn ${_moneyFmt.format(debtOffset)}, hoàn ${_moneyFmt.format(cashRefund)}',
            if (reasonResult.reason.isNotEmpty) 'Lý do: ${reasonResult.reason}',
          ].join(' · '),
          refundPaymentMethod: _refundPaymentMethod,
          returnNo: resData['returnNo']?.toString(),
        ));
      }

      if (mounted) Navigator.of(context).pop(true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không trả hàng được',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  double _num(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse(v?.toString() ?? '') ?? 0;
  }

  bool get _mobile => posUseMobileList(context);

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final canReturn = perm.canEdit('PosSell') || perm.canEdit('PosProducts');

    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr(_order != null ? 'Trả hàng' : 'Trả hàng bán')),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        // Chưa chọn HĐ: giữa màn đã có nút «Chọn hóa đơn» — không lặp «Đổi HĐ» trên thanh tiêu đề.
        actions: sboxBarActions([
          if (_order != null)
          TextButton.icon(
            onPressed: _pickOrder,
            icon: const Icon(Icons.receipt_long, color: SboxColors.isBoss ? SboxColors.onBar : SboxColors.primary, size: 18),
            label: Text(tr('Đổi HĐ'), style: TextStyle(color: SboxColors.isBoss ? SboxColors.onBar : SboxColors.primary)),
          ),
        ]),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _kiotBlue))
          : _order == null
              ? _buildEmptyPick()
              : _mobile
                  ? _buildMobileBody()
                  : _buildDesktopBody(),
      bottomNavigationBar: _order != null ? _buildBottomBar(canReturn) : null,
    );
  }

  Widget _buildEmptyPick() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.assignment_return_outlined,
                size: 56, color: _kiotBlue.withOpacity(0.6)),
            const SizedBox(height: 16),
            Text(tr('Chọn hóa đơn trả hàng'),
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(tr('Chọn hóa đơn đã hoàn thành để trả một phần hoặc toàn bộ hàng.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: PosTheme.textSecondary),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: _kiotBlue,
                minimumSize: const Size(220, 48),
              ),
              onPressed: _pickOrder,
              icon: const Icon(Icons.search),
              label: Text(tr('Chọn hóa đơn')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOrderHeader(PosSaleOrder o) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: PosTheme.mobileCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr(o.orderNo),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: _kiotBlue,
                  ),
                ),
              ),
              if ((o.saleDate ?? o.createdAt) != null)
                Text(
                  tr(_dateFmt.format((o.saleDate ?? o.createdAt)!.toLocal())),
                  style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(tr('Khách: ${o.customerName ?? 'Khách lẻ'}')),
          if (o.sellerLabel != null)
            Text(tr('NV: ${o.sellerLabel}'),
                style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
          const SizedBox(height: 8),
          Row(
            children: [
              _chip('Tổng HĐ', _moneyFmt.format(o.payableTotal)),
              if (o.returnedAmount > 0) ...[
                const SizedBox(width: 8),
                _chip('Đã trả', _moneyFmt.format(o.returnedAmount), orange: true),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _chip(String label, String value, {bool orange = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: orange ? Colors.orange.shade50 : SboxColors.brand50,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        tr('$label: $value'),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: orange ? Colors.orange.shade800 : _kiotBlue,
        ),
      ),
    );
  }

  Widget _buildMobileBody() {
    final o = _order!;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      children: [
        _buildOrderHeader(o),
        if (_history.isNotEmpty) ...[
          const SizedBox(height: 12),
          _buildHistorySection(),
        ],
        const SizedBox(height: 12),
        Text(tr('Chọn hàng trả'),
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
        const SizedBox(height: 8),
        if (_lines.isEmpty)
          Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text(tr('Đã trả hết hàng trong đơn'))),
          )
        else
          ..._lines.map((rl) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _mobileLineCard(rl),
              )),
        const SizedBox(height: 8),
        _buildRefundMethodPicker(),
        const SizedBox(height: 8),
        TextField(
          controller: _noteCtrl,
          maxLines: 2,
          decoration: InputDecoration(
            hintText: tr('Ghi chú trả hàng'),
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
        const SizedBox(height: 80),
      ],
    );
  }

  Widget _buildRefundMethodPicker() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: PosTheme.mobileCardDecoration(),
      child: DropdownButtonFormField<String>(
        value: _refundMethods.contains(_refundPaymentMethod)
            ? _refundPaymentMethod
            : _refundMethods.first,
        decoration: InputDecoration(
          labelText: tr('Phương thức hoàn tiền'),
          border: InputBorder.none,
        ),
        items: _refundMethods
            .map((m) => DropdownMenuItem(value: m, child: Text(tr(m))))
            .toList(),
        onChanged: _submitting
            ? null
            : (v) {
                if (v == null) return;
                setState(() => _refundPaymentMethod = v);
              },
      ),
    );
  }

  Widget _buildHistorySection() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: PosTheme.mobileCardDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Lịch sử trả'),
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 8),
          ..._history.take(5).map((h) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        tr(h.returnNo),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: h.isVoided
                              ? PosTheme.textSecondary
                              : _kiotBlue,
                          decoration:
                              h.isVoided ? TextDecoration.lineThrough : null,
                        ),
                      ),
                    ),
                    if (h.isVoided)
                      Container(
                        margin: const EdgeInsets.only(right: 6),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: SboxColors.slate200,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(tr('Đã hủy'),
                            style: TextStyle(fontSize: 10)),
                      )
                    else
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                            minWidth: 32, minHeight: 32),
                        tooltip: tr('Hủy phiếu trả'),
                        icon: const Icon(Icons.cancel_outlined,
                            size: 18, color: Colors.red),
                        onPressed: _submitting
                            ? null
                            : () => _voidReturn(h.returnNo),
                      ),
                    // Rộng cố định, canh phải: số tiền các phiếu thẳng cột dù nút hủy / nhãn «Đã hủy» khác rộng.
                    SizedBox(
                      width: 110,
                      child: Text(
                      '${_moneyFmt.format(h.refundAmount)} đ',
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: h.isVoided
                            ? PosTheme.textSecondary
                            : null,
                        decoration:
                            h.isVoided ? TextDecoration.lineThrough : null,
                      ),
                    ),
                    ),
                  ],
                ),
              )),
        ],
      ),
    );
  }

  Widget _mobileLineCard(_ReturnLine rl) {
    final l = rl.line;
    final meta = _productMeta[l.productId];
    final ret = _returnQty(rl);
    final unit = _unitRefund(l);
    final lineTotal = ret * unit;
    final code = meta?.productCode ?? meta?.barcode ?? '';

    return Container(
      decoration: PosTheme.mobileCardDecoration(),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              PosProductImage(
                productId: l.productId,
                imageUrl: meta?.imageUrl,
                size: 36,
                borderRadius: 6,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(trLabel(l.productName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13)),
                    Text(
                      tr([
                        if (code.isNotEmpty) code,
                        '${_moneyFmt.format(unit)}/${l.unitName ?? 'cái'}',
                        'Còn ${_qtyFmt.format(rl.maxReturnable)}',
                      ].join(' · ')),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 10, color: PosTheme.textSecondary),
                    ),
                  ],
                ),
              ),
              if (ret > 0)
                Text(tr(_moneyFmt.format(lineTotal)),
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                        color: _kiotBlue)),
            ],
          ),
          const SizedBox(height: 8),
          // Bộ tăng giảm gọn bên phải (trước: ô SL giãn hết hàng, viền dính nút «−», nhãn nổi đè viền).
          Row(
            children: [
              Text(tr('SL trả'),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
              const Spacer(),
              TextButton(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: rl.maxReturnable > 0
                    ? () => _setReturnQty(rl, rl.maxReturnable)
                    : null,
                child: Text(tr('Hết'),
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 6),
              _qtyBtn(Icons.remove, ret > 0 ? () => _adjustReturnQty(rl, -1) : null),
              const SizedBox(width: 6),
              SizedBox(
                width: 64,
                child: TextField(
                  controller: rl.qtyCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[\d.,]')),
                  ],
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 8),
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (v) {
                    _setReturnQty(rl, double.tryParse(v.replaceAll(',', '.')) ?? 0);
                  },
                ),
              ),
              const SizedBox(width: 6),
              _qtyBtn(Icons.add, ret < rl.maxReturnable ? () => _adjustReturnQty(rl, 1) : null,
                  primary: true),
            ],
          ),
        ],
      ),
    );
  }

  Widget _qtyBtn(IconData icon, VoidCallback? onTap, {bool primary = false}) {
    return Material(
      color: primary ? _kiotBlue : SboxColors.slate200,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 40,
          height: 40,
          child: Icon(icon, size: 18, color: primary ? Colors.white : SboxColors.text),
        ),
      ),
    );
  }

  Widget _buildDesktopBody() {
    final o = _order!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 3,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: InkWell(
                  onTap: _pickOrder,
                  child: Row(
                    children: [
                      const Icon(Icons.search, size: 18, color: PosTheme.textSecondary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(tr('Trả hàng / ${o.orderNo} — ${o.sellerLabel ?? ''}'),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: _kiotBlue,
                          ),
                        ),
                      ),
                      const Icon(Icons.chevron_right, color: PosTheme.textSecondary),
                    ],
                  ),
                ),
              ),
              _buildTableHeader(),
              Expanded(
                child: _lines.isEmpty
                    ? Center(child: Text(tr('Đã trả hết hàng trong đơn')))
                    : ListView.separated(
                        padding: EdgeInsets.zero,
                        itemCount: _lines.length,
                        separatorBuilder: (_, __) =>
                            const Divider(height: 1, color: PosTheme.border),
                        itemBuilder: (_, i) => _desktopLineRow(_lines[i], i),
                      ),
              ),
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildRefundMethodPicker(),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _noteCtrl,
                      decoration: InputDecoration(
                        hintText: tr('Ghi chú trả hàng'),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SizedBox(width: 300, child: _buildSidebar(o)),
      ],
    );
  }

  Widget _buildTableHeader() {
    return Container(
      color: (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          SizedBox(width: 28, child: Text(tr('STT'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
          SizedBox(width: 44),
          Expanded(child: Text(tr('Tên hàng'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
          SizedBox(width: 56, child: Text(tr('ĐVT'), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
          SizedBox(width: 170, child: Text(tr('SL trả'), textAlign: TextAlign.center, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
          SizedBox(width: 72, child: Text(tr('Giá'), textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
          SizedBox(width: 80, child: Text(tr('T.Tiền'), textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }

  Widget _desktopLineRow(_ReturnLine rl, int index) {
    final l = rl.line;
    final meta = _productMeta[l.productId];
    final ret = _returnQty(rl);
    final unit = _unitRefund(l);
    final lineTotal = ret * unit;

    return Material(
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: 28,
              child: Text(tr('${index + 1}'),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
            ),
            PosProductImage(
              productId: l.productId,
              imageUrl: meta?.imageUrl,
              size: 40,
              borderRadius: 4,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(trLabel(l.productName),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                  Text(tr('Còn trả ${_qtyFmt.format(rl.maxReturnable)}'),
                    style: const TextStyle(fontSize: 10, color: PosTheme.textSecondary),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 56,
              child: Text(trLabel(l.unitName ?? 'cái'), style: const TextStyle(fontSize: 12)),
            ),
            // Nút −/+ 40dp như màn trả hàng điện thoại (trước icon 16dp, vùng chạm 28dp).
            SizedBox(
              width: 170,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _qtyBtn(Icons.remove, ret > 0 ? () => _adjustReturnQty(rl, -1) : null),
                  Expanded(
                    child: Text(
                      tr('${_qtyFmt.format(ret)} / ${_qtyFmt.format(rl.maxReturnable)}'),
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                    ),
                  ),
                  _qtyBtn(Icons.add,
                      ret < rl.maxReturnable ? () => _adjustReturnQty(rl, 1) : null,
                      primary: true),
                ],
              ),
            ),
            SizedBox(
              width: 72,
              child: Text(tr(_moneyFmt.format(unit)),
                  textAlign: TextAlign.right, style: const TextStyle(fontSize: 12)),
            ),
            SizedBox(
              width: 80,
              child: Text(tr(_moneyFmt.format(lineTotal)),
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebar(PosSaleOrder o) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr(o.sellerLabel ?? '—'),
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          if ((o.saleDate ?? o.createdAt) != null)
            Text(tr(_dateFmt.format((o.saleDate ?? o.createdAt)!.toLocal())),
                style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
          const SizedBox(height: 8),
          Text(tr('Khách: ${o.customerName ?? 'Khách lẻ'}'), style: const TextStyle(fontSize: 13)),
          const Divider(height: 24),
          _sumRow('Tổng HĐ', _moneyFmt.format(o.payableTotal)),
          if (o.returnedAmount > 0)
            _sumRow('Đã trả trước', _moneyFmt.format(o.returnedAmount)),
          // Dòng hàng hiện thành tiền dòng (50.000) — phần chiết khấu đơn / voucher chia theo tỷ lệ ghi rõ số tiền,
          // trước đây chỉ một câu chung nên «Cần trả khách» 48.077 không giải thích được.
          if (_returnBreakdown.allocated >= 0.5) ...[
            _sumRow('Tiền hàng trả', _moneyFmt.format(_returnBreakdown.gross)),
            _sumRow('Trừ chiết khấu đơn phân bổ', '-${_moneyFmt.format(_returnBreakdown.allocated)}'),
          ],
          _sumRow('Tiền trả lần này', _moneyFmt.format(_returnTotal)),
          // «Cần trả khách» đã có ở thanh dưới — không lặp lại ở đây.
        ],
      ),
    );
  }

  Widget _sumRow(String label, String value, {bool bold = false, bool blue = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(tr(label),
                style: TextStyle(fontSize: 13, fontWeight: bold ? FontWeight.w600 : null)),
          ),
          Text(
            tr(value),
            style: TextStyle(
              fontSize: bold ? 16 : 13,
              fontWeight: bold ? FontWeight.bold : FontWeight.w500,
              color: blue ? _kiotBlue : null,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar(bool canReturn) {
    return Material(
      color: Colors.white,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr('Cần trả khách'),
                        style: TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
                    Text(
                      tr('${_moneyFmt.format(_returnTotal)} đ'),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        color: _kiotBlue,
                      ),
                    ),
                    // Máy mobile không có cột tổng bên phải → giải thích ngay dưới số cần trả.
                    if (_returnBreakdown.allocated >= 0.5)
                      Text(
                        '${tr('Tiền hàng')} ${_moneyFmt.format(_returnBreakdown.gross)} · '
                        '${tr('Trừ chiết khấu đơn phân bổ')}: -${_moneyFmt.format(_returnBreakdown.allocated)}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),
                      ),
                  ],
                ),
              ),
              FilledButton(
                onPressed: !canReturn || _submitting || _lines.isEmpty ? null : _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: _kiotBlue,
                  minimumSize: Size(_mobile ? 140 : 180, 48),
                ),
                child: _submitting
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text(tr('Trả hàng'),
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tiền hàng của các dòng trả (theo thành tiền dòng — đã trừ giảm giá dòng), phần giảm giá đơn / voucher / đổi
/// điểm chia vào theo tỷ lệ (như máy chủ, PosSaleReturnLedger.RefundFactor) và số cần trả khách.
/// Dòng hàng hiện 50.000 mà «Cần trả khách» 48.077 → màn hình phải hiện «Trừ chiết khấu đơn phân bổ −1.923».
({double gross, double allocated, double refund}) posReturnRefundBreakdown(
  PosSaleOrder order,
  Iterable<(PosSaleOrderLine, double)> picks,
) {
  double unit(PosSaleOrderLine l) {
    if (l.qty <= 0) return l.unitPrice;
    if (l.lineTotal > 0) return l.lineTotal / l.qty;
    return l.unitPrice;
  }

  final sumLines = order.lines.fold<double>(0, (s, l) => s + l.lineTotal);
  final factor = sumLines <= 0
      ? 1.0
      : ((sumLines - order.discount - order.voucherDiscount - order.pointsDiscount) / sumLines)
          .clamp(0.0, 1.0)
          .toDouble();
  var raw = 0.0;
  for (final (line, qty) in picks) {
    if (qty > 0) raw += qty * unit(line);
  }
  final gross = raw.roundToDouble();
  final refund = (raw * factor).roundToDouble();
  return (gross: gross, allocated: gross - refund, refund: refund);
}

class _ReturnLine {
  _ReturnLine({required this.line, required this.qtyCtrl});

  final PosSaleOrderLine line;
  final TextEditingController qtyCtrl;

  double get maxReturnable =>
      (line.qty - line.returnedQty).clamp(0, line.qty);

  /// Seri còn bảo hành (bỏ các seri đã trả / hủy — nhãn dạng «SN (IMEI: x) [Returned]»).
  List<String> get activeSerials => [
        for (final s in line.serialNumbers)
          if (!s.contains(' [') && !s.startsWith('AUTO-'))
            (s.contains(' (IMEI:') ? s.substring(0, s.indexOf(' (IMEI:')) : s).trim(),
      ];
}

class _ReturnHistory {
  _ReturnHistory({
    required this.returnNo,
    required this.refundAmount,
    this.createdAt,
    this.isVoided = false,
  });

  final String returnNo;
  final double refundAmount;
  final DateTime? createdAt;
  final bool isVoided;

  factory _ReturnHistory.fromJson(Map<String, dynamic> json) {
    double n(dynamic v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return _ReturnHistory(
      returnNo: (json['returnNo'] ?? json['ReturnNo'] ?? '').toString(),
      refundAmount: n(json['refundAmount'] ?? json['RefundAmount']),
      createdAt: json['createdAt'] != null
          ? parseApiUtcDateTime(json['createdAt'].toString())
          : null,
      isVoided: json['isVoided'] == true || json['IsVoided'] == true,
    );
  }
}
