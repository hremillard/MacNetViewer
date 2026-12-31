import Foundation
import TrafficCore

/// Everything that quitting one listed app would end, captured for the confirmation.
struct AppQuit {
    let id: String
    let name: String
    let listed: [ProcessIdentity]
    let members: [ProcessIdentity]

    init(id: String, name: String, listed: [ProcessIdentity], running: [ProcessIdentity]) {
        self.id = id
        self.name = name
        self.listed = listed
        members = ProcessIdentity.members(of: id, listed: listed, running: running)
    }

    var location: String { id }
    var targets: [ProcessIdentity] { members.filter { $0.protectedReason == nil } }

    var refusal: String? {
        if (listed + members).contains(where: \.isCritical) { return "\(name) is protected. Nothing was quit." }
        if members.isEmpty { return "\(name) has already ended, or its processes can’t be verified." }
        return targets.isEmpty ? members.first?.protectedReason : nil
    }

    var summary: String {
        let count = targets.count
        return "This quits \(count) \(count == 1 ? "process" : "processes"): \(Self.names(targets))."
    }

    static func names(_ processes: [ProcessIdentity]) -> String {
        var seen = Set<String>()
        let names = processes.map(\.name).filter { seen.insert($0).inserted }
        let extra = names.count - 5
        return names.prefix(5).joined(separator: ", ") + (extra > 0 ? " and \(extra) more" : "")
    }
}

@MainActor struct AppQuitter {
    let running: () -> [ProcessIdentity]
    let isApp: (ProcessIdentity) -> Bool
    let stop: (ProcessIdentity, Bool) -> String?
    let wait: (Duration) async -> Void

    /// Returns nil once the app is gone, or an explanation of what is still running.
    func quit(_ plan: AppQuit, force: Bool) async -> String? {
        if let refusal = plan.refusal { return refusal }
        if !force {
            // Ask the app itself first. Ending its helpers while it may be asking to save could break it.
            let apps = plan.targets.filter(isApp)
            for app in apps where running().contains(app) {
                if let problem = stop(app, false), running().contains(app) { return problem }
            }
            if !apps.isEmpty {
                var checks = 0
                while !Set(apps).isDisjoint(with: running()) {
                    guard checks < 20 else {
                        return "\(plan.name) is still open. It may be asking you to save or confirm. Its helpers were left running."
                    }
                    checks += 1
                    await wait(.milliseconds(500))
                }
                // Helpers normally exit with their app.
                await wait(.seconds(1))
            }
        }
        var signaled = Set<ProcessIdentity>()
        for _ in 0..<5 {
            let left = remaining(plan, force: force)
            if left.isEmpty { return nil }
            for process in left where process.protectedReason == nil && signaled.insert(process).inserted {
                _ = stop(process, force)
            }
            await wait(.milliseconds(400))
        }
        let left = remaining(plan, force: force)
        guard !left.isEmpty else { return nil }
        return "Still running: \(AppQuit.names(left)). " + (force
            ? "macOS may have restarted it, or it belongs to another account."
            : "Try Force Quit App to end it immediately.")
    }

    /// A forced quit also catches helpers that restart meanwhile. A normal quit is limited to the
    /// processes that were confirmed, so reopening the app right away is safe.
    private func remaining(_ plan: AppQuit, force: Bool) -> [ProcessIdentity] {
        let now = running()
        if force { return ProcessIdentity.members(of: plan.id, listed: plan.listed, running: now) }
        return plan.members.filter(now.contains)
    }
}
