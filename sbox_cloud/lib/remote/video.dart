import 'package:flutter/services.dart';

/// Bộ giải mã H.264 bằng chip của điện thoại (RemoteVideo.kt / RemoteVideo.swift), vẽ vào một Texture.
/// Máy không có (hoặc giải lỗi) thì màn điều khiển tự dùng ảnh JPEG.
class NativeVideo {
  static const _ch = MethodChannel('sbox/video');
  static const _data = BasicMessageChannel<ByteData?>('sbox/video/data', BinaryCodec());

  int? texture;

  /// Khung đầu tiên của một cỡ hình mới đã vẽ xong.
  void Function(int w, int h)? onSize;

  /// Thiếu khung chính: xin máy khách gửi lại.
  void Function()? onKey;

  /// Điện thoại này không giải được video.
  void Function()? onFail;

  Future<bool> open() async {
    _ch.setMethodCallHandler((c) async {
      switch (c.method) {
        case 'size':
          final a = c.arguments as Map;
          onSize?.call(a['w'] as int, a['h'] as int);
        case 'key':
          onKey?.call();
        case 'fail':
          onFail?.call();
      }
    });
    try {
      texture = await _ch.invokeMethod<int>('open');
    } catch (_) {
      texture = null;
    }
    return texture != null;
  }

  /// [cờ][thời điểm 8 byte][dữ liệu]: chuyển nguyên gói của máy khách, không chép lại.
  void push(ByteData packet) => _data.send(packet);

  Future<void> _call(String m, [Object? a]) async {
    try {
      await _ch.invokeMethod<void>(m, a);
    } catch (_) {}
  }

  Future<void> pause() => _call('pause');
  Future<void> awake(bool on) => _call('awake', on);
  Future<void> close() async {
    _ch.setMethodCallHandler(null);
    texture = null;
    await _call('close');
  }
}
