import Foundation

/// Learns when the Mac usually comes off the charger, so a scheduled full charge can land
/// just before that instead of at a fixed time.
enum UnplugHabits {
    /// A short top-up or a cable wiggle says nothing about the routine.
    static let minimumPluggedDuration: TimeInterval = 3600
    static let maximumEvents = 120
    static let lookback: TimeInterval = 42 * 86_400

    /// Minutes past midnight the Mac is expected to be unplugged on the given day, or nil
    /// while there isn't enough history. Same-weekday history wins; otherwise days of the
    /// same kind (workday or weekend). The earlier quartile is used because finishing early
    /// costs little, while unplugging before the charge finishes is what the user notices.
    static func predictedMinutes(on day: Date, events: [Date], calendar: Calendar = .current) -> Int? {
        let recent = events.filter { day.timeIntervalSince($0) <= lookback && $0 <= day.addingTimeInterval(86_400) }
        let weekday = calendar.component(.weekday, from: day)
        let sameWeekday = recent.filter { calendar.component(.weekday, from: $0) == weekday }
        if sameWeekday.count >= 3 { return earlyQuartile(sameWeekday, calendar: calendar) }

        let weekend = calendar.isDateInWeekend(day)
        let sameKind = recent.filter { calendar.isDateInWeekend($0) == weekend }
        if sameKind.count >= 4 { return earlyQuartile(sameKind, calendar: calendar) }
        return nil
    }

    private static func earlyQuartile(_ dates: [Date], calendar: Calendar) -> Int {
        let minutes = dates.map {
            let c = calendar.dateComponents([.hour, .minute], from: $0)
            return (c.hour ?? 0) * 60 + (c.minute ?? 0)
        }.sorted()
        return minutes[(minutes.count - 1) / 4]
    }
}
