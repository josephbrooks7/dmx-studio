import SceneKit
import simd

// MARK: - DMX Studio's own card hair
//
// Hairstyles built from layered hair cards grown on the character's own scalp, textured with DMX Studio's own
// hair texture packs (CharacterReference/hair-packs, imported with packaging/hair/import_pack.py). Method from the card-hair
// references in docs/hair-cards-reference.md: a primary layer that blocks the scalp, a secondary layer for
// volume, a sparse tertiary layer, a few flyaways that break the silhouette, and short root cards along the
// hairline that blend it into the skin. Cards follow a style's flow over the head and are kept outside the skin.

/// A hair texture pack (CharacterReference/hair-packs/<id>: manifest.json, maps/, dmx_cards.json written by
/// packaging/hair/import_pack.py). Several packs can sit side by side; more will come from Joseph.
struct HairSheet {
    struct Card { let kind: String; let role: String; let u: Float; let v: Float; let w: Float; let h: Float }
    struct Colorway { let name: String; let file: URL; let rgb: SIMD3<Float> }
    let name: String
    let version: Double
    let cards: [Card]
    let colorways: [Colorway]
    let neutral: String

    static let all: [HairSheet] = {
        var roots: [URL] = []
        if let u = Bundle.main.url(forResource: "hair-packs", withExtension: nil, subdirectory: "CharacterReference") { roots.append(u) }
        roots.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("packaging/character-reference/hair-packs"))
        for root in roots {
            guard let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            // newest pack first (packs carry a version; Joseph may add more)
            let packs = dirs.compactMap(load).sorted { $0.version > $1.version }
            if !packs.isEmpty { return packs }
        }
        return []
    }()
    static var shared: HairSheet? { all.first }

    static func load(_ dir: URL) -> HairSheet? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("dmx_cards.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tiles = obj["tiles"] as? [[String: Any]], let cw = obj["colorways"] as? [String: [String: Any]] else { return nil }
        let cards = tiles.compactMap { c -> Card? in
            guard let k = c["id"] as? String, let u = (c["u"] as? NSNumber)?.floatValue, let v = (c["v"] as? NSNumber)?.floatValue,
                  let w = (c["w"] as? NSNumber)?.floatValue, let h = (c["h"] as? NSNumber)?.floatValue else { return nil }
            return Card(kind: k, role: (c["role"] as? String) ?? "Secondary Layer", u: u, v: v, w: w, h: h)
        }
        let colorways = cw.compactMap { (name, d) -> Colorway? in
            guard let f = d["file"] as? String, let rgb = d["rgb"] as? [NSNumber], rgb.count == 3 else { return nil }
            return Colorway(name: name, file: dir.appendingPathComponent(f), rgb: SIMD3(rgb[0].floatValue, rgb[1].floatValue, rgb[2].floatValue))
        }
        guard !cards.isEmpty, !colorways.isEmpty else { return nil }
        let version = Double((obj["version"] as? String) ?? "") ?? (obj["version"] as? NSNumber)?.doubleValue ?? 1
        return HairSheet(name: (obj["pack"] as? String) ?? dir.lastPathComponent, version: version, cards: cards, colorways: colorways,
                         neutral: (obj["neutral"] as? String) ?? colorways[0].name)
    }

    /// Tiles with this layer role (Base, Primary, Secondary, Tertiary Layer, Flyaways).
    func role(_ r: String) -> [Card] {
        let c = cards.filter { $0.role == r }
        return c.isEmpty ? cards : c
    }

    /// Tiles of these kinds (pack tile ids), in the order asked, falling back to any tile.
    func cards(_ kinds: [String]) -> [Card] {
        let c = cards.filter { kinds.contains($0.kind) }
        return c.isEmpty ? cards : c
    }

    private static var cache: [String: CGImage] = [:]
    private static let lock = NSLock()

    private static func cgImage(_ url: URL) -> CGImage? {
        NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    /// The atlas in this hair colour: the pack's own colourway when one is close (they carry authored root-to-tip
    /// colour and per-strand pigment), otherwise the neutral (silver grey) colourway tinted to the colour.
    func image(tone: NSColor) -> CGImage? {
        let c = tone.usingColorSpace(.deviceRGB) ?? .black
        let want = SIMD3<Float>(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
        let near = colorways.min { simd_length($0.rgb - want) < simd_length($1.rgb - want) }!
        let key = name + String(format: "|%.3f-%.3f-%.3f", want.x, want.y, want.z)
        HairSheet.lock.lock(); if let i = HairSheet.cache[key] { HairSheet.lock.unlock(); return i }; HairSheet.lock.unlock()
        var img: CGImage?
        if simd_length(near.rgb - want) < 0.2 {        // the presets (black, brown, blonde, red) map to their colourway
            img = HairSheet.cgImage(near.file)
        } else if let base = colorways.first(where: { $0.name == neutral }) ?? colorways.first, let src = HairSheet.cgImage(base.file) {
            // tint: scale each channel so the neutral colourway's average lands on the wanted colour
            let k = SIMD3<Float>(want.x / max(0.02, base.rgb.x), want.y / max(0.02, base.rgb.y), want.z / max(0.02, base.rgb.z))
            let w = src.width, h = src.height
            if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
               let data = ctx.data {
                ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
                let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
                for i in 0..<(w * h) {
                    let o = i * 4
                    let a = Float(px[o + 3])
                    px[o] = UInt8(min(a, Float(px[o]) * k.x)); px[o + 1] = UInt8(min(a, Float(px[o + 1]) * k.y)); px[o + 2] = UInt8(min(a, Float(px[o + 2]) * k.z))
                }
                img = ctx.makeImage()
            }
        }
        if let img { HairSheet.lock.lock(); HairSheet.cache[key] = img; HairSheet.lock.unlock() }
        return img
    }
}

extension MHCharacter {
    /// DMX Studio card hairstyles (shown in the hair picker; an appearance's hairItem names one of these).
    static let cardStyles = ["DMX Side Sweep"]
    /// Card density from Settings ▸ Characters (1 = High). Part of the build cache key.
    static var hairDetailFactor: Float = GraphicsSettingsStore.shared.effective.hairDetail.factor
    static func isCardStyle(_ name: String?) -> Bool { name.map { cardStyles.contains($0) } ?? false }

    static func cardHairItem(_ name: String) -> MHItem {
        MHItem(id: "dmx_hair_" + name.lowercased().replacingOccurrences(of: " ", with: "_"), name: name, slot: "hair", gender: "any",
               words: name.lowercased(), file: "", diffuse: nil, normal: nil, transparent: true, license: "CC0 (DMX Studio)")
    }

    /// Card hair material: the tinted sheet, strand shading, alpha cut (soft pass added in assemble).
    static func cardHairMaterial(_ a: PerformerAppearance, item: MHItem) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = "mh_hair"
        let spec = a.tints?[item.id] ?? a.tints?["hair"]
        let base = spec.flatMap { color(hex: String($0.prefix(7))) }
            ?? hairColors[min(max(a.hairColor, 0), hairColors.count - 1)].usingColorSpace(.deviceRGB) ?? .black
        m.diffuse.contents = HairSheet.shared?.image(tone: base) ?? base
        m.isDoubleSided = true
        m.transparencyMode = .aOne
        m.blendMode = .alpha
        m.writesToDepthBuffer = true
        applyHairShading(m, cut: 0.3)          // pack guide: a low cut-off keeps the fine ends
        return m
    }

    /// Card hair normals bent toward a smooth volume round the head (polycount: hair cards shade as one mass,
    /// not as separate planes): 75 % outward from the head centre, 25 % the card's own normal.
    static func bentNormals(_ m: Mesh, center: SIMD3<Float>) -> SCNGeometrySource {
        let own = normals(m.positions, m.triangles)
        var flat: [Float] = []; flat.reserveCapacity(m.positions.count * 3)
        for (i, p) in m.positions.enumerated() {
            var o = p - center; o = simd_length(o) > 1e-5 ? simd_normalize(o) : SIMD3(0, 1, 0)
            var c = own[i]; if simd_dot(c, o) < 0 { c = -c }
            let n = simd_normalize(o * 0.75 + c * 0.25)
            flat += [n.x, n.y, n.z]
        }
        return SCNGeometrySource(data: flat.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .normal, vectorCount: m.positions.count,
                                 usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
    }

    /// Strand direction per vertex from the cards' v coordinate (root → tip).
    static func cardDirections(_ m: Mesh) -> [SIMD3<Float>] {
        var acc = [SIMD3<Float>](repeating: .zero, count: m.positions.count)
        var t = 0
        while t + 2 < m.triangles.count {
            let i0 = Int(m.triangles[t]), i1 = Int(m.triangles[t + 1]), i2 = Int(m.triangles[t + 2]); t += 3
            let p0 = m.positions[i0], p1 = m.positions[i1], p2 = m.positions[i2]
            let v0 = m.uvs[i0 * 2 + 1], v1 = m.uvs[i1 * 2 + 1], v2 = m.uvs[i2 * 2 + 1]
            let u0 = m.uvs[i0 * 2], u1 = m.uvs[i1 * 2], u2 = m.uvs[i2 * 2]
            let du1 = u1 - u0, du2 = u2 - u0, dv1 = v1 - v0, dv2 = v2 - v0
            let det = du1 * dv2 - du2 * dv1
            guard abs(det) > 1e-9 else { continue }
            let r = 1 / det
            // direction of decreasing v (OBJ v: root at the top of the sheet = larger v)
            let b = -((p2 - p0) * du1 - (p1 - p0) * du2) * r
            for i in [i0, i1, i2] { acc[i] += b }
        }
        return acc.map { simd_length($0) > 1e-9 ? simd_normalize($0) : SIMD3(0, -1, 0) }
    }

    /// Build a card hairstyle on this body. `body` is the visible body (shifted to the ground), `heads` the joints.
    static func buildCardHair(_ style: String, body: Mesh, heads: [SIMD3<Float>], lib: MHLibrary, seed: UInt64) -> Mesh? {
        guard let sheet = HairSheet.shared, let hb = lib.bones.firstIndex(where: { $0.name == "head" }) else { return nil }
        let H = heads[hb]
        let nrm = normals(body.positions, body.triangles)
        var rng = FiberRandom(s: seed | 1)

        // Scalp: above the hairline in front, above the ears at the sides (ears excluded), the back of the head.
        func onScalp(_ q: SIMD3<Float>) -> Bool {
            if q.y < H.y + 0.01 { return false }
            if q.z > H.z + 0.03 { return q.y > H.y + 0.102 }   // front hairline (a high one read as receding)
            if abs(q.x - H.x) > 0.06 && q.z > H.z - 0.035 && q.y < H.y + 0.085 { return false }   // ears
            if q.z < H.z - 0.01 { return q.y > H.y + 0.015 }
            return q.y > H.y + 0.06
        }
        var scalpTris: [(Int, Int, Int)] = []
        var t = 0
        while t + 2 < body.triangles.count {
            let a = Int(body.triangles[t]), b = Int(body.triangles[t + 1]), c = Int(body.triangles[t + 2]); t += 3
            if onScalp(body.positions[a]) && onScalp(body.positions[b]) && onScalp(body.positions[c]) { scalpTris.append((a, b, c)) }
        }
        guard !scalpTris.isEmpty else { return nil }
        // nearest-skin lookup (2 cm grid over the head)
        var grid: [SIMD3<Int32>: [Int]] = [:]
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down))) }
        for i in Set(body.triangles.map(Int.init)) where body.positions[i].y > H.y - 0.06 { grid[cell(body.positions[i]), default: []].append(i) }
        func nearest(_ p: SIMD3<Float>) -> Int? {
            let c = cell(p); var best = -1; var bd: Float = .greatestFiniteMagnitude
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { let d = simd_length_squared(p - body.positions[j]); if d < bd { bd = d; best = j } }
            } } }
            return best >= 0 ? best : nil
        }

        // Style flow (direction the hair is combed) and length at a root.
        let part: Float = H.x + 0.032            // side parting on the character's left
        func flow(_ q: SIMD3<Float>) -> (dir: SIMD3<Float>, length: Float, lift: Float) {
            let front = q.z > H.z + 0.02
            let top = q.y > H.y + (front ? 0.105 : 0.125)      // the top section reaches further down at the temples
            switch style {
            default: // "DMX Side Sweep": swept across from a side part with volume on top, faded short sides and back
                if top {
                    if q.x > part {          // small side: combed down and out
                        // forward and out from the parting, covering the temple on that side
                        let fr = min(1, max(0, (q.z - (H.z - 0.06)) / 0.14))
                        return (simd_normalize(SIMD3(0.45, -0.3, 0.8 * fr - 0.2)), 0.07 + 0.035 * fr + rng.next() * 0.02, 0.008)
                    }
                    // combed forward and across (the top covers the front of the head and sweeps over to the side),
                    // more across toward the back of the crown
                    let fr = min(1, max(0, (q.z - (H.z - 0.06)) / 0.14))
                    // at the very front the hair turns across the forehead instead of falling over the face
                    let edge = min(1, max(0, (q.z - (H.z + 0.05)) / 0.03))
                    let d = SIMD3<Float>(-0.55 - 0.3 * (1 - fr) - 0.4 * edge, 0.1 + 0.1 * edge, (0.65 * fr - 0.15) * (1 - 0.7 * edge))
                    return (simd_normalize(d), 0.085 + fr * 0.04 + rng.next() * 0.02, 0.01 + 0.012 * fr)
                }
                // sides and back: a fade, longer near the top, very short near the ears and nape
                let up = min(1, max(0, (q.y - (H.y + 0.03)) / 0.1))
                // toward the face the fade blends into the top (a temple left bare read as a bald patch)
                let toFace = min(1, max(0, (q.z - (H.z - 0.01)) / 0.06))
                let d = simd_normalize(SIMD3<Float>(0, -1, -0.35 + 0.6 * toFace))
                return (d, 0.006 + 0.03 * up * up + 0.02 * toFace * up + rng.next() * 0.004, 0.002)
            }
        }

        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        // pack tiles by layer role (Joseph's packs): base closest to the scalp, primary locks, secondary overlaps,
        // tertiary tufts (also the hairline), flyaways at the silhouette
        let base = sheet.role("Base Layer"), locks = sheet.role("Primary Layer"), secondary = sheet.role("Secondary Layer")
        let tertiary = sheet.role("Tertiary Layer"), fly = sheet.role("Flyaways"), short = sheet.role("Tertiary Layer")

        func grow(root: SIMD3<Float>, rootN: SIMD3<Float>, dir0: SIMD3<Float>, length: Float, lift: Float, offset: Float,
                  width: Float, card: HairSheet.Card, jitter: Float, tilt: Float = 0, influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>)) {
            let segs = length < 0.02 ? 3 : 8
            var p = root + rootN * offset
            var d = dir0 - rootN * simd_dot(rootN, dir0)
            d = simd_length(d) > 1e-5 ? simd_normalize(d) : SIMD3(0, -1, 0)
            var pts: [(SIMD3<Float>, SIMD3<Float>)] = []      // point, local skin normal
            let step = length / Float(segs)
            let side0 = SIMD3<Float>(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * jitter
            for i in 0...segs {
                let tt = Float(i) / Float(segs)
                var n = rootN
                if let j = nearest(p) {
                    n = nrm[j]
                    // lie at this layer's height over the skin (plus the style's lift near the roots): pushed out
                    // where it would sink in, drawn back where the head curves away (else locks stuck out like spikes)
                    let hgt = simd_dot(p - body.positions[j], n)
                    let want = offset + lift * sin(min(1, tt * 2.2) * .pi / 2) * (1 - 0.4 * tt)
                    if hgt < want { p += n * (want - hgt) } else if hgt > want + 0.004 { p -= n * (hgt - want - 0.004) }
                }
                pts.append((p, n))
                // next: follow the flow along the surface, a little gravity toward the tips, some per-card wander
                var nd = d + SIMD3(0, -0.25 * tt * tt, 0) + side0 * tt
                // never hang over the face: below the brows' height in front, run sideways along the forehead
                if p.z > H.z + 0.05 && p.y < H.y + 0.095 { nd.y = max(nd.y, 0.05); nd.x += (p.x >= H.x ? 0.6 : -0.6) }
                nd -= n * simd_dot(nd, n)                                // follow the head's surface
                d = simd_length(nd) > 1e-5 ? simd_normalize(nd) : d
                p += d * step
            }
            let base = UInt32(out.positions.count)
            for (i, (q, n)) in pts.enumerated() {
                let tt = Float(i) / Float(segs)
                let dirHere = i + 1 < pts.count ? simd_normalize(pts[i + 1].0 - q) : simd_normalize(q - pts[i - 1].0)
                var side = simd_cross(n, dirHere); if simd_length(side) < 1e-5 { side = SIMD3(1, 0, 0) }
                side = simd_normalize(side)
                // tent clusters: cards tilted about the strand so a lock has volume from every angle
                if tilt != 0 { side = simd_normalize(side * cos(tilt) + n * sin(tilt)) }
                let w = width * (1 - 0.15 * tt) / 2      // the pack's locks already taper toward the tips
                // cards curve slightly round the head across their width
                out.positions.append(q - side * w - n * w * 0.15)
                out.positions.append(q + side * w - n * w * 0.15)
                let vImg = card.v + card.h * tt
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(influence); out.influences.append(influence)
            }
            for i in 0..<UInt32(segs) {
                let a = base + i * 2
                out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
            }
        }

        // area-weighted root sampling over the scalp
        var cum: [Float] = []; var total: Float = 0
        for (a, b, c) in scalpTris {
            total += simd_length(simd_cross(body.positions[b] - body.positions[a], body.positions[c] - body.positions[a])) / 2
            cum.append(total)
        }
        func sampleRoot() -> (SIMD3<Float>, SIMD3<Float>, Int) {
            let r = rng.next() * total
            var lo = 0, hi = cum.count - 1
            while lo < hi { let m = (lo + hi) / 2; if cum[m] < r { lo = m + 1 } else { hi = m } }
            let (a, b, c) = scalpTris[lo]
            var u = rng.next(), v = rng.next(); if u + v > 1 { u = 1 - u; v = 1 - v }
            let p = body.positions[a] * (1 - u - v) + body.positions[b] * u + body.positions[c] * v
            let n = simd_normalize(nrm[a] * (1 - u - v) + nrm[b] * u + nrm[c] * v)
            return (p, n, a)
        }
        let areaCm2 = total * 10000 * hairDetailFactor            // Settings ▸ Hair card density (same shape and colour)
        // layers (counts scale with the scalp area): primary blocks the scalp, secondary adds volume,
        // tertiary thins out the surface, flyaways break the silhouette
        let layers: [(count: Int, offset: Float, width: ClosedRange<Float>, lenScale: Float, cards: [HairSheet.Card], jitter: Float, tent: Bool)] = [
            (Int(areaCm2 / 1.4), 0.0025, 0.010...0.016, 0.8, base, 0.15, false),        // dense base: blocks the scalp (narrow, short: no block at the parting)
            (Int(areaCm2 / 5.0), 0.007, 0.012...0.02, 0.95, locks, 0.25, true),         // locks (3 cards each)
            (Int(areaCm2 / 4.0), 0.009, 0.009...0.015, 0.92, secondary, 0.35, false),   // narrower overlapping locks
            (Int(areaCm2 / 6.0), 0.012, 0.006...0.011, 0.88, tertiary, 0.45, false),
            (Int(areaCm2 / 18), 0.014, 0.004...0.007, 1.05, fly.isEmpty ? tertiary : fly, 0.9, false),
        ]
        for layer in layers where !layer.cards.isEmpty {
            for _ in 0..<layer.count {
                let (p, n, vi) = sampleRoot()
                let f = flow(p)
                // faded sides and nape: narrow fine tufts mapped whole (their own fine tips read as a fade), not a
                // squeezed piece of a big lock (rectangles)
                let isFade = f.length < 0.02
                let pool = isFade ? tertiary : layer.cards
                let card = pool[Int(rng.next() * Float(pool.count)) % pool.count]
                let width = layer.width.lowerBound + rng.next() * (layer.width.upperBound - layer.width.lowerBound)
                let jittered = simd_normalize(f.dir + SIMD3(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * layer.jitter * 0.4)
                let w = isFade ? 0.005 + rng.next() * 0.003 : width
                if layer.tent && f.length >= 0.02 {
                    // a lock: opaque base card plus two lighter cards leaning over it like a tent (80.lv, CGMA project)
                    let card2 = layer.cards[Int(rng.next() * Float(layer.cards.count)) % layer.cards.count]
                    grow(root: p, rootN: n, dir0: jittered, length: f.length * layer.lenScale, lift: f.lift, offset: layer.offset,
                         width: w, card: card, jitter: layer.jitter, influence: body.influences[vi])
                    for sgn: Float in [-1, 1] {
                        grow(root: p + n * 0.001, rootN: n, dir0: jittered, length: f.length * layer.lenScale * 0.93, lift: f.lift, offset: layer.offset + 0.002,
                             width: w * 0.7, card: card2, jitter: layer.jitter, tilt: sgn * 0.45, influence: body.influences[vi])
                    }
                } else {
                    grow(root: p, rootN: n, dir0: jittered, length: f.length * layer.lenScale, lift: f.lift, offset: layer.offset,
                         width: w, card: card, jitter: layer.jitter, influence: body.influences[vi])
                }
            }
        }
        // extra fine tufts over the faded sides and back (a fade is dense short hair)
        if !tertiary.isEmpty {
            for _ in 0..<Int(areaCm2 / 1.2) {
                let (p, n, vi) = sampleRoot()
                let f = flow(p)
                guard f.length < 0.02 else { continue }
                let card = tertiary[Int(rng.next() * Float(tertiary.count)) % tertiary.count]
                grow(root: p, rootN: n, dir0: f.dir, length: f.length * (0.8 + rng.next() * 0.4), lift: 0, offset: 0.0015,
                     width: 0.004 + rng.next() * 0.003, card: card, jitter: 0.5, influence: body.influences[vi])
            }
        }
        // hairline: short narrow root cards along the scalp edge, combed with the flow, lying on the skin
        var edgeCount: [UInt64: Int] = [:]
        func key(_ i: Int, _ j: Int) -> UInt64 { (UInt64(min(i, j)) << 32) | UInt64(max(i, j)) }
        for (a, b, c) in scalpTris { for (i, j) in [(a, b), (b, c), (c, a)] { edgeCount[key(i, j), default: 0] += 1 } }
        if !short.isEmpty {
            for (k, n) in edgeCount where n == 1 {
                let i = Int(k >> 32), j = Int(k & 0xFFFFFFFF)
                let p0 = body.positions[i], p1 = body.positions[j]
                let per = max(1, Int(simd_length(p1 - p0) / 0.004))
                for s in 0..<per {
                    let p = p0 + (p1 - p0) * ((Float(s) + rng.next()) / Float(per))
                    let nn = simd_normalize(nrm[i] + nrm[j])
                    let f = flow(p)
                    let card = short[Int(rng.next() * Float(short.count)) % short.count]
                    grow(root: p - f.dir * 0.004, rootN: nn, dir0: f.dir, length: 0.008 + rng.next() * 0.01, lift: 0, offset: 0.001,
                         width: 0.006 + rng.next() * 0.004, card: card, jitter: 0.5, influence: body.influences[i])
                }
            }
        }
        if debugLog { print("MH_CARDHAIR", style, "cards", out.triangles.count / 6 / 4, "triangles", out.triangles.count / 3, String(format: "scalp %.0f cm²", areaCm2)) }
        return out.triangles.isEmpty ? nil : out
    }
}

// MARK: - Layered upgrade of the library hairstyles (Joseph, option 1)
//
// The library hairstyles keep their own shape: the original hair mesh becomes the solid base layer (darkened,
// so it reads as the shadowed hair underneath), and locks from Joseph's texture pack are grown over its outer
// surface, combed along the style's own flow — primary locks (three-card tents), narrower secondary locks,
// fine tertiary tufts and a few flyaways at the silhouette. Nothing about the style is invented.

extension MHCharacter {
    /// On for every library hairstyle when Settings ▸ Characters ▸ Layered hair is on.
    static var layeredHair: Bool { GraphicsSettingsStore.shared.effective.layeredHair || MHRenderCLI.layeredHair }

    static func layeredHairItem(_ shell: MHItem) -> MHItem {
        MHItem(id: "dmx_hair_layer_" + shell.id, name: shell.name + " (layered)", slot: "hair", gender: shell.gender,
               words: shell.words, file: "", diffuse: nil, normal: nil, transparent: true, license: "CC0 (DMX Studio)")
    }

    /// Position along each lock (0 root … 1 tip) per vertex of the last layered build, for the root fade-in.
    static var layeredFade: [Float] = []

    /// Vertex colour: alpha rises over the first fifth of each lock, so locks blend into the hair under them
    /// instead of starting with a hard edge (the dark rectangles in the first tests).
    static func fadeSource(_ t: [Float]) -> SCNGeometrySource {
        var c: [Float] = []; c.reserveCapacity(t.count * 4)
        for v in t { let a = min(1, v / 0.2); c += [1, 1, 1, a * a * (3 - 2 * a)] }
        return SCNGeometrySource(data: c.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: t.count,
                                 usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    }

    static func buildLayeredHair(shell: Mesh, heads: [SIMD3<Float>], lib: MHLibrary, seed: UInt64) -> Mesh? {
        guard let sheet = HairSheet.shared, let cr = crown(heads: heads, lib: lib),
              let hb = lib.bones.firstIndex(where: { $0.name == "head" }) else { return nil }
        let C = heads[hb] + SIMD3(0, 0.08, -0.01)
        var rng = FiberRandom(s: seed | 1)
        let all = Array(Set(shell.triangles.map(Int.init)))
        guard !all.isEmpty else { return nil }
        // Outer surface only: library hair is stacked sheets (inner layers, folded-back cards); growing on those
        // copied their flaws. Keep vertices within 7 mm of the outermost hair in their direction from the head.
        let bins = 64
        func bin(_ p: SIMD3<Float>) -> Int {
            let d = simd_normalize(p - C)
            let th = Int((acos(max(-1, min(1, d.y))) / .pi) * Float(bins / 2)), ph = Int(((atan2(d.z, d.x) + .pi) / (2 * .pi)) * Float(bins))
            return min(bins / 2 - 1, th) * bins + min(bins - 1, ph)
        }
        var maxR = [Float](repeating: 0, count: bins * bins / 2)
        for i in all { let b = bin(shell.positions[i]); maxR[b] = max(maxR[b], simd_length(shell.positions[i] - C)) }
        let outer = Set(all.filter { simd_length(shell.positions[$0] - C) > maxR[bin(shell.positions[$0])] - 0.007 })
        let used = Array(outer)
        guard used.count > 20 else { return nil }
        var sn = normals(shell.positions, shell.triangles)
        for i in used where simd_dot(sn[i], shell.positions[i] - C) < 0 { sn[i] = -sn[i] }
        // The style's own strand direction: from its texture (strands run along the cards' v), oriented away from
        // the crown, blended a little with the crown flow where the texture gives no clear direction.
        let uvDir = cardDirections(shell), crownDir = strandDirections(shell, crown: cr)
        var flowDir = crownDir
        for i in used {
            var u = uvDir[i]
            u -= sn[i] * simd_dot(u, sn[i])
            guard simd_length(u) > 0.3 else { continue }
            u = simd_normalize(u)
            if simd_dot(u, crownDir[i]) < 0 { u = -u }
            flowDir[i] = simd_normalize(u * 0.75 + crownDir[i] * 0.25)
        }
        // style size: strip length follows it (long hair gets long smooth locks)
        let ys = used.map { shell.positions[$0].y }
        let span = (ys.max() ?? 0) - (ys.min() ?? 0)
        let baseLen = min(0.16, max(0.04, span * 0.35))
        var grid: [SIMD3<Int32>: [Int]] = [:]
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.015).rounded(.down)), Int32((p.y / 0.015).rounded(.down)), Int32((p.z / 0.015).rounded(.down))) }
        for i in used { grid[cell(shell.positions[i]), default: []].append(i) }
        func nearest(_ p: SIMD3<Float>) -> (Int, Float)? {
            let c = cell(p); var best = -1; var bd: Float = .greatestFiniteMagnitude
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { let d = simd_length_squared(p - shell.positions[j]); if d < bd { bd = d; best = j } }
            } } }
            return best >= 0 ? (best, sqrt(bd)) : nil
        }
        // roots: area-weighted over the outward-facing triangles of the shell
        var tris: [(Int, Int, Int)] = []; var cum: [Float] = []; var total: Float = 0
        var t = 0
        while t + 2 < shell.triangles.count {
            let a = Int(shell.triangles[t]), b = Int(shell.triangles[t + 1]), c = Int(shell.triangles[t + 2]); t += 3
            guard outer.contains(a), outer.contains(b), outer.contains(c) else { continue }
            let pa = shell.positions[a], pb = shell.positions[b], pc = shell.positions[c]
            var fn = simd_cross(pb - pa, pc - pa); let area = simd_length(fn) / 2
            guard area > 0 else { continue }
            fn = simd_normalize(fn); let mid = (pa + pb + pc) / 3
            guard abs(simd_dot(fn, simd_normalize(mid - C))) > 0.25 else { continue }   // skip edge-on inner sheets
            total += area; cum.append(total); tris.append((a, b, c))
        }
        guard total > 0 else { return nil }
        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        var fade: [Float] = []
        func pick(_ pool: [HairSheet.Card]) -> HairSheet.Card { pool[Int(rng.next() * Float(pool.count)) % pool.count] }

        func grow(_ root: SIMD3<Float>, _ vi: Int, length: Float, offset: Float, width: Float, card: HairSheet.Card, jitter: Float, tilt: Float) {
            let segs = length > 0.08 ? 12 : 8
            var p = root + sn[vi] * offset
            var d = flowDir[vi]
            let wander = SIMD3<Float>(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * jitter
            var pts: [(SIMD3<Float>, SIMD3<Float>, Int)] = []
            var step = length / Float(segs)
            for i in 0...segs {
                let tt = Float(i) / Float(segs)
                var n = sn[vi]; var j = vi
                if let (k, dist) = nearest(p) {
                    j = k; n = sn[k]
                    // lie at this layer's height over the style's surface
                    let h = simd_dot(p - shell.positions[k], n)
                    p += n * (offset - h)
                    if dist > 0.025 { step = 0 }       // past the style's edge: the lock ends here
                } else { step = 0 }
                pts.append((p, n, j))
                // follow the style's flow there, with a little per-lock wander
                var nd = d * 0.4 + flowDir[j] * 0.6 + wander * tt * 0.5
                nd -= n * simd_dot(nd, n)
                d = simd_length(nd) > 1e-5 ? simd_normalize(nd) : d
                p += d * step
            }
            let base = UInt32(out.positions.count)
            for (i, (q, n, j)) in pts.enumerated() {
                let tt = Float(i) / Float(segs)
                var dirHere = i + 1 < pts.count ? pts[i + 1].0 - q : q - pts[max(0, i - 1)].0
                if simd_length(dirHere) < 1e-6 { dirHere = d }
                dirHere = simd_normalize(dirHere)
                var side = simd_cross(n, dirHere); if simd_length(side) < 1e-5 { side = SIMD3(1, 0, 0) }
                side = simd_normalize(side)
                if tilt != 0 { side = simd_normalize(side * cos(tilt) + n * sin(tilt)) }
                let w = width * (1 - 0.15 * tt) / 2
                out.positions.append(q - side * w); out.positions.append(q + side * w)
                // these locks start part-way down the hair: skip the tile's dark root band
                let vImg = card.v + card.h * (0.12 + 0.88 * tt)
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(shell.influences[j]); out.influences.append(shell.influences[j])
                fade.append(tt); fade.append(tt)
            }
            for i in 0..<UInt32(segs) {
                let a = base + i * 2
                out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
            }
        }
        // no locks starting in front of the face (they hung over it as hard strips)
        func overFace(_ p: SIMD3<Float>) -> Bool { p.z > heads[hb].z + 0.05 && p.y < heads[hb].y + 0.11 }
        func sample() -> (SIMD3<Float>, Int) {
            let r = rng.next() * total
            var lo = 0, hi = cum.count - 1
            while lo < hi { let m = (lo + hi) / 2; if cum[m] < r { lo = m + 1 } else { hi = m } }
            let (a, b, c) = tris[lo]
            var u = rng.next(), v = rng.next(); if u + v > 1 { u = 1 - u; v = 1 - v }
            let p = shell.positions[a] * (1 - u - v) + shell.positions[b] * u + shell.positions[c] * v
            if overFace(p) { return sample() }
            return (p, u > 0.5 ? b : (v > 0.5 ? c : a))
        }
        let cm2 = total * 10000 * hairDetailFactor
        let budget: Float = 2400                       // cards (High: within the 8–20 k triangle target)
        let scale = min(1, budget / max(1, cm2 / 4 + cm2 / 6 * 3 + cm2 / 9 + cm2 / 45))
        let primary = sheet.role("Primary Layer"), secondary = sheet.role("Secondary Layer")
        let tertiary = sheet.role("Tertiary Layer"), fly = sheet.role("Flyaways")
        for _ in 0..<Int(cm2 / 6 * scale) {           // primary locks as three-card tents
            let (p, vi) = sample(); let len = baseLen * (0.8 + rng.next() * 0.5), w = 0.012 + rng.next() * 0.006
            grow(p, vi, length: len, offset: 0.002, width: w, card: pick(primary), jitter: 0.12, tilt: 0)
            for sg: Float in [-1, 1] { grow(p, vi, length: len * 0.93, offset: 0.003, width: w * 0.7, card: pick(primary), jitter: 0.15, tilt: sg * 0.3) }
        }
        for _ in 0..<Int(cm2 / 4 * scale) {
            let (p, vi) = sample()
            grow(p, vi, length: baseLen * (0.7 + rng.next() * 0.5), offset: 0.0045, width: 0.008 + rng.next() * 0.005, card: pick(secondary), jitter: 0.2, tilt: 0)
        }
        for _ in 0..<Int(cm2 / 9 * scale) {
            let (p, vi) = sample()
            grow(p, vi, length: baseLen * (0.5 + rng.next() * 0.4), offset: 0.006, width: 0.005 + rng.next() * 0.004, card: pick(tertiary), jitter: 0.3, tilt: 0)
        }
        for _ in 0..<Int(cm2 / 45 * scale) {
            let (p, vi) = sample()
            grow(p, vi, length: baseLen * (0.5 + rng.next() * 0.5), offset: 0.008, width: 0.004 + rng.next() * 0.003, card: pick(fly), jitter: 0.6, tilt: 0)
        }
        layeredFade = fade
        if debugLog { print("MH_LAYERED cards", out.triangles.count / 16, "triangles", out.triangles.count / 3, String(format: "style surface %.0f cm²", total * 10000)) }
        return out.triangles.isEmpty ? nil : out
    }
}
