"""
Trang chủ giao diện mới của sboxhrm.com (ít chữ, nhiều ảnh và clip). Được render-site-home.py gọi, không chạy riêng.

  - flutter_client/web/home-hrm.html      khuôn trang (sửa nội dung, bố cục ở đây)
  - flutter_client/web/trang-chu-hrm/     style.css, app.js, f/ phông chữ, i/ ảnh, v/ clip

Lúc deploy sboxhrm.com:
  - home.html      = giao diện mới; tiêu đề, mô tả, JSON-LD, hỏi đáp lấy từ trang cũ đã dựng nên không phải sửa hai nơi;
  - home-cu.html   = trang cũ đầy đủ, chỉ mở cho trình duyệt đời cũ (Chrome dưới 88, máy Sunmi T1), không cho Google index.
sboxpos.com vẫn dùng home.html cũ; khuôn và ảnh của HRM bị bỏ khỏi gói web.
"""
import datetime
import hashlib
import html
import pathlib
import re
import shutil
import sys

TEMPLATE = "home-hrm.html"
ASSETS = "trang-chu-hrm"
LEGACY = "home-cu.html"
FAQ_SHOWN = 5

# Bài trên trang chủ: slug trong Seo/Seed, ảnh, tiêu đề rút gọn. Bài chưa có trong Seed thì bỏ qua.
ARTICLES = [
    ("cach-xem-du-lieu-may-cham-cong-tren-dien-thoai", "v/minh-xem.webp", "Xem dữ liệu máy chấm công trên điện thoại từ xa", "50% 30%"),
    ("may-cham-cong-khong-can-may-tinh", "i/lap-06.webp", "Máy chấm công không cần máy tính: dòng nào dùng được", None),
    ("quan-ly-may-cham-cong-nhieu-chi-nhanh", "i/lap-02.webp", "Quản lý máy chấm công nhiều chi nhánh", None),
]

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


def _articles(slugs):
    out = []
    for slug, img, title, pos in ARTICLES:
        if slug not in slugs:
            continue
        style = f' style="object-position:{pos}"' if pos else ""
        out.append(f'<a href="/bai-viet/{slug}"><span class="im"><img src="/{ASSETS}/{img}" alt="" loading="lazy"{style}></span>'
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


def drop_for_pos(web_dir):
    """sboxpos.com không dùng giao diện này: bỏ khuôn và ~7 MB ảnh, clip khỏi gói web."""
    if is_source_dir(web_dir):
        return
    (web_dir / TEMPLATE).unlink(missing_ok=True)
    shutil.rmtree(web_dir / ASSETS, ignore_errors=True)


def render(soup, web_dir, faq_items, provinces, article_slugs):
    """Ghi home.html mới + home-cu.html. Thiếu khuôn hoặc nội dung thì giữ nguyên trang cũ và báo ra."""
    tpl, assets = web_dir / TEMPLATE, web_dir / ASSETS
    if not tpl.exists() or not (assets / "style.css").exists():
        print("render-site-home: không có khuôn trang chủ HRM mới, giữ trang cũ", file=sys.stderr)
        return False
    if not faq_items or not provinces:
        print("render-site-home: thiếu hỏi đáp hoặc danh sách tỉnh, giữ trang cũ", file=sys.stderr)
        return False

    values = {
        "HEAD": _head_tags(soup),
        "V": _version(assets),
        "N": str(len(provinces)),
        "PLACES": "".join(f'<a href="/lap-dat-may-cham-cong/{slug}" title="Máy chấm công {e(name)}">{e(name)}</a>'
                          for slug, name, _ in provinces),
        "ARTICLES": _articles(set(article_slugs)),
        "FAQ": _faq(faq_items),
        "YEAR": str(datetime.date.today().year),
    }
    page = tpl.read_text(encoding="utf-8")
    for key, val in values.items():
        page = page.replace("{{" + key + "}}", val)
    if "{{" in page:
        raise SystemExit("render-site-home: khuôn home-hrm.html còn chỗ chưa ghép nội dung")

    missing = [m for m in _local_files(page) if not (web_dir / m).exists()]
    if missing:
        raise SystemExit(f"render-site-home: trang chủ HRM thiếu tệp {missing}")

    (web_dir / LEGACY).write_text(_legacy(soup), encoding="utf-8")
    (web_dir / "home.html").write_text(page, encoding="utf-8")
    if not is_source_dir(web_dir):
        tpl.unlink()
    print(f"render-site-home: giao diện HRM mới {len(page) // 1024} KB, {len(faq_items)} câu hỏi, {len(provinces)} tỉnh; "
          f"trang cũ ở /{LEGACY}")
    return True


def _local_files(page):
    return sorted(set(re.findall(rf'"/({ASSETS}/[^"?]+)', page)))
