"""DMX Studio's own strands-to-cards converter, step 1: a strand hairstyle -> guide curves the app grows cards along.

A strand style (Joseph's `.data` files: int32 strand count, then per strand int32 point count + float32 xyz) holds
~10,000 strands. The app can't draw those in real time, so this picks a few hundred guide strands that carry the
style's flow: strands are grouped by where they grow (k-means on the roots), and each group keeps its most typical
real strand (the medoid — an average would smooth the waves and curls away).

Coordinates are stored relative to the cranium (an ellipsoid fitted to the top of the head the strands were grown
on): the app fits the same ellipsoid to each character's own head and maps the guides onto it, so one style fits
every head shape and size. The app then grows its usual layered cards (hairline, part, baby hairs, colours, ears and
face kept clear, body collision) with every root following the nearest guides.

Usage: python3 strands_to_guides.py head_model.obj style.data out.json [--guides 450] [--name "Style Name"]
"""
import argparse, json, struct
import numpy as np

POINTS = 28  # points per guide (resampled by length): enough to keep each strand's real bends


def load_strands(path):
    b = open(path, "rb").read()
    n = struct.unpack_from("<i", b, 0)[0]; off = 4; out = []
    for _ in range(n):
        k = struct.unpack_from("<i", b, off)[0]; off += 4
        if k > 1:
            out.append(np.frombuffer(b, dtype="<f4", count=k * 3, offset=off).reshape(k, 3).astype(np.float64))
        off += 12 * k
    return out


def resample(s, n=POINTS):
    seg = np.linalg.norm(np.diff(s, axis=0), axis=1)
    cum = np.r_[0, np.cumsum(seg)]
    if cum[-1] < 1e-5:
        return None
    t = np.linspace(0, cum[-1], n)
    return np.stack([np.interp(t, cum, s[:, i]) for i in range(3)], 1)


def cranium(V):
    """Axis-aligned ellipsoid fitted to the top 9 cm of the head (same rule as the app)."""
    top = V[:, 1].max(); P = V[V[:, 1] > top - 0.09]
    x, y, z = P.T
    a, b, c, d, e, f = np.linalg.lstsq(np.c_[x * x, y * y, z * z, x, y, z], np.ones(len(P)), rcond=None)[0]
    ctr = np.array([-d / (2 * a), -e / (2 * b), -f / (2 * c)])
    g = 1 + a * ctr[0] ** 2 + b * ctr[1] ** 2 + c * ctr[2] ** 2
    return ctr, np.sqrt(g / np.array([a, b, c]))


def ear_mid(V, ctr):
    """Head landmark, measured the same way on any head mesh (the app does the same): the ears are where the head's
    width jumps out (>5 % past the skull) in 1 cm slices below the top, until it falls back. Returns the height of the
    ears' middle, or None when no ear bump is found."""
    top = V[:, 1].max(); w = {}
    for d in range(4, 27):
        s = V[(V[:, 1] < top - d / 100 + 0.005) & (V[:, 1] > top - d / 100 - 0.005)]
        if len(s): w[d] = np.abs(s[:, 0] - ctr[0]).max()
    run = 0.0; start = None
    for d in sorted(w):
        if start is None:
            if d >= 8 and run > 0 and w[d] > run * 1.05: start = d
            else: run = max(run, w[d])
        elif w[d] < w.get(start - 1, run):
            return float(top - (start + d) / 2 / 100)
    return None


def kmeans_centres(X, k, iters=20, seed=1):
    rng = np.random.default_rng(seed)
    C = X[rng.choice(len(X), k, replace=False)]
    for _ in range(iters):
        lab = np.concatenate([((X[i:i + 4000, None, :] - C[None]) ** 2).sum(-1).argmin(1) for i in range(0, len(X), 4000)])
        for j in range(k):
            m = lab == j
            if m.any(): C[j] = X[m].mean(0)
    return C


def kmeans(X, k, iters=20, seed=1):
    rng = np.random.default_rng(seed)
    C = X[rng.choice(len(X), k, replace=False)]
    for _ in range(iters):
        d = ((X[:, None, :] - C[None]) ** 2).sum(-1)
        lab = d.argmin(1)
        for j in range(k):
            m = lab == j
            if m.any(): C[j] = X[m].mean(0)
    return lab


def find_part(guides):
    """Parting (cranium units): on the top front of the head, guides left of it head left and right of it head right.
    None when no clean split exists (combed back, centre-less styles)."""
    xs, ds = [], []
    for g in guides:
        r = g[0]
        if r[1] > 0.45 and r[2] > -0.2:
            d = g[min(3, len(g) - 1)] - r
            if abs(d[0]) > 0.02: xs.append(r[0]); ds.append(np.sign(d[0]))
    if len(xs) < 12: return None
    xs, ds = np.array(xs), np.array(ds)
    best, bx = 0, None
    for x in np.linspace(-0.6, 0.6, 49):
        acc = np.mean(np.where(xs < x, ds < 0, ds > 0))
        if acc > best: best, bx = acc, x
    return round(float(bx), 4) if best > 0.85 else None


CARD_POINTS = 16


def make_cards(Q, rad, k=1800, seed=2):
    """Cards straight from the strands (how professional strands-to-cards tools work): bundles of strands that grow
    close together AND follow the same path become one card. Each card keeps the bundle's real centreline, lies across
    the bundle's real spread (the main direction the strands fan out in, at each point along it) and is as wide as the
    bundle is. Depth order: inner cards first. Returns the cards in cranium units, widths in metres of the source head."""
    n, P = Q.shape[0], Q.shape[1]
    idx = np.linspace(0, P - 1, CARD_POINTS).round().astype(int)
    S = Q[:, idx]                                              # (n, 16, 3)
    feat = np.concatenate([S[:, 0] * 2.0, S[:, CARD_POINTS // 3], S[:, 2 * CARD_POINTS // 3] * 0.7], 1)
    C = kmeans_centres(feat, min(k, n), iters=12, seed=seed)
    lab = np.concatenate([((feat[i:i + 2000, None] - C[None]) ** 2).sum(-1).argmin(1) for i in range(0, n, 2000)])
    cards = []
    scale = rad.mean()
    for j in range(len(C)):
        m = np.where(lab == j)[0]
        if len(m) == 0: continue
        B = S[m]                                               # members
        centre = B.mean(0)
        side = np.zeros((CARD_POINTS, 3)); width = np.zeros(CARD_POINTS)
        for t in range(CARD_POINTS):
            tan = centre[min(t + 1, CARD_POINTS - 1)] - centre[max(t - 1, 0)]
            tan /= (np.linalg.norm(tan) + 1e-9)
            d = B[:, t] - centre[t]
            d = d - np.outer(d @ tan, tan)                     # spread across the strand direction
            if len(m) >= 3:
                u, sv, vt = np.linalg.svd(d, full_matrices=False); ax = vt[0]; spread = sv[0] / np.sqrt(len(m))
            else:
                ax = np.cross(tan, centre[t] / (np.linalg.norm(centre[t]) + 1e-9)); ax /= (np.linalg.norm(ax) + 1e-9)
                spread = np.linalg.norm(d, axis=1).max() if len(m) > 1 else 0
            if t > 0 and np.dot(ax, side[t - 1]) < 0: ax = -ax   # no flips along the card
            side[t] = ax
            width[t] = np.clip(4 * spread * scale, 0.004, 0.03)  # ±2σ of the bundle, 4 mm … 3 cm
        cards.append((float(np.linalg.norm(centre[CARD_POINTS // 2])), len(m), centre, side, width))
    cards.sort(key=lambda c: c[0])                           # inner first
    return cards


def encode_cards(cards):
    """Compact: positions and directions as int16 (cranium units / 1e-3 and unit vectors / 3e-5), widths in 0.1 mm."""
    import base64
    pos = np.concatenate([c[2] for c in cards]).ravel(); sd = np.concatenate([c[3] for c in cards]).ravel()
    w = np.concatenate([c[4] for c in cards])
    q = lambda a, s: base64.b64encode(np.clip(np.round(a / s), -32767, 32767).astype('<i2').tobytes()).decode()
    return {"count": len(cards), "points": CARD_POINTS, "strands": [c[1] for c in cards],
            "pos": q(pos, 1e-3), "side": q(sd, 3.1e-5), "width": base64.b64encode(np.round(w * 1e4).astype('<u2').tobytes()).decode()}


def convert(head_obj, strands_path, guides=700, name=None, cards=True):
    V = np.array([[float(x) for x in l.split()[1:4]] for l in open(head_obj) if l.startswith("v ")])
    ctr, rad = cranium(V)
    em = ear_mid(V, ctr)
    S = [r for r in (resample(s) for s in load_strands(strands_path)) if r is not None]
    S = np.array(S)                                   # (n, POINTS, 3)
    Q = (S - ctr) / rad                               # cranium units
    roots = Q[:, 0]
    k = min(guides, len(Q))
    # More guides where reading matters most: the front hairline, temples and the top (the part). Those roots count
    # three times in the clustering, so their groups are smaller and their guides follow the data more closely.
    front = (roots[:, 2] > 0.25) | (roots[:, 1] > 0.55)
    weighted = np.concatenate([roots, roots[front], roots[front]])
    centres = kmeans_centres(weighted, k)
    lab = ((roots[:, None] - centres[None]) ** 2).sum(-1).argmin(1)
    out = []
    for j in range(k):
        idx = np.where(lab == j)[0]
        if len(idx) == 0: continue
        G = Q[idx]
        rel = G - G[:, :1]                            # shape from its own root
        mean = rel.mean(0)
        med = idx[np.argmin(((rel - mean) ** 2).sum((1, 2)))]
        out.append({"n": int(len(idx)), "p": np.round(Q[med], 4).ravel().tolist()})
    part = find_part([np.array(g["p"]).reshape(-1, 3) for g in out])
    card_data = encode_cards(make_cards(Q, rad)) if cards else None
    lengths = np.linalg.norm(np.diff(S, axis=1), axis=2).sum(1)
    return {"name": name or strands_path.rsplit("/", 1)[-1].rsplit(".", 1)[0], "format": 1, "points": POINTS,
            "units": "cranium (x-cx)/rx", "source_cranium": {"centre": ctr.round(5).tolist(), "radii": rad.round(5).tolist()},
            # head landmarks of the head the strands were grown on: the app maps heights between these and its own head's
            "landmarks": {"top": round(float(V[:, 1].max()), 5), "ear_mid": None if em is None else round(em, 5)},
            "strands": int(len(S)), "median_length_m": round(float(np.median(lengths)), 4),
            "part_x": part, "guides": out, "cards": card_data}


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("head"); ap.add_argument("strands"); ap.add_argument("out")
    ap.add_argument("--guides", type=int, default=700); ap.add_argument("--name")
    a = ap.parse_args()
    r = convert(a.head, a.strands, a.guides, a.name)
    json.dump(r, open(a.out, "w"), separators=(",", ":"))
    print(r["name"], len(r["guides"]), "guides from", r["strands"], "strands, median length", r["median_length_m"], "m")
