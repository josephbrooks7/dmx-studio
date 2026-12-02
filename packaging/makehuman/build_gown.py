#!/usr/bin/env python3
"""DMX Studio's own fairy gown (CC0), made for Sparkle Glitch from Joseph's photos.

  python3 build_gown.py --mh <makehuman data dir parent> --lib <library dir> [--preview out_dir]

One flowing gown, neckline to floor (not a top and a skirt):
- a fitted bodice taken from the body's own torso, cut at the waist, with a wide scooped neckline and fine gathers;
- sheer bishop sleeves taken from the arms: slim at the shoulder, billowing below the elbow, gathered into a cuff;
- a full skirt of two layers from the waist to the floor with soft folds and a little train at the back: a solid
  underskirt, and a sheer organza overskirt with a slit at the front.
Every vertex is bound to body vertices (index + weight + offset) like MakeHuman clothes, so the app refits the gown
to any body; the skirt hangs from the hips and, lower down, follows the legs a little so it moves when she walks.
The texture's alpha makes the sleeves and overskirt see-through; the colour comes from the app's dye (pastel tie-dye).
Units: decimeters, Y up, +Z front, +X the character's left.
"""
import argparse, json, math, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

sys.path.insert(0, str(Path(__file__).parent))
from build_library import write_bin
from build_caps import load_body
from build_basics import vertex_normals, clip_mesh, bind_arrays, scales

ITEM_ID = "dmx_fairy_gown"
# texture regions (u ranges): bodice, sleeves, underskirt, overskirt
REG = {"bodice": (0.0, 0.3), "sleeve": (0.3, 0.5), "under": (0.5, 0.75), "over": (0.75, 1.0)}


def J(joint, *names):
    for n in names:
        if n in joint:
            return np.array(joint[n], float)
    raise SystemExit(f"gown: none of the joints {names}; the body has {sorted(joint)}")


def smooth(a, b, x):
    t = min(max((x - a) / (b - a), 0.0), 1.0)
    return t * t * (3 - 2 * t)


def build_gown(v, tris, joint):
    print("gown: joints", sorted(joint))
    pelvis = J(joint, "joint-pelvis")
    neck = J(joint, "joint-neck")
    sh = {+1: J(joint, "joint-l-shoulder", "joint-l-upper-arm", "joint-l-clavicle"),
          -1: J(joint, "joint-r-shoulder", "joint-r-upper-arm", "joint-r-clavicle")}
    wr = {+1: J(joint, "joint-l-hand", "joint-l-wrist", "joint-l-lowerarm"), -1: J(joint, "joint-r-hand", "joint-r-wrist", "joint-r-lowerarm")}
    up = {+1: J(joint, "joint-l-upper-leg"), -1: J(joint, "joint-r-upper-leg")}
    kn = {+1: J(joint, "joint-l-knee", "joint-l-lowerleg"), -1: J(joint, "joint-r-knee", "joint-r-lowerleg")}
    floor = float(v[:, 1].min())
    cx = float((up[1][0] + up[-1][0]) / 2); cz = float(pelvis[2])
    hip_y = float((up[1][1] + up[-1][1]) / 2)
    knee_y = float((kn[1][1] + kn[-1][1]) / 2)
    waist_y = float(pelvis[1] + 0.38 * (neck[1] - pelvis[1]))
    n = vertex_normals(v, tris)

    # which body vertices are arm (per side), by distance to the shoulder–wrist line
    def arm_t(p, s):
        a, b = sh[s], wr[s]
        d = b - a
        t = float(np.dot(p - a, d) / np.dot(d, d))
        # the hand too (past the wrist): hanging at hip height it was measured as hips, and the skirt flared out
        # like a shelf at the waist to clear it
        dist = float(np.linalg.norm(p - (a + d * min(max(t, 0), 1.6))))
        return t, dist
    side_x = {s: abs(float(sh[s][0]) - cx) for s in (1, -1)}
    is_arm = np.array([any(((p[0] - cx) * s > side_x[s] - 0.35) and arm_t(p, s)[1] < 0.95 and arm_t(p, s)[0] > -0.15 for s in (1, -1)) for p in v])

    parts = []   # (P, UV, F, I, W, O)

    # ---- bodice: the torso from just below the waist to a wide scooped neckline, between the shoulder seams
    def neckline(p):
        ax = min(abs(p[0] - cx) / 1.5, 1.0)
        front = p[2] > cz
        return (neck[1] - 1.25 + 0.55 * ax * ax) if front else (neck[1] - 0.75 + 0.3 * ax * ax)
    torso = (~is_arm) & (v[:, 1] > waist_y - 0.8) & (v[:, 1] < neck[1] + 0.3)
    verts, faces = clip_mesh(v, tris, torso[tris].all(1), [
        lambda p: p[1] - (waist_y - 0.35),
        lambda p: neckline(p) - p[1],
        lambda p: (max(side_x[1], side_x[-1]) - 0.08) - abs(p[0] - cx)])
    P, I, W, O = bind_arrays(v, n, verts, lambda base, nn: nn * 0.035)
    base = P - O
    ang = np.arctan2(base[:, 0] - cx, base[:, 2] - cz)
    u0, u1 = REG["bodice"]
    uv = np.stack([u0 + (u1 - u0) * (ang / (2 * math.pi) + 0.5), (base[:, 1] - waist_y + 0.35) / (neck[1] - waist_y + 0.35)], 1)
    parts.append((P, uv, np.array(faces, np.int64), I, W, O))
    print("gown: bodice", len(P), "verts")

    # ---- sleeves: from the shoulder seam to the wrist, billowing below the elbow, gathered at the cuff
    for s in (1, -1):
        def in_arm(p, s=s):
            t, dist = arm_t(p, s)
            return ((p[0] - cx) * s > side_x[s] - 0.5) and dist < 1.0 and -0.2 < t < 1.1
        near = np.array([in_arm(p) for p in v])
        verts, faces = clip_mesh(v, tris, near[tris].all(1), [
            lambda p, s=s: (p[0] - cx) * s - (side_x[s] - 0.12),
            lambda p, s=s: 1.0 - arm_t(p, s)[0]])
        if len(faces) == 0:
            print("gown: no sleeve on side", s); continue
        def offset(bp, nn, s=s):
            t = arm_t(bp, s)[0]
            puff = 0.05 + 0.6 * smooth(0.3, 0.8, t) * (1 - smooth(0.9, 1.0, t))   # bishop sleeve
            return nn * puff + np.array([0, -1.0, 0]) * puff * 0.45                # the fullness hangs down
        P, I, W, O = bind_arrays(v, n, verts, offset)
        base = P - O
        ts = np.array([arm_t(p, s)[0] for p in base])
        d = wr[s] - sh[s]; d = d / np.linalg.norm(d)
        ref = np.cross(d, np.array([0, 0, 1.0])); ref /= np.linalg.norm(ref); ref2 = np.cross(d, ref)
        rel = base - sh[s]
        a = np.arctan2(rel @ ref2, rel @ ref)
        u0, u1 = REG["sleeve"]
        uv = np.stack([u0 + (u1 - u0) * (a / (2 * math.pi) + 0.5), np.clip(ts, 0, 1)], 1)
        parts.append((P, uv, np.array(faces, np.int64), I, W, O))
        print("gown: sleeve", s, len(P), "verts")

    # ---- skirt: rings from the waist to the floor
    body_ok = ~is_arm
    idx_all = np.where(body_ok)[0]
    bins = 96
    def ring_radius(h, band=0.15):
        """the body's outline at height h: per angle bin, the farthest vertex and its index"""
        sel = idx_all[np.abs(v[idx_all, 1] - h) < band]
        r = np.zeros(bins); vi = np.full(bins, -1)
        if len(sel):
            dx = v[sel, 0] - cx; dz = v[sel, 2] - cz
            rr = np.hypot(dx, dz); aa = ((np.arctan2(dx, dz) / (2 * math.pi) + 0.5) * bins).astype(int) % bins
            for k, rad, i in zip(aa, rr, sel):
                if rad > r[k]: r[k] = rad; vi[k] = i
        # fill empty bins from neighbours
        for _ in range(bins):
            if (vi >= 0).all(): break
            for k in range(bins):
                if vi[k] < 0:
                    for d in (1, -1, 2, -2):
                        if vi[(k + d) % bins] >= 0: r[k] = r[(k + d) % bins]; vi[k] = vi[(k + d) % bins]; break
        return r, vi
    waist_r, waist_vi = ring_radius(waist_y - 0.3)
    hip_r, hip_vi = ring_radius(hip_y)
    leg_idx = idx_all[v[idx_all, 1] < hip_y]
    from scipy.spatial import cKDTree
    leg_tree = cKDTree(v[leg_idx])

    def skirt_layer(region, scale, hem_lift, slit):
        rings = 40
        top = waist_y - 0.3
        P, I, W, UV = [], [], [], []
        grid = {}
        rng = np.random.default_rng(7 if region == "under" else 11)
        phase = rng.uniform(0, 2 * math.pi, 3)
        for j in range(rings + 1):
            f = j / rings
            y = top + (floor + hem_lift - top) * f
            for k in range(bins):
                th = (k + 0.5) / bins * 2 * math.pi - math.pi          # 0 = front
                back = 0.5 - 0.5 * math.cos(th)                        # 0 front … 1 back
                if slit and y < knee_y and abs(th) < 0.2:
                    continue                                           # the front slit (overskirt)
                if y >= hip_y:
                    t = (top - y) / max(top - hip_y, 1e-6)
                    rr = waist_r[k] + 0.06 + (hip_r[k] + 0.18 - waist_r[k] - 0.06) * t
                else:
                    t = (hip_y - y) / max(hip_y - floor, 1e-6)
                    flare = 3.0 + 1.0 * back                            # fuller toward the back (a little train)
                    rr = hip_r[k] + 0.18 + flare * t ** 1.15
                    folds = 0.07 * t * math.sin(11 * th + phase[0]) + 0.03 * t * math.sin(23 * th + phase[1])
                    rr *= 1 + folds
                rr *= scale
                yy = y - 0.35 * back * f * f                           # the back hangs longer: the train
                yy = max(yy, floor + 0.02)
                p = np.array([cx + rr * math.sin(th), yy, cz + rr * math.cos(th)])
                # bind: the hip vertex in this direction; lower down partly the nearest leg vertex too
                hv = int(hip_vi[k] if y < hip_y + 0.5 else waist_vi[k])
                if y < hip_y:
                    wl = 0.4 * smooth(hip_y, knee_y, y)
                    lv = int(leg_idx[leg_tree.query([cx + (rr * 0.25) * math.sin(th), y, cz + (rr * 0.25) * math.cos(th)])[1]])
                    idx = [hv, lv, hv]; w = [1 - wl, wl, 0.0]
                else:
                    idx = [hv, hv, hv]; w = [1.0, 0.0, 0.0]
                grid[(j, k)] = len(P)
                P.append(p); I.append(idx); W.append(w)
                u0, u1 = REG[region]
                UV.append([u0 + (u1 - u0) * (k + 0.5) / bins, 1 - f])
        F = []
        for j in range(rings):
            for k in range(bins):
                a, b, c, d = (j, k), (j, (k + 1) % bins), (j + 1, k), (j + 1, (k + 1) % bins)
                if all(q in grid for q in (a, b, c, d)):
                    F += [[grid[a], grid[c], grid[b]], [grid[b], grid[c], grid[d]]]
        P = np.array(P); I = np.array(I, np.uint32); W = np.array(W, np.float32)
        basep = (v[I[:, 0]] * W[:, 0:1] + v[I[:, 1]] * W[:, 1:2] + v[I[:, 2]] * W[:, 2:3])
        O = (P - basep).astype(np.float32)
        return P, np.array(UV), np.array(F, np.int64), I, W, O
    parts.append(skirt_layer("under", 1.0, 0.25, False))
    parts.append(skirt_layer("over", 1.1, 0.0, True))
    print("gown: skirt layers", len(parts[-2][0]), len(parts[-1][0]), "verts")

    # merge
    Ps, UVs, Fs, Is, Ws, Os = [], [], [], [], [], []
    base_i = 0
    for P, uv, F, I, W, O in parts:
        Ps.append(P); UVs.append(uv); Fs.append(F + base_i); Is.append(I); Ws.append(W); Os.append(O); base_i += len(P)
    P = np.vstack(Ps); UV = np.vstack(UVs).astype(np.float32); F = np.vstack(Fs); I = np.vstack(Is); W = np.vstack(Ws); O = np.vstack(Os)
    print("gown:", len(P), "verts,", len(F), "triangles")
    return P, UV, F, I, W, O, np.unique(I)


def texture(path):
    """white fabric (the app dyes it): gathered stripes on the bodice; sheer sleeves and overskirt (alpha)"""
    S = 1024
    img = Image.new("RGBA", (S, S), (255, 255, 255, 255))
    d = ImageDraw.Draw(img)
    rng = np.random.default_rng(3)
    for region, (u0, u1) in REG.items():
        x0, x1 = int(u0 * S), int(u1 * S)
        alpha = {"bodice": 255, "sleeve": 120, "under": 255, "over": 140}[region]
        d.rectangle([x0, 0, x1, S], fill=(250, 250, 250, alpha))
        if region == "bodice":
            # fine gathers: soft vertical pleats
            for x in range(x0, x1, 6):
                shade = int(rng.uniform(222, 255))
                d.line([(x, 0), (x, S)], fill=(shade, shade, shade, 255), width=3)
        else:
            # soft long folds
            for x in range(x0, x1, 14):
                shade = int(rng.uniform(235, 255))
                d.line([(x, 0), (x + int(rng.uniform(-8, 8)), S)], fill=(shade, shade, shade, alpha), width=8)
    img = img.filter(ImageFilter.GaussianBlur(1.6))
    img.save(path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mh", required=True); ap.add_argument("--lib"); ap.add_argument("--preview")
    a = ap.parse_args()
    v, tris, joint = load_body(a.mh)
    P, UV, F, I, Wt, O, U = build_gown(v, tris, joint)
    if a.lib:
        cat_path = Path(a.lib) / "catalog.json"; cat = json.load(open(cat_path))
        idir = Path(a.lib) / "items" / ITEM_ID; idir.mkdir(parents=True, exist_ok=True)
        texture(idir / "diffuse.png")
        write_bin(idir / "item.bin", {"kind": "item", "id": ITEM_ID, "scales": scales(v, U), "zDepth": 40},
                  {"positions": P.astype(np.float32), "uvs": UV, "triangles": F.astype(np.uint32).reshape(-1),
                   "bindIndex": I.astype(np.uint32).reshape(-1), "bindWeight": Wt.astype(np.float32).reshape(-1),
                   "bindOffset": O.astype(np.float32).reshape(-1), "deleteVerts": np.zeros(0, np.uint32)})
        item = {"id": ITEM_ID, "name": "Fairy Gown", "slot": "outfit", "pack": "dmx-studio", "license": "CC0",
                "author": "DMX Studio (Red Velvet Studios)", "tags": ["gown", "fairy", "fantasy", "dress", "sheer sleeves"],
                "styles": ["fantasy", "glam", "formal"], "gender": "female", "file": f"items/{ITEM_ID}/item.bin",
                "textures": {"diffuseTexture": f"items/{ITEM_ID}/diffuse.png"}, "thumb": None, "transparent": True,
                "diffuseColor": [1, 1, 1], "vertices": int(len(P))}
        cat["items"] = [i for i in cat["items"] if i["id"] != ITEM_ID] + [item]
        json.dump(cat, open(cat_path, "w"), indent=1)
    if a.preview:
        from build_caps import raster, rotate_y
        about = v[np.unique(tris)].mean(0)
        tiles = [raster([(rotate_y(v, d, about), tris, (0.86, 0.69, 0.58)), (rotate_y(P, d, about), F, (0.95, 0.8, 0.86))], 420)
                 for d in (0, 45, 90, 180)]
        Path(a.preview).mkdir(parents=True, exist_ok=True)
        Image.fromarray((np.hstack(tiles) * 255).astype(np.uint8)).save(Path(a.preview) / "gown-preview.png")


if __name__ == "__main__":
    main()
