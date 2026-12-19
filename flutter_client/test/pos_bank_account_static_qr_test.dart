import 'dart:convert';
import 'dart:math';

import 'package:barcode/barcode.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:zkteco_flutter_client/models/cash_transaction.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/utils/pos_bank_account_number.dart';
import 'package:zkteco_flutter_client/utils/pos_einvoice_qr.dart';
import 'package:zkteco_flutter_client/utils/pos_qr_image_decode.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_store_settings.dart';
import 'package:zkteco_flutter_client/utils/pos_vietqr_helper.dart';

/// Số tài khoản có chữ (kiểu tài khoản định danh / gắn loa) — số giả để thử.
const _alphaAcc = 'AB12CD3400000567';

/// Thẻ QR tĩnh kiểu tấm in sẵn của ngân hàng: VietQR POI=11, không số tiền.
String _staticVietQr() => PosVietQrHelper.emvPayload(bankBin: '970407', accountNumber: _alphaAcc)!;

PosSaleOrder _order({double total = 125000}) => PosSaleOrder(
      id: '5f3a9c10-0000-0000-0000-000000000000',
      orderNo: 'HD191226001',
      subTotal: total,
      total: total,
      balanceDue: total,
    );

/// Ảnh «chụp» tấm QR: mã [data] phóng to, nằm lệch giữa trên nền xám nhiễu.
Uint8List _photoOfQr(String data, {int module = 5, int canvas = 900}) {
  final qr = Barcode.qrCode(errorCorrectLevel: BarcodeQRCorrectionLevel.medium);
  const probe = 100000.0;
  final rowH = qr.make(data, width: probe, height: probe).whereType<BarcodeBar>().first.height;
  final n = (probe / rowH).round();
  final rnd = Random(7);
  final im = img.Image(width: canvas, height: (canvas * 1.4).round());
  for (var y = 0; y < im.height; y++) {
    for (var x = 0; x < im.width; x++) {
      final v = 120 + rnd.nextInt(90);
      im.setPixelRgb(x, y, v, (v * 0.8).round(), (v * 0.9).round());
    }
  }
  final size = (n + 8) * module;
  final ox = (im.width - size) ~/ 2 + 30;
  final oy = (im.height - size) ~/ 2 - 80;
  img.fillRect(im, x1: ox, y1: oy, x2: ox + size, y2: oy + size, color: img.ColorRgb8(250, 250, 250));
  for (final e in qr.make(data, width: n.toDouble(), height: n.toDouble()).whereType<BarcodeBar>()) {
    if (!e.black) continue;
    final y = e.top.round();
    for (var x = e.left.round(); x < (e.left + e.width).round(); x++) {
      final px = ox + (x + 4) * module, py = oy + (y + 4) * module;
      img.fillRect(im, x1: px, y1: py, x2: px + module - 1, y2: py + module - 1, color: img.ColorRgb8(20, 20, 30));
    }
  }
  return Uint8List.fromList(img.encodeJpg(im, quality: 85));
}

void main() {
  group('Số tài khoản nhận chữ', () {
    test('chuẩn hóa: viết hoa, bỏ dấu chấm / khoảng trắng', () {
      expect(PosBankAccountNumber.normalize(' ab12.cd34-0000 0567 '), _alphaAcc);
      expect(PosBankAccountNumber.normalize('14.17.222222'), '1417222222');
      expect(PosBankAccountNumber.validate(_alphaAcc.toLowerCase()), isNull);
      expect(PosBankAccountNumber.validate(''), isNotNull);
      expect(PosBankAccountNumber.validate('A' * 20), isNotNull, reason: 'VietQR tối đa 19 ký tự');
    });

    test('ô nhập: gõ chữ thường thành chữ hoa, chặn ký tự lạ và quá 19 ký tự', () {
      const f = PosBankAccountNumberFormatter();
      TextEditingValue typed(String s) =>
          f.formatEditUpdate(TextEditingValue.empty, TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length)));
      expect(typed('ms00p').text, 'MS00P');
      expect(typed('12.34 ab').text, '1234AB');
      expect(typed('X' * 25).text.length, 19);
      expect(typed('ms00p').selection.baseOffset, 5);
    });

    test('VietQR động sinh tại máy với số tài khoản có chữ (EMVCo, CRC đúng)', () {
      final p = PosVietQrHelper.emvPayload(
          bankBin: '970407', accountNumber: _alphaAcc, amount: 125000, description: 'POS HD191226001')!;
      expect(p, contains('0116$_alphaAcc'));
      expect(p, contains('5406125000'));
      final body = p.substring(0, p.length - 4);
      expect(p.substring(p.length - 4), PosVietQrHelper.crc16(body).toRadixString(16).toUpperCase().padLeft(4, '0'));
      final t = PosVietQrHelper.parseVietQrTransfer(p)!;
      expect(t.bin, '970407');
      expect(t.account, _alphaAcc);
      expect(t.service, 'QRIBFTTA');
    });

    test('URL img.vietqr.io của tài khoản có chữ → in bill sinh mã tại máy', () {
      final acc = BankAccount(
        id: 'b1',
        accountName: 'HKD THU',
        accountNumber: _alphaAcc,
        bankCode: '970407',
        bankName: 'Techcombank',
        isDefault: true,
      );
      final url = PosVietQrHelper.qrImageUrlForOrder(_order(), accounts: [acc])!;
      expect(url, startsWith('https://img.vietqr.io/image/970407-$_alphaAcc-'));
      final emv = PosVietQrHelper.emvPayloadFromImageUrl(url)!;
      expect(PosVietQrHelper.parseVietQrTransfer(emv)!.account, _alphaAcc);
      expect(emv, contains('5406125000'));
    });

    test('tài khoản có chữ của cửa hàng không bị coi là VA Tingee', () {
      BankAccount acc(String n, {String? note}) =>
          BankAccount(id: n, accountName: 'X', accountNumber: n, bankCode: '970407', bankName: 'TCB', note: note);
      expect(PosVietQrHelper.isTingeeVaRecord(acc(_alphaAcc)), isFalse);
      expect(PosVietQrHelper.isTingeeVaRecord(acc('TGE123VCB')), isTrue);
      expect(PosVietQrHelper.isTingeeVaRecord(acc('9704000111', note: 'Tingee VA')), isTrue);
    });

    test('số ở cổng Tingee: VA theo TGE / bản ghi «Tingee VA», không theo chữ cái', () {
      BankAccount acc(String n, {String? note}) =>
          BankAccount(id: n, accountName: 'X', accountNumber: n, bankCode: '970418', bankName: 'BIDV', note: note);
      final list = [acc('9935364556', note: 'Tingee VA'), acc(_alphaAcc)];
      // STK thật có chữ đang làm số nhận tiền → không phải VA (trước đây bị giữ lại, đổi STK không ăn).
      expect(PosVietQrHelper.isVirtualAccount(_alphaAcc, list), isFalse);
      // VA toàn số do Tingee cấp → là VA.
      expect(PosVietQrHelper.isVirtualAccount('9935364556', list), isTrue);
      expect(PosVietQrHelper.isVirtualAccount('TGE123VCB'), isTrue);
      expect(PosVietQrHelper.isVirtualAccount('1234567890', list), isFalse);
      expect(PosVietQrHelper.isVirtualAccount(''), isFalse);
    });
  });

  group('QR tĩnh trên hóa đơn', () {
    test('không có tài khoản → in mã tĩnh; VietQR chuyển khoản thì kèm số tiền', () {
      final url = PosVietQrHelper.qrImageUrlForOrder(_order(), accounts: const [], staticQrPayload: _staticVietQr())!;
      final data = posInlineQrData(url)!;
      expect(data, contains('0116$_alphaAcc'));
      expect(data, contains('010212'), reason: 'QR động (POI 12) khi đã chèn số tiền');
      expect(data, contains('5406125000'));
    });

    test('mã tĩnh không phải VietQR (ví, link) → in nguyên nội dung', () {
      const raw = 'https://qr.example.vn/pay/shop-123';
      final url = PosVietQrHelper.qrImageUrlForOrder(_order(), accounts: const [], staticQrPayload: raw)!;
      expect(posInlineQrData(url), raw);
    });

    test('có tài khoản → QR động thắng; đơn đã trả đủ → không in mã', () {
      final acc = BankAccount(
          id: 'b1', accountName: 'X', accountNumber: '0123456789', bankCode: '970436', bankName: 'VCB', isDefault: true);
      final url = PosVietQrHelper.qrImageUrlForOrder(_order(), accounts: [acc], staticQrPayload: _staticVietQr())!;
      expect(url, startsWith('https://img.vietqr.io/'));
      final paid = PosSaleOrder(
          id: 'o2', orderNo: 'HD2', subTotal: 1000, total: 1000, paidAmount: 1000, balanceDue: 0, status: 'Completed');
      expect(PosVietQrHelper.qrImageUrlForOrder(paid, accounts: const [], staticQrPayload: _staticVietQr()), isNull);
      expect(PosVietQrHelper.qrImageUrlForOrder(_order(), accounts: const []), isNull);
    });

    test('lưu trong thiết lập cửa hàng: khóa riêng staticQr, chỉ ghi khi nêu rõ nhóm', () {
      const s = PosSellStoreSettings(staticQrPayload: 'ABC');
      final all = jsonDecode(s.mergeSellTax('{"vietQr":{"bankAccountId":"x"},"staticQr":{"payload":"OLD"}}')) as Map;
      expect((all['staticQr'] as Map)['payload'], 'OLD', reason: 'lưu nhóm khác không đè mã tĩnh');
      final only = jsonDecode(s.mergeSellTax('{}', sections: {PosSellStoreSection.staticQr})) as Map;
      expect((only['staticQr'] as Map)['payload'], 'ABC');
      expect(PosSellStoreSettings.parseStaticQr(jsonEncode(only)), 'ABC');
      expect(PosSellStoreSettings.parseStaticQr('{}'), isNull);
      expect(const PosSellStoreSettings().withServerStaticQr(jsonEncode(only)).staticQrPayload, 'ABC');
    });

    test('đọc được mã từ ảnh chụp tấm QR (mã nhỏ, lệch, nền nhiễu)', () {
      final payload = _staticVietQr();
      expect(posDecodeQrFromImageBytes(_photoOfQr(payload)), payload);
      expect(posDecodeQrFromImageBytes(_photoOfQr(payload, module: 3, canvas: 1400)), payload);
      expect(posDecodeQrFromImageBytes(Uint8List.fromList(img.encodePng(img.Image(width: 50, height: 50)))), isNull);
    });
  });
}
