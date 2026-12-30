import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';

/// Bàn (hoặc đơn) đang mở trên máy khác: hỏi vào luôn hay chỉ xem.
///
/// true = vào, lấy quyền sửa; false = chỉ xem; null = bấm ra ngoài. [say] hiện câu viết cho quán ăn theo chữ gọi ô của
/// quán («bàn», «phòng», «ghế»), giữ nguyên tên máy.
Future<bool?> askPosTakeOver(
  BuildContext context, {
  required String holder,
  required String Function(String vietnamese, List<String?> keep) say,
  bool table = true,
}) {
  final who = holder.trim();
  return showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.lock_outline_rounded, size: 32),
      title: Text(table ? say('Bàn đang mở trên máy khác', const []) : tr('Đơn đang mở trên máy khác')),
      content: Text([
        if (who.isNotEmpty) table ? say('$who đang mở bàn này.', [who]) : tr('$who đang mở đơn này.'),
        table
            ? say('Vào bàn này thì máy đó chuyển sang chỉ xem. Món đã lưu vẫn còn đủ.', const [])
            : tr('Vào đơn này thì máy đó chuyển sang chỉ xem. Món đã lưu vẫn còn đủ.'),
      ].join('\n\n')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Chỉ xem'))),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(table ? say('Vào bàn này', const []) : tr('Vào đơn này')),
        ),
      ],
    ),
  );
}
