"""Lead / backing vocal split: the app's Swift pipeline must match mdx_dsp.py (which the model build checks
against audio-separator) on the same Core ML model.

  check_karaoke.py make vocals.wav test.wav             a lead voice + a quieter, wider, later harmony copy
  check_karaoke.py check test.wav app_out_dir Karaoke.mlmodelc
"""
import os, subprocess, sys, wave
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))

def read(p):
    if not p.endswith(".wav"):
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16", p, "/tmp/_k.wav"], check=True); p = "/tmp/_k.wav"
    try:
        w = wave.open(p); a = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64) / 32768
        a = a.reshape(-1, w.getnchannels()).T
    except wave.Error:
        # WAVE_FORMAT_EXTENSIBLE (afconvert's stereo output on some Pythons): read the 16-bit data chunk directly
        b = open(p, "rb").read(); i = b.index(b"data"); n = int.from_bytes(b[i + 4:i + 8], "little")
        a = np.frombuffer(b[i + 8:i + 8 + n], dtype="<i2").astype(np.float64).reshape(-1, 2).T / 32768
    return np.repeat(a, 2, 0) if a.shape[0] == 1 else a

def write(p, x):
    y = (np.clip(x, -1, 1) * 32767).astype("<i2").T.copy()
    w = wave.open(p, "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(44100); w.writeframes(y.tobytes()); w.close()

if sys.argv[1] == "make":
    v = read(sys.argv[2]); d = int(0.31 * 44100)
    harm = np.zeros_like(v); harm[:, d:] = v[:, :-d] * 0.45
    harm[0] *= 1.3; harm[1] *= 0.6            # off-centre, like a backing double
    write(sys.argv[3], v + harm)
    sys.exit(0)

import coremltools as ct
import mdx_dsp as dsp
test, outdir, model = sys.argv[2], sys.argv[3], sys.argv[4]
x = read(test)
ml = ct.models.CompiledMLModel(model, compute_units=ct.ComputeUnit.CPU_AND_GPU)   # like the app
lead, backing = dsp.lead_backing(x, lambda s: np.asarray(ml.predict({"input": s.astype(np.float32)})["output"], np.float32))
energy = (x ** 2).sum()
ok = True
for name, ref in (("vocals", lead), ("backing", backing)):
    app = read(os.path.join(outdir, name + ".m4a"))
    n = min(app.shape[1], ref.shape[1])
    best = -99
    for sh in range(-2400, 2401, 16):            # AAC adds a small delay
        a = app[:, max(0, sh):n + min(0, sh)]; r = ref[:, max(0, -sh):n - max(0, sh)]
        m = min(a.shape[1], r.shape[1])
        best = max(best, 10 * np.log10(energy / (((a[:, :m] - r[:, :m]) ** 2).sum() + 1e-12)))
    share = 10 * np.log10((ref ** 2).sum() / energy + 1e-12)
    good = best >= 18
    print(("PASS " if good else "FAIL ") + f"{name}: app matches the reference pipeline {best:.1f} dB (part is {share:.1f} dB of the input)")
    ok = ok and good
sys.exit(0 if ok else 1)
