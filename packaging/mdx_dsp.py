"""UVR MDX-Net (Karaoke 2) spectrogram steps in plain numpy: what the app does in Swift around the Core ML
network. Mirrors audio-separator's mdx_separator.py (MIT) with UVR's settings for UVR_MDXNET_KARA_2:
n_fft 5120, hop 1024, dim_f 2048, dim_t 256 (8 → 2**8), compensate 1.065, overlap 0.25.

The model's "primary" output is everything except the lead vocal. Run on the vocal part, that's the
backing vocals; lead = vocals − compensate × backing."""
import numpy as np

N_FFT, HOP, DIM_F, DIM_T = 5120, 1024, 2048, 256
COMPENSATE = 1.065
TRIM = N_FFT // 2
CHUNK = HOP * (DIM_T - 1)            # 261120 samples ≈ 5.9 s
GEN = CHUNK - 2 * TRIM
WIN = 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(N_FFT) / N_FFT)     # periodic Hann (torch default)

def stft(x):
    """(2, CHUNK) -> (1, 4, DIM_F, DIM_T) float32: [re L, im L, re R, im R] (torch.stft center=True, reflect)."""
    xp = np.pad(x, ((0, 0), (N_FFT // 2, N_FFT // 2)), mode="reflect")
    idx = np.arange(N_FFT)[None] + HOP * np.arange(DIM_T)[:, None]
    z = np.fft.rfft(xp[:, idx] * WIN, axis=-1)                        # (2, T, 2561)
    z = np.transpose(z, (0, 2, 1))[:, :DIM_F]                          # (2, F, T)
    out = np.stack([z.real, z.imag], 1).reshape(4, DIM_F, DIM_T)
    return out[None].astype(np.float32)

def istft(s):
    """(1, 4, DIM_F, DIM_T) -> (2, CHUNK) (torch.istft center=True)."""
    s = s[0].reshape(2, 2, DIM_F, DIM_T).astype(np.float64)
    z = s[:, 0] + 1j * s[:, 1]
    z = np.concatenate([z, np.zeros((2, N_FFT // 2 + 1 - DIM_F, DIM_T))], 1)
    fr = np.fft.irfft(np.transpose(z, (0, 2, 1)), n=N_FFT, axis=-1) * WIN   # (2, T, N)
    total = N_FFT + HOP * (DIM_T - 1)
    y = np.zeros((2, total)); ws = np.zeros(total)
    for t in range(DIM_T):
        y[:, t * HOP:t * HOP + N_FFT] += fr[:, t]; ws[t * HOP:t * HOP + N_FFT] += WIN ** 2
    y /= np.where(ws > 1e-11, ws, 1)
    return y[:, N_FFT // 2:N_FFT // 2 + CHUNK]

def separate(x, predict, overlap=0.25):
    """x: (2, N) vocals. predict(spec (1,4,F,T) float32) -> same shape. Returns the model's primary (2, N)."""
    x = np.asarray(x, np.float64)
    N = x.shape[1]
    peak = np.abs(x).max()
    s = 0.9 / peak if peak > 0.9 else 1.0
    pad = GEN + TRIM - N % GEN
    mix = np.concatenate([np.zeros((2, TRIM)), x * s, np.zeros((2, pad))], 1)
    M = mix.shape[1]
    step = int((1 - overlap) * CHUNK)
    res = np.zeros((2, M)); div = np.zeros(M)
    for i in range(0, M, step):
        end = min(i + CHUNK, M); n = end - i
        w = np.hanning(n)
        part = np.zeros((2, CHUNK)); part[:, :n] = mix[:, i:end]
        spec = stft(part); spec[:, :, :3, :] = 0
        y = istft(predict(spec))
        res[:, i:end] += y[:, :n] * w; div[i:end] += w
    res /= np.where(div > 0, div, 1)
    return res[:, TRIM:TRIM + N] / s

def lead_backing(x, predict):
    backing = separate(x, predict)
    return x - COMPENSATE * backing, backing
