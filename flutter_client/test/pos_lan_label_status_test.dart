import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_transport.dart';

void main() {
  group('LAN: không hỏi giấy kiểu ESC/POS với máy tem TSPL/ZPL (B23c)', () {
    test('TSPL / ZPL nhận ra là ngôn ngữ tem', () {
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(ascii.encode('SIZE 50.0 mm, 30.0 mm\r\nGAP 2 mm, 0 mm\r\n')), isTrue);
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(ascii.encode('\r\nCLS\r\n')), isTrue);
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(ascii.encode('^XA^PW400^LL240^XZ')), isTrue);
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(ascii.encode('~SD20^XA^XZ')), isTrue);
    });

    test('ESC/POS (ESC @, GS v 0…) vẫn hỏi trạng thái giấy', () {
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(const [0x1B, 0x40, 0x41]), isFalse);
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(const [0x1D, 0x76, 0x30, 0x00]), isFalse);
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(ascii.encode('Ban 5 - Pho bo\n')), isFalse);
      expect(PosPrinterTransport.lanPayloadIsLabelLanguage(const []), isFalse);
    });
  });
}
