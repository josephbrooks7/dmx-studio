// hairtest: grow a DMX Studio hairstyle on a saved test body, without the app (runs on Linux).
//
//   hairtest <body.json> <hair-packs dir> <out dir> [style …]     (no styles: every style)
//
// Writes <out dir>/<style-slug>.json with the hair strips (positions, uvs, triangles, shade), the scalp
// triangles, the texture pack and its colourways — packaging/hair/render_turntable.py renders them in Blender.
import Foundation
import HairCore

func fail(_ s: String) -> Never { FileHandle.standardError.write((s + "\n").data(using: .utf8)!); exit(1) }

let args = CommandLine.arguments
guard args.count >= 4 else { fail("usage: hairtest <body.json> <hair-packs dir> <out dir> [style …]") }
let bodyURL = URL(fileURLWithPath: args[1]), packsURL = URL(fileURLWithPath: args[2]), outURL = URL(fileURLWithPath: args[3])
let styles = args.count > 4 ? Array(args[4...]) : HairCore.styleOrder

// Body
guard let bd = try? Data(contentsOf: bodyURL), let bj = try? JSONSerialization.jsonObject(with: bd) as? [String: Any],
      let hd = bj["head"] as? [NSNumber], let pf = bj["positions"] as? [NSNumber], let tf = bj["triangles"] as? [NSNumber]
else { fail("can't read body \(bodyURL.path)") }
var positions: [SIMD3<Float>] = []
positions.reserveCapacity(pf.count / 3)
var i = 0
while i + 2 < pf.count { positions.append(SIMD3(pf[i].floatValue, pf[i + 1].floatValue, pf[i + 2].floatValue)); i += 3 }
let body = HairCore.Body(positions: positions, triangles: tf.map { UInt32(truncating: $0) },
                         influences: Array(repeating: (bones: SIMD4<UInt32>(0, 0, 0, 0), weights: SIMD4<Float>(1, 0, 0, 0)), count: positions.count))
let head = SIMD3<Float>(hd[0].floatValue, hd[1].floatValue, hd[2].floatValue)

// Texture packs (same choice as the app: the style's own pack, otherwise the newest)
struct Pack { let dir: URL; let name: String; let version: Double; let cards: [HairCore.Card]; let json: [String: Any] }
let packs: [Pack] = ((try? FileManager.default.contentsOfDirectory(at: packsURL, includingPropertiesForKeys: nil)) ?? []).compactMap { dir in
    guard let d = try? Data(contentsOf: dir.appendingPathComponent("dmx_cards.json")),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let tiles = o["tiles"] as? [[String: Any]] else { return nil }
    let cards = tiles.compactMap { c -> HairCore.Card? in
        guard let k = c["id"] as? String, let u = (c["u"] as? NSNumber)?.floatValue, let v = (c["v"] as? NSNumber)?.floatValue,
              let w = (c["w"] as? NSNumber)?.floatValue, let h = (c["h"] as? NSNumber)?.floatValue else { return nil }
        return HairCore.Card(kind: k, role: (c["role"] as? String) ?? "Secondary Layer", u: u, v: v, w: w, h: h)
    }
    let version = Double((o["version"] as? String) ?? "") ?? (o["version"] as? NSNumber)?.doubleValue ?? 1
    return Pack(dir: dir, name: (o["pack"] as? String) ?? dir.lastPathComponent, version: version, cards: cards, json: o)
}.sorted { $0.version > $1.version }
guard !packs.isEmpty else { fail("no hair packs in \(packsURL.path)") }

try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
for style in styles {
    let pack = HairCore.guideStyles[style]?.pack.flatMap { p in packs.first { $0.name == p } } ?? packs[0]
    let t0 = Date()
    let shape = ProcessInfo.processInfo.environment["HAIRLINE"].flatMap(HairCore.HairlineShape.init(rawValue:)) ?? .rounded
    guard let r = HairCore.build(style, body: body, head: head, cards: pack.cards, seed: 7, detailFactor: 1, hairlineShape: shape) else {
        print("HAIRTEST \(style): no hair built"); continue
    }
    let o: [String: Any] = [
        "style": style, "head": [head.x, head.y, head.z].map(Double.init),
        "pack_dir": pack.dir.path, "colorways": pack.json["colorways"] ?? [:], "neutral": pack.json["neutral"] ?? "",
        "positions": r.positions.flatMap { [Double($0.x), Double($0.y), Double($0.z)] },
        "uvs": r.uvs.map(Double.init), "triangles": r.triangles.map { Int($0) },
        "shades": r.shades.map(Double.init), "scalp": r.scalp.map { Int($0) },
    ]
    let slug = style.lowercased().replacingOccurrences(of: " ", with: "-")
    if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: outURL.appendingPathComponent(slug + ".json")) }
    print(r.info)
    print("HAIRTEST \(style): \(r.triangles.count / 3) triangles in \((Date().timeIntervalSince(t0) * 100).rounded() / 100) s")
}
