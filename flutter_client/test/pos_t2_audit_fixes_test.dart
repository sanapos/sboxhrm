import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/models/pos_product.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';
import 'package:zkteco_flutter_client/utils/pos_floor_realtime.dart';
import 'package:zkteco_flutter_client/utils/pos_sell_unit_views.dart';
import 'package:zkteco_flutter_client/widgets/pos/pos_product_unit_view.dart';

/// Các lỗi tìm ra khi rà SBOX POS trên Sunmi T2 (13/12/2026).
void main() {
  group('Bộ gom sự kiện sơ đồ bàn', () {
    test('giữ sự kiện bàn khi slotSaved đến sau trong cùng đợt', () {
      final out = PosFloorRealtimeSubscription.coalesce([
        {'reason': 'saleCompleted', 'orderId': 'A', 'resourceId': 'R5'},
        {'reason': 'slotSaved', 'orderId': 'S1'},
      ]);
      expect(out.map(PosSyncReasons.of), ['salecompleted', 'slotsaved']);
    });

    test('gộp sự kiện trùng (lý do + đơn + bàn), giữ bản sau cùng theo thứ tự đến', () {
      final out = PosFloorRealtimeSubscription.coalesce([
        {'reason': 'draftSaved', 'orderId': 'A', 'n': 1},
        {'reason': 'openSession', 'resourceId': 'R1'},
        {'reason': 'draftSaved', 'orderId': 'a', 'n': 2},
      ]);
      expect(out, hasLength(2));
      expect(PosSyncReasons.of(out[0]), 'opensession');
      expect(out[1]['n'], 2);
    });
  });

  group('Đồng bộ đơn offline khi nháp của bàn đã mất', () {
    test('nhận ra 404 và «Chỉ sửa được đơn tạm»', () {
      expect(draftGoneForOfflineSync({'statusCode': 404, 'message': 'Không tìm thấy đơn hàng'}), isTrue);
      expect(draftGoneForOfflineSync({'statusCode': 400, 'message': 'Chỉ sửa được đơn tạm'}), isTrue);
      expect(draftGoneForOfflineSync({'statusCode': 400, 'message': 'Hết hàng'}), isFalse);
      expect(draftGoneForOfflineSync({'statusCode': 500}), isFalse);
    });

    test('gửi lại thành đơn mới: bỏ liên kết bàn / phiên, giữ món, tiền và số offline', () {
      final body = {
        'lines': [
          {'productId': 'p', 'qty': 2}
        ],
        'paidAmount': 100000,
        'offlineNo': 'OFF-000012',
        'serviceResourceId': 'R5',
        'resourceSessionId': 'S5',
        'baseLines': [],
        'note': 'Ít đá',
      };
      final out = offlineBodyWithoutDraft(body);
      expect(out.containsKey('serviceResourceId'), isFalse);
      expect(out.containsKey('resourceSessionId'), isFalse);
      expect(out.containsKey('baseLines'), isFalse);
      expect(out['offlineNo'], 'OFF-000012');
      expect(out['paidAmount'], 100000);
      expect(out['lines'], body['lines']);
      expect(out['note'], startsWith('Ít đá · Đơn offline của bàn'));
      expect(body.containsKey('serviceResourceId'), isTrue, reason: 'không sửa thân đơn gốc');
    });
  });

  group('Cache ĐVT màn bán theo phiên bản món', () {
    PosProduct p({double price = 30000, DateTime? at, List<PosProductUnit>? units}) => PosProduct(
          id: 'x',
          productCode: 'HH1',
          name: 'Trà sữa',
          basePrice: price,
          updatedAt: at,
          units: units,
        );

    test('đổi giá → dấu đổi (cache cũ bị bỏ)', () {
      final t = DateTime.utc(2026, 12, 13, 7);
      expect(posSellViewsStamp(p(at: t)), posSellViewsStamp(p(at: t)));
      expect(posSellViewsStamp(p(at: t)), isNot(posSellViewsStamp(p(price: 32000, at: t))));
      expect(posSellViewsStamp(p(at: t)),
          isNot(posSellViewsStamp(p(at: t.add(const Duration(seconds: 1))))));
    });

    test('đổi giá ĐVT phụ → dấu đổi', () {
      PosProductUnit u(double price) =>
          PosProductUnit(id: 'u', unitName: 'Thùng', conversionRate: 24, basePrice: price);
      expect(posSellViewsStamp(p(units: [u(500000)])), isNot(posSellViewsStamp(p(units: [u(520000)]))));
    });
  });

  group('Tồn khả dụng khi thanh toán đơn đã tự lưu', () {
    PosProduct p(double onHand, double reserved) => PosProduct(
          id: 'k',
          productCode: 'HH12',
          name: 'Bánh',
          basePrice: 10000,
          onHandQty: onHand,
          reservedQty: reserved,
        );
    PosProductUnitView v(double onHand) => PosProductUnitView(
          viewKey: 'k',
          label: 'Cái',
          displayCode: 'HH12',
          basePrice: 10000,
          costPrice: 0,
          onHandQty: onHand,
        );

    test('tồn 1, chính đơn này giữ 1 → vẫn bán được 1 (trước: «còn 0, cần 1»)', () {
      expect(resolvePosSellAvailableQty(p(1, 1), v(1)), 0);
      expect(resolvePosSellAvailableQty(p(1, 1), v(1), ownReservedBase: 1), 1);
    });

    test('máy khác giữ thêm → chỉ trừ phần của máy khác', () {
      expect(resolvePosSellAvailableQty(p(5, 3), v(5), ownReservedBase: 1), 3);
    });

    test('phần của đơn lớn hơn số giữ chỗ (dữ liệu cũ) → không vượt tồn thực', () {
      expect(resolvePosSellAvailableQty(p(2, 1), v(2), ownReservedBase: 4), 2);
    });

    test('ĐVT lớn: giữ chỗ quy theo ĐVT gốc rồi đổi lại', () {
      // Tồn 48 lon (= 2 thùng), đơn này giữ 24 lon, máy khác 0.
      expect(resolvePosSellAvailableQty(p(48, 24), v(2), ownReservedBase: 24), 2);
      expect(resolvePosSellAvailableQty(p(48, 24), v(2)), 1);
    });
  });
}
