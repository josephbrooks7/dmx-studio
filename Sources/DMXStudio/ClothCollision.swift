import SceneKit
import simd

/// Clothes give way to a stage prop standing in them. A mic stand set in front of a performer in a full skirt or gown
/// went straight up through the fabric; a real stand presses the skirt back and the cloth folds round the pole. Each
/// garment's vertices that the pole (or its cast-iron base, at the floor) would pass through are moved back to just
/// behind it, curving round the pole and easing out to the untouched fabric a few centimetres either side.
///
/// Garments are skinned meshes whose vertex data is shared with the character cache, so the dented garment gets its
/// own vertex source (and a skinner bound to it); the original is kept and put back when the prop moves away.
enum ClothCollision {
    /// A vertical pole standing on the floor: its radius at a height above its foot (metres), nil above its top.
    typealias Profile = (Float) -> Float?

    /// `Build.prop(.micStand)`: round cast-iron base, shaft, height collar, upper tube. (The angled mic and clip at the
    /// top stay in front of the face, clear of clothes.)
    static let micStand: Profile = { y in
        switch y {
        case ..<0.018: return 0.155
        case ..<0.061: return 0.155 + (0.112 - 0.155) * (y - 0.018) / 0.043
        case ..<0.078: return 0.027
        case 0.925..<0.995: return 0.019
        case ..<1.47: return 0.012
        default: return nil
        }
    }

    /// Clothing parts (material names from `MHCharacter.itemMaterial`): the fabric that can meet a stand.
    static let clothSlots: Set<String> = ["mh_outfit", "mh_bottom", "mh_top", "mh_underwear"]

    private static let originals = NSMapTable<SCNNode, SCNGeometry>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private static let originalTargets = NSMapTable<SCNNode, NSArray>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private static let signatures = NSMapTable<SCNNode, NSString>(keyOptions: .weakMemory, valueOptions: .strongMemory)

    /// Fit `character`'s clothes round these poles (world-space foot of each pole and its profile). Cheap when nothing
    /// moved since the last call.
    static func fit(_ character: SCNNode, poles: [(foot: SIMD3<Float>, profile: Profile)]) {
        var garments: [SCNNode] = []
        character.enumerateChildNodes { n, _ in
            if n.skinner != nil, let name = n.geometry?.firstMaterial?.name, clothSlots.contains(name) { garments.append(n) }
            else if let name = (originals.object(forKey: n))?.firstMaterial?.name, clothSlots.contains(name) { garments.append(n) }
        }
        for node in garments {
            let space = node.skinner?.skeleton ?? node
            let local = poles.map { (space.simdConvertPosition($0.foot, from: nil), $0.profile) }
            let sig = local.map { String(format: "%.3f,%.3f,%.3f", $0.0.x, $0.0.y, $0.0.z) }.joined(separator: ";") as NSString
            if signatures.object(forKey: node) == sig { continue }
            signatures.setObject(sig, forKey: node)
            let scale = simd_length(space.simdConvertVector(SIMD3<Float>(1, 0, 0), from: nil))
            apply(node, poles: local, scale: scale > 0 ? scale : 1)
        }
    }

    private static func apply(_ node: SCNNode, poles: [(SIMD3<Float>, Profile)], scale: Float) {
        guard let current = node.geometry else { return }
        let base = originals.object(forKey: node) ?? current
        let baseTargets = (originalTargets.object(forKey: node) as? [SCNGeometry]) ?? node.morpher?.targets ?? []
        guard let positions = vertices(base) else { return }
        var changed = false
        let dented = dent(positions, poles: poles, scale: scale, changed: &changed)
        if !changed {
            // nothing in the way (any more): the garment as it was built
            if current !== base { rebind(node, to: base, targets: baseTargets) }
            return
        }
        if originals.object(forKey: node) == nil {
            originals.setObject(base, forKey: node)
            if !baseTargets.isEmpty { originalTargets.setObject(baseTargets as NSArray, forKey: node) }
        }
        // morph targets are whole meshes (normalized): each needs the same dent or the morph would undo it
        let targets = baseTargets.map { t -> SCNGeometry in
            guard let tp = vertices(t) else { return t }
            var c = false
            return replacingVertices(t, dent(tp, poles: poles, scale: scale, changed: &c))
        }
        rebind(node, to: replacingVertices(base, dented), targets: targets)
    }

    /// Pressed back behind each pole: along the line from the garment's axis to the pole the fabric may come no
    /// closer to the pole than its radius plus a little clearance; to the sides that limit eases away (the cloth
    /// wraps round the pole and meets the untouched fabric). Fabric only ever moves back, never out.
    static func dent(_ positions: [SIMD3<Float>], poles: [(SIMD3<Float>, Profile)], scale s: Float, changed: inout Bool) -> [SIMD3<Float>] {
        guard !positions.isEmpty else { return positions }
        var out = positions
        let axis = positions.reduce(SIMD2<Float>.zero) { $0 + SIMD2($1.x, $1.z) } / Float(positions.count)
        let reachOut = positions.reduce(Float(0)) { max($0, simd_length(SIMD2($1.x, $1.z) - axis)) }
        for (foot, profile) in poles {
            let d = SIMD2(foot.x, foot.z) - axis
            let dist = simd_length(d)
            // a pole further than the widest fabric (plus its base) can't touch it; one inside the body: not cloth's job
            guard dist > 0.06 * s, dist < reachOut + 0.2 * s else { continue }
            let u = d / dist, side = SIMD2(-u.y, u.x)
            for i in out.indices {
                let p = out[i]
                guard let r = profile((p.y - foot.y) / s) else { continue }
                let rel = SIMD2(p.x, p.z) - axis
                let along = simd_dot(rel, u), across = simd_dot(rel, side)
                // only fabric on the pole's side of the body, within a hand's width of its line
                guard along > 0, abs(across) < (r + 0.12) * s else { continue }
                let wrap = abs(across) / s
                // just behind the pole at its line, easing back out to the free fabric ~10 cm either side
                var limit = dist - (r + 0.012) * s + 9 * wrap * wrap * s
                limit = max(limit, 0.09 * s)
                if along > limit {
                    let moved = rel + u * (limit - along)
                    out[i] = SIMD3(axis.x + moved.x, p.y, axis.y + moved.y)
                    changed = true
                }
            }
        }
        return out
    }

    private static func vertices(_ g: SCNGeometry) -> [SIMD3<Float>]? {
        guard let src = g.sources(for: .vertex).first, src.usesFloatComponents, src.bytesPerComponent == 4,
              src.componentsPerVector >= 3 else { return nil }
        var out = [SIMD3<Float>](repeating: .zero, count: src.vectorCount)
        src.data.withUnsafeBytes { raw in
            for i in 0..<src.vectorCount {
                let o = src.dataOffset + i * src.dataStride
                out[i] = SIMD3(raw.load(fromByteOffset: o, as: Float.self), raw.load(fromByteOffset: o + 4, as: Float.self),
                               raw.load(fromByteOffset: o + 8, as: Float.self))
            }
        }
        return out
    }

    private static func replacingVertices(_ g: SCNGeometry, _ positions: [SIMD3<Float>]) -> SCNGeometry {
        let flat = positions.flatMap { [$0.x, $0.y, $0.z] }
        let vsrc = SCNGeometrySource(data: flat.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .vertex,
                                     vectorCount: positions.count, usesFloatComponents: true, componentsPerVector: 3,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let others = g.sources.filter { $0.semantic != .vertex }
        let ng = SCNGeometry(sources: [vsrc] + others, elements: g.elements)
        ng.materials = g.materials
        ng.name = g.name
        ng.shaderModifiers = g.shaderModifiers
        return ng
    }

    private static func rebind(_ node: SCNNode, to geometry: SCNGeometry, targets: [SCNGeometry]) {
        if let sk = node.skinner {
            let ns = SCNSkinner(baseGeometry: geometry, bones: sk.bones, boneInverseBindTransforms: sk.boneInverseBindTransforms,
                                boneWeights: sk.boneWeights, boneIndices: sk.boneIndices)
            ns.skeleton = sk.skeleton
            node.geometry = geometry
            node.skinner = ns
        } else {
            node.geometry = geometry
        }
        if let m = node.morpher, !targets.isEmpty {
            let weights = (0..<m.targets.count).map { m.weight(forTargetAt: $0) }
            m.targets = targets
            for (k, w) in weights.enumerated() where k < targets.count { m.setWeight(w, forTargetAt: k) }
        }
    }
}
