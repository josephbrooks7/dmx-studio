#!/usr/bin/env python3
"""Contact sheets of the CC0 hair alphas (each tile labelled with its file name and size)."""
import sys
from pathlib import Path
from PIL import Image, ImageDraw

src, out = Path(sys.argv[1]), Path(sys.argv[2])
out.mkdir(parents=True, exist_ok=True)
files = sorted(p for p in src.rglob("*") if p.suffix.lower() in (".png", ".jpg", ".jpeg", ".tga", ".tif", ".tiff"))
listing = []
tiles = []
for p in files:
    try:
        im = Image.open(p); im.load()
    except Exception as e:
        listing.append(f"{p.relative_to(src)}  UNREADABLE {e}"); continue
    listing.append(f"{p.relative_to(src)}  {im.size[0]}x{im.size[1]} {im.mode}")
    if im.mode == "RGBA":
        a = im.getchannel("A")
    else:
        a = im.convert("L")
    t = a.resize((180, 180))
    tiles.append((p.name, t))
(out / "listing.txt").write_text("\n".join(listing))
per = 48
for k in range(0, len(tiles), per):
    chunk = tiles[k:k + per]
    cols = 8; rows = (len(chunk) + cols - 1) // cols
    sheet = Image.new("L", (cols * 190, rows * 205), 30)
    d = ImageDraw.Draw(sheet)
    for i, (name, t) in enumerate(chunk):
        x, y = (i % cols) * 190, (i // cols) * 205
        sheet.paste(t, (x + 5, y + 5)); d.text((x + 5, y + 188), name[:28], fill=220)
    sheet.save(out / f"alphas-{k // per + 1}.png")
print(len(files), "files")
