import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Tem ly / tem hàng hóa phải dùng CÙNG định dạng mẫu ở cả hai app.
///
/// Lỗi thật đã gặp: app chính lưu mẫu dạng `<!-- SBOX_LABEL_DESIGN_V1 -->` còn bản
/// Android 6 (flutter_pos) chỉ đọc được mẫu khối cũ, nên sửa mẫu tem trà sữa xong
/// mà bán hàng vẫn in ra tem dựng sẵn. Các tệp dưới đây là bản chép dùng chung —
/// nếu một bên sửa mà bên kia không chép theo thì lỗi đó quay lại, nên test này
/// giữ cho hai bản luôn giống nhau.
void main() {
  const shared = <String>[
    'lib/models/pos_label_design.dart',
    'lib/utils/pos_label_design_presets.dart',
    'lib/utils/pos_label_design_painter.dart',
    'lib/utils/pos_cup_label_print.dart',
  ];

  // Thư mục gốc repo: test chạy ở flutter_client.
  final root = Directory.current.path.replaceAll(r'\', '/');
  final repo = root.endsWith('/flutter_client')
      ? root.substring(0, root.length - '/flutter_client'.length)
      : root;
  final pos = Directory('$repo/flutter_pos');

  for (final rel in shared) {
    test('$rel giống nhau ở flutter_client và flutter_pos', () {
      if (!pos.existsSync()) return; // chỉ có app chính (CI tách repo)
      final a = File('$repo/flutter_client/$rel');
      final b = File('$repo/flutter_pos/$rel');
      expect(a.existsSync(), isTrue, reason: 'thiếu ${a.path}');
      expect(b.existsSync(), isTrue,
          reason: 'bản Android 6 thiếu $rel — chép từ flutter_client sang');
      String norm(File f) => f.readAsStringSync().replaceAll('\r\n', '\n').trimRight();
      expect(norm(b), norm(a),
          reason: 'flutter_pos/$rel đã lệch so với flutter_client/$rel — '
              'chép lại để tem in đúng mẫu của cửa hàng');
    });
  }

  test('bộ đọc mẫu tem bản Android 6 không ghi mẫu lên máy chủ', () {
    if (!pos.existsSync()) return;
    final store = File('$repo/flutter_pos/lib/utils/pos_label_design_store.dart');
    expect(store.existsSync(), isTrue);
    final src = store.readAsStringSync();
    expect(src.contains('updatePosPrintTemplate'), isFalse,
        reason: 'bản Android 6 chỉ đọc mẫu tem, không được ghi đè mẫu của app chính');
    expect(src.contains('posLabelDesignFromLegacy'), isTrue,
        reason: 'vẫn phải chuyển mẫu cũ trong bộ nhớ để in đúng');
  });
}
