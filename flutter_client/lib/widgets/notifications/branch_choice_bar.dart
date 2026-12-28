import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../sbox/sbox_ui.dart';

/// Hàng chọn «Mọi chi nhánh» hoặc một chi nhánh, cuộn ngang. Chi nhánh trong [marked] (đã đặt riêng) có dấu chấm.
class BranchChoiceBar extends StatelessWidget {
  const BranchChoiceBar({
    super.key,
    required this.branches,
    required this.value,
    required this.onChanged,
    this.marked = const {},
  });

  final List<({String id, String name})> branches;

  /// null = mọi chi nhánh.
  final String? value;
  final ValueChanged<String?> onChanged;
  final Set<String> marked;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          _chip(null, tr('Mọi chi nhánh')),
          for (final b in branches) ...[const SizedBox(width: 8), _chip(b.id, b.name)],
        ]),
      );

  Widget _chip(String? id, String label) => Builder(
        builder: (chip) => ChoiceChip(
          label: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label),
            if (marked.contains(id)) ...[
              const SizedBox(width: 6),
              const Icon(Icons.circle, size: 7, color: SboxColors.warning),
            ],
          ]),
          selected: value == id,
          showCheckmark: false,
          onSelected: (_) {
            // Ô nằm lấp ló ở mép: chọn xong thì kéo vào giữa hàng (chỉ cuộn hàng này, không cuộn cả trang).
            Scrollable.of(chip).position.ensureVisible(chip.findRenderObject()!,
                alignment: 0.5, duration: const Duration(milliseconds: 200));
            onChanged(id);
          },
        ),
      );
}
