import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/app_error_utils.dart';

/// Câu lỗi hiện cho người dùng: không lộ mã lỗi, mà cũng không nuốt câu tiếng Việt máy chủ đã nói rõ.
void main() {
  test('câu tiếng Việt do app hoặc máy chủ báo thì giữ nguyên', () {
    expect(AppErrorUtils.userMessage(Exception('Không tải được danh sách hóa đơn')), 'Không tải được danh sách hóa đơn');
    expect(AppErrorUtils.userMessage(Exception('Tài khoản không có quyền xem báo cáo này.')),
        'Tài khoản không có quyền xem báo cáo này.');
  });

  test('mã lỗi của hệ thống thì đổi thành câu thường', () {
    for (final e in <Object>[
      Exception('SocketException: Failed host lookup: máy chủ'),
      const FormatException('Unexpected end of input'),
      PlatformException(code: 'error', message: 'Attempt to invoke virtual method'),
      TimeoutException('quá giờ'),
      StateError('No element'),
      Exception(''),
    ]) {
      final m = AppErrorUtils.userMessage(e);
      expect(m, isNot(matches(RegExp('Exception|invoke|Unexpected|No element|quá giờ'))), reason: '$e');
      expect(m, isNotEmpty);
    }
  });
}
