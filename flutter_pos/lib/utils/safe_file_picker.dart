import 'dart:async';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../l10n/app_tr.dart';
import '../widgets/notification_overlay.dart';
import 'image_compress.dart';

/// Android: bọc FilePicker cho mọi chỗ «chọn ảnh» trong app. Gọi một lần lúc khởi động, sau `ensureInitialized`.
void installSafeFilePicker() {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  if (FilePicker.platform is SafeFilePicker) return;
  FilePicker.platform = SafeFilePicker(FilePicker.platform);
}

/// Hai lỗi của plugin file_picker trên Android khi chọn ảnh (`FileType.image`):
/// - Chỉ gọi ứng dụng Thư viện ảnh. Máy POS (Sunmi T1 …) không có ứng dụng này → plugin ném lỗi, bấm nút không
///   thấy gì. Ở đây chuyển sang trình quản lý tệp của máy.
/// - Tự nén JPEG chất lượng 30 và ghi vào thư mục Pictures: ảnh mờ, logo nền trong suốt thành nền đen, máy
///   Android 10 trở xuống chưa cấp quyền bộ nhớ thì văng app. Ở đây lấy ảnh gốc (nơi gọi tự nén khi gửi), riêng
///   HEIC đổi sang JPEG vì máy chủ / gói image không đọc được.
class SafeFilePicker extends FilePicker {
  SafeFilePicker(this.inner);

  final FilePicker inner;

  static const imageExtensions = ['jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp', 'heic', 'heif'];
  static const videoExtensions = ['mp4', 'webm', 'mov', 'mkv', '3gp'];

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
    Future<FilePickerResult?> pick(FileType t, List<String>? ext) => inner.pickFiles(
          dialogTitle: dialogTitle,
          initialDirectory: initialDirectory,
          type: t,
          allowedExtensions: ext,
          onFileLoading: onFileLoading,
          allowCompression: false,
          compressionQuality: 0,
          allowMultiple: allowMultiple,
          withData: withData,
          withReadStream: withReadStream,
          lockParentWindow: lockParentWindow,
          readSequential: readSequential,
        );

    final fallback = switch (type) {
      FileType.image => imageExtensions,
      FileType.video => videoExtensions,
      FileType.media => const [...imageExtensions, ...videoExtensions],
      _ => null,
    };
    FilePickerResult? r;
    try {
      r = await pick(type, allowedExtensions);
    } on PlatformException catch (e) {
      if (e.code == 'already_active') return null; // bấm hai lần khi hộp chọn đang mở
      if (e.code != 'invalid_format_type') rethrow;
      if (fallback == null) return _noPicker();
      try {
        r = await pick(FileType.custom, fallback);
      } on PlatformException catch (e2) {
        if (e2.code != 'invalid_format_type') rethrow;
        return _noPicker();
      }
    }
    if (r == null || type != FileType.image) return r;
    return FilePickerResult([for (final f in r.files) await _heicToJpeg(f)]);
  }

  FilePickerResult? _noPicker() {
    NotificationOverlayManager().showError(
      title: tr('Không mở được thư viện ảnh'),
      message: tr('Máy này chưa có ứng dụng thư viện ảnh hoặc quản lý tệp. Cài một ứng dụng quản lý tệp, hoặc tải ảnh lên từ máy tính.'),
    );
    return null;
  }

  static Future<PlatformFile> _heicToJpeg(PlatformFile f) async {
    final raw = f.bytes;
    if (raw == null || !looksLikeHeic(raw)) return f;
    try {
      const maxEdge = 3000;
      final buffer = await ui.ImmutableBuffer.fromUint8List(raw);
      final codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (w, h) => w <= maxEdge && h <= maxEdge
            ? const ui.TargetImageSize()
            : (w >= h ? const ui.TargetImageSize(width: maxEdge) : const ui.TargetImageSize(height: maxEdge)),
      );
      final image = (await codec.getNextFrame()).image;
      final rgba = await image.toByteData();
      final w = image.width, h = image.height;
      image.dispose();
      codec.dispose();
      if (rgba == null) return f;
      final jpg = await compute(_encodeJpg, (rgba: rgba.buffer.asUint8List(), w: w, h: h));
      return PlatformFile(name: jpegFileName(f.name), size: jpg.length, bytes: jpg, identifier: f.identifier);
    } catch (_) {
      return f; // máy không giải mã được HEIC → giữ file gốc, nơi gọi tự báo
    }
  }

  static Uint8List _encodeJpg(({Uint8List rgba, int w, int h}) a) => img.encodeJpg(
        img.Image.fromBytes(width: a.w, height: a.h, bytes: a.rgba.buffer, numChannels: 4),
        quality: 90,
      );

  @override
  Future<bool?> clearTemporaryFiles() => inner.clearTemporaryFiles();

  @override
  Future<String?> getDirectoryPath({String? dialogTitle, bool lockParentWindow = false, String? initialDirectory}) =>
      inner.getDirectoryPath(
          dialogTitle: dialogTitle, lockParentWindow: lockParentWindow, initialDirectory: initialDirectory);

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) =>
      inner.saveFile(
        dialogTitle: dialogTitle,
        fileName: fileName,
        initialDirectory: initialDirectory,
        type: type,
        allowedExtensions: allowedExtensions,
        bytes: bytes,
        lockParentWindow: lockParentWindow,
      );
}
