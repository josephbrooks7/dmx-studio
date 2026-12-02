import SceneKit
import simd
import QuartzCore

/// Hair that follows the body: the lengths lag behind when the head turns, nods or the performer moves, swing
/// a little past and settle (a damped spring on a point hanging below the head), plus a faint air drift on the ends.
/// Roots stay put: how far a vertex moves grows with its distance from the scalp. Visual only — runs on the
/// render side and never touches DMX or audio timing.
enum HairMotion {
    /// Vertex part (both hair passes). `hairCenter` = cranium centre in the mesh's model space; `hairSway` the
    /// spring's offset in model space. scn_frame.time drives the drift.
    static let geometryModifier = """
    #pragma arguments
    float3 hairCenter;
    float3 hairSway;
    #pragma body
    float3 p = _geometry.position.xyz;
    float d = length(p - hairCenter);
    // 0 on the scalp (head shell ~9.5 cm), full at ~30 cm down the lengths; buns and crops barely move
    float w = clamp((d - 0.10) / 0.22, 0.0, 1.0);
    w = w * w * (3.0 - 2.0 * w);
    float t = scn_frame.time;
    float3 drift = float3(sin(t * 1.10 + p.y * 23.0 + p.x * 41.0) * 0.0022,
                          0.0,
                          sin(t * 0.83 + p.y * 19.0 - p.x * 37.0) * 0.0016);
    // ends lift and swing slightly more than the mid-lengths
    _geometry.position.xyz += (hairSway * (0.6 + 0.4 * w) + drift) * w;
    """

    static func addModifier(_ m: SCNMaterial) {
        var mods = m.shaderModifiers ?? [:]
        mods[.geometry] = geometryModifier
        m.shaderModifiers = mods
    }

    /// Start the spring for the hair nodes of one character. `center` is in the hair meshes' model space.
    static func attach(hair: [SCNNode], head: SCNNode, center: SIMD3<Float>, driver: SCNNode) {
        let mats = hair.compactMap { $0.geometry?.firstMaterial }
        guard !mats.isEmpty else { return }
        for m in mats {
            addModifier(m)
            m.setValue(NSValue(scnVector3: SCNVector3(center)), forKey: "hairCenter")
            m.setValue(NSValue(scnVector3: SCNVector3Zero), forKey: "hairSway")
        }
        // The spring hangs 25 cm below the head joint, in the head's own frame.
        let hang = SIMD3<Float>(0, -0.25, -0.03)
        var tip: SIMD3<Float>? = nil
        var vel = SIMD3<Float>(repeating: 0)
        var last = CACurrentMediaTime()
        let stiffness: Float = 55, damping: Float = 6.5, maxSway: Float = 0.045
        var paused = false
        let step = SCNAction.customAction(duration: 1) { _, _ in
            // adaptive protection: while the Mac is working hard the hair rests (no per-frame updates)
            if PerformanceGuard.shared.pauseExtras {
                if !paused { paused = true; let z = NSValue(scnVector3: SCNVector3Zero); for m in mats { m.setValue(z, forKey: "hairSway") } }
                return
            }
            paused = false
            let now = CACurrentMediaTime()
            let dt = Float(min(max(now - last, 0), 0.05)); last = now
            let anchor = head.presentation.simdConvertPosition(hang, to: nil)
            guard var t = tip else { tip = anchor; return }
            if dt > 0 {
                // a few sub-steps keep the spring stable at low frame rates
                let n = 3; let h = dt / Float(n)
                for _ in 0..<n {
                    let acc = (anchor - t) * stiffness - vel * damping
                    vel += acc * h; t += vel * h
                }
            }
            var sway = t - anchor
            let len = simd_length(sway)
            if len > maxSway { sway *= maxSway / len; t = anchor + sway; vel *= 0.5 }
            tip = t
            guard let hn = hair.first else { return }
            let local = hn.presentation.simdConvertVector(sway, from: nil)
            let v = NSValue(scnVector3: SCNVector3(local))
            for m in mats { m.setValue(v, forKey: "hairSway") }
        }
        driver.runAction(.repeatForever(step), forKey: "mh_hair_motion")
    }
}
