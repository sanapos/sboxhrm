import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Bài thử giao diện chạy theo đồng hồ giả, còn kho offline đọc ghi tệp theo đồng hồ thật. Mỗi nhịp cho 25 ms thật thì lúc
/// máy rảnh là đủ, lúc máy bận thì đồng hồ giả chạy trước: màn chưa kịp đổi, hạn chờ 3 giây của kho hết sớm, bài hỏng oan,
/// mỗi lượt một bài khác nhau.
///
/// Gọi ở đầu main(): từ đó mọi runAsync đợi kho đọc ghi xong mới trả về, máy nhanh hay chậm bài thử chạy như nhau.
/// Giả ổ đĩa chậm: đặt SBOX_TEST_DISK_MS, mỗi lệnh đọc ghi của kho chậm thêm bấy nhiêu mili giây.
void waitForStoreDisk() {
  _StoreDiskBinding();
  setUpAll(() => IOOverrides.global = _StoreDisk());
  tearDownAll(() => IOOverrides.global = null);
}

/// Số lệnh đọc ghi của kho đang dở.
int _busy = 0;
final _lag = Duration(milliseconds: int.parse(Platform.environment['SBOX_TEST_DISK_MS'] ?? '0'));

class _StoreDiskBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  Future<T?> runAsync<T>(Future<T> Function() callback) => super.runAsync(() async {
        final result = await callback();
        final waited = Stopwatch()..start();
        while (_busy > 0) {
          if (waited.elapsed > const Duration(minutes: 1)) throw StateError('kho offline chưa đọc ghi xong sau 1 phút');
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return result;
      });
}

/// Chạy [io] theo đồng hồ thật và đếm tới lúc xong. App nhận kết quả theo đồng hồ của nó (nhịp sau), như khi không đếm.
Future<T> _count<T>(Future<T> Function() io) {
  final result = Completer<T>();
  _busy++;
  Zone.root.run(() async {
    try {
      await Future<void>.delayed(_lag);
      result.complete(await io());
    } catch (e, s) {
      result.completeError(e, s);
    } finally {
      _busy--;
    }
  });
  return result.future;
}

final class _StoreDisk extends IOOverrides {
  static bool _mine(String path) => path.contains('sbox_offline');

  @override
  File createFile(String path) => _mine(path) ? _StoreFile(super.createFile(path)) : super.createFile(path);

  @override
  Directory createDirectory(String path) => _mine(path) ? _StoreFolder(super.createDirectory(path)) : super.createDirectory(path);
}

/// Chỉ có những lệnh kho đang dùng: kho dùng thêm lệnh mới thì bài thử báo thiếu ngay, thêm vào đây.
class _StoreFile implements File {
  _StoreFile(this._file);
  final File _file;

  @override
  String get path => _file.path;
  @override
  Future<bool> exists() => _count(_file.exists);
  @override
  Future<String> readAsString({Encoding encoding = utf8}) => _count(() => _file.readAsString(encoding: encoding));
  @override
  Future<File> writeAsString(String contents, {FileMode mode = FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      _count(() => _file.writeAsString(contents, mode: mode, encoding: encoding, flush: flush));
  @override
  Future<File> rename(String newPath) => _count(() => _file.rename(newPath));
  @override
  Future<File> copy(String newPath) => _count(() => _file.copy(newPath));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StoreFolder implements Directory {
  _StoreFolder(this._folder);
  final Directory _folder;

  @override
  String get path => _folder.path;
  @override
  Future<bool> exists() => _count(_folder.exists);
  @override
  Future<Directory> create({bool recursive = false}) => _count(() => _folder.create(recursive: recursive));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
