import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_tr.dart';
import '../../providers/auth_provider.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/store_role_helper.dart';
import '../../utils/vnd_thousands_input_formatter.dart';
import '../../widgets/sbox/sbox_basics.dart';
import '../../widgets/sbox/sbox_charts.dart';
import 'boss_load_error.dart';

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// Nguyên vật liệu không bán trên menu — không cần sửa giá / báo hết ở đây.
bool _isMaterial(Map<String, dynamic> p) {
  final t = '${p['productType'] ?? ''}'.toLowerCase();
  return t == 'material' || t == '3';
}

enum _QuickFilter { all, soldOut, stopped }

/// SBOX BOSS — «Giá & hết món nhanh»: tìm món, sửa giá bán tại chỗ, bật / tắt «hết món hôm nay», ngừng / mở lại kinh
/// doanh. Dùng API hàng hóa sẵn có — máy chủ kiểm quyền như màn Hàng hóa (sửa giá / ngừng bán: Sửa hàng hóa; báo hết
/// trong ngày: như nút khóa món ở màn bán). App chỉ làm mờ nút khi biết chắc không có quyền.
class BossQuickProductsScreen extends StatefulWidget {
  const BossQuickProductsScreen({super.key});

  @override
  State<BossQuickProductsScreen> createState() => _BossQuickProductsScreenState();
}

class _BossQuickProductsScreenState extends State<BossQuickProductsScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _items = const [];
  int _total = 0;
  bool _loading = true;
  String? _error;
  int _seq = 0;
  _QuickFilter _filter = _QuickFilter.all;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onSearch(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await ApiService().getPosProducts(
      search: _search.text,
      includeInactive: true,
      pageSize: 100,
      // Lọc ở máy chủ: cửa hàng hơn 100 món vẫn thấy đủ món hết / ngừng bán (trước chỉ lọc trong 100 món đầu).
      sellState: switch (_filter) {
        _QuickFilter.all => null,
        _QuickFilter.soldOut => 'soldOutToday',
        _QuickFilter.stopped => 'stopped',
      },
    );
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      final d = r['data'];
      if (r['isSuccess'] == true && d is Map) {
        _items = [
          for (final p in (d['items'] as List? ?? const []))
            if (p is Map && !_isMaterial(Map<String, dynamic>.from(p))) Map<String, dynamic>.from(p),
        ];
        _total = (d['total'] as num?)?.toInt() ?? _items.length;
      } else {
        _error = r['message']?.toString() ?? 'Không tải được hàng hóa';
      }
    });
  }

  void _toast(String m) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(tr(m))));

  void _replace(String id, Map<String, dynamic> Function(Map<String, dynamic>) f) {
    setState(() {
      _items = [for (final p in _items) '${p['id']}' == id ? f(Map<String, dynamic>.from(p)) : p];
    });
  }

  Future<void> _run(String id, Future<Map<String, dynamic>> Function() call, void Function(Map<String, dynamic> r) ok,
      String done) async {
    if (_busy.contains(id)) return;
    setState(() => _busy.add(id));
    final r = await call();
    if (!mounted) return;
    setState(() => _busy.remove(id));
    if (r['isSuccess'] == true) {
      ok(r);
      _toast(done);
    } else {
      _toast(r['message']?.toString() ?? 'Không lưu được — kiểm tra quyền hoặc kết nối');
    }
  }

  Future<void> _editPrice(Map<String, dynamic> p) async {
    final id = '${p['id']}';
    final ctrl = TextEditingController(text: SboxFmt.number(_n(p['basePrice'])));
    final price = await showDialog<double>(
      context: context,
      builder: (ctx) {
        void submit() {
          final v = double.tryParse(ctrl.text.replaceAll(RegExp(r'[^\d]'), ''));
          if (v != null) Navigator.pop(ctx, v);
        }

        return AlertDialog(
          title: Text(tr('Giá bán')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${p['name'] ?? ''}', style: SboxType.bodyStrong()),
            if (p['hasVariants'] == true || (p['variantCount'] is num && (p['variantCount'] as num) > 0))
              Padding(
                padding: const EdgeInsets.only(top: SboxSpace.xs),
                child: Text(tr('Món có biến thể (size / màu): giá từng biến thể sửa trong Hàng hóa.'),
                    style: SboxType.captionStyle()),
              ),
            const SizedBox(height: SboxSpace.md),
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [VndThousandsInputFormatter()],
              decoration: InputDecoration(suffixText: '₫', labelText: tr('Giá bán mới')),
              onSubmitted: (_) => submit(),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            FilledButton(onPressed: submit, child: Text(tr('Lưu'))),
          ],
        );
      },
    );
    ctrl.dispose();
    if (price == null || !mounted || price == _n(p['basePrice'])) return;
    await _run(id, () => ApiService().patchPosProductQuick(id, basePrice: price),
        (_) => _replace(id, (m) => m..['basePrice'] = price), 'Đã đổi giá ${SboxFmt.money(price)}');
  }

  Future<void> _setSoldOut(Map<String, dynamic> p, bool soldOut) async {
    final id = '${p['id']}';
    await _run(
      id,
      () => ApiService().patchPosProductDailySoldOut(id, soldOut: soldOut),
      (r) {
        final d = r['data'];
        final locked = d is Map && d['isDailySoldOut'] is bool ? d['isDailySoldOut'] as bool : soldOut;
        _replace(id, (m) => m..['isDailySoldOut'] = locked);
      },
      soldOut ? 'Đã báo hết món hôm nay' : 'Đã mở bán lại',
    );
  }

  Future<void> _setActive(Map<String, dynamic> p, bool active) async {
    final id = '${p['id']}';
    if (!active) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Ngừng bán món này?')),
          content: Text(tr('«${p['name'] ?? ''}» sẽ ẩn khỏi menu bán trên mọi máy cho tới khi mở bán lại. Chỉ hết trong hôm nay thì dùng «Hết hôm nay».')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Ngừng bán'))),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    await _run(
      id,
      () => ApiService().patchPosProductSellingStatus(id, isDirectSale: p['isDirectSale'] != false, isActive: active),
      (_) => _replace(id, (m) => m..['isActive'] = active),
      active ? 'Đã mở bán lại' : 'Đã ngừng bán',
    );
  }

  @override
  Widget build(BuildContext context) {
    final perm = context.watch<PermissionProvider>();
    final role = context.watch<AuthProvider>().user?.role;
    final manager = StoreRoleHelper.isManagerOrAbove(role);
    final canEdit = manager || perm.canEdit('PosProducts');
    final canSoldOut = manager || perm.canEdit('PosSell') || perm.canCreate('PosSell');
    final shown = switch (_filter) {
      _QuickFilter.all => _items,
      _QuickFilter.soldOut => _items.where((p) => p['isDailySoldOut'] == true).toList(),
      _QuickFilter.stopped => _items.where((p) => p['isActive'] == false).toList(),
    };
    return Scaffold(
      backgroundColor: SboxColors.page,
      appBar: AppBar(
        backgroundColor: SboxColors.bar,
        foregroundColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.white,
        title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(tr('Giá & hết món nhanh'))),
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(SboxSpace.lg, SboxSpace.md, SboxSpace.lg, SboxSpace.xs),
          child: TextField(
            controller: _search,
            onChanged: _onSearch,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: tr('Tìm tên, mã món…'),
              prefixIcon: const Icon(Icons.search_rounded),
              isDense: true,
              filled: true,
              fillColor: SboxColors.surface,
              border: const OutlineInputBorder(borderRadius: SboxRadius.mdAll, borderSide: BorderSide.none),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: tr('Xóa'),
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        _search.clear();
                        _load();
                      },
                    ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: SboxSpace.lg, vertical: SboxSpace.xs),
          child: Row(children: [
            for (final f in _QuickFilter.values) ...[
              ChoiceChip(
                label: Text(tr(switch (f) {
                  _QuickFilter.all => 'Tất cả',
                  _QuickFilter.soldOut => 'Hết hôm nay',
                  _QuickFilter.stopped => 'Ngừng bán',
                })),
                selected: _filter == f,
                onSelected: (_) {
                  if (_filter == f) return;
                  setState(() => _filter = f);
                  _load();
                },
              ),
              const SizedBox(width: SboxSpace.sm),
            ],
          ]),
        ),
        Expanded(
          child: _error != null
              ? BossLoadError(title: 'Không tải được hàng hóa', message: _error, onRetry: _load)
              : _loading && _items.isEmpty
                  ? const SboxLoading()
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: shown.isEmpty
                          ? ListView(children: const [
                              SizedBox(height: SboxSpace.xl),
                              SboxEmptyState(icon: Icons.search_off_rounded, title: 'Không có món nào'),
                            ])
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(SboxSpace.lg, SboxSpace.xs, SboxSpace.lg, SboxSpace.xl),
                              itemCount: shown.length + (_total > _items.length ? 1 : 0),
                              separatorBuilder: (_, __) => const SizedBox(height: SboxSpace.sm),
                              itemBuilder: (_, i) {
                                if (i >= shown.length) {
                                  return Padding(
                                    padding: const EdgeInsets.all(SboxSpace.sm),
                                    child: Text(
                                      tr('Đang hiện ${_items.length}/$_total món — gõ tên để tìm món khác'),
                                      textAlign: TextAlign.center,
                                      style: SboxType.captionStyle(),
                                    ),
                                  );
                                }
                                final p = shown[i];
                                return _QuickRow(
                                  product: p,
                                  busy: _busy.contains('${p['id']}'),
                                  canEdit: canEdit,
                                  canSoldOut: canSoldOut,
                                  onPrice: () => _editPrice(p),
                                  onSoldOut: (v) => _setSoldOut(p, v),
                                  onActive: (v) => _setActive(p, v),
                                );
                              },
                            ),
                    ),
        ),
      ]),
    );
  }
}

class _QuickRow extends StatelessWidget {
  const _QuickRow({
    required this.product,
    required this.busy,
    required this.canEdit,
    required this.canSoldOut,
    required this.onPrice,
    required this.onSoldOut,
    required this.onActive,
  });

  final Map<String, dynamic> product;
  final bool busy;
  final bool canEdit;
  final bool canSoldOut;
  final VoidCallback onPrice;
  final ValueChanged<bool> onSoldOut;
  final ValueChanged<bool> onActive;

  @override
  Widget build(BuildContext context) {
    final p = product;
    final active = p['isActive'] != false;
    final soldOut = p['isDailySoldOut'] == true;
    final code = '${p['productCode'] ?? ''}';
    final cat = '${p['categoryName'] ?? ''}';
    return SboxCard(
      padding: const EdgeInsets.fromLTRB(SboxSpace.md, SboxSpace.sm, SboxSpace.xs, SboxSpace.sm),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              '${p['name'] ?? ''}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: SboxType.bodyStrong(active ? SboxColors.text : SboxColors.textMuted),
            ),
            Text(
              [if (code.isNotEmpty) code, if (cat.isNotEmpty) cat].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SboxType.captionStyle(),
            ),
            const SizedBox(height: SboxSpace.xs),
            Wrap(spacing: SboxSpace.xs, runSpacing: SboxSpace.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
              // Giá: chạm để sửa tại chỗ.
              InkWell(
                borderRadius: SboxRadius.mdAll,
                onTap: canEdit && !busy ? onPrice : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: SboxSpace.sm, vertical: SboxSpace.xxs),
                  decoration: const BoxDecoration(color: SboxColors.brand50, borderRadius: SboxRadius.mdAll),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(SboxFmt.money(_n(p['basePrice'])),
                        style: SboxType.moneyStyle(size: SboxType.body, c: SboxColors.brand700)),
                    if (canEdit) ...[
                      const SizedBox(width: SboxSpace.xs),
                      const Icon(Icons.edit_rounded, size: 14, color: SboxColors.brand600),
                    ],
                  ]),
                ),
              ),
              if (!active) const SboxStatusChip(label: 'Ngừng bán', tone: SboxTone.neutral),
              if (active && soldOut) const SboxStatusChip(label: 'Hết hôm nay', tone: SboxTone.danger),
            ]),
          ]),
        ),
        if (busy)
          const Padding(
            padding: EdgeInsets.all(SboxSpace.md),
            child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else ...[
          if (active)
            Column(mainAxisSize: MainAxisSize.min, children: [
              Switch(
                value: soldOut,
                onChanged: canSoldOut ? onSoldOut : null,
              ),
              Text(tr('Hết hôm nay'), style: SboxType.captionStyle()),
            ]),
          PopupMenuButton<String>(
            tooltip: tr('Thêm'),
            enabled: canEdit,
            onSelected: (v) {
              if (v == 'price') onPrice();
              if (v == 'stop') onActive(false);
              if (v == 'resume') onActive(true);
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'price', child: Text(tr('Sửa giá bán'))),
              if (active)
                PopupMenuItem(value: 'stop', child: Text(tr('Ngừng bán')))
              else
                PopupMenuItem(value: 'resume', child: Text(tr('Mở bán lại'))),
            ],
          ),
        ],
      ]),
    );
  }
}
