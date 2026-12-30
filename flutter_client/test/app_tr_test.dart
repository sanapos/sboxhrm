import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:zkteco_flutter_client/l10n/app_locale.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/l10n/en_ui_map.g.dart';
import 'package:zkteco_flutter_client/l10n/tr_pack.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_quote_care_board_screen.dart';
import 'package:zkteco_flutter_client/utils/landing_usage_guide.dart';
import 'package:zkteco_flutter_client/utils/permission_role_options.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_report.dart';

/// Chữ tiếng Việt có dấu, trừ ký hiệu tiền «đ».
final _vietnamese = RegExp(
    r'[ăâêôơưáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ]|đ(?=\p{L})|(?<=\p{L})đ',
    caseSensitive: false,
    unicode: true);

const _others = ['en', 'ko', 'ja', 'zh'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => trUseLanguage('en'));

  test('Vietnamese is untouched while Vietnamese is the active language',
      () async {
    await trUseLanguage('vi');
    expect(tr('Nhân viên'), 'Nhân viên');
  });

  test('unknown language codes fall back to Vietnamese', () async {
    await trUseLanguage('xx');
    expect(AppLocale.languageCode, 'vi');
    expect(tr('Nhân viên'), 'Nhân viên');
  });

  test('Nhắc cập nhật lương cơ sở có bản dịch, giữ nguyên số tiền', () async {
    const msg = 'Lương cơ sở hoặc mức trần đang thấp hơn mức áp dụng từ 01/07/2026 (2.530.000 ₫, trần 50.600.000 ₫). '
        'Kiểm tra lại văn bản hiện hành trước khi cập nhật.';
    for (final lang in const ['en', 'ko', 'ja', 'zh']) {
      await trUseLanguage(lang);
      final out = tr(msg);
      expect(out, isNot(msg), reason: lang);
      expect(out, allOf(contains('2.530.000'), contains('50.600.000')), reason: lang);
      expect(tr('Dùng mức mới'), isNot('Dùng mức mới'), reason: lang);
    }
  });

  test('trAs: tiếng Việt giữ chữ ngắn, ngôn ngữ khác dịch theo nghĩa đầy đủ', () async {
    await trUseLanguage('vi');
    expect(trAs('Trễ', 'Món làm trễ'), 'Trễ');
    // «Trễ» của bếp là món làm chậm; «Đi trễ» bên chấm công giữ nghĩa đi làm muộn.
    for (final (lang, dish, staff) in const [('en', 'Late', 'Late'), ('ko', '지연', '지각'), ('ja', '遅延', '遅刻'), ('zh', '超时', '迟到')]) {
      await trUseLanguage(lang);
      expect(trAs('Trễ', 'Món làm trễ'), dish, reason: lang);
      expect(tr('Đi trễ'), staff, reason: lang);
    }
  });

  test('Tên chức danh: «Quản lý» là người, nút «Quản lý» là việc; không hai chức danh nào trùng tên', () async {
    await trUseLanguage('vi');
    expect((trRole('Quản lý'), trRole('Giám đốc'), trName('Quản lý')), ('Quản lý', 'Giám đốc', 'Quản lý'));
    for (final (lang, person, button) in const [
      ('en', 'Manager', 'Manage'), ('ko', '매니저', '관리'), ('ja', 'マネージャー', '管理'), ('zh', '经理', '管理'), //
    ]) {
      await trUseLanguage(lang);
      expect((trRole('Quản lý'), trName('Quản lý'), tr('Quản lý')), (person, person, button), reason: lang);
      // Tên đã dịch đi tiếp qua [tr] (nhãn trạng thái, câu ghép) vẫn giữ nguyên.
      expect(tr(person), person, reason: lang);
      expect(tr('Phân quyền cho: $person'), allOf(contains(person), isNot(contains('Phân quyền'))), reason: lang);
      final names = [for (final r in PermissionRoleOptions.fallback) trRole(r.displayName)];
      expect(names.toSet(), hasLength(names.length), reason: '$lang: $names');
      expect(names.where(_vietnamese.hasMatch), isEmpty, reason: lang);
      // Chức danh quán tự đặt thì giữ nguyên.
      expect(trRole('Quản lý ca tối'), 'Quản lý ca tối', reason: lang);
    }
  });

  test('Tiếng Anh: các mức quyền và nút của trang Phân quyền đúng nghĩa', () {
    expect([for (final s in const ['Tắt', 'Chỉ xem', 'Vận hành', 'Toàn quyền']) tr(s)],
        ['Off', 'View only', 'Operations', 'Full access']);
    expect([for (final s in const ['Tắt hết', 'Chỉ xem', 'Vận hành', 'Toàn quyền']) tr('Nhóm: $s')],
        ['Group: All off', 'Group: View only', 'Group: Operations', 'Group: Full access']);
    expect((tr('Chọn tất cả'), tr('Bỏ tất cả'), tr('Chọn để phân quyền')),
        ('Select all', 'Deselect all', 'Select to set permissions'));
  });

  test('«Tạm tính» ở dòng tiền là tiền hàng, ở nút là phiếu in cho khách xem trước', () async {
    const profiles = [PosSellProfile.salon, PosSellProfile.roomHourly, PosSellProfile.restaurant];
    for (final lang in _others) {
      await trUseLanguage(lang);
      final slip = trAs('Tạm tính', 'Phiếu tạm tính');
      expect(slip, isNot(tr('Tạm tính')), reason: lang);
      expect([for (final p in profiles) p.featureHints.last], [slip, slip, slip], reason: lang);
    }
    await trUseLanguage('en');
    expect((tr('Tạm tính'), trAs('Tạm tính', 'Phiếu tạm tính'), tr('Huỷ tạm tính')), ('Subtotal', 'Pre-bill', 'Cancel pre-bill'));
    await trUseLanguage('vi');
    expect([for (final p in profiles) p.featureHints.last], ['Tạm tính', 'Tạm tính', 'Tạm tính']);
  });

  test('Hai lựa chọn cạnh nhau không dịch trùng tên', () async {
    const pairs = [
      ('Nghỉ ra', 'Nghỉ vào'),
      ('Gấp', 'Rất gấp'),
      ('Chưa đến', 'Không đến'),
      ('Khiển trách', 'Cảnh cáo'),
      ('Bán chậm', 'Không bán được'),
      ('Phiếu thu tiền.', 'Phiếu chi tiền.'),
    ];
    for (final lang in _others) {
      await trUseLanguage(lang);
      for (final (a, b) in pairs) {
        expect(tr(a), isNot(tr(b)), reason: '$lang: $a / $b');
      }
      // Mức quan tâm của khách ở bảng chăm báo giá, không phải đồ ướp lạnh hay chưa chấm công.
      final bands = [for (final b in ['hot', 'warm', 'cold', 'none']) careBandLabel(b)];
      expect(bands.toSet().length, 4, reason: '$lang: $bands');
      expect(bands, isNot(contains(tr('Lạnh'))), reason: lang);
      expect(bands, isNot(contains(tr('Chưa chấm'))), reason: lang);
    }
  });

  test('Nút «Bỏ» không trùng tên với «Hủy» của cùng hộp thoại', () async {
    // Trước đây tiếng Anh gọi cả hai là «Cancel»: hộp «Bỏ thay đổi?», «Bỏ khỏi máy in?» có hai nút giống hệt nhau.
    for (final lang in _others) {
      await trUseLanguage(lang);
      final keep = {tr('Hủy'), tr('Không'), tr('Đóng')};
      for (final drop in [tr('Bỏ'), trAs('Bỏ', 'Bỏ thay đổi'), trAs('Bỏ', 'Bỏ thẻ này'), trAs('Bỏ', 'Không có')]) {
        expect(keep, isNot(contains(drop)), reason: lang);
        expect(drop, isNot(contains('Bỏ')), reason: lang);
      }
    }
  });

  test('Trang Hướng dẫn gọi nút đúng như nút thật ở mọi ngôn ngữ', () async {
    final steps = [
      for (final s in LandingUsageGuide.posSteps)
        if (s.id == 'pos_stock_docs' || s.id == 'pos_kds') ...s.bullets,
    ];
    for (final lang in const ['en', 'ko', 'ja', 'zh']) {
      await trUseLanguage(lang);
      for (final (button, shown) in [
        for (final b in const ['Hoàn thành trả hàng', 'Hoàn thành trả', 'Hoàn thành xuất hủy', 'Hoàn thành hủy']) (b, tr(b)),
        ('Trễ', trAs('Trễ', 'Món làm trễ')),
      ]) {
        final guide = tr(steps.firstWhere((b) => b.contains('«$button»')));
        expect(guide, matches(RegExp('[«“「]${RegExp.escape(shown)}[»”」]')), reason: '$lang «$button»');
      }
    }
  });

  group('Câu ghép lúc chạy', () {
    // Câu thật trong app, dữ liệu của cửa hàng nằm trong đó, bản tiếng Anh.
    const sentences = [
      // Câu lồng trong câu khác.
      ('Có mạng lại — đang gửi 2 đơn offline, 3 giỏ hàng chưa lưu lên máy chủ…', '',
          'Back online — sending 2 offline orders and 3 unsaved carts to the server…'),
      ('Đang theo gói: 7 loại', '', 'On plan: 7 types'),
      ('HĐĐT NHÁP 12', '', 'DRAFT E-INVOICE 12'),
      // Đuôi câu chỉ có khi cần.
      ('Thực lĩnh 7 · đã trả 8 · còn 9', '', 'Net pay 7 · paid 8 · 9 left'),
      ('Vào 08:00 · Ra 17:00 · trễ 5 phút', '', 'In 08:00 · Out 17:00 · late 5 min'),
      ('Trà đào cam sả · HSD 31/12/2026 · còn 9 ngày', 'Trà đào cam sả',
          'Trà đào cam sả · exp. 31/12/2026 · 9 days left'),
      // Nhiều phần trong một câu: số trong ngoặc, « · », từng dòng.
      ('Đang tập (7)', '', 'Training (7)'),
      ('Bếp nóng (Nội bộ)', 'Bếp nóng', 'Bếp nóng (Internal)'),
      ('Còn 6/8 · đã dùng 10 · HSD 05/12', '', '6/8 left · 10 used · exp. 05/12'),
      ('Phiếu 6 · Chưa gán nhà cung cấp', '', 'Voucher 6 · No supplier assigned'),
      ('Bếp nóng\n3 người · 5 ngày', 'Bếp nóng', 'Bếp nóng\n3 people · 5 days'),
      ('Lý do: Về quê · Ca: Ca chiều · Phép năm còn 6 ngày', 'Về quê',
          'Reason: Về quê · Shift: Afternoon shift · Annual leave: 6 days left'),
      // Nhãn đứng trước số hay ngày.
      ('Đi trễ 7', '', 'Late 7'),
      ('Thứ Hai, 12/05/2026', '12/05/2026', 'Monday, 12/05/2026'),
      ('Thứ 2, 12/5/2026', '12/5/2026', 'Monday, 12/5/2026'),
      ('Ngày 1/12, 2/12', '1/12, 2/12', 'Day 1/12, 2/12'),
      // Nhãn cố định ghép vào câu (tool/i18n/ghep_vi.txt).
      ('+12,5% so với hôm qua', '', '+12,5% vs yesterday'),
      ('Tổng tiền (5 dịch vụ)', '', 'Total (5 services)'),
      ('Thực đơn thứ tư', '', 'Wednesday menu'),
      ('Tạo lệnh sản xuất', '', 'Create production order'),
      ('Tên dự án *', '', 'Project name *'),
      // Nhãn không dấu.
      ('Ca 2', '', 'Shift 2'),
      ('Trang 2 / 5', '', 'Page 2 / 5'),
      ('Tổng thu · 7', '', 'Total income · 7'),
      ('3 kg × 25.000 · CK 5.000', '', '3 kg × 25.000 · discount 5.000'),
      ('Khách còn nợ 78đ', '', 'Customer owes 78 đ'),
      // Tên khách, tên hàng, tên bàn trùng với chữ có trong bảng dịch.
      ('Khách: Đạt', 'Đạt', 'Customer: Đạt'),
      ('NV: Mạnh', 'Mạnh', 'Employee: Mạnh'),
      ('Tạo bởi: Trang', 'Trang', 'Created by: Trang'),
      ('Kết quả: Đạt', '', 'Result: Achieved'),
      ('Đã lưu Trà đào cam sả', 'Trà đào cam sả', 'Saved Trà đào cam sả'),
      ('In QR · Kho Quận 7', 'Kho Quận 7', 'Print QR · Kho Quận 7'),
      ('PT & thể trạng · Nguyễn Văn An', 'Nguyễn Văn An', 'PT & fitness · Nguyễn Văn An'),
      ('Nguyễn Văn An muốn đổi ca', 'Nguyễn Văn An', 'Nguyễn Văn An wants to swap shifts'),
      ('Nguyễn Văn An nợ 5 đ', 'Nguyễn Văn An', 'Nguyễn Văn An owes 5 đ'),
      ('Mở bởi chị Hoa', 'chị Hoa', 'Opened by chị Hoa'),
      ('Tầng 1 · T2', 'T2', '1st floor · T2'),
    ];

    for (final lang in _others) {
      test('$lang: dịch trọn câu, giữ số và dữ liệu', () async {
        await trUseLanguage(lang);
        for (final (vi, data, en) in sentences) {
          final out = tr(vi);
          if (lang == 'en') expect(out, en);
          expect(out, isNot(vi));
          expect(out, contains(data), reason: vi);
          expect(out.replaceFirst(data, ''), isNot(contains(_vietnamese)), reason: vi);
          for (final n in RegExp(r'\d+').allMatches(vi)) {
            expect(out, contains(n[0]!), reason: vi);
          }
        }
      });

      test('$lang: tên riêng, số tiền giữ nguyên', () async {
        await trUseLanguage(lang);
        for (final s in const [
          'Ca cao nóng', 'Thu Hà', 'Mai Lan', 'Kho Quận 7', 'Giao Hàng Nhanh', 'T2', 'CN', '35.000 đ', '500 đ',
        ]) {
          expect(tr(s), s);
        }
      });

      test('$lang: tên món trong câu ghép không bị dịch dở', () async {
        await trUseLanguage(lang);
        // Tên do cửa hàng đặt, có chữ trùng với nút và nhãn của app.
        for (final name in const [
          'Sửa xe', 'Rửa xe máy', 'Thay nhớt xe máy', 'Vé tháng', 'Gói 10 buổi', 'Phí dịch vụ', 'Khăn lạnh',
          'Trà sữa đá', 'Bún bò Huế',
        ]) {
          expect(trLabel(name), name);
          for (final s in [
            name, 'SP001 · $name', '$name · SP001', '$name (3)', '$name: 5', '$name × 2', '3 $name', '$name - SP001',
            '$name → Bếp 1',
          ]) {
            expect(tr(s), s);
          }
          for (final s in ['$name · 3 ngày', 'Hết hàng: $name', 'Đã xóa $name', 'Xóa $name?']) {
            expect(tr(s), allOf(contains(name), isNot(s)));
          }
          expect(SboxKpi(label: 'Bán chạy nhất', value: name, valueIsName: true).shownValue, name);
        }
        expect(trLabel('Khác'), tr('Khác'));
        expect(trLabel('Khác'), isNot('Khác'));
      });
    }

    test('Mảnh ghép dài bằng nhau: thêm câu vào bảng không làm đổi bản dịch', () {
      const words = {'mã hàng hóa': 'item code', 'hàng hóa lẻ': 'loose item', 'mã': 'code', 'lẻ': 'loose'};
      const templates = [('Số {0} · {1}', 'No. {0} · {1}'), ('Số {0} - {1}', '#{0} - {1}')];
      TrPack pack(Iterable<String> keys, Iterable<(String, String)> from) => TrPack(
          {for (final k in keys) k: words[k]!}, [for (final (vi, en) in from) TrTemplate(vi, en)]);
      final a = pack(words.keys, templates), b = pack(words.keys.toList().reversed, templates.reversed);
      for (final s in const ['5 mã hàng hóa lẻ', 'Số 1 · 2 - 3']) {
        expect(a.translate(s), isNotNull);
        expect(b.translate(s), a.translate(s));
      }
    });
  });

  test('Thứ và tháng dịch theo số, không theo chữ «T2»', () async {
    for (final (lang, mon, monday, sun, sunday, may) in const [
      ('vi', 'T2', 'Thứ 2', 'CN', 'CN', 'T5'),
      ('en', 'Mon', 'Monday', 'Sun', 'Sunday', 'May'),
      ('ko', '월', '월요일', '일', '일요일', '5월'),
      ('ja', '月', '月曜日', '日', '日曜日', '5月'),
      ('zh', '周一', '星期一', '周日', '星期日', '5月'),
    ]) {
      await trUseLanguage(lang);
      expect((trWeekday(1), trWeekday(1, long: true)), (mon, monday));
      expect((trWeekday(7), trWeekday(7, long: true)), (sun, sunday));
      expect(trMonth(5), may);
    }
  });

  test('Ngày có thứ, khoảng thời gian và số tiền rút gọn đọc được ở mọi thứ tiếng', () async {
    await initializeDateFormatting();
    final day = DateTime(2026, 5, 12);
    for (final (lang, date, minutes, hours, days, money) in const [
      ('vi', 'Thứ Ba, 12/05', '45p', '1h55', '3 ngày 4h', '2,5 tr'),
      ('en', 'Tuesday, 12/05', '45m', '1h55m', '3d 4h', '2,5M'),
      ('ko', '화요일, 12/05', '45분', '1시간55분', '3일 4시간', '2,5백만'),
      ('ja', '火曜日, 12/05', '45分', '1時間55分', '3日 4時間', '2,5百万'),
      ('zh', '星期二, 12/05', '45分', '1小时55分', '3天 4小时', '2,5百万'),
    ]) {
      await trUseLanguage(lang);
      expect(trDate('EEEE, dd/MM', day), date);
      expect((trDuration('45p'), trDuration('1h55'), trDuration('3 ngày 4h')), (minutes, hours, days));
      expect(tr('2,5 tr'), money);
      expect(tr('Doanh thu: 2,5 tr'), endsWith(money));
    }
  });

  test('Giới tính «Nam» được dịch, người tên Nam, Thu, Trang thì không', () async {
    for (final (lang, male) in const [('vi', 'Nam'), ('en', 'Male'), ('ko', '남성'), ('ja', '男性'), ('zh', '男')]) {
      await trUseLanguage(lang);
      expect(trGender('Nam'), male);
      for (final name in const ['Nam', 'Thu', 'Trang', 'Nguyễn Văn Bảo Khánh']) {
        expect(trName(name), name);
      }
      expect(trName('Khách lẻ'), lang == 'vi' ? 'Khách lẻ' : isNot(contains(_vietnamese)));
    }
  });

  group('Gói dịch', () {
    final hole = RegExp(r'\{\d+\}');
    String holes(String s) => ([for (final m in hole.allMatches(s)) m[0]!]..sort()).join();
    final source = jsonDecode(File('tool/i18n/source.json').readAsStringSync()) as Map;

    for (final lang in _others) {
      test('$lang: đủ mọi câu của app, đủ chỗ trống, không hiện «\\n»', () {
        final json = jsonDecode(File('assets/l10n/$lang.json').readAsStringSync()) as Map;
        final pack = <String, String>{
          if (lang == 'en') ...kEnUiMap,
          ...(json['m'] as Map).cast(),
          for (final t in json['t'] as List) t[0] as String: t[1] as String,
        };
        expect([
          for (final s in [...source['texts'] as List, ...source['templates'] as List])
            if (!pack.containsKey(s)) s,
        ], isEmpty, reason: 'chạy lại tool/i18n_extract.py rồi dịch câu mới');
        expect([
          for (final MapEntry(key: vi, value: out) in pack.entries)
            if (holes(vi) != holes(out) || out.contains(r'\n') && !vi.contains(r'\n')) '$vi → $out',
        ], isEmpty);
      });
    }

    test('Tiếng Anh không còn chữ tắt «NV»', () {
      final staff = RegExp(r'(?<![\p{L}\d])NV(?![\p{L}\d])', unicode: true);
      expect([
        for (final MapEntry(key: vi, value: out) in kEnUiMap.entries)
          if (out != vi && staff.hasMatch(out)) '$vi → $out',
      ], isEmpty);
    });

    test('App Android 6 dùng đúng bộ ghép câu này', () {
      final copy = File('../flutter_pos/lib/l10n/tr_pack.dart');
      if (!copy.existsSync()) return; // chỉ có app chính (CI tách kho)
      String text(File f) => f.readAsStringSync().replaceAll('\r\n', '\n');
      expect(text(copy), text(File('lib/l10n/tr_pack.dart')), reason: 'chạy python tool/i18n_pos.py');
    });
  });

  group('Korean / Japanese / Chinese packs', () {
    final cjk = {
      'ko': RegExp(r'[가-힯]'),
      'ja': RegExp(r'[぀-ヿ一-鿿]'),
      'zh': RegExp(r'[一-鿿]'),
    };
    final vn = RegExp(r'[ăâđêôơưạảấầẩậắằẳặẹẻếềểệịỉọỏốồổộớờởợụủứừửựỳỷỹ]');

    for (final e in cjk.entries) {
      test('${e.key}: common labels are translated', () async {
        await trUseLanguage(e.key);
        for (final s in const ['Lưu', 'Hủy', 'Nhân viên', 'Chấm công', 'Tồn kho']) {
          final out = tr(s);
          expect(out, contains(e.value), reason: '"$s" -> "$out"');
          expect(out, isNot(contains(vn)), reason: '"$s" -> "$out"');
        }
      });
    }

    test('interpolated sentences use the whole-sentence template', () async {
      await trUseLanguage('ko');
      // tr('Không tải được danh sách: \$e') — the value is kept verbatim.
      final out = tr('Không tải được danh sách: timeout 504');
      expect(out, contains('timeout 504'));
      expect(out, isNot(contains(vn)));
    });

    test('money templates match «1.000đ» and «1.000 đ» alike', () async {
      await trUseLanguage('ko');
      // Mẫu «Khách còn nợ {0}đ»; chữ hiển thị nay có dấu cách trước đ.
      for (final s in const ['Khách còn nợ 30.000đ', 'Khách còn nợ 30.000 đ']) {
        final out = tr(s);
        expect(out, contains('30.000 đ'), reason: '"$s" -> "$out"');
        expect(out, isNot(contains('Khách')), reason: '"$s" -> "$out"');
      }
    });

    test('ALL-CAPS labels reuse the sentence-case translation', () async {
      await trUseLanguage('ko');
      expect(tr('MÃ CỬA HÀNG'), tr('Mã cửa hàng'));
      await trUseLanguage('en');
      expect(tr('MÃ CỬA HÀNG'), tr('Mã cửa hàng').toUpperCase());
    });

    test('strings missing from a pack fall back to English, not Vietnamese',
        () async {
      await trUseLanguage('ja');
      // Present in the English base map only if the ja pack lacks it; either way
      // the result must not be Vietnamese.
      expect(tr('Đăng nhập'), isNot(contains(vn)));
    });
  });

  test('exact UI strings come from the map', () {
    expect(tr('Nhân viên'), isNot(contains('â')));
    expect(tr('Đăng nhập'), isNot(contains('Đ')));
  });

  test('trailing punctuation is preserved', () {
    final withColon = tr('Nhân viên:');
    expect(withColon.endsWith(':'), isTrue);
    expect(withColon, isNot(contains('â')));
  });

  test('interpolated counters translate the surrounding fragment', () {
    for (final s in const ['12 nhân viên', '5 ngày', '3 sản phẩm']) {
      final out = tr(s);
      expect(out, isNot(s), reason: '"$s" was left untranslated');
      expect(out, isNot(matches(RegExp(r'[ăâđêôơư]'))),
          reason: '"$s" -> "$out" still contains Vietnamese');
    }
  });

  test('a value pasted straight onto a word still translates', () {
    // 'Xóa chấm công$punch lúc $t' renders with the value glued to the word, so a
    // digit has to count as a word boundary or the fragment never matches.
    final out = tr('Bổ sung chấm công08:00 ngày 12/07');
    expect(out, isNot(contains('chấm công')));
    expect(out, isNot(contains('ngày')));
  });

  test('a fragment is never substituted inside a longer word', () {
    expect(tr('Nhân viênx'), 'Nhân viênx');
  });

  test('the đồng currency symbol survives translation', () {
    expect(tr('Tổng tiền: 1.000.000đ'), contains('đ'));
  });

  test('a sentence that cannot be fully translated stays Vietnamese', () {
    const s = 'Zzz qqq wwwv không xác định được nội dung nhé bạn ơi';
    // Either fully English or left as-is — never a half-translated hybrid from
    // the fragment pass.
    final out = tr(s);
    expect(out == s || !out.contains('nhé'), isTrue);
  });

  test('product-like data is not mangled by fragment substitution', () {
    // No UI phrase matches the whole string, so it must be returned unchanged.
    expect(tr('Nguyễn Văn Bảo Khánh'), 'Nguyễn Văn Bảo Khánh');
  });

  test('translations are memoised', () {
    final first = tr('12 nhân viên');
    final second = tr('12 nhân viên');
    expect(first, same(second));
  });

  test('trN keeps null', () {
    expect(trN(null), isNull);
    expect(trN('Nhân viên'), isNotNull);
  });
}
