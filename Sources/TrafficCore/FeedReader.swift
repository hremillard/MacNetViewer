import Foundation

/// Splits nettop's output into samples at each header line. A pause can fall in
/// the middle of a sample, so silence alone never ends one: rows that arrive later
/// still belong to the last header and correct the baseline for the next sample.
struct FeedReader {
    enum Output {
        case sample([Flow], TimeInterval)
        case unreadable
    }

    private let interval: TimeInterval
    private let resolve: (Int32, String) -> ProcessIdentity
    private var sampler = Sampler()
    private var beforeFrame = Sampler()
    private var lastFrameTime: TimeInterval?
    private var line = Data()
    private var frame = Data()
    private var frameTime: TimeInterval = 0
    private var rows = 0
    private var ingestedRows: Int?
    private var strayOutput = false

    init(interval: TimeInterval, resolve: @escaping (Int32, String) -> ProcessIdentity = ProcessIdentity.read) {
        self.interval = interval
        self.resolve = resolve
    }

    /// Whether a pause in the output would give `quiet` something to handle.
    var pending: Bool { !line.isEmpty || (frame.isEmpty ? strayOutput : ingestedRows != rows) }

    mutating func receive(_ bytes: some Sequence<UInt8>, at time: TimeInterval) -> [Output] {
        var outputs = [Output]()
        for byte in bytes {
            line.append(byte)
            guard byte == 10 else { continue }
            if NetTopCSV.isHeader(String(decoding: line, as: UTF8.self)) {
                if let output = ingest() { outputs.append(output) }
                frame = line
                frameTime = time
                rows = 0
                ingestedRows = nil
            } else if frame.isEmpty {
                strayOutput = true
            } else {
                frame.append(line)
                rows += 1
            }
            line.removeAll(keepingCapacity: true)
        }
        return outputs
    }

    /// Publish what has arrived so the display doesn't wait for the next header.
    mutating func quiet() -> Output? {
        guard line.isEmpty else { return nil }
        if frame.isEmpty { return strayOutput ? .unreadable : nil }
        return rows > 0 ? ingest() : nil
    }

    private mutating func ingest() -> Output? {
        guard !frame.isEmpty, ingestedRows != rows else { return nil }
        let correction = ingestedRows != nil
        if correction { sampler = beforeFrame } else { beforeFrame = sampler }
        ingestedRows = rows
        guard let flows = sampler.ingest(String(decoding: frame, as: UTF8.self), time: frameTime, resolve: resolve)
        else { return .unreadable }
        if correction { return nil }
        // After a stall, queued samples arrive together and their spacing says nothing
        // about when they were taken. Use them as a baseline without reporting a rate.
        let queued = lastFrameTime.map { frameTime - $0 < interval / 2 } ?? false
        lastFrameTime = frameTime
        return queued ? nil : .sample(flows, frameTime)
    }
}
