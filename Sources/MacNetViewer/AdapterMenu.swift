import SwiftUI
import TrafficCore

struct AdapterMenu: View {
    @ObservedObject var monitor: Monitor
    @State private var showingInterfaces = false

    var body: some View {
        Button { showingInterfaces.toggle() } label: {
            HStack(spacing: 5) {
                Label(monitor.catalog.title(monitor.interface), systemImage: "network")
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.borderless)
        .help("Filter the monitor by network interface")
        // Keep the rows observing the sampler while the user is choosing an interface.
        .popover(isPresented: $showingInterfaces, arrowEdge: .bottom) {
            InterfaceList(monitor: monitor)
        }
    }
}

private struct InterfaceList: View {
    @ObservedObject var monitor: Monitor
    @Environment(\.dismiss) private var dismiss
    @State private var highlighted: String?
    @FocusState private var focused: Bool
    private let rowHeight: CGFloat = 23

    var body: some View {
        let ids = [""] + monitor.interfaces
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    row("").id("")
                    if !monitor.interfaces.isEmpty {
                        Divider().frame(height: 9)
                        ForEach(monitor.interfaces, id: \.self) { id in row(id) }
                    }
                }
            }
            .frame(width: 300, height: CGFloat(min(ids.count, 14)) * rowHeight + (ids.count > 1 ? 9 : 0))
            .scrollBounceBehavior(.basedOnSize)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear {
                focused = true
                scroll.scrollTo(monitor.interface)
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .return, .space]) { key in
                let current = ids.firstIndex(of: highlighted ?? monitor.interface) ?? 0
                if key.key == .return || key.key == .space {
                    select(ids[current])
                } else {
                    let next = key.key == .upArrow ? max(0, current - 1) : min(ids.count - 1, current + 1)
                    highlighted = ids[next]
                    scroll.scrollTo(ids[next])
                }
                return .handled
            }
            .onExitCommand { dismiss() }
        }
        .padding(6)
    }

    private func select(_ id: String) {
        monitor.interface = id
        dismiss()
    }

    private func row(_ id: String) -> some View {
        let title = monitor.catalog.title(id)
        let selected = id == monitor.interface
        let activity = InterfaceActivity(history: monitor.history, interface: id)
        let summary = monitor.error == nil ? activity.summary(bits: monitor.bits, paused: monitor.paused) : "Offline"
        return Button { select(id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                    .opacity(selected ? 1 : 0).accessibilityHidden(true)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                InterfaceSparkline(levels: activity.levels)
                    .stroke(style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                    .frame(width: 28, height: 12).accessibilityHidden(true)
            }
            .padding(.leading, 7).padding(.trailing, 14)
            .frame(height: rowHeight)
            .background(.primary.opacity(highlighted == id ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { inside in
            if inside { highlighted = id }
            else if highlighted == id { highlighted = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(summary)
        .help("\(title) · \(summary)")
    }
}

struct InterfaceActivity {
    static let sampleCount = 15
    let rate: Throughput?
    let levels: [Double]

    init(history: [HistoryPoint], interface: String) {
        // The first sample after starting or resuming only establishes a baseline.
        guard history.count > 1, let last = history.last else {
            rate = nil
            levels = []
            return
        }
        let current = last.rates[interface] ?? Throughput()
        rate = current
        guard current.total > 0 else {
            levels = []
            return
        }
        let totals = history.suffix(Self.sampleCount).map { $0.rates[interface]?.total ?? 0 }
        let peak = totals.max() ?? current.total
        levels = totals.map { $0 / peak }
    }

    func summary(bits: Bool, paused: Bool) -> String {
        guard let rate else { return paused ? "Paused" : "Waiting for traffic samples" }
        let speeds = "↓ \(Speed(rate.down, bits: bits).text)  ↑ \(Speed(rate.up, bits: bits).text)"
        let reading = rate.total > 0 ? speeds : "Idle"
        return paused ? "Paused · \(reading)" : reading
    }
}

private struct InterfaceSparkline: Shape {
    let levels: [Double]

    func path(in rect: CGRect) -> Path {
        let step = rect.width / CGFloat(InterfaceActivity.sampleCount - 1)
        var line = Path()
        line.addLines(levels.reversed().enumerated().map { index, level in
            CGPoint(x: rect.maxX - CGFloat(index) * step, y: rect.maxY - level * rect.height)
        })
        return line
    }
}
