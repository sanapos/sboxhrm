import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_kitchen_fanout.dart';

void main() {
  group('Cắt từng món (B2)', () {
    test('một món lỗi → cả lần gửi KHÔNG thành công', () async {
      final r = await runKitchenCutPerItem<String>(
        ['Phở', 'Cơm', 'Trà'],
        (item, i) async => item != 'Cơm',
      );
      expect(r.allOk, isFalse);
      expect(r.okCount, 2);
    });

    test('mọi món in được → thành công', () async {
      final r = await runKitchenCutPerItem<String>(
        ['Phở', 'Cơm'],
        (item, i) async => true,
      );
      expect(r.allOk, isTrue);
      expect(r.okCount, 2);
    });

    test('lỗi ném ra giữa chừng vẫn in tiếp món sau, tính là lỗi', () async {
      final printed = <String>[];
      final r = await runKitchenCutPerItem<String>(
        ['A', 'B', 'C'],
        (item, i) async {
          if (item == 'B') throw StateError('socket');
          printed.add(item);
          return true;
        },
      );
      expect(printed, ['A', 'C']);
      expect(r.allOk, isFalse);
    });

    test('gom món lỗi theo máy → một phiếu treo mỗi máy', () {
      final c = KitchenFailureCollector<String>();
      c.add(printerId: 'P1', printerName: 'Bếp', lines: ['A'], errorMessage: 'x');
      c.add(printerId: 'p1', printerName: 'Bếp', lines: ['B', 'A'], errorMessage: 'y');
      c.add(printerId: '', printerName: 'Mặc định', lines: ['C'], errorMessage: 'z');
      final groups = c.groups.toList();
      expect(groups, hasLength(2));
      expect(groups.first.lines, ['A', 'B']);
      expect(groups.first.errorMessage, 'x');
      expect(groups.last.lines, ['C']);
    });
  });

  group('Phiếu tổng kitchenCopyAll (B11)', () {
    test('máy tổng nhận ĐỦ món, kể cả món chưa gán (đường mặc định chỉ in một máy)', () {
      final out = mergeKitchenCopyAll<String>(
        assigned: {'BAR': ['Trà']},
        allLines: ['Phở', 'Trà', 'Cơm'],
        copyPrinterIds: ['TONG'],
      );
      expect(out['BAR'], ['Trà']);
      expect(out['TONG'], ['Phở', 'Trà', 'Cơm']);
    });

    test('máy tổng cũng được gán món: không lặp món, không đổi nhóm gốc', () {
      final assigned = {'tong': ['Trà']};
      final out = mergeKitchenCopyAll<String>(
        assigned: assigned,
        allLines: ['Phở', 'Trà'],
        copyPrinterIds: ['TONG'],
      );
      expect(out.keys, ['tong']);
      expect(out['tong'], ['Trà', 'Phở']);
      expect(assigned['tong'], ['Trà']);
    });

    test('đường mặc định chọn trúng máy tổng → bỏ qua (đã nhận đủ món)', () {
      expect(kitchenDefaultCovered('TONG', {'tong'}), isTrue);
      expect(kitchenDefaultCovered('BEP2', {'tong'}), isFalse);
      expect(kitchenDefaultCovered(null, {'tong'}), isFalse);
      expect(kitchenDefaultCovered('', {''}), isFalse);
    });
  });
}
