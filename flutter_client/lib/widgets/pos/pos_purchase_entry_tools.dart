import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/pos_doc_line.dart';
import '../../services/api_service.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../notification_overlay.dart';
import 'pos_doc_line_import_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Công cụ nhập nhanh cho phiếu nhập hàng / trả hàng nhập (màn máy tính + màn điện thoại):
/// giá nhập gần nhất theo NCC, cảnh báo lệch giá, nhập Excel / dán, file mẫu, xuất Excel,
/// lưu nháp trên máy cho phiếu mới chưa lưu.

const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
const _warnColor = Color(0xFFB45309);
const _warnBg = Color(0xFFFFF7ED);

/// Ngưỡng cảnh báo giá nhập lệch so với giá gần nhất (%).
const double kPosPurchasePriceDeviationPct = 20;

/// Loại chứng từ cho API xuất Excel / khóa nháp.
const kPosDocKindPurchaseReceipt = 'purchase-receipt';
const kPosDocKindPurchaseReturn = 'purchase-return';

// ───────────────────────── Giá nhập gần nhất ─────────────────────────

/// Một dòng `GET api/pos/purchase-receipts/last-prices`.
class PosLastPurchasePrice {
  const PosLastPurchasePrice({
    required this.productId,
    this.variantId,
    this.unitName = '',
    this.price = 0,
    this.netPrice = 0,
    this.basePrice = 0,
    this.vatRate = 0,
    this.priceIncludesVat = false,
    this.discount = 0,
    this.receiptNo = '',
    this.date,
    this.sameSupplier = true,
  });

  final String productId;
  final String? variantId;
  final String unitName;

  /// Đơn giá như đã nhập trên phiếu (gồm VAT nếu dòng nhập «giá gồm VAT»).
  final double price;

  /// Đơn giá chưa VAT theo ĐVT của dòng.
  final double netPrice;

  /// Đơn giá chưa VAT theo đơn vị cơ bản.
  final double basePrice;
  final double vatRate;
  final bool priceIncludesVat;

  /// Chiết khấu trên 1 đơn vị.
  final double discount;
  final String receiptNo;
  final DateTime? date;

  /// false = giá lấy từ NCC khác (NCC đang chọn chưa từng nhập hàng này). Chưa chọn NCC thì luôn true.
  final bool sameSupplier;

  static double _n(dynamic v) {
    if (v is num) return v.toDouble();
    return double.tryParse('${v ?? ''}'.trim()) ?? 0;
  }

  static String? _s(dynamic v) {
    final s = v?.toString().trim();
    return s == null || s.isEmpty ? null : s;
  }

  static PosLastPurchasePrice? fromJson(Map j, {required bool sameSupplier}) {
    final pid = _s(j['productId']);
    if (pid == null) return null;
    final rawIncl = j['priceIncludesVat'];
    return PosLastPurchasePrice(
      productId: pid,
      variantId: _s(j['variantId']),
      unitName: j['unitName']?.toString() ?? '',
      price: _n(j['price']),
      netPrice: _n(j['netPrice']),
      basePrice: _n(j['basePrice']),
      vatRate: _n(j['vatRate']),
      priceIncludesVat: rawIncl == true || rawIncl?.toString().toLowerCase() == 'true',
      discount: _n(j['discount']),
      receiptNo: j['receiptNo']?.toString() ?? '',
      date: DateTime.tryParse(j['date']?.toString() ?? '')?.toLocal(),
      sameSupplier: sameSupplier,
    );
  }
}

/// Giá gợi ý cho một dòng (đã quy theo ĐVT đang chọn).
class PosPurchasePriceHint {
  const PosPurchasePriceHint({
    required this.price,
    required this.netPrice,
    required this.vatRate,
    required this.includesVat,
    required this.source,
    required this.exactUnit,
  });

  /// Giá đặt vào ô đơn giá (gồm VAT nếu [includesVat]).
  final double price;

  /// Giá chưa VAT theo ĐVT đang chọn — dùng để so lệch.
  final double netPrice;
  final double vatRate;
  final bool includesVat;
  final PosLastPurchasePrice source;

  /// false = khác ĐVT, quy đổi từ giá đơn vị cơ bản.
  final bool exactUnit;

  /// % lệch của giá chưa VAT đang nhập so với giá gần nhất (null = không so được).
  double? deviationPct(double typedNetPrice) {
    if (netPrice <= 0 || typedNetPrice <= 0) return null;
    return (typedNetPrice - netPrice) / netPrice * 100;
  }
}

/// Bộ nhớ giá nhập gần nhất theo hàng cho NCC đang chọn (thiếu thì lấy của NCC bất kỳ).
class PosLastPurchasePriceBook {
  String? _supplierId;
  final _rows = <String, List<PosLastPurchasePrice>>{};
  final _queried = <String>{};
  int _generation = 0;

  String? get supplierId => _supplierId;

  /// Đổi NCC → bỏ giá đã nạp. Trả về true nếu NCC thật sự đổi.
  bool setSupplier(String? supplierId) {
    final id = (supplierId == null || supplierId.trim().isEmpty) ? null : supplierId;
    if (id == _supplierId) return false;
    _supplierId = id;
    _rows.clear();
    _queried.clear();
    _generation++;
    return true;
  }

  Future<Map<String, List<PosLastPurchasePrice>>?> _fetch(
      ApiService api, List<String> ids, String? supplierId, {required bool sameSupplier}) async {
    final res = await api.getPosPurchaseLastPrices(ids, supplierId: supplierId);
    if (res['isSuccess'] != true) return null;
    final data = res['data'];
    final list = data is List ? data : (data is Map ? (data['items'] ?? data['rows']) : null);
    final out = <String, List<PosLastPurchasePrice>>{};
    if (list is List) {
      for (final e in list) {
        if (e is! Map) continue;
        final p = PosLastPurchasePrice.fromJson(e, sameSupplier: sameSupplier);
        if (p != null) out.putIfAbsent(p.productId, () => []).add(p);
      }
    }
    return out;
  }

  /// Nạp giá cho các hàng chưa nạp. Trả về true nếu có giá mới.
  Future<bool> ensure(ApiService api, Iterable<String> productIds) async {
    final need = productIds.where((e) => e.trim().isNotEmpty && !_queried.contains(e)).toSet().toList();
    if (need.isEmpty) return false;
    final gen = _generation;
    final sup = _supplierId;
    var added = false;
    // ~150 mã / lần: giữ URL dưới giới hạn dòng yêu cầu của máy chủ.
    for (var i = 0; i < need.length; i += 150) {
      final chunk = need.sublist(i, math.min(i + 150, need.length));
      // Chưa chọn NCC: giá của NCC bất kỳ coi như «đúng NCC» (không ghi «NCC khác»).
      final got = await _fetch(api, chunk, sup, sameSupplier: true);
      if (gen != _generation || got == null) return added;
      final missing = chunk.where((id) => !got.containsKey(id)).toList();
      if (sup != null && missing.isNotEmpty) {
        final other = await _fetch(api, missing, null, sameSupplier: false);
        if (gen != _generation) return added;
        if (other != null) got.addAll(other);
      }
      _rows.addAll(got);
      _queried.addAll(chunk);
      if (got.isNotEmpty) added = true;
    }
    return added;
  }

  static String _norm(String? s) => (s ?? '').trim().toLowerCase();

  /// Giá gợi ý cho (hàng, biến thể, ĐVT). [conversionRate] = số đơn vị cơ bản / 1 ĐVT đang chọn.
  PosPurchasePriceHint? hint(
    String productId, {
    String? variantId,
    required String unitName,
    double conversionRate = 1,
  }) {
    final rows = _rows[productId];
    if (rows == null || rows.isEmpty) return null;
    final sameVariant = rows.where((r) => (r.variantId ?? '') == (variantId ?? '')).toList();
    final exact = sameVariant.where((r) => _norm(r.unitName) == _norm(unitName)).firstOrNull;
    if (exact != null) {
      final incl = exact.priceIncludesVat && exact.vatRate > 0;
      return PosPurchasePriceHint(
        price: exact.price,
        netPrice: exact.netPrice > 0 ? exact.netPrice : exact.price,
        vatRate: exact.vatRate,
        includesVat: incl,
        source: exact,
        exactUnit: true,
      );
    }
    if (sameVariant.isEmpty) return null;
    // Khác ĐVT (lần trước nhập theo lon, nay nhập theo thùng): quy từ giá đơn vị cơ bản của phiếu mới nhất.
    sameVariant.sort((a, b) => (b.date ?? DateTime(2000)).compareTo(a.date ?? DateTime(2000)));
    final latest = sameVariant.first;
    if (latest.basePrice <= 0) return null;
    final rate = conversionRate > 0 ? conversionRate : 1;
    final net = (latest.basePrice * rate).roundToDouble();
    final incl = latest.priceIncludesVat && latest.vatRate > 0;
    return PosPurchasePriceHint(
      price: incl ? (net * (1 + latest.vatRate / 100)).roundToDouble() : net,
      netPrice: net,
      vatRate: latest.vatRate,
      includesVat: incl,
      source: latest,
      exactUnit: false,
    );
  }
}

/// Câu cảnh báo lệch giá đầy đủ.
String posPriceDeviationMessage(PosPurchasePriceHint hint, double pct) {
  final money = NumberFormat('#,##0', 'vi_VN');
  final sign = pct > 0 ? '+' : '−';
  final pctText = '$sign${pct.abs().toStringAsFixed(0)}%';
  final src = hint.source;
  final details = <String>[
    '${money.format(hint.price)} đ${hint.includesVat ? ' ${tr('(gồm VAT)')}' : ''}',
    if (src.receiptNo.isNotEmpty) src.receiptNo,
    if (src.date != null) DateFormat('dd/MM/yyyy').format(src.date!),
    if (!src.sameSupplier) tr('NCC khác'),
  ].join(' · ');
  return '${tr('Lệch $pctText so với giá nhập gần nhất')} ($details)';
}

/// Nhãn cảnh báo nhỏ khi giá đang nhập lệch hơn [kPosPurchasePriceDeviationPct]% so với giá nhập gần nhất.
/// [compact]: chỉ «Lệch +25%» (bảng máy tính, rê chuột xem chi tiết); điện thoại hiện cả câu.
class PosPriceDeviationBadge extends StatelessWidget {
  const PosPriceDeviationBadge({
    super.key,
    required this.hint,
    required this.typedNetPrice,
    this.compact = false,
  });

  final PosPurchasePriceHint? hint;
  final double typedNetPrice;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final h = hint;
    final pct = h?.deviationPct(typedNetPrice);
    if (h == null || pct == null || pct.abs() <= kPosPurchasePriceDeviationPct) {
      return const SizedBox.shrink();
    }
    final full = posPriceDeviationMessage(h, pct);
    final sign = pct > 0 ? '+' : '−';
    final text = compact ? tr('Lệch $sign${pct.abs().toStringAsFixed(0)}%') : full;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Tooltip(
        message: full,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: _warnBg,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: _warnColor.withOpacity(0.35)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.warning_amber_rounded, size: 13, color: _warnColor),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  text,
                  maxLines: compact ? 1 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11, color: _warnColor, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ───────────────────────── Nhập Excel / dán ─────────────────────────

/// Giá cho một dòng nhập từ Excel / dán.
class PosImportedLinePrice {
  const PosImportedLinePrice(
    this.price, {
    required this.fromFile,
    this.includesVat = false,
    this.vatRate,
  });

  final double price;

  /// true = giá ghi trong file (không tự đổi khi đổi NCC).
  final bool fromFile;
  final bool includesVat;
  final double? vatRate;
}

bool _near(double a, double? b) => b != null && (a - b).abs() < 0.5;

/// Phiếu nhập: giữ giá trong file; file không có giá (máy chủ tự điền giá gần nhất / giá vốn)
/// → dùng giá nhập gần nhất của NCC (kể cả cờ «giá gồm VAT»).
PosImportedLinePrice posImportedReceiptPrice(PosDocLineResolved r, PosPurchasePriceHint? hint) {
  final p = r.price;
  final serverDefault = p == null ||
      _near(p, r.lastPurchasePrice) ||
      (r.lastPurchasePrice == null && _near(p, r.costPrice));
  if (!serverDefault) {
    return PosImportedLinePrice(p, fromFile: true, vatRate: r.vatRate ?? hint?.vatRate);
  }
  if (hint != null) {
    // File ghi thuế suất khác lần nhập trước → giá chưa VAT + thuế suất của file.
    if (r.vatRate != null && hint.includesVat && r.vatRate != hint.vatRate) {
      return PosImportedLinePrice(hint.netPrice, fromFile: false, vatRate: r.vatRate);
    }
    return PosImportedLinePrice(hint.price,
        fromFile: false, includesVat: hint.includesVat, vatRate: r.vatRate ?? hint.vatRate);
  }
  return PosImportedLinePrice(p ?? r.costPrice, fromFile: false, vatRate: r.vatRate);
}

/// Phiếu trả hàng nhập: giá chưa VAT (file → giá nhập gần nhất của NCC → giá vốn), quy theo [rate].
PosImportedLinePrice posImportedReturnPrice(PosDocLineResolved r, PosPurchasePriceHint? hint,
    {double rate = 1}) {
  final div = rate > 0 ? rate : 1;
  // Thuế suất chỉ lấy theo lần nhập của đúng NCC; còn lại để trống — máy chủ tự lấy theo lần nhập gần nhất.
  final hintVat = hint != null && hint.source.sameSupplier ? hint.vatRate : null;
  if (r.price != null) {
    return PosImportedLinePrice(r.price! / div, fromFile: true, vatRate: r.vatRate ?? hintVat);
  }
  if (hint != null) {
    return PosImportedLinePrice(hint.netPrice, fromFile: false, vatRate: r.vatRate ?? hintVat);
  }
  return PosImportedLinePrice(r.costPrice / div, fromFile: false, vatRate: r.vatRate);
}

/// Mở hộp «Nhập từ Excel / Dán» → các dòng hợp lệ đã chọn (null / rỗng = hủy).
Future<List<PosDocLineResolved>> posPickPurchaseDocLines(
  BuildContext context, {
  required bool isReturn,
  String? supplierId,
}) async {
  final lines = await showPosDocLineImportSheet(
    context,
    purpose: isReturn ? 'purchase-return' : 'purchase',
    branchId: ApiService.currentBranchId,
    supplierId: supplierId,
    title: isReturn ? tr('Trả hàng nhập từ Excel / Dán') : tr('Nhập hàng từ Excel / Dán'),
  );
  if (lines == null) return const [];
  return [
    for (final l in lines)
      if (l.ok && (l.productId ?? '').isNotEmpty) l,
  ];
}

/// Thông báo sau khi thêm dòng từ Excel.
void posNotifyImportedLines({required int added, required int merged}) {
  if (added == 0 && merged == 0) return;
  NotificationOverlayManager().showSuccess(
    title: tr('Đã nhập hàng loạt'),
    message: merged > 0
        ? tr('Thêm $added dòng, cộng dồn số lượng $merged dòng trùng')
        : tr('Thêm $added dòng'),
  );
}

/// Tải file mẫu nhập dòng hàng.
Future<void> posDownloadPurchaseTemplate({required bool isReturn}) async {
  final purpose = isReturn ? 'purchase-return' : 'purchase';
  final res = await ApiService().downloadPosDocLineTemplate(purpose);
  if (res['isSuccess'] == true && res['data'] is List) {
    final bytes = Uint8List.fromList(List<int>.from(res['data'] as List));
    await file_saver.saveFileBytes(
        bytes, isReturn ? 'Mau_tra_hang_nhap.xlsx' : 'Mau_nhap_hang.xlsx', _xlsxMime);
    NotificationOverlayManager().showSuccess(title: tr('File mẫu'), message: tr('Đã tải file mẫu'));
  } else {
    NotificationOverlayManager().showError(
      title: tr('Tải file mẫu thất bại'),
      message: res['message']?.toString() ?? tr('Vui lòng thử lại'),
    );
  }
}

/// Xuất một phiếu đã lưu ra Excel. [kind]: [kPosDocKindPurchaseReceipt] | [kPosDocKindPurchaseReturn].
Future<void> posExportPurchaseDocExcel(String kind, String id, String docNo) async {
  final res = await ApiService().exportPosInventoryDocExcel(kind, id);
  if (res['isSuccess'] == true && res['data'] is List) {
    final bytes = Uint8List.fromList(List<int>.from(res['data'] as List));
    final no = docNo.trim().isEmpty ? id.substring(0, math.min(8, id.length)) : docNo.trim();
    final safe = no.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    final prefix = kind == kPosDocKindPurchaseReturn ? 'PhieuTraHangNhap' : 'PhieuNhapHang';
    await file_saver.saveFileBytes(bytes, '${prefix}_$safe.xlsx', _xlsxMime);
    NotificationOverlayManager().showSuccess(title: tr('Xuất Excel'), message: tr('Đã xuất phiếu $no'));
  } else {
    NotificationOverlayManager().showError(
      title: tr('Xuất Excel thất bại'),
      message: res['message']?.toString() ?? tr('Vui lòng thử lại'),
    );
  }
}

/// Lệnh trong menu công cụ nhập.
enum PosPurchaseEntryAction { importLines, template, exportExcel, loadLast }

/// Menu «Excel / tiện ích»: nhập từ Excel / dán, tải file mẫu, xuất Excel phiếu đã lưu,
/// lấy lại phiếu gần nhất của NCC (phiếu nhập).
class PosPurchaseEntryMenu extends StatelessWidget {
  const PosPurchaseEntryMenu({
    super.key,
    required this.onSelected,
    this.canImport = true,
    this.canExport = false,
    this.showLoadLast = false,
    this.canLoadLast = false,
    this.iconColor,
  });

  final ValueChanged<PosPurchaseEntryAction> onSelected;
  final bool canImport;
  final bool canExport;
  final bool showLoadLast;
  final bool canLoadLast;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    PopupMenuItem<PosPurchaseEntryAction> item(
            PosPurchaseEntryAction a, IconData icon, String label, bool enabled) =>
        PopupMenuItem(
          value: a,
          enabled: enabled,
          child: Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: 12),
              Flexible(child: Text(label)),
            ],
          ),
        );
    return PopupMenuButton<PosPurchaseEntryAction>(
      tooltip: tr('Excel và tiện ích nhập'),
      icon: Icon(Icons.more_vert, color: iconColor),
      onSelected: onSelected,
      itemBuilder: (_) => [
        if (canImport)
          item(PosPurchaseEntryAction.importLines, Icons.upload_file_outlined,
              tr('Nhập từ Excel / Dán'), true),
        if (canImport)
          item(PosPurchaseEntryAction.template, Icons.download_outlined, tr('Tải file mẫu'), true),
        item(PosPurchaseEntryAction.exportExcel, Icons.grid_on_outlined,
            canExport ? tr('Xuất Excel') : tr('Xuất Excel (lưu phiếu trước)'), canExport),
        if (showLoadLast)
          item(PosPurchaseEntryAction.loadLast, Icons.history,
              tr('Lấy lại phiếu gần nhất của NCC'), canLoadLast),
      ],
    );
  }
}

/// Phiếu đang có dòng: hỏi thêm vào hay thay thế khi lấy lại phiếu gần nhất.
/// true = thay thế, false = thêm vào, null = hủy.
Future<bool?> posAskReplaceOrAppend(BuildContext context, {required int currentLines, required String docNo}) {
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Lấy lại phiếu gần nhất')),
      content: Text(tr('Phiếu đang có $currentLines dòng. Thay bằng hàng của phiếu $docNo hay thêm vào?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
        OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Thêm vào'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Thay thế'))),
      ],
    ),
  );
}

/// Phiếu nhập đã hoàn thành gần nhất của NCC → `{id, receiptNo}` (null + báo lỗi nếu không có).
Future<({String id, String receiptNo})?> posFindLastSupplierReceipt(String supplierId) async {
  final res = await ApiService().getPosLastPurchaseReceipt(supplierId);
  if (res['isSuccess'] != true) {
    NotificationOverlayManager().showError(
      title: 'Không tải được phiếu nhập gần nhất',
      message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.',
    );
    return null;
  }
  final d = res['data'];
  final id = d is Map ? d['id']?.toString() : null;
  if (id == null || id.isEmpty) {
    NotificationOverlayManager().showInfo(
      title: tr('Chưa có phiếu'),
      message: tr('Nhà cung cấp này chưa có phiếu nhập đã hoàn thành'),
    );
    return null;
  }
  return (id: id, receiptNo: (d as Map)['receiptNo']?.toString() ?? '');
}

/// Chạy lần lượt [tasks] tối đa [parallel] việc cùng lúc.
Future<void> posRunLimited(List<Future<void> Function()> tasks, {int parallel = 6}) async {
  var next = 0;
  Future<void> worker() async {
    while (next < tasks.length) {
      final i = next++;
      await tasks[i]();
    }
  }

  await Future.wait(List.generate(math.min(parallel, tasks.length), (_) => worker()));
}

// ───────────────────────── Nháp trên máy ─────────────────────────

/// Bản nháp phiếu mới chưa lưu (SharedPreferences, theo cửa hàng + người dùng).
class PosDocDraft {
  const PosDocDraft(this.data, this.savedAt);

  final Map<String, dynamic> data;
  final DateTime savedAt;

  List<Map<String, dynamic>> get lines => [
        for (final e in (data['lines'] as List? ?? const []))
          if (e is Map) Map<String, dynamic>.from(e),
      ];

  int get lineCount => lines.length;
}

abstract final class PosDocDraftStore {
  static const _prefix = 'pos_doc_draft_v1';

  /// Nháp quá cũ thì bỏ.
  static const _maxAge = Duration(days: 30);

  static String key(String kind, {String? storeId, String? userId}) =>
      '$_prefix:$kind:${storeId ?? '-'}:${userId ?? '-'}';

  static Future<PosDocDraft?> load(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) return null;
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final savedAt = DateTime.tryParse(m['savedAt']?.toString() ?? '') ?? DateTime.now();
      final data = m['data'];
      if (data is! Map) return null;
      if (DateTime.now().difference(savedAt) > _maxAge) {
        await prefs.remove(key);
        return null;
      }
      return PosDocDraft(Map<String, dynamic>.from(data), savedAt);
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(String key, Map<String, dynamic> data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          key, jsonEncode({'savedAt': DateTime.now().toIso8601String(), 'data': data}));
    } catch (_) {}
  }

  static Future<void> clear(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } catch (_) {}
  }
}

/// Tự lưu nháp vài giây một lần khi phiếu đổi. [capture] trả null = không còn gì để giữ (xóa nháp).
class PosDocDraftAutosaver {
  PosDocDraftAutosaver(this.key, {required this.capture, this.interval = const Duration(seconds: 3)});

  final String key;
  final Map<String, dynamic>? Function() capture;
  final Duration interval;
  Timer? _timer;
  String? _last;
  bool _stopped = false;

  void start() {
    if (_stopped) return;
    _timer ??= Timer.periodic(interval, (_) => flush());
  }

  /// Lưu ngay nếu có thay đổi (gọi được cả trong dispose — đọc dữ liệu đồng bộ trước khi ghi).
  Future<void> flush() async {
    if (_stopped) return;
    Map<String, dynamic>? data;
    try {
      data = capture();
    } catch (_) {
      return;
    }
    if (data == null) {
      if (_last != null && _last!.isNotEmpty) {
        _last = '';
        await PosDocDraftStore.clear(key);
      }
      return;
    }
    final enc = jsonEncode(data);
    if (enc == _last) return;
    _last = enc;
    await PosDocDraftStore.save(key, data);
  }

  /// Đã lưu phiếu / người dùng bỏ phiếu: xóa nháp và ngừng tự lưu.
  Future<void> discard() async {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    await PosDocDraftStore.clear(key);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
  }
}

/// Hỏi khôi phục nháp. true = khôi phục, false = bỏ nháp.
Future<bool> posAskRestoreDocDraft(BuildContext context, PosDocDraft draft) async {
  final now = DateTime.now();
  final t = draft.savedAt;
  final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
  final when = DateFormat(sameDay ? 'HH:mm' : 'HH:mm dd/MM').format(t);
  final n = draft.lineCount;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Phiếu đang soạn dở')),
      content: Text(tr('Khôi phục phiếu đang soạn dở ($n dòng, $when)?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Bỏ bản nháp'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Khôi phục'))),
      ],
    ),
  );
  return ok == true;
}

/// Như UnsavedChangesScope nhưng báo [onDiscard] khi người dùng chọn «Bỏ thay đổi» (để xóa nháp trên máy).
class PosDraftUnsavedScope extends StatelessWidget {
  const PosDraftUnsavedScope({
    super.key,
    required this.isDirty,
    required this.child,
    this.message,
    this.onDiscard,
  });

  final bool Function() isDirty;
  final Widget child;
  final String? message;
  final Future<void> Function()? onDiscard;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (!isDirty()) {
          nav.pop();
          return;
        }
        final leave = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('Dữ liệu chưa được lưu')),
            content: Text(tr(message ??
                'Bạn đã nhập dữ liệu nhưng chưa lưu. Thoát sẽ mất các thay đổi này.')),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Ở lại'))),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.red.shade600),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(tr('Bỏ thay đổi')),
              ),
            ],
          ),
        );
        if (leave != true) return;
        if (onDiscard != null) await onDiscard!();
        nav.pop();
      },
      child: child,
    );
  }
}

/// Ngày (yyyy-MM-dd) ↔ chuỗi nháp.
String? posDraftDate(DateTime? d) => d == null ? null : DateFormat('yyyy-MM-dd').format(d);

DateTime? posDraftParseDate(dynamic v) {
  final s = v?.toString();
  if (s == null || s.isEmpty) return null;
  return DateTime.tryParse(s);
}

double posDraftNum(dynamic v, [double fallback = 0]) {
  if (v is num) return v.toDouble();
  return double.tryParse('${v ?? ''}') ?? fallback;
}
