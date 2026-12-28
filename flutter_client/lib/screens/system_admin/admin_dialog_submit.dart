import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';

/// Lưu biểu mẫu trong hộp thoại quản trị: chỉ đóng khi máy chủ nhận. Lỗi (trùng email, mất mạng…) thì hiện ngay trong
/// hộp và giữ nguyên những gì đã nhập — trước đây hộp đóng trước rồi mới báo lỗi, phải gõ lại từ đầu.
class AdminDialogSubmit {
  final _busy = ValueNotifier(false);
  final _error = ValueNotifier<String?>(null);
  final _errorKey = GlobalKey();

  void fail(String message) {
    _error.value = message;
    // Biểu mẫu dài đang cuộn xuống dưới: kéo dòng lỗi vào tầm nhìn.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _errorKey.currentContext;
      if (c != null) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 200));
    });
  }

  Future<void> _run(
    BuildContext ctx,
    String? Function()? validate,
    Future<Map<String, dynamic>> Function() call,
    void Function(Map<String, dynamic> res) onSaved,
  ) async {
    if (_busy.value) return;
    final invalid = validate?.call();
    if (invalid != null) return fail(invalid);
    _error.value = null;
    _busy.value = true;
    Map<String, dynamic> res;
    try {
      res = await call();
    } catch (_) {
      res = const {};
    }
    _busy.value = false;
    if (res['isSuccess'] == true) {
      if (ctx.mounted) Navigator.pop(ctx);
      onSaved(res);
    } else if (ctx.mounted) {
      final msg = res['message']?.toString().trim() ?? '';
      fail(msg.isEmpty ? 'Không lưu được, thử lại sau.' : msg);
    }
  }

  /// Bọc nội dung hộp thoại: dòng lỗi nằm trên các ô nhập.
  Widget content(Widget child) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ValueListenableBuilder<String?>(
            valueListenable: _error,
            builder: (_, msg, __) => msg == null
                ? const SizedBox.shrink()
                : Container(
                    key: _errorKey,
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: SboxColors.danger.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: SboxColors.danger.withValues(alpha: 0.4)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.error_outline, size: 18, color: SboxColors.danger),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(tr(msg), style: const TextStyle(fontSize: 13, color: SboxColors.danger)),
                        ),
                      ],
                    ),
                  ),
          ),
          // Khoảng thở cho nhãn nổi của ô đầu tiên (hộp cuộn cắt mất nửa chữ).
          const SizedBox(height: 6),
          child,
        ],
      );

  Widget cancelButton(BuildContext ctx, {String label = 'Hủy'}) => ValueListenableBuilder<bool>(
        valueListenable: _busy,
        builder: (_, busy, __) =>
            TextButton(onPressed: busy ? null : () => Navigator.pop(ctx), child: Text(tr(label))),
      );

  /// [validate] trả câu lỗi hoặc null. [onSaved] chạy sau khi hộp đã đóng.
  Widget saveButton(
    BuildContext ctx, {
    required String label,
    required Future<Map<String, dynamic>> Function() call,
    required void Function(Map<String, dynamic> res) onSaved,
    String? Function()? validate,
    ButtonStyle? style,
  }) =>
      ValueListenableBuilder<bool>(
        valueListenable: _busy,
        builder: (_, busy, __) => FilledButton(
          onPressed: busy ? null : () => _run(ctx, validate, call, onSaved),
          style: style,
          child: busy
              ? const SizedBox(
                  width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : Text(tr(label)),
        ),
      );

  /// Hủy ô nhập sau khi hộp chạy xong hiệu ứng đóng — hủy ngay thì ô đang có con trỏ báo lỗi «used after being disposed».
  static void disposeLater(List<TextEditingController> controllers) =>
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        for (final c in controllers) {
          c.dispose();
        }
      });
}
