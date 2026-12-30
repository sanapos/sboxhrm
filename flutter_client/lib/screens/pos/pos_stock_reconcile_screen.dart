import 'package:flutter/material.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/page_top_actions.dart';

/// Đối soát kho: tồn tổng so với lô, seri, chi nhánh, giữ chỗ đơn nháp, thẻ kho cộng dồn, hàng cha ↔ biến thể.
/// Mỗi nhóm một khung mở rộng (đếm đủ, liệt kê theo trang). Tự xử lý được: «Sửa giữ chỗ», «Chốt chênh lệch thẻ kho»,
/// «Tính lại tồn hàng cha»; các nhóm còn lại xử lý bằng kiểm kê / phiếu.
class PosStockReconcileScreen extends StatefulWidget {
  const PosStockReconcileScreen({super.key});

  @override
  State<PosStockReconcileScreen> createState() => _PosStockReconcileScreenState();
}

class _KindInfo {
  const _KindInfo(this.icon, this.color);
  final IconData icon;
  final Color color;
}

class _PosStockReconcileScreenState extends State<PosStockReconcileScreen> {
  final _api = ApiService();
  bool _loading = true;
  bool _busy = false;
  String? _error;
  final Map<String, List<Map<String, dynamic>>> _items = {};
  final Map<String, bool> _loadingMore = {};
  Map<String, dynamic> _counts = {};
  String? _reservedNote;
  int _checked = 0;
  int _perKind = 200;

  static const _kinds = <String, _KindInfo>{
    'ledger': _KindInfo(Icons.receipt_long_outlined, SboxColors.slate600),
    'ledgervariant': _KindInfo(Icons.receipt_long_outlined, SboxColors.slate600),
    'variantsum': _KindInfo(Icons.call_split_rounded, SboxColors.brand600),
    'lot': _KindInfo(Icons.event_available_outlined, SboxColors.warning),
    'lotbranch': _KindInfo(Icons.account_tree_outlined, SboxColors.warning),
    'lotvariant': _KindInfo(Icons.event_note_outlined, SboxColors.warning),
    'serial': _KindInfo(Icons.qr_code_2_rounded, SboxColors.violet),
    'branch': _KindInfo(Icons.store_mall_directory_outlined, SboxColors.brand600),
    'branchneg': _KindInfo(Icons.remove_circle_outline, SboxColors.danger),
    'branchvariant': _KindInfo(Icons.call_split_rounded, SboxColors.brand600),
    'branchdup': _KindInfo(Icons.copy_all_rounded, SboxColors.danger),
    'reserved': _KindInfo(Icons.lock_clock_outlined, SboxColors.danger),
  };

  static String _label(String kind) => switch (kind) {
        'ledger' => tr('Thẻ kho ↔ tồn'),
        'ledgervariant' => tr('Thẻ kho biến thể ↔ tồn'),
        'variantsum' => tr('Hàng cha ≠ tổng biến thể'),
        'lot' => tr('Lô / HSD'),
        'lotbranch' => tr('Lô theo chi nhánh'),
        'lotvariant' => tr('Lô theo biến thể'),
        'serial' => tr('Seri'),
        'branch' => tr('Trụ sở âm'),
        'branchneg' => tr('Tồn chi nhánh âm'),
        'branchvariant' => tr('Chi nhánh: hàng cha ≠ biến thể'),
        'branchdup' => tr('Dòng tồn chi nhánh trùng'),
        'reserved' => tr('Giữ chỗ'),
        _ => kind,
      };

  static String _about(String kind) => switch (kind) {
        'ledger' => tr('Tổng các dòng thẻ kho khác tồn hiện tại — thường do dữ liệu cũ (nhập Excel, sửa tồn trước khi ghi đủ thẻ kho). Chỉ để biết, không ảnh hưởng tồn.'),
        'ledgervariant' => tr('Như trên nhưng theo từng biến thể (màu / size).'),
        'variantsum' => tr('Tồn hàng có biến thể phải bằng tổng tồn các biến thể đang bán.'),
        'lot' => tr('Tồn tổng khác tổng các lô còn hàng.'),
        'lotbranch' => tr('Tồn chi nhánh khác tổng lô của chi nhánh.'),
        'lotvariant' => tr('Tồn biến thể (toàn cửa hàng hoặc từng chi nhánh) khác tổng lô của biến thể.'),
        'serial' => tr('Tồn khác số seri đang trong kho.'),
        'branch' => tr('Tồn các chi nhánh + hàng đang chuyển vượt tồn tổng.'),
        'branchneg' => tr('Chi nhánh (hoặc biến thể ở trụ sở) đang âm tồn.'),
        'branchvariant' => tr('Tại chi nhánh, tồn hàng cha khác tổng tồn các biến thể.'),
        'branchdup' => tr('Một hàng có nhiều dòng tồn ở cùng chi nhánh (tồn chi nhánh = tổng các dòng).'),
        'reserved' => tr('Số giữ chỗ khác nhu cầu của các đơn nháp đang mở.'),
        _ => '',
      };

  @override
  void initState() {
    super.initState();
    _load();
  }

  int _count(String kind) => (_counts[kind] as num?)?.toInt() ?? 0;

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await _api.getPosStockReconcile();
    if (!mounted) return;
    if (r['isSuccess'] != true) {
      setState(() {
        _loading = false;
        _error = r['message']?.toString() ?? 'Không tải được đối soát';
      });
      return;
    }
    final d = Map<String, dynamic>.from(r['data'] as Map);
    setState(() {
      _loading = false;
      _items.clear();
      for (final x in (d['items'] as List? ?? const [])) {
        if (x is! Map) continue;
        final m = Map<String, dynamic>.from(x);
        (_items[m['kind']?.toString() ?? ''] ??= []).add(m);
      }
      _counts = Map<String, dynamic>.from((d['counts'] as Map?) ?? const {});
      _reservedNote = d['reservedNote']?.toString();
      _checked = (d['checkedProducts'] as num?)?.toInt() ?? 0;
      _perKind = (d['itemsPerKind'] as num?)?.toInt() ?? 200;
    });
  }

  Future<void> _loadMore(String kind) async {
    final have = _items[kind]?.length ?? 0;
    setState(() => _loadingMore[kind] = true);
    final r = await _api.getPosStockReconcileItems(kind, page: have ~/ _perKind + 1, pageSize: _perKind);
    if (!mounted) return;
    setState(() {
      _loadingMore[kind] = false;
      if (r['isSuccess'] == true && r['data'] is Map) {
        final list = _items[kind] ??= [];
        for (final x in ((r['data'] as Map)['items'] as List? ?? const [])) {
          if (x is Map) list.add(Map<String, dynamic>.from(x));
        }
      }
    });
    if (r['isSuccess'] != true) {
      NotificationOverlayManager()
          .showError(title: 'Đối soát kho', message: r['message']?.toString() ?? 'Kiểm tra kết nối rồi thử lại.');
    }
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(body)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Huỷ'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() call, String Function(Map d) done) async {
    setState(() => _busy = true);
    final r = await call();
    if (!mounted) return;
    setState(() => _busy = false);
    if (r['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
          title: 'Đối soát kho', message: done(r['data'] is Map ? r['data'] as Map : const {}));
      _load();
    } else {
      NotificationOverlayManager()
          .showError(title: 'Đối soát kho', message: r['message']?.toString() ?? 'Thao tác thất bại');
    }
  }

  Future<void> _fixReserved() async {
    if (!await _confirm(tr('Sửa giữ chỗ'),
        tr('Đặt lại số giữ chỗ của mọi hàng về đúng nhu cầu của các đơn nháp đang mở. Không đổi tồn kho.'), tr('Sửa'))) {
      return;
    }
    await _run(_api.fixPosReservedStock, (d) => tr('Đã sửa ${d['fixedCount'] ?? 0} hàng'));
  }

  /// [item] null = mọi hàng đang lệch.
  Future<void> _fixLedger(Map<String, dynamic>? item) async {
    final n = _count('ledger');
    final scope = item == null
        ? tr('Áp dụng cho mọi hàng đang lệch thẻ kho ($n hàng, kể cả biến thể).')
        : tr('Áp dụng cho «${item['productName']}» (mọi biến thể của hàng này).');
    final body = '$scope\n\n'
        '${tr('Thêm MỘT dòng «Điều chỉnh tồn» giá trị 0đ vào thẻ kho của mỗi hàng / biến thể đang lệch, bằng đúng phần chênh, để từ nay thẻ kho cộng dồn khớp tồn hiện tại. Dòng mới gắn trụ sở, mã bắt đầu bằng «CL».')}\n\n'
        '${tr('KHÔNG thay đổi: tồn kho, tồn từng chi nhánh, lô, seri, giá vốn, báo cáo lãi lỗ.')}\n\n'
        '${tr('Hàng có biến thể mà tồn hàng cha khác tổng biến thể chỉ được chốt phần biến thể — nên «Tính lại tồn hàng cha» trước.')}';
    if (!await _confirm(tr('Chốt chênh lệch thẻ kho'), body, tr('Chốt'))) return;
    await _run(
      () => item == null
          ? _api.fixPosStockLedger(all: true)
          : _api.fixPosStockLedger(productIds: [item['productId'].toString()]),
      (d) {
        final skipped = (d['skippedParent'] as num?)?.toInt() ?? 0;
        final msg = tr('Đã chốt ${d['fixedProducts'] ?? 0} hàng (${d['insertedRows'] ?? 0} dòng thẻ kho)');
        return skipped > 0
            ? '$msg · ${tr('$skipped hàng cha lệch tổng biến thể chưa chốt phần hàng cha')}'
            : msg;
      },
    );
  }

  Future<void> _fixVariantParent(Map<String, dynamic>? item) async {
    final scope = item == null
        ? tr('Áp dụng cho mọi hàng có tồn hàng cha khác tổng biến thể (${_count('variantsum')} hàng).')
        : tr('Áp dụng cho «${item['productName']}».');
    final body = '$scope\n\n'
        '${tr('Đặt tồn hàng cha = tổng tồn các biến thể đang bán (cách app vẫn tính sau mỗi lần bán / nhập). Thẻ kho thêm một dòng ghi chú số lượng 0 «cũ → mới».')}\n\n'
        '${tr('KHÔNG thay đổi: tồn từng biến thể, tổng thẻ kho, tồn đã lưu của các chi nhánh. Tồn trụ sở cấp hàng (tính từ tồn tổng) đổi theo.')}';
    if (!await _confirm(tr('Tính lại tồn hàng cha'), body, tr('Tính lại'))) return;
    await _run(
      () => item == null
          ? _api.fixPosVariantParentStock(all: true)
          : _api.fixPosVariantParentStock(productIds: [item['productId'].toString()]),
      (d) => tr('Đã tính lại ${d['fixedCount'] ?? 0} hàng'),
    );
  }

  String _q(dynamic v) {
    final n = v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
    return n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(2);
  }

  List<Widget> _groupActions(String kind) {
    if (_busy) return const [];
    switch (kind) {
      case 'reserved':
        return [
          FilledButton.tonalIcon(
            onPressed: _fixReserved,
            icon: const Icon(Icons.build_circle_outlined, size: 18),
            label: Text(tr('Sửa giữ chỗ')),
          ),
        ];
      case 'ledger':
      case 'ledgervariant':
        return [
          FilledButton.tonalIcon(
            onPressed: () => _fixLedger(null),
            icon: const Icon(Icons.fact_check_outlined, size: 18),
            label: Text(tr('Chốt chênh lệch thẻ kho (tất cả)')),
          ),
        ];
      case 'variantsum':
        return [
          FilledButton.tonalIcon(
            onPressed: () => _fixVariantParent(null),
            icon: const Icon(Icons.calculate_outlined, size: 18),
            label: Text(tr('Tính lại tồn hàng cha (tất cả)')),
          ),
        ];
    }
    return const [];
  }

  Widget? _rowAction(String kind, Map<String, dynamic> i) {
    if (_busy) return null;
    if (kind == 'ledger' || kind == 'ledgervariant') {
      return TextButton(onPressed: () => _fixLedger(i), child: Text(tr('Chốt')));
    }
    if (kind == 'variantsum') {
      return TextButton(onPressed: () => _fixVariantParent(i), child: Text(tr('Tính lại')));
    }
    return null;
  }

  Widget _group(String kind, _KindInfo info) {
    final count = _count(kind);
    final list = _items[kind] ?? const [];
    final actions = _groupActions(kind);
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12), side: const BorderSide(color: SboxColors.slate200)),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        leading: Icon(info.icon, color: info.color),
        title: Text('${_label(kind)} ($count)', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(_about(kind), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
        childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        children: [
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Align(alignment: Alignment.centerLeft, child: Wrap(spacing: 8, children: actions)),
            ),
          for (final i in list)
            ListTile(
              dense: true,
              title: Text(
                [
                  '${i['productName']}',
                  if (i['variantName'] != null) '${i['variantName']}',
                  if (i['branchName'] != null) '${i['branchName']}',
                ].join(' · '),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: Text(tr(
                  '${i['hint']}\nTồn ${_q(i['onHand'])} · so với ${_q(i['compared'])} · lệch ${_q(i['diff'])}')),
              isThreeLine: true,
              trailing: _rowAction(kind, i),
            ),
          if (list.length < count)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _loadingMore[kind] == true
                  ? const Center(child: Padding(padding: EdgeInsets.all(8), child: CircularProgressIndicator()))
                  : TextButton(
                      onPressed: () => _loadMore(kind),
                      child: Text(tr('Xem thêm (đang hiện ${list.length}/$count)')),
                    ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = _kinds.keys.fold<int>(0, (s, k) => s + _count(k));
    final ledgerOnly = _count('ledger') + _count('ledgervariant');
    final shown = _kinds.entries.where((e) => _count(e.key) > 0).toList();
    return Scaffold(
      backgroundColor: SboxColors.slate50,
      appBar: shellAwareAppBar(
        context,
        AppBar(
          title: Text(tr('Đối soát kho')),
          actions: [HrmTopBarAction(icon: Icons.refresh, label: 'Tải lại', onPressed: _load)],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(tr(_error!), style: const TextStyle(color: SboxColors.danger)))
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: (total == 0 ? SboxColors.success : SboxColors.warning).withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(children: [
                        Icon(total == 0 ? Icons.verified_rounded : Icons.rule_rounded,
                            color: total == 0 ? SboxColors.success : SboxColors.warning),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            tr(total == 0
                                ? 'Kho khớp: đã đối soát $_checked mặt hàng, không có chênh lệch.'
                                : 'Đã đối soát $_checked mặt hàng, có $total chênh lệch cần xem.'),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ]),
                    ),
                    if (ledgerOnly > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                            tr('Nhóm «Thẻ kho» chỉ để biết: dữ liệu cũ trước khi mọi thao tác ghi đủ thẻ kho sẽ lệch. «Chốt chênh lệch thẻ kho» làm thẻ kho khớp tồn mà không đổi tồn.'),
                            style: const TextStyle(color: SboxColors.slate500, fontSize: 12)),
                      ),
                    if (_reservedNote != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(tr('Chưa đối soát được giữ chỗ: $_reservedNote'),
                            style: const TextStyle(color: SboxColors.slate500, fontSize: 12)),
                      ),
                    if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
                    const SizedBox(height: 8),
                    if (shown.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(child: Text(tr('Không có chênh lệch'), style: const TextStyle(color: SboxColors.slate500))),
                      )
                    else
                      for (final e in shown) _group(e.key, e.value),
                  ],
                ),
    );
  }
}
