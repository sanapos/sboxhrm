import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';

/// POS chạy trên trình duyệt (Chrome, Edge, Cốc Cốc, Firefox…) in thẳng qua SBOX Print Agent Windows
/// **trên cùng máy** (http://127.0.0.1:<cổng>), không qua máy chủ — giống app Android in thẳng ra máy in
/// cắm sẵn rồi mới gửi cloud.
///
/// - Máy chủ trả cổng + khóa của các Agent đang chạy (`GET /api/pos/print-jobs/agents`); trình duyệt hỏi
///   `127.0.0.1:<cổng>/v1/status` kèm khóa — Agent nào trả lời được là Agent trên chính máy này.
/// - Nhớ Agent tìm được (cả khi mất mạng); không có Agent → 60 giây sau mới dò lại.
/// - In thẳng lỗi trước khi ra giấy → trả null để [ApiService.createPosPrintJob] gửi qua máy chủ như cũ.
/// - In xong → ghi một lệnh «Đã in» lên máy chủ (hàng đợi in / lịch sử vẫn đủ), không chờ được thì thôi.
class PosLocalAgentBridge {
  PosLocalAgentBridge._();
  static final PosLocalAgentBridge instance = PosLocalAgentBridge._();

  static const _prefsKey = 'pos_local_agent_bridge_v1';
  static const _okTtl = Duration(seconds: 30);
  static const _missTtl = Duration(seconds: 60);
  static const _statusTimeout = Duration(milliseconds: 1500);
  /// Lần dò đầu (lúc mở POS): Chrome/Edge có thể hiện hộp «cho phép truy cập thiết bị trong mạng cục bộ»
  /// và giữ yêu cầu tới khi người dùng bấm — chờ lâu để không hủy giữa chừng.
  static const _warmUpTimeout = Duration(seconds: 45);
  /// Lúc bấm in mà lần dò còn đang chờ (hộp hỏi quyền chưa bấm) → không bắt người dùng chờ, gửi máy chủ.
  static const _printWaitForDiscovery = Duration(seconds: 2);
  bool _warmedUp = false;
  /// Agent tự cắt ở 75 giây; chờ thêm chút để nhận được câu trả lời.
  static const _printTimeout = Duration(seconds: 85);

  _LocalAgent? _agent;
  DateTime? _checkedAt;
  Future<_LocalAgent?>? _discovering;
  final _doneJobIds = <String>{};
  /// Lệnh đang in dở theo máy in + loại + nội dung: bấm In hai lần liền tay chỉ ra một phiếu
  /// (máy chủ cũng chặn như vậy với lệnh gửi qua hàng đợi).
  final _inFlight = <String, Future<Map<String, dynamic>?>>{};
  final _rand = math.Random();

  /// Agent chỉ có bản Windows → chỉ trình duyệt trên Windows mới dò 127.0.0.1. Điện thoại / máy tính bảng
  /// mở POS web không bị trình duyệt hỏi quyền mạng cục bộ vô ích.
  bool get _supported => debugSupported ?? (kIsWeb && defaultTargetPlatform == TargetPlatform.windows);

  /// Bài thử chạy ngoài trình duyệt.
  @visibleForTesting
  static bool? debugSupported;

  /// Lệnh đã in thẳng xong (jobId do [tryPrint] trả về) — bộ điều phối coi là xong ngay, không chờ Agent.
  bool isLocalDone(String jobId) => _doneJobIds.contains(jobId);

  /// Bỏ kết quả dò cũ (đổi tài khoản / cửa hàng).
  void reset() {
    _agent = null;
    _checkedAt = null;
    _warmedUp = false;
  }

  /// Dò Agent cùng máy ngay khi mở POS (một lần) để hộp hỏi quyền mạng cục bộ của trình duyệt hiện
  /// lúc chưa in, và lần in đầu không phải chờ dò.
  void warmUp(ApiService api) {
    if (!_supported || _warmedUp) return;
    _warmedUp = true;
    unawaited(_discover(api, probeTimeout: _warmUpTimeout));
  }

  /// In thẳng nếu Agent trên máy này phục vụ [printerId]. Trả:
  /// - map dạng phản hồi `POST /api/pos/print-jobs` (`isSuccess`, `data.jobId`, `status: Completed`) khi đã in;
  /// - map `isSuccess: false` khi có thể đã in nhưng không chắc (quá giờ) — không gửi máy chủ để khỏi in đôi;
  /// - null khi không in thẳng được (không Agent / không phục vụ máy in / lỗi trước khi ra giấy).
  Future<Map<String, dynamic>?> tryPrint({
    required ApiService api,
    required String printerId,
    required String documentType,
    required String payloadFormat,
    required String payload,
    required int copies,
    required String clientRequestId,
    String? referenceNo,
    String? referenceId,
  }) {
    if (!_supported || printerId.isEmpty) return Future.value(null);
    final key = [printerId.toLowerCase(), documentType, payloadFormat, '$copies', referenceNo ?? '', payload].join('|');
    return _inFlight[key] ??= _tryPrintNow(
      api: api,
      printerId: printerId,
      documentType: documentType,
      payloadFormat: payloadFormat,
      payload: payload,
      copies: copies,
      clientRequestId: clientRequestId,
      referenceNo: referenceNo,
      referenceId: referenceId,
    ).whenComplete(() {
      // Khối { } chứ không «=>»: remove() trả về chính Future này, whenComplete sẽ chờ nó mãi — phiếu không bao giờ
      // sang được đường máy chủ, in thẳng xong cũng không báo «Đã in».
      _inFlight.remove(key);
    });
  }

  Future<Map<String, dynamic>?> _tryPrintNow({
    required ApiService api,
    required String printerId,
    required String documentType,
    required String payloadFormat,
    required String payload,
    required int copies,
    required String clientRequestId,
    String? referenceNo,
    String? referenceId,
  }) async {
    _LocalAgent? agent;
    try {
      agent = await _discover(api).timeout(_printWaitForDiscovery);
    } on TimeoutException {
      return null;
    }
    if (agent == null || !agent.printerIds.contains(printerId.toLowerCase())) return null;

    final http.Response res;
    try {
      res = await http
          .post(
            agent.uri('/v1/print'),
            headers: agent.headers(json: true),
            body: jsonEncode({
              'printerId': printerId,
              'documentType': documentType,
              'payloadFormat': payloadFormat,
              'payload': payload,
              'copies': copies,
              if (referenceNo != null && referenceNo.isNotEmpty) 'referenceNo': referenceNo,
            }),
          )
          .timeout(_printTimeout);
    } on TimeoutException {
      return {
        'isSuccess': false,
        'message': 'Máy in trên máy này không phản hồi — CÓ THỂ ĐÃ IN, kiểm tra giấy trước khi in lại',
      };
    } catch (e) {
      // Không tới được Agent (đã tắt / trình duyệt chặn) → gửi qua máy chủ, dò lại sau.
      debugPrint('PosLocalAgentBridge: print → $e');
      _invalidate();
      return null;
    }

    Map<String, dynamic>? body;
    try {
      body = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>?;
    } catch (_) {}
    if (res.statusCode == 401 || res.statusCode == 403) {
      _invalidate();
      return null;
    }
    if (body == null) return null;
    if (body['ok'] != true) {
      if (body['fallback'] == true) return null;
      return {
        'isSuccess': false,
        'message': body['error']?.toString() ?? 'Máy in nối với máy tính này không in được',
      };
    }

    final jobId = await _logToServer(
      api: api,
      printerId: printerId,
      agentId: body['agentId']?.toString() ?? agent.agentId,
      documentType: documentType,
      payloadFormat: payloadFormat,
      copies: copies,
      referenceNo: referenceNo,
      referenceId: referenceId,
      clientRequestId: clientRequestId,
    );
    _doneJobIds.add(jobId);
    if (_doneJobIds.length > 300) _doneJobIds.remove(_doneJobIds.first);
    return {
      'isSuccess': true,
      'data': {
        'jobId': jobId,
        'printerId': printerId,
        'printerName': body['printerName'],
        'status': 'Completed',
        'agentOnlineForPrinter': 1,
        'printedLocally': true,
      },
    };
  }

  Future<String> _logToServer({
    required ApiService api,
    required String printerId,
    required String? agentId,
    required String documentType,
    required String payloadFormat,
    required int copies,
    required String clientRequestId,
    String? referenceNo,
    String? referenceId,
  }) async {
    try {
      final res = await api
          .logPosLocalPrint(
            printerId: printerId,
            agentId: agentId,
            documentType: documentType,
            payloadFormat: payloadFormat,
            copies: copies,
            referenceNo: referenceNo,
            referenceId: referenceId,
            clientRequestId: clientRequestId,
          )
          .timeout(const Duration(seconds: 8));
      final id = (res['data'] is Map) ? (res['data'] as Map)['jobId']?.toString() : null;
      if (res['isSuccess'] == true && id != null && id.isNotEmpty) return id;
    } catch (_) {}
    // Mất mạng: phiếu vẫn đã in — mã tạm chỉ để bộ điều phối báo xong.
    return 'local-${DateTime.now().millisecondsSinceEpoch}-${_rand.nextInt(1 << 30)}';
  }

  void _invalidate() {
    _agent = null;
    _checkedAt = DateTime.now();
  }

  Future<_LocalAgent?> _discover(ApiService api, {Duration probeTimeout = _statusTimeout}) {
    final at = _checkedAt;
    if (at != null) {
      final age = DateTime.now().difference(at);
      if (_agent != null && age < _okTtl) return Future.value(_agent);
      if (_agent == null && age < _missTtl) return Future.value(null);
    }
    return _discovering ??= _discoverNow(api, probeTimeout).whenComplete(() => _discovering = null);
  }

  Future<_LocalAgent?> _discoverNow(ApiService api, Duration probeTimeout) async {
    final candidates = <_LocalAgent>[];
    final cached = await _loadCached();
    try {
      final res = await api.getPosPrintAgents(onlineOnly: true).timeout(const Duration(seconds: 8));
      final data = res['data'];
      final list = data is Map ? data['agents'] : null;
      if (list is List) {
        for (final a in list) {
          if (a is! Map) continue;
          final port = int.tryParse('${a['localPort'] ?? ''}');
          final key = a['localKey']?.toString() ?? '';
          if (port == null || key.isEmpty) continue;
          candidates.add(_LocalAgent(port: port, key: key, agentId: a['agentId']?.toString()));
        }
      } else if (cached != null) {
        // Không hỏi được máy chủ (mất mạng) → thử Agent đã gặp lần trước.
        candidates.add(cached);
      }
    } catch (_) {
      if (cached != null) candidates.add(cached);
    }

    _LocalAgent? found;
    if (candidates.isNotEmpty) {
      final results = await Future.wait(candidates.map((c) => _probe(c, probeTimeout)));
      found = results.firstWhere((r) => r != null, orElse: () => null);
    }
    _agent = found;
    _checkedAt = DateTime.now();
    if (found != null) {
      unawaited(_saveCached(found));
      debugPrint('PosLocalAgentBridge: Agent cùng máy ở cổng ${found.port}, ${found.printerIds.length} máy in');
    }
    return found;
  }

  Future<_LocalAgent?> _probe(_LocalAgent c, Duration timeout) async {
    try {
      final res = await http.get(c.uri('/v1/status'), headers: c.headers()).timeout(timeout);
      if (res.statusCode != 200) return null;
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      if (body is! Map || body['ok'] != true || body['running'] != true) return null;
      final ids = (body['printerIds'] as List?)?.map((e) => e.toString().toLowerCase()).toSet() ?? <String>{};
      return _LocalAgent(
        port: c.port,
        key: c.key,
        agentId: body['agentId']?.toString() ?? c.agentId,
        printerIds: ids,
      );
    } catch (_) {
      return null;
    }
  }

  Future<_LocalAgent?> _loadCached() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return _LocalAgent(
        port: m['port'] as int,
        key: m['key'] as String,
        agentId: m['agentId'] as String?,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCached(_LocalAgent a) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode({'port': a.port, 'key': a.key, 'agentId': a.agentId}));
    } catch (_) {}
  }
}

class _LocalAgent {
  _LocalAgent({required this.port, required this.key, this.agentId, this.printerIds = const {}});
  final int port;
  final String key;
  final String? agentId;
  final Set<String> printerIds;

  Uri uri(String path) => Uri.parse('http://127.0.0.1:$port$path');

  Map<String, String> headers({bool json = false}) => {
        'X-Sbox-Key': key,
        if (json) 'Content-Type': 'application/json',
      };
}
