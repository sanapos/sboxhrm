"""Icon SBOX CLOUD: chữ S của bộ nhận diện trên nền xanh cyan. Chạy: python sbox_cloud/tool/make_icons.py"""
import importlib.util
from pathlib import Path

from PIL import Image

APP = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("flavor_icons", APP.parent / "scripts" / "make-flavor-icons.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

CFG = dict(bg=("#0F6B6D", "#28BDBF"), s=("#DDF6F6", "#FFFFFF"))
badge = m.load_badge()
square, round_icon, store = m.build(badge, CFG)
full = Image.alpha_composite(m.gradient(CFG), m.letter_layer(badge, CFG)).convert("RGB")
res = APP / "android/app/src/main/res"
for d, px in m.DENSITIES.items():
    f = res / f"mipmap-{d}"
    f.mkdir(parents=True, exist_ok=True)
    square.resize((px, px), Image.LANCZOS).save(f / "ic_launcher.png", optimize=True)
    round_icon.resize((px, px), Image.LANCZOS).save(f / "ic_launcher_round.png", optimize=True)
store.save(APP / "assets/play-512.png", optimize=True)
for p in (APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset").glob("*.png"):
    px = Image.open(p).width
    full.resize((px, px), Image.LANCZOS).save(p, optimize=True)
full.resize((256, 256), Image.LANCZOS).save(APP / "assets/icon.png", optimize=True)
