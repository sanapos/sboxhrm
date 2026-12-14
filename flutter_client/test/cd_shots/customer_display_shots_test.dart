// Ảnh màn hình phụ khách theo từng giai đoạn (làm lại 13/12/2026) — KHÔNG phải test CI.
// Dữ liệu dựng như pos_sell_screen._customerDisplayOrderState đẩy sang.
// Chạy: CD_SHOT_DIR=... flutter test test/cd_shots
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/l10n/app_localizations.dart';
import 'package:zkteco_flutter_client/models/customer_display_models.dart';
import 'package:zkteco_flutter_client/providers/theme_provider.dart';
import 'package:zkteco_flutter_client/screens/pos/pos_customer_display_screen.dart';
import 'package:zkteco_flutter_client/services/customer_display_sync.dart';
import 'package:zkteco_flutter_client/utils/pos_vietqr_helper.dart';

import '../guide_shots/guide_shot_kit.dart' show loadGuideFonts;

const _store = 'Cơm Gà Nam · CN Lê Lợi';

CustomerDisplayLine _l(String name, double qty, double price, {double disc = 0, String? unit, String? note}) =>
    CustomerDisplayLine(
      name: name,
      qty: qty,
      unitPrice: disc > 0 ? price - disc / qty : price,
      listUnitPrice: disc > 0 ? price : null,
      lineTotal: qty * price - disc,
      unitLabel: unit,
      note: note,
    );

final _lines = [
  _l('Cơm gà xối mỡ', 2, 55000, disc: 11000), // khuyến mãi dòng 10 %
  _l('Canh chua cá lóc', 1, 65000),
  _l('Trà đá', 4, 5000, unit: 'ly'),
  _l('Gà luộc lá chanh (nửa con)', 1, 160000, note: 'Ít cay'),
];
// Tạm tính 355k; KM dòng 11k; giảm đơn 20k → 324k; VAT 8 % = 25.920 → 349.920
const _subtotal = 355000.0;
const _lineDisc = 11000.0;
const _orderDiscount = 20000.0;
const _vat = 25920.0;
const _grand = 349920.0;

final _qrPayload = PosVietQrHelper.emvPayload(
  bankBin: '970422',
  accountNumber: '0123456789',
  amount: 200000,
  description: 'HD131220260012',
)!;

CustomerDisplayState _st(
  CustomerDisplayPhase phase, {
  List<CustomerDisplayLine>? lines,
  double subtotal = _subtotal,
  double lineDiscount = _lineDisc,
  double discount = _orderDiscount,
  double vat = _vat,
  double total = _grand,
  double? due,
  double? qrAmount,
  String? qrPayload,
  String? provider,
  bool received = false,
  List<CustomerDisplayPayment> payments = const [],
  double change = 0,
  double? got,
  int guests = 4,
}) =>
    CustomerDisplayState(
      mode: phase == CustomerDisplayPhase.idle ? CustomerDisplayMode.idle : CustomerDisplayMode.active,
      phaseRaw: phase.name,
      tableLabel: 'Tầng 1 · Bàn 05',
      areaName: 'Tầng 1',
      orderNo: 'HD131220260012',
      guestCount: guests,
      lines: lines ?? _lines,
      subtotal: subtotal,
      lineDiscount: lineDiscount,
      discount: discount,
      vatAmount: vat,
      total: total,
      dueAmount: due,
      qrAmount: qrAmount,
      qrPayload: qrPayload,
      qrProvider: provider,
      qrReceived: received,
      bankName: qrPayload == null ? null : 'MB Bank',
      accountName: qrPayload == null ? null : 'NGUYEN VAN NAM',
      accountNo: qrPayload == null ? null : '0123456789',
      transferNote: qrPayload == null ? null : 'HD131220260012',
      payments: payments,
      changeAmount: change,
      receivedAmount: got,
      holdSeconds: 8,
      storeName: _store,
    );

const _cash = CustomerDisplayPayment(label: 'Tiền mặt', amount: 149920);

/// Kịch bản → (trạng thái, chờ thêm để thấy lời cảm ơn).
final _scenarios = <String, (CustomerDisplayState, bool)>{
  '1-cho-khach': (const CustomerDisplayState(storeName: _store), false),
  '2-mo-ban': (_st(CustomerDisplayPhase.table, lines: const [], subtotal: 0, lineDiscount: 0, discount: 0, vat: 0, total: 0), false),
  '3-co-don-vat': (_st(CustomerDisplayPhase.order), false),
  '4-nhieu-mon': (
    _st(CustomerDisplayPhase.order,
        lines: [for (var i = 0; i < 4; i++) ..._lines],
        subtotal: _subtotal * 4,
        lineDiscount: _lineDisc * 4,
        vat: 0,
        total: _subtotal * 4 - _lineDisc * 4 - _orderDiscount),
    false
  ),
  '5-thanh-toan-tien-mat': (
    _st(CustomerDisplayPhase.checkout,
        due: _grand, payments: const [CustomerDisplayPayment(label: 'Tiền mặt', amount: 500000)], change: 150080),
    false
  ),
  // Trả 2 lần: 149.920 tiền mặt + 200.000 chuyển khoản → QR đúng 200.000.
  '6-qr-chia-2-lan': (
    _st(CustomerDisplayPhase.qr,
        due: _grand, qrAmount: 200000, qrPayload: _qrPayload, provider: 'tingee', payments: const [_cash]),
    false
  ),
  '7-qr-da-nhan': (
    _st(CustomerDisplayPhase.qr,
        due: _grand, qrAmount: 200000, qrPayload: _qrPayload, provider: 'tingee', received: true, payments: const [_cash]),
    false
  ),
  '8-ck-thieu': (_st(CustomerDisplayPhase.underpaid, due: _grand, qrAmount: _grand, got: 300000), false),
  '9-thanh-cong': (
    _st(CustomerDisplayPhase.paid,
        payments: const [_cash, CustomerDisplayPayment(label: 'Chuyển khoản', amount: 200000)]),
    false
  ),
  '10-cam-on': (_st(CustomerDisplayPhase.paid), true),
};

const _sizes = <String, Size>{
  '1024x600': Size(1024, 600),
  '1920x1080': Size(1920, 1080),
  'doc-800x1280': Size(800, 1280),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  var stamp = 1000;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadGuideFonts();
    // Hẹn giờ poll của singleton tạo ở vùng thật, không kẹt kiểm tra timer của testWidgets.
    await CustomerDisplaySync.instance.startListening();
  });

  for (final sz in _sizes.entries) {
    for (final sc in _scenarios.entries) {
      testWidgets('${sc.key} @ ${sz.key}', (t) async {
        await t.binding.setSurfaceSize(sz.value);
        t.view.physicalSize = sz.value;
        t.view.devicePixelRatio = 1;
        addTearDown(() {
          t.view.resetPhysicalSize();
          t.view.resetDevicePixelRatio();
        });
        stamp += 1000;
        final (state, waitThanks) = sc.value;
        CustomerDisplaySync.instance.applyRemoteStateJson(state.copyWith(updatedAtMs: stamp).encode());

        final key = GlobalKey();
        await t.pumpWidget(RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeProvider().lightTheme,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: const [Locale('vi')],
            locale: const Locale('vi'),
            home: const PosCustomerDisplayScreen(),
          ),
        ));
        for (var i = 0; i < 8; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await t.pump(const Duration(milliseconds: 100));
        }
        if (waitThanks) {
          await t.pump(const Duration(seconds: 6));
          await t.pump(const Duration(milliseconds: 600));
        }
        final errs = <Object>[];
        Object? e;
        while ((e = t.takeException()) != null) {
          errs.add(e!);
        }
        final dir = Platform.environment['CD_SHOT_DIR'];
        if (dir != null) {
          await t.runAsync(() async {
            final b = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
            final img = await b.toImage(pixelRatio: 1);
            final data = await img.toByteData(format: ui.ImageByteFormat.png);
            Directory(dir).createSync(recursive: true);
            File('$dir/${sz.key}_${sc.key}.png').writeAsBytesSync(data!.buffer.asUint8List());
            if (errs.isNotEmpty) {
              File('$dir/${sz.key}_${sc.key}.errors.txt').writeAsStringSync(errs.join('\n---\n'));
            }
          });
        }
        await t.pumpWidget(const SizedBox());
        await t.pump(const Duration(seconds: 1));
      });
    }
  }
}
