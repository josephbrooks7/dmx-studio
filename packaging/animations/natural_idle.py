#!/usr/bin/env python3
"""Natural standing idle for the MakeHuman rig: an authored relaxed pose + subtle motion taken from a CC0 clip.

  python3 natural_idle.py --pack <app pack> --mannequin KinemIQ_Mannequin.glb --clip Idle_relaxed.glb \
      --out idle-natural.json [--preview out.png]

Pose (authored, body-independent rules on the rig's own joint positions):
  legs under the hips, knees soft; upper arms hang with a little space from the thighs, elbows bent ~12 degrees;
  forearm turned so the palm faces the thigh, slightly back; wrist relaxed; fingers loosely together with more curl
  toward the tips (index least, little finger most); thumb resting beside the index finger.
Motion (from the clip, upper body only): each frame's local rotation relative to the clip's average, for the spine,
neck, head and shoulders (breathing, weight shift, head drift), plus a damped hip sway. The clip's own stance,
arms and fists are not used (KinemIQ idles are game "ready" stances).

Output: same format as retarget_clip.py (local quaternions x,y,z,w per bone and frame; root offset in meters).
"""
import argparse, json, math
from pathlib import Path
import numpy as np
import retarget_clip as R

UPPER = ["spine03", "spine02", "spine01", "neck01", "neck02", "neck03", "head",
         "clavicle.L", "clavicle.R", "shoulder01.L", "shoulder01.R"]


def fk(mh, L):
    n = len(mh["names"]); W = [None] * n
    for b in range(n):
        p = mh["parent"][b]
        W[b] = L[b] if p < 0 else R.qmul(W[p], L[b])
    return W


def qaxis(axis, deg):
    axis = np.asarray(axis, float); axis = axis / np.linalg.norm(axis); h = math.radians(deg) / 2
    return np.array([*(axis * math.sin(h)), math.cos(h)])


class Poser:
    """Sets bones in world terms on top of identity rest (DMX Studio's bone convention)."""
    def __init__(self, mh):
        self.mh = mh; n = len(mh["names"])
        self.L = [np.array([0, 0, 0, 1.0]) for _ in range(n)]

    def i(self, name): return self.mh["idx"][name]
    def W(self): return fk(self.mh, self.L)

    def rest_dir(self, b, end=None):
        h = self.mh["heads"]
        return (h[self.i(end)] if end else self.mh["tails"][b]) - h[b]

    def world_rotate(self, name, q):
        """Pre-multiply the bone's world rotation by q (children follow)."""
        b = self.i(name); W = self.W(); p = self.mh["parent"][b]
        Wb = R.qmul(q, W[b])
        self.L[b] = Wb if p < 0 else R.qmul(R.qinv(W[p]), Wb)

    def cur_dir(self, name, end=None):
        b = self.i(name); return R.qrot(self.W()[b], self.rest_dir(b, end))

    def aim(self, name, direction, end=None):
        self.world_rotate(name, R.qarc(self.cur_dir(name, end), np.asarray(direction, float)))

    def twist_to(self, name, axis_end, normal_now, want):
        """Turn about the bone's own axis so `normal_now` (world) lines up with `want` projected off the axis."""
        ax = self.cur_dir(name, axis_end); ax = ax / np.linalg.norm(ax)
        a = normal_now - ax * np.dot(normal_now, ax); b = want - ax * np.dot(want, ax)
        a /= np.linalg.norm(a); b /= np.linalg.norm(b)
        ang = math.degrees(math.atan2(np.dot(np.cross(a, b), ax), np.dot(a, b)))
        self.world_rotate(name, qaxis(ax, ang))
        return ang


def palm_frame(P, side):
    """World palm normal (points out of the palm), finger direction and knuckle line for a hand."""
    h = P.mh["heads"]; W = P.W()
    def pos(name):  # posed head position
        out = h[P.i(name)].copy(); b = P.i(name); chain = []
        while b >= 0: chain.append(b); b = P.mh["parent"][b]
        chain = chain[::-1]; x = h[chain[0]].copy()
        for k in range(1, len(chain)):
            x = x + R.qrot(W[chain[k - 1]], h[chain[k]] - h[chain[k - 1]])
        return x
    wrist = pos(f"wrist.{side}"); idx = pos(f"finger2-1.{side}"); pinky = pos(f"finger5-1.{side}"); mid = pos(f"finger3-1.{side}")
    fingers = mid - wrist; across = idx - pinky
    normal = np.cross(fingers, across) if side == "L" else np.cross(across, fingers)
    return normal / np.linalg.norm(normal), fingers / np.linalg.norm(fingers), across / np.linalg.norm(across), pos


def author_pose(mh, curl=0.8):
    P = Poser(mh)
    for side, sx in (("L", 1.0), ("R", -1.0)):
        # Legs: straight down under the hip joint, knee a touch soft (thigh slightly forward, shin slightly back).
        P.aim(f"upperleg01.{side}", [0.035 * sx, -1, 0.025], end=f"lowerleg01.{side}")
        P.aim(f"lowerleg01.{side}", [0.015 * sx, -1, -0.03], end=f"foot.{side}")
        # Arms: hang with a hand's width from the thigh, elbow softly bent, forearm a little forward.
        P.aim(f"upperarm01.{side}", [0.17 * sx, -1, -0.04], end=f"lowerarm01.{side}")
        P.aim(f"lowerarm01.{side}", [0.07 * sx, -1, 0.20], end=f"wrist.{side}")
        P.aim(f"wrist.{side}", P.cur_dir(f"lowerarm01.{side}", f"wrist.{side}"), end=f"finger3-1.{side}")
        # Palm toward the thigh and a little back: split the turn over the two forearm bones.
        n, _, _, _ = palm_frame(P, side)
        want = np.array([-1.0 * sx, 0, -0.35])
        ang = P.twist_to(f"lowerarm01.{side}", f"wrist.{side}", n, want)
        # (twist_to applied the whole turn to lowerarm01; move 60 % of it to lowerarm02 to avoid a pinch)
        ax = P.cur_dir(f"lowerarm01.{side}", f"wrist.{side}")
        P.world_rotate(f"lowerarm01.{side}", qaxis(ax, -ang * 0.6))
        P.world_rotate(f"lowerarm02.{side}", qaxis(ax, ang * 0.6))
        # Wrist: relaxed, a few degrees toward the palm.
        n, f, across, _ = palm_frame(P, side)
        P.world_rotate(f"wrist.{side}", qaxis(np.cross(f, n), 8))
        # Fingers: loosely together (toward the middle finger), curl increasing to the tips.
        n, f, across, pos = palm_frame(P, side)
        mid_dir = pos(f"finger3-2.{side}") - pos(f"finger3-1.{side}")
        for k, close in ((2, 0.6), (4, 0.6), (5, 0.75)):
            fd = pos(f"finger{k}-2.{side}") - pos(f"finger{k}-1.{side}")
            a = fd - n * np.dot(fd, n); b = mid_dir - n * np.dot(mid_dir, n)
            ang = math.degrees(math.atan2(np.dot(np.cross(a, b), n), np.dot(a, b)))
            P.world_rotate(f"finger{k}-1.{side}", qaxis(n, ang * close))
        bend = {2: (14, 24, 16), 3: (18, 30, 20), 4: (22, 34, 22), 5: (26, 38, 24)}
        for k, degs in bend.items():
            for j, d in enumerate(degs, start=1):
                n, f, across, _ = palm_frame(P, side)
                axis = np.cross(P.cur_dir(f"finger{k}-{j}.{side}"), n)     # rotating about d x n bends d toward the palm
                P.world_rotate(f"finger{k}-{j}.{side}", qaxis(axis, d * curl))
        # Thumb: toward the index finger and slightly into the palm, gently bent.
        n, f, across, pos = palm_frame(P, side)
        t = pos(f"finger1-2.{side}") - pos(f"finger1-1.{side}")
        ix = pos(f"finger2-2.{side}") - pos(f"finger2-1.{side}")
        axis = np.cross(t, ix)
        if np.linalg.norm(axis) > 1e-6:
            ang = math.degrees(math.acos(np.clip(np.dot(t, ix) / np.linalg.norm(t) / np.linalg.norm(ix), -1, 1)))
            P.world_rotate(f"finger1-1.{side}", qaxis(axis, ang * 0.5))
        for j, d in ((2, 12), (3, 16)):
            n, f, across, _ = palm_frame(P, side)
            axis = np.cross(P.cur_dir(f"finger1-{j}.{side}"), n)
            P.world_rotate(f"finger1-{j}.{side}", qaxis(axis, d * curl))
    return P.L


def foot_drift(mh, frames, root):
    """Acceptance check: planted feet move less than 1 cm over the loop."""
    worst = 0.0
    for sd in "LR":
        pts = []
        for L, off in zip(frames, root):
            P = Poser(mh); P.L = L; _, _, _, pos = palm_frame(P, "L")
            pts.append(pos(f"foot.{sd}") + np.array(off))
        pts = np.array(pts); worst = max(worst, float(np.linalg.norm(pts - pts[0], axis=1).max()))
    print(f"  feet drift max {worst * 1000:.1f} mm", "OK" if worst < 0.01 else "CHECK")
    return worst


def posture_report(mh, L):
    """Standing-posture check (HSS posture guidance): feet about hip-width, knees over the ankles but not locked,
    neutral pelvis, head back over the shoulders, shoulders not rounded forward. Side view is z (+ = front)."""
    P = Poser(mh); P.L = L
    _, _, _, pos = palm_frame(P, "L")
    head, sh, hip, knee, ank = (pos(n) for n in ("head", "upperarm01.L", "upperleg01.L", "lowerleg01.L", "foot.L"))
    checks = {
        "head over shoulder (cm)": (head[2] - sh[2]) * 100, "shoulder over hip (cm)": (sh[2] - hip[2]) * 100,
        "hip over ankle (cm)": (hip[2] - ank[2]) * 100, "knee ahead of ankle (cm)": (knee[2] - ank[2]) * 100,
        "ankle width vs hip joints": ank[0] / hip[0],
    }
    ok = (abs(checks["head over shoulder (cm)"]) < 3 and abs(checks["shoulder over hip (cm)"]) < 3 and
          abs(checks["hip over ankle (cm)"]) < 3 and 0.2 < checks["knee ahead of ankle (cm)"] < 3 and
          0.9 < checks["ankle width vs hip joints"] < 1.4)
    for k, v in checks.items(): print(f"  posture {k}: {v:.2f}")
    print("  posture", "OK" if ok else "CHECK")
    return ok


def motion_layer(pack, mannequin, clip):
    """Upper-body local rotations per frame relative to the clip average, and hip sway."""
    out, mh, W_all = R.retarget(pack, mannequin, clip)
    n = len(mh["names"]); F = len(W_all)
    L_all = []
    for W in W_all:
        L_all.append([W[b] if mh["parent"][b] < 0 else R.qmul(R.qinv(W[mh["parent"][b]]), W[b]) for b in range(n)])
    deltas = {}
    for name in UPPER:
        b = mh["idx"][name]
        qs = np.array([L_all[f][b] * (1 if np.dot(L_all[f][b], L_all[0][b]) >= 0 else -1) for f in range(F)])
        mean = qs.mean(0); mean /= np.linalg.norm(mean)
        deltas[b] = [R.qmul(R.qinv(mean), q) for q in qs]
    root = np.array(out["root"]); root = root - root.mean(0)
    return mh, deltas, root, out["fps"], F


def leg_ik(P, side, hip_offset, ankle_target, foot_world):
    """Two-bone leg IK: hip (moved by the pelvis) to a planted ankle, knee bending forward; foot keeps its world
    orientation so the sole stays flat."""
    mh = P.mh; h = mh["heads"]
    _, _, _, pos = palm_frame(P, "L")
    hip = pos(f"upperleg01.{side}") + hip_offset
    a = np.linalg.norm(h[P.i(f"lowerleg01.{side}")] - h[P.i(f"upperleg01.{side}")])
    b = np.linalg.norm(h[P.i(f"foot.{side}")] - h[P.i(f"lowerleg01.{side}")])
    d_vec = ankle_target - hip; d = min(np.linalg.norm(d_vec), a + b - 1e-4)
    u = d_vec / np.linalg.norm(d_vec)
    alpha = math.acos(np.clip((a * a + d * d - b * b) / (2 * a * d), -1, 1))
    fwd = np.array([0, 0, 1.0]); v = fwd - u * np.dot(fwd, u); v /= np.linalg.norm(v)
    knee = hip + a * (u * math.cos(alpha) + v * math.sin(alpha))
    P.aim(f"upperleg01.{side}", knee - hip, end=f"lowerleg01.{side}")
    P.aim(f"lowerleg01.{side}", ankle_target - knee, end=f"foot.{side}")
    fb = P.i(f"foot.{side}"); W = P.W(); par = mh["parent"][fb]
    P.L[fb] = R.qmul(R.qinv(W[par]), foot_world)


def compose(pack, mannequin, clip, motion=1.0, sway=0.35, support="R", load_shift=0.012, pelvis_roll=3.0, slow=1.5):
    """support: weight-bearing leg ("R" or "L"). Relaxed asymmetric stance (posture reference: 65:35-85:15 load,
    pelvis lateral 0.005-0.025 H, pelvic obliquity / shoulder tilt 1-6 deg, soft free knee), feet planted by IK."""
    mh, deltas, root, fps, F = motion_layer(pack, mannequin, clip)
    breaths, stride = 4, 2                      # 4 breaths (~3.8 s each) per loop, sampled at 10 fps
    src_F = F
    base = author_pose(mh)
    n = len(mh["names"]); frames = []
    Pb = Poser(mh); Pb.L = [q.copy() for q in base]
    _, _, _, posb = palm_frame(Pb, "L"); Wb = Pb.W()
    planted = {s: posb(f"foot.{s}") for s in "LR"}
    foot_world = {s: Wb[Pb.i(f"foot.{s}")] for s in "LR"}
    H = mh["heads"][:, 1].max() - mh["heads"][:, 1].min() + 0.12      # joint span plus head top / sole
    sx = -1.0 if support == "R" else 1.0                               # +x is the character's left
    shift = np.array([sx * load_shift * H, -0.004, 0.0])               # pelvis over the support leg, a touch lower
    roll = qaxis([0, 0, 1], sx * pelvis_roll)                          # free-leg hip drops (pelvic obliquity)
    counter = qaxis([0, 0, 1], -sx * pelvis_roll * 1.5)                # shoulders tilt the other way (contrapposto)
    level = qaxis([0, 0, 1], sx * pelvis_roll * 0.5)                   # head back near level
    root_out = []
    out_frames = list(range(0, src_F * breaths, stride))
    for f_out in out_frames:
        f = f_out % src_F
        # Weight shift: one slow cycle per loop, holding at each side (smoothstep in, hold, out, hold).
        phase = f_out / (src_F * breaths)
        def hold(x):
            x = (x % 1.0) * 4
            seg = int(x); u = x - seg; e = u * u * (3 - 2 * u)
            return [e, 1.0, 1.0 - e, 0.0][seg]
        w = hold(phase) * 2 - 1                  # -1 .. 1
        L = [q.copy() for q in base]
        for b, ds in deltas.items():
            d = ds[f]
            if motion != 1.0:  # scale the rotation angle
                ang = 2 * math.acos(np.clip(d[3], -1, 1)); ax = d[:3] / max(np.linalg.norm(d[:3]), 1e-9)
                d = qaxis(ax, math.degrees(ang) * motion) if ang > 1e-6 else d
            L[b] = R.qmul(L[b], d)
        # Asymmetric stance on top of the motion, then re-plant both feet.
        ri = mh["idx"]["root"]
        L[ri] = R.qmul(roll, L[ri])
        L[mh["idx"]["spine03"]] = R.qmul(L[mh["idx"]["spine03"]], counter)
        L[mh["idx"]["neck01"]] = R.qmul(L[mh["idx"]["neck01"]], level)
        off = shift + np.array([sx * 0.004 * H * w, -0.0015 * (1 - abs(w)), 0.0])   # gentle, slow; no breathing bob
        P = Poser(mh); P.L = L
        for sd in "LR": leg_ik(P, sd, off, planted[sd], foot_world[sd])
        frames.append(P.L); root_out.append(off)
    out = {"name": f"Idle natural ({'right' if support == 'R' else 'left'} leg)", "fps": fps / slow / stride, "frames": len(frames), "loop": True,
           "source": f"Pose authored for DMX Studio; upper-body motion from {Path(clip).name} (KinemIQ / Quaternius, CC0)",
           "bones": {}, "root": [[round(float(x), 5) for x in r] for r in root_out]}
    for b, name in enumerate(mh["names"]):
        seq = []
        for L in frames:
            q = L[b] / np.linalg.norm(L[b]); q = -q if q[3] < 0 else q
            seq.append([round(float(x), 5) for x in q])
        if any(abs(q[3] - 1) > 1e-4 for q in seq): out["bones"][name] = seq
    return out, mh, frames


def preview(mh, frames, root, path):
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "makehuman"))
    from build_caps import raster, rotate_y
    from PIL import Image
    faces = mh["unweld"][mh["tris"].reshape(-1)].reshape(-1, 3)
    rows = []
    for f in (0, len(frames) // 2):
        W = fk(mh, frames[f]); V = R.skin_pose(mh, W, np.array(root[f])); about = V.mean(0)
        rows.append(np.hstack([raster([(rotate_y(V, d, about), faces, (0.82, 0.66, 0.56))], 420) for d in (0, 90, 35)]))
    # Hands close-up (front and side), first frame.
    W = fk(mh, frames[0]); V = R.skin_pose(mh, W, np.array(root[0]))
    sel = V[:, 1] < (V[:, 1].min() + (V[:, 1].max() - V[:, 1].min()) * 0.62)
    sel &= V[:, 1] > (V[:, 1].min() + (V[:, 1].max() - V[:, 1].min()) * 0.30)
    keep = sel[faces].all(1); about = V.mean(0)
    rows.append(np.hstack([raster([(rotate_y(V, d, about), faces[keep], (0.82, 0.66, 0.56))], 420) for d in (0, 90, 25)]))
    Image.fromarray((np.vstack(rows) * 255).clip(0, 255).astype(np.uint8)).save(path)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--pack", required=True); ap.add_argument("--mannequin", required=True); ap.add_argument("--clip", required=True)
    ap.add_argument("--out", required=True); ap.add_argument("--preview")
    a = ap.parse_args()
    for support in ("R", "L"):
        out, mh, frames = compose(a.pack, a.mannequin, a.clip, support=support)
        path = a.out.replace(".json", "-right.json" if support == "R" else "-left.json")
        json.dump(out, open(path, "w"), separators=(",", ":"))
        print(out["name"], out["frames"], "frames at", round(out["fps"], 1), "fps,", len(out["bones"]), "bones ->", path)
        foot_drift(mh, frames, out["root"])
        if a.preview: preview(mh, frames, out["root"], a.preview.replace(".png", f"-{support}.png"))
