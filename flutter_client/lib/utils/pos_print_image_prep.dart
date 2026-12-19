import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Chuẩn bị ảnh cho máy in nhiệt: thu về khổ giấy, nền trong suốt → trắng, chuyển đen trắng.
/// [photo] = ảnh chụp → chấm điểm (dither) giữ sắc độ; ngược lại logo nét (ngưỡng).
/// Trả base64 PNG hoặc null nếu không đọc được ảnh.
String? preparePosPrintImage(Uint8List raw, {int maxWidth = 576, bool photo = false, int threshold = 160}) {
  final src = img.decodeImage(raw);
  if (src == null) return null;
  final resized = src.width > maxWidth ? img.copyResize(src, width: maxWidth, interpolation: img.Interpolation.average) : src;
  final w = resized.width;
  final h = resized.height;
  final out = img.Image(width: w, height: h, numChannels: 3);
  const bayer = [
    [0, 8, 2, 10],
    [12, 4, 14, 6],
    [3, 11, 1, 9],
    [15, 7, 13, 5],
  ];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = resized.getPixel(x, y);
      final a = resized.numChannels == 4 ? p.aNormalized : 1.0;
      final lum = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
      final maxV = p.maxChannelValue == 0 ? 255.0 : p.maxChannelValue.toDouble();
      // Trộn với nền trắng theo độ trong suốt.
      final l = 255 - a * (255 - lum * 255 / maxV);
      final t = photo ? (bayer[y % 4][x % 4] + 0.5) * 16 : threshold.toDouble();
      final v = l < t ? 0 : 255;
      out.setPixelRgb(x, y, v, v, v);
    }
  }
  return base64Encode(img.encodePng(out));
}
