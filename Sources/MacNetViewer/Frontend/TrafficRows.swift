import SwiftUI
import TrafficCore

private enum Metrics {
    static let spacing: CGFloat = 10
    static let padding: CGFloat = 19
    static let ports: CGFloat = 105
    static let direction: CGFloat = 97
    static let rate: CGFloat = 103
}

struct ColumnLabels: View {
    var body: some View {
        HStack(spacing: Metrics.spacing) {
            Text("Application").padding(.leading, 23).frame(maxWidth: .infinity, alignment: .leading)
            Text("Ports").frame(width: Metrics.ports, alignment: .leading)
                .help("Remote ports, or local ports for unconnected and listening sockets")
            Text("Direction").frame(width: Metrics.direction, alignment: .leading)
            HStack(spacing: 4) {
                Image(systemName: "arrow.down").foregroundStyle(Palette.blue)
                Text("Download")
            }.frame(width: Metrics.rate, alignment: .trailing)
            HStack(spacing: 4) {
                Image(systemName: "arrow.up").foregroundStyle(Palette.teal)
                Text("Upload")
            }.frame(width: Metrics.rate, alignment: .trailing)
            HStack(spacing: 4) {
                Text("Total")
                Image(systemName: "arrow.down")
            }.frame(width: Metrics.rate, alignment: .trailing)
                .foregroundStyle(Palette.ink).help("Ranked by download plus upload, highest first")
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.muted)
        .padding(.horizontal, Metrics.padding).frame(height: 36)
        .background(Palette.head)
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.line).frame(height: 1) }
    }
}

struct ApplicationRow: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.app == rhs.app && lhs.bits == rhs.bits && lhs.expanded == rhs.expanded &&
            lhs.search == rhs.search && (lhs.app.rate.total == 0 || lhs.peak == rhs.peak)
    }
    let app: AppTraffic
    let bits: Bool
    let peak: Double
    let expanded: Bool
    let search: String
    let toggle: () -> Void
    let stop: (ProcessIdentity) -> Void
    let stopApp: () -> Void
    @State private var hovered = false
    @State private var showAll = false

    private var subtitle: String {
        let count = "\(app.count) " + (app.count == 1 ? "socket" : "sockets")
        if app.processes == 1, let owner = app.connections.first?.id.owner {
            return "PID \(owner.pid)  ·  " + count
        }
        return "\(app.processes) processes  ·  " + count
    }

    private var ordered: [ReviewedFlow] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return app.connections }
        let matches = app.connections.filter { $0.searchText.localizedCaseInsensitiveContains(term) }
        let rest = app.connections.filter { !$0.searchText.localizedCaseInsensitiveContains(term) }
        return matches + rest
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: Metrics.spacing) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold)).frame(width: 13)
                            .foregroundStyle(Palette.muted).rotationEffect(.degrees(expanded ? 90 : 0))
                        AppIcon(app: app)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(app.name).font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1).truncationMode(.middle)
                                if app.flagged {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 12)).accessibilityLabel("Flagged")
                                }
                            }.foregroundStyle(app.flagged ? Palette.danger : Palette.ink)
                            Text(subtitle).font(.system(size: 11.5)).lineLimit(1).foregroundStyle(Palette.muted)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    portSummary.frame(width: Metrics.ports, alignment: .leading)
                    Direction(rate: app.rate, listening: app.connections.allSatisfy { $0.flow.listening })
                        .frame(width: Metrics.direction, alignment: .leading)
                    measurement(app.rate.down)
                    measurement(app.rate.up)
                    total
                }
                .padding(.horizontal, Metrics.padding).frame(height: 58)
                .background(app.flagged ? Palette.danger.opacity(hovered ? 0.09 : 0.045) :
                                Palette.blue.opacity(expanded ? 0.065 : hovered ? 0.035 : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityHint("Show sockets, traffic flags, and process controls")
            .contextMenu {
                Button("Quit Entire App…", action: stopApp).disabled(app.protectedReason != nil)
            }
            if expanded {
                let flows = ordered
                LazyVStack(spacing: 0) {
                    HStack {
                        Text("Quit one process below, or the whole app at once.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                        Spacer()
                        Button(role: .destructive, action: stopApp) {
                            Label("Quit Entire App…", systemImage: "xmark.octagon.fill")
                        }.controlSize(.small).disabled(app.protectedReason != nil)
                            .help(app.protectedReason ?? "Quit \(app.name) and all of its processes")
                    }.padding(.vertical, 9).padding(.leading, 48).padding(.trailing, 18)
                    ForEach(flows.prefix(showAll ? flows.count : 6)) { connection in
                        SocketRow(connection: connection, bits: bits, stop: stop)
                    }
                    if flows.count > 6 {
                        Button(showAll ? "Show fewer" : "Show all \(flows.count) entries") {
                            showAll.toggle()
                        }.buttonStyle(.link).padding(.vertical, 9)
                    }
                }.background(Palette.head)
            }
            Rectangle().fill(Palette.line).frame(height: 0.7)
        }
    }

    private var portSummary: some View {
        HStack(spacing: 5) {
            if let port = app.ports.first {
                Text(String(port)).font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(app.flaggedPorts.contains(port) ? Palette.danger : Palette.ink)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background((app.flaggedPorts.contains(port) ? Palette.danger : Palette.muted).opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 5))
                if app.ports.count > 1 {
                    Text("+\(app.ports.count - 1)").font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            } else {
                Text("—").foregroundStyle(Palette.muted)
            }
        }.help(app.ports.map(String.init).joined(separator: ", "))
    }

    private func measurement(_ value: Double) -> some View {
        Text(Speed(value, bits: bits).text)
            .font(.system(size: 13)).monospacedDigit().lineLimit(1)
            .foregroundStyle(value == 0 ? Palette.muted : Palette.ink)
            .frame(width: Metrics.rate, alignment: .trailing)
    }

    private var total: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Text(Speed(app.rate.total, bits: bits).text)
                .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(app.rate.total > 0 ? Palette.ink : Palette.muted)
            if app.rate.total > 0 && peak > 0 {
                HStack(spacing: 0) {
                    Rectangle().fill(Palette.blue).frame(width: 77 * app.rate.down / peak)
                    Rectangle().fill(Palette.teal).frame(width: 77 * app.rate.up / peak)
                }.frame(width: 77, height: 3.5, alignment: .leading)
                    .background(Palette.line).clipShape(Capsule())
            }
        }.frame(width: Metrics.rate, alignment: .trailing)
    }
}

struct Direction: View {
    let rate: Throughput
    let listening: Bool

    var body: some View {
        HStack(spacing: 5) {
            if rate.down > 0 && rate.up > 0 {
                HStack(spacing: -2) {
                    Image(systemName: "arrow.down").foregroundStyle(Palette.blue)
                    Image(systemName: "arrow.up").foregroundStyle(Palette.teal)
                }
            } else if rate.total > 0 {
                Image(systemName: rate.down > 0 ? "arrow.down" : "arrow.up")
                    .foregroundStyle(rate.down > 0 ? Palette.blue : Palette.teal)
            } else {
                Image(systemName: listening ? "ear" : "minus").foregroundStyle(Palette.muted)
            }
            Text(listening && rate.total == 0 ? "Listening" : rate.direction)
                .foregroundStyle(rate.total > 0 ? Palette.ink : Palette.muted)
        }.font(.system(size: 12, weight: .medium))
    }
}

struct SocketRow: View {
    let connection: ReviewedFlow
    let bits: Bool
    let stop: (ProcessIdentity) -> Void
    private var owner: ProcessIdentity { connection.id.owner }

    var body: some View {
        let socket = connection.id
        let rate = connection.flow.rate
        let local = socket.local.display
        let remote = socket.remote.display
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 13) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(owner.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text("PID \(String(owner.pid))").foregroundStyle(Palette.muted)
                        Text(socket.transport).fontWeight(.semibold)
                        Text(socket.interface.isEmpty ? "Unbound" : socket.interface)
                        Text("·  " + connection.status).foregroundStyle(Palette.muted)
                        if connection.flow.count > 1 { Text("×\(connection.flow.count)") }
                    }.font(.system(size: 12))
                    HStack(spacing: 5) {
                        Text("Local").foregroundStyle(Palette.muted)
                        Text(local).fontDesign(.monospaced)
                            .foregroundStyle(connection.flaggedPorts.contains(socket.local.port ?? -1) ? Palette.danger : Palette.ink)
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(Palette.muted)
                        Text("Remote").foregroundStyle(Palette.muted)
                        Text(remote).fontDesign(.monospaced)
                            .foregroundStyle(connection.flaggedPorts.contains(socket.remote.port ?? -1) ? Palette.danger : Palette.ink)
                    }
                    .font(.system(size: 11)).foregroundStyle(connection.flagged ? Palette.danger : Palette.ink)
                    .textSelection(.enabled).help("Local  \(local)\nRemote  \(remote)")
                }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("↓  " + Speed(rate.down, bits: bits).text).foregroundStyle(Palette.blue)
                    Text("↑  " + Speed(rate.up, bits: bits).text).foregroundStyle(Palette.teal)
                }.font(.system(size: 12, weight: .medium)).monospacedDigit()
                Button { stop(owner) } label: {
                    Label("Quit…", systemImage: "xmark.octagon")
                }.controlSize(.small).disabled(owner.protectedReason != nil)
                    .help(owner.protectedReason ?? "Quit \(owner.name) (PID \(owner.pid))")
                    .frame(width: 82)
            }
            if connection.flagged {
                Label(connection.reasons.joined(separator: " "), systemImage: "flag.fill")
                    .foregroundStyle(Palette.danger).font(.system(size: 12, weight: .medium))
            }
        }.padding(.vertical, 11).padding(.leading, 48).padding(.trailing, 18)
            .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 0.7) }
    }
}
