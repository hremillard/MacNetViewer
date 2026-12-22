import Foundation
import zlib

struct Advisory: Encodable, Identifiable {
    let id: String
    let source: String
    let date: String
    let product: String
    let summary: String
    let versions: VersionRange?

    var url: URL { URL(string: "https://nvd.nist.gov/vuln/detail/" + id)! }
}

struct VersionRange: Codable {
    var versionStartIncluding: String?
    var versionStartExcluding: String?
    var versionEndIncluding: String?
    var versionEndExcluding: String?
    var exact: String?

    // Compare only simple numeric releases. Preserve uncertainty for vendor-specific formats.
    func includes(_ version: String?) -> Bool? {
        guard let version, Self.numeric(version) else { return nil }
        let bounds = [exact, versionStartIncluding, versionStartExcluding, versionEndIncluding,
                      versionEndExcluding].compactMap { $0 }
        guard !bounds.isEmpty, bounds.allSatisfy(Self.numeric) else { return nil }
        func compare(_ bound: String) -> ComparisonResult { version.compare(bound, options: .numeric) }
        if let exact, compare(exact) != .orderedSame { return false }
        if let versionStartIncluding, compare(versionStartIncluding) == .orderedAscending { return false }
        if let versionStartExcluding, compare(versionStartExcluding) != .orderedDescending { return false }
        if let versionEndIncluding, compare(versionEndIncluding) == .orderedDescending { return false }
        if let versionEndExcluding, compare(versionEndExcluding) != .orderedAscending { return false }
        return true
    }

    static func numeric(_ text: String) -> Bool {
        text.count <= 64 && text.wholeMatch(of: #/[0-9]+(?:\.[0-9]+)*/#) != nil
    }
}

struct AdvisoryFeed {
    let published: String
    let count: Int
    private var index = [String: [Advisory]]()

    private init(published: String, count: Int) throws {
        guard count > 0, published.prefix(10).wholeMatch(of: #/[0-9]{4}-[0-9]{2}-[0-9]{2}/#) != nil
        else { throw AnalyzerError.feed }
        self.published = String(published.prefix(10))
        self.count = count
    }

    private static func key(_ name: String) -> String {
        name.lowercased().split { " _-".contains($0) }.joined(separator: " ")
    }

    private mutating func add(id: String, source: String, date: String, vendor: String,
                              product: String, summary: String, versions: VersionRange? = nil) {
        guard id.wholeMatch(of: #/CVE-[0-9]{4}-[0-9]{4,12}/#) != nil,
              !product.isEmpty, product.count <= 100, vendor.count <= 100 else { return }
        let entry = Advisory(id: id, source: source, date: String(date.prefix(10)),
                             product: "\(vendor) \(product)", summary: String(summary.prefix(300)),
                             versions: versions)
        for name in Set([Self.key(product), Self.key(entry.product)]) {
            index[name, default: []].append(entry)
        }
    }

    func matches(_ name: String, version: String?) -> [Advisory] {
        let candidates = index[Self.key(name)] ?? []
        var seen = Set<String>()
        return candidates.sorted { $0.date == $1.date ? $0.id > $1.id : $0.date > $1.date }
            .filter { $0.versions?.includes(version) != false && seen.insert($0.id).inserted }
    }

    static func kev(_ data: Data) throws -> Self {
        struct Catalog: Decodable {
            struct Record: Decodable {
                let cveID, dateAdded, vendorProject, product, vulnerabilityName: String
            }
            let dateReleased: String
            let vulnerabilities: [Record]
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        var feed = try Self(published: catalog.dateReleased, count: catalog.vulnerabilities.count)
        for item in catalog.vulnerabilities {
            feed.add(id: item.cveID, source: "CISA KEV", date: item.dateAdded, vendor: item.vendorProject,
                     product: item.product, summary: item.vulnerabilityName)
        }
        return feed
    }

    static func nvd(_ data: Data) throws -> Self {
        struct Catalog: Decodable {
            struct Record: Decodable { let cve: NVDRecord }
            let timestamp: String
            let vulnerabilities: [Record]
        }
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        var feed = try Self(published: catalog.timestamp, count: catalog.vulnerabilities.count)
        for record in catalog.vulnerabilities {
            let cve = record.cve
            guard cve.vulnStatus != "Rejected", let configs = cve.configurations else { continue }
            let summary = cve.descriptions.first { $0.lang == "en" }?.value ?? ""
            for config in configs where config.supportsMac {
                for node in config.nodes where node.negate != true {
                    for match in node.cpeMatch where match.vulnerable {
                        let parts = match.criteria.components(separatedBy: ":")
                        guard parts.count == 13, parts.prefix(3) == ["cpe", "2.3", "a"],
                              ["*", "macos", "mac_os_x"].contains(parts[10]) else { continue }
                        var range = match.range
                        if parts[5] != "*" { range.exact = parts[5] }
                        feed.add(id: cve.id, source: "NVD recent", date: cve.published, vendor: parts[3],
                                 product: parts[4], summary: summary, versions: range)
                    }
                }
            }
        }
        return feed
    }

    static func gunzip(_ compressed: Data) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw AnalyzerError.feed }
        defer { inflateEnd(&stream) }
        return try compressed.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var output = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while output.count < 128 * 1024 * 1024 {
                let status = buffer.withUnsafeMutableBufferPointer { chunk in
                    stream.next_out = chunk.baseAddress
                    stream.avail_out = uInt(chunk.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                output.append(buffer, count: buffer.count - Int(stream.avail_out))
                if status == Z_STREAM_END { return output }
                if status != Z_OK { break }
            }
            throw AnalyzerError.feed
        }
    }
}

private struct NVDRecord: Decodable {
    struct Description: Decodable { let lang, value: String }
    let id, published: String
    let vulnStatus: String?
    let descriptions: [Description]
    let configurations: [Configuration]?

    struct Configuration: Decodable {
        let negate: Bool?
        let `operator`: String?
        let nodes: [Node]

        // A wildcard application CPE can be paired with a required Android or Windows node.
        // Omit complex dependencies that we cannot check from this local snapshot.
        var supportsMac: Bool {
            guard negate != true else { return false }
            guard `operator` == "AND" else { return true }
            return nodes.allSatisfy { node in
                node.negate != true && node.cpeMatch.contains { match in
                    match.vulnerable || match.criteria.hasPrefix("cpe:2.3:o:apple:macos:") ||
                        match.criteria.hasPrefix("cpe:2.3:o:apple:mac_os_x:")
                }
            }
        }
    }

    struct Node: Decodable {
        let negate: Bool?
        let cpeMatch: [Match]
    }

    struct Match: Decodable {
        let vulnerable: Bool
        let criteria: String
        let range: VersionRange

        init(from decoder: Decoder) throws {
            enum Keys: CodingKey { case vulnerable, criteria }
            let fields = try decoder.container(keyedBy: Keys.self)
            vulnerable = try fields.decode(Bool.self, forKey: .vulnerable)
            criteria = try fields.decode(String.self, forKey: .criteria)
            range = try VersionRange(from: decoder)
        }
    }
}
