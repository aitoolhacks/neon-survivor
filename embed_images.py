"""Embed your scenery images into index.html (keeps the game a single file).
Put cyber, inferno, frozen, jungle, void, celestial (.jpg/.png/.webp) next to this script, then run:
    python embed_images.py
"""
import base64, pathlib, re

here = pathlib.Path(__file__).parent
page = here / "index.html"
html = page.read_text(encoding="utf-8")
types = {".jpg": "jpeg", ".jpeg": "jpeg", ".png": "png", ".webp": "webp"}
for world in ["cyber", "inferno", "frozen", "jungle", "void", "celestial"]:
    for ext, mime in types.items():
        f = here / (world + ext)
        if f.exists():
            uri = f"data:image/{mime};base64," + base64.b64encode(f.read_bytes()).decode()
            html, n = re.subn(rf'\b{world}:"[^"]*"(?=[,}} ])', lambda m: f'{world}:"{uri}"', html, count=1)
            print("embedded" if n else "FAILED", f.name)
            break
    else:
        print("no image for", world, "(built-in art stays)")
page.write_text(html, encoding="utf-8")
