import XCTest
import Darwin
@testable import TrafficCore

final class TrafficTests: XCTestCase {
    private let header = ",interface,state,bytes_in,bytes_out,\n"
    private func mock(_ pid: Int32, _ name: String) -> ProcessIdentity {
        let path = name.hasPrefix("Browser") ? "/Applications/Browser.app/Contents/MacOS/" + name : "/bin/" + name
        return ProcessIdentity(pid: pid, name: name, path: path, uid: 501, started: 100)
    }

    func testRatesAndReset() throws {
        var sampler = Sampler()
        func sample(_ down: Int, _ up: Int) -> String {
            header + "App.1,,,0,0,\ntcp4 10.0.0.1:300<->8.8.8.8:443,en0,Established,\(down),\(up),\n"
        }
        let first = try XCTUnwrap(sampler.ingest(sample(500, 200), time: 1, resolve: mock))
        XCTAssertEqual(first.first?.rate.total, 0)
        let next = try XCTUnwrap(sampler.ingest(sample(700, 400), time: 3, resolve: mock))
        XCTAssertEqual(next.first?.rate, Throughput(down: 100, up: 100))
        XCTAssertEqual(next.first?.rate.direction, "Both")
        let reset = try XCTUnwrap(sampler.ingest(sample(7, 600), time: 4, resolve: mock))
        XCTAssertEqual(reset.first?.rate.direction, "Outbound")
        XCTAssertEqual(reset.first?.rate.total, 200)
    }

    func testIPv6DuplicatesAndBadRows() throws {
        var sampler = Sampler()
        let csv = header + """
        com.app.name.2,,,90,99,
        tcp6 fe80::23%en12.60001<->2606:4700:4700::1111.443,en12,Established,32,12,
        udp6 *.*<->*.*,,,,,
        udp6 *.*<->*.*,,,,,
        invalid,,,1,2,
        tcp4 *:4444<->*:*,en0,Listen,,,
        """
        let flows = try XCTUnwrap(sampler.ingest(csv, time: 0, resolve: mock))
        XCTAssertEqual(flows.count, 2)
        let tcp = try XCTUnwrap(flows.first { $0.id.transport == "TCP" })
        XCTAssertEqual(tcp.id.local.display, "[fe80::23%en12]:60001")
        XCTAssertEqual(tcp.id.remote.port, 443)
        XCTAssertTrue(tcp.id.remote.isPublic)
        XCTAssertEqual(tcp.id.owner.name, "com.app.name")
        XCTAssertEqual(flows.first { $0.id.transport == "UDP" }?.count, 2)
        XCTAssertNil(sampler.ingest("nettop: failed", time: 1, resolve: mock))
    }

    func testRankingAndInterfaces() throws {
        var sampler = Sampler()
        let start = header + "Browser.10,,,0,0,\nBrowser Helper.15,,,0,0,\nEditor.16,,,0,0,\n"
        _ = sampler.ingest(start, time: 5, resolve: mock)
        let current = header + """
        Editor.16,,,110,0,
        tcp4 *:60101<->1.1.1.1:443,en0,Established,110,0,
        Browser.10,,,25,50,
        udp4 *:60813<->1.1.1.1:53,en12,,25,50,
        Browser Helper.15,,,10,60,
        tcp4 *:51121<->1.1.1.1:23,en0,Established,10,60,
        """
        let flows = try XCTUnwrap(sampler.ingest(current, time: 6, resolve: mock))
        let report = TrafficReport(flows: flows)
        XCTAssertEqual(report.apps.map(\.name), ["Browser", "Editor"])
        XCTAssertEqual(report.apps[0].processes, 2)
        XCTAssertEqual(report.apps[0].rate.total, 145)
        XCTAssertEqual(report.flagged, 1)
        XCTAssertEqual(report.apps[0].flaggedPorts, [23])
        let en0 = TrafficReport(flows: flows, interface: "en0")
        XCTAssertEqual(en0.apps[0].name, "Editor")
        XCTAssertEqual(en0.rate.total, 180)
    }

    func testRulesAndAddressScope() throws {
        var sampler = Sampler()
        let csv = header + """
        App.45,,,0,0,
        tcp4 *:2000<->192.168.0.1:445,en0,Established,12,44,
        tcp4 *:2001<->8.8.8.8:445,en0,Established,12,44,
        tcp4 127.0.0.1:2002<->127.0.0.1:23,lo0,Established,12,44,
        tcp4 *:2003<->8.8.8.8:443,en0,Established,12,44,
        """
        let flows = try XCTUnwrap(sampler.ingest(csv, time: 14, resolve: mock))
        let rules = ReviewRules()
        XCTAssertEqual(flows.filter { !rules.review($0).isEmpty }.count, 1)
        let watched = ReviewRules(standard: false, watch: [445, 23])
        XCTAssertEqual(flows.filter { !watched.review($0).isEmpty }.count, 3)
        let upload = try XCTUnwrap(sampler.ingest(csv.replacingOccurrences(of: ",12,44,", with: ",12,20000000,"), time: 15, resolve: mock))
        XCTAssertEqual(upload.filter { !rules.review($0).isEmpty }.count, 2)
        XCTAssertEqual(ReviewRules.parsePorts("443, 53  53"), [53, 443])
        XCTAssertNil(ReviewRules.parsePorts("0, 65536"))
        XCTAssertNil(ReviewRules.parsePorts("tcp"))
        XCTAssertFalse(Endpoint("::ffff:192.168.1.1", ipv6: true).isPublic)
    }

    func testProcessGuards() {
        let own = ProcessIdentity.read(getpid(), fallback: "Test")
        XCTAssertFalse(own.canStop(current: own))
        let original = ProcessIdentity(pid: 3350, name: "Editor", path: "/bin/editor", uid: getuid(), started: 35)
        let reused = ProcessIdentity(pid: 3350, name: "Editor", path: "/bin/editor", uid: getuid(), started: 39)
        XCTAssertFalse(original.canStop(current: reused))
        XCTAssertFalse(ProcessIdentity(pid: 400, name: "unverified").canStop(current: original))
        XCTAssertFalse(ProcessIdentity(pid: 1, name: "launchd").canStop(current: original))
        if getuid() != 0 { XCTAssertTrue(original.canStop(current: original)) }
    }
}

extension TrafficTests {
    func testSocketMovesBetweenAdapters() throws {
        var sampler = Sampler()
        let csv = header + "App.22,,,0,0,\ntcp4 *:61599<->1.1.1.1:443,en0,Established,9000000,20000,\n"
        _ = sampler.ingest(csv, time: 1, resolve: mock)
        let moved = csv.replacingOccurrences(of: "en0", with: "en12")
            .replacingOccurrences(of: "9000000", with: "9000020")
        let flows = try XCTUnwrap(sampler.ingest(moved, time: 2, resolve: mock))
        XCTAssertEqual(flows.first?.rate, Throughput(down: 20, up: 0))
        let app = try XCTUnwrap(TrafficReport(flows: flows, rules: ReviewRules(watch: [61599])).apps.first)
        XCTAssertEqual(app.ports.first, 61599)
        XCTAssertEqual(app.flaggedPorts, [61599])
    }
}
