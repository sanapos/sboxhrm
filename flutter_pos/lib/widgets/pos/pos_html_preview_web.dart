import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import '../../theme/sbox_tokens.dart';
import '../../utils/pos_html_sanitize.dart';
import 'package:web/web.dart' as web;

Widget buildPosHtmlPreview(String htmlDocument, {bool? a4Paper}) {
  final t = htmlDocument.toLowerCase();
  final a4 = a4Paper ??
      (t.contains('a4') ||
          t.contains('210mm') ||
          t.contains('times new roman') ||
          t.contains('báo giá') ||
          t.contains('hợp đồng'));
  if (!a4) return _PosHtmlIframe(html: htmlDocument);
  return ColoredBox(
    color: SboxColors.slate200,
    child: Scrollbar(
      thumbVisibility: true,
      child: SingleChildScrollView(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(8),
          child: SizedBox(
            width: 794,
            height: 1123,
            child: _PosHtmlIframe(html: htmlDocument),
          ),
        ),
      ),
    ),
  );
}

Future<void> printPosHtmlDocument(String htmlDocument) async {
  // Tab in mở bằng blob: cùng origin app, không sandbox được → làm sạch mẫu (script / on…= / javascript:).
  final blob = web.Blob(
    [posSanitizeTemplateHtml(htmlDocument).toJS].toJS,
    web.BlobPropertyBag(type: 'text/html;charset=utf-8'),
  );
  final url = web.URL.createObjectURL(blob);
  final win = web.window.open(url, '_blank');
  if (win != null) {
    // Cho iframe/document tải xong rồi mở hộp thoại in.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    win.print();
  }
  web.URL.revokeObjectURL(url);
}

class _PosHtmlIframe extends StatefulWidget {
  const _PosHtmlIframe({required this.html});

  final String html;

  @override
  State<_PosHtmlIframe> createState() => _PosHtmlIframeState();
}

class _PosHtmlIframeState extends State<_PosHtmlIframe> {
  late final String _viewType;

  @override
  void initState() {
    super.initState();
    _viewType = 'pos-html-${widget.html.hashCode}-${DateTime.now().millisecondsSinceEpoch}';
    ui_web.platformViewRegistry.registerViewFactory(_viewType, (_) {
      final iframe = web.document.createElement('iframe') as web.HTMLIFrameElement
        ..style.border = 'none'
        ..style.width = '100%'
        ..style.height = '100%'
        // Xem trước không cần script: chặn script trong mẫu / dữ liệu chứng từ chạy
        // cùng origin app (đọc token localStorage).
        ..setAttribute('sandbox', 'allow-same-origin')
        ..srcdoc = widget.html.toJS;
      return iframe;
    });
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
