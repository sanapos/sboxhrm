import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Xếp ô tìm · bộ lọc · nút thao tác cho [SboxFilterBar] trên màn rộng.
///
/// Đủ chỗ: tất cả một hàng. Không đủ: ô tìm và nút ở hàng trên, bộ lọc ở hàng dưới
/// chiếm hết bề ngang. Trước đây bộ lọc bị ép vào khoảng trống giữa ô tìm và nút,
/// màn 1280 (Sunmi T1) rớt thành 4 hàng so le.
///
/// Đo bề rộng thật của nút nên đúng với mọi cỡ chữ và ngôn ngữ.
class SboxFilterBarLayout extends MultiChildRenderObjectWidget {
  SboxFilterBarLayout({
    super.key,
    required Widget search,
    required Widget filters,
    required Widget actions,
    required this.filterCount,
    required this.actionCount,
    this.gap = 8,
    this.minSearch = 220,
    this.maxSearch = 360,
  }) : super(children: [search, filters, actions]);

  /// Số ô trong [Wrap] — bề rộng tự nhiên của Wrap không tính khoảng cách giữa các ô.
  final int filterCount;
  final int actionCount;
  final double gap;
  final double minSearch;
  final double maxSearch;

  @override
  RenderSboxFilterBar createRenderObject(BuildContext context) => RenderSboxFilterBar(
        filterCount: filterCount,
        actionCount: actionCount,
        gap: gap,
        minSearch: minSearch,
        maxSearch: maxSearch,
      );

  @override
  void updateRenderObject(BuildContext context, RenderSboxFilterBar renderObject) {
    renderObject.update(filterCount, actionCount, gap, minSearch, maxSearch);
  }
}

class _FilterBarParentData extends ContainerBoxParentData<RenderBox> {}

class RenderSboxFilterBar extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FilterBarParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FilterBarParentData> {
  RenderSboxFilterBar({
    required int filterCount,
    required int actionCount,
    required double gap,
    required double minSearch,
    required double maxSearch,
  })  : _filterCount = filterCount,
        _actionCount = actionCount,
        _gap = gap,
        _minSearch = minSearch,
        _maxSearch = maxSearch;

  int _filterCount;
  int _actionCount;
  double _gap;
  double _minSearch;
  double _maxSearch;

  void update(int filterCount, int actionCount, double gap, double minSearch, double maxSearch) {
    if (filterCount == _filterCount &&
        actionCount == _actionCount &&
        gap == _gap &&
        minSearch == _minSearch &&
        maxSearch == _maxSearch) {
      return;
    }
    _filterCount = filterCount;
    _actionCount = actionCount;
    _gap = gap;
    _minSearch = minSearch;
    _maxSearch = maxSearch;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FilterBarParentData) child.parentData = _FilterBarParentData();
  }

  /// Bề rộng cần để [child] (Wrap có [count] ô) nằm gọn một hàng.
  double _natural(RenderBox child, int count) {
    if (count == 0) return 0;
    // +1: tránh rớt hàng vì sai số làm tròn.
    return child.getMaxIntrinsicWidth(double.infinity).ceilToDouble() + (count - 1) * _gap + 1;
  }

  @override
  void performLayout() {
    final search = firstChild!;
    final filters = childAfter(search)!;
    final actions = childAfter(filters)!;
    final width = constraints.maxWidth;

    final filtersW = _natural(filters, _filterCount);
    final actionsW = _natural(actions, _actionCount);
    final filtersGap = _filterCount > 0 ? _gap : 0.0;
    final actionsGap = _actionCount > 0 ? _gap : 0.0;

    final room = width - filtersW - filtersGap - actionsW - actionsGap;
    final oneRow = _filterCount == 0 || room >= _minSearch;

    // Nút quá nhiều vẫn chừa chỗ gõ tìm; nút thừa tự xuống hàng trong ô của nó.
    final actionsMax = math.max(0.0, width - math.min(_minSearch, width) - actionsGap);
    actions.layout(BoxConstraints(maxWidth: math.min(actionsW, actionsMax)), parentUsesSize: true);
    final searchW = oneRow
        ? math.max(0.0, math.min(_maxSearch, _filterCount == 0 ? width - actions.size.width - actionsGap : room))
        : math.min(_maxSearch, width - actions.size.width - actionsGap);
    search.layout(BoxConstraints.tightFor(width: searchW), parentUsesSize: true);
    filters.layout(BoxConstraints(maxWidth: oneRow ? filtersW : width), parentUsesSize: true);

    var topH = math.max(search.size.height, actions.size.height);
    if (oneRow) topH = math.max(topH, filters.size.height);
    void place(RenderBox child, double x, double y) =>
        (child.parentData! as _FilterBarParentData).offset = Offset(x, y);

    place(search, 0, (topH - search.size.height) / 2);
    place(actions, width - actions.size.width, (topH - actions.size.height) / 2);
    if (oneRow) {
      place(filters, searchW + filtersGap, (topH - filters.size.height) / 2);
    } else {
      place(filters, 0, topH + _gap);
    }
    size = constraints.constrain(Size(width, oneRow ? topH : topH + _gap + filters.size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
