import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Chữ điền sẵn vào ô nhập liệu phải là dữ liệu gốc. Cho qua `tr()` thì người dùng tiếng Anh mở món «Trà đào» ra sửa giá
/// rồi bấm lưu là tên món trên máy chủ thành «Peach tea». Kiểm trên mã nguồn cả hai app.
void main() {
  // Câu do app soạn sẵn cho người dùng, không phải dữ liệu đã lưu.
  const written = {"hint ?? ''", '_defaultTitle()', '_defaultContent()', 'q', 's'};
  final field = RegExp(r'(?:TextEditing(?:Controller|Value)\(\s*text:|\.text\s*=(?![=>])|\binitialValue:)\s*');
  final call = RegExp(r'\btr(?:N|Or|Name)?\(\s*');

  /// Biểu thức bắt đầu từ [from], tới dấu phẩy, chấm phẩy hay ngoặc đóng cùng bậc.
  String expression(String src, int from) {
    var depth = 0;
    String? quote;
    for (var i = from; i < src.length; i++) {
      final c = src[i];
      if (quote != null) {
        if (c == r'\') i++;
        if (c == quote) quote = null;
      } else if (c == "'" || c == '"') {
        quote = c;
      } else if ('([{'.contains(c)) {
        depth++;
      } else if (')]}'.contains(c) ? depth-- == 0 : depth == 0 && ',;'.contains(c)) {
        return src.substring(from, i);
      }
    }
    return src.substring(from);
  }

  Iterable<String> translated(String src) sync* {
    for (final m in field.allMatches(src)) {
      final value = expression(src, m.end);
      for (final c in call.allMatches(value)) {
        final arg = expression(value, c.end).trim();
        if (!arg.startsWith("'") && !written.contains(arg)) yield arg;
      }
    }
  }

  test('nhận ra ô điền chữ đã dịch', () {
    expect(translated("c = TextEditingController(text: tr(item.name));"), ['item.name']);
    expect(translated("TextFormField(initialValue: x == null ? '' : trN(x.note), label: tr(x.b))"), ['x.note']);
    expect(translated("_c.text = item?.unit ?? tr('Cái'); if (_c.text == tr(a)) {}"), isEmpty);
  });

  for (final app in const ['flutter_client', 'flutter_pos']) {
    test('$app: không ô nhập liệu nào điền dữ liệu qua tr()', () {
      final lib = Directory('../$app/lib');
      if (!lib.existsSync()) return; // chỉ có app chính (CI tách kho)
      final bad = [
        for (final f in lib.listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.dart') && !f.path.endsWith('.g.dart'))
            for (final arg in translated(f.readAsStringSync())) '${f.path}: $arg',
      ];
      expect(bad, isEmpty);
    });
  }
}
