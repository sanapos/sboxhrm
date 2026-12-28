import 'dart:async';

import 'package:http/http.dart' as http;

import 'pos_request_id.dart';

/// Gửi thao tác ghi sổ (nhập hàng, trả NCC, phiếu chi, chuyển kho, điều chỉnh tồn…) kèm mã chống trùng.
///
/// Mất mạng đúng lúc chờ trả lời: máy chủ có thể ĐÃ ghi xong mà app báo lỗi kết nối. Bấm lưu lại với đúng nội dung đó
/// thì dùng lại mã cũ → máy chủ trả kết quả lần trước, không cộng tồn / công nợ lần thứ hai. Nội dung khác, hoặc lần
/// trước đã có câu trả lời (thành công hay báo lỗi) → mã mới.
abstract final class PosLedgerRetry {
  static const header = 'X-Pos-Request-Id';

  /// Ngắn hơn thời gian máy chủ nhớ kết quả (15 phút).
  static const keep = Duration(minutes: 10);

  static final List<_Unanswered> _unanswered = [];

  static Future<http.Response> send(
    String method,
    Uri url, {
    required Map<String, String> headers,
    Object? body,
    required Duration timeout,
  }) async {
    final now = DateTime.now();
    _unanswered.removeWhere((v) => now.difference(v.at) > keep);
    final what = '$method $url\n${headers['X-Branch-Id'] ?? ''}\n${body ?? ''}';
    final before = _unanswered.indexWhere((v) => v.sameAs(what, now));
    final id = before < 0 ? PosRequestId.newId() : _unanswered.removeAt(before).id;
    void noReply() => _unanswered.add(_Unanswered(id, what, pressed: now, at: DateTime.now()));
    final h = {...headers, header: id};
    try {
      final res = await (method == 'PUT'
              ? http.put(url, headers: h, body: body)
              : http.post(url, headers: h, body: body))
          .timeout(timeout);
      // Cổng trung gian báo lỗi (502 / 504): máy chủ có thể vẫn đang ghi → coi như chưa có câu trả lời.
      if (res.statusCode >= 500) noReply();
      return res;
    } catch (_) {
      noReply();
      rethrow;
    }
  }

  /// Kết quả [res] (đã qua ApiService) là «không có câu trả lời»: rớt mạng, quá giờ, cổng báo 5xx. Màn hoàn thành chứng
  /// từ gồm nhiều bước (lưu dòng → chốt) thì lần bấm lại phải đi thẳng bước chốt, vì phiếu có thể đã chốt rồi.
  static bool noAnswer(Map<String, dynamic> res) {
    if (res['isSuccess'] == true) return false;
    final code = res['statusCode'];
    return res['errorKind'] != null || (code is int && code >= 500);
  }

  /// Chỉ dùng trong test.
  static void resetForTest() => _unanswered.clear();
}

class _Unanswered {
  _Unanswered(this.id, this.what, {required this.pressed, required this.at});

  final String id, what;

  /// [pressed]: lúc bấm; [at]: lúc biết là không có câu trả lời.
  final DateTime pressed, at;

  static final _stamp = RegExp(r'\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d(?:\.\d+)?)?(?:Z|[+-]\d\d:\d\d)?');

  /// Cùng một thao tác bấm lại. Nhiều hộp gắn giờ BẤM vào nội dung («paidAt» khi trả nợ NCC, giờ chuyển quỹ): so nguyên
  /// văn thì lần bấm lại luôn khác → trả nợ hai lần (26/12/2026). Mốc giờ nào trôi đúng bằng quãng giữa hai lần bấm là
  /// giờ bấm; người dùng tự đổi ngày thì không bao giờ khớp như vậy.
  bool sameAs(String other, DateTime now) {
    if (what == other) return true;
    if (what.replaceAll(_stamp, '#') != other.replaceAll(_stamp, '#')) return false;
    final a = _stamp.allMatches(what).toList(), b = _stamp.allMatches(other).toList();
    for (var i = 0; i < a.length; i++) {
      if (a[i][0] == b[i][0]) continue;
      final from = DateTime.tryParse(a[i][0]!), to = DateTime.tryParse(b[i][0]!);
      if (from == null || to == null) return false;
      if ((to.difference(from) - now.difference(pressed)).abs() > const Duration(seconds: 5)) return false;
    }
    return true;
  }
}
