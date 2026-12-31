import AppKit
import SwiftUI
import SystemConfiguration
import TrafficCore

struct HistoryPoint {
    let time: TimeInterval
    var rates: [String: Throughput] = [:]
    init(time: TimeInterval, flows: [Flow]) {
        self.time = time
        for flow in flows {
            rates[""] = (rates[""] ?? Throughput()) + flow.rate
            if !flow.id.interface.isEmpty {
                rates[flow.id.interface] = (rates[flow.id.interface] ?? Throughput()) + flow.rate
            }
        }
    }
}

struct InterfaceCatalog {
    var names: [String: String] = [:]
    static func load() -> Self {
        var result = Self()
        for item in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            guard let id = SCNetworkInterfaceGetBSDName(item) as String?,
                  let display = SCNetworkInterfaceGetLocalizedDisplayName(item) as String? else { continue }
            result.names[id] = display
        }
        result.names["lo0"] = "Loopback"
        return result
    }
    func title(_ id: String) -> String {
        if id.isEmpty { return "All interfaces" }
        if let name = names[id] { return name.hasSuffix("(\(id))") ? name : "\(name) (\(id))" }
        return id
    }
}

@MainActor final class Monitor: ObservableObject {
    let notifications = TrafficNotifications()
    let analyzer = AnalyzerSession()
    @Published var selectedAlert: AlertSummary?
    @Published private(set) var report = TrafficReport()
    @Published private(set) var paused = false
    @Published private(set) var error: String?
    @Published private(set) var updated: Date?
    @Published private(set) var catalog = InterfaceCatalog()
    @Published private(set) var interfaces: [String] = []
    @Published var interface = "" { didSet { refresh() } }
    @Published var bits = UserDefaults.standard.bool(forKey: "bits") {
        didSet { UserDefaults.standard.set(bits, forKey: "bits") }
    }
    @Published var showMenuBarSpeeds = UserDefaults.standard.object(forKey: "showMenuBarSpeeds") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showMenuBarSpeeds, forKey: "showMenuBarSpeeds") }
    }
    @Published var interval = UserDefaults.standard.integer(forKey: "interval").clampedInterval {
        didSet {
            UserDefaults.standard.set(interval, forKey: "interval")
            if !paused { start() }
        }
    }
    @Published var rules = ReviewRules(
        standard: !UserDefaults.standard.bool(forKey: "noStandard"),
        watch: ReviewRules.parsePorts(UserDefaults.standard.string(forKey: "ports") ?? "") ?? [],
        uploadMB: UserDefaults.standard.object(forKey: "threshold") as? Int ?? 10
    ) {
        didSet {
            UserDefaults.standard.set(!rules.standard, forKey: "noStandard")
            UserDefaults.standard.set(portText, forKey: "ports")
            UserDefaults.standard.set(rules.uploadMB, forKey: "threshold")
            refresh()
        }
    }

    private(set) var history: [HistoryPoint] = []
    private var sampler: LiveSampler?
    private var flows: [Flow] = []
    var portText: String { rules.watch.sorted().map(String.init).joined(separator: ", ") }
    var status: String {
        if error != nil { return "Offline" }
        if paused { return "Paused" }
        return updated == nil ? "Starting" : "Live"
    }
    var statusColor: Color {
        if error != nil { return .red }
        return paused || updated == nil ? .orange : Palette.green
    }

    init() {
        start()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let inventory = InterfaceCatalog.load()
            DispatchQueue.main.async { [weak self] in
                self?.catalog = inventory
                self?.refresh()
            }
        }
    }

    func start() {
        sampler?.stop()
        paused = false
        error = nil
        updated = nil
        flows = []
        history.removeAll()
        refresh()
        let source = LiveSampler()
        sampler = source
        source.start(interval: interval) { [weak self, weak source] event in
            DispatchQueue.main.async { [weak self, weak source] in
                guard let self, let source, source === self.sampler else { return }
                switch event {
                case let .sample(flows, time):
                    self.flows = flows
                    self.history.append(HistoryPoint(time: time, flows: flows))
                    self.history.removeAll { time - $0.time > 900 }
                    self.updated = Date()
                    self.refresh(sampleTime: time)
                case let .failure(message):
                    self.error = message
                    self.flows = []
                    self.updated = nil
                    self.history.removeAll()
                    self.refresh()
                }
            }
        }
    }

    private func refresh(sampleTime: TimeInterval? = nil) {
        let available = Set(flows.map { $0.id.interface }).union(catalog.names.keys).union([interface])
            .filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if interfaces != available { interfaces = available }
        // Review each socket once. Interface and search filters affect only the display.
        let reviewed = flows.map { ReviewedFlow(flow: $0, rules: rules) }
        report = TrafficReport(reviewed: reviewed, interface: interface)
        if let sampleTime { notifications.observe(reviewed, at: sampleTime) }
    }

    func shutdown() {
        sampler?.stop()
        sampler = nil
    }

    func toggle() {
        if paused || error != nil { start() }
        else { shutdown(); paused = true }
    }

    func stopProcess(_ identity: ProcessIdentity, force: Bool) -> String? {
        if let reason = identity.protectedReason { return reason }
        let current = ProcessIdentity.read(identity.pid, fallback: identity.name)
        guard identity.canStop(current: current) else {
            return "That process has ended or changed identity. No signal was sent."
        }
        if !force, let app = NSRunningApplication(processIdentifier: identity.pid), app.activationPolicy == .regular {
            return app.terminate() ? nil : "The app declined the quit request."
        }
        if Darwin.kill(identity.pid, force ? SIGKILL : SIGTERM) == 0 { return nil }
        return String(cString: strerror(errno))
    }

    func planQuit(_ app: AppTraffic) -> AppQuit {
        // Use every adapter's sockets, not only those the interface filter shows.
        let listed = Set(flows.map(\.id.owner)).union(app.owners).filter { $0.appID == app.id }
        return AppQuit(id: app.id, name: app.name, listed: Array(listed), running: ProcessIdentity.running())
    }

    func quitApp(_ quit: AppQuit, force: Bool) async -> String? {
        await AppQuitter(
            running: ProcessIdentity.running,
            isApp: { NSRunningApplication(processIdentifier: $0.pid)?.activationPolicy == .regular },
            stop: { self.stopProcess($0, force: $1) },
            wait: { try? await Task.sleep(for: $0) }
        ).quit(quit, force: force)
    }
}

private extension Int {
    var clampedInterval: Int { [1,2,5].contains(self) ? self : 1 }
}

struct Speed {
    let value: String
    let unit: String
    var text: String { "\(value) \(unit)" }

    init(_ bytes: Double, bits: Bool) {
        var number = bits ? bytes * 8 : bytes
        let units = bits ? ["b/s","Kb/s","Mb/s","Gb/s","Tb/s"] : ["B/s","KB/s","MB/s","GB/s","TB/s"]
        var index = 0
        while number >= 999.5 && index < units.count - 1 {
            number /= 1000
            index += 1
        }
        unit = units[index]
        let precision = index == 0 || number >= 100 ? 0 : (number >= 10 ? 1 : 2)
        value = String(format: "%.*f", precision, number)
    }
}
