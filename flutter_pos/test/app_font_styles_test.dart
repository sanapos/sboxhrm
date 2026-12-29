import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Nút, tooltip, `DefaultTextStyle` và `RichText` lấy `TextStyle` khai tại chỗ THAY hẳn kiểu chữ của theme, không gộp.
/// Khai cỡ chữ mà quên phông là chữ rơi về phông hệ thống: Android 6 vẽ sai dấu tiếng Việt.
void main() {
  // Bỏ chuỗi và chú thích để đếm ngoặc cho đúng; không đụng dấu xuống dòng nên số dòng giữ nguyên.
  final noise = RegExp(r"""'(?:[^'\\\n]|\\.)*'|"(?:[^"\\\n]|\\.)*"|//[^\n]*""");

  /// Phần trong ngoặc mở tại [open], kể cả hai dấu ngoặc.
  String inside(String s, int open) {
    var depth = 0;
    for (var i = open; i < s.length; i++) {
      if (s[i] == '(') depth++;
      if (s[i] == ')' && --depth == 0) return s.substring(open, i + 1);
    }
    return s.substring(open);
  }

  test('kiểu chữ khai cho nút, tooltip, thẻ tab, DefaultTextStyle, RichText phải kèm phông của app', () {
    final style = RegExp(r'(?:\btextStyle:|(?<![\w.])DefaultTextStyle\(\s*style:)\s*(?:const\s+)?TextStyle\(');
    final rich = RegExp(r'(?<![\w.])RichText\(');
    final tabs = RegExp(r'(?<![\w.])TabBar\(');
    final tabLabel = RegExp(r'[lL]abelStyle:\s*(?:const\s+)?TextStyle\(');
    final inherits = RegExp(r'fontFamily|textTheme|DefaultTextStyle\.of|SboxType\.');
    final bad = <String>[];
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || f.path.endsWith('.g.dart')) continue;
      final s = f.readAsStringSync().replaceAll(noise, "''");
      void check(Match m, Pattern need) {
        final before = s.substring(0, m.start);
        // Menu bấm ra (Material 3) không dùng tới `textStyle` của theme.
        if (RegExp(r'PopupMenuThemeData\([^()]*$').hasMatch(before)) return;
        if (!inside(s, m.end - 1).contains(need)) {
          bad.add('${f.path.replaceAll('\\', '/')}:${'\n'.allMatches(before).length + 1}');
        }
      }

      for (final m in style.allMatches(s)) {
        check(m, 'fontFamily');
      }
      for (final m in rich.allMatches(s)) {
        check(m, inherits);
      }
      // Flutter 3.22: chữ thẻ tab cũng thay hẳn kiểu của theme.
      for (final bar in tabs.allMatches(s)) {
        final end = bar.end - 1 + inside(s, bar.end - 1).length;
        for (final m in tabLabel.allMatches(s, bar.end).takeWhile((m) => m.start < end)) {
          check(m, 'fontFamily');
        }
      }
    }
    expect(bad, isEmpty, reason: 'thêm fontFamily: kVietnameseFontFamily, fontFamilyFallback: kVietnameseFontFallback');
  });
}
