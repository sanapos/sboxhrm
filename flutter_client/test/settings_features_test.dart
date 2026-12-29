import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_pages_hrm.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_screen.dart';
import 'package:zkteco_flutter_client/screens/settings_screen.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_features.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_hrm_hook.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_pending.dart';
import 'package:zkteco_flutter_client/widgets/settings/settings_anchor.dart';

/// Ô tìm kiếm của Thiết lập SBOX tìm tới từng công tắc: mỗi dòng trong [SettingsHubFeatures] phải mở đúng trang và
/// tới được đúng dòng — đổi tên / bỏ một dòng thiết lập mà quên sửa danh sách tìm thì bài này hỏng.

const _json = {'content-type': 'application/json; charset=utf-8'};

/// Nhà hàng đã bật mọi chức năng, để các dòng chỉ hiện khi bật dòng khác cũng có mặt.
final _sell = <String, dynamic>{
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

http.Response _reply(http.BaseRequest r) {
  final p = r.url.path;
  Object? data = <String, dynamic>{};
  if (p.endsWith('/pos/sell-settings')) data = _sell;
  if (p.endsWith('/pos/qr-order/tables')) {
    data = {
      'enabled': true,
      'enableOnline': true,
      'onlineUrl': 'https://sboxpos.com/dat/an-phat',
      'tables': [
        {'id': 't1', 'name': 'Bàn 1', 'url': 'https://sboxpos.com/q/t1', 'areaName': 'Tầng 1'},
      ],
    };
  }
  if (p.endsWith('/pos/bida-light')) data = {'enabled': true};
  if (p.contains('/notification-preferences')) {
    data = [
      {'categoryCode': 'pos_sale', 'categoryDisplayName': 'Đơn hàng', 'displayOrder': 1, 'isEnabled': true},
      {'categoryCode': 'leave', 'categoryDisplayName': 'Nghỉ phép', 'displayOrder': 2, 'isEnabled': true},
    ];
  }
  return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: _json);
}

Future<void> _wait(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

/// Mở [home] trên màn [size], chạy [body], trả về khi mọi hẹn giờ của trang đã hết.
Future<void> _app(WidgetTester t, Size size, Widget home, Future<void> Function() body) async {
  await t.binding.setSurfaceSize(size);
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
  final perm = PermissionProvider();
  await http.runWithClient(() async {
    await perm.loadPermissions(role: 'Admin', freshSession: true);
    await t.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) => AuthProvider()
            ..debugSetUser(User(id: 'u1', email: 'chu@shop.vn', fullName: 'Chủ', role: 'Admin', storeId: 's1')),
        ),
        ChangeNotifierProvider.value(value: perm),
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        theme: ThemeProvider().lightTheme,
        localizationsDelegates: const [AppLocalizations.delegate, DefaultMaterialLocalizations.delegate, DefaultWidgetsLocalizations.delegate],
        home: home,
      ),
    ));
    await _wait(t, 3);
    await body();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 12));
  }, () => MockClient((r) async => _reply(r)));
  perm.dispose();
}

/// Neo mở một tab của trang chứ không phải một dòng.
const _tabs = {'localPrinters', 'cloudPrinters', 'printQueue', 'attLocations', 'attDevices'};

/// Dòng vừa tìm chưa tới được, hoặc tới rồi mà còn nằm ngoài màn hình; null là đúng.
String? _missed(WidgetTester t, String label, String anchor) {
  final row = find.byWidgetPredicate((w) => w is SettingsAnchor && w.id == anchor);
  final bad = SettingsHubPending.anchor.value != null
      ? 'không có dòng này'
      : row.evaluate().isEmpty
          ? (_tabs.contains(anchor) ? null : 'dòng biến mất')
          : switch (t.getTopLeft(row.last).dy) {
              final y when y >= 0 && y < t.view.physicalSize.height - 40 => null,
              final y => 'nằm ngoài màn hình (y = ${y.round()})',
            };
  SettingsHubPending.anchor.value = null;
  t.takeException();
  return bad == null ? null : '$label → $anchor: $bad';
}

/// Lần lượt «tìm» từng dòng, trả về các dòng không tới được.
Future<List<String>> _lost(WidgetTester t, Map<String, String> anchors) async {
  final lost = <String>[];
  for (final MapEntry(key: label, value: anchor) in anchors.entries) {
    SettingsHubPending.anchor.value = anchor;
    await _wait(t, 9);
    if (_missed(t, label, anchor) case final m?) lost.add(m);
  }
  return lost;
}

void main() {
  final items = SettingsHubCatalog.allItems;
  final byCode = {for (final i in items) i.code: i};

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsHubScreen.debugPermittedItems = items;
    settingsHubHrmPage = hrmSettingsHubPage;
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
  });
  tearDown(() {
    SettingsHubScreen.debugPermittedItems = null;
    settingsHubHrmPage = null;
    SettingsHubPending.anchor.value = null;
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
  });

  test('Mỗi thiết lập trỏ tới một mục có thật, không trùng tên', () {
    final seen = <String>{};
    for (final f in SettingsHubFeatures.all) {
      expect(byCode, contains(f.itemCode), reason: f.label);
      expect(seen.add('${f.itemCode}/${f.label.toLowerCase()}'), isTrue, reason: 'trùng: ${f.label}');
      for (final k in f.keywords) {
        expect(k, k.toLowerCase(), reason: 'từ khóa phải viết thường: $k');
      }
    }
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
    'zalo': 'Zalo bot', 'dữ liệu mẫu': 'Dữ liệu mẫu', 'công nợ': 'Công nợ khách hàng',
    'hạn mức nợ': 'Hạn mức nợ mặc định', 'lương': 'Thiết lập lương', 'phép năm': 'Phép năm', 'bảo hiểm': 'Bảo hiểm',
    'đi trễ': 'Ca làm việc', 'tem nhãn': 'In tem nhãn', 'chi nhánh': 'Chi nhánh', 'thông báo': 'Thông báo',
      'đổi tên cửa hàng': 'Thông tin cửa hàng', 'tên quán': 'Thông tin cửa hàng', 'thêm máy in': 'Thêm máy in LAN, Bluetooth, USB',
      'kết nối máy in': 'Máy in', 'máy in không in': 'Máy in', 'mở két': 'Mở két tiền khi in hóa đơn',
      'ngăn kéo': 'Mở két tiền khi in hóa đơn', 'khổ giấy': 'Khổ giấy, độ đậm, cắt giấy',
      'món nào in máy nào': 'Gán sản phẩm vào từng máy in', 'cỡ chữ': 'Mẫu in', 'loa': 'Tự xác nhận qua loa MoMo', 'nhân viên': 'Tài khoản nhân viên', 'chân hóa đơn': 'Mẫu in',
      'thêm nhân viên': 'Tài khoản nhân viên', 'thêm bàn': 'Sơ đồ bàn / ghế / phòng',
      'trả hàng': 'Kiểm soát hủy / trả', 'đổi trả': 'Kiểm soát hủy / trả', 'hoàn tiền': 'Kiểm soát hủy / trả',
      'xóa đơn': 'Kiểm soát hủy / trả', 'bàn giao ca': 'Ca thu ngân & ngày bán',
      'không có mạng': 'Cho bán offline khi mất mạng', 'giao diện': 'Màn hình bán hàng',
      'loa đọc tiền': 'Tự xác nhận qua loa MoMo', 'slide': 'Ảnh trình chiếu', 'nhóm khách': 'Bảng giá',
      'chiết khấu': 'Khuyến mãi', 'giờ mở cửa': 'Chi nhánh', 'nhập excel': 'Bắt đầu bán hàng',
      'mẫu báo giá': 'Mẫu in', 'cảnh báo hết hàng': 'Thông báo', 'đơn mới': 'Thông báo', 'trợ lý ảo': 'Trợ lý AI',
      'điểm danh': 'Chấm công Mobile', 'đổi mật khẩu': 'Đổi mật khẩu', 'gia hạn': 'Gói dịch vụ',
      'gói dịch vụ': 'Gói dịch vụ', 'phiên bản': 'Phiên bản', 'cập nhật phần mềm': 'Phiên bản',
      'xóa tài khoản': 'Xóa tài khoản', 'đăng xuất': 'Đăng xuất', 'tiếng anh': 'Ngôn ngữ', 'hotline': 'Trợ giúp',
    };
    final byCode = {for (final i in SettingsHubCatalog.itemsForCurrentApp) i.code: i};
    final rows = <(String, String)>[
      for (final i in byCode.values) (i.label, i.searchText),
      for (final l in SettingsHubCatalog.linksForCurrentApp) (l.label, l.searchText),
      for (final f in SettingsHubFeatures.of(byCode.values))
        if (byCode[f.itemCode] case final page?)
          (f.label, '${f.searchText} ${page.label.toLowerCase()}'),
      for (final p in SettingsHubFeatures.personal) (p.label, p.searchText),
    ];
    List<String> tim(String q) =>
        SettingsHubCatalog.rank(rows, q, label: (r) => r.$1, text: (r) => r.$2).map((r) => r.$1).toList();
    expect({for (final q in hoi.keys) q: tim(q).firstOrNull}, hoi);
    // Trùng chữ khi bỏ dấu («trên dịch vụ», «chuyển khoản») không phải thứ khách tìm.
    expect(tim('đi trễ'), isNot(contains('Bắt buộc chọn NV trên dịch vụ')));
    expect(tim('khóa bàn'), isNot(contains('Ưu tiên nhận chuyển khoản trên màn bán')));
  });

  test('App SBOX Bán Hàng không nhắc chức năng nhân sự (App Store 2.3.1)', () {
    // «số lượng», «chất lượng» là chữ khác («ượ») nên không dính.
    final hr = RegExp(r'lương|chấm công|phạt|nghỉ phép|tăng ca|bhxh|tính công|ca làm');
    final texts = [
      for (final i in SettingsHubCatalog.posOnlyItems) '${i.label} | ${i.desc} | ${i.keywords.join(', ')}',
      for (final f in SettingsHubFeatures.pos) '${f.label} | ${f.keywords.join(', ')}',
    ];
    expect(texts.where((s) => hr.hasMatch(s.toLowerCase())), isEmpty);
    final codes = {for (final i in SettingsHubCatalog.posOnlyItems) i.code};
    expect(SettingsHubFeatures.pos.map((f) => f.itemCode).where((c) => !codes.contains(c)), isEmpty);
  });

  // Mỗi trang một bài: mở trang trong Thiết lập SBOX rồi lần lượt «tìm» từng dòng của nó.
  final byPage = <String, List<SettingsFeatureDef>>{};
  for (final f in SettingsHubFeatures.all) {
    if (f.target != null) byPage.putIfAbsent(f.itemCode, () => []).add(f);
  }
  for (final MapEntry(key: code, value: features) in byPage.entries) {
    testWidgets('Tới đúng dòng: ${byCode[code]?.label}', (t) async {
      var lost = <String>[];
      await _app(t, const Size(1280, 900), const SettingsHubScreen(), () async {
        // Dòng đầu: mở trang kèm neo như bấm một kết quả tìm; các dòng sau chỉ đổi neo.
        SettingsHubScreen.openCode(code, anchor: features.first.target);
        await _wait(t, 16);
        if (_missed(t, features.first.label, features.first.target!) case final m?) lost.add(m);
        lost += await _lost(t, {for (final f in features.skip(1)) f.label: f.target!});
      });
      expect(lost, isEmpty);
    });
  }

  testWidgets('Mở trang kèm dòng cần tới: dòng hiện muộn vẫn được cuộn tới', (t) async {
    // «Gói dịch vụ» chỉ có sau khi máy chủ trả lời, chen vào giữa các dòng đã vẽ.
    for (final p in SettingsHubFeatures.personal.where((p) => p.anchor != 'meQuickLogin')) {
      SettingsHubPending.anchor.value = p.anchor;
      await _app(t, const Size(390, 640), const SettingsScreen(showAppBar: true), () async {
        await _wait(t);
        expect(_missed(t, p.label, p.anchor), isNull);
      });
    }
  });

  testWidgets('Tới đúng dòng: trang Cài đặt cá nhân (điện thoại)', (t) async {
    late List<String> lost;
    await _app(t, const Size(390, 640), const SettingsScreen(showAppBar: true), () async {
      lost = await _lost(t, {
        for (final p in SettingsHubFeatures.personal)
          if (p.anchor != 'meQuickLogin') p.label: p.anchor, // chỉ có trên máy có vân tay / khuôn mặt
      });
    });
    expect(lost, isEmpty);
  });
}
