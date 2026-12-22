import Foundation
import Darwin

public final class LiveSampler: @unchecked Sendable {
    public enum Event {
        case sample([Flow], TimeInterval)
        case failure(String)
    }

    private let lock = NSLock()
    private var stopped = false
    private var child: Process?
    private var cancelled: Bool { lock.withLock { stopped } }

    public init() {}

    public func start(interval: Int, receive: @escaping (Event) -> Void) {
        DispatchQueue.global(qos: .utility).async { [self] in
            do {
                try run(interval: interval, receive: receive)
            } catch {
                if !cancelled { receive(.failure(error.localizedDescription)) }
            }
        }
    }

    public func stop() {
        lock.withLock {
            stopped = true
            if let child, child.isRunning { child.terminate() }
        }
    }

    private func run(interval: Int, receive: @escaping (Event) -> Void) throws {
        // A pipe makes nettop buffer multiple samples, especially on a quiet Mac.
        // A raw pseudo-terminal flushes each line without adding terminal control codes.
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let input = FileHandle(fileDescriptor: master, closeOnDealloc: true)
        let output = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? input.close(); try? output.close() }
        var attributes = termios()
        tcgetattr(slave, &attributes)
        cfmakeraw(&attributes)
        tcsetattr(slave, TCSANOW, &attributes)

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        task.arguments = ["-n", "-x", "-L", "0", "-s", String(interval), "-J", "interface,state,bytes_in,bytes_out"]
        // nettop polls stdin even in logging mode. EOF makes it spin continuously.
        // Keep the read side of the same idle terminal open for the child's lifetime.
        task.standardInput = output
        task.standardOutput = output
        task.standardError = output
        try lock.withLock {
            guard !stopped else { return }
            try task.run()
            child = task
        }
        try? output.close()
        defer {
            lock.withLock {
                if task.isRunning { task.terminate() }
                child = nil
            }
        }
        var reader = FeedReader(interval: TimeInterval(interval))
        var buffer = [UInt8](repeating: 0, count: 65536)
        var descriptor = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        var lastRead = ProcessInfo.processInfo.systemUptime
        while !cancelled {
            let ready = poll(&descriptor, 1, reader.pending ? 250 : 1000)
            let now = ProcessInfo.processInfo.systemUptime
            if ready < 0 && errno == EINTR { continue }
            if ready > 0 && descriptor.revents & Int16(POLLIN) != 0 {
                let size = read(master, &buffer, buffer.count)
                if size <= 0 { break }
                lastRead = now
                for output in reader.receive(buffer.prefix(size), at: now) {
                    guard deliver(output, to: receive) else { return }
                }
                continue
            }
            if ready != 0 { break }
            if now - lastRead > Double(interval * 3 + 4) { break }
            if let output = reader.quiet() {
                guard deliver(output, to: receive) else { return }
            }
        }
        if !cancelled { receive(.failure("The macOS network feed stopped. Check that nettop is available and retry.")) }
    }

    private func deliver(_ output: FeedReader.Output, to receive: (Event) -> Void) -> Bool {
        switch output {
        case let .sample(flows, time):
            if !cancelled { receive(.sample(flows, time)) }
            return true
        case .unreadable:
            if !cancelled {
                receive(.failure("macOS did not return readable socket statistics. Run the app outside a sandbox and retry."))
            }
            return false
        }
    }
}
