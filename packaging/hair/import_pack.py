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
man = json.loads((src / "manifest.json").read_text())
dst.mkdir(parents=True, exist_ok=True)
shutil.copy(src / "manifest.json", dst / "manifest.json")
for p in list(man["base_color_rgba"].values()) + list(man.get("shared_maps", {}).values()):
    (dst / p).parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(src / p, dst / p)

W, H = man["size_px"]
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
    tiles.append(dict(id=t["id"], u=x0 / W, v=y0 / H, w=(x1 - x0) / W, h=(y1 - y0) / H, coverage=round(cover, 3)))
colors = {}
for name, p in man["base_color_rgba"].items():
    im = np.asarray(Image.open(src / p).convert("RGBA"), np.float32) / 255
    wgt = im[..., 3]
    rgb = (im[..., :3] * wgt[..., None]).sum(axis=(0, 1)) / max(1e-6, wgt.sum())
    colors[name] = dict(file=p, rgb=[round(float(c), 4) for c in rgb])
out = dict(pack=man.get("name"), version=man.get("version"), size=[W, H], tiles=tiles, colorways=colors,
           neutral="silver_gray" if "silver_gray" in colors else next(iter(colors)))
(dst / "dmx_cards.json").write_text(json.dumps(out, indent=1))
print(json.dumps(out, indent=1)[:1500])
