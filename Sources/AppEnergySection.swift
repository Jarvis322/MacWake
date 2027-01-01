#if !APPSTORE
import AppKit
import SwiftUI

/// Which apps used the battery, today or over the last week. Its own view so the once-a-minute
/// ledger update redraws this list and not the whole panel.
struct AppEnergySection: View {
    @State private var range = 0 // 0 = today, 1 = last 7 days

    private static var iconCache: [String: NSImage] = [:]

    var body: some View {
        let totals = AppEnergyLedger.shared.totals(daysBack: range == 0 ? 1 : 7)
        let rows = EnergyAttribution.shares(of: totals, limit: 6)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BATTERY USE BY APP")
                    .font(.caption2)
                    .fontWeight(.bold)
                    .foregroundColor(.secondary)
                Spacer()
                SegmentedControl(selection: $range, options: [(0, "Today"), (1, "7 Days")])
                    .frame(width: 130)
            }

            if rows.isEmpty {
                Text("Measured while running on battery. Nothing recorded for this period yet.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .depthSurface(cornerRadius: 10)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.key) { index, row in
                        energyRow(key: row.key, share: row.share)
                        if index < rows.count - 1 { SettingsBuildingBlocks.rowDivider() }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.05), lineWidth: 1))
            }
        }
    }

    private func energyRow(key: String, share: Double) -> some View {
        let isSystem = key == EnergyAttribution.systemKey
        let name = isSystem ? String(localized: "System & Background") : EnergyAttribution.displayName(forBundlePath: key)
        return HStack(spacing: 11) {
            Image(nsImage: Self.icon(for: key))
                .resizable()
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.subheadline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                GeometryReader { proxy in
                    Capsule().fill(Color.indigo.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.indigo).frame(width: max(3, proxy.size.width * share))
                        }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            Text(share.formatted(.percent.precision(.fractionLength(0))))
                .font(.subheadline.bold().monospacedDigit())
                .foregroundColor(.indigo)
                .frame(minWidth: 40, alignment: .trailing)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private static func icon(for key: String) -> NSImage {
        if let cached = iconCache[key] { return cached }
        let image = key == EnergyAttribution.systemKey
            ? NSWorkspace.shared.icon(for: .unixExecutable)
            : NSWorkspace.shared.icon(forFile: key)
        iconCache[key] = image
        return image
    }
}
#endif
