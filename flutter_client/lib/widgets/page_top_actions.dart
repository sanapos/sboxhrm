import 'export_file_icon.dart';
import 'package:flutter/material.dart';

import 'pos/pos_theme.dart';
import 'pos/pos_touch_ui.dart';
import '../l10n/app_tr.dart';
import '../utils/responsive_helper.dart';
import '../utils/vietnamese_font.dart';

import '../theme/sbox_tokens.dart';
import 'sbox/scroll_aware_fab.dart';
/// Host đăng ký action của trang hiện tại lên top bar (main_layout).
class PageTopActions extends ChangeNotifier {
  PageTopActions._();
  static final PageTopActions instance = PageTopActions._();

  /// Mỗi nơi đăng ký (trang, thanh lọc…) giữ phần của mình; [actions] là gộp theo thứ tự đăng ký.
  final Map<Object, List<Widget>> _byOwner = {};
  static final Object _defaultOwner = Object();

  List<Widget> get actions => List<Widget>.unmodifiable([for (final l in _byOwner.values) ...l]);

  void setActions(List<Widget> actions, {Object? owner}) {
    final key = owner ?? _defaultOwner;
    if (actions.isEmpty) {
      // Gỡ nút cũng có thể xảy ra trong lúc dựng (đổi tab ẩn nút) → báo sau khung hình như khi thêm.
      if (_byOwner.remove(key) != null) WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
      return;
    }
    _byOwner[key] = List<Widget>.unmodifiable(actions);
    // Đăng ký trong lúc dựng khung hình → báo sau khung hình (tránh setState trong build).
    WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
  }

  void clear({Object? owner}) {
    final key = owner ?? _defaultOwner;
    if (_byOwner.remove(key) == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
  }

  /// Chiều cao cụm FAB mà [PageTopActionsFab] đang vẽ (0 khi không có) — danh sách
  /// chừa khoảng này ở cuối để thẻ cuối / nút ⋮ của thẻ không nằm dưới FAB.
  double fabStackHeight() {
    final hrm = actions.whereType<HrmTopBarAction>().toList(growable: false);
    if (hrm.isEmpty) return 0;
    final hasPrimary = hrm.any((a) => a.primary && a.onPressed != null);
    if (!hasPrimary) return 56;
    // FAB 56 + (nút ⋯ nhỏ, vùng chạm 48 + khoảng 10 nếu còn thao tác phụ).
    return 56 + (hrm.length > 1 ? 58 : 0);
  }
}

/// Đăng ký [actions] vào top bar khi widget còn mounted.
class RegisterPageTopActions extends StatefulWidget {
  const RegisterPageTopActions({
    super.key,
    required this.actions,
    required this.child,
  });

  final List<Widget> actions;
  final Widget child;

  @override
  State<RegisterPageTopActions> createState() => _RegisterPageTopActionsState();
}

class _RegisterPageTopActionsState extends State<RegisterPageTopActions> {
  /// Màn bị shell giữ ngầm (Offstage + TickerMode tắt) không được đẩy action lên top bar.
  bool _visible = true;

  void _sync() {
    if (_visible) {
      PageTopActions.instance.setActions(widget.actions, owner: this);
    } else {
      PageTopActions.instance.clear(owner: this);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context);
    _sync();
  }

  @override
  void didUpdateWidget(covariant RegisterPageTopActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    PageTopActions.instance.clear(owner: this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Nút action gọn cho top bar (desktop) / sheet FAB (mobile).
///
/// Mặc định **chỉ icon + tooltip** (tránh che title/search).
/// [primary] + [showLabel] mới hiện chữ ngắn cho CTA chính.
///
/// Mobile: toàn bộ action gom vào [PageTopActionsFab] góc dưới phải.
class HrmTopBarAction extends StatelessWidget {
  const HrmTopBarAction({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.primary = false,
    this.iconOnly = false,
    this.showLabel = false,
    this.pinOnMobile,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool primary;

  /// true = luôn chỉ biểu tượng. Mặc định false: [primary] + [showLabel] hiện chữ trên màn rộng
  /// (trước đây mặc định true nên showLabel không bao giờ có tác dụng — «Thêm phòng ban», «Yêu cầu
  /// đổi ca»… chỉ là «+» dù màn trống bảo «Bấm «Yêu cầu đổi ca»»).
  final bool iconOnly;

  /// Chỉ dùng với [primary] khi muốn chữ (vd. "Tạo đơn").
  final bool showLabel;

  /// `true` = luôn giữ trên thanh mobile; `false` = ưu tiên ẩn vào 「Thêm」;
  /// `null` = tự đoán (Tải lại / Xuất Excel / primary / Thêm mới).
  final bool? pinOnMobile;

  bool get prefersVisibleOnMobile {
    if (pinOnMobile != null) return pinOnMobile!;
    if (primary) return true;
    final l = label.toLowerCase();
    if (icon == Icons.refresh ||
        l.contains('tải lại') ||
        l.contains('làm mới') ||
        l.contains('refresh')) {
      return true;
    }
    if (l.contains('xuất excel') ||
        icon == Icons.file_download_outlined ||
        icon == Icons.table_chart_outlined ||
        icon == Icons.file_download) {
      return true;
    }
    if (icon == Icons.add ||
        icon == Icons.add_circle_outline ||
        icon == Icons.add_rounded ||
        l.startsWith('thêm') ||
        l.startsWith('tạo')) {
      return true;
    }
    return false;
  }

  /// Nút xuất Excel / PNG (đoán theo nhãn) → vẽ icon tệp thay cho [icon].
  ExportFileKind? get exportKind => exportFileKindForLabel(label);

  /// Icon cho menu / FAB: icon tệp với nút xuất, còn lại [icon].
  Widget leadingIcon({double size = 22, Color? color}) {
    final k = exportKind;
    if (k != null) return ExportFileIcon(k, size: size + 2, enabled: onPressed != null);
    return Icon(icon, size: size, color: color);
  }

  @override
  Widget build(BuildContext context) {
    final tip = tr(label);
    final wideEnough = MediaQuery.sizeOf(context).width >= 1100;
    final compact = Responsive.isMobile(context);
    // Máy cảm ứng (POS Android, máy tính bảng, web trên màn chạm): 44 px như điện thoại;
    // chuột giữ 36 px gọn.
    final minTap = compact || posIsTouchUi() ? 44.0 : 36.0;
    final export = exportKind;
    if (export != null) {
      // Xuất Excel / PNG: màn rộng có chữ ngắn, màn hẹp chỉ icon tệp (vẫn có tooltip).
      if (wideEnough && !compact) {
        return ExportFileButton(kind: export, tooltip: tip, onPressed: onPressed, minHeight: minTap);
      }
      return IconButton(
        onPressed: onPressed,
        tooltip: tip,
        icon: ExportFileIcon(export, size: compact ? 24 : 22, enabled: onPressed != null),
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.all(compact ? 10 : 8),
        constraints: BoxConstraints(minWidth: minTap, minHeight: minTap),
      );
    }
    final asIcon = iconOnly || !showLabel || !primary || !wideEnough;
    final onChrome = SboxOnChrome.of(context);
    final primaryBg = onChrome ? SboxColors.white : PosTheme.kiotBlue;
    final primaryFg = onChrome ? SboxColors.brand700 : Colors.white;

    if (asIcon) {
      if (primary) {
        return Tooltip(
          message: tip,
          child: FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: primaryBg,
              foregroundColor: primaryFg,
              disabledBackgroundColor: primaryBg.withValues(alpha: 0.35),
              padding: EdgeInsets.zero,
              minimumSize: Size(minTap, minTap),
              maximumSize: Size(minTap, minTap),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10)),
            ),
            child: Icon(icon, size: compact ? 20 : 18),
          ),
        );
      }
      return IconButton(
        onPressed: onPressed,
        tooltip: tip,
        icon: Icon(icon, size: compact ? 22 : 20),
        color: onChrome ? SboxColors.onChrome : PosTheme.textPrimary,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.all(compact ? 10 : 8),
        constraints: BoxConstraints(minWidth: minTap, minHeight: minTap),
      );
    }

    return FilledButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(tr(label), style: const TextStyle(fontSize: 13)),
      style: FilledButton.styleFrom(
        backgroundColor: primaryBg,
        foregroundColor: primaryFg,
        disabledBackgroundColor: primaryBg.withValues(alpha: 0.35),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        minimumSize: Size(0, minTap),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}

/// Mở sheet danh sách thao tác trang (dùng bởi FAB mobile / overflow desktop).
Future<void> showPageTopActionsSheet(
  BuildContext context,
  List<HrmTopBarAction> items,
) async {
  if (items.isEmpty) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: SboxColors.slate300,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: Text(
                  tr('Thao tác'),
                  style: vietnameseTextStyle(const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  )),
                ),
              ),
              ...items.map((a) {
                final enabled = a.onPressed != null;
                return ListTile(
                  enabled: enabled,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  minVerticalPadding: 12,
                  leading: CircleAvatar(
                    radius: 22,
                    backgroundColor: a.primary
                        ? PosTheme.kiotBlue.withValues(alpha: 0.12)
                        : SboxColors.slate100,
                    child: a.leadingIcon(
                      size: 22,
                      color: enabled
                          ? (a.primary
                              ? PosTheme.kiotBlue
                              : PosTheme.textPrimary)
                          : SboxColors.slate400,
                    ),
                  ),
                  title: Text(
                    tr(a.label),
                    style: vietnameseTextStyle(TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: enabled
                          ? SboxColors.slate900
                          : SboxColors.slate400,
                    )),
                  ),
                  onTap: !enabled
                      ? null
                      : () {
                          Navigator.pop(ctx);
                          a.onPressed?.call();
                        },
                );
              }),
            ],
          ),
        ),
      );
    },
  );
}

/// FAB góc dưới phải — gom toàn bộ action trang trên mobile (không chèn AppBar).
class PageTopActionsFab extends StatelessWidget {
  const PageTopActionsFab({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Responsive.isMobile(context)) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: PageTopActions.instance,
      builder: (context, _) {
        final acts = PageTopActions.instance.actions;
        final hrm = acts.whereType<HrmTopBarAction>().toList(growable: false);
        // Luôn dựng ScrollAwareFab, kể cả lúc trang chưa đăng ký nút: danh sách có thể vẽ xong trước, dựng sau thì không biết nó dài.
        return ScrollAwareFab(
          resetKey: hrm.map((a) => a.label).join('|'),
          longBuilder: (context) => _build(context, hrm, false, long: true),
          builder: (context, compact) => _build(context, hrm, compact),
        );
      },
    );
  }

  Widget _build(BuildContext context, List<HrmTopBarAction> hrm, bool compact, {bool long = false}) {
        if (hrm.isEmpty) return const SizedBox.shrink();
        // Đang cuộn đọc danh sách: chỉ còn một nút nhỏ, đỡ che tên và số tiền.
        if (compact) {
          final only = hrm.length == 1 ? hrm.first : null;
          return FloatingActionButton.small(
            heroTag: null,
            tooltip: tr(only?.label ?? 'Thao tác'),
            backgroundColor: SboxColors.isBoss ? SboxColors.action : PosTheme.kiotBlue,
            foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
            onPressed: only != null ? only.onPressed : () => showPageTopActionsSheet(context, hrm),
            child: only != null ? only.leadingIcon(size: 20) : const Icon(Icons.apps_rounded, size: 20),
          );
        }

        // Có thao tác chính (vd «Thêm ca») → nút có chữ; thao tác phụ gom vào nút nhỏ bên trái.
        // Cùng một hàng: xếp chồng thì che cột số tiền của hai dòng danh sách.
        final primary = hrm.where((a) => a.primary && a.onPressed != null).firstOrNull;
        if (primary != null) {
          final rest = hrm.where((a) => !identical(a, primary)).toList(growable: false);
          // Điện thoại, danh sách dài quá màn: nút có chữ + nút «…» chiếm hơn nửa bề ngang, đè lên tên nhân viên ngay khi mở
          // trang → chỉ để biểu tượng, xếp dọc sát mép phải (cột nút ⋮ / số). Danh sách ngắn, màn trống thì vẫn đủ chữ.
          if (long && MediaQuery.sizeOf(context).width < 480) {
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (rest.isNotEmpty) ...[
                FloatingActionButton.small(
                  heroTag: 'page_top_actions_more',
                  tooltip: tr('Thao tác khác'),
                  backgroundColor: Colors.white,
                  foregroundColor: PosTheme.kiotBlue,
                  onPressed: () => showPageTopActionsSheet(context, rest),
                  child: const Icon(Icons.more_horiz_rounded),
                ),
                const SizedBox(height: 10),
              ],
              FloatingActionButton(
                heroTag: 'page_top_actions_fab',
                tooltip: tr(primary.label),
                backgroundColor: SboxColors.isBoss ? SboxColors.action : PosTheme.kiotBlue,
                foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
                onPressed: primary.onPressed,
                child: primary.leadingIcon(size: 26),
              ),
            ]);
          }
          return Row(mainAxisSize: MainAxisSize.min, children: [
            if (rest.isNotEmpty) ...[
              FloatingActionButton.small(
                heroTag: 'page_top_actions_more',
                tooltip: tr('Thao tác khác'),
                backgroundColor: Colors.white,
                foregroundColor: PosTheme.kiotBlue,
                onPressed: () => showPageTopActionsSheet(context, rest),
                child: const Icon(Icons.more_horiz_rounded),
              ),
              const SizedBox(width: 10),
            ],
            FloatingActionButton.extended(
              heroTag: 'page_top_actions_fab',
              backgroundColor: SboxColors.isBoss ? SboxColors.action : PosTheme.kiotBlue,
              foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
              onPressed: primary.onPressed,
              icon: Icon(primary.icon),
              label: Text(tr(primary.label)),
            ),
          ]);
        }

        // 1 action → FAB chạy thẳng; nhiều action → mở danh sách.
        if (hrm.length == 1) {
          final only = hrm.first;
          return FloatingActionButton(
            heroTag: 'page_top_actions_fab',
            tooltip: tr(only.label),
            backgroundColor: SboxColors.isBoss ? SboxColors.action : PosTheme.kiotBlue,
            foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
            onPressed: only.onPressed,
            child: only.leadingIcon(size: 26),
          );
        }

        return FloatingActionButton(
          heroTag: 'page_top_actions_fab',
          tooltip: tr('Thao tác'),
          backgroundColor: SboxColors.isBoss ? SboxColors.action : PosTheme.kiotBlue,
          foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
          onPressed: () => showPageTopActionsSheet(context, hrm),
          child: const Icon(Icons.apps_rounded, size: 26),
        );
  }
}

/// Thanh action trang — desktop/tablet. Mobile dùng [PageTopActionsFab].
class PageTopActionsBar extends StatelessWidget {
  const PageTopActionsBar({
    super.key,
    required this.actions,
    this.maxWidth,
    this.reverse = false,
    this.maxVisibleOnMobile = 3,
  });

  final List<Widget> actions;
  final double? maxWidth;
  final bool reverse;

  /// Legacy: mobile AppBar không còn dùng bar này (đã chuyển FAB).
  final int maxVisibleOnMobile;

  @override
  Widget build(BuildContext context) {
    if (actions.isEmpty) return const SizedBox.shrink();
    // Mobile: action nằm ở FAB — không render trên thanh trên.
    if (Responsive.isMobile(context)) return const SizedBox.shrink();

    final children = [
      for (var i = 0; i < actions.length; i++) ...[
        if (i > 0) SizedBox(width: reverse ? 4 : 6),
        actions[i],
      ],
    ];

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: children,
    );

    final scroll = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      reverse: reverse,
      child: row,
    );

    if (maxWidth != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth!),
        child: scroll,
      );
    }
    return scroll;
  }
}
