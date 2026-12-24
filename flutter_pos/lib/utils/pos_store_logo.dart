import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../services/api_service.dart';
import 'image_compress.dart';
import 'pos_commercial_profile_local.dart';
import 'pos_print_image_prep.dart';

/// Logo cửa hàng cho hóa đơn in nhiệt — khối «Logo cửa hàng» của mẫu in.
///
/// Logo tải lên ở «Thiết lập SBOX › Thông tin cửa hàng › Logo & con dấu» (hồ sơ thương mại `logoPngBase64`,
/// dùng chung với báo giá / hợp đồng). Trình biên dịch mẫu chạy đồng bộ nên logo được nạp sẵn vào bộ đệm này
/// ([ensureLoaded] trước khi in / mở trình soạn mẫu), đã chuyển đen trắng theo khổ giấy.
class PosStoreLogo {
  PosStoreLogo._();

  /// Bề ngang ảnh đã chuẩn bị (điểm in) — đủ cho khổ 80 mm, khối logo thu theo % khổ giấy.
  static const int printWidthDots = 384;

  static Uint8List? _bytes;
  static String _sourceKey = '';
  static bool _localLoaded = false;
  static DateTime? _fetchedAt;
  static Future<void>? _inflight;

  /// Tăng mỗi lần logo đổi — bản xem trước mẫu in nghe để vẽ lại.
  static final ValueNotifier<int> changes = ValueNotifier(0);

  /// PNG đen trắng sẵn in (null = cửa hàng chưa có logo / chưa nạp).
  static Uint8List? get printBytes => _bytes;

  /// Ô «LOGO» chấm gạch cho bản xem trước mẫu khi cửa hàng chưa tải logo.
  static Uint8List get placeholderBytes => _placeholder ??= _buildPlaceholder();
  static Uint8List? _placeholder;

  /// Đặt logo từ base64 của hồ sơ thương mại (rỗng = gỡ logo).
  static void setFromBase64(String? raw) {
    var s = (raw ?? '').trim();
    final comma = s.indexOf(',');
    if (s.startsWith('data:') && comma > 0) s = s.substring(comma + 1).trim();
    s = s.replaceAll(RegExp(r'\s'), '');
    final key = '${s.length}:${s.hashCode}';
    if (key == _sourceKey) return;
    _sourceKey = key;
    if (s.length < 32) {
      _bytes = null;
    } else {
      try {
        final prepared = preparePosPrintImage(base64Decode(s), maxWidth: printWidthDots);
        _bytes = prepared == null ? null : base64Decode(prepared);
      } catch (_) {
        _bytes = null;
      }
    }
    changes.value++;
  }

  /// Ảnh người dùng chọn → base64 gửi hồ sơ cửa hàng: thu về ≤ 640 px, PNG (giữ nền trong suốt), quá nặng thì JPG.
  /// Không đọc được ảnh → null.
  static String? encodeUpload(Uint8List raw) {
    final src = img.decodeImage(raw);
    if (src == null) return null;
    final im = src.width > 640 || src.height > 640
        ? (src.width >= src.height ? img.copyResize(src, width: 640) : img.copyResize(src, height: 640))
        : src;
    var out = img.encodePng(im);
    if (out.length > 600 * 1024) out = img.encodeJpg(flattenOnWhite(im), quality: 88);
    return base64Encode(out);
  }

  /// Tải logo lên hồ sơ cửa hàng (chỉ gửi trường logo — máy chủ giữ nguyên các trường khác). Trả lỗi hoặc null.
  static Future<String?> upload(String base64Png) async {
    final res = await ApiService().updatePosCommercialProfile({'logoPngBase64': base64Png});
    if (res['isSuccess'] != true || res['data'] is! Map) {
      return (res['message'] ?? 'Không lưu được logo').toString();
    }
    await saveLocalCommercialProfile(
        commercialProfileFromServer(Map<String, dynamic>.from(res['data'] as Map)));
    setFromBase64(base64Png);
    return null;
  }

  /// Nạp logo: bản lưu trên máy trước, rồi hỏi máy chủ (tối đa 5 phút / lần). Máy chưa từng có bản trên máy
  /// thì chờ máy chủ (tối đa 4 giây) để bill đầu tiên đã có logo; còn lại cập nhật ngầm.
  static Future<void> ensureLoaded({bool refresh = false}) async {
    if (!_localLoaded) {
      _localLoaded = true;
      try {
        final local = await loadLocalCommercialProfile();
        setFromBase64((local['logoPngBase64'] ?? '').toString());
      } catch (_) {}
    }
    final stale = _fetchedAt == null || DateTime.now().difference(_fetchedAt!) > const Duration(minutes: 5);
    if (!refresh && !stale) return;
    final firstTime = _fetchedAt == null && _bytes == null;
    final job = _inflight ??= _fetch().whenComplete(() => _inflight = null);
    if (refresh || firstTime) {
      await job.timeout(const Duration(seconds: 4), onTimeout: () {});
    }
  }

  static Future<void> _fetch() async {
    _fetchedAt = DateTime.now();
    try {
      final res = await ApiService().getPosCommercialProfile();
      if (res['isSuccess'] != true || res['data'] is! Map) return;
      final remote = Map<String, dynamic>.from(res['data'] as Map);
      final merged = mergeCommercialProfile(remote, await loadLocalCommercialProfile());
      setFromBase64((merged['logoPngBase64'] ?? merged['LogoPngBase64'] ?? '').toString());
    } catch (_) {}
  }

  /// Chỉ dùng trong test.
  static void resetForTest() {
    _bytes = null;
    _sourceKey = '';
    _localLoaded = true;
    _fetchedAt = DateTime.now();
    _inflight = null;
  }

  static Uint8List _buildPlaceholder() {
    const w = 240, h = 90;
    final im = img.Image(width: w, height: h, numChannels: 3);
    img.fill(im, color: img.ColorRgb8(255, 255, 255));
    final black = img.ColorRgb8(0, 0, 0);
    for (var x = 0; x < w; x += 8) {
      img.drawLine(im, x1: x, y1: 0, x2: x + 4, y2: 0, color: black, thickness: 2);
      img.drawLine(im, x1: x, y1: h - 2, x2: x + 4, y2: h - 2, color: black, thickness: 2);
    }
    for (var y = 0; y < h; y += 8) {
      img.drawLine(im, x1: 0, y1: y, x2: 0, y2: y + 4, color: black, thickness: 2);
      img.drawLine(im, x1: w - 2, y1: y, x2: w - 2, y2: y + 4, color: black, thickness: 2);
    }
    img.drawString(im, 'LOGO', font: img.arial48, x: 66, y: 20, color: black);
    return Uint8List.fromList(img.encodePng(im));
  }
}
