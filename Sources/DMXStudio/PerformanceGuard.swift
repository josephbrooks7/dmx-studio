import Foundation
import Darwin
import Metal

/// Keeps DMX Studio from overloading the Mac (Joseph: "detect the CPU usage while you're using it so that it doesn't
/// keep crashing the computer").
///
/// Every second it measures the app's own CPU use (share of the whole machine), its memory footprint, the Mac's
/// thermal state and the system's memory-pressure warnings. When the Mac is working too hard it steps the *visuals*
/// down — venue and background first, performers next, the DMX fixtures' light show never — one level at a time, and steps
/// back up after a calm stretch. It never touches DMX output, audio or song timing.
///
/// Always on by default and fully automatic (Joseph: "it needs to adjust based on the available CPU and RAM
/// automatically … a certain maximum that it allows for so that it doesn't crash"). Hard ceilings, worked out from
/// this Mac's own memory and graphics chip, are never exceeded: near them the visuals drop and new characters are
/// built with lighter hair. During a show the thresholds are stricter.
///
/// Levels: 0 normal · 1 lighter · 2 much lighter · 3 emergency (lowest visuals until the Mac recovers).
final class PerformanceGuard {
    static let shared = PerformanceGuard()

    private(set) var level = 0
    private(set) var cpuPercent: Double = 0          // this app, % of the whole machine (all cores)
    private(set) var memoryMB: Double = 0            // this app's footprint
    private(set) var thermal: ProcessInfo.ThermalState = .nominal
    private(set) var memoryPressure = 0              // 0 normal, 1 warning, 2 critical (system-wide)
    private(set) var systemCPUPercent: Double = 0    // the whole Mac
    private(set) var freeMemoryMB: Double = 0        // free + reclaimable memory on the whole Mac
    private(set) var gpuMB: Double = 0               // graphics memory this app has allocated
    var showRunning = false                          // a song is playing: stricter thresholds

    /// Hard ceilings for this Mac. The app's memory: half of RAM, leaving at least 3 GB for macOS and other apps
    /// (never below 1.5 GB). Graphics memory: 85 % of what macOS recommends for this app.
    lazy var memoryCeilingMB: Double = max(1536, min(totalMemoryMB * 0.5, totalMemoryMB - 3072))
    let gpuCeilingMB: Double = {
        guard let d = MTLCreateSystemDefaultDevice() else { return 1024 }
        return Double(d.recommendedMaxWorkingSetSize) / 1_048_576 * 0.85
    }()
    private let device = MTLCreateSystemDefaultDevice()
    private var lastTicks: (busy: UInt64, total: UInt64) = (0, 0)
    private(set) var events: [String] = []           // recent level changes, for Settings and diagnostics

    let totalMemoryMB = Double(ProcessInfo.processInfo.physicalMemory) / 1_048_576
    private let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
    private var timer: DispatchSourceTimer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var lastCPU: Double = 0, lastWall: Double = 0
    private var hotSeconds = 0, calmSeconds = 0

    private init() {}

    func start() {
        guard timer == nil else { return }
        lastCPU = Self.cpuSeconds(); lastWall = Self.now()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.sample() }
        t.resume(); timer = t
        let p = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        p.setEventHandler { [weak self, weak p] in
            guard let self = self, let ev = p?.data else { return }
            self.memoryPressure = ev.contains(.critical) ? 2 : (ev.contains(.warning) ? 1 : 0)
            if self.memoryPressure == 2 { self.setLevel(3, "the Mac is critically low on memory") }
            else if self.memoryPressure == 1 { self.setLevel(max(self.level, 2), "the Mac is running low on memory") }
        }
        p.resume(); pressureSource = p
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sample()
        }
    }

    private var enabled: Bool { GraphicsSettingsStore.shared.settings.protectMac }

    private func sample() {
        let cpu = Self.cpuSeconds(), wall = Self.now()
        let dw = max(0.001, wall - lastWall)
        cpuPercent = max(0, (cpu - lastCPU) / dw / cores * 100)
        lastCPU = cpu; lastWall = wall
        memoryMB = Self.footprintMB()
        thermal = ProcessInfo.processInfo.thermalState
        freeMemoryMB = Self.freeMemoryMB()
        gpuMB = Double(device?.currentAllocatedSize ?? 0) / 1_048_576
        let ticks = Self.cpuTicks()
        if lastTicks.total > 0, ticks.total > lastTicks.total {
            systemCPUPercent = Double(ticks.busy - lastTicks.busy) / Double(ticks.total - lastTicks.total) * 100
        }
        lastTicks = ticks
        guard enabled else { if level != 0 { setLevel(0, "protection turned off") }; return }

        // what counts as "working too hard" (stricter while a show is running)
        let strict: Double = showRunning ? 0.8 : 1
        let memUse = memoryMB / memoryCeilingMB, gpuUse = gpuMB / max(1, gpuCeilingMB)
        let freeShare = freeMemoryMB / max(1, totalMemoryMB)
        var want = 0
        var why = ""
        func need(_ l: Int, _ w: String) { if l > want { want = l; why = w } }
        if cpuPercent > 55 * strict { need(1, "high CPU (\(Int(cpuPercent)) %)") }
        if cpuPercent > 75 * strict { need(2, "very high CPU (\(Int(cpuPercent)) %)") }
        if systemCPUPercent > 85 * strict { need(1, "the Mac is busy (\(Int(systemCPUPercent)) % CPU)") }
        if systemCPUPercent > 95 { need(2, "the Mac is fully loaded (\(Int(systemCPUPercent)) % CPU)") }
        if memUse > 0.7 * strict { need(1, "memory at \(Int(memUse * 100)) % of the safe limit") }
        if memUse > 0.85 * strict { need(2, "memory at \(Int(memUse * 100)) % of the safe limit") }
        if memUse > 0.95 { need(3, "memory at the safe limit (\(Int(memoryMB)) MB)") }
        if gpuUse > 0.75 * strict { need(1, "graphics memory at \(Int(gpuUse * 100)) % of the safe limit") }
        if gpuUse > 0.9 { need(2, "graphics memory at \(Int(gpuUse * 100)) % of the safe limit") }
        if gpuUse > 1.0 { need(3, "graphics memory over the safe limit") }
        if freeShare < 0.12 { need(1, "the Mac is low on free memory") }
        if freeShare < 0.06 { need(2, "the Mac is very low on free memory") }
        switch thermal {
        case .serious: if want < 2 { want = 2; why = "the Mac is running hot" }
        case .critical: want = 3; why = "the Mac is overheating"
        case .fair: if want < 1 { want = 1; why = "the Mac is warming up" }
        default: break
        }
        if memoryPressure == 2 { want = 3; why = "the Mac is critically low on memory" }

        if want > level {
            // step up after 3 hot seconds in a row (a brief spike, like loading a song, is fine); heat and memory at once
            hotSeconds += 1; calmSeconds = 0
            if hotSeconds >= 3 || want == 3 || thermal == .critical { setLevel(min(3, level + 1 + (want == 3 ? 3 : 0)), why); hotSeconds = 0 }
        } else if want < level {
            // step back up in quality only after 30 calm seconds, one level at a time
            calmSeconds += 1; hotSeconds = 0
            if calmSeconds >= 30 { setLevel(level - 1, "the Mac has calmed down"); calmSeconds = 0 }
        } else { hotSeconds = 0; calmSeconds = 0 }
    }

    private func setLevel(_ l: Int, _ why: String) {
        let n = max(0, min(3, l))
        guard n != level else { return }
        let names = ["normal visuals", "lighter visuals", "much lighter visuals", "lowest visuals (emergency)"]
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        events.insert("\(f.string(from: Date()))  \(names[n]) — \(why)", at: 0)
        if events.count > 40 { events.removeLast() }
        level = n
        NotificationCenter.default.post(name: .graphicsSettingsChanged, object: nil)
    }

    /// The visual settings with this level's reductions (locked settings are never changed).
    func adjust(_ s: GraphicsSettings) -> GraphicsSettings {
        guard enabled, level > 0 else { return s }
        var g = s
        func lock(_ k: String) -> Bool { s.locked.contains(k) }
        // Priority (Joseph): 1 the DMX fixtures putting on the show — their beams, glow and light pools always render;
        // 2 the performers; 3 everything else (venue, background, ambient light, reflections), which gives way first.
        //   level 1: venue reflections, ambient occlusion, lighter smoothing
        //   level 2: no smoothing, frame rate 30
        //   level 3: performers' extras (soft hair edges, idle, hair motion), frame rate 24, and last the glow
        // Light pools are never switched off by protection.
        if !lock("environmentReflections") { g.environmentReflections = false }
        if !lock("ambientOcclusion") { g.ambientOcclusion = false }
        if !lock("antialiasing"), g.antialiasing == .x4 { g.antialiasing = .x2 }
        if level >= 2 {
            if !lock("antialiasing") { g.antialiasing = .off }
            if !lock("maxFPS") { g.maxFPS = g.maxFPS == 0 ? 30 : min(g.maxFPS, 30) }
        }
        if level >= 3 {
            if !lock("hairSoftEdges") { g.hairSoftEdges = false }
            if !lock("characterIdle") { g.characterIdle = false }
            if !lock("maxFPS") { g.maxFPS = min(g.maxFPS, 24) }
            if !lock("hdrBloom") { g.hdrBloom = false }
        }
        return g
    }

    /// Hair detail for characters built now (1 = as set): lighter while the Mac is busy, and on Macs with less memory,
    /// so a stage full of long hair stays inside the ceilings. Existing characters are never rebuilt for this (a
    /// rebuild is itself heavy work).
    var hairBudget: Float {
        let ram: Float = totalMemoryMB <= 8200 ? 0.6 : (totalMemoryMB <= 16500 ? 0.85 : 1)
        let busy: Float = enabled ? [1, 1, 0.75, 0.45][level] : 1          // characters lighten only at levels 2–3
        return ram * busy
    }

    /// Performers' extras (hair motion) pause only at the last level: the room gives way first, the lights never.
    var pauseExtras: Bool { enabled && level >= 3 }

    var statusLine: String {
        let th: String
        switch thermal { case .nominal: th = "cool"; case .fair: th = "warm"; case .serious: th = "hot"; case .critical: th = "overheating"; @unknown default: th = "?" }
        return "App CPU \(Int(cpuPercent)) % · Mac CPU \(Int(systemCPUPercent)) % · memory \(Int(memoryMB)) / \(Int(memoryCeilingMB)) MB safe limit · " +
            "graphics \(Int(gpuMB)) / \(Int(gpuCeilingMB)) MB · free \(Int(freeMemoryMB)) MB · Mac \(th) · " +
            ["normal visuals", "lighter visuals", "much lighter visuals", "lowest visuals"][level]
    }

    // MARK: measurements
    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }
    private static func cpuSeconds() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec) + Double(u.ru_utime.tv_usec) / 1e6 + Double(u.ru_stime.tv_sec) + Double(u.ru_stime.tv_usec) / 1e6
    }
    private static func cpuTicks() -> (busy: UInt64, total: UInt64) {
        var load = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        let u = UInt64(load.cpu_ticks.0), s = UInt64(load.cpu_ticks.1), i = UInt64(load.cpu_ticks.2), n = UInt64(load.cpu_ticks.3)
        return (u + s + n, u + s + n + i)
    }
    private static func freeMemoryMB() -> Double {
        var st = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &st) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        var page: vm_size_t = 0; host_page_size(mach_host_self(), &page)
        let pages = UInt64(st.free_count) + UInt64(st.inactive_count) + UInt64(st.purgeable_count)
        return Double(pages) * Double(page) / 1_048_576
    }
    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
