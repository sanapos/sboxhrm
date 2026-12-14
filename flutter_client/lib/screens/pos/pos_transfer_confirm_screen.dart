import 'dart:async';
import '../../widgets/hrm_page_chrome.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../config/sbox_app_variant.dart';
import '../../models/pos_sell_industry.dart' show parsePosApiUtc;
import '../../services/api_service.dart';
import '../../utils/pos_payment_gateway_listener.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../theme/sbox_tokens.dart';
import '../../widgets/sbox/sbox_basics.dart';
/// Danh sách đơn chờ / đã xác nhận chuyển khoản (Tingee webhook).
class PosTransferConfirmScreen extends StatefulWidget {
  const PosTransferConfirmScreen({super.key});

  @override
  State<PosTransferConfirmScreen> createState() =>
      _PosTransferConfirmScreenState();
}

class _PosTransferConfirmScreenState extends State<PosTransferConfirmScreen>
    with SingleTickerProviderStateMixin {
  final _api = PosPaymentGatewayApi(ApiService());
  final _money = NumberFormat('#,###', 'vi_VN');
  late TabController _tabs;
  bool _loading = true;
  Map<String, dynamic>? _credits;
  List<Map<String, dynamic>> _waiting = const [];
  List<Map<String, dynamic>> _confirmed = const [];

  void _onPaymentConfirmed(Map<String, dynamic> _) => unawaited(_reload());

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    PosPaymentGatewayListener.instance.addListener(_onPaymentConfirmed);
    unawaited(_reload());
  }

  @override
  void dispose() {
    PosPaymentGatewayListener.instance.removeListener(_onPaymentConfirmed);
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final credits = await _api.getCredits();
    final waiting = await _api.listIntents(status: 'Waiting');
    final confirmed = await _api.listIntents(status: 'Confirmed');
    if (!mounted) return;
    setState(() {
      _credits = credits;
      _waiting = waiting;
      _confirmed = confirmed;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final remain = (_credits?['remainingCount'] as num?)?.toInt() ?? 0;
    return Scaffold(
      appBar: shellAwareAppBar(context, AppBar(
        title: Text(tr('Xác nhận chuyển khoản')),
        backgroundColor: SboxColors.appBarBg(Colors.white),
        surfaceTintColor: Colors.white,
        elevation: 0.5,
        foregroundColor: SboxColors.appBarFg(SboxColors.text),
        bottom: sboxBarTabs(TabBar(
          controller: _tabs,
          indicatorColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.primary,
          labelColor: SboxColors.isBoss ? SboxColors.onBar : SboxColors.primary,
          unselectedLabelColor: SboxColors.isBoss ? SboxColors.textSecondary : SboxColors.textMuted,
          tabs: [
            Tab(text: tr('Chờ CK (${_waiting.length})')),
            Tab(text: tr('Đã xác nhận (${_confirmed.length})')),
          ],
        )),
        actions: [
          if (!SboxAppVariant.iosStoreApp) Padding(
            padding: const EdgeInsets.only(right: 12),
            // «TB» = lượt thông báo chuyển khoản (Tingee): thêm chuông + giữ để xem tên đầy đủ.
            child: Center(
              child: Tooltip(
                message: tr('Kho lượt thông báo CK (Sbox)'),
                child: Chip(
                avatar: const Icon(Icons.notifications_active_outlined, size: 18),
                label: Text(tr('Còn $remain lượt TB')),
                backgroundColor: remain <= 10
                    ? Colors.orange.shade100
                    : SboxColors.okSwatch.shade100,
              ),
              ),
            ),
          ),
          IconButton(
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      )),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : TabBarView(
              controller: _tabs,
              children: [
                _listPane(_waiting, waiting: true),
                _listPane(_confirmed, waiting: false),
              ],
            ),
    );
  }

  Widget _listPane(List<Map<String, dynamic>> rows, {required bool waiting}) {
    if (rows.isEmpty) {
      // Cùng kiểu màn trống với các danh sách POS khác (biểu tượng + chữ, giữa màn).
      return SboxEmptyState(
        icon: Icons.account_balance_outlined,
        title: waiting ? 'Không có đơn chờ xác nhận' : 'Chưa có đơn đã xác nhận',
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView.separated(
        padding: const EdgeInsets.all(12),
        itemCount: rows.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final r = rows[i];
          final orderNo = (r['orderNo'] ?? r['externalOrderId'] ?? '').toString();
          final amount = (r['amountExpected'] as num?)?.toDouble() ?? 0;
          final table = (r['tableName'] ?? '').toString();
          final confirmedAt = parsePosApiUtc(r['confirmedAt']?.toString())?.toLocal();
          return Card(
            child: ListTile(
              title: Text(tr(orderNo.isEmpty ? '—' : orderNo),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(tr([
                if (table.isNotEmpty) table,
                '${_money.format(amount)} đ',
                if (confirmedAt != null)
                  DateFormat('HH:mm dd/MM').format(confirmedAt),
              ].join(' · '))),
              trailing: waiting
                  ? const Icon(Icons.hourglass_top, color: Colors.orange)
                  : const Icon(Icons.check_circle, color: SboxColors.okSwatch),
            ),
          );
        },
      ),
    );
  }
}
