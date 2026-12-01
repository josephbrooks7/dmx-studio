#!/usr/bin/env python3
"""Generate DMX Studio's own hair-card texture sheet (no third-party art; CC0 by construction).

Follows the hair-card workflow Joseph shared (Conan Exiles modding wiki, "creating hair textures"):
strands grown in clumps on a sheet of cards, then baked to maps. Here the strands are drawn directly.

Output (2048 x 2048, PNG), packed like that workflow's _D map plus a shift map:
  hair_D.png      R = base colour variation (strand brightness), G = root mask (1 at the scalp end),
                  B = height (strand depth, for parallax/AO), A = opacity
  hair_shift.png  per-strand random grey: shifts each strand's highlight (no uniform sheen)
  hair_ao.png     ambient occlusion (dense clumps and roots darker)
  hair_preview.png  a quick tinted look (brown hair on grey) for review
  hair_cards.json the card rectangles (UV, top = root) so card meshes can be built from the sheet

Card types (per the workflow's planning): wide primary clumps, medium secondary, thin tertiary strands,
wispy flyaway cards, short cards for fringes/hairline, and small root cards for blending into the scalp.
"""
import json, math, random, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

SIZE = 2048
SS = 2                       # draw at 2x, downsample (anti-aliasing for strands thinner than a pixel)
S = SIZE * SS
rng = random.Random(7)

# (kind, x, y, w, h) in 0..1 sheet units; top edge is the root
CARDS = [
    ("primary",   0.010, 0.015, 0.205, 0.95),
    ("primary",   0.230, 0.015, 0.135, 0.95),
    ("secondary", 0.375, 0.015, 0.100, 0.93),
    ("secondary", 0.485, 0.025, 0.110, 0.90),
    ("tertiary",  0.610, 0.015, 0.075, 0.92),
    ("tertiary",  0.700, 0.015, 0.065, 0.90),
    ("flyaway",   0.775, 0.015, 0.060, 0.88),
    ("short",     0.840, 0.008, 0.050, 0.225),
    ("short",     0.895, 0.008, 0.030, 0.215),
    ("short",     0.930, 0.008, 0.022, 0.205),
    ("short",     0.958, 0.008, 0.018, 0.215),
    ("short",     0.980, 0.008, 0.016, 0.205),
    ("medium",    0.840, 0.305, 0.040, 0.62),
    ("medium",    0.885, 0.305, 0.035, 0.60),
    ("medium",    0.925, 0.305, 0.035, 0.60),
    ("root",      0.840, 0.950, 0.070, 0.045),
    ("root",      0.915, 0.950, 0.070, 0.045),
]

PARAMS = {  # strands per unit width, wave amplitude (in card widths), waves, thickness (px @2048), clumps
    "primary":   dict(density=4200, amp=0.05, waves=(0.6, 1.6), thick=(0.6, 1.1), clumps=7, tipspread=0.25),
    "secondary": dict(density=3600, amp=0.07, waves=(0.8, 2.0), thick=(0.55, 1.0), clumps=5, tipspread=0.3),
    "tertiary":  dict(density=2000, amp=0.10, waves=(1.0, 2.4), thick=(0.5, 0.9), clumps=4, tipspread=0.35),
    "flyaway":   dict(density=700,  amp=0.18, waves=(1.0, 3.0), thick=(0.45, 0.8), clumps=2, tipspread=0.5),
    "medium":    dict(density=2600, amp=0.06, waves=(0.6, 1.4), thick=(0.5, 0.9), clumps=3, tipspread=0.3),
    "short":     dict(density=4200, amp=0.04, waves=(0.3, 0.8), thick=(0.5, 0.9), clumps=3, tipspread=0.35),
    "root":      dict(density=6000, amp=0.02, waves=(0.2, 0.5), thick=(0.4, 0.7), clumps=6, tipspread=0.5),
}


def strands_for(kind, x, y, w, h):
    """Strands grouped in clumps: a clump is one wavy curve; its strands follow it with small offsets of their
    own (as combed hair does), so the sheet shows locks, not evenly spaced lines."""
    p = PARAMS[kind]
    n = max(6, int(p["density"] * w))
    clumps = []
    for _ in range(p["clumps"]):
        clumps.append(dict(
            x=rng.uniform(0.08, 0.92), width=rng.uniform(0.06, 0.16),
            waves=rng.uniform(*p["waves"]), phase=rng.random() * math.tau,
            amp=p["amp"] * rng.uniform(0.8, 2.2) * w, lean=rng.gauss(0, 0.05) * w,
            length=rng.uniform(0.82, 1.0)))
    out = []
    for _ in range(n):
        c = rng.choice(clumps)
        off = rng.gauss(0, c["width"])                               # across the clump (denser in its middle)
        u0 = min(0.99, max(0.01, c["x"] + off))
        length = h * c["length"] * (1 - rng.random() * p["tipspread"])   # ragged tips
        root_drop = rng.random() * h * 0.012
        own_w = rng.uniform(1.5, 4.0); own_ph = rng.random() * math.tau
        own_a = w * rng.uniform(0.002, 0.012)
        gather = rng.uniform(0.3, 0.8)                                # tips gather toward the clump centre
        thick = rng.uniform(*p["thick"])
        out.append(dict(pts=[], thick=thick, bright=rng.uniform(0.5, 1.0), depth=rng.random(), shift=rng.random()))
        steps = max(10, int(length * SIZE / 5))
        for i in range(steps + 1):
            t = i / steps
            curve = c["amp"] * math.sin(c["phase"] + math.tau * c["waves"] * t) * min(1, t * 4) + c["lean"] * t
            ux = u0 + (c["x"] - u0) * gather * t * t
            px = x + w * ux + curve + own_a * math.sin(own_ph + math.tau * own_w * t)
            py = y + root_drop + length * t
            out[-1]["pts"].append((px, py, t))
    return out


def main(outdir):
    outdir = Path(outdir); outdir.mkdir(parents=True, exist_ok=True)
    alpha = Image.new("L", (S, S), 0)
    base = Image.new("L", (S, S), 0)
    height = Image.new("L", (S, S), 0)
    shift = Image.new("L", (S, S), 128)
    da, db, dh, ds = (ImageDraw.Draw(im) for im in (alpha, base, height, shift))
    cards_json = []
    # back to front: deeper strands first so nearer ones overlap them
    all_strands = []
    for kind, x, y, w, h in CARDS:
        cards_json.append(dict(kind=kind, u=x, v=y, w=w, h=h))
        all_strands += strands_for(kind, x, y, w, h)
    all_strands.sort(key=lambda s: s["depth"])
    for s in all_strands:
        pts = s["pts"]
        for (x0, y0, t0), (x1, y1, t1) in zip(pts, pts[1:]):
            taper = 1 - max(0.0, (t1 - 0.6) / 0.4) * 0.85            # thin toward the tip
            fade = 1 - max(0.0, (t1 - 0.8) / 0.2) * 0.7               # and fainter at the very end
            wpx = max(1, round(s["thick"] * SS * taper))
            a = int(255 * fade)
            seg = [(x0 * S, y0 * S), (x1 * S, y1 * S)]
            da.line(seg, fill=a, width=wpx)
            db.line(seg, fill=int(255 * s["bright"] * (0.75 + 0.25 * t1)), width=wpx)
            dh.line(seg, fill=int(255 * (0.35 + 0.65 * s["depth"])), width=wpx)
            ds.line(seg, fill=int(255 * s["shift"]), width=wpx)

    def down(im):
        return im.resize((SIZE, SIZE), Image.LANCZOS)
    alpha, base, height, shift = map(down, (alpha, base, height, shift))

    # root mask: 1 at each card's root edge fading over its first 25 %
    root = np.zeros((SIZE, SIZE), np.float32)
    for c in cards_json:
        x0, x1 = int(c["u"] * SIZE), int((c["u"] + c["w"]) * SIZE)
        y0, y1 = int(c["v"] * SIZE), int((c["v"] + c["h"]) * SIZE)
        v = np.clip(1 - (np.arange(y0, y1) - y0) / max(1, 0.25 * (y1 - y0)), 0, 1)
        if c["kind"] in ("root", "short"):
            v = np.clip(1 - (np.arange(y0, y1) - y0) / max(1, 0.6 * (y1 - y0)), 0, 1)
        root[y0:y1, x0:x1] = np.maximum(root[y0:y1, x0:x1], v[:, None])

    a = np.asarray(alpha, np.float32) / 255
    # ambient occlusion: dense strand areas and roots darker
    dens = np.asarray(alpha.filter(ImageFilter.GaussianBlur(10)), np.float32) / 255
    ao = np.clip(1 - 0.3 * dens - 0.2 * root, 0.35, 1)

    # R carries strand brightness with occlusion baked in (the app tints it with the hair colour)
    rch = (np.asarray(base, np.float32) * ao).astype(np.uint8)
    D = np.dstack([rch, (root * 255).astype(np.uint8), np.asarray(height), np.asarray(alpha)]).astype(np.uint8)
    Image.fromarray(D, "RGBA").save(outdir / "hair_D.png")
    shift.save(outdir / "hair_shift.png")
    Image.fromarray((ao * 255).astype(np.uint8)).save(outdir / "hair_ao.png")
    Image.fromarray(np.asarray(alpha)).save(outdir / "hair_alpha.png")

    # preview: brown hair, roots darker, over mid grey
    b = np.asarray(base, np.float32) / 255
    tone = np.array([0.42, 0.30, 0.21])
    sh = np.asarray(shift, np.float32) / 255
    # a soft highlight band across the sheet (as light catches combed hair), offset per strand by the shift map
    yy = np.linspace(0, 1, SIZE)[:, None]
    band = np.exp(-((yy - 0.32 - 0.08 * (sh - 0.5)) / 0.06) ** 2)
    col = tone[None, None, :] * (0.5 + 0.8 * b[..., None]) * ao[..., None] * (1 - 0.3 * root[..., None]) + 0.35 * band[..., None] * b[..., None]
    bg = np.full_like(col, 0.38)
    prev = bg * (1 - a[..., None]) + col * a[..., None]
    Image.fromarray((np.clip(prev, 0, 1) * 255).astype(np.uint8)).save(outdir / "hair_preview.png")
    (outdir / "hair_cards.json").write_text(json.dumps(dict(size=SIZE, cards=cards_json), indent=1))
    print("strands", len(all_strands), "->", outdir)


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "packaging/hair/out")
