import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_product.dart';
import '../../utils/pos_category_tree.dart';
import 'pos_theme.dart';
import 'pos_touch_ui.dart';

/// Cột nhóm sản phẩm dọc ở mép trái lưới món (Thiết lập › «Vị trí nhóm sản phẩm» = «Cột dọc bên trái»).
///
/// Cùng nội dung và thứ tự với thanh chip ngang: «Tất cả», nhóm gốc, nhóm con đứng ngay sau nhóm cha.
class PosSellCategoryRail extends StatefulWidget {
  const PosSellCategoryRail({
    super.key,
    required this.categories,
    required this.value,
    required this.onChanged,
    this.loading = false,
    this.footer,
  });

  static const double width = 96;

  /// Khung hẹp hơn mức này thì vẫn dùng thanh ngang: cột dọc sẽ ép lưới xuống 2 cột (dạng lưới) hoặc làm
  /// tên món / nút +− chen nhau (dạng danh sách — điện thoại cầm dọc).
  static const double minGridPaneWidth = 400;
  static const double minListPaneWidth = 520;

  static bool fits(double paneWidth, {required bool listLayout}) =>
      paneWidth >= (listLayout ? minListPaneWidth : minGridPaneWidth);

  final List<PosCatalogItem> categories;

  /// Nhóm đang chọn; null = «Tất cả».
  final String? value;
  final ValueChanged<String?> onChanged;
  final bool loading;

  /// Nút phụ cố định dưới đáy cột (không cuộn theo nhóm).
  final Widget? footer;

  @override
  State<PosSellCategoryRail> createState() => _PosSellCategoryRailState();
}

class _PosSellCategoryRailState extends State<PosSellCategoryRail> {
  static const _fontSize = 12.0;
  static const _lineHeight = 1.2;

  final _scroll = ScrollController();
  List<PosCategoryNode> _nodes = const [];
  double _tileExtent = 0;

  @override
  void initState() {
    super.initState();
    _nodes = _flatten(widget.categories);
    _revealSelected(animate: false);
  }

  @override
  void didUpdateWidget(covariant PosSellCategoryRail old) {
    super.didUpdateWidget(old);
    final reloaded = !identical(old.categories, widget.categories);
    if (reloaded) _nodes = _flatten(widget.categories);
    if (reloaded || old.loading != widget.loading || old.value != widget.value) {
      _revealSelected(animate: old.value != widget.value);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  static List<PosCategoryNode> _flatten(List<PosCatalogItem> categories) {
    final out = <PosCategoryNode>[];
    void walk(PosCategoryNode node) {
      out.add(node);
      node.children.forEach(walk);
    }

    buildPosCategoryTree(categories).forEach(walk);
    return out;
  }

  /// Nhóm đang chọn nằm ngoài khung (chọn từ chỗ khác, mở lại màn) → cuộn tới. Đang thấy trọn thì đứng yên,
  /// để ô vừa bấm không chạy khỏi ngón tay.
  void _revealSelected({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final index = widget.value == null
          ? 0
          : _nodes.indexWhere((n) => n.item.id == widget.value) + 1;
      final pos = _scroll.position;
      final top = index * _tileExtent;
      final bottom = top + _tileExtent;
      if (top >= pos.pixels && bottom <= pos.pixels + pos.viewportDimension) return;
      final target = (top - (pos.viewportDimension - _tileExtent) / 2)
          .clamp(0.0, pos.maxScrollExtent);
      if (animate) {
        unawaited(_scroll.animateTo(target,
            duration: const Duration(milliseconds: 220), curve: Curves.easeOut));
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final line = MediaQuery.textScalerOf(context).scale(_fontSize) * _lineHeight;
    // Đệm 8 + 8, biểu tượng 22, khe 4, tên tối đa 2 dòng — mọi ô cao bằng nhau (≈ 71px, dễ chạm).
    _tileExtent = (42 + line * 2).ceilToDouble();
    return SizedBox(
      width: PosSellCategoryRail.width,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: const BoxDecoration(
          border: Border(right: BorderSide(color: PosTheme.border)),
        ),
        child: Material(
          color: Colors.white,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Nền ô (Ink) vẽ lên Material gần nhất, không bị danh sách cuộn cắt → Material riêng có
              // cắt mép, để ô cuộn khuất không tràn lên thanh trên / nút dưới đáy.
              Expanded(
                child: Material(
                  color: Colors.white,
                  clipBehavior: Clip.hardEdge,
                  child: widget.loading ? _spinner() : _list(),
                ),
              ),
              if (widget.footer != null) ...[
                const Divider(height: 1, color: PosTheme.border),
                widget.footer!,
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _spinner() => const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );

  Widget _list() {
    return ScrollConfiguration(
      // Máy tính / Windows: kéo cột bằng chuột được như thanh chip ngang.
      behavior: const MaterialScrollBehavior().copyWith(
        scrollbars: false,
        dragDevices: {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.stylus,
          PointerDeviceKind.trackpad,
          // Màn cảm ứng không khai loại (một số máy POS, VoiceAccess, adb) báo «unknown».
          PointerDeviceKind.unknown,
        },
      ),
      child: Scrollbar(
        controller: _scroll,
        // Màn cảm ứng: thanh cuộn kéo được nuốt chạm ở mép phải ô nhóm.
        interactive: posIsTouchUi() ? false : null,
        child: ListView.builder(
          controller: _scroll,
          primary: false,
          padding: EdgeInsets.zero,
          itemExtent: _tileExtent,
          itemCount: _nodes.length + 1,
          itemBuilder: (_, i) => i == 0
              ? _tile(tr('Tất cả'), null, Icons.grid_view_rounded)
              : _tile(
                  tr(_nodes[i - 1].item.name),
                  _nodes[i - 1].item.id,
                  _nodes[i - 1].depth == 0
                      ? Icons.category_outlined
                      : Icons.subdirectory_arrow_right_rounded,
                ),
        ),
      ),
    );
  }

  Widget _tile(String label, String? id, IconData icon) {
    final selected = widget.value == id;
    return Semantics(
      button: true,
      selected: selected,
      child: Tooltip(
        // Tên quá 2 dòng bị rút gọn → giữ ngón tay / rê chuột để xem đủ.
        message: label,
        waitDuration: const Duration(milliseconds: 600),
        excludeFromSemantics: true,
        child: Ink(
          decoration: BoxDecoration(
            color: selected ? PosTheme.kiotBlue : Colors.white,
            border: const Border(bottom: BorderSide(color: PosTheme.border, width: 0.5)),
          ),
          child: InkWell(
            onTap: () => widget.onChanged(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 22, color: selected ? Colors.white : PosTheme.textSecondary),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: _fontSize,
                      height: _lineHeight,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? Colors.white : PosTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
