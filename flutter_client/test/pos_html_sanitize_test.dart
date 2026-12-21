import 'package:flutter_test/flutter_test.dart';
import 'package:zkteco_flutter_client/utils/pos_html_sanitize.dart';

void main() {
  test('bỏ script, khung nhúng, on…= và URL javascript: trong mẫu in', () {
    const evil = '<p>Xin chào {Ten_Khach_Hang}</p>'
        '<script>fetch("/x?t="+localStorage.token)</script>'
        '<scr<script></script>ipt>alert(1)</script>'
        '<img src="x" onerror="alert(1)"><img src=x/onerror=alert(2)>'
        '<iframe src="https://evil"></iframe><object data="x"></object><embed src="x">'
        '<a href="jav&#x61;script:alert(3)">a</a><a href=" java\tscript:alert(4)">b</a>'
        '<a href="data:text/html,<script>alert(5)</script>">c</a>'
        '<svg onload=alert(6)><set attributeName="onmouseover" to="alert(7)"/></svg>'
        '<style><img title="</style><img src=x onerror=alert(8)>"></style>'
        '<base href="https://evil/">';
    final out = posSanitizeTemplateHtml(evil);
    final low = out.toLowerCase();
    expect(low, isNot(contains('<script')));
    expect(low, isNot(contains('onerror')));
    expect(low, isNot(contains('onload')));
    expect(low, isNot(contains('<iframe')));
    expect(low, isNot(contains('<object')));
    expect(low, isNot(contains('<embed')));
    expect(low, isNot(contains('<base')));
    expect(low, isNot(contains('<set')));
    expect(low, isNot(contains('javascript')));
    expect(low, isNot(contains('jav&#x61;script')));
    expect(low, isNot(contains('data:text/html')));
    expect(out, contains('Xin chào {Ten_Khach_Hang}'));
  });

  test('giữ nguyên mẫu hợp lệ: chú thích, CSS, ảnh data:image, liên kết https', () {
    const ok = '<!--POS_A4_V12--><style>.t{font-family:"Times New Roman"}</style>'
        '<meta charset="utf-8">'
        '<table><!--BEGIN_ITEMS--><tr><td>{Ten_Hang_Hoa}</td></tr><!--END_ITEMS--></table>'
        '<img class="sbox-img" src="data:image/png;base64,AAAA" style="width:40px">'
        '<a href="https://sboxpos.com">sboxpos.com</a>';
    expect(posSanitizeTemplateHtml(ok), ok);
  });
}
