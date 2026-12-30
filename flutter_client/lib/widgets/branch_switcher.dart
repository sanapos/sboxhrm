import 'package:flutter/material.dart';
import 'pos/pos_web_ime.dart' show posWebHasTouchPoints;
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../services/branch_session.dart';
import 'notification_overlay.dart';
import '../theme/sbox_tokens.dart';

/// Đổi chi nhánh, báo lý do khi chưa đổi được (vd còn đơn chưa lưu). true = đã ở chi nhánh [id].
Future<bool> switchBranch(BuildContext context, String id) async {
  final reason = await BranchSession.instance.select(id);
  if (reason == null) return true;
  NotificationOverlayManager().showWarning(title: tr('Chưa đổi chi nhánh'), message: tr(reason));
  return false;
}

/// Chip chọn chi nhánh đang thao tác (bán hàng, kho, thu chi gắn theo chi nhánh này).
/// Tự ẩn khi cửa hàng chưa dùng chi nhánh hoặc người dùng chỉ có 1 chi nhánh.
class BranchSwitcher extends StatelessWidget {
  const BranchSwitcher({super.key, this.compact = false, this.onDark = false, this.forSelling = false});

  /// Màn bán hàng: đơn phải thuộc một chi nhánh cụ thể → không có «Tất cả chi nhánh».
  final bool forSelling;

  /// Chỉ hiện icon + tên ngắn (thanh trên điện thoại).
  final bool compact;

  /// Nền tối (app bar màu) → chữ trắng.
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: BranchSession.instance,
      builder: (context, _) {
        final s = BranchSession.instance;
        if (!s.showSwitcher) return const SizedBox.shrink();
        final fg = onDark ? Colors.white : SboxColors.brand700;
        // Thanh tiêu đề điện thoại: tên chi nhánh xuống 2 dòng thay vì cắt «Tất cả ch…».
        final two = compact && MediaQuery.sizeOf(context).width < 600;
        return PopupMenuButton<String>(
          tooltip: tr('Chi nhánh đang làm việc'),
          position: PopupMenuPosition.under,
          onSelected: (id) async {
            if (!await switchBranch(context, id) || !context.mounted) return;
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
              duration: const Duration(seconds: 2),
              content: Text(tr('Đang xem: ${s.nameOf(id)}')),
            ));
          },
          itemBuilder: (_) => [
            PopupMenuItem<String>(
              enabled: false,
              height: 32,
              child: Text(tr('Chọn chi nhánh làm việc'),
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: SboxColors.slate500)),
            ),
            if (!forSelling) PopupMenuItem<String>(
              value: BranchSession.allId,
              child: Row(children: [
                Icon(
                  s.isAll ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                  size: 18,
                  color: s.isAll ? SboxColors.brand600 : SboxColors.slate400,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(tr('Tất cả chi nhánh'),
                      style: TextStyle(
                          fontWeight: s.isAll ? FontWeight.w700 : FontWeight.w500, color: SboxColors.slate900)),
                ),
              ]),
            ),
            if (!forSelling) const PopupMenuDivider(height: 8),
            for (final b in s.branches)
              PopupMenuItem<String>(
                value: b.id,
                child: Row(children: [
                  Icon(
                    b.id == s.currentId ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                    size: 18,
                    color: b.id == s.currentId ? SboxColors.brand600 : SboxColors.slate400,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(trLabel(b.name),
                        style: TextStyle(
                            fontWeight: b.id == s.currentId ? FontWeight.w700 : FontWeight.w500,
                            color: b.isActive ? SboxColors.slate900 : SboxColors.slate400)),
                  ),
                  if (b.isHeadquarter)
                    Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: SboxColors.brand50,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(tr('Trụ sở'),
                          style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: SboxColors.brand700)),
                    ),
                ]),
              ),
          ],
          child: Container(
            height: posWebHasTouchPoints() ? 44 : (two ? 36 : (compact ? 32 : 36)),
            padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
            decoration: BoxDecoration(
              color: onDark ? Colors.white.withValues(alpha: 0.14) : SboxColors.brand50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: onDark ? Colors.white.withValues(alpha: 0.3) : SboxColors.brand200),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(s.isAll ? Icons.account_tree_rounded : Icons.storefront_rounded, size: 17, color: fg),
              const SizedBox(width: 6),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: compact ? 90 : 180),
                child: Text(
                  tr(s.currentLabel),
                  maxLines: two ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: two ? 11 : 13, height: two ? 1.15 : null, fontWeight: FontWeight.w700, color: fg),
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.expand_more_rounded, size: 18, color: fg),
            ]),
          ),
        );
      },
    );
  }
}

/// Dòng mảnh "Đang xem: Chi nhánh X · Đổi" (điện thoại) — mọi màn hình lọc theo chi nhánh này.
/// Bấm "Đổi" mở danh sách chi nhánh (kèm "Tất cả chi nhánh").
class BranchViewStrip extends StatelessWidget {
  const BranchViewStrip({super.key});

  /// [forSelling]: bắt chọn một chi nhánh cụ thể — không có «Tất cả», không đóng bằng cách chạm ra ngoài (trước đây
  /// đóng hộp là bán thẳng vào trụ sở mà không ai biết). [onLeave]: nút rời màn bán khi chưa muốn chọn.
  static Future<void> pick(BuildContext context, {bool forSelling = false, VoidCallback? onLeave}) async {
    final s = BranchSession.instance;
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: onLeave == null,
      isDismissible: onLeave == null,
      enableDrag: onLeave == null,
      isScrollControlled: true,
      builder: (ctx) {
        Widget tile(String id, String name, {bool hq = false}) {
          final sel = id == s.currentId;
          return ListTile(
            leading: Icon(sel ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                color: sel ? SboxColors.brand600 : SboxColors.slate400),
            title: Text(trLabel(name), style: TextStyle(fontWeight: sel ? FontWeight.w700 : FontWeight.w500)),
            trailing: hq
                ? Text(tr('Trụ sở'),
                    style: const TextStyle(fontSize: 11, color: SboxColors.brand700, fontWeight: FontWeight.w700))
                : null,
            onTap: () => Navigator.pop(ctx, id),
          );
        }

        final sheet = SafeArea(
          child: ListView(shrinkWrap: true, children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, onLeave == null ? 0 : 20, 20, 8),
              child: Text(tr(forSelling ? 'Bán hàng tại chi nhánh nào?' : 'Chọn chi nhánh làm việc'),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            if (!forSelling) tile(BranchSession.allId, 'Tất cả chi nhánh'),
            if (!forSelling) const Divider(height: 1),
            for (final b in s.branches)
              if (!forSelling || b.isActive) tile(b.id, b.name, hq: b.isHeadquarter),
            if (onLeave != null) ...[
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.home_outlined, color: SboxColors.slate500),
                title: Text(tr('Trở về trang chủ')),
                onTap: () {
                  Navigator.pop(ctx);
                  onLeave();
                },
              ),
            ],
          ]),
        );
        return onLeave == null ? sheet : PopScope(canPop: false, child: sheet);
      },
    );
    if (id != null && context.mounted) await switchBranch(context, id);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: BranchSession.instance,
      builder: (context, _) {
        final s = BranchSession.instance;
        if (!s.showSwitcher) return const SizedBox.shrink();
        return Material(
          color: SboxColors.brand50,
          child: InkWell(
            onTap: () => pick(context),
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: SboxColors.brand200))),
              child: Row(children: [
                Icon(s.isAll ? Icons.account_tree_rounded : Icons.storefront_rounded,
                    size: 15, color: SboxColors.brand700),
                const SizedBox(width: 6),
                Text(tr('Đang xem:'), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(tr(s.currentLabel),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: SboxColors.brand700)),
                ),
                Text(tr('Đổi'),
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: SboxColors.brand600)),
                const Icon(Icons.expand_more_rounded, size: 16, color: SboxColors.brand600),
              ]),
            ),
          ),
        );
      },
    );
  }
}
