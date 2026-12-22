import Foundation
import TrafficCore

/// Keep the network payload separate from the local rows. Never encode a Flow or ProcessIdentity.
struct TrafficSnapshot: Identifiable {
    let id = UUID()
    let date: Date
    let interface: String
    let applications: [AppTraffic]
    let flaggedOnly: Bool

    struct Sample: Encodable {
        let transport: String
        let localPort, remotePort: Int?
        let peer: String
        let listening: Bool
        let downBytesPerSecond, upBytesPerSecond: Double
        let flags: [String]

        init(_ row: ReviewedFlow) {
            transport = row.id.transport
            localPort = row.id.local.port
            remotePort = row.id.remote.port
            peer = row.id.loopback ? "loopback" : row.id.remote.isPublic ? "public" : "other or unknown"
            listening = row.flow.listening
            downBytesPerSecond = row.flow.rate.down.rounded()
            upBytesPerSecond = row.flow.rate.up.rounded()
            flags = row.reasons
        }
    }

    struct Summary: Encodable, Identifiable {
        let id: Int
        let localName: String
        let sockets, flaggedSockets: Int
        let samples: [Sample]
        let version: String?
        let advisories: [Advisory]
        enum CodingKeys: CodingKey { case id, sockets, flaggedSockets, samples, version, advisories }
    }

    struct Review: Encodable {
        let kevPublished, nvdPublished: String?
        let flaggedOnly: Bool
        let totalApps: Int
        let apps: [Summary]

        var preview: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(self) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
    }

    func review(catalogs: Catalogs, onlyFlags requested: Bool) -> Review {
        let onlyFlags = flaggedOnly || requested
        let selected = applications.filter { !onlyFlags || $0.flagged }
        let ordered = selected.filter(\.flagged) + selected.filter { !$0.flagged }
        let rows = ordered.prefix(30).enumerated().map { offset, app -> Summary in
            let flags = app.connections.filter(\.flagged)
            let flows = onlyFlags ? flags : app.connections
            var recent = catalogs.nvd?.matches(app.name, version: nil) ?? []
            let known = catalogs.kev?.matches(app.name, version: nil).prefix(3) ?? []
            var version: String?
            if !recent.isEmpty || !known.isEmpty,
               let path = app.connections.first?.id.owner.appPath,
               let info = CFBundleCopyInfoDictionaryForURL(URL(fileURLWithPath: path) as CFURL) as? [String: Any],
               let release = info["CFBundleShortVersionString"] as? String, VersionRange.numeric(release) {
                version = release
                recent = catalogs.nvd?.matches(app.name, version: release) ?? []
            }
            let matches = Array(recent.prefix(3)) + known
            let flaggedCount = flags.reduce(0) { $0 + $1.flow.count }
            return Summary(id: offset + 1, localName: app.name, sockets: onlyFlags ? flaggedCount : app.count,
                           flaggedSockets: flaggedCount, samples: flows.prefix(5).map(Sample.init),
                           version: matches.isEmpty ? nil : version, advisories: matches)
        }
        return Review(kevPublished: catalogs.kev?.published, nvdPublished: catalogs.nvd?.published,
                      flaggedOnly: onlyFlags, totalApps: selected.count, apps: rows)
    }
}
