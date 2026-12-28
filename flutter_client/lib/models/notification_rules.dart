/// «Ai nhận thông báo gì»: chủ cửa hàng bật / tắt từng loại thông báo cho mọi nhân viên, một vai trò hoặc một nhân viên,
/// ở mọi chi nhánh hoặc riêng một chi nhánh.
library;

typedef NotifTopic = ({String code, String name, String desc, int order});
typedef NotifBranch = ({String id, String name});
typedef NotifRole = ({String key, String name});
typedef NotifPerson = ({String id, String name, String roleKey, String? branchId});

/// Đối tượng được đặt.
class NotifTarget {
  const NotifTarget.everyone()
      : role = everyoneKey,
        userId = null;
  const NotifTarget.role(this.role) : userId = null;
  const NotifTarget.person(String this.userId, this.role);

  /// «Vai trò» của quy tắc áp cho mọi nhân viên.
  static const everyoneKey = '*';

  final String role;
  final String? userId;

  bool get isEveryone => userId == null && role == everyoneKey;
}

/// Bộ quy tắc của cửa hàng. Cách xét phải khớp `NotificationRuleSet` ở máy chủ: cụ thể hơn thì thắng — nhân viên, rồi vai trò,
/// rồi mọi nhân viên; ở mỗi bậc, phần riêng của chi nhánh thắng phần của mọi chi nhánh.
class NotificationRuleBook {
  const NotificationRuleBook({
    required this.topics,
    this.branches = const [],
    this.roles = const [],
    this.people = const [],
    Map<String, bool> rules = const {},
  }) : _rules = rules;

  factory NotificationRuleBook.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> rows(String key) =>
        [for (final e in (json[key] as List?) ?? const []) if (e is Map) Map<String, dynamic>.from(e)];
    String? id(Object? v) => (v?.toString() ?? '').isEmpty ? null : v.toString();
    return NotificationRuleBook(
      topics: [
        for (final t in rows('topics'))
          (code: '${t['code']}', name: '${t['name'] ?? ''}', desc: '${t['description'] ?? ''}', order: (t['order'] as num?)?.toInt() ?? 0),
      ]..sort((a, b) => a.order.compareTo(b.order)),
      branches: [for (final b in rows('branches')) (id: '${b['id']}', name: '${b['name'] ?? ''}'.trim())],
      roles: [
        for (final r in rows('roles')) (key: '${r['key']}', name: '${r['name'] ?? ''}'),
      ],
      people: [
        for (final p in rows('people'))
          (id: '${p['id']}', name: '${p['name'] ?? ''}', roleKey: '${p['roleKey'] ?? ''}', branchId: id(p['branchId'])),
      ],
      rules: {
        for (final r in rows('rules'))
          _key(id(r['branchId']), id(r['userId']), '${r['role'] ?? ''}', '${r['category']}'): r['enabled'] == true,
      },
    );
  }

  final List<NotifTopic> topics;

  /// Rỗng khi cửa hàng có không quá một chi nhánh.
  final List<NotifBranch> branches;
  final List<NotifRole> roles;
  final List<NotifPerson> people;
  final Map<String, bool> _rules;

  static String _key(String? branch, String? user, String? role, String code) =>
      '${branch ?? ''}|${user != null ? 'u:$user' : 'r:$role'}|$code'.toLowerCase();

  static Iterable<({String? branch, String? user, String? role})> _levels(NotifTarget t, String? branch) sync* {
    if (t.userId != null) {
      if (branch != null) yield (branch: branch, user: t.userId, role: null);
      yield (branch: null, user: t.userId, role: null);
    }
    if (t.role.isNotEmpty && t.role != NotifTarget.everyoneKey) {
      if (branch != null) yield (branch: branch, user: null, role: t.role);
      yield (branch: null, user: null, role: t.role);
    }
    if (branch != null) yield (branch: branch, user: null, role: NotifTarget.everyoneKey);
    yield (branch: null, user: null, role: NotifTarget.everyoneKey);
  }

  /// Đặt riêng đúng cho đối tượng này; null = theo mức chung.
  bool? own(NotifTarget t, String? branch, String code) {
    final l = _levels(t, branch).first;
    return _rules[_key(l.branch, l.user, l.role, code)];
  }

  /// Giá trị nhận từ các mức chung hơn khi không đặt riêng.
  bool inherited(NotifTarget t, String? branch, String code) {
    for (final l in _levels(t, branch).skip(1)) {
      final set = _rules[_key(l.branch, l.user, l.role, code)];
      if (set != null) return set;
    }
    return true;
  }

  bool isOn(NotifTarget t, String? branch, String code) => own(t, branch, code) ?? inherited(t, branch, code);

  /// Chi nhánh đang khác với mức «Mọi chi nhánh» của đối tượng này (do đặt riêng ở chi nhánh, cho họ hoặc cho vai trò của họ).
  List<String> branchesDiffering(NotifTarget t, String code) {
    final base = isOn(t, null, code);
    return [for (final b in branches) if (isOn(t, b.id, code) != base) b.name];
  }

  /// Bản sau khi đặt (hiện ngay trong lúc chờ máy chủ): giá trị trùng mức chung thì bỏ phần riêng, như máy chủ lưu.
  NotificationRuleBook withValues(NotifTarget t, String? branch, Map<String, bool> values) {
    final next = {..._rules};
    final l = _levels(t, branch).first;
    for (final e in values.entries) {
      final key = _key(l.branch, l.user, l.role, e.key);
      if (e.value == inherited(t, branch, e.key)) {
        next.remove(key);
      } else {
        next[key] = e.value;
      }
    }
    return NotificationRuleBook(topics: topics, branches: branches, roles: roles, people: people, rules: next);
  }
}
