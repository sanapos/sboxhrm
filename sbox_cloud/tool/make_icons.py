"""Icon SBOX CLOUD: viền đám mây trắng bao quanh chữ S trắng, nền xanh dương.

Nguồn vector ở tool/logo/*.svg, ảnh 1024px cùng tên .png (sửa svg thì xuất lại png bằng trình duyệt).
Chạy: python sbox_cloud/tool/make_icons.py"""
import importlib.util
from pathlib import Path

from PIL import Image

APP = Path(__file__).resolve().parent.parent
SRC = APP / "tool/logo"
spec = importlib.util.spec_from_file_location("flavor_icons", APP.parent / "scripts" / "make-flavor-icons.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)


def save(img, px, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    img.resize((px, px), Image.LANCZOS).save(path, optimize=True)


full = Image.open(SRC / "logo.png").convert("RGB")
square = m.clipped(full.convert("RGBA"), m.load_badge().getchannel("A"))
round_icon = m.clipped(Image.open(SRC / "logo-round.png").convert("RGBA"), m.circle_mask())
# Thanh thông báo chỉ lấy kênh alpha: viền mây và chữ S trắng.
status = Image.new("RGBA", full.size, (255, 255, 255, 0))
status.putalpha(Image.open(SRC / "logo-status.png").convert("L"))

res = APP / "android/app/src/main/res"
for d, px in m.DENSITIES.items():
    save(square, px, res / f"mipmap-{d}/ic_launcher.png")
    save(round_icon, px, res / f"mipmap-{d}/ic_launcher_round.png")
    save(status, px // 2, res / f"drawable-{d}/ic_stat_sbox.png")
for p in (APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset").glob("*.png"):
    save(full, Image.open(p).width, p)
save(full, 512, APP / "assets/play-512.png")
save(full, 256, APP / "assets/icon.png")
