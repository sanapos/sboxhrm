"""
Trang chủ giao diện mới (ít chữ, nhiều ảnh và clip) của sboxhrm.com và sboxpos.com. Được render-site-home.py gọi, không chạy riêng.

  - flutter_client/web/home-hrm.html, home-pos.html         khuôn trang (sửa nội dung, bố cục ở đây)
  - flutter_client/web/trang-chu-hrm/, trang-chu-pos/       style.css, app.js, f/ phông chữ, i/ ảnh, v/ clip

Lúc deploy mỗi trang web:
  - home.html      = giao diện mới; tiêu đề, mô tả, JSON-LD, hỏi đáp lấy từ trang cũ đã dựng nên không phải sửa hai nơi;
  - home-cu.html   = trang cũ đầy đủ, chỉ mở cho trình duyệt đời cũ (Chrome dưới 88, máy Sunmi T1), không cho Google index;
  - khuôn, ảnh, clip của trang web kia bị bỏ khỏi gói.
"""
import datetime
import hashlib
import html
import pathlib
import re
import shutil
import sys

TEMPLATE = "home-{site}.html"
ASSETS = "trang-chu-{site}"
LEGACY = "home-cu.html"
FAQ_SHOWN = 5

# Bài trên trang chủ: slug trong Seo/Seed, ảnh, tiêu đề rút gọn. Bài chưa có trong Seed thì bỏ qua.
ARTICLES = {
    "hrm": [
        ("cach-xem-du-lieu-may-cham-cong-tren-dien-thoai", "v/minh-xem.webp", "Xem dữ liệu máy chấm công trên điện thoại từ xa", "50% 30%"),
        ("may-cham-cong-khong-can-may-tinh", "i/lap-06.webp", "Máy chấm công không cần máy tính: dòng nào dùng được", None),
        ("quan-ly-may-cham-cong-nhieu-chi-nhanh", "i/lap-02.webp", "Quản lý máy chấm công nhiều chi nhánh", None),
    ],
    "pos": [
        ("kinh-nghiem-mo-quan-cafe", "i/bv-quan.webp", "Mở quán cà phê: 10 việc cần làm trước ngày khai trương", None),
        ("quan-ly-ca-thu-ngan-chot-ca", "v/thu-tien.webp", "Chốt ca thu ngân không thất thoát tiền", "50% 40%"),
        ("cach-tinh-gia-von-mon-an", "i/bv-gia-von.webp", "Tính giá vốn món ăn, đồ uống", None),
    ],
}

e = html.escape


def _head_tags(soup):
    """Tiêu đề, meta, canonical, JSON-LD của trang cũ (đã đặt đúng sboxhrm.com)."""
    out = []
    for el in soup.head.find_all(["title", "meta", "link", "script"], recursive=False):
        if el.name == "meta" and (el.get("charset") or el.get("name") in ("viewport", "theme-color")):
            continue
        if el.name == "link" and not {"canonical", "alternate", "icon"} & set(el.get("rel") or []):
            continue
        if el.name == "script" and el.get("type") != "application/ld+json":
            continue
        out.append(str(el))
    return "\n".join(out)


def _faq(items):
    def one(q, a):
        return f"<details><summary>{e(q)}</summary><p>{e(a)}</p></details>"

    rest = items[FAQ_SHOWN:]
    more = (f'<details class="rest"><summary>Xem thêm {len(rest)} câu</summary>{"".join(one(*x) for x in rest)}</details>'
            if rest else "")
    return "".join(one(*x) for x in items[:FAQ_SHOWN]) + more


def _articles(site, slugs):
    out = []
    for slug, img, title, pos in ARTICLES[site]:
        if slug not in slugs:
            continue
        style = f' style="object-position:{pos}"' if pos else ""
        out.append(f'<a href="/bai-viet/{slug}"><span class="im"><img src="/{ASSETS.format(site=site)}/{img}" alt="" loading="lazy"{style}></span>'
                   f"<b>{e(title)}</b></a>")
    return "".join(out)


def _version(assets):
    """Mã phiên bản theo nội dung: sửa css/js là trình duyệt tải bản mới."""
    h = hashlib.sha256()
    for name in ("style.css", "app.js"):
        h.update((assets / name).read_bytes())
    return h.hexdigest()[:10]


def _legacy(soup):
    """Trang cũ cho trình duyệt đời cũ: không index, không để script lúc chạy đặt lại thẻ robots."""
    for m in soup.select('meta[name="robots"]'):
        m["content"] = "noindex, follow"
    call = "SboxSiteSeo.writeHeadTags(SboxSiteSeo.homeSeo(site));"
    for sc in soup.find_all("script"):
        if sc.string and call in sc.string:
            sc.string = sc.string.replace(call, "")
    return str(soup)


def is_source_dir(web_dir):
    src = pathlib.Path(__file__).resolve().parent.parent / "flutter_client" / "web"
    return web_dir.resolve() == src


def _drop_other(site, web_dir):
    """Bỏ khuôn và 7–9 MB ảnh, clip của trang web kia khỏi gói."""
    if is_source_dir(web_dir):
        return
    other = "pos" if site == "hrm" else "hrm"
    (web_dir / TEMPLATE.format(site=other)).unlink(missing_ok=True)
    shutil.rmtree(web_dir / ASSETS.format(site=other), ignore_errors=True)


def render(site, soup, web_dir, faq_items, provinces, article_slugs):
    """Ghi home.html mới + home-cu.html. Thiếu khuôn hoặc nội dung thì giữ nguyên trang cũ và báo ra."""
    _drop_other(site, web_dir)
    tpl, assets = web_dir / TEMPLATE.format(site=site), web_dir / ASSETS.format(site=site)
    if not tpl.exists() or not (assets / "style.css").exists():
        print(f"render-site-home: không có khuôn trang chủ {site} mới, giữ trang cũ", file=sys.stderr)
        return False
    if not faq_items or (site == "hrm" and not provinces):
        print("render-site-home: thiếu hỏi đáp hoặc danh sách tỉnh, giữ trang cũ", file=sys.stderr)
        return False

    values = {
        "HEAD": _head_tags(soup),
        "V": _version(assets),
        "N": str(len(provinces)),
        "PLACES": "".join(f'<a href="/lap-dat-may-cham-cong/{slug}" title="Máy chấm công {e(name)}">{e(name)}</a>'
                          for slug, name, _ in provinces),
        "ARTICLES": _articles(site, set(article_slugs)),
        "FAQ": _faq(faq_items),
        "YEAR": str(datetime.date.today().year),
    }
    page = tpl.read_text(encoding="utf-8")
    for key, val in values.items():
        page = page.replace("{{" + key + "}}", val)
    if "{{" in page:
        raise SystemExit(f"render-site-home: khuôn {tpl.name} còn chỗ chưa ghép nội dung")

    missing = [m for m in _local_files(site, page) if not (web_dir / m).exists()]
    if missing:
        raise SystemExit(f"render-site-home: trang chủ {site} thiếu tệp {missing}")

    (web_dir / LEGACY).write_text(_legacy(soup), encoding="utf-8")
    (web_dir / "home.html").write_text(page, encoding="utf-8")
    if not is_source_dir(web_dir):
        tpl.unlink()
    print(f"render-site-home: giao diện mới {site} {len(page) // 1024} KB, {len(faq_items)} câu hỏi, {len(provinces)} tỉnh; "
          f"trang cũ ở /{LEGACY}")
    return True


def _local_files(site, page):
    return sorted(set(re.findall(rf'"/({ASSETS.format(site=site)}/[^"?]+)', page)))
