import AppKit
import Darwin
import IOKit

struct ProcessSample: Equatable, Sendable {
    var pid: pid_t
    var parent: pid_t
    /// The app macOS holds responsible for this process, or the process itself.
    var responsible: pid_t
    var started: UInt64
    var name: String
    /// Energy billed so far in nanojoules. Nil when macOS will not share another user's process.
    var energy: UInt64?
}

struct ProcessSnapshot: Equatable, Sendable {
    var time: TimeInterval
    var samples: [pid_t: ProcessSample]
}

struct RunningAppInfo: Equatable, Sendable {
    var pid: pid_t
    var name: String
    var bundleID: String?
    var regular: Bool
    var background: Bool
}

/// Reads the kernel's per-process energy counters. They need no privileges for
/// the user's own processes and are only populated on Apple silicon.
enum ProcessEnergy {
    private typealias ResponsibleLookup = @convention(c) (pid_t) -> pid_t

    private static let responsibleLookup: ResponsibleLookup? = {
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        return unsafeBitCast(symbol, to: ResponsibleLookup.self)
    }()

    static let isSupported: Bool = (energy(of: getpid()) ?? 0) > 0

    static func snapshot() -> ProcessSnapshot {
        var samples: [pid_t: ProcessSample] = [:]
        for pid in allPIDs() {
            guard let info = info(of: pid) else { continue }
            let responsible = responsibleLookup?(pid) ?? pid
            samples[pid] = ProcessSample(
                pid: pid,
                parent: pid_t(bitPattern: info.pbi_ppid),
                responsible: responsible > 0 ? responsible : pid,
                started: startStamp(info),
                name: name(info),
                energy: energy(of: pid)
            )
        }
        return ProcessSnapshot(time: ProcessInfo.processInfo.systemUptime, samples: samples)
    }

    static func startStamp(of pid: pid_t) -> UInt64? {
        info(of: pid).map(startStamp)
    }

    static func power() -> PowerReading {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return PowerReading() }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let registry = properties?.takeRetainedValue() as? [String: Any] else { return PowerReading() }
        return PowerReading(registry: registry)
    }

    @MainActor
    static func runningApps() -> [RunningAppInfo] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.processIdentifier > 0 else { return nil }
            return RunningAppInfo(
                pid: app.processIdentifier,
                name: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "App",
                bundleID: app.bundleIdentifier,
                regular: app.activationPolicy == .regular,
                background: app.activationPolicy == .prohibited
            )
        }
    }

    private static func allPIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var buffer = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = proc_listallpids(&buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        return buffer.prefix(Int(count)).filter { $0 > 0 }
    }

    private static func info(of pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func startStamp(_ info: proc_bsdinfo) -> UInt64 {
        info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func name(_ info: proc_bsdinfo) -> String {
        let long = withUnsafeBytes(of: info.pbi_name) { text($0) }
        return long.isEmpty ? withUnsafeBytes(of: info.pbi_comm) { text($0) } : long
    }

    private static func text(_ bytes: UnsafeRawBufferPointer) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func energy(of pid: pid_t) -> UInt64? {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        return status == 0 ? usage.ri_energy_nj : nil
    }
}
