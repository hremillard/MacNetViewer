import XCTest
@testable import TrafficCore

final class FeedReaderTests: XCTestCase {
    private let header = ",interface,state,bytes_in,bytes_out,\n"
    private let owner = "Backup.50,,,0,0,\n"

    private func socket(_ port: Int, up: Int) -> String {
        "tcp4 10.0.0.9:\(port)<->8.8.8.8:443,en0,Established,0,\(up),\n"
    }

    private func reader() -> FeedReader {
        FeedReader(interval: 1) { ProcessIdentity(pid: $0, name: $1, path: "/bin/" + $1, uid: 501, started: 1) }
    }

    private func uploads(_ output: FeedReader.Output?) throws -> [Int: Double] {
        guard case let .sample(flows, _)? = output else {
            XCTFail("Expected a sample")
            return [:]
        }
        XCTAssertTrue(flows.allSatisfy { ReviewRules().review($0).isEmpty })
        return Dictionary(uniqueKeysWithValues: flows.map { ($0.id.local.port ?? 0, $0.rate.up) })
    }

    func testPauseInsideSampleKeepsBaselineAndDoesNotFlagOldTraffic() throws {
        var reader = reader()
        let start = header + owner + socket(1, up: 100)
        let rest = socket(2, up: 5_000_000_000)
        XCTAssertTrue(reader.receive((start + rest).utf8, at: 1).isEmpty)
        XCTAssertEqual(try uploads(reader.quiet()), [1: 0, 2: 0])
        XCTAssertFalse(reader.pending)

        XCTAssertTrue(reader.receive(start.utf8, at: 2).isEmpty)
        XCTAssertEqual(try uploads(reader.quiet()), [1: 0])
        XCTAssertTrue(reader.receive(rest.utf8, at: 2.5).isEmpty)
        XCTAssertTrue(reader.pending)
        XCTAssertNil(reader.quiet())

        let next = header + owner + socket(1, up: 200) + socket(2, up: 5_000_000_300)
        XCTAssertTrue(reader.receive(next.utf8, at: 3).isEmpty)
        XCTAssertEqual(try uploads(reader.quiet()), [1: 100, 2: 300])
    }

    func testLateRowsRunIntoNextHeader() throws {
        var reader = reader()
        let start = header + owner + socket(1, up: 100)
        let rest = socket(2, up: 5_000_000_000)
        _ = reader.receive(start.utf8, at: 1)
        _ = reader.quiet()
        XCTAssertTrue(reader.receive((rest + start + rest).utf8, at: 2).isEmpty)
        XCTAssertEqual(try uploads(reader.quiet()), [1: 0, 2: 0])
    }

    func testPauseInsideLineAndAfterHeaderWaitsForMore() throws {
        var reader = reader()
        _ = reader.receive(header.utf8, at: 1)
        XCTAssertNil(reader.quiet())
        let rows = owner + socket(1, up: 100)
        _ = reader.receive(rows.utf8.dropLast(9), at: 1.3)
        XCTAssertNil(reader.quiet())
        _ = reader.receive(rows.utf8.suffix(9), at: 1.6)
        XCTAssertEqual(try uploads(reader.quiet()), [1: 0])
    }

    func testQueuedSamplesAreNotMergedOrRated() throws {
        var reader = reader()
        func sample(_ up: Int) -> String { header + owner + socket(1, up: up) }
        _ = reader.receive(sample(5_000_000_000).utf8, at: 1)
        _ = reader.quiet()
        // Two samples taken seconds apart are read a few milliseconds apart.
        XCTAssertTrue(reader.receive(sample(5_000_001_000).utf8, at: 2).isEmpty)
        let queued = reader.receive(sample(5_030_000_000).utf8, at: 2.01)
        XCTAssertEqual(queued.count, 1)
        XCTAssertEqual(try uploads(queued.first), [1: 1000])
        XCTAssertNil(reader.quiet())
        _ = reader.receive(sample(5_030_000_505).utf8, at: 3.02)
        XCTAssertEqual(try uploads(reader.quiet())[1] ?? 0, 500, accuracy: 0.01)
    }

    func testOutputWithoutHeaderIsUnreadable() throws {
        var reader = reader()
        _ = reader.receive("nettop: failed\n".utf8, at: 1)
        XCTAssertTrue(reader.pending)
        guard case .unreadable? = reader.quiet() else { return XCTFail("Expected an unreadable feed") }

        reader = self.reader()
        _ = reader.receive(("nettop: warning\n" + header + owner + socket(1, up: 100)).utf8, at: 1)
        XCTAssertEqual(try uploads(reader.quiet()), [1: 0])
    }
}
