import Foundation

/// Which app a process's energy belongs to: helpers and XPC services nested inside an app
/// bundle count toward that app; everything outside a bundle is pooled as the system.
enum EnergyAttribution {
    static let systemKey = "system"

    /// The outermost `.app` bundle containing `path`, or `systemKey`.
    static func bundlePath(forExecutable path: String) -> String {
        guard let range = path.range(of: ".app/") else { return systemKey }
        return String(path[..<range.upperBound].dropLast())
    }

    static func displayName(forBundlePath path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// Adds one interval's per-process energy to a day's totals.
    static func merge(_ deltas: [String: Double], into day: [String: Double]) -> [String: Double] {
        day.merging(deltas, uniquingKeysWith: +)
    }

    /// Share of the period's energy per app, largest first.
    static func shares(of totals: [String: Double], limit: Int) -> [(key: String, share: Double)] {
        let sum = totals.values.reduce(0, +)
        guard sum > 0 else { return [] }
        return totals.sorted { $0.value > $1.value }
            .prefix(limit)
            .map { (key: $0.key, share: $0.value / sum) }
    }
}

#if !APPSTORE
import Darwin
import Observation

/// Per-app energy use while on battery, kept for the last week.
///
/// Reads each process's billed-energy counter (`proc_pid_rusage`) once a minute and charges
/// the growth since the previous read to the app that owns the process. Only intervals on
/// battery power are counted: on the charger nothing is draining the battery. The counter's
/// unit isn't documented, so the UI shows shares of the total rather than watt-hours.
@MainActor
@Observable
final class AppEnergyLedger {
    static let shared = AppEnergyLedger()

    /// Day start (local) → bundle path → energy in counter units.
    private(set) var days: [Date: [String: Double]] = [:]

    @ObservationIgnored private var previous: [Int32: ProcessCounter] = [:]
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var onBattery: () -> Bool = { false }
    @ObservationIgnored private var sampling = false
    @ObservationIgnored private var unsavedSamples = 0

    private static let interval: TimeInterval = 60
    private static let keptDays = 7

    struct ProcessCounter: Sendable {
        let startTime: UInt64
        let energy: UInt64
        let bundlePath: String
    }

    private init() {
        days = Self.load()
    }

    func start(onBattery: @escaping () -> Bool) {
        self.onBattery = onBattery
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            Task { @MainActor in AppEnergyLedger.shared.sample() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        sample()
    }

    func totals(daysBack: Int, now: Date = Date()) -> [String: Double] {
        let today = Calendar.current.startOfDay(for: now)
        guard let earliest = Calendar.current.date(byAdding: .day, value: -(daysBack - 1), to: today) else { return [:] }
        return days.filter { $0.key >= earliest }.values.reduce(into: [:]) { result, day in
            result = EnergyAttribution.merge(day, into: result)
        }
    }

    private func sample() {
        guard !sampling else { return }
        sampling = true
        let counting = onBattery()
        let previous = self.previous
        Task.detached(priority: .utility) {
            let current = Self.readCounters(reusing: previous)
            var deltas: [String: Double] = [:]
            if counting {
                for (pid, counter) in current {
                    guard let old = previous[pid], old.startTime == counter.startTime,
                          counter.energy >= old.energy else { continue }
                    let delta = Double(counter.energy - old.energy)
                    if delta > 0 { deltas[counter.bundlePath, default: 0] += delta }
                }
            }
            let intervalDeltas = deltas
            await MainActor.run {
                let ledger = AppEnergyLedger.shared
                ledger.previous = current
                ledger.sampling = false
                guard !intervalDeltas.isEmpty else { return }
                ledger.record(intervalDeltas)
            }
        }
    }

    private func record(_ deltas: [String: Double], now: Date = Date()) {
        let today = Calendar.current.startOfDay(for: now)
        days[today] = EnergyAttribution.merge(deltas, into: days[today] ?? [:])
        if let cutoff = Calendar.current.date(byAdding: .day, value: -(Self.keptDays - 1), to: today) {
            days = days.filter { $0.key >= cutoff }
        }
        unsavedSamples += 1
        if unsavedSamples >= 5 { save() }
    }

    /// Bundle paths are resolved once per process and carried over, so a minute's read is a
    /// counter call per process and not a path lookup.
    nonisolated private static func readCounters(reusing previous: [Int32: ProcessCounter]) -> [Int32: ProcessCounter] {
        var pids = [Int32](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size)))
        guard count > 0 else { return [:] }
        var result: [Int32: ProcessCounter] = [:]
        result.reserveCapacity(count)
        for pid in pids.prefix(count) where pid > 0 {
            var info = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
                }
            }
            guard status == 0 else { continue }
            let bundlePath: String
            if let known = previous[pid], known.startTime == info.ri_proc_start_abstime {
                bundlePath = known.bundlePath
            } else {
                bundlePath = executablePath(pid).map(EnergyAttribution.bundlePath(forExecutable:))
                    ?? EnergyAttribution.systemKey
            }
            result[pid] = ProcessCounter(startTime: info.ri_proc_start_abstime,
                                         energy: info.ri_billed_energy, bundlePath: bundlePath)
        }
        return result
    }

    nonisolated private static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: - Persistence

    private struct StoredDay: Codable {
        let day: Date
        let energy: [String: Double]
    }

    private static var fileURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let folder = support.appendingPathComponent("MacWake", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("app-energy.json")
    }

    func save() {
        unsavedSamples = 0
        guard let url = Self.fileURL else { return }
        let stored = days.map { StoredDay(day: $0.key, energy: $0.value) }
        do {
            try JSONEncoder().encode(stored).write(to: url, options: .atomic)
        } catch {
            NSLog("MacWake: could not save app energy history: \(error.localizedDescription)")
        }
    }

    private static func load() -> [Date: [String: Double]] {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return [:] }
        do {
            let stored = try JSONDecoder().decode([StoredDay].self, from: data)
            return Dictionary(stored.map { ($0.day, $0.energy) }, uniquingKeysWith: { $1 })
        } catch {
            NSLog("MacWake: ignoring unreadable app energy history: \(error.localizedDescription)")
            return [:]
        }
    }
}
#endif
