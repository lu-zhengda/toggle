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
    /// Already suspended, by the user or by anything else.
    var stopped = false
    /// Attached to a terminal, so a shell is watching over it.
    var terminal = false
}

struct ProcessSnapshot: Equatable, Sendable {
    var time: TimeInterval
    var samples: [pid_t: ProcessSample]
    /// Wall-clock microseconds when the scan began, on the same clock as a process's start.
    var stamp: UInt64 = 0
}

struct RunningAppInfo: Equatable, Sendable {
    private static let protectedBundleIDs: Set<String> = ["com.apple.finder"]

    var pid: pid_t
    var name: String
    var bundleID: String?
    var regular: Bool
    var background: Bool
    var bundlePath: String?
    /// When the process behind this entry started, once that process has been
    /// seen running this app's executable. The app list and the process table
    /// are read at different moments, so a pid alone does not prove the two
    /// describe the same thing. Nil when it could not be checked, and for
    /// background helpers, which never get a row of their own.
    var started: UInt64?

    /// Whether this entry describes exactly that process.
    func describes(_ process: ProcessIdentity) -> Bool {
        pid == process.pid && started == process.started
    }

    func isControllable(ownPID: pid_t) -> Bool {
        regular && pid != ownPID && !(bundleID.map(Self.protectedBundleIDs.contains) ?? false)
    }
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

    /// `SSTOP` from `sys/proc.h`, which Swift does not import.
    private static let stoppedStatus: UInt32 = 4

    /// A pause only needs the process tree, so it skips the energy counters.
    static func snapshot(energy wanted: Bool = true) -> ProcessSnapshot {
        var clock = timeval()
        gettimeofday(&clock, nil)
        let stamp = UInt64(clock.tv_sec) * 1_000_000 + UInt64(clock.tv_usec)
        var samples: [pid_t: ProcessSample] = [:]
        for pid in allPIDs() {
            guard let info = info(of: pid) else { continue }
            let responsible = wanted ? responsibleLookup?(pid) ?? pid : pid
            samples[pid] = ProcessSample(
                pid: pid,
                parent: pid_t(bitPattern: info.pbi_ppid),
                responsible: responsible > 0 ? responsible : pid,
                started: startStamp(info),
                name: name(info),
                energy: wanted ? energy(of: pid) : nil,
                stopped: info.pbi_status == stoppedStatus,
                terminal: info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0
            )
        }
        return ProcessSnapshot(time: ProcessInfo.processInfo.systemUptime, samples: samples, stamp: stamp)
    }

    /// Only "no such process" counts as gone. Any other failure leaves the answer open.
    static func state(of pid: pid_t) -> ProcessLookup {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size {
            return .found(ProcessState(started: startStamp(info), stopped: info.pbi_status == stoppedStatus))
        }
        if errno == ESRCH { return .gone }
        return kill(pid, 0) == -1 && errno == ESRCH ? .gone : .unknown
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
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
                background: app.activationPolicy == .prohibited,
                bundlePath: app.bundleURL?.resolvingSymlinksInPath().path,
                started: app.activationPolicy == .prohibited ? nil : verifiedStart(of: app)
            )
        }
    }

    /// The start time of the process behind an app entry, or nil unless that
    /// process is running the app's own executable. The start time is read on
    /// both sides of the path, so the path belongs to that very process.
    @MainActor
    static func verifiedStart(of app: NSRunningApplication) -> UInt64? {
        let pid = app.processIdentifier
        guard !app.isTerminated, let executable = app.executableURL?.resolvingSymlinksInPath().path,
              case .found(let before) = state(of: pid), let running = path(of: pid),
              isSameFile(running, executable),
              case .found(let after) = state(of: pid), after.started == before.started else { return nil }
        return before.started
    }

    /// Asks an app to quit, but only if its entry still stands for that process.
    @MainActor
    static func quit(_ process: ProcessIdentity) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: process.pid),
              verifiedStart(of: app) == process.started else { return false }
        return app.terminate()
    }

    /// Two spellings of one path still name one file.
    private static func isSameFile(_ first: String, _ second: String) -> Bool {
        if first == second { return true }
        var one = stat()
        var other = stat()
        guard stat(first, &one) == 0, stat(second, &other) == 0 else { return false }
        return one.st_dev == other.st_dev && one.st_ino == other.st_ino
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
