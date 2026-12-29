import 'package:flutter/material.dart';

import '../../utils/pos_resource_words.dart';
import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
/// Header cột giỏ hàng Kiot — tách khỏi PosSellScreen để tránh rebuild cả màn.
class PosSellKiotCartHeader extends StatelessWidget {
  const PosSellKiotCartHeader({
    super.key,
    required this.catalogColumnLabel,
    this.height = 36,
    this.sidePadding = 12,
    this.wDel = 48,
    this.wQty = 148,
    this.wUnit = 72,
    this.wPrice = 88,
    this.wTotal = 96,
  });

  final String catalogColumnLabel;
  final double height;
  final double sidePadding;
  final double wDel;
  final double wQty;
  final double wUnit;
  final double wPrice;
  final double wTotal;

  @override
  Widget build(BuildContext context) {
    const hdr = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w700,
      color: PosTheme.textSecondary,
      height: 1.2,
    );
    return Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: sidePadding),
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(bottom: BorderSide(color: PosTheme.border)),
      ),
      child: Row(
        children: [
          SizedBox(width: wDel),
          Expanded(child: Text(tr(catalogColumnLabel), style: hdr)),
          SizedBox(
            width: wQty,
            child: Text(tr('SL'), style: hdr, textAlign: TextAlign.center),
          ),
          SizedBox(
            width: wUnit,
            child: Text(tr('ĐVT'), style: hdr, textAlign: TextAlign.center),
          ),
          SizedBox(
            width: wPrice,
            child: Text(tr('Đơn giá'), style: hdr, textAlign: TextAlign.right),
          ),
          SizedBox(
            width: wTotal,
            child: Text(tr('Thành tiền'), style: hdr, textAlign: TextAlign.right),
          ),
        ],
      ),
    );
  }
}

class PosSellDraftSyncBar extends StatelessWidget {
  const PosSellDraftSyncBar({super.key, this.draftOrderNo});

  final String? draftOrderNo;

  @override
  Widget build(BuildContext context) {
    final no = draftOrderNo;
    // Giỏ trống chưa có đơn nháp → không có gì để đồng bộ (trước đây hiện «Đồng bộ server · — · …»).
    if (no == null || no.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 32,
      child: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        color: SboxColors.brand50,
        child: Text(
          // «Đồng bộ server · TMP01» là chữ kỹ thuật — thu ngân chỉ cần biết đơn đã tự lưu.
          tr('Đơn $no · tự lưu khi sửa hàng'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, height: 1.25, color: SboxColors.brand700),
        ),
      ),
    );
  }
}

class PosSellMissingTimedServiceBanner extends StatelessWidget {
  const PosSellMissingTimedServiceBanner({super.key, this.noun = 'bàn'});

  /// «bàn» / «phòng» / «ghế»: chữ gọi ô của đơn đang mở.
  final String noun;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SboxColors.warningSoft,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            const Icon(Icons.timer_off_outlined,
                size: 18, color: Color(0xFFC2410C)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                posResourceText('Chưa có dịch vụ tính giờ trên đơn — thêm SP theo giờ hoặc cấu hình SP mặc định khi mở bàn.', noun),
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFF9A3412),
                  height: 1.25,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
