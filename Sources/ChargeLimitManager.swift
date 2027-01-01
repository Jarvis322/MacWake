import Foundation
import AppKit
import IOKit
import ServiceManagement
import MacWakeShared

/// Holding the limit by cutting the adapter on a Mac running with its lid closed and an
/// external display attached is the one case where the cut can take the display down: a single
/// USB-C cable often carries both the monitor's power and its DisplayPort video, and cutting
/// the adapter forces a power renegotiation that drops the video link — again each time power
/// is restored. Kept pure so the rule can be tested without a lid or a monitor.
enum ClamshellGuard {
    static func shouldSuppressAdapterCut(lidClosed: Bool, externalDisplayAttached: Bool, allowOverride: Bool) -> Bool {
        lidClosed && externalDisplayAttached && !allowOverride
    }
}

enum LidAndDisplay {
    /// `AppleClamshellState` on the power-management root domain; false if it can't be read.
    static func lidIsClosed() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
        return (value as? Bool) ?? false
    }

    @MainActor
    static func externalDisplayAttached() -> Bool {
        NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return false }
            return CGDisplayIsBuiltin(id) == 0
        }
    }
}

/// The band handed to the firmware-managed limit, kept pure so it can be tested without an SMC.
enum FirmwareChargeLimit {
    /// `upper` is the configured limit. `lower` is where the firmware lets charging resume: the
    /// Sailing floor when Sailing Mode is on (no active discharge involved any more), otherwise
    /// the usual hysteresis below the limit. Always a valid band — at least 1 and strictly below
    /// `upper` — whatever the stored values are.
    static func bounds(limit: Int, sailingEnabled: Bool, sailingLower: Int, hysteresis: Int) -> (upper: Int, lower: Int) {
        let upper = min(100, max(2, limit))
        let wanted = sailingEnabled ? sailingLower : limit - hysteresis
        return (upper, min(upper - 1, max(1, wanted)))
    }
}

/// Pure safety rules shared by the calibration state machine and its regression tests.
enum CalibrationRecovery {
    static func shouldRestoreImmediately(batteryLevel: Int, dischargeFloor: Int) -> Bool {
        batteryLevel <= dischargeFloor
    }

    static func shouldForceDischarge(batteryLevel: Int, dischargeFloor: Int, adapterEnabled: Bool?) -> Bool {
        batteryLevel > dischargeFloor && adapterEnabled != false
    }

    static func restoreSucceeded(forceDischargeCleared: Bool, chargingEnabled: Bool) -> Bool {
        forceDischargeCleared && chargingEnabled
    }
}

/// Rules for holding a charge limit, kept pure so the floors can be tested without an SMC.
///
/// On Macs whose SMC exposes no charge-inhibit key, stopping charge means cutting adapter
/// input, so every "pause" here is a real discharge. Anything that pauses charging
/// therefore needs a floor, and nothing may delay the recovery direction.
enum ChargeHoldRules {
    /// Heat Guard used to pause charging with no lower bound, so on adapter-cut hardware a
    /// hot battery drained until it cooled — reported reaching 73% under an 80% limit.
    static func heatGuardShouldRestore(batteryLevel: Int, lowerBound: Int) -> Bool {
        batteryLevel <= lowerBound
    }

    /// The anti-flapping interval must gate only the stop direction. Rate-limiting a restore
    /// leaves the Mac draining on adapter power for another window, which is what let the
    /// level overshoot the lower bound.
    static func toggleIsRateLimited(chargingAllowed: Bool, sinceLastToggle: TimeInterval?,
                                    minimumInterval: TimeInterval) -> Bool {
        guard !chargingAllowed, let sinceLastToggle else { return false }
        return sinceLastToggle < minimumInterval
    }
}

/// Manages the privileged helper daemon and drives charge limiting by toggling
/// the power adapter (SMC key CHIE) through the helper.
///
/// Apple Silicon (M-series) has no clean "inhibit charge but stay on AC" SMC key
/// that is writable on M4, so we hold the battery near the limit by cutting the
/// adapter (discharge) above the target and re-enabling it once it dips below —
/// the same discharge-to-hold strategy AlDente uses where no inhibit key exists.
@MainActor
final class ChargeLimitManager: ObservableObject {
    static let shared = ChargeLimitManager()

    enum HelperStatus {
        case notInstalled      // daemon not registered
        case requiresApproval  // registered, waiting for user approval in System Settings
        case ready             // registered and enabled
    }

    @Published private(set) var helperStatus: HelperStatus = .notInstalled

    /// Whether MacWake is actively enforcing its standing limit, or has yielded to a
    /// confirmed external hold. See `ChargeControlOwnership`.
    @Published private(set) var ownership: ChargeControlOwnership = .enforcing
    private var consecutiveClearHoldSamples = 0

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "chargeLimitEnabled")
            if !isEnabled {
                // A calibration in progress would otherwise be stranded: evaluate() bails
                // at its `isEnabled` guard, so calibrationActive never clears and even the
                // timeout backstop stops firing. Cancelling also restores charging.
                if calibrationActive { cancelCalibration() }
                else { Task { await self.restoreCharging() } }
                if firmwareLimitActive { Task { await self.releaseFirmwareLimit() } }
            }
            // evaluate() returns before reaching the ownership update while disabled, so a
            // stale `.yielded` from before the toggle was switched off would otherwise
            // reappear in the UI the instant it's switched back on, up to a tick before the
            // next evaluate() call could correct it. Every (re-)enable starts from a clean
            // "assume enforcing" read instead of carrying old state across the gap.
            ownership = .enforcing
            consecutiveClearHoldSamples = 0
        }
    }

    @Published var limit: Int {
        didSet {
            let clamped = min(95, max(50, limit))
            if clamped != limit { limit = clamped; return }
            UserDefaults.standard.set(limit, forKey: "chargeLimitValue")
            if sailingLower > limit - 5 { sailingLower = limit - 5 }
        }
    }

    /// One-shot "charge to 100% this once" override (e.g. before travel). Cleared
    /// automatically when the battery reaches 100% or on cancel; deliberately NOT
    /// persisted so a forgotten override can't outlive a relaunch.
    @Published var topUpActive = false

    // MARK: - Manual discharge

    /// Actively drain the battery on AC down to a chosen level. The limit alone can only
    /// stop charging, so a Mac that has sat plugged in at 95% has no way down without
    /// unplugging — this runs the adapter cut (CHIE) until the target is reached, then
    /// hands control straight back to the normal limit.
    @Published private(set) var dischargeActive = false
    @Published var dischargeTarget: Int {
        didSet {
            let clamped = min(95, max(dischargeFloor, dischargeTarget))
            if clamped != dischargeTarget { dischargeTarget = clamped; return }
            UserDefaults.standard.set(dischargeTarget, forKey: "dischargeTarget")
        }
    }
    /// Never drain below this, however low the user drags the slider.
    private let dischargeFloor = 20

    func startDischarge() {
        guard helperStatus == .ready, !dischargeActive else { return }
        dischargeActive = true
        DynamicIslandManager.shared.trigger(.alert(
            title: String(localized: "Discharging"),
            message: String(format: String(localized: "DISCHARGE_STARTED_FMT"), dischargeTarget),
            isWarning: false
        ))
        Task { _ = await forceDischarge(true) }
    }

    func cancelDischarge() { finishDischarge(reachedTarget: false) }

    private func finishDischarge(reachedTarget: Bool) {
        guard dischargeActive else { return }
        dischargeActive = false
        Task { await restoreCharging() }
        DynamicIslandManager.shared.trigger(.alert(
            title: String(localized: "Discharging"),
            message: reachedTarget
                ? String(format: String(localized: "DISCHARGE_DONE_FMT"), dischargeTarget)
                : String(localized: "Discharge cancelled. Charging resumed."),
            isWarning: false
        ))
    }

    /// Start/cancel the one-shot full charge.
    func topUp(_ on: Bool) {
        guard helperStatus == .ready else { return }
        topUpActive = on
        if on {
            Task { await restoreCharging() }   // clear any active charge block right away
            DynamicIslandManager.shared.trigger(.alert(
                title: String(localized: "Topping Up"),
                message: String(localized: "Charging to 100% this once, then the limit resumes."),
                isWarning: false
            ))
        }
        // On cancel the next evaluate() tick re-applies the normal limit.
    }

    /// Scheduled full charge: hold the normal limit overnight, then start charging early
    /// enough that the battery lands at 100% around the chosen time (e.g. "ready by 9:00").
    /// After the target window passes, normal limiting resumes automatically.
    @Published var scheduledChargeEnabled: Bool {
        didSet { UserDefaults.standard.set(scheduledChargeEnabled, forKey: "scheduledChargeEnabled") }
    }
    /// Minutes past midnight (local), e.g. 540 = 09:00.
    @Published var scheduledChargeMinutes: Int {
        didSet {
            let clamped = min(1439, max(0, scheduledChargeMinutes))
            if clamped != scheduledChargeMinutes { scheduledChargeMinutes = clamped; return }
            UserDefaults.standard.set(scheduledChargeMinutes, forKey: "scheduledChargeMinutes")
        }
    }
    /// Aim for the time the Mac is usually unplugged instead of the fixed time.
    @Published var scheduledChargeLearns: Bool {
        didSet { UserDefaults.standard.set(scheduledChargeLearns, forKey: "scheduledChargeLearns") }
    }
    /// Recent moments the Mac came off the charger after a real charging session.
    @Published private(set) var unplugEvents: [Date]
    private var pluggedSince: Date?
    private var lastPhysicallyPlugged: Bool?

    /// True while inside the pre-target charge window (drives the UI status line).
    @Published private(set) var scheduledChargeActive = false
    private var scheduledChargeAnnounced = false

    /// Conservative start time: ~2.5 min per missing percent + 15 min buffer. Charging
    /// slows near 100%, so err on the early side — landing full a bit before the target
    /// beats landing at 92% when the user unplugs. The window opens `lead` before the
    /// target and stays open 2h past it, so a Mac that reaches 100% at 08:40 holds full
    /// through 09:00 instead of instantly drifting back down to the limit. Today's AND
    /// tomorrow's occurrences are both checked: today's covers the hold-past-target
    /// stretch after the time passes, tomorrow's covers leads that span midnight.
    /// The target we've committed to charging for, if any. Latching is essential: the
    /// lead is sized off `missing`, which shrinks as the battery fills, pushing the
    /// open-boundary (`target - lead`) LATER in real time. Without a latch, a Mac that
    /// charges faster than the clock re-crosses that moving boundary and stutters —
    /// pause/resume/pause near ~95% — flapping the SMC and Dynamic Island. Once the
    /// window opens for a target, we hold it open through the post-target window.
    private var scheduledWindowLatch: Date?

    /// The full-charge target on the given day: the learned unplug time in learning mode,
    /// otherwise the fixed time. Nil when learning hasn't seen enough of this kind of day.
    func scheduledTarget(on day: Date) -> Date? {
        let minutes = scheduledChargeLearns
            ? UnplugHabits.predictedMinutes(on: day, events: unplugEvents)
            : scheduledChargeMinutes
        guard let minutes else { return nil }
        return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
    }

    /// The next target still ahead, for the settings row.
    func nextScheduledTarget(now: Date = Date()) -> Date? {
        (0...7).lazy.compactMap { offset -> Date? in
            guard let day = Calendar.current.date(byAdding: .day, value: offset, to: now) else { return nil }
            return self.scheduledTarget(on: day)
        }.first { $0 > now }
    }

    private func recordPlugState(physicallyPlugged: Bool, now: Date = Date()) {
        defer { lastPhysicallyPlugged = physicallyPlugged }
        guard let last = lastPhysicallyPlugged, last != physicallyPlugged else {
            if physicallyPlugged, pluggedSince == nil { pluggedSince = now }
            return
        }
        if physicallyPlugged {
            pluggedSince = now
            return
        }
        if let since = pluggedSince, now.timeIntervalSince(since) >= UnplugHabits.minimumPluggedDuration {
            unplugEvents = Array((unplugEvents + [now]).suffix(UnplugHabits.maximumEvents))
            UserDefaults.standard.set(unplugEvents.map(\.timeIntervalSince1970), forKey: "unplugEvents")
        }
        pluggedSince = nil
    }

    private func scheduledChargeWindow(batteryLevel: Int, now: Date = Date()) -> Bool {
        guard scheduledChargeEnabled else { scheduledWindowLatch = nil; return false }
        let cal = Calendar.current

        let missing = max(0, 100 - batteryLevel)
        let leadSeconds = Double(missing) * 150 + 900

        for dayOffset in 0...1 {
            guard let day = cal.date(byAdding: .day, value: dayOffset, to: now),
                  let target = scheduledTarget(on: day) else { continue }
            let closeAt = target.addingTimeInterval(2 * 3600)
            // Already committed to this target and still within its window → stay open,
            // regardless of how far the shrinking lead has drifted the open-boundary.
            if scheduledWindowLatch == target, now <= closeAt {
                return true
            }
            if now >= target.addingTimeInterval(-leadSeconds), now <= closeAt {
                scheduledWindowLatch = target
                return true
            }
        }
        scheduledWindowLatch = nil
        return false
    }

    /// Heat Guard: pause charging while the battery runs hot (charging heat is a major
    /// driver of battery wear), resume automatically once it cools back down.
    @Published var heatGuardEnabled: Bool {
        didSet {
            UserDefaults.standard.set(heatGuardEnabled, forKey: "heatGuardEnabled")
            if !heatGuardEnabled && heatGuardPaused { heatGuardPaused = false }
        }
    }
    @Published private(set) var heatGuardPaused = false
    private let heatGuardPauseTempC: Double = 40
    private let heatGuardResumeTempC: Double = 37   // hysteresis so it can't flap

    /// Called whenever a fresh battery temperature is read. Only flips the paused flag —
    /// evaluate() owns the actual SMC toggling, so all charging decisions stay in one place.
    func heatGuardCheck(batteryTempC: Double) {
        guard heatGuardEnabled, helperStatus == .ready, !calibrationActive else { return }
        if !heatGuardPaused, batteryTempC >= heatGuardPauseTempC {
            heatGuardPaused = true
            DynamicIslandManager.shared.trigger(.alert(
                title: String(localized: "Heat Guard"),
                message: String(format: String(localized: "HEATGUARD_PAUSED_FMT"), batteryTempC),
                isWarning: true
            ))
        } else if heatGuardPaused, batteryTempC <= heatGuardResumeTempC {
            heatGuardPaused = false
            DynamicIslandManager.shared.trigger(.alert(
                title: String(localized: "Heat Guard"),
                message: String(localized: "Battery cooled down — charging resumed."),
                isWarning: false
            ))
        }
    }

    /// Sailing Mode: let the battery drift down to `sailingLower` before topping back
    /// up to `limit`, instead of micro-charging at the ceiling. Fewer cycles, less heat.
    @Published var sailingEnabled: Bool {
        didSet { UserDefaults.standard.set(sailingEnabled, forKey: "sailingEnabled") }
    }

    @Published var sailingLower: Int {
        didSet {
            let clamped = min(limit - 5, max(40, sailingLower))
            if clamped != sailingLower { sailingLower = clamped; return }
            UserDefaults.standard.set(sailingLower, forKey: "sailingLower")
        }
    }


    enum CalibrationPhase { case discharge, charge, hold }
    @Published private(set) var calibrationActive = false
    @Published private(set) var calibrationPhase: CalibrationPhase = .discharge
    private var calibrationHoldStart: Date?
    private var calibrationStartedAt: Date?
    private let calibrationDischargeFloor = 15
    private let calibrationHoldSeconds: TimeInterval = 3600   // hold at 100% for 1 hour
    // Safety backstop: a normal cycle (drain to 15%, recharge to 100%, hold an hour)
    // should never take this long on AC. If it does — e.g. a genuine unplug mid-cycle
    // that the self-induced-discharge heuristic can't distinguish from our own cutoff —
    // abort rather than leave the battery parked low or charging paused indefinitely.
    private let calibrationMaxDuration: TimeInterval = 8 * 3600
    // If the helper is unreachable (mid-restart, stuck, connection dropped), forceDischarge
    // retries every evaluate() tick with no bound otherwise — surface a stop instead of
    // silently retrying forever with no diagnostic.
    private var calibrationXPCFailureCount = 0
    private let calibrationXPCFailureLimit = 6

    // MARK: - Fan control (experimental; only meaningful on Macs with fans)

    /// Number of fans (0 = fanless — the UI hides fan control entirely).
    @Published private(set) var fanCount = 0
    @Published private(set) var fanMinRPM = 0
    @Published private(set) var fanMaxRPM = 0

    @Published var fanControlEnabled: Bool {
        didSet {
            UserDefaults.standard.set(fanControlEnabled, forKey: "fanControlEnabled")
            if fanControlEnabled, quietFanEnabled { quietFanEnabled = false }
            Task { await applyFan() }
        }
    }

    /// Quiet Fan: keeps the fan at its minimum while the chip is warm but under the
    /// threshold. Exclusive with the manual target; both drive the same SMC mode.
    @Published var quietFanEnabled: Bool {
        didSet {
            UserDefaults.standard.set(quietFanEnabled, forKey: "quietFanEnabled")
            if quietFanEnabled, fanControlEnabled { fanControlEnabled = false }
            if !quietFanEnabled { releaseQuietFan() }
        }
    }
    @Published var quietFanThreshold: Int {
        didSet { UserDefaults.standard.set(quietFanThreshold, forKey: "quietFanThreshold") }
    }
    /// True while Quiet Fan is holding the fan at its minimum.
    @Published private(set) var quietFanHolding = false
    private var quietFanChangedAt: Date?
    private var quietFanRequestInFlight = false

    @Published var fanTargetRPM: Int {
        didSet {
            UserDefaults.standard.set(fanTargetRPM, forKey: "fanTargetRPM")
            if fanControlEnabled { Task { await applyFan() } }
        }
    }

    /// Safety: above this temperature we drop fan control back to automatic so a low
    /// manual speed can never cause overheating.
    private let fanFailsafeTempC: Double = 92

    // MARK: - Energy Mode (macOS pmset)

    /// 0 = Automatic, 1 = Low Power, 2 = High Power.
    @Published private(set) var energyMode: Int = 0
    /// True on Macs that expose High Power Mode (some MacBook Pros).
    @Published private(set) var highPowerSupported = false

    /// Hysteresis: resume charging only after dropping this far below the limit,
    /// to avoid rapid on/off oscillation around the threshold (non-sailing mode).
    private let hysteresis = 5

    /// Minimum time between adapter toggles, a hard backstop against oscillation.
    private let minToggleInterval: TimeInterval = 90

    // MARK: - Firmware-managed limit (experimental)

    /// Opt-in. Holds the limit with the firmware's own charge limit instead of cutting the
    /// adapter, so the Mac stays on adapter power. Writes undocumented SMC keys and the limit
    /// outlives the app until released — see `releaseFirmwareLimit` — hence off by default.
    @Published var useFirmwareLimit: Bool {
        didSet {
            UserDefaults.standard.set(useFirmwareLimit, forKey: "useFirmwareLimit")
            if !useFirmwareLimit {
                firmwareLimitFailed = false
                Task { await releaseFirmwareLimit() }
            }
        }
    }
    /// nil until the helper has answered; true only if all three firmware keys are readable.
    @Published private(set) var firmwareLimitSupported: Bool?
    /// True while MacWake has the firmware limit engaged and confirmed.
    @Published private(set) var firmwareLimitActive = false
    /// The helper could not confirm the firmware limit on this Mac, so MacWake went back to
    /// the adapter-cut path for this session.
    @Published private(set) var firmwareLimitFailed = false
    private var firmwareApplied: (upper: Int, lower: Int)?
    private var firmwareRequestInFlight = false
    private var firmwareVerifiedAt: Date?
    private let firmwareVerifyInterval: TimeInterval = 300

    /// Opt-out of the clamshell guard (see `ClamshellGuard`): cut the adapter even with the lid
    /// closed and a display attached, accepting that the display may drop.
    @Published var allowCutInClamshell: Bool {
        didSet { UserDefaults.standard.set(allowCutInClamshell, forKey: "allowCutInClamshell") }
    }
    /// True while the standing limit is deliberately not cutting the adapter because the lid is
    /// closed with a display attached — the battery charges past the limit meanwhile, and the
    /// UI says so.
    @Published private(set) var clamshellHoldSuppressed = false

    /// Hold mechanism as the UI should describe it: while the firmware limit is engaged nothing
    /// is cutting the adapter, whatever the Mac's own charge-stop key would otherwise do.
    var holdCutsAdapterNow: Bool? { firmwareLimitActive ? false : holdCutsAdapter }

    private let plistName = "com.jarvisit.macwake.helper.plist"
    private var connection: NSXPCConnection?
    private var lastAdapterEnabled: Bool?
    private var lastToggleAt: Date?
    /// When the level first reached the ceiling this cycle, on adapter-cut-only hardware —
    /// so the standing limit can give native-hold detection a short head start before its own
    /// cut would pre-empt it. See `ChargeControlOwnership.mayEnforceLimitNow`. Cleared whenever
    /// the level drops back out of the ceiling band or MacWake starts its own hold.
    private var limitReachedAt: Date?

    /// True briefly after we flip the adapter, so BatteryTracker can suppress the
    /// charging animation / Dynamic Island for our own induced power-source changes.
    func didInducePowerChange(within seconds: TimeInterval) -> Bool {
        guard let t = lastToggleAt else { return false }
        return Date().timeIntervalSince(t) < seconds
    }

    /// True for as long as we are holding the adapter off ourselves (at the charge-limit
    /// ceiling, or during sailing/calibration force-discharge) — not just briefly after the
    /// toggle. macOS reports "on battery" in this state even though the cable is still
    /// physically connected; callers tracking continuous-AC time should treat this the same
    /// as plugged in, the same way `evaluate()`'s own `physicallyPlugged` check does.
    var isHoldingChargeOff: Bool { lastAdapterEnabled == false }

    private init() {
        let d = UserDefaults.standard
        self.isEnabled = d.bool(forKey: "chargeLimitEnabled")
        let savedLimit = d.integer(forKey: "chargeLimitValue")
        let lim = savedLimit == 0 ? 80 : min(95, max(50, savedLimit))
        self.limit = lim
        self.sailingEnabled = d.bool(forKey: "sailingEnabled")
        let savedLower = d.integer(forKey: "sailingLower")
        self.sailingLower = savedLower == 0 ? max(40, lim - 10) : min(lim - 5, max(40, savedLower))
        self.fanControlEnabled = d.bool(forKey: "fanControlEnabled")
        self.fanTargetRPM = d.integer(forKey: "fanTargetRPM")
        self.heatGuardEnabled = d.bool(forKey: "heatGuardEnabled")
        self.scheduledChargeEnabled = d.bool(forKey: "scheduledChargeEnabled")
        let savedSchedule = d.object(forKey: "scheduledChargeMinutes") as? Int
        self.scheduledChargeMinutes = savedSchedule.map { min(1439, max(0, $0)) } ?? 540   // default 09:00
        self.scheduledChargeLearns = d.bool(forKey: "scheduledChargeLearns")
        self.unplugEvents = (d.array(forKey: "unplugEvents") as? [Double] ?? []).map(Date.init(timeIntervalSince1970:))
        self.quietFanEnabled = d.bool(forKey: "quietFanEnabled")
        let savedQuiet = d.integer(forKey: "quietFanThreshold")
        self.quietFanThreshold = savedQuiet == 0 ? 75 : min(85, max(60, savedQuiet))
        let savedDischarge = d.object(forKey: "dischargeTarget") as? Int
        self.dischargeTarget = savedDischarge.map { min(95, max(20, $0)) } ?? 60
        // A missing key means either a fresh install (never asked, so default off) or an
        // existing user upgrading from before this switch existed (default on, to preserve
        // their already-configured protection) — chargeLimitEnabled predates the split, so
        // its presence tells the two apart. See ChargeLimitAuthorization.defaultAllowActiveDischarge.
        let hasPriorChargeLimitConfig = d.object(forKey: "chargeLimitEnabled") != nil
        let allowActiveDischargeKeyWasMissing = d.object(forKey: "allowActiveDischarge") == nil
        self.allowActiveDischarge = (d.object(forKey: "allowActiveDischarge") as? Bool)
            ?? ChargeLimitAuthorization.defaultAllowActiveDischarge(hasPriorChargeLimitConfig: hasPriorChargeLimitConfig)
        self.showMigrationNotice = hasPriorChargeLimitConfig
            && allowActiveDischargeKeyWasMissing
            && !d.bool(forKey: "didShowActiveDischargeMigrationNotice")
        self.useFirmwareLimit = d.bool(forKey: "useFirmwareLimit")
        self.allowCutInClamshell = d.bool(forKey: "allowCutInClamshell")
        refreshStatus()
    }

    // MARK: - Daemon lifecycle

    private var service: SMAppService {
        SMAppService.daemon(plistName: plistName)
    }

    private var didReconcile = false

    func refreshStatus() {
        let status = service.status
        switch status {
        case .enabled:
            helperStatus = .ready
            if lastAdapterEnabled == nil { syncAdapterState() }
            if holdCutsAdapter == nil { loadChargeControlMethod() }
            if fanCount == 0 { loadFanInfo() }
            if firmwareLimitSupported == nil { loadFirmwareLimitSupport() }
            readEnergyMode()
        case .requiresApproval:
            helperStatus = .requiresApproval
        default:
            helperStatus = .notInstalled
        }

        // Reconcile on reachability, not on registration state. Replacing the app bundle can
        // drop the registration out of `.enabled` while launchd keeps the OLD daemon running
        // and answering XPC — and with this check inside the `.enabled` branch the app could
        // never repair itself. A daemon that replies to getVersion can be reloaded whatever
        // SMAppService reports about it.
        loadHelperVersion()

        if !didReconcile {
            didReconcile = true
            reloadHelperIfOutdated(observedStatus: status)
        }
    }

    /// After an app update the on-disk helper is new but the running daemon may still
    /// be the old binary (missing new XPC methods). Compare versions and re-register to
    /// load the current helper. Approval persists, so this is silent.
    private func reloadHelperIfOutdated(observedStatus: SMAppService.Status) {
        guard let proxy = remoteProxy() else {
            appendHelperReloadLog(from: "unreachable", report: "no XPC proxy")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let version = await self.xpcString(timeout: 4) { reply in proxy.getVersion(reply: reply) }
            guard version != kMacWakeHelperVersion else { return }
            if version.isEmpty {
                // No answer from a daemon that is running: an update replaced the helper binary
                // on disk, and the app refuses to talk to a process whose signature no longer
                // matches the file behind it ("Received message forbidden due to code signing
                // requirement"). Every update that changes the helper strands the old daemon
                // this way — the next steps below cannot even reach it, so recycle it through a
                // connection that skips that check.
                let report = await self.recycleUnauthenticatedDaemon()
                self.appendHelperReloadLog(from: "unreachable",
                                           report: "status before recycle: \(observedStatus.rawValue)\n" + report)
                return
            }
            // Reachable but outdated: reuse the manual path rather than repeating the sequence:
            // unregistering while our XPC connection still holds the daemon leaves launchd with
            // the old job, and this copy had the invalidate *after* the re-register, so the
            // automatic reconcile silently did nothing. A machine could sit on an outdated
            // daemon indefinitely — which is exactly what the version constant exists to prevent.
            let report = await self.forceReloadHelper()
            self.appendHelperReloadLog(
                from: version,
                report: "status before reload: \(observedStatus.rawValue)\n" + report
            )
        }
    }

    /// Asks the running daemon to exit over a connection that does NOT pin its code signature,
    /// then waits for launchd to start the current binary. The only thing sent is
    /// `exitForUpdate`, which restores charging and exits — nothing a stand-in could exploit,
    /// and only root can register the mach service name in the first place. Everything after
    /// this goes back over the normal pinned connection, which validates the new daemon.
    private func recycleUnauthenticatedDaemon() async -> String {
        var log = "daemon not answering on the pinned connection — recycling it unpinned\n"
        let bare = NSXPCConnection(machServiceName: kMacWakeHelperMachServiceName, options: .privileged)
        bare.remoteObjectInterface = NSXPCInterface(with: MacWakeHelperProtocol.self)
        bare.resume()
        let exited: Bool
        if let proxy = bare.remoteObjectProxyWithErrorHandler({ _ in }) as? MacWakeHelperProtocol {
            exited = await xpcBool(timeout: 4) { reply in proxy.exitForUpdate(reply: reply) }
        } else {
            exited = false
        }
        bare.invalidate()
        log += exited ? "daemon asked to exit\n" : "daemon did not answer the exit request\n"
        connection?.invalidate()
        connection = nil

        var reported = ""
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            reported = await xpcString(timeout: 2) { [weak self] reply in
                guard let proxy = self?.remoteProxy() else { return reply("") }
                proxy.getVersion(reply: reply)
            }
            if !reported.isEmpty { break }
            connection?.invalidate()
            connection = nil
        }
        log += "daemon now reports \(reported.isEmpty ? "nothing" : reported)"
        log += reported == kMacWakeHelperVersion ? " — up to date\n" : " — not current\n"
        helperVersion = reported.isEmpty ? nil : reported
        if !reported.isEmpty {
            forgetFirmwareLimit()
            fanCount = 0
            loadFanInfo()
            syncAdapterState()
        }
        return log
    }

    /// Record what the automatic reconcile did. It runs unattended at launch, so a failure
    /// here is invisible — which is how a machine sat on an outdated daemon for hours without
    /// anything to look at. The manual button's report goes to the clipboard; this one goes to
    /// a file so the last attempt can always be read after the fact.
    private func appendHelperReloadLog(from oldVersion: String, report: String) {
        guard let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Logs/MacWake", isDirectory: true) else { return }
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let file = logs.appendingPathComponent("helper-reload.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(stamp)] daemon reported \(oldVersion), app expects \(kMacWakeHelperVersion)\n"
            + report + "\nfinal status: \(service.status.rawValue)\n\n"
        guard let data = entry.data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: file)
        }
    }

    /// Reads the helper's real CHIE state to seed `lastAdapterEnabled`, so a fresh
    /// launch reconciles with whatever the daemon left set (e.g. after a crash/quit).
    private func syncAdapterState() {
        guard let proxy = remoteProxy() else { return }
        proxy.getAdapterEnabled { [weak self] enabled in
            Task { @MainActor in
                guard let self else { return }
                if self.lastAdapterEnabled == nil { self.lastAdapterEnabled = enabled }
            }
        }
    }

    /// Registers the daemon. First call usually lands in `.requiresApproval`,
    /// so we also open System Settings for the user to flip the switch.
    /// Set when registering the daemon was refused, so the UI can say why instead of looking
    /// like a dead button. macOS returns "Operation not permitted" here when it wants the
    /// background item allowed first — and a `print` in a menu-bar app reaches nobody.
    @Published private(set) var installError: String?

    func install() {
        installError = nil
        do {
            try service.register()
        } catch {
            installError = error.localizedDescription
            refreshStatus()
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        refreshStatus()
        if helperStatus == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func uninstall() {
        Task {
            await restoreCharging()
            if let proxy = remoteProxy() {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    proxy.uninstall { _ in cont.resume() }
                }
            }
            try? await service.unregister()
            connection?.invalidate()
            connection = nil
            refreshStatus()
        }
    }

    // MARK: - XPC

    private func remoteProxy() -> MacWakeHelperProtocol? {
        if connection == nil {
            let conn = NSXPCConnection(machServiceName: kMacWakeHelperMachServiceName, options: .privileged)
            conn.remoteObjectInterface = NSXPCInterface(with: MacWakeHelperProtocol.self)
            conn.setCodeSigningRequirement(kMacWakeCodeSigningRequirement)
            // The helper releases a firmware limit when the connection that applied it goes away,
            // so whatever this side believed about it is no longer true.
            conn.invalidationHandler = { [weak self] in
                Task { @MainActor in self?.connection = nil; self?.forgetAppliedFirmwareLimit() }
            }
            conn.interruptionHandler = { [weak self] in
                Task { @MainActor in self?.connection = nil; self?.forgetAppliedFirmwareLimit() }
            }
            conn.resume()
            connection = conn
        }
        return connection?.remoteObjectProxyWithErrorHandler { err in
            print("ChargeLimit: XPC error: \(err)")
        } as? MacWakeHelperProtocol
    }

    /// Runs an XPC Bool-reply call but never hangs — resolves to false after `timeout`
    /// (e.g. if a stale daemon lacks a newly added method).
    private func xpcBool(timeout: TimeInterval = 3,
                         _ call: @escaping (@escaping (Bool) -> Void) -> Void) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let lock = NSLock()
            var done = false
            func finish(_ v: Bool) {
                lock.lock(); defer { lock.unlock() }
                if done { return }; done = true
                cont.resume(returning: v)
            }
            call { finish($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(false) }
        }
    }

    /// Apply the desired charging state. Cutting uses whichever method matches the current
    /// mode (Sailing Mode forces the adapter via CHIE so the battery actively discharges;
    /// otherwise the chip's best charge-stop method). Resuming always clears *both* — same
    /// as `restoreCharging()` — because on adapter-cut-only hardware `setForceDischarge`
    /// and `setAdapterEnabled` proved to be independent switches: clearing only the one that
    /// matched the current mode left the other one's earlier cut still in effect (reported as
    /// charging never resuming below the lower bound on its own, only via Top Up/a helper
    /// reload — both of which happen to go through the same both-keys `restoreCharging()`).
    private func applyChargingAllowed(_ allowed: Bool) async {
        guard let proxy = remoteProxy() else { return }
        guard allowed else {
            let ok = await xpcBool { reply in
                if self.sailingEnabled {
                    proxy.setForceDischarge(true, reply: reply)
                } else {
                    proxy.setAdapterEnabled(false, reply: reply)
                }
            }
            if ok {
                lastAdapterEnabled = false
                lastToggleAt = Date()
            }
            return
        }
        _ = await restoreCharging()   // sets lastAdapterEnabled/lastToggleAt itself on success
    }

    /// Clear every charge block (both CHTE inhibit and CHIE adapter-off) so charging
    /// can proceed no matter which method was last used.
    ///
    /// A failed write must NOT update `lastAdapterEnabled`: claiming the adapter is back
    /// while it's still cut makes the control loop believe there's nothing to do, and the
    /// Mac keeps running down the battery. Leaving the old state means the guard in
    /// evaluate() — and the calibration charge phase — retry on the next tick.
    @discardableResult
    private func restoreCharging() async -> Bool {
        guard let proxy = remoteProxy() else { return false }
        let dischargeCleared = await xpcBool { reply in
            proxy.setForceDischarge(false, reply: reply)
        }
        let chargingAllowed = await xpcBool { reply in
            proxy.setAdapterEnabled(true, reply: reply)
        }
        guard CalibrationRecovery.restoreSucceeded(
            forceDischargeCleared: dischargeCleared,
            chargingEnabled: chargingAllowed
        ) else { return false }
        lastAdapterEnabled = true
        lastToggleAt = Date()
        return true
    }

    /// Synchronous best-effort restore for app termination — clears charge blocks and
    /// returns fans to automatic before the process exits.
    func restoreChargingOnQuit() {
        guard let proxy = remoteProxy() else { return }
        let needsCharge = (lastAdapterEnabled == false)
        let needsFan = fanControlEnabled || quietFanHolding
        let needsFirmware = firmwareLimitActive
        guard needsCharge || needsFan || needsFirmware else { return }
        let sem = DispatchSemaphore(value: 0)
        proxy.setFanManual(false, rpm: 0) { _ in
            proxy.setForceDischarge(false) { _ in
                proxy.setAdapterEnabled(true) { _ in
                    // The firmware limit is enforced outside this process and would otherwise
                    // keep capping charge, unexplained, after the app is gone.
                    if needsFirmware { proxy.releaseFirmwareLimit { _ in sem.signal() } }
                    else { sem.signal() }
                }
            }
        }
        _ = sem.wait(timeout: .now() + 2)
        // Manual fan control has no thermal failsafe while the app isn't running to enforce
        // it — a relaunch silently re-forcing the same target with no fresh safety context
        // was exactly the surprise boundary reported in #16 ("quit's SMC cleanup works, but
        // relaunch re-enables manual mode"). Writing the default directly, not through the
        // @Published setter, since the process is exiting and only the persisted value for
        // next launch matters — the setter's own async restore Task would be pointless here.
        if needsFan {
            UserDefaults.standard.set(false, forKey: "fanControlEnabled")
        }
    }

    // MARK: - Control loop

    /// Called by BatteryTracker whenever battery state updates.
    ///
    /// Note: when we hold the limit by cutting the adapter (CHIE=8), macOS reports
    /// "battery power" even though the charger is physically attached. We must NOT
    /// treat that self-induced state as a real unplug, or we'd flip the adapter back
    /// on immediately and oscillate. `lastAdapterEnabled == false` means we are the
    /// ones holding, so the charger is still physically connected.
    func evaluate(batteryLevel: Int, isPluggedIn: Bool, externalHoldPercent: Int? = nil) {
        // A limit that cuts the adapter makes the Mac read as unplugged while the cable is in.
        recordPlugState(physicallyPlugged: isPluggedIn || lastAdapterEnabled == false)
        guard helperStatus == .ready, isEnabled else {
            if lastAdapterEnabled == false { Task { await restoreCharging() } }
            if firmwareLimitActive { Task { await releaseFirmwareLimit() } }
            return
        }

        let physicallyPlugged = isPluggedIn || (lastAdapterEnabled == false)
        guard physicallyPlugged else {
            // Genuinely on battery — re-enable so the next real plug-in charges.
            if lastAdapterEnabled == false { Task { await restoreCharging() } }
            return
        }

        // The firmware limit, when engaged, is the whole standing limit: nothing below it
        // should also cut the adapter. Any mode that needs the battery to move past the limit
        // releases it first and carries on with the paths below.
        if manageFirmwareLimit(batteryLevel: batteryLevel, externalHoldPercent: externalHoldPercent) { return }

        // Deep calibration takes priority: drain to ~15%, charge to 100%, hold 1 hour.
        // Manual discharge outranks everything below: the user asked for a specific level
        // right now, so neither the standing limit nor Sailing Mode should fight it.
        if dischargeActive {
            if batteryLevel <= dischargeTarget {
                finishDischarge(reachedTarget: true)
            } else if lastAdapterEnabled != false {
                Task { _ = await forceDischarge(true) }
            }
            return
        }

        if calibrationActive {
            if let started = calibrationStartedAt, Date().timeIntervalSince(started) > calibrationMaxDuration {
                abortCalibration(reason: .timeout)
                return
            }
            switch calibrationPhase {
            case .discharge:
                if CalibrationRecovery.shouldRestoreImmediately(
                    batteryLevel: batteryLevel,
                    dischargeFloor: calibrationDischargeFloor
                ) {
                    // Restore power in THIS evaluation. Only flipping the phase here left
                    // the adapter cut until the next 30-second tick, and the battery kept
                    // draining through that window — reported reaching 8–9% on a 15% floor.
                    calibrationPhase = .charge
                    Task { await restoreCharging() }
                } else if CalibrationRecovery.shouldForceDischarge(
                    batteryLevel: batteryLevel,
                    dischargeFloor: calibrationDischargeFloor,
                    adapterEnabled: lastAdapterEnabled
                ) {
                    Task {
                        let ok = await forceDischarge(true)   // actively drain on AC
                        if ok {
                            self.calibrationXPCFailureCount = 0
                        } else {
                            self.calibrationXPCFailureCount += 1
                            if self.calibrationXPCFailureCount >= self.calibrationXPCFailureLimit {
                                self.abortCalibration(reason: .helperUnreachable)
                            }
                        }
                    }
                }
                return
            case .charge:
                if batteryLevel >= 100 {
                    calibrationPhase = .hold
                    calibrationHoldStart = Date()
                } else if lastAdapterEnabled != true {
                    // The discharge phase always cuts power via the adapter key
                    // (forceDischarge/CHIE), regardless of this chip's normal charge-stop
                    // method. applyChargingAllowed(true) only clears that normal method
                    // (e.g. CHTE on M1-M3) and would leave CHIE held off — the battery
                    // would never actually charge back up. restoreCharging() clears both.
                    Task { await restoreCharging() }
                }
                return
            case .hold:
                if let s = calibrationHoldStart, Date().timeIntervalSince(s) >= calibrationHoldSeconds {
                    finishCalibration()   // fall through to normal limiting
                } else {
                    if lastAdapterEnabled != true { Task { await restoreCharging() } }
                    return
                }
            }
        }

        // Heat Guard outranks Top Up and normal limiting (never outranks calibration —
        // heatGuardCheck skips while calibrating so a hot charge phase can't stall it
        // forever; the calibration timeout still applies).
        let lower = sailingEnabled ? sailingLower : (limit - hysteresis)

        if heatGuardPaused {
            // Where the SMC has no clean charge-inhibit key, "stop charging" cuts adapter
            // input and the battery genuinely drains. Heat Guard therefore needs a floor:
            // without one a hot battery kept discharging until it cooled, with no lower
            // bound at all — reported dropping to 73% under an 80% limit. A warm battery is
            // a smaller problem than an unbounded discharge, so at the floor we let it
            // charge again and leave Heat Guard to re-pause once it has room.
            if ChargeHoldRules.heatGuardShouldRestore(batteryLevel: batteryLevel, lowerBound: lower) {
                if lastAdapterEnabled != true { Task { await restoreCharging() } }
            } else if lastAdapterEnabled != false {
                Task { await applyChargingAllowed(false) }
            }
            return
        }

        // Scheduled full charge ("ready by 09:00"): inside the pre-target window, charge
        // to 100% like a Top Up; outside it, fall through to normal limiting.
        let inScheduledWindow = scheduledChargeWindow(batteryLevel: batteryLevel)
        if scheduledChargeActive != inScheduledWindow { scheduledChargeActive = inScheduledWindow }
        if inScheduledWindow {
            if !scheduledChargeAnnounced, batteryLevel < 100 {
                scheduledChargeAnnounced = true
                DynamicIslandManager.shared.trigger(.alert(
                    title: String(localized: "Scheduled Charge"),
                    message: String(localized: "Charging to 100% for your scheduled time."),
                    isWarning: false
                ))
            }
            if batteryLevel < 100, lastAdapterEnabled != true {
                Task { await restoreCharging() }
            }
            return
        } else {
            scheduledChargeAnnounced = false
        }

        // One-shot Top Up: charge past the limit to 100% this once (e.g. before travel),
        // then automatically resume normal limiting. Not persisted — a relaunch clears it.
        if topUpActive {
            if batteryLevel >= 100 {
                topUpActive = false
                DynamicIslandManager.shared.trigger(.alert(
                    title: String(localized: "Fully Charged"),
                    message: String(localized: "Top Up complete — the charge limit is back on."),
                    isWarning: false
                ))
                // fall through to normal limiting below
            } else {
                if lastAdapterEnabled != true { Task { await restoreCharging() } }
                return
            }
        }

        // On adapter-cut-only hardware, the standing limit needs separate authorization to
        // actually discharge — declining it must not silently disable protection or, worse,
        // leave the UI claiming a limit is enforced when nothing can enforce it. There's
        // nothing to yield to here either: MacWake was never going to enforce, so ownership
        // is left alone rather than manufacturing a state transition that didn't happen.
        guard ChargeLimitAuthorization.standingLimitMayEnforce(
            holdCutsAdapter: holdCutsAdapter, allowActiveDischarge: allowActiveDischarge
        ) else {
            if lastAdapterEnabled == false { Task { await restoreCharging() } }
            return
        }

        // Yield runtime enforcement to a confirmed external hold rather than fight it for
        // the same SMC key — the user's limit/authorization stays configured, only the
        // active-right-now decision moves. Update ownership before anything else below can
        // return early, so a transition is never skipped by a return higher up this tick.
        if externalHoldPercent != nil { consecutiveClearHoldSamples = 0 }
        else { consecutiveClearHoldSamples += 1 }
        ownership = ChargeControlOwnership.next(
            current: ownership,
            externalHoldPercent: externalHoldPercent,
            consecutiveClearSamples: consecutiveClearHoldSamples
        )

        if case .yielded = ownership {
            // Release MacWake's own prior cut exactly once on the way in (and retry if that
            // write fails), then touch nothing else — repeatedly re-asserting "charging
            // allowed" every tick would itself be a second controller fighting the first,
            // just in the opposite direction.
            if lastAdapterEnabled == false { Task { await restoreCharging() } }
            return
        }
        // Otherwise `.enforcing` (freshly resumed or unchanged): fall through to normal
        // limiting below on a fresh read of the current level and band.

        // Lid closed with a display attached: the adapter cut can drop that display, so the
        // standing limit steps back — power is restored if we had cut it — until the lid opens
        // or the display goes. Explicit actions (calibration, manual discharge) and Heat Guard
        // are the user's or a safety's call and are handled above, untouched.
        if holdCutsAdapter != false {
            let suppress = ClamshellGuard.shouldSuppressAdapterCut(
                lidClosed: LidAndDisplay.lidIsClosed(),
                externalDisplayAttached: LidAndDisplay.externalDisplayAttached(),
                allowOverride: allowCutInClamshell
            )
            if clamshellHoldSuppressed != suppress { clamshellHoldSuppressed = suppress }
            if suppress {
                limitReachedAt = nil
                if lastAdapterEnabled == false { Task { await restoreCharging() } }
                return
            }
        } else if clamshellHoldSuppressed {
            clamshellHoldSuppressed = false
        }

        let shouldChargeAllowed: Bool
        if batteryLevel >= limit {
            // On adapter-cut-only hardware, starting our own cut the instant the level
            // crosses the ceiling wins the race against native-hold detection by
            // construction — that detector needs several samples to confirm (checked every
            // tick, above, before this point is ever reached), and none of those samples can
            // land once MacWake's own cut is live. Give it its window first; only fall back
            // to enforcing here if nothing confirms in time.
            if lastAdapterEnabled != false, !sailingEnabled, holdCutsAdapter != false {
                let reachedAt = limitReachedAt ?? Date()
                limitReachedAt = reachedAt
                guard ChargeControlOwnership.mayEnforceLimitNow(
                    sinceLimitFirstReached: Date().timeIntervalSince(reachedAt)
                ) else { return }
            }
            shouldChargeAllowed = false                       // at/over ceiling → stop
        } else if batteryLevel <= lower {
            limitReachedAt = nil
            shouldChargeAllowed = true                        // dropped below band → resume
        } else {
            limitReachedAt = nil
            return                                            // inside band → hold / drift
        }

        guard lastAdapterEnabled != shouldChargeAllowed else { return }

        // Hard backstop against flapping — but only in the direction that stops charging.
        // Rate-limiting a *restore* leaves the Mac draining on AC for another window, which
        // is how the drop overshot the lower bound. Same mistake the calibration floor made.
        if ChargeHoldRules.toggleIsRateLimited(
            chargingAllowed: shouldChargeAllowed,
            sinceLastToggle: lastToggleAt.map { Date().timeIntervalSince($0) },
            minimumInterval: minToggleInterval
        ) {
            return
        }

        Task { await applyChargingAllowed(shouldChargeAllowed) }
    }

    // MARK: - Firmware limit

    private func loadFirmwareLimitSupport() {
        guard let proxy = remoteProxy() else { return }
        proxy.firmwareLimitSupported { [weak self] supported in
            Task { @MainActor in self?.firmwareLimitSupported = supported }
        }
    }

    /// Returns true while the firmware is the thing holding the limit, so the caller skips
    /// every other enforcement path. Anything that needs the battery to go past the limit
    /// (calibration, Top Up, manual discharge, a scheduled full charge, Heat Guard) or a
    /// confirmed macOS-native hold releases it and returns false.
    private func manageFirmwareLimit(batteryLevel: Int, externalHoldPercent: Int?) -> Bool {
        let eligible = useFirmwareLimit && firmwareLimitSupported == true && !firmwareLimitFailed
        let overridden = dischargeActive || calibrationActive || topUpActive || heatGuardPaused
            || externalHoldPercent != nil || scheduledChargeWindow(batteryLevel: batteryLevel)
        guard eligible, !overridden else {
            if firmwareLimitActive || firmwareApplied != nil { Task { await releaseFirmwareLimit() } }
            return false
        }

        let wanted = FirmwareChargeLimit.bounds(
            limit: limit, sailingEnabled: sailingEnabled, sailingLower: sailingLower, hysteresis: hysteresis
        )
        guard !firmwareRequestInFlight else { return true }

        if let applied = firmwareApplied, applied == wanted {
            // Re-check periodically: firmware state can be reset (sleep, a reboot of the SMC
            // endpoint) without this process hearing about it.
            if let checked = firmwareVerifiedAt, Date().timeIntervalSince(checked) < firmwareVerifyInterval { return true }
            firmwareRequestInFlight = true
            Task { await verifyFirmwareLimit(wanted) }
            return true
        }

        firmwareRequestInFlight = true
        Task { await applyFirmwareLimit(wanted) }
        return true
    }

    private func applyFirmwareLimit(_ bounds: (upper: Int, lower: Int)) async {
        defer { firmwareRequestInFlight = false }
        guard let proxy = remoteProxy() else { return }
        // A cut left over from the adapter-cut path would keep the Mac on battery regardless.
        if lastAdapterEnabled == false { _ = await restoreCharging() }
        let confirmed = await xpcBool { reply in
            proxy.setFirmwareLimit(upper: bounds.upper, lower: bounds.lower, reply: reply)
        }
        if confirmed {
            firmwareApplied = bounds
            firmwareLimitActive = true
            firmwareVerifiedAt = Date()
        } else {
            firmwareApplied = nil
            firmwareLimitActive = false
            firmwareLimitFailed = true   // this session: use the adapter-cut path instead
        }
    }

    private func verifyFirmwareLimit(_ bounds: (upper: Int, lower: Int)) async {
        defer { firmwareRequestInFlight = false }
        guard let proxy = remoteProxy() else { return }
        let intact = await xpcBool { reply in
            proxy.verifyFirmwareLimit(upper: bounds.upper, lower: bounds.lower, reply: reply)
        }
        if intact { firmwareVerifiedAt = Date() }
        else {
            // Drifted: forget it so the next evaluation applies it again from scratch.
            firmwareApplied = nil
            firmwareLimitActive = false
        }
    }

    @discardableResult
    private func releaseFirmwareLimit() async -> Bool {
        guard let proxy = remoteProxy() else { return false }
        let released = await xpcBool { reply in proxy.releaseFirmwareLimit(reply: reply) }
        if released {
            firmwareApplied = nil
            firmwareLimitActive = false
        }
        return released
    }

    private func forgetAppliedFirmwareLimit() {
        firmwareApplied = nil
        firmwareLimitActive = false
        firmwareVerifiedAt = nil
    }

    /// A recycled daemon releases the firmware limit on its way out, so what this process
    /// remembers about it is no longer true.
    private func forgetFirmwareLimit() {
        firmwareApplied = nil
        firmwareLimitActive = false
        firmwareVerifiedAt = nil
        firmwareLimitSupported = nil
        loadFirmwareLimitSupport()
    }

    // MARK: - Calibration


    /// Manually start a calibration cycle now (from the Settings button).
    func calibrateNow(batteryLevel: Int) {
        guard helperStatus == .ready else { return }
        startCalibration(batteryLevel: batteryLevel)
    }

    /// Force a force-discharge state via the adapter (CHIE), independent of sailing mode.
    @discardableResult
    private func forceDischarge(_ on: Bool) async -> Bool {
        guard let proxy = remoteProxy() else { return false }
        let ok = await xpcBool { reply in proxy.setForceDischarge(on, reply: reply) }
        if ok {
            lastAdapterEnabled = !on
            lastToggleAt = Date()
        }
        return ok
    }

    /// A battery already at or below the safety floor must never be drained further, so
    /// the discharge phase is skipped and the cycle starts by charging to 100%.
    private func startCalibration(batteryLevel: Int) {
        guard !calibrationActive else { return }
        let alreadyAtFloor = CalibrationRecovery.shouldRestoreImmediately(
            batteryLevel: batteryLevel,
            dischargeFloor: calibrationDischargeFloor
        )
        calibrationActive = true
        calibrationPhase = alreadyAtFloor ? .charge : .discharge
        calibrationHoldStart = nil
        calibrationStartedAt = Date()
        calibrationXPCFailureCount = 0
        if alreadyAtFloor {
            Task { await restoreCharging() }
        } else {
            Task { await forceDischarge(true) }   // begin by draining
        }
        DynamicIslandManager.shared.trigger(.alert(
            title: String(localized: "Battery Calibration"),
            message: String(localized: alreadyAtFloor
                            ? "Charging to 100% to recalibrate the battery."
                            : "Discharging, then a full charge to recalibrate the battery."),
            isWarning: false
        ))
    }

    private func endCalibration() {
        calibrationActive = false
        calibrationHoldStart = nil
        calibrationStartedAt = nil
        calibrationXPCFailureCount = 0
        DynamicIslandManager.shared.dismiss()
    }

    /// Cancel an in-progress calibration and resume normal charging/limiting.
    func cancelCalibration() {
        guard calibrationActive else { return }
        endCalibration()
        Task { await restoreCharging() }
    }

    /// Sleep suspends the app-side control loop, so release forced discharge before
    /// the system can sleep past the calibration floor.
    func cancelCalibrationBeforeSleep() {
        guard calibrationActive else { return }
        endCalibration()
        restoreChargingSynchronously()
    }

    private func restoreChargingSynchronously() {
        guard let proxy = remoteProxy() else { return }
        let semaphore = DispatchSemaphore(value: 0)
        var forceDischargeCleared = false
        var chargingEnabled = false
        proxy.setForceDischarge(false) { cleared in
            forceDischargeCleared = cleared
            proxy.setAdapterEnabled(true) { enabled in
                chargingEnabled = enabled
                semaphore.signal()
            }
        }
        guard semaphore.wait(timeout: .now() + 2) == .success,
              CalibrationRecovery.restoreSucceeded(
                forceDischargeCleared: forceDischargeCleared,
                chargingEnabled: chargingEnabled
              ) else { return }
        lastAdapterEnabled = true
        lastToggleAt = Date()
    }

    private enum CalibrationAbortReason { case timeout, helperUnreachable }

    /// Safety backstop: either the cycle ran far longer than any normal AC cycle should
    /// (e.g. a genuine unplug mid-cycle), or the helper stopped responding to repeated
    /// force-discharge calls — either way, stop draining/holding and restore normal
    /// charging rather than retrying silently forever.
    private func abortCalibration(reason: CalibrationAbortReason) {
        calibrationActive = false
        calibrationHoldStart = nil
        calibrationStartedAt = nil
        calibrationXPCFailureCount = 0
        Task { await restoreCharging() }
        let message: String
        switch reason {
        case .timeout:
            message = String(localized: "Calibration took too long and was stopped. Charging has resumed.")
        case .helperUnreachable:
            message = String(localized: "Calibration was stopped because the helper stopped responding. Charging has resumed.")
        }
        DynamicIslandManager.shared.trigger(.alert(
            title: String(localized: "Calibration Stopped"),
            message: message,
            isWarning: true
        ))
    }

    private func finishCalibration() {
        calibrationActive = false
        calibrationHoldStart = nil
        calibrationStartedAt = nil
        calibrationXPCFailureCount = 0
        DynamicIslandManager.shared.trigger(.alert(
            title: String(localized: "Calibration Complete"),
            message: String(localized: "Battery recalibrated. Charge limit resumed."),
            isWarning: false
        ))
    }

    // MARK: - Fan control

    /// Queries fan hardware info from the helper and (re)applies the saved fan setting.
    func loadFanInfo() {
        guard let proxy = remoteProxy() else { return }
        proxy.getFanInfo { [weak self] count, minRPM, maxRPM in
            Task { @MainActor in
                guard let self else { return }
                self.fanCount = count
                self.fanMinRPM = minRPM
                self.fanMaxRPM = maxRPM
                if self.fanTargetRPM == 0 {
                    // Safe default ~40% of max, never 0 (0 RPM would stop the fan).
                    self.fanTargetRPM = maxRPM > 0 ? max(minRPM, Int(Double(maxRPM) * 0.4)) : 2500
                }
                if self.fanControlEnabled, count > 0 { await self.applyFan() }
            }
        }
    }

    /// True when the last attempt to force a fan speed didn't take on this Mac, so the UI
    /// can say so instead of leaving a slider that does nothing.
    /// Whether holding the limit on this Mac means cutting adapter input — i.e. the battery
    /// actually discharges — rather than inhibiting charge while staying on adapter power.
    /// `nil` until the helper has answered. Detected from SMC key availability per machine,
    /// so it cannot be inferred from the chip name.
    @Published private(set) var holdCutsAdapter: Bool?

    /// User authorization for the *standing limit* to cut adapter input to enforce itself,
    /// on hardware where that's the only mechanism available. A fresh install defaults to
    /// off (never asked); an existing user upgrading with Charge Limit already configured
    /// defaults to on, so upgrading doesn't silently turn off protection they already had —
    /// see ChargeLimitAuthorization.defaultAllowActiveDischarge. The toggle sits right next
    /// to the existing disclosure that explains what it's authorizing. Manual Discharge and
    /// calibration are unaffected — they carry their own explicit start confirmation and
    /// don't read this at all.
    @Published var allowActiveDischarge: Bool {
        didSet {
            UserDefaults.standard.set(allowActiveDischarge, forKey: "allowActiveDischarge")
            // Release promptly if the standing limit was plausibly the one holding it —
            // but never touch charging state that belongs to a different, independently
            // authorized mechanism that happens to be active at the same moment.
            if !allowActiveDischarge, lastAdapterEnabled == false,
               !dischargeActive, !calibrationActive, !heatGuardPaused {
                Task { await self.restoreCharging() }
            }
        }
    }

    /// One-time disclosure for the upgrade case above: an existing user's active-discharge
    /// authorization was just turned on for them without asking, so say so once. Dismissing
    /// it persists — this never reappears once acknowledged, and never appears at all for a
    /// fresh install (which defaulted off and has nothing to disclose).
    @Published var showMigrationNotice: Bool

    func dismissMigrationNotice() {
        showMigrationNotice = false
        UserDefaults.standard.set(true, forKey: "didShowActiveDischargeMigrationNotice")
    }

    /// The running daemon's reported version. Surfaced in Settings because a machine on an
    /// outdated helper behaves in ways the current build cannot explain, and until now there
    /// was nothing in the UI that said so.
    @Published private(set) var helperVersion: String?

    /// What this build ships, for the UI to compare against `helperVersion` without needing
    /// the shared module.
    let expectedHelperVersion = kMacWakeHelperVersion

    private func loadHelperVersion() {
        guard let proxy = remoteProxy() else { return }
        proxy.getVersion { [weak self] version in
            Task { @MainActor in self?.helperVersion = version }
        }
    }

    private func loadChargeControlMethod() {
        guard let proxy = remoteProxy() else { return }
        proxy.chargeControlMethod { [weak self] method in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // "none" leaves this nil: there is no hold to describe.
                if method.hasPrefix("adapter:") { self.holdCutsAdapter = true }
                else if method.hasPrefix("inhibit:") { self.holdCutsAdapter = false }
            }
        }
    }

    @Published private(set) var fanControlUnsupported = false

    // Set right before a failed manual attempt flips fanControlEnabled back to false itself,
    // so the automatic-restore Task that didSet immediately queues can tell "the switch is
    // off because activation just failed" apart from "the user turned it off" — the former
    // must not erase the failure note the previous Task set a moment earlier.
    private var isRollingBackFanAfterFailure = false

    /// True while a manual request is waiting on the helper. Taking a fan over on M3/M4 means
    /// asking macOS to let go first, which takes several seconds — the UI says so instead of
    /// showing a switch that appears to do nothing.
    @Published private(set) var fanControlEngaging = false

    private var fanApplyInFlight = false
    private var fanApplyQueued = false

    /// Longest a manual request may take end to end: the helper waits up to 20 s for the
    /// system to release the fan, plus the target write.
    private let fanEngageTimeout: TimeInterval = 30

    private func applyFan() async {
        guard helperStatus == .ready, fanCount > 0, let proxy = remoteProxy() else { return }

        guard fanControlEnabled else {
            // Never queued behind a manual request: the helper treats this call as the
            // cancel for a takeover still waiting on the system.
            _ = await xpcBool { reply in proxy.setFanManual(false, rpm: 0, reply: reply) }
            if !isRollingBackFanAfterFailure { fanControlUnsupported = false }
            isRollingBackFanAfterFailure = false
            return
        }

        // A slider drag re-applies the target on every step. One request at a time; whatever
        // arrived meanwhile is folded into a single follow-up with the latest target.
        if fanApplyInFlight { fanApplyQueued = true; return }
        fanApplyInFlight = true
        fanControlEngaging = true
        var applied = false
        repeat {
            fanApplyQueued = false
            let rpm = min(max(fanTargetRPM, fanMinRPM), fanMaxRPM == 0 ? fanTargetRPM : fanMaxRPM)
            applied = await xpcBool(timeout: fanEngageTimeout) { reply in
                proxy.setFanManual(true, rpm: rpm, reply: reply)
            }
            // Switched off while waiting: the restore call already ran, and the request that
            // just came back false was cancelled by it — not a failure to report.
            if !fanControlEnabled { break }
        } while fanApplyQueued && applied
        fanApplyInFlight = false
        fanControlEngaging = false
        guard fanControlEnabled else { return }

        // The helper confirms manual mode by reading it back, so a false here means this
        // Mac's SMC genuinely refused fan control — don't pretend it's on.
        fanControlUnsupported = !applied
        if !applied {
            isRollingBackFanAfterFailure = true
            fanControlEnabled = false
        }
    }

    func restoreFanAuto() {
        guard let proxy = remoteProxy() else { return }
        proxy.setFanManual(false, rpm: 0) { _ in }
    }

    /// Sleep suspends the app-side control loop the same way it does for charge control
    /// (see `cancelCalibrationBeforeSleep`) — a manual fan target has no thermal failsafe
    /// once evaluate()'s heartbeat stops running for the whole sleep duration. Live M5 Pro
    /// testing (#16) found manual mode surviving real system sleep/wake untouched, because
    /// the only cleanup attempted was an async Task queued from the willSleep notification —
    /// not guaranteed to run before the OS actually suspends. Blocks on a semaphore like the
    /// calibration path, and clears the persisted preference so wake can't silently reapply
    /// a target that was never re-confirmed safe for whatever comes after sleep.
    func cancelFanControlBeforeSleep() {
        if quietFanHolding, let proxy = remoteProxy() {
            let semaphore = DispatchSemaphore(value: 0)
            proxy.setFanManual(false, rpm: 0) { _ in semaphore.signal() }
            _ = semaphore.wait(timeout: .now() + 2)
            quietFanHolding = false
        }
        guard fanControlEnabled else { return }
        if let proxy = remoteProxy() {
            let semaphore = DispatchSemaphore(value: 0)
            proxy.setFanManual(false, rpm: 0) { _ in semaphore.signal() }
            _ = semaphore.wait(timeout: .now() + 2)
        }
        fanControlEnabled = false
    }

    /// Builds a copyable fan report and puts it on the pasteboard. Console logging proved
    /// useless for remote debugging — it can't tell you whether the daemon even reloaded —
    /// so this asks the running daemon directly and shows its answer, including the helper
    /// version actually serving XPC versus the one this app expects.
    func copyFanDiagnostics() async -> String {
        let header = """
        MacWake fan diagnostics
        app \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?") \
        (build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))
        expects helper v\(kMacWakeHelperVersion)

        """
        guard var proxy = remoteProxy() else {
            let report = header + "helperStatus=\(helperStatus)\nfanCount=\(fanCount) min=\(fanMinRPM) max=\(fanMaxRPM)\n" +
                "manualEnabled=\(fanControlEnabled) target=\(fanTargetRPM)\n\nXPC: no connection to the daemon"
            copyToPasteboard(report)
            return report
        }
        var body = processStalenessReport() + "\n"
        var daemonReport = await askDaemonForDiagnostics(proxy)
        // A stale daemon can't answer, and asking the tester to press Reload first proved
        // unreliable — so remediate here and report both attempts.
        if daemonReport.hasPrefix("XPC:") {
            body += daemonReport + "\n\nforcing reload…\n"
            body += await forceReloadHelper() + "\n\n"
            guard let fresh = remoteProxy() else {
                let report = header + "helperStatus=\(helperStatus)\nfanCount=\(fanCount) min=\(fanMinRPM) max=\(fanMaxRPM)\n" +
                    "manualEnabled=\(fanControlEnabled) target=\(fanTargetRPM)\n\n" + body + "XPC: no connection after reload"
                copyToPasteboard(report)
                return report
            }
            proxy = fresh
            daemonReport = await askDaemonForDiagnostics(proxy)
        }
        // Refresh fanCount/min/max from the daemon we actually just talked to before
        // printing them. The old code snapshotted these at the top of the function, so a
        // report captured mid-reload showed the pre-reload (often zeroed) values next to a
        // daemon dump reporting FNum=2 from the daemon that had just replaced it.
        await refreshFanInfo(proxy)
        let summary = "helperStatus=\(helperStatus)\nfanCount=\(fanCount) min=\(fanMinRPM) max=\(fanMaxRPM)\n" +
            "manualEnabled=\(fanControlEnabled) target=\(fanTargetRPM)\n\n"
        let report = header + summary + body + daemonReport
        copyToPasteboard(report)
        return report
    }

    /// Fetches current fan info from a live proxy and updates published state, so both the
    /// UI and the diagnostics report reflect the daemon actually being talked to right now.
    private func refreshFanInfo(_ proxy: MacWakeHelperProtocol) async {
        let (count, minRPM, maxRPM) = await withCheckedContinuation { (cont: CheckedContinuation<(Int, Int, Int), Never>) in
            var resumed = false
            proxy.getFanInfo { c, mn, mx in
                guard !resumed else { return }; resumed = true
                cont.resume(returning: (c, mn, mx))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard !resumed else { return }; resumed = true
                cont.resume(returning: (0, 0, 0))
            }
        }
        guard count > 0 else { return }
        fanCount = count
        fanMinRPM = minRPM
        fanMaxRPM = maxRPM
    }

    private func askDaemonForDiagnostics(_ proxy: MacWakeHelperProtocol) async -> String {
        await withCheckedContinuation { cont in
            var resumed = false
            proxy.fanDiagnostics { text in
                guard !resumed else { return }; resumed = true
                cont.resume(returning: text)
            }
            // An old daemon has no fanDiagnostics selector: the call fails via the
            // connection's error handler, so don't hang the button forever.
            // Generous: the probe runs the real fan takeover, which on M3/M4 alone can wait
            // ~20 s for macOS to release each fan before the 4 s response measurement.
            DispatchQueue.main.asyncAfter(deadline: .now() + 75) {
                guard !resumed else { return }; resumed = true
                cont.resume(returning: "XPC: no reply in 75s — the running daemon is OLD (no fanDiagnostics).")
            }
        }
    }

    /// Compares when the running daemon process started against when the on-disk helper
    /// binary was last written. A process older than the binary is proof it's stale — the
    /// question no XPC call can answer once the daemon is too old to respond.
    private func processStalenessReport() -> String {
        #if !APPSTORE
        let helperPath = Bundle.main.bundlePath + "/Contents/MacOS/MacWakeHelper"
        let mtime = (try? FileManager.default.attributesOfItem(atPath: helperPath)[.modificationDate] as? Date) ?? nil

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid,lstart,comm"]
        let pipe = Pipe()
        p.standardOutput = pipe
        var line = "(daemon process not found)"
        if (try? p.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            if let match = out.split(separator: "\n").first(where: { $0.contains("MacWakeHelper") }) {
                line = match.trimmingCharacters(in: .whitespaces)
            }
        }
        let mtimeText = mtime.map { ISO8601DateFormatter().string(from: $0) } ?? "?"
        return "on-disk helper mtime: \(mtimeText)\nrunning daemon: \(line)"
        #else
        return ""
        #endif
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Forces the daemon to be torn down and re-registered, regardless of version, and
    /// reports each step. Order matters: our live XPC connection keeps the old process
    /// alive, so it must be invalidated BEFORE unregistering, and launchd needs a moment
    /// to actually reap the job before a re-register loads the new binary. The previous
    /// version unregistered first and swallowed every error with `try?`, which is why a
    /// tester's daemon silently stayed on the original binary.
    @discardableResult
    /// Replace a stale daemon by recycling the process, not the registration.
    ///
    /// The obvious sequence — unregister, then register — cannot work: macOS refuses
    /// `register()` immediately after `unregister()` in the same session with "Operation not
    /// permitted", so the old code tore the daemon down and left the Mac with none at all.
    /// The job is already registered and points into the app bundle, so asking the running
    /// process to exit is enough; launchd starts the current binary on the next connection.
    ///
    /// `register()` is attempted only when the job genuinely isn't registered — the one case
    /// where it is both necessary and permitted.
    func forceReloadHelper() async -> String {
        var log = "status: \(service.status.rawValue)\n"

        guard service.status == .enabled else {
            do { try service.register(); log += "register ok\n" }
            catch { log += "register FAILED: \(error.localizedDescription)\n" }
            log += "final status: \(service.status.rawValue)"
            helperVersion = nil
            refreshStatus()
            return log
        }

        let exited = await xpcBool(timeout: 5) { [weak self] reply in
            guard let proxy = self?.remoteProxy() else { return reply(false) }
            proxy.exitForUpdate(reply: reply)
        }
        log += exited ? "daemon asked to exit\n" : "daemon did not answer the exit request\n"
        connection?.invalidate()
        connection = nil

        // launchd starts the replacement on demand, so reconnect and read the version back
        // instead of assuming the swap happened.
        var reported = ""
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            reported = await xpcString(timeout: 2) { [weak self] reply in
                guard let proxy = self?.remoteProxy() else { return reply("") }
                proxy.getVersion(reply: reply)
            }
            if reported == kMacWakeHelperVersion { break }
            connection?.invalidate()
            connection = nil
        }
        log += "daemon now reports \(reported.isEmpty ? "nothing" : reported)"
        log += reported == kMacWakeHelperVersion ? " — up to date\n" : " — still not current\n"

        // A daemon that never answers even getVersion across 15 fresh-connection retries
        // isn't outdated — it isn't actually running (crashed, or held down by launchd's
        // crash-loop backoff) despite SMAppService still reporting it `.enabled`. Asking a
        // dead process to gracefully exit was the only recovery this had, so it did nothing
        // and left the daemon unreachable indefinitely — reported live, with "Reload Helper"
        // producing the same unreachable report every time. unregister()+register() forces
        // launchd to tear down the stale job registration and spawn a genuinely new process,
        // the same recovery uninstall() already relies on elsewhere in this file.
        if reported.isEmpty {
            log += await recycleUnauthenticatedDaemon()
            reported = helperVersion ?? ""
        }
        if reported.isEmpty {
            log += "daemon unreachable — attempting hard reset (unregister + register)\n"
            do {
                try await service.unregister()
                try service.register()
                log += "hard reset ok\n"
            } catch {
                log += "hard reset FAILED: \(error.localizedDescription)\n"
            }
            connection?.invalidate()
            connection = nil
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                reported = await xpcString(timeout: 2) { [weak self] reply in
                    guard let proxy = self?.remoteProxy() else { return reply("") }
                    proxy.getVersion(reply: reply)
                }
                if !reported.isEmpty { break }
                connection?.invalidate()
                connection = nil
            }
            log += "after hard reset, daemon reports \(reported.isEmpty ? "nothing" : reported)"
            log += reported == kMacWakeHelperVersion ? " — up to date\n"
                : (reported.isEmpty ? " — still unreachable\n" : " — still not current\n")
        }

        log += "final status: \(service.status.rawValue)"
        helperVersion = nil
        refreshStatus()
        forgetFirmwareLimit()
        fanCount = 0
        loadFanInfo()
        return log
    }

    /// String-reply counterpart of `xpcBool`, with the same never-hang guarantee: a stale
    /// daemon missing a newly added method would otherwise leave the caller waiting forever.
    private func xpcString(timeout: TimeInterval = 3,
                           _ call: @escaping (@escaping (String) -> Void) -> Void) async -> String {
        await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            let lock = NSLock()
            var done = false
            func finish(_ value: String) {
                lock.lock(); defer { lock.unlock() }
                if done { return }; done = true
                cont.resume(returning: value)
            }
            call { finish($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish("") }
        }
    }

    /// Failsafe: called with the hottest sensor reading. If fan control is forcing a
    /// manual speed while the Mac runs hot, revert to automatic so it can cool.
    // MARK: - Energy Mode

    /// Reads the current macOS Energy Mode from `pmset -g custom` (no root needed).
    /// Energy Mode is a helper-backed feature; the App Store build has no helper and can't
    /// spawn subprocesses in the sandbox, so this whole path (Process/pmset) is compiled out.
    func readEnergyMode() {
        #if !APPSTORE
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g", "custom"]
        let pipe = Pipe()
        p.standardOutput = pipe
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let out = String(data: data, encoding: .utf8) ?? ""
            // Use the AC ("AC Power") block if present, else whatever is reported.
            let low = lastValue(of: "lowpowermode", in: out)
            let high = lastValue(of: "highpowermode", in: out)
            highPowerSupported = out.contains("highpowermode")
            if high == 1 { energyMode = 2 }
            else if low == 1 { energyMode = 1 }
            else { energyMode = 0 }
        } catch {
            // pmset unavailable — leave defaults.
        }
        #endif
    }

    #if !APPSTORE
    private func lastValue(of key: String, in text: String) -> Int {
        var result = 0
        for line in text.split(separator: "\n") where line.contains(key) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if let v = parts.last, let n = Int(v) { result = n }
        }
        return result
    }
    #endif

    /// Applies an Energy Mode via the helper (needs root). 0=Auto, 1=Low, 2=High.
    func setEnergyMode(_ mode: Int) {
        guard helperStatus == .ready, let proxy = remoteProxy() else { return }
        let target = (mode == 2 && !highPowerSupported) ? 0 : mode
        energyMode = target
        proxy.setEnergyMode(target) { [weak self] _ in
            Task { @MainActor in self?.readEnergyMode() }
        }
    }

    /// Called with each sensor refresh (every 30 s). Changes are at least a minute apart so a
    /// temperature hovering at a boundary can't make the fan hunt.
    func quietFanCheck(temperature: Double?, rpm: Double?, now: Date = Date()) {
        guard quietFanEnabled, helperStatus == .ready, fanCount > 0, !quietFanRequestInFlight else { return }
        let hold = QuietFanRule.shouldHold(currentlyHolding: quietFanHolding, temperature: temperature,
                                           rpm: rpm, minRPM: fanMinRPM, threshold: quietFanThreshold)
        guard hold != quietFanHolding else { return }
        if let changed = quietFanChangedAt, now.timeIntervalSince(changed) < 60, hold { return }
        guard let proxy = remoteProxy() else { return }
        quietFanRequestInFlight = true
        quietFanChangedAt = now
        let rpm = fanMinRPM
        Task {
            let applied = await xpcBool(timeout: hold ? fanEngageTimeout : 3) { reply in
                proxy.setFanManual(hold, rpm: rpm, reply: reply)
            }
            quietFanRequestInFlight = false
            guard quietFanEnabled else { return }
            if hold, !applied {
                // This Mac's SMC refused the takeover; say so like the manual control does.
                fanControlUnsupported = true
                quietFanEnabled = false
                return
            }
            quietFanHolding = hold && applied
        }
    }

    private func releaseQuietFan() {
        guard quietFanHolding else { return }
        quietFanHolding = false
        restoreFanAuto()
    }

    func fanTemperatureCheck(maxTempC: Double) {
        guard fanControlEnabled, fanCount > 0, maxTempC >= fanFailsafeTempC else { return }
        fanControlEnabled = false   // didSet restores auto
        DynamicIslandManager.shared.trigger(.alert(
            title: String(localized: "Fan Control Paused"),
            message: String(localized: "High temperature — fans returned to automatic."),
            isWarning: true
        ))
    }
}

/// Whether MacWake is actively enforcing its own standing charge limit right now, or has
/// yielded runtime enforcement to a confirmed external hold (typically macOS's native
/// Charge Limit) while keeping the user's MacWake configuration untouched.
///
/// Yielding is prompt: a single confirmed external hold is enough, because letting MacWake's
/// own CHIE enforcement keep re-asserting while something else already holds the battery is
/// exactly the two-controllers-fighting outcome this exists to prevent — both mechanisms are
/// known to use the same SMC key on hardware with no separate inhibit key. Resuming is
/// deliberately slower: the user's MacWake authorization was never revoked, so control should
/// only come back once the external hold has reliably ended, not on the first ambiguous or
/// missing sample the detector's own conservative verdicts can produce even while a real hold
/// is still in effect.
enum ChargeControlOwnership: Equatable {
    case enforcing
    /// `toPercent` is always the *last confirmed* hold — it never resets to some other value
    /// during the grace period below, which is what a UI reading the live detector's verdict
    /// instead of this one got wrong: the moment a single tick came back ambiguous, the raw
    /// signal fell back to "100, nothing detected" and got shown as "macOS is holding at
    /// 100%" while still genuinely yielded and waiting to confirm the real hold had cleared.
    /// `confirmingResume` distinguishes "actively confirmed this tick" from "grace period,
    /// counting clear samples toward resuming" so the UI can word those two states honestly
    /// instead of presenting the grace period as if it were still a live, current reading.
    case yielded(toPercent: Int, confirmingResume: Bool)

    /// - Parameters:
    ///   - externalHoldPercent: this tick's detector verdict; `nil` means nothing confirmed.
    ///   - consecutiveClearSamples: how many ticks in a row have read `nil` while yielded.
    static func next(current: ChargeControlOwnership, externalHoldPercent: Int?,
                     consecutiveClearSamples: Int, resumeAfterClearSamples: Int = 3) -> ChargeControlOwnership {
        if let percent = externalHoldPercent {
            return .yielded(toPercent: percent, confirmingResume: false)
        }
        guard case .yielded(let lastConfirmed, _) = current else { return .enforcing }
        if consecutiveClearSamples >= resumeAfterClearSamples { return .enforcing }
        return .yielded(toPercent: lastConfirmed, confirmingResume: true)
    }

    /// Whether the standing limit may cut the adapter *yet* on adapter-cut-only hardware, or
    /// should still hold off a little longer to give native-hold detection its own chance
    /// first. `ExternalChargeHold.detect` needs several consecutive samples (3 × the 30s
    /// heartbeat ≈ 90s) before it will ever confirm a hold — and once MacWake's own cut is
    /// live, every sample gathered while holding is excluded from that detection (it would
    /// otherwise "detect" its own hold as external). So enforcing immediately on the very
    /// first tick the level crosses the ceiling wins the race by construction: a native macOS
    /// Charge Limit configured at the same threshold never gets the ~90s it needs to prove
    /// itself, and MacWake drains the battery to its own lower bound before the detector could
    /// have ever said otherwise. `graceInterval` is set comfortably above that window so the
    /// detector's verdict — checked earlier in `evaluate()`, every tick — has room to land
    /// first; this only delays the *first* cut of a cycle, never an already-enforcing hold.
    static func mayEnforceLimitNow(sinceLimitFirstReached: TimeInterval, graceInterval: TimeInterval = 100) -> Bool {
        sinceLimitFirstReached >= graceInterval
    }
}

/// Whether the standing charge limit may actually cut adapter input to enforce itself.
///
/// Enforcing a ceiling on hardware with no clean charge-inhibit key means running the
/// battery down on AC — a real, sometimes surprising, consequence "limit charging" alone
/// doesn't convey. This gates only the standing limit's own enforcement, not Manual
/// Discharge or calibration, which already carry their own explicit start confirmation and
/// represent the user acting right now rather than a background policy acting on their
/// behalf indefinitely.
enum ChargeLimitAuthorization {
    /// A confirmed clean charge-inhibit key never discharges to hold, so there is nothing to
    /// authorize — the switch this drives is not even shown on that hardware. Unconfirmed
    /// (`nil`, e.g. detection hasn't completed yet) is treated the same as adapter-cut: the
    /// safer assumption until proven otherwise, matching how this codebase already treats
    /// ambiguity elsewhere (fail toward not enforcing, never toward silently discharging).
    static func standingLimitMayEnforce(holdCutsAdapter: Bool?, allowActiveDischarge: Bool) -> Bool {
        if holdCutsAdapter == false { return true }
        return allowActiveDischarge
    }

    /// The default for a missing `allowActiveDischarge` key can't be a single constant: a
    /// fresh install has never earned the right to discharge the battery unasked, but an
    /// existing user who already had Charge Limit configured before this switch existed
    /// would otherwise have their protection silently switched off on upgrade. `chargeLimitEnabled`
    /// predates the authorization split, so its presence in defaults distinguishes the two.
    static func defaultAllowActiveDischarge(hasPriorChargeLimitConfig: Bool) -> Bool {
        hasPriorChargeLimitConfig
    }
}
