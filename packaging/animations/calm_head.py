"""Replace the idle clips' head / neck motion with a calm drift.

The mocap layer nodded the head about +/-2 degrees every ~2.5 s, which read as a head bob. Real standing idle:
a tiny breathing nod (well under a degree, one per breath) and a slow look / tilt that takes the whole loop.
Every term is a whole number of cycles per loop, so the clip still loops seamlessly.
Usage: python3 calm_head.py packaging/character-reference/idle-natural-{right,left}.json
"""
import json, math, sys
import numpy as np

def qaxis(ax, deg):
    ax = np.asarray(ax, float); ax /= np.linalg.norm(ax); h = math.radians(deg) / 2
    return np.array([*(ax * math.sin(h)), math.cos(h)])

def qmul(a, b):
    x1, y1, z1, w1 = a; x2, y2, z2, w2 = b
    return np.array([w1*x2 + x1*w2 + y1*z2 - z1*y2, w1*y2 - x1*z2 + y1*w2 + z1*x2,
                     w1*z2 + x1*y2 - y1*x2 + z1*w2, w1*w2 - x1*x2 - y1*y2 - z1*z2])

# degrees: (nod per breath, slow look left/right, slow tilt) per bone; neck carries a third of the head's
MOTION = {"neck01": (0.12, 0.35, 0.15), "head": (0.3, 1.0, 0.4)}
BREATHS = 4

for path in sys.argv[1:]:
    c = json.load(open(path)); F = c["frames"]
    seed = 0.37 if "right" in path else 0.71
    for name, (nod, look, tilt) in MOTION.items():
        if name not in c["bones"]: continue
        q = np.array(c["bones"][name], float)
        m = np.array([x * (1 if np.dot(x, q[0]) >= 0 else -1) for x in q]).mean(0); m /= np.linalg.norm(m)
        out = []
        for f in range(F):
            t = f / F
            d = qmul(qmul(qaxis([1, 0, 0], nod * math.sin(2 * math.pi * (BREATHS * t + 0.25))),
                          qaxis([0, 1, 0], look * math.sin(2 * math.pi * (t + seed)))),
                     qaxis([0, 0, 1], tilt * math.sin(2 * math.pi * (2 * t + seed * 2))))
            r = qmul(m, d); r /= np.linalg.norm(r); r = -r if r[3] < 0 else r
            out.append([round(float(x), 5) for x in r])
        c["bones"][name] = out
    c["source"] = c.get("source", "") + "; head / neck motion: calm drift (calm_head.py)"
    json.dump(c, open(path, "w"), separators=(",", ":"))
    print("calmed", path)
