import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_product_excel_import.dart';

/// Nhập Excel hàng hóa: phải xem trước rồi mới ghi, không thoát giữa chừng, vẫn dùng được với máy chủ bản cũ.
void main() {
  final file = (bytes: Uint8List.fromList([1, 2, 3]), name: 'Products.xlsx');
  Map<String, dynamic> ok({int created = 2, List<String> errors = const [], List<String> warnings = const []}) => {
        'isSuccess': true,
        'data': {
          'created': created,
          'updated': 1,
          'errors': errors,
          'warnings': warnings,
          'byType': [
            {'name': 'Hàng hóa', 'count': 3}
          ],
          'rows': [
            {'line': 2, 'action': 'new', 'code': 'SP1', 'name': 'Bia Heineken lon 330ml rất dài để thử cắt chữ ở máy hẹp', 'category': 'Đồ uống › Bia', 'unit': 'Lon', 'basePrice': 22000, 'onHandQty': 240, 'type': 'Hàng hóa'},
            {'line': 3, 'action': 'update', 'code': 'SP2', 'name': 'Sting', 'category': null, 'unit': 'Chai', 'basePrice': 0, 'onHandQty': 0, 'type': 'Hàng hóa'},
            {'line': 4, 'action': 'new', 'code': 'DV1', 'name': 'Giờ hát phòng VIP', 'category': null, 'unit': 'Giờ', 'basePrice': 200000, 'onHandQty': 0, 'type': 'Dịch vụ', 'billing': 'Theo giờ; tối thiểu 60 phút; làm tròn 15 phút; phí mở 50000 / 30 phút'},
          ],
        },
      };

  Future<bool?> Function() open(WidgetTester t, PosExcelImportSend send, {Future<PosExcelFile?> Function()? pick}) {
    bool? result;
    final done = Completer<void>();
    return () async {
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () async {
              result = await Navigator.of(c).push<bool>(
                  MaterialPageRoute(builder: (_) => PosProductExcelImportPage(file: file, send: send, pick: pick)));
              done.complete();
            },
            child: const Text('mở'),
          ),
        ),
      ));
      await t.tap(find.text('mở'));
      await t.pumpAndSettle();
      return done.isCompleted ? result : null;
    };
  }

  for (final w in const [360.0, 1366.0]) {
    testWidgets('dịch vụ thấy cách tính tiền, không ghi tồn 0 — rộng ${w.toInt()}', (t) async {
      t.view.physicalSize = Size(w, 1400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await open(t, (f, {required preview}) async => ok())();
      expect(find.textContaining('Theo giờ; tối thiểu 60 phút'), findsOneWidget);
      expect(find.textContaining('Tồn 0 Giờ'), findsNothing);
      expect(find.textContaining('Tồn 240 Lon'), findsOneWidget);
    });
  }

  for (final size in const [Size(360, 640), Size(800, 480), Size(1366, 768)]) {
    testWidgets('xem trước rồi mới nhập — ${size.width.toInt()}x${size.height.toInt()}', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final calls = <bool>[];
      await open(t, (f, {required preview}) async {
        calls.add(preview);
        return ok(errors: ['Dòng 5 «X»: giá quá lớn'], warnings: ['12 hàng mới có tồn âm', 'Loại hàng ghi bằng số']);
      })();
      expect(calls, [true], reason: 'mở màn hình chỉ được xem trước, chưa ghi');
      expect(find.text('Nhập 3 hàng'), findsOneWidget);
      expect(find.textContaining('Cần xem lại (2)'), findsOneWidget);
      expect(find.textContaining('giá quá lớn'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.tap(find.text('Nhập 3 hàng'));
      await t.pumpAndSettle();
      expect(calls, [true, false]);
      expect(find.text('Kết quả nhập Excel'), findsOneWidget);
      expect(find.text('Xong'), findsOneWidget);
      await t.tap(find.text('Xong'));
      await t.pumpAndSettle();
      expect(find.text('mở'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('đang ghi thì không thoát được, có báo đang nhập', (t) async {
    final wait = Completer<Map<String, dynamic>>();
    await open(t, (f, {required preview}) => preview ? Future.value(ok()) : wait.future)();
    await t.tap(find.text('Nhập 3 hàng'));
    await t.pump();
    expect(find.text('Đang nhập hàng…'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.text('Đang nhập hàng…'), findsOneWidget);
    wait.complete(ok());
    await t.pumpAndSettle();
    // Nút quay lại ở màn kết quả vẫn báo «đã nhập» để danh sách tải lại.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('mở'), findsOneWidget);
  });

  testWidgets('máy chủ cũ chưa có xem trước: hỏi rồi nhập thẳng', (t) async {
    final calls = <bool>[];
    await open(t, (f, {required preview}) async {
      calls.add(preview);
      return preview ? {'isSuccess': false, 'statusCode': 404, 'message': 'Lỗi: 404'} : ok();
    })();
    expect(find.text('Máy chủ chưa hỗ trợ xem trước'), findsOneWidget);
    await t.tap(find.text('Nhập'));
    await t.pumpAndSettle();
    expect(calls, [true, false]);
    expect(find.text('Xong'), findsOneWidget);
  });

  testWidgets('tệp hỏng: báo lý do, chọn tệp khác rồi xem trước lại', (t) async {
    final names = <String>[];
    await open(t, (f, {required preview}) async {
      names.add(f.name);
      return f.name == 'Products.xlsx' ? {'isSuccess': false, 'statusCode': 400, 'message': 'File không có dòng hàng'} : ok(created: 0);
    }, pick: () async => (bytes: Uint8List(1), name: 'khac.csv'))();
    expect(find.text('File không có dòng hàng'), findsOneWidget);
    await t.tap(find.text('Chọn file khác'));
    await t.pumpAndSettle();
    expect(names, ['Products.xlsx', 'khac.csv']);
    expect(find.text('Nhập 1 hàng'), findsOneWidget);
  });
}
