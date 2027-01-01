import Foundation

/// Projects when battery health will fall to a threshold, from the recorded health history.
enum HealthForecast {
    enum Outcome: Equatable {
        /// Health is already at or under the threshold.
        case reached
        /// Not enough history yet to fit a trend.
        case learning
        /// No meaningful decline, or the projected date is too far out to be useful.
        case stable
        case projected(date: Date, lossPerYear: Double)
    }

    /// Fitting a line to a few weeks of integer readings swings wildly, so a forecast needs
    /// a couple of months of history first.
    static let minimumSpan: TimeInterval = 60 * 86_400
    static let horizon: TimeInterval = 15 * 365 * 86_400

    static func outcome(history: [(date: Date, health: Int)], current: Int, threshold: Int = 80,
                        now: Date) -> Outcome {
        guard current > threshold else { return .reached }
        let points = history.filter { $0.date < now } + [(date: now, health: current)]
        guard let first = points.map(\.date).min(), now.timeIntervalSince(first) >= minimumSpan,
              points.count >= 2 else { return .learning }

        // Least squares in days, so the slope reads as health points per day.
        let xs = points.map { $0.date.timeIntervalSince(first) / 86_400 }
        let ys = points.map { Double($0.health) }
        let n = Double(points.count)
        let meanX = xs.reduce(0, +) / n
        let meanY = ys.reduce(0, +) / n
        let variance = xs.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        guard variance > 0 else { return .learning }
        let covariance = zip(xs, ys).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let slope = covariance / variance

        guard slope < 0 else { return .stable }
        let secondsLeft = (Double(current - threshold) / -slope) * 86_400
        guard secondsLeft <= horizon else { return .stable }
        return .projected(date: now.addingTimeInterval(secondsLeft), lossPerYear: -slope * 365)
    }

    /// One line for the panel and the Shortcuts action.
    static func summary(_ outcome: Outcome) -> String {
        switch outcome {
        case .reached:
            return String(localized: "Battery health is at or below 80%.")
        case .learning:
            return String(localized: "A forecast needs about two months of health history.")
        case .stable:
            return String(localized: "No meaningful decline — 80% is years away.")
        case .projected(let date, let lossPerYear):
            return String(format: String(localized: "HEALTH_FORECAST_FMT"),
                          date.formatted(.dateTime.month(.wide).year()),
                          lossPerYear.formatted(.number.precision(.fractionLength(1))))
        }
    }
}
