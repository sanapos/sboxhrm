import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pos_doc_line.dart';
import '../../services/api_service.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../../utils/number_formatter.dart';
import '../notification_overlay.dart';
import 'pos_mobile_widgets.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Số dòng tối đa mỗi lần đối chiếu (khớp giới hạn máy chủ).
const int kPosDocLineImportMax = 5000;

const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
const _okColor = Color(0xFF16A34A);
const _warnColor = Color(0xFFD97706);
const _errColor = Color(0xFFDC2626);

/// Hộp «Nhập hàng loạt» dòng hàng cho chứng từ kho: dán từ Excel hoặc chọn file → máy chủ đối chiếu
/// → xem trước, chọn dòng → trả về các dòng hợp lệ được tick (null = hủy).
///
/// [purpose]: purchase | purchase-return | count | issue | transfer.
/// Điện thoại / máy POS màn thấp (C20) mở dạng bảng dưới; máy lớn mở hộp giữa màn ~900 px.
Future<List<PosDocLineResolved>?> showPosDocLineImportSheet(
  BuildContext context, {
  required String purpose,
  String? branchId,
  String? supplierId,
  String title = '',
  String? issueKind,
}) {
  final heading = title.trim().isEmpty ? tr('Nhập hàng loạt') : title;
  final mobile = posUseMobileList(context);
  Widget body(bool sheet) => _PosDocLineImportBody(
        purpose: purpose,
        branchId: branchId,
        supplierId: supplierId,
        issueKind: issueKind,
        title: heading,
        sheet: sheet,
      );
  if (mobile) {
    return showModalBottomSheet<List<PosDocLineResolved>>(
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
  }
  return showDialog<List<PosDocLineResolved>>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) {
      final size = MediaQuery.sizeOf(ctx);
      return Dialog(
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        child: SizedBox(
          width: 900,
          height: (size.height * 0.86).clamp(360.0, 820.0),
          child: body(false),
        ),
      );
    },
  );
}

/// Kết quả tách văn bản dán: các dòng gửi máy chủ + số dòng bị bỏ (dòng tiêu đề).
class PosPastedDocLines {
  const PosPastedDocLines(this.lines, {this.skippedHeader = false});
  final List<Map<String, dynamic>> lines;
  final bool skippedHeader;
}

final _headerWords = RegExp(
  r'(số\s*lượng|so\s*luong|\bsl\b|\bmã\b|\bma\s*hang\b|mã\s*hàng|\bcode\b|\bqty\b|quantity|\bsku\b|đơn\s*giá|\bgiá\b|tên\s*hàng)',
  caseSensitive: false,
);

String _cleanCell(String s) {
  var t = s.trim();
  if (t.length >= 2 && t.startsWith('"') && t.endsWith('"')) {
    t = t.substring(1, t.length - 1).replaceAll('""', '"').trim();
  }
  return t;
}

bool _looksNumeric(String s) => RegExp(r'^[-+]?[\d.,\s]+(đ|₫|vnd)?$', caseSensitive: false).hasMatch(s.trim());

/// Số lượng kiểu VN («1,5» / «1.250,5»).
double? _parseQty(String s) {
  final t = s.trim();
  if (t.isEmpty) return null;
  return parseViDecimal(t);
}

/// Giá: «25.000» / «25,000» / «25000đ» → 25000; «12,5» → 12.5.
double? _parseMoney(String s) {
  var t = s.trim().replaceAll(RegExp(r'(đ|₫|vnd)$', caseSensitive: false), '').replaceAll(' ', '');
  if (t.isEmpty) return null;
  if (RegExp(r'^\d{1,3}(,\d{3})+$').hasMatch(t)) t = t.replaceAll(',', '');
  return parseViDecimal(t);
}

List<String> _splitCells(String line) {
  if (line.contains('\t')) return line.split('\t').map(_cleanCell).toList();
  if (line.contains(';')) return line.split(';').map(_cleanCell).toList();
  if (line.contains(',')) {
    // Dấu phẩy có thể là dấu thập phân VN («SP01 1,5») — chỉ tách khi ra 2–3 ô, ô đầu là một mã
    // (không chứa khoảng trắng) và không phải số.
    final parts = line.split(',').map(_cleanCell).toList();
    if (parts.length >= 2 &&
        parts.length <= 3 &&
        parts.first.isNotEmpty &&
        !parts.first.contains(RegExp(r'\s')) &&
        !_looksNumeric(parts.first)) {
      return parts;
    }
  }
  // Cách nhau bằng khoảng trắng: «SP01 5» / «SP01 5 25000».
  final ws = line.trim().split(RegExp(r'\s+'));
  if (ws.length >= 2 && ws.length <= 3 && ws.skip(1).every(_looksNumeric)) return ws;
  return [_cleanCell(line)];
}

/// Tách văn bản dán từ Excel: cột 1 mã hàng, cột 2 số lượng, cột 3 (tuỳ chọn) đơn giá.
/// Ô cách nhau bằng Tab (ưu tiên), dấu chấm phẩy, hoặc dấu phẩy. Dòng đầu là tiêu đề thì bỏ.
/// `row` = thứ tự dòng trong ô dán (từ 1).
PosPastedDocLines posDocLinesFromPastedText(String text) {
  final rawLines = text.split(RegExp(r'\r\n|\r|\n'));
  final out = <Map<String, dynamic>>[];
  var headerChecked = false;
  var skippedHeader = false;
  for (var i = 0; i < rawLines.length; i++) {
    final line = rawLines[i];
    if (line.trim().isEmpty) continue;
    final cells = _splitCells(line);
    if (cells.every((c) => c.isEmpty)) continue;
    if (!headerChecked) {
      headerChecked = true;
      final qtyCell = cells.length > 1 ? cells[1] : '';
      final isHeader = _headerWords.hasMatch(line) ||
          (qtyCell.isNotEmpty && _parseQty(qtyCell) == null);
      if (isHeader) {
        skippedHeader = true;
        continue;
      }
    }
    final code = cells.first;
    final qty = cells.length > 1 ? _parseQty(cells[1]) : null;
    final price = cells.length > 2 ? _parseMoney(cells[2]) : null;
    out.add({
      'row': i + 1,
      'code': code,
      if (qty != null) 'qty': qty,
      if (price != null) 'price': price,
    });
  }
  return PosPastedDocLines(out, skippedHeader: skippedHeader);
}

enum _LineFilter { all, error, warning }

class _PosDocLineImportBody extends StatefulWidget {
  const _PosDocLineImportBody({
    required this.purpose,
    required this.title,
    required this.sheet,
    this.branchId,
    this.supplierId,
    this.issueKind,
  });

  final String purpose;
  final String? branchId;
  final String? supplierId;
  final String? issueKind;
  final String title;
  final bool sheet;

  @override
  State<_PosDocLineImportBody> createState() => _PosDocLineImportBodyState();
}

class _PosDocLineImportBodyState extends State<_PosDocLineImportBody> {
  final _api = ApiService();
  final _pasteCtrl = TextEditingController();
  final _money = NumberFormat('#,##0.##', 'vi_VN');

  int _mode = 0; // 0 = dán, 1 = file
  bool _loading = false;
  bool _downloading = false;
  String? _error;
  String? _fileName;
  List<PosDocLineResolved>? _lines;
  final Set<int> _selected = {};
  _LineFilter _filter = _LineFilter.all;
  List<int> _visible = const [];
  int _validCount = 0;
  int _warnCount = 0;
  int _errCount = 0;

  bool get _showPrice => widget.purpose == 'purchase' || widget.purpose == 'purchase-return';

  @override
  void dispose() {
    _pasteCtrl.dispose();
    super.dispose();
  }

  void _setResult(Map<String, dynamic> res) {
    if (res['isSuccess'] != true) {
      setState(() {
        _loading = false;
        _error = res['message']?.toString().trim().isNotEmpty == true
            ? res['message'].toString()
            : tr('Không đối chiếu được dòng hàng. Vui lòng thử lại.');
      });
      return;
    }
    final lines = PosDocLineResolved.listFromData(res['data']);
    if (lines.isEmpty) {
      setState(() {
        _loading = false;
        _error = tr('Không có dòng hàng nào để nhập.');
      });
      return;
    }
    _selected
      ..clear()
      ..addAll([for (var i = 0; i < lines.length; i++) if (lines[i].ok) i]);
    var valid = 0, warn = 0, err = 0;
    for (final l in lines) {
      if (!l.ok) {
        err++;
      } else if (l.hasWarning) {
        warn++;
      } else {
        valid++;
      }
    }
    setState(() {
      _loading = false;
      _error = null;
      _lines = lines;
      _validCount = valid;
      _warnCount = warn;
      _errCount = err;
      _filter = _LineFilter.all;
      _visible = _computeVisible(lines, _LineFilter.all);
    });
  }

  List<int> _computeVisible(List<PosDocLineResolved> lines, _LineFilter f) {
    switch (f) {
      case _LineFilter.all:
        return List<int>.generate(lines.length, (i) => i);
      case _LineFilter.error:
        return [for (var i = 0; i < lines.length; i++) if (!lines[i].ok) i];
      case _LineFilter.warning:
        return [for (var i = 0; i < lines.length; i++) if (lines[i].ok && lines[i].hasWarning) i];
    }
  }

  Future<void> _resolvePasted() async {
    FocusScope.of(context).unfocus();
    final parsed = posDocLinesFromPastedText(_pasteCtrl.text);
    if (parsed.lines.isEmpty) {
      setState(() => _error = tr('Chưa có dòng nào. Dán cột Mã hàng (hoặc Tên hàng), Số lượng (và Đơn giá) từ Excel.'));
      return;
    }
    if (parsed.lines.length > kPosDocLineImportMax) {
      setState(() => _error = tr('Tối đa $kPosDocLineImportMax dòng mỗi lần (đang có ${parsed.lines.length} dòng).'));
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await _api.resolvePosDocLines(
      widget.purpose,
      parsed.lines,
      branchId: widget.branchId,
      supplierId: widget.supplierId,
      issueKind: widget.issueKind,
    );
    if (!mounted) return;
    _setResult(res);
  }

  Future<void> _pickFile() async {
    FilePickerResult? picked;
    try {
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['xlsx', 'csv'],
        withData: true,
      );
    } catch (e) {
      if (mounted) setState(() => _error = tr('Không mở được hộp chọn file.'));
      return;
    }
    if (picked == null || picked.files.isEmpty || !mounted) return;
    final file = picked.files.first;
    final lower = file.name.toLowerCase();
    if (lower.endsWith('.xls')) {
      setState(() => _error =
          tr('Chưa đọc được file .xls. Mở bằng Excel, chọn Lưu thành (Save As) dạng .xlsx rồi chọn lại.'));
      return;
    }
    final bytes = file.bytes;
    if (bytes == null || bytes.isEmpty) {
      setState(() => _error = tr('Không đọc được nội dung file.'));
      return;
    }
    setState(() {
      _fileName = file.name;
      _loading = true;
      _error = null;
    });
    final res = await _api.parsePosDocLinesExcel(
      widget.purpose,
      bytes,
      file.name,
      branchId: widget.branchId,
      supplierId: widget.supplierId,
      issueKind: widget.issueKind,
    );
    if (!mounted) return;
    _setResult(res);
  }

  Future<void> _downloadTemplate() async {
    if (_downloading) return;
    setState(() => _downloading = true);
    try {
      final res = await _api.downloadPosDocLineTemplate(widget.purpose);
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] is List) {
        final bytes = Uint8List.fromList(List<int>.from(res['data'] as List));
        await file_saver.saveFileBytes(bytes, 'Mau_nhap_${widget.purpose}.xlsx', _xlsxMime);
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

  void _toggleAll(bool select) {
    final lines = _lines;
    if (lines == null) return;
    setState(() {
      if (select) {
        _selected.addAll([for (var i = 0; i < lines.length; i++) if (lines[i].ok) i]);
      } else {
        _selected.clear();
      }
    });
  }

  void _submit() {
    final lines = _lines;
    if (lines == null) return;
    final out = [
      for (var i = 0; i < lines.length; i++)
        if (lines[i].ok && _selected.contains(i)) lines[i],
    ];
    if (out.isEmpty) return;
    Navigator.of(context).pop(out);
  }

  // ── Giao diện ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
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
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: lines == null ? _inputPane() : _previewPane(lines)),
          const Divider(height: 1),
          _footer(lines),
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
              widget.title,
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
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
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

  Widget _inputPane() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                label: Text(tr('Dán từ Excel')),
                avatar: const Icon(Icons.content_paste, size: 16),
                selected: _mode == 0,
                onSelected: _loading ? null : (_) => setState(() => _mode = 0),
              ),
              ChoiceChip(
                label: Text(tr('Chọn file')),
                avatar: const Icon(Icons.upload_file, size: 16),
                selected: _mode == 1,
                onSelected: _loading ? null : (_) => setState(() => _mode = 1),
              ),
            ],
          ),
        ),
        _errorBox(),
        Expanded(child: _mode == 0 ? _pastePane() : _filePane()),
      ],
    );
  }

  Widget _pastePane() {
    final hint = _showPrice
        ? tr('Mỗi dòng: Mã hàng  [Tab]  Số lượng  [Tab]  Đơn giá\nVí dụ:\nSP001\t10\t25000\nSP002\t2,5\t120000')
        : tr('Mỗi dòng: Mã hàng  [Tab]  Số lượng\nVí dụ:\nSP001\t10\nSP002\t2,5');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            tr('Bôi đen các cột trong Excel (Mã hàng hoặc Tên hàng, Số lượng${_showPrice ? ', Đơn giá' : ''}), sao chép rồi dán vào ô dưới. Dòng tiêu đề tự bỏ qua.'),
            style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: TextField(
              controller: _pasteCtrl,
              enabled: !_loading,
              maxLines: null,
              expands: true,
              keyboardType: TextInputType.multiline,
              textAlignVertical: TextAlignVertical.top,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              decoration: InputDecoration(
                hintText: hint,
                hintMaxLines: 6,
                border: const OutlineInputBorder(),
                isDense: true,
                contentPadding: const EdgeInsets.all(10),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _filePane() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.table_view_outlined, size: 48, color: PosTheme.textSecondary),
            const SizedBox(height: 12),
            Text(
              tr('Chọn file Excel (.xlsx) hoặc .csv theo file mẫu.'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: PosTheme.textSecondary),
            ),
            if (_fileName != null) ...[
              const SizedBox(height: 8),
              Text(_fileName!, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _loading ? null : _pickFile,
              icon: const Icon(Icons.folder_open),
              label: Text(_fileName == null ? tr('Chọn file') : tr('Chọn file khác')),
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewPane(List<PosDocLineResolved> lines) {
    final okTotal = _validCount + _warnCount;
    final selectedCount = _selected.length;
    final allSelected = okTotal > 0 && selectedCount == okTotal;
    final compact = widget.sheet || MediaQuery.sizeOf(context).width < 640;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Text.rich(
            TextSpan(children: [
              TextSpan(
                text: tr('$_validCount hợp lệ'),
                style: const TextStyle(color: _okColor, fontWeight: FontWeight.w600),
              ),
              const TextSpan(text: ' · '),
              TextSpan(
                text: tr('$_warnCount cảnh báo'),
                style: const TextStyle(color: _warnColor, fontWeight: FontWeight.w600),
              ),
              const TextSpan(text: ' · '),
              TextSpan(
                text: tr('$_errCount lỗi'),
                style: const TextStyle(color: _errColor, fontWeight: FontWeight.w600),
              ),
            ]),
            style: const TextStyle(fontSize: 14),
          ),
        ),
        _errorBox(),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 4, 16, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              InkWell(
                onTap: okTotal == 0 ? null : () => _toggleAll(!allSelected),
                borderRadius: BorderRadius.circular(6),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Checkbox(
                    value: allSelected ? true : (selectedCount == 0 ? false : null),
                    tristate: true,
                    onChanged: okTotal == 0 ? null : (_) => _toggleAll(!allSelected),
                  ),
                  Text(tr('Chọn tất cả')),
                  const SizedBox(width: 4),
                ]),
              ),
              _filterChip(_LineFilter.all, tr('Tất cả (${lines.length})')),
              if (_errCount > 0) _filterChip(_LineFilter.error, tr('Lỗi ($_errCount)')),
              if (_warnCount > 0) _filterChip(_LineFilter.warning, tr('Cảnh báo ($_warnCount)')),
            ],
          ),
        ),
        if (!compact) _tableHeader(),
        const Divider(height: 1),
        Expanded(
          child: _visible.isEmpty
              ? Center(
                  child: Text(tr('Không có dòng nào'),
                      style: const TextStyle(color: PosTheme.textSecondary)))
              : ListView.builder(
                  itemCount: _visible.length,
                  itemBuilder: (ctx, i) {
                    final idx = _visible[i];
                    return compact
                        ? _compactRow(idx, lines[idx])
                        : _tableRow(idx, lines[idx]);
                  },
                ),
        ),
      ],
    );
  }

  Widget _filterChip(_LineFilter f, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _filter == f,
      visualDensity: VisualDensity.compact,
      onSelected: (_) {
        final lines = _lines;
        if (lines == null) return;
        setState(() {
          _filter = f;
          _visible = _computeVisible(lines, f);
        });
      },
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
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: Row(
        children: [
          const SizedBox(width: 40),
          SizedBox(width: 48, child: Text(tr('Dòng'), style: _headStyle)),
          SizedBox(width: 110, child: Text(tr('Mã hàng'), style: _headStyle)),
          Expanded(flex: 3, child: Text(tr('Tên hàng'), style: _headStyle)),
          SizedBox(width: 70, child: Text(tr('ĐVT'), style: _headStyle)),
          SizedBox(
              width: 80,
              child: Text(tr('Số lượng'), style: _headStyle, textAlign: TextAlign.right)),
          if (_showPrice)
            SizedBox(
                width: 100,
                child: Text(tr('Đơn giá'), style: _headStyle, textAlign: TextAlign.right)),
          const SizedBox(width: 12),
          Expanded(flex: 2, child: Text(tr('Trạng thái'), style: _headStyle)),
        ],
      ),
    );
  }

  Widget _checkbox(int idx, PosDocLineResolved l) {
    return SizedBox(
      width: 40,
      child: Checkbox(
        value: l.ok && _selected.contains(idx),
        onChanged: l.ok
            ? (v) => setState(() {
                  if (v == true) {
                    _selected.add(idx);
                  } else {
                    _selected.remove(idx);
                  }
                })
            : null,
      ),
    );
  }

  Widget _status(PosDocLineResolved l) {
    if (!l.ok) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.cancel, color: _errColor, size: 16),
        const SizedBox(width: 4),
        Expanded(
          child: Text(l.error ?? tr('Lỗi'),
              style: const TextStyle(color: _errColor, fontSize: 12)),
        ),
      ]);
    }
    if (l.hasWarning) {
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.warning_amber_rounded, color: _warnColor, size: 16),
        const SizedBox(width: 4),
        Expanded(
          child: Text(l.warning!, style: const TextStyle(color: _warnColor, fontSize: 12)),
        ),
      ]);
    }
    return const Align(
      alignment: Alignment.centerLeft,
      child: Icon(Icons.check_circle, color: _okColor, size: 16),
    );
  }

  String _name(PosDocLineResolved l) {
    final n = l.displayName;
    return n.isEmpty ? '—' : n;
  }

  Widget _tableRow(int idx, PosDocLineResolved l) {
    const cell = TextStyle(fontSize: 13, color: PosTheme.textPrimary);
    return Container(
      decoration: BoxDecoration(
        color: l.ok ? null : const Color(0xFFFFF7F7),
        border: const Border(bottom: BorderSide(color: Color(0xFFEDF1F5))),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _checkbox(idx, l),
          SizedBox(width: 48, child: Text('${l.row}', style: cell)),
          SizedBox(
            width: 110,
            child: Text(l.productCode ?? l.code,
                style: cell, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          Expanded(
            flex: 3,
            child: Text(_name(l), style: cell, maxLines: 2, overflow: TextOverflow.ellipsis),
          ),
          SizedBox(
            width: 70,
            child: Text(l.unitName, style: cell, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          SizedBox(
            width: 80,
            child: Text(formatViQty(l.qty), style: cell, textAlign: TextAlign.right),
          ),
          if (_showPrice)
            SizedBox(
              width: 100,
              child: Text(l.price == null ? '' : _money.format(l.price),
                  style: cell, textAlign: TextAlign.right),
            ),
          const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: _status(l),
            ),
          ),
        ],
      ),
    );
  }

  Widget _compactRow(int idx, PosDocLineResolved l) {
    final qtyText = '${formatViQty(l.qty)} ${l.unitName}'.trim();
    final priceText = _showPrice && l.price != null ? ' × ${_money.format(l.price)}' : '';
    return Container(
      decoration: BoxDecoration(
        color: l.ok ? null : const Color(0xFFFFF7F7),
        border: const Border(bottom: BorderSide(color: Color(0xFFEDF1F5))),
      ),
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _checkbox(idx, l),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 6),
                Text(
                  _name(l),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  '${tr('Dòng')} ${l.row} · ${l.productCode ?? l.code} · $qtyText$priceText',
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
                if (!l.ok || l.hasWarning) ...[
                  const SizedBox(height: 4),
                  _status(l),
                ],
              ],
            ),
          ),
          if (l.ok && !l.hasWarning)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Icon(Icons.check_circle, color: _okColor, size: 18),
            ),
        ],
      ),
    );
  }

  Widget _footer(List<PosDocLineResolved>? lines) {
    final n = _selected.length;
    final buttons = <Widget>[
      if (lines != null)
        TextButton.icon(
          onPressed: _loading
              ? null
              : () => setState(() {
                    _lines = null;
                    _selected.clear();
                    _visible = const [];
                    _error = null;
                  }),
          icon: const Icon(Icons.arrow_back, size: 18),
          label: Text(tr('Nhập lại')),
        ),
      const Spacer(),
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(tr('Hủy')),
      ),
      const SizedBox(width: 8),
      if (lines == null)
        FilledButton(
          onPressed: _loading || _mode != 0 ? null : _resolvePasted,
          child: Text(tr('Kiểm tra')),
        )
      else
        FilledButton(
          onPressed: _loading || n == 0 ? null : _submit,
          child: Text(tr('Thêm $n dòng')),
        ),
    ];
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 16, 10),
        child: Row(children: buttons),
      ),
    );
  }
}
