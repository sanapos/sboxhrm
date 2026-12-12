import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../../utils/number_formatter.dart';
import '../notification_overlay.dart';
import 'pos_mobile_widgets.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
const _okColor = Color(0xFF16A34A);
const _warnColor = Color(0xFFD97706);
const _errColor = Color(0xFFDC2626);

/// «Nhập tồn đầu kỳ từ Excel»: chọn file → đọc thử (dryRun) → xem trước → nhập thật (tất cả hoặc không).
/// Trả true khi đã nhập xong (màn gọi tải lại danh sách hàng).
Future<bool> showPosOpeningStockImportDialog(BuildContext context, {String? branchId}) async {
  final mobile = posUseMobileList(context);
  Widget body(bool sheet) => _OpeningStockImportBody(branchId: branchId, sheet: sheet);
  bool? done;
  if (mobile) {
    done = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        final mq = MediaQuery.of(ctx);
        return Padding(
          padding: EdgeInsets.only(bottom: mq.viewInsets.bottom),
          child: SizedBox(height: mq.size.height * 0.94, child: body(true)),
        );
      },
    );
  } else {
    done = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final size = MediaQuery.sizeOf(ctx);
        return Dialog(
          insetPadding: const EdgeInsets.all(24),
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: SizedBox(
            width: 960,
            height: (size.height * 0.86).clamp(360.0, 820.0),
            child: body(false),
          ),
        );
      },
    );
  }
  return done == true;
}

class _OpeningStockImportBody extends StatefulWidget {
  const _OpeningStockImportBody({required this.sheet, this.branchId});

  final String? branchId;
  final bool sheet;

  @override
  State<_OpeningStockImportBody> createState() => _OpeningStockImportBodyState();
}

class _OpeningStockImportBodyState extends State<_OpeningStockImportBody> {
  final _api = ApiService();
  final _money = NumberFormat('#,##0', 'vi_VN');
  final _dateFmt = DateFormat('dd/MM/yyyy');

  String? _branchId;
  String? _fileName;
  List<int>? _bytes;
  bool _loading = false;
  bool _applying = false;
  bool _downloading = false;
  String? _error;
  Map<String, dynamic>? _preview;
  List<Map<String, dynamic>> _rows = const [];
  bool _skipErrors = false;

  BranchSession get _branches => BranchSession.instance;

  @override
  void initState() {
    super.initState();
    final b = widget.branchId;
    _branchId = (b != null && b.isNotEmpty && b != BranchSession.allId) ? b : _branches.writeBranchId;
  }

  int get _okCount => _asInt(_preview?['okCount']) ?? _rows.where((r) => r['ok'] == true).length;
  int get _errCount => _asInt(_preview?['errorCount']) ?? _rows.where((r) => r['ok'] != true).length;

  static int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  static double? _asNum(dynamic v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    return double.tryParse(v.toString());
  }

  String _branchName(String? id) {
    if (id == null) return '';
    for (final b in _branches.branches) {
      if (b.id == id) return b.name;
    }
    return '';
  }

  Future<void> _pickFile() async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'csv'],
        withData: true,
      );
    } catch (_) {
      if (mounted) setState(() => _error = tr('Không mở được hộp chọn file.'));
      return;
    }
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final file = picked.files.first;
    if (file.name.toLowerCase().endsWith('.xls')) {
      setState(() => _error =
          tr('Chưa đọc được file .xls. Mở bằng Excel, chọn Lưu thành (Save As) dạng .xlsx rồi chọn lại.'));
      return;
    }
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      setState(() => _error = tr('Không đọc được nội dung file.'));
      return;
    }
    _fileName = file.name;
    _bytes = bytes;
    await _dryRun();
  }

  Future<void> _dryRun() async {
    final bytes = _bytes;
    final name = _fileName;
    if (bytes == null || name == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await _api.importPosOpeningStock(bytes, name, branchId: _branchId, dryRun: true);
    if (!mounted) return;
    if (res['isSuccess'] != true || res['data'] is! Map) {
      setState(() {
        _loading = false;
        _preview = null;
        _rows = const [];
        _error = (res['message']?.toString().trim().isNotEmpty == true)
            ? res['message'].toString()
            : tr('Không đọc được file. Vui lòng kiểm tra theo file mẫu.');
      });
      return;
    }
    final data = Map<String, dynamic>.from(res['data'] as Map);
    final rows = <Map<String, dynamic>>[
      for (final r in (data['rows'] as List? ?? const []))
        if (r is Map) Map<String, dynamic>.from(r),
    ];
    setState(() {
      _loading = false;
      _preview = data;
      _rows = rows;
      _skipErrors = false;
    });
  }

  Future<void> _apply() async {
    final bytes = _bytes;
    final name = _fileName;
    if (bytes == null || name == null || _okCount == 0) return;
    if (_errCount > 0 && !_skipErrors) return;
    setState(() {
      _applying = true;
      _error = null;
    });
    final res = await _api.importPosOpeningStock(
      bytes,
      name,
      branchId: _branchId,
      dryRun: false,
      skipErrors: _skipErrors,
    );
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      setState(() {
        _applying = false;
        _error = (res['message']?.toString().trim().isNotEmpty == true)
            ? res['message'].toString()
            : tr('Nhập tồn đầu kỳ thất bại. Vui lòng thử lại.');
      });
      return;
    }
    final data = res['data'] is Map ? Map<String, dynamic>.from(res['data'] as Map) : const {};
    final applied = _asInt(data['okCount']) ?? _okCount;
    NotificationOverlayManager().showSuccess(
      title: tr('Nhập tồn đầu kỳ'),
      message: tr('Đã nhập tồn đầu kỳ cho $applied dòng hàng'),
    );
    Navigator.of(context).pop(true);
  }

  Future<void> _downloadTemplate() async {
    if (_downloading) return;
    setState(() => _downloading = true);
    try {
      final res = await _api.downloadPosOpeningStockTemplate();
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] is List) {
        final bytes = Uint8List.fromList(List<int>.from(res['data'] as List));
        await file_saver.saveFileBytes(bytes, 'Mau_ton_dau_ky.xlsx', _xlsxMime);
        NotificationOverlayManager()
            .showSuccess(title: tr('File mẫu'), message: tr('Đã tải file mẫu'));
      } else {
        NotificationOverlayManager().showError(
          title: tr('Tải file mẫu thất bại'),
          message: res['message']?.toString() ?? tr('Vui lòng thử lại'),
        );
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  // ── Giao diện ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final busy = _loading || _applying;
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.sheet)
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 8),
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: PosTheme.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          _header(),
          const Divider(height: 1),
          if (busy) const LinearProgressIndicator(minHeight: 2),
          _topBar(busy),
          _errorBox(),
          Expanded(child: _preview == null ? _emptyPane(busy) : _previewPane()),
          const Divider(height: 1),
          _footer(busy),
        ],
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, widget.sheet ? 8 : 14, 8, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              tr('Nhập tồn đầu kỳ từ Excel'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: PosTheme.textPrimary,
              ),
            ),
          ),
          TextButton.icon(
            onPressed: _downloading ? null : _downloadTemplate,
            icon: _downloading
                ? const SizedBox(
                    width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.download_outlined, size: 18),
            label: Text(tr('Tải file mẫu')),
          ),
          IconButton(
            tooltip: tr('Đóng'),
            onPressed: _applying ? null : () => Navigator.of(context).pop(false),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _topBar(bool busy) {
    final s = _branches;
    final multi = s.usesBranches && s.branches.length > 1;
    final branchLabel = _branchName(_branchId);
    final previewBranch = _preview?['branchName']?.toString();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (multi)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Text('${tr('Chi nhánh')}: ', style: const TextStyle(color: PosTheme.textSecondary)),
              DropdownButton<String>(
                value: s.branches.any((b) => b.id == _branchId) ? _branchId : null,
                hint: Text(tr('Chọn chi nhánh')),
                isDense: true,
                onChanged: busy
                    ? null
                    : (v) {
                        if (v == null || v == _branchId) return;
                        setState(() => _branchId = v);
                        if (_bytes != null) _dryRun();
                      },
                items: [
                  for (final b in s.branches)
                    DropdownMenuItem(value: b.id, child: Text(b.name)),
                ],
              ),
            ])
          else if ((previewBranch ?? branchLabel).isNotEmpty)
            Text(
              '${tr('Chi nhánh')}: ${previewBranch?.isNotEmpty == true ? previewBranch : branchLabel}',
              style: const TextStyle(color: PosTheme.textSecondary),
            ),
          OutlinedButton.icon(
            onPressed: busy ? null : _pickFile,
            icon: const Icon(Icons.folder_open, size: 18),
            label: Text(_fileName == null ? tr('Chọn file Excel') : tr('Chọn file khác')),
          ),
          if (_fileName != null)
            Text(_fileName!, style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  Widget _errorBox() {
    final msg = _error;
    if (msg == null) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: _errColor, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg, style: const TextStyle(color: Color(0xFF991B1B), fontSize: 13)),
          ),
        ],
      ),
    );
  }

  Widget _emptyPane(bool busy) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.inventory_2_outlined, size: 48, color: PosTheme.textSecondary),
            const SizedBox(height: 12),
            Text(
              busy
                  ? tr('Đang đọc file…')
                  : tr('Chọn file theo mẫu: Mã hàng, Biến thể, ĐVT, Số lượng, Giá vốn, Số lô, NSX, HSD. '
                      'Hệ thống đọc thử và cho xem trước trước khi ghi tồn kho.'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: PosTheme.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewPane() {
    final p = _preview!;
    final totalQty = _asNum(p['totalQty']) ?? 0;
    final totalValue = _asNum(p['totalValue']) ?? 0;
    final compact = widget.sheet || MediaQuery.sizeOf(context).width < 640;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              Text(tr('$_okCount hợp lệ'),
                  style: const TextStyle(color: _okColor, fontWeight: FontWeight.w600)),
              Text(tr('$_errCount lỗi'),
                  style: const TextStyle(color: _errColor, fontWeight: FontWeight.w600)),
              Text('${tr('Tổng SL')}: ${formatViQty(totalQty)}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Text('${tr('Tổng giá trị')}: ${_money.format(totalValue)}',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
        if (!compact) _tableHeader(),
        const Divider(height: 1),
        Expanded(
          child: _rows.isEmpty
              ? Center(
                  child: Text(tr('File không có dòng hàng nào'),
                      style: const TextStyle(color: PosTheme.textSecondary)))
              : ListView.builder(
                  itemCount: _rows.length,
                  itemBuilder: (ctx, i) =>
                      compact ? _compactRow(_rows[i]) : _tableRow(_rows[i]),
                ),
        ),
      ],
    );
  }

  static const _headStyle = TextStyle(
    fontSize: 12,
    fontWeight: FontWeight.w600,
    color: PosTheme.textSecondary,
  );

  Widget _tableHeader() {
    return Container(
      color: const Color(0xFFF4F5F7),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          SizedBox(width: 48, child: Text(tr('Dòng'), style: _headStyle)),
          SizedBox(width: 100, child: Text(tr('Mã hàng'), style: _headStyle)),
          Expanded(flex: 3, child: Text(tr('Tên hàng'), style: _headStyle)),
          SizedBox(width: 60, child: Text(tr('ĐVT'), style: _headStyle)),
          SizedBox(
              width: 70,
              child: Text(tr('Số lượng'), style: _headStyle, textAlign: TextAlign.right)),
          SizedBox(
              width: 90,
              child: Text(tr('Giá vốn'), style: _headStyle, textAlign: TextAlign.right)),
          const SizedBox(width: 12),
          SizedBox(width: 120, child: Text(tr('Lô / HSD'), style: _headStyle)),
          Expanded(flex: 2, child: Text(tr('Trạng thái'), style: _headStyle)),
        ],
      ),
    );
  }

  String _name(Map<String, dynamic> r) {
    final n = (r['productName'] ?? '').toString().trim();
    final v = (r['variantName'] ?? '').toString().trim();
    if (n.isEmpty && v.isEmpty) return '—';
    if (v.isEmpty) return n;
    if (n.isEmpty) return v;
    return '$n - $v';
  }

  String _lotText(Map<String, dynamic> r) {
    final parts = <String>[];
    final lot = (r['lotNo'] ?? '').toString().trim();
    if (lot.isNotEmpty) parts.add(lot);
    final exp = DateTime.tryParse((r['expiryDate'] ?? '').toString());
    if (exp != null) parts.add('${tr('HSD')} ${_dateFmt.format(exp)}');
    return parts.join(' · ');
  }

  Widget _status(Map<String, dynamic> r) {
    final ok = r['ok'] == true;
    final err = (r['error'] ?? '').toString().trim();
    final warn = (r['warning'] ?? '').toString().trim();
    if (!ok) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.cancel, color: _errColor, size: 16),
        const SizedBox(width: 4),
        Expanded(
          child: Text(err.isEmpty ? tr('Lỗi') : err,
              style: const TextStyle(color: _errColor, fontSize: 12)),
        ),
      ]);
    }
    if (warn.isNotEmpty) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.warning_amber_rounded, color: _warnColor, size: 16),
        const SizedBox(width: 4),
        Expanded(child: Text(warn, style: const TextStyle(color: _warnColor, fontSize: 12))),
      ]);
    }
    return const Align(
      alignment: Alignment.centerLeft,
      child: Icon(Icons.check_circle, color: _okColor, size: 16),
    );
  }

  Widget _tableRow(Map<String, dynamic> r) {
    const cell = TextStyle(fontSize: 13, color: PosTheme.textPrimary);
    final ok = r['ok'] == true;
    final cost = _asNum(r['unitCost']);
    return Container(
      decoration: BoxDecoration(
        color: ok ? null : const Color(0xFFFFF7F7),
        border: const Border(bottom: BorderSide(color: Color(0xFFEDF1F5))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          SizedBox(width: 48, child: Text('${r['row'] ?? ''}', style: cell)),
          SizedBox(
            width: 100,
            child: Text((r['productCode'] ?? r['code'] ?? '').toString(),
                style: cell, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          Expanded(
            flex: 3,
            child: Text(_name(r), style: cell, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          SizedBox(
            width: 60,
            child: Text((r['unitName'] ?? '').toString(),
                style: cell, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          SizedBox(
            width: 70,
            child: Text(formatViQty(_asNum(r['qty']) ?? 0),
                style: cell, textAlign: TextAlign.right),
          ),
          SizedBox(
            width: 90,
            child: Text(cost == null ? '' : _money.format(cost),
                style: cell, textAlign: TextAlign.right),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 120,
            child: Text(_lotText(r),
                style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ),
          Expanded(flex: 2, child: _status(r)),
        ],
      ),
    );
  }

  Widget _compactRow(Map<String, dynamic> r) {
    final ok = r['ok'] == true;
    final cost = _asNum(r['unitCost']);
    final qtyText = '${formatViQty(_asNum(r['qty']) ?? 0)} ${(r['unitName'] ?? '').toString()}'.trim();
    final costText = cost == null ? '' : ' × ${_money.format(cost)}';
    final lot = _lotText(r);
    return Container(
      decoration: BoxDecoration(
        color: ok ? null : const Color(0xFFFFF7F7),
        border: const Border(bottom: BorderSide(color: Color(0xFFEDF1F5))),
      ),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_name(r),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(
            '${tr('Dòng')} ${r['row'] ?? ''} · ${(r['productCode'] ?? r['code'] ?? '').toString()} · $qtyText$costText',
            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
          ),
          if (lot.isNotEmpty)
            Text(lot, style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
          const SizedBox(height: 4),
          _status(r),
        ],
      ),
    );
  }

  Widget _footer(bool busy) {
    final hasPreview = _preview != null;
    final canApply = hasPreview && !busy && _okCount > 0 && (_errCount == 0 || _skipErrors);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 16, 10),
        child: Row(
          children: [
            if (hasPreview && _errCount > 0)
              Flexible(
                child: InkWell(
                  onTap: busy || _okCount == 0
                      ? null
                      : () => setState(() => _skipErrors = !_skipErrors),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Checkbox(
                      value: _skipErrors,
                      onChanged: busy || _okCount == 0
                          ? null
                          : (v) => setState(() => _skipErrors = v == true),
                    ),
                    Flexible(
                      child: Text(tr('Bỏ qua $_errCount dòng lỗi'),
                          maxLines: 2, overflow: TextOverflow.ellipsis),
                    ),
                  ]),
                ),
              ),
            const Spacer(),
            TextButton(
              onPressed: _applying ? null : () => Navigator.of(context).pop(false),
              child: Text(tr('Hủy')),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: canApply ? _apply : null,
              child: _applying
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(tr('Nhập tồn đầu kỳ')),
            ),
          ],
        ),
      ),
    );
  }
}
