import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_product.dart';
import '../models/pos_purchase.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/pos_sell_stock_patch.dart';
import '../utils/pos_qty_rules.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/loading_widget.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import '../widgets/pos/pos_supplier_form_dialog.dart';
import '../widgets/pos/pos_mobile_widgets.dart';
import '../widgets/pos/pos_purchase_toolbar.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/pos/pos_purchase_product_search_bar.dart';
import '../widgets/pos/pos_purchase_entry_tools.dart';
import '../widgets/pos/pos_unit_qty_convert.dart' show loadPosConversionUnits;
import '../utils/pos_doc_status.dart';
import '../utils/pos_mutation_result.dart';
import '../utils/pos_purchase_product_lookup.dart';
import '../utils/pos_purchase_receipt_print.dart';
import '../widgets/pos/pos_barcode_keyboard_scope.dart';
import '../widgets/pos_barcode_scanner.dart';
import '../utils/screen_refresh_notifier.dart';
import 'pos/pos_product_editor_page.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../widgets/pos/pos_serial_list_dialog.dart';

import '../theme/sbox_tokens.dart';
const _blue = SboxColors.brand600;

enum _PurchaseLineColumn {
  stt('STT'),
  code('Mã hàng'),
  name('Tên hàng'),
  unit('ĐVT'),
  qty('Số lượng'),
  cost('Đơn giá'),
  discount('Giảm giá'),
  vat('VAT'),
  total('Thành tiền');

  const _PurchaseLineColumn(this.label);
  final String label;
}

Set<_PurchaseLineColumn> _defaultPurchaseColumns() => {
      _PurchaseLineColumn.stt,
      _PurchaseLineColumn.code,
      _PurchaseLineColumn.name,
      _PurchaseLineColumn.unit,
      _PurchaseLineColumn.qty,
      _PurchaseLineColumn.cost,
      _PurchaseLineColumn.discount,
      _PurchaseLineColumn.vat,
      _PurchaseLineColumn.total,
    };

class _EditorLine {
  final String productId;
  final String productCode;
  final String productName;
  /// Không final: dòng lấy từ phiếu cũ / nháp điện thoại mang ĐVT quy đổi làm «ĐVT gốc» — nạp xong bảng ĐVT thì sửa lại.
  String baseUnitName;
  String? variantId;
  List<PosProductVariant> variants;
  /// ĐVT theo file Excel / nháp khi chưa nạp danh sách biến thể.
  String? unitNameHint;
  /// Giá đang là giá tự gợi ý (giá vốn / giá nhập gần nhất): đổi NCC / ĐVT thì cập nhật theo; gõ giá là thôi.
  bool priceAuto = true;
  final FocusNode qtyFocus = FocusNode();
  final FocusNode costFocus = FocusNode();
  /// ĐVT quy đổi trong bảng đơn vị của hàng (VD Thùng = 24 Lon) — nhập theo thùng, server đổi ra lon.
  List<PosProductUnit> extraUnits = const [];
  String? extraUnitId;
  /// Giá vốn / đơn vị cơ bản — để gợi ý giá nhập khi đổi ĐVT.
  double baseCost = 0;
  final TextEditingController qtyCtrl;
  final TextEditingController costCtrl;
  final TextEditingController discountCtrl;
  final TextEditingController lineNoteCtrl;
  final TextEditingController lotNoCtrl;
  double vatRate;
  bool vatExempt;
  bool costIncludesVat;
  bool trackExpiry;
  bool allowDecimalQty;
  /// Hàng bắt buộc seri: phải nhập đủ seri từng máy khi nhập kho.
  bool requiresSerial;
  List<String> serials;
  DateTime? manufactureDate;
  DateTime? expiryDate;

  static const vatOptions = <double>[0, 5, 8, 10];

  _EditorLine({
    required this.productId,
    required this.productCode,
    required this.productName,
    this.baseUnitName = 'Cái',
    this.variantId,
    this.variants = const [],
    double qty = 1,
    double cost = 0,
    double discount = 0,
    this.vatRate = 0,
    this.vatExempt = false,
    this.costIncludesVat = false,
    this.trackExpiry = false,
    this.allowDecimalQty = false,
    this.requiresSerial = false,
    List<String>? serials,
    this.manufactureDate,
    this.expiryDate,
    String? lineNote,
    String? lotNo,
  })  : serials = serials ?? <String>[],
        qtyCtrl = TextEditingController(
          text: PosQtyRules.formatInput(qty),
        ),
        costCtrl = TextEditingController(text: cost.toStringAsFixed(0)),
        discountCtrl = TextEditingController(text: discount.toStringAsFixed(0)),
        lineNoteCtrl = TextEditingController(text: lineNote ?? ''),
        lotNoCtrl = TextEditingController(text: lotNo ?? '');

  String get lineKey => '$productId:${variantId ?? extraUnitId ?? 'base'}';

  PosProduct get _productStub => PosProduct(
        id: productId,
        productCode: productCode,
        name: productName,
        baseUnitName: baseUnitName,
        variantCount: variants.length,
        allowDecimalQty: allowDecimalQty,
        trackExpiry: trackExpiry,
        requiresSerial: requiresSerial,
      );

  List<PosProductUnitView> get unitViews =>
      buildPosProductUnitViews(_productStub, variants, extraUnits: extraUnits);

  PosProductUnit? get _extraUnit =>
      extraUnitId == null ? null : extraUnits.where((u) => u.id == extraUnitId).firstOrNull;

  String get selectedViewKey {
    final views = unitViews;
    if (extraUnitId != null) return 'u:$extraUnitId';
    return (views.where((v) => v.variantId == variantId && v.unitId == null).firstOrNull ?? views.first).viewKey;
  }

  String get unitName =>
      _extraUnit?.unitName ??
      unitViews.where((v) => v.variantId == variantId && v.unitId == null).firstOrNull?.label ??
      unitNameHint ??
      baseUnitName;

  /// Số đơn vị cơ bản trong 1 ĐVT đang chọn.
  double get unitRate {
    final r = _extraUnit?.conversionRate ?? 1;
    return r > 0 ? r : 1;
  }

  /// Dữ liệu nháp trên máy (định dạng chung với màn điện thoại).
  Map<String, dynamic> toDraftJson() => {
        'productId': productId,
        'productCode': productCode,
        'productName': productName,
        'baseUnitName': baseUnitName,
        'variantId': variantId,
        'unitId': extraUnitId,
        'unitName': unitName,
        'conversionRate': unitRate,
        'qty': PosQtyRules.parse(qtyCtrl.text) ?? 0,
        'price': grossCost,
        'discount': double.tryParse(discountCtrl.text.replaceAll(',', '')) ?? 0,
        'vatRate': vatRate,
        'vatIncluded': costIncludesVat,
        'vatExempt': vatExempt,
        'note': lineNoteCtrl.text.trim(),
        'lotNo': lotNoCtrl.text.trim(),
        'mfgDate': posDraftDate(manufactureDate),
        'expiryDate': posDraftDate(expiryDate),
        'serials': serials,
        'requiresSerial': requiresSerial,
        'trackExpiry': trackExpiry,
        'allowDecimalQty': allowDecimalQty,
        'baseCost': baseCost,
        'priceAuto': priceAuto,
      };

  double get grossCost =>
      double.tryParse(costCtrl.text.replaceAll(',', '')) ?? 0;

  double get netUnitCost {
    if (vatExempt || vatRate <= 0 || !costIncludesVat) return grossCost;
    return grossCost / (1 + vatRate / 100);
  }

  double get lineSubtotal {
    final qty = PosQtyRules.parse(qtyCtrl.text) ?? 0;
    final disc = double.tryParse(discountCtrl.text.replaceAll(',', '')) ?? 0;
    return (qty * netUnitCost - disc).clamp(0, double.infinity);
  }

  double get lineVatAmount =>
      vatExempt || vatRate <= 0 ? 0 : lineSubtotal * vatRate / 100;

  double get lineTotal => lineSubtotal;

  Map<String, dynamic> toInputJson() => {
        'productId': productId,
        if (variantId != null) 'variantId': variantId,
        'qty': PosQtyRules.parse(qtyCtrl.text) ?? 0,
        'costPrice': grossCost,
        'discountAmount': double.tryParse(discountCtrl.text.replaceAll(',', '')) ?? 0,
        'vatRate': vatExempt ? 0 : vatRate,
        'vatIncluded': costIncludesVat && !vatExempt && vatRate > 0,
        'vatExempt': vatExempt,
        'unitName': unitName,
        if (lineNoteCtrl.text.trim().isNotEmpty) 'lineNote': lineNoteCtrl.text.trim(),
        if (lotNoCtrl.text.trim().isNotEmpty) 'lotNo': lotNoCtrl.text.trim(),
        if (requiresSerial && serials.isNotEmpty) 'serialNumbers': serials,
        if (manufactureDate != null)
          'manufactureDate': DateTime.utc(
            manufactureDate!.year,
            manufactureDate!.month,
            manufactureDate!.day,
          ).toIso8601String(),
        if (expiryDate != null)
          'expiryDate': DateTime.utc(
            expiryDate!.year,
            expiryDate!.month,
            expiryDate!.day,
          ).toIso8601String(),
      };

  void dispose() {
    qtyCtrl.dispose();
    costCtrl.dispose();
    discountCtrl.dispose();
    lineNoteCtrl.dispose();
    lotNoCtrl.dispose();
    qtyFocus.dispose();
    costFocus.dispose();
  }
}

class PosPurchaseReceiptEditorScreen extends StatefulWidget {
  const PosPurchaseReceiptEditorScreen({super.key, this.receiptId});

  final String? receiptId;

  @override
  State<PosPurchaseReceiptEditorScreen> createState() =>
      _PosPurchaseReceiptEditorScreenState();
}

class _PosPurchaseReceiptEditorScreenState
    extends State<PosPurchaseReceiptEditorScreen> {
  final _api = ApiService();
  final _receiptNoCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  final _invoiceCtrl = TextEditingController();
  final _invoiceSerialCtrl = TextEditingController();
  DateTime? _invoiceDate;
  final _discountCtrl = TextEditingController(text: '0');
  final _paidCtrl = TextEditingController(text: '0');
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  String _paymentMethod = 'Tiền mặt';
  bool _discountIsPercent = false;

  static const _paymentMethods = [
    'Tiền mặt',
    'Chuyển khoản',
    'Thẻ',
  ];

  bool _loading = true;
  bool _saving = false;
  /// Ảnh chụp phiếu lúc mở — khác đi (thêm dòng, sửa SL…) thì hỏi trước khi rời màn.
  String? _cleanSnapshot;
  String? _receiptId;
  String _receiptNo = '';
  String _status = 'Draft';
  String? _supplierId;
  DateTime _importDate = DateTime.now();
  List<PosSupplierFull> _suppliers = [];
  final List<_EditorLine> _lines = [];
  Set<_PurchaseLineColumn> _visibleColumns = _defaultPurchaseColumns();
  bool get _readOnly => _status != 'Draft';

  /// Giá nhập gần nhất theo NCC đang chọn.
  final _priceBook = PosLastPurchasePriceBook();
  /// Ô tìm hàng — Enter ở ô Đơn giá quay về đây để thêm dòng tiếp.
  final _searchFocus = FocusNode();
  /// Tự lưu nháp trên máy cho phiếu mới chưa lưu.
  PosDocDraftAutosaver? _draftSaver;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _receiptId = widget.receiptId;
    _bootstrap();
  }

  @override
  void dispose() {
    // Ghi nháp lần cuối (đọc dữ liệu đồng bộ trước khi hủy các ô nhập).
    _draftSaver?.flush();
    _draftSaver?.dispose();
    _searchFocus.dispose();
    _receiptNoCtrl.dispose();
    _noteCtrl.dispose();
    _invoiceCtrl.dispose();
    _invoiceSerialCtrl.dispose();
    _discountCtrl.dispose();
    _paidCtrl.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() => _loading = true);
    await _loadSuppliers();
    if (_receiptId != null && _receiptId!.isNotEmpty) {
      await _loadReceipt(_receiptId!);
    }
    if (mounted) {
      setState(() => _loading = false);
      _cleanSnapshot = _snapshot();
      if (_receiptId == null || _receiptId!.isEmpty) {
        await _offerDraftRestore();
      } else if (!_readOnly) {
        // Phiếu tạm đã lưu: chỉ nạp giá gần nhất để cảnh báo lệch giá, không đổi giá đã nhập.
        await _refreshLastPrices(applyAuto: false);
      }
    }
  }

  // ── Nháp trên máy ──

  String get _draftKey {
    final u = Provider.of<AuthProvider>(context, listen: false).currentUser;
    return PosDocDraftStore.key(kPosDocKindPurchaseReceipt, storeId: u?.storeId, userId: u?.id);
  }

  Future<void> _offerDraftRestore() async {
    final key = _draftKey;
    final draft = await PosDocDraftStore.load(key);
    if (!mounted) return;
    if (draft != null && (draft.lineCount > 0 || draft.data['supplierId'] != null)) {
      final restore = await posAskRestoreDocDraft(context, draft);
      if (!mounted) return;
      if (restore) {
        await _restoreDraft(draft);
      } else {
        await PosDocDraftStore.clear(key);
      }
    }
    if (!mounted) return;
    _draftSaver = PosDocDraftAutosaver(key, capture: _captureDraft)..start();
  }

  Map<String, dynamic>? _captureDraft() {
    if (_loading || _readOnly || (_receiptId != null && _receiptId!.isNotEmpty)) return null;
    if (_lines.isEmpty && _supplierId == null && _noteCtrl.text.trim().isEmpty) return null;
    return {
      'supplierId': _supplierId,
      'note': _noteCtrl.text.trim(),
      'receiptNo': _receiptNoCtrl.text.trim(),
      'inputInvoiceNo': _invoiceCtrl.text.trim(),
      'inputInvoiceSerial': _invoiceSerialCtrl.text.trim(),
      'inputInvoiceDate': posDraftDate(_invoiceDate),
      'discountIsPercent': _discountIsPercent,
      'discountInput': _discountCtrl.text.trim(),
      'paid': _paidCtrl.text.trim(),
      'paymentMethod': _paymentMethod,
      'lines': [for (final l in _lines) l.toDraftJson()],
    };
  }

  _EditorLine? _lineFromDraft(Map<String, dynamic> j) {
    final pid = j['productId']?.toString() ?? '';
    if (pid.isEmpty) return null;
    String? s(dynamic v) {
      final t = v?.toString().trim();
      return t == null || t.isEmpty ? null : t;
    }

    final unitId = s(j['unitId']);
    final unitName = s(j['unitName']);
    final rate = posDraftNum(j['conversionRate'], 1);
    final line = _EditorLine(
      productId: pid,
      productCode: j['productCode']?.toString() ?? '',
      productName: j['productName']?.toString() ?? '',
      baseUnitName: s(j['baseUnitName']) ?? unitName ?? 'Cái',
      variantId: s(j['variantId']),
      qty: posDraftNum(j['qty'], 1),
      cost: posDraftNum(j['price']),
      discount: posDraftNum(j['discount']),
      vatRate: posDraftNum(j['vatRate']),
      vatExempt: j['vatExempt'] == true,
      costIncludesVat: j['vatIncluded'] == true,
      trackExpiry: j['trackExpiry'] == true,
      allowDecimalQty: j['allowDecimalQty'] == true,
      requiresSerial: j['requiresSerial'] == true,
      serials: [for (final x in (j['serials'] as List? ?? const [])) x.toString()],
      lineNote: s(j['note']),
      lotNo: s(j['lotNo']),
      manufactureDate: posDraftParseDate(j['mfgDate']),
      expiryDate: posDraftParseDate(j['expiryDate']),
    );
    line.baseCost = posDraftNum(j['baseCost']);
    line.priceAuto = j['priceAuto'] == true;
    if (line.variantId != null) line.unitNameHint = unitName;
    if (unitId != null) {
      line.extraUnits = [
        PosProductUnit(id: unitId, unitName: unitName ?? '', conversionRate: rate > 0 ? rate : 1),
      ];
      line.extraUnitId = unitId;
    }
    return line;
  }

  Future<void> _restoreDraft(PosDocDraft d) async {
    final m = d.data;
    final fresh = <_EditorLine>[];
    for (final j in d.lines) {
      final l = _lineFromDraft(j);
      if (l != null) fresh.add(l);
    }
    setState(() => _importing = true);
    await _hydrateLines(fresh);
    if (!mounted) {
      for (final l in fresh) {
        l.dispose();
      }
      return;
    }
    final sid = m['supplierId']?.toString();
    final pm = m['paymentMethod']?.toString();
    setState(() {
      _importing = false;
      _supplierId = _suppliers.any((s) => s.id == sid) ? sid : null;
      _noteCtrl.text = m['note']?.toString() ?? '';
      _receiptNoCtrl.text = m['receiptNo']?.toString() ?? '';
      _receiptNo = _receiptNoCtrl.text.trim();
      _invoiceCtrl.text = m['inputInvoiceNo']?.toString() ?? '';
      _invoiceSerialCtrl.text = m['inputInvoiceSerial']?.toString() ?? '';
      _invoiceDate = posDraftParseDate(m['inputInvoiceDate']);
      _discountIsPercent = m['discountIsPercent'] == true;
      _discountCtrl.text = m['discountInput']?.toString() ?? '0';
      _paidCtrl.text = m['paid']?.toString() ?? '0';
      if (pm != null && _paymentMethods.contains(pm)) _paymentMethod = pm;
      _lines.addAll(fresh);
    });
    await _refreshLastPrices(applyAuto: false);
  }

  // ── Giá nhập gần nhất ──

  PosPurchasePriceHint? _hintFor(_EditorLine l) => _priceBook.hint(
        l.productId,
        variantId: l.variantId,
        unitName: l.unitName,
        conversionRate: l.unitRate,
      );

  /// Đặt giá nhập gần nhất (nếu có) vào dòng — giữ cả thuế suất / cờ «gồm VAT» của lần nhập đó.
  bool _applyHint(_EditorLine l) {
    final h = _hintFor(l);
    if (h == null) return false;
    l.costCtrl.text = h.price.toStringAsFixed(0);
    if (!l.vatExempt) {
      l.vatRate = h.vatRate;
      l.costIncludesVat = h.includesVat;
    }
    return true;
  }

  /// Nạp giá gần nhất cho mọi dòng; [applyAuto] = đặt lại giá các dòng còn giá tự gợi ý.
  Future<void> _refreshLastPrices({bool applyAuto = true}) async {
    if (_readOnly || _lines.isEmpty) return;
    _priceBook.setSupplier(_supplierId);
    await _priceBook.ensure(_api, _lines.map((l) => l.productId));
    if (!mounted) return;
    setState(() {
      if (!applyAuto) return;
      for (final l in _lines) {
        if (l.priceAuto) _applyHint(l);
      }
    });
  }

  Future<void> _fillLastPrice(_EditorLine line) async {
    _priceBook.setSupplier(_supplierId);
    await _priceBook.ensure(_api, [line.productId]);
    if (!mounted || !_lines.contains(line) || !line.priceAuto) return;
    setState(() => _applyHint(line));
  }

  void _onSupplierChanged(String? v) {
    setState(() => _supplierId = v);
    if (_priceBook.setSupplier(v)) _refreshLastPrices();
  }

  // ── Thêm hàng loạt: Excel / dán, phiếu gần nhất của NCC ──

  /// Nạp biến thể / ĐVT quy đổi / cờ số lẻ cho dòng thêm hàng loạt (Excel, nháp, phiếu trước).
  /// Quá 150 mặt hàng thì bỏ qua (dòng vẫn lưu đúng nhờ ĐVT ghi sẵn).
  Future<void> _hydrateLines(List<_EditorLine> lines) async {
    if (lines.isEmpty) return;
    final byProduct = <String, List<_EditorLine>>{};
    for (final l in lines) {
      byProduct.putIfAbsent(l.productId, () => []).add(l);
    }
    if (byProduct.length > 150) return;
    String norm(String s) => s.trim().toLowerCase();
    final tasks = <Future<void> Function()>[
      for (final e in byProduct.entries)
        () async {
          final ls = e.value;
          final res = await _api.getPosProduct(e.key);
          if (res['isSuccess'] != true || res['data'] is! Map) return;
          final p = PosProduct.fromJson(Map<String, dynamic>.from(res['data'] as Map));
          for (final l in ls) {
            l.allowDecimalQty = p.allowDecimalQty;
            l.trackExpiry = l.trackExpiry || p.trackExpiry;
            l.requiresSerial = l.requiresSerial || p.requiresSerial;
            if (l.baseCost <= 0) l.baseCost = p.costPrice;
          }
          if (p.variantCount > 0 && ls.any((l) => l.variantId != null)) {
            final vRes = await _api.getPosProductVariants(e.key);
            if (vRes['isSuccess'] == true && vRes['data'] is List) {
              final vs = [
                for (final x in vRes['data'] as List)
                  if (x is Map) PosProductVariant.fromJson(Map<String, dynamic>.from(x)),
              ];
              for (final l in ls) {
                if (l.variants.isEmpty) l.variants = vs;
              }
            }
          }
          if (p.productType == PosProductType.goods || p.productType == PosProductType.material) {
            final units = await loadPosConversionUnits(_api, e.key);
            for (final l in ls) {
              final keep = l.extraUnitId;
              final list = [
                for (final u in units)
                  PosProductUnit(
                    id: u.id,
                    unitName: u.unitName,
                    conversionRate: u.conversionRate,
                    basePrice: u.basePrice,
                    isDirectSale: true,
                    isBaseUnit: false,
                  ),
              ];
              if (keep != null && !list.any((u) => u.id == keep)) {
                list.addAll(l.extraUnits.where((u) => u.id == keep));
              }
              l.extraUnits = list;
              // Dòng phiếu cũ / nháp điện thoại nhập theo «Thùng»: chuyển sang ĐVT quy đổi đúng của hàng.
              if (l.variantId == null &&
                  l.extraUnitId == null &&
                  norm(l.baseUnitName) != norm(p.baseUnitName)) {
                final m = list.where((u) => norm(u.unitName) == norm(l.baseUnitName)).firstOrNull;
                if (m != null) {
                  l.extraUnitId = m.id;
                  l.baseUnitName = p.baseUnitName;
                }
              }
            }
          }
        },
    ];
    await posRunLimited(tasks);
  }

  Future<void> _importFromExcel() async {
    if (_readOnly || _importing) return;
    final picked = await posPickPurchaseDocLines(context, isReturn: false, supplierId: _supplierId);
    if (picked.isEmpty || !mounted) return;
    setState(() => _importing = true);
    final fresh = <_EditorLine>[];
    try {
      _priceBook.setSupplier(_supplierId);
      await _priceBook.ensure(_api, picked.map((r) => r.productId!));
      if (!mounted) return;
      var added = 0;
      var merged = 0;
      for (final r in picked) {
        final unitId = (r.unitId ?? '').isEmpty ? null : r.unitId;
        final key = '${r.productId}:${r.variantId ?? unitId ?? 'base'}';
        final qty = r.qty > 0 ? r.qty : 1.0;
        final existing = _lines.where((l) => l.lineKey == key).firstOrNull ??
            fresh.where((l) => l.lineKey == key).firstOrNull;
        if (existing != null) {
          // Cùng hàng + biến thể + ĐVT: cộng số lượng, giữ giá đang có.
          final cur = PosQtyRules.parse(existing.qtyCtrl.text) ?? 0;
          existing.qtyCtrl.text = PosQtyRules.formatInput(cur + qty);
          if (r.serials.isNotEmpty) {
            existing.serials = [
              ...existing.serials,
              ...r.serials.where((x) => !existing.serials.contains(x)),
            ];
          }
          merged++;
          continue;
        }
        final rate = r.conversionRate > 0 ? r.conversionRate : 1.0;
        final unitName = r.unitName.trim().isNotEmpty ? r.unitName : r.baseUnitName;
        final hint = _priceBook.hint(r.productId!,
            variantId: r.variantId, unitName: unitName, conversionRate: rate);
        final price = posImportedReceiptPrice(r, hint);
        final line = _EditorLine(
          productId: r.productId!,
          productCode: r.productCode ?? r.code,
          productName: r.productName ?? r.code,
          baseUnitName: r.baseUnitName.trim().isNotEmpty ? r.baseUnitName : 'Cái',
          variantId: r.variantId,
          qty: qty,
          cost: price.price,
          discount: r.discount ?? 0,
          vatRate: price.vatRate ?? 0,
          costIncludesVat: price.includesVat,
          trackExpiry: r.tracksExpiry,
          allowDecimalQty: qty != qty.truncateToDouble(),
          requiresSerial: r.hasSerial,
          serials: List<String>.from(r.serials),
          lineNote: r.note,
          lotNo: r.lotNo,
          manufactureDate: r.mfgDate,
          expiryDate: r.expiryDate,
        );
        line.baseCost = r.costPrice / rate;
        line.priceAuto = !price.fromFile;
        if (r.variantId != null) line.unitNameHint = unitName;
        if (unitId != null) {
          line.extraUnits = [PosProductUnit(id: unitId, unitName: unitName, conversionRate: rate)];
          line.extraUnitId = unitId;
        }
        fresh.add(line);
        added++;
      }
      await _hydrateLines(fresh);
      if (!mounted) return;
      setState(() => _lines.addAll(fresh));
      fresh.clear();
      posNotifyImportedLines(added: added, merged: merged);
    } finally {
      for (final l in fresh) {
        l.dispose();
      }
      if (mounted) setState(() => _importing = false);
    }
  }

  /// «Lấy lại phiếu gần nhất của NCC»: chép hàng, SL, ĐVT, giá, VAT của phiếu nhập đã hoàn thành gần nhất.
  Future<void> _loadLastSupplierReceipt() async {
    final sid = _supplierId;
    if (_readOnly || _importing) return;
    if (sid == null) {
      NotificationOverlayManager().showWarning(
          title: tr('Thiếu nhà cung cấp'), message: tr('Chọn nhà cung cấp trước'));
      return;
    }
    final last = await posFindLastSupplierReceipt(sid);
    if (last == null || !mounted) return;
    var replace = true;
    if (_lines.isNotEmpty) {
      final ans = await posAskReplaceOrAppend(context,
          currentLines: _lines.length, docNo: last.receiptNo);
      if (ans == null || !mounted) return;
      replace = ans;
    }
    setState(() => _importing = true);
    final fresh = <_EditorLine>[];
    try {
      final res = await _api.getPosPurchaseReceipt(last.id);
      if (!mounted) return;
      if (res['isSuccess'] != true || res['data'] is! Map) {
        NotificationOverlayManager().showError(
            title: 'Không tải được phiếu nhập gần nhất', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        return;
      }
      final r = PosPurchaseReceipt.fromJson(Map<String, dynamic>.from(res['data'] as Map));
      for (final ln in r.lines) {
        final line = _EditorLine(
          productId: ln.productId,
          productCode: ln.productCode,
          productName: ln.productName,
          baseUnitName: ln.unitName ?? 'Cái',
          variantId: ln.variantId,
          qty: ln.qty,
          cost: ln.vatIncluded && !ln.vatExempt && ln.vatRate > 0
              ? ln.costPrice * (1 + ln.vatRate / 100)
              : ln.costPrice,
          vatRate: ln.vatRate,
          vatExempt: ln.vatExempt,
          costIncludesVat: ln.vatIncluded,
          trackExpiry: ln.trackExpiry,
          allowDecimalQty: ln.allowDecimalQty,
          requiresSerial: ln.requiresSerial,
        );
        line.priceAuto = false;
        fresh.add(line);
      }
      await _hydrateLines(fresh);
      if (!mounted) return;
      final count = fresh.length;
      setState(() {
        if (replace) {
          for (final l in _lines) {
            l.dispose();
          }
          _lines.clear();
        }
        for (final l in fresh) {
          final ex = _lines.where((x) => x.lineKey == l.lineKey).firstOrNull;
          if (ex != null) {
            final cur = PosQtyRules.parse(ex.qtyCtrl.text) ?? 0;
            final add = PosQtyRules.parse(l.qtyCtrl.text) ?? 0;
            ex.qtyCtrl.text = PosQtyRules.formatInput(cur + add);
            l.dispose();
          } else {
            _lines.add(l);
          }
        }
      });
      fresh.clear();
      NotificationOverlayManager().showSuccess(
        title: tr('Đã lấy lại phiếu'),
        message: tr('${r.receiptNo}: $count dòng — kiểm tra lại số lượng, giá trước khi lưu'),
      );
      await _refreshLastPrices(applyAuto: false);
    } finally {
      for (final l in fresh) {
        l.dispose();
      }
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _onEntryAction(PosPurchaseEntryAction a) async {
    switch (a) {
      case PosPurchaseEntryAction.importLines:
        await _importFromExcel();
      case PosPurchaseEntryAction.template:
        await posDownloadPurchaseTemplate(isReturn: false);
      case PosPurchaseEntryAction.exportExcel:
        final id = _receiptId;
        if (id != null && id.isNotEmpty) {
          await posExportPurchaseDocExcel(kPosDocKindPurchaseReceipt, id, _receiptNo);
        }
      case PosPurchaseEntryAction.loadLast:
        await _loadLastSupplierReceipt();
    }
  }

  Widget _entryMenu() => PosPurchaseEntryMenu(
        canImport: !_readOnly,
        canExport: _receiptId != null && _receiptId!.isNotEmpty,
        showLoadLast: !_readOnly,
        canLoadLast: !_readOnly && _supplierId != null && !_importing,
        onSelected: _onEntryAction,
      );

  Widget _importButton() => IconButton(
        tooltip: tr('Nhập từ Excel / Dán'),
        onPressed: _readOnly || _importing ? null : _importFromExcel,
        icon: _importing
            ? const SizedBox(
                width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.upload_file_outlined),
      );

  /// Enter ở ô SL → ô Đơn giá (chọn sẵn để gõ đè).
  void _focusCost(_EditorLine l) {
    l.costFocus.requestFocus();
    l.costCtrl.selection = TextSelection(baseOffset: 0, extentOffset: l.costCtrl.text.length);
  }

  String _snapshot() => jsonEncode(_buildBody(complete: false));

  bool get _isDirty =>
      !_loading && !_readOnly && _cleanSnapshot != null && _snapshot() != _cleanSnapshot;

  Future<void> _loadSuppliers() async {
    final res = await _api.getPosPurchaseSuppliers(pageSize: 200);
    if (!mounted || res['isSuccess'] != true || res['data'] is! Map) return;
    final items = (res['data'] as Map)['items'] as List? ?? [];
    setState(() {
      _suppliers = items
          .map((e) => PosSupplierFull.fromJson(e as Map<String, dynamic>))
          .toList();
    });
  }

  Future<void> _openAddSupplier() async {
    if (_readOnly) return;
    final created = await PosSupplierFormDialog.open(context);
    if (created == null || !mounted) return;
    await _loadSuppliers();
    if (!mounted) return;
    setState(() => _supplierId = created.id);
  }

  Future<void> _loadReceipt(String id) async {
    final res = await _api.getPosPurchaseReceipt(id);
    if (!mounted || res['isSuccess'] != true) return;
    final r = PosPurchaseReceipt.fromJson(res['data'] as Map<String, dynamic>);
    for (final l in _lines) {
      l.dispose();
    }
    _lines.clear();
    for (final ln in r.lines) {
      final displayCost = ln.vatIncluded && !ln.vatExempt && ln.vatRate > 0
          ? ln.costPrice * (1 + ln.vatRate / 100)
          : ln.costPrice;
      final line = _EditorLine(
        productId: ln.productId,
        productCode: ln.productCode,
        productName: ln.productName,
        baseUnitName: ln.unitName ?? 'Cái',
        variantId: ln.variantId,
        qty: ln.qty,
        cost: displayCost,
        discount: ln.discountAmount,
        vatRate: ln.vatRate,
        vatExempt: ln.vatExempt,
        costIncludesVat: ln.vatIncluded,
        lineNote: ln.lineNote,
        trackExpiry: ln.trackExpiry,
        allowDecimalQty: ln.allowDecimalQty,
        requiresSerial: ln.requiresSerial,
        serials: List<String>.from(ln.serialNumbers),
        lotNo: ln.lotNo,
        manufactureDate: ln.manufactureDate?.toLocal(),
        expiryDate: ln.expiryDate?.toLocal(),
      );
      line.priceAuto = false;
      await _loadVariantsForLine(line);
      _lines.add(line);
    }
    setState(() {
      _receiptId = r.id;
      _receiptNo = r.receiptNo;
      _receiptNoCtrl.text = r.receiptNo;
      _status = r.status;
      _supplierId = r.supplierId;
      _importDate = r.importDate?.toLocal() ?? DateTime.now();
      _noteCtrl.text = r.note ?? '';
      _invoiceCtrl.text = r.inputInvoiceNo ?? '';
      _invoiceSerialCtrl.text = r.inputInvoiceSerial ?? '';
      _invoiceDate = r.inputInvoiceDate;
      _discountIsPercent = r.discountIsPercent;
      _discountCtrl.text = r.discountIsPercent
          ? r.discountInput.toStringAsFixed(r.discountInput % 1 == 0 ? 0 : 1)
          : r.discountInput.toStringAsFixed(0);
      _paidCtrl.text = r.paidAmount.toStringAsFixed(0);
    });
  }

  double get _linesTotal => _lines.fold(0.0, (a, l) => a + l.lineTotal);

  double get _linesVatTotal => _lines.fold(0.0, (a, l) => a + l.lineVatAmount);

  double get _discountInput =>
      double.tryParse(_discountCtrl.text.replaceAll(',', '')) ?? 0;

  double get _computedReceiptDiscount {
    if (_discountIsPercent) {
      return (_linesTotal * _discountInput / 100).clamp(0, double.infinity);
    }
    return _discountInput.clamp(0, double.infinity);
  }

  double get _grandTotal =>
      (_linesTotal + _linesVatTotal - _computedReceiptDiscount).clamp(0, double.infinity);

  double get _paidAmount =>
      double.tryParse(_paidCtrl.text.replaceAll(',', '')) ?? 0;

  double get _balanceDue => _grandTotal - _paidAmount;

  Future<void> _loadVariantsForLine(_EditorLine line) async {
    if (line.variants.isNotEmpty) return;
    final vRes = await _api.getPosProductVariants(line.productId);
    if (vRes['isSuccess'] == true && vRes['data'] is List) {
      line.variants = (vRes['data'] as List)
          .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
          .toList();
    }
  }

  Future<void> _openDiscountEditor() async {
    if (_readOnly) return;
    final ctrl = TextEditingController(text: _discountCtrl.text);
    var isPercent = _discountIsPercent;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(tr('Giảm giá phiếu')),
          content: SizedBox(
            width: 280,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: ctrl,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: tr(isPercent ? 'Phần trăm (%)' : 'Số tiền (VNĐ)'),
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: false, label: Text(tr('VNĐ'))),
                    ButtonSegment(value: true, label: Text(tr('%'))),
                  ],
                  selected: {isPercent},
                  onSelectionChanged: (s) => setDlg(() => isPercent = s.first),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: _blue),
              child: Text(tr('Áp dụng')),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      _discountCtrl.text = ctrl.text.trim();
      _discountIsPercent = isPercent;
      setState(() {});
    }
    ctrl.dispose();
  }

  Widget _buildDiscountField() {
    final display = _discountCtrl.text.trim().isEmpty ? '0' : _discountCtrl.text.trim();
    final suffix = _discountIsPercent ? '%' : 'VNĐ';
    if (_readOnly) {
      return InputDecorator(
        decoration: PosTheme.inputDecoration(label: 'Giảm giá phiếu'),
        child: Text('$display ${tr(suffix)}'),
      );
    }
    return InkWell(
      onTap: _openDiscountEditor,
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: PosTheme.inputDecoration(
          label: 'Giảm giá phiếu',
          suffix: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: _blue.withOpacity(0.1),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              tr(suffix),
              style: const TextStyle(
                color: _blue,
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
        ),
        child: Text(
          tr(display),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
        ),
      ),
    );
  }

  Future<void> _editLineNote(_EditorLine line) async {
    final ctrl = TextEditingController(text: line.lineNoteCtrl.text);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Ghi chú dòng hàng')),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          decoration: InputDecoration(
            hintText: tr('Nhập ghi chú cho sản phẩm…'),
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _blue),
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
    if (ok == true && mounted) {
      line.lineNoteCtrl.text = ctrl.text.trim();
      setState(() {});
    }
    ctrl.dispose();
  }

  Future<void> _onPickProduct(PosPurchaseLookupPick pick,
      {bool mergeIfSame = false}) async {
    await _addLine(
      pick.product,
      preselectVariantId: pick.variantId,
      mergeIfSame: mergeIfSame,
      qty: pick.qty,
    );
  }

  Future<void> _onBarcodeScanned(String code) async {
    if (_readOnly) return;
    final pick = await lookupOrPickPosProduct(context, _api, code);
    if (pick != null && mounted) {
      await _onPickProduct(pick, mergeIfSame: true);
    }
  }

  Future<void> _scanBarcode() async {
    if (_readOnly) return;
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    await _onBarcodeScanned(code);
  }

  Future<void> _openNewProduct() async {
    if (_readOnly) return;
    final saved = await PosProductEditorPage.open(
      context,
      productType: PosProductType.goods,
    );
    if (saved == true && mounted) {
      ScreenRefreshNotifier.refreshPosProducts();
      ScreenRefreshNotifier.refreshPosSellProductGrid();
      NotificationOverlayManager().showSuccess(
        title: 'Đã thêm hàng hóa',
        message: tr('Quét mã hoặc tìm tên để thêm vào phiếu'),
      );
    }
  }

  void _showColumnPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text(tr('Tùy chọn hiển thị')),
          content: SizedBox(
            width: 280,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: _PurchaseLineColumn.values.map((c) {
                  return CheckboxListTile(
                    dense: true,
                    activeColor: _blue,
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
                      setState(() {});
                    },
                  );
                }).toList(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setState(() => _visibleColumns = _defaultPurchaseColumns());
                Navigator.pop(ctx);
              },
              child: Text(tr('Mặc định')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              style: FilledButton.styleFrom(backgroundColor: _blue),
              child: Text(tr('Xong')),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _printReceipt() async {
    final supplier = _suppliers.where((s) => s.id == _supplierId).firstOrNull;
    final auth = Provider.of<AuthProvider>(context, listen: false);
    await printPosPurchaseReceipt(
      context: context,
      receiptNo: _receiptNoCtrl.text.trim().isNotEmpty
          ? _receiptNoCtrl.text.trim()
          : _receiptNo,
      importDate: _importDate,
      branchName: auth.currentUser?.department,
      createdBy: auth.currentUser?.fullName,
      supplierName: supplier?.name,
      supplierAddress: supplier?.address,
      inputInvoiceNo: _invoiceCtrl.text.trim(),
      note: _noteCtrl.text.trim(),
      status: _status,
      paymentMethod: _paymentMethod,
      linesTotal: _linesTotal,
      totalVat: _linesVatTotal,
      discountAmount: _computedReceiptDiscount,
      discountIsPercent: _discountIsPercent,
      discountInput: _discountInput,
      paidAmount: _paidAmount,
      grandTotal: _grandTotal,
      lines: _lines
          .map((l) => PosPurchaseLine(
                productId: l.productId,
                variantId: l.variantId,
                productCode: l.productCode,
                productName: l.productName,
                unitName: l.unitName,
                qty: PosQtyRules.parse(l.qtyCtrl.text) ?? 0,
                costPrice: l.netUnitCost,
                discountAmount:
                    double.tryParse(l.discountCtrl.text.replaceAll(',', '')) ?? 0,
                vatRate: l.vatExempt ? 0 : l.vatRate,
                vatAmount: l.lineVatAmount,
                vatIncluded: l.costIncludesVat && !l.vatExempt && l.vatRate > 0,
                vatExempt: l.vatExempt,
                lineTotal: l.lineTotal,
                lineNote: l.lineNoteCtrl.text.trim().isEmpty
                    ? null
                    : l.lineNoteCtrl.text.trim(),
              ))
          .toList(),
    );
  }

  void _adjustQty(_EditorLine line, double delta) {
    final cur = PosQtyRules.parse(line.qtyCtrl.text) ?? 0;
    final next = (cur + delta).clamp(0.0001, double.infinity);
    final err = PosQtyRules.validate(line._productStub, next, action: 'Nhập hàng');
    if (err != null) {
      NotificationOverlayManager().showError(title: 'Số lượng', message: tr(err));
      return;
    }
    line.qtyCtrl.text =
        PosQtyRules.formatInput(next);
    setState(() {});
  }

  Widget _qtyCell(_EditorLine l) {
    if (_readOnly) {
      return Text(tr(l.qtyCtrl.text), style: const TextStyle(fontSize: 13));
    }
    // Nút −/+ 36dp không giữ vùng chạm 48dp mặc định — trước đây 2 nút chiếm hết ô,
    // ô số lượng co còn 1 vạch, không thấy con số.
    Widget step(IconData icon, VoidCallback onTap, {Color? color}) => SizedBox(
          width: 36,
          height: 36,
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Icon(icon, size: 20, color: color),
          ),
        );
    return Row(
      children: [
        step(Icons.remove, () => _adjustQty(l, -1)),
        Expanded(
          child: TextField(
            controller: l.qtyCtrl,
            keyboardType: TextInputType.numberWithOptions(
              decimal: l.allowDecimalQty,
            ),
            inputFormatters: [
              FilteringTextInputFormatter.allow(
                RegExp(l.allowDecimalQty ? r'[0-9.,]' : r'[0-9]'),
              ),
            ],
            textAlign: TextAlign.center,
            focusNode: l.qtyFocus,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _focusCost(l),
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        step(Icons.add, () => _adjustQty(l, 1), color: _blue),
      ],
    );
  }

  Widget _vatCell(_EditorLine l) {
    if (_readOnly) {
      final label = l.vatExempt
          ? 'KCT'
          : l.vatRate <= 0
              ? '—'
              : '${l.vatRate.toStringAsFixed(0)}%';
      return Text(tr(label), style: const TextStyle(fontSize: 13));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: l.vatExempt ? 'kct' : l.vatRate.toStringAsFixed(0),
            isDense: true,
            isExpanded: true,
            items: [
              DropdownMenuItem(value: 'kct', child: Text(tr('KCT'))),
              // Thuế suất ngoài danh sách (file Excel / phiếu cũ) — thiếu mục này ô chọn báo lỗi.
              if (!l.vatExempt &&
                  !_EditorLine.vatOptions
                      .any((r) => r.toStringAsFixed(0) == l.vatRate.toStringAsFixed(0)))
                DropdownMenuItem(
                  value: l.vatRate.toStringAsFixed(0),
                  child: Text('${l.vatRate.toStringAsFixed(0)}%'),
                ),
              ..._EditorLine.vatOptions.map(
                (r) => DropdownMenuItem(
                  value: r.toStringAsFixed(0),
                  child: Text(tr(r <= 0 ? '0%' : '${r.toStringAsFixed(0)}%')),
                ),
              ),
            ],
            onChanged: (v) {
              setState(() {
                if (v == 'kct') {
                  l.vatExempt = true;
                  l.vatRate = 0;
                  l.costIncludesVat = false;
                } else {
                  l.vatExempt = false;
                  l.vatRate = double.tryParse(v ?? '0') ?? 0;
                }
              });
            },
          ),
        ),
        if (!l.vatExempt && l.vatRate > 0)
          // Cột VAT hẹp (T1 / màn ngang nhỏ): CheckboxListTile ép nhãn xuống từng chữ — dùng hàng gọn một dòng.
          InkWell(
            onTap: () => setState(() => l.costIncludesVat = !l.costIncludesVat),
            child: Row(
              children: [
                SizedBox(
                  width: 24,
                  height: 24,
                  child: Checkbox(
                    value: l.costIncludesVat,
                    activeColor: _blue,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    onChanged: (v) => setState(() => l.costIncludesVat = v == true),
                  ),
                ),
                const SizedBox(width: 2),
                Expanded(
                  child: Tooltip(
                    message: tr('Đơn giá đã bao gồm thuế'),
                    child: Text(tr('Gồm VAT'),
                        maxLines: 1, softWrap: false, overflow: TextOverflow.fade, style: const TextStyle(fontSize: 11)),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _addLine(PosProduct p,
      {String? preselectVariantId,
      bool mergeIfSame = false,
      double? qty}) async {
    final addQty = (qty == null || qty <= 0) ? 1.0 : qty;
    List<PosProductVariant> variants = [];
    if (p.variantCount > 0) {
      final vRes = await _api.getPosProductVariants(p.id);
      if (vRes['isSuccess'] == true && vRes['data'] is List) {
        variants = (vRes['data'] as List)
            .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    }
    final line = _EditorLine(
      productId: p.id,
      productCode: p.productCode,
      productName: p.name,
      baseUnitName: p.baseUnitName,
      variantId: preselectVariantId ??
          (variants.isNotEmpty ? resolveUnitView(p, variants, null).variantId : null),
      variants: variants,
      qty: addQty,
      cost: p.costPrice,
      trackExpiry: p.trackExpiry,
      allowDecimalQty: p.allowDecimalQty,
      requiresSerial: p.requiresSerial,
    );
    line.baseCost = p.costPrice;
    if (p.productType == PosProductType.goods || p.productType == PosProductType.material) {
      final uRes = await _api.getPosProductUnits(p.id);
      if (uRes['isSuccess'] == true && uRes['data'] is List) {
        line.extraUnits = [
          for (final e in uRes['data'] as List)
            if (e is Map)
              PosProductUnit.fromJson(Map<String, dynamic>.from(e)),
        ]
            .where((u) => !u.isBaseUnit && u.conversionRate > 0 && u.conversionRate != 1)
            // Mọi ĐVT quy đổi đều nhập được (kể cả ĐVT không bán trực tiếp, VD chỉ nhập theo thùng).
            .map((u) => PosProductUnit(
                  id: u.id,
                  unitName: u.unitName,
                  conversionRate: u.conversionRate,
                  basePrice: u.basePrice,
                  isDirectSale: true,
                  isBaseUnit: false,
                ))
            .toList();
      }
    }
    if (preselectVariantId != null && variants.isNotEmpty) {
      final v = variants.where((x) => x.id == preselectVariantId).firstOrNull;
      if (v != null) {
        line.costCtrl.text = v.costPrice.toStringAsFixed(0);
      }
    }
    if (_lines.any((l) => l.lineKey == line.lineKey)) {
      if (mergeIfSame) {
        final existing = _lines.firstWhere((l) => l.lineKey == line.lineKey);
        line.dispose();
        final cur = PosQtyRules.parse(existing.qtyCtrl.text) ?? 0;
        existing.qtyCtrl.text = PosQtyRules.formatInput(cur + addQty);
        setState(() {});
        return;
      }
      line.dispose();
      NotificationOverlayManager()
          .showWarning(title: 'Trùng', message: tr('Hàng đã có trong phiếu'));
      return;
    }
    await _loadVariantsForLine(line);
    setState(() => _lines.add(line));
    // Giá mặc định = giá nhập gần nhất của NCC (thiếu thì NCC bất kỳ, rồi giá vốn như cũ).
    _fillLastPrice(line);
  }

  Map<String, dynamic> _buildBody({required bool complete}) {
    final manualNo = _receiptNoCtrl.text.trim();
    return {
        'supplierId': _supplierId,
        'note': _noteCtrl.text.trim(),
        'inputInvoiceNo': _invoiceCtrl.text.trim(),
        'inputInvoiceSerial': _invoiceSerialCtrl.text.trim(),
        // Ngày theo lịch (không đổi múi giờ) — bảng kê VAT đầu vào lọc theo ngày này.
        if (_invoiceDate != null)
          'inputInvoiceDate': DateFormat('yyyy-MM-dd').format(_invoiceDate!),
        if (manualNo.isNotEmpty) 'receiptNo': manualNo,
        'discountAmount': _computedReceiptDiscount,
        'discountIsPercent': _discountIsPercent,
        'discountInput': _discountInput,
        'paidAmount': _paidAmount,
        'paymentMethod': _paymentMethod,
        'importDate': _importDate.toUtc().toIso8601String(),
        'complete': complete,
        'lines': _lines.map((l) => l.toInputJson()).toList(),
      };
  }

  List<PosSellStockLineDelta> _linesStockPatch() {
    return _lines
        .map((l) {
          final qty = PosQtyRules.parse(l.qtyCtrl.text) ?? 0;
          return PosSellStockLineDelta(
            productId: l.productId,
            qty: qty,
            addBack: true,
          );
        })
        .where((l) => l.productId.isNotEmpty && l.qty > 0)
        .toList();
  }

  String? _validateLotLines() {
    for (final l in _lines) {
      final qty = PosQtyRules.parse(l.qtyCtrl.text) ?? 0;
      final qtyErr = PosQtyRules.validate(l._productStub, qty, action: 'Nhập hàng');
      if (qtyErr != null) return qtyErr;
      if (l.trackExpiry && l.expiryDate == null) {
        return '«${l.productName}» bắt buộc nhập HSD';
      }
      if (l.requiresSerial && l.serials.length != qty.round()) {
        return '«${l.productName}» cần nhập đủ ${qty.round()} seri (đang có ${l.serials.length})';
      }
      if (l.manufactureDate != null &&
          l.expiryDate != null &&
          l.manufactureDate!.isAfter(l.expiryDate!)) {
        return 'NSX không được sau HSD: ${l.productName}';
      }
    }
    return null;
  }

  Future<void> _pickLineDate(_EditorLine line, {required bool expiry}) async {
    final initial = expiry
        ? (line.expiryDate ?? DateTime.now())
        : (line.manufactureDate ?? DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: expiry ? 'Chọn HSD' : 'Chọn NSX',
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (expiry) {
        line.expiryDate = picked;
      } else {
        line.manufactureDate = picked;
      }
    });
  }

  Future<void> _editSerials(_EditorLine l) async {
    final qty = (PosQtyRules.parse(l.qtyCtrl.text) ?? 0).round();
    final r = await showPosSerialListDialog(
      context,
      productName: l.productName,
      qty: qty,
      initial: l.serials,
      readOnly: _readOnly,
    );
    if (r != null && mounted) setState(() => l.serials = r);
  }

  /// Hàng bắt buộc seri: nút nhập / xem seri + trạng thái đủ-thiếu so với số lượng.
  Widget _buildSerialField(_EditorLine l) {
    if (!l.requiresSerial) return const SizedBox.shrink();
    final qty = (PosQtyRules.parse(l.qtyCtrl.text) ?? 0).round();
    final ok = l.serials.length == qty && qty > 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: OutlinedButton.icon(
        onPressed: () => _editSerials(l),
        icon: Icon(Icons.qr_code_scanner_rounded, size: 14, color: ok ? SboxColors.okSwatch : Colors.orange),
        label: Text(
          tr('Seri ${l.serials.length}/$qty${ok ? '' : ' *'}'),
          style: TextStyle(fontSize: 12, color: ok ? null : Colors.orange.shade800),
        ),
      ),
    );
  }

  Widget _buildLotExpiryFields(_EditorLine l) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_buildSerialField(l), _buildLotExpiryFieldsCore(l)],
      );

  Widget _buildLotExpiryFieldsCore(_EditorLine l) {
    if (!l.trackExpiry &&
        l.lotNoCtrl.text.isEmpty &&
        l.manufactureDate == null &&
        l.expiryDate == null) {
      return const SizedBox.shrink();
    }

    final dateFmt = DateFormat('dd/MM/yyyy');
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: l.lotNoCtrl,
            readOnly: _readOnly,
            decoration: InputDecoration(
              labelText: tr('Mã lô'),
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _readOnly ? null : () => _pickLineDate(l, expiry: false),
                  icon: const Icon(Icons.calendar_today, size: 14),
                  label: Text(
                    tr(l.manufactureDate != null
                        ? 'NSX: ${dateFmt.format(l.manufactureDate!)}'
                        : 'NSX'),
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _readOnly ? null : () => _pickLineDate(l, expiry: true),
                  icon: Icon(Icons.event, size: 14, color: l.trackExpiry ? Colors.orange : null),
                  label: Text(
                    tr(l.expiryDate != null
                        ? 'HSD: ${dateFmt.format(l.expiryDate!)}'
                        : l.trackExpiry ? 'HSD *' : 'HSD'),
                    style: TextStyle(
                      fontSize: 12,
                      color: l.trackExpiry && l.expiryDate == null ? Colors.orange.shade800 : null,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _save({required bool complete}) async {
    if (_lines.isEmpty) {
      NotificationOverlayManager()
          .showWarning(title: 'Phiếu trống', message: tr('Thêm ít nhất một dòng hàng'));
      return;
    }
    for (final l in _lines) {
      final qty = PosQtyRules.parse(l.qtyCtrl.text) ?? 0;
      final disc = double.tryParse(l.discountCtrl.text.replaceAll(',', '')) ?? 0;
      if (disc < 0 || disc > qty * l.grossCost) {
        NotificationOverlayManager().showWarning(
          title: tr('Giảm giá chưa đúng'),
          message: tr('Giảm giá dòng «${l.productName}» không được lớn hơn thành tiền'),
        );
        return;
      }
    }
    if (_computedReceiptDiscount > _linesTotal + _linesVatTotal) {
      NotificationOverlayManager().showWarning(
        title: tr('Giảm giá chưa đúng'),
        message: tr('Giảm giá phiếu không được lớn hơn tổng tiền hàng'),
      );
      return;
    }
    if (_supplierId == null || _supplierId!.isEmpty) {
      NotificationOverlayManager().showWarning(
        title: 'Thiếu nhà cung cấp',
        message: tr('Chọn hoặc thêm nhà cung cấp trước khi lưu'),
      );
      return;
    }
    if (complete) {
      final lotErr = _validateLotLines();
      if (lotErr != null) {
        NotificationOverlayManager().showWarning(title: 'Thiếu HSD', message: lotErr);
        return;
      }
    }
    setState(() => _saving = true);
    final body = _buildBody(complete: complete);
    Map<String, dynamic> res;
    if (_receiptId != null && _receiptId!.isNotEmpty) {
      res = await _api.updatePosPurchaseReceipt(_receiptId!, body);
    } else {
      res = await _api.createPosPurchaseReceipt(body);
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      PosDocMutationResult? completeCheck;
      if (complete) {
        completeCheck = PosDocMutationResult.parse(
          Map<String, dynamic>.from(res),
          expectedStatus: 'Completed',
          completedLabel: 'Đã nhập hàng',
        );
        if (!completeCheck.ok) {
          NotificationOverlayManager().showError(
            title: 'Không hoàn thành được phiếu nhập',
            message: completeCheck.errorMessage ?? 'Kiểm tra kết nối rồi thử lại.',
          );
          return;
        }
      }
      final r = PosPurchaseReceipt.fromJson(res['data'] as Map<String, dynamic>);
      NotificationOverlayManager().showSuccess(
        title: complete ? 'Đã nhập hàng' : 'Đã lưu phiếu tạm',
        message: complete
            ? completeCheck!.successMessage(r.receiptNo, completedLabel: 'Đã nhập hàng')
            : r.receiptNo,
      );
      if (complete) {
        ScreenRefreshNotifier.refreshPosAfterStockChange(
          sellStockLines: _linesStockPatch(),
        );
      } else {
        ScreenRefreshNotifier.refreshPosPurchaseReceipts();
      }
      await _draftSaver?.discard();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không lưu được phiếu nhập', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _completeExisting() async {
    if (_receiptId == null) return;
    setState(() => _saving = true);
    final res = await _api.completePosPurchaseReceipt(_receiptId!, paymentMethod: _paymentMethod);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Completed',
      completedLabel: 'Đã nhập hàng',
    );
    if (result.ok) {
      NotificationOverlayManager().showSuccess(
        title: 'Hoàn tất',
        message: result.successMessage(_receiptNo, completedLabel: 'Đã nhập hàng'),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange(
        sellStockLines: _linesStockPatch(),
      );
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hoàn thành được phiếu nhập',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _deleteDraft() async {
    if (_receiptId == null || _receiptId!.isEmpty) {
      await _draftSaver?.discard();
      if (mounted) Navigator.pop(context);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa phiếu')),
        content: Text(tr('Xóa hẳn phiếu $_receiptNo?')),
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
    final res = await _api.deletePosPurchaseReceipt(_receiptId!);
    if (!mounted) return;
    final deleteResult = PosDocMutationResult.parseDelete(
      Map<String, dynamic>.from(res),
    );
    if (deleteResult.ok) {
      NotificationOverlayManager().showSuccess(title: 'Đã xóa', message: _receiptNo);
      ScreenRefreshNotifier.refreshPosPurchaseReceipts();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được phiếu nhập',
        message: deleteResult.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _voidCompleted() async {
    if (_receiptId == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy phiếu nhập')),
        content: Text(tr('Hủy phiếu $_receiptNo và trừ lại hàng đã nhập kho?')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Hủy phiếu')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _saving = true);
    final res = await _api.cancelPosPurchaseReceipt(_receiptId!);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Cancelled',
      completedLabel: 'Đã nhập hàng',
    );
    if (result.ok) {
      setState(() => _status = result.status);
      NotificationOverlayManager().showSuccess(
        title: 'Đã hủy',
        message: result.successMessage(_receiptNo,
            stockNote: 'Đã hoàn kho', completedLabel: 'Đã nhập hàng'),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hủy được phiếu nhập',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Widget _buildReceiptSearchBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(
        children: [
          if (!_readOnly)
            Expanded(
              child: PosPurchaseProductSearchBar(
                api: _api,
                readOnly: _readOnly,
                focusNode: _searchFocus,
                onPick: (pick) => _onPickProduct(pick),
                onBarcodePick: (pick) => _onPickProduct(pick, mergeIfSame: true),
                onAddProduct: _openNewProduct,
              ),
            )
          else
            Expanded(
              child: Text(tr('Chi tiết phiếu nhập hàng'),
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          IconButton(
            tooltip: tr('Quét mã vạch'),
            icon: const Icon(Icons.qr_code_scanner_outlined),
            onPressed: _readOnly ? null : _scanBarcode,
          ),
          if (!posUseMobileList(context)) ...[
            IconButton(
              tooltip: tr('Tùy chọn hiển thị'),
              icon: const Icon(Icons.visibility_outlined),
              onPressed: _showColumnPicker,
            ),
            IconButton(
              tooltip: tr('Lệnh in'),
              icon: const Icon(Icons.print_outlined),
              onPressed: _lines.isEmpty ? null : _printReceipt,
            ),
          ],
          _entryMenu(),
        ],
      ),
    );
  }

  Widget _buildReceiptMetaPanel(PermissionProvider perm) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('Ngày nhập'), style: TextStyle(fontSize: 12)),
          subtitle: Text(tr(DateFormat('dd/MM/yyyy HH:mm').format(_importDate))),
          trailing: _readOnly
              ? null
              : IconButton(
                  icon: const Icon(Icons.calendar_today, size: 18),
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _importDate,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (d != null) setState(() => _importDate = d);
                  },
                ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: DropdownButtonFormField<String>(
                value: _supplierId,
                // Tên NCC dài («NCC01 · Đại lý cà phê Tây Nguyên») tràn cột phải phiếu nhập.
                isExpanded: true,
                decoration: PosTheme.inputDecoration(label: 'Nhà cung cấp'),
                items: [
                  DropdownMenuItem(
                      value: null, child: Text(tr('— Chọn NCC —'))),
                  ..._suppliers.map((s) => DropdownMenuItem(
                        value: s.id,
                        child: Text('${s.supplierCode} · ${s.name}',
                            overflow: TextOverflow.ellipsis),
                      )),
                ],
                onChanged: _readOnly ? null : _onSupplierChanged,
              ),
            ),
            if (!_readOnly) ...[
              const SizedBox(width: 8),
              IconButton(
                tooltip: tr('Thêm NCC'),
                onPressed: _openAddSupplier,
                icon: const Icon(Icons.add_business, color: _blue),
              ),
            ],
          ],
        ),
        if (!_readOnly && _supplierId != null && _lines.isEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _importing ? null : _loadLastSupplierReceipt,
              icon: const Icon(Icons.history, size: 18),
              label: Text(tr('Lấy lại phiếu gần nhất của NCC')),
            ),
          ),
        const SizedBox(height: 12),
        TextField(
          controller: _receiptNoCtrl,
          readOnly: _readOnly,
          decoration: PosTheme.inputDecoration(
            label: 'Mã phiếu nhập',
            hint: 'Tự sinh khi lưu',
          ),
          onChanged: (v) => setState(() => _receiptNo = v.trim()),
        ),
        const SizedBox(height: 12),
        InputDecorator(
          decoration: PosTheme.inputDecoration(label: 'Trạng thái'),
          child: purchaseStatusChip(_status),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              flex: 2,
              child: TextField(
                controller: _invoiceSerialCtrl,
                readOnly: _readOnly,
                maxLength: 20,
                decoration: PosTheme.inputDecoration(label: 'Ký hiệu HĐ', hint: 'VD 1C26TAA')
                    .copyWith(counterText: ''),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 3,
              child: TextField(
                controller: _invoiceCtrl,
                readOnly: _readOnly,
                decoration: PosTheme.inputDecoration(label: 'Số HĐ đầu vào'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: _readOnly
              ? null
              : () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _invoiceDate ?? _importDate,
                    firstDate: DateTime(2020),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setState(() => _invoiceDate = d);
                },
          child: InputDecorator(
            decoration: PosTheme.inputDecoration(label: 'Ngày HĐ đầu vào').copyWith(
              suffixIcon: _invoiceDate != null && !_readOnly
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      tooltip: tr('Xóa ngày'),
                      onPressed: () => setState(() => _invoiceDate = null),
                    )
                  : const Icon(Icons.calendar_today, size: 18),
            ),
            child: Text(_invoiceDate == null
                ? tr('Chưa chọn — bảng kê VAT lấy theo ngày nhập')
                : DateFormat('dd/MM/yyyy').format(_invoiceDate!)),
          ),
        ),
        const SizedBox(height: 12),
        _buildDiscountField(),
        const SizedBox(height: 12),
        TextField(
          controller: _paidCtrl,
          readOnly: _readOnly,
          keyboardType: TextInputType.number,
          decoration: PosTheme.inputDecoration(label: 'Tiền trả nhà cung cấp'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String>(
          value: _paymentMethod,
          decoration: PosTheme.inputDecoration(label: 'Phương thức thanh toán'),
          items: _paymentMethods
              .map((m) => DropdownMenuItem(value: m, child: Text(tr(m))))
              .toList(),
          onChanged: _readOnly
              ? null
              : (v) => setState(() => _paymentMethod = v ?? 'Tiền mặt'),
        ),
        const Divider(height: 24),
        _totalRow('Tổng tiền hàng', _moneyFmt.format(_linesTotal)),
        _totalRow('Tổng VAT', _moneyFmt.format(_linesVatTotal)),
        _totalRow(
          'Giảm giá',
          _discountIsPercent
              ? '${_discountInput.toStringAsFixed(_discountInput % 1 == 0 ? 0 : 1)}% (${_moneyFmt.format(_computedReceiptDiscount)})'
              : _moneyFmt.format(_computedReceiptDiscount),
        ),
        _totalRow('Cần trả nhà cung cấp', _moneyFmt.format(_grandTotal),
            bold: true, color: _blue),
        _totalRow('Tính vào công nợ', _moneyFmt.format(_balanceDue),
            bold: true,
            color: _balanceDue > 0 ? Colors.orange.shade800 : null),
        const SizedBox(height: 12),
        TextField(
          controller: _noteCtrl,
          readOnly: _readOnly,
          maxLines: 3,
          decoration: PosTheme.inputDecoration(label: 'Ghi chú'),
        ),
      ],
    );
  }

  Widget? _buildReceiptActionBar(PermissionProvider perm) {
    if (!_readOnly && (perm.canEdit('PosPurchaseReceipts') || perm.canEdit('PosProducts'))) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: SboxColors.slate200)),
        ),
        padding: EdgeInsets.fromLTRB(
          12,
          8,
          12,
          8 + MediaQuery.paddingOf(context).bottom,
        ),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : () => _save(complete: false),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _blue,
                  side: const BorderSide(color: _blue),
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                child: Text(tr(_saving ? 'Đang lưu…' : 'Lưu tạm')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                onPressed: _saving ? null : () => _save(complete: true),
                style: FilledButton.styleFrom(
                  backgroundColor: _blue,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                ),
                child: Text(tr(_saving ? 'Đang lưu…' : 'Hoàn thành')),
              ),
            ),
            if (_receiptId != null) ...[
              const SizedBox(width: 4),
              IconButton(
                tooltip: tr('Xóa phiếu'),
                onPressed: _saving ? null : _deleteDraft,
                icon: const Icon(Icons.delete_outline, color: Colors.red),
              ),
            ],
          ],
        ),
      );
    }
    if (_status == 'Completed' &&
        _receiptId != null &&
        (perm.canEdit('PosPurchaseReceipts') || perm.canEdit('PosProducts'))) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: SboxColors.slate200)),
        ),
        padding: EdgeInsets.fromLTRB(
          12,
          8,
          12,
          8 + MediaQuery.paddingOf(context).bottom,
        ),
        child: OutlinedButton.icon(
          onPressed: _saving ? null : _voidCompleted,
          icon: const Icon(Icons.cancel_outlined, size: 18),
          label: Text(tr('Hủy phiếu')),
        ),
      );
    }
    if (_status == 'Cancelled' &&
        _receiptId != null &&
        (perm.canEdit('PosPurchaseReceipts') || perm.canEdit('PosProducts'))) {
      return Container(
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: SboxColors.slate200)),
        ),
        padding: EdgeInsets.fromLTRB(
          12,
          8,
          12,
          8 + MediaQuery.paddingOf(context).bottom,
        ),
        child: OutlinedButton.icon(
          onPressed: _saving ? null : _deleteDraft,
          icon: const Icon(Icons.delete_outline, size: 18),
          label: Text(tr('Xóa phiếu')),
        ),
      );
    }
    return null;
  }

  Widget _buildMobileReceiptLines() {
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      itemCount: _lines.length,
      itemBuilder: (_, i) {
        final l = _lines[i];
        return PosMobileLineItemCard(
          index: i + 1,
          code: l.productCode,
          name: l.productName,
          onRemove: _readOnly
              ? null
              : () {
                  setState(() {
                    l.dispose();
                    _lines.removeAt(i);
                  });
                },
          fields: [
            _unitCell(l),
            const SizedBox(height: 8),
            _qtyCell(l),
            const SizedBox(height: 8),
            TextField(
              controller: l.costCtrl,
              readOnly: _readOnly,
              focusNode: l.costFocus,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: tr('Giá nhập'),
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() => l.priceAuto = false),
            ),
            if (!_readOnly) PosPriceDeviationBadge(hint: _hintFor(l), typedNetPrice: l.netUnitCost),
            const SizedBox(height: 6),
            Text(tr('Thành tiền: ${_moneyFmt.format(l.lineTotal)} đ'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            _buildLotExpiryFields(l),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final actionBar = _buildReceiptActionBar(perm);
    if (!perm.canView('PosPurchaseReceipts') && !perm.canView('PosProducts')) {
      return Scaffold(body: Center(child: Text(tr('Không có quyền nhập hàng'))));
    }

    return PosDraftUnsavedScope(
      isDirty: () => _isDirty,
      onDiscard: () async {
        await _draftSaver?.discard();
      },
      message: 'Phiếu nhập có thay đổi chưa lưu. Thoát sẽ mất các dòng hàng vừa nhập.',
      child: PosBarcodeKeyboardScope(
      enabled: !_readOnly && !_loading,
      onBarcode: _onBarcodeScanned,
      child: Scaffold(
            backgroundColor: HrmPageChrome.background,
            appBar: AppBar(
              backgroundColor: SboxColors.appBarBg(Colors.white),
              foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
              elevation: 0,
              title: Row(
                children: [
                  const Icon(Icons.shopping_cart_outlined, color: _blue, size: 22),
                  const SizedBox(width: 8),
                  Text(tr(_receiptId == null ? 'Nhập hàng' : 'Nhập hàng · $_receiptNo')),
                ],
              ),
              bottom: _loading
                  ? null
                  : () {
                      final banner = posDocStatusBanner(_status,
                          completedLabel: 'Đã nhập hàng');
                      if (banner == null) return null;
                      return PreferredSize(
                        preferredSize: const Size.fromHeight(40),
                        child: banner,
                      );
                    }(),
            ),
            body: _loading
                ? const LoadingWidget()
                : posUseMobileList(context)
                    ? posMobileEditorScrollBody(
                        searchBar: _buildReceiptSearchBar(),
                        lines: ColoredBox(
                          color: Colors.white,
                          child: _lines.isEmpty
                              ? SizedBox(
                                  height: 200,
                                  child: Center(child: Text(tr('Chưa có hàng trong phiếu'))),
                                )
                              : _buildFullWidthLinesTable(),
                        ),
                        metaPanel: _buildReceiptMetaPanel(perm),
                        actionBar: actionBar,
                      )
                    : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          children: [
                            Container(
                              color: Colors.white,
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                              child: Row(
                                children: [
                                  if (!_readOnly)
                                    Expanded(
                                      child: PosPurchaseProductSearchBar(
                                        api: _api,
                                        readOnly: _readOnly,
                                        focusNode: _searchFocus,
                                        onPick: (pick) => _onPickProduct(pick),
                                        onBarcodePick: (pick) =>
                                            _onPickProduct(pick, mergeIfSame: true),
                                        onAddProduct: _openNewProduct,
                                      ),
                                    )
                                  else
                                    Expanded(
                                      child: Text(tr('Chi tiết phiếu nhập hàng'),
                                          style: TextStyle(
                                              fontSize: 16, fontWeight: FontWeight.w600)),
                                    ),
                                  const SizedBox(width: 4),
                                  IconButton(
                                    tooltip: tr('Quét mã vạch'),
                                    icon: const Icon(Icons.qr_code_scanner_outlined),
                                    onPressed: _readOnly ? null : _scanBarcode,
                                  ),
                                  IconButton(
                                    tooltip: tr('Tùy chọn hiển thị'),
                                    icon: const Icon(Icons.visibility_outlined),
                                    onPressed: _showColumnPicker,
                                  ),
                                  IconButton(
                                    tooltip: tr('Lệnh in'),
                                    icon: const Icon(Icons.print_outlined),
                                    onPressed: _lines.isEmpty ? null : _printReceipt,
                                  ),
                                  if (!_readOnly) _importButton(),
                                  _entryMenu(),
                                ],
                              ),
                            ),
                            Expanded(
                              child: _lines.isEmpty
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.inventory_2_outlined,
                                              size: 48, color: SboxColors.slate400),
                                          const SizedBox(height: 12),
                                          Text(tr('Chưa có hàng trong phiếu'),
                                              style: TextStyle(color: SboxColors.slate600)),
                                          const SizedBox(height: 8),
                                          Text(tr('Tìm theo mã, tên hoặc quét mã vạch (F3)'),
                                              style: TextStyle(
                                                  fontSize: 12, color: SboxColors.slate500)),
                                        ],
                                      ),
                                    )
                                  : ColoredBox(
                                      color: Colors.white,
                                      child: _buildFullWidthLinesTable(),
                                    ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: 320,
                        child: ColoredBox(
                          color: Colors.white,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.all(16),
                                  child: _buildReceiptMetaPanel(perm),
                                ),
                              ),
                              if (actionBar != null) actionBar,
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
    ),
    ),
    );
  }

  Widget _totalRow(String label, String value, {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(tr(label), style: TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
          Text(tr(value),
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                  color: color,
                  fontSize: bold ? 16 : 13)),
        ],
      ),
    );
  }

  int _colFlex(_PurchaseLineColumn c) => switch (c) {
        _PurchaseLineColumn.stt => 1,
        _PurchaseLineColumn.code => 2,
        _PurchaseLineColumn.name => 5,
        _PurchaseLineColumn.unit => 2,
        // 3 phần: chừa chỗ cho số sau 2 nút −/+.
        _PurchaseLineColumn.qty => 3,
        _PurchaseLineColumn.cost => 2,
        _PurchaseLineColumn.discount => 2,
        _PurchaseLineColumn.vat => 2,
        _PurchaseLineColumn.total => 2,
      };

  Widget _unitCell(_EditorLine l) {
    final views = l.unitViews;
    if (_readOnly || views.length <= 1) {
      return Text(trLabel(l.unitName), style: const TextStyle(fontSize: 13));
    }
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: l.selectedViewKey,
        isDense: true,
        isExpanded: true,
        items: views
            .map((v) => DropdownMenuItem<String>(
                  value: v.viewKey,
                  child: Text(tr(v.label), style: const TextStyle(fontSize: 13)),
                ))
            .toList(),
        onChanged: (key) {
          final view = views.where((x) => x.viewKey == key).firstOrNull;
          if (view == null) return;
          setState(() {
            final extra = view.unitId == null
                ? null
                : l.extraUnits.where((u) => u.id == view.unitId).firstOrNull;
            if (extra != null) {
              // Thùng = 24 lon → giá nhập gợi ý = giá vốn lon × 24.
              l.extraUnitId = extra.id;
              l.variantId = null;
              l.costCtrl.text = (l.baseCost * extra.conversionRate).toStringAsFixed(0);
            } else {
              l.extraUnitId = null;
              l.variantId = view.variantId;
              l.costCtrl.text =
                  (view.variantId != null ? view.costPrice : l.baseCost).toStringAsFixed(0);
            }
            // Đổi ĐVT = giá gợi ý mới: ưu tiên giá nhập gần nhất theo ĐVT đó.
            l.priceAuto = true;
            _applyHint(l);
          });
        },
      ),
    );
  }

  Widget _buildFullWidthLinesTable() {
    if (posUseMobileList(context)) {
      return _buildMobileReceiptLines();
    }
    final cols = _PurchaseLineColumn.values
        .where((c) => _visibleColumns.contains(c))
        .toList();

    Widget headerCell(String label, int flex) => Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Text(tr(label),
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ),
        );

    Widget dataCell(Widget child, int flex) => Expanded(
          flex: flex,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: child,
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: SboxColors.slate50,
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...cols.map((c) => headerCell(c.label, _colFlex(c))),
                if (!_readOnly)
                  const SizedBox(
                    width: 40,
                    child: Center(child: SizedBox.shrink()),
                  ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.separated(
            itemCount: _lines.length,
            separatorBuilder: (_, __) => Divider(height: 1, color: SboxColors.slate200),
            itemBuilder: (_, i) {
              final l = _lines[i];
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ...cols.map((c) {
                      final flex = _colFlex(c);
                      switch (c) {
                        case _PurchaseLineColumn.stt:
                          return dataCell(
                              Text(tr('${i + 1}'), style: const TextStyle(fontSize: 13)), flex);
                        case _PurchaseLineColumn.code:
                          return dataCell(
                              Text(tr(l.productCode), style: const TextStyle(fontSize: 13)), flex);
                        case _PurchaseLineColumn.name:
                          return dataCell(
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(trLabel(l.productName),
                                    style: const TextStyle(
                                        fontSize: 13, fontWeight: FontWeight.w500)),
                                if (!_readOnly)
                                  InkWell(
                                    onTap: () => _editLineNote(l),
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.edit_outlined,
                                              size: 12, color: SboxColors.slate600),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              tr(l.lineNoteCtrl.text.isEmpty
                                                  ? 'Ghi chú…'
                                                  : l.lineNoteCtrl.text),
                                              style: TextStyle(
                                                fontSize: 11,
                                                color: l.lineNoteCtrl.text.isEmpty
                                                    ? SboxColors.slate500
                                                    : SboxColors.slate700,
                                              ),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                else if (l.lineNoteCtrl.text.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      tr(l.lineNoteCtrl.text),
                                      style: TextStyle(
                                          fontSize: 11, color: SboxColors.slate600),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                _buildLotExpiryFields(l),
                              ],
                            ),
                            flex,
                          );
                        case _PurchaseLineColumn.unit:
                          return dataCell(_unitCell(l), flex);
                        case _PurchaseLineColumn.qty:
                          return dataCell(_qtyCell(l), flex);
                        case _PurchaseLineColumn.cost:
                          return dataCell(
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                TextField(
                                  controller: l.costCtrl,
                                  readOnly: _readOnly,
                                  focusNode: l.costFocus,
                                  keyboardType: TextInputType.number,
                                  // Enter ở ô giá → về ô tìm hàng để thêm dòng tiếp.
                                  onSubmitted: (_) => _searchFocus.requestFocus(),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                    contentPadding:
                                        EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                                  ),
                                  onChanged: (_) => setState(() => l.priceAuto = false),
                                ),
                                if (!_readOnly)
                                  PosPriceDeviationBadge(
                                    hint: _hintFor(l),
                                    typedNetPrice: l.netUnitCost,
                                    compact: true,
                                  ),
                              ],
                            ),
                            flex,
                          );
                        case _PurchaseLineColumn.discount:
                          return dataCell(
                            TextField(
                              controller: l.discountCtrl,
                              readOnly: _readOnly,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                isDense: true,
                                border: OutlineInputBorder(),
                                contentPadding:
                                    EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                            flex,
                          );
                        case _PurchaseLineColumn.vat:
                          return dataCell(_vatCell(l), flex);
                        case _PurchaseLineColumn.total:
                          return dataCell(
                            Text(tr(_moneyFmt.format(l.lineTotal)),
                                style: const TextStyle(
                                    fontSize: 13, fontWeight: FontWeight.w600)),
                            flex,
                          );
                      }
                    }),
                    if (!_readOnly)
                      SizedBox(
                        width: 40,
                        child: IconButton(
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            setState(() {
                              l.dispose();
                              _lines.removeAt(i);
                            });
                          },
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
