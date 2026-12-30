import 'dart:async';

import 'package:flutter/material.dart';

import '../utils/pos_voice_pack.dart';

/// Chọn giọng có sẵn trong app (nam / nữ, miền Bắc / miền Nam) trong bảng «Giọng đọc».
/// File này giống hệt nhau ở flutter_client và flutter_pos.
class PosPackVoicePicker extends StatefulWidget {
  const PosPackVoicePicker({
    super.key,
    required this.selected,
    required this.onPick,
    required this.tr,
    this.progress,
    this.dark = false,
  });

  /// null = tự động: giọng của máy nếu máy đọc được tiếng Việt, không thì giọng đầu tiên trong app.
  final String? selected;

  /// Trả false khi máy không dùng được giọng này.
  final Future<bool> Function(String? id) onPick;
  final String Function(String) tr;

  /// Đã chuẩn bị được bao nhiêu phần trăm giọng vừa chọn (lần đầu chọn, máy yếu mất gần nửa phút).
  final Future<int?> Function()? progress;
  final bool dark;

  @override
  State<PosPackVoicePicker> createState() => _PosPackVoicePickerState();
}

class _PosPackVoicePickerState extends State<PosPackVoicePicker> {
  bool _busy = false;
  String? _going;
  bool _failed = false;
  int _percent = 0;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _askProgress() async {
    final v = await widget.progress?.call() ?? 0;
    if (mounted && _busy && v > _percent) setState(() => _percent = v);
  }

  Future<void> _pick(String? id) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _going = id;
      _failed = false;
      _percent = 0;
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_askProgress()));
    final ok = await widget.onPick(id);
    _timer?.cancel();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _failed = !ok;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final accent = widget.dark ? const Color(0xFFFF8A3D) : Theme.of(context).colorScheme.primary;
    final text = widget.dark ? Colors.white : Theme.of(context).colorScheme.onSurface;
    Widget chip(String? id, String label) {
      final on = _busy ? _going == id : widget.selected == id;
      // Tự vẽ thay vì dùng ChoiceChip: giao diện chung của app ép nền chip thành trắng, chữ trắng không đọc được.
      return Semantics(
        key: ValueKey('giong-${id ?? 'auto'}'),
        button: true,
        selected: on,
        child: Material(
          color: on ? accent.withAlpha(46) : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: on ? accent : text.withAlpha(77)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => unawaited(_pick(id)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (on)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      // Không dùng vòng xoay: trên Sunmi D2 nó chiếm gần một phần tư sức máy, giọng mở chậm hẳn.
                      child: Icon(_busy ? Icons.hourglass_top : Icons.check, size: 16, color: accent),
                    ),
                  Text(tr(label), style: TextStyle(color: text, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final note = _busy
        ? 'Đang chuẩn bị giọng, chờ một chút…'
        : _failed
            ? 'Máy này không dùng được giọng vừa chọn, app giữ giọng cũ.'
            : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(tr('Giọng có sẵn trong app'), style: TextStyle(color: text.withAlpha(179), fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            chip(null, 'Tự động'),
            for (final v in kPosPackVoices) chip(v.id, v.label),
          ],
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(_busy && _percent > 0 ? '${tr(note)} $_percent%' : tr(note),
                style: TextStyle(color: _failed && !_busy ? accent : text.withAlpha(153), fontSize: 13)),
          ),
      ],
    );
  }
}
