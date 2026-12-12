// HairCore: DMX Studio's hair builder as plain Swift (no Apple frameworks), so the same code that grows hair in
// the app also runs on Linux for fast test renders (Sources/HairTest + packaging/hair/render_turntable.py).
import Foundation
#if canImport(simd)
import simd
#endif

public enum HairCore {
    /// A tile of the hair texture sheet (pack dmx_cards.json).
    public struct Card {
        public let kind: String, role: String, u: Float, v: Float, w: Float, h: Float
        public init(kind: String, role: String, u: Float, v: Float, w: Float, h: Float) {
            self.kind = kind; self.role = role; self.u = u; self.v = v; self.w = w; self.h = h
        }
    }
    public typealias Influence = (bones: SIMD4<UInt32>, weights: SIMD4<Float>)
    /// The visible body the hair grows on.
    public struct Body {
        public var positions: [SIMD3<Float>], triangles: [UInt32], influences: [Influence]
        /// What the character wears over the upper body (tops, dresses, jackets): the hair rests on these too, so it
        /// lies on the shirt and over a collar or jacket instead of passing through it to the skin. Empty: bare skin.
        public var clothes: [(positions: [SIMD3<Float>], triangles: [UInt32])] = []
        public init(positions: [SIMD3<Float>], triangles: [UInt32], influences: [Influence],
                    clothes: [(positions: [SIMD3<Float>], triangles: [UInt32])] = []) {
            self.positions = positions; self.triangles = triangles; self.influences = influences; self.clothes = clothes
        }
    }
    /// The built hair: strips (positions, uvs, triangles, skin influences), per-vertex shade, scalp triangles.
    public struct Result {
        public var positions: [SIMD3<Float>], uvs: [Float], triangles: [UInt32], influences: [Influence]
        public var shades: [Float], colors: [SIMD3<Float>], scalp: [UInt32], info: String
        public var partLine: Float? = nil      // parting x (body space), nil: none
        // knot checks (HairTest): where a piece of hair folded or bunched on itself and was cut short there, and the
        // flow of every hair segment (mid point, direction, kind) so the test can find piles of crossing pieces
        public var knotCuts: [String] = []
        public var flow: [(SIMD3<Float>, SIMD3<Float>, UInt8)] = []
        public static let flowKinds = ["layer", "card", "baby", "downy", "part", "braid", "ear piece", "framing", "fuzz", "space bun", "fringe curl"]
    }
    struct BuildMesh { var positions: [SIMD3<Float>]; var uvs: [Float]; var triangles: [UInt32]; var influences: [Influence] }

    public struct HairRandom {
        var s: UInt64
        public init(s: UInt64) { self.s = s }
        public mutating func next() -> Float {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Float((s >> 33) & 0xFFFFFF) / Float(0xFFFFFF)
        }
    }

    /// A natural strand shape sampled from Joseph's strand blend shapes (a mean strand + PCA variations): per point
    /// along the strand, its sideways (x) and front–back (y) bend away from the mean, as a fraction of its length.
    static func strandShape(_ uniform: () -> Float, amount: Float) -> [SIMD2<Float>] {
        let n = StrandShapeData.points
        var dev = [SIMD2<Float>](repeating: .zero, count: n)
        let meanLength: Float = 23.5            // the mean strand's length in the data's units
        for (i, b) in StrandShapeData.basis.enumerated() {
            let u1 = max(1e-6, uniform()), u2 = uniform()
            let g = (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)      // normal sample
            let c = g * 17 * StrandShapeData.ratio[i].squareRoot() * amount
            for j in 0..<n { dev[j].x += c * b[j * 3]; dev[j].y += c * b[j * 3 + 2] }
        }
        return dev.map { $0 / meanLength }
    }

    /// Smooth vertex normals, welded across UV seams.
    public static func normals(_ p: [SIMD3<Float>], _ tris: [UInt32]) -> [SIMD3<Float>] {
        var key: [SIMD3<Int32>: Int] = [:]
        var slot = [Int](repeating: 0, count: p.count)
        var sums: [SIMD3<Float>] = []
        for (i, v) in p.enumerated() {
            let k = SIMD3<Int32>(Int32((v.x * 20000).rounded()), Int32((v.y * 20000).rounded()), Int32((v.z * 20000).rounded()))
            if let s = key[k] { slot[i] = s } else { key[k] = sums.count; slot[i] = sums.count; sums.append(.zero) }
        }
        var t = 0
        while t + 2 < tris.count {
            let a = Int(tris[t]), b = Int(tris[t + 1]), c = Int(tris[t + 2]); t += 3
            let n = simd_cross(p[b] - p[a], p[c] - p[a])
            sums[slot[a]] += n; sums[slot[b]] += n; sums[slot[c]] += n
        }
        return (0..<p.count).map { let n = sums[slot[$0]]; return simd_length(n) > 1e-12 ? simd_normalize(n) : SIMD3(0, 1, 0) }
    }

    /// Front hairline shape (a person's own feature, chosen in their appearance).
    public enum HairlineShape: String, CaseIterable { case rounded, widowsPeak }

    /// Curl pattern labels 1A–4C (docs/hair-texture-reference.pdf): a styling vocabulary mapped to guide geometry
    /// (wave spacing, coil diameter and pitch). Never tied to gender, ancestry or nationality.
    public enum CurlPattern: String, CaseIterable {
        case p1A = "1A", p1B = "1B", p1C = "1C", p2A = "2A", p2B = "2B", p2C = "2C"
        case p3A = "3A", p3B = "3B", p3C = "3C", p4A = "4A", p4B = "4B", p4C = "4C"
        public var index: Int { Self.allCases.firstIndex(of: self)! }
        /// Guide shape for the falling hair (engineering ranges from the reference, metres)
        public var fall: Fall {
            switch self {
            case .p1A: return .straight
            case .p1B: return .waves(amp: 0.003, period: 0.15)
            case .p1C: return .waves(amp: 0.006, period: 0.11)
            case .p2A: return .waves(amp: 0.009, period: 0.1)
            case .p2B: return .waves(amp: 0.012, period: 0.065)
            case .p2C: return .waves(amp: 0.014, period: 0.045)
            case .p3A: return .curls(radius: 0.016, period: 0.055)
            case .p3B: return .curls(radius: 0.01, period: 0.035)
            case .p3C: return .curls(radius: 0.007, period: 0.024)
            case .p4A: return .curls(radius: 0.005, period: 0.016)
            case .p4B: return .crimp
            case .p4C: return .curls(radius: 0.004, period: 0.012)
            }
        }
        /// Typical shrinkage (relaxed extent vs real length); editable per character
        public var shrinkage: Float { [0.03, 0.05, 0.08, 0.1, 0.15, 0.22, 0.3, 0.38, 0.46, 0.55, 0.62, 0.7][index] }
        /// How far coily hair stands out from the head instead of falling (volume)
        public var lift: Float { max(0, Float(index - 6)) * 0.13 }
        public var coily: Bool { index >= 6 }
    }

    public enum HighlightPlace: String, CaseIterable { case all, top, halo }

    /// Hair colour as a recipe (wig colour system, docs/wig-reference.md): blended base tones, a share of lighter
    /// strands (all over, on top, or round the face), shaded roots, lighter tips, a share of grey strands.
    public struct ColorRecipe {
        public var base: [SIMD3<Float>]
        public var highlight: SIMD3<Float>? = nil
        public var highlightShare: Float = 0
        public var highlightPlace: HighlightPlace = .all
        public var root: SIMD3<Float>? = nil
        public var rootLength: Float = 0.15
        public var tips: SIMD3<Float>? = nil
        public var grey: Float = 0
        /// Multi-colour hair (rainbow): each lock picks its own root and end colour from these (empty: root / tips)
        public var rootPalette: [SIMD3<Float>] = []
        public var tipPalette: [SIMD3<Float>] = []
        public init(base: [SIMD3<Float>]) { self.base = base }
        public static let greyTone = SIMD3<Float>(0.72, 0.72, 0.74)
        /// The lightest of the recipe's tones per channel (the texture is tinted to this; strands darken from it)
        public var reference: SIMD3<Float> {
            var r = base.reduce(SIMD3<Float>(repeating: 0.02)) { pointwiseMax($0, $1) }
            for t in [highlight, root, tips].compactMap({ $0 }) + rootPalette + tipPalette { r = pointwiseMax(r, t) }
            if grey > 0 { r = pointwiseMax(r, Self.greyTone) }
            return r
        }
    }

    /// A person's own hair (docs/hair-texture-reference.pdf): texture separate from the cut, hairline features,
    /// colour. Every texture works with every cut and every body.
    public struct Profile {
        public var pattern: CurlPattern? = nil          // nil: the cut's own shape
        public var napePattern: CurlPattern? = nil      // per-zone overrides
        public var templePattern: CurlPattern? = nil
        public var caliber: Float = 70                  // strand diameter, µm (25–140)
        public var density: Float = 180                 // hairs per cm² (50–300)
        public var shrinkage: Float? = nil              // nil: the pattern's typical value
        public var hairline: HairlineShape = .rounded
        public var templeRecession: Float = 0           // 0 full temples … 1 recessed corners
        public var napeHeight: Float = 0                // −1 lower … +1 higher nape hairline
        public var sideburn: Float = 1                  // 0 none … 1 to mid-ear … 1.5 longer
        public var napeWisps: Float = 0                 // nape baby hairs: 0 short … 1 long loose wisps (5–10 cm)
        public var napeUndercut: Float = 0              // nape clipped short below a line: 0 none … 1 up to ~5 cm above the nape
        public var color: ColorRecipe? = nil
        public init() {}
    }

    public enum Fall { case straight, waves(amp: Float, period: Float), curls(radius: Float, period: Float), crimp, mermaid }

    public struct GuideStyle {
        var name: String
        public var pack: String? = nil            // texture pack (nil: newest)
        var part: Float? = 0.035           // parting x from the head centre (nil: no parting)
        var backTie = false                // everything combed back to a tie (ponytail)
        var braids = false                 // crown braids from the temples to the tie
        var wisps = false                  // loose face-framing strands at the temples
        var combBack = false               // combed up and back off the face (textured crop)
        var hem: Float = 0.3               // sides end this far below the head joint (m)
        var backExtra: Float = 0.04        // the back falls this much further
        var shortTop: Float? = nil         // short hair: length on top (no hem)
        public var isShort: Bool { shortTop != nil }
        var shortSide: Float = 0.02
        var fringeTo: Float? = nil         // fringe ends at this height above the head joint
        var volume: Float = 0.006          // how far the hair stands off the head
        var fall: Fall = .straight
        var endTurn: Float = 0             // ends turn under (+) or flip out (-), radians
        var tail: Float = 0.38             // ponytail length
        var bun = false                    // tied and coiled into a bun
        var tieY: Float? = nil             // tie height: direction from the cranium centre (−0.35 nape … 0.75 high crown)
        var sleek = false                  // combed flat and tight to the head (no lift, no loose pieces)
        var bunTail: Float = 0             // end of the hair left out of the bun (twisted bun)
        var tuck: Float = 0                // hair tucked behind the ear: −1 / +1 one side (x sign), 2 both, 0 over the ears
        var framing: Float = 0             // face-framing pieces: length below the head joint (0: none)
        var halfUp: Float? = nil           // half up: roots above this height (from the head joint) tied back, the rest falls
        var sweep: Float = 0               // fringe swept to one side (−1 / +1 x sign), 0 straight bangs
        var earPieces: Float = 0           // loose pieces from the temple falling in front of and over the ear (length below the head joint)
        var flyaways: Float = 0.12         // share of locks with a stray strand lifting off
        var jitter: Float = 0.08           // how unevenly each lock is combed (tousled > 0.2)
        var overEars = false               // tied-back hair draped softly over the tops of the ears (not swept above them)
        var undercut: Float = 0            // one side clipped close above the ear (−1 / +1 x sign)
        var curtain = false                // curtain fringe: parted at the centre, each side swept out over the brows
        var afro: Float = 0                // rounded natural shape: hair stands out from the head this far (m)
        var bunSize: Float = 1             // bun size (puff > 1)
        var spaceBuns: Float = 0           // two small twisted buns on top, one each side of the crown (size; 0 none)
        var fringeCurl: Float = 0          // fringe ends curl out and up (curl size; 0 straight ends)
        var fringeWidth: Float = 0.055     // the fringe takes roots this far either side of the middle
        var natural: Float = 1             // how much of a real strand's own bends each lock gets (Joseph's strand shapes)
        var tiles: (base: String, lock: String, top: String, fly: String) = ("Base Layer", "Primary Layer", "Secondary Layer", "Flyaways")
        var strands: String? = nil         // converted strand style (strand-styles/<file>.json): roots follow its guides
    }

    public static var guideStyles: [String: GuideStyle] { handStyles.merging(strandGuideStyles) { a, _ in a } }
    static let handStyles: [String: GuideStyle] = {
        var d: [String: GuideStyle] = [:]
        // Long, deep side part: smooth on top, past the shoulders, big soft waves turning under at the ends
        d["Side-Part Waves"] = GuideStyle(name: "Side-Part Waves", part: 0.045, hem: 0.33, backExtra: 0.05, volume: 0.007,
                                          fall: .waves(amp: 0.018, period: 0.11), endTurn: 0.6)
        // Collarbone length, centre part, loose bends, flipped ends
        d["Collarbone Cut"] = GuideStyle(name: "Collarbone Cut", part: 0.0, hem: 0.2, backExtra: 0.0, volume: 0.006,
                                         fall: .waves(amp: 0.01, period: 0.09), endTurn: -0.5)
        // Long curls with a curly fringe: big volume, curls root to tip
        d["Curly Fringe"] = GuideStyle(name: "Curly Fringe", pack: "DMX Studio Original Hair Texture Pack", part: nil, hem: 0.3,
                                       backExtra: 0.03, fringeTo: 0.085, volume: 0.02, fall: .curls(radius: 0.012, period: 0.05),
                                       tiles: ("defined_curl", "defined_curl", "curl_edge", "tight_coil"))
        // Fairy mermaid waves (Joseph's fairy photoshoot): long to mid-back, fine mermaid waves from just below the roots,
        // a soft curled fringe that stays above the eyes, two small twisted space buns on top, full and airy with loose
        // flyaways and a few face-framing pieces
        d["Fairy Mermaid Waves"] = GuideStyle(name: "Fairy Mermaid Waves", pack: "DMX Studio Generated Hair Pack", part: nil, wisps: true,
                                              hem: 0.4, backExtra: 0.06, fringeTo: 0.07, volume: 0.013, fall: .mermaid, endTurn: 0.15,
                                              framing: 0.2, flyaways: 0.4, jitter: 0.14, spaceBuns: 1, fringeCurl: 1.6, fringeWidth: 0.062,
                                              tiles: ("gen_soft_wave", "gen_soft_wave", "gen_wispy_ends", "gen_flyaways"))
        // Crown braids from the temples into a long crimped ponytail, face-framing wisps
        d["Braided Ponytail"] = GuideStyle(name: "Braided Ponytail", part: nil, backTie: true, braids: true, wisps: true, volume: 0.003,
                                           fall: .crimp, tail: 0.42)
        // Short crop: combed forward and over from a side part, tapered back and sides
        d["Short Crop"] = GuideStyle(name: "Short Crop", part: 0.035, shortTop: 0.06, shortSide: 0.018, volume: 0.008)
        // From the video-game references: textured crop with faded sides, short side-swept bob, sleek pulled-back
        d["Textured Crop"] = GuideStyle(name: "Textured Crop", part: nil, combBack: true, shortTop: 0.07, shortSide: 0.02, volume: 0.016)
        d["Side-Swept Bob"] = GuideStyle(name: "Side-Swept Bob", part: 0.045, hem: 0.06, backExtra: -0.05, volume: 0.009,
                                         fall: .waves(amp: 0.004, period: 0.12), endTurn: 0.35)
        d["Pulled Back"] = GuideStyle(name: "Pulled Back", part: 0.03, backTie: true, wisps: true, volume: 0.003, fall: .waves(amp: 0.006, period: 0.1), tail: 0.14)
        // From the Schell Games real-time hair demo: layered medium cut, deep part, lift at the crown, a long
        // side-swept fringe falling past the cheek, ends flicking out in uneven layers
        d["Layered Side Fringe"] = GuideStyle(name: "Layered Side Fringe", part: 0.05, hem: 0.14, backExtra: 0.01, volume: 0.013,
                                              fall: .waves(amp: 0.006, period: 0.1), endTurn: -0.25)
        // From the Overkill's The Walking Dead references (Johan Lithvall): a tousled swept-back men's cut with stray
        // strands lifting off the top; a layered shoulder-length shag with choppy bangs; a messy bun at the back of
        // the crown with loose pieces at the temples
        d["Tousled Swept Back"] = GuideStyle(name: "Tousled Swept Back", part: nil, combBack: true, shortTop: 0.11, shortSide: 0.035,
                                             volume: 0.02, flyaways: 0.4, jitter: 0.34)
        d["Layered Shag"] = GuideStyle(name: "Layered Shag", part: 0.02, hem: 0.17, backExtra: 0.01, fringeTo: 0.08, volume: 0.012,
                                       fall: .waves(amp: 0.005, period: 0.12), endTurn: -0.15, flyaways: 0.35, jitter: 0.16)
        d["Messy Bun"] = GuideStyle(name: "Messy Bun", part: nil, backTie: true, wisps: true, volume: 0.01, fall: .straight,
                                    bun: true, earPieces: 0.09, flyaways: 0.45, jitter: 0.18)
        // From Joseph's sleek tied-back references: combed flat and tight to the head, the hairline curving round
        // the ear, hair swept back above it; a smooth low knot at the nape, or a twisted bun high at the back with the
        // end left out
        d["Sleek Low Bun"] = GuideStyle(name: "Sleek Low Bun", part: nil, backTie: true, volume: 0.0015, fall: .straight,
                                        bun: true, tieY: -0.4, sleek: true, flyaways: 0.03, jitter: 0.02)
        d["Sleek High Bun"] = GuideStyle(name: "Sleek High Bun", part: nil, backTie: true, volume: 0.002, fall: .straight,
                                         bun: true, tieY: 0.7, sleek: true, bunTail: 0.1, flyaways: 0.05, jitter: 0.03)
        // Joseph's references: a lob with a deep side part, soft waves, one side tucked behind the ear; half up, the
        // top swept back off the face to a tie, the rest falling to the collar with flipped ends; an updo with long
        // face-framing pieces
        d["Tucked Lob"] = GuideStyle(name: "Tucked Lob", part: 0.045, hem: 0.15, backExtra: 0.0, volume: 0.008,
                                     fall: .waves(amp: 0.012, period: 0.08), endTurn: -0.3, tuck: 1, flyaways: 0.18, jitter: 0.1)
        d["Half Up"] = GuideStyle(name: "Half Up", part: nil, hem: 0.15, backExtra: 0.01, volume: 0.006,
                                  fall: .waves(amp: 0.006, period: 0.12), endTurn: -0.6, halfUp: 0.07, flyaways: 0.08, jitter: 0.05)
        d["Updo With Face Framing"] = GuideStyle(name: "Updo With Face Framing", part: 0.0, backTie: true, volume: 0.01, fall: .straight,
                                                 bun: true, tieY: 0.75, framing: 0.12, earPieces: 0.1, flyaways: 0.25, jitter: 0.12)
        // Short women's cut (Joseph's pixie reference): soft volume on top, a long fringe swept to one side across the
        // forehead to the brow, short sides close round the ear, a pointed sideburn, short nape
        d["Pixie Side Swept"] = GuideStyle(name: "Pixie Side Swept", part: 0.04, shortTop: 0.085, shortSide: 0.014, fringeTo: 0.072,
                                           volume: 0.012, sweep: -1, flyaways: 0.08, jitter: 0.06)
        // From Joseph's references today (wigs.com styles, his photos): a low loose updo draped over the ears; a long
        // style with one side clipped close; a chin bob with a wispy curtain fringe; a short feathered cut; long
        // layered waves with side-swept bangs; a shoulder-length layered cut; an afro; a high coily puff; a close crop
        d["Low Loose Updo"] = GuideStyle(name: "Low Loose Updo", part: 0.0, backTie: true, volume: 0.009, fall: .straight, bun: true, tieY: -0.3,
                                         earPieces: 0.1, flyaways: 0.3, jitter: 0.14, overEars: true, bunSize: 1.15)
        d["Side Undercut"] = GuideStyle(name: "Side Undercut", part: 0.035, hem: 0.26, backExtra: 0.02, volume: 0.008,
                                        fall: .waves(amp: 0.006, period: 0.12), endTurn: -0.1, flyaways: 0.12, jitter: 0.08, undercut: 1)
        d["Curtain Bangs Bob"] = GuideStyle(name: "Curtain Bangs Bob", part: 0.0, hem: 0.07, backExtra: -0.02, fringeTo: 0.055, volume: 0.009,
                                            fall: .waves(amp: 0.003, period: 0.12), endTurn: 0.3, flyaways: 0.2, jitter: 0.08, curtain: true)
        d["Feathered Short"] = GuideStyle(name: "Feathered Short", part: 0.03, shortTop: 0.1, shortSide: 0.05, fringeTo: 0.07, volume: 0.014,
                                          sweep: 1, flyaways: 0.3, jitter: 0.22)
        d["Long Layered Waves"] = GuideStyle(name: "Long Layered Waves", part: 0.04, hem: 0.36, backExtra: 0.04, fringeTo: 0.06, volume: 0.01,
                                             fall: .waves(amp: 0.016, period: 0.1), endTurn: -0.2, sweep: -1, flyaways: 0.22, jitter: 0.1)
        d["Shoulder Layered"] = GuideStyle(name: "Shoulder Layered", part: 0.02, hem: 0.2, backExtra: 0.02, volume: 0.007,
                                           fall: .waves(amp: 0.002, period: 0.15), endTurn: 0.15, flyaways: 0.12, jitter: 0.06)
        d["Afro"] = GuideStyle(name: "Afro", pack: "DMX Studio Generated Hair Pack", part: nil, volume: 0.02, flyaways: 0.3, jitter: 0.1, afro: 0.085, tiles: ("gen_coil_4a", "gen_kinky_4c", "gen_curl_edge", "gen_flyaways"))
        d["Coily Puff"] = GuideStyle(name: "Coily Puff", pack: "DMX Studio Generated Hair Pack", part: nil, backTie: true, volume: 0.006, fall: .straight, bun: true, tieY: 0.85,
                                     flyaways: 0.2, jitter: 0.08, bunSize: 1.9, tiles: ("gen_coil_4a", "gen_kinky_4c", "gen_curl_edge", "gen_flyaways"))
        d["Close Crop"] = GuideStyle(name: "Close Crop", pack: "DMX Studio Generated Hair Pack", part: nil, combBack: true, shortTop: 0.018, shortSide: 0.008, volume: 0.003,
                                     flyaways: 0.02, jitter: 0.1, tiles: ("gen_kinky_4c", "gen_kinky_4c", "gen_coil_4a", "gen_edge_baby"))
        return d
    }()
    public static let styleOrder = ["Fairy Mermaid Waves", "Low Loose Updo", "Side Undercut", "Curtain Bangs Bob", "Feathered Short", "Long Layered Waves",
                                    "Shoulder Layered", "Afro", "Coily Puff", "Close Crop", "Pixie Side Swept", "Tucked Lob", "Half Up", "Updo With Face Framing", "Sleek Low Bun", "Sleek High Bun", "Side-Part Waves", "Layered Side Fringe", "Layered Shag", "Messy Bun", "Tousled Swept Back", "Collarbone Cut", "Side-Swept Bob", "Pulled Back", "Braided Ponytail", "Curly Fringe", "Textured Crop", "Short Crop"] + strandStyleEntries.map(\.name)


    /// Grow a hairstyle on a body. `head` is the head joint (it sits at the top of the ears).
    public static func build(_ styleName: String, body: Body, head: SIMD3<Float>, cards: [Card], seed: UInt64, detailFactor: Float,
                             profile: Profile = Profile()) -> Result? {
        guard var style = guideStyles[styleName], !cards.isEmpty else { return nil }
        // a converted strand style keeps its own parting (measured by the converter), mapped onto this head
        if let file = style.strands, let sg = loadGuides(file) {
            if let px = sg.partX, let cr = fitCranium(body, head: head) { style.part = cr.centre.x + px * cr.radii.x - head.x } else { style.part = nil }
        }
        // coily textures use the curl tiles (pack fallback: any tile)
        if let pt = profile.pattern, pt.index >= 6 {
            // our generated pack's ringlet / coil tiles (strand_generator.py); other packs fall back by role
            let lock: String
            switch pt {
            case .p3A, .p3B: lock = "gen_ringlet_3a"
            case .p3C: lock = "gen_corkscrew_3c"
            case .p4A: lock = "gen_coil_4a"
            case .p4B: lock = "gen_zigzag_4b"
            default: lock = "gen_kinky_4c"
            }
            style.tiles = (lock, lock, "gen_curl_edge", "gen_flyaways")
        }
        let wCal = (profile.caliber / 70).squareRoot()           // finer / coarser strands
        let H = head
        let C = H + SIMD3<Float>(0, 0.075, -0.01)              // centre of the cranium
        let nrm = normals(body.positions, body.triangles)
        var rng = HairRandom(s: seed | 1)
        func rnd(_ a: Float, _ b: Float) -> Float { a + (b - a) * rng.next() }

        // Head surface: outermost skin radius per direction from the centre (the hair's "head shell")
        let bins = 72
        func bin(_ d: SIMD3<Float>) -> Int {
            let th = Int((acos(max(-1, min(1, d.y))) / .pi) * Float(bins / 2)), ph = Int(((atan2(d.z, d.x) + .pi) / (2 * .pi)) * Float(bins))
            return min(bins / 2 - 1, th) * bins + min(bins - 1, ph)
        }
        var radius = [Float](repeating: 0, count: bins * bins / 2)
        let used = Set(body.triangles.map(Int.init))
        for i in used {
            let q = body.positions[i]
            guard q.y > H.y - 0.07, simd_length(q - C) < 0.17 else { continue }
            // the skull only: the nose, brows and cheeks made the shell bulge in front of the face, so a fringe
            // projected onto it floated out at nose depth (a dark bar across the eye)
            if q.z > H.z + 0.03 && q.y < H.y + 0.08 { continue }
            let b = bin(simd_normalize(q - C)); radius[b] = max(radius[b], simd_length(q - C))
        }
        for _ in 0..<10 {    // fill empty bins from neighbours (the face directions take the forehead's)
            for b in radius.indices where radius[b] == 0 {
                let r = b / bins, c = b % bins
                var acc: Float = 0, n: Float = 0
                for (dr, dc) in [(0, 1), (0, -1), (1, 0), (-1, 0)] {
                    let rr = r + dr, cc = (c + dc + bins) % bins
                    guard rr >= 0, rr < bins / 2 else { continue }
                    let v = radius[rr * bins + cc]; if v > 0 { acc += v; n += 1 }
                }
                if n > 0 { radius[b] = acc / n }
            }
        }
        func R(_ d: SIMD3<Float>) -> Float { let r = radius[bin(d)]; return r > 0 ? r : 0.085 }
        func onHead(_ p: SIMD3<Float>, _ off: Float) -> SIMD3<Float> { let d = simd_normalize(p - C); return C + d * (R(d) + off) }

        // body and clothing collision below the head (neck, shoulders, chest): skin plus whatever is worn over it
        var collP: [SIMD3<Float>] = [], collN: [SIMD3<Float>] = []
        for i in used where body.positions[i].y > H.y - 0.55 && body.positions[i].y < H.y + 0.12 { collP.append(body.positions[i]); collN.append(nrm[i]) }
        for cl in body.clothes where !cl.triangles.isEmpty {
            let cn = normals(cl.positions, cl.triangles)
            for i in Set(cl.triangles.map(Int.init)) where cl.positions[i].y > H.y - 0.55 && cl.positions[i].y < H.y - 0.02 {
                // clothing normals point out of the garment (flip any that face the body's centre line)
                var n = cn[i]; let out = cl.positions[i] - SIMD3(H.x, cl.positions[i].y, H.z - 0.02)
                if simd_dot(n, out) < 0 { n = -n }
                collP.append(cl.positions[i]); collN.append(n)
            }
        }
        var grid: [SIMD3<Int32>: [Int]] = [:]
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.02).rounded(.down)), Int32((p.y / 0.02).rounded(.down)), Int32((p.z / 0.02).rounded(.down))) }
        for i in collP.indices { grid[cell(collP[i]), default: []].append(i) }
        func pushOut(_ p: inout SIMD3<Float>, _ gap: Float) {
            // outermost surface wins: of the nearby points, push out of each one the hair is under (skin, then cloth)
            let c = cell(p)
            for _ in 0..<2 {
                var best = -1; var bd: Float = .greatestFiniteMagnitude
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                    for j in grid[c &+ SIMD3(dx, dy, dz)] ?? [] {
                        let d = simd_length_squared(p - collP[j])
                        guard d < 0.025 * 0.025 else { continue }          // only the surface right here, never the far side
                        let h = simd_dot(p - collP[j], collN[j])
                        guard h < gap, h > -0.03 else { continue }
                        if d < bd { bd = d; best = j }
                    }
                } } }
                guard best >= 0 else { return }
                let h = simd_dot(p - collP[best], collN[best])
                p += collN[best] * (gap - h)
            }
        }
        // keep outside the head shell too (hair passing over the ears and the back of the skull)
        func keepOffHead(_ p: inout SIMD3<Float>, _ off: Float) {
            let d = simd_normalize(p - C), r = simd_length(p - C), want = R(d) + off
            if r < want && p.y > H.y - 0.06 { p = C + d * want }
        }

        // Ears, measured from the body (an ellipsoid round each): hair over an ear stays fully outside it (the ear
        // poked through or showed as a lump), and a tucked side goes behind it
        struct Ear { var c: SIMD3<Float>; var r: SIMD3<Float> }
        var ears: [Ear] = []
        for sx: Float in [-1, 1] {
            let pts = used.map { body.positions[$0] }.filter {
                ($0.x - H.x) * sx > 0.062 && $0.z > H.z - 0.07 && $0.z < H.z + 0.025 && $0.y > H.y - 0.065 && $0.y < H.y + 0.035
            }
            guard pts.count > 4 else { continue }
            var lo = pts[0], hi = pts[0]
            for q in pts { lo = pointwiseMin(lo, q); hi = pointwiseMax(hi, q) }
            ears.append(Ear(c: (lo + hi) / 2, r: pointwiseMax((hi - lo) / 2, SIMD3(0.006, 0.01, 0.01))))
        }
        func keepOffEars(_ p: inout SIMD3<Float>, _ m: Float) {
            // The ear as a smooth bump the hair drapes over (Joseph: "weird knot here"): every point near the ear is
            // lifted outward by an amount that fades smoothly away from it, so neighbouring points move together and a
            // lock stays a smooth curve. Pushing each point out to the ear's surface on its own made the points of a
            // lock jump about the ear, zigzag, and pile into a knot over it.
            for e in ears {
                let sx: Float = e.c.x >= H.x ? 1 : -1
                // fades out quicker in front of the ear (sideburns and temple hair stay on the skin)
                let dy = (p.y - e.c.y) / (e.r.y + m), dz = (p.z - e.c.z) / (e.r.z + m) * (p.z > e.c.z ? 1.7 : 1)
                let rho = (dy * dy + dz * dz).squareRoot()
                guard rho < 1.45 else { continue }
                let w: Float = rho <= 1 ? 1 : { let t = (rho - 1) / 0.45; return 1 - t * t * (3 - 2 * t) }()
                let target = (e.c.x - H.x) * sx + e.r.x + m          // how far out from the head's middle the hair must be
                let now = (p.x - H.x) * sx
                guard now > target * 0.45 else { continue }            // this ear's side of the head only
                // A point far inside the ear's outer surface is on the skin beside it (behind the ear the neck is ~4 cm
                // in from the ear's rim; the ear's box, measured from points, reaches over it): lifting it out to the
                // rim stood nape and side hair 3–4 cm off the neck as flat blades. Lift fully within ~1.5 cm of the
                // rim (over the ear), fading out by 2.5 cm. Short cuts only: longer hair falls past the ear and must
                // clear it all the way down (without the full lift shoulder-length cards met the ear and were cut short)
                let gap = target - now
                let gt: Float = style.shortTop != nil ? min(1, max(0, (gap - 0.015) / 0.01)) : 0
                if gap > 0 { p.x += sx * gap * w * (1 - gt * gt * (3 - 2 * gt)) }
            }
        }
        func ear(_ sx: Float) -> Ear? { ears.first { ($0.c.x - H.x) * sx > 0 } }
        func tucked(_ x: Float) -> Bool { style.tuck == 2 || (style.tuck != 0 && (x - H.x) * style.tuck > 0) }

        // Scalp: where hair grows
        // Hairline measured on the scalp debug render: the head joint sits at the top of the ears, so the nape is
        // ~4.5 cm below it (the old heights stopped the hair at ear level all round the back)
        /// Front hairline height across the forehead (Joseph's hairline references). Default: rounded, one smooth
        /// curve from the forehead round full temples down to the sideburn in front of the ear. Widow's peak (an
        /// option, never tied to a body type): a soft point at the centre and slightly higher corners.
        func hairlineY(_ ax: Float) -> Float {
            func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
            // temple recession: the corners move up and back (an independent setting, any body)
            let recess = profile.templeRecession * 0.03 * ss(0.02, 0.05, ax) * (1 - ss(0.062, 0.08, ax))
            if profile.hairline == .widowsPeak { return H.y + 0.097 + 0.009 * ss(0, 0.035, ax) - 0.075 * ss(0.042, 0.078, ax) + recess }
            return H.y + 0.1 - 0.012 * ss(0, 0.04, ax) - 0.066 * ss(0.035, 0.078, ax) + recess
        }
        func onScalp(_ q: SIMD3<Float>) -> Bool {
            // nape hairline shape (Joseph's nape references): a soft dip at the centre, a small point each side of the
            // neck, then rising toward the back of the ear
            let ax = abs(q.x - H.x)
            func g(_ x: Float, _ c: Float, _ w: Float) -> Float { let t = (x - c) / w; return exp(-t * t) }
            let napeShape = -0.006 * g(ax, 0, 0.015) - 0.007 * g(ax, 0.038, 0.012)
            let napeY = H.y - 0.045 + 0.016 * profile.napeHeight + napeShape
            if q.y < min(napeY, H.y - 0.02) { return false }
            if q.z > H.z + 0.03 { return q.y > hairlineY(abs(q.x - H.x)) }
            if abs(q.x - H.x) > 0.064 && q.z > H.z - 0.06 && q.z < H.z + 0.022 && q.y < H.y + 0.024 { return false }  // ears (the whole ear, top included)
            if q.z < C.z - 0.015 { return q.y > napeY }                                    // back of the skull, to the nape
            if q.z < H.z - 0.035 { return q.y > H.y - 0.02 }                                     // behind the ears
            if q.z > H.z + 0.02 {
                // sideburn (Joseph's short-cut references): a tapered point just in front of the ear, down to about
                // the middle of the ear, narrowing as it goes forward
                let t = (q.z - (H.z + 0.02)) / 0.016
                let sbBottom = H.y + 0.02 - 0.042 * profile.sideburn
                if t < 1 && abs(q.x - H.x) > 0.06 { return q.y > sbBottom + (H.y + 0.023 - sbBottom) * t }
                return q.y > H.y + 0.02                                                          // temples
            }
            return q.y > H.y + 0.012                                                             // above the ears
        }
        var scalpTris: [(Int, Int, Int)] = []
        var t = 0
        while t + 2 < body.triangles.count {
            let a = Int(body.triangles[t]), b = Int(body.triangles[t + 1]), c = Int(body.triangles[t + 2]); t += 3
            let on = (onScalp(body.positions[a]) ? 1 : 0) + (onScalp(body.positions[b]) ? 1 : 0) + (onScalp(body.positions[c]) ? 1 : 0)
            let front = max(body.positions[a].z, body.positions[b].z, body.positions[c].z) > H.z + 0.03
            if on == 3 || (on == 2 && !front) { scalpTris.append((a, b, c)) }
        }
        guard !scalpTris.isEmpty else { return nil }
        // the painted cap stays back from the face hairline: its triangle edge showed as steps at the temples (the
        // strands cover the front on their own)
        /// The parting: a line of bare scalp from the front hairline back to the crown (Joseph's part close-ups)
        let partLineX = style.part.map { H.x + $0 }
        func partDist(_ q: SIMD3<Float>) -> Float? {
            guard let px = partLineX, q.y > H.y + 0.1, q.z > H.z - 0.05 else { return nil }
            return abs(q.x - px)
        }
        let scalpOut: [UInt32] = scalpTris.filter { t in
            let a = body.positions[t.0], b = body.positions[t.1], c = body.positions[t.2]
            // only the last centimetre at the face hairline goes without the cap (its triangle edge showed as steps
            // there); the rest of the front keeps it, or gaps between strips showed bare skin
            // the part shows real scalp: no painted cap on the triangles the part line runs through (the hair lining
            // it starts 1.5 mm each side, so ~3 mm of skin shows, not a grey stubbly strip)
            // the front hairline's edge is made by the fine downy band and baby hairs: the cap stops just short of it
            // (its triangle edge showed as dark blocky steps across the forehead in the 1.0.449 close-ups)
            if [a, b, c].allSatisfy({ $0.z > H.z + 0.015 && $0.y < hairlineY(abs($0.x - H.x)) + 0.01 }) { return false }
            // temples and sideburns too: the cap's triangle edge showed as a dark jagged line where the hair sweeps back
            // (Joseph's temple close-up); the downy band and baby hairs make that edge
            func nearEdge(_ v: SIMD3<Float>) -> Bool {
                for o in [SIMD3<Float>(0.01, 0, 0), SIMD3(-0.01, 0, 0), SIMD3(0, -0.01, 0), SIMD3(0, 0, 0.01)] where !onScalp(v + o) { return true }
                return false
            }
            if [a, b, c].allSatisfy({ $0.z > H.z - 0.03 && $0.y < H.y + 0.09 && abs($0.x - H.x) > 0.045 && nearEdge($0) }) { return false }
            return true
        }.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] }
        var scalpPts: [Int] = Array(Set(scalpTris.flatMap { [$0.0, $0.1, $0.2] }))
        scalpPts.sort()

        var kindNow: UInt8 = 0             // which kind of hair is being drawn (knot report, HairTest)
        let tieDir = simd_normalize(SIMD3<Float>(0, style.tieY ?? (style.bun ? 0.6 : 0), -1))
        let tie = C + tieDir * (R(tieDir) + 0.01) + (style.bun || style.tieY != nil ? .zero : SIMD3(0, 0.01, 0))
        let partX = style.part.map { H.x + $0 }

        /// The face is never covered (only a fringe may reach the brows): hair in front of the face moves out to
        /// the side of it.
        func clearFace(_ p: inout SIMD3<Float>) {
            let halfW: Float = 0.072
            guard p.z > H.z + 0.015, p.y < H.y + 0.095, p.y > H.y - 0.12, abs(p.x - H.x) < halfW else { return }
            p.x = H.x + (p.x >= H.x ? halfW : -halfW)
        }

        var lastFallStart = 0
        // Strand-driven style: the converted guides mapped onto this head (cranium ellipsoid to cranium ellipsoid)
        var strandRoots: [SIMD3<Float>] = [], strandCurves: [[SIMD3<Float>]] = []
        var overFaceGuide: [Bool] = []
        var placedCards: [(pts: [SIMD3<Float>], sides: [SIMD3<Float>], widths: [Float], strands: Int)] = []
        /// where card roots are on this head (1 cm cells), to fill any bare spot between them
        struct RootGrid {
            var cells = Set<SIMD3<Int32>>()
            static func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x / 0.01).rounded(.down)), Int32((p.y / 0.01).rounded(.down)), Int32((p.z / 0.01).rounded(.down))) }
            mutating func add(_ p: SIMD3<Float>) { cells.insert(Self.key(p)) }
            func covers(_ p: SIMD3<Float>) -> Bool {
                let k = Self.key(p)
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 where cells.contains(k &+ SIMD3(dx, dy, dz)) { return true } } }
                return false
            }
        }
        var cardRootGrid = RootGrid()
        if let file = style.strands, let sg = loadGuides(file), let hf = measureHead(body, head: H) {
            // placed by head landmarks measured on this head (works for any character model)
            strandCurves = sg.curves.map { c in c.map { place($0, guides: sg, on: hf) } }
            strandRoots = strandCurves.map { $0[0] }
            // cards built straight from the strand bundles, placed on this head by the same landmarks
            if !sg.cards.isEmpty, let sr = sg.sourceRadii {
                let wScale = (hf.radii.x + hf.radii.y + hf.radii.z) / (sr.x + sr.y + sr.z)
                placedCards = sg.cards.map { c in
                    (c.points.map { place($0, guides: sg, on: hf) },
                     c.sides.map { d -> SIMD3<Float> in let v = d * hf.radii / sr; return simd_length(v) > 1e-6 ? simd_normalize(v) : SIMD3(1, 0, 0) },
                     c.widths.map { $0 * wScale }, c.strands)
                }
            }
            for c in placedCards { if let r = c.pts.first { cardRootGrid.add(onHead(r, 0)) } }
            // guides that fall over the face (below the brows, in front of the eyes)
            overFaceGuide = strandCurves.map { c in c.contains { $0.z > H.z + 0.015 && abs($0.x - H.x) < 0.05 && $0.y < H.y + 0.06 && $0.y > H.y - 0.12 } }
        }
        /// A root's curve from the nearest converted guides: their shapes (from their own roots) blended by distance,
        /// skipping a neighbour that grows the other way (across the part), then kept off the head, ears, face and body.
        func strandCurve(_ root: SIMD3<Float>, off: Float, lengthScale: Float) -> [SIMD3<Float>] {
            var best: [(Float, Int)] = []
            // a root follows guides that keep the face clear when there are any within 4 cm: the front hair combs back or
            // to the side of the part instead of falling over the eyes and being cut off (that left a bare square at the
            // front of the part — Joseph's 1.0.450 close-ups)
            let avoidFace = strandRoots.indices.contains { !overFaceGuide[$0] && simd_length_squared(strandRoots[$0] - root) < 0.04 * 0.04 }
            for (i, r) in strandRoots.enumerated() {
                if avoidFace && overFaceGuide[i] { continue }
                let d = simd_length_squared(r - root)
                if best.count < 4 { best.append((d, i)); best.sort { $0.0 < $1.0 } }
                else if d < best[3].0 { best[3] = (d, i); best.sort { $0.0 < $1.0 } }
            }
            guard let first = best.first else { return [onHead(root, off)] }
            let c0 = strandCurves[first.1], n = c0.count
            func startDir(_ c: [SIMD3<Float>]) -> SIMD3<Float> { let v = c[min(2, c.count - 1)] - c[0]; return simd_length(v) > 1e-6 ? simd_normalize(v) : .zero }
            let d0 = startDir(c0)
            var acc = [SIMD3<Float>](repeating: .zero, count: n); var wsum: Float = 0
            for (d, i) in best {
                let c = strandCurves[i]
                if i != first.1 && simd_dot(startDir(c), d0) < 0.3 { continue }
                let w = 1 / pow(d.squareRoot() + 0.004, 2)
                for k in 0..<n { acc[k] += (c[k] - c[0]) * w }
                wsum += w
            }
            var pts: [SIMD3<Float>] = []
            let p0 = onHead(root, off)
            // Below the chin a lock stays on its own side of the neck (Joseph's in-app screenshot: locks from both sides
            // crossed in front of the throat and were smeared into a V of bands). It hangs over the shoulder or down the
            // front of the chest, at least 7 cm out from the centre.
            // the side is the one the lock is on when it reaches the chin (with an off-centre part a lock can rightly
            // fall on the other side of the face from its root; forcing it back drew a band under the chin)
            var side: Float? = nil
            func ownSide(_ p: inout SIMD3<Float>) {
                if side == nil && p.y < H.y - 0.05 { side = p.x >= H.x ? 1 : -1 }
                guard let side, p.y < H.y - 0.07, p.z > H.z - 0.03 else { return }
                let dx = (p.x - H.x) * side
                if dx < 0.07 { p.x = H.x + side * 0.07 }
            }
            // a push off the head, ears or body carries on down the rest of the strand, so the hair drapes over the
            // shoulders and slides round the ears (pushing each point alone crumpled it into chunks there)
            var carry = SIMD3<Float>.zero
            // a fringe ends just above the brows, each piece at its own height (one cut height read as a hard band)
            let fringeEnd = H.y + 0.06 + rnd(0, 0.03)
            for k in 0..<n {
                let u = Float(k) / Float(max(1, n - 1))
                var p = p0 + acc[k] / max(wsum, 1e-6) * lengthScale + carry
                // a fringe ends at the brows: hair never crosses the eyes (pushed sideways it made bars over the face)
                let overFace = p.z > H.z + 0.015 && p.y > H.y - 0.12 && abs(p.x - H.x) < 0.05
                if k > 1 && overFace && p.y < fringeEnd { break }
                let before = p
                keepOffHead(&p, off + 0.002 * u)
                keepOffEars(&p, off + 0.004)
                pushOut(&p, 0.004)
                carry += (p - before) * 0.9          // only real contacts carry on down the strand
                // beside the eyes (not below them): out to the outer corner, without carrying sideways — pushed all
                // the way down to the chin, locks hanging in front of the body were dragged across it as bands
                if p.y < H.y + 0.06 && p.y > H.y - 0.005 { clearFace(&p) }
                ownSide(&p)
                pts.append(p)
            }
            // Drape: smooth the lengths and collide again a few times, so hair resting on the shoulders and back lies in
            // smooth curves (single pushes left kinks that read as chunks there)
            if pts.count > 4 {
                let fixed = max(2, pts.count / 4)
                for _ in 0..<4 {
                    var sm = pts
                    for k in fixed..<(pts.count - 1) { sm[k] = pts[k] * 0.5 + (pts[k - 1] + pts[k + 1]) * 0.25 }
                    sm[pts.count - 1] = pts[pts.count - 1] * 0.5 + pts[pts.count - 2] * 0.5
                    for k in fixed..<sm.count {
                        keepOffEars(&sm[k], off + 0.004); pushOut(&sm[k], 0.006)
                        if sm[k].y < H.y + 0.06 && sm[k].y > H.y - 0.005 { clearFace(&sm[k]) }
                        ownSide(&sm[k])
                    }
                    pts = sm
                }
            }
            lastFallStart = max(1, n / 4)
            return pts
        }
        /// The guide curve for a root: along the head (combed), then falling (gravity, waves), ends turned.
        func guideCurve(_ root: SIMD3<Float>, off: Float, lengthScale: Float, jitter: SIMD3<Float> = .zero) -> [SIMD3<Float>] {
            var pts: [SIMD3<Float>] = []
            // half up: only the top section goes to the tie; the rest falls loose
            let tied = style.backTie || (style.halfUp.map { root.y > H.y + $0 } ?? false)
            lastFallStart = 10_000            // no fall (fringe, short hair): nothing to gather into locks
            let front = root.z > H.z + 0.03
            let fringe = style.fringeTo != nil && front && abs(root.x - H.x) < style.fringeWidth && root.y > H.y + 0.095
            // choppy fringe: each piece ends at its own height (one height read as a hard straight bar)
            let fringeEnd = (style.fringeTo ?? 0.09) + rnd(-0.014, 0.012)
            // a tousled curly fringe (Joseph's close-ups): each piece leans its own way
            let fringeLean: Float = style.fringeCurl > 0 ? rnd(-0.7, 0.7) : 0
            var p = onHead(root, off)
            pts.append(p)
            let step: Float = 0.01
            // the person's texture for this zone of the head (nape, temples, else overall)
            let pat: CurlPattern? = (root.y < H.y + 0.01 ? profile.napePattern : nil)
                ?? (abs(root.x - H.x) > 0.05 && root.z > H.z - 0.02 && root.y < H.y + 0.09 ? profile.templePattern : nil) ?? profile.pattern
            let fall = pat?.fall ?? style.fall
            let shrink = profile.shrinkage ?? pat?.shrinkage ?? 0.03
            let keep = (1 - shrink) / 0.97                                  // apparent length (the real length is kept)
            let lift = pat?.lift ?? 0
            let fstep: Float = {
                if case .curls(_, let per) = fall, per < 0.05 { return max(0.003, per / 6) }
                if case .mermaid = fall { return 0.004 }          // eight points a wave: a 1 cm step drew a zigzag
                return step
            }()
            // 1. Combed over the head
            var travelled: Float = 0
            let shortLen = style.shortTop.map { top -> Float in
                if root.y < H.y { return style.shortSide * (0.45 + 0.55 * max(0, (root.y - H.y + 0.045) / 0.045)) }   // the nape: short, lying flat
                return root.y > H.y + 0.12 ? top : style.shortSide + (top - style.shortSide) * max(0, (root.y - H.y - 0.03) / 0.09)
            }
            // undercut side: clipped close above the ear (the painted cap shows as the fade)
            if style.undercut != 0 && (root.x - H.x) * style.undercut > 0.035 && root.y < H.y + 0.085 {
                var q = onHead(root, 0.0008); pts.append(q)
                let dd = simd_normalize(SIMD3<Float>(0, -1, -0.3))
                for _ in 0..<2 { q = onHead(q + dd * 0.0035, 0.0008); pts.append(q) }
                return pts
            }
            // natural rounded shape (afro): the hair stands out from the scalp, coiling, to an even rounded outline
            if style.afro > 0 {
                let d0 = simd_normalize(root - C)
                // up and out on top, out at the sides, a shorter nape; the outline stays rounded
                let len = style.afro * (root.y < H.y + 0.02 ? 0.55 : 1) * lengthScale * rnd(0.85, 1.05)
                var q = onHead(root, 0.001); pts.append(q)
                let n = 14
                let ph = rnd(0, 6.28)
                for k in 1...n {
                    let u = Float(k) / Float(n)
                    var dirOut = simd_normalize(d0 + SIMD3(0, 0.25, 0))
                    if root.z > H.z + 0.03 && root.y < H.y + 0.12 { dirOut = simd_normalize(dirOut + SIMD3(0, 0.6, -0.4)) }  // off the face
                    let side = simd_normalize(simd_cross(dirOut, SIMD3(0, 1, 0.0001)))
                    q = root + dirOut * (len * u) + side * (0.006 * sin(ph + u * 9)) + simd_cross(dirOut, side) * (0.006 * cos(ph + u * 9))
                    clearFace(&q); keepOffHead(&q, 0.004 + 0.01 * u)
                    pts.append(q)
                }
                return pts
            }
            let maxLen: Float = (shortLen.map { $0 * (1 - shrink * 0.5) } ?? 1.2) * lengthScale
            var onSkull = true
            var lastDir = SIMD3<Float>(0, -1, 0)
            while travelled < maxLen && pts.count < 160 {
                let d = simd_normalize(p - C)
                var want: SIMD3<Float>
                if style.combBack {
                    want = SIMD3(0, front ? 0.35 : -0.2, -1)                           // up and back off the face
                    // past the crown "back" points into the skull and the comb direction swirled (a rolled band and a
                    // knot across the back of the head): over the back it turns to fall down the head
                    // it radiates from the crown whorl instead (straight down converged every lock into a point at the nape)
                    let pastCrown = min(1, max(0, (C.z - 0.01 - p.z) / 0.05))
                    let pc = pastCrown * pastCrown * (3 - 2 * pastCrown)
                    var radial = p - (C + SIMD3(0, 0.1, -0.03)); radial.y = min(radial.y, -0.02)
                    want = simd_normalize(want) * (1 - pc) + simd_normalize(radial) * pc
                } else if tied {
                    want = tie - p                                                     // to the tie
                    // round the ear: hair in front of and beside the ear sweeps up and back above it, never over it
                    if !style.overEars && abs(p.x - H.x) > 0.05 && p.z > H.z - 0.07 && p.y < H.y + 0.045 { want.y += 0.9 * simd_length(want) }
                } else if fringe {
                    want = style.curtain ? SIMD3((root.x >= H.x ? 1 : -1) * 0.9, -0.55, 0.45)  // curtain: out from the centre
                         : style.sweep != 0 ? SIMD3(style.sweep * 0.9, -0.45, 0.55)        // swept across the forehead
                                            : SIMD3((root.x - H.x) * 5 + fringeLean, -0.75, 0.65)  // bangs: down from each root, fanning out a little
                                                                                                // (straight forward pulled them all into a V)
                } else if let px = partX {
                    let side: Float = p.x >= px ? 1 : -1
                    // from the parting, across and down the side of the head; at the front the big side sweeps
                    // over the forehead toward the far temple
                    let bigSide: Float = (style.part ?? 0) > 0 ? -1 : 1
                    let sweep: Float = front && side == bigSide ? 0.6 : 0
                    // the parting only splits the hair at the front and top: at the back it all falls down (else a gap
                    // opened down the middle of the back)
                    let sideAmt = min(1, max(0, (p.z - (H.z - 0.07)) / 0.09))
                    want = SIMD3(side * (1 - sweep * 0.3) * sideAmt, -0.55 - 0.4 * (1 - sideAmt), front ? 0.25 - sweep : -0.35)
                } else {
                    var w = p - (C + SIMD3(0, 0.1, -0.02)); w.y = min(w.y, -0.02); want = w      // away from the crown
                    // at the front (outside the fringe) hair goes to the sides, never down over the face
                    if front { want = SIMD3(p.x >= H.x ? 1 : -1, -0.4, -0.3) }
                }
                if tied && simd_length(tie - p) < 0.02 { break }
                // the forehead stays clear (only a fringe comes down onto it): hair reaching the front hairline turns
                // to the side, over the temple (it came down across the brows and fell from there as a ledge)
                if !fringe && !style.combBack && p.z > H.z + 0.03 && p.y < hairlineY(abs(p.x - H.x)) - 0.006 && abs(p.x - H.x) < 0.07 {
                    want = SIMD3((p.x >= H.x ? 1 : -1) * 0.6, -0.45, -0.65)            // back and down along the temple
                }
                // tucked behind the ear: hair reaching the ear from above or in front goes back over its top and behind it
                if !tied, tucked(p.x), let e = ear(p.x - H.x >= 0 ? 1 : -1), p.z > e.c.z - e.r.z - 0.012, p.y < e.c.y + e.r.y + 0.02,
                   abs(p.x - H.x) > 0.045 {
                    want = SIMD3(0, p.y < e.c.y + e.r.y + 0.006 ? 0.45 : -0.15, -1)     // over the top of the ear, then behind
                }
                // each lock combs a little differently (a uniform comb read as a moulded shell from behind)
                want = simd_length(want) > 1e-5 ? simd_normalize(want) + jitter : want
                // follow the surface: tangent component only
                want -= d * simd_dot(want, d)
                if simd_length(want) < 1e-5 { want = SIMD3(0, -1, 0) - d * d.y }
                let dir = simd_normalize(want)
                lastDir = dir
                p = p + dir * step
                travelled += step
                // volume rises from the root, then the hair lies on the hair under it
                var v = off + (style.volume * 0.55 + lift * 0.02) * min(1, travelled / 0.05)
                if let sl = shortLen {
                    // short cuts: the volume is on top; down the back and sides the hair lies close (standing off there,
                    // locks ended in a ledge over the nape), and each lock settles back onto the head toward its tip
                    let k = min(1, max(0, (p.y - (H.y - 0.02)) / 0.09)), tip = min(1, travelled / max(0.01, sl))
                    v = off + (v - off) * (0.15 + 0.85 * k * k * (3 - 2 * k)) * (1 - 0.6 * tip * tip)
                }
                p = onHead(p, v)
                // short cuts: nothing hangs below the nape hairline (long top locks ran on down the back and hung over
                // the nape as a lip)
                if shortLen != nil && p.y < H.y - 0.047 + 0.016 * profile.napeHeight && pts.count > 1 { break }
                // short cuts end above and behind the ear (clipped round it), never draped over it as a wing
                if shortLen != nil, let e = ear(p.x - H.x >= 0 ? 1 : -1), abs(p.x - H.x) > 0.05 {
                    let dy = (p.y - e.c.y) / (e.r.y + 0.006), dz = (p.z - e.c.z) / (e.r.z + 0.004)
                    if dy * dy + dz * dz < 1 && pts.count > 1 { break }
                }
                keepOffEars(&p, 0.005 + v)
                pts.append(p)
                if fringe, p.y <= H.y + fringeEnd { onSkull = false; break }
                // left the skull: at the sides below the temples, at the back below the occiput
                if shortLen == nil && !tied && (d.y < -0.05 || (p.y < H.y + 0.06 && abs(p.x - C.x) > 0.06)) {
                    if tucked(p.x), let e = ear(p.x - H.x >= 0 ? 1 : -1), p.z > e.c.z - e.r.z - 0.01 { continue }
                    break
                }
            }
            // a curled fringe: each piece's end turns out from the forehead and up, a loose C (never down over the eyes)
            if fringe && style.fringeCurl > 0, pts.count > 2, let last = pts.last {
                kindNow = 10                       // curls cross each other by design (the knot check leaves them out)
                let nrm = simd_normalize(last - C)
                var t0 = simd_normalize(last - pts[pts.count - 2]); t0 -= nrm * simd_dot(t0, nrm)
                if simd_length(t0) > 1e-5 {
                    t0 = simd_normalize(t0)
                    // each curl turns out and to its own side (a row of identical curls read as a frill)
                    let sideDir = simd_normalize(simd_cross(nrm, t0))
                    let nrmC = simd_normalize(nrm + sideDir * rnd(-0.8, 0.8))
                    let rc = 0.007 * style.fringeCurl * rnd(0.6, 1.3), total = rnd(2.0, 3.6)
                    let centre = last + nrmC * rc
                    for k in 1...9 {
                        let th = total * Float(k) / 9
                        let q = centre - nrmC * (rc * cos(th)) + t0 * (rc * sin(th))
                        // never in front of the eyes (Joseph's rule): a curl tipping into the eye zone stops there
                        if q.z > H.z + 0.03 && abs(q.x - H.x) < 0.05 && q.y < H.y + 0.062 && q.y > H.y { break }
                        pts.append(q)
                    }
                }
            }
            if fringe || shortLen != nil { return pts }
            // 2. Falling: from the tie (ponytail) or from where the hair leaves the head
            var hemY = H.y - (style.hem + style.backExtra * min(1, max(0, (H.z - root.z) / 0.08))) * keep
            var dir = lastDir
            if style.bun {
                // coiled round the tie: a loose spiral standing off the head, each lock its own turn
                let axis = tieDir
                let u1 = simd_normalize(simd_cross(axis, SIMD3<Float>(1, 0, 0))), u2 = simd_cross(axis, u1)
                let a0 = rnd(0, .pi * 2), turns = rnd(0.9, 1.7) * lengthScale, r0 = rnd(0.02, 0.032) * style.bunSize
                let n = 36
                for k in 1...n {
                    let t = Float(k) / Float(n), ang = a0 + t * turns * 2 * .pi
                    let lift: Float = 0.008 + 0.03 * sin(t * Float.pi) * rnd(0.85, 1.1)
                    let ring: SIMD3<Float> = u1 * cos(ang) + u2 * sin(ang)
                    var q: SIMD3<Float> = tie + axis * lift + ring * (r0 * (1 - 0.45 * t))
                    keepOffHead(&q, 0.006)
                    pts.append(q)
                }
                if style.bunTail > 0, rnd(0, 1) < 0.45 {
                    // the end left out of a twisted bun: falls from the bun, a little to one side
                    var q = pts.last!, dd = simd_normalize(SIMD3<Float>(0.25, -1, -0.35))
                    let n2 = Int(style.bunTail * lengthScale / 0.01)
                    for _ in 0..<max(2, n2) { dd = simd_normalize(dd * 0.85 + SIMD3(0, -1, 0) * 0.15); q += dd * 0.01; pushOut(&q, 0.006); pts.append(q) }
                }
                return pts
            }
            if tied {
                p = tie + SIMD3(rnd(-0.012, 0.012), rnd(-0.008, 0.008), rnd(-0.006, 0.0))
                pts.append(p)
                dir = simd_normalize(SIMD3(0, -1, -0.25))
                hemY = style.halfUp != nil ? H.y - style.hem * keep : tie.y - style.tail * lengthScale * keep
            }
            _ = onSkull
            var fallen: Float = 0
            lastFallStart = pts.count - 1
            while p.y > hemY && pts.count < 500 {
                dir = simd_normalize(dir * 0.75 + SIMD3(0, -1, 0) * 0.25)
                // coily hair stands out from the head (volume) instead of hanging
                if lift > 0, !tied {
                    var o = p - SIMD3(H.x, p.y, H.z - 0.01); o.y = 0
                    if simd_length(o) > 1e-5 { dir = simd_normalize(dir + simd_normalize(o) * lift) }
                }
                // long hair falls in toward the body rather than straight out from the head
                // (only behind the face: pulling the front hair in toward the middle dragged it across the face)
                if !tied && p.y < H.y && p.z < H.z + 0.01 { let toAxis = SIMD3<Float>(H.x - p.x, 0, H.z - 0.01 - p.z); dir = simd_normalize(dir + toAxis * 0.6) }
                if !tied && p.z > H.z + 0.05 && p.y > H.y - 0.06 { dir.z -= 0.3; dir = simd_normalize(dir) }   // not over the face
                let before = p
                p += dir * fstep; fallen += fstep
                keepOffHead(&p, off + 0.004)
                pushOut(&p, off + 0.008)
                keepOffEars(&p, off + 0.006)
                clearFace(&p)
                // slide over what it met (shoulders, back): keep going the way it was pushed, instead of pushing into the
                // shoulder again every step (the ends crumpled there)
                // keep falling, split round the shoulder: hair in front of the shoulder line goes down the front, the rest
                // down the back (following the push sideways piled it into a shelf on the shoulders)
                let moved = p - before
                if simd_length(moved) > 1e-5 {
                    let split: Float = p.z > H.z - 0.02 ? 0.35 : -0.35
                    dir = simd_normalize(simd_normalize(moved) * 0.35 + SIMD3(0, -1, split) * 0.65)
                }
                pts.append(p)
            }
            // 3. Shape: waves / curls / crimp across the falling part, ends turned under or flipped
            let startFall = tied ? pts.count - Int(fallen / fstep) - 1 : max(1, pts.count - Int(fallen / fstep) - 1)
            guard pts.count - startFall > 3 else { return pts }
            let n0 = pts.count - startFall
            // the wave's timing follows position on the head, so neighbouring locks wave together in broad S-curves
            // (a random phase per lock read as overlapping scales)
            let phase = root.x * 26 + root.z * 17 + root.y * 9 + rnd(-1.1, 1.1)      // together, not in lockstep
            // this lock's own natural bends (Joseph's strand shapes), scaled to its falling length
            let shapeDev = strandShape({ rnd(0, 1) }, amount: style.natural * ((pat?.coily ?? false) ? 0.4 : 1))
            let fallLen = Float(n0) * fstep
            let perScale = rnd(0.85, 1.18)
            for k in 0..<n0 {
                let i = startFall + k
                let s = Float(k) * fstep, u = Float(k) / Float(max(1, n0 - 1))
                let tan = i + 1 < pts.count ? simd_normalize(pts[i + 1] - pts[i]) : simd_normalize(pts[i] - pts[i - 1])
                var out = pts[i] - SIMD3(H.x, pts[i].y, H.z - 0.01); out.y = 0
                out = simd_length(out) > 1e-5 ? simd_normalize(out) : SIMD3(0, 0, -1)
                var side = simd_cross(tan, out); side = simd_length(side) > 1e-5 ? simd_normalize(side) : SIMD3(1, 0, 0)
                var off3 = SIMD3<Float>(0, 0, 0)
                switch fall {
                case .straight: break
                case .waves(let a, let per):
                    let amp = a * min(1, u * 1.6 + 0.15)
                    off3 = side * amp * sin(phase + s / (per * perScale) * 2 * .pi) + out * amp * 0.5 * cos(phase + s / (per * perScale) * 2 * .pi)
                case .curls(let r, let per):
                    let ang = phase + s / per * 2 * .pi
                    off3 = (side * cos(ang) + out * sin(ang)) * r * min(1, 0.4 + u)
                case .crimp:
                    off3 = side * 0.006 * sin(phase + s / 0.025 * 2 * .pi) * min(1, u * 3)
                case .mermaid:
                    // mermaid waves (Joseph's fairy photos): fine, close waves from just below the roots to the ends,
                    // two rhythms together so they ripple unevenly like real crimped hair, not a ruled zigzag
                    let ramp = min(1, 0.25 + u * 3)
                    // (sized so a step turns ~50° at most at a crest: the knot rule cuts a lock that turns back on itself)
                    let w1 = phase + s / (0.046 * perScale) * 2 * .pi, w2 = phase * 1.7 + s / (0.071 * perScale) * 2 * .pi
                    // waving side to side only: adding an in-and-out part turned each lock into a helix (a twisted rope)
                    off3 = side * (0.0085 * ramp * (0.8 * sin(w1) + 0.3 * sin(w2))) + out * (0.0006 * ramp * sin(w1 * 0.5))
                }
                let jj = min(shapeDev.count - 1, Int(u * Float(shapeDev.count - 1)))
                off3 += (side * shapeDev[jj].x + out * shapeDev[jj].y) * fallLen
                // ends turn under (toward the body) or flip out
                if u > 0.8 { off3 += out * (-style.endTurn) * (u - 0.8) / 0.2 * 0.025 }
                pts[i] += off3
                keepOffEars(&pts[i], off + 0.005)
                clearFace(&pts[i])
            }
            return pts
        }

        // Strips along a curve
        var out = BuildMesh(positions: [], uvs: [], triangles: [], influences: [])
        var shades: [Float] = []
        var colors: [SIMD3<Float>] = []        // per-vertex hair colour (absolute; the app divides by the recipe's reference)
        let baseTone = profile.color?.base.first ?? SIMD3<Float>(1, 1, 1)
        var curMid = baseTone, curRoot: SIMD3<Float>? = nil, curTip: SIMD3<Float>? = nil, curRootLen: Float = 0.15
        func toneAt(_ tt: Float) -> SIMD3<Float> {
            var c = curMid
            if let t = curTip, tt > 0.55 { let k = min(1, (tt - 0.55) / 0.45); c = c + (t - c) * (k * k * (3 - 2 * k)) }
            if let r = curRoot, tt < curRootLen * 1.6 { let k = tt / (curRootLen * 1.6); c = r + (c - r) * (k * k * (3 - 2 * k)) }
            return c
        }          // per-vertex value: under-layers and roots darker (depth between locks)
        /// The first role/tile id the pack has (a pack without the baby-hair tile uses its flyaways)
        func pickFirst(_ roles: [String]) -> Card {
            for r in roles where cards.contains(where: { $0.role == r || $0.kind == r }) { return pick(r) }
            return pick(roles.last ?? "Flyaways")
        }
        func pick(_ role: String) -> Card {
            let pool = cards.filter { $0.role == role || $0.kind == role }
            let p = pool.isEmpty ? cards : pool
            return p[Int(rng.next() * Float(p.count)) % p.count]
        }
        // Knots (Joseph: "dont allow for a knot"): a piece of hair that turns back on itself (> ~75° between steps) or
        // bunches up (over 2.5 cm of its length, ends less than 40 % of that apart) stops just before it. Curls
        // bunch by design, so only the fold rule applies to them.
        var knotCuts: [String] = []
        var flow: [(SIMD3<Float>, SIMD3<Float>, UInt8)] = []
        let curly: Bool = { if case .curls = style.fall { return true }; return styleName.lowercased().contains("curl") || styleName.lowercased().contains("coil") }()
        func knotCut(_ pts: [SIMD3<Float>]) -> Int? {
            guard pts.count > 2 else { return nil }
            var len: [Float] = [0]
            for i in 1..<pts.count { len.append(len[i - 1] + simd_length(pts[i] - pts[i - 1])) }
            var lastDir: SIMD3<Float>? = nil
            var j = 0
            for i in 1..<pts.count {
                let d = pts[i] - pts[i - 1]
                if simd_length(d) > 0.0015 {
                    let dir = simd_normalize(d)
                    if let ld = lastDir, simd_dot(ld, dir) < 0.25 { return i - 1 }
                    lastDir = dir
                }
                if !curly {
                    while j < i && len[i] - len[j] > 0.025 { j += 1 }
                    if j > 0 { let a = j - 1, arc = len[i] - len[a]; if arc > 0.025 && simd_length(pts[i] - pts[a]) < 0.4 * arc { return max(a, 1) } }
                }
            }
            return nil
        }
        func noteKnot(_ p: SIMD3<Float>) {
            if knotCuts.count < 400 {
                let r = p - H
                knotCuts.append("\(Result.flowKinds[Int(kindNow)]) at x \(Int(r.x * 100)) y \(Int(r.y * 100)) z \(Int(r.z * 100)) cm")
            }
        }
        // Nothing stands up off the top of the head (Joseph's crown screenshots: thin pieces poking up): on top, every
        // piece stays within ~1.8 cm of the scalp, rising gently to that from the root. Buns, puffs and afros stand
        // up by design.
        let capTop = !style.bun && style.afro == 0 && style.tieY == nil
        func flattenTop(_ pts: inout [SIMD3<Float>]) {
            guard capTop, kindNow != 9 else { return }
            for i in pts.indices where pts[i].y > H.y + 0.08 {
                let d = simd_normalize(pts[i] - C), r = simd_length(pts[i] - C)
                let most = R(d) + min(0.018, 0.004 + 0.0035 * Float(i))
                if r > most { pts[i] = C + d * most }
            }
        }
        func noteFlow(_ pts: [SIMD3<Float>]) {
            for i in 1..<pts.count {
                let d = pts[i] - pts[i - 1]; let l = simd_length(d)
                if l > 1e-5 { flow.append(((pts[i] + pts[i - 1]) / 2, d / l, kindNow)) }
            }
        }
        func strip(_ pts: [SIMD3<Float>], width: Float, card: Card, tilt: Float, influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), shade: Float = 1, taper: Float = 0.55, rootWidth: Float = 0.25) {
            guard pts.count > 1 else { return }
            // fewer points where the strip runs straight (real-time budget): keep one every ~1 cm, or sooner where it
            // bends more than ~10°; the ends always stay
            var pts = pts
            if pts.count > 4 {
                var kept = [pts[0]]; var lastDir = simd_normalize(pts[1] - pts[0] + SIMD3(0, 1e-7, 0)); var run: Float = 0
                for i in 1..<(pts.count - 1) {
                    run += simd_length(pts[i] - pts[i - 1])
                    let d = pts[i + 1] - pts[i]
                    let dir = simd_length(d) > 1e-7 ? simd_normalize(d) : lastDir
                    if run >= 0.01 || simd_dot(dir, lastDir) < 0.985 { kept.append(pts[i]); lastDir = dir; run = 0 }
                }
                kept.append(pts[pts.count - 1])
                pts = kept
            }
            flattenTop(&pts)
            if let k = knotCut(pts) { noteKnot(pts[k]); pts = Array(pts.prefix(k + 1)) }
            guard pts.count > 1 else { return }
            noteFlow(pts)
            var len: [Float] = [0]
            for i in 1..<pts.count { len.append(len[i - 1] + simd_length(pts[i] - pts[i - 1])) }
            let total = max(1e-4, len.last!)
            let base = UInt32(out.positions.count)
            for (i, q) in pts.enumerated() {
                let tt = len[i] / total
                let tan = i + 1 < pts.count ? pts[i + 1] - q : q - pts[i - 1]
                let tn = simd_length(tan) > 1e-6 ? simd_normalize(tan) : SIMD3(0, -1, 0)
                var outward = q - C; if q.y < H.y { outward = q - SIMD3(H.x, q.y, H.z - 0.01) }
                outward = simd_length(outward) > 1e-6 ? simd_normalize(outward) : SIMD3(0, 0, -1)
                var side = simd_cross(outward, tn); side = simd_length(side) > 1e-6 ? simd_normalize(side) : SIMD3(1, 0, 0)
                if tilt != 0 { side = simd_normalize(side * cos(tilt) + outward * sin(tilt)) }
                let w = width * wCal * min(1, rootWidth + (1 - rootWidth) * tt / 0.15) * (1 - taper * tt * tt) / 2
                out.positions.append(q - side * w); out.positions.append(q + side * w)
                // map the tile along the strip's real length (a short strip uses the root part of the tile)
                // the whole tile along every strip: its tips taper at the strip's end (short strips cut off at the
                // dense root part of a tile ended in hard bars — the fringe and the short crop's comb-like edge)
                let vImg = card.v + card.h * (len[i] / total)
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(influence); out.influences.append(influence)
                // darker at the root (shadowed by the hair over it), full colour from a fifth of the way down
                let s = shade * (0.88 + 0.12 * min(1, tt / 0.2))
                shades.append(s); shades.append(s)
                let col = toneAt(tt); colors.append(col); colors.append(col)
            }
            for i in 0..<UInt32(pts.count - 1) { let a = base + i * 2; out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2] }
        }

        func ribbon(_ pts: [SIMD3<Float>], sides: [SIMD3<Float>], widths: [Float], card: Card, influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), shade: Float) {
            guard pts.count > 1 else { return }
            var pts = pts
            flattenTop(&pts)
            if let k = knotCut(pts) { noteKnot(pts[k]); pts = Array(pts.prefix(k + 1)) }
            guard pts.count > 1 else { return }
            noteFlow(pts)
            var len: [Float] = [0]
            for i in 1..<pts.count { len.append(len[i - 1] + simd_length(pts[i] - pts[i - 1])) }
            let total = max(1e-4, len.last!)
            let base = UInt32(out.positions.count)
            for (i, q) in pts.enumerated() {
                let tt = len[i] / total
                let tan = i + 1 < pts.count ? pts[i + 1] - q : q - pts[i - 1]
                let tn = simd_length(tan) > 1e-6 ? simd_normalize(tan) : SIMD3(0, -1, 0)
                var sd = sides[i] - tn * simd_dot(sides[i], tn)
                sd = simd_length(sd) > 1e-6 ? simd_normalize(sd) : simd_normalize(simd_cross(simd_normalize(q - C), tn) + SIMD3(0, 1e-6, 0))
                // a soft start at the root and a taper to the tip
                let w = widths[i] * wCal * min(1, 0.35 + 0.65 * tt / 0.12) * (1 - 0.55 * tt * tt) * min(1, 0.12 + 0.88 * (1 - tt) / 0.15) / 2
                out.positions.append(q - sd * w); out.positions.append(q + sd * w)
                let vImg = card.v + card.h * tt
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(influence); out.influences.append(influence)
                let sh = shade * (0.88 + 0.12 * min(1, tt / 0.2))
                shades.append(sh); shades.append(sh)
                let col = toneAt(tt); colors.append(col); colors.append(col)
            }
            for i in 0..<UInt32(pts.count - 1) { let a = base + i * 2; out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2] }
        }

        // Roots in rows from the nape up (lower rows lie under the higher ones). Many narrow strips (the Schell
        // Games demo, the video-game references): wide ones read as a moulded sheet from the back and sides.
        let detail = max(0.2, detailFactor)      // the app lowers it to stay inside the Mac's budget
        let isShort = style.shortTop != nil
        let spacing: Float = (isShort ? 0.009 : 0.0115) / detail.squareRoot() * (180 / max(50, profile.density)).squareRoot()
        let wScale: Float = isShort ? 0.42 : 0.72
        // Roots spread evenly over the head (golden-angle spiral of directions from the cranium centre), kept where the
        // smooth hairline rule says hair grows. Roots taken from the head mesh's own points followed its triangles,
        // and the hairline came out in steps and notches.
        var roots: [(SIMD3<Float>, Int)] = []
        let nDirs = Int(0.14 / (spacing * spacing))
        let golden = Float.pi * (3 - Float(5).squareRoot())
        let scalpPos = scalpPts.map { body.positions[$0] }
        for k in 0..<nDirs {
            let y = 1 - 2 * (Float(k) + 0.5) / Float(nDirs), rr = (1 - y * y).squareRoot(), a = golden * Float(k)
            let d = SIMD3<Float>(rr * cos(a), y, rr * sin(a))
            let q = C + d * R(d)
            guard onScalp(q) else { continue }
            if let d = partDist(q), d < 0.0015 { continue }     // the part line itself: a thin line
            // skin binding from the nearest scalp point
            var best = 0; var bd: Float = .greatestFiniteMagnitude
            for (j, sp) in scalpPos.enumerated() { let dd = simd_length_squared(sp - q); if dd < bd { bd = dd; best = j } }
            guard bd < 0.03 * 0.03 else { continue }
            roots.append((q, scalpPts[best]))
        }
        // Both sides of the part lined with roots every 4 mm, 3 mm from the line: the spiral's ~1 cm spacing left
        // gaps there, and the part read as a wide bald strip (Joseph: "bald patches on the middle of the head")
        if let px = partLineX {
            var z = H.z + 0.11
            while z > H.z - 0.05 {
                for sx: Float in [-1, 1] {
                    // the head point straight below (x, z): project, then correct x and z a few times
                    let want = SIMD2<Float>(px + sx * 0.0015, z)
                    var probe = SIMD3<Float>(want.x, C.y + 0.1, want.y)
                    var q = onHead(probe, 0)
                    for _ in 0..<4 { probe.x += want.x - q.x; probe.z += want.y - q.z; q = onHead(probe, 0) }
                    guard onScalp(q), q.y > H.y + 0.1 else { continue }
                    var best = 0; var bd: Float = .greatestFiniteMagnitude
                    for (j, sp) in scalpPos.enumerated() { let dd = simd_length_squared(sp - q); if dd < bd { bd = dd; best = j } }
                    if bd < 0.03 * 0.03 { roots.append((q, scalpPts[best])) }
                }
                z -= 0.004
            }
        }
        roots.sort { $0.0.y < $1.0.y }
        let yLo = roots.first?.0.y ?? H.y, yHi = roots.last?.0.y ?? H.y + 0.18
        // Locks: neighbouring roots gather toward one guide as they fall, so the hair parts into locks with
        // darker gaps between them (all round the head, not only at the front)
        var clumpGuide: [SIMD3<Int32>: ([SIMD3<Float>], Int)] = [:]
        let clumpCell: Float = isShort ? 0.03 : 0.034
        /// Every style (hand-made or converted): below the chin a lock stays on the side of the neck it reached the chin
        /// on — it hangs over the shoulder or down the chest, never across the throat (the hair inspection found it on
        /// eight hand-made styles).
        func offThroat(_ g0: [SIMD3<Float>]) -> [SIMD3<Float>] {
            // and never in front of the eyes: a lock that would cross them stops just before (Tucked Lob)
            var g = g0
            if let k = g.indices.dropFirst(2).first(where: { g[$0].z > H.z + 0.03 && abs(g[$0].x - H.x) < 0.047 && g[$0].y > H.y + 0.003 && g[$0].y < H.y + 0.058 }) {
                g = Array(g.prefix(k))
            }
            var side: Float? = nil
            return g.map { p0 in
                var p = p0
                if side == nil && p.y < H.y - 0.05 { side = p.x >= H.x ? 1 : -1 }
                if let side, p.y < H.y - 0.07, p.z > H.z - 0.03, (p.x - H.x) * side < 0.07 { p.x = H.x + side * 0.07 }
                return p
            }
        }
        func clumped(_ g: [SIMD3<Float>], fallStart: Int, root: SIMD3<Float>) -> [SIMD3<Float>] {
            // converted strand styles carry their own natural locks; pulling neighbours together here crossed locks
            // from either side of the centre line under the chin (the X across the throat in Joseph's screenshots)
            guard !isShort, !style.braids, strandCurves.isEmpty else { return g }
            let k = SIMD3<Int32>(Int32((root.x / clumpCell).rounded()), Int32((root.y / clumpCell).rounded()), Int32((root.z / clumpCell).rounded()))
            guard let cg = clumpGuide[k] else { clumpGuide[k] = (g, fallStart); return g }
            let guide = cg.0, gStart = cg.1
            var r = g
            let n = g.count - fallStart
            guard n > 2 else { return g }
            for i in fallStart..<g.count {
                let u = Float(i - fallStart) / Float(n - 1)
                let j = min(guide.count - 1, gStart + (i - fallStart))
                let w: Float = 0.6 * pow(u, 1.3)
                r[i] = g[i] * (1 - w) + guide[j] * w
                clearFace(&r[i])
            }
            return r
        }
        // A root is on the hairline when the scalp ends within ~1.2 cm of it (forehead, temples, around the ears, nape)
        /// Direction out across the hairline (toward bare skin), zero inside the scalp.
        func hairlineOut(_ q: SIMD3<Float>) -> SIMD3<Float> {
            var o = SIMD3<Float>.zero
            for e in [SIMD3<Float>(0.012, 0, 0), SIMD3(-0.012, 0, 0), SIMD3(0, -0.012, 0), SIMD3(0, 0.012, 0), SIMD3(0, 0, 0.012), SIMD3(0, 0, -0.012)] where !onScalp(q + e) { o += e }
            return simd_length(o) > 1e-6 ? simd_normalize(o) : .zero
        }
        func onHairline(_ q: SIMD3<Float>) -> Bool {
            for o in [SIMD3<Float>(0.012, 0, 0), SIMD3(-0.012, 0, 0), SIMD3(0, -0.012, 0), SIMD3(0, 0, 0.012), SIMD3(0, 0, -0.012)] {
                if !onScalp(q + o) { return true }
            }
            return false
        }
        // Layered the way game hair is built (Blacksteinn, "Creating hair for a game character step by step"):
        //   1 base: wide strips with the densest texture, close to the head, covering the scalp from every angle;
        //   2 second layer: narrower locks over it, breaking up the outline and adding volume;
        //   3 third layer: sparse tufts lifted a little off the shape, with visible separation;
        //   4 strays: a few loose hairs, the sparsest texture;
        //   + hairline: short, fine, flat strands softening the edge at the forehead, the sides and the neck.
        // each lock's colour from the recipe: a base tone, sometimes a highlight (by placement) or a grey strand,
        // with the recipe's root shade and tips along it
        func setTone(_ q: SIMD3<Float>) {
            guard let cr = profile.color, !cr.base.isEmpty else { return }
            curMid = cr.base[Int(rng.next() * Float(cr.base.count)) % cr.base.count]
            if let h = cr.highlight {
                let placed: Bool
                switch cr.highlightPlace {
                case .all: placed = true
                case .top: placed = q.y > H.y + 0.1
                case .halo: placed = q.z > H.z + 0.01 && q.y > H.y
                }
                if placed && rng.next() < cr.highlightShare { curMid = h }
            }
            if cr.grey > 0 && rng.next() < cr.grey { curMid = ColorRecipe.greyTone }
            curRoot = cr.rootPalette.isEmpty ? cr.root : cr.rootPalette[Int(rng.next() * Float(cr.rootPalette.count)) % cr.rootPalette.count]
            curTip = cr.tipPalette.isEmpty ? cr.tips : cr.tipPalette[Int(rng.next() * Float(cr.tipPalette.count)) % cr.tipPalette.count]
            curRootLen = cr.rootLength
        }
        let undercutTop = H.y - 0.045 + 0.016 * profile.napeHeight + 0.05 * profile.napeUndercut
        func inUndercut(_ q: SIMD3<Float>) -> Bool { profile.napeUndercut > 0 && q.z < H.z - 0.03 && q.y < undercutTop }
        // MARK: Short cuts — locks built from cards (docs/hair-cards-reference.md: Giovannini, Hansen, the short men's
        // hair breakdowns Joseph shared). Each lock is 2–3 cards along one guide: a flat BASE card on the scalp, then a
        // tent of two BREAKUP cards (a Λ in cross-section, each card running from a ridge down to the hair under it, so
        // no card edge stands off as a blade), then a smaller, sparser second breakup tent, and soft TRANSITION cards at
        // the hairline and nape. A tile's root end is dense and cut; the short cards use only a tile's tapered tip end, so
        // the nape ends in soft tips and the front hairline starts sparse (the tip end turned to face the hairline).
        let useShortLocks = isShort && style.afro == 0 && style.undercut == 0
        /// The same clean-up strip() does: fewer points on straight runs, nothing standing up off the top, no knots.
        func lockPath(_ g: [SIMD3<Float>]) -> [SIMD3<Float>]? {
            guard g.count > 1 else { return nil }
            var pts = g
            if pts.count > 4 {
                var kept = [pts[0]]; var lastDir = simd_normalize(pts[1] - pts[0] + SIMD3(0, 1e-7, 0)); var run: Float = 0
                for i in 1..<(pts.count - 1) {
                    run += simd_length(pts[i] - pts[i - 1])
                    let d = pts[i + 1] - pts[i]
                    let dir = simd_length(d) > 1e-7 ? simd_normalize(d) : lastDir
                    if run >= 0.006 || simd_dot(dir, lastDir) < 0.985 { kept.append(pts[i]); lastDir = dir; run = 0 }
                }
                kept.append(pts[pts.count - 1]); pts = kept
            }
            flattenTop(&pts)
            if let k = knotCut(pts) { noteKnot(pts[k]); pts = Array(pts.prefix(k + 1)) }
            // a short back ends at the nape line: a lock rooted on it (the head's own nape height can put scalp roots
            // there) hung straight down the neck as a long dark rod — cut where the path crosses the line
            let napeLine = H.y - 0.05 + 0.016 * profile.napeHeight
            if pts[0].y < napeLine - 0.006 { return nil }
            if let k = pts.firstIndex(where: { $0.y < napeLine - 0.006 && $0.z < H.z }) {
                let a = pts[k - 1], b = pts[k], f = (a.y - (napeLine - 0.006)) / max(1e-6, a.y - b.y)
                pts = Array(pts.prefix(k)) + [a + (b - a) * min(1, max(0, f))]
            }
            guard pts.count > 1 else { return nil }
            noteFlow(pts)
            return pts
        }
        /// One card between two edges (left/right point per path point). v runs over [v0, v1] of the tile (root → tip);
        /// flipped: the tile's tip end at the card's root.
        func cardQuad(_ L: [SIMD3<Float>], _ Rt: [SIMD3<Float>], card: Card, v0: Float, v1: Float, flip: Bool = false,
                      influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), shade: Float) {
            let base = UInt32(out.positions.count)
            let n = L.count
            for i in 0..<n {
                let tt = Float(i) / Float(max(1, n - 1))
                let f = flip ? 1 - tt : tt
                let vImg = card.v + card.h * (v0 + (v1 - v0) * f)
                out.positions.append(L[i]); out.positions.append(Rt[i])
                out.uvs += [card.u, 1 - vImg, card.u + card.w, 1 - vImg]
                out.influences.append(influence); out.influences.append(influence)
                // roots darker (shadowed by the hair over them), full colour a third of the way down
                let s = shade * (0.88 + 0.12 * min(1, tt / 0.2))
                shades.append(s); shades.append(s)
                let col = toneAt(tt); colors.append(col); colors.append(col)
            }
            for i in 0..<UInt32(n - 1) { let a = base + i * 2; out.triangles += [a, a + 1, a + 2, a + 1, a + 3, a + 2] }
        }
        /// Surface frame along a path: outward (off the head) and across (side) at each point.
        func frames(_ pts: [SIMD3<Float>]) -> [(out: SIMD3<Float>, side: SIMD3<Float>, t: Float)] {
            var len: [Float] = [0]
            for i in 1..<pts.count { len.append(len[i - 1] + simd_length(pts[i] - pts[i - 1])) }
            let total = max(1e-4, len.last!)
            return pts.indices.map { i in
                let q = pts[i]
                let tan = i + 1 < pts.count ? pts[i + 1] - q : q - pts[i - 1]
                let tn = simd_length(tan) > 1e-6 ? simd_normalize(tan) : SIMD3(0, -1, 0)
                var o = q - C; if q.y < H.y { o = q - SIMD3(H.x, q.y, H.z - 0.01) }
                o = simd_length(o) > 1e-6 ? simd_normalize(o) : SIMD3(0, 0, -1)
                o = simd_normalize(o - tn * simd_dot(o, tn))
                var sd = simd_cross(o, tn); sd = simd_length(sd) > 1e-6 ? simd_normalize(sd) : SIMD3(1, 0, 0)
                return (o, sd, len[i] / total)
            }
        }
        /// Flat card lying on the surface. Full width at the root (a pointed root drew the sawtooth hairline).
        func flatCard(_ pts: [SIMD3<Float>], width: Float, card: Card, v0: Float = 0, v1: Float = 1, flip: Bool = false, taper: Float = 0.5,
                      rootWidth: Float = 1, influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), shade: Float) {
            let fr = frames(pts)
            var L: [SIMD3<Float>] = [], Rt: [SIMD3<Float>] = []
            for (i, q) in pts.enumerated() {
                let w = width * wCal * min(1, rootWidth + (1 - rootWidth) * fr[i].t / 0.2) * (1 - taper * fr[i].t * fr[i].t) / 2
                L.append(q - fr[i].side * w); Rt.append(q + fr[i].side * w)
            }
            cardQuad(L, Rt, card: card, v0: v0, v1: v1, flip: flip, influence: influence, shade: shade)
        }
        /// Tent of two cards: a ridge `height` above the path, each card running down to a foot on the hair beside it.
        /// The ridge settles back onto the hair toward the tip, so the lock ends lying down.
        func tentLock(_ pts: [SIMD3<Float>], width: Float, height: Float, card: Card, card2: Card, taper: Float = 0.6,
                      influence: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), shade: Float) {
            let fr = frames(pts)
            var ridge: [SIMD3<Float>] = [], fl: [SIMD3<Float>] = [], fr2: [SIMD3<Float>] = []
            for (i, q) in pts.enumerated() {
                let t = fr[i].t
                let w = width * wCal * min(1, 0.55 + 0.45 * t / 0.2) * (1 - taper * t * t) / 2
                let h = height * min(1, t / 0.15 + 0.3) * (1 - t * t)
                ridge.append(q + fr[i].out * h)
                fl.append(q - fr[i].side * w); fr2.append(q + fr[i].side * w)
            }
            cardQuad(fl, ridge, card: card, v0: 0, v1: 1, influence: influence, shade: shade * 0.97)
            cardQuad(ridge, fr2, card: card2, v0: 0, v1: 1, influence: influence, shade: shade)
        }
        func shortLock(_ q: SIMD3<Float>, _ g: [SIMD3<Float>], off: Float, ls: Float, jit: SIMD3<Float>,
                       inf: (bones: SIMD4<UInt32>, weights: SIMD4<Float>), value: Float, atEdge: Bool, nearPart: Bool) {
            guard let path = lockPath(g) else { return }
            let nape = q.y < H.y + 0.01 && q.z < H.z - 0.02
            let side = !nape && q.y < H.y + 0.07
            // short sides and nape: finer, flatter locks (tapered back and sides); the top carries the volume
            let zone: Float = nape ? 0.55 : (side ? 0.75 : 1)
            let tidyEdge = atEdge
            // locks ending low on the back and sides: little taper, so the edge is the tile's own soft tips (sharply
            // tapered cards all ending on the nape line read as a row of spikes)
            let lowEnd = (path.last.map { $0.y < H.y + 0.005 } ?? false)
            let tipTaper: Float = lowEnd ? 0.25 : 1
            // BASE: the opaque layer, lying on the scalp; at the hairline it starts sparse (transition below)
            // (not on a lock cut short at the ear or the nape line: a card only a few millimetres long showed the tile's
            // dense middle as a dark opaque chip; and only the base tile with tapered tips, never the solid scalp fill)
            var pathLen: Float = 0
            for i in 1..<path.count { pathLen += simd_length(path[i] - path[i - 1]) }
            if !tidyEdge && pathLen > 0.012 {
                flatCard(path, width: rnd(0.016, 0.021) * zone, card: pickFirst(["dense_taper", "Base Layer"]), taper: 0.8 * tipTaper, rootWidth: 0.55,
                         influence: inf, shade: value * 0.95)
            } else if !tidyEdge && pathLen > 0.004 {
                // very short locks (a close crop's nape): a wide card in the sparse tile instead, overlapping its
                // neighbours, so the clipped hair reads as an even fuzz (without it each lock was a lone dash on the skin)
                flatCard(path, width: rnd(0.018, 0.024) * max(zone, 0.8), card: pickFirst(["Tertiary Layer", "Secondary Layer"]), taper: 0.3, rootWidth: 0.9,
                         influence: inf, shade: value)
            }
            // BREAKUP 1: a tent lock over the base
            // (not on the hairline itself: each lock's dense root showed there as a separate dark wedge — a comb; the
            // hairline is the transition cards' fine strands)
            if pathLen > 0.008 && !tidyEdge && rng.next() < 0.92 {
                let lift = path.map { $0 + simd_normalize($0 - C) * 0.0012 }
                tentLock(lift, width: rnd(0.010, 0.014) * zone, height: rnd(0.0018, 0.003) * zone, card: pick("Primary Layer"), card2: pick("Primary Layer"),
                         taper: 0.6 * tipTaper, influence: inf, shade: value)
            }
            // BREAKUP 2: smaller, sparser locks combed a little differently, breaking up the surface of the first
            if !tidyEdge && rng.next() < 0.55 * zone {
                let q2 = q + SIMD3(rnd(-0.004, 0.004), rnd(-0.002, 0.002), rnd(-0.004, 0.004))
                let g2 = guideCurve(q2, off: off + 0.0022, lengthScale: ls * rnd(0.8, 0.98), jitter: jit * 1.35)
                if let p2 = lockPath(g2) {
                    tentLock(p2, width: rnd(0.006, 0.009) * zone, height: rnd(0.0012, 0.002) * zone, card: pick("Secondary Layer"), card2: pick("Tertiary Layer"),
                             influence: inf, shade: min(1.06, value * 1.04))
                }
            }
            // FLYAWAY layer: a few fine, lighter strands lying over the top (the lighter, broken surface in the references;
            // without it the hair read as one dark mass). They lie on the hair, never lifted off it.
            if !tidyEdge && !nape && rng.next() < 0.6 * zone {
                let j = SIMD3<Float>(rnd(-0.004, 0.004), rnd(-0.002, 0.002), rnd(-0.004, 0.004))
                let pf = path.enumerated().map { i, p -> SIMD3<Float> in
                    let u = Float(i) / Float(max(1, path.count - 1))
                    return p + j * u + simd_normalize(p - C) * (0.0024 + 0.001 * u)
                }
                flatCard(pf, width: rnd(0.0035, 0.006), card: pick("Flyaways"), taper: 0.3, influence: inf, shade: value * rnd(0.95, 1.12))
            }
            // TRANSITION: at the hairline and nape, sparse cards so the edge is soft. Nape: a tile's soft tip end (the tips
            // hang over the edge). Front and sides: the single-strand tiles (a dense tile cut short ended in hard teeth).
            if tidyEdge || nape {
                for _ in 0..<(nape ? 2 : 2) {
                    let j = SIMD3<Float>(rnd(-0.003, 0.003), rnd(-0.002, 0.002), rnd(-0.003, 0.003))
                    let pts = path.enumerated().map { i, p -> SIMD3<Float> in
                        let u = Float(i) / Float(max(1, path.count - 1))
                        return p + j * u + simd_normalize(p - C) * 0.0006
                    }
                    if nape {
                        // only over a lock's base, as its soft hanging tips: on an edge lock behind the ear (no base) each
                        // card lay alone on the neck as a grey-edged dash
                        if tidyEdge || pathLen <= 0.012 { continue }
                        flatCard(pts, width: rnd(0.007, 0.011), card: pick("Tertiary Layer"), v0: 0.55, v1: 1, taper: 0.2,
                                 influence: inf, shade: value * rnd(0.95, 1.03))
                    } else {
                        flatCard(pts, width: rnd(0.004, 0.007), card: pick("Flyaways"), taper: 0.3, influence: inf, shade: value * rnd(0.95, 1.05))
                    }
                }
                // the hairline's middle density: one sparse tuft card per edge lock (fine strands alone left bare skin
                // between them, and the dense locks behind started abruptly as a row of dark wedges)
                if !nape && pathLen > 0.008 {
                    flatCard(path.map { $0 + simd_normalize($0 - C) * 0.0004 }, width: rnd(0.011, 0.015), card: pick("Tertiary Layer"), taper: 0.5,
                             rootWidth: 0.7, influence: inf, shade: value * 0.97)
                }
            }
        }

        kindNow = 0
        for (q, vi) in roots {
            kindNow = 0
            setTone(q)
            // nape undercut (Joseph's reference): clipped short below a clean line, fading toward the bottom
            if inUndercut(q) {
                let fade = max(0, min(1, (q.y - (H.y - 0.06)) / max(0.01, undercutTop - (H.y - 0.06))))
                // fine clipped stubble: many thin short hairs in the sparse edge tile, thinning out toward the bottom
                // (3 wide strips of the dense base tile per root read as rows of dark dashes down the neck)
                for _ in 0..<6 where rng.next() < 0.35 + 0.65 * fade {
                    var p = onHead(q + SIMD3(rnd(-0.005, 0.005), rnd(-0.005, 0.005), rnd(-0.003, 0.003)), 0.0004)
                    var pts = [p]
                    let dir = simd_normalize(SIMD3<Float>(rnd(-0.3, 0.3), -1, -0.15))
                    for _ in 0..<2 { p = onHead(p + dir * (0.0015 + 0.0015 * fade), 0.0005); pts.append(p) }
                    strip(pts, width: rnd(0.0012, 0.0025) * (0.6 + 0.4 * fade), card: pickFirst(["Edge", "Flyaways"]), tilt: 0,
                          influence: body.influences[vi], shade: 0.9 + 0.15 * (1 - fade), taper: 0.6, rootWidth: 1)
                }
                continue
            }
            let layer = (q.y - yLo) / max(0.01, yHi - yLo)            // 0 nape … 1 crown
            // hair lies a few millimetres deep (it stood 1.5 cm+ off the head: slabs and a ledge over the forehead);
            // closest to the skin at the hairline and beside the part
            let atEdge = onHairline(q)
            // beside the part the hair starts right at the scalp and builds out gradually away from it
            let partRamp: Float = { guard let d = partDist(q) else { return 1 }; let t = min(1, d / 0.025); return 0.15 + 0.85 * t * t * (3 - 2 * t) }()
            let off = (0.0008 + 0.0022 * layer) * (style.sleek ? 0.35 : 1) * (atEdge ? 0.4 : 1) * partRamp
            let inf = body.influences[vi]
            // soft depth: lower rows and the base a little darker (low contrast — hard dark/light jumps look fake)
            let depth: Float = 0.92 + 0.12 * min(1, layer * 1.3)
            let value = depth * rnd(0.94, 1.04)
            // direction variation as a smooth flow across the head (neighbouring locks bend together; a random turn per
            // lock read as separate chunks), plus a little per-lock variation for messy styles only
            let jAmp: Float = isShort || style.combBack ? max(0.2, style.jitter * 0.7) : style.jitter * 0.6
            let flow = SIMD3<Float>(sin(q.y * 31 + q.x * 17 + 1.3) + 0.5 * sin(q.z * 43 - q.x * 29),
                                    0.5 * sin(q.x * 37 + q.z * 19),
                                    sin(q.z * 27 + q.y * 23 + 0.7) + 0.5 * sin(q.x * 41 + q.y * 13))
            let messy = style.jitter > 0.15
            // short cuts: back and sides combed tidy (the references: tapered close round the ears and nape); the style's
            // own messiness is on top
            // (and the hairline: messy hairline locks turned down onto the forehead as a row of dark teeth)
            let tidy: Float = useShortLocks && (q.y < H.y + 0.07 || onHairline(q)) ? (onHairline(q) ? 0.25 : 0.35) : 1
            let jRand = SIMD3<Float>(rnd(-1, 1), rnd(-1, 1), rnd(-1, 1))
            let jRandAmp: Float = messy ? jAmp * 0.5 : jAmp * 0.12
            let jit: SIMD3<Float> = (flow * (jAmp * 0.6) + jRand * jRandAmp) * tidy
            let ls = isShort ? rnd(0.88, 1.05) : rnd(0.86, 1.04)
            let g0 = strandCurves.isEmpty ? guideCurve(q, off: off, lengthScale: ls, jitter: jit) : strandCurve(q, off: off, lengthScale: ls)
            let g = offThroat(clumped(g0, fallStart: lastFallStart, root: q))
            // the hairline thins out: roots in the last ~1.2 cm get narrow, sparser strips (skin shows between them)
            // near the part the hair is finer and sparser too (roots and scalp show), like the hairline
            let nearPart = (partDist(q) ?? 1) < 0.012
            let edge = onHairline(q) || nearPart
            let edgeW: Float = onHairline(q) ? 0.45 : 1
            // Converted styles with cards: the hair itself comes from the strand bundles (below); here only the part and
            // hairline details grow from the roots — and the full layers where no card grows nearby (the strand head's
            // hairline sits a little differently: bare spots at the temples otherwise)
            if useShortLocks && placedCards.isEmpty {
                shortLock(q, g, off: off, ls: ls, jit: jit, inf: inf, value: value, atEdge: onHairline(q), nearPart: nearPart)
            } else if placedCards.isEmpty || !cardRootGrid.covers(q) {
            // 1 base: wide, dense, full to the ends. Each strip at its own depth and with a slight twist down its length,
            // so neighbouring strips overlap like real layers: side by side in one plane they read as a few big flat
            // panels from behind and at an angle (Joseph: "good straight on, a little off in other angles")
            let depthJitter = rnd(0, 0.0035), twist = rnd(-0.18, 0.18)
            let gBase = g.enumerated().map { i, p -> SIMD3<Float> in
                let u = Float(i) / Float(max(1, g.count - 1))
                return p + simd_normalize(p - C) * (depthJitter * u)
            }
            // Hair pulled back off the face (buns, ties, sleek): at the hairline a dense card narrow at the root and
            // widening behind it read as a ring of dark spikes pointing at the forehead and temples; there a sparser
            // tile, even in width, so the strands pull back from a soft edge
            let pulledEdge = onHairline(q) && (style.bun || style.sleek || style.backTie || style.tieY != nil)
            let baseCard = pulledEdge ? pickFirst(["Tertiary Layer", "Secondary Layer"])
                : pick(isShort ? "Base Layer" : style.tiles.base == "Primary Layer" ? "Base Layer" : style.tiles.base)
            strip(gBase, width: rnd(0.022, 0.028) * (isShort ? 0.5 : 1) * edgeW, card: baseCard,
                  tilt: isShort ? 0 : twist, influence: inf, shade: value * (pulledEdge ? 1 : 0.95) * rnd(0.94, 1.04), taper: isShort ? 0.6 : 0.5,
                  // fuller at the root on top of the head, where you look straight down at the roots (Joseph: thin crown)
                  rootWidth: nearPart ? 0.85 : pulledEdge ? 0.8 : (q.y > H.y + 0.08 && !onHairline(q) ? 0.6 : 0.25))
            // 2 second layer: two locks leaning over the base
            // (not at a pulled-back hairline: these dense tapered locks were the dark teeth round a bun's face — a
            // medium tile there brought them back)
            if !pulledEdge && rng.next() < (onHairline(q) ? 0.35 : 0.8) {
                let g2 = g.map { $0 + simd_normalize($0 - C) * 0.001 }
                let lean: Float = messy ? 0.3 : 0.12          // lying with the hair (cards at an angle caught light as sections)
                let lockCard = pulledEdge ? pickFirst(["Secondary Layer", "Tertiary Layer"]) : pick(isShort ? "Primary Layer" : style.tiles.lock)
                let lockTaper: Float = pulledEdge ? 0.3 : 0.6
                strip(g2, width: rnd(0.01, 0.014) * (isShort ? 0.7 : 1), card: lockCard, tilt: lean, influence: inf,
                      shade: value, taper: lockTaper)
                strip(g2, width: rnd(0.01, 0.014) * (isShort ? 0.7 : 1), card: lockCard, tilt: -lean, influence: inf,
                      shade: value, taper: lockTaper)
            }
            // 3 third layer: sparse tufts a little off the shape
            if !edge && rng.next() < 0.3 {
                let q3 = q + SIMD3(rnd(-0.005, 0.005), 0, rnd(-0.005, 0.005))
            let g3 = strandCurves.isEmpty ? guideCurve(q3, off: off + 0.0025, lengthScale: ls * rnd(0.85, 1.0), jitter: jit * 1.3)
                : strandCurve(q3, off: off + 0.0025, lengthScale: ls * rnd(0.85, 1.0))
                strip(offThroat(clumped(g3, fallStart: lastFallStart, root: q)), width: rnd(0.006, 0.009) * (isShort ? 0.75 : 1), card: pick(style.tiles.top), tilt: 0,
                      influence: inf, shade: min(1.05, value * 1.05), taper: 0.8)
            }
            // fine top layer: thin strand cards over everything, each a few millimetres off its neighbours, so the
            // surface reads as many fine hairs instead of wide strips (Joseph: "much finer thinner hairs")
            if !isShort || style.shortTop.map({ $0 > 0.03 }) == true {
                let nFine = detail >= 1.3 ? 2 : 1
                for _ in 0..<nFine {
                    let j = SIMD3<Float>(rnd(-0.004, 0.004), rnd(-0.002, 0.002), rnd(-0.004, 0.004))
                    let gf = g.enumerated().map { i, p -> SIMD3<Float> in
                        let u = Float(i) / Float(max(1, g.count - 1))
                        return p + j * u + simd_normalize(p - C) * (0.0015 + 0.0015 * u)
                    }
                    strip(gf, width: rnd(0.0025, 0.005), card: pickFirst(["Flyaways", "Edge"]), tilt: 0, influence: inf,
                          shade: value * rnd(0.92, 1.1), taper: 0.85, rootWidth: 0.5)
                }
            }
            // (no lifted strays: at card resolution a single loose strand off the hair reads as a stick, not a hair —
            // Joseph: "unless its really high resolution high poly count things like strays dont look natural")
            }
            // Right at the part (3D Scan Store part close-ups, Joseph): many very fine hairs rise from the line's edge and
            // lie away from it, dark at the root, so the line is soft and uneven instead of a cut edge
            if let pd = partDist(q), pd < 0.007, g.count > 3 {
                for _ in 0..<4 {
                    let n = max(3, g.count / 3)
                    let j = SIMD3<Float>(rnd(-0.0025, 0.0025), 0, rnd(-0.0025, 0.0025))
                    let fine: [SIMD3<Float>] = (0..<n).map { (k: Int) -> SIMD3<Float> in
                        let u: Float = Float(k) / Float(n)
                        return onHead(g[k] + j * (1 - u), 0.0006 + 0.0008 * u)
                    }
                    strip(fine, width: rnd(0.0025, 0.004), card: pickFirst(["Edge", "Flyaways"]), tilt: 0, influence: inf,
                          shade: value * rnd(0.78, 0.9), taper: 0.9, rootWidth: 0.9)
                }
            }
            // A few fine hairs at the part lie across it (a part is never a ruled line)
            if nearPart, g.count > 1, rng.next() < 0.35, let px = partLineX {
                let across = SIMD3<Float>(q.x >= px ? -1 : 1, 0, 0)
                let along: SIMD3<Float> = simd_normalize(g[1] - g[0]) * rnd(0.3, 0.7)
                var dir: SIMD3<Float> = simd_normalize(across * rnd(0.6, 1) + along)
                var pts = [onHead(q, 0.0008)]; var p = pts[0]
                let len = rnd(0.008, 0.016)
                for _ in 1...5 {
                    dir = simd_normalize(dir + SIMD3(rnd(-0.15, 0.15), 0, rnd(-0.15, 0.15)))
                    p = onHead(p + dir * (len / 5), 0.001); pts.append(p)
                }
                strip(pts, width: rnd(0.002, 0.0035), card: pick("Flyaways"), tilt: 0, influence: inf, shade: value * rnd(0.95, 1.05), taper: 0.95)
            }
            // Hairline baby hairs: many very fine, short, see-through hairs lying flat on the skin, starting a few mm
            // inside the hairline and reaching out past it (forehead, temples, around the ears, nape), so the hair
            // fades into the skin instead of ending in a hard edge
            kindNow = 2
            if onHairline(q), g.count > 2 {
                let grow = simd_normalize(g[min(2, g.count - 1)] - g[0])
                let outDir = hairlineOut(q)
                // temples (in front of and above the ear): more and finer hairs growing down and slightly forward
                let temple = abs(q.x - H.x) > 0.048 && q.z > H.z - 0.01 && q.y < H.y + 0.1 && q.y > H.y + 0.012
                // nape and behind the ears (Joseph's references): longer fine wisps lying down the neck, some curving or
                // lifting; front hairline: many short fine hairs in every direction, thinning into the skin
                let nape = q.y < H.y + 0.005 || (q.z < H.z - 0.03 && q.y < H.y + 0.03)
                let front = q.z > H.z + 0.03 && !temple
                // short cuts: a little short fuzz at the nape (long dark wisps there read as spikes under a short back)
                // (any short back, afros included: 9 long wide nape hairs per root read as dark dashes down a bare neck)
                let shortNape = nape && (isShort || style.afro > 0)
                let count = temple ? 5 : (nape ? (shortNape ? 3 : 9) : (style.shortTop != nil ? 4 : (front ? 8 : 6)))
                for _ in 0..<count {
                    let base: SIMD3<Float>
                    if temple { base = simd_normalize(SIMD3<Float>(0, -1, 0.35)) * rnd(0.5, 0.8) + outDir * rnd(0.2, 0.5) }
                    else if nape { base = simd_normalize(SIMD3<Float>(0, -1, -0.2)) * rnd(0.6, 1.0) + outDir * rnd(0.1, 0.4) }
                    else { base = outDir * rnd(0.4, 0.9) + grow * rnd(0.1, 0.6) }
                    let spread: Float = front ? 0.5 : (nape ? 0.45 : 0.3)
                    var dir = simd_normalize(base + SIMD3(rnd(-spread, spread), rnd(-spread, spread), rnd(-spread, spread)))
                    let start = onHead(q - outDir * rnd(0.002, 0.006) + SIMD3(rnd(-0.004, 0.004), rnd(-0.004, 0.004), rnd(-0.004, 0.004)), 0.0006)
                    // some people's nape hairs grow long and hang loose below an updo (Joseph's reference)
                    let longWisp = nape && !useShortLocks && style.afro == 0 && rng.next() < 0.45 * profile.napeWisps
                    let napeLen: Float = shortNape ? rnd(0.004, 0.01) : rnd(0.012, 0.035)
                    let len = temple ? rnd(0.005, 0.012) : (nape ? (longWisp ? rnd(0.04, 0.05 + 0.05 * profile.napeWisps) : napeLen) : (front ? rnd(0.006, 0.025) : rnd(0.008, 0.02)))
                    let curl = SIMD3<Float>(rnd(-1, 1), rnd(-1, 1), rnd(-1, 1)) * (nape ? 0.35 : 0.25)
                    let lift: Float = rng.next() < 0.3 ? rnd(0.002, 0.005) : 0     // some stand a little off the skin
                    let segs = longWisp ? 14 : (nape ? 8 : 5)
                    var pts = [start]; var p = start
                    for k in 1...segs {
                        dir = simd_normalize(dir + curl * 0.3)
                        p = p + dir * (len / Float(segs))
                        let off = 0.0008 + lift * Float(k) / Float(segs)
                        if p.y < H.y - 0.04 { pushOut(&p, off) } else { p = onHead(p, off) }
                        keepOffEars(&p, 0.003)              // never onto the ear (dark specks on it)
                        pts.append(p)
                    }
                    strip(pts, width: shortNape ? rnd(0.0008, 0.0016) : (temple || front ? rnd(0.0015, 0.003) : rnd(0.0015, 0.0035)), card: pickFirst(["Edge", "Flyaways"]), tilt: 0,
                          influence: inf, shade: value * (shortNape ? rnd(1.0, 1.12) : rnd(0.95, 1.08)), taper: 0.95)
                }
            }
        }
        // Cards straight from the strand bundles (Joseph: "build the cards directly from the strand data"): each card
        // follows its bundle's real path, lies across the bundle's real spread and is as wide as the bundle, inner cards
        // first. Kept to this head: roots onto the scalp, off the ears, face, throat and body, resting on the clothes.
        kindNow = 1
        if !placedCards.isEmpty {
            let scalpPosAll = scalpPts.map { body.positions[$0] }
            let total = Float(placedCards.count)
            for (rank, c) in placedCards.enumerated() {
                guard c.pts.count > 2 else { continue }
                // the root onto this head's scalp (a card rooted outside this head's hairline is left out)
                let root = onHead(c.pts[0], 0.001)
                let inward = simd_normalize(C - root)
                guard onScalp(root) || onScalp(onHead(root - inward * 0 + SIMD3(0, 0.008, 0), 0)) else { continue }
                let lift = root - c.pts[0]
                var pts: [SIMD3<Float>] = [], sides: [SIMD3<Float>] = [], widths: [Float] = []
                var carry = SIMD3<Float>.zero
                let fringeEnd = H.y + 0.06 + rnd(0, 0.03)
                var side: Float? = nil
                for (i, p0) in c.pts.enumerated() {
                    let u = Float(i) / Float(c.pts.count - 1)
                    var p = p0 + lift * max(0, 1 - u * 3) + carry
                    let overFace = p.z > H.z + 0.015 && p.y > H.y - 0.12 && abs(p.x - H.x) < 0.05
                    if i > 1 && overFace && p.y < fringeEnd { break }
                    let before = p
                    if p.y > H.y - 0.06 {
                        let d = simd_normalize(p - C), r = simd_length(p - C), want = R(d) + 0.001 + 0.003 * u
                        if r < want { p = C + d * want }
                        // and not standing off it near the root: cards stood up at the crown
                        let most = R(d) + 0.006 + (p.y > H.y + 0.08 ? 0.012 : 0.03) * u
                        if r > most { p = C + d * most }
                    }
                    keepOffEars(&p, 0.004)
                    pushOut(&p, 0.004)
                    carry += (p - before) * 0.9
                    if p.y < H.y + 0.06 && p.y > H.y - 0.005 { clearFace(&p) }
                    if side == nil && p.y < H.y - 0.05 { side = p.x >= H.x ? 1 : -1 }
                    if let side, p.y < H.y - 0.07, p.z > H.z - 0.03, (p.x - H.x) * side < 0.07 { p.x = H.x + side * 0.07 }
                    // narrower on top of the head (wide cards there read as flat planks from above)
                    let wTop: Float = p.y > H.y + 0.1 ? 0.016 : 0.024
                    pts.append(p); sides.append(c.sides[i]); widths.append(min(c.widths[i], wTop))
                }
                guard pts.count > 2 else { continue }
                // Knots behind the ear: the ear and head pushes bent a card back and forth until it folded on itself.
                // Smooth the path (root kept), push it out once more without carry, then drop any point where it doubles back.
                for _ in 0..<3 {
                    var q = pts
                    for i in 1..<(pts.count - 1) { q[i] = pts[i - 1] * 0.25 + pts[i] * 0.5 + pts[i + 1] * 0.25 }
                    q[pts.count - 1] = pts[pts.count - 2] * 0.3 + pts[pts.count - 1] * 0.7
                    for i in 1..<q.count { keepOffEars(&q[i], 0.004); pushOut(&q[i], 0.004) }
                    pts = q
                }
                var keep = [0]
                for i in 1..<pts.count {
                    let a = pts[keep.last!], b = pts[i]
                    if simd_length(b - a) < 0.002 { continue }
                    if keep.count >= 2 {
                        let prev = simd_normalize(a - pts[keep[keep.count - 2]]), next = simd_normalize(b - a)
                        if simd_dot(prev, next) < 0.35 { break }        // turns back on itself (> ~70°): end the card here
                    }
                    keep.append(i)
                }
                pts = keep.map { pts[$0] }; sides = keep.map { sides[$0] }; widths = keep.map { widths[$0] }
                // stubs left by a cut read as flat tabs standing on the head (crown): leave them out
                var cardLen: Float = 0
                for i in 1..<max(1, pts.count) { cardLen += simd_length(pts[i] - pts[i - 1]) }
                guard pts.count > 2, cardLen > 0.035 else { continue }
                // skin binding from the nearest scalp point
                var best = 0; var bd: Float = .greatestFiniteMagnitude
                for (j, sp) in scalpPosAll.enumerated() { let dd = simd_length_squared(sp - root); if dd < bd { bd = dd; best = j } }
                let inf = body.influences[scalpPts[best]]
                setTone(root)
                // wide bundles use the dense tile, narrow ones the lock and single-strand tiles
                let wMid = widths[widths.count / 2]
                let tile = wMid > 0.014 ? pick(style.tiles.base == "Primary Layer" ? "Base Layer" : style.tiles.base) : (wMid > 0.007 ? pick(style.tiles.lock) : pickFirst([style.tiles.top, "Flyaways"]))
                let depth: Float = 0.86 + 0.18 * Float(rank) / total            // inner cards darker (shadowed by the outer ones)
                ribbon(pts, sides: sides, widths: widths, card: tile, influence: inf, shade: depth * rnd(0.95, 1.05))
            }
        }
        // Crown whorl (Joseph: the bare spot between the buns): hair with no part combs away from one point on the crown,
        // and right at that point it fans apart and the scalp shows. Real hair has a whorl there: short locks spiral out
        // from it, lying over the gap.
        if style.part == nil && !style.backTie && !style.bun && style.afro == 0 && style.shortTop == nil && style.combBack == false, placedCards.isEmpty, strandCurves.isEmpty, !roots.isEmpty {
            kindNow = 0
            let wd = simd_normalize(SIMD3<Float>(0, 0.1, -0.02))
            let whorl = C + wd * R(wd)
            var best = 0; var bdd: Float = .greatestFiniteMagnitude
            for (k, r) in roots.enumerated() { let dd = simd_length_squared(r.0 - whorl); if dd < bdd { bdd = dd; best = k } }
            let inf = body.influences[roots[best].1]
            let n = Int(18 * min(1.5, max(0.6, detail)))
            for k in 0..<n {
                setTone(whorl)
                let a0 = Float(k) / Float(n) * 2 * .pi + rnd(-0.2, 0.2)
                let (e1, e2) = { () -> (SIMD3<Float>, SIMD3<Float>) in
                    let u = simd_normalize(simd_cross(wd, SIMD3<Float>(1, 0, 0))); return (u, simd_cross(wd, u)) }()
                var p = onHead(whorl + (e1 * cos(a0) + e2 * sin(a0)) * rnd(0.0, 0.006), style.volume * 0.35)
                var pts = [p]
                var ang = a0
                let len = rnd(0.045, 0.075)
                var travelled: Float = 0
                while travelled < len {
                    ang += 0.09                                            // a gentle spiral, like a real whorl
                    let dir = simd_normalize(e1 * cos(ang) + e2 * sin(ang))
                    p = onHead(p + dir * 0.006, style.volume * (0.35 + 0.4 * travelled / len))
                    pts.append(p); travelled += 0.006
                }
                strip(pts, width: rnd(0.012, 0.018), card: pick(style.tiles.base == "Primary Layer" ? "Base Layer" : style.tiles.base), tilt: 0,
                      influence: inf, shade: rnd(0.9, 1.0), taper: 0.6, rootWidth: 0.6)
            }
        }
        // Space buns (Joseph's fairy photos): two small twisted buns on top, one each side of the crown, added over the
        // full head of hair (taking the roots near each bun into it left bald patches round them)
        if style.spaceBuns > 0, !roots.isEmpty {
            kindNow = 9
            for sx: Float in [-1, 1] {
                let bd = simd_normalize(SIMD3<Float>(0.42 * sx, 0.88, 0.2))
                let base = C + bd * (R(bd) + style.volume * 0.6)
                var best = 0; var bd2: Float = .greatestFiniteMagnitude
                for (k, r) in roots.enumerated() { let dd = simd_length_squared(r.0 - base); if dd < bd2 { bd2 = dd; best = k } }
                let inf = body.influences[roots[best].1]
                let u1 = simd_normalize(simd_cross(bd, SIMD3<Float>(0, 0, 1))), u2 = simd_cross(bd, u1)
                let nLocks = Int(46 * min(1.5, max(0.5, detail)))
                for _ in 0..<nLocks {
                    setTone(base)
                    // from a spot round the base, gathered in, then coiled round and up, each lock its own turn
                    // a range of sizes: outer locks round the outside, inner ones tighter and higher, filling and capping
                    // the middle (all at one size left a hollow ring)
                    let inner = rnd(0, 1)
                    let a0 = rnd(0, .pi * 2), turns = rnd(1.3, 2.2), r0 = (0.006 + 0.017 * inner) * rnd(0.9, 1.1) * style.spaceBuns
                    var pts: [SIMD3<Float>] = []
                    let start = onHead(base + (u1 * cos(a0) + u2 * sin(a0)) * 0.022 * style.spaceBuns, style.volume * 0.6)
                    pts.append(start)
                    let n = 34
                    for k in 1...n {
                        let t = Float(k) / Float(n), ang = a0 + t * turns * 2 * .pi
                        let rise: Float = (0.002 + (0.03 - 0.012 * inner) * style.spaceBuns * sin(t * .pi * 0.85)) * rnd(0.85, 1.1)
                        let ring: SIMD3<Float> = (u1 * cos(ang) + u2 * sin(ang)) * (r0 * (1 - 0.45 * t))
                        var q = base + bd * rise + ring
                        keepOffHead(&q, 0.004)
                        pts.append(q)
                    }
                    strip(pts, width: rnd(0.008, 0.012), card: pick(style.tiles.lock), tilt: rnd(-0.3, 0.3), influence: inf, shade: rnd(0.9, 1.05), taper: 0.6)
                }
            }
        }
        kindNow = 3
        // Downy nape (Joseph's nape references): very fine short hairs carry on below the nape hairline onto the neck,
        // thinning out over ~1.5 cm, so the hairline fades into the skin instead of ending in an edge. (3 cm, with the
        // speckled scalp cap gone, read as loose dark dashes scattered down the bare neck.)
        // (not under a short back or an afro: at card resolution each fine hair is a sliver of the strand tile, a solid
        // dark dash on the bare neck; there the nape transition cards make the soft edge)
        if let firstRoot = roots.first, !isShort, style.afro == 0 {
            let inf0 = body.influences[firstRoot.1]
            let napeTop = H.y - 0.045 + 0.016 * profile.napeHeight
            let neck = used.map { body.positions[$0] }.filter { $0.z < H.z - 0.02 && $0.y < napeTop + 0.004 && $0.y > napeTop - 0.015 && abs($0.x - H.x) < 0.06 }
            for p0 in neck {
                let depth = max(0, (napeTop - p0.y) / 0.015)           // 0 at the hairline … 1 1.5 cm down
                guard rng.next() < 0.7 * (1 - depth) * (1 - depth) else { continue }
                for _ in 0..<2 {
                    var p = p0 + SIMD3(rnd(-0.003, 0.003), rnd(-0.003, 0.003), 0); pushOut(&p, 0.0006)
                    var pts = [p]
                    var dir = simd_normalize(SIMD3<Float>(rnd(-0.35, 0.35), -1, rnd(-0.2, 0.1)))
                    let len = rnd(0.003, 0.007) * (1 - 0.5 * depth)
                    for _ in 0..<3 {
                        dir = simd_normalize(dir + SIMD3(rnd(-0.2, 0.2), 0, 0))
                        p += dir * (len / 3); pushOut(&p, 0.0006); pts.append(p)
                    }
                    strip(pts, width: rnd(0.0006, 0.0011), card: pickFirst(["Edge", "Flyaways"]), tilt: 0, influence: inf0,
                          shade: rnd(1.0, 1.15), taper: 0.95, rootWidth: 0.8)
                }
            }
        }
        // Downy front hairline (Joseph's front hairline references): below the hairline a soft band ~1 cm deep of very
        // fine short hairs on the forehead and temples, thinning out into the skin, angled down and out
        if let firstRoot = roots.first {
            let inf0 = body.influences[firstRoot.1]
            let fore = used.map { body.positions[$0] }.filter {
                let ax = abs($0.x - H.x), hl = hairlineY(ax)
                if $0.z > H.z + 0.02 && ax < 0.075 && $0.y < hl + 0.003 && $0.y > hl - 0.011 { return true }
                // temples and in front of the ears: skin within a centimetre outside the scalp's edge
                guard $0.z > H.z - 0.03, $0.y > H.y - 0.03, $0.y < H.y + 0.09, ax > 0.045, !onScalp($0) else { return false }
                for o in [SIMD3<Float>(0, 0.008, 0), SIMD3(0, 0, -0.008), SIMD3(0, 0.006, -0.006)] where onScalp($0 + o) { return true }
                return false
            }
            for p0 in fore {
                let onForehead = p0.z > H.z + 0.02 && abs(p0.x - H.x) < 0.075
                // 0 at the hairline … 1 a centimetre down (forehead); temples and sideburns: an even light fuzz
                let depth = onForehead ? min(1, max(0, (hairlineY(abs(p0.x - H.x)) + 0.003 - p0.y) / 0.014)) : 0.35
                guard rng.next() < 0.95 * (1 - depth) * (1 - depth) else { continue }
                for _ in 0..<2 {
                    var p = p0 + SIMD3(rnd(-0.0025, 0.0025), rnd(-0.0025, 0.0025), 0); pushOut(&p, 0.0005)
                    var pts = [p]
                    let sx: Float = p0.x >= H.x ? 1 : -1
                    var dir = simd_normalize(SIMD3<Float>(sx * rnd(0.0, 0.6), -1, rnd(0.1, 0.4)))
                    let len = rnd(0.003, 0.008) * (1 - 0.5 * depth)
                    for _ in 0..<3 {
                        dir = simd_normalize(dir + SIMD3(rnd(-0.25, 0.25), 0, 0))
                        p += dir * (len / 3); pushOut(&p, 0.0005); pts.append(p)
                    }
                    strip(pts, width: rnd(0.0007, 0.0014), card: pickFirst(["Edge", "Flyaways"]), tilt: 0, influence: inf0,
                          shade: rnd(0.9, 1.05), taper: 0.95, rootWidth: 0.8)
                }
            }
        }
        kindNow = 4
        if let px = partLineX, let firstRoot = roots.first {
            let inf0 = body.influences[firstRoot.1]
            var line: [SIMD3<Float>] = []
            var z = H.z + 0.12
            let ph = rnd(0, 6.28)
            while z > H.z - 0.045 {
                // the head point straight below (x, z), the line wavering a little side to side
                let want = SIMD2<Float>(px + 0.0007 * sin(ph + z * 260) + 0.0004 * sin(ph * 2 + z * 610), z)
                var probe = SIMD3<Float>(want.x, C.y + 0.1, want.y)
                var q = onHead(probe, 0.0004)
                for _ in 0..<4 { probe.x += want.x - q.x; probe.z += want.y - q.z; q = onHead(probe, 0.0004) }
                if onScalp(q) && q.y > H.y + 0.1 { line.append(q) }
                z -= 0.003
            }
            // the line starts ~9 mm behind the hairline and tapers in from a point, so the two sides of the part meet the
            // front in an even, rounded turn instead of a square end (Joseph: "an even transition … threads coming together")
            if line.count > 6 { line.removeFirst(3) }
            if line.count > 3 {
                let saveMid = curMid, saveRoot = curRoot, saveTip = curTip
                curMid = SIMD3<Float>(0.52, 0.4, 0.34) * 0.8; curRoot = nil; curTip = nil      // scalp, in the hair's shadow
                strip(line, width: 0.0016, card: pick("Base Layer"), tilt: 0, influence: inf0, shade: 1, taper: 0.7, rootWidth: 0.1)
                curMid = saveMid; curRoot = saveRoot; curTip = saveTip
            }
        }
        curMid = baseTone                      // braids, wisps and framing pieces in the base tone
        // Crown braids: alternating short angled strips along a guide from each temple to the tie
        kindNow = 5
        if style.braids {
            for sx: Float in [-1, 1] {
                let start = onHead(C + SIMD3(sx * 0.055, 0.06, 0.07), 0.006)
                var prev = start
                let n = 22
                for k in 0...n {
                    let u = Float(k) / Float(n)
                    // arc over the side of the crown to the tie
                    let mid = C + SIMD3(sx * 0.06, 0.085, -0.01)
                    let a = (1 - u) * (1 - u), b = 2 * (1 - u) * u, c = u * u
                    var p = start * a + mid * b + tie * c
                    p = onHead(p, 0.012)
                    if k > 0 {
                        let tn = simd_normalize(p - prev)
                        for twist: Float in [-0.7, 0.7] {
                            var side = simd_cross(simd_normalize(p - C), tn); side = simd_normalize(side)
                            let d = simd_normalize(tn * cos(twist) + side * sin(twist))
                            let segA = p - d * 0.014, segB = p + d * 0.014
                            strip([segA, (segA + segB) / 2 + simd_normalize(p - C) * 0.004, segB], width: 0.016, card: pickFirst(["Braid", "Primary Layer"]), tilt: 0,
                                  influence: body.influences[scalpPts[0]])
                        }
                    }
                    prev = p
                }
            }
        }
        // Loose temple pieces (Joseph's reference: a loose updo): a few thin, separate strands from the temple and
        // sideburn falling in front of and over the ear to the jaw; sparse, so the ear shows between them
        kindNow = 6
        if style.earPieces > 0 {
            let inf0 = body.influences[scalpPts[0]]
            for sx: Float in [-1, 1] {
                guard let e = ear(sx) else { continue }
                for _ in 0..<4 {
                    var p = onHead(SIMD3(H.x + sx * 0.066, e.c.y + e.r.y + rnd(0.0, 0.02), e.c.z + e.r.z + rnd(0.0, 0.015)), 0.003)
                    var pts = [p]
                    var dir = simd_normalize(SIMD3<Float>(sx * rnd(0.05, 0.25), -1, rnd(-0.35, 0.1)))
                    let end = H.y - style.earPieces * rnd(0.7, 1.05), ph = rnd(0, 6.28)
                    var k: Float = 0
                    while p.y > end && pts.count < 60 {
                        dir = simd_normalize(dir + SIMD3(sx * 0.03 * sin(ph + k), 0, 0.02 * cos(ph + k * 0.7))); k += 0.4
                        p += dir * 0.007
                        keepOffEars(&p, 0.003); pushOut(&p, 0.003); clearFace(&p)
                        pts.append(p)
                    }
                    strip(pts, width: rnd(0.004, 0.008), card: pick("Flyaways"), tilt: 0, influence: inf0, shade: rnd(0.95, 1.05), taper: 0.8)
                }
            }
        }
        // Face-framing pieces (Joseph's references): from the front hairline near the part, out past the outer corner
        // of the eye (never over the eyes), then down along the cheekbone and jaw. Wisps: a few short fine ones.
        let frameLen = style.framing > 0 ? style.framing : (style.wisps ? 0.03 : 0)
        kindNow = 7
        if frameLen > 0 {
            let inf0 = body.influences[scalpPts[0]]
            for sx: Float in [-1, 1] {
                for k in 0..<(style.framing > 0 ? 5 : 3) {
                    let x0 = (partX ?? H.x) + sx * rnd(0.012, 0.04)
                    var p = onHead(SIMD3(x0, H.y + 0.1 + rnd(-0.004, 0.006), H.z + 0.1), 0.003)
                    var pts = [p]
                    // 1: out and down over the temple, to just past the outer corner of the eye
                    let temple = SIMD3<Float>(H.x + sx * rnd(0.066, 0.074), H.y + rnd(0.04, 0.06), H.z + 0.05)
                    for _ in 0..<12 {
                        p += simd_normalize(temple - p) * 0.006
                        p = onHead(p, 0.004); pushOut(&p, 0.004); clearFace(&p)
                        pts.append(p)
                        if simd_length(temple - p) < 0.008 { break }
                    }
                    // 2: down along the cheekbone and jaw, a soft bend, ends at its own length
                    let end = H.y - frameLen * rnd(0.75, 1.05) + Float(k) * 0.006
                    var dir = SIMD3<Float>(sx * 0.12, -1, 0.05), s0: Float = 0
                    let ph = rnd(0, 6.28)
                    while p.y > end && pts.count < 80 {
                        dir = simd_normalize(dir + SIMD3(sx * 0.02 * sin(ph + s0 / 0.05), 0, 0))
                        let before = p
                        p += simd_normalize(dir) * 0.006; s0 += 0.006
                        pushOut(&p, 0.004); keepOffEars(&p, 0.004); clearFace(&p)
                        // slide over the shoulder and keep falling (pushed out a little every step, a piece ran
                        // straight out sideways along the shoulder like a stick — Joseph's top view)
                        let moved = p - before
                        if simd_length(moved) > 1e-5 { dir = simd_normalize(simd_normalize(moved) * 0.35 + SIMD3<Float>(0, -1, 0) * 0.65) }
                        if abs(p.x - H.x) > 0.13 { break }
                        pts.append(p)
                    }
                    strip(pts, width: style.framing > 0 ? rnd(0.01, 0.016) : 0.006, card: pick(style.framing > 0 ? style.tiles.lock : "Flyaways"),
                          tilt: 0, influence: inf0, shade: rnd(0.98, 1.06), taper: 0.7)
                }
            }
        }
        let back = scalpPts.map { body.positions[$0] }.filter { $0.z < C.z - 0.015 }
        let info = "MH_HAIRDBG \(styleName) H \(H) C \(C) scalp verts \(scalpPts.count) back lowest y-H \((back.map(\.y).min() ?? 0) - H.y) roots lowest y-H \((roots.first?.0.y ?? 0) - H.y)\nMH_CARDHAIR \(styleName) roots \(roots.count) triangles \(out.triangles.count / 3)"
        guard !out.triangles.isEmpty else { return nil }
        var result = Result(positions: out.positions, uvs: out.uvs, triangles: out.triangles, influences: out.influences, shades: shades, colors: colors,
                      scalp: scalpOut, info: info, partLine: partLineX)
        result.knotCuts = knotCuts
        result.flow = flow
        return result
    }
}
