import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/services/desktop_shell.dart';
import 'package:zkteco_flutter_client/services/windows_agent_import.dart';
import 'package:zkteco_flutter_client/utils/pos_print_trace.dart';
import 'package:zkteco_flutter_client/utils/pos_usb_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_windows_page_print.dart';
import 'package:zkteco_flutter_client/utils/pos_windows_spooler.dart';

const _store = '838c2517-cbc7-405d-883b-00ee5ce93f9d';

String _settings({String url = 'https://sboxpos.com', String store = _store, bool on = true, List<String>? ids}) =>
    jsonEncode({
      'ApiBaseUrl': url,
      'StoreId': store,
      'DeviceId': 'win-0123',
      'AutoStartAgent': on,
      'AssignedPrinterIds': ids ?? ['a', 'b'],
      'SettledJobIds': ['j1|k1', 'j2'],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  OldPrintAgent? parse(String json) =>
      OldPrintAgent.parse('SboxPrintAgent-POS', json, baseUrl: 'https://sboxpos.com', storeId: _store.toUpperCase());

  test('Print Agent cũ: chỉ nhận đúng máy chủ, đúng cửa hàng, đang bật', () {
    final a = parse(_settings())!;
    expect(a.printerIds, ['a', 'b']);
    expect(a.settledJobs, ['j1|k1', 'j2']);
    expect(parse(_settings(url: 'https://sboxhrm.com')), isNull);
    expect(parse(_settings(store: '00000000-0000-0000-0000-000000000000')), isNull);
    expect(parse(_settings(on: false)), isNull);
    expect(parse(_settings(ids: [])), isNull);
    expect(parse('hỏng'), isNull);
  });

  test('Máy in Agent cũ lưu bằng tên Windows trần vẫn khớp trong app', () {
    final list = PosUsbPrinter.windowsDevices(const [
      PosWinPrinter(name: 'XP-80', driver: 'XP-80', port: 'USB001'),
      PosWinPrinter(name: 'XP-80C', driver: 'XP-80C', port: 'USB002'),
    ]);
    expect(PosUsbPrinter.matchInList(list, 'XP-80C')?.deviceName, 'XP-80C');
    expect(PosUsbPrinter.matchInList(list, 'win:XP-80C|XP-80C')?.deviceName, 'XP-80C');
    expect(PosUsbPrinter.matchInList(list, 'XP-8'), isNull);
  });

  test('Phân biệt máy in văn phòng với máy nhiệt và máy ảo', () {
    bool office(String name, {String driver = '', String port = 'USB001'}) =>
        PosWinSpoolRules.isOffice(PosWinPrinter(name: name, driver: driver, port: port));
    expect(office('Canon LBP2900'), isTrue);
    expect(office('HP LaserJet M404', driver: 'HP Universal Printing PCL 6'), isTrue);
    expect(office('Bếp', driver: 'XP-80C'), isFalse);
    expect(office('EPSON TM-T82'), isFalse);
    expect(office('Microsoft Print to PDF', port: 'PORTPROMPT:'), isFalse);
  });

  test('Ghi vết lần in: hai lệnh song song không lẫn nhau', () async {
    final ok = PosPrintTrace(), bad = PosPrintTrace();
    await Future.wait([
      ok.run(() async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        PosPrintTrace.current!.printed++;
      }),
      bad.run(() async => PosPrintTrace.current!.reason = 'Máy in hết giấy'),
    ]);
    expect(ok.mayHavePaper, isTrue);
    expect(ok.reason, isNull);
    expect(bad.mayHavePaper, isFalse);
    expect(PosPrintTrace.current, isNull);
  });

  test('Ảnh trang: đổi đúng thứ tự màu, chỗ trong suốt thành giấy trắng', () {
    expect(rgbaToBgraOnWhite(Uint8List.fromList([10, 20, 30, 255, 0, 0, 0, 0])), [30, 20, 10, 255, 255, 255, 255, 255]);
  });

  test('In A4 qua driver Windows thật ra tệp PDF', () async {
    final out = File('${Directory.systemTemp.createTempSync('sbox-a4').path}\\a4.pdf');
    const w = 827, h = 1169;
    final px = Uint8List(w * h * 4)..fillRange(0, w * h * 4, 255);
    for (var y = 100; y < 200; y++) {
      for (var x = 100; x < 700; x++) {
        px.fillRange((y * w + x) * 4, (y * w + x) * 4 + 3, 0);
      }
    }
    final r = await PosWindowsSpooler.printPages('Microsoft Print to PDF', [PosWinPageImage(w, h, px)],
        copies: 2, outputFile: out.path);
    expect(r.outcome, PosWinPrintOutcome.printed, reason: r.reason);
    final pdf = latin1.decode(out.readAsBytesSync());
    expect(pdf, startsWith('%PDF'));
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf), hasLength(2));
    expect(pdf, contains('MediaBox'), reason: 'khổ giấy');
    final box = RegExp(r'/MediaBox\s*\[\s*0(?:\.0+)?\s+0(?:\.0+)?\s+([\d.]+)\s+([\d.]+)').firstMatch(pdf)!;
    expect(double.parse(box[1]!), closeTo(595, 3));
    expect(double.parse(box[2]!), closeTo(842, 3));
    out.parent.deleteSync(recursive: true);
  }, skip: Platform.isWindows ? false : 'Chỉ chạy trên Windows');

  test('Thoát từ khay: ngừng nhận lệnh in xong mới thoát', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    const ch = MethodChannel('com.sboxhrm/desktop');
    final calls = <String>[];
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(ch, (c) async {
      calls.add('${c.method} ${c.arguments}');
      return null;
    });
    DesktopShell.beforeExit = () async => calls.add('stop');
    DesktopShell.setBackground(false);
    DesktopShell.setBackground(true);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(calls, ['setBackground true'], reason: 'gộp nhịp tắt / bật');
    await m.handlePlatformMessage(ch.name, ch.codec.encodeMethodCall(const MethodCall('exit')), (_) {});
    expect(calls.skip(1), ['stop', 'quit null']);
    m.setMockMethodCallHandler(ch, null);
    debugDefaultTargetPlatformOverride = null;
  });
}
