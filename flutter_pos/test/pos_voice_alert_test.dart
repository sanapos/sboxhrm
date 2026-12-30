import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/utils/pos_qr_order_voice.dart';
import 'package:sbox_pos/utils/pos_voice_pack.dart';
import 'package:sbox_pos/utils/pos_voice_route.dart';
import 'package:sbox_pos/widgets/pos_pack_voice_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pos_voice_pack_test.dart' show fakePack;

/// Luồng đọc món của app Android 6 (SBOX KDS / SBOX POS) với bộ đọc của máy giả lập qua kênh.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ch = MethodChannel('com.sboxhrm/tts');
  final calls = <String>[];
  var viReady = false;
  List<Map<String, Object>> engines = [];

  Future<Object?> onKds(MethodCall c) async {
    calls.add(c.method == 'useEngine' ? 'useEngine:${(c.arguments as Map)['engine']}' : c.method);
    switch (c.method) {
      case 'viReady':
        return viReady;
      case 'ttsEngines':
        return {'engines': engines, 'googleInstalled': false, 'googleEnabled': false, 'playStore': false};
      case 'audioState':
        return {'music': 5, 'musicMax': 15, 'viAvailable': null};
    }
    return true;
  }

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    viReady = false;
    engines = [
      {'package': 'com.svox.pico', 'vi': false, 'offline': false, 'isDefault': true},
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, onKds);
    PosVoicePack.debugPack = PosVoicePack.parse(fakePack(['phơ4', 'bo2', 'ga2']));
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  Future<PosQrOrderVoiceAlert> speak(List<List<String>> turns, {bool append = false}) async {
    final v = PosQrOrderVoiceAlert.forTest();
    for (final t in turns) {
      await v.speakSequence(t, append: append);
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    debugDefaultTargetPlatformOverride = null;
    return v;
  }

  int n(String s) => calls.where((c) => c.startsWith(s)).length;

  test('chỉ có Pico: đọc bằng giọng trong app, đơn sau đọc nối đơn trước', () async {
    final v = await speak([
      ['Phở bò'],
      ['Phở gà'],
    ], append: true);
    expect(v.plan?.route, PosVoiceRoute.pack);
    expect(n('playPcm'), 2);
    expect(n('speak'), 0);
  });

  test('máy đọc được từ trước: vẫn gọi đọc như cũ, không dò thêm', () async {
    viReady = true;
    await speak([
      ['Phở bò', 'Phở gà'],
    ]);
    expect(n('speak'), 1);
    expect(n('playPcm') + n('ttsEngines'), 0);
  });

  test('có bộ đọc khác biết tiếng Việt: chuyển sang bộ đó', () async {
    engines.add({'package': 'vn.tts.khac', 'vi': true, 'offline': true, 'isDefault': false});
    await speak([
      ['Phở bò'],
    ]);
    expect(n('useEngine:vn.tts.khac'), 1);
    expect(n('speak'), 1);
  });

  test('không cách nào đọc được: chỉ kêu chuông', () async {
    PosVoicePack.debugPack = null;
    final v = await speak([
      ['Phở bò'],
    ]);
    expect(n('chime'), 1);
    expect(n('speak'), 0);
    expect(v.guide, contains('không có CH Play'));
  });

  testWidgets('bảng «Giọng đọc» nói rõ đang dùng giọng trong app và ghi nguồn giọng', (tester) async {
    final v = PosQrOrderVoiceAlert.forTest();
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(onPressed: () => v.showSettingsSheet(c), child: const Text('mo')),
      ),
    ));
    await tester.tap(find.text('mo'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(find.textContaining('dùng giọng có sẵn trong app'), findsOneWidget);
    expect(find.text(posPackVoice(null).credit), findsOneWidget);
    expect(find.textContaining('Google Text-to-Speech'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  group('Chọn giọng có sẵn trong app', () {
    late Directory dir;
    var openOk = true;
    setUp(() {
      openOk = true;
      dir = Directory.systemTemp.createTempSync('giong');
      final f = File('${dir.path}/g.svp')..writeAsBytesSync(fakePack(['phơ4', 'bo2']));
      final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(ch, (c) async {
        if (c.method != 'voiceOpen') return onKds(c);
        calls.add('voiceOpen:${(c.arguments as Map)['asset']}');
        return openOk ? f.path : null;
      });
      PosVoicePack.debugReset();
    });
    tearDown(() {
      PosVoicePack.debugReset();
      dir.deleteSync(recursive: true);
    });

    test('chọn giọng thì đọc bằng giọng đó kể cả khi máy có bộ đọc riêng, mở app lại vẫn nhớ', () async {
      viReady = true;
      final v = PosQrOrderVoiceAlert.forTest();
      expect(await v.setPackVoice('nam-nam'), isTrue);
      expect(v.plan?.route, PosVoiceRoute.pack);
      final again = await speak([
        ['Phở bò'],
      ]);
      expect(again.packVoiceId, 'nam-nam');
      expect(n('playPcm'), 1);
      expect(n('speak'), 0);
      expect(n('voiceOpen:assets/voice/nam-nam.sva'), 1);
    });

    test('về «Tự động» thì máy đọc như cũ', () async {
      viReady = true;
      final v = PosQrOrderVoiceAlert.forTest();
      await v.setPackVoice('nu-nam');
      expect(await v.setPackVoice(null), isTrue);
      final again = await speak([
        ['Phở bò'],
      ]);
      expect(again.packVoiceId, isNull);
      expect(n('speak'), 1);
      expect(n('playPcm'), 0);
    });

    test('máy không bung được giọng: báo không được, giữ giọng cũ', () async {
      viReady = true;
      openOk = false;
      final v = PosQrOrderVoiceAlert.forTest();
      expect(await v.setPackVoice('nam-bac'), isFalse);
      expect(v.packVoiceId, isNull);
      final again = await speak([
        ['Phở bò'],
      ]);
      expect(again.packVoiceId, isNull);
      expect(n('speak'), 1);
    });

    test('giọng đã lưu nay không bung được: vẫn đọc bằng cách khác, không câm', () async {
      viReady = true;
      SharedPreferences.setMockInitialValues({'pos_voice_pack_id': 'nam-bac'});
      openOk = false;
      await speak([
        ['Phở bò'],
      ]);
      expect(n('playPcm') + n('speak'), greaterThan(0));
    });
  });

  testWidgets('bấm chọn giọng trong bảng «Giọng đọc»: đánh dấu, ghi đúng nguồn', (tester) async {
    final v = PosQrOrderVoiceAlert.forTest();
    await tester.pumpWidget(MaterialApp(
      // Giao diện chung của app đặt màu chip riêng: không được làm mất chữ tên giọng.
      theme: ThemeData(chipTheme: const ChipThemeData(backgroundColor: Colors.white, color: WidgetStatePropertyAll(Colors.white))),
      home: Builder(
        builder: (c) => TextButton(onPressed: () => v.showSettingsSheet(c), child: const Text('mo')),
      ),
    ));
    await tester.tap(find.text('mo'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    for (final voice in kPosPackVoices) {
      final box = tester.widget<Material>(
          find.ancestor(of: find.text(voice.label), matching: find.byType(Material)).first);
      expect(box.color, Colors.transparent, reason: voice.label);
    }
    bool? chosen(String id) => tester.widget<Semantics>(find.byKey(ValueKey('giong-$id'))).properties.selected;
    expect(chosen('auto'), isTrue);
    await tester.tap(find.text('Nam miền Nam'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(v.packVoiceId, 'nam-nam');
    expect(chosen('nam-nam'), isTrue);
    expect(chosen('auto'), isFalse);
    expect(find.text(posPackVoice('nam-nam').credit), findsOneWidget);
    expect(find.textContaining('Đang dùng giọng có sẵn trong app'), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('đang chuẩn bị giọng: hiện phần trăm, không có vòng xoay, xong thì đánh dấu', (tester) async {
    final done = Completer<bool>();
    var percent = 0;
    String? chosen;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, setLocal) => PosPackVoicePicker(
            selected: chosen,
            tr: (s) => s,
            progress: () async => percent,
            onPick: (id) async {
              final ok = await done.future;
              setLocal(() => chosen = id);
              return ok;
            },
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Nữ miền Nam'));
    await tester.pump();
    expect(find.text('Đang chuẩn bị giọng, chờ một chút…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    percent = 42;
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.text('Đang chuẩn bị giọng, chờ một chút… 42%'), findsOneWidget);
    done.complete(true);
    await tester.pumpAndSettle();
    expect(find.textContaining('Đang chuẩn bị giọng'), findsNothing);
    expect(tester.widget<Semantics>(find.byKey(const ValueKey('giong-nu-nam'))).properties.selected, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('bảng «Giọng đọc» mở ngay khi máy còn đang dò bộ đọc; dò xong không đè giọng khách vừa chọn', (tester) async {
    final v = PosQrOrderVoiceAlert.forTest();
    await tester.runAsync(() => v.audioState());
    expect(v.plan?.route, PosVoiceRoute.pack);
    final probing = Completer<void>();
    engines = [
      {'package': kGoogleTtsPackage, 'vi': true, 'offline': true, 'isDefault': false},
    ];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      if (c.method == 'ttsEngines') await probing.future;
      return onKds(c);
    });
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (c) => TextButton(onPressed: () => v.showSettingsSheet(c), child: const Text('mo')),
      ),
    ));
    await tester.tap(find.text('mo'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(probing.isCompleted, isFalse);
    expect(find.text('Giọng đọc'), findsOneWidget);
    await tester.tap(find.text('Nam miền Nam'));
    await tester.pump();
    probing.complete();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(v.packVoiceId, 'nam-nam');
    expect(v.plan?.route, PosVoiceRoute.pack);
    expect(find.text(posPackVoice('nam-nam').credit), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });
}
