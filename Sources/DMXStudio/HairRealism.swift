import SceneKit
import simd

// MARK: - Hair realism
//
// The library's hair is textured cards and shells. Three things make it read as hair instead of a painted
// helmet (reference photos from Joseph, 2026-11-30):
//  1. Strand shading: a stretched highlight running across the strands (Kajiya–Kay: a sharp white band and
//     a softer tinted one), instead of flat matte shading.
//  2. Soft edges: the cards' alpha cut sharply made a jagged outline; a second, blended pass draws the thin
//     strand tips that the cut threw away.
//  3. Fibres: thousands of thin tapered strands grown on the hair (flyaways, loose ends) and a fuzzy hairline
//     of short fine hairs along the edge of the hair on the skin, so the hair no longer ends in a hard line.
// Strand direction is taken as flowing away from the crown (combed hair falls from the crown), projected on
// the surface, so it works for every style in the library without per-asset data.

extension MHCharacter {
    /// Crown of the head (hair flows away from it), from the head joint.
    static func crown(heads: [SIMD3<Float>], lib: MHLibrary) -> SIMD3<Float>? {
        guard let h = lib.bones.firstIndex(where: { $0.name == "head" }) else { return nil }
        return heads[h] + SIMD3(0, 0.15, -0.015)
    }

    /// Per-vertex strand direction: away from the crown, along the surface.
    static func strandDirections(_ m: Mesh, crown: SIMD3<Float>) -> [SIMD3<Float>] {
        let n = normals(m.positions, m.triangles)
        return m.positions.indices.map { i in
            var d = m.positions[i] - crown
            if simd_length(d) < 1e-5 { d = SIMD3(0, -1, 0) }
            let nn = n[i]
            var t = d - nn * simd_dot(nn, d)
            if simd_length(t) < 1e-5 { t = SIMD3(0, -1, 0) - nn * simd_dot(nn, SIMD3(0, -1, 0)) }
            return simd_length(t) > 1e-6 ? simd_normalize(t) : SIMD3(0, -1, 0)
        }
    }

    /// The geometry with a tangent source (strand direction) the hair shader reads.
    static func withStrandTangents(_ geo: SCNGeometry, _ dirs: [SIMD3<Float>]) -> SCNGeometry {
        var flat: [Float] = []; flat.reserveCapacity(dirs.count * 3)
        for d in dirs { flat += [d.x, d.y, d.z] }
        let src = SCNGeometrySource(data: flat.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .tangent,
                                    vectorCount: dirs.count, usesFloatComponents: true, componentsPerVector: 3,
                                    bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let sources = geo.sources.filter { $0.semantic != .tangent } + [src]
        let g = SCNGeometry(sources: sources, elements: (0..<geo.elementCount).map { geo.element(at: $0) })
        return g
    }

    /// A Part with its geometry replaced (tangents added), skin binding kept.
    static func replacing(_ p: Part, geometry: SCNGeometry) -> Part {
        var q = Part(name: p.name, item: p.item, geometry: geometry, bones: p.bones, indices: p.indices, weights: p.weights)
        q.morphs = p.morphs
        return q
    }

    /// Kajiya–Kay strand lighting (wrap diffuse + primary white and secondary tinted highlight along the tangent).
    static let hairLighting = """
    float3 N = normalize(_surface.normal);
    float3 T = _surface.tangent;
    T = normalize(T - N * dot(N, T) + float3(0.0, 0.0001, 0.0));
    float3 L = normalize(_light.direction);
    float3 V = normalize(_surface.view);
    float3 H = normalize(L + V);
    float NdotL = dot(N, L);
    float wrapL = clamp((NdotL + 0.4) / 1.4, 0.0, 1.0);
    // about as much of each light as skin and clothes take (their realistic lighting takes roughly a third of it):
    // at full strength a coloured show light swamped the hair's own colour — blonde hair went orange under a warm
    // light while her skin only took a tint (Joseph's stage screenshots)
    _lightingContribution.diffuse += _light.intensity.rgb * wrapL * 0.5;
    float3 T1 = normalize(T + N * 0.10);
    float3 T2 = normalize(T - N * 0.18);
    float d1 = dot(T1, H);
    float d2 = dot(T2, H);
    float s1 = pow(sqrt(max(0.0, 1.0 - d1 * d1)), 160.0);
    float s2 = pow(sqrt(max(0.0, 1.0 - d2 * d2)), 32.0);
    float vis = smoothstep(-0.1, 0.3, NdotL);
    float3 tint = _surface.diffuse.rgb;
    // subtle shine across the strands (game-hair guide: specular kept near the minimum, little edge glare)
    _lightingContribution.specular += _light.intensity.rgb * vis * (s1 * 0.05 + s2 * 0.09 * tint);
    // light through the hair: thin ends and edges glow a little when lit from behind (stage back light)
    float back = pow(clamp(-dot(L, V), 0.0, 1.0), 4.0);
    _lightingContribution.diffuse += _light.intensity.rgb * back * 0.15;
    """

    /// Turn a hair material into strand shading (keeps its texture, alpha and tint).
    /// The room's soft light on the hair, as the room's reflection light falls on skin and clothes (they use the
    /// realistic lighting model, which takes it in; the hair's strand lighting only took in the direct lights). Without
    /// it the hair took its whole colour from the show lights: golden-blonde in a front wash, dull brown when the
    /// moving heads swung away (Joseph's recording) — the lights should tint it, not change it.
    static let hairRoomLight: Float = 0.3
    static let hairRoomLightCode = "_output.color.rgb += _surface.diffuse.rgb * _output.color.a * \(hairRoomLight);"

    static func applyHairShading(_ m: SCNMaterial, cut: Float, solid: Float = 1) {
        m.lightingModel = .blinn
        m.specular.contents = NSColor.white
        m.shininess = 0.2
        m.shaderModifiers = [
            .lightingModel: hairLighting,
            .fragment: "if (_output.color.a < \(cut)) { discard_fragment(); } " + hairRoomLightCode
                + (solid > 1 ? " _output.color *= min(\(solid), 1.0 / max(_output.color.a, 0.001));" : ""),
        ]
    }

    /// The soft second pass: only the thin tips the main pass cut away, blended, after the main hair.
    static func hairSoftPass(_ main: SCNMaterial, cut: Float) -> SCNMaterial {
        let m = (main.copy() as? SCNMaterial) ?? main
        m.writesToDepthBuffer = false
        m.blendMode = .alpha
        m.shaderModifiers = [
            .lightingModel: hairLighting,
            .fragment: "if (_output.color.a >= \(cut) || _output.color.a < \(cut < 0.4 ? 0.05 : 0.25)) { discard_fragment(); } " + hairRoomLightCode,
        ]
        return m
    }

    /// Hair colour as it reads on the textured hair (tint times the textures' average brightness).
    static func hairTone(_ hair: MHItem, _ a: PerformerAppearance) -> NSColor {
        let spec = a.tints?[hair.id] ?? a.tints?["hair"]
        let c = spec.flatMap { color(hex: String($0.prefix(7))) }
            ?? hairColors[min(max(a.hairColor, 0), hairColors.count - 1)].usingColorSpace(.deviceRGB) ?? .black
        return NSColor(deviceRed: c.redComponent * 0.5, green: c.greenComponent * 0.5, blue: c.blueComponent * 0.5, alpha: 1)
    }

    /// Alpha strip for one fibre: soft across its width, fading to the tip.
    static let fiberAlpha: CGImage? = {
        let w = 8, h = 64
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let u = (Float(x) + 0.5) / Float(w), v = (Float(y) + 0.5) / Float(h)   // v: 0 root (top row) … 1 tip
            let across = exp(-pow((u - 0.5) / 0.28, 2))
            let along = min(1, (1 - v) * 1.6) * min(1, v * 12 + 0.4)
            let a = UInt8(max(0, min(255, across * along * 255)))
            let o = (y * w + x) * 4
            px[o] = 255; px[o + 1] = 255; px[o + 2] = 255; px[o + 3] = a
        } }
        let data = Data(px) as CFData
        guard let prov = CGDataProvider(data: data) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }()

    static func fiberMaterial(_ hair: MHItem, _ a: PerformerAppearance) -> SCNMaterial {
        let m = SCNMaterial()
        m.name = "mh_hairfibers"
        m.diffuse.contents = hairTone(hair, a)
        m.transparent.contents = fiberAlpha
        m.transparencyMode = .aOne
        m.blendMode = .alpha
        m.isDoubleSided = true
        m.writesToDepthBuffer = false
        m.lightingModel = .blinn
        m.specular.contents = NSColor.white
        m.shaderModifiers = [.lightingModel: hairLighting]
        return m
    }

    /// Deterministic random numbers (same hair every launch, per style).
    struct FiberRandom {
        var s: UInt64
        mutating func next() -> Float {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Float((s >> 33) & 0xFFFFFF) / Float(0xFFFFFF)
        }
    }

    /// Thin tapered ribbons (root → tip) grown from points; each inherits the skin binding of its root.
    private static func addFiber(_ out: inout Mesh, root: SIMD3<Float>, dir: SIMD3<Float>, normal: SIMD3<Float>,
                                 length: Float, width: Float, lift: Float, curl: Float, sway: Float,
                                 influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>)) {
        let segs = 4
        let side = simd_normalize(simd_cross(normal, dir))
        let base = UInt32(out.positions.count)
        for i in 0...segs {
            let t = Float(i) / Float(segs)
            let p = root + normal * (0.0006 + lift * length * t * t) + dir * (length * t) + side * (sway * length * t * t)
                + normal * (curl * length * t * t * t)
            let w = width * (1 - 0.75 * t)
            out.positions.append(p - side * w)
            out.positions.append(p + side * w)
            out.uvs += [0, t, 1, t]
            out.influences.append(influence); out.influences.append(influence)
        }
        for i in 0..<UInt32(segs) {
            let a = base + i * 2
            out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
        }
    }

    /// Flyaways and loose strands over the hair surface, plus a fuzzy hairline along the scalp layer's edge.
    static func hairFibers(hair: Mesh, scalp: Mesh?, crown: SIMD3<Float>, seed: UInt64) -> Mesh {
        var out = Mesh(positions: [], uvs: [], triangles: [], influences: [])
        var rng = FiberRandom(s: seed | 1)
        let dirs = strandDirections(hair, crown: crown)
        // area-weighted sampling over the drawn hair triangles
        var cum: [Float] = []; var tris: [(Int, Int, Int)] = []; var total: Float = 0
        var t = 0
        while t + 2 < hair.triangles.count {
            let a = Int(hair.triangles[t]), b = Int(hair.triangles[t + 1]), c = Int(hair.triangles[t + 2]); t += 3
            let area = simd_length(simd_cross(hair.positions[b] - hair.positions[a], hair.positions[c] - hair.positions[a])) / 2
            guard area > 0 else { continue }
            total += area; cum.append(total); tris.append((a, b, c))
        }
        var cells = Set<SIMD3<Int32>>()
        for v in Set(hair.triangles) { let q = hair.positions[Int(v)]; cells.insert(SIMD3(Int32((q.x / 0.006).rounded(.down)), Int32((q.y / 0.006).rounded(.down)), Int32((q.z / 0.006).rounded(.down)))) }
        func nearHair(_ q: SIMD3<Float>) -> Bool {
            let c = SIMD3<Int32>(Int32((q.x / 0.006).rounded(.down)), Int32((q.y / 0.006).rounded(.down)), Int32((q.z / 0.006).rounded(.down)))
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 where cells.contains(c &+ SIMD3(dx, dy, dz)) { return true } } }
            return false
        }
        if total > 0 {
            let count = min(5000, max(800, Int(total * 9000)))
            for _ in 0..<count {
                let r = rng.next() * total
                var lo = 0, hi = cum.count - 1
                while lo < hi { let mid = (lo + hi) / 2; if cum[mid] < r { lo = mid + 1 } else { hi = mid } }
                let (a, b, c) = tris[lo]
                var u = rng.next(), v = rng.next(); if u + v > 1 { u = 1 - u; v = 1 - v }
                let p = hair.positions[a] * (1 - u - v) + hair.positions[b] * u + hair.positions[c] * v
                var n = simd_cross(hair.positions[b] - hair.positions[a], hair.positions[c] - hair.positions[a])
                guard simd_length(n) > 1e-9 else { continue }
                n = simd_normalize(n)
                if simd_dot(n, p - (crown - SIMD3(0, 0.08, 0))) < 0 { n = -n }      // outward from the head
                var d = dirs[a] * (1 - u - v) + dirs[b] * u + dirs[c] * v
                d = d - n * simd_dot(n, d); guard simd_length(d) > 1e-5 else { continue }
                d = simd_normalize(d)
                // Short strands lying on the hair. Their tips must stay over the hair: strands that ran past its edge
                // hung on the bare neck as separate dark lines (Joseph: not wanted).
                let length = 0.006 + rng.next() * 0.014
                let tip = p + d * length
                guard nearHair(tip) else { continue }
                addFiber(&out, root: p, dir: d, normal: n,
                         length: length,
                         width: 0.00022 + rng.next() * 0.00012,
                         lift: 0.01 + rng.next() * 0.03,
                         curl: (rng.next() - 0.4) * 0.12, sway: (rng.next() - 0.5) * 0.35,
                         influence: hair.influences[u > 0.5 ? b : (v > 0.5 ? c : a)])
            }
        }
        // Fuzzy hairline: short fine hairs along the edge of the scalp layer, lying on the skin, pointing out of it.
        if let scalp, !scalp.triangles.isEmpty {
            var edgeCount: [UInt64: Int] = [:], opposite: [UInt64: Int] = [:]
            func key(_ i: UInt32, _ j: UInt32) -> UInt64 { let a = min(i, j), b = max(i, j); return (UInt64(a) << 32) | UInt64(b) }
            var t = 0
            while t + 2 < scalp.triangles.count {
                let a = scalp.triangles[t], b = scalp.triangles[t + 1], c = scalp.triangles[t + 2]; t += 3
                for (i, j, o) in [(a, b, c), (b, c, a), (c, a, b)] { let k = key(i, j); edgeCount[k, default: 0] += 1; opposite[k] = Int(o) }
            }
            let sn = normals(scalp.positions, scalp.triangles)
            var made = 0
            for (k, n) in edgeCount where n == 1 {
                let i = Int(k >> 32), j = Int(k & 0xFFFFFFFF)
                guard let o = opposite[k] else { continue }
                let p0 = scalp.positions[i], p1 = scalp.positions[j]
                let len = simd_length(p1 - p0)
                let per = max(1, Int(len / 0.0012))
                for s in 0..<per {
                    guard made < 6000 else { break }
                    let f = (Float(s) + rng.next()) / Float(per)
                    let root = p0 + (p1 - p0) * f
                    let nrm = simd_normalize(sn[i] + sn[j])
                    var out0 = root - scalp.positions[o]
                    out0 = out0 - nrm * simd_dot(nrm, out0)
                    guard simd_length(out0) > 1e-6 else { continue }
                    let along = simd_normalize(p1 - p0)
                    // mostly outward, fanned ±40°, some growing back into the hair
                    let ang = (rng.next() - 0.5) * 1.4
                    var d = simd_normalize(out0) * cos(ang) + along * sin(ang)
                    if rng.next() < 0.3 { d = -d }
                    // start a little inside the hair so the fuzz overlaps the edge (density fading out)
                    let start = root - simd_normalize(out0) * (rng.next() * 0.004)
                    addFiber(&out, root: start, dir: simd_normalize(d), normal: nrm,
                             length: 0.003 + rng.next() * 0.009, width: 0.00014 + rng.next() * 0.00008,
                             lift: 0.02, curl: (rng.next() - 0.5) * 0.1, sway: (rng.next() - 0.5) * 0.5,
                             influence: scalp.influences[i])
                    made += 1
                }
            }
        }
        return out
    }
}
