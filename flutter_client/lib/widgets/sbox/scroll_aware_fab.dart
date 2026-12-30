import 'package:flutter/material.dart';

/// Nút nổi biết nhường chỗ: cuộn xuống đọc danh sách thì thu nhỏ còn biểu tượng để không che tên và số tiền,
/// cuộn lên hoặc về đầu trang thì hiện đủ lại. Lúc thu nhỏ vẫn bấm được.
class ScrollAwareFab extends StatefulWidget {
  const ScrollAwareFab({super.key, required this.builder, this.longBuilder, this.resetKey});

  final Widget Function(BuildContext context, bool compact) builder;

  /// Dạng lúc chưa cuộn khi nội dung dài quá một màn (dưới nút chắc chắn có dòng danh sách). Bỏ trống = dùng [builder].
  final WidgetBuilder? longBuilder;

  /// Đổi giá trị (vd sang màn khác) → hiện đủ lại.
  final Object? resetKey;

  @override
  State<ScrollAwareFab> createState() => _ScrollAwareFabState();
}

class _ScrollAwareFabState extends State<ScrollAwareFab> {
  ScrollNotificationObserverState? _observer;
  bool _compact = false;
  bool _long = false;
  double _run = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final o = ScrollNotificationObserver.maybeOf(context);
    if (identical(o, _observer)) return;
    _observer?.removeListener(_onScroll);
    _observer = o?..addListener(_onScroll);
  }

  @override
  void didUpdateWidget(ScrollAwareFab old) {
    super.didUpdateWidget(old);
    if (old.resetKey != widget.resetKey) {
      _compact = false;
      _run = 0;
    }
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll(ScrollNotification n) {
    if (!mounted || n is! ScrollUpdateNotification || n.metrics.axis != Axis.vertical) return;
    // Danh sách vừa vẽ xong / vừa thêm dòng cũng báo về đây (scrollDelta rỗng). Bỏ qua khung cuộn nhỏ như ô ghi chú, bộ lọc.
    if (widget.longBuilder != null && n.metrics.viewportDimension > 250) {
      final long = n.metrics.maxScrollExtent > n.metrics.minScrollExtent + 8;
      if (long != _long) setState(() => _long = long);
    }
    final d = n.scrollDelta ?? 0;
    if (d == 0) return;
    _run = d.sign == _run.sign ? _run + d : d;
    final next = n.metrics.pixels <= n.metrics.minScrollExtent + 8
        ? false
        : _run > 12
            ? true
            : _run < -12
                ? false
                : _compact;
    if (next != _compact) setState(() => _compact = next);
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
        duration: const Duration(milliseconds: 140),
        layoutBuilder: (current, previous) => Stack(alignment: Alignment.bottomRight, children: [...previous, if (current != null) current]),
        transitionBuilder: (child, a) => FadeTransition(opacity: a, child: child),
        child: KeyedSubtree(
          key: ValueKey((_compact, _long)),
          child: !_compact && _long ? widget.longBuilder!(context) : widget.builder(context, _compact),
        ),
      );
}

/// [FloatingActionButton.extended] thu nhỏ còn biểu tượng khi cuộn xuống. Dùng cho `floatingActionButton` của Scaffold.
class SboxFabExtended extends StatelessWidget {
  const SboxFabExtended({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.heroTag,
    this.backgroundColor,
    this.foregroundColor,
    this.elevation,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final Widget label;
  final Widget? icon;
  final Object? heroTag;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double? elevation;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final text = label is Text ? (label as Text).data : null;
    return ScrollAwareFab(
      builder: (context, compact) => compact && icon != null
          ? FloatingActionButton.small(
              heroTag: null,
              tooltip: tooltip ?? text,
              onPressed: onPressed,
              backgroundColor: backgroundColor,
              foregroundColor: foregroundColor,
              elevation: elevation,
              child: icon,
            )
          : FloatingActionButton.extended(
              heroTag: heroTag,
              tooltip: tooltip,
              onPressed: onPressed,
              backgroundColor: backgroundColor,
              foregroundColor: foregroundColor,
              elevation: elevation,
              icon: icon,
              label: label,
            ),
    );
  }
}
