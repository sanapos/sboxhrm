import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_tr.dart';
import '../services/api_service.dart';
import '../services/shared_http_client.dart';
import '../widgets/in_app_image_viewer.dart';

/// Ảnh cửa hàng tải lên (nhân viên, chấm công, chứng từ, tin nội bộ…) chỉ xem được khi đã đăng nhập đúng cửa hàng:
/// đi qua /api/upload/serve kèm mã đăng nhập, không mở thẳng đường tĩnh /stores/… như trước.
Widget storeImage(
  String url, {
  double? width,
  double? height,
  BoxFit? fit,
  int? cacheWidth,
  ImageErrorWidgetBuilder? errorBuilder,
}) {
  if (url.trim().toLowerCase().startsWith('data:image')) {
    try {
      return Image.memory(base64Decode(url.substring(url.indexOf(',') + 1)),
          width: width, height: height, fit: fit, cacheWidth: cacheWidth, errorBuilder: errorBuilder);
    } catch (_) {
      // Rơi xuống dưới: tải lỗi thì hiện errorBuilder.
    }
  }
  final api = ApiService();
  final full = api.getFileUrl(url);
  return Image.network(full,
      width: width, height: height, fit: fit, cacheWidth: cacheWidth, headers: api.imageHeadersFor(full), errorBuilder: errorBuilder);
}

/// Mở ảnh ngay trong app; PDF và tệp khác mở bằng trình duyệt / phần mềm ngoài qua link tạm có chữ ký.
Future<void> openStoreFile(BuildContext context, String url, {List<String>? gallery, String title = 'Đính kèm'}) =>
    openAttachmentInApp(context, apiService: ApiService(), url: url, galleryUrls: gallery, title: title);

/// Link mở được ở ngoài app (nơi không gửi kèm đăng nhập). null nếu không lấy được.
Future<Uri?> storeFileExternalUri(String url, {http.Client? client}) async {
  final api = ApiService();
  final raw = Uri.tryParse(url.trim());
  if (raw != null && const {'mailto', 'tel', 'sms'}.contains(raw.scheme)) return raw;
  final full = api.getFileUrl(url);
  final uri = Uri.tryParse(full);
  if (uri == null || full.isEmpty) return null;
  final path = uri.queryParameters['path'];
  if (!full.startsWith('${ApiService.baseUrl}/api/upload/serve') || path == null) return uri;
  try {
    final r = await (client ?? sharedHttpClient)
        .get(Uri.parse('${ApiService.baseUrl}/api/upload/link?path=${Uri.encodeQueryComponent(path)}'), headers: api.imageAuthHeaders)
        .timeout(const Duration(seconds: 20));
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    if (data is! Map || data['isSuccess'] != true) return null;
    final body = data['data'];
    final signed = body is Map ? '${body['url'] ?? ''}' : '';
    return signed.isEmpty ? null : Uri.parse('${ApiService.baseUrl}$signed');
  } catch (_) {
    return null;
  }
}

Future<void> launchStoreFile(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  var ok = false;
  try {
    final uri = await storeFileExternalUri(url);
    ok = uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    ok = false;
  }
  if (!ok) messenger?.showSnackBar(SnackBar(content: Text(tr('Không mở được tệp đính kèm'))));
}
