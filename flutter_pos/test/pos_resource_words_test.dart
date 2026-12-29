import 'package:flutter_test/flutter_test.dart';
import 'package:sbox_pos/l10n/app_locale.dart';
import 'package:sbox_pos/l10n/app_tr.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/utils/pos_resource_words.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';

/// Gọi ô trên sơ đồ là bàn / phòng / ghế, và đổi chữ «bàn» trong câu viết cho quán ăn sang chữ của ngành khác.

PosServiceResourceDto _tile(String name, [String kind = 'Table']) =>
    PosServiceResourceDto.fromJson({'id': name, 'name': name, 'code': name, 'areaId': 'a1', 'resourceKind': kind});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() async {
    AppLocale.setLanguageCode('vi');
    PosSellSettingsHelper.lastProfile = null;
  });

  test('Một ô: theo tên chủ quán đặt, rồi loại ô, sau cùng theo ngành', () {
    String noun(PosSellProfile p, String name, [PosResourceKind? kind]) => posResourceNoun(p, name: name, kind: kind);
    const hourly = PosSellProfile.roomHourly;
    expect(noun(hourly, 'Phòng VIP 1', PosResourceKind.table), 'phòng');
    expect(noun(hourly, 'Bàn bi-a 1', PosResourceKind.room), 'bàn');
    expect(noun(hourly, 'BÀN 3'), 'bàn');
    for (final n in ['Bida 2', 'Bi a 2', 'Billiards 2', 'Lỗ - bi-a 4']) {
      expect(noun(hourly, n, PosResourceKind.room), 'bàn', reason: n);
    }
    for (final (n, kind, want) in [
      ('Số 5', PosResourceKind.room, 'phòng'), ('Số 5', PosResourceKind.table, 'bàn'), ('Số 5', null, 'phòng'),
      ('P.101', PosResourceKind.table, 'phòng'), ('P101', PosResourceKind.table, 'phòng'), ('P. VIP', PosResourceKind.table, 'phòng'),
      ('P1', PosResourceKind.table, 'bàn'), ('Pool 101', PosResourceKind.table, 'bàn'),
    ]) {
      expect(noun(hourly, n, kind), want, reason: '$n · $kind');
    }
    expect(noun(hourly, 'Bành Trướng'), 'phòng', reason: '«bàn» phải là cả chữ');
    expect(noun(PosSellProfile.hotel, '101', PosResourceKind.table), 'phòng', reason: 'máy chủ mặc định loại Bàn');
    expect(noun(PosSellProfile.salon, 'Chị Hoa', PosResourceKind.table), 'ghế');
    expect(noun(PosSellProfile.salon, 'Phòng gội'), 'phòng');
    expect(noun(PosSellProfile.salon, 'P.VIP 2', PosResourceKind.chair), 'phòng', reason: 'spa thêm phòng, loại để nguyên Ghế');
    expect(noun(PosSellProfile.salon, 'Phương', PosResourceKind.chair), 'ghế');
    expect(noun(PosSellProfile.restaurant, 'Phòng VIP', PosResourceKind.room), 'bàn', reason: 'nhà hàng giữ như cũ');
    expect(noun(PosSellProfile.retail, 'Phòng 1'), 'bàn');
  });

  test('Cả quán: các ô cùng một chữ thì theo chữ đó, lẫn lộn thì theo ngành', () {
    const hourly = PosSellProfile.roomHourly;
    expect(posStoreResourceNoun(hourly, [_tile('Bàn 1'), _tile('Bàn 2')]), 'bàn');
    expect(posStoreResourceNoun(hourly, [_tile('Bàn 1'), _tile('Phòng 2')]), 'phòng');
    expect(posStoreResourceNoun(hourly, const []), 'phòng');
    expect(posStoreResourceNoun(PosSellProfile.salon, [_tile('Ghế 1'), _tile('Ghế 2')]), 'ghế');
    expect(posStoreResourceNoun(PosSellProfile.restaurant, [_tile('Phòng VIP', 'Room')]), 'bàn');
  });

  test('Đặt chỗ: salon và gym nói «đặt lịch», còn lại theo ô', () {
    expect(posBookingNoun(PosSellProfile.salon, noun: 'ghế'), 'lịch');
    expect(posBookingNoun(PosSellProfile.gym), 'lịch');
    expect(posBookingNoun(PosSellProfile.roomHourly, noun: 'bàn'), 'bàn');
    expect(posBookingNoun(PosSellProfile.hotel), 'phòng');
    expect(posBookingNoun(PosSellProfile.restaurant), 'bàn');
  });

  test('Ô có khách mà chưa gọi món', () {
    expect(posWaitingLabel('bàn'), 'Bàn chờ');
    expect(posWaitingLabel('phòng'), 'Có khách');
  });

  test('Câu tiếng Việt: chỉ đổi chữ chỉ chỗ ngồi', () {
    for (final (vi, room, chair) in [
      ('Bàn đang mở trên máy khác', 'Phòng đang mở trên máy khác', 'Ghế đang mở trên máy khác'),
      ('Máy đang giữ bàn cần «Thoát bàn» hoặc về sơ đồ bàn trước.', 'Máy đang giữ phòng cần «Thoát phòng» hoặc về sơ đồ phòng trước.',
          'Máy đang giữ ghế cần «Thoát ghế» hoặc về sơ đồ ghế trước.'),
      ('Món trên bàn vừa được sửa', 'Món trong phòng vừa được sửa', 'Món của ghế vừa được sửa'),
      ('Khung giờ trùng đặt trước khác trên bàn/ghế này', 'Khung giờ trùng đặt trước khác trong phòng này',
          'Khung giờ trùng đặt trước khác của ghế này'),
      ('Mã bàn/phòng đã tồn tại', 'Mã phòng đã tồn tại', 'Mã ghế đã tồn tại'),
      ('Thêm bàn / ghế / phòng', 'Thêm phòng', 'Thêm ghế'),
      ('CỌC ĐẶT BÀN', 'CỌC ĐẶT PHÒNG', 'CỌC ĐẶT LỊCH'),
      ('Đặt bàn không còn hiệu lực', 'Đặt phòng không còn hiệu lực', 'Đặt lịch không còn hiệu lực'),
    ]) {
      expect(posResourceText(vi, 'phòng'), room);
      expect(posResourceText(vi, 'ghế'), chair);
      expect(posResourceText(vi, 'bàn'), vi, reason: 'quán ăn giữ nguyên câu');
    }
    // Tên bàn, tên hàng, tên máy không phải chữ chỉ chỗ ngồi.
    for (final s in ['Bàn 5 còn món', 'Còn: Bàn chải đánh răng ×1', 'Khăn trải bàn ×2', 'Đèn bàn, bóng bàn, bàn phím', 'Bàn giao ca']) {
      expect(posResourceText(s, 'phòng'), s);
    }
    expect(posResourceText('Bàn đang mở trên Máy bàn 2 — chờ', 'phòng', keep: ['Máy bàn 2', null, ' ']),
        'Phòng đang mở trên Máy bàn 2 — chờ');
    // Tên mục trong Thiết lập SBOX cũng giữ: ghi «Sơ đồ phòng» thì chủ quán vào tìm không thấy mục nào như vậy.
    expect(posResourceText('Chưa có bàn/phòng.\nVào Thiết lập SBOX › Sơ đồ bàn / ghế / phòng để thêm.', 'phòng'),
        'Chưa có phòng.\nVào Thiết lập SBOX › Sơ đồ bàn / ghế / phòng để thêm.');
  });

  test('Màn không tự biết ngành: theo lần tải gần nhất, chưa tải thì như quán ăn', () {
    expect(posStoreText('Trả bàn'), 'Trả bàn');
    PosSellSettingsHelper.lastProfile = PosSellProfile.roomHourly;
    expect(posStoreText('Trả bàn'), 'Trả phòng');
    expect(posStoreText('Trả bàn', place: 'Tầng 1 · Bàn bi-a 2'), 'Trả bàn');
    expect(posBookingText('Thu cọc đặt bàn'), 'Thu cọc đặt phòng');
    expect(posBookingWord, 'đặt phòng');
    PosSellSettingsHelper.lastProfile = PosSellProfile.salon;
    expect(posBookingText('Thu cọc đặt bàn'), 'Thu cọc đặt lịch');
    expect(posBookingWord, 'đặt lịch');
  });

  test('Tiếng Anh: bản dịch của câu gốc cũng đổi chữ', () {
    AppLocale.setLanguageCode('en');
    expect(posWaitingLabel('phòng'), 'In use');
    for (final vi in [
      'Bàn đang mở trên máy khác', 'Không tìm thấy bàn', 'Về sơ đồ bàn', 'Tất cả bàn', 'Trả hết bàn về trống?',
      'Chưa có bàn/phòng', 'Tạo bàn nhanh', 'Sức chứa mỗi bàn', 'Quản lý bàn / phòng', 'Đổi bàn / sơ đồ',
      'Chọn bàn trước khi báo chế biến', 'Không giữ được bàn',
    ]) {
      final table = posResourceText(vi, 'bàn');
      expect(table, isNot(vi), reason: 'chưa dịch «$vi»');
      for (final noun in ['phòng', 'ghế']) {
        final out = posResourceText(vi, noun);
        expect(RegExp(r'\b(tables?|desks?)\b', caseSensitive: false).hasMatch(out), isFalse, reason: '$noun · «$vi» → «$out»');
      }
    }
  });

  test('Tiếng Anh: nút nhận khách đặt và lời nhắc máy khác đang giữ ô dịch trọn câu, đúng nghĩa', () {
    AppLocale.setLanguageCode('en');
    for (final (noun, open, fail, done) in const [
      ('bàn', 'Seat guests', 'Could not seat guests', 'Seated'),
      ('phòng', 'Check-in', 'Could not check in', 'Checked in'),
      ('ghế', 'Seat guest', 'Could not seat guest', 'Seated'),
    ]) {
      expect((tr('Nhận $noun'), tr('Không nhận được $noun'), tr('Đã nhận $noun')), (open, fail, done));
      for (final vi in const [
        'Đã về sơ đồ — máy khác vẫn báo đang sửa thì đợi khoảng 1 phút rồi chạm lại vào bàn',
        'Chạm lại vào bàn trên sơ đồ để sửa',
        'Thử lại sau vài giây, hoặc về sơ đồ rồi chạm lại vào bàn',
        'Bàn đang mở trên Lan · C20 — nhờ máy đó thoát về sơ đồ rồi thử lại',
        'Bàn đang mở trên Lan · C20 — máy đó bấm «Thoát bàn» (hoặc về sơ đồ) rồi thử lại',
      ]) {
        final out = posResourceText(vi, noun, keep: const ['Lan · C20']);
        expect(out, isNot(matches(RegExp('[ăâđêôơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ]'))), reason: '$noun · $vi');
        if (vi.contains('«Thoát bàn»')) expect(out, contains(posResourceText('Thoát bàn', noun)));
      }
    }
  });
}
