import XCTest
@testable import MacWake

final class HealthForecastTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    func testSteadyDeclineProjectsTheCrossing() {
        // 100 → 94 over 300 days is 0.02 points a day; 14 points left is 700 days.
        let history = [(date: daysAgo(300), health: 100), (date: daysAgo(150), health: 97)]
        guard case .projected(let date, let lossPerYear) = HealthForecast.outcome(history: history, current: 94, now: now) else {
            return XCTFail("expected a projection")
        }
        XCTAssertEqual(date.timeIntervalSince(now) / 86_400, 700, accuracy: 1)
        XCTAssertEqual(lossPerYear, 7.3, accuracy: 0.05)
    }

    func testShortHistoryIsStillLearning() {
        let history = [(date: daysAgo(20), health: 100)]
        XCTAssertEqual(HealthForecast.outcome(history: history, current: 99, now: now), .learning)
    }

    func testFlatHistoryIsStable() {
        let history = [(date: daysAgo(200), health: 95), (date: daysAgo(100), health: 95)]
        XCTAssertEqual(HealthForecast.outcome(history: history, current: 95, now: now), .stable)
    }

    func testVerySlowDeclineBeyondHorizonIsStable() {
        let history = [(date: daysAgo(400), health: 100)]
        XCTAssertEqual(HealthForecast.outcome(history: history, current: 99, now: now), .stable)
    }

    func testAtThresholdIsReached() {
        XCTAssertEqual(HealthForecast.outcome(history: [], current: 80, now: now), .reached)
    }
}

final class UnplugHabitsTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return c
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        // December 2026: the 1st is a Tuesday.
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testSameWeekdayUsesTheEarlierQuartile() {
        let tuesdays = [date(1, 8, 50), date(8, 8, 30), date(15, 9, 10), date(22, 8, 40)]
        let minutes = UnplugHabits.predictedMinutes(on: date(29, 0, 0), events: tuesdays, calendar: calendar)
        XCTAssertEqual(minutes, 8 * 60 + 30)
    }

    func testFallsBackToSameKindOfDay() {
        // Wednesday to Friday mornings predict a Tuesday with no Tuesday history.
        let workdays = [date(2, 9, 0), date(3, 8, 45), date(4, 9, 15), date(9, 9, 5)]
        let minutes = UnplugHabits.predictedMinutes(on: date(15, 0, 0), events: workdays, calendar: calendar)
        XCTAssertEqual(minutes, 8 * 60 + 45)
    }

    func testWeekendHistoryDoesNotPredictWorkdays() {
        let weekends = [date(5, 11, 0), date(6, 12, 0), date(12, 11, 30), date(13, 10, 0)]
        XCTAssertNil(UnplugHabits.predictedMinutes(on: date(15, 0, 0), events: weekends, calendar: calendar))
    }

    func testOldHistoryIsIgnored() {
        let old = [date(1, 8, 0), date(8, 8, 0), date(15, 8, 0)]
        let muchLater = calendar.date(byAdding: .day, value: 90, to: date(15, 0, 0))!
        XCTAssertNil(UnplugHabits.predictedMinutes(on: muchLater, events: old, calendar: calendar))
    }
}

final class QuietFanRuleTests: XCTestCase {
    private func hold(_ holding: Bool, _ temp: Double?, _ rpm: Double?) -> Bool {
        QuietFanRule.shouldHold(currentlyHolding: holding, temperature: temp, rpm: rpm, minRPM: 2300, threshold: 75)
    }

    func testEngagesWhenWarmAndSpinningAboveMinimum() {
        XCTAssertTrue(hold(false, 65, 3500))
    }

    func testDoesNotEngageWhenFanIsNearMinimumOrStopped() {
        XCTAssertFalse(hold(false, 65, 2400))
        XCTAssertFalse(hold(false, 65, 0))
    }

    func testDoesNotEngageWhenCool() {
        // macOS stops the fan here on its own, which is quieter than a held minimum.
        XCTAssertFalse(hold(false, 58, 3500))
    }

    func testReleasesAtThreshold() {
        XCTAssertFalse(hold(true, 75, 2300))
    }

    func testReleasesWhenCooledDown() {
        XCTAssertFalse(hold(true, 55, 2300))
    }

    func testKeepsHoldingInBetween() {
        XCTAssertTrue(hold(true, 73, 2300))
    }

    func testReleasesWithoutATemperature() {
        XCTAssertFalse(hold(true, nil, 2300))
    }
}

final class EnergyAttributionTests: XCTestCase {
    func testHelpersCountTowardTheirOuterApp() {
        let helper = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"
        XCTAssertEqual(EnergyAttribution.bundlePath(forExecutable: helper), "/Applications/Google Chrome.app")
        XCTAssertEqual(EnergyAttribution.displayName(forBundlePath: "/Applications/Google Chrome.app"), "Google Chrome")
    }

    func testProcessesOutsideBundlesArePooled() {
        XCTAssertEqual(EnergyAttribution.bundlePath(forExecutable: "/usr/libexec/rapportd"), EnergyAttribution.systemKey)
    }

    func testSharesAreSortedAndSumToOne() {
        let shares = EnergyAttribution.shares(of: ["a": 1, "b": 3], limit: 5)
        XCTAssertEqual(shares.map(\.key), ["b", "a"])
        XCTAssertEqual(shares.map(\.share).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(EnergyAttribution.shares(of: [:], limit: 5).isEmpty)
    }
}
