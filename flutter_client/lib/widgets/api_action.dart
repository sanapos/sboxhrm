import 'package:flutter/material.dart';

import '../l10n/app_tr.dart';
import '../theme/sbox_tokens.dart';
import 'app_responsive_dialog.dart';
import 'notification_overlay.dart';
import 'sbox/sbox_basics.dart';

/// Lệnh gửi máy chủ đã xong chưa. Chưa thì báo [failed] (việc chưa làm được) kèm lý do máy chủ trả về.
///
/// Hàm trong ApiService không ném lỗi mà trả `isSuccess: false`: bỏ qua kết quả là người bấm không hề biết việc hỏng.
bool apiDone(Map<String, dynamic> res, {required String failed}) {
  if (res['isSuccess'] == true) return true;
  appNotification.showError(title: failed, message: apiReason(res));
  return false;
}

/// Lý do máy chủ trả về trong [res]; không có thì chỉ việc cần làm.
String apiReason(Map<String, dynamic> res) {
  final said = res['message']?.toString().trim() ?? '';
  return said.isEmpty ? 'Kiểm tra kết nối rồi thử lại.' : said;
}

/// Như [apiDone], cho bảng nhập liệu: máy chủ nhận mới đóng bảng [ctx], hỏng thì chữ đã nhập còn nguyên.
Future<bool> closeWhenDone(BuildContext ctx, Future<Map<String, dynamic>> sending, {required String failed}) async {
  if (!apiDone(await sending, failed: failed)) return false;
  // Bấm «Hủy» lúc đang gửi thì bảng đã đóng; đóng thêm lần nữa là mất luôn màn bên dưới.
  if (ctx.mounted && (ModalRoute.of(ctx)?.isCurrent ?? false)) Navigator.pop(ctx);
  return true;
}

/// Gửi ảnh kèm theo một việc đã xong. Ảnh nào hỏng thì hỏi gửi lại đúng ảnh đó: ảnh chụp trong app không lưu vào máy,
/// bỏ qua là phải chụp lại. [missing] là tiêu đề ứng với số ảnh còn thiếu.
Future<void> sendPhotos<T>(
  State state,
  Iterable<T> photos,
  Future<Map<String, dynamic>> Function(T photo) send, {
  required String Function(int left) missing,
}) async {
  var waiting = photos.toList();
  while (true) {
    final left = <T>[];
    var bad = const <String, dynamic>{};
    for (final photo in waiting) {
      // Mất mạng thì các ảnh sau cũng hỏng, khỏi bắt chờ từng ảnh.
      final res = lostConnection(bad) ? bad : await send(photo);
      if (res['isSuccess'] == true) continue;
      left.add(photo);
      bad = res;
    }
    if (left.isEmpty) return;
    if (!state.mounted) {
      apiDone(bad, failed: missing(left.length));
      return;
    }
    final again = await SboxDialogs.confirm(state.context,
        title: missing(left.length), message: apiReason(bad), confirmLabel: 'Gửi lại ảnh', cancelLabel: 'Để sau');
    if (!again) return;
    waiting = left;
  }
}

/// Việc hàng loạt mới xong một phần: hộp thoại nói phần nào chưa xong, làm gì tiếp ([next]) và vì sao ([reasons]).
/// Đứng yên tới khi người dùng đóng, vì danh sách dài thì thẻ báo tự tắt trước khi kịp đọc.
/// Đã rời màn ([context] null) thì báo bằng thẻ. Danh sách đứng cuối: dài quá thì phải cuộn, việc cần làm vẫn thấy ngay.
Future<void> showNotAllDone(
  BuildContext? context, {
  required String title,
  String? done,
  required Iterable<String> reasons,
  String? next,
}) async {
  final why = reasons.toSet();
  if (context == null || !context.mounted) {
    appNotification.showWarning(title: title, message: [if (next != null) next, ...why.take(3)].join('\n'));
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (ctx) => ScrollableAlertDialog(
      insetPadding: const EdgeInsets.all(SboxSpace.lg),
      title: Text(tr(title)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (done != null) Text(tr(done)),
          if (next != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(tr(next), style: SboxType.bodyStrong())),
          for (final r in why)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [const Text('•  '), Expanded(child: Text(tr(r)))]),
            ),
        ],
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng')))],
    ),
  );
}

/// [res] hỏng vì mất mạng, không phải vì máy chủ từ chối: làm tiếp hàng loạt thì cái nào cũng hỏng.
bool lostConnection(Map<String, dynamic> res) => res['errorKind'] != null;

/// Nút gửi lệnh: đang gửi thì khóa và hiện vòng quay, nên bấm đôi chỉ ra một lệnh.
class BusyButton extends StatefulWidget {
  const BusyButton({super.key, required this.onPressed, required this.child, this.style}) : _flat = false;

  /// Nút chữ, như [TextButton].
  const BusyButton.text({super.key, required this.onPressed, required this.child, this.style}) : _flat = true;

  final Future<void> Function()? onPressed;
  final Widget child;
  final ButtonStyle? style;
  final bool _flat;

  @override
  State<BusyButton> createState() => _BusyButtonState();
}

class _BusyButtonState extends State<BusyButton> {
  bool _busy = false;

  Future<void> _run() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onPressed!();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final onPressed = _busy || widget.onPressed == null ? null : _run;
    final child = _busy
        ? Builder(
            builder: (c) => SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: DefaultTextStyle.of(c).style.color),
            ),
          )
        : widget.child;
    return widget._flat
        ? TextButton(onPressed: onPressed, style: widget.style, child: child)
        : FilledButton(onPressed: onPressed, style: widget.style, child: child);
  }
}
