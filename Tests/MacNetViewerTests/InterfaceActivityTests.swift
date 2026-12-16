import XCTest
@testable import MacNetViewer

final class InterfaceActivityTests: XCTestCase {
    private func point(_ time: Double, down: Double = 0, up: Double = 0) -> HistoryPoint {
        var point = HistoryPoint(time: time, flows: [])
        point.rates["en0"] = .init(down: down, up: up)
        return point
    }

    func testNoReadingUntilSecondSample() {
        for history in [[], [point(1)]] {
            let activity = InterfaceActivity(history: history, interface: "en0")
            XCTAssertNil(activity.rate)
            XCTAssertTrue(activity.levels.isEmpty)
        }
    }

    func testCombinedRatesScaleIndependentlyAndPreserveGaps() {
        var latest = point(4, up: 50)
        latest.rates["en12"] = .init(down: 10_000)
        let history = [point(1), point(2, down: 80, up: 20), HistoryPoint(time: 3, flows: []), latest]
        XCTAssertEqual(InterfaceActivity(history: history, interface: "en0").levels, [0, 1, 0, 0.5])
        XCTAssertEqual(InterfaceActivity(history: history, interface: "en12").levels, [0, 0, 0, 1])
    }

    func testIdleAndMissingAdaptersClearPreviousActivity() {
        for latest in [point(3), HistoryPoint(time: 3, flows: [])] {
            let history = [point(1), point(2, down: 200), latest]
            let activity = InterfaceActivity(history: history, interface: "en0")
            XCTAssertEqual(activity.rate?.total, 0)
            XCTAssertTrue(activity.levels.isEmpty)
            XCTAssertEqual(activity.summary(bits: false, paused: false), "Idle")
        }
    }

    func testOldPeakRollsOutAndReadingsRespectUnitsAndPause() {
        let recent = (1...InterfaceActivity.sampleCount).map { point(Double($0), down: 10, up: 5) }
        let activity = InterfaceActivity(history: [point(0, down: 9999)] + recent, interface: "en0")
        XCTAssertEqual(activity.levels, Array(repeating: 1, count: recent.count))
        XCTAssertEqual(activity.summary(bits: false, paused: false), "↓ 10 B/s  ↑ 5 B/s")
        XCTAssertEqual(activity.summary(bits: true, paused: true), "Paused · ↓ 80 b/s  ↑ 40 b/s")
    }
}
