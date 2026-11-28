#!/usr/bin/env python3
"""Build DMX Studio's own baseball caps (CC0) as MakeHuman-style fitted items.

  python3 build_caps.py --mh <makehuman data dir parent> --lib <library dir> [--preview out_dir]

Constructed like a real cap (docs/hat-construction.md): six crown panels meeting at a top button, eyelets,
a pre-curved stitched bill, rear arch opening with an adjustable strap, shadowed inside. The crown follows the
base head (shot from a point inside the skull, smoothed), then every vertex is bound to the nearest body
triangle (barycentric weights + offset) so the app refits it to any head, exactly like MakeHuman clothes.
Two items: forward and backwards (bill at the back, strap across the forehead, tipped back).
Units: decimeters (MakeHuman), Y up, +Z front, +X character's left.
"""
import argparse, json, math, sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageDraw, ImageFilter

sys.path.insert(0, str(Path(__file__).parent))
from build_library import parse_obj, write_bin

AZ = 96            # azimuth samples around the head
ALLOW = 0.055      # hair + fabric allowance between scalp and cap (dm)


def load_body(mh):
    text = (Path(mh) / "makehuman/data/3dobjs/base.obj").read_text() if (Path(mh) / "makehuman").exists() else (Path(mh) / "3dobjs/base.obj").read_text()
    v, groups, faces, g = [], {}, [], None
    for line in text.splitlines():
        if line.startswith("v "):
            v.append([float(x) for x in line.split()[1:4]])
        elif line.startswith("g "):
            g = line[2:].strip()
        elif line.startswith("f "):
            idx = [int(t.split("/")[0]) - 1 for t in line.split()[1:]]
            groups.setdefault(g, []).append(idx)
    v = np.array(v, np.float64)
    tris = []
    for f in groups.get("body", []):
        for k in range(1, len(f) - 1):
            tris.append([f[0], f[k], f[k + 1]])
    joint = {}
    for name, fs in groups.items():
        if name and name.startswith("joint-"):
            ids = sorted({i for f in fs for i in f})
            joint[name] = v[ids].mean(0)
    return v, np.array(tris, np.int64), joint


def head_frame(v, tris, joint):
    body_ids = np.unique(tris)
    bv = v[body_ids]
    top = bv[:, 1].max()
    eye = None
    for k in ("joint-l-eye", "joint-r-eye"):
        if k in joint: eye = joint[k] if eye is None else (eye + joint[k]) / 2
    eye_y = eye[1] if eye is not None else top - 1.15
    head = bv[bv[:, 1] > eye_y - 0.6]
    cx = float(np.median(head[head[:, 1] > eye_y + 0.2][:, 0]))
    sk = head[head[:, 1] > eye_y + 0.2]
    cz = float((sk[:, 2].max() + sk[:, 2].min()) / 2)
    return body_ids, top, eye_y, cx, cz


def scalp_rays(v, body_ids, center, el_min, el_max, nel):
    """Outer scalp distance from `center` per (azimuth, elevation): the farthest head vertex within a 7 degree
    cone around each ray (robust at the crown and over sparse areas); ears limited, then smoothed."""
    p = v[body_ids] - center
    keep = (np.linalg.norm(p, axis=1) < 1.6) & (p[:, 1] > -1.2)
    p = p[keep]
    r = np.linalg.norm(p, axis=1)
    u = p / r[:, None]
    cos_cone = math.cos(math.radians(7))
    grid = np.zeros((nel, AZ))
    for e in range(nel):
        el = el_min + (el_max - el_min) * e / (nel - 1)
        for a in range(AZ):
            az = 2 * math.pi * a / AZ
            d = np.array([math.cos(el) * math.sin(az), math.sin(el), math.cos(el) * math.cos(az)])
            m = (u @ d) > cos_cone
            if m.any(): grid[e, a] = float((r[m] * (u[m] @ d)).max())
    for _ in range(6):
        z = grid == 0
        if not z.any(): break
        up = np.vstack([grid[1:], grid[-1:]]); dn = np.vstack([grid[:1], grid[:-1]])
        nb = np.maximum.reduce([np.roll(grid, 1, 1), np.roll(grid, -1, 1), up, dn])
        grid[z] = nb[z]
    for _ in range(3):
        sm = (np.roll(grid, 3, 1) + np.roll(grid, -3, 1) + np.roll(grid, 6, 1) + np.roll(grid, -6, 1) + grid) / 5
        grid = np.minimum(grid, sm * 1.05)
    for _ in range(3):
        g = (grid * 2 + np.roll(grid, 1, 1) + np.roll(grid, -1, 1)) / 4
        g2 = g.copy(); g2[1:-1] = (g[:-2] + 2 * g[1:-1] + g[2:]) / 4
        grid = np.maximum(g2, grid * 0.995)           # smoothing never cuts into the scalp
    # Near the pole the cone sees few vertices and under-reads; the skull is close to round there, so
    # never let the top rows dip below a blend from the 68-degree row toward its mean.
    e68 = int(round((math.radians(68) - el_min) / (el_max - el_min) * (nel - 1)))
    pole = float(grid[e68].mean())
    for e in range(e68 + 1, nel):
        s = (e - e68) / (nel - 1 - e68)
        grid[e] = np.maximum(grid[e], grid[e68] * (1 - s) + pole * s)
    return grid


def build_cap(v, tris, joint, backwards):
    body_ids, top, eye_y, cx, cz = head_frame(v, tris, joint)
    front_az = math.pi if backwards else 0.0
    # Ray center inside the skull, a little above ear level.
    center = np.array([cx, eye_y + 0.25, cz])
    el_min, el_max, nel = math.radians(-35), math.radians(90), 64
    rays = scalp_rays(v, body_ids, center, el_min, el_max, nel)

    def scalp(az, el):
        a = (az % (2 * math.pi)) / (2 * math.pi) * AZ
        e = (el - el_min) / (el_max - el_min) * (nel - 1)
        a0, e0 = int(a) % AZ, min(nel - 2, max(0, int(e)))
        fa, fe = a - int(a), min(1, max(0, e - e0))
        g = rays
        return ((g[e0, a0] * (1 - fa) + g[e0, (a0 + 1) % AZ] * fa) * (1 - fe) +
                (g[e0 + 1, a0] * (1 - fa) + g[e0 + 1, (a0 + 1) % AZ] * fa) * fe)

    # Band line: front of the cap just above the brows, sloping down to the occiput behind.
    # Worn backwards: the strap edge rides higher on the forehead (cap tipped back).
    def band_y(az):
        rel = math.cos(az - front_az)              # 1 at the cap's front, -1 at its back
        if not backwards:
            return eye_y + 0.34 + 0.10 * (rel - 1) / 2 * 2.6
        # backwards: cap front (bill) at the back of the head, low over the occiput; strap side on the forehead
        rel_head = math.cos(az)                     # 1 at the face
        return eye_y + 0.42 - 0.26 * (1 - rel_head) / 2 * 2.0

    def band_el(az):
        # elevation (from center) where the scalp meets the band height
        lo, hi = el_min, math.radians(60)
        for _ in range(30):
            mid = (lo + hi) / 2
            y = center[1] + math.sin(mid) * (scalp(az, mid) + ALLOW)
            if y < band_y(az): lo = mid
            else: hi = mid
        return (lo + hi) / 2

    def crown_point(az, t):
        """t in [0,1]: band (0) to the top (1). Structured front panels rise almost vertically from the bill
        (about 5.7 cm, a mid-profile cap) before curving back over the head."""
        e0 = band_el(az)
        el = e0 + (math.radians(89.5) - e0) * (1 - (1 - t) ** 1.15)
        r = scalp(az, el) + ALLOW
        d = np.array([math.cos(el) * math.sin(az), math.sin(el), math.cos(el) * math.cos(az)])
        p = center + d * r
        frontness = max(0.0, math.cos(az - front_az))
        if frontness > 0.3:
            r0 = scalp(az, e0) + ALLOW
            base_h = math.cos(e0) * r0
            lift = p[1] - (center[1] + math.sin(e0) * r0)
            if lift < 0.57:
                k = ((frontness - 0.3) / 0.7) ** 1.5 * (1 - (lift / 0.57) ** 2)
                horiz = math.cos(el) * r
                want = max(horiz, horiz + (base_h - horiz) * k)
                p = np.array([center[0] + want * math.sin(az), p[1], center[2] + want * math.cos(az)])
        return p, d

    verts, uvs, faces, part = [], [], [], []

    def add(p, uv, tag):
        verts.append(p); uvs.append(uv); part.append(tag); return len(verts) - 1

    # Rear opening (cap's back): arch half-width 26 deg, height up to 3.2 cm above the band.
    def in_opening(az, height_above_band):
        d = abs(((az - (front_az + math.pi)) + math.pi) % (2 * math.pi) - math.pi)
        half = math.radians(26)
        if d >= half: return False
        return height_above_band < 0.32 * math.sqrt(1 - (d / half) ** 2) and height_above_band > 0.10

    # ---- six crown panels (seams at front center and every 60 deg)
    PS, RS = 20, 28
    for k in range(6):
        a0 = front_az + math.radians(60 * k)
        grid = []
        for j in range(RS + 1):
            row = []
            for i in range(PS + 1):
                az = a0 + math.radians(60) * i / PS
                p, d = crown_point(az, j / RS)
                # UV: panel atlas on the left half (u 0..0.5), v 0 at band
                row.append(add(p, (0.5 * i / PS, 0.08 + 0.9 * j / RS), "crown"))
            grid.append(row)
        for j in range(RS):
            for i in range(PS):
                az = a0 + math.radians(60) * (i + 0.5) / PS
                pb = verts[grid[0][i]]
                pc = (verts[grid[j][i]] + verts[grid[j + 1][i + 1]]) / 2
                h = pc[1] - pb[1]
                if in_opening(az, h): continue
                q = [grid[j][i], grid[j][i + 1], grid[j + 1][i + 1], grid[j + 1][i]]
                faces += [[q[0], q[1], q[2]], [q[0], q[2], q[3]]]

    # ---- top button
    tp, td = crown_point(0, 1.0)
    bc = tp + np.array([0, 0.02, 0])
    rim = []
    for i in range(16):
        a = 2 * math.pi * i / 16
        rim.append(add(tp + np.array([math.sin(a) * 0.075, 0.005, math.cos(a) * 0.075]), (0.02, 0.98), "button"))
    cidx = add(bc, (0.02, 0.98), "button")
    for i in range(16): faces.append([cidx, rim[(i + 1) % 16], rim[i]])

    # ---- eyelets (dark rings) half-way up each panel
    for k in range(6):
        az = front_az + math.radians(60 * k + 30)
        p, d = crown_point(az, 0.55)
        tang = np.cross(d, [0, 1, 0]); tang /= max(np.linalg.norm(tang), 1e-9)
        up = np.cross(tang, d)
        ring = [add(p + d * 0.004 + (tang * math.cos(2 * math.pi * i / 10) + up * math.sin(2 * math.pi * i / 10)) * 0.028,
                    (0.98, 0.02), "eyelet") for i in range(10)]
        c = add(p + d * 0.002, (0.98, 0.02), "eyelet")
        for i in range(10): faces.append([c, ring[i], ring[(i + 1) % 10]])

    # ---- bill: root along the band across +-62 deg of the front, reaching 7.2 cm, pre-curved, pitched down
    BS = 24
    roots, tips = [], []
    fwd = np.array([math.sin(front_az), 0, math.cos(front_az)])
    for i in range(BS + 1):
        t = i / BS * 2 - 1
        az = front_az + t * math.radians(68)
        p, d = crown_point(az, 0.0)
        horiz = np.array([math.sin(az), 0, math.cos(az)])
        reach = 0.72 * (1 - 0.5 * t * t)
        direction = fwd * 0.75 + horiz * 0.25
        direction /= np.linalg.norm(direction)
        tip = p + direction * reach
        drop = 0.11 + 0.24 * t * t                       # pitched down ~9 deg, sides curved down (framing the face)
        if backwards: drop = 0.20 + 0.24 * t * t
        tip[1] -= drop
        roots.append(p + np.array([0, 0.005, 0])); tips.append(tip)
    T = np.array([0, -0.035, 0])
    rt = [add(roots[i], (0.5 + 0.5 * i / BS, 0.35), "bill") for i in range(BS + 1)]
    tt = [add(tips[i], (0.5 + 0.5 * i / BS, 0.95), "bill") for i in range(BS + 1)]
    rb = [add(roots[i] + T, (0.5 + 0.4 * i / BS, 0.30), "billunder") for i in range(BS + 1)]
    tb = [add(tips[i] + T, (0.5 + 0.4 * i / BS, 0.30), "billunder") for i in range(BS + 1)]
    # sandwich: the contrasting layer showing along the bill's edge
    se0 = [add(tips[i] + np.array([0, -0.008, 0]), (0.94, 0.18), "sandwich") for i in range(BS + 1)]
    se1 = [add(tips[i] + T + np.array([0, 0.008, 0]), (0.94, 0.18), "sandwich") for i in range(BS + 1)]
    for i in range(BS):
        faces += [[rt[i], tt[i + 1], rt[i + 1]], [rt[i], tt[i], tt[i + 1]]]
        faces += [[rb[i], rb[i + 1], tb[i + 1]], [rb[i], tb[i + 1], tb[i]]]
        faces += [[tt[i], se0[i], se0[i + 1]], [tt[i], se0[i + 1], tt[i + 1]]]
        faces += [[se0[i], se1[i], se1[i + 1]], [se0[i], se1[i + 1], se0[i + 1]]]
        faces += [[se1[i], tb[i], tb[i + 1]], [se1[i], tb[i + 1], se1[i + 1]]]

    # ---- strap across the bottom of the opening
    SS = 14
    st0, st1 = [], []
    for i in range(SS + 1):
        az = front_az + math.pi + math.radians(32) * (i / SS * 2 - 1)
        p0, d0 = crown_point(az, 0.0)
        p1 = p0 + np.array([0, 0.12, 0])
        st0.append(add(p0 + d0 * 0.012, (0.52 + 0.46 * i / SS, 0.02), "strap"))
        st1.append(add(p1 + d0 * 0.012, (0.52 + 0.46 * i / SS, 0.14), "strap"))
    for i in range(SS):
        faces += [[st0[i], st0[i + 1], st1[i + 1]], [st0[i], st1[i + 1], st1[i]]]
    # ---- shadowed inside of the cap behind the opening: a curved patch following the crown just above the scalp
    SR = 10
    sh = []
    for j in range(SR + 1):
        row = []
        for i in range(SS + 1):
            az = front_az + math.pi + math.radians(32) * (i / SS * 2 - 1)
            q, d = crown_point(az, 0.34 * j / SR)
            row.append(add(q - d * (ALLOW * 0.2), (0.99, 0.2), "shadow"))
        sh.append(row)
    for j in range(SR):
        for i in range(SS):
            faces += [[sh[j][i], sh[j + 1][i + 1], sh[j][i + 1]], [sh[j][i], sh[j + 1][i], sh[j + 1][i + 1]]]
            faces += [[sh[j][i], sh[j][i + 1], sh[j + 1][i + 1]], [sh[j][i], sh[j + 1][i + 1], sh[j + 1][i]]]   # both sides (app draws one)

    # ---- interior (cap anatomy): crown lining, white buckram behind the two front panels,
    #      seam tape over every inside seam, sweatband around the band.
    LP, LR = 10, 16
    for k in range(6):
        a0 = front_az + math.radians(60 * k)
        front_panel = k in (0, 5)
        u0 = 0.70 if front_panel else 0.50
        tag = "buckram" if front_panel else "lining"
        grid = []
        for j in range(LR + 1):
            row = []
            for i in range(LP + 1):
                az = a0 + math.radians(60) * i / LP
                p, d = crown_point(az, 0.97 * j / LR)
                row.append(add(p - d * (ALLOW * 0.35), (u0 + 0.2 * i / LP, 0.16 + 0.12 * j / LR), tag))
            grid.append(row)
        for j in range(LR):
            for i in range(LP):
                az = a0 + math.radians(60) * (i + 0.5) / LP
                h = ((verts[grid[j][i]] + verts[grid[j + 1][i + 1]]) / 2)[1] - verts[grid[0][i]][1]
                if in_opening(az, h): continue
                q = [grid[j][i], grid[j][i + 1], grid[j + 1][i + 1], grid[j + 1][i]]
                faces += [[q[0], q[2], q[1]], [q[0], q[3], q[2]]]          # facing inward
    # seam tape: 1.2 cm strips down every seam, from the sweatband to the button
    TR = 18
    for k in range(6):
        az = front_az + math.radians(60 * k)
        L, R = [], []
        for j in range(TR + 1):
            t = 0.08 + 0.87 * j / TR
            p, d = crown_point(az, t)
            tang = np.cross([0, 1, 0], d); n = np.linalg.norm(tang)
            tang = tang / n if n > 1e-6 else np.array([math.cos(az), 0, -math.sin(az)])
            base = p - d * (ALLOW * 0.55)
            L.append(add(base - tang * 0.06, (0.94, 0.22), "tape")); R.append(add(base + tang * 0.06, (0.94, 0.22), "tape"))
        for j in range(TR):
            faces += [[L[j], R[j + 1], R[j]], [L[j], L[j + 1], R[j + 1]]]
    # sweatband: 3 cm band just inside the band line, all the way round except across the rear opening
    SB = 96
    lo_, hi_ = [], []
    for i in range(SB + 1):
        az = front_az + 2 * math.pi * i / SB
        p, d = crown_point(az, 0.0)
        hz = np.array([d[0], 0, d[2]]); hz /= max(np.linalg.norm(hz), 1e-9)
        b = p - hz * (ALLOW * 0.7)
        q, dq = crown_point(az, 0.14)                     # follow the crown up ~3 cm so it never pokes outside
        lo_.append(add(b, (0.94, 0.26), "sweatband")); hi_.append(add(q - dq * (ALLOW * 0.7), (0.94, 0.26), "sweatband"))
    for i in range(SB):
        az = front_az + 2 * math.pi * (i + 0.5) / SB
        if in_opening(az, 0.2): continue
        faces += [[lo_[i], hi_[i + 1], lo_[i + 1]], [lo_[i], hi_[i], hi_[i + 1]]]

    return np.array(verts), np.array(uvs, np.float32), np.array(faces, np.int64), part, body_ids


def bind(points, v, tris):
    """Closest body triangle for each point: vertex indices, barycentric weights, offset (MakeHuman proxy)."""
    head_tris = tris[(v[tris][:, :, 1].min(1) > v[:, 1].max() - 3.2)]
    A, B, C = v[head_tris[:, 0]], v[head_tris[:, 1]], v[head_tris[:, 2]]
    idx = np.zeros((len(points), 3), np.uint32); w = np.zeros((len(points), 3), np.float32); off = np.zeros((len(points), 3), np.float32)
    for k, p in enumerate(points):
        # closest point on each triangle (vectorized, Ericson)
        ab, ac, ap = B - A, C - A, p - A
        d1, d2 = (ab * ap).sum(1), (ac * ap).sum(1)
        bp = p - B; d3, d4 = (ab * bp).sum(1), (ac * bp).sum(1)
        cp = p - C; d5, d6 = (ab * cp).sum(1), (ac * cp).sum(1)
        va = d3 * d6 - d5 * d4; vb = d5 * d2 - d1 * d6; vc = d1 * d4 - d3 * d2
        denom = va + vb + vc
        denom[denom == 0] = 1e-12
        v_ = vb / denom; w_ = vc / denom
        u_ = 1 - v_ - w_
        # clamp to triangle (approximate: project barycentrics onto the simplex)
        bc = np.stack([u_, v_, w_], 1)
        bc = np.clip(bc, 0, None); bc /= np.maximum(bc.sum(1, keepdims=True), 1e-12)
        q = bc[:, :1] * A + bc[:, 1:2] * B + bc[:, 2:3] * C
        dist = np.linalg.norm(q - p, axis=1)
        j = int(np.argmin(dist))
        idx[k] = head_tris[j]; w[k] = bc[j]; off[k] = p - q[j]
    return idx, w, off


def texture(path, color_note):
    W, H = 2048, 1024
    img = Image.new("RGB", (W, H), (232, 232, 232))
    px = img.load()
    rng = np.random.default_rng(7)
    noise = rng.normal(0, 5, (H, W))
    arr = np.array(img, np.float32)
    yy, xx = np.mgrid[0:H, 0:W]
    twill = ((xx + yy) % 6 < 3) * 6.0 - 3.0      # diagonal twill weave
    arr += (noise + twill)[..., None]
    img = Image.fromarray(np.clip(arr, 0, 255).astype(np.uint8))
    d = ImageDraw.Draw(img)
    half = W // 2
    # crown panels (left half): seam ridges at both panel edges, stitch rows beside them, band at the bottom
    for x in (2, half - 3):
        d.line([(x, 0), (x, H)], fill=(150, 150, 150), width=6)
    for x in (16, half - 17):
        for y in range(0, H, 18): d.line([(x, y), (x, y + 9)], fill=(170, 170, 170), width=3)
    yb = int(H * (1 - 0.08))
    d.rectangle([0, yb, half, H], fill=(205, 205, 205))
    for y in range(0, H, 1): pass
    # bill (right half): stitch rows parallel to the outer edge (top of the region)
    for k, v in enumerate((0.90, 0.86, 0.82, 0.78, 0.74, 0.70, 0.66)):
        y = int(H * (1 - v))
        for x in range(half + 6, W - 6, 16): d.line([(x, y), (x + 8, y)], fill=(175, 175, 175), width=3)
    # strap (bottom strip of the right half): darker with snap holes
    ys0, ys1 = int(H * (1 - 0.14)), int(H * (1 - 0.02))
    d.rectangle([half, ys0, W, ys1], fill=(120, 120, 120))
    for x in range(half + 60, W - 40, 110): d.ellipse([x, ys0 + 40, x + 36, ys0 + 76], fill=(60, 60, 60))
    # undervisor (u .5-.9, v .30): a quieter shade than the top of the bill
    d.rectangle([half, int(H * 0.67), int(W * 0.9), int(H * 0.73)], fill=(140, 140, 140))
    # inside: lining (u .5-.7) slightly darker, buckram (u .7-.9) near-white, v .16-.28
    y0, y1 = int(H * 0.72), int(H * 0.84)
    d.rectangle([half, y0, int(W * 0.7), y1], fill=(185, 185, 185))
    d.rectangle([int(W * 0.7), y0, int(W * 0.9), y1], fill=(250, 250, 250))
    # swatches (u .92-.96): sandwich v .18, seam tape v .22, sweatband v .26
    x0, x1 = int(W * 0.92), int(W * 0.96)
    d.rectangle([x0, int(H * 0.80), x1, int(H * 0.84)], fill=(255, 255, 255))   # sandwich
    d.rectangle([x0, int(H * 0.76), x1, int(H * 0.80)], fill=(120, 120, 120))   # seam tape
    d.rectangle([x0, int(H * 0.72), x1, int(H * 0.76)], fill=(165, 165, 165))   # sweatband
    # eyelet / shadow / button swatches
    d.rectangle([W - 60, H - 60, W, H], fill=(40, 40, 40))       # eyelet (u .98, v .02)
    d.rectangle([W - 40, int(H * 0.75), W, int(H * 0.85)], fill=(25, 25, 25))  # shadow (u .99, v .2)
    img = img.filter(ImageFilter.GaussianBlur(0.6))
    img.save(path)


def write_item(lib, iid, name, positions, uvs, faces, idx, w, off, scales, backwards):
    idir = Path(lib) / "items" / iid
    idir.mkdir(parents=True, exist_ok=True)
    texture(idir / "diffuse.png", "")
    write_bin(idir / "item.bin", {"kind": "item", "id": iid, "scales": scales, "zDepth": 60},
              {"positions": positions.astype(np.float32), "uvs": uvs.astype(np.float32),
               "triangles": faces.astype(np.uint32).reshape(-1),
               "bindIndex": idx.reshape(-1), "bindWeight": w.reshape(-1), "bindOffset": off.reshape(-1),
               "deleteVerts": np.zeros(0, np.uint32)})
    return {"id": iid, "name": name, "slot": "hat", "pack": "dmx-studio", "license": "CC0",
            "author": "DMX Studio (Red Velvet Studios)", "tags": ["cap", "baseball", "casual", "unisex"] + (["backwards"] if backwards else []),
            "styles": ["casual", "sport"], "gender": "any", "file": f"items/{iid}/item.bin",
            "textures": {"diffuseTexture": f"items/{iid}/diffuse.png"}, "thumb": None, "transparent": False,
            "diffuseColor": [1, 1, 1], "vertices": int(len(positions))}


def scale_refs(v, tris, joint):
    body_ids, top, eye_y, cx, cz = head_frame(v, tris, joint)
    bv = v[body_ids]
    near = body_ids[np.abs(v[body_ids][:, 1] - (eye_y + 0.25)) < 0.08]
    xl = near[np.argmax(v[near][:, 0])]; xr = near[np.argmin(v[near][:, 0])]
    zf = near[np.argmax(v[near][:, 2])]; zb = near[np.argmin(v[near][:, 2])]
    yt = body_ids[np.argmax(v[body_ids][:, 1])]
    chin = body_ids[np.argmin(np.where(np.abs(v[body_ids][:, 0] - cx) < 0.1, v[body_ids][:, 1] + (v[body_ids][:, 1] < eye_y - 1.4) * 99, 99))]
    s = lambda a, b, ax: [int(a), int(b), float(abs(v[a][ax] - v[b][ax]))]
    return [s(xl, xr, 0), s(yt, chin, 1), s(zf, zb, 2)]


def raster(views, size=420):
    """views: list of (vertices Nx3, triangles Mx3, rgb). Orthographic z-buffer render, returns HxWx3."""
    allv = np.vstack([v[np.unique(f)] for v, f, _ in views])
    lo, hi = allv.min(0), allv.max(0)
    span = max(hi[0] - lo[0], hi[1] - lo[1]) * 1.1
    cx, cy = (lo[0] + hi[0]) / 2, (lo[1] + hi[1]) / 2
    img = np.full((size, size, 3), 0.12); zb = np.full((size, size), -1e9)
    light = np.array([0.35, 0.45, 0.82]); light /= np.linalg.norm(light)
    for V, F, rgb in views:
        T = V[F]
        n = np.cross(T[:, 1] - T[:, 0], T[:, 2] - T[:, 0]); n /= np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-12)
        shade = 0.3 + 0.7 * np.abs(n @ light)
        P = np.empty_like(T)
        P[..., 0] = (T[..., 0] - cx) / span * size + size / 2
        P[..., 1] = size / 2 - (T[..., 1] - cy) / span * size
        P[..., 2] = T[..., 2]
        for k in range(len(F)):
            t = P[k]
            x0, x1 = int(max(0, np.floor(t[:, 0].min()))), int(min(size - 1, np.ceil(t[:, 0].max())))
            y0, y1 = int(max(0, np.floor(t[:, 1].min()))), int(min(size - 1, np.ceil(t[:, 1].max())))
            if x1 < x0 or y1 < y0: continue
            xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
            (ax, ay, az), (bx, by, bz), (qx, qy, qz) = t
            d = (by - qy) * (ax - qx) + (qx - bx) * (ay - qy)
            if abs(d) < 1e-12: continue
            w0 = ((by - qy) * (xs - qx) + (qx - bx) * (ys - qy)) / d
            w1 = ((qy - ay) * (xs - qx) + (ax - qx) * (ys - qy)) / d
            w2 = 1 - w0 - w1
            m = (w0 >= -1e-6) & (w1 >= -1e-6) & (w2 >= -1e-6)
            if not m.any(): continue
            z = w0 * az + w1 * bz + w2 * qz
            sub = zb[y0:y1 + 1, x0:x1 + 1]
            upd = m & (z > sub)
            sub[upd] = z[upd]
            img[y0:y1 + 1, x0:x1 + 1][upd] = np.array(rgb) * shade[k]
    return img


def rotate_y(V, deg, about):
    a = math.radians(deg); c, s_ = math.cos(a), math.sin(a)
    R = np.array([[c, 0, s_], [0, 1, 0], [-s_, 0, c]])
    return (V - about) @ R.T + about


def preview(v, tris, caps, out):
    top = v[np.unique(tris)][:, 1].max()
    ht = tris[v[tris][:, :, 1].min(1) > top - 2.6]
    about = v[np.unique(ht)].mean(0)
    rows = []
    for label, P, F, part, color in caps:
        pal = {"crown": color, "button": color, "bill": color, "strap": tuple(0.6 * x for x in color),
               "billunder": (0.45, 0.47, 0.45), "sandwich": (0.92, 0.92, 0.9), "lining": tuple(0.8 * x for x in color),
               "buckram": (0.93, 0.93, 0.9), "tape": (0.55, 0.55, 0.57), "sweatband": (0.62, 0.62, 0.62),
               "eyelet": (0.05, 0.05, 0.06), "shadow": (0.05, 0.05, 0.06)}
        groups = [(F[np.array([pt == tag for pt in part])[F].all(1)], col) for tag, col in pal.items()]
        tiles = []
        for deg in (0, 90, 180, 35):       # front, character's left side, back, three-quarter
            Pr = rotate_y(P, deg, about)
            tiles.append(raster([(rotate_y(v, deg, about), ht, (0.86, 0.69, 0.58))] + [(Pr, f, c) for f, c in groups]))
        # product-shot view of the inside, cap alone, looking up into the crown
        a = math.radians(-115); c, s_ = math.cos(a), math.sin(a)
        Rx = np.array([[1, 0, 0], [0, c, -s_], [0, s_, c]])
        Pi = (rotate_y(P, 25, about) - about) @ Rx.T + about
        tiles.append(raster([(Pi, f, c) for f, c in groups]))
        rows.append(np.hstack(tiles))
    img = (np.vstack(rows) * 255).clip(0, 255).astype(np.uint8)
    Image.fromarray(img).save(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--mh", required=True); ap.add_argument("--lib"); ap.add_argument("--preview")
    a = ap.parse_args()
    v, tris, joint = load_body(a.mh)
    caps, entries = [], []
    refs = scale_refs(v, tris, joint)
    for backwards in (False, True):
        P, UV, F, part, body_ids = build_cap(v, tris, joint, backwards)
        print(("backwards" if backwards else "forward"), "cap:", len(P), "verts", len(F), "triangles")
        caps.append(("backwards" if backwards else "forward", P, F, part, (0.15, 0.2, 0.45) if not backwards else (0.4, 0.2, 0.5)))
        if a.lib:
            idx, w, off = bind(P, v, tris)
            iid = "dmx_baseball_cap" + ("_backwards" if backwards else "")
            name = "Baseball Cap" + (" (backwards)" if backwards else "")
            entries.append(write_item(a.lib, iid, name, P, UV, F, idx, w, off, refs, backwards))
            print("  bound; max offset dm", float(np.linalg.norm(off, axis=1).max()))
    if a.lib:
        cat_path = Path(a.lib) / "catalog.json"
        cat = json.load(open(cat_path))
        cat["items"] = [i for i in cat["items"] if not i["id"].startswith("dmx_baseball_cap")] + entries
        json.dump(cat, open(cat_path, "w"), indent=1)
    if a.preview:
        Path(a.preview).mkdir(parents=True, exist_ok=True)
        preview(v, tris, caps, Path(a.preview) / "caps-preview.png")


if __name__ == "__main__":
    main()
