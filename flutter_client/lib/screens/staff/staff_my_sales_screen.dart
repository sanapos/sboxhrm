import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_basics.dart';
import '../../widgets/sbox/sbox_charts.dart';

double _n(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

enum _Period { today, week, month, lastMonth }

/// App SBOX Nhân Viên — «Doanh số & hoa hồng của tôi»: doanh số bán, số đơn, hoa hồng theo kỳ của CHÍNH nhân viên
/// (`GET api/pos/reports/staff-commission/me` — máy chủ chỉ trả dữ liệu của hồ sơ gắn với tài khoản).
class StaffMySalesScreen extends StatefulWidget {
  const StaffMySalesScreen({super.key});

  @override
  State<StaffMySalesScreen> createState() => _StaffMySalesScreenState();
}

class _StaffMySalesScreenState extends State<StaffMySalesScreen> {
  _Period _period = _Period.month;
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime, DateTime) _range() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return switch (_period) {
      _Period.today => (today, today),
      _Period.week => (today.subtract(const Duration(days: 6)), today),
      _Period.month => (DateTime(now.year, now.month, 1), today),
      _Period.lastMonth => (DateTime(now.year, now.month - 1, 1), DateTime(now.year, now.month, 0)),
    };
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    final (from, to) = _range();
    final r = await ApiService().getMyStaffCommission(from: from, to: to);
    if (!mounted || seq != _seq) return;
    setState(() {
      _loading = false;
      if (r['isSuccess'] == true && r['data'] is Map) {
        _data = Map<String, dynamic>.from(r['data'] as Map);
      } else {
        _error = r['message']?.toString() ?? 'Không tải được doanh số';
      }
    });
  }

  static String _label(_Period p) => switch (p) {
        _Period.today => 'Hôm nay',
        _Period.week => '7 ngày',
        _Period.month => 'Tháng này',
        _Period.lastMonth => 'Tháng trước',
      };

  static String _dm(String ymd) {
    final d = DateTime.tryParse(ymd);
    return d == null ? ymd : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(SboxSpace.lg, SboxSpace.md, SboxSpace.lg, SboxSpace.xl),
        children: [
          Wrap(spacing: SboxSpace.sm, runSpacing: SboxSpace.xs, children: [
            for (final p in _Period.values)
              ChoiceChip(
                label: Text(tr(_label(p))),
                selected: _period == p,
                onSelected: (_) {
                  if (_period == p) return;
                  _period = p;
                  _load();
                },
              ),
          ]),
          // Đổi kỳ khi đang hiện số kỳ cũ: báo đang tải.
          SizedBox(
            height: SboxSpace.md,
            child: _loading && d != null
                ? const Align(alignment: Alignment.center, child: LinearProgressIndicator(minHeight: 2))
                : null,
          ),
          if (_error != null)
            SboxEmptyState(
              icon: Icons.cloud_off_rounded,
              title: 'Không tải được doanh số',
              message: _error,
              action: SboxButton(label: 'Thử lại', onPressed: _load),
            )
          else if (_loading && d == null)
            const Padding(padding: EdgeInsets.only(top: SboxSpace.xl), child: SboxLoading())
          else if (d != null && d['linked'] == false)
            SboxEmptyState(
              icon: Icons.badge_outlined,
              title: tr('${d['message'] ?? 'Tài khoản chưa gắn hồ sơ nhân viên'}'),
              message: 'Nhờ quản lý gắn tài khoản này với hồ sơ nhân viên để xem doanh số và hoa hồng của bạn.',
            )
          else if (d != null) ...[
            Row(children: [
              Expanded(
                child: SboxMetricCard(
                  label: 'Doanh số bán',
                  value: SboxFmt.compact(_n(d['revenue'])),
                  delta: '${SboxFmt.number(_n(d['orderCount']))} ${tr('đơn')}',
                  icon: Icons.point_of_sale_rounded,
                  tone: SboxTone.brand,
                ),
              ),
              const SizedBox(width: SboxSpace.md),
              Expanded(
                child: SboxMetricCard(
                  label: 'Hoa hồng',
                  value: SboxFmt.compact(_n(d['commission'])),
                  delta: '${tr('Tính trên')} ${SboxFmt.compact(_n(d['commissionRevenue']))}',
                  icon: Icons.savings_rounded,
                  tone: SboxTone.success,
                ),
              ),
            ]),
            if (_n(d['refund']) > 0)
              Padding(
                padding: const EdgeInsets.only(top: SboxSpace.sm),
                child: Text(
                  tr('Đã trừ ${SboxFmt.money(_n(d['refund']))} khách trả hàng'),
                  style: SboxType.captionStyle(),
                ),
              ),
            const SizedBox(height: SboxSpace.md),
            _byDay(d),
            const SizedBox(height: SboxSpace.md),
            _byProduct(d),
            const SizedBox(height: SboxSpace.sm),
            Text(
              tr('Doanh số tính theo đơn bạn là người bán; hoa hồng theo cài đặt hoa hồng của từng món.'),
              style: SboxType.captionStyle(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _byDay(Map<String, dynamic> d) {
    final rows = [for (final r in (d['byDay'] as List? ?? const [])) if (r is Map) r];
    return SboxCard(
      title: 'Theo ngày',
      padding: EdgeInsets.zero,
      child: rows.isEmpty
          ? const SboxEmptyState(icon: Icons.receipt_long_outlined, title: 'Chưa có đơn trong kỳ')
          : Column(children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                ListTile(
                  dense: true,
                  title: Text(_dm('${rows[i]['date']}'), style: SboxType.bodyStrong()),
                  subtitle: Text('${SboxFmt.number(_n(rows[i]['orderCount']))} ${tr('đơn')} · '
                      '${tr('Doanh số')} ${SboxFmt.money(_n(rows[i]['revenue']))}'),
                  trailing: Text(SboxFmt.money(_n(rows[i]['commission'])),
                      style: SboxType.moneyStyle(c: SboxColors.successText)),
                ),
              ],
            ]),
    );
  }

  Widget _byProduct(Map<String, dynamic> d) {
    final rows = [for (final r in (d['byProduct'] as List? ?? const [])) if (r is Map) r];
    if (rows.isEmpty) return const SizedBox.shrink();
    return SboxCard(
      title: 'Hoa hồng theo món',
      padding: EdgeInsets.zero,
      child: Column(children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          ListTile(
            dense: true,
            title: Text('${rows[i]['productName'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${tr('SL')} ${SboxFmt.qty(_n(rows[i]['qty']))} · ${SboxFmt.money(_n(rows[i]['revenue']))}'),
            trailing: Text(SboxFmt.money(_n(rows[i]['commission'])),
                style: SboxType.moneyStyle(c: SboxColors.successText)),
          ),
        ],
      ]),
    );
  }
}
