import 'dart:convert';

import '../widgets/pos/pos_unit_qty_convert.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_product.dart';
import '../models/pos_purchase.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../utils/pos_qty_rules.dart';
import '../utils/pos_mutation_result.dart';
import '../utils/pos_sheet_document_print.dart';
import '../models/pos_print_template.dart';
import '../utils/pos_purchase_product_lookup.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/loading_widget.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import '../widgets/pos/pos_purchase_product_search_bar.dart';
import '../widgets/pos/pos_purchase_entry_tools.dart';
import '../widgets/pos/pos_supplier_form_dialog.dart';
import '../widgets/pos/pos_purchase_toolbar.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/pos_barcode_scanner.dart';
import '../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../widgets/pos/pos_serial_list_dialog.dart';

import '../theme/sbox_tokens.dart';
const _blue = SboxColors.brand600;

class _ReturnLine {
  final String productId;
  final String productCode;
  final String productName;
  final String baseUnitName;
  final double importCost;
  String? variantId;
  List<PosProductVariant> variants;
  final TextEditingController qtyCtrl;
  final TextEditingController returnPriceCtrl;
  final TextEditingController discountCtrl;
  final TextEditingController lineNoteCtrl;
  bool requiresSerial;
  List<String> serials;
  /// Thuế suất VAT đầu vào (theo dòng phiếu nhập gốc). null = hàng thêm tay — máy chủ lấy theo lần nhập gần nhất.
  double? vatRate;
  /// ĐVT theo file Excel / nháp khi chưa nạp danh sách biến thể.
  String? unitNameHint;
  /// Giá trả đang là giá tự gợi ý (giá vốn / giá nhập gần nhất của NCC): đổi NCC thì cập nhật; gõ giá là thôi.
  bool priceAuto = true;
  final FocusNode qtyFocus = FocusNode();
  final FocusNode priceFocus = FocusNode();

  _ReturnLine({
    required this.productId,
    required this.productCode,
    required this.productName,
    this.baseUnitName = 'Cái',
    this.importCost = 0,
    this.variantId,
    this.variants = const [],
    double qty = 1,
    double returnPrice = 0,
    double discount = 0,
    String? lineNote,
    this.requiresSerial = false,
    List<String>? serials,
    this.vatRate,
  })  : serials = serials ?? <String>[],
        qtyCtrl = TextEditingController(text: PosQtyRules.formatInput(qty)),
        returnPriceCtrl = TextEditingController(text: returnPrice.toStringAsFixed(0)),
        discountCtrl = TextEditingController(text: discount.toStringAsFixed(0)),
        lineNoteCtrl = TextEditingController(text: lineNote ?? '');

  String get lineKey => '$productId:${variantId ?? 'base'}';

  PosProduct get _productStub => PosProduct(
        id: productId,
        productCode: productCode,
        name: productName,
        baseUnitName: baseUnitName,
        variantCount: variants.length,
      );

  List<PosProductUnitView> get unitViews =>
      buildPosProductUnitViews(_productStub, variants);

  String get unitName =>
      unitViews.where((v) => v.variantId == variantId).firstOrNull?.label ??
      unitNameHint ??
      baseUnitName;

  double get returnPrice => double.tryParse(returnPriceCtrl.text.replaceAll(',', '')) ?? 0;

  /// Dữ liệu nháp trên máy (định dạng chung với màn điện thoại).
  Map<String, dynamic> toDraftJson() => {
        'productId': productId,
        'productCode': productCode,
        'productName': productName,
        'baseUnitName': baseUnitName,
        'variantId': variantId,
        'unitName': unitName,
        'qty': PosQtyRules.parse(qtyCtrl.text) ?? 0,
        'price': returnPrice,
        'importCost': importCost,
        'discount': double.tryParse(discountCtrl.text.replaceAll(',', '')) ?? 0,
        'note': lineNoteCtrl.text.trim(),
        'serials': serials,
        'requiresSerial': requiresSerial,
        'vatRate': vatRate,
        'priceAuto': priceAuto,
      };

  double get lineTotal {
    final qty = PosQtyRules.parse(qtyCtrl.text) ?? 0;
    final price = double.tryParse(returnPriceCtrl.text.replaceAll(',', '')) ?? 0;
    final disc = double.tryParse(discountCtrl.text.replaceAll(',', '')) ?? 0;
    return (qty * price - disc).clamp(0, double.infinity);
  }

  double get vatAmount =>
      vatRate == null || vatRate! <= 0 ? 0 : (lineTotal * vatRate! / 100).roundToDouble();

  Map<String, dynamic> toInputJson() => {
        'productId': productId,
        if (variantId != null) 'variantId': variantId,
        'qty': PosQtyRules.parse(qtyCtrl.text) ?? 0,
        'costPrice': double.tryParse(returnPriceCtrl.text.replaceAll(',', '')) ?? 0,
        'discountAmount': double.tryParse(discountCtrl.text.replaceAll(',', '')) ?? 0,
        'unitName': unitName,
        if (lineNoteCtrl.text.trim().isNotEmpty) 'lineNote': lineNoteCtrl.text.trim(),
        if (requiresSerial && serials.isNotEmpty) 'serialNumbers': serials,
        if (vatRate != null) 'vatRate': vatRate,
      };

  void dispose() {
    qtyCtrl.dispose();
    returnPriceCtrl.dispose();
    discountCtrl.dispose();
    lineNoteCtrl.dispose();
    qtyFocus.dispose();
    priceFocus.dispose();
  }
}

class PosPurchaseReturnEditorScreen extends StatefulWidget {
  const PosPurchaseReturnEditorScreen({
    super.key,
    this.returnId,
    this.sourceReceiptId,
  });

  final String? returnId;
  final String? sourceReceiptId;

  @override
  State<PosPurchaseReturnEditorScreen> createState() =>
      _PosPurchaseReturnEditorScreenState();
}

class _PosPurchaseReturnEditorScreenState
    extends State<PosPurchaseReturnEditorScreen> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _discountCtrl = TextEditingController(text: '0');
  final _refundReceivedCtrl = TextEditingController(text: '0');
  final _returnNoCtrl = TextEditingController();
  final _receiptSearchCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  String _paymentMethod = 'Tiền mặt';

  bool _loading = true;
  bool _saving = false;
  /// Ảnh chụp phiếu lúc mở / vừa lưu — khác đi thì hỏi trước khi rời màn.
  String? _cleanSnapshot;
  String? _returnId;
  String _returnNo = '';
  String _status = 'Draft';
  String? _supplierId;
  String? _sourceReceiptId;
  String? _sourceReceiptNo;
  String? _returnedBy;
  DateTime _returnDate = DateTime.now();
  List<PosSupplierFull> _suppliers = [];
  final List<_ReturnLine> _lines = [];

  bool get _readOnly => _status != 'Draft';

  /// Giá nhập gần nhất theo NCC đang chọn — gợi ý giá trả.
  final _priceBook = PosLastPurchasePriceBook();
  /// Ô tìm hàng — Enter ở ô Giá trả quay về đây để thêm dòng tiếp.
  final _searchFocus = FocusNode();
  /// Tự lưu nháp trên máy cho phiếu mới (mở trống) chưa lưu.
  PosDocDraftAutosaver? _draftSaver;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    _returnId = widget.returnId;
    _sourceReceiptId = widget.sourceReceiptId;
    _bootstrap();
  }

  @override
  void dispose() {
    // Ghi nháp lần cuối (đọc dữ liệu đồng bộ trước khi hủy các ô nhập).
    _draftSaver?.flush();
    _draftSaver?.dispose();
    _searchFocus.dispose();
    _noteCtrl.dispose();
    _discountCtrl.dispose();
    _refundReceivedCtrl.dispose();
    _returnNoCtrl.dispose();
    _receiptSearchCtrl.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() => _loading = true);
    final auth = Provider.of<AuthProvider>(context, listen: false);
    _returnedBy ??= auth.currentUser?.fullName ?? auth.currentUser?.email;
    await _loadSuppliers();
    if (_returnId != null && _returnId!.isNotEmpty) {
      await _loadReturn(_returnId!);
    } else if (_sourceReceiptId != null && _sourceReceiptId!.isNotEmpty) {
      await _loadFromReceipt(_sourceReceiptId!);
    }
    if (mounted) {
      setState(() => _loading = false);
      _cleanSnapshot = _snapshot();
      final blankNew = (widget.returnId == null || widget.returnId!.isEmpty) &&
          (widget.sourceReceiptId == null || widget.sourceReceiptId!.isEmpty);
      if (blankNew) {
        await _offerDraftRestore();
      } else if (!_readOnly) {
        await _refreshLastPrices(applyAuto: false);
      }
    }
  }

  // ── Nháp trên máy ──

  String get _draftKey {
    final u = Provider.of<AuthProvider>(context, listen: false).currentUser;
    return PosDocDraftStore.key(kPosDocKindPurchaseReturn, storeId: u?.storeId, userId: u?.id);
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
    if (_loading || _readOnly || (_returnId != null && _returnId!.isNotEmpty)) return null;
    if (_lines.isEmpty && _supplierId == null && _noteCtrl.text.trim().isEmpty) return null;
    return {
      'supplierId': _supplierId,
      'sourceReceiptId': _sourceReceiptId,
      'sourceReceiptNo': _sourceReceiptNo,
      'note': _noteCtrl.text.trim(),
      'discount': _discountCtrl.text.trim(),
      'refund': _refundReceivedCtrl.text.trim(),
      'paymentMethod': _paymentMethod,
      'lines': [for (final l in _lines) l.toDraftJson()],
    };
  }

  Future<void> _restoreDraft(PosDocDraft d) async {
    final m = d.data;
    String? s(dynamic v) {
      final t = v?.toString().trim();
      return t == null || t.isEmpty ? null : t;
    }

    final fresh = <_ReturnLine>[];
    for (final j in d.lines) {
      final pid = s(j['productId']);
      if (pid == null) continue;
      final unitName = s(j['unitName']);
      final price = posDraftNum(j['price']);
      final line = _ReturnLine(
        productId: pid,
        productCode: j['productCode']?.toString() ?? '',
        productName: j['productName']?.toString() ?? '',
        baseUnitName: s(j['baseUnitName']) ?? unitName ?? 'Cái',
        importCost: posDraftNum(j['importCost'], price),
        variantId: s(j['variantId']),
        qty: posDraftNum(j['qty'], 1),
        returnPrice: price,
        discount: posDraftNum(j['discount']),
        lineNote: s(j['note']),
        requiresSerial: j['requiresSerial'] == true,
        serials: [for (final x in (j['serials'] as List? ?? const [])) x.toString()],
        vatRate: j['vatRate'] == null ? null : posDraftNum(j['vatRate']),
      );
      line.priceAuto = j['priceAuto'] == true;
      if (line.variantId != null) line.unitNameHint = unitName;
      fresh.add(line);
    }
    setState(() => _importing = true);
    await _hydrateVariants(fresh);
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
      _supplierId = _suppliers.any((x) => x.id == sid) ? sid : null;
      _sourceReceiptId = s(m['sourceReceiptId']);
      _sourceReceiptNo = s(m['sourceReceiptNo']);
      _noteCtrl.text = m['note']?.toString() ?? '';
      _discountCtrl.text = m['discount']?.toString() ?? '0';
      _refundReceivedCtrl.text = m['refund']?.toString() ?? '0';
      if (pm == 'Tiền mặt' || pm == 'Chuyển khoản') _paymentMethod = pm!;
      _lines.addAll(fresh);
    });
    await _refreshLastPrices(applyAuto: false);
  }

  // ── Giá nhập gần nhất (gợi ý giá trả) ──

  PosPurchasePriceHint? _hintFor(_ReturnLine l) =>
      _priceBook.hint(l.productId, variantId: l.variantId, unitName: l.unitName);

  bool _applyHint(_ReturnLine l) {
    final h = _hintFor(l);
    if (h == null) return false;
    l.returnPriceCtrl.text = h.netPrice.toStringAsFixed(0);
    // Thuế suất chỉ theo lần nhập của đúng NCC; còn lại để trống — máy chủ tự lấy.
    l.vatRate = h.source.sameSupplier && _supplierId != null ? h.vatRate : null;
    return true;
  }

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

  Future<void> _fillLastPrice(_ReturnLine line) async {
    _priceBook.setSupplier(_supplierId);
    await _priceBook.ensure(_api, [line.productId]);
    if (!mounted || !_lines.contains(line) || !line.priceAuto) return;
    setState(() => _applyHint(line));
  }

  void _onSupplierChanged(String? v) {
    setState(() => _supplierId = v);
    if (_priceBook.setSupplier(v)) _refreshLastPrices();
  }

  // ── Nhập Excel / dán ──

  /// Nạp biến thể cho dòng thêm hàng loạt (tối đa 150 mặt hàng; quá thì dùng ĐVT ghi sẵn).
  Future<void> _hydrateVariants(List<_ReturnLine> lines) async {
    final ids = {for (final l in lines) if (l.variantId != null && l.variants.isEmpty) l.productId};
    if (ids.isEmpty || ids.length > 150) return;
    await posRunLimited([
      for (final id in ids)
        () async {
          final vRes = await _api.getPosProductVariants(id);
          if (vRes['isSuccess'] != true || vRes['data'] is! List) return;
          final vs = [
            for (final x in vRes['data'] as List)
              if (x is Map) PosProductVariant.fromJson(Map<String, dynamic>.from(x)),
          ];
          for (final l in lines) {
            if (l.productId == id && l.variants.isEmpty) l.variants = vs;
          }
        },
    ]);
  }

  Future<void> _importFromExcel() async {
    if (_readOnly || _importing) return;
    final picked = await posPickPurchaseDocLines(context, isReturn: true, supplierId: _supplierId);
    if (picked.isEmpty || !mounted) return;
    setState(() => _importing = true);
    final fresh = <_ReturnLine>[];
    try {
      _priceBook.setSupplier(_supplierId);
      await _priceBook.ensure(_api, picked.map((r) => r.productId!));
      if (!mounted) return;
      var added = 0;
      var merged = 0;
      for (final r in picked) {
        // Màn trả hàng không có ĐVT quy đổi: dòng theo thùng / lốc quy về đơn vị cơ bản.
        final unitId = (r.unitId ?? '').isEmpty ? null : r.unitId;
        final rate = unitId != null && r.conversionRate > 0 ? r.conversionRate : 1.0;
        final qty = (r.qty > 0 ? r.qty : 1.0) * rate;
        final key = '${r.productId}:${r.variantId ?? 'base'}';
        final existing = _lines.where((l) => l.lineKey == key).firstOrNull ??
            fresh.where((l) => l.lineKey == key).firstOrNull;
        if (existing != null) {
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
        final baseUnit = r.baseUnitName.trim().isNotEmpty ? r.baseUnitName : 'Cái';
        final unitName = unitId != null
            ? baseUnit
            : (r.unitName.trim().isNotEmpty ? r.unitName : baseUnit);
        final hint = _priceBook.hint(r.productId!, variantId: r.variantId, unitName: unitName);
        final price = posImportedReturnPrice(r, hint, rate: rate);
        final line = _ReturnLine(
          productId: r.productId!,
          productCode: r.productCode ?? r.code,
          productName: r.productName ?? r.code,
          baseUnitName: baseUnit,
          importCost: r.costPrice / rate,
          variantId: r.variantId,
          qty: qty,
          returnPrice: price.price,
          discount: r.discount ?? 0,
          lineNote: r.note,
          requiresSerial: r.hasSerial,
          serials: List<String>.from(r.serials),
          vatRate: price.vatRate,
        );
        line.priceAuto = !price.fromFile;
        if (r.variantId != null) line.unitNameHint = unitName;
        fresh.add(line);
        added++;
      }
      await _hydrateVariants(fresh);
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

  Future<void> _onEntryAction(PosPurchaseEntryAction a) async {
    switch (a) {
      case PosPurchaseEntryAction.importLines:
        await _importFromExcel();
      case PosPurchaseEntryAction.template:
        await posDownloadPurchaseTemplate(isReturn: true);
      case PosPurchaseEntryAction.exportExcel:
        final id = _returnId;
        if (id != null && id.isNotEmpty) {
          await posExportPurchaseDocExcel(kPosDocKindPurchaseReturn, id, _returnNo);
        }
      case PosPurchaseEntryAction.loadLast:
        break;
    }
  }

  Widget _entryMenu() => PosPurchaseEntryMenu(
        canImport: !_readOnly,
        canExport: _returnId != null && _returnId!.isNotEmpty,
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

  /// Enter ở ô SL → ô Giá trả (chọn sẵn để gõ đè).
  void _focusPrice(_ReturnLine l) {
    l.priceFocus.requestFocus();
    l.returnPriceCtrl.selection =
        TextSelection(baseOffset: 0, extentOffset: l.returnPriceCtrl.text.length);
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

  Future<void> _loadVariantsForLine(_ReturnLine line) async {
    if (line.variants.isNotEmpty) return;
    final vRes = await _api.getPosProductVariants(line.productId);
    if (vRes['isSuccess'] == true && vRes['data'] is List) {
      line.variants = (vRes['data'] as List)
          .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
          .toList();
    }
  }

  void _applyReturn(PosPurchaseReturn r) {
    for (final l in _lines) {
      l.dispose();
    }
    _lines.clear();
    for (final ln in r.lines) {
      final line = _ReturnLine(
        productId: ln.productId,
        productCode: ln.productCode,
        productName: ln.productName,
        baseUnitName: ln.unitName ?? 'Cái',
        importCost: ln.costPrice,
        variantId: ln.variantId,
        qty: ln.qty,
        returnPrice: ln.costPrice,
        discount: ln.discountAmount,
        lineNote: ln.lineNote,
        requiresSerial: ln.requiresSerial,
        serials: List<String>.from(ln.serialNumbers),
        vatRate: ln.vatRate,
      );
      line.priceAuto = false;
      _loadVariantsForLine(line);
      _lines.add(line);
    }
    // «Tải PN» nhận mẫu phiếu với id GUID rỗng (chưa lưu) — coi là phiếu mới, không thì Hoàn thành
    // gửi PUT /returns/0000… → «Không tìm thấy phiếu».
    _returnId = r.id.isEmpty || RegExp(r'^[0-]+$').hasMatch(r.id) ? null : r.id;
    _returnNo = r.returnNo;
    _returnNoCtrl.text = r.returnNo;
    _status = r.status;
    _supplierId = r.supplierId;
    _sourceReceiptId = r.sourceReceiptId;
    _sourceReceiptNo = r.sourceReceiptNo;
    _returnDate = r.returnDate?.toLocal() ?? DateTime.now();
    _returnedBy = r.returnedBy;
    _noteCtrl.text = r.note ?? '';
    _discountCtrl.text = r.discountAmount.toStringAsFixed(0);
    _refundReceivedCtrl.text = r.refundReceived.toStringAsFixed(0);
  }

  Future<void> _loadReturn(String id) async {
    final res = await _api.getPosPurchaseReturn(id);
    if (!mounted || res['isSuccess'] != true) return;
    setState(() => _applyReturn(
        PosPurchaseReturn.fromJson(res['data'] as Map<String, dynamic>)));
  }

  Future<void> _loadFromReceipt(String receiptId) async {
    final res = await _api.getPosPurchaseReturnFromReceipt(receiptId);
    if (!mounted || res['isSuccess'] != true) return;
    setState(() => _applyReturn(
        PosPurchaseReturn.fromJson(res['data'] as Map<String, dynamic>)));
  }

  Future<void> _loadFromReceiptSearch() async {
    final q = _receiptSearchCtrl.text.trim();
    if (q.isEmpty) return;
    setState(() => _loading = true);

    String? receiptId;
    final isGuid = RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(q);
    if (isGuid) {
      receiptId = q;
    } else {
      final listRes = await _api.getPosPurchaseReceipts(search: q, pageSize: 1);
      if (listRes['isSuccess'] == true && listRes['data'] is Map) {
        final items = (listRes['data'] as Map)['items'] as List? ?? [];
        if (items.isNotEmpty) {
          receiptId = (items.first as Map)['id']?.toString();
        }
      }
    }

    if (receiptId == null) {
      if (mounted) {
        NotificationOverlayManager().showError(
            title: 'Không tìm thấy', message: tr('Không tìm thấy phiếu nhập "$q"'));
        setState(() => _loading = false);
      }
      return;
    }

    await _loadFromReceipt(receiptId);
    if (mounted) setState(() => _loading = false);
  }

  double get _linesTotal => _lines.fold(0.0, (a, l) => a + l.lineTotal);

  double get _discountAmount =>
      double.tryParse(_discountCtrl.text.replaceAll(',', '')) ?? 0;

  double get _refundReceived =>
      double.tryParse(_refundReceivedCtrl.text.replaceAll(',', '')) ?? 0;

  /// VAT đầu vào trả lại — NCC hoàn cả phần thuế đã thu khi bán cho cửa hàng.
  double get _linesVat => _lines.fold(0.0, (a, l) => a + l.vatAmount);

  bool get _hasUnknownVat => _lines.any((l) => l.vatRate == null);

  double get _supplierOwed =>
      (_linesTotal + _linesVat - _discountAmount).clamp(0, double.infinity);

  double get _debtBalance => _supplierOwed - _refundReceived;

  Future<void> _onPickProduct(PosPurchaseLookupPick pick) async {
    if (_readOnly) return;
    List<PosProductVariant> variants = [];
    if (pick.product.variantCount > 0) {
      final vRes = await _api.getPosProductVariants(pick.product.id);
      if (vRes['isSuccess'] == true && vRes['data'] is List) {
        variants = (vRes['data'] as List)
            .map((e) => PosProductVariant.fromJson(e as Map<String, dynamic>))
            .toList();
      }
    }
    final addQty = (pick.qty == null || pick.qty! <= 0) ? 1.0 : pick.qty!;
    final view = resolveUnitView(pick.product, variants, pick.variantId);
    final cost = view.costPrice > 0 ? view.costPrice : pick.product.costPrice;
    final key = '${pick.product.id}:${view.variantId ?? 'base'}';
    final existingIdx = _lines.indexWhere((l) => l.lineKey == key);
    if (existingIdx >= 0) {
      final cur = PosQtyRules.parse(_lines[existingIdx].qtyCtrl.text) ?? 0;
      final next = cur + addQty;
      _lines[existingIdx].qtyCtrl.text = PosQtyRules.formatInput(next);
      setState(() {});
      return;
    }
    final line = _ReturnLine(
      productId: pick.product.id,
      productCode: view.displayCode,
      productName: pick.product.name,
      baseUnitName: pick.product.baseUnitName,
      importCost: cost,
      variantId: view.variantId,
      variants: variants,
      qty: addQty,
      returnPrice: cost,
      requiresSerial: pick.product.requiresSerial,
    );
    await _loadVariantsForLine(line);
    setState(() => _lines.add(line));
    // Giá trả mặc định = giá nhập gần nhất của NCC (thiếu thì NCC bất kỳ, rồi giá vốn như cũ).
    _fillLastPrice(line);
  }

  Future<void> _scanBarcode() async {
    if (_readOnly) return;
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    final pick = await lookupOrPickPosProduct(context, _api, code);
    if (pick != null && mounted) await _onPickProduct(pick);
  }

  Future<void> _editLineNote(_ReturnLine line) async {
    final ctrl = TextEditingController(text: line.lineNoteCtrl.text);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Ghi chú dòng hàng')),
        content: TextField(controller: ctrl, maxLines: 3),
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

  void _adjustQty(_ReturnLine line, double delta) {
    final cur = PosQtyRules.parse(line.qtyCtrl.text) ?? 0;
    final next = (cur + delta).clamp(0.0001, double.infinity);
    line.qtyCtrl.text = PosQtyRules.formatInput(next);
    setState(() {});
  }

  Map<String, dynamic> _buildBody({required bool complete}) => {
        'supplierId': _supplierId,
        'sourceReceiptId': _sourceReceiptId,
        'note': _noteCtrl.text.trim(),
        'discountAmount': _discountAmount,
        'refundReceived': _refundReceived,
        'returnDate': _returnDate.toUtc().toIso8601String(),
        'returnedBy': _returnedBy,
        'complete': complete,
        'lines': _lines.map((l) => l.toInputJson()).toList(),
      };

  Future<void> _save({required bool complete}) async {
    if (_lines.isEmpty) {
      NotificationOverlayManager()
          .showWarning(title: 'Phiếu trống', message: tr('Thêm ít nhất một dòng hàng'));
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
      for (final l in _lines) {
        final qty = (PosQtyRules.parse(l.qtyCtrl.text) ?? 0).round();
        if (l.requiresSerial && l.serials.isNotEmpty && l.serials.length != qty) {
          NotificationOverlayManager().showWarning(
            title: 'Thiếu seri',
            message: tr('«${l.productName}» cần chọn đủ $qty seri máy trả (đang có ${l.serials.length})'),
          );
          return;
        }
      }
    }
    setState(() => _saving = true);
    final body = _buildBody(complete: complete);
    Map<String, dynamic> res;
    if (_returnId != null && _returnId!.isNotEmpty) {
      res = await _api.updatePosPurchaseReturn(_returnId!, body);
    } else {
      res = await _api.createPosPurchaseReturn(body);
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      PosDocMutationResult? completeCheck;
      if (complete) {
        completeCheck = PosDocMutationResult.parse(
          Map<String, dynamic>.from(res),
          expectedStatus: 'Completed',
          completedLabel: 'Đã trả hàng',
        );
        if (!completeCheck.ok) {
          NotificationOverlayManager().showError(
            title: 'Không hoàn thành được phiếu trả hàng nhập',
            message: completeCheck.errorMessage ?? 'Kiểm tra kết nối rồi thử lại.',
          );
          return;
        }
      }
      final r = PosPurchaseReturn.fromJson(res['data'] as Map<String, dynamic>);
      NotificationOverlayManager().showSuccess(
        title: complete ? 'Đã trả hàng' : 'Đã lưu phiếu tạm',
        message: complete
            ? completeCheck!.successMessage(r.returnNo, completedLabel: 'Đã trả hàng')
            : r.returnNo,
      );
      await _draftSaver?.discard();
      if (!mounted) return;
      if (complete && mounted) {
        ScreenRefreshNotifier.refreshPosAfterStockChange();
        Navigator.pop(context, true);
      } else {
        await _loadReturn(r.id);
        if (mounted) _cleanSnapshot = _snapshot();
      }
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không lưu được phiếu trả hàng nhập', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _completeExisting() async {
    if (_returnId == null) return;
    setState(() => _saving = true);
    final res = await _api.completePosPurchaseReturn(_returnId!);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Completed',
      completedLabel: 'Đã trả hàng',
    );
    if (result.ok) {
      NotificationOverlayManager().showSuccess(
        title: 'Hoàn tất',
        message: result.successMessage(_returnNo, completedLabel: 'Đã trả hàng'),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hoàn thành được phiếu trả hàng nhập',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _printReturn() async {
    final supplier = _suppliers.where((s) => s.id == _supplierId).firstOrNull;
    double n(TextEditingController c) => double.tryParse(c.text.replaceAll(',', '')) ?? 0;
    await printPosSheetDocument(
      context,
      documentType: PosPrintDocumentTypes.purchaseReturn,
      title: 'Phiếu trả hàng nhập ${_returnNo.isEmpty ? 'tạm' : _returnNo}',
      referenceNo: _returnNo,
      referenceId: _returnId,
      lines: [
        for (final l in _lines)
          {
            'Ma_Hang': l.productCode,
            'Ten_Hang_Hoa': l.productName,
            'Ten_Hang_Goc': l.productName,
            'Don_Vi_Tinh': l.unitName,
            'So_Luong': posSheetQty((PosQtyRules.parse(l.qtyCtrl.text) ?? 0)),
            'Don_Gia': posSheetMoney(n(l.returnPriceCtrl)),
            'Chiet_Khau': posSheetMoney(n(l.discountCtrl)),
            'Thanh_Tien': posSheetMoney(l.lineTotal),
            'Ghi_Chu': [
              if (l.serials.isNotEmpty) 'Serial: ${l.serials.join(', ')}',
              if (l.lineNoteCtrl.text.trim().isNotEmpty) l.lineNoteCtrl.text.trim(),
            ].join(' · '),
          },
      ],
      data: {
        ...posSheetDateData(_returnDate),
        'Ma_Don_Hang': _returnNo,
        'Nha_Cung_Cap': supplier?.name ?? '',
        'Ma_NCC': supplier?.supplierCode ?? '',
        'Dia_Chi_NCC': supplier?.address ?? '',
        'SDT_NCC': supplier?.phone ?? '',
        'MST_NCC': supplier?.taxCode ?? '',
        'Ma_Phieu_Goc': _sourceReceiptNo ?? '',
        'Nguoi_Lap': _returnedBy ?? '',
        'Ghi_Chu': _noteCtrl.text.trim(),
        'Hinh_Thuc_Thanh_Toan': _refundReceived > 0 ? _paymentMethod : '',
        'Tong_So_Luong': posSheetQty(_lines.fold<double>(0, (a, l) => a + (PosQtyRules.parse(l.qtyCtrl.text) ?? 0))),
        'Tong_Tien_Hang': posSheetMoney(_linesTotal),
        'Chiet_Khau_Hoa_Don': posSheetMoney(_discountAmount),
        'Tong_Cong': posSheetMoney(_supplierOwed),
        'Tong_Cong_Bang_Chu': posSheetMoneyWords(_supplierOwed),
        'NCC_Da_Hoan': posSheetMoney(_refundReceived),
        'Con_Lai': posSheetMoney(_debtBalance),
      },
    );
  }

  Future<void> _deleteDraft() async {
    if (_returnId == null || _returnId!.isEmpty) {
      await _draftSaver?.discard();
      if (mounted) Navigator.pop(context);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa phiếu')),
        content: Text(tr('Xóa hẳn phiếu $_returnNo?')),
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
    final res = await _api.deletePosPurchaseReturn(_returnId!);
    if (!mounted) return;
    final deleteResult = PosDocMutationResult.parseDelete(
      Map<String, dynamic>.from(res),
    );
    if (deleteResult.ok) {
      NotificationOverlayManager().showSuccess(title: 'Đã xóa', message: _returnNo);
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được phiếu trả hàng nhập',
        message: deleteResult.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _voidCompleted() async {
    if (_returnId == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy phiếu trả hàng')),
        content: Text(tr('Hủy phiếu $_returnNo và hoàn hàng về kho?')),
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
    final res = await _api.cancelPosPurchaseReturn(_returnId!);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Cancelled',
      completedLabel: 'Đã trả hàng',
    );
    if (result.ok) {
      setState(() => _status = result.status);
      NotificationOverlayManager().showSuccess(
        title: 'Đã hủy',
        message: result.successMessage(_returnNo,
            stockNote: 'Đã hoàn kho', completedLabel: 'Đã trả hàng'),
      );
      await _loadReturn(_returnId!);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hủy được phiếu trả hàng nhập',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Widget _qtyCell(_ReturnLine l) {
    if (_readOnly) return Text(tr(l.qtyCtrl.text), style: const TextStyle(fontSize: 13));
    return Row(
      children: [
        IconButton(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          // 36dp, không giữ vùng chạm 48dp — tránh 2 nút chiếm hết ô số lượng.
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          icon: const Icon(Icons.remove, size: 18),
          onPressed: () => _adjustQty(l, -1),
        ),
        Expanded(
          child: TextField(
            controller: l.qtyCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            focusNode: l.qtyFocus,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _focusPrice(l),
            textAlign: TextAlign.center,
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          // 36dp, không giữ vùng chạm 48dp — tránh 2 nút chiếm hết ô số lượng.
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          icon: const Icon(Icons.add, size: 18, color: _blue),
          onPressed: () => _adjustQty(l, 1),
        ),
        if (l.variantId == null)
          PosUnitConvertButton(
            api: _api,
            compact: true,
            productId: l.productId,
            productName: l.productName,
            baseUnit: l.baseUnitName,
            onQty: (v) {
              setState(() => l.qtyCtrl.text = PosQtyRules.formatInput(v));
            },
          ),
      ],
    );
  }

  Future<void> _editSerials(_ReturnLine l) async {
    final qty = (PosQtyRules.parse(l.qtyCtrl.text) ?? 0).round();
    final r = await showPosSerialListDialog(
      context,
      productName: l.productName,
      qty: qty,
      initial: l.serials,
      readOnly: _readOnly,
      hint: 'Seri máy trả nhà cung cấp — mỗi seri một dòng',
      loadSuggestions: () async {
        final res = await _api.getPosSerialsAvailable(l.productId);
        final items = (res['data'] as Map?)?['items'];
        return items is List ? items.map((e) => e.toString()).toList() : <String>[];
      },
    );
    if (r != null && mounted) setState(() => l.serials = r);
  }

  Widget _serialButton(_ReturnLine l) {
    final qty = (PosQtyRules.parse(l.qtyCtrl.text) ?? 0).round();
    final ok = l.serials.length == qty && qty > 0;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: OutlinedButton.icon(
        onPressed: () => _editSerials(l),
        icon: Icon(Icons.qr_code_scanner_rounded, size: 14, color: ok ? SboxColors.okSwatch : Colors.orange),
        label: Text(
          tr('Seri ${l.serials.length}/$qty${ok ? '' : ' *'}'),
          style: TextStyle(fontSize: 12, color: ok ? null : Colors.orange.shade800),
        ),
        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
      ),
    );
  }

  Widget _unitCell(_ReturnLine l) {
    if (_readOnly || l.unitViews.length <= 1) {
      return Text(trLabel(l.unitName), style: const TextStyle(fontSize: 13));
    }
    return DropdownButtonHideUnderline(
      child: DropdownButton<String?>(
        value: l.variantId,
        isDense: true,
        isExpanded: true,
        items: l.unitViews
            .map((v) => DropdownMenuItem<String?>(
                  value: v.variantId,
                  child: Text(tr(v.label), style: const TextStyle(fontSize: 12)),
                ))
            .toList(),
        onChanged: (v) {
          setState(() {
            l.variantId = v;
            final view = l.unitViews.where((x) => x.variantId == v).firstOrNull;
            if (view != null && view.costPrice > 0) {
              l.returnPriceCtrl.text = view.costPrice.toStringAsFixed(0);
            }
            l.priceAuto = true;
            _applyHint(l);
          });
        },
      ),
    );
  }

  Widget _buildLinesTable() {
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
              children: [
                headerCell('STT', 1),
                headerCell('Mã hàng', 2),
                headerCell('Tên hàng', 4),
                headerCell('ĐVT', 2),
                headerCell('Số lượng', 2),
                headerCell('Giá nhập', 2),
                headerCell('Giá trả lại', 2),
                headerCell('Giảm giá', 2),
                headerCell('Thành tiền', 2),
                if (!_readOnly) const SizedBox(width: 40),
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
                    dataCell(Text(tr('${i + 1}'), style: const TextStyle(fontSize: 13)), 1),
                    dataCell(
                        Text(tr(l.productCode),
                            style: const TextStyle(fontSize: 13, color: _blue)),
                        2),
                    dataCell(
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
                          if (l.requiresSerial) _serialButton(l),
                        ],
                      ),
                      4,
                    ),
                    dataCell(_unitCell(l), 2),
                    dataCell(_qtyCell(l), 2),
                    dataCell(
                        Text(tr('${_moneyFmt.format(l.importCost)} đ'),
                            style: const TextStyle(fontSize: 13)),
                        2),
                    dataCell(
                      _readOnly
                          ? Text(tr('${_moneyFmt.format(double.tryParse(l.returnPriceCtrl.text) ?? 0)} đ'),
                              style: const TextStyle(fontSize: 13))
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                TextField(
                                  controller: l.returnPriceCtrl,
                                  focusNode: l.priceFocus,
                                  keyboardType: TextInputType.number,
                                  // Enter ở ô giá → về ô tìm hàng để thêm dòng tiếp.
                                  onSubmitted: (_) => _searchFocus.requestFocus(),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                  ),
                                  onChanged: (_) => setState(() => l.priceAuto = false),
                                ),
                                PosPriceDeviationBadge(
                                  hint: _hintFor(l),
                                  typedNetPrice: l.returnPrice,
                                  compact: true,
                                ),
                              ],
                            ),
                      2,
                    ),
                    dataCell(
                      _readOnly
                          ? Text(tr(l.discountCtrl.text), style: const TextStyle(fontSize: 13))
                          : TextField(
                              controller: l.discountCtrl,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                              onChanged: (_) => setState(() {}),
                            ),
                      2,
                    ),
                    dataCell(
                        Text(tr('${_moneyFmt.format(l.lineTotal)} đ'),
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                        2),
                    if (!_readOnly)
                      SizedBox(
                        width: 40,
                        child: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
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

  Widget _totalRow(String label, String value, {bool bold = false, Color? color}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(tr(label), style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
          Text(tr(value),
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                  color: color,
                  fontSize: bold ? 15 : 13)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    if (!perm.canEdit('PosPurchaseReturns') && !perm.canEdit('PosProducts')) {
      return Scaffold(body: Center(child: Text(tr('Không có quyền trả hàng nhập'))));
    }

    return PosDraftUnsavedScope(
      isDirty: () => _isDirty,
      onDiscard: () async {
        await _draftSaver?.discard();
      },
      message: 'Phiếu trả hàng có thay đổi chưa lưu. Thoát sẽ mất các dòng hàng vừa nhập.',
      child: Shortcuts(
      shortcuts: const {SingleActivator(LogicalKeyboardKey.f3): _ReturnSearchIntent()},
      child: Actions(
        actions: {
          _ReturnSearchIntent: CallbackAction<_ReturnSearchIntent>(onInvoke: (_) => null),
        },
        child: Scaffold(
          backgroundColor: HrmPageChrome.background,
          appBar: AppBar(
            backgroundColor: SboxColors.appBarBg(Colors.white),
            foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
            elevation: 0,
            title: Row(
              children: [
                const Icon(Icons.assignment_return_outlined, color: _blue, size: 22),
                const SizedBox(width: 8),
                Text(tr(_returnId == null ? 'Trả hàng nhập' : 'Trả hàng · $_returnNo')),
              ],
            ),
          ),
          body: _loading
              ? const LoadingWidget()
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
                                if (!_readOnly && _sourceReceiptId == null)
                                  Expanded(
                                    child: Row(
                                      children: [
                                        Expanded(
                                          flex: 2,
                                          child: TextField(
                                            controller: _receiptSearchCtrl,
                                            decoration: InputDecoration(
                                              hintText: tr('Tải từ phiếu nhập (mã PN)…'),
                                              isDense: true,
                                              border: OutlineInputBorder(),
                                              filled: true,
                                              fillColor: Colors.white,
                                            ),
                                            onSubmitted: (_) => _loadFromReceiptSearch(),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        OutlinedButton(
                                          onPressed: _loadFromReceiptSearch,
                                          child: Text(tr('Tải PN')),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          flex: 3,
                                          child: PosPurchaseProductSearchBar(
                                            api: _api,
                                            readOnly: _readOnly,
                                            hintText: tr('Tìm hàng hóa (F3)'),
                                            focusNode: _searchFocus,
                                            onPick: _onPickProduct,
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else if (!_readOnly)
                                  Expanded(
                                    child: PosPurchaseProductSearchBar(
                                      api: _api,
                                      readOnly: _readOnly,
                                      hintText: tr('Tìm hàng hóa (F3)'),
                                      focusNode: _searchFocus,
                                      onPick: _onPickProduct,
                                    ),
                                  )
                                else
                                  Expanded(
                                    child: Text(tr('Chi tiết phiếu trả hàng nhập'),
                                        style: TextStyle(
                                            fontSize: 16, fontWeight: FontWeight.w600)),
                                  ),
                                if (!_readOnly) _importButton(),
                                _entryMenu(),
                                IconButton(
                                  tooltip: tr('Quét mã vạch'),
                                  icon: const Icon(Icons.qr_code_scanner_outlined),
                                  onPressed: _readOnly ? null : _scanBarcode,
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: _lines.isEmpty
                                ? Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.assignment_return_outlined,
                                            size: 48, color: SboxColors.slate400),
                                        const SizedBox(height: 12),
                                        Text(tr('Chưa có hàng trong phiếu trả'),
                                            style: TextStyle(color: SboxColors.slate600)),
                                        const SizedBox(height: 8),
                                        Text(tr('Tìm hàng hoặc tải từ phiếu nhập (F3)'),
                                            style: TextStyle(
                                                fontSize: 12, color: SboxColors.slate500)),
                                      ],
                                    ),
                                  )
                                : ColoredBox(
                                    color: Colors.white,
                                    child: _buildLinesTable(),
                                  ),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      width: 320,
                      color: Colors.white,
                      padding: const EdgeInsets.all(16),
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_sourceReceiptNo != null)
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(tr('Phiếu nhập gốc'),
                                    style: TextStyle(fontSize: 12)),
                                subtitle: Text(tr(_sourceReceiptNo!),
                                    style: const TextStyle(
                                        color: _blue, fontWeight: FontWeight.w600)),
                              ),
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(tr('Ngày trả'), style: TextStyle(fontSize: 12)),
                              subtitle:
                                  Text(tr(DateFormat('dd/MM/yyyy HH:mm').format(_returnDate))),
                              trailing: _readOnly
                                  ? null
                                  : IconButton(
                                      icon: const Icon(Icons.calendar_today, size: 18),
                                      onPressed: () async {
                                        final d = await showDatePicker(
                                          context: context,
                                          initialDate: _returnDate,
                                          firstDate: DateTime(2020),
                                          lastDate: DateTime(2100),
                                        );
                                        if (d != null) {
                                          setState(() => _returnDate = DateTime(
                                              d.year, d.month, d.day,
                                              _returnDate.hour, _returnDate.minute));
                                        }
                                      },
                                    ),
                            ),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: DropdownButtonFormField<String>(
                                    value: _supplierId,
                                    decoration:
                                        PosTheme.inputDecoration(label: 'Tìm nhà cung cấp'),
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
                                    icon: const Icon(Icons.add, color: _blue),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _returnNoCtrl,
                              readOnly: true,
                              decoration: PosTheme.inputDecoration(
                                label: 'Mã trả hàng nhập',
                                hint: 'Mã phiếu tự động',
                              ),
                            ),
                            const SizedBox(height: 12),
                            InputDecorator(
                              decoration: PosTheme.inputDecoration(label: 'Trạng thái'),
                              child: purchaseStatusChip(_status, completedLabel: 'Đã trả hàng'),
                            ),
                            const Divider(height: 24),
                            _totalRow('Tổng tiền hàng (${_lines.length})',
                                '${_moneyFmt.format(_linesTotal)} đ'),
                            const SizedBox(height: 4),
                            _totalRow(
                                _hasUnknownVat
                                    ? 'VAT đầu vào (hàng thêm tay tính khi lưu)'
                                    : 'VAT đầu vào trả lại',
                                '${_moneyFmt.format(_linesVat)} đ'),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _discountCtrl,
                              readOnly: _readOnly,
                              keyboardType: TextInputType.number,
                              decoration: PosTheme.inputDecoration(label: 'Giảm giá'),
                              onChanged: (_) => setState(() {}),
                            ),
                            const SizedBox(height: 8),
                            _totalRow('NCC cần trả', '${_moneyFmt.format(_supplierOwed)} đ',
                                bold: true),
                            const SizedBox(height: 8),
                            TextField(
                              controller: _refundReceivedCtrl,
                              readOnly: _readOnly,
                              keyboardType: TextInputType.number,
                              decoration: PosTheme.inputDecoration(
                                  label: 'Tiền NCC trả (F8)'),
                              onChanged: (_) => setState(() {}),
                            ),
                            const SizedBox(height: 8),
                            DropdownButtonFormField<String>(
                              value: _paymentMethod,
                              decoration: PosTheme.inputDecoration(label: 'Phương thức'),
                              items: [
                                DropdownMenuItem(value: 'Tiền mặt', child: Text(tr('Tiền mặt'))),
                                DropdownMenuItem(
                                    value: 'Chuyển khoản', child: Text(tr('Chuyển khoản'))),
                              ],
                              onChanged:
                                  _readOnly ? null : (v) => setState(() => _paymentMethod = v!),
                            ),
                            const SizedBox(height: 8),
                            _totalRow(
                              'Tính vào công nợ',
                              '${_moneyFmt.format(_debtBalance)} đ',
                              bold: true,
                              color: _debtBalance > 0 ? _blue : null,
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _noteCtrl,
                              readOnly: _readOnly,
                              maxLines: 3,
                              decoration: PosTheme.inputDecoration(label: 'Ghi chú'),
                            ),
                            if (_returnId != null) ...[
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: _saving ? null : _printReturn,
                                icon: const Icon(Icons.print_outlined, size: 18),
                                label: Text(tr('In phiếu')),
                              ),
                            ],
                            if (!_readOnly) ...[
                              const SizedBox(height: 16),
                              OutlinedButton(
                                onPressed: _saving ? null : () => _save(complete: false),
                                child: Text(tr(_saving ? '…' : 'Lưu tạm')),
                              ),
                              const SizedBox(height: 8),
                              FilledButton(
                                onPressed: _saving ? null : () => _save(complete: true),
                                style: FilledButton.styleFrom(backgroundColor: _blue),
                                child: Text(tr(_saving ? '…' : 'Hoàn thành')),
                              ),
                              if (_returnId != null) ...[
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: _saving ? null : _deleteDraft,
                                  icon: const Icon(Icons.delete_outline, size: 18),
                                  label: Text(tr('Xóa phiếu')),
                                ),
                              ],
                            ] else if (_status == 'Completed' && _returnId != null) ...[
                              const SizedBox(height: 16),
                              OutlinedButton.icon(
                                onPressed: _saving ? null : _voidCompleted,
                                icon: const Icon(Icons.cancel_outlined, size: 18),
                                label: Text(tr('Hủy phiếu')),
                              ),
                            ] else if (_status == 'Cancelled' && _returnId != null) ...[
                              const SizedBox(height: 16),
                              OutlinedButton.icon(
                                onPressed: _saving ? null : _deleteDraft,
                                icon: const Icon(Icons.delete_outline, size: 18),
                                label: Text(tr('Xóa phiếu')),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    ),
    );
  }
}

class _ReturnSearchIntent extends Intent {
  const _ReturnSearchIntent();
}
