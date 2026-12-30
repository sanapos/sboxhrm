import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/pos_purchase.dart';
import '../../models/pos_stock_count.dart';
import '../../models/pos_stock_issue_doc.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/number_formatter.dart';
import '../../utils/pos_doc_status.dart';
import '../../utils/pos_mutation_result.dart';
import '../../utils/pos_wh_doc_print.dart';
import '../../widgets/loading_widget.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_supplier_debt_pay_dialog.dart';
import '../../widgets/warehouse/wh_doc_type.dart';
import '../../widgets/warehouse/wh_mobile_components.dart';
import '../../widgets/warehouse/wh_mobile_doc_service.dart';
import '../../widgets/warehouse/wh_mobile_theme.dart';
import '../../utils/screen_refresh_notifier.dart';
import 'wh_mobile_editor_router.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Chi tiết phiếu kho — xem nhanh, sửa hoặc hoàn thành.
class WhMobileDocDetailScreen extends StatefulWidget {
  const WhMobileDocDetailScreen({
    super.key,
    required this.docType,
    required this.docId,
    this.onDone,
    this.onClose,
  });

  final WhDocType docType;
  final String docId;

  /// Nhúng ở cột phải màn chia đôi (C20 ngang): xong thao tác gọi [onDone] thay vì đóng trang,
  /// nút đóng gọi [onClose] thay vì quay lại.
  final VoidCallback? onDone;
  final VoidCallback? onClose;

  @override
  State<WhMobileDocDetailScreen> createState() => _WhMobileDocDetailScreenState();
}

class _WhMobileDocDetailScreenState extends State<WhMobileDocDetailScreen> {
  final _api = ApiService();
  final _svc = WhMobileDocService();
  bool _loading = true;
  bool _acting = false;

  String _docNo = '';
  String _status = '';
  String? _subtitle;
  String? _note;
  String? _meta;
  /// (nhãn, số tiền, tô đỏ) — đã trả / còn nợ NCC.
  List<(String, double, bool)> _money = const [];
  double _amount = 0;
  int _lineCount = 0;
  List<Map<String, dynamic>> _lines = [];
  /// Phiếu kiểm kho vừa nạp — dùng cho hộp xác nhận «Cân bằng kho».
  PosStockCount? _count;

  /// Phiếu vừa nạp (đủ dòng) — dùng cho nút In.
  Object? _doc;

  Future<void> _print() async {
    final d = _doc;
    switch (d) {
      case PosPurchaseReceipt r:
        await printPurchaseReceiptDoc(context, r);
      case PosPurchaseReturn r:
        await printPurchaseReturnDoc(context, r);
      case PosStockCount c:
        await printStockCountDoc(context, c);
      case PosStockIssueDoc doc:
        await printStockIssueDoc(context, doc, widget.docType.stockIssueConfig!);
    }
  }

  /// Xong thao tác (hoàn thành, xóa, sao chép…): đóng trang, hoặc báo màn chia đôi tải lại.
  void _finish() {
    final done = widget.onDone;
    if (done != null) {
      done();
    } else {
      Navigator.pop(context, true);
    }
  }

  bool get _isDraft =>
      _status == widget.docType.draftStatus || _status == 'Draft';

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Phiếu nhập đã hoàn thành còn nợ nhà cung cấp → nút «Thanh toán NCC» (cùng hộp trả nợ với màn máy tính).
  PosPurchaseReceipt? _payable;

  Future<void> _paySupplier() async {
    final r = _payable;
    if (r == null) return;
    final ok = await showPosSupplierDebtPayDialog(context, receipt: r);
    if (ok == true && mounted) await _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      switch (widget.docType) {
        case WhDocType.purchaseReceipt:
          final res = await _api.getPosPurchaseReceipt(widget.docId);
          if (res['isSuccess'] == true) {
            final r = PosPurchaseReceipt.fromJson(res['data'] as Map<String, dynamic>);
            _doc = r;
            final due = r.balanceDue != 0 ? r.balanceDue : r.grandTotal - r.paidAmount;
            _payable = r.status == 'Completed' && due > 0 ? r : null;
            _money = r.status == 'Cancelled'
                ? const []
                : [('Đã trả NCC', r.paidAmount, false), ('Còn nợ NCC', due, due > 0)];
            _apply(r.receiptNo, r.status, r.supplierName, r.note,
                '${r.lines.length} dòng · ${_svc.formatDate(r.importDate ?? r.createdAt)}',
                r.grandTotal, r.lines.length,
                r.lines.map((l) => {
                      'name': l.productName,
                      'qty': l.qty,
                      'unit': l.unitName ?? '',
                      'total': l.lineTotal,
                    }).toList());
          }
        case WhDocType.purchaseReturn:
          final res = await _api.getPosPurchaseReturn(widget.docId);
          if (res['isSuccess'] == true) {
            final r = PosPurchaseReturn.fromJson(res['data'] as Map<String, dynamic>);
            _doc = r;
            final owed = r.supplierRefundAmount - r.refundReceived;
            _money = r.status == 'Cancelled'
                ? const []
                : [('NCC đã hoàn', r.refundReceived, false), ('NCC còn phải hoàn', owed, owed > 0)];
            _apply(r.returnNo, r.status, r.supplierName, r.note,
                '${r.lines.length} dòng · ${_svc.formatDate(r.returnDate)}',
                r.totalAmount, r.lines.length,
                r.lines.map((l) => {
                      'name': l.productName,
                      'qty': l.qty,
                      'unit': l.unitName ?? '',
                      'total': l.lineTotal,
                    }).toList());
          }
        case WhDocType.stockCount:
          final res = await _api.getPosStockCount(widget.docId);
          if (res['isSuccess'] == true) {
            final c = PosStockCount.fromJson(res['data'] as Map<String, dynamic>);
            _count = c;
            _doc = c;
            _apply(c.countNo, c.status, c.name, c.note,
                '${c.checkedCount}/${c.lineCount} đã kiểm · ${_svc.formatDate(c.createdAt)}',
                // Giữ dấu như danh sách phiếu và từng dòng (trước đây đầu phiếu «134.483 đ», dòng «-134.483 đ»).
                c.totalDiffValue, c.lineCount,
                c.lines.map((l) => {
                      'name': l.productName,
                      'qty': l.countedQty,
                      'qtyPrefix': 'Thực tế',
                      'unit': l.unitName ?? '',
                      'total': l.diffValue,
                      'extra': 'Tồn HT: ${formatViQty(l.systemQty)}'
                          '${l.countedQty == null || l.diffQty == 0 ? '' : ' · Lệch ${l.diffQty > 0 ? '+' : ''}${formatViQty(l.diffQty)}'}',
                    }).toList());
          }
        case WhDocType.damageIssue:
        case WhDocType.internalUseIssue:
          final kind = widget.docType.stockIssueConfig!.kind;
          final res = await _api.getPosStockIssueDoc(kind, widget.docId);
          if (res['isSuccess'] == true) {
            final d = PosStockIssueDoc.fromJson(res['data'] as Map<String, dynamic>);
            _doc = d;
            _apply(d.issueNo, d.status, d.recipientName ?? d.categoryName, d.note,
                '${d.lines.length} dòng · ${_svc.formatDate(d.createdAt)}',
                d.totalValue, d.lines.length,
                d.lines.map((l) => {
                      'name': l.productName,
                      'qty': l.qty,
                      'unit': l.unitName ?? '',
                      'total': l.lineTotal,
                    }).toList());
          }
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _apply(
    String no,
    String status,
    String? subtitle,
    String? note,
    String meta,
    double amount,
    int lineCount,
    List<Map<String, dynamic>> lines,
  ) {
    _docNo = no;
    _status = normalizePosDocStatus(status, fallback: widget.docType.draftStatus);
    _subtitle = subtitle;
    _note = note;
    _meta = meta;
    _amount = amount;
    _lineCount = lineCount;
    _lines = lines;
  }

  Future<void> _edit() async {
    final ok = await WhMobileEditorRouter.openEdit(
      context,
      widget.docType,
      widget.docId,
    );
    if (!mounted) return;
    // Lưu nháp rồi back cũng phải hiện số liệu mới.
    await _load();
    if (ok == true && mounted) _finish();
  }

  /// Kiểm kho: chặn khi còn dòng chưa kiểm, liệt kê dòng lệch để xác nhận trước khi
  /// ghi đè tồn (giống màn sửa phiếu).
  Future<bool> _confirmStockCountBalance() async {
    final c = _count;
    if (c == null) return true;
    final unchecked = c.lines.where((l) => l.countedQty == null).length;
    if (unchecked > 0) {
      NotificationOverlayManager().showWarning(
        title: 'Còn $unchecked dòng chưa kiểm',
        message: tr('Bấm «Chỉnh sửa» để nhập SL thực tế hoặc chọn «Khớp tồn» trước khi cân bằng.'),
      );
      return false;
    }
    final diffs = c.lines.where((l) => l.hasDiff).toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xác nhận cân bằng kho')),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(diffs.isEmpty
                  ? tr('Tất cả ${c.lines.length} dòng khớp tồn hệ thống — tồn kho không đổi.')
                  : tr('Tồn kho sẽ được cập nhật theo SL thực tế cho ${diffs.length} dòng lệch:')),
              for (final l in diffs.take(8))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '• ${l.productName}: ${formatViQty(l.systemQty)} → ${formatViQty(l.countedQty!)}'
                    ' (${l.diffQty > 0 ? '+' : ''}${formatViQty(l.diffQty)})',
                    style: TextStyle(
                      fontSize: 13,
                      color: l.diffQty.abs() >= 5 && l.diffQty.abs() > l.systemQty.abs() * 0.5
                          ? WhMobileTheme.danger
                          : null,
                    ),
                  ),
                ),
              if (diffs.length > 8)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(tr('… và ${diffs.length - 8} dòng khác')),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Cân bằng kho'))),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _complete() async {
    if (widget.docType == WhDocType.stockCount && !await _confirmStockCountBalance()) return;
    if (!mounted) return;
    setState(() => _acting = true);
    Map<String, dynamic> res;
    switch (widget.docType) {
      case WhDocType.purchaseReceipt:
        res = await _api.completePosPurchaseReceipt(widget.docId);
      case WhDocType.purchaseReturn:
        res = await _api.completePosPurchaseReturn(widget.docId);
      case WhDocType.stockCount:
        res = await _api.completePosStockCount(widget.docId);
      case WhDocType.damageIssue:
      case WhDocType.internalUseIssue:
        res = await _api.completePosStockIssueDoc(
            widget.docType.stockIssueConfig!.kind, widget.docId);
    }
    if (!mounted) return;
    setState(() => _acting = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Completed',
      statusFallback: widget.docType.draftStatus,
      completedLabel: widget.docType.completeLabel,
    );
    if (result.ok) {
      NotificationOverlayManager().showSuccess(
        title: widget.docType.completeLabel,
        message: result.successMessage(_docNo, completedLabel: widget.docType.completeLabel),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (mounted) _finish();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hoàn thành được phiếu',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Map<String, dynamic> _unwrap(Map<String, dynamic> r) => Map<String, dynamic>.from(r);

  Future<Map<String, dynamic>> _cancelApi() {
    switch (widget.docType) {
      case WhDocType.purchaseReceipt:
        return _api.cancelPosPurchaseReceipt(widget.docId);
      case WhDocType.purchaseReturn:
        return _api.cancelPosPurchaseReturn(widget.docId);
      case WhDocType.stockCount:
        return _api.cancelPosStockCount(widget.docId);
      case WhDocType.damageIssue:
      case WhDocType.internalUseIssue:
        return _api.cancelPosStockIssueDoc(widget.docType.stockIssueConfig!.kind, widget.docId);
    }
  }

  Future<Map<String, dynamic>> _copyApi() {
    switch (widget.docType) {
      case WhDocType.purchaseReceipt:
        return _api.copyPosPurchaseReceipt(widget.docId);
      case WhDocType.purchaseReturn:
        return _api.copyPosPurchaseReturn(widget.docId);
      case WhDocType.stockCount:
        return _api.copyPosStockCount(widget.docId);
      case WhDocType.damageIssue:
      case WhDocType.internalUseIssue:
        return _api.copyPosStockIssueDoc(widget.docType.stockIssueConfig!.kind, widget.docId);
    }
  }

  /// Hủy phiếu đã hoàn thành (hoàn kho). [thenEdit]: sau đó mở bản sao dạng phiếu tạm để sửa lại.
  Future<void> _cancelDoc({bool thenEdit = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(thenEdit ? 'Hủy và sửa lại phiếu' : 'Hủy phiếu')),
        content: Text(tr(thenEdit
            ? 'Phiếu $_docNo sẽ bị hủy (hoàn lại tồn kho) rồi tạo phiếu tạm mới giống hệt để bạn chỉnh sửa.'
            : 'Hủy phiếu $_docNo và hoàn lại tồn kho?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: thenEdit ? null : WhMobileTheme.danger),
            child: Text(tr(thenEdit ? 'Hủy và sửa lại' : 'Hủy phiếu')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _acting = true);
    final res = _unwrap(await _cancelApi());
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      setState(() => _acting = false);
      NotificationOverlayManager()
          .showError(title: 'Không hủy được', message: res['message']?.toString() ?? 'Thử lại sau');
      return;
    }
    ScreenRefreshNotifier.refreshPosAfterStockChange();
    if (thenEdit) {
      await _copyDoc(keepActing: true);
      return;
    }
    setState(() => _acting = false);
    NotificationOverlayManager().showSuccess(title: 'Đã hủy', message: _docNo);
    await _load();
  }

  Future<void> _copyDoc({bool keepActing = false}) async {
    if (!keepActing) setState(() => _acting = true);
    final res = _unwrap(await _copyApi());
    if (!mounted) return;
    setState(() => _acting = false);
    final data = res['data'];
    final newId = data is Map ? (data['id'] ?? data['Id'])?.toString() : null;
    if (res['isSuccess'] != true || newId == null) {
      NotificationOverlayManager()
          .showError(title: 'Không sao chép được', message: res['message']?.toString() ?? 'Thử lại sau');
      return;
    }
    await WhMobileEditorRouter.openEdit(context, widget.docType, newId);
    if (mounted) _finish();
  }

  /// Phiếu đã hoàn thành / đã hủy: không còn nút Chỉnh sửa → các thao tác còn lại ở thanh dưới.
  Widget _closedActions() {
    final cancelled = _status == 'Cancelled';
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 4,
      runSpacing: 0,
      children: [
        TextButton.icon(
          onPressed: _acting ? null : _copyDoc,
          icon: const Icon(Icons.copy_rounded),
          label: Text(tr('Sao chép')),
        ),
        if (!cancelled && _payable != null)
          TextButton.icon(
            onPressed: _acting ? null : _paySupplier,
            icon: const Icon(Icons.payments_outlined),
            label: Text(tr('Thanh toán NCC')),
          ),
        if (!cancelled)
          TextButton.icon(
            onPressed: _acting ? null : () => _cancelDoc(thenEdit: true),
            icon: const Icon(Icons.history_edu_outlined),
            label: Text(tr('Hủy và sửa lại')),
          ),
        if (!cancelled)
          TextButton.icon(
            onPressed: _acting ? null : _cancelDoc,
            icon: Icon(Icons.cancel_outlined, color: WhMobileTheme.danger),
            label: Text(tr('Hủy phiếu'), style: TextStyle(color: WhMobileTheme.danger)),
          ),
        if (cancelled)
          TextButton.icon(
            onPressed: _acting ? null : _delete,
            icon: Icon(Icons.delete_outline_rounded, color: WhMobileTheme.danger),
            label: Text(tr('Xóa phiếu'), style: TextStyle(color: WhMobileTheme.danger)),
          ),
      ],
    );
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa phiếu')),
        content: Text(tr('Xóa hẳn phiếu $_docNo?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: WhMobileTheme.danger),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _acting = true);
    Map<String, dynamic> res;
    switch (widget.docType) {
      case WhDocType.purchaseReceipt:
        res = await _api.deletePosPurchaseReceipt(widget.docId);
      case WhDocType.purchaseReturn:
        res = await _api.deletePosPurchaseReturn(widget.docId);
      case WhDocType.stockCount:
        res = await _api.deletePosStockCount(widget.docId);
      case WhDocType.damageIssue:
      case WhDocType.internalUseIssue:
        res = await _api.deletePosStockIssueDoc(
            widget.docType.stockIssueConfig!.kind, widget.docId);
    }
    if (!mounted) return;
    setState(() => _acting = false);
    final result = PosDocMutationResult.parseDelete(Map<String, dynamic>.from(res));
    if (result.ok) {
      NotificationOverlayManager().showSuccess(title: 'Đã xóa', message: _docNo);
      if (mounted) _finish();
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được phiếu',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final canEdit = perm.canEdit(widget.docType.moduleCode) || perm.canEdit('PosProducts');

    return WhMobileScaffold(
      title: _docNo.isEmpty ? 'Chi tiết phiếu' : _docNo,
      subtitle: widget.docType.title,
      leading: widget.onClose == null
          ? null
          : IconButton(
              tooltip: tr('Đóng'),
              icon: const Icon(Icons.close_rounded),
              onPressed: widget.onClose,
            ),
      actions: [
        if (!_loading && _doc != null)
          IconButton(
            tooltip: tr('In phiếu'),
            icon: const Icon(Icons.print_outlined),
            onPressed: _print,
          ),
      ],
      bottomBar: _loading
          ? null
          : WhMobileBottomBar(
              readOnly: !_isDraft || !canEdit,
              loading: _acting,
              onSaveDraft: _isDraft && canEdit ? _edit : null,
              saveDraftLabel: 'Chỉnh sửa',
              onComplete: _isDraft && canEdit ? _complete : null,
              completeLabel: widget.docType.completeLabel,
              dangerAction: _isDraft && canEdit
                  ? TextButton.icon(
                      onPressed: _acting ? null : _delete,
                      icon: Icon(Icons.delete_outline_rounded, color: WhMobileTheme.danger),
                      label: Text(tr('Xóa phiếu'), style: TextStyle(color: WhMobileTheme.danger)),
                    )
                  : (canEdit ? _closedActions() : null),
            ),
      body: _loading
          ? const Center(child: LoadingWidget())
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                WhMobileTheme.padH,
                WhMobileTheme.gap,
                WhMobileTheme.padH,
                24,
              ),
              children: [
                WhGlassCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          WhStatusPill(
                            status: _status,
                            draftLabel: widget.docType.draftStatusLabel,
                          ),
                          const Spacer(),
                          Text(tr(_svc.formatMoney(_amount)), style: WhMobileTheme.money),
                        ],
                      ),
                      if (_subtitle != null) ...[
                        const SizedBox(height: 10),
                        Text(tr(_subtitle!), style: WhMobileTheme.titleMedium.copyWith(fontSize: 16)),
                      ],
                      if (_meta != null) ...[
                        const SizedBox(height: 6),
                        Text(tr(_meta!), style: WhMobileTheme.caption),
                      ],
                      for (final m in _money) ...[
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(child: Text(tr(m.$1), style: WhMobileTheme.caption)),
                          Text(_svc.formatMoney(m.$2),
                              style: WhMobileTheme.body.copyWith(
                                  fontWeight: FontWeight.w600,
                                  color: m.$3 ? const Color(0xFFB42318) : null)),
                        ]),
                      ],
                      if (_note != null && _note!.trim().isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(tr('Ghi chú'), style: WhMobileTheme.label),
                        const SizedBox(height: 4),
                        Text(tr(_note!), style: WhMobileTheme.body),
                      ],
                    ],
                  ),
                ),
                WhSectionHeader(title: 'Dòng hàng ($_lineCount)'),
                for (var i = 0; i < _lines.length; i++)
                  WhLineCard(
                    index: i + 1,
                    name: _lines[i]['name']?.toString() ?? '',
                    unit: _lines[i]['unit']?.toString(),
                    readOnly: true,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        // «Tồn HT · Lệch» xuống dòng dưới số lượng: chung một hàng thì chữ dính vào
                        // nhau và vào số tiền trên điện thoại hẹp.
                        Flexible(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _lines[i]['qty'] == null
                                    ? tr('Chưa kiểm')
                                    : tr('${_lines[i]['qtyPrefix'] ?? 'SL'}: ${_qtyLabel(_lines[i])}'),
                                style: WhMobileTheme.body.copyWith(fontWeight: FontWeight.w600),
                              ),
                              if (_lines[i]['extra'] != null)
                                Text(tr(_lines[i]['extra'].toString()), style: WhMobileTheme.caption),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          tr(_svc.formatMoney((_lines[i]['total'] as num?)?.toDouble() ?? 0)),
                          style: WhMobileTheme.money.copyWith(fontSize: 16),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  /// «10 Cái × 15.000 đ» — trước đây chỉ «SL: 10», không biết đơn vị lẫn đơn giá của dòng.
  /// Phiếu kiểm (có «Tồn HT») giữ số lượng + đơn vị: tiền dòng là giá trị chênh, không phải đơn giá × SL.
  String _qtyLabel(Map<String, dynamic> l) {
    final qty = l['qty'] as num;
    final unit = (l['unit'] ?? '').toString().trim();
    final base = '${formatViQty(qty)}${unit.isEmpty ? '' : ' $unit'}';
    final total = (l['total'] as num?)?.toDouble() ?? 0;
    if (l['extra'] != null || qty == 0 || total == 0) return base;
    return '$base × ${_svc.formatMoney(total / qty)}';
  }
}
