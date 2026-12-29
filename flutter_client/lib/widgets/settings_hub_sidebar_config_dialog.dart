import 'package:flutter/material.dart';

import '../models/settings_hub_sidebar_config.dart';
import '../utils/settings_hub_catalog.dart';
import '../widgets/hrm_page_chrome.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';

/// Hộp «Sắp xếp / ẩn mục» của Thiết lập SBOX: bật / tắt từng mục, kéo đổi thứ tự trong nhóm.
class SettingsHubSidebarConfigDialog extends StatefulWidget {
  const SettingsHubSidebarConfigDialog({
    super.key,
    required this.initialConfig,
    required this.permittedItems,
    required this.onSave,
  });

  final SettingsHubSidebarConfig initialConfig;
  final List<SettingsHubItemDef> permittedItems;
  final Future<bool> Function(SettingsHubSidebarConfig config) onSave;

  static Future<SettingsHubSidebarConfig?> show(
    BuildContext context, {
    required SettingsHubSidebarConfig initialConfig,
    required List<SettingsHubItemDef> permittedItems,
    required Future<bool> Function(SettingsHubSidebarConfig config) onSave,
  }) {
    return showDialog<SettingsHubSidebarConfig>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SettingsHubSidebarConfigDialog(
        initialConfig: initialConfig,
        permittedItems: permittedItems,
        onSave: onSave,
      ),
    );
  }

  @override
  State<SettingsHubSidebarConfigDialog> createState() =>
      _SettingsHubSidebarConfigDialogState();
}

class _SettingsHubSidebarConfigDialogState
    extends State<SettingsHubSidebarConfigDialog> {
  late List<int> _order;
  late Set<int> _hidden;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    // Mục mới có từ sau lần lưu trước đứng đúng chỗ trong nhóm của nó; mục tách từ mục đã ẩn vẫn đang ẩn.
    _order = [
      for (final id in _baseOrder)
        if (_itemMap.containsKey(id)) id,
    ];
    _hidden = SettingsHubCatalog.hiddenFor(widget.initialConfig).where(_itemMap.containsKey).toSet();
  }

  late final Map<int, SettingsHubItemDef> _itemMap = {for (final item in widget.permittedItems) item.index: item};

  List<int> get _baseOrder => SettingsHubCatalog.mergedOrder(
        widget.initialConfig.order.isNotEmpty ? widget.initialConfig.order : SettingsHubCatalog.defaultOrder,
        widget.permittedItems,
      );

  String _groupOf(int id) => _itemMap[id]!.groupTitle;

  /// Các dòng trong hộp: tên nhóm (chuỗi) rồi tới từng mục của nhóm (số).
  List<Object> get _rows => [
        for (final g in SettingsHubCatalog.groups)
          if (_order.any((id) => _groupOf(id) == g.title)) ...[
            g.title,
            for (final id in _order)
              if (_groupOf(id) == g.title) id,
          ],
      ];

  /// Trang Thiết lập luôn xếp theo nhóm nên kéo chỉ đổi thứ tự trong nhóm: thả ra ngoài thì đứng đầu / cuối nhóm.
  void _reorder(int from, int to) {
    final rows = _rows;
    final id = rows[from];
    if (id is! int) return;
    final first = rows.indexOf(_groupOf(id)) + 1;
    final last = rows.lastIndexWhere((r) => r is int && _groupOf(r) == _groupOf(id));
    final target = (to > from ? to - 1 : to).clamp(first, last);
    setState(() {
      rows
        ..removeAt(from)
        ..insert(target, id);
      _order = rows.whereType<int>().toList();
    });
  }

  /// Cấu hình dùng chung cả cửa hàng: mục người lưu không thấy (khác gói / quyền, app POS) giữ nguyên chỗ và
  /// trạng thái ẩn của cấu hình cũ — trước đây bị bỏ khỏi danh sách nên mục chủ đã ẩn hiện lại / mất thứ tự.
  SettingsHubSidebarConfig get _currentConfig {
    final queue = List<int>.from(_order);
    final merged = <int>[];
    for (final id in _baseOrder) {
      if (_itemMap.containsKey(id)) {
        // Chỗ của mục thấy được → lấy lần lượt theo thứ tự người dùng vừa xếp.
        if (queue.isNotEmpty) merged.add(queue.removeAt(0));
      } else {
        merged.add(id);
      }
    }
    merged.addAll(queue);
    return SettingsHubSidebarConfig(
      order: merged,
      hidden: {
        ..._hidden,
        ...widget.initialConfig.hidden.where((id) => !_itemMap.containsKey(id)),
      },
    );
  }

  Future<void> _handleSave() async {
    setState(() => _saving = true);
    final ok = await widget.onSave(_currentConfig);
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) {
      Navigator.of(context).pop(_currentConfig);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(tr('Không thể lưu cấu hình menu. Vui lòng thử lại.')),
          backgroundColor: SboxColors.danger,
        ),
      );
    }
  }

  void _resetDefault() {
    setState(() {
      _order = widget.permittedItems.map((e) => e.index).toList();
      _hidden = {};
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final dialogWidth = width < 720
        ? (width < 520 ? width * 0.94 : 520.0)
        : 640.0;
    final rows = _rows;

    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      title: Row(
        children: [
          Icon(Icons.tune_rounded, color: HrmPageChrome.primaryNavy, size: 22),
          SizedBox(width: 10),
          Expanded(
            child: Text(tr('Sắp xếp / ẩn mục'),
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: dialogWidth,
        height: width < 600 ? 440 : 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('Tắt mục cửa hàng không dùng, kéo để đổi thứ tự trong nhóm. Áp dụng cho mọi máy của cửa hàng.'),
              style: TextStyle(fontSize: 13, color: SboxColors.slate500, height: 1.45),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                itemCount: rows.length,
                onReorder: _reorder,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  if (row is! int) {
                    return Padding(
                      key: ValueKey('hub-group-$row'),
                      padding: const EdgeInsets.fromLTRB(4, 12, 4, 2),
                      child: Text(tr('$row').toUpperCase(),
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 0.4, color: SboxColors.slate500)),
                    );
                  }
                  final id = row;
                  final item = _itemMap[id]!;
                  final visible = !_hidden.contains(id);
                  return Material(
                    key: ValueKey('hub-item-$id'),
                    color: Colors.white,
                    child: ListTile(
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                      leading: ReorderableDragStartListener(
                        index: index,
                        child: const Icon(Icons.drag_indicator_rounded,
                            color: SboxColors.slate400),
                      ),
                      title: Text(
                        tr(item.label),
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: visible
                              ? SboxColors.slate900
                              : SboxColors.slate400,
                          decoration:
                              visible ? null : TextDecoration.lineThrough,
                        ),
                      ),
                      subtitle: Text(
                        tr(item.desc),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500),
                      ),
                      trailing: Switch(
                        value: visible,
                        activeTrackColor:
                            HrmPageChrome.primaryNavy.withValues(alpha: 0.45),
                        onChanged: (v) {
                          setState(() {
                            if (v) {
                              _hidden.remove(id);
                            } else {
                              _hidden.add(id);
                            }
                          });
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : _resetDefault,
          child: Text(tr('Mặc định')),
        ),
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(tr('Hủy')),
        ),
        FilledButton(
          onPressed: _saving ? null : _handleSave,
          style: FilledButton.styleFrom(
            backgroundColor: HrmPageChrome.primaryNavy,
          ),
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text(tr('Lưu')),
        ),
      ],
    );
  }
}
