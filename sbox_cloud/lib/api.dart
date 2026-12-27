import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// Máy chủ CLOUD SBOX. Bản thử nội bộ đổi bằng --dart-define=API=http://...
const apiBase = String.fromEnvironment('API', defaultValue: 'https://pos.sana.vn');

typedef Json = Map<String, dynamic>;

class ApiError implements Exception {
  ApiError(this.message, {this.code = 0, this.unsure = false});
  final String message;
  final int code;

  /// Mất mạng / quá giờ khi đang gửi thao tác: không biết máy chủ đã làm hay chưa.
  final bool unsure;
  @override
  String toString() => message;
}

/// Phiên đăng nhập + gọi API. Một bản dùng chung cho cả app.
class Session extends ChangeNotifier {
  Session({http.Client? client, FlutterSecureStorage? store})
      : _http = client ?? http.Client(),
        _store = store ?? const FlutterSecureStorage();

  final http.Client _http;
  final FlutterSecureStorage _store;
  static const _kToken = 'token', _kUser = 'user';

  String? _token;
  Json? me;
  bool ready = false;
  String lastUser = '';
  String version = '';

  /// Lý do bị đưa ra màn đăng nhập (hết phiên, bị khoá), hiện một lần.
  String? notice;

  bool get signedIn => _token != null;
  Set<String> get perms => {...?(me?['perms'] as List?)?.cast<String>()};
  bool can(String p) => perms.contains(p);
  bool get hq => me?['scope'] == 'hq';
  bool get dealerOwner => me?['scope'] == 'dealer';
  bool get staff => me?['scope'] == 'user';
  int badge(String k) => ((me?['badges'] as Map?)?[k] as int?) ?? 0;

  Future<void> start() async {
    try {
      version = (await PackageInfo.fromPlatform()).version;
    } catch (_) {}
    try {
      _token = await _store.read(key: _kToken);
      lastUser = await _store.read(key: _kUser) ?? '';
    } catch (_) {
      // Khoá mã hoá của máy đã đổi (khôi phục từ bản sao lưu): coi như chưa đăng nhập.
      try {
        await _store.deleteAll();
      } catch (_) {}
    }
    ready = true;
    notifyListeners();
  }

  Future<String> _device() async {
    var name = '';
    try {
      final d = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await d.androidInfo;
        name = 'Android ${a.version.release} · ${a.manufacturer} ${a.model}';
      } else if (Platform.isIOS) {
        final i = await d.iosInfo;
        name = 'iOS ${i.systemVersion} · ${i.modelName}';
      }
    } catch (_) {}
    return '$version · $name';
  }

  Future<void> login(String u, String p) async {
    final j = await _send('POST', 'login', {'u': u, 'p': p, 'dev': await _device()});
    _token = j['token'] as String;
    me = j['me'] as Json;
    lastUser = u;
    notice = null;
    await _store.write(key: _kToken, value: _token);
    await _store.write(key: _kUser, value: u);
    notifyListeners();
  }

  Future<void> logout() async {
    try {
      await _send('POST', 'logout', const {}).timeout(const Duration(seconds: 5));
    } catch (_) {}
    await _clear(null);
  }

  Future<void> _clear(String? why) async {
    if (_token == null) return;
    _token = null;
    me = null;
    notice = why;
    notifyListeners();
    try {
      await _store.delete(key: _kToken);
    } catch (_) {}
  }

  void setMe(Json m) {
    me = m;
    notifyListeners();
  }

  void setBadge(String k, int n) {
    final b = me?['badges'] as Map?;
    if (b == null || b[k] == n) return;
    b[k] = n;
    notifyListeners();
  }

  Future<Json> get(String path, [Map<String, String?> q = const {}]) {
    final qs = {for (final e in q.entries) if ((e.value ?? '').isNotEmpty) e.key: e.value!};
    return _send('GET', qs.isEmpty ? path : '$path?${Uri(queryParameters: qs).query}');
  }

  /// Gọi thao tác, ví dụ act('/device/block', {'fp': ...}).
  Future<Json> act(String path, Json body) => _send('POST', 'do$path', body);

  Future<Json> post(String path, Json body) => _send('POST', path, body);

  Future<Json> _send(String method, String path, [Json? body]) async {
    final tok = _token;
    final uri = Uri.parse('$apiBase/t1lic/app/$path');
    final h = {'Accept': 'application/json', if (tok != null) 'Authorization': 'Bearer $tok'};
    final post = method == 'POST';
    http.Response r;
    try {
      r = await (post
              ? _http.post(uri, headers: {...h, 'Content-Type': 'application/json'}, body: jsonEncode(body))
              : _http.get(uri, headers: h))
          .timeout(const Duration(seconds: 25));
    } on Exception catch (e) {
      if (e is! TimeoutException && e is! SocketException && e is! http.ClientException && e is! HandshakeException) rethrow;
      // Chưa nối được tới máy chủ thì chắc chắn chưa làm gì; còn lại là không rõ.
      final text = '$e';
      final never = text.contains('Failed host lookup') || text.contains('Connection refused') || text.contains('Network is unreachable');
      if (post && !never && path != 'login' && path != 'logout') {
        throw ApiError('Mất kết nối giữa chừng, chưa rõ máy chủ đã làm hay chưa. Tải lại để xem trước khi bấm lần nữa.', unsure: true);
      }
      throw ApiError('Không kết nối được máy chủ. Kiểm tra mạng rồi thử lại.');
    }
    Json j;
    try {
      j = jsonDecode(utf8.decode(r.bodyBytes)) as Json;
    } catch (_) {
      throw ApiError(r.statusCode == 404 || r.statusCode == 200
          ? 'Máy chủ chưa hỗ trợ app này. Báo tổng công ty cập nhật máy chủ.'
          : 'Máy chủ đang bận (mã ${r.statusCode}). Thử lại sau ít phút.', code: r.statusCode);
    }
    if (r.statusCode == 200 && j['ok'] == true) return j;
    final msg = (j['error'] as String?) ?? 'Máy chủ báo lỗi (mã ${r.statusCode}).';
    // Chỉ thoát khi đúng phiên đang dùng bị từ chối (không phải phiên cũ trả lời trễ).
    if (r.statusCode == 401 && path != 'login' && tok != null && tok == _token) await _clear(msg);
    throw ApiError(msg, code: r.statusCode);
  }
}

/// Bộ thử thay bản này bằng bản có mạng riêng.
Session session = Session();
