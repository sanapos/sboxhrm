import '../../widgets/pos/pos_unit_qty_convert.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../models/pos_product.dart';
import '../../models/pos_sell_industry.dart';
import '../../models/pos_store_printer.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/pos_product_image_cache.dart';
import '../../utils/image_source_picker.dart';
import '../../utils/pos_product_editor_prefs.dart';
import '../../utils/pos_sell_settings_helper.dart';
import '../../utils/pos_unit_defaults.dart';
import '../../utils/pos_area_dims.dart';
import '../../utils/pos_qty_rules.dart';
import '../../utils/pos_combo_stock.dart';
import '../../widgets/notification_overlay.dart';
import '../../utils/screen_refresh_notifier.dart';
import '../../utils/number_formatter.dart';
import '../../widgets/pos/pos_catalog_manage.dart';
import '../../widgets/pos/pos_supplier_form_dialog.dart';
import '../../widgets/pos/pos_product_image.dart';
import '../../widgets/pos/pos_unit_attribute_setup_dialog.dart';
import '../../widgets/pos/pos_product_unit_view.dart';
import '../../widgets/pos/pos_combo_component_picker.dart';
import '../../widgets/pos/pos_sale_quick_notes_widgets.dart';
import '../../widgets/pos/pos_product_editor_sections_dialog.dart';
import '../../widgets/pos/pos_form_keyboard.dart';
import '../../widgets/pos/pos_numeric_keypad.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/pos_timed_service_setup.dart';
import '../../widgets/pos_barcode_scanner.dart';
import 'pos_topping_groups_screen.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/pos/pos_unsaved_changes.dart';

/// Số lượng quy đổi ĐVT: «6» thay vì «6.0», «0,5» giữ phần lẻ.
String _qtyText(num v) => NumberFormat('#,##0.###', 'vi_VN').format(v);
class PosProductEditorPage extends StatefulWidget {
  const PosProductEditorPage({
    super.key,
    required this.productType,
    this.product,
    this.templateProduct,
    this.openUnitSetup = false,
    this.unitSetupAddMore = false,
    this.unitSetupFocusVariantId,
    this.embedded = false,
    this.onSaved,
    this.onClose,
    this.handle,
  });

  /// Nhúng làm khung chi tiết bên phải màn Hàng hóa (màn ngang) — không bọc Dialog, không tự pop.
  final bool embedded;
  /// [embedded]: lưu xong báo id hàng; [copy] = bấm «Lưu & sao chép» (mở bản sao từ hàng vừa lưu).
  final void Function(String? productId, {required bool copy})? onSaved;
  /// [embedded]: «Bỏ qua» / X — màn cha đóng khung chi tiết.
  final VoidCallback? onClose;
  /// Màn cha hỏi «còn sửa chưa lưu?» trước khi đổi sang hàng khác.
  final PosProductEditorHandle? handle;

  final PosProductType productType;
  final PosProduct? product;
  /// Sao chép: mở form thêm mới, điền sẵn từ sản phẩm nguồn.
  final PosProduct? templateProduct;
  /// Mở thẳng dialog thiết lập đơn vị/thuộc tính sau khi nạp xong.
  final bool openUnitSetup;
  /// Chuẩn bị nhập thêm giá trị thuộc tính (hàng cùng loại).
  final bool unitSetupAddMore;
  /// Mở dialog thiết lập và bôi đậm hàng cùng loại cần sửa.
  final String? unitSetupFocusVariantId;

  /// Mở editor: hàng hóa = dialog KiotViet; dịch vụ/combo = full page.
  static Future<bool?> open(
    BuildContext context, {
    required PosProductType productType,
    PosProduct? product,
    PosProduct? templateProduct,
    bool openUnitSetup = false,
    bool unitSetupAddMore = false,
    String? unitSetupFocusVariantId,
  }) {
    final page = PosProductEditorPage(
      productType: productType,
      product: product,
      templateProduct: templateProduct,
      openUnitSetup: openUnitSetup,
      unitSetupAddMore: unitSetupAddMore,
      unitSetupFocusVariantId: unitSetupFocusVariantId,
    );
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => page,
    );
  }

  /// Mở thẳng dialog thiết lập đơn vị/thuộc tính để sửa một hàng cùng loại (không mở form cha).
  static Future<bool?> openVariantUnitSetup(
    BuildContext context, {
    required PosProduct product,
    required PosProductVariant variant,
  }) async {
    final api = ApiService();
    final detailRes = await api.getPosProduct(product.id);
    if (detailRes['isSuccess'] != true || detailRes['data'] is! Map) {
      return false;
    }
    final full = PosProduct.fromJson(detailRes['data'] as Map<String, dynamic>);

    final variantsRes = await api.getPosProductVariants(product.id);
    // Không tải được danh sách size: dừng — mở hộp với danh sách rỗng rồi lưu là xóa hết size trên máy chủ.
    if (variantsRes['isSuccess'] != true || variantsRes['data'] is! List) {
      NotificationOverlayManager().showError(
        title: 'Không tải được size, biến thể',
        message: 'Kiểm tra kết nối rồi thử lại.',
      );
      return false;
    }
    final variants = (variantsRes['data'] as List)
        .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
        .toList();

    final attrRows = _attributeRowsForUnitSetup(
      full.attributes ?? [],
      variants,
    );

    if (!context.mounted) return false;
    final result = await showUnitAttributeSetupDialog(
      context,
      input: UnitAttributeSetupInput(
        baseUnitName: full.baseUnitName.isEmpty ? 'Cái' : full.baseUnitName,
        basePrice: full.basePrice,
        costPrice: full.costPrice,
        baseDirectSale: full.isDirectSale,
        productCode: full.productCode.isEmpty ? null : full.productCode,
        barcode: full.barcode,
        extraUnits: (full.units ?? []).where((u) => !u.isBaseUnit).toList(),
        attributeRows: attrRows,
        variants: variants,
        productId: full.id,
        sizeMode: posProductEditorProfile == PosSellProfile.restaurant,
        productPatch: {
          'name': full.name,
          'categoryId': full.categoryId,
          'brandId': full.brandId,
          'storageLocationId': full.storageLocationId,
          'supplierId': full.supplierId,
          // Loại thật của hàng (trước đây gửi cứng 0 → dịch vụ có size thành hàng hóa).
          'productType': full.productType.apiValue,
          'description': full.description ?? '',
          'costPrice': full.costPrice,
          'basePrice': full.basePrice,
          'onHandQty': full.onHandQty,
          'originalOnHandQty': full.onHandQty,
          'reservedQty': full.reservedQty,
          'minStockQty': full.minStockQty,
          'maxStockQty': full.maxStockQty,
          if (full.weight != null) 'weight': full.weight,
          'weightUnit': full.weightUnit,
          if (full.lengthCm != null) 'lengthCm': full.lengthCm,
          if (full.widthCm != null) 'widthCm': full.widthCm,
          if (full.heightCm != null) 'heightCm': full.heightCm,
          'isDirectSale': full.isDirectSale,
          'isFavorite': full.isFavorite,
        },
        focusVariantId: variant.id,
      ),
    );
    return result != null;
  }

  static List<UnitAttributeRowInput> _attributeRowsForUnitSetup(
    List<PosProductAttribute> attributes,
    List<PosProductVariant> variants,
  ) {
    final fromVariants = <String, Set<String>>{};
    for (final v in variants) {
      final raw = v.attributeJson;
      if (raw == null || raw.isEmpty) continue;
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        for (final e in map.entries) {
          if (e.key.startsWith('_')) continue;
          final val = '${e.value}'.trim();
          if (val.isEmpty) continue;
          fromVariants.putIfAbsent(e.key, () => {}).add(val);
        }
      } catch (_) {}
    }
    if (fromVariants.isNotEmpty) {
      return fromVariants.entries
          .map((e) => UnitAttributeRowInput(
                attributeName: e.key,
                valuesText: e.value.join(', '),
              ))
          .toList();
    }
    final grouped = <String, UnitAttributeRowInput>{};
    for (final a in attributes) {
      final name = a.attributeName.trim();
      if (name.isEmpty) continue;
      final existing = grouped[name];
      if (existing != null) {
        grouped[name] = UnitAttributeRowInput(
          attributeId: a.attributeId,
          attributeName: name,
          valuesText: '${existing.valuesText}, ${a.value}',
        );
      } else {
        grouped[name] = UnitAttributeRowInput(
          attributeId: a.attributeId,
          attributeName: name,
          valuesText: a.value,
        );
      }
    }
    return grouped.values.toList();
  }

  @override
  State<PosProductEditorPage> createState() => _PosProductEditorPageState();
}

/// Cầu nối để màn danh sách đọc trạng thái form đang nhúng.
class PosProductEditorHandle {
  bool Function() isDirty = () => false;
}

class _VariantAttrRow {
  String attributeId = '';
  String attributeName = '';
  String valuesText = '';

  Map<String, dynamic> toGenerateJson() => {
        'attributeId': attributeId.isEmpty ? null : attributeId,
        'attributeName': attributeName.trim(),
        'values': valuesText
            .split(RegExp(r'[,;]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList(),
      };
}

class _PosProductEditorPageState extends State<PosProductEditorPage>
    // Nhiều ticker: đổi số tab (hiện / ẩn tab Mô tả) tạo controller mới trước khi hủy cái cũ.
    with TickerProviderStateMixin {
  /// Quyền «Xem giá vốn & lợi nhuận» — không có thì ô giá vốn khóa, máy chủ giữ giá vốn cũ.
  bool get _canViewCost => context.read<PermissionProvider>().canViewCost();

  final _api = ApiService();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  static final _inputMoneyFmt = NumberFormat('#,###', 'vi_VN');
  late TabController _tabs;
  bool _saving = false;
  bool _loading = true;
  // Sửa hàng mà tải chi tiết / size lỗi: form chỉ có dữ liệu dòng danh sách (không ĐVT, size, topping) —
  // lưu lúc đó là xóa hết trên máy chủ → chặn lưu.
  bool _detailLoadFailed = false;
  // Id hàng vừa tạo trong form này (form «thêm mới»): Lưu lại sau lỗi giữa chừng → sửa hàng này.
  String? _createdProductId;
  /// Ảnh chụp dữ liệu form lúc nạp xong / vừa lưu — khác thì hỏi trước khi đóng.
  String? _cleanSig;
  String? _imageBase64;
  String? _imagePreviewUrl;
  DateTime? _imageStamp;
  Uint8List? _pendingImageBytes;
  String? _pendingImageName;

  late final TextEditingController _codeCtrl;
  late final TextEditingController _barcodeCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _costCtrl;
  late final TextEditingController _priceCtrl;
  late final TextEditingController _stockCtrl;
  /// Giá trị ô tồn lúc mở form — server chỉ ghi tồn khi ô này bị sửa
  /// (không ghi đè lượt bán / nhập xảy ra trong lúc đang sửa hàng).
  double _stockLoadedQty = 0;
  late final TextEditingController _minStockCtrl;
  late final TextEditingController _maxStockCtrl;
  late final TextEditingController _weightCtrl;
  late final TextEditingController _lengthCtrl;
  late final TextEditingController _widthCtrl;
  late final TextEditingController _heightCtrl;
  late final TextEditingController _descCtrl;
  List<String> _saleQuickNotes = [];
  bool _isTopping = false;
  bool _allowToppings = false;
  bool _autoOpenToppingPopup = true;
  bool _showComboComponentsOnSell = false;
  bool _comboTrackStock = false;
  /// Topping: «Quản lý tồn kho». Quán FnB tự làm trân châu / thạch → mặc định tắt (bán không trừ tồn);
  /// ngành khác (phụ kiện bán kèm) → bật. Sửa topping cũ: theo giá trị đang lưu.
  bool _toppingTrackStock = true;
  String _commissionMode = 'None';
  bool _commissionPerSession = false;
  /// Gói PT: % hoa hồng cho NV bán gói (PT vẫn nhận theo buổi).
  final _sellerCommissionCtrl = TextEditingController();
  late final TextEditingController _commissionPercentCtrl;
  late final TextEditingController _loyaltyPercentCtrl;
  late final TextEditingController _commissionFixedCtrl;
  List<PosProductToppingOption> _toppingOptions = [];
  List<String> _toppingGroupIds = [];
  List<PosProductToppingGroup> _availableToppingGroups = [];
  late final TextEditingController _unitCtrl;

  /// Đơn vị điền sẵn theo ngành và loại hàng.
  late String _autoUnit;
  String get _unitName => _unitCtrl.text.trim().isEmpty ? _autoUnit : _unitCtrl.text.trim();

  /// Đơn vị còn là chữ điền sẵn (hoặc «Cái» của hàng tạo từ trước) thì được đổi theo loại gói / thẻ.
  bool get _unitIsAuto => {'', 'Cái', _autoUnit}.contains(_unitCtrl.text.trim());

  String? _categoryId;
  String? _brandId;
  String? _locationId;
  String? _supplierId;
  bool _directSale = true;
  String _weightUnit = 'g';
  double _vatRate = 8;
  bool _vatExempt = false;
  late final TextEditingController _warrantyMonthsCtrl;
  late final TextEditingController _expiryWarningDaysCtrl;
  late final TextEditingController _scalePluCtrl;
  late final TextEditingController _packShelfLifeCtrl;
  bool _requiresSerial = false;
  bool _allowDecimalQty = false;
  bool _allowAreaQty = false;
  /// Hàng gia công (cửa nhôm kính, nội thất…): báo giá nhập rộng × cao + số bộ.
  bool _madeToOrder = false;
  /// Giá bán = đơn giá / m², có giá tối thiểu mỗi bộ.
  bool _priceByArea = false;
  late final TextEditingController _minPerSetCtrl;
  bool _areaLength = false;
  bool _areaWidth = false;
  bool _areaHeight = false;
  /// Kích thước chọn nhanh khi bán, vd. «0,6; 0,8; 1,2».
  final _areaSizesCtrl = TextEditingController();
  bool _trackExpiry = false;
  /// Ngành bán của cửa hàng — để ẩn ô không hợp ngành (vd gói buổi/thẻ tập gym
  /// không hiện cho karaoke/khách sạn).
  PosSellProfile _sellProfile = PosSellProfile.retail;
  /// Karaoke / bi-a / phòng giờ / khách sạn: tính tiền theo giờ, KHÔNG dùng gói buổi.
  bool get _isRoomTimeProfile =>
      _sellProfile == PosSellProfile.roomHourly ||
      _sellProfile == PosSellProfile.hotel;

  /// Hàng đang sửa đã dùng trường của ngành khác (đổi ngành sau khi tạo hàng): vẫn hiện để sửa đúng — ngành chỉ
  /// quyết định form gọn cho hàng MỚI. Trước đây đổi Salon → Gym thì dịch vụ tính giờ / thời lượng / gói giờ cũ
  /// không thấy để sửa; đổi Spa → Karaoke thì gói 10 buổi không sửa được số buổi / hạn.
  bool _hadTimedMode = false;
  bool _hadDuration = false;
  bool _hadSessionPack = false;
  bool _hadTimePackage = false;
  bool get _isGymForm => _sellProfile == PosSellProfile.gym;
  /// Spa / salon / gym: dùng gói buổi / liệu trình / thẻ tập.
  bool get _usesSessionPacks =>
      _sellProfile == PosSellProfile.salon || _sellProfile == PosSellProfile.gym;
  PosServiceBillingMode _serviceBillingMode = PosServiceBillingMode.flat;
  late final TextEditingController _minBillMinutesCtrl;
  late final TextEditingController _billRoundMinutesCtrl;
  /// Khung giờ đặc biệt (JSON) — sửa trong PosTimedServiceSetup.
  String? _timeSurchargesJson;
  /// Tăng khi nạp lại dữ liệu hàng → dựng lại PosTimedServiceSetup (state nội bộ đọc từ controller lúc init).
  int _timedSetupEpoch = 0;
  late final TextEditingController _graceMinutesCtrl;
  late final TextEditingController _roundAfterMinutesCtrl;
  late final TextEditingController _defaultDurationMinutesCtrl;
  late final TextEditingController _sessionPackCountCtrl;
  late final TextEditingController _openingFeeCtrl;
  late final TextEditingController _openingMinutesCtrl;
  late final TextEditingController _sessionPackValidDaysCtrl;
  /// Gym: khung giờ tập của thẻ / gói (thẻ sáng, giờ thấp điểm).
  late final TextEditingController _gymHoursCtrl;
  late final TextEditingController _timePackageCtrl;
  late final TextEditingController _timeAlertCtrl;
  String? _overtimeProductId;
  String? _overtimeProductName;

  List<PosCatalogItem> _categories = [];
  List<PosCatalogItem> _brands = [];
  List<PosCatalogItem> _locations = [];
  List<PosCatalogItem> _suppliers = [];
  List<PosProductUnit> _units = [];
  final List<PosProductAttribute> _attributeValues = [];
  List<PosComboLine> _comboLines = [];
  List<PosComboLine> _recipeLines = [];
  /// Định lượng đang xem / sửa cho size nào: null = mọi size, «v:<biến thể>», «u:<đơn vị bán>».
  String? _recipeSizeKey;

  /// Size để khai định lượng riêng — ly L nhiều sữa hơn ly M: biến thể có thuộc tính (size) và đơn vị bán
  /// (cửa hàng hay khai size bằng đơn vị «L = 1 M» giá khác). Đơn vị chưa lưu (chưa có mã) chưa chọn được.
  List<({String key, String label})> get _recipeSizes => [
        for (final v in _variants.where((v) => v.isActive && variantHasRealAttributes(v)))
          (key: 'v:${v.id}', label: v.name.trim().isEmpty ? v.skuCode : v.name.trim()),
        for (final u in _units.where((u) => !u.isBaseUnit && u.isDirectSale && u.id.isNotEmpty))
          (key: 'u:${u.id}', label: u.unitName),
      ];

  String? _keyVariant(String? key) => key != null && key.startsWith('v:') ? key.substring(2) : null;
  String? _keyUnit(String? key) => key != null && key.startsWith('u:') ? key.substring(2) : null;
  List<PosProductVariant> _variants = [];

  /// Tồn của từng biến thể lúc mở form — gửi kèm khi lưu: máy chủ chỉ ghi tồn khi người dùng sửa số. Trước đây lưu form
  /// (đổi giá, tên…) ghi lại số tồn cũ trên form → đơn bán trong lúc mở form bị «hoàn kho» và sinh phiếu điều chỉnh.
  final Map<String, double> _variantLoadedQty = {};

  void _rememberVariantLoadedQty() {
    _variantLoadedQty
      ..clear()
      ..addEntries(_variants
          .where((v) => _isValidGuid(v.id))
          .map((v) => MapEntry(v.id, v.onHandQty)));
  }
  late PosProductType _productType;
  final List<_VariantAttrRow> _variantAttrs = [];
  bool _generatingVariants = false;
  Set<PosProductEditorSection> _editorSections = defaultPosProductEditorSections();
  /// Ngành chi tiết cửa hàng chọn cho form (null = chưa chọn, theo ngành bán).
  PosProductIndustryPreset? _formPreset;
  /// Bấm «Thêm mục» — hiện riêng lần nhập này, không đổi form của cửa hàng.
  final Set<PosProductEditorSection> _sessionSections = {};
  bool _editorPrefsLoaded = false;
  List<PosStorePrinter> _printers = [];
  String? _defaultPrinterId;
  String? _defaultPrinterName;
  bool _defaultPrinterTouched = false;

  PosProductType get _type => _productType;
  bool get _isGoods => _type == PosProductType.goods;
  bool get _isService => _type == PosProductType.service;
  bool get _isCombo => _type == PosProductType.combo;
  bool get _isMaterial => _type == PosProductType.material;
  bool get _isToppingType => _type == PosProductType.topping;
  bool get _tracksStock => _type.tracksInventory;
  // Gym: không định lượng NVL (không có bếp / pha chế).
  bool get _canHaveRecipe =>
      (!_isGymForm || _recipeLines.isNotEmpty) && (_isGoods || _isService || _isToppingType);
  String get _autoCodeHint => '${_type.codePrefix}00001…';
  bool get _isEditing => widget.product != null;

  /// «Bán số lẻ» (0,5 kg · 1,5 giờ · 2,3 m) cho mọi loại hàng — hàng hóa, NVL, topping, dịch vụ, combo.
  /// Trừ dịch vụ tính giờ (số giờ lẻ do đồng hồ tính) và gói buổi / thẻ tập (cấp buổi nguyên) — như API.
  bool get _decimalQtyApplies {
    if (_isService && _serviceBillingMode.isTimed) return false;
    if ((int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0) > 0) return false;
    return true;
  }

  bool get _showDecimalQtyChip =>
      _decimalQtyApplies && _showSection(PosProductEditorSection.decimalQty);
  bool get _hasVariants => _variants.isNotEmpty;
  bool get _usesSharedUnitStock =>
      _variants.isEmpty || _variants.every(variantIsBaseUnitOnly);
  bool get _canEditMainStock => !_hasVariants || _usesSharedUnitStock;

  String get _stockFieldLabel {
    if (!_hasVariants) return 'Tồn kho';
    if (_usesSharedUnitStock) {
      final unit = _unitCtrl.text.trim();
      return unit.isEmpty ? 'Tồn kho (đơn vị cơ bản)' : 'Tồn kho ($unit)';
    }
    return 'Tồn kho (tổng các loại)';
  }

  String get _stockFieldHint => _canEditMainStock
      ? 'Nhập theo đơn vị nhỏ nhất; ĐVT khác tự quy đổi khi hiển thị'
      : 'Sửa tồn từng biến thể ở bảng bên dưới hoặc dùng Nhập kho';
  bool get _isCopyFromTemplate =>
      widget.templateProduct != null && widget.product == null;

  String get _pageTitle {
    if (_isCopyFromTemplate) {
      return switch (_type) {
        PosProductType.goods => 'Thêm hàng hóa (sao chép)',
        PosProductType.service => 'Thêm dịch vụ (sao chép)',
        PosProductType.combo => 'Thêm combo (sao chép)',
        PosProductType.material => 'Thêm nguyên vật liệu (sao chép)',
        PosProductType.topping => 'Thêm topping (sao chép)',
      };
    }
    if (!_isEditing) {
      return switch (_type) {
        PosProductType.goods => 'Tạo hàng hóa',
        PosProductType.service => 'Tạo dịch vụ',
        PosProductType.combo => 'Tạo combo - đóng gói',
        PosProductType.material => 'Tạo nguyên vật liệu',
        PosProductType.topping => 'Tạo topping',
      };
    }
    return switch (_type) {
      PosProductType.goods => 'Sửa hàng hóa',
      PosProductType.service => 'Sửa dịch vụ',
      PosProductType.combo => 'Sửa combo',
      PosProductType.material => 'Sửa nguyên vật liệu',
      PosProductType.topping => 'Sửa topping',
    };
  }

  List<String> get _tabLabels => _showSection(PosProductEditorSection.description)
      ? const ['Thông tin', 'Mô tả']
      : const ['Thông tin'];

  bool _showSection(PosProductEditorSection section) {
    if (_editorSections.contains(section) || _sessionSections.contains(section)) return true;
    return _sectionForcedByProduct(section);
  }

  /// Khi sửa hàng đã có dữ liệu nâng cao — vẫn hiện mục đó dù prefs tắt.
  bool _sectionForcedByProduct(PosProductEditorSection section) {
    switch (section) {
      case PosProductEditorSection.codes:
        return _codeCtrl.text.trim().isNotEmpty ||
            _barcodeCtrl.text.trim().isNotEmpty;
      case PosProductEditorSection.brand:
        return _brandId != null && _brandId!.isNotEmpty;
      case PosProductEditorSection.supplier:
        return _supplierId != null && _supplierId!.isNotEmpty;
      case PosProductEditorSection.vat:
        return _vatExempt || (_vatRate > 0 && _vatRate != 8);
      case PosProductEditorSection.warranty:
        return _warrantyMonthsCtrl.text.trim().isNotEmpty;
      case PosProductEditorSection.serial:
        return _requiresSerial;
      case PosProductEditorSection.expiry:
        return _trackExpiry;
      case PosProductEditorSection.decimalQty:
        return _allowDecimalQty || _scalePluCtrl.text.trim().isNotEmpty;
      case PosProductEditorSection.sizeMadeToOrder:
        return _allowAreaQty || _madeToOrder;
      case PosProductEditorSection.packageSize:
        return _lengthCtrl.text.trim().isNotEmpty ||
            _widthCtrl.text.trim().isNotEmpty ||
            _heightCtrl.text.trim().isNotEmpty;
      case PosProductEditorSection.recipe:
        return _recipeLines.isNotEmpty;
      case PosProductEditorSection.kitchenPrinter:
        return (_defaultPrinterId ?? '').isNotEmpty;
      case PosProductEditorSection.loyalty:
        return _loyaltyPercentValue != null;
      case PosProductEditorSection.stockLimits:
        final min = double.tryParse(_minStockCtrl.text.trim()) ?? 0;
        final max = double.tryParse(_maxStockCtrl.text.trim()) ?? 0;
        return min > 0 || (max > 0 && max < 999999999);
      case PosProductEditorSection.locationWeight:
        return (_locationId != null && _locationId!.isNotEmpty) ||
            _weightCtrl.text.trim().isNotEmpty;
      case PosProductEditorSection.unitsVariants:
        return _units.any((u) => !u.isBaseUnit) ||
            _variants.isNotEmpty ||
            _attributeValues.isNotEmpty ||
            _variantAttrs.isNotEmpty;
      case PosProductEditorSection.serviceBilling:
        return _serviceBillingMode != PosServiceBillingMode.flat ||
            (int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0) > 0 ||
            _defaultDurationMinutesCtrl.text.trim().isNotEmpty ||
            _openingFeeCtrl.text.trim().isNotEmpty ||
            _openingMinutesCtrl.text.trim().isNotEmpty ||
            _sessionPackValidDaysCtrl.text.trim().isNotEmpty ||
            _timePackageCtrl.text.trim().isNotEmpty;
      case PosProductEditorSection.staffCommission:
        return _commissionMode != 'None';
      case PosProductEditorSection.description:
        return _descCtrl.text.trim().isNotEmpty || _saleQuickNotes.isNotEmpty;
    }
  }

  /// Mục có nghĩa với loại hàng đang mở — «Thêm mục» chỉ liệt kê các mục này.
  bool _sectionApplies(PosProductEditorSection s) => switch (s) {
        PosProductEditorSection.codes ||
        PosProductEditorSection.vat ||
        PosProductEditorSection.description => true,
        PosProductEditorSection.brand => !_isCombo,
        PosProductEditorSection.supplier ||
        PosProductEditorSection.warranty ||
        PosProductEditorSection.serial ||
        PosProductEditorSection.expiry => _isGoods,
        PosProductEditorSection.decimalQty => _decimalQtyApplies,
        PosProductEditorSection.sizeMadeToOrder => _isGoods && (!_isGymForm || _madeToOrder),
        PosProductEditorSection.stockLimits || PosProductEditorSection.packageSize => _tracksStock,
        PosProductEditorSection.locationWeight => _tracksStock || _isCombo,
        // Combo không có size / ĐVT quy đổi (API chỉ cho hàng hóa + dịch vụ) — trước form combo
        // vẫn hiện mục này rồi lưu xong là mất.
        PosProductEditorSection.unitsVariants => _isGoods || _isService,
        PosProductEditorSection.staffCommission => _isGoods || _isService || _isCombo,
        PosProductEditorSection.recipe => _canHaveRecipe,
        PosProductEditorSection.kitchenPrinter => !_isMaterial,
        PosProductEditorSection.serviceBilling => _isService,
        PosProductEditorSection.loyalty => !_isMaterial && !_isToppingType,
      };

  /// Vừa biết ngành của cửa hàng: đổi đơn vị điền sẵn của hàng mới, đơn vị người dùng đã chọn thì giữ.
  void _fillDefaultUnit() {
    final before = _autoUnit;
    _autoUnit = posDefaultUnitName(_sellProfile, _type);
    if (_isEditing || _isCopyFromTemplate || _unitCtrl.text.trim() != before) return;
    final clean = !_isDirty;
    _unitCtrl.text = _autoUnit;
    if (clean && _cleanSig != null) _cleanSig = _formSig(); // không hỏi «chưa lưu» vì chữ app tự điền
  }

  /// Hàng gym tạo trước khi có ĐVT mặc định «Thẻ» / «Gói» còn «Cái» → đề xuất lại, Lưu là cập nhật.
  /// Gọi cả lúc biết ngành và lúc nạp xong dữ liệu hàng (hai việc chạy song song, không biết cái nào xong trước).
  void _suggestGymUnit() {
    if (_sellProfile != PosSellProfile.gym || _unitCtrl.text.trim() != 'Cái') return;
    final packs = int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0;
    if (packs > 0) _unitCtrl.text = packs >= 9999 ? 'Thẻ' : 'Gói';
  }

  Future<void> _loadEditorSectionPrefs() async {
    // Chưa tùy chỉnh → bộ mục gợi ý theo ngành của cửa hàng (bán lẻ: mã vạch, ĐVT, NCC…; spa: gói buổi, hoa hồng…).
    // Luôn đọc ngành bán để ẩn ô không hợp ngành (gói buổi/thẻ tập chỉ cho spa/gym).
    var profile = PosSellProfile.retail;
    PosProductFormLayout? storeLayout;
    try {
      final res = await _api.getPosSellSettings();
      if (res['isSuccess'] == true && res['data'] is Map) {
        final dto = PosStoreSellSettingsDto.fromJson(Map<String, dynamic>.from(res['data'] as Map));
        profile = dto.sellProfile;
        storeLayout = PosProductFormLayout.fromExtraJson(dto.extraJson);
      }
    } catch (_) {}
    posProductEditorProfile = profile;
    // Ưu tiên form cửa hàng đã chỉnh (chung mọi máy) → tùy chọn cũ trên máy → bộ mục theo ngành.
    var sections = storeLayout?.sections ?? await loadSavedPosProductEditorSections();
    sections ??= {...PosProductIndustryPreset.forProfile(profile).sections};
    if (!mounted) return;
    final resolved = sections;
    setState(() {
      _sellProfile = profile;
      _formPreset = storeLayout?.preset;
      _editorSections = resolved;
      _editorPrefsLoaded = true;
      _fillDefaultUnit();
      _suggestGymUnit();
      if (_isService) _defaultTimedForRoomProfile();
      // Tạo topping mới (không phải sao chép): quán FnB mặc định không quản lý tồn.
      if (widget.product == null && widget.templateProduct == null && _isToppingType) {
        _toppingTrackStock = !profile.usesFnbItemTypes;
      }
      _syncTabController();
    });
  }

  /// Karaoke / bi-a / phòng giờ: dịch vụ mới mặc định «tính theo thời gian sử dụng», block 15 phút (như POS365).
  void _defaultTimedForRoomProfile() {
    if (_isEditing ||
        _sellProfile != PosSellProfile.roomHourly ||
        _serviceBillingMode != PosServiceBillingMode.flat) {
      return;
    }
    _serviceBillingMode = PosServiceBillingMode.perHour;
    if (_billRoundMinutesCtrl.text.trim().isEmpty) {
      _billRoundMinutesCtrl.text = '${PosTimedServiceSetup.defaultBlockMinutes}';
    }
  }

  void _syncTabController() {
    final labels = _tabLabels;
    final idx = _tabs.index.clamp(0, labels.length - 1);
    if (_tabs.length != labels.length) {
      // Thanh tab khung hình hiện tại còn giữ controller cũ — hủy sau khung hình,
      // hủy ngay thì báo «TabController was used after being disposed» (vd ngành khách sạn có tab Mô tả).
      final old = _tabs;
      _tabs = TabController(length: labels.length, vsync: this, initialIndex: idx);
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  Future<void> _openEditorSectionsSettings() async {
    final result = await showPosProductEditorSectionsDialog(
      context,
      initial: {..._editorSections, ..._sessionSections},
      preset: _formPreset ?? PosProductIndustryPreset.forProfile(_sellProfile),
    );
    if (result == null || !mounted) return;
    setState(() {
      _editorSections = result.sections;
      _formPreset = result.preset;
      _sessionSections.clear();
      _syncTabController();
    });
    await savePosProductEditorSections(result.sections);
    final res = await _api.savePosProductFormLayout(
      preset: result.preset?.name,
      sections: [for (final x in result.sections) x.name],
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã lưu form hàng hóa',
        message: tr('Áp dụng cho mọi máy của cửa hàng.'),
      );
    } else {
      NotificationOverlayManager().showWarning(
        title: 'Chỉ lưu trên máy này',
        message: tr('Chưa lưu được cho cả cửa hàng: ${res['message'] ?? 'mất kết nối'}'),
      );
    }
  }

  Future<void> _loadPrinters() async {
    try {
      final res = await _api.getPosStorePrinters();
      if (!mounted || res['isSuccess'] != true) return;
      final raw = res['data'];
      final list = raw is List
          ? raw
          : (raw is Map && raw['items'] is List ? raw['items'] as List : const []);
      setState(() {
        _printers = list
            .whereType<Map>()
            .map((e) => PosStorePrinter.fromJson(Map<String, dynamic>.from(e)))
            .where((p) => p.id.isNotEmpty && p.isActive && !p.isLabelPrinter)
            .toList();
      });
    } catch (_) {}
  }

  /// Món in phiếu bếp ở máy nào — trước chỉ gán được ở màn «Gán món cho máy in».
  Widget _kitchenPrinterSection() {
    if (!_sectionApplies(PosProductEditorSection.kitchenPrinter) ||
        !_showSection(PosProductEditorSection.kitchenPrinter)) {
      return const SizedBox.shrink();
    }
    final cur = _defaultPrinterId;
    final known = cur == null || _printers.any((p) => p.id == cur);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: DropdownButtonFormField<String?>(
        value: cur,
        isExpanded: true,
        decoration: PosTheme.inputDecoration(label: 'Máy in bếp của món'),
        items: [
          DropdownMenuItem<String?>(
            value: null,
            child: Text(tr('Không gán — theo thiết lập máy in chung'), overflow: TextOverflow.ellipsis),
          ),
          for (final p in _printers)
            DropdownMenuItem<String?>(value: p.id, child: Text(p.name, overflow: TextOverflow.ellipsis)),
          if (!known)
            DropdownMenuItem<String?>(
              value: cur,
              child: Text(_defaultPrinterName ?? tr('Máy in đã gỡ'), overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (v) => setState(() {
          _defaultPrinterId = v;
          _defaultPrinterTouched = true;
        }),
      ),
    );
  }

  /// Cuối form: «Thêm mục» liệt kê mục đang ẩn mà loại hàng này dùng được — bấm là hiện ngay
  /// cho lần nhập này. Muốn luôn hiện cho cả cửa hàng: «Tùy chỉnh form».
  Widget _addSectionButton() {
    if (!_editorPrefsLoaded) return const SizedBox.shrink();
    final hidden = [
      for (final x in PosProductEditorSection.values)
        if (_sectionApplies(x) && !_showSection(x)) x,
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (hidden.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () => _pickHiddenSection(hidden),
              icon: const Icon(Icons.add, size: 18),
              label: Text('${tr('Thêm mục')} (${hidden.length})'),
            ),
          TextButton.icon(
            onPressed: _saving ? null : _openEditorSectionsSettings,
            icon: const Icon(Icons.tune, size: 18),
            label: Text(tr('Tùy chỉnh form')),
          ),
        ],
      ),
    );
  }

  Future<void> _pickHiddenSection(List<PosProductEditorSection> hidden) async {
    final picked = await showModalBottomSheet<PosProductEditorSection>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text(tr('Thêm mục vào form'),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(tr('Chỉ hiện cho lần nhập này. Muốn luôn hiện: «Tùy chỉnh form».'),
                    style: const TextStyle(fontSize: 12, color: Colors.black54)),
              ),
              for (final x in hidden)
                ListTile(
                  leading: const Icon(Icons.add_circle_outline, color: PosTheme.kiotBlue),
                  title: Text(tr(x.label)),
                  onTap: () => Navigator.pop(ctx, x),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _sessionSections.add(picked);
      _syncTabController();
    });
  }

  double get _comboComponentsSum => _comboLines.fold(
        0.0,
        (s, c) => s + c.componentBasePrice * c.qty,
      );

  @override
  void initState() {
    super.initState();
    widget.handle?.isDirty = () => _isDirty;
    _productType = widget.product?.productType ??
        widget.templateProduct?.productType ??
        widget.productType;
    final p = widget.product ?? widget.templateProduct;
    // Phải tạo trước TabController: _tabLabels → _showSection(description)
    // đọc _descCtrl / _saleQuickNotes.
    _descCtrl = TextEditingController(text: p?.description ?? '');
    _saleQuickNotes = List<String>.from(p?.saleQuickNotes ?? const []);
    // Cờ «hàng tùy chọn thêm» theo loại hàng: máy chủ ép IsTopping=false cho hàng hóa / dịch vụ / combo, nên dữ liệu
    // cũ isTopping=true trên các loại đó không được ẩn mục «Cho phép tùy chọn thêm» (lưu là xóa cấu hình tùy chọn).
    _isTopping = _isToppingType;
    _allowToppings = p?.allowToppings ?? false;
    _autoOpenToppingPopup = p?.autoOpenToppingPopup ?? true;
    _showComboComponentsOnSell = p?.showComboComponentsOnSell ?? false;
    _comboTrackStock = p?.comboTrackStock ?? false;
    _toppingTrackStock = p?.toppingTrackStock ?? true;
    _commissionMode = p?.commissionMode ?? 'None';
    _defaultPrinterId = p?.defaultPrinterId;
    _defaultPrinterName = p?.defaultPrinterName;
    _commissionPerSession = p?.commissionPerSession ?? false;
    _sellerCommissionCtrl.text =
        (p?.sellerCommissionPercent ?? 0) > 0 ? _fmtSellerPct(p!.sellerCommissionPercent) : '';
    _loyaltyPercentCtrl = TextEditingController(text: _fmtPercent(p?.loyaltyPercent));
    _commissionPercentCtrl = TextEditingController(
        text: formatViDecimalInput(p?.commissionPercent ?? 0));
    _commissionFixedCtrl = TextEditingController(
        text: _fmtInputMoney(p?.commissionFixed ?? 0));
    _toppingOptions = List<PosProductToppingOption>.from(p?.toppingOptions ?? const []);
    _toppingGroupIds = List<String>.from(p?.toppingGroupIds ?? const []);
    unawaited(_loadToppingGroups());
    _tabs = TabController(length: _tabLabels.length, vsync: this);
    final copyName = p != null && _isCopyFromTemplate
        ? (p.name.trim().endsWith('(bản sao)')
            ? p.name.trim()
            : '${p.name.trim()} (bản sao)')
        : (p?.name ?? '');
    _codeCtrl = TextEditingController(
        text: _isCopyFromTemplate ? '' : (p?.productCode ?? ''));
    _barcodeCtrl = TextEditingController(
        text: _isCopyFromTemplate ? '' : (p?.barcode ?? ''));
    _nameCtrl = TextEditingController(text: copyName);
    _costCtrl = TextEditingController(
        text: _fmtInputMoney(p?.costPrice ?? 0));
    _priceCtrl = TextEditingController(
        text: _fmtInputMoney(p?.basePrice ?? 0));
    _stockCtrl = TextEditingController(
        text: p != null ? formatViDecimalInput(p.onHandQty) : '0');
    _stockLoadedQty = _parseNum(_stockCtrl.text);
    _minStockCtrl = TextEditingController(
        text: p != null ? formatViDecimalInput(p.minStockQty) : '0');
    _maxStockCtrl = TextEditingController(
        text: p != null
            ? formatViDecimalInput(p.maxStockQty)
            : (_tracksStock ? '999999999' : '0'));
    _weightCtrl = TextEditingController(
        text: formatViDecimalInput(p?.weight));
    _lengthCtrl = TextEditingController(
        text: formatViDecimalInput(p?.lengthCm));
    _widthCtrl = TextEditingController(
        text: formatViDecimalInput(p?.widthCm));
    _heightCtrl = TextEditingController(
        text: formatViDecimalInput(p?.heightCm));
    _autoUnit = posDefaultUnitName(PosSellSettingsHelper.lastProfile, _type);
    _unitCtrl = TextEditingController(text: p?.baseUnitName ?? _autoUnit);
    _categoryId = p?.categoryId;
    _brandId = p?.brandId;
    _locationId = p?.storageLocationId;
    _supplierId = p?.supplierId;
    _directSale = p?.isDirectSale ?? (!_isMaterial && !_isToppingType);
    _weightUnit = p?.weightUnit ?? 'g';
    _vatRate = p?.vatExempt == true ? 0 : (p?.vatRate ?? 8);
    _vatExempt = p?.vatExempt ?? false;
    _warrantyMonthsCtrl = TextEditingController(
      text: p?.warrantyMonths != null && p!.warrantyMonths! > 0
          ? '${p.warrantyMonths}'
          : '',
    );
    _requiresSerial = p?.requiresSerial ?? false;
    _allowDecimalQty = p?.allowDecimalQty ?? false;
    _loadAreaAxes(p);
    _madeToOrder = p?.isMadeToOrder ?? false;
    _priceByArea = p?.priceByArea ?? false;
    _minPerSetCtrl = TextEditingController(
      text: (p?.minPricePerSet ?? 0) > 0 ? _fmtInputMoney(p!.minPricePerSet!) : '',
    );
    _trackExpiry = p?.trackExpiry ?? false;
    _scalePluCtrl = TextEditingController(text: p?.scalePlu ?? '');
    _packShelfLifeCtrl = TextEditingController(
        text: (p?.packShelfLifeDays ?? 0) > 0 ? '${p!.packShelfLifeDays}' : '');
    _expiryWarningDaysCtrl = TextEditingController(
      text: '${p?.expiryWarningDays ?? 30}',
    );
    _serviceBillingMode = PosServiceBillingMode.parse(p?.serviceBillingMode);
    _timeSurchargesJson = p?.timeSurchargesJson;
    _minBillMinutesCtrl = TextEditingController(
      text: p?.minBillMinutes != null ? '${p!.minBillMinutes}' : '',
    );
    _billRoundMinutesCtrl = TextEditingController(
      text: p?.billRoundMinutes != null ? '${p!.billRoundMinutes}' : '',
    );
    _graceMinutesCtrl = TextEditingController(
      text: p?.graceMinutes != null ? '${p!.graceMinutes}' : '',
    );
    _roundAfterMinutesCtrl = TextEditingController(
      text: p?.roundAfterMinutes != null ? '${p!.roundAfterMinutes}' : '',
    );
    _defaultDurationMinutesCtrl = TextEditingController(
      text: p?.defaultDurationMinutes != null
          ? '${p!.defaultDurationMinutes}'
          : '',
    );
    _sessionPackCountCtrl = TextEditingController(
      text: (p?.sessionPackCount ?? 0) > 0 ? '${p!.sessionPackCount}' : '',
    );
    _openingFeeCtrl = TextEditingController(
      text: (p?.openingFee ?? 0) > 0 ? _fmtInputMoney(p!.openingFee) : '',
    );
    _openingMinutesCtrl = TextEditingController(
      text: (p?.openingMinutes ?? 0) > 0 ? '${p!.openingMinutes}' : '',
    );
    _timePackageCtrl = TextEditingController(
        text: (p?.timePackageMinutes ?? 0) > 0 ? '${p!.timePackageMinutes}' : '');
    _hadTimedMode = PosServiceBillingMode.parse(p?.serviceBillingMode).isTimed;
    _hadDuration = (p?.defaultDurationMinutes ?? 0) > 0;
    _hadSessionPack = (p?.sessionPackCount ?? 0) > 0;
    _hadTimePackage = (p?.timePackageMinutes ?? 0) > 0;
    _timeAlertCtrl = TextEditingController(text: '${p?.timeAlertBeforeMinutes ?? 5}');
    _overtimeProductId = p?.overtimeProductId;
    if (_overtimeProductId != null) {
      unawaited(ApiService().getPosProduct(_overtimeProductId!).then((r) {
        if (!mounted || r['data'] is! Map) return;
        setState(() => _overtimeProductName = '${(r['data'] as Map)['name'] ?? ''}');
      }));
    }
    _gymHoursCtrl = TextEditingController(text: p?.gymAccessHours ?? '');
    _sessionPackValidDaysCtrl = TextEditingController(
      text: (p?.sessionPackValidDays ?? 0) > 0
          ? '${p!.sessionPackValidDays}'
          : '',
    );
    _imagePreviewUrl = p?.imageUrl;
    _imageStamp = p?.updatedAt;
    if (p?.units != null) _units = List.from(p!.units!);
    if (p?.attributes != null) _attributeValues.addAll(p!.attributes!);
    unawaited(_loadEditorSectionPrefs());
    unawaited(_loadPrinters());
    hidePosSoftKeyboard();
    _initData();
  }

  Future<void> _initData() async {
    final templateId = widget.templateProduct?.id;
    await Future.wait([
      _loadCatalogs(),
      if (_isEditing) _loadProductDetail(widget.product!.id),
      if (_isCopyFromTemplate && templateId != null)
        _loadTemplateExtras(templateId),
    ]);
    if (mounted) {
      setState(() {
        _loading = false;
        _syncTabController();
      });
      _cleanSig = _formSig();
      hidePosSoftKeyboard();
    }
    if (mounted && widget.openUnitSetup && _isGoods) {
      await _openUnitAttributeSetup(addMore: widget.unitSetupAddMore);
    }
  }

  /// Nạp đơn vị, thuộc tính, thành phần combo từ sản phẩm nguồn khi sao chép.
  Future<void> _loadTemplateExtras(String sourceId) async {
    final res = await _api.getPosProduct(sourceId);
    if (!mounted || res['isSuccess'] != true) return;
    final data = PosProduct.fromJson(res['data'] as Map<String, dynamic>);
    setState(() {
      // Sao chép: ĐVT phụ là ĐVT MỚI của hàng mới — bỏ id của hàng gốc (trước đây gửi id gốc → 404 «Lưu chưa
      // hoàn tất», mỗi lần bấm Lưu lại đẻ thêm một bản sao) và bỏ mã vạch riêng (không trùng mã thùng hàng gốc).
      if (data.units != null) {
        _units = data.units!
            .map((u) => u.isBaseUnit
                ? u
                : PosProductUnit(
                    id: '',
                    unitName: u.unitName,
                    conversionRate: u.conversionRate,
                    basePrice: u.basePrice,
                    isDirectSale: u.isDirectSale,
                  ))
            .toList();
      }
      _attributeValues
        ..clear()
        ..addAll(data.attributes ?? []);
      _supplierId = data.supplierId ?? _supplierId;
      _imagePreviewUrl = data.imageUrl ?? _imagePreviewUrl;
      _imageStamp = data.updatedAt ?? _imageStamp;
    });
    if (_isCombo) {
      final comboRes = await _api.getPosComboLines(sourceId);
      if (mounted && comboRes['isSuccess'] == true && comboRes['data'] is List) {
        setState(() {
          _comboLines = (comboRes['data'] as List)
              .map((e) => PosComboLine.fromJson(e as Map<String, dynamic>))
              .toList();
        });
      }
    } else {
      await _loadRecipeLines(sourceId);
    }
  }

  Future<void> _loadCatalogs() async {
    final results = await Future.wait([
      _api.getPosProductCategories(),
      _api.getPosProductBrands(),
      _api.getPosStorageLocations(),
      _api.getPosSuppliers(),
    ]);
    if (!mounted) return;
    if (results[0]['isSuccess'] == true && results[0]['data'] is List) {
      _categories = (results[0]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (results[1]['isSuccess'] == true && results[1]['data'] is List) {
      _brands = (results[1]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (results[2]['isSuccess'] == true && results[2]['data'] is List) {
      _locations = (results[2]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (results[3]['isSuccess'] == true && results[3]['data'] is List) {
      _suppliers = (results[3]['data'] as List)
          .map((e) => PosCatalogItem.fromJson(e as Map<String, dynamic>))
          .toList();
    }
  }

  Future<void> _loadProductDetail(String id) async {
    final res = await _api.getPosProduct(id);
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      _detailLoadFailed = true;
      return;
    }
    final data = PosProduct.fromJson(res['data'] as Map<String, dynamic>);
    setState(() {
      _productType = data.productType;
      if (_loading) {
        _nameCtrl.text = data.name;
        _codeCtrl.text = data.productCode;
        _barcodeCtrl.text = data.barcode ?? '';
      }
      _categoryId = data.categoryId;
      _brandId = data.brandId;
      _locationId = data.storageLocationId;
      if (data.units != null) _units = List.from(data.units!);
      _attributeValues
        ..clear()
        ..addAll(data.attributes ?? []);
      _syncVariantAttrsFromProductAttributes();
      _supplierId = data.supplierId;
      _saleQuickNotes = List<String>.from(data.saleQuickNotes);
      _unitCtrl.text =
          data.baseUnitName.trim().isEmpty ? _autoUnit : data.baseUnitName.trim();
      final baseFromUnits = data.units
          ?.where((u) => u.isBaseUnit)
          .map((u) => u.unitName.trim())
          .where((n) => n.isNotEmpty)
          .firstOrNull;
      if (baseFromUnits != null) {
        _unitCtrl.text = baseFromUnits;
      }
      _isTopping = _isToppingType;
      _allowToppings = data.allowToppings;
      if (!_defaultPrinterTouched) {
        _defaultPrinterId = data.defaultPrinterId;
        _defaultPrinterName = data.defaultPrinterName;
      }
      _autoOpenToppingPopup = data.autoOpenToppingPopup;
      _showComboComponentsOnSell = data.showComboComponentsOnSell;
      _comboTrackStock = data.comboTrackStock;
      _toppingTrackStock = data.toppingTrackStock;
      _commissionMode = data.commissionMode;
      _commissionPerSession = data.commissionPerSession;
      _sellerCommissionCtrl.text =
          data.sellerCommissionPercent > 0 ? _fmtSellerPct(data.sellerCommissionPercent) : '';
      _commissionPercentCtrl.text = formatViDecimalInput(data.commissionPercent);
      _loyaltyPercentCtrl.text = _fmtPercent(data.loyaltyPercent);
      _commissionFixedCtrl.text = _fmtInputMoney(data.commissionFixed);
      _toppingOptions =
          List<PosProductToppingOption>.from(data.toppingOptions);
      _toppingGroupIds = List<String>.from(data.toppingGroupIds);
      _vatRate = data.vatExempt ? 0 : data.vatRate;
      _vatExempt = data.vatExempt;
      _warrantyMonthsCtrl.text =
          data.warrantyMonths != null && data.warrantyMonths! > 0
              ? '${data.warrantyMonths}'
              : '';
      _requiresSerial = data.requiresSerial;
      _allowDecimalQty = data.allowDecimalQty;
      _loadAreaAxes(data);
      _madeToOrder = data.isMadeToOrder;
      _priceByArea = data.priceByArea;
      _minPerSetCtrl.text = (data.minPricePerSet ?? 0) > 0
          ? _fmtInputMoney(data.minPricePerSet!)
          : '';
      _trackExpiry = data.trackExpiry;
      _expiryWarningDaysCtrl.text = '${data.expiryWarningDays}';
      _scalePluCtrl.text = data.scalePlu ?? '';
      _packShelfLifeCtrl.text =
          (data.packShelfLifeDays ?? 0) > 0 ? '${data.packShelfLifeDays}' : '';
      _serviceBillingMode =
          PosServiceBillingMode.parse(data.serviceBillingMode);
      _timeSurchargesJson = data.timeSurchargesJson;
      _timedSetupEpoch++;
      _minBillMinutesCtrl.text =
          data.minBillMinutes != null ? '${data.minBillMinutes}' : '';
      _billRoundMinutesCtrl.text =
          data.billRoundMinutes != null ? '${data.billRoundMinutes}' : '';
      _graceMinutesCtrl.text =
          data.graceMinutes != null ? '${data.graceMinutes}' : '';
      _roundAfterMinutesCtrl.text =
          data.roundAfterMinutes != null ? '${data.roundAfterMinutes}' : '';
      _defaultDurationMinutesCtrl.text = data.defaultDurationMinutes != null
          ? '${data.defaultDurationMinutes}'
          : '';
      _sessionPackCountCtrl.text =
          data.sessionPackCount > 0 ? '${data.sessionPackCount}' : '';
      _hadTimedMode = PosServiceBillingMode.parse(data.serviceBillingMode).isTimed;
      _hadDuration = (data.defaultDurationMinutes ?? 0) > 0;
      _hadSessionPack = data.sessionPackCount > 0;
      _hadTimePackage = data.timePackageMinutes > 0;
      _openingFeeCtrl.text =
          data.openingFee > 0 ? _fmtInputMoney(data.openingFee) : '';
      _openingMinutesCtrl.text =
          (data.openingMinutes ?? 0) > 0 ? '${data.openingMinutes}' : '';
      _sessionPackValidDaysCtrl.text = data.sessionPackValidDays > 0
          ? '${data.sessionPackValidDays}'
          : '';
      _gymHoursCtrl.text = data.gymAccessHours ?? '';
      _suggestGymUnit(); // sau khi đã có số buổi
    });
    if (_isCombo) {
      final comboRes = await _api.getPosComboLines(id);
      if (mounted && comboRes['isSuccess'] == true && comboRes['data'] is List) {
        setState(() {
          _comboLines = (comboRes['data'] as List)
              .map((e) => PosComboLine.fromJson(e as Map<String, dynamic>))
              .toList();
        });
      }
    } else {
      await _loadRecipeLines(id);
    }
    // Dịch vụ cũng có size (cà phê đen S/M/L…) — trước chỉ hàng hóa mới nạp / lưu biến thể
    // nên form dịch vụ cho nhập thuộc tính rồi lưu xong là mất, bán không chọn được size.
    if (_isGoods || _isService) {
      await _loadVariants(id);
    }
  }

  Future<void> _loadVariants(String productId, {bool rebuildAttrs = true}) async {
    final res = await _api.getPosProductVariants(productId);
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! List) {
      _detailLoadFailed = true;
      return;
    }
    setState(() {
      _variants = (res['data'] as List)
          .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
          .toList();
      _rememberVariantLoadedQty();
      if (rebuildAttrs && _variantAttrs.isEmpty) {
        _rebuildVariantAttrsFromVariants();
      }
      if (_variants.isNotEmpty && !_usesSharedUnitStock) {
        final sum = _variants.fold(0.0, (s, v) => s + v.onHandQty);
        _stockCtrl.text = formatViDecimalInput(sum);
        _stockLoadedQty = _parseNum(_stockCtrl.text);
      }
    });
  }

  /// Nạp dòng thuộc tính từ schema đã lưu (1 value = "a, b, c" trên API).
  void _syncVariantAttrsFromProductAttributes() {
    if (_attributeValues.isEmpty) return;
    final grouped = <String, _VariantAttrRow>{};
    for (final a in _attributeValues) {
      final name = a.attributeName.trim();
      if (name.isEmpty) continue;
      final row = grouped.putIfAbsent(name, () {
        final r = _VariantAttrRow();
        r.attributeId = a.attributeId;
        r.attributeName = name;
        return r;
      });
      final parts = a.value
          .split(RegExp(r'[,;]'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty);
      final existing = row.valuesText
          .split(RegExp(r'[,;]'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toSet();
      existing.addAll(parts);
      row.valuesText = existing.join(', ');
    }
    if (grouped.isEmpty) return;
    _variantAttrs
      ..clear()
      ..addAll(grouped.values);
  }

  bool _isValidGuid(String? id) {
    if (id == null || id.isEmpty) return false;
    return RegExp(
            r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
        .hasMatch(id);
  }

  String? _guidOrNull(String? id) => _isValidGuid(id) ? id : null;

  /// Khôi phục dòng thuộc tính từ attributeJson của biến thể (sau reload/F5).
  void _rebuildVariantAttrsFromVariants() {
    if (_variants.isEmpty) return;
    final grouped = <String, Set<String>>{};
    for (final v in _variants) {
      final raw = v.attributeJson;
      if (raw == null || raw.isEmpty) continue;
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        for (final e in map.entries) {
          if (e.key.startsWith('_')) continue;
          final val = '${e.value}'.trim();
          if (val.isEmpty) continue;
          grouped.putIfAbsent(e.key, () => {}).add(val);
        }
      } catch (_) {}
    }
    if (grouped.isEmpty) return;
    _variantAttrs
      ..clear()
      ..addAll(grouped.entries.map((e) {
        final row = _VariantAttrRow();
        row.attributeName = e.key;
        row.valuesText = e.value.join(', ');
        return row;
      }));
  }

  /// Ghi đơn vị quy đổi + biến thể lên server (dùng cho cả tạo mới và sửa).
  Future<String?> _syncGoodsUnitsAndVariants(String productId) async {
    final existingRes = await _api.getPosProductUnits(productId);
    // Không đọc được ĐVT đang có: dừng — đoán sai sẽ tạo trùng hoặc xóa nhầm ĐVT.
    if (existingRes['isSuccess'] != true || existingRes['data'] is! List) {
      return existingRes['message']?.toString() ?? 'Không tải được đơn vị quy đổi hiện có — thử lưu lại';
    }
    final existing = <String, PosProductUnit>{};
    for (final e in existingRes['data'] as List) {
      final u = PosProductUnit.fromJson(e as Map<String, dynamic>);
      if (!u.isBaseUnit) existing[u.id] = u;
    }

    final keepIds = <String>{};
    final saved = <PosProductUnit>[];
    for (final u in _units) {
      if (u.isBaseUnit) {
        saved.add(u);
        continue;
      }
      final body = u.toUpsertJson();
      // Chỉ «sửa» ĐVT thật sự thuộc hàng này; id lạ (sao chép từ hàng khác, «Lưu & tạo thêm») → tạo mới.
      if (u.id.isNotEmpty && existing.containsKey(u.id)) {
        keepIds.add(u.id);
        final res = await _api.updatePosProductUnit(productId, u.id, body);
        if (res['isSuccess'] != true) {
          return res['message']?.toString() ?? 'Lưu đơn vị quy đổi thất bại';
        }
        saved.add(u);
      } else {
        final res = await _api.createPosProductUnit(productId, body);
        if (res['isSuccess'] != true) {
          return res['message']?.toString() ?? 'Tạo đơn vị quy đổi thất bại';
        }
        final newId = (res['data'] as Map?)?['id']?.toString();
        if (newId != null && newId.isNotEmpty) {
          keepIds.add(newId);
          // Ghi id mới vào form: bấm Lưu lại (sau lỗi bước sau) thì sửa, không tạo trùng.
          saved.add(PosProductUnit(
            id: newId,
            unitName: u.unitName,
            conversionRate: u.conversionRate,
            basePrice: u.basePrice,
            isDirectSale: u.isDirectSale,
            isBaseUnit: false,
            barcode: u.barcode,
          ));
        } else {
          saved.add(u);
        }
      }
    }
    _units = saved;
    for (final e in existing.entries) {
      if (!keepIds.contains(e.key)) {
        // Máy chủ từ chối xóa ĐVT còn trên đơn chưa thanh toán → báo, không báo «Đã lưu».
        final del = await _api.deletePosProductUnit(productId, e.key);
        if (del['isSuccess'] != true) {
          invalidatePosConversionUnits(productId);
          return del['message']?.toString() ?? 'Xóa đơn vị «${e.value.unitName}» thất bại';
        }
      }
    }
    invalidatePosConversionUnits(productId);

    final syncVariants = _variants
        .map((v) => {
              if (_isValidGuid(v.id)) 'id': v.id,
              ...v.toUpsertJson(),
              'onHandQty': v.onHandQty,
              if (_variantLoadedQty.containsKey(v.id))
                'originalOnHandQty': _variantLoadedQty[v.id],
            })
        .toList();
    final syncRes =
        await _api.syncPosProductVariants(productId, syncVariants);
    if (syncRes['isSuccess'] != true) {
      return syncRes['message']?.toString() ?? 'Lưu biến thể thất bại';
    }
    if (syncRes['data'] is List) {
      _variants = (syncRes['data'] as List)
          .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
          .toList();
      _rememberVariantLoadedQty();
    }
    return null;
  }

  InputDecoration _barcodeInputDecoration({String hint = 'Nhập mã vạch'}) {
    return posBarcodeScanDecoration(
      PosTheme.inputDecoration(label: 'Mã vạch', hint: hint),
      controller: _barcodeCtrl,
    );
  }

  String _fmtSellerPct(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  @override
  void dispose() {
    _sellerCommissionCtrl.dispose();
    _minPerSetCtrl.dispose();
    _tabs.dispose();
    _codeCtrl.dispose();
    _barcodeCtrl.dispose();
    _nameCtrl.dispose();
    _costCtrl.dispose();
    _priceCtrl.dispose();
    _commissionPercentCtrl.dispose();
    _loyaltyPercentCtrl.dispose();
    _commissionFixedCtrl.dispose();
    _stockCtrl.dispose();
    _minStockCtrl.dispose();
    _maxStockCtrl.dispose();
    _weightCtrl.dispose();
    _lengthCtrl.dispose();
    _widthCtrl.dispose();
    _heightCtrl.dispose();
    _areaSizesCtrl.dispose();
    _descCtrl.dispose();
    _unitCtrl.dispose();
    _warrantyMonthsCtrl.dispose();
    _expiryWarningDaysCtrl.dispose();
    _scalePluCtrl.dispose();
    _packShelfLifeCtrl.dispose();
    _minBillMinutesCtrl.dispose();
    _billRoundMinutesCtrl.dispose();
    _graceMinutesCtrl.dispose();
    _roundAfterMinutesCtrl.dispose();
    _defaultDurationMinutesCtrl.dispose();
    _sessionPackCountCtrl.dispose();
    _openingFeeCtrl.dispose();
    _openingMinutesCtrl.dispose();
    _sessionPackValidDaysCtrl.dispose();
    _gymHoursCtrl.dispose();
    _timePackageCtrl.dispose();
    _timeAlertCtrl.dispose();
    super.dispose();
  }

  String _fmtInputMoney(num v) => _inputMoneyFmt.format(v);

  // Giữ phần lẻ (tồn 1,5 kg, hoa hồng 2,5%, khối lượng 0,5): parseFormattedNumber bỏ mọi dấu → 15 / 25%.
  double _parseNum(String s) => parseViDecimal(s) ?? 0;

  /// Ô tiền đang là 0: chạm vào thì bôi đen cả ô — gõ số là thay luôn, không thành «05.000».
  void _selectAllIfZero(TextEditingController c) {
    if (_parseNum(c.text) != 0) return;
    c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
  }

  /// Máy cảm ứng (Android / iOS): ô giá mở bàn phím số của app như màn thanh toán — bàn phím số
  /// hệ thống (Gboard) lẫn ( ) # * = và che nửa form. Web / desktop vẫn gõ phím thường.
  bool get _moneyKeypad => posUsesAppKeypad;

  Future<void> _tapMoneyField(TextEditingController c) async {
    if (!_moneyKeypad) {
      _selectAllIfZero(c);
      return;
    }
    final v = _parseNum(c.text).round();
    final next = await showPosNumericKeypad(
      context: context,
      title: identical(c, _costCtrl) ? 'Giá vốn' : _priceLabel,
      initial: v == 0 ? '' : '$v',
      allowDecimal: false,
    );
    if (next == null || !mounted) return;
    setState(() => c.text = _fmtInputMoney(int.tryParse(next) ?? 0));
  }

  /// Số phút mỗi block (mặc định 5 như công thức tính tiền).
  int get _blockMinutes {
    final v = int.tryParse(_billRoundMinutesCtrl.text.trim());
    return v != null && v > 0 ? v : 5;
  }

  /// Nhãn ô giá theo cách tính — tránh nhầm «60k/giờ» thành giá mỗi block.
  String get _priceLabel => switch (_serviceBillingMode) {
        PosServiceBillingMode.perBlock => 'Giá 1 block ($_blockMinutes phút)',
        PosServiceBillingMode.perHour => 'Giá 1 giờ',
        PosServiceBillingMode.perMinute => 'Giá 1 phút',
        PosServiceBillingMode.perDay => 'Giá 1 ngày / đêm',
        _ => 'Giá bán',
      };

  static String _fmtPercent(double? v) {
    if (v == null || v <= 0) return '';
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
  }

  /// % tích điểm riêng của hàng (0 < x ≤ 100); trống / 0 = theo mức chung cửa hàng.
  double? get _loyaltyPercentValue {
    final v = double.tryParse(_loyaltyPercentCtrl.text.trim().replaceAll(',', '.'));
    if (v == null || v <= 0) return null;
    return v > 100 ? 100 : v;
  }

  /// Ô «% tích lũy cho khách»: VD hộp thịt 100.000đ, 20% → khách được 20.000đ vào ví điểm,
  /// lần sau dùng trừ vào đơn mới. Tính trên tiền thực trả của dòng (sau giảm giá / voucher).
  Widget _buildLoyaltyPercentField() {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: AnimatedBuilder(
        animation: Listenable.merge([_loyaltyPercentCtrl, _priceCtrl, _costCtrl]),
        builder: (context, _) {
          final pct = _loyaltyPercentValue;
          final price = _parseNum(_priceCtrl.text);
          final cost = _parseNum(_costCtrl.text);
          final earn = pct == null ? 0.0 : (price * pct / 100).roundToDouble();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Cảnh báo, không chặn lưu (xả hàng / khuyến mãi vẫn được) — trước gõ nhầm giá lỗ không ai biết.
              if (price > 0 && cost > price)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    tr('Giá bán thấp hơn giá vốn — mỗi đơn vị lỗ ${_fmtInputMoney(cost - price)} đ'),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: SboxColors.dangerText),
                  ),
                ),
              if (_showSection(PosProductEditorSection.loyalty)) ...[
              TextField(
                controller: _loyaltyPercentCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                decoration: PosTheme.inputDecoration(
                  label: '% tích lũy cho khách',
                  hint: 'Để trống = tích theo mức chung của cửa hàng',
                ).copyWith(
                  suffixText: '%',
                  prefixIcon: const Icon(Icons.loyalty_outlined, size: 20),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                pct == null
                    ? (_isService
                        ? tr('Khách mua dịch vụ này được tích điểm theo cài đặt chung (Thiết lập SBOX › Tích điểm & đổi điểm).')
                        : _sellProfile.usesFnbItemTypes
                            ? tr('Khách mua món này được tích điểm theo cài đặt chung (Thiết lập SBOX › Tích điểm & đổi điểm).')
                            : tr('Khách mua hàng này được tích điểm theo cài đặt chung (Thiết lập SBOX › Tích điểm & đổi điểm).'))
                    : price > 0
                        ? tr('Bán ${_fmtInputMoney(price)} đ → khách tích ${_fmtInputMoney(earn)} đ vào ví điểm, lần sau trừ vào đơn mới.')
                        : tr('Khách được tích ${_fmtPercent(pct)}% tiền thực trả của món này vào ví điểm.'),
                style: TextStyle(fontSize: 12, color: pct == null ? Colors.black54 : SboxColors.okSwatch.shade700),
              ),
              ],
            ],
          );
        },
      ),
    );
  }

  Future<void> _pickImage() async {
    // 1200px · JPEG 85: ảnh món hiện ô lớn trên màn POS / màn khách — 78 mặc định lộ vệt nén.
    final picked = await pickSingleImageWithCamera(context, maxEdge: 1200, jpegQuality: 85);
    if (picked == null) return;
    if (picked.bytes.length > 2 * 1024 * 1024) {
      NotificationOverlayManager().showError(
        title: 'Ảnh quá lớn',
        message: tr('Chọn ảnh nhỏ hơn 2 MB.'),
      );
      return;
    }
    var name = picked.name.trim();
    if (name.isEmpty) name = 'product.jpg';
    if (!name.contains('.')) name = '$name.jpg';
    setState(() {
      _pendingImageBytes = picked.bytes;
      _pendingImageName = name;
      _imageBase64 = base64Encode(picked.bytes);
      _imagePreviewUrl = null;
      _imageStamp = DateTime.now();
    });
  }

  List<Map<String, dynamic>> _attributeSchemaForSave() {
    if (_variantAttrs.isNotEmpty) {
      return _variantAttrs
          .where((a) =>
              a.attributeName.trim().isNotEmpty &&
              a.valuesText.trim().isNotEmpty)
          .map((a) => {
                if (a.attributeId.isNotEmpty) 'attributeId': a.attributeId,
                'attributeName': a.attributeName.trim(),
                'value': a.valuesText.trim(),
              })
          .toList();
    }
    return _attributeValues.map((a) => a.toInputJson()).toList();
  }

  /// Form chưa tải xong / tải lỗi → không cho lưu (lưu lúc đó gửi danh sách size, ĐVT, topping rỗng).
  bool _blockSaveWhileIncomplete() {
    if (_loading) {
      NotificationOverlayManager().showError(
        title: 'Đang tải',
        message: 'Đang tải thông tin hàng — chờ tải xong rồi lưu',
      );
      return true;
    }
    if (_isEditing && _detailLoadFailed) {
      NotificationOverlayManager().showError(
        title: 'Chưa tải đủ thông tin hàng',
        message: 'Không tải được size / ĐVT / topping của hàng — đóng form, mở lại rồi sửa (lưu lúc này sẽ làm mất các thiết lập đó)',
      );
      return true;
    }
    return false;
  }

  Future<void> _save({bool createAnother = false, bool copyAfter = false}) async {
    if (_blockSaveWhileIncomplete()) return;
    if (_nameCtrl.text.trim().isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được hàng hóa',
        message: _isService
            ? 'Vui lòng nhập tên dịch vụ'
            : 'Vui lòng nhập tên hàng',
      );
      return;
    }
    if (_isCombo && _comboLines.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Không lưu được hàng hóa',
        message: tr('Combo cần ít nhất 1 hàng thành phần'),
      );
      return;
    }
    final gymHours = _gymHoursCtrl.text.trim();
    if (gymHours.isNotEmpty &&
        !RegExp(r'^\d{1,2}([:h]\d{0,2})?\s*[-–]\s*\d{1,2}([:h]\d{0,2})?$', caseSensitive: false).hasMatch(gymHours)) {
      NotificationOverlayManager().showError(
        title: 'Khung giờ tập',
        message: tr('Nhập dạng 05:00-16:00 (để trống = mọi giờ)'),
      );
      return;
    }
    if (_isGoods && !_requiresSerial) {
      final axes = [_areaLength, _areaWidth, _areaHeight].where((v) => v).length;
      if (_allowAreaQty && axes < 2) {
        NotificationOverlayManager().showError(
          title: 'Kích thước',
          message: tr('Chọn ít nhất 2 chiều: Dài, Rộng hoặc Cao.'),
        );
        return;
      }
    }
    setState(() => _saving = true);

    final body = <String, dynamic>{
      'productCode':
          _codeCtrl.text.trim().isEmpty ? null : _codeCtrl.text.trim(),
      if (_isService || _tracksStock || _isCombo)
        'barcode':
            _barcodeCtrl.text.trim().isEmpty ? null : _barcodeCtrl.text.trim(),
      'name': _nameCtrl.text.trim(),
      'categoryId': _guidOrNull(_categoryId),
      'brandId': _guidOrNull(_brandId),
      if (_tracksStock) 'storageLocationId': _guidOrNull(_locationId),
      if (_tracksStock || _isCombo) 'supplierId': _guidOrNull(_supplierId),
      'productType': _type.apiValue,
      'description': _descCtrl.text.trim(),
      'saleQuickNotes': _saleQuickNotes
          .map((n) => n.trim())
          .where((n) => n.isNotEmpty)
          .toList(),
      'isTopping': _isToppingType || _isTopping,
      'allowToppings': _allowToppings && !_isTopping && !_isMaterial && !_isToppingType,
      'autoOpenToppingPopup': _autoOpenToppingPopup,
      'showComboComponentsOnSell': _isCombo && _showComboComponentsOnSell,
      'comboTrackStock': _isCombo && _comboTrackStock,
      'toppingTrackStock': !_isToppingType || _toppingTrackStock,
      'commissionMode': _commissionMode,
      'commissionPercent': _parseNum(_commissionPercentCtrl.text),
      'commissionFixed': _parseNum(_commissionFixedCtrl.text),
      'commissionPerSession': _commissionPerSession,
      'sellerCommissionPercent': _commissionPerSession ? _parseNum(_sellerCommissionCtrl.text) : 0,
      'loyaltyPercent': _loyaltyPercentValue,
      if (_defaultPrinterTouched || !_isEditing) ...{
        'defaultPrinterSet': true,
        'defaultPrinterId': _guidOrNull(_defaultPrinterId),
      },
      'toppings': (_allowToppings && !_isTopping)
          ? _toppingOptions
              .map((t) => {
                    'toppingProductId': t.toppingProductId,
                    'extraPrice': t.extraPrice,
                    'sortOrder': t.sortOrder,
                  })
              .toList()
          : <Map<String, dynamic>>[],
      'toppingGroupIds': _isTopping
          ? <String>[]
          : _toppingGroupIds.where(_isValidGuid).toList(),
      if (!_isEditing &&
          widget.templateProduct?.imageUrl != null &&
          _pendingImageBytes == null)
        'imageUrl': widget.templateProduct!.imageUrl,
      'costPrice': _parseNum(_costCtrl.text),
      'basePrice': _parseNum(_priceCtrl.text),
      'vatRate': _vatExempt ? 0 : _vatRate,
      'vatExempt': _vatExempt,
      if (!_hasVariants || _usesSharedUnitStock)
        'onHandQty': _isService || (_isCombo && !_comboTrackStock)
            ? 0
            : _parseNum(_stockCtrl.text),
      'reservedQty': widget.product?.reservedQty ?? 0,
      if (widget.product != null) 'originalOnHandQty': _stockLoadedQty,
      // ĐVT: luôn gửi (hàng/dịch vụ/combo) — không mặc định «Cái» khi user đã nhập.
      'baseUnitName': _unitName,
      if (_tracksStock) ...{
        'minStockQty': _parseNum(_minStockCtrl.text),
        'maxStockQty': _parseNum(_maxStockCtrl.text),
        'weight':
            _weightCtrl.text.trim().isEmpty ? null : _parseNum(_weightCtrl.text),
        'weightUnit': _weightUnit,
        'lengthCm':
            _lengthCtrl.text.trim().isEmpty ? null : _parseNum(_lengthCtrl.text),
        'widthCm':
            _widthCtrl.text.trim().isEmpty ? null : _parseNum(_widthCtrl.text),
        'heightCm':
            _heightCtrl.text.trim().isEmpty ? null : _parseNum(_heightCtrl.text),
      },
      'isDirectSale': _directSale,
      'isFavorite': widget.product?.isFavorite ?? false,
      // NVL / dịch vụ / combo / topping cũng có nút «Bán số lẻ» (NVL theo kg, combo theo phần): trước đây chỉ hàng
      // hóa gửi cờ → lưu xong máy chủ tắt số lẻ.
      if (!_isGoods) 'allowDecimalQty': _allowDecimalQty && _decimalQtyApplies,
      if (_isGoods) ...{
        'warrantyMonths': int.tryParse(_warrantyMonthsCtrl.text.trim()),
        'requiresSerial': _requiresSerial,
        'allowDecimalQty': _allowDecimalQty || _allowAreaQty,
        'allowAreaQty': _allowAreaQty,
        'allowAreaLength': _areaLength,
        'allowAreaWidth': _areaWidth,
        'allowAreaHeight': _areaHeight,
        'areaQuickSizes': _areaQuickSizesForSave,
        'isMadeToOrder': _madeToOrder,
        'priceByArea': _madeToOrder && _priceByArea,
        'minPricePerSet': _madeToOrder && _priceByArea
            ? (_parseNum(_minPerSetCtrl.text) > 0 ? _parseNum(_minPerSetCtrl.text) : null)
            : null,
        'trackExpiry': _trackExpiry,
        'expiryWarningDays':
            int.tryParse(_expiryWarningDaysCtrl.text.trim()) ?? 30,
        'scalePlu': _scalePluCtrl.text.trim().isEmpty ? null : _scalePluCtrl.text.trim(),
        'packShelfLifeDays': int.tryParse(_packShelfLifeCtrl.text.trim()),
        'attributes': _attributeSchemaForSave(),
      },
      if (_isService) ...{
        // Thuộc tính size của dịch vụ (Size: S, M, L) — trước chỉ hàng hóa gửi.
        'attributes': _attributeSchemaForSave(),
        'serviceBillingMode': _serviceBillingMode.apiValue,
        'minBillMinutes': int.tryParse(_minBillMinutesCtrl.text.trim()),
        'billRoundMinutes': int.tryParse(_billRoundMinutesCtrl.text.trim()),
        'graceMinutes': int.tryParse(_graceMinutesCtrl.text.trim()),
        'roundAfterMinutes': int.tryParse(_roundAfterMinutesCtrl.text.trim()),
        'defaultDurationMinutes':
            int.tryParse(_defaultDurationMinutesCtrl.text.trim()),
        'sessionPackCount':
            int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0,
        'openingFee': _parseNum(_openingFeeCtrl.text),
        'openingMinutes': int.tryParse(_openingMinutesCtrl.text.trim()),
        'timeSurchargesJson': _serviceBillingMode.isTimed ? _timeSurchargesJson : null,
        'sessionPackValidDays':
            int.tryParse(_sessionPackValidDaysCtrl.text.trim()) ?? 0,
        'gymAccessHours': _gymHoursCtrl.text.trim().isEmpty ? null : _gymHoursCtrl.text.trim(),
        'timePackageMinutes': int.tryParse(_timePackageCtrl.text.trim()) ?? 0,
        'overtimeProductId': _overtimeProductId,
        'timeAlertBeforeMinutes': int.tryParse(_timeAlertCtrl.text.trim()) ?? 5,
      },
    };

    // Hàng đã tạo ở lần Lưu trước nhưng bước sau (ảnh, ĐVT, combo, định lượng) lỗi → lần này SỬA hàng đó,
    // không tạo thêm hàng trùng.
    final createdBefore = !_isEditing ? _createdProductId : null;
    final res = _isEditing
        ? await _api.updatePosProduct(widget.product!.id, body)
        : createdBefore != null
            ? await _api.updatePosProduct(createdBefore, body)
            : await _api.createPosProduct(body);
    if (res['isSuccess'] == true && !_isEditing && createdBefore == null) {
      final newId = (res['data'] as Map<String, dynamic>?)?['id']?.toString();
      if (newId != null && newId.isNotEmpty) {
        _createdProductId = newId;
        // Hàng đã có trên máy chủ: làm mới lưới bán ngay cả khi bước sau lỗi.
        ScreenRefreshNotifier.refreshPosSellProductGrid();
      }
    }
    final savedId = _isEditing ? widget.product!.id : _createdProductId;

    if (res['isSuccess'] == true && _pendingImageBytes != null) {
      final productId = savedId;
      if (productId != null) {
        final imgRes = await _api.uploadPosProductImage(
          productId,
          _pendingImageBytes!,
          _pendingImageName ?? 'product.jpg',
        );
        if (imgRes['isSuccess'] != true) {
          if (!mounted) return;
          setState(() => _saving = false);
          NotificationOverlayManager().showError(
            title: 'Lưu ảnh thất bại',
            message: imgRes['message']?.toString() ??
                'Hàng hóa đã lưu nhưng ảnh chưa được gắn. Vui lòng thử lại.',
          );
          return;
        }
        final imgData = imgRes['data'];
        if (imgData is Map) {
          final savedPath = imgData['imageUrl'] ?? imgData['ImageUrl'];
          if (savedPath != null) {
            _imagePreviewUrl = savedPath.toString();
            _imageStamp = DateTime.now();
          }
        }
        await PosProductImageCacheManager.instance.invalidateProduct(productId);
        _pendingImageBytes = null;
        _pendingImageName = null;
        _imageBase64 = null;
      }
    }

    if (res['isSuccess'] == true && (_isGoods || _isService)) {
      final productId = savedId;
      if (productId != null) {
        final syncErr = await _syncGoodsUnitsAndVariants(productId);
        if (syncErr != null) {
          if (!mounted) return;
          setState(() => _saving = false);
          NotificationOverlayManager().showError(
            title: 'Lưu chưa hoàn tất',
            message: syncErr,
          );
          return;
        }
      }
    }

    if (res['isSuccess'] == true && _isCombo) {
      final productId = savedId;
      if (productId != null) {
        final comboRes = await _api.savePosComboLines(
          productId,
          _comboLines
              .map((c) => {
                    'componentProductId': c.componentProductId,
                    'qty': c.qty,
                  })
              .toList(),
        );
        if (comboRes['isSuccess'] != true) {
          if (!mounted) return;
          setState(() => _saving = false);
          NotificationOverlayManager().showError(
            title: 'Lưu thành phần combo thất bại',
            message: comboRes['message']?.toString() ??
                'Hàng hóa đã lưu nhưng thành phần combo chưa được gắn. Vui lòng thử lại.',
          );
          return;
        }
      }
    }

    if (res['isSuccess'] == true && _canHaveRecipe) {
      final productId = savedId;
      if (productId != null) {
        final recipeRes = await _api.savePosRecipeLines(
          productId,
          _recipeLines
              // Size đã xóa khỏi hàng → bỏ dòng định lượng riêng của size đó.
              .where((c) =>
                  (c.variantId == null || _variants.any((v) => v.id == c.variantId)) &&
                  (c.unitId == null || _units.any((u) => u.id == c.unitId)))
              .map((c) => {
                    'componentProductId': c.componentProductId,
                    'qty': c.qty,
                    if (c.variantId != null) 'variantId': c.variantId,
                    if (c.unitId != null) 'unitId': c.unitId,
                  })
              .toList(),
        );
        if (recipeRes['isSuccess'] != true) {
          if (!mounted) return;
          setState(() => _saving = false);
          NotificationOverlayManager().showError(
            title: 'Lưu định lượng NVL thất bại',
            message: recipeRes['message']?.toString() ??
                'Hàng đã lưu nhưng định lượng chưa gắn. Vui lòng thử lại.',
          );
          return;
        }
      }
    }

    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      ScreenRefreshNotifier.refreshPosSellProductGrid();
      NotificationOverlayManager().showSuccess(
        title: 'Thành công',
        message: _isEditing ? 'Đã lưu hàng hóa' : 'Đã tạo hàng hóa',
      );
      if (widget.embedded) {
        _cleanSig = _formSig();
        widget.onSaved?.call(savedId, copy: copyAfter);
      } else if (createAnother && !_isEditing) {
        _resetForAnother();
        setState(() {});
        _cleanSig = _formSig();
      } else {
        Navigator.pop(context, true);
      }
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được hàng hóa',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _quickCreateCategory() async {
    final nameCtrl = TextEditingController();
    String? parentId;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(tr('Tạo mới nhóm hàng')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: PosTheme.inputDecoration(label: 'Tên nhóm hàng'),
                autofocus: true,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String?>(
                value: parentId,
                decoration: PosTheme.inputDecoration(
                  label: 'Nhóm cha (tuỳ chọn)',
                ),
                items: [
                  DropdownMenuItem(value: null, child: Text(tr('— Không —'))),
                  ..._categories.map(
                    (c) => DropdownMenuItem(value: c.id, child: Text(trLabel(c.name))),
                  ),
                ],
                onChanged: (v) => setDlg(() => parentId = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Hủy')),
            ),
            FilledButton(
              style: PosTheme.filledButtonStyle,
              onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
              child: Text(tr('Lưu')),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    if (name == null || name.isEmpty) return;
    final res = await _api.createPosProductCategory(name, parentId: parentId);
    if (res['isSuccess'] == true && res['data'] != null && mounted) {
      final item =
          PosCatalogItem.fromJson(res['data'] as Map<String, dynamic>);
      setState(() {
        _categories.add(item);
        _categoryId = item.id;
      });
    }
  }

  Future<void> _manageCatalog(PosCatalogKind kind) async {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canEdit = perm.canEdit('PosProducts');
    final canDelete = perm.canDelete('PosProducts');
    if (!canEdit && !canDelete) {
      NotificationOverlayManager().showError(
        title: 'Không có quyền',
        message: tr('Bạn không có quyền quản lý danh mục'),
      );
      return;
    }

    List<PosCatalogItem> items;
    switch (kind) {
      case PosCatalogKind.category:
        items = _categories;
      case PosCatalogKind.brand:
        items = _brands;
      case PosCatalogKind.location:
        items = _locations;
      case PosCatalogKind.supplier:
        items = _suppliers;
    }

    await showPosCatalogManageDialog(
      context: context,
      api: _api,
      kind: kind,
      items: items,
      categoriesForParent: _categories,
      canEdit: canEdit,
      canDelete: canDelete,
      onRefresh: () async {
        await _loadCatalogs();
        if (!mounted) return _categories;
        setState(() {});
        return switch (kind) {
          PosCatalogKind.category => _categories,
          PosCatalogKind.brand => _brands,
          PosCatalogKind.location => _locations,
          PosCatalogKind.supplier => _suppliers,
        };
      },
    );
  }

  Future<void> _quickCreate(
    String title,
    Future<Map<String, dynamic>> Function(String name) apiFn,
    void Function(PosCatalogItem) onPicked,
  ) async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Tạo mới $title')),
        content: TextField(
          controller: ctrl,
          decoration: PosTheme.inputDecoration(label: 'Tên $title'),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            style: PosTheme.filledButtonStyle,
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty) return;
    final res = await apiFn(name);
    if (res['isSuccess'] == true && res['data'] != null && mounted) {
      final item = PosCatalogItem.fromJson(res['data'] as Map<String, dynamic>);
      setState(() => onPicked(item));
    }
  }

  /// Tạo NCC form đầy đủ (cùng API phiếu nhập) — không chỉ tên.
  Future<void> _openCreateSupplierFull() async {
    final created = await PosSupplierFormDialog.open(context);
    if (created == null || !mounted) return;
    setState(() {
      if (!_suppliers.any((s) => s.id == created.id)) {
        _suppliers.add(PosCatalogItem(id: created.id, name: created.name));
      }
      _supplierId = created.id;
    });
  }

  Future<void> _generateVariants() async {
    if (!_isEditing) {
      NotificationOverlayManager().showError(
        title: 'Không tạo được biến thể',
        message: tr('Lưu sản phẩm trước khi tạo biến thể'),
      );
      return;
    }
    final attrs = _variantAttrs
        .where((a) =>
            a.attributeName.trim().isNotEmpty && a.valuesText.trim().isNotEmpty)
        .map((a) => a.toGenerateJson())
        .where((m) => (m['values'] as List).isNotEmpty)
        .toList();
    if (attrs.isEmpty) {
      NotificationOverlayManager().showError(
        title: 'Không tạo được biến thể',
        message: tr('Nhập ít nhất một thuộc tính và giá trị'),
      );
      return;
    }
    setState(() => _generatingVariants = true);
    final res = await _api.generatePosProductVariants(
      widget.product!.id,
      attributes: attrs,
      defaultBasePrice: _parseNum(_priceCtrl.text),
      defaultCostPrice: _parseNum(_costCtrl.text),
    );
    if (!mounted) return;
    setState(() => _generatingVariants = false);
    if (res['isSuccess'] == true) {
      await _loadVariants(widget.product!.id);
      NotificationOverlayManager().showSuccess(
        title: 'Thành công',
        message: tr('Đã tạo biến thể'),
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'Không tạo được biến thể',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _updateVariant(PosProductVariant v) async {
    if (!_isEditing) return;
    final res = await _api.updatePosProductVariant(
      widget.product!.id,
      v.id,
      v.toUpsertJson(),
    );
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã lưu',
        message: tr('Cập nhật biến thể'),
      );
    } else {
      NotificationOverlayManager().showError(
        title: 'Không lưu được biến thể',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  void _resetForAnother() {
    _codeCtrl.clear();
    _barcodeCtrl.clear();
    _nameCtrl.clear();
    _costCtrl.text = '0';
    _priceCtrl.text = '0';
    _stockCtrl.text = '0';
    _minStockCtrl.text = '0';
    _maxStockCtrl.text = '999999999';
    _weightCtrl.clear();
    _lengthCtrl.clear();
    _widthCtrl.clear();
    _heightCtrl.clear();
    _descCtrl.clear();
    _saleQuickNotes = [];
    _isTopping = _isToppingType;
    _allowToppings = false;
    _autoOpenToppingPopup = true;
    _showComboComponentsOnSell = false;
    _comboTrackStock = false;
    _toppingTrackStock = !_sellProfile.usesFnbItemTypes;
    _toppingOptions = [];
    _toppingGroupIds = [];
    _unitCtrl.text = _autoUnit;
    _imageBase64 = null;
    _imagePreviewUrl = null;
    _imageStamp = null;
    _pendingImageBytes = null;
    _pendingImageName = null;
    _categoryId = null;
    _brandId = null;
    _locationId = null;
    _supplierId = null;
    _directSale = !_isMaterial && !_isToppingType;
    _attributeValues.clear();
    if (_isCombo) _comboLines.clear();
    _recipeLines.clear();
    _recipeSizeKey = null;
    // Cấu hình riêng của món trước không được kéo sang món sau: size / ĐVT (máy chủ tạo lại với mã vạch cũ),
    // PLU cân (trùng → lỗi), bảo hành, seri, hạn dùng, hoa hồng, tích điểm.
    _createdProductId = null;
    _units = [];
    _variants = [];
    _variantAttrs.clear();
    _scalePluCtrl.clear();
    _packShelfLifeCtrl.clear();
    _warrantyMonthsCtrl.clear();
    _requiresSerial = false;
    _stockLoadedQty = 0;
    _commissionMode = 'None';
    _commissionPerSession = false;
    _commissionPercentCtrl.clear();
    _commissionFixedCtrl.clear();
    _sellerCommissionCtrl.clear();
    _loyaltyPercentCtrl.clear();
    _tabs.animateTo(0);
  }


  /// Gói giờ bán trước (karaoke / bi-a / phòng game): bấm Bắt đầu → đếm ngược → hết giờ báo + tính quá giờ.
  Widget _buildTimePackageSection() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SboxColors.successSoft,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: (SboxColors.posApp ? SboxColors.brand100 : Color(0xFFBBF7D0))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            const Icon(Icons.timer_outlined, color: SboxColors.success, size: 20),
            const SizedBox(width: 6),
            Text(tr('Gói giờ đếm ngược'), style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 4),
          Text(
            tr('Ví dụ gói 1 giờ: nhập 60. Trên hóa đơn có nút ▶ Bắt đầu, đếm ngược; hết giờ máy báo và tự thêm dòng quá giờ. '
                'Bán SL 2 = 2 gói (120 phút). Để trống = không phải gói giờ.'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate700),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _timePackageCtrl,
                keyboardType: TextInputType.number,
                decoration: PosTheme.inputDecoration(label: 'Thời lượng gói (phút)', hint: 'vd 60'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _timeAlertCtrl,
                keyboardType: TextInputType.number,
                decoration: PosTheme.inputDecoration(label: 'Báo trước khi hết (phút)', hint: '5'),
              ),
            ),
          ]),
          const SizedBox(height: 10),
          InkWell(
            onTap: _pickOvertimeProduct,
            borderRadius: BorderRadius.circular(10),
            child: InputDecorator(
              decoration: PosTheme.inputDecoration(label: 'Dịch vụ tính quá giờ'),
              child: Row(children: [
                Expanded(
                  child: Text(
                    _overtimeProductId == null
                        ? tr('Chưa chọn — hết giờ chỉ báo, không tự tính tiền quá giờ')
                        : (_overtimeProductName ?? tr('Đang tải…')),
                    style: TextStyle(color: _overtimeProductId == null ? SboxColors.slate600 : null),
                  ),
                ),
                if (_overtimeProductId != null)
                  IconButton(
                    tooltip: tr('Bỏ chọn'),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _overtimeProductId = null;
                      _overtimeProductName = null;
                    }),
                    icon: const Icon(Icons.close, size: 18),
                  )
                else
                  const Icon(Icons.arrow_drop_down),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              tr('Chọn một dịch vụ tính giờ (vd «Quá giờ karaoke» theo block 15 phút). Tiền quá giờ tính từ lúc hết gói.'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickOvertimeProduct() async {
    final res = await ApiService().getPosProducts(
      productType: PosProductType.service,
      pageSize: 300,
      sortBy: PosProductSortBy.name,
      sortDesc: false,
    );
    if (!mounted) return;
    final data = res['data'];
    final raw = data is Map ? (data['items'] ?? data['Items']) : data is List ? data : null;
    final items = <PosProduct>[
      for (final e in (raw as List? ?? const []).whereType<Map>())
        PosProduct.fromJson(Map<String, dynamic>.from(e)),
    ].where((x) => x.isTimedService && x.id != widget.product?.id).toList();
    final picked = await showDialog<PosProduct>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Dịch vụ tính quá giờ')),
        content: SizedBox(
          width: 420,
          height: 380,
          child: items.isEmpty
              ? Center(
                  child: Text(
                    tr('Chưa có dịch vụ tính giờ. Tạo một dịch vụ (vd «Quá giờ») với cách tính Theo giờ / Theo block rồi chọn lại.'),
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView(children: [
                  for (final x in items)
                    ListTile(
                      dense: true,
                      leading: const Icon(Icons.more_time),
                      title: Text(x.name),
                      subtitle: Text('${x.basePrice.toStringAsFixed(0)} đ · ${x.serviceBillingMode}'),
                      onTap: () => Navigator.pop(ctx, x),
                    ),
                ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng')))],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _overtimeProductId = picked.id;
      _overtimeProductName = picked.name;
    });
  }
  @override
  Widget build(BuildContext context) {
    if (widget.embedded) return _buildEmbeddedPanel();
    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) {
        if (!didPop) _requestClose();
      },
      child: _buildKiotVietDialog(),
    );
  }

  String _formSig() => [
        _codeCtrl.text, _barcodeCtrl.text, _nameCtrl.text, _costCtrl.text,
        _priceCtrl.text, _stockCtrl.text, _minStockCtrl.text, _maxStockCtrl.text,
        _weightCtrl.text, _lengthCtrl.text, _widthCtrl.text, _heightCtrl.text,
        _descCtrl.text, _unitCtrl.text, _categoryId, _brandId, _locationId,
        _supplierId, _imageBase64?.length, _pendingImageName, _directSale,
        _allowDecimalQty, _allowAreaQty, _areaLength, _areaWidth, _areaHeight,
        _requiresSerial, _areaSizesCtrl.text, _units.length, _variantAttrs.length,
        _comboLines.length, _recipeLines.length,
        _madeToOrder, _priceByArea, _minPerSetCtrl.text, _defaultPrinterId,
      ].join('|');

  bool get _isDirty => !_loading && _cleanSig != null && _formSig() != _cleanSig;

  /// «Bỏ qua» / X / back: còn dữ liệu chưa lưu thì hỏi trước.
  Future<void> _requestClose() async {
    if (_saving) return;
    if (_isDirty && !await confirmDiscardUnsavedChanges(context)) return;
    if (!mounted) return;
    if (widget.embedded) {
      widget.onClose?.call();
    } else {
      Navigator.pop(context);
    }
  }

  /// Khung chi tiết bên phải màn Hàng hóa: cùng nội dung form, không Dialog.
  Widget _buildEmbeddedPanel() {
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildKiotVietHeader(),
          if (_tabLabels.length > 1) ...[
            TabBar(
              controller: _tabs,
              labelColor: PosTheme.kiotBlue,
              unselectedLabelColor: PosTheme.textSecondary,
              indicatorColor: PosTheme.kiotBlue,
              indicatorWeight: 3,
              tabs: _tabLabels.map((t) => Tab(text: tr(t))).toList(),
            ),
            const Divider(height: 1),
          ],
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(color: PosTheme.kiotBlue))
                : _tabLabels.length > 1
                    ? TabBarView(
                        controller: _tabs,
                        children: [
                          _buildTypeInfoTab(),
                          _buildDescTab(),
                        ],
                      )
                    : _buildTypeInfoTab(),
          ),
          const Divider(height: 1),
          _buildKiotVietFooter(),
        ],
      ),
    );
  }

  Widget _buildKiotVietDialog() {
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final narrow = size.width < 600;
    // Đang gõ: dialog co vào phần trên bàn phím — bỏ hàng tab «Thông tin / Mô tả» để thân form
    // còn chỗ, giữ tiêu đề + nút Lưu trong tầm nhìn.
    final showTabs = _tabLabels.length > 1 && MediaQuery.viewInsetsOf(context).bottom <= 0;
    return wrapPosFormDialog(
      context,
      Dialog(
      backgroundColor: Colors.white,
      insetPadding: EdgeInsets.fromLTRB(
        narrow ? 8 : (size.width > 960 ? (size.width - 920) / 2 : 16),
        pad.top + (narrow ? 4 : 16),
        narrow ? 8 : (size.width > 960 ? (size.width - 920) / 2 : 16),
        pad.bottom + (narrow ? 4 : 12),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 920,
          maxHeight: size.height - pad.top - pad.bottom - (narrow ? 16 : 40),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildKiotVietHeader(),
            Material(
              color: Colors.white,
              child: showTabs
                  ? TabBar(
                      controller: _tabs,
                      labelColor: PosTheme.kiotBlue,
                      unselectedLabelColor: PosTheme.textSecondary,
                      indicatorColor: PosTheme.kiotBlue,
                      indicatorWeight: 3,
                      tabs: _tabLabels.map((t) => Tab(text: tr(t))).toList(),
                    )
                  : const SizedBox.shrink(),
            ),
            if (showTabs) const Divider(height: 1),
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(color: PosTheme.kiotBlue))
                  : _tabLabels.length > 1
                      ? TabBarView(
                          controller: _tabs,
                          children: [
                            _buildTypeInfoTab(),
                            _buildDescTab(),
                          ],
                        )
                      : _buildTypeInfoTab(),
            ),
            const Divider(height: 1),
            _buildKiotVietFooter(),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildKiotVietHeader() {
    final advancedOn = _editorSections.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(_pageTitle),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: PosTheme.textPrimary,
                  ),
                ),
                if (_editorPrefsLoaded)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      _formPreset != null
                          ? '${tr('Form ngành')}: ${tr(_formPreset!.label)} — ${tr('bấm biểu tượng thanh trượt để đổi')}'
                          : advancedOn
                              ? tr('Bấm biểu tượng thanh trượt để chọn ngành hàng cho form')
                              : tr('Form gọn — bật thêm mục ở biểu tượng thanh trượt nếu cần'),
                      style: TextStyle(
                        fontSize: 12,
                        color: SboxColors.slate600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: _saving ? null : _openEditorSectionsSettings,
            icon: Icon(
              advancedOn ? Icons.tune : Icons.tune_outlined,
              color: advancedOn ? PosTheme.kiotBlue : PosTheme.textSecondary,
            ),
            tooltip: tr('Tùy chọn hiển thị form'),
          ),
          IconButton(
            onPressed: _saving ? null : _requestClose,
            icon: const Icon(Icons.close),
            tooltip: tr('Đóng'),
          ),
        ],
      ),
    );
  }

  Widget _buildKiotVietFooter() {
    final narrow = MediaQuery.sizeOf(context).width < 520;
    final actions = <Widget>[
      TextButton(
        onPressed: _saving ? null : _requestClose,
        child: Text(tr('Bỏ qua')),
      ),
      if (widget.embedded) ...[
        const SizedBox(width: 6),
        // Lưu hàng đang sửa rồi mở ngay bản sao (đổi tên / mã là thành hàng mới).
        OutlinedButton.icon(
          onPressed: _saving ? null : () => _save(copyAfter: true),
          icon: const Icon(Icons.copy_outlined, size: 18),
          label: Text(tr('Lưu & sao chép')),
          style: OutlinedButton.styleFrom(
            foregroundColor: PosTheme.kiotBlue,
            side: const BorderSide(color: PosTheme.kiotBlue),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
        ),
      ] else if (!_isEditing) ...[
        const SizedBox(width: 6),
        OutlinedButton(
          onPressed: _saving ? null : () => _save(createAnother: true),
          style: OutlinedButton.styleFrom(
            foregroundColor: PosTheme.kiotBlue,
            side: const BorderSide(color: PosTheme.kiotBlue),
            visualDensity: VisualDensity.compact,
          ),
          child: Text(tr('Lưu & tạo thêm')),
        ),
      ],
      const SizedBox(width: 6),
      FilledButton(
        onPressed: _saving ? null : _save,
        style: FilledButton.styleFrom(
          backgroundColor: PosTheme.kiotBlue,
          foregroundColor: Colors.white,
          padding: EdgeInsets.symmetric(
              horizontal: narrow ? 16 : 24, vertical: 12),
        ),
        child: _saving
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : Text(tr('Lưu')),
      ),
    ];

    return Material(
      color: Colors.white,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Checkbox(
                          value: _directSale,
                          activeColor: PosTheme.kiotBlue,
                          visualDensity: VisualDensity.compact,
                          onChanged: (_isMaterial || _isToppingType)
                              ? null
                              : (v) =>
                                  setState(() => _directSale = v ?? true),
                        ),
                        Expanded(
                          child: Text(tr('Bán trực tiếp'),
                              style: TextStyle(fontSize: 13)),
                        ),
                      ],
                    ),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 6,
                      runSpacing: 6,
                      children: actions,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Checkbox(
                      value: _directSale,
                      activeColor: PosTheme.kiotBlue,
                      onChanged: (v) =>
                          setState(() => _directSale = v ?? true),
                    ),
                    Text(tr('Bán trực tiếp'), style: TextStyle(fontSize: 13)),
                    const SizedBox(width: 4),
                    Tooltip(
                      message: tr('Hiển thị trên màn hình bán hàng POS'),
                      child: Icon(Icons.info_outline,
                          size: 16, color: SboxColors.slate500),
                    ),
                    const Spacer(),
                    ...actions,
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFullPageScaffold() {
    return Scaffold(
      backgroundColor: PosTheme.background,
      appBar: AppBar(
        title: Text(tr(_pageTitle)),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        elevation: 0,
        bottom: sboxBarTabs(TabBar(
          controller: _tabs,
          isScrollable: _tabLabels.length > 4,
          labelColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.primary,
          unselectedLabelColor: SboxColors.isBoss ? SboxColors.textSecondary : SboxColors.textMuted,
          indicatorColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.primary,
          tabs: _tabLabels.map((t) => Tab(text: tr(t))).toList(),
        )),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: PosTheme.primary))
          : TabBarView(
              controller: _tabs,
              children: _buildTabViews(),
            ),
      bottomNavigationBar: _buildBottomBar(),
    );
  }

  List<Widget> _buildTabViews() {
    if (_tracksStock) {
      return [_buildGoodsInfoTab(), _buildDescTab()];
    }
    if (_isService) {
      return [_buildInfoTab(), _buildPriceTab(), _buildDescTab()];
    }
    return [
      _buildInfoTab(),
      _buildComboTab(),
      _buildPriceTab(),
      _buildDescTab(),
    ];
  }

  Widget _buildTypeInfoTab() {
    if (_tracksStock) return _buildGoodsInfoTab();
    if (_isService) return _buildServiceInfoTab();
    return _buildComboInfoTab();
  }

  /// Tab Thông tin hàng hóa — layout giống KiotViet (một trang cuộn, nhiều section).
  Widget _buildGoodsInfoTab() {
    final w = MediaQuery.sizeOf(context).width;
    final wide = w > 640;
    final padH = w < 420 ? 12.0 : 20.0;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(padH, 12, padH, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _goodsBasicFields()),
                    const SizedBox(width: 20),
                    SizedBox(width: 200, child: _kiotImageBox(side: true)),
                  ],
                )
              : Column(
                  children: [
                    _kiotImageBox(compact: w < 420),
                    const SizedBox(height: 12),
                    _goodsBasicFields(),
                  ],
                ),
          _kvSection(
            title: 'Giá vốn, giá bán',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _costCtrl,
                    readOnly: _moneyKeypad,
                    onTap: () => _tapMoneyField(_costCtrl),
                    keyboardType: TextInputType.number,
                    inputFormatters: [ThousandSeparatorFormatter()],
                    enabled: _canViewCost,
                    decoration: PosTheme.inputDecoration(
                        label: _canViewCost ? 'Giá vốn' : 'Giá vốn (không có quyền xem)'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _priceCtrl,
                    readOnly: _moneyKeypad,
                    onTap: () => _tapMoneyField(_priceCtrl),
                    keyboardType: TextInputType.number,
                    inputFormatters: [ThousandSeparatorFormatter()],
                    decoration: PosTheme.inputDecoration(label: _priceLabel),
                  ),
                ),
              ],
            ),
            _buildLoyaltyPercentField(),
              ],
            ),
          ),
          if (_showDecimalQtyChip ||
              (_sectionApplies(PosProductEditorSection.sizeMadeToOrder) &&
                  _showSection(PosProductEditorSection.sizeMadeToOrder)))
            _retailQtyModeButtons(),
          if (_isGoods && _allowAreaQty) _buildAreaAxesSection(),
          // Hàng gia công (cửa nhôm kính, nội thất) — gym bán nước / thực phẩm bổ sung không dùng.
          if (_sectionApplies(PosProductEditorSection.sizeMadeToOrder) &&
              _showSection(PosProductEditorSection.sizeMadeToOrder))
            _buildMadeToOrderSection(),
          _buildProductVatSection(),
          _kitchenPrinterSection(),
          if (_showSection(PosProductEditorSection.staffCommission))
            _kvExpansion(
              title: 'Hoa hồng nhân viên',
              subtitle: 'Cách tính hoa hồng khi gán nhân viên lúc bán',
              child: _buildCommissionSection(),
            ),
          if (_isGoods &&
              (_showSection(PosProductEditorSection.warranty) ||
                  _showSection(PosProductEditorSection.serial) ||
                  _showSection(PosProductEditorSection.expiry)))
            _buildProductWarrantySection(),
          _kvSection(
            title: 'Tồn kho',
            subtitle: _showSection(PosProductEditorSection.stockLimits) && !_toppingStockOff
                ? 'Quản lý số lượng tồn kho và định mức tồn.'
                : null,
            child: _toppingStockSwitchWrap(Builder(builder: (context) {
              final narrow = MediaQuery.sizeOf(context).width < 520;
              final stockField = TextField(
                controller: _stockCtrl,
                enabled: _canEditMainStock,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: PosTheme.inputDecoration(
                  label: _stockFieldLabel,
                  hint: _stockFieldHint,
                ),
              );
              if (!_showSection(PosProductEditorSection.stockLimits)) {
                return stockField;
              }
              final minField = TextField(
                controller: _minStockCtrl,
                keyboardType: TextInputType.number,
                decoration: PosTheme.inputDecoration(
                    label: 'Định mức tồn thấp nhất'),
              );
              final maxField = TextField(
                controller: _maxStockCtrl,
                keyboardType: TextInputType.number,
                decoration: PosTheme.inputDecoration(
                    label: 'Định mức tồn cao nhất'),
              );
              if (narrow) {
                return Column(
                  children: [
                    stockField,
                    const SizedBox(height: 10),
                    minField,
                    const SizedBox(height: 10),
                    maxField,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: stockField),
                  const SizedBox(width: 12),
                  Expanded(child: minField),
                  const SizedBox(width: 12),
                  Expanded(child: maxField),
                ],
              );
            })),
          ),
          if (_showSection(PosProductEditorSection.locationWeight))
            _kvSection(
              title: 'Vị trí, trọng lượng',
              subtitle:
                  'Quản lý việc sắp xếp kho, vị trí bán hàng hoặc trọng lượng hàng hóa',
              child: Column(
                children: [
                  _masterDropdown(
                    label: 'Vị trí',
                    value: _locationId,
                    items: _locations,
                    onChanged: (v) => setState(() => _locationId = v),
                    onCreate: () => _quickCreate(
                      'vị trí',
                      _api.createPosStorageLocation,
                      (item) {
                        _locations.add(item);
                        _locationId = item.id;
                      },
                    ),
                    manageKind: PosCatalogKind.location,
                  ),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: _weightCtrl,
                          keyboardType: TextInputType.number,
                          decoration:
                              PosTheme.inputDecoration(label: 'Trọng lượng'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _weightUnit,
                          decoration: PosTheme.inputDecoration(label: 'ĐVT'),
                          items: [
                            DropdownMenuItem(value: 'g', child: Text(tr('g'))),
                            DropdownMenuItem(value: 'kg', child: Text(tr('kg'))),
                          ],
                          onChanged: (v) =>
                              setState(() => _weightUnit = v ?? 'g'),
                        ),
                      ),
                    ],
                  ),

                ],
              ),
            ),
          if (_tracksStock && _showSection(PosProductEditorSection.packageSize))
            _kvSection(
              title: 'Kích thước đóng gói',
              subtitle: 'Dài × rộng × cao (cm) — ước tính cước vận chuyển',
              child: _packageSizeFields(),
            ),
          if (_isGoods && _showSection(PosProductEditorSection.unitsVariants))
            _buildUnitsAttributesExpansion(),
          if (_canHaveRecipe && _showSection(PosProductEditorSection.recipe))
            _kvSection(
              title: 'Định lượng nguyên vật liệu',
              subtitle:
                  'Chọn NVL (loại Nguyên vật liệu). Khi bán món, kho trừ đúng SL từng NVL — không in lên hóa đơn.',
              child: _buildRecipeSection(),
            ),
          _addSectionButton(),
        ],
      ),
    );
  }

  Widget _buildProductTypeSelector() {
    if (!_isEditing) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<PosProductType>(
            value: _productType,
            decoration: PosTheme.inputDecoration(label: 'Loại hàng'),
            items: [
              DropdownMenuItem(
                value: PosProductType.goods,
                child: Text(tr('Hàng hóa')),
              ),
              DropdownMenuItem(
                value: PosProductType.service,
                child: Text(tr('Dịch vụ')),
              ),
              DropdownMenuItem(
                value: PosProductType.combo,
                child: Text(tr('Combo / Đóng gói')),
              ),
              DropdownMenuItem(
                value: PosProductType.material,
                child: Text(tr('Nguyên vật liệu')),
              ),
              DropdownMenuItem(
                value: PosProductType.topping,
                child: Text(tr('Topping')),
              ),
            ],
            onChanged: (v) {
              if (v == null || v == _productType) return;
              setState(() {
                final wasCombo = _isCombo;
                final wasNoDirectSale = _isMaterial || _isToppingType;
                _productType = v;
                if (v != PosProductType.combo) {
                  _comboLines.clear();
                } else if (!wasCombo) {
                  _comboLines.clear();
                  _recipeLines.clear();
                }
                if (v == PosProductType.service || v == PosProductType.combo) {
                  _stockCtrl.text = '0';
                }
                if (v == PosProductType.service) _defaultTimedForRoomProfile();
                if (v == PosProductType.material) {
                  _directSale = false;
                  _isTopping = false;
                  _allowToppings = false;
                  _recipeLines.clear();
                } else if (v == PosProductType.topping) {
                  _directSale = false;
                  _isTopping = true;
                  _allowToppings = false;
                  // Topping mới: quán FnB mặc định không quản lý tồn; bán lẻ (phụ kiện) có.
                  if (!_isEditing) _toppingTrackStock = !_sellProfile.usesFnbItemTypes;
                } else if (v == PosProductType.goods) {
                  _directSale = true;
                  _isTopping = false;
                } else {
                  _isTopping = false;
                  // NVL / topping → dịch vụ / combo: bật lại «Bán trực tiếp» như hàng hóa — trước đây giữ «tắt» của
                  // loại cũ, lưu xong món không hiện ở màn bán hàng mà người dùng không để ý.
                  if (wasNoDirectSale) _directSale = true;
                }
              });
            },
          ),
          const SizedBox(height: 8),
          _buildTypeUsageNote(),
        ],
      ),
    );
  }

  Widget _buildTypeUsageNote() {
    final (color, icon, text) = switch (_type) {
      PosProductType.service => (
          (SboxColors.isBoss ? SboxColors.brand400 : const Color(0xFF0369A1)),
          Icons.handyman_outlined,
          'Dịch vụ không quản lý tồn thành phẩm — bán không trừ kho. Khai định lượng NVL nếu muốn trừ nguyên liệu khi bán.',
        ),
      PosProductType.combo => (
          SboxColors.warningText,
          Icons.layers_outlined,
          'Combo không có tồn riêng. Từng thành phần có nút Quản lý kho (trừ tồn như hàng hóa) hoặc Không kho (như dịch vụ).'
        ),
      PosProductType.material => (
          PosTheme.materialColor,
          Icons.science_outlined,
          'Nguyên vật liệu quản lý tồn, không hiện lưới bán POS. Dùng trong định lượng món / topping.',
        ),
      PosProductType.topping => (
          PosTheme.toppingColor,
          Icons.icecream_outlined,
          _toppingTrackStock
              ? 'Topping quản lý tồn, không hiện lưới bán chính — chọn khi bán món. Có thể khai định lượng NVL.'
              : 'Topping không quản lý tồn (bán không trừ kho), không hiện lưới bán chính — chọn khi bán món. Có thể khai định lượng NVL.',
        ),
      PosProductType.goods => (
          PosTheme.kiotBlue,
          Icons.inventory_2_outlined,
          'Hàng hóa quản lý tồn, bán trên POS. Muốn trừ nguyên liệu thay vì trừ món thành phẩm: khai Định lượng NVL.',
        ),
    };
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withOpacity(0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              tr(text),
              style: TextStyle(fontSize: 13, height: 1.35, color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _goodsBasicFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildProductTypeSelector(),
        if (_showSection(PosProductEditorSection.codes)) ...[
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codeCtrl,
                  decoration: PosTheme.inputDecoration(
                    label: 'Mã hàng',
                    hint: _autoCodeHint,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _barcodeCtrl,
                  decoration: _barcodeInputDecoration(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _nameCtrl,
          textInputAction: TextInputAction.done,
          decoration: PosTheme.inputDecoration(label: 'Tên hàng *'),
        ),
        const SizedBox(height: 12),
        _masterDropdown(
          label: 'Nhóm hàng',
          value: _categoryId,
          items: _categories,
          onChanged: (v) => setState(() => _categoryId = v),
          onCreate: _quickCreateCategory,
          manageKind: PosCatalogKind.category,
        ),
        if (_unitInBasics) ...[_unitField('Đơn vị tính'), const SizedBox(height: 12)],
        if (!_isCombo && _showSection(PosProductEditorSection.brand))
          _masterDropdown(
            label: 'Thương hiệu',
            value: _brandId,
            items: _brands,
            onChanged: (v) => setState(() => _brandId = v),
            onCreate: () => _quickCreate(
              'thương hiệu',
              _api.createPosProductBrand,
              (item) {
                _brands.add(item);
                _brandId = item.id;
              },
            ),
            manageKind: PosCatalogKind.brand,
          ),
        if (_isGoods && _showSection(PosProductEditorSection.supplier))
          _masterDropdown(
            label: 'Nhà cung cấp',
            value: _supplierId,
            items: _suppliers,
            onChanged: (v) => setState(() => _supplierId = v),
            onCreate: _openCreateSupplierFull,
            manageKind: PosCatalogKind.supplier,
          ),
      ],
    );
  }

  /// Dịch vụ — giống KiotViet: thông tin cơ bản + giá + đơn vị/thuộc tính.
  Widget _buildServiceInfoTab() {
    final wide = MediaQuery.sizeOf(context).width > 640;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _serviceBasicFields()),
                    const SizedBox(width: 20),
                    SizedBox(width: 200, child: _kiotImageBox(side: true)),
                  ],
                )
              : Column(
                  children: [
                    _kiotImageBox(),
                    const SizedBox(height: 16),
                    _serviceBasicFields(),
                  ],
                ),
          // Dịch vụ bán theo kg / giờ / m (giặt sấy, massage, in ấn…): bật «Bán số lẻ» để nhập 1,5.
          if (_showDecimalQtyChip) _retailQtyModeButtons(),
          _kvExpansion(
            title: _serviceBillingMode.isTimed ? 'Giá vốn, thuế, tích điểm' : 'Giá vốn, giá bán',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _costCtrl,
                        readOnly: _moneyKeypad,
                        onTap: () => _tapMoneyField(_costCtrl),
                        keyboardType: TextInputType.number,
                        inputFormatters: [ThousandSeparatorFormatter()],
                        enabled: _canViewCost,
                    decoration: PosTheme.inputDecoration(
                        label: _canViewCost ? 'Giá vốn' : 'Giá vốn (không có quyền xem)'),
                      ),
                    ),
                    // Dịch vụ tính giờ: giá bán nằm trong «Tính tiền theo thời gian» (giá giờ / giá block).
                    if (!_serviceBillingMode.isTimed) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _priceCtrl,
                          readOnly: _moneyKeypad,
                          onTap: () => _tapMoneyField(_priceCtrl),
                          keyboardType: TextInputType.number,
                          inputFormatters: [ThousandSeparatorFormatter()],
                          decoration: PosTheme.inputDecoration(label: _priceLabel),
                        ),
                      ),
                    ],
                  ],
                ),
                _buildLoyaltyPercentField(),
                _buildProductVatSection(),
                _kitchenPrinterSection(),
              ],
            ),
          ),
          if (_showSection(PosProductEditorSection.staffCommission))
            _kvExpansion(
              title: 'Hoa hồng nhân viên',
              subtitle: 'Cách tính hoa hồng khi gán nhân viên lúc bán',
              child: _buildCommissionSection(),
            ),
          if (_showSection(PosProductEditorSection.serviceBilling))
            _kvExpansion(
              title: _isRoomTimeProfile
                  ? 'Tính tiền theo thời gian (phòng / bàn)'
                  : 'Tính giờ / gói buổi',
              initiallyExpanded: _isRoomTimeProfile || _serviceBillingMode.isTimed,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Gym: thẻ / gói tập không tính giờ kiểu karaoke — ẩn bước «tính theo thời gian sử dụng».
                  if (!_isGymForm || _hadTimedMode)
                  PosTimedServiceSetup(
                    key: ValueKey('timed-setup-$_timedSetupEpoch'),
                    mode: _serviceBillingMode,
                    allowDayMode: _sellProfile == PosSellProfile.hotel,
                    onModeChanged: (m) => setState(() => _serviceBillingMode = m),
                    priceCtrl: _priceCtrl,
                    blockCtrl: _billRoundMinutesCtrl,
                    openingFeeCtrl: _openingFeeCtrl,
                    openingMinutesCtrl: _openingMinutesCtrl,
                    graceCtrl: _graceMinutesCtrl,
                    minBillCtrl: _minBillMinutesCtrl,
                    roundAfterCtrl: _roundAfterMinutesCtrl,
                    timeSurchargesJson: _timeSurchargesJson,
                    onTimeSurchargesChanged: (v) => _timeSurchargesJson = v,
                  ),
                  // Không tính giờ: giá cố định hoặc theo buổi / liệu trình (spa, gym).
                  if (!_serviceBillingMode.isTimed &&
                      !_isGymForm &&
                      (!_isRoomTimeProfile || _hadSessionPack)) ...[
                    const SizedBox(height: 8),
                    DropdownButtonFormField<PosServiceBillingMode>(
                      value: _serviceBillingMode == PosServiceBillingMode.perSession
                          ? PosServiceBillingMode.perSession
                          : PosServiceBillingMode.flat,
                      decoration: PosTheme.inputDecoration(label: 'Cách tính giá dịch vụ'),
                      items: [PosServiceBillingMode.flat, PosServiceBillingMode.perSession]
                          .map((m) => DropdownMenuItem(value: m, child: Text(tr(m.label))))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setState(() => _serviceBillingMode = v);
                      },
                    ),
                  ],
                  // Gym: thẻ / gói tập không có «thời lượng» buổi — ẩn cho form gọn.
                  if (!_serviceBillingMode.isTimed && (!_isGymForm || _hadDuration)) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _defaultDurationMinutesCtrl,
                    keyboardType: TextInputType.number,
                    decoration: PosTheme.inputDecoration(
                      label: 'Thời lượng mặc định (phút)',
                    ),
                  ),
                  ],
                  // Gói buổi / liệu trình / thẻ tập: chỉ spa / salon / gym dùng.
                  // Karaoke / bi-a / khách sạn tính theo giờ → ẩn để form gọn, đúng ngành.
                  if (!_isRoomTimeProfile || _hadSessionPack) ...[
                  // Thẻ theo thời gian lưu nội bộ 9999 buổi — không hiện số này (khách tưởng gói 9999 buổi).
                  if ((int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0) < 9999) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _sessionPackCountCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (v) => setState(() {
                      // Gói buổi: ĐVT «Gói» thay cho chữ điền sẵn.
                      if ((int.tryParse(v.trim()) ?? 0) > 0 && _unitIsAuto) {
                        _unitCtrl.text = 'Gói';
                      }
                    }),
                    decoration: PosTheme.inputDecoration(
                      label: 'Số buổi trong gói',
                      hint: '0 = không phải gói',
                    ),
                  ),
                  ],
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: (int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0) >= 9999,
                    title: Text(tr(_sellProfile == PosSellProfile.gym
                        ? 'Thẻ tập theo thời gian (không giới hạn buổi)'
                        : 'Thẻ dịch vụ theo thời gian (không giới hạn lượt)')),
                    subtitle: Text(tr(_sellProfile == PosSellProfile.gym
                        ? 'Thẻ tháng / quý / năm: khách tập bao nhiêu lần cũng được đến hết hạn. '
                            'Bán SL 3 = 3 kỳ; mua gia hạn khi thẻ còn hạn sẽ cộng nối tiếp.'
                        : 'Thẻ tháng / năm: khách dùng dịch vụ bao nhiêu lần cũng được đến hết hạn. '
                            'Bán SL 3 = 3 kỳ; mua gia hạn khi thẻ còn hạn sẽ cộng nối tiếp.')),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        _sessionPackCountCtrl.text = '9999';
                        // ĐVT điền sẵn không hợp thẻ → «Thẻ».
                        if (_unitIsAuto) _unitCtrl.text = 'Thẻ';
                        if ((int.tryParse(_sessionPackValidDaysCtrl.text.trim()) ?? 0) <= 0) {
                          _sessionPackValidDaysCtrl.text = '30';
                        }
                      } else {
                        _sessionPackCountCtrl.text = '';
                      }
                    }),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _sessionPackValidDaysCtrl,
                    keyboardType: TextInputType.number,
                    decoration: PosTheme.inputDecoration(
                      label: 'Hạn gói (ngày)',
                      hint: _sellProfile == PosSellProfile.gym
                          ? '0 = không hạn — liệu trình / thẻ tập'
                          : '0 = không hạn — liệu trình / thẻ dịch vụ',
                    ),
                  ),
                  // Khung giờ quét thẻ chỉ có nghĩa với máy check-in gym.
                  if (_sellProfile == PosSellProfile.gym &&
                      (int.tryParse(_sessionPackCountCtrl.text.trim()) ?? 0) > 0) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _gymHoursCtrl,
                      decoration: PosTheme.inputDecoration(
                        label: 'Khung giờ tập',
                        hint: 'vd 05:00-16:00 — trống = mọi giờ',
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        tr('Thẻ sáng / giờ thấp điểm: quét ngoài khung giờ thì không vào được. '
                            'Áp cho thẻ bán từ nay; thẻ đã bán sửa ở Check-in hội viên.'),
                        style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                      ),
                    ),
                  ],
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      tr('Combo 10 buổi: nhập 10 trên combo, hoặc đặt 1 buổi trên DV thành phần (massage) với SL 10.'),
                      style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                    ),
                  ),
                  ],
                  // Gói giờ đếm ngược (karaoke / phòng giờ / spa theo giờ) — gym không dùng.
                  // Ngoài khối «không phải ngành giờ»: trước đây karaoke / bi-a không thấy mục này.
                  if (!_isGymForm || _hadTimePackage) ...[
                  const SizedBox(height: 16),
                  _buildTimePackageSection(),
                  ],
                ],
              ),
            ),
          if (_showSection(PosProductEditorSection.unitsVariants) && !_serviceBillingMode.isTimed)
            _buildUnitsAttributesExpansion(),
          // Món pha chế / chế biến khai là dịch vụ (trà sữa, cà phê…) vẫn cần định lượng để trừ nguyên liệu —
          // trước đây form dịch vụ dạng một trang thiếu mục này (chỉ form nhiều tab có).
          if (_canHaveRecipe && _showSection(PosProductEditorSection.recipe))
          _kvSection(
            title: 'Định lượng nguyên vật liệu',
            subtitle:
                'Chọn NVL (loại Nguyên vật liệu). Khi bán, kho trừ đúng SL từng NVL — không in lên hóa đơn.',
            child: _buildRecipeSection(),
          ),
          _addSectionButton(),
        ],
      ),
    );
  }

  Widget _serviceBasicFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildProductTypeSelector(),
        if (_showSection(PosProductEditorSection.codes)) ...[
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codeCtrl,
                  decoration: PosTheme.inputDecoration(
                    label: 'Mã hàng',
                    hint: _autoCodeHint,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _barcodeCtrl,
                  decoration: _barcodeInputDecoration(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _nameCtrl,
          textInputAction: TextInputAction.done,
          decoration: PosTheme.inputDecoration(label: 'Tên dịch vụ *'),
        ),
        const SizedBox(height: 12),
        _masterDropdown(
          label: 'Nhóm dịch vụ',
          value: _categoryId,
          items: _categories,
          onChanged: (v) => setState(() => _categoryId = v),
          onCreate: _quickCreateCategory,
          manageKind: PosCatalogKind.category,
        ),
        if (_unitInBasics) ...[_unitField('Đơn vị tính'), const SizedBox(height: 12)],
        if (_showSection(PosProductEditorSection.brand))
          _masterDropdown(
            label: 'Thương hiệu',
            value: _brandId,
            items: _brands,
            onChanged: (v) => setState(() => _brandId = v),
            onCreate: () => _quickCreate(
              'thương hiệu',
              _api.createPosProductBrand,
              (item) {
                _brands.add(item);
                _brandId = item.id;
              },
            ),
            manageKind: PosCatalogKind.brand,
          ),
      ],
    );
  }

  /// Combo — giống KiotViet: thành phần + giá + vị trí + đơn vị/thuộc tính.
  Widget _buildComboInfoTab() {
    final wide = MediaQuery.sizeOf(context).width > 640;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _comboBasicFields()),
                    const SizedBox(width: 20),
                    SizedBox(width: 200, child: _kiotImageBox(side: true)),
                  ],
                )
              : Column(
                  children: [
                    _kiotImageBox(),
                    const SizedBox(height: 16),
                    _comboBasicFields(),
                  ],
                ),
          // Combo bán nửa set (lẩu, mâm…): thành phần trừ kho theo tỉ lệ.
          if (_showDecimalQtyChip) _retailQtyModeButtons(),
          _kvExpansion(
            title: 'Hàng thành phần — định lượng',
            subtitle:
                'Số lượng trên từng dòng là định lượng trong 1 combo. Khi bán, hàng hóa / NVL / topping tự trừ kho; dịch vụ không trừ.',
            initiallyExpanded: true,
            child: _buildComboComponentsSection(),
          ),
          _kvExpansion(
            title: 'Giá bán',
            // Chừa chỗ cho nhãn nổi của ô (bị cắt mép trên khi ô sát tiêu đề mục).
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _priceCtrl,
                    readOnly: _moneyKeypad,
                    onTap: () => _tapMoneyField(_priceCtrl),
                    keyboardType: TextInputType.number,
                    inputFormatters: [ThousandSeparatorFormatter()],
                    decoration: PosTheme.inputDecoration(label: _priceLabel),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: PosTheme.kiotBlueLight,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(tr('Tổng GT thành phần: ${_moneyFmt.format(_comboComponentsSum)}'),
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: PosTheme.kiotBlue,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            ),
          ),
          _buildProductVatSection(),
          _kitchenPrinterSection(),
          if (_showSection(PosProductEditorSection.staffCommission))
            _kvExpansion(
              title: 'Hoa hồng nhân viên',
              subtitle: 'Áp cho combo nếu bán cả gói 1 NV; thành phần dùng hoa hồng từng SP',
              child: _buildCommissionSection(),
            ),
          if (_showSection(PosProductEditorSection.locationWeight))
            _kvExpansion(
              title: 'Vị trí, trọng lượng',
              subtitle:
                  'Quản lý việc sắp xếp kho, vị trí bán hàng hoặc trọng lượng hàng hóa',
              child: Column(
                children: [
                  _masterDropdown(
                    label: 'Vị trí',
                    value: _locationId,
                    items: _locations,
                    onChanged: (v) => setState(() => _locationId = v),
                    onCreate: () => _quickCreate(
                      'vị trí',
                      _api.createPosStorageLocation,
                      (item) {
                        _locations.add(item);
                        _locationId = item.id;
                      },
                    ),
                    manageKind: PosCatalogKind.location,
                  ),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: _weightCtrl,
                          keyboardType: TextInputType.number,
                          decoration:
                              PosTheme.inputDecoration(label: 'Trọng lượng'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _weightUnit,
                          decoration: PosTheme.inputDecoration(label: 'ĐVT'),
                          items: [
                            DropdownMenuItem(value: 'g', child: Text(tr('g'))),
                            DropdownMenuItem(value: 'kg', child: Text(tr('kg'))),
                          ],
                          onChanged: (v) =>
                              setState(() => _weightUnit = v ?? 'g'),
                        ),
                      ),
                    ],
                  ),

                ],
              ),
            ),
          _addSectionButton(),
        ],
      ),
    );
  }

  Widget _comboBasicFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildProductTypeSelector(),
        if (_showSection(PosProductEditorSection.codes)) ...[
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codeCtrl,
                  decoration: PosTheme.inputDecoration(
                    label: 'Mã hàng',
                    hint: _autoCodeHint,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _barcodeCtrl,
                  decoration: _barcodeInputDecoration(),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _nameCtrl,
          textInputAction: TextInputAction.done,
          decoration: PosTheme.inputDecoration(label: 'Tên combo / gói *'),
        ),
        const SizedBox(height: 12),
        _masterDropdown(
          label: _sellProfile.usesSessionPackages ? 'Nhóm dịch vụ' : 'Nhóm hàng',
          value: _categoryId,
          items: _categories,
          onChanged: (v) => setState(() => _categoryId = v),
          onCreate: _quickCreateCategory,
          manageKind: PosCatalogKind.category,
        ),
        if (_unitInBasics) ...[_unitField('Đơn vị tính'), const SizedBox(height: 12)],
        const SizedBox(height: 12),
        _buildComboQtyField(),
      ],
    );
  }

  /// Topping đang tắt «Quản lý tồn kho» → ẩn ô tồn / định mức.
  bool get _toppingStockOff => _isToppingType && !_toppingTrackStock;

  /// Mục «Tồn kho» của topping: công tắc «Quản lý tồn kho» phía trên ô tồn.
  /// Tắt = bán không trừ / không chặn hết hàng (trân châu, thạch quán tự làm); bật = như phụ kiện bán kèm.
  Widget _toppingStockSwitchWrap(Widget stockFields) {
    if (!_isToppingType) return stockFields;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Quản lý tồn kho topping')),
          subtitle: Text(
            tr(_toppingTrackStock
                ? 'Bật — nhập số lượng, bán trừ kho, hết hàng thì không bán tiếp (phụ kiện bán kèm)'
                : 'Tắt — bán không trừ kho, không báo hết hàng (topping quán tự làm: trân châu, thạch…)'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          value: _toppingTrackStock,
          onChanged: (v) => setState(() => _toppingTrackStock = v),
        ),
        if (_toppingTrackStock) ...[
          const SizedBox(height: 8),
          stockFields,
        ] else
          Text(
            tr('Có khai Định lượng NVL thì khi bán vẫn trừ nguyên vật liệu.'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
      ],
    );
  }

  Widget _buildComboQtyField() {
    final fromComponents = _comboLines.isEmpty
        ? 0.0
        : computeComboSellableQty(_comboLines, allowFraction: _allowDecimalQty || _allowAreaQty);
    final hint = !_comboTrackStock
        ? 'Tắt: bán combo như dịch vụ, không nhập/trừ số lượng gói. Thành phần có kho vẫn trừ khi bán.'
        : fromComponents.isInfinite
            ? 'Bật: nhập số combo. Khi bán trừ tồn combo. Thành phần dịch vụ không trừ kho.'
            : 'Thành phần kho đủ khoảng ${PosQtyRules.format(fromComponents, allowDecimal: false)} combo. Khi bán trừ tồn combo và trừ kho chai/hộp.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Quản lý tồn kho combo')),
          subtitle: Text(
            tr(_comboTrackStock
                ? 'Bật — nhập số lượng gói, bán hết thì không bán tiếp'
                : 'Tắt — không giới hạn số gói, bán như dịch vụ'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          value: _comboTrackStock,
          onChanged: (v) => setState(() => _comboTrackStock = v),
        ),
        if (_comboTrackStock) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _stockCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: PosTheme.inputDecoration(
              label: 'Số lượng (tồn combo)',
              hint: 'VD: 5',
            ),
          ),
        ],
        const SizedBox(height: 4),
        Text(
          tr(hint),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
        ),
      ],
    );
  }

  Widget _buildCommissionSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<String>(
          value: _commissionMode,
          // Điện thoại: «% trên doanh thu dòng / phần combo» dài hơn ô — thiếu isExpanded thì tràn ~15px.
          isExpanded: true,
          decoration: PosTheme.inputDecoration(label: 'Cách tính hoa hồng'),
          items: [
            DropdownMenuItem(value: 'None', child: Text(tr('Không tính'))),
            DropdownMenuItem(
                value: 'PercentOfLine',
                child: Text(tr('% trên doanh thu dòng / phần combo'))),
            DropdownMenuItem(
                value: 'FixedPerUnit', child: Text(tr('Số tiền cố định / 1 lần'))),
            DropdownMenuItem(
                value: 'PercentOfCatalog',
                child: Text(tr('% trên giá niêm yết'))),
          ],
          onChanged: (v) => setState(() => _commissionMode = v ?? 'None'),
        ),
        if (_commissionMode == 'PercentOfLine' ||
            _commissionMode == 'PercentOfCatalog') ...[
          const SizedBox(height: 10),
          TextField(
            controller: _commissionPercentCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: PosTheme.inputDecoration(label: '% hoa hồng'),
          ),
        ],
        if (_commissionMode == 'FixedPerUnit') ...[
          const SizedBox(height: 10),
          TextField(
            controller: _commissionFixedCtrl,
            keyboardType: TextInputType.number,
            inputFormatters: [ThousandSeparatorFormatter()],
            decoration: PosTheme.inputDecoration(label: 'Hoa hồng cố định (đ)'),
          ),
        ],
        const SizedBox(height: 12),
        Text(tr('Gói nhiều buổi / combo liệu trình — hoa hồng tính:'),
            style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        SegmentedButton<bool>(
          segments: [
            ButtonSegment(
                value: false,
                icon: const Icon(Icons.point_of_sale, size: 18),
                label: Text(tr('1 lần khi bán'))),
            ButtonSegment(
                value: true,
                icon: const Icon(Icons.event_repeat, size: 18),
                label: Text(tr('Mỗi buổi làm'))),
          ],
          selected: {_commissionPerSession},
          onSelectionChanged: (v) => setState(() => _commissionPerSession = v.first),
        ),
        const SizedBox(height: 6),
        Text(
          tr(_commissionPerSession
              ? (_isCombo
                  ? 'Các liệu trình nhiều buổi trong combo: hoa hồng ghi cho NV làm từng buổi khi trừ buổi '
                      '(tiền 1 buổi = phần combo phân bổ ÷ số buổi, theo cách tính của từng dịch vụ). '
                      'Hàng hóa / DV 1 lần trong combo vẫn tính khi bán.'
                  : 'Chỉ áp dụng khi có «Số buổi». Mỗi lần trừ buổi → hoa hồng cho NV làm buổi đó '
                      '(tiền 1 buổi = tiền bán gói ÷ số buổi). Cố định = số tiền mỗi buổi.')
              : 'Hoa hồng ghi ngay khi bán cho NV được chọn trên hóa đơn (combo: chọn NV từng thành phần).'),
          style: TextStyle(fontSize: 12, color: SboxColors.slate600),
        ),
        // Gói PT: ngoài PT nhận mỗi buổi, NV bán gói (lễ tân / sale) nhận % doanh thu lúc bán.
        if (_commissionPerSession && !_isCombo) ...[
          const SizedBox(height: 10),
          TextField(
            controller: _sellerCommissionCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: PosTheme.inputDecoration(
              label: 'Hoa hồng người bán gói (%)',
              hint: 'vd 5 — NV bán gói nhận 5% tiền gói, PT vẫn nhận theo buổi',
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildComboComponentsSection() {
    final sellable = _comboLines.isEmpty
        ? 0.0
        : computeComboSellableQty(_comboLines, allowFraction: _allowDecimalQty || _allowAreaQty);
    final sellableHint = sellable.isInfinite
        ? 'Chỉ có dịch vụ / không có hàng kho — không giới hạn số lượng.'
        : sellable <= 0
            ? 'Hiện không đủ thành phần để bán combo.'
            : 'Có thể bán khoảng ${PosQtyRules.format(sellable, allowDecimal: false)} combo (theo thành phần ít nhất).';
    final sellableWarn = !sellable.isInfinite && sellable <= 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Hiện chi tiết thành phần khi bán')),
          subtitle: Text(
            tr('Bật: hiện danh sách hàng trong combo dưới tên (giống topping). Tắt: chỉ hiện tên combo.'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          value: _showComboComponentsOnSell,
          onChanged: (v) => setState(() => _showComboComponentsOnSell = v),
        ),
        const SizedBox(height: 8),
        TextField(
          readOnly: true,
          onTap: _addComboComponent,
          decoration: InputDecoration(
            hintText: tr('Thêm hàng hóa hoặc dịch vụ'),
            prefixIcon: const Icon(Icons.search, size: 20),
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: const BorderSide(color: PosTheme.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: const BorderSide(color: PosTheme.border),
            ),
          ),
        ),
        if (_comboLines.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            tr(sellableHint),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: sellableWarn
                  ? Colors.red.shade700
                  : SboxColors.warningText,
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_comboLines.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 32),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.all(color: PosTheme.border),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              tr('Chưa có thành phần. Thêm hàng hóa hoặc dịch vụ vào combo.'),
              style: TextStyle(color: SboxColors.slate600, fontSize: 13),
            ),
          )
        else
          Column(
            children: _comboLines.asMap().entries.map((e) {
              return _buildComboLineCard(e.key, e.value);
            }).toList(),
          ),
      ],
    );
  }

  Widget _buildComboLineCard(int i, PosComboLine c) {
    final lineCost = c.componentBasePrice * c.qty;
    final qtyText =
        '${PosQtyRules.format(c.qty, allowDecimal: true)}${c.componentUnitName.isNotEmpty ? ' ${c.componentUnitName}' : ''}';
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: PosTheme.border),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 4, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '${i + 1}.',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: SboxColors.slate700,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c.componentProductName,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (c.componentProductCode.isNotEmpty)
                        Text(
                          c.componentProductCode,
                          style: TextStyle(
                            fontSize: 12,
                            color: SboxColors.slate600,
                          ),
                        ),
                    ],
                  ),
                ),
                InkWell(
                  onTap: () async {
                    final q = await showComboComponentQtyDialog(
                      context,
                      initialQty: c.qty,
                    );
                    if (q == null || !mounted) return;
                    setState(() => _comboLines[i] = c.copyWith(qty: q));
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Text(
                      qtyText,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        decoration: TextDecoration.underline,
                        decorationStyle: TextDecorationStyle.dotted,
                      ),
                    ),
                  ),
                ),
                Text(
                  _moneyFmt.format(lineCost),
                  style: const TextStyle(fontSize: 13),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => _comboLines.removeAt(i)),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Hàng gia công: báo giá đo rộng × cao (mm) từng cửa, giá theo m² có tối thiểu mỗi bộ.
  Widget _packageSizeFields() {
    Widget f(TextEditingController c, String label) => Expanded(
          child: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            decoration: PosTheme.inputDecoration(label: label),
          ),
        );
    return Row(
      children: [
        f(_lengthCtrl, 'Dài (cm)'),
        const SizedBox(width: 8),
        f(_widthCtrl, 'Rộng (cm)'),
        const SizedBox(width: 8),
        f(_heightCtrl, 'Cao (cm)'),
      ],
    );
  }

  Widget _buildMadeToOrderSection() {
    return _kvSection(
      title: 'Hàng gia công',
      subtitle: 'Sản xuất theo đơn (cửa nhôm kính, nội thất…): báo giá nhập kích thước từng bộ.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr('Là hàng gia công')),
            subtitle: Text(
              tr('Mỗi lần chọn trên báo giá là một dòng: rộng × cao (mm) + số bộ.'),
              style: const TextStyle(fontSize: 12),
            ),
            value: _madeToOrder,
            onChanged: (v) => setState(() {
              _madeToOrder = v;
              if (!v) _priceByArea = false;
            }),
          ),
          if (_madeToOrder) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Tính giá theo m²')),
              subtitle: Text(
                tr('Giá bán ở trên là đơn giá / m². Giá 1 bộ = diện tích × đơn giá, không thấp hơn giá tối thiểu.'),
                style: const TextStyle(fontSize: 12),
              ),
              value: _priceByArea,
              onChanged: (v) => setState(() {
                _priceByArea = v;
                if (v && _unitCtrl.text.trim().isEmpty) _unitCtrl.text = 'm²';
              }),
            ),
            if (_priceByArea)
              TextField(
                controller: _minPerSetCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [ThousandSeparatorFormatter()],
                decoration: PosTheme.inputDecoration(
                  label: 'Giá tối thiểu mỗi bộ',
                  hint: 'VD: 1.500.000 — để trống nếu không áp',
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildProductWarrantySection() {
    final warranty = _showSection(PosProductEditorSection.warranty);
    final serial = _showSection(PosProductEditorSection.serial);
    final expiry = _showSection(PosProductEditorSection.expiry);
    return _kvSection(
      title: [
        if (warranty) 'Bảo hành',
        if (serial) 'Seri / IMEI',
        if (expiry) 'Lô / HSD',
      ].join(' · '),
      subtitle: warranty ? 'BH tính từ ngày bán.' : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (warranty)
            TextField(
              controller: _warrantyMonthsCtrl,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: PosTheme.inputDecoration(
                label: 'Thời hạn bảo hành (tháng)',
                hint: 'VD: 12 — để trống nếu không BH',
              ),
            ),
          if (serial)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Bắt buộc nhập seri máy khi bán')),
              subtitle: Text(tr('Mỗi đơn vị bán phải có seri riêng (máy điện tử, thiết bị...)'),
                style: TextStyle(fontSize: 12),
              ),
              value: _requiresSerial,
              onChanged: (v) => setState(() {
                _requiresSerial = v;
                if (v) {
                  _allowDecimalQty = false;
                  _allowAreaQty = false;
                  _areaLength = false;
                  _areaWidth = false;
                  _areaHeight = false;
                }
              }),
            ),
          if (expiry) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Theo dõi lô / HSD')),
              subtitle: Text(tr('Bắt buộc nhập HSD trên phiếu nhập hàng'),
                style: TextStyle(fontSize: 12),
              ),
              value: _trackExpiry,
              onChanged: (v) => setState(() => _trackExpiry = v),
            ),
            if (_trackExpiry) ...[
              const SizedBox(height: 4),
              TextField(
                controller: _expiryWarningDaysCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: PosTheme.inputDecoration(
                  label: 'Cảnh báo trước HSD (ngày)',
                  hint: 'Mặc định 30',
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// Tem cân tại quầy — hiện khi bật «Bán số lẻ».
  Widget _scaleLabelFields() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 12),
        Text(tr('Tem cân tại quầy (rau, thịt, cá… bán theo kg / mét)'),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _scalePluCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
                decoration: PosTheme.inputDecoration(
                  label: 'Mã PLU',
                  hint: 'Trống = tự gán khi in tem',
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _packShelfLifeCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: PosTheme.inputDecoration(
                  label: 'Dùng trong (ngày)',
                  hint: 'Từ ngày đóng gói',
                ),
              ),
            ),
          ],
        ),
],
    );
  }

  Widget _buildProductVatSection() {
    if (!_showSection(PosProductEditorSection.vat)) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('Thuế VAT (%)'),
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _productVatChip('KCT', exempt: true),
              _productVatChip('0%', rate: 0),
              _productVatChip('5%', rate: 5),
              _productVatChip('8%', rate: 8),
              _productVatChip('10%', rate: 10),
            ],
          ),
          if (_vatExempt)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(tr('Không chịu thuế GTGT — áp dụng khi cửa hàng chọn thuế theo từng mặt hàng'),
                style: TextStyle(fontSize: 11, color: SboxColors.slate600),
              ),
            ),
        ],
      ),
    );
  }

  Widget _productVatChip(String label, {double rate = 0, bool exempt = false}) {
    final selected =
        exempt ? _vatExempt : (!_vatExempt && _vatRate == rate);
    return ChoiceChip(
      label: Text(tr(label), style: const TextStyle(fontSize: 12)),
      selected: selected,
      onSelected: (_) {
        setState(() {
          if (exempt) {
            _vatExempt = true;
            _vatRate = 0;
          } else {
            _vatExempt = false;
            _vatRate = rate;
          }
        });
      },
      selectedColor: PosTheme.kiotBlueLight,
      labelStyle: TextStyle(
        color: selected ? PosTheme.kiotBlue : PosTheme.textPrimary,
        fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
      ),
    );
  }

  Widget _kvExpansion({
    required String title,
    String? subtitle,
    required Widget child,
    bool initiallyExpanded = false,
  }) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        initiallyExpanded: initiallyExpanded,
        title: Text(tr(title),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
        subtitle: subtitle != null
            ? Text(tr(subtitle),
                style: TextStyle(fontSize: 12, color: SboxColors.slate600))
            : null,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: child,
          ),
        ],
      ),
    );
  }

  List<double> get _areaQuickSizesPreview => parseAreaQuickSizes(_areaSizesCtrl.text);

  /// «0,6; 0,8» → «0.6;0.8» (máy chủ chuẩn hóa thêm lần nữa).
  String get _areaQuickSizesForSave =>
      _areaQuickSizesPreview.map((v) => v.toString()).join(';');

  void _loadAreaAxes(PosProduct? p) {
    _allowAreaQty = p?.allowAreaQty ?? false;
    // Giữ đúng các chiều đã cài cho hàng (trước đây luôn tick cả 3).
    _areaLength = p?.showAreaLength ?? false;
    _areaWidth = p?.showAreaWidth ?? false;
    _areaHeight = p?.showAreaHeight ?? false;
    _areaSizesCtrl.text = (p?.areaQuickSizes ?? const <double>[])
        .map((v) => formatPosDim(v))
        .join('; ');
  }

  void _setAreaMaster(bool on) {
    setState(() {
      if (on && !_requiresSerial) {
        _areaLength = true;
        _areaWidth = true;
        _areaHeight = true;
        _allowAreaQty = true;
        _allowDecimalQty = true;
      } else {
        _areaLength = false;
        _areaWidth = false;
        _areaHeight = false;
        _allowAreaQty = false;
      }
    });
  }

  /// Bật / tắt từng chiều — trước đây bỏ tick một chiều là tắt cả chế độ Dài·Rộng·Cao.
  void _setAreaAxis({bool? length, bool? width, bool? height}) {
    setState(() {
      if (length != null) _areaLength = length;
      if (width != null) _areaWidth = width;
      if (height != null) _areaHeight = height;
    });
  }

  Widget _buildAreaAxesSection() {
    final locked = _requiresSerial;
    final n = [_areaLength, _areaWidth, _areaHeight].where((v) => v).length;
    Widget axis(String label, bool value, void Function(bool) onChanged) {
      return CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(
          tr(label),
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        value: value,
        activeColor: PosTheme.kiotBlue,
        onChanged: locked ? null : (v) => onChanged(v ?? false),
      );
    }

    return _kvSection(
      title: 'Nhập số lượng theo Dài, Rộng, Cao',
      subtitle:
          'Tick các chiều cần nhập khi báo giá và bán hàng (ít nhất 2). Số lượng = các chiều nhân với nhau, vd. Rộng × Cao = m².',
      child: Column(
        children: [
          axis('Chiều dài', _areaLength, (v) => _setAreaAxis(length: v)),
          axis('Chiều rộng', _areaWidth, (v) => _setAreaAxis(width: v)),
          axis('Chiều cao', _areaHeight, (v) => _setAreaAxis(height: v)),
          const SizedBox(height: 8),
          TextField(
            controller: _areaSizesCtrl,
            enabled: !locked,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: PosTheme.inputDecoration(
              label: 'Kích thước chọn nhanh khi bán',
              hint: 'vd. 0,6; 0,8; 1,2; 2,4',
            ).copyWith(
              helperText: tr('Cách nhau bằng dấu «;». Khi bán hiện thành nút chạm để điền nhanh từng chiều.'),
              helperMaxLines: 2,
            ),
          ),
          if (_areaQuickSizesPreview.isNotEmpty)
            Container(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final v in _areaQuickSizesPreview)
                    Chip(
                      label: Text(formatPosDim(v)),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ),
          if (n == 1)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                tr('Cần chọn ít nhất 2 chiều.'),
                style: TextStyle(color: Colors.red.shade700, fontSize: 12),
              ),
            ),
          if (locked)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                tr('Hàng seri không nhập theo kích thước.'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate600),
              ),
            ),
        ],
      ),
    );
  }

  Widget _retailQtyModeButtons() {
    final locked = _requiresSerial;
    final decimal = _showDecimalQtyChip;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
      Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (decimal)
            FilterChip(
              avatar: Icon(
                _allowDecimalQty ? Icons.check : Icons.pin_outlined,
                size: 18,
                color: _allowDecimalQty
                    ? PosTheme.kiotBlue
                    : PosTheme.textSecondary,
              ),
              label: Text(
                tr(_allowDecimalQty ? 'Bán số lẻ: 1,5 · 1,45' : 'Bán số lẻ'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              selected: _allowDecimalQty,
              showCheckmark: false,
              selectedColor: PosTheme.kiotBlueLight,
              onSelected: locked
                  ? null
                  : (v) {
                      if (v) {
                        setState(() => _allowDecimalQty = true);
                      } else {
                        _setAreaMaster(false);
                        setState(() => _allowDecimalQty = false);
                      }
                    },
            ),
            // Bán theo kích thước (kính, vải, gỗ…) — gym không dùng.
            if (_sectionApplies(PosProductEditorSection.sizeMadeToOrder) &&
                _showSection(PosProductEditorSection.sizeMadeToOrder))
            FilterChip(
              avatar: Icon(
                _allowAreaQty ? Icons.straighten : Icons.straighten_outlined,
                size: 18,
                color:
                    _allowAreaQty ? PosTheme.kiotBlue : PosTheme.textSecondary,
              ),
              label: Text(
                tr('Dài · Rộng · Cao'),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              selected: _allowAreaQty,
              showCheckmark: false,
              selectedColor: PosTheme.kiotBlueLight,
              onSelected: locked ? null : _setAreaMaster,
            ),
          ],
        ),
      ),
          // Tem cân / PLU chỉ cho hàng có tồn kho (dịch vụ, combo không in tem cân).
          if (decimal && _allowDecimalQty && _tracksStock) _scaleLabelFields(),
        ],
      ),
    );
  }

  /// [side]: ảnh nhỏ đặt cạnh Tên/Nhóm (màn ngang) — không đẩy Giá vốn/Giá bán khuất xuống dưới.
  Widget _kiotImageBox({bool compact = false, bool side = false}) {
    final boxH = side ? 170.0 : (compact ? 200.0 : 260.0);
    return Column(
      children: [
        InkWell(
          onTap: _pickImage,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            width: double.infinity,
            height: boxH,
            decoration: BoxDecoration(
              border: Border.all(color: PosTheme.border),
              borderRadius: BorderRadius.circular(4),
              color: SboxColors.slate50,
            ),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.center,
            child: _editorImage(boxH),
          ),
        ),
        const SizedBox(height: 6),
        Text(tr(side ? 'Chạm để đổi ảnh · tối đa 2 MB' : 'Chạm để đổi ảnh. Ảnh mới thay ảnh cũ. Tối đa 2 MB.'),
          style: TextStyle(fontSize: 11, color: SboxColors.slate600),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  Widget _editorImage(double boxH) {
    if (_imageBase64 != null) {
      return Image.memory(
        base64Decode(_imageBase64!),
        fit: BoxFit.contain,
        width: double.infinity,
        height: boxH,
        gaplessPlayback: false,
      );
    }
    if (_imagePreviewUrl != null && _imagePreviewUrl!.isNotEmpty) {
      return PosProductImage(
        productId: widget.product?.id,
        imageUrl: _imagePreviewUrl,
        updatedAt: _imageStamp,
        size: boxH,
        borderRadius: 8,
        fit: BoxFit.contain,
      );
    }
    return _imagePlaceholder();
  }

  Widget _imagePlaceholder() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(Icons.add_photo_alternate_outlined,
            size: 36, color: SboxColors.slate500),
        const SizedBox(height: 8),
        Text(tr('Chụp hoặc chọn ảnh'),
            style: TextStyle(color: SboxColors.slate600, fontSize: 13)),
      ],
    );
  }

  Widget _kvSection({
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        const Divider(height: 24),
        Text(tr(title),
            style: const TextStyle(
                fontWeight: FontWeight.w600, fontSize: 16)),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(tr(subtitle),
              style: TextStyle(fontSize: 12, color: SboxColors.slate600)),
          const SizedBox(height: 12),
        ] else
          const SizedBox(height: 12),
        child,
      ],
    );
  }

  Map<String, dynamic> _productPatchForSetup() => {
        'name': _nameCtrl.text.trim(),
        'categoryId': _guidOrNull(_categoryId),
        'brandId': _guidOrNull(_brandId),
        'storageLocationId': _guidOrNull(_locationId),
        'supplierId': _guidOrNull(_supplierId),
        'productType': _type.apiValue,
        'description': _descCtrl.text.trim(),
        'saleQuickNotes': _saleQuickNotes
            .map((n) => n.trim())
            .where((n) => n.isNotEmpty)
            .toList(),
        'isTopping': _isToppingType || _isTopping,
        'allowToppings': _allowToppings && !_isTopping && !_isMaterial && !_isToppingType,
        'autoOpenToppingPopup': _autoOpenToppingPopup,
        'showComboComponentsOnSell': _isCombo && _showComboComponentsOnSell,
        'comboTrackStock': _isCombo && _comboTrackStock,
        'toppingTrackStock': !_isToppingType || _toppingTrackStock,
        if (!_isGoods) 'allowDecimalQty': _allowDecimalQty && _decimalQtyApplies,
        if (_isGoods) ...{
          'requiresSerial': _requiresSerial,
          'allowDecimalQty': _allowDecimalQty || _allowAreaQty,
          'allowAreaQty': _allowAreaQty,
          'allowAreaLength': _areaLength,
          'allowAreaWidth': _areaWidth,
          'allowAreaHeight': _areaHeight,
          'areaQuickSizes': _areaQuickSizesForSave,
          'isMadeToOrder': _madeToOrder,
          'priceByArea': _madeToOrder && _priceByArea,
          'minPricePerSet': _madeToOrder && _priceByArea
              ? (_parseNum(_minPerSetCtrl.text) > 0 ? _parseNum(_minPerSetCtrl.text) : null)
              : null,
        },
      'commissionMode': _commissionMode,
      'commissionPercent': _parseNum(_commissionPercentCtrl.text),
      'commissionFixed': _parseNum(_commissionFixedCtrl.text),
      'commissionPerSession': _commissionPerSession,
      'sellerCommissionPercent': _commissionPerSession ? _parseNum(_sellerCommissionCtrl.text) : 0,
      'loyaltyPercent': _loyaltyPercentValue,
        'toppings': (_allowToppings && !_isTopping)
            ? _toppingOptions
                .map((t) => {
                      'toppingProductId': t.toppingProductId,
                      'extraPrice': t.extraPrice,
                      'sortOrder': t.sortOrder,
                    })
                .toList()
            : <Map<String, dynamic>>[],
        'toppingGroupIds': _isTopping
          ? <String>[]
          : _toppingGroupIds.where(_isValidGuid).toList(),
      'costPrice': _parseNum(_costCtrl.text),
      'basePrice': _parseNum(_priceCtrl.text),
      'vatRate': _vatExempt ? 0 : _vatRate,
      'vatExempt': _vatExempt,
      if (!_hasVariants || _usesSharedUnitStock)
        'onHandQty': _isService || (_isCombo && !_comboTrackStock)
            ? 0
            : _parseNum(_stockCtrl.text),
      'reservedQty': widget.product?.reservedQty ?? 0,
      if (widget.product != null) 'originalOnHandQty': _stockLoadedQty,
        if (_isGoods) ...{
          'minStockQty': _parseNum(_minStockCtrl.text),
          'maxStockQty': _parseNum(_maxStockCtrl.text),
          if (_weightCtrl.text.trim().isNotEmpty)
            'weight': _parseNum(_weightCtrl.text),
          'weightUnit': _weightUnit,
        'lengthCm':
            _lengthCtrl.text.trim().isEmpty ? null : _parseNum(_lengthCtrl.text),
        'widthCm':
            _widthCtrl.text.trim().isEmpty ? null : _parseNum(_widthCtrl.text),
        'heightCm':
            _heightCtrl.text.trim().isEmpty ? null : _parseNum(_heightCtrl.text),
        },
        'isDirectSale': _directSale,
        'isFavorite': widget.product?.isFavorite ?? false,
        'baseUnitName': _unitName,
      };

  List<UnitAttributeRowInput> _attributeRowsForSetup() {
    if (_variantAttrs.isNotEmpty) {
      return _variantAttrs
          .map((a) => UnitAttributeRowInput(
                attributeId: a.attributeId,
                attributeName: a.attributeName,
                valuesText: a.valuesText,
              ))
          .toList();
    }
    final grouped = <String, UnitAttributeRowInput>{};
    for (final a in _attributeValues) {
      final name = a.attributeName.trim();
      if (name.isEmpty) continue;
      final existing = grouped[name];
      if (existing != null) {
        grouped[name] = UnitAttributeRowInput(
          attributeId: a.attributeId,
          attributeName: name,
          valuesText: '${existing.valuesText}, ${a.value}',
        );
      } else {
        grouped[name] = UnitAttributeRowInput(
          attributeId: a.attributeId,
          attributeName: name,
          valuesText: a.value,
        );
      }
    }
    return grouped.values.toList();
  }

  Future<void> _openUnitAttributeSetup({bool addMore = false}) async {
    if (_blockSaveWhileIncomplete()) return;
    // Form sạch trước khi mở hộp size: hộp tự ghi server xong thì form vẫn sạch
    // (trước đây báo «Thành công» rồi đóng form lại hỏi «Dữ liệu chưa được lưu»).
    // Form đã có sửa khác chưa lưu thì giữ trạng thái bẩn — các sửa đó chưa ghi.
    final wasClean = !_isDirty;
    final result = await showUnitAttributeSetupDialog(
      context,
      input: UnitAttributeSetupInput(
        baseUnitName: _unitName,
        basePrice: _parseNum(_priceCtrl.text),
        costPrice: _parseNum(_costCtrl.text),
        baseDirectSale: _directSale,
        productCode:
            _codeCtrl.text.trim().isEmpty ? null : _codeCtrl.text.trim(),
        barcode:
            _barcodeCtrl.text.trim().isEmpty ? null : _barcodeCtrl.text.trim(),
        extraUnits: _units.where((u) => !u.isBaseUnit).toList(),
        attributeRows: _attributeRowsForSetup(),
        variants: _variants,
        productId: _isEditing ? widget.product!.id : null,
        productPatch: _isEditing ? _productPatchForSetup() : null,
        startInAddMoreMode: addMore,
        focusVariantId: widget.unitSetupFocusVariantId,
        sizeMode: _sellProfile == PosSellProfile.restaurant,
      ),
    );
    if (result == null || !mounted) return;

    _applyUnitAttributeSetupResult(result);

    if (_isEditing) {
      await _loadProductDetail(widget.product!.id);
      await _loadVariants(widget.product!.id, rebuildAttrs: false);
      setState(() {
        _variantAttrs
          ..clear()
          ..addAll(result.attributeRows.map((a) {
            final row = _VariantAttrRow();
            row.attributeId = a.attributeId;
            row.attributeName = a.attributeName;
            row.valuesText = a.valuesText;
            return row;
          }));
        _attributeValues
          ..clear()
          ..addAll(result.attributeRows.expand((a) {
            return a.valuesText
                .split(RegExp(r'[,;]'))
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .map((v) => PosProductAttribute(
                      attributeId: a.attributeId,
                      attributeName: a.attributeName,
                      value: v,
                    ));
          }));
      });
      // Đồng bộ _variants từ server — nguồn đúng cho số hàng cùng loại
      if (_variants.length != result.variants.length) {
        setState(() {});
      }
      if (_variants.isEmpty &&
          (result.extraUnits.isNotEmpty || result.variants.isNotEmpty)) {
        NotificationOverlayManager().showError(
          title: 'Dữ liệu chưa được lưu',
          message: tr('Đơn vị tính và biến thể chưa lưu được. Mở lại phần này rồi lưu lần nữa.'),
        );
      } else {
        if (wasClean && mounted) _cleanSig = _formSig();
        if (result.variants.isNotEmpty || result.extraUnits.isNotEmpty) {
          NotificationOverlayManager().showSuccess(
            title: 'Thành công',
            message: tr('Đã lưu thiết lập đơn vị tính và thuộc tính.'),
          );
        }
      }
    } else {
      NotificationOverlayManager().showWarning(
        title: 'Chưa lưu lên máy chủ',
        message: tr('Bấm «Lưu» trên form hàng hóa để ghi đơn vị tính và biến thể vào hệ thống.'),
      );
    }

    if (result.addAnotherSameType && mounted) {
      await _openUnitAttributeSetup();
    }
  }

  void _applyUnitAttributeSetupResult(UnitAttributeSetupResult result) {
    setState(() {
      _unitCtrl.text = result.baseUnitName;
      _priceCtrl.text = _fmtInputMoney(result.basePrice);
      _costCtrl.text = _fmtInputMoney(result.costPrice);
      _directSale = result.baseDirectSale;
      if (result.productCode != null && result.productCode!.isNotEmpty) {
        _codeCtrl.text = result.productCode!;
      }
      if (result.barcode != null) {
        _barcodeCtrl.text = result.barcode!;
      }
      _units = result.extraUnits;
      _variantAttrs
        ..clear()
        ..addAll(result.attributeRows.map((a) {
          final row = _VariantAttrRow();
          row.attributeId = a.attributeId;
          row.attributeName = a.attributeName;
          row.valuesText = a.valuesText;
          return row;
        }));
      _attributeValues
        ..clear()
        ..addAll(result.attributeRows.expand((a) {
          return a.valuesText
              .split(RegExp(r'[,;]'))
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .map((v) => PosProductAttribute(
                    attributeId: a.attributeId,
                    attributeName: a.attributeName,
                    value: v,
                  ));
        }));
      _variants = result.variants;
    });
  }

  /// Sau khi nạp từ server, ưu tiên số lượng thực tế trên DB.
  int get _displayVariantCount =>
      _variants.isNotEmpty ? _variants.length : _expectedVariantCount();

  int _expectedVariantCount() {
    if (_variantAttrs.isEmpty) return _variants.length;
    var combos = 1;
    for (final a in _variantAttrs) {
      final values = a.valuesText
          .split(RegExp(r'[,;]'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .length;
      if (values > 0) combos *= values;
    }
    final unitCount = _units.where((u) => !u.isBaseUnit).length;
    final multiplier = unitCount > 0 ? unitCount : 1;
    return combos * multiplier;
  }

  /// Form không hiện mục «Đơn vị tính cơ bản» (quán ăn, spa, combo, nguyên liệu…) thì ô đơn vị nằm ngay dưới nhóm hàng:
  /// trước đây ô này bị ẩn mà món vẫn lưu «Cái». Dịch vụ tính giờ có đơn vị theo cách tính nên không hỏi.
  bool get _unitInBasics =>
      _editorPrefsLoaded &&
      !(_isService && _serviceBillingMode.isTimed) &&
      !((_isGoods || _isService) && _showSection(PosProductEditorSection.unitsVariants));

  /// Ô đơn vị + nút chọn nhanh. Nút ghi đúng chữ sẽ lưu nên không dịch: bảng dịch chung hiểu «Cái» là giống cái.
  Widget _unitField(String label) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _unitCtrl,
            decoration: PosTheme.inputDecoration(label: label, hint: _autoUnit),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            children: [
              for (final u in posQuickUnitNames(_sellProfile, _type))
                ChoiceChip(
                  label: Text(u),
                  selected: _unitCtrl.text.trim().toLowerCase() == u.toLowerCase(),
                  onSelected: (_) => setState(() => _unitCtrl.text = u),
                ),
            ],
          ),
        ],
      );

  Widget _buildUnitsAttributesExpansion() {
    final baseName = _unitName;
    final extraUnits = _units.where((u) => !u.isBaseUnit).toList();
    final narrow = MediaQuery.sizeOf(context).width < 520;
    final sizeMode = _sellProfile == PosSellProfile.restaurant;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // —— Đơn vị cơ bản (tách riêng) ——
        _kvSection(
          title: 'Đơn vị tính cơ bản',
          // Dịch vụ không giữ tồn — đừng nói «quản lý tồn kho».
          subtitle: _isService
              ? 'Đơn vị bán (Ly, Phần…). Dịch vụ không giữ tồn.'
              : 'Đơn vị nhỏ nhất dùng để quản lý tồn kho (vd: Cái, Kg, Chai).',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _unitField('Tên đơn vị cơ bản *'),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: SboxColors.slate50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: PosTheme.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '1 $baseName',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(tr('Giá bán: ${_moneyFmt.format(_parseNum(_priceCtrl.text))}'),
                      style: const TextStyle(
                        fontSize: 13,
                        color: PosTheme.kiotBlue,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // —— Đơn vị quy đổi (tách riêng) ——
        _kvSection(
          // F&B: đơn vị phụ là size (M, L) — không nói chuyện quy đổi thùng / lốc.
          title: sizeMode ? 'Size' : 'Đơn vị quy đổi',
          subtitle: sizeMode
              ? 'Mỗi size một giá bán (vd M, L).'
              : 'Đơn vị bán lớn hơn, có hệ số quy đổi về đơn vị cơ bản (vd: Thùng = 24 Cái).',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (extraUnits.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(tr(sizeMode
                      ? 'Chưa có size. Thêm nếu món bán nhiều size (M, L…).'
                      : 'Chưa có đơn vị quy đổi. Thêm nếu bán theo lốc/thùng/hộp…'),
                    style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                  ),
                )
              else
                ...extraUnits.map((u) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: PosTheme.border),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                trLabel(u.unitName),
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              if (!sizeMode)
                                Text(
                                  '1 ${u.unitName} = ${_qtyText(u.conversionRate)} $baseName',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: SboxColors.slate700,
                                  ),
                                ),
                              Text(tr('Giá: ${_moneyFmt.format(u.basePrice)}'),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: PosTheme.kiotBlue,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          color: PosTheme.kiotBlue,
                          onPressed: _openUnitAttributeSetup,
                          tooltip: tr('Sửa'),
                        ),
                      ],
                    ),
                  );
                }),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _openUnitAttributeSetup,
                  icon: const Icon(Icons.add, size: 18),
                  label: Text(tr(sizeMode ? 'Thêm size' : 'Thêm đơn vị quy đổi')),
                  style: TextButton.styleFrom(foregroundColor: PosTheme.kiotBlue),
                ),
              ),
            ],
          ),
        ),
        // —— Thuộc tính / hàng cùng loại ——
        if (_showSection(PosProductEditorSection.unitsVariants))
          _kvSection(
            title: 'Hàng cùng loại / thuộc tính',
            subtitle: 'Sinh mã riêng theo màu, size… (tuỳ chọn).',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_variants.isEmpty && extraUnits.isEmpty)
                  Text(tr('Chưa có thuộc tính. Dùng «Thiết lập» để thêm màu, size…'),
                    style: TextStyle(fontSize: 12, color: SboxColors.slate600),
                  )
                else
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: narrow ? 420 : 520,
                      ),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(color: PosTheme.border),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Column(
                          children: [
                            Container(
                              color: SboxColors.slate50,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              child: Row(
                                children: [
                                  SizedBox(
                                      width: 120,
                                      child: Text(tr('Đơn vị'),
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600))),
                                  SizedBox(
                                      width: 100,
                                      child: Text(tr('Mã hàng'),
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600))),
                                  SizedBox(
                                      width: 80,
                                      child: Text(tr('Giá vốn'),
                                          textAlign: TextAlign.right,
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600))),
                                  SizedBox(
                                      width: 80,
                                      child: Text(tr('Giá bán'),
                                          textAlign: TextAlign.right,
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600))),
                                  if (!_isService)
                                  SizedBox(
                                      width: 60,
                                      child: Text(tr('Tồn'),
                                          textAlign: TextAlign.right,
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600))),
                                ],
                              ),
                            ),
                            if (_variants.isNotEmpty)
                              ..._variants.map((v) => Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 6),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                            width: 120,
                                            child: Text(trLabel(v.name),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 12))),
                                        SizedBox(
                                            width: 100,
                                            child: Text(tr(v.skuCode),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                    fontSize: 11))),
                                        SizedBox(
                                            width: 80,
                                            child: Text(
                                                tr(_moneyFmt.format(
                                                    v.costPrice.round())),
                                                textAlign: TextAlign.right,
                                                style: const TextStyle(
                                                    fontSize: 11))),
                                        SizedBox(
                                            width: 80,
                                            child: Text(
                                                tr(_moneyFmt.format(
                                                    v.basePrice.round())),
                                                textAlign: TextAlign.right,
                                                style: const TextStyle(
                                                    fontSize: 11))),
                                        if (!_isService)
                                        SizedBox(
                                            width: 60,
                                            child: Text(
                                                tr(v.onHandQty.toStringAsFixed(0)),
                                                textAlign: TextAlign.right,
                                                style: const TextStyle(
                                                    fontSize: 11))),
                                      ],
                                    ),
                                  ))
                            else
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 6),
                                child: Row(
                                  children: [
                                    SizedBox(
                                        width: 120,
                                        child: Text(trLabel(baseName),
                                            style: const TextStyle(
                                                fontSize: 12))),
                                    SizedBox(
                                        width: 100,
                                        child: Text(
                                            tr(_codeCtrl.text.trim().isEmpty
                                                ? '—'
                                                : _codeCtrl.text.trim()),
                                            style: const TextStyle(
                                                fontSize: 11))),
                                    SizedBox(
                                        width: 80,
                                        child: Text(
                                            tr(_moneyFmt.format(
                                                _parseNum(_costCtrl.text)
                                                    .round())),
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(
                                                fontSize: 11))),
                                    SizedBox(
                                        width: 80,
                                        child: Text(
                                            tr(_moneyFmt.format(
                                                _parseNum(_priceCtrl.text)
                                                    .round())),
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(
                                                fontSize: 11))),
                                    if (!_isService)
                                    SizedBox(
                                        width: 60,
                                        child: Text(
                                            tr(_parseNum(_stockCtrl.text)
                                                .toStringAsFixed(0)),
                                            textAlign: TextAlign.right,
                                            style: const TextStyle(
                                                fontSize: 11))),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _openUnitAttributeSetup,
                  icon: const Icon(Icons.tune, size: 18),
                  label: Text(tr('Thiết lập đơn vị & thuộc tính')),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: PosTheme.kiotBlue,
                    side: const BorderSide(color: PosTheme.kiotBlue),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _inlineUnitRow({
    required String label,
    required String conversion,
    required double price,
    bool isBase = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(tr(label), style: const TextStyle(fontSize: 13)),
          ),
          Expanded(
            child: Text(tr(conversion), style: TextStyle(fontSize: 12, color: SboxColors.slate700)),
          ),
          Expanded(
            child: Text(
              tr(NumberFormat('#,##0', 'vi_VN').format(price.round())),
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          if (!isBase)
            IconButton(
              icon: const Icon(Icons.delete_outline, size: 18, color: Colors.red),
              onPressed: _openUnitAttributeSetup,
              tooltip: tr('Sửa trong thiết lập'),
            ),
        ],
      ),
    );
  }

  Widget _inlineVariantRow(PosProductVariant v) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(flex: 2, child: Text(trLabel(v.name), style: const TextStyle(fontSize: 12))),
          Expanded(child: Text(tr(v.skuCode), style: const TextStyle(fontSize: 11))),
          Expanded(child: Text(tr(NumberFormat('#,##0', 'vi_VN').format(v.costPrice.round())), textAlign: TextAlign.right, style: const TextStyle(fontSize: 11))),
          Expanded(child: Text(tr(NumberFormat('#,##0', 'vi_VN').format(v.basePrice.round())), textAlign: TextAlign.right, style: const TextStyle(fontSize: 11))),
          Expanded(child: Text(tr(v.onHandQty.toStringAsFixed(0)), textAlign: TextAlign.right, style: const TextStyle(fontSize: 11))),
        ],
      ),
    );
  }

  Widget _inlineUnitPreviewRow(
    String unit,
    String code,
    double cost,
    double price,
    double stock,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        children: [
          Expanded(flex: 2, child: Text(tr(unit), style: const TextStyle(fontSize: 12))),
          Expanded(child: Text(tr(code.isEmpty ? '—' : code), style: const TextStyle(fontSize: 11))),
          Expanded(child: Text(tr(NumberFormat('#,##0', 'vi_VN').format(cost.round())), textAlign: TextAlign.right, style: const TextStyle(fontSize: 11))),
          Expanded(child: Text(tr(NumberFormat('#,##0', 'vi_VN').format(price.round())), textAlign: TextAlign.right, style: const TextStyle(fontSize: 11))),
          Expanded(child: Text(tr(stock.toStringAsFixed(0)), textAlign: TextAlign.right, style: const TextStyle(fontSize: 11))),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    return Material(
      elevation: 4,
      color: Colors.white,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Checkbox(
                value: _directSale,
                activeColor: PosTheme.primary,
                onChanged: (_isMaterial || _isToppingType)
                    ? null
                    : (v) => setState(() => _directSale = v ?? true),
              ),
              Expanded(
                child: Text(tr('Bán trực tiếp (hiện trên POS)'),
                    style: TextStyle(fontSize: 13)),
              ),
              TextButton(
                onPressed: _saving ? null : _requestClose,
                child: Text(tr('Bỏ qua')),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _saving ? null : _save,
                style: PosTheme.filledButtonStyle,
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(tr('Lưu')),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInfoTab() {
    final wide = MediaQuery.sizeOf(context).width > 720;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: wide
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _infoFields()),
                const SizedBox(width: 16),
                SizedBox(width: 300, child: _imageBox()),
              ],
            )
          : Column(
              children: [
                _imageBox(),
                const SizedBox(height: 16),
                _infoFields(),
              ],
            ),
    );
  }

  Widget _imageBox() {
    return Column(
      children: [
        SizedBox(
          height: 340,
          width: double.infinity,
          child: Container(
            decoration: BoxDecoration(
              border: Border.all(color: PosTheme.border),
              borderRadius: BorderRadius.circular(14),
              color: Colors.white,
            ),
            clipBehavior: Clip.antiAlias,
            alignment: Alignment.center,
            child: _editorImage(340),
          ),
        ),
        TextButton.icon(
          onPressed: _pickImage,
          icon: const Icon(Icons.photo_camera_outlined, color: PosTheme.primary),
          label: Text(tr('Chụp / chọn ảnh'), style: TextStyle(color: PosTheme.primary)),
        ),
      ],
    );
  }

  Widget _infoFields() {
    final nameLabel =
        _isService ? 'Tên dịch vụ *' : 'Tên hàng *';
    return Column(
      children: [
        if (!_isService) ...[
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _codeCtrl,
                  decoration: PosTheme.inputDecoration(
                    label: 'Mã hàng',
                    hint: _autoCodeHint,
                  ),
                ),
              ),
              if (_isGoods) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _barcodeCtrl,
                    decoration: _barcodeInputDecoration(),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _nameCtrl,
          decoration: PosTheme.inputDecoration(label: nameLabel),
        ),
        const SizedBox(height: 12),
        _masterDropdown(
          label: _isService ? 'Nhóm dịch vụ' : 'Nhóm hàng',
          value: _categoryId,
          items: _categories,
          onChanged: (v) => setState(() => _categoryId = v),
          onCreate: _quickCreateCategory,
          manageKind: PosCatalogKind.category,
        ),
        if (!_isCombo)
          _masterDropdown(
            label: 'Thương hiệu',
            value: _brandId,
            items: _brands,
            onChanged: (v) => setState(() => _brandId = v),
            onCreate: () => _quickCreate(
              'thương hiệu',
              _api.createPosProductBrand,
              (item) {
                _brands.add(item);
                _brandId = item.id;
              },
            ),
            manageKind: PosCatalogKind.brand,
          ),
        if (_isGoods)
          _masterDropdown(
            label: 'Vị trí',
            value: _locationId,
            items: _locations,
            onChanged: (v) => setState(() => _locationId = v),
            onCreate: () => _quickCreate(
              'vị trí',
              _api.createPosStorageLocation,
              (item) {
                _locations.add(item);
                _locationId = item.id;
              },
            ),
            manageKind: PosCatalogKind.location,
          ),
        if (_isService) ...[
          const SizedBox(height: 16),
          _buildRecipeSection(),
        ],
      ],
    );
  }

  Widget _buildPriceStockTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _costCtrl,
                  readOnly: _moneyKeypad,
                  onTap: () => _tapMoneyField(_costCtrl),
                  keyboardType: TextInputType.number,
                  inputFormatters: [ThousandSeparatorFormatter()],
                  enabled: _canViewCost,
                    decoration: PosTheme.inputDecoration(
                        label: _canViewCost ? 'Giá vốn' : 'Giá vốn (không có quyền xem)'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _priceCtrl,
                  readOnly: _moneyKeypad,
                  onTap: () => _tapMoneyField(_priceCtrl),
                  keyboardType: TextInputType.number,
                  inputFormatters: [ThousandSeparatorFormatter()],
                  decoration: PosTheme.inputDecoration(label: _priceLabel),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _masterDropdown(
            label: 'Nhà cung cấp',
            value: _supplierId,
            items: _suppliers,
            onChanged: (v) => setState(() => _supplierId = v),
            onCreate: _openCreateSupplierFull,
            manageKind: PosCatalogKind.supplier,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _stockCtrl,
                  enabled: _canEditMainStock,
                  keyboardType: TextInputType.number,
                  decoration: PosTheme.inputDecoration(
                    label: _stockFieldLabel,
                    hint: _stockFieldHint,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _minStockCtrl,
                  keyboardType: TextInputType.number,
                  decoration: PosTheme.inputDecoration(label: 'Tồn thấp nhất'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _maxStockCtrl,
                  keyboardType: TextInputType.number,
                  decoration: PosTheme.inputDecoration(label: 'Tồn cao nhất'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _weightCtrl,
                  keyboardType: TextInputType.number,
                  decoration: PosTheme.inputDecoration(label: 'Trọng lượng'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _weightUnit,
                  decoration: PosTheme.inputDecoration(label: 'ĐVT'),
                  items: [
                    DropdownMenuItem(value: 'g', child: Text(tr('g'))),
                    DropdownMenuItem(value: 'kg', child: Text(tr('kg'))),
                  ],
                  onChanged: (v) => setState(() => _weightUnit = v ?? 'g'),
                ),
              ),
            ],
          ),

                  const SizedBox(height: 8),
                  Text(tr('Kích thước đóng gói (cm) — dùng ước tính cước vận chuyển'),
                    style: TextStyle(fontSize: 12, color: SboxColors.textSecondary),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _lengthCtrl,
                          keyboardType: TextInputType.number,
                          decoration:
                              PosTheme.inputDecoration(label: 'Dài (cm)'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _widthCtrl,
                          keyboardType: TextInputType.number,
                          decoration:
                              PosTheme.inputDecoration(label: 'Rộng (cm)'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _heightCtrl,
                          keyboardType: TextInputType.number,
                          decoration:
                              PosTheme.inputDecoration(label: 'Cao (cm)'),
                        ),
                      ),
                    ],
                  ),
        ],
      ),
    );
  }

  Widget _buildPriceTab() {
    final priceLabel = _isService ? 'Giá dịch vụ' : 'Giá bán';
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _costCtrl,
                  readOnly: _moneyKeypad,
                  onTap: () => _tapMoneyField(_costCtrl),
                  keyboardType: TextInputType.number,
                  inputFormatters: [ThousandSeparatorFormatter()],
                  enabled: _canViewCost,
                    decoration: PosTheme.inputDecoration(
                        label: _canViewCost ? 'Giá vốn' : 'Giá vốn (không có quyền xem)'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _priceCtrl,
                  readOnly: _moneyKeypad,
                  onTap: () => _tapMoneyField(_priceCtrl),
                  keyboardType: TextInputType.number,
                  inputFormatters: [ThousandSeparatorFormatter()],
                  decoration: PosTheme.inputDecoration(label: priceLabel),
                ),
              ),
            ],
          ),
          if (_isCombo) ...[
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: PosTheme.primaryLight,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: PosTheme.primary.withOpacity(0.3)),
              ),
              child: Text(tr('Tổng giá thành phần: ${_moneyFmt.format(_comboComponentsSum)}'),
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  color: PosTheme.primaryDark,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildUnitsTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _unitCtrl,
            decoration: PosTheme.inputDecoration(label: 'Đơn vị cơ bản'),
          ),
          const SizedBox(height: 16),
          Text(tr('Đơn vị quy đổi'),
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          if (_units.isEmpty)
            Text(tr('Chưa có đơn vị quy đổi'),
                style: TextStyle(color: PosTheme.textSecondary))
          else
            ..._units.map((u) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    title: Text(tr(u.unitName +
                        (u.isBaseUnit ? ' (cơ bản)' : ' = ${_qtyText(u.conversionRate)}'))),
                    subtitle: Text(tr('Giá: ${_moneyFmt.format(u.basePrice)}'
                        '${(u.barcode ?? '').isEmpty ? '' : ' · Mã vạch: ${u.barcode}'}')),
                    onTap: u.isBaseUnit || !_isEditing ? null : () => _editExtraUnit(u),
                    trailing: u.isBaseUnit || !_isEditing
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.delete_outline, size: 18),
                            onPressed: () async {
                              final res = await _api.deletePosProductUnit(
                                  widget.product!.id, u.id);
                              if (res['isSuccess'] == true) {
                                setState(() => _units.remove(u));
                              }
                            },
                          ),
                  ),
                )),
          if (_isEditing)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _addExtraUnit,
                icon: const Icon(Icons.add, color: PosTheme.primary),
                label: Text(tr('Thêm đơn vị'),
                    style: TextStyle(color: PosTheme.primary)),
              ),
            ),
          const Divider(height: 32),
          Text(tr('Thuộc tính'),
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          ..._attributeValues.asMap().entries.map((e) {
            final i = e.key;
            final a = e.value;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      initialValue: a.attributeName,
                      decoration:
                          PosTheme.inputDecoration(label: 'Tên thuộc tính'),
                      onChanged: (v) => _attributeValues[i] =
                          PosProductAttribute(
                        attributeId: a.attributeId,
                        attributeName: v,
                        value: a.value,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      initialValue: a.value,
                      decoration: PosTheme.inputDecoration(label: 'Giá trị'),
                      onChanged: (v) => _attributeValues[i] =
                          PosProductAttribute(
                        attributeId: a.attributeId,
                        attributeName: a.attributeName,
                        value: v,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () =>
                        setState(() => _attributeValues.removeAt(i)),
                  ),
                ],
              ),
            );
          }),
          TextButton.icon(
            onPressed: () => setState(() => _attributeValues.add(
                PosProductAttribute(
                    attributeId: '', attributeName: '', value: ''))),
            icon: const Icon(Icons.add, color: PosTheme.primary),
            label: Text(tr('Thêm thuộc tính'),
                style: TextStyle(color: PosTheme.primary)),
          ),
        ],
      ),
    );
  }

  Widget _buildVariantsTab() {
    if (!_isEditing) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(tr('Lưu sản phẩm trước để quản lý biến thể'),
            textAlign: TextAlign.center,
            style: TextStyle(color: PosTheme.textSecondary),
          ),
        ),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Tạo biến thể từ thuộc tính'),
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 4),
          Text(tr('Nhập tên thuộc tính và các giá trị cách nhau bởi dấu phẩy'),
            style: TextStyle(fontSize: 12, color: PosTheme.textSecondary),
          ),
          const SizedBox(height: 12),
          ..._variantAttrs.asMap().entries.map((e) {
            final i = e.key;
            final a = e.value;
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      initialValue: a.attributeName,
                      decoration:
                          PosTheme.inputDecoration(label: 'Thuộc tính'),
                      onChanged: (v) => a.attributeName = v,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      initialValue: a.valuesText,
                      decoration: PosTheme.inputDecoration(
                        label: 'Giá trị',
                        hint: 'Đỏ, Xanh, Vàng',
                      ),
                      onChanged: (v) => a.valuesText = v,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _variantAttrs.removeAt(i)),
                  ),
                ],
              ),
            );
          }),
          Row(
            children: [
              TextButton.icon(
                onPressed: () =>
                    setState(() => _variantAttrs.add(_VariantAttrRow())),
                icon: const Icon(Icons.add, color: PosTheme.primary),
                label: Text(tr('Thêm thuộc tính'),
                    style: TextStyle(color: PosTheme.primary)),
              ),
              const Spacer(),
              FilledButton.icon(
                onPressed: _generatingVariants ? null : _generateVariants,
                style: PosTheme.filledButtonStyle,
                icon: _generatingVariants
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.auto_fix_high, size: 18),
                label: Text(tr('Tạo biến thể')),
              ),
            ],
          ),
          const Divider(height: 32),
          Text(tr('Biến thể (${_variants.length})'),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 8),
          if (_variants.isEmpty)
            Text(tr('Chưa có biến thể'),
                style: TextStyle(color: PosTheme.textSecondary))
          else
            ..._variants.map((v) => _variantCard(v)),
        ],
      ),
    );
  }

  Widget _variantCard(PosProductVariant v) {
    final priceCtrl =
        TextEditingController(text: v.basePrice.toStringAsFixed(0));
    final costCtrl = TextEditingController(text: v.costPrice.toStringAsFixed(0));
    final unitOnly = variantIsBaseUnitOnly(v);
    final stockCtrl = TextEditingController(
        text: v.onHandQty.toStringAsFixed(0));
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(trLabel(v.name),
                style: const TextStyle(fontWeight: FontWeight.w600)),
            if (v.skuCode.isNotEmpty)
              Text(tr('SKU: ${v.skuCode}'),
                  style: TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: costCtrl,
                    keyboardType: TextInputType.number,
                    enabled: _canViewCost,
                    decoration: PosTheme.inputDecoration(
                        label: _canViewCost ? 'Giá vốn' : 'Giá vốn (không có quyền xem)'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: priceCtrl,
                    keyboardType: TextInputType.number,
                    decoration: PosTheme.inputDecoration(label: _priceLabel),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: stockCtrl,
                    enabled: !unitOnly,
                    keyboardType: TextInputType.number,
                    decoration: PosTheme.inputDecoration(
                      label: unitOnly ? 'Tồn (quy đổi)' : 'Tồn',
                      hint: unitOnly ? 'Sửa ô Tồn kho chính theo đơn vị cơ bản' : null,
                    ),
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () {
                  final updated = PosProductVariant(
                    id: v.id,
                    skuCode: v.skuCode,
                    barcode: v.barcode,
                    name: v.name,
                    attributeJson: v.attributeJson,
                    costPrice: _parseNum(costCtrl.text),
                    basePrice: _parseNum(priceCtrl.text),
                    onHandQty: _parseNum(stockCtrl.text),
                    isActive: v.isActive,
                  );
                  _updateVariant(updated);
                },
                child: Text(tr('Lưu biến thể'),
                    style: TextStyle(color: PosTheme.primary)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComboTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTypeUsageNote(),
          const SizedBox(height: 12),
          Text(
            tr('Tổng giá thành phần: ${_moneyFmt.format(_comboComponentsSum)}'),
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: PosTheme.primaryDark,
            ),
          ),
          const SizedBox(height: 16),
          _buildComboComponentsSection(),
        ],
      ),
    );
  }

  Widget _buildDescTab() {
    const padding = EdgeInsets.fromLTRB(20, 16, 20, 24);
    return SingleChildScrollView(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Mô tả'),
              style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14)),
          const SizedBox(height: 8),
          _kiotDescToolbar(),
          const SizedBox(height: 8),
          TextField(
            controller: _descCtrl,
            maxLines: 10,
            minLines: 10,
            decoration: InputDecoration(
              hintText: tr('Mô tả chi tiết sản phẩm…'),
              filled: true,
              fillColor: Colors.white,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: PosTheme.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: PosTheme.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide:
                    const BorderSide(color: PosTheme.kiotBlue, width: 1.5),
              ),
              contentPadding: const EdgeInsets.all(12),
            ),
          ),
          const SizedBox(height: 20),
          Text(tr('Ghi chú nhanh khi bán hàng'),
            style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
          ),
          const SizedBox(height: 8),
          PosSaleQuickNotesListEditor(
            notes: _saleQuickNotes,
            onChanged: (v) => setState(() => _saleQuickNotes = v),
          ),
          const SizedBox(height: 20),
          Text(tr('Tùy chọn thêm'),
            style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
          ),
          const SizedBox(height: 4),
          Text(tr('Giống ghi chú nhanh: hiện dạng chip khi bán, nhưng có giá phụ thu / trừ tồn SP.'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          const SizedBox(height: 8),
          // Bỏ công tắc «Đây là hàng tùy chọn thêm» trên hàng hóa / dịch vụ / combo: máy chủ luôn lưu false cho các
          // loại này, bật lên chỉ xóa sạch tùy chọn của món. Món dùng làm tùy chọn → chọn loại «Topping».
          if (!_isTopping && !_isMaterial && !_isToppingType) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Cho phép tùy chọn thêm khi bán')),
              subtitle: Text(tr('Hiện chip chọn trên dòng hóa đơn (giống ghi chú nhanh)'),
                style: TextStyle(fontSize: 12),
              ),
              value: _allowToppings,
              onChanged: (v) => setState(() {
                _allowToppings = v;
                if (!v) _toppingOptions = [];
              }),
            ),
            if (_allowToppings) ...[
              const SizedBox(height: 8),
              ..._toppingOptions.asMap().entries.map((e) {
                final i = e.key;
                final t = e.value;
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(trLabel(t.toppingProductName)),
                  subtitle: Text(tr('+${_fmtInputMoney(t.extraPrice)} đ'),
                    style: const TextStyle(color: PosTheme.kiotBlue),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _toppingOptions.removeAt(i)),
                  ),
                );
              }),
              OutlinedButton.icon(
                onPressed: _pickToppingProduct,
                icon: const Icon(Icons.add, size: 18),
                label: Text(tr('Thêm tùy chọn cho món này')),
              ),
            ],
            const Divider(height: 28),
            Row(
              children: [
                Expanded(
                  child: Text(tr('Topping (nhóm dùng chung)'),
                    style: TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
                  ),
                ),
                TextButton(
                  onPressed: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const PosToppingGroupsScreen(),
                      ),
                    );
                    await _loadToppingGroups();
                  },
                  child: Text(tr('Quản lý nhóm')),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(tr('Chọn nhóm topping đã tạo sẵn — mọi món gắn cùng nhóm dùng chung danh sách.'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
            const SizedBox(height: 8),
            if (_availableToppingGroups.isEmpty)
              Text(tr('Chưa có nhóm — nhấn «Quản lý nhóm» để tạo.'),
                style: TextStyle(fontSize: 12, color: SboxColors.slate600),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: _availableToppingGroups.map((g) {
                  final on = _toppingGroupIds.contains(g.id);
                  return FilterChip(
                    label: Text(
                      '${g.name} (${g.items.length})',
                      style: const TextStyle(fontSize: 12),
                    ),
                    selected: on,
                    onSelected: (v) => setState(() {
                      if (v) {
                        _toppingGroupIds = [..._toppingGroupIds, g.id];
                      } else {
                        _toppingGroupIds =
                            _toppingGroupIds.where((id) => id != g.id).toList();
                      }
                    }),
                  );
                }).toList(),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('Tự mở popup topping khi thêm món')),
              subtitle: Text(tr('Khi món có nhóm topping — hỏi ngay lúc thêm vào giỏ'),
                style: TextStyle(fontSize: 12),
              ),
              value: _autoOpenToppingPopup,
              onChanged: (v) => setState(() => _autoOpenToppingPopup = v),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _loadToppingGroups() async {
    final res = await _api.getPosToppingGroups();
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is List) {
      setState(() {
        _availableToppingGroups = (res['data'] as List)
            .whereType<Map>()
            .map((e) => PosProductToppingGroup.fromJson(
                Map<String, dynamic>.from(e)))
            .toList();
      });
    }
  }

  Future<void> _pickToppingProduct() async {
    final qCtrl = TextEditingController();
    List<PosProduct> results = [];
    var loading = true;

    Future<void> search(StateSetter setModal, String q) async {
      setModal(() => loading = true);
      final res = await _api.getPosProducts(
        page: 1,
        pageSize: 40,
        productType: PosProductType.topping,
        search: q.trim().isEmpty ? null : q.trim(),
      );
      final items = <PosProduct>[];
      if (res['isSuccess'] == true) {
        final data = res['data'];
        final raw = data is Map
            ? (data['items'] ?? data['Items'])
            : null;
        if (raw is List) {
          for (final e in raw) {
            if (e is! Map) continue;
            final p = PosProduct.fromJson(Map<String, dynamic>.from(e));
            if (p.id == widget.product?.id) continue;
            items.add(p);
          }
        }
      }
      setModal(() {
        results = items;
        loading = false;
      });
    }

    final picked = await showDialog<PosProduct>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModal) {
            if (loading && results.isEmpty) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                search(setModal, '');
              });
            }
            return AlertDialog(
              title: Text(tr('Chọn hàng topping')),
              content: SizedBox(
                width: 420,
                height: 420,
                child: Column(
                  children: [
                    TextField(
                      controller: qCtrl,
                      decoration: InputDecoration(
                        hintText: tr('Tìm theo tên / mã…'),
                        prefixIcon: Icon(Icons.search),
                      ),
                      onSubmitted: (v) => search(setModal, v),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: loading
                          ? const Center(child: CircularProgressIndicator())
                          : ListView.builder(
                              itemCount: results.length,
                              itemBuilder: (_, i) {
                                final p = results[i];
                                final already = _toppingOptions
                                    .any((t) => t.toppingProductId == p.id);
                                return ListTile(
                                  enabled: !already,
                                  title: Text(trLabel(p.name)),
                                  subtitle: Text(tr('${p.productCode} · ${_fmtInputMoney(p.basePrice)} đ'),
                                  ),
                                  onTap: already
                                      ? null
                                      : () => Navigator.pop(ctx, p),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Đóng')),
                ),
                TextButton(
                  onPressed: () => search(setModal, qCtrl.text),
                  child: Text(tr('Tìm')),
                ),
              ],
            );
          },
        );
      },
    );
    qCtrl.dispose();
    if (picked == null || !mounted) return;
    setState(() {
      _toppingOptions = [
        ..._toppingOptions,
        PosProductToppingOption(
          id: '',
          toppingProductId: picked.id,
          toppingProductName: picked.name,
          extraPrice: picked.basePrice,
          sortOrder: _toppingOptions.length,
        ),
      ];
      // Gợi ý đánh dấu hàng topping nếu chưa.
    });
  }

  Widget _kiotDescToolbar() {
    Widget btn(IconData icon, String tip) => Tooltip(
          message: tr(tip),
          child: InkWell(
            onTap: () {},
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, size: 18, color: PosTheme.textSecondary),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: PosTheme.border),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
        color: SboxColors.slate50,
      ),
      // Cuộn ngang: 11 nút (~362 px) tràn 8 px trên điện thoại 390 px.
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            btn(Icons.format_bold, 'In đậm'),
            btn(Icons.format_italic, 'In nghiêng'),
            btn(Icons.format_underlined, 'Gạch chân'),
            const VerticalDivider(width: 16),
            btn(Icons.format_align_left, 'Căn trái'),
            btn(Icons.format_align_center, 'Căn giữa'),
            btn(Icons.format_align_right, 'Căn phải'),
            const VerticalDivider(width: 16),
            btn(Icons.format_list_bulleted, 'Danh sách'),
            btn(Icons.format_list_numbered, 'Danh sách số'),
            const VerticalDivider(width: 16),
            btn(Icons.link, 'Liên kết'),
            btn(Icons.image_outlined, 'Ảnh'),
          ],
        ),
      ),
    );
  }

  Widget _masterDropdown({
    required String label,
    required String? value,
    required List<PosCatalogItem> items,
    required ValueChanged<String?> onChanged,
    required VoidCallback onCreate,
    PosCatalogKind? manageKind,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: DropdownButtonFormField<String>(
              value: items.any((c) => c.id == value) ? value : null,
              // Tên NCC / vị trí dài («Đại lý bia Sài Gòn – Phú Nhuận») tràn trên điện thoại.
              isExpanded: true,
              decoration: PosTheme.inputDecoration(label: label),
              items: items
                  .map((c) => DropdownMenuItem(
                      value: c.id, child: Text(trLabel(c.name), overflow: TextOverflow.ellipsis)))
                  .toList(),
              onChanged: onChanged,
            ),
          ),
          if (manageKind != null)
            TextButton(
              onPressed: () => _manageCatalog(manageKind),
              child: Text(tr('Quản lý'),
                style: TextStyle(
                  color: _isGoods
                      ? PosTheme.textSecondary
                      : PosTheme.textSecondary,
                ),
              ),
            ),
          TextButton(
            onPressed: onCreate,
            child: Text(tr('Tạo mới'),
              style: TextStyle(
                color: _isGoods ? PosTheme.kiotBlue : PosTheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _addExtraUnit() => _editExtraUnit();

  /// Thêm / sửa đơn vị quy đổi (tên, quy đổi, giá, mã vạch riêng — vd mã thùng).
  Future<void> _editExtraUnit([PosProductUnit? unit]) async {
    if (!_isEditing) return;
    String num(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();
    final nameCtrl = TextEditingController(text: unit?.unitName ?? '');
    final rateCtrl = TextEditingController(text: unit == null ? '1' : num(unit.conversionRate));
    final priceCtrl = TextEditingController(text: unit == null ? '0' : num(unit.basePrice));
    final barcodeCtrl = TextEditingController(text: unit?.barcode ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(unit == null ? 'Thêm đơn vị quy đổi' : 'Sửa đơn vị ${unit.unitName}')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: PosTheme.inputDecoration(label: 'Tên đơn vị'),
            ),
            TextField(
              controller: rateCtrl,
              decoration: PosTheme.inputDecoration(
                label: 'Quy đổi (× đơn vị cơ bản)',
              ),
              keyboardType: TextInputType.number,
            ),
            TextField(
              controller: priceCtrl,
              decoration: PosTheme.inputDecoration(label: _priceLabel),
              keyboardType: TextInputType.number,
            ),
            TextField(
              controller: barcodeCtrl,
              decoration: PosTheme.inputDecoration(label: 'Mã vạch đơn vị (vd mã thùng)').copyWith(
                helperText: tr('Quét mã này khi bán → thêm đúng 1 đơn vị; in tem đơn vị đúng mã'),
                suffixIcon: PosBarcodeScanIcon(controller: barcodeCtrl, iconSize: 20),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('Hủy')),
          ),
          FilledButton(
            style: PosTheme.filledButtonStyle,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr(unit == null ? 'Thêm' : 'Lưu')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final body = {
      'unitName': nameCtrl.text.trim(),
      'conversionRate': double.tryParse(rateCtrl.text.replaceAll(',', '.')) ?? 1,
      'basePrice': double.tryParse(priceCtrl.text.replaceAll('.', '').replaceAll(',', '.')) ?? 0,
      'isDirectSale': unit?.isDirectSale ?? true,
      'barcode': barcodeCtrl.text.trim(),
    };
    final res = unit == null
        ? await _api.createPosProductUnit(widget.product!.id, body)
        : await _api.updatePosProductUnit(widget.product!.id, unit.id, body);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] is Map) {
      final saved = PosProductUnit.fromJson(Map<String, dynamic>.from(res['data'] as Map));
      setState(() {
        final i = unit == null ? -1 : _units.indexOf(unit);
        if (i >= 0) {
          _units[i] = saved;
        } else {
          _units.add(saved);
        }
      });
      invalidatePosConversionUnits(widget.product!.id);
    } else {
      NotificationOverlayManager().showError(
        title: unit == null ? 'Không thêm được đơn vị' : 'Không lưu được đơn vị',
        message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _loadRecipeLines(String productId) async {
    final res = await _api.getPosRecipeLines(productId);
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() {
      _recipeLines = (res['data'] as List)
          .map((e) => PosComboLine.fromJson(e as Map<String, dynamic>))
          .toList();
    });
  }

  Widget _buildRecipeSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          readOnly: true,
          onTap: _addRecipeComponent,
          decoration: InputDecoration(
            hintText: tr('Thêm nguyên vật liệu'),
            prefixIcon: const Icon(Icons.search, size: 20),
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        if (_recipeSizes.isNotEmpty) _buildRecipeSizeBar(),
        if (_recipeLines.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              tr('Không bắt buộc. Để trống = không trừ NVL khi bán.'),
              style: TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
          ),
        if (_recipeLines.any((c) => c.sizeKey == _recipeSizeKey)) ...[
          const SizedBox(height: 8),
          Table(
            columnWidths: const {
              0: FlexColumnWidth(3),
              1: FlexColumnWidth(1.2),
              2: FlexColumnWidth(1.4),
              3: FixedColumnWidth(40),
            },
            children: [
              TableRow(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(tr('NVL'),
                        style: const TextStyle(
                            fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                  Text(tr('SL / 1 món'),
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w600)),
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(tr('ĐVT'),
                        style: const TextStyle(
                            fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(),
                ],
              ),
              ..._recipeLines.asMap().entries
                  .where((e) => e.value.sizeKey == _recipeSizeKey)
                  .map((e) {
                final i = e.key;
                final c = e.value;
                return TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        c.componentProductName.isNotEmpty
                            ? c.componentProductName
                            : c.componentProductCode,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: TextFormField(
                        // Khóa theo size + NVL: chuyển chip size thì ô nhập dựng lại đúng số của size đó
                        // (không khóa → ô giữ số của size trước, vd «Mọi size» hiện 150 của L).
                        key: ValueKey('recipe:${c.sizeKey ?? '*'}:${c.componentProductId}'),
                        initialValue: c.qty == c.qty.roundToDouble()
                            ? c.qty.toStringAsFixed(0)
                            : c.qty.toString(),
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          isDense: true,
                          border: OutlineInputBorder(),
                          contentPadding:
                              EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                        ),
                        onChanged: (raw) {
                          final q = double.tryParse(
                                  raw.replaceAll(',', '.').trim()) ??
                              c.qty;
                          setState(() => _recipeLines[i] = c.copyWith(qty: q));
                        },
                      ),
                    ),
                    Padding(
                      // Lề trái: ĐVT dính sát ô số lượng trông như bị ô che («ml» thành «m|»).
                      padding: const EdgeInsets.fromLTRB(8, 6, 0, 6),
                      child: Text(
                        c.componentUnitName.isNotEmpty
                            ? c.componentUnitName
                            : '—',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      visualDensity: VisualDensity.compact,
                      onPressed: () =>
                          setState(() => _recipeLines.removeAt(i)),
                    ),
                  ],
                );
              }),
            ],
          ),
        ],
      ],
    );
  }

  /// Chọn size để khai định lượng riêng: «Mọi size» + từng size. Size chưa khai riêng dùng «Mọi size».
  Widget _buildRecipeSizeBar() {
    final sizes = _recipeSizes;
    final selected = _recipeSizeKey;
    final selectedOwn = _recipeLines.where((c) => c.sizeKey == selected).length;
    final baseCount = _recipeLines.where((c) => c.sizeKey == null).length;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(tr('Định lượng theo size'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: Text(tr(_unitCtrl.text.trim().isEmpty
                    ? 'Mọi size'
                    : 'Mọi size (${_unitCtrl.text.trim()})')),
                selected: selected == null,
                onSelected: (_) => setState(() => _recipeSizeKey = null),
              ),
              for (final s in sizes)
                ChoiceChip(
                  label: Text(_recipeLines.any((c) => c.sizeKey == s.key) ? '${s.label} ✓' : s.label),
                  selected: selected == s.key,
                  onSelected: (_) => setState(() => _recipeSizeKey = s.key),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            tr(selected == null
                ? 'Dùng cho mọi size chưa khai riêng. Bấm vào size (vd L) để khai lượng khác.'
                : selectedOwn == 0
                    ? 'Size này đang dùng định lượng «Mọi size». Thêm NVL hoặc chép rồi sửa số lượng.'
                    : 'Size này dùng định lượng riêng bên dưới (thay cho «Mọi size»).'),
            style: TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
          if (selected != null && selectedOwn == 0 && baseCount > 0)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.copy_all_outlined, size: 18),
                label: Text(tr('Chép từ «Mọi size» để sửa')),
                onPressed: () => setState(() {
                  _recipeLines.addAll([
                    for (final c in _recipeLines.where((c) => c.sizeKey == null).toList())
                      c.copyWith(variantId: _keyVariant(selected), unitId: _keyUnit(selected)),
                  ]);
                }),
              ),
            ),
          if (selected != null && selectedOwn > 0)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.undo, size: 18),
                label: Text(tr('Bỏ định lượng riêng — dùng «Mọi size»')),
                onPressed: () => setState(() => _recipeLines.removeWhere((c) => c.sizeKey == selected)),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _addRecipeComponent() async {
    final existingIds = _recipeLines
        .where((c) => c.sizeKey == _recipeSizeKey)
        .map((c) => c.componentProductId)
        .toSet();
    final prod = await PosComboComponentPicker.show(
      context,
      api: _api,
      excludeProductId: widget.product?.id,
      excludeComponentIds: existingIds,
      materialsPreferred: true,
    );
    if (prod == null || !mounted) return;
    if (_recipeLines.any((c) => c.componentProductId == prod.id && c.sizeKey == _recipeSizeKey)) {
      NotificationOverlayManager().showError(
        title: 'Đã có NVL',
        message: tr('«${prod.name}» đã nằm trong định lượng'),
      );
      return;
    }
    final qty = await showComboComponentQtyDialog(context, perWhat: 'món');
    if (qty == null || !mounted) return;
    setState(() {
      _recipeLines.add(PosComboLine(
        id: '',
        componentProductId: prod.id,
        componentProductCode: prod.productCode,
        componentProductName: prod.name,
        qty: qty,
        componentOnHandQty: prod.onHandQty,
        componentBasePrice: prod.basePrice,
        componentUnitName: prod.baseUnitName,
        variantId: _keyVariant(_recipeSizeKey),
        unitId: _keyUnit(_recipeSizeKey),
      ));
    });
  }

  Future<void> _addComboComponent() async {
    final existingIds =
        _comboLines.map((c) => c.componentProductId).toSet();
    final prod = await PosComboComponentPicker.show(
      context,
      api: _api,
      excludeProductId: widget.product?.id,
      excludeComponentIds: existingIds,
    );
    if (prod == null || !mounted) return;

    final existingIdx =
        _comboLines.indexWhere((c) => c.componentProductId == prod.id);
    if (existingIdx >= 0) {
      NotificationOverlayManager().showError(
        title: 'Đã có thành phần',
        message: tr('«${prod.name}» đã nằm trong combo'),
      );
      return;
    }

    final qty = await showComboComponentQtyDialog(context);
    if (qty == null || !mounted) return;

    setState(() {
      _comboLines.add(PosComboLine(
        id: '',
        componentProductId: prod.id,
        componentProductCode: prod.productCode,
        componentProductName: prod.name,
        qty: qty,
        componentOnHandQty: prod.onHandQty,
        componentBasePrice: prod.basePrice,
        componentUnitName: prod.baseUnitName,
        componentProductType: prod.productType.name,
        commissionMode: prod.commissionMode,
        commissionPercent: prod.commissionPercent,
        commissionFixed: prod.commissionFixed,
        trackStock: prod.productType.tracksInventory,
      ));
    });
  }
}
