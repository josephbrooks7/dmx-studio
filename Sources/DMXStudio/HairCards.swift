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
        let styleName = cardStyles.first { cardHairItem($0).id == item.id } ?? ""
        m.diffuse.contents = (sheet(for: styleName) ?? HairSheet.shared)?.image(tone: base) ?? base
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
    // MARK: Guide-curve hairstyles (Joseph's references: curves placed on the scalp, strips follow the curves)

    enum Fall { case straight, waves(amp: Float, period: Float), curls(radius: Float, period: Float), crimp }

    struct GuideStyle {
        var name: String
        var pack: String? = nil            // texture pack (nil: newest)
        var part: Float? = 0.035           // parting x from the head centre (nil: no parting)
        var backTie = false                // everything combed back to a tie (ponytail)
        var braids = false                 // crown braids from the temples to the tie
        var wisps = false                  // loose face-framing strands at the temples
        var combBack = false               // combed up and back off the face (textured crop)
        var hem: Float = 0.3               // sides end this far below the head joint (m)
        var backExtra: Float = 0.04        // the back falls this much further
        var shortTop: Float? = nil         // short hair: length on top (no hem)
        var shortSide: Float = 0.02
        var fringeTo: Float? = nil         // fringe ends at this height above the head joint
        var volume: Float = 0.006          // how far the hair stands off the head
        var fall: Fall = .straight
        var endTurn: Float = 0             // ends turn under (+) or flip out (-), radians
        var tail: Float = 0.38             // ponytail length
        var bun = false                    // tied high at the back of the crown and coiled into a loose bun
        var flyaways: Float = 0.12         // share of locks with a stray strand lifting off
        var jitter: Float = 0.08           // how unevenly each lock is combed (tousled > 0.2)
        var tiles: (base: String, lock: String, top: String, fly: String) = ("Base Layer", "Primary Layer", "Secondary Layer", "Flyaways")
    }

    static let guideStyles: [String: GuideStyle] = {
        var d: [String: GuideStyle] = [:]
        // Long, deep side part: smooth on top, past the shoulders, big soft waves turning under at the ends
        d["Side-Part Waves"] = GuideStyle(name: "Side-Part Waves", part: 0.045, hem: 0.33, backExtra: 0.05, volume: 0.007,
                                          fall: .waves(amp: 0.018, period: 0.11), endTurn: 0.6)
        // Collarbone length, centre part, loose bends, flipped ends
        d["Collarbone Cut"] = GuideStyle(name: "Collarbone Cut", part: 0.0, hem: 0.2, backExtra: 0.0, volume: 0.006,
                                         fall: .waves(amp: 0.01, period: 0.09), endTurn: -0.5)
        // Long curls with a curly fringe: big volume, curls root to tip
        d["Curly Fringe"] = GuideStyle(name: "Curly Fringe", pack: "DMX Studio Original Hair Texture Pack", part: nil, hem: 0.3,
                                       backExtra: 0.03, fringeTo: 0.085, volume: 0.02, fall: .curls(radius: 0.012, period: 0.05),
                                       tiles: ("defined_curl", "defined_curl", "curl_edge", "tight_coil"))
        // Crown braids from the temples into a long crimped ponytail, face-framing wisps
        d["Braided Ponytail"] = GuideStyle(name: "Braided Ponytail", part: nil, backTie: true, braids: true, wisps: true, volume: 0.003,
                                           fall: .crimp, tail: 0.42)
        // Short crop: combed forward and over from a side part, tapered back and sides
        d["Short Crop"] = GuideStyle(name: "Short Crop", part: 0.035, shortTop: 0.06, shortSide: 0.018, volume: 0.008)
        // From the video-game references: textured crop with faded sides, short side-swept bob, sleek pulled-back
        d["Textured Crop"] = GuideStyle(name: "Textured Crop", part: nil, combBack: true, shortTop: 0.07, shortSide: 0.02, volume: 0.016)
        d["Side-Swept Bob"] = GuideStyle(name: "Side-Swept Bob", part: 0.045, hem: 0.06, backExtra: -0.05, volume: 0.009,
                                         fall: .waves(amp: 0.004, period: 0.12), endTurn: 0.35)
        d["Pulled Back"] = GuideStyle(name: "Pulled Back", part: 0.03, backTie: true, wisps: true, volume: 0.003, fall: .waves(amp: 0.006, period: 0.1), tail: 0.14)
        // From the Schell Games real-time hair demo: layered medium cut, deep part, lift at the crown, a long
        // side-swept fringe falling past the cheek, ends flicking out in uneven layers
        d["Layered Side Fringe"] = GuideStyle(name: "Layered Side Fringe", part: 0.05, hem: 0.14, backExtra: 0.01, volume: 0.013,
                                              fall: .waves(amp: 0.006, period: 0.1), endTurn: -0.25)
        // From the Overkill's The Walking Dead references (Johan Lithvall): a tousled swept-back men's cut with stray
        // strands lifting off the top; a layered shoulder-length shag with choppy bangs; a messy bun at the back of
        // the crown with loose pieces at the temples
        d["Tousled Swept Back"] = GuideStyle(name: "Tousled Swept Back", part: nil, combBack: true, shortTop: 0.11, shortSide: 0.035,
                                             volume: 0.02, flyaways: 0.4, jitter: 0.34)
        d["Layered Shag"] = GuideStyle(name: "Layered Shag", part: 0.02, hem: 0.17, backExtra: 0.01, fringeTo: 0.08, volume: 0.012,
                                       fall: .waves(amp: 0.005, period: 0.12), endTurn: -0.15, flyaways: 0.35, jitter: 0.16)
        d["Messy Bun"] = GuideStyle(name: "Messy Bun", part: nil, backTie: true, wisps: true, volume: 0.01, fall: .straight,
                                    bun: true, flyaways: 0.45, jitter: 0.18)
        return d
    }()
    static let cardStyleOrder = ["Side-Part Waves", "Layered Side Fringe", "Layered Shag", "Messy Bun", "Tousled Swept Back", "Collarbone Cut", "Side-Swept Bob", "Pulled Back", "Braided Ponytail", "Curly Fringe", "Textured Crop", "Short Crop"]

    static func cardStyle(for h: PerformerHair) -> String? {
        switch h {
        case .bald: return nil
        case .short, .spiked, .shaved: return "Short Crop"
        case .swept: return "Collarbone Cut"
        case .long: return "Side-Part Waves"
        case .ponytail: return "Braided Ponytail"
        case .curly: return "Curly Fringe"
        }
    }

    /// The texture pack a style uses.
    static func sheet(for style: String) -> HairSheet? {
        if let p = guideStyles[style]?.pack, let s = HairSheet.all.first(where: { $0.name == p }) { return s }
        return HairSheet.shared
    }

    /// Scalp triangles of the last card hair build (the hair-coloured scalp layer covers exactly these).
    static var lastCardScalp: [UInt32] = []
    /// Per-vertex value of the last card hair build (1 = full colour; under-layers and roots darker).
    static var lastCardShade: [Float] = []

    /// Vertex colours from the shade values (SceneKit multiplies the hair texture by them).
    static func cardShadeSource(_ shades: [Float]) -> SCNGeometrySource {
        var flat: [Float] = []; flat.reserveCapacity(shades.count * 4)
        for v in shades { flat += [v, v, v, 1] }
        return SCNGeometrySource(data: flat.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: shades.count,
                                 usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    }

    static func buildCardHair(_ styleName: String, body: Mesh, heads: [SIMD3<Float>], lib: MHLibrary, seed: UInt64) -> Mesh? {
        guard let style = guideStyles[styleName], let sheet = sheet(for: styleName),
              let hb = lib.bones.firstIndex(where: { $0.name == "head" }) else { return nil }
        let H = heads[hb]
        let C = H + SIMD3<Float>(0, 0.075, -0.01)              // centre of the cranium
        let nrm = normals(body.positions, body.triangles)
        var rng = FiberRandom(s: seed | 1)
        func rnd(_ a: Float, _ b: Float) -> Float { a + (b - a) * rng.next() }

        // Head surface: outermost skin radius per direction from the centre (the hair's "head shell")
        let bins = 72
        func bin(_ d: SIMD3<Float>) -> Int {
            let th = Int((acos(max(-1, min(1, d.y))) / .pi) * Float(bins / 2)), ph = Int(((atan2(d.z, d.x) + .pi) / (2 * .pi)) * Float(bins))
            return min(bins / 2 - 1, th) * bins + min(bins - 1, ph)
        }
        var radius = [Float](repeating: 0, count: bins * bins / 2)
        let used = Set(body.triangles.map(Int.init))
        for i in used {
            let q = body.positions[i]
            guard q.y > H.y - 0.07, simd_length(q - C) < 0.17 else { continue }
            // the skull only: the nose, brows and cheeks made the shell bulge in front of the face, so a fringe
            // projected onto it floated out at nose depth (a dark bar across the eye)
            if q.z > H.z + 0.03 && q.y < H.y + 0.08 { continue }
            let b = bin(simd_normalize(q - C)); radius[b] = max(radius[b], simd_length(q - C))
        }
        for _ in 0..<10 {    // fill empty bins from neighbours (the face directions take the forehead's)
            for b in radius.indices where radius[b] == 0 {
                let r = b / bins, c = b % bins
                var acc: Float = 0, n: Float = 0
                for (dr, dc) in [(0, 1), (0, -1), (1, 0), (-1, 0)] {
                    let rr = r + dr, cc = (c + dc + bins) % bins
                    guard rr >= 0, rr < bins / 2 else { continue }
                    let v = radius[rr * bins + cc]; if v > 0 { acc += v; n += 1 }
                }
                if n > 0 { radius[b] = acc / n }
            }
        }
        func R(_ d: SIMD3<Float>) -> Float { let r = radius[bin(d)]; return r > 0 ? r : 0.085 }
        func onHead(_ p: SIMD3<Float>, _ off: Float) -> SIMD3<Float> { let d = simd_normalize(p - C); return C + d * (R(d) + off) }

        // body collision below the head (neck, shoulders, chest)
        var grid: [SIMD3<Int32>: [Int]] = [:]
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down))) }
        for i in used where body.positions[i].y > H.y - 0.55 && body.positions[i].y < H.y + 0.02 { grid[cell(body.positions[i]), default: []].append(i) }
        func pushOut(_ p: inout SIMD3<Float>, _ gap: Float) {
            let c = cell(p); var best = -1; var bd: Float = .greatestFiniteMagnitude
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] { let d = simd_length_squared(p - body.positions[j]); if d < bd { bd = d; best = j } }
            } } }
            guard best >= 0 else { return }
            let n = nrm[best], h = simd_dot(p - body.positions[best], n)
            if h < gap { p += n * (gap - h) }
        }
        // keep outside the head shell too (hair passing over the ears and the back of the skull)
        func keepOffHead(_ p: inout SIMD3<Float>, _ off: Float) {
            let d = simd_normalize(p - C), r = simd_length(p - C), want = R(d) + off
            if r < want && p.y > H.y - 0.06 { p = C + d * want }
        }

        // Scalp: where hair grows
        // Hairline measured on the scalp debug render: the head joint sits at the top of the ears, so the nape is
        // ~4.5 cm below it (the old heights stopped the hair at ear level all round the back)
        func onScalp(_ q: SIMD3<Float>) -> Bool {
            if q.y < H.y - 0.045 { return false }
            if q.z > H.z + 0.03 {
                // front hairline: highest in the middle, curving down at the temples to just above the ear
                let k = min(1, max(0, (abs(q.x - H.x) - 0.03) / 0.04))
                return q.y > H.y + 0.102 - 0.08 * k
            }
            if abs(q.x - H.x) > 0.064 && q.z > H.z - 0.06 && q.z < H.z + 0.022 && q.y < H.y + 0.024 { return false }  // ears (the whole ear, top included)
            if q.z < C.z - 0.015 { return q.y > H.y - 0.045 }                                    // back of the skull, to the nape
            if q.z < H.z - 0.035 { return q.y > H.y - 0.02 }                                     // behind the ears
            if q.z > H.z + 0.02 { return q.y > H.y + 0.02 }                                      // temples / sideburns
            return q.y > H.y + 0.012                                                             // above the ears
        }
        var scalpTris: [(Int, Int, Int)] = []
        var t = 0
        while t + 2 < body.triangles.count {
            let a = Int(body.triangles[t]), b = Int(body.triangles[t + 1]), c = Int(body.triangles[t + 2]); t += 3
            let on = (onScalp(body.positions[a]) ? 1 : 0) + (onScalp(body.positions[b]) ? 1 : 0) + (onScalp(body.positions[c]) ? 1 : 0)
            let front = max(body.positions[a].z, body.positions[b].z, body.positions[c].z) > H.z + 0.03
            if on == 3 || (on == 2 && !front) { scalpTris.append((a, b, c)) }
        }
        guard !scalpTris.isEmpty else { return nil }
        // the painted cap stays back from the face hairline: its triangle edge showed as steps at the temples (the
        // strands cover the front on their own)
        lastCardScalp = scalpTris.filter { t in
            ![t.0, t.1, t.2].contains { i in let q = body.positions[i]; return q.z > H.z + 0.015 && q.y < H.y + 0.14 }
        }.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] }
        var scalpPts: [Int] = Array(Set(scalpTris.flatMap { [$0.0, $0.1, $0.2] }))
        scalpPts.sort()

        let tieDir = style.bun ? simd_normalize(SIMD3<Float>(0, 0.6, -1)) : SIMD3<Float>(0, 0, -1)
        let tie = C + tieDir * (R(tieDir) + 0.01) + (style.bun ? .zero : SIMD3(0, 0.01, 0))
        let partX = style.part.map { H.x + $0 }

        /// The face is never covered (only a fringe may reach the brows): hair in front of the face moves out to
        /// the side of it.
        func clearFace(_ p: inout SIMD3<Float>) {
            let halfW: Float = 0.072
            guard p.z > H.z + 0.015, p.y < H.y + 0.095, p.y > H.y - 0.12, abs(p.x - H.x) < halfW else { return }
            p.x = H.x + (p.x >= H.x ? halfW : -halfW)
        }

        var lastFallStart = 0
        /// The guide curve for a root: along the head (combed), then falling (gravity, waves), ends turned.
        func guideCurve(_ root: SIMD3<Float>, off: Float, lengthScale: Float, jitter: SIMD3<Float> = .zero) -> [SIMD3<Float>] {
            var pts: [SIMD3<Float>] = []
            lastFallStart = 10_000            // no fall (fringe, short hair): nothing to gather into locks
            let front = root.z > H.z + 0.03
            let fringe = style.fringeTo != nil && front && abs(root.x - H.x) < 0.055 && root.y > H.y + 0.095
            // choppy fringe: each piece ends at its own height (one height read as a hard straight bar)
            let fringeEnd = (style.fringeTo ?? 0.09) + rnd(-0.014, 0.012)
            var p = onHead(root, off)
            pts.append(p)
            let step: Float = 0.01
            // 1. Combed over the head
            var travelled: Float = 0
            let shortLen = style.shortTop.map { top -> Float in
                if root.y < H.y { return style.shortSide * (0.45 + 0.55 * max(0, (root.y - H.y + 0.045) / 0.045)) }   // the nape: short, lying flat
                return root.y > H.y + 0.12 ? top : style.shortSide + (top - style.shortSide) * max(0, (root.y - H.y - 0.03) / 0.09)
            }
            let maxLen: Float = (shortLen ?? 1.2) * lengthScale
            var onSkull = true
            var lastDir = SIMD3<Float>(0, -1, 0)
            while travelled < maxLen && pts.count < 160 {
                let d = simd_normalize(p - C)
                var want: SIMD3<Float>
                if style.combBack {
                    want = SIMD3(0, front ? 0.35 : -0.2, -1)                           // up and back off the face
                } else if style.backTie {
                    want = tie - p                                                     // to the tie
                } else if fringe {
                    want = SIMD3(0, -0.15, 1)                                          // bangs forward
                } else if let px = partX {
                    let side: Float = p.x >= px ? 1 : -1
                    // from the parting, across and down the side of the head; at the front the big side sweeps
                    // over the forehead toward the far temple
                    let bigSide: Float = (style.part ?? 0) > 0 ? -1 : 1
                    let sweep: Float = front && side == bigSide ? 0.6 : 0
                    // the parting only splits the hair at the front and top: at the back it all falls down (else a gap
                    // opened down the middle of the back)
                    let sideAmt = min(1, max(0, (p.z - (H.z - 0.07)) / 0.09))
                    want = SIMD3(side * (1 - sweep * 0.3) * sideAmt, -0.55 - 0.4 * (1 - sideAmt), front ? 0.25 - sweep : -0.35)
                } else {
                    var w = p - (C + SIMD3(0, 0.1, -0.02)); w.y = min(w.y, -0.02); want = w      // away from the crown
                    // at the front (outside the fringe) hair goes to the sides, never down over the face
                    if front { want = SIMD3(p.x >= H.x ? 1 : -1, -0.4, -0.3) }
                }
                if style.backTie && simd_length(tie - p) < 0.02 { break }
                // each lock combs a little differently (a uniform comb read as a moulded shell from behind)
                want = simd_length(want) > 1e-5 ? simd_normalize(want) + jitter : want
                // follow the surface: tangent component only
                want -= d * simd_dot(want, d)
                if simd_length(want) < 1e-5 { want = SIMD3(0, -1, 0) - d * d.y }
                let dir = simd_normalize(want)
                lastDir = dir
                p = p + dir * step
                travelled += step
                // volume rises from the root, then the hair lies on the hair under it
                let v = off + style.volume * min(1, travelled / 0.04)
                p = onHead(p, v)
                pts.append(p)
                if fringe, p.y <= H.y + fringeEnd { onSkull = false; break }
                // left the skull: at the sides below the temples, at the back below the occiput
                if shortLen == nil && !style.backTie && (d.y < -0.05 || (p.y < H.y + 0.06 && abs(p.x - C.x) > 0.06)) { break }
            }
            if fringe || shortLen != nil { return pts }
            // 2. Falling: from the tie (ponytail) or from where the hair leaves the head
            var hemY = H.y - style.hem - style.backExtra * min(1, max(0, (H.z - root.z) / 0.08))
            var dir = lastDir
            if style.bun {
                // coiled round the tie: a loose spiral standing off the head, each lock its own turn
                let axis = tieDir
                let u1 = simd_normalize(simd_cross(axis, SIMD3<Float>(1, 0, 0))), u2 = simd_cross(axis, u1)
                let a0 = rnd(0, .pi * 2), turns = rnd(0.9, 1.7) * lengthScale, r0 = rnd(0.02, 0.032)
                let n = 36
                for k in 1...n {
                    let t = Float(k) / Float(n), ang = a0 + t * turns * 2 * .pi
                    var q = tie + axis * (0.008 + 0.03 * sin(t * .pi) * rnd(0.85, 1.1)) + (u1 * cos(ang) + u2 * sin(ang)) * r0 * (1 - 0.45 * t)
                    keepOffHead(&q, 0.006)
                    pts.append(q)
                }
                return pts
            }
            if style.backTie {
                p = tie + SIMD3(rnd(-0.012, 0.012), rnd(-0.008, 0.008), rnd(-0.006, 0.0))
                pts.append(p)
                dir = simd_normalize(SIMD3(0, -1, -0.25))
                hemY = tie.y - style.tail * lengthScale
            }
            _ = onSkull
            var fallen: Float = 0
            lastFallStart = pts.count - 1
            while p.y > hemY && pts.count < 200 {
                dir = simd_normalize(dir * 0.75 + SIMD3(0, -1, 0) * 0.25)
                // long hair falls in toward the body rather than straight out from the head
                // (only behind the face: pulling the front hair in toward the middle dragged it across the face)
                if !style.backTie && p.y < H.y && p.z < H.z + 0.01 { let toAxis = SIMD3<Float>(H.x - p.x, 0, H.z - 0.01 - p.z); dir = simd_normalize(dir + toAxis * 0.6) }
                if !style.backTie && p.z > H.z + 0.05 && p.y > H.y - 0.06 { dir.z -= 0.3; dir = simd_normalize(dir) }   // not over the face
                p += dir * step; fallen += step
                keepOffHead(&p, off + 0.004)
                pushOut(&p, off + 0.008)
                clearFace(&p)
                pts.append(p)
            }
            // 3. Shape: waves / curls / crimp across the falling part, ends turned under or flipped
            let startFall = style.backTie ? pts.count - Int(fallen / step) - 1 : max(1, pts.count - Int(fallen / step) - 1)
            guard pts.count - startFall > 3 else { return pts }
            let n0 = pts.count - startFall
            let phase = rnd(0, .pi * 2)
            for k in 0..<n0 {
                let i = startFall + k
                let s = Float(k) * step, u = Float(k) / Float(max(1, n0 - 1))
                let tan = i + 1 < pts.count ? simd_normalize(pts[i + 1] - pts[i]) : simd_normalize(pts[i] - pts[i - 1])
                var out = pts[i] - SIMD3(H.x, pts[i].y, H.z - 0.01); out.y = 0
                out = simd_length(out) > 1e-5 ? simd_normalize(out) : SIMD3(0, 0, -1)
                var side = simd_cross(tan, out); side = simd_length(side) > 1e-5 ? simd_normalize(side) : SIMD3(1, 0, 0)
                var off3 = SIMD3<Float>(0, 0, 0)
                switch style.fall {
                case .straight: break
                case .waves(let a, let per):
                    let amp = a * min(1, u * 1.6 + 0.15)
                    off3 = side * amp * sin(phase + s / per * 2 * .pi) + out * amp * 0.5 * cos(phase + s / per * 2 * .pi)
                case .curls(let r, let per):
                    let ang = phase + s / per * 2 * .pi
                    off3 = (side * cos(ang) + out * sin(ang)) * r * min(1, 0.4 + u)
                case .crimp:
                    off3 = side * 0.006 * sin(phase + s / 0.025 * 2 * .pi) * min(1, u * 3)
                }
                // ends turn under (toward the body) or flip out
                if u > 0.8 { off3 += out * (-style.endTurn) * (u - 0.8) / 0.2 * 0.025 }
                pts[i] += off3
                clearFace(&pts[i])
            }
            return pts
        }

        // Strips along a curve
        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        var shades: [Float] = []          // per-vertex value: under-layers and roots darker (depth between locks)
        func pick(_ role: String) -> HairSheet.Card {
            let pool = sheet.cards.filter { $0.role == role || $0.kind == role }
            let p = pool.isEmpty ? sheet.cards : pool
            return p[Int(rng.next() * Float(p.count)) % p.count]
        }
        func strip(_ pts: [SIMD3<Float>], width: Float, card: HairSheet.Card, tilt: Float, influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), shade: Float = 1, taper: Float = 0.55) {
            guard pts.count > 1 else { return }
            var len: [Float] = [0]
            for i in 1..<pts.count { len.append(len[i - 1] + simd_length(pts[i] - pts[i - 1])) }
            let total = max(1e-4, len.last!)
            let base = UInt32(out.positions.count)
            for (i, q) in pts.enumerated() {
                let tt = len[i] / total
                let tan = i + 1 < pts.count ? pts[i + 1] - q : q - pts[i - 1]
                let tn = simd_length(tan) > 1e-6 ? simd_normalize(tan) : SIMD3(0, -1, 0)
                var outward = q - C; if q.y < H.y { outward = q - SIMD3(H.x, q.y, H.z - 0.01) }
                outward = simd_length(outward) > 1e-6 ? simd_normalize(outward) : SIMD3(0, 0, -1)
                var side = simd_cross(outward, tn); side = simd_length(side) > 1e-6 ? simd_normalize(side) : SIMD3(1, 0, 0)
                if tilt != 0 { side = simd_normalize(side * cos(tilt) + outward * sin(tilt)) }
                let w = width * (1 - taper * tt * tt) / 2
                out.positions.append(q - side * w); out.positions.append(q + side * w)
                // map the tile along the strip's real length (a short strip uses the root part of the tile)
                // the whole tile along every strip: its tips taper at the strip's end (short strips cut off at the
                // dense root part of a tile ended in hard bars — the fringe and the short crop's comb-like edge)
                let vImg = card.v + card.h * (len[i] / total)
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(influence); out.influences.append(influence)
                // darker at the root (shadowed by the hair over it), full colour from a fifth of the way down
                let s = shade * (0.88 + 0.12 * min(1, tt / 0.2))
                shades.append(s); shades.append(s)
            }
            for i in 0..<UInt32(pts.count - 1) { let a = base + i * 2; out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2] }
        }

        // Roots in rows from the nape up (lower rows lie under the higher ones). Many narrow strips (the Schell
        // Games demo, the video-game references): wide ones read as a moulded sheet from the back and sides.
        let detail = max(0.4, hairDetailFactor)
        let isShort = style.shortTop != nil
        let spacing: Float = (isShort ? 0.0095 : 0.0125) / detail.squareRoot()
        let wScale: Float = isShort ? 0.42 : 0.72
        var roots: [(SIMD3<Float>, Int)] = []
        var taken = Set<SIMD3<Int32>>()
        let order = scalpPts.map { ($0, rng.next()) }.sorted { $0.1 < $1.1 }.map(\.0)
        for i in order {
            let q = body.positions[i]
            let k = SIMD3<Int32>(Int32((q.x / spacing).rounded()), Int32((q.y / spacing).rounded()), Int32((q.z / spacing).rounded()))
            if taken.insert(k).inserted { roots.append((q, i)) }
        }
        // extra roots between scalp vertices (the head mesh is coarse): jittered copies inside each scalp triangle
        for (ta, tb, tc) in scalpTris where rng.next() < 0.55 * detail {
            var u = rng.next(), v = rng.next(); if u + v > 1 { u = 1 - u; v = 1 - v }
            let q = body.positions[ta] * (1 - u - v) + body.positions[tb] * u + body.positions[tc] * v
            let k = SIMD3<Int32>(Int32((q.x / spacing).rounded()), Int32((q.y / spacing).rounded()), Int32((q.z / spacing).rounded()))
            if taken.insert(k).inserted { roots.append((q, u > 0.5 ? tb : (v > 0.5 ? tc : ta))) }
        }
        roots.sort { $0.0.y < $1.0.y }
        let yLo = roots.first?.0.y ?? H.y, yHi = roots.last?.0.y ?? H.y + 0.18
        // Locks: neighbouring roots gather toward one guide as they fall, so the hair parts into locks with
        // darker gaps between them (all round the head, not only at the front)
        var clumpGuide: [SIMD3<Int32>: ([SIMD3<Float>], Int)] = [:]
        let clumpCell: Float = isShort ? 0.03 : 0.034
        func clumped(_ g: [SIMD3<Float>], fallStart: Int, root: SIMD3<Float>) -> [SIMD3<Float>] {
            guard !isShort, !style.braids else { return g }
            let k = SIMD3<Int32>(Int32((root.x / clumpCell).rounded()), Int32((root.y / clumpCell).rounded()), Int32((root.z / clumpCell).rounded()))
            guard let cg = clumpGuide[k] else { clumpGuide[k] = (g, fallStart); return g }
            let guide = cg.0, gStart = cg.1
            var r = g
            let n = g.count - fallStart
            guard n > 2 else { return g }
            for i in fallStart..<g.count {
                let u = Float(i - fallStart) / Float(n - 1)
                let j = min(guide.count - 1, gStart + (i - fallStart))
                let w: Float = 0.6 * pow(u, 1.3)
                r[i] = g[i] * (1 - w) + guide[j] * w
                clearFace(&r[i])
            }
            return r
        }
        // A root is on the hairline when the scalp ends within ~1.2 cm of it (forehead, temples, around the ears, nape)
        func onHairline(_ q: SIMD3<Float>) -> Bool {
            for o in [SIMD3<Float>(0.012, 0, 0), SIMD3(-0.012, 0, 0), SIMD3(0, -0.012, 0), SIMD3(0, 0, 0.012), SIMD3(0, 0, -0.012)] {
                if !onScalp(q + o) { return true }
            }
            return false
        }
        // Layered the way game hair is built (Blacksteinn, "Creating hair for a game character step by step"):
        //   1 base: wide strips with the densest texture, close to the head, covering the scalp from every angle;
        //   2 second layer: narrower locks over it, breaking up the outline and adding volume;
        //   3 third layer: sparse tufts lifted a little off the shape, with visible separation;
        //   4 strays: a few loose hairs, the sparsest texture;
        //   + hairline: short, fine, flat strands softening the edge at the forehead, the sides and the neck.
        for (q, vi) in roots {
            let layer = (q.y - yLo) / max(0.01, yHi - yLo)            // 0 nape … 1 crown
            let off = 0.0015 + 0.006 * layer
            let inf = body.influences[vi]
            // soft depth: lower rows and the base a little darker (low contrast — hard dark/light jumps look fake)
            let depth: Float = 0.92 + 0.12 * min(1, layer * 1.3)
            let value = depth * rnd(0.94, 1.04)
            let jit = SIMD3<Float>(rnd(-1, 1), rnd(-1, 1), rnd(-1, 1)) * (isShort || style.combBack ? max(0.2, style.jitter * 0.7) : style.jitter * 0.6)
            let ls = isShort ? rnd(0.88, 1.05) : rnd(0.86, 1.04)
            let g0 = guideCurve(q, off: off, lengthScale: ls, jitter: jit)
            let g = clumped(g0, fallStart: lastFallStart, root: q)
            // 1 base: wide, dense, full to the ends
            strip(g, width: rnd(0.034, 0.042) * (isShort ? 0.42 : 1), card: pick(isShort ? "Base Layer" : style.tiles.base == "Primary Layer" ? "Base Layer" : style.tiles.base),
                  tilt: 0, influence: inf, shade: value * 0.95, taper: isShort ? 0.6 : 0.25)
            // 2 second layer: two locks leaning over the base
            if rng.next() < 0.8 {
                let g2 = g.map { $0 + simd_normalize($0 - C) * 0.0018 }
                strip(g2, width: rnd(0.018, 0.024) * (isShort ? 0.7 : 1), card: pick(isShort ? "Primary Layer" : style.tiles.lock), tilt: 0.3, influence: inf,
                      shade: value, taper: 0.6)
                strip(g2, width: rnd(0.018, 0.024) * (isShort ? 0.7 : 1), card: pick(isShort ? "Primary Layer" : style.tiles.lock), tilt: -0.3, influence: inf,
                      shade: value, taper: 0.6)
            }
            // 3 third layer: sparse tufts a little off the shape
            if rng.next() < 0.3 {
                let g3 = guideCurve(q + SIMD3(rnd(-0.005, 0.005), 0, rnd(-0.005, 0.005)), off: off + 0.004, lengthScale: ls * rnd(0.85, 1.0), jitter: jit * 1.3)
                strip(clumped(g3, fallStart: lastFallStart, root: q), width: rnd(0.01, 0.014) * (isShort ? 0.75 : 1), card: pick(style.tiles.top), tilt: 0,
                      influence: inf, shade: min(1.05, value * 1.05), taper: 0.8)
            }
            // 4 strays: few
            if rng.next() < style.flyaways * 0.3 {
                let g4 = guideCurve(q, off: off + 0.005, lengthScale: rnd(0.75, 1.0), jitter: jit * 1.6).map { $0 + SIMD3(rnd(-0.003, 0.003), rnd(-0.003, 0.003), rnd(-0.003, 0.003)) }
                strip(g4, width: 0.004, card: pick(style.tiles.fly), tilt: 0, influence: inf, shade: value)
            }
            // hairline: two short fine strands lying flat along the growth direction (no hard stepped edge)
            if onHairline(q), g.count > 2 {
                let dir = simd_normalize(g[min(2, g.count - 1)] - g[0])
                for _ in 0..<2 {
                    let start = onHead(q + SIMD3(rnd(-0.004, 0.004), rnd(-0.003, 0.003), rnd(-0.004, 0.004)), 0.0008)
                    var pts = [start]
                    for k in 1...4 { pts.append(onHead(start + dir * (0.006 * Float(k)), 0.0012 + 0.0004 * Float(k))) }
                    strip(pts, width: rnd(0.008, 0.012), card: pick("Flyaways"), tilt: 0, influence: inf, shade: value * 0.95, taper: 0.9)
                }
            }
        }
        // Crown braids: alternating short angled strips along a guide from each temple to the tie
        if style.braids {
            for sx: Float in [-1, 1] {
                let start = onHead(C + SIMD3(sx * 0.055, 0.06, 0.07), 0.006)
                var prev = start
                let n = 22
                for k in 0...n {
                    let u = Float(k) / Float(n)
                    // arc over the side of the crown to the tie
                    let mid = C + SIMD3(sx * 0.06, 0.085, -0.01)
                    let a = (1 - u) * (1 - u), b = 2 * (1 - u) * u, c = u * u
                    var p = start * a + mid * b + tie * c
                    p = onHead(p, 0.012)
                    if k > 0 {
                        let tn = simd_normalize(p - prev)
                        for twist: Float in [-0.7, 0.7] {
                            var side = simd_cross(simd_normalize(p - C), tn); side = simd_normalize(side)
                            let d = simd_normalize(tn * cos(twist) + side * sin(twist))
                            let segA = p - d * 0.014, segB = p + d * 0.014
                            strip([segA, (segA + segB) / 2 + simd_normalize(p - C) * 0.004, segB], width: 0.016, card: pick("Primary Layer"), tilt: 0,
                                  influence: body.influences[scalpPts[0]])
                        }
                    }
                    prev = p
                }
            }
        }
        if style.wisps {
            // face-framing wisps from the temples
            for sx: Float in [-1, 1] {
                for _ in 0..<3 {
                    let r = onHead(C + SIMD3(sx * 0.065, 0.035, 0.065), 0.003)
                    var pts = [r]; var p = r
                    for k in 1...14 { p += simd_normalize(SIMD3(sx * 0.15, -1, 0.05)) * 0.01; p.x += sx * 0.002 * sin(Float(k)); keepOffHead(&p, 0.004); pts.append(p) }
                    strip(pts, width: 0.007, card: pick("Flyaways"), tilt: 0, influence: body.influences[scalpPts[0]])
                }
            }
        }
        lastCardShade = shades
        if debugLog {
            let back = scalpPts.map { body.positions[$0] }.filter { $0.z < C.z - 0.015 }
            print("MH_HAIRDBG", styleName, "H", H, "C", C, "scalp verts", scalpPts.count, "back lowest y-H",
                  (back.map(\.y).min() ?? 0) - H.y, "roots lowest y-H", (roots.first?.0.y ?? 0) - H.y)
        }
        if debugLog { print("MH_CARDHAIR", styleName, "roots", roots.count, "triangles", out.triangles.count / 3) }
        return out.triangles.isEmpty ? nil : out
    }
}
