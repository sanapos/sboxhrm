import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:image/image.dart' as img;

/// Nén ảnh trước khi upload (client) — server vẫn nén lại lần nữa.
/// Mục tiêu: tải nhanh + giảm payload trên mạng yếu.
/// Xoay ảnh theo EXIF (ảnh chụp dọc trên điện thoại) trước khi nén — JPEG mới không còn thẻ xoay.
Uint8List compressImageBytes(
  Uint8List raw, {
  int maxEdge = 1200,
  int jpegQuality = 78,
}) =>
    _compress(raw, maxEdge, jpegQuality).bytes;

/// JPEG không có nền trong suốt: bỏ kênh alpha thẳng tay thì màu rác dưới phần trong suốt lộ ra
/// thành sọc / viền răng cưa → dán ảnh lên nền trắng trước khi nén.
img.Image flattenOnWhite(img.Image src) {
  if (!src.hasAlpha) return src;
  final rgba = src.hasPalette || src.format != img.Format.uint8
      ? src.convert(format: img.Format.uint8, numChannels: 4)
      : src;
  final bg = img.Image(width: rgba.width, height: rgba.height, numChannels: 3)
    ..clear(img.ColorRgb8(255, 255, 255));
  return img.compositeImage(bg, rgba);
}

/// Ảnh đã chuẩn bị để gửi: [decoded] = false khi không đọc được ảnh (vd HEIC) — [bytes] là file gốc.
typedef PreparedImage = ({Uint8List bytes, bool decoded});

PreparedImage _compress(Uint8List raw, int maxEdge, int jpegQuality) {
  if (raw.isEmpty) return (bytes: raw, decoded: false);
  try {
    final decoded = img.decodeImage(raw);
    if (decoded == null) return (bytes: raw, decoded: false);

    final ifd = decoded.exif.imageIfd;
    final rotated = ifd.hasOrientation && ifd.orientation != 1;
    var work = rotated ? img.bakeOrientation(decoded) : decoded;
    final w = work.width;
    final h = work.height;
    if (w > maxEdge || h > maxEdge) {
      if (w >= h) {
        work = img.copyResize(
          work,
          width: maxEdge,
          interpolation: img.Interpolation.average,
        );
      } else {
        work = img.copyResize(
          work,
          height: maxEdge,
          interpolation: img.Interpolation.average,
        );
      }
    }

    final out = Uint8List.fromList(
      img.encodeJpg(flattenOnWhite(work), quality: jpegQuality.clamp(40, 95)),
    );
    // Giữ gốc nếu JPEG không nhỏ hơn (PNG icon nhỏ…) — trừ khi đã phải xoay theo EXIF.
    if (out.isNotEmpty && (rotated || out.length < raw.length)) {
      return (bytes: out, decoded: true);
    }
    return (bytes: raw, decoded: true);
  } catch (_) {
    return (bytes: raw, decoded: false);
  }
}

PreparedImage _prepareJob(({Uint8List raw, int maxEdge, int jpegQuality}) a) =>
    _compress(a.raw, a.maxEdge, a.jpegQuality);

/// Như [compressImageBytes] nhưng chạy trên isolate nền (ảnh menu 12 MP nén mất vài giây — không đứng giao diện).
Future<PreparedImage> prepareImageForUpload(
  Uint8List raw, {
  int maxEdge = 1200,
  int jpegQuality = 78,
}) =>
    compute(_prepareJob, (raw: raw, maxEdge: maxEdge, jpegQuality: jpegQuality));

/// Như [prepareImageForUpload] nhưng giải mã + thu nhỏ bằng bộ giải mã của máy (tự xoay theo EXIF),
/// Android nén JPEG bằng bộ nén của máy: bản thuần Dart trên máy POS yếu mất hơn chục giây mỗi ảnh.
/// Không giải mã được → quay về cách cũ.
Future<PreparedImage> prepareImageForUploadFast(
  Uint8List raw, {
  int maxEdge = 1200,
  int jpegQuality = 78,
}) async {
  if (!kIsWeb) {
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(raw);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) => w <= maxEdge && h <= maxEdge
            ? const ui.TargetImageSize()
            : (w >= h ? ui.TargetImageSize(width: maxEdge) : ui.TargetImageSize(height: maxEdge)),
      );
      final image = (await codec.getNextFrame()).image;
      final w = image.width, h = image.height;
      var out = await _encodeNative(image, jpegQuality);
      final rgba = out != null ? null : await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      image.dispose();
      codec.dispose();
      if (rgba != null) {
        out = await compute(_encodeRgbaJob, (rgba: rgba.buffer.asUint8List(), w: w, h: h, q: jpegQuality));
      }
      if (out != null && out.isNotEmpty) {
        // JPEG gốc có thể đang nằm nghiêng theo EXIF → luôn dùng bản đã xoay; định dạng khác thì giữ gốc nếu nhỏ hơn.
        final isJpeg = raw.length > 2 && raw[0] == 0xFF && raw[1] == 0xD8;
        return (bytes: isJpeg || out.length < raw.length ? out : raw, decoded: true);
      }
    } catch (_) {}
  }
  return prepareImageForUpload(raw, maxEdge: maxEdge, jpegQuality: jpegQuality);
}

const _jpegChannel = MethodChannel('sbox/jpeg_encoder');

/// null = không phải Android hoặc máy không nén được → nén bằng Dart.
Future<Uint8List?> _encodeNative(ui.Image image, int quality) async {
  if (defaultTargetPlatform != TargetPlatform.android) return null;
  try {
    final px = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (px == null) return null;
    return await _jpegChannel.invokeMethod<Uint8List>('encode', {
      'rgba': px.buffer.asUint8List(),
      'width': image.width,
      'height': image.height,
      'quality': quality,
    });
  } catch (_) {
    return null;
  }
}

Uint8List _encodeRgbaJob(({Uint8List rgba, int w, int h, int q}) a) => img.encodeJpg(
      flattenOnWhite(img.Image.fromBytes(width: a.w, height: a.h, bytes: a.rgba.buffer, numChannels: 4)),
      quality: a.q.clamp(40, 95),
    );

/// File HEIC / HEIF (ảnh iPhone) — gói image không giải mã được.
bool looksLikeHeic(Uint8List b) {
  if (b.length < 12 || b[4] != 0x66 || b[5] != 0x74 || b[6] != 0x79 || b[7] != 0x70) return false;
  final brand = String.fromCharCodes(b.sublist(8, 12));
  return const {'heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1'}.contains(brand);
}

String jpegFileName(String original) {
  final t = original.trim();
  if (t.isEmpty) return 'image.jpg';
  final dot = t.lastIndexOf('.');
  if (dot <= 0) return '$t.jpg';
  return '${t.substring(0, dot)}.jpg';
}
