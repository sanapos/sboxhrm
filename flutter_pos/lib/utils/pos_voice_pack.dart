/// Giọng Việt đóng sẵn trong app: gói các tiếng / cụm từ đã thu sẵn, ghép lại thành câu.
/// Đọc được khi mất mạng, không cần cài gì thêm trên máy.
/// File này giống hệt nhau ở flutter_client và flutter_pos.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'pos_voice_text.dart';

/// Một giọng có sẵn trong app. Nguồn và giấy phép: flutter_client/tool/voice/NGUON-GIONG.md.
class PosPackVoice {
  const PosPackVoice(this.id, this.label, this.credit, {this.packed = true});

  final String id;
  final String label;
  final String credit;

  /// Để trong app ở dạng nén cho nhẹ: lần chọn đầu tiên phải bung ra.
  final bool packed;

  String get asset => packed ? 'assets/voice/$id.sva' : PosVoicePack.asset;
}

const _vieneu = 'VieNeu-TTS · Apache 2.0';

/// Giọng đầu tiên là giọng dùng khi khách chưa chọn: không nén, máy nào cũng đọc được ngay.
const kPosPackVoices = [
  PosPackVoice('vi', 'Nữ miền Bắc', 'VAIS-1000 · CC BY 4.0', packed: false),
  PosPackVoice('nu-bac', 'Nữ miền Bắc 2', _vieneu),
  PosPackVoice('nam-bac', 'Nam miền Bắc', _vieneu),
  PosPackVoice('nu-nam', 'Nữ miền Nam', _vieneu),
  PosPackVoice('nam-nam', 'Nam miền Nam', _vieneu),
];

PosPackVoice posPackVoice(String? id) =>
    kPosPackVoices.firstWhere((v) => v.id == id, orElse: () => kPosPackVoices.first);

/// Bung giọng nén trên máy, trả đường dẫn tệp `.svp`; null = không bung được.
typedef PosVoiceOpen = Future<String?> Function(PosPackVoice voice);

class _Clip {
  const _Clip(this.offset, this.samples);
  final int offset;
  final int samples;
}

/// Tệp `.svp`: «SVP1», tần số lấy mẫu u16, số cụm dài nhất u8, bỏ trống u8, số mục u32, rồi mỗi mục:
/// độ dài khóa u8 + khóa UTF-8 + vị trí u32 + số mẫu u32. Sau cùng là âm thanh IMA ADPCM 4 bit.
class PosVoicePack {
  PosVoicePack._(this._data, this._clips, this._audioStart, this.sampleRate, this.maxPhrase);

  static const asset = 'assets/voice/vi.svp';

  final Uint8List _data;
  final Map<String, _Clip> _clips;
  final int _audioStart;
  final int sampleRate;
  final int maxPhrase;

  int get length => _clips.length;
  bool has(String key) => _clips.containsKey(key);

  static PosVoicePack? parse(Uint8List data) {
    try {
      if (data.length < 12 || ascii.decode(data.sublist(0, 4)) != 'SVP1') return null;
      final v = ByteData.sublistView(data);
      final rate = v.getUint16(4, Endian.little);
      final count = v.getUint32(8, Endian.little);
      final clips = <String, _Clip>{};
      var p = 12;
      for (var i = 0; i < count; i++) {
        final n = data[p++];
        final key = utf8.decode(Uint8List.sublistView(data, p, p + n));
        p += n;
        clips[key] = _Clip(v.getUint32(p, Endian.little), v.getUint32(p + 4, Endian.little));
        p += 8;
      }
      if (clips.isEmpty || rate == 0) return null;
      final end = clips.values.fold<int>(0, (m, c) {
        final e = c.offset + (c.samples + 1) ~/ 2;
        return e > m ? e : m;
      });
      if (p + end > data.length) return null;
      return PosVoicePack._(data, clips, p, rate, data[6] == 0 ? 1 : data[6]);
    } catch (_) {
      return null;
    }
  }

  static Future<PosVoicePack?>? _loading;
  static String? _loadingId;
  static bool _debug = false;
  static bool _debugBundled = false;

  @visibleForTesting
  static set debugPack(PosVoicePack? p) {
    _debug = true;
    _debugBundled = p != null;
    _loading = Future.value(p);
  }

  /// Bỏ gói giả, nạp thật như trong app.
  @visibleForTesting
  static void debugReset() {
    _debug = false;
    _loading = null;
    _loadingId = null;
  }

  /// App này có kèm giọng không. SBOX HRM có màn bếp nhưng không kèm (gói cài nhẹ hơn 35 MB) nên đừng mời chọn giọng.
  static Future<bool> bundled() async {
    if (_debug) return _debugBundled;
    try {
      return (await AssetManifest.loadFromAssetBundle(rootBundle)).listAssets().contains(asset);
    } catch (e) {
      debugPrint('Gói giọng: $e');
      return false;
    }
  }

  /// Giọng [id] trong app (bỏ trống = giọng đầu tiên); null nếu bản app này không kèm hoặc máy không bung được.
  /// Mỗi lúc chỉ giữ một giọng trong bộ nhớ.
  static Future<PosVoicePack?> load({String? id, PosVoiceOpen? open}) {
    final v = posPackVoice(id);
    final cur = _loading;
    if (cur != null && (_debug || _loadingId == v.id)) return cur;
    final next = _read(v, open);
    _loading = next;
    _loadingId = v.id;
    unawaited(next.then((p) {
      // Hỏng thì lần sau thử lại.
      if (p == null && identical(_loading, next)) _loading = null;
    }));
    return next;
  }

  static Future<PosVoicePack?> _read(PosPackVoice v, PosVoiceOpen? open) async {
    try {
      if (v.packed) {
        final path = await open?.call(v);
        return path == null ? null : parse(await File(path).readAsBytes());
      }
      final d = await rootBundle.load(v.asset);
      return parse(d.buffer.asUint8List(d.offsetInBytes, d.lengthInBytes));
    } catch (e) {
      debugPrint('Gói giọng ${v.id}: $e');
      return null;
    }
  }

  List<PosVoiceUnit> units(String text) => posVoiceUnits(text, has, maxPhrase: maxPhrase);

  @visibleForTesting
  Int16List renderKey(String key) {
    final c = _clips[key]!;
    final out = Int16List(c.samples);
    _decode(c, out, 0);
    return out;
  }

  /// Cả câu thành PCM 16 bit mono.
  Int16List render(String text) {
    final us = units(text);
    var total = 0;
    for (final u in us) {
      total += (_clips[u.key]?.samples ?? 0) + _gap(u.pauseMs);
    }
    final out = Int16List(total);
    var at = 0;
    for (final u in us) {
      final c = _clips[u.key];
      if (c != null) {
        _decode(c, out, at);
        at += c.samples;
      }
      at += _gap(u.pauseMs);
    }
    return out;
  }

  /// Giữa hai tiếng liền nhau vẫn cần một khe rất ngắn cho rõ chữ.
  int _gap(int pauseMs) => sampleRate * (pauseMs > 0 ? pauseMs : 18) ~/ 1000;

  static const _indexTable = [-1, -1, -1, -1, 2, 4, 6, 8, -1, -1, -1, -1, 2, 4, 6, 8];
  static const _steps = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66, 73, 80, 88,
        97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307, 337, 371, 408, 449, 494, 544, 598, 658,
        724, 796, 876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066, 2272, 2499, 2749, 3024, 3327, 3660,
        4026, 4428, 4871, 5358, 5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899, 15289, 16818,
        18500, 20350, 22385, 24623, 27086, 29794, 32767,
      ];

  void _decode(_Clip c, Int16List out, int at) {
    var pred = 0, index = 0;
    final base = _audioStart + c.offset;
    for (var i = 0; i < c.samples; i++) {
      final byte = _data[base + (i >> 1)];
      final nib = i.isEven ? byte & 15 : byte >> 4;
      final step = _steps[index];
      var diff = step >> 3;
      if (nib & 4 != 0) diff += step;
      if (nib & 2 != 0) diff += step >> 1;
      if (nib & 1 != 0) diff += step >> 2;
      pred += nib & 8 != 0 ? -diff : diff;
      if (pred > 32767) pred = 32767;
      if (pred < -32768) pred = -32768;
      index += _indexTable[nib];
      if (index < 0) index = 0;
      if (index > 88) index = 88;
      out[at + i] = pred;
    }
  }
}
