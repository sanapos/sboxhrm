import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Bản web nhớ «đã nạp» riêng cho từng câu `import … deferred as X`: hai tệp cùng khai một thư viện mà chỉ một tệp gọi
/// `X.loadLibrary()` thì bên kia mở màn sẽ hỏng («Deferred library X was not loaded»). Điện thoại và bộ thử không thấy lỗi này
/// vì mã nằm sẵn trong gói, nên kiểm ngay trên mã nguồn.
void main() {
  final files = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
  final deferred = RegExp(r"import\s+'([^']+)'\s+deferred\s+as\s+(\w+)");
  final viaLib = RegExp(r'DeferredScreen\.lib\(\s*(\w+),[\s\S]*?builder:\s*\(\)\s*=>\s*(\w+)\.');

  test('noi nao khai deferred thi chinh noi do phai goi loadLibrary', () {
    final bad = <String>[];
    var seen = 0;
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final m in deferred.allMatches(src)) {
        seen++;
        if (!src.contains('${m[2]}.loadLibrary')) bad.add('${f.path}: ${m[2]}');
      }
    }
    expect(seen, greaterThan(5));
    expect(bad, isEmpty);
  });

  test('man nap tre phai cho dung thu vien cua no', () {
    final bad = <String>[];
    var seen = 0;
    for (final f in files) {
      final src = f.readAsStringSync();
      for (final m in viaLib.allMatches(src)) {
        final lib = m[1]!, prefix = m[2]!;
        seen++;
        if (!RegExp('$lib\\s*=\\s*DeferredLib\\(\\s*$prefix\\.loadLibrary').hasMatch(src)) bad.add('${f.path}: $lib -> $prefix');
      }
    }
    expect(seen, greaterThan(5));
    expect(bad, isEmpty);
  });
}
