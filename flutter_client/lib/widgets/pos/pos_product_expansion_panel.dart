import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/permission_provider.dart';
import 'package:intl/intl.dart';

import '../../models/pos_product.dart';
import '../../services/api_service.dart';
import '../../utils/pos_qty_rules.dart';
import 'pos_product_image.dart';
import 'pos_stock_card_table.dart';
import 'pos_stock_document_sheet.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Chi tiết hàng hóa mở rộng inline — giao diện kiểu KiotViet.
class PosProductExpansionPanel extends StatefulWidget {
  const PosProductExpansionPanel({
    super.key,
    required this.product,
    required this.moneyFmt,
    required this.dateFmt,
    required this.canEdit,
    required this.canCreate,
    required this.canDelete,
    required this.onEdit,
    required this.onCopy,
    required this.onDelete,
    required this.onPrintLabel,
    required this.onChanged,
    this.focusVariant,
  });

  final PosProduct product;
  final PosProductVariant? focusVariant;
  final NumberFormat moneyFmt;
  final DateFormat dateFmt;
  final bool canEdit;
  final bool canCreate;
  final bool canDelete;
  final VoidCallback onEdit;
  final VoidCallback onCopy;
  final VoidCallback onDelete;
  final VoidCallback onPrintLabel;
  final VoidCallback onChanged;

  @override
  State<PosProductExpansionPanel> createState() =>
      _PosProductExpansionPanelState();
}

class _PosProductExpansionPanelState extends State<PosProductExpansionPanel> {
  final _api = ApiService();
  int _tabIndex = 0;
  bool _loading = true;
  late PosProduct _p;

  @override
  void initState() {
    super.initState();
    _p = widget.product;
    _load();
  }

  @override
  void didUpdateWidget(covariant PosProductExpansionPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.product.id != widget.product.id ||
        oldWidget.focusVariant?.id != widget.focusVariant?.id) {
      _p = widget.product;
      _tabIndex = 0;
      _load();
    } else if (!identical(oldWidget.product, widget.product)) {
      // Cùng hàng nhưng danh sách đã tải lại sau khi sửa → làm mới khung chi tiết
      // (trước đây bảng hiện giá mới mà khung chi tiết vẫn giá / mã vạch cũ).
      _p = widget.product;
      _load();
    }
  }

  /// Mặc định max 999.999.999 = không giới hạn → in gọn, khỏi xuống dòng.
  String _stockRangeText() {
    final min = _p.minStockQty;
    final max = _p.maxStockQty;
    if (max <= 0 || max >= 999999999) {
      return min > 0
          ? '${tr('Từ')} ${widget.moneyFmt.format(min)}'
          : 'Không giới hạn';
    }
    return '${widget.moneyFmt.format(min)} – ${widget.moneyFmt.format(max)}';
  }

  /// Thẻ kho tự tải mỗi lần mở tab (PosStockCardView) — kèm bộ chọn chi nhánh khi cửa hàng có chi nhánh.
  void _onTabTap(int i) => setState(() => _tabIndex = i);

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final res = await _api.getPosProduct(_p.id);
      if (mounted && res['isSuccess'] == true && res['data'] != null) {
        _p = PosProduct.fromJson(res['data'] as Map<String, dynamic>);
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static const _tabs = [
    'Thông tin',
    'Mô tả, ghi chú',
    'Thẻ kho',
    'Tồn kho',
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: PosTheme.border),
        borderRadius: BorderRadius.circular(6),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.white,
            child: Row(
              children: List.generate(_tabs.length, (i) {
                final active = _tabIndex == i;
                return InkWell(
                  onTap: () => _onTabTap(i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: active ? PosTheme.kiotBlue : Colors.transparent,
                          width: 2.5,
                        ),
                      ),
                    ),
                    child: Text(
                      tr(_tabs[i]),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: active ? FontWeight.w600 : FontWeight.normal,
                        color: active ? PosTheme.kiotBlue : PosTheme.textSecondary,
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 220, maxHeight: 340),
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: PosTheme.kiotBlue),
                  )
                : _buildTabContent(),
          ),
          _buildFooter(),
        ],
      ),
    );
  }

  Widget _buildTabContent() {
    return switch (_tabIndex) {
      0 => _buildInfoTab(),
      1 => _buildDescriptionTab(),
      2 => _buildStockCardTab(),
      _ => _buildInventoryTab(),
    };
  }

  Widget _buildInfoTab() {
    final tracksStock = _p.productType.tracksInventory;
    final isGoods = _p.productType == PosProductType.goods;
    final v = widget.focusVariant;
    final displayName = v?.name ?? _p.name;
    final displayCode = v?.skuCode ?? _p.productCode;
    final displayBarcode = v?.barcode ?? _p.barcode;
    final displayCost = v?.costPrice ?? _p.costPrice;
    final displayPrice = v?.basePrice ?? _p.basePrice;
    final displayStock = v?.onHandQty ?? _p.onHandQty;
    final weightStr = _p.weight != null && _p.weight! > 0
        ? '${_p.weight!.toStringAsFixed(_p.weight! % 1 == 0 ? 0 : 2)} ${_p.weightUnit}'
        : 'Chưa có';

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: PosProductImage(
              productId: _p.id,
              imageUrl: _p.imageUrl,
              idFallback: false,
              size: 100,
              borderRadius: 6,
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(displayName),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: PosTheme.textPrimary,
                  ),
                ),
                if (_p.categoryPath != null && _p.categoryPath!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(tr('Nhóm hàng: ${_p.categoryPath}'),
                    style: const TextStyle(
                      fontSize: 12,
                      color: PosTheme.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    _badge(_goodsTypeLabel(_p.productType)),
                    if (_p.isDirectSale) _badge('Bán trực tiếp'),
                    if (!_p.isActive)
                      _badge('Ngừng kinh doanh', color: Colors.orange.shade800),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 32,
                  runSpacing: 8,
                  children: [
                    _infoCell('Mã hàng', displayCode),
                    if (_p.productType != PosProductType.service)
                      _infoCell('Mã vạch', displayBarcode ?? 'Chưa có'),
                    _infoCell('Giá vốn', context.read<PermissionProvider>().canViewCost()
                        ? widget.moneyFmt.format(displayCost)
                        : '—'),
                    _infoCell('Giá bán', widget.moneyFmt.format(displayPrice)),
                    if ((_p.loyaltyPercent ?? 0) > 0)
                      _infoCell('Tích lũy cho khách',
                          '${_p.loyaltyPercent!.toStringAsFixed(_p.loyaltyPercent! % 1 == 0 ? 0 : 1)}% (≈ ${widget.moneyFmt.format((displayPrice * _p.loyaltyPercent! / 100).round())} đ)'),
                    if (tracksStock)
                      _infoCell('Tồn kho', widget.moneyFmt.format(displayStock)),
                    if (tracksStock) _infoCell('Trọng lượng', weightStr),
                    if (tracksStock)
                      _infoCell(
                        'Định mức tồn',
                        _stockRangeText(),
                      ),
                    _infoCell('Thương hiệu', _p.brandName ?? 'Chưa có'),
                    if (tracksStock)
                      _infoCell('Vị trí', _p.storageLocationName ?? 'Chưa có'),
                  ],
                ),
                if (isGoods && widget.canEdit) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      _linkBtn('Thêm đơn vị tính', widget.onEdit),
                      const SizedBox(width: 16),
                      _linkBtn('Thêm thuộc tính', widget.onEdit),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _goodsTypeLabel(PosProductType t) => switch (t) {
        PosProductType.goods => 'Hàng hóa thường',
        PosProductType.service => 'Dịch vụ',
        PosProductType.combo => 'Combo - đóng gói',
        PosProductType.material => 'Nguyên vật liệu',
        PosProductType.topping => 'Topping',
      };

  Widget _badge(String text, {Color? color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: (color ?? PosTheme.textSecondary).withOpacity(0.08),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        tr(text),
        style: TextStyle(
          fontSize: 11,
          color: color ?? PosTheme.textSecondary,
        ),
      ),
    );
  }

  Widget _infoCell(String label, String value) {
    return SizedBox(
      width: 180,
      child: Text.rich(
        TextSpan(
          style: const TextStyle(fontSize: 12, color: PosTheme.textPrimary),
          children: [
            TextSpan(
              text: tr('$label: '),
              style: const TextStyle(color: PosTheme.textSecondary),
            ),
            TextSpan(text: tr(value)),
          ],
        ),
      ),
    );
  }

  Widget _linkBtn(String label, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      child: Text(
        tr(label),
        style: const TextStyle(
          fontSize: 12,
          color: PosTheme.kiotBlue,
          decoration: TextDecoration.underline,
          decorationColor: PosTheme.kiotBlue,
        ),
      ),
    );
  }

  Widget _buildDescriptionTab() {
    final desc = _p.description?.trim();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: desc == null || desc.isEmpty
          ? Text(tr('Chưa có mô tả'),
              style: TextStyle(fontSize: 13, color: PosTheme.textSecondary),
            )
          : Text(tr(desc), style: const TextStyle(fontSize: 13)),
    );
  }

  Widget _buildStockCardTab() {
    return PosStockCardView(
      key: ValueKey('stock-card-${_p.id}-${widget.focusVariant?.id}'),
      productId: _p.id,
      variantId: widget.focusVariant?.id,
      moneyFmt: widget.moneyFmt,
      dateFmt: widget.dateFmt,
      exportFileName: 'the_kho_${_p.productCode}_${DateFormat('yyyyMMdd').format(DateTime.now())}.xlsx',
      onDocumentTap: (t) => showPosStockDocumentSheet(
        context,
        tx: t,
        moneyFmt: widget.moneyFmt,
        dateFmt: widget.dateFmt,
      ),
    );
  }

  Widget _buildInventoryTab() {
    final v = widget.focusVariant;
    final stock = v?.onHandQty ?? _p.onHandQty;
    if (!_p.showsWarehouseStock) {
      return Center(
        child: Text(
          tr(_p.productType == PosProductType.combo
              ? 'Combo không quản lý tồn kho'
              : 'Dịch vụ không quản lý tồn kho'),
          style: TextStyle(fontSize: 13, color: PosTheme.textSecondary),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Wrap(
        spacing: 40,
        runSpacing: 12,
        children: [
          _infoCell('Tồn kho', PosQtyRules.format(stock, product: _p)),
          _infoCell(
            'Khách đặt',
            PosQtyRules.format(_p.reservedQty, product: _p),
          ),
          _infoCell(
            'Có thể bán',
            PosQtyRules.format(_p.onHandQty - _p.reservedQty, product: _p),
          ),
          _infoCell(
            'Định mức tồn',
            _stockRangeText(),
          ),
          if (_p.estimatedStockoutDate != null)
            _infoCell(
              'Dự kiến hết hàng',
              widget.dateFmt.format(_p.estimatedStockoutDate!.toLocal()),
            ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: PosTheme.border)),
      ),
      child: Row(
        children: [
          if (widget.canDelete)
            TextButton.icon(
              onPressed: widget.onDelete,
              icon: Icon(Icons.delete_outline, size: 18, color: Colors.red.shade700),
              label: Text(tr('Xóa'), style: TextStyle(color: Colors.red.shade700)),
            ),
          if (widget.canCreate)
            TextButton.icon(
              onPressed: widget.onCopy,
              icon: const Icon(Icons.copy, size: 18),
              label: Text(tr('Sao chép')),
            ),
          const Spacer(),
          if (widget.canEdit)
            FilledButton.icon(
              onPressed: widget.onEdit,
              style: FilledButton.styleFrom(
                backgroundColor: PosTheme.kiotBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
              icon: const Icon(Icons.edit, size: 16),
              label: Text(tr('Chỉnh sửa')),
            ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: widget.onPrintLabel,
            style: OutlinedButton.styleFrom(
              foregroundColor: PosTheme.textPrimary,
              side: const BorderSide(color: PosTheme.border),
            ),
            icon: const Icon(Icons.print_outlined, size: 16),
            label: Text(tr('In tem mã')),
          ),
          IconButton(
            onPressed: () {},
            icon: Icon(Icons.more_horiz, color: SboxColors.slate600),
          ),
        ],
      ),
    );
  }
}
