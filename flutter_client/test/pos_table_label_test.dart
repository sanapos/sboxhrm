import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_print_template.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_compiler.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_runtime.dart';
import 'package:zkteco_flutter_client/utils/pos_print_template_v2_presets.dart';
import 'package:zkteco_flutter_client/utils/pos_resource_words.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/pos_table_label.dart';

/// Dòng tên ô trên giấy: phòng karaoke «P.101» từng in ra «Bàn: P.101». Phiếu chỉ có tên ô nên phải tra lại loại ô.

PosServiceResourceDto _tile(String area, String name, [String kind = 'Table']) => PosServiceResourceDto.fromJson(
    {'id': '$area$name', 'name': name, 'code': name, 'areaId': area, 'areaName': area, 'resourceKind': kind});

/// Từng dòng chữ sẽ ra giấy.
List<String> _paper(PosPrintCompiledOutput out) => [for (final l in out.printImageLines) l.text];

List<String> _invoice(String area, String name) => _paper(PosPrintTemplateRuntime.compileSaleOrder(
      template: PosPrintTemplateV2Presets.build(
          documentType: PosPrintDocumentTypes.saleInvoice, paperSize: 'K80', printerProfile: 'generic'),
      order: PosSaleOrder.fromJson({
        'id': 'o', 'orderNo': 'HD261229260001', 'saleDate': '2026-12-29T11:38:00Z', 'total': 50000, 'paidAmount': 50000,
        'serviceResourceName': name, 'serviceAreaName': area,
        'lines': [{'productId': 'p', 'productName': 'Nước suối', 'qty': 2, 'unitPrice': 25000, 'lineTotal': 50000}],
      }),
      storeName: 'QA',
    ));

/// Phiếu bếp nhận tên ô đã gộp khu: «Tầng 1 · P.101».
List<String> _kitchen(String area, String name) => _paper(PosPrintTemplateRuntime.compileKitchenSlip(
      template: PosPrintTemplateV2Presets.build(
          documentType: PosPrintDocumentTypes.kitchenSlip, paperSize: 'K80', printerProfile: 'generic'),
      tableName: formatPosTableLabel(areaName: area, tableName: name),
      isCancel: false,
      lines: const [(name: 'Mì xào', qty: '1', unit: null, note: null)],
      senderName: 'QA',
      orderNo: 'HD261229260001',
      sentAt: DateTime(2026, 12, 29, 18, 38),
    ));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    PosSellSettingsHelper.lastProfile = null;
    posKnownResources = const [];
  });

  const hourly = PosSellProfile.roomHourly;

  for (final (profile, kind, area, name, invoice, kitchen) in const [
    (hourly, 'Room', 'Tầng 1', 'P.101', 'Phòng: P.101    Khu: Tầng 1', 'Phòng: Tầng 1 · P.101'),
    (hourly, 'Room', 'Tầng 1', 'VIP 1', 'Phòng: VIP 1    Khu: Tầng 1', 'Phòng: Tầng 1 · VIP 1'),
    (hourly, 'Room', 'Tầng 1', 'Phòng VIP 1', 'Phòng VIP 1    Khu: Tầng 1', 'Tầng 1 · Phòng VIP 1'),
    (hourly, 'Room', '', 'VIP 1', 'Phòng: VIP 1', 'Phòng: VIP 1'),
    (hourly, 'Room', 'Phòng lớn', '01', 'Phòng: 01    Khu: Phòng lớn', 'Phòng lớn · 01'),
    (hourly, 'Table', 'Sảnh', '05', 'Bàn: 05    Khu: Sảnh', 'Bàn: Sảnh · 05'),
    (hourly, 'Table', 'Sảnh', 'Bàn bi-a 1', 'Bàn bi-a 1    Khu: Sảnh', 'Bàn: Sảnh · Bàn bi-a 1'),
    // Khách sạn, salon: ô không ghi loại thì máy chủ trả «Bàn», không phải chủ quán chọn.
    (PosSellProfile.hotel, 'Table', 'Tầng 2', '201', 'Phòng: 201    Khu: Tầng 2', 'Phòng: Tầng 2 · 201'),
    (PosSellProfile.salon, 'Table', 'Khu tóc', '3', 'Ghế: 3    Khu: Khu tóc', 'Ghế: Khu tóc · 3'),
    (PosSellProfile.salon, 'Chair', 'Spa', 'Giường 2', 'Giường 2    Khu: Spa', 'Spa · Giường 2'),
  ]) {
    test('Ngành ${profile.name}: ô «$name» in ra «$invoice»', () {
      PosSellSettingsHelper.lastProfile = profile;
      posKnownResources = [_tile(area, name, kind)];
      expect(_invoice(area, name), contains(invoice));
      expect(_kitchen(area, name), contains(kitchen));
    });
  }

  for (final profile in const [PosSellProfile.restaurant, null]) {
    test('Quán ăn (${profile == null ? 'máy chưa biết ngành' : 'đã biết ngành'}): giấy in y như trước', () {
      PosSellSettingsHelper.lastProfile = profile;
      for (final (area, name, invoice, kitchen) in const [
        ('Tầng 1', '05', 'Bàn: 05    Khu: Tầng 1', 'Bàn: Tầng 1 · 05'),
        ('Tầng 1', 'Bàn 5', 'Bàn 5    Khu: Tầng 1', 'Bàn: Tầng 1 · Bàn 5'),
        ('Tầng 1', 'P.101', 'Bàn: P.101    Khu: Tầng 1', 'Bàn: Tầng 1 · P.101'),
        ('Phòng lạnh', 'Bàn 5', 'Bàn 5    Khu: Phòng lạnh', 'Phòng lạnh · Bàn 5'),
        ('', 'Phòng VIP 1', 'Phòng VIP 1', 'Phòng VIP 1'),
        ('', '', '', 'Bàn'),
      ]) {
        posKnownResources = [_tile(area, name, 'Room')];
        expect(_kitchen(area, name), contains(kitchen));
        expect(_invoice(area, name), name.isEmpty ? isNot(contains(startsWith('Bàn'))) : contains(invoice));
      }
    });
  }

  test('Máy in hộ chưa mở sơ đồ: không đoán ô bi-a là phòng', () {
    PosSellSettingsHelper.lastProfile = hourly;
    expect(formatPosTableOneLine(tableName: '05', areaName: 'Sảnh'), 'Phòng / bàn: 05    Khu: Sảnh');
    expect(formatPosTableOneLine(tableName: 'P.101'), 'Phòng: P.101');
    expect(formatPosTableOneLine(tableName: 'Bida 2'), 'Bàn: Bida 2');
    expect(formatPosTableOneLine(tableName: 'Phòng VIP 1'), 'Phòng VIP 1');
    PosSellSettingsHelper.lastProfile = PosSellProfile.hotel;
    expect(formatPosTableOneLine(tableName: '201'), 'Phòng: 201');
    PosSellSettingsHelper.lastProfile = PosSellProfile.salon;
    expect(formatPosTableOneLine(tableName: '3'), 'Ghế: 3');
  });

  test('Hai khu trùng tên ô: gọi theo đúng khu, thiếu khu thì không đoán', () {
    PosSellSettingsHelper.lastProfile = hourly;
    posKnownResources = [_tile('Bi-a', '01'), _tile('Karaoke', '01', 'Room'), _tile('Karaoke', '02', 'Room')];
    expect(formatPosTableOneLine(areaName: 'Bi-a', tableName: '01'), 'Bàn: 01    Khu: Bi-a');
    expect(formatPosTableOneLine(areaName: 'Karaoke', tableName: '01'), 'Phòng: 01    Khu: Karaoke');
    expect(formatPosTableOneLine(tableName: '01'), 'Phòng / bàn: 01');
    expect(formatPosTableOneLine(tableName: '02'), 'Phòng: 02');
    expect(posPlaceNoun('Bi-a · 01'), 'bàn');
    expect(posPlaceNoun('Karaoke · 01'), 'phòng');
  });

  test('Câu không nói ô nào thì theo cả quán: quán chỉ có bàn bi-a vẫn gọi «bàn»', () {
    PosSellSettingsHelper.lastProfile = hourly;
    void said(String noun) {
      expect(posStoreText('Doanh thu theo bàn'), 'Doanh thu theo $noun');
      expect(posBookingText('Thu cọc đặt bàn'), 'Thu cọc đặt $noun');
      expect(posBookingWord, 'đặt $noun');
    }

    said('phòng');
    posKnownResources = [_tile('Sảnh', '05'), _tile('Sảnh', '06')];
    said('bàn');
    posKnownResources = [_tile('Sảnh', '05'), _tile('Lầu', 'VIP 1', 'Room')];
    said('phòng');
  });

  test('Loa màn bếp: không đọc lặp chữ gọi ô, «P.101» đọc là phòng 101', () {
    void said(PosSellProfile profile, Map<String, String> names) {
      PosSellSettingsHelper.lastProfile = profile;
      for (final MapEntry(:key, :value) in names.entries) {
        expect(posSpokenPlace(key), value, reason: '${profile.name} · $key');
      }
    }

    // Quán ăn đọc như trước, trừ ô tên «Phòng VIP 1» từng đọc thành «bàn Phòng VIP 1».
    said(PosSellProfile.restaurant, {
      '05': 'bàn 05', 'Bàn 05': 'bàn 05', 'Ban 05': 'bàn 05', 'Tầng 1 · Bàn 5': 'bàn 5', 'P.101': 'bàn P.101',
      'Phòng VIP 1': 'Phòng VIP 1',
    });
    said(hourly, {
      'P.101': 'phòng 101', 'P101': 'phòng 101', 'Tầng 1 · P. VIP': 'phòng VIP', 'VIP 1': 'phòng VIP 1', 'P1': 'phòng P1',
      'Phòng VIP 1': 'Phòng VIP 1', 'Bàn bi-a 2': 'bàn bi-a 2', 'Bida 3': 'bàn Bida 3',
    });
    said(PosSellProfile.salon, {'3': 'ghế 3', 'Ghế 3': 'Ghế 3', 'Giường 2': 'Giường 2', 'P.2': 'phòng 2'});
  });

  group('Ghi chú lưu vào đơn bán lúc mất mạng', () {
    String closed(String table) => offlineBodyWithoutDraft({'lines': [], 'serviceResourceName': table})['note'] as String;
    String taken(String table) => PosOfflineService.conflictDraftBody({'lines': []}, table)['note'] as String;

    test('quán ăn giữ câu cũ', () {
      PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
      expect(closed(''), 'Đơn offline của bàn (đơn tạm đã đóng ở máy khác)');
      expect(closed('Tầng 1 · 05'), 'Đơn offline của bàn Tầng 1 · 05 (đơn tạm đã đóng ở máy khác)');
      expect(taken('Tầng 1 · 05'), 'Giỏ mở offline tại Tầng 1 · 05 — bàn đã có hóa đơn ở máy khác');
    });

    test('karaoke, khách sạn, salon ghi phòng / ghế, tên đã có chữ gọi thì không lặp', () {
      PosSellSettingsHelper.lastProfile = hourly;
      expect(closed('Tầng 1 · P.101'), 'Đơn offline của phòng Tầng 1 · P.101 (đơn tạm đã đóng ở máy khác)');
      expect(closed('Phòng VIP 1'), 'Đơn offline của Phòng VIP 1 (đơn tạm đã đóng ở máy khác)');
      expect(taken('Tầng 1 · P.101'), 'Giỏ mở offline tại Tầng 1 · P.101 — phòng đã có hóa đơn ở máy khác');
      PosSellSettingsHelper.lastProfile = PosSellProfile.hotel;
      expect(closed(''), 'Đơn offline của phòng (đơn tạm đã đóng ở máy khác)');
      PosSellSettingsHelper.lastProfile = PosSellProfile.salon;
      expect(closed('3'), 'Đơn offline của ghế 3 (đơn tạm đã đóng ở máy khác)');
    });
  });
}
