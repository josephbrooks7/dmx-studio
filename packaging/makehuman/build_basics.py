#!/usr/bin/env python3
"""DMX Studio base-layer items (CC0): men's briefs generated from the MakeHuman base body.

  python3 build_basics.py --mh <makehuman data dir parent> --lib <library dir> [--preview out_dir]

The briefs follow the body surface from just below the navel to the upper thigh, 2.5 mm off the skin, with a
waistband. Every vertex is bound to the body vertex it came from (weight 1 + normal offset), so the app refits
it to any body shape like other MakeHuman clothes. Units: decimeters, Y up, +Z front, +X character's left.
"""
import argparse, json, math, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

sys.path.insert(0, str(Path(__file__).parent))
from build_library import write_bin
from build_caps import load_body

OFFSET = 0.025   # dm off the skin


def vertex_normals(v, tris):
    n = np.zeros_like(v)
    fn = np.cross(v[tris[:, 1]] - v[tris[:, 0]], v[tris[:, 2]] - v[tris[:, 0]])
    for k in range(3): np.add.at(n, tris[:, k], fn)
    return n / np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)


def build_briefs(v, tris, joint):
    hip_y = (joint["joint-l-upper-leg"][1] + joint["joint-r-upper-leg"][1]) / 2
    pelvis = joint["joint-pelvis"]
    top = pelvis[1] + 0.55            # waistband ~5.5 cm above the pelvis joint (below the navel)
    leg = hip_y - 0.95                # leg openings ~9.5 cm below the hip joints (upper thigh)
    half_width = abs(joint["joint-l-upper-leg"][0] - joint["joint-r-upper-leg"][0]) / 2 + 1.0
    in_band = (v[:, 1] <= top) & (v[:, 1] >= leg) & (np.abs(v[:, 0]) < half_width)
    keep = in_band[tris].all(1)
    # Leg openings angle up toward the hip (brief cut), lower at the inner thigh.
    cen = v[tris].mean(1)
    side = np.abs(cen[:, 0]) / half_width
    keep &= cen[:, 1] >= leg + 0.35 * np.clip(side - 0.35, 0, 1)
    ft = tris[keep]
    used = np.unique(ft)
    remap = -np.ones(len(v), np.int64); remap[used] = np.arange(len(used))
    faces = remap[ft]
    n = vertex_normals(v, tris)[used]
    pos = v[used] + n * OFFSET
    # UVs: around the body (u) and up the band (v); waistband in the top 14 %.
    ang = np.arctan2(v[used][:, 0], v[used][:, 2])
    uvs = np.stack([(ang / (2 * math.pi) + 0.5), (v[used][:, 1] - leg) / (top - leg)], 1).astype(np.float32)
    idx = np.stack([used, used, used], 1).astype(np.uint32)
    w = np.tile(np.array([1.0, 0.0, 0.0], np.float32), (len(used), 1))
    off = (n * OFFSET).astype(np.float32)
    return pos, uvs, faces, idx, w, off, used


def build_boxers(v, tris, joint):
    """Loose knit boxers: waist to mid-thigh, legs hanging away from the thigh, wide waistband (CC0)."""
    hl, hr = joint["joint-l-upper-leg"], joint["joint-r-upper-leg"]
    hip_y = (hl[1] + hr[1]) / 2
    pelvis = joint["joint-pelvis"]
    top = pelvis[1] + 0.6
    bottom = hip_y - 2.3                       # mid-thigh
    half_width = abs(hl[0] - hr[0]) / 2 + 1.0
    in_band = (v[:, 1] <= top) & (v[:, 1] >= bottom) & (np.abs(v[:, 0]) < half_width)
    ft = tris[in_band[tris].all(1)]
    used = np.unique(ft)
    remap = -np.ones(len(v), np.int64); remap[used] = np.arange(len(used))
    faces = remap[ft]
    n = vertex_normals(v, tris)[used]
    p = v[used]
    off = n * 0.04
    # Below the hips the fabric hangs off the thigh, more toward the hem; little toward the other leg.
    t = np.clip((hip_y - p[:, 1]) / (hip_y - bottom), 0, 1)[:, None]
    leg_c = np.where(p[:, :1] >= 0, hl[0], hr[0])
    radial = np.stack([p[:, 0] - leg_c[:, 0], np.zeros(len(p)), p[:, 2] - (hl[2] + hr[2]) / 2], 1)
    radial /= np.maximum(np.linalg.norm(radial, axis=1, keepdims=True), 1e-6)
    inward = np.sign(p[:, 0]) * radial[:, 0] < 0                          # pointing toward the other leg
    amount = np.where(inward, 0.02, 0.16)[:, None] * t
    off = off + radial * amount
    pos = p + off
    ang = np.arctan2(p[:, 0], p[:, 2])
    uvs = np.stack([(ang / (2 * math.pi) + 0.5), (p[:, 1] - bottom) / (top - bottom)], 1).astype(np.float32)
    idx = np.stack([used, used, used], 1).astype(np.uint32)
    w = np.tile(np.array([1.0, 0.0, 0.0], np.float32), (len(used), 1))
    return pos, uvs, faces, idx, w, off.astype(np.float32), used


def boxer_texture(path):
    W, H = 512, 512
    rng = np.random.default_rng(5)
    base = np.full((H, W, 3), 225.0) + rng.normal(0, 4, (H, W, 1))       # heather knit
    img = Image.fromarray(np.clip(base, 0, 255).astype(np.uint8))
    d = ImageDraw.Draw(img)
    band = int(H * 0.12)
    d.rectangle([0, 0, W, band], fill=(246, 246, 246))                     # wide elastic waistband
    d.line([(0, band), (W, band)], fill=(190, 190, 190), width=2)
    cx = W // 2                                                            # button fly at the front (u = 0.5)
    d.rectangle([cx - 10, band, cx + 10, int(H * 0.45)], outline=(185, 185, 185), width=2)
    d.ellipse([cx - 5, int(H * 0.30), cx + 5, int(H * 0.30) + 10], fill=(240, 240, 235), outline=(160, 160, 160))
    d.line([(0, H - 6), (W, H - 6)], fill=(195, 195, 195), width=2)        # hem stitch
    img.filter(ImageFilter.GaussianBlur(0.6)).save(path)


def texture(path):
    W, H = 512, 512
    rng = np.random.default_rng(3)
    base = np.full((H, W, 3), 232.0) + rng.normal(0, 3, (H, W, 1))
    yy, xx = np.mgrid[0:H, 0:W]
    base += (((xx + yy) % 4) < 2)[..., None] * 3.0        # fine knit
    img = Image.fromarray(np.clip(base, 0, 255).astype(np.uint8))
    d = ImageDraw.Draw(img)
    band = int(H * 0.14)
    d.rectangle([0, 0, W, band], fill=(196, 196, 196))      # waistband (uv v near 1 is the top: image row 0)
    for y in (band - 4, 6):
        for x in range(0, W, 10): d.line([(x, y), (x + 5, y)], fill=(170, 170, 170), width=2)
    img.filter(ImageFilter.GaussianBlur(0.5)).save(path)


def scales(v, used):
    p = v[used]
    s = lambda ax: [int(used[np.argmax(p[:, ax])]), int(used[np.argmin(p[:, ax])]), float(np.ptp(p[:, ax]))]
    return [s(0), s(1), s(2)]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mh", required=True); ap.add_argument("--lib"); ap.add_argument("--preview")
    a = ap.parse_args()
    v, tris, joint = load_body(a.mh)
    pos, uvs, faces, idx, w, off, used = build_briefs(v, tris, joint)
    print("briefs:", len(pos), "verts", len(faces), "triangles")
    if a.lib:
        cat_path = Path(a.lib) / "catalog.json"; cat = json.load(open(cat_path))
        made = []
        for iid, name, build, tex, tags in (
                ("dmx_briefs", "Briefs", build_briefs, texture, ["underwear", "briefs", "base layer"]),
                ("dmx_boxers", "Knit boxers", build_boxers, boxer_texture, ["underwear", "boxers", "base layer", "loungewear"])):
            P, UV, F, I, Wt, O, U = build(v, tris, joint)
            idir = Path(a.lib) / "items" / iid; idir.mkdir(parents=True, exist_ok=True)
            tex(idir / "diffuse.png")
            write_bin(idir / "item.bin", {"kind": "item", "id": iid, "scales": scales(v, U), "zDepth": 30},
                      {"positions": P.astype(np.float32), "uvs": UV, "triangles": F.astype(np.uint32).reshape(-1),
                       "bindIndex": I.reshape(-1), "bindWeight": Wt.reshape(-1), "bindOffset": O.reshape(-1),
                       "deleteVerts": np.zeros(0, np.uint32)})
            made.append({"id": iid, "name": name, "slot": "underwear", "pack": "dmx-studio", "license": "CC0",
                         "author": "DMX Studio (Red Velvet Studios)", "tags": tags, "styles": ["base"], "gender": "male",
                         "file": f"items/{iid}/item.bin", "textures": {"diffuseTexture": f"items/{iid}/diffuse.png"},
                         "thumb": None, "transparent": False, "diffuseColor": [1, 1, 1], "vertices": int(len(P))})
        cat["items"] = [i for i in cat["items"] if i["id"] not in {m["id"] for m in made}] + made
        json.dump(cat, open(cat_path, "w"), indent=1)
    if a.preview:
        from build_caps import raster, rotate_y
        body_f = tris
        about = v[np.unique(tris)].mean(0)
        tiles = []
        bx = build_boxers(v, tris, joint)
        for d in (0, 90, 180):
            tiles.append(raster([(rotate_y(v, d, about), body_f, (0.86, 0.69, 0.58)), (rotate_y(pos, d, about), faces, (0.25, 0.27, 0.33))], 360))
        for d in (0, 90, 180):
            tiles.append(raster([(rotate_y(v, d, about), body_f, (0.86, 0.69, 0.58)), (rotate_y(bx[0], d, about), bx[2], (0.62, 0.62, 0.64))], 360))
        Path(a.preview).mkdir(parents=True, exist_ok=True)
        Image.fromarray((np.hstack(tiles) * 255).astype(np.uint8)).save(Path(a.preview) / "briefs-preview.png")


if __name__ == "__main__":
    main()
