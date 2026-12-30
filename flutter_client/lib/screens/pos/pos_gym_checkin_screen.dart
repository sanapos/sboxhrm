import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_tr.dart';
import '../../providers/permission_provider.dart';
import '../../services/api_service.dart';
import '../../services/signalr_service.dart';
import '../../utils/file_saver.dart';
import '../../utils/navigation_notifier.dart';
import '../../utils/pos_kiot_time_range.dart';
import '../../widgets/hrm_page_chrome.dart';
import '../../widgets/notification_overlay.dart';
import '../../widgets/pos/pos_gym_trainer.dart';
import '../../widgets/pos/pos_list_filters.dart';
import '../../widgets/reports/report_drill_sheet.dart';
import '../../widgets/sbox/sbox_ui.dart';
import '../../theme/sbox_tokens.dart';

/// Gym: hội viên check-in bằng máy chấm công (vân tay / khuôn mặt / thẻ) hoặc tại quầy.
/// Tách biệt chấm công nhân viên — PIN hội viên = số điện thoại bỏ số 0 đầu (không có SĐT di động → 9xxxxxxx),
/// lượt quét ghi vào lượt tập, trừ 1 buổi / ngày (thẻ thời gian chỉ kiểm tra hạn).
/// Máy ở cửa bật «Máy chủ mở cửa»: thẻ còn hạn → máy chủ gửi lệnh mở; hết hạn → không mở, máy hiện thông báo,
/// màn này báo ngay (âm báo + cảnh báo).
///
/// 3 tab: Lượt tập (theo ngày) · Hội viên trên máy (đăng ký khách lên máy, lấy vân tay / khuôn mặt)
/// · Báo cáo buổi tập (theo kỳ, theo từng hội viên, xuất Excel).
class PosGymCheckInScreen extends StatefulWidget {
  const PosGymCheckInScreen({super.key, this.onSellPackage});

  /// Mở từ màn Bán hàng: «Bán / gia hạn gói» → quay về màn bán với khách đã chọn ({id, name}).
  final void Function(Map<String, dynamic> customer)? onSellPackage;

  /// Số màn check-in đang mở — màn Bán hàng không báo trùng cảnh báo quét thẻ khi màn này đang hiện.
  static int openCount = 0;

  @override
  State<PosGymCheckInScreen> createState() => _PosGymCheckInScreenState();
}

class _PosGymCheckInScreenState extends State<PosGymCheckInScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);

  @override
  void initState() {
    super.initState();
    PosGymCheckInScreen.openCount++;
  }

  @override
  void dispose() {
    PosGymCheckInScreen.openCount--;
    _tabs.dispose();
    super.dispose();
  }

  /// Mở từ menu (không qua màn Bán hàng): «Bán / gia hạn gói» → sang Bán hàng, chọn sẵn khách.
  /// Trước đây nút này ẩn — lễ tân phải tự sang Bán hàng tìm lại khách.
  void _sellFromMenu(Map<String, dynamic> customer) {
    final id = '${customer['id'] ?? ''}';
    if (id.isEmpty) return;
    NavigationNotifier.pendingSellCustomerId.value = id;
    NavigationNotifier.navigateToModule.value = 'PosSell';
  }

  @override
  Widget build(BuildContext context) {
    // Trong khung chính thanh trên đã ghi tiêu đề + nút quay về — chỉ giữ hàng tab.
    final hideTitle = HrmPageChrome.hideInPageTitle(context);
    return Scaffold(
      backgroundColor: SboxColors.page,
      appBar: hideTitle
          ? null
          : AppBar(
              title: Text(tr('Check-in hội viên')),
              backgroundColor: SboxColors.appBarBg(Colors.white),
              surfaceTintColor: Colors.white,
              foregroundColor: SboxColors.appBarFg(SboxColors.text),
              elevation: 0.5,
            ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.white,
            child: TabBar(
              controller: _tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: SboxColors.brand700,
              unselectedLabelColor: SboxColors.slate600,
              indicatorColor: SboxColors.brand600,
              labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              unselectedLabelStyle: const TextStyle(fontWeight: FontWeight.w500, fontSize: 14),
              tabs: [
                Tab(icon: const Icon(Icons.how_to_reg_outlined, size: 18), iconMargin: EdgeInsets.zero,
                    height: 52, text: tr('Lượt tập')),
                Tab(icon: const Icon(Icons.fingerprint, size: 18), iconMargin: EdgeInsets.zero,
                    height: 52, text: tr('Hội viên trên máy')),
                Tab(icon: const Icon(Icons.bar_chart_rounded, size: 18), iconMargin: EdgeInsets.zero,
                    height: 52, text: tr('Báo cáo buổi tập')),
              ],
            ),
          ),
          const Divider(height: 1, color: SboxColors.slate200),
          Expanded(
            child: TabBarView(
              controller: _tabs,
              children: [
                _VisitsTab(onGoMembers: () => _tabs.animateTo(1), onSellPackage: widget.onSellPackage ?? _sellFromMenu),
                const _MembersTab(),
                const _ReportTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Dùng chung ───────────────────────────────────────────────────────────────

final _hm = DateFormat('HH:mm');
final _dmy = DateFormat('dd/MM/yyyy');
final _dm = DateFormat('dd/MM');

DateTime? _date(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  final d = DateTime.tryParse(s);
  if (d == null) return null;
  // API trả giờ UTC (có thể thiếu «Z») → đổi giờ máy.
  if (!d.isUtc && !RegExp(r'([zZ]|[+-]\d\d:?\d\d)$').hasMatch(s) && s.contains('T')) {
    return DateTime.utc(d.year, d.month, d.day, d.hour, d.minute, d.second).toLocal();
  }
  return d.toLocal();
}

String _duration(int minutes) {
  if (minutes < 60) return '$minutes phút';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h giờ' : '$h giờ $m phút';
}

/// Lượt quá giờ này chưa quét ra = quên quét ra (khớp GymVisitRules.MaxOpenVisit ở máy chủ).
const _maxOpenVisit = Duration(hours: 4);

/// Đang trong phòng: chưa ra, không bị từ chối ở cửa và vào chưa quá 4 giờ — khớp số máy chủ đếm.
bool _insideNow(Map v) {
  if (v['checkOutAt'] != null || v['denied'] == true) return false;
  final inAt = _date(v['checkInAt']);
  return inAt != null && DateTime.now().difference(inAt) < _maxOpenVisit;
}

/// Chưa quét ra quá 4 giờ (hoặc máy chủ đã ghi «Quên quét ra»).
bool _forgotCheckout(Map v) {
  if (v['denied'] == true) return false;
  if ('${v['note'] ?? ''}'.contains('Quên quét ra')) return true;
  return v['checkOutAt'] == null && !_insideNow(v);
}

/// Lý do thẻ không hợp lệ theo trạng thái lượt.
String _invalidReason(String? status) => switch (status) {
      'Expired' => 'Thẻ / gói đã hết hạn',
      'OutOfSessions' => 'Gói đã hết buổi',
      'Frozen' => 'Thẻ đang bảo lưu',
      'OutOfHours' => 'Ngoài khung giờ tập',
      _ => 'Khách chưa có thẻ / gói tập',
    };

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// Nhãn nút chọn ngày — ngắn để không bị cắt trên điện thoại.
String _dayLabel(DateTime d) {
  final now = DateTime.now();
  if (_sameDay(d, now)) return 'Hôm nay';
  if (_sameDay(d, now.subtract(const Duration(days: 1)))) return 'Hôm qua';
  return '${trWeekday(d.weekday)} ${_dm.format(d)}';
}

/// "Thẻ tháng · HSD 20/10/2026" / "Gói 10 buổi · còn 3 · HSD …" / "Chưa có thẻ / gói".
String _packageText(Map m) {
  final name = m['packageName']?.toString();
  if (name == null || name.isEmpty) return tr('Chưa có thẻ / gói');
  final exp = _date(m['expiresAt']);
  final remain = (m['remainingSessions'] as num?)?.toInt();
  final parts = <String>[name];
  if (m['unlimited'] != true && remain != null) parts.add(tr('còn $remain buổi'));
  if (exp != null) parts.add(tr('HSD ${_dmy.format(exp)}'));
  final frozen = _date(m['frozenUntil']);
  if (frozen != null) parts.add(tr('bảo lưu đến ${_dmy.format(frozen)}'));
  final hours = (m['accessHours'] ?? '').toString();
  if (hours.isNotEmpty) parts.add(tr('giờ tập $hours'));
  return parts.join(' · ');
}

/// Thẻ / gói còn dùng được (không bảo lưu, còn hạn, còn buổi) của khách.
Future<List<Map<String, dynamic>>> _usableBalances(ApiService api, String customerId) async {
  final res = await api.getGymCustomerBalances(customerId);
  if (res['isSuccess'] != true || res['data'] is! List) return const [];
  return [
    for (final e in res['data'] as List)
      if (e is Map && e['status'] == 'Active') Map<String, dynamic>.from(e),
  ];
}

/// Chọn thẻ / gói tính cho lượt tập (khách có thẻ tháng + gói PT: hôm nay tập với PT → chọn gói PT).
Future<Map<String, dynamic>?> _pickBalance(BuildContext context, List<Map<String, dynamic>> options,
    {required String title, String? subtitle}) {
  String line(Map b) {
    final exp = _date(b['expiresAt']);
    return [
      b['unlimited'] == true ? 'Không giới hạn buổi' : 'Còn ${b['remainingSessions']}/${b['totalSessions']} buổi',
      if (exp != null) 'HSD ${_dmy.format(exp)}',
      if ('${b['accessHours'] ?? ''}'.isNotEmpty) 'giờ ${b['accessHours']}',
    ].join(' · ');
  }

  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(tr(title)),
      children: [
        if (subtitle != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(tr(subtitle), style: const TextStyle(fontSize: 13, color: SboxColors.slate600)),
          ),
        for (final b in options)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, b),
            child: Row(children: [
              Icon(b['unlimited'] == true ? Icons.card_membership : Icons.sports_gymnastics,
                  color: SboxColors.brand700),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(trLabel('${b['packageName'] ?? ''}'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(tr(line(b)), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
                ]),
              ),
            ]),
          ),
      ],
    ),
  );
}

/// «★★★☆☆ Kỹ thuật tốt…» — đánh giá sau buổi PT đã ghi cho lượt (null nếu chưa đánh giá).
Widget? _reviewLine(Map v) {
  final r = (v['reviewRating'] as num?)?.toInt();
  final note = '${v['reviewNote'] ?? ''}';
  if (r == null && note.isEmpty) return null;
  return Text.rich(
    TextSpan(children: [
      if (r != null)
        TextSpan(
          text: '${'★' * r.clamp(0, 5)}${'☆' * (5 - r.clamp(0, 5))} ',
          style: const TextStyle(color: Color(0xFFF59E0B), fontWeight: FontWeight.w700),
        ),
      TextSpan(text: tr(note)),
    ]),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: const TextStyle(fontSize: 12.5, color: SboxColors.slate700),
  );
}

bool _packageWarn(Map m) {
  if (m['frozenUntil'] != null) return true;
  final exp = _date(m['expiresAt']);
  final remain = (m['remainingSessions'] as num?)?.toInt();
  if ((m['packageName'] ?? '').toString().isEmpty) return true;
  if (exp != null && exp.difference(DateTime.now()).inDays < 7) return true;
  return m['unlimited'] != true && remain != null && remain <= 2;
}

/// Trạng thái lượt tập do máy / quầy ghi.
(String, SboxTone) _visitStatus(Map v) {
  final inside = _insideNow(v);
  if (v['denied'] == true) return ('Không cho vào', SboxTone.danger);
  if (v['status'] == 'Ok' && _forgotCheckout(v)) return ('Quên quét ra', SboxTone.warning);
  return switch (v['status']?.toString()) {
    'NoPackage' => ('Chưa có thẻ / gói', SboxTone.danger),
    'Expired' => ('Thẻ hết hạn', SboxTone.danger),
    'OutOfSessions' => ('Hết buổi', SboxTone.danger),
    'Frozen' => ('Đang bảo lưu', SboxTone.warning),
    'OutOfHours' => ('Ngoài khung giờ', SboxTone.danger),
    _ => inside ? ('Đang tập', SboxTone.success) : ('Đã về', SboxTone.neutral),
  };
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, this.tone, {this.icon});
  final String text;
  final SboxTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: tone.bg, borderRadius: BorderRadius.circular(20)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 12, color: tone.fg), const SizedBox(width: 3)],
          Text(tr(text),
              maxLines: 1,
              softWrap: false,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tone.fg)),
        ]),
      );
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.onTap, this.borderColor});
  final Widget child;
  final VoidCallback? onTap;
  final Color? borderColor;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor ?? SboxColors.slate200),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(padding: const EdgeInsets.fromLTRB(12, 10, 12, 10), child: child),
          ),
        ),
      );
}

/// Ô số liệu bấm được để lọc danh sách.
class _StatTile extends StatelessWidget {
  const _StatTile({required this.label, required this.value, required this.tone, this.selected = false, this.onTap});
  final String label;
  final String value;
  final SboxTone tone;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? tone.fg : SboxColors.slate200, width: selected ? 1.6 : 1),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
              const SizedBox(height: 2),
              Text(value,
                  maxLines: 1,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: tone.fg)),
            ]),
          ),
        ),
      );
}

/// Lưới ô số liệu: 2 cột điện thoại, 4 cột màn rộng — ô bằng nhau.
class _StatGrid extends StatelessWidget {
  const _StatGrid(this.children);
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth < 520 ? 2 : children.length;
        const gap = 8.0;
        final w = (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [for (final ch in children) SizedBox(width: w, child: ch)],
        );
      });
}

Widget _emptyBox({required IconData icon, required String title, required String text, List<Widget> actions = const []}) =>
    Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SboxColors.slate200),
      ),
      child: Column(children: [
        Icon(icon, size: 36, color: SboxColors.brand500),
        const SizedBox(height: 8),
        Text(tr(title), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
        const SizedBox(height: 6),
        Text(tr(text), textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.slate600, height: 1.4)),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: actions),
        ],
      ]),
    );

// ── Chọn / tạo khách hàng ────────────────────────────────────────────────────

Future<Map<String, dynamic>?> _pickCustomer(BuildContext context, {String title = 'Chọn hội viên'}) {
  return showDialog<Map<String, dynamic>>(context: context, builder: (_) => _CustomerPickerDialog(title: title));
}

class _CustomerPickerDialog extends StatefulWidget {
  const _CustomerPickerDialog({required this.title});
  final String title;

  @override
  State<_CustomerPickerDialog> createState() => _CustomerPickerDialogState();
}

class _CustomerPickerDialogState extends State<_CustomerPickerDialog> {
  final _api = ApiService();
  final _searchCtrl = TextEditingController();
  List<Map<String, dynamic>> _items = [];
  bool _loading = false;
  Timer? _debounce;
  bool _creating = false;
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _search('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _search(String q) async {
    setState(() => _loading = true);
    final res = await _api.getPosCustomers(search: q, pageSize: 30);
    if (!mounted) return;
    final data = res['data'];
    setState(() {
      _loading = false;
      _items = data is Map
          ? ((data['items'] as List?) ?? []).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
          : [];
    });
  }

  Future<void> _createCustomer() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      NotificationOverlayManager().showWarning(title: 'Thiếu tên', message: tr('Nhập tên hội viên'));
      return;
    }
    setState(() => _saving = true);
    final res = await _api.createPosCustomer({
      'name': name,
      if (_phoneCtrl.text.trim().isNotEmpty) 'phone': _phoneCtrl.text.trim(),
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (res['isSuccess'] == true && res['data'] is Map) {
      Navigator.pop(context, Map<String, dynamic>.from(res['data'] as Map));
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không tạo được khách', message: res['message']?.toString() ?? '');
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.sizeOf(context).height * 0.7;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 460, maxHeight: maxH.clamp(320, 560)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                Expanded(
                  child: Text(tr(_creating ? 'Thêm khách mới' : widget.title),
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                  tooltip: tr('Đóng'),
                ),
              ]),
              const SizedBox(height: 6),
              if (_creating) ...[
                TextField(
                  controller: _nameCtrl,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  decoration: InputDecoration(labelText: tr('Tên hội viên *'), isDense: true, border: const OutlineInputBorder()),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _phoneCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(labelText: tr('Số điện thoại'), isDense: true, border: const OutlineInputBorder()),
                ),
                const SizedBox(height: 8),
                Text(tr('Khách được lưu vào danh sách khách hàng POS — bán thẻ / gói tập cho khách ở màn Bán hàng.'),
                    style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
                const Spacer(),
                Row(children: [
                  TextButton(onPressed: () => setState(() => _creating = false), child: Text(tr('Quay lại tìm'))),
                  const Spacer(),
                  FilledButton(
                    onPressed: _saving ? null : _createCustomer,
                    child: Text(tr(_saving ? 'Đang lưu…' : 'Lưu & chọn')),
                  ),
                ]),
              ] else ...[
                TextField(
                  controller: _searchCtrl,
                  autofocus: true,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: tr('Tên hoặc số điện thoại'),
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (v) {
                    _debounce?.cancel();
                    _debounce = Timer(const Duration(milliseconds: 350), () => _search(v));
                  },
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () => setState(() {
                      _creating = true;
                      final q = _searchCtrl.text.trim();
                      if (RegExp(r'^[0-9 +]+$').hasMatch(q)) {
                        _phoneCtrl.text = q;
                      } else {
                        _nameCtrl.text = q;
                      }
                    }),
                    icon: const Icon(Icons.person_add_alt_1, size: 18),
                    label: Text(tr('Khách mới (chưa có trong danh sách)')),
                  ),
                ),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : _items.isEmpty
                          ? Center(child: Text(tr('Không tìm thấy khách'), style: const TextStyle(color: SboxColors.slate600)))
                          : ListView.separated(
                              itemCount: _items.length,
                              separatorBuilder: (_, __) => const Divider(height: 1, color: SboxColors.slate100),
                              itemBuilder: (_, i) {
                                final c = _items[i];
                                return ListTile(
                                  dense: true,
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                                  leading: const CircleAvatar(
                                    radius: 16,
                                    backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand50,
                                    child: Icon(Icons.person_outline, size: 18, color: SboxColors.isBoss ? SboxColors.gold : SboxColors.brand700),
                                  ),
                                  title: Text(c['name']?.toString() ?? '',
                                      maxLines: 2, overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                      [c['phone'], c['customerCode']]
                                          .where((x) => (x ?? '').toString().isNotEmpty)
                                          .join(' · '),
                                      maxLines: 1, overflow: TextOverflow.ellipsis),
                                  onTap: () => Navigator.pop(context, c),
                                );
                              },
                            ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ── Lịch sử tập của một hội viên ─────────────────────────────────────────────

/// Lịch sử tập (lượt vào – ra, đánh giá PT) — dùng ở màn PT «Khách của tôi».
Future<void> showGymMemberHistory(BuildContext context, {required String customerId, required String name}) =>
    _showMemberHistory(context, customerId: customerId, name: name);

Future<void> _showMemberHistory(BuildContext context,
    {required String customerId, required String name, DateTime? from, DateTime? to}) {
  final now = DateTime.now();
  final f = from ?? DateTime(now.year, now.month, now.day).subtract(const Duration(days: 89));
  final t = to ?? now;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => _MemberHistory(customerId: customerId, name: name, from: f, to: t, scroll: scroll),
    ),
  );
}

class _MemberHistory extends StatefulWidget {
  const _MemberHistory({required this.customerId, required this.name, required this.from, required this.to, required this.scroll});
  final String customerId;
  final String name;
  final DateTime from;
  final DateTime to;
  final ScrollController scroll;

  @override
  State<_MemberHistory> createState() => _MemberHistoryState();
}

class _MemberHistoryState extends State<_MemberHistory> {
  List<Map> _items = [];
  bool _loading = true;
  String? _error;

  /// Bấm ô số → lọc danh sách lượt ngay bên dưới: all / entered (đã vào) / warn (cần kiểm tra).
  String _only = 'all';

  void _drillDays(List<Map> entered) {
    final byDay = <DateTime, List<Map>>{};
    for (final v in entered) {
      final d = _date(v['checkInAt']);
      if (d == null) continue;
      byDay.putIfAbsent(DateTime(d.year, d.month, d.day), () => []).add(v);
    }
    final days = byDay.keys.toList()..sort((a, b) => b.compareTo(a));
    showReportDrillSheet(
      context,
      title: 'Số ngày tập',
      subtitle: widget.name,
      note: 'Mỗi ngày có ít nhất một lượt vào được tính 1 ngày (lượt bị từ chối ở cửa không tính).',
      emptyText: 'Chưa có ngày tập',
      rows: [
        for (final d in days)
          ReportDrillRow(
            title: '${trWeekday(d.weekday)} ${_dmy.format(d)}',
            subtitle: byDay[d]!
                .map((v) => _date(v['checkInAt']))
                .whereType<DateTime>()
                .map(_hm.format)
                .join(', '),
            trailing: '${byDay[d]!.length} lượt',
            icon: Icons.event_available_outlined,
          ),
      ],
    );
  }

  void _drillAvg() {
    final rows = _items.where((v) => ((v['durationMinutes'] as num?)?.toInt() ?? 0) > 0).toList();
    final sum = rows.fold<int>(0, (s, v) => s + (v['durationMinutes'] as num).toInt());
    showReportDrillSheet(
      context,
      title: 'TB mỗi lượt',
      subtitle: widget.name,
      note: rows.isEmpty
          ? null
          : 'TB = tổng thời gian ÷ số lượt có giờ ra = ${_duration(sum)} ÷ ${rows.length} = '
              '${_duration((sum / rows.length).round())}. Lượt chưa quẹt ra không tính.',
      emptyText: 'Chưa có lượt có giờ ra',
      rows: [
        for (final v in rows)
          () {
            final inAt = _date(v['checkInAt']);
            final outAt = _date(v['checkOutAt']);
            return ReportDrillRow(
              title: inAt == null ? '—' : '${trWeekday(inAt.weekday)} ${_dmy.format(inAt)}',
              subtitle: '${inAt == null ? '' : _hm.format(inAt)} → ${outAt == null ? '…' : _hm.format(outAt)}',
              trailing: _duration((v['durationMinutes'] as num).toInt()),
              icon: Icons.timer_outlined,
            );
          }(),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await ApiService().getGymVisits(from: widget.from, to: widget.to, customerId: widget.customerId);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _items = (((res['data'] as Map)['items'] as List?) ?? []).whereType<Map>().toList();
      } else {
        _error = res['message']?.toString() ?? tr('Không tải được lịch sử');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final mins = _items.map((v) => (v['durationMinutes'] as num?)?.toInt() ?? 0).where((m) => m > 0).toList();
    // Lượt bị từ chối ở cửa (khách chưa vào) không tính số lượt / ngày tập — chỉ tính «Cần kiểm tra».
    final entered = _items.where((v) => v['denied'] != true).toList();
    final days = entered
        .map((v) => _date(v['checkInAt']))
        .whereType<DateTime>()
        .map((d) => DateTime(d.year, d.month, d.day))
        .toSet()
        .length;
    final warn = _items.where((v) => v['status'] != 'Ok').length;
    final pack = _items.isNotEmpty ? _packageText(_items.first) : null;
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Center(
          child: Container(width: 40, height: 4,
              decoration: BoxDecoration(color: SboxColors.slate300, borderRadius: BorderRadius.circular(2))),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(
            child: Text(trName(widget.name), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          ),
          // PT phụ trách / đánh giá thể trạng cho mọi hội viên (kể cả chưa đăng ký lên máy chấm công).
          TextButton.icon(
            onPressed: () => showGymTrainerSheet(context, customerId: widget.customerId, name: widget.name),
            icon: const Icon(Icons.sports_gymnastics, size: 18),
            label: Text(tr('PT & thể trạng')),
          ),
        ]),
        const SizedBox(height: 2),
        Text(tr('Lịch sử tập ${_dmy.format(widget.from)} – ${_dmy.format(widget.to)}'),
            style: const TextStyle(color: SboxColors.slate600)),
        if (pack != null) ...[
          const SizedBox(height: 4),
          Text(pack,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: _packageWarn(_items.first) ? SboxColors.warningText : SboxColors.slate700)),
        ],
        const SizedBox(height: 12),
        _StatGrid([
          _StatTile(
              label: 'Số lượt',
              value: '${entered.length}',
              tone: SboxTone.brand,
              selected: _only == 'entered',
              onTap: () => setState(() => _only = _only == 'entered' ? 'all' : 'entered')),
          _StatTile(label: 'Số ngày tập', value: '$days', tone: SboxTone.success, onTap: () => _drillDays(entered)),
          _StatTile(
              label: 'TB mỗi lượt',
              value: mins.isEmpty ? '–' : _duration((mins.reduce((a, b) => a + b) / mins.length).round()),
              tone: SboxTone.violet,
              onTap: _drillAvg),
          _StatTile(
              label: 'Cần kiểm tra',
              value: '$warn',
              tone: warn > 0 ? SboxTone.danger : SboxTone.neutral,
              selected: _only == 'warn',
              onTap: () => setState(() => _only = _only == 'warn' ? 'all' : 'warn')),
        ]),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          Text(tr(_error!), style: const TextStyle(color: SboxColors.danger))
        else if (_items.isEmpty)
          _emptyBox(icon: Icons.event_busy, title: 'Chưa có lượt tập', text: 'Hội viên chưa tập lần nào trong kỳ này.')
        else
          for (final v in switch (_only) {
            'entered' => entered,
            'warn' => _items.where((v) => v['status'] != 'Ok').toList(),
            _ => _items,
          })
            _historyRow(v),
      ],
    );
  }

  Widget _historyRow(Map v) {
    final inAt = _date(v['checkInAt']);
    final outAt = _date(v['checkOutAt']);
    final mins = (v['durationMinutes'] as num?)?.toInt();
    final (label, tone) = _visitStatus(v);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: SboxColors.slate100))),
      child: Row(children: [
        SizedBox(
          width: 86,
          child: Text(inAt == null ? '' : '${trWeekday(inAt.weekday)}\n${_dmy.format(inAt)}',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13, height: 1.3)),
        ),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              v['denied'] == true
                  ? tr('${inAt == null ? '' : _hm.format(inAt)} · cửa không mở')
                  : '${inAt == null ? '' : _hm.format(inAt)} → ${outAt == null ? '…' : _hm.format(outAt)}'
                      '${mins != null && mins > 0 ? ' · ${_duration(mins)}' : ''}',
              style: const TextStyle(fontSize: 13.5),
            ),
            Text(
              tr([
                (v['deviceName'] ?? '').toString(),
                if (v['sessionDeducted'] == true && v['unlimited'] != true) 'trừ 1 buổi',
              ].where((s) => s.isNotEmpty).join(' · ')),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
            ),
            if (_reviewLine(v) case final review?) review,
          ]),
        ),
        _Pill(label, tone),
      ]),
    );
  }
}

// ── Tab 1: lượt tập theo ngày (hôm nay tự làm mới 10 giây) ───────────────────

class _VisitsTab extends StatefulWidget {
  const _VisitsTab({required this.onGoMembers, this.onSellPackage});
  final VoidCallback onGoMembers;
  final void Function(Map<String, dynamic> customer)? onSellPackage;

  @override
  State<_VisitsTab> createState() => _VisitsTabState();
}

class _VisitsTabState extends State<_VisitsTab> with AutomaticKeepAliveClientMixin {
  final _api = ApiService();
  DateTime _day = DateTime.now();
  Map<String, dynamic> _data = const {};
  bool _loading = true;
  String? _error;
  Timer? _timer;
  String _filter = 'all';
  StreamSubscription<Map<String, dynamic>>? _scanSub;
  List<Map<String, dynamic>> _doors = const [];

  bool get _isToday => _sameDay(_day, DateTime.now());
  List<Map<String, dynamic>> get _openableDoors => _doors.where((d) => d['supportsDoor'] != false).toList();

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
    _loadDoors();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted && _isToday) _load(silent: true);
    });
    // Hội viên vừa quét ở máy → cập nhật ngay; thẻ hết hạn / hết buổi → âm báo + cảnh báo cho lễ tân.
    _scanSub = SignalRService().onPosFloorChanged.listen((e) {
      if (!mounted || e['reason'] != 'gym_scan') return;
      if (_isToday) _load(silent: true);
      final g = e['gym'];
      if (g is Map && g['status'] != 'Ok' && g['action'] == 'in') _alertScan(g);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scanSub?.cancel();
    super.dispose();
  }

  Future<void> _loadDoors() async {
    final res = await _api.getGymDoors();
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() => _doors = (res['data'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList());
  }

  void _alertScan(Map g) {
    SystemSound.play(SystemSoundType.alert);
    final name = '${g['customerName'] ?? ''}';
    final reason = _invalidReason('${g['status']}');
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded, color: SboxColors.danger, size: 40),
        title: Text('$name — ${tr(reason)}'),
        content: Text(tr('Khách vừa quét ở ${g['deviceName'] ?? 'máy'}: cửa KHÔNG mở. '
            'Bán / gia hạn gói ở màn Bán hàng, hoặc mở cửa tay nếu cho khách vào.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Đóng'))),
          if (widget.onSellPackage != null)
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                widget.onSellPackage!({'id': '${g['customerId']}', 'name': name});
              },
              icon: const Icon(Icons.shopping_cart_outlined, size: 18),
              label: Text(tr('Bán / gia hạn gói')),
            ),
          if (_openableDoors.isNotEmpty)
            FilledButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _openDoorSheet();
              },
              icon: const Icon(Icons.door_front_door_outlined, size: 18),
              label: Text(tr('Mở cửa tay')),
            ),
        ],
      ),
    );
  }

  Future<void> _openDoorSheet() async {
    final doors = _openableDoors;
    if (doors.isEmpty) return;
    Future<void> open(Map d) async {
      final res = await _api.openGymDoor(d['id'].toString());
      if (!mounted) return;
      res['isSuccess'] == true
          ? NotificationOverlayManager().showSuccess(title: 'Đã gửi lệnh mở cửa', message: tr('${d['name']} — cửa mở trong vài giây.'))
          : NotificationOverlayManager().showError(title: 'Không mở được cửa', message: res['message']?.toString() ?? '');
    }

    if (doors.length == 1) return open(doors.first);
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(tr('Mở cửa'), style: const TextStyle(fontWeight: FontWeight.w700))),
          for (final d in doors)
            ListTile(
              leading: const Icon(Icons.door_front_door_outlined),
              title: Text(trLabel('${d['name']}')),
              subtitle: d['online'] == true ? null : Text(tr('Mất kết nối'), style: const TextStyle(color: SboxColors.danger)),
              onTap: () {
                Navigator.pop(ctx);
                open(d);
              },
            ),
        ]),
      ),
    );
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) setState(() => _loading = true);
    final res = await _api.getGymVisits(from: _day, to: _day);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _data = Map<String, dynamic>.from(res['data'] as Map);
        _error = null;
      } else if (!silent) {
        _error = res['message']?.toString() ?? tr('Không tải được lượt tập');
      }
    });
  }

  void _shiftDay(int delta) {
    final next = _day.add(Duration(days: delta));
    if (next.isAfter(DateTime.now())) return;
    _day = next;
    _load();
  }

  Future<void> _manualCheckIn() async {
    final c = await _pickCustomer(context, title: 'Check-in tại quầy');
    if (c == null || !mounted) return;
    // Khách có nhiều thẻ / gói (thẻ tháng + gói PT): hỏi hôm nay tính gói nào.
    String? balanceId;
    final usable = await _usableBalances(_api, c['id'].toString());
    if (!mounted) return;
    if (usable.length > 1) {
      final b = await _pickBalance(context, usable,
          title: 'Hôm nay ${c['name'] ?? ''} tập gói nào?',
          subtitle: 'Tập với PT → chọn gói PT (trừ 1 buổi, PT nhận hoa hồng). Tập tự do → chọn thẻ tập.');
      if (b == null || !mounted) return;
      balanceId = '${b['id']}';
    }
    var res = await _api.gymCheckIn(c['id'].toString(), balanceId: balanceId);
    if (!mounted) return;
    if (res['statusCode'] == 409) {
      // Không có thẻ / gói hợp lệ: hỏi trước — trước đây vẫn ghi lượt rồi chỉ báo «cần kiểm tra».
      final choice = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded, color: SboxColors.danger, size: 40),
          title: Text('${c['name']} — ${tr('${res['message'] ?? ''}')}'),
          content: Text(tr('Bán / gia hạn gói trước khi cho khách vào, hoặc vẫn cho vào '
              '(lượt ghi «cần kiểm tra», không trừ buổi).')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
            if (widget.onSellPackage != null)
              OutlinedButton.icon(
                onPressed: () => Navigator.pop(ctx, 'sell'),
                icon: const Icon(Icons.shopping_cart_outlined, size: 18),
                label: Text(tr('Bán / gia hạn gói')),
              ),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'force'), child: Text(tr('Vẫn cho vào'))),
          ],
        ),
      );
      if (!mounted || choice == null) return;
      if (choice == 'sell') {
        widget.onSellPackage!({'id': '${c['id']}', 'name': '${c['name'] ?? ''}'});
        return;
      }
      res = await _api.gymCheckIn(c['id'].toString(), force: true);
      if (!mounted) return;
    }
    if (res['isSuccess'] == true) {
      final v = res['data'] is Map ? res['data'] as Map : const {};
      final ok = v['status'] == 'Ok';
      final msg = '${c['name']} · ${v['note'] ?? _packageText(v)}';
      ok
          ? NotificationOverlayManager().showSuccess(title: 'Đã check-in', message: msg)
          : NotificationOverlayManager().showWarning(title: 'Đã check-in — cần kiểm tra thẻ / gói', message: msg);
      if (!_isToday) _day = DateTime.now();
      _load();
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không check-in được', message: res['message']?.toString() ?? '');
    }
  }

  /// Máy quét trừ thẻ tháng nhưng khách tập với PT → tính lượt vào gói PT (hoàn buổi gói cũ).
  Future<void> _switchBalance(Map v) async {
    final name = '${v['customerName'] ?? ''}';
    final current = '${v['balanceId'] ?? ''}';
    final options = (await _usableBalances(_api, '${v['customerId']}'))
        .where((b) => '${b['id']}' != current || v['sessionDeducted'] != true)
        .toList();
    if (!mounted) return;
    if (options.isEmpty) {
      NotificationOverlayManager().showWarning(
          title: 'Không có gói khác', message: tr('$name chỉ có một thẻ / gói còn hiệu lực.'));
      return;
    }
    final b = await _pickBalance(context, options,
        title: 'Tính lượt của $name vào gói nào?',
        subtitle: 'Đang tính: ${v['packageName'] ?? 'chưa có'}. Đổi gói sẽ hoàn 1 buổi cho gói cũ và trừ 1 buổi gói mới '
            '(gói PT: PT phụ trách nhận hoa hồng buổi này).');
    if (b == null || !mounted) return;
    final res = await _api.gymSwitchVisitBalance('${v['id']}', '${b['id']}');
    if (!mounted) return;
    res['isSuccess'] == true
        ? NotificationOverlayManager().showSuccess(title: 'Đã đổi gói', message: '$name → ${b['packageName']}')
        : NotificationOverlayManager().showError(title: 'Chưa đổi được', message: res['message']?.toString() ?? '');
    _load();
  }

  Future<void> _checkOut(Map v) async {
    final res = await _api.gymCheckOut(v['id'].toString());
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(title: 'Không cho ra được', message: res['message']?.toString() ?? '');
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final all = ((_data['items'] as List?) ?? []).whereType<Map>().toList();
    final items = switch (_filter) {
      'inside' => all.where(_insideNow).toList(),
      'warn' => all.where((v) => v['status'] != 'Ok').toList(),
      _ => all,
    };
    int n(String k) => (_data[k] as num?)?.toInt() ?? 0;
    final filterLabel = switch (_filter) {
      'inside' => 'Đang tập',
      'warn' => 'Cần kiểm tra',
      _ => 'Tất cả lượt',
    };
    return Scaffold(
      backgroundColor: SboxColors.page,
      floatingActionButton: SboxFabExtended(
        heroTag: 'gym_checkin_fab',
        onPressed: _manualCheckIn,
        icon: const Icon(Icons.how_to_reg),
        label: Text(tr('Check-in tại quầy')),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 96),
          children: [
            // Chọn ngày: ‹ Hôm nay · 04/10 › — hôm nay tự cập nhật.
            Row(children: [
              IconButton(
                onPressed: () => _shiftDay(-1),
                icon: const Icon(Icons.chevron_left),
                tooltip: tr('Ngày trước'),
                visualDensity: VisualDensity.compact,
              ),
              Flexible(
                flex: 3,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  icon: const Icon(Icons.calendar_today_outlined, size: 16),
                  label: FittedBox(fit: BoxFit.scaleDown, child: Text(tr(_dayLabel(_day)), maxLines: 1)),
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: context,
                      initialDate: _day,
                      firstDate: DateTime(2024),
                      lastDate: DateTime.now(),
                    );
                    if (d == null) return;
                    _day = d;
                    _load();
                  },
                ),
              ),
              IconButton(
                onPressed: _isToday ? null : () => _shiftDay(1),
                icon: const Icon(Icons.chevron_right),
                tooltip: tr('Ngày sau'),
                visualDensity: VisualDensity.compact,
              ),
              if (MediaQuery.sizeOf(context).width >= 480) const Spacer(flex: 1),
              if (_isToday)
                Tooltip(
                  message: tr('Tự cập nhật mỗi 10 giây'),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(width: 8, height: 8,
                        decoration: const BoxDecoration(color: SboxColors.success, shape: BoxShape.circle)),
                    // Điện thoại: chỉ chấm xanh, nhường chỗ cho ngày đang xem.
                    if (MediaQuery.sizeOf(context).width >= 480) ...[
                      const SizedBox(width: 4),
                      Text(tr('Trực tiếp'), style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
                    ],
                  ]),
                ),
              if (_openableDoors.isNotEmpty)
                IconButton(
                  onPressed: _openDoorSheet,
                  icon: const Icon(Icons.door_front_door_outlined),
                  tooltip: tr('Mở cửa tay'),
                ),
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: tr('Làm mới')),
            ]),
            if (_doors.any((d) => d['mode'] == 'server' && d['online'] != true))
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: SboxColors.dangerSoft, borderRadius: BorderRadius.circular(10)),
                child: Text(
                  tr('Máy ở cửa mất kết nối: ${_doors.where((d) => d['mode'] == 'server' && d['online'] != true).map((d) => d['name']).join(', ')} '
                      '— hội viên quét sẽ không được mở cửa. Kiểm tra mạng / nguồn máy, tạm thời mở cửa tay.'),
                  style: const TextStyle(fontSize: 12.5, color: SboxColors.dangerText, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 6),
            _StatGrid([
              _StatTile(
                label: 'Đang tập',
                value: '${n('inside')}',
                tone: SboxTone.success,
                selected: _filter == 'inside',
                onTap: () => setState(() => _filter = _filter == 'inside' ? 'all' : 'inside'),
              ),
              _StatTile(
                label: 'Lượt tập',
                value: '${n('total')}',
                tone: SboxTone.brand,
                selected: _filter == 'all',
                onTap: () => setState(() => _filter = 'all'),
              ),
              _StatTile(label: 'Hội viên', value: '${n('customers')}', tone: SboxTone.violet, onTap: () => _drillMembers(all)),
              _StatTile(
                label: 'Cần kiểm tra',
                value: '${n('warnings')}',
                tone: n('warnings') > 0 ? SboxTone.danger : SboxTone.neutral,
                selected: _filter == 'warn',
                onTap: () => setState(() => _filter = _filter == 'warn' ? 'all' : 'warn'),
              ),
            ]),
            const SizedBox(height: 14),
            Row(children: [
              Expanded(
                child: Text(tr('$filterLabel (${items.length})'),
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
              ),
              if (_filter != 'all')
                TextButton(onPressed: () => setState(() => _filter = 'all'), child: Text(tr('Bỏ lọc'))),
            ]),
            const SizedBox(height: 6),
            if (_loading && all.isEmpty)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Text(tr(_error!), style: const TextStyle(color: SboxColors.danger))
            else if (all.isEmpty)
              _emptyBox(
                icon: Icons.fingerprint,
                title: _isToday ? 'Hôm nay chưa có lượt tập' : 'Ngày này không có lượt tập',
                text: 'Cách dùng:\n'
                    '① Đăng ký hội viên lên máy chấm công (tab «Hội viên trên máy»), lấy vân tay / khuôn mặt / thẻ.\n'
                    '② Hội viên quét trên máy khi vào và khi ra — lượt tập tự hiện ở đây.\n'
                    '③ Khách quên thẻ: bấm «Check-in tại quầy».',
                actions: [
                  OutlinedButton.icon(
                    onPressed: widget.onGoMembers,
                    icon: const Icon(Icons.person_add_alt, size: 18),
                    label: Text(tr('Đăng ký hội viên lên máy')),
                  ),
                ],
              )
            else if (items.isEmpty)
              _emptyBox(icon: Icons.filter_alt_off, title: 'Không có lượt phù hợp', text: 'Bấm «Bỏ lọc» để xem tất cả.')
            else
              for (final v in items) _visitTile(v),
          ],
        ),
      ),
    );
  }

  /// «Hội viên» trong ngày = số khách khác nhau có lượt; mỗi dòng một hội viên kèm số lượt.
  void _drillMembers(List<Map> all) {
    final by = <String, List<Map>>{};
    for (final v in all) {
      by.putIfAbsent('${v['customerId'] ?? v['customerName'] ?? ''}', () => []).add(v);
    }
    final keys = by.keys.toList()..sort((a, b) => by[b]!.length.compareTo(by[a]!.length));
    showReportDrillSheet(
      context,
      title: 'Hội viên trong ngày',
      subtitle: _dmy.format(_day),
      note: 'Mỗi hội viên có lượt trong ngày tính một lần; số bên phải là số lượt.',
      emptyText: 'Chưa có hội viên',
      rows: [
        for (final k in keys)
          ReportDrillRow(
            title: '${by[k]!.first['customerName'] ?? '—'}',
            subtitle: '${by[k]!.first['phone'] ?? ''}',
            trailing: '${by[k]!.length} lượt',
            onTap: () => _showMemberHistory(context,
                customerId: '${by[k]!.first['customerId']}', name: '${by[k]!.first['customerName'] ?? ''}'),
          ),
      ],
    );
  }

  Widget _visitTile(Map v) {
    final inAt = _date(v['checkInAt']);
    final outAt = _date(v['checkOutAt']);
    final ok = v['status'] == 'Ok';
    final inside = outAt == null;
    final insideNow = _insideNow(v);
    final minutes = (v['durationMinutes'] as num?)?.toInt() ??
        (inAt == null ? 0 : DateTime.now().difference(inAt).inMinutes.clamp(0, 24 * 60).toInt());
    final (label, tone) = _visitStatus(v);
    final inText = inAt == null ? '' : _hm.format(inAt);
    final timeText = v['denied'] == true
        ? 'Quét lúc $inText'
        : _forgotCheckout(v)
            ? (outAt == null
                ? 'Vào $inText · không quét ra'
                : 'Vào $inText → đóng lượt ${_hm.format(outAt)} · không tính giờ')
            : inside
                ? 'Vào $inText · đã tập ${_duration(minutes)}'
                : 'Vào $inText → Ra ${_hm.format(outAt)} · ${_duration(minutes)}';
    final source = (v['deviceName'] ?? '').toString();
    final phone = (v['phone'] ?? '').toString();
    final hasPack = (v['packageName'] ?? '').toString().isNotEmpty;
    final note = (v['note'] ?? '').toString();
    return _Card(
      borderColor: ok ? null : SboxColors.dangerSoft,
      onTap: () => _showMemberHistory(context,
          customerId: v['customerId'].toString(), name: v['customerName']?.toString() ?? ''),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(
          radius: 18,
          backgroundColor: tone.bg,
          child: Icon(ok ? (insideNow ? Icons.fitness_center : Icons.logout) : Icons.warning_amber_rounded,
              size: 18, color: tone.fg),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                child: Text(trName(v['customerName']?.toString() ?? ''),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              ),
              const SizedBox(width: 8),
              _Pill(label, tone),
            ]),
            const SizedBox(height: 2),
            Text(tr(timeText), style: const TextStyle(fontSize: 13, color: SboxColors.slate700)),
            // Có gói: tên gói / còn buổi / HSD. Không hợp lệ: lý do (trạng thái đã ghi ở nhãn) — không lặp 3 lần.
            if (hasPack)
              Text(
                [_packageText(v), if (v['sessionDeducted'] == true && v['unlimited'] != true) tr('đã trừ 1 buổi')].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12.5,
                    color: _packageWarn(v) ? SboxColors.warningText : SboxColors.slate600,
                    fontWeight: _packageWarn(v) ? FontWeight.w600 : FontWeight.w400),
              ),
            if (_reviewLine(v) case final review?) review,
            if (!ok && note.isNotEmpty && note != label)
              Text(tr(note),
                  style: const TextStyle(fontSize: 12.5, color: SboxColors.dangerText, fontWeight: FontWeight.w600)),
            // Nguồn · SĐT một dòng, nút thao tác xuống dòng riêng: điện thoại 390px không đủ chỗ
            // cho cả 3 nút (Đổi gói, Đánh giá, Cho ra) cạnh chữ.
            Text(
              tr([if (source.isNotEmpty) source, if (phone.isNotEmpty) phone].join(' · ')),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
            ),
            Wrap(alignment: WrapAlignment.end, children: [
              if (ok && v['denied'] != true) ...[
                TextButton.icon(
                  onPressed: () => _switchBalance(v),
                  icon: const Icon(Icons.swap_horiz, size: 16),
                  label: Text(tr('Đổi gói')),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
                TextButton.icon(
                  onPressed: () => showGymSessionReview(context,
                      customerId: '${v['customerId']}',
                      name: '${v['customerName'] ?? ''}',
                      visitId: '${v['id']}',
                      visitLabel: '${tr(timeText)} · ${trLabel('${v['packageName'] ?? ''}')}'),
                  icon: const Icon(Icons.rate_review_outlined, size: 16),
                  label: Text(tr('Đánh giá')),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ],
              if (insideNow || (outAt == null && _forgotCheckout(v)))
                TextButton.icon(
                  onPressed: () => _checkOut(v),
                  icon: const Icon(Icons.logout, size: 16),
                  // Quên quét ra: chỉ đóng lượt, máy chủ không tính giờ tập.
                  label: Text(tr(insideNow ? 'Cho ra' : 'Đóng lượt')),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
            ]),
          ]),
        ),
      ]),
    );
  }
}

// ── Cấu hình cửa: máy chủ mở cửa cho hội viên còn hạn ───────────────────────

class _DoorSettingsCard extends StatefulWidget {
  const _DoorSettingsCard();

  @override
  State<_DoorSettingsCard> createState() => _DoorSettingsCardState();
}

class _DoorSettingsCardState extends State<_DoorSettingsCard> {
  final _api = ApiService();
  List<Map<String, dynamic>> _doors = const [];
  String? _busy;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await _api.getGymDoors();
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() => _doors = (res['data'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList());
  }

  Future<void> _set(Map d, bool server) async {
    if (server) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('Máy chủ mở cửa cho ${d['name']}?')),
          content: Text(tr(
              '• Hội viên còn hạn quét → máy chủ gửi lệnh mở cửa (chờ khoảng 2–6 giây).\n'
              '• Hết hạn / hết buổi → KHÔNG mở, máy hiện «THE TAP HET HAN - MOI GAP LE TAN», quầy có âm báo.\n'
              '• Quét RA luôn được mở cho khách về.\n'
              '• Mất mạng thì máy chủ không mở được — lễ tân mở cửa tay.\n\n'
              'Cần cài trên máy: khóa cửa KHÔNG tự mở khi nhận diện đúng (chỉ mở theo lệnh từ xa). '
              'Bật xong hãy cho một khách còn hạn và một khách hết hạn quét thử.')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Bật'))),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = d['id'].toString());
    final res = await _api.setGymDoorMode(d['id'].toString(), server ? 'server' : 'record');
    if (!mounted) return;
    setState(() => _busy = null);
    if (res['isSuccess'] == true) {
      final blocked = (res['data'] is Map ? (res['data'] as Map)['blocked'] as num? : null)?.toInt() ?? 0;
      NotificationOverlayManager().showSuccess(
          title: server ? 'Đã bật máy chủ mở cửa' : 'Đã tắt — máy chỉ ghi lượt tập',
          message: tr(server && blocked > 0 ? 'Đã đẩy thông báo hết hạn cho $blocked hội viên lên máy.' : '${d['name']}'));
      _load();
    } else {
      NotificationOverlayManager().showError(title: 'Không lưu được', message: res['message']?.toString() ?? '');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_doors.isEmpty) return const SizedBox.shrink();
    return _Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.door_front_door_outlined, size: 20, color: SboxColors.brand700),
          const SizedBox(width: 8),
          Expanded(child: Text(tr('Cửa ra vào'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
        ]),
        const SizedBox(height: 2),
        Text(tr('Bật «Máy chủ mở cửa» cho máy ở cửa: chỉ hội viên còn hạn mới được mở cửa.'),
            style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600)),
        const SizedBox(height: 6),
        for (final d in _doors)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(trLabel('${d['name']}'), maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(
                    tr([
                      d['online'] == true ? 'Đang kết nối' : 'Mất kết nối',
                      if (d['supportsDoor'] == false) 'không hỗ trợ mở cửa',
                      '${d['members']} hội viên',
                      if (((d['blocked'] as num?) ?? 0) > 0) '${d['blocked']} hết hạn',
                    ].join(' · ')),
                    style: TextStyle(fontSize: 12, color: d['online'] == true ? SboxColors.slate500 : SboxColors.danger),
                  ),
                ]),
              ),
              if (_busy == d['id'].toString())
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              else
                Switch(
                  value: d['mode'] == 'server',
                  // Bật / tắt máy chủ mở cửa = quyền sửa máy chấm công.
                  // Máy không hỗ trợ mở cửa: vẫn cho TẮT (đã bật trước khi máy báo -1002), không cho bật.
                  onChanged: !context.read<PermissionProvider>().canEdit('Device') ||
                          (d['supportsDoor'] == false && d['mode'] != 'server')
                      ? null
                      : (v) => _set(d, v),
                ),
            ]),
          ),
      ]),
    );
  }
}

// ── Tab 2: hội viên trên máy chấm công ──────────────────────────────────────

class _MembersTab extends StatefulWidget {
  const _MembersTab();

  @override
  State<_MembersTab> createState() => _MembersTabState();
}

class _MembersTabState extends State<_MembersTab> with AutomaticKeepAliveClientMixin {
  final _api = ApiService();
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  String? _error;
  String _search = '';
  Timer? _debounce;
  String _filter = 'all';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  int _expiringCount = 0;

  Future<void> _loadExpiring() async {
    final res = await _api.getGymExpiring();
    if (!mounted || res['isSuccess'] != true || res['data'] is! List) return;
    setState(() => _expiringCount = (res['data'] as List).length);
  }

  Future<void> _load() async {
    unawaited(_loadExpiring());
    setState(() => _loading = true);
    final res = await _api.getGymMembers(search: _search);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is List) {
        _items = (res['data'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
        _error = null;
      } else {
        _error = res['message']?.toString() ?? tr('Không tải được hội viên');
      }
    });
  }

  /// Một khách có thể đăng ký nhiều máy → gom theo khách.
  List<List<Map<String, dynamic>>> get _groups {
    final map = <String, List<Map<String, dynamic>>>{};
    for (final m in _items) {
      map.putIfAbsent(m['customerId'].toString(), () => []).add(m);
    }
    return map.values.toList();
  }

  // Máy không báo mẫu vân tay về (vd LX35) → không tính là «chưa lấy».
  static bool _noBio(Map m) =>
      m['supportsEnroll'] != false &&
      ((m['fingerprintCount'] as num?) ?? 0) == 0 &&
      ((m['faceCount'] as num?) ?? 0) == 0 &&
      (m['cardNumber'] ?? '').toString().isEmpty;

  Future<void> _add({Map<String, dynamic>? customer}) async {
    customer ??= await _pickCustomer(context, title: 'Chọn khách đăng ký lên máy');
    if (customer == null || !mounted) return;
    final devices = (await _api.getDevices(storeOnly: true)).whereType<Map>().toList();
    if (!mounted) return;
    if (devices.isEmpty) {
      NotificationOverlayManager().showError(
          title: 'Chưa có máy chấm công',
          message: tr('Cửa hàng chưa có máy chấm công. Thêm máy ở Thiết lập SBOX › Máy chấm công rồi quay lại.'));
      return;
    }
    final already = _items
        .where((m) => m['customerId'].toString() == customer!['id'].toString())
        .map((m) => m['deviceId'].toString())
        .toSet();
    final free = devices.where((d) => !already.contains(d['id'].toString())).toList();
    if (free.isEmpty) {
      NotificationOverlayManager().showInfo(
          title: 'Đã đăng ký đủ máy', message: tr('${customer['name']} đã có trên tất cả máy chấm công.'));
      return;
    }
    final picked = <String>{if (free.length == 1) free.first['id'].toString()};
    final cardCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
          title: Text(tr('Đăng ký lên máy chấm công')),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(color: SboxColors.brand50, borderRadius: BorderRadius.circular(10)),
                    child: Row(children: [
                      const Icon(Icons.person, color: SboxColors.brand700),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${customer!['name']}${(customer['phone'] ?? '').toString().isEmpty ? '' : ' · ${customer['phone']}'}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  Text(tr('Máy hội viên sẽ quét (cửa ra vào / quầy lễ tân):'),
                      style: const TextStyle(fontSize: 13, color: SboxColors.slate700)),
                  for (final d in free)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: picked.contains(d['id'].toString()),
                      title: Text(d['deviceName']?.toString() ?? ''),
                      subtitle: Text(d['location']?.toString() ?? d['serialNumber']?.toString() ?? ''),
                      onChanged: (v) => setD(() => v == true
                          ? picked.add(d['id'].toString())
                          : picked.remove(d['id'].toString())),
                    ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: cardCtrl,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: tr('Số thẻ từ (nếu hội viên dùng thẻ)'),
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    tr('Mã PIN = số điện thoại của khách bỏ số 0 đầu (không có số di động → mã bắt đầu bằng 9) — '
                        'không tính công, không hiện trong danh sách nhân sự. Sau khi đăng ký, lấy vân tay / khuôn mặt.'),
                    style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
            FilledButton(
              onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, true),
              child: Text(tr('Đăng ký')),
            ),
          ],
        ),
      ),
    );
    final card = cardCtrl.text;
    cardCtrl.dispose();
    if (ok != true || !mounted) return;
    final res = await _api.addGymMember(customer['id'].toString(), picked.toList(), cardNumber: card);
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(
          title: 'Đã đăng ký lên máy',
          message: tr('Bấm «Lấy vân tay» hoặc «Lấy khuôn mặt» trên thẻ hội viên để khách đăng ký sinh trắc học.'));
      _load();
    } else {
      NotificationOverlayManager()
          .showError(title: 'Không đăng ký được', message: res['message']?.toString() ?? '');
    }
  }

  Future<void> _enroll(Map m, bool face) async {
    final res = face
        ? await _api.enrollFaceWithResponse(m['deviceId'].toString(), m['pin'].toString())
        : await _api.enrollFingerprintWithResponse(m['deviceId'].toString(), m['pin'].toString(), 0);
    if (!mounted) return;
    if (res?['isSuccess'] == true) {
      NotificationOverlayManager().showInfo(
          title: face ? 'Đã gửi lệnh lấy khuôn mặt' : 'Đã gửi lệnh lấy vân tay',
          // Số PIN đứng đầu câu: tên khách, tên máy dài thì phần bị rút là cuối câu.
          message: face
              ? 'Mời ${m['customerName']} (PIN ${m['pin']}) nhìn vào camera trên máy ${m['deviceName']}. '
                  'Máy không hiện màn đăng ký thì lấy trên máy ở Menu → Người dùng.'
              : 'Mời ${m['customerName']} (PIN ${m['pin']}) đặt ngón tay 3 lần trên máy ${m['deviceName']}. '
                  'Máy không hiện màn đăng ký thì lấy trên máy ở Menu → Người dùng.');
    } else {
      final why = '${res?['message'] ?? ''}'.trim();
      NotificationOverlayManager().showError(
          title: 'Không gửi được lệnh',
          message: [
            if (why.isNotEmpty) why.endsWith('.') ? why : '$why.',
            'Có thể lấy trên máy chấm công ở Menu → Người dùng, PIN ${m['pin']}.',
          ].join(' '));
    }
  }

  Future<void> _remove(Map m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Gỡ hội viên khỏi máy?')),
        content: Text(tr('${m['customerName']} sẽ không quét được trên máy ${m['deviceName']}. '
            'Lịch sử lượt tập và thẻ / gói vẫn giữ.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: SboxColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('Gỡ khỏi máy')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final res = await _api.removeGymMember(m['id'].toString());
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(title: 'Không gỡ được', message: res['message']?.toString() ?? '');
    }
    _load();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final groups = _groups;
    final noBio = groups.where((g) => g.any(_noBio)).length;
    final warn = groups.where((g) => _packageWarn(g.first)).length;
    final shown = switch (_filter) {
      'nobio' => groups.where((g) => g.any(_noBio)).toList(),
      'warn' => groups.where((g) => _packageWarn(g.first)).toList(),
      _ => groups,
    };
    return Scaffold(
      backgroundColor: SboxColors.page,
      floatingActionButton: SboxFabExtended(
        heroTag: 'gym_member_fab',
        onPressed: _add,
        icon: const Icon(Icons.person_add_alt),
        label: Text(tr('Thêm hội viên lên máy')),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 96),
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: SboxColors.infoSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.info_outline, size: 18, color: SboxColors.infoText),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    tr('Hội viên là KHÁCH HÀNG được đăng ký lên máy chấm công. Mã PIN = số điện thoại bỏ số 0 đầu '
                        '(0973 024 042 → 973024042) — không trùng, dễ tra; khách không có số di động được cấp mã bắt đầu bằng 9. '
                        'Quét vân tay / khuôn mặt / thẻ chỉ ghi lượt tập — không tính công, không lẫn vào danh sách nhân sự.'),
                    style: const TextStyle(fontSize: 12.5, color: SboxColors.infoText, height: 1.35),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 10),
            const _DoorSettingsCard(),
            const SizedBox(height: 10),
            TextField(
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: tr('Tìm tên, SĐT, PIN'),
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
              onChanged: (v) {
                _search = v;
                _debounce?.cancel();
                _debounce = Timer(const Duration(milliseconds: 400), _load);
              },
            ),
            const SizedBox(height: 8),
            if (_expiringCount > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: () => _showExpiring(context),
                  icon: const Icon(Icons.notifications_active_outlined, size: 18, color: SboxColors.warningText),
                  label: Text(tr('Cần nhắc gia hạn: $_expiringCount hội viên'),
                      style: const TextStyle(color: SboxColors.warningText, fontWeight: FontWeight.w700)),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: SboxColors.warningSoft,
                    side: BorderSide.none,
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                  ),
                ),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                for (final f in [
                  ('all', 'Tất cả (${groups.length})'),
                  ('nobio', 'Chưa lấy vân tay / khuôn mặt ($noBio)'),
                  ('warn', 'Sắp hết / chưa có gói ($warn)'),
                ])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(tr(f.$2)),
                      selected: _filter == f.$1,
                      onSelected: (_) => setState(() => _filter = f.$1),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 8),
            if (_loading && _items.isEmpty)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Text(tr(_error!), style: const TextStyle(color: SboxColors.danger))
            else if (groups.isEmpty)
              _emptyBox(
                icon: Icons.person_add_alt,
                title: _search.isEmpty ? 'Chưa có hội viên nào trên máy' : 'Không tìm thấy hội viên',
                text: 'Bấm «Thêm hội viên lên máy» → chọn khách (hoặc tạo khách mới) → chọn máy → '
                    'lấy vân tay / khuôn mặt.',
                actions: [
                  FilledButton.icon(
                    onPressed: _add,
                    icon: const Icon(Icons.person_add_alt, size: 18),
                    label: Text(tr('Thêm hội viên lên máy')),
                  ),
                ],
              )
            else if (shown.isEmpty)
              _emptyBox(icon: Icons.filter_alt_off, title: 'Không có hội viên phù hợp', text: 'Chọn «Tất cả» để xem toàn bộ.')
            else
              for (final g in shown) _memberCard(g),
          ],
        ),
      ),
    );
  }

  Widget _memberCard(List<Map<String, dynamic>> links) {
    final m = links.first;
    final last = links.map((x) => _date(x['lastVisitAt'])).whereType<DateTime>().fold<DateTime?>(
        null, (a, b) => a == null || b.isAfter(a) ? b : a);
    final phone = (m['phone'] ?? '').toString();
    final warn = _packageWarn(m);
    return _Card(
      onTap: () => _showMemberHistory(context, customerId: m['customerId'].toString(), name: m['customerName'].toString()),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: SboxColors.isBoss ? SboxColors.iconBox : SboxColors.brand50,
            child: Text(
              (m['customerName']?.toString() ?? '?').trim().split(' ').last.characters.firstOrNull?.toUpperCase() ?? '?',
              style: const TextStyle(fontWeight: FontWeight.w800, color: SboxColors.isBoss ? SboxColors.gold : SboxColors.brand700),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(trName(m['customerName']?.toString() ?? ''),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              Text(
                tr([if (phone.isNotEmpty) phone, 'PIN ${m['pin']}',
                  if (last != null) 'tập gần nhất ${_dm.format(last)}'].join(' · ')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600),
              ),
            ]),
          ),
          PopupMenuButton<String>(
            tooltip: tr('Thao tác khác'),
            icon: const Icon(Icons.more_vert, color: SboxColors.slate500),
            onSelected: (v) {
              if (v == 'history') {
                _showMemberHistory(context, customerId: m['customerId'].toString(), name: m['customerName'].toString());
              }
              if (v == 'more') _add(customer: {'id': m['customerId'], 'name': m['customerName'], 'phone': m['phone']});
              if (v == 'pt') {
                showGymTrainerSheet(context, customerId: m['customerId'].toString(), name: m['customerName'].toString())
                    .then((_) => _load());
              }
              if (v == 'cards') {
                _showBalances(context, customerId: m['customerId'].toString(), name: m['customerName'].toString())
                    .then((_) => _load());
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'pt', child: Text(tr('PT phụ trách & đánh giá thể trạng'))),
              PopupMenuItem(value: 'cards', child: Text(tr('Thẻ / gói · bảo lưu · khung giờ'))),
              PopupMenuItem(value: 'history', child: Text(tr('Lịch sử tập'))),
              PopupMenuItem(value: 'more', child: Text(tr('Đăng ký thêm máy khác'))),
            ],
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Icon(warn ? Icons.warning_amber_rounded : Icons.card_membership, size: 16,
              color: warn ? SboxColors.warningText : SboxColors.slate500),
          const SizedBox(width: 6),
          Expanded(
            child: Text(_packageText(m),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 12.5,
                    color: warn ? SboxColors.warningText : SboxColors.slate700,
                    fontWeight: warn ? FontWeight.w600 : FontWeight.w400)),
          ),
        ]),
        if ('${m['trainerName'] ?? ''}'.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(children: [
              const Icon(Icons.sports_gymnastics, size: 16, color: SboxColors.slate500),
              const SizedBox(width: 6),
              Text(tr('PT: ${m['trainerName']}'), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate700)),
            ]),
          ),
        for (final l in links) _deviceRow(l),
      ]),
    );
  }

  Widget _deviceRow(Map l) {
    final fp = (l['fingerprintCount'] as num?)?.toInt() ?? 0;
    final face = (l['faceCount'] as num?)?.toInt() ?? 0;
    final card = (l['cardNumber'] ?? '').toString();
    final online = l['deviceOnline'] == true;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 4, 4),
      decoration: BoxDecoration(color: SboxColors.slate50, borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.circle, size: 8, color: online ? SboxColors.success : SboxColors.slate400),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${l['deviceName']}${online ? '' : tr(' · mất kết nối')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 4, children: [
          // Máy không gửi mẫu vân tay / khuôn mặt về máy chủ (vd LX35) → không biết đã lấy hay chưa:
          // trước ghi «Chưa vân tay» dù hội viên đã quét được trên máy.
          if (l['supportsEnroll'] == false && fp == 0 && face == 0)
            const _Pill('Vân tay / khuôn mặt: xem trên máy', SboxTone.neutral, icon: Icons.fingerprint)
          else ...[
          _Pill(fp > 0 ? '$fp vân tay' : 'Chưa vân tay', fp > 0 ? SboxTone.success : SboxTone.neutral,
              icon: Icons.fingerprint),
          _Pill(face > 0 ? 'Có khuôn mặt' : 'Chưa khuôn mặt', face > 0 ? SboxTone.success : SboxTone.neutral,
              icon: Icons.face_retouching_natural),
          ],
          if (card.isNotEmpty) _Pill('Thẻ $card', SboxTone.brand, icon: Icons.credit_card),
        ]),
        // Máy không nhận lệnh lấy vân tay từ xa (vd LX35 trả -1002) → hướng dẫn lấy trên máy.
        if (l['supportsEnroll'] == false)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              tr('Máy này không lấy vân tay / khuôn mặt từ xa được — trên máy vào Menu → Người dùng → '
                  'tìm PIN ${l['pin'] ?? ''} → Đăng ký vân tay / khuôn mặt.'),
              style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
            ),
          ),
        Wrap(spacing: 0, children: [
          if (l['supportsEnroll'] != false)
          TextButton.icon(
            onPressed: () => _enroll(l, false),
            icon: const Icon(Icons.fingerprint, size: 18),
            label: Text(tr('Lấy vân tay')),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
          if (l['supportsEnroll'] != false)
          TextButton.icon(
            onPressed: () => _enroll(l, true),
            icon: const Icon(Icons.face_retouching_natural, size: 18),
            label: Text(tr('Lấy khuôn mặt')),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
          if (context.read<PermissionProvider>().canEdit('PosGymCheckIn'))
          TextButton.icon(
            onPressed: () => _remove(l),
            icon: const Icon(Icons.person_remove_outlined, size: 18, color: SboxColors.danger),
            label: Text(tr('Gỡ khỏi máy'), style: const TextStyle(color: SboxColors.danger)),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
        ]),
      ]),
    );
  }
}

// ── Tab 3: báo cáo buổi tập theo hội viên ───────────────────────────────────

class _ReportTab extends StatefulWidget {
  const _ReportTab();

  @override
  State<_ReportTab> createState() => _ReportTabState();
}

class _ReportTabState extends State<_ReportTab> with AutomaticKeepAliveClientMixin {
  final _api = ApiService();
  PosKiotTimeFilterState _time = PosKiotTimeFilterState.thisMonth();
  Map<String, dynamic> _data = const {};
  bool _loading = true;
  String? _error;
  String _q = '';
  String _sort = 'visits';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  (DateTime, DateTime) get _range {
    final now = DateTime.now();
    final to = _time.to ?? now;
    // «Toàn thời gian»: báo cáo tối đa 1 năm gần nhất.
    final from = _time.from ?? to.subtract(const Duration(days: 365));
    return (from, to.isAfter(now) ? now : to);
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final (from, to) = _range;
    final res = await _api.getGymReport(from: from, to: to);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is Map) {
        _data = Map<String, dynamic>.from(res['data'] as Map);
        _error = null;
      } else {
        _error = res['message']?.toString() ?? tr('Không tải được báo cáo');
      }
    });
  }

  Future<void> _excel() async {
    final (from, to) = _range;
    final res = await _api.downloadGymReportExcel(from: from, to: to);
    if (!mounted) return;
    if (res['isSuccess'] != true) {
      NotificationOverlayManager().showError(title: 'Không xuất được Excel', message: res['message']?.toString() ?? '');
      return;
    }
    await saveAndOpenFileBytes(
      List<int>.from(res['data'] as List),
      'bao_cao_buoi_tap_${DateFormat('yyyyMMdd').format(from)}_${DateFormat('yyyyMMdd').format(to)}.xlsx',
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final all = ((_data['items'] as List?) ?? []).whereType<Map>().toList();
    final q = _q.trim().toLowerCase();
    final items = all
        .where((r) => q.isEmpty ||
            (r['customerName'] ?? '').toString().toLowerCase().contains(q) ||
            (r['phone'] ?? '').toString().contains(q))
        .toList();
    num v(Map r, String k) => (r[k] as num?) ?? 0;
    switch (_sort) {
      case 'hours':
        items.sort((a, b) => v(b, 'totalHours').compareTo(v(a, 'totalHours')));
      case 'warn':
        items.sort((a, b) => v(b, 'warnings').compareTo(v(a, 'warnings')));
      case 'expiring':
        items.sort((a, b) => (b['expiringSoon'] == true ? 1 : 0).compareTo(a['expiringSoon'] == true ? 1 : 0));
      default:
        items.sort((a, b) => v(b, 'visits').compareTo(v(a, 'visits')));
    }
    String n(String k) => '${_data[k] ?? 0}';
    final (from, to) = _range;
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(builder: (context, c) {
        final wide = c.maxWidth >= 760;
        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
          children: [
            Row(children: [
              PosTimeRangeChip(
                state: _time,
                onChanged: (s) {
                  setState(() => _time = s);
                  _load();
                },
              ),
              const Spacer(),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(backgroundColor: Colors.white),
                onPressed: _loading ? null : _excel,
                icon: const Icon(Icons.file_download_outlined, size: 18),
                label: Text(tr('Excel')),
              ),
            ]),
            const SizedBox(height: 4),
            Text(tr('${_dmy.format(from)} – ${_dmy.format(to)}'),
                style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
            const SizedBox(height: 8),
            GymTrafficSection(from: from, to: to),
            SboxKpiStrip(items: [
              // Lượt / hội viên / giờ = cộng các dòng hội viên bên dưới → xếp danh sách theo cột đó.
              SboxKpi(label: 'Lượt tập', value: n('totalVisits'), icon: Icons.fitness_center, tone: SboxTone.brand,
                  onTap: () => setState(() => _sort = 'visits')),
              SboxKpi(label: 'Hội viên tập', value: n('members'), icon: Icons.people_outline, tone: SboxTone.violet,
                  onTap: () => setState(() => _sort = 'visits')),
              SboxKpi(label: 'Tổng giờ tập', value: n('totalHours'), icon: Icons.timer_outlined, tone: SboxTone.success,
                  onTap: () => setState(() => _sort = 'hours')),
              SboxKpi(
                  label: 'TB mỗi lượt',
                  value: '${n('avgMinutes')} phút',
                  icon: Icons.av_timer,
                  tone: SboxTone.neutral,
                  onTap: () => _drillReport(all, from, to, 'TB mỗi lượt',
                      (r) => v(r, 'visits') > 0,
                      trailing: (r) => v(r, 'visits') > 0
                          ? '${(v(r, 'totalHours') * 60 / v(r, 'visits')).round()} phút'
                          : '—',
                      note: 'TB = tổng giờ tập ÷ số lượt = ${n('totalHours')} giờ ÷ ${n('totalVisits')} lượt ≈ '
                          '${n('avgMinutes')} phút. Mỗi dòng là TB riêng của hội viên.')),
              SboxKpi(
                  label: 'Lượt cần kiểm tra',
                  value: n('warnings'),
                  icon: Icons.warning_amber_rounded,
                  tone: SboxTone.danger,
                  onTap: () => _drillReport(all, from, to, 'Lượt cần kiểm tra', (r) => v(r, 'warnings') > 0,
                      trailing: (r) => '${v(r, 'warnings')} lượt',
                      note: 'Lượt bị từ chối ở cửa, hết buổi / hết hạn… Bấm hội viên để xem từng lượt.')),
              SboxKpi(
                  label: 'Sắp hết hạn / buổi',
                  value: n('expiring'),
                  icon: Icons.event_busy,
                  tone: SboxTone.warning,
                  onTap: () => _drillReport(all, from, to, 'Sắp hết hạn / buổi', (r) => r['expiringSoon'] == true,
                      trailing: (r) => [
                            if ('${r['remaining'] ?? ''}'.isNotEmpty) 'còn ${r['remaining']}',
                            if ('${r['expiresAt'] ?? ''}'.isNotEmpty) 'hạn ${r['expiresAt']}',
                          ].join(' · '))),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: TextField(
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: tr('Tìm hội viên'),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onChanged: (s) => setState(() => _q = s),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: tr('Sắp xếp'),
                initialValue: _sort,
                onSelected: (s) => setState(() => _sort = s),
                itemBuilder: (_) => [
                  for (final s in [
                    ('visits', 'Nhiều lượt nhất'),
                    ('hours', 'Nhiều giờ nhất'),
                    ('warn', 'Nhiều cảnh báo'),
                    ('expiring', 'Sắp hết hạn / buổi'),
                  ])
                    PopupMenuItem(value: s.$1, child: Text(tr(s.$2))),
                ],
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: SboxColors.slate300),
                  ),
                  child: const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.sort, size: 18, color: SboxColors.slate600),
                    Icon(Icons.arrow_drop_down, size: 18, color: SboxColors.slate600),
                  ]),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            if (_loading && all.isEmpty)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              Text(tr(_error!), style: const TextStyle(color: SboxColors.danger))
            else if (items.isEmpty)
              _emptyBox(
                icon: Icons.insights,
                title: all.isEmpty ? 'Không có lượt tập trong kỳ' : 'Không tìm thấy hội viên',
                text: all.isEmpty ? 'Đổi khoảng thời gian để xem các kỳ khác.' : 'Thử tên hoặc số điện thoại khác.',
              )
            else if (wide)
              _table(items, from, to)
            else
              for (final r in items) _reportCard(r, from, to),
          ],
        );
      }),
    );
  }

  void _openHistory(Map r, DateTime from, DateTime to) => _showMemberHistory(context,
      customerId: r['customerId'].toString(), name: r['customerName']?.toString() ?? '', from: from, to: to);

  /// Chip → các hội viên trong bảng báo cáo (cùng kỳ) thỏa điều kiện; bấm dòng mở lịch sử tập.
  void _drillReport(List<Map> all, DateTime from, DateTime to, String title, bool Function(Map r) where,
      {required String Function(Map r) trailing, String? note}) {
    final rows = all.where(where).toList();
    showReportDrillSheet(
      context,
      title: title,
      subtitle: '${_dmy.format(from)} – ${_dmy.format(to)}',
      note: note,
      emptyText: 'Không có hội viên',
      rows: [
        for (final r in rows)
          ReportDrillRow(
            title: '${r['customerName'] ?? '—'}',
            subtitle: '${r['phone'] ?? ''} · ${r['visits'] ?? 0} lượt',
            trailing: trailing(r),
            onTap: () => _openHistory(r, from, to),
          ),
      ],
    );
  }

  Widget _reportCard(Map r, DateTime from, DateTime to) {
    final warnings = (r['warnings'] as num?)?.toInt() ?? 0;
    final expiring = r['expiringSoon'] == true;
    final remain = (r['remaining'] ?? '').toString();
    final exp = (r['expiresAt'] ?? '').toString();
    Widget metric(String label, String value) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(value, maxLines: 1, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            Text(tr(label), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
          ]),
        );
    return _Card(
      onTap: () => _openHistory(r, from, to),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(trName(r['customerName']?.toString() ?? ''),
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              Text(
                tr([if ((r['phone'] ?? '').toString().isNotEmpty) r['phone'], 'lần cuối ${r['lastVisit'] ?? ''}']
                    .join(' · ')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: SboxColors.slate500),
              ),
            ]),
          ),
          if (warnings > 0) ...[const SizedBox(width: 6), _Pill('$warnings cảnh báo', SboxTone.danger)],
        ]),
        const SizedBox(height: 8),
        Row(children: [
          metric('Lượt', '${r['visits'] ?? 0}'),
          metric('Ngày tập', '${r['days'] ?? 0}'),
          metric('Tổng giờ', '${r['totalHours'] ?? 0}'),
          metric('TB phút', '${r['avgMinutes'] ?? 0}'),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Icon(expiring ? Icons.warning_amber_rounded : Icons.card_membership,
              size: 15, color: expiring ? SboxColors.warningText : SboxColors.slate500),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              tr([
                (r['package'] ?? '').toString(),
                if (remain.isNotEmpty) remain == 'Không giới hạn' ? remain : 'còn $remain buổi',
                if (exp.isNotEmpty) 'HSD $exp',
              ].join(' · ')),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12.5,
                  color: expiring ? SboxColors.warningText : SboxColors.slate700,
                  fontWeight: expiring ? FontWeight.w600 : FontWeight.w400),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _table(List<Map> items, DateTime from, DateTime to) {
    const head = TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: SboxColors.slate600);
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: SboxColors.slate200),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(builder: (context, c) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: c.maxWidth),
            child: DataTable(
              columnSpacing: 20,
              headingRowHeight: 40,
              dataRowMinHeight: 44,
              dataRowMaxHeight: 52,
              headingRowColor: WidgetStateProperty.all(SboxColors.slate50),
              showCheckboxColumn: false,
              columns: [
                DataColumn(label: Text(tr('Hội viên'), style: head)),
                DataColumn(label: Text(tr('Lượt'), style: head), numeric: true),
                DataColumn(label: Text(tr('Ngày tập'), style: head), numeric: true),
                DataColumn(label: Text(tr('Tổng giờ'), style: head), numeric: true),
                DataColumn(label: Text(tr('TB phút'), style: head), numeric: true),
                DataColumn(label: Text(tr('Cảnh báo'), style: head), numeric: true),
                DataColumn(label: Text(tr('Lần cuối'), style: head)),
                DataColumn(label: Text(tr('Thẻ / gói'), style: head)),
                DataColumn(label: Text(tr('Còn lại'), style: head)),
                DataColumn(label: Text(tr('Hết hạn'), style: head)),
              ],
              rows: [
                for (final r in items)
                  DataRow(
                    onSelectChanged: (_) => _openHistory(r, from, to),
                    cells: [
                      DataCell(Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(trName('${r['customerName'] ?? ''}'), style: const TextStyle(fontWeight: FontWeight.w600)),
                          if ((r['phone'] ?? '').toString().isNotEmpty)
                            Text('${r['phone']}', style: const TextStyle(fontSize: 11.5, color: SboxColors.slate500)),
                        ],
                      )),
                      DataCell(Text('${r['visits'] ?? 0}')),
                      DataCell(Text('${r['days'] ?? 0}')),
                      DataCell(Text('${r['totalHours'] ?? 0}')),
                      DataCell(Text('${r['avgMinutes'] ?? 0}')),
                      DataCell(Text('${r['warnings'] ?? 0}',
                          style: TextStyle(
                              color: ((r['warnings'] as num?) ?? 0) > 0 ? SboxColors.dangerText : null,
                              fontWeight: ((r['warnings'] as num?) ?? 0) > 0 ? FontWeight.w700 : null))),
                      DataCell(Text('${r['lastVisit'] ?? ''}')),
                      DataCell(Text(trLabel('${r['package'] ?? ''}'),
                          style: TextStyle(color: r['expiringSoon'] == true ? SboxColors.warningText : null))),
                      DataCell(Text(tr('${r['remaining'] ?? ''}'))),
                      DataCell(Text('${r['expiresAt'] ?? ''}')),
                    ],
                  ),
              ],
            ),
          ),
        );
      }),
    );
  }
}


// ── Thẻ / gói: bảo lưu, khung giờ ────────────────────────────────────────────

Future<void> _showBalances(BuildContext context, {required String customerId, required String name}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        builder: (ctx, scroll) => _BalancesSheet(customerId: customerId, name: name, scroll: scroll),
      ),
    );

class _BalancesSheet extends StatefulWidget {
  const _BalancesSheet({required this.customerId, required this.name, required this.scroll});
  final String customerId;
  final String name;
  final ScrollController scroll;

  @override
  State<_BalancesSheet> createState() => _BalancesSheetState();
}

class _BalancesSheetState extends State<_BalancesSheet> {
  final _api = ApiService();
  List<Map> _items = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final res = await _api.getGymCustomerBalances(widget.customerId);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is List) {
        _items = (res['data'] as List).whereType<Map>().toList();
        _error = null;
      } else {
        _error = res['message']?.toString() ?? tr('Không tải được thẻ / gói');
      }
    });
  }

  Future<void> _done(Map<String, dynamic> res, String okTitle) async {
    if (!mounted) return;
    if (res['isSuccess'] == true) {
      NotificationOverlayManager().showSuccess(title: okTitle, message: trName(widget.name));
      await _load();
    } else {
      NotificationOverlayManager().showError(title: 'Không lưu được', message: res['message']?.toString() ?? '');
    }
  }

  Future<void> _freeze(Map b) async {
    final daysCtrl = TextEditingController(text: '30');
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Bảo lưu «${b['packageName']}»')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: daysCtrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(labelText: tr('Số ngày bảo lưu'), border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: noteCtrl,
            decoration: InputDecoration(
                labelText: tr('Lý do (ốm, công tác…)'), border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 8),
          Text(
            tr('Trong thời gian bảo lưu khách không check-in được. Hết bảo lưu (hoặc mở sớm) hạn thẻ được cộng '
                'thêm số ngày đã bảo lưu.'),
            style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Bảo lưu'))),
        ],
      ),
    );
    final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
    final note = noteCtrl.text.trim();
    daysCtrl.dispose();
    noteCtrl.dispose();
    if (ok != true) return;
    await _done(await _api.freezeGymBalance(b['id'].toString(), days, note: note), 'Đã bảo lưu thẻ');
  }

  Future<void> _unfreeze(Map b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Mở bảo lưu «${b['packageName']}»?')),
        content: Text(tr('Hạn thẻ được cộng số ngày đã bảo lưu thực tế (tính tròn ngày).')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr('Mở bảo lưu'))),
        ],
      ),
    );
    if (ok != true) return;
    await _done(await _api.unfreezeGymBalance(b['id'].toString()), 'Đã mở bảo lưu');
  }

  Future<void> _hours(Map b) async {
    final ctrl = TextEditingController(text: (b['accessHours'] ?? '').toString());
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Khung giờ tập')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: tr('Giờ được vào'),
              hintText: tr('vd 05:00-16:00'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Text(tr('Thẻ sáng / giờ thấp điểm: quét ngoài khung giờ thì không vào được. Để trống = mọi giờ.'),
              style: const TextStyle(fontSize: 12, color: SboxColors.slate600)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Hủy'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: Text(tr('Lưu'))),
        ],
      ),
    );
    ctrl.dispose();
    if (v == null) return;
    await _done(await _api.setGymBalanceHours(b['id'].toString(), v.isEmpty ? null : v), 'Đã lưu khung giờ');
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Center(
          child: Container(width: 40, height: 4,
              decoration: BoxDecoration(color: SboxColors.slate300, borderRadius: BorderRadius.circular(2))),
        ),
        const SizedBox(height: 12),
        Text(trName(widget.name), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text(tr('Thẻ / gói tập — bảo lưu, khung giờ'), style: const TextStyle(color: SboxColors.slate600)),
        const SizedBox(height: 12),
        if (_loading)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          Text(tr(_error!), style: const TextStyle(color: SboxColors.danger))
        else if (_items.isEmpty)
          _emptyBox(icon: Icons.card_membership, title: 'Chưa có thẻ / gói',
              text: 'Bán thẻ tập / gói buổi cho khách ở màn Bán hàng.')
        else
          for (final b in _items) _balanceCard(b),
      ],
    );
  }

  Widget _balanceCard(Map b) {
    final status = '${b['status']}';
    final (label, tone) = switch (status) {
      'Frozen' => ('Đang bảo lưu', SboxTone.warning),
      'Expired' => ('Hết hạn', SboxTone.danger),
      'OutOfSessions' => ('Hết buổi', SboxTone.danger),
      _ => ('Đang dùng', SboxTone.success),
    };
    final exp = _date(b['expiresAt']);
    final frozenUntil = _date(b['frozenUntil']);
    final hours = (b['accessHours'] ?? '').toString();
    final usable = status == 'Active' || status == 'Frozen';
    return _Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(trLabel('${b['packageName']}'),
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          _Pill(label, tone),
        ]),
        const SizedBox(height: 4),
        Text(
          tr([
            if (b['unlimited'] == true) 'Thẻ thời gian' else 'Còn ${b['remainingSessions']}/${b['totalSessions']} buổi',
            exp == null ? 'không hạn' : 'HSD ${_dmy.format(exp)}',
            if (frozenUntil != null) 'bảo lưu đến ${_dmy.format(frozenUntil)}',
            hours.isEmpty ? 'mọi giờ' : 'giờ tập $hours',
          ].join(' · ')),
          style: const TextStyle(fontSize: 13, color: SboxColors.slate700),
        ),
        if (usable && context.read<PermissionProvider>().canEdit('PosGymCheckIn'))
          Wrap(spacing: 0, children: [
            if (status == 'Frozen')
              TextButton.icon(
                onPressed: () => _unfreeze(b),
                icon: const Icon(Icons.play_circle_outline, size: 18),
                label: Text(tr('Mở bảo lưu')),
              )
            else if (exp != null)
              TextButton.icon(
                onPressed: () => _freeze(b),
                icon: const Icon(Icons.pause_circle_outline, size: 18),
                label: Text(tr('Bảo lưu')),
              ),
            TextButton.icon(
              onPressed: () => _hours(b),
              icon: const Icon(Icons.schedule, size: 18),
              label: Text(tr('Khung giờ')),
            ),
          ]),
      ]),
    );
  }
}

// ── Nhắc gia hạn ─────────────────────────────────────────────────────────────

Future<void> _showExpiring(BuildContext context) {
  // Ô tìm hội viên phía sau đang giữ focus → mở hộp là bàn phím bật lên che danh sách.
  FocusManager.instance.primaryFocus?.unfocus();
  return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(16))),
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.8,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        builder: (ctx, scroll) => _ExpiringSheet(scroll: scroll),
      ),
    );
}

class _ExpiringSheet extends StatefulWidget {
  const _ExpiringSheet({required this.scroll});
  final ScrollController scroll;

  @override
  State<_ExpiringSheet> createState() => _ExpiringSheetState();
}

class _ExpiringSheetState extends State<_ExpiringSheet> {
  final _api = ApiService();
  List<Map> _items = [];
  bool _loading = true;
  String? _error;
  int _days = 7;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final res = await _api.getGymExpiring(days: _days);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['isSuccess'] == true && res['data'] is List) {
        _items = (res['data'] as List).whereType<Map>().toList();
        _error = null;
      } else {
        _error = res['message']?.toString() ?? tr('Không tải được danh sách');
      }
    });
  }

  String _message(Map r) {
    final exp = _date(r['expiresAt']);
    final reason = '${r['reason']}';
    final when = reason.startsWith('Đã')
        ? (reason == 'Đã hết buổi' ? 'đã hết buổi' : 'đã hết hạn${exp == null ? '' : ' ngày ${_dmy.format(exp)}'}')
        : reason.startsWith('Còn') && reason.endsWith('buổi')
            ? 'chỉ còn ${r['remainingSessions']} buổi'
            : 'sẽ hết hạn ngày ${exp == null ? '' : _dmy.format(exp)}';
    return 'Chào ${r['customerName']}, thẻ «${r['packageName']}» của anh/chị $when. '
        'Anh/chị ghé quầy hoặc nhắn lại để gia hạn và tiếp tục tập nhé. Cảm ơn anh/chị!';
  }

  String _digits(String? phone) => (phone ?? '').replaceAll(RegExp(r'\D'), '');

  Future<void> _open(Uri uri) async {
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      NotificationOverlayManager().showError(title: 'Không mở được', message: uri.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Center(
          child: Container(width: 40, height: 4,
              decoration: BoxDecoration(color: SboxColors.slate300, borderRadius: BorderRadius.circular(2))),
        ),
        const SizedBox(height: 12),
        Text(tr('Nhắc gia hạn'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text(tr('Thẻ sắp hết hạn / còn ≤ 2 buổi, hoặc đã hết trong 30 ngày mà chưa mua thẻ mới.'),
            style: const TextStyle(color: SboxColors.slate600)),
        const SizedBox(height: 8),
        Wrap(spacing: 6, children: [
          for (final d in const [7, 14, 30])
            ChoiceChip(
              label: Text(tr('Hết trong $d ngày')),
              selected: _days == d,
              onSelected: (_) {
                _days = d;
                _load();
              },
              visualDensity: VisualDensity.compact,
            ),
        ]),
        const SizedBox(height: 8),
        if (_loading)
          const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
        else if (_error != null)
          Text(tr(_error!), style: const TextStyle(color: SboxColors.danger))
        else if (_items.isEmpty)
          _emptyBox(icon: Icons.verified_outlined, title: 'Không có hội viên cần nhắc', text: 'Mọi thẻ còn hạn dài.')
        else
          for (final r in _items) _row(r),
      ],
    );
  }

  Widget _row(Map r) {
    final phone = _digits(r['phone']?.toString());
    final reason = '${r['reason']}';
    final last = _date(r['lastVisitAt']);
    return _Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(trName('${r['customerName']}'),
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          _Pill(reason, reason.startsWith('Đã') ? SboxTone.danger : SboxTone.warning),
        ]),
        Text(
          tr([
            '${r['packageName']}',
            if (_date(r['expiresAt']) case final e?) 'HSD ${_dmy.format(e)}',
            if (phone.isNotEmpty) phone,
            if (last != null) 'tập gần nhất ${_dmy.format(last)}',
          ].join(' · ')),
          style: const TextStyle(fontSize: 12.5, color: SboxColors.slate600),
        ),
        Wrap(children: [
          // Khách đồng ý gia hạn ngay tại quầy → sang Bán hàng, chọn sẵn khách.
          if ('${r['customerId'] ?? ''}'.isNotEmpty)
            TextButton.icon(
              onPressed: () {
                NavigationNotifier.pendingSellCustomerId.value = '${r['customerId']}';
                Navigator.of(context).popUntil((route) => route.isFirst);
                NavigationNotifier.navigateToModule.value = 'PosSell';
              },
              icon: const Icon(Icons.shopping_cart_outlined, size: 18),
              label: Text(tr('Gia hạn')),
            ),
          if (phone.isNotEmpty)
            TextButton.icon(
              onPressed: () => _open(Uri(scheme: 'tel', path: phone)),
              icon: const Icon(Icons.call_outlined, size: 18),
              label: Text(tr('Gọi')),
            ),
          if (phone.isNotEmpty)
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _message(r)));
                await _open(Uri.parse('https://zalo.me/$phone'));
              },
              icon: const Icon(Icons.chat_outlined, size: 18),
              label: Text(tr('Zalo (đã chép tin)')),
            ),
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _message(r)));
              NotificationOverlayManager().showSuccess(title: 'Đã chép tin nhắn', message: tr(_message(r)));
            },
            icon: const Icon(Icons.copy, size: 18),
            label: Text(tr('Chép tin nhắn')),
          ),
        ]),
      ]),
    );
  }
}
