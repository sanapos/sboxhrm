import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../models/pos_product.dart';
import '../../utils/screen_refresh_notifier.dart';
import '../../services/api_service.dart';
import '../../utils/number_formatter.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/pos_unit_defaults.dart';
import '../notification_overlay.dart';
import 'pos_theme.dart';
import '../../theme/sbox_tokens.dart';

class PosBarcodeHint {
  const PosBarcodeHint({
    this.barcode = '',
    this.name,
    this.unitName,
    this.brandName,
    this.categoryName,
    this.imageUrl,
    this.sampleCatalogId,
    this.defaultPrice,
    this.defaultCostPrice,
    this.description,
    this.productType,
    this.vatRate,
    this.vatExempt = false,
    this.fromCatalog = false,
  });

  final String barcode;
  final String? name;
  final String? unitName;
  final String? brandName;
  final String? categoryName;
  final String? imageUrl;
  final String? sampleCatalogId;
  final double? defaultPrice;
  final double? defaultCostPrice;
  final String? description;
  final PosProductType? productType;
  final double? vatRate;
  final bool vatExempt;
  final bool fromCatalog;

  factory PosBarcodeHint.fromLookup(Map<String, dynamic> data) {
    final catalog = data['catalog'];
    final barcode = (data['barcode'] ?? '').toString().trim();
    if (catalog is Map) {
      return PosBarcodeHint.fromSample(
        Map<String, dynamic>.from(catalog),
      )._copyWithBarcode(
        (catalog['barcode'] ?? barcode).toString().trim(),
      );
    }
    return PosBarcodeHint(barcode: barcode);
  }

  factory PosBarcodeHint.fromSample(Map<String, dynamic> sample) {
    final priceRaw = sample['defaultPrice'] ?? sample['DefaultPrice'];
    final costRaw =
        sample['defaultCostPrice'] ?? sample['DefaultCostPrice'];
    final vatRaw = sample['vatRate'] ?? sample['VatRate'];
    final exemptRaw = sample['vatExempt'] ?? sample['VatExempt'];
    final typeRaw =
        (sample['productType'] ?? sample['ProductType'])?.toString();
    return PosBarcodeHint(
      barcode: (sample['barcode'] ?? '').toString().trim(),
      name: sample['name']?.toString(),
      unitName: sample['unitName']?.toString(),
      brandName: sample['brandName']?.toString(),
      categoryName: sample['categoryName']?.toString(),
      imageUrl: sample['imageUrl']?.toString(),
      sampleCatalogId: (sample['id'] ?? sample['sampleCatalogId'])?.toString(),
      defaultPrice: priceRaw is num ? priceRaw.toDouble() : null,
      defaultCostPrice: costRaw is num ? costRaw.toDouble() : null,
      description: sample['description']?.toString(),
      productType: typeRaw == null || typeRaw.isEmpty
          ? null
          : posProductTypeFromString(typeRaw),
      vatRate: vatRaw is num ? vatRaw.toDouble() : null,
      vatExempt: exemptRaw == true,
      fromCatalog: true,
    );
  }

  PosBarcodeHint _copyWithBarcode(String barcode) => PosBarcodeHint(
        barcode: barcode,
        name: name,
        unitName: unitName,
        brandName: brandName,
        categoryName: categoryName,
        imageUrl: imageUrl,
        sampleCatalogId: sampleCatalogId,
        defaultPrice: defaultPrice,
        defaultCostPrice: defaultCostPrice,
        description: description,
        productType: productType,
        vatRate: vatRate,
        vatExempt: vatExempt,
        fromCatalog: fromCatalog,
      );
}

/// Form: loại HH/DV/CB/NVL/TP + giá + nhóm + ĐVT + TH + thuế — ảnh mẫu dùng chung.
Future<PosProduct?> showPosQuickAddByBarcode(
  BuildContext context,
  ApiService api,
  PosBarcodeHint hint, {
  List<PosCatalogItem>? categories,
  bool warnIfNoStock = false,
}) {
  return showModalBottomSheet<PosProduct>(
    context: context,
    isScrollControlled: true,
    // Không chui dưới thanh trạng thái — trước đây mất dòng «Mã vạch chưa có / Thêm từ catalog mẫu».
    useSafeArea: true,
    builder: (ctx) => _QuickAddBarcodeSheet(
      api: api,
      hint: hint,
      categories: categories ?? const [],
      warnIfNoStock: warnIfNoStock,
    ),
  );
}

class _QuickAddBarcodeSheet extends StatefulWidget {
  const _QuickAddBarcodeSheet({
    required this.api,
    required this.hint,
    required this.categories,
    this.warnIfNoStock = false,
  });
  final ApiService api;
  final PosBarcodeHint hint;
  final List<PosCatalogItem> categories;
  /// Cửa hàng không cho bán âm kho: lưu hàng tồn 0 thì «Lưu và bán» báo hết hàng, hàng không vào HĐ.
  final bool warnIfNoStock;

  @override
  State<_QuickAddBarcodeSheet> createState() => _QuickAddBarcodeSheetState();
}

class _QuickAddBarcodeSheetState extends State<_QuickAddBarcodeSheet> {
  late final TextEditingController _nameCtrl;
  /// Ô tự focus khi mở: thiếu tên → «Tên hàng»; có tên (catalog mẫu) mà thiếu giá → «Giá bán»;
  /// đủ cả → không focus, bàn phím không che thông tin điền sẵn, chỉ cần kiểm rồi Lưu.
  late final bool _autoName;
  late final bool _autoPrice;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _costCtrl;
  late final TextEditingController _unitCtrl;
  late final TextEditingController _categoryCtrl;
  late final TextEditingController _brandCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _stockCtrl;
  final _stockFocus = FocusNode();
  String? _categoryId;
  String? _brandId;
  List<PosCatalogItem> _categories = [];
  List<PosCatalogItem> _brands = [];
  late PosProductType _productType;
  double _vatRate = 8;
  bool _vatExempt = false;
  bool _saving = false;
  bool _loadingCats = false;

  static const _vatChoices = [0.0, 5.0, 8.0, 10.0];

  @override
  void initState() {
    super.initState();
    final h = widget.hint;
    _productType = h.productType ?? PosProductType.goods;
    _vatExempt = h.vatExempt;
    _vatRate = _vatExempt ? 0 : (h.vatRate ?? 8);
    _nameCtrl = TextEditingController(text: h.name ?? '');
    final def = h.defaultPrice;
    _priceCtrl = TextEditingController(
      text: def != null && def > 0
          ? NumberFormat('#,##0', 'vi_VN').format(def)
          : '',
    );
    _autoName = _nameCtrl.text.trim().isEmpty;
    _autoPrice = !_autoName && _priceCtrl.text.trim().isEmpty;
    final cost = h.defaultCostPrice;
    _costCtrl = TextEditingController(
      text: cost != null && cost > 0
          ? NumberFormat('#,##0', 'vi_VN').format(cost)
          : '',
    );
    _unitCtrl = TextEditingController(
      text: (h.unitName ?? '').trim().isEmpty
          ? posDefaultUnitName(PosSellSettingsHelper.lastProfile, _productType)
          : h.unitName!.trim(),
    );
    _categoryCtrl = TextEditingController(text: (h.categoryName ?? '').trim());
    _brandCtrl = TextEditingController(text: (h.brandName ?? '').trim());
    _descCtrl = TextEditingController(text: (h.description ?? '').trim());
    _stockCtrl = TextEditingController();
    _categories = List.of(widget.categories);
    _loadCatalogs();
  }

  Future<void> _loadCatalogs() async {
    setState(() => _loadingCats = true);
    final futures = await Future.wait([
      if (_categories.isEmpty) widget.api.getPosProductCategories(),
      widget.api.getPosProductBrands(),
    ]);
    if (!mounted) return;
    var fi = 0;
    if (_categories.isEmpty) {
      final res = futures[fi++];
      if (res['isSuccess'] == true && res['data'] is List) {
        _categories = (res['data'] as List)
            .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
            .toList();
        _matchCategoryHint();
      }
    } else {
      _matchCategoryHint();
    }
    final brandRes = futures[fi];
    if (brandRes['isSuccess'] == true && brandRes['data'] is List) {
      _brands = (brandRes['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
      _matchBrandHint();
    }
    setState(() => _loadingCats = false);
  }

  void _matchCategoryHint() {
    final hint = (widget.hint.categoryName ?? '').trim().toLowerCase();
    if (hint.isEmpty) return;
    for (final c in _categories) {
      if (c.name.toLowerCase() == hint) {
        _categoryId = c.id;
        _categoryCtrl.text = c.name;
        return;
      }
    }
  }

  void _matchBrandHint() {
    final hint = (widget.hint.brandName ?? '').trim().toLowerCase();
    if (hint.isEmpty) return;
    for (final b in _brands) {
      if (b.name.toLowerCase() == hint) {
        _brandId = b.id;
        _brandCtrl.text = b.name;
        return;
      }
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _priceCtrl.dispose();
    _costCtrl.dispose();
    _unitCtrl.dispose();
    _categoryCtrl.dispose();
    _brandCtrl.dispose();
    _descCtrl.dispose();
    _stockCtrl.dispose();
    _stockFocus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final price = parseFormattedNumber(_priceCtrl.text)?.toDouble() ?? -1;
    if (name.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Thiếu tên',
        message: tr('Nhập tên hàng hóa'),
      );
      return;
    }
    if (price < 0) {
      NotificationOverlayManager().showError(
        title: 'Thiếu giá bán',
        message: tr('Nhập giá bán để thêm vào hóa đơn'),
      );
      return;
    }
    final unit = _unitCtrl.text.trim();
    if (unit.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Thiếu đơn vị',
        message: tr('Chọn hoặc nhập đơn vị tính'),
      );
      return;
    }
    final catName = _categoryCtrl.text.trim();
    if (catName.isEmpty && _categoryId == null) {
      NotificationOverlayManager().showError(
        title: 'Thiếu nhóm hàng',
        message: tr('Chọn hoặc nhập nhóm hàng'),
      );
      return;
    }

    if (widget.warnIfNoStock &&
        _productType.tracksInventory &&
        (parseViDecimal(_stockCtrl.text) ?? 0) <= 0) {
      final saveAnyway = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Chưa nhập tồn kho')),
          content: Text(tr('Cửa hàng không cho bán khi hết hàng — lưu với tồn 0 thì hàng chưa vào được hóa đơn. '
              'Nhập «Tồn kho đầu» để bán ngay.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Vẫn lưu'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Nhập tồn kho'))),
          ],
        ),
      );
      if (!mounted) return;
      if (saveAnyway != true) {
        // Đợi hộp hỏi đóng hẳn: lúc đóng route trả focus về ô cũ, focus ngay sẽ bị đè.
        Future<void>.delayed(const Duration(milliseconds: 200), () {
          if (mounted) _stockFocus.requestFocus();
        });
        return;
      }
    }
    setState(() => _saving = true);
    final barcode = widget.hint.barcode.trim();
    final brandName = _brandCtrl.text.trim();
    final stockQty = _productType.tracksInventory
        ? (parseViDecimal(_stockCtrl.text) ?? 0)
        : 0;
    final res = await widget.api.createPosProductQuick({
      if (barcode.isNotEmpty) 'barcode': barcode,
      'name': name,
      'basePrice': price,
      'costPrice': parseFormattedNumber(_costCtrl.text)?.toDouble() ?? 0,
      'onHandQty': stockQty,
      'baseUnitName': unit,
      'productType': switch (_productType) {
        PosProductType.goods => 'Goods',
        PosProductType.service => 'Service',
        PosProductType.combo => 'Combo',
        PosProductType.material => 'Material',
        PosProductType.topping => 'Topping',
      },
      'vatRate': _vatExempt ? 0 : _vatRate,
      'vatExempt': _vatExempt,
      if (_categoryId != null) 'categoryId': _categoryId,
      if (catName.isNotEmpty) 'categoryName': catName,
      if (_brandId != null) 'brandId': _brandId,
      if (brandName.isNotEmpty) 'brandName': brandName,
      if (_descCtrl.text.trim().isNotEmpty) 'description': _descCtrl.text.trim(),
      if ((widget.hint.imageUrl ?? '').trim().isNotEmpty)
        'imageUrl': widget.hint.imageUrl!.trim(),
      if ((widget.hint.sampleCatalogId ?? '').trim().isNotEmpty)
        'sampleCatalogId': widget.hint.sampleCatalogId!.trim(),
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true && res['data'] is Map) {
      var p = PosProduct.fromJson(res['data'] as Map<String, dynamic>);
      p = await _attachCatalogImage(p);
      if (!mounted) return;
      // Màn bán đang mở (tab giữ sống) phải thấy hàng mới — không đợi «Thử lại».
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      Navigator.pop(context, p);
      return;
    }
    NotificationOverlayManager().showError(
      title: 'Không thêm được',
      message:
          tr((res['message'] ?? res['errors'] ?? 'Chưa lưu được hàng hóa. Kiểm tra kết nối rồi thử lại.').toString()),
    );
  }

  // Không upload/copy ảnh catalog về `uploads/pos-products` nữa.
  // API giờ hỗ trợ dùng chung ảnh catalog để giảm dữ liệu lưu trữ.
  Future<PosProduct> _attachCatalogImage(PosProduct p) async => p;

  // Cache future ảnh mẫu theo id — tránh tải lại/giải mã lại mỗi lần rebuild
  String? _sampleImageId;
  Future<Uint8List?>? _sampleImageFuture;

  Future<Uint8List?> _sampleImageBytes(String sampleId) {
    if (_sampleImageFuture == null || _sampleImageId != sampleId) {
      _sampleImageId = sampleId;
      _sampleImageFuture = widget.api
          .getPosSampleCatalogImageBytes(sampleId)
          .then((b) => b == null ? null : Uint8List.fromList(b));
    }
    return _sampleImageFuture!;
  }

  Widget _imagePreview() {
    final sampleId = widget.hint.sampleCatalogId?.trim();
    if (sampleId != null && sampleId.isNotEmpty) {
      return FutureBuilder<Uint8List?>(
        future: _sampleImageBytes(sampleId),
        builder: (ctx, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(
              child: SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          if (snap.hasData && snap.data != null && snap.data!.isNotEmpty) {
            return Image.memory(
              snap.data!,
              height: 88,
              width: 88,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined),
            );
          }
          final url = widget.hint.imageUrl?.trim();
          if (url != null && url.isNotEmpty) {
            final full = widget.api.getFileUrl(url);
            if (full.isNotEmpty) {
              return Image.network(
                full,
                height: 88,
                width: 88,
                fit: BoxFit.cover,
                headers: widget.api.imageHeadersFor(full),
                errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined),
              );
            }
          }
          return const Icon(Icons.image_outlined, size: 40);
        },
      );
    }
    final url = widget.hint.imageUrl?.trim() ?? '';
    if (url.startsWith('http://') || url.startsWith('https://')) {
      return Image.network(
        url,
        height: 88,
        width: 88,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => const Icon(Icons.image_outlined),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _sectionLabel(String text) => Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 8),
        child: Text(
          tr(text),
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: PosTheme.textSecondary,
            letterSpacing: 0.4,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.of(context).viewInsets.bottom;
    final hasBarcode = widget.hint.barcode.trim().isNotEmpty;
    final title = widget.hint.sampleCatalogId != null
        ? 'Thêm từ catalog mẫu'
        : (widget.hint.fromCatalog
            ? 'Thêm hàng từ từ điển mã vạch'
            : 'Mã vạch chưa có — thêm hàng');

    // ---- Các trường (giữ nguyên logic, chỉ sắp xếp lại bố cục bên dưới) ----
    final typeField = DropdownButtonFormField<PosProductType>(
      value: _productType,
      decoration: PosTheme.inputDecoration(label: 'Loại hàng *'),
      items: [
        for (final t in PosProductType.values)
          DropdownMenuItem(
            value: t,
            child: Text(tr(posProductTypeLabel(t))),
          ),
      ],
      onChanged: (v) {
        if (v == null) return;
        final profile = PosSellSettingsHelper.lastProfile;
        if (_unitCtrl.text.trim() == posDefaultUnitName(profile, _productType)) {
          _unitCtrl.text = posDefaultUnitName(profile, v);
        }
        setState(() => _productType = v);
      },
    );
    final nameField = TextField(
      controller: _nameCtrl,
      autofocus: _autoName,
      textInputAction: TextInputAction.next,
      decoration: PosTheme.inputDecoration(label: 'Tên hàng *'),
    );
    final priceField = TextField(
      controller: _priceCtrl,
      autofocus: _autoPrice,
      keyboardType: TextInputType.number,
      inputFormatters: [ThousandSeparatorFormatter()],
      decoration: PosTheme.inputDecoration(label: 'Giá bán *'),
      onSubmitted: (_) => _save(),
    );
    final costField = TextField(
      controller: _costCtrl,
      keyboardType: TextInputType.number,
      inputFormatters: [ThousandSeparatorFormatter()],
      decoration: PosTheme.inputDecoration(label: 'Giá vốn'),
    );
    final unitField = TextField(
      controller: _unitCtrl,
      decoration: PosTheme.inputDecoration(
        label: 'Đơn vị tính *',
        hint: 'Cái, Lon, Ly…',
      ),
    );
    final stockField = TextField(
      controller: _stockCtrl,
      focusNode: _stockFocus,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [ThousandSeparatorFormatter()],
      decoration: PosTheme.inputDecoration(
        label: 'Tồn kho đầu',
        hint: 'VD: 100',
      ),
    );
    final categoryDropdown = _loadingCats
        ? const LinearProgressIndicator()
        : DropdownButtonFormField<String?>(
            value: _categoryId != null &&
                    _categories.any((c) => c.id == _categoryId)
                ? _categoryId
                : null,
            isExpanded: true,
            decoration: PosTheme.inputDecoration(label: 'Nhóm hàng *'),
            items: [
              DropdownMenuItem<String?>(
                value: null,
                child: Text(tr('— Chọn / nhập mới —')),
              ),
              ..._categories.map(
                (c) => DropdownMenuItem<String?>(
                  value: c.id,
                  child: Text(trLabel(c.name), overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: (v) {
              setState(() {
                _categoryId = v;
                if (v != null) {
                  final hit = _categories.cast<PosCatalogItem?>().firstWhere(
                        (c) => c?.id == v,
                        orElse: () => null,
                      );
                  if (hit != null) _categoryCtrl.text = hit.name;
                }
              });
            },
          );
    final categoryNewField = TextField(
      controller: _categoryCtrl,
      decoration: PosTheme.inputDecoration(
        label: 'Hoặc nhóm mới',
        hint: 'Trà sữa…',
      ),
      onChanged: (_) {
        if (_categoryId != null) setState(() => _categoryId = null);
      },
    );
    final brandDropdown = _loadingCats
        ? const SizedBox.shrink()
        : DropdownButtonFormField<String?>(
            value: _brandId != null && _brands.any((b) => b.id == _brandId)
                ? _brandId
                : null,
            isExpanded: true,
            decoration: PosTheme.inputDecoration(label: 'Thương hiệu'),
            items: [
              DropdownMenuItem<String?>(
                value: null,
                child: Text(tr('— Không / nhập mới —')),
              ),
              ..._brands.map(
                (b) => DropdownMenuItem<String?>(
                  value: b.id,
                  child: Text(trLabel(b.name), overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            onChanged: (v) {
              setState(() {
                _brandId = v;
                if (v != null) {
                  final hit = _brands.cast<PosCatalogItem?>().firstWhere(
                        (b) => b?.id == v,
                        orElse: () => null,
                      );
                  if (hit != null) _brandCtrl.text = hit.name;
                }
              });
            },
          );
    final brandNewField = TextField(
      controller: _brandCtrl,
      decoration: PosTheme.inputDecoration(
        label: 'Hoặc gõ TH',
        hint: 'Coca-Cola…',
      ),
      onChanged: (_) {
        if (_brandId != null) setState(() => _brandId = null);
      },
    );
    final taxChips = Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        ChoiceChip(
          label: Text(tr('KCT')),
          selected: _vatExempt,
          onSelected: (_) => setState(() {
            _vatExempt = true;
            _vatRate = 0;
          }),
        ),
        for (final r in _vatChoices)
          ChoiceChip(
            label: Text('${r.toInt()}%'),
            selected: !_vatExempt && _vatRate == r,
            onSelected: (_) => setState(() {
              _vatExempt = false;
              _vatRate = r;
            }),
          ),
      ],
    );
    final descField = TextField(
      controller: _descCtrl,
      maxLines: 2,
      decoration: PosTheme.inputDecoration(
        label: 'Mô tả',
        hint: 'Ghi chú ngắn…',
      ),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: PosTheme.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            // Header: ảnh mẫu + tiêu đề + chip mã vạch.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox(
                    height: 60,
                    width: 60,
                    child: ColoredBox(
                      color: (SboxColors.posApp ? SboxColors.page : Color(0xFFF0F2F5)),
                      child: _imagePreview(),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr(title),
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      if (hasBarcode)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: PosTheme.kiotBlueLight,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.qr_code_2,
                                  size: 15, color: PosTheme.kiotBlue),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  widget.hint.barcode.trim(),
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: PosTheme.kiotBlue,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Text(
                          tr('Chọn loại, ĐVT, thuế rồi bán'),
                          style: const TextStyle(
                              fontSize: 12, color: PosTheme.textSecondary),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _sectionLabel('THÔNG TIN HÀNG'),
            typeField,
            const SizedBox(height: 10),
            nameField,
            const SizedBox(height: 16),
            _sectionLabel('GIÁ & ĐƠN VỊ'),
            Row(
              children: [
                Expanded(child: priceField),
                const SizedBox(width: 10),
                Expanded(child: costField),
              ],
            ),
            const SizedBox(height: 10),
            if (_productType.tracksInventory)
              Row(
                children: [
                  Expanded(child: unitField),
                  const SizedBox(width: 10),
                  Expanded(child: stockField),
                ],
              )
            else
              unitField,
            const SizedBox(height: 16),
            _sectionLabel('PHÂN LOẠI'),
            Row(
              children: [
                Expanded(flex: 3, child: categoryDropdown),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: categoryNewField),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(flex: 3, child: brandDropdown),
                const SizedBox(width: 10),
                Expanded(flex: 2, child: brandNewField),
              ],
            ),
            const SizedBox(height: 16),
            _sectionLabel('THUẾ & MÔ TẢ'),
            taxChips,
            const SizedBox(height: 10),
            descField,
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _saving ? null : _save,
              style: PosTheme.filledButtonStyle,
              child: Text(tr(_saving ? 'Đang lưu…' : 'Lưu và bán')),
            ),
          ],
        ),
      ),
    );
  }
}
