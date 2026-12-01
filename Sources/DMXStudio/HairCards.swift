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
    static var cardStyles: [String] { cardStyleOrder }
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
    /// A DMX hairstyle preset: parting, how far the hair falls (to a hemline, or a length), fringe, ponytail.
    struct CardStyleSpec {
        var part: Float? = 0.03          // parting x offset from the head centre (nil: combed straight back)
        var hem: Float? = nil            // hemline height below the head joint (m): hair grows down to it
        var backHemExtra: Float = 0      // the back falls this much lower than the sides
        var topLen: Float = 0.06, sideLen: Float = 0.03, backLen: Float = 0.035   // when there is no hemline
        var fringe: Float? = nil         // bangs: fall to this height above the head joint (brows ≈ 0.085)
        var lift: Float = 0.008          // volume at the roots
        var ponytail = false
        var tail: Float = 0.25           // ponytail length below the tie
        var gravity: Float = 0.35        // how soon free hair turns downward
    }

    static let cardSpecs: [String: CardStyleSpec] = [
        "Buzz": CardStyleSpec(part: nil, topLen: 0.012, sideLen: 0.008, backLen: 0.008, lift: 0.002, gravity: 0.1),
        "Short Crop": CardStyleSpec(part: 0.03, topLen: 0.055, sideLen: 0.022, backLen: 0.028, lift: 0.01, gravity: 0.2),
        "Side-Swept Bob": CardStyleSpec(part: 0.035, hem: 0.035, backHemExtra: -0.02, lift: 0.01, gravity: 0.45),
        "Fringe Bob": CardStyleSpec(part: nil, hem: 0.035, backHemExtra: -0.01, fringe: 0.088, lift: 0.01, gravity: 0.45),
        "Long Straight": CardStyleSpec(part: 0.0, hem: 0.32, backHemExtra: 0.04, lift: 0.008, gravity: 0.55),
        "Ponytail": CardStyleSpec(part: nil, lift: 0.004, ponytail: true, tail: 0.26, gravity: 0.6),
    ]
    /// Presets offered in the Hairstyle picker (ideas from the old styles; built only from the new hair textures).
    static let cardStyleOrder = ["Short Crop", "Buzz", "Side-Swept Bob", "Fringe Bob", "Long Straight", "Ponytail"]

    /// The Hair setting (Short, Long …) mapped to a new preset (no old hair assets are used).
    static func cardStyle(for h: PerformerHair) -> String? {
        switch h {
        case .bald: return nil
        case .shaved: return "Buzz"
        case .short, .spiked: return "Short Crop"
        case .swept: return "Side-Swept Bob"
        case .long: return "Long Straight"
        case .ponytail: return "Ponytail"
        case .curly: return "Short Crop"          // curls: a curl preset comes with the curl tiles
        }
    }

    /// Scalp triangles of the last card hair build (the hair-coloured scalp layer covers exactly these).
    static var lastCardScalp: [UInt32] = []

    static func buildCardHair(_ style: String, body: Mesh, heads: [SIMD3<Float>], lib: MHLibrary, seed: UInt64) -> Mesh? {
        guard let sheet = HairSheet.shared, let hb = lib.bones.firstIndex(where: { $0.name == "head" }) else { return nil }
        let spec = cardSpecs[style] ?? cardSpecs["Short Crop"]!
        let H = heads[hb]
        let nrm = normals(body.positions, body.triangles)
        var rng = FiberRandom(s: seed | 1)

        func onScalp(_ q: SIMD3<Float>) -> Bool {
            if q.y < H.y + 0.01 { return false }
            if q.z > H.z + 0.03 { return q.y > H.y + 0.102 }                                   // front hairline
            if abs(q.x - H.x) > 0.06 && q.z > H.z - 0.035 && q.y < H.y + 0.085 { return false }  // ears
            if q.z < H.z - 0.01 { return q.y > H.y + 0.015 }                                     // nape
            return q.y > H.y + 0.06
        }
        var scalpTris: [(Int, Int, Int)] = []
        var t = 0
        while t + 2 < body.triangles.count {
            let a = Int(body.triangles[t]), b = Int(body.triangles[t + 1]), c = Int(body.triangles[t + 2]); t += 3
            if onScalp(body.positions[a]) && onScalp(body.positions[b]) && onScalp(body.positions[c]) { scalpTris.append((a, b, c)) }
        }
        guard !scalpTris.isEmpty else { return nil }
        lastCardScalp = scalpTris.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] }
        // skin lookup over head, neck and shoulders (long hair falls over them)
        var grid: [SIMD3<Int32>: [Int]] = [:]
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down))) }
        for i in Set(body.triangles.map(Int.init)) where body.positions[i].y > H.y - 0.5 { grid[cell(body.positions[i]), default: []].append(i) }
        func nearest(_ p: SIMD3<Float>) -> Int? {
            let c = cell(p); var best = -1; var bd: Float = .greatestFiniteMagnitude
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { let d = simd_length_squared(p - body.positions[j]); if d < bd { bd = d; best = j } }
            } } }
            return best >= 0 ? best : nil
        }
        let tie = H + SIMD3<Float>(0, 0.075, -0.105)           // ponytail tie: high on the back of the head

        func isFringe(_ q: SIMD3<Float>) -> Bool { q.z > H.z + 0.02 && abs(q.x - H.x) < 0.055 && q.y > H.y + 0.09 }
        /// Combing direction at a root (along the scalp, before gravity).
        func comb(_ q: SIMD3<Float>) -> SIMD3<Float> {
            let front = q.z > H.z + 0.03
            if spec.ponytail { return simd_normalize(tie - q) }
            if spec.fringe != nil, isFringe(q) { return simd_normalize(SIMD3(0, -0.2, 1)) }   // bangs fall forward
            if let part = spec.part {
                let side: Float = q.x >= H.x + part ? 1 : -1
                return simd_normalize(SIMD3(side, -0.25, front ? 0.15 : -0.35))
            }
            // no parting: away from the crown
            let crownPt = H + SIMD3<Float>(0, 0.16, -0.02)
            var d = q - crownPt; d.y = min(d.y, 0)
            return simd_length(d) > 1e-5 ? simd_normalize(d) : SIMD3(0, -1, 0)
        }
        /// How long the hair from this root is, and where it stops.
        func reach(_ q: SIMD3<Float>) -> (length: Float, hemY: Float?) {
            if spec.ponytail { return (simd_length(tie - q) + spec.tail, nil) }
            if let f = spec.fringe, isFringe(q) { return (0.2, H.y + f) }
            if let hem = spec.hem {
                let back = min(1, max(0, (H.z - q.z) / 0.08))
                return (0.6, H.y - hem - spec.backHemExtra * back)
            }
            let top = q.y > H.y + 0.12, back = q.z < H.z - 0.02
            return (top ? spec.topLen : (back ? spec.backLen : spec.sideLen), nil)
        }

        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        let base = sheet.role("Base Layer"), locks = sheet.role("Primary Layer"), secondary = sheet.role("Secondary Layer")
        let tertiary = sheet.role("Tertiary Layer"), fly = sheet.role("Flyaways")
        func pick(_ pool: [HairSheet.Card]) -> HairSheet.Card { pool[Int(rng.next() * Float(pool.count)) % pool.count] }

        /// One card: from the root along the scalp, then falling, staying outside head, neck and shoulders.
        func grow(root: SIMD3<Float>, rootN: SIMD3<Float>, offset: Float, width: Float, card: HairSheet.Card, jitter: Float,
                  lenScale: Float, tilt: Float = 0, influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>)) {
            let r = reach(root)
            let length = r.length * lenScale
            guard length > 0.004 else { return }
            let step: Float = length < 0.03 ? length / 3 : 0.012
            let maxSegs = max(3, Int((length / step).rounded(.up)))
            var p = root + rootN * offset
            var d = comb(root); d -= rootN * simd_dot(rootN, d); d = simd_length(d) > 1e-5 ? simd_normalize(d) : SIMD3(0, -1, 0)
            let wander = SIMD3<Float>(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * jitter
            var pts: [(SIMD3<Float>, SIMD3<Float>)] = []
            var travelled: Float = 0
            var tied = false
            for i in 0...maxSegs {
                var n = rootN
                if let j = nearest(p) {
                    n = nrm[j]
                    let h = simd_dot(p - body.positions[j], n)
                    let near = travelled < 0.05
                    let want = offset + (near ? spec.lift * sin(min(1, travelled / 0.03) * .pi / 2) : 0.004)
                    if h < want { p += n * (want - h) }
                    else if near && h > want + 0.003 { p -= n * (h - want - 0.003) }     // on the scalp it lies on the head
                }
                pts.append((p, n))
                if let hem = r.hemY, p.y <= hem, i > 0 { break }
                if i == maxSegs { break }
                // ponytail: once at the tie, the hair falls from it
                if spec.ponytail && !tied && simd_length(p - tie) < 0.025 {
                    // gathered at the tie: every strand leaves from the band
                    tied = true
                    p = tie + SIMD3(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * 0.018
                }
                var nd = tied ? SIMD3<Float>(0, -1, -0.12) : d
                let g = min(1, travelled / max(0.01, spec.gravity * 0.12))
                nd += SIMD3(0, -1, 0) * g * (spec.hem != nil || spec.ponytail ? 0.8 : 0.25) + wander * 0.3
                // in front of the face, hair moves to the side instead of over it (fringe excepted)
                if !(spec.fringe != nil && isFringe(root)) && p.z > H.z + 0.05 && p.y < H.y + 0.1 { nd.x += (p.x >= H.x ? 0.8 : -0.8); nd.z -= 0.3 }
                // below the head, long hair falls in toward the body (covers the nape instead of hanging off it)
                if p.y < H.y - 0.02 { let toAxis = SIMD3<Float>(H.x - p.x, 0, H.z - 0.02 - p.z); nd += toAxis * 2.5 }
                if let j = nearest(p) { let n2 = nrm[j]; let dn = simd_dot(nd, n2); if dn < 0 { nd -= n2 * dn } }
                d = simd_length(nd) > 1e-5 ? simd_normalize(nd) : d
                let s = min(step, length - travelled)
                p += d * s; travelled += s
            }
            guard pts.count > 1 else { return }
            let segs = pts.count - 1
            let baseIdx = UInt32(out.positions.count)
            for (i, (q, n)) in pts.enumerated() {
                let tt = Float(i) / Float(segs)
                var dirHere = i + 1 < pts.count ? pts[i + 1].0 - q : q - pts[i - 1].0
                dirHere = simd_length(dirHere) > 1e-6 ? simd_normalize(dirHere) : SIMD3(0, -1, 0)
                var side = simd_cross(n, dirHere); if simd_length(side) < 1e-5 { side = SIMD3(1, 0, 0) }
                side = simd_normalize(side)
                if tilt != 0 { side = simd_normalize(side * cos(tilt) + n * sin(tilt)) }
                let w = width * (1 - 0.2 * tt) / 2
                out.positions.append(q - side * w); out.positions.append(q + side * w)
                let vImg = card.v + card.h * tt
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(influence); out.influences.append(influence)
            }
            for i in 0..<UInt32(segs) {
                let a = baseIdx + i * 2
                out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
            }
        }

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
        let cm2 = total * 10000 * hairDetailFactor
        let short = spec.hem == nil && !spec.ponytail
        // inside out: base layer (blocks the scalp), primary locks as three-card tents, secondary, tertiary, flyaways
        for _ in 0..<Int(cm2 / 1.3) {
            let (p, n, vi) = sampleRoot()
            grow(root: p, rootN: n, offset: 0.002, width: 0.012 + rng.next() * 0.006, card: pick(base), jitter: 0.08, lenScale: 0.92, influence: body.influences[vi])
        }
        for _ in 0..<Int(cm2 / 4) {
            let (p, n, vi) = sampleRoot()
            let w: Float = short ? 0.012 : 0.02
            grow(root: p, rootN: n, offset: 0.004, width: w, card: pick(locks), jitter: 0.12, lenScale: 1, influence: body.influences[vi])
            for sg: Float in [-1, 1] {
                grow(root: p, rootN: n, offset: 0.005, width: w * 0.7, card: pick(locks), jitter: 0.15, lenScale: 0.95, tilt: sg * 0.3, influence: body.influences[vi])
            }
        }
        for _ in 0..<Int(cm2 / 3) {
            let (p, n, vi) = sampleRoot()
            grow(root: p, rootN: n, offset: 0.006, width: short ? 0.008 : 0.012, card: pick(secondary), jitter: 0.2, lenScale: 0.97, influence: body.influences[vi])
        }
        for _ in 0..<Int(cm2 / 5) {
            let (p, n, vi) = sampleRoot()
            grow(root: p, rootN: n, offset: 0.007, width: 0.006, card: pick(tertiary), jitter: 0.3, lenScale: 0.9 + rng.next() * 0.15, influence: body.influences[vi])
        }
        for _ in 0..<Int(cm2 / 30) {
            let (p, n, vi) = sampleRoot()
            grow(root: p, rootN: n, offset: 0.009, width: 0.005, card: pick(fly), jitter: 0.6, lenScale: 0.8 + rng.next() * 0.3, influence: body.influences[vi])
        }
        // hairline: fine tufts along the edge of the scalp, combed with the style, lying on the skin
        var edgeCount: [UInt64: Int] = [:]
        func key(_ i: Int, _ j: Int) -> UInt64 { (UInt64(min(i, j)) << 32) | UInt64(max(i, j)) }
        for (a, b, c) in scalpTris { for (i, j) in [(a, b), (b, c), (c, a)] { edgeCount[key(i, j), default: 0] += 1 } }
        for (k, n) in edgeCount where n == 1 {
            let i = Int(k >> 32), j = Int(k & 0xFFFFFFFF)
            let p0 = body.positions[i], p1 = body.positions[j]
            let per = max(1, Int(simd_length(p1 - p0) / 0.005))
            for s in 0..<per {
                let p = p0 + (p1 - p0) * ((Float(s) + rng.next()) / Float(per))
                grow(root: p, rootN: simd_normalize(nrm[i] + nrm[j]), offset: 0.001, width: 0.006, card: pick(tertiary), jitter: 0.4,
                     lenScale: short ? 0.6 : 0.3, influence: body.influences[i])
            }
        }
        if debugLog { print("MH_CARDHAIR", style, "triangles", out.triangles.count / 3, String(format: "scalp %.0f cm²", total * 10000)) }
        return out.triangles.isEmpty ? nil : out
    }
}
