import '../../../widgets/pos/pos_unit_qty_convert.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../../models/pos_purchase.dart';
import '../../../providers/auth_provider.dart';
import '../../../services/api_service.dart';
import '../../../utils/pos_purchase_product_lookup.dart';
import '../../../widgets/loading_widget.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/pos/pos_purchase_product_search_bar.dart';
import '../../../widgets/pos/pos_purchase_entry_tools.dart';
import '../../../widgets/pos/pos_supplier_form_dialog.dart';
import '../../../widgets/pos_barcode_scanner.dart';
import '../../../widgets/pos/pos_serial_list_dialog.dart';
import '../../../widgets/warehouse/wh_mobile_components.dart';
import '../../../widgets/warehouse/wh_mobile_theme.dart';
import '../../../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../../../theme/sbox_tokens.dart';

class WhMobilePurchaseReturnEditor extends StatefulWidget {
  const WhMobilePurchaseReturnEditor({super.key, this.docId});

  final String? docId;

  @override
  State<WhMobilePurchaseReturnEditor> createState() =>
      _WhMobilePurchaseReturnEditorState();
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
  })  : qty = qty,
        cost = cost,
        serials = serials ?? <String>[];

  final bool requiresSerial;
  List<String> serials;

  final String productId;
  final String? variantId;
  final String name;
  final String? code;
  final String? unit;
  double qty;
  double cost;

  /// Giá trả đang là giá tự gợi ý (giá vốn / giá nhập gần nhất của NCC): đổi NCC thì cập nhật.
  bool priceAuto = true;

  Map<String, dynamic> toDraftJson() => {
        'productId': productId,
        'productCode': code,
        'productName': name,
        'baseUnitName': unit,
        'unitName': unit,
        'variantId': variantId,
        'qty': qty,
        'price': cost,
        'serials': serials,
        'requiresSerial': requiresSerial,
        'priceAuto': priceAuto,
      };

  Map<String, dynamic> toJson() => {
        'productId': productId,
        if (variantId != null) 'variantId': variantId,
        'qty': qty,
        'costPrice': cost,
        if (requiresSerial && serials.isNotEmpty) 'serialNumbers': serials,
      };
}

class _WhMobilePurchaseReturnEditorState extends State<WhMobilePurchaseReturnEditor> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');

  bool _loading = true;
  bool _saving = false;
  String? _returnId;
  String _returnNo = '';
  String _status = 'Draft';
  String? _supplierId;
  List<PosSupplierFull> _suppliers = [];
  final List<_Line> _lines = [];
  DateTime _returnDate = DateTime.now();

  bool get _readOnly => _status != 'Draft';

  /// Giá nhập gần nhất theo NCC đang chọn — gợi ý giá trả.
  final _priceBook = PosLastPurchasePriceBook();
  /// Tự lưu nháp trên máy cho phiếu mới chưa lưu.
  PosDocDraftAutosaver? _draftSaver;
  bool _importing = false;

  /// Dữ liệu lúc nạp / vừa lưu — khác thì hỏi trước khi thoát.
  String? _cleanSig;
  bool get _isDirty => !_loading && !_readOnly && _cleanSig != null && _sig() != _cleanSig;
  String _sig() => [
        _supplierId, _noteCtrl.text.trim(),
        for (final l in _lines) '${l.productId}/${l.variantId}/${l.qty}/${l.cost}/${l.serials.length}',
      ].join('|');

  @override
  void initState() {
    super.initState();
    _returnId = widget.docId;
    _bootstrap();
  }

  @override
  void dispose() {
    // Ghi nháp lần cuối (đọc dữ liệu đồng bộ trước khi hủy các ô nhập).
    _draftSaver?.flush();
    _draftSaver?.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    await _loadSuppliers();
    if (_returnId != null && _returnId!.isNotEmpty) {
      final res = await _api.getPosPurchaseReturn(_returnId!);
      if (mounted && res['isSuccess'] == true) {
        final r = PosPurchaseReturn.fromJson(res['data'] as Map<String, dynamic>);
        _returnNo = r.returnNo;
        _status = r.status;
        _supplierId = r.supplierId;
        _noteCtrl.text = r.note ?? '';
        _returnDate = r.returnDate ?? DateTime.now();
        _lines
          ..clear()
          ..addAll(r.lines.map((l) => _Line(
                productId: l.productId,
                variantId: l.variantId,
                name: l.productName,
                code: l.productCode,
                unit: l.unitName,
                qty: l.qty,
                cost: l.costPrice,
                requiresSerial: l.requiresSerial,
                serials: List<String>.from(l.serialNumbers),
              )..priceAuto = false));
      }
    }
    _cleanSig = _sig();
    if (mounted) setState(() => _loading = false);
    if (!mounted) return;
    if (_returnId == null || _returnId!.isEmpty) await _offerDraftRestore();
  }

  // ── Nháp trên máy ──

  Future<void> _offerDraftRestore() async {
    final u = Provider.of<AuthProvider>(context, listen: false).currentUser;
    final key = PosDocDraftStore.key(kPosDocKindPurchaseReturn, storeId: u?.storeId, userId: u?.id);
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
    if (_loading || _readOnly || (_returnId != null && _returnId!.isNotEmpty)) return null;
    if (_lines.isEmpty && _supplierId == null && _noteCtrl.text.trim().isEmpty) return null;
    return {
      'supplierId': _supplierId,
      'note': _noteCtrl.text.trim(),
      'lines': [for (final l in _lines) l.toDraftJson()],
    };
  }

  void _restoreDraft(PosDocDraft d) {
    String? s(dynamic v) {
      final t = v?.toString().trim();
      return t == null || t.isEmpty ? null : t;
    }

    final fresh = <_Line>[];
    for (final j in d.lines) {
      final pid = s(j['productId']);
      if (pid == null) continue;
      fresh.add(_Line(
        productId: pid,
        name: j['productName']?.toString() ?? '',
        code: s(j['productCode']),
        unit: s(j['unitName']) ?? s(j['baseUnitName']),
        variantId: s(j['variantId']),
        qty: posDraftNum(j['qty'], 1),
        cost: posDraftNum(j['price']),
        requiresSerial: j['requiresSerial'] == true,
        serials: [for (final x in (j['serials'] as List? ?? const [])) x.toString()],
      )..priceAuto = j['priceAuto'] == true);
    }
    final sid = d.data['supplierId']?.toString();
    setState(() {
      _supplierId = _suppliers.any((x) => x.id == sid) ? sid : null;
      _noteCtrl.text = d.data['note']?.toString() ?? '';
      _lines.addAll(fresh);
    });
  }

  // ── Giá nhập gần nhất (gợi ý giá trả) ──

  bool _applyHint(_Line l) {
    final h = _priceBook.hint(l.productId, variantId: l.variantId, unitName: l.unit ?? '');
    // Chưa biết tỷ lệ quy đổi của ĐVT thì chỉ tin giá cùng ĐVT.
    if (h == null || !h.exactUnit) return false;
    l.cost = h.netPrice;
    return true;
  }

  Future<void> _refreshLastPrices() async {
    if (_readOnly || _lines.isEmpty) return;
    _priceBook.setSupplier(_supplierId);
    await _priceBook.ensure(_api, _lines.map((l) => l.productId));
    if (!mounted) return;
    setState(() {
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

  // ── Nhập Excel / dán ──

  Future<void> _importFromExcel() async {
    if (_readOnly || _importing) return;
    final picked = await posPickPurchaseDocLines(context, isReturn: true, supplierId: _supplierId);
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
        // Phiếu trả gửi số lượng theo đơn vị cơ bản: dòng theo thùng / lốc quy đổi trước.
        final unitId = (r.unitId ?? '').isEmpty ? null : r.unitId;
        final rate = unitId != null && r.conversionRate > 0 ? r.conversionRate : 1.0;
        final qty = (r.qty > 0 ? r.qty : 1.0) * rate;
        final baseUnit = r.baseUnitName.trim().isNotEmpty ? r.baseUnitName : 'Cái';
        final unit = unitId != null ? baseUnit : (r.unitName.trim().isNotEmpty ? r.unitName : baseUnit);
        bool same(_Line l) =>
            l.productId == r.productId && (l.variantId ?? '') == (r.variantId ?? '');
        final existing = _lines.where(same).firstOrNull ?? fresh.where(same).firstOrNull;
        if (existing != null) {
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
        final hint = _priceBook.hint(r.productId!, variantId: r.variantId, unitName: unit);
        final price = posImportedReturnPrice(r, hint, rate: rate);
        fresh.add(_Line(
          productId: r.productId!,
          name: r.displayName.isEmpty ? r.code : r.displayName,
          code: r.productCode ?? r.code,
          unit: unit,
          variantId: r.variantId,
          qty: qty,
          cost: price.price,
          requiresSerial: r.hasSerial,
          serials: List<String>.from(r.serials),
        )..priceAuto = !price.fromFile);
        added++;
      }
      setState(() => _lines.addAll(fresh));
      posNotifyImportedLines(added: added, merged: merged);
    } finally {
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

  Future<void> _pickProduct(PosPurchaseLookupPick pick) async {
    if (_readOnly) return;
    final addQty = (pick.qty == null || pick.qty! <= 0) ? 1.0 : pick.qty!;
    final existing = _lines.indexWhere((l) =>
        l.productId == pick.product.id &&
        (l.variantId ?? '') == (pick.variantId ?? ''));
    if (existing >= 0) {
      setState(() => _lines[existing].qty += addQty);
      return;
    }
    final line = _Line(
      productId: pick.product.id,
      variantId: pick.variantId,
      name: pick.product.name,
      code: pick.product.productCode,
      unit: pick.unitLabel ?? pick.product.baseUnitName,
      qty: addQty,
      cost: pick.product.costPrice,
      requiresSerial: pick.product.requiresSerial,
    );
    setState(() => _lines.add(line));
    // Giá trả mặc định = giá nhập gần nhất của NCC (thiếu thì NCC bất kỳ, rồi giá vốn như cũ).
    _fillLastPrice(line);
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


  Map<String, dynamic> _body({required bool complete}) => {
        'supplierId': _supplierId,
        'note': _noteCtrl.text.trim(),
        'returnDate': _returnDate.toUtc().toIso8601String(),
        'complete': complete,
        'lines': _lines.map((l) => l.toJson()).toList(),
      };

  Future<void> _save({required bool complete}) async {
    if (_supplierId == null) {
      NotificationOverlayManager().showWarning(title: 'NCC', message: tr('Chọn nhà cung cấp'));
      return;
    }
    if (_lines.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Phiếu trống', message: tr('Thêm hàng cần trả'));
      return;
    }
    if (complete) {
      for (final l in _lines) {
        if (l.requiresSerial && l.serials.isNotEmpty && l.serials.length != l.qty.round()) {
          NotificationOverlayManager().showWarning(
            title: 'Thiếu seri',
            message: tr('«${l.name}» cần chọn đủ ${l.qty.round()} seri máy trả (đang có ${l.serials.length})'),
          );
          return;
        }
      }
    }
    setState(() => _saving = true);
    Map<String, dynamic> res;
    if (_returnId != null && _returnId!.isNotEmpty) {
      res = await _api.updatePosPurchaseReturn(_returnId!, _body(complete: complete));
    } else {
      res = await _api.createPosPurchaseReturn(_body(complete: complete));
    }
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true) {
      final r = PosPurchaseReturn.fromJson(res['data'] as Map<String, dynamic>);
      if (r.id.isNotEmpty) _returnId = r.id;
      if (r.returnNo.isNotEmpty) setState(() => _returnNo = r.returnNo);
      _cleanSig = _sig();
      await _draftSaver?.discard();
      NotificationOverlayManager().showSuccess(
        title: complete ? 'Đã trả hàng' : 'Đã lưu nháp',
        message: r.returnNo,
      );
      if (complete) {
        ScreenRefreshNotifier.refreshPosAfterStockChange();
      }
      if (complete && mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(title: 'Không lưu được phiếu trả hàng nhập', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  double get _total => _lines.fold(0.0, (s, l) => s + l.qty * l.cost);

  @override
  Widget build(BuildContext context) {
    return PosDraftUnsavedScope(
      isDirty: () => _isDirty,
      onDiscard: () async {
        await _draftSaver?.discard();
      },
      child: WhMobileScaffold(
      title: _returnNo.isEmpty ? 'Tạo phiếu trả' : _returnNo,
      subtitle: 'Trả hàng nhập',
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
                canExport: _returnId != null && _returnId!.isNotEmpty,
                onSelected: _onEntryAction,
              ),
            ],
      bottomBar: WhMobileBottomBar(
        readOnly: _readOnly,
        loading: _saving,
        onSaveDraft: _readOnly ? null : () => _save(complete: false),
        onComplete: _readOnly ? null : () => _save(complete: true),
        completeLabel: 'Hoàn thành trả',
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
                  child: Row(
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
                ),
                const SizedBox(height: WhMobileTheme.gap),
                if (!_readOnly)
                  PosPurchaseProductSearchBar(
                    api: _api,
                    hintText: tr('Tìm hàng cần trả…'),
                    onPick: _pickProduct,
                  ),
                const SizedBox(height: WhMobileTheme.gap),
                WhSectionHeader(title: 'Hàng trả (${_lines.length})'),
                if (_lines.isEmpty)
                  const WhEmptyState(
                    icon: Icons.assignment_return_outlined,
                    title: 'Chưa có hàng',
                    subtitle: 'Quét mã hoặc tìm sản phẩm ở trên',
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
                    onRemove: _readOnly
                        ? null
                        : () => setState(() => _lines.removeAt(i)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        WhQtyStepper(
                      label: 'SL trả',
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
                        if (l.requiresSerial) _serialButton(l, suggest: true),
                      ],
                    ),
                    trailing: Text(
                      tr(_moneyFmt.format(l.qty * l.cost)),
                      style: WhMobileTheme.money.copyWith(fontSize: 16),
                    ),
                  );
                }),
                const SizedBox(height: WhMobileTheme.gap),
                WhGlassCard(
                  child: Column(
                    children: [
                      WhSummaryRow(label: 'Tổng trả', value: '${_moneyFmt.format(_total)} đ', bold: true),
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
