import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../theme/sbox_tokens.dart';
import '../../utils/settings_hub_pending.dart';

/// Đánh dấu một dòng thiết lập để ô tìm kiếm mở tới đúng chỗ: trang hiện xong thì cuộn tới dòng này và tô nổi
/// vài giây, khách khỏi dò từng công tắc. Mã [id] khai ở `SettingsHubFeatures`.
class SettingsAnchor extends StatefulWidget {
  const SettingsAnchor(this.id, {super.key, this.outset = 0, required this.child});

  final String id;

  /// Khung tô nổi lấn ra hai bên bao nhiêu điểm: dòng có chữ nằm sát mép (trong thẻ có lề) thì khung không đè lên chữ.
  final double outset;
  final Widget child;

  @override
  State<SettingsAnchor> createState() => _SettingsAnchorState();
}

class _SettingsAnchorState extends State<SettingsAnchor> {
  bool _on = false;
  Timer? _off;
  Timer? _follow;

  /// Chỉ giữ một dòng một lúc: tìm dòng khác thì thôi dòng trước.
  static Timer? _lastFollow;

  @override
  void initState() {
    super.initState();
    SettingsHubPending.anchor.addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didUpdateWidget(SettingsAnchor old) {
    super.didUpdateWidget(old);
    // Trang nạp xong chèn thêm dòng ở giữa: Flutter dùng lại ô cũ cho dòng khác, không gọi initState.
    if (old.id == widget.id) return;
    _on = false;
    _off?.cancel();
    _follow?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    SettingsHubPending.anchor.removeListener(_check);
    _off?.cancel();
    _follow?.cancel();
    super.dispose();
  }

  void _check() {
    if (!mounted || SettingsHubPending.anchor.value != widget.id) return;
    // Cùng trang này còn mở ở lớp dưới (Thiết lập trong khung chính + Thiết lập mở đè lên): chỉ lớp trên cùng nhận.
    if (ModalRoute.of(context)?.isCurrent == false) return;
    SettingsHubPending.anchor.value = null;
    setState(() => _on = true);
    _keepInView();
    _off?.cancel();
    _off = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _on = false);
    });
  }

  /// Cuộn tới dòng này: dòng ngắn nằm ở một phần tư màn hình, khối cao gần bằng màn hình thì thấy từ tiêu đề.
  /// Trả về chỗ đang đứng nếu đã đúng, null nếu vừa phải cuộn hoặc không cuộn được.
  double? _reveal(ScrollPosition position) {
    final box = context.findRenderObject();
    final view = RenderAbstractViewport.maybeOf(box);
    if (box == null || view == null || !position.hasContentDimensions) return null;
    final room = position.viewportDimension - box.paintBounds.height;
    final want = (view.getOffsetToReveal(box, 0).offset - max(12, room / 4))
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((want - position.pixels).abs() <= 24) return position.pixels;
    unawaited(position.animateTo(want, duration: const Duration(milliseconds: 260), curve: Curves.ease));
    return null;
  }

  /// Mạng chậm: khối phía trên nạp xong mới hiện, đẩy dòng này ra ngoài màn hình → cuộn theo. Khách đã tự cuộn thì thôi.
  void _keepInView() {
    _lastFollow?.cancel();
    final position = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (position == null) return;
    var rest = _reveal(position);
    var left = 8;
    _lastFollow = _follow = Timer.periodic(const Duration(milliseconds: 350), (timer) {
      final moved = position.userScrollDirection != ScrollDirection.idle || rest != null && (position.pixels - rest!).abs() > 1;
      if (!mounted || moved || left-- == 0) return timer.cancel();
      if (!position.isScrollingNotifier.value) rest = _reveal(position);
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
        clipBehavior: Clip.none,
        fit: StackFit.passthrough,
        children: [
          widget.child,
          // Tô phía trước nội dung: dòng công tắc (ListTile) tự vẽ nền trắng của nó.
          Positioned(
            left: -widget.outset,
            right: -widget.outset,
            top: 0,
            bottom: 0,
            child: IgnorePointer(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                decoration: BoxDecoration(
                  color: SboxColors.brand500.withValues(alpha: _on ? 0.10 : 0),
                  border: Border.all(color: SboxColors.brand500.withValues(alpha: _on ? 1 : 0), width: 1.5),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
        ],
      );
}
