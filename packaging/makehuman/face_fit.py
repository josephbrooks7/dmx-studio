"""Fit a character's face to photos of a real person (DMX Studio featured artists, with their agreement).

usage: python3 face_fit.py --lib LIBRARY_DIR --photos PHOTO_DIR --model face_landmarker.task --blender BLENDER
                           --swift Sources/DMXStudio/MakeHumanCharacter.swift --out OUT_DIR
                           [--sex female] [--ancestry caucasian=0.85,asian=0.1,african=0.05] [--iterations 3]

How it works:
1. 468 face landmarks in every photo (MediaPipe Face Landmarker), each photo's set aligned to one frame
   (rotation, scale and position taken out), so only the shape of the face is compared.
2. Our head is rendered in Blender (face_fit_render.py) and the same landmarks are found on the render.
3. Each Character Studio face slider is nudged both ways and rendered again: how the landmarks move per slider.
4. The sliders that best match the photos' average face are solved for (least squares, within −1…1),
   and the whole thing is repeated from the new face a few times.
The forehead is left out (fringes and headpieces cover it in most photos).
Writes OUT_DIR/face-fit.json (slider values and the error per round) and OUT_DIR/compare.png.
"""
import argparse, json, re, subprocess, sys
from pathlib import Path
import numpy as np

ap = argparse.ArgumentParser()
ap.add_argument("--lib"); ap.add_argument("--photos"); ap.add_argument("--model"); ap.add_argument("--blender")
ap.add_argument("--swift"); ap.add_argument("--out")
ap.add_argument("--sex", default="female"); ap.add_argument("--ancestry", default="caucasian=1")
ap.add_argument("--iterations", type=int, default=3); ap.add_argument("--step", type=float, default=0.5)
args = ap.parse_args()
out = Path(args.out); out.mkdir(parents=True, exist_ok=True)
here = Path(__file__).parent

# ---- the face sliders, read from the app (same names and shape targets as Character Studio)
src = Path(args.swift).read_text()
lips = (["mouth/mouth-upperlip-volume-decr", "mouth/mouth-lowerlip-volume-decr"], ["mouth/mouth-upperlip-volume-incr", "mouth/mouth-lowerlip-volume-incr"])
sliders = []
for m in re.finditer(r's\("([^"]+)", "[^"]*", true, (one|lr)\(([^)]*)\)\)', src):
    key, kind, a = m.group(1), m.group(2), [x.strip().strip('"') for x in m.group(3).split(",")]
    if kind == "one":
        g, base = a[0], a[1]; lo, hi = (a[2], a[3]) if len(a) > 3 else ("decr", "incr")
        minus, plus = [f"{g}/{base}-{lo}"], [f"{g}/{base}-{hi}"]
    else:
        g, base, lo, hi = a
        minus, plus = [f"{g}/l-{base}-{lo}", f"{g}/r-{base}-{lo}"], [f"{g}/l-{base}-{hi}", f"{g}/r-{base}-{hi}"]
    sliders.append((key, minus, plus))
if re.search(r's\("lips", "[^"]*", true, lips\)', src):
    sliders.append(("lips", lips[0], lips[1]))
sys.path.insert(0, str(here))
import mhbody
lib = mhbody.Library(args.lib)
have = set()
for g in lib.catalog["targets"]:
    have.update(g.get("names", []))
sliders = [s for s in sliders if all(t in have for t in s[1] + s[2])] if have else sliders
keys = [s[0] for s in sliders]
print("FACEFIT sliders:", len(keys), keys)

anc = {k: float(v) for k, v in (p.split("=") for p in args.ancestry.split(","))}
tot = sum(anc.values()); anc = {k: v / tot for k, v in anc.items()}


def targets(s):
    t = mhbody.adult(args.sex)
    for race in ("african", "asian", "caucasian"):
        t[f"macrodetails/{race}-{args.sex}-young"] = anc.get(race, 0)
    for (key, minus, plus), v in zip(sliders, s):
        for name in (plus if v > 0 else minus):
            if abs(v) > 1e-4:
                t[name] = t.get(name, 0) + abs(float(v))
    return t


# ---- landmarks
import mediapipe as mp
from mediapipe.tasks import python as mpt
from mediapipe.tasks.python import vision
det = vision.FaceLandmarker.create_from_options(vision.FaceLandmarkerOptions(
    base_options=mpt.BaseOptions(model_asset_path=args.model), num_faces=1))


def landmarks(path):
    img = mp.Image.create_from_file(str(path))
    r = det.detect(img)
    if not r.face_landmarks:
        return None
    W, H = img.width, img.height
    return np.array([[p.x * W, p.y * H, p.z * W] for p in r.face_landmarks[0][:468]], float)


def normalise(P):
    P = P - P.mean(0)
    return P / np.sqrt((P ** 2).sum(1).mean())


def align(P, ref):
    """similarity Procrustes of P onto ref (both normalised): rotation taken out"""
    A, B = normalise(P), ref
    U, _, Vt = np.linalg.svd(A.T @ B)
    d = np.sign(np.linalg.det(U @ Vt))
    R = U @ np.diag([1, 1, d]) @ Vt
    return A @ R


# ---- the photos
photos = sorted([p for p in Path(args.photos).iterdir() if p.suffix.lower() in (".jpg", ".jpeg", ".png")])
found = [(p, landmarks(p)) for p in photos]
found = [(p, L) for p, L in found if L is not None]
print("FACEFIT photos with a face:", len(found), "of", len(photos))
if not found:
    print("FACEFIT no face found in the photos"); sys.exit(1)


def render(cfgs, tag):
    d = out / f"renders-{tag}"
    d.mkdir(exist_ok=True)
    cfg_file = out / f"configs-{tag}.json"
    json.dump(cfgs, open(cfg_file, "w"))
    r = subprocess.run([args.blender, "--background", "--factory-startup", "--python-exit-code", "1", "--python",
                    str(here / "face_fit_render.py"), "--", args.lib, str(cfg_file), str(d)],
                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if r.returncode != 0:
        print("FACEFIT blender failed:\n" + "\n".join(r.stdout.splitlines()[-30:])); sys.exit(1)
    return {c["name"]: landmarks(d / f"{c['name']}.png") for c in cfgs}


s = np.zeros(len(sliders))
history = []
ref = None
use = None
for it in range(args.iterations):
    cfgs = [{"name": "base", "targets": targets(s)}]
    h = args.step
    for k in range(len(s)):
        for sign in (1, -1):
            v = s.copy(); v[k] = np.clip(v[k] + sign * h, -1, 1)
            cfgs.append({"name": f"k{k}{'p' if sign > 0 else 'm'}", "targets": targets(v), "v": float(v[k])})
    L = render(cfgs, f"r{it}")
    if L["base"] is None:
        import shutil
        shutil.copy(out / f"renders-r{it}" / "base.png", out / "debug-base.png")
        print("FACEFIT no face found on our own render (saved as debug-base.png)")
        sys.exit(1)
    if ref is None:
        ref = normalise(L["base"])
        # the forehead is left out: everything above the brows (fringes, headpieces)
        brow_y = ref[[105, 334, 66, 296], 1].min()
        use = np.where(ref[:, 1] > brow_y - 0.02)[0]
        her = np.mean([align(Lp, ref) for _, Lp in found], 0)
    base = align(L["base"], ref)
    J = np.zeros((len(use) * 3, len(s)))
    for k in range(len(s)):
        lp, lm = L.get(f"k{k}p"), L.get(f"k{k}m")
        vp = next(c["v"] for c in cfgs if c["name"] == f"k{k}p"); vm = next(c["v"] for c in cfgs if c["name"] == f"k{k}m")
        if lp is None or lm is None or vp == vm:
            continue
        J[:, k] = ((align(lp, ref) - align(lm, ref))[use] / (vp - vm)).ravel()
    r = (her - base)[use].ravel()
    err = float(np.sqrt((r ** 2).mean()))
    history.append(err)
    print(f"FACEFIT round {it}: error {err:.5f}")
    # least squares with a little damping, kept inside the sliders' range
    from scipy.optimize import lsq_linear
    lam = 0.02 * np.linalg.norm(J) / max(1, np.sqrt(len(s)))
    A = np.vstack([J, lam * np.eye(len(s))]); b = np.concatenate([r, np.zeros(len(s))])
    sol = lsq_linear(A, b, bounds=(-1 - s, 1 - s))
    s = np.clip(s + 0.85 * sol.x, -1, 1)

# final render, front and three-quarter, for the comparison sheet
final = render([{"name": "front", "targets": targets(s)}, {"name": "left", "targets": targets(s), "yaw": 30},
                {"name": "right", "targets": targets(s), "yaw": -30}], "final")
fb = final.get("front")
if fb is not None:
    r = (her - align(fb, ref))[use].ravel(); history.append(float(np.sqrt((r ** 2).mean())))
result = {"sliders": {k: round(float(v), 3) for k, v in zip(keys, s)}, "error": history, "photos": len(found),
          "sex": args.sex, "ancestry": anc}
json.dump(result, open(out / "face-fit.json", "w"), indent=2)
print("FACEFIT result", json.dumps(result))

# comparison sheet: her photos (face crops) over our renders
from PIL import Image
tiles = []
for p, Lp in found[:4]:
    im = Image.open(p).convert("RGB")
    x0, y0 = Lp[:, 0].min(), Lp[:, 1].min(); x1, y1 = Lp[:, 0].max(), Lp[:, 1].max()
    m = 0.25 * max(x1 - x0, y1 - y0)
    tiles.append(im.crop((int(x0 - m), int(y0 - m), int(x1 + m), int(y1 + m))).resize((320, 320)))
for n in ("left", "front", "right"):
    f = out / "renders-final" / f"{n}.png"
    if f.exists():
        tiles.append(Image.open(f).convert("RGB").resize((320, 320)))
sheet = Image.new("RGB", (320 * max(4, len(tiles) - 3), 640), (30, 30, 30))
for i, t in enumerate(tiles[:-3] if len(tiles) > 3 else tiles):
    sheet.paste(t, (320 * i, 0))
for i, t in enumerate(tiles[-3:]):
    sheet.paste(t, (320 * i, 320))
sheet.save(out / "compare.png")
