import XCTest
@testable import MacWake

final class SoCActivityMathTests: XCTestCase {
    func testEnergyUnitsConvertToJoules() {
        XCTAssertEqual(SoCActivityMath.joules(15_740_000_000, unit: "nJ") ?? 0, 15.74, accuracy: 1e-9)
        XCTAssertEqual(SoCActivityMath.joules(2_500, unit: "mJ") ?? 0, 2.5, accuracy: 1e-9)
        XCTAssertEqual(SoCActivityMath.joules(3_000_000, unit: "uJ") ?? 0, 3, accuracy: 1e-9)
        XCTAssertNil(SoCActivityMath.joules(1, unit: "W"))
    }

    func testAllTimeInTheIdleStateIsZeroActivity() {
        XCTAssertEqual(SoCActivityMath.activeShare(residency: [(state: "VMIN", time: 50_000)], idleState: "VMIN"), 0)
    }

    func testTimeOutsideTheIdleStateCountsAsActive() {
        // Measured on an M5 under a Vision workload: about 90% of the interval above VMIN.
        let residency = [(state: "VMIN", time: Int64(4_958_888)), (state: "VNOM", time: Int64(1_540_100)),
                         (state: "VMAX", time: Int64(25_785_244)), (state: "VOVD", time: Int64(18_007_435))]
        XCTAssertEqual(SoCActivityMath.activeShare(residency: residency, idleState: "VMIN") ?? 0, 0.901, accuracy: 0.001)
    }

    func testStateNamesArePaddedInIOReport() {
        let residency = [(state: " VMIN", time: Int64(1)), (state: " VMAX", time: Int64(3))]
        XCTAssertEqual(SoCActivityMath.activeShare(residency: residency, idleState: "VMIN") ?? 0, 0.75, accuracy: 1e-9)
    }

    func testNoResidencyIsUnknown() {
        XCTAssertNil(SoCActivityMath.activeShare(residency: [], idleState: "VMIN"))
    }
}
