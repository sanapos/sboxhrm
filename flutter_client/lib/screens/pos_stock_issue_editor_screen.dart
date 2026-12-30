import 'dart:convert';
import '../utils/pos_ledger_retry.dart';
import '../widgets/pos/pos_unit_qty_convert.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_stock_issue_doc.dart';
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
import '../widgets/pos/pos_mobile_widgets.dart';
import '../widgets/pos/pos_purchase_product_search_bar.dart';
import '../widgets/pos/pos_stock_issue_config.dart';
import '../widgets/pos/pos_stock_issue_helpers.dart';
import '../widgets/pos/pos_stock_move_tools.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/pos_barcode_scanner.dart';
import '../widgets/pos/pos_serial_list_dialog.dart';
import '../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
const _blue = SboxColors.brand600;

class _IssueLine {
  final String lineId;
  final String productId;
  final String? variantId;
  final String productCode;
  final String productName;
  final String unitName;
  final TextEditingController qtyCtrl;
  final TextEditingController costCtrl;
  final bool requiresSerial;
  List<String> serials;

  /// Lý do / ghi chú từng dòng (LineNote) — xuất hủy chọn nhanh «Hết hạn», «Vỡ / hỏng»…
  String note;

  _IssueLine({
    required this.lineId,
    required this.productId,
    this.variantId,
    required this.productCode,
    required this.productName,
    this.unitName = 'Cái',
    double qty = 0,
    double costPrice = 0,
    this.requiresSerial = false,
    List<String>? serials,
    this.note = '',
  })  : serials = serials ?? <String>[],
        qtyCtrl = TextEditingController(text: PosQtyRules.formatInput(qty)),
        costCtrl = TextEditingController(text: costPrice.toStringAsFixed(0));

  double get qty => PosQtyRules.parse(qtyCtrl.text) ?? 0;
  double get costPrice => double.tryParse(costCtrl.text.replaceAll(',', '')) ?? 0;
  double get lineTotal => qty * costPrice;

  Map<String, dynamic> toUpdateJson() => {
        'lineId': lineId,
        'qty': qty,
        'costPrice': costPrice,
        'lineNote': note.trim(),
        if (requiresSerial) 'serialNumbers': serials,
      };

  void dispose() {
    qtyCtrl.dispose();
    costCtrl.dispose();
  }

  factory _IssueLine.fromApi(PosStockIssueLine ln, {double defaultQtyIfZero = 0}) {
    var qty = ln.qty;
    if (qty <= 0 && defaultQtyIfZero > 0) qty = defaultQtyIfZero;
    return _IssueLine(
      lineId: ln.id,
      productId: ln.productId,
      variantId: ln.variantId,
      productCode: ln.productCode,
      productName: ln.productName,
      unitName: ln.unitName ?? 'Cái',
      requiresSerial: ln.requiresSerial,
      serials: List<String>.from(ln.serialNumbers),
      qty: qty,
      costPrice: ln.costPrice,
      note: ln.lineNote ?? '',
    );
  }
}

class PosStockIssueEditorScreen extends StatefulWidget {
  const PosStockIssueEditorScreen({
    super.key,
    required this.config,
    this.issueId,
  });

  final PosStockIssueConfig config;
  final String? issueId;

  @override
  State<PosStockIssueEditorScreen> createState() =>
      _PosStockIssueEditorScreenState();
}

class _PosStockIssueEditorScreenState extends State<PosStockIssueEditorScreen> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _issueNoCtrl = TextEditingController();
  final _recipientCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');

  bool _loading = true;
  bool _saving = false;
  String? _issueId;
  String _issueNo = '';
  String _status = 'Draft';
  String? _categoryName;
  DateTime? _issuedAt;
  String? _issuedBy;
  final List<_IssueLine> _lines = [];
  Timer? _lineSaveDebounce;
  bool _lineSaveInFlight = false;
  int _lineSaveSeq = 0;

  PosStockIssueConfig get _config => widget.config;
  bool get _readOnly => _status != 'Draft';
  bool get _isDamage => _config.kind == 'damage';

  /// Đang thêm hàng loạt (Excel, lô hết hạn, mẫu phiếu).
  bool _bulkBusy = false;

  @override
  void initState() {
    super.initState();
    _issueId = widget.issueId;
    _bootstrap();
  }

  @override
  void dispose() {
    _lineSaveDebounce?.cancel();
    _noteCtrl.dispose();
    _issueNoCtrl.dispose();
    _recipientCtrl.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() => _loading = true);
    if (_issueId != null && _issueId!.isNotEmpty) {
      await _loadIssue(_issueId!);
    }
    if (mounted) setState(() => _loading = false);
  }

  void _applyDocMeta(PosStockIssueDoc doc) {
    _issueId = doc.id.isEmpty ? null : doc.id;
    _issueNo = doc.issueNo;
    _issueNoCtrl.text = doc.issueNo;
    _status = doc.status;
    _noteCtrl.text = doc.note ?? '';
    _categoryName = doc.categoryName;
    _issuedAt = doc.issuedAt ?? doc.completedAt ?? doc.createdAt;
    _issuedBy = doc.issuedBy ?? doc.createdBy;
    _recipientCtrl.text = doc.recipientName ?? '';
  }

  void _syncLinesFromServer(
    PosStockIssueDoc doc, {
    bool defaultQtyOneForNew = false,
  }) {
    final existing = {for (final l in _lines) l.lineId: l};
    final serverIds = doc.lines.map((l) => l.id).toSet();

    final removed =
        _lines.where((l) => !serverIds.contains(l.lineId)).toList(growable: false);
    for (final l in removed) {
      _lines.remove(l);
      l.dispose();
    }

    for (final ln in doc.lines) {
      if (existing.containsKey(ln.id)) continue;
      _lines.add(_IssueLine.fromApi(
        ln,
        defaultQtyIfZero: defaultQtyOneForNew ? 1 : 0,
      ));
    }
  }

  void _applyDoc(
    PosStockIssueDoc doc, {
    bool mergeLines = false,
    bool defaultQtyOneForNew = false,
  }) {
    if (mergeLines) {
      _applyDocMeta(doc);
      _syncLinesFromServer(doc, defaultQtyOneForNew: defaultQtyOneForNew);
      return;
    }

    for (final l in _lines) {
      l.dispose();
    }
    _lines.clear();
    for (final ln in doc.lines) {
      _lines.add(_IssueLine.fromApi(ln));
    }
    _applyDocMeta(doc);
  }

  PosStockIssueDoc _docFromResponse(Map<String, dynamic> res) =>
      PosStockIssueDoc.fromJson(res['data'] as Map<String, dynamic>);

  void _cancelLineAutoSave() {
    _lineSaveDebounce?.cancel();
    _lineSaveDebounce = null;
    _lineSaveSeq++;
  }

  void _scheduleLineAutoSave() {
    if (_readOnly || _issueId == null || _lines.isEmpty) return;
    _lineSaveDebounce?.cancel();
    _lineSaveDebounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(_flushLineAutoSave());
    });
  }

  Future<bool> _flushLineAutoSave({bool silent = false}) async {
    if (_readOnly || _issueId == null || _lines.isEmpty || !mounted) {
      return true;
    }
    _lineSaveDebounce?.cancel();
    _lineSaveDebounce = null;

    if (_lineSaveInFlight) {
      _scheduleLineAutoSave();
      return false;
    }

    _lineSaveInFlight = true;
    final seq = ++_lineSaveSeq;
    try {
      final res = await _api.updatePosStockIssueDocLines(
        _config.kind,
        _issueId!,
        _lines.map((l) => l.toUpdateJson()).toList(),
      );
      if (!mounted || seq != _lineSaveSeq) return false;
      if (res['isSuccess'] == true && res['data'] != null) {
        _applyDoc(_docFromResponse(res), mergeLines: true);
        if (mounted) setState(() {});
        return true;
      }
      if (!silent) {
        NotificationOverlayManager().showError(
          title: 'Không lưu được số lượng',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
      }
      return false;
    } finally {
      _lineSaveInFlight = false;
    }
  }

  void _onLineFieldChanged() {
    setState(() {});
    _scheduleLineAutoSave();
  }

  Future<bool> _handleNavigateBack() async {
    if (_readOnly) return true;

    _lineSaveDebounce?.cancel();
    if (_issueId != null && _lines.isNotEmpty) {
      final saved = await _flushLineAutoSave(silent: true);
      if (!saved || !mounted) return false;
      final headerRes = await _api.updatePosStockIssueDoc(
        _config.kind,
        _issueId!,
        _headerBody(),
      );
      if (!mounted) return false;
      if (headerRes['isSuccess'] == true && headerRes['data'] != null) {
        _applyDocMeta(_docFromResponse(headerRes));
      }
      return true;
    }

    if (_issueId == null || _issueId!.isEmpty) return true;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Thoát phiếu tạm')),
        content: Text(tr('Phiếu $_issueNo chưa có hàng. Xóa phiếu tạm hay giữ lại trong danh sách?'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'keep'),
            child: Text(tr('Giữ lại')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'delete'),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: Text(tr('Xóa phiếu')),
          ),
        ],
      ),
    );
    if (!mounted) return false;
    if (action == 'delete') {
      final res = await _api.deletePosStockIssueDoc(_config.kind, _issueId!);
      if (!mounted) return false;
      final deleteResult = PosDocMutationResult.parseDelete(
        Map<String, dynamic>.from(res),
      );
      if (!deleteResult.ok) {
        NotificationOverlayManager().showError(
          title: 'Không xóa được phiếu xuất kho',
          message: deleteResult.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
        );
        return false;
      }
    }
    return true;
  }

  Future<void> _loadIssue(String id) async {
    final res = await _api.getPosStockIssueDoc(_config.kind, id);
    if (!mounted || res['isSuccess'] != true) return;
    setState(() => _applyDoc(
        PosStockIssueDoc.fromJson(res['data'] as Map<String, dynamic>)));
  }

  Future<String?> _ensureIssueId() async {
    if (_issueId != null && _issueId!.isNotEmpty) return _issueId;
    final res = await _api.createPosStockIssueDoc(_config.kind);
    if (res['isSuccess'] != true || res['data'] == null) {
      NotificationOverlayManager().showError(
          title: 'Không tạo được phiếu xuất kho',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return null;
    }
    final doc =
        PosStockIssueDoc.fromJson(res['data'] as Map<String, dynamic>);
    setState(() {
      _issueId = doc.id;
      _issueNo = doc.issueNo;
      _issueNoCtrl.text = doc.issueNo;
      _status = doc.status;
    });
    return doc.id;
  }

  Future<void> _printIssue() async {
    final title = _config.title;
    await printPosSheetDocument(
      context,
      documentType: PosPrintDocumentTypes.stockIssue,
      title: '$title ${_issueNo.isEmpty ? 'tạm' : _issueNo}',
      referenceNo: _issueNo,
      referenceId: _issueId,
      lines: [
        for (final l in _lines)
          {
            'Ma_Hang': l.productCode,
            'Ten_Hang_Hoa': l.productName,
            'Ten_Hang_Goc': l.productName,
            'Don_Vi_Tinh': l.unitName,
            'So_Luong': posSheetQty(l.qty),
            'Don_Gia': posSheetMoney(l.costPrice),
            'Thanh_Tien': posSheetMoney(l.lineTotal),
            'Ghi_Chu': [
              if (l.note.trim().isNotEmpty) l.note.trim(),
              if (l.serials.isNotEmpty) 'Serial: ${l.serials.join(', ')}',
            ].join(' · '),
          },
      ],
      data: {
        ...posSheetDateData(_issuedAt),
        'Ma_Don_Hang': _issueNo,
        'Nguoi_Nhan': _recipientCtrl.text.trim(),
        'Ly_Do': [title, if ((_categoryName ?? '').trim().isNotEmpty) _categoryName!.trim()].join(' — '),
        'Nguoi_Lap': _issuedBy ?? '',
        'Ghi_Chu': _noteCtrl.text.trim(),
        'Tong_So_Luong': posSheetQty(_totalQty),
        'Tong_Cong': posSheetMoney(_totalValue),
        'Tong_Cong_Bang_Chu': posSheetMoneyWords(_totalValue),
      },
    );
  }

  double get _totalValue => _lines.fold(0.0, (a, l) => a + l.lineTotal);
  double get _totalQty => _lines.fold(0.0, (a, l) => a + l.qty);

  String _fmtQty(double v) => _qtyFmt.format(v);

  Map<String, dynamic> _headerBody() => {
        'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
        if (_config.showInternalFields) ...{
          'categoryName': _categoryName,
          'recipientName': _recipientCtrl.text.trim().isEmpty
              ? null
              : _recipientCtrl.text.trim(),
        },
      };

  Future<void> _onPickProduct(PosPurchaseLookupPick pick) async {
    if (_readOnly) return;
    final addQty = (pick.qty == null || pick.qty! <= 0) ? 1.0 : pick.qty!;
    final issueId = await _ensureIssueId();
    if (issueId == null || !mounted) return;

    final key = '${pick.product.id}:${pick.variantId ?? 'base'}';
    final existing = _lines.where((l) => '${l.productId}:${l.variantId ?? 'base'}' == key);
    if (existing.isNotEmpty) {
      final line = existing.first;
      final next = line.qty + addQty;
      line.qtyCtrl.text = PosQtyRules.formatInput(next);
      _onLineFieldChanged();
      return;
    }

    final res = await _api.addPosStockIssueDocLines(_config.kind, issueId, [
      {
        'productId': pick.product.id,
        if (pick.variantId != null) 'variantId': pick.variantId,
      },
    ]);

    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] != null) {
      setState(() {
        _applyDoc(
          _docFromResponse(res),
          mergeLines: true,
          defaultQtyOneForNew: true,
        );
        for (final line in _lines) {
          if ('${line.productId}:${line.variantId ?? 'base'}' == key) {
            line.qtyCtrl.text = PosQtyRules.formatInput(addQty);
            break;
          }
        }
      });
      _scheduleLineAutoSave();
    } else {
      NotificationOverlayManager().showError(
          title: 'Không thêm được hàng',
          message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _scanBarcode() async {
    if (_readOnly) return;
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    final pick = await lookupOrPickPosProduct(context, _api, code);
    if (pick != null && mounted) await _onPickProduct(pick);
  }

  _IssueLine? _lineByKey(String key) {
    for (final l in _lines) {
      if (posIssueLineKey(l.productId, l.variantId) == key) return l;
    }
    return null;
  }

  /// Thêm nhiều dòng một lần (Excel / dán, lô hết hạn, mẫu phiếu): trùng hàng + biến thể → cộng dồn số lượng.
  Future<void> _addBulk(List<PosIssueAddLine> adds) async {
    if (_readOnly || _bulkBusy) return;
    final grouped = posGroupIssueAdds(adds);
    if (grouped.isEmpty) return;
    setState(() => _bulkBusy = true);
    try {
      final issueId = await _ensureIssueId();
      if (issueId == null || !mounted) return;
      var merged = 0;
      final fresh = <PosIssueAddLine>[];
      for (final a in grouped) {
        final line = _lineByKey(a.key);
        if (line == null) {
          fresh.add(a);
          continue;
        }
        line.qtyCtrl.text = PosQtyRules.formatInput(line.qty + a.qty);
        line.note = posJoinNote(line.note, a.note);
        merged++;
      }
      var added = 0;
      final failed = <String>[];
      String? error;
      if (fresh.isNotEmpty) {
        final res = await _api.addPosStockIssueDocLines(_config.kind, issueId, [
          for (final a in fresh) {'productId': a.productId, if (a.variantId != null) 'variantId': a.variantId},
        ]);
        if (!mounted) return;
        if (res['isSuccess'] == true && res['data'] != null) {
          _applyDoc(_docFromResponse(res), mergeLines: true);
          for (final a in fresh) {
            final line = _lineByKey(a.key);
            if (line == null) {
              failed.add(a.label.isEmpty ? a.productId : a.label);
              continue;
            }
            line.qtyCtrl.text = PosQtyRules.formatInput(a.qty);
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
      _scheduleLineAutoSave();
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

  Future<void> _downloadTemplate() => posDownloadDocLineTemplateFile(_api, 'issue',
      fileName: _isDamage ? 'Mau_xuat_huy.xlsx' : 'Mau_xuat_dung_noi_bo.xlsx');

  Future<void> _exportExcel() async {
    final id = _issueId;
    if (id == null || id.isEmpty) return;
    if (!_readOnly) await _flushLineAutoSave(silent: true);
    if (!mounted) return;
    await posExportStockDocExcel(_api,
        kind: 'stock-issue', id: id, docNo: _issueNo, filePrefix: _isDamage ? 'XuatHuy' : 'XuatDungNoiBo');
  }

  /// Xuất hủy: lô đã / sắp hết hạn → tick lô → thêm dòng với SL = tồn còn lại của lô.
  Future<void> _addExpiredLots() async {
    final lots = await showPosExpiringLotsPicker(context, _api, branchId: posStockMoveBranchId());
    if (lots == null || lots.isEmpty || !mounted) return;
    if (posDamageReasonOf(_noteCtrl.text) == null) {
      _noteCtrl.text = posApplyDamageReason(_noteCtrl.text, 'Hết hạn');
    }
    await _addBulk(posIssueAddsFromLots(lots));
  }

  /// Xuất dùng nội bộ: lưu / dùng mẫu phiếu (danh sách hàng hay xuất).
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
              productCode: l.productCode,
              productName: l.productName,
              unitName: l.unitName,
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
          PosDocQuickAction(Icons.download_outlined, 'Tải file mẫu', _downloadTemplate),
          if (_isDamage)
            PosDocQuickAction(Icons.event_busy_outlined, 'Thêm hàng hết hạn', busy ? null : _addExpiredLots),
          if (_config.showInternalFields)
            PosDocQuickAction(Icons.bookmarks_outlined, 'Mẫu phiếu', busy ? null : _openTemplates),
        ],
        if (_issueId != null) PosDocQuickAction(Icons.table_view_outlined, 'Xuất Excel', busy ? null : _exportExcel),
      ],
    );
  }

  Widget _lineReason(_IssueLine l) {
    if (!_isDamage) return const SizedBox.shrink();
    return PosLineReasonButton(
      note: l.note,
      readOnly: _readOnly,
      onChanged: (v) {
        setState(() => l.note = v);
        _scheduleLineAutoSave();
      },
    );
  }

  Future<void> _removeLine(_IssueLine line) async {
    if (_readOnly || _issueId == null) return;
    final res =
        await _api.removePosStockIssueDocLine(_config.kind, _issueId!, line.lineId);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] != null) {
      _cancelLineAutoSave();
      setState(() {
        _applyDoc(_docFromResponse(res), mergeLines: true);
      });
    } else {
      NotificationOverlayManager().showError(
          title: 'Không xóa được dòng hàng', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  void _adjustQty(_IssueLine line, double delta) {
    final next = (line.qty + delta).clamp(0.0, double.infinity);
    line.qtyCtrl.text = PosQtyRules.formatInput(next);
    _onLineFieldChanged();
  }


  Future<void> _editSerials(_IssueLine l) async {
    final r = await showPosSerialListDialog(
      context,
      productName: l.productName,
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

  Widget _serialButton(_IssueLine l) {
    final n = l.qty.round();
    final label = l.serials.isEmpty
        ? 'Chọn seri (tự lấy theo thứ tự nhập)'
        : 'Seri ${l.serials.length}/$n';
    final ok = l.serials.isEmpty || l.serials.length == n;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: OutlinedButton.icon(
        onPressed: () => _editSerials(l),
        icon: Icon(Icons.qr_code_scanner_rounded, size: 14, color: ok ? SboxColors.okSwatch : Colors.orange),
        label: Text(tr(label), style: TextStyle(fontSize: 12, color: ok ? null : Colors.orange.shade800)),
        style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact),
      ),
    );
  }

  /// Nội dung phiếu lúc bấm chốt mà không nhận được câu trả lời (rớt mạng) — xem [PosLedgerRetry.noAnswer].
  String? _unansweredCompleteSig;
  String _sendSig() => jsonEncode([_headerBody(), _lines.map((l) => l.toUpdateJson()).toList()]);

  Future<bool> _saveLinesAndHeader() async {
    for (final l in _lines) {
      if (l.requiresSerial && l.serials.isNotEmpty && l.serials.length != l.qty.round()) {
        NotificationOverlayManager().showWarning(
          title: 'Thiếu seri',
          message: tr('«${l.productName}» cần chọn đủ ${l.qty.round()} seri (đang có ${l.serials.length})'),
        );
        return false;
      }
    }
    if ((_issueId == null || _issueId!.isEmpty) && _lines.isEmpty) {
      return false;
    }

    _cancelLineAutoSave();

    final issueId = await _ensureIssueId();
    if (issueId == null) return false;

    if (_lines.isNotEmpty) {
      final lineRes = await _api.updatePosStockIssueDocLines(
        _config.kind,
        issueId,
        _lines.map((l) => l.toUpdateJson()).toList(),
      );
      if (lineRes['isSuccess'] != true) {
        NotificationOverlayManager().showError(
            title: 'Không lưu được phiếu xuất kho',
            message: lineRes['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        return false;
      }
      _applyDoc(_docFromResponse(lineRes), mergeLines: true);
    }

    final headerRes =
        await _api.updatePosStockIssueDoc(_config.kind, issueId, _headerBody());
    if (headerRes['isSuccess'] != true) {
      NotificationOverlayManager().showError(
          title: 'Không lưu được phiếu xuất kho',
          message: headerRes['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return false;
    }
    _applyDocMeta(_docFromResponse(headerRes));
    return true;
  }

  Future<void> _saveDraft() async {
    if (_lines.isEmpty && (_issueId == null || _issueId!.isEmpty)) {
      NotificationOverlayManager().showWarning(
          title: 'Phiếu trống',
          message: tr('Thêm ít nhất một dòng hàng trước khi lưu'));
      return;
    }
    setState(() => _saving = true);
    final ok = await _saveLinesAndHeader();
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      NotificationOverlayManager()
          .showSuccess(title: 'Đã lưu phiếu tạm', message: _issueNo);
    }
  }

  Future<void> _complete() async {
    if (_lines.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Phiếu trống', message: tr('Thêm ít nhất một dòng hàng'));
      return;
    }
    if (_lines.every((l) => l.qty <= 0)) {
      NotificationOverlayManager().showWarning(
          title: 'Số lượng', message: tr('Nhập số lượng xuất > 0 cho ít nhất một dòng'));
      return;
    }

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(_config.completeDialogTitle)),
        content: Text(tr(_config.completeDialogMessage)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _blue),
            child: Text(tr('Xác nhận')),
          ),
        ],
      ),
    );
    if (ok != true) return;

    setState(() => _saving = true);
    final saved = _unansweredCompleteSig == _sendSig() || await _saveLinesAndHeader();
    if (!saved || !mounted) {
      if (mounted) setState(() => _saving = false);
      return;
    }

    final res = await _api.completePosStockIssueDoc(_config.kind, _issueId!);
    if (!mounted) return;
    _unansweredCompleteSig = PosLedgerRetry.noAnswer(res) ? _sendSig() : null;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Completed',
    );
    if (result.ok) {
      NotificationOverlayManager().showSuccess(
        title: 'Hoàn thành',
        message: result.successMessage(_issueNo),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hoàn thành được phiếu xuất kho',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _deleteDraft() async {
    if (_issueId == null || _issueId!.isEmpty) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa phiếu')),
        content: Text(tr('Xóa hẳn phiếu $_issueNo?')),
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
    _cancelLineAutoSave();
    final res = await _api.deletePosStockIssueDoc(_config.kind, _issueId!);
    if (!mounted) return;
    final deleteResult = PosDocMutationResult.parseDelete(
      Map<String, dynamic>.from(res),
    );
    if (deleteResult.ok) {
      NotificationOverlayManager().showSuccess(title: 'Đã xóa', message: _issueNo);
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được phiếu xuất kho',
        message: deleteResult.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _voidCompleted() async {
    if (_issueId == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(_config.voidDialogTitle)),
        content: Text(tr(_config.voidDialogMessage)),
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
    final res = await _api.cancelPosStockIssueDoc(_config.kind, _issueId!);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Cancelled',
    );
    if (result.ok) {
      setState(() => _status = result.status);
      NotificationOverlayManager().showSuccess(
        title: 'Đã hủy',
        message: result.successMessage(_issueNo, stockNote: 'Đã hoàn tồn kho'),
      );
      await _loadIssue(_issueId!);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hủy được phiếu xuất kho',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Widget _qtyCell(_IssueLine l) {
    if (_readOnly) {
      return Text(tr(_fmtQty(l.qty)), style: const TextStyle(fontSize: 13));
    }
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
            textAlign: TextAlign.center,
            decoration: const InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            ),
            onChanged: (_) => _onLineFieldChanged(),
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
            baseUnit: l.unitName,
            onQty: (v) {
              setState(() => l.qtyCtrl.text = PosQtyRules.formatInput(v));
              _onLineFieldChanged();
            },
          ),
      ],
    );
  }

  Widget _costCell(_IssueLine l) {
    if (_readOnly) {
      return Text(tr('${_moneyFmt.format(l.costPrice)} đ'),
          style: const TextStyle(fontSize: 13));
    }
    return TextField(
      controller: l.costCtrl,
      keyboardType: TextInputType.number,
      textAlign: TextAlign.right,
      decoration: InputDecoration(
        isDense: true,
        border: OutlineInputBorder(),
        contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        suffixText: tr('đ'),
      ),
      onChanged: (_) => _onLineFieldChanged(),
    );
  }

  Widget _buildLinesTable() {
    if (posUseMobileList(context)) {
      return _buildMobileLinesList();
    }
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
                headerCell('Mã', 2),
                headerCell('Tên', 4),
                headerCell('ĐVT', 1),
                headerCell(_config.qtyColumnLabel, 3),
                headerCell('Giá vốn', 2),
                headerCell('Thành tiền', 2),
                if (!_readOnly) const SizedBox(width: 40),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _lines.isEmpty
              ? Center(
                  child: Text(tr('Chưa có hàng trong phiếu'),
                    style: TextStyle(color: SboxColors.slate600),
                  ),
                )
              : ListView.separated(
                  itemCount: _lines.length,
                  separatorBuilder: (_, __) =>
                      Divider(height: 1, color: SboxColors.slate200),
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
                                children: [
                                  Text(trLabel(l.productName),
                                      style: const TextStyle(
                                          fontSize: 13, fontWeight: FontWeight.w500)),
                                  if (l.requiresSerial) _serialButton(l),
                                  _lineReason(l),
                                ],
                              ),
                              4),
                          dataCell(Text(trLabel(l.unitName), style: const TextStyle(fontSize: 13)), 1),
                          dataCell(_qtyCell(l), 3),
                          dataCell(_costCell(l), 2),
                          dataCell(
                              Text(tr('${_moneyFmt.format(l.lineTotal)} đ'),
                                  style: const TextStyle(fontSize: 13)),
                              2),
                          if (!_readOnly)
                            SizedBox(
                              width: 40,
                              child: IconButton(
                                icon: const Icon(Icons.delete_outline, size: 18),
                                onPressed: () => _removeLine(l),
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

  Widget _buildMobileLinesList() {
    if (_lines.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.inventory_2_outlined, size: 48, color: SboxColors.slate400),
              const SizedBox(height: 12),
              Text(tr('Chưa có hàng trong phiếu'),
                  style: TextStyle(color: SboxColors.slate600)),
            ],
          ),
        ),
      );
    }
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
          onRemove: _readOnly ? null : () => _removeLine(l),
          fields: [
            Text(tr('ĐVT: ${l.unitName}'),
                style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            _qtyCell(l),
            const SizedBox(height: 8),
            _costCell(l),
            if (l.requiresSerial) _serialButton(l),
            _lineReason(l),
            const SizedBox(height: 6),
            Text(tr('Thành tiền: ${_moneyFmt.format(l.lineTotal)} đ'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSearchBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
        children: [
          if (!_readOnly)
            Expanded(
              child: PosPurchaseProductSearchBar(
                api: _api,
                readOnly: _readOnly,
                hintText: tr('Tìm hàng hóa (F3)'),
                onPick: _onPickProduct,
              ),
            )
          else
            Expanded(
              child: Text(tr('Chi tiết phiếu ${_config.title}'),
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600)),
            ),
          IconButton(
            tooltip: tr('Quét mã vạch'),
            icon: const Icon(Icons.qr_code_scanner_outlined),
            onPressed: _readOnly ? null : _scanBarcode,
          ),
        ],
      ),
          _quickToolbar(),
        ],
      ),
    );
  }

  Widget _buildMetaPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _issueNoCtrl,
          readOnly: true,
          decoration: PosTheme.inputDecoration(
            label: 'Mã phiếu',
            hint: 'Mã phiếu tự động',
          ),
        ),
        const SizedBox(height: 12),
        InputDecorator(
          decoration: PosTheme.inputDecoration(label: 'Trạng thái'),
          child: stockIssueStatusChip(_status),
        ),
        if (_config.showInternalFields) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _categoryName != null &&
                    kInternalUseCategories.contains(_categoryName)
                ? _categoryName
                : null,
            decoration: PosTheme.inputDecoration(label: 'Loại xuất'),
            items: kInternalUseCategories
                .map((c) => DropdownMenuItem(value: c, child: Text(tr(c))))
                .toList(),
            onChanged:
                _readOnly ? null : (v) => setState(() => _categoryName = v),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _recipientCtrl,
            readOnly: _readOnly,
            decoration: PosTheme.inputDecoration(label: 'Người nhận'),
          ),
        ],
        const Divider(height: 24),
        _totalRow('Tổng SL (${_lines.length})', _fmtQty(_totalQty)),
        _totalRow('Tổng giá trị', '${_moneyFmt.format(_totalValue)} đ',
            bold: true),
        const SizedBox(height: 12),
        if (_isDamage && !_readOnly) ...[
          Text(tr('Lý do hủy'), style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
          const SizedBox(height: 4),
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
          maxLines: 3,
          decoration: PosTheme.inputDecoration(label: _isDamage ? 'Lý do / ghi chú' : 'Ghi chú'),
        ),
        if (_issueId != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _saving ? null : _printIssue,
            icon: const Icon(Icons.print_outlined, size: 18),
            label: Text(tr('In phiếu')),
          ),
        ],
        if (!_readOnly) ...[
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _complete,
            style: FilledButton.styleFrom(backgroundColor: _blue),
            child: Text(tr(_saving ? '…' : _config.completeActionLabel)),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: _saving ? null : _saveDraft,
            child: Text(tr(_saving ? '…' : 'Lưu tạm (chưa trừ kho)')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _saving ? null : _deleteDraft,
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(tr('Xóa phiếu')),
          ),
        ] else if (_status == 'Cancelled') ...[
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _saving ? null : _deleteDraft,
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(tr('Xóa phiếu')),
          ),
        ] else if (_status == 'Completed') ...[
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _saving ? null : _voidCompleted,
            icon: const Icon(Icons.cancel_outlined, size: 18),
            label: Text(tr('Hủy phiếu')),
          ),
        ],
      ],
    );
  }

  Widget? _buildMobileActionBar() {
    if (_readOnly || !posUseMobileList(context)) return null;
    return PosMobileEditorActionBar(
      children: [
        FilledButton(
          onPressed: _saving ? null : _complete,
          style: FilledButton.styleFrom(backgroundColor: _blue),
          child: Text(tr(_saving ? '…' : _config.completeActionLabel)),
        ),
        PopupMenuButton<String>(
          enabled: !_saving,
          itemBuilder: (ctx) => [
            PopupMenuItem(value: 'draft', child: Text(tr('Lưu tạm (chưa trừ kho)'))),
            PopupMenuItem(value: 'delete', child: Text(tr('Xóa phiếu'))),
            if (_issueId != null) PopupMenuItem(value: 'print', child: Text(tr('In phiếu'))),
          ],
          onSelected: (v) {
            if (v == 'draft') _saveDraft();
            if (v == 'delete') _deleteDraft();
            if (v == 'print') _printIssue();
          },
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Icon(Icons.more_horiz),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    if (!perm.canEdit(_config.moduleCode)) {
      return Scaffold(
          body: Center(child: Text(tr('Không có quyền ${_config.title}'))));
    }

    final body = _loading
        ? const LoadingWidget()
        : posUseMobileList(context)
            ? posMobileEditorScrollBody(
                searchBar: _buildSearchBar(),
                lines: ColoredBox(
                  color: Colors.white,
                  child: _buildLinesTable(),
                ),
                metaPanel: _buildMetaPanel(),
                actionBar: _buildMobileActionBar(),
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 3,
                    child: Column(
                      children: [
                        _buildSearchBar(),
                        Expanded(
                          child: ColoredBox(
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
                    child: SingleChildScrollView(child: _buildMetaPanel()),
                  ),
                ],
              );

    return Shortcuts(
      shortcuts: const {SingleActivator(LogicalKeyboardKey.f3): _IssueSearchIntent()},
      child: Actions(
        actions: {
          _IssueSearchIntent: CallbackAction<_IssueSearchIntent>(onInvoke: (_) => null),
        },
        child: PopScope(
          canPop: _readOnly || (_issueId == null && _lines.isEmpty),
          onPopInvoked: (didPop) async {
            if (didPop) return;
            final ok = await _handleNavigateBack();
            if (ok && mounted) Navigator.pop(context, true);
          },
          child: Scaffold(
            backgroundColor: HrmPageChrome.background,
            appBar: AppBar(
              backgroundColor: SboxColors.appBarBg(Colors.white),
              foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
              elevation: 0,
              title: Row(
                children: [
                  Icon(_config.icon, color: _blue, size: 22),
                  const SizedBox(width: 8),
                  Text(tr(_issueId == null
                      ? _config.title
                      : '${_config.title} · $_issueNo')),
                ],
              ),
            ),
            body: body,
          ),
        ),
      ),
    );
  }

  Widget _totalRow(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(tr(label), style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
          Text(tr(value),
              style: TextStyle(
                  fontWeight: bold ? FontWeight.bold : FontWeight.w500,
                  fontSize: bold ? 15 : 13)),
        ],
      ),
    );
  }
}

class _IssueSearchIntent extends Intent {
  const _IssueSearchIntent();
}
