"""Builds DMX Studio's lead / backing vocal splitter: UVR's MDX-Net "Karaoke 2" model (trained by the
Ultimate Vocal Remover developers, Anjok07 & aufr33; MIT as stated in UVR's README, with credit to UVR)
converted from ONNX to Core ML. The app does the spectrogram steps in Swift (mdx_dsp.py: same math).

Usage: export_karaoke.py out_dir [vocals.wav]
Checks: converted network vs onnxruntime, and (with a test file) our whole pipeline vs audio-separator."""
import hashlib, json, os, shutil, sys, time, urllib.request, wave
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import mdx_dsp as dsp

URL = "https://github.com/TRvlvr/model_repo/releases/download/all_public_uvr_models/UVR_MDXNET_KARA_2.onnx"
SHA256 = "bf32e15105a09c0f7dddd2b67346146334d6f3ecb399ed7638eba2ab07cbf5f4"   # audio-separator's checksum list
out_dir = sys.argv[1]; os.makedirs(out_dir, exist_ok=True)
src_dir = os.path.join(out_dir, "onnx"); os.makedirs(src_dir, exist_ok=True)
onnx_path = os.path.join(src_dir, "UVR_MDXNET_KARA_2.onnx")
if not os.path.exists(onnx_path):
    urllib.request.urlretrieve(URL, onnx_path)
got = hashlib.sha256(open(onnx_path, "rb").read()).hexdigest()
assert got == SHA256, f"downloaded model doesn't match its checksum ({got})"
print("model checksum OK")

import onnx, onnxruntime as ort, torch, coremltools as ct
from onnx2torch import convert as onnx_to_torch
sess = ort.InferenceSession(onnx_path, providers=["CPUExecutionProvider"])
tm = onnx_to_torch(onnx.load(onnx_path)).eval()

rng = np.random.default_rng(0)
noise = (rng.standard_normal((2, dsp.CHUNK)) * 0.1)
x = dsp.stft(noise); x[:, :, :3] = 0
ref = sess.run(None, {"input": x})[0]
with torch.no_grad():
    tout = tm(torch.from_numpy(x)).numpy()
def db(r, e): return float(10 * np.log10((r ** 2).sum() / (((r - e) ** 2).sum() + 1e-12)))
print("torch vs onnxruntime: %.1f dB" % db(ref, tout))

traced = torch.jit.trace(tm, torch.from_numpy(x), check_trace=False)
FORMAT = os.environ.get("KARAOKE_FORMAT", "mlprogram")
def convert(p):
    if FORMAT == "neuralnetwork":
        # the older Core ML format (32-bit throughout on the CPU)
        return ct.convert(traced, convert_to="neuralnetwork", minimum_deployment_target=ct.target.macOS12,
                          inputs=[ct.TensorType(name="input", shape=x.shape)], outputs=[ct.TensorType(name="output")])
    return ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS12,
                      inputs=[ct.TensorType(name="input", shape=x.shape)], outputs=[ct.TensorType(name="output")],
                      compute_precision=p)
def match(ml): return db(ref, ml.predict({"input": x})["output"])
t0 = time.time()
# 32-bit: the 16-bit version matched the network on one chunk (38.9 dB) but drifted to ~21 dB through a
# whole song; at 48 MB full precision is worth it
ml = convert(ct.precision.FLOAT32); m16 = match(ml)
print("32-bit: matches onnxruntime %.1f dB" % m16)
print("converted in %.0f s" % (time.time() - t0))
ml.short_description = ("UVR MDX-Net Karaoke 2 (Ultimate Vocal Remover, Anjok07 & aufr33; MIT, credit UVR): "
                        "splits the lead vocal from backing vocals")
ml.save(os.path.join(out_dir, "Karaoke.mlpackage" if FORMAT == "mlprogram" else "Karaoke.mlmodel"))
meta = {"n_fft": dsp.N_FFT, "hop": dsp.HOP, "dim_f": dsp.DIM_F, "dim_t": dsp.DIM_T, "compensate": dsp.COMPENSATE,
        "source": URL, "sha256": SHA256, "credit": "Ultimate Vocal Remover (Anjok07 & aufr33)"}
json.dump(meta, open(os.path.join(out_dir, "Karaoke.json"), "w"), indent=1)

if len(sys.argv) > 2:
    def read(p):
        w = wave.open(p); a = np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float64) / 32768
        a = a.reshape(-1, w.getnchannels()).T
        return np.repeat(a, 2, 0) if a.shape[0] == 1 else a
    voc = read(sys.argv[2])
    t0 = time.time()
    # which chip runs it faithfully: the Neural Engine computes in 16-bit, which this network doesn't survive
    saved = os.path.join(out_dir, "Karaoke.mlpackage" if FORMAT == "mlprogram" else "Karaoke.mlmodel")
    units = {}
    for u in ("CPU_ONLY", "CPU_AND_GPU", "ALL"):
        mu = ct.models.MLModel(saved, compute_units=getattr(ct.ComputeUnit, u))
        units[u] = dsp.separate(voc, lambda s: mu.predict({"input": s.astype(np.float32)})["output"])
    ours = units["CPU_AND_GPU"]
    print("our pipeline: %.1f s for %.1f s of audio" % (time.time() - t0, voc.shape[1] / 44100))
    # the reference: audio-separator itself, with the same (checked) model file
    from audio_separator.separator import Separator
    sep_out = os.path.join(out_dir, "sep"); os.makedirs(sep_out, exist_ok=True)
    s = Separator(output_dir=sep_out, model_file_dir=src_dir, output_format="WAV")
    s.load_model("UVR_MDXNET_KARA_2.onnx")
    files = s.separate(sys.argv[2])
    inst = [f for f in files if "Instrumental" in os.path.basename(f)][0]
    import soundfile as sf
    r, _ = sf.read(inst if os.path.isabs(inst) else os.path.join(sep_out, inst), always_2d=True)
    r = r.T[:, :ours.shape[1]]; o = ours[:, :r.shape[1]]
    def fit_db(ref, est):
        g = (ref * est).sum() / max((est * est).sum(), 1e-12)     # audio-separator rescales its output
        return db(ref, g * est), g
    # same steps with the original ONNX network (fp32): isolates our spectrogram / chunking code
    ours_onnx = dsp.separate(voc, lambda s: sess.run(None, {"input": s.astype(np.float32)})[0])[:, :r.shape[1]]
    dsp_match, g = fit_db(r, ours_onnx)
    full_match, _ = fit_db(r, o)
    net = db(ours_onnx, o)
    per_unit = {u: db(ours_onnx, v[:, :r.shape[1]]) for u, v in units.items()}
    print("Core ML vs ONNX through our steps, per chip:", {u: round(v, 1) for u, v in per_unit.items()})
    print("our steps + ONNX network vs audio-separator: %.1f dB (gain %.3f)" % (dsp_match, g))
    print("our steps + Core ML network vs audio-separator: %.1f dB; Core ML vs ONNX through our steps: %.1f dB" % (full_match, net))
    json.dump({"steps_vs_audio_separator_db": dsp_match, "coreml_vs_audio_separator_db": full_match,
               "coreml_vs_onnx_db": net, "format": FORMAT, "per_compute_unit_db": per_unit, "network_match_onnx_db": m16}, open(os.path.join(out_dir, "checkKaraoke.json"), "w"))
    assert dsp_match >= 30, "our karaoke steps don't match audio-separator"
    assert net >= 30, "the Core ML network drifts from the original through a whole song"
