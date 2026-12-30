import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_voice_pack.dart';
import 'package:zkteco_flutter_client/utils/pos_voice_route.dart';
import 'package:zkteco_flutter_client/utils/pos_voice_text.dart';

/// Gói giọng giả: mỗi mảnh dài [samples] mẫu, âm thanh là các byte 0x77 (sóng tăng dần, khác im lặng).
Uint8List fakePack(List<String> keys, {int samples = 160, int rate = 16000, int maxPhrase = 3}) {
  final b = BytesBuilder();
  void u32(int v) => b.add([v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255]);
  b
    ..add(ascii.encode('SVP1'))
    ..add([rate & 255, rate >> 8, maxPhrase, 0]);
  u32(keys.length);
  for (var i = 0; i < keys.length; i++) {
    final k = utf8.encode(keys[i]);
    b
      ..add([k.length])
      ..add(k);
    u32(i * (samples ~/ 2));
    u32(samples);
  }
  b.add(List.filled(keys.length * (samples ~/ 2), 0x77));
  return b.toBytes();
}

/// Giọng thật trong app. Giọng nén (`.sva`) chỉ Android mới giải được âm thanh, ở đây lấy bảng tiếng kèm âm thanh câm.
PosVoicePack? realPack(PosPackVoice v) {
  final b = File(v.asset).readAsBytesSync();
  if (!v.packed) return PosVoicePack.parse(b);
  if (ascii.decode(b.sublist(0, 4)) != 'SVA1') return null;
  final n = ByteData.sublistView(b).getUint32(8, Endian.little);
  final all = Uint8List(n + 40 * 1000 * 1000)..setRange(0, n, b, 12);
  return PosVoicePack.parse(all);
}

void main() {
  group('Chọn cách đọc', () {
    const pico = PosTtsEngineInfo(package: 'com.svox.pico', isDefault: true);
    const google = PosTtsEngineInfo(package: kGoogleTtsPackage, vi: true, offline: true);
    const googleOnline = PosTtsEngineInfo(package: kGoogleTtsPackage, vi: true);
    const other = PosTtsEngineInfo(package: 'vn.tts.khac', vi: true, offline: true);

    test('máy đang đọc được thì giữ nguyên, dù có gói giọng', () {
      expect(planPosVoice(systemHasVi: true, engines: const [google], packReady: true).route, PosVoiceRoute.system);
    });
    test('T2: chỉ có Pico, dùng giọng trong app', () {
      expect(planPosVoice(systemHasVi: false, engines: const [pico], packReady: true).route, PosVoiceRoute.pack);
    });
    test('D2 đời 2: không có bộ đọc nào, dùng giọng trong app', () {
      expect(planPosVoice(systemHasVi: false, packReady: true).route, PosVoiceRoute.pack);
    });
    test('Google đã có giọng Việt nhưng Pico là mặc định: dùng Google', () {
      final p = planPosVoice(systemHasVi: false, engines: const [pico, other, google], packReady: true);
      expect((p.route, p.engine), (PosVoiceRoute.engine, kGoogleTtsPackage));
    });
    test('Google phải có mạng mới đọc: ưu tiên giọng trong app, không có gói mới dùng Google', () {
      expect(planPosVoice(systemHasVi: false, engines: const [pico, googleOnline], packReady: true).route,
          PosVoiceRoute.pack);
      expect(planPosVoice(systemHasVi: false, engines: const [pico, googleOnline], packReady: false).engine,
          kGoogleTtsPackage);
    });
    test('không cách nào đọc được: chuông', () {
      final p = planPosVoice(systemHasVi: false, engines: const [pico], packReady: false);
      expect((p.route, p.canSpeak), (PosVoiceRoute.chime, false));
    });
    test('dữ liệu dò từ Android thiếu / sai kiểu không làm hỏng', () {
      expect(PosTtsProbe.fromMap(null).engines, isEmpty);
      final p = PosTtsProbe.fromMap({
        'engines': [
          {'package': 'com.svox.pico', 'vi': false},
          {'package': ''},
          7,
        ],
        'playStore': true,
      });
      expect(p.engines.single.package, 'com.svox.pico');
      expect(p.playStore, isTrue);
    });
    test('hướng dẫn theo đúng tình trạng máy', () {
      expect(posVoiceGuide(const PosTtsProbe(googleInstalled: true)), contains('bị tắt'));
      expect(posVoiceGuide(const PosTtsProbe(googleInstalled: true, googleEnabled: true)), contains('tải tiếng Việt'));
      expect(posVoiceGuide(const PosTtsProbe(playStore: true)), contains('CH Play'));
      expect(posVoiceGuide(const PosTtsProbe()), contains('không có CH Play'));
    });
  });

  group('Số thành chữ', () {
    const cases = {
      '0': 'không', '5': 'năm', '10': 'mười', '15': 'mười lăm', '21': 'hai mươi mốt', '24': 'hai mươi bốn',
      '101': 'một trăm linh một', '333': 'ba trăm ba mươi ba', '500': 'năm trăm', '1000': 'một nghìn',
      '1005': 'một nghìn không trăm linh năm', '25000': 'hai mươi lăm nghìn', '1200000': 'một triệu hai trăm nghìn',
      '05': 'không năm',
    };
    cases.forEach((k, v) => test(k, () => expect(posVoiceNumber(k), v)));
  });

  group('Khóa từng tiếng', () {
    test('cách đặt dấu và kiểu gõ dấu rời ra cùng một khóa', () {
      expect(posVoiceSyllableKey('Hòa'), 'hoa2');
      expect(posVoiceSyllableKey('hoà'), 'hoa2');
      expect(posVoiceSyllableKey('thuý'), posVoiceSyllableKey('thúy'));
      expect(posVoiceSyllableKey('pho\u031b\u0309'), 'phơ4');
      expect(posVoiceSyllableKey('phở'), 'phơ4');
      expect(posVoiceSyllableKey('cơm'), 'cơm1');
    });
  });

  group('Câu thành các mảnh âm', () {
    final keys = {
      for (final w in 'món mới bàn năm phở bò số lượng hai một tái trà sữa ít đá không hành cáp pi da ét bê hát gà '
              'mi li lít trăm khu a mười phẩy và phần sáu bảy ca phê ta cô la'
          .split(' '))
        posVoiceSyllableKey(w),
      'sô3 lương6', 'tra2 sưa5', 'mon3 mơi3 ban2',
    };
    List<PosVoiceUnit> u(String s) => posVoiceUnits(s, keys.contains, maxPhrase: 3);

    test('ghép cụm dài nhất, nghỉ đúng dấu câu', () {
      expect(u('Món mới bàn 5. Phở bò, số lượng 2').map((e) => '$e').join(' | '),
          'mon3 mơi3 ban2 | năm1~$kVoicePauseStop | phơ4 | bo2~$kVoicePauseComma | sô3 lương6 | hai1');
    });
    test('không ghép cụm qua chỗ nghỉ', () {
      expect(u('số. lượng').map((e) => e.key), ['sô3', 'lương6']);
    });
    test('dung tích, số lẻ, tên bàn có chữ', () {
      expect(u('500ml').map((e) => e.key).join(' '), 'năm1 trăm1 mi1 li1 lit3');
      expect(u('1,5').map((e) => e.key).join(' '), 'môt6 phây4 năm1');
      expect(u('A10').map((e) => e.key).join(' '), 'a1 mươi2');
    });
    test('tên nước ngoài và chữ viết tắt vẫn đọc được', () {
      expect(u('Pizza').map((e) => e.key).join(' '), 'pi1 da1');
      expect(u('cap').map((e) => e.key).join(' '), 'cap3');
      expect(u('BH').map((e) => e.key).join(' '), 'bê1 hat3');
    });
    test('mọi mảnh trả ra đều có trong gói', () {
      for (final s in ['Xyz ## 😀 Bún đậu mắm tôm!!! @@', '....', '', 'QWRT 007', '한국 비빔밥 phở']) {
        expect(u(s).every((e) => keys.contains(e.key)), isTrue, reason: s);
      }
      expect(u(''), isEmpty);
    });
  });

  group('Gói giọng', () {
    test('đọc gói và ghép câu đúng độ dài, có tiếng', () {
      final p = PosVoicePack.parse(fakePack(['phơ4', 'bo2']))!;
      final pcm = p.render('Phở bò.');
      expect(pcm.length, 160 + 160 + 16 * 18 + 16 * kVoicePauseStop);
      expect(pcm.any((x) => x.abs() > 1000), isTrue);
    });
    test('gói hỏng hoặc cụt thì bỏ qua, không văng', () {
      final ok = fakePack(['phơ4']);
      expect(PosVoicePack.parse(Uint8List(0)), isNull);
      expect(PosVoicePack.parse(Uint8List.fromList(utf8.encode('không phải gói giọng'))), isNull);
      expect(PosVoicePack.parse(ok.sublist(0, ok.length - 40)), isNull);
    });
  });

  for (final voice in kPosPackVoices) {
    group('Giọng thật trong app: ${voice.label}', () {
      late PosVoicePack pack;
      setUpAll(() => pack = realPack(voice)!);

      test('đủ tiếng cho tên món và câu của màn bếp', () {
        const lines = [
          'Món mới bàn 12 - Khu sân vườn',
          'Phở bò tái, số lượng 2',
          'Bún chả Hà Nội, số lượng 1. thêm topping trân châu đen số lượng 1. Khách hàng báo: ít cay, không hành',
          'Trà đào cam sả, số lượng 21',
          'Gà ủ muối hoa tiêu, ếch xào sả ớt, mực chiên giòn, nghêu hấp sả, gỏi ngó sen tôm thịt',
          'Có 15 món cần chế biến trên 4 bàn',
          'Có khách đặt món tại bàn 5',
          'Lẩu riêu cua bắp bò sườn sụn, khoẻ, thuỷ sản, quẩy, nguyễn, khuỷu, rượu, giặt, quyển',
        ];
        for (final l in lines) {
          final words = RegExp(r'[a-zà-ỹđ]+', caseSensitive: false)
              .allMatches(l.replaceAll('topping', 'tóp pinh'))
              .map((m) => posVoiceSyllableKey(m[0]!));
          expect(words.where((w) => !pack.has(w)), isEmpty, reason: l);
          final pcm = pack.render(l);
          expect(pcm.length / pack.sampleRate, inInclusiveRange(1, 14), reason: l);
        }
      });
      test('cụm hay gặp đọc liền hơi, số đếm có đủ', () {
        expect(pack.units('Món mới bàn 12').map((u) => u.key), ['mon3 mơi3', 'ban2 mươi2 hai1']);
        expect(pack.units('Phở bò tái').length, 1);
        for (var n = 0; n <= 1000; n++) {
          for (final w in posVoiceNumber('$n').split(' ')) {
            expect(pack.has(posVoiceSyllableKey(w)), isTrue, reason: '$n: $w');
          }
        }
      });
    });
  }

  group('Giọng thật trong app: âm thanh', () {
    final pack = realPack(kPosPackVoices.first)!;
    test('mọi tiếng đều nghe được: không quá ngắn, không câm, không vỡ', () {
      for (final k in ['phơ4', 'bo2', 'ca3', 'lâu4', 'rươu6', 'ech3', 'a1', 'i1']) {
        if (!pack.has(k)) continue;
        final pcm = pack.renderKey(k);
        expect(pcm.length / pack.sampleRate, inInclusiveRange(0.09, 0.7), reason: k);
        expect(pcm.reduce((a, b) => a.abs() > b.abs() ? a : b).abs(), greaterThan(6000), reason: k);
      }
    });
  });

  test('mỗi giọng trong danh sách đều có tệp trong app, đúng loại', () {
    for (final v in kPosPackVoices) {
      final f = File(v.asset);
      expect(f.existsSync(), isTrue, reason: v.asset);
      expect(ascii.decode(f.openSync().readSync(4)), v.packed ? 'SVA1' : 'SVP1', reason: v.asset);
    }
    expect(kPosPackVoices.first.packed, isFalse);
    expect(kPosPackVoices.map((v) => v.id).toSet().length, kPosPackVoices.length);
  });
}
