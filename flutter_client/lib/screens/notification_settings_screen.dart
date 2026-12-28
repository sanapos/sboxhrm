import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config/sbox_app_variant.dart';
import '../l10n/app_tr.dart';
import '../providers/auth_provider.dart';
import '../providers/permission_provider.dart';
import '../services/api_service.dart';
import '../services/notification_preferences_cache.dart';
import '../utils/notification_group_settings.dart';
import '../utils/store_role_helper.dart';
import '../widgets/notifications/pos_owner_alerts_card.dart';
import '../widgets/notifications/push_settings_card.dart';
import '../widgets/sbox/sbox_ui.dart';
import '../widgets/settings/settings_page.dart';
import 'notifications/notification_rules_screen.dart';

/// Nhóm thông báo trên màn thiết lập (gom các mã loại thông báo của server).
class NotifGroup {
  const NotifGroup(this.title, this.desc, this.icon, this.codes);
  final String title;
  final String desc;
  final IconData icon;
  final List<String> codes;

  /// `pos`: máy chủ cũ chưa tách nhóm.
  static const _sales = NotifGroup('Bán hàng', 'Đơn khách đặt, đơn vừa thu tiền, kho hàng, cảnh báo', Icons.point_of_sale_rounded,
      ['pos', 'pos_table', 'pos_sale', 'pos_stock', 'pos_alert']);
  static const _system =
      NotifGroup('Hệ thống', 'Cảnh báo bảo mật (đổi tài khoản nhận tiền…), thông báo hệ thống', Icons.shield_outlined, ['system']);

  static const all = <NotifGroup>[
    NotifGroup('Chấm công & ca', 'Chấm công, chấm đi đường, máy chấm công, ca làm việc', Icons.fingerprint_rounded,
        ['attendance', 'mobile_attendance', 'travel_attendance', 'device', 'shift']),
    NotifGroup('Đơn từ & phê duyệt', 'Nghỉ phép, tăng ca, công tác, yêu cầu cần duyệt', Icons.approval_rounded,
        ['leave', 'overtime', 'approval', 'business_trip']),
    NotifGroup('Lương & tài chính', 'Phiếu lương, phiếu phạt, thu chi', Icons.payments_rounded, ['payroll', 'penalty', 'transaction']),
    NotifGroup('Công việc & nội bộ', 'Công việc, KPI, bản tin nội bộ, nhân sự, suất ăn', Icons.task_alt_rounded,
        ['task', 'kpi', 'internal_comm', 'communication', 'feedback', 'production', 'hr', 'meal']),
    _sales,
    _system,
  ];

  /// SBOX BOSS xem chuyện bán hàng trước.
  static final _bossGroups = [_sales, ...all.where((g) => g != _sales)];

  /// App SBOX POS không có chức năng nhân sự: không hiện công tắc chấm công, nghỉ phép, lương, KPI.
  static const _posGroups = <NotifGroup>[
    _sales,
    NotifGroup('Thu chi', 'Phiếu thu, phiếu chi', Icons.payments_rounded, ['transaction']),
    _system,
  ];

  static List<NotifGroup> get visible => SboxAppVariant.standalonePos
      ? _posGroups
      : SboxAppVariant.bossApp
          ? _bossGroups
          : all;

  /// Mã thuộc nhóm nhân sự, bị ẩn ở app này (vẫn giữ nguyên giá trị đã lưu).
  static bool isHidden(String code) =>
      SboxAppVariant.standalonePos &&
      all.any((g) => g.codes.contains(code)) &&
      !_posGroups.any((g) => g.codes.contains(code));

  /// Nhóm của 1 mã; mã lạ cho vào «Hệ thống».
  static NotifGroup of(String code) =>
      visible.firstWhere((g) => g.codes.contains(code), orElse: () => visible.last);
}

class _Pref {
  _Pref(this.code, this.name, this.desc, this.order, this.enabled, this.locked);
  final String code;
  final String name;
  final String desc;
  final int order;

  /// Lựa chọn của chính mình.
  bool enabled;

  /// Chủ cửa hàng đã tắt loại này cho mình: không tự bật lại được.
  final bool locked;

  bool get on => enabled && !locked;
}

/// Thiết lập thông báo của chính mình (mỗi người tự bật / tắt).
class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({super.key, this.showPushCard = true});

  /// Thẻ cài đặt thông báo đẩy của máy này (ẩn trong test).
  final bool showPushCard;

  @override
  State<NotificationSettingsScreen> createState() => _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState extends State<NotificationSettingsScreen> {
  final _api = ApiService();
  List<_Pref> _prefs = [];
  Map<String, bool> _saved = {};
  bool _loading = true;
  String? _error;
  Timer? _debounce;

  /// Các lần lưu chạy nối tiếp: mỗi lần chỉ gửi loại khác với lần lưu trước nên phải biết lần trước xong hay hỏng.
  Future<void> _queue = Future.value();

  Map<String, bool> get _current => {for (final p in _prefs) p.code: p.enabled};

  @override
  void dispose() {
    _debounce?.cancel();
    if (_current.toString() != _saved.toString()) _save(quiet: true);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final r = await _api.getNotificationPreferences();
    if (!mounted) return;
    if (r['isSuccess'] == true && r['data'] is List) {
      final list = (r['data'] as List).whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
      setState(() {
        _prefs = [
          for (final e in list)
            _Pref('${e['categoryCode'] ?? ''}', '${e['categoryDisplayName'] ?? ''}', '${e['categoryDescription'] ?? ''}',
                (e['displayOrder'] as num?)?.toInt() ?? 0, e['isEnabled'] != false, e['lockedOff'] == true),
        ]..sort((a, b) => a.order.compareTo(b.order));
        _saved = _current;
        _loading = false;
      });
      NotificationPreferencesCache.instance.applyFromPreferenceList(list);
      await NotificationGroupSettings.syncFromPreferenceList(list);
    } else {
      setState(() {
        _loading = false;
        _error = r['message']?.toString() ?? 'Không tải được thiết lập thông báo';
      });
    }
  }

  /// Bật / tắt là tự lưu (như thẻ «Đẩy lên điện thoại») — gom các lần bấm liền nhau thành 1 lần gửi.
  void _changed(VoidCallback change) {
    setState(change);
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 700), _save);
  }

  Future<void> _save({bool quiet = false}) => _queue = _queue.then((_) => _saveChanged(quiet));

  Future<void> _saveChanged(bool quiet) async {
    final snapshot = _current;
    final changed = [
      for (final e in snapshot.entries)
        if (_saved[e.key] != e.value) {'categoryCode': e.key, 'isEnabled': e.value},
    ];
    if (changed.isEmpty) return;
    final r = await _api.updateNotificationPreferences(changed);
    if (r['isSuccess'] == true) {
      _saved = snapshot;
      final all = [for (final e in snapshot.entries) {'categoryCode': e.key, 'isEnabled': e.value}];
      NotificationPreferencesCache.instance.applyFromPreferenceList(all);
      await NotificationGroupSettings.syncFromPreferenceList(all);
    } else if (!quiet && mounted) {
      // Lưu hỏng: trả công tắc về như đã lưu để không hiểu nhầm.
      setState(() {
        for (final p in _prefs) {
          p.enabled = _saved[p.code] ?? p.enabled;
        }
      });
      _toast(r['message']?.toString() ?? 'Không lưu được. Thông báo vẫn nhận như cũ.', error: true);
    }
  }

  void _toast(String m, {bool error = false}) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr(m)),
        backgroundColor: error ? SboxColors.danger : null,
        behavior: SnackBarBehavior.floating,
      ));

  /// Loại hiện trên màn này; loại bị ẩn giữ nguyên giá trị đã lưu.
  List<_Pref> get _shown => _prefs.where((p) => !NotifGroup.isHidden(p.code)).toList();

  void _setAll(bool v) => _changed(() => _switch(_shown, v));

  /// Loại chủ đã khóa giữ nguyên lựa chọn của mình, để khi chủ mở lại thì về đúng như cũ.
  static void _switch(Iterable<_Pref> items, bool v) {
    for (final p in items.where((p) => !p.locked)) {
      p.enabled = v;
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    final on = shown.where((p) => p.on).length;
    // Phần của cả cửa hàng: chủ đặt; người sửa được Thiết lập SBOX chỉ xem cảnh báo cho chủ (máy chủ kiểm lại).
    final owner = widget.showPushCard &&
        StoreRoleHelper.isFullAccess(Provider.of<AuthProvider>(context, listen: false).userRole);
    final canStoreAlerts = widget.showPushCard &&
        Provider.of<PermissionProvider>(context, listen: false).canEdit('SettingsHub');
    return SettingsPage(
      title: 'Thông báo',
      subtitle: 'Chọn loại thông báo bạn muốn nhận — áp dụng cho tài khoản của bạn trên mọi thiết bị',
      icon: Icons.notifications_active_outlined,
      loading: _loading,
      error: _error,
      onRetry: _load,
      headerActions: [
        PopupMenuButton<bool>(
          tooltip: tr('Bật / tắt tất cả'),
          icon: const Icon(Icons.more_vert_rounded),
          onSelected: _setAll,
          itemBuilder: (_) => [
            PopupMenuItem(value: true, child: Text(tr('Bật tất cả'))),
            PopupMenuItem(value: false, child: Text(tr('Tắt tất cả'))),
          ],
        ),
      ],
      children: [
        if (widget.showPushCard) const PushSettingsCard(),
        if (owner)
          SettingsSection(
            title: 'Thông báo của nhân viên',
            subtitle: 'Chủ cửa hàng chọn ai được báo loại nào',
            icon: Icons.groups_rounded,
            children: [
              SettingsLinkTile(
                icon: Icons.rule_rounded,
                label: 'Ai nhận thông báo gì',
                help: 'Bật / tắt từng loại theo chi nhánh, vai trò hoặc từng nhân viên',
                onTap: () => Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => const NotificationRulesScreen())),
              ),
            ],
          ),
        if (shown.isNotEmpty)
          SettingsNote('Đang nhận $on/${shown.length} loại · tự lưu khi bật / tắt. Loại đã tắt vẫn xem lại được trong mục Thông báo, chỉ không báo lên điện thoại và không tính vào số chưa đọc.',
              icon: Icons.info_outline_rounded),
        for (final g in NotifGroup.visible) ...[
          if (_group(g) case final section?) section,
          if (g == NotifGroup._sales && canStoreAlerts) const PosOwnerAlertsCard(),
        ],
      ],
    );
  }

  Widget? _group(NotifGroup g) {
    final items = _shown.where((p) => NotifGroup.of(p.code) == g).toList();
    if (items.isEmpty) return null;
    final onCount = items.where((p) => p.on).length;
    return SettingsSection(
      title: g.title,
      subtitle: '$onCount/${items.length} đang bật',
      icon: g.icon,
      trailing: Switch(
        value: onCount > 0,
        onChanged: items.every((p) => p.locked) ? null : (v) => _changed(() => _switch(items, v)),
      ),
      children: [
        for (final p in items)
          SettingsTile(
            label: p.name,
            help: p.locked ? 'Chủ cửa hàng đã tắt loại này cho bạn' : (p.desc.isEmpty ? null : p.desc),
            control: Switch(value: p.on, onChanged: p.locked ? null : (v) => _changed(() => p.enabled = v)),
          ),
      ],
    );
  }
}
