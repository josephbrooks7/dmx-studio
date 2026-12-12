import Foundation
import AppKit
import SceneKit
import CoreImage
import simd
import Metal

/// MakeHuman-based performers (CC0 body, skeleton and wardrobe; CC-BY items credited in
/// Characters/MakeHuman/CREDITS.md). The app assembles each character itself:
///   body      = base mesh + weighted adult shape targets (sex, muscle, weight, height)
///   skeleton  = joints averaged from helper vertices, so bones follow the body shape
///   clothes   = MakeHuman binding: each garment vertex follows three body vertices plus an offset
///               scaled by the body's own size; skin hidden under garments is removed
/// Everything is skinned to one skeleton, so poses move body, clothes and hair together.
/// Source data units are decimeters (Y up, front +Z, character's left +X).

// MARK: - Binary files (uint32 header length, JSON header, raw little-endian arrays)

struct MHBin {
    let arrays: [String: (offset: Int, count: Int)]
    let header: [String: Any]
    private let data: Data
    private let base: Int

    init?(url: URL) {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe), d.count >= 4 else { return nil }
        var n: UInt32 = 0
        withUnsafeMutableBytes(of: &n) { $0.copyBytes(from: d.prefix(4)) }
        let headerEnd = 4 + Int(UInt32(littleEndian: n))
        guard d.count >= headerEnd,
              let h = try? JSONSerialization.jsonObject(with: d.subdata(in: 4..<headerEnd)) as? [String: Any] else { return nil }
        var table: [String: (Int, Int)] = [:]
        for (name, value) in (h["arrays"] as? [String: Any]) ?? [:] {
            guard let a = value as? [String: Any], let o = a["offset"] as? Int, let c = a["count"] as? Int else { continue }
            table[name] = (o, c)
        }
        arrays = table; header = h; data = d; base = headerEnd
    }

    private func raw<T>(_ name: String, _ type: T.Type, zero: T) -> [T] {
        guard let a = arrays[name] else { return [] }
        let start = base + a.offset
        let bytes = a.count * MemoryLayout<T>.stride
        guard start >= 0, start + bytes <= data.count else { return [] }
        var out = [T](repeating: zero, count: a.count)
        out.withUnsafeMutableBytes { dst in
            data.withUnsafeBytes { src in
                dst.copyMemory(from: UnsafeRawBufferPointer(rebasing: src[start..<(start + bytes)]))
            }
        }
        return out
    }
    func floats(_ name: String) -> [Float] { raw(name, Float.self, zero: 0) }
    func uints(_ name: String) -> [UInt32] { raw(name, UInt32.self, zero: 0) }
}

// MARK: - Library

struct MHItem {
    let id: String
    let name: String
    let slot: String
    let gender: String
    let words: String            // lowercased name, tags and styles for matching
    let file: String
    let diffuse: String?
    let normal: String?
    let transparent: Bool
    let license: String
}

struct MHSkin {
    let name: String
    let texture: String
    let sex: String
    let ancestry: String
    /// Offered in the Skin texture picker only (never picked automatically); "natural" or "fantasy".
    var extra = false
    var kind = "natural"
}

struct MHBone {
    let name: String
    let parent: Int?
    let head: String
    let tail: String
}

final class MHLibrary {
    let root: URL
    let basePositions: [SIMD3<Float>]      // every base vertex, helpers included
    let unweld: [Int]                      // visible body vertex -> base vertex
    let uvs: [Float]                       // 2 per visible body vertex
    let triangles: [UInt32]
    let bones: [MHBone]
    let joints: [String: [Int]]
    let boneIndex: [UInt32]                // 4 per base vertex
    let boneWeight: [Float]
    let items: [MHItem]
    let skins: [MHSkin]
    private let targetIndex: [UInt32]
    private let targetDelta: [Float]
    private let targetRanges: [String: (start: Int, count: Int)]

    static let shared: MHLibrary? = {
        let env = ProcessInfo.processInfo.environment["DMX_CHARACTER_LIBRARY"].map { URL(fileURLWithPath: $0) }
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Characters/MakeHuman", isDirectory: true)
        for url in [env, bundled].compactMap({ $0 }) {
            if let lib = MHLibrary(root: url) { return lib }
        }
        return nil
    }()

    init?(root: URL) {
        self.root = root
        guard let catalogData = try? Data(contentsOf: root.appendingPathComponent("catalog.json")),
              let catalog = try? JSONSerialization.jsonObject(with: catalogData) as? [String: Any],
              let base = MHBin(url: root.appendingPathComponent("base.bin")),
              let weights = MHBin(url: root.appendingPathComponent("weights.bin")),
              let targets = MHBin(url: root.appendingPathComponent("targets.bin")),
              let rigData = try? Data(contentsOf: root.appendingPathComponent("rig.json")),
              let rig = try? JSONSerialization.jsonObject(with: rigData) as? [String: Any] else { return nil }
        let all = base.floats("allPositions")
        guard all.count >= 3 else { return nil }
        var positions: [SIMD3<Float>] = []
        positions.reserveCapacity(all.count / 3)
        var i = 0
        while i + 2 < all.count { positions.append(SIMD3(all[i], all[i + 1], all[i + 2])); i += 3 }
        basePositions = positions
        unweld = base.uints("baseIndex").map { Int($0) }
        uvs = base.floats("uvs")
        triangles = base.uints("triangles")
        boneIndex = weights.uints("boneIndex")
        boneWeight = weights.floats("boneWeight")
        guard !unweld.isEmpty, uvs.count == unweld.count * 2, boneIndex.count == positions.count * 4 else { return nil }

        var names: [String: Int] = [:]
        var list: [MHBone] = []
        for (k, value) in ((rig["bones"] as? [[String: Any]]) ?? []).enumerated() {
            guard let name = value["name"] as? String, let head = value["head"] as? String, let tail = value["tail"] as? String else { return nil }
            let parent = (value["parent"] as? String).flatMap { names[$0] }
            list.append(MHBone(name: name, parent: parent, head: head, tail: tail))
            names[name] = k
        }
        bones = list
        var jointMap: [String: [Int]] = [:]
        for (name, value) in (rig["joints"] as? [String: Any]) ?? [:] {
            jointMap[name] = ((value as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        }
        joints = jointMap

        targetIndex = targets.uints("index")
        targetDelta = targets.floats("delta")
        var ranges: [String: (Int, Int)] = [:]
        for r in (targets.header["targets"] as? [[String: Any]]) ?? [] {
            if let n = r["name"] as? String, let s = r["start"] as? Int, let c = r["count"] as? Int { ranges[n] = (s, c) }
        }
        targetRanges = ranges

        var itemList: [MHItem] = []
        for raw in (catalog["items"] as? [[String: Any]]) ?? [] {
            guard let id = raw["id"] as? String, let file = raw["file"] as? String, let slot = raw["slot"] as? String else { continue }
            if MHLibrary.excluded(raw["name"] as? String ?? id) { continue }
            let name = raw["name"] as? String ?? id
            let tags = (raw["tags"] as? [String] ?? []).joined(separator: " ")
            let styles = (raw["styles"] as? [String] ?? []).joined(separator: " ")
            let textures = raw["textures"] as? [String: String] ?? [:]
            var gender = raw["gender"] as? String ?? "any"
            let lower = name.lowercased()
            if gender == "any" && (lower.hasPrefix("fem") || lower.contains("female") || lower.contains("heroine")) { gender = "female" }
            if gender == "any" && (lower.hasPrefix("male") || lower.contains(" male") || lower.hasPrefix("hero ")) { gender = "male" }
            itemList.append(MHItem(id: id, name: name, slot: slot, gender: gender,
                                   words: (name + " " + tags + " " + styles + " " + id).lowercased(),
                                   file: file, diffuse: textures["diffuseTexture"], normal: textures["normalmapTexture"],
                                   transparent: raw["transparent"] as? Bool ?? false, license: raw["license"] as? String ?? ""))
        }
        items = itemList
        skins = ((catalog["skins"] as? [[String: Any]]) ?? []).compactMap { s in
            guard let t = s["texture"] as? String else { return nil }
            return MHSkin(name: s["name"] as? String ?? t, texture: t, sex: s["sex"] as? String ?? "", ancestry: s["ancestry"] as? String ?? "",
                          extra: s["extra"] as? Bool ?? false, kind: s["kind"] as? String ?? "natural")
        }
    }

    /// Items never offered: copyrighted characters, political merchandise, anything made for children.
    static func excluded(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["ayanami", "spider gwen", "spider-gwen", "yoko tsuno", "deathnote", "death note", "maga", "child", "pillow man",
                "scifi-armor guardian", "scifi-armor jupiter", "uncle joshi"]
            .contains { n.contains($0) }
    }

    func hasTarget(_ name: String) -> Bool { targetRanges[name] != nil }

    /// Body with shape targets applied: every base vertex (helpers included), decimeters.
    func body(_ weights: [String: Float]) -> [SIMD3<Float>] {
        var v = basePositions
        for (name, w) in weights where w != 0 {
            guard let r = targetRanges[name] else { continue }
            for k in r.start..<(r.start + r.count) {
                let vi = Int(targetIndex[k])
                guard vi < v.count, k * 3 + 2 < targetDelta.count else { continue }
                v[vi] += w * SIMD3(targetDelta[k * 3], targetDelta[k * 3 + 1], targetDelta[k * 3 + 2])
            }
        }
        return v
    }

    func joint(_ name: String, in v: [SIMD3<Float>]) -> SIMD3<Float> {
        guard let idx = joints[name], !idx.isEmpty else { return .zero }
        var s = SIMD3<Float>(repeating: 0)
        for i in idx where i < v.count { s += v[i] }
        return s / Float(idx.count)
    }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    // Textures are shared between characters.
    private var textureCache: [String: NSImage] = [:]
    private var hairCache: [String: CGImage] = [:]
    private let cacheLock = NSLock()

    func image(_ relative: String) -> NSImage? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let cached = textureCache[relative] { return cached }
        guard let img = NSImage(contentsOf: url(relative)) else { return nil }
        textureCache[relative] = img
        return img
    }

    /// Texture with a color baked in (and, for hair, its own color removed first), cached.
    /// Baking keeps the chosen color under every lighting setup (HDR, reflections, bloom).
    private var tintCache: [String: CGImage] = [:]
    private var averageCache: [String: SIMD3<Float>] = [:]
    private var irisCache: [String: CGImage] = [:]

    /// Fabric recoloured to a target while light pixels (white shirt fronts, collars, cuffs) keep their own colour.
    func tintedKeepingWhites(_ relative: String, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage? {
        let key = "kw|" + relative + String(format: "|%.3f|%.3f|%.3f", r, g, b)
        cacheLock.lock()
        if let c = irisCache[key] { cacheLock.unlock(); return c }
        cacheLock.unlock()
        guard let src = NSImage(contentsOf: url(relative))?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = src.width, h = src.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        let target = SIMD3<Float>(Float(r), Float(g), Float(b)) * 255
        for i in stride(from: 0, to: px.count, by: 4) {
            let o = SIMD3<Float>(Float(px[i]), Float(px[i + 1]), Float(px[i + 2]))
            let l = (0.3 * o.x + 0.59 * o.y + 0.11 * o.z) / 255
            let keep = min(1, max(0, (l - 0.6) / 0.2))             // ≥ 80 % brightness stays as is
            let shade = min(1.4, max(0.35, l / 0.45))               // fabric folds and weave survive the recolour
            let c = o * keep + target * shade * (1 - keep)
            px[i] = UInt8(min(255, max(0, c.x))); px[i + 1] = UInt8(min(255, max(0, c.y))); px[i + 2] = UInt8(min(255, max(0, c.z)))
        }
        guard let out = ctx.makeImage() else { return nil }
        cacheLock.lock(); irisCache[key] = out; cacheLock.unlock()
        return out
    }

    /// Eye texture with only the iris recoloured: dark, saturated pixels (iris and pupil) are mapped to the target
    /// colour scaled by their own brightness, so fibres and the dark limbal ring stay; the white of the eye is kept.
    func irisRecolored(_ relative: String, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage? {
        let key = relative + String(format: "|%.3f|%.3f|%.3f", r, g, b)
        cacheLock.lock()
        if let c = irisCache[key] { cacheLock.unlock(); return c }
        cacheLock.unlock()
        guard let src = NSImage(contentsOf: url(relative))?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = src.width, h = src.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        func lum(_ i: Int) -> Float { 0.3 * Float(px[i]) + 0.59 * Float(px[i + 1]) + 0.11 * Float(px[i + 2]) }
        // Mean brightness of the iris proper (not pupil, not sclera).
        var sum: Float = 0, n: Float = 0
        for i in stride(from: 0, to: px.count, by: 4) { let l = lum(i); if l > 25 && l < 110 { sum += l; n += 1 } }
        let irisMean = n > 0 ? sum / n : 60
        let target = SIMD3<Float>(Float(r), Float(g), Float(b)) * 255
        for i in stride(from: 0, to: px.count, by: 4) {
            let l = lum(i)
            let m = min(1, max(0, (165 - l) / 55))          // 1 in iris/pupil, 0 on the white and the background
            guard m > 0 else { continue }
            let shade = min(1.6, l / irisMean)
            let o = SIMD3<Float>(Float(px[i]), Float(px[i + 1]), Float(px[i + 2]))
            let c = o * (1 - m) + target * shade * m
            px[i] = UInt8(min(255, max(0, c.x))); px[i + 1] = UInt8(min(255, max(0, c.y))); px[i + 2] = UInt8(min(255, max(0, c.z)))
        }
        guard let out = ctx.makeImage() else { return nil }
        cacheLock.lock(); irisCache[key] = out; cacheLock.unlock()
        return out
    }

    /// Average colour of a texture (0…1 per channel), used to tint skin to an exact tone.
    func averageColor(_ relative: String) -> SIMD3<Float>? {
        cacheLock.lock()
        if let c = averageCache[relative] { cacheLock.unlock(); return c }
        cacheLock.unlock()
        guard let input = CIImage(contentsOf: url(relative)),
              let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)])?.outputImage
        else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let c = SIMD3<Float>(Float(px[0]), Float(px[1]), Float(px[2])) / 255
        cacheLock.lock(); averageCache[relative] = c; cacheLock.unlock()
        return c
    }
    /// Texture with one area painted over (unit rect, origin top-left), cached.
    func painted(_ relative: String, rect: CGRect, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage? {
        let key = "paint|" + relative + "|\(rect)"
        cacheLock.lock()
        if let c = irisCache[key] { cacheLock.unlock(); return c }
        cacheLock.unlock()
        guard let src = NSImage(contentsOf: url(relative))?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: src.width, height: src.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = CGFloat(src.width), h = CGFloat(src.height)
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: rect.minX * w, y: (1 - rect.maxY) * h, width: rect.width * w, height: rect.height * h))
        guard let out = ctx.makeImage() else { return nil }
        cacheLock.lock(); irisCache[key] = out; cacheLock.unlock()
        return out
    }

    /// Only the near-black pixels inside an area recoloured (a hole in a texture island), the rest untouched.
    static func fillDark(_ src: CGImage, rect: CGRect, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage? {
        let w = src.width, h = src.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        // CGContext rows run bottom-up in memory order of drawing; rect is top-left origin
        let x0 = Int(rect.minX * CGFloat(w)), x1 = min(w, Int(rect.maxX * CGFloat(w)))
        let y0 = Int(rect.minY * CGFloat(h)), y1 = min(h, Int(rect.maxY * CGFloat(h)))
        for y in y0..<y1 { for x in x0..<x1 {
            let o = (y * w + x) * 4
            if Int(px[o]) + Int(px[o + 1]) + Int(px[o + 2]) < 90 {
                px[o] = UInt8(r * 255); px[o + 1] = UInt8(g * 255); px[o + 2] = UInt8(b * 255); px[o + 3] = 255
            }
        } }
        return ctx.makeImage()
    }

    /// An image with one area (unit rect, origin top-left) filled with a colour.
    static func overpaint(_ src: CGImage, rect: CGRect, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: src.width, height: src.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = CGFloat(src.width), h = CGFloat(src.height)
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: rect.minX * w, y: (1 - rect.maxY) * h, width: rect.width * w, height: rect.height * h))
        return ctx.makeImage()
    }

    func tinted(_ relative: String, r: CGFloat, g: CGFloat, b: CGFloat, neutral: Bool) -> CGImage? {
        let key = relative + String(format: "|%.3f|%.3f|%.3f|%d", r, g, b, neutral ? 1 : 0)
        cacheLock.lock()
        if let cached = tintCache[key] { cacheLock.unlock(); return cached }
        cacheLock.unlock()
        let source: CIImage?
        if neutral { source = neutralHair(relative).map { CIImage(cgImage: $0) } } else { source = CIImage(contentsOf: url(relative)) }
        guard let input = source else { return nil }
        let out = input.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        guard let cg = context.createCGImage(out, from: input.extent) else { return nil }
        cacheLock.lock(); tintCache[key] = cg; cacheLock.unlock()
        return cg
    }

    /// Hair texture with its color removed and brightness normalized, alpha kept, so any hair color
    /// can be multiplied in while the strand detail stays.
    func neutralHair(_ relative: String) -> CGImage? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let cached = hairCache[relative] { return cached }
        guard let input = CIImage(contentsOf: url(relative)) else { return nil }
        let gray = input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        var level: Float = 0.5
        if let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: gray, kCIInputExtentKey: CIVector(cgRect: gray.extent)])?.outputImage {
            var px = [UInt8](repeating: 0, count: 4)
            context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            // premultiplied average: divide by alpha to get the strands' own level
            if px[3] > 8 { level = Float(px[0]) / Float(px[3]) }
        }
        // Average strand brightness lifted to ~1.0 so the chosen color reads true on matte hair.
        let gain = CGFloat(min(6, max(0.8, 1.0 / max(level, 0.05))))
        let lifted = gray.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0)])
        guard let cg = context.createCGImage(lifted, from: input.extent) else { return nil }
        hairCache[relative] = cg
        return cg
    }
}

// MARK: - Character assembly

enum MHCharacter {
    struct Shape {
        /// face & body sliders, body-shape preset and realistic details: target name → weight
        var extra: [String: Float] = [:]
        var female: Float = 0          // 0 male … 1 female (0.5 = androgynous)
        var muscle: Float = 0.5        // 0 … 1, 0.5 average
        var weight: Float = 0.5
        var height: Float = 0.5        // MakeHuman height target, 0.5 average
        var heightMeters: Float = 1.75
        var ancestry: [String: Float] = ["african": 1.0 / 3, "asian": 1.0 / 3, "caucasian": 1.0 / 3]
    }

    /// Shape targets for an adult. Children and babies are never used.
    static func targets(_ s: Shape, lib: MHLibrary) -> [String: Float] {
        var t: [String: Float] = [:]
        func blend(_ x: Float) -> [(String, Float)] {
            x < 0.5 ? [("min", 1 - x * 2), ("average", x * 2)] : [("average", 2 - x * 2), ("max", x * 2 - 1)]
        }
        for (sex, sw) in [("male", 1 - s.female), ("female", s.female)] where sw > 0 {
            for race in ["african", "asian", "caucasian"] {
                t["macrodetails/\(race)-\(sex)-young", default: 0] += sw * (s.ancestry[race] ?? 0)
            }
            for (m, wm) in blend(s.muscle) where wm > 0 {
                for (w, ww) in blend(s.weight) where ww > 0 {
                    let key = "\(sex)-young-\(m)muscle-\(w)weight"
                    t["macrodetails/universal-" + key, default: 0] += sw * wm * ww
                    if abs(s.height - 0.5) > 0.001 {
                        let hk = s.height > 0.5 ? "maxheight" : "minheight"
                        t["macrodetails/height/\(key)-\(hk)", default: 0] += sw * wm * ww * abs(s.height - 0.5) * 2
                    }
                }
            }
        }
        for (k, v) in s.extra where v != 0 { t[k, default: 0] += v }
        return t
    }

    /// One face / body slider: −1 … 1 blends the "minus" adjustments in below 0 and the "plus" ones above.
    struct Slider { let key: String; let label: String; let face: Bool; let minus: [String]; let plus: [String] }
    static let sliders: [Slider] = {
        func lr(_ g: String, _ base: String, _ lo: String, _ hi: String) -> ([String], [String]) {
            (["\(g)/l-\(base)-\(lo)", "\(g)/r-\(base)-\(lo)"], ["\(g)/l-\(base)-\(hi)", "\(g)/r-\(base)-\(hi)"])
        }
        func one(_ g: String, _ base: String, _ lo: String = "decr", _ hi: String = "incr") -> ([String], [String]) {
            (["\(g)/\(base)-\(lo)"], ["\(g)/\(base)-\(hi)"])
        }
        func s(_ key: String, _ label: String, _ face: Bool, _ p: ([String], [String])) -> Slider { Slider(key: key, label: label, face: face, minus: p.0, plus: p.1) }
        let lips = (["mouth/mouth-upperlip-volume-decr", "mouth/mouth-lowerlip-volume-decr"], ["mouth/mouth-upperlip-volume-incr", "mouth/mouth-lowerlip-volume-incr"])
        let legs = (["armslegs/upperlegs-height-decr", "armslegs/lowerlegs-height-decr"], ["armslegs/upperlegs-height-incr", "armslegs/lowerlegs-height-incr"])
        return [
            s("face-width", "Face width", true, one("head", "head-scale-horiz")),
            s("face-length", "Face length", true, one("head", "head-scale-vert")),
            s("face-age", "Face age (younger ↔ older)", true, one("head", "head-age")),
            s("jaw", "Jaw width", true, one("chin", "chin-width")),
            s("chin", "Chin", true, one("chin", "chin-prominent")),
            s("cheekbones", "Cheekbones", true, lr("cheek", "cheek-bones", "decr", "incr")),
            s("cheeks", "Cheek fullness", true, lr("cheek", "cheek-volume", "decr", "incr")),
            s("nose-size", "Nose size", true, one("nose", "nose-volume")),
            s("nose-width", "Nose width", true, one("nose", "nose-scale-horiz")),
            s("nose-length", "Nose length", true, one("nose", "nose-scale-vert")),
            s("nose-bridge", "Nose bridge (straight ↔ hump)", true, one("nose", "nose-hump")),
            s("nose-tip", "Nose tip (down ↔ up)", true, one("nose", "nose-point", "down", "up")),
            s("nose-depth", "Nose projection (flat ↔ prominent)", true, one("nose", "nose-scale-depth")),
            s("nose-bridge-width", "Nose bridge width", true, one("nose", "nose-width1")),
            s("nose-curve", "Nose bridge curve (concave ↔ convex)", true, one("nose", "nose-curve", "concave", "convex")),
            s("nose-tip-width", "Nose tip width (fine ↔ round)", true, one("nose", "nose-point-width")),
            s("nostrils", "Nostril width", true, one("nose", "nose-nostrils-width")),
            s("nose-flare", "Nostril flare", true, one("nose", "nose-flaring")),
            s("nose-septum", "Nose septum angle", true, one("nose", "nose-septumangle")),
            s("chin-height", "Chin length", true, one("chin", "chin-height")),
            s("cheek-apples", "Cheek apples", true, lr("cheek", "cheek-inner", "decr", "incr")),
            s("lips", "Lip fullness", true, lips),
            s("cupids-bow", "Cupid's bow", true, one("mouth", "mouth-cupidsbow")),
            s("upper-lip", "Upper lip height", true, one("mouth", "mouth-upperlip-height")),
            s("mouth-corners", "Mouth corners (down ↔ up)", true, one("mouth", "mouth-angles", "down", "up")),
            s("mouth-width", "Mouth width", true, one("mouth", "mouth-scale-horiz")),
            s("eyes", "Eye size", true, lr("eyes", "eye-scale", "decr", "incr")),
            s("eye-tilt", "Eye corner tilt (down ↔ up)", true, lr("eyes", "eye-corner1", "down", "up")),
            s("eye-opening", "Eye opening (narrow ↔ open)", true, lr("eyes", "eye-height2", "decr", "incr")),
            s("eye-lid", "Upper lid (hooded ↔ open)", true, lr("eyes", "eye-eyefold-angle", "down", "up")),
            s("brows", "Brow height", true, one("eyebrows", "eyebrows-trans", "down", "up")),
            s("brow-angle", "Brow angle", true, one("eyebrows", "eyebrows-angle", "down", "up")),
            s("ears", "Ear size", true, lr("ears", "ear-scale", "decr", "incr")),
            s("ears-out", "Ears stick out", true, lr("ears", "ear-wing", "decr", "incr")),
            s("neck-length", "Neck length", false, one("neck", "neck-scale-vert")),
            s("neck", "Neck thickness", false, one("measure", "measure-neck-circ")),
            s("shoulders", "Shoulder width", false, one("measure", "measure-shoulder-dist")),
            s("vshape", "V-shaped back", false, one("torso", "torso-vshape")),
            s("chest", "Chest / bust", false, one("measure", "measure-bust-circ")),
            s("waist", "Waist", false, one("measure", "measure-waist-circ")),
            s("hips", "Hips", false, one("measure", "measure-hips-circ")),
            s("buttocks", "Seat", false, one("buttocks", "buttocks-volume")),
            s("arms", "Arm thickness", false, one("measure", "measure-upperarm-circ")),
            s("thighs", "Thighs", false, one("measure", "measure-thigh-circ")),
            s("calves", "Calves", false, one("measure", "measure-calf-circ")),
            s("legs", "Leg length", false, legs),
        ]
    }()
    /// Extra face shapes from the Cheek 01 pack (0 … 1).
    static let cheekShapes: [(key: String, label: String, target: String)] = [
        ("sunken", "Sunken cheeks", "pack/cheek01/elvs_sunken_cheeks_1"),
        ("high-cheekbones", "High full cheekbones", "pack/cheek01/elvs_high_chubby_cheekbones_1"),
        ("jowls", "Jowls", "pack/cheek01/elvs_jowls_1")]
    /// Body-shape presets (Bodyshapes pack): label → female / male version.
    static let bodyShapes: [(key: String, label: String, fem: String?, man: String?)] = [
        ("hourglass", "Hourglass", "fem-full-hourglass", nil), ("neat-hourglass", "Neat hourglass", "fem-neat-hourglass", nil),
        ("apple", "Apple", "fem-apple", "man-apple"), ("diamond", "Diamond", "fem-diamond", nil),
        ("inverted-triangle", "Inverted triangle", "fem-invert-triangle", "man-invert-triangle"),
        ("lean-column", "Lean column", "fem-lean-column", "man-lean-column"), ("rectangle", "Rectangle", "fem-rectangle", "man-rectangle"),
        ("triangle", "Triangle", "fem-triangle", "man-triangle"), ("trapezoid", "Trapezoid", nil, "man-trapezoid")]
    /// Realistic details (Nose 01, Ears 01, Arms 01, Hands 01 packs): small anatomical corrections, on by default.
    static let detailTargets: [(String, Float)] = [
        ("pack/nose01/mindfront_nose_alar_crease", 0.6), ("pack/nose01/jujube_nostril_deepen", 0.5), ("pack/nose01/mindfront_nose_hole_center", 0.5),
        ("pack/ears01/mindfront_ear_details", 0.8), ("pack/ears01/jujube_ear_canal", 0.7),
        ("pack/arms01/mindfront_arm_upper_shape", 0.6), ("pack/arms01/mindfront_arm_lower_shape", 0.6), ("pack/arms01/mindfront_arm_wrist_ulna", 0.6),
        ("pack/arms01/mindfront_armpit", 0.6), ("pack/hands01/mindfront_hand_fingers_correction", 0.8), ("pack/hands01/mindfront_hand_thenar_eminence", 0.6),
        ("pack/hands01/mindfront_hand_hypothenar", 0.6)]

    static func extraTargets(_ a: PerformerAppearance, female: Float) -> [String: Float] {
        var t: [String: Float] = [:]
        for sl in sliders {
            let v = Float(max(-1, min(1, a.shapeSliders?[sl.key] ?? 0)))
            if v < 0 { for n in sl.minus { t[n, default: 0] += -v } } else if v > 0 { for n in sl.plus { t[n, default: 0] += v } }
        }
        for c in cheekShapes { let v = Float(max(0, min(1, a.shapeSliders?[c.key] ?? 0))); if v > 0 { t[c.target] = v } }
        if let k = a.bodyShape, let b = bodyShapes.first(where: { $0.key == k }) {
            let amount = Float(max(0, min(1, a.shapeSliders?["body-shape-amount"] ?? 0.6)))
            let pick = female >= 0.5 ? (b.fem ?? b.man) : (b.man ?? b.fem)
            if let p = pick { t["bodyshapes/bodyshapes-elvs-\(p)"] = amount }
        }
        if a.realisticDetails ?? true { for (n, w) in detailTargets { t[n, default: 0] += w } }
        return t
    }

    static func shape(for a: PerformerAppearance) -> Shape {
        var s = Shape()
        switch a.bodyStyle ?? "Masculine" {
        case "Feminine": s.female = 1
        case "Androgynous": s.female = 0.5
        default: s.female = 0
        }
        let meters = Float(a.body.map { $0.heightCm / 100 } ?? a.height)
        s.heightMeters = min(2.2, max(1.4, meters))
        // Average adult heights (ANSUR II medians): steer the height target, then scale exactly.
        let average: Float = 1.756 - 0.13 * s.female
        s.height = min(1, max(0, 0.5 + (s.heightMeters - average) / 0.4))
        var build = Float(a.build)
        if let b = a.body, let kg = b.weightKg {
            let bmi = Float(kg) / (s.heightMeters * s.heightMeters)
            build = bmi / 23.8
        }
        s.weight = min(1, max(0, 0.5 + (build - 1) / 0.8))
        s.muscle = 0.5
        if let mix = a.ancestry {
            var m: [String: Float] = [:]
            for race in ["african", "asian", "caucasian"] { m[race] = Float(max(0, mix[race] ?? 0)) }
            let total = m.values.reduce(0, +)
            if total > 0.001 { s.ancestry = m.mapValues { $0 / total } }
        }
        s.extra = extraTargets(a, female: s.female)
        return s
    }

    // MARK: wardrobe choice

    static func score(_ item: MHItem, sex: String, want: [String], avoid: [String], mismatch: Int = 6) -> Int {
        var s = 0
        if item.gender == sex { s += 3 } else if item.gender != "any" { s -= mismatch }
        for w in want where item.words.contains(w) { s += 2 }
        for w in avoid where item.words.contains(w) { s -= 5 }
        return s
    }

    /// Packs the automatic choices come from (the library grew; new packs are offered in the pickers, but an
    /// existing character's automatic hair, glasses, shoes or clothes never change because of them).
    static let autoPacks = ["makehuman_", "hair01_", "glasses01_", "shoes01_", "shoes02_", "shirts01_", "shirts02_", "pants01_", "pants02_",
                            "skirts01_", "dress01_", "dress02_", "suits01_", "suits02_", "hats01_", "hats03_", "dmx_", "underwear01_",
                            "underwear03_", "underwear04_", "eyebrows01_", "eyelashes01_", "bodyparts03_", "gloves01_"]
    static func best(_ lib: MHLibrary, slot: String, sex: String, want: [String], avoid: [String] = [], minimum: Int = Int.min, mismatch: Int = 6) -> MHItem? {
        var top: (MHItem, Int)? = nil
        for item in lib.items where item.slot == slot && autoPacks.contains(where: { item.id.hasPrefix($0) }) {
            let s = score(item, sex: sex, want: want, avoid: avoid, mismatch: mismatch)
            if s < minimum { continue }
            if top == nil || s > top!.1 || (s == top!.1 && item.id < top!.0.id) { top = (item, s) }
        }
        return top?.0
    }

    /// Outfit and shoes per Character Studio clothing style, chosen from the contact sheets
    /// (packaging/makehuman/app-review). First name found wins; keyword scoring is the fallback.
    static let outfitByStyle: [String: (male: [String], female: [String])] = [
        "Casual": (["male casualsuit01", "male casualsuit04"], ["female casualsuit01"]),
        "Rock Jacket": (["male casualsuit05"], ["male casualsuit05"]),
        "Punk": (["male casualsuit04"], ["Dress Shift", "female casualsuit02"]),
        "Glam": (["Suit Double Breasted", "male casualsuit03"], ["frill partydress1", "elvs mini halterdress", "Fem Suit2"]),
        "Formal": (["Suit3", "male elegantsuit01"], ["elvs long halterdress1", "Fem Suit Double Breasted"]),
        "Fantasy": (["Monks Robe", "male casualsuit06"], ["elvs goddess dress4", "elvs goddess dress5", "male casualsuit06"]),
        "Base": ([], ["female sportsuit01"])]
    static let shoesByStyle: [String: (male: [String], female: [String])] = [
        "Casual": (["shoes05", "shoes03"], ["shoes05", "shoes03"]),
        "Rock Jacket": (["Boots Ankle Male", "male boots"], ["Boots Ankle"]),
        "Punk": (["Boots Ankle Male", "male boots"], ["Boots Ankle"]),
        "Glam": (["Shoes Oxford male", "tbar", "MJ-Shoes"], ["Booties stiletto", "Flats"]),
        "Formal": (["Shoes Oxford male", "tbar", "MJ-Shoes"], ["Booties stiletto", "Flats"]),
        "Fantasy": (["BootsViking", "male boots"], ["elvs basic elfshoe1", "Flats ballet"])]

    static func named(_ lib: MHLibrary, slot: String, _ names: [String]) -> MHItem? {
        for n in names {
            if let item = lib.items.first(where: { $0.slot == slot && $0.name.lowercased() == n.lowercased() }) { return item }
        }
        return nil
    }

    /// Dress / suit picker: the one-piece outfits, then skirts (worn with a top).
    static func outfitChoices(lib: MHLibrary) -> [String] {
        let skirts = choices("bottom", lib: lib).filter { n in ["skirt", "dress"].contains { n.lowercased().contains($0) } }
        return choices("outfit", lib: lib) + skirts
    }

    static func wardrobe(_ a: PerformerAppearance, female: Float, lib: MHLibrary) -> [MHItem] {
        let sex = female >= 0.5 ? "female" : "male"
        let style = outfitByStyle[a.clothingStyle ?? "Casual"] != nil ? (a.clothingStyle ?? "Casual") : "Casual"
        var picks: [MHItem?] = []
        let outfitNames = outfitByStyle[style].map { sex == "female" ? $0.female : $0.male } ?? []
        if style == "Base" {
            // From scratch: the underwear pieces chosen (or none), barefoot.
            picks += underwear(a, sex: sex, lib: lib)
        } else if let pick = a.outfitItem, let outfit = lib.items.first(where: { $0.slot == "outfit" && ($0.name == pick || $0.id == pick) }) {
            // a dress / gown / suit picked by name
            picks.append(outfit)
        } else if let pick = a.outfitItem, let skirt = lib.items.first(where: { $0.slot == "bottom" && ($0.name == pick || $0.id == pick) }) {
            // a skirt picked by name (Dress / suit list): worn with a top from the style
            let avoid = ["tucked", "crop", "camisole", "tank", "tube", "bodice", "halter", "keyhole"]
            picks.append(best(lib, slot: "top", sex: sex, want: ["shirt", "tee", "t-shirt", "blouse"], avoid: avoid))
            picks.append(skirt)
        } else if let outfit = named(lib, slot: "outfit", outfitNames) {
            picks.append(outfit)
        } else {
            let avoid = ["tucked", "crop", "camisole", "tank", "tube", "bodice", "halter", "keyhole"]
            picks.append(best(lib, slot: "top", sex: sex, want: ["shirt", "tee", "t-shirt", "polo"], avoid: avoid))
            picks.append(best(lib, slot: "bottom", sex: sex, want: ["pants", "jean", "trouser", "cargo"], avoid: ["short", "harem", "jacket", "elv jeans"]))
        }
        let shoeNames = shoesByStyle[style].map { sex == "female" ? $0.female : $0.male } ?? []
        if style != "Base" { picks.append(named(lib, slot: "shoes", shoeNames)
            ?? best(lib, slot: "shoes", sex: sex, want: ["shoes0"], avoid: ["hero", "gogo", "overknee", "botas", "leatherboots", "stiletto"])) }
        for (slot, choice) in [("facialhair", a.facialHair), ("nails", a.nails)] {
            if let c = choice, c != "None", !c.isEmpty { picks.append(lib.items.first { $0.slot == slot && ($0.name == c || $0.id == c) }) }
        }
        if let c = a.socks, c != "None", !c.isEmpty {
            let pool = lib.items.filter { $0.slot == "socks" }
            picks.append(pool.first(where: { $0.name == c || $0.id == c })
                ?? pool.first(where: { $0.name.lowercased().contains(c.lowercased()) }))
        }
        // Hair: only DMX Studio's new card hairstyles (built in prepare, HairCards.swift); no library hair assets.
        switch a.accessory ?? "None" {
        case "Baseball Cap": picks.append(lib.items.first(where: { $0.id == "dmx_baseball_cap" }))
        case "Baseball Cap (backwards)": picks.append(lib.items.first(where: { $0.id == "dmx_baseball_cap_backwards" }))
        case "Glasses": picks.append(best(lib, slot: "glasses", sex: sex, want: ["glasses", "round", "classic"], avoid: ["sun", "goggle", "visor"]))
        case "Wings": picks.append(best(lib, slot: "wings", sex: sex, want: ["wing", "fairy", "butterfly", "angel"]))
        default: break
        }
        picks.append(best(lib, slot: "eyes", sex: sex, want: ["highpoly"]))
        // eyebrows / eyelashes: the chosen shape (26 brow shapes, 9 lash sets in the library), else the defaults
        func chosen(_ slot: String, _ c: String?) -> MHItem? {
            guard let c, !c.isEmpty else { return nil }
            return lib.items.first { $0.slot == slot && ($0.name == c || $0.id == c) }
        }
        // default brows: a defined arch for women, full natural for men (the old default was the faintest of all)
        let browDefault = sex == "female" ? ["Mind Eyebrows 09", "eyebrow003"] : ["Mind Eyebrows 08", "eyebrow009"]
        picks.append(chosen("eyebrows", a.eyebrows) ?? named(lib, slot: "eyebrows", browDefault) ?? named(lib, slot: "eyebrows", ["eyebrow001"]) ?? best(lib, slot: "eyebrows", sex: sex, want: ["eyebrow"]))
        picks.append(chosen("eyelashes", a.eyelashes) ?? named(lib, slot: "eyelashes", ["Eyelashes01"]) ?? best(lib, slot: "eyelashes", sex: sex, want: ["eyelash"]))
        return picks.compactMap { $0 }
    }

    static func hair(_ style: PerformerHair, sex: String, lib: MHLibrary) -> MHItem? {
        let want: [String]
        switch style {
        case .bald: return nil
        case .shaved: want = ["short04", "short", "buzz"]
        case .short: want = ["short", "crop", "buzz"]
        case .long: want = ["long"]
        case .swept: want = sex == "female" ? ["bob01", "bob", "swept"] : ["short messy", "messy", "swept"]
        case .spiked: want = ["shaggy", "spik", "punk", "messy"]
        case .ponytail: want = ["ponytail01", "ponytail", "bun"]
        case .curly: want = ["afro01", "afro", "curl"]
        }
        let avoid: [String] = style == .long || style == .ponytail ? ["short"] : (style == .short || style == .shaved ? ["long"] : [])
        return best(lib, slot: "hair", sex: sex, want: want, avoid: avoid + ["green", "anime", "jungle", "strawberry", "headband"], mismatch: 1)
    }

    // MARK: geometry helpers

    struct Mesh {
        var positions: [SIMD3<Float>]
        var uvs: [Float]
        var triangles: [UInt32]
        var influences: [(bones: SIMD4<UInt32>, weights: SIMD4<Float>)]
        /// Optional per-vertex RGBA (the scalp cap's alpha fades out toward its edge)
        var colors: [Float]? = nil
    }

    static func normals(_ p: [SIMD3<Float>], _ tris: [UInt32]) -> [SIMD3<Float>] {
        // Smooth across UV seams: accumulate face normals per welded position.
        var key: [SIMD3<Int32>: Int] = [:]
        var slot = [Int](repeating: 0, count: p.count)
        var sums: [SIMD3<Float>] = []
        for (i, v) in p.enumerated() {
            let k = SIMD3<Int32>(Int32((v.x * 20000).rounded()), Int32((v.y * 20000).rounded()), Int32((v.z * 20000).rounded()))
            if let s = key[k] { slot[i] = s } else { key[k] = sums.count; slot[i] = sums.count; sums.append(.zero) }
        }
        var t = 0
        while t + 2 < tris.count {
            let a = Int(tris[t]), b = Int(tris[t + 1]), c = Int(tris[t + 2])
            t += 3
            guard a < p.count, b < p.count, c < p.count else { continue }
            let n = cross(p[b] - p[a], p[c] - p[a])
            sums[slot[a]] += n; sums[slot[b]] += n; sums[slot[c]] += n
        }
        return slot.map { s in
            let n = sums[s]
            let l = length(n)
            return l > 1e-12 ? n / l : SIMD3(0, 1, 0)
        }
    }

    static func geometry(_ m: Mesh) -> SCNGeometry {
        let n = normals(m.positions, m.triangles)
        var flat: [Float] = []; flat.reserveCapacity(m.positions.count * 3)
        var nflat: [Float] = []; nflat.reserveCapacity(m.positions.count * 3)
        for (p, q) in zip(m.positions, n) { flat += [p.x, p.y, p.z]; nflat += [q.x, q.y, q.z] }
        var uv: [Float] = []; uv.reserveCapacity(m.uvs.count)
        var i = 0
        while i + 1 < m.uvs.count { uv += [m.uvs[i], 1 - m.uvs[i + 1]]; i += 2 }
        let count = m.positions.count
        func source(_ a: [Float], _ semantic: SCNGeometrySource.Semantic, _ comps: Int) -> SCNGeometrySource {
            let data = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: data, semantic: semantic, vectorCount: count, usesFloatComponents: true,
                                     componentsPerVector: comps, bytesPerComponent: 4, dataOffset: 0, dataStride: comps * 4)
        }
        let element = SCNGeometryElement(data: m.triangles.withUnsafeBufferPointer { Data(buffer: $0) },
                                         primitiveType: .triangles, primitiveCount: m.triangles.count / 3, bytesPerIndex: 4)
        var sources = [source(flat, .vertex, 3), source(nflat, .normal, 3), source(uv, .texcoord, 2)]
        if let c = m.colors, c.count == count * 4 { sources.append(source(c, .color, 4)) }
        return SCNGeometry(sources: sources, elements: [element])
    }

    /// Geometry and skin binding of one mesh, independent of materials and bone nodes (cached).
    struct Part {
        let name: String
        let item: MHItem?
        let geometry: SCNGeometry
        let bones: [Int]
        let indices: SCNGeometrySource
        let weights: SCNGeometrySource
        /// Pose correctives (docs/clothing-motion-reference.md): whole-mesh targets with the joint that drives
        /// each — "hem.L/R" (knee bend), "shirt.L/R" (arm raised), "cuff.L/R" (elbow bend).
        var morphs: [(kind: String, geometry: SCNGeometry)] = []
    }

    static func part(_ m: Mesh, name: String, item: MHItem?) -> Part {
        let geo = geometry(m)
        var used: [UInt32: UInt16] = [:]
        var order: [Int] = []
        var idx: [UInt16] = []; idx.reserveCapacity(m.influences.count * 4)
        var wts: [Float] = []; wts.reserveCapacity(m.influences.count * 4)
        for inf in m.influences {
            for k in 0..<4 {
                let b = inf.bones[k]
                let w = inf.weights[k]
                var local: UInt16 = 0
                if w > 0 {
                    if let u = used[b] { local = u } else {
                        local = UInt16(order.count); used[b] = local; order.append(Int(b))
                    }
                }
                idx.append(local); wts.append(w)
            }
        }
        if order.isEmpty { order = [0] }
        let count = m.influences.count
        let wSource = SCNGeometrySource(data: wts.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneWeights,
                                        vectorCount: count, usesFloatComponents: true, componentsPerVector: 4,
                                        bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
        let iSource = SCNGeometrySource(data: idx.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneIndices,
                                        vectorCount: count, usesFloatComponents: false, componentsPerVector: 4,
                                        bytesPerComponent: 2, dataOffset: 0, dataStride: 8)
        return Part(name: name, item: item, geometry: geo, bones: order, indices: iSource, weights: wSource)
    }

    /// Skinned node bound to the shared skeleton; only the bones this mesh uses are passed.
    static func skinned(_ p: Part, material: SCNMaterial, boneNodes: [SCNNode], inverseBind: [NSValue], skeleton: SCNNode) -> SCNNode {
        // Shallow copy: shares vertex data with the cache, owns its materials.
        let geo = (p.geometry.copy() as? SCNGeometry) ?? p.geometry
        geo.materials = [material]
        let node = SCNNode(geometry: geo)
        node.name = p.name
        let skinner = SCNSkinner(baseGeometry: geo, bones: p.bones.map { boneNodes[$0] },
                                 boneInverseBindTransforms: p.bones.map { inverseBind[$0] },
                                 boneWeights: p.weights, boneIndices: p.indices)
        skinner.skeleton = skeleton
        if !p.morphs.isEmpty {
            let morpher = SCNMorpher()
            morpher.targets = p.morphs.map(\.geometry)
            morpher.calculationMode = .normalized     // each target is a whole mesh (additive would add it on top)
            node.morpher = morpher
        }
        node.skinner = skinner
        return node
    }

    /// Everything that depends on body shape, clothing and hair; colors and pose are applied per node.
    final class Prepared {
        let parts: [Part]
        let heads: [SIMD3<Float>]
        let tails: [SIMD3<Float>]
        let female: Float
        var neck: (center: SIMD3<Float>, radius: Float) = (.zero, 0.055)
        /// Neck surface distance from `neck.center` in 48 directions around it (a choker hugs this shape).
        var neckProfile: [Float] = []
        /// Rolled trouser cuffs: per leg, the new hem height, leg centre and outline (24 directions), fold height.
        var cuffs: [(side: Int, y: Float, center: SIMD2<Float>, profile: [Float], fold: Float, thick: Float, uv: SIMD2<Float>)] = []
        /// Scalp ring at the hat wearing line (HeadwearFitter).
        var headFit: HeadFit? = nil
        /// Widest clothing (and body) per 2 cm height band, per side [left x > 0, right]: where a resting hand must
        /// stay outside of (a ball gown's skirt is much wider than skinny jeans).
        var clothWidth: [[Float]] = [[], []]
        /// Outfit fit conflicts to show in Character Studio (choice kept, never silently changed).
        var fitWarnings: [String] = []
        static let bandHeight: Float = 0.02
        init(parts: [Part], heads: [SIMD3<Float>], tails: [SIMD3<Float>], female: Float) {
            self.parts = parts; self.heads = heads; self.tails = tails; self.female = female
        }
    }
    private static var cache: [String: Prepared] = [:]
    private static var cacheOrder: [String] = []
    private static let cacheLock = NSLock()

    /// Fit warnings for an appearance that has been built (empty until then).
    static func fitWarnings(_ a: PerformerAppearance) -> [String] {
        let key = cacheKey(a)
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[key]?.fitWarnings ?? []
    }

    static func cacheKey(_ a: PerformerAppearance) -> String {
        let body = a.body.map { "\($0.heightCm)/\($0.weightKg ?? 0)" } ?? "-"
        var hairParts: [String] = [a.hairline ?? "", a.hairTexture ?? "", a.hairColorStyle ?? ""]
        hairParts += [a.hairCaliber, a.hairDensity, a.hairGrey, a.templeRecession, a.napeHeight, a.sideburns, a.napeUndercut, a.napeWisps].map { $0.map { String($0) } ?? "-" }
        let hairKey = hairParts.joined(separator: ",")
        return [a.bodyStyle ?? "", String(format: "%.3f", a.height), String(format: "%.3f", a.build), body,
                a.clothingStyle ?? "", a.hair.rawValue, a.accessory ?? "", a.chokerCharm ?? "", a.facialHair ?? "", a.hairItem ?? "", hairKey, a.nails ?? "", a.outfitItem ?? "", a.skinTexture ?? "", a.eyebrows ?? "", a.eyelashes ?? "", overrideItems.joined(separator: ","), a.trouserHem ?? "", String(hairDetailFactor), String(GraphicsSettingsStore.shared.effective.hairFibers),
                a.underwearBottom ?? "", a.underwearTop ?? "", a.socks ?? "", a.sockLayer ?? "", a.trouserCuff ?? "",
                (a.items ?? []).joined(separator: ","),
                (a.shapeSliders ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: ","),
                a.bodyShape ?? "", (a.realisticDetails ?? true) ? "d" : "", (a.elfEars ?? false) ? "elf" + (a.elfEarStyle ?? "") : "", a.hairFlowers ?? "", (a.dressFlowers ?? false) ? "dfl" : "",
                (a.ancestry ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: ",")].joined(separator: "|")
    }

    // MARK: materials

    static let skinTones: [(ancestry: String, tint: CGFloat)] = [
        ("caucasian", 1.0), ("caucasian", 0.9), ("asian", 1.0), ("asian", 0.84), ("african", 1.0), ("african", 0.78)]
    /// Skin tone swatches, light to deep. Monk Skin Tone Scale by Dr. Ellis Monk with Google (CC BY 4.0);
    /// the wider set was sampled from skin-matched portrait backgrounds (colour values only). See docs/skin-tones.md.
    static let monkTones: [String] = ["#F6EDE4", "#F3E7DB", "#F7EAD0", "#EADABA", "#D7BD96", "#A07E56", "#825C43", "#604134", "#3A312A", "#292420"]
    static let moreTones: [String] = ["#ECD2BB", "#E7C0AF", "#F0BDA2", "#E8BD9B", "#F3B7A1", "#F6B4A4", "#DEB7B0", "#E3B0AD", "#D6A78D", "#DBA579", "#DA9D76", "#D29B7D", "#D09B86", "#DA947A", "#DF8D95", "#D29375", "#DA8860", "#BF8967", "#BC7752", "#B86C3A", "#AC6E4B", "#AA6134", "#A85F3F", "#9A5F43", "#905336", "#954C25", "#934B32", "#854B37", "#8A411E", "#603B33", "#5E3424", "#50352A", "#532E1D", "#372823"]

    /// Iris colours, light blue to near black (packaging/character-reference/eye-colors.json).
    static let eyeColors: [(name: String, hex: String)] = [
        ("Ice blue", "#B6CDDC"),
        ("Light blue", "#88ABC2"),
        ("Blue", "#6C97C2"),
        ("Deep blue", "#5583AD"),
        ("Slate blue", "#667C94"),
        ("Grey-blue", "#91B5B8"),
        ("Blue-green", "#809896"),
        ("Steel", "#5E7477"),
        ("Grey", "#898988"),
        ("Dark grey", "#6B7377"),
        ("Teal", "#59767A"),
        ("Green-grey", "#7A8570"),
        ("Sage", "#7E8474"),
        ("Dark green", "#525B4F"),
        ("Light hazel", "#9C8D6E"),
        ("Hazel gold", "#9D8E62"),
        ("Hazel", "#827A54"),
        ("Olive hazel", "#7A6F4F"),
        ("Amber", "#8E6747"),
        ("Light brown", "#8C5E48"),
        ("Honey brown", "#7D644E"),
        ("Brown", "#765B48"),
        ("Chestnut", "#604B37"),
        ("Dark brown", "#503D2B"),
        ("Deep brown", "#423426"),
        ("Near black", "#302A24"),
        ("Fantasy red (optional)", "#B52232")]
    // Natural brown for every new character without an explicit iris selection.
    // Keep saved eyeHex values intact, including intentionally selected fantasy colors.
    static let defaultEyeHex = "#765B48"

    static let outfitColors: [NSColor] = [
        NSColor(white: 0.16, alpha: 1), NSColor(calibratedRed: 0.86, green: 0.16, blue: 0.16, alpha: 1),
        NSColor(calibratedRed: 0.2, green: 0.34, blue: 0.86, alpha: 1), NSColor(white: 0.96, alpha: 1),
        NSColor(calibratedRed: 0.56, green: 0.26, blue: 0.84, alpha: 1), NSColor(calibratedRed: 0.2, green: 0.7, blue: 0.3, alpha: 1),
        NSColor(calibratedRed: 0.98, green: 0.86, blue: 0.52, alpha: 1), NSColor(calibratedRed: 0.97, green: 0.7, blue: 0.8, alpha: 1)]
    static let hairColors: [NSColor] = [
        NSColor(calibratedRed: 0.06, green: 0.05, blue: 0.045, alpha: 1), NSColor(calibratedRed: 0.28, green: 0.15, blue: 0.08, alpha: 1),
        NSColor(calibratedRed: 0.78, green: 0.6, blue: 0.32, alpha: 1), NSColor(calibratedRed: 0.55, green: 0.16, blue: 0.06, alpha: 1),
        NSColor(calibratedRed: 0.12, green: 0.2, blue: 0.62, alpha: 1), NSColor(calibratedRed: 0.72, green: 0.72, blue: 0.74, alpha: 1)]

    static func skinMaterial(_ a: PerformerAppearance, female: Float, lib: MHLibrary) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = "mh_skin"
        m.lightingModel = .physicallyBased
        m.roughness.contents = 0.74            // less sheen: skin read white under the studio key light
        m.metalness.contents = 0.0
        var tone = skinTones[min(max(a.skin, 0), skinTones.count - 1)]
        if let mix = a.ancestry, let top = mix.max(by: { $0.value < $1.value }), top.value > 0 { tone.ancestry = top.key }
        if let t = a.skinTint { tone.tint = CGFloat(min(1.1, max(0.5, t))) }
        if a.ancestry == nil, let hex = a.skinHex, let c = color(hex: hex) {
            // Pick the texture whose own depth is closest, so pores and shading stay natural.
            let lum = 0.3 * c.redComponent + 0.59 * c.greenComponent + 0.11 * c.blueComponent
            tone.ancestry = lum < 0.42 ? "african" : (lum < 0.66 ? "asian" : "caucasian")
        }
        let sex = female >= 0.5 ? "female" : "male"
        // The "caucasian male detailed" texture is a painted sci-fi bodysuit (grey with orange piping), not skin:
        // never use it; a light male skin uses the light asian male texture instead (colour comes from the tone).
        let usable = lib.skins.filter { !$0.texture.lowercased().contains("detailed") && !$0.extra }
        let wantAncestry = (sex == "male" && tone.ancestry == "caucasian") ? "asian" : tone.ancestry
        let chosen = a.skinTexture.flatMap { n in lib.skins.first { $0.name == n } }
        if let c = chosen, c.kind == "fantasy" {
            // fantasy skins (alien, zombie, orc …) keep their own colours: the tone swatch would muddy them
            m.diffuse.contents = lib.tinted(c.texture, r: 0.85, g: 0.85, b: 0.85, neutral: false)
            return m
        }
        let skin = chosen ?? usable.first(where: { $0.sex == sex && $0.ancestry == wantAncestry })
            ?? usable.first(where: { $0.ancestry == tone.ancestry }) ?? usable.first ?? lib.skins.first
        // Slightly below full albedo: skin textures are bright and read white under the studio reflections.
        let level = tone.tint * 0.8
        if let s = skin, let hex = a.skinHex, let want = color(hex: hex), let avg = lib.averageColor(s.texture) {
            // Exact tone: scale each channel so the texture's average lands on the swatch (studio exposure kept at 0.8).
            // Swatches are how skin *looks*; albedo is lower. Light tones get less exposure (they read white under the
            // key light), deep tones keep their warmth (they read grey once the studio's neutral sheen is added).
            var t = SIMD3<Double>(Double(want.redComponent), Double(want.greenComponent), Double(want.blueComponent))
            let lum = 0.3 * t.x + 0.59 * t.y + 0.11 * t.z
            if lum < 0.4 { let boost = 1 + (0.4 - lum) * 1.6; t = SIMD3(repeating: lum) + (t - SIMD3(repeating: lum)) * boost }
            let exposure = 0.78 - 0.24 * max(0, lum - 0.55) / 0.4
            let f = { (w: Double, h: Float) in CGFloat(min(3, max(0, w) / Double(max(h, 0.02)) * exposure)) }
            m.diffuse.contents = lib.tinted(s.texture, r: f(t.x, avg.x), g: f(t.y, avg.y), b: f(t.z, avg.z), neutral: false)
                ?? NSColor(deviceRed: want.redComponent, green: want.greenComponent, blue: want.blueComponent, alpha: 1)
        } else if let s = skin, let img = lib.tinted(s.texture, r: level, g: level, b: level, neutral: false) {
            m.diffuse.contents = img
        } else {
            m.diffuse.contents = NSColor(calibratedRed: 0.8, green: 0.62, blue: 0.5, alpha: 1)
        }
        return m
    }

    static func color(hex: String) -> NSColor? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return NSColor(deviceRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    /// Texture areas painted over per item. Stiletto booties: the zebra-print fold-over lining (black and white
    /// stripes read as a broken band, or a sock, at the boot top) painted the boot's own maroon, a shade darker.
    /// Trouser legs (not a skirt or gown): at shin height, nothing of the garment crosses between the legs.
    /// How far trousers ride up the shin at a full knee bend (slacks show more ankle when you crouch or sit).
    static let hemLift: Float = 0.05
    /// Skin kept under the bottom of a trouser leg, so a raised hem shows leg, not a hole.
    static let hemSkin: Float = 0.075

    /// Morph targets for trousers, left leg then right: the lower leg of the trousers drawn up toward the knee,
    /// most at the hem, nothing at the knee (the fabric gathers rather than sliding off the thigh).
    static func hemLiftTargets(_ mesh: Mesh, heads: [SIMD3<Float>], lib: MHLibrary) -> [SCNGeometry] {
        guard let kl = lib.bones.firstIndex(where: { $0.name == "lowerleg01.L" }) else { return [] }
        let kneeY = heads[kl].y
        var out: [SCNGeometry] = []
        for side in 0..<2 {
            let legs = mesh.positions.filter { ($0.x >= 0 ? 0 : 1) == side }
            guard let hem = legs.map(\.y).min(), kneeY - hem > 0.15 else { return [] }
            var m = mesh
            for i in m.positions.indices {
                let q = m.positions[i]
                guard (q.x >= 0 ? 0 : 1) == side, q.y < kneeY else { continue }
                let f = (kneeY - q.y) / (kneeY - hem)
                m.positions[i].y += hemLift * f * f
            }
            out.append(geometry(m))
        }
        return out
    }

    /// How far an untucked top's hem rises with the arm straight overhead (reference: 3–12 cm).
    static let shirtLift: Float = 0.07
    /// How far a long sleeve's cuff retreats toward the elbow at a 90°+ elbow bend (reference: 0–4 cm).
    static let cuffLift: Float = 0.035

    /// Forearm segment (elbow → wrist) at rest.
    static func forearm(_ side: String, heads: [SIMD3<Float>], lib: MHLibrary) -> (SIMD3<Float>, SIMD3<Float>)? {
        guard let e = lib.bones.firstIndex(where: { $0.name == "lowerarm01.\(side)" }),
              let w = lib.bones.firstIndex(where: { $0.name == "wrist.\(side)" }) else { return nil }
        return (heads[e], heads[w])
    }
    /// Position along the forearm (0 elbow, 1 wrist) and distance from it.
    static func alongForearm(_ q: SIMD3<Float>, _ seg: (SIMD3<Float>, SIMD3<Float>)) -> (t: Float, d: Float) {
        let ax = seg.1 - seg.0, L2 = max(1e-6, simd_length_squared(ax))
        let t = simd_dot(q - seg.0, ax) / L2
        return (t, simd_length(q - (seg.0 + ax * min(1.1, max(0, t)))))
    }

    /// Tops: the lower body of the shirt drawn up on one side (arm raised on that side pulls the fabric up
    /// through the armhole). Strongest at the hem, nothing 16 cm above it; sleeves are left alone.
    static func shirtLiftTargets(_ mesh: Mesh, heads: [SIMD3<Float>], lib: MHLibrary, only: Set<Int>? = nil) -> [SCNGeometry] {
        let use = { (i: Int) in only?.contains(i) ?? true }
        guard let hem = mesh.positions.indices.filter({ use($0) && abs(mesh.positions[$0].x) < 0.22 }).map({ mesh.positions[$0].y }).min() else { return [] }
        var out: [SCNGeometry] = []
        for sx: Float in [1, -1] {
            var m = mesh
            for i in m.positions.indices where use(i) {
                let q = m.positions[i]
                guard abs(q.x) < 0.22, q.y < hem + 0.16 else { continue }
                let g = 1 - (q.y - hem) / 0.16
                let sideW = min(1, max(0, 0.5 + sx * q.x / 0.2))
                m.positions[i].y += shirtLift * g * g * sideW
            }
            out.append(geometry(m))
        }
        return out
    }

    /// One-piece outfits that are a jacket or shirt plus trousers (casual suits, the rock jacket outfit): the
    /// vertices of the separate upper pieces (connected parts that end above the knees), so only those ride up.
    static func upperPieces(_ mesh: Mesh, kneeY: Float) -> Set<Int> {
        var parent = Array(mesh.positions.indices)
        func find(_ x: Int) -> Int { var x = x; while parent[x] != x { parent[x] = parent[parent[x]]; x = parent[x] }; return x }
        var t = 0
        while t + 2 < mesh.triangles.count {
            let a = find(Int(mesh.triangles[t])), b = find(Int(mesh.triangles[t + 1])), c = find(Int(mesh.triangles[t + 2])); t += 3
            parent[b] = a; parent[find(c)] = a
        }
        var low: [Int: Float] = [:], high: [Int: Float] = [:]
        for i in mesh.positions.indices { let r = find(i); low[r] = min(low[r] ?? .greatestFiniteMagnitude, mesh.positions[i].y); high[r] = max(high[r] ?? -.greatestFiniteMagnitude, mesh.positions[i].y) }
        let keep = Set(low.keys.filter { low[$0]! > kneeY + 0.1 && high[$0]! - low[$0]! > 0.3 })
        return Set(mesh.positions.indices.filter { keep.contains(find($0)) })
    }

    /// Long sleeves: the forearm part of the sleeve drawn toward the elbow (most at the cuff).
    static func cuffTargets(_ mesh: Mesh, heads: [SIMD3<Float>], lib: MHLibrary) -> [SCNGeometry] {
        var out: [SCNGeometry] = []
        for side in ["L", "R"] {
            guard let seg = forearm(side, heads: heads, lib: lib) else { return [] }
            let ax = simd_normalize(seg.1 - seg.0)
            var reach: Float = 0
            for q in mesh.positions { let f = alongForearm(q, seg); if f.d < 0.07 && f.t > 0 { reach = max(reach, f.t) } }
            if debugLog { print("MH_SLEEVE", side, String(format: "reach %.2f of the forearm", reach)) }
            guard reach > 0.6 else { return [] }        // short sleeves: nothing to pull back
            var m = mesh
            for i in m.positions.indices {
                let f = alongForearm(m.positions[i], seg)
                guard f.d < 0.07, f.t > 0 else { continue }
                let g = min(1, f.t / reach)
                m.positions[i] -= ax * (cuffLift * g * g)
            }
            out.append(geometry(m))
        }
        return out
    }

    /// Angle (degrees) between a bone segment and straight down; and an elbow's bend.
    static func armRaise(_ side: String, bones: [SCNNode], index: [String: Int]) -> Float {
        guard let u = index["upperarm01.\(side)"], let l = index["lowerarm01.\(side)"] else { return 0 }
        let d = bones[l].presentation.simdWorldPosition - bones[u].presentation.simdWorldPosition
        guard length(d) > 1e-4 else { return 0 }
        return acos(max(-1, min(1, dot(normalize(d), SIMD3(0, -1, 0))))) * 180 / .pi
    }
    static func elbowBend(_ side: String, bones: [SCNNode], index: [String: Int]) -> Float {
        guard let u = index["upperarm01.\(side)"], let l = index["lowerarm01.\(side)"], let w = index["wrist.\(side)"] else { return 0 }
        let a = bones[u].presentation.simdWorldPosition, b = bones[l].presentation.simdWorldPosition, c = bones[w].presentation.simdWorldPosition
        guard length(b - a) > 1e-4, length(c - b) > 1e-4 else { return 0 }
        return acos(max(-1, min(1, dot(normalize(b - a), normalize(c - b))))) * 180 / .pi
    }

    /// Knee bend (degrees) from the posed bones, presentation values when animating.
    static func kneeBend(_ side: String, bones: [SCNNode], index: [String: Int]) -> Float {
        guard let u = index["upperleg01.\(side)"], let l = index["lowerleg01.\(side)"], let f = index["foot.\(side)"] else { return 0 }
        let a = bones[u].presentation.simdWorldPosition, b = bones[l].presentation.simdWorldPosition, c = bones[f].presentation.simdWorldPosition
        let t = b - a, s = c - b
        guard length(t) > 1e-4, length(s) > 1e-4 else { return 0 }
        return acos(max(-1, min(1, dot(normalize(t), normalize(s))))) * 180 / .pi
    }

    /// Re-weight a skirt or dress below the hips so bending the knees moves it the way that fit would.
    /// Fit is measured, not named: the fabric's width at mid-thigh against the legs' width there.
    ///  - Tight (pencil, bodycon): the fabric stays on the thighs, so each side follows its own thigh and the
    ///    hem rides up the legs as the knees come forward.
    ///  - Flowy (A-line, gowns, full skirts): the fabric hangs from the hips; the front is carried forward
    ///    by the knees (and lifts with them) while the back and sides keep hanging, so it drapes over the legs.
    /// Leg weights are replaced by thigh weights (never the shins), the rest stays on the hips.
    /// Returns the looseness (0 tight … 1 flowy), or nil when the garment doesn't reach below the hips.
    static func skirtDrape(_ mesh: inout Mesh, body: [SIMD3<Float>], k: Float, heads: [SIMD3<Float>], lib: MHLibrary) -> Float? {
        func bone(_ n: String) -> Int? { lib.bones.firstIndex { $0.name == n } }
        guard let hl = bone("upperleg01.L"), let hr = bone("upperleg01.R"), let kl = bone("lowerleg01.L"), let kr = bone("lowerleg01.R"), let root = bone("root") else { return nil }
        let hipY = (heads[hl].y + heads[hr].y) / 2, kneeY = heads[kl].y
        let thigh = hipY - kneeY
        guard thigh > 0.1, let low = mesh.positions.map(\.y).min(), low < hipY - 0.12 else { return nil }
        let cx = (heads[hl].x + heads[hr].x) / 2, cz = (heads[hl].z + heads[hr].z) / 2
        // width at mid-thigh (x span and z span), garment vs. body
        let y0 = hipY - thigh * 0.45
        var gx: Float = 0, gz: Float = 0, bx: Float = 0, bz: Float = 0
        for q in mesh.positions where abs(q.y - y0) < 0.03 { gx = max(gx, abs(q.x - cx)); gz = max(gz, abs(q.z - cz)) }
        for vi in Set(lib.unweld) { let q = body[vi] * k; if abs(q.y - y0) < 0.03 { bx = max(bx, abs(q.x - cx)); bz = max(bz, abs(q.z - cz)) } }
        guard bx > 0, bz > 0, gx > 0 else { return nil }
        let ratio = (gx / bx + gz / bz) / 2
        let loose = min(1, max(0, (ratio - 1.12) / 0.5))
        let legNames = ["upperleg01", "upperleg02", "lowerleg01", "lowerleg02", "foot"]
        var isLeg = Set<UInt32>()
        for n in legNames { for sd in ["L", "R"] { if let b = bone("\(n).\(sd)") { isLeg.insert(UInt32(b)) } } }
        for i in mesh.positions.indices {
            let q = mesh.positions[i]
            guard q.y < hipY + 0.02 else { continue }
            var inf = mesh.influences[i]
            var legW: Float = 0
            for c in 0..<4 where isLeg.contains(inf.bones[c]) { legW += inf.weights[c] }
            // how far down the leg (0 at the hips, 1 at the knee and below)
            let down = min(1, max(0, (hipY - q.y) / thigh))
            let side = min(1, max(0, 0.5 + (q.x - cx) / 0.10))         // 1 = fully the left thigh (+x)
            let front = min(1, max(0, 0.5 + (q.z - cz) / 0.12))        // 1 = front of the skirt
            // share carried by the thighs: tight follows them fully; flowy only at the front, and less of it
            // a fitted skirt sits on the thighs almost from the hip crease (sitting: the lap follows the thighs)
            // (from height alone: layered skirts — a slip under chiffon — must move together, or the inner layer
            // shows through the outer one when the legs bend)
            let tightShare = min(1, down * 3)
            _ = legW
            let flowShare = down * (0.25 + 0.55 * front)
            let t = tightShare * (1 - loose) + flowShare * loose
            // tight fabric belongs to its own leg; flowy fabric is shared between both knees near the middle
            let split = loose > 0 ? side * (1 - loose * 0.5) + 0.5 * loose * 0.5 : side
            // the hips' share keeps the garment's own hip weights (so it sways with the pelvis), or the root
            var hip: [(UInt32, Float)] = []
            for c in 0..<4 where inf.weights[c] > 0 && !isLeg.contains(inf.bones[c]) { hip.append((inf.bones[c], inf.weights[c])) }
            let hipSum = hip.reduce(Float(0)) { $0 + $1.1 }
            if hipSum <= 0 { hip = [(UInt32(root), 1)] }
            let hs = hipSum > 0 ? hipSum : 1
            // Below the knee a long skirt hangs: a quarter on the thigh (swings forward) and three quarters on the
            // shin keeps it near vertical in a squat or when seated, draping from the knees instead of jutting out.
            let sh = q.y < kneeY ? min(0.75, (kneeY - q.y) / 0.1 * 0.75) : 0
            var w = hip.map { ($0.0, $0.1 / hs * (1 - t)) }
                + [(UInt32(hl), t * split * (1 - sh)), (UInt32(hr), t * (1 - split) * (1 - sh)),
                   (UInt32(kl), t * split * sh), (UInt32(kr), t * (1 - split) * sh)]
            w = Array(w.filter { $0.1 > 0.001 }.sorted { $0.1 > $1.1 }.prefix(4))
            let total = w.reduce(Float(0)) { $0 + $1.1 }
            var bones = SIMD4<UInt32>(0, 0, 0, 0), weights = SIMD4<Float>(0, 0, 0, 0)
            for (c, e) in w.enumerated() { bones[c] = e.0; weights[c] = e.1 / total }
            inf.bones = bones; inf.weights = weights
            mesh.influences[i] = inf
        }
        return loose
    }

    static func hasTwoLegs(_ pos: [SIMD3<Float>]) -> Bool {
        guard let low = pos.map(\.y).min() else { return false }
        let shin = pos.filter { $0.y > low + 0.1 && $0.y < low + 0.3 }
        guard shin.count > 20 else { return false }
        return !shin.contains { abs($0.x) < 0.015 }
    }

    /// Cuff styles: how much higher the hem ends, the folded band's height and thickness (metres).
    static let cuffRoll: [String: (raise: Float, fold: Float, thick: Float)] = [
        "None": (0, 0, 0), "Micro cuff": (0.015, 0.012, 0.003), "Single cuff": (0.03, 0.025, 0.004),
        "Double cuff": (0.06, 0.04, 0.005), "High roll": (0.11, 0.05, 0.005)]

    /// Shoes whose model includes a sock (texture area, OBJ uv: u above uMin, v below vMax).
    static let builtInSockUV: [String: (uMin: Float, vMax: Float)] = ["makehuman_system_assets_shoes05": (0.76, 0.17)]

    static let textureFixes: [String: (rect: CGRect, color: (CGFloat, CGFloat, CGFloat))] = [
        "shoes01_booties_stiletto": (CGRect(x: 0.355, y: 0.015, width: 0.63, height: 0.09), (80 / 255, 26 / 255, 26 / 255))]
    /// More areas painted the same colour. Booties: a black hole in the upper's texture island that the top of
    /// the boot back maps to (showed as a black wedge above the heel, behind the leg).
    static let textureFixesMore: [String: [CGRect]] = [
        "shoes01_booties_stiletto": [CGRect(x: 0.545, y: 0.545, width: 0.14, height: 0.18)]]

    /// Scalp cap alpha: 0 from the cap's outline to `clear` inside it, rising to 1 at `width`. The cap is made of the
    /// body's own triangles (about 2 cm), so a hard edge showed as dark sawtooth spikes down the nape, behind the ears and
    /// at the temples (Joseph's renders, Dec 2026). The edge itself is left to the hair's transition cards; the cap only
    /// darkens the scalp well inside the hairline, fading in smoothly.
    static func scalpEdgeFade(_ m: Mesh, width: Float = 0.035, clear: Float = 0.008) -> [Float] {
        // outline: edges used by only one cap triangle (welded by position: the body mesh splits vertices at UV seams)
        func key(_ i: Int) -> SIMD3<Int32> { let p = m.positions[i] * 10000; return SIMD3(Int32(p.x.rounded()), Int32(p.y.rounded()), Int32(p.z.rounded())) }
        struct E: Hashable { let a: SIMD3<Int32>, b: SIMD3<Int32> }
        var count: [E: Int] = [:]
        var t = 0
        while t + 2 < m.triangles.count {
            let v = [Int(m.triangles[t]), Int(m.triangles[t + 1]), Int(m.triangles[t + 2])]; t += 3
            for k in 0..<3 {
                let a = key(v[k]), b = key(v[(k + 1) % 3])
                let e = (a.x, a.y, a.z) < (b.x, b.y, b.z) ? E(a: a, b: b) : E(a: b, b: a)
                count[e, default: 0] += 1
            }
        }
        // the outline's loops: the outer one is the hairline (soft fade); any other is a hole inside the cap (a parting,
        // a gap between roots), which keeps the cap right up to it. (Faded from every edge, a parting a few millimetres
        // wide showed as a bald stripe ~8 cm across, and gaps at the back as bald patches: Joseph's Pop Vocalist.)
        let outline = count.filter { $0.value == 1 }.map { $0.key }
        var parent: [SIMD3<Int32>: SIMD3<Int32>] = [:]
        func find(_ x: SIMD3<Int32>) -> SIMD3<Int32> {
            var r = x; while let p = parent[r], p != r { r = p }
            var y = x; while let p = parent[y], p != r { parent[y] = r; y = p }
            return r
        }
        for e in outline {
            if parent[e.a] == nil { parent[e.a] = e.a }
            if parent[e.b] == nil { parent[e.b] = e.b }
            let ra = find(e.a), rb = find(e.b); if ra != rb { parent[ra] = rb }
        }
        func pt(_ k: SIMD3<Int32>) -> SIMD3<Float> { SIMD3<Float>(Float(k.x), Float(k.y), Float(k.z)) / 10000 }
        var loopLength: [SIMD3<Int32>: Float] = [:]
        for e in outline { loopLength[find(e.a), default: 0] += simd_length(pt(e.a) - pt(e.b)) }
        let outer = loopLength.max { $0.value < $1.value }?.key
        var edgePts: [SIMD3<Float>] = [], holePts: [SIMD3<Float>] = []
        for e in outline {
            let a = pt(e.a), b = pt(e.b)
            for s in 0...4 {
                let q = a + (b - a) * Float(s) / 4      // along the edge, not only its ends
                if find(e.a) == outer { edgePts.append(q) } else { holePts.append(q) }
            }
        }
        // nearest outline point, on a 1 cm grid
        let cell: Float = 0.01
        func gridOf(_ pts: [SIMD3<Float>]) -> [SIMD3<Int32>: [SIMD3<Float>]] {
            var g: [SIMD3<Int32>: [SIMD3<Float>]] = [:]
            for p in pts { g[SIMD3(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down))), default: []].append(p) }
            return g
        }
        let grid = gridOf(edgePts), holeGrid = gridOf(holePts)
        let holeWidth: Float = 0.004
        let reach = Int32((width / cell).rounded(.up)) + 1
        var out = [Float](repeating: 1, count: m.positions.count * 4)
        for i in Set(m.triangles.map(Int.init)) {
            let q = m.positions[i]
            let c = SIMD3<Int32>(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down)))
            var best = width, hole = holeWidth
            for dx in -reach...reach { for dy in -reach...reach { for dz in -reach...reach {
                for p in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { best = min(best, simd_length(p - q)) }
                if abs(dx) <= 1, abs(dy) <= 1, abs(dz) <= 1 { for p in holeGrid[c &+ SIMD3(dx, dy, dz)] ?? [] { hole = min(hole, simd_length(p - q)) } }
            } } }
            let f = max(0, min(1, (best - clear) / (width - clear)))
            let h = hole / holeWidth
            out[i * 4 + 3] = min(f * f * (3 - 2 * f), h * h * (3 - 2 * h))
        }
        return out
    }

    /// Matte hair-coloured scalp, well darker than the strands (roots and shadow under the hair): a lighter tone read as a flat patch.
    static func scalpMaterial(_ hair: MHItem, _ a: PerformerAppearance) -> SCNMaterial {
        let m = SCNMaterial(); m.name = "mh_scalp"; m.lightingModel = .physicallyBased
        let spec = a.tints?[hair.id] ?? a.tints?["hair"]
        let c = spec.flatMap { color(hex: String($0.prefix(7))) }
            ?? (a.hairColorStyle == "Rainbow" ? NSColor(deviceRed: 0.2, green: 0.55, blue: 0.6, alpha: 1) : nil)     // teal, like her roots
            ?? hairColors[min(max(a.hairColor, 0), hairColors.count - 1)].usingColorSpace(.deviceRGB) ?? .black
        // Painted hair cap (game short-cut technique): fine strand streaks in the hair colour, so any gap between
        // strips reads as short hair underneath instead of skin
        m.diffuse.contents = hairCapImage(c)
        m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat
        m.diffuse.contentsTransform = SCNMatrix4MakeScale(18, 18, 1)
        if MHRenderCLI.scalpDebug { m.diffuse.contents = NSColor.red; m.emission.contents = NSColor(deviceRed: 0.6, green: 0, blue: 0, alpha: 1) }
        m.roughness.contents = 0.9; m.metalness.contents = 0.0
        // Soft outline (scalpEdgeFade puts the fade in the vertex alpha, which scales the diffuse alpha), blended: the
        // dithered cut it had before drew black specks past the hairline (the "dark cap" at the nape, ears and forehead
        // in Joseph's renders). Drawn under the hair, not hiding it.
        m.blendMode = .alpha
        m.transparencyMode = .aOne
        m.writesToDepthBuffer = false
        m.shaderModifiers = [.surface: """
            if (_surface.diffuse.a < 0.01) { discard_fragment(); }
            """]
        return m
    }

    /// A small tileable texture of fine hair streaks: mostly the hair colour at half value, thin lighter and darker
    /// strands over it (low contrast, so it reads as dense short hair, not a pattern).
    static func hairCapImage(_ c: NSColor) -> NSImage {
        let n = 128
        var rng = FiberRandom(s: 9)
        var px = [UInt8](repeating: 0, count: n * n * 4)
        var val = [Float](repeating: 0.5, count: n * n)
        for _ in 0..<900 {                                   // short streaks, mostly vertical, wrapping round the tile
            let x0 = rng.next() * Float(n), y0 = rng.next() * Float(n), len = 6 + rng.next() * 14
            // low contrast: a darker, even hair colour (high-contrast streaks read as grey stubble — Joseph)
            let slope = (rng.next() - 0.5) * 0.35, v = 0.42 + rng.next() * 0.14
            for t in 0..<Int(len) {
                let x = (Int(x0 + slope * Float(t)) % n + n) % n, y = (Int(y0) + t) % n
                val[y * n + x] = val[y * n + x] * 0.4 + v * 0.6
            }
        }
        for i in 0..<(n * n) {
            let v = val[i]
            px[i * 4] = UInt8(min(255, c.redComponent * CGFloat(v) * 255))
            px[i * 4 + 1] = UInt8(min(255, c.greenComponent * CGFloat(v) * 255))
            px[i * 4 + 2] = UInt8(min(255, c.blueComponent * CGFloat(v) * 255))
            px[i * 4 + 3] = 255
        }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32)!
        px.withUnsafeBufferPointer { src in memcpy(rep.bitmapData!, src.baseAddress!, n * n * 4) }
        let img = NSImage(size: NSSize(width: n, height: n)); img.addRepresentation(rep)
        return img
    }

    static func itemMaterial(_ item: MHItem, _ a: PerformerAppearance, lib: MHLibrary) -> SCNMaterial {
        if item.id.hasPrefix("dmx_hair_") { return cardHairMaterial(a, item: item) }
        let m = SCNMaterial()
        m.name = "mh_" + item.slot
        m.lightingModel = .physicallyBased
        m.metalness.contents = 0.0
        let hairLike = item.slot == "hair" || item.slot == "eyebrows" || item.slot == "eyelashes" || item.slot == "facialhair"
        m.roughness.contents = item.slot == "eyes" ? 0.15 : (hairLike ? 0.7 : 0.82)
        let tintSpec = a.tints?[item.id] ?? a.tints?[item.slot]
        let keepWhites = tintSpec?.lowercased().contains("keep-white") ?? false
        let exact = tintSpec.flatMap { color(hex: String($0.prefix(7))) }
        if item.slot == "eyes" {
            let c = color(hex: a.eyeHex ?? defaultEyeHex) ?? NSColor(deviceRed: 118.0 / 255, green: 91.0 / 255, blue: 72.0 / 255, alpha: 1)
            if let d = item.diffuse, let img = lib.irisRecolored(d, r: c.redComponent, g: c.greenComponent, b: c.blueComponent) {
                m.diffuse.contents = img
            } else {
                // Never fall through to an uncorrected source texture that may have red irises.
                m.diffuse.contents = c
            }
            if let n = item.normal, let nimg = lib.image(n) { m.normal.contents = nimg; m.normal.intensity = 0.6 }
            return m
        }
        if item.slot != "hair", item.slot != "eyes", let c = exact {
            // Exact colour from a reference photo, at 85 % so it reads true under the studio key light.
            let k: CGFloat = 0.85
            if let d = item.diffuse {
                m.diffuse.contents = (keepWhites ? lib.tintedKeepingWhites(d, r: c.redComponent * k, g: c.greenComponent * k, b: c.blueComponent * k) : nil)
                    ?? lib.tinted(d, r: c.redComponent * k, g: c.greenComponent * k, b: c.blueComponent * k, neutral: true) ?? lib.image(d)
                // A chosen colour must not bring back a painted-over area (booties' zebra lining showed as a black gap).
                if let fix = textureFixes[item.id], let img = m.diffuse.contents, CFGetTypeID(img as CFTypeRef) == CGImage.typeID {
                    let base = img as! CGImage
                    var out = MHLibrary.overpaint(base, rect: fix.rect, r: c.redComponent * k * 0.8, g: c.greenComponent * k * 0.8, b: c.blueComponent * k * 0.8)
                    for r in textureFixesMore[item.id] ?? [] { if let o = out { out = MHLibrary.fillDark(o, rect: r, r: c.redComponent * k, g: c.greenComponent * k, b: c.blueComponent * k) } }
                    if let out { m.diffuse.contents = out }
                }
            } else {
                m.diffuse.contents = NSColor(deviceRed: c.redComponent * k, green: c.greenComponent * k, blue: c.blueComponent * k, alpha: 1)
            }
        } else if item.slot == "hair" || item.slot == "facialhair" || item.slot == "eyebrows", let d = item.diffuse {
            // beards, moustaches and brows take the hair colour (their textures are blond, ginger or light grey: brows
            // showed as white and black speckles). Brows a little darker than the hair, as they grow.
            let c = exact ?? (hairColors[min(max(a.hairColor, 0), hairColors.count - 1)].usingColorSpace(.deviceRGB)) ?? NSColor.black
            let k: CGFloat = item.slot == "eyebrows" ? 0.8 : 1
            if let img = lib.tinted(d, r: c.redComponent * k, g: c.greenComponent * k, b: c.blueComponent * k, neutral: true) {
                m.diffuse.contents = img
            }
        } else if item.slot == "outfit" || item.slot == "dress", let spec = a.tints?["outfit"], let d = item.diffuse, let img = lib.dyed(d, spec: spec) {
            // a dyed dress or outfit (only when a dye is chosen: other outfits keep their own fabric)
            m.diffuse.contents = img
        } else if (item.slot == "top" || item.id.hasPrefix("dmx_")), item.slot != "underwear", let d = item.diffuse {
            // Outfit color: tint the garment's own (usually light) fabric.
            let c = (outfitColors[min(max(a.outfit, 0), outfitColors.count - 1)].usingColorSpace(.deviceRGB)) ?? NSColor.gray
            m.diffuse.contents = lib.tinted(d, r: c.redComponent, g: c.greenComponent, b: c.blueComponent, neutral: false) ?? lib.image(d)
        } else if let d = item.diffuse, let fix = textureFixes[item.id],
                  let img = lib.painted(d, rect: fix.rect, r: fix.color.0, g: fix.color.1, b: fix.color.2) {
            var out: CGImage? = img
            for r in textureFixesMore[item.id] ?? [] { if let o = out { out = MHLibrary.fillDark(o, rect: r, r: fix.color.0 * 1.25, g: fix.color.1 * 1.25, b: fix.color.2 * 1.25) } }
            m.diffuse.contents = out ?? img
        } else if let d = item.diffuse, let img = lib.image(d) {
            m.diffuse.contents = img
        } else {
            m.diffuse.contents = NSColor(white: 0.5, alpha: 1)
        }
        if let n = item.normal, let img = lib.image(n) {
            m.normal.contents = img
            m.normal.intensity = 0.6
        }
        if hairLike {
            // Matte: hair cards seen edge-on catch bright reflections that the hair color can't tint.
            m.lightingModel = .lambert
        }
        // Glasses: the lens is see-through in the texture's alpha but the packs don't mark it transparent, so the
        // clear lens wrote depth and hid the eyes behind it (eyes looked shut / pink behind the frames).
        if hairLike || item.transparent || item.slot == "glasses" {
            m.isDoubleSided = true
            m.transparencyMode = .aOne
            m.blendMode = .alpha
            m.writesToDepthBuffer = true
            m.shaderModifiers = [.fragment: "if (_output.color.a < 0.42) { discard_fragment(); }"]
            if item.slot == "eyebrows" || item.slot == "eyelashes" {
                // Fine brow and lash hairs are mostly thin alpha: a 42 % cut broke them into dots. Keep fainter hairs,
                // blend them over the skin and don't let them hide each other (they lie on the face, drawn after it).
                m.shaderModifiers = [.fragment: "if (_output.color.a < 0.12) { discard_fragment(); }"]
                m.writesToDepthBuffer = false
            }
        }
        // Hair: strand highlights instead of flat matte (HairRealism.swift); the main pass keeps the solid part.
        if item.slot == "hair" { applyHairShading(m, cut: 0.55) }

        return m
    }

    // MARK: build

    /// Items forced by id (tests and contact sheets); they replace the chosen item in the same slot.
    static var overrideItems: [String] = []
    static var debugLog = false
    static var unlit = false

    static func build(_ a: PerformerAppearance) -> SCNNode? {
        guard let lib = MHLibrary.shared else { return nil }
        let key = cacheKey(a)
        cacheLock.lock()
        var prepared = cache[key]
        cacheLock.unlock()
        if prepared == nil {
            prepared = prepare(a, lib: lib)
            if let made = prepared {
                cacheLock.lock()
                cache[key] = made
                cacheOrder.removeAll { $0 == key }
                cacheOrder.append(key)
                while cacheOrder.count > 16 { cache.removeValue(forKey: cacheOrder.removeFirst()) }
                cacheLock.unlock()
            }
        }
        guard let p = prepared else { return nil }
        return assemble(p, a, lib: lib)
    }

    /// Move garment vertices above `above` that sit inside or within 1.5 mm of the skin out to 1.5 mm (only what
    /// would show skin through; 4 mm pushed a suit's shirt out through its jacket), along the
    /// nearest skin vertex's normal. Returns how many moved.
    static func pushOutside(_ mesh: inout Mesh, bodyPos: [SIMD3<Float>], bodyNrm: [SIMD3<Float>], grid: [SIMD3<Int32>: [Int]], above: Float) -> Int {
        var moved = 0
        for i in mesh.positions.indices {
            let p = mesh.positions[i]
            guard p.y > above else { continue }
            let c = SIMD3<Int32>(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down)))
            var best = -1, bd: Float = .greatestFiniteMagnitude
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { let d = simd_length_squared(p - bodyPos[j]); if d < bd { bd = d; best = j } }
            } } }
            guard best >= 0, bd < 0.02 * 0.02 else { continue }
            let n = bodyNrm[best]
            let d = simd_dot(p - bodyPos[best], n)
            if d < 0.0015 && d > -0.02 { mesh.positions[i] = p + n * (0.0015 - d); moved += 1 }
        }
        return moved
    }

    /// Pull garment vertices in the chest band (waist to armpit) that stand off the body by 0.9–12 cm back
    /// to 6 mm above the nearest skin, fading out over the band's top and bottom 3 cm. Returns how many moved.
    static func hugChest(_ mesh: inout Mesh, body: [SIMD3<Float>], k: Float, lo: Float, hi: Float, lib: MHLibrary) -> Int {
        let H = hi - lo
        let y0 = lo + H * 0.61, y1 = lo + H * 0.81, fade: Float = 0.03
        let cell: Float = 0.03
        var grid: [SIMD3<Int32>: [SIMD3<Float>]] = [:]
        for vi in Set(lib.unweld) {
            let q = body[vi] * k
            guard q.y > y0 - 0.1, q.y < y1 + 0.1 else { continue }
            grid[SIMD3(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down))), default: []].append(q)
        }
        var moved = 0
        for i in mesh.positions.indices {
            let p = mesh.positions[i]
            guard p.y > y0, p.y < y1 else { continue }
            let c = SIMD3<Int32>(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down)))
            var best: SIMD3<Float>? = nil, bd: Float = .greatestFiniteMagnitude
            for dx in Int32(-3)...3 { for dy in Int32(-1)...1 { for dz in Int32(-3)...3 {
                for q in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { let d = simd_length_squared(p - q); if d < bd { bd = d; best = q } }
            } } }
            guard let q = best else { continue }
            let d = sqrt(bd)
            guard d > 0.009, d < 0.12 else { continue }
            let w = min(1, min(p.y - y0, y1 - p.y) / fade)
            let target = q + (p - q) / d * 0.006
            mesh.positions[i] = p + (target - p) * w
            moved += 1
        }
        return moved
    }

    static func prepare(_ a: PerformerAppearance, lib: MHLibrary) -> Prepared? {
        let shape = shape(for: a)
        let body = lib.body(targets(shape, lib: lib))

        // Exact height: measure the visible body (sole to crown) and scale uniformly to meters.
        var lo: Float = .greatestFiniteMagnitude, hi: Float = -.greatestFiniteMagnitude
        for vi in lib.unweld { lo = min(lo, body[vi].y); hi = max(hi, body[vi].y) }
        guard hi > lo else { return nil }
        let k = shape.heightMeters / (hi - lo)

        // Joints and skin weights in meters.
        let heads = lib.bones.map { lib.joint($0.head, in: body) * k }
        let tails = lib.bones.map { lib.joint($0.tail, in: body) * k }
        func influence(_ vi: Int) -> (bones: SIMD4<UInt32>, weights: SIMD4<Float>) {
            let o = vi * 4
            return (SIMD4(lib.boneIndex[o], lib.boneIndex[o + 1], lib.boneIndex[o + 2], lib.boneIndex[o + 3]),
                    SIMD4(lib.boneWeight[o], lib.boneWeight[o + 1], lib.boneWeight[o + 2], lib.boneWeight[o + 3]))
        }

        // Garments, hair, eyes … fitted to this body.
        var deleted = Set<Int>()
        var fitted: [(MHItem, Mesh)] = []
        var chosen = wardrobe(a, female: shape.female, lib: lib)
        for id in overrideItems + (a.items ?? []) {
            guard let forced = lib.items.first(where: { $0.id == id })
                ?? lib.items.first(where: { $0.name.lowercased() == id.lowercased() }) else {
                if debugLog { print("MH_LOOK unknown item", id) }
                continue
            }
            let covers: Set<String> = forced.slot == "outfit" ? ["outfit", "top", "bottom"] : (forced.slot == "top" || forced.slot == "bottom" ? [forced.slot, "outfit"] : [forced.slot])
            chosen.removeAll { covers.contains($0.slot) }
            chosen.append(forced)
        }
        // Skin surface for the push-out pass (positions and normals in metres, 2 cm grid).
        let bodyPosK = lib.unweld.map { body[$0] * k }
        let bodyNrmK = normals(bodyPosK, lib.triangles)
        var bodyGrid: [SIMD3<Int32>: [Int]] = [:]
        for (i, q) in bodyPosK.enumerated() {
            bodyGrid[SIMD3(Int32((q.x / 0.02).rounded(.down)), Int32((q.y / 0.02).rounded(.down)), Int32((q.z / 0.02).rounded(.down))), default: []].append(i)
        }
        let neckLine: Float = {
            guard let n = lib.bones.firstIndex(where: { $0.name == "neck01" }) else { return .greatestFiniteMagnitude }
            return heads[n].y - 0.025
        }()
        let ankleY: Float = {
            guard let f = lib.bones.firstIndex(where: { $0.name == "foot.L" }) else { return 0 }
            return heads[f].y
        }()
        let hipLine: Float = {
            guard let l = lib.bones.firstIndex(where: { $0.name == "upperleg01.L" }) else { return .greatestFiniteMagnitude }
            return heads[l].y + 0.04
        }()
        for item in chosen {
            guard let bin = MHBin(url: lib.url(item.file)) else { continue }
            let pos = bin.floats("positions"), uv = bin.floats("uvs"), tris = bin.uints("triangles")
            let bi = bin.uints("bindIndex"), bw = bin.floats("bindWeight"), off = bin.floats("bindOffset")
            let n = pos.count / 3
            guard n > 0, bi.count == n * 3, bw.count == n * 3, off.count == n * 3, uv.count == n * 2 else { continue }
            var scale = SIMD3<Float>(1, 1, 1)
            if let scales = bin.header["scales"] as? [[Any]] {
                for (axis, s) in scales.prefix(3).enumerated() {
                    guard s.count == 3, let i1 = (s[0] as? NSNumber)?.intValue, let i2 = (s[1] as? NSNumber)?.intValue,
                          let ref = (s[2] as? NSNumber)?.floatValue, ref > 0, i1 < body.count, i2 < body.count else { continue }
                    scale[axis] = abs(body[i1][axis] - body[i2][axis]) / ref
                }
            }
            var mesh = Mesh(positions: [], uvs: uv, triangles: tris, influences: [])
            mesh.positions.reserveCapacity(n); mesh.influences.reserveCapacity(n)
            for v in 0..<n {
                var p = SIMD3<Float>(repeating: 0)
                var gBones = [UInt32](repeating: 0, count: 12), gW = [Float](repeating: 0, count: 12), gN = 0
                for j in 0..<3 {
                    let vi = Int(bi[v * 3 + j]); let w = bw[v * 3 + j]
                    guard vi < body.count, w != 0 else { continue }
                    p += w * body[vi]
                    let inf = influence(vi)
                    for q in 0..<4 where inf.weights[q] > 0 {
                        let bone = inf.bones[q], add = inf.weights[q] * abs(w)
                        var found = false
                        for g in 0..<gN where gBones[g] == bone { gW[g] += add; found = true; break }
                        if !found { gBones[gN] = bone; gW[gN] = add; gN += 1 }
                    }
                }
                p += SIMD3(off[v * 3], off[v * 3 + 1], off[v * 3 + 2]) * scale
                mesh.positions.append(p * k)
                let top = (0..<gN).sorted { gW[$0] > gW[$1] }.prefix(4)
                let total = top.reduce(Float(0)) { $0 + gW[$1] }
                var bones = SIMD4<UInt32>(0, 0, 0, 0), weights = SIMD4<Float>(0, 0, 0, 0)
                for (q, g) in top.enumerated() { bones[q] = gBones[g]; weights[q] = total > 0 ? gW[g] / total : 0 }
                if total == 0 { weights[0] = 1 }
                mesh.influences.append((bones, weights))
            }
            // Skirts and dresses: how the fabric follows bent knees depends on the fit (skirtDrape).
            if item.slot == "outfit" || item.slot == "bottom", !hasTwoLegs(mesh.positions) {
                let loose = skirtDrape(&mesh, body: body, k: k, heads: heads, lib: lib)
                if debugLog, let loose { print("MH_DRAPE", item.name, String(format: "looseness %.2f", loose)) }
            }
            // Rolled cuffs (docs/socks-and-pants-reference.md §5): the trouser leg ends higher by the roll, the
            // skin below shows again, and a folded band is added at the new hem (assemble).
            if item.slot == "bottom" || item.slot == "outfit", let roll = cuffRoll[a.trouserCuff ?? "None"], roll.raise > 0, hasTwoLegs(mesh.positions) {
                var low: [Float] = [.greatestFiniteMagnitude, .greatestFiniteMagnitude]
                let bottomY = mesh.positions.map(\.y).min() ?? 0
                for p in mesh.positions where p.y < bottomY + 0.5 { let s = p.x >= 0 ? 0 : 1; low[s] = min(low[s], p.y) }
                let cut = [low[0] + roll.raise, low[1] + roll.raise]
                var kept: [UInt32] = []; var used = Set<Int>()
                var t = 0
                while t + 2 < mesh.triangles.count {
                    let tri = [Int(mesh.triangles[t]), Int(mesh.triangles[t + 1]), Int(mesh.triangles[t + 2])]; t += 3
                    if tri.allSatisfy({ let p = mesh.positions[$0]; return p.y < cut[p.x >= 0 ? 0 : 1] }) { continue }
                    kept += tri.map(UInt32.init); used.formUnion(tri)
                }
                mesh.triangles = kept
                // unused vertices up to the new hem: they no longer hide the leg below it
                for v in mesh.positions.indices where !used.contains(v) {
                    let s = mesh.positions[v].x >= 0 ? 0 : 1
                    mesh.positions[v].y = max(mesh.positions[v].y, cut[s] + 0.001)
                }
                if debugLog { print("MH_CUFF", a.trouserCuff ?? "", "raised the hem by", roll.raise, "on", item.name) }
            }
            // Shoes made with a sock built in (MakeHuman's trainers carry a 23 cm ribbed sock): when socks are
            // chosen, the shoe's own sock goes, so the chosen pair shows instead of being covered by it
            if item.slot == "shoes", let c = a.socks, c != "None", !c.isEmpty, let region = builtInSockUV[item.id] {
                func inRegion(_ v: Int) -> Bool { v * 2 + 1 < mesh.uvs.count && mesh.uvs[v * 2] > region.uMin && mesh.uvs[v * 2 + 1] < region.vMax }
                var kept: [UInt32] = []; var used = Set<Int>()
                var t = 0
                while t + 2 < mesh.triangles.count {
                    let a0 = Int(mesh.triangles[t]), a1 = Int(mesh.triangles[t + 1]), a2 = Int(mesh.triangles[t + 2]); t += 3
                    if inRegion(a0) && inRegion(a1) && inRegion(a2) { continue }
                    kept += [UInt32(a0), UInt32(a1), UInt32(a2)]; used.formUnion([a0, a1, a2])
                }
                mesh.triangles = kept
                // unused vertices to the sole, so the shoe's height measurements ignore the removed sock
                let sole = mesh.positions.map(\.y).min() ?? 0
                for v in mesh.positions.indices where !used.contains(v) { mesh.positions[v].y = sole }
                if debugLog { print("MH_SOCKS removed the sock built into", item.name) }
            }
            // Chest and sides: a garment panel that hangs off the bust (halter and deep-V fronts) left an open gap
            // at the side where the bare body showed in profile. Fabric there is drawn in to lie on the body
            // (as fashion tape would hold it); skirts and anything below the waist keep their drape.
            if item.slot == "outfit" || item.slot == "top", (item.name + " " + item.id).lowercased().contains("halter") {
                let hugged = hugChest(&mesh, body: body, k: k, lo: lo * k, hi: hi * k, lib: lib)
                if debugLog && hugged > 0 { print("MH_HUG", item.name, "drew in", hugged, "vertices at the chest and sides") }
            }
            // Hide skin only where this garment really covers it. MakeHuman's lists are written for its default
            // proportions and can reach past a garment's edge (e.g. above a shoe), which leaves a see-through gap.
            // Straps, collars and bodices: fabric fitted a hair inside the skin (straps on a fuller bust, shoulders)
            // let skin show through in patches. Above the hips, keep every garment vertex at least 1.5 mm outside
            // the skin beneath it.
            if item.slot == "outfit" || item.slot == "top" {
                let pushed = pushOutside(&mesh, bodyPos: bodyPosK, bodyNrm: bodyNrmK, grid: bodyGrid, above: hipLine)
                if debugLog && pushed > 0 { print("MH_PUSH", item.name, "moved", pushed, "vertices outside the skin") }
            }
            let removes = bin.uints("deleteVerts")
            let cell: Float = 0.015
            var occupied = Set<SIMD3<Int32>>()
            occupied.reserveCapacity(mesh.positions.count)
            // only vertices still drawn (a rolled cuff's cut-away hem must not keep hiding the skin)
            for q in Set(mesh.triangles).map({ mesh.positions[Int($0)] }) {
                occupied.insert(SIMD3<Int32>(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down))))
            }
            // and the inside of each triangle: a strap or a halter panel made of large triangles has vertices
            // several cells apart, so skin under the middle of a triangle stayed and showed through the fabric
            if item.slot != "shoes" && removes.count > 0 {
                var t = 0
                while t + 2 < mesh.triangles.count {
                    let p0 = mesh.positions[Int(mesh.triangles[t])], p1 = mesh.positions[Int(mesh.triangles[t + 1])], p2 = mesh.positions[Int(mesh.triangles[t + 2])]
                    t += 3
                    let longest = max(simd_length(p1 - p0), simd_length(p2 - p1), simd_length(p0 - p2))
                    guard longest > cell * 1.5 else { continue }
                    let steps = min(Int((longest / cell).rounded(.up)), 40)
                    for i in 0...steps { for j in 0...(steps - i) {
                        let u = Float(i) / Float(steps), v = Float(j) / Float(steps)
                        let q = p0 + (p1 - p0) * u + (p2 - p0) * v
                        occupied.insert(SIMD3<Int32>(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down))))
                    } }
                }
            }
            // Shoes: hide the foot below the shoe's top edge (the foot inside can sit far from a heel's surface),
            // keep the skin above it. Other garments: hide only skin the garment lies over.
            var rim: Float = -.greatestFiniteMagnitude
            // the shoe's top edge where it is: a boot back or a cuff can sit well above the front, so one
            // height for the whole shoe cut a see-through gap in the leg above the lower parts of the rim
            var rimAt: [SIMD2<Int32>: Float] = [:]
            let rimCell: Float = 0.015
            if item.slot == "shoes" {
                for q in mesh.positions {
                    rim = max(rim, q.y)
                    let c = SIMD2<Int32>(Int32((q.x / rimCell).rounded(.down)), Int32((q.z / rimCell).rounded(.down)))
                    rimAt[c] = max(rimAt[c] ?? -.greatestFiniteMagnitude, q.y)
                }
            }
            var shoeCells: [SIMD3<Int32>: [SIMD3<Float>]] = [:]
            if item.slot == "shoes" {
                for q in mesh.positions { shoeCells[SIMD3(Int32((q.x / 0.01).rounded(.down)), Int32((q.y / 0.01).rounded(.down)), Int32((q.z / 0.01).rounded(.down))), default: []].append(q) }
            }
            /// The shoe surface within 6 mm of this skin point (a tight collar, the heel cup).
            func shoeTouches(_ q: SIMD3<Float>) -> Bool {
                let c = SIMD3<Int32>(Int32((q.x / 0.01).rounded(.down)), Int32((q.y / 0.01).rounded(.down)), Int32((q.z / 0.01).rounded(.down)))
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                    for p in shoeCells[c &+ SIMD3(dx, dy, dz)] ?? [] where simd_length_squared(p - q) < 0.006 * 0.006 { return true }
                } } }
                return false
            }
            // The shoe's outline: per leg, 1 cm height band and 24 directions round the band's centre, how far out the
            // shoe reaches. A tight shaft is a few large polygons with vertices well over 6 mm apart, so skin between
            // them poked through the boot (gogo boots, heel boots) when only nearby vertices hid it.
            let shaftSectors = 24
            var shaftCentre: [SIMD3<Int32>: SIMD3<Float>] = [:], shaftR: [SIMD3<Int32>: Float] = [:]
            func shaftBand(_ q: SIMD3<Float>) -> SIMD2<Int32> { SIMD2(q.x >= 0 ? 0 : 1, Int32((q.y / 0.01).rounded(.down))) }
            func shaftSector(_ q: SIMD3<Float>, _ c: SIMD3<Float>) -> Int32 {
                var ang = atan2(q.z - c.z, q.x - c.x); if ang < 0 { ang += 2 * .pi }
                return Int32(min(shaftSectors - 1, Int(ang / (2 * .pi) * Float(shaftSectors))))
            }
            if item.slot == "shoes" {
                var sum: [SIMD2<Int32>: (SIMD3<Float>, Float)] = [:]
                for q in mesh.positions { let b = shaftBand(q); let o = sum[b] ?? (.zero, 0); sum[b] = (o.0 + q, o.1 + 1) }
                for (b, v) in sum { shaftCentre[SIMD3(b.x, b.y, 0)] = v.0 / v.1 }
                for q in mesh.positions {
                    let b = shaftBand(q)
                    guard let c = shaftCentre[SIMD3(b.x, b.y, 0)] else { continue }
                    let key = SIMD3<Int32>(b.x, b.y, shaftSector(q, c))
                    shaftR[key] = max(shaftR[key] ?? 0, simd_length(SIMD2(q.x - c.x, q.z - c.z)))
                }
            }
            /// The shoe's shaft surrounds this point's leg here and still `above` higher up (inside its outline).
            func shaftContinues(_ q: SIMD3<Float>, above: Float) -> Bool {
                let b = shaftBand(q), up = shaftBand(q + SIMD3(0, above, 0))
                guard let c = shaftCentre[SIMD3(b.x, b.y, 0)], shaftCentre[SIMD3(up.x, up.y, 0)] != nil else { return false }
                // all round the leg (a shoe's toe box or heel at this height is not a shaft)
                var filled = 0
                for k in 0..<Int32(shaftSectors) where shaftR[SIMD3(b.x, b.y, k)] != nil { filled += 1 }
                return filled >= shaftSectors / 3 && simd_length(SIMD2(q.x - c.x, q.z - c.z)) < 0.09
            }
            /// This skin point reaches the shoe's outline (within 6 mm inside it, or out through it).
            func reachesShaft(_ q: SIMD3<Float>) -> Bool {
                let b = shaftBand(q), above = shaftBand(q + SIMD3(0, 0.008, 0))
                // the shaft goes on above this point (not skin just over a dipped top edge)
                guard let c = shaftCentre[SIMD3(b.x, b.y, 0)], shaftCentre[SIMD3(above.x, above.y, 0)] != nil else { return false }
                let sct = shaftSector(q, c), n = Int32(shaftSectors)
                // this direction, or between the nearest measured directions either side: a gogo boot's shaft has only a
                // handful of vertices round it, so most directions have none (skin showed through there)
                var r: Float = shaftR[SIMD3(b.x, b.y, sct)] ?? 0
                if r == 0 {
                    var lo: (Int32, Float)? = nil, hi: (Int32, Float)? = nil
                    for k: Int32 in 1...(n / 2) {
                        if lo == nil, let v = shaftR[SIMD3(b.x, b.y, (sct - k + n) % n)] { lo = (k, v) }
                        if hi == nil, let v = shaftR[SIMD3(b.x, b.y, (sct + k) % n)] { hi = (k, v) }
                    }
                    if let lo, let hi { r = (lo.1 * Float(hi.0) + hi.1 * Float(lo.0)) / Float(lo.0 + hi.0) } else { r = lo?.1 ?? hi?.1 ?? 0 }
                }
                return r > 0 && simd_length(SIMD2(q.x - c.x, q.z - c.z)) > r - 0.006
            }
            func localRim(_ q: SIMD3<Float>) -> Float {
                let c = SIMD2<Int32>(Int32((q.x / rimCell).rounded(.down)), Int32((q.z / rimCell).rounded(.down)))
                // the edge right here when the shoe passes through this spot (a dip at the back of a boot stays a dip),
                // else the nearest edge around it
                if let here = rimAt[c] { return here }
                // (the lowest of them: the highest let a taller part of the rim nearby — a bootie's front or a fold —
                // hide leg above the lower back edge)
                var top: Float = .greatestFiniteMagnitude
                for dx in Int32(-1)...1 { for dz in Int32(-1)...1 { if let y = rimAt[c &+ SIMD2(dx, dz)] { top = min(top, y) } } }
                return top < .greatestFiniteMagnitude ? top : rim
            }
            // trousers: keep the skin just inside the bottom of each leg (the hem rides up when the knees bend)
            var keepBelow: [Float] = [-.greatestFiniteMagnitude, -.greatestFiniteMagnitude]
            if (item.slot == "bottom" || item.slot == "outfit"), hasTwoLegs(mesh.positions) {
                var low: [Float] = [.greatestFiniteMagnitude, .greatestFiniteMagnitude]
                for v in mesh.triangles { let q = mesh.positions[Int(v)]; let sd = q.x >= 0 ? 0 : 1; low[sd] = min(low[sd], q.y) }
                for sd in 0..<2 where low[sd] < .greatestFiniteMagnitude { keepBelow[sd] = low[sd] + hemSkin }
            }
            // Skirts and dresses: the hem's height all the way round. An uneven or asymmetric hem (higher at the back or
            // one side) is much higher in places than its lowest point, and the skin hidden on the 1.5 cm grid below it
            // left stair-stepped holes in the thighs under the fabric. Skin below the hem where it is stays.
            let skirtLike = (item.slot == "outfit" || item.slot == "bottom") && !hasTwoLegs(mesh.positions)
            let hemSectors = 72
            var hemAt = [Float](repeating: .greatestFiniteMagnitude, count: hemSectors)
            let hemCenter = SIMD2<Float>(heads.first?.x ?? 0, heads.first?.z ?? 0)
            func hemSector(_ q: SIMD3<Float>) -> Int {
                var ang = atan2(q.z - hemCenter.y, q.x - hemCenter.x); if ang < 0 { ang += 2 * .pi }
                return min(hemSectors - 1, Int(ang / (2 * .pi) * Float(hemSectors)))
            }
            if skirtLike {
                for v in Set(mesh.triangles) {
                    let q = mesh.positions[Int(v)]
                    guard q.y < hipLine else { continue }
                    let sct = hemSector(q); hemAt[sct] = min(hemAt[sct], q.y)
                }
            }
            /// The hem's height in this direction: the highest of this and the neighbouring sectors (keep skin rather
            /// than open a hole); no fabric that way below the hips -> nothing hidden there.
            func localHem(_ q: SIMD3<Float>) -> Float {
                let sct = hemSector(q)
                var top: Float = -.greatestFiniteMagnitude
                for d in -1...1 { let h = hemAt[(sct + d + hemSectors) % hemSectors]; top = max(top, h == .greatestFiniteMagnitude ? hipLine : h) }
                return top
            }
            // tops: keep the skin just above the hem (raised arms lift it); long sleeves: the wrist end of the forearm
            var shirtKeep: Float = -.greatestFiniteMagnitude
            if item.slot == "top", let hem = mesh.positions.filter({ abs($0.x) < 0.22 }).map(\.y).min() { shirtKeep = hem + 0.08 }
            var cuffKeep: [(seg: (SIMD3<Float>, SIMD3<Float>), from: Float)] = []
            if item.slot == "top" || item.slot == "outfit" {
                for sd in ["L", "R"] {
                    guard let seg = forearm(sd, heads: heads, lib: lib) else { continue }
                    var reach: Float = 0
                    for q in mesh.positions { let f = alongForearm(q, seg); if f.d < 0.07 && f.t > 0 { reach = max(reach, f.t) } }
                    if reach > 0.6 { cuffKeep.append((seg, reach - 0.05 / max(0.05, simd_length(seg.1 - seg.0)))) }
                }
            }
            var garmentCells: [SIMD3<Int32>: [SIMD3<Float>]] = [:]
            if item.slot == "top" || item.slot == "outfit" {
                for v in Set(mesh.triangles) {
                    let p = mesh.positions[Int(v)]
                    guard p.y > neckLine - 0.02 else { continue }
                    garmentCells[SIMD3(Int32((p.x / 0.01).rounded(.down)), Int32((p.y / 0.01).rounded(.down)), Int32((p.z / 0.01).rounded(.down))), default: []].append(p)
                }
            }
            func garmentTouches(_ q: SIMD3<Float>) -> Bool {
                guard item.slot == "top" || item.slot == "outfit" else { return true }
                let c = SIMD3<Int32>(Int32((q.x / 0.01).rounded(.down)), Int32((q.y / 0.01).rounded(.down)), Int32((q.z / 0.01).rounded(.down)))
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                    for p in garmentCells[c &+ SIMD3(dx, dy, dz)] ?? [] where simd_length_squared(p - q) < 0.007 * 0.007 { return true }
                } } }
                return false
            }
            for d in removes {
                let vi = Int(d)
                guard vi < body.count else { continue }
                let q = body[vi] * k
                if q.y < keepBelow[q.x >= 0 ? 0 : 1] { continue }
                if skirtLike, q.y < localHem(q) + 0.006 { continue }
                if q.y < shirtKeep, abs(q.x) < 0.22 { continue }
                if let f = cuffKeep.first(where: { alongForearm(q, $0.seg).d < 0.08 && alongForearm(q, $0.seg).t > $0.from }) { _ = f; continue }
                if item.slot == "shoes" {
                    // the whole foot is inside (toes can't poke through a heel's shape); near the top edge, only
                    // what that part of the edge covers
                    // Just inside the opening (top 5 cm), keep the leg unless the shoe touches it: hiding it there left
                    // the boot or shoe looking empty — you could see into it, as if no ankle or foot were inside.
                    let edge = localRim(q)
                    // Only the leg (above the ankle joint): the foot itself stays hidden under the vamp and toe box,
                    // whose surface can be further than 6 mm from the skin and would let toes show through.
                    // Boots and booties (an opening well above the ankle) only: in low shoes the collar hugs the ankle
                    // and kept skin showed through the top of the shoe.
                    let bootOpening = edge > ankleY + 0.06
                    // inside a boot shaft (or poking out through it) whatever the floor-grid rim says: behind a heel
                    // boot's calf the grid cells hold only the stiletto heel, so the "edge" there was ankle height and
                    // the calf showed through the shaft in square patches
                    if q.y > ankleY + 0.015 && reachesShaft(q) { deleted.insert(vi); continue }
                    // well down a shaft (3 cm of boot above): inside the boot whatever the distance to its surface
                    // (gogo boots' skin showed through faces drawn one-sided from inside)
                    if q.y > ankleY + 0.015 && shaftContinues(q, above: 0.03) { deleted.insert(vi); continue }
                    // The whole shoe's highest point only below the ankle (toes and heel inside): above it, where the
                    // edge here is lower (the back of a bootie, a dipped collar), it cut the leg above the shoe and
                    // left a dark see-through gap between the leg and the shoe's top
                    if q.y < ankleY + 0.015 { if q.y < rim - 0.04 || q.y < edge - 0.008 { deleted.insert(vi) } }
                    else if !bootOpening { if q.y < edge - 0.008 { deleted.insert(vi) } }
                    else if q.y < edge - 0.05 { deleted.insert(vi) }
                    else if q.y < edge - 0.008 && shoeTouches(q) { deleted.insert(vi) }
                    continue
                }
                // Collars: a shirt collar stands off the neck; hiding the neck inside it left a dark empty gap.
                // On the neck keep the skin unless the fabric actually lies on it.
                if q.y > neckLine && !garmentTouches(q) { continue }
                let c = SIMD3<Int32>(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down)))
                var covered = false
                search: for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                    if occupied.contains(c &+ SIMD3(dx, dy, dz)) { covered = true; break search }
                } } }
                if covered { deleted.insert(vi) }
            }
            // Skirts and gowns: the thighs inside a fitted skirt (within 4 cm of the fabric) are hidden too, so a bent
            // or seated leg can't poke through where the skirt lies on it. Loose fabric far from the legs hides nothing.
            if (item.slot == "outfit" || item.slot == "bottom"), !hasTwoLegs(mesh.positions), let hem = mesh.positions.map(\.y).min(), hem < hipLine - 0.1 {
                let band: Float = 0.02, sectors = 24
                var outline: [Int: [Float]] = [:]
                for q in mesh.positions where q.y < hipLine {
                    let b = Int((q.y / band).rounded(.down))
                    var ang = atan2(q.z, q.x); if ang < 0 { ang += 2 * .pi }
                    let sct = min(sectors - 1, Int(ang / (2 * .pi) * Float(sectors)))
                    var row = outline[b] ?? [Float](repeating: 0, count: sectors)
                    row[sct] = max(row[sct], simd_length(SIMD2(q.x, q.z))); outline[b] = row
                }
                var extra = 0
                for vi in Set(lib.unweld) {
                    let q = body[vi] * k
                    guard q.y > hem + 0.02, q.y > localHem(q) + 0.02, q.y < hipLine - 0.03, let row = outline[Int((q.y / band).rounded(.down))] else { continue }
                    var ang = atan2(q.z, q.x); if ang < 0 { ang += 2 * .pi }
                    let sct = min(sectors - 1, Int(ang / (2 * .pi) * Float(sectors)))
                    let r = simd_length(SIMD2(q.x, q.z)), R = row[sct]
                    if R > 0, r < R - 0.003, r > R - 0.04 { if deleted.insert(vi).inserted { extra += 1 } }
                }
                if debugLog { print("MH_SKIRT", item.name, "hid", extra, "thigh vertices under the fabric") }
            }
            if debugLog { print("MH_ITEM", item.slot, item.name, "vertices", n, "hides", removes.count) }
            fitted.append((item, mesh))
        }

        // Visible body, minus the skin hidden under garments.
        var bodyMesh = Mesh(positions: lib.unweld.map { body[$0] * k }, uvs: lib.uvs, triangles: [], influences: lib.unweld.map { influence($0) })
        bodyMesh.triangles.reserveCapacity(lib.triangles.count)
        var t = 0
        while t + 2 < lib.triangles.count {
            let a0 = Int(lib.triangles[t]), a1 = Int(lib.triangles[t + 1]), a2 = Int(lib.triangles[t + 2])
            t += 3
            if deleted.contains(lib.unweld[a0]) || deleted.contains(lib.unweld[a1]) || deleted.contains(lib.unweld[a2]) { continue }
            bodyMesh.triangles += [UInt32(a0), UInt32(a1), UInt32(a2)]
        }

        if debugLog { print("MH_BODY triangles kept", bodyMesh.triangles.count / 3, "of", lib.triangles.count / 3, "height m", shape.heightMeters) }
        // Ground the character: lowest point of body and shoes at y = 0, centered on x/z.
        var floor = Float.greatestFiniteMagnitude
        for p in bodyMesh.positions { floor = min(floor, p.y) }
        for (item, mesh) in fitted where item.slot == "shoes" { for p in mesh.positions { floor = min(floor, p.y) } }
        let pelvis = heads.first ?? .zero
        let shift = SIMD3<Float>(-pelvis.x, -floor, -pelvis.z)
        bodyMesh.positions = bodyMesh.positions.map { $0 + shift }
        for i in fitted.indices { fitted[i].1.positions = fitted[i].1.positions.map { $0 + shift } }
        let boneHeads = heads.map { $0 + shift }
        let boneTails = tails.map { $0 + shift }

        var fitWarnings: [String] = []
        // Trousers and shoes are a style choice (docs: fashion references): trousers tucked into tall boots show the
        // whole boot; trousers over shoes hide the collar. Auto: boots whose shaft reaches mid-calf are tucked.
        var cuffs: [(side: Int, y: Float, center: SIMD2<Float>, profile: [Float], fold: Float, thick: Float, uv: SIMD2<Float>)] = []
        do {
            func dropTriangles(_ i: Int, where hidden: (Int) -> Bool) -> Int {
                let pos = fitted[i].1.positions, tri = fitted[i].1.triangles
                var kept: [UInt32] = []; kept.reserveCapacity(tri.count)
                var t = 0, removed = 0
                while t + 2 < tri.count {
                    let a0 = Int(tri[t]), a1 = Int(tri[t + 1]), a2 = Int(tri[t + 2]); t += 3
                    guard a0 < pos.count, a1 < pos.count, a2 < pos.count else { continue }
                    if [a0, a1, a2].allSatisfy(hidden) { removed += 1; continue }   // only fully covered: edge stays under the outer layer
                    kept += [UInt32(a0), UInt32(a1), UInt32(a2)]
                }
                fitted[i].1.triangles = kept
                return removed
            }
            var hem: [Float] = [.greatestFiniteMagnitude, .greatestFiniteMagnitude]     // left (x > 0), right
            // from the drawn triangles: a rolled cuff has already cut the leg shorter (its vertices remain)
            for (item, mesh) in fitted where item.slot == "bottom" || item.slot == "outfit" {
                for v in mesh.triangles { let p = mesh.positions[Int(v)]; if p.y < 0.45 { let s = p.x >= 0 ? 0 : 1; hem[s] = min(hem[s], p.y) } }
            }
            // the shoes' top edge where it is (heel collar high, vamp and tongue low), 1.5 cm cells
            var shoeEdge: [SIMD2<Int32>: Float] = [:]
            for (item, mesh) in fitted where item.slot == "shoes" {
                for v in mesh.triangles {
                    let p = mesh.positions[Int(v)]
                    let c = SIMD2<Int32>(Int32((p.x / 0.015).rounded(.down)), Int32((p.z / 0.015).rounded(.down)))
                    shoeEdge[c] = max(shoeEdge[c] ?? -.greatestFiniteMagnitude, p.y)
                }
            }
            func edgeAt(_ p: SIMD3<Float>) -> Float? {
                let c = SIMD2<Int32>(Int32((p.x / 0.015).rounded(.down)), Int32((p.z / 0.015).rounded(.down)))
                if let e = shoeEdge[c] { return e }
                var top: Float? = nil
                for dx in Int32(-1)...1 { for dz in Int32(-1)...1 { if let e = shoeEdge[c &+ SIMD2(dx, dz)] { top = max(top ?? e, e) } } }
                return top
            }
            var shoeTop: [Float] = [0, 0]
            for (item, mesh) in fitted where item.slot == "shoes" {
                for p in mesh.positions { let s = p.x >= 0 ? 0 : 1; shoeTop[s] = max(shoeTop[s], p.y) }
            }
            // cuff bands: the leg outline just above the (raised) hem
            if let roll = cuffRoll[a.trouserCuff ?? "None"], roll.raise > 0 {
                for (item, mesh) in fitted where (item.slot == "bottom" || item.slot == "outfit") && hasTwoLegs(mesh.positions) {
                    for side in 0..<2 where hem[side] < .greatestFiniteMagnitude {
                        let ringIdx = mesh.positions.indices.filter { let p = mesh.positions[$0]; return (p.x >= 0 ? 0 : 1) == side && p.y >= hem[side] && p.y < hem[side] + 0.03 }
                        let ring = ringIdx.map { mesh.positions[$0] }
                        guard ring.count > 6 else { continue }
                        // the fabric right at the hem (the band shows that part of the texture, not the whole atlas)
                        var uvSum = SIMD2<Float>(0, 0), uvN: Float = 0
                        for v in ringIdx where v * 2 + 1 < mesh.uvs.count { uvSum += SIMD2(mesh.uvs[v * 2], mesh.uvs[v * 2 + 1]); uvN += 1 }
                        let uvc = uvN > 0 ? uvSum / uvN : SIMD2<Float>(0.5, 0.5)
                        let c = ring.reduce(SIMD2<Float>(0, 0)) { $0 + SIMD2($1.x, $1.z) } / Float(ring.count)
                        var prof = [Float](repeating: 0, count: 24)
                        for p in ring {
                            var ang = atan2(p.z - c.y, p.x - c.x); if ang < 0 { ang += 2 * .pi }
                            let k = min(23, Int(ang / (2 * .pi) * 24))
                            prof[k] = max(prof[k], simd_length(SIMD2(p.x, p.z) - c))
                        }
                        let mean = prof.filter { $0 > 0 }.reduce(0, +) / Float(max(1, prof.filter { $0 > 0 }.count))
                        prof = prof.map { $0 > 0 ? $0 : mean }
                        prof = (0..<24).map { k in (prof[(k + 23) % 24] + 2 * prof[k] + prof[(k + 1) % 24]) / 4 }
                        cuffs.append((side, hem[side], c, prof, roll.fold, roll.thick, uvc))
                    }
                    break
                }
            }
            let covers = hem[0] < shoeTop[0] - 0.01 || hem[1] < shoeTop[1] - 0.01      // trousers reach into the shoes
            let height = Float(a.body.map { $0.heightCm / 100 } ?? a.height)
            let tall = max(shoeTop[0], shoeTop[1]) > height * 0.17                        // shaft at mid-calf or higher
            // Room in the shaft: trousers much wider than the boot opening stay over the boots on Auto.
            func width(_ slots: Set<String>, near y: [Float]) -> Float {
                var lo: [Float] = [.greatestFiniteMagnitude, .greatestFiniteMagnitude], hi: [Float] = [-.greatestFiniteMagnitude, -.greatestFiniteMagnitude]
                for (item, mesh) in fitted where slots.contains(item.slot) {
                    for p in mesh.positions {
                        let s = p.x >= 0 ? 0 : 1
                        guard abs(p.y - (y[s] - 0.03)) < 0.025 else { continue }
                        lo[s] = min(lo[s], p.x); hi[s] = max(hi[s], p.x)
                    }
                }
                let w = (0..<2).map { hi[$0] > lo[$0] ? hi[$0] - lo[$0] : 0 }
                return w.max() ?? 0
            }
            let trouserW = width(["bottom", "outfit"], near: shoeTop), shaftW = width(["shoes"], near: shoeTop)
            // Auto is a fit recommendation, never a gender rule (docs/pants-boots-layering-guide.pdf): the trouser
            // opening goes over the boot if it surrounds the shaft with clearance, otherwise it tucks inside.
            // A manual choice is kept even when the pieces fight it; a warning explains why and offers options.
            let goesOver = shaftW > 0 && trouserW >= shaftW * 1.05
            let mode = a.trouserHem ?? "Auto"
            // only boots with a real shaft can take a tucked trouser: low shoes and trainers always go under the hem
            let tucked = tall && (mode == "Tucked" || (mode == "Auto" && !goesOver))
            if covers && mode == "Over" && !goesOver {
                fitWarnings.append("These trousers are narrower than the boot shaft, so going over means a lot of stretch. Try Tucked into boots, wider trousers or a slimmer boot.")
            }
            if covers && mode == "Tucked" && trouserW > shaftW * 1.3 {
                fitWarnings.append("These trousers are much wider than the boot opening, so a tuck bunches above the rim (a bloused look). For a clean tuck, choose slimmer trousers or a wider-shaft boot.")
            }
            if covers && tucked {
                // Trousers inside the boots: the trouser leg below each boot top is hidden (inside the shaft).
                for i in fitted.indices where fitted[i].0.slot == "bottom" || fitted[i].0.slot == "outfit" {
                    let pos = fitted[i].1.positions
                    let n = dropTriangles(i) { v in let p = pos[v]; return p.y < shoeTop[p.x >= 0 ? 0 : 1] - 0.012 }
                    if debugLog, n > 0 { print("MH_SHOE trousers tucked into boots: hid", n, "triangles of", fitted[i].0.name) }
                }
            } else if covers {
                // Trousers over the shoes: a collar rising above the hem would poke through the leg (jagged patches).
                for i in fitted.indices where fitted[i].0.slot == "shoes" {
                    let pos = fitted[i].1.positions
                    let n = dropTriangles(i) { v in let p = pos[v]; return p.y > hem[p.x >= 0 ? 0 : 1] + 0.004 }
                    if debugLog, n > 0 { print("MH_SHOE under trouser hem: hid", n, "triangles of", fitted[i].0.name) }
                }
            }
            // Socks are the innermost layer: hidden inside the shoes (a sock can poke through a heel or a slim
            // shoe) and under trouser legs; they show between the shoe top and the hem or bare leg.
            // Layer order (docs/socks-and-pants-reference.md §10): normally skin → socks → trousers; "Over" pulls the
            // socks over the trousers or leggings (athletic style), so the trouser leg inside the sock is hidden.
            let hasShoes = fitted.contains { $0.0.slot == "shoes" }
            let socksOver = a.sockLayer == "Over"
            var sockTop: [Float] = [-.greatestFiniteMagnitude, -.greatestFiniteMagnitude]
            for (item, mesh) in fitted where item.slot == "socks" { for p in mesh.positions { let s = p.x >= 0 ? 0 : 1; sockTop[s] = max(sockTop[s], p.y) } }
            if socksOver {
                for i in fitted.indices where fitted[i].0.slot == "bottom" || fitted[i].0.slot == "outfit" {
                    let pos = fitted[i].1.positions
                    let n = dropTriangles(i) { v in let p = pos[v]; return p.y < sockTop[p.x >= 0 ? 0 : 1] - 0.012 }
                    if debugLog, n > 0 { print("MH_SOCKS pulled over the trousers: hid", n, "triangles of", fitted[i].0.name) }
                }
            }
            for i in fitted.indices where fitted[i].0.slot == "socks" {
                let pos = fitted[i].1.positions
                let n = dropTriangles(i) { v in
                    let p = pos[v], s = p.x >= 0 ? 0 : 1
                    // inside the shoe only where the shoe really is above it (at the laces the vamp is low: hiding the
                    // sock up to the heel collar's height left holes there, as the skin under the sock is hidden too)
                    let inShoe = hasShoes && (edgeAt(p).map { p.y < $0 - 0.012 } ?? false)
                    return inShoe || (!socksOver && p.y > hem[s] + 0.004)
                }
                if debugLog, n > 0 { print("MH_SOCKS hidden inside shoes / under trousers:", n, "triangles of", fitted[i].0.name) }
            }
        }

        // Hat wearing ring measured on this head (mid-forehead, just above the ears); hair tucked under a hat.
        var headFit: HeadFit? = nil
        do {
            var bi: [String: Int] = [:]
            for (i, b) in lib.bones.enumerated() { bi[b.name] = i }
            var top: Float = -.greatestFiniteMagnitude
            for p in bodyMesh.positions { top = max(top, p.y) }
            let eyeY: Float
            if let l = bi["eye.L"], let r = bi["eye.R"] { eyeY = (boneHeads[l].y + boneHeads[r].y) / 2 } else { eyeY = top - 0.115 }
            headFit = HeadwearFitter.fit(scalp: bodyMesh.positions, eyeY: eyeY)
            if a.accessory == "Top Hat", var f = headFit {
                let hair = fitted.filter { $0.0.slot == "hair" }.map { $0.1.positions }
                f.hairLayer = HeadwearFitter.hairLayer(hair, fit: f, curly: a.hair == .curly)
                headFit = f
            }
            if debugLog, let f = headFit {
                print("MH_HAT ring", String(format: "%.0f mm, width %.0f mm, length %.0f mm, oval %.2f, US %@, hair under band %.1f mm", f.circumference * 1000,
                                             f.width * 1000, f.length * 1000, f.length / max(f.width, 0.001), f.usSize, f.hairLayer * 1000), f.warning ?? "")
            }
            if a.accessory == "Top Hat", let f = headFit {
                for i in fitted.indices where fitted[i].0.slot == "hair" {
                    HeadwearFitter.tuckHair(&fitted[i].1.positions, fit: f, style: TopHatStyle())
                }
            }
            // Library headwear (caps, fedoras, hoods) and the fitted baseball cap: press hair under the hat's inner surface.
            if let f = headFit {
                let hats = fitted.filter { $0.0.slot == "hat" }.map { $0.1.positions }
                func hide(_ i: Int, _ hidden: Set<Int>) {
                    guard !hidden.isEmpty else { return }
                    let m = fitted[i].1
                    var kept: [UInt32] = []; kept.reserveCapacity(m.triangles.count)
                    var t = 0
                    while t + 2 < m.triangles.count {
                        let a0 = Int(m.triangles[t]), a1 = Int(m.triangles[t + 1]), a2 = Int(m.triangles[t + 2]); t += 3
                        if hidden.contains(a0) && hidden.contains(a1) && hidden.contains(a2) { continue }
                        if hidden.contains(a0) || hidden.contains(a1) || hidden.contains(a2) {
                            // Straddling the band: keep only if most of it is below.
                            let c = [a0, a1, a2].filter { hidden.contains($0) }.count
                            if c >= 2 { continue }
                        }
                        kept += [UInt32(a0), UInt32(a1), UInt32(a2)]
                    }
                    fitted[i].1.triangles = kept
                }
                for hat in hats {
                    for i in fitted.indices where fitted[i].0.slot == "hair" {
                        var pos = fitted[i].1.positions, tri = fitted[i].1.triangles
                        HeadwearFitter.tuckHair(&pos, triangles: &tri, under: hat, fit: f)
                        fitted[i].1.positions = pos; fitted[i].1.triangles = tri
                    }
                }
            }
        }
        // DMX Studio's own card hairstyle, grown on this body's scalp (replaces the library hair)
        var cardShade: [Float] = []
        var cardColor: [SIMD3<Float>] = []
        var cardScalp: [UInt32] = []
        var cardStyleName: String?
        if let style = isCardStyle(a.hairItem) ? a.hairItem : cardStyle(for: a.hair) {
            cardStyleName = style
            var seed: UInt64 = 1469598103934665603
            for b in style.utf8 { seed = (seed ^ UInt64(b)) &* 1099511628211 }
            // the hair rests on what the character wears over the upper body (shirt, dress, jacket), or on skin
            let worn = fitted.filter { ["top", "outfit", "jacket", "coat", "dress"].contains($0.0.slot) }.map { (positions: $0.1.positions, triangles: $0.1.triangles) }
            if let cards = buildCardHair(style, body: bodyMesh, heads: boneHeads, lib: lib, seed: seed, appearance: a, clothes: worn) {
                fitted.append((cardHairItem(style), cards.mesh))
                cardShade = cards.shade
                cardColor = cards.color
                cardScalp = cards.scalp
            }
        }
        // pointed ears: the ears themselves drawn into points, after the hair is grown, so the points come out through
        // it (shaped first, the hair grew over the taller ear and hid a short point)
        if a.elfEars == true, let hb = lib.bones.firstIndex(where: { $0.name == "head" }) {
            MHCharacter.pointEars(&bodyMesh, head: boneHeads[hb], style: a.elfEarStyle ?? "Subtle")
        }
        var parts = [part(bodyMesh, name: "mh_body", item: nil)]
        // elf ear tips and flowers in the hair (our own pieces, on this body and this hairstyle)
        parts += headPieceParts(a, body: bodyMesh, hair: fitted.first(where: { $0.0.slot == "hair" })?.1,
                                outfit: fitted.first(where: { $0.0.slot == "outfit" })?.1, heads: boneHeads, lib: lib)
        for (item, mesh) in fitted {
            var pt = part(mesh, name: "mh_" + item.slot, item: item)
            if item.id.hasPrefix("dmx_hair_") {
                let g0 = withStrandTangents(pt.geometry, cardDirections(mesh))
                var g = g0
                if let hb = lib.bones.firstIndex(where: { $0.name == "head" }) {
                    var src = g0.sources.filter { $0.semantic != .normal } + [bentNormals(mesh, center: boneHeads[hb] + SIMD3(0, 0.085, -0.01))]
                    // darker under-layer and roots (vertex colours multiply the strand texture)
                    if cardColor.count == mesh.positions.count { src = src.filter { $0.semantic != .color } + [cardColorSource(cardColor)] }
                    else if cardShade.count == mesh.positions.count { src = src.filter { $0.semantic != .color } + [cardShadeSource(cardShade)] }
                    g = SCNGeometry(sources: src, elements: (0..<g0.elementCount).map { g0.element(at: $0) })
                }
                pt = replacing(pt, geometry: g)
            } else if item.slot == "hair", let cr = crown(heads: boneHeads, lib: lib) {
                pt = replacing(pt, geometry: withStrandTangents(pt.geometry, strandDirections(mesh, crown: cr)))
            }
            if (item.slot == "bottom" || item.slot == "outfit"), (cuffRoll[a.trouserCuff ?? "None"]?.raise ?? 0) == 0, hasTwoLegs(mesh.positions) {
                pt.morphs += zip(["hem.L", "hem.R"], hemLiftTargets(mesh, heads: boneHeads, lib: lib)).map { ($0, $1) }
            }
            if item.slot == "top" {
                pt.morphs += zip(["shirt.L", "shirt.R"], shirtLiftTargets(mesh, heads: boneHeads, lib: lib)).map { ($0, $1) }
            } else if item.slot == "outfit", hasTwoLegs(mesh.positions), let kn = lib.bones.firstIndex(where: { $0.name == "lowerleg01.L" }) {
                let upper = upperPieces(mesh, kneeY: boneHeads[kn].y)
                if !upper.isEmpty { pt.morphs += zip(["shirt.L", "shirt.R"], shirtLiftTargets(mesh, heads: boneHeads, lib: lib, only: upper)).map { ($0, $1) } }
            }
            if item.slot == "top" || item.slot == "outfit" {
                pt.morphs += zip(["cuff.L", "cuff.R"], cuffTargets(mesh, heads: boneHeads, lib: lib)).map { ($0, $1) }
            }
            if debugLog && !pt.morphs.isEmpty { print("MH_MORPH", item.name, pt.morphs.map(\.kind).joined(separator: ",")) }
            if MHRenderCLI.scalpDebug && item.id.hasPrefix("dmx_hair_") { continue }
            parts.append(pt)
        }
        // Scalp under the hair, coloured like the hair: thin or parted styles (bobs, side parts) showed a pale
        // line of skin through the strands. Body triangles close under the hair, above the forehead and ears.
        if let hairIdx = fitted.firstIndex(where: { $0.0.slot == "hair" }), let hb = lib.bones.firstIndex(where: { $0.name == "head" }) {
            let hair = fitted[hairIdx].1, headY = boneHeads[hb].y, headZ = boneHeads[hb].z, headX = boneHeads[hb].x
            let cell: Float = 0.012
            var near = Set<SIMD3<Int32>>()
            for q in hair.positions where q.y > headY {
                near.insert(SIMD3(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down))))
            }
            var nrm: [SIMD3<Float>: SIMD3<Float>] = [:]
            do {
                let bn = normals(bodyMesh.positions, bodyMesh.triangles)
                for i in Set(bodyMesh.triangles.map(Int.init)) where bodyMesh.positions[i].y > headY { nrm[bodyMesh.positions[i]] = bn[i] }
            }
            func under(_ q: SIMD3<Float>) -> Bool {
                // above the hairline in front (else a dark notch showed at the hairline), behind the ears at the back
                // above the hairline in front, down to just above the ears at the sides (short cuts showed the scalp
                // in a strip above the ear), behind the ears at the back
                guard q.y > headY + (q.z > headZ + 0.03 ? 0.135 : 0.06) || (q.z < headZ - 0.01 && q.y > headY + 0.02) else { return false }
                // never the ears (they stand out from the side of the head below the temples)
                if q.y < headY + 0.085 && abs(q.x - headX) > 0.075 && abs(q.z - headZ) < 0.035 { return false }
                let c = SIMD3<Int32>(Int32((q.x / cell).rounded(.down)), Int32((q.y / cell).rounded(.down)), Int32((q.z / cell).rounded(.down)))
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 where near.contains(c &+ SIMD3(dx, dy, dz)) { return true } } }
                // hair standing further off the head (the sides of short cuts): look outward along the skin normal
                if let n = nrm[q] {
                    var k: Float = 0.004
                    while k < 0.045 {
                        let p = q + n * k
                        if near.contains(SIMD3(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down)))) { return true }
                        k += 0.005
                    }
                }
                return false
            }
            var scalp = bodyMesh; scalp.triangles = []
            if fitted[hairIdx].0.id.hasPrefix("dmx_hair_") {
                scalp.triangles = cardScalp              // card hair: exactly the scalp it grows from (this character's own)
            } else {
                var t = 0
                while t + 2 < bodyMesh.triangles.count {
                    let tri = bodyMesh.triangles[t..<t + 3]; t += 3
                    if tri.allSatisfy({ under(bodyMesh.positions[Int($0)]) }) { scalp.triangles += tri }
                }
            }
            if !scalp.triangles.isEmpty {
                let n = normals(scalp.positions, scalp.triangles)
                for i in Set(scalp.triangles.map(Int.init)) { scalp.positions[i] += n[i] * 0.0002 }   // flat on the skin: short hair lies within a millimetre of it
                // under long card hair the cap stays solid to within ~1.5 cm of the hairline: the 3.5 cm fade (made for
                // short cuts, whose transition cards cover the edge) left skin showing between the long locks at the
                // parting, behind the ears and at the nape (Joseph's Pop Vocalist, v1.0.454)
                let longCards = cardStyleName.map { guideStyles[$0]?.isShort == false } ?? false
                scalp.colors = longCards ? scalpEdgeFade(scalp, width: 0.015, clear: 0.003) : scalpEdgeFade(scalp)
                parts.append(part(scalp, name: "mh_scalp", item: fitted[hairIdx].0))
                if debugLog { print("MH_SCALP triangles", scalp.triangles.count / 3) }
            }
            // Fibres: flyaways over the hair and a fuzzy hairline along the scalp layer's edge (HairRealism.swift).
            if !fitted[hairIdx].0.id.hasPrefix("dmx_hair_"), GraphicsSettingsStore.shared.effective.hairFibers, let cr = crown(heads: boneHeads, lib: lib) {    // card hair has its own flyaways and root cards
                var seed: UInt64 = 1469598103934665603
                for b in fitted[hairIdx].0.id.utf8 { seed = (seed ^ UInt64(b)) &* 1099511628211 }
                let fibers = hairFibers(hair: hair, scalp: scalp.triangles.isEmpty ? nil : scalp, crown: cr, seed: seed)
                if !fibers.triangles.isEmpty {
                    let fp = part(fibers, name: "mh_hairfibers", item: fitted[hairIdx].0)
                    parts.append(replacing(fp, geometry: withStrandTangents(fp.geometry, strandDirections(fibers, crown: cr))))
                    if debugLog { print("MH_FIBERS", fibers.triangles.count / 3, "triangles") }
                }
            }
        }
        let prepared = Prepared(parts: parts, heads: boneHeads, tails: boneTails, female: shape.female)
        prepared.cuffs = cuffs
        prepared.headFit = headFit
        prepared.fitWarnings = fitWarnings
        if debugLog { for w in fitWarnings { print("MH_FIT warning:", w) } }
        do {
            // Clearance for resting hands: outermost garment (or thigh) surface beside the legs, per height band.
            let bands = Int(1.3 / Prepared.bandHeight)
            var w: [[Float]] = [[Float](repeating: 0, count: bands), [Float](repeating: 0, count: bands)]
            func add(_ p: SIMD3<Float>) {
                guard abs(p.z) < 0.16, p.y > 0 else { return }
                let b = Int(p.y / Prepared.bandHeight); guard b < bands else { return }
                let s = p.x >= 0 ? 0 : 1; w[s][b] = max(w[s][b], abs(p.x))
            }
            for (item, mesh) in fitted where ["outfit", "bottom", "top", "underwear"].contains(item.slot) { mesh.positions.forEach(add) }
            prepared.clothWidth = w
        }
        // Neck ring for a choker: about a quarter of the way from the neck base to the head joint. Higher (a
        // third, or up to half when raised over a collar) the ring reached the jaw and cut through it.
        var bi: [String: Int] = [:]
        for (i, b) in lib.bones.enumerated() { bi[b.name] = i }
        if let n = bi["neck01"], let h = bi["head"] {
            var center = boneHeads[n] + (boneHeads[h] - boneHeads[n]) * 0.27
            // A shirt or jacket collar standing up the neck covered the choker: sit it just above the collar
            // (as worn with a suit), but never past 40 % of the way to the head joint (the jaw starts there).
            var collarTop: Float = -1
            for (item, mesh) in fitted where ["outfit", "top"].contains(item.slot) {
                // the front of the collar only (a jacket's back collar stands higher and may cover the clasp)
                for q in mesh.positions where q.y > boneHeads[n].y - 0.02 && q.y < boneHeads[h].y && q.z > center.z + 0.02
                    && abs(q.x - center.x) < 0.035 && length(SIMD2(q.x - center.x, q.z - center.z)) < 0.075 { collarTop = max(collarTop, q.y) }
            }
            if collarTop > center.y - 0.012 {
                let highest = boneHeads[n].y + (boneHeads[h].y - boneHeads[n].y) * 0.4
                center.y = min(highest, collarTop + 0.011)
                if debugLog { print("MH_CHOKER raised above collar to", center.y) }
            }
            // The band is tilted like the neck (front lower than the back, `chokerTilt`), so measure the skin in
            // that tilted plane: a level slice met the jaw and chin in front, and the band ran out to them.
            let ct = cos(chokerTilt), st = sin(chokerTilt)
            func local(_ p: SIMD3<Float>) -> SIMD3<Float> {          // world offset -> band frame (inverse x rotation)
                let d = p - center
                return SIMD3(d.x, d.y * ct + d.z * st, -d.y * st + d.z * ct)
            }
            var samples: [(a: Float, r: Float)] = []
            for p in bodyMesh.positions where abs(p.x - center.x) < 0.09 && abs(p.z - center.z) < 0.11 && abs(p.y - center.y) < 0.03 {
                let q = local(p)
                // the band's whole height (the lace band is 2.5 cm): measured only at its middle, the neck widening below
                // it poked through the band's lower edge as notches at the throat and the nape
                guard abs(q.y) < 0.0145 else { continue }
                var a = atan2(q.z, q.x); if a < 0 { a += 2 * .pi }
                samples.append((a, (q.x * q.x + q.z * q.z).squareRoot()))
            }
            // Neck skin only: the jaw, chin and ears sit well outside the neck's typical radius.
            let radii = samples.map(\.r).sorted()
            let median = radii.isEmpty ? 0.055 : radii[radii.count / 2]
            let neckSamples = samples.filter { $0.r < median * 1.25 }
            prepared.neck = (center, neckSamples.isEmpty ? 0.055 : neckSamples.reduce(0) { $0 + $1.r } / Float(neckSamples.count))
            // The neck isn't round: its outline (furthest neck skin in each of 48 directions), so a choker
            // follows it instead of floating off the sides like a hoop
            let sectors = 48
            var prof = [Float](repeating: 0, count: sectors)
            for s in neckSamples {
                let k = min(sectors - 1, Int(s.a / (2 * .pi) * Float(sectors)))
                prof[k] = max(prof[k], s.r)
            }
            if prof.contains(where: { $0 > 0 }) {
                // fill directions with no skin sample from their neighbours
                for _ in 0..<sectors { for k in 0..<sectors where prof[k] == 0 {
                    let a = prof[(k + sectors - 1) % sectors], b = prof[(k + 1) % sectors]
                    if a > 0 || b > 0 { prof[k] = a > 0 && b > 0 ? (a + b) / 2 : max(a, b) }
                } }
                // smooth (a band can't follow every skin vertex)
                for _ in 0..<2 {
                    prof = (0..<sectors).map { k in (prof[(k + sectors - 1) % sectors] + 2 * prof[k] + prof[(k + 1) % sectors]) / 4 }
                }
                prepared.neckProfile = prof
                if debugLog { print("MH_CHOKER neck radius", median, "front", prof[sectors / 4], "samples", neckSamples.count, "of", samples.count) }
            }
        }
        return prepared
    }

    /// A rolled trouser cuff: a thick band from the hem up `fold`, a little outside the leg outline.
    static func cuffBand(_ profile: [Float], fold: Float, thick: Float, uv uvc: SIMD2<Float> = SIMD2(0.5, 0.5)) -> SCNGeometry {
        let n = 48
        var pos: [SCNVector3] = [], nrm: [SCNVector3] = [], uv: [CGPoint] = [], idx: [UInt32] = []
        func r(_ a: Float) -> Float { neckRadius(profile, a) }
        // outside (bulging a little in the middle, like rolled fabric), then the top lip and the bottom lip
        let rows: [(y: Float, out: Float, ny: Float)] = [(-0.002, 0.6, -0.6), (0, 1, -0.2), (fold * 0.5, 1.15, 0), (fold, 1, 0.3), (fold + 0.002, 0.4, 0.7)]
        for (ri, row) in rows.enumerated() {
            for i in 0...n {
                let a = Float(i) / Float(n) * 2 * .pi
                let d = SIMD2<Float>(cos(a), sin(a))
                let rr = r(a) + thick * row.out
                pos.append(SCNVector3(CGFloat(d.x * rr), CGFloat(row.y), CGFloat(d.y * rr)))
                let nv = simd_normalize(SIMD3<Float>(d.x, row.ny, d.y))
                nrm.append(SCNVector3(CGFloat(nv.x), CGFloat(nv.y), CGFloat(nv.z)))
                // a small patch of the hem's fabric (OBJ v is bottom-up; SceneKit's top-down)
                let u = uvc.x + (Float(i) / Float(n) - 0.5) * 0.06, vv = uvc.y + Float(ri) * 0.004
                uv.append(CGPoint(x: CGFloat(u), y: CGFloat(1 - vv)))
            }
        }
        let w = UInt32(n + 1)
        for ri in 0..<UInt32(rows.count - 1) { for i in 0..<UInt32(n) {
            let a0 = ri * w + i, a1 = a0 + 1, b0 = a0 + w, b1 = b0 + 1
            idx += [a0, a1, b0, b0, a1, b1]
        } }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm), SCNGeometrySource(textureCoordinates: uv)],
                           elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
    }

    /// Choker tilt about x (radians): positive lowers the front of the band (+z) below the back.
    static let chokerTilt: Float = 0.12

    /// Neck outline radius at any angle (linear between the 48 measured directions).
    static func neckRadius(_ profile: [Float], _ angle: Float) -> Float {
        let n = profile.count
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi); if a < 0 { a += 2 * .pi }
        let f = a / (2 * .pi) * Float(n), i = Int(f) % n, t = f - Float(Int(f))
        return profile[i] * (1 - t) + profile[(i + 1) % n] * t
    }

    /// Swept round tube along a path (closed loop).
    static func tube(_ path: [SIMD3<Float>], radius: Float, sides: Int = 6) -> (pos: [SCNVector3], nrm: [SCNVector3], idx: [UInt32]) {
        var pos: [SCNVector3] = [], nrm: [SCNVector3] = [], idx: [UInt32] = []
        let m = path.count
        for i in 0..<m {
            let p = path[i], t = simd_normalize(path[(i + 1) % m] - path[(i + m - 1) % m])
            var u = simd_cross(t, SIMD3<Float>(0, 1, 0)); if simd_length(u) < 1e-4 { u = SIMD3(1, 0, 0) }
            u = simd_normalize(u); let v = simd_cross(u, t)
            for k in 0..<sides {
                let a = Float(k) / Float(sides) * 2 * .pi
                let d = u * cos(a) + v * sin(a)
                let q = p + d * radius
                pos.append(SCNVector3(CGFloat(q.x), CGFloat(q.y), CGFloat(q.z)))
                nrm.append(SCNVector3(CGFloat(d.x), CGFloat(d.y), CGFloat(d.z)))
            }
        }
        for i in 0..<m { for k in 0..<sides {
            let a0 = UInt32(i * sides + k), a1 = UInt32(i * sides + (k + 1) % sides)
            let b0 = UInt32(((i + 1) % m) * sides + k), b1 = UInt32(((i + 1) % m) * sides + (k + 1) % sides)
            idx += [a0, b0, a1, a1, b0, b1]
        } }
        return (pos, nrm, idx)
    }

    /// Stretchy "tattoo" choker: two black nylon strands looping around each other in a chain of little
    /// overlapping circles (a trochoid that rolls around the neck).
    static func tattooChoker(_ profile: [Float]) -> SCNGeometry {
        let loops = 34, steps = loops * 16          // about 34 loops around, like the product photo
        var all: (pos: [SCNVector3], nrm: [SCNVector3], idx: [UInt32]) = ([], [], [])
        for strand in 0..<2 {
            var path: [SIMD3<Float>] = []
            for i in 0..<steps {
                let th = Float(i) / Float(steps) * 2 * .pi
                let phi = th * Float(loops) + Float(strand) * .pi
                let r0 = neckRadius(profile, th) + 0.0035
                let dir = SIMD3<Float>(cos(th), 0, sin(th)), tan = SIMD3<Float>(-sin(th), 0, cos(th))
                // circle of 5 mm in the tangent / vertical plane, pushed a little outward on the front of each loop
                let q = dir * (r0 + 0.0012 * (1 + cos(phi)) + Float(strand) * 0.0006)
                    + tan * (0.0042 * cos(phi)) + SIMD3<Float>(0, 0.0048 * sin(phi), 0)
                path.append(q)
            }
            let t = tube(path, radius: 0.00115, sides: 6)
            let base = UInt32(all.pos.count)
            all.pos += t.pos; all.nrm += t.nrm; all.idx += t.idx.map { $0 + base }
        }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: all.pos), SCNGeometrySource(normals: all.nrm)],
                            elements: [SCNGeometryElement(indices: all.idx, primitiveType: .triangles)])
        let m = SCNMaterial(); m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(white: 0.02, alpha: 1); m.roughness.contents = 0.3; m.metalness.contents = 0.0
        g.materials = [m]
        return g
    }

    /// Lace pattern: scalloped edges and a lattice of diamonds, see-through between the threads.
    static let lacePattern: CGImage? = {
        let w = 128, h = 64
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setStrokeColor(CGColor(red: 0.02, green: 0.02, blue: 0.02, alpha: 1)); ctx.setLineCap(.round)
        // two solid rails
        ctx.setLineWidth(8)
        for y in [CGFloat(15), CGFloat(49)] { ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: CGFloat(w), y: y)) }
        ctx.strokePath()
        // lattice: diagonal threads crossing between the rails (one tile repeats every 32 px)
        ctx.setLineWidth(6)
        for x0i in stride(from: -64, through: 192, by: 16) {
            let x0 = CGFloat(x0i)
            ctx.move(to: CGPoint(x: x0, y: 15)); ctx.addLine(to: CGPoint(x: x0 + 34, y: 49))
            ctx.move(to: CGPoint(x: x0 + 34, y: 15)); ctx.addLine(to: CGPoint(x: x0, y: 49))
        }
        ctx.strokePath()
        // scalloped picot edges
        ctx.setLineWidth(5)
        for x in stride(from: 0, to: w, by: 8) {
            ctx.addArc(center: CGPoint(x: CGFloat(x) + 4, y: 11), radius: 4, startAngle: .pi * 0.05, endAngle: .pi * 0.95, clockwise: true)
            ctx.strokePath()
            ctx.addArc(center: CGPoint(x: CGFloat(x) + 4, y: 53), radius: 4, startAngle: -.pi * 0.05, endAngle: -.pi * 0.95, clockwise: false)
            ctx.strokePath()
        }
        return ctx.makeImage()
    }()

    /// Flat lace choker (about 2.5 cm) following the neck, with a small enamel heart charm at the front.
    static func laceChoker(_ profile: [Float]) -> SCNNode {
        let n = 96, half: Float = 0.0125, gap: Float = 0.0015
        var pos: [SCNVector3] = [], nrm: [SCNVector3] = [], uv: [CGPoint] = [], idx: [UInt32] = []
        let repeats: Float = 12
        for i in 0...n {
            let a = Float(i) / Float(n) * 2 * .pi
            let r = neckRadius(profile, a) + gap
            let d = SIMD3<Float>(cos(a), 0, sin(a))
            for (k, y) in [-half, half].enumerated() {
                let q = d * r + SIMD3<Float>(0, y, 0)
                pos.append(SCNVector3(CGFloat(q.x), CGFloat(q.y), CGFloat(q.z)))
                nrm.append(SCNVector3(CGFloat(d.x), 0, CGFloat(d.z)))
                uv.append(CGPoint(x: CGFloat(Float(i) / Float(n) * repeats), y: CGFloat(k == 0 ? 1 : 0)))
            }
        }
        for i in 0..<UInt32(n) { let a0 = i * 2, a1 = a0 + 1, b0 = a0 + 2, b1 = a0 + 3; idx += [a0, b0, a1, a1, b0, b1] }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm), SCNGeometrySource(textureCoordinates: uv)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial(); m.lightingModel = .physicallyBased
        m.diffuse.contents = lacePattern; m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .clamp
        m.roughness.contents = 0.85; m.isDoubleSided = true
        m.transparencyMode = .aOne; m.blendMode = .alpha; m.writesToDepthBuffer = true
        g.materials = [m]
        let node = SCNNode(geometry: g)
        return node
    }

    /// Thin strand of small pink glass beads `drop` metres below the band, a little looser than the neck.
    static func beadStrand(_ profile: [Float], drop: Float) -> SCNNode {
        let node = SCNNode()
        let bead = SCNSphere(radius: 0.0016); bead.segmentCount = 8
        let m = SCNMaterial(); m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(red: 0.93, green: 0.72, blue: 0.82, alpha: 1); m.roughness.contents = 0.2; m.metalness.contents = 0.1
        bead.materials = [m]
        let count = 110
        for i in 0..<count {
            let a = Float(i) / Float(count) * 2 * .pi
            // hangs lower at the front than at the back
            let sag = 0.006 * max(0, sin(a))
            let r = neckRadius(profile, a) + 0.004 + 0.004 * max(0, sin(a))
            let b = SCNNode(geometry: bead)
            b.position = SCNVector3(CGFloat(cos(a) * r), CGFloat(-drop - sag), CGFloat(sin(a) * r))
            node.addChildNode(b)
        }
        return node
    }

    /// Small charm hanging from the front of a choker: Heart (black enamel, gold rim), Crystal (clear quartz
    /// point in a gold cap) or Gem (round stone in a silver bezel, like on a velvet ribbon).
    static func chokerCharm(_ kind: String) -> SCNNode? {
        let gold = SCNMaterial(); gold.lightingModel = .physicallyBased
        gold.diffuse.contents = NSColor(red: 0.85, green: 0.68, blue: 0.32, alpha: 1); gold.metalness.contents = 1.0; gold.roughness.contents = 0.3
        let silver = SCNMaterial(); silver.lightingModel = .physicallyBased
        silver.diffuse.contents = NSColor(white: 0.8, alpha: 1); silver.metalness.contents = 1.0; silver.roughness.contents = 0.25
        let root = SCNNode()
        let jump = SCNNode(geometry: SCNTorus(ringRadius: 0.0014, pipeRadius: 0.0003))
        jump.eulerAngles.x = .pi / 2
        root.addChildNode(jump)
        switch kind {
        case "Heart":
            jump.geometry?.materials = [gold]
            // drawn in millimetres and scaled down: SceneKit tessellates tiny paths into nothing
            let heart = NSBezierPath()
            heart.move(to: NSPoint(x: 0, y: -5.5))
            heart.curve(to: NSPoint(x: -5.5, y: 1.5), controlPoint1: NSPoint(x: -2.5, y: -3.0), controlPoint2: NSPoint(x: -5.5, y: -1.2))
            heart.curve(to: NSPoint(x: 0, y: 2.5), controlPoint1: NSPoint(x: -5.5, y: 4.5), controlPoint2: NSPoint(x: -1.0, y: 5.0))
            heart.curve(to: NSPoint(x: 5.5, y: 1.5), controlPoint1: NSPoint(x: 1.0, y: 5.0), controlPoint2: NSPoint(x: 5.5, y: 4.5))
            heart.curve(to: NSPoint(x: 0, y: -5.5), controlPoint1: NSPoint(x: 5.5, y: -1.2), controlPoint2: NSPoint(x: 2.5, y: -3.0))
            heart.close(); heart.flatness = 0.2
            let shape = SCNShape(path: heart, extrusionDepth: 1.5)
            shape.chamferRadius = 0.4
            let enamel = SCNMaterial(); enamel.lightingModel = .physicallyBased
            enamel.diffuse.contents = NSColor(white: 0.02, alpha: 1); enamel.roughness.contents = 0.15
            shape.materials = [enamel, enamel, gold, gold, gold]
            let h = SCNNode(geometry: shape); h.scale = SCNVector3(0.001, 0.001, 0.001); h.position = SCNVector3(0, -0.0068, 0)
            root.addChildNode(h)
        case "Crystal":
            jump.geometry?.materials = [gold]
            let quartz = SCNMaterial(); quartz.lightingModel = .physicallyBased
            quartz.diffuse.contents = NSColor(white: 0.95, alpha: 0.55); quartz.roughness.contents = 0.05
            quartz.transparencyMode = .dualLayer; quartz.isDoubleSided = true
            let body = SCNCylinder(radius: 0.0028, height: 0.012); body.radialSegmentCount = 6; body.materials = [quartz]
            let tip = SCNCone(topRadius: 0, bottomRadius: 0.0028, height: 0.0055); tip.radialSegmentCount = 6; tip.materials = [quartz]
            let cap = SCNCylinder(radius: 0.0031, height: 0.003); cap.radialSegmentCount = 6; cap.materials = [gold]
            let c = SCNNode(geometry: cap); c.position = SCNVector3(0, -0.0028, 0)
            let b = SCNNode(geometry: body); b.position = SCNVector3(0, -0.0098, 0)
            let t = SCNNode(geometry: tip); t.eulerAngles.z = .pi; t.position = SCNVector3(0, -0.0183, 0)
            [c, b, t].forEach(root.addChildNode)
        case "Gem":
            jump.geometry?.materials = [silver]
            let bezel = SCNCylinder(radius: 0.0034, height: 0.0016); bezel.materials = [silver]
            let stone = SCNSphere(radius: 0.0027); stone.segmentCount = 16
            let sm = SCNMaterial(); sm.lightingModel = .physicallyBased
            sm.diffuse.contents = NSColor(red: 0.55, green: 0.62, blue: 0.72, alpha: 1); sm.roughness.contents = 0.05; sm.metalness.contents = 0.3
            stone.materials = [sm]
            let bz = SCNNode(geometry: bezel); bz.eulerAngles.x = .pi / 2; bz.position = SCNVector3(0, -0.0048, 0)
            let st = SCNNode(geometry: stone); st.scale = SCNVector3(1, 1, 0.55); st.position = SCNVector3(0, -0.0048, 0.0008)
            [bz, st].forEach(root.addChildNode)
        default: return nil
        }
        return root
    }

    /// A flat velvet-style band (about 1.5 cm tall, 3 mm thick) that follows the neck's own outline.
    static func chokerBand(_ profile: [Float]) -> SCNGeometry {
        let n = profile.count
        let half: Float = 0.0075, gap: Float = 0.0012, thick: Float = 0.003
        var pos: [SCNVector3] = [], nrm: [SCNVector3] = [], idx: [UInt32] = []
        // 4 faces (outside, top, inside, bottom), each a strip of n quads with its own normals for crisp edges
        for face in 0..<4 {
            let base = UInt32(pos.count)
            for i in 0...n {
                let a = Float(i % n) / Float(n) * 2 * .pi
                let d = SIMD2<Float>(cos(a), sin(a))
                let rIn = profile[i % n] + gap, rOut = rIn + thick
                let (r0, y0, r1, y1, normal): (Float, Float, Float, Float, SIMD3<Float>) = {
                    switch face {
                    case 0: return (rOut, -half, rOut, half, SIMD3(d.x, 0, d.y))
                    case 1: return (rOut, half, rIn, half, SIMD3(0, 1, 0))
                    case 2: return (rIn, half, rIn, -half, SIMD3(-d.x, 0, -d.y))
                    default: return (rIn, -half, rOut, -half, SIMD3(0, -1, 0))
                    }
                }()
                pos.append(SCNVector3(CGFloat(d.x * r0), CGFloat(y0), CGFloat(d.y * r0)))
                pos.append(SCNVector3(CGFloat(d.x * r1), CGFloat(y1), CGFloat(d.y * r1)))
                let nv = SCNVector3(CGFloat(normal.x), CGFloat(normal.y), CGFloat(normal.z))
                nrm.append(nv); nrm.append(nv)
            }
            for i in 0..<UInt32(n) {
                let a0 = base + i * 2, a1 = a0 + 1, b0 = a0 + 2, b1 = a0 + 3
                idx += [a0, b0, a1, a1, b0, b1]
            }
        }
        // (winding checked from outside: angle grows toward +z; both sides drawn, so a flip can't hide it)
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pos), SCNGeometrySource(normals: nrm)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        return g
    }

    static func assemble(_ p: Prepared, _ a: PerformerAppearance, lib: MHLibrary) -> SCNNode {
        let boneHeads = p.heads, boneTails = p.tails
        // Skeleton: identity orientations, each bone at its head, so a rotation turns a limb about its joint.
        let rigRoot = SCNNode()
        rigRoot.name = "character_body_for_framing"
        let armature = SCNNode()
        armature.name = "mh_armature"
        rigRoot.addChildNode(armature)
        var boneNodes: [SCNNode] = []
        var inverseBind: [NSValue] = []
        for (i, bone) in lib.bones.enumerated() {
            let node = SCNNode()
            node.name = bone.name
            let parentHead = bone.parent.map { boneHeads[$0] } ?? .zero
            node.simdPosition = boneHeads[i] - parentHead
            if let par = bone.parent { boneNodes[par].addChildNode(node) } else { armature.addChildNode(node) }
            boneNodes.append(node)
            let h = boneHeads[i]
            inverseBind.append(NSValue(scnMatrix4: SCNMatrix4MakeTranslation(CGFloat(-h.x), CGFloat(-h.y), CGFloat(-h.z))))
        }
        for part in p.parts {
            let material = part.name.hasPrefix("mh_headpiece_") ? headPieceMaterial(part.name.replacingOccurrences(of: "_dress", with: ""))
                : part.name.hasPrefix("mh_wings_clear") ? clearWingMaterial(upper: part.name.hasSuffix("upper"))
                : part.name == "mh_scalp" ? scalpMaterial(part.item!, a)
                : part.name == "mh_hairfibers" ? fiberMaterial(part.item!, a)
                : (part.item.map { itemMaterial($0, a, lib: lib) } ?? skinMaterial(a, female: p.female, lib: lib))
            let node = skinned(part, material: material, boneNodes: boneNodes, inverseBind: inverseBind, skeleton: armature)
            if part.name != "mh_scalp", let slot = part.item?.slot, slot == "hair" || slot == "eyebrows" || slot == "eyelashes" || slot == "glasses" { node.renderingOrder = 10 }
            if part.name == "mh_hairfibers" { node.renderingOrder = 12 }
            if part.name == "mh_hair", !unlit, GraphicsSettingsStore.shared.effective.hairSoftEdges {
                // soft strand tips the main pass cut away, blended over it
                let soft = skinned(part, material: hairSoftPass(material, cut: (part.item?.id.hasPrefix("dmx_hair_") ?? false) ? 0.3 : 0.55), boneNodes: boneNodes, inverseBind: inverseBind, skeleton: armature)
                soft.name = "mh_hair_soft"; soft.renderingOrder = 11
                rigRoot.addChildNode(soft)
            }
            if unlit { node.geometry?.materials.forEach { $0.lightingModel = .constant } }
            rigRoot.addChildNode(node)
            // Glasses sit on the face (Joseph: "add a little shadow to glasses … they seem to be sitting funny"): a soft
            // contact shadow of the frame on the skin — the same frame shape pressed onto the face a few millimetres
            // behind it, slightly widened, drawn as a faint dark blend under the glasses.
            if part.item?.slot == "glasses", !unlit, let hb = lib.bones.firstIndex(where: { $0.name == "head" }) {
                let shade = SCNMaterial()
                shade.lightingModel = .constant
                shade.diffuse.contents = NSColor.black
                shade.transparent.contents = material.diffuse.contents      // the frame's own alpha: lenses stay clear
                shade.transparencyMode = .aOne
                shade.transparency = 0.38
                shade.blendMode = .alpha
                shade.writesToDepthBuffer = false
                shade.isDoubleSided = true
                let c = boneHeads[hb] + SIMD3<Float>(0, 0.06, -0.01)
                shade.shaderModifiers = [.geometry: """
                    #pragma arguments
                    float3 headCentre;
                    #pragma body
                    float3 p = _geometry.position.xyz;
                    float3 toHead = normalize(headCentre - p);
                    // onto the skin behind the frame, a touch wider so the shadow edge is soft
                    // the front of the frame is ~1.5 cm off the face: press its shadow back onto the skin (the temples
                    // go behind the skin and simply don't show)
                    _geometry.position.xyz = p + toHead * 0.012 + (p - headCentre) * 0.02;
                    """]
                shade.setValue(NSValue(scnVector3: SCNVector3(c)), forKey: "headCentre")
                let shadow = skinned(part, material: shade, boneNodes: boneNodes, inverseBind: inverseBind, skeleton: armature)
                shadow.name = "mh_glasses_shadow"; shadow.renderingOrder = 9; shadow.castsShadow = false
                rigRoot.addChildNode(shadow)
            }
        }

        var index: [String: Int] = [:]
        for (i, b) in lib.bones.enumerated() { index[b.name] = i }
        // Card hair follows the body: lengths lag, swing and settle as the head and body move.
        if p.parts.contains(where: { $0.name == "mh_hair" && ($0.item?.id.hasPrefix("dmx_hair_") ?? false) }), let hi = index["head"] {
            let hairNodes = rigRoot.childNodes.filter { $0.name == "mh_hair" || $0.name == "mh_hair_soft" }
            HairMotion.attach(hair: hairNodes, head: boneNodes[hi], center: boneHeads[hi] + SIMD3(0, 0.075, -0.01), driver: rigRoot)
        }
        if let style = a.accessory, ["Choker", "Tattoo Choker", "Lace Choker", "Layered Chokers"].contains(style), let n = index["neck01"] {
            let profile = p.neckProfile.isEmpty ? [Float](repeating: p.neck.radius, count: 48) : p.neckProfile
            let node: SCNNode
            var bandHalf: Float = 0.0075
            switch style {
            case "Tattoo Choker": node = SCNNode(geometry: tattooChoker(profile)); bandHalf = 0.0055
            case "Lace Choker": node = laceChoker(profile); bandHalf = 0.0125
            case "Layered Chokers":
                // velvet band plus a thin beaded strand lower on the neck (90s layering)
                let ring = chokerBand(profile)
                let m = SCNMaterial(); m.lightingModel = .physicallyBased
                m.diffuse.contents = NSColor(white: 0.03, alpha: 1); m.roughness.contents = 0.6
                m.isDoubleSided = true
                ring.materials = [m]
                node = SCNNode(geometry: ring)
                node.addChildNode(beadStrand(profile, drop: 0.016))
            default:
                let ring = chokerBand(profile)
                let m = SCNMaterial(); m.lightingModel = .physicallyBased
                m.diffuse.contents = NSColor(white: 0.03, alpha: 1); m.roughness.contents = 0.35; m.metalness.contents = 0.2
                m.isDoubleSided = true
                ring.materials = [m]
                node = SCNNode(geometry: ring)
            }
            node.name = "mh_choker"
            let charm = a.chokerCharm ?? (style == "Lace Choker" ? "Heart" : "None")
            if let c = chokerCharm(charm) {
                // front of the neck is +z
                let r = neckRadius(profile, .pi / 2)
                c.position = SCNVector3(0, CGFloat(-bandHalf - 0.0016), CGFloat(r + 0.0045))
                c.scale = SCNVector3(1.5, 1.5, 1.5)          // charms read at stage distance
                node.addChildNode(c)
            }
            node.simdPosition = p.neck.center - boneHeads[n]     // bone frame = world frame before posing
            // follows the neck's forward lean: the front sits lower than the back (the old -0.12 lifted the front
            // into the chin)
            node.eulerAngles.x = CGFloat(chokerTilt)
            boneNodes[n].addChildNode(node)
        }
        // rolled cuffs: a folded band of the trouser fabric at each hem, on the shin bone
        if !p.cuffs.isEmpty, let trousers = p.parts.compactMap(\.item).first(where: { $0.slot == "bottom" }) ?? p.parts.compactMap(\.item).first(where: { $0.slot == "outfit" }) {
            let mat = itemMaterial(trousers, a, lib: lib)
            mat.isDoubleSided = true
            for cf in p.cuffs {
                guard let b = index[cf.side == 0 ? "lowerleg02.L" : "lowerleg02.R"] ?? index[cf.side == 0 ? "lowerleg01.L" : "lowerleg01.R"] else { continue }
                let g = cuffBand(cf.profile, fold: cf.fold, thick: cf.thick, uv: cf.uv)
                g.materials = [mat]
                let node = SCNNode(geometry: g); node.name = "mh_cuff"
                node.simdPosition = SIMD3(cf.center.x, cf.y, cf.center.y) - boneHeads[b]
                boneNodes[b].addChildNode(node)
            }
        }
        if a.accessory == "Top Hat", let fit = p.headFit, let h = index["head"] {
            // Rigid hat on the head bone: follows yaw, pitch and roll exactly, no drift.
            let hat = HeadwearFitter.topHat(fit)
            hat.simdPosition = fit.center - boneHeads[h]        // bone frame = world frame before posing
            boneNodes[h].addChildNode(hat)
        }
        let stance = a.pose ?? "Natural"
        if stance != "Wide", MHRenderCLI.kneeBend == 0, MHRenderCLI.arms.isEmpty, !MHRenderCLI.sit, !MHClip.idleNatural.isEmpty {
            // Each performer keeps its own support side (seeded), never mirrored with the rest of the band.
            // Stable across launches (Swift's hashValue is re-seeded every run): same look, same side and timing.
            var seed: UInt64 = 1469598103934665603
            for byte in cacheKey(a).utf8 { seed = (seed ^ UInt64(byte)) &* 1099511628211 }
            let clip = MHClip.idleNatural[Int(seed % UInt64(MHClip.idleNatural.count))]
            // Authored natural stance + breathing / weight-shift / head drift (packaging/animations/natural_idle.py).
            clip.apply(to: boneNodes, index: index, seed: Int(truncatingIfNeeded: seed >> 8))
            // Then measure where the hands rest and swing the arms out if the clothes are in the way.
            let extra = armClearance(p, bones: boneNodes, index: index, heads: boneHeads)
            if !extra.isEmpty { clip.apply(to: boneNodes, index: index, seed: Int(truncatingIfNeeded: seed >> 8), extra: extra) }
            supportBust(a, female: p.female, bones: boneNodes, index: index)
            // Settings ▸ Idle animation off: keep the natural stance, stop the breathing / weight-shift loop
            if !GraphicsSettingsStore.shared.effective.characterIdle { boneNodes.forEach { $0.removeAnimation(forKey: "mh_idle") } }
        } else {
            MHPose.apply(stance, bones: boneNodes, index: index, heads: boneHeads, tails: boneTails)
            if MHRenderCLI.kneeBend > 0 { MHPose.bendKnees(MHRenderCLI.kneeBend, bones: boneNodes, index: index, heads: boneHeads, rig: rigRoot) }
            if MHRenderCLI.sit { MHPose.sit(bones: boneNodes, index: index, heads: boneHeads, rig: rigRoot) }
            if !MHRenderCLI.arms.isEmpty { MHPose.testArms(MHRenderCLI.arms, bones: boneNodes, index: index, heads: boneHeads) }
            MHPose.idle(bones: boneNodes, index: index, seed: a.hashValue)
            supportBust(a, female: p.female, bones: boneNodes, index: index)
        }

        // Trousers ride up the shins as the knees bend (morph weights follow each knee, every frame).
        // Tops ride up with raised arms; long sleeves pull back from the wrists as the elbows bend.
        var morphed: [(SCNNode, [String])] = []
        for part in p.parts where !part.morphs.isEmpty {
            if let n = rigRoot.childNodes.first(where: { $0.name == part.name && $0.morpher != nil }) { morphed.append((n, part.morphs.map(\.kind))) }
        }
        if !morphed.isEmpty {
            func clamp01(_ v: Float) -> Float { min(1, max(0, v)) }
            func update() {
                var w: [String: Float] = [:]
                for sd in ["L", "R"] {
                    w["hem.\(sd)"] = clamp01((kneeBend(sd, bones: boneNodes, index: index) - 15) / 75)
                    w["shirt.\(sd)"] = clamp01((armRaise(sd, bones: boneNodes, index: index) - 45) / 120)
                    w["cuff.\(sd)"] = clamp01((elbowBend(sd, bones: boneNodes, index: index) - 25) / 75)
                }
                for (n, kinds) in morphed { for (i, k) in kinds.enumerated() { n.morpher?.setWeight(CGFloat(w[k] ?? 0), forTargetAt: i) } }
            }
            update()
            rigRoot.runAction(.repeatForever(.customAction(duration: 0.1) { _, _ in update() }), forKey: "mh_hem")
        }
        let root = SCNNode()
        root.addChildNode(rigRoot)
        return root
    }
}

// MARK: - Hands clear of the clothes

extension MHCharacter {
    /// Swing each arm out from the shoulder just enough that the resting hand clears the clothing beside it
    /// (2 cm + hand half-thickness), capped at 35 degrees. Returns local extra rotations for the upper arms.
    static func armClearance(_ p: Prepared, bones: [SCNNode], index: [String: Int], heads: [SIMD3<Float>]) -> [String: simd_quatf] {
        var out: [String: simd_quatf] = [:]
        for (side, s, sx) in [("L", 0, Float(1)), ("R", 1, Float(-1))] {
            guard let ua = index["upperarm01.\(side)"], let wr = index["wrist.\(side)"], let mid = index["finger3-1.\(side)"] else { continue }
            let shoulder = bones[ua].simdWorldPosition
            let hand = (bones[wr].simdWorldPosition + bones[mid].simdWorldPosition) / 2
            let b0 = max(0, Int((hand.y - 0.08) / Prepared.bandHeight)), b1 = Int((hand.y + 0.06) / Prepared.bandHeight)
            guard b1 < p.clothWidth[s].count, b0 <= b1 else { continue }
            let cloth = p.clothWidth[s][b0...b1].max() ?? 0
            let need = cloth + 0.02 + 0.018 - abs(hand.x)          // clearance + half a hand's thickness
            guard need > 0.004 else { continue }
            let arm = max(0.3, simd_length(hand - shoulder))
            let angle = min(35 * Float.pi / 180, asin(min(1, need / arm)))
            // World rotation about the forward axis through the shoulder, outward for this side.
            let world = simd_quatf(angle: sx * angle, axis: SIMD3(0, 0, 1))
            let W = bones[ua].simdWorldOrientation
            out["upperarm01.\(side)"] = W.inverse * world * W
            if debugLog { print("MH_ARMS", side, String(format: "hand clears clothing: +%.1f deg (cloth %.3f m, hand %.3f m)", angle * 180 / .pi, cloth, abs(hand.x))) }
        }
        return out
    }
}

// MARK: - Underwear as a layer

extension MHCharacter {
    static let underwearTopWords = ["bra", "top", "bralette", "bandeau", "bandeu", "camisole"]

    /// Readable picker label from a library item name ("wolgade_female_panties_01" -> "Female panties 01").
    static let friendlyNames: [String: String] = [
        // socks by type, measured from each model (heel to top on the default body; docs/socks-and-pants-reference.md §1)
        "crudehighsocks": "Knee-high socks (41 cm)", "crudelowsocks": "Mini crew socks (17 cm)", "sockslacefrill": "Lace frill quarter socks (14 cm)",
        "leg warmer socks": "Slouch leg warmers (26 cm)", "stocking01": "Sheer thigh-highs (72 cm)", "stocking02": "Sheer thigh-highs 2 (72 cm)",
        "stockings white s": "White thigh-highs (S)", "stockings white m": "White thigh-highs (M)", "stockings white l": "White thigh-highs (L)",
        "stockings fishnet small": "Fishnet thigh-highs (S)", "stockings fishnet medium": "Fishnet thigh-highs (M)", "stockings fishnet large": "Fishnet thigh-highs (L)",
        "stockings": "Thigh-high stockings (81 cm)", "fr stockings": "Lace-top thigh-highs (73 cm)",
        "pantyhose01": "Pantyhose (to the waist)",
        // eyelash sets, named from close-up renders (packaging/makehuman/app-review/lash-*.png)
        "eyelashes01": "Natural short lashes", "mind eyelashes 01": "Natural fine lashes", "mind eyelashes 02": "Soft natural lashes",
        "mind eyelashes 03": "Subtle lashes", "mind eyelashes 04": "Defined lashes", "mind eyelashes 05": "Full lashes",
        "eyelashes02": "Long curled lashes", "eyelashes03": "Long fluttery lashes", "eyelashes04": "Dramatic lashes",
        // eyebrow shapes, named from close-up renders of each (packaging/makehuman/app-review/brow-*.png)
        "mind eyebrows 01": "Soft thin",
        "mind eyebrows 02": "Thin natural",
        "mind eyebrows 03": "Soft straight",
        "mind eyebrows 04": "Light natural",
        "mind eyebrows 05": "Full straight",
        "mind eyebrows 06": "Thick bold",
        "mind eyebrows 07": "Bushy",
        "mind eyebrows 08": "Full natural",
        "mind eyebrows 09": "Defined arch",
        "mind eyebrows 10": "Bold arch",
        "mind eyebrows 11": "Bold angled",
        "mind eyebrows 12": "Full arched",
        "mind eyebrows 13": "Fluffy",
        "mind eyebrows 14": "Straight bold",
        "eyebrow001": "Faint thin",
        "eyebrow002": "Thin high arch",
        "eyebrow003": "Groomed arch",
        "eyebrow004": "Straight angled",
        "eyebrow005": "Thin arch",
        "eyebrow006": "Very thin",
        "eyebrow007": "Thin angled",
        "eyebrow008": "Soft feathered",
        "eyebrow009": "Brushed full",
        "eyebrow010": "Thin rounded",
        "eyebrow011": "Thin soft arch",
        "eyebrow012": "Feathered arch"]
    static func displayName(_ name: String) -> String {
        if let f = friendlyNames[name.lowercased()] { return f }
        var words = name.replacingOccurrences(of: "_", with: " ").split(separator: " ").map(String.init)
        let authors: Set<String> = ["wolgade", "punkduck", "elvs", "joepal", "mindfront", "kwnet", "at", "marco", "105", "v0rt3x"]
        while words.count > 1, authors.contains(words[0].lowercased()) { words.removeFirst() }
        let text = words.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    static func isUnderwearTop(_ item: MHItem) -> Bool {
        let n = item.name.lowercased()
        return underwearTopWords.contains { n.contains($0) } && !n.contains("bikini")
    }

    /// Library eyebrow shapes / eyelash sets (names for the pickers).
    static func choices(_ slot: String, lib: MHLibrary) -> [String] {
        lib.items.filter { $0.slot == slot }.map(\.name).sorted { displayName($0) < displayName($1) }
    }

    /// Library socks, stockings and pantyhose (names for the picker).
    static func sockChoices(lib: MHLibrary) -> [String] {
        lib.items.filter { $0.slot == "socks" }.map(\.name).sorted { displayName($0) < displayName($1) }
    }

    /// Library underwear pieces split into bottoms and tops (names for the pickers).
    static func underwearChoices(lib: MHLibrary) -> (bottoms: [String], tops: [String]) {
        let items = lib.items.filter { $0.slot == "underwear" }
        return (items.filter { !isUnderwearTop($0) }.map(\.name).sorted(), items.filter(isUnderwearTop).map(\.name).sorted())
    }

    static func defaultUnderwear(sex: String, lib: MHLibrary) -> (bottom: MHItem?, top: MHItem?) {
        if sex == "female" {
            return (best(lib, slot: "underwear", sex: sex, want: ["wolgade", "panties"], avoid: ["thong", "strappy", "bikini"], minimum: 2),
                    best(lib, slot: "underwear", sex: sex, want: ["wolgade", "top"], avoid: ["panties", "thong", "bikini"], minimum: 2)
                    ?? best(lib, slot: "underwear", sex: sex, want: ["plain", "bra"], minimum: 2))
        }
        return (lib.items.first(where: { $0.id == "dmx_briefs" }), nil)
    }

    /// Only the pieces actually chosen: a character starts with no underwear (any body type).
    static func underwear(_ a: PerformerAppearance, sex: String, lib: MHLibrary) -> [MHItem] {
        func pick(_ choice: String?) -> MHItem? {
            guard let c = choice, c != "None", !c.isEmpty else { return nil }
            let low = c.lowercased()
            let pool = lib.items.filter { $0.slot == "underwear" }
            return pool.first(where: { $0.name == c || $0.id == c })
                ?? pool.first(where: { $0.name.lowercased().contains(low) || $0.id.lowercased().contains(low) })
        }
        return [pick(a.underwearBottom), pick(a.underwearTop)].compactMap { $0 }
    }

    static func wearsUnderwearTop(_ a: PerformerAppearance, female: Float, lib: MHLibrary) -> Bool {
        let sex = female >= 0.5 ? "female" : "male"
        return underwear(a, sex: sex, lib: lib).contains(where: isUnderwearTop)
    }

    /// A bra lifts and gathers the bust a little; without one it sits slightly lower and wider. Only the breast bones
    /// move, so clothes fitted over the body follow the same shape.
    static func supportBust(_ a: PerformerAppearance, female: Float, bones: [SCNNode], index: [String: Int]) {
        guard female >= 0.5, let lib = MHLibrary.shared else { return }
        let on = wearsUnderwearTop(a, female: female, lib: lib)
        let pitch: Float = on ? -4 : 4            // degrees: negative lifts (rotation about +x)
        let gather: Float = on ? 2.5 : -1.5       // toward (+) or away from (-) the centre line
        for (side, sx) in [("L", Float(1)), ("R", Float(-1))] {
            guard let i = index["breast.\(side)"] else { continue }
            let q = simd_quatf(angle: pitch * .pi / 180, axis: SIMD3(1, 0, 0)) * simd_quatf(angle: -sx * gather * .pi / 180, axis: SIMD3(0, 1, 0))
            bones[i].simdOrientation = q * bones[i].simdOrientation
        }
    }
}

// MARK: - Clips

/// A looping bone clip for the MakeHuman rig: local quaternions (x, y, z, w) per bone and frame on top of the
/// identity rest (bone frame = world frame before posing), plus a root offset in meters.
struct MHClip: Decodable {
    var name: String
    var fps: Double
    var frames: Int
    var bones: [String: [[Float]]]
    var root: [[Float]]?

    /// Relaxed asymmetric stance, weight on the right or the left leg (feet planted, see natural_idle.py).
    static let idleNatural: [MHClip] = ["idle-natural-right", "idle-natural-left"].compactMap { load($0) }

    static func load(_ name: String) -> MHClip? {
        var urls: [URL] = []
        if let u = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "CharacterReference") { urls.append(u) }
        urls.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("packaging/character-reference/\(name).json"))
        for u in urls {
            guard let data = try? Data(contentsOf: u) else { continue }
            if let clip = try? JSONDecoder().decode(MHClip.self, from: data), clip.frames > 1 { return clip }
        }
        return nil
    }

    private static func vec(_ q: [Float]) -> SCNVector4 {
        SCNVector4(CGFloat(q.count > 0 ? q[0] : 0), CGFloat(q.count > 1 ? q[1] : 0), CGFloat(q.count > 2 ? q[2] : 0), CGFloat(q.count > 3 ? q[3] : 1))
    }

    /// Pose every bone at the first frame, then loop the clip (each performer at its own phase so a band never
    /// breathes in unison). Restarting is never needed: the animation keeps running across view changes.
    func apply(to nodes: [SCNNode], index: [String: Int], seed: Int, extra: [String: simd_quatf] = [:]) {
        let duration = Double(frames) / max(fps, 1)
        let phase = Double(abs(seed % 997)) / 997 * duration
        for (name, keys) in self.bones {
            guard let i = index[name], var first = keys.first else { continue }
            var frames = keys
            if let e = extra[name] {
                // Extra local rotation (e.g. arms out to clear a wide skirt), composed onto every frame.
                frames = keys.map { k in
                    let q = simd_quatf(ix: k[0], iy: k[1], iz: k[2], r: k[3]) * e
                    return [q.imag.x, q.imag.y, q.imag.z, q.real]
                }
                first = frames[0]
            }
            nodes[i].orientation = Self.vec(first)
            let anim = CAKeyframeAnimation(keyPath: "orientation")
            anim.values = frames.map { NSValue(scnVector4: Self.vec($0)) }
            anim.duration = duration
            anim.repeatCount = .infinity
            anim.calculationMode = .linear
            let s = SCNAnimation(caAnimation: anim)
            s.timeOffset = phase
            s.isRemovedOnCompletion = false
            nodes[i].addAnimation(s, forKey: "mh_idle")
        }
        if let root = root, root.count == frames, let ri = index["root"] {
            let base = nodes[ri].position
            let anim = CAKeyframeAnimation(keyPath: "position")
            anim.values = root.map { NSValue(scnVector3: SCNVector3(base.x + CGFloat($0[0]), base.y + CGFloat($0[1]), base.z + CGFloat($0[2]))) }
            anim.duration = duration
            anim.repeatCount = .infinity
            let s = SCNAnimation(caAnimation: anim)
            s.timeOffset = phase
            s.isRemovedOnCompletion = false
            nodes[ri].addAnimation(s, forKey: "mh_idle_root")
        }
    }
}

// MARK: - Poses

enum MHPose {
    /// Aim a limb segment chain: rotate `bone` so the direction from its head to `endBone`'s head
    /// points along `direction` (world space), accounting for rotations already set on ancestors.
    static func aim(_ bone: String, to endBone: String, direction: SIMD3<Float>, bones: [SCNNode], index: [String: Int],
                    heads: [SIMD3<Float>]) {
        guard let b = index[bone], let e = index[endBone] else { return }
        let rest = heads[e] - heads[b]
        guard length(rest) > 1e-5, length(direction) > 1e-5 else { return }
        let node = bones[b]
        let parentWorld = node.parent.map { simd_quatf($0.simdWorldTransform) } ?? simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
        let current = parentWorld.act(normalize(rest))
        let turn = simd_quatf(from: current, to: normalize(direction))
        let world = turn * parentWorld
        node.simdOrientation = parentWorld.inverse * world
    }

    /// Turn a bone about its own current direction (forearm twist), keeping its aim.
    static func twist(_ bone: String, toward endBone: String, degrees: Float, bones: [SCNNode], index: [String: Int], heads: [SIMD3<Float>]) {
        guard let b = index[bone], let e = index[endBone], degrees != 0 else { return }
        let node = bones[b]
        let parentWorld = node.parent.map { simd_quatf($0.simdWorldTransform) } ?? simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
        let current = parentWorld * node.simdOrientation
        let axis = normalize(current.act(heads[e] - heads[b]))
        let world = simd_quatf(angle: degrees * .pi / 180, axis: axis) * current
        node.simdOrientation = parentWorld.inverse * world
    }

    /// Relaxed hand: bend each finger joint about the knuckle line (index to pinky); thumb less.
    static func curlFingers(side: String, degrees: Float, bones: [SCNNode], index: [String: Int]) {
        guard degrees != 0, let i2 = index["finger2-1.\(side)"], let i5 = index["finger5-1.\(side)"] else { return }
        let across = bones[i2].simdWorldPosition - bones[i5].simdWorldPosition
        guard length(across) > 1e-5 else { return }
        let axis = normalize(across)
        for f in 1...5 {
            for j in 1...3 {
                guard let b = index["finger\(f)-\(j).\(side)"] else { continue }
                let node = bones[b]
                let parentWorld = node.parent.map { simd_quatf($0.simdWorldTransform) } ?? simd_quatf(angle: 0, axis: SIMD3(0, 1, 0))
                let current = parentWorld * node.simdOrientation
                let amount = degrees * (f == 1 ? 0.35 : (j == 1 ? 0.7 : 1.0))
                let world = simd_quatf(angle: amount * .pi / 180, axis: axis) * current
                node.simdOrientation = parentWorld.inverse * world
            }
        }
    }

    static var palmTwist: Float = 10      // palms face the thighs, thumbs forward (60–70 turned palms to the front)
    static var fingerCurl: Float = 22      // positive curls toward the palm; -20 bent fingers backward (claw)

    static func apply(_ pose: String, bones: [SCNNode], index: [String: Int], heads: [SIMD3<Float>], tails: [SIMD3<Float>]) {
        // Arms down from MakeHuman's rest pose (arms angled out, forearms forward), elbows softly bent.
        var upper = SIMD3<Float>(0.16, -1, -0.02)
        var fore = SIMD3<Float>(0.07, -1, 0.2)
        var spread: Float = 0.0
        switch pose {
        case "Wide": spread = 0.12; upper = SIMD3(0.22, -1, 0); fore = SIMD3(0.12, -1, 0.18)
        case "Performance": spread = 0.06; upper = SIMD3(0.2, -1, 0.06); fore = SIMD3(0.1, -0.9, 0.35)
        default: break
        }
        for (side, sx) in [("L", Float(1)), ("R", Float(-1))] {
            let u = SIMD3(upper.x * sx, upper.y, upper.z)
            let f = SIMD3(fore.x * sx, fore.y, fore.z)
            aim("upperarm01.\(side)", to: "lowerarm01.\(side)", direction: u, bones: bones, index: index, heads: heads)
            aim("lowerarm01.\(side)", to: "wrist.\(side)", direction: f, bones: bones, index: index, heads: heads)
            // Palms toward the thighs: split the turn over the two forearm bones to avoid a wrist pinch.
            twist("lowerarm01.\(side)", toward: "lowerarm02.\(side)", degrees: palmTwist * sx * 0.4, bones: bones, index: index, heads: heads)
            twist("lowerarm02.\(side)", toward: "wrist.\(side)", degrees: palmTwist * sx * 0.6, bones: bones, index: index, heads: heads)
            curlFingers(side: side, degrees: fingerCurl * sx, bones: bones, index: index)
            if spread > 0 {
                aim("upperleg01.\(side)", to: "lowerleg01.\(side)", direction: SIMD3(spread * sx, -1, 0.02),
                    bones: bones, index: index, heads: heads)
                aim("lowerleg01.\(side)", to: "foot.\(side)", direction: SIMD3(spread * 0.5 * sx, -1, -0.02),
                    bones: bones, index: index, heads: heads)
            }
        }
    }

    /// Test pose: seated on a stool (thighs level, shins upright, feet flat) — keyboard and drum positions.
    static func sit(bones: [SCNNode], index: [String: Int], heads: [SIMD3<Float>], rig: SCNNode) {
        var before: Float = 0
        if let f = index["foot.L"] { before = bones[f].simdWorldPosition.y }
        for (side, sx) in [("L", Float(1)), ("R", Float(-1))] {
            aim("upperleg01.\(side)", to: "lowerleg01.\(side)", direction: SIMD3(0.12 * sx, -0.05, 1), bones: bones, index: index, heads: heads)
            aim("lowerleg01.\(side)", to: "foot.\(side)", direction: SIMD3(0.02 * sx, -1, 0.05), bones: bones, index: index, heads: heads)
            aim("foot.\(side)", to: "toe3-1.\(side)", direction: SIMD3(0.08 * sx, -0.35, 1), bones: bones, index: index, heads: heads)
        }
        if let f = index["foot.L"] { rig.simdPosition.y -= bones[f].simdWorldPosition.y - before }
    }

    /// Test arm poses: "Overhead" (both arms up), "Reach" (forward, elbows nearly straight), "Bent" (elbows 100°).
    static func testArms(_ kind: String, bones: [SCNNode], index: [String: Int], heads: [SIMD3<Float>]) {
        for (side, sx) in [("L", Float(1)), ("R", Float(-1))] {
            let (u, f): (SIMD3<Float>, SIMD3<Float>)
            switch kind {
            case "Overhead": u = SIMD3(0.25 * sx, 1, 0.05); f = SIMD3(0.1 * sx, 1, 0.05)
            case "Reach": u = SIMD3(0.12 * sx, -0.1, 1); f = SIMD3(0.05 * sx, 0, 1)
            default: u = SIMD3(0.15 * sx, -1, 0.1); f = SIMD3(0.05 * sx, 0.25, 1)
            }
            aim("upperarm01.\(side)", to: "lowerarm01.\(side)", direction: u, bones: bones, index: index, heads: heads)
            aim("lowerarm01.\(side)", to: "wrist.\(side)", direction: f, bones: bones, index: index, heads: heads)
        }
    }

    /// Test pose: knees bent by `degrees` (thigh forward half of it, shin back the rest), feet flat and
    /// planted, body lowered to keep the soles on the floor, chest leaning forward a little for balance.
    static func bendKnees(_ degrees: Float, bones: [SCNNode], index: [String: Int], heads: [SIMD3<Float>], rig: SCNNode) {
        var before: Float = 0
        if let f = index["foot.L"] { before = bones[f].simdWorldPosition.y }
        let hip = degrees * 0.5 * .pi / 180, shin = (degrees * 0.5 - degrees) * .pi / 180
        for (side, sx) in [("L", Float(1)), ("R", Float(-1))] {
            aim("upperleg01.\(side)", to: "lowerleg01.\(side)", direction: SIMD3(0.05 * sx, -cos(hip), sin(hip)), bones: bones, index: index, heads: heads)
            aim("lowerleg01.\(side)", to: "foot.\(side)", direction: SIMD3(0.02 * sx, -cos(shin), sin(shin)), bones: bones, index: index, heads: heads)
            aim("foot.\(side)", to: "toe3-1.\(side)", direction: SIMD3(0.08 * sx, -0.35, 1), bones: bones, index: index, heads: heads)
        }
        if let sp = index["spine04"] {
            let n = bones[sp]; n.simdOrientation = simd_quatf(angle: hip * 0.35, axis: SIMD3(1, 0, 0)) * n.simdOrientation
        }
        if let f = index["foot.L"] { rig.simdPosition.y -= bones[f].simdWorldPosition.y - before }
    }

    /// Subtle breathing and head drift so performers never stand frozen.
    static func idle(bones: [SCNNode], index: [String: Int], seed: Int) {
        let phase = Double(abs(seed % 1000)) / 1000
        func sway(_ name: String, x: CGFloat, y: CGFloat, z: CGFloat, period: Double) {
            guard let i = index[name] else { return }
            let half = period / 2
            let out = SCNAction.rotateBy(x: x, y: y, z: z, duration: half); out.timingMode = .easeInEaseOut
            let back = SCNAction.rotateBy(x: -x, y: -y, z: -z, duration: half); back.timingMode = .easeInEaseOut
            let loop = SCNAction.repeatForever(.sequence([out, back]))
            bones[i].runAction(.sequence([.wait(duration: phase * period), loop]))
        }
        sway("spine03", x: -0.018, y: 0, z: 0, period: 4.2)
        sway("spine01", x: 0.01, y: 0, z: 0, period: 4.2)
        sway("head", x: 0.005, y: 0.018, z: 0, period: 9.0)   // calm drift, not a nod
    }
}

// MARK: - Contact sheet (CI): every item of one slot on one body, front views

enum MHSheetCLI {
    static func run(out: String, args: [String]) -> Bool {
        guard let lib = MHLibrary.shared else { return false }
        let slot = args.first(where: { $0.hasPrefix("Slot=") }).map { String($0.dropFirst(5)) } ?? "outfit"
        let a = MHRenderCLI.appearance(args)
        let items = lib.items.filter { $0.slot == slot }
        let cell = CGSize(width: 300, height: 450)
        let cols = 6
        let rows = (items.count + cols - 1) / cols
        guard rows > 0 else { return false }
        let sheet = NSImage(size: NSSize(width: cell.width * CGFloat(cols), height: cell.height * CGFloat(rows)))
        var images: [(NSImage, String)] = []
        for item in items {
            MHCharacter.overrideItems = [item.id]
            guard let character = MHCharacter.build(a) else { continue }
            images.append((MHRenderCLI.snapshot(character, height: CGFloat(a.height), angle: 0, size: cell), item.name))
        }
        MHCharacter.overrideItems = []
        sheet.lockFocus()
        NSColor(white: 0.42, alpha: 1).setFill(); NSRect(origin: .zero, size: sheet.size).fill()
        for (i, (img, name)) in images.enumerated() {
            let x = CGFloat(i % cols) * cell.width, y = sheet.size.height - CGFloat(i / cols + 1) * cell.height
            img.draw(in: NSRect(x: x, y: y, width: cell.width, height: cell.height))
            (name as NSString).draw(at: NSPoint(x: x + 6, y: y + 6), withAttributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.white])
        }
        sheet.unlockFocus()
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: out))) != nil
    }
}

// MARK: - Test render (CI): `DMXStudio --character-render out.png Body=Feminine Hair=Long …`

enum MHRenderCLI {
    static var studio = false
    static var face = false
    static var turn = false
    static var dumpBody: String? = nil   // test renders: save the body the hair grows on (Linux hair tests)
    static var scalpDebug = false        // test renders: card hair hidden, the scalp it grows from painted red
    static var sit = false
    static var arms = ""
    static var kneeBend: Float = 0       // test pose: knee bend in degrees (CI renders)
    static var time: Double = 1          // scene time of the snapshot (idle animation check)
    static var feet = false
    static var hands = false
    static var legs = false              // audit view: hips to feet close up (dress hems, skin under skirts, boot tops)
    static var pitch: Double = 0         // camera elevation in degrees: + looks down on the head, − up under the jaw
    static var quick = false             // skip the rebuild timings (audit sweeps render hundreds of looks)
    static var mic: Float? = nil         // a stage mic stand this far in front of the character (m): clothes vs stand
    static func appearance(_ args: [String]) -> PerformerAppearance {
        var a = PerformerAppearance()
        a.pose = "Natural"
        for arg in args {
            let kv = arg.split(separator: "=", maxSplits: 1).map(String.init)
            guard kv.count == 2 else { continue }
            let v = kv[1]
            switch kv[0] {
            case "Look":
                // A look from packaging/character-reference/looks.json; later flags still override it.
                if let l = SavedPerformer.photoLooks.first(where: { $0.name.lowercased() == v.lowercased() }) {
                    let pose = a.pose; a = l.appearance; if a.pose == nil { a.pose = pose }
                } else { print("MH_RENDER unknown look", v) }
            case "Starter":
                // a starter character by name (Character Studio's starters); later flags still override it
                if let st = SavedPerformer.starters.first(where: { $0.name.lowercased() == v.lowercased() }) {
                    let pose = a.pose; a = st.appearance; if a.pose == nil { a.pose = pose }
                } else { print("MH_RENDER unknown starter", v) }
            case "HairColorStyle": a.hairColorStyle = v
            case "ElfEars":
                // the ear type by name (Human, Subtle, Swept, Long, Wide); 1 / true / Short = Subtle
                let t = MHCharacter.earOptions.first { $0.lowercased() == v.lowercased() }
                a.elfEars = (v == "1" || v.lowercased() == "true" || v.lowercased() == "short" || (t != nil && t != "Human")) ? true : nil
                a.elfEarStyle = (t == "Swept" || t == "Long" || t == "Wide") ? t : nil
            case "HairFlowers": a.hairFlowers = v
            case "DressFlowers": a.dressFlowers = v == "1" || v.lowercased() == "true"
            case "SkinHex": a.skinHex = v
            case "EyeHex": a.eyeHex = v
            case "Body": a.bodyStyle = v
            case "Skin": a.skin = Int(v) ?? a.skin
            case "Hair": a.hair = PerformerHair(rawValue: v) ?? a.hair
            case "HairColor": a.hairColor = Int(v) ?? a.hairColor
            case "Clothing": a.clothingStyle = v
            case "Outfit": a.outfit = Int(v) ?? a.outfit
            case "Height": a.height = Double(v) ?? a.height
            case "Build": a.build = Double(v) ?? a.build
            case "Pose": a.pose = v
            case "Accessory": a.accessory = v
            case "Twist": MHPose.palmTwist = Float(v) ?? 0
            case "Curl": MHPose.fingerCurl = Float(v) ?? 22
            case "Lighting": MHCharacter.unlit = v == "unlit"; MHRenderCLI.studio = v == "studio"
            case "Face": MHRenderCLI.face = v == "1"
            case "Turn": MHRenderCLI.turn = v == "1"
            case "ScalpDebug": MHRenderCLI.scalpDebug = v == "1"
            case "DumpBody": MHRenderCLI.dumpBody = v
            case "Time": MHRenderCLI.time = Double(v) ?? 1
            case "Knees": MHRenderCLI.kneeBend = Float(v) ?? 0
            case "Sit": MHRenderCLI.sit = v == "1"
            case "Arms": MHRenderCLI.arms = v
            case "Feet": MHRenderCLI.feet = v == "1"
            case "Hands": MHRenderCLI.hands = v == "1"
            case "Legs": MHRenderCLI.legs = v == "1"
            case "Pitch": MHRenderCLI.pitch = Double(v) ?? 0
            case "Quick": MHRenderCLI.quick = v == "1"
            case "Mic": MHRenderCLI.mic = Float(v)
            case "Stance": a.pose = v
            case "TrouserHem": a.trouserHem = v
            case "Socks": a.socks = v
            case "SockLayer": a.sockLayer = v
            case "Cuff": a.trouserCuff = v
            case "Charm": a.chokerCharm = v
            case "Eyebrows": a.eyebrows = v
            case "Eyelashes": a.eyelashes = v
            case "UnderwearBottom": a.underwearBottom = v
            case "FacialHair": a.facialHair = v
            case "HairItem": a.hairItem = v
            case "BodyShape": a.bodyShape = v
            case "Details": a.realisticDetails = v != "0"
            case let k where k.hasPrefix("Shape."):
                var d = a.shapeSliders ?? [:]; d[String(k.dropFirst(6))] = Double(v) ?? 0; a.shapeSliders = d
            case "Nails": a.nails = v
            case "NailColor": var t = a.tints ?? [:]; t["nails"] = v; a.tints = t
            case "OutfitItem": a.outfitItem = v
            case "SkinTexture": a.skinTexture = v
            case "UnderwearTop": a.underwearTop = v
            default: break
            }
        }
        return a
    }

    /// Front, side and back views of one character in a single PNG. Prints the chosen wardrobe.
    static func run(out: String, args: [String]) -> Bool {
        guard let lib = MHLibrary.shared else { print("MH_RENDER no character library"); return false }
        let a = appearance(args)
        let shape = MHCharacter.shape(for: a)
        let picks = MHCharacter.wardrobe(a, female: shape.female, lib: lib).map { "\($0.slot)=\($0.name)" }
        print("MH_RENDER", args.joined(separator: " "), "->", picks.joined(separator: ", "))
        MHCharacter.debugLog = true
        MHCharacter.overrideItems = args.first(where: { $0.hasPrefix("Items=") }).map { $0.dropFirst(6).split(separator: ",").map(String.init) } ?? []
        let started = Date()
        guard let character = MHCharacter.build(a) else { print("MH_RENDER build failed"); return false }
        if args.contains("RequireHair=1") {
            guard MHCharacter.isCardStyle(a.hairItem),
                  let hair = character.childNode(withName: "mh_hair", recursively: true),
                  let geometry = hair.geometry, geometry.elementCount > 0 else {
                print("MH_RENDER missing requested card hair")
                return false
            }
        }
        print("MH_TIME build seconds", String(format: "%.3f", Date().timeIntervalSince(started)))
        if !quick {
        var recolor = a; recolor.skin = (a.skin + 1) % 6; recolor.outfit = (a.outfit + 1) % 6
        let again = Date()
        _ = MHCharacter.build(recolor)
        print("MH_TIME rebuild after color change seconds", String(format: "%.3f", Date().timeIntervalSince(again)))
        var taller = a; taller.height = a.height + 0.03
        let reshape = Date()
        _ = MHCharacter.build(taller)
        print("MH_TIME rebuild after height change seconds", String(format: "%.3f", Date().timeIntervalSince(reshape)))
        }
        MHCharacter.overrideItems = []
        // Mic=0.35: the stage's mic stand in front of the character, the clothes fitted round it as on stage
        if let d = mic {
            let holder = SCNNode(); holder.addChildNode(character)
            let stand = Build.prop(.micStand, size: 1, woodSurface: nil)
            stand.simdPosition = SIMD3(0, 0, d)
            holder.addChildNode(stand)
            if !args.contains("ClothFit=0") { ClothCollision.fit(character, poles: [(stand.simdWorldPosition, ClothCollision.micStand)]) }
            let images = [0.0, 45.0, 90.0, 270.0].map { snapshot(holder, height: CGFloat(a.height), angle: $0, size: CGSize(width: 600, height: 900)) }
            let sheet = NSImage(size: NSSize(width: 2400, height: 900))
            sheet.lockFocus()
            for (i, img) in images.enumerated() { img.draw(in: NSRect(x: CGFloat(i) * 600, y: 0, width: 600, height: 900)) }
            sheet.unlockFocus()
            guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return false }
            do { try png.write(to: URL(fileURLWithPath: out)) } catch { return false }
            print("MH_RENDER wrote", out)
            return true
        }
        // Turn=1: a turntable, eight views 45° apart in two rows (every hairstyle has to hold up all the way round)
        let size = turn ? CGSize(width: 480, height: 560) : CGSize(width: 600, height: 900)
        let angles: [Double] = turn ? stride(from: 0.0, to: 360.0, by: 45.0).map { $0 } : [0.0, 90.0, 180.0]
        let images = angles.map { snapshot(character, height: CGFloat(a.height), angle: $0, size: size) }
        let cols = turn ? 4 : 3, rows = turn ? 2 : 1
        let sheet = NSImage(size: NSSize(width: size.width * CGFloat(cols), height: size.height * CGFloat(rows)))
        sheet.lockFocus()
        for (i, img) in images.enumerated() {
            let row = i / cols, col = i % cols
            img.draw(in: NSRect(x: CGFloat(col) * size.width, y: CGFloat(rows - 1 - row) * size.height, width: size.width, height: size.height))
        }
        sheet.unlockFocus()
        guard let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return false }
        do { try png.write(to: URL(fileURLWithPath: out)) } catch { return false }
        print("MH_RENDER wrote", out)
        return true
    }

    static func snapshot(_ character: SCNNode, height: CGFloat, angle: Double, size: CGSize) -> NSImage {
        let scene = SCNScene()
        scene.background.contents = NSColor(white: studio ? 0.12 : 0.42, alpha: 1)
        scene.rootNode.addChildNode(character)
        let camera = SCNNode(); camera.camera = SCNCamera()
        if studio {
            // Same lights as Character Studio's preview (StageView / Stage3D CharacterPreview).
            camera.camera?.wantsHDR = true
            camera.camera?.exposureOffset = -0.6
            camera.camera?.wantsExposureAdaptation = false
            camera.camera?.screenSpaceAmbientOcclusionIntensity = 0.45
            camera.camera?.screenSpaceAmbientOcclusionRadius = 0.04
            scene.lightingEnvironment.contents = Stage3DView.Coordinator.studioEnvironment
            scene.lightingEnvironment.intensity = 0.12
            let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light?.type = .ambient; ambient.light?.intensity = 45
            scene.rootNode.addChildNode(ambient)
            for (x, y, z, i) in [(CGFloat(2), CGFloat(3), CGFloat(4), CGFloat(135)), (-3, 2, 2, 70), (1, 3, -3, 95)] {
                let l = SCNNode(); l.light = SCNLight(); l.light?.type = x == 2 ? .spot : .omni; l.light?.intensity = i
                if x == 2 { l.light?.spotInnerAngle = 55; l.light?.spotOuterAngle = 110 }
                l.position = SCNVector3(x, y, z); scene.rootNode.addChildNode(l)
                if x == 2 { l.look(at: SCNVector3(0, 0.9, 0)) }
            }
        } else {
            let ambient = SCNNode(); ambient.light = SCNLight(); ambient.light?.type = .ambient; ambient.light?.intensity = 120
            scene.rootNode.addChildNode(ambient)
            for (x, y, z, i) in [(CGFloat(2), CGFloat(3), CGFloat(4), CGFloat(420)), (-3, 2, 2, 180), (1, 3, -3, 200)] {
                let l = SCNNode(); l.light = SCNLight(); l.light?.type = .omni; l.light?.intensity = i
                l.position = SCNVector3(x, y, z); scene.rootNode.addChildNode(l)
            }
        }
        let h = max(height, 1.4) * 1.08
        camera.camera?.usesOrthographicProjection = true
        camera.camera?.orthographicScale = Double(face ? h * 0.09 : (feet ? h * 0.1 : (legs ? h * 0.24 : (hands ? h * 0.28 : h * 0.55))))
        camera.camera?.zNear = 0.01; camera.camera?.zFar = 50
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        let r = angle * Double.pi / 180
        let target: CGFloat = face ? max(height, 1.4) * 0.93 : (feet ? 0.1 : (legs ? max(height, 1.4) * 0.27 : (hands ? max(height, 1.4) * 0.5 : h * 0.5)))
        let el = pitch * Double.pi / 180
        camera.position = SCNVector3(CGFloat(sin(r) * cos(el)) * 6, target + CGFloat(sin(el) * 6), CGFloat(cos(r) * cos(el)) * 6)
        camera.look(at: SCNVector3(0, target, 0))
        let image = renderer.snapshot(atTime: time, with: size, antialiasingMode: .multisampling4X)
        character.removeFromParentNode()
        return image
    }
}
