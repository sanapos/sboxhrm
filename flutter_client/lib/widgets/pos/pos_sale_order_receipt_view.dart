import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:intl/intl.dart';



import '../../models/pos_sale_order.dart';
import '../../utils/pos_payment_label.dart';
import '../../utils/pos_resource_words.dart';
import '../../utils/pos_sell_store_settings.dart';

import 'pos_product_image.dart';

import 'pos_sale_order_helpers.dart';

import 'pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';



import '../../theme/sbox_tokens.dart';
/// Hiển thị tờ hóa đơn read-only — đủ trường như bản in cho khách.

class PosSaleOrderReceiptView extends StatelessWidget {

  const PosSaleOrderReceiptView({

    super.key,

    required this.order,

    this.showMeta = true,

  });



  final PosSaleOrder order;

  final bool showMeta;



  static const _blue = SboxColors.brand600;

  static const _sidePadding = 12.0;

  static const _hdrH = 30.0;

  static const _rowH = 50.0;

  static const _wStt = 26.0;

  static const _wImg = 36.0;

  static const _gapImg = 8.0;

  static const _wQty = 52.0;

  static const _wUnit = 56.0;

  static const _wPrice = 80.0;

  static const _wTotal = 88.0;

  /// Khuyến mãi tự áp lưu trong promotionsJson: các CT (tên, số tiền) + phần giảm
  /// trên tổng đơn (`bill`, đã gộp sẵn vào [PosSaleOrder.discount]).
  static ({List<(String, double)> applied, double bill}) _appliedPromos(String? json) {
    const empty = (applied: <(String, double)>[], bill: 0.0);
    if (json == null || json.trim().isEmpty) return empty;
    try {
      final m = jsonDecode(json);
      if (m is! Map) return empty;
      final applied = m['applied'];
      return (
        applied: [
          if (applied is List)
            for (final a in applied)
              if (a is Map && ((a['amount'] as num?) ?? 0) > 0)
                ((a['name'] ?? 'Khuyến mãi').toString(), (a['amount'] as num).toDouble()),
        ],
        bill: (m['bill'] as num?)?.toDouble() ?? 0,
      );
    } catch (_) {
      return empty;
    }
  }



  @override

  Widget build(BuildContext context) {

    final money = NumberFormat('#,##0', 'vi_VN');

    final promos = _appliedPromos(order.promotionsJson);

    // «Giảm giá» chỉ còn phần giảm tay — phần KM trên tổng đơn đã hiện ở dòng «Khuyến mãi».
    final manualDiscount = promos.applied.isEmpty
        ? order.discount
        : (order.discount - promos.bill).clamp(0.0, order.discount).toDouble();

    final qtyFmt = NumberFormat('#,##0.###', 'vi_VN');

    // Tạm tính là tiền hàng trước CK từng món — thiếu dòng này thì Tạm tính − Giảm giá ≠ Tổng cộng.
    // Khuyến mãi theo món cũng nằm trong discountAmount của dòng và đã có dòng «Khuyến mãi» riêng:
    // chỉ để lại phần giảm tay, không thì cùng một khoản hiện 2 lần, đọc như bị trừ đôi.
    final linePromoTotal = (promos.applied.fold<double>(0, (s, p) => s + p.$2) - promos.bill)
        .clamp(0.0, double.infinity)
        .toDouble();
    final lineDiscountTotal =
        (order.lines.fold<double>(0, (s, l) => s + (l.discountAmount > 0 ? l.discountAmount : 0)) - linePromoTotal)
            .clamp(0.0, double.infinity)
            .toDouble();

    final returned = order.returnedAmount > 0 ? order.returnedAmount : 0.0;

    final balance =

        order.balanceDue != 0 ? order.balanceDue : order.total - order.paidAmount;



    // Màn hẹp (điện thoại): bảng 7 cột chiếm hết chỗ cột «Mặt hàng» → dòng hàng 2 tầng.
    return LayoutBuilder(builder: (context, c) {
    final compact = c.maxWidth < 480;
    return Material(

      color: Colors.white,

      child: Column(

        crossAxisAlignment: CrossAxisAlignment.stretch,

        children: [

          if (showMeta) _buildInvoiceHeader(money),

          if (order.lines.isEmpty)

            Padding(

              padding: EdgeInsets.all(24),

              child: Center(

                child: Text(tr('Đơn không có dòng hàng'),

                  style: TextStyle(color: PosTheme.textSecondary),

                ),

              ),

            )

          else ...[

            if (compact) _cartHeaderCompact() else _cartHeader(),

            ...List.generate(order.lines.length, (i) {

              // Thứ tự như hóa đơn in (STT 1, 2, 3…) — trước đây đảo ngược, STT chạy 4, 3, 2, 1.
              final line = order.lines[i];

              final index = i + 1;

              return Column(

                children: [

                  if (i > 0)

                    const Divider(height: 1, indent: 12, endIndent: 12, color: PosTheme.border),

                  compact
                      ? _cartRowCompact(line, index, money, qtyFmt)
                      : _cartRow(line, index, money, qtyFmt),

                ],

              );

            }),

          ],

          Container(

            padding: const EdgeInsets.fromLTRB(_sidePadding, 8, _sidePadding, 10),

            decoration: const BoxDecoration(

              border: Border(top: BorderSide(color: PosTheme.border)),

              color: (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),

            ),

            child: Column(

              crossAxisAlignment: CrossAxisAlignment.stretch,

              children: [

                if (order.note != null && order.note!.trim().isNotEmpty) ...[

                  Row(

                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [

                      const Icon(Icons.edit_outlined, size: 14, color: PosTheme.textSecondary),

                      const SizedBox(width: 6),

                      Expanded(

                        child: Text(

                          trLabel(order.note!.trim()),

                          style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),

                        ),

                      ),

                    ],

                  ),

                  const SizedBox(height: 8),

                ],

                // Máy chủ trừ tiền hàng trả vào Tạm tính / Tổng cộng của đơn — hiện số gốc rồi trừ «Đã trả hàng»
                // để khớp «Lịch sử thanh toán» (trước đây 110.000 − 30.000 = 80.000 đã trừ sẵn, đọc như trừ 2 lần).
                _sumRow('Tạm tính', money.format(order.grossSubTotal)),

                if (lineDiscountTotal > 0.5)
                  _sumRow('Chiết khấu SP', '-${money.format(lineDiscountTotal)}', negative: true),

                // Khuyến mãi tự áp (lưu trong promotionsJson) — trước đây không hiện,
                // Tạm tính − Voucher ≠ Tổng cộng làm thu ngân tưởng sai tiền.
                for (final p in promos.applied)
                  _sumRow('Khuyến mãi: ${p.$1}', '-${money.format(p.$2)}', negative: true),

                if (manualDiscount > 0.5)

                  _sumRow('Giảm giá', '-${money.format(manualDiscount)}', negative: true),

                if (order.voucherDiscount > 0)

                  _sumRow(

                    'Voucher${order.voucherCode != null ? ' (${order.voucherCode})' : ''}',

                    '-${money.format(order.voucherDiscount)}',

                    negative: true,

                  ),

                if (order.pointsDiscount > 0)

                  _sumRow(

                    'Đổi điểm${order.pointsRedeemed > 0 ? ' (${order.pointsRedeemed.toStringAsFixed(0)} điểm)' : ''}',

                    '-${money.format(order.pointsDiscount)}',

                    negative: true,

                  ),

                _sumRow('Tổng cộng', money.format(order.total + returned), bold: true, accent: returned <= 0),

                // VAT / phụ thu / phí giao nằm ngoài «Tổng cộng» (tiền hàng) — trước đây không hiện nên đơn có phụ thu
                // đọc thành «Tổng cộng 80.000 · Đã thanh toán 88.000» mà không biết 8.000 ở đâu ra.
                if (order.vatAmount > 0.5) _sumRow('VAT', money.format(order.vatAmount)),
                if (order.surchargeAmount > 0.5) _sumRow(trLabel(PosSellStoreSettings.billSurchargeName), money.format(order.surchargeAmount), labelShown: true),
                if (order.deliveryFee > 0.5) _sumRow('Phí giao hàng', money.format(order.deliveryFee)),
                if (order.vatAmount > 0.5 || order.surchargeAmount > 0.5 || order.deliveryFee > 0.5)
                  _sumRow(
                    'Phải trả',
                    money.format(order.total + returned + order.vatAmount + order.surchargeAmount + order.deliveryFee),
                    bold: true,
                    accent: returned <= 0,
                  ),

                if (returned > 0) ...[
                  _sumRow('Đã trả hàng', '-${money.format(returned)}', negative: true),
                  _sumRow('Còn lại sau trả hàng', money.format(order.payableTotal), bold: true, accent: true),
                ],

                _sumRow(
                    returned > 0
                        ? 'Đã thanh toán (sau hoàn tiền trả hàng)'
                        : 'Đã thanh toán (${order.paidAmount > 0.5 ? posPaymentMethodVi(order.paymentMethod) : 'chưa trả'})',
                    money.format(order.paidAmount)),

                if (balance > 0) _sumRow('Còn nợ (ghi công nợ)', money.format(balance), bold: true),

                for (final g in order.sessionGrants)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(tr('Đã cấp: $g'),
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: SboxColors.brand700),
                    ),
                  ),
                if (order.pointsEarned > 0)

                  Padding(

                    padding: const EdgeInsets.only(top: 4),

                    child: Text(tr('Tích điểm: +${order.pointsEarned.toStringAsFixed(0)} điểm'),

                      style: const TextStyle(fontSize: 12, color: SboxColors.success),

                    ),

                  ),

              ],

            ),

          ),

        ],

      ),

    );
    });
  }



  Widget _buildInvoiceHeader(NumberFormat money) {

    final dt = order.saleDate ?? order.createdAt;

    final dateStr = dt != null

        ? DateFormat('dd/MM/yyyy HH:mm', 'vi_VN').format(dt.toLocal())

        : '—';

    final customerLabel = _customerLabel();



    return Container(

      padding: const EdgeInsets.fromLTRB(_sidePadding, 10, _sidePadding, 8),

      decoration: BoxDecoration(
        border: const Border(bottom: BorderSide(color: PosTheme.border)),
        color: order.status == 'Cancelled'
            ? Colors.red.shade50.withValues(alpha: 0.55)
            : (SboxColors.posApp ? SboxColors.page : Color(0xFFFAFBFC)),
      ),

      child: Column(

        crossAxisAlignment: CrossAxisAlignment.stretch,

        children: [

          Row(

            children: [

              Expanded(

                child: Text(
                  tr(order.orderNo),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: posSaleOrderAccentColor(order.status),
                    decoration: order.status == 'Cancelled'
                        ? TextDecoration.lineThrough
                        : null,
                    decorationColor: Colors.red.shade400,
                  ),
                ),

              ),

              posSaleOrderStatusChip(order.status, returnStatus: order.returnStatus),

            ],

          ),

          const SizedBox(height: 4),

          Text(tr('${money.format(order.payableTotal)} đ'),
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: order.status == 'Cancelled' ? Colors.red.shade800 : null,
              decoration: order.status == 'Cancelled'
                  ? TextDecoration.lineThrough
                  : null,
              decorationColor: Colors.red.shade400,
            ),
          ),

          const SizedBox(height: 8),

          _infoLine('Ngày bán', dateStr),

          if (order.createdBy != null && order.createdBy!.trim().isNotEmpty)

            _infoLine('Người tạo', (order.createdByName ?? order.createdBy)!.trim()),

          if (order.soldBy != null && order.soldBy!.trim().isNotEmpty)

            _infoLine('Người bán', (order.soldByName ?? order.soldBy)!.trim()),

          _infoLine('Khách hàng', customerLabel),

          // Đơn F&B (kể cả đơn tách bill) — ghi rõ bàn nào; trước đây chi tiết không có dòng bàn.
          if (_tableLabel(order) case final table?)

            _infoLine(tr(posPlaceLabel(table)), table),

          if (order.customerPhone != null && order.customerPhone!.trim().isNotEmpty)

            _infoLine('SĐT khách', order.customerPhone!.trim()),

          if (order.salesChannel != null && order.salesChannel!.trim().isNotEmpty)

            _infoLine('Kênh bán', order.salesChannel!.trim()),

          if (order.priceListName != null && order.priceListName!.trim().isNotEmpty)

            _infoLine('Bảng giá', order.priceListName!.trim()),

          _infoLine('Thanh toán', order.paymentLabel),

          if (order.isDelivery) ...[

            const Divider(height: 16),

            Text(tr('Giao hàng'),

              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: PosTheme.textSecondary),

            ),

            const SizedBox(height: 4),

            if (order.deliveryAddress != null && order.deliveryAddress!.trim().isNotEmpty)

              _infoLine('Địa chỉ', order.deliveryAddress!.trim()),

            if (order.deliveryPhone != null && order.deliveryPhone!.trim().isNotEmpty)

              _infoLine('SĐT nhận', order.deliveryPhone!.trim()),

            if (order.deliveryPartner != null && order.deliveryPartner!.trim().isNotEmpty)

              _infoLine('Đối tác GH', order.deliveryPartner!.trim()),

            if (order.deliveryStatus != null && order.deliveryStatus!.trim().isNotEmpty)

              _infoLine('Trạng thái GH', order.deliveryStatus!.trim()),

          ],

        ],

      ),

    );

  }



  String _customerLabel() {

    final name = order.customerName?.trim();

    if (name != null && name.isNotEmpty) {

      if (order.customerCode != null && order.customerCode!.trim().isNotEmpty) {

        return '${order.customerCode!.trim()} — $name';

      }

      return name;

    }

    return 'Khách lẻ';

  }



  // Text.rich (không phải RichText): kế thừa font của theme, RichText thì không.

  Widget _infoLine(String label, String value) => Padding(

        padding: const EdgeInsets.only(bottom: 3),

        child: Text.rich(

          TextSpan(

            style: const TextStyle(fontSize: 12, color: SboxColors.text, height: 1.35),

            children: [

              TextSpan(

                text: tr('$label: '),

                style: const TextStyle(color: PosTheme.textSecondary),

              ),

              TextSpan(text: tr(value)),

            ],

          ),

        ),

      );



  Widget _cartHeader() {

    const hdr = TextStyle(

      fontSize: 11,

      fontWeight: FontWeight.w600,

      color: PosTheme.textSecondary,

    );

    return Container(

      height: _hdrH,

      padding: const EdgeInsets.symmetric(horizontal: _sidePadding),

      decoration: const BoxDecoration(

        color: SboxColors.slate50,

        border: Border(bottom: BorderSide(color: PosTheme.border)),

      ),

      child: Row(

        children: [

          SizedBox(width: _wStt, child: Text(tr('STT'), style: hdr)),

          SizedBox(width: _wImg + _gapImg),

          Expanded(child: Text(tr('Mặt hàng'), style: hdr)),

          SizedBox(width: _wQty, child: Text(tr('SL'), style: hdr, textAlign: TextAlign.center)),

          SizedBox(width: _wUnit, child: Text(tr('ĐVT'), style: hdr, textAlign: TextAlign.center)),

          SizedBox(width: _wPrice, child: Text(tr('Đơn giá'), style: hdr, textAlign: TextAlign.right)),

          SizedBox(width: _wTotal, child: Text(tr('Thành tiền'), style: hdr, textAlign: TextAlign.right)),

        ],

      ),

    );

  }



  /// «Khu · Bàn» của đơn gắn bàn; null nếu không có bàn.
  static String? _tableLabel(PosSaleOrder order) {
    final table = (order.serviceResourceName ?? '').trim();
    if (table.isEmpty) return null;
    final area = (order.serviceAreaName ?? '').trim();
    return area.isEmpty ? table : '$area · $table';
  }

  /// ĐVT hiển thị: tên món đã gồm size («Trà sữa — Size L») thì không lặp lại «Size L» ở cột ĐVT.
  static String _displayUnit(PosSaleOrderLine line, {String empty = ''}) {
    final unit = (line.unitName ?? '').trim();
    if (unit.isEmpty) return empty;
    final name = line.productName.trim().toLowerCase();
    final u = unit.toLowerCase();
    if (name.endsWith('— $u') || name.endsWith('- $u') || name.endsWith('($u)')) return empty;
    return unit;
  }

  Widget _cartHeaderCompact() {
    const hdr = TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: PosTheme.textSecondary);
    return Container(
      height: _hdrH,
      padding: const EdgeInsets.symmetric(horizontal: _sidePadding),
      decoration: const BoxDecoration(
        color: SboxColors.slate50,
        border: Border(bottom: BorderSide(color: PosTheme.border)),
      ),
      child: Row(children: [
        Expanded(child: Text(tr('Mặt hàng'), style: hdr)),
        Text(tr('Thành tiền'), style: hdr),
      ]),
    );
  }

  Widget _cartRowCompact(PosSaleOrderLine line, int index, NumberFormat money, NumberFormat qtyFmt) {
    final unit = _displayUnit(line);
    return Padding(
      padding: const EdgeInsets.fromLTRB(_sidePadding, 8, _sidePadding, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Text(tr('$index.'), style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary)),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  trLabel(line.productName),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  tr(line.timedQtyLabel != null
                      ? '${trDuration(line.timedQtyLabel!)} × ${money.format(line.unitPrice)}/giờ'
                      : '${qtyFmt.format(line.qty)}${unit.isEmpty ? '' : ' $unit'} × ${money.format(line.unitPrice)}'),
                  style: const TextStyle(fontSize: 12, color: PosTheme.textSecondary),
                ),
                if (line.isTimedLine)
                  Text(tr(line.timedNote(money.format)),
                      style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary)),
                if (line.lineNote != null && line.lineNote!.trim().isNotEmpty)
                  Text('↳ ${line.lineNote!.trim()}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: _blue)),
                if (line.discountAmount > 0)
                  Text(tr('CK: -${money.format(line.discountAmount)}'),
                      style: TextStyle(fontSize: 11, color: Colors.red.shade700)),
                if (line.returnedQty > 0)
                  Text(trAs('Đã trả ${qtyFmt.format(line.returnedQty)}${unit.isEmpty ? '' : ' $unit'}',
                      'Đã trả lại ${qtyFmt.format(line.returnedQty)}${unit.isEmpty ? '' : ' $unit'}'),
                      style: const TextStyle(fontSize: 11, color: SboxColors.warningText)),
                if (line.serialNumbers.isNotEmpty)
                  Text(tr('Seri: ${line.serialNumbers.join(', ')}'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: SboxColors.success)),
                if (line.warrantyLabel.isNotEmpty)
                  Text(line.warrantyLabel,
                      style: const TextStyle(fontSize: 11, color: SboxColors.success)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            tr(money.format(line.lineTotal)),
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _cartRow(

    PosSaleOrderLine line,

    int index,

    NumberFormat money,

    NumberFormat qtyFmt,

  ) {

    return SizedBox(

      height: line.serialNumbers.isNotEmpty ? _rowH + 14 : _rowH,

      child: Padding(

        padding: const EdgeInsets.symmetric(horizontal: _sidePadding),

        child: Row(

          crossAxisAlignment: CrossAxisAlignment.center,

          children: [

            SizedBox(

              width: _wStt,

              child: Text(

                tr('$index'),

                style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),

              ),

            ),

            PosProductImage(

              productId: line.productId,

              imageUrl: null,

              size: _wImg,

              borderRadius: 4,

            ),

            SizedBox(width: _gapImg),

            Expanded(

              child: Column(

                crossAxisAlignment: CrossAxisAlignment.start,

                mainAxisAlignment: MainAxisAlignment.center,

                children: [

                  Text(

                    trLabel(line.productName),

                    maxLines: 1,

                    overflow: TextOverflow.ellipsis,

                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),

                  ),

                  if (line.isTimedLine)

                    Text(

                      tr(line.timedNote(money.format)),

                      maxLines: 1,

                      overflow: TextOverflow.ellipsis,

                      style: const TextStyle(fontSize: 10, color: PosTheme.textSecondary),

                    ),

                  if (line.lineNote != null && line.lineNote!.trim().isNotEmpty)

                    Text(

                      '↳ ${line.lineNote!.trim()}',

                      maxLines: 1,

                      overflow: TextOverflow.ellipsis,

                      style: const TextStyle(fontSize: 10, color: _blue),

                    ),

                  if (line.discountAmount > 0)

                    Text(

                      tr('CK: -${money.format(line.discountAmount)}'),

                      style: TextStyle(fontSize: 10, color: Colors.red.shade700),

                    ),

                  if (line.returnedQty > 0)
                    Text(
                      trAs('Đã trả ${qtyFmt.format(line.returnedQty)}', 'Đã trả lại ${qtyFmt.format(line.returnedQty)}'),
                      style: const TextStyle(fontSize: 10, color: SboxColors.warningText),
                    ),

                  if (line.serialNumbers.isNotEmpty)

                    Text(

                      tr('Seri: ${line.serialNumbers.join(', ')}'),

                      maxLines: 2,

                      overflow: TextOverflow.ellipsis,

                      style: const TextStyle(fontSize: 10, color: SboxColors.success),

                    ),

                ],

              ),

            ),

            SizedBox(

              width: _wQty,

              child: Text(

                trDuration(line.timedQtyLabel ?? qtyFmt.format(line.qty)),

                textAlign: TextAlign.center,

                style: const TextStyle(fontSize: 12),

              ),

            ),

            SizedBox(

              width: _wUnit,

              child: Text(

                tr(_displayUnit(line, empty: '—')),

                textAlign: TextAlign.center,

                maxLines: 1,

                overflow: TextOverflow.ellipsis,

                style: const TextStyle(fontSize: 11, color: PosTheme.textSecondary),

              ),

            ),

            SizedBox(

              width: _wPrice,

              child: Text(

                tr(money.format(line.unitPrice)),

                textAlign: TextAlign.right,

                style: const TextStyle(fontSize: 12),

              ),

            ),

            SizedBox(

              width: _wTotal,

              child: Text(

                tr(money.format(line.lineTotal)),

                textAlign: TextAlign.right,

                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),

              ),

            ),

          ],

        ),

      ),

    );

  }



  /// [labelShown]: nhãn đã dịch sẵn, hoặc là tên cửa hàng đặt.
  Widget _sumRow(

    String label,

    String value, {

    bool bold = false,

    bool accent = false,

    bool negative = false,

    bool labelShown = false,

  }) {

    return Padding(

      padding: const EdgeInsets.symmetric(vertical: 2),

      child: Row(

        children: [

          Expanded(

            child: Text(

              labelShown ? label : tr(label),

              style: TextStyle(

                fontSize: bold ? 13 : 12,

                fontWeight: bold ? FontWeight.w600 : FontWeight.normal,

                color: accent ? SboxColors.slate900 : PosTheme.textSecondary,

              ),

            ),

          ),

          Text(tr('$value đ'),

            style: TextStyle(

              fontSize: bold ? 14 : 12,

              fontWeight: bold ? FontWeight.w700 : FontWeight.w500,

              color: accent

                  ? _blue

                  : negative

                      ? SboxColors.danger

                      : SboxColors.slate900,

            ),

          ),

        ],

      ),

    );

  }

}


