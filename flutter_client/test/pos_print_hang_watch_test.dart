import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_print_orchestrator.dart';

void main() {
  group('Theo dõi phiếu treo (B3)', () {
    test('lỗi mạng trước hạn → hẹn kiểm lại, không bỏ cuộc', () {
      expect(
        decidePosHangCheck(status: null, acceptClaimedAsSuccess: true, pastDeadline: false),
        PosHangCheckAction.recheck,
      );
    });

    test('quá hạn vẫn không hỏi được → coi là treo', () {
      expect(
        decidePosHangCheck(status: null, acceptClaimedAsSuccess: true, pastDeadline: true),
        PosHangCheckAction.hang,
      );
    });

    test('Completed → xong; Queued/Failed/Cancelled → treo', () {
      expect(decidePosHangCheck(status: 'Completed', acceptClaimedAsSuccess: false, pastDeadline: false),
          PosHangCheckAction.done);
      for (final s in ['Queued', 'Failed', 'Expired', 'Cancelled', '']) {
        expect(decidePosHangCheck(status: s, acceptClaimedAsSuccess: true, pastDeadline: false),
            PosHangCheckAction.hang, reason: s);
      }
    });

    test('Claimed/Printing: chờ tiếp tới hạn; hết hạn theo chính sách', () {
      expect(decidePosHangCheck(status: 'Claimed', acceptClaimedAsSuccess: true, pastDeadline: false),
          PosHangCheckAction.recheck);
      expect(decidePosHangCheck(status: 'Printing', acceptClaimedAsSuccess: true, pastDeadline: true),
          PosHangCheckAction.done);
      expect(decidePosHangCheck(status: 'Printing', acceptClaimedAsSuccess: false, pastDeadline: true),
          PosHangCheckAction.hang);
    });

    test('đọc trạng thái từ kết quả API: lỗi kết nối = null, 404 = chưa in', () {
      expect(posPrintJobStatusOf({'isSuccess': true, 'data': {'status': 'Queued'}}), 'Queued');
      expect(posPrintJobStatusOf({'isSuccess': false, 'message': 'Mất kết nối', 'errorKind': 'network'}), isNull);
      expect(posPrintJobStatusOf({'isSuccess': false, 'statusCode': 500}), isNull);
      expect(posPrintJobStatusOf({'isSuccess': false, 'statusCode': 404}), '');
      expect(posPrintJobStatusOf(null), isNull);
    });
  });
}
