// Strand-driven hairstyles: guide curves converted from a full strand hairstyle (packaging/hair/strands_to_guides.py,
// DMX Studio's own converter). Stored in cranium units, so they fit every head: the builder fits the same ellipsoid
// to the character's head and maps the guides onto it.
import Foundation
#if canImport(simd)
import simd
#endif

extension HairCore {
    public struct StrandGuides {
        public var name: String
        public var curves: [[SIMD3<Float>]]     // cranium units, root first
        public var partX: Float?                // parting in cranium units (nil: none found)
        /// The head the strands were grown on: cranium ellipsoid and landmarks (top of the head, middle of the ears).
        public var sourceCentre: SIMD3<Float>?, sourceRadii: SIMD3<Float>?
        public var sourceTop: Float?, sourceEarMid: Float?
        /// Cards built straight from the strand bundles (converter): centreline, spread direction and width per point,
        /// inner cards first; positions in cranium units of the strand head, widths in metres of it.
        public var cards: [StrandCard] = []
    }
    public struct StrandCard { public var points: [SIMD3<Float>]; public var sides: [SIMD3<Float>]; public var widths: [Float]; public var strands: Int }

    /// Head measurements taken the same way on any head mesh (ours or a future character model): the cranium
    /// ellipsoid, the top of the head and the middle of the ears (where the head's width jumps out past the skull in
    /// 1 cm slices below the top). The converter measures the strand head the same way.
    public struct HeadFrame { public var centre: SIMD3<Float>, radii: SIMD3<Float>, top: Float, earMid: Float? }

    static func measureHead(_ body: Body, head H: SIMD3<Float>) -> HeadFrame? {
        guard let cr = fitCranium(body, head: H) else { return nil }
        let used = Set(body.triangles.map(Int.init))
        let near = used.map { body.positions[$0] }.filter { abs($0.x - H.x) < 0.13 && $0.y > H.y - 0.3 && abs($0.z - H.z) < 0.16 }
        guard let top = near.map(\.y).max() else { return nil }
        var w: [Int: Float] = [:]
        for q in near {
            let d = Int(((top - q.y) * 100).rounded())
            guard d >= 4, d <= 26 else { continue }
            w[d] = max(w[d] ?? 0, abs(q.x - cr.centre.x))
        }
        var run: Float = 0, start: Int? = nil, earMid: Float? = nil
        for d in w.keys.sorted() {
            let v = w[d]!
            if let st = start {
                if v < (w[st - 1] ?? run) { earMid = top - Float(st + d) / 2 / 100; break }
            } else if d >= 8, run > 0, v > run * 1.05 { start = d } else { run = max(run, v) }
        }
        return HeadFrame(centre: cr.centre, radii: cr.radii, top: top, earMid: earMid)
    }

    /// A guide point (cranium units of the strand head) placed on this head: width and depth follow the cranium; height
    /// is anchored between the top of the head and the middle of the ears (so hair at the ears, temples and nape lands
    /// where this head's ears are), and continues below the ears at the cranium's scale.
    static func place(_ q: SIMD3<Float>, guides g: StrandGuides, on h: HeadFrame) -> SIMD3<Float> {
        var p = h.centre + q * h.radii
        if let sc = g.sourceCentre, let sr = g.sourceRadii, let st = g.sourceTop, let se = g.sourceEarMid, let te = h.earMid, st - se > 0.02 {
            let ys = sc.y + q.y * sr.y
            if ys >= se { p.y = te + (ys - se) / (st - se) * (h.top - te) }
            else { p.y = te + (ys - se) * (h.radii.y / sr.y) }
        }
        return p
    }

    /// One converted style listed in strand-styles/index.json: display name, file and look settings.
    public struct StrandStyleEntry: Decodable {
        public var name: String
        public var file: String
        public var pack: String?
        public var volume: Float?
        public var flyaways: Float?
        public var jitter: Float?
        public var framing: Float?
        public var tuck: Float?
    }

    /// Where converted styles live: the app adds its bundle folder; the test tool and dev runs use the repo's.
    public static var strandStyleDirs: [URL] = {
        var d: [URL] = []
        if let r = Bundle.main.resourceURL { d.append(r.appendingPathComponent("CharacterReference/strand-styles")) }
        d.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("packaging/character-reference/strand-styles"))
        return d
    }()

    private struct GuideFile: Decodable {
        struct G: Decodable { var n: Int; var p: [Float] }
        struct Cr: Decodable { var centre: [Float]; var radii: [Float] }
        struct Lm: Decodable { var top: Float?; var ear_mid: Float? }
        struct Cards: Decodable { var count: Int; var points: Int; var strands: [Int]; var pos: String; var side: String; var width: String }
        var name: String; var points: Int; var guides: [G]; var part_x: Float?
        var source_cranium: Cr?; var landmarks: Lm?; var cards: Cards?
    }
    private static var guideCache: [String: StrandGuides] = [:]

    public static func loadGuides(_ file: String) -> StrandGuides? {
        if let g = guideCache[file] { return g }
        for dir in strandStyleDirs {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(file + ".json")),
                  let f = try? JSONDecoder().decode(GuideFile.self, from: data), f.points > 1 else { continue }
            let curves: [[SIMD3<Float>]] = f.guides.map { g in
                stride(from: 0, to: g.p.count - 2, by: 3).map { SIMD3(g.p[$0], g.p[$0 + 1], g.p[$0 + 2]) }
            }.filter { $0.count == f.points }
            func v3(_ a: [Float]?) -> SIMD3<Float>? { guard let a, a.count == 3 else { return nil }; return SIMD3(a[0], a[1], a[2]) }
            let s = StrandGuides(name: f.name, curves: curves, partX: f.part_x,
                                 sourceCentre: v3(f.source_cranium?.centre), sourceRadii: v3(f.source_cranium?.radii),
                                 sourceTop: f.landmarks?.top, sourceEarMid: f.landmarks?.ear_mid,
                                 cards: f.cards.map(decodeCards) ?? [])
            guideCache[file] = s
            return s
        }
        return nil
    }

    private static func int16s(_ b64: String) -> [Int16] {
        guard let d = Data(base64Encoded: b64) else { return [] }
        return d.withUnsafeBytes { raw in (0..<(d.count / 2)).map { Int16(littleEndian: raw.load(fromByteOffset: $0 * 2, as: Int16.self)) } }
    }
    private static func decodeCards(_ c: GuideFile.Cards) -> [StrandCard] {
        let pos = int16s(c.pos), sd = int16s(c.side)
        guard let wd = Data(base64Encoded: c.width) else { return [] }
        let w: [UInt16] = wd.withUnsafeBytes { raw in (0..<(wd.count / 2)).map { UInt16(littleEndian: raw.load(fromByteOffset: $0 * 2, as: UInt16.self)) } }
        let n = c.points
        guard pos.count == c.count * n * 3, sd.count == pos.count, w.count == c.count * n else { return [] }
        return (0..<c.count).map { k in
            let pts = (0..<n).map { i -> SIMD3<Float> in let o = (k * n + i) * 3; return SIMD3(Float(pos[o]), Float(pos[o + 1]), Float(pos[o + 2])) * 1e-3 }
            let sides = (0..<n).map { i -> SIMD3<Float> in let o = (k * n + i) * 3; return SIMD3(Float(sd[o]), Float(sd[o + 1]), Float(sd[o + 2])) * 3.1e-5 }
            let widths = (0..<n).map { Float(w[k * n + $0]) * 1e-4 }
            return StrandCard(points: pts, sides: sides, widths: widths, strands: k < c.strands.count ? c.strands[k] : 1)
        }
    }

    /// Converted styles (strand-styles/index.json), in listed order.
    public static let strandStyleEntries: [StrandStyleEntry] = {
        for dir in strandStyleDirs {
            if let d = try? Data(contentsOf: dir.appendingPathComponent("index.json")),
               let list = try? JSONDecoder().decode([StrandStyleEntry].self, from: d) { return list }
        }
        return []
    }()

    static var strandGuideStyles: [String: GuideStyle] {
        var d: [String: GuideStyle] = [:]
        for e in strandStyleEntries {
            var s = GuideStyle(name: e.name, pack: e.pack, part: nil, volume: e.volume ?? 0.005,
                               flyaways: e.flyaways ?? 0.1, jitter: e.jitter ?? 0.05)
            s.framing = e.framing ?? 0
            s.tuck = e.tuck ?? 0
            s.strands = e.file
            d[e.name] = s
        }
        return d
    }

    /// Axis-aligned ellipsoid fitted to the top 9 cm of the head (same rule as the converter).
    static func fitCranium(_ body: Body, head H: SIMD3<Float>) -> (centre: SIMD3<Float>, radii: SIMD3<Float>)? {
        let used = Set(body.triangles.map(Int.init))
        let near = used.map { body.positions[$0] }.filter { abs($0.x - H.x) < 0.13 && $0.y > H.y - 0.05 && abs($0.z - H.z) < 0.16 }
        guard let top = near.map(\.y).max() else { return nil }
        let cap = near.filter { $0.y > top - 0.09 }
        guard cap.count > 20 else { return nil }
        // least squares: a x² + b y² + c z² + d x + e y + f z = 1 (normal equations, 6×6, centred for precision)
        let o = cap.reduce(SIMD3<Float>.zero, +) / Float(cap.count)
        var M = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
        for q0 in cap {
            let q = q0 - o
            let r: [Double] = [Double(q.x * q.x), Double(q.y * q.y), Double(q.z * q.z), Double(q.x), Double(q.y), Double(q.z)]
            for i in 0..<6 { for j in 0..<6 { M[i][j] += r[i] * r[j] }; M[i][6] += r[i] }
        }
        for c in 0..<6 {                       // Gauss–Jordan with partial pivoting
            var piv = c
            for r in c..<6 where abs(M[r][c]) > abs(M[piv][c]) { piv = r }
            M.swapAt(c, piv)
            guard abs(M[c][c]) > 1e-12 else { return nil }
            for r in 0..<6 where r != c {
                let k = M[r][c] / M[c][c]
                for j in c..<7 { M[r][j] -= k * M[c][j] }
            }
        }
        let s = (0..<6).map { M[$0][6] / M[$0][$0] }
        guard s[0] > 0, s[1] > 0, s[2] > 0 else { return nil }
        let ctr = SIMD3<Double>(-s[3] / (2 * s[0]), -s[4] / (2 * s[1]), -s[5] / (2 * s[2]))
        let g = 1 + s[0] * ctr.x * ctr.x + s[1] * ctr.y * ctr.y + s[2] * ctr.z * ctr.z
        let rad = SIMD3<Double>((g / s[0]).squareRoot(), (g / s[1]).squareRoot(), (g / s[2]).squareRoot())
        return (o + SIMD3<Float>(Float(ctr.x), Float(ctr.y), Float(ctr.z)), SIMD3<Float>(Float(rad.x), Float(rad.y), Float(rad.z)))
    }
}
