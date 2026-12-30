import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zkteco_flutter_client/models/pos_sale_order.dart';
import 'package:zkteco_flutter_client/models/pos_store_printer.dart';
import 'package:zkteco_flutter_client/utils/pos_cup_label_print.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_print.dart';
import 'package:zkteco_flutter_client/utils/pos_pending_print_store.dart';
import 'package:zkteco_flutter_client/utils/pos_print_problem.dart';
import 'package:zkteco_flutter_client/utils/pos_printer_situation.dart';
import 'package:zkteco_flutter_client/utils/pos_sale_order_print.dart' show PendingSalePrintJob;
import 'package:zkteco_flutter_client/widgets/notification_overlay.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_pending_warehouse_print_sheet.dart';

/// Hộp «Phiếu chưa in»: phiếu cùng lý do gom một nhóm, lý do ghi một lần, đủ tên món.
const _off = 'Máy in XP-80C cắm ở thiết bị khác của quán đang tắt hoặc mất mạng.';

final _now = DateTime.now();
final _xp = PosStorePrinter(
    id: 'xp', name: 'Máy in XP-80C', connectionType: 'Usb', documentTypes: const ['KitchenSlip'], healthStatus: 'Offline',
    lastSeenAt: _now.toUtc().subtract(const Duration(days: 3)));
final _bar = PosStorePrinter(
    id: 'bar', name: 'Máy in quầy bar', connectionType: 'Lan', documentTypes: const ['KitchenSlip'], healthStatus: 'Online',
    lastSeenAt: _now.toUtc());
final _till = PosStorePrinter(
    id: 'till', name: 'Máy in thu ngân', connectionType: 'Lan', documentTypes: const ['SaleInvoice'], healthStatus: 'Online',
    lastSeenAt: _now.toUtc());

PendingKitchenPrintJob _slip(String table, {int minutesAgo = 1, bool withPrinter = true, bool isCancel = false, List<KitchenTicketLine>? lines}) =>
    PendingKitchenPrintJob(
      id: 'k-$table-$minutesAgo',
      isCancel: isCancel,
      tableName: table,
      senderName: 'Thu ngân',
      orderNo: 'HD0042',
      lines: lines ?? const [KitchenTicketLine(productName: 'Lẩu cá hồi măng chua', qty: 1)],
      printerId: withPrinter ? 'xp' : '',
      printerName: withPrinter ? 'Máy in XP-80C' : '',
      errorMessage: withPrinter ? _off : kitchenNoPrinterMessage,
      sentAt: _now.subtract(Duration(minutes: minutesAgo)),
    );

class _Shop {
  _Shop({
    List<PendingKitchenPrintJob> kitchen = const [],
    List<PendingSalePrintJob> sales = const [],
    List<PendingCupLabelPrintJob> cups = const [],
  })  : kitchen = [...kitchen],
        sales = [...sales],
        cups = [...cups];

  final List<PendingKitchenPrintJob> kitchen;
  final List<PendingSalePrintJob> sales;
  final List<PendingCupLabelPrintJob> cups;
  final changes = ValueNotifier(0);
  final retried = <(Object, String?)>[];
  var openedPrinters = 0;
  PendingPrintRetryResult Function(Object job) answer = (_) => PendingPrintRetryResult.printed;

  void remove(Iterable<Object> jobs) {
    kitchen.removeWhere(jobs.contains);
    sales.removeWhere(jobs.contains);
    cups.removeWhere(jobs.contains);
    changes.value++;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationOverlayManager().clear();
    PosPrinterSituation.debugOverride = PosPrinterSituation(loaded: true, printers: [_xp]);
  });
  tearDown(() => PosPrinterSituation.debugOverride = null);

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester t, _Shop shop, {Size size = const Size(390, 844), bool canInstall = true}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      builder: (_, child) => NotificationOverlay(child: child!),
      home: Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () => showPendingWarehousePrintSheet(
              context: c,
              read: () => PosPendingPrintSnapshot(kitchen: shop.kitchen, sales: shop.sales, cups: shop.cups),
              changes: shop.changes,
              retry: (job, {printer, thisDevice = false}) async {
                shop.retried.add((job, printer?.id));
                final r = shop.answer(job);
                if (const [PendingPrintRetryResult.printed, PendingPrintRetryResult.already, PendingPrintRetryResult.sent].contains(r)) {
                  shop.remove([job]);
                }
                return r;
              },
              drop: shop.remove,
              openPrinters: canInstall ? () async => shop.openedPrinters++ : null,
            ),
            child: const Text('mở hộp'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('mở hộp'));
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 15));
  }

  Finder sheetTitle(int n) => find.text('Phiếu chưa in ($n)');

  testWidgets('phiếu cùng lý do gom một nhóm, ghi đủ bàn, số lượng, tên món', (t) async {
    final shop = _Shop(kitchen: [
      _slip('Trong nhà · Bàn 2', lines: const [
        KitchenTicketLine(productName: 'Set sashimi cá hồi, cá trích ép trứng', qty: 1),
        KitchenTicketLine(productName: 'Cuộn bụng cá hồi bơ', qty: 1.5),
        KitchenTicketLine(productName: 'Cuộn bụng cá hồi bơ', qty: 1),
      ]),
      _slip('Trong nhà · Bàn 5', minutesAgo: 9),
      _slip('Bàn', minutesAgo: 12),
      _slip('Trong nhà · Bàn 9', minutesAgo: 4, withPrinter: false, isCancel: true),
    ]);
    await open(t, shop);
    expect(sheetTitle(4), findsOneWidget);
    expect(find.text('Máy in XP-80C đang tắt hoặc mất mạng'), findsOneWidget, reason: '3 phiếu, lý do ghi một lần');
    expect(find.text('Quán chưa có máy in bếp'), findsOneWidget);
    expect(find.text('Bàn 2 · Trong nhà'), findsOneWidget);
    expect(find.text('HD0042'), findsOneWidget, reason: 'đơn không gắn bàn thì gọi theo mã đơn');
    expect(find.text('Phiếu hủy · Bàn 9 · Trong nhà'), findsOneWidget);
    final items = t.widget<Text>(find.textContaining('Set sashimi'));
    expect(items.data, '1\u00A0Set sashimi cá hồi, cá trích ép trứng, 2,5\u00A0Cuộn bụng cá hồi bơ');
    expect(items.maxLines, isNull, reason: 'không cắt tên món');
    expect(find.text('In lại 3 phiếu'), findsOneWidget);
    // Quán chưa có máy in nào thì bấm In lại mấy lần cũng vậy.
    await t.ensureVisible(find.text('Cài máy in'));
    await settle(t);
    await t.tap(find.text('Cài máy in'));
    await settle(t);
    expect(shop.openedPrinters, 1);
    await close(t);
  });

  testWidgets('không có quyền cài máy in thì chỉ còn nút bỏ phiếu', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1', withPrinter: false)]);
    PosPrinterSituation.debugOverride = const PosPrinterSituation(loaded: true);
    await open(t, shop, canInstall: false);
    expect(find.text('Cài máy in'), findsNothing);
    expect(find.text('In lại'), findsNothing);
    await t.tap(find.text('Bỏ phiếu'));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'Bỏ phiếu'));
    await settle(t);
    expect(shop.kitchen, isEmpty);
    expect(sheetTitle(0), findsNothing, reason: 'hết phiếu thì hộp tự đóng');
    await close(t);
  });

  testWidgets('in lại: thiết bị cắm máy in vẫn tắt thì nói rõ, phiếu còn nguyên', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3)]);
    shop.answer = (_) => PendingPrintRetryResult.waiting;
    await open(t, shop);
    await t.tap(find.text('In lại 2 phiếu'));
    await settle(t);
    expect([for (final r in shop.retried) (r.$1 as PendingKitchenPrintJob).tableName], ['Bàn 2', 'Bàn 1'],
        reason: 'phiếu báo trước ra giấy trước');
    final n = NotificationOverlayManager().notifications.single;
    expect(n.title, '2 phiếu vẫn chưa in');
    expect(n.message, '$_off Mở lại trong 5 phút thì phiếu tự in.');
    expect(sheetTitle(2), findsOneWidget);
    await close(t);
  });

  testWidgets('in lại: báo đúng «đã in» và «đã gửi», in được thì phiếu tự rời hộp', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3)]);
    await open(t, shop);
    await t.tap(find.text('In lại 2 phiếu'));
    await settle(t);
    expect(NotificationOverlayManager().notifications.single.title, 'Đã in lại 2 phiếu');
    expect(find.textContaining('Phiếu chưa in'), findsNothing);
    await close(t);

    // Lệnh giao cho thiết bị khác: chưa biết giấy đã ra, không được nói «đã in».
    NotificationOverlayManager().clear();
    final sent = _Shop(kitchen: [_slip('Bàn 1')])..answer = (_) => PendingPrintRetryResult.sent;
    await open(t, sent);
    await t.tap(find.text('In lại'));
    await settle(t);
    final n = NotificationOverlayManager().notifications.single;
    expect(n.title, 'Đã gửi lại 1 phiếu');
    expect(n.message, kPendingRetrySentMessage);
    await close(t);
  });

  testWidgets('in lại một phần: đếm đúng phiếu còn lại', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3), _slip('Bàn 3', minutesAgo: 5)]);
    shop.answer = (j) => (j as PendingKitchenPrintJob).tableName == 'Bàn 2' ? PendingPrintRetryResult.failed : PendingPrintRetryResult.printed;
    await open(t, shop);
    await t.tap(find.text('In lại 3 phiếu'));
    await settle(t);
    expect(NotificationOverlayManager().notifications.single.title, 'Còn 1 trong 3 phiếu chưa in');
    expect(find.text('Bàn 2'), findsOneWidget);
    expect(sheetTitle(1), findsOneWidget);
    await close(t);
  });

  testWidgets('phiếu bếp quá 30 phút: hỏi trước khi in lại cả loạt', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 45)]);
    await open(t, shop);
    await t.tap(find.text('In lại 2 phiếu'));
    await settle(t);
    expect(shop.retried, isEmpty);
    await t.tap(find.text('Chỉ in 1 phiếu mới'));
    await settle(t);
    expect([for (final r in shop.retried) (r.$1 as PendingKitchenPrintJob).tableName], ['Bàn 1']);
    expect(find.text('Bàn 2'), findsOneWidget);
    await close(t);
  });

  testWidgets('chọn máy in khác: đủ máy in của quán trừ máy đang hỏng, nói rõ máy in hóa đơn', (t) async {
    PosPrinterSituation.debugOverride = PosPrinterSituation(loaded: true, printers: [_xp, _till, _bar]);
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3)]);
    await open(t, shop);
    await t.tap(find.text('Chọn máy in khác'));
    await settle(t);
    final names = t.widgetList<Text>(find.descendant(of: find.byType(SimpleDialogOption), matching: find.byType(Text))).map((w) => w.data);
    expect(names, ['Máy in quầy bar', 'Đang kết nối', 'Máy in thu ngân', 'Máy in hóa đơn · Đang kết nối']);
    await t.tap(find.text('Máy in quầy bar'));
    await settle(t);
    expect([for (final r in shop.retried) r.$2], ['bar', 'bar']);
    await close(t);
  });

  testWidgets('chạm một phiếu: in lại, đổi máy in, bỏ riêng phiếu đó', (t) async {
    PosPrinterSituation.debugOverride = PosPrinterSituation(loaded: true, printers: [_xp, _bar]);
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3)]);
    await open(t, shop);
    await t.tap(find.text('Bàn 2'));
    await settle(t);
    expect(find.text('In ở máy in khác'), findsOneWidget);
    await t.tap(find.text('In lại phiếu này'));
    await settle(t);
    expect([for (final r in shop.retried) (r.$1 as PendingKitchenPrintJob).tableName], ['Bàn 2']);
    expect(find.text('Bàn 1'), findsOneWidget);
    await close(t);
  });

  testWidgets('bỏ tất cả: hỏi lại, nhiều nhóm thì chọn được nhóm giữ lại', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3), _slip('Bàn 9', minutesAgo: 6, withPrinter: false)]);
    await open(t, shop);
    await t.tap(find.text('Bỏ tất cả'));
    await settle(t);
    expect(shop.kitchen, hasLength(3), reason: 'chưa bấm xác nhận');
    await t.tap(find.descendant(of: find.byType(CheckboxListTile), matching: find.text('Máy in XP-80C đang tắt hoặc mất mạng')));
    await settle(t);
    await t.tap(find.widgetWithText(FilledButton, 'Bỏ phiếu'));
    await settle(t);
    expect([for (final j in shop.kitchen) j.tableName], ['Bàn 1', 'Bàn 2']);
    await close(t);
  });

  testWidgets('máy in tự in xong trong lúc hộp đang mở: phiếu tự biến mất, hết phiếu thì hộp đóng', (t) async {
    final shop = _Shop(kitchen: [_slip('Bàn 1'), _slip('Bàn 2', minutesAgo: 3)]);
    await open(t, shop);
    shop.remove([shop.kitchen.first]);
    await settle(t);
    expect(sheetTitle(1), findsOneWidget);
    shop.remove([shop.kitchen.single]);
    await settle(t);
    expect(find.textContaining('Phiếu chưa in'), findsNothing);
    expect(find.text('mở hộp').hitTestable(), findsOneWidget);
    await close(t);
  });

  testWidgets('hóa đơn, tem ly nằm chung hộp: ghi rõ loại phiếu', (t) async {
    final shop = _Shop(
      kitchen: [_slip('Bàn 1', withPrinter: false)],
      sales: [
        PendingSalePrintJob(
          order: PosSaleOrder(id: 'o1', orderNo: 'HD0107', status: 'Completed', serviceResourceName: 'Bàn 3', lines: [
            PosSaleOrderLine(productId: 'p', productName: 'Trà đào cam sả', qty: 2, unitPrice: 30000),
          ]),
          errorMessage: invoiceNoPrinterMessage,
        ),
      ],
      cups: [
        PendingCupLabelPrintJob(
          id: 'c1',
          tickets: const [CupLabelTicket(productName: 'Trà sữa'), CupLabelTicket(productName: 'Trà sữa')],
          tableLabel: 'Bàn 4',
          orderNo: 'HD0108',
          errorMessage: 'Quán chưa có máy in tem.',
        ),
      ],
    );
    PosPrinterSituation.debugOverride = const PosPrinterSituation(loaded: true);
    await open(t, shop, size: const Size(390, 1400));
    expect(find.text('Phiếu bếp · Bàn 1'), findsOneWidget);
    expect(find.text('Hóa đơn HD0107 · Bàn 3'), findsOneWidget);
    expect(find.text('Tem ly · Bàn 4'), findsOneWidget);
    expect(find.text('2\u00A0Trà sữa'), findsOneWidget);
    for (final title in ['Quán chưa có máy in bếp', 'Quán chưa có máy in hóa đơn', 'Quán chưa có máy in tem']) {
      expect(find.text(title), findsOneWidget);
    }
    await close(t);
  });

  for (final (name, size, scale) in [
    ('điện thoại nhỏ, chữ to', const Size(320, 568), 1.3),
    ('điện thoại xoay ngang', const Size(740, 360), 1.0),
    ('máy bán 1024×552', const Size(1024, 552), 1.0),
  ]) {
    testWidgets('không tràn, vẫn cuộn tới phiếu cuối: $name', (t) async {
      PosPrinterSituation.debugOverride = PosPrinterSituation(loaded: true, printers: [_xp, _bar]);
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final shop = _Shop(kitchen: [
        for (var i = 1; i <= 8; i++) _slip('Khu sân vườn phía sau · Bàn $i', minutesAgo: i, withPrinter: i.isOdd),
      ]);
      await open(t, shop, size: size);
      expect(t.takeException(), isNull);
      final last = find.text('Bàn 8 · Khu sân vườn phía sau');
      await t.dragUntilVisible(last, find.byType(ListView), const Offset(0, -120));
      await t.ensureVisible(last);
      await settle(t);
      expect(last.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await close(t);
    });
  }
}
