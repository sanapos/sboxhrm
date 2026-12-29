import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_tr.dart';
import '../../theme/sbox_tokens.dart';

/// Một mục trong ô tìm nhanh chức năng.
class SboxCommandItem {
  const SboxCommandItem({
    required this.label,
    required this.onSelect,
    this.icon = Icons.chevron_right_rounded,
    this.group = '',
    this.subtitle,
    this.keywords = const [],
    this.detail = false,
  });

  final String label;
  final IconData icon;
  final String group;
  final String? subtitle;
  final List<String> keywords;

  /// Một dòng bên trong một màn (từng thiết lập): chưa gõ thì không liệt kê, gõ rồi xếp sau các màn khớp tên / mô tả.
  final bool detail;
  final VoidCallback onSelect;
}

/// Ô tìm nhanh chức năng (Ctrl+K): gõ không dấu vẫn ra, ↑↓ chọn, Enter mở, Esc đóng.
abstract final class SboxCommandPalette {
  static Future<void> show(BuildContext context, List<SboxCommandItem> items, {String hint = 'Tìm chức năng…'}) async {
    final picked = await showDialog<SboxCommandItem>(
      context: context,
      barrierColor: const Color(0x660F172A),
      builder: (_) => _Palette(items: items, hint: hint),
    );
    picked?.onSelect();
  }

  static final _plain = () {
    const from = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
    const to = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';
    return {for (var i = 0; i < from.length; i++) from.codeUnitAt(i): to.codeUnitAt(i)};
  }();

  /// Bỏ dấu tiếng Việt + chữ thường để so khớp. Gõ một chữ là so lại mọi dòng nên phải nhẹ. Bộ gõ để «Unicode tổ hợp»
  /// gửi dấu thành ký tự riêng (U+0300–U+036F): bỏ luôn.
  static String fold(String input) {
    final s = input.toLowerCase();
    final out = <int>[];
    var same = true;
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x80) {
        out.add(c);
        continue;
      }
      if (c >= 0x300 && c <= 0x36F) {
        same = false;
        continue;
      }
      final p = _plain[c];
      if (p != null) same = false;
      out.add(p ?? c);
    }
    return same ? s : String.fromCharCodes(out);
  }
}

class _Palette extends StatefulWidget {
  const _Palette({required this.items, required this.hint});

  final List<SboxCommandItem> items;
  final String hint;

  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  int _sel = 0;
  late final _screens = [for (final it in widget.items) if (!it.detail) it];
  late List<SboxCommandItem> _hits = _screens;

  @override
  void dispose() {
    _ctrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter(String q) {
    final f = SboxCommandPalette.fold(q.trim());
    setState(() {
      _sel = 0;
      if (f.isEmpty) {
        _hits = _screens;
        return;
      }
      final words = f.split(RegExp(r'\s+'));
      final scored = <(int, int, SboxCommandItem)>[];
      for (final (n, it) in widget.items.indexed) {
        final label = SboxCommandPalette.fold(tr(it.label));
        final hay = SboxCommandPalette.fold(
            '${tr(it.label)} ${tr(it.group)} ${it.subtitle == null ? '' : tr(it.subtitle!)} ${it.keywords.join(' ')}');
        if (!words.every(hay.contains)) continue;
        // Khớp nguyên cụm ở tên / mô tả / từ khóa trước; khớp nhờ tên nhóm xếp cuối —
        // «doanh thu» trước đây ra «Báo cáo thu chi» đầu tiên (chữ «doanh» lấy từ nhóm «Báo cáo kinh doanh»).
        final own = SboxCommandPalette.fold(
            '${tr(it.label)} ${it.subtitle == null ? '' : tr(it.subtitle!)} ${it.keywords.join(' ')}');
        final starts = ' ${hay.replaceAll(RegExp(r'[^a-z0-9]+'), ' ')}';
        // Khớp đầu một từ của tên trước khớp giữa chữ — «huy» ra «Xuất hủy» trước «Khuyến mãi» (k-huy-ến).
        final score = label.startsWith(f)
            ? 0
            : ' $label'.contains(' $f')
                ? 1
                : label.contains(f)
                    ? 2
                    : own.contains(f)
                        ? 3
                        : words.every(label.contains)
                            ? 4
                            // Mọi từ khớp ở đầu một chữ trước khớp giữa chữ — «hoa don ban» ra «Đơn hàng»
                            // (Hóa đơn · Bán hàng) trước «Màn hình bán hàng» (k-hóa đơn tạm).
                            : words.every((w) => starts.contains(' $w'))
                                ? 5
                                : words.every(own.contains)
                                    ? 6
                                    : 7;
        scored.add((it.detail && score < 4 ? score + 4 : score, n, it));
      }
      // Cùng điểm thì giữ thứ tự trong danh sách.
      scored.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
      _hits = [for (final s in scored) s.$3];
    });
  }

  void _move(int d) {
    if (_hits.isEmpty) return;
    setState(() => _sel = (_sel + d).clamp(0, _hits.length - 1));
    const rowH = 52.0;
    final target = _sel * rowH;
    if (_scroll.hasClients) {
      final pos = _scroll.position;
      if (target < pos.pixels) {
        _scroll.jumpTo(target);
      } else if (target + rowH > pos.pixels + pos.viewportDimension) {
        _scroll.jumpTo(target + rowH - pos.viewportDimension);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Align(
      alignment: const Alignment(0, -0.55),
      child: Material(
        color: SboxColors.surface,
        elevation: 0,
        shape: const RoundedRectangleBorder(borderRadius: SboxRadius.lgAll),
        clipBehavior: Clip.antiAlias,
        child: Container(
          width: size.width < 640 ? size.width - 24 : 600,
          constraints: BoxConstraints(maxHeight: size.height * 0.7),
          decoration: const BoxDecoration(boxShadow: SboxShadow.overlay),
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
              const SingleActivator(LogicalKeyboardKey.enter): () {
                if (_hits.isNotEmpty) Navigator.pop(context, _hits[_sel]);
              },
              const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.pop(context),
            },
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.all(SboxSpace.md),
                child: TextField(
                  controller: _ctrl,
                  autofocus: true,
                  onChanged: _filter,
                  style: SboxType.bodyStyle().copyWith(fontSize: SboxType.titleSm),
                  decoration: InputDecoration(
                    hintText: tr(widget.hint),
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Center(
                        widthFactor: 1,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: SboxColors.slate100,
                            borderRadius: SboxRadius.smAll,
                            border: Border.all(color: SboxColors.border),
                          ),
                          child: Text('Esc', style: SboxType.captionStyle()),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: _hits.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(SboxSpace.xl),
                        child: Text(tr('Không tìm thấy chức năng phù hợp'), style: SboxType.smallStyle()),
                      )
                    : ListView.builder(
                        controller: _scroll,
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: SboxSpace.xs),
                        itemCount: _hits.length,
                        itemExtent: 52,
                        itemBuilder: (_, i) {
                          final it = _hits[i];
                          final on = i == _sel;
                          return InkWell(
                            onTap: () => Navigator.pop(context, it),
                            onHover: (h) {
                              if (h) setState(() => _sel = i);
                            },
                            child: Container(
                              margin: const EdgeInsets.symmetric(horizontal: SboxSpace.sm),
                              padding: const EdgeInsets.symmetric(horizontal: SboxSpace.md),
                              decoration: BoxDecoration(
                                color: on ? SboxColors.brand50 : Colors.transparent,
                                borderRadius: SboxRadius.mdAll,
                              ),
                              child: Row(children: [
                                Icon(it.icon, size: 20, color: on ? SboxColors.brand600 : SboxColors.slate500),
                                const SizedBox(width: SboxSpace.md),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(tr(it.label),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: SboxType.bodyStyle(on ? SboxColors.brand900 : SboxColors.text)
                                              .copyWith(fontWeight: SboxType.medium)),
                                      // Mô tả trùng tên («Đặt lịch / Đặt lịch») — bỏ dòng lặp.
                                      if (it.subtitle != null && tr(it.subtitle!) != tr(it.label))
                                        Text(tr(it.subtitle!),
                                            maxLines: 1, overflow: TextOverflow.ellipsis, style: SboxType.captionStyle()),
                                    ],
                                  ),
                                ),
                                if (it.group.isNotEmpty)
                                  Text(tr(it.group), style: SboxType.captionStyle(SboxColors.slate400)),
                              ]),
                            ),
                          );
                        },
                      ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: SboxSpace.lg, vertical: SboxSpace.sm),
                decoration: const BoxDecoration(
                  color: SboxColors.slate50,
                  border: Border(top: BorderSide(color: SboxColors.border)),
                ),
                child: Row(children: [
                  Text(tr('↑↓ chọn · Enter mở · Esc đóng'), style: SboxType.captionStyle()),
                  const Spacer(),
                  Text(tr('${_hits.length} chức năng'), style: SboxType.captionStyle()),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
