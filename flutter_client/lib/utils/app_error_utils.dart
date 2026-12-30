import 'dart:async';

import 'package:flutter/foundation.dart';

import 'navigation_notifier.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

/// Phân loại lỗi để hiển thị thông báo dễ hiểu (mạng / timeout / khác).
enum AppErrorKind {
  network,
  timeout,
  server,
  unknown,
}

class AppErrorInfo {
  final AppErrorKind kind;
  final String title;
  final String message;
  final String? technicalHint;

  const AppErrorInfo({
    required this.kind,
    required this.title,
    required this.message,
    this.technicalHint,
  });
}

class AppErrorUtils {
  AppErrorUtils._();

  static AppErrorKind classify(Object error) {
    final s = error.toString().toLowerCase();
    if (error is StackOverflowError || s.contains('stack overflow')) {
      return AppErrorKind.unknown;
    }
    if (_isNetworkErrorText(s)) return AppErrorKind.network;
    if (error is TimeoutException || s.contains('timeoutexception')) {
      return AppErrorKind.timeout;
    }
    if (s.contains('500') ||
        s.contains('502') ||
        s.contains('503') ||
        s.contains('internal server')) {
      return AppErrorKind.server;
    }
    return AppErrorKind.unknown;
  }

  static bool _isNetworkErrorText(String s) {
    return s.contains('socketexception') ||
        s.contains('clientexception') ||
        s.contains('failed host lookup') ||
        s.contains('network is unreachable') ||
        s.contains('connection refused') ||
        s.contains('connection closed') ||
        s.contains('connection reset') ||
        s.contains('no address associated with hostname') ||
        s.contains('software caused connection abort') ||
        s.contains('network error') ||
        s.contains('mất kết nối') ||
        s.contains('không có mạng');
  }

  static bool isNetworkError(Object error) =>
      classify(error) == AppErrorKind.network;

  static String userMessage(Object error) => _ownMessage(error) ?? fromException(error).message;

  static final _vietnamese = RegExp('[ăâđêôơưĂÂĐÊÔƠƯàảãạáằẳẵặắầẩẫậấèẻẽẹéềểễệếìỉĩịíòỏõọóồổỗộốờởỡợớùủũụúừửữựứỳỷỹỵý]');
  static final _technical = RegExp(r'Exception|Error|errno|://');

  /// Câu tiếng Việt có dấu, không lẫn mã lỗi của hệ thống: đưa thẳng lên màn hình được.
  static bool isPlainVietnamese(String s) =>
      s.isNotEmpty && s.length <= 240 && _vietnamese.hasMatch(s) && !_technical.hasMatch(s);

  /// Câu tiếng Việt do chính app hoặc máy chủ báo (`throw Exception('Không tải được …')`) nói rõ hơn câu chung.
  static String? _ownMessage(Object error) {
    if (error is! Exception) return null;
    final s = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
    return isPlainVietnamese(s) ? s : null;
  }

  static String title(Object error) => fromException(error).title;

  /// Vì sao không dùng được camera: đọc mã lỗi của trình duyệt và của hệ máy, không đưa mã đó lên màn hình.
  static String cameraMessage(Object error) {
    final s = error.toString().toLowerCase();
    bool has(List<String> xs) => xs.any(s.contains);
    if (has(['notallowed', 'denied', 'permission', 'restricted'])) {
      return kIsWeb
          ? tr('Trình duyệt đang chặn camera. Bấm biểu tượng ổ khóa cạnh địa chỉ trang, cho phép Camera rồi thử lại.')
          : tr('App chưa được dùng camera. Mở Cài đặt của máy, cho phép Camera rồi thử lại.');
    }
    if (has(['notfound', 'no element', 'no camera'])) return tr('Không tìm thấy camera trên máy này.');
    if (has(['notreadable', 'trackstart', 'in use', 'inuse'])) return tr('App khác đang dùng camera. Đóng app đó rồi thử lại.');
    return tr('Camera chưa mở được. Đóng app rồi mở lại, hoặc khởi động lại máy.');
  }

  static AppErrorInfo fromException(Object error, {String? context}) {
    final kind = classify(error);
    final hint = _technicalHint(error);
    final s = error.toString().toLowerCase();

    if (error is StackOverflowError || s.contains('stack overflow')) {
      return AppErrorInfo(
        kind: AppErrorKind.unknown,
        title: 'Giao diện quá tải',
        message: tr('Ứng dụng gặp sự cố hiển thị. Đóng app hoàn toàn (vuốt khỏi đa nhiệm) rồi mở lại.'),
        technicalHint: hint,
      );
    }

    switch (kind) {
      case AppErrorKind.network:
        return AppErrorInfo(
          kind: kind,
          title: 'Mất kết nối mạng',
          message: tr('Không thể kết nối máy chủ. Vui lòng bật Wi-Fi hoặc 4G rồi thử lại.'),
          technicalHint: hint,
        );
      case AppErrorKind.timeout:
        return AppErrorInfo(
          kind: kind,
          title: 'Máy chủ không phản hồi',
          message: tr('Yêu cầu quá lâu không nhận được phản hồi. Kiểm tra mạng và thử lại.'),
          technicalHint: hint,
        );
      case AppErrorKind.server:
        return AppErrorInfo(
          kind: kind,
          title: 'Máy chủ đang gặp sự cố',
          message: tr('Máy chủ chưa làm được việc này. Thử lại sau ít phút.'),
          technicalHint: hint,
        );
      case AppErrorKind.unknown:
        return AppErrorInfo(
          kind: kind,
          title: 'Ứng dụng gặp sự cố',
          message: context != null && context.isNotEmpty
              ? context
              : 'Đã xảy ra lỗi không mong muốn. Vui lòng thử lại hoặc mở lại ứng dụng.',
          technicalHint: hint,
        );
    }
  }

  static String? _technicalHint(Object error) {
    var raw = error.toString().trim();
    raw = raw.replaceFirst(RegExp(r'^Exception:\s*'), '');
    raw = raw.replaceFirst(RegExp(r'^Error:\s*'), '');
    final screen = NavigationNotifier.currentScreenLabel.value?.trim();
    if (screen != null && screen.isNotEmpty) {
      raw = raw.isEmpty ? 'Màn: $screen' : 'Màn: $screen · $raw';
    }
    if (raw.isEmpty) return null;
    const maxLen = 180;
    if (raw.length > maxLen) {
      return '${raw.substring(0, maxLen)}…';
    }
    return raw;
  }

  static void logFlutterError(FlutterErrorDetails details) {
    final ex = details.exception;
    final info = fromException(ex);
    final screen = NavigationNotifier.currentScreenLabel.value;
    debugPrint(
      '🛑 APP_ERROR [${info.kind.name}] ${details.library ?? "?"} '
      '${screen != null ? "màn=$screen " : ""}'
      '${details.context ?? ""}',
    );
    debugPrint('   → ${info.technicalHint ?? ex}');
    if (kDebugMode && details.stack != null) {
      debugPrint(details.stack.toString());
    }
  }

  static Map<String, dynamic> apiFailure(
    Object error, {
    String? fallbackMessage,
  }) {
    final info = fromException(error);
    debugPrint('🌐 API error [${info.kind.name}]: $error');
    final message = info.kind == AppErrorKind.unknown &&
            fallbackMessage != null &&
            fallbackMessage.isNotEmpty
        ? fallbackMessage
        : info.message;
    return {
      'isSuccess': false,
      'success': false,
      'message': message,
      'errorKind': info.kind.name,
    };
  }
}
