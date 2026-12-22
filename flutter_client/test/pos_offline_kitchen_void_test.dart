import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/services/pos_offline_service.dart';

/// Hủy món đã báo bếp lúc mất mạng: phiếu hủy phải được giữ lại và gửi lên máy chủ khi có mạng
/// (đơn HD211220260002 «mất 4 món» — phiếu hủy chỉ gửi một lần không chờ nên mất dấu).
void main() {
  test('Thân phiếu hủy gửi lại có replay + giờ hủy UTC mili giây, giữ nguyên các trường', () {
    final body = <String, dynamic>{
      'lines': [
        {'productName': 'Trà sữa QA', 'qty': 1},
      ],
      'saleOrderId': 'o1',
      'orderNo': 'HD211220260002',
      'reason': 'Thao tác sai',
    };
    final at = DateTime.utc(2026, 12, 21, 7, 19, 15, 123, 456);
    final out = PosOfflineService.kitchenVoidReplayBody(body, at);
    expect(out['replay'], true);
    expect(out['voidedAt'], '2026-12-21T07:19:15.123Z');
    expect(out['orderNo'], 'HD211220260002');
    expect(out['reason'], 'Thao tác sai');
    expect(out['lines'], body['lines']);
    expect(body.containsKey('replay'), false, reason: 'không sửa thân gốc');
  });

  test('Giờ hủy theo giờ máy được đổi sang UTC', () {
    final local = DateTime(2026, 12, 21, 14, 19, 15, 500);
    final out = PosOfflineService.kitchenVoidReplayBody(const {}, local);
    expect(DateTime.parse(out['voidedAt'] as String).isAtSameMomentAs(local), true);
    expect((out['voidedAt'] as String).endsWith('Z'), true);
  });

  test('Mất mạng / máy chủ lỗi tạm → giữ để gửi lại; bị từ chối hẳn → tính lần từ chối', () {
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': true}), 'sent');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'errorKind': 'network'}), 'retryLater');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'errorKind': 'timeout'}), 'retryLater');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'statusCode': 503}), 'retryLater');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'statusCode': 500}), 'retryLater');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'statusCode': 401}), 'retryLater');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'statusCode': 400}), 'rejected');
    expect(PosOfflineService.kitchenVoidOutcome({'isSuccess': false, 'statusCode': 403}), 'rejected');
  });

  test('Phiếu hủy bị từ chối hẳn hiện đủ bàn, món, lý do máy chủ', () {
    final text = PosOfflineService.describeKitchenVoid({
      'error': 'Đơn đã thanh toán',
      'body': {
        'resourceName': 'Bàn 3',
        'lines': [
          {'productName': 'Phở bò', 'qty': 1},
          {'productName': 'Trà đá', 'qty': 2.5},
        ],
      },
    });
    expect(text, 'Bàn 3: Phở bò x1, Trà đá x2.5 — Đơn đã thanh toán');
  });
}
