import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zkteco_flutter_client/l10n/app_tr.dart';

import '../../content/app_legal_pages.dart';
import '../../services/api_service.dart';
import '../../theme/sbox_tokens.dart';
import '../sbox/sbox_basics.dart';

/// Bản web, đầu trang «Máy in cloud»: trình duyệt không nối thẳng được máy in → cần Trình máy in cửa hàng trên máy
/// tính Windows đang cắm máy in. Trước đây bản web chỉ sang tab «Trên máy này» (web không có tab đó) và cho bật
/// «Chia sẻ máy in của thiết bị này» dù trình duyệt không in hộ được.
class PosWebPrintAgentCard extends StatefulWidget {
  const PosWebPrintAgentCard({super.key, this.loadRelease, this.openUrl});

  /// Bản trình in đăng trên máy chủ (mặc định hỏi API) — test thay.
  final Future<Map<String, dynamic>> Function()? loadRelease;
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<PosWebPrintAgentCard> createState() => _PosWebPrintAgentCardState();
}

class _PosWebPrintAgentCardState extends State<PosWebPrintAgentCard> {
  bool _loading = true;
  Uri? _url;
  String _version = '';
  int _bytes = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    Map<String, dynamic> res;
    try {
      res = await (widget.loadRelease ?? ApiService().getPrintAgentRelease)();
    } catch (_) {
      res = const {};
    }
    if (!mounted) return;
    final d = res['data'];
    setState(() {
      _loading = false;
      // Có tệp cài thật mới mời tải (máy chủ trả dung lượng khi tệp nằm sẵn).
      if (res['isSuccess'] == true && d is Map && d['fileBytes'] is num) {
        _url = Uri.tryParse(d['downloadUrl']?.toString() ?? '');
        _version = d['versionName']?.toString() ?? '';
        _bytes = (d['fileBytes'] as num).toInt();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    const body = TextStyle(fontSize: 13, height: 1.4, color: SboxColors.brand800);
    final url = _url;
    return Card(
      color: SboxColors.brand50,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.desktop_windows_outlined, color: SboxColors.brand700),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tr('In từ trình duyệt cần Trình máy in cửa hàng'),
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: SboxColors.brand800)),
                  const SizedBox(height: 4),
                  Text(tr('Cài trên máy tính Windows nối với máy in (USB hoặc cùng mạng LAN) rồi đăng nhập một lần: máy in hiện ở danh sách bên dưới, web, điện thoại và máy tính bảng của cửa hàng đều in được.'),
                      style: body),
                  const SizedBox(height: 4),
                  Text(tr('Cài ngay trên máy đang mở web thì phiếu in thẳng, không chờ máy chủ.'), style: body),
                  const SizedBox(height: 10),
                  if (_loading || url != null)
                    Wrap(
                      spacing: 12,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SboxButton(
                          label: tr('Tải trình máy in (Windows)'),
                          icon: Icons.download_rounded,
                          size: SboxButtonSize.sm,
                          loading: _loading,
                          onPressed: url == null ? null : () => unawaited(_open(url)),
                        ),
                        if (url != null)
                          Text(
                            tr('Bản $_version · ${(_bytes / (1024 * 1024)).round()} MB'),
                            style: const TextStyle(fontSize: 12, color: SboxColors.slate600),
                          ),
                      ],
                    )
                  else
                    Text(
                      tr('Máy chủ này chưa đăng tệp cài — gọi ${AppLegalPages.hotline} để được gửi.'),
                      style: body.copyWith(fontWeight: FontWeight.w600),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Mở ngay trong tab này: máy chủ trả tệp đính kèm nên trang vẫn giữ nguyên, trình duyệt không chặn cửa sổ bật lên.
  Future<bool> _open(Uri url) =>
      (widget.openUrl ?? (u) => launchUrl(u, webOnlyWindowName: '_self'))(url);
}
