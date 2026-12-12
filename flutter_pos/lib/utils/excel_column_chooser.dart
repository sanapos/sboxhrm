import 'package:flutter/material.dart';

import '../widgets/report_column_picker.dart';

/// Kết quả chọn cột cho file Excel: tiêu đề + dữ liệu đã sắp lại theo lựa chọn.
class ExcelColumnChoice {
  const ExcelColumnChoice(this.headers, this.rows);
  final List<String> headers;
  final List<List<dynamic>> rows;
}

/// Hộp «Chọn cột xuất Excel»: tích / bỏ cột, kéo đổi thứ tự, nhớ lựa chọn theo từng báo cáo (máy này).
///
/// Khóa cột = tiêu đề cột (tiêu đề trùng được đánh số #2, #3…), nên báo cáo đổi / thêm cột thì
/// cột mới tự hiện ở cuối, cột cũ không còn thì bị bỏ khỏi lựa chọn đã nhớ.
/// Trả null khi người dùng hủy. Bảng ≤ 2 cột thì bỏ qua hộp, xuất nguyên bản.
class ExcelColumnChooser {
  static const _prefPrefix = 'excel_export_cols_v1_';

  static List<String> keysFor(List<String> headers) {
    final seen = <String, int>{};
    return [
      for (final h in headers)
        () {
          final base = h.trim().isEmpty ? '(trống)' : h.trim();
          final n = (seen[base] ?? 0) + 1;
          seen[base] = n;
          return n == 1 ? base : '$base #$n';
        }(),
    ];
  }

  static Future<ExcelColumnChoice?> choose(
    BuildContext context, {
    required String prefKey,
    required String title,
    required List<String> headers,
    required List<List<dynamic>> rows,
  }) async {
    if (headers.length <= 2) return ExcelColumnChoice(headers, rows);
    final keys = keysFor(headers);
    final defs = [
      for (var i = 0; i < keys.length; i++) ReportColumnDef(keys[i], keys[i]),
    ];
    final storeKey = '$_prefPrefix$prefKey';
    final saved = await ReportColumnPrefs.load(storeKey, defs);
    if (!context.mounted) return null;
    final picked = await showReportColumnPicker(
      context,
      title: 'Chọn cột xuất Excel',
      defs: defs,
      initial: saved,
      confirmLabel: 'Xuất Excel',
      showRemember: true,
    );
    if (picked == null) return null;
    final layout = picked.layout.normalized(defs);
    if (picked.remember) {
      await ReportColumnPrefs.save(storeKey, layout);
    }
    final visible = layout.visibleOrder;
    if (visible.isEmpty) return null;
    return ExcelColumnChoice(
      projectReportColumns<String>(headers, keys, visible),
      [
        for (final r in rows)
          projectReportColumns<dynamic>(_pad(r, keys.length), keys, visible),
      ],
    );
  }

  /// Cho file Excel dựng ở server: hỏi cột theo [defs] (khóa = khóa cột API hiểu), trả danh sách khóa
  /// đang hiện theo thứ tự để gửi lên tham số `columns`. Null = hủy.
  static Future<List<String>?> chooseKeys(
    BuildContext context, {
    required String prefKey,
    required List<ReportColumnDef> defs,
  }) async {
    final storeKey = '$_prefPrefix$prefKey';
    final saved = await ReportColumnPrefs.load(storeKey, defs);
    if (!context.mounted) return null;
    final picked = await showReportColumnPicker(
      context,
      title: 'Chọn cột xuất Excel',
      defs: defs,
      initial: saved,
      confirmLabel: 'Xuất Excel',
      showRemember: true,
    );
    if (picked == null) return null;
    final layout = picked.layout.normalized(defs);
    if (picked.remember) await ReportColumnPrefs.save(storeKey, layout);
    final keys = layout.visibleOrder;
    return keys.isEmpty ? null : keys;
  }

  /// Dòng ngắn hơn số cột (vd. dòng ghi chú) được bù ô trống để không lệch cột.
  static List<dynamic> _pad(List<dynamic> row, int n) {
    if (row.length == n) return row;
    if (row.length > n) return row.sublist(0, n);
    return [...row, for (var i = row.length; i < n; i++) null];
  }
}
