import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

/// Đọc nội dung mã QR trong ảnh (ảnh chụp tấm QR in sẵn của ngân hàng, ảnh màn hình…).
///
/// Chạy được cả bản web (image + zxing2, không cần camera). Ảnh chụp tấm QR để trên quầy thường nhỏ, nghiêng,
/// nền rối → thử lần lượt: cả ảnh ở vài cỡ, rồi các vùng cắt quanh giữa ảnh (mã thường nằm giữa khung chụp).
/// Không tìm thấy mã → null.
String? posDecodeQrFromImageBytes(Uint8List bytes) {
  img.Image? src;
  try {
    src = img.decodeImage(bytes);
  } catch (_) {
    src = null;
  }
  if (src == null) return null;
  final hints = DecodeHints()..put(DecodeHintType.tryHarder);

  String? tryImage(img.Image im) {
    final w = im.width, h = im.height;
    if (w < 21 || h < 21) return null;
    final pixels = Int32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = im.getPixel(x, y);
        pixels[y * w + x] = (0xFF << 24) | (p.r.toInt() << 16) | (p.g.toInt() << 8) | p.b.toInt();
      }
    }
    final source = RGBLuminanceSource(w, h, pixels);
    for (final bitmap in [
      BinaryBitmap(HybridBinarizer(source)),
      BinaryBitmap(GlobalHistogramBinarizer(source)),
    ]) {
      try {
        final text = QRCodeReader().decode(bitmap, hints: hints).text.trim();
        if (text.isNotEmpty) return text;
      } catch (_) {}
    }
    return null;
  }

  img.Image fit(img.Image im, int longest) {
    final l = im.width > im.height ? im.width : im.height;
    if (l <= longest) return im;
    return im.width >= im.height
        ? img.copyResize(im, width: longest, interpolation: img.Interpolation.average)
        : img.copyResize(im, height: longest, interpolation: img.Interpolation.average);
  }

  for (final longest in const [1500, 900, 600]) {
    final r = tryImage(fit(src, longest));
    if (r != null) return r;
  }
  // Vùng cắt quanh giữa: 70%, 50%, 35% cạnh ảnh, dịch nhẹ lên/xuống (tấm QR hay đặt trên nửa trên khung).
  for (final frac in const [0.7, 0.5, 0.35]) {
    for (final dy in const [0.0, -0.12, 0.12]) {
      final cw = (src.width * frac).round();
      final ch = (src.height * frac).round();
      final cx = ((src.width - cw) / 2).round();
      final cy = ((src.height - ch) / 2 + src.height * dy).round().clamp(0, src.height - ch);
      final crop = img.copyCrop(src, x: cx, y: cy, width: cw, height: ch);
      final r = tryImage(fit(crop, 900));
      if (r != null) return r;
    }
  }
  return null;
}
