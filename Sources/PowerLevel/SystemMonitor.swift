import Foundation
import Darwin
import AppKit
import AVFoundation
import IOKit.ps

/// A process shown on the scouter, ranked by CPU.
struct Enemy: Identifiable {
    let id: pid_t
    let name: String
    let cpuPercent: Double      // share of the whole machine, 0-100 (same scale as the main power level)
    let memoryBytes: UInt64
    let startTime: UInt64       // process start (epoch seconds), guards against PID reuse before a kill
    let icon: NSImage?

    var powerLevel: Int { Int(cpuPercent * PowerScale.perPercent) }
}

/// Samples CPU, memory, thermal state and top processes every 2 seconds.
/// Uses only public Mach / libproc APIs, no root needed.
@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var cpuPercent: Double = 0
    @Published private(set) var memoryUsed: UInt64 = 0
    @Published private(set) var thermal: ProcessInfo.ThermalState = .nominal
    /// Bytes per second over the last sample, summed across the Ethernet / Wi-Fi interfaces.
    @Published private(set) var downloadRate: Double = 0
    @Published private(set) var uploadRate: Double = 0
    /// Battery charge, or nil on a Mac without one.
    @Published private(set) var battery: (percent: Int, charging: Bool)?
    @Published private(set) var enemies: [Enemy] = []
    @Published private(set) var history: [Int] = []
    @Published var lastMessage: String?
    @Published var shoutEnabled: Bool = UserDefaults.standard.object(forKey: "shoutEnabled") as? Bool ?? false {
        didSet { UserDefaults.standard.set(shoutEnabled, forKey: "shoutEnabled") }
    }
    /// Seconds between samples.
    @Published var refreshInterval: Double = UserDefaults.standard.object(forKey: "refreshInterval") as? Double ?? 2 {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: "refreshInterval")
            startTimer()
        }
    }
    @Published var enemyCount: Int = UserDefaults.standard.object(forKey: "enemyCount") as? Int ?? 6 {
        didSet { UserDefaults.standard.set(enemyCount, forKey: "enemyCount") }
    }
    @Published var showNumber: Bool = UserDefaults.standard.object(forKey: "showNumber") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showNumber, forKey: "showNumber") }
    }

    @Published var showNetwork: Bool = UserDefaults.standard.object(forKey: "showNetwork") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showNetwork, forKey: "showNetwork") }
    }

    let memoryTotal = ProcessInfo.processInfo.physicalMemory
    static let historyLength = 60

    var powerLevel: Int { Int(cpuPercent * PowerScale.perPercent) }
    var form: PowerForm { PowerForm(level: powerLevel) }

    private var timer: Timer?
    private var prevTicks: (busy: UInt64, total: UInt64)?
    private var prevProcTimes: [pid_t: UInt64] = [:]
    private var prevSampleTime: UInt64 = 0
    private var iconCache: [pid_t: NSImage] = [:]
    private var prevNet: [String: (rx: UInt32, tx: UInt32)] = [:]
    private var prevNetTime = Date.distantPast
    private let speech = AVSpeechSynthesizer()
    private var lastShout = Date.distantPast
    private var wasOver9000 = false

    init() {
        sample()
        startTimer()
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: min(max(refreshInterval, 1), 10), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        RunLoop.main.add(t, forMode: .common)   // keep ticking while the popover is open
        timer = t
    }

    // MARK: - Sampling

    private func sample() {
        if let ticks = Self.cpuTicks() {
            if let prev = prevTicks, ticks.total > prev.total, ticks.busy >= prev.busy {
                cpuPercent = Double(ticks.busy - prev.busy) / Double(ticks.total - prev.total) * 100
            }
            prevTicks = ticks
        }
        memoryUsed = Self.memoryUsed()
        thermal = ProcessInfo.processInfo.thermalState
        sampleNetwork()
        sampleBattery()
        sampleEnemies()

        history.append(powerLevel)
        if history.count > Self.historyLength {
            history.removeFirst(history.count - Self.historyLength)
        }
        checkOver9000()
    }

    private func sampleBattery() {
        let now = Self.batteryState()
        let wasLow = battery.map { Self.beans(for: $0.percent) <= 1 && !$0.charging } ?? false
        if let now, Self.beans(for: now.percent) <= 1, !now.charging, !wasLow {
            lastMessage = "Last senzu bean! Plug in."
        }
        battery = now
    }

    /// Five beans, 20% each, rounded up so any charge at all still shows one.
    static func beans(for percent: Int) -> Int { min(max((percent + 19) / 20, 0), 5) }

    private static func batteryState() -> (percent: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() else { return nil }
        for source in list as [AnyObject] {
            guard let info = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = info[kIOPSCurrentCapacityKey] as? Int,
                  let capacity = info[kIOPSMaxCapacityKey] as? Int, capacity > 0 else { continue }
            return (current * 100 / capacity, info[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
        }
        return nil
    }

    private func sampleNetwork() {
        let now = Date()
        let counters = Self.networkCounters()
        let elapsed = now.timeIntervalSince(prevNetTime)
        if !prevNet.isEmpty, elapsed > 0.2 {
            var rx: UInt64 = 0, tx: UInt64 = 0
            for (name, cur) in counters {
                guard let old = prevNet[name] else { continue }
                // 32-bit counters wrap; a jump of over 2 GB in one sample is a reset, not traffic.
                let dr = cur.rx &- old.rx, dt = cur.tx &- old.tx
                if dr < 1 << 31 { rx += UInt64(dr) }
                if dt < 1 << 31 { tx += UInt64(dt) }
            }
            downloadRate = Double(rx) / elapsed
            uploadRate = Double(tx) / elapsed
        }
        prevNet = counters
        prevNetTime = now
    }

    /// Byte counters per `en*` interface (Ethernet, Wi-Fi). VPN and loopback are skipped so traffic isn't counted twice.
    private static func networkCounters() -> [String: (rx: UInt32, tx: UInt32)] {
        var result: [String: (rx: UInt32, tx: UInt32)] = [:]
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return result }
        defer { freeifaddrs(head) }
        var cursor = head
        while let entry = cursor {
            let ifa = entry.pointee
            cursor = ifa.ifa_next
            guard let addr = ifa.ifa_addr, Int32(addr.pointee.sa_family) == AF_LINK, let data = ifa.ifa_data else { continue }
            let name = String(cString: ifa.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            result[name] = (stats.ifi_ibytes, stats.ifi_obytes)
        }
        return result
    }

    /// "1.2 MB/s" for the popover, or "1.2M" when `compact` (menu bar).
    static func rate(_ bytesPerSecond: Double, compact: Bool = false) -> String {
        let kb = bytesPerSecond / 1000
        let (value, unit): (String, String) = kb < 1000
            ? (String(format: "%.0f", kb), "K")
            : kb < 1_000_000 ? (String(format: "%.1f", kb / 1000), "M") : (String(format: "%.1f", kb / 1_000_000), "G")
        return compact ? value + unit : "\(value) \(unit)B/s"
    }

    private static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        return (user + system + nice, user + system + idle + nice)
    }

    /// Same formula as Activity Monitor's "Memory Used": app memory + wired + compressed.
    private static func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let page = UInt64(vm_kernel_page_size)
        let appPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = appPages > purgeable ? appPages - purgeable : 0
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
    }

    private func sampleEnemies() {
        let now = mach_absolute_time()
        let wall = prevSampleTime > 0 ? now - prevSampleTime : 0

        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard found > 0 else { return }

        let cores = Double(max(ProcessInfo.processInfo.activeProcessorCount, 1))
        var times: [pid_t: UInt64] = [:]
        var ranked: [(pid: pid_t, cpu: Double, mem: UInt64)] = []

        for pid in pids.prefix(Int(found)) where pid > 0 {
            var info = rusage_info_v2()
            let rc = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
                }
            }
            guard rc == 0 else { continue }
            // CPU time and mach_absolute_time share units on both Intel and Apple Silicon,
            // so the ratio is the CPU share without a timebase conversion.
            let cpuTime = info.ri_user_time + info.ri_system_time
            times[pid] = cpuTime
            if wall > 0, let prev = prevProcTimes[pid], cpuTime >= prev {
                ranked.append((pid, Double(cpuTime - prev) / Double(wall) * 100 / cores, info.ri_phys_footprint))
            }
        }
        prevProcTimes = times
        iconCache = iconCache.filter { times[$0.key] != nil }
        prevSampleTime = now

        enemies = ranked
            .sorted { $0.cpu > $1.cpu }
            .prefix(max(enemyCount, 1))
            .map { entry in
                let app = NSRunningApplication(processIdentifier: entry.pid)
                return Enemy(
                    id: entry.pid,
                    name: app?.localizedName ?? Self.processName(entry.pid),
                    cpuPercent: entry.cpu,
                    memoryBytes: entry.mem,
                    startTime: Self.startTime(entry.pid),
                    icon: smallIcon(for: app, pid: entry.pid))
            }
    }

    /// App icons are large multi-size images; draw a 32 px copy once per process instead of every tick.
    private func smallIcon(for app: NSRunningApplication?, pid: pid_t) -> NSImage? {
        if let cached = iconCache[pid] { return cached }
        guard let icon = app?.icon else { return nil }
        let side = 32
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: NSSize(width: 16, height: 16))
        small.addRepresentation(rep)
        iconCache[pid] = small
        return small
    }

    private static func processName(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            return (String(cString: buffer) as NSString).lastPathComponent
        }
        return "pid \(pid)"
    }

    private static func startTime(_ pid: pid_t) -> UInt64 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return 0 }
        return info.pbi_start_tvsec
    }

    // MARK: - IT'S OVER 9000

    private func checkOver9000() {
        let over = powerLevel > PowerScale.over9000
        if over, !wasOver9000, shoutEnabled, Date().timeIntervalSince(lastShout) > 120 {
            lastShout = Date()
            let utterance = AVSpeechUtterance(string: "It's over nine thousand!")
            utterance.rate = 0.55
            utterance.pitchMultiplier = 1.3
            speech.speak(utterance)
        }
        wasOver9000 = over
    }

    // MARK: - Ki blast (terminate a process)

    /// Never signalled: killing these logs you out or hangs macOS.
    private static let untouchable: Set<String> = [
        "kernel_task", "launchd", "WindowServer", "loginwindow", "opendirectoryd",
        "securityd", "configd", "coreservicesd",
    ]

    func blast(_ enemy: Enemy, force: Bool) {
        guard enemy.id > 1, enemy.id != getpid() else {
            lastMessage = "\(enemy.name) can't be defeated."
            return
        }
        guard !Self.untouchable.contains(Self.processName(enemy.id)) else {
            lastMessage = "\(enemy.name) holds the universe together. Leave it."
            return
        }
        guard enemy.startTime != 0, Self.startTime(enemy.id) == enemy.startTime else {
            lastMessage = "\(enemy.name) already left the battlefield."
            return
        }
        if kill(enemy.id, force ? SIGKILL : SIGTERM) == 0 {
            lastMessage = force ? "\(enemy.name) was obliterated." : "Ki blast hit \(enemy.name)."
        } else if errno == EPERM {
            lastMessage = "\(enemy.name) is too strong (system process)."
        } else {
            lastMessage = "\(enemy.name) dodged: \(String(cString: strerror(errno)))"
        }
    }
}
