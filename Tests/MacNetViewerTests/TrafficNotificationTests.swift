import XCTest
import UserNotifications
import TrafficCore
@testable import MacNetViewer

final class TrafficNotificationTests: XCTestCase {
    private func socket(name: String = "Viewer", port: Int = 23, local: Int = 50001,
                        upload: Int = 0, rules: ReviewRules = ReviewRules()) throws -> ReviewedFlow {
        var sampler = Sampler()
        let csv = """
        ,interface,state,bytes_in,bytes_out,
        \(name).728,,,0,0,
        tcp4 10.1.2.3:\(local)<->1.1.1.1:\(port),en12,Established,0,
        """
        func process(_ pid: Int32, _ name: String) -> ProcessIdentity {
            ProcessIdentity(pid: pid, name: name, path: "/Applications/\(name).app/Contents/MacOS/\(name)")
        }
        _ = sampler.ingest(csv + "0,", time: 1, resolve: process)
        let flow = try XCTUnwrap(sampler.ingest(csv + "\(upload),", time: 2, resolve: process)?.first)
        return ReviewedFlow(flow: flow, rules: rules)
    }

    func testNoAlertForUnflaggedTrafficOrDisabledRules() throws {
        var tracker = FlagTracker()
        let clean = try socket(port: 443)
        let ignored = try socket(rules: ReviewRules(standard: false))
        XCTAssertNil(tracker.update([clean, ignored], at: 1))
    }

    func testOnePerAppAndRuleAcrossReconnectionsAndLongRunningFlags() throws {
        var tracker = FlagTracker()
        let first = try socket()
        let reconnected = try socket(local: 50002)
        let alert = try XCTUnwrap(tracker.update([first, reconnected], at: 0))
        XCTAssertEqual(alert.count, 1)
        for time in 1...610 {
            XCTAssertNil(tracker.update([reconnected], at: Double(time)))
        }
        XCTAssertNil(tracker.update([], at: 611))
        XCTAssertNil(tracker.update([first], at: 890))
        XCTAssertNotNil(tracker.update([first], at: 1191))
    }

    func testDifferentRulesAndAppsAreGroupedAndBannerIsPrivate() throws {
        var tracker = FlagTracker()
        let builtIn = try socket()
        let watched = try socket(port: 8080, rules: ReviewRules(watch: [8080]))
        let second = try socket(name: "Editor")
        let notice = try XCTUnwrap(tracker.update([builtIn, watched, second], at: 1))
        XCTAssertEqual(notice.count, 3)
        let request = notice.request()
        XCTAssertNil(request.trigger)
        XCTAssertTrue(request.content.title.contains("Viewer"))
        XCTAssertTrue(request.content.title.contains("+2 more"))
        XCTAssertTrue(request.content.body.contains("23"))
        XCTAssertTrue(request.content.body.contains("TCP"))
        XCTAssertTrue(request.content.body.contains("en12"))
        for value in ["10.1.2.3", "1.1.1.1", "/Applications", "728"] {
            XCTAssertFalse((request.content.title + request.content.body + request.content.userInfo.description).contains(value))
        }
        XCTAssertNil(tracker.update([watched, second], at: 2))
    }

    func testUploadAlertIgnoresDashboardFilter() throws {
        let connection = try socket(port: 443, upload: 11_000_000)
        XCTAssertEqual(TrafficReport(reviewed: [connection], interface: "en0").flagged, 0)
        var tracker = FlagTracker()
        let notice = try XCTUnwrap(tracker.update([connection], at: 10))
        XCTAssertTrue(notice.body.contains("10 MB/s"))
    }

    @MainActor private final class Recorder: NotificationDelivery {
        var permission = UNAuthorizationStatus.notDetermined
        var requests = 0
        var sent = [AlertSummary]()
        var fail = false
        var statusOnPromptError: UNAuthorizationStatus?
        func status() async -> UNAuthorizationStatus { permission }
        func authorize() async throws -> Bool {
            requests += 1
            if let statusOnPromptError {
                permission = statusOnPromptError
                throw CocoaError(.userCancelled)
            }
            permission = .authorized
            return true
        }
        func send(_ alert: AlertSummary) async throws {
            if fail { throw CocoaError(.fileWriteNoPermission) }
            sent.append(alert)
        }
    }

    @MainActor private func waitUntilIdle(_ notifications: TrafficNotifications) async {
        for _ in 0..<1000 {
            if !notifications.busy { return }
            await Task.yield()
        }
        XCTFail("Notification queue did not drain")
    }

    @MainActor func testPermissionOnFirstFlagAndPreferencePersists() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = Recorder()
        let notifier = TrafficNotifications(defaults: defaults, delivery: recorder)
        notifier.observe([try socket(port: 443)], at: 1)
        XCTAssertFalse(notifier.busy)
        XCTAssertEqual(recorder.requests, 0)
        notifier.observe([try socket()], at: 2)
        notifier.observe([try socket(port: 21)], at: 3)
        await waitUntilIdle(notifier)
        XCTAssertEqual(recorder.requests, 1)
        XCTAssertEqual(recorder.sent.count, 1)
        XCTAssertEqual(recorder.sent.first?.count, 2)
        notifier.enabled = false
        let reopened = TrafficNotifications(defaults: defaults, delivery: recorder)
        XCTAssertFalse(reopened.enabled)
        reopened.observe([try socket()], at: 5)
        XCTAssertFalse(reopened.busy)
        reopened.enabled = true
        reopened.observe([try socket()], at: 6)
        await waitUntilIdle(reopened)
        XCTAssertEqual(recorder.sent.count, 2)
        XCTAssertEqual(recorder.requests, 1)
    }

    @MainActor func testDeniedThenAllowedAndFailedTestNotification() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let recorder = Recorder()
        recorder.permission = .denied
        let notifier = TrafficNotifications(defaults: defaults, delivery: recorder)
        notifier.observe([try socket()], at: 1)
        await waitUntilIdle(notifier)
        XCTAssertTrue(recorder.sent.isEmpty)
        XCTAssertEqual(recorder.requests, 0)
        XCTAssertEqual(notifier.authorization, .denied)
        recorder.permission = .authorized
        await notifier.refreshPermission()
        notifier.observe([try socket()], at: 2)
        await waitUntilIdle(notifier)
        XCTAssertEqual(recorder.sent.count, 1)
        recorder.fail = true
        notifier.sendTest()
        await waitUntilIdle(notifier)
        XCTAssertNotNil(notifier.error)
        XCTAssertNil(notifier.lastTestSent)
        recorder.fail = false
        notifier.sendTest()
        await waitUntilIdle(notifier)
        XCTAssertTrue(recorder.sent.last?.test == true)
        XCTAssertNotNil(notifier.lastTestSent)
        XCTAssertNil(notifier.error)
    }

    @MainActor func testPromptErrorWithImmediateOrDelayedGrant() async throws {
        for outcome in [UNAuthorizationStatus.authorized, .notDetermined] {
            let suite = UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let recorder = Recorder()
            recorder.statusOnPromptError = outcome
            let notifier = TrafficNotifications(defaults: defaults, delivery: recorder)
            let flow = try socket()
            notifier.observe([flow], at: 1)
            await waitUntilIdle(notifier)
            if outcome == .notDetermined {
                XCTAssertNotNil(notifier.error)
                XCTAssertTrue(recorder.sent.isEmpty)
                recorder.permission = .authorized
                await notifier.refreshPermission()
            }
            XCTAssertNil(notifier.error)
            notifier.observe([flow], at: 2)
            await waitUntilIdle(notifier)
            XCTAssertEqual(recorder.sent.count, 1)
            XCTAssertEqual(recorder.requests, 1)
            XCTAssertNil(notifier.lastTestSent)
        }
    }
}
