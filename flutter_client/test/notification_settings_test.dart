import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/notification_rules.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/notification_settings_screen.dart';
import 'package:zkteco_flutter_client/screens/notifications/notification_rules_screen.dart';
import 'package:zkteco_flutter_client/services/notification_preferences_cache.dart';
import 'package:zkteco_flutter_client/widgets/notifications/pos_owner_alerts_card.dart';
import 'package:zkteco_flutter_client/widgets/notifications/push_settings_card.dart';

/// Thiết lập thông báo: của chính mình, của nhân viên (chủ đặt), cảnh báo cho chủ. Đặt SBOX_SHOT_DIR để lưu ảnh duyệt.
Future<void> _loadFonts() async {
  final fl = FontLoader('BeVietnamPro');
  for (final f in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    fl.addFont(Future.value(ByteData.view(File('assets/fonts/BeVietnamPro-$f.ttf').readAsBytesSync().buffer)));
  }
  await fl.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (root != null && icons.existsSync()) {
    await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(icons.readAsBytesSync().buffer)))).load();
  }
}

/// Máy chủ giả: [on] trả lời theo «PHƯƠNG THỨC /đường/dẫn», null = lỗi. Ghi lại mọi lần ghi (PUT, DELETE).
class _Server {
  _Server(this.on);
  final Object? Function(String call, Uri uri, Map<String, dynamic> body) on;
  final writes = <(String, Uri, Map<String, dynamic>)>[];

  late final client = MockClient((req) async {
    final body = req.body.isEmpty ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(req.body) as Map);
    if (req.method != 'GET') writes.add((req.method, req.url, body));
    final data = on('${req.method} ${req.url.path}', req.url, body);
    return http.Response(
      jsonEncode(data == null ? {'isSuccess': false, 'message': 'Máy chủ từ chối'} : {'isSuccess': true, 'data': data}),
      data == null ? 400 : 200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

final _shot = GlobalKey();

/// Dựng [home], chạy [act] rồi chụp (nếu có SBOX_SHOT_DIR). [act] bấm / kiểm trong lúc máy chủ giả còn trả lời.
Future<void> _run(WidgetTester t, _Server server, Widget home, String name,
    {Size size = const Size(390, 844), Future<void> Function()? act}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await http.runWithClient(() async {
    await t.pumpWidget(RepaintBoundary(
      key: _shot,
      child: MaterialApp(debugShowCheckedModeBanner: false, theme: ThemeProvider().lightTheme, home: Scaffold(body: home)),
    ));
    await _settle(t);
    await act?.call();
    expect(t.takeException(), isNull);
    await _capture(t, name);
    // Gỡ màn trong vùng máy chủ giả: hẹn giờ lưu còn lại (nếu có) chạy hết ở đây.
    await t.pumpWidget(const SizedBox());
    await _settle(t);
  }, () => server.client);
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await t.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await _settle(t);
}

Future<void> _capture(WidgetTester t, String name) async {
  final dir = Platform.environment['SBOX_SHOT_DIR'];
  if (dir == null) return;
  await t.runAsync(() async {
    final img = await (_shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage(pixelRatio: 2);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
  });
}

/// Công tắc cùng thẻ hàng với nhãn [label].
Finder _switchOf(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => w.runtimeType.toString() == 'SettingsTile')),
      matching: find.byType(Switch),
    );

bool _isOn(WidgetTester t, String label) => t.widget<Switch>(_switchOf(label)).value;

Map<String, Object?> _pref(String code, String name, int order, {bool on = true, bool locked = false}) => {
      'categoryCode': code, 'categoryDisplayName': name, 'categoryDescription': '', 'displayOrder': order, //
      'isEnabled': on, 'lockedOff': locked,
    };

List<Map<String, Object?>> _prefs() => [
      _pref('attendance', 'Chấm công', 1),
      _pref('mobile_attendance', 'Chấm công điện thoại', 2),
      _pref('leave', 'Nghỉ phép', 3, on: false),
      _pref('pos_table', 'Đơn khách đặt và phục vụ bàn', 10),
      _pref('pos_sale', 'Đơn bán vừa thu tiền', 11, locked: true),
      _pref('pos_stock', 'Kho hàng', 12),
      _pref('pos_alert', 'Cảnh báo bán hàng', 13),
      _pref('system', 'Hệ thống', 20),
    ];

/// Máy chủ giả của phần tự đặt: nhớ giá trị như máy chủ thật.
_Server _prefServer(List<Map<String, Object?>> rows, {bool Function()? fail}) => _Server((call, uri, body) {
      if (!call.endsWith('/api/notification-preferences')) return null;
      if (call.startsWith('PUT')) {
        if (fail?.call() ?? false) return null;
        for (final p in body['preferences'] as List) {
          rows.firstWhere((r) => r['categoryCode'] == p['categoryCode'])['isEnabled'] = p['isEnabled'];
        }
      }
      return rows;
    });

const _a = 'a0000000-0000-0000-0000-000000000001';
const _b = 'b0000000-0000-0000-0000-000000000002';

Map<String, dynamic> _rules([List<Map<String, Object?>> rules = const []]) => {
      'branches': [
        {'id': _a, 'name': 'Cầu Giấy', 'isHeadquarter': true},
        {'id': _b, 'name': 'Hà Đông', 'isHeadquarter': false},
      ],
      'roles': [
        {'key': 'Manager', 'name': 'Quản lý'},
        {'key': 'Cashier', 'name': 'Thu ngân'},
        {'key': 'Waiter', 'name': 'Phục vụ'},
      ],
      'people': [
        {'id': 'u1', 'name': 'Đặng Ngọc Lan', 'roleKey': 'Manager', 'branchId': _a},
        {'id': 'u2', 'name': 'Lê Văn Hùng', 'roleKey': 'Manager', 'branchId': _b},
        {'id': 'u3', 'name': 'Phạm Thu Hà', 'roleKey': 'Cashier', 'branchId': _a},
        {'id': 'u4', 'name': 'Võ Minh Tuấn', 'roleKey': 'Cashier', 'branchId': _b},
        {'id': 'u5', 'name': 'Nguyễn An', 'roleKey': 'Waiter', 'branchId': null},
      ],
      'topics': [
        {'code': 'pos_sale', 'name': 'Đơn bán vừa thu tiền', 'description': 'Mỗi hóa đơn vừa thu tiền xong', 'order': 11},
        {'code': 'leave', 'name': 'Nghỉ phép', 'description': '', 'order': 3},
        {'code': 'attendance', 'name': 'Chấm công', 'description': '', 'order': 1},
      ],
      'rules': rules,
    };

Map<String, Object?> _rule(String code, bool on, {String? role, String? user, String? branch}) =>
    {'branchId': branch, 'role': role, 'userId': user, 'category': code, 'enabled': on};

void main() {
  setUpAll(_loadFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationPreferencesCache.instance.clear();
  });

  group('Quy tắc của chủ', () {
    const lan = NotifTarget.person('u1', 'Manager');
    const manager = NotifTarget.role('Manager');
    const all = NotifTarget.everyone();

    test('cụ thể hơn thì thắng, phần riêng của chi nhánh thắng phần chung', () {
      final steps = [
        _rule('leave', false, role: '*'),
        _rule('leave', true, role: '*', branch: _a),
        _rule('leave', false, role: 'manager'), // máy chủ có thể trả khác hoa thường
        _rule('leave', true, role: 'Manager', branch: _a),
        _rule('leave', false, user: 'u1'),
        _rule('leave', true, user: 'u1', branch: _a),
      ];
      for (var n = 1; n <= steps.length; n++) {
        final b = NotificationRuleBook.fromJson(_rules(steps.sublist(0, n)));
        expect(b.isOn(lan, _a, 'leave'), n.isEven, reason: 'chi nhánh A, $n quy tắc');
        expect(b.isOn(lan, _b, 'leave'), isFalse, reason: 'chi nhánh B chỉ theo phần mọi chi nhánh, $n quy tắc');
      }
      expect(NotificationRuleBook.fromJson(_rules()).isOn(lan, _a, 'leave'), isTrue, reason: 'chưa đặt = nhận');
    });

    test('đặt trùng mức chung thì bỏ phần riêng', () {
      var b = NotificationRuleBook.fromJson(_rules([_rule('leave', false, role: '*')]));
      b = b.withValues(manager, null, {'leave': true});
      expect(b.own(manager, null, 'leave'), isTrue);
      expect(b.isOn(lan, null, 'leave'), isTrue, reason: 'người theo vai trò');
      b = b.withValues(manager, null, {'leave': false});
      expect(b.own(manager, null, 'leave'), isNull);
      b = b.withValues(all, null, {'leave': true});
      expect(b.own(all, null, 'leave'), isNull, reason: 'mức rộng nhất: bật là mặc định, không cần lưu');
    });
  });

  test('Bộ nhớ đệm: tắt «Chấm công điện thoại» không chặn popup chấm công tại máy', () {
    final cache = NotificationPreferencesCache.instance;
    bool on() => cache.isCategoryEnabled(categoryCode: 'attendance');
    cache.applyFromPreferenceList([_pref('attendance', '', 1), _pref('mobile_attendance', '', 2, on: false)]);
    expect(on(), isTrue);
    cache.applyFromPreferenceList([_pref('attendance', '', 1, on: false), _pref('mobile_attendance', '', 2, on: false)]);
    expect(on(), isFalse);
  });

  group('Màn Thông báo', () {
    testWidgets('4 công tắc bán hàng, loại chủ đã tắt thì khóa, chỉ gửi loại vừa đổi', (t) async {
      final server = _prefServer(_prefs());
      await _run(t, server, const NotificationSettingsScreen(showPushCard: false), 'settings_mobile',
          size: const Size(390, 1500), act: () async {
        for (final name in ['Đơn khách đặt và phục vụ bàn', 'Đơn bán vừa thu tiền', 'Kho hàng', 'Cảnh báo bán hàng']) {
          expect(find.text(name), findsOneWidget);
        }
        expect(find.textContaining('Đang nhận 6/8'), findsOneWidget); // nghỉ phép tự tắt, đơn vừa thu bị chủ tắt
        expect(find.text('Chủ cửa hàng đã tắt loại này cho bạn'), findsOneWidget);
        final locked = t.widget<Switch>(_switchOf('Đơn bán vừa thu tiền'));
        expect((locked.value, locked.onChanged), (false, null));

        await _tap(t, _switchOf('Kho hàng'));
        expect(server.writes.single.$2.query, 'split=true');
        expect(server.writes.single.$3['preferences'], [
          {'categoryCode': 'pos_stock', 'isEnabled': false},
        ]);
      });
    });

    testWidgets('tắt cả nhóm không đụng lựa chọn của loại bị khóa', (t) async {
      final server = _prefServer(_prefs());
      await _run(t, server, const NotificationSettingsScreen(showPushCard: false), 'settings_group_off',
          size: const Size(390, 1500), act: () async {
        final group = find.ancestor(of: find.text('Bán hàng'), matching: find.byType(Row)).first;
        await _tap(t, find.descendant(of: group, matching: find.byType(Switch)));
        expect([for (final p in server.writes.single.$3['preferences'] as List) p['categoryCode']],
            ['pos_table', 'pos_stock', 'pos_alert']);
      });
    });

    testWidgets('chạm vào chữ cũng gạt công tắc, loại bị khóa thì không', (t) async {
      final server = _prefServer(_prefs());
      await _run(t, server, const NotificationSettingsScreen(showPushCard: false), 'settings_tap_label',
          size: const Size(390, 1500), act: () async {
        await _tap(t, find.text('Đơn bán vừa thu tiền')); // chủ đã tắt
        expect(server.writes, isEmpty);
        await _tap(t, find.text('Kho hàng'));
        expect(server.writes.single.$3['preferences'], [
          {'categoryCode': 'pos_stock', 'isEnabled': false},
        ]);
        expect(_isOn(t, 'Kho hàng'), isFalse);
      });
    });

    testWidgets('trình đọc màn hình đọc công tắc kèm nhãn', (t) async {
      final handle = t.ensureSemantics();
      await _run(t, _prefServer(_prefs()), const NotificationSettingsScreen(showPushCard: false), 'settings_semantics',
          size: const Size(390, 1500), act: () async {
        expect(t.getSemantics(_switchOf('Kho hàng')), isSemantics(label: 'Kho hàng', isToggled: true, hasTapAction: true));
      });
      handle.dispose();
    });

    testWidgets('lưu hỏng thì công tắc trở về như cũ', (t) async {
      final server = _prefServer(_prefs(), fail: () => true);
      await _run(t, server, const NotificationSettingsScreen(showPushCard: false), 'settings_failed',
          size: const Size(390, 1500), act: () async {
        await _tap(t, _switchOf('Kho hàng'));
        expect(server.writes, hasLength(1));
        expect(_isOn(t, 'Kho hàng'), isTrue);
      });
    });

    testWidgets('gói chỉ đẩy vài loại thì nói rõ loại nào', (t) async {
      final server = _Server((call, uri, body) => {
            'pushEnabled': true, 'quietEnabled': false, 'quietStart': '22:00', 'quietEnd': '06:00', 'allowUrgentInQuiet': true, //
            'activeDevices': 1, 'inQuietNow': false, 'storeAllowsPush': true, 'pushOnly': ['Bán hàng', 'Hệ thống'],
          });
      await _run(t, server, const SingleChildScrollView(child: PushSettingsCard()), 'push_plan', act: () async {
        expect(find.textContaining('chỉ đẩy lên điện thoại: Bán hàng, Hệ thống'), findsOneWidget);
      });
    });
  });

  group('Ai nhận thông báo gì', () {
    /// Máy chủ giả áp quy tắc như máy chủ thật: chỉ giữ phần khác mức chung.
    _Server ruleServer({bool Function()? fail}) {
      var rules = <Map<String, Object?>>[_rule('attendance', false, role: 'Cashier')];
      return _Server((call, uri, body) {
        if (!call.endsWith('/api/notification-center/rules')) return null;
        if (call.startsWith('PUT')) {
          if (fail?.call() ?? false) return null;
          final values = Map<String, bool>.from(body['values'] as Map);
          final (role, user, branch) = (body['role'] as String?, body['userId'] as String?, body['branchId'] as String?);
          final target = user == null ? NotifTarget.role(role!) : NotifTarget.person(user, 'Cashier');
          final before = NotificationRuleBook.fromJson(_rules(rules));
          rules = [
            for (final r in rules)
              if (!(r['branchId'] == branch && r['role'] == role && r['userId'] == user && values.containsKey(r['category']))) r,
            for (final v in values.entries)
              if (v.value != before.inherited(target, branch, v.key)) _rule(v.key, v.value, role: role, user: user, branch: branch),
          ];
        }
        return _rules(rules);
      });
    }

    testWidgets('chọn chi nhánh, tắt một loại cho một vai trò, rồi bỏ đặt riêng', (t) async {
      final server = ruleServer();
      await _run(t, server, const NotificationRulesScreen(), 'rules_branch', size: const Size(390, 1100), act: () async {
        await _capture(t, 'rules_list');
        expect(find.text('Tắt 1 loại'), findsNWidgets(3)); // Thu ngân và 2 người thu ngân
        await _tap(t, find.text('Hà Đông'));
        expect(find.textContaining('Đang đặt riêng cho Hà Đông'), findsOneWidget);
        await _tap(t, find.text('Quản lý').first);
        expect(find.textContaining('Chỉ ở Hà Đông'), findsOneWidget);
        await _tap(t, _switchOf('Đơn bán vừa thu tiền'));
        expect(server.writes.single.$3, {
          'branchId': _b, 'role': 'Manager', 'userId': null, 'values': {'pos_sale': false}, //
        });
        expect(_isOn(t, 'Đơn bán vừa thu tiền'), isFalse);
        expect(find.textContaining('Đặt riêng — mức chung đang bật'), findsOneWidget);
        await _capture(t, 'rules_switches');

        await _tap(t, find.text('Bỏ đặt riêng'));
        expect(server.writes.last.$3['values'], {'pos_sale': true});
        expect(find.text('Bỏ đặt riêng'), findsNothing);
      });
    });

    testWidgets('xem «Mọi chi nhánh» vẫn thấy chi nhánh nào đang khác', (t) async {
      final server = ruleServer();
      await _run(t, server, const NotificationRulesScreen(), 'rules_differ', size: const Size(390, 1100), act: () async {
        await _tap(t, find.text('Hà Đông'));
        await _tap(t, find.text('Quản lý').first);
        await _tap(t, _switchOf('Đơn bán vừa thu tiền'));
        await t.pageBack();
        await t.pumpAndSettle();
        expect(find.text('Có chi nhánh đặt khác'), findsNothing); // đang xem riêng Hà Đông
        await _tap(t, find.text('Mọi chi nhánh'));
        expect(find.text('Có chi nhánh đặt khác'), findsWidgets);
        await _tap(t, find.text('Quản lý').first);
        expect(_isOn(t, 'Đơn bán vừa thu tiền'), isTrue);
        expect(find.textContaining('Đang tắt ở Hà Đông'), findsOneWidget);
        await _capture(t, 'rules_differ');
      });
    });

    testWidgets('một nhân viên: theo vai trò, đặt riêng thì gửi đúng người', (t) async {
      final server = ruleServer();
      await _run(t, server, const NotificationRulesScreen(), 'rules_person', size: const Size(1100, 1000), act: () async {
        await _tap(t, find.text('Phạm Thu Hà'));
        expect(_isOn(t, 'Chấm công'), isFalse, reason: 'theo vai trò Thu ngân');
        expect(find.text('Bỏ đặt riêng'), findsNothing);
        await _tap(t, _switchOf('Chấm công'));
        expect(server.writes.single.$3, {
          'branchId': null, 'role': null, 'userId': 'u3', 'values': {'attendance': true}, //
        });
        expect(_isOn(t, 'Chấm công'), isTrue);
        expect(find.textContaining('Đặt riêng — mức chung đang tắt'), findsOneWidget);
      });
    });

    testWidgets('xem một chi nhánh: đếm người của chi nhánh đó, ô đang chọn nằm trọn trong hàng', (t) async {
      final server = ruleServer();
      await _run(t, server, const NotificationRulesScreen(), 'rules_count', size: const Size(300, 1100), act: () async {
        expect(find.text('5 người'), findsOneWidget);
        expect(find.text('2 người'), findsNWidgets(2)); // Quản lý, Thu ngân
        final chip = find.widgetWithText(ChoiceChip, 'Hà Đông');
        expect(t.getRect(chip).right, greaterThan(300), reason: 'máy hẹp: ô cuối lấp ló ở mép');
        await t.tapAt(t.getRect(chip).topLeft + const Offset(8, 20));
        await _settle(t);
        expect(t.getRect(chip).right, lessThanOrEqualTo(300));
        // Hà Đông: quản lý, thu ngân và người chưa gắn chi nhánh.
        expect(find.text('3 người'), findsOneWidget);
        expect(find.text('1 người'), findsNWidgets(3));
      });
    });

    testWidgets('lưu hỏng thì tải lại đúng như máy chủ đang lưu', (t) async {
      final server = ruleServer(fail: () => true);
      await _run(t, server, const NotificationRulesScreen(), 'rules_failed', act: () async {
        await _tap(t, find.text('Mọi nhân viên'));
        await _tap(t, _switchOf('Nghỉ phép'));
        expect(server.writes, hasLength(1));
        expect(_isOn(t, 'Nghỉ phép'), isTrue);
      });
    });
  });

  group('Cảnh báo cho chủ', () {
    /// Phần chung + phần riêng của từng chi nhánh, như máy chủ.
    _Server alertServer({bool canEdit = true}) {
      final saved = <String?, Map<String, dynamic>>{
        null: {
          'cancelPaid': true, 'kitchenVoid': true, 'bigDiscount': true, 'discountPercent': 30, 'discountAmount': 500000, //
          'shiftDiff': true, 'shiftDiffAmount': 50000,
        },
      };
      return _Server((call, uri, body) {
        if (!call.endsWith('/api/pos/owner-alerts')) return null;
        final branch = uri.queryParameters['branchId'];
        if (call.startsWith('PUT')) saved[branch] = body;
        if (call.startsWith('DELETE')) saved.remove(branch);
        return {
          ...(saved[branch] ?? saved[null]!),
          'canEdit': canEdit,
          'branchId': branch,
          'inherited': branch != null && !saved.containsKey(branch),
          'branches': [
            {'id': _a, 'name': 'Cầu Giấy', 'own': saved.containsKey(_a)},
            {'id': _b, 'name': 'Hà Đông', 'own': saved.containsKey(_b)},
          ],
        };
      });
    }

    testWidgets('đặt riêng một chi nhánh rồi quay về phần chung', (t) async {
      final server = alertServer();
      await _run(t, server, const SingleChildScrollView(child: PosOwnerAlertsCard()), 'alerts_branch', act: () async {
        await _tap(t, find.text('Hà Đông'));
        expect(find.textContaining('Đang theo phần «Mọi chi nhánh»'), findsOneWidget);
        await _tap(t, _switchOf('Hủy đơn đã thu tiền'));
        final (method, uri, body) = server.writes.single;
        expect((method, uri.query, body['cancelPaid']), ('PUT', 'branchId=$_b', false));
        expect(body.keys, isNot(contains('branches')));
        expect(find.text('Chi nhánh này đang đặt riêng'), findsOneWidget);
        await _capture(t, 'alerts_own');

        await _tap(t, find.text('Mọi chi nhánh'));
        expect(_isOn(t, 'Hủy đơn đã thu tiền'), isTrue, reason: 'phần chung không đổi');
        await _tap(t, find.text('Hà Đông'));
        await _tap(t, find.text('Bỏ đặt riêng'));
        expect(server.writes.last.$1, 'DELETE');
        expect(_isOn(t, 'Hủy đơn đã thu tiền'), isTrue);
      });
    });

    testWidgets('không phải chủ: chỉ xem', (t) async {
      final server = alertServer(canEdit: false);
      await _run(t, server, const SingleChildScrollView(child: PosOwnerAlertsCard()), 'alerts_readonly', act: () async {
        expect(find.textContaining('Chỉ chủ cửa hàng đổi được'), findsOneWidget);
        expect(t.widgetList<Switch>(find.byType(Switch)).every((s) => s.onChanged == null), isTrue);
        expect(t.widgetList<TextField>(find.byType(TextField)).every((f) => f.enabled == false), isTrue);
      });
    });
  });
}
