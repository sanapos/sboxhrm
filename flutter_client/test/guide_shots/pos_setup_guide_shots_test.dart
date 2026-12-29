import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'guide_shot_kit.dart';
import 'pos_guide_common.dart';

/// Ảnh cho bước hướng dẫn «Thiết lập SBOX lần đầu cho POS» (id: pos_setup) — quán cà phê.

final sellSettings = {
  'id': 'ss1',
  'sellProfile': 'restaurant',
  'defaultSellMode': 'normal',
  'enableResources': true,
  'showFloorPlan': true,
  'allowProvisionalBill': true,
  'enableCashierShift': true,
  'loyaltyEnabled': true,
};

final _api = posGuideApi((req) {
  final p = req.url.path;
  if (p.endsWith('/api/pos/sell-settings')) return sellSettings;
  if (p.endsWith('/api/pos/commercial-profile')) {
    return {
      'companyName': 'Hộ kinh doanh Cà Phê Mộc',
      'taxCode': '0316789123',
      'address': '125 Nguyễn Trãi, P. Bến Thành, Q.1, TP.HCM',
      'phone': '0909 123 456',
      'bankAccountNumber': '0071000123456',
      'bankName': 'Vietcombank',
      'bankAccountHolder': 'NGUYEN VAN AN',
    };
  }
  if (p.endsWith('/api/pos/qr-order/tables')) {
    return {
      'storeName': 'Cà Phê Mộc',
      'storeAddress': '125 Nguyễn Trãi, P. Bến Thành, Q.1, TP.HCM',
      'storePhone': '0909 123 456',
      'tables': [],
    };
  }
  return null;
});

void main() {
  for (final (suffix, size) in [('', desktopSize), ('-mobile', mobileSize)]) {
    testWidgets('pos-setup-1$suffix: chọn ngành hàng', (t) async {
      await guideShot(
        t,
        name: 'pos-setup-1$suffix',
        screen: settingsHubPage('industry'),
        api: _api,
        crumbs: const ['Thiết lập SBOX', 'Ngành hàng'],
        size: size,
        marks: [
          GuideMark(1, [GuideMark.button(find.text('Nhà hàng / Cafe'))]),
        ],
      );
    });

    testWidgets('pos-setup-2$suffix: thông tin cửa hàng', (t) async {
      await guideShot(
        t,
        name: 'pos-setup-2$suffix',
        screen: settingsHubPage('store'),
        api: _api,
        crumbs: const ['Thiết lập SBOX', 'Thông tin cửa hàng'],
        size: size,
        // Thông tin in hóa đơn ở đầu trang; dòng «Thuế VAT khi bán» (dẫn sang Thuế VAT & phụ thu) cách xa
        // bên dưới, không chung một khung được → ảnh này đánh dấu ① thông tin cửa hàng ở đầu trang.
        act: (t) async => guideScrollTo(t, find.text('In trên hóa đơn bán hàng'), alignment: 0.05),
        marks: [
          GuideMark(1, [
            find.widgetWithText(TextField, 'Tên cửa hàng *'),
            find.widgetWithText(TextField, 'Số điện thoại').first,
          ]),
        ],
      );
    });
  }
}
