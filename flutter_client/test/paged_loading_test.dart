import 'package:flutter_test/flutter_test.dart';
import 'package:payroll_engine/utils/paged_loading.dart';

Map<String, dynamic> _page(Iterable<int> ids) => {
      'isSuccess': true,
      'data': {'items': [for (final i in ids) {'id': 'r$i'}]},
    };

void main() {
  test('gom du moi trang, bo dong trung id', () async {
    final asked = <int>[];
    final res = await loadAllPages((page, size) async {
      asked.add(page);
      expect(size, 3);
      return switch (page) {
        1 => _page([1, 2, 3]),
        2 => _page([3, 4, 5]), // có người thêm dòng lúc đang tải → trang sau bị đẩy lùi một dòng
        _ => _page([6]),
      };
    }, pageSize: 3);
    expect(asked, [1, 2, 3]);
    expect([for (final r in res['data'] as List) (r as Map)['id']], ['r1', 'r2', 'r3', 'r4', 'r5', 'r6']);
  });

  test('trang cuoi vua day thi hoi them mot trang rong', () async {
    var calls = 0;
    final res = await loadAllPages((page, size) async {
      calls++;
      return page == 1 ? _page([1, 2]) : _page([]);
    }, pageSize: 2);
    expect(calls, 2);
    expect(res['data'], hasLength(2));
  });

  test('trang 1 loi tra nguyen loi, trang sau loi thi nem loi', () async {
    final first = await loadAllPages((p, s) async => {'isSuccess': false, 'message': 'hết phiên'});
    expect(first['isSuccess'], false);
    expect(first['message'], 'hết phiên');

    await expectLater(
      loadAllPages((p, s) async => p == 1 ? _page([1]) : {'isSuccess': false, 'message': 'rớt mạng'}, pageSize: 1),
      throwsA(isA<StateError>()),
    );
  });

  test('phan hoi la danh sach thang van doc duoc', () async {
    final res = await loadAllPages((p, s) async => {'isSuccess': true, 'data': [{'id': 'a'}]});
    expect(res['data'], hasLength(1));
  });
}
