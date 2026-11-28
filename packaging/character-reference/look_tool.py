#!/usr/bin/env python3
"""Photo -> character look helper (see docs/photo-to-look.md).

  sample  PHOTO name=x0,y0,x1,y1 ...   median colour of each region (fractions of the image, 0..1).
                                       Regions named skin* also report the nearest swatch from skin-tones.json.
                                       Writes PHOTO-regions.png next to --out so the boxes can be checked.
  find    CATALOG SLOT word ...         library pieces in SLOT whose name/tags contain the words (best first).
  check   CATALOG [LOOKS]               every item named in looks.json exists; one piece per slot.

Only colour values and piece names come out of a photo; the photo itself is never stored.
"""
import json, sys, math
from pathlib import Path

HERE = Path(__file__).resolve().parent


def hexof(c):
    return "#%02X%02X%02X" % tuple(int(round(v)) for v in c)


def lab(c):
    def lin(v):
        v /= 255.0
        return ((v + 0.055) / 1.055) ** 2.4 if v > 0.04045 else v / 12.92
    r, g, b = (lin(v) for v in c)
    x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
    y = 0.2126 * r + 0.7152 * g + 0.0722 * b
    z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
    f = lambda t: t ** (1 / 3) if t > 0.008856 else 7.787 * t + 16 / 116
    return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))


def rgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def sample(args):
    from PIL import Image, ImageDraw
    import numpy as np
    out_dir = Path("/tmp")
    if "--out" in args:
        k = args.index("--out"); out_dir = Path(args[k + 1]); del args[k:k + 2]
    photo, regions = args[0], args[1:]
    im = Image.open(photo).convert("RGB"); W, H = im.size
    a = np.asarray(im).astype(float)
    tones = json.load(open(HERE / "skin-tones.json"))
    swatches = [("Monk %d" % (i + 1), h) for i, h in enumerate(tones["monk"])] + \
               [("More %d" % (i + 1), h) for i, h in enumerate(tones["more"])]
    shown = im.copy(); d = ImageDraw.Draw(shown)
    result = {}
    for r in regions:
        name, box = r.split("=")
        x0, y0, x1, y1 = (float(v) for v in box.split(","))
        px = a[int(y0 * H):int(y1 * H), int(x0 * W):int(x1 * W)].reshape(-1, 3)
        lum = px @ [0.3, 0.59, 0.11]
        lo, hi = np.percentile(lum, 20), np.percentile(lum, 80)       # drop highlights and deep shadows
        mid = px[(lum >= lo) & (lum <= hi)]
        c = np.median(mid if len(mid) else px, 0)
        line = f"{name:12s} {hexof(c)}"
        result[name] = hexof(c)
        if name.startswith("skin"):
            L = lab(c)
            best = sorted(swatches, key=lambda s: math.dist(L, lab(rgb(s[1]))))[:3]
            line += "   nearest: " + ", ".join(f"{n} {h}" for n, h in best)
            result[name + "_swatch"] = best[0][1]
        print(line)
        d.rectangle([x0 * W, y0 * H, x1 * W, y1 * H], outline=(255, 0, 255), width=max(2, W // 300))
        d.text((x0 * W + 3, y0 * H + 2), name, fill=(255, 0, 255))
    out = out_dir / (Path(photo).stem + "-regions.png")
    shown.save(out); print("boxes:", out)
    return result


def find(args):
    cat = json.load(open(args[0])); slot = args[1]; words = [w.lower() for w in args[2:]]
    scored = []
    for it in cat["items"]:
        if it["slot"] != slot: continue
        text = " ".join([it["name"]] + it.get("tags", []) + it.get("styles", [])).lower()
        s = sum(2 if w in it["name"].lower() else 1 for w in words if w in text)
        scored.append((s, it["name"], it.get("gender", "any"), ",".join(it.get("tags", [])[:6])))
    for s, n, g, t in sorted(scored, key=lambda x: -x[0])[:12]:
        print(f"{s:2d}  {n:40s} {g:7s} {t}")


def check(args):
    cat = json.load(open(args[0]))
    looks = json.load(open(args[1] if len(args) > 1 else HERE / "looks.json"))["looks"]
    by = {}
    for it in cat["items"]:
        by[it["id"].lower()] = it; by[it["name"].lower()] = it
    ok = True
    for l in looks:
        slots = {}
        for n in l["appearance"].get("items", []):
            it = by.get(n.lower())
            if not it: print(f"{l['name']}: unknown item {n!r}"); ok = False; continue
            if it["slot"] in slots: print(f"{l['name']}: two pieces in slot {it['slot']}: {slots[it['slot']]}, {n}"); ok = False
            slots[it["slot"]] = n
        if "outfit" in slots and ("top" in slots or "bottom" in slots):
            print(f"{l['name']}: an outfit replaces top/bottom; drop one"); ok = False
        for k, v in l["appearance"].get("tints", {}).items():
            if len(v.split()[0].lstrip("#")) != 6: print(f"{l['name']}: bad colour {k}={v}"); ok = False
    print("looks OK" if ok else "looks have problems", f"({len(looks)} looks)")
    return ok


if __name__ == "__main__":
    cmd, rest = sys.argv[1], sys.argv[2:]
    if cmd == "sample": sample(rest)
    elif cmd == "find": find(rest)
    elif cmd == "check": sys.exit(0 if check(rest) else 1)
    else: print(__doc__)
