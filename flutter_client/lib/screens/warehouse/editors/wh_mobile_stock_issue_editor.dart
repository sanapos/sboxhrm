import '../../../utils/pos_ledger_retry.dart';
import '../../../widgets/pos/pos_unit_qty_convert.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../models/pos_stock_issue_doc.dart';
import '../../../services/api_service.dart';
import '../../../utils/pos_doc_status.dart';
import '../../../utils/pos_mutation_result.dart';
import '../../../utils/pos_purchase_product_lookup.dart';
import '../../../widgets/loading_widget.dart';
import '../../../widgets/notification_overlay.dart';
import '../../../widgets/pos/pos_purchase_product_search_bar.dart';
import '../../../widgets/pos/pos_stock_issue_config.dart';
import '../../../widgets/pos/pos_stock_move_tools.dart';
import '../../../widgets/pos_barcode_scanner.dart';
import '../../../widgets/pos/pos_serial_list_dialog.dart';
import '../../../widgets/warehouse/wh_doc_type.dart';
import '../../../widgets/pos/pos_unsaved_changes.dart';
import '../../../widgets/warehouse/wh_mobile_components.dart';
import '../../../widgets/warehouse/wh_mobile_theme.dart';
import '../../../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../../../theme/sbox_tokens.dart';

class WhMobileStockIssueEditor extends StatefulWidget {
  const WhMobileStockIssueEditor({
    super.key,
    required this.docType,
    this.issueId,
  });

  final WhDocType docType;
  final String? issueId;

  @override
  State<WhMobileStockIssueEditor> createState() => _WhMobileStockIssueEditorState();
}

class _Line {
  _Line({
    required this.lineId,
    required this.productId,
    required this.name,
    this.code,
    this.unit,
    this.variantId,
    double qty = 1,
    double cost = 0,
    this.requiresSerial = false,
    List<String>? serials,
    this.note = '',
  })  : qty = qty,
        cost = cost,
        serials = serials ?? <String>[];

  final bool requiresSerial;
  List<String> serials;

  /// Lý do / ghi chú dòng (LineNote).
  String note;

  final String? variantId;
  final String lineId;
  final String productId;
  final String name;
  final String? code;
  final String? unit;
  double qty;
  double cost;
}

class _WhMobileStockIssueEditorState extends State<WhMobileStockIssueEditor> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _recipientCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');

  PosStockIssueConfig get _config => widget.docType.stockIssueConfig!;
  bool _loading = true;
  bool _saving = false;
  String? _issueId;
  String _issueNo = '';
  String _status = 'Draft';
  String? _categoryName;
  final List<_Line> _lines = [];

  bool get _readOnly => _status != 'Draft';
  bool get _isDamage => _config.kind == 'damage';

  /// Đang thêm hàng loạt (Excel, lô hết hạn, mẫu phiếu).
  bool _bulkBusy = false;

  /// Dữ liệu lúc nạp / vừa lưu — khác thì hỏi trước khi thoát.
  String? _cleanSig;
  bool get _isDirty => !_loading && !_readOnly && _cleanSig != null && _sig() != _cleanSig;
  String _sig() => [
        _noteCtrl.text.trim(), _recipientCtrl.text.trim(), _categoryName,
        for (final l in _lines) '${l.lineId}/${l.productId}/${l.qty}/${l.serials.length}/${l.note}',
      ].join('|');

  @override
  void initState() {
    super.initState();
    _issueId = widget.issueId;
    _bootstrap();
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    _recipientCtrl.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (_issueId != null && _issueId!.isNotEmpty) {
      final res = await _api.getPosStockIssueDoc(_config.kind, _issueId!);
      if (mounted && res['isSuccess'] == true) {
        _applyDoc(PosStockIssueDoc.fromJson(res['data'] as Map<String, dynamic>));
      }
    }
    _cleanSig = _sig();
    if (mounted) setState(() => _loading = false);
  }

  void _applyDoc(PosStockIssueDoc doc) {
    _issueId = doc.id.isEmpty ? null : doc.id;
    _issueNo = doc.issueNo;
    _status = normalizePosDocStatus(doc.status);
    _noteCtrl.text = doc.note ?? '';
    _categoryName = doc.categoryName;
    _recipientCtrl.text = doc.recipientName ?? '';
    _lines
      ..clear()
      ..addAll(doc.lines.map((l) => _Line(
            lineId: l.id,
            productId: l.productId,
            name: l.productName,
            code: l.productCode,
            unit: l.unitName,
            variantId: l.variantId,
            qty: l.qty > 0 ? l.qty : 1,
            cost: l.costPrice,
            requiresSerial: l.requiresSerial,
            serials: List<String>.from(l.serialNumbers),
            note: l.lineNote ?? '',
          )));
  }

  /// Nạp phiếu từ máy chủ nhưng giữ SL / seri / lý do đang sửa dở của các dòng đã có (chưa lưu).
  void _applyDocKeepLocal(PosStockIssueDoc doc) {
    final local = {for (final l in _lines) l.lineId: l};
    _applyDoc(doc);
    for (final l in _lines) {
      final old = local[l.lineId];
      if (old == null) continue;
      l.qty = old.qty;
      l.serials = old.serials;
      l.note = old.note;
    }
  }

  _Line? _lineByKey(String key) {
    for (final l in _lines) {
      if (posIssueLineKey(l.productId, l.variantId) == key) return l;
    }
    return null;
  }

  PosStockIssueDoc _docFromRes(Map<String, dynamic> res) =>
      PosStockIssueDoc.fromJson(res['data'] as Map<String, dynamic>);

  Future<String?> _ensureId() async {
    if (_issueId != null && _issueId!.isNotEmpty) return _issueId;
    final res = await _api.createPosStockIssueDoc(_config.kind, _headerBody());
    if (res['isSuccess'] != true || res['data'] == null) {
      NotificationOverlayManager().showError(
          title: 'Không tạo được phiếu xuất kho', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return null;
    }
    _applyDoc(_docFromRes(res));
    return _issueId;
  }

  Map<String, dynamic> _headerBody() => {
        'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
        if (_config.showInternalFields) ...{
          'categoryName': _categoryName,
          'recipientName': _recipientCtrl.text.trim().isEmpty
              ? null
              : _recipientCtrl.text.trim(),
        },
      };

  Future<void> _pickProduct(PosPurchaseLookupPick pick) async {
    if (_readOnly) return;
    final addQty = (pick.qty == null || pick.qty! <= 0) ? 1.0 : pick.qty!;
    final key = posIssueLineKey(pick.product.id, pick.variantId);
    final existing = _lineByKey(key);
    if (existing != null) {
      setState(() => existing.qty += addQty);
      return;
    }
    final id = await _ensureId();
    if (id == null || !mounted) return;
    final res = await _api.addPosStockIssueDocLines(_config.kind, id, [
      {
        'productId': pick.product.id,
        if (pick.variantId != null) 'variantId': pick.variantId,
      },
    ]);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() {
        _applyDocKeepLocal(_docFromRes(res));
        _lineByKey(key)?.qty = addQty;
      });
    } else {
      NotificationOverlayManager().showError(
          title: 'Không thêm được hàng', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _removeLine(_Line line) async {
    if (_readOnly || _issueId == null) return;
    final res = await _api.removePosStockIssueDocLine(_config.kind, _issueId!, line.lineId);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() => _applyDocKeepLocal(_docFromRes(res)));
    }
  }

  /// Thêm nhiều dòng một lần (Excel / dán, lô hết hạn, mẫu phiếu): trùng hàng + biến thể → cộng dồn số lượng.
  Future<void> _addBulk(List<PosIssueAddLine> adds) async {
    if (_readOnly || _bulkBusy) return;
    final grouped = posGroupIssueAdds(adds);
    if (grouped.isEmpty) return;
    setState(() => _bulkBusy = true);
    try {
      final id = await _ensureId();
      if (id == null || !mounted) return;
      var merged = 0;
      final fresh = <PosIssueAddLine>[];
      for (final a in grouped) {
        final line = _lineByKey(a.key);
        if (line == null) {
          fresh.add(a);
          continue;
        }
        line.qty += a.qty;
        line.note = posJoinNote(line.note, a.note);
        merged++;
      }
      var added = 0;
      final failed = <String>[];
      String? error;
      if (fresh.isNotEmpty) {
        final res = await _api.addPosStockIssueDocLines(_config.kind, id, [
          for (final a in fresh) {'productId': a.productId, if (a.variantId != null) 'variantId': a.variantId},
        ]);
        if (!mounted) return;
        if (res['isSuccess'] == true && res['data'] != null) {
          _applyDocKeepLocal(_docFromRes(res));
          for (final a in fresh) {
            final line = _lineByKey(a.key);
            if (line == null) {
              failed.add(a.label.isEmpty ? a.productId : a.label);
              continue;
            }
            line.qty = a.qty;
            if (a.note.isNotEmpty) line.note = a.note;
            added++;
          }
        } else {
          error = res['message']?.toString();
          failed.addAll(fresh.map((a) => a.label.isEmpty ? a.productId : a.label));
        }
      }
      if (!mounted) return;
      setState(() {});
      posReportBulkAdd(added: added, merged: merged, failed: failed, error: error);
    } finally {
      if (mounted) setState(() => _bulkBusy = false);
    }
  }

  Future<void> _importExcel() async {
    final lines = await posPickDocLinesFromExcel(
      context,
      purpose: 'issue',
      issueKind: _config.kind,
      branchId: posStockMoveBranchId(),
      title: tr('${_config.title}: nhập từ Excel / Dán'),
    );
    if (lines == null || !mounted) return;
    await _addBulk([for (final l in lines) PosIssueAddLine.fromResolved(l)]);
  }

  Future<void> _exportExcel() async {
    final id = _issueId;
    if (id == null || id.isEmpty) return;
    if (_isDirty) {
      setState(() => _saving = true);
      final ok = await _persist();
      if (!mounted) return;
      setState(() => _saving = false);
      if (!ok) return;
      _cleanSig = _sig();
    }
    await posExportStockDocExcel(_api,
        kind: 'stock-issue', id: id, docNo: _issueNo, filePrefix: _isDamage ? 'XuatHuy' : 'XuatDungNoiBo');
  }

  Future<void> _addExpiredLots() async {
    final lots = await showPosExpiringLotsPicker(context, _api, branchId: posStockMoveBranchId());
    if (lots == null || lots.isEmpty || !mounted) return;
    if (posDamageReasonOf(_noteCtrl.text) == null) {
      _noteCtrl.text = posApplyDamageReason(_noteCtrl.text, 'Hết hạn');
    }
    await _addBulk(posIssueAddsFromLots(lots));
  }

  Future<void> _openTemplates() async {
    final t = await showPosIssueTemplatesSheet(
      context,
      kind: _config.kind,
      current: [
        for (final l in _lines)
          if (l.qty > 0)
            PosIssueTemplateLine(
              productId: l.productId,
              variantId: l.variantId,
              productCode: l.code ?? '',
              productName: l.name,
              unitName: l.unit ?? '',
              qty: l.qty,
            ),
      ],
      categoryName: _categoryName,
      recipientName: _recipientCtrl.text.trim(),
    );
    if (t == null || !mounted) return;
    setState(() {
      if (_categoryName == null && kInternalUseCategories.contains(t.categoryName)) {
        _categoryName = t.categoryName;
      }
      if (_recipientCtrl.text.trim().isEmpty && (t.recipientName ?? '').isNotEmpty) {
        _recipientCtrl.text = t.recipientName!;
      }
    });
    await _addBulk(t.toAdds());
  }

  Widget _quickToolbar() {
    final busy = _saving || _bulkBusy;
    return PosDocQuickToolbar(
      padding: const EdgeInsets.only(top: 8),
      actions: [
        if (!_readOnly) ...[
          PosDocQuickAction(Icons.upload_file_outlined, 'Nhập từ Excel / Dán', busy ? null : _importExcel),
          PosDocQuickAction(
            Icons.download_outlined,
            'Tải file mẫu',
            () => posDownloadDocLineTemplateFile(_api, 'issue',
                fileName: _isDamage ? 'Mau_xuat_huy.xlsx' : 'Mau_xuat_dung_noi_bo.xlsx'),
          ),
          if (_isDamage)
            PosDocQuickAction(Icons.event_busy_outlined, 'Thêm hàng hết hạn', busy ? null : _addExpiredLots),
          if (_config.showInternalFields)
            PosDocQuickAction(Icons.bookmarks_outlined, 'Mẫu phiếu', busy ? null : _openTemplates),
        ],
        if (_issueId != null)
          PosDocQuickAction(Icons.table_view_outlined, 'Xuất Excel', busy ? null : _exportExcel),
      ],
    );
  }

  /// Nội dung phiếu lúc bấm chốt mà không nhận được câu trả lời (rớt mạng) — xem [PosLedgerRetry.noAnswer].
  String? _unansweredCompleteSig;

  Future<bool> _persist() async {
    if (_lines.isEmpty && (_issueId == null || _issueId!.isEmpty)) return false;
    final id = await _ensureId();
    if (id == null) return false;

    if (_lines.isNotEmpty) {
      final lineRes = await _api.updatePosStockIssueDocLines(
        _config.kind,
        id,
        _lines
            .map((l) => {
                  'lineId': l.lineId,
                  'qty': l.qty,
                  'costPrice': l.cost,
                  'lineNote': l.note.trim(),
                  if (l.requiresSerial) 'serialNumbers': l.serials,
                })
            .toList(),
      );
      if (lineRes['isSuccess'] != true) {
        NotificationOverlayManager().showError(
            title: 'Không lưu được phiếu xuất kho', message: lineRes['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        return false;
      }
      _applyDoc(_docFromRes(lineRes));
    }

    final hdr = await _api.updatePosStockIssueDoc(_config.kind, id, _headerBody());
    if (hdr['isSuccess'] != true) {
      NotificationOverlayManager().showError(
          title: 'Không lưu được phiếu xuất kho', message: hdr['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return false;
    }
    return true;
  }

  Future<void> _editSerials(_Line l) async {
    final r = await showPosSerialListDialog(
      context,
      productName: l.name,
      qty: l.qty.round(),
      initial: l.serials,
      readOnly: _readOnly,
      hint: 'Chọn / quét seri máy xuất — để trống: hệ thống lấy theo thứ tự nhập',
      scanOne: () => scanBarcodeWithCamera(context),
      loadSuggestions: () async {
        final res = await _api.getPosSerialsAvailable(l.productId);
        final items = (res['data'] as Map?)?['items'];
        return items is List ? items.map((e) => e.toString()).toList() : <String>[];
      },
    );
    if (r != null && mounted) setState(() => l.serials = r);
  }

  Widget _serialButton(_Line l) {
    final n = l.qty.round();
    final ok = l.serials.isEmpty || l.serials.length == n;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: OutlinedButton.icon(
        onPressed: () => _editSerials(l),
        icon: Icon(Icons.qr_code_scanner_rounded, size: 18, color: ok ? SboxColors.okSwatch : Colors.orange),
        label: Text(tr(l.serials.isEmpty ? 'Chọn seri (tự lấy theo thứ tự nhập)' : 'Seri ${l.serials.length}/$n')),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(44)),
      ),
    );
  }

  Future<void> _saveDraft() async {
    if (_lines.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Phiếu trống', message: tr('Thêm ít nhất một dòng hàng'));
      return;
    }
    setState(() => _saving = true);
    final ok = await _persist();
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      _cleanSig = _sig();
      NotificationOverlayManager().showSuccess(title: 'Đã lưu nháp', message: _issueNo);
    }
  }

  Future<void> _complete() async {
    if (_lines.isEmpty || _lines.every((l) => l.qty <= 0)) {
      NotificationOverlayManager().showWarning(title: 'Số lượng', message: tr('Nhập SL > 0'));
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(_config.completeDialogTitle)),
        content: Text(tr(_config.completeDialogMessage)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Xác nhận'))),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _saving = true);
    final saved = _unansweredCompleteSig == _sig() || await _persist();
    if (!saved || !mounted) {
      if (mounted) setState(() => _saving = false);
      return;
    }
    final res = await _api.completePosStockIssueDoc(_config.kind, _issueId!);
    if (!mounted) return;
    _unansweredCompleteSig = PosLedgerRetry.noAnswer(res) ? _sig() : null;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(Map<String, dynamic>.from(res), expectedStatus: 'Completed');
    if (result.ok) {
      NotificationOverlayManager().showSuccess(title: 'Hoàn thành', message: _issueNo);
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
          title: 'Không hoàn thành được phiếu xuất kho', message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  double get _total => _lines.fold(0.0, (s, l) => s + l.qty * l.cost);

  @override
  Widget build(BuildContext context) {
    return UnsavedChangesScope(
      isDirty: () => _isDirty,
      child: WhMobileScaffold(
      title: _issueNo.isEmpty ? widget.docType.createLabel : _issueNo,
      subtitle: widget.docType.title,
      bottomBar: WhMobileBottomBar(
        readOnly: _readOnly,
        loading: _saving,
        onSaveDraft: _readOnly ? null : _saveDraft,
        onComplete: _readOnly ? null : _complete,
        completeLabel: widget.docType.completeLabel,
      ),
      body: _loading
          ? const Center(child: LoadingWidget())
          : Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(
                      WhMobileTheme.padH,
                      WhMobileTheme.gap,
                      WhMobileTheme.padH,
                      16,
                    ),
                    children: [
                      if (_config.showInternalFields) ...[
                        WhGlassCard(
                          child: Column(
                            children: [
                              DropdownButtonFormField<String>(
                                value: _categoryName,
                                decoration: WhMobileTheme.fieldDecoration(label: 'Danh mục'),
                                items: const [
                                  'Tiêu hao',
                                  'Marketing',
                                  'Bảo trì',
                                  'Khác',
                                ]
                                    .map((c) => DropdownMenuItem(value: c, child: Text(tr(c))))
                                    .toList(),
                                onChanged: _readOnly
                                    ? null
                                    : (v) => setState(() => _categoryName = v),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _recipientCtrl,
                                readOnly: _readOnly,
                                decoration: WhMobileTheme.fieldDecoration(label: 'Người nhận'),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: WhMobileTheme.gap),
                      ],
                      if (!_readOnly)
                        PosPurchaseProductSearchBar(
                          api: _api,
                          hintText: tr('Tìm hoặc quét mã hàng…'),
                          onPick: _pickProduct,
                        ),
                      _quickToolbar(),
                      const SizedBox(height: WhMobileTheme.gap),
                      WhSectionHeader(title: 'Hàng hóa (${_lines.length})'),
                      if (_lines.isEmpty)
                        WhEmptyState(
                          icon: widget.docType.icon,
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
                            onRemove: () => _removeLine(l),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                WhQtyStepper(
                              label: _config.qtyColumnLabel,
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
                                if (_isDamage)
                                  PosLineReasonButton(
                                    note: l.note,
                                    readOnly: _readOnly,
                                    onChanged: (v) => setState(() => l.note = v),
                                  ),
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
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_isDamage && !_readOnly) ...[
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _noteCtrl,
                                builder: (_, v, __) => PosDamageReasonChips(
                                  note: v.text,
                                  onChanged: (t) => _noteCtrl.text = t,
                                ),
                              ),
                              const SizedBox(height: 8),
                            ],
                            TextField(
                              controller: _noteCtrl,
                              readOnly: _readOnly,
                              maxLines: 2,
                              decoration: WhMobileTheme.fieldDecoration(
                                  label: _isDamage ? 'Lý do / ghi chú' : 'Ghi chú'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (_lines.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    padding: const EdgeInsets.all(14),
                    decoration: WhMobileTheme.card(radius: WhMobileTheme.radiusMd),
                    child: WhSummaryRow(
                      label: 'Tổng giá trị',
                      value: '${_moneyFmt.format(_total)} đ',
                      bold: true,
                    ),
                  ),
              ],
            ),
    ),
    );
  }
}
