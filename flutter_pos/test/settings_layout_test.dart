import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sbox_pos/l10n/en_ui_map.g.dart';
import 'package:sbox_pos/models/pos_sell_industry.dart';
import 'package:sbox_pos/models/settings_hub_sidebar_config.dart';
import 'package:sbox_pos/screens/hrm_module_unavailable_screen.dart';
import 'package:sbox_pos/screens/pos/pos_app_settings_screen.dart';
import 'package:sbox_pos/screens/pos/sell_setup/sell_setup_base.dart';
import 'package:sbox_pos/screens/settings_hub_screen.dart';
import 'package:sbox_pos/utils/pos_lite_mode.dart';
import 'package:sbox_pos/utils/pos_sell_settings_helper.dart';
import 'package:sbox_pos/utils/settings_hub_catalog.dart';
import 'package:sbox_pos/utils/settings_hub_features.dart';
import 'package:sbox_pos/utils/settings_hub_pending.dart';
import 'package:sbox_pos/widgets/settings/settings_anchor.dart';
import 'package:sbox_pos/widgets/notification_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pos_screen_harness.dart';

/// Bố cục Thiết lập SBOX trên máy bán hàng Android 6: đủ mục, ô tìm ra từng thiết lập, mục không có trên máy thì
/// nói rõ làm trên web.

/// Nhà hàng bật mọi chức năng, để các dòng chỉ hiện khi bật dòng khác cũng có mặt.
final _sell = <String, Object?>{
  'id': 'ss1',
  'sellProfile': 'Hotel',
  'enableResources': true,
  'showFloorPlan': true,
  'enableHourlyBilling': true,
  'enableStaffCommission': true,
  'enableSessionPacks': true,
  'enableQrTableOrder': true,
  'enableCashierShift': true,
  'allowProvisionalBill': true,
  'requireApprovalAfterProvisionalBill': true,
  'reportDayStartHour': 6,
  'extraJson': jsonEncode({
    'invoiceActionButton': 'kitchen',
    'offlineSale': {'enabled': true},
  }),
};

FakePosServer _server({Map<String, Object?>? sell, SettingsHubSidebarConfig? saved}) => FakePosServer({
      '/api/pos/sell-settings': (_) => sell ?? _sell,
      '/api/pos/qr-order/tables': (_) => {
            'enabled': true,
            'enableOnline': true,
            'onlineUrl': 'https://sboxpos.com/dat/an-phat',
            'tables': [
              {'id': 't1', 'name': 'Bàn 1', 'url': 'https://sboxpos.com/q/t1', 'areaName': 'Tầng 1'},
            ],
          },
      if (saved != null)
        '/settings/app/${SettingsHubSidebarConfig.storageKey}': (_) =>
            {'key': SettingsHubSidebarConfig.storageKey, 'value': saved.toStorageValue()},
      for (final p in ['/hub-health', '/commercial-profile', '/customer-display', '/einvoice/settings', '/loyalty-settings'])
        p: (_) => <String, Object?>{},
    });

const _phone = Size(390, 844);

/// Tên các dòng kết quả đang hiện, từ trên xuống.
List<String> _rows(WidgetTester t) => [
      for (final w in t.widgetList<Text>(find.byType(Text)))
        if (w.style?.fontSize == 14.5) w.data!,
    ];

/// Ô tìm lọc khi ngừng gõ.
const _typed = Duration(milliseconds: 120);

Future<List<String>> _find(WidgetTester t, String q) async {
  await t.enterText(find.byType(TextField).first, q);
  await t.pump(_typed);
  return _rows(t);
}

void main() {
  int id(String code) => SettingsHubCatalog.byCode(code)!.index;
  void lite(bool on) {
    PosLiteMode.enabled = on;
    SettingsHubScreen.debugPermittedItems = SettingsHubCatalog.itemsForCurrentApp;
  }

  setUpAll(() async {
    await initializeDateFormatting('vi_VN');
    await loadPosFonts();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
    lite(false);
  });
  tearDown(() {
    PosLiteMode.enabled = false;
    SettingsHubScreen.debugPermittedItems = null;
    SettingsHubPending.anchor.value = null;
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
  });

  group('Danh mục', () {
    test('tên nhóm, tên mục, mô tả và từng thiết lập đều có bản tiếng Anh', () {
      final dau = RegExp('[ăâđêôơưáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ]', caseSensitive: false);
      final items = SettingsHubCatalog.posOnlyItems;
      final texts = {
        for (final i in items) ...[i.groupTitle, i.label, i.desc],
        for (final l in SettingsHubCatalog.linksForCurrentApp) ...[l.label, l.desc],
        for (final f in SettingsHubFeatures.of(items)) f.label,
        for (final p in SettingsHubFeatures.personal) p.label,
      }.where(dau.hasMatch);
      expect([for (final s in texts) if (kEnUiMap[s] == null || kEnUiMap[s] == s) s], isEmpty);
    });

    // Lời khách hay gõ → kết quả đứng đầu. Thêm mục / đổi từ khóa mà làm câu nào lạc chỗ thì bài này hỏng.
    test('Khách gõ lời của mình: kết quả đầu tiên đúng thứ đang tìm', () {
      const hoi = {
        'ship': 'Đơn vị giao hàng', 'phí ship': 'Phụ thu & phí giao hàng', 'bếp': 'Màn hình bếp (KDS)', 'giao hàng': 'Đơn vị giao hàng',
      'vat': 'Thuế VAT & phụ thu', 'phụ thu': 'Phụ thu & phí giao hàng', 'loa momo': 'Tự xác nhận qua loa MoMo',
      'mã cửa hàng momo': 'Mã MoMo theo chi nhánh', 'tingee': 'Tự báo có tiền (Tingee)', 'số liên': 'Số bản in (liên)',
      'in 2 liên': 'Số bản in (liên)', 'máy in': 'Máy in', 'máy in bếp': 'Thêm máy in LAN, Bluetooth, USB',
      'may in bep': 'Thêm máy in LAN, Bluetooth, USB', 'tem ly': 'Tem dán ly (trà sữa)', 'kẹt lệnh in': 'Hàng đợi in',
      'mẫu in': 'Mẫu in', 'mẩu in': 'Mẫu in', 'logo': 'Logo & con dấu', 'qr bàn': 'In mã QR dán bàn',
      'mở ca': 'Ca thu ngân (mở ca / đóng két)', 'bán qua đêm': 'Bán qua nửa đêm', 'hoa hồng': 'Hoa hồng & gói buổi',
      'gói buổi': 'Bán gói nhiều buổi', 'tích điểm': 'Tích điểm & đổi điểm',
      'bán khi hết hàng': 'Cho phép bán khi hết hàng / tồn âm', 'màn hình khách': 'Màn hình phụ',
      'phân quyền': 'Phân quyền', 'quên mật khẩu': 'Đặt lại mật khẩu nhân viên', 'topping': 'Nhóm topping',
      'cho nhân viên in tạm tính': 'Ai được in tạm tính', 'quyền giảm giá': 'Ai được giảm giá khi bán',
      'sửa giá': 'Ai được sửa giá khi bán', 'giá vốn': 'Ai được xem giá vốn, lợi nhuận',
      'bảng giá': 'Bảng giá', 'khuyến mãi': 'Khuyến mãi', 'voucher': 'Voucher', 'hủy món': 'Kiểm soát hủy / trả',
      'mất mạng': 'Cho bán offline khi mất mạng', 'hóa đơn điện tử': 'Hóa đơn điện tử',
      'hoá đơn điện tử': 'Hóa đơn điện tử', 'hoa don dien tu': 'Hóa đơn điện tử',
      'sửa giờ bán': 'Cho phép sửa thời gian bán hàng', 'khóa bàn': 'Khóa đơn tạm đa máy',
      'khoá bàn': 'Khóa đơn tạm đa máy', 'số khách': 'Hỏi số khách khi mở bàn', 'tạm tính': 'Cho phép tạm tính',
      'ngan hang': 'Tài khoản ngân hàng cửa hàng', 'ngân hàng': 'Tài khoản ngân hàng cửa hàng', 'ngành': 'Ngành hàng',
      'đổi tên cửa hàng': 'Thông tin cửa hàng', 'tên quán': 'Thông tin cửa hàng', 'thêm máy in': 'Thêm máy in LAN, Bluetooth, USB',
      'kết nối máy in': 'Máy in', 'máy in không in': 'Máy in', 'mở két': 'Mở két tiền khi in hóa đơn',
      'ngăn kéo': 'Mở két tiền khi in hóa đơn', 'khổ giấy': 'Khổ giấy, độ đậm, cắt giấy',
      'món nào in máy nào': 'Gán sản phẩm vào từng máy in', 'cỡ chữ': 'Mẫu in', 'loa': 'Tự xác nhận qua loa MoMo', 'nhân viên': 'Tài khoản nhân viên', 'chân hóa đơn': 'Mẫu in',
      'thêm nhân viên': 'Tài khoản nhân viên', 'thêm bàn': 'Sơ đồ bàn / ghế / phòng',
      'trả hàng': 'Kiểm soát hủy / trả', 'đổi trả': 'Kiểm soát hủy / trả', 'hoàn tiền': 'Kiểm soát hủy / trả',
      'xóa đơn': 'Kiểm soát hủy / trả', 'bàn giao ca': 'Ca thu ngân & ngày bán',
      'không có mạng': 'Cho bán offline khi mất mạng', 'giao diện': 'Màn hình bán hàng',
      'loa đọc tiền': 'Tự xác nhận qua loa MoMo', 'slide': 'Ảnh trình chiếu', 'nhóm khách': 'Bảng giá',
      'chiết khấu': 'Khuyến mãi', 'phiên bản': 'Phiên bản & cập nhật', 'cập nhật phần mềm': 'Phiên bản & cập nhật',
      'tiếng anh': 'Ngôn ngữ', 'hotline': 'Trợ giúp', 'đăng xuất': 'Đăng xuất',
      };
      final byCode = {for (final i in SettingsHubCatalog.itemsForCurrentApp) i.code: i};
      final rows = <(String, String)>[
        for (final i in byCode.values) (i.label, i.searchText),
        for (final l in SettingsHubCatalog.linksForCurrentApp) (l.label, l.searchText),
        for (final f in SettingsHubFeatures.of(byCode.values))
          if (byCode[f.itemCode] case final page?)
            (f.label, '${f.searchText} ${page.label.toLowerCase()}'),
        for (final p in SettingsHubFeatures.personal)
          (p.label, '${p.label} ${SettingsHubCatalog.keywordText(p.keywords)}'.toLowerCase()),
      ];
      List<String> tim(String q) =>
          SettingsHubCatalog.rank(rows, q, label: (r) => r.$1, text: (r) => r.$2).map((r) => r.$1).toList();
      expect({for (final q in hoi.keys) q: tim(q).firstOrNull}, hoi);
      // Trùng chữ khi bỏ dấu («trên dịch vụ», «chuyển khoản») không phải thứ khách tìm.
      expect(tim('đi trễ'), isNot(contains('Bắt buộc chọn NV trên dịch vụ')));
      expect(tim('khóa bàn'), isNot(contains('Ưu tiên nhận chuyển khoản trên màn bán')));
    });

    test('Mỗi thiết lập trỏ tới một mục có thật; mô tả vừa một dòng', () {
      final codes = {for (final i in SettingsHubCatalog.posOnlyItems) i.code};
      expect([for (final f in SettingsHubFeatures.all) if (!codes.contains(f.itemCode)) f.label], isEmpty);
      for (final i in SettingsHubCatalog.posOnlyItems) {
        expect(i.desc.length, lessThanOrEqualTo(40), reason: i.label);
      }
    });

    test('Máy Android 6 giữ các trang bán hàng, phần quản trị sang web; không mục nào rơi mất', () {
      List<String> on() => [for (final i in SettingsHubCatalog.itemsForCurrentApp) i.code];
      List<String> web() => [for (final i in SettingsHubCatalog.webOnlyItems) i.code];
      expect(on(), containsAll(['sellScreen', 'tableRules', 'cashShift', 'taxFees', 'einvoice', 'accounts', 'roles']));
      expect(web(), ['branch', 'sampleData', 'bidaLight', 'customerDebt', 'notifications', 'zaloBot', 'ai']);
      lite(true);
      expect(on(), containsAll(['setupWizard', 'sellScreen', 'tableRules', 'qrOrder', 'cashShift', 'taxFees', 'printers', 'stockScale']));
      expect(web(), containsAll(['einvoice', 'shipping', 'accounts', 'roles', 'accessDevices']));
      expect({...on(), ...web()}, {for (final i in SettingsHubCatalog.posOnlyItems) i.code});
    });
  });

  // Mỗi trang một bài: mở trang trong Thiết lập SBOX rồi lần lượt «tìm» từng dòng của nó.
  final byPage = <String, List<SettingsFeatureDef>>{};
  for (final f in SettingsHubFeatures.all) {
    if (f.target != null && SettingsHubCatalog.posAppIndexes.contains(SettingsHubCatalog.byCode(f.itemCode)!.index)) {
      byPage.putIfAbsent(f.itemCode, () => []).add(f);
    }
  }
  for (final MapEntry(key: code, value: features) in byPage.entries) {
    testWidgets('Tới đúng dòng: ${SettingsHubCatalog.byCode(code)?.label}', (t) async {
      final lost = <String>[];
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        SettingsHubScreen.openCode(code, anchor: features.first.target);
        await settle(t, 16);
        for (final f in features) {
          if (f != features.first) {
            SettingsHubPending.anchor.value = f.target;
            await settle(t, 9);
          }
          // Tới được và đang nằm trong màn hình. Neo của tab («Máy in cloud») thì không có dòng để đo.
          final row = find.byWidgetPredicate((w) => w is SettingsAnchor && w.id == f.target);
          final tab = const {'localPrinters', 'cloudPrinters', 'printQueue'}.contains(f.target);
          if (SettingsHubPending.anchor.value != null || row.evaluate().isEmpty && !tab) {
            lost.add('${f.label} → ${f.target}');
          } else if (row.evaluate().isNotEmpty) {
            final y = t.getTopLeft(row.last).dy;
            final height = t.view.physicalSize.height / t.view.devicePixelRatio;
            if (y < 0 || y > height - 40) lost.add('${f.label} → ${f.target}: ngoài màn hình (y = ${y.round()} / $height)');
          }
          SettingsHubPending.anchor.value = null;
          t.takeException();
        }
      });
      expect(lost, isEmpty);
    });
  }

  group('Ô tìm', () {
    // Câu khách hay gõ → dòng phải nằm trong ba kết quả đầu.
    const asks = {
      'loa momo': 'Tự xác nhận qua loa MoMo',
      'tingee': 'Tự báo có tiền (Tingee)',
      'số tài khoản': 'Tài khoản ngân hàng cửa hàng',
      'in 2 liên': 'Số bản in (liên)',
      'may in bep': 'Thêm máy in LAN, Bluetooth, USB',
      'vat': 'Thuế VAT & phụ thu',
      'phí ship': 'Phụ thu & phí giao hàng',
      'tạm tính': 'Cho phép tạm tính',
      'mất mạng': 'Cho bán offline khi mất mạng',
      'bán âm kho': 'Cho phép bán khi hết hàng / tồn âm',
      'số khách': 'Hỏi số khách khi mở bàn',
      'english': 'Ngôn ngữ',
      'màn hình khách': 'Màn hình phụ',
      'topping': 'Nhóm topping',
      // Không có màn trên máy này: vẫn ra.
      'chi nhánh': 'Chi nhánh',
      'công nợ': 'Công nợ khách hàng',
      'dữ liệu mẫu': 'Dữ liệu mẫu',
    };
    testWidgets('Gõ liền tay: chữ hiện ngay, ngừng gõ mới lọc, cột trái không dựng lại', (t) async {
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        final field = find.byType(TextField).first;
        final nav = t.widget(find.text('Tổng quan thiết lập'));
        final before = _rows(t);
        for (final q in ['m', 'ma', 'may', 'may i', 'may in']) {
          await t.enterText(field, q);
          await t.pump(const Duration(milliseconds: 40));
          expect(t.widget<TextField>(field).controller!.text, q);
          expect(_rows(t), before, reason: 'đang gõ «$q» thì chưa lọc');
        }
        await t.pump(_typed);
        expect(_rows(t).first, 'Máy in');
        expect(identical(t.widget(find.text('Tổng quan thiết lập')), nav), isTrue);
        // Xóa hết chữ thì về danh sách ngay, không chờ.
        await t.enterText(field, '');
        await t.pump();
        expect(_rows(t), before);
        // Rời màn khi vừa gõ dở: không lỗi.
        await t.enterText(field, 'loa');
      }, size: const Size(1366, 768));
    });

    testWidgets('Bật trình đọc màn hình: không có kết quả thì ô tìm vẫn là ô cũ, không bị gộp vào khung', (t) async {
      final handle = t.ensureSemantics();
      for (final size in const [_phone, Size(1366, 768)]) {
        await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
          final field = find.byType(TextField).first;
          final before = t.getSemantics(field);
          for (final q in ['máy in', 'xyzabc', 'xyzabcd']) {
            await _find(t, q);
            final now = t.getSemantics(field);
            expect(now.id, before.id, reason: '«$q» ở khổ $size');
            expect(now.rect.height, lessThan(80), reason: '«$q» ở khổ $size');
            expect(now.value, q);
          }
        }, size: size);
        await t.pumpWidget(const SizedBox());
      }
      handle.dispose();
    });

    testWidgets('Màn ngang: cuộn xuống cuối trang vẫn còn ô tìm', (t) async {
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        final field = find.byType(TextField).first;
        final y = t.getTopLeft(field).dy;
        // Nằm trong khung cuộn: ngoài việc trôi mất, bản web còn gỡ ô ra gắn lại lúc danh sách ngắn đi (khi bật trình
        // đọc màn hình), mất con trỏ và rơi mấy chữ đang gõ.
        await t.drag(find.text('Thông tin cửa hàng').last, const Offset(0, -900));
        await settle(t);
        expect(t.getTopLeft(field).dy, y);
        expect(field.hitTestable(), findsOneWidget);
        expect(await _find(t, 'vat'), contains('Thuế VAT & phụ thu'));
      }, size: const Size(1366, 768));
    });

    testWidgets('Gõ như khách hay nói là ra đúng dòng', (t) async {
      final miss = <String>[];
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        for (final MapEntry(key: q, value: want) in asks.entries) {
          final hits = await _find(t, q);
          if (!hits.take(3).contains(want)) miss.add('«$q» → $want, đang ra: ${hits.take(5).join(' | ')}');
        }
      }, size: _phone);
      expect(miss, isEmpty, reason: miss.join('\n'));
    });

    testWidgets('Mục chỉ có trên web: ghi rõ «Làm trên web», mở ra đường đi tới đúng mục', (t) async {
      lite(true);
      PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        expect(find.text('Hóa đơn điện tử'), findsNothing);
        // Cuối trang kể tên các mục này, khách khỏi tưởng là không có; mục khác ngành (đèn bi-a) thì không kể.
        final note = find.textContaining(RegExp(r'^Làm trên web \d+: .*Chi nhánh.*Hóa đơn điện tử'));
        expect(note, findsOneWidget);
        expect(t.widget<Text>(note).data, isNot(contains('bi-a')));
        await t.ensureVisible(note);
        await settle(t);
        await t.tap(note);
        await settle(t);
        expect(find.text('Chi nhánh'), findsOneWidget);
        await shot(t, 'a6_web_note');
        expect(await _find(t, 'hóa đơn điện tử'), contains('Hóa đơn điện tử'));
        expect(find.textContaining('Làm trên web'), findsWidgets);
        await shot(t, 'a6_search_web');
        await t.tap(find.text('Hóa đơn điện tử').first);
        await settle(t);
        expect(find.byType(HrmModuleUnavailableScreen), findsOneWidget);
        expect(find.text('Thiết lập SBOX › Hóa đơn điện tử'), findsOneWidget);
        expect(find.text('Mở sboxpos.com'), findsOneWidget);
        await shot(t, 'a6_web_only');
        await t.tap(find.byTooltip('Quay lại').last);
        await settle(t);
        // Mục có trên máy thì mở thẳng, không ghi «Làm trên web».
        expect(await _find(t, 'ca thu ngân'), contains('Ca thu ngân & ngày bán'));
        expect(await _find(t, 'xyzabc'), isEmpty);
        expect(find.text('Không tìm thấy thiết lập'), findsOneWidget);
      }, size: _phone);
    });

    testWidgets('Lối tắt trỏ tới mục không có trên máy: chỉ sang web, không báo thiếu quyền', (t) async {
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        SettingsHubScreen.openCode('branch');
        await settle(t);
        expect(find.byType(HrmModuleUnavailableScreen), findsOneWidget);
        expect(find.text('Thiết lập SBOX › Chi nhánh'), findsOneWidget);
      }, size: _phone);
    });

    testWidgets('«Ngôn ngữ» mở trang Cài đặt', (t) async {
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        await _find(t, 'english');
        await t.tap(find.text('Ngôn ngữ').first);
        await settle(t);
        expect(find.byType(PosAppSettingsScreen), findsOneWidget);
      }, size: _phone);
    });
  });

  testWidgets('Mục cửa hàng đã ẩn: cuối trang có nhắc, ô tìm vẫn ra', (t) async {
    final saved = SettingsHubSidebarConfig(order: SettingsHubCatalog.defaultOrder, hidden: {id('shipping')});
    await withPosScreen(t, _server(saved: saved), const SettingsHubScreen(), () async {
      expect(find.text('Đơn vị giao hàng'), findsNothing);
      expect(find.textContaining('Đang ẩn 1: ', skipOffstage: false), findsOneWidget);
      expect(await _find(t, 'ghn'), contains('Đơn vị giao hàng'));
    }, size: _phone);
  });

  testWidgets('Ngành bán lẻ: mục bàn / phòng gập lại nhưng vẫn mở ra xem được', (t) async {
    PosSellSettingsHelper.lastProfile = PosSellProfile.retail;
    await withPosScreen(t, _server(sell: {'id': 'ss1', 'sellProfile': 'Retail'}), const SettingsHubScreen(), () async {
      final toggle = find.textContaining('Chưa dùng với ngành');
      await t.ensureVisible(toggle.first);
      await t.pump();
      expect(find.text('Sơ đồ bàn / ghế / phòng'), findsNothing);
      await t.tap(toggle.first);
      await t.pump();
      expect(find.text('Sơ đồ bàn / ghế / phòng'), findsOneWidget);
    }, size: _phone);
  });

  testWidgets('Bấm dòng dẫn trong trang rồi quay lại: về trang vừa rời, hết mới về tổng quan', (t) async {
    await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
      SettingsHubScreen.openCode('industry');
      await settle(t);
      final link = find.descendant(of: find.byType(SettingsItemLink), matching: find.text('Bàn, phòng & tính giờ'));
      await t.ensureVisible(link);
      await t.pump();
      await t.tap(link);
      await settle(t);
      expect(SettingsHubScreen.activeSubPageTitle, 'Bàn, phòng & tính giờ');
      SettingsHubScreen.internalBackCallback!();
      await settle(t);
      expect(SettingsHubScreen.activeSubPageTitle, 'Ngành hàng');
      SettingsHubScreen.internalBackCallback!();
      await settle(t);
      expect(SettingsHubScreen.activeSubPageTitle, isNull);
    }, size: _phone);
  });

  for (final l in SettingsHubCatalog.links.where((l) => l.navModule == null && l.code != 'labels')) {
    testWidgets('«${l.label}» mở từ Thiết lập SBOX có nút quay lại về tổng quan', (t) async {
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        final card = find.text(l.label);
        await t.scrollUntilVisible(card, 300, scrollable: find.byType(Scrollable).first);
        await t.ensureVisible(card);
        await t.pump();
        await t.tap(card);
        await settle(t);
        expect(find.byType(SettingsHubScreen), findsNothing, reason: 'chưa mở ${l.label}');
        if (l.code != 'kds') expect(find.text(l.label), findsWidgets, reason: 'thiếu tiêu đề');
        final back = find.byWidgetPredicate((w) => w is BackButton || (w is Tooltip && w.message == 'Quay lại'));
        expect(back, findsWidgets, reason: 'thiếu nút quay lại');
        await t.tap(back.first);
        await settle(t);
        expect(find.byType(SettingsHubScreen), findsOneWidget);
      }, size: _phone);
    });
  }

  // 360: máy cầm tay V2s · 960: T1 / T2 / D2 (1920×1080 độ phóng 2) · 1366: D1.
  for (final size in const [Size(360, 720), Size(960, 540), Size(1366, 768)]) {
    testWidgets('Không trang nào tràn khung — ${size.width.toInt()}×${size.height.toInt()}', (t) async {
      final over = <String>{};
      var page = 'tổng quan';
      await withPosScreen(t, _server(), const SettingsHubScreen(), () async {
        await shot(t, 'a6_hub_${size.width.toInt()}');
        final old = FlutterError.onError;
        FlutterError.onError = (d) {
          // Kênh gọi phần cứng (đầu đọc mã, màn phụ) không có trong bài thử.
          if (d.exceptionAsString().contains('MissingPluginException')) return;
          final where = d.toDiagnosticsNode(style: DiagnosticsTreeStyle.error).toStringDeep().split('\n').where((l) => l.contains('file:///')).firstOrNull?.trim() ?? '';
          over.add('$page: ${d.exceptionAsString().split('\n').first} $where');
        };
        for (final i in SettingsHubCatalog.itemsForCurrentApp) {
          page = i.label;
          SettingsHubScreen.openCode(i.code);
          await settle(t, 6);
          await shot(t, 'a6_${i.code}_${size.width.toInt()}');
        }
        FlutterError.onError = old;
      }, size: size);
      expect(over, isEmpty, reason: over.join('\n'));
    });
  }
}
