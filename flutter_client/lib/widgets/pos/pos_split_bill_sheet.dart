import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/pos_sale_order.dart';
import '../../utils/pos_resource_words.dart';
import '../pos/pos_numeric_keypad.dart';
import '../pos/pos_theme.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
class PosSplitBillPick {
  const PosSplitBillPick({required this.lineId, required this.qty});
  final String lineId;
  final double qty;
}

String posSplitBillErrorMessage(String? raw) {
  final msg = (raw ?? '').trim();
  final lower = msg.toLowerCase();
  if (lower.contains('không có quyền') || lower.contains('quyen')) {
    return 'Tài khoản không được tách bill. Cần quyền bán hàng (tạo hoặc sửa đơn).';
  }
  return msg.isEmpty ? 'Tách bill thất bại' : msg;
}

/// Chọn món + SL để tách bill (phần còn lại giữ bàn).
Future<List<PosSplitBillPick>?> showPosSplitBillSheet({
  required BuildContext context,
  required List<PosSaleOrderLine> lines,
  String noun = 'bàn',
}) {
  return showModalBottomSheet<List<PosSplitBillPick>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (ctx) => _SplitBillSheet(lines: lines, noun: noun),
  );
}

class _SplitBillSheet extends StatefulWidget {
  const _SplitBillSheet({required this.lines, required this.noun});
  final List<PosSaleOrderLine> lines;

  /// «bàn» / «phòng» / «ghế»: chữ gọi ô đang tách.
  final String noun;

  @override
  State<_SplitBillSheet> createState() => _SplitBillSheetState();
}

class _SplitBillSheetState extends State<_SplitBillSheet> {
  final _qtyFmt = NumberFormat('#,##0.####', 'vi_VN');

  /// Nhập SL tách (cho phép số lẻ), giới hạn trong SL của dòng.
  Future<void> _pickTakeQty(String id, double max, double current) async {
    final raw = await showPosNumericKeypad(
      context: context,
      title: 'Số lượng tách',
      initial: current == current.roundToDouble() ? '${current.round()}' : '$current',
      allowDecimal: true,
    );
    if (raw == null || !mounted) return;
    final v = double.tryParse(raw.replaceAll(',', '.'));
    if (v == null || v <= 0) return;
    setState(() => _qty[id] = double.parse(v.clamp(0, max).toStringAsFixed(4)));
  }
  final _money = NumberFormat('#,##0', 'vi_VN');
  late final Map<String, double> _qty;

  @override
  void initState() {
    super.initState();
    _qty = {
      for (var i = 0; i < widget.lines.length; i++)
        if (_lineKey(widget.lines[i], i).isNotEmpty)
          _lineKey(widget.lines[i], i): 0,
    };
  }

  String _lineKey(PosSaleOrderLine l, int index) {
    final id = (l.id ?? '').trim();
    if (id.isNotEmpty && id != 'null') return id;
    return '';
  }

  double get _sourceQty =>
      widget.lines.fold<double>(0, (s, l) => s + l.qty);
  double get _takeQty => _qty.values.fold<double>(0, (s, v) => s + v);
  bool get _canConfirm => _takeQty > 0 && _takeQty < _sourceQty;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 12,
          bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Tách hóa đơn'),
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              posResourceText('Chọn món khách trả trước. Phần còn lại giữ nguyên bàn.', widget.noun),
              style: TextStyle(fontSize: 13, color: SboxColors.slate700),
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.5,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.lines.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (ctx, i) {
                  final l = widget.lines[i];
                  final id = _lineKey(l, i);
                  final unsaved = id.isEmpty;
                  final take = unsaved ? 0.0 : (_qty[id] ?? 0);
                  final on = take > 0;
                  return InkWell(
                    // Bấm cả dòng để chọn / bỏ chọn — ô tick nhỏ khó bấm trên máy POS.
                    onTap: unsaved
                        ? null
                        : () => setState(() {
                              _qty[id] = on ? 0 : l.qty;
                            }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        children: [
                          Checkbox(
                            value: on,
                            activeColor: PosTheme.kiotBlue,
                            onChanged: unsaved
                                ? null
                                : (v) => setState(() {
                                      _qty[id] = v == true ? l.qty : 0;
                                    }),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  tr(l.productName.isEmpty ? 'Món' : l.productName),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w700, fontSize: 14),
                                ),
                                Text(
                                  tr(unsaved
                                      ? 'Chưa lưu dòng — đóng sheet, đợi 1 giây rồi tách lại'
                                      : 'SL ${_qtyFmt.format(l.qty)} · ${_money.format(l.lineTotal)}'),
                                  style: TextStyle(
                                      fontSize: 12, color: SboxColors.slate600),
                                ),
                              ],
                            ),
                          ),
                          // Dòng SL lẻ (1,5 giờ · 0,5 kg) cũng tách được một phần: −/+ từng 1,
                          // chạm số để nhập SL lẻ bất kỳ (trước chỉ chọn được 1,5 hoặc 0,5).
                          if ((l.qty > 1 || l.qty != l.qty.roundToDouble()) && on)
                            Row(
                              children: [
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: take <= 1
                                      ? null
                                      : () => setState(() => _qty[id] = take - 1),
                                  icon: const Icon(Icons.remove_circle_outline),
                                ),
                                InkWell(
                                  onTap: () => _pickTakeQty(id, l.qty, take),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                                    child: Text(
                                      _qtyFmt.format(take),
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        decoration: TextDecoration.underline,
                                        decorationStyle: TextDecorationStyle.dotted,
                                      ),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  onPressed: take >= l.qty
                                      ? null
                                      : () => setState(() => _qty[id] = (take + 1).clamp(0, l.qty).toDouble()),
                                  icon: const Icon(Icons.add_circle_outline),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _canConfirm
                  ? () {
                      final picks = <PosSplitBillPick>[];
                      for (final e in _qty.entries) {
                        if (e.value <= 0) continue;
                        picks.add(PosSplitBillPick(lineId: e.key, qty: e.value));
                      }
                      Navigator.pop(context, picks);
                    }
                  : null,
              style: FilledButton.styleFrom(
                backgroundColor: PosTheme.kiotBlue,
                minimumSize: const Size(0, 48),
              ),
              child: Text(_canConfirm
                  ? tr('Tách ${_qtyFmt.format(_takeQty)} phần để thanh toán')
                  : posResourceText('Chọn món — không tách hết bàn', widget.noun)),
            ),
          ],
        ),
      ),
    );
  }
}
