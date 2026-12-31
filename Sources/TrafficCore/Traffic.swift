import Foundation
import Darwin

public struct Throughput: Equatable, Sendable {
    public var down: Double
    public var up: Double
    public var total: Double { down + up }
    public init(down: Double = 0, up: Double = 0) {
        self.down = down
        self.up = up
    }
    public static func + (lhs: Self, rhs: Self) -> Self {
        Self(down: lhs.down + rhs.down, up: lhs.up + rhs.up)
    }
    public var direction: String {
        if down > 0 && up > 0 { return "Both" }
        if down > 0 { return "Inbound" }
        return up > 0 ? "Outbound" : "Idle"
    }
}

public struct Endpoint: Hashable, Sendable {
    public let address: String
    public let port: Int?

    // nettop prints IPv4 as address:port and IPv6 as address.port, including scoped addresses.
    public init(_ value: String, ipv6: Bool = false) {
        let separator: Character = ipv6 ? "." : ":"
        if let index = value.lastIndex(of: separator) {
            address = String(value[..<index])
            port = Int(value[value.index(after: index)...])
        } else {
            address = value
            port = nil
        }
    }

    public var display: String {
        let host = address.contains(":") ? "[\(address)]" : address
        return host + ":" + (port.map(String.init) ?? "*")
    }

    public var isLocalhost: Bool {
        address == "::1" || address.hasPrefix("127.") || address.hasPrefix("::ffff:127.")
    }

    // Only use public-address rules for plausible Internet unicast peers.
    public var isPublic: Bool {
        if address.hasPrefix("::ffff:") {
            return Endpoint(String(address.dropFirst(7))).isPublic
        }
        if address.contains(":") {
            var ip = in6_addr()
            guard inet_pton(AF_INET6, address, &ip) == 1 else { return false }
            return withUnsafeBytes(of: ip) { bytes in
                (bytes[0] & 0xe0) == 0x20 && !(bytes[0] == 0x20 && bytes[1] == 1 && bytes[2] == 13 && bytes[3] == 184)
            }
        }
        let octets = address.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4 else { return false }
        let (a,b,c) = (octets[0],octets[1],octets[2])
        return !(a == 0 || a == 10 || a == 127 || a >= 224 ||
                 (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254) ||
                 (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) ||
                 (a == 192 && b == 0 && (c == 0 || c == 2)) || (a == 198 && (18...19).contains(b)) ||
                 (a == 198 && b == 51 && c == 100) || (a == 203 && b == 0 && c == 113))
    }
}

public struct ProcessIdentity: Hashable, Sendable {
    public let pid: Int32
    public let name: String
    public let path: String
    public let uid: uid_t?
    public let started: UInt64?

    public init(pid: Int32, name: String, path: String = "", uid: uid_t? = nil, started: UInt64? = nil) {
        self.pid = pid
        self.name = name
        self.path = path
        self.uid = uid
        self.started = started
    }

    public static func read(_ pid: Int32, fallback: String) -> Self {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_pid == pid else { return Self(pid: pid, name: fallback) }
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        let name = path.isEmpty ? fallback : (path as NSString).lastPathComponent
        return Self(pid: pid, name: name, path: path, uid: info.pbi_uid,
                    started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }

    public var appPath: String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<path.index(before: range.upperBound)])
    }
    public var appID: String { appPath ?? (path.isEmpty ? "name:" + name : path) }
    public var appName: String {
        guard let appPath else { return name }
        return ((appPath as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// The monitor itself and the services macOS needs. An app containing one is never quit as a whole.
    public var isCritical: Bool {
        pid <= 1 || pid == getpid() || ["Finder", "Dock", "WindowServer", "loginwindow",
            "SystemUIServer", "ControlCenter", "launchd", "nettop", "MacNetViewer"].contains(name)
    }

    public var protectedReason: String? {
        if isCritical || uid == 0 { return "This process is protected." }
        guard started != nil, uid != nil, !path.isEmpty else { return "Cannot verify the process identity." }
        guard uid == getuid() else { return "Owned by another account." }
        return nil
    }

    public func canStop(current: Self) -> Bool {
        protectedReason == nil && self == current
    }

    /// Every process whose identity macOS lets this account read, with or without open sockets.
    public static func running() -> [Self] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        // Leave room for processes that start between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard found > 0 else { return [] }
        return pids.prefix(Int(found)).map { read($0, fallback: "") }.filter { !$0.path.isEmpty }
    }

    /// An app bundle owns every process running from inside it. Other executables, such as a shared
    /// interpreter, own only the processes already listed, so unrelated scripts are left alone.
    public static func members(of appID: String, listed: [Self], running: [Self]) -> [Self] {
        let bundled = running.filter { $0.appPath == appID }
        let members = bundled.isEmpty ? running.filter { $0.appID == appID && listed.contains($0) } : bundled
        return members.sorted { $0.pid < $1.pid }
    }
}

public struct SocketKey: Hashable, Sendable {
    public let owner: ProcessIdentity
    public let transport: String
    public let local: Endpoint
    public let remote: Endpoint
    public let interface: String
    public var loopback: Bool { interface.hasPrefix("lo") || local.isLocalhost || remote.isLocalhost }
}

public struct Flow: Identifiable, Sendable, Equatable {
    public let id: SocketKey
    public let state: String
    public let rate: Throughput
    public let count: Int
    public var port: Int? { id.remote.port ?? id.local.port }
    public var listening: Bool { state.lowercased() == "listen" }
}

struct Counters {
    var down: UInt64
    var up: UInt64
    var state: String
    var count = 1
}

struct Snapshot {
    var sockets = [SocketKey: Counters]()
    var owners = Set<ProcessIdentity>()
}

enum NetTopCSV {
    static func isHeader(_ line: String) -> Bool {
        guard line.hasPrefix(",") else { return false }
        let fields = line.split(omittingEmptySubsequences: false) { $0 == "," || $0.isNewline }
        return ["interface", "state", "bytes_in", "bytes_out"].allSatisfy { fields.contains(Substring($0)) }
    }

    static func parse(_ text: String, resolve: (Int32, String) -> ProcessIdentity) -> Snapshot? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return nil }
        let header = first.split(separator: ",", omittingEmptySubsequences: false)
        guard header.first == "", let iface = header.firstIndex(of: "interface"),
              let state = header.firstIndex(of: "state"), let rx = header.firstIndex(of: "bytes_in"),
              let tx = header.firstIndex(of: "bytes_out") else { return nil }
        let last = max(iface,state,rx,tx)
        var owner: ProcessIdentity?
        var sample = Snapshot()
        for line in lines.dropFirst() {
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > last else { owner = nil; continue }
            let first = fields[0]
            if !first.contains("<->") {
                // A command name can itself contain a comma or period.
                owner = nil
                let label = fields.prefix(max(1, fields.count - header.count + 1)).joined(separator: ",")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                guard let split = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: split)...]),
                      pid >= 0 else { continue }
                let process = resolve(pid, String(label[..<split]))
                sample.owners.insert(process)
                owner = process
                continue
            }
            guard let owner, let space = first.firstIndex(of: " "), let arrow = first.range(of: "<->"),
                  space < arrow.lowerBound else { continue }
            let proto = first[..<space]
            guard ["tcp4","tcp6","udp4","udp6"].contains(proto) else { continue }
            let v6 = proto.last == "6"
            let local = Endpoint(String(first[first.index(after: space)..<arrow.lowerBound]), ipv6: v6)
            let remote = Endpoint(String(first[arrow.upperBound...]), ipv6: v6)
            let key = SocketKey(owner: owner, transport: proto.prefix(3).uppercased(),
                                local: local, remote: remote, interface: String(fields[iface]))
            var entry = sample.sockets[key] ?? Counters(down: 0, up: 0, state: String(fields[state]), count: 0)
            entry.count += 1
            entry.down &+= UInt64(fields[rx]) ?? 0
            entry.up &+= UInt64(fields[tx]) ?? 0
            sample.sockets[key] = entry
        }
        return sample
    }
}

public struct Sampler {
    private var previous: Snapshot?
    private var lastTime: TimeInterval = 0
    public init() {}

    public mutating func ingest(_ csv: String, time: TimeInterval,
                                resolve: (Int32, String) -> ProcessIdentity = ProcessIdentity.read) -> [Flow]? {
        guard let current = NetTopCSV.parse(csv, resolve: resolve) else { return nil }
        let elapsed = time - lastTime
        let baseline = previous
        previous = current
        lastTime = time
        return current.sockets.map { key, value in
            var rate = Throughput()
            if let baseline, elapsed > 0 {
                // Interface metadata can arrive after the socket starts. Reuse the counters
                // of a matching socket that moved, never those of a parallel live socket.
                let old = baseline.sockets[key] ?? baseline.sockets.first { prior, _ in
                    prior.owner.pid == key.owner.pid && prior.owner == key.owner &&
                    prior.transport == key.transport && prior.local == key.local &&
                    prior.remote == key.remote && current.sockets[prior] == nil
                }?.value
                // First sample and newly visible processes may contain lifetime totals.
                // Count bytes on a new socket of a known process since the last poll.
                if old != nil || baseline.owners.contains(key.owner) || (key.owner.started.map {
                    Double($0) / 1_000_000 >= Date().timeIntervalSince1970 - elapsed
                } ?? false) {
                    let down = old?.down ?? 0, up = old?.up ?? 0
                    if value.down >= down { rate.down = Double(value.down - down) / elapsed }
                    if value.up >= up { rate.up = Double(value.up - up) / elapsed }
                }
            }
            return Flow(id: key, state: value.state, rate: rate, count: value.count)
        }
    }
}
