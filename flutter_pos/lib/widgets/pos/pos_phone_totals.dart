import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../theme/sbox_tokens.dart';

/// Tổng tiền các bàn đang mở trên thanh sơ đồ bàn.
/// Điện thoại dọc: số tiền đứng riêng một dòng và tự thu nhỏ — trước đây «Tổng 28.484.000 đ» bị cắt «Tổng 28.48…».
class PosFloorTotalsText extends StatelessWidget {
  const PosFloorTotalsText({
    super.key,
    required this.amount,
    required this.openLabel,
    required this.color,
    required this.compact,
  });

  /// Số đã nhóm nghìn, chưa có «đ».
  final String amount;

  /// «8 bàn».
  final String openLabel;
  final Color color;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final body = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: compact ? CrossAxisAlignment.start : CrossAxisAlignment.end,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: compact ? Alignment.centerLeft : Alignment.centerRight,
          child: Text(
            compact ? '$amount đ' : tr('Tổng $amount đ'),
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w800,
              fontSize: compact ? 19 : 14,
              height: 1.15,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: compact ? Alignment.centerLeft : Alignment.centerRight,
          child: Text(
            compact ? '${tr('Tổng')} · ${tr(openLabel)}' : tr(openLabel),
            maxLines: 1,
            style: TextStyle(
              color: color.withAlpha(224),
              fontWeight: FontWeight.w600,
              fontSize: compact ? 12 : 11,
            ),
          ),
        ),
      ],
    );
    // Điện thoại: chữ thẳng hàng với «Trong nhà» và ô bàn bên dưới (thanh đầu chỉ chừa 4).
    return compact ? Padding(padding: const EdgeInsets.only(left: 8), child: body) : body;
  }
}

/// Dòng phụ dưới số cần thu: «Tiền trả khách», «Nợ đơn này».
class PosPhoneDueExtra {
  const PosPhoneDueExtra({required this.label, required this.amount, required this.color});
  final String label;
  final String amount;
  final Color color;
}

/// Số khách phải trả ghim ngay trên nút «Hoàn thành» của màn thanh toán điện thoại — luôn thấy, không phải
/// cuộn tìm giữa 7–8 dòng số trong nội dung.
class PosPhoneDueBar extends StatelessWidget {
  const PosPhoneDueBar({
    super.key,
    required this.label,
    required this.amount,
    this.extras = const [],
  });

  final String label;

  /// Số đã nhóm nghìn, chưa có «đ».
  final String amount;
  final List<PosPhoneDueExtra> extras;

  Widget _row(String label, String value, {required TextStyle labelStyle, required TextStyle valueStyle}) {
    return LayoutBuilder(
      builder: (context, cons) => Row(
        children: [
          Expanded(
            child: Text(tr(label), maxLines: 2, overflow: TextOverflow.ellipsis, style: labelStyle),
          ),
          const SizedBox(width: 12),
          // Số tiền sát lề phải, tối đa 62% bề rộng; dài hơn thì thu nhỏ, không bao giờ mất chữ số.
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: cons.maxWidth * 0.62),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text('$value đ', maxLines: 1, softWrap: false, style: valueStyle),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: SboxColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _row(
            label,
            amount,
            labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: SboxColors.text),
            valueStyle: const TextStyle(
              fontSize: 26,
              height: 1.15,
              fontWeight: FontWeight.w800,
              color: SboxColors.action,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          for (final e in extras)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _row(
                e.label,
                e.amount,
                labelStyle: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: e.color),
                valueStyle: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: e.color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
