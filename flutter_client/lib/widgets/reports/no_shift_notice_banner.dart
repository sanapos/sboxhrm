import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../providers/permission_provider.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/vietnamese_font.dart';

/// Thông tin «nhân viên chưa gán ca» máy chủ trả kèm báo cáo trễ / sớm
/// (`storeHasShifts`, `noShiftEmployeeCount`, `noShiftEmployees`).
///
/// Trễ / sớm CHỈ tính theo ca gán trong Thiết lập lương: NV chưa gán ca (kể cả cửa hàng chưa tạo
/// ca nào) không bị tính — băng thông báo cho khách biết vì sao số trễ / sớm bằng 0.
class NoShiftNotice {
  const NoShiftNotice({
    required this.storeHasShifts,
    required this.count,
    required this.names,
  });

  final bool storeHasShifts;
  final int count;

  /// Tên (hoặc mã) NV chưa gán ca — tối đa ~50 theo máy chủ.
  final List<String> names;

  bool get hasIssue => count > 0;

  /// Đọc từ phản hồi API (`data` của báo cáo / Tổng quan); không có trường → null.
  static NoShiftNotice? fromJson(dynamic json) {
    if (json is! Map) return null;
    final rawCount = json['noShiftEmployeeCount'];
    if (rawCount == null && json['storeHasShifts'] == null) return null;
    final count = rawCount is num ? rawCount.toInt() : int.tryParse('$rawCount') ?? 0;
    final names = <String>[];
    final list = json['noShiftEmployees'];
    if (list is List) {
      final people = <(String, String)>[];
      for (final e in list) {
        if (e is! Map) continue;
        people.add(((e['employeeName'] ?? '').toString().trim(), (e['employeeCode'] ?? '').toString().trim()));
      }
      // Tên trùng (vd 2 người «Lan») → kèm mã NV để khách biết là ai.
      final nameCount = <String, int>{};
      for (final p in people) {
        if (p.$1.isNotEmpty) nameCount[p.$1] = (nameCount[p.$1] ?? 0) + 1;
      }
      for (final (name, code) in people) {
        final label = name.isEmpty
            ? code
            : ((nameCount[name] ?? 0) > 1 && code.isNotEmpty ? '$name ($code)' : name);
        if (label.isNotEmpty) names.add(label);
      }
    }
    return NoShiftNotice(
      storeHasShifts: json['storeHasShifts'] != false,
      count: count,
      names: names,
    );
  }

  /// Nội dung thông báo (đã dịch); [maxNames] tên đầu, còn lại «và N người khác».
  String message({int maxNames = 5}) {
    if (!storeHasShifts) {
      return tr('Chưa thiết lập ca làm việc nên hệ thống chưa tính đi trễ / về sớm. '
          'Vào Thiết lập lương để tạo ca và gán ca cho nhân viên.');
    }
    final shown = names.take(maxNames).toList();
    final rest = count - shown.length;
    var list = shown.join(', ');
    if (rest > 0) {
      list += tr('… và {n} người khác').replaceAll('{n}', '$rest');
    }
    final head = tr('{n} nhân viên chưa được gán ca trong Thiết lập lương nên không tính đi trễ / về sớm')
        .replaceAll('{n}', '$count');
    return list.isEmpty ? '$head.' : '$head: $list';
  }

  /// Trạng thái rỗng của báo cáo trễ / sớm khi không có dòng nào vì chưa gán ca.
  String emptyStateMessage() {
    if (!storeHasShifts) {
      return tr('Chưa có dữ liệu đi trễ / về sớm vì cửa hàng chưa thiết lập ca làm việc. '
          'Vào Thiết lập lương để tạo ca và gán ca cho nhân viên.');
    }
    return tr('Không có lượt đi trễ / về sớm. Lưu ý: {n} nhân viên chưa được gán ca nên không được tính.')
        .replaceAll('{n}', '$count');
  }
}

/// Băng cảnh báo nhẹ (không chặn màn) khi có NV chưa gán ca; ẩn khi [notice] null / không có vấn đề.
class NoShiftNoticeBanner extends StatelessWidget {
  const NoShiftNoticeBanner({
    super.key,
    required this.notice,
    this.margin = const EdgeInsets.fromLTRB(12, 8, 12, 0),
    this.dense = false,
  });

  final NoShiftNotice? notice;
  final EdgeInsetsGeometry margin;
  final bool dense;

  bool _canOpenSalarySettings(BuildContext context) {
    try {
      return Provider.of<PermissionProvider>(context, listen: false)
          .canEdit('SalarySettings');
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = notice;
    if (n == null || !n.hasIssue) return const SizedBox.shrink();
    final canOpen = _canOpenSalarySettings(context);
    final fontSize = dense ? 12.0 : 13.0;
    return Padding(
      padding: margin,
      child: Container(
        width: double.infinity,
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: dense ? 8 : 10),
        decoration: BoxDecoration(
          color: SboxColors.warningSoft,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: SboxColors.warning.withValues(alpha: 0.35)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(Icons.info_outline_rounded,
                  size: dense ? 16 : 18, color: SboxColors.warningText),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    n.message(),
                    style: TextStyle(
                        fontSize: fontSize,
                        height: 1.35,
                        color: SboxColors.warningText),
                  ),
                  if (canOpen)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          // Màn báo cáo có thể đang được push đè lên khung chính (màn hẹp) → đóng về khung
                          // chính trước, không thì khung chính đổi sang Thiết lập lương nằm khuất phía dưới.
                          Navigator.of(context).popUntil((r) => r.isFirst);
                          NavigationNotifier.goToSalarySettings();
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: SboxColors.warningText,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          minimumSize: const Size(0, 32),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: TextStyle(
                              fontFamily: kVietnameseFontFamily,
                              fontFamilyFallback: kVietnameseFontFallback,
                              fontSize: fontSize, fontWeight: FontWeight.w600),
                        ),
                        icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                        label: Text(tr('Mở Thiết lập lương')),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
