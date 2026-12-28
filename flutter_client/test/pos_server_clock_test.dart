import 'dart:io';

import 'package:zkteco_flutter_client/utils/pos_server_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(resetPosServerClock);
  Duration skew() => posServerUtcNow().difference(DateTime.now().toUtc());

  test('Máy bán lệch giờ thì theo giờ máy chủ, lệch vài giây thì thôi', () {
    for (final d in const [Duration(minutes: 7), Duration(hours: -26)]) {
      notePosServerDate(HttpDate.format(DateTime.now().toUtc().add(d)));
      expect((skew() - d).inSeconds.abs(), lessThan(3));
    }
    notePosServerDate(HttpDate.format(DateTime.now().toUtc().add(const Duration(seconds: 3))));
    expect(skew().inSeconds.abs(), lessThan(1));
  });

  test('Tiêu đề giờ thiếu / hỏng thì giữ mốc cũ', () {
    notePosServerDate(HttpDate.format(DateTime.now().toUtc().add(const Duration(minutes: 7))));
    for (final bad in [null, '', 'hôm nay', 'Fri, 25 Foo 2026 06:10:00 GMT']) {
      notePosServerDate(bad);
    }
    expect(skew().inMinutes, inInclusiveRange(6, 7));
  });
}
