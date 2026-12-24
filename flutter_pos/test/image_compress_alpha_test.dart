import 'package:flutter/services.dart';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sbox_pos/utils/image_compress.dart';

/// PNG nền trong suốt, phần trong suốt chứa màu rác (như ảnh tách nền), giữa là ô đỏ.
Uint8List _cutout(int size) {
  final im = img.Image(width: size, height: size, numChannels: 4);
  for (final p in im) {
    final inside = p.x > size * .4 && p.x < size * .6 && p.y > size * .4 && p.y < size * .6;
    if (inside) {
      p.setRgba(220, 20, 20, 255);
    } else {
      p.setRgba((p.x * 37 + p.y * 91) % 256, (p.y * 53) % 256, (p.x * 71) % 256, 0);
    }
  }
  return img.encodePng(im);
}

void main() {
  for (final size in [400, 1600]) {
    test('PNG trong suốt $size px nén ra JPEG nền trắng, không lộ màu rác', () {
      final out = img.decodeJpg(compressImageBytes(_cutout(size)))!;
      for (final (x, y) in [(5, 5), (out.width - 6, 5), (out.width ~/ 4, out.height ~/ 2), (5, out.height - 6)]) {
        final p = out.getPixel(x, y);
        expect(p.r > 235 && p.g > 235 && p.b > 235, isTrue, reason: '($x,$y) = $p');
      }
      final mid = out.getPixel(out.width ~/ 2, out.height ~/ 2);
      expect(mid.r > 180 && mid.g < 70 && mid.b < 70, isTrue, reason: '$mid');
    });
  }

  test('bản nhanh (bộ giải mã của máy): thu về cạnh dài, nền trong suốt thành trắng', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final r = await prepareImageForUploadFast(_cutout(1600), maxEdge: 800, jpegQuality: 88);
    final out = img.decodeJpg(r.bytes)!;
    expect((out.width, out.height), (800, 800));
    final p = out.getPixel(200, 400), mid = out.getPixel(400, 400);
    expect(p.r > 235 && p.g > 235 && p.b > 235, isTrue, reason: '$p');
    expect(mid.r > 180 && mid.g < 70 && mid.b < 70, isTrue, reason: '$mid');
  });

  test('Android nén bằng bộ nén của máy, gửi đủ điểm ảnh đã thu nhỏ', () async {
    final m = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
    const ch = MethodChannel('sbox/jpeg_encoder');
    Map? args;
    m.setMockMethodCallHandler(ch, (c) async {
      args = c.arguments as Map;
      return Uint8List.fromList([1, 2, 3]);
    });
    addTearDown(() => m.setMockMethodCallHandler(ch, null));
    final r = await prepareImageForUploadFast(_cutout(1600), maxEdge: 800, jpegQuality: 88);
    expect(r.bytes, [1, 2, 3]);
    expect((args!['width'], args!['height'], args!['quality']), (800, 800, 88));
    expect((args!['rgba'] as Uint8List).length, 800 * 800 * 4);
  });

  test('PNG nhỏ mà JPEG ra lớn hơn thì gửi file gốc', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final raw = img.encodePng(img.Image(width: 64, height: 64)..clear(img.ColorRgb8(20, 120, 120)));
    final r = await prepareImageForUploadFast(raw, maxEdge: 800, jpegQuality: 88);
    expect(r.decoded, isTrue);
    expect(r.bytes, raw);
  });

  test('ảnh không có nền trong suốt giữ nguyên màu', () {
    final im = img.Image(width: 300, height: 300)..clear(img.ColorRgb8(10, 120, 122));
    expect(identical(flattenOnWhite(im), im), isTrue);
  });
}
