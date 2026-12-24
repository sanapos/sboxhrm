import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/safe_file_picker.dart';

/// Giả plugin trên máy không có ứng dụng Thư viện ảnh (Sunmi T1): FileType.image ném invalid_format_type.
class _FakePicker extends FilePicker {
  _FakePicker({this.gallery = false, this.files = true, this.code = 'invalid_format_type'});
  final bool gallery;
  final bool files;
  final String code;
  final calls = <(FileType, List<String>?, int)>[];

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    calls.add((type, allowedExtensions, compressionQuality));
    if (type == FileType.image ? !gallery : !files) throw PlatformException(code: code);
    return FilePickerResult([PlatformFile(name: 'a.png', size: 3, bytes: Uint8List.fromList([1, 2, 3]))]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('không có thư viện ảnh → mở trình quản lý tệp, chỉ lọc ảnh', () async {
    final f = _FakePicker();
    final r = await SafeFilePicker(f).pickFiles(type: FileType.image, withData: true);
    expect(r!.files.single.name, 'a.png');
    expect(f.calls.map((c) => c.$1), [FileType.image, FileType.custom]);
    expect(f.calls.last.$2, containsAll(['jpg', 'png', 'webp']));
  });

  test('có thư viện ảnh → dùng thư viện, không để plugin nén chất lượng 30', () async {
    final f = _FakePicker(gallery: true);
    final r = await SafeFilePicker(f).pickFiles(type: FileType.image, withData: true);
    expect(r!.files.single.bytes, [1, 2, 3]);
    expect(f.calls, hasLength(1));
    expect(f.calls.single.$3, 0);
  });

  test('chọn tệp thường giữ nguyên bộ lọc của nơi gọi', () async {
    final f = _FakePicker();
    await SafeFilePicker(f).pickFiles(type: FileType.custom, allowedExtensions: ['xlsx']);
    expect(f.calls.single.$1, FileType.custom);
    expect(f.calls.single.$2, ['xlsx']);
  });

  test('bấm hai lần khi hộp chọn đang mở → bỏ qua, không văng lỗi', () async {
    expect(await SafeFilePicker(_FakePicker(code: 'already_active')).pickFiles(type: FileType.image), isNull);
  });
}
