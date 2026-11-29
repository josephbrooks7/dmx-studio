import Foundation
import SwiftUI

// MARK: - Fog machines
//
// What a fog machine's timer remote does (burst button, timer with duration + interval, continuous), plus what the
// app can add: fog on the song's big moments, warm-up / reheat waits, safety stops, and an estimate of the fluid
// left in the tank (a fogger has no level sensor: the app counts fog-on time × the machine's use rate).

/// Per-machine settings (saved with the light).
struct FogSettings: Codable, Hashable {
    /// "level": a DMX fog machine (0–255 = fog output). "onOff": a relay / DMX switch / adapter on a machine
    /// without DMX — only full on or off, so partial output becomes timed puffs.
    var output: String = "level"
    var tankLiters: Double = 0.5
    /// Fluid used per minute at full output (millilitres). A starting guess, corrected from refills.
    var mlPerMinute: Double = 12
    /// Heat-up time after power-on before it can fog.
    var warmupSeconds: Double = 180
    /// Longest it may fog without a break, then it rests (the heater recovers, fog doesn't sputter).
    var maxRunSeconds: Double = 45
    var restSeconds: Double = 20
    // Timer (like the remote's two knobs)
    var timerDuration: Double = 3
    var timerInterval: Double = 45
    /// Output while the timer / continuous / a burst runs (DMX machines only; on/off machines use full on).
    var level: Double = 1
    // Music-synced fog
    var musicSync: Bool = false
    var syncBurstSeconds: Double = 2
    var maxBurstsPerMinute: Double = 2
}

/// The fluid estimate, kept between launches.
struct FogTankState: Codable {
    var liters: Double
    var usedSinceFill: Double = 0
    var lastFilled: Date = Date()
}

/// Runs every fog machine; called from the light engine each frame.
final class FogController: ObservableObject {
    struct Status: Equatable { var level = 0.0; var label = "Off"; var warm = false }

    // live state per machine (fixture id)
    @Published var burstHeld: Set<UUID> = []
    @Published var continuous: Set<UUID> = []
    @Published var timer: Set<UUID> = []
    @Published private(set) var status: [UUID: Status] = [:]
    @Published private(set) var tanks: [UUID: FogTankState] = [:]

    private var powerOn: [UUID: Double] = [:]          // when we started counting warm-up
    private var warmOverride: Set<UUID> = []
    private var runStart: [UUID: Double] = [:]         // fog on since (for the max-run rest)
    private var restUntil: [UUID: Double] = [:]
    private var timerStart: [UUID: Double] = [:]
    private var syncUntil: [UUID: Double] = [:]
    private var syncTimes: [UUID: [Double]] = [:]
    private var lastSongTime: Double?
    private var lastTick: Double?
    private var lastSave = 0.0
    private static let key = "fogTanks"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.key),
           let t = try? JSONDecoder().decode([UUID: FogTankState].self, from: d) { tanks = t }
    }

    // MARK: user actions

    func tankFull(_ fx: Fixture) {
        let s = fx.fogSettings
        tanks[fx.id] = FogTankState(liters: s.tankLiters)
        save(force: true)
    }

    /// Refill with a measured amount: also corrects the machine's use rate (estimated use vs what went in).
    func refilled(_ fx: Fixture, poured: Double, model: AppModel) {
        let s = fx.fogSettings
        var t = tanks[fx.id] ?? FogTankState(liters: s.tankLiters)
        if t.usedSinceFill > 0.02, poured > 0.01 {
            // the app thought `usedSinceFill` went out; really `poured` did
            let k = max(0.4, min(2.5, poured / t.usedSinceFill))
            model.updateFog(fx.id) { $0.mlPerMinute = max(1, min(200, $0.mlPerMinute * k)) }
        }
        t.liters = min(s.tankLiters, t.liters + poured)
        if t.liters >= s.tankLiters - 0.001 { t.usedSinceFill = 0; t.lastFilled = Date() } else { t.usedSinceFill = max(0, t.usedSinceFill - poured) }
        tanks[fx.id] = t
        save(force: true)
    }

    func markWarm(_ id: UUID) { warmOverride.insert(id) }
    func machineJustSwitchedOn(_ id: UUID) { warmOverride.remove(id); powerOn[id] = Date().timeIntervalSinceReferenceDate }

    /// Show stopped / output lost: everything the user left running turns off.
    func stopAll() {
        if !continuous.isEmpty { continuous = [] }
        if !timer.isEmpty { timer = [] }
        if !burstHeld.isEmpty { burstHeld = [] }
        syncUntil = [:]
    }

    func toggleTimer(_ id: UUID) {
        if timer.contains(id) { timer.remove(id) } else { timer.insert(id); timerStart[id] = Date().timeIntervalSinceReferenceDate }
    }

    func liters(_ fx: Fixture) -> Double { tanks[fx.id]?.liters ?? fx.fogSettings.tankLiters }
    func fraction(_ fx: Fixture) -> Double {
        let cap = max(0.01, fx.fogSettings.tankLiters)
        return max(0, min(1, liters(fx) / cap))
    }
    /// Minutes of fog left at full output.
    func minutesLeft(_ fx: Fixture) -> Double {
        let rate = max(0.1, fx.fogSettings.mlPerMinute)
        return liters(fx) * 1000 / rate
    }

    // MARK: every frame

    /// Fog output (0…1) per machine for this frame. `cues`: the playing song's big moments (song seconds).
    func update(fixtures: [Fixture], now: Double, songTime: Double?, cues: [Double], live: Bool, stopped: Bool) -> [UUID: Double] {
        let dt = min(0.5, max(0, now - (lastTick ?? now)))
        lastTick = now
        var out: [UUID: Double] = [:]
        var newStatus: [UUID: Status] = [:]
        var tankChanged = false
        // song cues crossed since the last frame (a seek backwards or a new song resets)
        var crossed = false
        if let t = songTime {
            if let p = lastSongTime, t >= p, t - p < 1 { crossed = cues.contains { $0 > p && $0 <= t } }
            lastSongTime = t
        } else { lastSongTime = nil }

        for fx in fixtures where fx.isFogMachine {
            let id = fx.id, s = fx.fogSettings
            if powerOn[id] == nil { powerOn[id] = now }
            let warmLeft = warmOverride.contains(id) ? 0 : max(0, s.warmupSeconds - (now - powerOn[id]!))
            let tank = tanks[id]?.liters ?? s.tankLiters
            var want = 0.0, why = "Off"
            if burstHeld.contains(id) { want = 1; why = "Burst" }
            else if continuous.contains(id) { want = s.level; why = "Continuous" }
            else {
                if timer.contains(id) {
                    let start = timerStart[id] ?? now
                    let cycle = max(1, s.timerDuration + s.timerInterval)
                    let ph = (now - start).truncatingRemainder(dividingBy: cycle)
                    if ph < s.timerDuration { want = s.level; why = "Timer" } else { why = "Timer · next in \(Int(cycle - ph)) s" }
                }
                if s.musicSync, songTime != nil, !stopped {
                    if crossed {
                        var recent = (syncTimes[id] ?? []).filter { now - $0 < 60 }
                        if Double(recent.count) < s.maxBurstsPerMinute {
                            recent.append(now); syncUntil[id] = now + s.syncBurstSeconds
                        }
                        syncTimes[id] = recent
                    }
                    if let u = syncUntil[id], now < u { want = max(want, s.level); why = "Music" }
                    else if want == 0 && why == "Off" { why = "Music sync · waiting for a big moment" }
                }
            }
            // safety, in order
            if !fx.isOn { want = 0; why = "Switched off" }
            else if warmLeft > 0 && want > 0 { want = 0; why = "Warming up · \(Int(warmLeft / 60)):\(String(format: "%02d", Int(warmLeft) % 60))" }
            else if tank <= 0.0005 && want > 0 { want = 0; why = "Tank empty (estimate) · refill" }
            if let r = restUntil[id], now < r {
                if want > 0 { why = "Resting \(Int(r - now)) s (heater recovering)" }
                want = 0
            }
            if want > 0 {
                let start = runStart[id] ?? now
                runStart[id] = start
                if now - start > s.maxRunSeconds { restUntil[id] = now + s.restSeconds; runStart[id] = nil; want = 0; why = "Resting \(Int(s.restSeconds)) s (heater recovering)" }
            } else { runStart[id] = nil }

            // on/off machines: partial output becomes a puff of that share every 10 s (relay safe: no flicker)
            var level = want
            if s.output == "onOff", want > 0, want < 1 {
                level = (now.truncatingRemainder(dividingBy: 10)) < want * 10 ? 1 : 0
            }
            out[id] = level
            // fluid used: only while the signal really goes out to the machine
            if live && level > 0 && dt > 0 {
                var t = tanks[id] ?? FogTankState(liters: s.tankLiters)
                let used = level * s.mlPerMinute / 60 * dt / 1000
                t.liters = max(0, t.liters - used); t.usedSinceFill += used
                tanks[id] = t; tankChanged = true
            }
            newStatus[id] = Status(level: level, label: level > 0 && !live ? why + " · preview only" : why, warm: warmLeft <= 0)
        }
        if newStatus != status { status = newStatus }
        if tankChanged { save(force: false) }
        return out
    }

    private func save(force: Bool) {
        let now = Date().timeIntervalSinceReferenceDate
        guard force || now - lastSave > 5 else { return }
        lastSave = now
        if let d = try? JSONEncoder().encode(tanks) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}

// MARK: - Views

/// Sight-glass style fluid gauge, like the level window on the machine: MAX / MIN ticks, green when full,
/// yellow around half, red when low.
struct FogFluidGauge: View {
    let fraction: Double
    var height: CGFloat = 120
    var color: Color {
        fraction > 0.6 ? Color(red: 0.25, green: 0.85, blue: 0.4) : (fraction > 0.2 ? Color(red: 0.98, green: 0.78, blue: 0.2) : Color(red: 0.95, green: 0.3, blue: 0.28))
    }
    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55))
                RoundedRectangle(cornerRadius: 5).fill(LinearGradient(colors: [color.opacity(0.95), color.opacity(0.65)], startPoint: .top, endPoint: .bottom))
                    .frame(height: max(0, (height - 6) * fraction)).padding(3)
                    .animation(.easeOut(duration: 0.4), value: fraction)
                RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.25), lineWidth: 1)
            }
            .frame(width: 22, height: height)
            VStack(alignment: .leading, spacing: 0) {
                Text("MAX").font(.system(size: 8, weight: .bold)).foregroundColor(Theme.subtle)
                Spacer(minLength: 0)
                ForEach(0..<7, id: \.self) { _ in
                    Rectangle().fill(Color.white.opacity(0.35)).frame(width: 8, height: 1)
                    Spacer(minLength: 0)
                }
                Text("MIN").font(.system(size: 8, weight: .bold)).foregroundColor(Theme.subtle)
            }
            .frame(height: height)
        }
        .help("Estimated fluid left (\(Int((fraction * 100).rounded())) %). Worked out from fog-on time, not measured in the tank.")
    }
}

/// One fog machine in Live Control.
struct FogMachineCard: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var fog: FogController
    let fixture: Fixture
    @State private var showSettings = false
    @State private var showRefill = false
    @State private var poured = 0.0

    var settings: FogSettings { fixture.fogSettings }

    var body: some View {
        let st = fog.status[fixture.id] ?? FogController.Status()
        let frac = fog.fraction(fixture)
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 6) {
                FogFluidGauge(fraction: frac)
                Text("\(Int((frac * 100).rounded())) %").font(.system(size: 12, weight: .heavy)).foregroundColor(frac > 0.2 ? .white : .red)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "cloud.fog.fill").foregroundColor(st.level > 0 ? .white : Theme.subtle)
                    Text(fixture.name).font(.headline)
                    Spacer()
                    Text(st.label).font(.caption).foregroundColor(st.level > 0 ? .green : Theme.subtle).lineLimit(1)
                }
                Text(String(format: "≈ %.2f L left · about %@ of fog at full output (estimate)", fog.liters(fixture), Self.minutes(fog.minutesLeft(fixture))))
                    .font(.caption).foregroundColor(frac > 0.2 ? Theme.subtle : .red)
                if frac <= 0.2 {
                    Label("Fog fluid is low — top it up before the show", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundColor(.orange)
                }
                HStack(spacing: 8) {
                    // Burst: hold for fog (like the remote's manual button)
                    Text("Hold · Burst")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 110, height: 36)
                        .background(RoundedRectangle(cornerRadius: 8).fill(fog.burstHeld.contains(fixture.id) ? Color.white.opacity(0.35) : Color.white.opacity(0.08)))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { _ in if !fog.burstHeld.contains(fixture.id) { fog.burstHeld.insert(fixture.id) } }
                            .onEnded { _ in fog.burstHeld.remove(fixture.id) })
                        .help("Fog while held")
                    Toggle("Timer", isOn: Binding(get: { fog.timer.contains(fixture.id) }, set: { _ in fog.toggleTimer(fixture.id) }))
                        .toggleStyle(.button)
                        .help("\(Self.secs(settings.timerDuration)) of fog every \(Self.secs(settings.timerInterval))")
                    Toggle("Continuous", isOn: Binding(get: { fog.continuous.contains(fixture.id) }, set: { on in if on { fog.continuous.insert(fixture.id) } else { fog.continuous.remove(fixture.id) } }))
                        .toggleStyle(.button)
                    Toggle("Music", isOn: Binding(get: { settings.musicSync }, set: { v in model.updateFog(fixture.id) { $0.musicSync = v } }))
                        .toggleStyle(.button)
                        .help("Short bursts on the song's drops and big choruses (at most \(Int(settings.maxBurstsPerMinute)) a minute)")
                }
                HStack(spacing: 8) {
                    Button("Tank is full") { fog.tankFull(fixture) }.buttonStyle(PillButtonStyle())
                        .help("Tap after filling the tank: the estimate starts again from full")
                    Button("Refilled…") { poured = (fog.tanks[fixture.id]?.usedSinceFill ?? 0); showRefill = true }.buttonStyle(PillButtonStyle())
                        .help("Tell the app how much you poured in: it learns how much fluid this machine really uses")
                    if !st.warm {
                        Button("It's warm") { fog.markWarm(fixture.id) }.buttonStyle(PillButtonStyle())
                            .help("The machine was already on and heated: skip the warm-up wait")
                    }
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }.buttonStyle(PillButtonStyle())
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
        .sheet(isPresented: $showSettings) { FogSettingsSheet(fixture: fixture).environmentObject(model) }
        .sheet(isPresented: $showRefill) {
            VStack(alignment: .leading, spacing: 12) {
                Text("How much fluid did you pour in?").font(.headline)
                Text(String(format: "The app estimated %.0f ml was used since the last fill. If you poured in a different amount, it adjusts how fast it thinks this machine uses fluid.", (fog.tanks[fixture.id]?.usedSinceFill ?? 0) * 1000))
                    .font(.caption).foregroundColor(Theme.subtle).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Slider(value: $poured, in: 0...max(0.05, settings.tankLiters))
                    Text(String(format: "%.0f ml", poured * 1000)).frame(width: 70)
                }
                HStack {
                    Button("Cancel") { showRefill = false }
                    Spacer()
                    Button("Save") { fog.refilled(fixture, poured: poured, model: model); showRefill = false }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(20).frame(width: 420)
        }
    }

    static func minutes(_ m: Double) -> String { m >= 60 ? String(format: "%.1f h", m / 60) : String(format: "%.0f min", m) }
    static func secs(_ s: Double) -> String { s >= 60 ? String(format: "%.0f min", s / 60) : String(format: "%.0f s", s) }
}

struct FogSettingsSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let fixture: Fixture
    var body: some View {
        let s = model.fixtures.first(where: { $0.id == fixture.id })?.fogSettings ?? fixture.fogSettings
        func bind<T>(_ kp: WritableKeyPath<FogSettings, T>) -> Binding<T> {
            Binding(get: { s[keyPath: kp] }, set: { v in model.updateFog(fixture.id) { $0[keyPath: kp] = v } })
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(fixture.name) · fog settings").font(.headline)
            Picker("How it's connected", selection: bind(\.output)) {
                Text("DMX fog machine (fog amount)").tag("level")
                Text("On / off only (relay or DMX switch)").tag("onOff")
            }
            Stepper(String(format: "Tank size: %.2f L", s.tankLiters), value: bind(\.tankLiters), in: 0.1...10, step: 0.05)
            Stepper(String(format: "Fluid use at full output: %.0f ml/min", s.mlPerMinute), value: bind(\.mlPerMinute), in: 1...200, step: 1)
            Text("A starting guess — it corrects itself when you tell it how much you poured in at a refill.").font(.caption).foregroundColor(Theme.subtle)
            Stepper("Warm-up after switching on: \(FogMachineCard.secs(s.warmupSeconds))", value: bind(\.warmupSeconds), in: 0...900, step: 15)
            Stepper("Longest fog without a break: \(FogMachineCard.secs(s.maxRunSeconds))", value: bind(\.maxRunSeconds), in: 5...600, step: 5)
            Stepper("Then rest: \(FogMachineCard.secs(s.restSeconds))", value: bind(\.restSeconds), in: 5...300, step: 5)
            Divider()
            Stepper("Timer: fog for \(FogMachineCard.secs(s.timerDuration))", value: bind(\.timerDuration), in: 0.5...60, step: 0.5)
            Stepper("every \(FogMachineCard.secs(s.timerInterval))", value: bind(\.timerInterval), in: 5...600, step: 5)
            if s.output == "level" {
                HStack { Text("Fog amount"); Slider(value: bind(\.level), in: 0.05...1); Text("\(Int(s.level * 100)) %").frame(width: 44) }
            }
            Divider()
            Stepper("Music bursts: \(FogMachineCard.secs(s.syncBurstSeconds)) each", value: bind(\.syncBurstSeconds), in: 0.5...10, step: 0.5)
            Stepper("At most \(Int(s.maxBurstsPerMinute)) a minute", value: bind(\.maxBurstsPerMinute), in: 1...10, step: 1)
            Button("Machine just switched on (start warm-up)") { model.fog.machineJustSwitchedOn(fixture.id) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 460)
    }
}

/// Fog section of Live Control.
struct FogPanel: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var fog: FogController
    var body: some View {
        let machines = model.fixtures.filter(\.isFogMachine)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Fog").font(.headline).foregroundColor(Theme.subtle)
                Spacer()
                if !machines.isEmpty {
                    Button("Stop all fog") { fog.stopAll() }.buttonStyle(PillButtonStyle())
                }
            }
            if machines.isEmpty {
                Text("No fog machine yet. In Setup, add a light and pick “Fog machine — DMX” (or “Fog machine — on/off relay” for a fogger without DMX, through a DMX relay or switch pack).")
                    .font(.caption).foregroundColor(Theme.subtle)
            } else {
                ForEach(machines) { fx in FogMachineCard(fog: fog, fixture: fx) }
                Text("Fog stops when the show stops or the DMX device disconnects. The fluid level is an estimate from fog-on time; tap “Tank is full” after filling.")
                    .font(.caption).foregroundColor(Theme.subtle)
            }
        }
    }
}
