import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/config/sbox_app_variant.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';
import 'package:zkteco_flutter_client/l10n/en_ui_map.g.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/models/settings_hub_sidebar_config.dart';
import 'package:zkteco_flutter_client/models/user.dart';
import 'package:zkteco_flutter_client/providers/auth_provider.dart';
import 'package:zkteco_flutter_client/providers/permission_provider.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/landing_guide_screen.dart';
import 'package:zkteco_flutter_client/screens/pos/sell_setup/sell_setup_base.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_pages_hrm.dart';
import 'package:zkteco_flutter_client/screens/settings_hub_screen.dart';
import 'package:zkteco_flutter_client/utils/permission_module_labels.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/settings_health_texts.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_catalog.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_features.dart';
import 'package:zkteco_flutter_client/utils/settings_hub_hrm_hook.dart';
import 'package:zkteco_flutter_client/widgets/sbox/sbox_command_palette.dart';
import 'package:zkteco_flutter_client/widgets/settings_hub_sidebar_config_dialog.dart';

/// Bố cục Thiết lập SBOX: xếp nhóm, thứ tự cửa hàng tự xếp, mục ẩn, ô tìm, đường quay lại giữa các trang.

const _json = {'content-type': 'application/json; charset=utf-8'};

/// Cấu hình «Sắp xếp / ẩn mục» máy chủ giả trả về.
SettingsHubSidebarConfig? _saved;

http.Response _reply(http.BaseRequest r) {
  final p = r.url.path;
  Object? data = <String, dynamic>{};
  if (p.endsWith('/pos/sell-settings')) data = {'sellProfile': 'Restaurant', 'enableResources': true, 'showFloorPlan': true};
  if (p.endsWith('/settings/app/${SettingsHubSidebarConfig.storageKey}') && _saved != null) {
    data = {'key': SettingsHubSidebarConfig.storageKey, 'value': _saved!.toStorageValue()};
  }
  if (['resource', 'sessions', 'products', 'my-modules'].any(p.contains)) data = const [];
  return http.Response(jsonEncode({'isSuccess': true, 'data': data}), 200, headers: _json);
}

/// Phông thật: phông thử của Flutter chữ nào cũng vuông, tràn khung ở chỗ máy thật không tràn.
Future<void> _loadFonts() async {
  final fl = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
  }
  await fl.load();
}

Future<void> _wait(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _app(WidgetTester t, Size size, Future<void> Function() body, {Widget home = const SettingsHubScreen()}) async {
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
    await _wait(t);
    await body();
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 12));
  }, () => MockClient((r) async => _reply(r)));
  perm.dispose();
}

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
  final all = SettingsHubCatalog.allItems;
  int id(String code) => SettingsHubCatalog.byCode(code)!.index;

  setUpAll(_loadFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    SettingsHubScreen.debugPermittedItems = all;
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
    _saved = null;
  });
  tearDown(() {
    SettingsHubScreen.debugPermittedItems = null;
    PosSellSettingsHelper.lastProfile = null;
    PosSellSettingsHelper.lastUsage = null;
  });

  group('Danh mục', () {
    test('tên nhóm, tên mục, mô tả và từng thiết lập đều có bản dịch Anh, Hàn, Nhật, Trung', () {
      Map<String, dynamic> pack(String code) =>
          (jsonDecode(File('assets/l10n/$code.json').readAsStringSync()) as Map<String, dynamic>)['m'] as Map<String, dynamic>;
      final dau = RegExp('[ăâđêôơưáàảãạắằẳẵặấầẩẫậéèẻẽẹếềểễệíìỉĩịóòỏõọốồổỗộớờởỡợúùủũụứừửữựýỳỷỹỵ]', caseSensitive: false);
      final texts = {
        for (final g in SettingsHubCatalog.groups) g.title,
        for (final i in SettingsHubCatalog.allItems) ...[i.label, i.desc],
        for (final l in SettingsHubCatalog.links) ...[l.label, l.desc],
        for (final f in SettingsHubFeatures.all) f.label,
        for (final p in SettingsHubFeatures.personal) p.label,
      }.where(dau.hasMatch).toList();
      for (final code in ['en', 'ko', 'ja', 'zh']) {
        final m = code == 'en' ? {...kEnUiMap, ...pack(code)} : pack(code);
        expect([for (final s in texts) if (m[s] == null || m[s] == s) s], isEmpty, reason: code);
      }
    });

    test('Câu tình trạng do máy chủ soạn đều được khai để dịch', () {
      final src = File('../src/ZKTecoADMS.Api/Controllers/SettingsHealthController.cs').readAsStringSync();
      final value = RegExp(r'\{[^}]*\}|\d+');
      final sent = {
        for (final m in RegExp(r'new\("\w+", "\w+", \$?"([^"]+)"\)').allMatches(src)) m[1]!.replaceAll(value, '#'),
      };
      expect(sent.length, greaterThan(30));
      final known = {for (final s in settingsHealthTexts(12, 2027)) s.replaceAll(value, '#')};
      // Bàn / ghế / phòng: máy chủ ghép danh từ theo ngành.
      expect(sent.difference(known), {'Chưa có #', '# #'});
    });

    test('Tên và mô tả vừa một dòng điện thoại, mã không trùng', () {
      final codes = <String>{};
      for (final (code, label, desc) in [
        for (final i in all) (i.code, i.label, i.desc),
        for (final l in SettingsHubCatalog.links) (l.code, l.label, l.desc),
      ]) {
        expect(codes.add(code), isTrue, reason: code);
        expect(desc, isNotEmpty, reason: label);
        expect(desc.length, lessThanOrEqualTo(40), reason: '$label: $desc');
        expect(label.length, lessThanOrEqualTo(28), reason: label);
      }
    });

    test('Mã số cũ vẫn mở đúng mục (lối tắt, thông báo, «mở gần đây» đã lưu)', () {
      const old = {
        0: 'shift', 7: 'accounts', 8: 'roles', 9: 'system', 13: 'branch', 15: 'printTemplates', 16: 'industry', 17: 'store',
        18: 'printers', 19: 'floor', 21: 'notifications', 23: 'customerDisplay', 26: 'einvoice', 27: 'shipping', 28: 'payment',
        29: 'printers', 30: 'accessDevices', 32: 'qrOrder', 33: 'loyalty', 34: 'cancelControl', 35: 'bidaLight', 36: 'zaloBot',
        37: 'setupWizard',
      };
      for (final MapEntry(:key, :value) in old.entries) {
        expect(SettingsHubCatalog.byIndex(key)?.code, value, reason: '$key');
      }
    });

    test('Nhóm nào cũng có mục, mục cùng nhóm đứng liền nhau', () {
      final titles = SettingsHubCatalog.groups.map((g) => g.title).toList();
      expect(all.map((i) => i.groupTitle).toSet(), titles.toSet());
      expect(SettingsHubCatalog.groupOrderedItems(all).expand((g) => g.items).map((i) => i.index),
          all.map((i) => i.index));
      for (final l in SettingsHubCatalog.links) {
        expect(titles, contains(l.groupTitle), reason: l.label);
      }
    });

    test('Mục ngành không dùng: gom riêng, còn dịch vụ tính giờ thì vẫn coi là có dùng', () {
      List<String> off(PosSellProfile p, {bool timed = false}) =>
          [for (final i in all) if (!SettingsHubCatalog.fitsIndustry(i.code, p, timed: timed)) i.code];
      expect(off(PosSellProfile.retail), ['tableRules', 'floor', 'bidaLight']);
      expect(off(PosSellProfile.retail, timed: true), ['floor']);
      expect(off(PosSellProfile.restaurant), ['bidaLight']);
      expect(off(PosSellProfile.restaurant, timed: true), isEmpty);
      expect(off(PosSellProfile.roomHourly), isEmpty);
    });

    test('Tên quyền trên màn Phân quyền trùng tên mục trong Thiết lập SBOX', () {
      // Một quyền mở nhiều mục thì tên quyền gọi chung các mục đó, không so ở đây.
      final byModule = <String, List<String>>{};
      for (final i in all) {
        if (i.moduleCode case final m?) byModule.putIfAbsent(m, () => []).add(i.label);
      }
      const other = {
        // Tên quyền nói rõ hơn vì cùng một mục «Máy in» có hai quyền (trên máy này / cloud).
        'PosPrinters',
        // Quyền này còn dùng cho màn khác ngoài mục thiết lập.
        'PosCustomers', 'Leave', 'Notification', 'NotificationSettings', 'WorkSchedule',
      };
      for (final MapEntry(key: m, value: labels) in byModule.entries) {
        if (labels.length > 1 || other.contains(m)) continue;
        expect(PermissionModuleLabels.resolve(m).toLowerCase(), contains(labels.single.toLowerCase()), reason: m);
      }
    });
  });

  group('Cửa hàng đã tự xếp / ẩn mục từ bản trước', () {
    // Thứ tự cũ: chưa có các mục tách ra từ «Ngành hàng & cách bán».
    final old = [
      for (final i in all)
        if (i.index <= 37) i.index,
    ];

    test('Mục mới đứng đúng chỗ trong nhóm, không dồn xuống cuối', () {
      final order = SettingsHubCatalog.mergedOrder(old, all);
      expect(order.toSet(), all.map((i) => i.index).toSet());
      expect(order.length, order.toSet().length);
      List<String> inGroup(String g) =>
          [for (final x in order) if (SettingsHubCatalog.byIndex(x)!.groupTitle == g) SettingsHubCatalog.byIndex(x)!.code];
      for (final g in SettingsHubCatalog.groups) {
        expect(inGroup(g.title), [for (final i in all) if (i.groupTitle == g.title) i.code], reason: g.title);
      }
    });

    test('Thứ tự riêng được giữ, mục mới theo sau mục liền trước nó', () {
      // Cửa hàng đưa «Kiểm soát hủy / trả» lên trước «Sơ đồ bàn».
      final mine = [id('cancelControl'), id('floor'), id('qrOrder')];
      final sell = [for (final i in all) if (i.groupTitle == SettingsHubCatalog.gSell) i];
      final order = SettingsHubCatalog.mergedOrder(mine, sell);
      expect(order.indexOf(id('cancelControl')), lessThan(order.indexOf(id('floor'))));
      expect(order.indexOf(id('floor')), lessThan(order.indexOf(id('qrOrder'))));
      // «Hoa hồng & gói buổi» đứng ngay sau «Kiểm soát hủy / trả» trong danh mục.
      expect(order.indexOf(id('staffSale')), order.indexOf(id('cancelControl')) + 1);
    });

    test('Đã ẩn «Ngành hàng & cách bán» thì các trang tách ra cũng ẩn cho tới khi tự bật', () {
      final before = SettingsHubSidebarConfig(order: old, hidden: {id('industry')});
      final hidden = SettingsHubCatalog.hiddenFor(before);
      expect(hidden, containsAll([for (final i in all) if (i.splitFrom == id('industry')) i.index]));
      expect(hidden.length, greaterThan(3));
      // Lưu lại ở bản mới (thứ tự đã có mục mới) → theo đúng những gì vừa chọn.
      final after = SettingsHubSidebarConfig(order: SettingsHubCatalog.mergedOrder(old, all), hidden: {id('industry')});
      expect(SettingsHubCatalog.hiddenFor(after), {id('industry')});
    });

    testWidgets('Mục đang ẩn: cuối trang có nhắc, ô tìm vẫn ra và mở được', (t) async {
      _saved = SettingsHubSidebarConfig(order: SettingsHubCatalog.defaultOrder, hidden: {id('shipping'), id('bidaLight')});
      await _app(t, _phone, () async {
        expect(find.text('Đơn vị giao hàng'), findsNothing);
        final note = find.textContaining('Đang ẩn 2: ');
        await t.ensureVisible(note);
        await t.pump();
        expect(t.widget<Text>(note).data, allOf(contains('Đơn vị giao hàng'), contains('Đèn bàn bi-a')));
        expect(find.text('Hiện lại'), findsOneWidget);
        expect(await _find(t, 'ghn'), contains('Đơn vị giao hàng'));
        expect(find.textContaining('Đang ẩn · '), findsWidgets);
        await t.tap(find.text('Đơn vị giao hàng').first);
        await _wait(t);
        expect(SettingsHubScreen.activeSubPageTitle, 'Đơn vị giao hàng');
      });
    });

    testWidgets('Hộp sắp xếp: chia theo nhóm, kéo ra ngoài nhóm thì dừng ở mép nhóm', (t) async {
      SettingsHubSidebarConfig? out;
      await _app(t, _phone, () async {
        ReorderableListView list() => t.widget<ReorderableListView>(find.byType(ReorderableListView));
        // Dòng 0 là tên nhóm «Cửa hàng»; dòng 1 là mục đầu nhóm.
        expect(find.text('CỬA HÀNG'), findsOneWidget);
        final store = [for (final i in all) if (i.groupTitle == SettingsHubCatalog.gStore) i.index];
        list().onReorder!(1, 30);
        await t.pump();
        await t.tap(find.byType(Switch).first);
        await t.pump();
        await t.tap(find.text('Lưu'));
        await t.pump();
        expect(out!.order.take(store.length), [...store.skip(1), store.first]);
        expect(out!.order.skip(store.length), all.map((i) => i.index).skip(store.length));
        // Mục đứng đầu nhóm sau khi kéo là mục thứ hai cũ, vừa bị tắt.
        expect(out!.hidden, {store[1]});
      },
          home: Scaffold(
            body: SettingsHubSidebarConfigDialog(
              initialConfig: SettingsHubSidebarConfig.defaults(SettingsHubCatalog.defaultOrder),
              permittedItems: all,
              onSave: (c) async {
                out = c;
                return false;
              },
            ),
          ));
    });
  });

  group('Ô tìm', () {
    // Câu khách hay gõ → dòng phải nằm trong ba kết quả đầu.
    const asks = {
      'loa momo': 'Tự xác nhận qua loa MoMo',
      'loa thần tài': 'Tự xác nhận qua loa MoMo',
      'mã cửa hàng momo': 'Mã MoMo theo chi nhánh',
      'tingee': 'Tự báo có tiền (Tingee)',
      'số tài khoản': 'Tài khoản ngân hàng cửa hàng',
      'so lien': 'Số bản in (liên)',
      'in 2 liên': 'Số bản in (liên)',
      'may in bep': 'Thêm máy in LAN, Bluetooth, USB',
      'logo hóa đơn': 'Logo & con dấu',
      'vat': 'Thuế VAT & phụ thu',
      'phí ship': 'Phụ thu & phí giao hàng',
      'phụ thu': 'Thuế VAT & phụ thu',
      'tạm tính': 'Cho phép tạm tính',
      'mất mạng': 'Cho bán offline khi mất mạng',
      'mở khuya': 'Bán qua nửa đêm',
      'bán âm kho': 'Cho phép bán khi hết hàng / tồn âm',
      'mã cân': 'Đọc mã vạch cân điện tử',
      'nợ tối đa': 'Hạn mức nợ mặc định',
      'thẻ tập': 'Bán gói nhiều buổi',
      'giờ trả phòng': 'Nhận phòng / trả phòng',
      'số khách': 'Hỏi số khách khi mở bàn',
      'đổi mật khẩu': 'Đổi mật khẩu',
      'english': 'Ngôn ngữ',
      'quên mật khẩu': 'Đặt lại mật khẩu nhân viên',
      'giờ chốt ngày': 'Bán qua nửa đêm',
      'nguoi phu thuoc': 'Người phụ thuộc của nhân viên',
      'topping': 'Nhóm topping',
      'màn hình bếp': 'Màn hình bếp (KDS)',
      'tem trà sữa': 'Tem dán ly (trà sữa)',
      'màn hình khách': 'Màn hình phụ',
      'dữ liệu mẫu': 'Dữ liệu mẫu',
    };
    testWidgets('Gõ liền tay: chữ hiện ngay, ngừng gõ mới lọc, cột trái không dựng lại', (t) async {
      await _app(t, const Size(1366, 768), () async {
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
      });
    });

    testWidgets('Bật trình đọc màn hình: không có kết quả thì ô tìm vẫn là ô cũ, không bị gộp vào khung', (t) async {
      final handle = t.ensureSemantics();
      for (final size in const [_phone, Size(1366, 768)]) {
        await _app(t, size, () async {
          final field = find.byType(TextField).first;
          final before = t.getSemantics(field);
          for (final q in ['máy in', 'xyzabc', 'xyzabcd']) {
            await _find(t, q);
            final now = t.getSemantics(field);
            expect(now.id, before.id, reason: '«$q» ở khổ $size');
            expect(now.rect.height, lessThan(80), reason: '«$q» ở khổ $size');
            expect(now.value, q);
          }
        });
        await t.pumpWidget(const SizedBox());
      }
      handle.dispose();
    });

    testWidgets('Màn ngang: cuộn xuống cuối trang vẫn còn ô tìm', (t) async {
      await _app(t, const Size(1366, 768), () async {
        final field = find.byType(TextField).first;
        final y = t.getTopLeft(field).dy;
        // Nằm trong khung cuộn: ngoài việc trôi mất, bản web còn gỡ ô ra gắn lại lúc danh sách ngắn đi (khi bật trình
        // đọc màn hình), mất con trỏ và rơi mấy chữ đang gõ.
        await t.drag(find.text('Thông tin cửa hàng').last, const Offset(0, -900));
        await _wait(t);
        expect(t.getTopLeft(field).dy, y);
        expect(field.hitTestable(), findsOneWidget);
        expect(await _find(t, 'vat'), contains('Thuế VAT & phụ thu'));
      });
    });

    testWidgets('Gõ như khách hay nói là ra đúng dòng', (t) async {
      final miss = <String>[];
      await _app(t, _phone, () async {
        for (final MapEntry(key: q, value: want) in asks.entries) {
          final hits = await _find(t, q);
          if (!hits.take(3).contains(want)) miss.add('«$q» → $want, đang ra: ${hits.take(5).join(' | ')}');
        }
      });
      expect(miss, isEmpty, reason: miss.join('\n'));
    });

    testWidgets('Không có thì nói không có, xóa chữ là về danh sách', (t) async {
      await _app(t, _phone, () async {
        expect(await _find(t, 'xyzabc'), isEmpty);
        expect(find.text('Không tìm thấy thiết lập'), findsOneWidget);
        await t.tap(find.byIcon(Icons.close_rounded));
        await t.pump();
        expect(_rows(t), isNotEmpty);
      });
    });

    testWidgets('Không phải mục thiết lập: chỉ sang bài hướng dẫn, bấm là mở đúng bài', (t) async {
      const title = 'Bàn / phòng & đặt lịch';
      await _app(t, _phone, () async {
        expect(await _find(t, 'gộp bàn'), contains(title));
        expect(find.textContaining('Không có mục thiết lập này'), findsOneWidget);
        await t.tap(find.text(title));
        await _wait(t, 12);
        // Bài đã mở sẵn và nằm trong màn hình, khách khỏi dò trong danh sách mấy chục bài.
        final open = find.descendant(of: find.byType(LandingGuideScreen), matching: find.textContaining('Gộp bàn vào đây'));
        expect(open, findsWidgets);
        final head = find.descendant(of: find.byType(LandingGuideScreen), matching: find.text(title));
        expect(t.getTopLeft(head.first).dy, inInclusiveRange(kToolbarHeight, _phone.height / 2));
        // Quay lại: vẫn còn câu đang tìm.
        await t.binding.handlePopRoute();
        await _wait(t);
        expect(_rows(t), contains(title));
      });
    });

    testWidgets('Có mục thiết lập: hướng dẫn đứng sau, không quá ba bài', (t) async {
      await _app(t, _phone, () async {
        final hits = await _find(t, 'máy in');
        expect(hits.first, 'Máy in');
        final note = find.text('Cách làm trong Hướng dẫn sử dụng');
        expect(note, findsOneWidget);
        final y = t.getTopLeft(note).dy;
        final after = [
          for (final e in find.byType(Text).evaluate())
            if ((e.widget as Text).style?.fontSize == 14.5 && t.getTopLeft(find.byWidget(e.widget)).dy > y) e,
        ];
        expect(after.length, inInclusiveRange(1, 3));
      });
    });

    testWidgets('App SBOX POS trên iPhone không dẫn sang bài hướng dẫn chung (App Store 2.3.1)', (t) async {
      Future<void> package(String id) {
        PackageInfo.setMockInitialValues(appName: 'SBOX', packageName: id, version: '1', buildNumber: '1', buildSignature: '');
        return SboxAppVariant.bootstrap();
      }

      await package(SboxAppVariant.iosPosBundleId);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(SboxAppVariant.iosPosApp, isTrue);
      await _app(t, _phone, () async {
        for (final q in ['máy in', 'gộp bàn', 'xyzabc']) {
          await _find(t, q);
          expect(find.textContaining('Hướng dẫn sử dụng'), findsNothing, reason: q);
        }
      });
      debugDefaultTargetPlatformOverride = null;
      await package('');
    });

    testWidgets('Ngành bán lẻ: mục bàn / phòng gập lại nhưng vẫn mở ra xem được', (t) async {
      PosSellSettingsHelper.lastProfile = PosSellProfile.retail;
      await _app(t, _phone, () async {
        final toggle = find.textContaining('Chưa dùng với ngành');
        await t.ensureVisible(toggle.first);
        await t.pump();
        expect(find.text('Sơ đồ bàn / ghế / phòng'), findsNothing);
        expect(t.widget<Text>(toggle.first).data, endsWith('(3)'));
        await t.tap(toggle.first);
        await t.pump();
        expect(find.text('Sơ đồ bàn / ghế / phòng'), findsOneWidget);
        expect(find.text('Bàn, phòng & tính giờ'), findsOneWidget);
      });
    });

    testWidgets('Ô «Tìm chức năng»: chưa gõ chỉ có màn, gõ mới ra từng thiết lập, xếp sau màn trùng tên', (t) async {
      final items = [
        SboxCommandItem(label: 'Bán gói nhiều buổi', detail: true, onSelect: () {}),
        SboxCommandItem(label: 'Bán hàng', onSelect: () {}),
      ];
      await t.pumpWidget(MaterialApp(
        home: Builder(builder: (c) => TextButton(onPressed: () => SboxCommandPalette.show(c, items), child: const Text('mở'))),
      ));
      await t.tap(find.text('mở'));
      await t.pumpAndSettle();
      expect(find.text('Bán hàng'), findsOneWidget);
      expect(find.text('Bán gói nhiều buổi'), findsNothing);
      await t.enterText(find.byType(TextField), 'ban');
      await t.pump();
      expect(t.getTopLeft(find.text('Bán hàng')).dy, lessThan(t.getTopLeft(find.text('Bán gói nhiều buổi')).dy));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
    });
  });

  // 360: điện thoại nhỏ · 800: máy tính bảng dọc, C20 · 1366: máy bán hàng, trình duyệt.
  // Tiếng Anh dài hơn tiếng Việt: thử thêm ở cỡ hẹp nhất.
  for (final (size, lang) in const [(Size(360, 740), 'vi'), (Size(360, 740), 'en'), (Size(800, 1280), 'vi'), (Size(1366, 768), 'vi')]) {
    testWidgets('Không trang nào tràn khung — bề ngang ${size.width.toInt()}${lang == 'vi' ? '' : ', tiếng Anh'}', (t) async {
      settingsHubHrmPage = hrmSettingsHubPage;
      addTearDown(() => settingsHubHrmPage = null);
      addTearDown(() => trUseLanguage('vi'));
      SharedPreferences.setMockInitialValues({'languageCode': lang});
      await t.runAsync(() => trUseLanguage(lang));
      final over = <String>{};
      var page = '';
      await _app(t, size, () async {
        final old = FlutterError.onError;
        FlutterError.onError = (d) {
          over.add('$page: ${d.exceptionAsString().split('\n').first}');
        };
        for (final i in all) {
          // Trang này dò thiết bị thật trong mạng, để lại hẹn giờ sau khi đóng.
          if (i.code == 'gateway') continue;
          page = i.label;
          SettingsHubScreen.openCode(i.code);
          await _wait(t, 4);
        }
        FlutterError.onError = old;
      });
      expect(over, isEmpty, reason: over.join('\n'));
    });
  }

  group('Quay lại', () {
    testWidgets('Bấm dòng dẫn trong trang rồi quay lại: về trang vừa rời, hết mới về tổng quan', (t) async {
      await _app(t, _phone, () async {
        SettingsHubScreen.openCode('industry');
        await _wait(t);
        expect(SettingsHubScreen.activeSubPageTitle, 'Ngành hàng');
        final link = find.descendant(of: find.byType(SettingsItemLink), matching: find.text('Bàn, phòng & tính giờ'));
        await t.ensureVisible(link);
        await t.pump();
        await t.tap(link);
        await _wait(t);
        expect(SettingsHubScreen.activeSubPageTitle, 'Bàn, phòng & tính giờ');
        SettingsHubScreen.internalBackCallback!();
        await _wait(t);
        expect(SettingsHubScreen.activeSubPageTitle, 'Ngành hàng');
        SettingsHubScreen.internalBackCallback!();
        await _wait(t);
        expect(SettingsHubScreen.activeSubPageTitle, isNull);
        expect(SettingsHubScreen.internalBackCallback, isNull);
      });
    });

    // «In tem nhãn» từng mở ra không có tiêu đề lẫn nút quay lại: màn đó vốn chỉ nằm trong khung trang chủ.
    for (final l in SettingsHubCatalog.links.where((l) => l.navModule == null)) {
      testWidgets('«${l.label}» mở từ Thiết lập SBOX có nút quay lại về tổng quan', (t) async {
        await _app(t, _phone, () async {
          final card = find.text(l.label);
          await t.scrollUntilVisible(card, 300, scrollable: find.byType(Scrollable).first);
          await t.ensureVisible(card);
          await t.pump();
          await t.tap(card);
          await _wait(t);
          expect(find.byType(SettingsHubScreen), findsNothing, reason: 'chưa mở ${l.label}');
          if (l.code != 'kds') expect(find.text(l.label), findsWidgets, reason: 'thiếu tiêu đề');
          final back = find.byWidgetPredicate((w) => w is BackButton || (w is Tooltip && w.message == 'Quay lại'));
          expect(back, findsWidgets, reason: 'thiếu nút quay lại');
          await t.tap(back.first);
          await _wait(t);
          expect(find.byType(SettingsHubScreen), findsOneWidget);
        });
      });
    }

    testWidgets('Mở đè từ màn khác: quay lại đóng hẳn, trả nút quay lại cho trang bên dưới', (t) async {
      await _app(t, _phone, () async {
        SettingsHubScreen.openCode('taxFees');
        await _wait(t);
        final under = SettingsHubScreen.internalBackCallback;
        expect(under, isNotNull);
        SettingsHubScreen.push(t.element(find.byType(SettingsHubScreen)), 'cashShift');
        await _wait(t);
        expect(SettingsHubScreen.activeSubPageTitle, 'Ca thu ngân & ngày bán');
        await t.tap(find.byTooltip('Quay lại').last);
        await _wait(t);
        expect(find.byType(SettingsHubScreen), findsOneWidget);
        expect(SettingsHubScreen.activeSubPageTitle, 'Thuế VAT & phụ thu');
        expect(SettingsHubScreen.internalBackCallback, under);
      });
    });
  });
}
