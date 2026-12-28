import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:win32/win32.dart';

class LocalSecret {
  LocalSecret._();

  static const prefix = 'dpapi1:';
  static const _uiForbidden = 0x1;

  /// Lỗi mã hóa → trả nguyên văn: thà lưu như bản cũ còn hơn mất phiên / đơn chưa gửi.
  static String wrap(String plain) {
    if (!Platform.isWindows || plain.isEmpty) return plain;
    try {
      final out = _crypt(utf8.encode(plain), protect: true);
      return out == null ? plain : '$prefix${base64Encode(out)}';
    } catch (e) {
      debugPrint('LocalSecret.wrap: $e');
      return plain;
    }
  }

  /// Dữ liệu bản cũ (chưa mã hóa) trả nguyên. Không giải được (đổi máy / đổi tài khoản Windows) → null.
  static String? unwrap(String? stored) {
    if (stored == null || !stored.startsWith(prefix)) return stored;
    if (!Platform.isWindows) return null;
    try {
      final out = _crypt(base64Decode(stored.substring(prefix.length)), protect: false);
      return out == null ? null : utf8.decode(out);
    } catch (e) {
      debugPrint('LocalSecret.unwrap: $e');
      return null;
    }
  }

  static Uint8List? _crypt(Uint8List input, {required bool protect}) {
    final data = calloc<Uint8>(input.length);
    final inBlob = calloc<CRYPT_INTEGER_BLOB>();
    final outBlob = calloc<CRYPT_INTEGER_BLOB>();
    try {
      data.asTypedList(input.length).setAll(0, input);
      inBlob.ref
        ..cbData = input.length
        ..pbData = data;
      final ok = protect
          ? CryptProtectData(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob)
          : CryptUnprotectData(inBlob, nullptr, nullptr, nullptr, nullptr, _uiForbidden, outBlob);
      if (ok == 0) return null;
      final result = Uint8List.fromList(outBlob.ref.pbData.asTypedList(outBlob.ref.cbData));
      LocalFree(outBlob.ref.pbData);
      return result;
    } finally {
      calloc.free(data);
      calloc.free(inBlob);
      calloc.free(outBlob);
    }
  }
}
