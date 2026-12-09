import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../models/pos_product.dart';
import 'pos_theme.dart';
import 'pos_web_ime.dart' show posWebHasTouchPoints;

const _viFrom = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
const _viTo = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
final Map<int, int> _viMap = {
  for (var i = 0; i < _viFrom.length; i++) _viFrom.codeUnitAt(i): _viTo.codeUnitAt(i),
};

/// So tên kiểu tiếng Việt (gần với ORDER BY của PostgreSQL): bỏ dấu + chữ thường trước,
/// trùng thì mới so nguyên văn. So code unit suông đặt «Ăn sáng» sau «Bia».
int posViNameCompare(String a, String b) {
  String key(String s) => String.fromCharCodes(
      s.toLowerCase().codeUnits.map((c) => _viMap[c] ?? c));
  final c = key(a).compareTo(key(b));
  return c != 0 ? c : a.compareTo(b);
}

/// Nhóm hàng theo thứ tự «Sắp xếp menu»: nhóm gốc theo (SortOrder, tên), mỗi nhóm con
/// đứng ngay sau nhóm cha. Trả kèm độ sâu (0 = nhóm gốc). Nhóm có cha không còn trong
/// danh sách được coi là nhóm gốc để không bị mất.
List<(PosCatalogItem, int)> posCategoriesInMenuOrder(List<PosCatalogItem> categories) {
  final ids = {for (final c in categories) c.id};
  final byParent = <String?, List<PosCatalogItem>>{};
  for (final c in categories) {
    final parent = (c.parentId != null && c.parentId != c.id && ids.contains(c.parentId))
        ? c.parentId
        : null;
    byParent.putIfAbsent(parent, () => []).add(c);
  }
  int cmp(PosCatalogItem a, PosCatalogItem b) {
    final s = a.sortOrder.compareTo(b.sortOrder);
    return s != 0 ? s : posViNameCompare(a.name, b.name);
  }

  final out = <(PosCatalogItem, int)>[];
  final seen = <String>{};
  void walk(String? parent, int depth) {
    final kids = byParent[parent];
    if (kids == null) return;
    kids.sort(cmp);
    for (final c in kids) {
      if (!seen.add(c.id)) continue; // chống vòng lặp cha–con hỏng
      out.add((c, depth));
      walk(c.id, depth + 1);
    }
  }

  walk(null, 0);
  return out;
}

/// [categoryId] và mọi nhóm con cháu — lọc trên máy khớp server (categoryIncludeChildren).
Set<String> posCategoryWithDescendants(List<PosCatalogItem> categories, String categoryId) {
  final result = <String>{categoryId};
  var added = true;
  while (added) {
    added = false;
    for (final c in categories) {
      if (c.parentId != null && result.contains(c.parentId) && result.add(c.id)) {
        added = true;
      }
    }
  }
  return result;
}

/// Xếp hàng «Theo thực đơn» trên máy — cùng quy tắc với API (PosMenuOrder.OrderByMenu):
/// hàng chưa có nhóm xuống cuối → SortOrder nhóm → tên nhóm → SortOrder món →
/// hàng yêu thích → tên → id. Nhóm không còn trong [categories] đứng sau các nhóm đã biết.
List<PosProduct> posSortProductsByMenu(
  List<PosProduct> list,
  Map<String, PosCatalogItem> categories,
) {
  const unknown = 1 << 30;
  int catOrder(PosProduct p) => categories[p.categoryId]?.sortOrder ?? unknown;
  String catName(PosProduct p) => categories[p.categoryId]?.name ?? p.categoryName ?? '';
  list.sort((a, b) {
    final aNo = a.categoryId == null || a.categoryId!.isEmpty;
    final bNo = b.categoryId == null || b.categoryId!.isEmpty;
    if (aNo != bNo) return aNo ? 1 : -1;
    var c = catOrder(a).compareTo(catOrder(b));
    if (c != 0) return c;
    c = posViNameCompare(catName(a), catName(b));
    if (c != 0) return c;
    c = a.sortOrder.compareTo(b.sortOrder);
    if (c != 0) return c;
    if (a.isFavorite != b.isFavorite) return a.isFavorite ? -1 : 1;
    c = posViNameCompare(a.name, b.name);
    if (c != 0) return c;
    return a.id.compareTo(b.id);
  });
  return list;
}

/// Thanh chọn nhóm hàng luôn hiện (danh sách Hàng hóa trên điện thoại / máy POS) — trước
/// đây nhóm hàng nằm trong ⋯ → Bộ lọc, mở Hàng hóa trong POS gần như không thấy.
class PosCategoryChipBar extends StatefulWidget {
  const PosCategoryChipBar({
    super.key,
    required this.categories,
    required this.value,
    required this.onChanged,
  });

  final List<PosCatalogItem> categories;
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  State<PosCategoryChipBar> createState() => _PosCategoryChipBarState();
}

class _PosCategoryChipBarState extends State<PosCategoryChipBar> {
  final _keys = <String, GlobalKey>{};

  @override
  void didUpdateWidget(covariant PosCategoryChipBar old) {
    super.didUpdateWidget(old);
    // Nhóm được chọn từ chỗ khác (Bộ lọc) → cuộn tới chip đó.
    if (old.value != widget.value && widget.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _keys[widget.value]?.currentContext;
        if (ctx != null && ctx.mounted) {
          Scrollable.ensureVisible(ctx,
              alignment: 0.5, duration: const Duration(milliseconds: 200));
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ordered = posCategoriesInMenuOrder(widget.categories);
    final touch = posWebHasTouchPoints();
    return Material(
      color: Colors.white,
      child: SizedBox(
        height: touch ? 54 : 44,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          scrollDirection: Axis.horizontal,
          children: [
            _chip(null, tr('Tất cả nhóm'), 0, touch),
            for (final (c, depth) in ordered) ...[
              const SizedBox(width: 8),
              _chip(c.id, c.name, depth, touch),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chip(String? id, String label, int depth, bool touch) {
    final selected = widget.value == id;
    return Material(
      key: id == null ? null : _keys.putIfAbsent(id, GlobalKey.new),
      color: selected ? PosTheme.kiotBlue : PosTheme.kiotBlue.withOpacity(0.06),
      shape: StadiumBorder(
        side: BorderSide(
          color: selected ? PosTheme.kiotBlue : PosTheme.kiotBlue.withOpacity(0.25),
        ),
      ),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => widget.onChanged(selected && id != null ? null : id),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: touch ? 16 : 12),
          child: Center(
            widthFactor: 1,
            child: Text(
              // Nhóm con: «› Tên» để biết nằm dưới nhóm đứng trước.
              depth > 0 ? '› $label' : label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : PosTheme.kiotBlue,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
