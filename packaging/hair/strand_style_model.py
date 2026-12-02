"""DMX Studio's own strand style generator.

Learns a "style space" from converted strand styles (strands_to_guides.py output) and makes new strand hairstyles
from it — no outside tool or model needed afterwards.

  fit:       every style is re-sampled on one shared set of roots over the scalp (cranium units), each root's curve
             blended from the style's nearest guides (never across its parting); PCA over all styles gives a mean
             style plus the main ways styles differ (length, fall, volume, part side, waves ...).
  generate:  blend named styles, or sample new ones from the space, then adjust length / waves / volume; writes a
             guide file the app grows directly (same format as the converter) and, optionally, full strands
             (.data, the same format as the input) for reference renders.

Usage:
  python3 strand_style_model.py fit <guides dir> model.npz
  python3 strand_style_model.py generate model.npz out.json [--like a b ...] [--weights ...] [--random SEED]
         [--temperature 0.7] [--length 1.0] [--waves 1.0] [--volume 1.0] [--name "..."] [--strands out.data]
"""
import argparse, glob, json, os, struct
import numpy as np

ROOTS = 450


def load_guides(path):
    d = json.load(open(path))
    P = d["points"]
    G = np.array([np.array(g["p"], float).reshape(P, 3) for g in d["guides"]])
    return d, G


def kmeans(X, k, iters=25, seed=3):
    rng = np.random.default_rng(seed)
    C = X[rng.choice(len(X), k, replace=False)].copy()
    for _ in range(iters):
        lab = ((X[:, None] - C[None]) ** 2).sum(-1).argmin(1)
        for j in range(k):
            m = lab == j
            if m.any(): C[j] = X[m].mean(0)
    return C


def resample_on(roots, G):
    """Each shared root's curve (relative to the root) from the style's nearest guides, as the app does."""
    gr = G[:, 0]
    d2 = ((roots[:, None] - gr[None]) ** 2).sum(-1)
    near = np.argsort(d2, 1)[:, :4]
    out = np.zeros((len(roots), G.shape[1], 3)); cover = np.zeros(len(roots))
    for i, nb in enumerate(near):
        d0 = G[nb[0], 2] - G[nb[0], 0]
        acc = 0; ws = 0
        for j in nb:
            dj = G[j, 2] - G[j, 0]
            if j != nb[0] and np.dot(dj, d0) / (np.linalg.norm(dj) * np.linalg.norm(d0) + 1e-9) < 0.3: continue
            w = 1 / (np.sqrt(d2[i, j]) + 0.04) ** 2
            acc = acc + (G[j] - G[j, 0]) * w; ws += w
        out[i] = acc / ws
        cover[i] = np.sqrt(d2[i, nb[0]])
    return out, cover


def fit(guides_dir, out):
    files = sorted(glob.glob(os.path.join(guides_dir, "*.json")))
    styles = [(os.path.basename(f)[:-5],) + load_guides(f) for f in files]
    allroots = np.concatenate([G[:, 0] for _, _, G in styles])
    roots = kmeans(allroots[np.random.default_rng(0).choice(len(allroots), min(40000, len(allroots)), replace=False)], ROOTS)
    shapes, covers, parts, lengths = [], [], [], []
    for name, d, G in styles:
        s, c = resample_on(roots, G)
        shapes.append(s); covers.append(c)
        parts.append(np.nan if d.get("part_x") is None else d["part_x"]); lengths.append(d["median_length_m"])
    X = np.array(shapes).reshape(len(styles), -1)
    mean = X.mean(0); U, S, Vt = np.linalg.svd(X - mean, full_matrices=False)
    k = min(32, len(styles) - 1)
    coef = (X - mean) @ Vt[:k].T
    var = (S ** 2) / (S ** 2).sum()
    np.savez_compressed(out, names=np.array([n for n, _, _ in styles]), roots=roots, mean=mean, comps=Vt[:k], coef=coef,
                        covers=np.array(covers), parts=np.array(parts), lengths=np.array(lengths),
                        points=styles[0][2].shape[1], cranium=json.dumps(styles[0][1]["source_cranium"]),
                        landmarks=json.dumps(styles[0][1].get("landmarks")))
    print(f"{len(styles)} styles, {ROOTS} shared roots; first components explain",
          ", ".join(f"{v * 100:.0f}%" for v in var[:6]), f"(top {k}: {var[:k].sum() * 100:.0f}%)")


def arc_resize(c, factor):
    """Lengthen or shorten a curve (relative to its root) along its own path; extra length falls with gravity."""
    seg = np.linalg.norm(np.diff(c, axis=0), axis=1); cum = np.r_[0, np.cumsum(seg)]; L = cum[-1]
    if L < 1e-6: return c
    t = np.linspace(0, L * factor, len(c)); out = []
    end_dir = c[-1] - c[-2]; end_dir = end_dir / (np.linalg.norm(end_dir) + 1e-9)
    for ti in t:
        if ti <= L: out.append([np.interp(ti, cum, c[:, i]) for i in range(3)])
        else:
            dirn = end_dir * 0.4 + np.array([0, -1.0, 0]) * 0.6; dirn /= np.linalg.norm(dirn)
            out.append(c[-1] + dirn * (ti - L))
    return np.array(out)


def smooth(c, k=5):
    pad = np.r_[np.repeat(c[:1], k // 2, 0), c, np.repeat(c[-1:], k // 2, 0)]
    return np.array([pad[i:i + k].mean(0) for i in range(len(c))])


def generate(model, out, like=None, weights=None, random=None, temperature=0.7, length=1.0, waves=1.0, volume=1.0,
             name=None, strands=None):
    M = np.load(model, allow_pickle=False)
    names = list(M["names"]); coef = M["coef"]; P = int(M["points"]); roots = M["roots"]
    if like:
        idx = [next(i for i, n in enumerate(names) if n == l or n.startswith(l) or f"-{l}-" in n) for l in like]
        w = np.array(weights if weights else [1.0] * len(idx), float); w /= w.sum()
        c = (coef[idx] * w[:, None]).sum(0); cover = (M["covers"][idx] * w[:, None]).sum(0)
        part = np.nanmean([M["parts"][i] for i in idx]) if any(not np.isnan(M["parts"][i]) for i in idx) else None
    else:
        rng = np.random.default_rng(random or 0)
        mu, sd = coef.mean(0), coef.std(0)
        c = mu + rng.standard_normal(len(mu)) * sd * temperature
        near = np.argsort(((coef - c) ** 2).sum(1))[:3]               # the closest real styles say where hair grows
        cover = M["covers"][near].mean(0)
        pv = [M["parts"][i] for i in near if not np.isnan(M["parts"][i])]
        part = float(np.mean(pv)) if pv else None
    X = M["mean"] + c @ M["comps"]
    S = X.reshape(len(roots), P, 3)
    guides = []
    for r, s, cv in zip(roots, S, cover):
        if cv > 0.16: continue                                          # no hair grows here in this style
        base = smooth(s)
        s = base + (s - base) * waves                                   # waves / bends stronger or calmer
        s = arc_resize(s, length)
        # fuller or flatter: the lengths stand further off the head (outward from the cranium centre)
        s = s + (r / np.linalg.norm(r)) * (volume - 1) * 0.08 * np.linspace(0, 1, P)[:, None]
        guides.append({"n": 1, "p": np.round(r + s, 4).ravel().tolist()})
    res = {"name": name or (("blend of " + " + ".join(like)) if like else f"generated {random}"), "format": 1, "points": P,
           "units": "cranium (x-cx)/rx", "source_cranium": json.loads(str(M["cranium"])), "strands": 0,
           "median_length_m": float(np.median(M["lengths"])) * length, "landmarks": json.loads(str(M["landmarks"])) if "landmarks" in M.files else None, "part_x": None if part is None else round(float(part), 4),
           "generated": True, "guides": guides}
    json.dump(res, open(out, "w"), separators=(",", ":"))
    print(res["name"], "->", out, len(guides), "guides, part", res["part_x"])
    if strands: write_strands(res, strands)


def write_strands(res, path, per=14, seed=5):
    """Full strands for reference renders: each guide spread into a small lock (back in the source head's metres)."""
    cr = res["source_cranium"]; ctr, rad = np.array(cr["centre"]), np.array(cr["radii"])
    rng = np.random.default_rng(seed); P = res["points"]; out = []
    for g in res["guides"]:
        c = np.array(g["p"]).reshape(P, 3)
        for _ in range(per):
            j = rng.normal(0, 0.035, 3); spread = np.linspace(0.3, 1.0, P)[:, None]
            out.append(((c + j * spread) * rad + ctr).astype("<f4"))
    with open(path, "wb") as f:
        f.write(struct.pack("<i", len(out)))
        for s in out: f.write(struct.pack("<i", len(s))); f.write(s.tobytes())
    print("strands ->", path, len(out))


if __name__ == "__main__":
    ap = argparse.ArgumentParser(); sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fit"); f.add_argument("guides"); f.add_argument("model")
    g = sub.add_parser("generate"); g.add_argument("model"); g.add_argument("out")
    g.add_argument("--like", nargs="*"); g.add_argument("--weights", nargs="*", type=float); g.add_argument("--random", type=int)
    g.add_argument("--temperature", type=float, default=0.7); g.add_argument("--length", type=float, default=1.0)
    g.add_argument("--waves", type=float, default=1.0); g.add_argument("--volume", type=float, default=1.0)
    g.add_argument("--name"); g.add_argument("--strands")
    a = ap.parse_args()
    if a.cmd == "fit": fit(a.guides, a.model)
    else: generate(a.model, a.out, a.like, a.weights, a.random, a.temperature, a.length, a.waves, a.volume, a.name, a.strands)
