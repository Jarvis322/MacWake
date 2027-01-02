# 🔋 MacWake

[English](README.md) | [简体中文](README.zh-Hans.md) | [Türkçe](README.tr.md) | [日本語](README.ja.md) | [한국어](README.ko.md) · [🌐 Website](https://macwake.yigitech.dev/)

**MacWake** is an elegant menu bar and desktop widget application designed for macOS to track detailed battery health, usage analytics, and charging habits. Built with Swift and SwiftUI, it faithfully embraces modern macOS design guidelines (glassmorphism, vibrant effects).

<p align="center">
  <img src="Screenshots/menubar-popover.png" alt="MacWake menu bar panel" width="380">
</p>

---

## 🧊 A Live 3D Model of Your Mac

<p align="center">
  <a href="https://macwake.yigitech.dev/media/macwake-3d.mp4"><img src="Screenshots/macwake-3d.gif" alt="MacWake 3D Mac model" width="720"></a>
</p>

<p align="center"><a href="https://macwake.yigitech.dev/media/macwake-3d.mp4">▶️ Watch the full video</a></p>

New in 1.94: the panel opens on a **3D model of your own Mac**. Battery cells fill with the charge, the chip and SSD glow by temperature, the fan spins at its real speed, and MagSafe shows the cable, its LED and current flowing in while charging. **Click a part** to fly in and read it live; **drag** to turn the model.

Your Mac is detected and drawn to Apple's published dimensions — MacBook Air, MacBook Pro 13/14/16-inch, Mac mini, Mac Studio and iMac — with the notch measured from your own screen. macOS doesn't record the enclosure colour, so click the display to pick yours.

---

## 🖥️ Dynamic Island & Menu Bar

A **Dynamic Island** lives in the notch: it stays
collapsed and blends with the hardware, expands on hover or click with a bouncy
spring, and gives haptic feedback. It surfaces live power, battery health, and
battery temperature, alongside quick toggles for the widget, session reset,
animations, and notifications.

<p align="center">
  <img src="Screenshots/dynamic-island.png" alt="MacWake Dynamic Island" width="760">
</p>

The **menu bar** shows real-time power draw at a glance (shown above), and
clicking it opens the full panel — Session, History, Hardware, and Settings.

<p align="center">
  <img src="Screenshots/menubar-item.png" alt="MacWake menu bar item" height="26">
</p>

<p align="center">
  <img src="Screenshots/settings.png" alt="MacWake Settings" width="380">
</p>

---

## ✨ Features

*   **🔋 Charge Limit (full Apple Silicon M-series):**
    *   Cap charging at any level from 50% to 95% to reduce long-term battery wear.
    *   Picks the best method the machine offers, detected from the SMC keys it actually exposes rather than from the chip name — via a small notarized background helper (one-time approval, no password prompts).
    *   **How the limit is held differs by Mac.** Where a charge-inhibit key (CHTE/CH0C) exists, charging simply pauses and the Mac stays on adapter power. Where it doesn't — M4 and later so far — the only mechanism is cutting adapter input, so the battery *discharges* down to the limit and macOS reports it running on battery with the cable attached. Settings names which one your Mac uses, and `Copy Diagnostics` lists every CH\* key it has.
    *   **⛵ Sailing Mode:** let the battery drift down to a lower bound before topping back up, instead of micro-charging at the ceiling — fewer cycles, less heat.
    *   **🪫 Manual Discharge:** drain the battery to a level you pick while plugged in — the limit can only *stop* charging, this brings a Mac sitting at 95% back down — then charging resumes on its own.
    *   **🧪 Deep Battery Calibration:** a full cycle — discharge to ~15%, charge to 100%, hold for one hour — to recalibrate the fuel gauge, started manually after confirmation (with live phase status and a Cancel button).
*   **⌨️ Command-line tool:**
    *   Install the `macwake` CLI from Settings and control charging from Terminal: `macwake status`, `charging on|off`, `adapter on|off`, `energy auto|low|high`, `fan auto|<rpm>`.
*   **⚡️ Energy Mode:**
    *   Switch the macOS Energy Mode (Automatic / Low Power / High Power) right from the menu — High Power shown only on Macs that support it.
*   **🌀 Monitor tab — Fan + Top Apps:**
    *   Fan status, 1-hour speed history, and manual target RPM (experimental — auto-reverts to system control above 92°C) live in their own tab.
    *   Top running apps ranked by CPU or RAM, sampled on demand like Activity Monitor / iStat Menus.
    *   **🧠 Chip Activity:** GPU usage, GPU power and temperature, and how much of the time the Neural Engine was busy, refreshed every two seconds while you look.
    *   **🤫 Quiet Fan:** keeps the fan at its minimum while the chip is only warm, and lets macOS speed it up above the temperature you pick (60–85°C). Once the Mac cools, macOS takes over again so the fan can stop on its own.
    *   **🔋 Battery Use by App:** see which apps drained the battery, for Today or the last 7 days. MacWake reads each app's energy use every minute while on battery and shows its share; the data never leaves your Mac.
*   **🎯 Smart Charging Extras:**
    *   One-tap limit presets (60/70/80/90%), a one-shot "Charge to 100% Once" override for travel days, and Full Charge by Schedule — 100% ready at the time you pick, every day.
    *   **🧠 Learn My Routine:** instead of a fixed time, Full Charge by Schedule learns when you usually unplug on each day of the week and finishes the charge just before that.
    *   Heat Guard pauses charging above 40°C and resumes when the battery cools.
    *   Custom Low Battery alert at the level you choose, ahead of macOS's own.
*   **⚡️ Shortcuts & Widget:**
    *   Shortcuts app actions: Set Charge Limit, Charge to 100% Once, Start Cleaning Mode, Get Battery Status, Set Quiet Fan, Get Battery Use by App, Get Battery Health Forecast.
    *   Native macOS widget (small & medium) with battery ring, health, temperature, and limit status.
    *   Export your health/cycle history, sessions, and adapter log as CSV.
*   **⚙️ Settings, organised:**
    *   Charging, Display, Alerts, General and More — every setting has exactly one home, each with a one-line description.
*   **🎛️ Customizable Menu Bar:**
    *   Choose exactly what the menu-bar item shows — icon, battery %, power/time, estimated time remaining, and temperature — with a live preview.
*   **🏝️ Dynamic Island (Notch UI):**
    *   Panel that hugs the physical notch and blends with the hardware when collapsed.
    *   Hover or click to expand with a bouncy spring animation and haptic feedback.
    *   A **Shelf** built in: drag files onto the notch to park them, and grab the last thing you copied with one click. On by default.
    *   At-a-glance power, battery health, and temperature, plus quick toggles (widget, reset, animations, notifications).
*   **🌍 Localization:**
    *   Full English, Turkish, Simplified Chinese (简体中文), Japanese (日本語), and Korean (한국어) UI. Follow the macOS system language or choose a language in MacWake Settings; restart to apply the change. The WidgetKit extension continues to use its own system-provided language environment.
*   **📊 Detailed Session Tracking (Current Session):**
    *   Tracks screen-on time and sleep duration.
    *   Seamless data integrity with restart/shutdown detection.
    *   Efficiency calculation showing average screen time per 1% battery drop.
*   **🖱️ Translucent Desktop Widget:**
    *   Floating widget that can be locked and positioned anywhere on the desktop.
    *   Apple-style circular battery level indicator.
    *   Real-time battery temperature and cycle count monitoring.
*   **🔌 Smart Power Adapter Analysis & Hybrid Algorithm:**
    *   **⚡️ Hybrid Power Draw:** Seamlessly combines total system power draw (`SystemPowerIn`) when plugged in and discharge rate (`InstantAmperage`) when on battery to accurately display real-time (dynamic) Watt consumption in the menu bar, without requiring root (`sudo`) privileges.
    *   Monitors the nominal wattage (e.g., 30W) and actual charging status of the connected adapter.
    *   Apple Genuine adapter verification (MFI Check).
    *   Identifies the port in use (MagSafe, USB-C, or Thunderbolt).
    *   **Slow Charging Alert** for low-efficiency charging scenarios.
    *   Adapter History logging to track the usage count of all past chargers.
*   **⏰ Fast Battery Drain Notifications:**
    *   Detects sudden battery drops (e.g., 5% or more) within the last 10 minutes while on battery and sends an immediate local notification.
*   **💫 iPhone-Style Charging Animation:**
    *   An elegant, fullscreen transition animation that appears in the center of the screen when the charging cable is plugged in, displaying the current percentage (can be toggled in settings).
*   **🛡️ Smart Battery Protection & Temperature Alerts:**
    *   Immediate visual warning card and local notification when battery temperature exceeds the 38°C threshold.
    *   Discharge warning to protect battery health if the device remains plugged in at 99%+ charge for more than 24 consecutive hours.
*   **📈 Battery Health Decay Log:**
    *   Automated historical log that records the date and cycle count every time the maximum battery capacity changes.
    *   Displays a stylish timeline of retroactive capacity degradation in the Hardware tab.
    *   **🔮 Health Forecast:** after about two months of history, estimates when battery health will reach 80% at your current pace, and how many points it loses a year.
*   **🚀 Easy Access & Auto-Start:**
    *   Option to automatically Launch at Login.
    *   Advanced dynamic color palette compatible with dark/light modes.

---

## 🛠️ Installation

### Option 1 — Homebrew (Recommended)

```bash
brew tap Jarvis322/tap
brew install --cask macwake
```

### Option 2 — Direct Download

Download the latest DMG from [GitHub Releases](https://github.com/Jarvis322/MacWake/releases/latest), open it, and drag **MacWake.app** to your Applications folder.

### Requirements
*   **macOS 14.0 (Sonoma)** or later
*   Apple Silicon or Intel — the download is a Universal build and runs natively on both
*   Charge control (limit, Sailing Mode, manual discharge, calibration) needs Apple Silicon M-series SMC keys and is unavailable on Intel; monitoring, health history, sessions, fan readout and the widget work everywhere

### Manual Terminal Commands
If you wish to manage the app via the terminal:

*   **To Launch the App:**
    ```bash
    open /Applications/MacWake.app
    ```
*   **To Quit the App:**
    ```bash
    killall MacWake
    ```

---

## 📂 Project Structure

*   `Sources/MacWakeApp.swift`: Application lifecycle, menu bar integration, and single-instance management.
*   `Sources/BatteryTracker.swift`: Power state tracking (IOKit & IOPS), session data storage, and notification logic.
*   `Sources/MacWakeMenuView.swift`: Main UI components and timeline graphs revealed upon clicking the menu bar icon.
*   `Sources/WidgetWindow.swift`: Floating desktop widget window, drag logic, and circular indicator.
*   `Sources/ChargingAnimation.swift`: Fullscreen animation layer triggered when the charging cable is connected.
*   `Sources/LaunchAgentManager.swift`: Login item configuration using the macOS `SMAppService` API.

---

## ❤️ Support

MacWake is free and developed in my spare time. If it helps your battery, consider [sponsoring on GitHub](https://github.com/sponsors/Jarvis322) — it directly supports continued development.

---

## 🔒 Security & Permissions

The application does not require any administrator (root) privileges to monitor battery status and charging adapters; it relies entirely on standard macOS IOKit APIs.
*   **Notifications:** To receive fast discharge alerts, it is recommended to grant notification permissions when the app first launches (this can be managed via the "Enable/Settings" button under the Menu).

---

## 📄 License
This project is licensed under **All Rights Reserved**. All intellectual property rights, including source code, designs, and compiled builds, are reserved by the author. Unauthorized copying, modification, or redistribution of the source is prohibited. The author retains the exclusive right to publish and distribute MacWake, including on the Mac App Store.
