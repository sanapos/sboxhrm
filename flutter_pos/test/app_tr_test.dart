import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sbox_pos/l10n/app_locale.dart';
import 'package:sbox_pos/l10n/app_tr.dart';
import 'package:sbox_pos/l10n/en_ui_map.g.dart';
import 'package:sbox_pos/l10n/en_ui_more.g.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/screens/pos/pos_quote_care_board_screen.dart';
import 'package:sbox_pos/utils/permission_role_options.dart';
import 'package:sbox_pos/widgets/sbox/sbox_report.dart';

/// Bản tiếng Anh của app Android 6. Bộ ghép câu chép từ app chính (`tr_pack.dart`), app chính thử kỹ hơn.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => AppLocale.setLanguageCode('en'));
  tearDown(() => AppLocale.setLanguageCode('vi'));

  test('Tiếng Việt: chữ nào cũng giữ nguyên', () {
    AppLocale.setLanguageCode('vi');
    for (final s in const ['Nhân viên', 'In lại tất cả (7)', 'Nam giới']) {
      expect(tr(s), s);
    }
    expect((trWeekday(1), trWeekday(1, long: true), trWeekday(7)), ('T2', 'Thứ 2', 'CN'));
    expect((trAs('Sau', 'Trang sau'), trGender('Nam'), trName('Khách lẻ')), ('Sau', 'Nam', 'Khách lẻ'));
  });

  test('Câu có số và có tên: dịch trọn câu, giữ dữ liệu', () {
    for (final (vi, en) in const [
      ('In lại tất cả (7)', 'Reprint all (7)'),
      ('Chưa gửi được 7 mã — mất mạng. Tự thử lại…', '7 codes not sent yet — no network. Retrying automatically…'),
      ('7 phần · thu 8 · vốn 9 · lãi 10 · 11 doanh thu topping',
          '7 portions · revenue 8 · cost 9 · profit 10 · 11 of topping revenue'),
      ('Chỉ áp dụng cho Nguyễn Văn An', 'Applies only to Nguyễn Văn An'),
      ('Trà đào cam sả · HSD 31/12/2026 · còn 9 ngày', 'Trà đào cam sả · exp. 31/12/2026 · 9 days left'),
      ('Trang 7 / 8', 'Page 7 / 8'),
      ('Trả VIP 1 về trống?', 'Return VIP 1 to empty?'),
      ('Khách: Đạt', 'Customer: Đạt'),
      ('Đã trả lại Trà đào cam sả', 'Returned Trà đào cam sả'),
      ('Mở bởi chị Hoa', 'Opened by chị Hoa'),
      // Nhiều phần trong một câu: số trong ngoặc, « · », từng dòng.
      ('Bếp nóng (Nội bộ)', 'Bếp nóng (Internal)'),
      ('Phiếu 6 · Chưa gán nhà cung cấp', 'Voucher 6 · No supplier assigned'),
      ('PIN 5 · 5 vân tay · chưa khuôn mặt · thẻ 7', 'PIN 5 · 5 fingerprints · no face · card 7'),
      ('Bếp nóng\n3 món · 5 ngày', 'Bếp nóng\n3 items · 5 days'),
      ('3 món · Lý do: Khách đổi ý', '3 items · Reason: Khách đổi ý'),
      // Nhãn đứng trước số hay ngày.
      ('Đi trễ 7', 'Late 7'),
      ('Thứ Hai, 12/05/2026', 'Monday, 12/05/2026'),
      ('Ngày 1/12, 2/12', 'Date 1/12, 2/12'),
      // Nhãn cố định ghép vào câu.
      ('+12,5% so với hôm qua', '+12,5% vs yesterday'),
      ('Tổng tiền (5 dịch vụ)', 'Total (5 services)'),
      ('Tổng (3 mục)', 'Total (3 items)'),
    ]) {
      expect(tr(vi), en);
    }
  });

  test('Tên riêng, số tiền giữ nguyên', () {
    for (final s in const ['Ca cao nóng', 'Thu Hà', 'Kho Quận 7', 'Giao Hàng Nhanh', 'T2', 'CN', '35.000 đ', '500 đ']) {
      expect(tr(s), s);
    }
    for (final s in const ['Nam', 'Thu', 'Trang']) {
      expect(trName(s), s);
    }
    expect((trName('Khách lẻ'), trGender('Nam'), trGender('Nữ')), ('Walk-in customer', 'Male', 'Female'));
  });

  test('Tên chức danh: «Quản lý» là người, nút «Quản lý» là việc; không hai chức danh nào trùng tên', () {
    expect((trRole('Quản lý'), trName('Quản lý'), tr('Quản lý'), trRole('Giám đốc')), ('Manager', 'Manager', 'Manage', 'Director'));
    final names = [for (final r in PermissionRoleOptions.fallback) trRole(r.displayName)];
    expect(names.toSet(), hasLength(names.length), reason: '$names');
    expect(trRole('Quản lý ca tối'), 'Quản lý ca tối'); // chức danh quán tự đặt
    AppLocale.setLanguageCode('vi');
    expect((trRole('Quản lý'), trName('Quản lý')), ('Quản lý', 'Quản lý'));
  });

  test('Hai lựa chọn cạnh nhau không dịch trùng tên', () {
    for (final (a, b) in [('Nghỉ trưa ra', 'Nghỉ trưa vào'), ('Nghỉ giải lao ra', 'Nghỉ giải lao vào'), ('Phiếu thu tiền.', 'Phiếu chi tiền.')]) {
      expect(tr(a), isNot(tr(b)));
    }
    expect([for (final b in ['hot', 'warm', 'cold', 'none']) careBandLabel(b)], ['Hot', 'Warm', 'Cold', 'Not scored']);
  });

  test('«Tạm tính» ở dòng tiền là tiền hàng, ở nút là phiếu in cho khách xem trước', () {
    expect((tr('Tạm tính'), trAs('Tạm tính', 'Phiếu tạm tính'), tr('Huỷ tạm tính')), ('Subtotal', 'Pre-bill', 'Cancel pre-bill'));
    expect(PosSellProfile.restaurant.featureHints.last, 'Pre-bill');
  });

  test('Nút «Bỏ» không trùng tên với «Hủy» của cùng hộp thoại', () {
    expect((tr('Hủy'), tr('Bỏ'), trAs('Bỏ', 'Bỏ thay đổi'), trAs('Bỏ', 'Bỏ thẻ này')), ('Cancel', 'Remove', 'Discard changes', 'Discard'));
  });

  test('Tên món trong câu ghép không bị dịch dở', () {
    // Tên do cửa hàng đặt, có chữ trùng với nút và nhãn của app.
    for (final name in const ['Sửa xe', 'Rửa xe máy', 'Vé tháng', 'Gói 10 buổi', 'Phí dịch vụ', 'Trà sữa đá']) {
      expect(trLabel(name), name);
      for (final s in [name, 'SP001 · $name', '$name (3)', '$name: 5', '$name × 2', '3 $name']) {
        expect(tr(s), s);
      }
      expect(tr('Đã trả lại $name'), 'Returned $name');
      expect(SboxKpi(label: 'Bán chạy nhất', value: name, valueIsName: true).shownValue, name);
    }
    expect(trLabel('Khác'), 'Other');
  });

  test('Chữ ngắn dịch theo nghĩa, thứ dịch theo số', () {
    expect(trAs('Sau', 'Trang sau'), 'Next page');
    expect((trWeekday(1), trWeekday(7, long: true)), ('Mon', 'Sunday'));
  });

  test('Ngày có thứ, khoảng thời gian và số tiền rút gọn', () async {
    await initializeDateFormatting();
    expect(trDate('EEEE, dd/MM', DateTime(2026, 5, 12)), 'Tuesday, 12/05');
    expect((trDuration('45p'), trDuration('1h55'), trDuration('3 ngày 4h')), ('45m', '1h55m', '3d 4h'));
    expect(tr('Doanh thu: 2,5 tr'), 'Revenue: 2,5M');
  });

  test('Bảng dịch: đủ chỗ trống, không hiện «\\n», không còn chữ tắt «NV»', () {
    final hole = RegExp(r'\{\d+\}');
    final staff = RegExp(r'(?<![\p{L}\d])NV(?![\p{L}\d])', unicode: true);
    String holes(String s) => ([for (final m in hole.allMatches(s)) m[0]!]..sort()).join();
    expect([
      for (final table in const [kEnUiMap, kEnUiMore, kEnUiTemplates])
        for (final MapEntry(key: vi, value: en) in table.entries)
          if (en != vi &&
              (holes(vi) != holes(en) || staff.hasMatch(en) || en.contains(r'\n') && !vi.contains(r'\n')))
            '$vi → $en',
    ], isEmpty);
  });
}
