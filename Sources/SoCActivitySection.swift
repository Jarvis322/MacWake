#if !APPSTORE
import SwiftUI

/// GPU and Neural Engine activity for the Monitor tab. Its own view, so the two-second
/// sampling redraws these cards and not the whole panel.
struct SoCActivitySection: View {
    /// From the battery tracker, which the parent already observes.
    let gpuTemperature: Double?

    private var monitor: SoCActivityMonitor { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CHIP ACTIVITY")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)

            if let sample = monitor.sample {
                HStack(spacing: 8) {
                    card(title: "GPU",
                         value: SoCActivityText.percent(sample.gpuUsage),
                         detail: SoCActivityText.gpuDetail(power: sample.gpuPower, temperature: gpuTemperature),
                         color: .indigo)
                    card(title: "Neural Engine",
                         value: SoCActivityText.percent(sample.neuralEngineActivity),
                         detail: String(localized: "Time busy"),
                         color: .teal)
                }
                Text("NEURAL_ENGINE_ACTIVITY_HELP")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Sampling…").font(.caption2).foregroundColor(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .depthSurface(cornerRadius: 10)
            }
        }
        .onAppear { monitor.begin() }
        .onDisappear { monitor.end() }
    }

    private func card(title: LocalizedStringKey, value: String, detail: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(.title2, design: .rounded))
                .fontWeight(.bold)
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .rollingDigits(value)
            Text(detail)
                .font(.caption2.monospacedDigit())
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .depthSurface(cornerRadius: 10)
        .accessibilityElement(children: .combine)
    }
}

/// The second line of the 3D model's SoC card: GPU and Neural Engine at a glance.
struct SoCActivityDetail: View {
    let gpuTemperature: Double?

    private var monitor: SoCActivityMonitor { .shared }

    var body: some View {
        Text(text)
            .onAppear { monitor.begin() }
            .onDisappear { monitor.end() }
    }

    private var text: String {
        guard let sample = monitor.sample else {
            return gpuTemperature.map { String(format: String(localized: "SCENE_GPU_FMT"), $0) }
                ?? String(localized: "SCENE_SOC_DETAIL")
        }
        let gpu = [SoCActivityText.percent(sample.gpuUsage), SoCActivityText.gpuDetail(power: sample.gpuPower, temperature: gpuTemperature)]
            .filter { !$0.isEmpty && $0 != "—" }
            .joined(separator: " · ")
        return String(format: String(localized: "SCENE_SOC_ACTIVITY_FMT"), gpu, SoCActivityText.percent(sample.neuralEngineActivity))
    }
}

enum SoCActivityText {
    static func percent(_ share: Double?) -> String {
        share.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—"
    }

    static func gpuDetail(power: Double?, temperature: Double?) -> String {
        [power.map { String(format: "%.1f W", $0) }, temperature.map { String(format: "%.0f°C", $0) }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
#endif
