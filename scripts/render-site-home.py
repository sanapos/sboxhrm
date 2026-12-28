"""
Dựng trang chủ SEO riêng cho từng tên miền ngay lúc deploy (bot không chạy JavaScript vẫn thấy đúng site).

home.html dùng chung cho sboxhrm.com (HRM) và sboxpos.com (POS); trước đây meta / canonical cố định là POS và
JavaScript mới đổi sang HRM → Google coi sboxhrm.com là bản trùng của sboxpos.com. Script này:
  - đặt <html data-site>, meta / canonical / Open Graph / Twitter / JSON-LD đúng site (giá trị khớp site-seo.js);
  - bỏ khối của site kia (mỗi trang chỉ còn một H1);
  - thêm liên kết «Bài viết» + khối bài viết nổi bật ghi sẵn vào HTML từ Seo/Seed/*.md (bot không chạy JS vẫn
    thấy liên kết /bai-viet/…);
  - HRM: khối «Quản lý máy chấm công trên điện thoại, MacBook và Cloud» trỏ các trang tính năng nền tảng;
  - menu «Tính năng» / «Gói dịch vụ» trỏ /tinh-nang, /bang-gia; khối «Giải pháp» liên kết các trang tính năng
    và khối «Tài liệu miễn phí» (/tai-lieu) — liên kết nội bộ bot đọc được;
  - FAQ hiển thị tĩnh + JSON-LD FAQPage khớp đúng nội dung hiển thị;
  - ghi robots.txt + sitemap.xml tĩnh đúng site (dự phòng khi nginx chưa trỏ về API);
  - thay home.html bằng giao diện mới (home-hrm.html / home-pos.html), trang dựng ở trên thành home-cu.html cho
    trình duyệt đời cũ — xem render_home_new.py.

Dùng: python scripts/render-site-home.py --site hrm|pos --web-dir flutter_client/build/web
"""
import argparse
import json
import pathlib
import re
import sys

from bs4 import BeautifulSoup

import render_home_new

SITES = {
    "hrm": {
        "origin": "https://sboxhrm.com",
        "brand": "SBOX HRM",
        # Giữ khớp homeSeo() trong flutter_client/web/site-seo.js (JS ghi đè meta lúc chạy).
        "title": "Phần mềm chấm công, tính lương & quản lý nhân sự | SBOX HRM",
        "description": "Phần mềm chấm công khuôn mặt, GPS, WiFi và máy ZKTeco; xếp ca, tính lương, BHXH, thuế TNCN tự động cho nhà hàng, chuỗi cửa hàng, nhà máy. Dùng thử miễn phí!",
        "keywords": "phần mềm chấm công, phần mềm tính lương, phần mềm quản lý nhân sự, phần mềm HRM, phần mềm chấm công miễn phí, app chấm công, chấm công khuôn mặt, chấm công qua điện thoại, chấm công GPS, chấm công WiFi, chấm công online, quản lý chấm công trên điện thoại, phần mềm chấm công trên MacBook, chấm công trên trình duyệt web, phần mềm chấm công không cần cài đặt, chấm công ZKTeco, máy chấm công khuôn mặt, máy chấm công vân tay, lắp đặt máy chấm công, phần mềm bảng lương, lương sản phẩm, lương theo ca, quản lý ca làm việc, nghỉ phép online, BHXH, thuế TNCN, phần mềm nhân sự nhà hàng, chuỗi cửa hàng, nhà máy, doanh nghiệp vừa và nhỏ, HRM Việt Nam, SBOX HRM, ADMS",
        "og_image": "https://sboxhrm.com/images/landing/screenshot-01.jpg",
        "og_image_alt": "Giao diện SBOX HRM – phần mềm quản lý nhân sự và chấm công",
        "theme": "#0C56D0",
        "articles_title": "Kiến thức chấm công & tính lương",
        "articles_sub": "Hướng dẫn chấm công, tính lương, bảo hiểm và quản lý nhân sự cho doanh nghiệp Việt Nam.",
        "solutions_title": "Giải pháp theo nhu cầu",
        "solutions_sub": "Chọn đúng phần bạn cần — mọi tính năng dùng chung một dữ liệu nhân viên, ca và bảng công.",
        # Khớp các trang type: feature trong src/ZKTecoADMS.Api/Seo/Seed/hrm-tn-*.md
        "solutions": [
            ("phan-mem-cham-cong-zkteco", "Chấm công máy ZKTeco qua Internet", "Máy ZKTeco tự đẩy dữ liệu qua ADMS, không cần IP tĩnh, mất mạng gửi bù."),
            ("cham-cong-khuon-mat-dien-thoai", "Chấm công khuôn mặt trên điện thoại", "Khuôn mặt + GPS + WiFi + khóa thiết bị — chống chấm hộ, không cần mua máy."),
            ("phan-mem-tinh-luong", "Tính lương tự động", "Ngày công, tăng ca, ngày lễ, phụ cấp, BHXH, thuế TNCN — phiếu lương trên app."),
            ("quan-ly-ca-lam-viec", "Xếp ca, quản lý ca làm việc", "Ca xoay, ca gãy, ca đêm; nhân viên đăng ký và đổi ca trên điện thoại."),
            ("quan-ly-nghi-phep-tang-ca", "Nghỉ phép, tăng ca online", "Đơn từ trên app, duyệt nhanh, tự trừ phép năm, tự vào bảng lương."),
            ("phan-mem-quan-ly-nhan-su", "Quản lý nhân sự", "Hồ sơ, phòng ban, sơ đồ tổ chức, tài liệu, tài sản cấp phát."),
        ],
        # Bài ghi sẵn lên trang chủ theo thứ tự này (slug chưa có trong Seed bị bỏ qua), thiếu thì lấy theo sortOrder.
        "featured_articles": [
            "phan-mem-quan-ly-may-cham-cong-la-gi", "cach-xem-du-lieu-may-cham-cong-tren-dien-thoai",
            "xem-cham-cong-tren-macbook", "cham-cong-cloud-co-an-toan-khong",
            "quan-ly-may-cham-cong-nhieu-chi-nhanh", "may-cham-cong-khong-can-may-tinh",
        ],
        # Khối nền tảng — khớp các trang type: feature hrm-tn-quan-ly-may-cham-cong / -may-cham-cong-dien-thoai /
        # -cham-cong-macbook / -cham-cong-cloud.
        "platform": [
            ("phan-mem-quan-ly-may-cham-cong", "Phần mềm quản lý máy chấm công", "Quản lý mọi máy vân tay, khuôn mặt ZKTeco ở nhiều chi nhánh: trạng thái máy, đồng bộ nhân viên, dữ liệu công tức thì."),
            ("quan-ly-may-cham-cong-tren-dien-thoai", "Quản lý máy chấm công trên điện thoại", "Xem ai đã chấm, ai đi trễ, duyệt đơn và xem bảng công ngay trên app Android, iOS — không cần IP tĩnh."),
            ("phan-mem-cham-cong-macbook", "Phần mềm chấm công cho MacBook", "Mở Safari, Chrome trên MacBook là dùng — không cần máy Windows, không cài đặt, không máy ảo."),
            ("phan-mem-cham-cong-cloud", "Phần mềm chấm công cloud", "Dữ liệu lưu trên máy chủ, truy cập mọi nơi qua HTTPS; đổi máy tính, hỏng ổ cứng không mất dữ liệu."),
        ],
        "resources_title": "Tài liệu nhân sự miễn phí",
        "resources": ["Mẫu bảng lương Excel 2026 tự tính BHXH, thuế TNCN", "Mẫu bảng chấm công theo tháng", "Checklist tiếp nhận nhân viên mới"],
        # Bổ sung vào FAQ trang chủ (FAQPage dựng lại từ đúng danh sách hiển thị).
        "faq_extra": [
            ("Phần mềm có tương thích với tất cả các dòng máy chấm công ZKTeco không?",
             "SBOX HRM kết nối các máy ZKTeco có chức năng ADMS / Push / Cloud Server (phần lớn máy vân tay, khuôn mặt đời mới). Máy đời cũ không có ADMS cần chuyển sang chấm công điện thoại; một số dòng firmware rút gọn chỉ hỗ trợ một phần lệnh từ xa. Gửi model máy qua Zalo 0973 024 042 để được kiểm tra miễn phí."),
            ("Mất mạng Internet thì dữ liệu chấm công có bị mất không?",
             "Không. Máy chấm công vẫn lưu bản ghi khi mất mạng và tự gửi bù lên SBOX khi có mạng lại."),
            ("Chấm công bằng điện thoại có chống được chấm công hộ không?",
             "Có. Mỗi lần chấm được xác minh khuôn mặt, vị trí GPS hoặc WiFi cửa hàng và đúng điện thoại đã được quản lý duyệt; ảnh chấm công được lưu để đối chiếu."),
            ("Phần mềm chấm công SBOX HRM có miễn phí không?",
             "Đăng ký là dùng thử miễn phí ngay, không cần thẻ thanh toán — chấm công, xếp ca và bảng lương trên dữ liệu thật. Khi dùng chính thức, chọn gói theo số nhân viên tại trang Bảng giá."),
            ("Có chấm công bằng GPS, WiFi trên điện thoại không cần máy chấm công không?",
             "Có. App chấm công SBOX HRM (Android, iOS) cho phép chấm công online bằng khuôn mặt kèm vị trí GPS hoặc WiFi của chi nhánh — phù hợp cửa hàng nhỏ, nhân viên thị trường, công trình."),
            ("Tính được lương theo ca, lương sản phẩm và tăng ca không?",
             "Được. Bảng lương tự tính theo ngày công, giờ công, lương theo ca, lương sản phẩm theo sản lượng, tăng ca, ngày lễ, phụ cấp, thưởng phạt, BHXH và thuế TNCN."),
            ("Quản lý chuỗi nhiều chi nhánh, cửa hàng được không?",
             "Được. Mỗi chi nhánh có ca, vị trí chấm công và quản lý riêng; chủ doanh nghiệp xem bảng công, bảng lương tập trung của cả chuỗi nhà hàng, cửa hàng hoặc nhà máy."),
            ("Dùng SBOX HRM trên MacBook, trình duyệt web được không?",
             "Được. SBOX HRM chạy trên trình duyệt web (Chrome, Safari, Edge, Cốc Cốc) nên dùng được trên MacBook, máy tính Windows và máy tính bảng mà không cần cài đặt; quản lý và nhân viên dùng thêm app trên Android, iOS để xem công, duyệt đơn và xem phiếu lương."),
            ("Đang dùng phần mềm chấm công cài trên máy tính thì chuyển sang SBOX HRM thế nào?",
             "Máy ZKTeco có ADMS (Push / Cloud Server) chỉ cần khai báo địa chỉ máy chủ SBOX là tự gửi dữ liệu qua Internet — không cần để một máy tính Windows bật ở văn phòng, không phải tải dữ liệu qua LAN hay USB. Xem công nhiều chi nhánh, chấm công điện thoại, đơn từ và tính lương đều trên một tài khoản."),
            ("Có xuất bảng công, bảng lương ra Excel không?",
             "Có. Bảng công, bảng lương, phiếu lương và các báo cáo đều xuất được Excel để gửi kế toán hoặc lưu trữ."),
        ],
    },
    "pos": {
        "origin": "https://sboxpos.com",
        "brand": "SBOX POS",
        "title": "Phần mềm bán hàng POS cho quán cafe, nhà hàng | SBOX POS",
        "description": "Phần mềm bán hàng SBOX POS: sơ đồ bàn, gọi món QR, phiếu bếp, quản lý kho, giá vốn, báo cáo doanh thu realtime. Dùng thử miễn phí, không cần thẻ — đăng ký ngay!",
        "keywords": "phần mềm POS, phần mềm bán hàng, POS đa ngành, POS F&B, POS nhà hàng, POS cà phê, POS bán lẻ, quản lý cửa hàng, sơ đồ bàn, in hóa đơn nhiệt, phiếu bếp, quản lý kho, báo cáo doanh thu, phần mềm quản lý siêu thị mini, phần mềm khuyến mãi, chương trình khuyến mãi, mua X tặng Y, in tem mã vạch, tem cân điện tử, bán hàng theo cân, quản lý hạn sử dụng, cảnh báo tồn kho, bảng giá sỉ lẻ, SBOX POS, máy POS Android",
        "og_image": "https://sboxpos.com/images/landing/pos/sbox-pos-og.jpg?v=3",
        "og_image_alt": "SBOX POS – phần mềm bán hàng trên máy POS, tablet và web",
        "theme": "#2E7D32",
        "articles_title": "Kiến thức bán hàng & quản lý cửa hàng",
        "articles_sub": "Kinh nghiệm vận hành quán cà phê, nhà hàng, cửa hàng bán lẻ: kho, giá vốn, sơ đồ bàn, khuyến mãi.",
        "solutions_title": "Giải pháp theo ngành",
        "solutions_sub": "SBOX POS có sẵn nghiệp vụ riêng cho từng mô hình kinh doanh.",
        # Khớp các trang type: feature trong src/ZKTecoADMS.Api/Seo/Seed/pos-tn-*.md
        "solutions": [
            ("phan-mem-quan-ly-quan-cafe", "Quán cà phê, trà sữa", "Order nhanh, size – topping, phiếu pha chế, định lượng và lãi từng ly."),
            ("phan-mem-quan-ly-nha-hang", "Nhà hàng, quán ăn", "Sơ đồ bàn, order tại bàn, phiếu bếp / màn hình bếp, đặt bàn, tách gộp bill."),
            ("phan-mem-ban-hang-cua-hang-ban-le", "Cửa hàng bán lẻ, tạp hóa", "Mã vạch, tồn kho, giá vốn, nhà cung cấp, công nợ, tích điểm, bảo hành."),
            ("phan-mem-quan-ly-spa-salon", "Spa, salon, phòng gym", "Lịch hẹn theo kỹ thuật viên, gói liệu trình trừ buổi, hoa hồng nhân viên."),
            ("goi-mon-qr-tai-ban", "Gọi món QR tại bàn", "Khách quét QR xem menu và gọi món, đơn về thẳng thu ngân và bếp."),
            ("phan-mem-quan-ly-kho-hang", "Quản lý kho hàng", "Nhập – xuất – tồn, giá vốn bình quân, kiểm kê, chuyển kho chi nhánh."),
        ],
        "resources_title": "Tài liệu quản lý cửa hàng miễn phí",
        "resources": ["Mẫu quản lý kho nhập – xuất – tồn", "Bảng định lượng & giá vốn món", "Biên bản chốt ca thu ngân"],
        # FAQ tĩnh của POS (trước đây JS mới chèn — bot không thấy). Giữ khớp POS_FAQ trong home.html.
        "faq_static": [
            ("SBOX POS là phần mềm gì?", "SBOX POS là phần mềm bán hàng tại quầy: sơ đồ bàn, in hóa đơn/phiếu bếp, quản lý kho và báo cáo doanh thu — chạy trên web, máy POS Android (Sunmi) và tablet."),
            ("Có in hóa đơn nhiệt và phiếu bếp không?", "Có. In qua máy in LAN/USB, Print Agent Windows hoặc máy POS Sunmi. Hóa đơn thu ngân và phiếu chế biến bếp tách riêng."),
            ("Phù hợp ngành nào?", "SBOX POS là phần mềm đa ngành: nhà hàng, quán cà phê, trà sữa, karaoke, bán lẻ / tạp hóa, thời trang, siêu thị mini, spa / salon, nhà thuốc và chuỗi cửa hàng — sơ đồ bàn hoặc bán nhanh tại quầy."),
            ("Có quản lý kho không?", "Có. Nhập xuất tồn realtime, gắn với đơn bán, theo dõi lô/HSD và báo cáo tồn theo cửa hàng."),
            ("Có tạo chương trình khuyến mãi tự động không?", "Có. Giảm theo khung giờ (giờ vàng rau, cá), mua X tặng Y, mua nhiều giảm theo bậc, đồng giá combo, giảm theo tổng hóa đơn, mua kèm giá ưu đãi và hàng cận hạn tự giảm — máy bán tự áp chương trình có lợi nhất và có báo cáo hiệu quả từng chương trình."),
            ("Bán hàng cân như rau, thịt có in tem được không?", "Được. Nhập khối lượng từng gói (vd 0,45 kg thịt), hệ thống tính tiền theo đơn giá/kg và in tem mã cân EAN-13 kèm hạn dùng; quét tem ở quầy ra đúng hàng và khối lượng. Hàng có sẵn mã vạch in tem EAN-13 trực tiếp."),
            ("Có cảnh báo hàng sắp hết hạn và tồn kho thấp không?", "Có. Theo dõi lô / hạn sử dụng khi nhập hàng, không cho bán lô đã quá hạn, gửi thông báo mỗi sáng về hàng sắp hết hạn và hàng dưới tồn tối thiểu, kèm danh sách gợi ý nhập hàng."),
            ("Có gọi món bằng mã QR tại bàn không?", "Có. Mỗi bàn một mã QR, khách quét để xem thực đơn và gọi món; đơn hiện ngay trên máy thu ngân và bếp, có thể bật bước xác nhận đơn."),
            ("Có xuất hóa đơn điện tử không?", "Có. SBOX POS kết nối nhà cung cấp hóa đơn điện tử để xuất hóa đơn ngay từ đơn bán, phù hợp hộ kinh doanh và doanh nghiệp."),
            ("Có quản lý nhiều chi nhánh không?", "Có. Mỗi chi nhánh có thực đơn, bảng giá, kho và nhân viên riêng; chủ cửa hàng xem báo cáo toàn chuỗi hoặc từng điểm."),
            ("Có kèm chấm công nhân viên không?", "Có thể bật module chấm công, ca làm và tính lương cho thu ngân / phục vụ trên cùng hệ thống."),
            ("Có dùng thử miễn phí không?", "Có. Đăng ký tại sboxpos.com hoặc tải APK SBOX POS cho máy Android / máy POS, không cần thẻ thanh toán."),
        ],
    },
}


def set_attr(soup, selector, attr, value):
    for el in soup.select(selector):
        el[attr] = value


def pos_json_ld(cfg):
    o = cfg["origin"]
    return {
        "@context": "https://schema.org",
        "@graph": [
            {"@type": "WebSite", "@id": o + "/#website", "url": o + "/", "name": cfg["brand"], "inLanguage": "vi-VN",
             "publisher": {"@id": o + "/#organization"}},
            {"@type": "Organization", "@id": o + "/#organization", "name": cfg["brand"], "url": o + "/",
             "logo": {"@type": "ImageObject", "url": o + "/images/landing/sbox-pos-logo.png"},
             "contactPoint": {"@type": "ContactPoint", "telephone": "+84973024042", "contactType": "customer support",
                              "areaServed": "VN", "availableLanguage": ["vi"]}},
            {"@type": "SoftwareApplication", "name": cfg["brand"], "applicationCategory": "BusinessApplication",
             "operatingSystem": "Web, Android, iOS", "url": o + "/", "description": cfg["description"],
             "image": cfg["og_image"],
             "offers": {"@type": "Offer", "price": "0", "priceCurrency": "VND", "description": "Dùng thử miễn phí"}},
        ],
    }


ARTICLES_SECTION = """
<section id="articles" class="site-articles" style="padding:64px 20px;background:#fff">
  <div style="max-width:1120px;margin:0 auto">
    <h2 class="section-title">{title}</h2>
    <p style="color:#475569;margin:6px 0 24px">{sub}</p>
    <div id="articles-grid" style="display:grid;grid-template-columns:repeat(auto-fill,minmax(280px,1fr));gap:20px">{cards}</div>
    <p style="margin-top:22px"><a href="/bai-viet" style="font-weight:700">Xem tất cả bài viết →</a></p>
  </div>
</section>
<script>
(function () {{
  // Bài nổi bật đã ghi sẵn lúc deploy — chỉ tải từ API khi lưới trống.
  var pre = document.getElementById('articles-grid');
  if (pre && pre.children.length) return;
  fetch('/api/public/articles?take=6').then(function (r) {{ return r.json(); }}).then(function (res) {{
    var grid = document.getElementById('articles-grid');
    if (!grid || !res || !res.data || !res.data.length) {{ var s = document.getElementById('articles'); if (s && grid && !grid.children.length) s.style.display = res && res.data && res.data.length ? '' : 'none'; return; }}
    function esc(t) {{ return String(t || '').replace(/[&<>"]/g, function (c) {{ return {{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}}[c]; }}); }}
    grid.innerHTML = res.data.map(function (a) {{
      return '<a href="' + esc(a.url) + '" style="display:flex;flex-direction:column;border:1px solid #e2e8f0;border-radius:14px;overflow:hidden;text-decoration:none;color:#0f172a;background:#fff">' +
        '<img src="' + esc(a.coverImageUrl) + '" alt="' + esc(a.title) + '" loading="lazy" style="width:100%;aspect-ratio:1200/630;object-fit:cover;background:#f1f5f9">' +
        '<span style="padding:14px 16px 16px;display:flex;flex-direction:column;gap:6px">' +
        (a.category ? '<span style="font-size:12px;font-weight:700;color:{color}">' + esc(a.category) + '</span>' : '') +
        '<strong style="font-size:17px;line-height:1.35">' + esc(a.title) + '</strong>' +
        '<span style="font-size:14px;color:#475569;line-height:1.5">' + esc(a.description) + '</span></span></a>';
    }}).join('');
  }}).catch(function () {{}});
}})();
</script>
"""

SOLUTIONS_SECTION = """
<section id="giai-phap" class="site-solutions" style="padding:64px 20px;background:#F8FAFC">
  <div style="max-width:1120px;margin:0 auto">
    <h2 class="section-title">{title}</h2>
    <p style="color:#475569;margin:6px 0 24px">{sub}</p>
    <div class="sol-grid" style="display:grid;grid-template-columns:repeat(auto-fill,minmax(300px,1fr));gap:16px">{cards}</div>
    <p style="margin-top:22px"><a href="/tinh-nang" style="font-weight:700">Xem tất cả tính năng →</a> &nbsp;·&nbsp; <a href="/bang-gia" style="font-weight:700">Bảng giá →</a></p>
    <div style="margin-top:34px;border-radius:16px;padding:22px 24px;background:#fff;border:1px solid #e2e8f0;display:flex;flex-wrap:wrap;gap:16px;align-items:center;justify-content:space-between">
      <div><strong style="font-size:18px">{res_title}</strong><div style="color:#475569;margin-top:4px">{res_items}</div></div>
      <a href="/tai-lieu" style="background:{color};color:#fff;padding:11px 20px;border-radius:10px;font-weight:700;text-decoration:none">Tải miễn phí</a>
    </div>
  </div>
</section>
"""

LOCAL_SECTION = """
<section id="lap-dat" class="site-local" style="padding:56px 20px;background:#fff">
  <div style="max-width:1120px;margin:0 auto">
    <h2 class="section-title">Lắp đặt máy chấm công vân tay, khuôn mặt toàn quốc</h2>
    <p style="color:#475569;margin:6px 0 8px">Cung cấp máy chấm công ZKTeco giá tốt, <strong>miễn phí lắp đặt</strong> tận nơi và <strong>tặng phần mềm chấm công</strong> SBOX HRM khi mua máy — hoặc chấm công qua điện thoại không cần mua máy.</p>
    <div class="lap-dat-photos" style="display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:12px;margin:0 0 18px">{photos}</div>
    <p style="margin:0 0 18px"><a href="/lap-dat-may-cham-cong" style="font-weight:700">Xem dịch vụ lắp đặt & nhận báo giá →</a></p>
    <details class="local-more desk-open"><summary>Xem 34 tỉnh, thành có lắp đặt tận nơi</summary>
    {groups}
    </details>
  </div>
</section>
"""

INSTALL_PHOTOS = [
    (10, "Máy chấm công khuôn mặt, vân tay ZKTeco lắp trên cột gỗ"),
    (1, "Máy chấm công vân tay, thẻ từ ZKTeco lắp trên cửa kính văn phòng"),
    (3, "Máy chấm công khuôn mặt, vân tay ZKTeco mới nguyên hộp trước khi lắp đặt"),
    (4, "Máy chấm công vân tay gắn tường đã cấp nguồn, sẵn sàng chấm công"),
    (5, "Máy chấm công vân tay màn hình màu đặt trên bàn"),
    (2, "Kỹ thuật SBOX lắp máy chấm công vân tay tại cửa kính văn phòng"),
    (6, "Máy chấm công vân tay lắp tường cạnh ổ điện, đi dây gọn"),
    (9, "Máy chấm công vân tay gắn cột cạnh cửa phòng làm việc"),
]

ARTICLE_CARD = (
    '<a href="/bai-viet/{slug}" style="display:flex;flex-direction:column;border:1px solid #e2e8f0;border-radius:14px;'
    'overflow:hidden;text-decoration:none;color:#0f172a;background:#fff">'
    '<img src="{cover}" alt="{title}" loading="lazy" decoding="async" width="1200" height="630" '
    'style="width:100%;height:auto;aspect-ratio:1200/630;object-fit:cover;background:#f1f5f9">'
    '<span style="padding:14px 16px 16px;display:flex;flex-direction:column;gap:6px">{cat}'
    '<strong style="font-size:17px;line-height:1.35">{title}</strong>'
    '<span style="font-size:14px;color:#475569;line-height:1.5">{desc}</span></span></a>'
)

PLATFORM_SECTION = """
<section id="nen-tang" class="site-platform" style="padding:64px 20px;background:#fff">
  <div style="max-width:1120px;margin:0 auto">
    <h2 class="section-title">Phần mềm quản lý máy chấm công trên điện thoại, MacBook và Cloud</h2>
    <p style="color:#475569;margin:6px 0 24px;line-height:1.6">Không cần để một máy tính Windows bật ở văn phòng: máy chấm công ZKTeco tự gửi dữ liệu lên <strong>phần mềm chấm công cloud</strong> SBOX HRM qua Internet. Chủ doanh nghiệp, quản lý và kế toán xem bảng công, bảng lương <strong>trên điện thoại</strong> (Android, iOS), <strong>trên MacBook</strong> hay bất kỳ trình duyệt nào.</p>
    <div style="display:grid;grid-template-columns:repeat(auto-fill,minmax(250px,1fr));gap:16px">{cards}</div>
  </div>
</section>
"""

SOLUTION_CARD = (
    '<a href="/tinh-nang/{slug}" style="display:block;border:1px solid #e2e8f0;border-radius:14px;padding:18px 20px;'
    'background:#fff;text-decoration:none;color:#0f172a"><h3 style="margin:0 0 6px;font-size:18px;color:{color}">{title}</h3>'
    '<span style="font-size:15px;color:#475569;line-height:1.5">{desc}</span></a>'
)


ROBOTS = """User-agent: *
Allow: /
Allow: /bai-viet
Allow: /tinh-nang
Allow: /bang-gia
Allow: /tai-lieu
Allow: /lap-dat-may-cham-cong
Allow: /images/
Allow: /icons/

# App SPA — không index (tránh trùng trang chủ SEO)
Disallow: /index.html
Disallow: /home.html
Disallow: /api/
Disallow: /hubs/
Disallow: /iclock/
Disallow: /admin
Disallow: /login-app
Disallow: /register
Disallow: /landing
Disallow: /main.dart.js
Disallow: /app-code/
Disallow: /flutter.js
Disallow: /flutter_bootstrap.js
Disallow: /canvaskit/
Disallow: /o/
Disallow: /tai-lieu/tai/

Sitemap: {origin}/sitemap.xml
"""


def sitemap(site, cfg):
    o = cfg["origin"]
    urls = [(o + "/", "weekly", "1.0"), (o + "/bai-viet", "daily", "0.9"), (o + "/tinh-nang", "weekly", "0.9")]
    urls += [(o + "/tinh-nang/" + slug, "monthly", "0.9") for slug, _, _ in cfg["solutions"] + cfg.get("platform", [])]
    urls += [(o + "/bang-gia", "monthly", "0.8"), (o + "/tai-lieu", "monthly", "0.7"), (o + "/huong-dan", "weekly", "0.8")]
    if site == "hrm":
        urls += [(o + "/lap-dat-may-cham-cong", "monthly", "0.8")]
        urls += [(o + "/lap-dat-may-cham-cong/" + slug, "monthly", "0.7") for slug, _, _ in provinces()]
    if site == "hrm":
        urls += [(o + "/guide.html", "monthly", "0.7"), (o + "/privacy-policy.html", "yearly", "0.3")]
    # POS: privacy-policy-pos.html / terms-pos.html bị nginx gắn noindex — không đưa vào sitemap.
    rows = "\n".join(f"  <url><loc>{u}</loc><changefreq>{f}</changefreq><priority>{p}</priority></url>" for u, f, p in urls)
    return f'<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n{rows}\n</urlset>\n'


def provinces():
    """Đọc danh sách tỉnh từ SeoLocal.cs (một nguồn duy nhất cho trang /lap-dat-may-cham-cong)."""
    cs = pathlib.Path(__file__).resolve().parent.parent / "src" / "ZKTecoADMS.Api" / "Seo" / "SeoLocal.cs"
    if not cs.exists():
        return []
    return re.findall(r'new\("([a-z0-9-]+)", "([^"]+)", "([^"]+)", \[', cs.read_text(encoding="utf-8"))


def seed_articles(site):
    """Bài viết (không gồm trang tính năng) trong Seo/Seed/{site}-*.md — cùng nguồn API nạp vào CSDL."""
    seed_dir = pathlib.Path(__file__).resolve().parent.parent / "src" / "ZKTecoADMS.Api" / "Seo" / "Seed"
    items = []
    for f in sorted(seed_dir.glob(f"{site}-*.md")):
        t = f.read_text(encoding="utf-8").replace("\r\n", "\n").lstrip("\ufeff")
        m = re.match(r"---\n(.*?)\n---\n", t, re.S)
        if not m:
            continue
        meta = {}
        for line in m.group(1).split("\n"):
            k, sep, v = line.partition(":")
            if sep:
                meta[k.strip()] = v.strip()
        if meta.get("type") == "feature" or not meta.get("slug") or not meta.get("title"):
            continue
        meta["sortOrder"] = int(meta.get("sortOrder") or 0)
        items.append(meta)
    return items


def featured_articles(site, cfg, take=6):
    """Bài trong cfg["featured_articles"] trước (đúng thứ tự), còn thiếu lấy theo sortOrder giảm dần."""
    arts = seed_articles(site)
    by_slug = {a["slug"]: a for a in arts}
    picked = [by_slug[s] for s in cfg.get("featured_articles", []) if s in by_slug][:take]
    for a in sorted(arts, key=lambda a: -a["sortOrder"]):
        if len(picked) >= take:
            break
        if a not in picked:
            picked.append(a)
    return picked


def shorten(t, n=150):
    return t if len(t) <= n else t[:n].rsplit(" ", 1)[0] + "…"


def esc(t):
    return (t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;"))


def faq_ld(items):
    return {"@type": "FAQPage", "mainEntity": [
        {"@type": "Question", "name": q, "acceptedAnswer": {"@type": "Answer", "text": a}} for q, a in items]}


# Liên kết sang tên miền còn lại ở chân trang chủ (crawl được). sboxpos.com không có liên kết vào nào nên Google
# chưa khám phá; trang chủ sboxhrm.com đã được index sẽ dẫn bot sang.
SISTER = {
    "hrm": ("https://sboxpos.com/", "SBOX POS – phần mềm bán hàng, quản lý cửa hàng"),
    "pos": ("https://sboxhrm.com/", "SBOX HRM – phần mềm chấm công, tính lương"),
}


def add_sister_link(soup, site):
    """Thêm «Cùng hệ sinh thái SBOX: …» vào khối thương hiệu ở chân trang. Chạy lại không nhân đôi."""
    brand = soup.select_one("footer .footer-brand")
    if brand is None or brand.find(id="footer-sister"):
        return False
    href, text = SISTER[site]
    brand.append(BeautifulSoup(
        f'<p id="footer-sister" style="margin-top:12px">Cùng hệ sinh thái SBOX: '
        f'<a href="{href}" style="color:#94D0EA;text-decoration:none;font-weight:600">{esc(text)}</a></p>',
        "html.parser"))
    return True


# Chân trang tĩnh viết sẵn cho HRM; POS trước đây chỉ đổi bằng JS (khớp t('footer-…') trong home.html) nên bot
# không chạy JS thấy «SBOX HRM» trên sboxpos.com.
FOOTER_BRAND_POS = (
    "SBOX POS",
    "Phần mềm POS đa ngành cho F&B, bán lẻ, thời trang, spa và chuỗi cửa hàng — quầy, bàn, in hóa đơn/bếp, kho và "
    "báo cáo doanh thu trên web và máy POS Android.",
)


def set_footer_brand(soup, site):
    if site != "pos":
        return
    for el_id, text in zip(("footer-brand-name", "footer-desc"), FOOTER_BRAND_POS):
        el = soup.find(id=el_id)
        if el is not None:
            el.string = text


# H1 trang chủ POS trước chỉ là «Bán hàng nhanh» — không có từ khóa. Dòng nhỏ «SBOX POS» phía trên được đưa vào
# trong H1 (giữ đúng kiểu chữ dòng nhỏ cũ) → H1 đọc «Phần mềm bán hàng SBOX POS Bán hàng nhanh», nhìn không đổi bố cục.
POS_H1_KICKER = "Phần mềm bán hàng SBOX POS"
POS_H1_KICKER_STYLE = ("display:block;margin:0 0 4px;font-size:13px;font-weight:800;letter-spacing:2.4px;"
                       "line-height:1.5;color:#2E7D32;text-transform:uppercase")


def pos_keyword_h1(soup, site):
    """Chạy lại không nhân đôi. Trả True khi đã sửa."""
    if site != "pos":
        return False
    h1 = soup.select_one("h1.pos-headline")
    if h1 is None or h1.find(id="pos-h1-kicker"):
        return False
    kicker = soup.select_one("p.pos-kicker")
    if kicker is not None:
        kicker.decompose()
    h1.insert(0, " ")
    span = soup.new_tag("span", id="pos-h1-kicker", style=POS_H1_KICKER_STYLE)
    span.string = POS_H1_KICKER
    h1.insert(0, span)
    return True


def speed_up(soup, site, web_dir):
    """Bớt vòng chờ trước khi trang hiện: nhúng site-seo.js vào trang, ảnh của site kia chỉ tải khi cần, ảnh chính tải sớm."""
    js_file = web_dir / "site-seo.js"
    for sc in soup.select('script[src="/site-seo.js"]'):
        js = js_file.read_text(encoding="utf-8") if js_file.exists() else ""
        if js and "</script" not in js.lower():
            tag = soup.new_tag("script")
            tag.string = js
            sc.replace_with(tag)
    # Trang dùng chung HTML cho hai site, khối của site kia bị ẩn bằng CSS nhưng ảnh trong đó vẫn bị tải.
    hidden = ".hero-visual img, img.logo-hrm" if site == "pos" else ".pos-hero-banner img, img.logo-pos"
    for img in soup.select(hidden):
        img["loading"] = "lazy"
        img.attrs.pop("fetchpriority", None)
    if site == "pos" and soup.head is not None:
        shot = soup.select_one(".pos-hero-banner img[src*='sbox-pos-screen']")
        if shot is not None:
            soup.head.append(soup.new_tag("link", rel="preload", attrs={
                "as": "image", "href": shot["src"], "type": "image/webp", "fetchpriority": "high"}))


def shrink_app_logos(web_dir):
    """Logo trong ứng dụng là ảnh gốc 1024×1024 (dùng để tạo icon); web chỉ hiện cỡ vài chục đến ~200 điểm ảnh."""
    try:
        from PIL import Image
    except ImportError:
        print("render-site-home: chưa có Pillow, giữ logo cỡ gốc", file=sys.stderr)
        return
    for name in ("logo.png", "sbox_pos_logo.png"):
        p = web_dir / "assets" / "assets" / name
        if not p.exists():
            continue
        im = Image.open(p)
        if im.width <= 512:
            continue
        before = p.stat().st_size
        im.convert("RGBA").resize((512, 512 * im.height // im.width), Image.LANCZOS).save(p, optimize=True)
        print(f"render-site-home: {name} {before // 1024} KB -> {p.stat().st_size // 1024} KB")


def render(site, web_dir):
    cfg = SITES[site]
    home = web_dir / "home.html"
    soup = BeautifulSoup(home.read_text(encoding="utf-8"), "html.parser")
    o = cfg["origin"]

    soup.html["data-site"] = site
    if soup.title:
        soup.title.string = cfg["title"]
    set_attr(soup, 'meta[name="description"]', "content", cfg["description"])
    set_attr(soup, 'meta[name="keywords"]', "content", cfg["keywords"])
    set_attr(soup, 'meta[name="author"]', "content", cfg["brand"])
    set_attr(soup, 'link[rel="canonical"]', "href", o + "/")
    set_attr(soup, 'link[rel="alternate"][hreflang]', "href", o + "/")
    set_attr(soup, 'meta[property="og:site_name"]', "content", cfg["brand"])
    set_attr(soup, 'meta[property="og:url"]', "content", o + "/")
    set_attr(soup, 'meta[property="og:title"]', "content", cfg["title"])
    set_attr(soup, 'meta[property="og:description"]', "content", cfg["description"])
    set_attr(soup, 'meta[property="og:image"]', "content", cfg["og_image"])
    set_attr(soup, 'meta[property="og:image:secure_url"]', "content", cfg["og_image"])
    set_attr(soup, 'meta[property="og:image:alt"]', "content", cfg["og_image_alt"])
    set_attr(soup, 'meta[name="twitter:title"]', "content", cfg["title"])
    set_attr(soup, 'meta[name="twitter:description"]', "content", cfg["description"])
    set_attr(soup, 'meta[name="twitter:image"]', "content", cfg["og_image"])
    set_attr(soup, 'meta[itemprop="name"]', "content", cfg["title"])
    set_attr(soup, 'meta[itemprop="description"]', "content", cfg["description"])
    set_attr(soup, 'meta[itemprop="image"]', "content", cfg["og_image"])
    set_attr(soup, 'meta[name="theme-color"]', "content", cfg["theme"])
    if site == "hrm":
        # Ảnh og của HRM là JPG khác kích thước — bỏ khai báo cứng 1200×630 / jpeg của POS.
        for p in ("og:image:width", "og:image:height"):
            for el in soup.select(f'meta[property="{p}"]'):
                el.decompose()
        # Ảnh og POS ẩn 1px (tải chéo từ sboxpos.com) — không thuộc trang HRM.
        for el in soup.select('body > img[src*="sbox-pos-og"]'):
            el.decompose()
        # Ảnh hero là LCP → tải sớm.
        if soup.head is not None:
            soup.head.append(soup.new_tag("link", rel="preload", attrs={
                "as": "image", "href": "images/landing/hero-product.webp", "type": "image/webp", "fetchpriority": "high"}))

    # FAQ hiển thị tĩnh (bot đọc được) + FAQPage khớp đúng danh sách hiển thị.
    faq_list = soup.find(id="faq-list")
    if faq_list is not None:
        if site == "pos":
            faq_list.clear()
            for i, (q, a) in enumerate(cfg["faq_static"]):
                faq_list.append(BeautifulSoup(
                    f'<details{" open" if i == 0 else ""}><summary>{esc(q)}</summary><p>{esc(a)}</p></details>', "html.parser"))
        else:
            for q, a in cfg["faq_extra"]:
                faq_list.append(BeautifulSoup(f"<details><summary>{esc(q)}</summary><p>{esc(a)}</p></details>", "html.parser"))
    faq_items = [(d.summary.get_text(" ", strip=True), d.p.get_text(" ", strip=True))
                 for d in (faq_list.find_all("details") if faq_list is not None else []) if d.summary and d.p]

    ld = soup.find("script", attrs={"type": "application/ld+json"})
    if ld is not None:
        graph = pos_json_ld(cfg) if site == "pos" else json.loads(ld.string)
        nodes = [n for n in graph.get("@graph", []) if n.get("@type") != "FAQPage"]
        if faq_items:
            node = faq_ld(faq_items)
            node["@id"] = o + "/#faq"
            nodes.append(node)
        graph["@graph"] = nodes
        ld.string = json.dumps(graph, ensure_ascii=False, indent=2)

    # POS: JS cũ chèn lại FAQ ngắn hơn → bỏ để giữ đúng danh sách tĩnh (khớp FAQPage).
    if site == "pos":
        for sc in soup.find_all("script"):
            if sc.string and "applyFaq(POS_FAQ);" in sc.string:
                sc.string = sc.string.replace("applyFaq(POS_FAQ);", "/* FAQ POS dựng tĩnh lúc deploy */")

    # Bỏ khối của site kia → mỗi trang một H1, nội dung tĩnh đúng chủ đề.
    if site == "hrm":
        for el in soup.select(".site-pos-feature, .pos-hero-banner, .logo-pos"):
            el.decompose()
    else:
        for el in soup.select(".site-hrm-nav, .hero-inner, .stats, .logo-hrm"):
            el.decompose()

    # Liên kết «Bài viết» (bot đọc được) + khối bài viết mới.
    # Menu trỏ sang trang SEO riêng (bot theo được liên kết nội bộ).
    for a in soup.select('ul.nav-links a[href="#features"], a.nav-drawer-link[href="#features"]'):
        a["href"] = "/tinh-nang"
    for a in soup.select('ul.nav-links a[href="#pricing"], a.nav-drawer-link[href="#pricing"]'):
        a["href"] = "/bang-gia"
        a.string = "Bảng giá"
    if site == "hrm":
        # Trang dịch vụ lắp đặt máy chấm công — có trên menu để bot và khách tìm thấy.
        for ul in soup.select("ul.nav-links"):
            guide = ul.find("a", href="/huong-dan")
            if guide:
                li = soup.new_tag("li")
                a = soup.new_tag("a", href="/lap-dat-may-cham-cong")
                a.string = "Lắp đặt máy"
                li.append(a)
                guide.parent.insert_after(li)
        for guide in soup.select('a.nav-drawer-link[href="/huong-dan"]'):
            a = soup.new_tag("a", href="/lap-dat-may-cham-cong", attrs={"class": "nav-drawer-link"})
            a.string = "Lắp đặt máy chấm công"
            guide.insert_after(a)
    for ul in soup.select("ul.nav-links"):
        li = soup.new_tag("li")
        a = soup.new_tag("a", href="/bai-viet")
        a.string = "Bài viết"
        li.append(a)
        li2 = soup.new_tag("li")
        a2 = soup.new_tag("a", href="/tai-lieu")
        a2.string = "Tài liệu"
        li2.append(a2)
        contact = ul.find("a", href="#contact")
        if contact:
            contact.parent.insert_before(li)
            contact.parent.insert_before(li2)
        else:
            ul.append(li)
            ul.append(li2)
    for actions in soup.select("div.nav-drawer-actions"):
        for href, text in (("/bai-viet", "Bài viết"), ("/tai-lieu", "Tài liệu miễn phí")):
            a = soup.new_tag("a", href=href, attrs={"class": "nav-drawer-link"})
            a.string = text
            actions.insert_before(a)
    faq = soup.find(id="faq")
    art_cards = "".join(ARTICLE_CARD.format(
        slug=esc(a["slug"]), title=esc(a["title"]), cover=esc(a.get("cover") or cfg["og_image"]),
        desc=esc(shorten(a.get("summary") or a.get("metaDescription") or "")),
        cat=(f'<span style="font-size:12px;font-weight:700;color:{cfg["theme"]}">{esc(a["category"])}</span>'
             if a.get("category") else ""))
        for a in featured_articles(site, cfg))
    section = BeautifulSoup(ARTICLES_SECTION.format(
        title=cfg["articles_title"], sub=cfg["articles_sub"], color=cfg["theme"], cards=art_cards), "html.parser")
    if faq is not None:
        faq.insert_before(section)

    cards = "".join(SOLUTION_CARD.format(slug=sl, title=esc(t), desc=esc(d), color=cfg["theme"]) for sl, t, d in cfg["solutions"])
    solutions = BeautifulSoup(SOLUTIONS_SECTION.format(
        title=cfg["solutions_title"], sub=cfg["solutions_sub"], cards=cards, color=cfg["theme"],
        res_title=cfg["resources_title"], res_items=" · ".join(esc(x) for x in cfg["resources"])), "html.parser")
    features = soup.find(id="features")
    if features is not None:
        features.insert_after(solutions)
    elif faq is not None:
        faq.insert_before(solutions)

    # HRM: khối nền tảng (điện thoại · MacBook · Cloud) ngay sau «Giải pháp».
    if cfg.get("platform"):
        pcards = "".join(SOLUTION_CARD.format(slug=sl, title=esc(t), desc=esc(d), color=cfg["theme"])
                         for sl, t, d in cfg["platform"])
        anchor = soup.find(id="giai-phap")
        if anchor is not None:
            anchor.insert_after(BeautifulSoup(PLATFORM_SECTION.format(cards=pcards), "html.parser"))

    # HRM: liên kết tới 34 trang lắp đặt máy chấm công theo tỉnh (bot đọc được).
    prov = provinces() if site == "hrm" else []
    if prov:
        regions = {}
        for slug, name, region in prov:
            regions.setdefault(region, []).append((slug, name))
        groups = "".join(
            f'<p style="margin:0 0 10px;line-height:1.9"><strong>{esc(r)}:</strong> '
            + " · ".join(f'<a href="/lap-dat-may-cham-cong/{sl}" style="color:#334155">Máy chấm công {esc(n)}</a>' for sl, n in items)
            + "</p>"
            for r, items in regions.items())
        # Ảnh lắp đặt thực tế (khớp InstallPhotos trong SeoLocal.cs).
        photos = "".join(
            f'<a href="/images/lap-dat/lap-dat-may-cham-cong-{n:02d}.webp" target="_blank" rel="noopener" '
            f'style="display:block;border-radius:12px;overflow:hidden;background:#f1f5f9;aspect-ratio:3/4">'
            f'<img src="images/lap-dat/lap-dat-may-cham-cong-{n:02d}-sm.webp" alt="{esc(alt)}" width="480" height="640" '
            f'loading="lazy" decoding="async" style="width:100%;height:100%;object-fit:cover;display:block"></a>'
            for n, alt in INSTALL_PHOTOS)
        local = BeautifulSoup(LOCAL_SECTION.format(groups=groups, photos=photos), "html.parser")
        anchor = soup.find(id="nen-tang") or soup.find(id="giai-phap")
        if anchor is not None:
            anchor.insert_after(local)

    set_footer_brand(soup, site)
    pos_keyword_h1(soup, site)
    add_sister_link(soup, site)
    speed_up(soup, site, web_dir)
    shrink_app_logos(web_dir)

    h1 = [h.get_text(" ", strip=True) for h in soup.find_all("h1")]
    home.write_text(str(soup), encoding="utf-8")
    (web_dir / "robots.txt").write_text(ROBOTS.format(origin=o), encoding="utf-8")
    (web_dir / "sitemap.xml").write_text(sitemap(site, cfg), encoding="utf-8")
    print(f"render-site-home: site={site} h1={h1}")
    if len(h1) != 1:
        print("render-site-home: CẢNH BÁO — trang chủ nên có đúng 1 thẻ H1", file=sys.stderr)

    # Giao diện mới; phần dựng ở trên cung cấp thẻ SEO, hỏi đáp và bản cho trình duyệt đời cũ.
    render_home_new.render(site, soup, web_dir, faq_items, prov, [a["slug"] for a in seed_articles(site)])


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--site", required=True, choices=["hrm", "pos"])
    ap.add_argument("--web-dir", required=True)
    args = ap.parse_args()
    render(args.site, pathlib.Path(args.web_dir))
