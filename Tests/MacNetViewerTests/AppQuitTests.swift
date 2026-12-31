import XCTest
import Darwin
@testable import MacNetViewer
@testable import TrafficCore

@MainActor final class AppQuitTests: XCTestCase {
    private let bundle = "/Applications/Browser.app"
    private func process(_ pid: Int32, _ name: String, in folder: String? = nil, started: UInt64 = 1) -> ProcessIdentity {
        ProcessIdentity(pid: pid, name: name, path: (folder ?? bundle + "/Contents/MacOS") + "/" + name,
                        uid: getuid(), started: started)
    }
    private lazy var main = process(9001, "Browser")
    private lazy var helper = process(9002, "Browser Helper")
    private lazy var other = process(9003, "Editor", in: "/Applications/Editor.app/Contents/MacOS")

    /// Simulated processes. Nothing real is signaled.
    private final class Table {
        var running: [ProcessIdentity]
        var stopped: [(pid: Int32, force: Bool)] = []
        var onStop: (Table, ProcessIdentity) -> Void = { table, target in table.running.removeAll { $0 == target } }
        init(_ running: [ProcessIdentity]) { self.running = running }
    }
    private func quit(_ table: Table, listed: [ProcessIdentity], force: Bool) async -> String? {
        let plan = AppQuit(id: listed[0].appID, name: listed[0].appName, listed: listed, running: table.running)
        return await AppQuitter(running: { table.running }, isApp: { $0.name == "Browser" }, stop: {
            table.stopped.append(($0.pid, $1))
            table.onStop(table, $0)
            return nil
        }, wait: { _ in }).quit(plan, force: force)
    }

    func testForceQuitIncludesHelpersWithoutSocketsAndSparesOtherApps() async {
        let table = Table([main, helper, other])
        let result = await quit(table, listed: [main], force: true)
        XCTAssertNil(result)
        XCTAssertEqual(table.running, [other])
        XCTAssertTrue(table.stopped.allSatisfy(\.force))
    }

    func testForceQuitCatchesRestartedHelper() async {
        let table = Table([main, helper])
        let restarted = process(9010, "Browser Helper", started: 2)
        var once = true
        table.onStop = { table, target in
            table.running.removeAll { $0 == target }
            if once { once = false; table.running.append(restarted) }
        }
        let result = await quit(table, listed: [main], force: true)
        XCTAssertNil(result)
        XCTAssertTrue(table.running.isEmpty)
    }

    func testQuitAsksAppFirstThenEndsLeftoverHelpers() async {
        let table = Table([helper, main])
        let result = await quit(table, listed: [helper], force: false)
        XCTAssertNil(result)
        XCTAssertEqual(table.stopped.map(\.pid), [9001, 9002])
        XCTAssertFalse(table.stopped.contains(where: \.force))
    }

    func testQuitLeavesHelpersAloneWhileAppStaysOpen() async {
        let table = Table([main, helper])
        table.onStop = { _, _ in }
        let result = await quit(table, listed: [main], force: false)
        XCTAssertEqual(result?.contains("still open"), true)
        XCTAssertEqual(table.stopped.map(\.pid), [9001])
    }

    func testQuitSparesReopenedApp() async {
        let table = Table([main, helper])
        let reopened = process(9020, "Browser", started: 3)
        table.onStop = { table, target in
            table.running.removeAll { $0 == target }
            if target.pid == 9001 { table.running.append(reopened) }
        }
        let result = await quit(table, listed: [main], force: false)
        XCTAssertNil(result)
        XCTAssertEqual(table.running, [reopened])
    }

    func testSharedExecutableEndsOnlyListedProcesses() async {
        let listed = process(9030, "python3", in: "/usr/bin"), unrelated = process(9031, "python3", in: "/usr/bin")
        let table = Table([listed, unrelated])
        let result = await quit(table, listed: [listed], force: true)
        XCTAssertNil(result)
        XCTAssertEqual(table.running, [unrelated])
    }

    func testCriticalAppIsRefused() async {
        let folder = "/System/Library/CoreServices/Dock.app/Contents/MacOS"
        let extra = process(9040, "Dock Extra", in: folder)
        let table = Table([process(9041, "Dock", in: folder), extra])
        let result = await quit(table, listed: [extra], force: true)
        XCTAssertNotNil(result)
        XCTAssertTrue(table.stopped.isEmpty)
    }

    func testRunningListIncludesThisProcess() {
        XCTAssertTrue(ProcessIdentity.running().contains(ProcessIdentity.read(getpid(), fallback: "")))
    }
}
