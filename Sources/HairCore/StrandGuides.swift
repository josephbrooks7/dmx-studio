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
        var name: String; var points: Int; var guides: [G]; var part_x: Float?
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
            let s = StrandGuides(name: f.name, curves: curves, partX: f.part_x)
            guideCache[file] = s
            return s
        }
        return nil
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
