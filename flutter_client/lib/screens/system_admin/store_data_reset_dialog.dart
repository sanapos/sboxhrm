import 'dart:async';

import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/widgets/app_responsive_dialog.dart';

import '../../services/api_service.dart';
import 'system_admin_helpers.dart';

/// Xóa sạch dữ liệu một cửa hàng nhưng giữ cửa hàng, gói, license, tài khoản quản trị (SuperAdmin).
/// Bắt buộc xem trước rồi gõ đúng mã cửa hàng mới bật được nút xóa. Máy chủ chạy nền, dialog hỏi lại tiến độ.
/// Trả về true khi đã xóa xong.
Future<bool> showStoreDataResetDialog(
    BuildContext context, ApiService api, Map<String, dynamic> store) async {
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _StoreDataResetDialog(api: api, store: store),
  );
  return ok == true;
}

class _StoreDataResetDialog extends StatefulWidget {
  final ApiService api;
  final Map<String, dynamic> store;

  const _StoreDataResetDialog({required this.api, required this.store});

  @override
  State<_StoreDataResetDialog> createState() => _StoreDataResetDialogState();
}

class _StoreDataResetDialogState extends State<_StoreDataResetDialog> {
  static const _labels = <String, String>{
    'PosSaleOrders': 'Đơn bán',
    'PosSaleOrderLines': 'Dòng hàng trong đơn bán',
    'PosProducts': 'Hàng hóa',
    'PosProductCategories': 'Nhóm hàng',
    'PosBarcodeCatalog': 'Mã vạch',
    'PosCustomers': 'Khách hàng',
    'PosSuppliers': 'Nhà cung cấp',
    'PosStockReceipts': 'Phiếu nhập kho',
    'PosStockTransactions': 'Biến động kho',
    'PosBranchStocks': 'Tồn kho theo chi nhánh',
    'PosDebtLedgerEntries': 'Sổ công nợ',
    'PosCashierShifts': 'Ca thu ngân',
    'PosVouchers': 'Voucher',
    'PosPromotions': 'Khuyến mãi',
    'CashTransactions': 'Phiếu thu chi',
    'Employees': 'Nhân viên',
    'AspNetUsers': 'Tài khoản nhân viên',
    'AttendanceLogs': 'Dữ liệu chấm công',
    'Shifts': 'Ca làm',
    'WorkSchedules': 'Lịch làm việc',
    'Payslips': 'Phiếu lương',
    'Leaves': 'Đơn nghỉ phép',
    'Notifications': 'Thông báo',
    'WorkTasks': 'Công việc',
    'RolePermissions': 'Phân quyền vai trò',
    'Branches': 'Chi nhánh',
    'Departments': 'Phòng ban',
    'Devices': 'Máy chấm công',
  };

  final _codeCtrl = TextEditingController();
  bool _keepSettings = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _preview; // kết quả xem trước, ứng với [_previewKeep]
  bool? _previewKeep;
  Map<String, dynamic>? _done;
  int _elapsed = 0;
  Timer? _ticker;

  String get _storeId => widget.store['id']?.toString() ?? '';
  String get _storeCode => widget.store['code']?.toString() ?? '';
  String get _storeName => widget.store['name']?.toString() ?? 'N/A';

  bool get _previewValid => _preview != null && _previewKeep == _keepSettings;
  bool get _codeOk =>
      _codeCtrl.text.trim().toLowerCase() == _storeCode.toLowerCase() &&
      _storeCode.isNotEmpty;

  @override
  void dispose() {
    _ticker?.cancel();
    _codeCtrl.dispose();
    super.dispose();
  }

  /// Bắt đầu việc trên máy chủ rồi hỏi lại 2 giây/lần tới khi xong.
  Future<Map<String, dynamic>?> _runJob({required bool preview}) async {
    setState(() {
      _busy = true;
      _error = null;
      _elapsed = 0;
    });
    _ticker?.cancel();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _elapsed++);
    });
    try {
      var res = await widget.api.startStoreDataReset(_storeId,
          keepSettings: _keepSettings,
          preview: preview,
          confirmStoreCode: preview ? null : _codeCtrl.text.trim());
      if (res['isSuccess'] != true) {
        _error = _msg(res);
        return null;
      }
      var job = res['data'] as Map<String, dynamic>?;
      while (mounted && job != null && job['status'] == 'running') {
        await Future.delayed(const Duration(seconds: 2));
        res = await widget.api.getStoreDataResetJob(_storeId, job['id'].toString());
        if (res['isSuccess'] != true) {
          // Mất mạng tạm thời: hỏi tiếp, máy chủ vẫn chạy.
          if (res['statusCode'] == 404) {
            _error = _msg(res);
            return null;
          }
          continue;
        }
        job = res['data'] as Map<String, dynamic>?;
      }
      if (job == null) return null;
      if (job['status'] != 'done') {
        _error = job['error']?.toString() ?? tr('Không rõ lỗi');
        return null;
      }
      return job['result'] as Map<String, dynamic>?;
    } finally {
      _ticker?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  String _msg(Map<String, dynamic> res) {
    final m = res['message'] ?? res['errors'];
    if (m is List && m.isNotEmpty) return m.join('\n');
    return m?.toString() ?? tr('Không gọi được máy chủ');
  }

  Future<void> _doPreview() async {
    final keep = _keepSettings;
    final r = await _runJob(preview: true);
    if (!mounted) return;
    setState(() {
      _preview = r;
      _previewKeep = r == null ? null : keep;
    });
  }

  Future<void> _doReset() async {
    final r = await _runJob(preview: false);
    if (!mounted || r == null) return;
    setState(() => _done = r);
  }

  String _fmt(num n) {
    final s = n.toInt().toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write('.');
      b.write(s[i]);
    }
    return b.toString();
  }

  Widget _counts(Map<String, dynamic> r) {
    final tables = (r['tables'] as List? ?? const [])
        .whereType<Map>()
        .where((t) => (t['deleted'] ?? 0) > 0)
        .toList();
    final named = tables.where((t) => _labels.containsKey(t['table'])).toList();
    final others = tables.length - named.length;
    final otherRows = tables
        .where((t) => !_labels.containsKey(t['table']))
        .fold<num>(0, (a, t) => a + (t['deleted'] ?? 0));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
          tr('Tổng: ${_fmt(r['totalDeleted'] ?? 0)} dòng trong ${tables.length} bảng. Giữ ${r['keptAccounts'] ?? 0} tài khoản quản trị.'),
          style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      for (final t in named.take(14))
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Row(children: [
            Expanded(child: Text(tr(_labels[t['table']]!))),
            Text(_fmt(t['deleted'] ?? 0)),
          ]),
        ),
      if (others > 0)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(tr('+ $others bảng khác: ${_fmt(otherRows)} dòng'),
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
        ),
    ]);
  }

  Widget _box(Color c, List<Widget> children) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: c.withValues(alpha: 0.3)),
        ),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: children),
      );

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final done = _done;
    return ScrollableAlertDialog(
      title: Row(children: [
        Icon(Icons.cleaning_services, color: AdminHelpers.danger, size: 24),
        const SizedBox(width: 8),
        Expanded(child: Text(tr('Xóa sạch dữ liệu — giữ cửa hàng'))),
      ]),
      content: SizedBox(
        width: w < 600 ? w - 32 : 460,
        child: done != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _box(AdminHelpers.success, [
                    Text(tr('Đã xóa xong dữ liệu của "$_storeName".'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(tr('Mọi máy và tài khoản của cửa hàng đã bị đăng xuất, đăng nhập lại sẽ thấy dữ liệu trống.')),
                  ]),
                  const SizedBox(height: 12),
                  _counts(done),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('Cửa hàng "$_storeName" (mã $_storeCode).')),
                  const SizedBox(height: 10),
                  _box(AdminHelpers.success, [
                    Text(tr('Luôn giữ lại:'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(tr('• Cửa hàng, gói dịch vụ, hạn dùng, license')),
                    Text(tr('• Tài khoản chủ cửa hàng và tài khoản vai Admin')),
                    Text(tr('• Thiết bị đã cấp phép, lượt thông báo đã mua')),
                  ]),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _keepSettings,
                    onChanged: _busy
                        ? null
                        : (v) => setState(() => _keepSettings = v),
                    title: Text(tr('Giữ thiết lập')),
                    subtitle: Text(_keepSettings
                        ? tr('Giữ chi nhánh, phòng ban, phân quyền, ca mẫu, máy in, mẫu in, thanh toán, hóa đơn điện tử, sơ đồ bàn, máy chấm công, tài khoản ngân hàng.')
                        : tr('Xóa cả thiết lập, dựng lại mẫu như lúc mới đăng ký.')),
                  ),
                  _box(AdminHelpers.danger, [
                    Text(tr('Sẽ xóa vĩnh viễn, không khôi phục được:'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 4),
                    Text(tr('• Hàng hóa, kho, đơn bán, khách hàng, nhà cung cấp, công nợ, thu chi')),
                    Text(tr('• Nhân viên và tài khoản nhân viên, chấm công, lương, nghỉ phép, công việc')),
                    Text(tr('• Đơn bán offline chưa đồng bộ trên máy POS sẽ mất')),
                  ]),
                  const SizedBox(height: 12),
                  if (_previewValid) ...[
                    _counts(_preview!),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _codeCtrl,
                      enabled: !_busy,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: tr('Gõ mã cửa hàng "$_storeCode" để xác nhận'),
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ],
                  if (_busy) ...[
                    const SizedBox(height: 12),
                    Row(children: [
                      const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(tr('Đang chạy trên máy chủ… $_elapsed giây'))),
                    ]),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(_error!, style: TextStyle(color: AdminHelpers.danger)),
                  ],
                ],
              ),
      ),
      actions: done != null
          ? [
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(tr('Đóng'))),
            ]
          : [
              TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context, false),
                  child: Text(tr('Hủy'))),
              if (!_previewValid)
                FilledButton.icon(
                  onPressed: _busy ? null : _doPreview,
                  icon: const Icon(Icons.search, size: 16),
                  label: Text(tr('Xem trước số dòng')),
                )
              else
                FilledButton.icon(
                  onPressed: _busy || !_codeOk ? null : _doReset,
                  icon: const Icon(Icons.delete_sweep, size: 16),
                  label: Text(tr('Xóa sạch dữ liệu')),
                  style: ElevatedButton.styleFrom(
                      backgroundColor: AdminHelpers.danger),
                ),
            ],
    );
  }
}
