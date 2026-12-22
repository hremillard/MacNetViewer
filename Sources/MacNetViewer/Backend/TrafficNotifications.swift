import AppKit
import Combine
import TrafficCore
import UserNotifications

struct AlertSummary: Identifiable, Equatable, Sendable {
    let id = UUID()
    let title: String
    let body: String
    var date = Date()
    var test = false
    var count = 1

    static var example: Self {
        Self(title: "MacNetViewer test", body: "Notifications for suspicious traffic are enabled.", test: true)
    }

    func request() -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = count > 1 ? "\(title) +\(count - 1) more" : title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "traffic-flags"
        content.userInfo = ["test": test]
        return UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)
    }
}

/// A persistent match stays quiet. Short reconnects, helper processes and
/// changing source ports for the same app and rule share one alert.
struct FlagTracker {
    private struct Key: Hashable {
        let app: String
        let reason: String
    }

    private var lastSeen: [Key: TimeInterval] = [:]
    private let quietPeriod: TimeInterval = 300

    mutating func update(_ connections: [ReviewedFlow], at time: TimeInterval) -> AlertSummary? {
        if !lastSeen.isEmpty {
            lastSeen = lastSeen.filter { time - $0.value < quietPeriod }
        }
        var first: (connection: ReviewedFlow, reason: String)?
        var count = 0
        for connection in connections where connection.flagged {
            for reason in connection.reasons {
                let key = Key(app: connection.id.owner.appID, reason: reason)
                guard lastSeen.updateValue(time, forKey: key) == nil else { continue }
                count += 1
                if first == nil { first = (connection, reason) }
            }
        }
        guard let first else { return nil }
        let socket = first.connection.id
        let name = socket.owner.appName
        let adapter = socket.interface.isEmpty ? "" : " · " + socket.interface
        // Keep IP addresses, executable paths and process IDs out of system notifications.
        return AlertSummary(title: "Flagged traffic · \(name)",
                            body: "\(first.reason)  \(socket.transport)\(adapter)", count: count)
    }
}

@MainActor protocol NotificationDelivery {
    func status() async -> UNAuthorizationStatus
    func authorize() async throws -> Bool
    func send(_ alert: AlertSummary) async throws
}

struct MacNotificationDelivery: NotificationDelivery {
    let center: UNUserNotificationCenter

    func status() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func authorize() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func send(_ alert: AlertSummary) async throws {
        try await center.add(alert.request())
    }
}

@MainActor final class TrafficNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var authorization: UNAuthorizationStatus?
    @Published private(set) var error: String?
    @Published private(set) var busy = false
    @Published private(set) var lastTestSent: Date?
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: Self.preference)
            if !enabled {
                tracker = FlagTracker()
                pending = nil
                error = nil
                lastTestSent = nil
            }
        }
    }

    private static let preference = "notifyOnFlaggedTraffic"
    private let defaults: UserDefaults
    private var delivery: NotificationDelivery?
    private var tracker = FlagTracker()
    private var pending: AlertSummary?
    var onOpen: ((AlertSummary) -> Void)?

    init(defaults: UserDefaults = .standard, delivery: NotificationDelivery? = nil) {
        self.defaults = defaults
        self.delivery = delivery
        enabled = defaults.object(forKey: Self.preference) as? Bool ?? true
        super.init()
    }

    func configure() {
        // The standalone SwiftPM command has no app identity for Notification Center.
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            error = "Open MacNetViewer.app to receive macOS notifications."
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        delivery = MacNotificationDelivery(center: center)
        Task { await refreshPermission() }
    }

    func refreshPermission() async {
        guard let delivery else { return }
        let current = await delivery.status()
        let previous = authorization
        guard previous != current else { return }
        authorization = current
        lastTestSent = nil
        if canDeliver && (previous == .denied || error != nil) {
            // A late grant should let the next sample report still-active flags.
            tracker = FlagTracker()
            error = nil
        }
    }

    private var canDeliver: Bool { authorization == .authorized || authorization == .provisional }

    func observe(_ connections: [ReviewedFlow], at time: TimeInterval) {
        guard enabled, delivery != nil,
              let alert = tracker.update(connections, at: time) else { return }
        enqueue(alert)
    }

    func sendTest() { enqueue(.example) }

    private func enqueue(_ alert: AlertSummary) {
        guard enabled, delivery != nil else { return }
        // While macOS waits for permission, keep one summary instead of
        // delivering a burst of old banners when the user finally responds.
        if pending == nil || pending?.test == true {
            pending = alert
        } else if !alert.test {
            pending?.count += alert.count
        }
        guard !busy else { return }
        busy = true
        Task { await deliverPending() }
    }

    private func deliverPending() async {
        defer { busy = false }
        guard let delivery else { return }
        error = nil
        lastTestSent = nil
        do {
            await refreshPermission()
            if enabled, authorization == .notDetermined {
                do {
                    _ = try await delivery.authorize()
                    await refreshPermission()
                } catch {
                    // The prompt can time out while macOS is applying the grant.
                    await refreshPermission()
                    guard canDeliver else { throw error }
                }
            }
            guard canDeliver else {
                pending = nil
                return
            }
            while enabled, let alert = pending {
                pending = nil
                try await delivery.send(alert)
                if enabled && alert.test { lastTestSent = Date() }
            }
        } catch {
            pending = nil
            self.error = "Couldn’t deliver a notification. " + error.localizedDescription
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        let content = response.notification.request.content
        guard content.userInfo["test"] as? Bool != true else { return }
        let summary = AlertSummary(title: content.title, body: content.body, date: response.notification.date)
        await MainActor.run { self.onOpen?(summary) }
    }
}
