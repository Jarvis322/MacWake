import SwiftUI
import Combine

/// Shared settings-card visual building blocks, factored out so sections that don't need
/// `tracker` can live in their own View struct — that keeps them out of `MacWakeMenuView`'s
/// dependency graph, so its 1s wattage timer doesn't force them to redraw every tick.
enum SettingsBuildingBlocks {
    static func iconTile(_ icon: String, _ tint: Color) -> some View {
        DepthIcon(symbol: icon, tint: tint)
    }

    @ViewBuilder
    static func settingsCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 0) { content() }
            .depthSurface(cornerRadius: 12)
    }

    static func rowDivider() -> some View { Divider().padding(.leading, 49) }

    static func sectionLabel(_ title: String, icon: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            Text(LocalizedStringKey(title))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)
            Spacer()
        }
        .padding(.leading, 4)
    }
}

/// Pure-SwiftUI replacement for `.pickerStyle(.segmented)` inside the popover. The AppKit
/// bridged NSSegmentedControl re-measured its own frame on every SwiftUI update pass and
/// landed one pixel off for a single frame — visible as the selected segment constantly
/// trembling. A native view lays out deterministically, like the tab bar above.
struct SegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(Value, LocalizedStringKey)]
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.depthMotionEnabled) private var motionEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                Button {
                    withAnimation(motionEnabled && !reduceMotion ? DepthMotion.spring : nil) { selection = value }
                } label: {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .frame(maxWidth: .infinity)
                        .foregroundColor(selection == value ? .white : .primary)
                        .background {
                            if selection == value {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.accentColor.gradient)
                                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(LinearGradient(colors: [.white.opacity(0.45), .clear],
                                                                     startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
                                    .shadow(color: Color.accentColor.opacity(0.35), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

/// Standalone so macOS Energy Mode changes don't force this segmented control to redraw
/// every time `MacWakeMenuView`'s body recomputes (e.g. the 1s wattage timer) — that
/// redraw was visible as a constant flicker on the control.
struct EnergyModeSection: View {
    @ObservedObject private var chargeLimit = ChargeLimitManager.shared

    var body: some View {
        if chargeLimit.helperStatus == .ready {
            SettingsBuildingBlocks.sectionLabel("Energy Mode", icon: "leaf")
            SettingsBuildingBlocks.settingsCard {
                HStack(spacing: 11) {
                    SettingsBuildingBlocks.iconTile("leaf.fill", .green)
                    SegmentedControl(
                        selection: Binding(
                            get: { chargeLimit.energyMode },
                            set: { chargeLimit.setEnergyMode($0) }
                        ),
                        options: [(0, "Automatic"), (1, "Low Power")]
                            + (chargeLimit.highPowerSupported ? [(2, "High Power")] : [])
                    )
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .help("ENERGY_MODE_HELP")
            }
        }
    }
}

#if !APPSTORE
/// Standalone for the same reason as `EnergyModeSection` — this segmented duration picker
/// doesn't depend on `tracker`, so it shouldn't redraw on every wattage tick either.
struct CleaningModeSection: View {
    @ObservedObject private var cleaningMode = CleaningModeManager.shared
    @State private var cleaningDuration: Int = 30

    var body: some View {
        SettingsBuildingBlocks.sectionLabel("Cleaning Mode", icon: "hand.raised.slash")
        SettingsBuildingBlocks.settingsCard {
            HStack(spacing: 11) {
                SettingsBuildingBlocks.iconTile("hand.raised.slash.fill", .cyan)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lock keyboard & trackpad").font(.subheadline)
                    Text("So wiping the screen doesn't type or click anything.")
                        .font(.system(size: 10)).foregroundColor(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .help("CLEANING_MODE_HELP")

            SettingsBuildingBlocks.rowDivider()
            HStack {
                Text("Duration").font(.caption).foregroundColor(.secondary)
                Spacer()
                SegmentedControl(selection: $cleaningDuration,
                                 options: [(15, "15s"), (30, "30s"), (60, "60s"), (90, "90s")])
                    .frame(width: 180)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            SettingsBuildingBlocks.rowDivider()
            VStack(alignment: .leading, spacing: 6) {
                if !cleaningMode.hasAccessibilityPermission {
                    Text(String(localized: "Needs Accessibility permission — click Start, approve it in System Settings, then click Start again."))
                        .font(.system(size: 10)).foregroundColor(.secondary)
                }
                Button(action: { cleaningMode.start(durationSeconds: cleaningDuration) }) {
                    HStack { Image(systemName: "lock.fill"); Text("Start Cleaning Mode") }.frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.small).tint(.cyan)
                Text(String(localized: "Freezes ALL keyboard/trackpad input, including this app. Hold Escape for 1.5s to unlock early."))
                    .font(.system(size: 10)).foregroundColor(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }
}
#endif

struct MacWakeMenuView: View {
    @ObservedObject var tracker: BatteryTracker
    @ObservedObject private var chargeLimit = ChargeLimitManager.shared
    // Monitor tab (process sampling) and Cleaning Mode don't exist in the sandboxed
    // App Store build — their backing types are compiled out there.
    #if !APPSTORE
    @ObservedObject private var processMonitor = ProcessMonitor.shared
    @ObservedObject private var nowPlaying = NowPlayingManager.shared
    #endif
    @Environment(\.colorScheme) var colorScheme
    @State private var isLaunchAtLoginEnabled: Bool = LaunchAgentManager.isEnabled
    @State private var selectedTab: Int = 0
    @State private var focusedPart: MacPart?
    @AppStorage("macFinish") private var savedFinish: String = ""
    private var finish: MacFinish { MacChassisProfile.current.finish(saved: savedFinish) }
    @Namespace private var tabThumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isScrolledToBottom = false
    // Two-step confirms are drawn inline: a `confirmationDialog` presented from this
    // MenuBarExtra(.window) panel never takes clicks, because the panel doesn't become key.
    @State private var calibrationConfirming = false
    @State private var dischargeConfirming = false
    #if !APPSTORE
    @State private var isCLIInstalled = CLIInstaller.isInstalled
    #endif
    @State private var processSortMode: Int = 0 // 0 = CPU, 1 = RAM
    // Charging is hidden in the App Store build, so it can't be the default there —
    // the picker would open on a category with nothing behind it.
    @State private var settingsCategory: SettingsCategory = Distribution.isAppStore ? .display : .charging
    @StateObject private var fanDiagnosticsCopy = AsyncCopyController()
    @StateObject private var helperReloadCopy = AsyncCopyController()

    private func copyButtonLabel(_ state: AsyncCopyState, idleText: LocalizedStringKey,
                                 idleIcon: String = "doc.on.doc") -> some View {
        Group {
            switch state {
            case .idle:
                Label(idleText, systemImage: idleIcon)
            case .running:
                Label {
                    Text(idleText)
                } icon: {
                    ProgressView().controlSize(.mini)
                }
            case .copied:
                Label("Copied", systemImage: "checkmark")
            }
        }
        .font(.caption)
    }
    #if !APPSTORE
    // In-app language override relaunches the app via a /bin/sh helper (Process), which
    // the App Store sandbox forbids — so the whole selector is Developer-ID only.
    @State private var selectedAppLanguage = AppLanguagePreference.selectedLanguageIdentifier
    @State private var showLanguageRestartAlert = false
    @State private var showLanguageRestartError = false
    #endif
    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()
    @State private var timerActive = true
    @State private var secondsTick = 0
    
    private var greenColor: Color { .dynamicGreen(for: colorScheme) }
    private var orangeColor: Color { .dynamicOrange(for: colorScheme) }
    private var blueColor: Color { .dynamicBlue(for: colorScheme) }
    
    var body: some View {
        ZStack {
            VisualEffectView()
                .ignoresSafeArea()

            // Deep navy glass, always dark: the 3D scene's lighting is built for it.
            LinearGradient(colors: [Color(red: 0.09, green: 0.10, blue: 0.19), Color(red: 0.035, green: 0.04, blue: 0.09)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(0.94)
                .ignoresSafeArea()

            // Ambient light in the selected tab's hue, so switching tabs tints the panel.
            RadialGradient(colors: [tabHue.opacity(0.28), tabHue.opacity(0)],
                           center: .top, startRadius: 0, endRadius: 380)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            
            VStack(spacing: 11) {
                // Header (Always Visible)
                headerSection
                
                if let alert = tracker.slowChargingAlert {
                    slowChargingWarningCard(alert)
                }
                
                if tracker.highTempAlert {
                    smartProtectionWarningCard(
                        title: "High Battery Temperature",
                        message: String(format: String(localized: "TEMP_HIGH_BODY_FMT"), tracker.batteryTemperature),
                        icon: "thermometer.high",
                        color: .red
                    )
                } else if tracker.continuousACAlert {
                    smartProtectionWarningCard(
                        title: "Plugged In All Day",
                        message: String(localized: "Your Mac has been on AC power for 24 hours. Discharge the battery occasionally to protect battery health."),
                        icon: "powerplug",
                        color: .orange
                    )
                }
                
                if selectedTab != 4 {
                    sceneSection
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }

                // Tab Selection Bar
                tabSelectorBar
                
                Divider()
                
                // Conditional Tab Content
                GeometryReader { outer in
                    ZStack(alignment: .bottom) {
                        ScrollView(.vertical, showsIndicators: true) {
                            Group {
                                switch selectedTab {
                                case 0:
                                    dashboardTabContent
                                case 1:
                                    historyTabContent
                                case 2:
                                    hardwareTabContent
                                #if !APPSTORE
                                case 3:
                                    monitorTabContent
                                #endif
                                case 4:
                                    settingsTabContent
                                default:
                                    EmptyView()
                                }
                            }
                            .padding(.bottom, 18)   // breathing room above the fade hint
                            .background(GeometryReader { inner in
                                Color.clear.preference(
                                    key: ScrollBottomKey.self,
                                    value: inner.frame(in: .named("tabScroll")).maxY
                                )
                            })
                        }
                        .coordinateSpace(name: "tabScroll")
                        // A per-tab identity gives each tab its own scroll view, so switching
                        // opens at the top instead of keeping the previous tab's offset — and
                        // lets the outgoing tab cross-fade out while the new one rises in.
                        .id(selectedTab)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 10)),
                            removal: .opacity
                        ))

                        // Bottom fade + chevron: only while there's more to scroll.
                        if !isScrolledToBottom {
                            VStack(spacing: 0) {
                                LinearGradient(
                                    colors: [Color(nsColor: .windowBackgroundColor).opacity(0), Color(nsColor: .windowBackgroundColor).opacity(0.55)],
                                    startPoint: .top, endPoint: .bottom
                                )
                                .frame(height: 26)
                                Image(systemName: "chevron.compact.down")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.secondary.opacity(0.5))
                                    .frame(maxWidth: .infinity)
                                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
                            }
                            .allowsHitTesting(false)
                            .transition(.opacity)
                        }
                    }
                    .onPreferenceChange(ScrollBottomKey.self) { contentMaxY in
                        // contentMaxY = content's bottom edge in the viewport's coords.
                        // At/short of the bottom when it fits within the viewport height.
                        withAnimation(.easeInOut(duration: 0.15)) {
                            isScrolledToBottom = contentMaxY <= outer.size.height + 6
                        }
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                
                Divider()
                
                // Credits Link (Always Visible)
                creditsSection
            }
            .padding(14)
        }
        .frame(width: 360, height: 680)
        .ignoresSafeArea()
        .environment(\.depthMotionEnabled, tracker.enableAnimations)
        .animation(motionAllowed ? DepthMotion.spring : nil, value: tracker.highTempAlert)
        .animation(motionAllowed ? DepthMotion.spring : nil, value: tracker.continuousACAlert)
        .animation(motionAllowed ? DepthMotion.spring : nil, value: tracker.slowChargingAlert)
        .onAppear {
            tracker.updateDynamicWatts()
            isLaunchAtLoginEnabled = LaunchAgentManager.isEnabled
            chargeLimit.refreshStatus()
            #if !APPSTORE
            isCLIInstalled = CLIInstaller.isInstalled
            #endif
            timerActive = true
            #if !APPSTORE
            // .menuBarExtraStyle(.window) keeps this view (and selectedTab) alive across
            // popover open/close, so reopening parked on Monitor needs an explicit refresh —
            // onChange(of: selectedTab) only fires on an actual tab change.
            if selectedTab == 3 {
                secondsTick = 0
                processMonitor.refresh()
            }
            #endif
        }
        .onDisappear {
            timerActive = false
        }
        .onReceive(timer) { _ in
            guard timerActive else { return }
            tracker.updateDynamicWatts()
            #if !APPSTORE
            // Resampling processes costs ~1s (top -l 2 -s 1), so throttle it and only
            // run while the Monitor tab is actually visible.
            if selectedTab == 3 {
                secondsTick += 1
                if secondsTick % 6 == 0 {
                    processMonitor.refresh()
                }
            }
            #endif
        }
        .onChange(of: selectedTab) { _, newValue in
            #if !APPSTORE
            if newValue == 3 {
                secondsTick = 0
                processMonitor.refresh()
            }
            #endif
        }
        #if !APPSTORE
        .alert("Restart MacWake to apply language changes", isPresented: $showLanguageRestartAlert) {
            Button("Later", role: .cancel) {}
            Button("Restart Now") {
                if !AppLanguagePreference.restart() {
                    DispatchQueue.main.async { showLanguageRestartError = true }
                }
            }
        } message: {
            Text("MacWake needs to restart before the selected language appears.")
        }
        .alert("MacWake couldn't restart", isPresented: $showLanguageRestartError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Quit and reopen MacWake to apply the language change.")
        }
        #endif
    }

    // MARK: - Tab Selector Bar
    private var tabSelectorBar: some View {
        HStack(spacing: 6) {
            TabButton(title: "Session", icon: "chart.bar.fill", isSelected: selectedTab == 0, activeColor: .green, namespace: tabThumb) { selectTab(0) }
            TabButton(title: "History", icon: "clock.fill", isSelected: selectedTab == 1, activeColor: .orange, namespace: tabThumb) { selectTab(1) }
            TabButton(title: "Hardware", icon: "cpu", isSelected: selectedTab == 2, activeColor: .blue, namespace: tabThumb) { selectTab(2) }
            // The Monitor tab needs SMC fan access and `top` process visibility — both
            // unavailable inside the App Store sandbox, so the tab is dropped there.
            if !Distribution.isAppStore {
                TabButton(title: "Monitor", icon: "chart.line.uptrend.xyaxis", isSelected: selectedTab == 3, activeColor: .indigo, namespace: tabThumb) { selectTab(3) }
            }
            TabButton(title: "Settings", icon: "gearshape.fill", isSelected: selectedTab == 4, activeColor: .purple, namespace: tabThumb) { selectTab(4) }
        }
    }

    // MARK: - 3D Scene
    private var sceneReadings: MacSceneReadings {
        MacSceneReadings(
            level: tracker.currentBatteryLevel,
            plugged: tracker.isPluggedIn,
            charging: tracker.isPluggedIn && tracker.isCharging,
            cpuTemperature: tracker.cpuTemperature,
            ssdTemperature: tracker.ssdTemperature,
            hasFans: tracker.hasFans,
            fanRPM: tracker.currentFanSpeed
        )
    }

    private var sceneSection: some View {
        ZStack(alignment: .bottom) {
            MacInternalsView(
                readings: sceneReadings,
                selection: Binding(
                    get: { focusedPart },
                    set: { part in withAnimation(motionAllowed ? DepthMotion.spring : nil) { focusedPart = part } }
                ),
                active: timerActive,
                motion: motionAllowed,
                finish: finish
            )

            if let part = focusedPart {
                partDetail(part)
                    .padding(8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Text("SCENE_HINT")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
                    .padding(.bottom, 7)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .depthSurface(cornerRadius: 16)
    }

    private struct PartReading {
        let symbol: String
        let tint: Color
        let title: LocalizedStringKey
        let value: String
        let detail: String
    }

    private func reading(for part: MacPart) -> PartReading {
        func degrees(_ value: Double?) -> String { value.map { String(format: "%.0f°C", $0) } ?? "—" }
        switch part {
        case .battery:
            return PartReading(
                symbol: tracker.isCharging ? "battery.100.bolt" : "battery.75", tint: Color(nsColor: MacInternalsScene.levelColor(tracker.currentBatteryLevel)),
                title: "SCENE_PART_BATTERY", value: "\(tracker.currentBatteryLevel)%",
                detail: String(format: String(localized: "SCENE_BATTERY_DETAIL_FMT"), tracker.batteryHealth, tracker.batteryCycles, tracker.batteryTemperature))
        case .soc:
            return PartReading(
                symbol: "cpu", tint: Color(nsColor: MacInternalsScene.heatColor(tracker.cpuTemperature, warm: 65, hot: 85)),
                title: "SCENE_PART_SOC", value: degrees(tracker.cpuTemperature),
                detail: tracker.gpuTemperature.map { String(format: String(localized: "SCENE_GPU_FMT"), $0) } ?? String(localized: "SCENE_SOC_DETAIL"))
        case .ssd:
            return PartReading(
                symbol: "internaldrive.fill", tint: Color(nsColor: MacInternalsScene.heatColor(tracker.ssdTemperature, warm: 55, hot: 70)),
                title: "SCENE_PART_SSD", value: degrees(tracker.ssdTemperature),
                detail: String(localized: "SCENE_SSD_DETAIL"))
        case .port:
            let watts = tracker.dynamicWatts.map { String(format: "%.1f W", $0) } ?? tracker.powerAdapterWatts.map { "\($0) W" }
            return PartReading(
                symbol: "powerplug.fill", tint: tracker.isPluggedIn ? (tracker.isCharging ? .orange : .green) : .gray,
                title: "SCENE_PART_PORT",
                value: tracker.isPluggedIn ? (watts ?? String(localized: "Charging")) : String(localized: "SCENE_PORT_UNPLUGGED"),
                detail: tracker.magSafeCableFirmware.map { String(format: String(localized: "SCENE_CABLE_FW_FMT"), $0) }
                    ?? (tracker.isPluggedIn ? statusText : String(localized: "SCENE_PORT_DETAIL")))
        case .display:
            let profile = MacChassisProfile.current
            return PartReading(
                symbol: "laptopcomputer", tint: Color(nsColor: finish.color),
                title: LocalizedStringKey(profile.productName),
                value: profile.chip?.replacingOccurrences(of: "Apple ", with: "") ?? "",
                detail: String(localized: String.LocalizationValue(finish.nameKey)))
        case .fan:
            return PartReading(
                symbol: tracker.hasFans ? "fanblades.fill" : "square.stack.3d.down.forward.fill", tint: tracker.hasFans ? .cyan : .orange,
                title: tracker.hasFans ? "SCENE_PART_FAN" : "SCENE_PART_SPREADER",
                value: tracker.hasFans ? (tracker.currentFanSpeed.map { String(format: "%.0f RPM", $0) } ?? "—") : String(localized: "Fanless"),
                detail: String(localized: tracker.hasFans ? "SCENE_FAN_DETAIL" : "SCENE_SPREADER_DETAIL"))
        }
    }

    private func partDetail(_ part: MacPart) -> some View {
        let info = reading(for: part)
        return HStack(spacing: 10) {
            Button {
                withAnimation(motionAllowed ? DepthMotion.spring : nil) { focusedPart = nil }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.8))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.1)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("SCENE_BACK"))

            DepthIcon(symbol: info.symbol, tint: info.tint, size: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(info.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Group {
                    #if !APPSTORE
                    if part == .soc {
                        SoCActivityDetail(gpuTemperature: tracker.gpuTemperature)
                    } else {
                        Text(info.detail)
                    }
                    #else
                    Text(info.detail)
                    #endif
                }
                .font(.system(size: 9))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(2)
                if part == .display { finishSwatches }
            }
            Spacer(minLength: 4)
            Text(info.value)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [.white, info.tint], startPoint: .top, endPoint: .bottom))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .rollingDigits(info.value)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(LinearGradient(colors: [info.tint.opacity(0.6), .white.opacity(0.05)],
                                         startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
        .shadow(color: info.tint.opacity(0.3), radius: 8, y: 2)
        .accessibilityElement(children: .combine)
    }

    /// macOS doesn't record the enclosure colour, so the model's is picked here.
    private var finishSwatches: some View {
        HStack(spacing: 5) {
            ForEach(MacChassisProfile.current.finishes, id: \.self) { option in
                Button {
                    withAnimation(motionAllowed ? DepthMotion.spring : nil) { savedFinish = option.rawValue }
                } label: {
                    Circle()
                        .fill(Color(nsColor: option.color).gradient)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.white.opacity(option == finish ? 0.95 : 0.25),
                                                       lineWidth: option == finish ? 1.5 : 0.75))
                        .scaleEffect(option == finish ? 1.12 : 1)
                }
                .buttonStyle(.plain)
                .help(Text(LocalizedStringKey(option.nameKey)))
                .accessibilityLabel(Text(LocalizedStringKey(option.nameKey)))
                .accessibilityAddTraits(option == finish ? .isSelected : [])
            }
        }
        .padding(.top, 2)
    }

    private var tabHue: Color {
        switch selectedTab {
        case 0: return .green
        case 1: return .orange
        case 2: return .blue
        case 3: return .indigo
        default: return .purple
        }
    }

    private var motionAllowed: Bool { tracker.enableAnimations && !reduceMotion }

    private func selectTab(_ tab: Int) {
        withAnimation(motionAllowed ? DepthMotion.spring : nil) { selectedTab = tab }
    }

    // MARK: - Tab Contents
    private var dashboardTabContent: some View {
        VStack(spacing: 11) {
            if let session = tracker.currentSession {
                currentSessionSection(tracker.liveSession(session))
            } else {
                noActiveSessionSection
            }
        }
    }

    private var historyTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            if tracker.showScreenTimeGoals {
                screenTimeGoalsSection

                Divider()
            }

            weeklySummarySection
            
            Divider()
            
            historySection
        }
    }

    private var hardwareTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            batteryHealthSection

            if let firmware = tracker.magSafeCableFirmware {
                Divider()
                magSafeCableSection(firmware: firmware)
            }

            if tracker.cpuTemperature != nil || tracker.gpuTemperature != nil || tracker.ssdTemperature != nil {
                Divider()
                systemTemperaturesSection
            }

            Divider()

            batteryHealthDecaySection

            if !tracker.adapterHistory.isEmpty {
                Divider()
                adapterHistorySection
            }
        }
    }

    private func magSafeCableSection(firmware: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel("Cable", icon: "cable.connector")
            settingsCard {
                HStack(spacing: 11) {
                    iconTile("cable.connector", .blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("MAGSAFE_CABLE").font(.subheadline)
                        Text(String(format: String(localized: "MAGSAFE_CABLE_FIRMWARE_FMT"), firmware))
                            .font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
            }
        }
    }

    // MARK: - Monitor Tab (Fan + Top Processes)
    #if !APPSTORE
    private var monitorTabContent: some View {
        VStack(alignment: .leading, spacing: 11) {
            fanStatusSection

            if chargeLimit.helperStatus == .ready && tracker.hasFans {
                Divider()
                fanControlSection
            } else if tracker.hasFans {
                Divider()
                fanControlUnavailableHint
            }

            Divider()

            SoCActivitySection(gpuTemperature: tracker.gpuTemperature)

            Divider()

            topProcessesSection

            Divider()

            AppEnergySection()
        }
    }

    private var topProcessesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("TOP APPS")
                    .font(.caption2)
                    .fontWeight(.bold)
                    .foregroundColor(.secondary)
                Spacer()
                SegmentedControl(selection: $processSortMode, options: [(0, "CPU"), (1, "RAM")])
                    .frame(width: 110)
            }

            let usages = processSortMode == 0 ? processMonitor.topByCPU : processMonitor.topByMemory

            if usages.isEmpty {
                HStack(spacing: 8) {
                    if processMonitor.isLoading {
                        ProgressView().controlSize(.small)
                    }
                    Text(processMonitor.isLoading ? "Sampling…" : "Open this tab to sample running apps.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .depthSurface(cornerRadius: 10)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(usages.enumerated()), id: \.element.id) { index, usage in
                        processRow(usage, mode: processSortMode)
                        if index < usages.count - 1 {
                            rowDivider()
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.05), lineWidth: 1))
            }
        }
    }

    private func processRow(_ usage: ProcessUsage, mode: Int) -> some View {
        HStack(spacing: 11) {
            Image(nsImage: usage.icon)
                .resizable()
                .frame(width: 22, height: 22)
            Text(usage.name)
                .font(.subheadline)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Text(mode == 0 ? String(format: "%.0f%%", usage.cpuPercent) : String(format: "%.0f MB", usage.memoryMB))
                .font(.subheadline.bold().monospacedDigit())
                .foregroundColor(.indigo)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private var fanControlUnavailableHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .foregroundColor(.secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Manual Fan Speed")
                    .font(.subheadline).fontWeight(.semibold)
                Text("Enable Advanced Controls in Settings to set a custom fan target.")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .depthSurface(cornerRadius: 10)
    }
    #endif

    // MARK: - Modern settings building blocks

    private func iconTile(_ icon: String, _ tint: Color) -> some View {
        SettingsBuildingBlocks.iconTile(icon, tint)
    }

    @ViewBuilder
    private func settingsCard<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        SettingsBuildingBlocks.settingsCard(content)
    }

    private func rowDivider() -> some View { SettingsBuildingBlocks.rowDivider() }

    private func toggleRow(_ icon: String, _ tint: Color, _ title: String, _ binding: Binding<Bool>, subtitle: String? = nil, help: String? = nil) -> some View {
        HStack(spacing: 11) {
            iconTile(icon, tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title)).font(.subheadline)
                if let subtitle {
                    Text(LocalizedStringKey(subtitle))
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: binding).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, subtitle == nil ? 8 : 9)
        .help(help.map { LocalizedStringKey($0) } ?? (subtitle.map { LocalizedStringKey($0) } ?? ""))
    }

    private func actionRow(_ icon: String, _ tint: Color, _ title: String, destructive: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                iconTile(icon, tint)
                Text(LocalizedStringKey(title)).font(.subheadline).foregroundColor(destructive ? .red : .primary)
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary.opacity(0.4))
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func sectionLabel(_ title: String, icon: String? = nil) -> some View {
        SettingsBuildingBlocks.sectionLabel(title, icon: icon)
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(get: { isLaunchAtLoginEnabled },
                set: { v in isLaunchAtLoginEnabled = v; LaunchAgentManager.setEnabled(v) })
    }

    #if !APPSTORE
    private var appLanguageBinding: Binding<String?> {
        Binding(
            get: { selectedAppLanguage },
            set: { identifier in
                guard identifier != selectedAppLanguage else { return }
                selectedAppLanguage = identifier
                AppLanguagePreference.select(identifier)
                showLanguageRestartAlert = true
            }
        )
    }

    private var languageRow: some View {
        HStack(spacing: 11) {
            iconTile("globe", .cyan)
            Text("Language").font(.subheadline)
            Spacer()
            Picker("", selection: appLanguageBinding) {
                Text("Follow System").tag(nil as String?)
                ForEach(AppLanguagePreference.supportedLanguages) { language in
                    Text(language.displayName).tag(Optional(language.id))
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
    #endif

    /// Settings pages, grouped by WHAT a setting controls. Every setting lives on exactly
    /// one page: the previous layout had a "Quick" grid that repeated toggles which also
    /// appeared under a category, while Dynamic Island and widget switches existed ONLY in
    /// that grid — two mental models for the same thing, and options with no findable home.
    enum SettingsCategory: Int, CaseIterable, Identifiable {
        case charging, display, alerts, general, more
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .charging: return "Charging"
            case .display: return "Display"
            case .alerts: return "Alerts"
            case .general: return "General"
            case .more: return "More"
            }
        }
        var icon: String {
            switch self {
            case .charging: return "bolt.fill"
            case .display: return "macwindow"
            case .alerts: return "bell.fill"
            case .general: return "gearshape.fill"
            case .more: return "ellipsis.circle.fill"
            }
        }
    }

    private var visibleSettingsCategories: [SettingsCategory] {
        // Charge control needs the privileged helper, which the App Store build omits.
        SettingsCategory.allCases.filter { $0 != .charging || !Distribution.isAppStore }
    }

    private var settingsTabContent: some View {
        VStack(spacing: 14) {
            settingsCategoryBar
            settingsCategoryBody
        }
    }

    private var settingsCategoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(visibleSettingsCategories) { cat in
                    let on = settingsCategory == cat
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) { settingsCategory = cat }
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: cat.icon).font(.system(size: 15, weight: .semibold))
                            Text(LocalizedStringKey(cat.title)).font(.system(size: 9.5, weight: .semibold)).lineLimit(1)
                        }
                        .frame(width: 64, height: 54)
                        .foregroundColor(on ? greenColor : .secondary)
                        .background(RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(on ? greenColor.opacity(0.14) : Color.primary.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(on ? greenColor.opacity(0.4) : Color.clear, lineWidth: 1))
                        .shadow(color: on ? greenColor.opacity(0.3) : .clear, radius: 8, y: 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            // Fixed-width tabs left the row hugging the scroll view's leading edge and
            // clipping the last tab whenever the row's own width came in under the card's —
            // reported as the row drifting right with "Diğer" cut off. Stretching to the
            // scroll view's own width and letting the frame's default center alignment take
            // over centers the row when it fits, while still scrolling normally at larger
            // Dynamic Type sizes where the tabs genuinely don't fit.
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 2).padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var settingsCategoryBody: some View {
        switch settingsCategory {

        // ⚡ Everything that decides how the battery charges.
        case .charging:
            #if !APPSTORE
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 7) { chargeLimitSection }
                VStack(alignment: .leading, spacing: 7) { dischargeSection }
                VStack(alignment: .leading, spacing: 7) { EnergyModeSection() }
                if let firmware = tracker.magSafeCableFirmware {
                    magSafeCableSection(firmware: firmware)
                }
            }
            #else
            EmptyView()
            #endif

        // 🖥 Every surface MacWake draws itself on.
        case .display:
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 7) { menuBarSection }

                settingsSection("Dynamic Island", icon: "oval.portrait.tophalf.filled") {
                    toggleRow("oval.portrait.tophalf.filled", .indigo, "Dynamic Island Overlay", $tracker.enableDynamicIsland, subtitle: "DYNAMIC_ISLAND_HELP")
                    if tracker.enableDynamicIsland {
                        rowDivider()
                        toggleRow("display", .gray, "Hide on External Display", $tracker.hideIslandOnExternalDisplay, subtitle: "ISLAND_HIDE_EXTERNAL_HELP")
                        rowDivider()
                        toggleRow("hand.tap", .pink, "Dynamic Island Haptics", $tracker.enableDynamicIslandHaptics, subtitle: "HAPTICS_HELP")
                        rowDivider()
                        toggleRow("tray.and.arrow.down", .teal, "Dynamic Island Shelf", $tracker.enableNotchShelf, subtitle: "NOTCH_SHELF_HELP")
                        #if !APPSTORE
                        rowDivider()
                        toggleRow("music.note", .pink, "Now Playing", $nowPlaying.isEnabled, subtitle: "NOW_PLAYING_HELP")
                        #endif
                    }
                }

                settingsSection("Desktop Widget", icon: "rectangle.on.rectangle") {
                    toggleRow("rectangle.on.rectangle", .blue, "Show Desktop Widget", $tracker.showWidget, subtitle: "WIDGET_HELP")
                    if tracker.showWidget {
                        rowDivider()
                        toggleRow("lock.fill", .gray, "Lock Widget Position", $tracker.isWidgetLocked, subtitle: "WIDGET_LOCK_HELP")
                    }
                }
            }

        // 🔔 Permission plus the alerts it drives, in one place.
        case .alerts:
            settingsSection("Notifications", icon: "bell.fill") {
                notificationPermissionRow
                    .padding(.horizontal, 12).padding(.vertical, 9)
                rowDivider()
                toggleRow("battery.25percent", .orange, "Low Battery Alert", $tracker.lowBatteryAlertEnabled, subtitle: "LOW_BATTERY_HELP")
                if tracker.lowBatteryAlertEnabled {
                    rowDivider()
                    sliderBlock {
                        HStack {
                            Text("Warn at").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text("\(tracker.lowBatteryThreshold)%").font(.caption.bold()).foregroundColor(.orange)
                        }
                        Slider(value: Binding(get: { Double(tracker.lowBatteryThreshold) }, set: { tracker.lowBatteryThreshold = Int($0) }), in: 5...50, step: 5).tint(.orange)
                    }
                }
            }

        // ⚙️ How the app itself behaves, plus the extra tools.
        case .general:
            VStack(spacing: 16) {
                settingsSection("General", icon: "gearshape.fill") {
                    #if !APPSTORE
                    languageRow
                    rowDivider()
                    #endif
                    toggleRow("power", .green, "Launch at Login", launchAtLoginBinding, subtitle: "LAUNCH_AT_LOGIN_HELP")
                    rowDivider()
                    toggleRow("sparkles", .purple, "Enable Animations", $tracker.enableAnimations, subtitle: "ANIMATIONS_HELP")
                }
                settingsSection("SCREEN_GOALS_TITLE", icon: "target") {
                    toggleRow("target", .green, "SCREEN_GOALS_SHOW", $tracker.showScreenTimeGoals, subtitle: "SCREEN_GOALS_HELP")
                    if tracker.showScreenTimeGoals {
                        ForEach(ScreenTimeGoal.allCases) { goal in
                            rowDivider()
                            goalStepperRow(goal)
                        }
                    }
                }
                #if !APPSTORE
                VStack(alignment: .leading, spacing: 7) { cliSection }
                VStack(alignment: .leading, spacing: 7) { CleaningModeSection() }
                #endif
            }

        case .more:
            settingsSection("Actions", icon: "ellipsis.circle.fill") {
                actionRow("sparkles", .pink, "Welcome Tour") { OnboardingManager.shared.show() }
                rowDivider()
                actionRow("arrow.clockwise", .orange, "Reset Session") { tracker.resetCurrentSession() }
                rowDivider()
                actionRow("square.and.arrow.up", .teal, "Export Battery Data (CSV)") { tracker.exportDataAsCSV() }
                if !Distribution.isAppStore {
                    rowDivider()
                    actionRow("arrow.down.circle.fill", .blue, "Check for Updates") { AppDelegate.shared?.checkForUpdates() }
                }
                rowDivider()
                actionRow("power", .red, "Quit MacWake", destructive: true) { NSApplication.shared.terminate(nil) }
            }
        }
    }


    /// A titled settings group: an icon + uppercase label tightly coupled to its card.
    @ViewBuilder
    private func settingsSection<C: View>(_ title: String, icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            sectionLabel(title, icon: icon)
            settingsCard(content)
        }
    }

    // Robust slider bounds: use the helper's reported min/max when valid, otherwise
    // fall back to a sensible range (some Macs don't expose F0Mn/F0Mx).
    private var fanSliderMin: Double { Double(max(0, chargeLimit.fanMinRPM)) }
    private var fanSliderMax: Double {
        let reported = chargeLimit.fanMaxRPM
        let computed: Double
        if reported > chargeLimit.fanMinRPM + 200 {
            computed = Double(reported)
        } else {
            let observed = Int(tracker.currentFanSpeed ?? 0)
            computed = Double(max(6500, observed + 1500))
        }
        // Guard against a garbage/uninitialized SMC min reading exceeding the computed
        // max — Slider(in:) requires a non-reversed range or it crashes.
        return max(computed, fanSliderMin + 100)
    }

    @ViewBuilder
    private var menuBarSection: some View {
        HStack {
            sectionLabel("Menu Bar", icon: "menubar.rectangle")
            // Live preview of what the menu-bar item will show.
            HStack(spacing: 3) {
                if !tracker.menuBarItemVisible {
                    Text("MENUBAR_HIDDEN").italic()
                } else {
                    if tracker.showsMenuBarIcon {
                        Image(systemName: tracker.effectiveMenuBarIcon)
                    }
                    if !tracker.menuBarText.isEmpty {
                        Text(tracker.menuBarText)
                    }
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundColor(.secondary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
            .padding(.trailing, 4)
        }

        settingsCard {
            toggleRow("app.badge", .blue, "Icon", $tracker.showMenuBarIcon)
            rowDivider()
            toggleRow("percent", .green, "Battery %", $tracker.showMenuBarPercent)
            rowDivider()
            toggleRow("bolt.fill", .orange, "Power / Time", $tracker.showMenuBarPower, help: "MENUBAR_POWER_HELP")
            rowDivider()
            toggleRow("hourglass", .purple, "Time Remaining", $tracker.showMenuBarTimeRemaining)
            rowDivider()
            toggleRow("thermometer.medium", .red, "Temperature", $tracker.showMenuBarTemp)
            rowDivider()
            toggleRow("arrow.left.and.right.righttriangle.left.righttriangle.right", .indigo,
                      "Compact", $tracker.menuBarCompact, subtitle: "MENUBAR_COMPACT_SUB")
        }

        // Reassure the user that switching everything off doesn't lock them out —
        // and tell them how to get back in before they go looking for the icon.
        if !tracker.menuBarItemVisible {
            Text("MENUBAR_HIDDEN_NOTE")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    #if !APPSTORE
    @ViewBuilder
    private var cliSection: some View {
        sectionLabel("Command Line Tool", icon: "terminal")
        settingsCard {
            HStack(spacing: 11) {
                iconTile("terminal.fill", isCLIInstalled ? .green : .gray)
                VStack(alignment: .leading, spacing: 1) {
                    Text("macwake").font(.system(size: 14, weight: .semibold, design: .monospaced))
                    Text(isCLIInstalled
                         ? "status · charging · adapter · energy · fan"
                         : String(localized: "Control charging from Terminal."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
                Spacer()
                if isCLIInstalled {
                    Button(action: {
                        if CLIInstaller.uninstall() { isCLIInstalled = CLIInstaller.isInstalled }
                    }) { Text("Remove") }
                    .buttonStyle(.bordered).controlSize(.small)
                } else {
                    Button(action: {
                        if CLIInstaller.install() { isCLIInstalled = CLIInstaller.isInstalled }
                    }) { Text("Install") }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
    }
    #endif

    private var calibrationPhaseText: String {
        switch chargeLimit.calibrationPhase {
        case .discharge: return String(localized: "Calibrating — discharging to 15%…")
        case .charge:    return String(localized: "Calibrating — charging to 100%…")
        case .hold:      return String(localized: "Calibrating — holding at 100%…")
        }
    }

    /// Manual discharge. The charge limit can only stop charging, so a Mac left plugged in
    /// at a high level has no way down without unplugging — this drains it to a target.
    @ViewBuilder
    private var dischargeSection: some View {
        if chargeLimit.helperStatus == .ready {
            sectionLabel("Discharge", icon: "battery.25percent")
            settingsCard {
                if chargeLimit.dischargeActive {
                    HStack(spacing: 11) {
                        iconTile("bolt.slash.fill", .orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Discharging").font(.subheadline)
                            Text(String(format: String(localized: "DISCHARGE_PROGRESS_FMT"),
                                        tracker.currentBatteryLevel, chargeLimit.dischargeTarget))
                                .font(.system(size: 11)).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button("Stop") { chargeLimit.cancelDischarge() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                } else {
                    HStack(spacing: 11) {
                        iconTile("battery.25percent", .orange)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Discharge to").font(.subheadline)
                            Text("DISCHARGE_HELP")
                                .font(.system(size: 11)).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Button {
                            dischargeConfirming = true
                        } label: {
                            Text("\(chargeLimit.dischargeTarget)%").monospacedDigit()
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small).tint(.orange)
                        .disabled(tracker.currentBatteryLevel <= chargeLimit.dischargeTarget || dischargeConfirming)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    // Draining the battery on purpose is consequential enough to ask first (#6).
                    if dischargeConfirming {
                        rowDivider()
                        sliderBlock {
                            Text(String(format: String(localized: "DISCHARGE_CONFIRM_FMT"), chargeLimit.dischargeTarget))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: 8) {
                                Button {
                                    dischargeConfirming = false
                                    chargeLimit.startDischarge()
                                } label: { Text("Start Discharging").frame(maxWidth: .infinity) }
                                    .buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                                Button { dischargeConfirming = false } label: { Text("Cancel").frame(maxWidth: .infinity) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                    rowDivider()
                    sliderBlock {
                        Slider(value: Binding(get: { Double(chargeLimit.dischargeTarget) },
                                              set: { chargeLimit.dischargeTarget = Int($0) }),
                               in: 20...95, step: 5).tint(.orange)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var fanControlSection: some View {
        // Show whenever the Mac actually has fans (app-side detection, like the Hardware
        // tab) and the privileged helper is available to apply the change.
        if chargeLimit.helperStatus == .ready && tracker.hasFans {
            HStack {
                sectionLabel("Manual Fan Speed")
                Text("BETA")
                    .font(.system(size: 8, weight: .bold))
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Color.orange.opacity(0.2))
                    .foregroundColor(.orange)
                    .cornerRadius(3)
                    .padding(.trailing, 4)
            }
            settingsCard {
                quietFanRows
                rowDivider()
                HStack(spacing: 11) {
                    iconTile("fanblades.fill", .cyan)
                    Text("Manual Fan Speed").font(.subheadline)
                    Spacer()
                    Toggle("", isOn: $chargeLimit.fanControlEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .help("FAN_CONTROL_HELP")

                if chargeLimit.fanControlUnsupported {
                    rowDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundColor(.orange)
                        Text("FAN_UNSUPPORTED_NOTE")
                            .font(.system(size: 11)).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }

                if chargeLimit.fanControlEngaging {
                    rowDivider()
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("FAN_ENGAGING_NOTE")
                            .font(.system(size: 11)).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }

                if chargeLimit.fanControlEnabled {
                    rowDivider()
                    // Clamp once and reuse it for both the label and the slider's position,
                    // so they can never show two different numbers when a saved target
                    // falls outside the freshly recomputed slider bounds.
                    let clampedTarget = min(max(chargeLimit.fanTargetRPM, Int(fanSliderMin)), Int(fanSliderMax))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Target").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text(String(format: String(localized: "RPM_FMT"), clampedTarget))
                                .font(.caption.bold()).foregroundColor(.cyan)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(clampedTarget) },
                                set: { chargeLimit.fanTargetRPM = Int($0) }
                            ),
                            in: fanSliderMin...fanSliderMax,
                            step: 100
                        )
                        Text(String(localized: "FAN_SAFETY_NOTE"))
                            .font(.system(size: 10)).foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }

                // Manual fan is BETA and hardware-dependent; these give a tester (or me)
                // the daemon's own account of what happened, without needing Console.
                rowDivider()
                HStack(spacing: 8) {
                    Button {
                        Task {
                            await fanDiagnosticsCopy.run {
                                await chargeLimit.copyFanDiagnostics()
                            } onSuccess: { report in
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(report, forType: .string)
                            }
                        }
                    } label: {
                        copyButtonLabel(fanDiagnosticsCopy.state, idleText: "Copy Diagnostics")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(fanDiagnosticsCopy.state == .running)

                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
    }

    @ViewBuilder
    private var quietFanRows: some View {
        HStack(spacing: 11) {
            iconTile("wind", .teal)
            VStack(alignment: .leading, spacing: 1) {
                Text("Quiet Fan").font(.subheadline)
                if chargeLimit.quietFanEnabled {
                    Text(chargeLimit.quietFanHolding
                         ? String(localized: "Holding the fan at its minimum.")
                         : String(localized: "macOS is in control right now."))
                        .font(.system(size: 9))
                        .foregroundColor(chargeLimit.quietFanHolding ? .teal : .secondary)
                }
            }
            Spacer()
            Toggle("Quiet Fan", isOn: $chargeLimit.quietFanEnabled)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .help("QUIET_FAN_HELP")

        if chargeLimit.quietFanEnabled {
            rowDivider()
            sliderBlock {
                HStack {
                    Text("Let the fan speed up above").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Text(Measurement(value: Double(chargeLimit.quietFanThreshold), unit: UnitTemperature.celsius)
                        .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0)))))
                        .font(.caption.bold()).foregroundColor(.teal)
                }
                Slider(value: Binding(
                    get: { Double(chargeLimit.quietFanThreshold) },
                    set: { chargeLimit.quietFanThreshold = Int($0) }
                ), in: 60...85, step: 1)
                .accessibilityLabel(Text("Let the fan speed up above"))
            }
        }
    }

    private func sliderBlock<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private var chargeLimitSection: some View {
        switch chargeLimit.helperStatus {
        case .ready:
            sectionLabel("Charge Limit", icon: "bolt.badge.checkmark")
            settingsCard {
                HStack(spacing: 11) {
                    iconTile("bolt.badge.automatic", .green)
                    Text("Limit Charging").font(.subheadline)
                    Spacer()
                    Toggle("", isOn: $chargeLimit.isEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .help("CL_HELP")

                // Makes the handoff visible rather than leaving the user to infer it from a
                // toggle that looks on but a battery that isn't behaving like it. The
                // configured limit is preserved and restated here on purpose — yielding
                // means MacWake stepped back from enforcing it this moment, not that the
                // setting or the user's authorization was cleared.
                if case .yielded(let externalPercent, let macWakeLimit) = chargeLimitSource {
                    rowDivider()
                    sliderBlock {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9)).foregroundColor(.blue)
                            Text(isConfirmingYieldedResume
                                 ? String(format: String(localized: "CL_YIELDED_CONFIRMING_FMT"), externalPercent, macWakeLimit)
                                 : String(format: String(localized: "CL_YIELDED_FMT"), externalPercent, macWakeLimit))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                // Configured but declined the only mechanism this hardware has to enforce
                // it — say so plainly rather than leave a toggle that looks on above a
                // battery that never moves.
                if case .notAuthorized(let macWakeLimit) = chargeLimitSource {
                    rowDivider()
                    sliderBlock {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "pause.circle").font(.system(size: 9)).foregroundColor(.secondary)
                            Text(String(format: String(localized: "CL_NOT_AUTHORIZED_FMT"), macWakeLimit))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                if chargeLimit.isEnabled {
                    rowDivider()
                    sliderBlock {
                        HStack {
                            Text("Stop at").font(.caption).foregroundColor(.secondary)
                            Spacer()
                            Text("\(chargeLimit.limit)%").font(.caption.bold()).foregroundColor(.green)
                        }
                        Slider(value: Binding(get: { Double(chargeLimit.limit) }, set: { chargeLimit.limit = Int($0) }), in: 50...95, step: 5).tint(.green)
                        // One-tap presets for the common limits.
                        HStack(spacing: 6) {
                            ForEach([60, 70, 80, 90], id: \.self) { preset in
                                Button(action: { chargeLimit.limit = preset }) {
                                    Text("\(preset)%")
                                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 4)
                                        .background(chargeLimit.limit == preset ? Color.green : Color.primary.opacity(0.07))
                                        .foregroundColor(chargeLimit.limit == preset ? .white : .primary)
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                        Text(String(format: String(localized: "CL_HOLD_FMT"), chargeLimit.limit))
                            .font(.system(size: 10)).foregroundColor(.secondary)
                        // Two mechanisms feel very different, so name the one this Mac uses:
                        // inhibiting charge keeps it on adapter power, whereas cutting
                        // adapter input means the battery really drains down to the limit.
                        if chargeLimit.firmwareLimitSupported == true {
                            HStack(spacing: 8) {
                                Toggle(isOn: $chargeLimit.useFirmwareLimit) {
                                    Text("CL_USE_FIRMWARE").font(.system(size: 10))
                                }
                                .toggleStyle(.switch).controlSize(.mini)
                            }
                            .padding(.top, 4)
                            Text(String(localized: chargeLimit.firmwareLimitFailed ? "CL_FIRMWARE_FAILED" : "CL_USE_FIRMWARE_NOTE"))
                                .font(.system(size: 10))
                                .foregroundColor(chargeLimit.firmwareLimitFailed ? .orange : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let cutsAdapter = chargeLimit.holdCutsAdapterNow {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: cutsAdapter ? "battery.50" : "powerplug.fill")
                                    .font(.system(size: 9))
                                    .foregroundColor(cutsAdapter ? .orange : .green)
                                Text(String(localized: cutsAdapter ? "CL_HOLD_DISCHARGES"
                                            : (chargeLimit.firmwareLimitActive ? "CL_HOLD_FIRMWARE" : "CL_HOLD_ON_POWER")))
                                    .font(.system(size: 10)).foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.top, 2)

                            // Only this hardware needs the question asked at all — a clean
                            // inhibit key never discharges to hold, so there's nothing here
                            // to authorize on M1–M3. Persistent rather than one-shot, and
                            // separate from Limit Charging itself, per the product direction
                            // in #17: declining it must not silently disable the limit or
                            // leave the UI claiming it's enforced.
                            if cutsAdapter {
                                HStack(spacing: 8) {
                                    Toggle(isOn: $chargeLimit.allowActiveDischarge) {
                                        Text("CL_ALLOW_DISCHARGE").font(.system(size: 10))
                                    }
                                    .toggleStyle(.switch).controlSize(.mini)
                                }
                                .padding(.top, 4)

                                HStack(spacing: 8) {
                                    Toggle(isOn: $chargeLimit.allowCutInClamshell) {
                                        Text("CL_ALLOW_CLAMSHELL_CUT").font(.system(size: 10))
                                    }
                                    .toggleStyle(.switch).controlSize(.mini)
                                }
                                if chargeLimit.clamshellHoldSuppressed {
                                    HStack(alignment: .top, spacing: 5) {
                                        Image(systemName: "display")
                                            .font(.system(size: 9)).foregroundColor(.orange)
                                        Text("CL_CLAMSHELL_SUPPRESSED")
                                            .font(.system(size: 10)).foregroundColor(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }

                                // Upgraded users had this switch turned on for them without
                                // asking, so say so once — never shown on a fresh install,
                                // which defaulted off and has nothing to disclose.
                                if chargeLimit.showMigrationNotice {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("CL_MIGRATION_NOTICE")
                                            .font(.system(size: 10)).foregroundColor(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Button("CL_MIGRATION_DISMISS") { chargeLimit.dismissMigrationNotice() }
                                            .font(.system(size: 10)).buttonStyle(.link)
                                    }
                                    .padding(.top, 4)
                                }
                            }
                        }
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundColor(.orange)
                            Text(String(localized: "CL_OPT_WARNING")).font(.system(size: 10)).foregroundColor(.secondary)
                        }
                        .padding(.top, 2)
                    }

                    rowDivider()
                    // One-shot full charge (e.g. before travel) — limit resumes at 100%.
                    sliderBlock {
                        if chargeLimit.topUpActive {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(String(format: String(localized: "TOPUP_ACTIVE_FMT"), tracker.currentBatteryLevel))
                                    .font(.system(size: 10)).foregroundColor(.orange)
                                Spacer()
                            }
                            Button(action: { chargeLimit.topUp(false) }) { Text("Cancel").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered).controlSize(.small)
                        } else {
                            Button(action: { chargeLimit.topUp(true) }) {
                                HStack { Image(systemName: "battery.100.bolt"); Text("Charge to 100% Once") }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .help("TOPUP_HELP")
                        }
                    }

                    rowDivider()
                    HStack(spacing: 11) {
                        iconTile("alarm.fill", .mint)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Full Charge by Schedule").font(.subheadline)
                            if chargeLimit.scheduledChargeActive {
                                Text(String(localized: "Charging for your scheduled time…"))
                                    .font(.system(size: 9)).foregroundColor(.mint)
                            }
                        }
                        Spacer()
                        if chargeLimit.scheduledChargeEnabled {
                            DatePicker("", selection: Binding(
                                get: {
                                    Calendar.current.date(bySettingHour: chargeLimit.scheduledChargeMinutes / 60,
                                                          minute: chargeLimit.scheduledChargeMinutes % 60,
                                                          second: 0, of: Date()) ?? Date()
                                },
                                set: { newDate in
                                    let c = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                                    chargeLimit.scheduledChargeMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                                }
                            ), displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                        }
                        Toggle("", isOn: $chargeLimit.scheduledChargeEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .help("SCHEDULE_HELP")

                    if chargeLimit.scheduledChargeEnabled {
                        rowDivider()
                        HStack(spacing: 11) {
                            iconTile("figure.walk.departure", .mint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Learn My Routine").font(.subheadline)
                                if chargeLimit.scheduledChargeLearns {
                                    Text(scheduledTargetDescription)
                                        .font(.system(size: 9)).foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            Toggle("Learn My Routine", isOn: $chargeLimit.scheduledChargeLearns)
                                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .help("LEARN_ROUTINE_HELP")
                    }

                    rowDivider()
                    HStack(spacing: 11) {
                        iconTile("thermometer.sun.fill", .red)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Heat Guard").font(.subheadline)
                            if chargeLimit.heatGuardPaused {
                                Text(String(localized: "Paused — battery is hot, charging will resume when it cools."))
                                    .font(.system(size: 9)).foregroundColor(.orange)
                            }
                        }
                        Spacer()
                        Toggle("", isOn: $chargeLimit.heatGuardEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .help("HEATGUARD_HELP")

                    rowDivider()
                    HStack(spacing: 11) {
                        iconTile("sailboat.fill", .blue)
                        Text("Sailing Mode").font(.subheadline)
                        Spacer()
                        Toggle("", isOn: $chargeLimit.sailingEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .help("SAILING_HELP")
                    if chargeLimit.sailingEnabled {
                        sliderBlock {
                            HStack {
                                Text("Recharge at").font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Text("\(chargeLimit.sailingLower)%").font(.caption.bold()).foregroundColor(.blue)
                            }
                            Slider(value: Binding(get: { Double(chargeLimit.sailingLower) }, set: { chargeLimit.sailingLower = Int($0) }), in: 40...Double(max(45, chargeLimit.limit - 5)), step: 5).tint(.blue)
                            Text(String(format: String(localized: "SAILING_DESC_FMT"), chargeLimit.sailingLower, chargeLimit.limit))
                                .font(.system(size: 10)).foregroundColor(.secondary)
                        }
                    }

                    rowDivider()
                    sliderBlock {
                        HStack(spacing: 11) {
                            iconTile("gauge.with.needle", .purple)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Battery Calibration").font(.subheadline)
                                Text(String(localized: "CALIBRATION_HELP"))
                                    .font(.system(size: 10)).foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if chargeLimit.calibrationActive {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(calibrationPhaseText).font(.system(size: 10)).foregroundColor(.purple)
                                Spacer()
                            }
                            Button(action: { chargeLimit.cancelCalibration() }) { Text("Cancel").frame(maxWidth: .infinity) }
                                .buttonStyle(.bordered).controlSize(.small)
                        } else if calibrationConfirming {
                            HStack(spacing: 8) {
                                Button {
                                    calibrationConfirming = false
                                    chargeLimit.calibrateNow(batteryLevel: tracker.currentBatteryLevel)
                                } label: { Text("Calibrate Now").frame(maxWidth: .infinity) }
                                    .buttonStyle(.borderedProminent).tint(.purple).controlSize(.small)
                                Button { calibrationConfirming = false } label: { Text("Cancel").frame(maxWidth: .infinity) }
                                    .buttonStyle(.bordered).controlSize(.small)
                            }
                        } else {
                            // Calibration drains through the adapter cut, so it only makes sense
                            // on the charger — started on battery it would sit idle until the
                            // eight-hour timeout, silently.
                            let onCharger = tracker.isPluggedIn || chargeLimit.isHoldingChargeOff
                            Button(action: { calibrationConfirming = true }) {
                                HStack { Image(systemName: "gauge.with.needle"); Text("Calibrate Now") }.frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(!onCharger)
                            if !onCharger {
                                Text("CALIBRATION_NEEDS_CHARGER")
                                    .font(.system(size: 10)).foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                // The only control that can repair a stale daemon used to live in the fan
                // diagnostics block, so it was invisible on every fanless Mac — exactly the
                // machines that still need it. It belongs with the helper it repairs.
                rowDivider()
                HStack(spacing: 11) {
                    iconTile("gearshape.arrow.trianglehead.2.clockwise.rotate.90", .gray)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Background Helper").font(.subheadline)
                        Text(helperVersionLine)
                            .font(.system(size: 10)).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button {
                        // Each step and its error, on the clipboard: this report was being
                        // discarded, leaving no way to see why a reload did nothing.
                        Task {
                            await helperReloadCopy.run {
                                await chargeLimit.forceReloadHelper()
                            } onSuccess: { report in
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(report, forType: .string)
                            }
                        }
                    } label: {
                        copyButtonLabel(helperReloadCopy.state, idleText: "Reload Helper", idleIcon: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                    .disabled(helperReloadCopy.state == .running)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }

        case .requiresApproval:
            sectionLabel("Advanced Controls")
            settingsCard {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Approval needed").font(.subheadline.bold())
                    Text("Enable the MacWake background item in System Settings to unlock these controls.")
                        .font(.system(size: 10)).foregroundColor(.secondary)
                    Button("Open System Settings") { chargeLimit.install() }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                    if let failure = chargeLimit.installError {
                        Text(String(format: String(localized: "INSTALL_FAILED_FMT"), failure))
                            .font(.system(size: 10)).foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }

        case .notInstalled:
            sectionLabel("Advanced Controls")
            settingsCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 11) {
                        iconTile("bolt.badge.automatic", .green)
                        Text("Charge Limit, Fan & Energy").font(.subheadline.weight(.semibold))
                        Spacer()
                    }
                    Text("Cap charging, control fan speed, and set the energy mode. These use a small background helper — approve it once in System Settings, no passwords. You don't have to turn the charge limit on.")
                        .font(.system(size: 11)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Enable Advanced Controls") { chargeLimit.install() }
                        .buttonStyle(.borderedProminent).controlSize(.small).frame(maxWidth: .infinity)
                    if let failure = chargeLimit.installError {
                        Text(String(format: String(localized: "INSTALL_FAILED_FMT"), failure))
                            .font(.system(size: 10)).foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
        }
    }

    private var creditsSection: some View {
        Link(destination: URL(string: "https://x.com/yigitech")!) {
            HStack(spacing: 4) {
                Text("Developed by")
                    .font(.system(size: 9))
                    .foregroundColor(.secondary)
                Text("x.com/yigitech")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(blueColor)
            }
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Header
    private var headerSection: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("MacWake")
                        .font(.headline)
                        .fontWeight(.bold)
                    
                    if tracker.isPluggedIn && tracker.isOriginalAppleAdapter {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 10))
                                .foregroundColor(greenColor)
                            Text("Apple Original")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(greenColor)
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(greenColor.opacity(0.12))
                        .cornerRadius(4)
                    }
                }
                Text(statusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            // Battery Status Badge
            HStack(spacing: 7) {
                DepthBattery(
                    level: tracker.currentBatteryLevel,
                    tint: tracker.isPluggedIn ? .blue : (tracker.currentBatteryLevel < 20 ? .red : .green),
                    charging: tracker.isPluggedIn
                )
                Text("\(tracker.currentBatteryLevel)%")
                    .font(.system(.subheadline, design: .rounded))
                    .fontWeight(.bold)
                    .rollingDigits(tracker.currentBatteryLevel)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .depthSurface(cornerRadius: 10)
            .accessibilityElement(children: .combine)
        }
    }

    /// Resolves which limit is actually in effect and who owns it, so the header never
    /// shows the macOS-native figure (which defaults to 100 when its own policy is inactive)
    /// beside MacWake's own limit as though they were the same unlabeled number.
    /// While confirming a resume, the underlying detector genuinely reads "no hold this
    /// tick" — saying "macOS is holding at X%" during that window overclaims a live reading
    /// MacWake no longer has, so the banner needs to word it as waiting on the last
    /// confirmed hold instead. Pulled out of the view body: an inline `if case` there gets
    /// swept into `@ViewBuilder`'s if/else-to-View rewrite, which fails to compile for a
    /// plain Bool assignment.
    private var isConfirmingYieldedResume: Bool {
        if case .yielded(_, let confirming) = chargeLimit.ownership { return confirming }
        return false
    }

    private var chargeLimitSource: ChargeLimitSource {
        // Read the percent from ownership's own retained value, not tracker.chargeLimit —
        // that display convenience value falls back to 100 the instant a single tick reads
        // ambiguous, which during the resume grace period produced a false "macOS is
        // holding at 100%" while still genuinely yielded to the real, last-confirmed hold.
        let yieldedPercent: Int?
        if case .yielded(let percent, _) = chargeLimit.ownership { yieldedPercent = percent }
        else { yieldedPercent = nil }
        return ChargeLimitSource.resolve(
            macWakeEnabled: chargeLimit.isEnabled,
            macWakeReady: chargeLimit.helperStatus == .ready,
            macWakeLimit: chargeLimit.limit,
            nativeLimit: tracker.chargeLimit,
            yieldedPercent: yieldedPercent,
            isAuthorized: ChargeLimitAuthorization.standingLimitMayEnforce(
                holdCutsAdapter: chargeLimit.holdCutsAdapterNow,
                allowActiveDischarge: chargeLimit.allowActiveDischarge
            )
        )
    }

    /// `""` when no limit is in effect, else a parenthetical naming the source — trimmed at
    /// the call site since the surrounding format strings carry the leading space.
    private var limitStatusFragment: String {
        switch chargeLimitSource {
        case .macWake(let value):
            return String(format: String(localized: "LIMIT_FMT"), value)
        case .macOSNative(let value), .yielded(let value, _):
            return String(format: String(localized: "MACOS_LIMIT_FMT"), value)
        case .notAuthorized, .none:
            // Nothing is actually enforcing right now — the full explanation lives in the
            // Settings banner; the compact header just says nothing rather than naming a
            // limit that isn't in effect.
            return ""
        }
    }

    private var statusText: String {
        if tracker.isPluggedIn {
            let limitStr = limitStatusFragment
            var portStr = ""
            if let port = tracker.usbPortInfo {
                portStr = String(format: String(localized: "VIA_FMT"), port)
            }
            let result: String
            if let dyn = tracker.dynamicWatts, let maxWatts = tracker.powerAdapterWatts {
                result = String(format: String(localized: "CHARGING_DYN_FMT"), dyn, maxWatts, portStr, limitStr)
            } else if let watts = tracker.powerAdapterWatts {
                result = String(format: String(localized: "CHARGING_FIXED_FMT"), watts, portStr, limitStr)
            } else {
                result = String(format: String(localized: "CHARGING_PORT_FMT"), portStr, limitStr)
            }
            // limitStr can be empty when no limit is in effect; the format strings still
            // carry their literal separating space, so trim rather than touch five locales
            // of CJK-sensitive spacing to make that space conditional.
            return result.trimmingCharacters(in: .whitespaces)
        }

        return String(localized: "On Battery")
    }
    
    // MARK: - Current Session Components
    private func currentSessionSection(_ session: BatteryTracker.Session) -> some View {
        let totalDuration = (session.endTime ?? Date()).timeIntervalSince(session.startTime)
        
        return VStack(alignment: .leading, spacing: 12) {
            Text("CURRENT SESSION")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)
            
            // Primary Stats Cards
            HStack(spacing: 12) {
                statCard(
                    title: "Screen On",
                    value: formatDuration(session.screenOnDuration),
                    subtitle: "Active time",
                    color: greenColor,
                    icon: "sun.max.fill"
                )
                
                statCard(
                    title: "Total Time",
                    value: formatDuration(totalDuration),
                    subtitle: String(format: String(localized: "SINCE_FMT"), formatTime(session.startTime)),
                    color: .primary,
                    icon: "clock.fill"
                )
            }

            if let remaining = tracker.remainingBatteryEstimate {
                HStack(spacing: 8) {
                    DepthIcon(symbol: "hourglass", tint: .purple, size: 20)
                    Text("Estimated remaining")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(formatDuration(remaining))
                        .font(.system(.caption, design: .rounded))
                        .fontWeight(.bold)
                        .foregroundColor(.purple)
                        .rollingDigits(remaining)
                }
                .padding(8)
                .depthSurface(cornerRadius: 9, tint: .purple)
            }
            
            // Detail Stats Row
            HStack {
                detailStat(label: "Sleep Time", value: formatDuration(session.sleepDuration))
                Spacer()
                detailStat(label: "Shutdown", value: formatDuration(session.shutdownDuration))
                Spacer()
                detailStat(label: "Restarts", value: "\(session.rebootCount)")
                Spacer()
                detailStat(label: "Start Charge", value: "\(session.startBattery)%")
            }
            .padding(.horizontal, 4)

            if let efficiency = session.screenMinutesPerPercent {
                HStack(spacing: 8) {
                    DepthIcon(symbol: "gauge.with.dots.needle.67percent", tint: .blue, size: 20)
                    Text(String(format: String(localized: "EFF_SCREEN_FMT"), formatDecimal(efficiency)))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(String(format: String(localized: "USED_FMT"), session.batteryUsed))
                        .font(.caption)
                        .fontWeight(.medium)
                }
                .padding(8)
                .depthSurface(cornerRadius: 9, tint: .blue)
            }
            
            // Custom Timeline Chart
            VStack(alignment: .leading, spacing: 6) {
                Text("Session Timeline")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                
                TimelineBarView(session: session, tracker: tracker)
                    .frame(height: 12)
                
                // Legend
                HStack(spacing: 10) {
                    legendItem(color: greenColor, label: "Screen On")
                    legendItem(color: orangeColor, label: "Sleep")
                    legendItem(color: .gray, label: "Shutdown")
                    if session.events.contains(where: { $0.type == "plugged" }) {
                        legendItem(color: blueColor, label: "Plugged")
                    }
                }
            }
            .padding(.top, 4)
        }
    }
    
    private var noActiveSessionSection: some View {
        VStack(spacing: 8) {
            DepthOrb(symbol: "bolt.fill", tint: .blue, size: 56, ripples: true)
                .padding(.bottom, 4)
            Text("Mac is Plugged In")
                .font(.subheadline)
                .fontWeight(.semibold)
            Text(pluggedInDescription)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    private var pluggedInDescription: String {
        if let watts = tracker.powerAdapterWatts {
            return String(format: String(localized: "CHARGING_DESC_FMT"), watts)
        }
        // Same conflated-source bug as statusText: this used to print the raw macOS-native
        // reading regardless of whether MacWake's own limit was the one actually active.
        switch chargeLimitSource {
        case .macWake(let value):
            return String(format: String(localized: "UNPLUG_DESC_LIMIT_FMT"), value)
        case .macOSNative(let value), .yielded(let value, _):
            return String(format: String(localized: "UNPLUG_DESC_MACOS_LIMIT_FMT"), value)
        case .notAuthorized, .none:
            return String(localized: "UNPLUG_DESC")
        }
    }

    // MARK: - Screen Time Goals
    private var screenTimeGoalsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SCREEN_GOALS_HEADER")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)

            ForEach(tracker.goalProgress) { item in
                goalProgressRow(item)
            }

            Text("SCREEN_GOALS_FOOTNOTE")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private func goalProgressRow(_ item: BatteryTracker.GoalProgress) -> some View {
        let value = String(
            format: String(localized: "GOAL_PROGRESS_FMT"),
            formatDuration(item.actual),
            String(format: String(localized: "GOAL_HOURS_FMT"), Int(item.target / 3600))
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(LocalizedStringKey(item.goal.periodTitle))
                    .font(.caption)
                Spacer()
                if item.isComplete {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(greenColor)
                        .accessibilityHidden(true)
                }
                Text(value)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            ProgressView(value: item.progress)
                .tint(item.isComplete ? greenColor : blueColor)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.isComplete ? Text("GOAL_REACHED") : Text(verbatim: ""))
    }

    private func goalStepperRow(_ goal: ScreenTimeGoal) -> some View {
        let hours = tracker.screenGoalHours[goal] ?? goal.defaultHours
        return HStack(spacing: 11) {
            iconTile(goal.icon, .green)
            Text(LocalizedStringKey(goal.settingTitle)).font(.subheadline)
            Spacer(minLength: 8)
            Stepper(
                value: Binding(get: { hours }, set: { tracker.setScreenGoalHours($0, for: goal) }),
                in: goal.hourRange,
                step: goal.hourStep
            ) {
                Text(String(format: String(localized: "GOAL_HOURS_FMT"), hours))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.secondary)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    // MARK: - Weekly Summary
    private var weeklySummarySection: some View {
        let summary = tracker.weeklySummary

        return VStack(alignment: .leading, spacing: 8) {
            Text("LAST 7 DAYS")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)

            if summary.sessionCount == 0 {
                Text("No battery sessions in the last 7 days.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                HStack(spacing: 8) {
                    summaryStat(
                        title: "Screen",
                        value: formatDuration(summary.screenOnDuration),
                        color: greenColor
                    )
                    summaryStat(
                        title: "Efficiency",
                        value: summary.averageMinutesPerPercent.map { "\(formatDecimal($0))m/%" } ?? "N/A",
                        color: blueColor
                    )
                    summaryStat(
                        title: "Used",
                        value: "\(summary.batteryUsed)%",
                        color: orangeColor
                    )
                }
            }
        }
    }

    // MARK: - Battery Health & Hardware
    private var batteryHealthSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("BATTERY HEALTH & HARDWARE")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)
            
            HStack(spacing: 8) {
                statCard(
                    title: "Health",
                    value: "\(tracker.batteryHealth)%",
                    subtitle: "Max capacity",
                    color: greenColor,
                    icon: "heart.fill",
                    info: healthDiagnosticNote
                )
                
                statCard(
                    title: "Cycles",
                    value: "\(tracker.batteryCycles)",
                    subtitle: "Total count",
                    color: blueColor,
                    icon: "arrow.triangle.2.circlepath"
                )
                
                statCard(
                    title: "Temperature",
                    value: String(format: "%.1f°C", tracker.batteryTemperature),
                    subtitle: tracker.batteryTemperature > 42 ? "Hot" : "Normal",
                    color: tracker.batteryTemperature > 42 ? .red : orangeColor,
                    icon: "thermometer.medium"
                )
            }

        }
    }

    /// Hover text for the Health card. The controller's estimate is diagnostic only: it is
    /// shown here to one decimal and deliberately kept off the menu bar, widget, Dynamic
    /// Island and health alerts, which all read the headline value.
    /// Says outright when the running daemon is older than the app expects.
    private var helperVersionLine: String {
        guard let running = chargeLimit.helperVersion else {
            return String(localized: "HELPER_UNREACHABLE")
        }
        guard running == chargeLimit.expectedHelperVersion else {
            return String(format: String(localized: "HELPER_OUTDATED_FMT"), running, chargeLimit.expectedHelperVersion)
        }
        return String(format: String(localized: "HELPER_CURRENT_FMT"), running)
    }

    private var healthDiagnosticNote: String? {
        guard let precise = tracker.batteryHealthPrecise else { return nil }
        return String(format: String(localized: "HEALTH_ESTIMATE_HELP_FMT"), precise)
    }

    // MARK: - System Temperatures (Apple Silicon sensors)
    private var systemTemperaturesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SYSTEM TEMPERATURES")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                systemTempCard(title: "CPU", value: tracker.cpuTemperature)
                systemTempCard(title: "GPU", value: tracker.gpuTemperature)
                systemTempCard(title: "SSD", value: tracker.ssdTemperature)
            }
        }
    }

    private func systemTempCard(title: String, value: Double?) -> some View {
        let color: Color = value.map { $0 > 85 ? .red : ($0 > 65 ? orangeColor : blueColor) } ?? .secondary
        let subtitle: String = value.map { $0 > 85 ? "Hot" : ($0 > 65 ? "Warm" : "Normal") } ?? "Unavailable"
        return statCard(
            title: title,
            value: value.map { String(format: "%.0f°C", $0) } ?? "N/A",
            subtitle: subtitle,
            color: color
        )
    }

    // MARK: - Fan Status
    private var fanStatusSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FAN STATUS")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)
            
            if tracker.hasFans {
                HStack(spacing: 12) {
                    // Current Fan Speed Card
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Fan Speed")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(tracker.currentFanSpeed.map { String(format: "%.0f RPM", $0) } ?? "N/A")
                            .font(.title2)
                            .fontWeight(.bold)
                            .foregroundColor(blueColor)
                        Text("Active cooling")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .depthSurface(cornerRadius: 10)
                    
                    // Mini Fan History Graph
                    if !tracker.fanSpeedHistory.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("1h History")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            
                            HStack(alignment: .bottom, spacing: 2) {
                                let maxSpeed = max(1000.0, tracker.fanSpeedHistory.map(\.rpm).max() ?? 2000.0)
                                ForEach(Array(tracker.fanSpeedHistory.suffix(20))) { sample in
                                    let heightPct = CGFloat(sample.rpm / maxSpeed)
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(blueColor.opacity(0.6))
                                        .frame(width: 4, height: max(2, heightPct * 24))
                                }
                            }
                            .frame(height: 24)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 4)
                            
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .depthSurface(cornerRadius: 10)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "wind.slash")
                        .foregroundColor(.secondary)
                        .font(.title3)
                    
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Fanless Device")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text("This Mac operates silently without cooling fans.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .depthSurface(cornerRadius: 10)
            }
        }
    }

    // MARK: - Adapter History
    private var adapterHistorySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ADAPTER HISTORY")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)
            VStack(spacing: 6) {
                ForEach(Array(tracker.adapterHistory.prefix(2))) { adapter in
                    HStack {
                        DepthIcon(symbol: "powerplug.fill", tint: .blue, size: 22)
 
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                  Text(adapter.displayName)
                                      .font(.caption)
                                      .fontWeight(.medium)
                                      .lineLimit(1)
                                  
                                  if let mfg = adapter.manufacturer, mfg.lowercased().contains("apple") {
                                      Image(systemName: "checkmark.seal.fill")
                                          .font(.system(size: 9))
                                          .foregroundColor(greenColor)
                                  }
                            }
                            Text(String(format: String(localized: "LAST_SEEN_FMT"), formatRelativeDate(adapter.lastSeen)))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Text("x\(adapter.seenCount)")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.08))
                            .cornerRadius(5)
                    }
                }
            }
        }
    }
    
    // MARK: - History Section
    private var historySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("RECENT SESSIONS (LAST 3)")
                .font(.caption2)
                .fontWeight(.bold)
                .foregroundColor(.secondary)
            
            if tracker.history.isEmpty {
                Text("No sessions recorded yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(tracker.history.prefix(3))) { pastSession in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(formatDate(pastSession.startTime))
                                    .font(.caption)
                                    .fontWeight(.medium)
                                Text("\(pastSession.startBattery)% → \(pastSession.endBatteryLevel ?? 0)%")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(String(format: String(localized: "SCREEN_FMT"), formatDuration(pastSession.screenOnDuration)))
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundColor(greenColor)
                                Text(String(format: String(localized: "TOTAL_FMT"), formatDuration(pastSession.endTime?.timeIntervalSince(pastSession.startTime) ?? 0)))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                if let efficiency = pastSession.screenMinutesPerPercent {
                                    Text(String(format: String(localized: "EFF_SHORT_FMT"), formatDecimal(efficiency)))
                                        .font(.caption2)
                                        .foregroundColor(blueColor)
                                }
                            }
                        }
                        .padding(8)
                        .depthSurface(cornerRadius: 9)
                    }
                }
            }
        }
    }
    
    private var notificationPermissionRow: some View {
        HStack {
            Label(notificationStatusText, systemImage: notificationStatusIcon)
                .font(.caption)
                .foregroundColor(notificationStatusColor)

            Spacer()

            if tracker.notificationStatus == .authorized || tracker.notificationStatus == .provisional {
                Button("Test") {
                    tracker.sendTestNotification()
                }
                .font(.caption)
            } else if tracker.notificationStatus == .denied {
                Button("Settings") {
                    tracker.openNotificationSettings()
                }
                .font(.caption)
            } else {
                Button("Enable") {
                    tracker.requestNotificationAuthorization()
                }
                .font(.caption)
            }
        }
        .onAppear {
            tracker.refreshNotificationStatus()
        }
    }

    private var notificationStatusText: String {
        switch tracker.notificationStatus {
        case .authorized, .provisional:
            return String(localized: "Notifications On")
        case .denied:
            return String(localized: "Notifications Off")
        case .notDetermined:
            return String(localized: "Notifications Not Set")
        case .ephemeral:
            return String(localized: "Notifications Temporary")
        @unknown default:
            return String(localized: "Notifications Unknown")
        }
    }

    private var notificationStatusIcon: String {
        switch tracker.notificationStatus {
        case .authorized, .provisional:
            return "bell.fill"
        case .denied:
            return "bell.slash.fill"
        default:
            return "bell"
        }
    }

    private var notificationStatusColor: Color {
        switch tracker.notificationStatus {
        case .authorized, .provisional:
            return greenColor
        case .denied:
            return .red
        default:
            return .secondary
        }
    }
    
    // MARK: - Helpers
    private func statCard(title: String, value: String, subtitle: String, color: Color,
                          icon: String? = nil, info: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(LocalizedStringKey(title))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let icon {
                    DepthIcon(symbol: icon, tint: vivid(color), size: 18)
                }
            }
            Text(value)
                .font(.system(.title2, design: .rounded))
                .fontWeight(.bold)
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .rollingDigits(value)
            HStack(spacing: 3) {
                Text(LocalizedStringKey(subtitle))
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if let info {
                    Image(systemName: "info.circle")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary)
                        .help(info)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .depthSurface(cornerRadius: 10, tint: color == .primary ? nil : vivid(color))
    }

    /// The text colours are deepened for legibility on the light panel; fills and glyphs
    /// use the saturated system hue so the cards read lively rather than washed out.
    private func vivid(_ color: Color) -> Color {
        switch color {
        case greenColor: return .green
        case blueColor: return .blue
        case orangeColor: return .orange
        case .primary: return .gray
        default: return color
        }
    }

    private func summaryStat(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(LocalizedStringKey(title))
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .rollingDigits(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .depthSurface(cornerRadius: 8, tint: vivid(color))
    }
    
    private func detailStat(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(LocalizedStringKey(label))
                .font(.caption2)
                .foregroundColor(.secondary)
            Text(value)
                .font(.caption)
                .fontWeight(.medium)
                .rollingDigits(value)
        }
    }

    private func slowChargingWarningCard(_ alert: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            DepthIcon(symbol: "exclamationmark.triangle.fill", tint: orangeColor, size: 26, pulsing: true)
            
            VStack(alignment: .leading, spacing: 3) {
                Text("Slow Charging Alert")
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundColor(orangeColor)
                Text(alert)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .depthSurface(cornerRadius: 10, tint: orangeColor)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
    
    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(LocalizedStringKey(label))
                .font(.system(size: 9))
                .foregroundColor(.secondary)
        }
    }
    
    private func formatDuration(_ duration: TimeInterval) -> String {
        let hours = Int(duration) / 3600
        let minutes = (Int(duration) % 3600) / 60
        if hours > 0 {
            return String(format: String(localized: "DURATION_HM_FMT"), hours, minutes)
        } else {
            return String(format: String(localized: "DURATION_M_FMT"), minutes)
        }
    }
    
    private func formatTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    
    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, HH:mm"
        return formatter.string(from: date)
    }

    private func formatRelativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func formatDecimal(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    private var scheduledTargetDescription: String {
        guard let next = chargeLimit.nextScheduledTarget() else {
            return String(localized: "Learning when you usually unplug — a few more days needed.")
        }
        let when = next.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return String(format: String(localized: "LEARNED_TARGET_FMT"), when)
    }

    private var healthForecastRow: some View {
        let outcome = HealthForecast.outcome(
            history: tracker.healthHistory.map { (date: $0.date, health: $0.health) },
            current: tracker.batteryHealth, now: Date())
        let text = HealthForecast.summary(outcome)
        return HStack(spacing: 10) {
            DepthIcon(symbol: "chart.line.downtrend.xyaxis", tint: .orange, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Health Forecast").font(.caption).fontWeight(.medium)
                Text(text)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .depthSurface(cornerRadius: 9)
        .accessibilityElement(children: .combine)
    }

    private var batteryHealthDecaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BATTERY HEALTH DECAY LOG")
                    .font(.caption2)
                    .fontWeight(.bold)
                    .foregroundColor(.secondary)

                Spacer()

                Button(action: { tracker.recheckBatteryHealth() }) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.secondary)
                        .padding(5)
                        .background(Color.secondary.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Recheck battery health now")
            }

            healthForecastRow

            if tracker.healthHistory.isEmpty {
                Text("No health changes recorded yet.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(tracker.healthHistory.sorted(by: { $0.date > $1.date }).prefix(3))) { record in
                        HStack {
                            DepthIcon(symbol: "heart.text.square.fill", tint: .red, size: 22)
                            
                            VStack(alignment: .leading, spacing: 1) {
                                Text(String(format: String(localized: "BATTERY_HEALTH_FMT"), record.health))
                                    .font(.caption)
                                    .fontWeight(.medium)
                                Text(String(format: String(localized: "RECORDED_AT_FMT"), record.cycleCount))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            
                            Spacer()
                            
                            Text(formatDate(record.date))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .padding(8)
                        .depthSurface(cornerRadius: 9)
                    }
                }
            }
        }
    }

    private func smartProtectionWarningCard(title: String, message: String, icon: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            DepthIcon(symbol: icon, tint: color, size: 26, pulsing: true)
            
            VStack(alignment: .leading, spacing: 3) {
                Text(LocalizedStringKey(title))
                    .font(.caption)
                    .fontWeight(.bold)
                    .foregroundColor(color)
                Text(message)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .depthSurface(cornerRadius: 10, tint: color)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: - Tab Button Component
/// Reports the scrolled content's bottom-edge Y in the scroll viewport's coordinate
/// space, so the "scroll for more" hint can hide once you reach the bottom.
private struct ScrollBottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct TabButton: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let activeColor: Color
    let namespace: Namespace.ID
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .symbolEffect(.bounce, value: isSelected)
                    .shadow(color: isSelected ? .black.opacity(0.3) : .clear, radius: 1, y: 0.8)
                Text(LocalizedStringKey(title))
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundColor(isSelected ? .white : (hovering ? .primary : .secondary))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                if isSelected {
                    // One pill that slides between tabs instead of five that blink on and off.
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(activeColor.gradient)
                        .saturation(1.3)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LinearGradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.12)],
                                                 startPoint: .top, endPoint: .bottom)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
                        .shadow(color: activeColor.opacity(0.5), radius: 4, y: 2)
                        .matchedGeometryEffect(id: "tabThumb", in: namespace)
                }
            }
            // Every tab is its own tile, like a row of scene presets; the lit pill sits on top.
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.1 : 0.06))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Timeline Bar View
struct TimelineBarView: View {
    let session: BatteryTracker.Session
    let tracker: BatteryTracker
    @Environment(\.colorScheme) var colorScheme
    
    private var greenColor: Color { .dynamicGreen(for: colorScheme) }
    private var orangeColor: Color { .dynamicOrange(for: colorScheme) }
    private var blueColor: Color { .dynamicBlue(for: colorScheme) }
    
    var body: some View {
        GeometryReader { geometry in
            let segments = session.getTimelineSegments(currentAppState: tracker.appState, lastStateChange: Date())
            let totalDuration = max(1.0, (session.endTime ?? Date()).timeIntervalSince(session.startTime))
            
            HStack(spacing: 0) {
                if segments.isEmpty {
                    Rectangle()
                        .fill(greenColor)
                        .frame(width: geometry.size.width)
                } else {
                    ForEach(segments) { segment in
                        let segDuration = segment.endTime.timeIntervalSince(segment.startTime)
                        let width = geometry.size.width * CGFloat(segDuration / totalDuration)
                        
                        Rectangle()
                            .fill(colorFor(state: segment.state))
                            .frame(width: max(0, width))
                    }
                }
            }
            .overlay(LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.4), location: 0),
                    .init(color: .white.opacity(0), location: 0.5),
                    .init(color: .black.opacity(0.18), location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            ))
            .saturation(1.4)
            .brightness(0.05)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
        }
    }

    private func colorFor(state: String) -> Color {
        switch state {
        case "active":
            return greenColor
        case "sleep":
            return orangeColor
        case "shutdown":
            return .gray
        case "charging":
            return blueColor
        default:
            return .secondary
        }
    }
}

// MARK: - Visual Effect View
struct VisualEffectView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        // .behindWindow continuously re-samples whatever is behind this popover (desktop,
        // other windows) to keep the live blur in sync — that constant re-sampling is what
        // made overlaid AppKit controls (segmented pickers especially) visibly flicker.
        // .withinWindow blends against this window's own content instead, which is what
        // system menu-bar popovers (Control Center, Wi-Fi, etc.) use for this reason.
        view.blendingMode = .withinWindow
        view.state = .active
        view.material = .popover
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        // The panel is always dark, so AppKit-backed controls inside it (switches, sliders,
        // menus) have to be told too — the SwiftUI colour scheme alone doesn't reach them.
        if let window = nsView.window, window.appearance?.name != .darkAqua {
            window.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

extension Color {
    static func dynamicGreen(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.15, green: 0.85, blue: 0.40)
            : Color(red: 0.05, green: 0.50, blue: 0.22)
    }
    
    static func dynamicOrange(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 1.0, green: 0.60, blue: 0.10)
            : Color(red: 0.78, green: 0.35, blue: 0.00)
    }
    
    static func dynamicBlue(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.25, green: 0.68, blue: 1.00)
            : Color(red: 0.00, green: 0.35, blue: 0.72)
    }
}
