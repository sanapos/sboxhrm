import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/pos_doc_line.dart';
import '../../providers/auth_provider.dart';
import '../../services/api_service.dart';
import '../../services/branch_session.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../notification_overlay.dart';
import 'pos_doc_line_import_sheet.dart';
import 'pos_mobile_widgets.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Công cụ nhập nhanh cho phiếu xuất hủy / xuất dùng nội bộ / chuyển kho:
/// nhập Excel / dán, file mẫu, xuất Excel, lý do hủy, hàng hết hạn, mẫu phiếu, gợi ý chuyển theo tồn thấp.

const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
final _qtyFmt = NumberFormat('#,##0.###', 'vi_VN');
final _dateFmt = DateFormat('dd/MM/yyyy');

String _fq(double v) => _qtyFmt.format(v);

double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}') ?? 0;

String? _str(Object? v) {
  final s = v?.toString().trim() ?? '';
  return s.isEmpty ? null : s;
}

// ═══════════════════════ Thanh nút nhanh ═══════════════════════

class PosDocQuickAction {
  const PosDocQuickAction(this.icon, this.label, this.onPressed);
  final IconData icon;
  final String label;

  /// null = tắt nút.
  final VoidCallback? onPressed;
}

/// Hàng nút nhỏ tự xuống dòng (máy hẹp như C20 không tràn).
class PosDocQuickToolbar extends StatelessWidget {
  const PosDocQuickToolbar({super.key, required this.actions, this.padding = EdgeInsets.zero});

  final List<PosDocQuickAction> actions;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final a in actions)
            OutlinedButton.icon(
              onPressed: a.onPressed,
              icon: Icon(a.icon, size: 16),
              label: Text(tr(a.label), style: const TextStyle(fontSize: 13)),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
        ],
      ),
    );
  }
}

// ═══════════════════════ Excel ═══════════════════════

/// «Xuất Excel» một chứng từ kho đã lưu. [kind]: stock-issue | transfer.
Future<void> posExportStockDocExcel(
  ApiService api, {
  required String kind,
  required String id,
  required String docNo,
  required String filePrefix,
}) async {
  final res = await api.exportPosInventoryDocExcel(kind, id);
  if (res['isSuccess'] == true && res['data'] is List) {
    final tag = docNo.trim().isEmpty ? id.substring(0, id.length < 8 ? id.length : 8) : docNo.trim();
    final name = '${filePrefix}_$tag.xlsx';
    await file_saver.saveFileBytes(List<int>.from(res['data'] as List), name, _xlsxMime);
    NotificationOverlayManager().showSuccess(title: tr('Đã xuất Excel'), message: name);
  } else {
    NotificationOverlayManager().showError(
        title: tr('Xuất Excel thất bại'), message: res['message']?.toString() ?? tr('Vui lòng thử lại'));
  }
}

/// «Tải file mẫu» nhập dòng hàng ([purpose]: issue | transfer).
Future<void> posDownloadDocLineTemplateFile(ApiService api, String purpose, {required String fileName}) async {
  final res = await api.downloadPosDocLineTemplate(purpose);
  if (res['isSuccess'] == true && res['data'] is List) {
    await file_saver.saveFileBytes(List<int>.from(res['data'] as List), fileName, _xlsxMime);
    NotificationOverlayManager().showSuccess(title: tr('File mẫu'), message: tr('Đã tải $fileName'));
  } else {
    NotificationOverlayManager().showError(
        title: tr('Tải file mẫu thất bại'), message: res['message']?.toString() ?? tr('Vui lòng thử lại'));
  }
}

/// Chi nhánh tính tồn khi đối chiếu dòng nhập (null = toàn cửa hàng).
String? posStockMoveBranchId() => BranchSession.instance.writeBranchId;

/// Mở «Nhập từ Excel / Dán» → các dòng hợp lệ đã tick (null = hủy / không có dòng). Dòng có cảnh báo
/// (vượt tồn, thiếu SL…) vẫn nhận nhưng báo lại một lần.
Future<List<PosDocLineResolved>?> posPickDocLinesFromExcel(
  BuildContext context, {
  required String purpose,
  required String title,
  String? branchId,
  String? issueKind,
}) async {
  final picked = await showPosDocLineImportSheet(
    context,
    purpose: purpose,
    branchId: branchId,
    issueKind: issueKind,
    title: title,
  );
  if (picked == null) return null;
  final ok = picked.where((l) => l.ok && (l.productId ?? '').isNotEmpty).toList();
  if (ok.isEmpty) {
    NotificationOverlayManager().showWarning(
        title: tr('Không có dòng hợp lệ'), message: tr('Không có dòng hàng nào khớp danh mục để nhập'));
    return null;
  }
  posWarnResolvedLines(ok);
  return ok;
}

/// Báo các dòng có cảnh báo của máy chủ (vd. «Vượt tồn (còn 3 Cái)»).
void posWarnResolvedLines(List<PosDocLineResolved> lines) {
  final warn = lines.where((l) => l.hasWarning).toList();
  if (warn.isEmpty) return;
  final first = warn.first;
  final more = warn.length > 1 ? tr(' — và ${warn.length - 1} dòng khác') : '';
  NotificationOverlayManager().showWarning(
    title: tr('${warn.length} dòng cần kiểm tra'),
    message: '«${first.displayName}»: ${first.warning}$more',
  );
}

// ═══════════════════════ Dòng phiếu xuất (hủy / dùng nội bộ) ═══════════════════════

String posIssueLineKey(String productId, String? variantId) =>
    '$productId:${(variantId ?? '').isEmpty ? 'base' : variantId}';

/// Dòng cần thêm vào phiếu xuất: phiếu xuất lưu theo ĐVT gốc hoặc biến thể (kể cả biến thể chỉ-ĐVT).
class PosIssueAddLine {
  PosIssueAddLine({
    required this.productId,
    this.variantId,
    required this.qty,
    this.note = '',
    this.label = '',
  });

  final String productId;
  final String? variantId;
  double qty;
  String note;
  final String label;

  String get key => posIssueLineKey(productId, variantId);

  /// Dòng nhập Excel → dòng phiếu xuất: ĐVT phụ (unitId) quy về ĐVT cơ bản.
  factory PosIssueAddLine.fromResolved(PosDocLineResolved l) => PosIssueAddLine(
        productId: l.productId!,
        variantId: l.variantId,
        qty: (l.unitId ?? '').isNotEmpty ? l.baseQty : l.qty,
        note: l.note ?? '',
        label: l.displayName,
      );
}

/// Nối ghi chú, bỏ phần trùng.
String posJoinNote(String a, String b) {
  final x = a.trim(), y = b.trim();
  if (x.isEmpty) return y;
  if (y.isEmpty || x.contains(y)) return x;
  return '$x; $y';
}

/// Gộp dòng trùng hàng + biến thể: cộng số lượng, nối ghi chú.
List<PosIssueAddLine> posGroupIssueAdds(Iterable<PosIssueAddLine> adds) {
  final out = <String, PosIssueAddLine>{};
  for (final a in adds) {
    if (a.qty <= 0) continue;
    final cur = out[a.key];
    if (cur == null) {
      out[a.key] = PosIssueAddLine(
          productId: a.productId, variantId: a.variantId, qty: a.qty, note: a.note, label: a.label);
    } else {
      cur.qty += a.qty;
      cur.note = posJoinNote(cur.note, a.note);
    }
  }
  return out.values.toList();
}

/// Báo kết quả thêm hàng loạt vào phiếu.
void posReportBulkAdd({required int added, required int merged, List<String> failed = const [], String? error}) {
  if (added == 0 && merged == 0) {
    NotificationOverlayManager().showError(
        title: tr('Không thêm được hàng'), message: error ?? (failed.isEmpty ? '' : failed.first));
    return;
  }
  final parts = <String>[
    if (added > 0) tr('$added dòng mới'),
    if (merged > 0) tr('cộng dồn $merged dòng'),
  ];
  final msg = parts.join(', ') +
      (failed.isEmpty ? '' : tr(' · bỏ qua ${failed.length} dòng: ${failed.take(3).join(', ')}')) +
      (failed.isNotEmpty && (error ?? '').isNotEmpty ? ' ($error)' : '');
  if (failed.isEmpty) {
    NotificationOverlayManager().showSuccess(title: tr('Đã thêm vào phiếu'), message: msg);
  } else {
    NotificationOverlayManager().showWarning(title: tr('Đã thêm vào phiếu'), message: msg);
  }
}

// ═══════════════════════ Lý do xuất hủy ═══════════════════════

const kPosDamageReasons = ['Hết hạn', 'Vỡ / hỏng', 'Mất', 'Lỗi NCC', 'Khác'];

final _reasonSep = RegExp(r'^\s*[·:;\-–—]\s*');

/// Lý do đang ghi ở đầu ghi chú (null = chưa chọn).
String? posDamageReasonOf(String note) {
  final t = note.trim();
  for (final r in kPosDamageReasons) {
    if (t == r) return r;
    if (t.startsWith(r) && _reasonSep.hasMatch(t.substring(r.length))) return r;
  }
  return null;
}

/// Đặt [reason] làm đầu ghi chú (giữ phần ghi chú phía sau). Chọn lại đúng lý do đang có → bỏ lý do.
String posApplyDamageReason(String note, String reason) {
  var rest = note.trim();
  final cur = posDamageReasonOf(rest);
  if (cur != null) rest = rest.substring(cur.length).replaceFirst(_reasonSep, '').trim();
  if (cur == reason) return rest;
  return rest.isEmpty ? reason : '$reason · $rest';
}

/// Chip lý do hủy cho cả phiếu: bấm điền vào ô ghi chú.
class PosDamageReasonChips extends StatelessWidget {
  const PosDamageReasonChips({super.key, required this.note, required this.onChanged, this.enabled = true});

  final String note;
  final ValueChanged<String> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final cur = posDamageReasonOf(note);
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final r in kPosDamageReasons)
          ChoiceChip(
            label: Text(tr(r), style: const TextStyle(fontSize: 12.5)),
            selected: cur == r,
            visualDensity: VisualDensity.compact,
            onSelected: enabled ? (_) => onChanged(posApplyDamageReason(note, r)) : null,
          ),
      ],
    );
  }
}

/// Lý do từng dòng (xuất hủy): nút nhỏ mở danh sách lý do + «Ghi chú khác…».
class PosLineReasonButton extends StatelessWidget {
  const PosLineReasonButton({super.key, required this.note, required this.onChanged, this.readOnly = false});

  final String note;
  final ValueChanged<String> onChanged;
  final bool readOnly;

  Future<void> _editText(BuildContext context) async {
    final ctrl = TextEditingController(text: note);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Lý do / ghi chú dòng')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 2,
          decoration: InputDecoration(border: const OutlineInputBorder(), hintText: tr('Ví dụ: Vỡ khi vận chuyển')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: Text(tr('Lưu'))),
        ],
      ),
    );
    ctrl.dispose();
    if (v != null) onChanged(v);
  }

  @override
  Widget build(BuildContext context) {
    final text = note.trim();
    if (readOnly) {
      if (text.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(tr('Lý do: $text'),
            maxLines: 2, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: PopupMenuButton<String>(
        tooltip: tr('Lý do hủy của dòng'),
        onSelected: (v) {
          if (v == '__text') {
            _editText(context);
          } else if (v == '__clear') {
            onChanged('');
          } else {
            onChanged(posApplyDamageReason(text, v));
          }
        },
        itemBuilder: (_) => [
          for (final r in kPosDamageReasons)
            PopupMenuItem(
              value: r,
              child: Row(children: [
                Expanded(child: Text(tr(r))),
                if (posDamageReasonOf(text) == r) const Icon(Icons.check, size: 18, color: PosTheme.kiotBlue),
              ]),
            ),
          const PopupMenuDivider(),
          PopupMenuItem(value: '__text', child: Text(tr('Ghi chú khác…'))),
          if (text.isNotEmpty) PopupMenuItem(value: '__clear', child: Text(tr('Bỏ lý do'))),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: text.isEmpty ? null : SboxColors.warningSoft,
            border: Border.all(color: text.isEmpty ? PosTheme.border : SboxColors.warningSoft),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(text.isEmpty ? Icons.add : Icons.label_outline, size: 14,
                color: text.isEmpty ? PosTheme.textSecondary : SboxColors.warningText),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                text.isEmpty ? tr('Lý do') : text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12, color: text.isEmpty ? PosTheme.textSecondary : SboxColors.warningText),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

// ═══════════════════════ Hộp chọn dùng chung ═══════════════════════

/// Máy hẹp / C20: bảng dưới; máy lớn: hộp giữa màn.
Future<T?> _showPanel<T>(BuildContext context, Widget Function(bool sheet) body, {double width = 600}) {
  if (posUseMobileList(context)) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (ctx) => SizedBox(height: MediaQuery.sizeOf(ctx).height * 0.88, child: body(true)),
    );
  }
  return showDialog<T>(
    context: context,
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: SizedBox(
        width: width,
        height: (MediaQuery.sizeOf(ctx).height * 0.82).clamp(320.0, 760.0),
        child: body(false),
      ),
    ),
  );
}

Widget _panelHeader(BuildContext context, String title, {String? subtitle, required bool sheet}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (sheet)
        Center(
          child: Container(
            margin: const EdgeInsets.only(top: 8),
            width: 40,
            height: 4,
            decoration: BoxDecoration(color: PosTheme.border, borderRadius: BorderRadius.circular(2)),
          ),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 4, 8),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(title), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              if (subtitle != null && subtitle.isNotEmpty)
                Text(subtitle, style: const TextStyle(fontSize: 12.5, color: PosTheme.textSecondary)),
            ]),
          ),
          IconButton(tooltip: tr('Đóng'), icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
        ]),
      ),
      const Divider(height: 1),
    ],
  );
}

Widget _panelFooter(List<Widget> children) => Material(
      color: Colors.white,
      child: Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: PosTheme.border))),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: SafeArea(top: false, child: Row(children: children)),
      ),
    );

// ═══════════════════════ Hàng hết hạn / sắp hết hạn ═══════════════════════

class PosExpiringLot {
  const PosExpiringLot({
    required this.lotId,
    required this.productId,
    this.variantId,
    this.productCode = '',
    this.productName = '',
    this.unitName = '',
    this.lotNo,
    this.expiryDate,
    this.qty = 0,
    this.daysUntilExpiry,
    this.status = '',
  });

  final String lotId;
  final String productId;
  final String? variantId;
  final String productCode;
  final String productName;
  final String unitName;
  final String? lotNo;
  final DateTime? expiryDate;
  final double qty;
  final int? daysUntilExpiry;

  /// expired | expiring | ok | noexpiry
  final String status;

  bool get expired => status == 'expired';

  factory PosExpiringLot.fromJson(Map<String, dynamic> j) {
    final d = DateTime.tryParse('${j['expiryDate'] ?? ''}');
    return PosExpiringLot(
      lotId: '${j['id'] ?? ''}',
      productId: '${j['productId'] ?? ''}',
      variantId: _str(j['variantId']),
      productCode: '${j['productCode'] ?? ''}',
      productName: '${j['productName'] ?? ''}',
      unitName: '${j['unitName'] ?? ''}',
      lotNo: _str(j['lotNo']),
      expiryDate: d == null ? null : DateTime(d.year, d.month, d.day),
      qty: _num(j['qtyOnHand']),
      daysUntilExpiry: (j['daysUntilExpiry'] as num?)?.toInt(),
      status: '${j['status'] ?? ''}',
    );
  }

  /// Ghi chú dòng: «Lô A · HSD 01/12/2026».
  String get noteText => [
        'Lô ${lotNo ?? '—'}',
        if (expiryDate != null) 'HSD ${_dateFmt.format(expiryDate!)}',
      ].join(' · ');

  String get dayText {
    final d = daysUntilExpiry;
    if (d == null) return '';
    if (d < 0) return 'quá hạn ${-d} ngày';
    if (d == 0) return 'hết hạn hôm nay';
    return 'còn $d ngày';
  }
}

/// «Thêm hàng hết hạn»: lô đã hết hạn + sắp hết hạn (báo cáo hạn dùng) → người dùng tick lô cần hủy.
Future<List<PosExpiringLot>?> showPosExpiringLotsPicker(BuildContext context, ApiService api, {String? branchId}) {
  return _showPanel<List<PosExpiringLot>>(
    context,
    (sheet) => _ExpiringLotsBody(api: api, sheet: sheet, branchId: branchId),
    width: 640,
  );
}

class _ExpiringLotsBody extends StatefulWidget {
  const _ExpiringLotsBody({required this.api, required this.sheet, this.branchId});
  final ApiService api;
  final bool sheet;

  /// Kho của phiếu: chỉ lấy lô của chi nhánh này (null = cả cửa hàng).
  final String? branchId;

  @override
  State<_ExpiringLotsBody> createState() => _ExpiringLotsBodyState();
}

class _ExpiringLotsBodyState extends State<_ExpiringLotsBody> {
  bool _loading = true;
  String? _error;
  List<PosExpiringLot> _lots = const [];
  final Set<String> _picked = {};

  /// expired | expiring | all
  String _filter = 'expired';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await widget.api.getPosStockLotReport(filter: 'attention', pageSize: 500, branchId: widget.branchId);
    if (!mounted) return;
    final data = r['data'];
    final items = data is Map ? data['items'] : null;
    setState(() {
      _loading = false;
      if (r['isSuccess'] != true || items is! List) {
        _error = r['message']?.toString().trim().isNotEmpty == true
            ? r['message'].toString()
            : tr('Không tải được danh sách lô hết hạn');
        return;
      }
      _lots = [
        for (final e in items)
          if (e is Map) PosExpiringLot.fromJson(Map<String, dynamic>.from(e)),
      ].where((l) => l.qty > 0 && l.productId.isNotEmpty).toList();
      _picked
        ..clear()
        ..addAll(_lots.where((l) => l.expired).map((l) => l.lotId));
      if (!_lots.any((l) => l.expired)) _filter = 'all';
    });
  }

  List<PosExpiringLot> get _visible => switch (_filter) {
        'expired' => _lots.where((l) => l.expired).toList(),
        'expiring' => _lots.where((l) => !l.expired).toList(),
        _ => _lots,
      };

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final nExpired = _lots.where((l) => l.expired).length;
    final allTicked = visible.isNotEmpty && visible.every((l) => _picked.contains(l.lotId));
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(context, 'Thêm hàng hết hạn',
              subtitle: tr('Tick lô cần hủy — số lượng = tồn còn lại của lô'), sheet: widget.sheet),
          if (_loading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.danger)),
                ),
              ),
            )
          else if (_lots.isEmpty)
            Expanded(
              child: Center(
                child: Text(tr('Không có lô nào hết hạn hoặc sắp hết hạn'),
                    style: const TextStyle(color: PosTheme.textSecondary)),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                for (final f in [
                  ('expired', 'Đã hết hạn ($nExpired)'),
                  ('expiring', 'Sắp hết hạn (${_lots.length - nExpired})'),
                  ('all', 'Tất cả'),
                ])
                  ChoiceChip(
                    label: Text(tr(f.$2), style: const TextStyle(fontSize: 12.5)),
                    selected: _filter == f.$1,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _filter = f.$1),
                  ),
                TextButton(
                  onPressed: visible.isEmpty
                      ? null
                      : () => setState(() {
                            if (allTicked) {
                              _picked.removeAll(visible.map((l) => l.lotId));
                            } else {
                              _picked.addAll(visible.map((l) => l.lotId));
                            }
                          }),
                  child: Text(tr(allTicked ? 'Bỏ chọn' : 'Chọn hết')),
                ),
              ]),
            ),
            if (BranchSession.instance.usesBranches && (widget.branchId ?? '').isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
                child: Text(tr('Tồn lô tính trên toàn cửa hàng — kiểm lại tồn chi nhánh trước khi hoàn thành.'),
                    style: const TextStyle(fontSize: 12, color: SboxColors.warningText)),
              ),
            Expanded(
              child: visible.isEmpty
                  ? Center(child: Text(tr('Không có lô'), style: const TextStyle(color: PosTheme.textSecondary)))
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: visible.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final l = visible[i];
                        final on = _picked.contains(l.lotId);
                        return CheckboxListTile(
                          dense: true,
                          value: on,
                          controlAffinity: ListTileControlAffinity.leading,
                          onChanged: (v) => setState(() => v == true ? _picked.add(l.lotId) : _picked.remove(l.lotId)),
                          title: Text(l.productName,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          subtitle: Text(
                            [
                              if (l.productCode.isNotEmpty) l.productCode,
                              l.noteText,
                              if (l.dayText.isNotEmpty) tr(l.dayText),
                            ].join(' · '),
                            style: TextStyle(
                                fontSize: 12, color: l.expired ? SboxColors.danger : SboxColors.warningText),
                          ),
                          secondary: Text('${_fq(l.qty)} ${l.unitName}',
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                        );
                      },
                    ),
            ),
          ],
          _panelFooter([
            Expanded(
              child: Text(tr('Đã chọn ${_picked.length} lô'),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            FilledButton.icon(
              onPressed: _picked.isEmpty
                  ? null
                  : () => Navigator.pop(context, _lots.where((l) => _picked.contains(l.lotId)).toList()),
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Thêm vào phiếu')),
            ),
          ]),
        ],
      ),
    );
  }
}

/// Lô đã chọn → dòng phiếu hủy: gộp theo hàng + biến thể, ghi chú «Hết hạn · Lô A · HSD …».
List<PosIssueAddLine> posIssueAddsFromLots(List<PosExpiringLot> lots) => posGroupIssueAdds([
      for (final l in lots)
        PosIssueAddLine(
          productId: l.productId,
          variantId: l.variantId,
          qty: l.qty,
          note: l.noteText,
          label: l.productName,
        ),
    ]).map((a) {
      a.note = posApplyDamageReason(a.note, 'Hết hạn');
      return a;
    }).toList();

// ═══════════════════════ Mẫu phiếu xuất dùng nội bộ ═══════════════════════

class PosIssueTemplateLine {
  const PosIssueTemplateLine({
    required this.productId,
    this.variantId,
    this.productCode = '',
    this.productName = '',
    this.unitName = '',
    this.qty = 1,
  });

  final String productId;
  final String? variantId;
  final String productCode;
  final String productName;
  final String unitName;
  final double qty;

  Map<String, dynamic> toJson() => {
        'productId': productId,
        'variantId': variantId,
        'productCode': productCode,
        'productName': productName,
        'unitName': unitName,
        'qty': qty,
      };

  factory PosIssueTemplateLine.fromJson(Map<String, dynamic> j) => PosIssueTemplateLine(
        productId: '${j['productId'] ?? ''}',
        variantId: _str(j['variantId']),
        productCode: '${j['productCode'] ?? ''}',
        productName: '${j['productName'] ?? ''}',
        unitName: '${j['unitName'] ?? ''}',
        qty: _num(j['qty']),
      );
}

class PosIssueTemplate {
  PosIssueTemplate({
    required this.name,
    required this.lines,
    this.categoryName,
    this.recipientName,
    DateTime? savedAt,
  }) : savedAt = savedAt ?? DateTime.now();

  String name;
  final List<PosIssueTemplateLine> lines;
  final String? categoryName;
  final String? recipientName;
  final DateTime savedAt;

  Map<String, dynamic> toJson() => {
        'name': name,
        'categoryName': categoryName,
        'recipientName': recipientName,
        'savedAt': savedAt.toIso8601String(),
        'lines': [for (final l in lines) l.toJson()],
      };

  factory PosIssueTemplate.fromJson(Map<String, dynamic> j) => PosIssueTemplate(
        name: '${j['name'] ?? ''}',
        categoryName: _str(j['categoryName']),
        recipientName: _str(j['recipientName']),
        savedAt: DateTime.tryParse('${j['savedAt'] ?? ''}'),
        lines: [
          for (final e in (j['lines'] as List? ?? const []))
            if (e is Map) PosIssueTemplateLine.fromJson(Map<String, dynamic>.from(e)),
        ].where((l) => l.productId.isNotEmpty).toList(),
      );

  List<PosIssueAddLine> toAdds() => [
        for (final l in lines)
          PosIssueAddLine(
            productId: l.productId,
            variantId: l.variantId,
            qty: l.qty > 0 ? l.qty : 1,
            label: l.productName,
          ),
      ];
}

/// Mẫu phiếu lưu trên máy, riêng từng cửa hàng và loại phiếu.
class PosIssueTemplateStore {
  static String _key(String storeId, String kind) => 'pos_issue_templates_${kind}_$storeId';

  static Future<List<PosIssueTemplate>> load(String storeId, String kind) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key(storeId, kind));
      if (raw == null || raw.isEmpty) return [];
      final list = jsonDecode(raw);
      if (list is! List) return [];
      return [
        for (final e in list)
          if (e is Map) PosIssueTemplate.fromJson(Map<String, dynamic>.from(e)),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(String storeId, String kind, List<PosIssueTemplate> list) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key(storeId, kind), jsonEncode([for (final t in list) t.toJson()]));
  }
}

/// «Mẫu phiếu»: lưu dòng đang soạn thành mẫu, dùng / đổi tên / xóa mẫu. Trả mẫu được chọn «Dùng».
Future<PosIssueTemplate?> showPosIssueTemplatesSheet(
  BuildContext context, {
  required String kind,
  required List<PosIssueTemplateLine> current,
  String? categoryName,
  String? recipientName,
}) {
  final storeId = context.read<AuthProvider>().user?.storeId ?? '';
  return _showPanel<PosIssueTemplate>(
    context,
    (sheet) => _IssueTemplatesBody(
      storeId: storeId,
      kind: kind,
      current: current,
      categoryName: categoryName,
      recipientName: recipientName,
      sheet: sheet,
    ),
    width: 560,
  );
}

class _IssueTemplatesBody extends StatefulWidget {
  const _IssueTemplatesBody({
    required this.storeId,
    required this.kind,
    required this.current,
    required this.sheet,
    this.categoryName,
    this.recipientName,
  });

  final String storeId;
  final String kind;
  final List<PosIssueTemplateLine> current;
  final String? categoryName;
  final String? recipientName;
  final bool sheet;

  @override
  State<_IssueTemplatesBody> createState() => _IssueTemplatesBodyState();
}

class _IssueTemplatesBodyState extends State<_IssueTemplatesBody> {
  List<PosIssueTemplate>? _items;

  @override
  void initState() {
    super.initState();
    PosIssueTemplateStore.load(widget.storeId, widget.kind).then((v) {
      if (mounted) setState(() => _items = v);
    });
  }

  Future<void> _persist() => PosIssueTemplateStore.save(widget.storeId, widget.kind, _items ?? const []);

  Future<String?> _askName({required String title, String initial = ''}) async {
    final ctrl = TextEditingController(text: initial);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(title)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 60,
          decoration: InputDecoration(border: const OutlineInputBorder(), labelText: tr('Tên mẫu')),
          onSubmitted: (t) => Navigator.pop(ctx, t.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: Text(tr('Lưu'))),
        ],
      ),
    );
    ctrl.dispose();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> _saveCurrent() async {
    final items = _items ?? [];
    final name = await _askName(title: 'Lưu thành mẫu phiếu', initial: tr('Mẫu ${items.length + 1}'));
    if (name == null || !mounted) return;
    final idx = items.indexWhere((t) => t.name.toLowerCase() == name.toLowerCase());
    if (idx >= 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Ghi đè mẫu «$name»?')),
          content: Text(tr('Đã có mẫu cùng tên — thay bằng các dòng đang soạn?')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Ghi đè'))),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    final t = PosIssueTemplate(
      name: name,
      lines: List.of(widget.current),
      categoryName: widget.categoryName,
      recipientName: widget.recipientName,
    );
    setState(() {
      if (idx >= 0) {
        items[idx] = t;
      } else {
        items.insert(0, t);
      }
      _items = items;
    });
    await _persist();
    NotificationOverlayManager().showSuccess(title: tr('Đã lưu mẫu phiếu'), message: name);
  }

  Future<void> _rename(PosIssueTemplate t) async {
    final name = await _askName(title: 'Đổi tên mẫu', initial: t.name);
    if (name == null || !mounted) return;
    setState(() => t.name = name);
    await _persist();
  }

  Future<void> _delete(PosIssueTemplate t) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Xóa mẫu «${t.name}»?')),
        content: Text(tr('Chỉ xóa mẫu trên máy này, không ảnh hưởng phiếu đã lập.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Không'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Xóa')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _items?.remove(t));
    await _persist();
  }

  @override
  Widget build(BuildContext context) {
    final items = _items;
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(context, 'Mẫu phiếu',
              subtitle: tr('Lưu danh sách hàng hay xuất để lần sau chọn lại — mẫu lưu trên máy này'),
              sheet: widget.sheet),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: FilledButton.tonalIcon(
              onPressed: widget.current.isEmpty || items == null ? null : _saveCurrent,
              icon: const Icon(Icons.bookmark_add_outlined, size: 18),
              label: Text(widget.current.isEmpty
                  ? tr('Phiếu chưa có hàng để lưu thành mẫu')
                  : tr('Lưu ${widget.current.length} dòng đang soạn thành mẫu')),
            ),
          ),
          Expanded(
            child: items == null
                ? const Center(child: CircularProgressIndicator())
                : items.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(tr('Chưa có mẫu phiếu nào'),
                              style: const TextStyle(color: PosTheme.textSecondary)),
                        ),
                      )
                    : ListView.separated(
                        itemCount: items.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (_, i) {
                          final t = items[i];
                          final names = t.lines.take(3).map((l) => l.productName).join(', ');
                          return ListTile(
                            contentPadding: const EdgeInsets.only(left: 16, right: 4),
                            title: Text(t.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                            subtitle: Text(
                              '${tr('${t.lines.length} mặt hàng')}${(t.categoryName ?? '').isNotEmpty ? ' · ${t.categoryName}' : ''}' +
                                  (names.isEmpty ? '' : '\n$names${t.lines.length > 3 ? '…' : ''}'),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              FilledButton(
                                onPressed: t.lines.isEmpty ? null : () => Navigator.pop(context, t),
                                style: FilledButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(horizontal: 12)),
                                child: Text(tr('Dùng')),
                              ),
                              PopupMenuButton<String>(
                                onSelected: (v) => v == 'rename' ? _rename(t) : _delete(t),
                                itemBuilder: (_) => [
                                  PopupMenuItem(value: 'rename', child: Text(tr('Đổi tên'))),
                                  PopupMenuItem(value: 'delete', child: Text(tr('Xóa mẫu'))),
                                ],
                              ),
                            ]),
                            onTap: t.lines.isEmpty ? null : () => Navigator.pop(context, t),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════ Gợi ý chuyển kho theo tồn thấp ═══════════════════════

class PosTransferSuggestion {
  const PosTransferSuggestion({
    required this.productId,
    this.variantId,
    this.productCode = '',
    this.name = '',
    this.variantName,
    this.unitName = '',
    this.toQty = 0,
    this.minQty = 0,
    this.maxQty = 0,
    this.fromQty = 0,
    this.suggestQty = 0,
  });

  final String productId;
  final String? variantId;
  final String productCode;
  final String name;
  final String? variantName;
  final String unitName;
  final double toQty;
  final double minQty;
  final double maxQty;
  final double fromQty;

  /// Số đề xuất chuyển (ĐVT cơ bản).
  final double suggestQty;

  String get key => '$productId|${variantId ?? ''}';
  String get displayName => (variantName ?? '').isEmpty ? name : '$name - $variantName';

  factory PosTransferSuggestion.fromJson(Map<String, dynamic> j) => PosTransferSuggestion(
        productId: '${j['productId'] ?? ''}',
        variantId: _str(j['variantId']),
        productCode: '${j['productCode'] ?? ''}',
        name: '${j['name'] ?? ''}',
        variantName: _str(j['variantName']),
        unitName: '${j['unitName'] ?? ''}',
        toQty: _num(j['toQty']),
        minQty: _num(j['minQty']),
        maxQty: _num(j['maxQty']),
        fromQty: _num(j['fromQty']),
        suggestQty: _num(j['suggestQty']),
      );
}

/// «Gợi ý theo tồn thấp»: hàng ở kho đến dưới tồn tối thiểu mà kho đi còn hàng → tick để thêm vào phiếu.
Future<List<PosTransferSuggestion>?> showPosTransferSuggestPicker(
  BuildContext context,
  ApiService api, {
  required String fromBranchId,
  required String toBranchId,
  String fromName = '',
  String toName = '',
}) {
  return _showPanel<List<PosTransferSuggestion>>(
    context,
    (sheet) => _TransferSuggestBody(
      api: api,
      fromBranchId: fromBranchId,
      toBranchId: toBranchId,
      fromName: fromName,
      toName: toName,
      sheet: sheet,
    ),
    width: 680,
  );
}

class _TransferSuggestBody extends StatefulWidget {
  const _TransferSuggestBody({
    required this.api,
    required this.fromBranchId,
    required this.toBranchId,
    required this.fromName,
    required this.toName,
    required this.sheet,
  });

  final ApiService api;
  final String fromBranchId;
  final String toBranchId;
  final String fromName;
  final String toName;
  final bool sheet;

  @override
  State<_TransferSuggestBody> createState() => _TransferSuggestBodyState();
}

class _TransferSuggestBodyState extends State<_TransferSuggestBody> {
  bool _loading = true;
  String? _error;
  List<PosTransferSuggestion> _rows = const [];
  final Set<String> _picked = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await widget.api.suggestStockTransfer(widget.fromBranchId, widget.toBranchId);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (r['isSuccess'] != true || r['data'] is! List) {
        _error = r['message']?.toString().trim().isNotEmpty == true
            ? r['message'].toString()
            : tr('Không tải được gợi ý chuyển kho');
        return;
      }
      _rows = [
        for (final e in r['data'] as List)
          if (e is Map) PosTransferSuggestion.fromJson(Map<String, dynamic>.from(e)),
      ].where((s) => s.productId.isNotEmpty && s.suggestQty > 0).toList();
      _picked
        ..clear()
        ..addAll(_rows.map((s) => s.key));
    });
  }

  @override
  Widget build(BuildContext context) {
    final allTicked = _rows.isNotEmpty && _picked.length == _rows.length;
    final route = [widget.fromName, widget.toName].where((s) => s.isNotEmpty).join(' → ');
    return Material(
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(context, 'Gợi ý theo tồn thấp',
              subtitle: route.isEmpty
                  ? tr('Hàng ở kho đến dưới tồn tối thiểu, kho đi còn hàng')
                  : tr('$route · hàng ở kho đến dưới tồn tối thiểu'),
              sheet: widget.sheet),
          if (_loading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.danger)),
                ),
              ),
            )
          else if (_rows.isEmpty)
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    tr('Không có hàng cần chuyển: kho đến chưa xuống dưới tồn tối thiểu, hoặc kho đi đã hết hàng. '
                        'Đặt «Tồn tối thiểu» trong thông tin hàng hóa để dùng gợi ý.'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: PosTheme.textSecondary),
                  ),
                ),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 0),
              child: Row(children: [
                Expanded(
                  child: Text(tr('${_rows.length} mặt hàng — số gợi ý theo ĐVT cơ bản'),
                      style: const TextStyle(fontSize: 12.5, color: PosTheme.textSecondary)),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    if (allTicked) {
                      _picked.clear();
                    } else {
                      _picked.addAll(_rows.map((s) => s.key));
                    }
                  }),
                  child: Text(tr(allTicked ? 'Bỏ chọn' : 'Chọn hết')),
                ),
              ]),
            ),
            Expanded(
              child: ListView.separated(
                itemCount: _rows.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, i) {
                  final s = _rows[i];
                  return CheckboxListTile(
                    dense: true,
                    value: _picked.contains(s.key),
                    controlAffinity: ListTileControlAffinity.leading,
                    onChanged: (v) => setState(() => v == true ? _picked.add(s.key) : _picked.remove(s.key)),
                    title: Text(s.displayName,
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(
                      tr('${s.productCode} · kho đến ${_fq(s.toQty)}/tối thiểu ${_fq(s.minQty)}'
                          '${s.maxQty > 0 ? ' (tối đa ${_fq(s.maxQty)})' : ''} · kho đi ${_fq(s.fromQty)}'),
                      style: const TextStyle(fontSize: 12),
                    ),
                    secondary: Text('+${_fq(s.suggestQty)} ${s.unitName}',
                        style: const TextStyle(fontWeight: FontWeight.w800, color: PosTheme.kiotBlue)),
                  );
                },
              ),
            ),
          ],
          _panelFooter([
            Expanded(
              child: Text(tr('Đã chọn ${_picked.length}'), style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            FilledButton.icon(
              onPressed: _picked.isEmpty
                  ? null
                  : () => Navigator.pop(context, _rows.where((s) => _picked.contains(s.key)).toList()),
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('Thêm vào phiếu')),
            ),
          ]),
        ],
      ),
    );
  }
}
