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
        "mh_headpiece_blue": (NSColor(calibratedRed: 0.4, green: 0.6, blue: 0.98, alpha: 1), 0, 0.6),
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
        if a.dressFlowers == true, let o = outfit {
            for (name, mesh) in dressFlowers(outfit: o, heads: heads, lib: lib) where !mesh.triangles.isEmpty {
                parts.append(part(mesh, name: name + "_dress", item: nil))
            }
        }
        if a.accessory == "Clear Fairy Wings", let wings = clearWings(body: body, heads: heads, lib: lib) {
            parts.append(part(wings.upper, name: "mh_wings_clear_upper", item: nil))
            parts.append(part(wings.lower, name: "mh_wings_clear_lower", item: nil))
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
            // round the neckline and over her left shoulder
            (0.13, 0.04, 1.0, "pink"), (0.12, 0.13, 0.85, "lilac"), (0.105, 0.22, 0.7, "viola"), (0.095, 0.3, 1.0, "pink"),
            (0.05, 0.18, 1.0, "lilac"), (0.0, 0.2, 0.6, "forgetmenot"), (-0.05, 0.2, 1.1, "clematis"), (-0.1, 0.17, 0.8, "pink"),
            (0.035, 0.3, 1.1, "yellow"), (-0.02, 0.32, 0.9, "pink"), (0.07, 0.4, 0.8, "lilac"), (-0.07, 0.34, 0.6, "viola"),
            // cascading down to the waist
            (0.02, 0.48, 1.0, "lilac"), (-0.04, 0.58, 1.3, "clematis"), (0.05, 0.62, 0.8, "pink"), (0.0, 0.72, 0.6, "forgetmenot"),
            (-0.06, 0.8, 0.9, "yellow"), (0.03, 0.86, 0.9, "lilac"), (-0.02, 0.96, 1.2, "clematis"),
            // a few on the skirt
            (0.02, 1.2, 0.9, "pink"), (-0.03, 1.5, 0.8, "lilac"), (0.01, 1.85, 0.7, "viola")]
        let span = max(0.2, N.y - W.y)
        for (x, t, size, kind) in spots {
            let y = N.y - 0.04 - t * span
            guard let at = front(N.x + x, y) else { continue }
            let b = t < 0.5 ? chest : t < 1.05 ? waist : hips
            let f = fb(b)
            let n = simd_normalize(SIMD3<Float>(x * 2.5, 0.1, 1))
            let r: Float = 0.034 * size
            switch kind {
            case "clematis":   // six long pointed petals, deep purple, yellow centre (big, like hers)
                f.blossom(at + n * 0.004, n, radius: r * 1.6, petals: 6, rings: 1, color: "purple", pointed: true)
            case "viola":      // small yellow pansy
                f.blossom(at + n * 0.004, n, radius: r * 0.5, petals: 5, rings: 1, color: "yellow")
            case "forgetmenot": // tiny blue five-petal flowers, a few together
                let (fu, fv) = f.frame(n)
                for k in 0..<3 {
                    let o: SIMD3<Float> = (fu * cos(Float(k) * 2.1) + fv * sin(Float(k) * 2.1)) * (r * 0.5)
                    f.blossom(at + o + n * 0.005, n, radius: r * 0.28, petals: 5, rings: 1, color: "blue")
                }
            case "yellow":
                f.blossom(at + n * 0.004, n, radius: r * 0.8, petals: 6, rings: 3, color: "yellow")
            default:
                f.blossom(at + n * 0.004, n, radius: r, petals: 6, rings: 3, color: kind)
            }
            let (u, v) = f.frame(n)
            f.leaf(at + n * 0.002, n, along: simd_normalize(u * 0.8 + v * f.rnd(-0.6, 0.6)), length: r * 1.6)
            if kind == "pink" || kind == "yellow" { f.leaf(at + n * 0.002, n, along: simd_normalize(-u * 0.7 + v * f.rnd(-0.6, 0.6)), length: r * 1.3) }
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

    /// The ear types offered: the human ear and four elf ears (Joseph's references)
    static let earOptions = ["Human", "Subtle", "Swept", "Long", "Wide"]

    /// Pointed ears: each ear itself drawn into a point (the rim and bowl running on into the tip), so the point keeps
    /// the ear's own skin, folds and shading. (A separate cone on top of the ear read as a small horn floating over
    /// it.) Deterministic in position, so the split copies of a seam vertex move together.
    /// - Subtle: a natural, broad ear rising to a soft point up and back, close to the head
    /// - Swept: a longer point swept well back, at about 45 degrees
    /// - Long: a tall leaf about twice the ear's height, swept up and back and standing a little off the head
    /// - Wide: long points reaching out to the sides and a little up and back, through the hair
    static func pointEars(_ body: inout Mesh, head H: SIMD3<Float>, style: String) {
        func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - e0) / (e1 - e0))); return t * t * (3 - 2 * t) }
        for sx: Float in [-1, 1] {
            // the ear: body points out at the side of the head, from a little below to a little above the head joint
            let idx = body.positions.indices.filter {
                let p = body.positions[$0]
                return (p.x - H.x) * sx > 0.05 && p.y > H.y - 0.045 && p.y < H.y + 0.04 && p.z > H.z - 0.06 && p.z < H.z + 0.025
            }
            guard let outMost = idx.map({ (body.positions[$0].x - H.x) * sx }).max() else { continue }
            // the side of the head: how far out the scalp is just above the ear (the ear is what stands out beyond it;
            // a fixed depth from the ear's rim reached into the scalp, and long points tore it away in shards)
            let shell0 = idx.filter { (body.positions[$0].x - H.x) * sx > outMost - 0.012 }
            guard shell0.count > 8, let top0 = shell0.map({ body.positions[$0].y }).max() else { continue }
            let zs = shell0.map { body.positions[$0].z }
            let zLo = (zs.min() ?? H.z) - 0.005, zHi = (zs.max() ?? H.z) + 0.005
            var above = idx.filter { let p = body.positions[$0]; return p.y > top0 + 0.006 && p.z > zLo && p.z < zHi }
                .map { (body.positions[$0].x - H.x) * sx }.sorted()
            if above.isEmpty { above = [outMost - 0.022] }
            let headSide = above[above.count / 2]
            func earness(_ p: SIMD3<Float>) -> Float { smooth(headSide + 0.002, headSide + 0.01, (p.x - H.x) * sx) }
            let shell = idx.filter { earness(body.positions[$0]) > 0.5 }
            guard shell.count > 8, let topI = shell.max(by: { body.positions[$0].y < body.positions[$1].y }) else { continue }
            let top = body.positions[topI]
            let mid = shell.reduce(SIMD3<Float>(repeating: 0)) { $0 + body.positions[$1] } / Float(shell.count)
            let ht = max(0.01, top.y - mid.y)
            // per type: the point's direction and length, how far down the ear the stretch starts, and how much the rim
            // closes front to back toward the tip. The whole ear moves as one, front and back faces together.
            let dir: SIMD3<Float>, len: Float, from: Float, pinch: Float
            switch style {
            case "Long": dir = simd_normalize(SIMD3(sx * 0.4, 0.72, -0.56)); len = 0.058; from = -0.45; pinch = 0.7
            case "Wide": dir = simd_normalize(SIMD3(sx * 0.88, 0.32, -0.34)); len = 0.062; from = -0.35; pinch = 0.7
            case "Swept": dir = simd_normalize(SIMD3(sx * 0.3, 0.6, -0.74)); len = 0.046; from = -0.45; pinch = 0.65
            default:     dir = simd_normalize(SIMD3(sx * 0.2, 0.72, -0.66)); len = 0.034; from = -0.5; pinch = 0.5
            }
            for i in idx {
                var p = body.positions[i]
                // never the scalp above the ear
                guard p.y <= top.y + 0.001 else { continue }
                let w = earness(p) * smooth(from, 1.0, (p.y - mid.y) / ht)
                guard w > 0 else { continue }
                p.z += (top.z - p.z) * pinch * pow(w, 1.4)
                p += dir * (len * pow(w, 1.9))
                body.positions[i] = p
            }
        }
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
    /// One wing drawn as it really looks (her wings): its true outline, a vein all round the edge, veins branching out
    /// from the root, cross veins making cells, on clear glass with a faint pink-gold shimmer. Transparent outside the
    /// outline, so the flat card carrying it shows exactly the wing's shape.
    /// upper: a broad wing rising up and out with a rounded tip and a wavy back edge; lower: a long teardrop down and out.
    static func wingImage(upper: Bool) -> CGImage? {
        let S = 1024
        guard let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        func P(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * Double(S), y: y * Double(S)) }
        let root: CGPoint
        let path = CGMutablePath()
        var rim: [CGPoint] = []          // points along the outer edge, where the main veins end
        if upper {
            // long, swept out and a little up, tapering to a rounded tip (her photos)
            root = P(0.02, 0.3)
            path.move(to: root)
            path.addCurve(to: P(0.95, 0.9), control1: P(0.3, 0.72), control2: P(0.7, 0.96))          // leading edge
            path.addCurve(to: P(0.9, 0.62), control1: P(1.0, 0.86), control2: P(0.99, 0.7))           // the tip
            let scallops: [(Double, Double)] = [(0.8, 0.5), (0.68, 0.4), (0.55, 0.31), (0.42, 0.24), (0.28, 0.2), (0.14, 0.2)]
            var prev = (0.9, 0.62)
            for s in scallops {
                path.addQuadCurve(to: P(s.0, s.1), control: P((prev.0 + s.0) / 2 + 0.015, (prev.1 + s.1) / 2 - 0.025))
                prev = s
            }
            path.addLine(to: root)
            // veins run lengthwise, nearly parallel, ending along the tip and the back edge
            rim = [(0.6, 0.86), (0.75, 0.9), (0.88, 0.88), (0.95, 0.78), (0.9, 0.64), (0.8, 0.52), (0.68, 0.42), (0.55, 0.33), (0.4, 0.26)].map { P($0.0, $0.1) }
        } else {
            // a rounded paddle hanging down and out
            root = P(0.03, 0.9)
            path.move(to: root)
            path.addCurve(to: P(0.82, 0.22), control1: P(0.35, 0.92), control2: P(0.8, 0.55))
            path.addCurve(to: P(0.5, 0.06), control1: P(0.86, 0.02), control2: P(0.62, -0.02))
            path.addCurve(to: root, control1: P(0.3, 0.2), control2: P(0.1, 0.62))
            rim = [(0.35, 0.82), (0.58, 0.66), (0.76, 0.46), (0.8, 0.24), (0.68, 0.08), (0.5, 0.07), (0.36, 0.2), (0.24, 0.42)].map { P($0.0, $0.1) }
        }
        // clear glass with a faint pink-to-gold shimmer
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [CGColor(red: 1, green: 0.8, blue: 0.6, alpha: 0.26), CGColor(red: 1, green: 0.82, blue: 0.86, alpha: 0.16),
                                       CGColor(red: 1, green: 0.9, blue: 0.95, alpha: 0.1)] as CFArray, locations: [0, 0.5, 1])!
        ctx.drawRadialGradient(grad, startCenter: root, startRadius: 0, endCenter: root, endRadius: CGFloat(S) * 1.1, options: [.drawsAfterEndLocation])
        // veins: red-orange, branching from the root to the edge, forking, then cross veins making cells
        let vein = CGColor(red: 0.88, green: 0.33, blue: 0.22, alpha: 0.95)
        ctx.setStrokeColor(vein); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        var rng = HairCore.HairRandom(s: upper ? 0xB0771 : 0xB0772)
        func r(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(rng.next()) }
        var lines: [[CGPoint]] = []
        for (k, end) in rim.enumerated() {
            // a gently curving vein, sampled so the cross veins can join neighbours
            let bend = CGPoint(x: (root.x + end.x) / 2 + CGFloat(r(-12, 12)), y: (root.y + end.y) / 2 + CGFloat(r(-14, 4)))
            var pts: [CGPoint] = []
            for i in 0...20 {
                let t = CGFloat(i) / 20
                let a = (1 - t) * (1 - t), b = 2 * (1 - t) * t, c = t * t
                pts.append(CGPoint(x: a * root.x + b * bend.x + c * end.x, y: a * root.y + b * bend.y + c * end.y))
            }
            lines.append(pts)
            ctx.setLineWidth(k % 3 == 0 ? 7 : 5)
            ctx.move(to: pts[0]); for q in pts.dropFirst() { ctx.addLine(to: q) }; ctx.strokePath()
            // a fork two-thirds out
            let f = pts[Int(r(9, 15))]
            // a thick joint where it branches (her wings' veins swell at the forks)
            ctx.setFillColor(vein); ctx.fillEllipse(in: CGRect(x: f.x - 7, y: f.y - 5, width: 14, height: 10))
            ctx.setLineWidth(3)
            ctx.move(to: f); ctx.addLine(to: CGPoint(x: f.x + (end.x - f.x) * 1.1 + CGFloat(r(-60, 60)), y: f.y + (end.y - f.y) * 1.1 + CGFloat(r(-60, 60)))); ctx.strokePath()
        }
        ctx.setLineWidth(2.2)
        for k in 0..<(lines.count - 1) {
            for i in stride(from: 5, to: 20, by: 2) {
                let a = lines[k][i], b = lines[k + 1][min(20, i + Int(r(-1, 1.99)))]
                ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            }
        }
        ctx.restoreGState()
        // the edge vein all round
        ctx.addPath(path); ctx.setStrokeColor(vein); ctx.setLineWidth(9); ctx.strokePath()
        return ctx.makeImage()
    }
    static let upperWingImage: CGImage? = wingImage(upper: true)
    static let lowerWingImage: CGImage? = wingImage(upper: false)

    static func clearWingMaterial(upper: Bool) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        let img = upper ? upperWingImage : lowerWingImage
        m.diffuse.contents = img
        m.transparent.contents = img             // see-through from the picture's own alpha: clear glass, solid veins
        m.transparencyMode = .aOne
        m.roughness.contents = 0.1
        m.metalness.contents = 0.0
        m.isDoubleSided = true
        m.blendMode = .alpha
        m.writesToDepthBuffer = false
        // a faint shimmer with the viewing angle, on the glass only
        m.shaderModifiers = [.surface: """
            float f = 1.0 - abs(dot(normalize(_surface.normal), normalize(_surface.view)));
            float3 film = 0.5 + 0.5 * cos(6.2831 * (f * 1.2 + float3(0.0, 0.33, 0.67)));
            _surface.diffuse.rgb = mix(_surface.diffuse.rgb, film, 0.1 * f);
            """]
        return m
    }

    /// Her wings from the upper back: two broad upper wings rising up and out and two teardrop lower wings down and
    /// out, angled back in a shallow V, each a gently bent card carrying its picture. Upper and lower as two parts.
    static func clearWings(body: Mesh, heads: [SIMD3<Float>], lib: MHLibrary) -> (upper: Mesh, lower: Mesh)? {
        guard let sb = lib.bones.firstIndex(where: { $0.name == "spine03" }) ?? lib.bones.firstIndex(where: { $0.name == "spine04" }) else { return nil }
        let S = heads[sb]
        let back = body.positions.filter { abs($0.x - S.x) < 0.06 && abs($0.y - S.y) < 0.06 && $0.z < S.z }
        let backZ = (back.map(\.z).min() ?? (S.z - 0.1)) - 0.025
        let root = SIMD3<Float>(S.x, S.y + 0.03, backZ)
        let bind = (bones: SIMD4<UInt32>(UInt32(sb), 0, 0, 0), weights: SIMD4<Float>(1, 0, 0, 0))
        func card(_ sx: Float, width: Float, height: Float, rootV: Float, into out: inout Mesh) {
            let back3 = SIMD3<Float>(0, 0, -1)
            let outward = simd_normalize(SIMD3<Float>(sx, 0, 0) + back3 * 0.5)
            let n = 8, start = UInt32(out.positions.count)
            for j in 0...n {
                for i in 0...n {
                    let u = Float(i) / Float(n), v = Float(j) / Float(n)
                    let x: Float = u * width, y: Float = (v - rootV) * height
                    let bow: Float = 0.05 * u * u                                   // the wing curves back toward its tip
                    let p: SIMD3<Float> = root + outward * x + SIMD3<Float>(0, y, 0) + back3 * bow + SIMD3<Float>(sx * 0.01, 0, 0)
                    out.positions.append(p); out.uvs += [u, v]; out.influences.append(bind)
                }
            }
            for j in 0..<n {
                for i in 0..<n {
                    let a = start + UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1), d = c + 1
                    out.triangles += [a, b, d, a, d, c]
                }
            }
        }
        var up = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        var low = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        for sx: Float in [-1, 1] {
            card(sx, width: 0.62, height: 0.46, rootV: 0.3, into: &up)        // upper wing: rises up and out
            card(sx, width: 0.4, height: 0.42, rootV: 0.9, into: &low)       // lower wing: falls down and out
        }
        return (up, low)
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
    func blossom(_ at: SIMD3<Float>, _ n: SIMD3<Float>, radius: Float, petals: Int, rings: Int, color: String, pointed: Bool = false) {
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
                    let e: Float = pointed ? 1 - 0.85 * dj : 1 - 0.35 * dj * dj                                  // rounded petal tip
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
