import Foundation

extension ShowGenerator {
    /// How colourful a palette is on the lights: the average saturation of its colours (white = 0)
    static func colorfulness(_ palette: String) -> Double {
        let cs = Palette.named(palette).colors
        guard !cs.isEmpty else { return 0 }
        return cs.reduce(0.0) { acc, c in let mx = max(c.r, c.g, c.b); return acc + (mx > 0 ? (mx - min(c.r, c.g, c.b)) / mx : 0) } / Double(cs.count)
    }

    /// No long washed-out stretches: white-ish palettes (Ice, Warm White, Gold…) are fine for a moment, but more
    /// than ~30 s of them in a row reads as "not very colorful" (Joseph). In such a run every other look takes a
    /// colourful neighbour of its palette, so the stretch alternates instead of staying pale.
    static func keepColorful(_ s: inout [ShowSection], variation: Int) {
        let richer: [String: [String]] = ["Ice": ["Ocean", "Deep Blue"], "Warm White": ["Sunset", "Fire"], "Gold": ["Sunset", "Dragon"],
                                          "Full White": ["Ocean", "Purple Haze"], "Lime Club": ["Rave", "Forest"]]
        func pale(_ k: Int) -> Bool { colorfulness(s[k].palette) < 0.5 }
        let live = s.indices.filter { s[$0].empty != true && s[$0].transition == nil && s[$0].effect != .blackout
                                       && !s[$0].name.hasPrefix("Silence") }
        var run: [Int] = []
        func fix() {
            defer { run = [] }
            guard let f = run.first, let l = run.last, s[l].end - s[f].start > 30 else { return }
            for (n, k) in run.enumerated() where n % 2 == 1 {
                // short white flashes and strobes are meant to be white
                if [.strobe, .stutter, .blinderHits].contains(s[k].effect) { continue }
                let opts = richer[s[k].palette] ?? ["Purple Haze", "Ocean"]
                s[k].palette = opts[(n / 2 + variation) % opts.count]
            }
        }
        for k in live { if pale(k) { run.append(k) } else { fix() } }
        fix()
    }

    /// Uses the newer tools when a show is built: transitions at the big moments, variety from the effects
    /// library for repeated parts, and phase / mirrored order / beam patterns on the big sections.
    /// Runs before `fit`, so the result still matches what the lights can do.
    static func enrich(_ s: inout [ShowSection], _ a: SongAnalysis, presets: [LookPreset], variation: Int, lyrics: Lyrics? = nil) {
        guard s.count > 1, a.bpm > 30 else { return }
        let beat = 60 / a.bpm
        var rng = SeededRandom(seed: UInt64(max(1, variation)) &* 7919 &+ UInt64(max(0, Int(a.duration * 10))))

        func base(_ name: String) -> String {
            // "Chorus 2 · Drop" → "Chorus" (the songwriting part; the drop shows in the level)
            (name.components(separatedBy: "·").first ?? name).components(separatedBy: CharacterSet.decimalDigits).joined()
                .trimmingCharacters(in: .whitespaces)
        }
        let calm: Set<LightEffect> = [.steady, .breathe, .gradient, .aurora, .water, .tide, .shimmer, .magic, .goldDust, .embers]

        // 2. Big sections: later choruses mirror or roll across the heads; drops get a beam pattern
        var choruses = 0
        for k in s.indices where s[k].empty != true {
            if base(s[k].name) == "Chorus" {
                choruses += 1
                if choruses >= 2 {
                    if choruses % 2 == 0 { s[k].order = .symmetric } else { s[k].phase = 0.35 }
                }
            }
            if s[k].level == .drop && s[k].end - s[k].start >= 8 * beat && rng.next(3) != 0 {
                let patterns: [BeamPattern] = [.chase, .alternate, .centerOut, .bounce, .outsideIn]
                s[k].beamSteps = patterns[(variation + k) % patterns.count].steps
            }
        }

        // 4. Rules learned from a live concert (Robyn, live at the Trocadero):
        //    • the whole song stays in one color family (blue → cyan → green), never a rainbow of looks
        //    • energy shows as how busy the light is, not how bright: quiet breaks are a steady, bright,
        //      saturated wash in a neighboring color; loud parts are darker with fast changes
        //    • the stage goes almost dark for the bars before the band's big entrance
        learnedRules(&s, a, variation: variation, lyrics: lyrics)

        // Choose library looks after concert rules so they are not overwritten by genre defaults.
        // Keep the song's palette and energy; rotate through distinct effects before repeating.
        var used: [LightEffect: Int] = [:]
        var previous: LightEffect?
        let gentle: Set<LightEffect> = calm.union([.sparkle, .wave, .ripple, .fire])
        let energetic: Set<LightEffect> = [.shimmer, .goldDust, .sparkle, .magic, .pulse, .kickFlash, .snareHit, .chase, .alternate, .centerOut, .bounce, .pixelPop, .scan, .fill, .glitch, .rainbow, .wave, .ripple, .split, .strobe, .stutter, .blinderHits, .riseStrobe, .colorBeat]
        for k in s.indices {
            guard s[k].empty != true, s[k].transition == nil, s[k].effect != .blackout,
                  base(s[k].name) != "Silence", s[k].end - s[k].start >= 4 * beat else { continue }
            let level = s[k].level
            let pool = presets.filter { p in
                guard p.effect != .blackout, p.effect != .soundLevel else { return false }
                if level == .low { return gentle.contains(p.effect) && p.movement != .flip }
                if level == .medium { return gentle.contains(p.effect) || (energetic.contains(p.effect) && !p.usesStrobe && p.rate <= 2) }
                return energetic.contains(p.effect)
            }
            // Keep some arrangement anchors and existing strobe / flash moments.
            if k == 0 || s[k].effect == .strobe || s[k].effect == .stutter || s[k].effect == .blinderHits {
                used[s[k].effect, default: 0] += 1; previous = s[k].effect; continue
            }
            let candidates = pool.filter { $0.effect != previous }
            guard let least = candidates.map({ used[$0.effect, default: 0] }).min() else { continue }
            let fresh = candidates.filter { used[$0.effect, default: 0] == least }
            // Prioritize underused sparkle textures and musical white hits, without repeating adjacent looks.
            let preferred: Set<LightEffect> = level == .low || level == .medium
                ? [.shimmer, .goldDust, .sparkle, .magic]
                : [.shimmer, .goldDust, .kickFlash, .snareHit, .blinderHits]
            let highlights = fresh.filter { preferred.contains($0.effect) }
            let choices = !highlights.isEmpty && rng.next(3) != 0 ? highlights : fresh
            let p = choices[rng.next(choices.count)]
            s[k].effect = p.effect
            s[k].rate = p.rate
            // Let the texture control its own pixels instead of hiding them behind a second mask.
            if [.shimmer, .goldDust, .sparkle, .magic].contains(p.effect) { s[k].beamSteps = nil; s[k].phase = nil }
            if p.effect == .goldDust && (level == .low || level == .medium) { s[k].palette = p.palette }
            if level != .low && p.movement != .none { s[k].movement = p.movement }
            used[p.effect, default: 0] += 1
            previous = p.effect
        }

        // 3. A transition between every part of the arrangement (Verse 1 → transition → Pre-Chorus →
        //    transition → Chorus…), chosen by what the change is. Taken from the end of the block before.
        for k in stride(from: s.count - 1, through: 1, by: -1) {
            let prev = s[k - 1], cur = s[k]
            guard prev.empty != true, prev.transition == nil, prev.effect != .blackout, base(prev.name) != "Silence",
                  cur.effect != .blackout || cur.level == .drop else { continue }
            let from = base(prev.name), to = base(cur.name)
            let bigFrom = prev.level == .high || prev.level == .drop
            // the same part going on (a block split by the show builder): no transition
            if from == to && prev.name == cur.name { continue }
            let kind: HitKind
            if cur.level == .drop && prev.level != .drop { kind = .blackout }
            else if to == "Chorus" && from == "Chorus" { kind = .doubleFlash }
            else if to == "Chorus" { kind = from == "Pre-Chorus" ? .strobeRamp : (rng.next(2) == 0 ? .flash : .rise) }
            else if to == "Drop" || to == "Peak" { kind = from == "Build" ? .strobeRamp : .rise }
            else if to == "Pre-Chorus" || to == "Build" { kind = .chaseRun }
            else if to == "Break" { kind = .fadeOut }
            else if to == "Groove" { kind = bigFrom ? .fadeOut : .colorPop }
            else if to == "Bridge" { kind = .sweep }
            else if to == "Post-Chorus" { kind = rng.next(2) == 0 ? .flash : .splitFlash }
            else if ["Breakdown", "Interlude", "Instrumental"].contains(to) { kind = .fadeOut }
            else if to == "Outro" { kind = k == s.count - 1 && !bigFrom ? .fadeOut : (k == s.count - 1 ? .flash : .fadeOut) }
            else if to == "Verse" && bigFrom { kind = .fadeOut }
            else if to == "Verse" && from == "Intro" { kind = .colorPop }
            else { kind = (cur.level == .high || cur.level == .drop) && rng.next(3) == 0 ? .flash : .colorPop }
            let len = (kind.buildsUp ? 2 : kind.beats) * beat           // build-ups: half a bar
            guard prev.end - prev.start >= len + 4 * beat else { continue }
            var slot = prev
            slot.id = UUID()
            slot.start = cur.start - len
            slot.end = cur.start
            slot.transition = kind
            slot.name = kind.rawValue
            slot.accentStrobe = false
            slot.beamSteps = nil
            s[k - 1].end = slot.start
            s.insert(slot, at: k)
        }
        // Add phrase-scale fills inside long arrangement sections, retaining the main look.
        // Use the detected beat grid, not arbitrary seconds, and preserve existing transitions.
        var expanded: [ShowSection] = []
        var lastFill: LightEffect?
        for original in s {
            guard original.empty != true, original.transition == nil, original.effect != .blackout,
                  base(original.name) != "Silence", original.end - original.start >= 12 * beat else {
                expanded.append(original); continue
            }
            let grid = a.beats.filter { $0 > original.start + 0.01 && $0 < original.end - 0.01 }
            let big = original.level == .high || original.level == .drop
            let spacing = big ? 4 : 8
            let quietEffects: [LightEffect] = [.shimmer, .goldDust, .magic, .sparkle, .ripple, .aurora, .wave]
            let loudEffects: [LightEffect] = [.centerOut, .bounce, .pixelPop, .chase, .shimmer, .goldDust, .kickFlash, .blinderHits, .glitch]
            var cursor = original.start
            var index = spacing - 1
            var fillNumber = 0
            while index + 2 < grid.count {
                let start = grid[index]
                let finish = grid[min(index + (big ? 2 : 4), grid.count - 1)]
                guard start > cursor + beat, finish < original.end - beat else { index += spacing; continue }
                var main = original
                main.id = UUID(); main.start = cursor; main.end = start
                if cursor > original.start { main.accentStrobe = false; main.screen = nil }
                expanded.append(main)
                var fill = original
                fill.id = UUID(); fill.start = start; fill.end = finish
                fill.accentStrobe = false; fill.screen = nil; fill.beamSteps = nil; fill.phase = nil
                fill.order = nil; fill.padPattern = nil
                let effects = big ? loudEffects : quietEffects
                let choices = presets.filter { effects.contains($0.effect) && $0.effect != original.effect && $0.effect != lastFill }
                if big && fillNumber % 3 == 2 {
                    fill.transition = .flash
                    fill.end = grid[index + 1]
                    fill.name = original.name + " · White Flash"
                } else if !choices.isEmpty {
                    let p = choices[rng.next(choices.count)]
                    fill.effect = p.effect; fill.rate = p.rate
                    fill.name = original.name + " · " + p.name
                    lastFill = p.effect
                } else {
                    fill.effect = effects.first { $0 != original.effect && $0 != lastFill } ?? .shimmer
                    fill.name = original.name + " · " + fill.effect.rawValue
                    lastFill = fill.effect
                }
                expanded.append(fill)
                cursor = fill.end
                fillNumber += 1
                index += spacing + (big ? 2 : 4)
            }
            if cursor < original.end {
                var tail = original
                if cursor > original.start { tail.id = UUID(); tail.start = cursor; tail.accentStrobe = false; tail.screen = nil }
                expanded.append(tail)
            }
        }
        s = expanded
    }

    // MARK: - Lyrics → lights

    static let themePalettes: [String: [String]] = [
        "Love & Romance": ["Red Velvet", "Pop Candy"], "Heartbreak": ["Deep Blue", "Ocean"],
        "Night & Party": ["Neon", "Dance"], "Freedom & Escape": ["Ocean", "Aurora"],
        "Dreams & Fantasy": ["Fairy", "Fantasy"], "Sun & Summer": ["Sunset", "Gold"],
        "Dark & Intense": ["Red Room", "Fire"], "Power & Confidence": ["Gold", "Red Velvet"],
    ]

    /// What the song is about sets its colors: quieter parts take the theme's first palette, big parts the second
    private static func lyricThemeColors(_ s: inout [ShowSection], _ lyrics: Lyrics?, variation: Int) {
        guard let ly = lyrics, ly.lines.count >= 4, let theme = ly.themes.first,
              let pals = themePalettes[theme]?.filter({ Palette.exists($0) }), !pals.isEmpty else { return }
        for k in s.indices where s[k].empty != true && s[k].effect != .blackout && s[k].transition == nil {
            let big = s[k].level == .high || s[k].level == .drop
            s[k].palette = pals[(big ? 1 : 0) % pals.count]
        }
    }

    /// Words, feelings and delivery of the lines sung in each part shape that part's look
    private static func lyricSectionLooks(_ s: inout [ShowSection], _ lyrics: Lyrics?) {
        guard let ly = lyrics, !ly.lines.isEmpty else { return }
        let imagery: [(words: [String], palette: String, sky: Bool)] = [
            (["sun", "sunset", "sunrise", "fire", "flame", "burn", "gold", "golden", "warm", "summer"], "Sunset", false),
            (["ocean", "sea", "wave", "rain", "river", "water", "tears", "cry", "cold", "ice", "blue"], "Ocean", false),
            (["heaven", "angel", "sky", "star", "stars", "moon", "light", "shine", "glow", "sparkle", "glisten", "glistening"], "Ice", true),
            (["heart", "hearts", "love", "kiss", "rose", "roses"], "Red Velvet", false),
            (["dark", "night", "shadow", "midnight", "black"], "Deep Blue", false),
        ]
        let emotionPalette: [String: String] = ["Anger": "Red Room", "Joy": "Pop Candy", "Sadness": "Deep Blue",
                                                "Fear": "Purple Haze", "Love": "Red Velvet", "Calm": "Aurora"]
        for k in s.indices where s[k].empty != true && s[k].effect != .blackout && s[k].transition == nil {
            let idx = ly.lines.indices.filter { ly.lines[$0].start >= s[k].start - 0.3 && ly.lines[$0].start < s[k].end }
            guard !idx.isEmpty else { continue }
            let words = idx.flatMap { ly.lines[$0].text.lowercased().split { !$0.isLetter }.map(String.init) }
            let big = s[k].level == .high || s[k].level == .drop
            // 1. imagery in the words (two or more mentions)
            var bestHits = 0, best: (palette: String, sky: Bool)?
            for im in imagery {
                let hits = words.filter { w in im.words.contains { w == $0 || (w.count > 4 && w.hasPrefix($0)) } }.count
                if hits > bestHits { bestHits = hits; best = (im.palette, im.sky) }
            }
            if bestHits >= 2, let b = best, Palette.exists(b.palette) {
                s[k].palette = b.palette
                if b.sky && !big {                      // heaven / stars / light: sparkle, beams straight up
                    s[k].effect = .sparkle; s[k].movement = .none; s[k].aim = 0.5
                }
            } else if let ins = ly.insights {
                // 2. the feeling of the lines (when it's clear)
                var votes: [String: Double] = [:]
                for i in idx where i < ins.count { if let e = ins[i].emotions.first { votes[e, default: 0] += ins[i].emotionScore } }
                if let (e, v) = votes.max(by: { $0.value < $1.value }), v >= 0.5 * Double(idx.count) * 0.6,
                   let pal = emotionPalette[e], Palette.exists(pal) {
                    s[k].palette = pal
                }
            }
            // 3. how it's sung
            if let ins = ly.insights {
                let del = idx.compactMap { $0 < ins.count ? ins[$0].delivery : nil }
                let share = { (d: String) in Double(del.filter { $0 == d }.count) / Double(max(1, del.count)) }
                if share("Sustained note") >= 0.4 && !big {
                    if ![.sparkle].contains(s[k].effect) { s[k].effect = .breathe }
                    s[k].movement = .none               // let the held note ring: the lights hold and glow
                } else if share("Rapid / Rap") >= 0.4 {
                    s[k].effect = .pulse; s[k].rate = 1   // fast words: pulse on every beat
                } else if share("Belting") >= 0.4 && big {
                    s[k].accentStrobe = true             // belted lines in the big parts get the hits
                }
            }
        }
    }

    // MARK: - Concert rules

    /// What real concerts taught the show builder. Runs for every new show (with or without the library).
    static func learnedRules(_ s: inout [ShowSection], _ a: SongAnalysis, variation: Int, lyrics: Lyrics? = nil) {
        guard s.count > 1, a.bpm > 30 else { return }
        let beat = 60 / a.bpm
        // the lyrics first: what the song is about sets its colors (the concert rules then keep it in one family)
        lyricThemeColors(&s, lyrics, variation: variation)
        concertRules(&s, beat: beat, variation: variation)
        // then the words sung in each part, how they're sung, and how they feel
        lyricSectionLooks(&s, lyrics)
        // Rules from an electronic live show (Röyksopp & Jamie Irrepressibles, P3 Gull 2014)
        if [.club, .electronic].contains(a.suggestedStyle) { electronicRules(&s, a, beat: beat) }
        // Electro-funk band (Chromeo, live on CBC Music)
        if a.suggestedStyle == .disco { funkRules(&s, musicEnd: a.musicEnd) }
        // Hyperpop / club pop (Charli xcx, live at Primavera Sound)
        if a.suggestedStyle == .hyperpop { hyperpopRules(&s) }
    }

    /// Funk: the groove never stops. Cool white / lavender light all song, a pulse on every beat in
    /// the groove parts (no long washes), and the song ends on a hard cut to black on the last hit.
    private static func funkRules(_ s: inout [ShowSection], musicEnd: Double) {
        let live = s.indices.filter { s[$0].empty != true && s[$0].effect != .blackout && s[$0].transition == nil }
        for (n, k) in live.enumerated() {
            s[k].palette = n % 3 == 2 ? "Purple Haze" : "Ice"
            if s[k].level == .medium || s[k].level == .high {
                s[k].effect = .pulse; s[k].rate = 1
            }
        }
        // the lights aim at the crowd while the band grooves (Hold parts only: moving parts keep moving)
        for k in live where (s[k].level == .medium || s[k].level == .high) && s[k].movement == .none { s[k].aim = 0.82 }
        // no fade-out at the end: the last part stays up and stops dead on the last hit
        if let last = live.last {
            if s[last].effect == .breathe || s[last].effect == .steady || s[last].level == .low {
                s[last].effect = .pulse; s[last].rate = 1
                s[last].intensity = max(s[last].intensity, 0.9)
            }
            if musicEnd > s[last].start + 1, s[last].end >= musicEnd - 0.05 {
                let oldEnd = s[last].end
                s[last].end = musicEnd
                var cut = s[last]
                cut.id = UUID(); cut.start = musicEnd; cut.end = max(oldEnd, musicEnd + 2)
                cut.name = "Cut to Black"; cut.effect = .blackout; cut.movement = .none; cut.accentStrobe = false
                cut.transition = nil; cut.beamSteps = nil
                if let k = s.firstIndex(where: { $0.id == s[last].id }) { s.insert(cut, at: k + 1) }
            }
        }
    }

    /// Hyperpop: stark white in haze almost all song, a still white wash while singing, and one bold
    /// deep-red moment late in the song.
    private static func hyperpopRules(_ s: inout [ShowSection]) {
        let live = s.indices.filter { s[$0].empty != true && s[$0].effect != .blackout && s[$0].transition == nil }
        guard !live.isEmpty else { return }
        for k in live {
            s[k].palette = "Full White"
            if s[k].level == .low || s[k].level == .medium { s[k].effect = .steady; s[k].movement = .none }
        }
        let total = s.last?.end ?? 0
        if let k = live.filter({ s[$0].start > total * 0.5 && s[$0].level != .drop })
            .max(by: { (s[$0].end - s[$0].start) < (s[$1].end - s[$1].start) }) {
            s[k].palette = "Red Room"; s[k].effect = .steady
        }
    }

    /// Main hue of a palette in degrees, and how spread its colors are (rainbows are wide)
    static func hueInfo(_ name: String) -> (hue: Double, spread: Double, white: Bool) {
        let cols = Palette.named(name).colors
        var x = 0.0, y = 0.0, sat = 0.0
        for c in cols {
            let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b)
            let d = mx - mn
            sat += mx > 0 ? d / mx : 0
            guard d > 0.0001 else { continue }
            var h: Double
            if mx == c.r { h = (c.g - c.b) / d } else if mx == c.g { h = 2 + (c.b - c.r) / d } else { h = 4 + (c.r - c.g) / d }
            h = (h * 60).truncatingRemainder(dividingBy: 360); if h < 0 { h += 360 }
            x += cos(h * .pi / 180); y += sin(h * .pi / 180)
        }
        let n = Double(max(1, cols.count))
        let len = sqrt(x * x + y * y) / n
        var hue = atan2(y, x) * 180 / .pi; if hue < 0 { hue += 360 }
        return (hue, 1 - len, sat / n < 0.25)
    }

    static func hueGap(_ a: Double, _ b: Double) -> Double { let d = abs(a - b).truncatingRemainder(dividingBy: 360); return min(d, 360 - d) }

    private static func concertRules(_ s: inout [ShowSection], beat: Double, variation: Int) {
        let live = s.indices.filter { s[$0].empty != true && s[$0].effect != .blackout && s[$0].transition == nil }
        guard live.count >= 3 else { return }
        // the song's color family: the palette the show uses the longest (weighted toward the loud parts)
        var weight: [String: Double] = [:]
        for k in live {
            let w = (s[k].end - s[k].start) * (s[k].level == .high || s[k].level == .drop ? 1.5 : 1)
            weight[s[k].palette, default: 0] += w
        }
        guard let main = weight.max(by: { $0.value < $1.value })?.key else { return }
        let fam = hueInfo(main)
        guard !fam.white, fam.spread < 0.5 else { return }      // a white or rainbow song: leave it
        let family = Palette.all.map(\.id).filter { id in
            let h = hueInfo(id); return !h.white && h.spread < 0.5 && hueGap(h.hue, fam.hue) <= 70
        }
        guard !family.isEmpty else { return }
        let neighbors = family.filter { $0 != main }

        var loudSeen = false
        for (n, k) in live.enumerated() {
            let h = hueInfo(s[k].palette)
            // keep every part in the family (white / gold accents are fine)
            if !h.white && (h.spread >= 0.5 || hueGap(h.hue, fam.hue) > 70) {
                s[k].palette = family[(n + variation) % family.count]
            }
            let loud = s[k].level == .high || s[k].level == .drop
            if loud { loudSeen = true; continue }
            // a quiet break after loud parts: a steady, bright, saturated wash in a neighboring color
            if loudSeen && s[k].level == .low && s[k].end - s[k].start >= 8 * beat {
                s[k].effect = n % 2 == 0 ? .steady : .breathe
                s[k].movement = .none
                s[k].intensity = max(s[k].intensity, 0.95)
                s[k].beamSteps = nil
                s[k].phase = nil
                if let nb = neighbors.isEmpty ? nil : neighbors[(n + variation) % neighbors.count] { s[k].palette = nb }
            }
        }

        // the bars before the band's first big entrance go almost dark
        if let first = s.indices.first(where: { (s[$0].level == .high || s[$0].level == .drop) && s[$0].empty != true }), first > 0 {
            let p = first - 1
            let hush = 8 * beat   // two bars
            if s[p].empty != true, s[p].transition == nil, s[p].effect != .blackout, s[p].end - s[p].start >= hush + 8 * beat {
                var slot = s[p]
                slot.id = UUID()
                slot.start = s[p].end - hush
                slot.name = "Hush"
                slot.effect = .breathe
                slot.movement = .none
                slot.intensity = 0.18
                slot.beamSteps = nil
                slot.accentStrobe = false
                s[p].end = slot.start
                s.insert(slot, at: first)
            }
        }
    }

    /// Electronic acts: the singer gets a warm wash in the sung parts, the band's instrumental peaks
    /// are cool; peaks are one color with white hits locked to every other beat; the break before
    /// the build has no flashing at all; the song ends on a steady, bright single color.
    private static func electronicRules(_ s: inout [ShowSection], _ a: SongAnalysis, beat: Double) {
        let phrases = a.vocalPhrases ?? []
        func sung(_ x: ShowSection) -> Double {
            guard x.end > x.start else { return 0 }
            let total = phrases.reduce(0.0) { acc, p in acc + max(0, min(p.end, x.end) - max(p.start, x.start)) }
            return total / (x.end - x.start)
        }
        let warm = ["Sunset", "Red Room", "Warm White", "Gold"].filter { Palette.all.map(\.id).contains($0) }
        let cool = ["Deep Blue", "Ice", "Ocean", "Purple Haze"].filter { Palette.all.map(\.id).contains($0) }
        guard !warm.isEmpty, !cool.isEmpty else { return }
        let live = s.indices.filter { s[$0].empty != true && s[$0].effect != .blackout && s[$0].transition == nil }
        for (n, k) in live.enumerated() {
            let loud = s[k].level == .high || s[k].level == .drop
            if loud {
                // one cool color, white hits on every other beat (half-time, on the beat)
                s[k].palette = cool[n % cool.count]
                if s[k].level == .drop { s[k].effect = .pulse; s[k].rate = 0.5; s[k].accentStrobe = true }
            } else if !phrases.isEmpty && sung(s[k]) > 0.45 {
                // a sung, quieter part: warm on the singer
                s[k].palette = warm[n % warm.count]
            }
        }
        // the break right before a build or peak: no flashing, one dim color
        for k in s.indices.dropLast() where s[k].level == .low && (s[k + 1].level == .high || s[k + 1].level == .drop) && s[k].empty != true {
            if [.strobe, .stutter, .kickFlash, .snareHit, .riseStrobe, .blinderHits].contains(s[k].effect) { s[k].effect = .breathe }
            s[k].accentStrobe = false
            s[k].intensity = min(s[k].intensity, 0.55)
        }
        // the last part: steady and bright in one color, nothing flashing
        if let last = s.indices.last(where: { s[$0].empty != true && s[$0].effect != .blackout && s[$0].transition == nil }),
           s[last].level == .low || s[last].name.hasPrefix("Outro") {
            s[last].effect = .steady
            s[last].movement = .none
            s[last].accentStrobe = false
            s[last].intensity = max(s[last].intensity, 0.85)
        }
    }
}
