import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pos_product.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../notification_overlay.dart';
import 'pos_mobile_widgets.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Bảng thẻ kho kiểu KiotViet: chứng từ, thời gian, loại GD, số lượng, tồn cuối.
class PosStockCardTable extends StatelessWidget {
  const PosStockCardTable({
    super.key,
    required this.items,
    required this.moneyFmt,
    required this.dateFmt,
    this.onDocumentTap,
    this.onExport,
    this.qtyAfterLabel,
    this.useBranchQty = false,
    this.leading,
    this.footnote,
  });

  final List<PosStockTransaction> items;
  final NumberFormat moneyFmt;
  final DateFormat dateFmt;
  final void Function(PosStockTransaction tx)? onDocumentTap;
  final VoidCallback? onExport;

  /// Tên cột tồn sau giao dịch (đã dịch). Null = «Tồn cuối».
  final String? qtyAfterLabel;

  /// Cột tồn lấy tồn chi nhánh ([PosStockTransaction.branchQtyAfter]) thay vì tồn toàn cửa hàng.
  final bool useBranchQty;

  /// Ô bên trái thanh công cụ (vd bộ chọn chi nhánh).
  final Widget? leading;

  /// Dòng ghi chú dưới thanh công cụ.
  final String? footnote;

  double _after(PosStockTransaction t) =>
      useBranchQty ? (t.branchQtyAfter ?? t.qtyAfter) : t.qtyAfter;

  bool get _hasToolbar => onExport != null || leading != null || footnote != null;

  Widget _toolbar(EdgeInsets padding) {
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (leading != null) Flexible(child: leading!),
              const Spacer(),
              if (onExport != null)
                TextButton.icon(
                  onPressed: onExport,
                  icon: const Icon(Icons.download, size: 18),
                  label: Text(tr('Xuất file')),
                ),
            ],
          ),
          if (footnote != null)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Text(footnote!,
                  style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
            ),
        ],
      ),
    );
  }

  static String txTypeLabel(String raw, {String? referenceNo, String? note}) {
    // Tồn đầu kỳ khi tạo hàng / nhập Excel (mã TDK).
    if (referenceNo != null && referenceNo.startsWith('TDK')) {
      return 'Tồn đầu kỳ';
    }
    // Dòng do «Đối soát kho» ghi (mã CL): chốt chênh lệch thẻ kho / ghi chú tính lại tồn hàng cha — không đổi tồn.
    if (referenceNo != null && referenceNo.startsWith('CL') && (raw == 'Adjust' || raw == 'Adjustment')) {
      return note != null && note.startsWith('Tính lại tồn hàng cha')
          ? 'Tính lại tồn hàng cha'
          : 'Chốt chênh lệch thẻ kho';
    }
    if (referenceNo != null && referenceNo.startsWith('CP')) {
      return 'Cập nhật giá vốn';
    }
    if (referenceNo != null && referenceNo.startsWith('KK')) {
      return 'Kiểm kê kho';
    }
    if (referenceNo != null && referenceNo.startsWith('TH')) {
      return 'Trả hàng';
    }
    if (note != null && note.contains('Cập nhật giá vốn')) {
      return 'Cập nhật giá vốn';
    }
    switch (raw) {
      case 'StockIn':
        return 'Nhập kho';
      case 'StockOut':
        return 'Xuất kho';
      case 'Adjust':
      case 'Adjustment':
        return 'Điều chỉnh tồn';
      case 'Sale':
        return 'Bán hàng';
      case 'Purchase':
        return 'Mua hàng';
      case 'Return':
        return 'Trả hàng';
      case 'PurchaseReturn':
        return 'Trả NCC';
      case 'TransferOut':
        return 'Chuyển kho đi';
      case 'TransferIn':
        return 'Chuyển kho đến';
      default:
        return raw;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      final empty = Center(
        child: Text(tr('Chưa có biến động tồn kho'),
          style: TextStyle(fontSize: 13, color: PosTheme.textSecondary),
        ),
      );
      if (leading == null && footnote == null) return empty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _toolbar(const EdgeInsets.fromLTRB(12, 8, 12, 0)),
          Expanded(child: empty),
        ],
      );
    }

    if (posUseMobileList(context)) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        children: [
          if (_hasToolbar) _toolbar(EdgeInsets.zero),
          ...items.map((t) => _mobileCard(t)),
        ],
      );
    }

    const headerStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: PosTheme.textSecondary,
    );

    // Cuộn ngang không giới hạn bề rộng mà cột «Loại giao dịch» lại Expanded → vỡ bố cục
    // («forces an infinite width»). Đặt bề rộng cố định = khung (tối thiểu 640).
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SizedBox(
        width: box.maxWidth.isFinite && box.maxWidth > 640 ? box.maxWidth : 640,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_hasToolbar) _toolbar(const EdgeInsets.fromLTRB(12, 8, 12, 0)),
            Container(
              color: SboxColors.slate50,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  SizedBox(width: 100, child: Text(tr('Chứng từ'), style: headerStyle)),
                  SizedBox(width: 120, child: Text(tr('Thời gian'), style: headerStyle)),
                  Expanded(flex: 2, child: Text(tr('Loại giao dịch'), style: headerStyle)),
                  SizedBox(width: 72, child: Text(tr('Số lượng'), style: headerStyle, textAlign: TextAlign.right)),
                  SizedBox(
                      width: 96,
                      child: Text(qtyAfterLabel ?? tr('Tồn cuối'), style: headerStyle, textAlign: TextAlign.right)),
                  // Cột «Tồn cuối» căn phải sát cột «Đối tác» căn trái → chữ dính nhau («6Khách lẻ»).
                  const SizedBox(width: 16),
                  SizedBox(width: 100, child: Text(tr('Đối tác'), style: headerStyle)),
                ],
              ),
            ),
            ...items.map(_row),
          ],
        ),
      ),
      ),
    );
  }

  Widget _mobileCard(PosStockTransaction t) {
    final sign = t.qtyChange > 0 ? '+' : '';
    final qtyColor = t.qtyChange < 0
        ? SboxColors.danger
        : (t.qtyChange > 0 ? SboxColors.successText : PosTheme.textPrimary);
    final doc = t.referenceNo?.trim();
    final when = t.createdAt != null ? dateFmt.format(t.createdAt!) : '—';
  final typeLabel = txTypeLabel(t.transactionType,
        referenceNo: t.referenceNo, note: t.note);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: PosTheme.mobileCardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: doc != null && doc.isNotEmpty
                    ? InkWell(
                        onTap: onDocumentTap == null
                            ? null
                            : () => onDocumentTap!(t),
                        child: Text(tr(doc),
                            style: const TextStyle(
                                color: PosTheme.kiotBlue,
                                fontWeight: FontWeight.w600,
                                fontSize: 14)),
                      )
                    : Text(tr('—'),
                        style: TextStyle(
                            fontSize: 13, color: SboxColors.slate500)),
              ),
              Text(tr(when),
                  style: const TextStyle(
                      fontSize: 11, color: PosTheme.textSecondary)),
            ],
          ),
          const SizedBox(height: 6),
          Text(tr(typeLabel), style: const TextStyle(fontSize: 13)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(tr('SL: $sign${moneyFmt.format(t.qtyChange)}'),
                    style: TextStyle(
                        fontSize: 13,
                        color: qtyColor,
                        fontWeight: FontWeight.w600)),
              ),
              Text(
                  qtyAfterLabel == null
                      ? tr('Tồn: ${moneyFmt.format(t.qtyAfter)}')
                      : '$qtyAfterLabel: ${moneyFmt.format(_after(t))}',
                  style: const TextStyle(fontSize: 13)),
            ],
          ),
          if (t.partnerName?.trim().isNotEmpty == true) ...[
            const SizedBox(height: 4),
            Text(trName(t.partnerName!),
                style: TextStyle(fontSize: 12, color: SboxColors.slate700)),
          ],
        ],
      ),
    );
  }

  Widget _row(PosStockTransaction t) {
    final sign = t.qtyChange > 0 ? '+' : '';
    final qtyColor = t.qtyChange < 0
        ? SboxColors.danger
        : (t.qtyChange > 0 ? SboxColors.successText : PosTheme.textPrimary);
    final doc = t.referenceNo?.trim();
    final when = t.createdAt != null
        ? dateFmt.format(t.createdAt!)
        : '—';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: SboxColors.slate200)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: doc != null && doc.isNotEmpty
                ? InkWell(
                    onTap: onDocumentTap == null ? null : () => onDocumentTap!(t),
                    child: Text(
                      tr(doc),
                      style: const TextStyle(
                        fontSize: 12,
                        color: PosTheme.kiotBlue,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  )
                : Text(
                    tr('—'),
                    style: TextStyle(fontSize: 12, color: SboxColors.slate500),
                  ),
          ),
          SizedBox(
            width: 120,
            child: Text(tr(when), style: const TextStyle(fontSize: 12)),
          ),
          Expanded(
            flex: 2,
            child: Text(
              tr(txTypeLabel(t.transactionType,
                  referenceNo: t.referenceNo, note: t.note)),
              style: const TextStyle(fontSize: 12),
            ),
          ),
          SizedBox(
            width: 72,
            child: Text(
              tr('$sign${moneyFmt.format(t.qtyChange)}'),
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 12, color: qtyColor, fontWeight: FontWeight.w500),
            ),
          ),
          SizedBox(
            width: 96,
            child: Text(
              tr(moneyFmt.format(_after(t))),
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          const SizedBox(width: 16),
          SizedBox(
            width: 100,
            child: Text(
              trName(t.partnerName?.trim().isNotEmpty == true ? t.partnerName! : '—'),
              style: TextStyle(fontSize: 11, color: SboxColors.slate700),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

/// Thẻ kho tự tải của một hàng (hoặc biến thể): cửa hàng có chi nhánh thì có bộ chọn chi nhánh riêng cho thẻ kho
/// (mặc định = chi nhánh đang xem), cột tồn ghi rõ là tồn chi nhánh hay tồn toàn cửa hàng.
class PosStockCardView extends StatefulWidget {
  const PosStockCardView({
    super.key,
    required this.productId,
    this.variantId,
    required this.moneyFmt,
    required this.dateFmt,
    this.pageSize = 50,
    this.onDocumentTap,
    this.exportFileName,
  });

  final String productId;
  final String? variantId;
  final NumberFormat moneyFmt;
  final DateFormat dateFmt;
  final int pageSize;
  final void Function(PosStockTransaction tx)? onDocumentTap;

  /// Tên file Excel khi bấm «Xuất file»; null = không cho xuất.
  final String? exportFileName;

  @override
  State<PosStockCardView> createState() => _PosStockCardViewState();
}

class _PosStockCardViewState extends State<PosStockCardView> {
  final _api = ApiService();
  bool _loading = true;
  bool _exporting = false;
  List<PosStockTransaction> _items = const [];

  /// Chi nhánh lọc: [BranchSession.allId] hoặc mã chi nhánh; null = cửa hàng chưa dùng chi nhánh.
  String? _branch;
  String? _qtyLabel;
  bool _useBranchQty = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    final s = BranchSession.instance;
    if (s.usesBranches) {
      _branch = s.isAll ? BranchSession.allId : (s.currentId ?? BranchSession.allId);
    }
    _load();
  }

  @override
  void didUpdateWidget(covariant PosStockCardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.productId != widget.productId || oldWidget.variantId != widget.variantId) _load();
  }

  String? get _branchParam =>
      _branch == null ? null : (_branch == BranchSession.allId ? 'all' : _branch);

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await _api.getPosStockTransactions(
      productId: widget.productId,
      variantId: widget.variantId,
      pageSize: widget.pageSize,
      branchId: _branchParam,
    );
    if (!mounted) return;
    final d = res['isSuccess'] == true && res['data'] is Map ? res['data'] as Map : const {};
    final usesBranches = d['usesBranches'] == true;
    final branchScope = d['qtyAfterScope'] == 'branch';
    setState(() {
      _loading = false;
      _items = [
        for (final e in (d['items'] as List? ?? const []))
          if (e is Map) PosStockTransaction.fromJson(Map<String, dynamic>.from(e)),
      ];
      _useBranchQty = branchScope;
      _qtyLabel = !usesBranches
          ? null
          : branchScope
              ? tr('Tồn chi nhánh')
              : tr('Tồn toàn CH');
      _note = d['branchBalanceUnavailable'] == true
          ? tr('Thẻ kho chi nhánh này còn thiếu dữ liệu cũ nên cột tồn là tồn toàn cửa hàng. Chạy «Đối soát kho» → «Chốt chênh lệch thẻ kho» để xem tồn theo chi nhánh.')
          : (usesBranches && !branchScope && _items.isNotEmpty
              ? tr('Cột tồn là tồn toàn cửa hàng sau mỗi giao dịch.')
              : null);
    });
  }

  Future<void> _export() async {
    final name = widget.exportFileName;
    if (name == null) return;
    setState(() => _exporting = true);
    try {
      final res = await _api.exportPosStockTransactionsExcel(
        productId: widget.productId,
        variantId: widget.variantId,
        branchId: _branchParam,
      );
      if (res['isSuccess'] == true) {
        final bytes = Uint8List.fromList(List<int>.from(res['data']));
        await file_saver.saveFileBytes(
          bytes,
          name,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        NotificationOverlayManager()
            .showSuccess(title: 'Xuất file', message: tr('Đã xuất thẻ kho'));
      } else {
        // Trước đây xuất lỗi thì im lặng, bấm nút không thấy gì xảy ra.
        NotificationOverlayManager()
            .showError(title: 'Không xuất được thẻ kho', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget? _picker() {
    final s = BranchSession.instance;
    if (!s.showSwitcher || _branch == null) return null;
    final label = s.nameOf(_branch);
    return PopupMenuButton<String>(
      tooltip: tr('Lọc thẻ kho theo chi nhánh'),
      position: PopupMenuPosition.under,
      onSelected: (id) {
        if (id == _branch) return;
        setState(() => _branch = id);
        _load();
      },
      itemBuilder: (_) => [
        PopupMenuItem<String>(
          value: BranchSession.allId,
          child: Text(tr('Tất cả chi nhánh'),
              style: TextStyle(
                  fontWeight: _branch == BranchSession.allId ? FontWeight.w700 : FontWeight.w500)),
        ),
        const PopupMenuDivider(height: 8),
        for (final b in s.branches)
          PopupMenuItem<String>(
            value: b.id,
            child: Text(b.isHeadquarter ? '${trLabel(b.name)} · ${tr('Trụ sở')}' : trLabel(b.name),
                style: TextStyle(fontWeight: _branch == b.id ? FontWeight.w700 : FontWeight.w500)),
          ),
      ],
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: SboxColors.brand50,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: SboxColors.brand200),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(_branch == BranchSession.allId ? Icons.account_tree_rounded : Icons.storefront_rounded,
              size: 16, color: SboxColors.brand700),
          const SizedBox(width: 6),
          Flexible(
            child: Text(tr(label),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: SboxColors.brand700)),
          ),
          const Icon(Icons.expand_more_rounded, size: 16, color: SboxColors.brand700),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator(color: PosTheme.kiotBlue));
    }
    return PosStockCardTable(
      items: _items,
      moneyFmt: widget.moneyFmt,
      dateFmt: widget.dateFmt,
      onDocumentTap: widget.onDocumentTap,
      onExport: widget.exportFileName == null || _exporting ? null : _export,
      qtyAfterLabel: _qtyLabel,
      useBranchQty: _useBranchQty,
      leading: _picker(),
      footnote: _note,
    );
  }
}
