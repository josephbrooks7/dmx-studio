import SceneKit
import simd

// MARK: - DMX Studio's own card hair
//
// Hairstyles built from layered hair cards grown on the character's own scalp, textured with DMX Studio's
// generated strand sheet (packaging/hair/gen_hair_sheet.py → CharacterReference/hair). Method from the card-hair
// references in docs/hair-cards-reference.md: a primary layer that blocks the scalp, a secondary layer for
// volume, a sparse tertiary layer, a few flyaways that break the silhouette, and short root cards along the
// hairline that blend it into the skin. Cards follow a style's flow over the head and are kept outside the skin.

struct HairSheet {
    struct Card { let kind: String; let u: Float; let v: Float; let w: Float; let h: Float }
    let cards: [Card]
    let url: URL

    static let shared: HairSheet? = {
        var dirs: [URL] = []
        if let u = Bundle.main.url(forResource: "hair", withExtension: nil, subdirectory: "CharacterReference") { dirs.append(u) }
        dirs.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("packaging/character-reference/hair"))
        for d in dirs {
            guard let data = try? Data(contentsOf: d.appendingPathComponent("hair_cards.json")),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = obj["cards"] as? [[String: Any]] else { continue }
            let cards = list.compactMap { c -> Card? in
                guard let k = c["kind"] as? String, let u = (c["u"] as? NSNumber)?.floatValue, let v = (c["v"] as? NSNumber)?.floatValue,
                      let w = (c["w"] as? NSNumber)?.floatValue, let h = (c["h"] as? NSNumber)?.floatValue else { return nil }
                return Card(kind: k, u: u, v: v, w: w, h: h)
            }
            if !cards.isEmpty { return HairSheet(cards: cards, url: d.appendingPathComponent("hair_D.png")) }
        }
        return nil
    }()

    func cards(_ kinds: [String]) -> [Card] { cards.filter { kinds.contains($0.kind) } }

    private static var tinted: [String: CGImage] = [:]
    private static let lock = NSLock()

    /// The sheet coloured: rgb = tone × strand brightness (occlusion baked in) × darker roots; alpha kept.
    func image(tone: NSColor) -> CGImage? {
        let c = tone.usingColorSpace(.deviceRGB) ?? .black
        let key = String(format: "%.3f-%.3f-%.3f", c.redComponent, c.greenComponent, c.blueComponent)
        HairSheet.lock.lock(); if let i = HairSheet.tinted[key] { HairSheet.lock.unlock(); return i }; HairSheet.lock.unlock()
        guard let src = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = src.width, h = src.height
        // read raw RGBA (not premultiplied) so the packed channels survive
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        // alpha separately (noneSkipLast drops it)
        var al = [UInt8](repeating: 0, count: w * h)
        if let actx = CGContext(data: &al, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) {
            actx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let tr = Float(c.redComponent), tg = Float(c.greenComponent), tb = Float(c.blueComponent)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let a = Float(al[i]) / 255
            // drawing composited the colour over black (premultiplied): undo it to get the packed values
            let inv: Float = a > 0.004 ? 1 / a : 0
            let b = min(1, Float(px[i * 4]) / 255 * inv), root = min(1, Float(px[i * 4 + 1]) / 255 * inv)
            let k = (0.45 + 0.95 * b) * (1 - 0.4 * root)
            // premultiplied output
            out[i * 4] = UInt8(min(255, tr * k * a * 255)); out[i * 4 + 1] = UInt8(min(255, tg * k * a * 255))
            out[i * 4 + 2] = UInt8(min(255, tb * k * a * 255)); out[i * 4 + 3] = al[i]
        }
        let data = Data(out) as CFData
        guard let prov = CGDataProvider(data: data),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        HairSheet.lock.lock(); HairSheet.tinted[key] = img; HairSheet.lock.unlock()
        return img
    }
}

extension MHCharacter {
    /// DMX Studio card hairstyles (shown in the hair picker; an appearance's hairItem names one of these).
    static let cardStyles = ["DMX Side Sweep"]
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
        applyHairShading(m, cut: 0.5)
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
            if q.z > H.z + 0.03 { return q.y > H.y + 0.135 }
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
        let part: Float = H.x + 0.028            // side parting on the character's left
        func flow(_ q: SIMD3<Float>) -> (dir: SIMD3<Float>, length: Float, lift: Float) {
            let top = q.y > H.y + 0.125, front = q.z > H.z + 0.02
            switch style {
            default: // "DMX Side Sweep": swept across from a side part with volume on top, faded short sides and back
                if top {
                    if q.x > part {          // small side: combed down and out
                        return (simd_normalize(SIMD3(0.8, -0.35, front ? 0.1 : -0.3)), 0.05 + rng.next() * 0.02, 0.006)
                    }
                    let fr = min(1, max(0, (q.z - H.z) / 0.09))      // the front sweeps across the forehead
                    let d = SIMD3<Float>(-0.85, 0.12 + 0.2 * fr, -0.45 + 0.65 * fr)
                    return (simd_normalize(d), 0.075 + fr * 0.035 + rng.next() * 0.02, 0.012 + 0.01 * fr)
                }
                // sides and back: a fade, longer near the top, very short near the ears and nape
                let up = min(1, max(0, (q.y - (H.y + 0.03)) / 0.1))
                let d = simd_normalize(SIMD3<Float>(0, -1, -0.35))
                return (d, 0.006 + 0.03 * up * up + rng.next() * 0.004, 0.002)
            }
        }

        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        let primary = sheet.cards(["primary", "secondary"]), tertiary = sheet.cards(["tertiary", "medium"])
        let fly = sheet.cards(["flyaway"]), short = sheet.cards(["short", "root"])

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
                    // stay outside the skin: layer offset plus the style's lift (volume near the roots)
                    let hgt = simd_dot(p - body.positions[j], n)
                    let want = offset + lift * sin(min(1, tt * 2.2) * .pi / 2) * (1 - 0.4 * tt)
                    if hgt < want { p += n * (want - hgt) }
                }
                pts.append((p, n))
                // next: follow the flow along the surface, a little gravity toward the tips, some per-card wander
                var nd = d + SIMD3(0, -0.25 * tt * tt, 0) + side0 * tt
                nd -= n * min(0, simd_dot(nd, n)) * 1.0                  // never dive into the head
                d = simd_normalize(nd)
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
                let w = width * (1 - 0.35 * tt) / 2
                // cards curve slightly round the head across their width
                out.positions.append(q - side * w - n * w * 0.15)
                out.positions.append(q + side * w - n * w * 0.15)
                let vImg = card.v + card.h * tt                         // sheet: root at the top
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
        let areaCm2 = total * 10000
        // layers (counts scale with the scalp area): primary blocks the scalp, secondary adds volume,
        // tertiary thins out the surface, flyaways break the silhouette
        let layers: [(count: Int, offset: Float, width: ClosedRange<Float>, lenScale: Float, cards: [HairSheet.Card], jitter: Float, tent: Bool)] = [
            (Int(areaCm2 / 1.4), 0.0025, 0.016...0.024, 1.0, primary, 0.15, false),     // opaque base: blocks the scalp
            (Int(areaCm2 / 5.0), 0.007, 0.012...0.02, 0.95, primary, 0.25, true),       // locks (3 cards each)
            (Int(areaCm2 / 5.0), 0.011, 0.006...0.012, 0.9, tertiary, 0.4, false),
            (Int(areaCm2 / 18), 0.014, 0.004...0.007, 1.05, fly.isEmpty ? tertiary : fly, 0.9, false),
        ]
        for layer in layers where !layer.cards.isEmpty {
            for _ in 0..<layer.count {
                let (p, n, vi) = sampleRoot()
                let f = flow(p)
                let card = layer.cards[Int(rng.next() * Float(layer.cards.count)) % layer.cards.count]
                let width = layer.width.lowerBound + rng.next() * (layer.width.upperBound - layer.width.lowerBound)
                let jittered = simd_normalize(f.dir + SIMD3(rng.next() - 0.5, rng.next() - 0.5, rng.next() - 0.5) * layer.jitter * 0.4)
                let w = f.length < 0.02 ? width * 0.6 : width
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
