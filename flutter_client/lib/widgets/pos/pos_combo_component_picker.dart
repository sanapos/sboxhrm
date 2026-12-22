import 'package:flutter/material.dart';

import '../../models/pos_product.dart';
import '../../services/api_service.dart';
import '../../utils/paged_load_utils.dart';
import '../../utils/pos_qty_rules.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Chọn hàng thành phần combo — tìm kiếm + phân trang API.
class PosComboComponentPicker extends StatefulWidget {
  const PosComboComponentPicker({
    super.key,
    required this.api,
    this.excludeProductId,
    this.excludeComponentIds = const {},
    this.materialsPreferred = false,
    this.sellableOnly = false,
  });

  final ApiService api;

  /// Sổ tay bán nhanh: chỉ món đang bán trên màn bán (bỏ nguyên liệu, topping lẻ, món ngừng kinh doanh; nhận combo).
  final bool sellableOnly;
  final String? excludeProductId;
  final Set<String> excludeComponentIds;
  /// Định lượng NVL: mặc định chỉ hàng không bán POS.
  final bool materialsPreferred;

  static Future<PosProduct?> show(
    BuildContext context, {
    required ApiService api,
    String? excludeProductId,
    Set<String> excludeComponentIds = const {},
    bool materialsPreferred = false,
    bool sellableOnly = false,
  }) {
    return showDialog<PosProduct>(
      context: context,
      builder: (_) => PosComboComponentPicker(
        api: api,
        excludeProductId: excludeProductId,
        excludeComponentIds: excludeComponentIds,
        materialsPreferred: materialsPreferred,
        sellableOnly: sellableOnly,
      ),
    );
  }

  @override
  State<PosComboComponentPicker> createState() => _PosComboComponentPickerState();
}

class _PosComboComponentPickerState extends State<PosComboComponentPicker> {
  final _searchCtrl = TextEditingController();
  List<PosProduct> _items = [];
  bool _loading = true;
  String _query = '';
  late bool _materialsOnly;

  @override
  void initState() {
    super.initState();
    _materialsOnly = widget.materialsPreferred;
    _load('');
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load(String search) async {
    setState(() => _loading = true);
    final trimmed = search.trim();
    final maps = await fetchAllPagedMaps(
      (page, pageSize) => widget.api.getPosProducts(
        page: page,
        pageSize: pageSize,
        productType: widget.materialsPreferred
            ? (_materialsOnly ? PosProductType.material : null)
            : null,
        isDirectSale: null,
        search: trimmed.isEmpty ? null : trimmed,
      ),
      pageSize: 500,
      maxPages: 20,
    );
    if (!mounted) return;
    final items = maps
        .map(PosProduct.fromJson)
        .where((p) =>
            p.id != widget.excludeProductId &&
            !widget.excludeComponentIds.contains(p.id) &&
            (!widget.sellableOnly || (p.isActive && p.isDirectSale && !p.isTopping)) &&
            (widget.sellableOnly ||
            // Định lượng chỉ nhận NVL / hàng hóa (máy chủ từ chối loại khác lúc lưu); combo không lồng combo.
            (widget.materialsPreferred
                ? (p.productType == PosProductType.material ||
                    p.productType == PosProductType.goods)
                : p.productType != PosProductType.combo)))
        .toList();
    setState(() {
      _items = items;
      _loading = false;
      _query = trimmed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final dialogWidth = width < 520 ? width * 0.94 : 480.0;

    return AlertDialog(
      title: Text(tr(widget.materialsPreferred
          ? 'Chọn nguyên vật liệu'
          : 'Chọn hàng / dịch vụ thành phần')),
      content: SizedBox(
        width: dialogWidth,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _searchCtrl,
              decoration: InputDecoration(
                hintText: tr('Tìm mã, tên, mã vạch…'),
                prefixIcon: const Icon(Icons.search, size: 20),
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onSubmitted: _load,
              textInputAction: TextInputAction.search,
            ),
            if (widget.materialsPreferred)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(tr('Chỉ nguyên vật liệu'),
                    style: const TextStyle(fontSize: 13)),
                value: _materialsOnly,
                onChanged: (v) {
                  setState(() => _materialsOnly = v);
                  _load(_searchCtrl.text);
                },
              ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _loading ? null : () => _load(_searchCtrl.text),
                icon: const Icon(Icons.search, size: 18),
                label: Text(tr('Tìm')),
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _items.isEmpty
                      ? Center(
                          child: Text(
                            tr(_query.isEmpty
                                ? (_materialsOnly
                                    ? 'Chưa có NVL — tạo loại Nguyên vật liệu'
                                    : 'Không có hàng hóa')
                                : 'Không tìm thấy "$_query"'),
                            style: TextStyle(color: SboxColors.slate600),
                          ),
                        )
                      : ListView.separated(
                          itemCount: _items.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, i) {
                            final p = _items[i];
                            return ListTile(
                              dense: true,
                              title: Text(
                                tr(p.name),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              // Dịch vụ / combo không có tồn — chỉ hiện mã.
                              subtitle: Text(tr(p.productType == PosProductType.service || p.productType == PosProductType.combo
                                    ? p.productCode
                                    : '${p.productCode} · Tồn: ${PosQtyRules.format(p.onHandQty, product: p)}'),
                                style: const TextStyle(fontSize: 12),
                              ),
                              onTap: () => Navigator.pop(context, p),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Đóng')),
        ),
      ],
    );
  }
}

/// Dialog nhập định lượng thành phần (SL trừ kho cho 1 combo).
/// [perWhat]: «combo» (thành phần combo) hoặc «món» (định lượng nguyên vật liệu).
Future<double?> showComboComponentQtyDialog(
  BuildContext context, {
  double initialQty = 1,
  String perWhat = 'combo',
}) async {
  final qtyCtrl = TextEditingController(
    // «1000» chứ không «1.000» — ô nhập đọc dấu chấm như thập phân thành 1 (1000 ml thành 1 ml).
    text: PosQtyRules.formatInput(initialQty),
  );
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Định lượng / 1 $perWhat')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Số lượng trừ kho khi bán 1 $perWhat. Có thể lẻ (0.5, 0.05 kg…).'),
            style: TextStyle(fontSize: 13, color: SboxColors.slate700),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: qtyCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: PosTheme.inputDecoration(label: 'Số lượng'),
            autofocus: true,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
        FilledButton(
          style: PosTheme.filledButtonStyle,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(tr('Lưu')),
        ),
      ],
    ),
  );
  if (ok != true) return null;
  final qty = PosQtyRules.parse(qtyCtrl.text) ?? 0;
  if (qty <= 0) return null;
  return qty;
}
