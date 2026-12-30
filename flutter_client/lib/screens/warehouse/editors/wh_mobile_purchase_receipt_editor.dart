import '../../../widgets/pos/pos_unit_qty_convert.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../models/pos_product.dart';
import '../../../models/pos_purchase.dart';
import '../../../providers/auth_provider.dart';
import '../../../services/api_service.dart';
import '../../../utils/number_formatter.dart';
import '../../../utils/pos_mutation_result.dart';
import '../../../utils/pos_purchase_product_lookup.dart';
import '../../../utils/pos_sell_stock_patch.dart';
import '../../../widgets/loading_widget.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/pos/pos_purchase_product_search_bar.dart';
import '../../../widgets/pos/pos_purchase_entry_tools.dart';
import '../../../widgets/pos/pos_supplier_form_dialog.dart';
import '../../../widgets/pos/pos_vnd_thousands_formatter.dart';
import '../../../widgets/pos_barcode_scanner.dart';
import '../../../widgets/pos/pos_serial_list_dialog.dart';
import '../../../widgets/warehouse/wh_mobile_components.dart';
import '../../../widgets/warehouse/wh_mobile_theme.dart';
import '../../../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../../../theme/sbox_tokens.dart';

class WhMobilePurchaseReceiptEditor extends StatefulWidget {
  const WhMobilePurchaseReceiptEditor({super.key, this.docId});

  final String? docId;

  @override
  State<WhMobilePurchaseReceiptEditor> createState() =>
      _WhMobilePurchaseReceiptEditorState();
}

class _Line {
  _Line({
    required this.productId,
    required this.name,
    this.code,
    this.unit,
    this.variantId,
    double qty = 1,
    double cost = 0,
    this.requiresSerial = false,
    List<String>? serials,
    this.trackExpiry = false,
    this.lotNo = '',
    this.manufactureDate,
    this.expiryDate,
    this.discount = 0,
    this.vatRate = 0,
    this.vatIncluded = false,
    this.vatExempt = false,
    this.lineNote,
  })  : qty = qty,
        cost = cost,
        serials = serials ?? <String>[];

  /// Giảm giá dòng / VAT / ghi chú dòng: màn này không sửa nhưng phải giữ nguyên khi lưu lại phiếu tạo trên máy tính
  /// (trước đây gửi giảm giá 0, không VAT → hoàn thành phiếu trên điện thoại là mất hết).
  final double discount;
  // Không final: giá nhập gần nhất mang theo thuế suất / cờ «giá gồm VAT» của lần nhập trước.
  double vatRate;
  bool vatIncluded;
  final bool vatExempt;
  final String? lineNote;

  /// Giá đang là giá tự gợi ý (giá vốn / giá nhập gần nhất): đổi NCC thì cập nhật; sửa giá là thôi.
  bool priceAuto = true;

  /// Số đơn vị cơ bản / 1 [unit] (null = chưa biết — dòng nạp từ phiếu đã lưu).
  double? rate;

  Map<String, dynamic> toDraftJson() => {
        'productId': productId,
        'productCode': code,
        'productName': name,
        'baseUnitName': unit,
        'unitName': unit,
        'variantId': variantId,
        'conversionRate': rate,
        'qty': qty,
        'price': cost,
        'discount': discount,
        'vatRate': vatRate,
        'vatIncluded': vatIncluded,
        'vatExempt': vatExempt,
        'note': lineNote,
        'lotNo': lotNo,
        'mfgDate': posDraftDate(manufactureDate),
        'expiryDate': posDraftDate(expiryDate),
        'serials': serials,
        'requiresSerial': requiresSerial,
        'trackExpiry': trackExpiry,
        'priceAuto': priceAuto,
      };

  /// Giá chưa VAT (dòng «giá đã gồm VAT» thì [cost] là giá gồm VAT như màn máy tính).
  double get netUnitCost =>
      vatIncluded && !vatExempt && vatRate > 0 ? cost / (1 + vatRate / 100) : cost;

  double get subtotal => (qty * netUnitCost - discount).clamp(0, double.infinity).toDouble();

  double get vatAmount => vatExempt || vatRate <= 0 ? 0 : subtotal * vatRate / 100;

  final bool requiresSerial;
  List<String> serials;

  /// Hàng theo dõi lô / HSD: server bắt buộc HSD khi hoàn thành phiếu (trước đây màn này không có ô nhập
  /// → phiếu không hoàn thành được, hàng có HSD không nhập kho được trên máy tính bảng / điện thoại).
  final bool trackExpiry;
  String lotNo;
  DateTime? manufactureDate;
  DateTime? expiryDate;

  final String productId;
  final String? variantId;
  final String name;
  final String? code;
  final String? unit;
  double qty;
  double cost;

  Map<String, dynamic> toJson() => {
        'productId': productId,
        if (variantId != null) 'variantId': variantId,
        'qty': qty,
        'costPrice': cost,
        // Sửa SL nhỏ lại: giảm giá dòng không được vượt thành tiền (server từ chối).
        'discountAmount': discount <= 0 ? 0 : (discount > qty * cost ? qty * cost : discount),
        'vatRate': vatExempt ? 0 : vatRate,
        'vatIncluded': vatIncluded && !vatExempt && vatRate > 0,
        'vatExempt': vatExempt,
        if (lineNote != null && lineNote!.trim().isNotEmpty) 'lineNote': lineNote!.trim(),
        'unitName': unit ?? 'Cái',
        if (requiresSerial && serials.isNotEmpty) 'serialNumbers': serials,
        if (lotNo.trim().isNotEmpty) 'lotNo': lotNo.trim(),
        if (manufactureDate != null)
          'manufactureDate':
              DateTime.utc(manufactureDate!.year, manufactureDate!.month, manufactureDate!.day).toIso8601String(),
        if (expiryDate != null)
          'expiryDate': DateTime.utc(expiryDate!.year, expiryDate!.month, expiryDate!.day).toIso8601String(),
      };
}

class _WhMobilePurchaseReceiptEditorState extends State<WhMobilePurchaseReceiptEditor> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _paidCtrl = TextEditingController(text: '0');
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');

  bool _loading = true;
  bool _saving = false;
  String? _receiptId;
  String _receiptNo = '';
  String _status = 'Draft';
  String? _supplierId;
  String _paymentMethod = 'Tiền mặt';
  List<PosSupplierFull> _suppliers = [];
  final List<_Line> _lines = [];
  DateTime _importDate = DateTime.now();

  // Trường phiếu màn này không sửa nhưng giữ nguyên khi lưu lại (phiếu tạo / sửa trên máy tính).
  bool _discountIsPercent = false;
  double _discountInput = 0;
  double _discountFixed = 0;
  String? _inputInvoiceNo;
  String? _inputInvoiceSerial;
  DateTime? _inputInvoiceDate;
  String? _purchaseOrderNo;
  String? _importedBy;

  static const _paymentMethods = ['Tiền mặt', 'Chuyển khoản', 'Thẻ'];

  bool get _readOnly => _status != 'Draft';

  /// Giá nhập gần nhất theo NCC đang chọn.
  final _priceBook = PosLastPurchasePriceBook();
  /// Tự lưu nháp trên máy cho phiếu mới chưa lưu.
  PosDocDraftAutosaver? _draftSaver;
  bool _importing = false;

  /// Dữ liệu lúc nạp / vừa lưu — khác thì hỏi trước khi thoát.
  String? _cleanSig;
  bool get _isDirty => !_loading && !_readOnly && _cleanSig != null && _sig() != _cleanSig;
  String _sig() => [
        _supplierId, _paymentMethod, _noteCtrl.text.trim(), _paidCtrl.text,
        for (final l in _lines)
          '${l.productId}/${l.variantId}/${l.unit}/${l.qty}/${l.cost}/${l.serials.length}/${l.lotNo}/${l.manufactureDate}/${l.expiryDate}',
      ].join('|');

  @override
  void initState() {
    super.initState();
    _receiptId = widget.docId;
    _bootstrap();
  }

  @override
  void dispose() {
    // Ghi nháp lần cuối (đọc dữ liệu đồng bộ trước khi hủy các ô nhập).
    _draftSaver?.flush();
    _draftSaver?.dispose();
    _noteCtrl.dispose();
    _paidCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await _loadSuppliers();
    if (_receiptId != null && _receiptId!.isNotEmpty) {
      await _loadReceipt(_receiptId!);
    }
    _cleanSig = _sig();
    if (mounted) setState(() => _loading = false);
    if (!mounted) return;
    if (_receiptId == null || _receiptId!.isEmpty) {
      await _offerDraftRestore();
    } else if (!_readOnly) {
      await _refreshLastPrices(applyAuto: false);
    }
  }

  // ── Nháp trên máy ──

  Future<void> _offerDraftRestore() async {
    final u = Provider.of<AuthProvider>(context, listen: false).currentUser;
    final key = PosDocDraftStore.key(kPosDocKindPurchaseReceipt, storeId: u?.storeId, userId: u?.id);
    final draft = await PosDocDraftStore.load(key);
    if (!mounted) return;
    if (draft != null && (draft.lineCount > 0 || draft.data['supplierId'] != null)) {
      final restore = await posAskRestoreDocDraft(context, draft);
      if (!mounted) return;
      if (restore) {
        _restoreDraft(draft);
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
      'paid': _paidCtrl.text.trim(),
      'paymentMethod': _paymentMethod,
      'lines': [for (final l in _lines) l.toDraftJson()],
    };
  }

  void _restoreDraft(PosDocDraft d) {
    final m = d.data;
    String? s(dynamic v) {
      final t = v?.toString().trim();
      return t == null || t.isEmpty ? null : t;
    }

    final fresh = <_Line>[];
    for (final j in d.lines) {
      final pid = s(j['productId']);
      if (pid == null) continue;
      final line = _Line(
        productId: pid,
        name: j['productName']?.toString() ?? '',
        code: s(j['productCode']),
        unit: s(j['unitName']) ?? s(j['baseUnitName']),
        variantId: s(j['variantId']),
        qty: posDraftNum(j['qty'], 1),
        cost: posDraftNum(j['price']),
        discount: posDraftNum(j['discount']),
        vatRate: posDraftNum(j['vatRate']),
        vatIncluded: j['vatIncluded'] == true,
        vatExempt: j['vatExempt'] == true,
        lineNote: s(j['note']),
        requiresSerial: j['requiresSerial'] == true,
        serials: [for (final x in (j['serials'] as List? ?? const [])) x.toString()],
        trackExpiry: j['trackExpiry'] == true,
        lotNo: j['lotNo']?.toString() ?? '',
        manufactureDate: posDraftParseDate(j['mfgDate']),
        expiryDate: posDraftParseDate(j['expiryDate']),
      );
      line.priceAuto = j['priceAuto'] == true;
      line.rate = j['conversionRate'] == null ? null : posDraftNum(j['conversionRate'], 1);
      fresh.add(line);
    }
    final sid = m['supplierId']?.toString();
    final pm = m['paymentMethod']?.toString();
    setState(() {
      _supplierId = _suppliers.any((x) => x.id == sid) ? sid : null;
      _noteCtrl.text = m['note']?.toString() ?? '';
      _paidCtrl.text = m['paid']?.toString() ?? '0';
      if (pm != null && _paymentMethods.contains(pm)) _paymentMethod = pm;
      _lines.addAll(fresh);
    });
    _refreshLastPrices(applyAuto: false);
  }

  // ── Giá nhập gần nhất ──

  PosPurchasePriceHint? _hintFor(_Line l) {
    final h = _priceBook.hint(l.productId,
        variantId: l.variantId, unitName: l.unit ?? '', conversionRate: l.rate ?? 1);
    // Chưa biết tỷ lệ quy đổi của ĐVT thì chỉ tin giá cùng ĐVT.
    if (h != null && !h.exactUnit && l.rate == null) return null;
    return h;
  }

  bool _applyHint(_Line l) {
    final h = _hintFor(l);
    if (h == null) return false;
    l.cost = h.price;
    if (!l.vatExempt) {
      l.vatRate = h.vatRate;
      l.vatIncluded = h.includesVat;
    }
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

  Future<void> _fillLastPrice(_Line line) async {
    _priceBook.setSupplier(_supplierId);
    await _priceBook.ensure(_api, [line.productId]);
    if (!mounted || !_lines.contains(line) || !line.priceAuto) return;
    setState(() => _applyHint(line));
  }

  void _onSupplierChanged(String? v) {
    setState(() => _supplierId = v);
    if (_priceBook.setSupplier(v)) _refreshLastPrices();
  }

  // ── Nhập Excel / dán, phiếu gần nhất ──

  Future<void> _importFromExcel() async {
    if (_readOnly || _importing) return;
    final picked = await posPickPurchaseDocLines(context, isReturn: false, supplierId: _supplierId);
    if (picked.isEmpty || !mounted) return;
    setState(() => _importing = true);
    try {
      _priceBook.setSupplier(_supplierId);
      await _priceBook.ensure(_api, picked.map((r) => r.productId!));
      if (!mounted) return;
      var added = 0;
      var merged = 0;
      final fresh = <_Line>[];
      for (final r in picked) {
        final unit = r.unitName.trim().isNotEmpty ? r.unitName : r.baseUnitName;
        final rate = r.conversionRate > 0 ? r.conversionRate : 1.0;
        final qty = r.qty > 0 ? r.qty : 1.0;
        bool same(_Line l) =>
            l.productId == r.productId &&
            (l.variantId ?? '') == (r.variantId ?? '') &&
            (l.unit ?? '') == unit;
        final existing = _lines.where(same).firstOrNull ?? fresh.where(same).firstOrNull;
        if (existing != null) {
          // Cùng hàng + biến thể + ĐVT: cộng số lượng, giữ giá đang có.
          existing.qty += qty;
          if (r.serials.isNotEmpty) {
            existing.serials = [
              ...existing.serials,
              ...r.serials.where((x) => !existing.serials.contains(x)),
            ];
          }
          merged++;
          continue;
        }
        final hint = _priceBook.hint(r.productId!,
            variantId: r.variantId, unitName: unit, conversionRate: rate);
        final price = posImportedReceiptPrice(r, hint);
        final line = _Line(
          productId: r.productId!,
          name: r.displayName.isEmpty ? r.code : r.displayName,
          code: r.productCode ?? r.code,
          unit: unit,
          variantId: r.variantId,
          qty: qty,
          cost: price.price,
          discount: r.discount ?? 0,
          vatRate: price.vatRate ?? 0,
          vatIncluded: price.includesVat,
          lineNote: r.note,
          requiresSerial: r.hasSerial,
          serials: List<String>.from(r.serials),
          trackExpiry: r.tracksExpiry,
          lotNo: r.lotNo ?? '',
          manufactureDate: r.mfgDate,
          expiryDate: r.expiryDate,
        );
        line.rate = rate;
        line.priceAuto = !price.fromFile;
        fresh.add(line);
        added++;
      }
      setState(() => _lines.addAll(fresh));
      posNotifyImportedLines(added: added, merged: merged);
    } finally {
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
    try {
      final res = await _api.getPosPurchaseReceipt(last.id);
      if (!mounted) return;
      if (res['isSuccess'] != true || res['data'] is! Map) {
        NotificationOverlayManager().showError(
            title: 'Không tải được phiếu nhập gần nhất', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        return;
      }
      final r = PosPurchaseReceipt.fromJson(Map<String, dynamic>.from(res['data'] as Map));
      setState(() {
        if (replace) _lines.clear();
        for (final ln in r.lines) {
          final existing = _lines.where((l) =>
              l.productId == ln.productId &&
              (l.variantId ?? '') == (ln.variantId ?? '') &&
              (l.unit ?? '') == (ln.unitName ?? '')).firstOrNull;
          if (existing != null) {
            existing.qty += ln.qty;
            continue;
          }
          _lines.add(_Line(
            productId: ln.productId,
            variantId: ln.variantId,
            name: ln.productName,
            code: ln.productCode,
            unit: ln.unitName,
            qty: ln.qty,
            cost: ln.vatIncluded && !ln.vatExempt && ln.vatRate > 0
                ? ln.costPrice * (1 + ln.vatRate / 100)
                : ln.costPrice,
            vatRate: ln.vatRate,
            vatIncluded: ln.vatIncluded,
            vatExempt: ln.vatExempt,
            requiresSerial: ln.requiresSerial,
            trackExpiry: ln.trackExpiry,
          )..priceAuto = false);
        }
      });
      NotificationOverlayManager().showSuccess(
        title: tr('Đã lấy lại phiếu'),
        message: tr('${r.receiptNo}: ${r.lines.length} dòng — kiểm tra lại số lượng, giá trước khi lưu'),
      );
      await _refreshLastPrices(applyAuto: false);
    } finally {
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

  Future<void> _loadSuppliers() async {
    final sup = await _api.getPosPurchaseSuppliers(pageSize: 200);
    if (!mounted || sup['isSuccess'] != true || sup['data'] is! Map) return;
    setState(() {
      _suppliers = ((sup['data'] as Map)['items'] as List? ?? [])
          .map((e) => PosSupplierFull.fromJson(
                Map<String, dynamic>.from(e as Map),
              ))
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
    _receiptNo = r.receiptNo;
    _status = r.status;
    _supplierId = r.supplierId;
    _noteCtrl.text = r.note ?? '';
    _paidCtrl.text = r.paidAmount > 0 ? PosVndThousandsFormatter.format(r.paidAmount) : '0';
    _importDate = r.importDate ?? DateTime.now();
    _discountIsPercent = r.discountIsPercent;
    _discountInput = r.discountInput;
    _discountFixed = r.discountAmount;
    _inputInvoiceNo = r.inputInvoiceNo;
    _inputInvoiceSerial = r.inputInvoiceSerial;
    _inputInvoiceDate = r.inputInvoiceDate;
    _purchaseOrderNo = r.purchaseOrderNo;
    _importedBy = r.importedBy;
    _lines
      ..clear()
      ..addAll(r.lines.map((l) => _Line(
            productId: l.productId,
            variantId: l.variantId,
            name: l.productName,
            code: l.productCode,
            unit: l.unitName,
            qty: l.qty,
            // Server lưu giá chưa VAT; dòng «giá gồm VAT» hiển thị / gửi lại giá gồm VAT như màn máy tính.
            cost: l.vatIncluded && !l.vatExempt && l.vatRate > 0
                ? l.costPrice * (1 + l.vatRate / 100)
                : l.costPrice,
            discount: l.discountAmount,
            vatRate: l.vatRate,
            vatIncluded: l.vatIncluded,
            vatExempt: l.vatExempt,
            lineNote: l.lineNote,
            requiresSerial: l.requiresSerial,
            serials: List<String>.from(l.serialNumbers),
            trackExpiry: l.trackExpiry,
            lotNo: l.lotNo ?? '',
            manufactureDate: l.manufactureDate?.toLocal(),
            expiryDate: l.expiryDate?.toLocal(),
          )..priceAuto = false));
  }

  Future<void> _pickProduct(PosPurchaseLookupPick pick) async {
    if (_readOnly) return;
    final addQty = (pick.qty == null || pick.qty! <= 0) ? 1.0 : pick.qty!;
    final unit = pick.unitLabel ?? pick.product.baseUnitName;
    // Cộng dồn khi quét lại cùng hàng, cùng đơn vị (lốc ≠ hộp). Hàng theo lô: quét lại cũng cộng vào dòng
    // đang nhập lô (thường cùng lô); khác lô thì người dùng xóa / thêm dòng.
    final existing = _lines.indexWhere((l) =>
        l.productId == pick.product.id &&
        (l.variantId ?? '') == (pick.variantId ?? '') &&
        (l.unit ?? '') == unit);
    if (existing >= 0) {
      setState(() => _lines[existing].qty += addQty);
      return;
    }
    // Chọn ĐVT lớn (Thùng = 24 Lon): giá nhập gợi ý = giá vốn đơn vị gốc × tỷ lệ, như màn máy tính
    // (trước đây để giá 1 lon cho 1 thùng → phiếu nhập rẻ đi 24 lần, giá vốn tụt).
    var cost = pick.product.costPrice;
    var lineRate = 1.0;
    if (pick.variantId == null) {
      final rate = await _unitRateFor(pick, unit);
      if (!mounted) return;
      if (rate > 0 && rate != 1) cost = cost * rate;
      if (rate > 0) lineRate = rate;
    }
    final line = _Line(
      productId: pick.product.id,
      variantId: pick.variantId,
      name: pick.product.name,
      code: pick.product.productCode,
      unit: unit,
      qty: addQty,
      cost: cost,
      requiresSerial: pick.product.requiresSerial,
      trackExpiry: pick.product.trackExpiry,
    )..rate = lineRate;
    setState(() => _lines.add(line));
    // Giá mặc định = giá nhập gần nhất của NCC (thiếu thì NCC bất kỳ, rồi giá vốn như cũ).
    _fillLastPrice(line);
  }

  /// Tỷ lệ quy đổi của ĐVT đã chọn (bảng đơn vị của hàng); ĐVT gốc / không tìm thấy → 1.
  Future<double> _unitRateFor(PosPurchaseLookupPick pick, String unit) async {
    final name = unit.trim().toLowerCase();
    if (pick.unitId == null && (name.isEmpty || name == pick.product.baseUnitName.trim().toLowerCase())) {
      return 1;
    }
    bool match(PosProductUnit u) =>
        !u.isBaseUnit &&
        u.conversionRate > 0 &&
        ((pick.unitId != null && u.id == pick.unitId) || u.unitName.trim().toLowerCase() == name);
    for (final u in pick.product.units ?? const <PosProductUnit>[]) {
      if (match(u)) return u.conversionRate;
    }
    final units = await loadPosConversionUnits(_api, pick.product.id);
    for (final u in units) {
      if (match(u)) return u.conversionRate;
    }
    return 1;
  }

  Future<void> _editSerials(_Line l, {bool suggest = false}) async {
    final r = await showPosSerialListDialog(
      context,
      productName: l.name,
      qty: l.qty.round(),
      initial: l.serials,
      readOnly: _readOnly,
      scanOne: () => scanBarcodeWithCamera(context),
      loadSuggestions: suggest
          ? () async {
              final res = await _api.getPosSerialsAvailable(l.productId);
              final items = (res['data'] as Map?)?['items'];
              return items is List ? items.map((e) => e.toString()).toList() : <String>[];
            }
          : null,
    );
    if (r != null && mounted) setState(() => l.serials = r);
  }

  Future<void> _pickDate(_Line l, {required bool expiry}) async {
    final now = DateTime.now();
    final initial = (expiry ? l.expiryDate : l.manufactureDate) ??
        (expiry ? now.add(const Duration(days: 180)) : now);
    final d = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 10),
      helpText: tr(expiry ? 'Hạn sử dụng' : 'Ngày sản xuất'),
    );
    if (d == null || !mounted) return;
    setState(() => expiry ? l.expiryDate = d : l.manufactureDate = d);
  }

  /// Lô / NSX / HSD cho hàng theo dõi hạn dùng (HSD bắt buộc, NSX + mã lô tùy chọn).
  Widget _lotFields(_Line l) {
    final fmt = DateFormat('dd/MM/yyyy');
    final missing = l.expiryDate == null;
    final expired = l.expiryDate != null && l.expiryDate!.isBefore(DateTime.now());
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextFormField(
          initialValue: l.lotNo,
          readOnly: _readOnly,
          decoration: WhMobileTheme.fieldDecoration(label: 'Mã lô (tùy chọn)'),
          onChanged: (v) => l.lotNo = v,
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _readOnly ? null : () => _pickDate(l, expiry: false),
              icon: const Icon(Icons.calendar_today, size: 16),
              label: Text(tr(l.manufactureDate == null ? 'NSX' : 'NSX ${fmt.format(l.manufactureDate!)}')),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _readOnly ? null : () => _pickDate(l, expiry: true),
              icon: Icon(Icons.event, size: 16, color: missing || expired ? Colors.orange.shade800 : SboxColors.okSwatch),
              label: Text(
                tr(missing ? 'HSD *' : 'HSD ${fmt.format(l.expiryDate!)}${expired ? ' (đã hết hạn)' : ''}'),
                style: TextStyle(color: missing || expired ? Colors.orange.shade800 : null),
              ),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _serialButton(_Line l, {bool suggest = false}) {
    final ok = l.serials.length == l.qty.round() && l.qty > 0;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: OutlinedButton.icon(
        onPressed: () => _editSerials(l, suggest: suggest),
        icon: Icon(Icons.qr_code_scanner_rounded, size: 18, color: ok ? SboxColors.okSwatch : Colors.orange),
        label: Text(tr('Seri ${l.serials.length}/${l.qty.round()}${ok ? '' : ' *'}')),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
      ),
    );
  }


  double get _linesTotal => _lines.fold(0.0, (s, l) => s + l.subtotal);
  double get _linesVat => _lines.fold(0.0, (s, l) => s + l.vatAmount);

  /// Giảm giá phiếu giữ theo cách nhập trên máy tính: % thì tính lại theo tiền hàng, số tiền thì giữ nguyên.
  double get _receiptDiscount {
    final d = _discountIsPercent ? _linesTotal * _discountInput / 100 : _discountFixed;
    final max = _linesTotal + _linesVat;
    return d <= 0 ? 0 : (d > max ? max : d);
  }

  double get _grandTotal => (_linesTotal + _linesVat - _receiptDiscount).clamp(0, double.infinity).toDouble();
  double get _paid => PosVndThousandsFormatter.parse(_paidCtrl.text);

  Map<String, dynamic> _body({required bool complete}) => {
        'supplierId': _supplierId,
        'note': _noteCtrl.text.trim(),
        if (_inputInvoiceNo != null) 'inputInvoiceNo': _inputInvoiceNo,
        if (_inputInvoiceSerial != null) 'inputInvoiceSerial': _inputInvoiceSerial,
        if (_inputInvoiceDate != null) 'inputInvoiceDate': DateFormat('yyyy-MM-dd').format(_inputInvoiceDate!),
        if (_purchaseOrderNo != null) 'purchaseOrderNo': _purchaseOrderNo,
        if (_importedBy != null) 'importedBy': _importedBy,
        'discountAmount': _receiptDiscount,
        'discountIsPercent': _discountIsPercent,
        'discountInput': _discountIsPercent ? _discountInput : _receiptDiscount,
        'paidAmount': _paid,
        'paymentMethod': _paymentMethod,
        'importDate': _importDate.toUtc().toIso8601String(),
        'complete': complete,
        'lines': _lines.map((l) => l.toJson()).toList(),
      };

  Future<void> _save({required bool complete}) async {
    if (_supplierId == null) {
      NotificationOverlayManager().showWarning(title: 'NCC', message: tr('Chọn nhà cung cấp'));
      return;
    }
    if (_lines.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Phiếu trống', message: tr('Thêm hàng nhập'));
      return;
    }
    if (complete) {
      for (final l in _lines) {
        if (l.trackExpiry && l.expiryDate == null) {
          NotificationOverlayManager().showWarning(
            title: 'Thiếu hạn sử dụng',
            message: tr('«${l.name}» theo dõi lô / HSD — chọn HSD trước khi hoàn thành'),
          );
          return;
        }
        if (l.manufactureDate != null && l.expiryDate != null && l.manufactureDate!.isAfter(l.expiryDate!)) {
          NotificationOverlayManager().showWarning(
            title: 'Ngày không hợp lệ',
            message: tr('«${l.name}»: NSX sau HSD'),
          );
          return;
        }
        if (l.requiresSerial && l.serials.length != l.qty.round()) {
          NotificationOverlayManager().showWarning(
            title: 'Thiếu seri',
            message: tr('«${l.name}» cần nhập đủ ${l.qty.round()} seri (đang có ${l.serials.length})'),
          );
          return;
        }
      }
    }
    setState(() => _saving = true);
    Map<String, dynamic> res;
    if (_receiptId != null && _receiptId!.isNotEmpty) {
      res = await _api.updatePosPurchaseReceipt(_receiptId!, _body(complete: complete));
    } else {
      res = await _api.createPosPurchaseReceipt(_body(complete: complete));
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      if (complete) {
        final check = PosDocMutationResult.parse(
          Map<String, dynamic>.from(res),
          expectedStatus: 'Completed',
          completedLabel: 'Đã nhập hàng',
        );
        if (!check.ok) {
          NotificationOverlayManager().showError(
              title: 'Không hoàn thành được phiếu nhập', message: check.errorMessage ?? 'Kiểm tra kết nối rồi thử lại.');
          return;
        }
        ScreenRefreshNotifier.refreshPosAfterStockChange(
          sellStockLines: _lines
              .map((l) => PosSellStockLineDelta(productId: l.productId, qty: l.qty, addBack: true))
              .toList(),
        );
      } else {
        ScreenRefreshNotifier.refreshPosPurchaseReceipts();
      }
      // Đã lưu → hết «chưa lưu»; thiếu dòng này màn chặn thoát bằng hộp «Dữ liệu chưa được lưu» ngay sau khi
      // hoàn thành, người dùng bấm tiếp «Lưu tạm» là ra phiếu tạm trùng.
      _cleanSig = _sig();
      final r = PosPurchaseReceipt.fromJson(res['data'] as Map<String, dynamic>);
      NotificationOverlayManager().showSuccess(
        title: complete ? 'Đã nhập hàng' : 'Đã lưu nháp',
        message: r.receiptNo,
      );
      await _draftSaver?.discard();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(title: 'Không lưu được phiếu nhập', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return PosDraftUnsavedScope(
      isDirty: () => _isDirty,
      onDiscard: () async {
        await _draftSaver?.discard();
      },
      child: WhMobileScaffold(
      title: _receiptNo.isEmpty ? 'Tạo phiếu nhập' : _receiptNo,
      subtitle: 'Nhập hàng NCC',
      actions: _loading
          ? null
          : [
              if (!_readOnly)
                IconButton(
                  tooltip: tr('Nhập từ Excel / Dán'),
                  onPressed: _importing ? null : _importFromExcel,
                  icon: _importing
                      ? const SizedBox(
                          width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_file_outlined),
                ),
              PosPurchaseEntryMenu(
                canImport: !_readOnly,
                canExport: _receiptId != null && _receiptId!.isNotEmpty,
                showLoadLast: !_readOnly,
                canLoadLast: !_readOnly && _supplierId != null && !_importing,
                onSelected: _onEntryAction,
              ),
            ],
      bottomBar: WhMobileBottomBar(
        readOnly: _readOnly,
        loading: _saving,
        onSaveDraft: _readOnly ? null : () => _save(complete: false),
        onComplete: _readOnly ? null : () => _save(complete: true),
        completeLabel: 'Hoàn thành nhập',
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
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              value: _supplierId,
                              decoration: WhMobileTheme.fieldDecoration(
                                  label: 'Nhà cung cấp *'),
                              // Chưa có NCC: ô bị khóa, trước không báo gì — người dùng không biết phải bấm «+» bên cạnh.
                              disabledHint: Text(tr('Chưa có nhà cung cấp'),
                                  style: const TextStyle(color: WhMobileTheme.primary)),
                              items: _suppliers
                                  .map((s) => DropdownMenuItem(
                                        value: s.id,
                                        child: Text(trLabel(s.name)),
                                      ))
                                  .toList(),
                              onChanged: _readOnly ? null : _onSupplierChanged,
                            ),
                          ),
                          if (!_readOnly) ...[
                            const SizedBox(width: 6),
                            IconButton(
                              tooltip: tr('Thêm NCC'),
                              onPressed: _openAddSupplier,
                              icon: const Icon(Icons.add_business_outlined),
                              color: WhMobileTheme.primary,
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
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        value: _paymentMethod,
                        decoration: WhMobileTheme.fieldDecoration(label: 'Thanh toán'),
                        items: _paymentMethods
                            .map((m) => DropdownMenuItem(value: m, child: Text(tr(m))))
                            .toList(),
                        onChanged: _readOnly ? null : (v) => setState(() => _paymentMethod = v ?? 'Tiền mặt'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: WhMobileTheme.gap),
                if (!_readOnly)
                  PosPurchaseProductSearchBar(
                    api: _api,
                    hintText: tr('Tìm hoặc quét mã hàng…'),
                    onPick: _pickProduct,
                  ),
                const SizedBox(height: WhMobileTheme.gap),
                WhSectionHeader(title: 'Hàng nhập (${_lines.length})'),
                if (_lines.isEmpty)
                  const WhEmptyState(
                    icon: Icons.move_to_inbox_rounded,
                    title: 'Chưa có hàng',
                    subtitle: 'Quét mã hoặc tìm sản phẩm',
                  )
                else
                  ...List.generate(_lines.length, (i) {
                    final l = _lines[i];
                    return WhLineCard(
                      index: i + 1,
                      name: l.name,
                      code: l.code,
                      unit: l.unit,
                      readOnly: _readOnly,
                      onRemove: _readOnly ? null : () => setState(() => _lines.removeAt(i)),
                      child: Column(
                        children: [
                          WhQtyStepper(
                            label: 'Số lượng',
                            value: l.qty,
                            readOnly: _readOnly,
                            onChanged: (v) => setState(() => l.qty = v),
                          ),
                          if (!_readOnly && l.variantId == null)
                            Align(
                              alignment: Alignment.centerRight,
                              child: PosUnitConvertButton(
                                api: _api,
                                productId: l.productId,
                                productName: l.name,
                                baseUnit: l.unit ?? '',
                                onQty: (v) => setState(() => l.qty = v),
                              ),
                            ),
                          if (l.requiresSerial) _serialButton(l),
                          if (l.trackExpiry || l.expiryDate != null || l.lotNo.isNotEmpty) _lotFields(l),
                          const SizedBox(height: 10),
                          InkWell(
                            onTap: _readOnly
                                ? null
                                : () async {
                                    // Định dạng nghìn kiểu VN + chọn sẵn → gõ là thay giá cũ.
                                    // Trước đây gõ «4.000» bị đọc thành 4 (dấu chấm = thập phân).
                                    final initial = formatNumber(l.cost.round());
                                    final ctrl = TextEditingController(text: initial)
                                      ..selection = TextSelection(
                                          baseOffset: 0, extentOffset: initial.length);
                                    final v = await showDialog<String>(
                                      context: context,
                                      builder: (ctx) => AlertDialog(
                                        title: Text(tr('Giá nhập')),
                                        content: TextField(
                                          controller: ctrl,
                                          keyboardType: TextInputType.number,
                                          autofocus: true,
                                          inputFormatters: [ThousandSeparatorFormatter()],
                                          style: const TextStyle(fontSize: 18),
                                          decoration: const InputDecoration(suffixText: 'đ'),
                                        ),
                                        actions: [
                                          TextButton(
                                              onPressed: () => Navigator.pop(ctx),
                                              child: Text(tr('Hủy'))),
                                          FilledButton(
                                              onPressed: () => Navigator.pop(ctx, ctrl.text),
                                              child: Text(tr('OK'))),
                                        ],
                                      ),
                                    );
                                    if (v != null) {
                                      setState(() {
                                        l.cost = parseFormattedNumber(v)?.toDouble() ?? l.cost;
                                        l.priceAuto = false;
                                      });
                                    }
                                  },
                            borderRadius: BorderRadius.circular(WhMobileTheme.radiusSm),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                              decoration: BoxDecoration(
                                color: WhMobileTheme.bg,
                                borderRadius: BorderRadius.circular(WhMobileTheme.radiusSm),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(tr('Giá nhập'), style: WhMobileTheme.label),
                                  Text(tr('${_moneyFmt.format(l.cost)} đ'),
                                    style: WhMobileTheme.body.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (!_readOnly)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: PosPriceDeviationBadge(
                                  hint: _hintFor(l), typedNetPrice: l.netUnitCost),
                            ),
                        ],
                      ),
                      trailing: Text(
                        tr(_moneyFmt.format(l.subtotal)),
                        style: WhMobileTheme.money.copyWith(fontSize: 16),
                      ),
                    );
                  }),
                const SizedBox(height: WhMobileTheme.gap),
                WhGlassCard(
                  child: Column(
                    children: [
                      WhSummaryRow(label: 'Tổng hàng', value: '${_moneyFmt.format(_linesTotal)} đ', bold: true),
                      if (_linesVat > 0) ...[
                        const SizedBox(height: 6),
                        WhSummaryRow(label: 'Thuế VAT', value: '${_moneyFmt.format(_linesVat)} đ'),
                      ],
                      if (_receiptDiscount > 0) ...[
                        const SizedBox(height: 6),
                        WhSummaryRow(label: 'Giảm giá phiếu', value: '-${_moneyFmt.format(_receiptDiscount)} đ'),
                      ],
                      if (_linesVat > 0 || _receiptDiscount > 0) ...[
                        const SizedBox(height: 6),
                        WhSummaryRow(label: 'Cần trả NCC', value: '${_moneyFmt.format(_grandTotal)} đ', bold: true),
                      ],
                      const SizedBox(height: 10),
                      TextField(
                        controller: _paidCtrl,
                        readOnly: _readOnly,
                        keyboardType: TextInputType.number,
                        // «200.000» như các ô tiền khác (trước: «200000»).
                        inputFormatters: [PosVndThousandsFormatter()],
                        decoration: WhMobileTheme.fieldDecoration(label: 'Đã trả NCC'),
                        onChanged: (_) => setState(() {}),
                      ),
                      const SizedBox(height: 10),
                      WhSummaryRow(
                        label: 'Còn nợ',
                        value: '${_moneyFmt.format((_grandTotal - _paid).clamp(0, double.infinity))} đ',
                        color: WhMobileTheme.warning,
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _noteCtrl,
                        readOnly: _readOnly,
                        maxLines: 2,
                        decoration: WhMobileTheme.fieldDecoration(label: 'Ghi chú'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    ),
    );
  }
}
