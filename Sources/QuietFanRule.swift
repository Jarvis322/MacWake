import Foundation

/// Quiet Fan: holds the fan at its minimum while the chip is only warm, and hands it back to
/// macOS when it gets hot or cools down enough that macOS would stop the fan on its own.
enum QuietFanRule {
    /// Below this margin under the threshold the system is left alone: on Apple Silicon the
    /// fan usually stops when cool, and a held minimum would be louder than that.
    static let coolMargin = 20.0
    static let engageMargin = 3.0
    /// A fan already near its minimum gains nothing from a takeover.
    static let rpmMargin = 300.0

    static func shouldHold(currentlyHolding: Bool, temperature: Double?, rpm: Double?,
                           minRPM: Int, threshold: Int) -> Bool {
        guard let temperature else { return false }
        let hot = Double(threshold)
        let cool = hot - coolMargin
        if currentlyHolding { return temperature < hot && temperature > cool }
        guard let rpm else { return false }
        return temperature < hot - engageMargin && temperature > cool + 5
            && rpm > Double(minRPM) + rpmMargin
    }
}
