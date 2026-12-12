import SceneKit
import simd
import HairCore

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
        // tinted to the colour recipe's lightest tones; each strand darkens from it by its vertex colour
        let profile = hairProfile(a)
        var ref = profile.color?.reference ?? hairBaseTone(a)
        // multi-colour hair (Rainbow): the strand texture lifted almost to white, so each lock's own colour reads true
        // (tinted only to the palette's lightest tones, the texture's darker strands muddied the colours)
        if let c = profile.color, !c.rootPalette.isEmpty || !c.tipPalette.isEmpty { ref = simd_min(ref * 1.6, SIMD3(repeating: 1)) }
        let base = NSColor(deviceRed: CGFloat(ref.x), green: CGFloat(ref.y), blue: CGFloat(ref.z), alpha: 1)
        let styleName = cardStyles.first { cardHairItem($0).id == item.id } ?? ""
        m.diffuse.contents = (sheet(for: styleName, profile: profile) ?? HairSheet.shared)?.image(tone: base) ?? base
        // Filter fine strands at stage distance and on cards angled away from the camera.
        // The soft pass copies these settings so both passes sample the same alpha.
        m.diffuse.minificationFilter = .linear
        m.diffuse.magnificationFilter = .linear
        m.diffuse.mipFilter = .linear
        m.diffuse.maxAnisotropy = 4
        m.isDoubleSided = true
        m.transparencyMode = .aOne
        m.blendMode = .alpha
        m.writesToDepthBuffer = true
        // long hair: strands kept fuller where the texture is half see-through: blended at their own alpha, copper over
        // pale skin read as pale grey-brown streaks in the fringe and down the neck (Joseph's Pop Vocalist, v1.0.455).
        // Short cuts keep the plain blend: their soft hairline cards turned into hard dark spikes.
        let long = guideStyles[styleName]?.isShort == false
        applyHairShading(m, cut: 0.3, solid: long ? 1.8 : 1)          // pack guide: a low cut-off keeps the fine ends
        // multi-colour hair: brighter, so the colours read as vivid as dyed hair under the stage lights (the hair's
        // strand lighting takes in less light than skin; fine for natural colours, dull for pastels and brights)
        if let c = profile.color, !c.rootPalette.isEmpty || !c.tipPalette.isEmpty { m.diffuse.intensity = 1.5 }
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

    typealias GuideStyle = HairCore.GuideStyle
    static var guideStyles: [String: HairCore.GuideStyle] { HairCore.guideStyles }
    static var cardStyleOrder: [String] { HairCore.styleOrder }

    static func cardStyle(for h: PerformerHair) -> String? {
        switch h {
        case .bald: return nil
        case .short, .spiked, .shaved: return "Short Crop"
        case .swept: return "Collarbone Cut"
        case .long: return "Long Soft Waves"            // from Joseph's strand styles (strand-styles/index.json)
        case .ponytail: return "Braided Ponytail"
        case .curly: return "Long Curls"
        }
    }

    /// The texture pack a style uses.
    static func sheet(for style: String, profile: HairCore.Profile? = nil) -> HairSheet? {
        // coily textures use the original pack's curl and coil tiles
        if let pt = profile?.pattern, pt.coily, let s = HairSheet.all.first(where: { $0.name == "DMX Studio Generated Hair Pack" })
            ?? HairSheet.all.first(where: { $0.name == "DMX Studio Original Hair Texture Pack" }) { return s }
        if let p = guideStyles[style]?.pack, let s = HairSheet.all.first(where: { $0.name == p }) { return s }
        return HairSheet.shared
    }

    /// Scalp triangles of the last card hair build (the hair-coloured scalp layer covers exactly these).
    /// Per-vertex value of the last card hair build (1 = full colour; under-layers and roots darker).
    /// Per-vertex colour of the last card hair build (shade × strand colour ÷ recipe reference)

    static func cardColorSource(_ cols: [SIMD3<Float>]) -> SCNGeometrySource {
        var flat: [Float] = []; flat.reserveCapacity(cols.count * 4)
        for c in cols { flat += [c.x, c.y, c.z, 1] }
        return SCNGeometrySource(data: flat.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: cols.count,
                                 usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    }

    /// Vertex colours from the shade values (SceneKit multiplies the hair texture by them).
    static func cardShadeSource(_ shades: [Float]) -> SCNGeometrySource {
        var flat: [Float] = []; flat.reserveCapacity(shades.count * 4)
        for v in shades { flat += [v, v, v, 1] }
        return SCNGeometrySource(data: flat.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .color, vectorCount: shades.count,
                                 usesFloatComponents: true, componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16)
    }

    /// Colour recipes offered in the hair panel (wig colour system, docs/wig-reference.md)
    static let hairColorStyles = ["Natural", "Blended", "Soft roots", "Highlights", "Highlights and roots", "Face-framing highlights", "Sun-kissed ends", "Rainbow"]

    /// The hair colour as SIMD (preset or tint)
    static func hairBaseTone(_ a: PerformerAppearance) -> SIMD3<Float> {
        let spec = a.tints?["hair"]
        let c = spec.flatMap { color(hex: String($0.prefix(7))) }
            ?? hairColors[min(max(a.hairColor, 0), hairColors.count - 1)].usingColorSpace(.deviceRGB) ?? .black
        return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
    }

    /// A character's hair profile: texture, hairline features, colour recipe
    static func hairProfile(_ a: PerformerAppearance) -> HairCore.Profile {
        var p = HairCore.Profile()
        p.pattern = a.hairTexture.flatMap(HairCore.CurlPattern.init(rawValue:))
        if let v = a.hairCaliber { p.caliber = Float(v) }
        if let v = a.hairDensity { p.density = Float(v) }
        p.hairline = a.hairline.flatMap(HairCore.HairlineShape.init(rawValue:)) ?? .rounded
        if let v = a.templeRecession { p.templeRecession = Float(v) }
        if let v = a.napeHeight { p.napeHeight = Float(v) }
        if let v = a.sideburns { p.sideburn = Float(v) }
        if let v = a.napeUndercut { p.napeUndercut = Float(v) }
        if let v = a.napeWisps { p.napeWisps = Float(v) }
        let c = hairBaseTone(a)
        let light = c + (SIMD3<Float>(0.85, 0.7, 0.45) - c) * 0.55      // a lighter, warmer tone of the same hair
        var r = HairCore.ColorRecipe(base: [c])
        switch a.hairColorStyle ?? "Natural" {
        case "Blended": r.base = [c, simd_min(c * 1.22, SIMD3(repeating: 1)), c * 0.82]
        case "Soft roots": r.root = c * 0.55; r.rootLength = 0.2
        case "Highlights": r.highlight = light; r.highlightShare = 0.3
        case "Highlights and roots": r.highlight = light; r.highlightShare = 0.3; r.root = c * 0.6; r.rootLength = 0.18
        case "Face-framing highlights": r.highlight = light; r.highlightShare = 0.75; r.highlightPlace = .halo
        case "Sun-kissed ends": r.tips = light
        case "Rainbow":
            // Joseph's fairy photos: blue, teal and green at the roots and fringe; platinum and pastels through the
            // lengths; pink, coral, gold and lilac at the ends. Each lock its own mix (the hair colour above is not used).
            func c(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> { SIMD3(r, g, b) }
            r.base = [c(0.93, 0.9, 0.86), c(0.9, 0.88, 0.92), c(0.78, 0.66, 0.92), c(0.62, 0.86, 0.66), c(0.96, 0.88, 0.5),
                      c(0.98, 0.72, 0.6), c(0.95, 0.62, 0.78), c(0.55, 0.75, 0.95)]
            r.rootPalette = [c(0.25, 0.55, 1.0), c(0.2, 0.8, 0.85), c(0.45, 0.9, 0.4), c(0.8, 1.0, 0.35), c(1.0, 0.92, 0.4), c(0.6, 0.45, 1.0)]
            r.rootLength = 0.3
            r.tipPalette = [c(0.93, 0.38, 0.55), c(0.95, 0.5, 0.42), c(0.96, 0.78, 0.36), c(0.8, 0.5, 0.86), c(0.98, 0.62, 0.66)]
        default: break
        }
        r.grey = Float(a.hairGrey ?? 0)
        p.color = r
        return p
    }

    /// One character's card hair: the mesh with its own strand colours, shading and the scalp it grows from.
    /// (These used to come back through shared statics; with several performers built at once on stage, one could
    /// pick up another's colours and scalp — the wrong hair colour and bald spots in Joseph's stage screenshots.)
    struct CardHair { var mesh: Mesh; var shade: [Float]; var color: [SIMD3<Float>]; var scalp: [UInt32] }

    static func buildCardHair(_ styleName: String, body: Mesh, heads: [SIMD3<Float>], lib: MHLibrary, seed: UInt64, appearance: PerformerAppearance,
                              clothes: [(positions: [SIMD3<Float>], triangles: [UInt32])] = []) -> CardHair? {
        // the builder lives in HairCore (plain Swift, also built on Linux for the fast hair test renders)
        let profile = hairProfile(appearance)
        guard let sheet = sheet(for: styleName, profile: profile), let hb = lib.bones.firstIndex(where: { $0.name == "head" }) else { return nil }
        let cards = sheet.cards.map { HairCore.Card(kind: $0.kind, role: $0.role, u: $0.u, v: $0.v, w: $0.w, h: $0.h) }
        // Hair detail inside the Mac's budget (PerformanceGuard: lighter on smaller Macs and while the Mac is busy), and
        // a hard ceiling per hairstyle: over it, the style is grown again at the detail that fits.
        let hbody = HairCore.Body(positions: body.positions, triangles: body.triangles, influences: body.influences, clothes: clothes)
        let detail = hairDetailFactor * PerformanceGuard.shared.hairBudget
        guard var r = HairCore.build(styleName, body: hbody, head: heads[hb], cards: cards, seed: seed, detailFactor: detail, profile: profile) else { return nil }
        let maxTriangles = 180_000
        // grown again until it fits (the count doesn't fall exactly in step with the detail)
        var fit = detail
        for _ in 0..<3 where r.triangles.count / 3 > maxTriangles {
            fit *= Float(maxTriangles) / Float(r.triangles.count / 3) * 0.9
            if let r2 = HairCore.build(styleName, body: hbody, head: heads[hb], cards: cards, seed: seed, detailFactor: fit, profile: profile) { r = r2 }
        }
        // vertex colour = shade × strand colour ÷ the recipe's reference (the texture is tinted to the reference)
        let ref = profile.color?.reference ?? SIMD3(1, 1, 1)
        let color = zip(r.shades, r.colors).map { s, c in c / simd_max(ref, SIMD3(repeating: 0.02)) * s }
        if debugLog { print(r.info) }
        if let path = MHRenderCLI.dumpBody { dumpTestBody(path, body: body, head: heads[hb]) }
        return CardHair(mesh: Mesh(positions: r.positions, uvs: r.uvs, triangles: r.triangles, influences: r.influences),
                        shade: r.shades, color: color, scalp: r.scalp)
    }

    /// Save the body the hair grows on (positions, triangles, head joint) for the Linux hair test renders.
    static func dumpTestBody(_ path: String, body: Mesh, head: SIMD3<Float>) {
        func r(_ v: Float) -> Double { (Double(v) * 100000).rounded() / 100000 }
        let obj: [String: Any] = ["head": [r(head.x), r(head.y), r(head.z)],
                                  "positions": body.positions.flatMap { [r($0.x), r($0.y), r($0.z)] },
                                  "triangles": body.triangles.map { Int($0) }]
        if let d = try? JSONSerialization.data(withJSONObject: obj) {
            try? FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: URL(fileURLWithPath: path))
        }
    }
}
