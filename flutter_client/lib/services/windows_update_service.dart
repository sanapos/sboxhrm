import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/sbox_app_variant.dart';
import '../l10n/app_tr.dart';
import '../widgets/notification_overlay.dart';
import 'api_service.dart';

/// Bản phát hành Windows đọc từ máy chủ.
class WindowsRelease {
  const WindowsRelease({required this.name, required this.code, required this.url, this.notes, this.force = false});

  final String name;
  final int code;
  final Uri url;
  final String? notes;
  final bool force;

  /// null khi máy chủ chưa có bản nào, hoặc link tải không cùng máy chủ đang dùng.
  static WindowsRelease? parse(Object? body, String baseUrl) {
    if (body is! Map || body['isSuccess'] != true || body['data'] is! Map) return null;
    final d = body['data'] as Map;
    final code = (d['versionCode'] as num?)?.toInt() ?? 0;
    final url = Uri.tryParse(d['downloadUrl']?.toString() ?? '');
    if (code <= 0 || url == null || url.host.isEmpty || url.host != Uri.tryParse(baseUrl)?.host) return null;
    return WindowsRelease(
      name: d['versionName']?.toString() ?? '$code',
      code: code,
      url: url,
      notes: d['releaseNotes']?.toString(),
      force: d['forceUpdate'] == true,
    );
  }
}

/// Bản Windows không có CH Play: hỏi máy chủ lúc mở app và mỗi 12 giờ, có bản mới thì báo.
/// App không tự cài — người dùng bấm tải bộ cài rồi mở, tránh thay tệp giữa lúc đang bán.
class WindowsUpdateService {
  WindowsUpdateService._();
  static final instance = WindowsUpdateService._();

  Timer? _timer;
  int _announced = 0;

  void start(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.windows || _timer != null) return;
    _timer = Timer.periodic(const Duration(hours: 12), (_) => _check(null));
    unawaited(_check(context));
  }

  Future<WindowsRelease?> _newer() async {
    try {
      final app = SboxAppVariant.standalonePos ? 'pos' : 'sbox';
      final res = await http
          .get(Uri.parse('${ApiService.baseUrl}/api/app/windows-release?app=$app'))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return null;
      final r = WindowsRelease.parse(jsonDecode(utf8.decode(res.bodyBytes)), ApiService.baseUrl);
      final mine = int.tryParse((await PackageInfo.fromPlatform()).buildNumber) ?? 0;
      return r != null && mine > 0 && r.code > mine ? r : null;
    } catch (e) {
      debugPrint('WindowsUpdateService: $e');
      return null;
    }
  }

  Future<void> _check(BuildContext? context) async {
    final r = await _newer();
    if (r == null || r.code == _announced) return;
    _announced = r.code;
    // Đang bán giữa ca: chỉ nhắc nhẹ, không bật hộp che màn hình.
    if (context == null || !context.mounted) {
      NotificationOverlayManager().showInfo(
        title: 'Có bản SBOX mới ${r.name}',
        message: tr('Tắt rồi mở lại app để tải bản mới.'),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('Có bản mới ${r.name}')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460, maxHeight: 320),
          child: SingleChildScrollView(
            child: Text([
              if ((r.notes ?? '').trim().isNotEmpty) r.notes!.trim(),
              tr('Tải bộ cài về, đóng SBOX rồi mở bộ cài. Dữ liệu trên máy được giữ nguyên.'),
            ].join('\n\n')),
          ),
        ),
        actions: [
          if (!r.force) TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Để sau'))),
          FilledButton(
            onPressed: () {
              Navigator.pop(ctx);
              launchUrl(r.url, mode: LaunchMode.externalApplication);
            },
            child: Text(tr('Tải bản mới')),
          ),
        ],
      ),
    );
  }
}
