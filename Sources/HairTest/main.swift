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

// MARK: Hair inspection — problems only, never the hairline's shape (every style and person differs):
//   bare patches inside the style's own hairline (front band and crown), hair crossing the throat, hair over the eyes,
//   and the polygon ceiling.
var qaReport: [String] = []
var qaFailures = 0
let usedBody = Array(Set(body.triangles.map(Int.init)))
let bodyN = HairCore.normals(body.positions, body.triangles)
func inspect(_ style: String, _ r: HairCore.Result) -> (pass: Bool, line: String) {
    let H = head, C = head + SIMD3<Float>(0, 0.075, -0.01)
    // hair vertices bucketed in 6 mm cells
    var grid: [SIMD3<Int32>: [Int]] = [:]
    func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.006).rounded(.down)), Int32((p.y / 0.006).rounded(.down)), Int32((p.z / 0.006).rounded(.down))) }
    for (i, p) in r.positions.enumerated() { grid[cell(p), default: []].append(i) }
    /// hair within 6 mm sideways and 0–14 mm out from this skin point
    func covered(_ q: SIMD3<Float>, _ n: SIMD3<Float>, out: Float = 0.014) -> Bool {
        let c = cell(q)
        for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
            for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] {
                let v = r.positions[j] - q, h = (v * n).sum()
                if h > -0.002 && h < out && ((v - n * h) * (v - n * h)).sum() < 0.006 * 0.006 { return true }
            }
        } } }
        return false
    }
    // the style's own scalp (where it grows hair): its painted-cap triangles' points
    let scalpPts = Array(Set(r.scalp.map(Int.init)))
    var frontN = 0, frontHit = 0, crownN = 0, crownHit = 0
    // front band: scalp points 0.5–2.5 cm inside the front hairline (just behind the lowest scalp points in front)
    let front = scalpPts.filter { body.positions[$0].z > H.z + 0.03 && abs(body.positions[$0].x - H.x) < 0.06 }
    let frontLow = front.map { body.positions[$0].y }.min() ?? H.y
    for i in front where body.positions[i].y > frontLow + 0.005 && body.positions[i].y < frontLow + 0.025 {
        frontN += 1; if covered(body.positions[i], bodyN[i]) { frontHit += 1 }
    }
    for i in scalpPts where body.positions[i].y > C.y + 0.03 {
        crownN += 1; if covered(body.positions[i], bodyN[i]) { crownHit += 1 }
    }
    // bald patches anywhere on the scalp (Joseph: "major bald patches on the head"): hair has to lie close over the
    // skin (within 9 mm); hair floating higher above it (a bun, a coil) does not hide the scalp from the side
    var scalpN = 0, scalpHit = 0
    // the top of the head (round the hairline the hair thins into the skin on purpose)
    for i in scalpPts where body.positions[i].y > H.y + 0.045 {
        scalpN += 1; if covered(body.positions[i], bodyN[i], out: 0.009) { scalpHit += 1 }
    }
    let scalpPct = scalpN > 0 ? Double(scalpHit) / Double(scalpN) * 100 : 100
    let frontPct = frontN > 0 ? Double(frontHit) / Double(frontN) * 100 : 100
    let crownPct = crownN > 0 ? Double(crownHit) / Double(crownN) * 100 : 100
    // throat: hair crossing in front of the neck below the chin (locks hang over the shoulders or down the chest, not across)
    let throat = r.positions.filter { $0.y < H.y - 0.07 && $0.y > H.y - 0.2 && $0.z > H.z - 0.01 && abs($0.x - H.x) < 0.035 }.count
    // eyes: hair in front of the eyes (between the brows and the cheekbones, inside the outer eye corners)
    let eyes = r.positions.filter { $0.y > H.y + 0.005 && $0.y < H.y + 0.055 && $0.z > H.z + 0.04 && abs($0.x - H.x) < 0.045 }.count
    let tris = r.triangles.count / 3
    // knots (Joseph: "dont allow for a knot"): piles of hair pieces crossing every which way in one spot. Each 1.5 cm
    // cell's flow tensor: hair that falls together scores near 1, a tangle near 1/3. Curls tangle by design; the
    // whorl at the top of the head is left out; baby hairs, downy hairs and the part fan out by design.
    let curlyStyle = style.lowercased().contains("curl") || style.lowercased().contains("coil")
    var cells: [SIMD3<Int32>: [Int]] = [:]
    for (i, f) in r.flow.enumerated() where [0, 1, 6, 7].contains(f.2) && f.0.y < H.y + 0.09 {
        let p = f.0; cells[SIMD3(Int32((p.x / 0.015).rounded(.down)), Int32((p.y / 0.015).rounded(.down)), Int32((p.z / 0.015).rounded(.down))), default: []].append(i)
    }
    var piles: [String] = []
    // ties, buns and braids gather every piece into one spot by design
    let gathered = ["bun", "updo", "ponytail", "pulled back", "puff", "braid"].contains { style.lowercased().contains($0) }
    if !curlyStyle {
        for (c, ids) in cells where ids.count >= 10 {
            let mid = SIMD3<Float>(Float(c.x) + 0.5, Float(c.y) + 0.5, Float(c.z) + 0.5) * 0.015
            if gathered && mid.z < H.z - 0.06 && mid.y > H.y - 0.06 { continue }
            // largest eigenvalue of the mean of d·dᵀ (power iteration)
            var v = SIMD3<Float>(0.3, -0.9, 0.2)
            for _ in 0..<16 {
                var w = SIMD3<Float>(repeating: 0)
                for i in ids { let d = r.flow[i].1; w += d * (d * v).sum() }
                let l = (w * w).sum().squareRoot(); if l < 1e-9 { break }; v = w / l
            }
            var lam: Float = 0
            for i in ids { let d = r.flow[i].1; let t = (d * v).sum(); lam += t * t }
            lam /= Float(ids.count)
            if lam < 0.55 {
                let m = SIMD3<Float>(Float(c.x) + 0.5, Float(c.y) + 0.5, Float(c.z) + 0.5) * 0.015 - H
                var byKind: [String: Int] = [:]
                for i in ids { byKind[HairCore.Result.flowKinds[Int(r.flow[i].2)], default: 0] += 1 }
                piles.append("x \(Int(m.x * 100)) y \(Int(m.y * 100)) z \(Int(m.z * 100)) cm (\(byKind.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: " ")), \(Int(lam * 100)) %)")
            }
        }
    }
    // standing up on top of the head (flat tabs at the crown): pieces pointing up, well off the scalp
    var scalpGrid: [SIMD3<Int32>: [Int]] = [:]
    for i in scalpPts { let p = body.positions[i]; scalpGrid[SIMD3(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down))), default: []].append(i) }
    func scalpDist(_ p: SIMD3<Float>) -> Float {
        let c = SIMD3(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down)))
        var best: Float = 1
        for dx in Int32(-2)...2 { for dy in Int32(-2)...2 { for dz in Int32(-2)...2 {
            for j in scalpGrid[c &+ SIMD3(dx, dy, dz)] ?? [] { let v = body.positions[j] - p; best = min(best, (v * v).sum().squareRoot()) }
        } } }
        return best
    }
    let standing = curlyStyle || gathered || style.lowercased().contains("afro") ? 0 : r.flow.filter { $0.0.y > H.y + 0.09 && $0.1.y > 0.6 && $0.2 <= 1 && scalpDist($0.0) > 0.022 }.count
    var cutKinds: [String: Int] = [:]
    for k in r.knotCuts { cutKinds[String(k.split(separator: " ").first ?? ""), default: 0] += 1 }
    var problems: [String] = []
    if scalpPct < 95 { problems.append("bald patches (\(Int(scalpPct)) % of the scalp under hair)") }
    if !piles.isEmpty { problems.append("knot\(piles.count > 1 ? "s" : "") at " + piles.sorted().prefix(6).joined(separator: ", ")) }
    if standing > 8 { problems.append("hair standing up off the crown (\(standing) pieces)") }
    if frontN > 0 && frontPct < 85 { problems.append("bare patch at the front hairline (\(Int(frontPct)) % covered)") }
    if crownN > 0 && crownPct < 90 { problems.append("thin crown (\(Int(crownPct)) % covered)") }
    if throat > 40 { problems.append("hair across the throat (\(throat) points)") }
    if eyes > 20 { problems.append("hair over the eyes (\(eyes) points)") }
    if tris > 180_000 { problems.append("too heavy (\(tris) triangles)") }
    let line = "HAIRQA \(problems.isEmpty ? "PASS" : "FAIL") \(style): scalp \(Int(scalpPct)) % · front \(Int(frontPct)) % · crown \(Int(crownPct)) % · throat \(throat) · eyes \(eyes) · knots \(piles.count) · standing \(standing) · folds cut \(r.knotCuts.count)\(cutKinds.isEmpty ? "" : " (" + cutKinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")") · \(tris) tris" +
        (problems.isEmpty ? "" : " — " + problems.joined(separator: "; "))
    return (problems.isEmpty, line)
}
_ = usedBody

try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
for style in styles {
    let pack = (profile.pattern?.coily ?? false) ? (packs.first { $0.name == "DMX Studio Generated Hair Pack" } ?? packs[0])
        : (HairCore.guideStyles[style]?.pack.flatMap { p in packs.first { $0.name == p } } ?? packs[0])
    let t0 = Date()
    guard var r = HairCore.build(style, body: body, head: head, cards: packCards(style), seed: 7, detailFactor: 1, profile: profile) else {
        print("HAIRTEST \(style): no hair built"); continue
    }
    // same ceiling as the app: over 180k triangles the style is grown again at the detail that fits
    var fit: Float = 1
    for _ in 0..<3 where r.triangles.count / 3 > 180_000 {
        fit *= Float(180_000) / Float(r.triangles.count / 3) * 0.9
        if let r2 = HairCore.build(style, body: body, head: head, cards: packCards(style), seed: 7, detailFactor: fit, profile: profile) { r = r2 }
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
    let qa = inspect(style, r)
    qaReport.append(qa.line); print(qa.line)
    if !qa.pass { qaFailures += 1 }
}
let qaText = "Hair inspection — \(styles.count) styles, \(qaFailures) with problems\n" + qaReport.joined(separator: "\n") + "\n"
try? qaText.write(to: outURL.appendingPathComponent("hair-inspection.txt"), atomically: true, encoding: .utf8)
print("HAIRQA SUMMARY \(qaFailures) of \(styles.count) styles with problems")
