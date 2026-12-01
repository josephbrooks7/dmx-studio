#!/usr/bin/env python3
"""DMX Studio's own hair-card texture generator (our code, our output: no third-party art or code).

Draws hair strands into a sheet of card tiles and writes a hair pack in the same format as Joseph's packs
(dmx_cards.json + one base-colour PNG per colourway), so the app and the Linux hair tests load it like any pack.

Ideas from the references Joseph collected (written fresh here): strands in clumps with main, secondary and
flyaway strands; clump pull toward the tips; waves, frizz, tip spread and broken tips; root-to-tip shading and
per-strand variation; and the textures the packs lack: ringlets and coils for curl types 3A–4C
(docs/hair-texture-reference.pdf: helix x = r cos t, pitch p per turn), zig-zag 4B, braids, and edge / baby hairs.

    python3 packaging/hair/strand_generator.py [out_dir] [--size 2048] [--preview]

Default out_dir: packaging/character-reference/hair-packs/dmx-generated-1
"""
import argparse, json, math, random
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter


# ---------------------------------------------------------------------------------------------------------------
# Tile recipes. Every length is relative to the tile (width 1, height 1, root at the top).
# kind: straight | wave | curl (helix) | zigzag | braid | edge
TILES = [
    # row 1: long cards
    dict(id="gen_straight_dense", role="Base Layer", kind="straight", main=260, second=140, fly=10, clumps=6, clump=0.55, taper=0.35, frizz=0.002),
    dict(id="gen_straight_clumped", role="Primary Layer", kind="straight", main=150, second=80, fly=14, clumps=4, clump=0.8, taper=0.55, frizz=0.003, tipspread=0.12),
    dict(id="gen_soft_wave", role="Secondary Layer", kind="wave", main=150, second=80, fly=12, clumps=4, clump=0.7, cycles=2.2, amp=0.07, frizz=0.004),
    dict(id="gen_ringlet_3a", role="Curl", kind="curl", main=110, second=60, fly=18, clumps=3, clump=0.75, radius=0.2, turns=4.0, frizz=0.006),
    dict(id="gen_corkscrew_3c", role="Curl", kind="curl", main=120, second=70, fly=22, clumps=3, clump=0.7, radius=0.12, turns=8.0, frizz=0.008),
    dict(id="gen_coil_4a", role="Coil", kind="curl", main=140, second=90, fly=30, clumps=4, clump=0.6, radius=0.08, turns=14.0, frizz=0.012),
    dict(id="gen_zigzag_4b", role="Coil", kind="zigzag", main=150, second=90, fly=34, clumps=4, clump=0.5, cycles=22.0, amp=0.06, frizz=0.015),
    dict(id="gen_kinky_4c", role="Coil", kind="curl", main=170, second=110, fly=44, clumps=6, clump=0.45, radius=0.05, turns=22.0, frizz=0.02, irregular=0.6),
    # row 2: layers, edges, special
    dict(id="gen_tapered_layer", role="Tertiary Layer", kind="straight", main=90, second=60, fly=10, clumps=3, clump=0.85, taper=0.7, frizz=0.003, tipspread=0.18, lenvar=0.35),
    dict(id="gen_wispy_ends", role="Tertiary Layer", kind="wave", main=70, second=50, fly=20, clumps=3, clump=0.6, cycles=1.5, amp=0.05, taper=0.6, frizz=0.006, tipspread=0.25, lenvar=0.45),
    dict(id="gen_flyaways", role="Flyaways", kind="wave", main=0, second=0, fly=28, clumps=1, clump=0.0, cycles=1.2, amp=0.12, frizz=0.01),
    dict(id="gen_edge_baby", role="Edge", kind="edge", main=0, second=0, fly=70, clumps=1, clump=0.0, frizz=0.01),
    dict(id="gen_curl_edge", role="Curl Edge", kind="curl", main=40, second=30, fly=40, clumps=3, clump=0.4, radius=0.14, turns=6.0, frizz=0.014, lenvar=0.5),
    dict(id="gen_braid", role="Braid", kind="braid", main=120, second=60, fly=16, clumps=3, clump=0.0, cycles=5.0, frizz=0.004),
    dict(id="gen_fine_straight", role="Primary Layer", kind="straight", main=120, second=120, fly=8, clumps=5, clump=0.5, taper=0.5, frizz=0.002, width=0.6),
    dict(id="gen_sparse_wave", role="Secondary Layer", kind="wave", main=80, second=60, fly=16, clumps=3, clump=0.65, cycles=3.0, amp=0.05, frizz=0.004, lenvar=0.3),
]

# base tones (the app picks the nearest within 0.2, otherwise tints the neutral silver): few, to keep the pack small
COLORWAYS = {"espresso": (0.27, 0.17, 0.12),
             "silver_gray": (0.60, 0.60, 0.61)}


def strand_path(t, kind, p, rng, phase, clump_x, clump_pull, x0, length):
    """Points of one strand (tile units): root at (x0, 0) going down to `length`."""
    n = len(t)
    y = t * length
    x = np.full(n, x0, dtype=np.float64)
    depth = np.zeros(n)
    if kind == "wave":
        x += p.get("amp", 0.05) * np.sin(phase + t * p.get("cycles", 2) * 2 * np.pi) * np.minimum(1, t * 3)
    elif kind == "zigzag":
        tri = 2 * np.abs(((phase / (2 * np.pi)) + t * p["cycles"]) % 1 - 0.5) * 2 - 1      # rounded Z-like turns
        x += p["amp"] * np.tanh(tri * 2.2) * np.minimum(1, t * 4)
    elif kind == "curl":
        # helix seen from the side: x = r cos, depth = r sin; irregular radius / pitch for kinky textures
        irr = p.get("irregular", 0.0)
        ang = phase + t * p["turns"] * 2 * np.pi
        if irr:
            ang += irr * np.cumsum(rng.normal(0, 0.35, n)) / np.sqrt(n) * 6
        r = p["radius"] * (1 + irr * 0.5 * np.sin(t * 17 + phase)) * np.minimum(1, 0.25 + t * 2)
        x += r * np.cos(ang)
        depth = np.sin(ang)
    # clumping: pulled toward the clump centre, more toward the tips
    x = x + (clump_x - x) * clump_pull * np.power(t, 1.4)
    # frizz: small random walk
    fz = p.get("frizz", 0.003)
    x += np.cumsum(rng.normal(0, fz, n)) * 0.6
    return x, y, depth


def draw_tile(img, alpha, box, p, rng):
    """Draw one tile into the luminance and alpha layers (supersampled coordinates)."""
    X0, Y0, W, H = box
    lum = ImageDraw.Draw(img)
    al = ImageDraw.Draw(alpha)
    base_w = max(1.0, W / 260.0) * p.get("width", 1.0)
    n_seg = 90 if p["kind"] in ("curl", "zigzag") else 50
    t = np.linspace(0, 1, n_seg)
    clumps = [0.5 + (rng.random() - 0.5) * 0.55 for _ in range(max(1, p["clumps"]))]
    clump_phase = [rng.uniform(0, 2 * math.pi) for _ in clumps]
    margin = 0.06

    def one(kind_layer, x0, clump_x, length, width, opacity, shade, cphase=None):
        # curls: every strand of a lock follows the lock's twist (a little out of step), so locks read as ringlets
        phase = rng.uniform(0, 2 * math.pi) if cphase is None else cphase + rng.normal(0, 0.35)
        kind = p["kind"]
        if kind_layer == "fly":
            kind = "wave"
        if kind == "braid" or kind == "edge":
            kind = "straight" if kind == "braid" else "wave"
        pp = dict(p)
        if kind_layer == "fly":
            pp.update(amp=rng.uniform(0.04, 0.15), cycles=rng.uniform(0.6, 1.8), frizz=p.get("frizz", 0.004) * 2)
        x, y, depth = strand_path(t, kind, pp, rng, phase, clump_x, p.get("clump", 0) if kind_layer != "fly" else 0.1, x0, length)
        # tip spread: tips fan out from the clump
        x += (x0 - clump_x) * p.get("tipspread", 0.05) * t ** 2
        x = np.clip(x, margin, 1 - margin)
        pts = [(X0 + xi * W, Y0 + yi * H) for xi, yi in zip(x, y)]
        for i in range(len(pts) - 1):
            u = t[i]
            w = width * (1 - p.get("taper", 0.45) * u ** 1.5)
            a = opacity * (1 - 0.65 * max(0.0, (u - 0.75) / 0.25))        # ends fade (soft, never a cut edge)
            d = 0.75 + 0.25 * depth[i]                                     # far side of a curl darker
            v = shade * d * (0.78 + 0.22 * min(1.0, u / 0.25))              # roots a little darker
            lum.line([pts[i], pts[i + 1]], fill=int(255 * min(1, v)), width=max(1, int(round(w))))
            al.line([pts[i], pts[i + 1]], fill=int(255 * min(1, a)), width=max(1, int(round(w))))

    if p["kind"] == "braid":
        # three strands crossing over a centre line; back segments drawn first and darker
        for s in range(3):
            ph = s * 2 * math.pi / 3
            for k in range(p["main"]):
                off = rng.normal(0, 0.07)
                tt = t
                cx = 0.5 + 0.2 * np.sin(ph + tt * p["cycles"] * 2 * np.pi) * (1 - 0.35 * tt)
                dep = np.cos(ph + tt * p["cycles"] * 2 * np.pi)
                x = cx + off * (1 - 0.4 * tt) + np.cumsum(rng.normal(0, p["frizz"], len(tt))) * 0.5
                pts = [(X0 + xi * W, Y0 + yi * H * 0.97) for xi, yi in zip(x, tt)]
                for i in range(len(pts) - 1):
                    v = 0.55 + 0.4 * (dep[i] * 0.5 + 0.5)
                    lum.line([pts[i], pts[i + 1]], fill=int(255 * v * rng.uniform(0.85, 1.0)), width=max(1, int(base_w * 1.6)))
                    al.line([pts[i], pts[i + 1]], fill=235, width=max(1, int(base_w * 1.6)))
        # loose end
        for k in range(30):
            one("main", 0.5 + rng.normal(0, 0.05), 0.5, 1.0, base_w, 0.6, rng.uniform(0.7, 1.0))
        return

    if p["kind"] == "edge":
        # baby hairs: short, very fine, sparse, curling ends, from the top edge
        for k in range(p["fly"]):
            x0 = rng.uniform(margin, 1 - margin)
            L = rng.uniform(0.15, 0.55)
            phase = rng.uniform(0, 2 * math.pi)
            tt = t
            curl = rng.uniform(-1, 1) * 0.18
            x = x0 + curl * tt ** 2 + 0.02 * np.sin(phase + tt * 6)
            y = tt * L
            pts = [(X0 + xi * W, Y0 + yi * H) for xi, yi in zip(np.clip(x, margin, 1 - margin), y)]
            for i in range(len(pts) - 1):
                a = 0.95 * (1 - tt[i] ** 2)
                lum.line([pts[i], pts[i + 1]], fill=int(255 * rng.uniform(0.75, 1.0)), width=max(1, int(base_w * 0.8)))
                al.line([pts[i], pts[i + 1]], fill=int(255 * a), width=max(1, int(base_w * 0.8)))
        return

    lv = p.get("lenvar", 0.12)
    # secondary strands first (behind), then main, then flyaways on top
    for layer, count, wmul, op in (("second", p["second"], 0.7, 0.55), ("main", p["main"], 1.0, 0.9), ("fly", p["fly"], 0.6, 0.85)):
        for k in range(count):
            ci = rng.randrange(len(clumps))
            cx = clumps[ci]
            curly = p["kind"] in ("curl", "zigzag") and layer != "fly"
            x0 = min(1 - margin, max(margin, cx + rng.normal(0, 0.05 if curly else 0.16)))
            length = min(0.99, 1 - rng.random() * lv) if layer != "fly" else rng.uniform(0.5, 0.98)
            shade = rng.uniform(0.72, 1.0)
            if rng.random() < 0.06:
                shade = 1.0                                                  # a few lighter strands
            one(layer, x0, cx, length, base_w * wmul * rng.uniform(0.75, 1.25), op * rng.uniform(0.8, 1.0), shade,
                clump_phase[ci] if curly else None)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out", nargs="?", default="packaging/character-reference/hair-packs/dmx-generated-1")
    ap.add_argument("--size", type=int, default=2048)
    ap.add_argument("--preview", action="store_true")
    args = ap.parse_args()
    out = Path(args.out)
    (out / "maps").mkdir(parents=True, exist_ok=True)
    SS = 2
    S = args.size * SS
    lum = Image.new("L", (S, S), 0)
    alpha = Image.new("L", (S, S), 0)
    rng_py = random.Random(11)
    rng = np.random.default_rng(11)

    class R:  # numpy + python random in one object
        def random(self): return rng_py.random()
        def uniform(self, a, b): return rng_py.uniform(a, b)
        def randrange(self, n): return rng_py.randrange(n)
        def normal(self, m, s, n=None): return rng.normal(m, s, n) if n is not None else float(rng.normal(m, s))
    r = R()

    cols, rows = 8, 2
    gap = 0.012
    tw = (1 - gap * (cols + 1)) / cols
    th = (1 - gap * (rows + 1)) / rows
    tiles = []
    for i, p in enumerate(TILES):
        cx, cy = i % cols, i // cols
        u = gap + cx * (tw + gap)
        v = gap + cy * (th + gap)
        draw_tile(lum, alpha, (u * S, v * S, tw * S, th * S), p, r)
        tiles.append({"id": p["id"], "role": p["role"], "u": round(u, 6), "v": round(v, 6), "w": round(tw, 6), "h": round(th, 6)})
    lum = lum.resize((args.size, args.size), Image.LANCZOS)
    alpha = alpha.resize((args.size, args.size), Image.LANCZOS).filter(ImageFilter.GaussianBlur(0.4))
    L = np.asarray(lum, dtype=np.float32) / 255.0
    A = np.asarray(alpha, dtype=np.float32) / 255.0
    for t in tiles:
        a = A[int(t["v"] * args.size):int((t["v"] + t["h"]) * args.size), int(t["u"] * args.size):int((t["u"] + t["w"]) * args.size)]
        t["coverage"] = round(float(a.mean()), 3)

    colorways = {}
    for name, rgb in COLORWAYS.items():
        # per-pixel colour: tone × strand brightness (normalised so the strands' mean comes out at the tone)
        m = float((L * A).sum() / max(1e-6, A.sum()))
        rgbimg = np.stack([np.clip(L / max(1e-6, m) * c, 0, 1) for c in rgb], -1)
        img = np.concatenate([rgbimg, A[..., None]], -1)
        fn = f"maps/{name}_basecolor.png"
        Image.fromarray((img * 255).astype(np.uint8), "RGBA").save(out / fn, optimize=True, compress_level=9)
        mean = (rgbimg * A[..., None]).sum((0, 1)) / max(1e-6, A.sum())
        colorways[name] = {"file": fn, "rgb": [round(float(c), 4) for c in mean]}
    meta = {"pack": "DMX Studio Generated Hair Pack", "version": "0.9", "size": [args.size, args.size],
            "colorways": colorways, "neutral": "silver_gray", "tiles": tiles,
            "license": "CC0 (generated by DMX Studio's own strand_generator.py)"}
    (out / "dmx_cards.json").write_text(json.dumps(meta, indent=1))
    (out / "README.md").write_text("DMX Studio Generated Hair Pack — made by packaging/hair/strand_generator.py (our own code). "
                                   "Tiles: straight, waves, ringlets and coils for curl types 3A–4C, zig-zag 4B, braid, edge/baby hairs, flyaways.\n")
    if args.preview:
        bg = np.full((args.size, args.size, 3), 0.18, np.float32)
        c = np.asarray(Image.open(out / "maps/chestnut_basecolor.png").convert("RGBA"), np.float32) / 255
        prev = bg * (1 - c[..., 3:]) + c[..., :3] * c[..., 3:]
        Image.fromarray((prev * 255).astype(np.uint8)).resize((args.size // 2, args.size // 2)).save(out.parent / "dmx-generated-preview.png")
    print("wrote", out, len(tiles), "tiles")


if __name__ == "__main__":
    main()
