import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';
import 'package:intl/intl.dart';
import '../../services/api_service.dart';
import '../../widgets/api_action.dart';
import '../../widgets/notification_overlay.dart';
import 'system_admin_helpers.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_ui.dart';

class KeyPromotionsTab extends StatefulWidget {
  const KeyPromotionsTab({super.key});

  @override
  State<KeyPromotionsTab> createState() => KeyPromotionsTabState();
}

class KeyPromotionsTabState extends State<KeyPromotionsTab> {
  final ApiService _apiService = ApiService();
  List<Map<String, dynamic>> _promotions = [];
  List<Map<String, dynamic>> _packages = [];
  bool _isLoading = false;

  List<Map<String, dynamic>> get promotions => _promotions;

  @override
  void initState() {
    super.initState();
    loadData();
  }

  Future<void> loadData() async {
    setState(() => _isLoading = true);
    try {
      final results = await Future.wait([
        _apiService.getKeyPromotions(),
        _apiService.getServicePackages(),
      ]);
      if (!mounted) return;
      if (results[0]['isSuccess'] == true) {
        _promotions = List<Map<String, dynamic>>.from(results[0]['data'] ?? []);
      }
      if (results[1]['isSuccess'] == true) {
        _packages = List<Map<String, dynamic>>.from(results[1]['data'] ?? []);
      }
    } catch (e) {
      debugPrint('KeyPromotionsTab error: $e');
    }
    if (mounted) setState(() => _isLoading = false);
  }

  String _fmtDate(String? s) {
    if (s == null) return '—';
    final d = DateTime.tryParse(s);
    return d == null ? s : DateFormat('dd/MM/yyyy').format(d);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Center(child: CircularProgressIndicator());

    return Column(
      children: [
        _buildToolbar(),
        Expanded(
          child: _promotions.isEmpty
              ? AdminHelpers.emptyState(
                  Icons.card_giftcard, 'Chưa có chương trình kích hoạt nào')
              : MediaQuery.of(context).size.width < 600
                  ? ListView.builder(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      itemCount: _promotions.length,
                      itemBuilder: (_, i) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: SboxColors.slate200),
                            boxShadow: [
                              BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.05),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2))
                            ],
                          ),
                          child: _buildPromoDeckItem(_promotions[i]),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      itemCount: _promotions.length,
                      itemBuilder: (ctx, i) =>
                          _buildPromotionCard(_promotions[i]),
                    ),
        ),
      ],
    );
  }

  Widget _buildToolbar() {
    final active = _promotions.where((p) => p['isActive'] == true).length;
    final pad = SboxSpace.pagePadding(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, pad, pad, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SboxPageHeader(
          title: 'Khuyến mãi key',
          subtitle: 'Chương trình ưu đãi khi cửa hàng kích hoạt key theo gói',
          actions: [
            SboxButton(
                label: 'Tạo CT mới',
                icon: Icons.add_rounded,
                onPressed: () => _showCreateEditDialog(null)),
          ],
        ),
        const SizedBox(height: SboxSpace.md),
        Wrap(spacing: 8, runSpacing: 6, children: [
          AdminHelpers.countBadge(
              'Tổng CT', _promotions.length, AdminHelpers.info),
          AdminHelpers.countBadge(
              'Đang hoạt động', active, AdminHelpers.success),
        ]),
      ]),
    );
  }

  Widget _buildPromoDeckItem(Map<String, dynamic> promo) {
    final isActive = promo['isActive'] == true;
    final name = promo['name']?.toString() ?? '';
    final pkg = promo['servicePackageName']?.toString() ?? '';
    final endDate = DateTime.tryParse(promo['endDate'] ?? '');
    final isExpired = endDate != null && endDate.isBefore(DateTime.now());

    return InkWell(
      onTap: () => _showCreateEditDialog(promo),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
                color: SboxColors.isBoss ? Colors.amber : Colors.amber.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10)),
            child:
                const Icon(Icons.card_giftcard, color: SboxColors.isBoss ? Colors.white : Colors.amber, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(trLabel(name),
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              const SizedBox(height: 2),
              Text(
                  tr([
                    pkg,
                    if (endDate != null)
                      '\u0110\u1ebfn ${endDate.day}/${endDate.month}/${endDate.year}'
                  ].join(' \u00b7 ')),
                  style:
                      const TextStyle(color: SboxColors.slate500, fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
                color: isExpired
                    ? Colors.red.withValues(alpha: 0.1)
                    : isActive
                        ? SboxColors.okSwatch.withValues(alpha: 0.1)
                        : SboxColors.slate500.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10)),
            child: Text(
                tr(isExpired
                    ? 'H\u1ebft h\u1ea1n'
                    : isActive
                        ? 'H\u0110'
                        : 'T\u1eaft'),
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: isExpired
                        ? Colors.red
                        : isActive
                            ? SboxColors.okSwatch
                            : SboxColors.slate500)),
          ),
        ]),
      ),
    );
  }

  Widget _buildPromotionCard(Map<String, dynamic> promo) {
    final isActive = promo['isActive'] == true;
    final endDate = DateTime.tryParse(promo['endDate'] ?? '');
    final isExpired = endDate != null && endDate.isBefore(DateTime.now());

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: SboxColors.isBoss ? SboxColors.iconBox : AdminHelpers.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.card_giftcard,
                      color: SboxColors.isBoss ? SboxColors.iconOnBox : AdminHelpers.primary, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(trLabel(promo['name'] ?? ''),
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 16)),
                      const SizedBox(height: 2),
                      Text(tr('Gói: ${promo['servicePackageName'] ?? 'N/A'}'),
                          style: TextStyle(
                              color: SboxColors.slate600, fontSize: 13)),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: isExpired
                        ? Colors.red.withValues(alpha: 0.1)
                        : isActive
                            ? SboxColors.okSwatch.withValues(alpha: 0.1)
                            : SboxColors.slate500.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    tr(isExpired
                        ? 'Hết hạn'
                        : isActive
                            ? 'Hoạt động'
                            : 'Tắt'),
                    style: TextStyle(
                      color: isExpired
                          ? Colors.red
                          : isActive
                              ? SboxColors.okSwatch
                              : SboxColors.slate500,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                PopupMenuButton<String>(
                  onSelected: (v) {
                    if (v == 'edit') _showCreateEditDialog(promo);
                    if (v == 'delete') _confirmDelete(promo);
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Text(tr('Chỉnh sửa'))),
                    PopupMenuItem(
                        value: 'delete',
                        child: Text(tr('Xóa'),
                            style: TextStyle(color: Colors.red))),
                  ],
                ),
              ],
            ),
            const Divider(height: 32),
            Row(
              children: [
                _infoChip(Icons.calendar_today, 'Từ',
                    _fmtDate(promo['startDate']?.toString())),
                const SizedBox(width: 16),
                _infoChip(
                    Icons.event, 'Đến', _fmtDate(promo['endDate']?.toString())),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                _bonusChip('1 key', promo['bonus1Key']),
                _bonusChip('2 keys', promo['bonus2Keys']),
                _bonusChip('3 keys', promo['bonus3Keys']),
                _bonusChip('4 keys', promo['bonus4Keys']),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoChip(IconData icon, String label, String value) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: SboxColors.slate600),
        const SizedBox(width: 4),
        Text(tr('$label: '),
            style: TextStyle(color: SboxColors.slate600, fontSize: 13)),
        Text(tr(value),
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
      ],
    );
  }

  Widget _bonusChip(String label, dynamic days) {
    final d = days is int ? days : int.tryParse(days?.toString() ?? '') ?? 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: d > 0
            ? AdminHelpers.primary.withValues(alpha: 0.08)
            : SboxColors.slate500.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: d > 0
              ? AdminHelpers.primary.withValues(alpha: 0.3)
              : SboxColors.slate500.withValues(alpha: 0.3),
        ),
      ),
      child: Text(tr('$label: +$d ngày'),
          style: TextStyle(
            color: d > 0 ? AdminHelpers.primary : SboxColors.slate500,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          )),
    );
  }

  void _confirmDelete(Map<String, dynamic> promo) {
    showDialog(
      context: context,
      builder: (ctx) => ScrollableAlertDialog(
        title: Text(tr('Xác nhận xóa')),
        content: Text(tr(
            'Bạn có chắc muốn xóa chương trình "${promo['name']}"?')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              final res =
                  await _apiService.deleteKeyPromotion(promo['id'].toString());
              if (!apiDone(res, failed: 'Không xóa được chương trình khuyến mãi') || !mounted) return;
              loadData();
              NotificationOverlayManager().showSuccess(
                  title: 'Thành công', message: tr('Đã xóa chương trình'));
            },
            child: Text(tr('Xóa'), style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }

  void _showCreateEditDialog(Map<String, dynamic>? promo) {
    final isEdit = promo != null;
    final nameCtrl = TextEditingController(text: promo?['name'] ?? '');
    final bonus1Ctrl =
        TextEditingController(text: (promo?['bonus1Key'] ?? 0).toString());
    final bonus2Ctrl =
        TextEditingController(text: (promo?['bonus2Keys'] ?? 0).toString());
    final bonus3Ctrl =
        TextEditingController(text: (promo?['bonus3Keys'] ?? 0).toString());
    final bonus4Ctrl =
        TextEditingController(text: (promo?['bonus4Keys'] ?? 0).toString());

    String? selectedPackageId = promo?['servicePackageId']?.toString();
    DateTime startDate =
        DateTime.tryParse(promo?['startDate'] ?? '')?.toLocal() ??
            DateTime.now();
    DateTime endDate = DateTime.tryParse(promo?['endDate'] ?? '')?.toLocal() ??
        DateTime.now().add(const Duration(days: 30));

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => ScrollableAlertDialog(
          title: Text(tr(isEdit ? 'Sửa chương trình' : 'Tạo chương trình mới')),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(
                      labelText: tr('Tên chương trình'),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: selectedPackageId,
                    decoration: InputDecoration(
                      labelText: tr('Gói dịch vụ'),
                      border: OutlineInputBorder(),
                    ),
                    items: _packages
                        .map((p) => DropdownMenuItem<String>(
                              value: p['id']?.toString(),
                              child: Text(trLabel(p['name'] ?? '')),
                            ))
                        .toList(),
                    onChanged: (v) => setDlg(() => selectedPackageId = v),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            final d = await showDatePicker(
                              context: ctx,
                              initialDate: startDate,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2030),
                            );
                            if (d != null) setDlg(() => startDate = d);
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: tr('Ngày bắt đầu'),
                              border: OutlineInputBorder(),
                              suffixIcon: Icon(Icons.calendar_today, size: 18),
                            ),
                            child: Text(
                                tr(DateFormat('dd/MM/yyyy').format(startDate))),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            final d = await showDatePicker(
                              context: ctx,
                              initialDate: endDate,
                              firstDate: DateTime(2020),
                              lastDate: DateTime(2030),
                            );
                            if (d != null) setDlg(() => endDate = d);
                          },
                          child: InputDecorator(
                            decoration: InputDecoration(
                              labelText: tr('Ngày kết thúc'),
                              border: OutlineInputBorder(),
                              suffixIcon: Icon(Icons.event, size: 18),
                            ),
                            child: Text(
                                tr(DateFormat('dd/MM/yyyy').format(endDate))),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(tr('Số ngày thưởng theo số key kích hoạt:'),
                        style: TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: bonus1Ctrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('1 key'),
                            border: OutlineInputBorder(),
                            suffixText: tr('ngày'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: bonus2Ctrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('2 keys'),
                            border: OutlineInputBorder(),
                            suffixText: tr('ngày'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: bonus3Ctrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('3 keys'),
                            border: OutlineInputBorder(),
                            suffixText: tr('ngày'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: bonus4Ctrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: tr('4 keys'),
                            border: OutlineInputBorder(),
                            suffixText: tr('ngày'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: () async {
                if (nameCtrl.text.isEmpty || selectedPackageId == null) {
                  NotificationOverlayManager().showWarning(
                      title: 'Khuyến mãi chưa đủ thông tin',
                      message: 'Nhập tên chương trình và chọn gói dịch vụ.');
                  return;
                }
                final data = {
                  'name': nameCtrl.text,
                  'servicePackageId': selectedPackageId,
                  'startDate': startDate.toIso8601String(),
                  'endDate': endDate.toIso8601String(),
                  'bonus1Key': int.tryParse(bonus1Ctrl.text) ?? 0,
                  'bonus2Keys': int.tryParse(bonus2Ctrl.text) ?? 0,
                  'bonus3Keys': int.tryParse(bonus3Ctrl.text) ?? 0,
                  'bonus4Keys': int.tryParse(bonus4Ctrl.text) ?? 0,
                };
                final res = isEdit
                    ? await _apiService.updateKeyPromotion(
                        promo['id'].toString(), data)
                    : await _apiService.createKeyPromotion(data);
                if (res['isSuccess'] == true) {
                  if (ctx.mounted) Navigator.pop(ctx);
                  loadData();
                } else {
                  if (mounted) {
                    NotificationOverlayManager().showError(
                        title: 'Không lưu được khuyến mãi key', message: res['message'] ?? 'Kiểm tra kết nối rồi thử lại.');
                  }
                }
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: AdminHelpers.primary,
                foregroundColor: Colors.white,
              ),
              child: Text(tr(isEdit ? 'Cập nhật' : 'Tạo mới')),
            ),
          ],
        ),
      ),
    );
  }
}
