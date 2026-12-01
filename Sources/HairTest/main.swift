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

// The person's hair from the environment (same fields as the app's hair panel):
// PATTERN=3B CALIBER=90 DENSITY=150 GREY=0.2 TEMPLES=0.5 NAPE=0 SIDEBURNS=1 HAIRLINE=widowsPeak
// BASE=472613 COLOR_STYLE=Highlights (Natural, Blended, Soft roots, Highlights, Highlights and roots, Face-framing highlights, Sun-kissed ends)
let env = ProcessInfo.processInfo.environment
func num(_ k: String) -> Float? { env[k].flatMap(Float.init) }
var profile = HairCore.Profile()
profile.pattern = env["PATTERN"].flatMap(HairCore.CurlPattern.init(rawValue:))
if let v = num("CALIBER") { profile.caliber = v }
if let v = num("DENSITY") { profile.density = v }
if let v = num("TEMPLES") { profile.templeRecession = v }
if let v = num("NAPE") { profile.napeHeight = v }
if let v = num("SIDEBURNS") { profile.sideburn = v }
if let v = num("NAPE_UNDERCUT") { profile.napeUndercut = v }
if let v = num("NAPE_WISPS") { profile.napeWisps = v }
profile.hairline = env["HAIRLINE"].flatMap(HairCore.HairlineShape.init(rawValue:)) ?? .rounded
let hex = env["BASE"] ?? "472613"
let baseC = SIMD3<Float>(Float(Int(hex.prefix(2), radix: 16) ?? 71) / 255, Float(Int(hex.dropFirst(2).prefix(2), radix: 16) ?? 38) / 255,
                         Float(Int(hex.dropFirst(4).prefix(2), radix: 16) ?? 19) / 255)
let light = baseC + (SIMD3<Float>(0.85, 0.7, 0.45) - baseC) * 0.55
var recipe = HairCore.ColorRecipe(base: [baseC])
switch env["COLOR_STYLE"] ?? "Natural" {
case "Blended": recipe.base = [baseC, pointwiseMin(baseC * 1.22, SIMD3(repeating: 1)), baseC * 0.82]
case "Soft roots": recipe.root = baseC * 0.55; recipe.rootLength = 0.2
case "Highlights": recipe.highlight = light; recipe.highlightShare = 0.3
case "Highlights and roots": recipe.highlight = light; recipe.highlightShare = 0.3; recipe.root = baseC * 0.6; recipe.rootLength = 0.18
case "Face-framing highlights": recipe.highlight = light; recipe.highlightShare = 0.75; recipe.highlightPlace = .halo
case "Sun-kissed ends": recipe.tips = light
default: break
}
recipe.grey = num("GREY") ?? 0
profile.color = recipe
func packCards(_ style: String) -> [HairCore.Card] {
    if let pt = profile.pattern, pt.coily, let p = packs.first(where: { $0.name == "DMX Studio Generated Hair Pack" }) { return p.cards }
    return (HairCore.guideStyles[style]?.pack.flatMap { p in packs.first { $0.name == p } } ?? packs[0]).cards
}

try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
for style in styles {
    let pack = (profile.pattern?.coily ?? false) ? (packs.first { $0.name == "DMX Studio Generated Hair Pack" } ?? packs[0])
        : (HairCore.guideStyles[style]?.pack.flatMap { p in packs.first { $0.name == p } } ?? packs[0])
    let t0 = Date()
    guard let r = HairCore.build(style, body: body, head: head, cards: packCards(style), seed: 7, detailFactor: 1, profile: profile) else {
        print("HAIRTEST \(style): no hair built"); continue
    }
    let o: [String: Any] = [
        "style": style, "head": [head.x, head.y, head.z].map(Double.init),
        "pack_dir": pack.dir.path, "colorways": pack.json["colorways"] ?? [:], "neutral": pack.json["neutral"] ?? "",
        "positions": r.positions.flatMap { [Double($0.x), Double($0.y), Double($0.z)] },
        "uvs": r.uvs.map(Double.init), "triangles": r.triangles.map { Int($0) },
        "shades": r.shades.map(Double.init), "scalp": r.scalp.map { Int($0) },
        "colors": r.colors.flatMap { [Double($0.x), Double($0.y), Double($0.z)] },
        "reference": [recipe.reference.x, recipe.reference.y, recipe.reference.z].map(Double.init),
    ]
    let slug = style.lowercased().replacingOccurrences(of: " ", with: "-")
    if let d = try? JSONSerialization.data(withJSONObject: o) { try? d.write(to: outURL.appendingPathComponent(slug + ".json")) }
    print(r.info)
    print("HAIRTEST \(style): \(r.triangles.count / 3) triangles in \((Date().timeIntervalSince(t0) * 100).rounded() / 100) s")
}
