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

  test('thân trả lời của máy chủ chỉ hiện khi là câu tiếng Việt', () {
    expect(AppErrorUtils.isPlainVietnamese('Báo cáo dài quá, chọn ít ngày hơn.'), isTrue);
    for (final s in [
      '',
      'Bad Gateway',
      '<html><head><title>502 Bad Gateway</title></head></html>',
      'System.NullReferenceException: Đối tượng chưa được tạo',
      'Không mở được https://10.0.0.1/api',
      'Lỗi dài ' * 40,
    ]) {
      expect(AppErrorUtils.isPlainVietnamese(s), isFalse, reason: s);
    }
  });

  test('mã lỗi của camera thì đổi thành việc cần làm', () {
    expect(AppErrorUtils.cameraMessage(Exception('CameraException(CameraAccessDenied, …)')), contains('cho phép Camera'));
    expect(AppErrorUtils.cameraMessage(StateError('No element')), contains('Không tìm thấy camera'));
    expect(AppErrorUtils.cameraMessage(Exception('NotReadableError: Could not start video source')), contains('App khác'));
    expect(AppErrorUtils.cameraMessage(Exception('IllegalStateException')), isNot(contains('Exception')));
  });

  group('cả app', () {
    final files = {
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>())
        if (f.path.replaceAll('\\', '/') case final path
            when path.endsWith('.dart') && !path.endsWith('.g.dart') && !path.startsWith('lib/l10n/'))
          path: _withoutLogs(f.readAsStringSync()),
    };

    List<String> find(RegExp re, {Set<String> except = const {}}) => [
          for (final MapEntry(key: path, value: src) in files.entries)
            if (!except.contains(path))
              for (final m in re.allMatches(src)) '$path:${_line(src, m.start)} ${m[0]}',
        ];

    test('không có tiêu đề hay câu dự phòng chỉ ghi «Lỗi»', () {
      const bare = r"'(?:Lỗi|Lỗi API|Lỗi không xác định|Có lỗi|Có lỗi xảy ra|Đã có lỗi|Đã xảy ra lỗi|Unknown error)[.!:]?'";
      expect([
        ...find(RegExp('title:\\s*(?:const\\s+)?(?:Text\\(\\s*)?(?:tr\\(\\s*)?(?:$bare|_?l10n\\.error\\b)')),
        ...find(RegExp(r"\.show(?:Error|Warning|Info)\(\s*title:\s*(?:tr\(\s*)?'(?:Thông báo|Cảnh báo|Thất bại|Lưu ý)[.!:]?'")),
        ...find(RegExp('\\?\\?\\s*$bare')),
      ], isEmpty, reason: 'Tiêu đề nói việc chưa làm được («Không lưu được ca»), nội dung nói vì sao và làm gì tiếp.');
    });

    test('không đưa nguyên lỗi lập trình lên màn hình', () {
      // Không hiện cho người dùng: lý do gửi về máy chủ để tra lệnh in; trạng thái kết nối nền;
      // lỗi nạp bộ nhận diện khuôn mặt (người dùng chép gửi hỗ trợ).
      const except = {
        'lib/services/pos_print_agent_service.dart',
        'lib/services/signalr_service.dart',
        'lib/services/face_embedding_service.dart',
      };
      final found = <String>[];
      files.forEach((path, src) {
        if (except.contains(path)) return;
        for (final m in RegExp(r'catch \((\w+)(?:,\s*\w+)?\)\s*\{').allMatches(src)) {
          final v = m[1]!;
          if (v == '_') continue;
          final raw = RegExp('\\\$$v\\b|\\\$\\{$v\\}|\\b$v\\.toString\\(\\)(?!\\s*\\.)');
          final end = _close(src, m.end);
          for (final r in raw.allMatches(src.substring(m.end, end))) {
            found.add('$path:${_line(src, m.end + r.start)} ${r[0]}');
          }
        }
      });
      expect(found, isEmpty, reason: 'Lỗi bắt được thì dùng AppErrorUtils.userMessage(e), camera thì cameraMessage(e).');
    });

    test('không đưa mã lỗi của máy chủ lên màn hình', () {
      expect(find(RegExp(r"'[^'\n]*\$\{\w+\.statusCode\}[^'\n]*'")), isEmpty,
          reason: 'Nói việc cần làm, ví dụ «Máy chủ chưa làm được việc này. Thử lại sau ít phút.»');
    });
  });
}

int _line(String src, int at) => '\n'.allMatches(src.substring(0, at)).length + 1;

/// Vị trí dấu đóng khớp với dấu mở nằm ngay trước [from]; bỏ qua ngoặc trong chuỗi.
int _close(String src, int from) {
  var depth = 1;
  for (var i = from; i < src.length; i++) {
    final c = src[i];
    if (c == "'" || c == '"') {
      for (i++; i < src.length && src[i] != c; i++) {
        if (src[i] == r'\') {
          i++;
        } else if (src.startsWith(r'${', i)) {
          i = _close(src, i + 2);
        }
      }
    } else if (src.startsWith('//', i)) {
      i = src.indexOf('\n', i);
      if (i < 0) break;
    } else if ('([{'.contains(c)) {
      depth++;
    } else if (')]}'.contains(c) && --depth == 0) {
      return i;
    }
  }
  return src.length;
}

/// Bỏ các lệnh ghi nhật ký (không hiện cho người dùng), giữ nguyên số dòng.
String _withoutLogs(String src) {
  final out = StringBuffer();
  var at = 0;
  for (final m in RegExp(r'\b(?:debugPrint|print|log|debugLines\.add)\(').allMatches(src)) {
    if (m.start < at) continue;
    final end = _close(src, m.end);
    out
      ..write(src.substring(at, m.start))
      ..write('\n' * '\n'.allMatches(src.substring(m.start, end)).length);
    at = end;
  }
  return (out..write(src.substring(at))).toString();
}
