import SwiftUI
import SceneKit
import Metal
import AppKit

// MARK: - Graphics & Performance settings (docs/graphics-settings.md)
//
// Stage 1–2 of Joseph's graphics plan: a Settings window (gear icon, ⌘,), settings saved locally per computer
// (UserDefaults: never in sessions or synced files), hardware detection, quality presets with Automatic, and the
// settings the renderer actually honours today. Every control is labelled Implemented / Partial / Planned in the
// window; nothing planned is shown as working. Visual settings never touch DMX output, audio or song timing.

enum GraphicsPreset: String, Codable, CaseIterable, Identifiable {
    case automatic = "Automatic (Recommended)", veryLow = "Very Low", low = "Low", medium = "Medium", high = "High",
         ultra = "Ultra", cinematic = "Cinematic", custom = "Custom"
    var id: String { rawValue }
}

enum AntiAliasing: String, Codable, CaseIterable, Identifiable {
    case off = "Off", x2 = "2×", x4 = "4×"
    var id: String { rawValue }
    var scn: SCNAntialiasingMode { self == .off ? .none : (self == .x2 ? .multisampling2X : .multisampling4X) }
}

enum DetailLevel: String, Codable, CaseIterable, Identifiable {
    case veryLow = "Very Low", low = "Low", medium = "Medium", high = "High", ultra = "Ultra"
    var id: String { rawValue }
    var factor: Float { [0.3, 0.5, 0.75, 1.0, 1.3][DetailLevel.allCases.firstIndex(of: self)!] }
}

struct GraphicsSettings: Codable, Equatable {
    var preset: GraphicsPreset = .automatic
    // Display
    var maxFPS: Int = 60                    // 15, 24, 30, 45, 60, 90, 120, 0 = unlimited
    var antialiasing: AntiAliasing = .x4
    var showStatistics = false              // SceneKit's own overlay: FPS, frame time, draw calls, triangles
    // Lighting & effects
    var hdrBloom = true
    var ambientOcclusion = true
    var environmentReflections = true
    var lightPools = true                   // real light sources for fixture pools (dynamic lights)
    // Characters & hair
    var hairDetail: DetailLevel = .high     // card hair density
    var hairSoftEdges = true                // blended second pass for strand tips
    var hairFibers = true                   // flyaways / fuzzy hairline on library hair
    var characterIdle = true                // breathing / idle animation
    // Live performance protection
    var liveReducesGraphics = true          // while a song plays: lighter rendering, never affects audio/DMX timing
    var protectMac = true                   // adaptive protection (PerformanceGuard): on by default, automatic
    /// Settings the adaptive optimiser (planned) must never change.
    var locked: Set<String> = []

    static let key = "graphicsSettings.v1"          // per computer (UserDefaults), never synced

    static func values(for p: GraphicsPreset) -> GraphicsSettings {
        var s = GraphicsSettings(); s.preset = p
        switch p {
        case .veryLow:
            s.maxFPS = 24; s.antialiasing = .off; s.hdrBloom = false; s.ambientOcclusion = false; s.environmentReflections = false
            s.lightPools = false; s.hairDetail = .veryLow; s.hairSoftEdges = false; s.hairFibers = false; s.characterIdle = false
        case .low:
            s.maxFPS = 30; s.antialiasing = .off; s.hdrBloom = false; s.ambientOcclusion = false; s.environmentReflections = false
            s.lightPools = false; s.hairDetail = .low; s.hairSoftEdges = false; s.hairFibers = false
        case .medium:
            s.maxFPS = 30; s.antialiasing = .x2; s.hdrBloom = false; s.ambientOcclusion = false; s.environmentReflections = true
            s.lightPools = true; s.hairDetail = .medium; s.hairSoftEdges = true; s.hairFibers = false
        case .high, .automatic, .custom:
            break
        case .ultra:
            s.maxFPS = 60; s.hairDetail = .ultra
        case .cinematic:
            s.maxFPS = 0; s.hairDetail = .ultra; s.liveReducesGraphics = false
        }
        return s
    }
}

/// Hardware facts and the recommended preset (no modern GPU features assumed: a 2015 iMac with Iris Pro 6200 on
/// Monterey must get a preset it can run).
struct HardwareInfo {
    let model: String, cpu: String, arch: String, cores: Int, memoryGB: Double
    let gpu: String, unifiedMemory: Bool, gpuWorkingSetGB: Double, os: String, display: String, freeDiskGB: Double
    let appleSilicon: Bool, lowPowerGPU: Bool

    static let current: HardwareInfo = {
        func sysctl(_ name: String) -> String {
            var size = 0; sysctlbyname(name, nil, &size, nil, 0)
            guard size > 0 else { return "" }
            var buf = [CChar](repeating: 0, count: size); sysctlbyname(name, &buf, &size, nil, 0)
            return String(cString: buf)
        }
        let dev = MTLCreateSystemDefaultDevice()
        var arm = 0; var sz = MemoryLayout<Int>.size
        sysctlbyname("hw.optional.arm64", &arm, &sz, nil, 0)
        let mem = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        let scr = NSScreen.main.map { s -> String in
            let f = s.frame.size, k = s.backingScaleFactor
            return "\(Int(f.width * k)) × \(Int(f.height * k))"
        } ?? "—"
        let free = ((try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber)?.doubleValue ?? 0) / 1_073_741_824
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let cpu = sysctl("machdep.cpu.brand_string")
        return HardwareInfo(model: sysctl("hw.model"), cpu: cpu.isEmpty ? (arm == 1 ? "Apple Silicon" : "Intel") : cpu,
                            arch: arm == 1 ? "arm64 (Apple Silicon)" : "x86_64 (Intel)", cores: ProcessInfo.processInfo.activeProcessorCount,
                            memoryGB: mem, gpu: dev?.name ?? "No Metal device", unifiedMemory: dev?.hasUnifiedMemory ?? false,
                            gpuWorkingSetGB: Double(dev?.recommendedMaxWorkingSetSize ?? 0) / 1_073_741_824,
                            os: "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", display: scr, freeDiskGB: free,
                            appleSilicon: arm == 1, lowPowerGPU: dev?.isLowPower ?? false)
    }()

    /// Recommended preset from the hardware (the benchmark, when built, will refine it from measured frame rates).
    var recommended: GraphicsPreset {
        if appleSilicon {
            let name = gpu.lowercased()
            if name.contains("max") || name.contains("ultra") { return .ultra }
            if name.contains("pro") || memoryGB >= 16 { return .high }
            return .high
        }
        // Intel: integrated graphics (Iris, HD, UHD) → Low; discrete (AMD) → Medium
        let g = gpu.lowercased()
        if g.contains("intel") || g.contains("iris") { return memoryGB >= 16 ? .low : .veryLow }
        return .medium
    }

    var report: String {
        """
        Computer model: \(model)
        CPU: \(cpu) — \(arch), \(cores) cores
        Memory: \(String(format: "%.0f", memoryGB)) GB
        GPU: \(gpu)\(unifiedMemory ? " (unified memory)" : "")\(lowPowerGPU ? ", integrated" : ""), recommended working set \(String(format: "%.1f", gpuWorkingSetGB)) GB
        OS: \(os)
        Display: \(display)
        Free storage: \(String(format: "%.0f", freeDiskGB)) GB
        Recommended preset: \(recommended.rawValue)
        """
    }
}

final class GraphicsSettingsStore: ObservableObject {
    static let shared = GraphicsSettingsStore()
    @Published var settings: GraphicsSettings { didSet { save() } }

    private init() {
        if let d = UserDefaults.standard.data(forKey: GraphicsSettings.key), let s = GraphicsSettingsStore.decodeTolerant(d) {
            settings = s
        } else {
            // first run on this computer: Automatic = the hardware's recommendation; an older "HQ" off choice is kept
            var s = GraphicsSettings.values(for: HardwareInfo.current.recommended); s.preset = .automatic
            if let hq = UserDefaults.standard.object(forKey: "stageHighQuality") as? Bool, !hq {
                s = GraphicsSettings.values(for: .low); s.preset = .custom
            }
            settings = s
        }
        DispatchQueue.main.async { PerformanceGuard.shared.start() }
    }

    /// Saved settings from an older version (missing newer keys) keep their values; new keys take defaults.
    static func decodeTolerant(_ d: Data) -> GraphicsSettings? {
        if let s = try? JSONDecoder().decode(GraphicsSettings.self, from: d) { return s }
        guard let saved = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let defData = try? JSONEncoder().encode(GraphicsSettings()),
              var merged = try? JSONSerialization.jsonObject(with: defData) as? [String: Any] else { return nil }
        for (k, v) in saved { merged[k] = v }
        guard let md = try? JSONSerialization.data(withJSONObject: merged) else { return nil }
        return try? JSONDecoder().decode(GraphicsSettings.self, from: md)
    }

    private func save() {
        if let d = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(d, forKey: GraphicsSettings.key) }
        MHCharacter.hairDetailFactor = effective.hairDetail.factor
        NotificationCenter.default.post(name: .graphicsSettingsChanged, object: nil)
    }

    /// The values chosen (Automatic resolves to the recommended preset's values), before adaptive protection.
    var chosen: GraphicsSettings {
        guard settings.preset == .automatic else { return settings }
        var s = GraphicsSettings.values(for: HardwareInfo.current.recommended)
        s.showStatistics = settings.showStatistics; s.locked = settings.locked; s.preset = .automatic
        s.protectMac = settings.protectMac
        return s
    }
    /// The values in force: the chosen ones, lightened by adaptive protection while the Mac is working hard.
    var effective: GraphicsSettings { PerformanceGuard.shared.adjust(chosen) }

    func apply(_ p: GraphicsPreset) {
        if p == .custom { settings.preset = .custom; return }
        var s = GraphicsSettings.values(for: p == .automatic ? HardwareInfo.current.recommended : p)
        s.preset = p; s.showStatistics = settings.showStatistics; s.locked = settings.locked
        settings = s
    }

    /// Change one value: the preset becomes Custom (other settings untouched).
    func set<T>(_ kp: WritableKeyPath<GraphicsSettings, T>, _ v: T) {
        var s = settings.preset == .automatic ? chosen : settings
        s[keyPath: kp] = v; s.preset = .custom
        settings = s
    }

    func exportProfile() {
        let p = NSSavePanel(); p.nameFieldStringValue = "DMX Studio Graphics Profile.json"
        guard p.runModal() == .OK, let url = p.url, let d = try? JSONEncoder().encode(settings) else { return }
        try? d.write(to: url)
    }
    func importProfile() {
        let p = NSOpenPanel(); p.allowedFileTypes = ["json"]
        guard p.runModal() == .OK, let url = p.url, let d = try? Data(contentsOf: url),
              let s = GraphicsSettingsStore.decodeTolerant(d) else { return }
        settings = s
    }
    func exportDiagnostics() {
        let p = NSSavePanel(); p.nameFieldStringValue = "DMX Studio Diagnostics.txt"
        guard p.runModal() == .OK, let url = p.url else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let s = (try? enc.encode(effective)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let pg = PerformanceGuard.shared
        let text = "DMX Studio diagnostics\n\(Date())\n\n\(HardwareInfo.current.report)\n\nAdaptive protection: \(pg.statusLine)\n" +
            pg.events.joined(separator: "\n") + "\n\nGraphics settings in force:\n\(s)\n"
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

extension Notification.Name { static let graphicsSettingsChanged = Notification.Name("graphicsSettingsChanged") }

// MARK: - Settings window

enum SettingsCategory: String, CaseIterable, Identifiable {
    case general = "General", graphics = "Graphics & Performance", characters = "Characters & Animation", audio = "Audio",
         dmx = "DMX & Lighting", display = "Display", assets = "Asset Library & Storage", remote = "Remote Devices",
         advanced = "Advanced", diagnostics = "Diagnostics"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "gearshape"; case .graphics: return "sparkles.tv"; case .characters: return "person.crop.circle"
        case .audio: return "speaker.wave.2"; case .dmx: return "lightbulb"; case .display: return "display"
        case .assets: return "externaldrive"; case .remote: return "iphone"; case .advanced: return "wrench.and.screwdriver"
        case .diagnostics: return "stethoscope"
        }
    }
}

/// Open the Settings window (macOS 12 calls it Preferences, 13+ Settings).
func openAppSettings() {
    if #available(macOS 13, *) { NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) }
    else { NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil) }
    NSApp.activate(ignoringOtherApps: true)
}

private struct StatusTag: View {
    let text: String
    var body: some View {
        let color: Color = text == "Implemented" ? .green : (text == "Partial" ? .orange : .gray)
        Text(text).font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.2))).foregroundColor(color)
    }
}

struct SettingsRootView: View {
    @ObservedObject private var store = GraphicsSettingsStore.shared
    @State private var category: SettingsCategory = .graphics

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsCategory.allCases, selection: Binding(get: { category }, set: { if let c = $0 { category = c } })) { c in
                Label(c.rawValue, systemImage: c.icon).tag(c)
            }
            .listStyle(.sidebar).frame(width: 220)
            Divider()
            ScrollView { content.padding(20).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .frame(width: 820, height: 600)
    }

    private func row<V: View>(_ title: String, _ status: String, _ note: String? = nil, @ViewBuilder control: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack { Text(title); StatusTag(text: status); Spacer(); control() }
            if let note { Text(note).font(.caption).foregroundColor(.secondary) }
        }
        .padding(.vertical, 4)
    }

    private func planned(_ items: [String], note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note).font(.callout).foregroundColor(.secondary)
            ForEach(items, id: \.self) { i in HStack { Text(i); StatusTag(text: "Planned") } }
        }
    }

    @ViewBuilder private var content: some View {
        let s = store.effective
        switch category {
        case .graphics:
            VStack(alignment: .leading, spacing: 10) {
                Text("Graphics & Performance").font(.title2.bold())
                Text("Saved on this computer only, so the iMac and the MacBook can use different settings with the same projects. Visual settings never change the DMX values sent to real lights, audio or song timing.")
                    .font(.callout).foregroundColor(.secondary)
                row("Quality preset", "Implemented", "Recommended for this computer: \(HardwareInfo.current.recommended.rawValue). Changing any setting below switches to Custom.") {
                    Picker("", selection: Binding(get: { store.settings.preset }, set: { store.apply($0) })) {
                        ForEach(GraphicsPreset.allCases) { Text($0.rawValue).tag($0) }
                    }.frame(width: 230)
                }
                HStack {
                    Button("Restore Recommended Settings") { store.apply(.automatic) }
                    Button("Reset to Defaults") { store.settings = GraphicsSettings() }
                    Spacer()
                    Button("Export Profile…") { store.exportProfile() }
                    Button("Import Profile…") { store.importProfile() }
                }
                Divider()
                Text("Lighting & effects").font(.headline)
                row("Bloom and HDR", "Implemented") { Toggle("", isOn: Binding(get: { s.hdrBloom }, set: { store.set(\.hdrBloom, $0) })).labelsHidden() }
                row("Ambient occlusion", "Implemented") { Toggle("", isOn: Binding(get: { s.ambientOcclusion }, set: { store.set(\.ambientOcclusion, $0) })).labelsHidden() }
                row("Environment reflections", "Implemented") { Toggle("", isOn: Binding(get: { s.environmentReflections }, set: { store.set(\.environmentReflections, $0) })).labelsHidden() }
                row("Dynamic light pools", "Implemented", "Real light sources for the pools under fixtures. Off: fixture beams still show.") {
                    Toggle("", isOn: Binding(get: { s.lightPools }, set: { store.set(\.lightPools, $0) })).labelsHidden()
                }
                row("Adaptive protection (recommended)", "Implemented",
                    "Automatic: watches CPU, memory, graphics memory and heat, and lightens the visuals before the Mac is overloaded, with safe limits it never exceeds. Never affects DMX, audio or timing.") {
                    Toggle("", isOn: Binding(get: { store.settings.protectMac }, set: { v in var x = store.settings; x.protectMac = v; store.settings = x })).labelsHidden()
                }
                SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { _ in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(PerformanceGuard.shared.statusLine).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        ForEach(PerformanceGuard.shared.events.prefix(4), id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                row("Lighter rendering during a show", "Implemented", "While a song plays, effects drop to keep playback and DMX smooth (they never depend on the frame rate).") {
                    Toggle("", isOn: Binding(get: { s.liveReducesGraphics }, set: { store.set(\.liveReducesGraphics, $0) })).labelsHidden()
                }
                Divider()
                Text("Not built yet").font(.headline)
                planned(["Texture resolution per asset type (hair, skin, clothing, venue …)", "Shadow resolution and distance", "Volumetric beams, haze and particles quality",
                         "Level of detail (LOD 0–4) for characters and venues", "Performance benchmark",
                         "Mode-specific profiles (Character Creator, Venue Designer, Live, Cinematic, Background)"],
                        note: "These are part of the plan in docs/graphics-settings.md and will appear here as each stage lands.")
            }
        case .characters:
            VStack(alignment: .leading, spacing: 10) {
                Text("Characters & Animation").font(.title2.bold())
                Text("Lower quality never changes a character's body, face, hairstyle or clothing choices — only how much detail is drawn.").font(.callout).foregroundColor(.secondary)
                row("Hair card density", "Implemented", "DMX card hairstyles: fewer cards on lower settings, same shape and colour.") {
                    Picker("", selection: Binding(get: { s.hairDetail }, set: { store.set(\.hairDetail, $0) })) {
                        ForEach(DetailLevel.allCases) { Text($0.rawValue).tag($0) }
                    }.frame(width: 140)
                }
                row("Soft hair edges", "Implemented", "Blended strand tips (a second hair pass).") {
                    Toggle("", isOn: Binding(get: { s.hairSoftEdges }, set: { store.set(\.hairSoftEdges, $0) })).labelsHidden()
                }
                row("Flyaways and fuzzy hairline", "Implemented", "On library hairstyles.") {
                    Toggle("", isOn: Binding(get: { s.hairFibers }, set: { store.set(\.hairFibers, $0) })).labelsHidden()
                }
                row("Idle animation (breathing, weight shift)", "Partial", "Applies to characters built after the change.") {
                    Toggle("", isOn: Binding(get: { s.characterIdle }, set: { store.set(\.characterIdle, $0) })).labelsHidden()
                }
                Divider()
                planned(["Hair texture resolution", "Hair physics, wind and collision", "Body / face mesh complexity", "Skin shading and subsurface scattering",
                         "Cloth simulation and fabric wrinkles", "Character shadows", "Animation update frequency"], note: "Planned:")
            }
        case .display:
            VStack(alignment: .leading, spacing: 10) {
                Text("Display").font(.title2.bold())
                row("Maximum frame rate", "Implemented") {
                    Picker("", selection: Binding(get: { s.maxFPS }, set: { store.set(\.maxFPS, $0) })) {
                        ForEach([15, 24, 30, 45, 60, 90, 120, 0], id: \.self) { Text($0 == 0 ? "Unlimited" : "\($0) FPS").tag($0) }
                    }.frame(width: 140)
                }
                row("Anti-aliasing", "Implemented") {
                    Picker("", selection: Binding(get: { s.antialiasing }, set: { store.set(\.antialiasing, $0) })) {
                        ForEach(AntiAliasing.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).frame(width: 160)
                }
                row("Performance overlay", "Implemented", "SceneKit's statistics on the stage view: frame rate, frame time, draw calls, triangles.") {
                    Toggle("", isOn: Binding(get: { store.settings.showStatistics }, set: { store.settings.showStatistics = $0 })).labelsHidden()
                }
                row("Full screen", "Implemented", "View ▸ Toggle Full Screen (⌃⌘F).") { EmptyView() }
                Divider()
                planned(["Render resolution scaling (25–200 %)", "Dynamic resolution", "VSync and background frame-rate limit", "Texture / anisotropic filtering"], note: "Planned:")
            }
        case .diagnostics:
            VStack(alignment: .leading, spacing: 10) {
                Text("Diagnostics").font(.title2.bold())
                Text(HardwareInfo.current.report).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                HStack { Button("Export Diagnostic Report…") { store.exportDiagnostics() }; StatusTag(text: "Implemented") }
                row("Performance overlay", "Implemented") {
                    Toggle("", isOn: Binding(get: { store.settings.showStatistics }, set: { store.settings.showStatistics = $0 })).labelsHidden()
                }
                Divider()
                planned(["CPU / GPU / memory meters", "Audio latency and DMX update rate in the overlay", "Benchmark results"], note: "Planned:")
            }
        case .general:
            VStack(alignment: .leading, spacing: 10) {
                Text("General").font(.title2.bold())
                Text("Updates: DMX Studio checks for updates at launch (DMX Studio ▸ Check for Updates…).").foregroundColor(.secondary)
                planned(["Startup behaviour", "Language and units"], note: "Planned:")
            }
        case .audio:
            planned(["Output device and buffer size", "Audio latency report"], note: "Audio settings live in the playback and stems screens today; they'll move here.")
        case .dmx:
            planned(["Output interface and universe", "Refresh rate"], note: "DMX output is set up in Setup ▸ Lights today. Graphics settings never change DMX values.")
        case .assets:
            planned(["Library location and cache size", "Texture variants (1K / 2K / 4K) per asset", "Clear local texture cache"], note: "Planned:")
        case .remote:
            planned(["iPhone / iPad remote pairing"], note: "Planned:")
        case .advanced:
            planned(["Renderer options for testing", "Reset all settings"], note: "Planned:")
        }
    }
}
