import '../widgets/pos/pos_unit_qty_convert.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/pos_stock_count.dart';
import '../providers/permission_provider.dart';
import '../providers/auth_provider.dart';
import '../services/api_service.dart';
import '../utils/pos_qty_rules.dart';
import '../utils/pos_mutation_result.dart';
import '../utils/pos_stock_count_print.dart';
import '../utils/pos_purchase_product_lookup.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/loading_widget.dart';
import '../widgets/notification_overlay.dart';
import '../widgets/pos/pos_product_unit_view.dart';
import '../widgets/pos/pos_purchase_product_search_bar.dart';
import '../widgets/pos/pos_stock_count_helpers.dart';
import '../widgets/pos/pos_stock_count_tools.dart';
import '../widgets/pos/pos_theme.dart';
import '../widgets/pos/pos_unsaved_changes.dart';
import '../widgets/pos_barcode_scanner.dart';
import '../utils/screen_refresh_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
const _blue = SboxColors.brand600;

enum _LineFilter { all, matched, diff, unchecked }

class _CountLine {
  final String lineId;
  final String productId;
  final String? variantId;
  final String productCode;
  final String productName;
  final String unitName;
  final double systemQty;
  final double costPrice;
  final TextEditingController countedCtrl;
  /// SL đếm đang có trên server — khác ô nhập nghĩa là chưa lưu.
  final String savedCounted;
  /// Số đếm trên server lúc nạp — gửi kèm khi lưu để server từ chối nếu máy khác đã đổi.
  final double? serverCounted;

  _CountLine({
    required this.lineId,
    required this.productId,
    this.variantId,
    required this.productCode,
    required this.productName,
    this.unitName = 'Cái',
    this.systemQty = 0,
    this.costPrice = 0,
    double? countedQty,
  })  : savedCounted = countedQty != null ? _formatQty(countedQty) : '',
        serverCounted = countedQty,
        countedCtrl = TextEditingController(
          text: countedQty != null ? _formatQty(countedQty) : '',
        ) {
    // Chỉ dòng chưa có số trên máy chủ mới cần mốc «lúc đếm» (lần đếm đầu chốt tồn sổ).
    if (savedCounted.isEmpty) {
      countedCtrl.addListener(() {
        countedAt = countedCtrl.text.trim().isEmpty ? null : (countedAt ?? DateTime.now());
      });
    }
  }

  /// Lúc gõ số đếm đầu tiên (chưa lưu): gửi kèm để tồn sổ được chốt đúng lúc đếm, không phải lúc lưu — hàng bán xen giữa
  /// hai lúc đó không bị cộng ngược vào kho khi cân bằng.
  DateTime? countedAt;

  // Giữ đủ 4 số lẻ: làm tròn 2 số làm tồn máy 12,375 kg thành «12,38» → phiếu ghi lệch +0,005 giả.
  static String _formatQty(double v) => PosQtyRules.formatInput(v);

  double? get countedQty {
    final t = countedCtrl.text.trim();
    if (t.isEmpty) return null;
    return PosQtyRules.parse(t);
  }

  double get diffQty {
    final c = countedQty;
    if (c == null) return 0;
    return c - systemQty;
  }

  double get diffValue => diffQty * costPrice;

  bool get isMatched => countedQty != null && diffQty == 0;
  bool get hasDiff => countedQty != null && diffQty != 0;
  bool get isUnchecked => countedQty == null;

  Map<String, dynamic> toUpdateJson() => {
        'lineId': lineId,
        if (countedQty != null) 'countedQty': countedQty,
        'checkBase': true,
        'baseCountedQty': serverCounted,
        if (countedAt != null) 'countedSecondsAgo': DateTime.now().difference(countedAt!).inMilliseconds / 1000,
      };

  void dispose() => countedCtrl.dispose();

  factory _CountLine.fromApi(PosStockCountLine ln) => _CountLine(
        lineId: ln.id,
        productId: ln.productId,
        variantId: ln.variantId,
        productCode: ln.productCode,
        productName: ln.productName,
        unitName: ln.unitName ?? 'Cái',
        systemQty: ln.systemQty,
        costPrice: ln.costPrice,
        countedQty: ln.countedQty,
      );
}

class PosStockCountEditorScreen extends StatefulWidget {
  const PosStockCountEditorScreen({super.key, this.countId});

  final String? countId;

  @override
  State<PosStockCountEditorScreen> createState() =>
      _PosStockCountEditorScreenState();
}

class _PosStockCountEditorScreenState extends State<PosStockCountEditorScreen> {
  final _api = ApiService();
  final _noteCtrl = TextEditingController();
  final _countNoCtrl = TextEditingController();
  final _moneyFmt = NumberFormat('#,##0', 'vi_VN');
  final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');

  bool _loading = true;
  String _savedNote = '';
  bool _saving = false;
  String? _countId;
  String _countNo = '';
  String _status = 'InProgress';
  _LineFilter _lineFilter = _LineFilter.all;
  final List<_CountLine> _lines = [];

  /// Kiểm mù: [_systemHidden] = máy chủ không trả tồn sổ / chênh lệch cho người này → ẩn cột + bộ lọc khớp / lệch.
  bool _isBlind = false;
  bool _systemHidden = false;
  String? _branchId;
  /// Phiếu trống chưa lưu lần nào: kiểm mù chọn lúc tạo, gửi khi tạo phiếu.
  bool _pendingBlind = false;

  // ---------- Quét liên tục (súng quét gõ phím + Enter) ----------
  final _scanCtrl = TextEditingController();
  final _scanFocus = FocusNode();
  /// Bật: quét xong mở ô nhập SL của dòng đó thay vì +1.
  bool _scanThenQty = false;
  final List<({String code, String batchId, DateTime at})> _scanQueue = [];
  bool _scanSending = false;
  String? _scanStatus;
  bool _scanStatusError = false;
  Timer? _scanRetry;
  static final _rand = Random();

  bool get _readOnly => _status != 'InProgress';

  @override
  void initState() {
    super.initState();
    _countId = widget.countId;
    _bootstrap();
  }

  @override
  void dispose() {
    _scanRetry?.cancel();
    _scanCtrl.dispose();
    _scanFocus.dispose();
    _noteCtrl.dispose();
    _countNoCtrl.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() => _loading = true);
    if (_countId != null && _countId!.isNotEmpty) {
      await _loadCount(_countId!);
    } else {
      // Phiếu mới: chọn phạm vi (tất cả / nhóm hàng / còn tồn / trống) + kiểm mù trước khi vào phiếu.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      final opts = await showPosStockCountCreateDialog(context, _api);
      if (!mounted) return;
      if (opts == null) {
        Navigator.pop(context);
        return;
      }
      _pendingBlind = opts.isBlind;
      _isBlind = opts.isBlind;
      if (!opts.isEmpty) {
        final res = await _api.createPosStockCount(opts.toJson());
        if (!mounted) return;
        if (res['isSuccess'] == true && res['data'] != null) {
          _applyCount(PosStockCount.fromJson(res['data'] as Map<String, dynamic>));
        } else {
          NotificationOverlayManager().showError(
              title: 'Không tạo được phiếu kiểm kho', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        }
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  /// [keepDirty]: giữ ô SL đã gõ mà chưa lưu (thêm / xóa dòng nạp lại cả phiếu — trước đây xóa trắng số vừa gõ).
  void _applyCount(PosStockCount c, {bool keepDirty = false}) {
    final dirty = <String, ({String text, DateTime? at})>{
      if (keepDirty)
        for (final l in _lines)
          if (l.countedCtrl.text.trim() != l.savedCounted) l.lineId: (text: l.countedCtrl.text, at: l.countedAt),
    };
    for (final l in _lines) {
      l.dispose();
    }
    _lines.clear();
    for (final ln in c.lines) {
      final line = _CountLine.fromApi(ln);
      final typed = dirty[line.lineId];
      if (typed != null) {
        line.countedAt = typed.at;
        line.countedCtrl.text = typed.text;
      }
      _lines.add(line);
    }
    _countId = c.id.isEmpty ? null : c.id;
    _countNo = c.countNo;
    _countNoCtrl.text = c.countNo;
    _status = c.status;
    _isBlind = c.isBlind;
    _systemHidden = c.systemHidden;
    _branchId = c.branchId;
    if (_systemHidden &&
        (_lineFilter == _LineFilter.matched || _lineFilter == _LineFilter.diff)) {
      _lineFilter = _LineFilter.all;
    }
    _noteCtrl.text = c.note ?? '';
    _savedNote = _noteCtrl.text;
  }

  bool get _isDirty =>
      !_loading &&
      !_readOnly &&
      (_noteCtrl.text != _savedNote ||
          _lines.any((l) => l.countedCtrl.text.trim() != l.savedCounted));

  /// Máy khác vừa đổi số đếm: nạp lại phiếu; dòng nào trên máy chủ vẫn như lúc mình nạp thì giữ số đang gõ, dòng bị máy
  /// khác đổi thì hiện số mới của máy chủ (người đếm kiểm lại rồi lưu).
  Future<void> _reloadKeepingUntouched() async {
    final id = _countId;
    if (id == null) return;
    final typed = <String, ({String text, double? base, DateTime? at})>{
      for (final l in _lines)
        if (l.countedCtrl.text.trim() != l.savedCounted) 
          l.lineId: (text: l.countedCtrl.text, base: l.serverCounted, at: l.countedAt),
    };
    final res = await _api.getPosStockCount(id);
    if (!mounted || res['isSuccess'] != true) return;
    setState(() {
      _applyCount(PosStockCount.fromJson(res['data'] as Map<String, dynamic>));
      for (final l in _lines) {
        final t = typed[l.lineId];
        if (t != null && l.serverCounted == t.base) {
          l.countedAt = t.at;
          l.countedCtrl.text = t.text;
        }
      }
    });
  }

  Future<void> _loadCount(String id) async {
    final res = await _api.getPosStockCount(id);
    if (!mounted || res['isSuccess'] != true) return;
    setState(() =>
        _applyCount(PosStockCount.fromJson(res['data'] as Map<String, dynamic>)));
  }

  Future<String?> _ensureCountId() async {
    if (_countId != null && _countId!.isNotEmpty) return _countId;
    final res = await _api.createPosStockCount({
      'note': _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
      if (_pendingBlind) 'isBlind': true,
    });
    if (res['isSuccess'] != true || res['data'] == null) {
      NotificationOverlayManager().showError(
          title: 'Không tạo được phiếu kiểm kho', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return null;
    }
    final c = PosStockCount.fromJson(res['data'] as Map<String, dynamic>);
    setState(() {
      _countId = c.id;
      _countNo = c.countNo;
      _countNoCtrl.text = c.countNo;
      _status = c.status;
      _isBlind = c.isBlind;
      _systemHidden = c.systemHidden;
      _branchId = c.branchId;
    });
    return c.id;
  }

  List<_CountLine> get _filteredLines {
    return switch (_lineFilter) {
      _LineFilter.matched when !_systemHidden => _lines.where((l) => l.isMatched).toList(),
      _LineFilter.diff when !_systemHidden => _lines.where((l) => l.hasDiff).toList(),
      _LineFilter.unchecked => _lines.where((l) => l.isUnchecked).toList(),
      _ => _lines,
    };
  }

  double get _totalActualQty =>
      _lines.fold(0.0, (a, l) => a + (l.countedQty ?? 0));

  String _fmtQty(double v) => _qtyFmt.format(v);

  /// [scanned]: quét mã / gõ đúng mã = đếm thêm 1 cái. Chọn từ danh sách tìm thì SL thực tế mặc định = tồn máy
  /// — trước đây đặt = 1 khiến tồn 42 thành lệch -41.
  /// Biến thể chỉ là ĐVT quy đổi (Thùng = 24): máy chủ đếm vào dòng hàng gốc → trả hệ số quy đổi.
  double? _unitOnlyRate(PosPurchaseLookupPick pick) {
    final vid = pick.variantId;
    if (vid == null) return null;
    for (final v in pick.product.variants ?? const []) {
      if (v.id == vid && variantIsBaseUnitOnly(v)) return parseVariantConversionRate(v.attributeJson);
    }
    return null;
  }

  Future<void> _onPickProduct(PosPurchaseLookupPick pick, {bool scanned = false}) async {
    if (_readOnly) return;
    // ĐVT quy đổi (Thùng) đếm vào dòng hàng gốc theo đơn vị cơ bản — khớp cách máy chủ gộp dòng.
    final unitRate = _unitOnlyRate(pick);
    final lineVariantId = unitRate != null ? null : pick.variantId;
    final double? rawAdd = (pick.qty != null && pick.qty! > 0)
        ? pick.qty!
        : (scanned ? 1.0 : null);
    final double? addQty = rawAdd == null ? null : rawAdd * (unitRate ?? 1);
    final countId = await _ensureCountId();
    if (countId == null || !mounted) return;

    final key = '${pick.product.id}:${lineVariantId ?? 'base'}';
    final existing = _lines.where((l) => '${l.productId}:${l.variantId ?? 'base'}' == key);
    if (existing.isNotEmpty) {
      final line = existing.first;
      if (addQty == null) {
        NotificationOverlayManager().showInfo(
          title: 'Đã có trong phiếu',
          message: tr('«${line.productName}» đã có — nhập SL thực tế ở dòng hàng'),
        );
        return;
      }
      final cur = line.countedQty ?? (scanned || _systemHidden ? 0.0 : line.systemQty);
      final next = cur + addQty;
      line.countedCtrl.text = PosQtyRules.formatInput(next);
      setState(() {});
      return;
    }

    final res = await _api.addPosStockCountLines(countId, [
      {
        'productId': pick.product.id,
        if (pick.variantId != null) 'variantId': pick.variantId,
      },
    ]);

    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] != null) {
      final known = {for (final l in _lines) l.lineId};
      _applyCount(PosStockCount.fromJson(res['data'] as Map<String, dynamic>), keepDirty: true);
      for (final line in _lines) {
        if (known.contains(line.lineId)) continue;
        if ('${line.productId}:${line.variantId ?? 'base'}' == key) {
          // Dòng máy khác vừa thêm (đã có số đếm) → cộng tiếp, không ghi đè.
          // Kiểm mù: không biết tồn sổ → để trống cho người đếm nhập.
          final qty = addQty == null
              ? (line.countedQty ?? (_systemHidden ? null : line.systemQty))
              : (line.countedQty ?? 0) + addQty;
          if (qty != null) line.countedCtrl.text = PosQtyRules.formatInput(qty);
          break;
        }
      }
      setState(() {});
    } else {
      NotificationOverlayManager().showError(
          title: 'Không thêm được hàng', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<void> _scanBarcode() async {
    if (_readOnly) return;
    final code = await scanBarcodeWithCamera(context);
    if (code == null || !mounted) return;
    final pick = await lookupOrPickPosProduct(context, _api, code);
    if (pick != null && mounted) await _onPickProduct(pick, scanned: true);
  }

  Future<void> _removeLine(_CountLine line) async {
    if (_readOnly || _countId == null) return;
    final res = await _api.removePosStockCountLine(_countId!, line.lineId);
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] != null) {
      _applyCount(PosStockCount.fromJson(res['data'] as Map<String, dynamic>), keepDirty: true);
      setState(() {});
    } else {
      NotificationOverlayManager().showError(
          title: 'Không xóa được dòng hàng', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  void _adjustCounted(_CountLine line, double delta) {
    final cur = line.countedQty ?? (_systemHidden ? 0.0 : line.systemQty);
    final next = (cur + delta).clamp(0.0, double.infinity);
    line.countedCtrl.text = PosQtyRules.formatInput(next);
    setState(() {});
  }

  Future<bool> _saveLinesAndNote() async {
    if ((_countId == null || _countId!.isEmpty) && _lines.isEmpty) {
      return false;
    }

    final countId = await _ensureCountId();
    if (countId == null) return false;

    // Chỉ gửi dòng đã sửa (khác số trên máy chủ) — gửi lại SL tuyệt đối của mọi dòng ghi đè số máy khác vừa quét.
    final dirtyLines = _lines
        .where((l) => l.countedCtrl.text.trim() != l.savedCounted && l.countedQty != null)
        .toList();
    if (dirtyLines.isNotEmpty) {
      final lineRes = await _api.updatePosStockCountLines(
        countId,
        dirtyLines.map((l) => l.toUpdateJson()).toList(),
      );
      if (lineRes['isSuccess'] != true) {
        if (lineRes['statusCode'] == 409) await _reloadKeepingUntouched();
        NotificationOverlayManager().showError(
            title: 'Không lưu được phiếu kiểm kho', message: lineRes['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
        return false;
      }
      _applyCount(
          PosStockCount.fromJson(lineRes['data'] as Map<String, dynamic>));
    }

    // Ghi chú không đổi thì khỏi gửi. Rớt mạng lúc cân bằng rồi bấm lại: phiếu đã chốt trên máy chủ, gửi ghi chú chỉ
    // nhận «Phiếu đã hoàn thành» và chặn luôn lệnh cân bằng gửi lại (lệnh đó trả kết quả lần trước).
    if (_noteCtrl.text == _savedNote) return true;
    final noteRes = await _api.updatePosStockCount(countId, {
      'note': _noteCtrl.text.trim(),
    });
    if (noteRes['isSuccess'] != true) {
      NotificationOverlayManager().showError(
          title: 'Không lưu được phiếu kiểm kho', message: noteRes['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
      return false;
    }
    _applyCount(PosStockCount.fromJson(noteRes['data'] as Map<String, dynamic>));
    return true;
  }

  Future<void> _saveDraft() async {
    if (_lines.isEmpty && (_countId == null || _countId!.isEmpty)) {
      NotificationOverlayManager().showWarning(
          title: 'Phiếu trống', message: tr('Thêm ít nhất một dòng hàng trước khi lưu'));
      return;
    }
    setState(() => _saving = true);
    final ok = await _saveLinesAndNote();
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      NotificationOverlayManager().showSuccess(
          title: 'Đã lưu phiếu tạm', message: _countNo);
    }
  }

  Future<void> _complete() async {
    if (_lines.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Phiếu trống', message: tr('Thêm ít nhất một dòng hàng'));
      return;
    }
    // Gửi hết mã quét liên tục còn chờ trước khi cân bằng.
    if (_scanQueue.isNotEmpty) {
      await _drainScanQueue();
      if (!mounted) return;
      if (_scanQueue.isNotEmpty) {
        NotificationOverlayManager().showError(
            title: 'Không hoàn thành được phiếu kiểm kho', message: tr('Chưa gửi hết mã đã quét lên máy chủ. Kiểm tra kết nối rồi thử lại.'));
        return;
      }
    }
    // Dòng chưa đếm: coi như khớp / bỏ khỏi phiếu / coi là 0 (máy chủ xử lý khi cân bằng).
    String? uncountedMode;
    final unchecked = _lines.where((l) => l.isUnchecked).length;
    if (unchecked > 0) {
      uncountedMode = await showPosStockCountUncountedDialog(context, unchecked);
      if (uncountedMode == null) return;
    }

    setState(() => _saving = true);
    final saved = await _saveLinesAndNote();
    if (!saved || !mounted) {
      setState(() => _saving = false);
      return;
    }

    final res = await _api.completePosStockCount(_countId!, uncounted: uncountedMode);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Completed',
      statusFallback: 'InProgress',
      completedLabel: 'Đã cân bằng kho',
    );
    if (result.ok) {
      NotificationOverlayManager().showSuccess(
        title: 'Đã cân bằng kho',
        message: result.successMessage(_countNo, completedLabel: 'Đã cân bằng kho'),
      );
      ScreenRefreshNotifier.refreshPosAfterStockChange();
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hoàn thành được phiếu kiểm kho',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  /// Bật / tắt kiểm mù (phiếu tạm; chỉ người xem được tồn sổ thấy công tắc).
  Future<void> _setBlind(bool value) async {
    if (_readOnly) return;
    if (_countId == null || _countId!.isEmpty) {
      setState(() {
        _pendingBlind = value;
        _isBlind = value;
      });
      return;
    }
    final res = await _api.updatePosStockCount(_countId!, {
      'note': _noteCtrl.text.trim(),
      'isBlind': value,
    });
    if (!mounted) return;
    if (res['isSuccess'] == true && res['data'] != null) {
      setState(() => _applyCount(PosStockCount.fromJson(res['data'] as Map<String, dynamic>),
          keepDirty: true));
    } else {
      NotificationOverlayManager().showError(
          title: 'Không đổi được kiểm mù', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  /// «Nhập từ Excel / Dán» — lưu số đang gõ trước để Đặt / Cộng thêm tính trên số đã lưu.
  Future<void> _importFromFile() async {
    if (_readOnly) return;
    final countId = await _ensureCountId();
    if (countId == null || !mounted) return;
    if (_isDirty) {
      setState(() => _saving = true);
      final ok = await _saveLinesAndNote();
      if (!mounted) return;
      setState(() => _saving = false);
      if (!ok) return;
    }
    final c = await importPosStockCountLinesFromFile(context, _api, countId, branchId: _branchId);
    if (c != null && mounted) setState(() => _applyCount(c));
  }

  Future<void> _exportExcel() async {
    if (_countId == null) return;
    if (_isDirty) {
      final ok = await _saveLinesAndNote();
      if (!ok || !mounted) return;
      setState(() {});
    }
    await exportPosStockCountExcel(_api, _countId!, _countNo);
  }

  String _newBatchId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_rand.nextInt(1 << 30).toRadixString(36)}';

  /// Ô quét liên tục: Enter = một lần quét. Chế độ +1 gửi lên máy chủ (cộng theo mã thùng / RFID như máy kiểm kho);
  /// chế độ «Quét xong nhập SL» tìm hàng rồi mở ô nhập SL của dòng đó.
  Future<void> _onScanSubmitted(String raw) async {
    final code = raw.trim();
    _scanCtrl.clear();
    _scanFocus.requestFocus();
    if (code.isEmpty || _readOnly) return;
    if (_scanThenQty) {
      final pick = await lookupOrPickPosProduct(context, _api, code);
      if (pick == null || !mounted) {
        _scanFocus.requestFocus();
        return;
      }
      await _onPickProduct(pick);
      if (!mounted) return;
      final rate = _unitOnlyRate(pick);
      final vid = rate != null ? null : pick.variantId;
      final match = _lines.where((l) => l.productId == pick.product.id && l.variantId == vid);
      if (match.isNotEmpty) await _askLineQty(match.first);
      if (mounted) _scanFocus.requestFocus();
      return;
    }
    _scanQueue.add((code: code, batchId: _newBatchId(), at: DateTime.now()));
    setState(() {});
    unawaited(_sendScans());
  }

  Future<void> _sendScans() async {
    if (_scanSending || _scanQueue.isEmpty || !mounted) return;
    _scanSending = true;
    try {
      final id = await _ensureCountId();
      if (id == null || !mounted) return;
      // Số gõ tay chưa lưu → lưu trước, máy chủ cộng tiếp trên số đó (không ghi đè phần vừa quét).
      if (_lines.any((l) => l.countedCtrl.text.trim() != l.savedCounted && l.countedQty != null)) {
        if (!await _saveLinesAndNote() || !mounted) return;
      }
      while (_scanQueue.isNotEmpty && mounted) {
        final item = _scanQueue.first;
        final res = await _api.scanPosStockCountCodes(id, [item.code],
            deviceName: 'POS',
            batchId: item.batchId,
            scannedAt: [item.at]);
        if (!mounted) return;
        if (res['isSuccess'] != true || res['data'] is! Map) {
          setState(() {
            _scanStatus = tr('Chưa gửi được ${_scanQueue.length} mã — ${res['message'] ?? 'mất mạng'}. Tự thử lại…');
            _scanStatusError = true;
          });
          _scanRetry?.cancel();
          _scanRetry = Timer(const Duration(seconds: 3), () => unawaited(_sendScans()));
          return;
        }
        final d = Map<String, dynamic>.from(res['data'] as Map);
        final count = d['count'] ?? d['Count'];
        final matches = (d['matches'] ?? d['Matches']) as List? ?? const [];
        final unknown = (d['unknown'] ?? d['Unknown']) as Map? ?? const {};
        final notTracked = (d['notTracked'] ?? d['NotTracked']) as Map? ?? const {};
        setState(() {
          _scanQueue.removeAt(0);
          if (count is Map) {
            _applyCount(PosStockCount.fromJson(Map<String, dynamic>.from(count)), keepDirty: true);
          }
          if (matches.isNotEmpty && matches.last is Map) {
            final m = matches.last as Map;
            _scanStatus = '+${_fmtQty(((m['added'] ?? m['Added']) as num? ?? 0).toDouble())} '
                '${m['productName'] ?? m['ProductName'] ?? ''} → '
                '${_fmtQty(((m['countedQty'] ?? m['CountedQty']) as num? ?? 0).toDouble())}';
            _scanStatusError = false;
          } else if (unknown.isNotEmpty) {
            _scanStatus = tr('Mã «${item.code}» không khớp hàng nào');
            _scanStatusError = true;
          } else if (notTracked.isNotEmpty) {
            _scanStatus = tr('Mã «${item.code}» là hàng không quản lý tồn — bỏ qua');
            _scanStatusError = true;
          }
        });
        if (unknown.isNotEmpty) {
          HapticFeedback.heavyImpact();
          SystemSound.play(SystemSoundType.alert);
        }
      }
    } finally {
      _scanSending = false;
    }
  }

  /// Gửi hết mã quét còn chờ (đợi lượt đang gửi xong).
  Future<void> _drainScanQueue() async {
    _scanRetry?.cancel();
    for (var i = 0; i < 200 && mounted && _scanQueue.isNotEmpty; i++) {
      if (_scanSending) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        continue;
      }
      final before = _scanQueue.length;
      await _sendScans();
      if (_scanQueue.length >= before) break;
    }
  }

  /// Hộp nhập nhanh SL của một dòng (sau khi quét ở chế độ «Quét xong nhập SL»). Enter = lưu vào dòng.
  Future<void> _askLineQty(_CountLine line) async {
    final ctrl = TextEditingController(text: line.countedCtrl.text);
    ctrl.selection = TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(trLabel(line.productName)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
          decoration: InputDecoration(
            labelText: tr('SL thực tế (${line.unitName})'),
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (t) => Navigator.pop(ctx, t),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Bỏ qua'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text), child: Text(tr('Ghi SL'))),
        ],
      ),
    );
    ctrl.dispose();
    if (v == null || !mounted) return;
    final q = PosQtyRules.parse(v.trim());
    if (v.trim().isEmpty || q == null || q < 0) return;
    setState(() => line.countedCtrl.text = PosQtyRules.formatInput(q));
  }

  Widget _scanBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Row(
        children: [
          SizedBox(
            width: 300,
            child: TextField(
              controller: _scanCtrl,
              focusNode: _scanFocus,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.qr_code_2, size: 20),
                hintText: tr(_scanThenQty ? 'Quét mã → nhập SL (Enter)' : 'Quét liên tục: mỗi lần quét +1 (Enter)'),
                border: const OutlineInputBorder(),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              ),
              onSubmitted: (v) => unawaited(_onScanSubmitted(v)),
            ),
          ),
          const SizedBox(width: 8),
          FilterChip(
            label: Text(tr('Quét xong nhập SL')),
            selected: _scanThenQty,
            onSelected: (v) {
              setState(() => _scanThenQty = v);
              _scanFocus.requestFocus();
            },
          ),
          const SizedBox(width: 12),
          if (_scanQueue.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(tr('Chờ gửi ${_scanQueue.length}'),
                  style: const TextStyle(fontSize: 12, color: Colors.orange)),
            ),
          Expanded(
            child: Text(
              _scanStatus ?? '',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _scanStatusError ? Colors.red.shade700 : SboxColors.okSwatch.shade700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _printCount() async {
    if (_countId == null) return;
    final saved = await _saveLinesAndNote();
    if (!saved || !mounted) return;
    final res = await _api.getPosStockCount(_countId!);
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] == null) {
      NotificationOverlayManager().showError(
          title: 'Không in được phiếu kiểm kho', message: tr('Không tải được phiếu để in'));
      return;
    }
    final count = PosStockCount.fromJson(res['data'] as Map<String, dynamic>);
    final auth = Provider.of<AuthProvider>(context, listen: false);
    await printPosStockCount(
      context: context,
      count: count,
      branchName: auth.currentUser?.department,
    );
  }

  Future<void> _deleteDraft() async {
    if (_countId == null || _countId!.isEmpty) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa phiếu')),
        content: Text(tr('Xóa hẳn phiếu $_countNo?')),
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
    final res = await _api.deletePosStockCount(_countId!);
    if (!mounted) return;
    final deleteResult = PosDocMutationResult.parseDelete(
      Map<String, dynamic>.from(res),
    );
    if (deleteResult.ok) {
      NotificationOverlayManager().showSuccess(title: 'Đã xóa', message: _countNo);
      if (mounted) Navigator.pop(context, true);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không xóa được phiếu kiểm kho',
        message: deleteResult.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Future<void> _voidCompleted() async {
    if (_countId == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Hủy phiếu kiểm kê')),
        content: Text(tr('Hủy phiếu $_countNo và hoàn tồn kho về trước khi cân bằng?')),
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
    final res = await _api.cancelPosStockCount(_countId!);
    if (!mounted) return;
    setState(() => _saving = false);
    final result = PosDocMutationResult.parse(
      Map<String, dynamic>.from(res),
      expectedStatus: 'Cancelled',
      statusFallback: 'InProgress',
      completedLabel: 'Đã cân bằng kho',
    );
    if (result.ok) {
      setState(() => _status = result.status);
      NotificationOverlayManager().showSuccess(
        title: 'Đã hủy',
        message: result.successMessage(_countNo,
            stockNote: 'Đã hoàn tồn kho', completedLabel: 'Đã cân bằng kho'),
      );
      await _loadCount(_countId!);
    } else {
      NotificationOverlayManager().showError(
        title: 'Không hủy được phiếu kiểm kho',
        message: result.errorMessage ?? res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
      );
    }
  }

  Widget _filterTab(_LineFilter f, String label) {
    final active = _lineFilter == f;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: TextButton(
        onPressed: () => setState(() => _lineFilter = f),
        style: TextButton.styleFrom(
          foregroundColor: active ? _blue : PosTheme.textSecondary,
          backgroundColor: active ? _blue.withOpacity(0.08) : null,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        ),
        child: Text(tr(label),
            style: TextStyle(
                fontSize: 12, fontWeight: active ? FontWeight.w600 : FontWeight.normal)),
      ),
    );
  }

  Widget _countedCell(_CountLine l) {
    if (_readOnly) {
      return Text(
          tr(l.countedQty != null ? _fmtQty(l.countedQty!) : '—'),
          style: const TextStyle(fontSize: 13));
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
          onPressed: () => _adjustCounted(l, -1),
        ),
        Expanded(
          child: TextField(
            controller: l.countedCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            // Số đếm không âm — dấu «-» làm tồn kho âm khi cân bằng.
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            textAlign: TextAlign.center,
            decoration: InputDecoration(
              isDense: true,
              border: OutlineInputBorder(),
              contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              hintText: tr('—'),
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
          onPressed: () => _adjustCounted(l, 1),
        ),
        if (l.variantId == null)
          PosUnitConvertButton(
            api: _api,
            compact: true,
            productId: l.productId,
            productName: l.productName,
            baseUnit: l.unitName,
            onQty: (v) {
              setState(() => l.countedCtrl.text = PosQtyRules.formatInput(v));
            },
          ),
      ],
    );
  }

  Widget _buildLinesTable() {
    final visible = _filteredLines;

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
          color: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            children: [
              _filterTab(_LineFilter.all, 'Tất cả (${_lines.length})'),
              if (!_systemHidden) ...[
                _filterTab(_LineFilter.matched,
                    'Khớp (${_lines.where((l) => l.isMatched).length})'),
                _filterTab(_LineFilter.diff,
                    'Lệch (${_lines.where((l) => l.hasDiff).length})'),
              ],
              _filterTab(_LineFilter.unchecked,
                  'Chưa kiểm (${_lines.where((l) => l.isUnchecked).length})'),
            ],
          ),
        ),
        Container(
          color: SboxColors.slate50,
          child: IntrinsicHeight(
            child: Row(
              children: [
                headerCell('STT', 1),
                headerCell('Mã', 2),
                headerCell('Tên', 4),
                headerCell('ĐVT', 1),
                if (!_systemHidden) headerCell('Tồn kho', 2),
                headerCell('Thực tế', 3),
                if (!_systemHidden) headerCell('SL lệch', 2),
                if (!_systemHidden) headerCell('Giá trị lệch', 2),
                if (!_readOnly) const SizedBox(width: 40),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Text(
                    tr(_lines.isEmpty ? 'Chưa có hàng trong phiếu' : 'Không có dòng phù hợp bộ lọc'),
                    style: TextStyle(color: SboxColors.slate600),
                  ),
                )
              : ListView.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, __) =>
                      Divider(height: 1, color: SboxColors.slate200),
                  itemBuilder: (_, i) {
                    final l = visible[i];
                    final idx = _lines.indexOf(l) + 1;
                    final diffColor = l.countedQty == null
                        ? PosTheme.textSecondary
                        : l.diffQty == 0
                            ? SboxColors.okSwatch.shade700
                            : l.diffQty > 0
                                ? SboxColors.okSwatch.shade700
                                : Colors.red.shade700;
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          dataCell(Text(tr('$idx'), style: const TextStyle(fontSize: 13)), 1),
                          dataCell(
                              Text(tr(l.productCode),
                                  style: const TextStyle(fontSize: 13, color: _blue)),
                              2),
                          dataCell(
                              Text(trLabel(l.productName),
                                  style: const TextStyle(
                                      fontSize: 13, fontWeight: FontWeight.w500)),
                              4),
                          dataCell(Text(trLabel(l.unitName), style: const TextStyle(fontSize: 13)), 1),
                          if (!_systemHidden)
                            dataCell(
                                Text(tr(_fmtQty(l.systemQty)),
                                    style: const TextStyle(fontSize: 13)),
                                2),
                          dataCell(_countedCell(l), 3),
                          if (!_systemHidden)
                          dataCell(
                              Text(
                                  tr(l.countedQty != null
                                      ? '${l.diffQty >= 0 ? '+' : ''}${_fmtQty(l.diffQty)}'
                                      : '—'),
                                  style: TextStyle(fontSize: 13, color: diffColor)),
                              2),
                          if (!_systemHidden)
                          dataCell(
                              Text(
                                  tr(l.countedQty != null
                                      ? '${_moneyFmt.format(l.diffValue)} đ'
                                      : '—'),
                                  style: TextStyle(fontSize: 13, color: diffColor)),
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

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    if (!perm.canEdit('PosStockCounts') && !perm.canEdit('PosProducts')) {
      return Scaffold(body: Center(child: Text(tr('Không có quyền kiểm kê kho'))));
    }

    return UnsavedChangesScope(
      isDirty: () => _isDirty,
      message: 'Phiếu kiểm kho có số đếm chưa lưu. Thoát sẽ mất các số vừa nhập.',
      child: Shortcuts(
      shortcuts: const {SingleActivator(LogicalKeyboardKey.f3): _CountSearchIntent()},
      child: Actions(
        actions: {
          _CountSearchIntent: CallbackAction<_CountSearchIntent>(onInvoke: (_) => null),
        },
        child: Scaffold(
          backgroundColor: HrmPageChrome.background,
          appBar: AppBar(
            backgroundColor: SboxColors.appBarBg(Colors.white),
            foregroundColor: SboxColors.appBarFg(PosTheme.textPrimary),
            elevation: 0,
            title: Row(
              children: [
                const Icon(Icons.inventory_outlined, color: _blue, size: 22),
                const SizedBox(width: 8),
                Text(tr(_countId == null ? 'Kiểm kê kho' : 'Kiểm kê · $_countNo')),
              ],
            ),
            actions: [
              if (!_readOnly)
                IconButton(
                  tooltip: tr('Nhập từ Excel / Dán'),
                  icon: const Icon(Icons.upload_file_outlined),
                  onPressed: _saving ? null : _importFromFile,
                ),
              if (_countId != null && _lines.isNotEmpty)
                IconButton(
                  tooltip: tr('Xuất Excel'),
                  icon: const Icon(Icons.file_download_outlined),
                  onPressed: _exportExcel,
                ),
              if (_countId != null && _lines.isNotEmpty)
                IconButton(
                  tooltip: tr('In phiếu'),
                  icon: const Icon(Icons.print_outlined),
                  onPressed: _printCount,
                ),
            ],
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
                                if (!_readOnly)
                                  Expanded(
                                    child: PosPurchaseProductSearchBar(
                                      api: _api,
                                      readOnly: _readOnly,
                                      hintText: tr('Tìm hàng hóa (F3)'),
                                      onPick: _onPickProduct,
                                      onBarcodePick: (p) => _onPickProduct(p, scanned: true),
                                    ),
                                  )
                                else
                                  Expanded(
                                    child: Text(tr('Chi tiết phiếu kiểm kê'),
                                        style: TextStyle(
                                            fontSize: 16, fontWeight: FontWeight.w600)),
                                  ),
                                IconButton(
                                  tooltip: tr('Quét mã vạch'),
                                  icon: const Icon(Icons.qr_code_scanner_outlined),
                                  onPressed: _readOnly ? null : _scanBarcode,
                                ),
                              ],
                            ),
                          ),
                          if (!_readOnly) _scanBar(),
                          Expanded(
                            child: _lines.isEmpty && _readOnly
                                ? Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.inventory_outlined,
                                            size: 48, color: SboxColors.slate400),
                                        const SizedBox(height: 12),
                                        Text(tr('Phiếu không có dòng hàng'),
                                            style: TextStyle(color: SboxColors.slate600)),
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
                            TextField(
                              controller: _countNoCtrl,
                              readOnly: true,
                              decoration: PosTheme.inputDecoration(
                                label: 'Mã KK',
                                hint: 'Mã phiếu tự động',
                              ),
                            ),
                            const SizedBox(height: 12),
                            InputDecorator(
                              decoration: PosTheme.inputDecoration(label: 'Trạng thái'),
                              child: stockCountStatusChip(_status),
                            ),
                            if (_systemHidden)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Row(
                                  children: [
                                    const Icon(Icons.visibility_off_outlined, size: 18, color: _blue),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        tr('Kiểm mù: không hiện tồn kho / chênh lệch — chỉ nhập số đếm'),
                                        style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            else if (!_readOnly || _isBlind)
                              // Cột bên phải là khung nền trắng: công tắc cần Material riêng, thiếu thì hiệu ứng
                              // bấm / di chuột bị nền che mất.
                              Material(
                                type: MaterialType.transparency,
                                child: SwitchListTile(
                                  value: _isBlind,
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(tr('Kiểm mù')),
                                  subtitle: Text(tr('Nhân viên đếm không thấy tồn kho, chênh lệch'),
                                      style: const TextStyle(fontSize: 12)),
                                  onChanged: _readOnly || _saving ? null : _setBlind,
                                ),
                              ),
                            const Divider(height: 24),
                            _totalRow('Tổng SL thực tế (${_lines.length})',
                                _fmtQty(_totalActualQty),
                                bold: true),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _noteCtrl,
                              readOnly: _readOnly,
                              maxLines: 3,
                              decoration: PosTheme.inputDecoration(label: 'Ghi chú'),
                            ),
                            if (!_readOnly) ...[
                              const SizedBox(height: 16),
                              OutlinedButton(
                                onPressed: _saving ? null : _saveDraft,
                                child: Text(tr(_saving ? '…' : 'Lưu tạm')),
                              ),
                              const SizedBox(height: 8),
                              FilledButton(
                                onPressed: _saving ? null : _complete,
                                style: FilledButton.styleFrom(backgroundColor: _blue),
                                child: Text(tr(_saving ? '…' : 'Hoàn thành')),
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

class _CountSearchIntent extends Intent {
  const _CountSearchIntent();
}
