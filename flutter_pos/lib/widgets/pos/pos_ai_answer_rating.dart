import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';

/// «Đúng / Chưa đúng» dưới câu trả lời của trợ lý. Bấm «Chưa đúng» thì mời ghi câu đúng (không bắt buộc) — người có quyền sửa
/// Trợ lý AI ghi là trợ lý nhớ ngay, nhân viên ghi thì chờ quản lý duyệt.
class AiAnswerRating extends StatefulWidget {
  const AiAnswerRating({super.key, required this.send, required this.onRated, this.rating});

  /// Gửi máy chủ: rating = up | down | none.
  final Future<Map<String, dynamic>> Function(String rating, String? correction) send;

  /// Giữ kết quả chấm theo tin nhắn (cuộn đi cuộn lại, đóng mở trợ lý vẫn còn).
  final ValueChanged<String?> onRated;
  final String? rating;

  @override
  State<AiAnswerRating> createState() => _AiAnswerRatingState();
}

class _AiAnswerRatingState extends State<AiAnswerRating> {
  late String? _rating = widget.rating;
  bool _busy = false;
  String? _note;

  Future<Map<String, dynamic>?> _post(String rating, [String? correction]) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    final r = await widget.send(rating, correction);
    if (!mounted) return null;
    setState(() => _busy = false);
    if (r['isSuccess'] != true) {
      _toast(tr((r['message'] ?? 'Không gửi được').toString()));
      return null;
    }
    setState(() => _rating = rating == 'none' ? null : rating);
    widget.onRated(_rating);
    return r;
  }

  Future<void> _tap(String rating) async {
    if (_busy) return;
    // Bấm lại đúng nút đang chọn = bỏ chấm.
    if (_rating == rating) {
      await _post('none');
      return;
    }
    if (await _post(rating) == null) return;
    if (rating == 'up') {
      _toast(tr('Cảm ơn bạn. Câu tương tự trợ lý sẽ trả lời theo cách này.'));
      return;
    }
    if (!mounted) return;
    final text = await showDialog<String>(context: context, builder: (_) => const _CorrectionDialog());
    if (!mounted) return;
    if (text == null || text.isEmpty) {
      _toast(tr('Đã ghi nhận câu này chưa đúng.'));
      return;
    }
    final r = await _post('down', text);
    if (r == null) return;
    final d = r['data'];
    _toast(tr(d is Map && d['remembered'] == true
        ? 'Trợ lý đã nhớ, lần sau sẽ trả lời theo ý này.'
        : 'Đã gửi cho quản lý duyệt. Duyệt xong trợ lý sẽ nhớ.'));
  }

  /// Báo ngay dưới nút: SnackBar nằm sau bảng trợ lý nên người dùng không thấy.
  void _toast(String text) => setState(() => _note = text);

  Widget _button(String rating, IconData on, IconData off, String label, Color color) {
    final active = _rating == rating;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: _busy ? null : () => _tap(rating),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Icon(active ? on : off, size: 18, color: active ? color : const Color(0xFF64748B)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        _buttons(),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(left: 10, bottom: 4),
            child: Text(_note!, style: const TextStyle(fontSize: 12, color: Color(0xFF475569))),
          ),
      ]);

  Widget _buttons() => Row(mainAxisSize: MainAxisSize.min, children: [
        _button('up', Icons.thumb_up_alt_rounded, Icons.thumb_up_alt_outlined, tr('Trả lời đúng'), const Color(0xFF16A34A)),
        _button('down', Icons.thumb_down_alt_rounded, Icons.thumb_down_alt_outlined, tr('Trả lời chưa đúng'), const Color(0xFFDC2626)),
        if (_busy)
          const Padding(
            padding: EdgeInsets.only(left: 6),
            child: SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
          ),
      ]);
}

class _CorrectionDialog extends StatefulWidget {
  const _CorrectionDialog();

  @override
  State<_CorrectionDialog> createState() => _CorrectionDialogState();
}

class _CorrectionDialogState extends State<_CorrectionDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: Text(tr('Câu đúng phải là gì?')),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: _text,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            maxLength: 500,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: tr('Ví dụ: Quán đóng cửa 23 giờ, không phải 22 giờ'),
              helperText: tr('Trợ lý sẽ nhớ cho cả cửa hàng. Đừng ghi mật khẩu hay lương.'),
              helperMaxLines: 4,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Bỏ qua'))),
          FilledButton(
            onPressed: _text.text.trim().isEmpty ? null : () => Navigator.pop(context, _text.text.trim()),
            child: Text(tr('Gửi')),
          ),
        ],
      );
}
