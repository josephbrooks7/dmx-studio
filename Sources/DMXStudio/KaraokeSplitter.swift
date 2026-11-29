import Foundation
import Accelerate
import CoreML

/// Lead vs backing vocals with UVR's MDX-Net "Karaoke 2" model (trained by the Ultimate Vocal Remover
/// developers, Anjok07 & aufr33; MIT as stated by UVR, with credit), converted to Core ML.
/// The network runs in Core ML; the spectrogram steps match packaging/mdx_dsp.py, which the model build
/// checks against audio-separator (the reference implementation).
///
/// The model hears "everything but the lead vocal". Run on the vocal part, that's the backing vocals;
/// lead = vocals − 1.065 × backing (UVR's compensation for this model).
enum KaraokeSplitter {
    static let nfft = 5120, hop = 1024, dimF = 2048, dimT = 256
    static let compensate: Float = 1.065
    static let trim = nfft / 2
    static let chunk = hop * (dimT - 1)          // 261 120 samples ≈ 5.9 s
    static let gen = chunk - 2 * trim

    static func split(_ left: [Float], _ right: [Float], model url: URL) throws -> (lead: [[Float]], backing: [[Float]]) {
        let cfg = MLModelConfiguration()
        #if arch(x86_64)
        cfg.computeUnits = .cpuOnly
        #else
        // not the Neural Engine: it computes in 16-bit, and this network drifts badly that way (measured)
        cfg.computeUnits = .cpuAndGPU
        #endif
        let model = try MLModel(contentsOf: url, configuration: cfg)
        guard let dft = RealDFT(n: nfft) else { throw AudioAnalyzer.AnalyzeError.cannotRead("DFT") }
        let N = left.count
        var peak: Float = 0
        for i in 0..<N { peak = max(peak, abs(left[i]), abs(right[i])) }
        let s: Float = peak > 0.9 ? 0.9 / peak : 1
        let pad = gen + trim - N % gen
        let M = trim + N + pad
        var mix = [[Float]](repeating: [Float](repeating: 0, count: M), count: 2)
        for i in 0..<N { mix[0][trim + i] = left[i] * s; mix[1][trim + i] = right[i] * s }
        var res = [[Float]](repeating: [Float](repeating: 0, count: M), count: 2)
        var div = [Float](repeating: 0, count: M)
        let step = Int(0.75 * Double(chunk))

        let input = try MLMultiArray(shape: [1, 4, NSNumber(value: dimF), NSNumber(value: dimT)], dataType: .float32)
        let inP = input.dataPointer.bindMemory(to: Float.self, capacity: input.count)
        let ist = input.strides.map(\.intValue)
        let half = nfft / 2
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var frame = [Float](repeating: 0, count: nfft)
        // istft window envelope (same for every chunk)
        let total = nfft + hop * (dimT - 1)
        var wenv = [Float](repeating: 0, count: total)
        for t in 0..<dimT { for j in 0..<nfft { wenv[t * hop + j] += dft.window[j] * dft.window[j] } }

        var i = 0
        while i < M {
            let end = min(i + chunk, M), n = end - i
            // ---- spectrogram of the chunk (torch.stft center=True: reflect-pad nfft/2 both sides)
            for c in 0..<2 {
                var part = [Float](repeating: 0, count: chunk)
                for k in 0..<n { part[k] = mix[c][i + k] }
                let xp = HQSplitter.reflectPad(part, nfft / 2, nfft / 2)
                xp.withUnsafeBufferPointer { bp in
                    for t in 0..<dimT {
                        dft.forward(bp.baseAddress! + t * hop, &re, &im)
                        for k in 0..<dimF {
                            let r = k < 3 ? 0 : re[k], q = k < 3 ? 0 : im[k]   // UVR zeroes the 3 lowest bins
                            inP[(c * 2) * ist[1] + k * ist[2] + t * ist[3]] = r
                            inP[(c * 2 + 1) * ist[1] + k * ist[2] + t * ist[3]] = q
                        }
                    }
                }
            }
            let out = try model.prediction(from: try MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(multiArray: input)]))
            guard let spec = out.featureValue(for: "output")?.multiArrayValue else { throw AudioAnalyzer.AnalyzeError.cannotRead("karaoke output") }
            let get = reader(spec)
            let ost = spec.strides.map(\.intValue)
            // ---- back to audio, crossfaded into the result with a Hann window over the chunk (np.hanning)
            for c in 0..<2 {
                var y = [Float](repeating: 0, count: total)
                for t in 0..<dimT {
                    for k in 0..<half {
                        re[k] = k < dimF ? get((c * 2) * ost[1] + k * ost[2] + t * ost[3]) : 0
                        im[k] = k > 0 && k < dimF ? get((c * 2 + 1) * ost[1] + k * ost[2] + t * ost[3]) : 0
                    }
                    dft.inverse(&re, &im, &frame)
                    for j in 0..<nfft { y[t * hop + j] += frame[j] * dft.window[j] }
                }
                for k in 0..<n {
                    let e = wenv[nfft / 2 + k]
                    let v = e > 1e-11 ? y[nfft / 2 + k] / e : 0
                    let w: Float = n > 1 ? Float(0.5 - 0.5 * cos(2 * Double.pi * Double(k) / Double(n - 1))) : 1
                    res[c][i + k] += v * w
                    if c == 0 { div[i + k] += w }
                }
            }
            i += step
        }
        var lead = [[Float]](repeating: [Float](repeating: 0, count: N), count: 2)
        var backing = lead
        let src = [left, right]
        for c in 0..<2 {
            for k in 0..<N {
                let d = div[trim + k]
                let b = (d > 0 ? res[c][trim + k] / d : 0) / s
                backing[c][k] = b
                lead[c][k] = src[c][k] - compensate * b
            }
        }
        return (lead, backing)
    }

    /// Reads a model output of either precision.
    static func reader(_ a: MLMultiArray) -> (Int) -> Float {
        if a.dataType == .float32 {
            let p = a.dataPointer.bindMemory(to: Float.self, capacity: a.count)
            return { p[$0] }
        }
        if a.dataType == .double {
            let p = a.dataPointer.bindMemory(to: Double.self, capacity: a.count)
            return { Float(p[$0]) }
        }
        // 16-bit: convert once with vImage
        let count = a.count
        var out = [Float](repeating: 0, count: count)
        var src = vImage_Buffer(data: a.dataPointer, height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
        out.withUnsafeMutableBufferPointer { op in
            var dst = vImage_Buffer(data: op.baseAddress!, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
            vImageConvert_Planar16FtoPlanarF(&src, &dst, 0)
        }
        return { out[$0] }
    }
}

/// Real DFT of a length vDSP supports (f·2^k, f ∈ {1, 3, 5, 15}; 5120 = 5·2^10), periodic Hann window.
/// `forward` gives the true DFT X[k] (re[0] = DC, im[0] = Nyquist); `inverse` is its exact inverse
/// (without the window). The scale factors are measured once, so they can't be off.
final class RealDFT {
    let n: Int, half: Int
    let window: [Float]
    private let fwd: vDSP_DFT_Setup, inv: vDSP_DFT_Setup
    private var fScale: Float = 1, iScale: Float = 1
    private var ev: [Float], od: [Float], buf: [Float]

    init?(n: Int) {
        self.n = n; half = n / 2
        guard let f = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(n), .FORWARD),
              let i = vDSP_DFT_zrop_CreateSetup(f, vDSP_Length(n), .INVERSE) else { return nil }
        fwd = f; inv = i
        window = (0..<n).map { Float(0.5 * (1 - cos(2 * Double.pi * Double($0) / Double(n)))) }
        ev = [Float](repeating: 0, count: n / 2); od = ev; buf = [Float](repeating: 0, count: n)
        // calibrate: DC of all-ones must be n; inverse(forward(x)) must be x
        var re = [Float](repeating: 0, count: half), im = re
        let ones = [Float](repeating: 1, count: n)
        raw(ones, &re, &im)
        fScale = Float(n) / re[0]
        var x = (0..<n).map { Float(sin(Double($0) * 0.37) + 0.3 * cos(Double($0) * 1.9)) }
        raw(x, &re, &im)
        var y = [Float](repeating: 0, count: n)
        rawInverse(&re, &im, &y)
        var xy: Float = 0, yy: Float = 0
        for k in 0..<n { xy += x[k] * y[k]; yy += y[k] * y[k] }
        iScale = yy > 0 ? xy / yy : 1
        x.removeAll()
    }
    deinit { vDSP_DFT_DestroySetup(fwd); vDSP_DFT_DestroySetup(inv) }

    private func raw(_ src: [Float], _ re: inout [Float], _ im: inout [Float]) {
        for k in 0..<half { ev[k] = src[2 * k]; od[k] = src[2 * k + 1] }
        vDSP_DFT_Execute(fwd, ev, od, &re, &im)
    }
    private func rawInverse(_ re: inout [Float], _ im: inout [Float], _ out: inout [Float]) {
        vDSP_DFT_Execute(inv, re, im, &ev, &od)
        for k in 0..<half { out[2 * k] = ev[k]; out[2 * k + 1] = od[k] }
    }

    /// Windowed forward transform of src[0..<n] → true DFT bins 0..<n/2 (im[0] holds the Nyquist bin).
    func forward(_ src: UnsafePointer<Float>, _ re: inout [Float], _ im: inout [Float]) {
        for k in 0..<half { ev[k] = src[2 * k] * window[2 * k]; od[k] = src[2 * k + 1] * window[2 * k + 1] }
        vDSP_DFT_Execute(fwd, ev, od, &re, &im)
        Self.scale(&re, fScale); Self.scale(&im, fScale)
    }

    static func scale(_ a: inout [Float], _ k: Float) {
        var s = k
        a.withUnsafeMutableBufferPointer { p in vDSP_vsmul(p.baseAddress!, 1, &s, p.baseAddress!, 1, vDSP_Length(p.count)) }
    }

    /// Inverse of true DFT bins (modifies re / im) → n samples, no window.
    func inverse(_ re: inout [Float], _ im: inout [Float], _ out: inout [Float]) {
        Self.scale(&re, 1 / fScale); Self.scale(&im, 1 / fScale)
        rawInverse(&re, &im, &out)
        Self.scale(&out, iScale)
    }
}
