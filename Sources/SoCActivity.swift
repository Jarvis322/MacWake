#if !APPSTORE
import Foundation
import IOKit
import Observation

// IOReport (libIOReport.dylib) has no public header. These are the declarations that
// powermetrics-style tools use; each returns a +1 object except the Get* accessors.
@_silgen_name("IOReportCopyChannelsInGroup")
private func IOReportCopyChannelsInGroup(_ group: CFString?, _ subgroup: CFString?, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> Unmanaged<CFMutableDictionary>?
@_silgen_name("IOReportMergeChannels")
private func IOReportMergeChannels(_ into: CFMutableDictionary, _ from: CFMutableDictionary, _ unused: CFTypeRef?)
@_silgen_name("IOReportCreateSubscription")
private func IOReportCreateSubscription(_ unused: UnsafeRawPointer?, _ channels: CFMutableDictionary,
                                        _ subscribed: UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>,
                                        _ a: UInt64, _ b: CFTypeRef?) -> Unmanaged<AnyObject>?
@_silgen_name("IOReportCreateSamples")
private func IOReportCreateSamples(_ subscription: AnyObject, _ channels: CFMutableDictionary, _ unused: CFTypeRef?) -> Unmanaged<CFDictionary>?
@_silgen_name("IOReportCreateSamplesDelta")
private func IOReportCreateSamplesDelta(_ previous: CFDictionary, _ current: CFDictionary, _ unused: CFTypeRef?) -> Unmanaged<CFDictionary>?
@_silgen_name("IOReportChannelGetChannelName")
private func IOReportChannelGetChannelName(_ channel: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportChannelGetUnitLabel")
private func IOReportChannelGetUnitLabel(_ channel: CFDictionary) -> Unmanaged<CFString>?
@_silgen_name("IOReportSimpleGetIntegerValue")
private func IOReportSimpleGetIntegerValue(_ channel: CFDictionary, _ unused: Int32) -> Int64
@_silgen_name("IOReportStateGetCount")
private func IOReportStateGetCount(_ channel: CFDictionary) -> Int32
@_silgen_name("IOReportStateGetNameForIndex")
private func IOReportStateGetNameForIndex(_ channel: CFDictionary, _ index: Int32) -> Unmanaged<CFString>?
@_silgen_name("IOReportStateGetResidency")
private func IOReportStateGetResidency(_ channel: CFDictionary, _ index: Int32) -> Int64

/// One reading of how busy the GPU and the Neural Engine are. Each field is nil where this
/// Mac doesn't expose it.
struct SoCActivitySample: Equatable {
    /// 0...1, from the GPU driver's own utilization counter.
    var gpuUsage: Double?
    /// Watts, averaged over the interval since the previous sample.
    var gpuPower: Double?
    /// 0...1. macOS reports no Neural Engine utilization, so this is the share of the
    /// interval in which the Neural Engine asked the memory fabric for more than its idle
    /// bandwidth: busy, not how much of its capacity it used.
    var neuralEngineActivity: Double?
}

enum SoCActivityMath {
    /// Joules per unit for IOReport's energy unit labels.
    static func joules(_ value: Int64, unit: String) -> Double? {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "nJ": return Double(value) / 1e9
        case "uJ", "µJ": return Double(value) / 1e6
        case "mJ": return Double(value) / 1e3
        case "J": return Double(value)
        default: return nil
        }
    }

    /// Share of time outside the lowest bandwidth state. nil when there is no residency at all.
    static func activeShare(residency: [(state: String, time: Int64)], idleState: String) -> Double? {
        let total = residency.reduce(Int64(0)) { $0 + max(0, $1.time) }
        guard total > 0 else { return nil }
        let idle = residency.first { $0.state.trimmingCharacters(in: .whitespaces) == idleState }?.time ?? 0
        return min(1, max(0, Double(total - idle) / Double(total)))
    }
}

/// Reads GPU utilization from the IOAccelerator driver, and GPU energy and Neural Engine
/// bandwidth states from IOReport. No root needed. Not thread-safe: use from one actor.
final class SoCActivityReader {
    private static let gpuEnergyChannel = "GPU Energy"
    private static let neuralEngineChannel = "ANE-AF-BW"
    private static let neuralEngineIdleState = "VMIN"

    private var subscription: AnyObject?
    private var channels: CFMutableDictionary?
    private var previous: (samples: CFDictionary, time: Date)?

    init() {
        guard let energy = IOReportCopyChannelsInGroup("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        else { return }
        if let floors = IOReportCopyChannelsInGroup("PMP" as CFString, "SOC Floor" as CFString, 0, 0, 0)?.takeRetainedValue() {
            IOReportMergeChannels(energy, floors, nil)
        }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = IOReportCreateSubscription(nil, energy, &subscribed, 0, nil)?.takeRetainedValue() else { return }
        subscribed?.release()
        subscription = sub
        channels = energy
    }

    /// The first call only primes the counters, so its power and activity are nil.
    func sample(now: Date = Date()) -> SoCActivitySample {
        var result = SoCActivitySample(gpuUsage: Self.gpuUtilization())
        guard let subscription, let channels,
              let current = IOReportCreateSamples(subscription, channels, nil)?.takeRetainedValue() else { return result }
        defer { previous = (current, now) }
        guard let previous, now.timeIntervalSince(previous.time) > 0.2,
              let delta = IOReportCreateSamplesDelta(previous.samples, current, nil)?.takeRetainedValue() as NSDictionary?,
              let list = delta["IOReportChannels"] as? [NSDictionary] else { return result }
        let seconds = now.timeIntervalSince(previous.time)

        for channel in list {
            let ref = channel as CFDictionary
            guard let name = IOReportChannelGetChannelName(ref)?.takeUnretainedValue() as String? else { continue }
            if name == Self.gpuEnergyChannel {
                let unit = (IOReportChannelGetUnitLabel(ref)?.takeUnretainedValue() as String?) ?? ""
                if let joules = SoCActivityMath.joules(IOReportSimpleGetIntegerValue(ref, 0), unit: unit) {
                    result.gpuPower = max(0, joules / seconds)
                }
            } else if name == Self.neuralEngineChannel {
                let residency = (0..<IOReportStateGetCount(ref)).map { index in
                    (state: (IOReportStateGetNameForIndex(ref, index)?.takeUnretainedValue() as String?) ?? "",
                     time: IOReportStateGetResidency(ref, index))
                }
                result.neuralEngineActivity = SoCActivityMath.activeShare(residency: residency,
                                                                         idleState: Self.neuralEngineIdleState)
            }
        }
        return result
    }

    private static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var highest: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString,
                                                              kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
                  let percent = (stats["Device Utilization %"] as? NSNumber)?.doubleValue else { continue }
            highest = max(highest ?? 0, min(100, max(0, percent)) / 100)
        }
        return highest
    }
}

/// Owns the reader so its IOReport sampling (about 10 ms) runs off the main thread.
actor SoCActivitySampler {
    private let reader = SoCActivityReader()

    func sample() -> SoCActivitySample { reader.sample() }
}

/// Samples every two seconds, only while a view that shows the readings is on screen.
@MainActor
@Observable
final class SoCActivityMonitor {
    static let shared = SoCActivityMonitor()

    private(set) var sample: SoCActivitySample?

    @ObservationIgnored private let sampler = SoCActivitySampler()
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var loop: Task<Void, Never>?

    private init() {}

    func begin() {
        viewers += 1
        guard loop == nil else { return }
        loop = Task { [weak self, sampler] in
            while !Task.isCancelled {
                let next = await sampler.sample()
                guard !Task.isCancelled, let self else { return }
                if next != self.sample { self.sample = next }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func end() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        loop?.cancel()
        loop = nil
    }
}
#endif
