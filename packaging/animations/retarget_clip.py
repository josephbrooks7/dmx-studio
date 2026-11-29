#!/usr/bin/env python3
"""Retarget a KinemIQ/Quaternius CC0 GLB clip onto the MakeHuman 163-bone rig used by DMX Studio.

  python3 retarget_clip.py --pack <character app pack dir> --mannequin KinemIQ_Mannequin.glb \
      --clip Idle_relaxed.glb --out idle-relaxed.json [--preview out.png]

How: for every frame the source bone's world rotation relative to its bind pose (R_delta) is applied to the
matching MakeHuman bone after aligning rest directions (shortest arc from MakeHuman rest to source rest):
  W_mh = R_delta * R_align,  so the MakeHuman bone points exactly where the source bone points.
MakeHuman bones without a source partner follow their parent (identity local rotation). In DMX Studio every
bone node starts with identity orientation (bone frame = world frame before posing), so the clip stores, per
bone and frame, the local quaternion  L = W_parent^-1 * W  (x, y, z, w), plus a root offset in meters.
"""
import argparse, json, math, struct
from pathlib import Path
import numpy as np
import pygltflib

# Source (KinemIQ, glTF) -> MakeHuman bones. Several MakeHuman bones may share one source bone.
MAP = {
    "pelvis": ["root", "spine05", "pelvis.L", "pelvis.R"],
    "spine_01": ["spine04", "spine03"],
    "spine_02": ["spine02"],
    "spine_03": ["spine01"],
    "neck_01": ["neck01", "neck02", "neck03"],
    "Head": ["head"],
}
for s, m in (("l", "L"), ("r", "R")):
    MAP.update({
        f"clavicle_{s}": [f"clavicle.{m}", f"shoulder01.{m}"],
        f"upperarm_{s}": [f"upperarm01.{m}", f"upperarm02.{m}"],
        f"lowerarm_{s}": [f"lowerarm01.{m}", f"lowerarm02.{m}"],
        f"hand_{s}": [f"wrist.{m}"] + [f"metacarpal{k}.{m}" for k in range(1, 5)],
        f"thigh_{s}": [f"upperleg01.{m}", f"upperleg02.{m}"],
        f"calf_{s}": [f"lowerleg01.{m}", f"lowerleg02.{m}"],
        f"foot_{s}": [f"foot.{m}"],
    })
    for src, f in (("thumb", 1), ("index", 2), ("middle", 3), ("ring", 4), ("pinky", 5)):
        for j in (1, 2, 3):
            MAP[f"{src}_0{j}_{s}"] = [f"finger{f}-{j}.{m}"]
# Direction used to align rests: source bone head -> this child's head.
CHILD = {"pelvis": "spine_01", "spine_01": "spine_02", "spine_02": "spine_03", "spine_03": "neck_01",
         "neck_01": "Head", "Head": "head_leaf"}
for s in ("l", "r"):
    CHILD.update({f"clavicle_{s}": f"upperarm_{s}", f"upperarm_{s}": f"lowerarm_{s}", f"lowerarm_{s}": f"hand_{s}",
                  f"hand_{s}": f"middle_01_{s}", f"thigh_{s}": f"calf_{s}", f"calf_{s}": f"foot_{s}", f"foot_{s}": f"ball_{s}"})
    for src in ("thumb", "index", "middle", "ring", "pinky"):
        CHILD[f"{src}_01_{s}"] = f"{src}_02_{s}"; CHILD[f"{src}_02_{s}"] = f"{src}_03_{s}"; CHILD[f"{src}_03_{s}"] = f"{src}_04_leaf_{s}"


# ---- quaternion helpers (x, y, z, w) ----
def qmul(a, b):
    ax, ay, az, aw = a; bx, by, bz, bw = b
    return np.array([aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
                     aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz])

def qinv(q): return np.array([-q[0], -q[1], -q[2], q[3]]) / np.dot(q, q)

def qrot(q, v):
    p = np.array([v[0], v[1], v[2], 0.0])
    return qmul(qmul(q, p), qinv(q))[:3]

def qarc(a, b):
    a = a / np.linalg.norm(a); b = b / np.linalg.norm(b)
    d = float(np.dot(a, b))
    if d < -0.999999:
        axis = np.cross(a, [1, 0, 0])
        if np.linalg.norm(axis) < 1e-6: axis = np.cross(a, [0, 1, 0])
        axis /= np.linalg.norm(axis); return np.array([*axis, 0.0])
    c = np.cross(a, b); q = np.array([c[0], c[1], c[2], 1 + d]); return q / np.linalg.norm(q)

def mat_to_q(m):
    m = m[:3, :3]; m = m / np.linalg.norm(m, axis=0)
    t = np.trace(m)
    if t > 0:
        s = math.sqrt(t + 1) * 2; return np.array([(m[2, 1] - m[1, 2]) / s, (m[0, 2] - m[2, 0]) / s, (m[1, 0] - m[0, 1]) / s, s / 4])
    i = int(np.argmax(np.diag(m)))
    if i == 0:
        s = math.sqrt(1 + m[0, 0] - m[1, 1] - m[2, 2]) * 2
        return np.array([s / 4, (m[0, 1] + m[1, 0]) / s, (m[0, 2] + m[2, 0]) / s, (m[2, 1] - m[1, 2]) / s])
    if i == 1:
        s = math.sqrt(1 + m[1, 1] - m[0, 0] - m[2, 2]) * 2
        return np.array([(m[0, 1] + m[1, 0]) / s, s / 4, (m[1, 2] + m[2, 1]) / s, (m[0, 2] - m[2, 0]) / s])
    s = math.sqrt(1 + m[2, 2] - m[0, 0] - m[1, 1]) * 2
    return np.array([(m[0, 2] + m[2, 0]) / s, (m[1, 2] + m[2, 1]) / s, s / 4, (m[1, 0] - m[0, 1]) / s])

def trs(t, q, s=(1, 1, 1)):
    x, y, z, w = q
    r = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                  [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                  [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
    m = np.eye(4); m[:3, :3] = r * np.array(s); m[:3, 3] = t; return m


# ---- glTF ----
def accessor(g, idx):
    a = g.accessors[idx]; bv = g.bufferViews[a.bufferView]
    data = g.binary_blob()
    n = {"SCALAR": 1, "VEC3": 3, "VEC4": 4, "MAT4": 16}[a.type]
    dt = {5126: np.float32, 5123: np.uint16, 5125: np.uint32, 5121: np.uint8}[a.componentType]
    start = (bv.byteOffset or 0) + (a.byteOffset or 0)
    return np.frombuffer(data, dtype=dt, count=a.count * n, offset=start).reshape(a.count, n)

def node_tables(g):
    parent = {}
    for i, n in enumerate(g.nodes):
        for c in n.children or []: parent[c] = i
    return parent

def world_mats(g, parent, local):
    W = {}
    def get(i):
        if i in W: return W[i]
        m = local[i] if i not in parent else get(parent[i]) @ local[i]
        W[i] = m; return m
    for i in range(len(g.nodes)): get(i)
    return W

def rest_locals(g):
    out = {}
    for i, n in enumerate(g.nodes):
        if n.matrix: out[i] = np.array(n.matrix).reshape(4, 4).T
        else: out[i] = trs(n.translation or [0, 0, 0], n.rotation or [0, 0, 0, 1], n.scale or [1, 1, 1])
    return out


def sample_clip(g):
    """Per node local matrices for every frame (30 fps, linear / slerp)."""
    anim = g.animations[0]
    tracks = {}
    tmax = 0.0
    for ch in anim.channels:
        s = anim.samplers[ch.sampler]
        t = accessor(g, s.input)[:, 0]; v = accessor(g, s.output)
        tracks.setdefault(ch.target.node, {})[ch.target.path] = (t, v); tmax = max(tmax, float(t[-1]))
    fps = 30
    frames = max(2, int(round(tmax * fps)) + 1)
    rest = rest_locals(g)
    out = []
    for f in range(frames):
        time = f / fps
        loc = dict(rest)
        for node, paths in tracks.items():
            n = g.nodes[node]
            T = np.array(n.translation or [0, 0, 0], float); R = np.array(n.rotation or [0, 0, 0, 1], float)
            for path, (t, v) in paths.items():
                k = int(np.searchsorted(t, time) - 1); k = min(max(k, 0), len(t) - 1); k2 = min(k + 1, len(t) - 1)
                u = 0.0 if k2 == k else (time - t[k]) / (t[k2] - t[k]); u = min(max(u, 0), 1)
                a, b = v[k].astype(float), v[k2].astype(float)
                if path == "rotation":
                    if np.dot(a, b) < 0: b = -b
                    R = (a * (1 - u) + b * u); R /= np.linalg.norm(R)
                elif path == "translation":
                    T = a * (1 - u) + b * u
            loc[node] = trs(T, R, n.scale or [1, 1, 1])
        out.append(loc)
    return out, fps


# ---- MakeHuman pack ----
def mhbin(path):
    d = open(path, "rb").read()
    n = struct.unpack("<I", d[:4])[0]
    h = json.loads(d[4:4 + n]); base = 4 + n
    def arr(name, dt):
        a = h["arrays"][name]; return np.frombuffer(d, dtype=dt, count=a["count"], offset=base + a["offset"])
    return h, arr

def load_mh(pack):
    _, base = mhbin(Path(pack) / "base.bin")
    pos = base("allPositions", np.float32).reshape(-1, 3).astype(float) / 10.0     # decimeters -> meters
    tris = base("triangles", np.uint32).reshape(-1, 3); unweld = base("baseIndex", np.uint32)
    _, w = mhbin(Path(pack) / "weights.bin")
    bi = w("boneIndex", np.uint32).reshape(-1, 4); bw = w("boneWeight", np.float32).reshape(-1, 4)
    rig = json.load(open(Path(pack) / "rig.json"))
    joint = lambda name: pos[np.array(rig["joints"][name])].mean(0)
    bones = rig["bones"]; names = [b["name"] for b in bones]
    idx = {n: i for i, n in enumerate(names)}
    parent = [idx[b["parent"]] if b["parent"] else -1 for b in bones]
    heads = np.array([joint(b["head"]) for b in bones]); tails = np.array([joint(b["tail"]) for b in bones])
    return dict(pos=pos, tris=tris, unweld=unweld, bi=bi, bw=bw, names=names, idx=idx, parent=parent, heads=heads, tails=tails)


def retarget(pack, mannequin, clip):
    mh = load_mh(pack)
    gm = pygltflib.GLTF2().load(mannequin)
    # Source bind pose: world matrices of the joints from the skin's inverse bind matrices.
    skin = gm.skins[0]
    ibm = accessor(gm, skin.inverseBindMatrices).reshape(-1, 4, 4).transpose(0, 2, 1)
    bind = {gm.nodes[j].name: np.linalg.inv(ibm[k]) for k, j in enumerate(skin.joints)}
    gc = pygltflib.GLTF2().load(clip)
    parent = node_tables(gc)
    frames, fps = sample_clip(gc)
    cname = {i: n.name for i, n in enumerate(gc.nodes)}
    # Pose world matrices per frame, re-based so the clip's armature root sits where the bind pose expects.
    # (The clip's top node may carry a scale/axis change: express everything relative to the clip's rest.)
    rest_w = world_mats(gc, parent, rest_locals(gc))
    by_name = {v: k for k, v in cname.items()}
    root_fix = {}
    for name, B in bind.items():
        i = by_name.get(name)
        if i is not None: root_fix[name] = B @ np.linalg.inv(rest_w[i])   # maps clip rest world -> bind world
    fix = root_fix["pelvis"]
    src_dir = {}
    for s, c in CHILD.items():
        if s in bind and c in bind:
            src_dir[s] = bind[c][:3, 3] - bind[s][:3, 3]
    mh_dir = mh["tails"] - mh["heads"]
    # Facing: both rigs y-up; check forward via the feet (toe minus heel) to catch a 180 degree turn.
    fwd_src = bind["ball_l"][:3, 3] - bind["foot_l"][:3, 3]
    toe = mh["heads"][mh["idx"]["toe1-1.L"]] - mh["heads"][mh["idx"]["foot.L"]]
    yaw = qarc(np.array([fwd_src[0], 0, fwd_src[2]]), np.array([toe[0], 0, toe[2]]))  # source frame -> MakeHuman frame
    n = len(mh["names"])
    out = {"name": Path(clip).stem, "fps": fps, "frames": len(frames), "bones": {}, "root": []}
    W_all = []
    leg_src = abs(bind["pelvis"][1, 3] - bind["foot_l"][1, 3])
    leg_mh = abs(mh["heads"][mh["idx"]["root"]][1] - mh["heads"][mh["idx"]["foot.L"]][1])
    pelvis_rest = None
    for f, loc in enumerate(frames):
        W = world_mats(gc, parent, loc)
        Wmh = [None] * n
        for s, targets in MAP.items():
            i = by_name.get(s)
            if i is None or s not in bind or s not in src_dir: continue
            pose = fix @ W[i]
            Rd = qmul(mat_to_q(pose), qinv(mat_to_q(bind[s])))
            Rd = qmul(qmul(yaw, Rd), qinv(yaw))                                  # into MakeHuman's facing
            sdir = qrot(yaw, src_dir[s])
            for t in targets:
                ti = mh["idx"].get(t)
                if ti is None: continue
                align = qarc(mh_dir[ti], sdir)
                Wmh[ti] = qmul(Rd, align)
        for b in range(n):                       # unmapped bones follow their parent
            if Wmh[b] is None: Wmh[b] = Wmh[mh["parent"][b]] if mh["parent"][b] >= 0 else np.array([0, 0, 0, 1.0])
        W_all.append(Wmh)
        pel = (fix @ W[by_name["pelvis"]])[:3, 3]
        if pelvis_rest is None: pelvis_rest = bind["pelvis"][:3, 3]
        off = qrot(yaw, pel - pelvis_rest) * (leg_mh / leg_src)
        out["root"].append([round(float(x), 5) for x in off])
    for b, name in enumerate(mh["names"]):
        p = mh["parent"][b]
        seq = []
        for Wmh in W_all:
            L = Wmh[b] if p < 0 else qmul(qinv(Wmh[p]), Wmh[b])
            L = L / np.linalg.norm(L)
            if L[3] < 0: L = -L
            seq.append([round(float(x), 5) for x in L])
        if any(abs(q[3] - 1) > 1e-4 for q in seq):
            out["bones"][name] = seq
    return out, mh, W_all


def skin_pose(mh, Wmh, root_off):
    heads = mh["heads"]; n = len(heads); posed = np.zeros_like(heads)
    for b in range(n):
        p = mh["parent"][b]
        posed[b] = heads[b] if p < 0 else posed[p] + qrot(Wmh[p], heads[b] - heads[p])
    posed += root_off
    v = mh["pos"]; out = np.zeros_like(v)
    R = np.array([trs([0, 0, 0], q)[:3, :3] for q in Wmh])
    for k in range(4):
        b = mh["bi"][:, k]; w = mh["bw"][:, k][:, None]
        local = v - heads[b]
        out += w * (np.einsum("nij,nj->ni", R[b], local) + posed[b])
    return out


def preview(mh, W_all, out_json, path, frames=(0, None)):
    import sys
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "makehuman"))
    from build_caps import raster, rotate_y
    from PIL import Image
    F = len(W_all); picks = [0, F // 2]
    tris = mh["tris"]; unweld = mh["unweld"]
    faces = unweld[tris.reshape(-1)].reshape(-1, 3) if unweld.max() < len(mh["pos"]) else tris
    rows = []
    for f in picks:
        V = skin_pose(mh, W_all[f], np.array(out_json["root"][f]))
        about = V.mean(0)
        tiles = [raster([(rotate_y(V, d, about), faces, (0.82, 0.66, 0.56))], 420) for d in (0, 90, 35)]
        rows.append(np.hstack(tiles))
    Image.fromarray((np.vstack(rows) * 255).clip(0, 255).astype(np.uint8)).save(path)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--pack", required=True); ap.add_argument("--mannequin", required=True)
    ap.add_argument("--clip", required=True); ap.add_argument("--out", required=True); ap.add_argument("--preview")
    a = ap.parse_args()
    clip, mh, W_all = retarget(a.pack, a.mannequin, a.clip)
    json.dump(clip, open(a.out, "w"), separators=(",", ":"))
    print(clip["name"], clip["frames"], "frames,", len(clip["bones"]), "bones animated")
    if a.preview: preview(mh, W_all, clip, a.preview)
