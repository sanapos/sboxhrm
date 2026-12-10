"""Đồng bộ HelpCorpus/guide-web.json với hướng dẫn trong app (landing-guide.json).

guide-web.json giữ phần RIÊNG của trang web /huong-dan cho từng bước (khóa = stepId):
  - "slug": đường dẫn /huong-dan/<slug> — tạo một lần từ tiêu đề, KHÔNG đổi về sau (link ngoài trỏ tới);
  - "videos": video YouTube kèm bài [{"youtube": id, "title", "uploaded": "YYYY-MM-DD", "seconds"}].
Bước mới → thêm slug; bước đã bỏ khỏi app → giữ nguyên (trang /huong-dan bỏ qua, link cũ chuyển về mục lục).

Dùng: python scripts/guide_web_sync.py
"""
import json
import pathlib
import re
import sys
import unicodedata

ROOT = pathlib.Path(__file__).resolve().parent.parent
CORPUS = ROOT / "src/ZKTecoADMS.Api/Services/HelpCorpus/landing-guide.json"
WEB = ROOT / "src/ZKTecoADMS.Api/Services/HelpCorpus/guide-web.json"


def slugify(s: str) -> str:
    s = s.replace("đ", "d").replace("Đ", "D")
    s = unicodedata.normalize("NFKD", s)
    s = "".join(c for c in s if not unicodedata.combining(c)).lower()
    s = re.sub(r"\(.*?\)", " ", s)          # «(checklist 7 ngày)», «(Tasks)»
    s = re.sub(r"[^a-z0-9]+", "-", s).strip("-")
    return re.sub(r"-{2,}", "-", s)[:70].strip("-")


def main():
    doc = json.loads(CORPUS.read_text(encoding="utf-8"))
    web = json.loads(WEB.read_text(encoding="utf-8")) if WEB.exists() else {"steps": {}}
    steps = web.setdefault("steps", {})
    used = {v["slug"] for v in steps.values() if v.get("slug")}
    added = 0
    for s in doc["steps"]:
        cur = steps.setdefault(s["stepId"], {})
        if not cur.get("slug"):
            base = slugify(s["title"]) or s["stepId"].replace("_", "-")
            slug, i = base, 2
            while slug in used:
                slug, i = f"{base}-{i}", i + 1
            cur["slug"] = slug
            used.add(slug)
            added += 1
        cur.setdefault("videos", [])
    slugs = [v["slug"] for v in steps.values()]
    if len(slugs) != len(set(slugs)):
        sys.exit("Trùng slug trong guide-web.json")
    ordered = {"steps": {k: steps[k] for k in sorted(steps, key=lambda k: next(
        (i for i, s in enumerate(doc["steps"]) if s["stepId"] == k), 10_000))}}
    WEB.write_text(json.dumps(ordered, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    vids = sum(len(v["videos"]) for v in steps.values())
    print(f"guide-web.json: {len(steps)} bước, thêm {added} slug, {vids} video")


if __name__ == "__main__":
    main()
