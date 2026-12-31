import Foundation

public struct ReviewRules: Equatable, Sendable {
    public var standard: Bool
    public var watch: Set<Int>
    public var uploadMB: Int

    public init(standard: Bool = true, watch: Set<Int> = [], uploadMB: Int = 10) {
        self.standard = standard
        self.watch = watch
        self.uploadMB = uploadMB
    }

    public static func parsePorts(_ text: String) -> Set<Int>? {
        var ports = Set<Int>()
        for token in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            guard let port = Int(token), (1...65535).contains(port) else { return nil }
            ports.insert(port)
        }
        return ports
    }

    public func review(_ flow: Flow) -> [String] { matches(flow).map(\.reason) }

    fileprivate func matches(_ flow: Flow) -> [(port: Int?, reason: String)] {
        let key = flow.id
        var reasons = [(Int?, String)]()
        for port in Set([key.remote.port, key.local.port].compactMap { $0 }).sorted() where watch.contains(port) {
            reasons.append((port, "Port \(port) is on your watch list."))
        }
        guard !key.loopback else { return reasons }
        if standard {
            if let port = key.remote.port, [21, 23, 4444, 6667, 31337].contains(port) {
                reasons.append((port, "Remote port \(port) is on the built-in watch list."))
            }
            if key.remote.isPublic {
                for port in Set([key.local.port, key.remote.port].compactMap { $0 }).sorted()
                    where [139, 445, 3389, 5900].contains(port) {
                    reasons.append((port, "Port \(port) is often used for file sharing or remote access. The peer has a public address."))
                }
            }
        }
        if uploadMB > 0, flow.rate.up >= Double(uploadMB) * 1_000_000, key.remote.isPublic {
            reasons.append((flow.port, "Upload to a public address reached \(uploadMB) MB/s."))
        }
        return reasons
    }
}

public struct ReviewedFlow: Identifiable, Sendable, Equatable {
    public let flow: Flow
    public let reasons: [String]
    public let flaggedPorts: [Int]
    public init(flow: Flow, rules: ReviewRules) {
        self.flow = flow
        let matches = rules.matches(flow)
        reasons = matches.map(\.reason)
        flaggedPorts = matches.compactMap(\.port)
    }
    public var id: SocketKey { flow.id }
    public var flagged: Bool { !reasons.isEmpty }
    public var status: String {
        if !flow.state.isEmpty { return flow.listening ? "Listening" : flow.state }
        return id.remote.port != nil ? "Connected" : "Unconnected"
    }
    public var searchText: String {
        [id.owner.name, String(id.owner.pid), id.transport, id.interface, id.remote.display,
         id.local.display, status].joined(separator: " ")
    }
}

public struct AppTraffic: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let iconPath: String
    public let connections: [ReviewedFlow]
    public let rate: Throughput
    public let count: Int
    public let processes: Int
    public let ports: [Int]
    public let flaggedPorts: Set<Int>
    public let flagged: Bool

    public var owners: Set<ProcessIdentity> { Set(connections.map(\.id.owner)) }
    /// Why the whole app can't be quit, judged from its listed processes.
    public var protectedReason: String? {
        if owners.contains(where: \.isCritical) { return "This app is protected." }
        let reasons = owners.map(\.protectedReason)
        return reasons.contains(nil) ? nil : reasons.compactMap { $0 }.first
    }

    init(owner: ProcessIdentity, flows: [ReviewedFlow]) {
        id = owner.appID
        name = owner.appName
        iconPath = owner.appPath ?? owner.path
        connections = flows.sorted {
            if $0.flagged != $1.flagged { return $0.flagged }
            if $0.flow.rate.total != $1.flow.rate.total { return $0.flow.rate.total > $1.flow.rate.total }
            if $0.id.owner.pid != $1.id.owner.pid { return $0.id.owner.pid < $1.id.owner.pid }
            if $0.id.local.port != $1.id.local.port { return ($0.id.local.port ?? 0) < ($1.id.local.port ?? 0) }
            if $0.id.remote.address != $1.id.remote.address { return $0.id.remote.address < $1.id.remote.address }
            return $0.searchText < $1.searchText
        }
        rate = flows.reduce(Throughput()) { $0 + $1.flow.rate }
        count = flows.reduce(0) { $0 + $1.flow.count }
        processes = Set(flows.map { $0.id.owner.pid }).count
        flagged = flows.contains(where: \.flagged)
        let marked = connections.flatMap(\.flaggedPorts)
        flaggedPorts = Set(marked)
        var seen = Set<Int>()
        ports = (marked + connections.compactMap { $0.flow.port }).filter { seen.insert($0).inserted }
    }
}

public struct TrafficReport: Sendable {
    public let apps: [AppTraffic]
    public let rate: Throughput
    public let flagged: Int
    public let count: Int
    public let active: Int

    public init(flows: [Flow] = [], interface: String = "", rules: ReviewRules = ReviewRules()) {
        self.init(reviewed: flows.map { ReviewedFlow(flow: $0, rules: rules) }, interface: interface)
    }

    public init(reviewed: [ReviewedFlow], interface: String) {
        var groups = [String: [ReviewedFlow]]()
        for connection in reviewed where interface.isEmpty || connection.id.interface == interface {
            groups[connection.id.owner.appID, default: []].append(connection)
        }
        apps = groups.values.compactMap { group -> AppTraffic? in
            guard let owner = group.first?.id.owner else { return nil }
            return AppTraffic(owner: owner, flows: group)
        }.sorted {
            if $0.rate.total != $1.rate.total { return $0.rate.total > $1.rate.total }
            if $0.name != $1.name { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return $0.id < $1.id
        }
        rate = apps.reduce(Throughput()) { $0 + $1.rate }
        flagged = apps.filter(\.flagged).count
        active = apps.filter { $0.rate.total > 0 }.count
        count = apps.reduce(0) { $0 + $1.count }
    }
}
