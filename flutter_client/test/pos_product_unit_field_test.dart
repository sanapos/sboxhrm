import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/models/pos_sell_industry.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_product_editor_page.dart';
import 'package:zkteco_flutter_client/services/api_service.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_settings_helper.dart';
import 'package:zkteco_flutter_client/utils/pos_unit_defaults.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_quick_add_barcode_sheet.dart';

import 'support/pos_screen_harness.dart';

/// Đơn vị của món mới: quán ăn điền sẵn «Phần» và chọn nhanh ngay trong form. Trước đây form quán ăn không có ô đơn vị mà món
/// nào cũng lưu «Cái».
void main() {
  setUpAll(loadPosFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PosSellSettingsHelper.lastProfile = null;
  });

  test('đơn vị điền sẵn theo ngành và loại hàng', () {
    for (final t in PosProductType.values) {
      expect(posDefaultUnitName(PosSellProfile.restaurant, t), t == PosProductType.material ? 'Cái' : 'Phần', reason: t.name);
      expect(posDefaultUnitName(PosSellProfile.retail, t), 'Cái');
      expect(posDefaultUnitName(null, t), 'Cái');
    }
    expect(posQuickUnitNames(PosSellProfile.restaurant, PosProductType.goods).take(3), ['Phần', 'Ly', 'Chai']);
    expect(posQuickUnitNames(PosSellProfile.restaurant, PosProductType.material).first, 'Kg');
    expect(posQuickUnitNames(PosSellProfile.salon, PosProductType.service).first, 'Lần');
    for (final p in PosSellProfile.values) {
      for (final t in PosProductType.values) {
        if (t != PosProductType.service || p == PosSellProfile.restaurant) {
          expect(posQuickUnitNames(p, t), contains(posDefaultUnitName(p, t)), reason: '${p.name} ${t.name}');
        }
      }
    }
  });

  test('dịch vụ tính giờ không lấy đơn vị điền sẵn', () {
    for (final u in ['Phần', 'Cái', 'Lần', '']) {
      expect(PosServiceBillingCalc.timedUnitName(PosServiceBillingMode.perHour, u), 'Giờ');
    }
    expect(PosServiceBillingCalc.timedUnitName(PosServiceBillingMode.perDay, 'Đêm'), 'Đêm');
  });

  Map<String, Object?> item(String name, {String unit = 'Cái', String type = 'Goods'}) => {
        'id': 'p1', 'productCode': 'HH00001', 'name': name, 'productType': type, 'baseUnitName': unit, 'basePrice': 25000,
        'costPrice': 0, 'onHandQty': 0, 'isDirectSale': true, 'isActive': true,
      };

  FakePosServer server(String profile, {Map<String, Object?>? existing}) => FakePosServer({
        '/sell-settings': (_) => {'id': 'ss1', 'sellProfile': profile, 'enableResources': profile != 'retail'},
        '/api/pos/products': (rq) => rq.method == 'POST' ? item('mới') : {'items': const [], 'total': 0},
        '/api/pos/products/quick': (_) => item('mới'),
        '/api/pos/products/p1': (_) => existing ?? item('mới'),
      });

  final unitBox = find.widgetWithText(TextField, 'Đơn vị tính');
  final baseUnitBox = find.widgetWithText(TextField, 'Tên đơn vị cơ bản *');
  final nameBox = find.byWidgetPredicate(
      (w) => w is TextField && const ['Tên hàng *', 'Tên dịch vụ *'].contains(w.decoration?.labelText));
  String textOf(Finder f) => (f.evaluate().single.widget as TextField).controller!.text;

  Future<void> tapText(WidgetTester t, String label, {Type? inside}) async {
    final f = inside == null ? find.text(label) : find.widgetWithText(inside, label);
    await t.ensureVisible(f.first);
    await settle(t, 3);
    await t.tap(f.first);
    await settle(t);
  }

  Future<void> save(WidgetTester t, String name) async {
    await t.enterText(nameBox, name);
    FocusManager.instance.primaryFocus?.unfocus();
    await settle(t);
    await t.tap(find.text('Lưu').hitTestable().last);
    await settle(t, 30);
  }

  for (final size in const [Size(1280, 900), Size(960, 540), Size(360, 740)]) {
    final tag = '${size.width.toInt()}×${size.height.toInt()}';
    testWidgets('quán ăn, món mới ($tag): điền sẵn «Phần», chạm «Ly» là đổi', (t) async {
      final sv = server('restaurant');
      await withPosScreen(t, sv, const Scaffold(body: PosProductEditorPage(productType: PosProductType.goods, embedded: true)),
          () async {
        expect(textOf(unitBox), 'Phần');
        expect(baseUnitBox, findsNothing);
        await shot(t, 'don-vi-mon-${size.width.toInt()}');
        await tapText(t, 'Ly', inside: ChoiceChip);
        expect(textOf(unitBox), 'Ly');
        await save(t, 'Cà phê đen');
        expect(sv.bodies('/api/pos/products').last['baseUnitName'], 'Ly');
      }, size: size);
    });
  }

  for (final (type, unit) in const [
    (PosProductType.goods, 'Phần'),
    (PosProductType.service, 'Phần'),
    (PosProductType.topping, 'Phần'),
    (PosProductType.material, 'Cái'),
  ]) {
    testWidgets('quán ăn, không đụng ô đơn vị: ${type.name} lưu «$unit»', (t) async {
      final sv = server('restaurant');
      await withPosScreen(t, sv, Scaffold(body: PosProductEditorPage(productType: type, embedded: true)), () async {
        expect(textOf(unitBox), unit);
        await shot(t, 'don-vi-${type.name}');
        await save(t, 'Món thử');
        expect(sv.bodies('/api/pos/products').last['baseUnitName'], unit);
      });
    });
  }

  for (final profile in const ['restaurant', 'salon']) {
    testWidgets('$profile, thẻ dịch vụ theo thời gian: đơn vị điền sẵn thành «Thẻ», đơn vị tự chọn thì giữ', (t) async {
      final sv = FakePosServer({
        '/sell-settings': (_) => {
              'id': 'ss1', 'sellProfile': profile,
              'extraJson': '{"productForm":{"sections":["serviceBilling"]}}',
            },
      });
      for (final own in const [false, true]) {
        await withPosScreen(t, sv,
            Scaffold(body: PosProductEditorPage(key: ValueKey(own), productType: PosProductType.service, embedded: true)), () async {
          if (own) await t.enterText(unitBox, 'Lượt');
          await tapText(t, 'Tính giờ / gói buổi');
          final card = find.byType(CheckboxListTile).last;
          await t.ensureVisible(card);
          await settle(t);
          await t.tap(card);
          await settle(t);
          expect(textOf(unitBox), own ? 'Lượt' : 'Thẻ');
        });
      }
    });
  }

  testWidgets('quán ăn, combo: có ô đơn vị «Phần»', (t) async {
    await withPosScreen(t, server('restaurant'),
        const Scaffold(body: PosProductEditorPage(productType: PosProductType.combo, embedded: true)), () async {
      expect(textOf(unitBox), 'Phần');
    });
  });

  testWidgets('món đã có đơn vị «Cái» giữ nguyên khi mở ra lưu lại', (t) async {
    final old = item('Bánh mì');
    final sv = server('restaurant', existing: old);
    await withPosScreen(t, sv,
        Scaffold(body: PosProductEditorPage(productType: PosProductType.goods, product: PosProduct.fromJson(old), embedded: true)),
        () async {
      expect(textOf(unitBox), 'Cái');
      await save(t, 'Bánh mì thịt');
      expect(sv.bodies('/api/pos/products/p1').last['baseUnitName'], 'Cái');
    });
  });

  testWidgets('bán lẻ: vẫn «Cái», ô đơn vị nằm trong mục đơn vị, không lặp hai ô', (t) async {
    final sv = server('retail');
    await withPosScreen(t, sv, const Scaffold(body: PosProductEditorPage(productType: PosProductType.goods, embedded: true)),
        () async {
      expect(unitBox, findsNothing);
      expect(textOf(baseUnitBox), 'Cái');
      await tapText(t, 'Hộp', inside: ChoiceChip);
      expect(textOf(baseUnitBox), 'Hộp');
      await save(t, 'Bút bi');
      expect(sv.bodies('/api/pos/products').last['baseUnitName'], 'Hộp');
    });
  });

  testWidgets('karaoke, dịch vụ tính giờ: không hỏi đơn vị', (t) async {
    final timed = {...item('Phòng hát', unit: 'Giờ', type: 'Service'), 'serviceBillingMode': 'PerHour'};
    await withPosScreen(t, server('roomHourly', existing: timed),
        Scaffold(body: PosProductEditorPage(productType: PosProductType.service, product: PosProduct.fromJson(timed), embedded: true)),
        () async {
      expect(nameBox, findsOneWidget);
      expect(unitBox, findsNothing);
      expect(baseUnitBox, findsNothing);
    });
  });

  testWidgets('app tự điền đơn vị thì đóng form không hỏi «chưa lưu»; người dùng đổi thì có hỏi', (t) async {
    var closed = 0;
    await withPosScreen(
        t,
        server('restaurant'),
        Scaffold(body: PosProductEditorPage(productType: PosProductType.goods, embedded: true, onClose: () => closed++)),
        () async {
      await t.tap(find.text('Bỏ qua').hitTestable().first);
      await settle(t);
      expect(closed, 1);
      await tapText(t, 'Ly', inside: ChoiceChip);
      await t.tap(find.text('Bỏ qua').hitTestable().first);
      await settle(t);
      expect(closed, 1);
      expect(find.byType(AlertDialog), findsOneWidget);
    });
  });

  testWidgets('thêm nhanh theo mã vạch: đơn vị theo ngành, hàng có sẵn đơn vị thì giữ', (t) async {
    PosSellSettingsHelper.lastProfile = PosSellProfile.restaurant;
    final box = find.widgetWithText(TextField, 'Đơn vị tính *');
    await withPosScreen(t, server('restaurant'), const Scaffold(body: SizedBox.expand()), () async {
      for (final (hint, unit) in const [
        (PosBarcodeHint(barcode: '893001'), 'Phần'),
        (PosBarcodeHint(barcode: '893002', name: 'Coca', unitName: 'Lon'), 'Lon'),
      ]) {
        showPosQuickAddByBarcode(t.element(find.byType(Scaffold).first), ApiService(), hint);
        await settle(t);
        expect(textOf(box), unit);
        await t.tap(find.text('Hàng hóa').hitTestable().first);
        await settle(t);
        await t.tap(find.text('Nguyên vật liệu').last);
        await settle(t);
        expect(textOf(box), unit == 'Phần' ? 'Cái' : unit, reason: 'đổi sang nguyên vật liệu');
        Navigator.of(t.element(box)).pop();
        await settle(t);
      }
    });
  });
}
