import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';

/// Một chi nhánh người dùng được thao tác.
class BranchOption {
  const BranchOption({
    required this.id,
    required this.code,
    required this.name,
    required this.isHeadquarter,
    required this.isActive,
  });

  final String id;
  final String code;
  final String name;
  final bool isHeadquarter;
  final bool isActive;

  factory BranchOption.fromJson(Map m) => BranchOption(
        id: m['id']?.toString() ?? '',
        code: m['code']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        isHeadquarter: m['isHeadquarter'] == true,
        isActive: m['isActive'] != false,
      );
}

/// Chi nhánh đang làm việc của phiên: vừa là chi nhánh XEM dữ liệu (mọi màn hình lọc theo nó,
/// server tự lọc qua header X-Branch-Id) vừa là chi nhánh THAO TÁC (bán hàng, kho, thu chi gắn vào nó).
/// [allId] = "Tất cả chi nhánh": xem gộp; khi ghi dùng trụ sở / chi nhánh mặc định ([writeBranchId]).
/// Lưu lựa chọn trên máy; server luôn kiểm quyền lại.
class BranchSession extends ChangeNotifier {
  BranchSession._();
  static final BranchSession instance = BranchSession._();

  static const _prefKey = 'branch_session_current';
  static const _contextKey = 'branch_session_context';

  /// Giá trị đặc biệt: đang xem tất cả chi nhánh được phép.
  static const allId = '__all__';

  bool usesBranches = false;
  bool canSeeAll = true;
  String? headquarterId;
  String? currentId;
  List<BranchOption> branches = const [];
  bool _loaded = false;

  bool get loaded => _loaded;

  /// Lần hỏi gần nhất hỏng vì mất mạng / máy chủ bận: đang tự hỏi lại.
  bool _offline = false;
  bool get offline => _offline;

  /// Mỗi lần tải / đăng xuất tăng một: kết quả về muộn của lần trước bị bỏ (đăng xuất xong mới có trả lời).
  int _run = 0;
  int _attempt = 0;
  Timer? _retry;

  /// Khoảng chờ lần hỏi lại đầu tiên, gấp đôi mỗi lần, tối đa 60 giây.
  @visibleForTesting
  static Duration retryBase = const Duration(seconds: 5);

  /// Có nên hiện bộ chọn chi nhánh (dùng chi nhánh và có ≥ 2 chi nhánh được phép).
  bool get showSwitcher => usesBranches && branches.length > 1;

  /// Đang xem tất cả chi nhánh.
  bool get isAll => usesBranches && currentId == allId;

  /// Chi nhánh lọc dữ liệu XEM — null = không lọc (chưa dùng chi nhánh / đang xem tất cả).
  String? get viewBranchId => usesBranches && !isAll ? currentId : null;

  /// Chi nhánh ghi chứng từ — khi đang xem tất cả thì dùng trụ sở (hoặc chi nhánh đầu tiên).
  String? get writeBranchId {
    if (!usesBranches) return null;
    if (!isAll) return currentId;
    if (headquarterId != null && branches.any((b) => b.id == headquarterId)) return headquarterId;
    return branches.isNotEmpty ? branches.first.id : null;
  }

  /// Tên hiển thị của lựa chọn hiện tại ("Tất cả chi nhánh" hoặc tên chi nhánh).
  String get currentLabel => isAll ? 'Tất cả chi nhánh' : (current?.name ?? 'Chọn chi nhánh');

  BranchOption? get current {
    for (final b in branches) {
      if (b.id == currentId) return b;
    }
    return null;
  }

  String nameOf(String? id) {
    if (id == allId) return 'Tất cả chi nhánh';
    for (final b in branches) {
      if (b.id == id) return b.name;
    }
    return '—';
  }

  /// Tải ngữ cảnh chi nhánh sau khi đăng nhập / đổi cửa hàng.
  ///
  /// Mở app lúc mất mạng: dùng ngữ cảnh của lần trước và tự hỏi lại tới khi được. Trước đây cả phiên không còn nút chọn
  /// chi nhánh, việc ghi không kèm chi nhánh nên rơi vào trụ sở.
  Future<void> load() async {
    _retry?.cancel();
    final run = ++_run;
    final r = await ApiService().getBranchContext();
    if (run != _run) return;
    final d = r['data'];
    if (r['isSuccess'] == true && d is Map) {
      _attempt = 0;
      _offline = false;
      await _apply(d, run);
      if (run == _run) await _remember(d);
      return;
    }
    _offline = _isTemporary(r);
    if (_offline) {
      final seconds = retryBase * (1 << (_attempt > 4 ? 4 : _attempt));
      _attempt++;
      _retry = Timer(seconds > const Duration(seconds: 60) ? const Duration(seconds: 60) : seconds, load);
      final saved = _loaded ? null : await _recall();
      if (run != _run) return;
      if (saved != null) {
        await _apply(saved, run);
        return;
      }
    }
    _loaded = true;
    notifyListeners();
  }

  /// Có mạng lại (kết nối realtime nối được, mở lại app): hỏi ngay, không chờ hết khoảng hẹn.
  void retryNow() {
    if (!_offline) return;
    _attempt = 0;
    unawaited(load());
  }

  static bool _isTemporary(Map<String, dynamic> r) {
    final code = r['statusCode'];
    return r['errorKind'] != null || (code is int && (code >= 500 || code == 429));
  }

  /// Tài khoản + cửa hàng đang đăng nhập: ngữ cảnh lưu lại chỉ dùng đúng cho phiên đó.
  static Future<String?> _owner() async {
    try {
      final parts = (await ApiService().getStoredToken() ?? '').split('.');
      if (parts.length != 3) return null;
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      final user = claims['http://schemas.xmlsoap.org/ws/2005/05/identity/claims/nameidentifier'];
      return user == null ? null : '$user:${claims['storeId'] ?? ''}';
    } catch (_) {
      return null;
    }
  }

  static Future<void> _remember(Map d) async {
    try {
      final owner = await _owner();
      if (owner == null) return;
      await (await SharedPreferences.getInstance()).setString(_contextKey, jsonEncode({'owner': owner, 'data': d}));
    } catch (_) {}
  }

  static Future<Map?> _recall() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_contextKey);
      if (raw == null) return null;
      final m = jsonDecode(raw);
      return m is Map && m['data'] is Map && m['owner'] == await _owner() ? m['data'] as Map : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _apply(Map d, int run) async {
    usesBranches = d['usesBranches'] == true;
    canSeeAll = d['canSeeAllBranches'] != false;
    headquarterId = d['headquarterBranchId']?.toString();
    branches = [
      for (final b in (d['branches'] as List? ?? const []))
        if (b is Map) BranchOption.fromJson(b),
    ];
    if (!usesBranches) {
      currentId = null;
      ApiService.currentBranchId = null;
    } else {
      String? saved;
      try {
        saved = (await SharedPreferences.getInstance()).getString(_prefKey);
      } catch (_) {}
      if (run != _run) return;
      final next = resolveInitial(
        saved: saved,
        serverCurrent: d['currentBranchId']?.toString(),
        branchIds: branches.map((b) => b.id).toList(),
        canSeeAll: canSeeAll,
      );
      // Ngữ cảnh tải xong lúc đang bán: lưu giỏ dở theo chi nhánh cũ rồi mới đổi.
      if (next != currentId) await _runBeforeSwitch();
      currentId = next;
      ApiService.currentBranchId = _header(currentId);
    }
    _loaded = true;
    notifyListeners();
  }

  /// Mặc định khi mở app: lựa chọn đã lưu (còn hợp lệ) → người xem toàn cửa hàng: tất cả chi nhánh →
  /// chi nhánh của mình (server trả) → chi nhánh đầu tiên.
  @visibleForTesting
  static String? resolveInitial({
    required String? saved,
    required String? serverCurrent,
    required List<String> branchIds,
    required bool canSeeAll,
  }) {
    final multi = branchIds.length > 1;
    if (saved == allId && multi) return allId;
    if (saved != null && branchIds.contains(saved)) return saved;
    if (canSeeAll && multi) return allId;
    if (serverCurrent != null && branchIds.contains(serverCurrent)) return serverCurrent;
    return branchIds.isNotEmpty ? branchIds.first : null;
  }

  static String? _header(String? id) => id == allId ? 'all' : id;

  /// Màn đang mở phải lưu việc dở dang TRƯỚC khi đổi chi nhánh (mọi lệnh gọi sau đó đi theo chi nhánh mới).
  /// Trả về lý do nếu chưa đổi được, null nếu đã xong.
  final List<Future<String?> Function()> _beforeSwitch = [];
  void addBeforeSwitch(Future<String?> Function() f) => _beforeSwitch.add(f);
  void removeBeforeSwitch(Future<String?> Function() f) => _beforeSwitch.remove(f);

  Future<String?> _runBeforeSwitch() async {
    for (final f in List.of(_beforeSwitch)) {
      final reason = await f();
      if (reason != null) return reason;
    }
    return null;
  }

  bool _switching = false;

  /// Đổi chi nhánh. Trả về null khi đã đổi, hoặc lý do chưa đổi được (giữ nguyên chi nhánh cũ).
  Future<String?> select(String id) async {
    if (id == currentId) return null;
    if (_switching) return 'Đang đổi chi nhánh, chờ một chút';
    _switching = true;
    try {
      final reason = await _runBeforeSwitch();
      if (reason != null) return reason;
    } finally {
      _switching = false;
    }
    currentId = id;
    ApiService.currentBranchId = _header(id);
    try {
      await (await SharedPreferences.getInstance()).setString(_prefKey, id);
    } catch (_) {}
    notifyListeners();
    return null;
  }

  void clear() {
    _retry?.cancel();
    _run++;
    _attempt = 0;
    _offline = false;
    unawaited(SharedPreferences.getInstance().then((p) => p.remove(_contextKey)).catchError((_) => false));
    usesBranches = false;
    branches = const [];
    currentId = null;
    headquarterId = null;
    ApiService.currentBranchId = null;
    _loaded = false;
    notifyListeners();
  }
}
