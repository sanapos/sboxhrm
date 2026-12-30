import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../utils/app_error_utils.dart';
import '../../utils/pos_report_export.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../../utils/pos_kiot_time_range.dart';
import '../../widgets/hkd_book_preview_panel.dart';
import '../../widgets/pos/reports/hkd_tax_overview.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_theme.dart';
import '../../widgets/pos/reports/pos_health_widgets.dart';
import '../../widgets/pos/reports/pos_report_widgets.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Thuế hộ kinh doanh: tổng quan dễ hiểu (doanh thu năm so với ngưỡng 1 tỷ / 3 tỷ, nhóm nên khai, thuế ước tính,
/// việc nên làm) + sổ TT 152/2025. Doanh thu tính theo tất cả đơn bán hoặc chỉ hóa đơn VAT đã xuất.
class PosHkdBooksScreen extends StatefulWidget {
  const PosHkdBooksScreen({super.key});

  @override
  State<PosHkdBooksScreen> createState() => _PosHkdBooksScreenState();
}

class _PosHkdBooksScreenState extends State<PosHkdBooksScreen> {
  final _pngKey = GlobalKey();
  final _api = ApiService();
  final _taxCodeCtrl = TextEditingController();
  final _businessNameCtrl = TextEditingController();
  final _industryCtrl = TextEditingController();
  final _vatCtrl = TextEditingController(text: '0');
  final _pitCtrl = TextEditingController(text: '0');

  PosKiotTimeFilterState _time = PosKiotTimeFilterState.thisMonth();
  int _taxGroup = 2;
  String _selectedBook = 'S2a';
  bool _loading = true;
  bool _saving = false;
  bool _exporting = false;
  bool _previewLoading = false;
  String? _previewError;
  Map<String, dynamic>? _preview;
  List<String> _recommendedBooks = const ['S2a-HKD', 'S2e-HKD'];

  /// `all` = mọi đơn bán; `invoice` = chỉ đơn đã xuất hóa đơn điện tử.
  String _basis = 'all';
  Map<String, dynamic>? _overview;
  bool _overviewLoading = false;
  String? _overviewError;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _taxCodeCtrl.dispose();
    _businessNameCtrl.dispose();
    _industryCtrl.dispose();
    _vatCtrl.dispose();
    _pitCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    setState(() => _loading = true);
    try {
      final data = await _api.getHkdSettings();
      if (!mounted) return;
      setState(() {
        _taxGroup = (data['taxGroup'] as num?)?.toInt() ?? 2;
        _taxCodeCtrl.text = data['taxCode']?.toString() ?? '';
        _businessNameCtrl.text = data['businessName']?.toString() ?? '';
        _industryCtrl.text = data['industry']?.toString() ?? '';
        _vatCtrl.text = _fmtNum(data['vatPercent']);
        _pitCtrl.text = _fmtNum(data['pitPercent']);
        final books = data['recommendedBooks'];
        if (books is List) {
          _recommendedBooks = books.map((e) => e.toString()).toList();
        }
        _selectedBook = _defaultBook(_taxGroup);
      });
      await Future.wait([_loadPreview(), _loadOverview()]);
    } catch (e) {
      if (mounted) {
        appNotification.showError(title: 'Không tải được thiết lập sổ sách', message: AppErrorUtils.userMessage(e));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _fmtNum(dynamic v) {
    if (v == null) return '0';
    if (v is num) {
      return v == v.roundToDouble() ? v.toInt().toString() : v.toString();
    }
    return v.toString();
  }

  String _defaultBook(int group) => switch (group) {
        1 => 'S1a',
        3 => 'S2b',
        _ => 'S2a',
      };

  List<({String id, String title, String subtitle})> get _visibleBooks {
    return [
      if (_taxGroup == 1)
        (id: 'S1a', title: 'S1a-HKD', subtitle: 'Sổ doanh thu'),
      if (_taxGroup == 2)
        (id: 'S2a', title: 'S2a-HKD', subtitle: 'Doanh thu theo %'),
      if (_taxGroup == 3) ...[
        (id: 'S2b', title: 'S2b-HKD', subtitle: 'Doanh thu · GTGT %'),
        (id: 'S2c', title: 'S2c-HKD', subtitle: 'Doanh thu & chi phí'),
        (id: 'S2d', title: 'S2d-HKD', subtitle: 'Chi tiết hàng hóa'),
      ],
      (id: 'S2e', title: 'S2e-HKD', subtitle: 'Sổ chi tiết tiền'),
    ];
  }

  int get _year => (_time.to ?? _time.from ?? DateTime.now()).year;

  Future<void> _loadOverview() async {
    setState(() {
      _overviewLoading = true;
      _overviewError = null;
    });
    final res = await _api.getHkdOverview(year: _year, basis: _basis);
    if (!mounted) return;
    setState(() {
      _overviewLoading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _overview = Map<String, dynamic>.from(res['data'] as Map);
      } else {
        _overview = null;
        _overviewError = '${res['message'] ?? 'Không tải được tổng quan thuế'}';
      }
    });
  }

  void _setBasis(String v) {
    if (v == _basis) return;
    setState(() => _basis = v);
    _loadPreview();
    _loadOverview();
  }

  /// Bấm ngành gợi ý ở tổng quan → hỏi lại rồi lưu tỷ lệ vào hồ sơ.
  Future<void> _applyPreset(String industry, double vat, double pit) async {
    String pct(double v) => _fmtNum(v).replaceAll('.', ',');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Dùng tỷ lệ thuế của ngành này?')),
        content: Text(tr('$industry\nGTGT ${pct(vat)}% + TNCN ${pct(pit)}% doanh thu.\n\n'
            'Tỷ lệ sẽ lưu vào «Hồ sơ hộ kinh doanh». Đối chiếu ngành nghề trên giấy đăng ký kinh doanh trước khi kê khai.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Dùng tỷ lệ này'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _vatCtrl.text = _fmtNum(vat);
      _pitCtrl.text = _fmtNum(pit);
      if (_industryCtrl.text.trim().isEmpty) _industryCtrl.text = industry;
    });
    await _saveSettings();
  }

  Future<void> _loadPreview() async {
    setState(() {
      _previewLoading = true;
      _previewError = null;
    });
    try {
      final res = await _api.getHkdBookPreview(
        book: _selectedBook,
        from: _time.from,
        to: _time.to,
        basis: _basis,
      );
      if (!mounted) return;
      if (res['isSuccess'] == true && res['data'] is Map) {
        setState(() {
          _preview = Map<String, dynamic>.from(res['data'] as Map);
          _previewLoading = false;
        });
      } else {
        setState(() {
          _preview = null;
          _previewLoading = false;
          _previewError = '${res['message'] ?? 'Không tải được sổ'}';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _preview = null;
        _previewLoading = false;
        _previewError = AppErrorUtils.userMessage(e);
      });
    }
  }

  Future<void> _selectBook(String book) async {
    if (_selectedBook == book) {
      await _loadPreview();
      return;
    }
    setState(() => _selectedBook = book);
    await _loadPreview();
  }

  Future<void> _exportSelected() async {
    switch (_selectedBook) {
      case 'S2c':
        await _exportBytes(
          _api.exportHkdIncomeExpenseBookExcel(from: _time.from, to: _time.to, basis: _basis),
          'SoDoanhThuChiPhi_S2c-HKD_$_stamp.xlsx',
        );
        return;
      case 'S2d':
        await _exportBytes(
          _api.exportHkdInventoryBookExcel(from: _time.from, to: _time.to),
          'SoChiTietHangHoa_S2d-HKD_$_stamp.xlsx',
        );
        return;
      case 'S2e':
        await _exportBytes(
          _api.exportHkdCashBookExcel(from: _time.from, to: _time.to),
          'SoChiTietTien_S2e-HKD_$_stamp.xlsx',
        );
        return;
      default:
        await _exportBytes(
          _api.exportHkdRevenueBookExcel(
            book: _selectedBook,
            from: _time.from,
            to: _time.to,
            basis: _basis,
          ),
          'SoDoanhThu_${_selectedBook}-HKD_$_stamp.xlsx',
        );
    }
  }

  void _applyGroup(int v) {
    _taxGroup = v;
    _recommendedBooks = switch (v) {
      1 => ['S1a-HKD'],
      3 => ['S2b-HKD', 'S2c-HKD', 'S2d-HKD', 'S2e-HKD'],
      _ => ['S2a-HKD', 'S2e-HKD'],
    };
  }

  Future<void> _saveSettings() async {
    setState(() => _saving = true);
    try {
      final data = await _api.saveHkdSettings({
        'taxGroup': _taxGroup,
        'taxCode': _taxCodeCtrl.text.trim(),
        'businessName': _businessNameCtrl.text.trim(),
        'industry': _industryCtrl.text.trim(),
        'vatPercent': double.tryParse(_vatCtrl.text.replaceAll(',', '.')) ?? 0,
        'pitPercent': double.tryParse(_pitCtrl.text.replaceAll(',', '.')) ?? 0,
      });
      if (!mounted) return;
      final books = data['recommendedBooks'];
      setState(() {
        if (books is List) {
          _recommendedBooks = books.map((e) => e.toString()).toList();
        }
      });
      appNotification.showSuccess(
        title: 'Đã lưu',
        message: tr('Đã cập nhật hồ sơ hộ kinh doanh'),
      );
      unawaited(_loadOverview());
      unawaited(_loadPreview());
    } catch (e) {
      appNotification.showError(title: 'Không lưu được hồ sơ hộ kinh doanh', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _exportBytes(
    Future<Map<String, dynamic>> request,
    String name,
  ) async {
    setState(() => _exporting = true);
    try {
      final res = await request;
      if (res['isSuccess'] == true && res['data'] != null) {
        final bytes = Uint8List.fromList(List<int>.from(res['data']));
        await file_saver.saveFileBytes(
          bytes,
          name,
          'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        );
        appNotification.showSuccess(title: trAs('Đã xuất', 'Đã xuất file'), message: tr('Đã tải $name'));
      } else {
        appNotification.showError(
          title: 'Không xuất được sổ',
          message: '${res['message'] ?? 'Không xuất được Excel'}',
        );
      }
    } catch (e) {
      appNotification.showError(title: 'Không xuất được sổ', message: AppErrorUtils.userMessage(e));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  String get _stamp => DateFormat('yyyyMMdd_HHmm').format(DateTime.now());

  String get _groupShort => switch (_taxGroup) {
        1 => 'Dưới 1 tỷ/năm',
        3 => 'Trên 3 tỷ/năm',
        _ => 'Từ 1–3 tỷ/năm',
      };

  String get _groupHint {
    switch (_taxGroup) {
      case 1:
        return 'Dưới 1 tỷ/năm (từ 2026, trước đây 500 triệu): không nộp GTGT, TNCN → ghi sổ S1a-HKD';
      case 3:
        return 'Trên 3 tỷ/năm: GTGT % doanh thu + TNCN theo thu nhập → S2b, S2c, S2d, S2e';
      default:
        return 'Từ 1–3 tỷ/năm: GTGT + TNCN theo % doanh thu → xuất S2a + S2e';
    }
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context, listen: false);
    final canExport = perm.canExport('HkdBooks') ||
        perm.canExport('PosSalesReport') ||
        perm.canExport('CashReport');
    final canEdit = perm.canEdit('HkdBooks');

    return PosReportMobileScaffold(
      pngKey: _pngKey,
      onExportPng: () => unawaited(PosReportExport.png(
        context: context,
        key: _pngKey,
        filePrefix: 'POS_ThueHKD',
      )),
      title: 'Thuế hộ kinh doanh',
      exportModule: 'HkdBooks',
      time: _time,
      onTimeChanged: (v) {
        final year = _year;
        setState(() => _time = v);
        _loadPreview();
        if (_year != year || _overview == null) _loadOverview();
      },
      onRefresh: () async => Future.wait([_loadPreview(), _loadOverview()]),
      onExportExcel: canExport ? () => unawaited(_exportSelected()) : null,
      filterBar: _buildBookChips(),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, c) {
                final profileH = canEdit ? 72.0 : 0.0;
                final tableH =
                    (c.maxHeight - profileH - 16).clamp(200.0, c.maxHeight);
                return ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  children: [
                    _buildOverview(canEdit),
                    SizedBox(
                      height: tableH,
                      child: Card(
                        margin: EdgeInsets.zero,
                        elevation: 0,
                        color: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: const BorderSide(color: PosTheme.border),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                          child: HkdBookPreviewPanel(
                            preview: _preview,
                            loading: _previewLoading,
                            error: _previewError,
                            accent: PosTheme.kiotBlue,
                            canExport: canExport,
                            exporting: _exporting,
                            showExportButton: false,
                            fillHeight: true,
                            onExport: _exportSelected,
                            onRetry: _loadPreview,
                          ),
                        ),
                      ),
                    ),
                    if (canEdit) ...[
                      const SizedBox(height: 8),
                      _card(child: _buildProfileCard(canEdit)),
                    ],
                  ],
                );
              },
            ),
    );
  }

  Widget _buildOverview(bool canEdit) {
    if (_overviewLoading && _overview == null) {
      return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
    }
    if (_overview == null) {
      return PosHealthHero(
        status: 'none',
        title: 'Không tải được tổng quan thuế',
        detail: _overviewError,
        note: 'Sổ thuế bên dưới vẫn xem và xuất Excel được.',
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: HkdTaxOverview(
        data: _overview!,
        basis: _basis,
        onBasisChanged: _setBasis,
        onPickPreset: canEdit ? _applyPreset : null,
      ),
    );
  }

  Widget _card({required Widget child}) {
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: PosTheme.border),
      ),
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    );
  }

  Widget _buildProfileCard(bool canEdit) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        initiallyExpanded: false,
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.zero,
        title: Text(tr('Hồ sơ hộ kinh doanh'),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
        subtitle: Text(tr(_groupShort),
            style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(tr('Nhóm theo doanh thu năm'),
                style: const TextStyle(fontSize: 12)),
          ),
          const SizedBox(height: 6),
          DropdownButtonFormField<int>(
                        value: _taxGroup,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          DropdownMenuItem(
                            value: 1,
                            child: Text(tr('Dưới 1 tỷ — S1a (không nộp GTGT/TNCN)')),
                          ),
                          DropdownMenuItem(
                            value: 2,
                            child: Text(tr('Từ 1–3 tỷ — S2a (thuế % doanh thu)')),
                          ),
                          DropdownMenuItem(
                            value: 3,
                            child: Text(tr('Trên 3 tỷ — S2b/S2c/S2d/S2e')),
                          ),
                        ],
                        onChanged: canEdit
                            ? (v) {
                                if (v == null) return;
                                setState(() {
                                  _applyGroup(v);
                                  final ids = _visibleBooks.map((b) => b.id).toSet();
                                  if (!ids.contains(_selectedBook)) {
                                    _selectedBook = _defaultBook(v);
                                  }
                                });
                                _loadPreview();
                              }
                            : null,
                      ),
                      const SizedBox(height: 8),
                      Text(tr(_groupHint),
                          style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _taxCodeCtrl,
                        enabled: canEdit,
                        decoration: InputDecoration(
                          labelText: tr('Mã số thuế (MST)'),
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _businessNameCtrl,
                        enabled: canEdit,
                        decoration: InputDecoration(
                          labelText: tr('Tên hộ kinh doanh'),
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _industryCtrl,
                        enabled: canEdit,
                        decoration: InputDecoration(
                          labelText: tr('Ngành nghề (ghi trên sổ doanh thu)'),
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      if (_taxGroup == 2 || _taxGroup == 3) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _vatCtrl,
                                enabled: canEdit,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                  labelText: tr(_taxGroup == 3 ? 'Tỷ lệ % GTGT (S2b)' : 'Tỷ lệ % GTGT'),
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _pitCtrl,
                                enabled: canEdit,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                  labelText: tr(_taxGroup == 3
                                      ? 'Tỷ lệ % TNCN (trên thu nhập)'
                                      : 'Tỷ lệ % TNCN'),
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              Text(tr('Sổ khuyến nghị:'),
                  style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
              ..._recommendedBooks.map(
                (b) => Chip(
                  label: Text(b, style: const TextStyle(fontSize: 11)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
          ),
          if (canEdit) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _saving || _loading ? null : _saveSettings,
                child: Text(tr('Lưu hồ sơ')),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBookChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final b in _visibleBooks)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: FilterChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selected: _selectedBook == b.id,
                label: Text(b.title, style: const TextStyle(fontSize: 12)),
                tooltip: b.subtitle,
                onSelected: (_) => _selectBook(b.id),
                selectedColor: PosTheme.kiotBlue.withOpacity(0.12),
                checkmarkColor: PosTheme.kiotBlue,
              ),
            ),
        ],
      ),
    );
  }
}
