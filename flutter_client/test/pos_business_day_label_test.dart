import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_kiot_time_range.dart';

void main() {
  tearDown(() => posBusinessDayStartHour = 0);

  test('không có giờ cắt: chia theo nửa đêm, tiêu đề như cũ', () {
    posBusinessDayStartHour = 0;
    final now = DateTime(2026, 12, 24, 18, 25);
    expect(posBusinessToday(DateTime(2026, 12, 24, 0, 10)), DateTime(2026, 12, 24));
    expect(posBusinessDayLabel(DateTime(2026, 12, 24), now), 'HÔM NAY 24/12/2026');
    expect(posBusinessDayLabel(DateTime(2026, 12, 23), now), '23/12/2026');
  });

  test('giờ cắt 12h: đơn buổi sáng thuộc ngày hôm trước, khớp Tổng quan và phiếu cuối ngày', () {
    posBusinessDayStartHour = 12;
    final now = DateTime(2026, 12, 24, 18, 25);
    expect(posBusinessToday(DateTime(2026, 12, 24, 9, 30)), DateTime(2026, 12, 23));
    expect(posBusinessToday(DateTime(2026, 12, 24, 11, 59, 59)), DateTime(2026, 12, 23));
    expect(posBusinessToday(DateTime(2026, 12, 24, 12)), DateTime(2026, 12, 24));
    expect(posBusinessDayLabel(DateTime(2026, 12, 24), now), 'HÔM NAY 24/12 12:00 → 25/12 12:00');
    expect(posBusinessDayLabel(DateTime(2026, 12, 23), now), '23/12/2026 12:00 → 24/12 12:00');
  });

  test('giờ cắt 4h: lúc 01:30 vẫn là hôm nay của ca tối; qua năm mới đúng ngày', () {
    posBusinessDayStartHour = 4;
    final now = DateTime(2027, 1, 1, 1, 30);
    expect(posBusinessDayLabel(DateTime(2026, 12, 31), now), 'HÔM NAY 31/12 04:00 → 01/01 04:00');
    expect(posBusinessDayLabel(DateTime(2026, 12, 30), now), '30/12/2026 04:00 → 31/12 04:00');
  });
}
