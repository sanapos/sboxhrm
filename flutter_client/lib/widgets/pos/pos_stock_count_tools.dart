import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/pos_product.dart';
import '../../models/pos_stock_count.dart';
import '../../services/api_service.dart';
import '../../utils/file_saver.dart' as file_saver;
import '../api_action.dart';
import '../notification_overlay.dart';
import 'pos_doc_line_import_sheet.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Lựa chọn khi tạo phiếu kiểm kho (phạm vi hàng + kiểm mù) → thân `POST api/pos/stock/counts`.
class PosStockCountCreateOptions {
  const PosStockCountCreateOptions({
    this.scope = 'empty',
    this.categoryIds = const [],
    this.locationIds = const [],
    this.onlyInStock = false,
    this.isBlind = false,
  });

  /// all | categories | in-stock | locations | empty
  final String scope;
  final List<String> categoryIds;
  final List<String> locationIds;
  final bool onlyInStock;
  final bool isBlind;

  bool get isEmpty => scope == 'empty';

  Map<String, dynamic> toJson({String? note}) => {
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
        'scope': scope,
        if (scope == 'categories') 'categoryIds': categoryIds,
        if (scope == 'locations') 'storageLocationIds': locationIds,
        if (onlyInStock) 'onlyInStock': true,
        if (isBlind) 'isBlind': true,
      };
}

/// Hộp «Tạo phiếu kiểm»: Tất cả hàng / Theo nhóm hàng / Chỉ hàng còn tồn / Theo vị trí kệ / Trống (tự thêm) + kiểm mù.
/// Trả null khi bấm Hủy.
Future<PosStockCountCreateOptions?> showPosStockCountCreateDialog(
    BuildContext context, ApiService api) async {
  final results = await Future.wait([api.getPosProductCategories(), api.getPosStorageLocations()]);
  List<PosCatalogItem> parse(Map<String, dynamic> r) => r['isSuccess'] == true && r['data'] is List
      ? (r['data'] as List)
          .whereType<Map>()
          .map((e) => PosCatalogItem.fromJson(Map<String, dynamic>.from(e)))
          .toList()
      : <PosCatalogItem>[];
  final categories = parse(results[0]);
  final locations = parse(results[1]);
  if (!context.mounted) return null;

  // Nhóm con hiện «Cha › Con» — chọn nhóm cha là kiểm cả nhóm con.
  final byId = {for (final c in categories) c.id: c};
  String catLabel(PosCatalogItem c) {
    final parts = <String>[c.name];
    var p = c.parentId;
    for (var i = 0; i < 5 && p != null && byId[p] != null; i++) {
      parts.insert(0, byId[p]!.name);
      p = byId[p]!.parentId;
    }
    return parts.join(' › ');
  }

  final sortedCats = [...categories]..sort((a, b) => catLabel(a).compareTo(catLabel(b)));

  var scope = 'all';
  final catIds = <String>{};
  final locIds = <String>{};
  var onlyInStock = false;
  var isBlind = false;

  return showDialog<PosStockCountCreateOptions>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) {
        Widget option(String value, String title, String subtitle) => RadioListTile<String>(
              value: value,
              groupValue: scope,
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(tr(title)),
              subtitle: Text(tr(subtitle), style: const TextStyle(fontSize: 12)),
              onChanged: (v) => setD(() => scope = v ?? scope),
            );
        final canCreate = switch (scope) {
          'categories' => catIds.isNotEmpty,
          'locations' => locIds.isNotEmpty,
          _ => true,
        };
        return AlertDialog(
          title: Text(tr('Tạo phiếu kiểm')),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  option('all', 'Tất cả hàng', 'Mọi hàng quản lý tồn kho'),
                  option('categories', 'Theo nhóm hàng', 'Chọn một hoặc nhiều nhóm (gồm cả nhóm con)'),
                  if (scope == 'categories')
                    Padding(
                      padding: const EdgeInsets.only(left: 8, bottom: 8),
                      child: sortedCats.isEmpty
                          ? Text(tr('Chưa có nhóm hàng'))
                          : Wrap(spacing: 6, runSpacing: 6, children: [
                              for (final c in sortedCats)
                                FilterChip(
                                  label: Text(catLabel(c)),
                                  selected: catIds.contains(c.id),
                                  onSelected: (v) =>
                                      setD(() => v ? catIds.add(c.id) : catIds.remove(c.id)),
                                ),
                            ]),
                    ),
                  if (locations.isNotEmpty) ...[
                    option('locations', 'Theo vị trí / kệ', 'Hàng đặt ở các vị trí kho / kệ đã chọn'),
                    if (scope == 'locations')
                      Padding(
                        padding: const EdgeInsets.only(left: 8, bottom: 8),
                        child: Wrap(spacing: 6, runSpacing: 6, children: [
                          for (final l in locations)
                            FilterChip(
                              label: Text(l.name),
                              selected: locIds.contains(l.id),
                              onSelected: (v) =>
                                  setD(() => v ? locIds.add(l.id) : locIds.remove(l.id)),
                            ),
                        ]),
                      ),
                  ],
                  option('in-stock', 'Chỉ hàng còn tồn', 'Bỏ qua hàng đang tồn 0 ở chi nhánh này'),
                  option('empty', 'Trống (tự thêm)', 'Tự tìm / quét hàng cần kiểm'),
                  if (scope == 'categories' || scope == 'locations')
                    CheckboxListTile(
                      value: onlyInStock,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(tr('Chỉ hàng còn tồn')),
                      onChanged: (v) => setD(() => onlyInStock = v ?? false),
                    ),
                  const Divider(),
                  SwitchListTile(
                    value: isBlind,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(tr('Kiểm mù')),
                    subtitle: Text(
                        tr('Nhân viên đếm không thấy tồn kho, chênh lệch — chỉ nhập số đếm'),
                        style: const TextStyle(fontSize: 12)),
                    onChanged: (v) => setD(() => isBlind = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: canCreate
                  ? () => Navigator.pop(
                        ctx,
                        PosStockCountCreateOptions(
                          scope: scope,
                          categoryIds: catIds.toList(),
                          locationIds: locIds.toList(),
                          onlyInStock: onlyInStock && (scope == 'categories' || scope == 'locations'),
                          isBlind: isBlind,
                        ),
                      )
                  : null,
              child: Text(tr('Tạo phiếu')),
            ),
          ],
        );
      },
    ),
  );
}

/// Bấm «Cân bằng kho» khi còn dòng chưa đếm → chọn cách xử lý: 'keep' | 'remove' | 'zero'; null = quay lại kiểm.
Future<String?> showPosStockCountUncountedDialog(BuildContext context, int uncounted) {
  return showDialog<String>(
    context: context,
    builder: (ctx) {
      Widget choice(String value, IconData icon, String title, String subtitle, {Color? color}) => Card(
            margin: const EdgeInsets.only(bottom: 8),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: (color ?? Colors.blueGrey).withOpacity(0.35)),
            ),
            elevation: 0,
            child: ListTile(
              leading: Icon(icon, color: color),
              title: Text(tr(title), style: TextStyle(fontWeight: FontWeight.w600, color: color)),
              subtitle: Text(tr(subtitle), style: const TextStyle(fontSize: 12)),
              onTap: () => Navigator.pop(ctx, value),
            ),
          );
      return AlertDialog(
        title: Text(tr('Còn $uncounted dòng chưa đếm')),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('Chọn cách xử lý các dòng chưa nhập số đếm khi cân bằng kho:')),
                const SizedBox(height: 12),
                choice('keep', Icons.check_circle_outline, 'Coi như khớp — giữ nguyên tồn',
                    'Tồn kho của các dòng này không đổi'),
                choice('remove', Icons.playlist_remove, 'Bỏ khỏi phiếu',
                    'Xóa các dòng chưa đếm rồi cân bằng phần còn lại'),
                choice('zero', Icons.warning_amber_rounded, 'Coi là 0 — trừ hết tồn',
                    'Tồn kho của $uncounted mặt hàng này sẽ về 0. Chỉ chọn khi chắc chắn đã hết hàng.',
                    color: Colors.red.shade700),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Quay lại kiểm'))),
        ],
      );
    },
  );
}

/// «Nhập từ Excel / Dán»: đọc file / dán → chọn Đặt số đếm / Cộng thêm → máy chủ áp một lần. Trả phiếu mới (null = hủy / lỗi).
Future<PosStockCount?> importPosStockCountLinesFromFile(
  BuildContext context,
  ApiService api,
  String countId, {
  String? branchId,
}) async {
  final picked = await showPosDocLineImportSheet(
    context,
    purpose: 'count',
    branchId: branchId,
    title: tr('Nhập số đếm từ Excel / Dán'),
  );
  if (picked == null || !context.mounted) return null;
  final lines = picked.where((l) => l.ok && (l.productId ?? '').isNotEmpty).toList();
  if (lines.isEmpty) {
    NotificationOverlayManager().showWarning(
        title: tr('Không có dòng hợp lệ'), message: tr('Không có dòng hàng nào khớp danh mục để nhập'));
    return null;
  }

  final mode = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Nhập ${lines.length} dòng số đếm')),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_note),
              title: Text(tr('Đặt số đếm')),
              subtitle: Text(tr('Số đếm = số trong file (ghi đè số đã đếm)')),
              onTap: () => Navigator.pop(ctx, 'set'),
            ),
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: Text(tr('Cộng thêm')),
              subtitle: Text(tr('Cộng số trong file vào số đã đếm')),
              onTap: () => Navigator.pop(ctx, 'add'),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy')))],
    ),
  );
  if (mode == null || !context.mounted) return null;

  final res = await api.importPosStockCountLines(countId, mode, [
    for (final l in lines)
      {
        'productId': l.productId,
        if ((l.variantId ?? '').isNotEmpty) 'variantId': l.variantId,
        if ((l.unitId ?? '').isNotEmpty) 'unitId': l.unitId,
        if (l.conversionRate > 0 && l.conversionRate != 1) 'conversionRate': l.conversionRate,
        'qty': l.qty,
      },
  ]);
  if (res['isSuccess'] != true || res['data'] is! Map) {
    NotificationOverlayManager().showError(
        title: 'Không nhập được số đếm', message: res['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    return null;
  }
  final d = Map<String, dynamic>.from(res['data'] as Map);
  final updated = ((d['updated'] ?? d['Updated']) as num?)?.toInt() ?? 0;
  final created = ((d['created'] ?? d['Created']) as num?)?.toInt() ?? 0;
  final errors = ((d['errors'] ?? d['Errors']) as List?)?.map((e) => '$e').toList() ?? const <String>[];
  final done = '$updated dòng cập nhật, $created dòng mới';
  if (errors.isEmpty) {
    NotificationOverlayManager().showSuccess(title: 'Đã nhập số đếm', message: done);
  } else {
    unawaited(showNotAllDone(
      context.mounted ? context : null,
      title: 'Còn dòng chưa nhập được',
      done: done,
      reasons: errors,
      next: mode == 'add'
          ? 'Sửa rồi chỉ nhập lại các dòng này. Nhập lại cả tệp thì số đếm bị cộng hai lần.'
          : 'Sửa các dòng này rồi nhập lại.',
    ));
  }
  final count = d['count'] ?? d['Count'];
  return count is Map ? PosStockCount.fromJson(Map<String, dynamic>.from(count)) : null;
}

/// «Xuất Excel» một phiếu kiểm kho.
Future<void> exportPosStockCountExcel(ApiService api, String countId, String countNo) async {
  final res = await api.exportPosInventoryDocExcel('stock-count', countId);
  if (res['isSuccess'] == true && res['data'] != null) {
    final name = 'KiemKho_${countNo.isEmpty ? countId.substring(0, 8) : countNo}.xlsx';
    await file_saver.saveFileBytes(List<int>.from(res['data'] as List), name,
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
    NotificationOverlayManager().showSuccess(title: tr('Đã xuất Excel'), message: name);
  } else {
    NotificationOverlayManager().showError(
        title: tr('Xuất Excel thất bại'), message: res['message']?.toString() ?? tr('Vui lòng thử lại'));
  }
}
