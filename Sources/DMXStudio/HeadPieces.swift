import SceneKit
import simd
import HairCore

// Head pieces (Joseph's fairy photoshoot): elf ear tips and flowers in the hair. Our own geometry, built on this body
// and this hairstyle: the ear tips grow from the top of the body's own ears, the flowers sit on the hair's outside.
// Both follow the head bone.
extension MHCharacter {
    static let hairFlowerOptions = ["None", "Flower headband", "Flower clips"]

    /// Flat colours of the pieces, by part name
    static let headPieceColors: [String: (color: NSColor, metal: CGFloat, rough: CGFloat)] = [
        "mh_headpiece_pink": (NSColor(calibratedRed: 0.96, green: 0.62, blue: 0.8, alpha: 1), 0, 0.6),
        "mh_headpiece_lilac": (NSColor(calibratedRed: 0.74, green: 0.6, blue: 0.96, alpha: 1), 0, 0.6),
        "mh_headpiece_magenta": (NSColor(calibratedRed: 0.86, green: 0.2, blue: 0.62, alpha: 1), 0, 0.7),
        "mh_headpiece_peach": (NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.5, alpha: 1), 0, 0.6),
        "mh_headpiece_yellow": (NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.3, alpha: 1), 0, 0.6),
        "mh_headpiece_purple": (NSColor(calibratedRed: 0.42, green: 0.2, blue: 0.78, alpha: 1), 0, 0.55),
        "mh_headpiece_leaf": (NSColor(calibratedRed: 0.36, green: 0.62, blue: 0.3, alpha: 1), 0, 0.65),
        "mh_headpiece_gold": (NSColor(calibratedRed: 0.93, green: 0.74, blue: 0.36, alpha: 1), 0.9, 0.3),
        "mh_headpiece_pearl": (NSColor(calibratedRed: 0.97, green: 0.94, blue: 0.9, alpha: 1), 0.15, 0.25),
        "mh_headpiece_glass": (NSColor(calibratedRed: 0.92, green: 0.95, blue: 1.0, alpha: 1), 0, 0.04),
        "mh_headpiece_crystal": (NSColor(calibratedRed: 0.93, green: 0.94, blue: 1.0, alpha: 1), 0, 0.08)]

    static func headPieceMaterial(_ name: String) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        let c = headPieceColors[name] ?? (color: NSColor.white, metal: CGFloat(0), rough: CGFloat(0.6))
        m.diffuse.contents = c.color
        m.metalness.contents = c.metal
        m.roughness.contents = c.rough
        m.isDoubleSided = true                    // petals and leaves are single sheets
        // the globe and the crystal points are see-through (the globe's gold starburst shows inside it)
        if name == "mh_headpiece_glass" || name == "mh_headpiece_crystal" {
            m.transparency = name == "mh_headpiece_glass" ? 0.22 : 0.55
            m.transparencyMode = .dualLayer
            m.blendMode = .alpha
            m.writesToDepthBuffer = false
            m.fresnelExponent = 2
        }
        return m
    }

    /// Ear tips and hair flowers for this appearance (empty when it has neither)
    static func headPieceParts(_ a: PerformerAppearance, body: Mesh, hair: Mesh?, outfit: Mesh?, heads: [SIMD3<Float>], lib: MHLibrary) -> [Part] {
        guard let hb = lib.bones.firstIndex(where: { $0.name == "head" }) else { return [] }
        let H = heads[hb]
        let bind = (bones: SIMD4<UInt32>(UInt32(hb), 0, 0, 0), weights: SIMD4<Float>(1, 0, 0, 0))
        var parts: [Part] = []
        if a.elfEars == true, let ears = elfEarTips(body: body, head: H, bind: bind) {
            parts.append(part(ears, name: "mh_elfears", item: nil))
        }
        if a.dressFlowers == true, let o = outfit {
            for (name, mesh) in dressFlowers(outfit: o, heads: heads, lib: lib) where !mesh.triangles.isEmpty {
                parts.append(part(mesh, name: name + "_dress", item: nil))
            }
        }
        if a.accessory == "Clear Fairy Wings", let wings = clearWings(body: body, heads: heads, lib: lib) {
            parts.append(part(wings, name: "mh_wings_clear", item: nil))
        }
        if let f = a.hairFlowers, f != "None" {
            for (name, mesh) in hairFlowers(f, hair: hair, head: H, bind: bind) where !mesh.triangles.isEmpty {
                parts.append(part(mesh, name: name, item: nil))
            }
        }
        return parts
    }

    // MARK: dress flowers

    /// Fabric flowers on the gown (her photos): a trail from her left shoulder down across the bodice to the waist, a
    /// cluster at the neckline, and single flowers down the front of the skirt — pink and lilac roses, purple clematis,
    /// yellow roses and leaves, sitting on the dress's own surface and following the body.
    static func dressFlowers(outfit: Mesh, heads: [SIMD3<Float>], lib: MHLibrary) -> [(String, Mesh)] {
        func bone(_ n: String) -> Int? { lib.bones.firstIndex(where: { $0.name == n }) }
        guard let neck = bone("neck01"), let chest = bone("spine03") ?? bone("spine04"), let waist = bone("spine01"),
              let hips = bone("root") ?? bone("pelvis") ?? bone("spine01") else { return [] }
        let N = heads[neck], W = heads[waist]
        let P = outfit.positions
        // the dress's front surface at (x, y): its foremost point nearby
        func front(_ x: Float, _ y: Float) -> SIMD3<Float>? {
            var best: SIMD3<Float>? = nil
            for p in P where abs(p.x - x) < 0.03 && abs(p.y - y) < 0.03 { if best == nil || p.z > best!.z { best = p } }
            return best
        }
        var builders: [Int: FlowerBuilder] = [:]
        func fb(_ b: Int) -> FlowerBuilder {
            if let f = builders[b] { return f }
            let f = FlowerBuilder(bind: (bones: SIMD4<UInt32>(UInt32(b), 0, 0, 0), weights: SIMD4<Float>(1, 0, 0, 0)), seed: UInt64(0xD8E55 + b))
            builders[b] = f; return f
        }
        // (x across: + is her left, t down: 0 neck … 1 waist … 2.3 near the knees, size, kind)
        let spots: [(Float, Float, Float, String)] = [
            (0.12, 0.06, 1.1, "pink"), (0.115, 0.16, 0.9, "lilac"), (0.10, 0.27, 1.0, "yellow"),
            (0.03, 0.22, 1.2, "pink"), (-0.035, 0.26, 0.9, "clematis"), (0.065, 0.33, 0.8, "lilac"),
            (0.045, 0.46, 1.0, "yellow"), (-0.02, 0.56, 1.1, "pink"), (0.05, 0.66, 0.85, "lilac"),
            (-0.05, 0.76, 1.2, "clematis"), (0.02, 0.88, 0.9, "yellow"), (-0.01, 0.98, 0.8, "pink"),
            (0.0, 1.25, 1.2, "clematis"), (0.01, 1.55, 0.9, "lilac"), (-0.01, 1.85, 1.0, "yellow"), (0.0, 2.2, 0.9, "pink")]
        let span = max(0.2, N.y - W.y)
        for (x, t, size, kind) in spots {
            let y = N.y - 0.04 - t * span
            guard let at = front(N.x + x, y) else { continue }
            let b = t < 0.5 ? chest : t < 1.05 ? waist : hips
            let f = fb(b)
            let n = simd_normalize(SIMD3<Float>(x * 2.5, 0.1, 1))
            let r: Float = 0.034 * size
            switch kind {
            case "clematis":   // six long pointed petals, deep purple, with a pale centre
                f.blossom(at + n * 0.004, n, radius: r * 1.25, petals: 6, rings: 1, color: "purple")
            case "yellow":
                f.blossom(at + n * 0.004, n, radius: r * 0.8, petals: 6, rings: 3, color: "yellow")
            default:
                f.blossom(at + n * 0.004, n, radius: r, petals: 6, rings: 3, color: kind)
            }
            let (u, v) = f.frame(n)
            f.leaf(at + n * 0.002, n, along: simd_normalize(u * 0.8 + v * f.rnd(-0.6, 0.6)), length: r * 1.4)
        }
        var merged: [String: Mesh] = [:]
        for (_, f) in builders {
            for (k, m) in f.meshes {
                var t = merged[k] ?? Mesh(positions: [], uvs: [], triangles: [], influences: [])
                let base = UInt32(t.positions.count)
                t.positions += m.positions; t.uvs += m.uvs; t.influences += m.influences; t.triangles += m.triangles.map { $0 + base }
                merged[k] = t
            }
        }
        return merged.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: elf ears

    /// A pointed tip on the top of each ear, sweeping up, back and a little out (like the prosthetic tips in Joseph's
    /// photos), skin coloured. Its base sits inside the ear's top so the join doesn't show.
    static func elfEarTips(body: Mesh, head H: SIMD3<Float>, bind: (bones: SIMD4<UInt32>, weights: SIMD4<Float>)) -> Mesh? {
        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        for sx: Float in [-1, 1] {
            // the ear: body points out at the side of the head, from a little below to a little above the head joint
            let idx = body.positions.indices.filter {
                let p = body.positions[$0]
                return (p.x - H.x) * sx > 0.05 && p.y > H.y - 0.04 && p.y < H.y + 0.035 && p.z > H.z - 0.05 && p.z < H.z + 0.02
            }
            guard let outMost = idx.map({ (body.positions[$0].x - H.x) * sx }).max() else { continue }
            let ear = idx.filter { (body.positions[$0].x - H.x) * sx > outMost - 0.014 }
            guard let topI = ear.max(by: { body.positions[$0].y < body.positions[$1].y }) else { continue }
            let top = body.positions[topI]
            let uv = body.uvs.count >= (topI + 1) * 2 ? (body.uvs[topI * 2], body.uvs[topI * 2 + 1]) : (Float(0.5), Float(0.5))
            let base = top + SIMD3<Float>(-sx * 0.002, -0.007, 0)
            // long and slender, rising steeply up and back from the top of the ear, a little out (her prosthetic tips)
            let dir = simd_normalize(SIMD3<Float>(sx * 0.45, 0.8, -0.55))
            let flatDir = simd_normalize(simd_cross(dir, SIMD3<Float>(sx, 0, 0)))    // the tip's width runs front to back
            let thick = simd_normalize(simd_cross(flatDir, dir))
            let len: Float = 0.048, rings = 12, segs = 12
            let start = UInt32(out.positions.count)
            for r in 0...rings {
                let t = Float(r) / Float(rings)
                // curves back toward its point; wide and thin at the base, narrowing to a fine point
                let c: SIMD3<Float> = base + dir * (len * t) + SIMD3<Float>(0, 0, -0.006) * (t * t)
                let wide: Float = 0.013 * pow(1 - t, Float(1.1)) + 0.0003
                let thin: Float = 0.0032 * (1 - t) + 0.0003
                for k in 0..<segs {
                    let ang = Float(k) / Float(segs) * 2 * .pi
                    let q: SIMD3<Float> = c + flatDir * (cos(ang) * wide) + thick * (sin(ang) * thin)
                    out.positions.append(q)
                    out.uvs += [uv.0, uv.1]
                    out.influences.append(bind)
                }
            }
            for r in 0..<rings {
                for k in 0..<segs {
                    let a0 = start + UInt32(r * segs + k), a1 = start + UInt32(r * segs + (k + 1) % segs)
                    let b0 = a0 + UInt32(segs), b1 = a1 + UInt32(segs)
                    out.triangles += sx > 0 ? [a0, b0, a1, a1, b0, b1] : [a0, a1, b0, a1, b1, b0]
                }
            }
        }
        return out.positions.isEmpty ? nil : out
    }

    // MARK: flowers

    /// Flowers in the hair: a thin gold headband over the top with small flowers along it and a full cluster on one
    /// side (a magenta pompom, pink and lilac roses, a gold star, leaves), or the clusters alone as clips.
    static func hairFlowers(_ kind: String, hair: Mesh?, head H: SIMD3<Float>, bind: (bones: SIMD4<UInt32>, weights: SIMD4<Float>)) -> [(String, Mesh)] {
        let C = H + SIMD3<Float>(0, 0.075, -0.01)
        let hp = hair?.positions.filter { $0.y > H.y - 0.03 } ?? []
        func surface(_ d0: SIMD3<Float>) -> SIMD3<Float> {
            let d = simd_normalize(d0)
            // the hair's own surface there, not the tallest piece (a bun or a curl lifted the headband off the head)
            var near: [Float] = []
            for p in hp { let v = p - C, l = simd_length(v); if l > 0.05, simd_dot(v / l, d) > 0.985 { near.append(l) } }
            guard !near.isEmpty else { return C + d * 0.092 }
            near.sort()
            let r = near[min(near.count - 1, Int(Float(near.count) * 0.45))]
            return C + d * (max(r, 0.09) + 0.002)
        }
        let fb = FlowerBuilder(bind: bind, seed: 0x5eed_f10e)
        func cluster(_ d: SIMD3<Float>, scale: Float) {
            let n = simd_normalize(d), at = surface(n)
            let (u, v) = fb.frame(n)
            fb.dahlia(at + n * 0.012 * scale, radius: 0.016 * scale)
            fb.blossom(surface(n + u * 0.2 - v * 0.12), n, radius: 0.013 * scale, petals: 6, rings: 3, color: "pink")
            fb.blossom(surface(n - u * 0.22 + v * 0.08), n, radius: 0.011 * scale, petals: 5, rings: 2, color: "lilac")
            fb.blossom(surface(n + v * 0.24), n, radius: 0.009 * scale, petals: 5, rings: 2, color: "peach")
            fb.star(surface(n - u * 0.1 - v * 0.26) + n * 0.003, n, radius: 0.014 * scale)
            for k in 0..<4 {
                let a = Float(k) * 1.7 + 0.4
                fb.leaf(at + n * 0.002, n, along: simd_normalize(u * cos(a) + v * sin(a)), length: 0.026 * scale)
            }
        }
        let side: Float = 1
        if kind == "Flower headband" {
            // the band: over the top from just above one ear to the other, ~4 cm behind the front hairline
            var bandPts: [SIMD3<Float>] = []; var bandTris: [UInt32] = []
            let steps = 28
            for i in 0...steps {
                let t = Float(i) / Float(steps), a = -1.25 + 2.5 * t
                let d = simd_normalize(SIMD3<Float>(sin(a), cos(a), 0.32))
                let c = surface(d) + d * 0.001
                let along = simd_normalize(SIMD3<Float>(cos(a), -sin(a), 0)), w = simd_normalize(simd_cross(d, along))
                bandPts += [c - w * 0.003, c + w * 0.003]
                if i < steps { let b = UInt32(i * 2); bandTris += [b, b + 2, b + 1, b + 1, b + 2, b + 3] }
                // small flowers along it, every few centimetres, colours taking turns
                if i % 4 == 2 { fb.blossom(c, d, radius: fb.rnd(0.006, 0.0085), petals: 5, rings: 1, color: ["pink", "lilac", "peach", "yellow"][(i / 4) % 4]) }
            }
            fb.add("gold", bandPts, bandTris)
            // a small crown of clear crystal points and gold sprigs with pearls on top (her photos)
            for (k, a) in [Float(-0.32), -0.12, 0.06, 0.24].enumerated() {
                let d = simd_normalize(SIMD3<Float>(sin(a), cos(a), 0.32))
                let at = surface(d)
                let up = simd_normalize(d + SIMD3<Float>(0, 0.4, 0))
                if k % 2 == 0 { fb.crystal(at, up, length: fb.rnd(0.022, 0.03), radius: 0.0035) } else { fb.sprig(at, up, length: 0.025) }
            }
            // the clear globe with its gold starburst, just above and behind the ear on the cluster side
            let gd = simd_normalize(SIMD3<Float>(side * 0.9, 0.35, -0.05))
            fb.globe(surface(gd) + gd * 0.02, radius: 0.026)
        }
        cluster(SIMD3<Float>(side * 0.62, 0.72, 0.28), scale: 1)
        if kind == "Flower clips" {
            // a few small clips besides the main cluster
            for d in [SIMD3<Float>(-0.6, 0.7, 0.3), SIMD3<Float>(-0.1, 0.9, 0.35), SIMD3<Float>(0.75, 0.25, 0.25)] {
                let n = simd_normalize(d)
                fb.blossom(surface(n), n, radius: 0.009, petals: 5, rings: 2, color: ["pink", "lilac", "peach"][Int(fb.rnd(0, 2.99))])
                fb.leaf(surface(n), n, along: fb.frame(n).0, length: 0.018)
            }
        } else {
            cluster(SIMD3<Float>(-side * 0.55, 0.78, 0.3), scale: 0.6)
        }
        return fb.meshes.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }
}

// MARK: - Clear fairy wings (Joseph's fairy photoshoot): our own, not the library's
extension MHCharacter {
    /// The vein pattern on a clear, faintly pink membrane (drawn once): veins fan out from the root at the left-middle
    /// of the image, cross veins join them, a heavier vein runs round the edge.
    static let clearWingImage: CGImage? = {
        let w = 1024, h = 1024
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // membrane
        ctx.setFillColor(CGColor(red: 1.0, green: 0.92, blue: 0.93, alpha: 0.1))      // nearly clear, like glass
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let vein = CGColor(red: 0.9, green: 0.36, blue: 0.26, alpha: 0.92)              // red-orange veins (her wings)
        ctx.setStrokeColor(vein)
        ctx.setLineCap(.round)
        var rng = HairCore.HairRandom(s: 0xF41E)
        let root = CGPoint(x: 0, y: CGFloat(h) / 2)
        // main veins fanning out, each forking once
        var ends: [CGPoint] = []
        for k in 0..<11 {
            let a = (Double(k) / 10 - 0.5) * 2.4
            let len = 900 + Double(rng.next()) * 200
            let mid = CGPoint(x: root.x + CGFloat(cos(a) * len * 0.5), y: root.y + CGFloat(sin(a) * len * 0.5))
            let end = CGPoint(x: root.x + CGFloat(cos(a) * len), y: root.y + CGFloat(sin(a) * len))
            ctx.setLineWidth(k % 3 == 0 ? 6 : 4)
            ctx.move(to: root); ctx.addQuadCurve(to: end, control: CGPoint(x: mid.x + 40, y: mid.y - 30)); ctx.strokePath()
            let fork = CGPoint(x: mid.x + CGFloat(cos(a + 0.35) * len * 0.45), y: mid.y + CGFloat(sin(a + 0.35) * len * 0.45))
            ctx.setLineWidth(3); ctx.move(to: mid); ctx.addLine(to: fork); ctx.strokePath()
            ends.append(end)
        }
        // cross veins: short links between neighbouring veins, more toward the edge (cells)
        ctx.setLineWidth(2.2)
        for k in 0..<10 {
            for s in 0..<11 {                                                            // more cross veins: her cells
                let t = 0.18 + Double(s) * 0.075 + Double(rng.next()) * 0.03
                let a0 = (Double(k) / 10 - 0.5) * 2.4, a1 = (Double(k + 1) / 10 - 0.5) * 2.4
                let r = t * 1000
                ctx.move(to: CGPoint(x: root.x + CGFloat(cos(a0) * r), y: root.y + CGFloat(sin(a0) * r)))
                ctx.addLine(to: CGPoint(x: root.x + CGFloat(cos(a1) * r * (0.95 + Double(rng.next()) * 0.1)), y: root.y + CGFloat(sin(a1) * r)))
                ctx.strokePath()
            }
        }
        return ctx.makeImage()
    }()

    static func clearWingMaterial() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = clearWingImage
        // see-through from the image's own alpha (clear membrane, solid veins): set through the transparent channel —
        // the diffuse alpha alone left the wings solid in the renders
        m.transparent.contents = clearWingImage
        m.roughness.contents = 0.12
        m.metalness.contents = 0.0
        m.isDoubleSided = true
        m.transparencyMode = .aOne
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        // iridescence: the clear membrane shifts through pink, gold and blue with the viewing angle
        m.shaderModifiers = [.surface: """
            float f = 1.0 - abs(dot(normalize(_surface.normal), normalize(_surface.view)));
            float3 film = 0.5 + 0.5 * cos(6.2831 * (f * 1.3 + float3(0.0, 0.33, 0.67)));
            _surface.diffuse.rgb = mix(_surface.diffuse.rgb, film, 0.12 * (1.0 - _surface.diffuse.a));
            """]
        return m
    }

    /// Four lobes (two big upper wings, two smaller lower ones) from the upper back, angled back in a shallow V,
    /// following the upper back bone.
    static func clearWings(body: Mesh, heads: [SIMD3<Float>], lib: MHLibrary) -> Mesh? {
        guard let sb = lib.bones.firstIndex(where: { $0.name == "spine03" }) ?? lib.bones.firstIndex(where: { $0.name == "spine04" }) else { return nil }
        let S = heads[sb]
        // the back's surface behind that joint
        let back = body.positions.filter { abs($0.x - S.x) < 0.06 && abs($0.y - S.y) < 0.06 && $0.z < S.z }
        let backZ = (back.map(\.z).min() ?? (S.z - 0.1)) - 0.02
        let root = SIMD3<Float>(S.x, S.y + 0.02, backZ)
        let bind = (bones: SIMD4<UInt32>(UInt32(sb), 0, 0, 0), weights: SIMD4<Float>(1, 0, 0, 0))
        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        // a lobe: outline points in its own plane (x out, y up) from the root, metres; u along x, v along y
        func lobe(_ sx: Float, _ outline: [(Float, Float)], span: Float) {
            let start = UInt32(out.positions.count)
            let back3 = SIMD3<Float>(0, 0, -1)
            let outward = simd_normalize(SIMD3<Float>(sx, 0, 0) + back3 * 0.55)          // the V: each side angled back
            func place(_ x: Float, _ y: Float) -> SIMD3<Float> {
                let bow: Float = 0.04 * (x / span) * (x / span)                               // a gentle curve back to the tips
                let p: SIMD3<Float> = root + outward * x + SIMD3<Float>(0, y, 0)
                return p + back3 * bow + SIMD3<Float>(sx * 0.012, 0, 0)
            }
            out.positions.append(place(0, 0)); out.uvs += [0, 0.5]; out.influences.append(bind)
            for (x, y) in outline {
                out.positions.append(place(x, y))
                out.uvs += [x / span, 0.5 + y / (span * 1.1)]
                out.influences.append(bind)
            }
            for k in 1..<UInt32(outline.count) { out.triangles += [start, start + k, start + k + 1] }
        }
        // outlines traced round each lobe (her wings: long rounded upper wings, shorter lower ones)
        func shape(_ length: Float, _ height: Float, lift: Float, n: Int = 22) -> [(Float, Float)] {
            var pts: [(Float, Float)] = []
            for i in 0...n {
                let t: Float = Float(i) / Float(n) * Float.pi
                let x: Float = length * (0.5 - 0.5 * cos(t)) + length * 0.08 * sin(t)
                let along: Float = x / length
                let y: Float = lift * along + height * sin(t) * (0.55 + 0.45 * along) - height * 0.25 * sin(t)
                pts.append((x, y))
            }
            return pts
        }
        for sx: Float in [-1, 1] {
            // her wings: broad rounded upper wings, long teardrop lower wings, about a third bigger than before
            lobe(sx, shape(0.55, 0.28, lift: 0.3), span: 0.55)          // upper wing, up and out
            lobe(sx, shape(0.42, 0.15, lift: -0.34), span: 0.55)        // lower wing, down and out
        }
        return out
    }
}

// MARK: - Outfit dye (Joseph's fairy photoshoot: a pastel tie-dye organza gown)
extension MHLibrary {
    private static var dyeCache: [String: CGImage] = [:]
    private static let dyeLock = NSLock()

    /// A garment's own fabric (its folds and shading kept), dyed: "pastel-tie-dye" (butter yellow washed with pink and
    /// lavender blotches) or a "#RRGGBB" colour.
    func dyed(_ relative: String, spec: String) -> CGImage? {
        let key = relative + "|" + spec
        MHLibrary.dyeLock.lock(); if let c = MHLibrary.dyeCache[key] { MHLibrary.dyeLock.unlock(); return c }; MHLibrary.dyeLock.unlock()
        guard let ci = CIImage(contentsOf: url(relative)),
              let src = CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(ci, from: ci.extent) else { return nil }
        let w = src.width, h = src.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        // the fabric's brightness carries its folds; the dye gives the colour. Taken from a softened copy, so a printed
        // pattern in the original fabric (dots, sequins) doesn't show through — it reads as smooth sheer fabric
        let soft = ci.clampedToExtent().applyingGaussianBlur(sigma: Double(max(w, h)) / 160).cropped(to: ci.extent)
        guard let softImg = CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(soft, from: ci.extent),
              let lctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let ldata = lctx.data else { return nil }
        lctx.draw(softImg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let lp = ldata.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var lum: [Float] = []; lum.reserveCapacity(w * h)
        var mean: Float = 0
        for i in 0..<(w * h) {
            let o = i * 4
            let l: Float = (0.3 * Float(lp[o]) + 0.59 * Float(lp[o + 1]) + 0.11 * Float(lp[o + 2])) / 255
            lum.append(l); mean += l
        }
        mean = max(0.05, mean / Float(w * h))
        let hex = spec.hasPrefix("#") ? MHCharacter.color(hex: spec) : nil
        let solid: SIMD3<Float>? = hex.flatMap { $0.usingColorSpace(.deviceRGB) }.map { SIMD3(Float($0.redComponent), Float($0.greenComponent), Float($0.blueComponent)) }
        let yellow = SIMD3<Float>(1.0, 0.86, 0.5), pink = SIMD3<Float>(1.0, 0.66, 0.8), lilac = SIMD3<Float>(0.8, 0.7, 1.0)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x, o = i * 4
                let u = Float(x) / Float(w), v = Float(y) / Float(h)
                var c: SIMD3<Float>
                if let solid { c = solid } else {
                    // soft blotches, like dye soaked into sheer fabric
                    let s1: Float = 0.5 + 0.5 * sin(u * 9.1 + sin(v * 7.3) * 1.7 + 1.3) * sin(v * 6.2 + sin(u * 5.1) * 2.1)
                    let s2: Float = 0.5 + 0.5 * sin(u * 13.7 + v * 4.9 + sin(u * 3.3 + v * 8.1) * 2.3)
                    let k1: Float = s1 * s1 * (3 - 2 * s1), k2: Float = max(0, s2 - 0.55) / 0.45
                    c = yellow + (pink - yellow) * k1
                    c = c + (lilac - c) * (k2 * 0.7)
                }
                let shade: Float = min(1.15, 0.55 + 0.5 * lum[i] / mean)
                let a = Float(px[o + 3])
                px[o] = UInt8(min(a, c.x * shade * a)); px[o + 1] = UInt8(min(a, c.y * shade * a)); px[o + 2] = UInt8(min(a, c.z * shade * a))
            }
        }
        guard let img = ctx.makeImage() else { return nil }
        MHLibrary.dyeLock.lock(); MHLibrary.dyeCache[key] = img; MHLibrary.dyeLock.unlock()
        return img
    }
}

/// Our own flowers and trinkets (her photos): blossoms, dahlias, leaves, stars, beads, crystals, gold sprigs, a
/// starburst globe — shared by the hair flowers and the dress flowers.
final class FlowerBuilder {
    var meshes: [String: MHCharacter.Mesh] = [:]
    let bind: (bones: SIMD4<UInt32>, weights: SIMD4<Float>)
    init(bind: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), seed: UInt64) { self.bind = bind; self.rng = HairCore.HairRandom(s: seed) }
    func add(_ name: String, _ pts: [SIMD3<Float>], _ tris: [UInt32]) {
        let key = "mh_headpiece_" + name
        var m = meshes[key] ?? MHCharacter.Mesh(positions: [], uvs: [], triangles: [], influences: [])
        let b = UInt32(m.positions.count)
        m.positions += pts; m.uvs += [Float](repeating: 0.5, count: pts.count * 2)
        m.influences += [(bones: SIMD4<UInt32>, weights: SIMD4<Float>)](repeating: bind, count: pts.count)
        m.triangles += tris.map { $0 + b }
        meshes[key] = m
    }
    var rng: HairCore.HairRandom
    func rnd(_ a: Float, _ b: Float) -> Float { a + (b - a) * rng.next() }
    func frame(_ n: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        let u = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? SIMD3<Float>(0, 1, 0) : SIMD3<Float>(1, 0, 0)))
        return (u, simd_cross(n, u))
    }
    /// petals round a centre, cupped up from the surface; rings of them for a rose
    func blossom(_ at: SIMD3<Float>, _ n: SIMD3<Float>, radius: Float, petals: Int, rings: Int, color: String) {
        let (u, v) = frame(n)
        for ring in 0..<rings {
            let rr = radius * (1 - 0.3 * Float(ring)), lift = 0.25 + 0.35 * Float(ring), turn = rnd(0, 1)
            for k in 0..<petals {
                let slot: Float = Float(k) + turn + 0.5 * Float(ring)
                let a0: Float = slot / Float(petals) * 2 * Float.pi
                let half: Float = Float.pi / Float(petals) * 1.15
                var pts: [SIMD3<Float>] = [at + n * (0.002 * Float(ring))]
                for j in 0...4 {
                    let a: Float = a0 - half + 2 * half * Float(j) / 4
                    let dj: Float = abs(Float(j) - 2) / 2
                    let e: Float = 1 - 0.35 * dj * dj                                  // rounded petal tip
                    let radial: SIMD3<Float> = u * cos(a) + v * sin(a)
                    let q: SIMD3<Float> = at + radial * (rr * e) + n * (rr * lift * e)
                    pts.append(q)
                }
                var tris: [UInt32] = []
                for k in 1...4 { let a = UInt32(k); tris += [0, a, a + 1] }
                add(color, pts, tris)
            }
        }
        dome(at + n * 0.002, n, radius: radius * 0.22, color: "yellow")
    }
    /// a low dome (flower centre, pompom)
    func dome(_ at: SIMD3<Float>, _ n: SIMD3<Float>, radius: Float, color: String, bumpy: Bool = false) {
        let (u, v) = frame(n)
        var pts: [SIMD3<Float>] = []; var tris: [UInt32] = []
        let rows = bumpy ? 7 : 4, cols = bumpy ? 16 : 8
        for i in 0...rows {
            let span: Float = Float.pi / 2 * (bumpy ? 1.6 : 1)
            let th: Float = Float(i) / Float(rows) * span
            for k in 0..<cols {
                let ph = Float(k) / Float(cols) * 2 * .pi
                let bump: Float = bumpy ? 1 + 0.12 * sin(Float(k) * 2.7 + Float(i) * 1.9) : 1
                let radial: SIMD3<Float> = u * cos(ph) + v * sin(ph)
                let up: Float = radius * cos(th) * bump * (bumpy ? 1 : 0.6)
                let q: SIMD3<Float> = at + radial * (radius * sin(th) * bump) + n * up
                pts.append(q)
            }
        }
        for i in 0..<rows { for k in 0..<cols {
            let a = UInt32(i * cols + k), b = UInt32(i * cols + (k + 1) % cols), c = UInt32(cols)
            let a2: UInt32 = a + c, b2: UInt32 = b + c
            tris += [a, a2, b, b, a2, b2]
        } }
        add(color, pts, tris)
    }
    func leaf(_ at: SIMD3<Float>, _ n: SIMD3<Float>, along: SIMD3<Float>, length: Float) {
        let w = simd_normalize(simd_cross(n, along))
        var pts: [SIMD3<Float>] = []
        for j in 0...4 {
            let t = Float(j) / 4, half = 0.32 * length * sin(t * .pi)
            let c: SIMD3<Float> = at + along * (length * t) + n * (0.004 * sin(t * .pi))
            pts += [c - w * half, c + w * half]
        }
        var tris: [UInt32] = []
        for j in 0..<4 { let a = UInt32(j * 2); tris += [a, a + 2, a + 1, a + 1, a + 2, a + 3] }
        add("leaf", pts, tris)
    }
    func star(_ at: SIMD3<Float>, _ n: SIMD3<Float>, radius: Float) {
        let (u, v) = frame(n)
        var pts: [SIMD3<Float>] = [at + n * 0.003]
        for k in 0..<10 {
            let a = Float(k) / 10 * 2 * .pi, r = k % 2 == 0 ? radius : radius * 0.45
            let radial: SIMD3<Float> = u * cos(a) + v * sin(a)
            pts.append(at + radial * r)
        }
        var tris: [UInt32] = []
        for k in 0..<10 { let a = UInt32(k + 1), b = UInt32((k + 1) % 10 + 1); tris += [0, a, b] }
        add("gold", pts, tris)
    }
    /// a pompom dahlia (her magenta one): many small cupped petals all round a ball, each pointing out from it
    func dahlia(_ c: SIMD3<Float>, radius: Float) {
        let count = 90, golden = Float.pi * (3 - Float(5).squareRoot())
        for k in 0..<count {
            let y: Float = 1 - 2 * (Float(k) + 0.5) / Float(count)
            let rr: Float = (1 - y * y).squareRoot(), a: Float = golden * Float(k)
            let d = SIMD3<Float>(rr * cos(a), y, rr * sin(a))
            let (u, v) = frame(d)
            let base: SIMD3<Float> = c + d * (radius * 0.55)
            let tip: SIMD3<Float> = c + d * radius
            let w: Float = radius * 0.22
            // a little cupped tube: two sides meeting at the tip
            add("magenta", [base - u * w, base + v * w, base + u * w, base - v * w, tip], [0, 1, 4, 1, 2, 4, 2, 3, 4, 3, 0, 4])
        }
    }
    /// a clear globe with a gold starburst inside (the round ornament beside her ear)
    func globe(_ c: SIMD3<Float>, radius: Float) {
        var pts: [SIMD3<Float>] = []; var tris: [UInt32] = []
        let rows = 12, cols = 20
        for i in 0...rows {
            let th: Float = Float(i) / Float(rows) * Float.pi
            for k in 0..<cols {
                let ph: Float = Float(k) / Float(cols) * 2 * Float.pi
                let d = SIMD3<Float>(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
                pts.append(c + d * radius)
            }
        }
        for i in 0..<rows { for k in 0..<cols {
            let a = UInt32(i * cols + k), b = UInt32(i * cols + (k + 1) % cols), cc = UInt32(cols)
            let a2: UInt32 = a + cc, b2: UInt32 = b + cc
            tris += [a, a2, b, b, a2, b2]
        } }
        add("glass", pts, tris)
        // the starburst: fine gold rays from the middle, each ending in a tiny bead
        let rays = 70, golden = Float.pi * (3 - Float(5).squareRoot())
        for k in 0..<rays {
            let y: Float = 1 - 2 * (Float(k) + 0.5) / Float(rays)
            let rr: Float = (1 - y * y).squareRoot(), a: Float = golden * Float(k)
            let d = SIMD3<Float>(rr * cos(a), y, rr * sin(a))
            let (u, _) = frame(d)
            let end: SIMD3<Float> = c + d * (radius * 0.78)
            let w: Float = 0.0004
            add("gold", [c - u * w, c + u * w, end + u * w, end - u * w], [0, 1, 2, 0, 2, 3])
            bead(end, radius: 0.0012, color: "gold")
        }
    }
    func bead(_ c: SIMD3<Float>, radius: Float, color: String) {
        // an octahedron: small enough that it reads as round
        let p: [SIMD3<Float>] = [c + SIMD3(radius, 0, 0), c - SIMD3(radius, 0, 0), c + SIMD3(0, radius, 0),
                                 c - SIMD3(0, radius, 0), c + SIMD3(0, 0, radius), c - SIMD3(0, 0, radius)]
        add(color, p, [0, 2, 4, 2, 1, 4, 1, 3, 4, 3, 0, 4, 2, 0, 5, 1, 2, 5, 3, 1, 5, 0, 3, 5])
    }
    /// a clear quartz point (six-sided, pointed), standing up out of the band
    func crystal(_ base: SIMD3<Float>, _ up: SIMD3<Float>, length: Float, radius: Float) {
        let (u, v) = frame(up)
        var pts: [SIMD3<Float>] = []
        for ring in 0..<2 {
            let c: SIMD3<Float> = base + up * (ring == 0 ? 0 : length * 0.7)
            for k in 0..<6 {
                let a: Float = Float(k) / 6 * 2 * Float.pi
                let radial: SIMD3<Float> = u * cos(a) + v * sin(a)
                pts.append(c + radial * radius)
            }
        }
        pts.append(base + up * length)
        var tris: [UInt32] = []
        for k in 0..<6 {
            let a = UInt32(k), b = UInt32((k + 1) % 6)
            tris += [a, a + 6, b, b, a + 6, b + 6, a + 6, 12, b + 6]
        }
        add("crystal", pts, tris)
    }
    /// a gold wire sprig with pearls (the fine gold sprays in her crown)
    func sprig(_ base: SIMD3<Float>, _ up: SIMD3<Float>, length: Float) {
        let (u, _) = frame(up)
        for b in 0..<4 {
            let side = simd_normalize(up + u * rnd(-0.7, 0.7) + simd_cross(up, u) * rnd(-0.5, 0.5))
            let end: SIMD3<Float> = base + side * (length * rnd(0.6, 1.0))
            let w: Float = 0.0005
            add("gold", [base - u * w, base + u * w, end + u * w, end - u * w], [0, 1, 2, 0, 2, 3])
            bead(end, radius: 0.0022, color: b % 2 == 0 ? "pearl" : "gold")
        }
    }
    /// a cluster on one side of the top (her left in the photos)
}
