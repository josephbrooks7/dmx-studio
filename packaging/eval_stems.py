"""Measures which High Quality split recipe is best on the verification song (known true parts), so the
app only adopts tricks that actually help. Ideas borrowed from Ultimate Vocal Remover / audio-separator:
  - specialists: htdemucs_ft's per-part models vs the 6-part model
  - ensembling two models' results: average, "Min Spec" (quieter of the two per frequency bin = cleaner)
    and "Max Spec" (louder = fuller)
  - window overlap (we used 15 %, Demucs defaults to 25 %) and "shifts" (run again shifted, average)

Usage: eval_stems.py model_dir verify.wav   (model_dir has DemucsHQ / DemucsVox / DemucsDrums / DemucsBass .mlpackage)
Writes model_dir/eval.json."""
import json, os, sys, time, wave
import numpy as np
import coremltools as ct
sys.path.insert(0, os.path.dirname(__file__))
import demucs_dsp as dsp

mdir, song = sys.argv[1], sys.argv[2]
base = song.rsplit(".", 1)[0]
SR = 44100

def read(p):
    w = wave.open(p); x = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64) / 32768
    x = x.reshape(-1, w.getnchannels()).T
    return np.repeat(x, 2, 0) if x.shape[0] == 1 else x

mix = read(song); L = mix.shape[1]
truth = {k: read(f"{base}.{k}.wav")[:, :L] for k in ("drums", "bass", "vocals", "other")}

def sdr(r, e):
    return float(10 * np.log10((r ** 2).sum() / (((r - e) ** 2).sum() + 1e-9) + 1e-12))

models = {}
for n in ("DemucsHQ", "DemucsVox", "DemucsDrums", "DemucsBass"):
    p = os.path.join(mdir, n + ".mlpackage")
    if os.path.exists(p):
        models[n] = (ct.models.MLModel(p), json.load(open(os.path.join(mdir, n + ".json"))))
print("models:", ", ".join(models))

def run(name, overlap=0.25, shift=0):
    """The app's pipeline: normalize, 7.8 s windows, triangle weights. Returns {source: (2, L)}."""
    ml, meta = models[name]; SEG = meta["segment"]; srcs = meta["sources"]
    refm = mix.mean(0); mu, sd = refm.mean(), refm.std()
    xn = (mix - mu) / sd
    if shift: xn = np.concatenate([np.zeros((2, shift)), xn], 1)
    LL = xn.shape[1]
    stride = int((1 - overlap) * SEG)
    weight = np.concatenate([np.arange(1, SEG // 2 + 1), np.arange(SEG - SEG // 2, 0, -1)]).astype(np.float64)
    weight /= weight.max()
    out = np.zeros((len(srcs), 2, LL)); wsum = np.zeros(LL)
    for off in range(0, LL, stride):
        chunk = xn[:, off:off + SEG]; n = chunk.shape[1]
        seg = np.zeros((2, SEG), np.float32); seg[:, :n] = chunk
        mg = dsp.cac(dsp.spec(seg.astype(np.float64))).astype(np.float32)[None]
        p = ml.predict({"mix": seg[None], "mag": mg})
        y = dsp.ispec(dsp.uncac(p["spec"][0].astype(np.float64)), SEG) + p["wave"][0]
        out[:, :, off:off + n] += y[:, :, :n] * weight[:n]; wsum[off:off + n] += weight[:n]
        if off + SEG >= LL: break
    out = out / np.maximum(wsum, 1e-9) * sd + mu
    out = out[:, :, shift:shift + L]
    return {s: out[i] for i, s in enumerate(srcs)}

def stft(x):
    n, h = 4096, 1024
    w = np.hanning(n)
    pad = np.pad(x, ((0, 0), (n // 2, n // 2 + n)))
    frames = (pad.shape[1] - n) // h + 1
    idx = np.arange(n)[None] + h * np.arange(frames)[:, None]
    return np.fft.rfft(pad[:, idx] * w, axis=-1), w

def istft(z, w, length):
    n, h = 4096, 1024
    fr = np.fft.irfft(z, n=n, axis=-1) * w
    total = n + h * (z.shape[1] - 1)
    y = np.zeros((z.shape[0], total)); ws = np.zeros(total)
    for i in range(z.shape[1]):
        y[:, i * h:i * h + n] += fr[:, i]; ws[i * h:i * h + n] += w ** 2
    y /= np.where(ws > 1e-9, ws, 1)
    return y[:, n // 2:n // 2 + length]

def spec_pick(a, b, smaller):
    """UVR's Min Spec / Max Spec: per frequency bin keep whichever estimate is quieter (or louder)."""
    za, w = stft(a); zb, _ = stft(b)
    keep_a = np.abs(za) <= np.abs(zb) if smaller else np.abs(za) >= np.abs(zb)
    return istft(np.where(keep_a, za, zb), w, a.shape[1])

res = {}
def note(key, part, est):
    v = sdr(truth[part], est); res[key] = round(v, 2); print(f"{key:40s} {v:6.2f} dB")

t0 = time.time()
six = run("DemucsHQ") if "DemucsHQ" in models else None
spec = {}
for part, n in (("vocals", "DemucsVox"), ("drums", "DemucsDrums"), ("bass", "DemucsBass")):
    if n in models: spec[part] = run(n)[part]
print("model runs took %.0f s" % (time.time() - t0))

for part in ("vocals", "drums", "bass"):
    if six is not None: note(f"{part}: 6-part model", part, six[part])
    if part in spec:
        note(f"{part}: specialist", part, spec[part])
        if six is not None:
            note(f"{part}: average(6-part, specialist)", part, (six[part] + spec[part]) / 2)
            note(f"{part}: Min Spec", part, spec_pick(six[part], spec[part], True))
            note(f"{part}: Max Spec", part, spec_pick(six[part], spec[part], False))
if six is not None:
    note("other: 6-part (other+guitar+piano)", "other", six["other"] + six["guitar"] + six["piano"])
if len(spec) == 3:
    note("other: song - specialists", "other", mix - spec["vocals"] - spec["drums"] - spec["bass"])
    if six is not None:
        note("other: 6-part other, rest fixed by specialists", "other",
             six["other"] + six["guitar"] + six["piano"]
             + sum(six[p] - spec[p] for p in ("vocals", "drums", "bass")))

# window overlap and shifts, on the part that drives the lights most (drums)
dn = "DemucsDrums" if "DemucsDrums" in models else "DemucsHQ"
for ov in (0.15, 0.25, 0.5):
    t0 = time.time(); d = run(dn, overlap=ov)["drums"]
    note(f"drums: overlap {int(ov * 100)} % ({time.time() - t0:.0f} s)", "drums", d)
t0 = time.time()
d2 = (run(dn)["drums"] + run(dn, shift=SR // 4)["drums"]) / 2
note(f"drums: 2 shifts averaged ({time.time() - t0:.0f} s)", "drums", d2)
json.dump(res, open(os.path.join(mdir, "eval.json"), "w"), indent=1)
