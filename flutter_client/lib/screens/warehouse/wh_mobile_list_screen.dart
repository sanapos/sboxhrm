import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/permission_provider.dart';
import '../../utils/pos_list_prefs.dart';
import '../../widgets/pos/pos_master_detail_layout.dart';
import '../../widgets/loading_widget.dart';
import '../../widgets/pos/pos_hub_scope.dart';
import '../../widgets/warehouse/wh_doc_type.dart';
import '../../widgets/warehouse/wh_mobile_components.dart';
import '../../widgets/warehouse/wh_mobile_doc_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../widgets/warehouse/wh_mobile_theme.dart';
import 'wh_mobile_detail_screen.dart';
import 'wh_mobile_editor_router.dart';
import '../../l10n/app_tr.dart';
import '../../widgets/sbox/scroll_aware_fab.dart';

/// Danh sách phiếu kho — UI mobile mới, thống nhất cho mọi loại phiếu.
class WhMobileDocListScreen extends StatefulWidget {
  const WhMobileDocListScreen({super.key, required this.docType});

  final WhDocType docType;

  static void open(BuildContext context, WhDocType type) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PosHubScope(
          embeddedInHub: false,
          pushedSubPage: true,
          child: WhMobileDocListScreen(docType: type),
        ),
      ),
    );
  }

  @override
  State<WhMobileDocListScreen> createState() => _WhMobileDocListScreenState();
}

class _WhMobileDocListScreenState extends State<WhMobileDocListScreen> {
  final _svc = WhMobileDocService();
  final _searchCtrl = TextEditingController();

  bool _loading = true;
  List<WhDocListItem> _items = [];
  int _total = 0;
  int _page = 1;
  String _statusFilter = 'all';
  Timer? _debounce;

  /// Sắp xếp (server): time_desc | time_asc | value_desc | value_asc | no_asc — nhớ theo máy.
  String _sort = 'time_desc';

  Map<String, String> get _sortLabels => {
        'time_desc': 'Mới nhất',
        'time_asc': 'Cũ nhất',
        if (_type != WhDocType.stockCount) ...{
          'value_desc': 'Giá trị cao → thấp',
          'value_asc': 'Giá trị thấp → cao',
        },
        'no_asc': 'Theo mã phiếu',
      };

  String get _sortPrefsKey => 'wh_${_type.name}';

  Future<void> _restoreSort() async {
    final v = await PosListPrefs.loadSort(_sortPrefsKey);
    if (!mounted || v == null || v == _sort || !_sortLabels.containsKey(v)) return;
    setState(() => _sort = v);
    _load();
  }

  Widget _buildSortButton() {
    final on = _sort != 'time_desc';
    return PopupMenuButton<String>(
      tooltip: tr('Sắp xếp'),
      onSelected: (v) {
        if (v == _sort) return;
        setState(() => _sort = v);
        PosListPrefs.saveSort(_sortPrefsKey, v);
        _load();
      },
      itemBuilder: (_) => [
        for (final e in _sortLabels.entries)
          PopupMenuItem(
            value: e.key,
            child: Row(children: [
              Expanded(child: Text(tr(e.value))),
              if (e.key == _sort) const Icon(Icons.check, size: 18, color: SboxColors.brand600),
            ]),
          ),
      ],
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: on ? SboxColors.brand50 : Colors.white,
          border: Border.all(color: on ? SboxColors.brand500 : SboxColors.slate300),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.sort, size: 18, color: on ? SboxColors.brand600 : SboxColors.slate600),
          const SizedBox(width: 4),
          Text(tr(_sortLabels[_sort] ?? ''),
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: on ? SboxColors.brand600 : SboxColors.slate700)),
        ]),
      ),
    );
  }

  WhDocType get _type => widget.docType;

  List<String> get _statuses => switch (_statusFilter) {
        'draft' => [_type.draftStatus],
        'done' => ['Completed'],
        'cancelled' => ['Cancelled'],
        _ => [_type.draftStatus, 'Completed', 'Cancelled'],
      };

  @override
  void initState() {
    super.initState();
    _load();
    _restoreSort();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({int page = 1}) async {
    setState(() => _loading = true);
    final result = await _svc.loadList(
      _type,
      search: _searchCtrl.text.trim().isEmpty ? null : _searchCtrl.text.trim(),
      statuses: _statuses,
      sort: _sort,
      page: page,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      _page = page;
      _items = result.items;
      _total = result.total;
      // Đổi lọc / tìm / trang mà phiếu đang xem không còn trong danh sách → về «Chọn phiếu bên trái».
      if (_mdId != null && !_items.any((x) => x.id == _mdId)) _mdId = null;
    });
  }

  Future<void> _openCreate() async {
    await WhMobileEditorRouter.openCreate(context, _type);
    // Luôn tải lại: «Lưu nháp» ở lại màn sửa rồi back (không trả true) vẫn đã tạo phiếu.
    if (mounted) _load(page: _page);
  }

  // ── Màn chia đôi (C20 ngang ≥1000dp): danh sách trái · chi tiết phiếu phải như T1 ──
  bool _md = false;
  String? _mdId;
  int _mdSeq = 0;

  Widget _wrapMd(Widget list) {
    if (!_md) return list;
    final id = _mdId;
    return PosMasterDetailLayout(
      prefsKey: 'wh_${_type.name}',
      initialFraction: 0.4,
      minMasterWidth: 400,
      minDetailWidth: 480,
      master: list,
      detail: id == null
          ? WhEmptyState(
              icon: _type.icon,
              title: 'Chọn phiếu bên trái',
              subtitle: 'Chi tiết hàng trong phiếu và thao tác (sửa, hoàn thành, in, sao chép…) hiện ở đây',
            )
          : WhMobileDocDetailScreen(
              key: ValueKey('wh-$id-$_mdSeq'),
              docType: _type,
              docId: id,
              onDone: () {
                setState(() => _mdId = null);
                _load(page: _page);
              },
              onClose: () => setState(() => _mdId = null),
            ),
    );
  }

  Future<void> _openItem(WhDocListItem item) async {
    if (_md) {
      setState(() {
        _mdId = item.id;
        _mdSeq++;
      });
      return;
    }
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => PosHubScope(
          embeddedInHub: false,
          pushedSubPage: true,
          child: WhMobileDocDetailScreen(docType: _type, docId: item.id),
        ),
      ),
    );
    if (mounted) _load(page: _page);
  }

  @override
  Widget build(BuildContext context) {
    final perm = Provider.of<PermissionProvider>(context);
    final canEdit = perm.canEdit(_type.moduleCode) || perm.canEdit('PosProducts');
    _md = MediaQuery.sizeOf(context).width >= 1000;

    return WhMobileScaffold(
      title: _type.listTitle,
      subtitle: '$_total phiếu',
      showAppBar: PosHubScope.pushedSubPageOf(context),
      // Danh sách trống đã có nút tạo giữa màn — không thêm nút nổi trùng nhãn.
      // Màn chia đôi: nút nổi che nút thao tác của phiếu bên phải → dùng nút «+» cạnh sắp xếp.
      floatingAction: canEdit && !_md && (_loading || _items.isNotEmpty)
          ? SboxFabExtended(
              onPressed: _openCreate,
              // Mọi loại phiếu cùng màu nút chính của app (trước đây xanh lá / tím / đỏ / cam lẫn lộn).
              backgroundColor: SboxColors.isBoss ? SboxColors.action : SboxColors.brand600,
              elevation: 0,
              icon: const Icon(Icons.add_rounded, color: SboxColors.isBoss ? SboxColors.onAction : Colors.white),
              label: Text(tr(_type.createLabel),
                  style: const TextStyle(color: SboxColors.isBoss ? SboxColors.onAction : Colors.white, fontWeight: FontWeight.w600)),
            )
          : null,
      body: _wrapMd(Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              WhMobileTheme.padH,
              WhMobileTheme.gap,
              WhMobileTheme.padH,
              0,
            ),
            child: Row(children: [
              Expanded(
                child: WhSearchField(
                  controller: _searchCtrl,
                  hint: 'Tìm mã phiếu, tên hàng, ghi chú…',
                  onSubmitted: (_) => _load(),
                  onChanged: (_) {
                    _debounce?.cancel();
                    _debounce = Timer(const Duration(milliseconds: 400), () => _load());
                  },
                ),
              ),
              // Màn chia đôi: nút tạo phiếu cạnh ô tìm (nút nổi sẽ che nút thao tác của phiếu bên phải).
              if (_md && canEdit) ...[
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _openCreate,
                  style: FilledButton.styleFrom(backgroundColor: SboxColors.brand600),
                  icon: const Icon(Icons.add_rounded, size: 20),
                  label: Text(tr(_type.createLabel)),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 36,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: WhMobileTheme.padH),
              children: [
                _FilterChip(label: 'Tất cả', value: 'all', group: _statusFilter, onSelect: () => _onFilter('all')),
                _FilterChip(label: _type.draftStatusLabel, value: 'draft', group: _statusFilter, onSelect: () => _onFilter('draft')),
                _FilterChip(label: 'Hoàn thành', value: 'done', group: _statusFilter, onSelect: () => _onFilter('done')),
                _FilterChip(label: 'Đã hủy', value: 'cancelled', group: _statusFilter, onSelect: () => _onFilter('cancelled')),
                const SizedBox(width: 8),
                Center(child: _buildSortButton()),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: LoadingWidget())
                : _items.isEmpty
                    ? WhEmptyState(
                        icon: _type.icon,
                        title: 'Chưa có phiếu',
                        subtitle: canEdit ? 'Bấm nút bên dưới để tạo phiếu mới' : null,
                        action: canEdit
                            ? FilledButton.icon(
                                onPressed: _openCreate,
                                style: WhMobileTheme.primaryButton(),
                                icon: const Icon(Icons.add_rounded, size: 20),
                                label: Text(tr(_type.createLabel)),
                              )
                            : null,
                      )
                    : RefreshIndicator(
                        onRefresh: () => _load(page: _page),
                        color: WhMobileTheme.primary,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(
                            WhMobileTheme.padH,
                            WhMobileTheme.gap,
                            WhMobileTheme.padH,
                            100,
                          ),
                          itemCount: _items.length,
                          itemBuilder: (_, i) {
                            final item = _items[i];
                            return WhDocListTile(
                              docNo: item.docNo,
                              status: item.status,
                              draftLabel: _type.draftStatusLabel,
                              amountLabel: _svc.formatMoney(item.amount),
                              subtitle: item.subtitle,
                              meta: item.meta ?? '',
                              selected: _md && _mdId == item.id,
                              onTap: () => _openItem(item),
                            );
                          },
                        ),
                      ),
          ),
        ],
      )),
    );
  }

  void _onFilter(String v) {
    setState(() => _statusFilter = v);
    _load();
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.value,
    required this.group,
    required this.onSelect,
  });

  final String label;
  final String value;
  final String group;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final selected = group == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(tr(label)),
        selected: selected,
        onSelected: (_) => onSelect(),
        showCheckmark: false,
        labelStyle: TextStyle(
          fontSize: 13,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          color: selected ? WhMobileTheme.primary : WhMobileTheme.textSecondary,
        ),
        backgroundColor: WhMobileTheme.surface,
        selectedColor: WhMobileTheme.primaryMuted,
        side: BorderSide.none,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
    );
  }
}
