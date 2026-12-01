#!/usr/bin/env python3
"""Import a DMX Studio hair texture pack (manifest.json + maps/) into the app's CharacterReference.

  python3 packaging/hair/import_pack.py <unzipped pack dir> packaging/character-reference/hair-packs/<pack-id>

Copies the manifest and maps, then writes dmx_cards.json for the card-hair builder:
  - every tile with its tight lock rectangle (alpha bounds inside the tile, 2 px inset), top-left fractions,
    roots at the top as the pack defines
  - every colourway with its average strand colour (to match the user's hair colour to the nearest one)
More packs can be imported side by side; the app loads every pack folder it finds.
"""
import json, shutil, sys
from pathlib import Path
import numpy as np
from PIL import Image

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
target = int(sys.argv[3]) if len(sys.argv) > 3 else 2048     # the app ships a 2K atlas (4K packs are the source)
man = json.loads((src / "manifest.json").read_text())
dst.mkdir(parents=True, exist_ok=True)
shutil.copy(src / "manifest.json", dst / "manifest.json")
W0 = man["size_px"][0]
scale = min(1.0, target / W0)
SHIP_SHARED = ("root_tip", "roughness", "fiber_normal", "strand_occlusion", "opacity")

def copy_map(p, colour):
    (dst / p).parent.mkdir(parents=True, exist_ok=True)
    if scale >= 1:
        shutil.copy(src / p, dst / p); return
    im = Image.open(src / p)
    size = (round(im.width * scale), round(im.height * scale))
    if colour and im.mode == "RGBA":
        # straight alpha: resize premultiplied so transparent pixels don't bleed dark fringes, then un-premultiply
        im = im.convert("RGBa").resize(size, Image.LANCZOS).convert("RGBA")
    elif im.mode == "I;16" or im.mode == "I":
        im = im.convert("I").resize(size, Image.LANCZOS)
    else:
        im = im.resize(size, Image.LANCZOS)
    im.save(dst / p, optimize=True)

for p in man["base_color_rgba"].values(): copy_map(p, True)
for k, p in man.get("shared_maps", {}).items():
    if k in SHIP_SHARED: copy_map(p, False)

W, H = man["size_px"]
# layer role per tile: from the pack (v2+) or, for packs without roles, from the tile id
roles = {}
for role, ids in man.get("layer_roles", {}).items():
    for i in ids: roles[i] = role
FALLBACK = {"straight_dense": "Base Layer", "tapered_straight": "Primary Layer", "loose_wave": "Secondary Layer",
            "wispy_hairline": "Tertiary Layer", "flyaways": "Flyaways", "defined_curl": "Curl", "tight_coil": "Coil",
            "curl_edge": "Curl Edge"}
alpha_path = man.get("shared_maps", {}).get("opacity")
a = np.asarray(Image.open(src / alpha_path).convert("L") if alpha_path else
               Image.open(src / next(iter(man["base_color_rgba"].values()))).getchannel("A"), np.float32)
tiles = []
for t in man["layout"]:
    x, y, w, h = t["rect_px_top_left"]
    sub = a[y:y + h, x:x + w]
    cols = np.where(sub.max(axis=0) > 8)[0]; rows = np.where(sub.max(axis=1) > 8)[0]
    if len(cols) == 0: continue
    x0, x1 = x + cols[0] + 2, x + cols[-1] - 1
    y0, y1 = y + rows[0] + 2, y + rows[-1] - 1
    cover = float((sub > 128).mean())
    tiles.append(dict(id=t["id"], role=roles.get(t["id"]) or t.get("layer_role") or FALLBACK.get(t["id"], "Secondary Layer"),
                      u=x0 / W, v=y0 / H, w=(x1 - x0) / W, h=(y1 - y0) / H, coverage=round(cover, 3)))
colors = {}
for name, p in man["base_color_rgba"].items():
    im = np.asarray(Image.open(src / p).convert("RGBA"), np.float32) / 255
    wgt = im[..., 3]
    rgb = (im[..., :3] * wgt[..., None]).sum(axis=(0, 1)) / max(1e-6, wgt.sum())
    colors[name] = dict(file=p, rgb=[round(float(c), 4) for c in rgb])
out = dict(pack=man.get("name"), version=man.get("version"), size=[round(W * scale), round(H * scale)], tiles=tiles, colorways=colors,
           neutral="silver_gray" if "silver_gray" in colors else next(iter(colors)))
(dst / "dmx_cards.json").write_text(json.dumps(out, indent=1))
print(json.dumps(out, indent=1)[:1500])
