import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/auth_provider.dart';
import '../../utils/media_query_safe_padding.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/pos_qty_rules.dart';
import '../../utils/responsive_helper.dart';
import '../hrm_page_chrome.dart';
import 'pos_hub_scope.dart';
import 'pos_theme.dart';
import '../safe_layout_widgets.dart';
import 'package:sbox_pos/l10n/app_tr.dart';

import '../sbox/sbox_table.dart';
import '../sbox/scroll_aware_fab.dart';
import '../../theme/sbox_tokens.dart';
/// Xác nhận và đăng xuất khỏi POS / cửa hàng.
Future<void> showPosLogoutDialog(BuildContext context) async {
  final l = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr(l.logout)),
      content: Text(tr(l.logoutConfirm)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(tr(l.cancel)),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: FilledButton.styleFrom(backgroundColor: Colors.red),
          child: Text(tr(l.logout)),
        ),
      ],
    ),
  );
  if (ok == true && context.mounted) {
    final auth = Provider.of<AuthProvider>(context, listen: false);
    // Đóng các trang đang mở (Cài đặt, Thiết lập…) về gốc trước khi đăng xuất —
    // trước đây đăng xuất từ trang Cài đặt vẫn đứng lại ở trang đó, không về đăng nhập.
    Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
    await auth.logout();
  }
}

/// Thẻ tài khoản POS — đồng bộ Tổng quan & Nhiều hơn.
class PosMobileProfileCard extends StatelessWidget {
  const PosMobileProfileCard({
    super.key,
    required this.name,
    required this.subtitle,
  });

  final String name;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final displayName = (auth.user?.fullName ?? name).trim().isEmpty
        ? name
        : (auth.user?.fullName ?? name);
    final displaySub = (auth.user?.department ?? '').trim().isNotEmpty
        ? auth.user!.department!.trim()
        : ((auth.user?.position ?? '').trim().isNotEmpty
            ? auth.user!.position!.trim()
            : (subtitle.trim().isNotEmpty
                ? subtitle
                : (auth.user?.email ?? '')));
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => NavigationNotifier.goToModule('Settings'),
        borderRadius: BorderRadius.circular(14),
        child: Container(
      decoration: PosTheme.mobileCardDecoration(),
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : PosTheme.kiotBlueLight,
            child: Text(
              tr(displayName.isNotEmpty ? displayName[0].toUpperCase() : 'S'),
              style: const TextStyle(
                color: SboxColors.isBoss ? SboxColors.gold : PosTheme.kiotBlue,
                fontWeight: FontWeight.bold,
                fontSize: 20,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trName(displayName),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  tr(displaySub.isEmpty ? 'Cài đặt' : displaySub),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: PosTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: tr('Cài đặt'),
            onPressed: () => NavigationNotifier.goToModule('Settings'),
            icon: const Icon(Icons.person_outline, color: PosTheme.kiotBlue),
          ),
          IconButton(
            tooltip: tr('Đăng xuất'),
            onPressed: () => showPosLogoutDialog(context),
            icon: Icon(Icons.logout, color: Colors.red.shade600),
          ),
        ],
      ),
        ),
      ),
    );
  }
}

/// Một ô trong lưới section POS hub.
class PosMobileHubGridItem {
  const PosMobileHubGridItem({
    required this.label,
    required this.icon,
    required this.onTap,
    this.subtitle,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  /// Dòng phụ dưới tên (thẻ màn rộng kiểu Trang chủ SBOX POS) — vd «Thu ngân», «Báo bếp».
  final String? subtitle;
}

/// Khối section POS — tiêu đề + nội dung tùy ý (list, metric…).
class PosMobileHubSection extends StatelessWidget {
  const PosMobileHubSection({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: PosTheme.mobileCardDecoration(),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  tr(title),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

/// Lưới kiểu KiotViet — tự tăng cột theo bề rộng (mobile 3 → desktop 6).
class PosMobileHubSectionGrid extends StatelessWidget {
  const PosMobileHubSectionGrid({
    super.key,
    required this.title,
    required this.items,
    this.crossAxisCount,
    this.icon,
    this.subtitle,
  });

  final String title;
  final List<PosMobileHubGridItem> items;
  final int? crossAxisCount;

  /// Ô icon cạnh tiêu đề nhóm (kiểu Trang chủ SBOX POS).
  final IconData? icon;

  /// Mô tả ngắn sau tiêu đề nhóm («· Thu ngân, đơn hàng, bếp, đặt lịch»).
  final String? subtitle;

  static int columnsForWidth(double width) {
    if (width >= 1100) return 6;
    if (width >= 860) return 5;
    if (width >= 560) return 4;
    return 3;
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    if (SboxColors.posApp) return _PosHomeSection(section: this);
    return LayoutBuilder(
      builder: (context, constraints) {
        final cols =
            crossAxisCount ?? columnsForWidth(constraints.maxWidth);
        final roomy = cols >= 4;
        return PosMobileHubSection(
          title: title,
          child: SafeFixedGrid(
            crossAxisCount: cols,
            spacing: roomy ? 8 : 4,
            runSpacing: roomy ? 8 : 4,
            // Chiều cao theo nội dung (biểu tượng + 2 dòng chữ, có tính cỡ chữ máy) — trước đây
            // theo tỉ lệ ô vuông nên điện thoại bị thừa nửa ô trống, trang chủ dài lê thê.
            itemHeight: roomy
                ? 60 + 30 * MediaQuery.textScalerOf(context).scale(1)
                : 52 + 27 * MediaQuery.textScalerOf(context).scale(1),
            itemCount: items.length,
            itemBuilder: (context, index) => _PosMobileHubGridTile(
              item: items[index],
              large: roomy,
            ),
          ),
        );
      },
    );
  }
}

class _PosMobileHubGridTile extends StatelessWidget {
  const _PosMobileHubGridTile({
    required this.item,
    this.large = false,
  });

  final PosMobileHubGridItem item;
  final bool large;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: item.onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: large ? 10 : 8,
          horizontal: large ? 6 : 4,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              item.icon,
              color: PosTheme.kiotBlue,
              size: large ? 28 : 26,
            ),
            SizedBox(height: large ? 8 : 6),
            Text(
              tr(item.label),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: large ? 12.5 : 11,
                height: 1.2,
                fontWeight: large ? FontWeight.w500 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Ô icon kiểu logo app (giống Trang chủ SBOX POS Android 7): nền chuyển màu thương hiệu, icon trắng.
class PosHomeIconBox extends StatelessWidget {
  const PosHomeIconBox({
    super.key,
    required this.icon,
    this.size = 44,
    this.iconSize = 24,
    this.radius = SboxRadius.md,
  });

  final IconData icon;
  final double size;
  final double iconSize;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [SboxColors.iconTileLight, SboxColors.iconTileDark],
          ),
          borderRadius: BorderRadius.circular(radius + 2),
        ),
        child: Icon(icon, size: iconSize, color: SboxColors.iconOnTile),
      );
}

/// Nhóm chức năng kiểu Trang chủ SBOX POS Android 7: tiêu đề có ô icon, màn rộng là lưới thẻ
/// (ô icon · tên · dòng phụ), màn hẹp là ô icon trên chữ.
class _PosHomeSection extends StatelessWidget {
  const _PosHomeSection({required this.section});

  final PosMobileHubSectionGrid section;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      final wide = w >= 700;
      final header = Row(children: [
        PosHomeIconBox(icon: section.icon ?? Icons.apps_rounded, size: wide ? 40 : 28, iconSize: wide ? 20 : 16, radius: SboxRadius.sm),
        const SizedBox(width: SboxSpace.md),
        Flexible(
          child: Text(tr(section.title),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: wide ? SboxType.titleStyle() : SboxType.titleSmStyle()),
        ),
        if ((section.subtitle ?? '').isNotEmpty && wide) ...[
          const SizedBox(width: SboxSpace.sm),
          Flexible(
            flex: 2,
            child: Text('· ${tr(section.subtitle!)}',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: SboxType.bodyStyle(SboxColors.textMuted)),
          ),
        ],
      ]);
      if (!wide) {
        final cols = w >= 480 ? 5 : (w >= 280 ? 4 : 3);
        return Container(
          decoration: BoxDecoration(
            color: SboxColors.surface,
            borderRadius: SboxRadius.lgAll,
            border: Border.all(color: SboxColors.border),
          ),
          padding: const EdgeInsets.fromLTRB(SboxSpace.md, SboxSpace.md, SboxSpace.md, SboxSpace.xs),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            header,
            const SizedBox(height: SboxSpace.sm),
            Wrap(children: [
              for (final it in section.items)
                SizedBox(
                  width: (w - SboxSpace.md * 2) / cols,
                  child: InkWell(
                    onTap: it.onTap,
                    borderRadius: SboxRadius.mdAll,
                    child: SizedBox(
                      height: 96,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: SboxSpace.xxs, vertical: SboxSpace.sm),
                        child: Column(children: [
                          PosHomeIconBox(icon: it.icon),
                          const SizedBox(height: 6),
                          Text(tr(it.label),
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: SboxType.captionStyle(SboxColors.text).copyWith(height: 1.25)),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ]),
        );
      }
      // Cùng số cột với Trang chủ SBOX POS Android 7 ở bề rộng tương ứng.
      final cols = section.crossAxisCount ?? (w >= 1500 ? 5 : (w >= 900 ? 4 : (w >= 600 ? 3 : 2)));
      const gap = SboxSpace.lg;
      final tileW = (w - gap * (cols - 1)) / cols;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        const SizedBox(height: SboxSpace.md),
        Wrap(spacing: gap, runSpacing: gap, children: [
          for (final it in section.items) SizedBox(width: tileW, child: _PosHomeMenuCard(item: it)),
        ]),
      ]);
    });
  }
}

/// Thẻ chức năng màn rộng (giống _MenuCard Trang chủ SBOX POS Android 7).
class _PosHomeMenuCard extends StatelessWidget {
  const _PosHomeMenuCard({required this.item});

  final PosMobileHubGridItem item;

  @override
  Widget build(BuildContext context) {
    final label = tr(item.label);
    final sub = item.subtitle == null ? '' : tr(item.subtitle!);
    final showSub = sub.isNotEmpty && sub.trim() != label.trim();
    return Material(
      color: SboxColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: SboxRadius.lgAll,
        side: const BorderSide(color: SboxColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: item.onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints.tightFor(height: 80),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: SboxSpace.md + 2, vertical: SboxSpace.md),
            child: Row(children: [
              PosHomeIconBox(icon: item.icon, size: 42, iconSize: 22),
              const SizedBox(width: SboxSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(label,
                        style: SboxType.bodyStrong().copyWith(height: 1.3), maxLines: 2, overflow: TextOverflow.ellipsis),
                    if (showSub) ...[
                      const SizedBox(height: SboxSpace.xxs),
                      Text(sub,
                          style: SboxType.captionStyle(SboxColors.textMuted).copyWith(fontWeight: SboxType.regular),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ],
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Ô số liệu compact trong section Tổng quan.
class PosMobileMetricTile extends StatelessWidget {
  const PosMobileMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.subtitle,
    this.icon,
    this.valueColor,
  });

  final String label;
  final String value;
  final String? subtitle;
  final IconData? icon;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SboxColors.slate50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: PosTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: PosTheme.kiotBlue),
                const SizedBox(width: 4),
              ],
              Expanded(
                child: Text(
                  tr(label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: PosTheme.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Co chữ cho số lớn (1.338.856.000 đ) thay vì cắt «1.338.856....».
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              tr(value),
              maxLines: 1,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: valueColor ?? PosTheme.textPrimary,
              ),
            ),
          ),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              tr(subtitle!),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10,
                color: PosTheme.textSecondary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// POS dùng layout mobile (thẻ + cuộn dọc) thay vì bảng ngang.
bool posUseMobileList(BuildContext context) =>
    !Responsive.preferTableListLayout(context);

/// SafeArea trên cùng — hub / AppBar ngoài đã xử lý thì bỏ qua.
/// Trang push từ «Nhiều hơn» (báo cáo, kho, sổ sách…) luôn cần chừa status bar.
bool posNeedsTopSafeArea(BuildContext context) {
  if (!posUseMobileList(context)) return false;
  if (PosHubScope.pushedSubPageOf(context)) return true;
  if (PosHubScope.of(context)) return false;
  if (HrmShellChrome.isVisible(context)) return false;
  return true;
}

/// Bọc nội dung mobile POS (giống màn Bán hàng: SafeArea top, full width).
Widget posMobileSafeBody(BuildContext context, Widget child) {
  if (!posNeedsTopSafeArea(context)) return child;
  return withFallbackTopInset(
    context,
    SafeArea(bottom: false, child: child),
  );
}

/// Thanh thu/gọn bộ lọc — mặc định đóng để đọc danh sách.
class PosFilterCollapse extends StatelessWidget {
  const PosFilterCollapse({
    super.key,
    required this.expanded,
    required this.onToggle,
    required this.child,
    this.title = 'Bộ lọc',
    this.subtitle,
  });

  final bool expanded;
  final VoidCallback onToggle;
  final Widget child;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    const accent = PosTheme.kiotBlue;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: accent.withOpacity(0.08),
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            onTap: onToggle,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.tune, size: 16, color: accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          tr(title),
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                            color: accent,
                          ),
                        ),
                        if (!expanded &&
                            subtitle != null &&
                            subtitle!.trim().isNotEmpty)
                          Text(
                            tr(subtitle!),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: PosTheme.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: accent,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (expanded) ...[
          const SizedBox(height: 8),
          child,
        ],
      ],
    );
  }
}

/// Mở bottom sheet bộ lọc trên mobile (có Đặt lại / Áp dụng).
Future<void> showPosMobileFilterSheet(
  BuildContext context, {
  required Widget child,
  String title = 'Bộ lọc',
  VoidCallback? onReset,
  VoidCallback? onApply,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.72,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (_, scrollCtrl) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(
              children: [
                Text(tr(title),
                    style: const TextStyle(
                        fontSize: 18, fontWeight: FontWeight.w600)),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.pop(ctx),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: SingleChildScrollView(
              controller: scrollCtrl,
              padding: const EdgeInsets.all(16),
              child: child,
            ),
          ),
          if (onReset != null || onApply != null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Row(
                  children: [
                    if (onReset != null)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () {
                            onReset();
                            Navigator.pop(ctx);
                          },
                          style: OutlinedButton.styleFrom(
                            foregroundColor: PosTheme.kiotBlue,
                            side: const BorderSide(color: PosTheme.kiotBlue),
                            minimumSize: const Size(0, 44),
                          ),
                          child: Text(tr('Đặt lại')),
                        ),
                      ),
                    if (onReset != null && onApply != null)
                      const SizedBox(width: 10),
                    if (onApply != null)
                      Expanded(
                        child: FilledButton(
                          onPressed: () {
                            onApply();
                            Navigator.pop(ctx);
                          },
                          style: PosTheme.mobilePrimaryButton,
                          child: Text(tr('Áp dụng')),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Desktop: sidebar lọc + nội dung. Mobile: chỉ nội dung + nút lọc trên header.
class PosResponsiveFilterLayout extends StatelessWidget {
  const PosResponsiveFilterLayout({
    super.key,
    required this.filterPanel,
    required this.child,
    this.onOpenFilters,
    this.activeFilterCount = 0,
  });

  final Widget filterPanel;
  final Widget child;
  final VoidCallback? onOpenFilters;
  final int activeFilterCount;

  @override
  Widget build(BuildContext context) {
    if (posUseMobileList(context)) {
      return child;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        filterPanel,
        Expanded(child: child),
      ],
    );
  }
}

/// Header trang danh sách POS (mobile gọn).
class PosMobileListHeader extends StatelessWidget {
  const PosMobileListHeader({
    super.key,
    required this.icon,
    required this.title,
    this.onCreate,
    this.createLabel = 'Tạo mới',
    this.onRefresh,
    this.onOpenFilters,
    this.activeFilterCount = 0,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final VoidCallback? onCreate;
  final String createLabel;
  final VoidCallback? onRefresh;
  final VoidCallback? onOpenFilters;
  final int activeFilterCount;
  final List<Widget>? trailing;

  @override
  Widget build(BuildContext context) {
    final mobile = posUseMobileList(context);
    return ListenableBuilder(
      listenable: NavigationNotifier.mobileDrawerModuleActive,
      builder: (context, _) {
        final pushed = PosHubScope.pushedSubPageOf(context);
        final hideTitle = mobile && HrmPageChrome.hideInPageTitle(context);
        final showBack = pushed || HrmPageChrome.isPushedOverShell(context);

        Widget actionButtons() => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onOpenFilters != null)
                  IconButton(
                    tooltip: tr('Bộ lọc'),
                    onPressed: onOpenFilters,
                    icon: Badge(
                      isLabelVisible: activeFilterCount > 0,
                      label: Text(tr('$activeFilterCount')),
                      child: const Icon(Icons.filter_list),
                    ),
                  ),
                if (trailing != null) ...trailing!,
              ],
            );

        return Container(
          color: Colors.white,
          padding:
              EdgeInsets.fromLTRB(mobile ? 12 : 16, 10, mobile ? 8 : 16, 10),
          child: mobile
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!hideTitle)
                      Row(
                        children: [
                          if (showBack)
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.arrow_back),
                              onPressed: () => Navigator.maybePop(context),
                            ),
                          if (!showBack) ...[
                            Icon(icon,
                                color: PosTheme.kiotBlue, size: 22),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(
                              tr(title),
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          actionButtons(),
                        ],
                      )
                    else if (onOpenFilters != null ||
                        onRefresh != null ||
                        (trailing != null && trailing!.isNotEmpty))
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [actionButtons()],
                      ),
                    if (onCreate != null) ...[
                      if (!hideTitle || onOpenFilters != null || onRefresh != null)
                        const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: onCreate,
                          icon: const Icon(Icons.add, size: 18),
                          label: Text(tr(createLabel)),
                          style: FilledButton.styleFrom(
                            backgroundColor: PosTheme.kiotBlue,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                          ),
                        ),
                      ),
                    ],
                  ],
                )
              : Row(
                  children: [
                    // Mở đè từ menu ☰ bán hàng / «Nhiều hơn» (máy POS ngang) — trước đây chỉ có
                    // icon, không nút quay lại → kẹt ở màn, phải bấm Back hệ thống.
                    if (showBack && Navigator.of(context).canPop())
                      IconButton(
                        tooltip: tr('Quay lại'),
                        icon: const Icon(Icons.arrow_back),
                        onPressed: () => Navigator.maybePop(context),
                      )
                    else
                      Icon(icon, color: PosTheme.kiotBlue),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(tr(title),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
                    ),
                    if (onCreate != null)
                      FilledButton.icon(
                        onPressed: onCreate,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(tr(createLabel)),
                        style: FilledButton.styleFrom(
                            backgroundColor: PosTheme.kiotBlue),
                      ),
                    if (trailing != null) ...trailing!,
                    if (onRefresh != null) ...[
                      const SizedBox(width: 8),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

class PosMobileField {
  const PosMobileField(this.label, this.value);
  final String label;
  final String value;
}

/// Thẻ phiếu/chứng từ có thể mở rộng — dùng cho danh sách POS trên mobile.
class PosMobileExpandableDocCard extends StatelessWidget {
  const PosMobileExpandableDocCard({
    super.key,
    required this.expanded,
    required this.onTap,
    required this.code,
    required this.status,
    required this.fields,
    this.detail,
    this.trailing,
    this.accentColor = PosTheme.kiotBlue,
  });

  final bool expanded;
  final VoidCallback onTap;
  final String code;
  final Widget? trailing;
  final Widget status;
  final List<PosMobileField> fields;
  final Widget? detail;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: PosTheme.mobileCardDecoration(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        expanded
                            ? Icons.keyboard_arrow_down
                            : Icons.keyboard_arrow_right,
                        size: 22,
                        color: PosTheme.textSecondary,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          tr(code),
                          style: TextStyle(
                            color: accentColor,
                            fontWeight: FontWeight.w600,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      status,
                      if (trailing != null) trailing!,
                    ],
                  ),
                  if (!expanded && fields.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ...fields.take(3).map(_kv),
                  ],
                ],
              ),
            ),
          ),
          if (expanded && detail != null)
            Container(
              width: double.infinity,
              color: SboxColors.slate50,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: detail,
            ),
        ],
      ),
    );
  }

  Widget _kv(PosMobileField f) {
    return Padding(
      padding: const EdgeInsets.only(left: 26, bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(tr(f.label),
                style: const TextStyle(
                    fontSize: 12, color: PosTheme.textSecondary)),
          ),
          Expanded(
            child: Text(tr(f.value),
                style: const TextStyle(fontSize: 13),
                textAlign: TextAlign.right),
          ),
        ],
      ),
    );
  }
}

/// Phân trang gọn cho mobile.
class PosMobilePager extends StatelessWidget {
  const PosMobilePager({
    super.key,
    required this.total,
    required this.page,
    required this.pageSize,
    required this.onPageChanged,
    this.label = 'phiếu',
  });

  final int total;
  final int page;
  final int pageSize;
  final ValueChanged<int> onPageChanged;
  final String label;

  @override
  Widget build(BuildContext context) {
    if (total <= pageSize) return const SizedBox.shrink();
    // Thanh phân trang chuẩn SBOX (tự gọn trên điện thoại). Kéo hết chiều ngang: trong Column
    // căn giữa thanh trắng co theo nội dung, hai bên lộ nền xám.
    return SizedBox(
      width: double.infinity,
      child: SboxPager(page: page, pageSize: pageSize, total: total, onPage: onPageChanged),
    );
  }
}

/// Thanh hành động cố định dưới màn editor mobile.
class PosMobileEditorActionBar extends StatelessWidget {
  const PosMobileEditorActionBar({
    super.key,
    required this.children,
  });

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 8,
      color: Colors.white,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// Thẻ dòng hàng trong editor mobile.
class PosMobileLineItemCard extends StatelessWidget {
  const PosMobileLineItemCard({
    super.key,
    required this.index,
    required this.code,
    required this.name,
    required this.fields,
    this.trailing,
    this.onRemove,
  });

  final int index;
  final String code;
  final String name;
  final List<Widget> fields;
  final Widget? trailing;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: PosTheme.mobileCardDecoration(),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 12,
                backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : PosTheme.kiotBlueLight,
                child: Text(
                  tr('$index'),
                  style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: SboxColors.isBoss ? SboxColors.gold : PosTheme.kiotBlue),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(trLabel(name),
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14)),
                    Text(tr(code),
                        style: const TextStyle(
                            fontSize: 12, color: PosTheme.textSecondary)),
                  ],
                ),
              ),
              if (onRemove != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  // Xóa món trên điện thoại / máy POS: đủ 44 cho ngón tay.
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  onPressed: onRemove,
                  icon: Icon(Icons.delete_outline,
                      size: 20, color: Colors.red.shade400),
                ),
            ],
          ),
          if (fields.isNotEmpty) ...[
            const SizedBox(height: 10),
            ...fields,
          ],
          if (trailing != null) ...[
            const SizedBox(height: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Layout editor mobile: cuộn dọc (tìm hàng + dòng + thông tin phiếu).
Widget posMobileEditorScrollBody({
  required Widget searchBar,
  required Widget lines,
  required Widget metaPanel,
  Widget? actionBar,
}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              searchBar,
              lines,
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: DecoratedBox(
                  decoration: PosTheme.mobileCardDecoration(),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: metaPanel,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      if (actionBar != null) actionBar,
    ],
  );
}

/// Layout editor: desktop Row, mobile Column + panel meta có thể cuộn.
class PosMobileEditorShell extends StatelessWidget {
  const PosMobileEditorShell({
    super.key,
    required this.main,
    required this.sidePanel,
    this.sidePanelWidth = 320,
    this.mobileActionBar,
  });

  final Widget main;
  final Widget sidePanel;
  final double sidePanelWidth;
  final Widget? mobileActionBar;

  @override
  Widget build(BuildContext context) {
    if (!posUseMobileList(context)) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(flex: 3, child: main),
          SizedBox(width: sidePanelWidth, child: sidePanel),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: main),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: DecoratedBox(
                    decoration: PosTheme.mobileCardDecoration(),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: sidePanel,
                    ),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 80)),
            ],
          ),
        ),
        if (mobileActionBar != null) mobileActionBar!,
      ],
    );
  }
}

/// Header mobile POS — đồng bộ với màn Bán hàng (SafeArea + nút Home trong hub).
class PosMobileKiotHeader extends StatelessWidget {
  const PosMobileKiotHeader({
    super.key,
    required this.title,
    this.onSearch,
    this.onFilter,
    this.onSort,
    this.onMore,
    this.onRefresh,
    this.onHome,
    this.activeFilterCount = 0,
    this.filterChips,
    this.trailing,
    this.moreOpensMenu = false,
  });

  final String title;
  final VoidCallback? onSearch;
  final VoidCallback? onFilter;
  final VoidCallback? onSort;
  final VoidCallback? onMore;
  final VoidCallback? onRefresh;
  final VoidCallback? onHome;
  final int activeFilterCount;
  final Widget? filterChips;
  final List<Widget>? trailing;
  /// ⋯ mở thẳng [onMore] (màn tự liệt kê lọc / sắp xếp / mọi chức năng) — không qua popup
  /// «Bộ lọc · Sắp xếp · Đồng bộ · Thêm chức năng» hai tầng.
  final bool moreOpensMenu;

  @override
  Widget build(BuildContext context) {
    final inHub = PosHubScope.of(context);
    final pushed = PosHubScope.pushedSubPageOf(context);
    final pushedOverShell = HrmPageChrome.isPushedOverShell(context);
    final showBack = (pushed || pushedOverShell) && !inHub;
    final compactHeader = inHub;
    // Tablet trong khung MainLayout: thanh trên đã có «← Hàng hóa» — không lặp tiêu đề lần 2,
    // chỉ giữ hàng nút tìm / lọc / sắp xếp.
    final shellShowsTitle = !inHub && !showBack && HrmShellChrome.isVisible(context);
    // Khung đã có tiêu đề mà trang không có nút nào (Bảng giá…) → khỏi vẽ hàng trống + vạch kẻ.
    if (shellShowsTitle &&
        (trailing == null || trailing!.isEmpty) &&
        filterChips == null &&
        onSearch == null &&
        onFilter == null &&
        onSort == null &&
        onMore == null &&
        onRefresh == null) {
      return const SizedBox.shrink();
    }
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
              inHub ? 4 : (pushed ? 0 : 12), SboxColors.isBoss ? 0 : 4, 4, 0),
          child: Row(
            children: [
              if (showBack)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: tr('Quay lại'),
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.maybePop(context),
                ),
              if (inHub)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: tr(NavigationNotifier.mainLayoutReady.value
                      ? 'Về SBOX HRM'
                      : 'Về trang chủ'),
                  icon: Icon(
                    NavigationNotifier.mainLayoutReady.value
                        ? Icons.apps_outlined
                        : Icons.home_outlined,
                    color: SboxColors.appBarFg(PosTheme.textPrimary),
                  ),
                  onPressed: onHome ??
                      NavigationNotifier.leavePosHubToAppHome,
                ),
              if (shellShowsTitle)
                const Spacer()
              else
                Expanded(
                  child: Text(
                    tr(title),
                    style: TextStyle(
                      fontSize: SboxColors.isBoss ? 16 : 18,
                      fontWeight: FontWeight.bold,
                      color: SboxColors.appBarFg(PosTheme.textPrimary),
                    ),
                  ),
                ),
              if (trailing != null) ...trailing!,
              if (compactHeader)
                _buildCompactActions(context)
              else ...[
              if (filterChips != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: filterChips!,
                ),
              if (onSearch != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: onSearch,
                  icon: const Icon(Icons.search),
                  tooltip: tr('Tìm kiếm'),
                ),
              if (onFilter != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: onFilter,
                  icon: Badge(
                    isLabelVisible: activeFilterCount > 0,
                    label: Text(tr('$activeFilterCount')),
                    child: const Icon(Icons.filter_list, size: 22),
                  ),
                ),
              if (onSort != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: onSort,
                  icon: const Icon(Icons.import_export),
                  tooltip: tr('Sắp xếp'),
                ),
              if (onMore != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: onMore,
                  icon: const Icon(Icons.more_horiz),
                  tooltip: tr('Thêm'),
                ),
              ],
            ],
          ),
        ),
        if (!SboxColors.posApp && !SboxColors.isBoss) const Divider(height: 1, color: PosTheme.border),
      ],
    );
    final bar = Material(
      color: SboxColors.appBarBg(Colors.white),
      child: posNeedsTopSafeArea(context)
          ? withFallbackTopInset(
              context,
              SafeArea(bottom: false, child: content),
            )
          : withFallbackTopInset(context, content),
    );
    return SboxColors.posApp ? sboxOnChromeScope(bar) : sboxBarScope(bar);
  }

  Widget _buildCompactActions(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (filterChips != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: filterChips!,
          ),
        if (onRefresh != null)
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onRefresh,
            icon: const Icon(Icons.sync),
            tooltip: tr('Đồng bộ'),
          ),
        if (onSearch != null)
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onSearch,
            icon: const Icon(Icons.search),
            tooltip: tr('Tìm kiếm'),
          ),
        if (moreOpensMenu && onMore != null)
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: onMore,
            tooltip: tr('Chức năng'),
            icon: Badge(
              isLabelVisible: activeFilterCount > 0,
              label: Text(tr('$activeFilterCount')),
              child: const Icon(Icons.more_horiz),
            ),
          )
        else
        PopupMenuButton<String>(
          icon: Badge(
            isLabelVisible: activeFilterCount > 0,
            label: Text(tr('$activeFilterCount')),
            child: const Icon(Icons.more_horiz),
          ),
          onSelected: (v) {
            switch (v) {
              case 'filter':
                onFilter?.call();
              case 'sort':
                onSort?.call();
              case 'refresh':
                onRefresh?.call();
              case 'more':
                onMore?.call();
            }
          },
          itemBuilder: (ctx) => [
            if (onFilter != null)
              PopupMenuItem(
                value: 'filter',
                child: Text(
                  tr(activeFilterCount > 0
                      ? 'Bộ lọc ($activeFilterCount)'
                      : 'Bộ lọc'),
                ),
              ),
            if (onSort != null)
              PopupMenuItem(value: 'sort', child: Text(tr('Sắp xếp'))),
            if (onRefresh != null)
              PopupMenuItem(value: 'refresh', child: Text(tr('Đồng bộ'))),
            if (onMore != null)
              PopupMenuItem(value: 'more', child: Text(tr('Thêm chức năng'))),
          ],
        ),
      ],
    );
  }
}

/// Dòng hàng hoá mobile: ảnh | tên+mã | giá+tồn.
class PosMobileProductRow extends StatelessWidget {
  const PosMobileProductRow({
    super.key,
    required this.name,
    required this.code,
    required this.priceText,
    required this.stockText,
    this.image,
    this.onTap,
    this.onLongPress,
    this.kiotSellStyle = false,
    this.orderReservedText,
    this.onScanCode,
    this.isSelected = false,
    this.selectedQty,
    this.onIncrement,
    this.onDecrement,
    this.onQtyTap,
    this.typeBadge,
    this.unitLabel,
    this.onUnitTap,
    this.stockPill = false,
    this.stockOut = false,
    this.onStockTap,
  });

  final String name;
  final String code;
  final String priceText;
  final String stockText;

  /// Danh sách Hàng hóa: tồn hiện thành nhãn màu (xanh / đỏ khi hết), bấm được ([onStockTap]).
  final bool stockPill;
  final bool stockOut;
  final VoidCallback? onStockTap;
  final Widget? typeBadge;
  final Widget? image;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  /// Đơn vị đang chọn (M/L…). Hiện badge gọn trên dòng mã, không tốn hàng riêng.
  final String? unitLabel;
  final VoidCallback? onUnitTap;
  /// Kiểu KiotViet bán hàng: badge tồn dưới mã, giá bên phải.
  final bool kiotSellStyle;
  final String? orderReservedText;
  final VoidCallback? onScanCode;
  final bool isSelected;
  final double? selectedQty;
  final VoidCallback? onIncrement;
  final VoidCallback? onDecrement;
  final VoidCallback? onQtyTap;

  @override
  Widget build(BuildContext context) {
    final showStepper = (selectedQty ?? 0) > 0 &&
        (onIncrement != null || onDecrement != null);
    // Đang chọn: tồn chuyển sang dòng mã để cột phải chỉ còn bộ +/- và giá.
    final stockOnLeft = showStepper && stockText.isNotEmpty;
    return Material(
      color: isSelected ? (SboxColors.posApp ? SboxColors.page : Color(0xFFE8F0FE)) : Colors.white,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          // Chiều cao dòng cố định dù chọn hay chưa: trước đây chọn 1 món thì dòng cao thêm
          // ~16dp, các dòng dưới bị đẩy xuống → bấm liền tay trúng nhầm món khác.
          child: ConstrainedBox(
            // 58 đủ cho tên 2 dòng + dòng mã; cỡ chữ máy lớn hơn thì cao theo.
            constraints: BoxConstraints(minHeight: kiotSellStyle ? MediaQuery.textScalerOf(context).scale(58) : 0),
            child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: image ??
                      ColoredBox(
                        color: PosTheme.kiotBlueLight,
                        child: Icon(Icons.inventory_2_outlined,
                            color: PosTheme.kiotBlue.withOpacity(0.5)),
                      ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      trLabel(name),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w600,
                        height: 1.2,
                        color: isSelected
                            ? PosTheme.kiotBlue
                            : PosTheme.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            tr(code),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              color: PosTheme.textSecondary,
                            ),
                          ),
                        ),
                        if (typeBadge != null) ...[
                          const SizedBox(width: 6),
                          typeBadge!,
                        ],
                        if (unitLabel != null && unitLabel!.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          _inlineUnitBadge(
                            label: unitLabel!,
                            onTap: onUnitTap,
                            selected: isSelected,
                          ),
                        ],
                        // Cùng hàng với mã: thêm một hàng riêng thì tên 2 dòng làm dòng cao vọt lên khi chọn.
                        if (stockOnLeft) ...[
                          const SizedBox(width: 6),
                          Flexible(child: _stockLabel()),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: 84,
                  maxWidth: showStepper ? 120 : 104,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (showStepper) ...[
                      Align(
                        alignment: Alignment.centerRight,
                        child: _qtyStepper(
                          qty: selectedQty!,
                          onMinus: onDecrement,
                          onPlus: onIncrement ?? onTap,
                          onQtyTap: onQtyTap,
                        ),
                      ),
                      const SizedBox(height: 2),
                    ],
                    Text(
                      tr(priceText),
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        height: 1.2,
                        fontWeight: FontWeight.bold,
                        color: PosTheme.kiotBlue,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (stockText.isNotEmpty && !stockOnLeft) ...[
                      SizedBox(height: stockPill ? 4 : 2),
                      if (stockPill) _stockPillLabel() else _stockLabel(alignRight: true),
                    ],
                    if (orderReservedText != null) ...[
                      const SizedBox(height: 2),
                      _sellMetaChip(orderReservedText!),
                    ],
                  ],
                ),
              ),
            ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _stockPillLabel() {
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: stockOut ? SboxColors.dangerSoft : SboxColors.successSoft,
        borderRadius: BorderRadius.circular(10),
      ),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          tr(stockText),
          maxLines: 1,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: stockOut ? SboxColors.dangerText : SboxColors.successText,
          ),
        ),
      ),
    );
    if (onStockTap == null) return Align(alignment: Alignment.centerRight, child: pill);
    return Align(
      alignment: Alignment.centerRight,
      child: InkWell(
        onTap: onStockTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: pill),
      ),
    );
  }

  Widget _stockLabel({bool alignRight = false}) {
    return Text(
      tr(stockText),
      textAlign: alignRight ? TextAlign.right : TextAlign.left,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        fontWeight: kiotSellStyle ? FontWeight.w600 : FontWeight.w500,
        color: stockText.contains('Hết')
            ? const Color(0xFFB42318)
            : PosTheme.textSecondary,
      ),
    );
  }

  Widget _inlineUnitBadge({
    required String label,
    VoidCallback? onTap,
    required bool selected,
  }) {
    final child = Container(
      padding: const EdgeInsets.fromLTRB(6, 1, 2, 1),
      decoration: BoxDecoration(
        color: selected ? SboxColors.brand100 : SboxColors.brand50,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: PosTheme.kiotBlue.withOpacity(0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            tr(label),
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              height: 1.15,
              color: PosTheme.kiotBlue,
            ),
          ),
          const Icon(
            Icons.keyboard_arrow_down,
            size: 14,
            color: PosTheme.kiotBlue,
          ),
        ],
      ),
    );
    return Semantics(
      button: true,
      label: 'Đơn vị $label',
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: child,
      ),
    );
  }

  Widget _qtyStepper({
    required double qty,
    VoidCallback? onMinus,
    VoidCallback? onPlus,
    VoidCallback? onQtyTap,
  }) {
    // 0,25 kg trước hiện «0.3» (1 số lẻ, dấu chấm).
    final qtyText = qty <= 0 ? '0' : PosQtyRules.format(qty);
    // Bộ +/- nằm trong dòng hàng bấm được (chạm dòng = thêm 1): chạm trượt ra viền / khe giữa các nút
    // trước đây rơi xuống dòng → thêm nhầm 1 món. Nuốt mọi chạm trong khung bộ đếm.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      onLongPress: () {},
      child: Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: PosTheme.kiotBlue.withOpacity(0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _stepBtn(
              icon: Icons.remove,
              enabled: qty > 0 && onMinus != null,
              onTap: qty > 0 ? onMinus : null,
            ),
            InkWell(
              onTap: onQtyTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 36, minHeight: 32),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Center(
                    child: Text(
                      tr(qtyText),
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: PosTheme.kiotBlue,
                        decoration: TextDecoration.underline,
                        decorationColor: Color(0x662563EB),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            _stepBtn(
              icon: Icons.add,
              enabled: onPlus != null,
              onTap: onPlus,
            ),
          ],
        ),
      ),
      ),
    );
  }

  Widget _stepBtn({
    required IconData icon,
    required bool enabled,
    VoidCallback? onTap,
  }) {
    return InkWell(
      // Nút mờ vẫn giữ chạm (không rơi xuống dòng hàng = thêm món).
      onTap: enabled ? onTap : () {},
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: 36,
        height: 32,
        child: Icon(
          icon,
          size: 18,
          color: enabled ? PosTheme.kiotBlue : PosTheme.textSecondary.withOpacity(0.35),
        ),
      ),
    );
  }

  Widget _sellMetaChip(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: SboxColors.slate100,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        tr(text),
        style: const TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w500,
          color: PosTheme.textSecondary,
        ),
      ),
    );
  }
}

/// FAB tròn kiểu KiotViet.
class PosMobileFab extends StatelessWidget {
  const PosMobileFab({
    super.key,
    required this.onPressed,
    this.tooltip = 'Tạo mới',
  });

  final VoidCallback onPressed;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    // Cuộn đọc danh sách thì thu nhỏ, đỡ che giá và tồn ở góc phải.
    return ScrollAwareFab(
      builder: (context, compact) => FloatingActionButton(
        mini: compact,
        onPressed: onPressed,
        tooltip: tr(tooltip),
        backgroundColor: SboxColors.isBoss ? SboxColors.action : PosTheme.kiotBlue,
        foregroundColor: SboxColors.isBoss ? SboxColors.onAction : Colors.white,
        elevation: 4,
        child: Icon(Icons.add, size: compact ? 22 : 28),
      ),
    );
  }
}
