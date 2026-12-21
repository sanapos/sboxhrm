/// Làm sạch HTML mẫu in do người dùng lưu trước khi nhúng vào trang CÙNG origin app không sandbox
/// (khung soạn A4 trên web cần script của chính nó nên không sandbox được): mẫu chứa `<script>`, thuộc tính
/// `on…=` hay URL `javascript:` sẽ chạy trong origin app và đọc được token đăng nhập.
///
/// Bỏ: khối script / khung nhúng (iframe, object, embed…), thẻ lẻ của chúng, mọi thuộc tính `on…=`, thuộc tính
/// có URL `javascript:` / `vbscript:` / `data:` (trừ `data:image/…`), `srcdoc`. Giữ nguyên chú thích
/// (`<!--BEGIN_ITEMS-->`, `<!--POS_A4_V…-->`), CSS, ảnh, chữ `{Truong}`.
///
/// Các bước chạy trên toàn chuỗi (không chỉ trong thẻ) để không lọt kiểu `<style><img title="</style>…">`.
String posSanitizeTemplateHtml(String html) {
  if (html.isEmpty) return html;
  var s = html;
  String prev;
  // Lặp tới khi ổn định — chặn kiểu lồng `<scr<script></script>ipt>`.
  do {
    prev = s;
    s = s.replaceAll(_blockRe, '');
    s = s.replaceAll(_loneTagRe, '');
  } while (s != prev);
  s = s.replaceAllMapped(_eventAttrRe, (m) => m[1]!);
  s = s.replaceAllMapped(_attrRe, (m) {
    final name = m[2]!.toLowerCase();
    // Nhóm 3 / 4 / 5: giá trị nháy kép / nháy đơn / không nháy.
    final value = m[3] ?? m[4] ?? m[5] ?? '';
    return _dangerousAttr(name, value) ? m[1]! : m[0]!;
  });
  return s;
}

const _blockTags =
    'script|iframe|frame|frameset|object|embed|applet|base|portal|noscript|noembed|noframes|xmp|plaintext';

final _blockRe = RegExp(
  '<($_blockTags)\\b[^>]*>[\\s\\S]*?</\\1\\s*>',
  caseSensitive: false,
);

/// Thẻ lẻ (mở / đóng thiếu cặp) của các thẻ trên + SVG đổi thuộc tính bằng hoạt ảnh. Giữ `<meta>` (charset);
/// meta refresh tới `javascript:` đã bị bỏ thuộc tính ở bước dưới.
final _loneTagRe = RegExp(
  '</?(?:$_blockTags|set|animate|animatemotion|animatetransform|handler|listener)\\b[^>]*>?',
  caseSensitive: false,
);

/// `onerror=…` đứng sau khoảng trắng, `/` hoặc dấu nháy (thuộc tính dính liền giá trị trước).
final _eventAttrRe = RegExp(
  '([\\s/"\'])on[a-z][a-z0-9_:-]*\\s*=\\s*(?:"[^"]*"|\'[^\']*\'|[^\\s>]*)',
  caseSensitive: false,
);

final _attrRe = RegExp(
  '([\\s/"\'])([a-z][a-z0-9_:-]*)\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>"\'][^\\s>]*))',
  caseSensitive: false,
);

const _urlAttrs = {
  'href',
  'src',
  'action',
  'formaction',
  'xlink:href',
  'data',
  'background',
  'poster',
  'lowsrc',
  'dynsrc',
};

bool _dangerousAttr(String name, String rawValue) {
  if (name == 'srcdoc') return true;
  final v = _normalizeUrl(rawValue);
  if (v.contains('javascript:') || v.contains('vbscript:')) return true;
  if (_urlAttrs.contains(name) && v.startsWith('data:') && !v.startsWith('data:image/')) {
    return true;
  }
  return false;
}

/// Giải mã thực thể (`&#106;`, `&#x6A;`, `&colon;`…) và bỏ khoảng trắng / ký tự điều khiển như trình duyệt
/// trước khi xét giao thức — `jav&#x61;script:` hay `java\tscript:` vẫn chạy được trên trình duyệt.
String _normalizeUrl(String raw) {
  var v = raw.replaceAllMapped(
    RegExp(r'&#x([0-9a-f]+);?', caseSensitive: false),
    (m) => _char(int.tryParse(m[1]!, radix: 16)),
  );
  v = v.replaceAllMapped(RegExp(r'&#(\d+);?'), (m) => _char(int.tryParse(m[1]!)));
  v = v
      .replaceAll(RegExp(r'&colon;?', caseSensitive: false), ':')
      .replaceAll(RegExp(r'&(?:tab|newline);?', caseSensitive: false), '');
  v = v.replaceAll(RegExp(r'[\x00-\x20\x7f]'), '');
  return v.toLowerCase();
}

String _char(int? code) {
  if (code == null || code < 0 || code > 0x10FFFF) return '';
  return String.fromCharCode(code);
}
