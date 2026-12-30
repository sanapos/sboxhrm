import 'package:flutter/material.dart';

import '../../l10n/app_tr.dart';
import '../../models/notification_rules.dart';
import '../../services/api_service.dart';
import '../../utils/vn_search.dart';
import '../../widgets/notifications/branch_choice_bar.dart';
import '../../widgets/sbox/sbox_ui.dart';
import '../../widgets/settings/settings_page.dart';
import '../notification_settings_screen.dart' show NotifGroup;

/// «Ai nhận thông báo gì» (chỉ chủ cửa hàng): bật / tắt từng loại cho mọi nhân viên, một vai trò hoặc một nhân viên, ở mọi chi
/// nhánh hoặc riêng một chi nhánh. Đổi là lưu ngay.
class NotificationRulesScreen extends StatefulWidget {
  const NotificationRulesScreen({super.key});

  @override
  State<NotificationRulesScreen> createState() => _NotificationRulesScreenState();
}

class _NotificationRulesScreenState extends State<NotificationRulesScreen> {
  static const _firstPeople = 20;

  final _api = ApiService();
  final _search = TextEditingController();

  /// Trang con (công tắc của một đối tượng) nghe chung: lưu xong hay hỏng đều thấy đúng giá trị.
  final _book = ValueNotifier<NotificationRuleBook?>(null);
  String? _error;
  String? _branchId;
  bool _allPeople = false;

  /// Các lần lưu chạy nối tiếp để lần bấm sau không bị lần trước ghi đè.
  Future<void> _queue = Future.value();
  int _waiting = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    _book.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_error != null) setState(() => _error = null);
    final r = await _api.getNotificationRules();
    if (!mounted) return;
    if (r['isSuccess'] == true && r['data'] is Map) {
      setState(() => _book.value = NotificationRuleBook.fromJson(Map<String, dynamic>.from(r['data'] as Map)));
    } else if (_book.value == null) {
      setState(() => _error = r['message']?.toString() ?? 'Không tải được thiết lập thông báo');
    }
  }

  void _set(NotifTarget t, String? branchId, Map<String, bool> values) {
    if (values.isEmpty) return;
    setState(() => _book.value = _book.value!.withValues(t, branchId, values));
    _waiting++;
    _queue = _queue.then((_) async {
      final r = await _api.saveNotificationRules(
          branchId: branchId, role: t.userId == null ? t.role : null, userId: t.userId, values: values);
      _waiting--;
      if (!mounted) return;
      if (r['isSuccess'] == true) {
        // Còn lần lưu khác đang chờ thì giữ bản đang hiện, không thì công tắc vừa bấm nháy về cũ.
        if (_waiting == 0 && r['data'] is Map) {
          setState(() => _book.value = NotificationRuleBook.fromJson(Map<String, dynamic>.from(r['data'] as Map)));
        }
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr(r['message']?.toString() ?? 'Không lưu được. Thông báo vẫn nhận như cũ.')),
        backgroundColor: SboxColors.danger,
        behavior: SnackBarBehavior.floating,
      ));
      await _load();
    });
  }

  void _open(NotifTarget t, String title) => Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => _RuleSwitchesPage(
          title: title,
          branchId: _branchId,
          target: t,
          book: _book,
          onChanged: (values) => _set(t, _branchId, values),
        ),
      ));

  @override
  Widget build(BuildContext context) {
    final book = _book.value;
    return Scaffold(
      appBar: AppBar(title: Text(tr('Ai nhận thông báo gì'))),
      body: SettingsPage(
        title: 'Ai nhận thông báo gì',
        subtitle: 'Tắt loại nào thì người đó không được báo loại đó, vẫn xem lại được trong mục Thông báo',
        icon: Icons.rule_rounded,
        loading: book == null && _error == null,
        error: _error,
        onRetry: _load,
        children: book == null ? const [] : _sections(book),
      ),
    );
  }

  List<Widget> _sections(NotificationRuleBook book) {
    final q = _search.text;
    final roleNames = {for (final r in book.roles) r.key.toLowerCase(): r.name};
    final branchNames = {for (final b in book.branches) b.id: b.name};
    final found = [
      for (final p in book.people)
        if (vnContains(p.name, q) || vnContains(roleNames[p.roleKey.toLowerCase()], q)) p,
    ];
    // Đang xem một chi nhánh: người của chi nhánh đó lên trước.
    final people = _branchId == null
        ? found
        : [...found.where((p) => p.branchId == _branchId), ...found.where((p) => p.branchId != _branchId)];
    final shown = _allPeople ? people : people.take(_firstPeople).toList();
    // Người chưa gắn chi nhánh thì theo phần đặt của mọi chi nhánh.
    final here = [for (final p in book.people) if (_branchId == null || (p.branchId ?? _branchId) == _branchId) p];
    int count(String role) => here.where((p) => p.roleKey.toLowerCase() == role.toLowerCase()).length;
    return [
      if (book.branches.isNotEmpty)
        BranchChoiceBar(
          branches: book.branches,
          value: _branchId,
          onChanged: (id) => setState(() => _branchId = id),
        ),
      SettingsNote(
        _branchId == null
            ? 'Không áp dụng cho chủ cửa hàng. Nhân viên đặt riêng thắng vai trò, vai trò thắng «Mọi nhân viên».'
            : 'Đang đặt riêng cho ${branchNames[_branchId] ?? ''}. Loại không đặt riêng thì theo phần «Mọi chi nhánh».',
        icon: Icons.info_outline_rounded,
      ),
      SettingsSection(
        title: 'Theo vai trò',
        icon: Icons.badge_outlined,
        children: [
          _row(book, const NotifTarget.everyone(), 'Mọi nhân viên', '${here.length} người'),
          for (final r in book.roles) _row(book, NotifTarget.role(r.key), trRole(r.name), '${count(r.key)} người'),
        ],
      ),
      SettingsSection(
        title: 'Từng nhân viên',
        subtitle: 'Đặt riêng cho một người, khác với vai trò của họ',
        icon: Icons.person_outline_rounded,
        children: [
          if (book.people.length > 8)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 8),
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  hintText: tr('Tìm theo tên hoặc vai trò'),
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
          for (final p in shown)
            _row(
              book,
              NotifTarget.person(p.id, p.roleKey),
              p.name,
              [
                trRole(roleNames[p.roleKey.toLowerCase()] ?? p.roleKey),
                if (branchNames[p.branchId] != null) branchNames[p.branchId]!,
              ].join(' · '),
            ),
          if (people.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(tr(q.trim().isEmpty ? 'Chưa có tài khoản nhân viên' : 'Không tìm thấy nhân viên'),
                  textAlign: TextAlign.center, style: const TextStyle(color: SboxColors.slate500)),
            ),
          if (people.length > shown.length)
            TextButton(
              onPressed: () => setState(() => _allPeople = true),
              child: Text(tr('Xem thêm ${people.length - shown.length} người')),
            ),
        ],
      ),
    ];
  }

  Widget _row(NotificationRuleBook book, NotifTarget t, String name, String sub) {
    final codes = [for (final x in book.topics) if (!NotifGroup.isHidden(x.code)) x.code];
    final off = codes.where((c) => !book.isOn(t, _branchId, c)).length;
    final own = codes.any((c) => book.own(t, _branchId, c) != null);
    // Đang xem «Mọi chi nhánh»: có chi nhánh đặt khác thì phải nói, không thì «Nhận đủ» là sai với chi nhánh đó.
    final byBranch = _branchId == null && codes.any((c) => book.branchesDiffering(t, c).isNotEmpty);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Divider(height: 1, color: SboxColors.divider),
      InkWell(
        onTap: () => _open(t, name),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(trLabel(name), style: const TextStyle(fontWeight: FontWeight.w700, color: SboxColors.slate800)),
                Text(tr(sub), style: const TextStyle(fontSize: 12.5, color: SboxColors.slate500)),
              ]),
            ),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(
                tr(off == 0 ? 'Nhận đủ' : 'Tắt $off loại'),
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: off == 0 ? SboxColors.slate500 : SboxColors.warningText),
              ),
              if (byBranch)
                Text(tr('Có chi nhánh đặt khác'), style: const TextStyle(fontSize: 12, color: SboxColors.warningText))
              else if (own && !t.isEveryone)
                Text(tr('Đặt riêng'), style: const TextStyle(fontSize: 12, color: SboxColors.slate500)),
            ]),
            const Icon(Icons.chevron_right_rounded, color: SboxColors.slate400),
          ]),
        ),
      ),
    ]);
  }
}

/// Công tắc từng loại của một đối tượng (mọi nhân viên / vai trò / một người) ở một chi nhánh hoặc mọi chi nhánh.
class _RuleSwitchesPage extends StatelessWidget {
  const _RuleSwitchesPage({
    required this.title,
    required this.branchId,
    required this.target,
    required this.book,
    required this.onChanged,
  });

  final String title;
  final String? branchId;
  final NotifTarget target;
  final ValueNotifier<NotificationRuleBook?> book;
  final ValueChanged<Map<String, bool>> onChanged;

  /// Mức rộng nhất, không còn mức chung nào để theo.
  bool get _top => target.isEveryone && branchId == null;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr(title))),
        body: ValueListenableBuilder(
          valueListenable: book,
          builder: (_, value, __) => value == null ? const SboxLoading() : _page(value),
        ),
      );

  Widget _page(NotificationRuleBook b) {
    final topics = [for (final t in b.topics) if (!NotifGroup.isHidden(t.code)) t];
    final own = [for (final t in topics) if (b.own(target, branchId, t.code) != null) t.code];
    final where = b.branches.where((x) => x.id == branchId).map((x) => x.name).firstOrNull;
    return SettingsPage(
      title: title,
      subtitle: where == null ? 'Tự lưu khi bật / tắt' : 'Chỉ ở $where · tự lưu khi bật / tắt',
      icon: target.userId == null ? Icons.badge_outlined : Icons.person_outline_rounded,
      headerActions: [
        if (own.isNotEmpty && !_top)
          TextButton(
            onPressed: () => onChanged({for (final c in own) c: b.inherited(target, branchId, c)}),
            child: Text(tr('Bỏ đặt riêng')),
          ),
      ],
      children: [
        for (final g in NotifGroup.visible) ..._group(b, g, [for (final t in topics) if (NotifGroup.of(t.code) == g) t]),
      ],
    );
  }

  List<Widget> _group(NotificationRuleBook b, NotifGroup g, List<NotifTopic> topics) {
    if (topics.isEmpty) return const [];
    final on = topics.where((t) => b.isOn(target, branchId, t.code)).length;
    return [
      SettingsSection(
        title: g.title,
        subtitle: '$on/${topics.length} đang bật',
        icon: g.icon,
        trailing: Switch(value: on > 0, onChanged: (v) => onChanged({for (final t in topics) t.code: v})),
        children: [
          for (final t in topics)
            SettingsTile(
              label: t.name,
              help: _help(b, t),
              control: Switch(
                value: b.isOn(target, branchId, t.code),
                onChanged: (v) => onChanged({t.code: v}),
              ),
            ),
        ],
      ),
    ];
  }

  String? _help(NotificationRuleBook b, NotifTopic t) {
    final own = !_top && b.own(target, branchId, t.code) != null;
    final differ = branchId == null ? b.branchesDiffering(target, t.code).join(', ') : '';
    final lines = [
      if (t.desc.isNotEmpty) tr(t.desc),
      if (own)
        tr(b.inherited(target, branchId, t.code) ? 'Đặt riêng — mức chung đang bật' : 'Đặt riêng — mức chung đang tắt'),
      if (differ.isNotEmpty)
        tr(b.isOn(target, null, t.code) ? 'Đang tắt ở $differ' : 'Đang bật ở $differ'),
    ];
    return lines.isEmpty ? null : lines.join('\n');
  }
}
