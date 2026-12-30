import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../screens/pos/pos_offline_sales_screen.dart';
import '../../services/pos_network_monitor.dart';
import '../../services/pos_offline_service.dart';
import '../../utils/pos_resource_words.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import '../../theme/sbox_tokens.dart';

/// Hóa đơn đã thu tiền lúc mất mạng mà máy chủ chưa nhận: nói rõ vì sao không mở, kẻo khách bị thu hai lần.
Future<void> showPosPaidOffline(BuildContext context, OfflineSaleRecord sale) async {
  final table = sale.tableLabel == null ? '' : '${sale.tableLabel}: ';
  final money = NumberFormat('#,##0', 'vi_VN').format(sale.total);
  final at = DateFormat('HH:mm dd/MM').format(sale.createdAt.toLocal());
  final nav = Navigator.of(context);
  final see = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(tr('Hóa đơn này đã thu tiền')),
      content: Text([
        '$table${tr('Đã thu $money đ lúc $at khi mất mạng (${sale.offlineNo}). KHÔNG thu lại.')}',
        sale.error == null ? tr('Đơn đang chờ gửi lên máy chủ.') : tr('Đơn chưa lên được máy chủ: ${sale.error}'),
      ].join('\n')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Đóng'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Xem đơn offline'))),
      ],
    ),
  );
  if (see == true && nav.mounted) {
    unawaited(nav.push(MaterialPageRoute(builder: (_) => const PosOfflineSalesScreen())));
  }
}

/// Thanh trạng thái mạng trên màn bán hàng: mất kết nối máy chủ / đang gửi đơn offline / đơn offline lỗi.
class PosOfflineBanner extends StatelessWidget {
  const PosOfflineBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final mon = PosNetworkMonitor.instance;
    final off = PosOfflineService.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([
        mon.reachable,
        off.pendingSales,
        off.errorSales,
        off.heldSales,
        off.pendingCarts,
        off.blockedCarts,
        off.refusedCarts,
        off.enabledNotifier,
      ]),
      builder: (context, _) {
        final online = mon.reachable.value;
        final pending = off.pendingSales.value;
        final errors = off.errorSales.value;
        final held = off.heldSales.value;
        final carts = off.cartsOnTheWay;
        final blocked = off.blockedCarts.value;
        final refused = off.refusedCartList;
        String? text;
        Color? bg;
        IconData icon = Icons.cloud_off;
        if (!online) {
          final since = mon.offlineSince;
          final mode = off.enabled
              ? (off.offlineSaleBlockedReason() == null
                  ? 'Bán offline: BẬT (tiền mặt, còn ${off.remainingSerials} số HĐ)'
                  : 'Bán offline: không dùng được')
              : 'Chưa bật bán offline — chỉ giữ giỏ hàng';
          text = 'Mất kết nối máy chủ${since == null ? '' : ' từ ${DateFormat('HH:mm').format(since)}'}'
              '${mon.simulateOffline ? ' (giả lập)' : ''} · giỏ hàng giữ trên máy · $mode'
              '${pending > 0 ? ' · $pending đơn offline chờ gửi' : ''}';
          bg = const Color(0xFFC62828);
        } else if (errors > 0) {
          text = '$errors đơn offline lỗi đồng bộ — bấm để xem, xử lý rồi gửi lại';
          bg = const Color(0xFFE65100);
          icon = Icons.error_outline;
        } else if (held > 0) {
          // Có mạng nhưng tài khoản này không được gửi (đơn của chi nhánh khác…) — trước đây ghi «đang gửi…» mãi.
          text = '$held đơn offline chưa gửi được với tài khoản này — bấm để xem lý do';
          bg = const Color(0xFFE65100);
          icon = Icons.lock_clock_outlined;
        } else if (refused.isNotEmpty) {
          // Máy chủ từ chối (hết hàng…): hóa đơn đang thiếu món, không nói ra thì quên thu tiền.
          final c = refused.first;
          text = '${c.items.isEmpty ? tr('${c.place} chưa lưu được giỏ') : tr('${c.place} có món chưa vào hóa đơn')}: ${tr(c.why)}'
              '${refused.length > 1 ? ' ${tr('(+${refused.length - 1} giỏ khác)')}' : ''}';
          bg = const Color(0xFFE65100);
          icon = Icons.error_outline;
        } else if (carts > 0 && blocked.isNotEmpty && pending == 0) {
          // Giỏ sửa lúc mất mạng không lưu được vì bàn đang mở trên máy khác — trước đây ghi «đang gửi…» mãi.
          final first = blocked.values.first;
          text = posStoreText(
              'Giỏ chưa lưu: $first'
              '${blocked.length > 1 ? ' (+${blocked.length - 1} giỏ khác)' : ''}'
              ' — tự gửi khi máy đó thoát bàn',
              place: first.split(' đang mở trên ').first,
              keep: [first]);
          bg = const Color(0xFFE65100);
          icon = Icons.lock_clock_outlined;
        } else if (pending > 0 || carts > 0) {
          text = pending > 0 && carts > 0
              ? 'Có mạng lại — đang gửi $pending đơn offline, $carts giỏ hàng chưa lưu lên máy chủ…'
              : pending > 0
                  ? 'Có mạng lại — đang gửi $pending đơn offline lên máy chủ…'
                  : 'Có mạng lại — đang gửi $carts giỏ hàng chưa lưu lên máy chủ…';
          bg = (SboxColors.posApp ? SboxColors.brand600 : SboxColors.isBoss ? SboxColors.brand500 : Color(0xFF1565C0));
          icon = Icons.cloud_upload_outlined;
        }
        if (text == null) return const SizedBox.shrink();
        return Material(
          color: bg,
          child: InkWell(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const PosOfflineSalesScreen()),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  Icon(icon, color: Colors.white, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      tr(text),
                      style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
                      // Điện thoại hẹp: hai dòng cắt mất số đơn đang chờ gửi ở cuối câu.
                      maxLines: pending > 0 || refused.isNotEmpty ? 3 : 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const Icon(Icons.chevron_right, color: Colors.white, size: 18),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
