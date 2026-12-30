import 'dart:async';
import 'dart:io';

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

  test('phần bán hàng, kho, đăng nhập: không có tiêu đề trơ «Lỗi», không đưa nguyên lỗi lập trình lên màn hình', () {
    final sales = RegExp(r'^lib/(?:(?:screens|widgets)/(?:pos|warehouse)/|(?:screens|widgets|utils)/pos_|providers/|'
        r'screens/(?:login|admin_login|forgot_password|reset_password|register|notifications)_screen)');
    final bare = RegExp(r"title:\s*(?:tr\()?'Lỗi[.!:]?'");
    final raw = RegExp(
        r"(?:message:|_error(?:Message)?\s*=|_loadError\s*=)\s*(?:tr\()?(?:e\.toString\(\)|'[^'\n]*(?:\$e\b|\$\{e\}))");
    final found = [
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.replaceAll('\\', '/') case final path when path.endsWith('.dart') && sales.hasMatch(path))
          if (f.readAsStringSync() case final src)
            for (final re in [bare, raw])
              for (final m in re.allMatches(src)) '$path:${'\n'.allMatches(src.substring(0, m.start)).length + 1} ${m[0]}',
    ];
    expect(found, isEmpty,
        reason: 'Tiêu đề nói việc chưa làm được («Không lưu được giá»), nội dung nói cách xử lý; lỗi bắt được thì dùng '
            'AppErrorUtils.userMessage(e).');
  });
}
