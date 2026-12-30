import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/permission_provider.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import '../services/api_service.dart';
import '../utils/responsive_helper.dart';
import '../widgets/api_action.dart';
import '../widgets/hrm/hrm_settings_mobile_kit.dart';
import '../widgets/hrm_page_chrome.dart';
import '../widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../theme/sbox_tokens.dart';
class ProductSalarySettingsScreen extends StatefulWidget {
  const ProductSalarySettingsScreen({super.key});
  @override
  State<ProductSalarySettingsScreen> createState() =>
      _ProductSalarySettingsScreenState();
}

class _ProductSalarySettingsScreenState
    extends State<ProductSalarySettingsScreen> {
  static const Color _bg = SboxColors.slate50;

  PermissionProvider get _perm =>
      Provider.of<PermissionProvider>(context, listen: false);

  final ApiService _apiService = ApiService();
  final _currencyFormat = NumberFormat('#,###', 'vi_VN');

  List<Map<String, dynamic>> _groups = [];
  List<Map<String, dynamic>> _items = [];
  bool _isLoading = true;
  String? _selectedGroupId;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        _apiService.getProductGroups(),
        _apiService.getProductItems(),
      ]);
      final groupsRes = results[0];
      final itemsRes = results[1];
      if (groupsRes['isSuccess'] == true) {
        _groups = List<Map<String, dynamic>>.from(groupsRes['data'] ?? []);
      }
      if (itemsRes['isSuccess'] == true) {
        _items = List<Map<String, dynamic>>.from(itemsRes['data'] ?? []);
      }
    } catch (_) {}
    setState(() => _isLoading = false);
  }

  List<Map<String, dynamic>> get _filteredItems {
    if (_selectedGroupId == null) return _items;
    return _items
        .where((i) => i['productGroupId'] == _selectedGroupId)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = Responsive.isMobile(context);
    if (_isLoading) {
      return Scaffold(
        backgroundColor: HrmPageChrome.scaffoldBackground(context),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final embeddedMobile = HrmSettingsMobileKit.active(context);
    final pagePad = embeddedMobile
        ? HrmSettingsMobileKit.pagePadding(context)
        : EdgeInsets.zero;
    final addActions = _perm.canCreate('ProductSalary')
        ? [
            HrmSettingsAddButton(
              label: 'Thêm nhóm',
              compact: embeddedMobile,
              icon: Icons.create_new_folder_outlined,
              onPressed: _showAddGroupDialog,
            ),
            if (!embeddedMobile) const SizedBox(width: 8),
            HrmSettingsAddButton(
              label: 'Thêm sản phẩm',
              compact: embeddedMobile,
              icon: Icons.add_box_outlined,
              onPressed: () {
                if (_groups.isEmpty) return;
                _showAddItemDialog();
              },
            ),
          ]
        : <Widget>[];

    return Scaffold(
      backgroundColor: HrmPageChrome.scaffoldBackground(context),
      appBar: (!HrmPageChrome.isEmbedded && isMobile)
          ? AppBar(
              backgroundColor: SboxColors.appBarBg(Colors.white),
              elevation: 0,
              automaticallyImplyLeading: false,
              title: Text(tr('Lương sản phẩm'),
                style: TextStyle(
                  color: SboxColors.appBarFg(SboxColors.slate900),
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
              actions: [
                if (_perm.canCreate('ProductSalary')) ...[
                  IconButton(
                    onPressed: _showAddGroupDialog,
                    icon: Icon(Icons.create_new_folder_outlined,
                        color: SboxColors.appBarFg(HrmPageChrome.primaryNavy)),
                    tooltip: tr('Thêm nhóm SP'),
                  ),
                  IconButton(
                    onPressed: _groups.isEmpty ? null : _showAddItemDialog,
                    icon: Icon(Icons.add_box_outlined,
                        color: SboxColors.appBarFg(HrmPageChrome.primaryNavy)),
                    tooltip: tr('Thêm sản phẩm'),
                  ),
                ],
              ],
            )
          : null,
      body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (HrmPageChrome.isEmbedded && addActions.isNotEmpty)
          Padding(
            padding: EdgeInsets.fromLTRB(
              embeddedMobile ? pagePad.left : 16,
              embeddedMobile ? pagePad.top : 10,
              embeddedMobile ? pagePad.right : 16,
              8,
            ),
            child: HrmSettingsSearchToolbar(actions: addActions),
          ),
        if (!isMobile && !HrmPageChrome.isEmbedded)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(bottom: BorderSide(color: SboxColors.slate200)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.precision_manufacturing,
                        color: HrmPageChrome.primaryNavy, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(tr('Lương sản phẩm'),
                          style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: SboxColors.slate900)),
                    ),
                    if (_perm.canCreate('ProductSalary')) ...[
                      FilledButton.icon(
                        onPressed: _showAddGroupDialog,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(tr('Thêm nhóm SP')),
                        style: FilledButton.styleFrom(
                          backgroundColor: HrmPageChrome.primaryNavy,
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: _groups.isEmpty ? null : _showAddItemDialog,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(tr('Thêm sản phẩm')),
                        style: FilledButton.styleFrom(
                          backgroundColor: HrmPageChrome.primaryNavy,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                Text(tr('Quản lý nhóm sản phẩm, sản phẩm và đơn giá theo bậc'),
                  style: TextStyle(color: SboxColors.slate500, fontSize: 13),
                ),
              ],
            ),
          ),

        // Group chips
        if (_groups.isNotEmpty)
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: embeddedMobile ? pagePad.left : 16,
              vertical: 12,
            ),
            color: Colors.white,
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildGroupChip(null, 'Tất cả'),
                ..._groups.map((g) => _buildGroupChip(
                    g['id']?.toString(), g['name'] ?? '')),
              ],
            ),
          ),

        // Product list
        Expanded(
          child: ColoredBox(
            color: HrmPageChrome.scaffoldBackground(context),
            child: _filteredItems.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.inventory_2_outlined,
                            size: 64, color: SboxColors.slate300),
                        const SizedBox(height: 16),
                        Text(
                          tr(_groups.isEmpty
                              ? 'Chưa có nhóm sản phẩm.\nHãy thêm nhóm sản phẩm trước.'
                              : 'Chưa có sản phẩm nào.'),
                          textAlign: TextAlign.center,
                          style:
                              TextStyle(color: SboxColors.slate500, fontSize: 14),
                        ),
                      ],
                    ),
                  )
                : (embeddedMobile ||
                        HrmSettingsMobileKit.preferCardList(context))
                    ? SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          pagePad.left,
                          8,
                          pagePad.right,
                          pagePad.bottom,
                        ),
                        child: HrmSettingsEntityGrid(
                          itemCount: _filteredItems.length,
                          columns: 2,
                          childAspectRatio: 0.72,
                          itemBuilder: (context, i) =>
                              _buildItemCard(_filteredItems[i]),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: _filteredItems.length,
                        itemBuilder: (ctx, i) =>
                            _buildItemCard(_filteredItems[i]),
                      ),
          ),
        ),
      ],
    ),
    );
  }

  Widget _buildGroupChip(String? groupId, String label) {
    final selected = _selectedGroupId == groupId;
    return FilterChip(
      selected: selected,
      label: Text(tr(label)),
      selectedColor: HrmPageChrome.primaryNavy,
      labelStyle: TextStyle(
          color: selected ? Colors.white : SboxColors.slate700,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500),
      checkmarkColor: Colors.white,
      onSelected: (_) => setState(() => _selectedGroupId = groupId),
      side: BorderSide(
          color: selected ? HrmPageChrome.primaryNavy : SboxColors.slate300),
      onDeleted: groupId == null || !_perm.canEdit('ProductSalary')
          ? null
          : () => _showEditGroupDialog(
              _groups.firstWhere((g) => g['id']?.toString() == groupId)),
      deleteIcon: groupId == null || !_perm.canEdit('ProductSalary')
          ? null
          : const Icon(Icons.edit, size: 16, color: SboxColors.slate500),
      // Nút bút chì mở «Sửa nhóm» — nhãn mặc định của chip là «Xóa».
      deleteButtonTooltipMessage: tr('Sửa nhóm'),
    );
  }

  Widget _buildItemCard(Map<String, dynamic> item) {
    final priceTiers =
        List<Map<String, dynamic>>.from(item['priceTiers'] ?? []);
    final groupName = item['productGroupName'] ?? item['groupName'] ?? '';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: SboxColors.slate200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: HrmPageChrome.primaryNavy.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(tr(item['code'] ?? ''),
                      style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                          color: HrmPageChrome.primaryNavy)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(trLabel(item['name'] ?? ''),
                      style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                          color: SboxColors.slate900),
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
                if (_perm.canEdit('ProductSalary')) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    color: SboxColors.slate500,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => _showEditItemDialog(item),
                    tooltip: tr('Sửa'),
                  ),
                ],
                if (_perm.canDelete('ProductSalary')) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18),
                    color: SboxColors.danger,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => _confirmDeleteItem(item),
                    tooltip: tr('Xóa'),
                  ),
                ],
              ],
            ),
            // Nhóm ở dòng dưới — trước là chip cạnh tên, máy hẹp tên chỉ còn «Chai …».
            if ((item['unit'] as String? ?? '').isNotEmpty || groupName.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                    [
                      if ((item['unit'] as String? ?? '').isNotEmpty) '${tr('Đơn vị: ')}${item['unit']}',
                      if (groupName.isNotEmpty) '${tr('Nhóm: ')}${trLabel(groupName)}',
                    ].join(' · '),
                    style: const TextStyle(
                        fontSize: 12, color: SboxColors.slate500)),
              ),
            const SizedBox(height: 12),
            // Price tiers table
            if (priceTiers.isNotEmpty) ...[
              Text(tr('Bảng đơn giá theo bậc'),
                  style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: SboxColors.slate700)),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  border: Border.all(color: SboxColors.slate200),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Table(
                  columnWidths: const {
                    0: FlexColumnWidth(1),
                    1: FlexColumnWidth(1.5),
                    2: FlexColumnWidth(1.5),
                  },
                  children: [
                    TableRow(
                      decoration: BoxDecoration(
                        color: SboxColors.slate50,
                        borderRadius: BorderRadius.vertical(
                            top: Radius.circular(7)),
                      ),
                      children: [
                        Padding(
                            padding: EdgeInsets.all(10),
                            child: Text(tr('Bậc'),
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                    color: SboxColors.slate600))),
                        Padding(
                            padding: EdgeInsets.all(10),
                            child: Text(tr('Số lượng'),
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                    color: SboxColors.slate600))),
                        Padding(
                            padding: EdgeInsets.all(10),
                            child: Text(tr('Đơn giá (đ)'),
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                    color: SboxColors.slate600))),
                      ],
                    ),
                    ...priceTiers.asMap().entries.map((entry) {
                      final tier = entry.value;
                      final min = tier['minQuantity'] ?? 0;
                      final max = tier['maxQuantity'];
                      final price = (tier['unitPrice'] ?? 0).toDouble();
                      final range = max == null || max == 0
                          ? 'Từ $min+'
                          : '$min - $max';
                      return TableRow(
                        decoration: const BoxDecoration(
                          border: Border(
                              top: BorderSide(color: SboxColors.slate200)),
                        ),
                        children: [
                          Padding(
                              padding: const EdgeInsets.all(10),
                              child: Text(tr('Bậc ${tier['tierLevel'] ?? entry.key + 1}'),
                                  style: const TextStyle(fontSize: 13))),
                          Padding(
                              padding: const EdgeInsets.all(10),
                              child: Text(tr(range),
                                  style: const TextStyle(fontSize: 13))),
                          Padding(
                              padding: const EdgeInsets.all(10),
                              child: Text(tr('${_currencyFormat.format(price)} đ'),
                                  style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: SboxColors.success))),
                        ],
                      );
                    }),
                  ],
                ),
              ),
            ] else
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: SboxColors.warningSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline,
                        size: 16, color: SboxColors.warning),
                    SizedBox(width: 8),
                    Text(tr('Chưa thiết lập đơn giá'),
                        style:
                            TextStyle(fontSize: 12, color: SboxColors.warning)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ═══════════ DIALOGS ═══════════

  /// Thiếu ô bắt buộc thì nhắc; trước đây bấm «Thêm», «Lưu» không thấy gì.
  bool _filled(bool ok, String title, String message) {
    if (!ok) appNotification.showWarning(title: title, message: message);
    return ok;
  }

  bool _hasGroupName(TextEditingController name) =>
      _filled(name.text.trim().isNotEmpty, 'Chưa nhập tên nhóm', 'Nhập tên nhóm sản phẩm.');

  void _showAddGroupDialog() {
    final nameCtl = TextEditingController();
    final descCtl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Thêm nhóm sản phẩm')),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtl,
                decoration: InputDecoration(
                    labelText: tr('Tên nhóm *'), border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descCtl,
                decoration: InputDecoration(
                    labelText: tr('Mô tả'), border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Hủy'))),
          BusyButton(
            onPressed: () async {
              if (!_hasGroupName(nameCtl)) return;
              final sending = _apiService.createProductGroup({
                'name': nameCtl.text.trim(),
                'description': descCtl.text.trim(),
                'sortOrder': _groups.length,
              });
              if (!await closeWhenDone(ctx, sending, failed: 'Không thêm được nhóm sản phẩm')) return;
              appNotification.showSuccess(title: 'Thành công', message: tr('Đã thêm nhóm sản phẩm'));
              _loadData();
            },
            child: Text(tr('Thêm')),
          ),
        ],
      ),
    );
  }

  void _showEditGroupDialog(Map<String, dynamic> group) {
    final nameCtl = TextEditingController(text: group['name'] ?? '');
    final descCtl = TextEditingController(text: group['description'] ?? '');
    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Sửa nhóm sản phẩm')),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtl,
                decoration: InputDecoration(
                    labelText: tr('Tên nhóm *'), border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descCtl,
                decoration: InputDecoration(
                    labelText: tr('Mô tả'), border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              final confirm = await showDialog<bool>(
                context: context,
                builder: (c) => ScrollableAlertDialog(
                  title: Text(tr('Xác nhận xóa')),
                  content: Text(tr('Xóa nhóm "${group['name']}"? Các sản phẩm trong nhóm cũng sẽ bị xóa.')),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(c, false),
                        child: Text(tr('Hủy'))),
                    FilledButton(
                        onPressed: () => Navigator.pop(c, true),
                        style: FilledButton.styleFrom(
                            backgroundColor: Colors.red),
                        child: Text(tr('Xóa'))),
                  ],
                ),
              );
              if (confirm == true) {
                final res = await _apiService
                    .deleteProductGroup(group['id'].toString());
                if (!apiDone(res, failed: 'Không xóa được nhóm sản phẩm')) return;
                appNotification.showSuccess(title: 'Thành công', message: tr('Đã xóa nhóm'));
                if (_selectedGroupId == group['id']?.toString()) {
                  _selectedGroupId = null;
                }
                _loadData();
              }
            },
            child: Text(tr('Xóa nhóm'),
                style: TextStyle(color: Colors.red)),
          ),
          // Không đặt Spacer trong actions (OverflowBar) — làm hộp thoại treo trên điện thoại.
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('Hủy'))),
          BusyButton(
            onPressed: () async {
              if (!_hasGroupName(nameCtl)) return;
              final sending = _apiService.updateProductGroup(
                  group['id'].toString(), {
                'name': nameCtl.text.trim(),
                'description': descCtl.text.trim(),
              });
              if (!await closeWhenDone(ctx, sending, failed: 'Không lưu được nhóm sản phẩm')) return;
              appNotification.showSuccess(title: 'Thành công', message: tr('Đã cập nhật nhóm'));
              _loadData();
            },
            child: Text(tr('Lưu')),
          ),
        ],
      ),
    );
  }

  void _showAddItemDialog() {
    _showItemDialog(null);
  }

  void _showEditItemDialog(Map<String, dynamic> item) {
    _showItemDialog(item);
  }

  void _showItemDialog(Map<String, dynamic>? item) {
    final isMobile = Responsive.isMobile(context);
    final isEdit = item != null;
    final codeCtl = TextEditingController(text: item?['code'] ?? '');
    final nameCtl = TextEditingController(text: item?['name'] ?? '');
    final unitCtl = TextEditingController(text: item?['unit'] ?? '');
    final descCtl = TextEditingController(text: item?['description'] ?? '');
    String? selectedGroupId =
        item?['productGroupId']?.toString() ?? _selectedGroupId;

    // Price tiers
    final existingTiers =
        List<Map<String, dynamic>>.from(item?['priceTiers'] ?? []);
    final tiers = existingTiers.isEmpty
        ? [
            {'minQuantity': 0, 'maxQuantity': null, 'unitPrice': 0.0, 'tierLevel': 1}
          ]
        : existingTiers
            .map((t) => Map<String, dynamic>.from(t))
            .toList();

    // Persistent controllers for price tiers
    final minCtls = <TextEditingController>[];
    final maxCtls = <TextEditingController>[];
    final priceCtls = <TextEditingController>[];
    for (var t in tiers) {
      minCtls.add(TextEditingController(text: '${t['minQuantity'] ?? 0}'));
      maxCtls.add(TextEditingController(text: t['maxQuantity']?.toString() ?? ''));
      final p = t['unitPrice'];
      priceCtls.add(TextEditingController(text: p is double ? '${p.toInt()}' : '${p ?? 0}'));
    }

    Future<void> onSave(BuildContext ctx) async {
      if (!_filled(
          codeCtl.text.trim().isNotEmpty && nameCtl.text.trim().isNotEmpty && selectedGroupId != null,
          'Chưa đủ thông tin sản phẩm',
          'Chọn nhóm, nhập mã và tên sản phẩm.')) {
        return;
      }
      // Sync controller values to tier data
      for (int i = 0; i < tiers.length; i++) {
        tiers[i]['minQuantity'] = int.tryParse(minCtls[i].text) ?? 0;
        tiers[i]['maxQuantity'] = maxCtls[i].text.isEmpty ? null : int.tryParse(maxCtls[i].text);
        tiers[i]['unitPrice'] = double.tryParse(priceCtls[i].text) ?? 0;
      }
      final data = {
        'code': codeCtl.text.trim(),
        'name': nameCtl.text.trim(),
        'unit': unitCtl.text.trim(),
        'description': descCtl.text.trim(),
        'productGroupId': selectedGroupId,
        'priceTiers': tiers
            .asMap()
            .entries
            .map((e) => {
                  'tierLevel': e.key + 1,
                  'minQuantity': e.value['minQuantity'] ?? 0,
                  'maxQuantity': e.value['maxQuantity'],
                  'unitPrice': e.value['unitPrice'] ?? 0,
                })
            .toList(),
      };
      final sending = isEdit
          ? _apiService.updateProductItem(
              item['id'].toString(), data)
          : _apiService.createProductItem(data);
      final saved = await closeWhenDone(ctx, sending,
          failed: isEdit ? 'Không lưu được sản phẩm' : 'Không thêm được sản phẩm');
      if (!saved) return;
      appNotification.showSuccess(title: 'Thành công',
          message: isEdit ? 'Đã cập nhật sản phẩm' : 'Đã thêm sản phẩm');
      _loadData();
    }

    Widget buildFormContent(StateSetter setDlgState) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DropdownButtonFormField<String>(
            initialValue: selectedGroupId,
            decoration: InputDecoration(
                labelText: tr('Nhóm sản phẩm *'),
                border: OutlineInputBorder()),
            items: _groups
                .map((g) => DropdownMenuItem(
                    value: g['id']?.toString(),
                    child: Text(trLabel(g['name'] ?? ''))))
                .toList(),
            onChanged: (v) =>
                setDlgState(() => selectedGroupId = v),
          ),
          const SizedBox(height: 12),
          if (isMobile) ...[
            TextField(
              controller: codeCtl,
              decoration: InputDecoration(
                  labelText: tr('Mã SP *'),
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: nameCtl,
              decoration: InputDecoration(
                  labelText: tr('Tên sản phẩm *'),
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: unitCtl,
              decoration: InputDecoration(
                  labelText: tr('Đơn vị (cái, kg...)'),
                  border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: descCtl,
              decoration: InputDecoration(
                  labelText: tr('Mô tả'),
                  border: OutlineInputBorder()),
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: codeCtl,
                    decoration: InputDecoration(
                        labelText: tr('Mã SP *'),
                        border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: nameCtl,
                    decoration: InputDecoration(
                        labelText: tr('Tên sản phẩm *'),
                        border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: unitCtl,
                    decoration: InputDecoration(
                        labelText: tr('Đơn vị (cái, kg...)'),
                        border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: descCtl,
                    decoration: InputDecoration(
                        labelText: tr('Mô tả'),
                        border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Text(tr('Bảng đơn giá theo bậc'),
                  style: TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 14)),
              const Spacer(),
              TextButton.icon(
                onPressed: () {
                  setDlgState(() {
                    tiers.add({
                      'minQuantity': 0,
                      'maxQuantity': null,
                      'unitPrice': 0.0,
                      'tierLevel': tiers.length + 1,
                    });
                    minCtls.add(TextEditingController(text: '0'));
                    maxCtls.add(TextEditingController(text: ''));
                    priceCtls.add(TextEditingController(text: '0'));
                  });
                },
                icon: const Icon(Icons.add, size: 16),
                label: Text(tr('Thêm bậc')),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...tiers.asMap().entries.map((entry) {
            final idx = entry.key;
            final tier = entry.value;
            if (isMobile) {
              return Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: SboxColors.slate50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SboxColors.slate200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(tr('Bậc ${idx + 1}'),
                            style: const TextStyle(
                                fontWeight: FontWeight.w600, fontSize: 13)),
                        const Spacer(),
                        if (tiers.length > 1)
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 18, color: Colors.red),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            onPressed: () {
                              setDlgState(() {
                                tiers.removeAt(idx);
                                minCtls.removeAt(idx);
                                maxCtls.removeAt(idx);
                                priceCtls.removeAt(idx);
                              });
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: minCtls[idx],
                            decoration: InputDecoration(
                                labelText: tr('Từ SL'),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 10)),
                            keyboardType: TextInputType.number,
                            style: const TextStyle(fontSize: 13),
                            onChanged: (v) =>
                                tier['minQuantity'] = int.tryParse(v) ?? 0,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: maxCtls[idx],
                            decoration: InputDecoration(
                                labelText: tr('Đến SL'),
                                hintText: tr('∞'),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 10)),
                            keyboardType: TextInputType.number,
                            style: const TextStyle(fontSize: 13),
                            onChanged: (v) => tier['maxQuantity'] =
                                v.isEmpty ? null : int.tryParse(v),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: priceCtls[idx],
                            decoration: InputDecoration(
                                labelText: tr('Đơn giá (đ)'),
                                border: OutlineInputBorder(),
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 10)),
                            keyboardType: TextInputType.number,
                            style: const TextStyle(fontSize: 13),
                            onChanged: (v) => tier['unitPrice'] =
                                double.tryParse(v) ?? 0,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 40,
                    child: Text(tr('Bậc ${idx + 1}'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w500,
                            fontSize: 13)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: minCtls[idx],
                      decoration: InputDecoration(
                          labelText: tr('Từ SL'),
                          border: OutlineInputBorder(),
                          isDense: true),
                      keyboardType: TextInputType.number,
                      onChanged: (v) =>
                          tier['minQuantity'] = int.tryParse(v) ?? 0,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: maxCtls[idx],
                      decoration: InputDecoration(
                          labelText: tr('Đến SL'),
                          hintText: tr('∞'),
                          border: OutlineInputBorder(),
                          isDense: true),
                      keyboardType: TextInputType.number,
                      onChanged: (v) => tier['maxQuantity'] =
                          v.isEmpty ? null : int.tryParse(v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: priceCtls[idx],
                      decoration: InputDecoration(
                          labelText: tr('Đơn giá (đ)'),
                          border: OutlineInputBorder(),
                          isDense: true),
                      keyboardType: TextInputType.number,
                      onChanged: (v) => tier['unitPrice'] =
                          double.tryParse(v) ?? 0,
                    ),
                  ),
                  if (tiers.length > 1)
                    IconButton(
                      icon: const Icon(Icons.remove_circle_outline,
                          size: 20, color: Colors.red),
                      onPressed: () {
                        setDlgState(() {
                          tiers.removeAt(idx);
                          minCtls.removeAt(idx);
                          maxCtls.removeAt(idx);
                          priceCtls.removeAt(idx);
                        });
                      },
                    ),
                ],
              ),
            );
          }),
        ],
      );
    }

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          if (isMobile) {
            return Dialog.fullscreen(
              child: Scaffold(
                appBar: AppBar(
                  title: Text(tr(isEdit ? 'Sửa sản phẩm' : 'Thêm sản phẩm')),
                  leading: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                  backgroundColor: SboxColors.isBoss ? SboxColors.bar : HrmPageChrome.primaryNavy,
                  foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                  actions: sboxBarActions([
                    BusyButton.text(
                      onPressed: () => onSave(ctx),
                      style: TextButton.styleFrom(
                          foregroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white,
                          disabledForegroundColor: SboxColors.isBoss ? SboxColors.onBar : Colors.white70),
                      child: Text(tr(isEdit ? 'Lưu' : 'Thêm')),
                    ),
                  ]),
                ),
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: buildFormContent(setDlgState),
                ),
              ),
            );
          }
          return ScrollableAlertDialog(
            title: Text(tr(isEdit ? 'Sửa sản phẩm' : 'Thêm sản phẩm')),
            content: SizedBox(
              width: 500,
              child: SingleChildScrollView(
                child: buildFormContent(setDlgState),
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(tr('Hủy'))),
              BusyButton(
                onPressed: () => onSave(ctx),
                child: Text(tr(isEdit ? 'Lưu' : 'Thêm')),
              ),
            ],
          );
        },
      ),
    );
  }

  void _confirmDeleteItem(Map<String, dynamic> item) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr('Xóa sản phẩm "${item['name']}"?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Hủy'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              child: Text(tr('Xóa'))),
        ],
      ),
    );
    if (confirm == true) {
      final res = await _apiService.deleteProductItem(item['id'].toString());
      if (!apiDone(res, failed: 'Không xóa được sản phẩm')) return;
      appNotification.showSuccess(title: 'Thành công', message: tr('Đã xóa sản phẩm'));
      _loadData();
    }
  }
}
