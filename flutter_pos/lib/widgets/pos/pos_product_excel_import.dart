import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_product.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../notification_overlay.dart';
import 'pos_theme.dart';

/// Nhập hàng hóa từ Excel / CSV: chọn tệp → xem trước (máy chủ chạy thử rồi hoàn tác) → bấm Nhập mới ghi thật.
///
/// Trước 26/12/2026 chọn tệp là ghi luôn, trong lúc chờ màn hình đứng yên, kết quả sai chỉ biết khi mở lại danh sách.
/// Trả `true` nếu đã nhập.
Future<bool> showPosProductExcelImport(
  BuildContext context,
  ApiService api, {
  PosProductType? forceProductType,
}) async {
  final file = await pickPosProductExcel();
  if (file == null || !context.mounted) return false;
  final done = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PosProductExcelImportPage(
        file: file,
        forceProductType: forceProductType,
        send: (f, {required preview}) => api.importPosProductsExcelFile(
          f.bytes,
          f.name,
          forceProductType: forceProductType,
          preview: preview,
        ),
      ),
    ),
  );
  return done == true;
}

typedef PosExcelFile = ({Uint8List bytes, String name});

Future<PosExcelFile?> pickPosProductExcel() async {
  final res = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    // .xls (Excel 97-2003) máy chủ không đọc được — nhận .xlsx hoặc .csv.
    allowedExtensions: const ['xlsx', 'csv'],
    withData: true,
  );
  if (res == null || res.files.isEmpty) {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      // Android 7–8 giấu bộ nhớ máy: «Bản tải xuống» trống dù đã chép file vào.
      NotificationOverlayManager().showInfo(
        title: tr('Chưa chọn file'),
        message: tr('Không thấy file? Ở màn chọn file, bấm nút menu góc trên bên phải › «Hiển thị bộ nhớ trong», rồi mở tên máy hoặc USB ở cột trái.'),
      );
    }
    return null;
  }
  final f = res.files.first;
  if (f.name.toLowerCase().endsWith('.xls')) {
    NotificationOverlayManager().showError(
      title: tr('Chưa đọc được file .xls'),
      message: tr('Mở file bằng Excel, chọn Lưu thành (Save As) dạng .xlsx rồi chọn lại.'),
    );
    return null;
  }
  final bytes = f.bytes;
  if (bytes == null) {
    NotificationOverlayManager().showError(title: tr('Không đọc được file'), message: tr('Chọn lại file hoặc chép file về máy rồi thử lại.'));
    return null;
  }
  return (bytes: bytes, name: f.name);
}

typedef PosExcelImportSend = Future<Map<String, dynamic>> Function(PosExcelFile file, {required bool preview});

enum _Step { reading, preview, importing, done, failed }

class PosProductExcelImportPage extends StatefulWidget {
  const PosProductExcelImportPage({super.key, required this.file, required this.send, this.forceProductType, this.pick});

  final PosExcelFile file;
  final PosExcelImportSend send;
  final PosProductType? forceProductType;

  /// Chọn tệp khác — thay được khi kiểm thử.
  final Future<PosExcelFile?> Function()? pick;

  @override
  State<PosProductExcelImportPage> createState() => _PosProductExcelImportPageState();
}

class _PosProductExcelImportPageState extends State<PosProductExcelImportPage> {
  late PosExcelFile _file = widget.file;
  _Step _step = _Step.reading;
  Map<String, dynamic> _data = const {};
  String? _error;
  bool _imported = false;

  /// Máy chủ bản cũ chưa có xem trước → hỏi rồi nhập thẳng như trước.
  bool _noPreview = false;
  final _money = NumberFormat('#,##0.##', 'vi_VN');

  @override
  void initState() {
    super.initState();
    _preview();
  }

  Future<void> _preview() async {
    setState(() {
      _step = _Step.reading;
      _error = null;
      _data = const {};
      _noPreview = false;
    });
    final res = await widget.send(_file, preview: true);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() {
        _data = Map<String, dynamic>.from(res['data'] as Map? ?? const {});
        _step = _Step.preview;
      });
    } else if (res['statusCode'] == 404 || res['statusCode'] == 405) {
      setState(() {
        _noPreview = true;
        _step = _Step.preview;
      });
    } else {
      setState(() {
        _error = tr('${res['message'] ?? 'Không đọc được file'}');
        _step = _Step.failed;
      });
    }
  }

  Future<void> _import() async {
    if (_step != _Step.preview) return;
    setState(() => _step = _Step.importing);
    final res = await widget.send(_file, preview: false);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      setState(() {
        final rows = _data['rows'];
        _data = Map<String, dynamic>.from(res['data'] as Map? ?? const {});
        if ((_data['rows'] as List? ?? const []).isEmpty && rows != null) _data['rows'] = rows;
        _imported = true;
        _step = _Step.done;
      });
    } else {
      setState(() => _step = _Step.preview);
      NotificationOverlayManager().showError(title: tr('Không nhập được file'), message: tr('${res['message'] ?? 'Không nhập được file'}'));
    }
  }

  Future<void> _pickOther() async {
    final f = await (widget.pick ?? pickPosProductExcel)();
    if (f == null || !mounted) return;
    _file = f;
    await _preview();
  }

  int _n(String key) => (_data[key] as num?)?.toInt() ?? 0;
  List<String> _strings(String key) => ((_data[key] as List?) ?? const []).map((e) => '$e').toList();

  bool get _busy => _step == _Step.reading || _step == _Step.importing;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Đang ghi thì không cho thoát giữa chừng: thoát không dừng được máy chủ, chỉ làm mất kết quả.
      canPop: _step != _Step.importing && !_imported,
      // Flutter 3.22 (bản Android 6) chưa có onPopInvokedWithResult.
      onPopInvoked: (didPop) {
        if (!didPop && _imported) Navigator.of(context).pop(true);
      },
      child: Scaffold(
        backgroundColor: PosTheme.background,
        appBar: AppBar(
          title: Text(tr(_imported ? 'Kết quả nhập Excel' : 'Nhập hàng từ Excel')),
        ),
        body: SafeArea(child: _busy ? _busyBody() : (_step == _Step.failed ? _failedBody() : _listBody())),
        bottomNavigationBar: _busy ? null : _actions(),
      ),
    );
  }

  Widget _busyBody() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 36, height: 36, child: CircularProgressIndicator(strokeWidth: 3)),
            const SizedBox(height: 16),
            Text(tr(_step == _Step.importing ? 'Đang nhập hàng…' : 'Đang đọc file…'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(_file.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: PosTheme.textSecondary)),
            const SizedBox(height: 8),
            Text(tr('File nhiều nghìn dòng mất khoảng nửa phút.'),
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
          ]),
        ),
      );

  Widget _failedBody() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 40, color: SboxColors.danger),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Text(_error ?? '', textAlign: TextAlign.center, style: const TextStyle(fontSize: 15)),
            ),
          ]),
        ),
      );

  Widget _listBody() {
    final errors = _strings('errors');
    final warnings = _strings('warnings');
    final rows = ((_data['rows'] as List?) ?? const []).whereType<Map>().toList();
    final applied = _n('created') + _n('updated');
    final byType = ((_data['byType'] as List?) ?? const []).whereType<Map>().map((e) => '${trLabel('${e['name']}')} ${e['count']}').join(' · ');
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 760;
      final pad = EdgeInsets.symmetric(horizontal: wide ? 20 : 12);
      return CustomScrollView(slivers: [
        SliverPadding(
          padding: pad.copyWith(top: 12),
          sliver: SliverList.list(children: [
            Text(_file.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: PosTheme.textSecondary)),
            const SizedBox(height: 8),
            if (_noPreview)
              _box(SboxColors.warningSoft, SboxColors.warningText, Icons.info_outline, tr('Máy chủ chưa hỗ trợ xem trước'),
                  [tr('Bấm «Nhập» để nhập thẳng file này.')])
            else
              Wrap(spacing: 8, runSpacing: 8, children: [
                _stat(tr('Tạo mới'), _n('created'), SboxColors.successText),
                _stat(tr('Cập nhật'), _n('updated'), PosTheme.kiotBlue),
                if (_n('variantsApplied') > 0) _stat(tr('Biến thể'), _n('variantsApplied'), PosTheme.textPrimary),
                if (_n('unitsApplied') > 0) _stat(tr('Đơn vị'), _n('unitsApplied'), PosTheme.textPrimary),
                if (_n('comboLinesApplied') > 0) _stat(tr('Thành phần combo'), _n('comboLinesApplied'), PosTheme.textPrimary),
                if (_n('renamed') > 0) _stat(tr('Đổi mã'), _n('renamed'), PosTheme.textPrimary),
                if (errors.isNotEmpty) _stat(tr('Dòng lỗi'), errors.length, SboxColors.dangerText),
              ]),
            if (byType.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(byType, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
            if (widget.forceProductType != null) ...[
              const SizedBox(height: 8),
              Text(tr('Mọi dòng trong file được nhập thành loại «${posProductTypeLabel(widget.forceProductType!)}».'),
                  style: const TextStyle(color: SboxColors.warningText)),
            ],
            if (errors.isNotEmpty) ...[
              const SizedBox(height: 10),
              _box(SboxColors.dangerSoft, SboxColors.dangerText, Icons.error_outline, tr('${errors.length} dòng không nhập được'), errors),
            ],
            if (warnings.isNotEmpty) ...[
              const SizedBox(height: 10),
              _box(SboxColors.warningSoft, SboxColors.warningText, Icons.warning_amber_rounded, tr('Cần xem lại (${warnings.length})'), warnings),
            ],
            if (rows.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(rows.length < applied ? tr('${rows.length} dòng đầu trong $applied hàng') : tr('${rows.length} hàng'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
            ],
          ]),
        ),
        SliverPadding(
          padding: pad.copyWith(bottom: 16),
          sliver: SliverList.builder(
            itemCount: rows.length,
            itemBuilder: (_, i) => _row(rows[i], wide, i),
          ),
        ),
      ]);
    });
  }

  Widget _stat(String label, int value, Color color) => Container(
        constraints: const BoxConstraints(minWidth: 92),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: PosTheme.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_money.format(value), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color)),
          Text(label, style: const TextStyle(fontSize: 13, color: PosTheme.textSecondary)),
        ]),
      );

  Widget _box(Color bg, Color fg, IconData icon, String title, List<String> lines) {
    const max = 60;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 20, color: fg),
          const SizedBox(width: 8),
          Expanded(child: Text(title, style: TextStyle(fontWeight: FontWeight.w700, color: fg))),
        ]),
        const SizedBox(height: 4),
        SelectableText(
          lines.take(max).map((e) => '• $e').join('\n') + (lines.length > max ? '\n${tr('… và ${lines.length - max} mục nữa')}' : ''),
          style: TextStyle(fontSize: 14, height: 1.4, color: fg),
        ),
      ]),
    );
  }

  Widget _row(Map r, bool wide, int i) {
    final isNew = r['action'] == 'new';
    final price = (r['basePrice'] as num?) ?? 0;
    final qty = (r['onHandQty'] as num?) ?? 0;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isNew ? SboxColors.successSoft : PosTheme.kiotBlueLight,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(tr(isNew ? 'Mới' : 'Sửa'),
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: isNew ? SboxColors.successText : PosTheme.kiotBlue)),
    );
    final name = Text('${r['name'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600));
    final sub = [
      '${r['code'] ?? ''}',
      if ('${r['category'] ?? ''}'.isNotEmpty) '${r['category']}',
      tr('${r['type'] ?? ''}'),
      '${r['billing'] ?? ''}',
    ].where((e) => e.isNotEmpty).join(' · ');
    const muted = TextStyle(fontSize: 13, color: PosTheme.textSecondary);
    final priceText = Text('${_money.format(price)}đ',
        textAlign: TextAlign.right,
        style: TextStyle(fontWeight: FontWeight.w700, color: price == 0 ? SboxColors.warning : PosTheme.textPrimary));
    // Dịch vụ, combo (và topping chưa nhập tồn) không có tồn kho — chỉ ghi đơn vị.
    final tracked = !(r['type'] == 'Dịch vụ' || r['type'] == 'Combo' || (r['type'] == 'Topping' && qty == 0));
    final stock = tracked ? '${tr('Tồn')} ${_money.format(qty)} ${r['unit'] ?? ''}' : '${r['unit'] ?? ''}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(bottom: const BorderSide(color: PosTheme.border), top: i == 0 ? const BorderSide(color: PosTheme.border) : BorderSide.none),
      ),
      child: Row(children: [
        SizedBox(width: wide ? 56 : 44, child: Text('${r['line'] ?? ''}', style: muted)),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            name,
            Text(wide ? sub : '$sub\n$stock', style: muted),
          ]),
        ),
        if (wide) SizedBox(width: 150, child: Text(stock, textAlign: TextAlign.right, style: muted)),
        SizedBox(width: wide ? 130 : 96, child: priceText),
        const SizedBox(width: 10),
        chip,
      ]),
    );
  }

  Widget _actions() {
    final total = _n('created') + _n('updated');
    final canImport = _step == _Step.preview && (_noPreview || total > 0);
    return SafeArea(
      child: Container(
        decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: PosTheme.border))),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: _step == _Step.done
            ? SizedBox(
                height: 48,
                width: double.infinity,
                child: FilledButton(onPressed: () => Navigator.of(context).pop(true), child: Text(tr('Xong'))),
              )
            : Row(children: [
                Expanded(
                  child: SizedBox(
                    height: 48,
                    child: OutlinedButton(onPressed: _pickOther, child: Text(tr('Chọn file khác'), maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ),
                ),
                if (_step == _Step.preview) ...[
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 48,
                      child: FilledButton(
                        onPressed: canImport ? _import : null,
                        child: Text(_noPreview ? tr('Nhập') : (total > 0 ? tr('Nhập $total hàng') : tr('Không có hàng để nhập')),
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                  ),
                ],
              ]),
      ),
    );
  }
}
